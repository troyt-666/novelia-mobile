import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:jfzreader/gateway/novelia/http_novelia_gateway.dart';
import 'package:jfzreader/gateway/novelia/novelia_gateway.dart';
import 'package:jfzreader/gateway/novelia/novelia_reader_adapter.dart';
import 'package:jfzreader/core/model/reader_models.dart';

void main() {
  const codec = NoveliaJsonCodec();
  const key = NoveliaNovelKey(providerId: 'fixture', novelId: 'novel-1');

  test('signed-out catalog query is constrained to general content', () {
    const query = NoveliaCatalogQuery();

    expect(query.contentLevel, 1);
    expect(query.providers, defaultGeneralCatalogProviders);
    expect(query.toQueryParameters()['provider'], contains('syosetu'));
  });

  test('decodes a sanitized catalog page including all coverage counts', () {
    final page = codec.decodeNovelPage({
      'items': [
        {
          'providerId': 'fixture',
          'novelId': 'novel-1',
          'titleJp': '夜の列車',
          'titleZh': '夜行列车',
          'type': '连载',
          'attentions': ['一般向'],
          'keywords': ['幻想'],
          'total': 12,
          'jp': 12,
          'baidu': 4,
          'youdao': 10,
          'gpt': 8,
          'sakura': 7,
          'favored': 'folder-1',
          'updateAt': 1_787_000_000,
        },
      ],
      'pageNumber': 3,
    });

    expect(page.pageCount, 3);
    expect(page.items.single.key, key);
    expect(page.items.single.baiduChapters, 4);
    expect(page.items.single.youdaoChapters, 10);
    expect(page.items.single.favoriteFolderId, 'folder-1');
  });

  test('decodes sectioned details without inventing chapter IDs', () {
    final novel = codec.decodeNovel(key, {
      'titleJp': '夜の列車',
      'titleZh': '夜行列车',
      'authors': [
        {'name': '作者', 'link': 'https://example.invalid/author'},
      ],
      'type': '连载',
      'attentions': <String>[],
      'keywords': ['幻想'],
      'points': 42,
      'totalCharacters': 1000,
      'introductionJp': '紹介',
      'introductionZh': '简介',
      'toc': [
        {'titleJp': '第一部', 'titleZh': '第一部'},
        {
          'titleJp': '出発',
          'titleZh': '出发',
          'chapterId': 'c1',
          'createAt': 1_787_000_000,
        },
      ],
      'visited': 99,
      'syncAt': 1_787_000_100,
      'jp': 1,
      'youdao': 1,
      'gpt': 0,
      'sakura': 1,
      'favored': 'folder-1',
    });

    expect(novel.toc.first.isSection, isTrue);
    expect(novel.toc.first.chapterId, isNull);
    expect(novel.toc.last.chapterId, 'c1');
    expect(novel.toc.last.createdAt, isNotNull);
    expect(novel.baiduChapters, 0);
    expect(novel.favoriteFolderId, 'folder-1');
  });

  test('keeps independently omitted and mismatched translation arrays', () {
    final chapter = codec.decodeChapter(key, 'c1', {
      'titleJp': '出発',
      'titleZh': '出发',
      'novelTitleJp': '夜の列車',
      'novelTitleZh': '夜行列车',
      'nextId': 'c2',
      'paragraphs': ['一', '', '三'],
      'youdaoParagraphs': ['甲', '', '丙'],
      'sakuraParagraphs': ['甲'],
    });

    expect(chapter.originalParagraphs, ['一', '', '三']);
    expect(chapter.gptParagraphs, isEmpty);
    expect(chapter.sakuraParagraphs, hasLength(1));
    expect(chapter.previousChapterId, isNull);
    expect(chapter.nextChapterId, 'c2');
  });

  test('maps normalized illustration paragraphs to safe image blocks', () {
    const imageUrl =
        'https://47209.mitemin.net/userpageimage/viewimagebig/icode/i971569/';
    final chapter = const NoveliaReaderAdapter().buildSingleChapter(
      payload: NoveliaChapterPayload(
        key: key,
        chapterId: 'c1',
        japaneseTitle: '挿絵の章',
        chineseTitle: '插图章节',
        novelJapaneseTitle: '作品',
        novelChineseTitle: '作品',
        previousChapterId: null,
        nextChapterId: null,
        originalParagraphs: const ['<图片>$imageUrl'],
        baiduParagraphs: const [],
        youdaoParagraphs: const [],
        gptParagraphs: const [],
        sakuraParagraphs: const [],
      ),
    );

    expect(chapter.blocks.single.kind, AlignedBlockKind.illustration);
    expect(chapter.blocks.single.illustrationUri, Uri.parse(imageUrl));
  });

  test('decodes migrated comments, dates and embedded reply pages', () {
    final page = codec.decodeCommentPage({
      'total': 11,
      'items': [
        {
          'id': 123,
          'authorUsername': '读者',
          'content': '节奏很好。',
          'status': 0,
          'createdAt': '2026-10-07T13:27:04.123Z',
          'replyCount': 1,
          'replies': {
            'total': 1,
            'items': [
              {
                'id': 124,
                'authorUsername': '另一位读者',
                'content': '同感。',
                'status': 1,
                'createdAt': '2026-10-07T21:28:00+08:00',
              },
            ],
          },
        },
      ],
    });

    expect(key.commentSite, 'web-fixture-novel-1');
    expect(page.pageCount, 2);
    expect(page.items.single.id, '123');
    expect(page.items.single.username, '读者');
    expect(page.items.single.hidden, isFalse);
    expect(
      page.items.single.createdAt,
      DateTime.utc(2026, 10, 7, 13, 27, 4, 123),
    );
    final reply = page.items.single.replies.single;
    expect(reply.id, '124');
    expect(reply.hidden, isTrue);
    expect(reply.createdAt, DateTime.utc(2026, 10, 7, 13, 28));
    expect(reply.replies, isEmpty);
  });

  test('calculates comment pages from totals and requested page size', () {
    for (final (total, size, pages) in [
      (0, 10, 0),
      (10, 10, 1),
      (11, 10, 2),
      (11, 5, 3),
    ]) {
      expect(
        codec.decodeCommentPage({
          'total': total,
          'items': [],
        }, pageSize: size).pageCount,
        pages,
      );
    }
  });

  test('suppresses deleted comments and rejects malformed forum data', () {
    final comment = <String, Object?>{
      'id': 125,
      'authorUsername': '读者',
      'content': '已删除的正文',
      'status': 2,
      'createdAt': '2026-10-07T13:27:04Z',
      'replies': {'total': 0, 'items': []},
    };
    expect(
      codec
          .decodeCommentPage({
            'total': 1,
            'items': [comment],
          })
          .items
          .single
          .hidden,
      isTrue,
    );
    for (final override in [
      {'createdAt': 'invalid'},
      {'status': 3},
      {'id': '125'},
      {'replies': []},
    ]) {
      expect(
        () => codec.decodeCommentPage({
          'total': 1,
          'items': [
            {...comment, ...override},
          ],
        }),
        throwsA(isA<NoveliaGatewayException>()),
      );
    }
    expect(
      () => codec.decodeCommentPage({'total': -1, 'items': []}),
      throwsA(isA<NoveliaGatewayException>()),
    );
  });

  test('web comments use the forum service and one-based pages', () async {
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    addTearDown(() => server.close(force: true));
    final requests = <Uri>[];
    final subscription = server.listen((request) async {
      requests.add(request.uri);
      request.response.headers.contentType = ContentType.json;
      request.response.write(jsonEncode({'total': 11, 'items': []}));
      await request.response.close();
    });
    addTearDown(subscription.cancel);
    final gateway = HttpNoveliaGateway(
      commentsBaseUri: Uri.parse(
        'http://127.0.0.1:${server.port}/api/v1/external/comment/novel/',
      ),
    );
    addTearDown(gateway.close);
    expect((await gateway.listComments(key)).pageCount, 2);
    expect(
      (await gateway.listComments(key, page: 1, pageSize: 5)).pageCount,
      3,
    );
    expect(
      requests.map((uri) => uri.path),
      everyElement('/api/v1/external/comment/novel/web-fixture-novel-1'),
    );
    expect(requests.first.queryParameters, {'page': '1', 'page_size': '10'});
    expect(requests.last.queryParameters, {'page': '2', 'page_size': '5'});
  });

  test('fails closed when an aligned source changes type', () {
    expect(
      () => codec.decodeChapter(key, 'c1', {
        'titleJp': '出発',
        'paragraphs': ['一'],
        'youdaoParagraphs': 'not-an-array',
      }),
      throwsA(
        isA<NoveliaGatewayException>().having(
          (error) => error.kind,
          'kind',
          NoveliaGatewayFailureKind.invalidResponse,
        ),
      ),
    );
  });

  test('reader adapter fails a whole mismatched translation revision', () {
    final details = codec.decodeNovel(key, {
      'titleJp': '夜の列車',
      'titleZh': '夜行列车',
      'authors': [
        {'name': '作者'},
      ],
      'attentions': <String>[],
      'keywords': <String>[],
      'introductionJp': '紹介',
      'toc': [
        {'titleJp': '出発', 'chapterId': 'c1'},
      ],
      'visited': 1,
      'syncAt': 1_787_000_000,
      'jp': 1,
      'youdao': 1,
      'gpt': 0,
      'sakura': 0,
    });
    final payload = codec.decodeChapter(key, 'c1', {
      'titleJp': '出発',
      'paragraphs': ['一', '二'],
      'youdaoParagraphs': ['甲'],
    });

    final chapter = const NoveliaReaderAdapter()
        .buildNovel(details: details, chapters: [payload])
        .chapters
        .single;

    expect(
      chapter.translationState(TranslationSource.youdao),
      TranslationState.invalid,
    );
    expect(chapter.blocks.every((block) => block.translations.isEmpty), isTrue);
  });

  test('normalizes a TLS handshake failure as a network failure', () async {
    final gateway = HttpNoveliaGateway(client: _HandshakeHttpClient());

    await expectLater(
      gateway.listNovels(const NoveliaCatalogQuery()),
      throwsA(
        isA<NoveliaGatewayException>().having(
          (error) => error.kind,
          'kind',
          NoveliaGatewayFailureKind.network,
        ),
      ),
    );
  });

  test('rejects off-allowlist hosts before connecting', () async {
    final gateway = HttpNoveliaGateway(
      baseUri: Uri.parse('https://evil.example/api/'),
      client: _HandshakeHttpClient(),
    );

    await expectLater(
      gateway.listNovels(const NoveliaCatalogQuery()),
      throwsA(
        isA<NoveliaGatewayException>().having(
          (error) => error.kind,
          'kind',
          NoveliaGatewayFailureKind.invalidResponse,
        ),
      ),
    );
  });

  test('retries an authenticated content GET once after 401', () async {
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    addTearDown(() => server.close(force: true));
    final authorizations = <String?>[];
    final serving = server.listen((request) async {
      authorizations.add(
        request.headers.value(HttpHeaders.authorizationHeader),
      );
      if (authorizations.length == 1) {
        request.response.statusCode = HttpStatus.unauthorized;
      } else {
        request.response.headers.contentType = ContentType.json;
        request.response.write(
          jsonEncode({'items': <Object>[], 'pageNumber': 1}),
        );
      }
      await request.response.close();
    });
    addTearDown(serving.cancel);
    final refreshes = <bool>[];
    final gateway = HttpNoveliaGateway(
      baseUri: Uri.parse(
        'http://${server.address.address}:${server.port}/api/',
      ),
      accessTokenProvider: ({bool forceRefresh = false}) async {
        refreshes.add(forceRefresh);
        return forceRefresh ? 'token-new' : 'token-old';
      },
    );
    addTearDown(gateway.close);

    final page = await gateway.listNovels(const NoveliaCatalogQuery());
    expect(page.items, isEmpty);
    expect(refreshes, [false, true]);
    expect(authorizations, ['Bearer token-old', 'Bearer token-new']);
  });

  test('does not retry anonymous content 401s', () async {
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    addTearDown(() => server.close(force: true));
    var requests = 0;
    final serving = server.listen((request) async {
      requests += 1;
      request.response.statusCode = HttpStatus.unauthorized;
      await request.response.close();
    });
    addTearDown(serving.cancel);
    final gateway = HttpNoveliaGateway(
      baseUri: Uri.parse(
        'http://${server.address.address}:${server.port}/api/',
      ),
    );
    addTearDown(gateway.close);

    await expectLater(
      gateway.listNovels(const NoveliaCatalogQuery()),
      throwsA(
        isA<NoveliaGatewayException>().having(
          (error) => error.kind,
          'kind',
          NoveliaGatewayFailureKind.authenticationRequired,
        ),
      ),
    );
    expect(requests, 1);
  });

  test('does not follow content HTTP redirects', () async {
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    addTearDown(() => server.close(force: true));
    final paths = <String>[];
    final serving = server.listen((request) async {
      paths.add(request.uri.path);
      if (request.uri.path.endsWith('/redirected')) {
        request.response.headers.contentType = ContentType.json;
        request.response.write(
          jsonEncode({'items': <Object>[], 'pageNumber': 1}),
        );
      } else {
        request.response.statusCode = HttpStatus.found;
        request.response.headers.set(
          HttpHeaders.locationHeader,
          'http://${server.address.address}:${server.port}/api/redirected',
        );
      }
      await request.response.close();
    });
    addTearDown(serving.cancel);
    final gateway = HttpNoveliaGateway(
      baseUri: Uri.parse(
        'http://${server.address.address}:${server.port}/api/',
      ),
    );
    addTearDown(gateway.close);

    await expectLater(
      gateway.listNovels(const NoveliaCatalogQuery()),
      throwsA(
        isA<NoveliaGatewayException>().having(
          (error) => error.kind,
          'kind',
          NoveliaGatewayFailureKind.invalidResponse,
        ),
      ),
    );
    expect(paths, everyElement(isNot(contains('redirected'))));
  });

  test('comments hide authorBlocked entries and fall back anonymously on 401', () async {
    final authHeaders = <String?>[];
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    addTearDown(() => server.close(force: true));
    final serving = server.listen((request) async {
      authHeaders.add(request.headers.value(HttpHeaders.authorizationHeader));
      if (request.headers.value(HttpHeaders.authorizationHeader) != null) {
        request.response.statusCode = HttpStatus.unauthorized;
        request.response.headers.set(
          HttpHeaders.wwwAuthenticateHeader,
          'Bearer error="invalid_token"',
        );
      } else {
        request.response.headers.contentType = ContentType.json;
        request.response.write(
          jsonEncode({
            'total': 1,
            'items': [
              {
                'id': 42,
                'subjectKey': 'web-syosetu-n1',
                'rootId': null,
                'content': 'blocked body',
                'authorId': 7,
                'authorUsername': 'muted',
                'authorBlocked': true,
                'status': 0,
                'createdAt': '2026-12-10T16:43:02Z',
                'updatedAt': '2026-12-10T16:43:02Z',
                'replyCount': 0,
                'replies': {'total': 0, 'items': <Object>[]},
              },
            ],
          }),
        );
      }
      await request.response.close();
    });
    addTearDown(serving.cancel);
    final gateway = HttpNoveliaGateway(
      baseUri: Uri.parse(
        'http://${server.address.address}:${server.port}/api/',
      ),
      commentsBaseUri: Uri.parse(
        'http://${server.address.address}:${server.port}/api/v1/external/comment/novel/',
      ),
      accessTokenProvider: ({bool forceRefresh = false}) async =>
          forceRefresh ? null : 'stale-token',
    );
    addTearDown(gateway.close);

    final page = await gateway.listComments(
      const NoveliaNovelKey(providerId: 'syosetu', novelId: 'n1'),
    );
    expect(authHeaders, ['Bearer stale-token', null]);
    expect(page.items.single.hidden, isTrue);
  });
}

class _HandshakeHttpClient implements HttpClient {
  @override
  Future<HttpClientRequest> getUrl(Uri url) async {
    throw HandshakeException('sanitized fixture failure');
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}
