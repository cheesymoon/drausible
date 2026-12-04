// Fetches stats through a per-server PlausibleApi, with a short in-memory
// cache so switching between tabs/ranges doesn't re-hit the network.

import '../api/api_exception.dart';
import '../api/plausible_api.dart';
import '../models/date_range.dart';
import '../models/server.dart';
import '../models/site.dart';
import '../models/stats.dart';

const Duration _cacheTtl = Duration(seconds: 60);

typedef _CacheKey = ({
  String serverId,
  String siteDomain,
  DateRangeSel range,
  StatsFilters filters,
  String kind,
  BreakdownDimension? dimension,
  int? limit,
  int? page,
});

class _CacheEntry {
  _CacheEntry(this.value, this.expiresAt);

  final Object value;
  final DateTime expiresAt;
}

/// What a check before adding a site found out.
enum SiteCheck {
  ok,

  /// The key works for another site on the server, so the name is wrong or
  /// the key can't read that site.
  unknownSite,

  /// A 401 with nothing to compare against, so either the key or the name is
  /// wrong.
  keyOrSite,

  /// The check itself failed, so it says nothing about the name.
  unchecked,
}

class StatsRepository {
  StatsRepository({
    required Future<String?> Function(String serverId) getApiKey,
    required PlausibleApi Function(Server server, String apiKey) apiFactory,
    void Function(Server server)? onFetched,
    void Function(Server server)? onRateLimited,
    DateTime Function() now = DateTime.now,
  }) : _getApiKey = getApiKey,
       _apiFactory = apiFactory,
       _onFetched = onFetched,
       _onRateLimited = onRateLimited,
       _now = now;

  final Future<String?> Function(String serverId) _getApiKey;
  final PlausibleApi Function(Server server, String apiKey) _apiFactory;
  // Called once a server's fetches have gone quiet, if at least one of them
  // reached the network. The API version probe rides on those fetches, so this
  // is where its answer gets stored.
  final void Function(Server server)? _onFetched;
  final void Function(Server server)? _onRateLimited;
  final DateTime Function() _now;

  final Map<_CacheKey, _CacheEntry> _cache = <_CacheKey, _CacheEntry>{};
  // Loads still out per server, and the servers owed a report once theirs
  // reach zero.
  final Map<String, int> _inFlight = <String, int>{};
  final Set<String> _reportWhenQuiet = <String>{};

  Future<AggregateStats> aggregate(
    Server server,
    Site site,
    DateRangeSel range, {
    StatsFilters filters = StatsFilters.none,
    bool refresh = false,
  }) {
    return _aggregate(server, site.domain, range, filters: filters, refresh: refresh);
  }

  /// Asks for today's visitors once, before a site is added. Plausible answers
  /// a wrong key and a site it doesn't have with the same 401, so on a 401 a
  /// site already on the server is asked too. If that one still loads, the
  /// key is fine and the new name is what's wrong.
  Future<SiteCheck> checkSite(Server server, String domain, Iterable<String> knownDomains) async {
    try {
      // Never from the cache: a key changed a moment ago has to be the one
      // that gets asked.
      await _aggregate(server, domain, const DateRangeSel.day(), refresh: true);
      return SiteCheck.ok;
    } on UnauthorizedException {
      if (knownDomains.isEmpty) return SiteCheck.keyOrSite;
      try {
        await _aggregate(server, knownDomains.first, const DateRangeSel.day(), refresh: true);
        return SiteCheck.unknownSite;
      } catch (_) {
        return SiteCheck.keyOrSite;
      }
    } catch (_) {
      // Offline, rate limited or the server is down. That says nothing about
      // the name.
      return SiteCheck.unchecked;
    }
  }

  Future<AggregateStats> _aggregate(
    Server server,
    String domain,
    DateRangeSel range, {
    StatsFilters filters = StatsFilters.none,
    bool refresh = false,
  }) {
    final _CacheKey key = (
      serverId: server.id,
      siteDomain: domain,
      range: range,
      filters: filters,
      kind: 'aggregate',
      dimension: null,
      limit: null,
      page: null,
    );
    return _cached(server, key, refresh, () async {
      final PlausibleApi api = await _apiFor(server);
      return api.aggregate(domain, range, filters: filters);
    });
  }

  Future<List<TimeseriesPoint>> timeseries(
    Server server,
    Site site,
    DateRangeSel range, {
    StatsFilters filters = StatsFilters.none,
    bool refresh = false,
  }) {
    final _CacheKey key = (
      serverId: server.id,
      siteDomain: site.domain,
      range: range,
      filters: filters,
      kind: 'timeseries',
      dimension: null,
      limit: null,
      page: null,
    );
    return _cached(server, key, refresh, () async {
      final PlausibleApi api = await _apiFor(server);
      return api.timeseries(site.domain, range, filters: filters);
    });
  }

  Future<BreakdownResult> breakdown(
    Server server,
    Site site,
    DateRangeSel range,
    BreakdownDimension dimension, {
    int limit = 15,
    int page = 1,
    StatsFilters filters = StatsFilters.none,
    bool refresh = false,
  }) {
    final _CacheKey key = (
      serverId: server.id,
      siteDomain: site.domain,
      range: range,
      filters: filters,
      kind: 'breakdown',
      dimension: dimension,
      limit: limit,
      page: page,
    );
    return _cached(server, key, refresh, () async {
      final PlausibleApi api = await _apiFor(server);
      final BreakdownResult result = await api.breakdown(
        site.domain,
        range,
        dimension,
        limit: limit,
        page: page,
        filters: filters,
      );
      if (dimension != BreakdownDimension.goal) return result;
      if (result.rows.every((BreakdownRow row) => row.conversionRate != null)) return result;
      // A server too old to work the rate out leaves it to the app: the share
      // of the range's visitors, which the overview has usually just fetched.
      // A filter on a goal stays out of that total, or every rate would be
      // measured against the people who reached that goal.
      final int total;
      try {
        total = (await _aggregate(server, site.domain, range, filters: filters.without('event:goal'))).visitors;
      } on ApiException {
        // The goals themselves loaded, and are worth showing without a rate.
        return result;
      }
      if (total == 0) return result;
      return BreakdownResult(
        rows: <BreakdownRow>[
          for (final BreakdownRow row in result.rows)
            BreakdownRow(
              name: row.name,
              visitors: row.visitors,
              events: row.events,
              // Capped: a total cached a minute ago can be a few visitors
              // behind the goals just fetched.
              conversionRate: row.conversionRate ?? ((row.visitors * 1000 / total).round() / 10).clamp(0, 100),
            ),
        ],
        hasMore: result.hasMore,
        importsSkipped: result.importsSkipped,
      );
    });
  }

  /// Drops every cached entry for one site. Pull-to-refresh calls this so the
  /// re-fetch actually hits the network instead of the 60s cache.
  void evictSite(String serverId, String siteDomain) {
    _cache.removeWhere((_CacheKey key, _) => key.serverId == serverId && key.siteDomain == siteDomain);
  }

  Future<T> _cached<T extends Object>(Server server, _CacheKey key, bool refresh, Future<T> Function() load) async {
    if (!refresh) {
      final _CacheEntry? entry = _cache[key];
      if (entry != null && _now().isBefore(entry.expiresAt)) {
        return entry.value as T;
      }
    }
    _inFlight[server.id] = (_inFlight[server.id] ?? 0) + 1;
    try {
      final T value = await load();
      // Expired entries go here, or a long paged list would stay in memory
      // until its site is next refreshed.
      final DateTime now = _now();
      _cache.removeWhere((_CacheKey key, _CacheEntry entry) => !now.isBefore(entry.expiresAt));
      _cache[key] = _CacheEntry(value, now.add(_cacheTtl));
      _reportWhenQuiet.add(server.id);
      return value;
    } on RateLimitedException {
      _onRateLimited?.call(server);
      rethrow;
    } finally {
      _settle(server);
    }
  }

  /// Drops one in-flight load and reports the server once its last one lands.
  ///
  /// Waiting for quiet is the point. The report persists a probed API version,
  /// which writes config and re-runs every stats provider; firing it while a
  /// sibling of the same Future.wait is still out would restart that sibling as
  /// a cache miss and double the requests the shared probe exists to save.
  void _settle(Server server) {
    final int left = (_inFlight[server.id] ?? 1) - 1;
    if (left > 0) {
      _inFlight[server.id] = left;
      return;
    }
    _inFlight.remove(server.id);
    if (_reportWhenQuiet.remove(server.id)) _onFetched?.call(server);
  }

  Future<PlausibleApi> _apiFor(Server server) async {
    final String? apiKey = await _getApiKey(server.id);
    if (apiKey == null) throw const UnauthorizedException();
    return _apiFactory(server, apiKey);
  }
}
