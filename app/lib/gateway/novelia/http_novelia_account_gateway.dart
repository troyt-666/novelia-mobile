import 'dart:convert';
import 'dart:io';

import '../../core/account/account_sync_models.dart';
import 'http_novelia_gateway.dart';
import 'novelia_account_gateway.dart';
import 'novelia_gateway.dart';
import 'novelia_http_client.dart';

class HttpNoveliaAccountGateway implements NoveliaAccountGateway {
  HttpNoveliaAccountGateway({
    required this.accessTokenProvider,
    Uri? baseUri,
    HttpClient? client,
    this.requestTimeout = const Duration(seconds: 20),
    this.maximumResponseBytes = 2 * 1024 * 1024,
    this.codec = const NoveliaJsonCodec(),
  }) : baseUri = baseUri ?? Uri.parse('https://n.novelia.cc/api/'),
       _http = NoveliaHttpClient(
         client: client,
         requestTimeout: requestTimeout,
       );

  final AccountAccessTokenProvider accessTokenProvider;
  final Uri baseUri;
  final Duration requestTimeout;
  final int maximumResponseBytes;
  final NoveliaJsonCodec codec;
  final NoveliaHttpClient _http;

  @override
  Future<List<RemoteFavoriteFolder>> listFavoriteFolders() async {
    final response = await _request('GET', 'user/favored');
    final decoded = NoveliaJsonReader.decodeBytes(
      response.bytes,
      errorMessage: 'Favorite folders were malformed.',
    );
    if (decoded is! Map || decoded['favoredWeb'] is! List) {
      throw const NoveliaGatewayException(
        NoveliaGatewayFailureKind.invalidResponse,
        'Favorite folders were missing.',
      );
    }
    final folders = <RemoteFavoriteFolder>[];
    final ids = <String>{};
    for (final item in decoded['favoredWeb'] as List) {
      if (item is! Map || item['id'] is! String || item['title'] is! String) {
        throw const NoveliaGatewayException(
          NoveliaGatewayFailureKind.invalidResponse,
          'A favorite folder was malformed.',
        );
      }
      final id = (item['id'] as String).trim();
      final title = (item['title'] as String).trim();
      if (id.isEmpty || title.isEmpty || !ids.add(id)) {
        throw const NoveliaGatewayException(
          NoveliaGatewayFailureKind.invalidResponse,
          'A favorite folder identity was invalid.',
        );
      }
      folders.add(RemoteFavoriteFolder(id: id, title: title));
    }
    return List.unmodifiable(folders);
  }

  @override
  Future<NoveliaPage<NoveliaNovelOutline>> listFavoriteWebNovels({
    required String folderId,
    int page = 0,
    int pageSize = 30,
    FavoriteQuery filter = const FavoriteQuery(),
  }) async {
    _validatePage(page, pageSize);
    final response = await _request(
      'GET',
      'user/favored-web/${_segment(folderId)}',
      // The Favorite endpoint reuses the ordinary catalog query contract.
      // Omitting its filter fields currently produces HTTP 404 even though
      // the folder exists. This authenticated collection includes every rating
      // available to the account; anonymous catalog defaults would hide R18.
      query:
          NoveliaCatalogQuery(
              page: page,
              pageSize: pageSize,
              search: filter.search.trim(),
              providers: [
                for (final provider in FavoriteProvider.values)
                  if (filter.providers.contains(provider)) provider.name,
              ],
              publicationType: switch (filter.publication) {
                FavoritePublication.all => 0,
                FavoritePublication.ongoing => 1,
                FavoritePublication.completed => 2,
                FavoritePublication.shortStory => 3,
              },
              contentLevel: switch (filter.rating) {
                FavoriteRating.all => 0,
                FavoriteRating.general => 1,
                FavoriteRating.r18 => 2,
              },
              translationFilter: switch (filter.translation) {
                FavoriteTranslation.all => 0,
                FavoriteTranslation.gpt => 1,
                FavoriteTranslation.sakura => 2,
              },
            ).toQueryParameters()
            ..['sort'] = switch (filter.sort) {
              FavoriteSort.updated => 'update',
              FavoriteSort.created => 'create',
            },
    );
    return codec.decodeNovelPage(
      NoveliaJsonReader.decodeBytes(
        response.bytes,
        errorMessage: 'Favorites page was malformed.',
      ),
      assumedFavoriteFolderId: folderId,
    );
  }

  @override
  Future<NoveliaPage<NoveliaNovelOutline>> listReadHistory({
    int page = 0,
    int pageSize = 30,
  }) async {
    _validatePage(page, pageSize);
    final response = await _request(
      'GET',
      'user/read-history',
      query: {'page': '$page', 'pageSize': '$pageSize'},
    );
    return codec.decodeNovelPage(
      NoveliaJsonReader.decodeBytes(
        response.bytes,
        errorMessage: 'Reading History page was malformed.',
      ),
    );
  }

  @override
  Future<RemoteFavoriteFolder> createFavoriteFolder(String title) async {
    final normalized = title.trim();
    if (normalized.isEmpty) throw ArgumentError.value(title, 'title');
    final response = await _request(
      'POST',
      'user/favored-web',
      json: {'title': normalized},
      retryAfterRefresh: false,
    );
    final id = utf8.decode(response.bytes).trim();
    if (id.isEmpty) {
      throw const NoveliaGatewayException(
        NoveliaGatewayFailureKind.invalidResponse,
        'Favorite folder creation returned no ID.',
      );
    }
    return RemoteFavoriteFolder(id: id, title: normalized);
  }

  @override
  Future<void> favoriteWebNovel({
    required String folderId,
    required String providerId,
    required String novelId,
  }) async {
    await _request(
      'PUT',
      'user/favored-web/${_segment(folderId)}/${_segment(providerId)}/${_segment(novelId)}',
    );
  }

  @override
  Future<void> unfavoriteWebNovel({
    required String folderId,
    required String providerId,
    required String novelId,
  }) async {
    await _request(
      'DELETE',
      'user/favored-web/${_segment(folderId)}/${_segment(providerId)}/${_segment(novelId)}',
    );
  }

  @override
  Future<void> updateReadHistory({
    required String providerId,
    required String novelId,
    required String chapterId,
  }) async {
    await _request(
      'PUT',
      'user/read-history/${_segment(providerId)}/${_segment(novelId)}',
      textBody: chapterId,
    );
  }

  void close() => _http.close();

  Future<NoveliaHttpResponse> _request(
    String method,
    String relativePath, {
    Map<String, Object?>? json,
    String? textBody,
    Map<String, String>? query,
    bool retryAfterRefresh = true,
  }) {
    final uri = NoveliaHttpClient.resolveUri(
      baseUri,
      relativePath,
      query: query,
    );
    return _http.sendGatewayRequest(
      method,
      uri,
      maximumResponseBytes: maximumResponseBytes,
      accessTokenProvider: accessTokenProvider,
      requireAuth: true,
      retryAfterRefresh: retryAfterRefresh,
      jsonBody: json,
      textBody: textBody,
      serviceName: 'account service',
      statusFailureBuilder: _statusFailure,
    );
  }

  static NoveliaGatewayException _statusFailure(int statusCode) {
    return switch (statusCode) {
      401 => const NoveliaGatewayException(
        NoveliaGatewayFailureKind.authenticationRequired,
        'The account session has expired.',
        statusCode: 401,
      ),
      403 => const NoveliaGatewayException(
        NoveliaGatewayFailureKind.forbidden,
        'The account operation was refused.',
        statusCode: 403,
      ),
      404 => const NoveliaGatewayException(
        NoveliaGatewayFailureKind.notFound,
        'The account resource was not found.',
        statusCode: 404,
      ),
      >= 500 => NoveliaGatewayException(
        NoveliaGatewayFailureKind.server,
        'The account service returned a server error.',
        statusCode: statusCode,
      ),
      _ => NoveliaGatewayException(
        NoveliaGatewayFailureKind.invalidResponse,
        'The account service returned an unexpected status.',
        statusCode: statusCode,
      ),
    };
  }

  static String _segment(String value) =>
      NoveliaHttpClient.encodeSegment(value, requireNonEmpty: true);

  static void _validatePage(int page, int pageSize) {
    if (page < 0) throw ArgumentError.value(page, 'page');
    if (pageSize <= 0 || pageSize > 100) {
      throw ArgumentError.value(pageSize, 'pageSize');
    }
  }
}
