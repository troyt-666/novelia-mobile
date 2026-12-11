import 'dart:io';

import 'novelia_gateway.dart';
import 'novelia_http_client.dart';
import 'novelia_request_policy.dart';

class NoveliaJsonCodec {
  const NoveliaJsonCodec();

  NoveliaPage<NoveliaNovelOutline> decodeNovelPage(
    Object? json, {
    String? assumedFavoriteFolderId,
  }) {
    final root = NoveliaJsonReader.map(json, 'catalog page');
    return NoveliaPage(
      items: NoveliaJsonReader.list(root['items'], 'catalog items')
          .map(
            (item) => _decodeNovelOutline(
              NoveliaJsonReader.map(item, 'catalog item'),
              assumedFavoriteFolderId: assumedFavoriteFolderId,
            ),
          )
          .toList(growable: false),
      pageCount: NoveliaJsonReader.integer(root['pageNumber'], 'pageNumber'),
    );
  }

  NoveliaNovelDetails decodeNovel(NoveliaNovelKey key, Object? json) {
    final root = NoveliaJsonReader.map(json, 'novel');
    return NoveliaNovelDetails(
      key: key,
      japaneseTitle: NoveliaJsonReader.string(root['titleJp'], 'titleJp'),
      chineseTitle: NoveliaJsonReader.optionalString(root['titleZh']),
      authors: NoveliaJsonReader.list(root['authors'], 'authors')
          .map((author) {
            final value = NoveliaJsonReader.map(author, 'author');
            return NoveliaAuthor(
              name: NoveliaJsonReader.string(value['name'], 'author.name'),
            );
          })
          .toList(growable: false),
      publicationType: NoveliaJsonReader.optionalString(root['type']),
      attentions: NoveliaJsonReader.strings(root['attentions'], 'attentions'),
      keywords: NoveliaJsonReader.strings(root['keywords'], 'keywords'),
      points: NoveliaJsonReader.optionalInteger(root['points'], 'points'),
      totalCharacters: NoveliaJsonReader.optionalInteger(
        root['totalCharacters'],
        'totalCharacters',
      ),
      japaneseIntroduction: NoveliaJsonReader.string(
        root['introductionJp'],
        'introductionJp',
      ),
      chineseIntroduction: NoveliaJsonReader.optionalString(
        root['introductionZh'],
      ),
      toc: NoveliaJsonReader.list(root['toc'], 'toc')
          .map((entry) {
            final value = NoveliaJsonReader.map(entry, 'toc item');
            return NoveliaTocEntry(
              japaneseTitle: NoveliaJsonReader.string(
                value['titleJp'],
                'toc.titleJp',
              ),
              chineseTitle: NoveliaJsonReader.optionalString(value['titleZh']),
              chapterId: NoveliaJsonReader.optionalString(value['chapterId']),
              createdAt: NoveliaJsonReader.epochSeconds(
                value['createAt'],
                'toc.createAt',
              ),
            );
          })
          .toList(growable: false),
      visited: NoveliaJsonReader.optionalInteger(root['visited'], 'visited'),
      syncedAt: NoveliaJsonReader.epochSeconds(root['syncAt'], 'syncAt'),
      originalChapters: NoveliaJsonReader.integerOrZero(root['jp'], 'jp'),
      baiduChapters: NoveliaJsonReader.integerOrZero(root['baidu'], 'baidu'),
      youdaoChapters: NoveliaJsonReader.integerOrZero(root['youdao'], 'youdao'),
      gptChapters: NoveliaJsonReader.integerOrZero(root['gpt'], 'gpt'),
      sakuraChapters: NoveliaJsonReader.integerOrZero(root['sakura'], 'sakura'),
      favoriteFolderId: NoveliaJsonReader.optionalString(root['favored']),
    );
  }

  NoveliaChapterPayload decodeChapter(
    NoveliaNovelKey key,
    String chapterId,
    Object? json,
  ) {
    final root = NoveliaJsonReader.map(json, 'chapter');
    return NoveliaChapterPayload(
      key: key,
      chapterId: chapterId,
      japaneseTitle: NoveliaJsonReader.string(root['titleJp'], 'titleJp'),
      chineseTitle: NoveliaJsonReader.optionalString(root['titleZh']),
      novelJapaneseTitle: NoveliaJsonReader.optionalString(
        root['novelTitleJp'],
      ),
      novelChineseTitle: NoveliaJsonReader.optionalString(root['novelTitleZh']),
      previousChapterId: NoveliaJsonReader.optionalString(root['prevId']),
      nextChapterId: NoveliaJsonReader.optionalString(root['nextId']),
      originalParagraphs: NoveliaJsonReader.strings(
        root['paragraphs'],
        'paragraphs',
      ),
      baiduParagraphs: NoveliaJsonReader.optionalStrings(
        root['baiduParagraphs'],
        'baiduParagraphs',
      ),
      youdaoParagraphs: NoveliaJsonReader.optionalStrings(
        root['youdaoParagraphs'],
        'youdaoParagraphs',
      ),
      gptParagraphs: NoveliaJsonReader.optionalStrings(
        root['gptParagraphs'],
        'gptParagraphs',
      ),
      sakuraParagraphs: NoveliaJsonReader.optionalStrings(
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
    final root = NoveliaJsonReader.map(json, 'comment page');
    final total = NoveliaJsonReader.integer(root['total'], 'comment total');
    if (total < 0) {
      throw const NoveliaGatewayException(
        NoveliaGatewayFailureKind.invalidResponse,
        'The comment total must not be negative.',
      );
    }
    return NoveliaPage(
      items: NoveliaJsonReader.list(root['items'], 'comment items')
          .map(
            (item) => _decodeComment(
              NoveliaJsonReader.map(item, 'comment'),
              depth: 0,
            ),
          )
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
        providerId: NoveliaJsonReader.string(value['providerId'], 'providerId'),
        novelId: NoveliaJsonReader.string(value['novelId'], 'novelId'),
      ),
      japaneseTitle: NoveliaJsonReader.string(value['titleJp'], 'titleJp'),
      chineseTitle: NoveliaJsonReader.optionalString(value['titleZh']),
      publicationType: NoveliaJsonReader.optionalString(value['type']),
      extra: NoveliaJsonReader.optionalString(value['extra']),
      attentions: NoveliaJsonReader.strings(value['attentions'], 'attentions'),
      keywords: NoveliaJsonReader.strings(value['keywords'], 'keywords'),
      totalChapters: NoveliaJsonReader.integer(value['total'], 'total'),
      originalChapters: NoveliaJsonReader.integerOrZero(value['jp'], 'jp'),
      baiduChapters: NoveliaJsonReader.integerOrZero(value['baidu'], 'baidu'),
      youdaoChapters: NoveliaJsonReader.integerOrZero(
        value['youdao'],
        'youdao',
      ),
      gptChapters: NoveliaJsonReader.integerOrZero(value['gpt'], 'gpt'),
      sakuraChapters: NoveliaJsonReader.integerOrZero(
        value['sakura'],
        'sakura',
      ),
      updatedAt: NoveliaJsonReader.epochSeconds(value['updateAt'], 'updateAt'),
      favoriteFolderId:
          NoveliaJsonReader.optionalString(value['favored']) ??
          assumedFavoriteFolderId,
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
    final status = NoveliaJsonReader.integer(value['status'], 'comment.status');
    final createdAt = DateTime.tryParse(
      NoveliaJsonReader.string(value['createdAt'], 'comment.createdAt'),
    );
    if (status < 0 || status > 2 || createdAt == null) {
      throw const NoveliaGatewayException(
        NoveliaGatewayFailureKind.invalidResponse,
        'A Novel Comment had an invalid status or creation time.',
      );
    }
    final replies = value['replies'] == null
        ? const <Object?>[]
        : NoveliaJsonReader.list(
            NoveliaJsonReader.map(value['replies'], 'comment.replies')['items'],
            'comment.replies.items',
          );
    return NoveliaComment(
      id: NoveliaJsonReader.integer(value['id'], 'comment.id').toString(),
      username: NoveliaJsonReader.string(
        value['authorUsername'],
        'comment.authorUsername',
      ),
      content: NoveliaJsonReader.string(value['content'], 'comment.content'),
      // Hidden, deleted, and blacklisted-author comments suppress their body.
      hidden: status != 0 || value['authorBlocked'] == true,
      createdAt: createdAt.toUtc(),
      replies: replies
          .map(
            (reply) => _decodeComment(
              NoveliaJsonReader.map(reply, 'comment reply'),
              depth: depth + 1,
            ),
          )
          .toList(growable: false),
    );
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
       _http = NoveliaHttpClient(
         client: client,
         requestTimeout: requestTimeout,
       );

  final Uri baseUri;
  final Uri commentsBaseUri;
  final Duration requestTimeout;
  final int maximumResponseBytes;
  final NoveliaHttpClient _http;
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
      'novel/rank/${NoveliaHttpClient.encodeSegment(query.providerId)}',
      query: query.parameters,
    );
    return codec.decodeNovelPage(json);
  }

  @override
  Future<NoveliaNovelDetails> getNovel(NoveliaNovelKey key) async {
    final json = await _getJson(
      'novel/${NoveliaHttpClient.encodeSegment(key.providerId)}/${NoveliaHttpClient.encodeSegment(key.novelId)}',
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
      'novel/${NoveliaHttpClient.encodeSegment(key.providerId)}/${NoveliaHttpClient.encodeSegment(key.novelId)}/chapter/${NoveliaHttpClient.encodeSegment(chapterId)}',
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
      commentsBaseUri
          .resolve(NoveliaHttpClient.encodeSegment(key.commentSite))
          .toString(),
      query: {'page': '${page + 1}', 'page_size': '$pageSize'},
      allowAnonymousFallback: true,
    );
    return codec.decodeCommentPage(json, pageSize: pageSize);
  }

  void close() => _http.close();

  Future<Object?> _getJson(
    String relativePath, {
    Map<String, String>? query,
    void Function(int bytesReceived, int? totalBytes)? onReceiveProgress,
    bool allowAnonymousFallback = false,
  }) async {
    final uri = NoveliaHttpClient.resolveUri(
      baseUri,
      relativePath,
      query: query,
    );
    final response = await _http.sendGatewayRequest(
      'GET',
      uri,
      maximumResponseBytes: maximumResponseBytes,
      accessTokenProvider: accessTokenProvider,
      allowAnonymousFallback: allowAnonymousFallback,
      onReceiveProgress: onReceiveProgress,
    );
    return NoveliaJsonReader.decodeBytes(
      response.bytes,
      errorMessage: 'The service returned malformed JSON.',
    );
  }
}
