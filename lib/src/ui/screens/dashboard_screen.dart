import 'dart:async';

import 'package:fl_chart/fl_chart.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:intl/intl.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../api/api_exception.dart';
import '../../api/http_client_factory.dart';
import '../../models/date_range.dart';
import '../../models/server.dart';
import '../../models/site.dart';
import '../../models/stats.dart';
import '../../providers/config_providers.dart';
import '../../repositories/config_repository.dart';
import '../../providers/stats_providers.dart';
import '../../util/format.dart';
import '../widgets/breakdown_rows.dart';
import '../widgets/certificate_dialog.dart';
import '../widgets/edge_fade.dart';
import '../widgets/error_view.dart';
import '../widgets/filter_bar.dart';
import 'breakdown_screen.dart';
import 'server_edit_screen.dart';

typedef _OverviewArgs = ({String serverId, String siteId, DateRangeSel range, StatsFilters filters});
typedef _BreakdownArgs = ({
  String serverId,
  String siteId,
  DateRangeSel range,
  StatsFilters filters,
  BreakdownDimension dimension,
});

class DashboardScreen extends ConsumerStatefulWidget {
  const DashboardScreen({required this.serverId, required this.siteId, required this.title, super.key});

  final String serverId;
  final String siteId;
  final String title;

  @override
  ConsumerState<DashboardScreen> createState() => _DashboardScreenState();
}

class _DashboardScreenState extends ConsumerState<DashboardScreen> {
  static const String _lastRangeKey = 'last_range';

  DateRangeSel _range = const DateRangeSel.d30();

  /// Gone when the dashboard is closed. They belong to a look at the numbers,
  /// not to the site.
  StatsFilters _filters = StatsFilters.none;

  /// The numbers last on screen, which stay there while a change of filters
  /// loads. Without them the page would fall back to the skeleton and take
  /// the tabs with it, and a tap on a source would land back on Pages.
  OverviewData? _shown;

  /// Whether those numbers were counted under a goal filter. Kept with them,
  /// since the chips change before the numbers do.
  bool _shownGoalFiltered = false;

  _OverviewArgs get _args => (serverId: widget.serverId, siteId: widget.siteId, range: _range, filters: _filters);

  void _addFilters(List<StatsFilter> filters) {
    // The full list hands its pick over as it closes, which the dashboard may
    // not live to see.
    if (!mounted) return;
    if (_serverOrNull()?.apiVersion == ApiVersion.v1) {
      for (final StatsFilter filter in filters) {
        if (filter.fitsV1) continue;
        // Sent anyway, the numbers under the chip would be for something else.
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(SnackBar(content: Text('This server can\'t filter on "${filter.value}"')));
        return;
      }
      // A v1 server applies only the first property filter and quietly drops
      // the rest.
      bool isProperty(String dimension) => dimension.startsWith(BreakdownDimension.propertyPrefix);
      final bool secondProperty = filters.any(
        (StatsFilter added) =>
            isProperty(added.dimension) &&
            _filters.items.any((StatsFilter held) => isProperty(held.dimension) && held.dimension != added.dimension),
      );
      if (secondProperty) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(const SnackBar(content: Text('This server can filter on one property at a time')));
        return;
      }
    }
    setState(() => _filters = _filters.adding(filters));
  }

  void _removeFilter(String dimension) => setState(() => _filters = _filters.without(dimension));

  @override
  void initState() {
    super.initState();
    // Prefs are already loaded by the time any dashboard opens.
    final SharedPreferences? prefs = ref.read(sharedPreferencesProvider).valueOrNull;
    final DateRangeSel? saved = DateRangeSel.fromShorthand(prefs?.getString(_lastRangeKey));
    // A saved last 24 hours on a v1 server turns into today in build.
    if (saved != null) _range = saved;
  }

  void _selectRange(DateRangeSel range) {
    // The chip may have been built in an hour that has gone by since.
    if (range.isLast24h) range = DateRangeSel.last24h(DateTime.now());
    setState(() {
      // The period already picked changes nothing, and numbers held over a
      // change of filters stay.
      if (range != _range) _shown = null;
      _range = range;
    });
    // Presets persist; a fixed custom date pair would be stale next visit.
    // Await the prefs future - right after startup valueOrNull can still be
    // null and the write would silently vanish.
    final String? shorthand = range.savedAs;
    if (shorthand != null) {
      unawaited(
        ref
            .read(sharedPreferencesProvider.future)
            .then((SharedPreferences prefs) => prefs.setString(_lastRangeKey, shorthand)),
      );
    }
  }

  bool _isV1() => _serverOrNull()?.apiVersion == ApiVersion.v1;

  Server? _serverOrNull() {
    for (final Server server in ref.read(configProvider).servers) {
      if (server.id == widget.serverId) return server;
    }
    return null;
  }

  /// Looked up again on the tap rather than reusing the record the error view
  /// was built with, so the edit form starts from what is stored now.
  void _editServer() {
    final Server? server = _serverOrNull();
    if (server == null) return;
    unawaited(
      Navigator.of(
        context,
      ).push(MaterialPageRoute<void>(builder: (BuildContext context) => ServerEditScreen(server: server))),
    );
  }

  Future<void> _reviewCertificate(UntrustedCertificateException certificate) async {
    final bool trusted = await showCertificateDialog(context, certificate);
    if (!trusted || !mounted) return;
    final Server? server = _serverOrNull();
    // The error on screen may be from before the address was edited, and the
    // certificate belongs to the address it came from.
    if (server == null ||
        server.baseUrl.scheme != 'https' ||
        server.baseUrl.host != certificate.host ||
        effectivePort(server.baseUrl) != certificate.port) {
      return;
    }
    // The new client this builds is what the refetch goes out on.
    await ref.read(configProvider.notifier).updateServer(server.copyWith(trustedCert: certificate.fingerprint));
    if (!mounted) return;
    ref.invalidate(breakdownProvider);
    ref.invalidate(overviewProvider(_args));
  }

  @override
  Widget build(BuildContext context) {
    // A server first asked with the last 24 hours on can turn out to be v1,
    // which answers with today instead. Today is what it shows from then on,
    // under its own name.
    if (_range.isLast24h && _isV1()) _range = const DateRangeSel.day();
    AsyncValue<OverviewData> overview = ref.watch(overviewProvider(_args));
    final OverviewData? shown = _shown;
    // Numbers held over from the filters before, until the new ones are in.
    final bool heldOver = !overview.hasValue;
    if (overview.hasValue) {
      _shown = overview.requireValue;
      _shownGoalFiltered = _filters.has('event:goal');
    } else if (!overview.hasError && shown != null) {
      overview = AsyncData<OverviewData>(shown);
    }

    return Scaffold(
      appBar: AppBar(
        title: Text(widget.title),
        actions: <Widget>[_RealtimeBadge(serverId: widget.serverId, siteId: widget.siteId)],
      ),
      body: Column(
        children: <Widget>[
          // Above the scrolling part, so a tap far down the page shows what it
          // did, and the way back stays in reach.
          if (!_filters.isEmpty) FilterBar(filters: _filters, onRemoved: _removeFilter),
          Expanded(child: _scrollingBody(overview, heldOver)),
        ],
      ),
    );
  }

  Widget _scrollingBody(AsyncValue<OverviewData> overview, bool heldOver) {
    return RefreshIndicator(
      onRefresh: () {
        // Evict first, otherwise the refetch would be served by the 60s cache.
        // The cache is keyed by domain, not by our site record id.
        final String domain = ref.read(configProvider).sites.firstWhere((Site s) => s.id == widget.siteId).domain;
        ref.read(statsRepositoryProvider).evictSite(widget.serverId, domain);
        // The last 24 hours move on to the hour it is now. Numbers already on
        // screen stay until the new ones are in.
        if (_range.isLast24h) {
          final DateRangeSel moved = DateRangeSel.last24h(DateTime.now());
          if (moved != _range) setState(() => _range = moved);
        }
        // Whole family: the visible breakdown tab must refetch too.
        ref.invalidate(breakdownProvider);
        // Only a failed one. An answer stands for as long as the app runs.
        final placesSupported = placesSupportedProvider((serverId: widget.serverId, siteId: widget.siteId));
        // Nor one that is already being asked again.
        if (ref.exists(placesSupported)) {
          final AsyncValue<bool> supported = ref.read(placesSupported);
          if (supported.hasError && !supported.isLoading) ref.invalidate(placesSupported);
        }
        return ref.refresh(overviewProvider(_args).future);
      },
      child: SingleChildScrollView(
        physics: const AlwaysScrollableScrollPhysics(),
        // Extra bottom room so gesture bars don't sit on the last row.
        padding: EdgeInsets.fromLTRB(16, 16, 16, 24 + MediaQuery.paddingOf(context).bottom),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            _RangeSelector(
              selected: _range,
              onSelected: _selectRange,
              offerLast24h: !ref.watch(
                configProvider.select(
                  (ConfigState config) => config.servers.any(
                    (Server server) => server.id == widget.serverId && server.apiVersion == ApiVersion.v1,
                  ),
                ),
              ),
            ),
            const SizedBox(height: 16),
            overview.when(
              // A refetch keeps the numbers on screen instead of dropping
              // back to the skeleton: writing a freshly probed api version
              // rebuilds this provider, and the dashboard shouldn't blink
              // for it. A genuine first load has no value to keep, so it
              // still gets the skeleton.
              skipLoadingOnReload: true,
              data: (OverviewData data) => _DashboardBody(
                serverId: widget.serverId,
                siteId: widget.siteId,
                siteTitle: widget.title,
                data: data,
                range: _range,
                filters: _filters,
                onFilter: _addFilters,
                heldOver: heldOver,
                goalFiltered: _shownGoalFiltered,
              ),
              loading: () => const _DashboardSkeleton(),
              error: (Object error, StackTrace stackTrace) => ErrorView(
                error: error,
                onRetry: () => ref.invalidate(overviewProvider(_args)),
                // Deleting a server from under an open dashboard leaves the
                // edit shortcut with nothing to open.
                onEditServer: _serverOrNull() == null ? null : _editServer,
                onReviewCertificate: _serverOrNull() == null
                    ? null
                    : (UntrustedCertificateException certificate) => unawaited(_reviewCertificate(certificate)),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _RangeSelector extends StatelessWidget {
  const _RangeSelector({required this.selected, required this.onSelected, required this.offerLast24h});

  final DateRangeSel selected;
  final ValueChanged<DateRangeSel> onSelected;

  /// False for a v1 server, which only takes whole days.
  final bool offerLast24h;

  @override
  Widget build(BuildContext context) {
    final bool isCustom = selected.isCustom;
    final List<DateRangeSel> presets = <DateRangeSel>[
      const DateRangeSel.day(),
      // Taken afresh on every build, so a tap asks for the hours up to now.
      if (offerLast24h) DateRangeSel.last24h(DateTime.now()),
      const DateRangeSel.d7(),
      const DateRangeSel.d30(),
      const DateRangeSel.month(),
      const DateRangeSel.mo6(),
      const DateRangeSel.mo12(),
    ];
    return SingleChildScrollView(
      scrollDirection: Axis.horizontal,
      child: Row(
        children: <Widget>[
          for (final DateRangeSel preset in presets) ...<Widget>[
            ChoiceChip(
              label: Text(preset.label()),
              selected: preset.isSameChoiceAs(selected),
              onSelected: (_) => onSelected(preset),
            ),
            const SizedBox(width: 8),
          ],
          ChoiceChip(
            label: Text(isCustom ? selected.label() : 'Custom…'),
            selected: isCustom,
            onSelected: (_) => unawaited(_pickCustomRange(context)),
          ),
        ],
      ),
    );
  }

  Future<void> _pickCustomRange(BuildContext context) async {
    final DateTime now = DateTime.now();
    final DateTimeRange? picked = await showDateRangePicker(
      context: context,
      firstDate: now.subtract(const Duration(days: 730)),
      lastDate: now,
      initialDateRange: DateTimeRange(start: now.subtract(const Duration(days: 30)), end: now),
    );
    if (picked != null) {
      onSelected(DateRangeSel.custom(picked.start, picked.end));
    }
  }
}

class _DashboardBody extends StatelessWidget {
  const _DashboardBody({
    required this.serverId,
    required this.siteId,
    required this.siteTitle,
    required this.data,
    required this.range,
    required this.filters,
    required this.onFilter,
    required this.heldOver,
    required this.goalFiltered,
  });

  /// The numbers answer the filters before these, so what they say about
  /// imports or an empty range isn't about what the chips show.
  final bool heldOver;

  /// Whether the numbers were counted under a goal filter, which while they
  /// are held over is not what the chips say.
  final bool goalFiltered;

  final String serverId;
  final String siteId;
  final String siteTitle;
  final OverviewData data;
  final DateRangeSel range;
  final StatsFilters filters;
  final ValueChanged<List<StatsFilter>> onFilter;

  @override
  Widget build(BuildContext context) {
    final bool nothingAtAll =
        data.aggregate.visitors == 0 && data.timeseries.every((TimeseriesPoint point) => point.visitors == 0);

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: <Widget>[
        if (data.aggregate.importsSkipped && !heldOver) ...<Widget>[
          const HintLine('Imported data is left out, because it can\'t be filtered this way.'),
          const SizedBox(height: 12),
        ],
        // Faded while they still answer the filters from before.
        AnimatedOpacity(
          opacity: heldOver ? 0.5 : 1,
          duration: const Duration(milliseconds: 150),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: <Widget>[
              _MetricGrid(stats: data.aggregate, goalFiltered: goalFiltered),
              const SizedBox(height: 16),
              _TimeseriesChart(points: data.timeseries, range: range),
            ],
          ),
        ),
        // With a filter on, nothing found says nothing about the domain.
        if (nothingAtAll && filters.isEmpty && !heldOver) ...<Widget>[
          const SizedBox(height: 12),
          const _EmptyRangeHint(),
        ],
        const SizedBox(height: 24),
        _BreakdownTabs(
          serverId: serverId,
          siteId: siteId,
          siteTitle: siteTitle,
          range: range,
          filters: filters,
          onFilter: onFilter,
        ),
      ],
    );
  }
}

/// A fetch that worked and came back empty. A quiet day and a domain that
/// doesn't match the one in Plausible look the same from here, so this stays
/// conditional instead of stating that the site has no traffic.
class _EmptyRangeHint extends StatelessWidget {
  const _EmptyRangeHint();

  @override
  Widget build(BuildContext context) {
    return const HintLine(
      'If you were expecting traffic, the domain saved here has to match the one in Plausible '
      'exactly. It\'s the part after the host in the dashboard URL, like /example.com.',
    );
  }
}

/// A quiet aside under an info icon.
class _MetricGrid extends StatelessWidget {
  const _MetricGrid({required this.stats, required this.goalFiltered});

  final AggregateStats stats;

  /// Reaching a goal isn't a page view, so with a goal filter on the server
  /// has nothing to count for pageviews or bounces and sends zeros. Those two
  /// cards are dimmed rather than left looking like real numbers.
  final bool goalFiltered;

  @override
  Widget build(BuildContext context) {
    final NumberFormat compact = NumberFormat.compact();
    // Absent on servers too old to report them, and then the card is left out.
    final int? visits = stats.visits;
    final double? viewsPerVisit = stats.viewsPerVisit;
    final int? visitDuration = stats.visitDurationSeconds;
    final double? bounceRate = stats.bounceRate;
    // 2 columns on portrait phones, 3 columns when there's width for it
    // (landscape, tablets, split screen).
    return LayoutBuilder(
      builder: (BuildContext context, BoxConstraints constraints) {
        final bool wide = constraints.maxWidth >= 640;
        return GridView.count(
          crossAxisCount: wide ? 3 : 2,
          shrinkWrap: true,
          physics: const NeverScrollableScrollPhysics(),
          mainAxisSpacing: 12,
          crossAxisSpacing: 12,
          childAspectRatio: wide ? 2.2 : 1.6,
          children: <Widget>[
            _MetricCard(label: 'Visitors', value: compact.format(stats.visitors), tone: _CardTone.primary),
            if (visits != null) _MetricCard(label: 'Visits', value: compact.format(visits), tone: _CardTone.secondary),
            _MetricCard(
              label: 'Pageviews',
              value: compact.format(stats.pageviews),
              tone: _CardTone.tertiary,
              faded: goalFiltered,
            ),
            if (viewsPerVisit != null)
              _MetricCard(label: 'Views / visit', value: _formatDecimal(viewsPerVisit), tone: _CardTone.neutral),
            if (bounceRate != null)
              _MetricCard(
                label: 'Bounce rate',
                value: '${bounceRate.round()}%',
                tone: _CardTone.primary,
                faded: goalFiltered,
              ),
            if (visitDuration != null)
              _MetricCard(label: 'Visit duration', value: formatDuration(visitDuration), tone: _CardTone.secondary),
          ],
        );
      },
    );
  }
}

String _formatDecimal(double value) => NumberFormat('0.#').format(value);

/// Which slice of the color scheme a metric card is painted with.
enum _CardTone { primary, secondary, tertiary, neutral }

class _MetricCard extends StatelessWidget {
  const _MetricCard({required this.label, required this.value, required this.tone, this.faded = false});

  final String label;
  final String value;
  final _CardTone tone;

  /// Dimmed, for a number that means nothing under the filters in force.
  final bool faded;

  @override
  Widget build(BuildContext context) {
    final TextTheme textTheme = Theme.of(context).textTheme;
    final ColorScheme colorScheme = Theme.of(context).colorScheme;
    final (Color background, Color foreground) = switch (tone) {
      _CardTone.primary => (colorScheme.primaryContainer, colorScheme.onPrimaryContainer),
      _CardTone.secondary => (colorScheme.secondaryContainer, colorScheme.onSecondaryContainer),
      _CardTone.tertiary => (colorScheme.tertiaryContainer, colorScheme.onTertiaryContainer),
      _CardTone.neutral => (colorScheme.surfaceContainerHighest, colorScheme.onSurface),
    };
    final Widget card = Opacity(
      opacity: faded ? 0.35 : 1,
      child: Card(
        color: background,
        elevation: 0,
        child: Padding(
          padding: const EdgeInsets.all(16),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisAlignment: MainAxisAlignment.center,
            children: <Widget>[
              Text(
                value,
                style: textTheme.headlineSmall?.copyWith(fontWeight: FontWeight.bold, color: foreground),
              ),
              const SizedBox(height: 4),
              Text(label, style: textTheme.bodySmall?.copyWith(color: foreground.withValues(alpha: 0.75))),
            ],
          ),
        ),
      ),
    );
    if (!faded) return card;
    // The dimming speaks to the eye only, and a screen reader would read the
    // zero out as a number like any other.
    return Semantics(label: '$label, not counted with these filters', excludeSemantics: true, child: card);
  }
}

class _TimeseriesChart extends StatelessWidget {
  const _TimeseriesChart({required this.points, required this.range});

  final List<TimeseriesPoint> points;
  final DateRangeSel range;

  @override
  Widget build(BuildContext context) {
    if (points.isEmpty) {
      return SizedBox(
        height: 200,
        child: Center(child: Text('No data for this range', style: Theme.of(context).textTheme.bodyMedium)),
      );
    }

    final ColorScheme colorScheme = Theme.of(context).colorScheme;
    final TextStyle? axisStyle = Theme.of(context).textTheme.bodySmall;
    final NumberFormat compact = NumberFormat.compact();
    final _BottomAxis bottomAxis = _bottomAxis(points, range);

    final List<FlSpot> spots = <FlSpot>[
      for (int i = 0; i < points.length; i++) FlSpot(i.toDouble(), points[i].visitors.toDouble()),
    ];
    final double dataMaxY = points
        .map((TimeseriesPoint point) => point.visitors)
        .reduce((int a, int b) => a > b ? a : b)
        .toDouble();
    final double chartMaxY = dataMaxY <= 0 ? 1 : dataMaxY * 1.1;
    final double yInterval = _tickInterval(chartMaxY.round(), 4);

    return SizedBox(
      height: 200,
      child: LineChart(
        LineChartData(
          minY: 0,
          maxY: chartMaxY,
          gridData: FlGridData(
            drawVerticalLine: false,
            horizontalInterval: yInterval,
            getDrawingHorizontalLine: (double value) => FlLine(color: colorScheme.outlineVariant, strokeWidth: 1),
          ),
          borderData: FlBorderData(show: false),
          titlesData: FlTitlesData(
            topTitles: const AxisTitles(),
            rightTitles: const AxisTitles(),
            leftTitles: AxisTitles(
              sideTitles: SideTitles(
                showTitles: true,
                reservedSize: 40,
                interval: yInterval,
                getTitlesWidget: (double value, TitleMeta meta) => SideTitleWidget(
                  axisSide: meta.axisSide,
                  child: Text(compact.format(value), style: axisStyle),
                ),
              ),
            ),
            bottomTitles: AxisTitles(
              sideTitles: SideTitles(
                showTitles: true,
                reservedSize: 24,
                interval: bottomAxis.interval,
                getTitlesWidget: (double value, TitleMeta meta) {
                  final int index = value.round();
                  if (index < 0 || index >= points.length) {
                    return const SizedBox.shrink();
                  }
                  return SideTitleWidget(
                    axisSide: meta.axisSide,
                    child: Text(bottomAxis.label(points[index].time), style: axisStyle),
                  );
                },
              ),
            ),
          ),
          lineTouchData: LineTouchData(
            touchTooltipData: LineTouchTooltipData(
              // Anchored to the top of the plot so it doesn't ride the line
              // up and down while scrubbing.
              showOnTopOfTheChartBoxArea: true,
              fitInsideHorizontally: true,
              getTooltipItems: (List<LineBarSpot> spots) => <LineTooltipItem>[
                for (final LineBarSpot spot in spots)
                  LineTooltipItem(
                    '${chartPointLabel(points[spot.x.toInt()].time, range)} · ${spot.y.toInt()} visitors',
                    const TextStyle(color: Colors.white),
                  ),
              ],
            ),
          ),
          lineBarsData: <LineChartBarData>[
            LineChartBarData(
              spots: spots,
              isCurved: false,
              color: colorScheme.primary,
              barWidth: 2,
              dotData: const FlDotData(show: false),
              belowBarData: BarAreaData(
                show: true,
                gradient: LinearGradient(
                  begin: Alignment.topCenter,
                  end: Alignment.bottomCenter,
                  colors: <Color>[
                    colorScheme.primary.withValues(alpha: 0.35),
                    colorScheme.primary.withValues(alpha: 0.02),
                  ],
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// When a point on the chart is, as its tooltip says it. Hourly points get
/// the hour too: the axis shows only hours, and the last 24 hours usually
/// cross midnight.
@visibleForTesting
String chartPointLabel(DateTime time, DateRangeSel range) =>
    DateFormat(range.timeDimension == 'time:hour' ? 'd MMM, HH:00' : 'd MMM').format(time);

typedef _BottomAxis = ({String Function(DateTime) label, double interval});

/// Hourly labels for a single-day range, otherwise daily ("d MMM") or, once
/// points are roughly a month apart (6mo/12mo), monthly ("MMM").
_BottomAxis _bottomAxis(List<TimeseriesPoint> points, DateRangeSel range) {
  if (range.timeDimension == 'time:hour') {
    final DateFormat hourFormat = DateFormat('HH:00');
    return (label: (DateTime time) => hourFormat.format(time), interval: _tickInterval(points.length, 4));
  }
  final bool isMonthly = points.length >= 2 && points[1].time.difference(points[0].time).inDays >= 20;
  final DateFormat dayFormat = DateFormat(isMonthly ? 'MMM' : 'd MMM');
  return (label: (DateTime time) => dayFormat.format(time), interval: _tickInterval(points.length, isMonthly ? 6 : 5));
}

double _tickInterval(int pointCount, int desiredLabels) {
  if (pointCount <= 1) return 1;
  final double raw = (pointCount / desiredLabels).ceilToDouble();
  return raw < 1 ? 1 : raw;
}

class _DashboardSkeleton extends StatelessWidget {
  const _DashboardSkeleton();

  @override
  Widget build(BuildContext context) {
    final Color color = Theme.of(context).colorScheme.surfaceContainerHighest;
    final BorderRadius radius = BorderRadius.circular(16);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: <Widget>[
        GridView.count(
          crossAxisCount: 2,
          shrinkWrap: true,
          physics: const NeverScrollableScrollPhysics(),
          mainAxisSpacing: 12,
          crossAxisSpacing: 12,
          childAspectRatio: 1.6,
          children: <Widget>[
            for (int i = 0; i < 4; i++)
              Container(
                decoration: BoxDecoration(color: color, borderRadius: radius),
              ),
          ],
        ),
        const SizedBox(height: 16),
        Container(
          height: 200,
          decoration: BoxDecoration(color: color, borderRadius: radius),
        ),
      ],
    );
  }
}

/// Current-visitor pill in the AppBar. Stops watching the provider (and so
/// its 30s polling) while the app isn't in the foreground.
class _RealtimeBadge extends ConsumerStatefulWidget {
  const _RealtimeBadge({required this.serverId, required this.siteId});

  final String serverId;
  final String siteId;

  @override
  ConsumerState<_RealtimeBadge> createState() => _RealtimeBadgeState();
}

class _RealtimeBadgeState extends ConsumerState<_RealtimeBadge> with WidgetsBindingObserver {
  bool _watching = true;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    final bool watching = state == AppLifecycleState.resumed;
    if (watching != _watching) setState(() => _watching = watching);
  }

  @override
  Widget build(BuildContext context) {
    final AsyncValue<int>? live = _watching
        ? ref.watch(realtimeProvider((serverId: widget.serverId, siteId: widget.siteId)))
        : null;
    // An errored stream keeps its last value. The only failure that reaches
    // the badge is a rate limit, and polling has stopped by then, so that
    // value is a count nobody is updating any more.
    final int? visitors = live == null || live.hasError ? null : live.valueOrNull;

    return Tooltip(
      message: 'Visitors right now',
      child: Padding(
        padding: const EdgeInsets.only(right: 12),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: <Widget>[
            _PulsingDot(active: visitors != null),
            if (visitors != null) ...<Widget>[const SizedBox(width: 6), Text('$visitors')],
          ],
        ),
      ),
    );
  }
}

class _PulsingDot extends StatefulWidget {
  const _PulsingDot({required this.active});

  final bool active;

  @override
  State<_PulsingDot> createState() => _PulsingDotState();
}

class _PulsingDotState extends State<_PulsingDot> with SingleTickerProviderStateMixin {
  late final AnimationController _controller = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 1200),
    value: 1,
  );

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _syncAnimation();
  }

  @override
  void didUpdateWidget(_PulsingDot oldWidget) {
    super.didUpdateWidget(oldWidget);
    _syncAnimation();
  }

  void _syncAnimation() {
    final bool shouldPulse = widget.active && !MediaQuery.of(context).disableAnimations;
    if (shouldPulse && !_controller.isAnimating) {
      _controller.repeat(reverse: true);
    } else if (!shouldPulse && _controller.isAnimating) {
      _controller.stop();
      _controller.value = 1;
    }
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final ColorScheme colorScheme = Theme.of(context).colorScheme;
    final Color color = widget.active ? colorScheme.primary : colorScheme.onSurfaceVariant.withValues(alpha: 0.3);
    return FadeTransition(
      opacity: Tween<double>(begin: 0.35, end: 1).animate(_controller),
      child: Container(
        width: 8,
        height: 8,
        decoration: BoxDecoration(color: color, shape: BoxShape.circle),
      ),
    );
  }
}

/// Wraps the selected tab's content, so a test can measure its height.
@visibleForTesting
const Key breakdownTabContentKey = Key('breakdown-tab-content');

/// TabBar for Pages/Sources/Countries/Devices/Goals/Properties. There is no TabBarView: the screen is
/// one SingleChildScrollView, so only the selected tab's list is built below
/// the bar, which is also what makes the other tabs' providers lazy. Swiping
/// moves between them anyway, and the content sits on a minimum height so
/// switching doesn't jolt the page.
class _BreakdownTabs extends StatelessWidget {
  const _BreakdownTabs({
    required this.serverId,
    required this.siteId,
    required this.siteTitle,
    required this.range,
    required this.filters,
    required this.onFilter,
  });

  final String serverId;
  final String siteId;
  final String siteTitle;
  final DateRangeSel range;
  final StatsFilters filters;
  final ValueChanged<List<StatsFilter>> onFilter;

  static const List<String> _labels = <String>['Pages', 'Sources', 'Countries', 'Devices', 'Goals', 'Properties'];

  /// Roughly five rows. The tabs hold very different row counts, so without a
  /// floor the page lurches every time you switch to a shorter one.
  static const double _minTabHeight = 190;

  /// Below this a horizontal drag is a stray thumb movement, not a flick.
  static const double _swipeVelocity = 200;

  @override
  Widget build(BuildContext context) {
    return DefaultTabController(
      length: _labels.length,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          // Six tabs don't fit a phone, and the ones off screen would
          // otherwise give no sign of being there.
          EdgeFade(
            child: TabBar(
              isScrollable: true,
              tabAlignment: TabAlignment.start,
              tabs: <Widget>[for (final String label in _labels) Tab(text: label)],
            ),
          ),
          const SizedBox(height: 12),
          Builder(
            builder: (BuildContext context) {
              final TabController controller = DefaultTabController.of(context);
              return GestureDetector(
                // A flick, not a TabBarView: the screen is a single scroll
                // view, so a TabBarView would need a fixed height and would
                // give the tabs their own nested scrolling, and it would
                // build all four, losing the laziness above. The page's
                // vertical drags are untouched; the two axes don't compete.
                behavior: HitTestBehavior.opaque,
                onHorizontalDragEnd: (DragEndDetails details) => _swipe(controller, details),
                // Tabs still differ in height once past the floor, so the
                // remaining change is glided rather than snapped. Anchored at
                // the top, so the rows stay put and only the bottom edge moves.
                child: AnimatedSize(
                  duration: const Duration(milliseconds: 220),
                  curve: Curves.easeInOut,
                  alignment: Alignment.topCenter,
                  child: ConstrainedBox(
                    key: breakdownTabContentKey,
                    constraints: const BoxConstraints(minHeight: _minTabHeight),
                    child: _SelectedBreakdownTab(
                      serverId: serverId,
                      siteId: siteId,
                      siteTitle: siteTitle,
                      range: range,
                      filters: filters,
                      onFilter: onFilter,
                    ),
                  ),
                ),
              );
            },
          ),
        ],
      ),
    );
  }

  static void _swipe(TabController controller, DragEndDetails details) {
    final double velocity = details.primaryVelocity ?? 0;
    if (velocity.abs() < _swipeVelocity) return;
    // Dragging left (negative) reveals the tab to the right, as the tab bar
    // itself moves.
    final int next = velocity < 0 ? controller.index + 1 : controller.index - 1;
    if (next >= 0 && next < _labels.length) controller.animateTo(next);
  }
}

/// One choice on a tab's switch: [short] fits a segment, [title] is what the
/// menu and the full list call it.
typedef _Option = ({BreakdownDimension dimension, String short, String title});

/// The reports of each tab, in the order of the tab bar. The first of each is
/// the one the tab opens on. Properties, the last tab, is made up from the
/// site's own names and isn't here.
const List<List<_Option>> _tabOptions = <List<_Option>>[
  <_Option>[
    (dimension: BreakdownDimension.page, short: 'Top', title: 'Top pages'),
    (dimension: BreakdownDimension.entryPage, short: 'Entry', title: 'Entry pages'),
    (dimension: BreakdownDimension.exitPage, short: 'Exit', title: 'Exit pages'),
    (dimension: BreakdownDimension.hostname, short: 'Hosts', title: 'Hostnames'),
    (dimension: BreakdownDimension.scrollDepth, short: 'Scroll', title: 'Scroll depth'),
    (dimension: BreakdownDimension.timeOnPage, short: 'Time', title: 'Time on page'),
  ],
  <_Option>[
    (dimension: BreakdownDimension.source, short: 'All', title: 'All sources'),
    (dimension: BreakdownDimension.channel, short: 'Channels', title: 'Channels'),
    (dimension: BreakdownDimension.utmMedium, short: 'Medium', title: 'UTM mediums'),
    (dimension: BreakdownDimension.utmSource, short: 'Source', title: 'UTM sources'),
    (dimension: BreakdownDimension.utmCampaign, short: 'Campaign', title: 'UTM campaigns'),
    (dimension: BreakdownDimension.utmContent, short: 'Content', title: 'UTM contents'),
    (dimension: BreakdownDimension.utmTerm, short: 'Term', title: 'UTM terms'),
  ],
  <_Option>[
    (dimension: BreakdownDimension.country, short: 'Countries', title: 'Countries'),
    (dimension: BreakdownDimension.region, short: 'Regions', title: 'Regions'),
    (dimension: BreakdownDimension.city, short: 'Cities', title: 'Cities'),
  ],
  <_Option>[
    (dimension: BreakdownDimension.device, short: 'Device', title: 'Device types'),
    (dimension: BreakdownDimension.browser, short: 'Browser', title: 'Browsers'),
    (dimension: BreakdownDimension.browserVersion, short: 'Version', title: 'Browser versions'),
    (dimension: BreakdownDimension.os, short: 'OS', title: 'Operating systems'),
    (dimension: BreakdownDimension.osVersion, short: 'OS version', title: 'OS versions'),
  ],
  <_Option>[(dimension: BreakdownDimension.goal, short: 'Goals', title: 'Goals')],
];

const _Option _referrers = (dimension: BreakdownDimension.referrer, short: 'Referrers', title: 'Top referrers');

/// Goals the Plausible script sends with a property of its own, and the list
/// the Goals tab turns into while one of them is filtered on.
const Map<String, _Option> _goalDrillDowns = <String, _Option>{
  'Outbound Link: Click': (dimension: BreakdownDimension.property('url'), short: 'Links', title: 'Outbound links'),
  'File Download': (dimension: BreakdownDimension.property('url'), short: 'Files', title: 'File downloads'),
  '404': (dimension: BreakdownDimension.property('path'), short: 'Pages', title: 'Pages not found'),
};

class _SelectedBreakdownTab extends StatefulWidget {
  const _SelectedBreakdownTab({
    required this.serverId,
    required this.siteId,
    required this.siteTitle,
    required this.range,
    required this.filters,
    required this.onFilter,
  });

  final String serverId;
  final String siteId;
  final String siteTitle;
  final DateRangeSel range;
  final StatsFilters filters;
  final ValueChanged<List<StatsFilter>> onFilter;

  @override
  State<_SelectedBreakdownTab> createState() => _SelectedBreakdownTabState();
}

class _SelectedBreakdownTabState extends State<_SelectedBreakdownTab> {
  int _index = 0;
  TabController? _controller;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final TabController controller = DefaultTabController.of(context);
    if (_controller != controller) {
      _controller?.removeListener(_onTabControllerChanged);
      _controller = controller..addListener(_onTabControllerChanged);
    }
  }

  void _onTabControllerChanged() {
    if (_controller!.index != _index) {
      setState(() => _index = _controller!.index);
    }
  }

  @override
  void dispose() {
    _controller?.removeListener(_onTabControllerChanged);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (_index == _tabOptions.length) {
      return _PropertiesTab(
        serverId: widget.serverId,
        siteId: widget.siteId,
        siteTitle: widget.siteTitle,
        range: widget.range,
        filters: widget.filters,
        onFilter: widget.onFilter,
      );
    }
    return _SwitchedBreakdownTab(
      // Keyed per tab: they are all the same widget type, and without a key
      // the report picked on one tab would carry over to the next.
      key: ValueKey<int>(_index),
      serverId: widget.serverId,
      siteId: widget.siteId,
      siteTitle: widget.siteTitle,
      range: widget.range,
      filters: widget.filters,
      onFilter: widget.onFilter,
      options: _tabOptions[_index],
    );
  }
}

/// A tab whose report comes in a few closely related kinds, picked above the
/// rows. The first option is the default.
class _SwitchedBreakdownTab extends ConsumerStatefulWidget {
  const _SwitchedBreakdownTab({
    required this.serverId,
    required this.siteId,
    required this.siteTitle,
    required this.range,
    required this.filters,
    required this.onFilter,
    required this.options,
    this.action,
    super.key,
  });

  final String serverId;
  final String siteId;
  final String siteTitle;
  final DateRangeSel range;
  final StatsFilters filters;
  final ValueChanged<List<StatsFilter>> onFilter;
  final List<_Option> options;

  /// A button at the end of the switch, for a tab whose reports can be
  /// changed.
  final Widget? action;

  @override
  ConsumerState<_SwitchedBreakdownTab> createState() => _SwitchedBreakdownTabState();
}

class _SwitchedBreakdownTabState extends ConsumerState<_SwitchedBreakdownTab> {
  /// More options than this don't fit a row of segments on a phone, and the
  /// switch becomes a menu.
  static const int _maxSegments = 4;

  late BreakdownDimension _dimension = widget.options.first.dimension;

  /// The options this server can answer. Until its API version is known
  /// nothing is held back for it; that comes with the overview, so by the time
  /// a tab is on screen it is.
  List<_Option> _available() {
    final bool isV1 = ref.watch(
      configProvider.select(
        (ConfigState config) =>
            config.servers.any((Server server) => server.id == widget.serverId && server.apiVersion == ApiVersion.v1),
      ),
    );
    final bool hasPlaces = widget.options.any((_Option option) => option.dimension == BreakdownDimension.region);
    // Asked only on the tab that has them, and never of a v1 server, which
    // has no names for either. Hidden until the answer is in, so the switch
    // only ever grows.
    final bool placesSupported =
        hasPlaces &&
        !isV1 &&
        (ref.watch(placesSupportedProvider((serverId: widget.serverId, siteId: widget.siteId))).valueOrNull ?? false);
    // One source is all its own list could show, so that list gives way to
    // the sites the source sent people from. A goal that comes with a
    // property of its own gives way to that property the same way.
    final bool oneSource = widget.filters.has(BreakdownDimension.source.v2Dimension);
    final _Option? drillDown = _goalDrillDowns[widget.filters.valueOf(BreakdownDimension.goal.v2Dimension)];
    _Option shown(_Option option) {
      if (oneSource && option.dimension == BreakdownDimension.source) return _referrers;
      if (drillDown != null && option.dimension == BreakdownDimension.goal) return drillDown;
      return option;
    }

    return <_Option>[
      for (final _Option option in widget.options)
        if (!(isV1 && option.dimension.v2Only) &&
            (placesSupported ||
                (option.dimension != BreakdownDimension.region && option.dimension != BreakdownDimension.city)))
          shown(option),
    ];
  }

  @override
  Widget build(BuildContext context) {
    final List<_Option> options = _available();
    // The first one stands in for a pick that has since been taken away.
    final _Option selected = options.firstWhere(
      (_Option option) => option.dimension == _dimension,
      orElse: () => options.first,
    );
    void select(BreakdownDimension dimension) => setState(() => _dimension = dimension);

    final Widget? switcher = options.length > _maxSegments
        ? _ReportMenu(options: options, selected: selected, onSelected: select)
        : options.length > 1
        // Four segments at a large font don't fit a narrow phone. Scrolling
        // only kicks in when the button really is wider than the screen, so
        // the tab flick above keeps working over the row otherwise.
        ? SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            child: SegmentedButton<BreakdownDimension>(
              segments: <ButtonSegment<BreakdownDimension>>[
                for (final _Option option in options)
                  ButtonSegment<BreakdownDimension>(value: option.dimension, label: Text(option.short)),
              ],
              selected: <BreakdownDimension>{selected.dimension},
              onSelectionChanged: (Set<BreakdownDimension> picked) => select(picked.first),
            ),
          )
        : null;
    final Widget? action = widget.action;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: <Widget>[
        if (action != null)
          Row(
            children: <Widget>[
              Expanded(
                child: Align(
                  alignment: Alignment.centerLeft,
                  // A lone report has nothing to switch to, and is named
                  // instead.
                  child: switcher ?? Text(selected.title, style: Theme.of(context).textTheme.titleSmall),
                ),
              ),
              const SizedBox(width: 8),
              action,
            ],
          )
        else if (switcher != null)
          switcher,
        if (action != null || switcher != null) const SizedBox(height: 12),
        _BreakdownList(
          serverId: widget.serverId,
          siteId: widget.siteId,
          siteTitle: widget.siteTitle,
          range: widget.range,
          filters: widget.filters,
          onFilter: widget.onFilter,
          dimension: selected.dimension,
          title: selected.title,
        ),
      ],
    );
  }
}

/// The site's custom properties, one report each. Plausible won't list their
/// names for an API key, so they are typed in here and kept with the site.
class _PropertiesTab extends ConsumerWidget {
  const _PropertiesTab({
    required this.serverId,
    required this.siteId,
    required this.siteTitle,
    required this.range,
    required this.filters,
    required this.onFilter,
  });

  final String serverId;
  final String siteId;
  final String siteTitle;
  final DateRangeSel range;
  final StatsFilters filters;
  final ValueChanged<List<StatsFilter>> onFilter;

  Future<void> _edit(BuildContext context, WidgetRef ref, List<String> names) async {
    // Taken before the dialog opens: the tab can be gone by the time it
    // closes, an error on the dashboard taking its place, and its ref with it.
    final ProviderContainer container = ProviderScope.containerOf(context, listen: false);
    final List<String>? edited = await showDialog<List<String>>(
      context: context,
      builder: (BuildContext context) => _PropertiesDialog(names: names),
    );
    if (edited == null) return;
    // Looked up again: the site may have gone while the dialog was open.
    for (final Site site in container.read(configProvider).sites) {
      if (site.id == siteId) {
        await container.read(configProvider.notifier).updateSite(site.copyWith(properties: edited));
        return;
      }
    }
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final List<String> names = ref.watch(
      configProvider.select((ConfigState config) {
        for (final Site site in config.sites) {
          if (site.id == siteId) return site.properties;
        }
        return const <String>[];
      }),
    );
    if (names.isEmpty) {
      final ThemeData theme = Theme.of(context);
      return Padding(
        padding: const EdgeInsets.symmetric(vertical: 16),
        child: Center(
          child: Column(
            children: <Widget>[
              Text(
                'Plausible doesn\'t tell apps which custom properties a site has. Add the names your '
                'site sends with its events, like author or plan.',
                textAlign: TextAlign.center,
                style: theme.textTheme.bodyMedium?.copyWith(color: theme.colorScheme.onSurfaceVariant),
              ),
              const SizedBox(height: 16),
              FilledButton.tonalIcon(
                onPressed: () => unawaited(_edit(context, ref, names)),
                icon: const Icon(Icons.add),
                label: const Text('Add property'),
              ),
            ],
          ),
        ),
      );
    }
    return _SwitchedBreakdownTab(
      serverId: serverId,
      siteId: siteId,
      siteTitle: siteTitle,
      range: range,
      filters: filters,
      onFilter: onFilter,
      options: <_Option>[
        for (final String name in names) (dimension: BreakdownDimension.property(name), short: name, title: name),
      ],
      action: IconButton(
        tooltip: 'Edit properties',
        onPressed: () => unawaited(_edit(context, ref, names)),
        icon: const Icon(Icons.edit_outlined),
      ),
    );
  }
}

/// Adds and removes property names. Hands back the new list on Save.
class _PropertiesDialog extends StatefulWidget {
  const _PropertiesDialog({required this.names});

  final List<String> names;

  @override
  State<_PropertiesDialog> createState() => _PropertiesDialogState();
}

class _PropertiesDialogState extends State<_PropertiesDialog> {
  late final List<String> _names = <String>[...widget.names];
  final TextEditingController _controller = TextEditingController();
  String? _error;

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  /// Takes what is in the field, several names at once when commas part
  /// them. False when none of it can go on the list.
  bool _add() {
    final List<String> typed = <String>{
      for (final String part in _controller.text.split(','))
        if (part.trim().isNotEmpty) part.trim(),
    }.toList();
    if (typed.isEmpty) return true;
    final List<String> fresh = <String>[
      for (final String name in typed)
        if (!_names.contains(name)) name,
    ];
    if (fresh.isEmpty) {
      setState(() => _error = typed.length == 1 ? 'Already on the list' : 'All already on the list');
      return false;
    }
    // Any already there are simply skipped.
    setState(() {
      _names.addAll(fresh);
      _error = null;
      _controller.clear();
    });
    return true;
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: const Text('Custom properties'),
      content: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            for (final String name in _names)
              ListTile(
                contentPadding: EdgeInsets.zero,
                dense: true,
                title: Text(name),
                trailing: IconButton(
                  tooltip: 'Remove $name',
                  onPressed: () => setState(() => _names.remove(name)),
                  icon: const Icon(Icons.close),
                ),
              ),
            TextField(
              controller: _controller,
              autofocus: _names.isEmpty,
              autocorrect: false,
              enableSuggestions: false,
              textInputAction: TextInputAction.done,
              decoration: InputDecoration(
                labelText: 'Property name',
                hintText: 'author, plan',
                helperText: 'As your site sends it, case and all. Separate several with commas.',
                helperMaxLines: 2,
                errorText: _error,
                suffixIcon: IconButton(tooltip: 'Add', onPressed: _add, icon: const Icon(Icons.add)),
              ),
              onChanged: (_) {
                if (_error != null) setState(() => _error = null);
              },
              onSubmitted: (_) => _add(),
            ),
          ],
        ),
      ),
      actions: <Widget>[
        TextButton(onPressed: () => Navigator.pop(context), child: const Text('Cancel')),
        FilledButton(
          // A name still in the field counts: leaving it out because Add
          // wasn't tapped first would lose it without a word.
          onPressed: () {
            if (_add()) Navigator.pop(context, List<String>.unmodifiable(_names));
          },
          child: const Text('Save'),
        ),
      ],
    );
  }
}

/// The switch as a menu: the report on show, and the rest behind a tap.
class _ReportMenu extends StatelessWidget {
  const _ReportMenu({required this.options, required this.selected, required this.onSelected});

  final List<_Option> options;
  final _Option selected;
  final ValueChanged<BreakdownDimension> onSelected;

  @override
  Widget build(BuildContext context) {
    final ThemeData theme = Theme.of(context);
    return PopupMenuButton<BreakdownDimension>(
      tooltip: 'Choose a report',
      initialValue: selected.dimension,
      onSelected: onSelected,
      itemBuilder: (BuildContext context) => <PopupMenuEntry<BreakdownDimension>>[
        for (final _Option option in options)
          PopupMenuItem<BreakdownDimension>(value: option.dimension, child: Text(option.title)),
      ],
      // As tall as the segmented switch on the other tabs, so the rows start
      // at the same height on every one of them. Taller only for a font size
      // that needs it.
      child: Container(
        constraints: const BoxConstraints(minHeight: 40),
        padding: const EdgeInsets.only(left: 16, right: 8),
        decoration: ShapeDecoration(
          shape: StadiumBorder(side: BorderSide(color: theme.colorScheme.outline)),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: <Widget>[
            Flexible(
              child: Text(selected.title, style: theme.textTheme.labelLarge, overflow: TextOverflow.ellipsis),
            ),
            const SizedBox(width: 4),
            const Icon(Icons.arrow_drop_down),
          ],
        ),
      ),
    );
  }
}

class _BreakdownList extends ConsumerWidget {
  const _BreakdownList({
    required this.serverId,
    required this.siteId,
    required this.siteTitle,
    required this.range,
    required this.filters,
    required this.onFilter,
    required this.dimension,
    required this.title,
  });

  final String serverId;
  final String siteId;
  final String siteTitle;
  final DateRangeSel range;
  final StatsFilters filters;
  final ValueChanged<List<StatsFilter>> onFilter;
  final BreakdownDimension dimension;
  final String title;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final _BreakdownArgs args = (
      serverId: serverId,
      siteId: siteId,
      range: range,
      filters: filters,
      dimension: dimension,
    );
    final AsyncValue<BreakdownResult> breakdown = ref.watch(breakdownProvider(args));

    return breakdown.when(
      // As on the overview above: a config write shouldn't blank rows that are
      // already on screen.
      skipLoadingOnReload: true,
      data: (BreakdownResult result) {
        if (result.rows.isEmpty) {
          return Column(
            children: <Widget>[
              if (result.importsSkipped) const HintLine(importsSkippedInListText),
              Padding(
                padding: const EdgeInsets.symmetric(vertical: 24),
                child: Center(
                  child: Text(
                    breakdownEmptyText(dimension),
                    style: Theme.of(context).textTheme.bodyMedium,
                    textAlign: TextAlign.center,
                  ),
                ),
              ),
            ],
          );
        }
        final num scale = breakdownScale(result.rows, dimension);
        return Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            if (result.importsSkipped) ...<Widget>[
              const HintLine(importsSkippedInListText),
              const SizedBox(height: 12),
            ],
            if (dimension == BreakdownDimension.goal) const GoalColumnsHeader(),
            for (final BreakdownRow row in result.rows)
              BreakdownRowTile(
                row: row,
                scale: scale,
                dimension: dimension,
                onTap: () => onFilter(dimension.filtersFor(row)),
              ),
            if (result.hasMore)
              TextButton(
                onPressed: () => unawaited(
                  Navigator.of(context)
                      .push(
                        MaterialPageRoute<List<StatsFilter>>(
                          builder: (BuildContext context) => BreakdownScreen(
                            serverId: serverId,
                            siteId: siteId,
                            siteTitle: siteTitle,
                            range: range,
                            filters: filters,
                            dimension: dimension,
                            title: title,
                          ),
                        ),
                      )
                      // Null when the list was just closed.
                      .then((List<StatsFilter>? picked) {
                        if (picked != null) onFilter(picked);
                      }),
                ),
                child: const Text('Show more'),
              ),
          ],
        );
      },
      loading: () => const BreakdownSkeleton(rows: 3),
      error: (Object error, StackTrace stackTrace) =>
          InlineErrorView(error: error, onRetry: () => ref.invalidate(breakdownProvider(args))),
    );
  }
}
