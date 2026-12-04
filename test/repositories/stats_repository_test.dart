import 'dart:async';

import 'package:flutter_test/flutter_test.dart';

import 'package:drausible/src/api/api_exception.dart';
import 'package:drausible/src/api/plausible_api.dart';
import 'package:drausible/src/models/date_range.dart';
import 'package:drausible/src/models/server.dart';
import 'package:drausible/src/models/site.dart';
import 'package:drausible/src/models/stats.dart';
import 'package:drausible/src/repositories/stats_repository.dart';

class FakePlausibleApi implements PlausibleApi {
  int aggregateCalls = 0;
  int timeseriesCalls = 0;
  int breakdownCalls = 0;

  @override
  Future<AggregateStats> aggregate(
    String siteId,
    DateRangeSel range, {
    StatsFilters filters = StatsFilters.none,
  }) async {
    aggregateCalls++;
    return AggregateStats(
      visitors: 0,
      visits: 0,
      pageviews: 0,
      viewsPerVisit: 0,
      bounceRate: 0,
      visitDurationSeconds: 0,
    );
  }

  @override
  Future<List<TimeseriesPoint>> timeseries(
    String siteId,
    DateRangeSel range, {
    StatsFilters filters = StatsFilters.none,
  }) async {
    timeseriesCalls++;
    return <TimeseriesPoint>[];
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
    breakdownCalls++;
    return BreakdownResult(rows: <BreakdownRow>[], hasMore: false);
  }
}

/// Holds each call open until its gate is completed, so a batch can be settled
/// one leg at a time.
class GatedPlausibleApi implements PlausibleApi {
  GatedPlausibleApi(this.aggregateGate, this.timeseriesGate);

  final Future<void> aggregateGate;
  final Future<void> timeseriesGate;

  @override
  Future<AggregateStats> aggregate(
    String siteId,
    DateRangeSel range, {
    StatsFilters filters = StatsFilters.none,
  }) async {
    await aggregateGate;
    return AggregateStats(
      visitors: 0,
      visits: 0,
      pageviews: 0,
      viewsPerVisit: 0,
      bounceRate: 0,
      visitDurationSeconds: 0,
    );
  }

  @override
  Future<List<TimeseriesPoint>> timeseries(
    String siteId,
    DateRangeSel range, {
    StatsFilters filters = StatsFilters.none,
  }) async {
    await timeseriesGate;
    return <TimeseriesPoint>[];
  }

  @override
  Future<BreakdownResult> breakdown(
    String siteId,
    DateRangeSel range,
    BreakdownDimension dimension, {
    int limit = 15,
    int page = 1,
    StatsFilters filters = StatsFilters.none,
  }) async => BreakdownResult(rows: <BreakdownRow>[], hasMore: false);
}

/// Throws the given error for a domain, and answers for every other one.
class _FailingApi extends FakePlausibleApi {
  _FailingApi(this.errorsByDomain);

  final Map<String, Object> errorsByDomain;

  @override
  Future<AggregateStats> aggregate(
    String siteId,
    DateRangeSel range, {
    StatsFilters filters = StatsFilters.none,
  }) async {
    final Object? error = errorsByDomain[siteId];
    if (error != null) throw error;
    return super.aggregate(siteId, range);
  }
}

/// One goal reached by 20 visitors, with or without the server's own rate.
class _GoalsApi extends FakePlausibleApi {
  _GoalsApi({required this.totalVisitors, required this.rate, this.aggregateError});

  final int totalVisitors;
  final double? rate;
  final Object? aggregateError;
  final List<StatsFilters> aggregateFilters = <StatsFilters>[];

  @override
  Future<AggregateStats> aggregate(
    String siteId,
    DateRangeSel range, {
    StatsFilters filters = StatsFilters.none,
  }) async {
    aggregateCalls++;
    aggregateFilters.add(filters);
    if (aggregateError != null) throw aggregateError!;
    return AggregateStats(visitors: totalVisitors, pageviews: 0, bounceRate: 0, visitDurationSeconds: 0);
  }

  @override
  Future<BreakdownResult> breakdown(
    String siteId,
    DateRangeSel range,
    BreakdownDimension dimension, {
    int limit = 15,
    int page = 1,
    StatsFilters filters = StatsFilters.none,
  }) async => BreakdownResult(
    rows: <BreakdownRow>[BreakdownRow(name: 'Signup', visitors: 20, events: 31, conversionRate: rate)],
    hasMore: true,
    importsSkipped: true,
  );
}

Server _buildServer({String id = 'srv1'}) =>
    Server(id: id, name: 'Test server', baseUrl: Uri.parse('https://plausible.example.org'));

Site _buildSite({String id = 'site1', String serverId = 'srv1', String domain = 'example.com'}) =>
    Site(id: id, serverId: serverId, domain: domain);

void main() {
  test('a cache hit within the 60s TTL does not call the api again', () async {
    final FakePlausibleApi fakeApi = FakePlausibleApi();
    DateTime now = DateTime(2024, 1, 1, 12);
    final StatsRepository repo = StatsRepository(
      getApiKey: (String serverId) async => 'key',
      apiFactory: (Server server, String apiKey) => fakeApi,
      now: () => now,
    );

    await repo.aggregate(_buildServer(), _buildSite(), const DateRangeSel.d30());
    now = now.add(const Duration(seconds: 59));
    await repo.aggregate(_buildServer(), _buildSite(), const DateRangeSel.d30());

    expect(fakeApi.aggregateCalls, 1);
  });

  test('a cache miss past the TTL calls the api again', () async {
    final FakePlausibleApi fakeApi = FakePlausibleApi();
    DateTime now = DateTime(2024, 1, 1, 12);
    final StatsRepository repo = StatsRepository(
      getApiKey: (String serverId) async => 'key',
      apiFactory: (Server server, String apiKey) => fakeApi,
      now: () => now,
    );

    await repo.aggregate(_buildServer(), _buildSite(), const DateRangeSel.d30());
    now = now.add(const Duration(seconds: 61));
    await repo.aggregate(_buildServer(), _buildSite(), const DateRangeSel.d30());

    expect(fakeApi.aggregateCalls, 2);
  });

  test('refresh: true bypasses and repopulates the cache', () async {
    final FakePlausibleApi fakeApi = FakePlausibleApi();
    final StatsRepository repo = StatsRepository(
      getApiKey: (String serverId) async => 'key',
      apiFactory: (Server server, String apiKey) => fakeApi,
    );

    await repo.aggregate(_buildServer(), _buildSite(), const DateRangeSel.d30());
    await repo.aggregate(_buildServer(), _buildSite(), const DateRangeSel.d30(), refresh: true);
    await repo.aggregate(_buildServer(), _buildSite(), const DateRangeSel.d30());

    // The refresh repopulated the cache, so the third call is a hit again.
    expect(fakeApi.aggregateCalls, 2);
  });

  test('aggregate and timeseries are cached separately for the same range', () async {
    final FakePlausibleApi fakeApi = FakePlausibleApi();
    final StatsRepository repo = StatsRepository(
      getApiKey: (String serverId) async => 'key',
      apiFactory: (Server server, String apiKey) => fakeApi,
    );

    await repo.aggregate(_buildServer(), _buildSite(), const DateRangeSel.d30());
    await repo.timeseries(_buildServer(), _buildSite(), const DateRangeSel.d30());

    expect(fakeApi.aggregateCalls, 1);
    expect(fakeApi.timeseriesCalls, 1);
  });

  test('different ranges are cached separately', () async {
    final FakePlausibleApi fakeApi = FakePlausibleApi();
    final StatsRepository repo = StatsRepository(
      getApiKey: (String serverId) async => 'key',
      apiFactory: (Server server, String apiKey) => fakeApi,
    );

    await repo.aggregate(_buildServer(), _buildSite(), const DateRangeSel.d30());
    await repo.aggregate(_buildServer(), _buildSite(), const DateRangeSel.d7());

    expect(fakeApi.aggregateCalls, 2);
  });

  test('breakdown is cached per dimension', () async {
    final FakePlausibleApi fakeApi = FakePlausibleApi();
    final StatsRepository repo = StatsRepository(
      getApiKey: (String serverId) async => 'key',
      apiFactory: (Server server, String apiKey) => fakeApi,
    );

    await repo.breakdown(_buildServer(), _buildSite(), const DateRangeSel.d30(), BreakdownDimension.country);
    await repo.breakdown(_buildServer(), _buildSite(), const DateRangeSel.d30(), BreakdownDimension.country);
    await repo.breakdown(_buildServer(), _buildSite(), const DateRangeSel.d30(), BreakdownDimension.page);

    expect(fakeApi.breakdownCalls, 2);
  });

  test('breakdown is cached per limit', () async {
    final FakePlausibleApi fakeApi = FakePlausibleApi();
    final StatsRepository repo = StatsRepository(
      getApiKey: (String serverId) async => 'key',
      apiFactory: (Server server, String apiKey) => fakeApi,
    );

    await repo.breakdown(_buildServer(), _buildSite(), const DateRangeSel.d30(), BreakdownDimension.country, limit: 5);
    await repo.breakdown(_buildServer(), _buildSite(), const DateRangeSel.d30(), BreakdownDimension.country, limit: 15);

    expect(fakeApi.breakdownCalls, 2);
  });

  test('breakdown is cached per page', () async {
    final FakePlausibleApi fakeApi = FakePlausibleApi();
    final StatsRepository repo = StatsRepository(
      getApiKey: (String serverId) async => 'key',
      apiFactory: (Server server, String apiKey) => fakeApi,
    );

    await repo.breakdown(_buildServer(), _buildSite(), const DateRangeSel.d30(), BreakdownDimension.country);
    await repo.breakdown(_buildServer(), _buildSite(), const DateRangeSel.d30(), BreakdownDimension.country, page: 2);
    await repo.breakdown(_buildServer(), _buildSite(), const DateRangeSel.d30(), BreakdownDimension.country, page: 2);

    expect(fakeApi.breakdownCalls, 2);
  });

  test('evictSite drops cached entries for that site only', () async {
    final FakePlausibleApi fakeApi = FakePlausibleApi();
    final StatsRepository repo = StatsRepository(
      getApiKey: (String serverId) async => 'key',
      apiFactory: (Server server, String apiKey) => fakeApi,
    );

    await repo.aggregate(_buildServer(), _buildSite(), const DateRangeSel.d30());
    await repo.aggregate(_buildServer(), _buildSite(id: 'site2', domain: 'other.com'), const DateRangeSel.d30());
    repo.evictSite('srv1', 'example.com');
    await repo.aggregate(_buildServer(), _buildSite(), const DateRangeSel.d30());
    await repo.aggregate(_buildServer(), _buildSite(id: 'site2', domain: 'other.com'), const DateRangeSel.d30());

    expect(fakeApi.aggregateCalls, 3); // example.com twice, other.com once
  });

  test('a fetch is reported once, and not until the rest of its batch lands', () async {
    final Completer<void> aggregateGate = Completer<void>();
    final Completer<void> timeseriesGate = Completer<void>();
    final List<String> reported = <String>[];
    final StatsRepository repo = StatsRepository(
      getApiKey: (String serverId) async => 'key',
      apiFactory: (Server server, String apiKey) => GatedPlausibleApi(aggregateGate.future, timeseriesGate.future),
      onFetched: (Server server) => reported.add(server.id),
    );

    final Future<List<Object>> batch = Future.wait(<Future<Object>>[
      repo.aggregate(_buildServer(), _buildSite(), const DateRangeSel.d30()),
      repo.timeseries(_buildServer(), _buildSite(), const DateRangeSel.d30()),
    ]);

    aggregateGate.complete();
    await pumpEventQueue();
    // Reporting here would write config and re-run the providers, restarting
    // the timeseries call that is still out as a cache miss.
    expect(reported, isEmpty);

    timeseriesGate.complete();
    await batch;

    expect(reported, <String>['srv1']);
  });

  test('a sibling that fails still lets the batch report', () async {
    final Completer<void> aggregateGate = Completer<void>();
    final Completer<void> timeseriesGate = Completer<void>();
    final List<String> reported = <String>[];
    final StatsRepository repo = StatsRepository(
      getApiKey: (String serverId) async => 'key',
      apiFactory: (Server server, String apiKey) => GatedPlausibleApi(aggregateGate.future, timeseriesGate.future),
      onFetched: (Server server) => reported.add(server.id),
    );

    final Future<AggregateStats> ok = repo.aggregate(_buildServer(), _buildSite(), const DateRangeSel.d30());
    final Future<List<TimeseriesPoint>> boom = repo.timeseries(_buildServer(), _buildSite(), const DateRangeSel.d30());

    aggregateGate.complete();
    await pumpEventQueue();
    expect(reported, isEmpty);

    timeseriesGate.completeError(const ServerException(500));
    await expectLater(boom, throwsA(isA<ServerException>()));
    await ok;

    expect(reported, <String>['srv1']);
  });

  group('checkSite', () {
    StatsRepository repoFailing(Map<String, Object> errorsByDomain) => StatsRepository(
      getApiKey: (String serverId) async => 'key',
      apiFactory: (Server server, String apiKey) => _FailingApi(errorsByDomain),
    );

    test('a site the server answers for is ok', () async {
      final SiteCheck result = await repoFailing(
        <String, Object>{},
      ).checkSite(_buildServer(), 'example.com', <String>[]);

      expect(result, SiteCheck.ok);
    });

    test('a 401 while another site still loads means the name is wrong', () async {
      final SiteCheck result = await repoFailing(<String, Object>{
        'exampel.com': const UnauthorizedException(),
      }).checkSite(_buildServer(), 'exampel.com', <String>['example.com']);

      expect(result, SiteCheck.unknownSite);
    });

    test('a site loaded a moment ago is asked again, not read from the cache', () async {
      final Map<String, Object> errors = <String, Object>{};
      final StatsRepository repo = repoFailing(errors);
      final Site known = _buildSite();
      await repo.aggregate(_buildServer(), known, const DateRangeSel.day());

      // The key stops working, as after a wrong one is saved.
      errors[known.domain] = const UnauthorizedException();
      errors['new.example'] = const UnauthorizedException();
      final SiteCheck result = await repo.checkSite(_buildServer(), 'new.example', <String>[known.domain]);

      expect(result, SiteCheck.keyOrSite);
    });

    test('a 401 for every site means the key or the name', () async {
      final SiteCheck result = await repoFailing(<String, Object>{
        'exampel.com': const UnauthorizedException(),
        'example.com': const UnauthorizedException(),
      }).checkSite(_buildServer(), 'exampel.com', <String>['example.com']);

      expect(result, SiteCheck.keyOrSite);
    });

    test('a 401 with no other site to compare means the key or the name', () async {
      final SiteCheck result = await repoFailing(<String, Object>{
        'exampel.com': const UnauthorizedException(),
      }).checkSite(_buildServer(), 'exampel.com', <String>[]);

      expect(result, SiteCheck.keyOrSite);
    });

    test('any other failure leaves the name unchecked', () async {
      final SiteCheck result = await repoFailing(<String, Object>{
        'example.com': const RateLimitedException(),
      }).checkSite(_buildServer(), 'example.com', <String>[]);

      expect(result, SiteCheck.unchecked);
    });
  });

  test('a missing api key throws UnauthorizedException', () async {
    final FakePlausibleApi fakeApi = FakePlausibleApi();
    final StatsRepository repo = StatsRepository(
      getApiKey: (String serverId) async => null,
      apiFactory: (Server server, String apiKey) => fakeApi,
    );

    expect(
      () => repo.aggregate(_buildServer(), _buildSite(), const DateRangeSel.d30()),
      throwsA(isA<UnauthorizedException>()),
    );
  });

  test('goals without a conversion rate get one worked out from the range\'s visitors', () async {
    final _GoalsApi api = _GoalsApi(totalVisitors: 300, rate: null);
    final StatsRepository repo = StatsRepository(
      getApiKey: (String serverId) async => 'key',
      apiFactory: (Server server, String apiKey) => api,
    );

    final BreakdownResult result = await repo.breakdown(
      _buildServer(),
      _buildSite(),
      const DateRangeSel.d30(),
      BreakdownDimension.goal,
    );

    // 20 of 300, to one decimal.
    expect(result.rows.single.conversionRate, 6.7);
    expect(result.rows.single.events, 31);
    expect(result.hasMore, isTrue);
    expect(result.importsSkipped, isTrue);
    expect(api.aggregateCalls, 1);
  });

  test('goals that come with a conversion rate keep it, and cost no extra request', () async {
    final _GoalsApi api = _GoalsApi(totalVisitors: 300, rate: 9.57);
    final StatsRepository repo = StatsRepository(
      getApiKey: (String serverId) async => 'key',
      apiFactory: (Server server, String apiKey) => api,
    );

    final BreakdownResult result = await repo.breakdown(
      _buildServer(),
      _buildSite(),
      const DateRangeSel.d30(),
      BreakdownDimension.goal,
    );

    expect(result.rows.single.conversionRate, 9.57);
    expect(api.aggregateCalls, 0);
  });

  test('goals still load when the visitors for their rate cannot be fetched', () async {
    final _GoalsApi api = _GoalsApi(totalVisitors: 300, rate: null, aggregateError: const RateLimitedException());
    int rateLimited = 0;
    int fetched = 0;
    final StatsRepository repo = StatsRepository(
      getApiKey: (String serverId) async => 'key',
      apiFactory: (Server server, String apiKey) => api,
      onRateLimited: (Server server) => rateLimited++,
      onFetched: (Server server) => fetched++,
    );

    final BreakdownResult result = await repo.breakdown(
      _buildServer(),
      _buildSite(),
      const DateRangeSel.d30(),
      BreakdownDimension.goal,
    );

    expect(result.rows.single.visitors, 20);
    expect(result.rows.single.conversionRate, isNull);
    expect(rateLimited, 1);
    expect(fetched, 1);
  });

  test('a worked-out rate never passes 100% on a total that has gone stale', () async {
    final _GoalsApi api = _GoalsApi(totalVisitors: 14, rate: null);
    final StatsRepository repo = StatsRepository(
      getApiKey: (String serverId) async => 'key',
      apiFactory: (Server server, String apiKey) => api,
    );

    final BreakdownResult result = await repo.breakdown(
      _buildServer(),
      _buildSite(),
      const DateRangeSel.d30(),
      BreakdownDimension.goal,
    );

    expect(result.rows.single.conversionRate, 100);
  });

  test('the same query under other filters is a cache miss', () async {
    final FakePlausibleApi fakeApi = FakePlausibleApi();
    final StatsRepository repo = StatsRepository(
      getApiKey: (String serverId) async => 'secret-key',
      apiFactory: (Server server, String apiKey) => fakeApi,
    );
    StatsFilters on(String page) => StatsFilters.none.adding(<StatsFilter>[StatsFilter('event:page', page)]);

    await repo.aggregate(_buildServer(), _buildSite(), const DateRangeSel.d30());
    await repo.aggregate(_buildServer(), _buildSite(), const DateRangeSel.d30(), filters: on('/a'));
    await repo.aggregate(_buildServer(), _buildSite(), const DateRangeSel.d30(), filters: on('/a'));
    await repo.aggregate(_buildServer(), _buildSite(), const DateRangeSel.d30(), filters: on('/b'));

    expect(fakeApi.aggregateCalls, 3);
  });

  test('a worked-out conversion rate is measured without the goal filter', () async {
    final _GoalsApi api = _GoalsApi(totalVisitors: 200, rate: null);
    final StatsRepository repo = StatsRepository(
      getApiKey: (String serverId) async => 'secret-key',
      apiFactory: (Server server, String apiKey) => api,
    );

    await repo.breakdown(
      _buildServer(),
      _buildSite(),
      const DateRangeSel.d30(),
      BreakdownDimension.goal,
      filters: StatsFilters.none.adding(<StatsFilter>[
        const StatsFilter('event:goal', 'Signup'),
        const StatsFilter('visit:country', 'DE'),
      ]),
    );

    expect(api.aggregateFilters.single.items, <StatsFilter>[const StatsFilter('visit:country', 'DE')]);
  });
}
