import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../models/date_range.dart';
import '../../models/stats.dart';
import '../../providers/stats_providers.dart';
import '../widgets/breakdown_rows.dart';
import '../widgets/error_view.dart';

typedef _PageArgs = ({
  String serverId,
  String siteId,
  DateRangeSel range,
  StatsFilters filters,
  BreakdownDimension dimension,
  int page,
});

/// Every row of one breakdown, behind a dashboard tab's "Show more". Loads a
/// page at a time, the next one when the end of the list scrolls into reach.
/// A tap on a row closes the list and hands the dashboard the filters for it.
class BreakdownScreen extends ConsumerStatefulWidget {
  const BreakdownScreen({
    required this.serverId,
    required this.siteId,
    required this.siteTitle,
    required this.range,
    required this.dimension,
    required this.title,
    this.filters = StatsFilters.none,
    super.key,
  });

  final String serverId;
  final String siteId;
  final String siteTitle;
  final DateRangeSel range;
  final BreakdownDimension dimension;
  final String title;
  final StatsFilters filters;

  @override
  ConsumerState<BreakdownScreen> createState() => _BreakdownScreenState();
}

class _BreakdownScreenState extends ConsumerState<BreakdownScreen> {
  int _pageCount = 1;

  _PageArgs _args(int page) => (
    serverId: widget.serverId,
    siteId: widget.siteId,
    range: widget.range,
    filters: widget.filters,
    dimension: widget.dimension,
    page: page,
  );

  /// Called while the end of the list is being built, so the change has to
  /// wait for the frame to finish. [loaded] guards against asking twice for
  /// the same page when that end is built more than once.
  void _loadNext(int loaded) {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && _pageCount == loaded) setState(() => _pageCount = loaded + 1);
    });
  }

  @override
  Widget build(BuildContext context) {
    final ThemeData theme = Theme.of(context);

    // Every page asked for so far stays watched, which is what keeps its rows
    // alive. The list is the pages in order, up to the first one that has no
    // rows to show yet.
    final List<BreakdownRow> rows = <BreakdownRow>[];
    AsyncValue<BreakdownResult>? pending;
    int pendingPage = 0;
    bool hasMore = false;
    bool importsSkipped = false;
    for (int page = 1; page <= _pageCount; page++) {
      final AsyncValue<BreakdownResult> result = ref.watch(breakdownListProvider(_args(page)));
      if (pending != null) continue;
      if (result.hasError || !result.hasValue) {
        pending = result;
        pendingPage = page;
        continue;
      }
      rows.addAll(result.requireValue.rows);
      hasMore = result.requireValue.hasMore;
      importsSkipped = importsSkipped || result.requireValue.importsSkipped;
    }

    final num scale = breakdownScale(rows, widget.dimension);
    final bool done = pending == null && !hasMore;
    final bool isGoal = widget.dimension == BreakdownDimension.goal;

    return Scaffold(
      appBar: AppBar(
        title: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            Text(widget.title),
            Text(
              '${widget.siteTitle} · ${widget.range.label()}${widget.filters.isEmpty ? '' : ' · filtered'}',
              style: theme.textTheme.bodySmall?.copyWith(color: theme.colorScheme.onSurfaceVariant),
            ),
          ],
        ),
      ),
      body: done && rows.isEmpty
          ? Column(
              children: <Widget>[
                if (importsSkipped)
                  const Padding(padding: EdgeInsets.all(16), child: HintLine(importsSkippedInListText)),
                Expanded(
                  child: Center(child: Text(breakdownEmptyText(widget.dimension), style: theme.textTheme.bodyMedium)),
                ),
              ],
            )
          : Column(
              children: <Widget>[
                if (importsSkipped)
                  const Padding(padding: EdgeInsets.fromLTRB(16, 16, 16, 0), child: HintLine(importsSkippedInListText)),
                // Above the list rather than in it, so the headings stay put
                // while the rows scroll.
                if (isGoal) const Padding(padding: EdgeInsets.fromLTRB(16, 16, 16, 0), child: GoalColumnsHeader()),
                Expanded(
                  child: ListView.builder(
                    // Extra bottom room so gesture bars don't sit on the last row.
                    padding: EdgeInsets.fromLTRB(16, isGoal ? 0 : 16, 16, 24 + MediaQuery.paddingOf(context).bottom),
                    itemCount: rows.length + (done ? 0 : 1),
                    itemBuilder: (BuildContext context, int index) {
                      if (index < rows.length) {
                        final BreakdownRow row = rows[index];
                        return BreakdownRowTile(
                          row: row,
                          scale: scale,
                          dimension: widget.dimension,
                          onTap: () => Navigator.of(context).pop(widget.dimension.filtersFor(row)),
                        );
                      }
                      // A retry under way still carries the old error, and gets the
                      // spinner rather than a button to tap again.
                      if (pending != null && pending.hasError && !pending.isLoading) {
                        return InlineErrorView(
                          error: pending.error!,
                          onRetry: () => ref.invalidate(breakdownListProvider(_args(pendingPage))),
                        );
                      }
                      // Reached with every page so far on screen: time for the next.
                      if (pending == null) _loadNext(_pageCount);
                      return rows.isEmpty
                          ? const BreakdownSkeleton(rows: 8)
                          : const Padding(
                              padding: EdgeInsets.symmetric(vertical: 16),
                              child: Center(child: CircularProgressIndicator()),
                            );
                    },
                  ),
                ),
              ],
            ),
    );
  }
}
