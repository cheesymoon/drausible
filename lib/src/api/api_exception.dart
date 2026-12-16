// Typed errors from the Plausible Stats API. Callers branch on the concrete
// type rather than parsing messages.

abstract class ApiException implements Exception {
  const ApiException();

  String get message;

  @override
  String toString() => message;
}

/// Connection never completed: DNS/refused/timeout/TLS handshake failures,
/// or (when proxied) the SOCKS hop itself.
class NetworkException extends ApiException {
  const NetworkException(this.host, {this.isProxied = false});

  final String host;
  final bool isProxied;

  @override
  String get message => isProxied ? 'Could not reach $host through the proxy' : 'Could not reach $host';
}

/// The TLS handshake failed on a certificate the phone doesn't trust, and it
/// isn't the one the user trusted for this server either.
class UntrustedCertificateException extends ApiException {
  const UntrustedCertificateException({
    required this.host,
    required this.port,
    required this.fingerprint,
    required this.subject,
    required this.issuer,
    required this.validUntil,
    required this.replacesTrusted,
  });

  final String host;
  final int port;

  /// The host, plus the port unless it's 443, so two servers on one machine
  /// don't look the same.
  String get address {
    // Uri.host drops the brackets around an IPv6 literal.
    final String shown = host.contains(':') ? '[$host]' : host;
    return port == 443 ? shown : '$shown:$port';
  }

  /// SHA-256 of the certificate, lowercase hex, as stored on the server once
  /// trusted.
  final String fingerprint;
  final String subject;
  final String issuer;
  final DateTime validUntil;

  /// True when the user had already trusted a different certificate for this
  /// server.
  final bool replacesTrusted;

  @override
  String get message =>
      replacesTrusted ? 'The certificate of $address has changed' : '$address has an untrusted certificate';
}

class UnauthorizedException extends ApiException {
  const UnauthorizedException();

  @override
  String get message => 'API key or site rejected';
}

class RateLimitedException extends ApiException {
  const RateLimitedException();

  @override
  String get message => 'Rate limited by server';
}

/// 404 on the API route itself (not a 404 the app expected). Signals the
/// server doesn't speak this API version, driving v1 fallback probing.
class NotFoundEndpointException extends ApiException {
  const NotFoundEndpointException();

  @override
  String get message => 'API endpoint not found';
}

/// The server turned a breakdown down, or has nothing to answer it with. Older
/// servers lack the newer reports, and one without a city database has no
/// regions or cities.
class UnsupportedReportException extends ApiException {
  const UnsupportedReportException();

  @override
  String get message => 'This server doesn\'t have this report';
}

/// Any other non-2xx status, or a 2xx response whose body wasn't the JSON
/// shape expected.
class ServerException extends ApiException {
  const ServerException(this.statusCode);

  final int statusCode;

  @override
  String get message => 'Unexpected server response ($statusCode)';
}

/// Throws the [ApiException] matching a non-2xx status code. Does nothing
/// for a 2xx status, so callers still need to parse the body themselves.
void throwForStatusCode(int statusCode) {
  switch (statusCode) {
    case 401:
    case 403:
      throw const UnauthorizedException();
    case 404:
      throw const NotFoundEndpointException();
    case 429:
      throw const RateLimitedException();
  }
  if (statusCode < 200 || statusCode >= 300) {
    throw ServerException(statusCode);
  }
}
