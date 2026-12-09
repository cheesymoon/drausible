// PlausibleApi over the v2 /api/v2/query endpoint (single query shape for
// aggregate/timeseries/breakdown, distinguished by metrics/dimensions).

import 'dart:convert';

import 'package:http/http.dart' as http;

import '../models/date_range.dart';
import '../models/stats.dart';
import 'api_exception.dart';
import 'api_http.dart';
import 'plausible_api.dart';

class PlausibleApiV2 implements PlausibleApi {
  PlausibleApiV2(this._client, Uri baseUrl, this._apiKey, {bool isProxied = false})
    : _queryUrl = joinApiPath(baseUrl, '/api/v2/query'),
      _isProxied = isProxied;

  final http.Client _client;
  final String _apiKey;
  final Uri _queryUrl;
  final bool _isProxied;

  @override
  Future<AggregateStats> aggregate(
    String siteId,
    DateRangeSel range, {
    StatsFilters filters = StatsFilters.none,
  }) async {
    final List<String> names = <String>[
      'visitors',
      'visits',
      'pageviews',
      // The server refuses this one for a single page.
      if (!filters.has('event:page')) 'views_per_visit',
      'bounce_rate',
      'visit_duration',
    ];
    final _QueryResponse response = await _query(range, <String, dynamic>{
      'site_id': siteId,
      'metrics': names,
      'date_range': range.v2DateRange,
      if (!filters.isEmpty) 'filters': filters.v2,
    });
    try {
      final List<dynamic> results = response.json['results'] as List<dynamic>;
      final List<dynamic> metrics = (results.first as Map<String, dynamic>)['metrics'] as List<dynamic>;
      // Positional, in the order the metrics were requested. A range with no
      // traffic can report one as null, views/visit especially since it is a
      // ratio, and that is a zero rather than a broken response.
      num? metric(String name) => _at(metrics, names.indexOf(name));
      final dynamic meta = response.json['meta'];
      return AggregateStats(
        visitors: metric('visitors')?.toInt() ?? 0,
        visits: metric('visits')?.toInt() ?? 0,
        pageviews: metric('pageviews')?.toInt() ?? 0,
        // Null only when it wasn't asked for, and then the card is left out.
        viewsPerVisit: names.contains('views_per_visit') ? metric('views_per_visit')?.toDouble() ?? 0 : null,
        bounceRate: metric('bounce_rate')?.toDouble() ?? 0,
        visitDurationSeconds: metric('visit_duration')?.toInt() ?? 0,
        // Only this reason. A site with nothing imported gives another, and
        // that isn't something left out.
        importsSkipped: meta is Map<String, dynamic> && meta['imports_skip_reason'] == 'unsupported_query',
      );
    } catch (_) {
      throw ServerException(response.statusCode);
    }
  }

  // Null for a short row or a null entry; the caller decides what that means.
  num? _at(List<dynamic> metrics, int index) {
    if (index < 0 || index >= metrics.length) return null;
    final dynamic value = metrics[index];
    return value is num ? value : null;
  }

  @override
  Future<List<TimeseriesPoint>> timeseries(
    String siteId,
    DateRangeSel range, {
    StatsFilters filters = StatsFilters.none,
  }) async {
    final _QueryResponse response = await _query(range, <String, dynamic>{
      'site_id': siteId,
      'metrics': const <String>['visitors'],
      'date_range': range.v2DateRange,
      if (!filters.isEmpty) 'filters': filters.v2,
      'dimensions': <String>[range.timeDimension],
      'include': const <String, dynamic>{'time_labels': true},
    });
    try {
      final Map<String, dynamic> meta = response.json['meta'] as Map<String, dynamic>;
      final List<dynamic> timeLabels = meta['time_labels'] as List<dynamic>;
      final List<dynamic> results = response.json['results'] as List<dynamic>;
      // Gap-fill: a label with no matching results row means 0 visitors.
      final Map<String, int> visitorsByLabel = <String, int>{
        for (final dynamic row in results)
          ((row as Map<String, dynamic>)['dimensions'] as List<dynamic>)[0] as String:
              ((row['metrics'] as List<dynamic>)[0] as num).toInt(),
      };
      return <TimeseriesPoint>[
        for (final dynamic label in timeLabels)
          TimeseriesPoint(time: range.parseTimeLabel(label as String), visitors: visitorsByLabel[label] ?? 0),
      ];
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
    final String? parent = dimension.parent;
    final String? metric = dimension.metric;
    final bool isGoal = dimension == BreakdownDimension.goal;
    final List<String> dimensions = <String>[if (parent != null) parent, dimension.v2Dimension];
    final _QueryResponse response;
    try {
      response = await _query(range, <String, dynamic>{
        'site_id': siteId,
        'metrics': <String>[
          'visitors',
          if (metric != null) metric,
          if (isGoal) ...<String>['events', 'conversion_rate'],
        ],
        'date_range': range.v2DateRange,
        'dimensions': dimensions,
        if (!filters.isEmpty) 'filters': filters.v2,
        // By name among equals. Without it rows with the same count can swap
        // places between two requests, and a paged list would then show one
        // twice and lose another. Goals go without: the server refuses to
        // order by their name.
        'order_by': <List<String>>[
          const <String>['visitors', 'desc'],
          if (!isGoal)
            for (final String name in dimensions) <String>[name, 'asc'],
        ],
        'pagination': <String, dynamic>{'limit': limit, 'offset': (page - 1) * limit},
      });
    } on ServerException catch (e) {
      // A 400 is the query itself being refused: a dimension or a metric this
      // server's version doesn't know.
      if (e.statusCode == 400) throw const UnsupportedReportException();
      rethrow;
    }
    final List<BreakdownRow> rows = <BreakdownRow>[];
    final List<dynamic> results;
    try {
      results = response.json['results'] as List<dynamic>;
      for (final dynamic row in results) {
        final List<dynamic> names = (row as Map<String, dynamic>)['dimensions'] as List<dynamic>;
        // Visits without a UTM tag come back as one "(not set)" row, usually
        // the biggest by far. The web dashboard leaves it out, and so does v1
        // on current servers. Browser and OS keep theirs, since the web shows
        // those.
        // A server with no GeoIP database sends country as an empty string.
        // Nothing to label those with, so they go and the rest of the report
        // stays.
        if (names.any((dynamic name) => name is! String || name.isEmpty)) continue;
        if (names.last == '(not set)' && dimension.isUtm) continue;
        final List<dynamic> metrics = row['metrics'] as List<dynamic>;
        rows.add(
          BreakdownRow(
            // A visit with no browser at all has no version either, and one
            // "(not set)" says so.
            name: names.toSet().join(' '),
            parts: parent == null ? null : names.cast<String>(),
            visitors: (metrics[0] as num).toInt(),
            // Null for a page nobody scrolled or stayed on long enough to
            // measure.
            metric: metric == null ? null : metrics[1] as num?,
            events: isGoal ? _at(metrics, 1)?.toInt() : null,
            conversionRate: isGoal ? _at(metrics, 2)?.toDouble() : null,
          ),
        );
      }
    } catch (_) {
      throw ServerException(response.statusCode);
    }
    // Without a city database every visit lands in one nameless row, and that
    // row is all the server ever sends for these two.
    final bool isPlace = dimension == BreakdownDimension.region || dimension == BreakdownDimension.city;
    // Under a filter it can just as well be a handful of visits the database
    // couldn't place, and that is an empty list.
    if (isPlace && filters.isEmpty && page == 1 && results.isNotEmpty && rows.isEmpty) {
      throw const UnsupportedReportException();
    }
    final dynamic meta = response.json['meta'];
    return BreakdownResult(
      rows: rows,
      hasMore: results.length >= limit,
      importsSkipped: meta is Map<String, dynamic> && meta['imports_skip_reason'] == 'unsupported_query',
    );
  }

  // Imported data (from Google Analytics or a CSV) only counts when a query
  // asks for it, so every query does. Otherwise the numbers start at the day
  // the site moved to Plausible. Except the last 24 hours: imports are whole
  // days, and the two the window touches would count in full.
  Future<_QueryResponse> _query(DateRangeSel range, Map<String, dynamic> body) async {
    final http.Response response = await _send(<String, dynamic>{
      ...body,
      'include': <String, dynamic>{...?body['include'] as Map<String, dynamic>?, 'imports': !range.isLast24h},
    });
    return _QueryResponse(response.statusCode, _decodeBody(response));
  }

  Future<http.Response> _send(Map<String, dynamic> body) {
    return sendRequest(
      _queryUrl,
      isProxied: _isProxied,
      send: () => _client.post(
        _queryUrl,
        headers: <String, String>{'Authorization': 'Bearer $_apiKey', 'Content-Type': 'application/json'},
        body: jsonEncode(body),
      ),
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

class _QueryResponse {
  _QueryResponse(this.statusCode, this.json);

  final int statusCode;
  final Map<String, dynamic> json;
}
