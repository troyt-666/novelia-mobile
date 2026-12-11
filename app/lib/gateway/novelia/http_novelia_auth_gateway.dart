import 'dart:async';
import 'dart:convert';
import 'dart:io';

import '../../core/account/account_models.dart';
import 'novelia_auth_gateway.dart';
import 'novelia_http_client.dart';

class HttpNoveliaAuthGateway implements NoveliaAuthGateway {
  HttpNoveliaAuthGateway({
    Uri? baseUri,
    HttpClient? client,
    this.appId = 'n',
    this.requestTimeout = const Duration(seconds: 15),
    this.maximumResponseBytes = 64 * 1024,
  }) : baseUri = baseUri ?? Uri.parse('https://auth.novelia.cc/api/v1/'),
       _http = NoveliaHttpClient(
         client: client,
         requestTimeout: requestTimeout,
       );

  final Uri baseUri;
  final String appId;
  final Duration requestTimeout;
  final int maximumResponseBytes;
  final NoveliaHttpClient _http;

  @override
  Future<StoredAccountSession> login({
    required String username,
    required String password,
  }) async {
    final normalizedUsername = username.trim();
    if (normalizedUsername.isEmpty || password.isEmpty) {
      throw const NoveliaAuthException(
        NoveliaAuthFailureKind.invalidCredentials,
        'Username and password are required.',
      );
    }
    final response = await _post(
      'auth/login',
      json: {
        'app': appId,
        'username': normalizedUsername,
        'password': password,
      },
      operation: _AuthOperation.login,
    );
    final cookieHeader = _mergeCookies('', response.cookies);
    if (cookieHeader.isEmpty) {
      throw const NoveliaAuthException(
        NoveliaAuthFailureKind.invalidResponse,
        'Login did not establish a refresh session.',
        diagnosticCode: 'login_missing_refresh_cookie',
      );
    }
    final bodyToken = utf8.decode(response.bytes, allowMalformed: true).trim();
    if (bodyToken.isNotEmpty) {
      try {
        decodeNoveliaAccessToken(bodyToken);
        return StoredAccountSession(
          cookieHeader: cookieHeader,
          accessToken: bodyToken,
        );
      } on FormatException {
        // Legacy auth responses return a status string and require /auth/refresh.
      }
    }
    return _refreshWithCookie(cookieHeader);
  }

  @override
  Future<StoredAccountSession> refresh(StoredAccountSession session) {
    return _refreshWithCookie(session.cookieHeader);
  }

  Future<StoredAccountSession> _refreshWithCookie(String cookieHeader) async {
    final response = await _post(
      'auth/refresh',
      query: {'app': appId},
      cookieHeader: cookieHeader,
      operation: _AuthOperation.refresh,
    );
    final accessToken = utf8.decode(response.bytes).trim();
    try {
      decodeNoveliaAccessToken(accessToken);
    } on FormatException {
      throw const NoveliaAuthException(
        NoveliaAuthFailureKind.invalidResponse,
        'Refresh returned an invalid access token.',
        diagnosticCode: 'refresh_invalid_access_token',
      );
    }
    final refreshedCookie = _mergeCookies(cookieHeader, response.cookies);
    if (refreshedCookie.isEmpty) {
      throw const NoveliaAuthException(
        NoveliaAuthFailureKind.invalidResponse,
        'Refresh removed the account session.',
        diagnosticCode: 'refresh_missing_refresh_cookie',
      );
    }
    return StoredAccountSession(
      cookieHeader: refreshedCookie,
      accessToken: accessToken,
    );
  }

  @override
  Future<void> logout(StoredAccountSession session) async {
    await _post(
      'auth/logout',
      cookieHeader: session.cookieHeader,
      accessToken: session.accessToken,
      operation: _AuthOperation.logout,
    );
  }

  void close() => _http.close();

  Future<NoveliaHttpResponse> _post(
    String relativePath, {
    Map<String, Object?>? json,
    Map<String, String>? query,
    String? cookieHeader,
    String? accessToken,
    required _AuthOperation operation,
  }) async {
    final uri = NoveliaHttpClient.resolveUri(
      baseUri,
      relativePath,
      query: query,
    );
    try {
      final response = await _http.send(
        'POST',
        uri,
        maximumResponseBytes: maximumResponseBytes,
        accept: 'text/plain, */*',
        cookieHeader: cookieHeader,
        bearerToken: accessToken,
        jsonBody: json,
        collectCookies: true,
      );
      if (response.statusCode < 200 || response.statusCode >= 300) {
        throw _statusFailure(response.statusCode, operation);
      }
      return response;
    } on NoveliaAuthException {
      rethrow;
    } on NoveliaHttpHostNotAllowedException {
      throw const NoveliaAuthException(
        NoveliaAuthFailureKind.invalidResponse,
        'The authentication host is not allowed.',
      );
    } on NoveliaHttpSizeLimitException {
      throw const NoveliaAuthException(
        NoveliaAuthFailureKind.invalidResponse,
        'Authentication response exceeded the configured size limit.',
        diagnosticCode: 'response_too_large',
      );
    } on TimeoutException {
      throw const NoveliaAuthException(
        NoveliaAuthFailureKind.timeout,
        'Authentication request timed out.',
      );
    } on SocketException {
      throw const NoveliaAuthException(
        NoveliaAuthFailureKind.network,
        'Authentication service could not be reached.',
      );
    } on TlsException {
      throw const NoveliaAuthException(
        NoveliaAuthFailureKind.network,
        'The secure authentication connection failed.',
      );
    } on HttpException {
      throw const NoveliaAuthException(
        NoveliaAuthFailureKind.network,
        'Authentication request failed.',
      );
    }
  }

  static NoveliaAuthException _statusFailure(
    int statusCode,
    _AuthOperation operation,
  ) {
    if (operation == _AuthOperation.login &&
        (statusCode == 400 ||
            statusCode == 401 ||
            statusCode == 403 ||
            statusCode == 404)) {
      return NoveliaAuthException(
        NoveliaAuthFailureKind.invalidCredentials,
        'The username or password was rejected.',
        statusCode: statusCode,
      );
    }
    if (operation != _AuthOperation.login &&
        (statusCode == 401 || statusCode == 403 || statusCode == 404)) {
      return NoveliaAuthException(
        NoveliaAuthFailureKind.sessionExpired,
        'The account session has expired.',
        statusCode: statusCode,
      );
    }
    if (statusCode >= 500) {
      return NoveliaAuthException(
        NoveliaAuthFailureKind.server,
        'The authentication service returned a server error.',
        statusCode: statusCode,
      );
    }
    return NoveliaAuthException(
      NoveliaAuthFailureKind.invalidResponse,
      'The authentication service returned an unexpected status.',
      statusCode: statusCode,
    );
  }

  static String _mergeCookies(String existingHeader, List<Cookie> updates) {
    final cookies = <String, String>{};
    for (final part in existingHeader.split(';')) {
      final separator = part.indexOf('=');
      if (separator <= 0) continue;
      final name = part.substring(0, separator).trim();
      final value = part.substring(separator + 1).trim();
      if (name.isNotEmpty && value.isNotEmpty) cookies[name] = value;
    }
    final now = DateTime.now().toUtc();
    for (final cookie in updates) {
      final expired =
          cookie.maxAge == 0 ||
          (cookie.expires != null && !cookie.expires!.toUtc().isAfter(now));
      if (expired || cookie.value.isEmpty) {
        cookies.remove(cookie.name);
      } else {
        cookies[cookie.name] = cookie.value;
      }
    }
    return cookies.entries
        .map((entry) => '${entry.key}=${entry.value}')
        .join('; ');
  }
}

enum _AuthOperation { login, refresh, logout }
