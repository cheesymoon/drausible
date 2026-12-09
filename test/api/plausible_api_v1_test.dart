import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

import 'package:drausible/src/api/api_exception.dart';
import 'package:drausible/src/api/plausible_api_v1.dart';
import 'package:drausible/src/models/date_range.dart';
import 'package:drausible/src/models/stats.dart';

Future<String> _fixture(String name) => File('test/fixtures/$name').readAsString();

void main() {
  group('request shape', () {
    test('aggregate gets the aggregate route with site_id/period/metrics and the auth header', () async {
      http.Request? captured;
      final MockClient client = MockClient((http.Request request) async {
        captured = request;
        return http.Response(await _fixture('v1_aggregate.json'), 200);
      });
      final PlausibleApiV1 api = PlausibleApiV1(client, Uri.parse('https://plausible.example.org'), 'secret-key');

      final AggregateStats stats = await api.aggregate('example.com', const DateRangeSel.d30());

      expect(captured!.method, 'GET');
      expect(captured!.url.path, '/api/v1/stats/aggregate');
      expect(captured!.headers['Authorization'], 'Bearer secret-key');
      expect(
        captured!.url.queryParameters,
        equals(<String, String>{
          'site_id': 'example.com',
          'period': '30d',
          'with_imported': 'true',
          'metrics': 'visitors,pageviews,bounce_rate,visit_duration,visits,views_per_visit',
        }),
      );
      // A preset carries its own window, so no date parameter goes out.
      expect(captured!.url.queryParameters.containsKey('date'), isFalse);
      expect(stats.visitors, 1423);
      expect(stats.visits, 1398);
      expect(stats.pageviews, 3211);
      expect(stats.viewsPerVisit, 2.3);
      expect(stats.bounceRate, 47.0);
      expect(stats.visitDurationSeconds, 161);
    });

    test('a server that rejects the newer metrics is retried with the classic four', () async {
      final List<http.Request> requests = <http.Request>[];
      final MockClient client = MockClient((http.Request request) async {
        requests.add(request);
        final String metrics = request.url.queryParameters['metrics'] ?? '';
        // What a server older than these two metrics answers.
        if (metrics.contains('views_per_visit')) {
          return http.Response('{"error":"The metric `views_per_visit` is not recognized."}', 400);
        }
        return http.Response(
          '{"results":{"visitors":{"value":12},"pageviews":{"value":30},'
          '"bounce_rate":{"value":40},"visit_duration":{"value":90}}}',
          200,
        );
      });
      final PlausibleApiV1 api = PlausibleApiV1(client, Uri.parse('https://plausible.example.org'), 'secret-key');

      final AggregateStats stats = await api.aggregate('example.com', const DateRangeSel.d30());

      expect(requests, hasLength(2));
      expect(requests[0].url.queryParameters['metrics'], contains('views_per_visit'));
      expect(requests[1].url.queryParameters['metrics'], 'visitors,pageviews,bounce_rate,visit_duration');
      // The four it does report survive; the two it cannot are left unset so
      // the dashboard drops those cards rather than inventing a zero.
      expect(stats.visitors, 12);
      expect(stats.pageviews, 30);
      expect(stats.bounceRate, 40.0);
      expect(stats.visitDurationSeconds, 90);
      expect(stats.visits, isNull);
      expect(stats.viewsPerVisit, isNull);

      // Having learned it once, it stops asking.
      await api.aggregate('example.com', const DateRangeSel.d30());
      expect(requests, hasLength(3));
      expect(requests[2].url.queryParameters['metrics'], 'visitors,pageviews,bounce_rate,visit_duration');
    });

    test('a 400 the classic four get as well does not cost the server its newer metrics', () async {
      final List<http.Request> requests = <http.Request>[];
      bool refusing = true;
      final MockClient client = MockClient((http.Request request) async {
        requests.add(request);
        if (refusing) return http.Response('{"error":"Invalid filter"}', 400);
        return http.Response(await _fixture('v1_aggregate.json'), 200);
      });
      final PlausibleApiV1 api = PlausibleApiV1(client, Uri.parse('https://plausible.example.org'), 'secret-key');

      await expectLater(api.aggregate('example.com', const DateRangeSel.d30()), throwsA(isA<ApiException>()));
      expect(requests, hasLength(2));

      refusing = false;
      await api.aggregate('example.com', const DateRangeSel.d30());
      expect(requests, hasLength(3));
      expect(requests[2].url.queryParameters['metrics'], contains('views_per_visit'));
    });

    for (final String empty in <String>['[]', '{}', '{"visitors": {}}']) {
      test('a retry answered with $empty for numbers does not cost the server its newer metrics either', () async {
        final List<http.Request> requests = <http.Request>[];
        bool broken = true;
        final MockClient client = MockClient((http.Request request) async {
          requests.add(request);
          if (!broken) return http.Response(await _fixture('v1_aggregate.json'), 200);
          final String metrics = request.url.queryParameters['metrics'] ?? '';
          return metrics.contains('views_per_visit')
              ? http.Response('{"error":"Bad request"}', 400)
              : http.Response('{"results": $empty}', 200);
        });
        final PlausibleApiV1 api = PlausibleApiV1(client, Uri.parse('https://plausible.example.org'), 'secret-key');

        try {
          await api.aggregate('example.com', const DateRangeSel.d30());
        } on ServerException {
          // The array is unreadable. The maps read as zeros.
        }

        broken = false;
        await api.aggregate('example.com', const DateRangeSel.d30());
        expect(requests, hasLength(3));
        expect(requests[2].url.queryParameters['metrics'], contains('views_per_visit'));
      });
    }

    test('a trailing slash on the base url does not duplicate', () async {
      http.Request? captured;
      final MockClient client = MockClient((http.Request request) async {
        captured = request;
        return http.Response(await _fixture('v1_aggregate.json'), 200);
      });
      final PlausibleApiV1 api = PlausibleApiV1(client, Uri.parse('https://plausible.example.org/'), 'secret-key');

      await api.aggregate('example.com', const DateRangeSel.d30());

      expect(captured!.url.path, '/api/v1/stats/aggregate');
      expect(captured!.url.toString(), startsWith('https://plausible.example.org/api/v1/stats/aggregate?'));
    });

    test('aggregate reads metrics by key and treats a null one as 0', () async {
      // Keys deliberately out of order, as a server is free to emit them.
      const String body =
          '{"results": {"visit_duration": {"value": 90}, "bounce_rate": {"value": null}, '
          '"views_per_visit": {"value": 1.8}, "pageviews": {"value": 7}, "visits": {"value": 5}, '
          '"visitors": {"value": 4}}}';
      final MockClient client = MockClient((http.Request request) async => http.Response(body, 200));
      final PlausibleApiV1 api = PlausibleApiV1(client, Uri.parse('https://plausible.example.org'), 'secret-key');

      final AggregateStats stats = await api.aggregate('example.com', const DateRangeSel.d30());

      expect(stats.visitors, 4);
      expect(stats.visits, 5);
      expect(stats.pageviews, 7);
      expect(stats.viewsPerVisit, 1.8);
      expect(stats.bounceRate, 0);
      expect(stats.visitDurationSeconds, 90);
    });

    test('timeseries asks for visitors without an interval and parses date/visitors rows', () async {
      http.Request? captured;
      final MockClient client = MockClient((http.Request request) async {
        captured = request;
        return http.Response(await _fixture('v1_timeseries.json'), 200);
      });
      final PlausibleApiV1 api = PlausibleApiV1(client, Uri.parse('https://plausible.example.org'), 'secret-key');

      final List<TimeseriesPoint> points = await api.timeseries('example.com', const DateRangeSel.d7());

      expect(captured!.url.path, '/api/v1/stats/timeseries');
      expect(
        captured!.url.queryParameters,
        equals(<String, String>{
          'site_id': 'example.com',
          'period': '7d',
          'with_imported': 'true',
          'metrics': 'visitors',
        }),
      );
      expect(points, hasLength(3));
      expect(points[0].time, DateTime(2024, 1, 13));
      expect(points[0].visitors, 10);
      expect(points[1].visitors, 0);
      expect(points[2].visitors, 25);
    });

    test('timeseries parses the space-separated timestamps of an hourly day range', () async {
      // Captured from a v1 server: a day range comes back as hourly buckets the
      // server has already zero-filled, so there is nothing to gap-fill here.
      final MockClient client = MockClient(
        (http.Request request) async => http.Response(await _fixture('v1_timeseries_hourly.json'), 200),
      );
      final PlausibleApiV1 api = PlausibleApiV1(client, Uri.parse('https://plausible.example.org'), 'secret-key');

      final List<TimeseriesPoint> points = await api.timeseries('example.com', const DateRangeSel.day());

      expect(points, hasLength(4));
      expect(points.first.time, DateTime(2026, 8, 8));
      expect(points.first.visitors, 0);
      expect(points.last.time, DateTime(2026, 8, 8, 10));
      expect(points.last.visitors, 13);
    });

    test('timeseries reads a null visitors count as 0 and drops a row with no date', () async {
      const String body =
          '{"results": [{"date": "2024-01-13", "visitors": null}, '
          '{"date": null, "visitors": 5}, {"visitors": 9}, {"date": "2024-01-15", "visitors": 25}]}';
      final MockClient client = MockClient((http.Request request) async => http.Response(body, 200));
      final PlausibleApiV1 api = PlausibleApiV1(client, Uri.parse('https://plausible.example.org'), 'secret-key');

      final List<TimeseriesPoint> points = await api.timeseries('example.com', const DateRangeSel.d7());

      expect(points, hasLength(2));
      expect(points[0].time, DateTime(2024, 1, 13));
      expect(points[0].visitors, 0);
      expect(points[1].time, DateTime(2024, 1, 15));
      expect(points[1].visitors, 25);
    });

    test('breakdown drops rows with a null or missing dimension value and keeps the rest', () async {
      // What a server with no GeoIP database sends back.
      const String body =
          '{"results": [{"country": "US", "visitors": 532}, '
          '{"country": null, "visitors": 42}, {"visitors": 17}, '
          '{"country": "", "visitors": 3}, {"country": "DE", "visitors": null}]}';
      final MockClient client = MockClient((http.Request request) async => http.Response(body, 200));
      final PlausibleApiV1 api = PlausibleApiV1(client, Uri.parse('https://plausible.example.org'), 'secret-key');

      final List<BreakdownRow> rows = (await api.breakdown(
        'example.com',
        const DateRangeSel.d30(),
        BreakdownDimension.country,
      )).rows;

      expect(rows, hasLength(2));
      expect(rows[0].name, 'US');
      expect(rows[0].visitors, 532);
      expect(rows[1].name, 'DE');
      expect(rows[1].visitors, 0);
    });

    test('a custom range sends period=custom with the inclusive date pair', () async {
      http.Request? captured;
      final MockClient client = MockClient((http.Request request) async {
        captured = request;
        return http.Response(await _fixture('v1_timeseries.json'), 200);
      });
      final PlausibleApiV1 api = PlausibleApiV1(client, Uri.parse('https://plausible.example.org'), 'secret-key');

      await api.timeseries('example.com', DateRangeSel.custom(DateTime(2024, 1, 3), DateTime(2024, 2, 7)));

      expect(
        captured!.url.queryParameters,
        equals(<String, String>{
          'site_id': 'example.com',
          'period': 'custom',
          'date': '2024-01-03,2024-02-07',
          'with_imported': 'true',
          'metrics': 'visitors',
        }),
      );
    });

    test('breakdown by country sends the property and limit, and reads the post-colon row key', () async {
      http.Request? captured;
      final MockClient client = MockClient((http.Request request) async {
        captured = request;
        return http.Response(await _fixture('v1_breakdown.json'), 200);
      });
      final PlausibleApiV1 api = PlausibleApiV1(client, Uri.parse('https://plausible.example.org'), 'secret-key');

      final List<BreakdownRow> rows = (await api.breakdown(
        'example.com',
        const DateRangeSel.d30(),
        BreakdownDimension.country,
        limit: 10,
      )).rows;

      expect(captured!.url.path, '/api/v1/stats/breakdown');
      expect(
        captured!.url.queryParameters,
        equals(<String, String>{
          'site_id': 'example.com',
          'period': '30d',
          'with_imported': 'true',
          'property': 'visit:country',
          'metrics': 'visitors',
          'limit': '10',
          'page': '1',
        }),
      );
      expect(rows, hasLength(3));
      expect(rows[0].name, 'US');
      expect(rows[0].visitors, 532);
    });

    test('breakdown by page reads rows keyed by "page"', () async {
      const String body = '{"results": [{"page": "/blog", "visitors": 12}]}';
      http.Request? captured;
      final MockClient client = MockClient((http.Request request) async {
        captured = request;
        return http.Response(body, 200);
      });
      final PlausibleApiV1 api = PlausibleApiV1(client, Uri.parse('https://plausible.example.org'), 'secret-key');

      final List<BreakdownRow> rows = (await api.breakdown(
        'example.com',
        const DateRangeSel.d30(),
        BreakdownDimension.page,
      )).rows;

      expect(captured!.url.queryParameters['property'], 'event:page');
      expect(captured!.url.queryParameters['limit'], '15');
      expect(rows.single.name, '/blog');
      expect(rows.single.visitors, 12);
    });

    test('breakdown by entry page reads rows keyed by "entry_page"', () async {
      const String body = '{"results": [{"entry_page": "/landing", "visitors": 7}]}';
      http.Request? captured;
      final MockClient client = MockClient((http.Request request) async {
        captured = request;
        return http.Response(body, 200);
      });
      final PlausibleApiV1 api = PlausibleApiV1(client, Uri.parse('https://plausible.example.org'), 'secret-key');

      final List<BreakdownRow> rows = (await api.breakdown(
        'example.com',
        const DateRangeSel.d30(),
        BreakdownDimension.entryPage,
      )).rows;

      expect(captured!.url.queryParameters['property'], 'visit:entry_page');
      expect(rows.single.name, '/landing');
      expect(rows.single.visitors, 7);
    });

    test('breakdown by UTM source drops the "Direct / None" row of older servers', () async {
      const String body =
          '{"results": [{"utm_source": "Direct / None", "visitors": 900}, {"utm_source": "newsletter", "visitors": 40}]}';
      final MockClient client = MockClient((http.Request request) async => http.Response(body, 200));
      final PlausibleApiV1 api = PlausibleApiV1(client, Uri.parse('https://plausible.example.org'), 'secret-key');

      final List<BreakdownRow> rows = (await api.breakdown(
        'example.com',
        const DateRangeSel.d30(),
        BreakdownDimension.utmSource,
      )).rows;

      expect(rows.single.name, 'newsletter');
      expect(rows.single.visitors, 40);
    });

    test('goals ask for conversions and the rate too', () async {
      http.Request? captured;
      const String body = '{"results": [{"events": 172, "goal": "Signup", "visitors": 54, "conversion_rate": 9.57}]}';
      final MockClient client = MockClient((http.Request request) async {
        captured = request;
        return http.Response(body, 200);
      });
      final PlausibleApiV1 api = PlausibleApiV1(client, Uri.parse('https://plausible.example.org'), 'secret-key');

      final List<BreakdownRow> rows = (await api.breakdown(
        'example.com',
        const DateRangeSel.d30(),
        BreakdownDimension.goal,
      )).rows;

      expect(captured!.url.queryParameters['property'], 'event:goal');
      expect(captured!.url.queryParameters['metrics'], 'visitors,events,conversion_rate');
      expect(rows.single.name, 'Signup');
      expect(rows.single.visitors, 54);
      expect(rows.single.events, 172);
      expect(rows.single.conversionRate, 9.57);
    });

    test('a server that rejects the conversion rate is asked for goals again without it', () async {
      final List<String> asked = <String>[];
      final MockClient client = MockClient((http.Request request) async {
        final String metrics = request.url.queryParameters['metrics']!;
        asked.add(metrics);
        if (metrics.contains('conversion_rate')) return http.Response('{"error": "invalid metric"}', 400);
        return http.Response('{"results": [{"events": 9, "goal": "Signup", "props": [], "visitors": 4}]}', 200);
      });
      final PlausibleApiV1 api = PlausibleApiV1(client, Uri.parse('https://plausible.example.org'), 'secret-key');

      final List<BreakdownRow> rows = (await api.breakdown(
        'example.com',
        const DateRangeSel.d30(),
        BreakdownDimension.goal,
      )).rows;

      expect(asked, <String>['visitors,events,conversion_rate', 'visitors,events']);
      expect(rows.single.visitors, 4);
      expect(rows.single.events, 9);
      expect(rows.single.conversionRate, isNull);

      // The refusal is remembered, so the next page costs one request.
      await api.breakdown('example.com', const DateRangeSel.d30(), BreakdownDimension.goal, page: 2);
      expect(asked.sublist(2), <String>['visitors,events']);
    });

    test('a custom property reads its rows by the property name, colon and all', () async {
      http.Request? captured;
      final MockClient client = MockClient((http.Request request) async {
        captured = request;
        return http.Response('{"results": [{"post:author": "Jane", "visitors": 12}]}', 200);
      });
      final PlausibleApiV1 api = PlausibleApiV1(client, Uri.parse('https://plausible.example.org'), 'secret-key');

      final List<BreakdownRow> rows = (await api.breakdown(
        'example.com',
        const DateRangeSel.d30(),
        const BreakdownDimension.property('post:author'),
      )).rows;

      expect(captured!.url.queryParameters['property'], 'event:props:post:author');
      expect(rows.single.name, 'Jane');
      expect(rows.single.visitors, 12);
    });

    test('a report only v2 has is turned down without asking the server', () async {
      int requests = 0;
      final MockClient client = MockClient((http.Request request) async {
        requests++;
        return http.Response('{"results": []}', 200);
      });
      final PlausibleApiV1 api = PlausibleApiV1(client, Uri.parse('https://plausible.example.org'), 'secret-key');

      await expectLater(
        api.breakdown('example.com', const DateRangeSel.d30(), BreakdownDimension.channel),
        throwsA(isA<UnsupportedReportException>()),
      );
      expect(requests, 0);
    });

    test('a later breakdown page is asked for by its number', () async {
      http.Request? captured;
      final MockClient client = MockClient((http.Request request) async {
        captured = request;
        return http.Response('{"results": []}', 200);
      });
      final PlausibleApiV1 api = PlausibleApiV1(client, Uri.parse('https://plausible.example.org'), 'secret-key');

      await api.breakdown('example.com', const DateRangeSel.d30(), BreakdownDimension.page, limit: 100, page: 3);

      expect(captured!.url.queryParameters['limit'], '100');
      expect(captured!.url.queryParameters['page'], '3');
    });

    test('a breakdown page has more behind it only when the server filled it', () async {
      const String full =
          '{"results": [{"utm_source": "Direct / None", "visitors": 900}, {"utm_source": "newsletter", "visitors": 40}]}';
      const String short = '{"results": [{"utm_source": "twitter", "visitors": 30}]}';
      final List<String> bodies = <String>[full, short];
      int calls = 0;
      final MockClient client = MockClient((http.Request request) async => http.Response(bodies[calls++], 200));
      final PlausibleApiV1 api = PlausibleApiV1(client, Uri.parse('https://plausible.example.org'), 'secret-key');

      final BreakdownResult first = await api.breakdown(
        'example.com',
        const DateRangeSel.d30(),
        BreakdownDimension.utmSource,
        limit: 2,
      );
      final BreakdownResult second = await api.breakdown(
        'example.com',
        const DateRangeSel.d30(),
        BreakdownDimension.utmSource,
        limit: 2,
        page: 2,
      );

      // Two rows came back, so the page was full, whatever is left of it
      // once the placeholder is gone.
      expect(first.rows.map((BreakdownRow r) => r.name), <String>['newsletter']);
      expect(first.hasMore, isTrue);
      expect(second.hasMore, isFalse);
    });

    test('breakdown by source keeps "Direct / None"', () async {
      const String body =
          '{"results": [{"source": "Direct / None", "visitors": 900}, {"source": "Google", "visitors": 40}]}';
      final MockClient client = MockClient((http.Request request) async => http.Response(body, 200));
      final PlausibleApiV1 api = PlausibleApiV1(client, Uri.parse('https://plausible.example.org'), 'secret-key');

      final List<BreakdownRow> rows = (await api.breakdown(
        'example.com',
        const DateRangeSel.d30(),
        BreakdownDimension.source,
      )).rows;

      expect(rows.map((BreakdownRow r) => r.name), <String>['Direct / None', 'Google']);
    });
  });

  group('error mapping', () {
    PlausibleApiV1 apiReturning(int statusCode, String body) {
      final MockClient client = MockClient((http.Request request) async {
        return http.Response(body, statusCode);
      });
      return PlausibleApiV1(client, Uri.parse('https://plausible.example.org'), 'secret-key');
    }

    test('401 throws UnauthorizedException', () {
      final PlausibleApiV1 api = apiReturning(401, '{}');
      expect(() => api.aggregate('example.com', const DateRangeSel.d30()), throwsA(isA<UnauthorizedException>()));
    });

    test('404 throws NotFoundEndpointException', () {
      final PlausibleApiV1 api = apiReturning(404, '{}');
      expect(() => api.aggregate('example.com', const DateRangeSel.d30()), throwsA(isA<NotFoundEndpointException>()));
    });

    test('429 throws RateLimitedException', () {
      final PlausibleApiV1 api = apiReturning(429, '{}');
      expect(() => api.aggregate('example.com', const DateRangeSel.d30()), throwsA(isA<RateLimitedException>()));
    });

    test('500 throws ServerException with the status code', () {
      final PlausibleApiV1 api = apiReturning(500, '{}');
      expect(
        () => api.aggregate('example.com', const DateRangeSel.d30()),
        throwsA(isA<ServerException>().having((ServerException e) => e.statusCode, 'statusCode', 500)),
      );
    });

    test('a 200 with a garbage body throws ServerException', () {
      final PlausibleApiV1 api = apiReturning(200, 'not json');
      expect(
        () => api.aggregate('example.com', const DateRangeSel.d30()),
        throwsA(isA<ServerException>().having((ServerException e) => e.statusCode, 'statusCode', 200)),
      );
    });

    test('a 200 whose results are the wrong shape throws ServerException', () {
      final PlausibleApiV1 api = apiReturning(200, '{"results": []}');
      expect(
        () => api.aggregate('example.com', const DateRangeSel.d30()),
        throwsA(isA<ServerException>().having((ServerException e) => e.statusCode, 'statusCode', 200)),
      );
    });

    test('a thrown SocketException surfaces as a non-proxied NetworkException', () {
      final MockClient client = MockClient((http.Request request) async {
        throw const SocketException('connection refused');
      });
      final PlausibleApiV1 api = PlausibleApiV1(client, Uri.parse('https://plausible.example.org'), 'secret-key');

      expect(
        () => api.aggregate('example.com', const DateRangeSel.d30()),
        throwsA(isA<NetworkException>().having((NetworkException e) => e.isProxied, 'isProxied', false)),
      );
    });

    test('a thrown ClientException surfaces as a NetworkException', () {
      final MockClient client = MockClient((http.Request request) async {
        throw http.ClientException('Connection closed before full header was received');
      });
      final PlausibleApiV1 api = PlausibleApiV1(client, Uri.parse('https://plausible.example.org'), 'secret-key');

      expect(
        () => api.aggregate('example.com', const DateRangeSel.d30()),
        throwsA(isA<NetworkException>().having((NetworkException e) => e.host, 'host', 'plausible.example.org')),
      );
    });

    test('a proxied client flags the bare socks5_proxy Exception as proxied', () {
      final MockClient client = MockClient((http.Request request) async {
        throw Exception('Command handling failed. With error: hostUnreachable');
      });
      final PlausibleApiV1 api = PlausibleApiV1(
        client,
        Uri.parse('https://plausible.example.org'),
        'secret-key',
        isProxied: true,
      );

      expect(
        () => api.aggregate('example.com', const DateRangeSel.d30()),
        throwsA(isA<NetworkException>().having((NetworkException e) => e.isProxied, 'isProxied', true)),
      );
    });
  });

  group('filters', () {
    const String classic =
        '{"results": {"visitors": {"value": 5}, "pageviews": {"value": 7}, '
        '"bounce_rate": {"value": 40}, "visit_duration": {"value": 30}, "visits": {"value": 6}}}';

    test('go out as one filters parameter on every route', () async {
      final List<http.Request> requests = <http.Request>[];
      final MockClient client = MockClient((http.Request request) async {
        requests.add(request);
        return http.Response(request.url.path.endsWith('aggregate') ? classic : '{"results": []}', 200);
      });
      final PlausibleApiV1 api = PlausibleApiV1(client, Uri.parse('https://plausible.example.org'), 'secret-key');
      final StatsFilters filters = StatsFilters.none.adding(<StatsFilter>[
        const StatsFilter('visit:source', 'Hacker News'),
        const StatsFilter('visit:country', 'DE'),
      ]);

      await api.aggregate('example.com', const DateRangeSel.d30(), filters: filters);
      await api.timeseries('example.com', const DateRangeSel.d30(), filters: filters);
      await api.breakdown('example.com', const DateRangeSel.d30(), BreakdownDimension.referrer, filters: filters);

      for (final http.Request request in requests) {
        expect(request.url.queryParameters['filters'], 'visit:source==Hacker News;visit:country==DE');
      }
      expect(requests.last.url.queryParameters['property'], 'visit:referrer');
    });

    test('no filters, no parameter', () async {
      http.Request? captured;
      final MockClient client = MockClient((http.Request request) async {
        captured = request;
        return http.Response(classic, 200);
      });
      final PlausibleApiV1 api = PlausibleApiV1(client, Uri.parse('https://plausible.example.org'), 'secret-key');

      await api.aggregate('example.com', const DateRangeSel.d30());

      expect(captured!.url.queryParameters.containsKey('filters'), isFalse);
    });

    test('a page filter leaves views per visit out without costing the server its newer metrics', () async {
      final List<http.Request> requests = <http.Request>[];
      final MockClient client = MockClient((http.Request request) async {
        requests.add(request);
        if (request.url.queryParameters['filters'] != null &&
            request.url.queryParameters['metrics']!.contains('views_per_visit')) {
          return http.Response(
            '{"error":"Metric `views_per_visit` cannot be queried with a filter on `event:page`."}',
            400,
          );
        }
        return http.Response(classic, 200);
      });
      final PlausibleApiV1 api = PlausibleApiV1(client, Uri.parse('https://plausible.example.org'), 'secret-key');

      final AggregateStats stats = await api.aggregate(
        'example.com',
        const DateRangeSel.d30(),
        filters: StatsFilters.none.adding(<StatsFilter>[const StatsFilter('event:page', '/pricing')]),
      );
      await api.aggregate('example.com', const DateRangeSel.d30());

      expect(requests[0].url.queryParameters['metrics'], 'visitors,pageviews,bounce_rate,visit_duration,visits');
      expect(stats.visits, 6);
      expect(stats.viewsPerVisit, isNull);
      // Still asked for once the filter is gone.
      expect(requests, hasLength(2));
      expect(requests[1].url.queryParameters['metrics'], contains('views_per_visit'));
    });

    test('a warning on the aggregate means imported data was left out', () async {
      final MockClient client = MockClient((http.Request request) async {
        return http.Response(
          '${classic.substring(0, classic.length - 1)}, "warning": "Imported stats are not included"}',
          200,
        );
      });
      final PlausibleApiV1 api = PlausibleApiV1(client, Uri.parse('https://plausible.example.org'), 'secret-key');

      final AggregateStats stats = await api.aggregate('example.com', const DateRangeSel.d30());

      expect(stats.importsSkipped, isTrue);
    });

    for (final StatsFilter filter in <StatsFilter>[
      const StatsFilter('event:goal', 'Signup'),
      const StatsFilter('event:props:author', 'Jane'),
    ]) {
      test('a filter on ${filter.dimension} refused with the per-visit metrics is asked again without them', () async {
        final List<http.Request> requests = <http.Request>[];
        final MockClient client = MockClient((http.Request request) async {
          requests.add(request);
          final Map<String, String> query = request.url.queryParameters;
          if (query.containsKey('filters') && query['metrics']!.contains('bounce_rate')) {
            return http.Response('{"error":"Session metric `bounce_rate` cannot be queried"}', 400);
          }
          return query.containsKey('filters')
              ? http.Response('{"results": {"pageviews": {"value": 0}, "visitors": {"value": 62}}}', 200)
              : http.Response(await _fixture('v1_aggregate.json'), 200);
        });
        final PlausibleApiV1 api = PlausibleApiV1(client, Uri.parse('https://plausible.example.org'), 'secret-key');

        final AggregateStats stats = await api.aggregate(
          'example.com',
          const DateRangeSel.d30(),
          filters: StatsFilters.none.adding(<StatsFilter>[filter]),
        );

        expect(requests, hasLength(2));
        expect(requests[1].url.queryParameters['metrics'], 'visitors,pageviews');
        expect(requests[1].url.queryParameters['filters'], '${filter.dimension}==${filter.value}');
        expect(stats.visitors, 62);
        expect(stats.visitDurationSeconds, isNull);
        expect(stats.visits, isNull);
        expect(stats.bounceRate, isNull);

        // The refusal was about the filter, not about the newer metrics.
        await api.aggregate('example.com', const DateRangeSel.d30());
        expect(requests[2].url.queryParameters['metrics'], contains('views_per_visit'));
      });
    }

    test('a warning on a breakdown means the same for its rows', () async {
      Future<bool> skipped(String body) async {
        final MockClient client = MockClient((http.Request request) async => http.Response(body, 200));
        final PlausibleApiV1 api = PlausibleApiV1(client, Uri.parse('https://plausible.example.org'), 'secret-key');
        return (await api.breakdown(
          'example.com',
          const DateRangeSel.d30(),
          BreakdownDimension.country,
        )).importsSkipped;
      }

      const String rows = '"results": [{"country": "DE", "visitors": 4}]';
      expect(await skipped('{$rows, "warning": "Imported stats are not included"}'), isTrue);
      expect(await skipped('{$rows}'), isFalse);
    });
  });
}
