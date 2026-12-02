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

/// One row of a breakdown: the name over a bar as long as its share of
/// [scale], and the number at the end.
class BreakdownRowTile extends StatelessWidget {
  const BreakdownRowTile({required this.row, required this.scale, required this.dimension, super.key});

  final BreakdownRow row;
  final num scale;
  final BreakdownDimension dimension;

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

  @override
  Widget build(BuildContext context) {
    final ColorScheme colorScheme = Theme.of(context).colorScheme;
    return Padding(
      padding: const EdgeInsets.only(bottom: _gap),
      child: Stack(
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
                  const SizedBox(width: 8),
                  Text(_value),
                ],
              ),
            ),
          ),
        ],
      ),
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
