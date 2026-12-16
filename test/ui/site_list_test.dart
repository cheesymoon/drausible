import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:intl/intl.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:drausible/src/api/api_exception.dart';
import 'package:drausible/src/api/plausible_api.dart';
import 'package:drausible/src/models/date_range.dart';
import 'package:drausible/src/models/server.dart';
import 'package:drausible/src/models/site.dart';
import 'package:drausible/src/models/stats.dart';
import 'package:drausible/src/providers/config_providers.dart';
import 'package:drausible/src/providers/stats_providers.dart';
import 'package:drausible/src/repositories/config_repository.dart';
import 'package:drausible/src/repositories/stats_repository.dart';
import 'package:drausible/src/ui/screens/site_list_screen.dart';

class FakeKeyStore implements KeyStore {
  final Map<String, String> values = <String, String>{};

  @override
  Future<String?> read(String key) async => values[key];

  @override
  Future<void> write(String key, String value) async {
    values[key] = value;
  }

  @override
  Future<void> delete(String key) async {
    values.remove(key);
  }
}

/// Answers for example.com only; every other site gets the server's 401.
/// Holds every answer back until [gate] opens, then answers for any site.
class _GatedApi extends _OneSiteApi {
  _GatedApi(this.gate);

  final Future<void> gate;

  @override
  Future<AggregateStats> aggregate(
    String siteId,
    DateRangeSel range, {
    StatsFilters filters = StatsFilters.none,
  }) async {
    await gate;
    return AggregateStats(visitors: 0, pageviews: 0, bounceRate: 0, visitDurationSeconds: 0);
  }
}

class _OneSiteApi implements PlausibleApi {
  @override
  Future<AggregateStats> aggregate(
    String siteId,
    DateRangeSel range, {
    StatsFilters filters = StatsFilters.none,
  }) async {
    if (siteId != 'example.com') throw const UnauthorizedException();
    return AggregateStats(visitors: 0, pageviews: 0, bounceRate: 0, visitDurationSeconds: 0);
  }

  @override
  Future<List<TimeseriesPoint>> timeseries(
    String siteId,
    DateRangeSel range, {
    StatsFilters filters = StatsFilters.none,
  }) async => <TimeseriesPoint>[];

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

final Server _server = Server(id: 'srv1', name: 'My server', baseUrl: Uri.parse('https://plausible.example.org'));
final Site _site = Site(id: 'site1', serverId: 'srv1', domain: 'example.com');
final Site _otherSite = Site(id: 'site2', serverId: 'srv1', domain: 'other.example.com');
const ({String serverId, String siteId}) _previewArgs = (serverId: 'srv1', siteId: 'site1');
const ({String serverId, String siteId}) _otherPreviewArgs = (serverId: 'srv1', siteId: 'site2');

Future<void> _pump(WidgetTester tester, List<Override> overrides, {List<Site>? sites}) async {
  SharedPreferences.setMockInitialValues(<String, Object>{
    'config_v1': jsonEncode(<String, dynamic>{
      'schemaVersion': 1,
      'servers': <dynamic>[_server.toJson()],
      'sites': <dynamic>[
        for (final Site site in sites ?? <Site>[_site]) site.toJson(),
      ],
    }),
  });
  await tester.pumpWidget(
    ProviderScope(
      overrides: <Override>[keyStoreProvider.overrideWithValue(FakeKeyStore()), ...overrides],
      child: MaterialApp(home: SiteListScreen(server: _server)),
    ),
  );
  await tester.pumpAndSettle();
}

void main() {
  testWidgets('shows the compact visitor count for the site preview', (WidgetTester tester) async {
    await _pump(tester, <Override>[
      sitePreviewProvider(_previewArgs).overrideWith(
        (Ref ref) async => (
          visitors: 1423,
          points: <TimeseriesPoint>[
            TimeseriesPoint(time: DateTime(2026, 8, 7, 0), visitors: 10),
            TimeseriesPoint(time: DateTime(2026, 8, 7, 1), visitors: 20),
          ],
        ),
      ),
    ]);

    expect(find.text('example.com'), findsOneWidget);
    expect(find.text(NumberFormat.compact().format(1423)), findsOneWidget);
  });

  testWidgets('loading state renders no visitor count', (WidgetTester tester) async {
    await _pump(tester, <Override>[
      sitePreviewProvider(
        _previewArgs,
      ).overrideWith((Ref ref) => Completer<({int visitors, List<TimeseriesPoint> points})>().future),
    ]);

    final Finder tile = find.byType(ListTile);
    expect(tile, findsOneWidget);
    // Only the title Text remains, with no count rendered while the preview loads.
    expect(find.descendant(of: tile, matching: find.byType(Text)), findsOneWidget);
  });

  testWidgets('pull-to-refresh reloads site previews', (WidgetTester tester) async {
    int loads = 0;
    await _pump(tester, <Override>[
      sitePreviewProvider(_previewArgs).overrideWith((Ref ref) async {
        loads += 1;
        return (visitors: loads, points: <TimeseriesPoint>[]);
      }),
    ]);

    expect(loads, 1);
    expect(find.text('1'), findsOneWidget);

    await tester.drag(find.byType(ListView), const Offset(0, 300));
    await tester.pump();
    await tester.pumpAndSettle();

    expect(loads, 2);
    expect(find.text('2'), findsOneWidget);
  });

  testWidgets('one failing preview does not stop the others refreshing', (WidgetTester tester) async {
    int loads = 0;
    await _pump(
      tester,
      <Override>[
        sitePreviewProvider(_previewArgs).overrideWith((Ref ref) async => throw StateError('preview failed')),
        sitePreviewProvider(_otherPreviewArgs).overrideWith((Ref ref) async {
          loads += 1;
          return (visitors: loads, points: <TimeseriesPoint>[]);
        }),
      ],
      sites: <Site>[_site, _otherSite],
    );

    expect(loads, 1);

    await tester.drag(find.byType(ListView), const Offset(0, 300));
    await tester.pump();
    await tester.pumpAndSettle();

    // The rejected refresh must not reach RefreshIndicator, and must not
    // cancel the sites queued behind it.
    expect(loads, 2);
    expect(find.text('2'), findsOneWidget);
  });

  testWidgets('long-press opens delete confirm and deleting removes the row', (WidgetTester tester) async {
    await _pump(tester, <Override>[
      sitePreviewProvider(_previewArgs).overrideWith((Ref ref) async => (visitors: 5, points: <TimeseriesPoint>[])),
    ]);

    expect(find.text('example.com'), findsOneWidget);

    await tester.longPress(find.text('example.com'));
    await tester.pumpAndSettle();

    expect(find.text('Delete site?'), findsOneWidget);

    await tester.tap(find.widgetWithText(TextButton, 'Delete'));
    await tester.pumpAndSettle();

    expect(find.text('example.com'), findsNothing);
  });

  testWidgets('adding a site the server does not have says so, and can still add it', (WidgetTester tester) async {
    await _pump(tester, <Override>[
      sitePreviewProvider(_previewArgs).overrideWith((Ref ref) async => (visitors: 5, points: <TimeseriesPoint>[])),
      statsRepositoryProvider.overrideWithValue(
        StatsRepository(
          getApiKey: (String serverId) async => 'key',
          apiFactory: (Server server, String apiKey) => _OneSiteApi(),
        ),
      ),
    ]);

    await tester.tap(find.byIcon(Icons.add));
    await tester.pumpAndSettle();
    await tester.enterText(find.widgetWithText(TextFormField, 'Domain'), 'exampel.com');
    await tester.tap(find.widgetWithText(FilledButton, 'Add'));
    await tester.pumpAndSettle();

    expect(find.textContaining('This server has no site called exampel.com'), findsOneWidget);
    expect(find.text('exampel.com'), findsOneWidget);

    await tester.tap(find.widgetWithText(FilledButton, 'Add anyway'));
    await tester.pumpAndSettle();

    expect(find.byType(AlertDialog), findsNothing);
    expect(find.text('exampel.com'), findsOneWidget);
  });

  testWidgets('a check answered after Cancel adds nothing and leaves the list open', (WidgetTester tester) async {
    final Completer<void> gate = Completer<void>();
    await _pump(tester, <Override>[
      sitePreviewProvider(_previewArgs).overrideWith((Ref ref) async => (visitors: 5, points: <TimeseriesPoint>[])),
      statsRepositoryProvider.overrideWithValue(
        StatsRepository(
          getApiKey: (String serverId) async => 'key',
          apiFactory: (Server server, String apiKey) => _GatedApi(gate.future),
        ),
      ),
    ]);

    await tester.tap(find.byIcon(Icons.add));
    await tester.pumpAndSettle();
    final Finder domain = find.widgetWithText(TextFormField, 'Domain');
    await tester.enterText(domain, 'other.example');
    await tester.tap(find.widgetWithText(FilledButton, 'Add'));
    await tester.pump();

    // The name can't change under a check that is already out.
    expect(tester.widget<TextField>(find.descendant(of: domain, matching: find.byType(TextField))).readOnly, isTrue);

    await tester.tap(find.widgetWithText(TextButton, 'Cancel'));
    await tester.pump();
    gate.complete();
    await tester.pumpAndSettle();

    expect(find.byType(AlertDialog), findsNothing);
    expect(find.text('example.com'), findsOneWidget);
    expect(find.text('other.example'), findsNothing);
  });

  testWidgets('the site check goes to the server as stored now, not as the screen opened it', (
    WidgetTester tester,
  ) async {
    final List<Uri> askedAt = <Uri>[];
    await _pump(tester, <Override>[
      sitePreviewProvider(_previewArgs).overrideWith((Ref ref) async => (visitors: 5, points: <TimeseriesPoint>[])),
      statsRepositoryProvider.overrideWithValue(
        StatsRepository(
          getApiKey: (String serverId) async => 'key',
          apiFactory: (Server server, String apiKey) {
            askedAt.add(server.baseUrl);
            return _OneSiteApi();
          },
        ),
      ),
    ]);
    final ProviderContainer container = ProviderScope.containerOf(tester.element(find.byType(SiteListScreen)));
    await container
        .read(configProvider.notifier)
        .updateServer(_server.copyWith(baseUrl: Uri.parse('https://stats.example.net')));
    await tester.pumpAndSettle();

    await tester.tap(find.byIcon(Icons.add));
    await tester.pumpAndSettle();
    // A name the server turns down keeps the dialog open and adds no row, so
    // no new preview asks anything: every request here is the check's.
    await tester.enterText(find.widgetWithText(TextFormField, 'Domain'), 'exampel.com');
    await tester.tap(find.widgetWithText(FilledButton, 'Add'));
    await tester.pumpAndSettle();

    expect(find.textContaining('This server has no site called exampel.com'), findsOneWidget);
    expect(askedAt, isNotEmpty);
    expect(askedAt, everyElement(Uri.parse('https://stats.example.net')));
  });
}
