import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:drausible/src/api/api_exception.dart';
import 'package:drausible/src/ui/widgets/certificate_dialog.dart';
import 'package:drausible/src/ui/widgets/error_view.dart';

void main() {
  test('a proxied connection failure blames the proxy, not the server', () {
    final ErrorDetails details = describeError(const NetworkException('example.onion', isProxied: true));

    expect(details.message, 'Could not reach example.onion through the proxy');
    expect(details.hint, contains('Orbot'));
    // The hint sends the reader to the proxy host and port, so it offers a
    // way to get there.
    expect(details.canEditServer, isTrue);
  });

  test('a plain connection failure points at the URL and the phone', () {
    final ErrorDetails details = describeError(const NetworkException('plausible.example.org'));

    expect(details.message, 'Could not reach plausible.example.org');
    expect(details.hint, contains('server URL'));
    expect(details.hint, isNot(contains('Orbot')));
  });

  UntrustedCertificateException certificate({bool replacesTrusted = false}) => UntrustedCertificateException(
    host: 'box.lan',
    port: 443,
    fingerprint: 'ab' * 32,
    subject: 'CN=box.lan',
    issuer: 'CN=box.lan',
    validUntil: DateTime.utc(2027, 5, 1),
    replacesTrusted: replacesTrusted,
  );

  test('an untrusted certificate asks for its fingerprint to be checked', () {
    final ErrorDetails details = describeError(certificate());

    expect(details.message, 'box.lan has an untrusted certificate');
    expect(details.hint, contains('fingerprint'));
    // Nothing in the server's settings would make the phone trust it.
    expect(details.canEditServer, isFalse);
  });

  test('a changed certificate warns of interception', () {
    final ErrorDetails details = describeError(certificate(replacesTrusted: true));

    expect(details.message, 'The certificate of box.lan has changed');
    expect(details.hint, contains('intercepting'));
  });

  test('a certificate on a port of its own is named with the port', () {
    final UntrustedCertificateException onPort = UntrustedCertificateException(
      host: 'box.lan',
      port: 8443,
      fingerprint: 'ab' * 32,
      subject: 'CN=box.lan',
      issuer: 'CN=box.lan',
      validUntil: DateTime.utc(2027, 5, 1),
      replacesTrusted: false,
    );

    expect(describeError(onPort).message, 'box.lan:8443 has an untrusted certificate');
    final UntrustedCertificateException onIpv6 = UntrustedCertificateException(
      host: 'fd00::1',
      port: 8443,
      fingerprint: 'ab' * 32,
      subject: 'CN=box.lan',
      issuer: 'CN=box.lan',
      validUntil: DateTime.utc(2027, 5, 1),
      replacesTrusted: false,
    );
    expect(onIpv6.address, '[fd00::1]:8443');
  });

  testWidgets('the certificate error offers a review, and the dialog shows the fingerprint', (
    WidgetTester tester,
  ) async {
    UntrustedCertificateException? reviewed;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: ErrorView(
            error: certificate(),
            onRetry: () {},
            onReviewCertificate: (UntrustedCertificateException e) => reviewed = e,
          ),
        ),
      ),
    );

    await tester.tap(find.widgetWithText(TextButton, 'Review certificate'));
    expect(reviewed?.fingerprint, 'ab' * 32);
  });

  testWidgets('Trust in the dialog answers true, Cancel false', (WidgetTester tester) async {
    final List<bool> answers = <bool>[];
    await tester.pumpWidget(
      MaterialApp(
        home: Builder(
          builder: (BuildContext context) => TextButton(
            onPressed: () async => answers.add(await showCertificateDialog(context, certificate())),
            child: const Text('open'),
          ),
        ),
      ),
    );

    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();
    expect(find.text('Trust this certificate?'), findsOneWidget);
    expect(find.text(List<String>.filled(32, 'AB').join(':')), findsOneWidget);
    await tester.tap(find.widgetWithText(FilledButton, 'Trust'));
    await tester.pumpAndSettle();

    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(TextButton, 'Cancel'));
    await tester.pumpAndSettle();

    expect(answers, <bool>[true, false]);
  });

  test('a rejected key offers the server settings', () {
    final ErrorDetails details = describeError(const UnauthorizedException());

    expect(details.message, 'API key or site rejected');
    expect(details.hint, contains('revoked'));
    expect(details.canEditServer, isTrue);
  });

  test('rate limiting names the hourly allowance and the realtime pause', () {
    final ErrorDetails details = describeError(const RateLimitedException());

    expect(details.message, 'Rate limited by server');
    expect(details.hint, contains('600'));
    expect(details.hint, contains('Live visitors'));
    // Nothing in the server's settings would help with waiting.
    expect(details.canEditServer, isFalse);
  });

  test('a missing endpoint says the URL should be the Plausible host', () {
    final ErrorDetails details = describeError(const NotFoundEndpointException());

    expect(details.message, 'API endpoint not found');
    expect(details.hint, contains('dashboard page'));
    expect(details.canEditServer, isTrue);
  });

  test('an unexpected status carries the message alone', () {
    final ErrorDetails details = describeError(const ServerException(503));

    expect(details.message, 'Unexpected server response (503)');
    expect(details.hint, isNull);
  });

  test('anything that is not an ApiException falls back', () {
    final ErrorDetails details = describeError(StateError('no site with id site1'));

    expect(details.message, 'Something went wrong');
    expect(details.hint, isNull);
    expect(details.canEditServer, isFalse);
  });
}
