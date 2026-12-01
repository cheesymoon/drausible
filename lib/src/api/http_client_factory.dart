// Builds an http.Client for a server, routed through its SOCKS5 proxy (e.g.
// Tor) when configured, and letting through the one certificate the user
// trusted for it.

import 'dart:async';
import 'dart:io';

import 'package:cryptography/dart.dart';
import 'package:http/http.dart' as http;
import 'package:http/io_client.dart';
import 'package:socks5_proxy/socks_client.dart';

import '../models/server.dart';
import 'api_exception.dart';
import 'api_http.dart';

/// The TLS handshake happens here and not inside HttpClient. That way the
/// server's own certificate gets judged, after the handshake and before any
/// request goes out. HttpClient's badCertificateCallback only runs when normal
/// checking fails, and it hands over whichever certificate in the chain
/// failed, which may be a CA's.
http.Client buildClientFor(Uri baseUrl, ProxyConfig? proxy, {String? trustedCert}) {
  final Duration timeout = requestTimeout(isProxied: proxy != null);
  final HttpClient httpClient = HttpClient()
    ..connectionTimeout = timeout
    // The factory below makes every connection itself. An environment proxy
    // picked up here would never be dialled, yet its headers would still go
    // out to the server.
    ..findProxy = (Uri uri) => 'DIRECT';

  List<ProxySettings>? proxies;
  if (proxy != null) {
    // ProxySettings wants an InternetAddress, not a hostname; the UI
    // validates the proxy host is an IP before it ever reaches here.
    final InternetAddress? address = InternetAddress.tryParse(proxy.host);
    if (address == null) {
      throw ArgumentError('Proxy host must be an IP address, got "${proxy.host}"');
    }
    proxies = <ProxySettings>[ProxySettings(address, proxy.port)];
  }

  httpClient.connectionFactory = (Uri requested, String? proxyHost, int? proxyPort) async {
    final Uri uri = requested.replace(port: effectivePort(requested));
    // The same host name the socks5_proxy package itself sends.
    final InternetAddress socksTarget = InternetAddress(uri.host, type: InternetAddressType.unix);

    // HttpClient refuses other schemes, but not once a factory is in place.
    // A backup carrying wss://… would then go out as plain text.
    if (uri.scheme != 'http' && uri.scheme != 'https') {
      throw ArgumentError('Unsupported scheme "${uri.scheme}" in $uri');
    }
    // A SOCKS proxy only carries 16 bits of port and would wrap a bigger one
    // around to somewhere else.
    if (uri.port < 1 || uri.port > 65535) throw ArgumentError('Port out of range in $uri');

    if (uri.scheme == 'http') {
      final Future<Socket> socket = proxies == null
          ? Socket.connect(uri.host, uri.port, timeout: timeout)
          : _withTimeout(SocksTCPClient.connect(proxies, socksTarget, uri.port), timeout);
      return ConnectionTask.fromSocket(socket, () => _destroyWhenConnected(socket));
    }

    Future<SecureSocket> handshake(bool Function(X509Certificate certificate) onBadCertificate) async {
      if (proxies == null) {
        return SecureSocket.connect(uri.host, uri.port, timeout: timeout, onBadCertificate: onBadCertificate);
      }
      final socks = await SocksTCPClient.connect(proxies, socksTarget, uri.port);
      return socks.secure(uri.host, onBadCertificate: onBadCertificate);
    }

    // Trust is given to one certificate for the server's own https address. A
    // redirect to anywhere else, or from a server stored on plain http, gets
    // the phone's normal checking only.
    final bool isServer = baseUrl.scheme == 'https' && uri.host == baseUrl.host && uri.port == effectivePort(baseUrl);
    final Future<SecureSocket> socket = _withTimeout(
      _checked(handshake, uri, isServer ? trustedCert : null, offerTrust: isServer),
      timeout,
    );
    return ConnectionTask.fromSocket(socket, () => _destroyWhenConnected(socket));
  };

  return IOClient(httpClient);
}

/// Gives up on a connection that stalls (a server that accepts and then never
/// finishes the handshake, a SOCKS hop that hangs), and closes it should it
/// still arrive after all.
Future<S> _withTimeout<S extends Socket>(Future<S> connecting, Duration timeout) {
  return connecting.timeout(
    timeout,
    onTimeout: () {
      _destroyWhenConnected(connecting);
      throw TimeoutException('No connection within $timeout', timeout);
    },
  );
}

/// Closes a cancelled connection if it turns up later. If it never does there
/// is nothing to close, and the request has already been told it failed.
void _destroyWhenConnected(Future<Socket> socket) {
  socket.then((Socket connected) => connected.destroy(), onError: (Object _) {}).ignore();
}

Future<SecureSocket> _checked(
  Future<SecureSocket> Function(bool Function(X509Certificate certificate) onBadCertificate) handshake,
  Uri uri,
  String? trustedCert, {
  required bool offerTrust,
}) async {
  // The handshake accepts every certificate and notes what was wrong with it.
  // The decision comes afterwards, before any of the request is written.
  bool phoneTrusts = true;
  final SecureSocket socket = await handshake((X509Certificate certificate) {
    phoneTrusts = false;
    return true;
  });

  final X509Certificate? certificate = socket.peerCertificate;
  final String? fingerprint = certificate == null ? null : certificateFingerprint(certificate);
  // Once a certificate is trusted no other one gets in, not even one the phone
  // would accept. The dialog told the user as much.
  final bool accepted = trustedCert != null ? fingerprint == trustedCert : phoneTrusts;
  if (accepted) return socket;

  socket.destroy();
  if (certificate == null || fingerprint == null || !offerTrust) {
    throw HandshakeException('Certificate of ${uri.host} not trusted');
  }
  throw UntrustedCertificateException(
    host: uri.host,
    port: uri.port,
    fingerprint: fingerprint,
    subject: certificate.subject,
    issuer: certificate.issuer,
    validUntil: certificate.endValidity,
    replacesTrusted: trustedCert != null,
  );
}

/// The port a connection to [url] goes to. An explicit `:0` means the
/// scheme's default, as HttpClient has always read it.
int effectivePort(Uri url) => url.port != 0 ? url.port : (url.scheme == 'https' ? 443 : 80);

/// Lowercase hex SHA-256 of the certificate's DER bytes, the same value
/// `openssl x509 -fingerprint -sha256` prints, without the colons.
String certificateFingerprint(X509Certificate certificate) {
  final List<int> digest = const DartSha256().hashSync(certificate.der).bytes;
  return digest.map((int byte) => byte.toRadixString(16).padLeft(2, '0')).join();
}
