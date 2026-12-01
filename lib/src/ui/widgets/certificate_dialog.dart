// Shows a certificate the phone refused, and asks whether to trust it for
// this server anyway.

import 'package:flutter/material.dart';
import 'package:intl/intl.dart';

import '../../api/api_exception.dart';

/// True when the user chose to trust the certificate.
Future<bool> showCertificateDialog(BuildContext context, UntrustedCertificateException certificate) async {
  final bool? trusted = await showDialog<bool>(
    context: context,
    builder: (BuildContext context) => _CertificateDialog(certificate: certificate),
  );
  return trusted ?? false;
}

/// "AB:CD:…" in uppercase, the way browsers and openssl print it.
String formatFingerprint(String hex) {
  final List<String> pairs = <String>[
    for (int i = 0; i + 1 < hex.length; i += 2) hex.substring(i, i + 2).toUpperCase(),
  ];
  return pairs.join(':');
}

class _CertificateDialog extends StatelessWidget {
  const _CertificateDialog({required this.certificate});

  final UntrustedCertificateException certificate;

  @override
  Widget build(BuildContext context) {
    final ThemeData theme = Theme.of(context);
    final bool changed = certificate.replacesTrusted;

    return AlertDialog(
      icon: changed ? Icon(Icons.warning_amber_rounded, color: theme.colorScheme.error) : null,
      title: Text(changed ? 'Trust the new certificate?' : 'Trust this certificate?'),
      content: SingleChildScrollView(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min,
          children: <Widget>[
            Text(
              changed
                  ? 'This isn\'t the certificate you trusted for ${certificate.address}. If you didn\'t replace it '
                        'on the server, don\'t trust it. Someone may be intercepting the connection.'
                  : 'This phone doesn\'t trust the certificate of ${certificate.address}, which is normal for a '
                        'self-signed one. Before trusting it, check that the fingerprint matches the one on '
                        'your server.',
              style: theme.textTheme.bodyMedium?.copyWith(color: changed ? theme.colorScheme.error : null),
            ),
            const SizedBox(height: 16),
            _Field(label: 'Issued to', value: certificate.subject),
            _Field(label: 'Issued by', value: certificate.issuer),
            _Field(
              label: certificate.validUntil.isBefore(DateTime.now()) ? 'Expired' : 'Expires',
              value: DateFormat.yMMMd().format(certificate.validUntil.toLocal()),
            ),
            _Field(label: 'SHA-256 fingerprint', value: formatFingerprint(certificate.fingerprint), monospace: true),
            const SizedBox(height: 8),
            Text(
              'After that the app only connects to this server while it shows this exact certificate.',
              style: theme.textTheme.bodySmall?.copyWith(color: theme.colorScheme.onSurfaceVariant),
            ),
          ],
        ),
      ),
      actions: <Widget>[
        TextButton(onPressed: () => Navigator.pop(context, false), child: const Text('Cancel')),
        FilledButton(onPressed: () => Navigator.pop(context, true), child: const Text('Trust')),
      ],
    );
  }
}

class _Field extends StatelessWidget {
  const _Field({required this.label, required this.value, this.monospace = false});

  final String label;
  final String value;
  final bool monospace;

  @override
  Widget build(BuildContext context) {
    final ThemeData theme = Theme.of(context);
    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          Text(label, style: theme.textTheme.labelSmall?.copyWith(color: theme.colorScheme.onSurfaceVariant)),
          SelectableText(
            value,
            style: monospace
                ? theme.textTheme.bodySmall?.copyWith(fontFamily: 'monospace')
                : theme.textTheme.bodyMedium,
          ),
        ],
      ),
    );
  }
}
