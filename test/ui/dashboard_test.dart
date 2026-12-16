import 'dart:async';

import 'package:fl_chart/fl_chart.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:intl/intl.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:drausible/src/api/api_exception.dart';
import 'package:drausible/src/models/date_range.dart';
import 'package:drausible/src/models/server.dart';
import 'package:drausible/src/models/site.dart';
import 'package:drausible/src/models/stats.dart';
import 'package:drausible/src/providers/config_providers.dart';
import 'package:drausible/src/providers/stats_providers.dart';
import 'package:drausible/src/repositories/config_repository.dart';
import 'package:drausible/src/ui/screens/dashboard_screen.dart';
import 'package:drausible/src/ui/screens/server_edit_screen.dart';
import 'package:drausible/src/ui/widgets/edge_fade.dart';

const String _serverId = 'srv1';
const String _siteId = 'site1';

/// Stands in for the stored config, so an error can find the server it
/// belongs to. The other tests leave it empty, which is what a server deleted
/// under an open dashboard looks like.
class _StoredConfig extends ConfigNotifier {
  _StoredConfig({this.apiVersion = ApiVersion.unknown});

  final ApiVersion apiVersion;

  @override
  ConfigState build() => ConfigState(
    servers: <Server>[
      Server(
        id: _serverId,
        name: 'My server',
        baseUrl: Uri.parse('https://plausible.example.org'),
        apiVersion: apiVersion,
      ),
    ],
  );
}

/// A stored config with the site in it, whose property names can be edited.
class _SiteConfig extends ConfigNotifier {
  _SiteConfig({this.properties = const <String>[], this.apiVersion});

  final List<String> properties;

  /// The server it is on, if it is stored too.
  final ApiVersion? apiVersion;

  @override
  ConfigState build() => ConfigState(
    servers: <Server>[
      if (apiVersion case final ApiVersion version)
        Server(
          id: _serverId,
          name: 'My server',
          baseUrl: Uri.parse('https://plausible.example.org'),
          apiVersion: version,
        ),
    ],
    sites: <Site>[Site(id: _siteId, serverId: _serverId, domain: 'example.com', properties: properties)],
  );

  @override
  Future<void> updateSite(Site site) async {
    state = ConfigState(servers: state.servers, sites: <Site>[site]);
  }
}

OverviewData _fakeOverview({int visitors = 1423, int visits = 987, int pageviews = 3200}) {
  return OverviewData(
    aggregate: AggregateStats(
      visitors: visitors,
      visits: visits,
      pageviews: pageviews,
      viewsPerVisit: 2.3,
      bounceRate: 47,
      visitDurationSeconds: 161,
    ),
    timeseries: <TimeseriesPoint>[
      TimeseriesPoint(time: DateTime(2026, 7, 1), visitors: 10),
      TimeseriesPoint(time: DateTime(2026, 7, 2), visitors: 20),
    ],
  );
}

/// A range the site was live through with nothing to show for it.
OverviewData _zeroOverview() {
  return OverviewData(
    aggregate: AggregateStats(
      visitors: 0,
      visits: 0,
      pageviews: 0,
      viewsPerVisit: 0,
      bounceRate: 0,
      visitDurationSeconds: 0,
    ),
    timeseries: <TimeseriesPoint>[
      TimeseriesPoint(time: DateTime(2026, 7, 1), visitors: 0),
      TimeseriesPoint(time: DateTime(2026, 7, 2), visitors: 0),
    ],
  );
}

Future<void> _pump(WidgetTester tester, List<Override> overrides) async {
  // Phone-portrait viewport; the metric grid switches to 4 columns on
  // anything wider, which moves everything these tests tap on.
  tester.view.physicalSize = const Size(420, 890);
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(
    ProviderScope(
      overrides: overrides,
      child: const MaterialApp(
        home: DashboardScreen(serverId: _serverId, siteId: _siteId, title: 'example.com'),
      ),
    ),
  );
}

void main() {
  final ({String serverId, String siteId, DateRangeSel range, StatsFilters filters}) args30 = (
    serverId: _serverId,
    siteId: _siteId,
    range: const DateRangeSel.d30(),
    filters: StatsFilters.none,
  );
  final ({String serverId, String siteId, DateRangeSel range, StatsFilters filters}) args7 = (
    serverId: _serverId,
    siteId: _siteId,
    range: const DateRangeSel.d7(),
    filters: StatsFilters.none,
  );

  testWidgets('shows the six metric values for the default 30-day range', (WidgetTester tester) async {
    await _pump(tester, <Override>[overviewProvider(args30).overrideWith((Ref ref) async => _fakeOverview())]);
    await tester.pumpAndSettle();

    expect(find.text(NumberFormat.compact().format(1423)), findsOneWidget);
    expect(find.text(NumberFormat.compact().format(987)), findsOneWidget);
    expect(find.text(NumberFormat.compact().format(3200)), findsOneWidget);
    expect(find.text('2.3'), findsOneWidget);
    expect(find.text('47%'), findsOneWidget);
    expect(find.text('2m 41s'), findsOneWidget);
  });

  testWidgets('metric cards use three columns on a wide (landscape) viewport', (WidgetTester tester) async {
    await _pump(tester, <Override>[overviewProvider(args30).overrideWith((Ref ref) async => _fakeOverview())]);
    tester.view.physicalSize = const Size(890, 420);
    await tester.pumpAndSettle();

    final double visitorsY = tester.getTopLeft(find.text('Visitors')).dy;
    final double pageviewsY = tester.getTopLeft(find.text('Pageviews')).dy;
    final double viewsPerVisitY = tester.getTopLeft(find.text('Views / visit')).dy;
    final double durationY = tester.getTopLeft(find.text('Visit duration')).dy;
    // Three columns: Pageviews finishes the first row, then the remaining
    // aggregate metrics start the second row.
    expect((pageviewsY - visitorsY).abs(), lessThan(40));
    expect(viewsPerVisitY, greaterThan(visitorsY + 60));
    expect((durationY - viewsPerVisitY).abs(), lessThan(40));
  });

  testWidgets('switching the range chip queries the provider with the new range', (WidgetTester tester) async {
    await _pump(tester, <Override>[
      overviewProvider(args30).overrideWith((Ref ref) async => _fakeOverview(visitors: 1423)),
      overviewProvider(args7).overrideWith((Ref ref) async => _fakeOverview(visitors: 555)),
    ]);
    await tester.pumpAndSettle();
    expect(find.text(NumberFormat.compact().format(1423)), findsOneWidget);

    // The chips run off the side of a phone.
    await tester.ensureVisible(find.text('7 days'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('7 days'));
    await tester.pumpAndSettle();

    expect(find.text(NumberFormat.compact().format(555)), findsOneWidget);
    expect(find.text(NumberFormat.compact().format(1423)), findsNothing);
  });

  test('an hourly point on the chart is labelled with its hour, a daily one with its date', () {
    final DateTime time = DateTime(2026, 12, 8, 23);

    expect(chartPointLabel(time, DateRangeSel.last24h(DateTime(2026, 12, 9, 10))), '8 Dec, 23:00');
    expect(chartPointLabel(time, const DateRangeSel.day()), '8 Dec, 23:00');
    expect(chartPointLabel(time, const DateRangeSel.d7()), '8 Dec');
  });

  testWidgets('the Last 24 hours chip asks for the hours up to now', (WidgetTester tester) async {
    final DateRangeSel last24h = DateRangeSel.last24h(DateTime.now());
    await _pump(tester, <Override>[
      overviewProvider(args30).overrideWith((Ref ref) async => _fakeOverview(visitors: 1423)),
      overviewProvider((
        serverId: _serverId,
        siteId: _siteId,
        range: last24h,
        filters: StatsFilters.none,
      )).overrideWith((Ref ref) async => _fakeOverview(visitors: 77)),
    ]);
    await tester.pumpAndSettle();

    await tester.tap(find.widgetWithText(ChoiceChip, 'Last 24 hours'));
    await tester.pumpAndSettle();

    expect(find.text('77'), findsOneWidget);
    expect(tester.widget<ChoiceChip>(find.widgetWithText(ChoiceChip, 'Last 24 hours')).selected, isTrue);
    expect(tester.widget<ChoiceChip>(find.widgetWithText(ChoiceChip, 'Custom…')).selected, isFalse);
  });

  testWidgets('a v1 server, which only takes whole days, has no Last 24 hours chip', (WidgetTester tester) async {
    await _pump(tester, <Override>[
      configProvider.overrideWith(() => _StoredConfig(apiVersion: ApiVersion.v1)),
      overviewProvider(args30).overrideWith((Ref ref) async => _fakeOverview()),
    ]);
    await tester.pumpAndSettle();

    expect(find.widgetWithText(ChoiceChip, 'Today'), findsOneWidget);
    expect(find.widgetWithText(ChoiceChip, 'Last 24 hours'), findsNothing);
  });

  testWidgets('a saved Last 24 hours opens a v1 server on Today', (WidgetTester tester) async {
    SharedPreferences.setMockInitialValues(<String, Object>{'last_range': '24h'});
    final SharedPreferences prefs = await SharedPreferences.getInstance();
    await _pump(tester, <Override>[
      sharedPreferencesProvider.overrideWith((Ref ref) => prefs),
      configProvider.overrideWith(() => _StoredConfig(apiVersion: ApiVersion.v1)),
      overviewProvider((
        serverId: _serverId,
        siteId: _siteId,
        range: const DateRangeSel.day(),
        filters: StatsFilters.none,
      )).overrideWith((Ref ref) async => _fakeOverview(visitors: 42)),
    ]);
    await tester.pumpAndSettle();

    expect(find.text('42'), findsOneWidget);
    expect(tester.widget<ChoiceChip>(find.widgetWithText(ChoiceChip, 'Today')).selected, isTrue);
  });

  testWidgets('shows the ApiException message and a retry button on error', (WidgetTester tester) async {
    await _pump(tester, <Override>[
      overviewProvider(args30).overrideWith((Ref ref) async => throw const UnauthorizedException()),
    ]);
    await tester.pumpAndSettle();

    expect(find.text('API key or site rejected'), findsOneWidget);
    expect(find.widgetWithText(FilledButton, 'Retry'), findsOneWidget);
  });

  testWidgets('tapping retry re-fetches and shows data on success', (WidgetTester tester) async {
    int callCount = 0;
    await _pump(tester, <Override>[
      overviewProvider(args30).overrideWith((Ref ref) async {
        callCount++;
        if (callCount == 1) throw const UnauthorizedException();
        return _fakeOverview();
      }),
    ]);
    await tester.pumpAndSettle();
    expect(find.widgetWithText(FilledButton, 'Retry'), findsOneWidget);

    await tester.tap(find.widgetWithText(FilledButton, 'Retry'));
    await tester.pumpAndSettle();

    expect(find.text(NumberFormat.compact().format(1423)), findsOneWidget);
  });

  ({String serverId, String siteId, DateRangeSel range, StatsFilters filters, BreakdownDimension dimension})
  breakdownArgs(BreakdownDimension dimension, [StatsFilters filters = StatsFilters.none]) =>
      (serverId: _serverId, siteId: _siteId, range: args30.range, filters: filters, dimension: dimension);

  BreakdownResult fakeRows(List<(String, int)> entries, {bool hasMore = false}) => BreakdownResult(
    rows: <BreakdownRow>[
      for (final (String name, int visitors) in entries) BreakdownRow(name: name, visitors: visitors),
    ],
    hasMore: hasMore,
  );

  /// Picks a report from a tab's menu, which shows [current] until then.
  Future<void> pickReport(WidgetTester tester, String current, String report) async {
    await tester.ensureVisible(find.text(current));
    await tester.tap(find.text(current));
    await tester.pumpAndSettle();
    await tester.tap(find.text(report).last);
    await tester.pumpAndSettle();
  }

  testWidgets('the realtime badge shows the current visitor count', (WidgetTester tester) async {
    await _pump(tester, <Override>[
      overviewProvider(args30).overrideWith((Ref ref) async => _fakeOverview()),
      breakdownProvider(
        breakdownArgs(BreakdownDimension.page),
      ).overrideWith((Ref ref) async => fakeRows(<(String, int)>[])),
      realtimeProvider((serverId: _serverId, siteId: _siteId)).overrideWith((Ref ref) => Stream<int>.value(23)),
    ]);
    // The dot pulses forever once a value arrives, so pumpAndSettle would
    // time out here, so pump a fixed number of frames instead.
    await tester.pump();
    await tester.pump();
    await tester.pump();

    expect(find.text('23'), findsOneWidget);
  });

  testWidgets('the badge drops its count when polling stops on a rate limit', (WidgetTester tester) async {
    final StreamController<int> live = StreamController<int>();
    addTearDown(live.close);
    await _pump(tester, <Override>[
      overviewProvider(args30).overrideWith((Ref ref) async => _fakeOverview()),
      breakdownProvider(
        breakdownArgs(BreakdownDimension.page),
      ).overrideWith((Ref ref) async => fakeRows(<(String, int)>[])),
      realtimeProvider((serverId: _serverId, siteId: _siteId)).overrideWith((Ref ref) => live.stream),
    ]);
    live.add(23);
    await tester.pump();
    await tester.pump();
    expect(find.text('23'), findsOneWidget);

    live.addError(const RateLimitedException());
    await tester.pump();
    await tester.pump();

    // A count nothing is refreshing is worse than no count at all.
    expect(find.text('23'), findsNothing);
  });

  testWidgets('the Pages tab renders breakdown rows with their counts', (WidgetTester tester) async {
    await _pump(tester, <Override>[
      overviewProvider(args30).overrideWith((Ref ref) async => _fakeOverview()),
      breakdownProvider(
        breakdownArgs(BreakdownDimension.page),
      ).overrideWith((Ref ref) async => fakeRows(<(String, int)>[('/blog', 812), ('/pricing', 340)])),
    ]);
    await tester.pumpAndSettle();

    expect(find.text('/blog'), findsOneWidget);
    expect(find.text(NumberFormat.compact().format(812)), findsOneWidget);
    expect(find.text('/pricing'), findsOneWidget);
    expect(find.text(NumberFormat.compact().format(340)), findsOneWidget);
  });

  testWidgets('the Countries tab renders a flag and the full country name', (WidgetTester tester) async {
    await _pump(tester, <Override>[
      overviewProvider(args30).overrideWith((Ref ref) async => _fakeOverview()),
      breakdownProvider(
        breakdownArgs(BreakdownDimension.page),
      ).overrideWith((Ref ref) async => fakeRows(<(String, int)>[])),
      breakdownProvider(
        breakdownArgs(BreakdownDimension.country),
      ).overrideWith((Ref ref) async => fakeRows(<(String, int)>[('DE', 120)])),
    ]);
    await tester.pumpAndSettle();

    await tester.ensureVisible(find.text('Countries'));
    await tester.tap(find.text('Countries'));
    await tester.pumpAndSettle();

    expect(find.text('🇩🇪 Germany'), findsOneWidget);
  });

  testWidgets('the tab bar fades out at the end that has tabs out of sight', (WidgetTester tester) async {
    await _pump(tester, <Override>[
      overviewProvider(args30).overrideWith((Ref ref) async => _fakeOverview()),
      breakdownProvider(
        breakdownArgs(BreakdownDimension.page),
      ).overrideWith((Ref ref) async => fakeRows(<(String, int)>[('/blog', 812)])),
    ]);
    await tester.pumpAndSettle();
    final EdgeFadeState fade = tester.state<EdgeFadeState>(find.byType(EdgeFade));

    expect(fade.fadesStart, isFalse);
    expect(fade.fadesEnd, isTrue);

    await tester.ensureVisible(find.byType(TabBar));
    await tester.pumpAndSettle();
    await tester.drag(find.byType(TabBar), const Offset(-2000, 0));
    await tester.pumpAndSettle();

    expect(fade.fadesStart, isTrue);
    expect(fade.fadesEnd, isFalse);
  });

  testWidgets('a tab bar that fits has no fade', (WidgetTester tester) async {
    await _pump(tester, <Override>[
      overviewProvider(args30).overrideWith((Ref ref) async => _fakeOverview()),
      breakdownProvider(
        breakdownArgs(BreakdownDimension.page),
      ).overrideWith((Ref ref) async => fakeRows(<(String, int)>[('/blog', 812)])),
    ]);
    tester.view.physicalSize = const Size(1200, 890);
    await tester.pumpAndSettle();
    final EdgeFadeState fade = tester.state<EdgeFadeState>(find.byType(EdgeFade));

    expect(fade.fadesStart, isFalse);
    expect(fade.fadesEnd, isFalse);
  });

  testWidgets('flicking the breakdown area moves to the next tab and back', (WidgetTester tester) async {
    await _pump(tester, <Override>[
      overviewProvider(args30).overrideWith((Ref ref) async => _fakeOverview()),
      breakdownProvider(
        breakdownArgs(BreakdownDimension.page),
      ).overrideWith((Ref ref) async => fakeRows(<(String, int)>[('/pricing', 340)])),
      breakdownProvider(
        breakdownArgs(BreakdownDimension.source),
      ).overrideWith((Ref ref) async => fakeRows(<(String, int)>[('Hacker News', 90)])),
    ]);
    await tester.pumpAndSettle();

    final Finder area = find.text('/pricing');
    await tester.ensureVisible(area);
    await tester.fling(area, const Offset(-300, 0), 1000);
    await tester.pumpAndSettle();

    expect(find.text('Hacker News'), findsOneWidget);

    await tester.fling(find.text('Hacker News'), const Offset(300, 0), 1000);
    await tester.pumpAndSettle();

    expect(find.text('/pricing'), findsOneWidget);
  });

  testWidgets('the tab height glides between two differently sized tabs', (WidgetTester tester) async {
    await _pump(tester, <Override>[
      overviewProvider(args30).overrideWith((Ref ref) async => _fakeOverview()),
      breakdownProvider(
        breakdownArgs(BreakdownDimension.page),
      ).overrideWith((Ref ref) async => fakeRows(<(String, int)>[for (int i = 0; i < 10; i++) ('/page$i', 100 - i)])),
      breakdownProvider(
        breakdownArgs(BreakdownDimension.source),
      ).overrideWith((Ref ref) async => fakeRows(<(String, int)>[('Direct / None', 5)])),
    ]);
    await tester.pumpAndSettle();

    final Finder box = find.ancestor(of: find.byKey(breakdownTabContentKey), matching: find.byType(AnimatedSize));
    final double tall = tester.getSize(box).height;

    await tester.ensureVisible(find.text('Sources'));
    await tester.tap(find.text('Sources'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 110));
    final double midway = tester.getSize(box).height;

    await tester.pumpAndSettle();
    final double short = tester.getSize(box).height;

    expect(short, lessThan(tall));
    // Caught partway down rather than already arrived.
    expect(midway, greaterThan(short));
    expect(midway, lessThan(tall));
  });

  testWidgets('a short breakdown still fills the minimum tab height', (WidgetTester tester) async {
    await _pump(tester, <Override>[
      overviewProvider(args30).overrideWith((Ref ref) async => _fakeOverview()),
      breakdownProvider(
        breakdownArgs(BreakdownDimension.page),
      ).overrideWith((Ref ref) async => fakeRows(<(String, int)>[('/', 10)])),
    ]);
    await tester.pumpAndSettle();

    // One row is far shorter than the floor, so the floor is what shows.
    expect(tester.getSize(find.byKey(breakdownTabContentKey)).height, greaterThanOrEqualTo(190.0));
  });

  testWidgets('picking a report from the Devices menu queries the matching dimension', (WidgetTester tester) async {
    await _pump(tester, <Override>[
      overviewProvider(args30).overrideWith((Ref ref) async => _fakeOverview()),
      breakdownProvider(
        breakdownArgs(BreakdownDimension.page),
      ).overrideWith((Ref ref) async => fakeRows(<(String, int)>[])),
      breakdownProvider(
        breakdownArgs(BreakdownDimension.device),
      ).overrideWith((Ref ref) async => fakeRows(<(String, int)>[('Desktop', 500)])),
      breakdownProvider(
        breakdownArgs(BreakdownDimension.browser),
      ).overrideWith((Ref ref) async => fakeRows(<(String, int)>[('Firefox', 90)])),
    ]);
    await tester.pumpAndSettle();

    await tester.ensureVisible(find.text('Devices'));
    await tester.tap(find.text('Devices'));
    await tester.pumpAndSettle();
    expect(find.text('Desktop'), findsOneWidget);

    await pickReport(tester, 'Device types', 'Browsers');

    expect(find.text('Firefox'), findsOneWidget);
    expect(find.text('Desktop'), findsNothing);
  });

  testWidgets('a flick over the switch row still moves to the next tab', (WidgetTester tester) async {
    await _pump(tester, <Override>[
      overviewProvider(args30).overrideWith((Ref ref) async => _fakeOverview()),
      breakdownProvider(
        breakdownArgs(BreakdownDimension.page),
      ).overrideWith((Ref ref) async => fakeRows(<(String, int)>[])),
      breakdownProvider(
        breakdownArgs(BreakdownDimension.source),
      ).overrideWith((Ref ref) async => fakeRows(<(String, int)>[('Hacker News', 90)])),
    ]);
    await tester.pumpAndSettle();

    // Neither the menu nor a row of segments takes a sideways drag for
    // itself, so the flick has to reach the tab switcher underneath.
    await tester.ensureVisible(find.text('Top pages'));
    await tester.fling(find.text('Top pages'), const Offset(-300, 0), 1000);
    await tester.pumpAndSettle();

    expect(find.text('Hacker News'), findsOneWidget);
  });

  testWidgets('the Pages tab switches between top, entry and exit pages', (WidgetTester tester) async {
    await _pump(tester, <Override>[
      overviewProvider(args30).overrideWith((Ref ref) async => _fakeOverview()),
      breakdownProvider(
        breakdownArgs(BreakdownDimension.page),
      ).overrideWith((Ref ref) async => fakeRows(<(String, int)>[('/blog', 812)])),
      breakdownProvider(
        breakdownArgs(BreakdownDimension.entryPage),
      ).overrideWith((Ref ref) async => fakeRows(<(String, int)>[('/landing', 300)])),
      breakdownProvider(
        breakdownArgs(BreakdownDimension.exitPage),
      ).overrideWith((Ref ref) async => fakeRows(<(String, int)>[('/checkout/done', 60)])),
    ]);
    await tester.pumpAndSettle();
    expect(find.text('/blog'), findsOneWidget);

    await pickReport(tester, 'Top pages', 'Entry pages');
    expect(find.text('/landing'), findsOneWidget);
    expect(find.text('/blog'), findsNothing);

    await pickReport(tester, 'Entry pages', 'Exit pages');
    expect(find.text('/checkout/done'), findsOneWidget);
    expect(find.text('/landing'), findsNothing);
  });

  testWidgets('the Sources tab switches to a UTM breakdown', (WidgetTester tester) async {
    await _pump(tester, <Override>[
      overviewProvider(args30).overrideWith((Ref ref) async => _fakeOverview()),
      breakdownProvider(
        breakdownArgs(BreakdownDimension.page),
      ).overrideWith((Ref ref) async => fakeRows(<(String, int)>[])),
      breakdownProvider(
        breakdownArgs(BreakdownDimension.source),
      ).overrideWith((Ref ref) async => fakeRows(<(String, int)>[('Hacker News', 90)])),
      breakdownProvider(
        breakdownArgs(BreakdownDimension.utmCampaign),
      ).overrideWith((Ref ref) async => fakeRows(<(String, int)>[('spring_sale', 45)])),
    ]);
    await tester.pumpAndSettle();

    await tester.ensureVisible(find.text('Sources'));
    await tester.tap(find.text('Sources'));
    await tester.pumpAndSettle();
    expect(find.text('Hacker News'), findsOneWidget);

    await pickReport(tester, 'All sources', 'UTM campaigns');

    expect(find.text('spring_sale'), findsOneWidget);
    expect(find.text('Hacker News'), findsNothing);
  });

  testWidgets('a switch picked on one tab does not carry over to the next', (WidgetTester tester) async {
    await _pump(tester, <Override>[
      overviewProvider(args30).overrideWith((Ref ref) async => _fakeOverview()),
      breakdownProvider(
        breakdownArgs(BreakdownDimension.page),
      ).overrideWith((Ref ref) async => fakeRows(<(String, int)>[('/blog', 812)])),
      breakdownProvider(
        breakdownArgs(BreakdownDimension.exitPage),
      ).overrideWith((Ref ref) async => fakeRows(<(String, int)>[('/checkout/done', 60)])),
      breakdownProvider(
        breakdownArgs(BreakdownDimension.source),
      ).overrideWith((Ref ref) async => fakeRows(<(String, int)>[('Hacker News', 90)])),
    ]);
    await tester.pumpAndSettle();

    await pickReport(tester, 'Top pages', 'Exit pages');
    expect(find.text('/checkout/done'), findsOneWidget);

    // Sources opens on its own first option, not on the third one.
    await tester.tap(find.text('Sources'));
    await tester.pumpAndSettle();
    expect(find.text('Hacker News'), findsOneWidget);

    // And Pages comes back on Top, not on Exit.
    await tester.tap(find.text('Pages'));
    await tester.pumpAndSettle();
    expect(find.text('/blog'), findsOneWidget);
    expect(find.text('/checkout/done'), findsNothing);
  });

  testWidgets('a v1 server gets the short switch, without the reports it lacks', (WidgetTester tester) async {
    await _pump(tester, <Override>[
      configProvider.overrideWith(() => _StoredConfig(apiVersion: ApiVersion.v1)),
      overviewProvider(args30).overrideWith((Ref ref) async => _fakeOverview()),
      breakdownProvider(
        breakdownArgs(BreakdownDimension.page),
      ).overrideWith((Ref ref) async => fakeRows(<(String, int)>[('/blog', 812)])),
      breakdownProvider(
        breakdownArgs(BreakdownDimension.entryPage),
      ).overrideWith((Ref ref) async => fakeRows(<(String, int)>[('/landing', 300)])),
    ]);
    await tester.pumpAndSettle();

    expect(find.byType(SegmentedButton<BreakdownDimension>), findsOneWidget);
    expect(find.text('Top pages'), findsNothing);
    expect(find.text('Scroll'), findsNothing);

    await tester.ensureVisible(find.text('Entry'));
    await tester.tap(find.text('Entry'));
    await tester.pumpAndSettle();
    expect(find.text('/landing'), findsOneWidget);
  });

  testWidgets('a v1 server is never asked about regions', (WidgetTester tester) async {
    int asked = 0;
    await _pump(tester, <Override>[
      configProvider.overrideWith(() => _StoredConfig(apiVersion: ApiVersion.v1)),
      overviewProvider(args30).overrideWith((Ref ref) async => _fakeOverview()),
      breakdownProvider(
        breakdownArgs(BreakdownDimension.page),
      ).overrideWith((Ref ref) async => fakeRows(<(String, int)>[])),
      breakdownProvider(
        breakdownArgs(BreakdownDimension.country),
      ).overrideWith((Ref ref) async => fakeRows(<(String, int)>[('DE', 120)])),
      placesSupportedProvider((serverId: _serverId, siteId: _siteId)).overrideWith((Ref ref) async {
        asked++;
        return true;
      }),
    ]);
    await tester.pumpAndSettle();

    await tester.ensureVisible(find.text('Countries'));
    await tester.tap(find.text('Countries'));
    await tester.pumpAndSettle();

    expect(find.text('🇩🇪 Germany'), findsOneWidget);
    expect(find.text('Regions'), findsNothing);
    expect(asked, 0);
  });

  testWidgets('the Countries tab has no switch on a server without regions', (WidgetTester tester) async {
    await _pump(tester, <Override>[
      overviewProvider(args30).overrideWith((Ref ref) async => _fakeOverview()),
      breakdownProvider(
        breakdownArgs(BreakdownDimension.page),
      ).overrideWith((Ref ref) async => fakeRows(<(String, int)>[])),
      breakdownProvider(
        breakdownArgs(BreakdownDimension.country),
      ).overrideWith((Ref ref) async => fakeRows(<(String, int)>[('DE', 120)])),
      placesSupportedProvider((serverId: _serverId, siteId: _siteId)).overrideWith((Ref ref) async => false),
    ]);
    await tester.pumpAndSettle();

    await tester.ensureVisible(find.text('Countries'));
    await tester.tap(find.text('Countries'));
    await tester.pumpAndSettle();

    expect(find.text('🇩🇪 Germany'), findsOneWidget);
    expect(find.text('Regions'), findsNothing);
    expect(find.byType(SegmentedButton<BreakdownDimension>), findsNothing);
  });

  testWidgets('the Countries tab switches to regions on a server that has them', (WidgetTester tester) async {
    await _pump(tester, <Override>[
      overviewProvider(args30).overrideWith((Ref ref) async => _fakeOverview()),
      breakdownProvider(
        breakdownArgs(BreakdownDimension.page),
      ).overrideWith((Ref ref) async => fakeRows(<(String, int)>[])),
      breakdownProvider(
        breakdownArgs(BreakdownDimension.country),
      ).overrideWith((Ref ref) async => fakeRows(<(String, int)>[('DE', 120)])),
      breakdownProvider(
        breakdownArgs(BreakdownDimension.region),
      ).overrideWith((Ref ref) async => fakeRows(<(String, int)>[('Bavaria', 70)])),
      placesSupportedProvider((serverId: _serverId, siteId: _siteId)).overrideWith((Ref ref) async => true),
    ]);
    await tester.pumpAndSettle();

    await tester.ensureVisible(find.text('Countries'));
    await tester.tap(find.text('Countries'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Regions'));
    await tester.pumpAndSettle();

    expect(find.text('Bavaria'), findsOneWidget);
    expect(find.text('🇩🇪 Germany'), findsNothing);
  });

  testWidgets('scroll depth and time on page show their own number instead of visitors', (WidgetTester tester) async {
    await _pump(tester, <Override>[
      overviewProvider(args30).overrideWith((Ref ref) async => _fakeOverview()),
      breakdownProvider(
        breakdownArgs(BreakdownDimension.page),
      ).overrideWith((Ref ref) async => fakeRows(<(String, int)>[('/blog', 812)])),
      breakdownProvider(breakdownArgs(BreakdownDimension.scrollDepth)).overrideWith(
        (Ref ref) async => BreakdownResult(
          rows: <BreakdownRow>[
            BreakdownRow(name: '/blog', visitors: 812, metric: 63),
            BreakdownRow(name: '/empty', visitors: 4),
          ],
          hasMore: false,
        ),
      ),
      breakdownProvider(breakdownArgs(BreakdownDimension.timeOnPage)).overrideWith(
        (Ref ref) async => BreakdownResult(
          rows: <BreakdownRow>[BreakdownRow(name: '/blog', visitors: 812, metric: 95)],
          hasMore: false,
        ),
      ),
    ]);
    await tester.pumpAndSettle();

    await pickReport(tester, 'Top pages', 'Scroll depth');
    expect(find.text('63%'), findsOneWidget);
    // A page with nothing measured, rather than a zero that was never sent.
    expect(find.text('–'), findsOneWidget);
    expect(find.text(NumberFormat.compact().format(812)), findsNothing);

    await pickReport(tester, 'Scroll depth', 'Time on page');
    expect(find.text('1m 35s'), findsOneWidget);
  });

  testWidgets('the Goals tab shows visitors, conversions and the rate under their headings', (
    WidgetTester tester,
  ) async {
    await _pump(tester, <Override>[
      overviewProvider(args30).overrideWith((Ref ref) async => _fakeOverview()),
      breakdownProvider(
        breakdownArgs(BreakdownDimension.page),
      ).overrideWith((Ref ref) async => fakeRows(<(String, int)>[('/blog', 812)])),
      breakdownProvider(breakdownArgs(BreakdownDimension.goal)).overrideWith(
        (Ref ref) async => BreakdownResult(
          rows: <BreakdownRow>[
            BreakdownRow(name: 'Signup', visitors: 54, events: 172, conversionRate: 9.57),
            BreakdownRow(name: 'Download', visitors: 16),
          ],
          hasMore: false,
        ),
      ),
    ]);
    await tester.pumpAndSettle();

    await tester.ensureVisible(find.text('Goals'));
    await tester.tap(find.text('Goals'));
    await tester.pumpAndSettle();

    for (final String heading in <String>['Goal', 'Uniques', 'Total', 'CR']) {
      expect(find.text(heading), findsOneWidget);
    }
    expect(find.text('Signup'), findsOneWidget);
    expect(find.text('54'), findsOneWidget);
    expect(find.text('172'), findsOneWidget);
    expect(find.text('9.6%'), findsOneWidget);
    // Numbers the server left out, rather than zeros it never sent.
    expect(find.text('–'), findsNWidgets(2));
  });

  testWidgets('an empty Goals tab allows for there being no goals at all', (WidgetTester tester) async {
    await _pump(tester, <Override>[
      overviewProvider(args30).overrideWith((Ref ref) async => _fakeOverview()),
      breakdownProvider(
        breakdownArgs(BreakdownDimension.page),
      ).overrideWith((Ref ref) async => fakeRows(<(String, int)>[('/blog', 812)])),
      breakdownProvider(
        breakdownArgs(BreakdownDimension.goal),
      ).overrideWith((Ref ref) async => fakeRows(<(String, int)>[])),
    ]);
    await tester.pumpAndSettle();

    await tester.ensureVisible(find.text('Goals'));
    await tester.tap(find.text('Goals'));
    await tester.pumpAndSettle();

    expect(find.text('No goals set up, or none reached in this range'), findsOneWidget);
    expect(find.text('Uniques'), findsNothing);
  });

  testWidgets('Show more appears only when there is more, and opens the full list', (WidgetTester tester) async {
    await _pump(tester, <Override>[
      overviewProvider(args30).overrideWith((Ref ref) async => _fakeOverview()),
      breakdownProvider(
        breakdownArgs(BreakdownDimension.page),
      ).overrideWith((Ref ref) async => fakeRows(<(String, int)>[('/blog', 812)], hasMore: true)),
      breakdownProvider(
        breakdownArgs(BreakdownDimension.source),
      ).overrideWith((Ref ref) async => fakeRows(<(String, int)>[('Hacker News', 90)])),
      breakdownListProvider((
        serverId: _serverId,
        siteId: _siteId,
        range: args30.range,
        filters: StatsFilters.none,
        dimension: BreakdownDimension.page,
        page: 1,
      )).overrideWith((Ref ref) async => fakeRows(<(String, int)>[('/blog', 812), ('/deep/page', 3)])),
    ]);
    await tester.pumpAndSettle();

    await tester.ensureVisible(find.text('Show more'));
    await tester.tap(find.text('Show more'));
    await tester.pumpAndSettle();

    expect(find.text('example.com · 30 days'), findsOneWidget);
    expect(find.text('/deep/page'), findsOneWidget);

    await tester.pageBack();
    await tester.pumpAndSettle();
    await tester.tap(find.text('Sources'));
    await tester.pumpAndSettle();

    expect(find.text('Hacker News'), findsOneWidget);
    expect(find.text('Show more'), findsNothing);
  });

  testWidgets('a breakdown error shows a one-line message and a retry that recovers', (WidgetTester tester) async {
    int callCount = 0;
    await _pump(tester, <Override>[
      overviewProvider(args30).overrideWith((Ref ref) async => _fakeOverview()),
      breakdownProvider(breakdownArgs(BreakdownDimension.page)).overrideWith((Ref ref) async {
        callCount++;
        if (callCount == 1) throw const UnauthorizedException();
        return fakeRows(<(String, int)>[('/blog', 812)]);
      }),
    ]);
    await tester.pumpAndSettle();

    expect(find.text('API key or site rejected'), findsOneWidget);
    expect(find.widgetWithText(TextButton, 'Retry'), findsOneWidget);

    await tester.ensureVisible(find.widgetWithText(TextButton, 'Retry'));
    await tester.tap(find.widgetWithText(TextButton, 'Retry'));
    await tester.pumpAndSettle();

    expect(find.text('/blog'), findsOneWidget);
  });

  testWidgets('a failure through a proxy blames the proxy and names Orbot', (WidgetTester tester) async {
    await _pump(tester, <Override>[
      overviewProvider(
        args30,
      ).overrideWith((Ref ref) async => throw const NetworkException('example.onion', isProxied: true)),
    ]);
    await tester.pumpAndSettle();

    expect(find.text('Could not reach example.onion through the proxy'), findsOneWidget);
    expect(find.textContaining('Orbot'), findsOneWidget);
  });

  testWidgets('a rejected key opens the server settings from the error', (WidgetTester tester) async {
    await _pump(tester, <Override>[
      configProvider.overrideWith(_StoredConfig.new),
      overviewProvider(args30).overrideWith((Ref ref) async => throw const UnauthorizedException()),
    ]);
    await tester.pumpAndSettle();

    await tester.ensureVisible(find.widgetWithText(TextButton, 'Edit server'));
    await tester.tap(find.widgetWithText(TextButton, 'Edit server'));
    await tester.pumpAndSettle();

    expect(find.byType(ServerEditScreen), findsOneWidget);
  });

  testWidgets('no edit shortcut when the server is no longer in the config', (WidgetTester tester) async {
    await _pump(tester, <Override>[
      overviewProvider(args30).overrideWith((Ref ref) async => throw const UnauthorizedException()),
    ]);
    await tester.pumpAndSettle();

    expect(find.text('API key or site rejected'), findsOneWidget);
    expect(find.text('Edit server'), findsNothing);
  });

  testWidgets('an all-zero range explains that the domain has to match', (WidgetTester tester) async {
    await _pump(tester, <Override>[
      overviewProvider(args30).overrideWith((Ref ref) async => _zeroOverview()),
      breakdownProvider(
        breakdownArgs(BreakdownDimension.page),
      ).overrideWith((Ref ref) async => fakeRows(<(String, int)>[])),
    ]);
    await tester.pumpAndSettle();

    expect(find.textContaining('the one in Plausible'), findsOneWidget);
  });

  testWidgets('any traffic at all keeps the empty-data hint away', (WidgetTester tester) async {
    await _pump(tester, <Override>[
      overviewProvider(args30).overrideWith((Ref ref) async => _fakeOverview()),
      breakdownProvider(
        breakdownArgs(BreakdownDimension.page),
      ).overrideWith((Ref ref) async => fakeRows(<(String, int)>[])),
    ]);
    await tester.pumpAndSettle();

    expect(find.textContaining('the one in Plausible'), findsNothing);
  });

  group('filters', () {
    StatsFilters only(String dimension, String value) =>
        StatsFilters.none.adding(<StatsFilter>[StatsFilter(dimension, value)]);

    ({String serverId, String siteId, DateRangeSel range, StatsFilters filters}) overviewArgs(StatsFilters filters) =>
        (serverId: _serverId, siteId: _siteId, range: args30.range, filters: filters);

    testWidgets('a tap on a row filters the numbers and the lists, and the chip takes it off again', (
      WidgetTester tester,
    ) async {
      final StatsFilters blog = only('event:page', '/blog');
      await _pump(tester, <Override>[
        overviewProvider(args30).overrideWith((Ref ref) async => _fakeOverview()),
        overviewProvider(overviewArgs(blog)).overrideWith((Ref ref) async => _fakeOverview(visitors: 812)),
        breakdownProvider(
          breakdownArgs(BreakdownDimension.page),
        ).overrideWith((Ref ref) async => fakeRows(<(String, int)>[('/blog', 812), ('/about', 40)])),
        breakdownProvider(
          breakdownArgs(BreakdownDimension.page, blog),
        ).overrideWith((Ref ref) async => fakeRows(<(String, int)>[('/blog', 812)])),
      ]);
      await tester.pumpAndSettle();
      expect(find.byType(InputChip), findsNothing);

      await tester.ensureVisible(find.text('/blog'));
      await tester.tap(find.text('/blog'));
      await tester.pumpAndSettle();

      expect(find.widgetWithText(InputChip, 'Page is /blog'), findsOneWidget);
      expect(find.text('/about'), findsNothing);
      // The visitors card, and the one row left.
      expect(find.text(NumberFormat.compact().format(812)), findsNWidgets(2));

      await tester.tap(find.byTooltip('Remove filter'));
      await tester.pumpAndSettle();

      expect(find.byType(InputChip), findsNothing);
      expect(find.text('/about'), findsOneWidget);
      expect(find.text(NumberFormat.compact().format(1423)), findsOneWidget);
    });

    testWidgets('a source that is filtered on gives way to its referrers', (WidgetTester tester) async {
      final StatsFilters google = only('visit:source', 'Google');
      await _pump(tester, <Override>[
        overviewProvider(args30).overrideWith((Ref ref) async => _fakeOverview()),
        overviewProvider(overviewArgs(google)).overrideWith((Ref ref) async => _fakeOverview()),
        breakdownProvider(
          breakdownArgs(BreakdownDimension.page),
        ).overrideWith((Ref ref) async => fakeRows(<(String, int)>[('/blog', 812)])),
        breakdownProvider(
          breakdownArgs(BreakdownDimension.source),
        ).overrideWith((Ref ref) async => fakeRows(<(String, int)>[('Google', 300), ('Hacker News', 90)])),
        breakdownProvider(
          breakdownArgs(BreakdownDimension.referrer, google),
        ).overrideWith((Ref ref) async => fakeRows(<(String, int)>[('google.com', 280), ('search.google.com', 20)])),
      ]);
      await tester.pumpAndSettle();

      await tester.ensureVisible(find.text('Sources'));
      await tester.tap(find.text('Sources'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Google'));
      await tester.pumpAndSettle();

      expect(find.widgetWithText(InputChip, 'Source is Google'), findsOneWidget);
      expect(find.text('Top referrers'), findsOneWidget);
      expect(find.text('search.google.com'), findsOneWidget);

      await tester.tap(find.byTooltip('Remove filter'));
      await tester.pumpAndSettle();

      expect(find.text('All sources'), findsOneWidget);
      expect(find.text('Hacker News'), findsOneWidget);
    });

    testWidgets('a country chip reads by name, and a pick from the full list comes back as a filter', (
      WidgetTester tester,
    ) async {
      final StatsFilters germany = only('visit:country', 'DE');
      await _pump(tester, <Override>[
        overviewProvider(args30).overrideWith((Ref ref) async => _fakeOverview()),
        overviewProvider(overviewArgs(germany)).overrideWith((Ref ref) async => _fakeOverview()),
        breakdownProvider(
          breakdownArgs(BreakdownDimension.page),
        ).overrideWith((Ref ref) async => fakeRows(<(String, int)>[('/blog', 812)])),
        breakdownProvider(
          breakdownArgs(BreakdownDimension.country),
        ).overrideWith((Ref ref) async => fakeRows(<(String, int)>[('US', 500)], hasMore: true)),
        breakdownProvider(
          breakdownArgs(BreakdownDimension.country, germany),
        ).overrideWith((Ref ref) async => fakeRows(<(String, int)>[('DE', 120)])),
        placesSupportedProvider((serverId: _serverId, siteId: _siteId)).overrideWith((Ref ref) async => false),
        breakdownListProvider((
          serverId: _serverId,
          siteId: _siteId,
          range: args30.range,
          filters: StatsFilters.none,
          dimension: BreakdownDimension.country,
          page: 1,
        )).overrideWith((Ref ref) async => fakeRows(<(String, int)>[('US', 500), ('DE', 120)])),
      ]);
      await tester.pumpAndSettle();

      await tester.ensureVisible(find.text('Countries'));
      await tester.tap(find.text('Countries'));
      await tester.pumpAndSettle();
      await tester.ensureVisible(find.text('Show more'));
      await tester.tap(find.text('Show more'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('🇩🇪 Germany'));
      await tester.pumpAndSettle();

      expect(find.widgetWithText(InputChip, 'Country is Germany'), findsOneWidget);
      expect(find.text('🇺🇸 United States'), findsNothing);
    });

    testWidgets('says so when imported data is left out', (WidgetTester tester) async {
      await _pump(tester, <Override>[
        overviewProvider(args30).overrideWith(
          (Ref ref) async => OverviewData(
            aggregate: AggregateStats(
              visitors: 5,
              pageviews: 9,
              bounceRate: 40,
              visitDurationSeconds: 30,
              importsSkipped: true,
            ),
            timeseries: <TimeseriesPoint>[TimeseriesPoint(time: DateTime(2026, 7, 1), visitors: 5)],
          ),
        ),
      ]);
      await tester.pumpAndSettle();

      expect(find.textContaining('Imported data is left out'), findsOneWidget);
    });

    testWidgets('an empty filtered range does not question the domain', (WidgetTester tester) async {
      final StatsFilters blog = only('event:page', '/blog');
      await _pump(tester, <Override>[
        overviewProvider(args30).overrideWith((Ref ref) async => _fakeOverview()),
        overviewProvider(overviewArgs(blog)).overrideWith((Ref ref) async => _zeroOverview()),
        breakdownProvider(
          breakdownArgs(BreakdownDimension.page),
        ).overrideWith((Ref ref) async => fakeRows(<(String, int)>[('/blog', 812)])),
        breakdownProvider(
          breakdownArgs(BreakdownDimension.page, blog),
        ).overrideWith((Ref ref) async => fakeRows(<(String, int)>[])),
      ]);
      await tester.pumpAndSettle();

      await tester.ensureVisible(find.text('/blog'));
      await tester.tap(find.text('/blog'));
      await tester.pumpAndSettle();

      // The empty numbers are the ones on screen by now.
      expect(find.widgetWithText(InputChip, 'Page is /blog'), findsOneWidget);
      expect(find.text(NumberFormat.compact().format(1423)), findsNothing);
      expect(find.text('Visitors'), findsOneWidget);
      expect(find.text('0'), findsWidgets);
      expect(find.textContaining('If you were expecting traffic'), findsNothing);
    });

    testWidgets('numbers left on screen while a filter comes off say nothing about imports', (
      WidgetTester tester,
    ) async {
      final StatsFilters blog = only('event:page', '/blog');
      final Completer<OverviewData> again = Completer<OverviewData>();
      int asked = 0;
      await _pump(tester, <Override>[
        overviewProvider(
          args30,
        ).overrideWith((Ref ref) => asked++ == 0 ? Future<OverviewData>.value(_fakeOverview()) : again.future),
        overviewProvider(overviewArgs(blog)).overrideWith(
          (Ref ref) async => OverviewData(
            aggregate: AggregateStats(
              visitors: 812,
              pageviews: 900,
              bounceRate: 40,
              visitDurationSeconds: 30,
              importsSkipped: true,
            ),
            timeseries: <TimeseriesPoint>[TimeseriesPoint(time: DateTime(2026, 7, 1), visitors: 812)],
          ),
        ),
        breakdownProvider(
          breakdownArgs(BreakdownDimension.page),
        ).overrideWith((Ref ref) async => fakeRows(<(String, int)>[('/blog', 700)])),
        breakdownProvider(
          breakdownArgs(BreakdownDimension.page, blog),
        ).overrideWith((Ref ref) async => fakeRows(<(String, int)>[('/blog', 700)])),
      ]);
      await tester.pumpAndSettle();

      await tester.ensureVisible(find.text('/blog'));
      await tester.tap(find.text('/blog'));
      await tester.pumpAndSettle();
      expect(find.textContaining('Imported data is left out'), findsOneWidget);

      await tester.tap(find.byTooltip('Remove filter'));
      await tester.pumpAndSettle();

      // The filtered numbers are still up, and the note was about them.
      expect(find.text(NumberFormat.compact().format(812)), findsOneWidget);
      expect(find.textContaining('Imported data is left out'), findsNothing);
      // Faded, since the chip they answered is gone.
      double fadeOf(Finder child) => tester
          .widget<AnimatedOpacity>(find.ancestor(of: child, matching: find.byType(AnimatedOpacity)).first)
          .opacity;
      double fade() => fadeOf(find.text('Visitors'));
      expect(fade(), lessThan(1));
      expect(fadeOf(find.byType(LineChart)), lessThan(1));

      again.complete(_fakeOverview());
      await tester.pumpAndSettle();
      expect(find.text(NumberFormat.compact().format(1423)), findsOneWidget);
      expect(fade(), 1);
      expect(fadeOf(find.byType(LineChart)), 1);
    });

    testWidgets('an empty filtered range left on screen while the filter comes off does not question the domain', (
      WidgetTester tester,
    ) async {
      final StatsFilters blog = only('event:page', '/blog');
      final Completer<OverviewData> again = Completer<OverviewData>();
      int asked = 0;
      await _pump(tester, <Override>[
        overviewProvider(
          args30,
        ).overrideWith((Ref ref) => asked++ == 0 ? Future<OverviewData>.value(_fakeOverview()) : again.future),
        overviewProvider(overviewArgs(blog)).overrideWith((Ref ref) async => _zeroOverview()),
        breakdownProvider(
          breakdownArgs(BreakdownDimension.page),
        ).overrideWith((Ref ref) async => fakeRows(<(String, int)>[('/blog', 812)])),
        breakdownProvider(
          breakdownArgs(BreakdownDimension.page, blog),
        ).overrideWith((Ref ref) async => fakeRows(<(String, int)>[])),
      ]);
      await tester.pumpAndSettle();

      await tester.ensureVisible(find.text('/blog'));
      await tester.tap(find.text('/blog'));
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('Remove filter'));
      await tester.pumpAndSettle();

      expect(find.byType(InputChip), findsNothing);
      expect(find.textContaining('If you were expecting traffic'), findsNothing);

      // Once the unfiltered numbers are in and just as empty, it does.
      again.complete(_zeroOverview());
      await tester.pumpAndSettle();
      expect(find.textContaining('If you were expecting traffic'), findsOneWidget);
    });

    testWidgets('a tap on the period already picked keeps the tab open while a filter loads', (
      WidgetTester tester,
    ) async {
      final StatsFilters google = only('visit:source', 'Google');
      final Completer<OverviewData> filtered = Completer<OverviewData>();
      await _pump(tester, <Override>[
        overviewProvider(args30).overrideWith((Ref ref) async => _fakeOverview()),
        overviewProvider(overviewArgs(google)).overrideWith((Ref ref) => filtered.future),
        breakdownProvider(
          breakdownArgs(BreakdownDimension.page),
        ).overrideWith((Ref ref) async => fakeRows(<(String, int)>[('/blog', 812)])),
        breakdownProvider(
          breakdownArgs(BreakdownDimension.source),
        ).overrideWith((Ref ref) async => fakeRows(<(String, int)>[('Google', 300)])),
        breakdownProvider(
          breakdownArgs(BreakdownDimension.referrer, google),
        ).overrideWith((Ref ref) async => fakeRows(<(String, int)>[('google.com', 280)])),
      ]);
      await tester.pumpAndSettle();

      await tester.ensureVisible(find.text('Sources'));
      await tester.tap(find.text('Sources'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Google'));
      await tester.pumpAndSettle();
      await tester.ensureVisible(find.text('30 days'));
      await tester.tap(find.text('30 days'));
      await tester.pumpAndSettle();

      expect(find.text(NumberFormat.compact().format(1423)), findsOneWidget);
      expect(find.text('google.com'), findsOneWidget);
    });

    testWidgets('a goal filter dims the pageviews and the bounce rate, which it leaves without a meaning', (
      WidgetTester tester,
    ) async {
      final StatsFilters signup = only('event:goal', 'Signup');
      final Completer<OverviewData> filtered = Completer<OverviewData>();
      final Completer<OverviewData> again = Completer<OverviewData>();
      int asked = 0;
      await _pump(tester, <Override>[
        overviewProvider(
          args30,
        ).overrideWith((Ref ref) => asked++ == 0 ? Future<OverviewData>.value(_fakeOverview()) : again.future),
        overviewProvider(overviewArgs(signup)).overrideWith((Ref ref) => filtered.future),
        breakdownProvider(
          breakdownArgs(BreakdownDimension.page),
        ).overrideWith((Ref ref) async => fakeRows(<(String, int)>[('/blog', 812)])),
        breakdownProvider(
          breakdownArgs(BreakdownDimension.goal),
        ).overrideWith((Ref ref) async => fakeRows(<(String, int)>[('Signup', 60)])),
        breakdownProvider(
          breakdownArgs(BreakdownDimension.goal, signup),
        ).overrideWith((Ref ref) async => fakeRows(<(String, int)>[('Signup', 60)])),
      ]);
      await tester.pumpAndSettle();

      // The nearest one up from a card's label is the card's own.
      double opacityOf(String label) =>
          tester.widget<Opacity>(find.ancestor(of: find.text(label), matching: find.byType(Opacity)).first).opacity;

      for (final String label in <String>['Visitors', 'Pageviews', 'Bounce rate']) {
        expect(opacityOf(label), 1);
      }

      await tester.ensureVisible(find.text('Goals'));
      await tester.tap(find.text('Goals'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Signup'));
      await tester.pumpAndSettle();

      // The chip is up, the numbers are still the ones from before it.
      expect(find.widgetWithText(InputChip, 'Goal is Signup'), findsOneWidget);
      expect(find.text(NumberFormat.compact().format(1423)), findsOneWidget);
      expect(opacityOf('Pageviews'), 1);
      expect(opacityOf('Bounce rate'), 1);

      filtered.complete(_fakeOverview(visitors: 60));
      await tester.pumpAndSettle();

      expect(opacityOf('Pageviews'), lessThan(1));
      expect(opacityOf('Bounce rate'), lessThan(1));
      expect(opacityOf('Visitors'), 1);
      expect(find.bySemanticsLabel('Pageviews, not counted with these filters'), findsOneWidget);
      expect(find.bySemanticsLabel('Bounce rate, not counted with these filters'), findsOneWidget);

      await tester.tap(find.byTooltip('Remove filter'));
      await tester.pumpAndSettle();

      // And the other way round: the chip is gone, the goal's numbers aren't.
      expect(find.byType(InputChip), findsNothing);
      expect(find.text(NumberFormat.compact().format(1423)), findsNothing);
      expect(opacityOf('Pageviews'), lessThan(1));
      expect(opacityOf('Bounce rate'), lessThan(1));

      again.complete(_fakeOverview());
      await tester.pumpAndSettle();
      expect(opacityOf('Pageviews'), 1);
      expect(opacityOf('Bounce rate'), 1);
    });

    testWidgets('a tab says so when its rows leave imported data out, rows or none', (WidgetTester tester) async {
      await _pump(tester, <Override>[
        overviewProvider(args30).overrideWith((Ref ref) async => _fakeOverview()),
        breakdownProvider(breakdownArgs(BreakdownDimension.page)).overrideWith(
          (Ref ref) async => BreakdownResult(
            rows: <BreakdownRow>[BreakdownRow(name: '/blog', visitors: 812)],
            hasMore: false,
            importsSkipped: true,
          ),
        ),
        breakdownProvider(
          breakdownArgs(BreakdownDimension.source),
        ).overrideWith((Ref ref) async => fakeRows(<(String, int)>[('Google', 300)])),
        breakdownProvider(breakdownArgs(BreakdownDimension.country)).overrideWith(
          (Ref ref) async => BreakdownResult(rows: <BreakdownRow>[], hasMore: false, importsSkipped: true),
        ),
        placesSupportedProvider((serverId: _serverId, siteId: _siteId)).overrideWith((Ref ref) async => false),
      ]);
      await tester.pumpAndSettle();
      expect(find.text('Imported data is left out of this list.'), findsOneWidget);

      await tester.ensureVisible(find.text('Sources'));
      await tester.tap(find.text('Sources'));
      await tester.pumpAndSettle();
      expect(find.text('Imported data is left out of this list.'), findsNothing);

      await tester.tap(find.text('Countries'));
      await tester.pumpAndSettle();
      expect(find.text('No data for this range'), findsOneWidget);
      expect(find.text('Imported data is left out of this list.'), findsOneWidget);
    });

    testWidgets('a v1 server is not sent a value its filter string cannot carry', (WidgetTester tester) async {
      await _pump(tester, <Override>[
        configProvider.overrideWith(() => _StoredConfig(apiVersion: ApiVersion.v1)),
        overviewProvider(args30).overrideWith((Ref ref) async => _fakeOverview()),
        breakdownProvider(
          breakdownArgs(BreakdownDimension.page),
        ).overrideWith((Ref ref) async => fakeRows(<(String, int)>[('/a==b', 812), ('/about', 40)])),
        overviewProvider(
          overviewArgs(only('event:page', '/about')),
        ).overrideWith((Ref ref) async => _fakeOverview(visitors: 40)),
        breakdownProvider(
          breakdownArgs(BreakdownDimension.page, only('event:page', '/about')),
        ).overrideWith((Ref ref) async => fakeRows(<(String, int)>[('/about', 40)])),
      ]);
      await tester.pumpAndSettle();

      await tester.ensureVisible(find.text('/a==b'));
      await tester.tap(find.text('/a==b'));
      await tester.pumpAndSettle();

      expect(find.byType(InputChip), findsNothing);
      expect(find.text('This server can\'t filter on "/a==b"'), findsOneWidget);
      expect(find.text(NumberFormat.compact().format(1423)), findsOneWidget);

      // A value it can carry still goes through.
      await tester.tap(find.text('/about'));
      await tester.pumpAndSettle();
      expect(find.widgetWithText(InputChip, 'Page is /about'), findsOneWidget);
    });

    testWidgets('nor one picked from the full list', (WidgetTester tester) async {
      await _pump(tester, <Override>[
        configProvider.overrideWith(() => _StoredConfig(apiVersion: ApiVersion.v1)),
        overviewProvider(args30).overrideWith((Ref ref) async => _fakeOverview()),
        breakdownProvider(
          breakdownArgs(BreakdownDimension.page),
        ).overrideWith((Ref ref) async => fakeRows(<(String, int)>[('/blog', 812)], hasMore: true)),
        breakdownListProvider((
          serverId: _serverId,
          siteId: _siteId,
          range: args30.range,
          filters: StatsFilters.none,
          dimension: BreakdownDimension.page,
          page: 1,
        )).overrideWith((Ref ref) async => fakeRows(<(String, int)>[('/blog', 812), ('/a==b', 3)])),
      ]);
      await tester.pumpAndSettle();

      await tester.ensureVisible(find.text('Show more'));
      await tester.tap(find.text('Show more'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('/a==b'));
      await tester.pumpAndSettle();

      // Back on the dashboard, with nothing filtered.
      expect(find.text('Show more'), findsOneWidget);
      expect(find.byType(InputChip), findsNothing);
      expect(find.text('This server can\'t filter on "/a==b"'), findsOneWidget);
    });

    testWidgets('a visit duration or bounce rate the server would not count has no card', (WidgetTester tester) async {
      await _pump(tester, <Override>[
        overviewProvider(args30).overrideWith(
          (Ref ref) async => OverviewData(
            aggregate: AggregateStats(visitors: 62, pageviews: 0, bounceRate: null, visitDurationSeconds: null),
            timeseries: <TimeseriesPoint>[TimeseriesPoint(time: DateTime(2026, 7, 1), visitors: 62)],
          ),
        ),
        breakdownProvider(
          breakdownArgs(BreakdownDimension.page),
        ).overrideWith((Ref ref) async => fakeRows(<(String, int)>[('/blog', 62)])),
      ]);
      await tester.pumpAndSettle();

      expect(find.text('Visitors'), findsOneWidget);
      expect(find.text('Visit duration'), findsNothing);
      expect(find.text('Bounce rate'), findsNothing);
    });

    testWidgets('a v2 server takes any value', (WidgetTester tester) async {
      final StatsFilters odd = only('event:page', '/a==b');
      await _pump(tester, <Override>[
        configProvider.overrideWith(() => _StoredConfig(apiVersion: ApiVersion.v2)),
        overviewProvider(args30).overrideWith((Ref ref) async => _fakeOverview()),
        overviewProvider(overviewArgs(odd)).overrideWith((Ref ref) async => _fakeOverview(visitors: 812)),
        breakdownProvider(
          breakdownArgs(BreakdownDimension.page),
        ).overrideWith((Ref ref) async => fakeRows(<(String, int)>[('/a==b', 812)])),
        breakdownProvider(
          breakdownArgs(BreakdownDimension.page, odd),
        ).overrideWith((Ref ref) async => fakeRows(<(String, int)>[('/a==b', 812)])),
      ]);
      await tester.pumpAndSettle();

      await tester.ensureVisible(find.text('/a==b'));
      await tester.tap(find.text('/a==b'));
      await tester.pumpAndSettle();

      expect(find.widgetWithText(InputChip, 'Page is /a==b'), findsOneWidget);
    });

    testWidgets('Show more under a filter lists what the filter leaves', (WidgetTester tester) async {
      final StatsFilters blog = only('event:page', '/blog');
      await _pump(tester, <Override>[
        overviewProvider(args30).overrideWith((Ref ref) async => _fakeOverview()),
        overviewProvider(overviewArgs(blog)).overrideWith((Ref ref) async => _fakeOverview(visitors: 812)),
        breakdownProvider(
          breakdownArgs(BreakdownDimension.page),
        ).overrideWith((Ref ref) async => fakeRows(<(String, int)>[('/blog', 812)])),
        breakdownProvider(
          breakdownArgs(BreakdownDimension.page, blog),
        ).overrideWith((Ref ref) async => fakeRows(<(String, int)>[('/blog', 812)])),
        breakdownProvider(
          breakdownArgs(BreakdownDimension.country, blog),
        ).overrideWith((Ref ref) async => fakeRows(<(String, int)>[('US', 500)], hasMore: true)),
        placesSupportedProvider((serverId: _serverId, siteId: _siteId)).overrideWith((Ref ref) async => false),
        // The only list there is an answer for. One asked for without the
        // filter would have nothing to show.
        breakdownListProvider((
          serverId: _serverId,
          siteId: _siteId,
          range: args30.range,
          filters: blog,
          dimension: BreakdownDimension.country,
          page: 1,
        )).overrideWith((Ref ref) async => fakeRows(<(String, int)>[('US', 500), ('FR', 7)])),
      ]);
      await tester.pumpAndSettle();

      await tester.ensureVisible(find.text('/blog'));
      await tester.tap(find.text('/blog'));
      await tester.pumpAndSettle();
      await tester.ensureVisible(find.text('Countries'));
      await tester.tap(find.text('Countries'));
      await tester.pumpAndSettle();
      await tester.ensureVisible(find.text('Show more'));
      await tester.tap(find.text('Show more'));
      await tester.pumpAndSettle();

      expect(find.text('🇫🇷 France'), findsOneWidget);
    });
  });

  group('properties', () {
    List<Override> withPages(List<Override> overrides) => <Override>[
      overviewProvider(args30).overrideWith((Ref ref) async => _fakeOverview()),
      breakdownProvider(
        breakdownArgs(BreakdownDimension.page),
      ).overrideWith((Ref ref) async => fakeRows(<(String, int)>[('/blog', 812)])),
      ...overrides,
    ];

    Future<void> openTab(WidgetTester tester) async {
      await tester.pumpAndSettle();
      await tester.ensureVisible(find.text('Properties'));
      await tester.tap(find.text('Properties'));
      await tester.pumpAndSettle();
    }

    testWidgets('a name typed in on an empty tab becomes its report', (WidgetTester tester) async {
      await _pump(
        tester,
        withPages(<Override>[
          configProvider.overrideWith(_SiteConfig.new),
          breakdownProvider(
            breakdownArgs(const BreakdownDimension.property('author')),
          ).overrideWith((Ref ref) async => fakeRows(<(String, int)>[('Jane', 40), ('(none)', 12)])),
        ]),
      );
      await openTab(tester);

      await tester.tap(find.text('Add property'));
      await tester.pumpAndSettle();
      // Saved straight from the field, without a tap on its own add button.
      await tester.enterText(find.byType(TextField), '  author ');
      await tester.tap(find.text('Save'));
      await tester.pumpAndSettle();

      expect(find.text('Add property'), findsNothing);
      expect(find.text('author'), findsOneWidget);
      expect(find.text('Jane'), findsOneWidget);
      expect(find.text('(none)'), findsOneWidget);
    });

    testWidgets('several names make a switch, and a row filters on its value', (WidgetTester tester) async {
      final StatsFilters jane = StatsFilters.none.adding(<StatsFilter>[
        const StatsFilter('event:props:author', 'Jane'),
      ]);
      await _pump(
        tester,
        withPages(<Override>[
          configProvider.overrideWith(() => _SiteConfig(properties: <String>['author', 'plan'])),
          overviewProvider((
            serverId: _serverId,
            siteId: _siteId,
            range: args30.range,
            filters: jane,
          )).overrideWith((Ref ref) async => _fakeOverview()),
          breakdownProvider(
            breakdownArgs(const BreakdownDimension.property('author')),
          ).overrideWith((Ref ref) async => fakeRows(<(String, int)>[('Jane', 40)])),
          breakdownProvider(
            breakdownArgs(const BreakdownDimension.property('author'), jane),
          ).overrideWith((Ref ref) async => fakeRows(<(String, int)>[('Jane', 40)])),
          breakdownProvider(
            breakdownArgs(const BreakdownDimension.property('plan')),
          ).overrideWith((Ref ref) async => fakeRows(<(String, int)>[('Pro', 7)])),
        ]),
      );
      await openTab(tester);

      expect(find.text('Jane'), findsOneWidget);
      await tester.tap(find.text('plan'));
      await tester.pumpAndSettle();
      expect(find.text('Pro'), findsOneWidget);

      await tester.tap(find.text('author'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Jane'));
      await tester.pumpAndSettle();

      expect(find.widgetWithText(InputChip, 'author is Jane'), findsOneWidget);
    });

    testWidgets('a v1 server, which keeps only the first, is not sent a second property filter', (
      WidgetTester tester,
    ) async {
      final StatsFilters jane = StatsFilters.none.adding(<StatsFilter>[
        const StatsFilter('event:props:author', 'Jane'),
      ]);
      await _pump(
        tester,
        withPages(<Override>[
          configProvider.overrideWith(
            () => _SiteConfig(properties: <String>['author', 'plan'], apiVersion: ApiVersion.v1),
          ),
          overviewProvider((
            serverId: _serverId,
            siteId: _siteId,
            range: args30.range,
            filters: jane,
          )).overrideWith((Ref ref) async => _fakeOverview()),
          breakdownProvider(
            breakdownArgs(const BreakdownDimension.property('author')),
          ).overrideWith((Ref ref) async => fakeRows(<(String, int)>[('Jane', 40), ('Ann', 3)])),
          breakdownProvider(
            breakdownArgs(const BreakdownDimension.property('author'), jane),
          ).overrideWith((Ref ref) async => fakeRows(<(String, int)>[('Jane', 40)])),
          breakdownProvider(
            breakdownArgs(const BreakdownDimension.property('plan'), jane),
          ).overrideWith((Ref ref) async => fakeRows(<(String, int)>[('Pro', 7)])),
        ]),
      );
      await openTab(tester);
      await tester.tap(find.text('Jane'));
      await tester.pumpAndSettle();

      await tester.tap(find.text('plan'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Pro'));
      await tester.pumpAndSettle();

      expect(find.text('This server can filter on one property at a time'), findsOneWidget);
      expect(find.byType(InputChip), findsOneWidget);
      expect(find.widgetWithText(InputChip, 'author is Jane'), findsOneWidget);
    });

    testWidgets('the edit dialog removes a name and turns down one already there', (WidgetTester tester) async {
      await _pump(
        tester,
        withPages(<Override>[
          configProvider.overrideWith(() => _SiteConfig(properties: <String>['author', 'plan'])),
          breakdownProvider(
            breakdownArgs(const BreakdownDimension.property('author')),
          ).overrideWith((Ref ref) async => fakeRows(<(String, int)>[('Jane', 40)])),
          breakdownProvider(
            breakdownArgs(const BreakdownDimension.property('plan')),
          ).overrideWith((Ref ref) async => fakeRows(<(String, int)>[('Pro', 7)])),
        ]),
      );
      await openTab(tester);

      await tester.tap(find.byTooltip('Edit properties'));
      await tester.pumpAndSettle();
      await tester.enterText(find.byType(TextField), 'plan');
      await tester.tap(find.text('Save'));
      await tester.pumpAndSettle();
      expect(find.text('Already on the list'), findsOneWidget);

      await tester.enterText(find.byType(TextField), '');
      await tester.tap(find.byTooltip('Remove author'));
      await tester.tap(find.text('Save'));
      await tester.pumpAndSettle();

      // One report left, named rather than switched to, and the one it was
      // on gone with its name.
      expect(find.byType(SegmentedButton<BreakdownDimension>), findsNothing);
      expect(find.text('plan'), findsOneWidget);
      expect(find.text('Pro'), findsOneWidget);
      expect(find.text('Jane'), findsNothing);
    });

    testWidgets('several names go in at once, parted by commas', (WidgetTester tester) async {
      await _pump(
        tester,
        withPages(<Override>[
          configProvider.overrideWith(() => _SiteConfig(properties: <String>['plan'])),
          for (final String name in <String>['plan', 'author', 'kind'])
            breakdownProvider(
              breakdownArgs(BreakdownDimension.property(name)),
            ).overrideWith((Ref ref) async => fakeRows(<(String, int)>[])),
        ]),
      );
      await openTab(tester);

      await tester.tap(find.byTooltip('Edit properties'));
      await tester.pumpAndSettle();
      // Spaces, an empty part, a repeat, and one already on the list.
      await tester.enterText(find.byType(TextField), ' author,,kind , plan, author');
      await tester.tap(find.byTooltip('Add'));
      await tester.pumpAndSettle();

      expect(find.descendant(of: find.byType(AlertDialog), matching: find.byType(ListTile)), findsNWidgets(3));
      for (final String name in <String>['plan', 'author', 'kind']) {
        expect(find.byTooltip('Remove $name'), findsOneWidget);
      }

      await tester.enterText(find.byType(TextField), 'plan, kind');
      await tester.tap(find.byTooltip('Add'));
      await tester.pumpAndSettle();
      expect(find.text('All already on the list'), findsOneWidget);
    });

    testWidgets('Cancel leaves the names as they were', (WidgetTester tester) async {
      await _pump(tester, withPages(<Override>[configProvider.overrideWith(_SiteConfig.new)]));
      await openTab(tester);

      await tester.tap(find.text('Add property'));
      await tester.pumpAndSettle();
      await tester.enterText(find.byType(TextField), 'author');
      await tester.tap(find.text('Cancel'));
      await tester.pumpAndSettle();

      expect(find.text('Add property'), findsOneWidget);
    });
  });

  group('goal drill-down', () {
    for (final (String goal, String property, String value) in <(String, String, String)>[
      ('Outbound Link: Click', 'url', 'https://github.com/x'),
      ('File Download', 'url', 'https://example.com/a.pdf'),
      ('404', 'path', '/old-page'),
    ]) {
      testWidgets('a filter on "$goal" turns the Goals tab into its $property list', (WidgetTester tester) async {
        final StatsFilters onGoal = StatsFilters.none.adding(<StatsFilter>[StatsFilter('event:goal', goal)]);
        await _pump(tester, <Override>[
          overviewProvider(args30).overrideWith((Ref ref) async => _fakeOverview()),
          overviewProvider((
            serverId: _serverId,
            siteId: _siteId,
            range: args30.range,
            filters: onGoal,
          )).overrideWith((Ref ref) async => _fakeOverview()),
          breakdownProvider(
            breakdownArgs(BreakdownDimension.page),
          ).overrideWith((Ref ref) async => fakeRows(<(String, int)>[('/blog', 812)])),
          breakdownProvider(
            breakdownArgs(BreakdownDimension.goal),
          ).overrideWith((Ref ref) async => fakeRows(<(String, int)>[(goal, 30), ('Signup', 9)])),
          breakdownProvider(
            breakdownArgs(BreakdownDimension.property(property), onGoal),
          ).overrideWith((Ref ref) async => fakeRows(<(String, int)>[(value, 30)])),
        ]);
        await tester.pumpAndSettle();
        await tester.ensureVisible(find.text('Goals'));
        await tester.tap(find.text('Goals'));
        await tester.pumpAndSettle();

        await tester.tap(find.text(goal));
        await tester.pumpAndSettle();

        expect(find.widgetWithText(InputChip, 'Goal is $goal'), findsOneWidget);
        expect(find.text(value), findsOneWidget);
        expect(find.text('Uniques'), findsNothing);

        await tester.tap(find.byTooltip('Remove filter'));
        await tester.pumpAndSettle();

        expect(find.text('Signup'), findsOneWidget);
        expect(find.text('Uniques'), findsOneWidget);
      });
    }

    testWidgets('any other goal keeps the goal list', (WidgetTester tester) async {
      final StatsFilters signup = StatsFilters.none.adding(<StatsFilter>[const StatsFilter('event:goal', 'Signup')]);
      await _pump(tester, <Override>[
        overviewProvider(args30).overrideWith((Ref ref) async => _fakeOverview()),
        overviewProvider((
          serverId: _serverId,
          siteId: _siteId,
          range: args30.range,
          filters: signup,
        )).overrideWith((Ref ref) async => _fakeOverview()),
        breakdownProvider(
          breakdownArgs(BreakdownDimension.page),
        ).overrideWith((Ref ref) async => fakeRows(<(String, int)>[('/blog', 812)])),
        breakdownProvider(
          breakdownArgs(BreakdownDimension.goal),
        ).overrideWith((Ref ref) async => fakeRows(<(String, int)>[('Signup', 9)])),
        breakdownProvider(
          breakdownArgs(BreakdownDimension.goal, signup),
        ).overrideWith((Ref ref) async => fakeRows(<(String, int)>[('Signup', 9)])),
      ]);
      await tester.pumpAndSettle();
      await tester.ensureVisible(find.text('Goals'));
      await tester.tap(find.text('Goals'));
      await tester.pumpAndSettle();

      await tester.tap(find.text('Signup'));
      await tester.pumpAndSettle();

      expect(find.widgetWithText(InputChip, 'Goal is Signup'), findsOneWidget);
      expect(find.text('Uniques'), findsOneWidget);
    });
  });
}
