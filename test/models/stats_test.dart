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

  test('a property name v1 cannot carry keeps the filter off v1, whatever the value', () {
    expect(const StatsFilter('event:props:plan==tier', 'Pro').fitsV1, isFalse);
    expect(const StatsFilter('event:props:a;b', 'Pro').fitsV1, isFalse);
    expect(const StatsFilter('event:props:plan', 'Pro').fitsV1, isTrue);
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

  group('custom properties', () {
    test('two reports on the same property are equal, so they hit the same cache entry', () {
      const String name = 'author';
      final BreakdownDimension a = BreakdownDimension.property(name);
      final BreakdownDimension b = BreakdownDimension.property(name);

      expect(a, b);
      expect(a.hashCode, b.hashCode);
      expect(a, isNot(const BreakdownDimension.property('plan')));
      expect(a.propertyName, 'author');
      expect(BreakdownDimension.page.propertyName, isNull);
    });

    test('a row filters on its value of the property', () {
      expect(
        const BreakdownDimension.property('author').filtersFor(BreakdownRow(name: 'Jane', visitors: 1)),
        <StatsFilter>[const StatsFilter('event:props:author', 'Jane')],
      );
    });

    test('scroll depth and top pages stay apart, sharing a dimension', () {
      expect(BreakdownDimension.scrollDepth, isNot(BreakdownDimension.page));
    });
  });

  test('valueOf reads what a dimension is filtered on', () {
    final StatsFilters filters = StatsFilters.none.adding(<StatsFilter>[const StatsFilter('event:goal', '404')]);

    expect(filters.valueOf('event:goal'), '404');
    expect(filters.valueOf('event:page'), isNull);
  });
}
