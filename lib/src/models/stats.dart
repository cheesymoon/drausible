// Domain shapes for Plausible stats, decoupled from the v2 JSON wire format.

class AggregateStats {
  AggregateStats({
    required this.visitors,
    required this.pageviews,
    required this.bounceRate,
    required this.visitDurationSeconds,
    this.visits,
    this.viewsPerVisit,
    this.importsSkipped = false,
  });

  final int visitors;
  final int pageviews;

  /// Null where the server wouldn't count it: v1 under a goal or a property
  /// filter.
  final double? bounceRate;

  /// Null where the server wouldn't count it: v1 from 2.1 on, under a goal
  /// filter.
  final int? visitDurationSeconds;

  /// Null when the server never reported them. Servers too old for these two
  /// metrics reject a request that asks for them, so the dashboard leaves those
  /// cards out rather than showing a zero it made up.
  final int? visits;
  final double? viewsPerVisit;

  /// The site has imported data, and the server left it out because it can't
  /// answer this query's filters from it.
  final bool importsSkipped;
}

/// One condition on the stats: only visits or events whose [dimension] is
/// [value]. Dimensions are named as the v2 API names them.
class StatsFilter {
  const StatsFilter(this.dimension, this.value);

  final String dimension;
  final String value;

  /// Whether a v1 request can carry the value. Its filter string has no way
  /// to escape these: a semicolon starts the next filter, a star matches
  /// anything, and with a second operator in it the server drops the filter
  /// and answers as if there were none. Spaces at either end it trims off,
  /// and then looks for another value. A goal keeps its stars: a pageview
  /// goal such as "Visit /blog**" is named with them.
  /// A property name goes into the string as it is, so the same goes for it.
  bool get fitsV1 =>
      !value.contains(RegExp(dimension == 'event:goal' ? r'==|!=|;' : r'==|!=|[;*]')) &&
      value == value.trim() &&
      !dimension.contains(RegExp(r'==|!=|;'));

  @override
  bool operator ==(Object other) => other is StatsFilter && other.dimension == dimension && other.value == value;

  @override
  int get hashCode => Object.hash(dimension, value);
}

/// The filters on a dashboard, all of which have to hold. Immutable, and used
/// in Riverpod family args and cache keys, so equality has to be exact.
class StatsFilters {
  const StatsFilters._(this.items);

  static const StatsFilters none = StatsFilters._(<StatsFilter>[]);

  final List<StatsFilter> items;

  bool get isEmpty => items.isEmpty;

  bool has(String dimension) => items.any((StatsFilter filter) => filter.dimension == dimension);

  /// The value [dimension] is filtered on, if it is.
  String? valueOf(String dimension) {
    for (final StatsFilter filter in items) {
      if (filter.dimension == dimension) return filter.value;
    }
    return null;
  }

  /// With [added] on top. A dimension holds one value at a time, so a new one
  /// takes the place of the old.
  StatsFilters adding(Iterable<StatsFilter> added) {
    final List<StatsFilter> next = <StatsFilter>[...items];
    for (final StatsFilter filter in added) {
      final int index = next.indexWhere((StatsFilter old) => old.dimension == filter.dimension);
      if (index < 0) {
        next.add(filter);
      } else {
        next[index] = filter;
      }
    }
    return StatsFilters._(List<StatsFilter>.unmodifiable(next));
  }

  StatsFilters without(String dimension) => StatsFilters._(
    List<StatsFilter>.unmodifiable(items.where((StatsFilter filter) => filter.dimension != dimension)),
  );

  /// The "filters" of a v2 query body.
  List<List<Object>> get v2 => <List<Object>>[
    for (final StatsFilter filter in items)
      <Object>[
        'is',
        filter.dimension,
        <String>[filter.value],
      ],
  ];

  /// The "filters" query parameter of a v1 request. A bar in a value would
  /// read as "or" there, so it is escaped.
  String get v1 => <String>[
    for (final StatsFilter filter in items) '${filter.dimension}==${filter.value.replaceAll('|', r'\|')}',
  ].join(';');

  @override
  bool operator ==(Object other) {
    if (other is! StatsFilters || other.items.length != items.length) return false;
    for (int i = 0; i < items.length; i++) {
      if (other.items[i] != items[i]) return false;
    }
    return true;
  }

  @override
  int get hashCode => Object.hashAll(items);
}

class TimeseriesPoint {
  TimeseriesPoint({required this.time, required this.visitors});

  final DateTime time;
  final int visitors;
}

class BreakdownRow {
  BreakdownRow({required this.name, required this.visitors, this.parts, this.metric, this.events, this.conversionRate});

  final String name;
  final int visitors;

  /// Version reports only: the browser or OS, then the version. [name] has
  /// the two joined, and a filter needs them apart.
  final List<String>? parts;

  /// The report's own number where it has one besides visitors: a scroll
  /// depth in percent, a time on page in seconds. Null when the server has
  /// none for this row.
  final num? metric;

  /// Goals only: how many times the goal was reached, where [visitors] is how
  /// many people reached it.
  final int? events;

  /// Goals only: the share of the range's visitors who reached the goal, in
  /// percent.
  final double? conversionRate;
}

/// One page of a breakdown.
class BreakdownResult {
  BreakdownResult({required this.rows, required this.hasMore, this.importsSkipped = false});

  final List<BreakdownRow> rows;

  /// Whether the server left imported data out of these rows, because it
  /// can't answer this report under these filters from it. The totals above
  /// can still include it.
  final bool importsSkipped;

  /// Whether the server filled the page, so the next one may hold more. Read
  /// off what the server sent rather than [rows], which can be a row short
  /// once a placeholder is dropped.
  final bool hasMore;
}

/// One report on the dashboard. Most are a single dimension counted in
/// visitors; a few add a second dimension or a second metric to one. Custom
/// properties are reports too, made up from a name the user typed in.
class BreakdownDimension {
  static const BreakdownDimension page = BreakdownDimension._('event:page');
  static const BreakdownDimension entryPage = BreakdownDimension._('visit:entry_page');
  static const BreakdownDimension exitPage = BreakdownDimension._('visit:exit_page');
  static const BreakdownDimension hostname = BreakdownDimension._('event:hostname', v2Only: true);
  static const BreakdownDimension scrollDepth = BreakdownDimension._(
    'event:page',
    metric: 'scroll_depth',
    v2Only: true,
  );
  static const BreakdownDimension timeOnPage = BreakdownDimension._('event:page', metric: 'time_on_page', v2Only: true);
  static const BreakdownDimension source = BreakdownDimension._('visit:source');
  // Shown in place of the sources once one of them is filtered on.
  static const BreakdownDimension referrer = BreakdownDimension._('visit:referrer');
  static const BreakdownDimension channel = BreakdownDimension._('visit:channel', v2Only: true);
  static const BreakdownDimension utmMedium = BreakdownDimension._('visit:utm_medium');
  static const BreakdownDimension utmSource = BreakdownDimension._('visit:utm_source');
  static const BreakdownDimension utmCampaign = BreakdownDimension._('visit:utm_campaign');
  static const BreakdownDimension utmContent = BreakdownDimension._('visit:utm_content');
  static const BreakdownDimension utmTerm = BreakdownDimension._('visit:utm_term');
  static const BreakdownDimension country = BreakdownDimension._('visit:country');
  // The plain region and city dimensions answer with codes and ids. Only v2
  // has these two, which answer with names.
  static const BreakdownDimension region = BreakdownDimension._('visit:region_name', v2Only: true);
  static const BreakdownDimension city = BreakdownDimension._('visit:city_name', v2Only: true);
  static const BreakdownDimension device = BreakdownDimension._('visit:device');
  static const BreakdownDimension browser = BreakdownDimension._('visit:browser');
  static const BreakdownDimension browserVersion = BreakdownDimension._(
    'visit:browser_version',
    parent: 'visit:browser',
    v2Only: true,
  );
  static const BreakdownDimension os = BreakdownDimension._('visit:os');
  static const BreakdownDimension osVersion = BreakdownDimension._(
    'visit:os_version',
    parent: 'visit:os',
    v2Only: true,
  );
  // Rows carry the number of conversions and the conversion rate as well.
  static const BreakdownDimension goal = BreakdownDimension._('event:goal');

  /// The values of one custom property.
  const BreakdownDimension.property(String name) : this._('$propertyPrefix$name');

  static const String propertyPrefix = 'event:props:';

  const BreakdownDimension._(this.v2Dimension, {this.parent, this.metric, this.v2Only = false});

  final String v2Dimension;

  /// Asked for alongside, and put in front of the name: a version number says
  /// nothing without the browser it belongs to.
  final String? parent;

  /// A second metric the rows show in place of their visitor count. They are
  /// still ordered by visitors.
  final String? metric;

  /// Left out for a server on the v1 API. The app only falls back to v1 on
  /// servers older than v2, and those either reject these reports or answer
  /// them with bare version numbers.
  final bool v2Only;

  /// UTM reports have one placeholder row for visits without a tag, which the
  /// API clients drop. Whoever needs a full top list asks for one row more.
  bool get isUtm => v2Dimension.startsWith('visit:utm_');

  /// The custom property this report lists, if it is one.
  String? get propertyName =>
      v2Dimension.startsWith(propertyPrefix) ? v2Dimension.substring(propertyPrefix.length) : null;

  /// What narrows the stats down to [row] of this report. A version takes two,
  /// since the same number turns up under several browsers.
  List<StatsFilter> filtersFor(BreakdownRow row) {
    final String? parent = this.parent;
    final List<String>? parts = row.parts;
    if (parent == null || parts == null || parts.length != 2) {
      return <StatsFilter>[StatsFilter(v2Dimension, row.name)];
    }
    return <StatsFilter>[StatsFilter(parent, parts[0]), StatsFilter(v2Dimension, parts[1])];
  }

  // Used in cache keys and Riverpod family args, and a property report is
  // made anew for every build.
  @override
  bool operator ==(Object other) =>
      other is BreakdownDimension &&
      other.v2Dimension == v2Dimension &&
      other.parent == parent &&
      other.metric == metric;

  @override
  int get hashCode => Object.hash(v2Dimension, parent, metric);

  @override
  String toString() => metric == null ? v2Dimension : '$v2Dimension:$metric';
}
