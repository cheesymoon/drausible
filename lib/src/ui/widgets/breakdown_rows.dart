import 'package:flutter/material.dart';
import 'package:intl/intl.dart';

import '../../models/stats.dart';
import '../../util/countries.dart';
import '../../util/format.dart';

/// What the longest bar in a list of [rows] stands for: the most visitors, the
/// longest time on a page, or the whole page for a scroll depth.
num breakdownScale(List<BreakdownRow> rows, BreakdownDimension dimension) {
  if (dimension == BreakdownDimension.scrollDepth) return 100;
  num max = 0;
  for (final BreakdownRow row in rows) {
    final num value = _barValue(row, dimension);
    if (value > max) max = value;
  }
  return max;
}

num _barValue(BreakdownRow row, BreakdownDimension dimension) =>
    dimension.metric == null ? row.visitors : row.metric ?? 0;

/// What a list says when the server had no rows for it.
String breakdownEmptyText(BreakdownDimension dimension) => dimension == BreakdownDimension.goal
    // The API only lists goals somebody reached, so the two look the same.
    ? 'No goals set up, or none reached in this range'
    : 'No data for this range';

/// Over a list the server built without the imported data.
const String importsSkippedInListText = 'Imported data is left out of this list.';

/// A small aside under an info icon.
class HintLine extends StatelessWidget {
  const HintLine(this.text, {super.key});

  final String text;

  @override
  Widget build(BuildContext context) {
    final ThemeData theme = Theme.of(context);
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: <Widget>[
        Icon(Icons.info_outline, size: 16, color: theme.colorScheme.onSurfaceVariant),
        const SizedBox(width: 8),
        Expanded(
          child: Text(text, style: theme.textTheme.bodySmall?.copyWith(color: theme.colorScheme.onSurfaceVariant)),
        ),
      ],
    );
  }
}

/// Wide enough for "Uniques" and for a count like 12.3K.
const double _goalColumnWidth = 56;

/// The headings over a list of goals, which has three numbers a row where the
/// other reports have one. Named as the Plausible dashboard names them.
class GoalColumnsHeader extends StatelessWidget {
  const GoalColumnsHeader({super.key});

  @override
  Widget build(BuildContext context) {
    final ThemeData theme = Theme.of(context);
    return DefaultTextStyle.merge(
      style: theme.textTheme.bodySmall?.copyWith(color: theme.colorScheme.onSurfaceVariant),
      child: const Padding(
        padding: EdgeInsets.fromLTRB(8, 0, 8, BreakdownRowTile._gap),
        child: Row(
          children: <Widget>[
            Expanded(child: Text('Goal')),
            _GoalCell('Uniques'),
            _GoalCell('Total'),
            _GoalCell('CR'),
          ],
        ),
      ),
    );
  }
}

class _GoalCell extends StatelessWidget {
  const _GoalCell(this.text);

  final String text;

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      width: _goalColumnWidth,
      // Shrunk to fit rather than clipped, for a large font size.
      child: FittedBox(fit: BoxFit.scaleDown, alignment: Alignment.centerRight, child: Text(text)),
    );
  }
}

/// One row of a breakdown: the name over a bar as long as its share of
/// [scale], and the number at the end. A goal has three numbers there.
class BreakdownRowTile extends StatelessWidget {
  const BreakdownRowTile({required this.row, required this.scale, required this.dimension, this.onTap, super.key});

  final BreakdownRow row;
  final num scale;
  final BreakdownDimension dimension;

  /// A tap filters the dashboard on this row.
  final VoidCallback? onTap;

  static const double _height = 32;
  static const double _gap = 6;

  // Countries usually arrive as ISO codes; anything else renders as-is
  // (no orphan space when there's no flag to show).
  String get _label {
    if (dimension != BreakdownDimension.country) return row.name;
    final String flag = countryFlag(row.name);
    return flag.isEmpty ? countryName(row.name) : '$flag ${countryName(row.name)}';
  }

  String get _value {
    if (dimension.metric == null) return NumberFormat.compact().format(row.visitors);
    final num? metric = row.metric;
    if (metric == null) return '–';
    return dimension == BreakdownDimension.scrollDepth ? '${metric.round()}%' : formatDuration(metric.round());
  }

  String get _conversionRate {
    final double? rate = row.conversionRate;
    return rate == null ? '–' : '${NumberFormat('0.#').format(rate)}%';
  }

  @override
  Widget build(BuildContext context) {
    final ColorScheme colorScheme = Theme.of(context).colorScheme;
    return Padding(
      padding: const EdgeInsets.only(bottom: _gap),
      child: InkWell(onTap: onTap, borderRadius: BorderRadius.circular(6), child: _content(colorScheme)),
    );
  }

  Widget _content(ColorScheme colorScheme) {
    return Stack(
      children: <Widget>[
        FractionallySizedBox(
          widthFactor: scale == 0 ? 0 : (_barValue(row, dimension) / scale).clamp(0, 1).toDouble(),
          child: Container(
            height: _height,
            decoration: BoxDecoration(
              color: colorScheme.primary.withValues(alpha: 0.18),
              borderRadius: BorderRadius.circular(6),
            ),
          ),
        ),
        SizedBox(
          height: _height,
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 8),
            child: Row(
              children: <Widget>[
                Expanded(child: Text(_label, overflow: TextOverflow.ellipsis)),
                if (dimension == BreakdownDimension.goal) ...<Widget>[
                  _GoalCell(_value),
                  _GoalCell(row.events == null ? '–' : NumberFormat.compact().format(row.events)),
                  _GoalCell(_conversionRate),
                ] else ...<Widget>[const SizedBox(width: 8), Text(_value)],
              ],
            ),
          ),
        ),
      ],
    );
  }
}

/// Grey bars where [rows] rows are about to load.
class BreakdownSkeleton extends StatelessWidget {
  const BreakdownSkeleton({required this.rows, super.key});

  final int rows;

  @override
  Widget build(BuildContext context) {
    final Color color = Theme.of(context).colorScheme.surfaceContainerHighest;
    return Column(
      children: <Widget>[
        for (int i = 0; i < rows; i++)
          Padding(
            padding: const EdgeInsets.only(bottom: BreakdownRowTile._gap),
            child: Container(
              height: BreakdownRowTile._height,
              decoration: BoxDecoration(color: color, borderRadius: BorderRadius.circular(6)),
            ),
          ),
      ],
    );
  }
}
