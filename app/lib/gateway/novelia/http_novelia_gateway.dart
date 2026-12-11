import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'novelia_gateway.dart';
import 'novelia_request_policy.dart';

class NoveliaJsonCodec {
  const NoveliaJsonCodec();

  NoveliaPage<NoveliaNovelOutline> decodeNovelPage(
    Object? json, {
    String? assumedFavoriteFolderId,
  }) {
    final root = _map(json, 'catalog page');
    return NoveliaPage(
      items: _list(root['items'], 'catalog items')
          .map(
            (item) => _decodeNovelOutline(
              _map(item, 'catalog item'),
              assumedFavoriteFolderId: assumedFavoriteFolderId,
            ),
          )
          .toList(growable: false),
      pageCount: _integer(root['pageNumber'], 'pageNumber'),
    );
  }

  NoveliaNovelDetails decodeNovel(NoveliaNovelKey key, Object? json) {
    final root = _map(json, 'novel');
    return NoveliaNovelDetails(
      key: key,
      japaneseTitle: _string(root['titleJp'], 'titleJp'),
      chineseTitle: _optionalString(root['titleZh']),
      authors: _list(root['authors'], 'authors')
          .map((author) {
            final value = _map(author, 'author');
            return NoveliaAuthor(name: _string(value['name'], 'author.name'));
          })
          .toList(growable: false),
      publicationType: _optionalString(root['type']),
      attentions: _strings(root['attentions'], 'attentions'),
      keywords: _strings(root['keywords'], 'keywords'),
      points: _optionalInteger(root['points'], 'points'),
      totalCharacters: _optionalInteger(
        root['totalCharacters'],
        'totalCharacters',
      ),
      japaneseIntroduction: _string(root['introductionJp'], 'introductionJp'),
      chineseIntroduction: _optionalString(root['introductionZh']),
      toc: _list(root['toc'], 'toc')
          .map((entry) {
            final value = _map(entry, 'toc item');
            return NoveliaTocEntry(
              japaneseTitle: _string(value['titleJp'], 'toc.titleJp'),
              chineseTitle: _optionalString(value['titleZh']),
              chapterId: _optionalString(value['chapterId']),
              createdAt: _epochSeconds(value['createAt'], 'toc.createAt'),
            );
          })
          .toList(growable: false),
      visited: _optionalInteger(root['visited'], 'visited'),
      syncedAt: _epochSeconds(root['syncAt'], 'syncAt'),
      originalChapters: _integerOrZero(root['jp'], 'jp'),
      baiduChapters: _integerOrZero(root['baidu'], 'baidu'),
      youdaoChapters: _integerOrZero(root['youdao'], 'youdao'),
      gptChapters: _integerOrZero(root['gpt'], 'gpt'),
      sakuraChapters: _integerOrZero(root['sakura'], 'sakura'),
      favoriteFolderId: _optionalString(root['favored']),
    );
  }

  NoveliaChapterPayload decodeChapter(
    NoveliaNovelKey key,
    String chapterId,
    Object? json,
  ) {
    final root = _map(json, 'chapter');
    return NoveliaChapterPayload(
      key: key,
      chapterId: chapterId,
      japaneseTitle: _string(root['titleJp'], 'titleJp'),
      chineseTitle: _optionalString(root['titleZh']),
      novelJapaneseTitle: _optionalString(root['novelTitleJp']),
      novelChineseTitle: _optionalString(root['novelTitleZh']),
      previousChapterId: _optionalString(root['prevId']),
      nextChapterId: _optionalString(root['nextId']),
      originalParagraphs: _strings(root['paragraphs'], 'paragraphs'),
      baiduParagraphs: _optionalStrings(
        root['baiduParagraphs'],
        'baiduParagraphs',
      ),
      youdaoParagraphs: _optionalStrings(
        root['youdaoParagraphs'],
        'youdaoParagraphs',
      ),
      gptParagraphs: _optionalStrings(root['gptParagraphs'], 'gptParagraphs'),
      sakuraParagraphs: _optionalStrings(
        root['sakuraParagraphs'],
        'sakuraParagraphs',
      ),
    );
  }

  NoveliaPage<NoveliaComment> decodeCommentPage(
    Object? json, {
    int pageSize = 10,
  }) {
    if (pageSize <= 0) throw ArgumentError.value(pageSize, 'pageSize');
    final root = _map(json, 'comment page');
    final total = _integer(root['total'], 'comment total');
    if (total < 0) {
      throw const NoveliaGatewayException(
        NoveliaGatewayFailureKind.invalidResponse,
        'The comment total must not be negative.',
      );
    }
    return NoveliaPage(
      items: _list(root['items'], 'comment items')
          .map((item) => _decodeComment(_map(item, 'comment'), depth: 0))
          .toList(growable: false),
      pageCount: (total + pageSize - 1) ~/ pageSize,
    );
  }

  NoveliaNovelOutline _decodeNovelOutline(
    Map<String, Object?> value, {
    String? assumedFavoriteFolderId,
  }) {
    return NoveliaNovelOutline(
      key: NoveliaNovelKey(
        providerId: _string(value['providerId'], 'providerId'),
        novelId: _string(value['novelId'], 'novelId'),
      ),
      japaneseTitle: _string(value['titleJp'], 'titleJp'),
      chineseTitle: _optionalString(value['titleZh']),
      publicationType: _optionalString(value['type']),
      extra: _optionalString(value['extra']),
      attentions: _strings(value['attentions'], 'attentions'),
      keywords: _strings(value['keywords'], 'keywords'),
      totalChapters: _integer(value['total'], 'total'),
      originalChapters: _integerOrZero(value['jp'], 'jp'),
      baiduChapters: _integerOrZero(value['baidu'], 'baidu'),
      youdaoChapters: _integerOrZero(value['youdao'], 'youdao'),
      gptChapters: _integerOrZero(value['gpt'], 'gpt'),
      sakuraChapters: _integerOrZero(value['sakura'], 'sakura'),
      updatedAt: _epochSeconds(value['updateAt'], 'updateAt'),
      favoriteFolderId:
          _optionalString(value['favored']) ?? assumedFavoriteFolderId,
    );
  }

  NoveliaComment _decodeComment(
    Map<String, Object?> value, {
    required int depth,
  }) {
    if (depth > 8) {
      throw const NoveliaGatewayException(
        NoveliaGatewayFailureKind.invalidResponse,
        'Novel Comment reply nesting exceeded the supported limit.',
      );
    }
    final status = _integer(value['status'], 'comment.status');
    final createdAt = DateTime.tryParse(
      _string(value['createdAt'], 'comment.createdAt'),
    );
    if (status < 0 || status > 2 || createdAt == null) {
      throw const NoveliaGatewayException(
        NoveliaGatewayFailureKind.invalidResponse,
        'A Novel Comment had an invalid status or creation time.',
      );
    }
    final replies = value['replies'] == null
        ? const <Object?>[]
        : _list(
            _map(value['replies'], 'comment.replies')['items'],
            'comment.replies.items',
          );
    return NoveliaComment(
      id: _integer(value['id'], 'comment.id').toString(),
      username: _string(value['authorUsername'], 'comment.authorUsername'),
      content: _string(value['content'], 'comment.content'),
      // Hidden, deleted, and blacklisted-author comments suppress their body.
      hidden: status != 0 || value['authorBlocked'] == true,
      createdAt: createdAt.toUtc(),
      replies: replies
          .map(
            (reply) =>
                _decodeComment(_map(reply, 'comment reply'), depth: depth + 1),
          )
          .toList(growable: false),
    );
  }

  static Map<String, Object?> _map(Object? value, String field) {
    if (value is Map<String, Object?>) return value;
    if (value is Map) {
      return value.map((key, value) => MapEntry('$key', value));
    }
    throw NoveliaGatewayException(
      NoveliaGatewayFailureKind.invalidResponse,
      'Expected $field to be an object.',
    );
  }

  static List<Object?> _list(Object? value, String field) {
    if (value is List) return value;
    throw NoveliaGatewayException(
      NoveliaGatewayFailureKind.invalidResponse,
      'Expected $field to be a list.',
    );
  }

  static String _string(Object? value, String field) {
    if (value is String) return value;
    throw NoveliaGatewayException(
      NoveliaGatewayFailureKind.invalidResponse,
      'Expected $field to be text.',
    );
  }

  static String? _optionalString(Object? value) {
    if (value == null) return null;
    if (value is! String) {
      throw const NoveliaGatewayException(
        NoveliaGatewayFailureKind.invalidResponse,
        'Expected an optional text field to be text.',
      );
    }
    final trimmed = value.trim();
    return trimmed.isEmpty ? null : value;
  }

  static int _integer(Object? value, String field) {
    if (value is int) return value;
    if (value is num && value.isFinite && value == value.roundToDouble()) {
      return value.toInt();
    }
    throw NoveliaGatewayException(
      NoveliaGatewayFailureKind.invalidResponse,
      'Expected $field to be an integer.',
    );
  }

  static int? _optionalInteger(Object? value, String field) {
    if (value == null) return null;
    return _integer(value, field);
  }

  static int _integerOrZero(Object? value, String field) {
    if (value == null) return 0;
    return _integer(value, field);
  }

  static List<String> _strings(Object? value, String field) {
    return _list(
      value,
      field,
    ).map((item) => _string(item, field)).toList(growable: false);
  }

  static List<String> _optionalStrings(Object? value, String field) {
    if (value == null) return const [];
    return _strings(value, field);
  }

  static DateTime? _epochSeconds(Object? value, String field) {
    if (value == null) return null;
    final seconds = _integer(value, field);
    return DateTime.fromMillisecondsSinceEpoch(seconds * 1000, isUtc: true);
  }
}

class HttpNoveliaGateway implements NoveliaGateway {
  HttpNoveliaGateway({
    Uri? baseUri,
    Uri? commentsBaseUri,
    HttpClient? client,
    this.accessTokenProvider,
    this.requestTimeout = const Duration(seconds: 20),
    this.maximumResponseBytes = 32 * 1024 * 1024,
    this.codec = const NoveliaJsonCodec(),
  }) : baseUri = baseUri ?? Uri.parse('https://n.novelia.cc/api/'),
       commentsBaseUri = commentsBaseUri ?? noveliaCommentsBaseUri,
       _client = client ?? HttpClient(),
       _ownsClient = client == null {
    if (_ownsClient) {
      _client.connectionTimeout = requestTimeout;
    }
  }

  final Uri baseUri;
  final Uri commentsBaseUri;
  final Duration requestTimeout;
  final int maximumResponseBytes;
  final HttpClient _client;
  final bool _ownsClient;
  final NoveliaAccessTokenProvider? accessTokenProvider;
  final NoveliaJsonCodec codec;

  @override
  Future<NoveliaPage<NoveliaNovelOutline>> listNovels(
    NoveliaCatalogQuery query,
  ) async {
    final json = await _getJson('novel', query: query.toQueryParameters());
    return codec.decodeNovelPage(json);
  }

  @override
  Future<NoveliaPage<NoveliaNovelOutline>> listRankings(
    NoveliaRankingQuery query,
  ) async {
    final json = await _getJson(
      'novel/rank/${_segment(query.providerId)}',
      query: query.parameters,
    );
    return codec.decodeNovelPage(json);
  }

  @override
  Future<NoveliaNovelDetails> getNovel(NoveliaNovelKey key) async {
    final json = await _getJson(
      'novel/${_segment(key.providerId)}/${_segment(key.novelId)}',
    );
    return codec.decodeNovel(key, json);
  }

  @override
  Future<NoveliaChapterPayload> getChapter(
    NoveliaNovelKey key,
    String chapterId, {
    void Function(int bytesReceived, int? totalBytes)? onReceiveProgress,
  }) async {
    final json = await _getJson(
      'novel/${_segment(key.providerId)}/${_segment(key.novelId)}/chapter/${_segment(chapterId)}',
      onReceiveProgress: onReceiveProgress,
    );
    return codec.decodeChapter(key, chapterId, json);
  }

  @override
  Future<NoveliaPage<NoveliaComment>> listComments(
    NoveliaNovelKey key, {
    int page = 0,
    int pageSize = 10,
  }) async {
    final json = await _getJson(
      commentsBaseUri.resolve(_segment(key.commentSite)).toString(),
      query: {'page': '${page + 1}', 'page_size': '$pageSize'},
      allowAnonymousFallback: true,
    );
    return codec.decodeCommentPage(json, pageSize: pageSize);
  }

  void close() {
    if (_ownsClient) _client.close(force: true);
  }

  Future<Object?> _getJson(
    String relativePath, {
    Map<String, String>? query,
    void Function(int bytesReceived, int? totalBytes)? onReceiveProgress,
    bool allowAnonymousFallback = false,
  }) async {
    final resolved = baseUri.resolve(relativePath);
    final uri = query == null
        ? resolved
        : resolved.replace(queryParameters: query);
    try {
      var token = await accessTokenProvider?.call(forceRefresh: false);
      var exchange = await _sendGet(
        uri,
        token: token,
        onReceiveProgress: onReceiveProgress,
      );
      if (exchange.statusCode == 401 &&
          token != null &&
          token.trim().isNotEmpty &&
          accessTokenProvider != null) {
        final refreshed = await accessTokenProvider!(forceRefresh: true);
        if (refreshed != null && refreshed.trim().isNotEmpty) {
          exchange = await _sendGet(
            uri,
            token: refreshed,
            onReceiveProgress: onReceiveProgress,
          );
        } else if (allowAnonymousFallback) {
          exchange = await _sendGet(
            uri,
            token: null,
            onReceiveProgress: onReceiveProgress,
          );
        }
      }
      if (exchange.statusCode == 401 &&
          allowAnonymousFallback &&
          token != null &&
          token.trim().isNotEmpty) {
        exchange = await _sendGet(
          uri,
          token: null,
          onReceiveProgress: onReceiveProgress,
        );
      }
      if (exchange.statusCode < 200 || exchange.statusCode >= 300) {
        throw _statusFailure(exchange.statusCode);
      }
      try {
        return jsonDecode(utf8.decode(exchange.bytes));
      } on FormatException {
        throw const NoveliaGatewayException(
          NoveliaGatewayFailureKind.invalidResponse,
          'The service returned malformed JSON.',
        );
      }
    } on NoveliaGatewayException {
      rethrow;
    } on TimeoutException {
      throw const NoveliaGatewayException(
        NoveliaGatewayFailureKind.timeout,
        'The service request timed out.',
      );
    } on SocketException {
      throw const NoveliaGatewayException(
        NoveliaGatewayFailureKind.network,
        'The service could not be reached.',
      );
    } on TlsException {
      throw const NoveliaGatewayException(
        NoveliaGatewayFailureKind.network,
        'The secure service connection failed.',
      );
    } on HttpException {
      throw const NoveliaGatewayException(
        NoveliaGatewayFailureKind.network,
        'The service request failed.',
      );
    }
  }

  Future<({int statusCode, List<int> bytes})> _sendGet(
    Uri uri, {
    String? token,
    void Function(int bytesReceived, int? totalBytes)? onReceiveProgress,
  }) async {
    if (!isAllowedNoveliaRequestUri(uri)) {
      throw const NoveliaGatewayException(
        NoveliaGatewayFailureKind.invalidResponse,
        'The service host is not allowed.',
      );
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
      request = await _client.getUrl(uri).timeout(remaining());
      pinNoveliaHttpRequest(request);
      request.headers.set(HttpHeaders.acceptHeader, ContentType.json.mimeType);
      if (token != null && token.trim().isNotEmpty) {
        request.headers.set(HttpHeaders.authorizationHeader, 'Bearer $token');
      }
      final response = await request.close().timeout(remaining());
      final contentLength = int.tryParse(
        response.headers.value(HttpHeaders.contentLengthHeader) ?? '',
      );
      final totalBytes = contentLength != null && contentLength >= 0
          ? contentLength
          : null;
      if (totalBytes != null && totalBytes > maximumResponseBytes) {
        await response.drain<void>();
        throw const NoveliaGatewayException(
          NoveliaGatewayFailureKind.invalidResponse,
          'The service response exceeded the configured size limit.',
        );
      }
      final builder = BytesBuilder(copy: false);
      await for (final chunk in response.timeout(remaining())) {
        if (builder.length + chunk.length > maximumResponseBytes) {
          throw const NoveliaGatewayException(
            NoveliaGatewayFailureKind.invalidResponse,
            'The service response exceeded the configured size limit.',
          );
        }
        builder.add(chunk);
        onReceiveProgress?.call(builder.length, totalBytes);
      }
      return (statusCode: response.statusCode, bytes: builder.takeBytes());
    } on TimeoutException {
      request?.abort();
      rethrow;
    }
  }

  static NoveliaGatewayException _statusFailure(int statusCode) {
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
        'The service returned a server error.',
        statusCode: statusCode,
      ),
      _ => NoveliaGatewayException(
        NoveliaGatewayFailureKind.invalidResponse,
        'The service returned an unexpected status.',
        statusCode: statusCode,
      ),
    };
  }

  static String _segment(String value) => Uri.encodeComponent(value);
}
