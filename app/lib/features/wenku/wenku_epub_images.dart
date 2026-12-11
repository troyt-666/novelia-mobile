import 'dart:convert';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:xml/xml.dart';

import '../../gateway/novelia/novelia_illustration_loader.dart';
import 'wenku_epub_document.dart';

/// Embed external illustrations in the publication itself. Data URIs also work
/// in inline styles and SVG image elements without inventing manifest paths.
class WenkuEpubImages {
  WenkuEpubImages(Uint8List bytes) : _sourceBytes = bytes {
    // Apply the reader's entry-count, expanded-size and path validation first.
    WenkuEpubDocument.parse(bytes);
    _archive = ZipDecoder().decodeBytes(bytes, verify: true);
    for (final file in _archive) {
      if (!file.isFile) continue;
      final content = file.content;
      _expandedBytes += content.length;
      final lower = file.name.toLowerCase();
      if (lower.endsWith('.css')) {
        _css[file.name] = utf8.decode(content, allowMalformed: true);
        _collectCss(_css[file.name]!);
      } else if (const [
        '.xhtml',
        '.html',
        '.htm',
        '.svg',
      ].any(lower.endsWith)) {
        final XmlDocument document;
        try {
          document = XmlDocument.parse(
            utf8.decode(content, allowMalformed: true),
          );
        } on XmlException {
          // Skip non-XML HTML fragments rather than failing the whole EPUB.
          continue;
        }
        _documents[file.name] = document;
        for (final element in document.descendants.whereType<XmlElement>()) {
          final name = element.name.local.toLowerCase();
          for (final attr in element.attributes) {
            final key = attr.name.local.toLowerCase();
            if ((name == 'img' && key == 'src') ||
                (name == 'image' && key == 'href') ||
                key == 'poster' ||
                (name == 'object' && key == 'data')) {
              _collect(attr.value);
            }
            if ((name == 'img' || name == 'source') && key == 'srcset') {
              for (final candidate in _srcset(attr.value)) {
                _collect(candidate.$1);
              }
            }
            if (key == 'style') _collectCss(attr.value);
          }
          if (name == 'style') _collectCss(element.innerText);
        }
      }
    }
  }

  final Uint8List _sourceBytes;
  late final Archive _archive;
  int _expandedBytes = 0;
  final _documents = <String, XmlDocument>{};
  final _css = <String, String>{};
  final _urls = <String, Uri>{};
  final _referenceCounts = <String, int>{};
  int get missingCount => _urls.length;
  static final _cssUrl = RegExp(r'''url\(\s*(['"]?)([^)'"\s]+)\1\s*\)''');

  void _collect(String value) {
    final uri = Uri.tryParse(value.startsWith('//') ? 'https:$value' : value);
    if (uri != null &&
        const ['http', 'https'].contains(uri.scheme) &&
        uri.host.isNotEmpty) {
      _urls[value] = uri;
      _referenceCounts[value] = (_referenceCounts[value] ?? 0) + 1;
    }
  }

  void _collectCss(String css) {
    for (final match in _cssUrl.allMatches(css)) {
      final value = match.group(2)!;
      // Fonts are separate publication resources, not illustrations.
      if (RegExp(
        r'\.(woff2?|ttf|otf|eot)(\?|$)',
        caseSensitive: false,
      ).hasMatch(value)) {
        continue;
      }
      _collect(value);
    }
  }

  static List<(String, String)> _srcset(String value) {
    final entries = <(String, String)>[];
    var rest = value.trim();
    while (rest.isNotEmpty) {
      rest = rest.replaceFirst(RegExp(r'^[,\s]+'), '');
      if (rest.isEmpty) break;
      final match =
          (rest.startsWith('data:')
                  ? RegExp(r'^data:[^,]*,[^\s,]+')
                  : RegExp(r'^[^\s,]+'))
              .firstMatch(rest);
      if (match == null) break;
      final url = match.group(0)!;
      rest = rest.substring(match.end);
      final comma = rest.indexOf(',');
      final descriptor = comma < 0
          ? rest.trim()
          : rest.substring(0, comma).trim();
      entries.add((url, descriptor));
      rest = comma < 0 ? '' : rest.substring(comma + 1);
    }
    return entries;
  }

  Future<({Uint8List bytes, int missing})> download(
    NoveliaIllustrationLoader loader, {
    void Function()? checkCancelled,
  }) async {
    final replacements = <String, String>{};
    final fetched = <Uri, String>{};
    var expanded = _expandedBytes;
    for (final entry in _urls.entries) {
      checkCancelled?.call();
      try {
        var data = fetched[entry.value];
        if (data == null) {
          final bytes = await loader.load(entry.value);
          data = 'data:${_mime(bytes)};base64,${base64Encode(bytes)}';
          fetched[entry.value] = data;
        }
        expanded += data.length * _referenceCounts[entry.key]!;
        if (expanded > WenkuEpubDocument.maximumExpandedBytes) break;
        replacements[entry.key] = data;
      } on Object {
        // Keep downloaded text and successful images; continue trying other
        // images so one broken URL does not starve the remaining illustrations.
        continue;
      }
    }
    checkCancelled?.call();
    if (replacements.isEmpty) {
      return (bytes: _sourceBytes, missing: _urls.length);
    }
    final sourceBytes = _sourceBytes;
    final bytes = await Isolate.run(
      () => _repackWithReplacements(sourceBytes, replacements),
    );
    return (bytes: bytes, missing: _urls.length - replacements.length);
  }

  static Uint8List _repackWithReplacements(
    Uint8List sourceBytes,
    Map<String, String> replacements,
  ) {
    final archive = ZipDecoder().decodeBytes(sourceBytes, verify: true);
    String css(String value) => value.replaceAllMapped(_cssUrl, (match) {
      final replacement = replacements[match.group(2)];
      return replacement == null ? match.group(0)! : 'url("$replacement")';
    });
    final output = Archive();
    ArchiveFile? mimetypeFile;
    final pendingFiles = <ArchiveFile>[];
    for (final file in archive) {
      if (!file.isFile) {
        pendingFiles.add(file);
        continue;
      }
      final lower = file.name.toLowerCase();
      if (file.name == 'mimetype') {
        final content = file.content;
        mimetypeFile = ArchiveFile.noCompress(file.name, content.length, content);
        continue;
      }
      if (lower.endsWith('.css')) {
        final rewritten = css(utf8.decode(file.content, allowMalformed: true));
        pendingFiles.add(ArchiveFile.string(file.name, rewritten));
      } else if (const [
        '.xhtml',
        '.html',
        '.htm',
        '.svg',
      ].any(lower.endsWith)) {
        XmlDocument? document;
        try {
          document = XmlDocument.parse(
            utf8.decode(file.content, allowMalformed: true),
          );
        } on XmlException {
          pendingFiles.add(file);
          continue;
        }
        for (final element in document.descendants.whereType<XmlElement>().toList()) {
          final elemName = element.name.local.toLowerCase();
          for (final attr in element.attributes) {
            final attrName = attr.name.local.toLowerCase();
            if (attrName == 'style') {
              attr.value = css(attr.value);
            } else if (attrName == 'srcset') {
              attr.value = [
                for (final candidate in _srcset(attr.value))
                  '${replacements[candidate.$1] ?? candidate.$1} ${candidate.$2}'
                      .trim(),
              ].join(', ');
            } else if (replacements.containsKey(attr.value) &&
                ((elemName == 'img' && attrName == 'src') ||
                    (elemName == 'image' && attrName == 'href') ||
                    attrName == 'poster' ||
                    (elemName == 'object' && attrName == 'data'))) {
              attr.value = replacements[attr.value]!;
            }
          }
          if (elemName == 'style') {
            final rewritten = css(element.innerText);
            element.children
              ..clear()
              ..add(XmlText(rewritten));
          }
        }
        pendingFiles.add(ArchiveFile.string(file.name, document.toXmlString()));
      } else {
        pendingFiles.add(file);
      }
    }
    if (mimetypeFile != null) output.addFile(mimetypeFile);
    for (final file in pendingFiles) {
      output.addFile(file);
    }
    final bytes = Uint8List.fromList(ZipEncoder().encode(output));
    WenkuEpubDocument.parse(bytes);
    return bytes;
  }

  static String _mime(Uint8List bytes) {
    if (utf8
        .decode(bytes.take(256).toList(), allowMalformed: true)
        .trimLeft()
        .startsWith('<')) {
      return 'image/svg+xml';
    }
    if (bytes.length >= 4 && bytes[0] == 0x89 && bytes[1] == 0x50) {
      return 'image/png';
    }
    if (bytes.length >= 3 && bytes[0] == 0xff && bytes[1] == 0xd8) {
      return 'image/jpeg';
    }
    if (bytes.length >= 4 &&
        ascii.decode(bytes.sublist(0, 3), allowInvalid: true) == 'GIF') {
      return 'image/gif';
    }
    if (bytes.length >= 12 &&
        ascii.decode(bytes.sublist(8, 12), allowInvalid: true) == 'WEBP') {
      return 'image/webp';
    }
    if (bytes.length >= 12 &&
        ascii
            .decode(bytes.sublist(4, 12), allowInvalid: true)
            .contains('avif')) {
      return 'image/avif';
    }
    return 'image/bmp';
  }
}
