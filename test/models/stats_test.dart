import 'package:flutter_test/flutter_test.dart';

import 'package:drausible/src/models/stats.dart';

void main() {
  group('StatsFilters', () {
    test('two sets with the same filters are equal, so they hit the same cache entry', () {
      final StatsFilters a = StatsFilters.none.adding(<StatsFilter>[const StatsFilter('event:page', '/pricing')]);
      final StatsFilters b = StatsFilters.none.adding(<StatsFilter>[const StatsFilter('event:page', '/pricing')]);

      expect(a, b);
      expect(a.hashCode, b.hashCode);
      expect(a, isNot(StatsFilters.none));
    });

    test('a second value for a dimension takes the place of the first', () {
      final StatsFilters filters = StatsFilters.none
          .adding(<StatsFilter>[const StatsFilter('event:page', '/'), const StatsFilter('visit:country', 'DE')])
          .adding(<StatsFilter>[const StatsFilter('event:page', '/pricing')]);

      expect(filters.items, <StatsFilter>[
        const StatsFilter('event:page', '/pricing'),
        const StatsFilter('visit:country', 'DE'),
      ]);
    });

    test('without drops one dimension and keeps the rest', () {
      final StatsFilters filters = StatsFilters.none
          .adding(<StatsFilter>[const StatsFilter('event:page', '/'), const StatsFilter('visit:country', 'DE')])
          .without('event:page');

      expect(filters.items, <StatsFilter>[const StatsFilter('visit:country', 'DE')]);
      expect(filters.has('event:page'), isFalse);
      expect(filters.without('visit:country'), StatsFilters.none);
    });

    test('v2 writes each filter as an "is" clause', () {
      final StatsFilters filters = StatsFilters.none.adding(<StatsFilter>[
        const StatsFilter('visit:source', 'Google'),
        const StatsFilter('event:goal', 'Outbound Link: Click'),
      ]);

      expect(filters.v2, <List<Object>>[
        <Object>[
          'is',
          'visit:source',
          <String>['Google'],
        ],
        <Object>[
          'is',
          'event:goal',
          <String>['Outbound Link: Click'],
        ],
      ]);
    });

    test('v1 joins them with semicolons and escapes a bar', () {
      final StatsFilters filters = StatsFilters.none.adding(<StatsFilter>[
        const StatsFilter('visit:source', 'Hacker News'),
        const StatsFilter('event:page', '/a|b'),
      ]);

      expect(filters.v1, r'visit:source==Hacker News;event:page==/a\|b');
    });
  });

  test('a value the v1 filter string has no way to write does not fit it', () {
    for (final String value in <String>['/sale;x', '/docs/*', 'spring==sale', 'a!=b', 'Spring ', ' Spring']) {
      expect(StatsFilter('event:page', value).fitsV1, isFalse, reason: value);
    }
    for (final String value in <String>['/pricing', 'a|b', 'x=y', 'Outbound Link: Click', 'wow!', 'Spring sale']) {
      expect(StatsFilter('event:page', value).fitsV1, isTrue, reason: value);
    }
  });

  test('a goal named with stars still fits v1, which knows it by that name', () {
    expect(const StatsFilter('event:goal', 'Visit /blog**').fitsV1, isTrue);
    expect(const StatsFilter('event:goal', 'a==b').fitsV1, isFalse);
  });

  group('filtersFor', () {
    test('a plain row filters on its own dimension', () {
      expect(BreakdownDimension.country.filtersFor(BreakdownRow(name: 'DE', visitors: 1)), <StatsFilter>[
        const StatsFilter('visit:country', 'DE'),
      ]);
    });

    test('a scroll depth row filters on its page', () {
      expect(
        BreakdownDimension.scrollDepth.filtersFor(BreakdownRow(name: '/blog', visitors: 1, metric: 40)),
        <StatsFilter>[const StatsFilter('event:page', '/blog')],
      );
    });

    test('a version row filters on the browser and on the version', () {
      final BreakdownRow row = BreakdownRow(name: 'Chrome 120.0', visitors: 1, parts: <String>['Chrome', '120.0']);

      expect(BreakdownDimension.browserVersion.filtersFor(row), <StatsFilter>[
        const StatsFilter('visit:browser', 'Chrome'),
        const StatsFilter('visit:browser_version', '120.0'),
      ]);
    });
  });
}
