import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:drausible/src/api/api_exception.dart';
import 'package:drausible/src/models/date_range.dart';
import 'package:drausible/src/models/stats.dart';
import 'package:drausible/src/providers/stats_providers.dart';
import 'package:drausible/src/ui/screens/breakdown_screen.dart';

const String _serverId = 'srv1';
const String _siteId = 'site1';

({String serverId, String siteId, DateRangeSel range, StatsFilters filters, BreakdownDimension dimension, int page})
_args(int page, [BreakdownDimension dimension = BreakdownDimension.page]) => (
  serverId: _serverId,
  siteId: _siteId,
  range: const DateRangeSel.d30(),
  filters: StatsFilters.none,
  dimension: dimension,
  page: page,
);

/// Rows named /p[from] to /p[to], each with fewer visitors than the one before.
BreakdownResult _rows(int from, int to, {required bool hasMore}) => BreakdownResult(
  rows: <BreakdownRow>[for (int i = from; i <= to; i++) BreakdownRow(name: '/p$i', visitors: 1000 - i)],
  hasMore: hasMore,
);

Future<void> _pump(
  WidgetTester tester,
  List<Override> overrides, {
  BreakdownDimension dimension = BreakdownDimension.page,
  String title = 'Top pages',
}) async {
  tester.view.physicalSize = const Size(420, 890);
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(
    ProviderScope(
      overrides: overrides,
      child: MaterialApp(
        home: BreakdownScreen(
          serverId: _serverId,
          siteId: _siteId,
          siteTitle: 'example.com',
          range: const DateRangeSel.d30(),
          dimension: dimension,
          title: title,
        ),
      ),
    ),
  );
}

void main() {
  testWidgets('says so when the rows leave imported data out', (WidgetTester tester) async {
    await _pump(tester, <Override>[
      breakdownListProvider(_args(1)).overrideWith(
        (Ref ref) async => BreakdownResult(
          rows: <BreakdownRow>[BreakdownRow(name: '/p1', visitors: 9)],
          hasMore: false,
          importsSkipped: true,
        ),
      ),
    ]);
    await tester.pumpAndSettle();

    expect(find.text('Imported data is left out of this list.'), findsOneWidget);
    expect(find.text('/p1'), findsOneWidget);
  });

  testWidgets('shows what the list is of, and the first page of rows', (WidgetTester tester) async {
    await _pump(tester, <Override>[
      breakdownListProvider(_args(1)).overrideWith((Ref ref) async => _rows(1, 3, hasMore: false)),
    ]);
    await tester.pumpAndSettle();

    expect(find.text('Top pages'), findsOneWidget);
    expect(find.text('example.com · 30 days'), findsOneWidget);
    expect(find.text('/p1'), findsOneWidget);
    expect(find.text('/p3'), findsOneWidget);
    expect(find.text('999'), findsOneWidget);
  });

  testWidgets('the next page loads only near the end of the list', (WidgetTester tester) async {
    int secondPageCalls = 0;
    await _pump(tester, <Override>[
      breakdownListProvider(_args(1)).overrideWith((Ref ref) async => _rows(1, 100, hasMore: true)),
      breakdownListProvider(_args(2)).overrideWith((Ref ref) async {
        secondPageCalls++;
        return _rows(101, 130, hasMore: false);
      }),
    ]);
    await tester.pumpAndSettle();
    expect(secondPageCalls, 0);

    await tester.scrollUntilVisible(find.text('/p130'), 500);
    await tester.pumpAndSettle();

    expect(secondPageCalls, 1);
    expect(find.text('/p130'), findsOneWidget);
    expect(find.byType(CircularProgressIndicator), findsNothing);
  });

  testWidgets('nothing more is asked for after a page the server did not fill', (WidgetTester tester) async {
    int secondPageCalls = 0;
    await _pump(tester, <Override>[
      breakdownListProvider(_args(1)).overrideWith((Ref ref) async => _rows(1, 40, hasMore: false)),
      breakdownListProvider(_args(2)).overrideWith((Ref ref) async {
        secondPageCalls++;
        return _rows(41, 50, hasMore: false);
      }),
    ]);
    await tester.pumpAndSettle();

    await tester.scrollUntilVisible(find.text('/p40'), 500);
    await tester.pumpAndSettle();

    expect(secondPageCalls, 0);
  });

  testWidgets('a page that fails keeps the rows above it and can be retried', (WidgetTester tester) async {
    int secondPageCalls = 0;
    await _pump(tester, <Override>[
      breakdownListProvider(_args(1)).overrideWith((Ref ref) async => _rows(1, 100, hasMore: true)),
      breakdownListProvider(_args(2)).overrideWith((Ref ref) async {
        secondPageCalls++;
        if (secondPageCalls == 1) throw const RateLimitedException();
        return _rows(101, 105, hasMore: false);
      }),
    ]);
    await tester.pumpAndSettle();

    await tester.scrollUntilVisible(find.widgetWithText(TextButton, 'Retry'), 500);
    await tester.pumpAndSettle();
    expect(find.text('/p100'), findsOneWidget);

    await tester.tap(find.widgetWithText(TextButton, 'Retry'));
    await tester.pumpAndSettle();
    await tester.scrollUntilVisible(find.text('/p105'), 500);

    expect(find.text('/p105'), findsOneWidget);
    expect(find.widgetWithText(TextButton, 'Retry'), findsNothing);
  });

  testWidgets('a first page that fails shows the error with a retry', (WidgetTester tester) async {
    await _pump(tester, <Override>[
      breakdownListProvider(_args(1)).overrideWith((Ref ref) async => throw const UnauthorizedException()),
    ]);
    await tester.pumpAndSettle();

    expect(find.text('API key or site rejected'), findsOneWidget);
    expect(find.widgetWithText(TextButton, 'Retry'), findsOneWidget);
  });

  testWidgets('an empty list says so', (WidgetTester tester) async {
    await _pump(tester, <Override>[
      breakdownListProvider(_args(1)).overrideWith((Ref ref) async => _rows(1, 0, hasMore: false)),
    ]);
    await tester.pumpAndSettle();

    expect(find.text('No data for this range'), findsOneWidget);
  });

  testWidgets('countries get their flag and full name', (WidgetTester tester) async {
    await _pump(
      tester,
      <Override>[
        breakdownListProvider(_args(1, BreakdownDimension.country)).overrideWith(
          (Ref ref) async =>
              BreakdownResult(rows: <BreakdownRow>[BreakdownRow(name: 'DE', visitors: 120)], hasMore: false),
        ),
      ],
      dimension: BreakdownDimension.country,
      title: 'Countries',
    );
    await tester.pumpAndSettle();

    expect(find.text('🇩🇪 Germany'), findsOneWidget);
  });

  testWidgets('a tap on a row closes the list and hands back the filter for it', (WidgetTester tester) async {
    List<StatsFilter>? picked;
    tester.view.physicalSize = const Size(420, 890);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      ProviderScope(
        overrides: <Override>[
          breakdownListProvider(_args(1)).overrideWith((Ref ref) async => _rows(1, 3, hasMore: false)),
        ],
        child: MaterialApp(
          home: Builder(
            builder: (BuildContext context) => TextButton(
              onPressed: () async {
                picked = await Navigator.of(context).push(
                  MaterialPageRoute<List<StatsFilter>>(
                    builder: (BuildContext context) => const BreakdownScreen(
                      serverId: _serverId,
                      siteId: _siteId,
                      siteTitle: 'example.com',
                      range: DateRangeSel.d30(),
                      dimension: BreakdownDimension.page,
                      title: 'Top pages',
                    ),
                  ),
                );
              },
              child: const Text('open'),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();

    await tester.tap(find.text('/p2'));
    await tester.pumpAndSettle();

    expect(find.text('Top pages'), findsNothing);
    expect(picked, <StatsFilter>[const StatsFilter('event:page', '/p2')]);
  });

  testWidgets('a list opened under filters asks with them and says so', (WidgetTester tester) async {
    final StatsFilters filters = StatsFilters.none.adding(<StatsFilter>[const StatsFilter('visit:country', 'DE')]);
    tester.view.physicalSize = const Size(420, 890);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      ProviderScope(
        overrides: <Override>[
          breakdownListProvider((
            serverId: _serverId,
            siteId: _siteId,
            range: const DateRangeSel.d30(),
            filters: filters,
            dimension: BreakdownDimension.page,
            page: 1,
          )).overrideWith((Ref ref) async => _rows(1, 2, hasMore: false)),
        ],
        child: MaterialApp(
          home: BreakdownScreen(
            serverId: _serverId,
            siteId: _siteId,
            siteTitle: 'example.com',
            range: const DateRangeSel.d30(),
            filters: filters,
            dimension: BreakdownDimension.page,
            title: 'Top pages',
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('example.com · 30 days · filtered'), findsOneWidget);
    expect(find.text('/p1'), findsOneWidget);
  });
}
