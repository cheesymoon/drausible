import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../api/http_client_factory.dart';
import '../../models/id.dart';
import '../../models/server.dart';
import '../../models/site.dart';
import '../../providers/config_providers.dart';
import '../../providers/stats_providers.dart';
import '../../repositories/config_repository.dart';
import '../../repositories/stats_repository.dart';
import '../widgets/certificate_dialog.dart';

/// Create mode when server is null, edit mode (prefilled) otherwise.
class ServerEditScreen extends ConsumerStatefulWidget {
  const ServerEditScreen({this.server, super.key});

  final Server? server;

  @override
  ConsumerState<ServerEditScreen> createState() => _ServerEditScreenState();
}

class _ServerEditScreenState extends ConsumerState<ServerEditScreen> {
  final GlobalKey<FormState> _formKey = GlobalKey<FormState>();
  late final TextEditingController _nameController;
  late final TextEditingController _urlController;
  late final TextEditingController _apiKeyController;
  late final TextEditingController _proxyHostController;
  late final TextEditingController _proxyPortController;

  late bool _useProxy;
  late bool _insecure;
  late bool _localHttps;
  late final bool _acknowledgedAtOpen;
  bool _forgetCertificate = false;
  bool _reChecking = false;
  bool _obscureApiKey = true;
  bool _saving = false;

  bool get _isEditing => widget.server != null;

  @override
  void initState() {
    super.initState();
    final Server? server = widget.server;
    _nameController = TextEditingController(text: server?.name ?? '');
    _urlController = TextEditingController(text: server?.baseUrl.toString() ?? '');
    _apiKeyController = TextEditingController();
    _useProxy = server?.proxy != null;
    _proxyHostController = TextEditingController(text: server?.proxy?.host ?? '127.0.0.1');
    _proxyPortController = TextEditingController(text: (server?.proxy?.port ?? 9050).toString());

    _insecure = _isInsecure(_urlController.text);
    // A server already stored on http was acknowledged when it was added.
    // Renaming it shouldn't mean ticking the box a second time.
    _acknowledgedAtOpen = _insecure;
    _localHttps = _isLocalHttps(_urlController.text);
    _urlController.addListener(_onUrlChanged);
  }

  @override
  void dispose() {
    _nameController.dispose();
    _urlController.dispose();
    _apiKeyController.dispose();
    _proxyHostController.dispose();
    _proxyPortController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: Text(_isEditing ? 'Edit server' : 'Add server')),
      body: Form(
        key: _formKey,
        child: ListView(
          padding: const EdgeInsets.all(16),
          children: <Widget>[
            TextFormField(
              controller: _nameController,
              decoration: const InputDecoration(labelText: 'Server name'),
              validator: (String? value) => (value == null || value.trim().isEmpty) ? 'Enter a name' : null,
            ),
            const SizedBox(height: 16),
            TextFormField(
              controller: _urlController,
              decoration: const InputDecoration(labelText: 'Base URL', hintText: 'https://plausible.example.org'),
              keyboardType: TextInputType.url,
              validator: _validateUrl,
            ),
            if (_insecure) ...<Widget>[const SizedBox(height: 12), _buildInsecureWarning()],
            if (_localHttps) ...<Widget>[const SizedBox(height: 12), _buildLocalHttpsNote()],
            const SizedBox(height: 16),
            TextFormField(
              controller: _apiKeyController,
              obscureText: _obscureApiKey,
              decoration: InputDecoration(
                labelText: 'API key',
                helperText: _isEditing ? 'Leave blank to keep the current key.' : null,
                suffixIcon: IconButton(
                  icon: Icon(_obscureApiKey ? Icons.visibility : Icons.visibility_off),
                  onPressed: () => setState(() => _obscureApiKey = !_obscureApiKey),
                ),
              ),
              validator: _validateApiKey,
            ),
            const SizedBox(height: 8),
            SwitchListTile(
              contentPadding: EdgeInsets.zero,
              title: const Text('Connect through SOCKS5 proxy'),
              value: _useProxy,
              onChanged: (bool value) => setState(() => _useProxy = value),
            ),
            if (_useProxy) ...<Widget>[
              TextFormField(
                controller: _proxyHostController,
                decoration: const InputDecoration(labelText: 'Proxy host', helperText: 'IP address, e.g. 127.0.0.1'),
                // The SOCKS client wants a literal IP; hostnames would only
                // blow up later when the first request goes out.
                validator: (String? value) {
                  final String host = value?.trim() ?? '';
                  if (host.isEmpty) return 'Enter a host';
                  if (InternetAddress.tryParse(host) == null) {
                    return 'Use an IP address (hostnames don\'t work here)';
                  }
                  return null;
                },
              ),
              const SizedBox(height: 16),
              TextFormField(
                controller: _proxyPortController,
                decoration: const InputDecoration(labelText: 'Proxy port'),
                keyboardType: TextInputType.number,
                validator: _validateProxyPort,
              ),
              const SizedBox(height: 8),
              Text(
                'For .onion addresses, run Orbot and point this at its SOCKS5 port.',
                style: Theme.of(context).textTheme.bodySmall,
              ),
            ],
            if (_isEditing) _buildApiVersionRow(),
            if (widget.server?.trustedCert case final String fingerprint when !_forgetCertificate)
              _buildTrustedCertificateRow(fingerprint),
            const SizedBox(height: 24),
            FilledButton(onPressed: _saving ? null : () => unawaited(_save()), child: const Text('Save')),
          ],
        ),
      ),
    );
  }

  void _onUrlChanged() {
    final bool insecure = _isInsecure(_urlController.text);
    final bool localHttps = _isLocalHttps(_urlController.text);
    if (insecure != _insecure || localHttps != _localHttps) {
      setState(() {
        _insecure = insecure;
        _localHttps = localHttps;
      });
    }
  }

  /// https to a name no public certificate authority signs for: a bare IP, a
  /// single-label name, or one of the usual home network suffixes.
  static bool _isLocalHttps(String url) {
    final Uri? uri = _parseUrl(url.trim());
    if (uri == null || uri.scheme != 'https' || uri.host.isEmpty) return false;
    final String host = uri.host.toLowerCase();
    if (InternetAddress.tryParse(host) != null || !host.contains('.')) return true;
    return const <String>['.lan', '.local', '.home', '.internal', '.localdomain', '.home.arpa'].any(host.endsWith);
  }

  Widget _buildLocalHttpsNote() {
    final ThemeData theme = Theme.of(context);
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: <Widget>[
        Icon(Icons.info_outline, size: 16, color: theme.colorScheme.onSurfaceVariant),
        const SizedBox(width: 8),
        Expanded(
          child: Text(
            'Names like box.lan and bare IP addresses rarely have a certificate this phone trusts. If this '
            'one is self-signed, the app shows it to you when you open one of its sites, and you can trust it there.',
            style: theme.textTheme.bodySmall?.copyWith(color: theme.colorScheme.onSurfaceVariant),
          ),
        ),
      ],
    );
  }

  Widget _buildTrustedCertificateRow(String fingerprint) {
    final String shortened = formatFingerprint(fingerprint.substring(0, 16));
    return ListTile(
      contentPadding: EdgeInsets.zero,
      title: const Text('Trusted certificate'),
      subtitle: Text('$shortened…', style: const TextStyle(fontFamily: 'monospace')),
      trailing: TextButton(onPressed: () => setState(() => _forgetCertificate = true), child: const Text('Forget')),
    );
  }

  /// Tor encrypts and authenticates the hop itself, so plain http to a .onion
  /// host is not the cleartext problem this warns about.
  static bool _isInsecure(String url) {
    final Uri? uri = _parseUrl(url.trim());
    if (uri == null || uri.scheme != 'http') return false;
    return !uri.host.toLowerCase().endsWith('.onion');
  }

  /// Only ever built for an http host. The checkbox is a form field so Save
  /// refuses to go through until it is ticked.
  Widget _buildInsecureWarning() {
    final ThemeData theme = Theme.of(context);
    final ColorScheme colors = theme.colorScheme;

    return FormField<bool>(
      initialValue: _acknowledgedAtOpen,
      autovalidateMode: AutovalidateMode.onUserInteraction,
      validator: (bool? acknowledged) => (acknowledged ?? false) ? null : 'Tick the box to connect over http',
      builder: (FormFieldState<bool> field) {
        return Container(
          padding: const EdgeInsets.fromLTRB(12, 12, 12, 8),
          decoration: BoxDecoration(
            color: colors.errorContainer,
            border: Border.all(color: colors.error),
            borderRadius: BorderRadius.circular(12),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: <Widget>[
              Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: <Widget>[
                  Icon(Icons.warning_amber_rounded, color: colors.error),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: <Widget>[
                        Text(
                          'Unencrypted connection',
                          style: theme.textTheme.titleSmall?.copyWith(
                            color: colors.onErrorContainer,
                            fontWeight: FontWeight.bold,
                          ),
                        ),
                        const SizedBox(height: 4),
                        Text(
                          'Your API key and your stats cross the network in the clear, where anyone '
                          'else on it can read them. Inside a WireGuard or Tailscale tunnel they are '
                          'already encrypted. On shared wifi, assume they are not.',
                          style: theme.textTheme.bodySmall?.copyWith(color: colors.onErrorContainer),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
              CheckboxListTile(
                contentPadding: EdgeInsets.zero,
                dense: true,
                controlAffinity: ListTileControlAffinity.leading,
                activeColor: colors.error,
                checkColor: colors.onError,
                title: Text(
                  'I know what I\'m doing',
                  style: theme.textTheme.bodyMedium?.copyWith(color: colors.onErrorContainer),
                ),
                value: field.value ?? false,
                onChanged: (bool? value) => field.didChange(value ?? false),
              ),
              if (field.hasError)
                Text(
                  field.errorText!,
                  style: theme.textTheme.bodySmall?.copyWith(color: colors.error, fontWeight: FontWeight.bold),
                ),
            ],
          ),
        );
      },
    );
  }

  /// Edit mode only. The version is read off the live config rather than the
  /// server this screen opened with, so one detected while the screen sits
  /// open shows up here.
  Widget _buildApiVersionRow() {
    final Server server = widget.server!;
    final ApiVersion version = ref.watch(
      configProvider.select(
        (ConfigState config) =>
            config.servers.firstWhere((Server s) => s.id == server.id, orElse: () => server).apiVersion,
      ),
    );

    return ListTile(
      contentPadding: EdgeInsets.zero,
      title: const Text('Stats API'),
      subtitle: Text(_versionLabel(version)),
      trailing: TextButton(
        onPressed: _reChecking ? null : () => unawaited(_reCheck(server.id)),
        child: const Text('Re-check'),
      ),
    );
  }

  static String _versionLabel(ApiVersion version) => switch (version) {
    ApiVersion.v2 => 'Version 2',
    ApiVersion.v1 => 'Version 1, as older servers use',
    ApiVersion.unknown => 'Not detected yet',
  };

  /// Forgets the detected version. Nothing goes out over the network here; the
  /// next stats load works it out again.
  Future<void> _reCheck(String serverId) async {
    setState(() => _reChecking = true);
    final ConfigState config = ref.read(configProvider);

    // The write has to land before the invalidate: the resolver seeds itself
    // from the config it is built with, so dropping it first would only bring
    // back the version we are trying to forget. It touches the version only,
    // so an edit still being saved (a forgotten certificate) stays as it is.
    try {
      await ref.read(configProvider.notifier).setApiVersion(serverId, ApiVersion.unknown);
    } finally {
      if (mounted) setState(() => _reChecking = false);
    }
    if (!mounted) return;
    ref.invalidate(apiVersionResolverProvider(serverId));

    // Whatever is still in the 60s cache was fetched through the old version,
    // and a cache hit never reaches the resolver at all.
    final StatsRepository repository = ref.read(statsRepositoryProvider);
    for (final Site site in config.sites.where((Site s) => s.serverId == serverId)) {
      repository.evictSite(serverId, site.domain);
    }

    // Replaces the one from the tap before. Queued, each would wait its turn
    // and the same line would keep coming back for minutes.
    ScaffoldMessenger.of(context)
      ..clearSnackBars()
      ..showSnackBar(const SnackBar(content: Text('Cleared. The next stats load detects it again.')));
  }

  String? _validateApiKey(String? value) {
    if (_isEditing) return null;
    return (value == null || value.isEmpty) ? 'Enter an API key' : null;
  }

  /// Null for anything Uri can't make sense of. That includes a port too long
  /// to be a number, which Uri.tryParse accepts and .port then throws on.
  static Uri? _parseUrl(String text) {
    try {
      final Uri? uri = Uri.tryParse(text);
      uri?.port;
      return uri;
    } on FormatException {
      return null;
    }
  }

  String? _validateUrl(String? value) {
    final String text = (value ?? '').trim();
    if (text.isEmpty) return 'Enter a base URL';
    final Uri? uri = _parseUrl(text);
    if (uri == null || !uri.isAbsolute || (uri.scheme != 'http' && uri.scheme != 'https') || uri.host.isEmpty) {
      return 'Enter a valid http or https URL';
    }
    // Uri takes any number, negative ones too. Outside 0-65535 a SOCKS proxy
    // wraps it around to another port, whose certificate would then be
    // offered under this one.
    if (uri.port < 0 || uri.port > 65535) return 'Use a port from 1 to 65535';
    if (uri.host.toLowerCase().endsWith('.onion') && !_useProxy) {
      return 'Tor (.onion) addresses need the SOCKS5 proxy turned on';
    }
    return null;
  }

  String? _validateProxyPort(String? value) {
    final int? port = int.tryParse(value ?? '');
    if (port == null || port <= 0 || port > 65535) return 'Enter a valid port';
    return null;
  }

  Future<void> _save() async {
    if (!_formKey.currentState!.validate()) return;
    setState(() => _saving = true);

    final Uri baseUrl = Uri.parse(_urlController.text.trim());
    final ProxyConfig? proxy = _useProxy
        ? ProxyConfig(host: _proxyHostController.text.trim(), port: int.parse(_proxyPortController.text.trim()))
        : null;
    final String? apiKey = _apiKeyController.text.isEmpty ? null : _apiKeyController.text;

    final ConfigNotifier notifier = ref.read(configProvider.notifier);
    final Server? existing = widget.server;
    if (existing == null) {
      final Server server = Server(id: generateId(), name: _nameController.text.trim(), baseUrl: baseUrl, proxy: proxy);
      await notifier.addServer(server, apiKey!);
    } else {
      // A different host is a different server: what the old one spoke says
      // nothing about this one.
      final bool hostChanged = baseUrl != existing.baseUrl;
      final Server server = existing.copyWith(
        name: _nameController.text.trim(),
        baseUrl: baseUrl,
        proxy: proxy,
        clearProxy: proxy == null,
        apiVersion: hostChanged ? ApiVersion.unknown : null,
        // Trust was given to one certificate on one https host and port. A
        // new path on the same one keeps it.
        clearTrustedCert:
            baseUrl.scheme != existing.baseUrl.scheme ||
            baseUrl.host != existing.baseUrl.host ||
            effectivePort(baseUrl) != effectivePort(existing.baseUrl) ||
            _forgetCertificate,
      );
      await notifier.updateServer(server, apiKey: apiKey);
      // The resolver holds the old host's answer in memory for the app's
      // lifetime, so the reset above would never be read without this.
      if (hostChanged && mounted) ref.invalidate(apiVersionResolverProvider(existing.id));
    }

    if (!mounted) return;
    Navigator.of(context).pop();
  }
}
