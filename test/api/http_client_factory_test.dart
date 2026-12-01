import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;

import 'package:drausible/src/api/api_exception.dart';
import 'package:drausible/src/api/http_client_factory.dart';
import 'package:drausible/src/models/server.dart';

// Real TLS servers on loopback with freshly made certificates, since what's
// under test is what dart:io does with them.
void main() {
  late Directory dir;
  late HttpServer server;
  late HttpServer chained;
  late HttpServer elsewhere;
  late String fingerprint;
  late String leafFingerprint;
  late String caFingerprint;
  late Uri url;
  late Uri chainedUrl;

  Future<void> openssl(List<String> args) async {
    final ProcessResult result = await Process.run('openssl', args, workingDirectory: dir.path);
    expect(result.exitCode, 0, reason: '${result.stderr}');
  }

  Future<String> fingerprintOf(String pem) async {
    final ProcessResult printed = await Process.run('openssl', <String>[
      'x509', '-in', pem, '-noout', '-fingerprint', '-sha256', //
    ], workingDirectory: dir.path);
    return (printed.stdout as String).trim().split('=').last.replaceAll(':', '').toLowerCase();
  }

  Future<void> selfSigned(String name, String subject) => openssl(<String>[
    'req', '-x509', '-newkey', 'ec', '-pkeyopt', 'ec_paramgen_curve:prime256v1', '-nodes', //
    '-keyout', '$name.key', '-out', '$name.pem', '-days', '2', '-subj', subject,
    '-addext', 'subjectAltName=DNS:localhost',
  ]);

  Future<HttpServer> serve(String chain, String key, {Uri? redirectTo}) async {
    final SecurityContext context = SecurityContext()
      ..useCertificateChain('${dir.path}/$chain')
      ..usePrivateKey('${dir.path}/$key');
    final HttpServer server = await HttpServer.bindSecure(InternetAddress.loopbackIPv4, 0, context);
    server.listen((HttpRequest request) {
      if (request.uri.path == '/away' && redirectTo != null) {
        request.response.redirect(redirectTo);
        return;
      }
      request.response
        ..write('ok')
        ..close();
    });
    return server;
  }

  setUpAll(() async {
    dir = await Directory.systemTemp.createTemp('drausible_tls_');

    // A self-signed certificate, as most home servers have.
    await selfSigned('self', '/CN=box.lan');
    fingerprint = await fingerprintOf('self.pem');

    // The same certificate on another port, where a redirect leads. Trust in
    // it was given for the first port only.
    elsewhere = await serve('self.pem', 'self.key');

    // Same host, another port: the port alone has to make it somewhere else.
    server = await serve('self.pem', 'self.key', redirectTo: Uri.parse('https://localhost:${elsewhere.port}/'));
    url = Uri.parse('https://localhost:${server.port}/');

    // A home-made CA, and a certificate it signed, sent together.
    await selfSigned('ca', '/CN=Home CA');
    await openssl(<String>[
      'req', '-new', '-newkey', 'ec', '-pkeyopt', 'ec_paramgen_curve:prime256v1', '-nodes', //
      '-keyout', 'leaf.key', '-out', 'leaf.csr', '-subj', '/CN=nas.lan',
    ]);
    await File('${dir.path}/leaf.ext').writeAsString('subjectAltName=DNS:localhost\n');
    await openssl(<String>[
      'x509', '-req', '-in', 'leaf.csr', '-CA', 'ca.pem', '-CAkey', 'ca.key', '-CAcreateserial', //
      '-out', 'leaf.pem', '-days', '2', '-extfile', 'leaf.ext',
    ]);
    await File('${dir.path}/chain.pem').writeAsString(
      await File('${dir.path}/leaf.pem').readAsString() + await File('${dir.path}/ca.pem').readAsString(),
    );
    leafFingerprint = await fingerprintOf('leaf.pem');
    caFingerprint = await fingerprintOf('ca.pem');
    chained = await serve('chain.pem', 'leaf.key');
    chainedUrl = Uri.parse('https://localhost:${chained.port}/');
  });

  tearDownAll(() async {
    await server.close(force: true);
    await chained.close(force: true);
    await elsewhere.close(force: true);
    await dir.delete(recursive: true);
  });

  test('a self-signed certificate comes back as untrusted, with its fingerprint', () async {
    final http.Client client = buildClientFor(url, null);
    addTearDown(client.close);

    await expectLater(
      client.get(url),
      throwsA(
        isA<UntrustedCertificateException>()
            .having((UntrustedCertificateException e) => e.fingerprint, 'fingerprint', fingerprint)
            .having((UntrustedCertificateException e) => e.host, 'host', 'localhost')
            .having((UntrustedCertificateException e) => e.subject, 'subject', contains('box.lan'))
            .having((UntrustedCertificateException e) => e.replacesTrusted, 'replacesTrusted', isFalse),
      ),
    );
  });

  test('the trusted certificate goes through', () async {
    final http.Client client = buildClientFor(url, null, trustedCert: fingerprint);
    addTearDown(client.close);

    final http.Response response = await client.get(url);

    expect(response.body, 'ok');
  });

  test('reached by IP, where the name on the certificate does not match, it is untrusted until trusted', () async {
    final Uri byIp = url.replace(host: '127.0.0.1');
    final http.Client untrusting = buildClientFor(byIp, null);
    final http.Client trusting = buildClientFor(byIp, null, trustedCert: fingerprint);
    addTearDown(untrusting.close);
    addTearDown(trusting.close);

    await expectLater(untrusting.get(byIp), throwsA(isA<UntrustedCertificateException>()));
    expect((await trusting.get(byIp)).body, 'ok');
  });

  test('a different certificate than the trusted one is reported as a change', () async {
    final http.Client client = buildClientFor(url, null, trustedCert: 'ab' * 32);
    addTearDown(client.close);

    await expectLater(
      client.get(url),
      throwsA(
        isA<UntrustedCertificateException>()
            .having((UntrustedCertificateException e) => e.fingerprint, 'fingerprint', fingerprint)
            .having((UntrustedCertificateException e) => e.replacesTrusted, 'replacesTrusted', isTrue),
      ),
    );
  });

  group('a certificate signed by a home-made CA', () {
    test('is offered as the server\'s own certificate, not the CA\'s', () async {
      final http.Client client = buildClientFor(chainedUrl, null);
      addTearDown(client.close);

      await expectLater(
        client.get(chainedUrl),
        throwsA(
          isA<UntrustedCertificateException>()
              .having((UntrustedCertificateException e) => e.fingerprint, 'fingerprint', leafFingerprint)
              .having((UntrustedCertificateException e) => e.subject, 'subject', contains('nas.lan')),
        ),
      );
    });

    test('goes through once trusted', () async {
      final http.Client client = buildClientFor(chainedUrl, null, trustedCert: leafFingerprint);
      addTearDown(client.close);

      expect((await client.get(chainedUrl)).body, 'ok');
    });

    test('is not let through by trusting the CA', () async {
      final http.Client client = buildClientFor(chainedUrl, null, trustedCert: caFingerprint);
      addTearDown(client.close);

      await expectLater(client.get(chainedUrl), throwsA(isA<UntrustedCertificateException>()));
    });
  });

  test('an explicit port 0 means the default port, as HttpClient reads it', () {
    expect(effectivePort(Uri.parse('https://box.lan:0/')), 443);
    expect(effectivePort(Uri.parse('http://box.lan:0/')), 80);
    expect(effectivePort(Uri.parse('https://box.lan:8443/')), 8443);
    expect(effectivePort(Uri.parse('https://box.lan/')), 443);
  });

  test('a port out of range, as a backup could carry, is refused before connecting', () async {
    for (final String port in <String>['65979', '-1']) {
      final Uri outOfRange = Uri.parse('https://localhost:$port/');
      final http.Client client = buildClientFor(outOfRange, null);
      addTearDown(client.close);

      await expectLater(client.get(outOfRange), throwsA(isA<ArgumentError>()), reason: port);
    }
  });

  test('a scheme other than http or https is refused before connecting', () async {
    final Uri wss = url.replace(scheme: 'wss');
    final http.Client client = buildClientFor(wss, null);
    addTearDown(client.close);

    await expectLater(client.get(wss), throwsA(isA<ArgumentError>()));
  });

  test('a redirect elsewhere, even just another port, gets normal checking and no offer to trust it', () async {
    final http.Client client = buildClientFor(url, null, trustedCert: fingerprint);
    addTearDown(client.close);

    await expectLater(
      client.get(url.replace(path: '/away')),
      throwsA(isA<HandshakeException>().having((HandshakeException e) => e.message, 'message', contains('localhost'))),
    );
  });

  test('a server stored on http is not offered trust for https on the same host and port', () async {
    // Pinned, as a stale record might be, on an http address that differs from
    // the https one only in its scheme.
    final http.Client client = buildClientFor(url.replace(scheme: 'http'), null, trustedCert: fingerprint);
    addTearDown(client.close);

    await expectLater(client.get(url), throwsA(isA<HandshakeException>()));
  });

  group('through a SOCKS5 proxy, where the proxy package does the handshake', () {
    late ServerSocket relay;
    late ProxyConfig proxy;
    final List<String> asked = <String>[];

    setUpAll(() async {
      relay = await _socksRelayTo(server.port, asked);
      proxy = ProxyConfig(host: '127.0.0.1', port: relay.port);
    });

    setUp(asked.clear);

    tearDownAll(() => relay.close());

    test('a self-signed certificate is still refused and reported', () async {
      final http.Client client = buildClientFor(url, proxy);
      addTearDown(client.close);

      await expectLater(
        client.get(url),
        throwsA(
          isA<UntrustedCertificateException>().having(
            (UntrustedCertificateException e) => e.fingerprint,
            'fingerprint',
            fingerprint,
          ),
        ),
      );
      expect(asked, <String>['localhost:${server.port}']);
    });

    test('the trusted certificate goes through', () async {
      final http.Client client = buildClientFor(url, proxy, trustedCert: fingerprint);
      addTearDown(client.close);

      expect((await client.get(url)).body, 'ok');
      expect(asked, <String>['localhost:${server.port}']);
    });
  });
}

/// Just enough SOCKS5 to stand in for Orbot: no auth, CONNECT, and every
/// connection goes to [port] on loopback. What each one asked for, as
/// host:port, lands in [asked].
Future<ServerSocket> _socksRelayTo(int port, List<String> asked) async {
  final ServerSocket relay = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
  relay.listen((Socket client) async {
    final List<int> buffer = <int>[];
    Socket? upstream;
    var stage = 0;
    client.listen(
      (List<int> data) async {
        if (upstream != null) {
          upstream!.add(data);
          return;
        }
        buffer.addAll(data);
        if (stage == 0 && buffer.length >= 2 && buffer.length >= 2 + buffer[1]) {
          buffer.removeRange(0, 2 + buffer[1]);
          client.add(<int>[5, 0]);
          stage = 1;
        }
        if (stage == 1 && buffer.length >= 5) {
          final int addressLength = switch (buffer[3]) {
            1 => 4,
            4 => 16,
            _ => 1 + buffer[4],
          };
          if (buffer.length < 4 + addressLength + 2) return;
          final List<int> address = buffer.sublist(4, 4 + addressLength);
          final String host = switch (buffer[3]) {
            3 => String.fromCharCodes(address.skip(1)),
            _ => InternetAddress.fromRawAddress(Uint8List.fromList(address)).address,
          };
          asked.add('$host:${buffer[4 + addressLength] << 8 | buffer[5 + addressLength]}');
          final List<int> rest = buffer.sublist(4 + addressLength + 2);
          buffer.clear();
          stage = 2;
          final Socket target = await Socket.connect(InternetAddress.loopbackIPv4, port);
          upstream = target;
          target.listen(client.add, onDone: client.destroy, onError: (_) => client.destroy());
          client.add(<int>[5, 0, 0, 1, 0, 0, 0, 0, 0, 0]);
          if (rest.isNotEmpty) target.add(rest);
        }
      },
      onDone: () => upstream?.destroy(),
      onError: (_) => upstream?.destroy(),
    );
  });
  return relay;
}
