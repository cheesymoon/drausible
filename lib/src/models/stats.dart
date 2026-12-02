// Domain shapes for Plausible stats, decoupled from the v2 JSON wire format.

class AggregateStats {
  AggregateStats({
    required this.visitors,
    required this.pageviews,
    required this.bounceRate,
    required this.visitDurationSeconds,
    this.visits,
    this.viewsPerVisit,
  });

  final int visitors;
  final int pageviews;
  final double bounceRate;
  final int visitDurationSeconds;

  /// Null when the server never reported them. Servers too old for these two
  /// metrics reject a request that asks for them, so the dashboard leaves those
  /// cards out rather than showing a zero it made up.
  final int? visits;
  final double? viewsPerVisit;
}

class TimeseriesPoint {
  TimeseriesPoint({required this.time, required this.visitors});

  final DateTime time;
  final int visitors;
}

class BreakdownRow {
  BreakdownRow({required this.name, required this.visitors, this.metric, this.events, this.conversionRate});

  final String name;
  final int visitors;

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
  BreakdownResult({required this.rows, required this.hasMore});

  final List<BreakdownRow> rows;

  /// Whether the server filled the page, so the next one may hold more. Read
  /// off what the server sent rather than [rows], which can be a row short
  /// once a placeholder is dropped.
  final bool hasMore;
}

/// One report on the dashboard. Most are a single dimension counted in
/// visitors; a few add a second dimension or a second metric to one.
enum BreakdownDimension {
  page('event:page'),
  entryPage('visit:entry_page'),
  exitPage('visit:exit_page'),
  hostname('event:hostname', v2Only: true),
  scrollDepth('event:page', metric: 'scroll_depth', v2Only: true),
  timeOnPage('event:page', metric: 'time_on_page', v2Only: true),
  source('visit:source'),
  channel('visit:channel', v2Only: true),
  utmMedium('visit:utm_medium'),
  utmSource('visit:utm_source'),
  utmCampaign('visit:utm_campaign'),
  utmContent('visit:utm_content'),
  utmTerm('visit:utm_term'),
  country('visit:country'),
  // The plain region and city dimensions answer with codes and ids. Only v2
  // has these two, which answer with names.
  region('visit:region_name', v2Only: true),
  city('visit:city_name', v2Only: true),
  device('visit:device'),
  browser('visit:browser'),
  browserVersion('visit:browser_version', parent: 'visit:browser', v2Only: true),
  os('visit:os'),
  osVersion('visit:os_version', parent: 'visit:os', v2Only: true),
  // Rows carry the number of conversions and the conversion rate as well.
  goal('event:goal');

  const BreakdownDimension(this.v2Dimension, {this.parent, this.metric, this.v2Only = false});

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
}
