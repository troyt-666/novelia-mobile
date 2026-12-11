import 'dart:io';
import 'dart:typed_data';

import 'http_novelia_gateway.dart';
import 'novelia_gateway.dart';
import 'novelia_http_client.dart';
import 'novelia_request_policy.dart';
import 'novelia_wenku_gateway.dart';

class WenkuJsonCodec {
  const WenkuJsonCodec();

  NoveliaPage<WenkuNovelSummary> decodeNovelPage(Object? json) {
    final root = NoveliaJsonReader.map(json, 'Wenku catalog page');
    return NoveliaPage(
      items: NoveliaJsonReader.list(root['items'], 'Wenku catalog items')
          .map((item) {
            final value = NoveliaJsonReader.map(item, 'Wenku catalog item');
            return WenkuNovelSummary(
              id: NoveliaJsonReader.string(value['id'], 'id'),
              japaneseTitle: NoveliaJsonReader.string(value['title'], 'title'),
              chineseTitle: NoveliaJsonReader.string(
                value['titleZh'],
                'titleZh',
              ),
              coverUri: NoveliaJsonReader.safeHttpsUri(value['cover']),
            );
          })
          .toList(growable: false),
      pageCount: NoveliaJsonReader.integer(root['pageNumber'], 'pageNumber'),
    );
  }

  WenkuNovelDetails decodeNovel(String novelId, Object? json) {
    final root = NoveliaJsonReader.map(json, 'Wenku novel');
    return WenkuNovelDetails(
      id: novelId,
      japaneseTitle: NoveliaJsonReader.string(root['title'], 'title'),
      chineseTitle: NoveliaJsonReader.string(root['titleZh'], 'titleZh'),
      coverUri: NoveliaJsonReader.safeHttpsUri(root['cover']),
      authors: NoveliaJsonReader.strings(root['authors'], 'authors'),
      artists: NoveliaJsonReader.strings(root['artists'], 'artists'),
      keywords: NoveliaJsonReader.strings(root['keywords'], 'keywords'),
      publisher: NoveliaJsonReader.optionalString(root['publisher']),
      imprint: NoveliaJsonReader.optionalString(root['imprint']),
      level: NoveliaJsonReader.string(root['level'], 'level'),
      introduction: NoveliaJsonReader.string(
        root['introduction'],
        'introduction',
      ),
      publishedVolumes: NoveliaJsonReader.list(root['volumes'], 'volumes')
          .map((item) {
            final value = NoveliaJsonReader.map(item, 'published volume');
            return WenkuPublishedVolume(
              asin: NoveliaJsonReader.string(value['asin'], 'asin'),
              japaneseTitle: NoveliaJsonReader.string(
                value['title'],
                'volume.title',
              ),
              chineseTitle: NoveliaJsonReader.optionalString(value['titleZh']),
              coverUri: NoveliaJsonReader.safeHttpsUri(
                value['coverHires'] ?? value['cover'],
              ),
              publishedAt: NoveliaJsonReader.epochSeconds(
                value['publishAt'],
                'publishAt',
              ),
            );
          })
          .toList(growable: false),
      japaneseEpubs: NoveliaJsonReader.list(root['volumeJp'], 'volumeJp')
          .map((item) {
            final value = NoveliaJsonReader.map(item, 'Japanese EPUB volume');
            return WenkuEpubVolume(
              volumeId: NoveliaJsonReader.string(value['volumeId'], 'volumeId'),
              totalParagraphs: NoveliaJsonReader.integer(
                value['total'],
                'total',
              ),
              translationCounts: {
                WenkuTranslationProvider.baidu: NoveliaJsonReader.integerOrZero(
                  value['baidu'],
                  'baidu',
                ),
                WenkuTranslationProvider.youdao:
                    NoveliaJsonReader.integerOrZero(value['youdao'], 'youdao'),
                WenkuTranslationProvider.gpt: NoveliaJsonReader.integerOrZero(
                  value['gpt'],
                  'gpt',
                ),
                WenkuTranslationProvider.sakura:
                    NoveliaJsonReader.integerOrZero(value['sakura'], 'sakura'),
              },
            );
          })
          .toList(growable: false),
      chineseEpubIds: NoveliaJsonReader.strings(root['volumeZh'], 'volumeZh'),
    );
  }
}

class HttpNoveliaWenkuGateway implements NoveliaWenkuGateway {
  HttpNoveliaWenkuGateway({
    Uri? baseUri,
    Uri? commentsBaseUri,
    HttpClient? client,
    this.requestTimeout = const Duration(seconds: 30),
    this.maximumEpubBytes = 64 * 1024 * 1024,
    this.codec = const WenkuJsonCodec(),
    this.accessTokenProvider,
  }) : baseUri = baseUri ?? Uri.parse('https://n.novelia.cc/api/'),
       commentsBaseUri = commentsBaseUri ?? noveliaCommentsBaseUri,
       _http = NoveliaHttpClient(
         client: client,
         requestTimeout: requestTimeout,
       );

  final Uri baseUri;
  final Uri commentsBaseUri;
  final Duration requestTimeout;
  final int maximumEpubBytes;
  final WenkuJsonCodec codec;
  final NoveliaAccessTokenProvider? accessTokenProvider;
  final NoveliaHttpClient _http;

  @override
  Future<NoveliaPage<WenkuNovelSummary>> listNovels(
    WenkuCatalogQuery query,
  ) async => codec.decodeNovelPage(
    await _getJson('wenku', query: query.toQueryParameters()),
  );

  @override
  Future<WenkuNovelDetails> getNovel(String novelId) async => codec.decodeNovel(
    novelId,
    await _getJson('wenku/${NoveliaHttpClient.encodeSegment(novelId)}'),
  );

  @override
  Future<NoveliaPage<NoveliaComment>> listComments(
    String novelId, {
    int page = 0,
    int pageSize = 10,
  }) async => const NoveliaJsonCodec().decodeCommentPage(
    await _getJson(
      commentsBaseUri
          .resolve(NoveliaHttpClient.encodeSegment('wenku-$novelId'))
          .toString(),
      query: {'page': '${page + 1}', 'page_size': '$pageSize'},
      allowAnonymousFallback: true,
    ),
    pageSize: pageSize,
  );

  @override
  Future<Uint8List> downloadEpub(
    WenkuEpubRequest request, {
    void Function(int bytesReceived, int? totalBytes)? onReceiveProgress,
    WenkuEpubDownloadCancellationToken? cancellationToken,
  }) async {
    if (request.providers.isEmpty) {
      throw const NoveliaGatewayException(
        NoveliaGatewayFailureKind.invalidResponse,
        'At least one translation provider is required.',
      );
    }
    final endpoint = baseUri
        .resolve(
          'wenku/${NoveliaHttpClient.encodeSegment(request.novelId)}/file/${NoveliaHttpClient.encodeSegment(request.volumeId)}',
        )
        .replace(
          queryParameters: <String, dynamic>{
            'mode': request.order.serviceCode,
            'translationsMode': 'priority',
            'translations': [
              for (final provider in request.providers) provider.serviceCode,
            ],
            'filename': request.filename,
          },
        );
    try {
      return await NoveliaHttpClient.guardGatewayErrors(() async {
        cancellationToken?.throwIfCancelled();
        final redirect = await _openWithAuth(
          endpoint,
          accept: 'application/epub+zip',
          cancellationToken: cancellationToken,
        );
        if (redirect.statusCode != HttpStatus.found &&
            redirect.statusCode != HttpStatus.temporaryRedirect) {
          await redirect.drain<void>();
          throw NoveliaHttpClient.gatewayStatusFailure(
            redirect.statusCode,
            serviceName: 'Wenku service',
          );
        }
        final location = redirect.headers.value(HttpHeaders.locationHeader);
        await redirect.drain<void>();
        if (location == null) {
          throw const NoveliaGatewayException(
            NoveliaGatewayFailureKind.invalidResponse,
            'The EPUB response omitted its download location.',
          );
        }
        final target = endpoint.resolve(location);
        if (target.origin != endpoint.origin ||
            !isAllowedNoveliaRequestUri(target) ||
            !target.path.startsWith('/files-temp/wenku/')) {
          throw const NoveliaGatewayException(
            NoveliaGatewayFailureKind.invalidResponse,
            'The EPUB download redirect was not allowed.',
          );
        }
        cancellationToken?.throwIfCancelled();
        final response = await _openWithAuth(
          target,
          accept: 'application/epub+zip',
          cancellationToken: cancellationToken,
        );
        if (response.statusCode < 200 || response.statusCode >= 300) {
          await response.drain<void>();
          throw NoveliaHttpClient.gatewayStatusFailure(
            response.statusCode,
            serviceName: 'Wenku service',
          );
        }
        return _http.readStreamingBytes(
          response,
          maximumBytes: maximumEpubBytes,
          onReceiveProgress: onReceiveProgress,
          throwIfCancelled: cancellationToken?.throwIfCancelled,
          addCancellationListener: cancellationToken?.addListener,
          cancellationError: const WenkuEpubDownloadCancelledException(),
        );
      }, serviceName: 'Wenku service');
    } on WenkuEpubDownloadCancelledException {
      rethrow;
    }
  }

  void close() => _http.close();

  Future<Object?> _getJson(
    String relativePath, {
    Map<String, String>? query,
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
      maximumResponseBytes: 4 * 1024 * 1024,
      accessTokenProvider: accessTokenProvider,
      allowAnonymousFallback: allowAnonymousFallback,
      serviceName: 'Wenku service',
    );
    return NoveliaJsonReader.decodeBytes(
      response.bytes,
      errorMessage: 'The Wenku service returned malformed JSON.',
    );
  }

  Future<HttpClientResponse> _openWithAuth(
    Uri uri, {
    required String accept,
    WenkuEpubDownloadCancellationToken? cancellationToken,
  }) async {
    final token = await accessTokenProvider?.call(forceRefresh: false);
    final hasToken = token != null && token.trim().isNotEmpty;
    var response = await _openStreaming(
      uri,
      accept: accept,
      token: hasToken ? token : null,
      cancellationToken: cancellationToken,
    );
    if (response.statusCode == HttpStatus.unauthorized &&
        hasToken &&
        accessTokenProvider != null) {
      String? refreshed;
      try {
        refreshed = await accessTokenProvider!(forceRefresh: true);
      } on Object {
        await response.drain<void>().catchError((_) {});
        rethrow;
      }
      if (refreshed != null && refreshed.trim().isNotEmpty) {
        await response.drain<void>().timeout(requestTimeout);
        response = await _openStreaming(
          uri,
          accept: accept,
          token: refreshed,
          cancellationToken: cancellationToken,
        );
      }
    }
    return response;
  }

  Future<HttpClientResponse> _openStreaming(
    Uri uri, {
    required String accept,
    String? token,
    WenkuEpubDownloadCancellationToken? cancellationToken,
  }) {
    return _http.openStreamingGet(
      uri,
      accept: accept,
      bearerToken: token,
      isCancelled: () => cancellationToken?.isCancelled == true,
      throwIfCancelled: cancellationToken?.throwIfCancelled,
      addCancellationListener: cancellationToken?.addListener,
      cancellationError: const WenkuEpubDownloadCancelledException(),
    );
  }
}
