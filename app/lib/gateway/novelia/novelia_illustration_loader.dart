import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:xml/xml.dart';

import 'novelia_gateway.dart';

abstract interface class NoveliaIllustrationLoader {
  Future<Uint8List> load(Uri uri);
}

/// Downloads the original image bytes, with the same Pixiv referrer as reading.
/// Image hosts never receive the reader's website credentials.
class HttpNoveliaIllustrationLoader implements NoveliaIllustrationLoader {
  const HttpNoveliaIllustrationLoader({
    this.timeout = const Duration(seconds: 20),
    this.maximumBytes = 32 * 1024 * 1024,
    this.allowSvg = false,
  });

  final Duration timeout;
  final int maximumBytes;
  final bool allowSvg;

  // Reuse a pooled HttpClient so multi-image chapters share TCP/TLS sessions.
  static HttpClient? _sharedClient;
  static const _forbiddenSvgElements = <String>{
    'script',
    'foreignobject',
    'iframe',
    'object',
    'embed',
    'animate',
    'set',
    'animatemotion',
    'animatetransform',
  };
  static const _safeRasterDataPrefixes = <String>[
    'data:image/png',
    'data:image/jpeg',
    'data:image/jpg',
    'data:image/gif',
    'data:image/webp',
    'data:image/avif',
    'data:image/bmp',
  ];

  HttpClient _client() {
    final client = _sharedClient ??= HttpClient()
      ..idleTimeout = const Duration(seconds: 15);
    client.connectionTimeout = timeout;
    return client;
  }

  static bool _isAllowedSvgRef(String raw) {
    final normalized = raw.replaceAll(RegExp(r'[\u0000-\u0020]+'), '').toLowerCase();
    if (normalized.startsWith('#')) return true;
    return _safeRasterDataPrefixes.any(normalized.startsWith);
  }

  @override
  Future<Uint8List> load(Uri uri) async {
    if (!const ['https', 'http'].contains(uri.scheme) || uri.host.isEmpty) {
      throw const NoveliaGatewayException(
        NoveliaGatewayFailureKind.invalidResponse,
        'Invalid illustration URL.',
      );
    }
    final client = _client();
    HttpClientRequest? request;
    try {
      final deadline = DateTime.now().add(timeout);
      Duration remaining() {
        final left = deadline.difference(DateTime.now());
        if (left <= Duration.zero) {
          throw TimeoutException('Illustration download timed out.');
        }
        return left;
      }

      request = await client.getUrl(uri).timeout(remaining());
      if (uri.host.endsWith('.pximg.net')) {
        request.headers.set(
          HttpHeaders.refererHeader,
          'https://www.pixiv.net/',
        );
      }
      final response = await request.close().timeout(remaining());
      if (response.statusCode != HttpStatus.ok) {
        await response.drain<void>().catchError((_) {});
        final kind = switch (response.statusCode) {
          404 => NoveliaGatewayFailureKind.notFound,
          403 => NoveliaGatewayFailureKind.forbidden,
          >= 500 => NoveliaGatewayFailureKind.server,
          _ => NoveliaGatewayFailureKind.network,
        };
        throw NoveliaGatewayException(
          kind,
          'Illustration download failed.',
          statusCode: response.statusCode,
        );
      }
      if (response.contentLength > maximumBytes) {
        await response.drain<void>().catchError((_) {});
        throw const FormatException('Illustration exceeds the size limit.');
      }
      final body = BytesBuilder(copy: false);
      await for (final chunk in response.timeout(remaining())) {
        if (body.length + chunk.length > maximumBytes) {
          throw const FormatException('Illustration exceeds the size limit.');
        }
        body.add(chunk);
      }
      final bytes = body.takeBytes();
      if (allowSvg &&
          utf8
              .decode(bytes.take(256).toList(), allowMalformed: true)
              .trimLeft()
              .startsWith('<')) {
        final svg = XmlDocument.parse(utf8.decode(bytes));
        final hasUnsafeNode = svg.descendants.any(
          (node) => node is XmlCDATA || node is XmlProcessing,
        );
        if (svg.rootElement.name.local.toLowerCase() != 'svg' ||
            hasUnsafeNode ||
            svg.descendants.whereType<XmlElement>().any(
              (element) =>
                  _forbiddenSvgElements.contains(
                    element.name.local.toLowerCase(),
                  ) ||
                  element.attributes.any((attribute) {
                    final name = attribute.name.local.toLowerCase();
                    if (name.startsWith('on')) return true;
                    if (const ['href', 'src'].contains(name)) {
                      return !_isAllowedSvgRef(attribute.value);
                    }
                    return false;
                  }),
            ) ||
            RegExp(
                  r'''url\(\s*(['"]?)([^)'"\s]+)\1\s*\)''',
                  caseSensitive: false,
                )
                .allMatches(svg.toXmlString())
                .any((match) => !_isAllowedSvgRef(match.group(2)!))) {
          throw const FormatException(
            'SVG is not a self-contained illustration.',
          );
        }
        return bytes;
      }
      // A 200 HTML error page or damaged image must not count as downloaded.
      final codec = await ui.instantiateImageCodec(
        bytes,
        targetWidth: 1,
        targetHeight: 1,
      );
      try {
        final frame = await codec.getNextFrame();
        frame.image.dispose();
      } finally {
        codec.dispose();
      }
      return bytes;
    } on NoveliaGatewayException {
      rethrow;
    } on TimeoutException {
      request?.abort();
      throw const NoveliaGatewayException(
        NoveliaGatewayFailureKind.timeout,
        'Illustration download timed out.',
      );
    } on FormatException {
      throw const NoveliaGatewayException(
        NoveliaGatewayFailureKind.invalidResponse,
        'Illustration response was invalid or unsafe.',
      );
    } on Object {
      throw const NoveliaGatewayException(
        NoveliaGatewayFailureKind.network,
        'Illustration could not be downloaded or decoded.',
      );
    }
  }
}
