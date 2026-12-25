import 'dart:convert';
import 'dart:io';

/// Shared bits of every request to the RateHelper Cloudflare Worker.
///
/// The Worker accepts requests without [clientHeader] so older builds keep
/// working, but sending it lets a future Worker require it and reject
/// browser-driven cross-site posts outright.
abstract final class WorkerHttp {
  static const String clientHeader = 'X-RateHelper-Client';
  static const String clientValue = 'app';

  /// Accept JSON and identify the app on [request].
  static void tag(HttpClientRequest request) {
    request.headers.set(HttpHeaders.acceptHeader, 'application/json');
    request.headers.set(clientHeader, clientValue);
  }

  /// Reads [response] as UTF-8, throwing [HttpException] past [maxBytes] or
  /// when no chunk arrives within [timeout].
  static Future<String> readCapped(
    HttpClientResponse response, {
    required int maxBytes,
    required Duration timeout,
  }) async {
    final bytes = <int>[];
    await for (final chunk in response.timeout(timeout)) {
      if (bytes.length + chunk.length > maxBytes) {
        throw const HttpException('Response too large');
      }
      bytes.addAll(chunk);
    }
    return utf8.decode(bytes, allowMalformed: true);
  }
}
