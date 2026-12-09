import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:intl/intl.dart';

import '../../models/id.dart';
import '../../models/server.dart';
import '../../models/site.dart';
import '../../models/stats.dart';
import '../../providers/config_providers.dart';
import '../../providers/stats_providers.dart';
import '../../repositories/stats_repository.dart';
import 'dashboard_screen.dart';

class SiteListScreen extends ConsumerWidget {
  const SiteListScreen({required this.server, super.key});

  final Server server;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final List<Site> sites = ref.watch(configProvider).sites.where((Site site) => site.serverId == server.id).toList();

    return Scaffold(
      appBar: AppBar(title: Text(server.name)),
      body: RefreshIndicator(
        onRefresh: () => _refreshSites(ref, sites),
        child: sites.isEmpty
            ? const _RefreshableEmptyState()
            : ListView.builder(
                physics: const AlwaysScrollableScrollPhysics(),
                padding: EdgeInsets.only(bottom: 88 + MediaQuery.paddingOf(context).bottom),
                itemCount: sites.length,
                itemBuilder: (BuildContext context, int index) {
                  final Site site = sites[index];
                  final String title = site.displayName ?? site.domain;
                  return ListTile(
                    title: Text(title),
                    trailing: _SitePreview(serverId: server.id, siteId: site.id),
                    onTap: () {
                      unawaited(
                        Navigator.of(context).push(
                          MaterialPageRoute<void>(
                            builder: (BuildContext context) =>
                                DashboardScreen(serverId: server.id, siteId: site.id, title: title),
                          ),
                        ),
                      );
                    },
                    onLongPress: () {
                      unawaited(_confirmDelete(context, ref, site));
                    },
                  );
                },
              ),
      ),
      floatingActionButton: FloatingActionButton(
        tooltip: 'Add site',
        onPressed: () {
          unawaited(_showAddSiteDialog(context, ref));
        },
        child: const Icon(Icons.add),
      ),
    );
  }

  Future<void> _refreshSites(WidgetRef ref, List<Site> sites) {
    final StatsRepository repository = ref.read(statsRepositoryProvider);
    for (final Site site in sites) {
      repository.evictSite(server.id, site.domain);
    }
    return Future.wait<void>(<Future<void>>[
      // A row that cannot load already draws as blank, so a failed preview is
      // swallowed here too. Letting it through would hand RefreshIndicator a
      // rejected future it never catches, and drop the sites queued behind it.
      for (final Site site in sites)
        ref
            .refresh(sitePreviewProvider((serverId: server.id, siteId: site.id)).future)
            .then<void>((_) {}, onError: (Object _, StackTrace _) {}),
    ]);
  }

  Future<void> _confirmDelete(BuildContext context, WidgetRef ref, Site site) async {
    final bool? confirmed = await showDialog<bool>(
      context: context,
      builder: (BuildContext context) => AlertDialog(
        title: const Text('Delete site?'),
        content: Text('Remove ${site.displayName ?? site.domain}.'),
        actions: <Widget>[
          TextButton(onPressed: () => Navigator.pop(context, false), child: const Text('Cancel')),
          TextButton(onPressed: () => Navigator.pop(context, true), child: const Text('Delete')),
        ],
      ),
    );
    if (confirmed ?? false) {
      await ref.read(configProvider.notifier).deleteSite(site.id);
    }
  }

  Future<void> _showAddSiteDialog(BuildContext context, WidgetRef ref) async {
    final List<String> knownDomains = <String>[
      for (final Site site in ref.read(configProvider).sites)
        if (site.serverId == server.id) site.domain,
    ];
    final Site? site = await showDialog<Site>(
      context: context,
      builder: (BuildContext context) => _AddSiteDialog(
        serverId: server.id,
        // This screen holds the server as it was opened. It may have been
        // edited since (a new address, a trusted certificate), so the check
        // goes to the one stored now.
        check: (String domain) => ref
            .read(statsRepositoryProvider)
            .checkSite(
              ref.read(configProvider).servers.firstWhere((Server s) => s.id == server.id, orElse: () => server),
              domain,
              knownDomains,
            ),
      ),
    );
    if (site != null) {
      await ref.read(configProvider.notifier).addSite(site);
    }
  }
}

/// Sparkline + visitor count for the last 24 hours. Reserves its loading-state width so
/// the title doesn't jump once data arrives; collapses to nothing on error
/// so the row stays clean and tappable.
class _SitePreview extends ConsumerWidget {
  const _SitePreview({required this.serverId, required this.siteId});

  final String serverId;
  final String siteId;

  static const double _sparklineWidth = 56;
  static const double _sparklineHeight = 24;
  static const double _placeholderWidth = _sparklineWidth + 8 + 32;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final AsyncValue<({int visitors, List<TimeseriesPoint> points})> preview = ref.watch(
      sitePreviewProvider((serverId: serverId, siteId: siteId)),
    );
    final ColorScheme colorScheme = Theme.of(context).colorScheme;

    return preview.when(
      // Keep the sparkline and the count through a refetch. Persisting a
      // freshly probed api version rebuilds every row at once, and blanking
      // them all is the first thing a new server would show.
      skipLoadingOnReload: true,
      data: (({int visitors, List<TimeseriesPoint> points}) data) => Row(
        mainAxisSize: MainAxisSize.min,
        children: <Widget>[
          CustomPaint(
            size: const Size(_sparklineWidth, _sparklineHeight),
            painter: _SparklinePainter(points: data.points, color: colorScheme.primary),
          ),
          const SizedBox(width: 8),
          Text(
            NumberFormat.compact().format(data.visitors),
            style: Theme.of(context).textTheme.bodyMedium?.copyWith(
              fontWeight: FontWeight.bold,
              fontFeatures: const <FontFeature>[FontFeature.tabularFigures()],
            ),
          ),
        ],
      ),
      loading: () => const SizedBox(width: _placeholderWidth, height: _sparklineHeight),
      error: (Object error, StackTrace stackTrace) => const SizedBox.shrink(),
    );
  }
}

/// Flat line at the bottom when every point is zero (or there are none).
class _SparklinePainter extends CustomPainter {
  _SparklinePainter({required this.points, required this.color});

  final List<TimeseriesPoint> points;
  final Color color;

  @override
  void paint(Canvas canvas, Size size) {
    final Paint paint = Paint()
      ..color = color
      ..strokeWidth = 1.5
      ..style = PaintingStyle.stroke
      ..strokeCap = StrokeCap.round
      ..strokeJoin = StrokeJoin.round;

    final int maxVisitors = points.isEmpty
        ? 0
        : points.map((TimeseriesPoint p) => p.visitors).reduce((int a, int b) => a > b ? a : b);
    if (maxVisitors <= 0) {
      final double y = size.height - paint.strokeWidth / 2;
      canvas.drawLine(Offset(0, y), Offset(size.width, y), paint);
      return;
    }

    final double stepX = points.length > 1 ? size.width / (points.length - 1) : 0;
    final Path path = Path();
    for (int i = 0; i < points.length; i++) {
      final double x = points.length > 1 ? i * stepX : size.width / 2;
      final double y = size.height - (points[i].visitors / maxVisitors) * size.height;
      if (i == 0) {
        path.moveTo(x, y);
      } else {
        path.lineTo(x, y);
      }
    }
    canvas.drawPath(path, paint);
  }

  @override
  bool shouldRepaint(covariant _SparklinePainter oldDelegate) =>
      oldDelegate.points != points || oldDelegate.color != color;
}

class _EmptyState extends StatelessWidget {
  const _EmptyState();

  @override
  Widget build(BuildContext context) {
    final ColorScheme colorScheme = Theme.of(context).colorScheme;
    return Center(
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 32),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: <Widget>[
            Icon(Icons.language, size: 64, color: colorScheme.outline),
            const SizedBox(height: 16),
            Text('Add your first site', style: Theme.of(context).textTheme.titleMedium),
            const SizedBox(height: 8),
            Text(
              'Plausible servers don\'t let the app list your sites, so you add '
              'them by domain. Sites are added one by one. Long-press a site to remove it.',
              textAlign: TextAlign.center,
              style: Theme.of(context).textTheme.bodySmall?.copyWith(color: colorScheme.onSurfaceVariant),
            ),
          ],
        ),
      ),
    );
  }
}

class _RefreshableEmptyState extends StatelessWidget {
  const _RefreshableEmptyState();

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (BuildContext context, BoxConstraints constraints) {
        return SingleChildScrollView(
          physics: const AlwaysScrollableScrollPhysics(),
          child: ConstrainedBox(
            constraints: BoxConstraints(minHeight: constraints.maxHeight),
            child: const _EmptyState(),
          ),
        );
      },
    );
  }
}

class _AddSiteDialog extends StatefulWidget {
  const _AddSiteDialog({required this.serverId, required this.check});

  final String serverId;
  final Future<SiteCheck> Function(String domain) check;

  @override
  State<_AddSiteDialog> createState() => _AddSiteDialogState();
}

class _AddSiteDialogState extends State<_AddSiteDialog> {
  static final RegExp _domainPattern = RegExp(r'^[a-z0-9]([a-z0-9-]*[a-z0-9])?(\.[a-z0-9]([a-z0-9-]*[a-z0-9])?)+$');

  final GlobalKey<FormState> _formKey = GlobalKey<FormState>();
  final TextEditingController _domainController = TextEditingController();
  final TextEditingController _displayNameController = TextEditingController();

  bool _checking = false;

  // The name the server just turned down and what it said. Adding that same
  // name again goes through: the key may be fixed later.
  String? _rejectedDomain;
  String? _rejection;

  @override
  void dispose() {
    _domainController.dispose();
    _displayNameController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: const Text('Add site'),
      content: Form(
        key: _formKey,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: <Widget>[
            TextFormField(
              controller: _domainController,
              // The answer on its way is about the name as it was sent.
              readOnly: _checking,
              keyboardType: TextInputType.url,
              autocorrect: false,
              enableSuggestions: false,
              decoration: const InputDecoration(
                labelText: 'Domain',
                hintText: 'example.com',
                helperText:
                    'Exactly as it appears in your Plausible dashboard:\n'
                    'the part after the host in its URL, e.g. /example.com.\n'
                    'It can differ from the server\'s own domain.',
                helperMaxLines: 3,
              ),
              validator: _validateDomain,
              onChanged: (_) {
                if (_rejection != null) setState(() {});
              },
            ),
            if (_isRejected) ...<Widget>[
              const SizedBox(height: 12),
              Text(
                _rejection!,
                style: Theme.of(context).textTheme.bodySmall?.copyWith(color: Theme.of(context).colorScheme.error),
              ),
            ],
            const SizedBox(height: 16),
            TextFormField(
              controller: _displayNameController,
              decoration: const InputDecoration(labelText: 'Display name (optional)'),
            ),
          ],
        ),
      ),
      actions: <Widget>[
        TextButton(onPressed: () => Navigator.pop(context), child: const Text('Cancel')),
        FilledButton(
          onPressed: _checking ? null : () => unawaited(_submit()),
          child: Text(_checking ? 'Checking…' : (_isRejected ? 'Add anyway' : 'Add')),
        ),
      ],
    );
  }

  bool get _isRejected => _rejection != null && _domainController.text.trim() == _rejectedDomain;

  String? _validateDomain(String? value) {
    final String domain = (value ?? '').trim();
    if (domain.isEmpty) return 'Enter a domain';
    if (domain != domain.toLowerCase()) return 'Use lowercase';
    if (domain.contains('://') || domain.contains('/')) return 'No scheme or path, just the domain';
    if (!_domainPattern.hasMatch(domain)) return 'Enter a bare domain, like example.com';
    return null;
  }

  Future<void> _submit() async {
    if (!_formKey.currentState!.validate()) return;
    final String domain = _domainController.text.trim();
    if (!_isRejected) {
      setState(() => _checking = true);
      final SiteCheck result = await widget.check(domain);
      // Cancelled meanwhile, the dialog is still mounted while it animates
      // out, and a pop from here would close the screen underneath.
      if (!mounted || !(ModalRoute.of(context)?.isCurrent ?? false)) return;
      final String? rejection = switch (result) {
        SiteCheck.unknownSite =>
          'This server has no site called $domain, or this key can\'t read it. Check the spelling in your '
              'Plausible dashboard.',
        SiteCheck.keyOrSite =>
          'The server turned this down. Either it has no site called $domain, or the API key is wrong. '
              'Plausible gives the same answer for both.',
        SiteCheck.ok || SiteCheck.unchecked => null,
      };
      setState(() {
        _checking = false;
        _rejectedDomain = domain;
        _rejection = rejection;
      });
      if (rejection != null) return;
    }
    final String displayName = _displayNameController.text.trim();
    Navigator.pop(
      context,
      Site(
        id: generateId(),
        serverId: widget.serverId,
        domain: domain,
        displayName: displayName.isEmpty ? null : displayName,
      ),
    );
  }
}
