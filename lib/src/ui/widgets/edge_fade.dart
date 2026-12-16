import 'package:flutter/material.dart';

/// Fades a horizontally scrolling [child] out at whichever end has more of it
/// out of sight, so a row of tabs that runs off the screen says so.
class EdgeFade extends StatefulWidget {
  const EdgeFade({required this.child, super.key});

  final Widget child;

  @override
  State<EdgeFade> createState() => EdgeFadeState();
}

@visibleForTesting
class EdgeFadeState extends State<EdgeFade> {
  static const double _fadeWidth = 32;

  bool _fadesStart = false;
  bool _fadesEnd = false;

  bool get fadesStart => _fadesStart;
  bool get fadesEnd => _fadesEnd;

  bool _update(ScrollMetrics metrics, int depth) {
    // Only the child's own scrolling, and only sideways.
    if (depth != 0 || metrics.axis != Axis.horizontal) return false;
    final bool start = metrics.extentBefore > 0.5;
    final bool end = metrics.extentAfter > 0.5;
    if (start != _fadesStart || end != _fadesEnd) {
      setState(() {
        _fadesStart = start;
        _fadesEnd = end;
      });
    }
    return false;
  }

  @override
  Widget build(BuildContext context) {
    // Metrics for the first layout and any resize, then every scroll. The
    // mask stays in the tree either way: taking it out would rebuild the
    // child, and the tab bar would lose its scroll position.
    return NotificationListener<ScrollMetricsNotification>(
      onNotification: (ScrollMetricsNotification notification) => _update(notification.metrics, notification.depth),
      child: NotificationListener<ScrollNotification>(
        onNotification: (ScrollNotification notification) => _update(notification.metrics, notification.depth),
        child: ShaderMask(
          blendMode: BlendMode.dstIn,
          shaderCallback: (Rect bounds) {
            final double stop = bounds.width <= 0 ? 0 : (_fadeWidth / bounds.width).clamp(0, 0.5);
            return LinearGradient(
              colors: <Color>[
                _fadesStart ? Colors.transparent : Colors.white,
                Colors.white,
                Colors.white,
                _fadesEnd ? Colors.transparent : Colors.white,
              ],
              stops: <double>[0, stop, 1 - stop, 1],
            ).createShader(bounds);
          },
          child: widget.child,
        ),
      ),
    );
  }
}
