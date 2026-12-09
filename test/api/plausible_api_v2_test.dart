import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

import 'package:drausible/src/api/api_exception.dart';
import 'package:drausible/src/api/plausible_api_v2.dart';
import 'package:drausible/src/models/date_range.dart';
import 'package:drausible/src/models/stats.dart';

Future<String> _fixture(String name) => File('test/fixtures/$name').readAsString();

void main() {
  group('request shape', () {
    test('aggregate posts site_id/metrics/date_range with the auth header', () async {
      http.Request? captured;
      final MockClient client = MockClient((http.Request request) async {
        captured = request;
        return http.Response(await _fixture('v2_aggregate.json'), 200);
      });
      final PlausibleApiV2 api = PlausibleApiV2(client, Uri.parse('https://plausible.example.org'), 'secret-key');

      final AggregateStats stats = await api.aggregate('example.com', const DateRangeSel.d30());

      expect(captured!.method, 'POST');
      expect(captured!.url.toString(), 'https://plausible.example.org/api/v2/query');
      expect(captured!.headers['Authorization'], 'Bearer secret-key');
      expect(captured!.headers['Content-Type'], contains('application/json'));
      expect(
        jsonDecode(captured!.body),
        equals(<String, dynamic>{
          'site_id': 'example.com',
          'metrics': <String>['visitors', 'visits', 'pageviews', 'views_per_visit', 'bounce_rate', 'visit_duration'],
          'date_range': '30d',
          'include': <String, dynamic>{'imports': true},
        }),
      );
      expect(stats.visitors, 1423);
      expect(stats.visits, 1398);
      expect(stats.pageviews, 3211);
      expect(stats.viewsPerVisit, 2.3);
      expect(stats.bounceRate, 47.3);
      expect(stats.visitDurationSeconds, 161);
    });

    test('a trailing slash on the base url does not duplicate', () async {
      http.Request? captured;
      final MockClient client = MockClient((http.Request request) async {
        captured = request;
        return http.Response(await _fixture('v2_aggregate.json'), 200);
      });
      final PlausibleApiV2 api = PlausibleApiV2(client, Uri.parse('https://plausible.example.org/'), 'secret-key');

      await api.aggregate('example.com', const DateRangeSel.d30());

      expect(captured!.url.toString(), 'https://plausible.example.org/api/v2/query');
    });

    test('timeseries for a day range requests time:hour and gap-fills the missing hour', () async {
      http.Request? captured;
      final MockClient client = MockClient((http.Request request) async {
        captured = request;
        return http.Response(await _fixture('v2_timeseries.json'), 200);
      });
      final PlausibleApiV2 api = PlausibleApiV2(client, Uri.parse('https://plausible.example.org'), 'secret-key');

      final List<TimeseriesPoint> points = await api.timeseries('example.com', const DateRangeSel.day());

      expect(
        jsonDecode(captured!.body),
        equals(<String, dynamic>{
          'site_id': 'example.com',
          'metrics': <String>['visitors'],
          'date_range': 'day',
          'dimensions': <String>['time:hour'],
          'include': <String, dynamic>{'time_labels': true, 'imports': true},
        }),
      );
      expect(points, hasLength(3));
      expect(points[0].visitors, 10);
      expect(points[1].visitors, 0); // gap-filled: no results row for this label
      expect(points[2].visitors, 25);
    });

    test('timeseries for a custom range sends the from/to pair and the plain time dimension', () async {
      http.Request? captured;
      final MockClient client = MockClient((http.Request request) async {
        captured = request;
        return http.Response(await _fixture('v2_timeseries.json'), 200);
      });
      final PlausibleApiV2 api = PlausibleApiV2(client, Uri.parse('https://plausible.example.org'), 'secret-key');

      await api.timeseries('example.com', DateRangeSel.custom(DateTime(2024, 1, 3), DateTime(2024, 2, 7)));

      expect(
        jsonDecode(captured!.body),
        equals(<String, dynamic>{
          'site_id': 'example.com',
          'metrics': <String>['visitors'],
          'date_range': <String>['2024-01-03', '2024-02-07'],
          'dimensions': <String>['time'],
          'include': <String, dynamic>{'time_labels': true, 'imports': true},
        }),
      );
    });

    test('the last 24 hours go out as exact times, without whole imported days', () async {
      final List<Map<String, dynamic>> bodies = <Map<String, dynamic>>[];
      final MockClient client = MockClient((http.Request request) async {
        bodies.add(jsonDecode(request.body) as Map<String, dynamic>);
        final Map<String, dynamic> body = bodies.last;
        if (body.containsKey('dimensions') && (body['dimensions'] as List<dynamic>).contains('time:hour')) {
          return http.Response(await _fixture('v2_timeseries.json'), 200);
        }
        if (body.containsKey('dimensions')) return http.Response('{"results": [], "meta": {}}', 200);
        return http.Response(await _fixture('v2_aggregate.json'), 200);
      });
      final PlausibleApiV2 api = PlausibleApiV2(client, Uri.parse('https://plausible.example.org'), 'secret-key');
      final DateRangeSel range = DateRangeSel.last24h(DateTime.utc(2026, 12, 9, 10, 30));

      await api.aggregate('example.com', range);
      await api.timeseries('example.com', range);
      await api.breakdown('example.com', range, BreakdownDimension.page);

      for (final Map<String, dynamic> body in bodies) {
        expect(body['date_range'], <String>['2026-12-08T11:00:00Z', '2026-12-09T10:59:59Z']);
        expect((body['include'] as Map<String, dynamic>)['imports'], isFalse);
      }
      expect(bodies, hasLength(3));
    });

    test('breakdown by country requests the limit and dimension', () async {
      http.Request? captured;
      final MockClient client = MockClient((http.Request request) async {
        captured = request;
        return http.Response(await _fixture('v2_breakdown.json'), 200);
      });
      final PlausibleApiV2 api = PlausibleApiV2(client, Uri.parse('https://plausible.example.org'), 'secret-key');

      final List<BreakdownRow> rows = (await api.breakdown(
        'example.com',
        const DateRangeSel.d30(),
        BreakdownDimension.country,
        limit: 10,
      )).rows;

      expect(
        jsonDecode(captured!.body),
        equals(<String, dynamic>{
          'site_id': 'example.com',
          'metrics': <String>['visitors'],
          'date_range': '30d',
          'dimensions': <String>['visit:country'],
          'order_by': <List<String>>[
            <String>['visitors', 'desc'],
            <String>['visit:country', 'asc'],
          ],
          'pagination': <String, dynamic>{'limit': 10, 'offset': 0},
          'include': <String, dynamic>{'imports': true},
        }),
      );
      expect(rows, hasLength(3));
      expect(rows[0].name, 'US');
      expect(rows[0].visitors, 532);
    });

    test('a custom property is asked for by its name and keeps its "(none)" row', () async {
      http.Request? captured;
      final MockClient client = MockClient((http.Request request) async {
        captured = request;
        return http.Response(
          '{"results": [{"dimensions": ["(none)"], "metrics": [90]}, {"dimensions": ["Jane"], "metrics": [12]}]}',
          200,
        );
      });
      final PlausibleApiV2 api = PlausibleApiV2(client, Uri.parse('https://plausible.example.org'), 'secret-key');

      final List<BreakdownRow> rows = (await api.breakdown(
        'example.com',
        const DateRangeSel.d30(),
        const BreakdownDimension.property('author'),
      )).rows;

      final Map<String, dynamic> body = jsonDecode(captured!.body) as Map<String, dynamic>;
      expect(body['dimensions'], <String>['event:props:author']);
      expect(body['order_by'], <List<String>>[
        <String>['visitors', 'desc'],
        <String>['event:props:author', 'asc'],
      ]);
      expect(rows.map((BreakdownRow row) => row.name), <String>['(none)', 'Jane']);
    });

    test('breakdown by UTM medium drops the row for untagged visits', () async {
      const String body =
          '{"results": [{"dimensions": ["(not set)"], "metrics": [900]}, {"dimensions": ["email"], "metrics": [40]}]}';
      http.Request? captured;
      final MockClient client = MockClient((http.Request request) async {
        captured = request;
        return http.Response(body, 200);
      });
      final PlausibleApiV2 api = PlausibleApiV2(client, Uri.parse('https://plausible.example.org'), 'secret-key');

      final List<BreakdownRow> rows = (await api.breakdown(
        'example.com',
        const DateRangeSel.d30(),
        BreakdownDimension.utmMedium,
      )).rows;

      expect(jsonDecode(captured!.body)['dimensions'], <String>['visit:utm_medium']);
      expect(rows.single.name, 'email');
      expect(rows.single.visitors, 40);
    });

    test('a later breakdown page is asked for by its offset', () async {
      http.Request? captured;
      final MockClient client = MockClient((http.Request request) async {
        captured = request;
        return http.Response('{"results": []}', 200);
      });
      final PlausibleApiV2 api = PlausibleApiV2(client, Uri.parse('https://plausible.example.org'), 'secret-key');

      await api.breakdown('example.com', const DateRangeSel.d30(), BreakdownDimension.page, limit: 100, page: 3);

      expect(jsonDecode(captured!.body)['pagination'], <String, dynamic>{'limit': 100, 'offset': 200});
    });

    test('a breakdown page has more behind it only when the server filled it', () async {
      const String full =
          '{"results": [{"dimensions": ["(not set)"], "metrics": [900]}, {"dimensions": ["email"], "metrics": [40]}]}';
      const String short = '{"results": [{"dimensions": ["cpc"], "metrics": [30]}]}';
      final List<String> bodies = <String>[full, short];
      int calls = 0;
      final MockClient client = MockClient((http.Request request) async => http.Response(bodies[calls++], 200));
      final PlausibleApiV2 api = PlausibleApiV2(client, Uri.parse('https://plausible.example.org'), 'secret-key');

      final BreakdownResult first = await api.breakdown(
        'example.com',
        const DateRangeSel.d30(),
        BreakdownDimension.utmMedium,
        limit: 2,
      );
      final BreakdownResult second = await api.breakdown(
        'example.com',
        const DateRangeSel.d30(),
        BreakdownDimension.utmMedium,
        limit: 2,
        page: 2,
      );

      // Two rows came back, so the page was full, whatever is left of it
      // once the placeholder is gone.
      expect(first.rows.map((BreakdownRow r) => r.name), <String>['email']);
      expect(first.hasMore, isTrue);
      expect(second.hasMore, isFalse);
    });

    test('breakdown by browser keeps its "(not set)" row', () async {
      const String body =
          '{"results": [{"dimensions": ["Chrome"], "metrics": [350]}, {"dimensions": ["(not set)"], "metrics": [35]}]}';
      final MockClient client = MockClient((http.Request request) async => http.Response(body, 200));
      final PlausibleApiV2 api = PlausibleApiV2(client, Uri.parse('https://plausible.example.org'), 'secret-key');

      final List<BreakdownRow> rows = (await api.breakdown(
        'example.com',
        const DateRangeSel.d30(),
        BreakdownDimension.browser,
      )).rows;

      expect(rows.map((BreakdownRow r) => r.name), <String>['Chrome', '(not set)']);
    });

    test('browser versions ask for the browser too and name each row with both', () async {
      http.Request? captured;
      const String body =
          '{"results": [{"dimensions": ["Chrome", "156.0"], "metrics": [46]}, '
          '{"dimensions": ["Firefox", "(not set)"], "metrics": [3]}, '
          '{"dimensions": ["(not set)", "(not set)"], "metrics": [2]}]}';
      final MockClient client = MockClient((http.Request request) async {
        captured = request;
        return http.Response(body, 200);
      });
      final PlausibleApiV2 api = PlausibleApiV2(client, Uri.parse('https://plausible.example.org'), 'secret-key');

      final List<BreakdownRow> rows = (await api.breakdown(
        'example.com',
        const DateRangeSel.d30(),
        BreakdownDimension.browserVersion,
      )).rows;

      final Map<String, dynamic> sent = jsonDecode(captured!.body) as Map<String, dynamic>;
      expect(sent['dimensions'], <String>['visit:browser', 'visit:browser_version']);
      expect(sent['order_by'], <List<String>>[
        <String>['visitors', 'desc'],
        <String>['visit:browser', 'asc'],
        <String>['visit:browser_version', 'asc'],
      ]);
      expect(rows.map((BreakdownRow r) => r.name), <String>['Chrome 156.0', 'Firefox (not set)', '(not set)']);
    });

    test('scroll depth is a second metric on the pages, null where nothing was measured', () async {
      http.Request? captured;
      const String body =
          '{"results": [{"dimensions": ["/"], "metrics": [190, 60]}, {"dimensions": ["/quiet"], "metrics": [2, null]}]}';
      final MockClient client = MockClient((http.Request request) async {
        captured = request;
        return http.Response(body, 200);
      });
      final PlausibleApiV2 api = PlausibleApiV2(client, Uri.parse('https://plausible.example.org'), 'secret-key');

      final List<BreakdownRow> rows = (await api.breakdown(
        'example.com',
        const DateRangeSel.d30(),
        BreakdownDimension.scrollDepth,
      )).rows;

      final Map<String, dynamic> sent = jsonDecode(captured!.body) as Map<String, dynamic>;
      expect(sent['metrics'], <String>['visitors', 'scroll_depth']);
      expect(sent['dimensions'], <String>['event:page']);
      expect(rows.first.visitors, 190);
      expect(rows.first.metric, 60);
      expect(rows.last.metric, isNull);
    });

    test('goals ask for conversions and the rate too, and are not ordered by name', () async {
      http.Request? captured;
      const String body =
          '{"results": [{"dimensions": ["Signup"], "metrics": [54, 172, 9.57]}, '
          '{"dimensions": ["Download"], "metrics": [16, 43, 2.84]}]}';
      final MockClient client = MockClient((http.Request request) async {
        captured = request;
        return http.Response(body, 200);
      });
      final PlausibleApiV2 api = PlausibleApiV2(client, Uri.parse('https://plausible.example.org'), 'secret-key');

      final List<BreakdownRow> rows = (await api.breakdown(
        'example.com',
        const DateRangeSel.d30(),
        BreakdownDimension.goal,
      )).rows;

      final Map<String, dynamic> sent = jsonDecode(captured!.body) as Map<String, dynamic>;
      expect(sent['metrics'], <String>['visitors', 'events', 'conversion_rate']);
      expect(sent['dimensions'], <String>['event:goal']);
      // The server answers 400 to an order_by on event:goal.
      expect(sent['order_by'], <List<String>>[
        <String>['visitors', 'desc'],
      ]);
      expect(rows.first.name, 'Signup');
      expect(rows.first.visitors, 54);
      expect(rows.first.events, 172);
      expect(rows.first.conversionRate, 9.57);
      expect(rows.last.name, 'Download');
    });

    test('a goal row short of a number keeps the ones it has', () async {
      const String body =
          '{"results": [{"dimensions": ["Signup"], "metrics": [54, 172]}, '
          '{"dimensions": ["Download"], "metrics": [16, null, 2.84]}]}';
      final MockClient client = MockClient((http.Request request) async => http.Response(body, 200));
      final PlausibleApiV2 api = PlausibleApiV2(client, Uri.parse('https://plausible.example.org'), 'secret-key');

      final List<BreakdownRow> rows = (await api.breakdown(
        'example.com',
        const DateRangeSel.d30(),
        BreakdownDimension.goal,
      )).rows;

      expect(rows.first.events, 172);
      expect(rows.first.conversionRate, isNull);
      expect(rows.last.events, isNull);
      expect(rows.last.conversionRate, 2.84);
    });

    test('regions that are one nameless row mean the server has no city database', () {
      const String body = '{"results": [{"dimensions": [""], "metrics": [564]}]}';
      final MockClient client = MockClient((http.Request request) async => http.Response(body, 200));
      final PlausibleApiV2 api = PlausibleApiV2(client, Uri.parse('https://plausible.example.org'), 'secret-key');

      expect(
        api.breakdown('example.com', const DateRangeSel.d30(), BreakdownDimension.region),
        throwsA(isA<UnsupportedReportException>()),
      );
    });

    test('regions with a nameless row among named ones just lose that row', () async {
      const String body =
          '{"results": [{"dimensions": [""], "metrics": [50]}, {"dimensions": ["Bavaria"], "metrics": [40]}]}';
      final MockClient client = MockClient((http.Request request) async => http.Response(body, 200));
      final PlausibleApiV2 api = PlausibleApiV2(client, Uri.parse('https://plausible.example.org'), 'secret-key');

      final List<BreakdownRow> rows = (await api.breakdown(
        'example.com',
        const DateRangeSel.d30(),
        BreakdownDimension.region,
      )).rows;

      expect(rows.single.name, 'Bavaria');
    });

    test('no regions at all is an empty report, not a missing one', () async {
      final MockClient client = MockClient((http.Request request) async => http.Response('{"results": []}', 200));
      final PlausibleApiV2 api = PlausibleApiV2(client, Uri.parse('https://plausible.example.org'), 'secret-key');

      final BreakdownResult result = await api.breakdown(
        'example.com',
        const DateRangeSel.d30(),
        BreakdownDimension.region,
      );

      expect(result.rows, isEmpty);
    });

    test('a breakdown the server refuses with a 400 is a report it does not have', () {
      final MockClient client = MockClient(
        (http.Request request) async =>
            http.Response('{"error": "#/dimensions/0: Invalid dimension \\"visit:channel\\""}', 400),
      );
      final PlausibleApiV2 api = PlausibleApiV2(client, Uri.parse('https://plausible.example.org'), 'secret-key');

      expect(
        api.breakdown('example.com', const DateRangeSel.d30(), BreakdownDimension.channel),
        throwsA(isA<UnsupportedReportException>()),
      );
    });
  });

  group('error mapping', () {
    PlausibleApiV2 apiReturning(int statusCode, String body) {
      final MockClient client = MockClient((http.Request request) async {
        return http.Response(body, statusCode);
      });
      return PlausibleApiV2(client, Uri.parse('https://plausible.example.org'), 'secret-key');
    }

    test('401 throws UnauthorizedException', () {
      final PlausibleApiV2 api = apiReturning(401, '{}');
      expect(() => api.aggregate('example.com', const DateRangeSel.d30()), throwsA(isA<UnauthorizedException>()));
    });

    test('404 throws NotFoundEndpointException', () {
      final PlausibleApiV2 api = apiReturning(404, '{}');
      expect(() => api.aggregate('example.com', const DateRangeSel.d30()), throwsA(isA<NotFoundEndpointException>()));
    });

    test('429 throws RateLimitedException', () {
      final PlausibleApiV2 api = apiReturning(429, '{}');
      expect(() => api.aggregate('example.com', const DateRangeSel.d30()), throwsA(isA<RateLimitedException>()));
    });

    test('500 throws ServerException with the status code', () {
      final PlausibleApiV2 api = apiReturning(500, '{}');
      expect(
        () => api.aggregate('example.com', const DateRangeSel.d30()),
        throwsA(isA<ServerException>().having((ServerException e) => e.statusCode, 'statusCode', 500)),
      );
    });

    test('a null metric in a zero-traffic range reads as 0, not an error', () async {
      // views/visit is a ratio, so an empty range is exactly where a server has
      // nothing to divide and answers null.
      final PlausibleApiV2 api = apiReturning(200, '{"results":[{"metrics":[0,0,0,null,0,0]}]}');

      final AggregateStats stats = await api.aggregate('example.com', const DateRangeSel.d30());

      expect(stats.visitors, 0);
      expect(stats.viewsPerVisit, 0);
    });

    test('a 200 with a garbage body throws ServerException', () {
      final PlausibleApiV2 api = apiReturning(200, 'not json');
      expect(
        () => api.aggregate('example.com', const DateRangeSel.d30()),
        throwsA(isA<ServerException>().having((ServerException e) => e.statusCode, 'statusCode', 200)),
      );
    });

    test('a thrown SocketException surfaces as a non-proxied NetworkException', () {
      final MockClient client = MockClient((http.Request request) async {
        throw const SocketException('connection refused');
      });
      final PlausibleApiV2 api = PlausibleApiV2(client, Uri.parse('https://plausible.example.org'), 'secret-key');

      expect(
        () => api.aggregate('example.com', const DateRangeSel.d30()),
        throwsA(isA<NetworkException>().having((NetworkException e) => e.isProxied, 'isProxied', false)),
      );
    });

    test('a thrown ClientException surfaces as a NetworkException', () {
      final MockClient client = MockClient((http.Request request) async {
        throw http.ClientException('Connection closed before full header was received');
      });
      final PlausibleApiV2 api = PlausibleApiV2(client, Uri.parse('https://plausible.example.org'), 'secret-key');

      expect(
        () => api.aggregate('example.com', const DateRangeSel.d30()),
        throwsA(isA<NetworkException>().having((NetworkException e) => e.host, 'host', 'plausible.example.org')),
      );
    });

    test('the bare Exception socks5_proxy throws surfaces as a NetworkException', () {
      final MockClient client = MockClient((http.Request request) async {
        throw Exception('Command handling failed. With error: hostUnreachable');
      });
      final PlausibleApiV2 api = PlausibleApiV2(client, Uri.parse('https://plausible.example.org'), 'secret-key');

      expect(() => api.aggregate('example.com', const DateRangeSel.d30()), throwsA(isA<NetworkException>()));
    });

    test('a proxied client flags its NetworkException as proxied', () {
      final MockClient client = MockClient((http.Request request) async {
        throw Exception('Command handling failed. With error: hostUnreachable');
      });
      final PlausibleApiV2 api = PlausibleApiV2(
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
    final StatsFilters source = StatsFilters.none.adding(<StatsFilter>[const StatsFilter('visit:source', 'Google')]);
    final StatsFilters page = StatsFilters.none.adding(<StatsFilter>[const StatsFilter('event:page', '/pricing')]);

    Future<Map<String, dynamic>> bodyOf(Future<void> Function(PlausibleApiV2 api) call, String response) async {
      http.Request? captured;
      final MockClient client = MockClient((http.Request request) async {
        captured = request;
        return http.Response(response, 200);
      });
      await call(PlausibleApiV2(client, Uri.parse('https://plausible.example.org'), 'secret-key'));
      return jsonDecode(captured!.body) as Map<String, dynamic>;
    }

    const List<dynamic> wire = <dynamic>[
      <dynamic>[
        'is',
        'visit:source',
        <String>['Google'],
      ],
    ];

    test('go out with the aggregate, the timeseries and the breakdown', () async {
      final Map<String, dynamic> aggregate = await bodyOf(
        (PlausibleApiV2 api) => api.aggregate('example.com', const DateRangeSel.d30(), filters: source),
        await _fixture('v2_aggregate.json'),
      );
      final Map<String, dynamic> timeseries = await bodyOf(
        (PlausibleApiV2 api) => api.timeseries('example.com', const DateRangeSel.d30(), filters: source),
        '{"results": [], "meta": {"time_labels": []}}',
      );
      final Map<String, dynamic> breakdown = await bodyOf(
        (PlausibleApiV2 api) =>
            api.breakdown('example.com', const DateRangeSel.d30(), BreakdownDimension.referrer, filters: source),
        '{"results": []}',
      );

      expect(aggregate['filters'], wire);
      expect(timeseries['filters'], wire);
      expect(breakdown['filters'], wire);
      expect(breakdown['dimensions'], <String>['visit:referrer']);
    });

    test('a page filter leaves views per visit out, which the server refuses with one', () async {
      late AggregateStats stats;
      final Map<String, dynamic> body = await bodyOf((PlausibleApiV2 api) async {
        stats = await api.aggregate('example.com', const DateRangeSel.d30(), filters: page);
      }, '{"results": [{"metrics": [10, 12, 30, 40, 55], "dimensions": []}]}');

      expect(body['metrics'], <String>['visitors', 'visits', 'pageviews', 'bounce_rate', 'visit_duration']);
      expect(stats.visitors, 10);
      expect(stats.visits, 12);
      expect(stats.pageviews, 30);
      expect(stats.viewsPerVisit, isNull);
      expect(stats.bounceRate, 40);
      expect(stats.visitDurationSeconds, 55);
    });

    test('imports left out over the filters are flagged, and only those', () async {
      Future<bool> skipped(String reason) async {
        late AggregateStats stats;
        await bodyOf(
          (PlausibleApiV2 api) async {
            stats = await api.aggregate('example.com', const DateRangeSel.d30(), filters: source);
          },
          '{"results": [{"metrics": [1, 1, 1, 1, 1, 1], "dimensions": []}], '
          '"meta": {"imports_included": false, "imports_skip_reason": "$reason"}}',
        );
        return stats.importsSkipped;
      }

      expect(await skipped('unsupported_query'), isTrue);
      expect(await skipped('no_imported_data'), isFalse);
      expect(await skipped('unsupported_interval'), isFalse);
    });

    test('a breakdown built without the imports is flagged, for that reason only', () async {
      Future<bool> skipped(String reason) async {
        late BreakdownResult result;
        await bodyOf(
          (PlausibleApiV2 api) async {
            result = await api.breakdown(
              'example.com',
              const DateRangeSel.d30(),
              BreakdownDimension.country,
              filters: source,
            );
          },
          '{"results": [{"metrics": [4], "dimensions": ["DE"]}], '
          '"meta": {"imports_included": false, "imports_skip_reason": "$reason"}}',
        );
        return result.importsSkipped;
      }

      expect(await skipped('unsupported_query'), isTrue);
      expect(await skipped('no_imported_data'), isFalse);
    });

    test('a version row keeps the browser and the version apart for filtering', () async {
      final MockClient client = MockClient((http.Request request) async {
        return http.Response('{"results": [{"metrics": [7], "dimensions": ["Chrome", "120.0"]}]}', 200);
      });
      final PlausibleApiV2 api = PlausibleApiV2(client, Uri.parse('https://plausible.example.org'), 'secret-key');

      final BreakdownResult result = await api.breakdown(
        'example.com',
        const DateRangeSel.d30(),
        BreakdownDimension.browserVersion,
      );

      expect(result.rows.single.name, 'Chrome 120.0');
      expect(result.rows.single.parts, <String>['Chrome', '120.0']);
    });

    test('one nameless region under a filter is an empty report, not a missing one', () async {
      const String body = '{"results": [{"dimensions": [""], "metrics": [3]}]}';
      final MockClient client = MockClient((http.Request request) async => http.Response(body, 200));
      final PlausibleApiV2 api = PlausibleApiV2(client, Uri.parse('https://plausible.example.org'), 'secret-key');

      final BreakdownResult result = await api.breakdown(
        'example.com',
        const DateRangeSel.d30(),
        BreakdownDimension.region,
        filters: source,
      );

      expect(result.rows, isEmpty);
    });
  });
}
