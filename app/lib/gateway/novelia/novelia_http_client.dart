import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'novelia_gateway.dart';
import 'novelia_request_policy.dart';

/// Shared strict JSON extraction helpers used across Novelia HTTP codecs.
final class NoveliaJsonReader {
  const NoveliaJsonReader._();

  static Object? decodeBytes(List<int> bytes, {required String errorMessage}) {
    try {
      return jsonDecode(utf8.decode(bytes));
    } on Object {
      throw NoveliaGatewayException(
        NoveliaGatewayFailureKind.invalidResponse,
        errorMessage,
      );
    }
  }

  static Map<String, Object?> map(Object? value, String field) {
    if (value is Map<String, Object?>) return value;
    if (value is Map) {
      return value.map((key, value) => MapEntry('$key', value));
    }
    throw NoveliaGatewayException(
      NoveliaGatewayFailureKind.invalidResponse,
      'Expected $field to be an object.',
    );
  }

  static List<Object?> list(Object? value, String field) {
    if (value is List) return value;
    throw NoveliaGatewayException(
      NoveliaGatewayFailureKind.invalidResponse,
      'Expected $field to be a list.',
    );
  }

  static String string(Object? value, String field) {
    if (value is String) return value;
    throw NoveliaGatewayException(
      NoveliaGatewayFailureKind.invalidResponse,
      'Expected $field to be text.',
    );
  }

  static String? optionalString(Object? value) {
    if (value == null) return null;
    if (value is! String) {
      throw const NoveliaGatewayException(
        NoveliaGatewayFailureKind.invalidResponse,
        'Expected an optional text field to be text.',
      );
    }
    return value.trim().isEmpty ? null : value;
  }

  static int integer(Object? value, String field) {
    if (value is int) return value;
    if (value is num && value.isFinite && value == value.roundToDouble()) {
      return value.toInt();
    }
    throw NoveliaGatewayException(
      NoveliaGatewayFailureKind.invalidResponse,
      'Expected $field to be an integer.',
    );
  }

  static int? optionalInteger(Object? value, String field) =>
      value == null ? null : integer(value, field);

  static int integerOrZero(Object? value, String field) =>
      value == null ? 0 : integer(value, field);

  static List<String> strings(Object? value, String field) => list(
    value,
    field,
  ).map((item) => string(item, field)).toList(growable: false);

  static List<String> optionalStrings(Object? value, String field) =>
      value == null ? const [] : strings(value, field);

  static DateTime? epochSeconds(Object? value, String field) {
    if (value == null) return null;
    final seconds = integer(value, field);
    return DateTime.fromMillisecondsSinceEpoch(seconds * 1000, isUtc: true);
  }

  static Uri? safeHttpsUri(Object? value) {
    final text = optionalString(value);
    if (text == null) return null;
    final uri = Uri.tryParse(text);
    return uri != null && uri.scheme == 'https' ? uri : null;
  }
}

/// Internal transport-level exception for hosts outside [noveliaAllowedHosts].
class NoveliaHttpHostNotAllowedException implements Exception {
  const NoveliaHttpHostNotAllowedException();
}

/// Internal transport-level exception when a response exceeds byte limits.
class NoveliaHttpSizeLimitException implements Exception {
  const NoveliaHttpSizeLimitException();
}

/// Buffered HTTP response returned by [NoveliaHttpClient.send].
class NoveliaHttpResponse {
  const NoveliaHttpResponse({
    required this.statusCode,
    required this.bytes,
    this.cookies = const [],
  });

  final int statusCode;
  final Uint8List bytes;
  final List<Cookie> cookies;
}

/// Shared low-level HTTP transport for Novelia gateways.
///
/// Centralizes host validation, connection pooling, total request deadlines,
/// request abortion on timeout, upfront `Content-Length` / streaming byte caps,
/// `BytesBuilder(copy: false)` buffering, 401 refresh retries, and error mapping.
class NoveliaHttpClient {
  NoveliaHttpClient({
    HttpClient? client,
    required this.requestTimeout,
  }) : _client = client ?? HttpClient(),
       _ownsClient = client == null {
    if (_ownsClient) {
      _client.connectionTimeout = requestTimeout;
    }
  }

  final Duration requestTimeout;
  final HttpClient _client;
  final bool _ownsClient;

  void close() {
    if (_ownsClient) _client.close(force: true);
  }

  static Uri resolveUri(
    Uri baseUri,
    String relativePath, {
    Map<String, String>? query,
  }) {
    final resolved = baseUri.resolve(relativePath);
    return query == null ? resolved : resolved.replace(queryParameters: query);
  }

  static String encodeSegment(String value, {bool requireNonEmpty = false}) {
    if (requireNonEmpty && value.trim().isEmpty) {
      throw ArgumentError.value(value, 'identifier');
    }
    return Uri.encodeComponent(value);
  }

  /// Sends a single HTTP request and buffers the full response body up to
  /// [maximumResponseBytes].
  Future<NoveliaHttpResponse> send(
    String method,
    Uri uri, {
    required int maximumResponseBytes,
    String accept = 'application/json',
    String? bearerToken,
    String? cookieHeader,
    Map<String, Object?>? jsonBody,
    String? textBody,
    void Function(int bytesReceived, int? totalBytes)? onReceiveProgress,
    bool collectCookies = false,
  }) async {
    if (!isAllowedNoveliaRequestUri(uri)) {
      throw const NoveliaHttpHostNotAllowedException();
    }
    final deadline = DateTime.now().add(requestTimeout);
    Duration remaining() {
      final left = deadline.difference(DateTime.now());
      if (left <= Duration.zero) {
        throw TimeoutException('The service request timed out.');
      }
      return left;
    }

    HttpClientRequest? request;
    try {
      final openFuture = switch (method) {
        'GET' => _client.getUrl(uri),
        'POST' => _client.postUrl(uri),
        _ => _client.openUrl(method, uri),
      };
      request = await openFuture.timeout(remaining());
      pinNoveliaHttpRequest(request);
      request.headers.set(HttpHeaders.acceptHeader, accept);
      if (cookieHeader != null && cookieHeader.trim().isNotEmpty) {
        request.headers.set(HttpHeaders.cookieHeader, cookieHeader);
      }
      if (bearerToken != null && bearerToken.trim().isNotEmpty) {
        request.headers.set(
          HttpHeaders.authorizationHeader,
          'Bearer $bearerToken',
        );
      }
      if (jsonBody != null) {
        // Novelia's auth/account endpoints expect plain `application/json`
        // without a `; charset=utf-8` parameter.
        request.headers.set(HttpHeaders.contentTypeHeader, 'application/json');
        request.add(utf8.encode(jsonEncode(jsonBody)));
      } else if (textBody != null) {
        request.add(utf8.encode(textBody));
      }

      final response = await request.close().timeout(remaining());
      final advertisedLength = response.contentLength;
      final totalBytes = advertisedLength >= 0 ? advertisedLength : null;
      if (totalBytes != null && totalBytes > maximumResponseBytes) {
        await response.drain<void>();
        throw const NoveliaHttpSizeLimitException();
      }
      final builder = BytesBuilder(copy: false);
      await for (final chunk in response.timeout(remaining())) {
        if (builder.length + chunk.length > maximumResponseBytes) {
          throw const NoveliaHttpSizeLimitException();
        }
        builder.add(chunk);
        onReceiveProgress?.call(builder.length, totalBytes);
      }
      return NoveliaHttpResponse(
        statusCode: response.statusCode,
        bytes: builder.takeBytes(),
        cookies: collectCookies
            ? List<Cookie>.unmodifiable(response.cookies)
            : const [],
      );
    } on TimeoutException {
      request?.abort();
      rethrow;
    }
  }

  /// Opens a streaming HTTP GET response with optional cancellation support.
  Future<HttpClientResponse> openStreamingGet(
    Uri uri, {
    required String accept,
    String? bearerToken,
    bool Function()? isCancelled,
    void Function()? throwIfCancelled,
    VoidCallback Function(VoidCallback listener)? addCancellationListener,
    Object? cancellationError,
  }) async {
    if (!isAllowedNoveliaRequestUri(uri)) {
      throw const NoveliaHttpHostNotAllowedException();
    }
    throwIfCancelled?.call();
    final request = await _client.getUrl(uri).timeout(requestTimeout);
    if (isCancelled?.call() == true) {
      request.abort(cancellationError);
      throwIfCancelled?.call();
    }
    pinNoveliaHttpRequest(request);
    request.headers.set(HttpHeaders.acceptHeader, accept);
    if (bearerToken != null && bearerToken.trim().isNotEmpty) {
      request.headers.set(
        HttpHeaders.authorizationHeader,
        'Bearer $bearerToken',
      );
    }
    final removeListener = addCancellationListener?.call(
      () => request.abort(cancellationError),
    );
    try {
      return await request.close().timeout(requestTimeout);
    } on TimeoutException {
      request.abort();
      rethrow;
    } finally {
      removeListener?.call();
    }
  }

  /// Reads a streaming [HttpClientResponse] into memory with byte limit,
  /// progress callbacks, and cancellation support.
  Future<Uint8List> readStreamingBytes(
    HttpClientResponse response, {
    required int maximumBytes,
    void Function(int bytesReceived, int? totalBytes)? onReceiveProgress,
    void Function()? throwIfCancelled,
    VoidCallback Function(VoidCallback listener)? addCancellationListener,
    Object? cancellationError,
  }) async {
    throwIfCancelled?.call();
    final advertisedLength = response.contentLength;
    if (advertisedLength > maximumBytes) {
      await response.drain<void>();
      throw const NoveliaHttpSizeLimitException();
    }
    final builder = BytesBuilder(copy: false);
    final completion = Completer<Uint8List>();
    var count = 0;
    late final StreamSubscription<List<int>> subscription;

    void fail(Object error, [StackTrace? stackTrace]) {
      if (!completion.isCompleted) {
        completion.completeError(error, stackTrace ?? StackTrace.current);
      }
    }

    subscription = response
        .timeout(requestTimeout)
        .listen(
          (chunk) {
            count += chunk.length;
            if (count > maximumBytes) {
              fail(const NoveliaHttpSizeLimitException());
              unawaited(subscription.cancel());
              return;
            }
            builder.add(chunk);
            onReceiveProgress?.call(
              count,
              advertisedLength >= 0 ? advertisedLength : null,
            );
          },
          onError: (Object error, StackTrace stackTrace) =>
              fail(error, stackTrace),
          onDone: () {
            if (!completion.isCompleted) {
              completion.complete(builder.takeBytes());
            }
          },
          cancelOnError: true,
        );
    final removeListener = addCancellationListener?.call(() {
      unawaited(subscription.cancel());
      if (cancellationError != null) fail(cancellationError);
    });
    try {
      return await completion.future;
    } finally {
      removeListener?.call();
    }
  }

  /// Executes a buffered request with optional/required Bearer authentication,
  /// single-flight 401 refresh retry, optional anonymous fallback, and
  /// [NoveliaGatewayException] error mapping.
  Future<NoveliaHttpResponse> sendGatewayRequest(
    String method,
    Uri uri, {
    required int maximumResponseBytes,
    NoveliaAccessTokenProvider? accessTokenProvider,
    bool requireAuth = false,
    bool retryAfterRefresh = true,
    bool allowAnonymousFallback = false,
    String accept = 'application/json',
    Map<String, Object?>? jsonBody,
    String? textBody,
    void Function(int bytesReceived, int? totalBytes)? onReceiveProgress,
    String serviceName = 'service',
    NoveliaGatewayException Function(int statusCode)? statusFailureBuilder,
  }) {
    return guardGatewayErrors(() async {
      final token = await accessTokenProvider?.call(forceRefresh: false);
      final hasToken = token != null && token.trim().isNotEmpty;
      if (requireAuth && !hasToken) {
        throw const NoveliaGatewayException(
          NoveliaGatewayFailureKind.authenticationRequired,
          'A Reader Account is required.',
        );
      }
      var exchange = await send(
        method,
        uri,
        maximumResponseBytes: maximumResponseBytes,
        accept: accept,
        bearerToken: hasToken ? token : null,
        jsonBody: jsonBody,
        textBody: textBody,
        onReceiveProgress: onReceiveProgress,
      );
      if (exchange.statusCode == HttpStatus.unauthorized &&
          hasToken &&
          retryAfterRefresh &&
          accessTokenProvider != null) {
        final refreshed = await accessTokenProvider(forceRefresh: true);
        if (refreshed != null && refreshed.trim().isNotEmpty) {
          exchange = await send(
            method,
            uri,
            maximumResponseBytes: maximumResponseBytes,
            accept: accept,
            bearerToken: refreshed,
            jsonBody: jsonBody,
            textBody: textBody,
            onReceiveProgress: onReceiveProgress,
          );
        } else if (allowAnonymousFallback) {
          exchange = await send(
            method,
            uri,
            maximumResponseBytes: maximumResponseBytes,
            accept: accept,
            bearerToken: null,
            jsonBody: jsonBody,
            textBody: textBody,
            onReceiveProgress: onReceiveProgress,
          );
        }
      }
      if (exchange.statusCode == HttpStatus.unauthorized &&
          allowAnonymousFallback &&
          hasToken) {
        exchange = await send(
          method,
          uri,
          maximumResponseBytes: maximumResponseBytes,
          accept: accept,
          bearerToken: null,
          jsonBody: jsonBody,
          textBody: textBody,
          onReceiveProgress: onReceiveProgress,
        );
      }
      if (exchange.statusCode < 200 || exchange.statusCode >= 300) {
        throw (statusFailureBuilder ??
            (code) => gatewayStatusFailure(code, serviceName: serviceName))(
          exchange.statusCode,
        );
      }
      return exchange;
    }, serviceName: serviceName);
  }

  /// Maps transport exceptions into [NoveliaGatewayException].
  static Future<T> guardGatewayErrors<T>(
    Future<T> Function() action, {
    String serviceName = 'service',
  }) async {
    try {
      return await action();
    } on NoveliaGatewayException {
      rethrow;
    } on NoveliaHttpHostNotAllowedException {
      throw NoveliaGatewayException(
        NoveliaGatewayFailureKind.invalidResponse,
        'The $serviceName host is not allowed.',
      );
    } on NoveliaHttpSizeLimitException {
      throw NoveliaGatewayException(
        NoveliaGatewayFailureKind.invalidResponse,
        'The $serviceName response exceeded the configured size limit.',
      );
    } on TimeoutException {
      throw NoveliaGatewayException(
        NoveliaGatewayFailureKind.timeout,
        'The $serviceName request timed out.',
      );
    } on SocketException {
      throw NoveliaGatewayException(
        NoveliaGatewayFailureKind.network,
        'The $serviceName could not be reached.',
      );
    } on TlsException {
      throw NoveliaGatewayException(
        NoveliaGatewayFailureKind.network,
        'The secure $serviceName connection failed.',
      );
    } on HttpException {
      throw NoveliaGatewayException(
        NoveliaGatewayFailureKind.network,
        'The $serviceName request failed.',
      );
    }
  }

  static NoveliaGatewayException gatewayStatusFailure(
    int statusCode, {
    String serviceName = 'service',
  }) {
    return switch (statusCode) {
      401 => const NoveliaGatewayException(
        NoveliaGatewayFailureKind.authenticationRequired,
        'This service operation requires a Reader Account.',
        statusCode: 401,
      ),
      403 => const NoveliaGatewayException(
        NoveliaGatewayFailureKind.forbidden,
        'The service refused this operation.',
        statusCode: 403,
      ),
      404 => const NoveliaGatewayException(
        NoveliaGatewayFailureKind.notFound,
        'The requested content was not found.',
        statusCode: 404,
      ),
      >= 500 => NoveliaGatewayException(
        NoveliaGatewayFailureKind.server,
        'The $serviceName returned a server error.',
        statusCode: statusCode,
      ),
      _ => NoveliaGatewayException(
        NoveliaGatewayFailureKind.invalidResponse,
        'The $serviceName returned HTTP $statusCode.',
        statusCode: statusCode,
      ),
    };
  }
}

typedef VoidCallback = void Function();
