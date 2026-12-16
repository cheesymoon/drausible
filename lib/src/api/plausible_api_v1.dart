// PlausibleApi over the legacy v1 stats endpoints (one GET route per report,
// with the window carried by the period/date query parameters).

import 'dart:convert';

import 'package:http/http.dart' as http;

import '../models/date_range.dart';
import '../models/stats.dart';
import 'api_exception.dart';
import 'api_http.dart';
import 'plausible_api.dart';

const String _aggregatePath = '/api/v1/stats/aggregate';

/// The four metrics every v1 server has ever had.
const String _classicMetrics = 'visitors,pageviews,bounce_rate,visit_duration';

class PlausibleApiV1 implements PlausibleApi {
  PlausibleApiV1(
    this._client,
    this._baseUrl,
    this._apiKey, {
    bool isProxied = false,
    bool Function()? extendedAggregateMetricsEnabled,
    void Function()? onExtendedAggregateMetricsRejected,
    bool Function()? goalConversionRateEnabled,
    void Function()? onGoalConversionRateRejected,
  }) : _isProxied = isProxied,
       _goalConversionRateEnabled = goalConversionRateEnabled,
       _onGoalConversionRateRejected = onGoalConversionRateRejected,
       _extendedAggregateMetricsEnabled = extendedAggregateMetricsEnabled,
       _onExtendedAggregateMetricsRejected = onExtendedAggregateMetricsRejected;

  final http.Client _client;
  final Uri _baseUrl;
  final String _apiKey;
  final bool _isProxied;
  final bool Function()? _extendedAggregateMetricsEnabled;
  final void Function()? _onExtendedAggregateMetricsRejected;
  final bool Function()? _goalConversionRateEnabled;
  final void Function()? _onGoalConversionRateRejected;

  // Direct v1 clients keep their own fallback state. PlausibleApiWithFallback
  // injects resolver-backed state so the decision survives fresh API objects.
  bool _localExtendedMetrics = true;
  bool _localGoalConversionRate = true;

  @override
  Future<AggregateStats> aggregate(
    String siteId,
    DateRangeSel range, {
    StatsFilters filters = StatsFilters.none,
  }) async {
    final _V1Response response = await _aggregateResponse(siteId, range, filters);
    try {
      final Map<String, dynamic> results = response.json['results'] as Map<String, dynamic>;
      return AggregateStats(
        visitors: _metric(results, 'visitors').toInt(),
        pageviews: _metric(results, 'pageviews').toInt(),
        bounceRate: _optionalMetric(results, 'bounce_rate')?.toDouble(),
        visitDurationSeconds: _optionalMetric(results, 'visit_duration')?.toInt(),
        visits: _optionalMetric(results, 'visits')?.toInt(),
        viewsPerVisit: _optionalMetric(results, 'views_per_visit')?.toDouble(),
        // The only warning this request can draw: imported data left out
        // because the filters can't be answered from it.
        importsSkipped: response.json['warning'] is String,
      );
    } catch (_) {
      throw ServerException(response.statusCode);
    }
  }

  /// v1 answers 400 for a metric name it doesn't know, so a server older than
  /// `visits`/`views_per_visit` would lose the whole overview over two extras.
  /// The first 400 drops this server to the four metrics v1 has always had.
  Future<_V1Response> _aggregateResponse(String siteId, DateRangeSel range, StatsFilters filters) async {
    Future<_V1Response> get(String metrics) =>
        _get(_aggregatePath, siteId, range, filters, <String, String>{'metrics': metrics});
    final bool extended = _extendedMetricsEnabled();
    try {
      // Views per visit is refused for a single page, by every version. Left
      // out up front, or that 400 would cost the server both extras for good.
      return await get(
        !extended
            ? _classicMetrics
            : filters.has('event:page')
            ? '$_classicMetrics,visits'
            : '$_classicMetrics,visits,views_per_visit',
      );
    } on ServerException catch (e) {
      if (e.statusCode != 400) rethrow;
      // Under a goal or a property filter servers refuse everything counted
      // per visit, the bounce rate and the duration included. That says
      // nothing about the extras, and the two metrics left are better than an
      // error.
      final bool eventFiltered = filters.items.any(
        (StatsFilter filter) =>
            filter.dimension == 'event:goal' || filter.dimension.startsWith(BreakdownDimension.propertyPrefix),
      );
      if (eventFiltered) return get('visitors,pageviews');
      if (!extended) rethrow;
      final _V1Response response = await get(_classicMetrics);
      // Only once the shorter request has worked, and brought numbers: a 400
      // for another reason fails that one too, and shouldn't cost the server
      // its extras.
      final Object? results = response.json['results'];
      final Object? visitors = results is Map<String, dynamic> ? results['visitors'] : null;
      if (visitors is Map<String, dynamic> && visitors.containsKey('value')) _disableExtendedMetrics();
      return response;
    }
  }

  bool _extendedMetricsEnabled() => _extendedAggregateMetricsEnabled?.call() ?? _localExtendedMetrics;

  void _disableExtendedMetrics() {
    final void Function()? onRejected = _onExtendedAggregateMetricsRejected;
    if (onRejected != null) {
      onRejected();
      return;
    }
    _localExtendedMetrics = false;
  }

  @override
  Future<List<TimeseriesPoint>> timeseries(
    String siteId,
    DateRangeSel range, {
    StatsFilters filters = StatsFilters.none,
  }) async {
    // No interval parameter: v1 only accepts day/month there and rejects hour
    // with a 400, so the server's own default per period is the one that works.
    final _V1Response response = await _get('/api/v1/stats/timeseries', siteId, range, filters, const <String, String>{
      'metrics': 'visitors',
    });
    try {
      final List<dynamic> results = response.json['results'] as List<dynamic>;
      // No gap-fill here: v1 has no meta.time_labels and fills empty buckets
      // itself.
      final List<TimeseriesPoint> points = <TimeseriesPoint>[];
      for (final dynamic row in results) {
        if (row is! Map<String, dynamic>) continue;
        final DateTime? time = _time(range, row['date']);
        // Nothing to plot a point against, so it goes. The rest of the chart
        // shouldn't fall over one unreadable bucket.
        if (time == null) continue;
        points.add(TimeseriesPoint(time: time, visitors: _count(row['visitors'])));
      }
      return points;
    } catch (_) {
      throw ServerException(response.statusCode);
    }
  }

  @override
  Future<BreakdownResult> breakdown(
    String siteId,
    DateRangeSel range,
    BreakdownDimension dimension, {
    int limit = 15,
    int page = 1,
    StatsFilters filters = StatsFilters.none,
  }) async {
    if (dimension.v2Only) throw const UnsupportedReportException();
    // v1's "property" takes the same identifiers as v2's dimensions, and keys
    // each result row by the segment after the colon ("event:page" -> "page").
    // A custom property by its whole name, which may have a colon of its own.
    final String property = dimension.v2Dimension;
    final String rowKey = dimension.propertyName ?? property.split(':').last;
    final bool isGoal = dimension == BreakdownDimension.goal;
    Future<_V1Response> get(String metrics) => _get('/api/v1/stats/breakdown', siteId, range, filters, <String, String>{
      'property': property,
      'metrics': metrics,
      'limit': '$limit',
      'page': '$page',
    });
    final _V1Response response;
    if (isGoal) {
      response = await _goals(get);
    } else {
      response = await get('visitors');
    }
    try {
      final List<dynamic> results = response.json['results'] as List<dynamic>;
      final List<BreakdownRow> rows = <BreakdownRow>[];
      for (final dynamic row in results) {
        if (row is! Map<String, dynamic>) continue;
        final dynamic name = row[rowKey];
        // A server with no GeoIP database sends country as null or empty.
        // There is nothing to label such a row with, so drop it and keep the
        // rest of the report.
        if (name is! String || name.isEmpty) continue;
        // Servers before v2 put untagged visits into the UTM reports as one
        // "Direct / None" row. Newer ones leave it out, so it goes here too.
        // In plain Sources it is a real entry and stays.
        if (name == 'Direct / None' && dimension.isUtm) continue;
        final dynamic events = row['events'];
        final dynamic rate = row['conversion_rate'];
        rows.add(
          BreakdownRow(
            name: name,
            visitors: _count(row['visitors']),
            events: events is num ? events.toInt() : null,
            conversionRate: rate is num ? rate.toDouble() : null,
          ),
        );
      }
      return BreakdownResult(
        rows: rows,
        hasMore: results.length >= limit,
        importsSkipped: response.json['warning'] is String,
      );
    } catch (_) {
      throw ServerException(response.statusCode);
    }
  }

  /// The oldest servers answer 400 when a goal breakdown asks for the
  /// conversion rate. They get asked again without it, and from then on
  /// without it straight away, and the rows come back with none.
  Future<_V1Response> _goals(Future<_V1Response> Function(String metrics) get) async {
    if (!(_goalConversionRateEnabled?.call() ?? _localGoalConversionRate)) return get('visitors,events');
    try {
      return await get('visitors,events,conversion_rate');
    } on ServerException catch (e) {
      if (e.statusCode != 400) rethrow;
      final _V1Response response = await get('visitors,events');
      // Only once the shorter request has worked: a 400 for another reason
      // would fail that one too, and shouldn't cost the server its rate.
      if (response.json['results'] is! List<dynamic>) return response;
      final void Function()? onRejected = _onGoalConversionRateRejected;
      if (onRejected != null) {
        onRejected();
      } else {
        _localGoalConversionRate = false;
      }
      return response;
    }
  }

  // Aggregate results are keyed by metric name rather than positional as in
  // v2, so they are read by key. The order is not guaranteed. A range with no
  // traffic can report a metric as null or leave it out; both mean 0.
  num _metric(Map<String, dynamic> results, String name) => _optionalMetric(results, name) ?? 0;

  // Null only where the metric is absent altogether, which means this server
  // was never asked for it. Present but null is a real zero.
  num? _optionalMetric(Map<String, dynamic> results, String name) {
    final dynamic metric = results[name];
    if (metric is! Map<String, dynamic>) return null;
    final dynamic value = metric['value'];
    return value is num ? value : 0;
  }

  // Same story a row at a time: a bucket or a segment with no traffic can come
  // back with visitors null or missing, and both mean 0.
  int _count(dynamic value) => value is num ? value.toInt() : 0;

  // Null, missing, or not a date at all, so the caller drops the row instead of
  // losing the whole series to it.
  DateTime? _time(DateRangeSel range, dynamic value) {
    if (value is! String) return null;
    try {
      return range.parseTimeLabel(value);
    } on FormatException {
      return null;
    }
  }

  Future<_V1Response> _get(
    String path,
    String siteId,
    DateRangeSel range,
    StatsFilters filters,
    Map<String, String> params,
  ) async {
    final String? date = range.v1Date;
    final Uri url = joinApiPath(_baseUrl, path).replace(
      queryParameters: <String, String>{
        'site_id': siteId,
        'period': range.v1Period,
        if (date != null) 'date': date,
        // Same as include.imports on v2: imported data only counts when asked.
        'with_imported': 'true',
        if (!filters.isEmpty) 'filters': filters.v1,
        ...params,
      },
    );
    final http.Response response = await _send(url);
    return _V1Response(response.statusCode, _decodeBody(response));
  }

  Future<http.Response> _send(Uri url) {
    return sendRequest(
      url,
      isProxied: _isProxied,
      send: () => _client.get(url, headers: <String, String>{'Authorization': 'Bearer $_apiKey'}),
    );
  }

  Map<String, dynamic> _decodeBody(http.Response response) {
    throwForStatusCode(response.statusCode);
    try {
      final dynamic decoded = jsonDecode(response.body);
      if (decoded is! Map<String, dynamic>) {
        throw const FormatException('response body is not an object');
      }
      return decoded;
    } on FormatException {
      throw ServerException(response.statusCode);
    }
  }
}

class _V1Response {
  _V1Response(this.statusCode, this.json);

  final int statusCode;
  final Map<String, dynamic> json;
}
