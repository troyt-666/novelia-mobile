import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:webview_flutter/webview_flutter.dart';

import '../../core/layout/reader_window.dart';
import '../../gateway/novelia/novelia_gateway.dart';
import '../../gateway/novelia/novelia_wenku_gateway.dart';
import '../reader/reader_volume_keys.dart';
import 'wenku_epub_document.dart';
import 'wenku_epub_store.dart';

@visibleForTesting
String? wenkuReaderActionForKey(LogicalKeyboardKey key) {
  if (key == LogicalKeyboardKey.arrowLeft) return 'previous';
  if (key == LogicalKeyboardKey.arrowRight) return 'next';
  return null;
}

class WenkuReaderScreen extends StatefulWidget {
  const WenkuReaderScreen({
    required this.document,
    required this.title,
    required this.order,
    this.initialPosition,
    this.onPositionChanged,
    super.key,
  });

  final WenkuEpubDocument document;
  final String title;
  final WenkuBilingualOrder? order;
  final WenkuReadingPosition? initialPosition;
  final Future<void> Function(WenkuReadingPosition position)? onPositionChanged;

  @override
  State<WenkuReaderScreen> createState() => _WenkuReaderScreenState();
}

class _WenkuReaderScreenState extends State<WenkuReaderScreen> {
  WebViewController? _controller;
  WenkuEpubDocument? _document;
  Object? _failure;
  String? _failureDetails;
  var _generation = 0;
  var _spineGeneration = 0;
  var _dispatchedSpineGeneration = 0;
  var _spineIndex = 0;
  var _localFraction = 0.0;
  var _overallProgress = 0.0;
  var _fontSize = 18.0;
  var _palette = WenkuEpubPalette.automatic;
  var _japaneseOpacity = .68;
  var _loading = true;
  var _controlsVisible = true;
  var _fontMenuVisible = false;
  var _turningPage = false;
  Brightness? _lastBrightness;
  String? _pendingFragment;
  var _awaitingRestore = true;
  var _exiting = false;
  Future<void> _positionWrites = Future.value();

  @override
  void initState() {
    super.initState();
    final saved = widget.initialPosition;
    if (saved != null &&
        saved.spineIndex >= 0 &&
        saved.spineIndex < widget.document.spineLength) {
      _spineIndex = saved.spineIndex;
      _localFraction = saved.fraction.clamp(0, 1);
      final length = widget.document.spineLength;
      if (length > 0) {
        _overallProgress = ((_spineIndex + _localFraction) / length)
            .clamp(0, 1)
            .toDouble();
      }
    }
    _initialize();
  }

  @override
  void dispose() {
    _exiting = true;
    final controller = _controller;
    if (controller != null) {
      unawaited(
        controller.removeJavaScriptChannel('ReaderBridge').catchError((_) {}),
      );
    }
    super.dispose();
  }

  bool _sideTools = false;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final side = ReaderWindow.of(context)?.sideSlot != null;
    if (_sideTools != side) {
      _sideTools = side;
      if (!_loading) unawaited(_applyBookMargins());
    }
    final brightness = Theme.of(context).brightness;
    final changed = _lastBrightness != null && _lastBrightness != brightness;
    _lastBrightness = brightness;
    if (changed && _palette == WenkuEpubPalette.automatic) {
      unawaited(_applyAppearance());
    }
  }

  void _initialize() {
    final generation = ++_generation;
    _spineGeneration++;
    setState(() {
      _failure = null;
      _failureDetails = null;
      _loading = true;
    });
    try {
      final document = widget.document;
      final controller = WebViewController()
        ..setJavaScriptMode(JavaScriptMode.unrestricted)
        ..addJavaScriptChannel(
          'ReaderBridge',
          onMessageReceived: _onReaderMessage,
        )
        ..setNavigationDelegate(
          NavigationDelegate(
            onNavigationRequest: (request) {
              final uri = Uri.tryParse(request.url);
              return uri != null && uri.scheme == 'about'
                  ? NavigationDecision.navigate
                  : NavigationDecision.prevent;
            },
            onPageFinished: (_) {
              if (generation == _generation &&
                  _dispatchedSpineGeneration == _spineGeneration) {
                unawaited(_restoreWithinSpine());
              }
            },
            onWebResourceError: (error) {
              // WebKit reports a cancelled provisional navigation as -999
              // when loadHtmlString replaces about:blank. The replacement
              // page still completes and must not become a reader failure.
              if (error.errorCode == -999 ||
                  error.isForMainFrame != true ||
                  generation != _generation) {
                return;
              }
              _showFailure(
                StateError(error.description),
                details: '${error.description} (${error.errorCode})',
              );
            },
          ),
        );
      setState(() {
        _document = document;
        _controller = controller;
      });
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _loadSpine(fraction: _localFraction);
      });
    } on Object catch (error) {
      _showFailure(error);
    }
  }

  void _showFailure(Object error, {String? details}) {
    if (!mounted) return;
    setState(() {
      _failure = error;
      _failureDetails = details ?? _failureMessage(error);
      _loading = false;
      _controlsVisible = true;
      _fontMenuVisible = false;
    });
  }

  void _onReaderMessage(JavaScriptMessage message) {
    if (_exiting || !mounted) return;
    try {
      final value = jsonDecode(message.message);
      if (value is! Map) return;
      final gen = value['gen'];
      if (gen is num && gen.toInt() != _spineGeneration) return;
      final action = value['action'];
      if (action == 'next') {
        unawaited(_next());
        return;
      }
      if (action == 'previous') {
        unawaited(_previous());
        return;
      }
      if (value['tap'] == true) {
        if (mounted) {
          setState(() {
            _controlsVisible = !_controlsVisible;
            _fontMenuVisible = false;
          });
        }
        return;
      }
      if (value['ready'] == true && mounted && _loading) {
        setState(() => _loading = false);
      }
      if (_awaitingRestore ||
          value['ready'] != true ||
          value['fraction'] is! num) {
        return;
      }
      final fraction = (value['fraction'] as num)
          .toDouble()
          .clamp(0, 1)
          .toDouble();
      final length = _document?.spineLength ?? 1;
      if (!mounted) return;
      setState(() {
        _localFraction = fraction;
        _overallProgress = ((_spineIndex + fraction) / length)
            .clamp(0, 1)
            .toDouble();
      });
      final save = widget.onPositionChanged;
      if (save != null) {
        final position = WenkuReadingPosition(
          spineIndex: _spineIndex,
          fraction: fraction,
        );
        // Keep disk writes ordered even when the reader turns pages quickly.
        _positionWrites = _positionWrites
            .then((_) => save(position))
            .catchError((Object _) {});
      }
    } on FormatException {
      // Ignore malformed messages from the isolated document host.
    }
  }

  Future<void> _loadSpine({double fraction = 0, String? fragment}) async {
    final controller = _controller;
    final document = _document;
    if (controller == null || document == null) return;
    final generation = ++_spineGeneration;
    _awaitingRestore = true;
    setState(() {
      _loading = true;
      _failure = null;
      _localFraction = fraction.clamp(0, 1);
      _pendingFragment = fragment;
    });
    try {
      final html = await document.htmlForSpineAsync(
        _spineIndex,
        dark: Theme.of(context).brightness == Brightness.dark,
        fontSize: _fontSize,
        japaneseFirst: widget.order == null
            ? null
            : widget.order == WenkuBilingualOrder.japaneseFirst,
        palette: _palette,
        japaneseOpacity: _japaneseOpacity,
        spineGeneration: generation,
      );
      if (!mounted || generation != _spineGeneration) return;
      _dispatchedSpineGeneration = generation;
      await controller.loadHtmlString(html);
    } on Object catch (error) {
      if (!mounted || generation != _spineGeneration) return;
      _showFailure(error);
    }
  }

  Future<void> _applyBookMargins() async {
    try {
      await _controller?.runJavaScript(
        "window.readerUseSideTools?.(${_sideTools ? 'true' : 'false'});",
      );
    } on Object {
      // Ignore transient races while a spine is being replaced.
    }
  }

  Future<void> _restoreWithinSpine() async {
    final controller = _controller;
    if (controller == null) return;
    final generation = _spineGeneration;
    try {
      await _applyBookMargins();
      if (!mounted || generation != _spineGeneration) return;
      final fragment = _pendingFragment;
      if (fragment != null) {
        await controller.runJavaScript(
          'readerSetFragment(${jsonEncode(fragment)});',
        );
        if (generation == _spineGeneration) _pendingFragment = null;
      } else {
        await controller.runJavaScript('readerSetFraction($_localFraction);');
      }
      // Re-sync side-tools margin if ReaderWindow updated while awaiting JS.
      if (mounted && generation == _spineGeneration) {
        await _applyBookMargins();
      }
    } on Object {
      // Do not leave _awaitingRestore stuck permanently if WebView raced.
    } finally {
      if (generation == _spineGeneration) _awaitingRestore = false;
    }
  }

  WenkuEpubColors _resolvedColors() => _palette.resolve(
    systemDark: Theme.of(context).brightness == Brightness.dark,
  );

  Future<void> _applyAppearance() async {
    final controller = _controller;
    if (controller == null) return;
    final colors = _resolvedColors();
    try {
      await controller.runJavaScript(
        'readerSetAppearance('
        '${jsonEncode(colors.background)},'
        '${jsonEncode(colors.foreground)},'
        '$_japaneseOpacity);',
      );
    } on Object {
      // A theme change may race a spine replacement. The next document load
      // receives the same values in its initial CSS.
    }
  }

  KeyEventResult _handleKeyEvent(FocusNode _, KeyEvent event) {
    if (event is! KeyDownEvent && event is! KeyRepeatEvent) {
      return KeyEventResult.ignored;
    }
    final action = wenkuReaderActionForKey(event.logicalKey);
    if (action == null) return KeyEventResult.ignored;
    unawaited(action == 'next' ? _next() : _previous());
    return KeyEventResult.handled;
  }

  Future<void> _next() async {
    if (_turningPage) return;
    final controller = _controller;
    final document = _document;
    if (controller == null || document == null) return;
    _turningPage = true;
    try {
      final result = await controller.runJavaScriptReturningResult(
        'readerNext();',
      );
      if (_jsString(result) != 'boundary') return;
      if (_spineIndex + 1 >= document.spineLength) return;
      setState(() => _spineIndex += 1);
      await _loadSpine();
    } on Object {
      // Ignore transient WebView teardown/navigation races.
    } finally {
      _turningPage = false;
    }
  }

  Future<void> _previous() async {
    if (_turningPage) return;
    final controller = _controller;
    if (controller == null) return;
    _turningPage = true;
    try {
      final result = await controller.runJavaScriptReturningResult(
        'readerPrevious();',
      );
      if (_jsString(result) != 'boundary' || _spineIndex <= 0) return;
      setState(() => _spineIndex -= 1);
      await _loadSpine(fraction: 1);
    } on Object {
      // Ignore transient WebView teardown/navigation races.
    } finally {
      _turningPage = false;
    }
  }

  static String _jsString(Object value) {
    final text = value.toString();
    if (text.length >= 2 && text.startsWith('"') && text.endsWith('"')) {
      return text.substring(1, text.length - 1);
    }
    return text;
  }

  void _showContents() {
    final document = _document;
    if (document == null) return;
    setState(() => _fontMenuVisible = false);
    showModalBottomSheet<void>(
      context: context,
      showDragHandle: true,
      builder: (context) => SafeArea(
        child: ListView(
          children: [
            for (final entry in document.toc)
              ListTile(
                title: Text(entry.title),
                onTap: () {
                  Navigator.pop(context);
                  setState(() => _spineIndex = entry.spineIndex);
                  _loadSpine(fragment: entry.fragment);
                },
              ),
          ],
        ),
      ),
    );
  }

  Future<void> _setFontSize(double fontSize) async {
    setState(() {
      _fontSize = fontSize;
      _fontMenuVisible = false;
    });
    final controller = _controller;
    if (controller == null || _loading) {
      await _loadSpine(fraction: _localFraction);
      return;
    }
    try {
      await controller.runJavaScript('window.readerSetFontSize?.($_fontSize);');
    } on Object {
      if (mounted) await _loadSpine(fraction: _localFraction);
    }
  }

  void _setPalette(WenkuEpubPalette palette) {
    setState(() => _palette = palette);
    unawaited(_applyAppearance());
  }

  void _setJapaneseOpacity(double opacity) {
    setState(() => _japaneseOpacity = opacity);
    unawaited(_applyAppearance());
  }

  Future<void> _seek(double value) async {
    final document = _document;
    if (document == null || document.spineLength == 0) return;
    final clamped = value.clamp(0.0, 1.0).toDouble();
    final int index;
    final double fraction;
    if (clamped >= 1.0) {
      index = document.spineLength - 1;
      fraction = 1.0;
    } else {
      final scaled = clamped * document.spineLength;
      index = scaled.floor().clamp(0, document.spineLength - 1);
      fraction = (scaled - index).clamp(0.0, 1.0).toDouble();
    }
    setState(() {
      _overallProgress = clamped;
      _spineIndex = index;
    });
    await _loadSpine(fraction: fraction);
  }

  @override
  Widget build(BuildContext context) {
    final media = MediaQuery.of(context);
    final window = ReaderWindow.of(context);
    final slot = window?.sideSlot;
    final insets =
        window?.readingInsets(media) ??
        EdgeInsets.only(left: media.padding.left, right: media.padding.right);
    final colors = Theme.of(context).colorScheme;
    final readerColors = _resolvedColors();
    final reader = Focus(
      autofocus: true,
      onKeyEvent: _handleKeyEvent,
      child: Scaffold(
        backgroundColor: _colorFromHex(readerColors.background),
        body: Stack(
          fit: StackFit.expand,
          children: [
            if (_failure != null)
              Positioned.fill(
                child: _ReaderFailure(
                  details: _failureDetails,
                  onRetry: _initialize,
                ),
              )
            else ...[
              if (_controller != null)
                Positioned.fill(
                  left: insets.left,
                  right: insets.right,
                  top: slot == null ? 0 : media.padding.top,
                  bottom: slot == null ? 0 : media.padding.bottom,
                  child: WebViewWidget(controller: _controller!),
                ),
              if (_loading)
                Positioned.fill(
                  child: ColoredBox(
                    color: _colorFromHex(readerColors.background),
                    child: const Center(child: CircularProgressIndicator()),
                  ),
                ),
            ],
            if (slot != null && _controlsVisible && !_fontMenuVisible)
              ReaderSideTools(
                slot: slot,
                actions: [
                  (
                    label: '返回',
                    icon: Icons.arrow_back,
                    invoke: () => Navigator.maybePop(context),
                  ),
                  if (_failure == null) ...[
                    (label: '目录', icon: Icons.toc, invoke: _showContents),
                    (
                      label: '阅读设置',
                      icon: Icons.text_fields,
                      invoke: () => setState(() => _fontMenuVisible = true),
                    ),
                  ],
                ],
                overflow: [
                  if (_failure == null)
                    (
                      label: '阅读进度',
                      icon: Icons.menu_book,
                      invoke: () async {
                        final progress = await showReaderProgress(
                          context,
                          title: widget.title,
                          value: _overallProgress,
                          maximum: 1,
                          label: (n) => '${(n * 100).round()}%',
                        );
                        if (mounted && progress != null) await _seek(progress);
                      },
                    ),
                ],
              ),
            if (slot == null)
              Positioned(
                top: 0,
                left: 0,
                right: 0,
                child: IgnorePointer(
                  ignoring: !_controlsVisible,
                  child: AnimatedOpacity(
                    opacity: _controlsVisible ? 1 : 0,
                    duration: const Duration(milliseconds: 160),
                    child: SafeArea(
                      bottom: false,
                      child: Material(
                        color: colors.surfaceContainer.withValues(alpha: .96),
                        child: SizedBox(
                          height: 64,
                          child: Row(
                            children: [
                              const BackButton(),
                              Expanded(
                                child: Text(
                                  widget.title,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: Theme.of(context).textTheme.titleLarge,
                                ),
                              ),
                              IconButton(
                                tooltip: '目录',
                                onPressed: _showContents,
                                icon: const Icon(Icons.toc),
                              ),
                              const SizedBox(width: 8),
                            ],
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            if (_failure == null && slot == null)
              Positioned(
                left: 0,
                right: 0,
                bottom: 0,
                child: IgnorePointer(
                  ignoring: !_controlsVisible,
                  child: AnimatedOpacity(
                    opacity: _controlsVisible ? 1 : 0,
                    duration: const Duration(milliseconds: 160),
                    child: SafeArea(
                      top: false,
                      child: Material(
                        color: colors.surfaceContainer.withValues(alpha: .96),
                        child: SizedBox(
                          height: 64,
                          child: Padding(
                            padding: const EdgeInsets.fromLTRB(12, 4, 12, 8),
                            child: Row(
                              children: [
                                Expanded(
                                  child: Slider(
                                    value: _overallProgress,
                                    onChanged: (value) => setState(
                                      () => _overallProgress = value,
                                    ),
                                    onChangeEnd: _seek,
                                  ),
                                ),
                                Text('${(_overallProgress * 100).round()}%'),
                                IconButton(
                                  key: const ValueKey(
                                    'wenku-reader-settings-button',
                                  ),
                                  tooltip: '阅读设置',
                                  onPressed: () => setState(
                                    () => _fontMenuVisible = !_fontMenuVisible,
                                  ),
                                  icon: const Icon(Icons.text_fields),
                                ),
                              ],
                            ),
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            if (_fontMenuVisible && _failure == null)
              Positioned.fill(
                child: WenkuReaderSettingsOverlay(
                  currentFontSize: _fontSize,
                  palette: _palette,
                  japaneseOpacity: _japaneseOpacity,
                  onDismiss: () => setState(() => _fontMenuVisible = false),
                  onFontSizeSelected: _setFontSize,
                  onPaletteSelected: _setPalette,
                  onJapaneseOpacitySelected: _setJapaneseOpacity,
                ),
              ),
          ],
        ),
      ),
    );
    return PopScope<void>(
      onPopInvokedWithResult: (didPop, _) {
        // Closing a native view can emit resize/scroll events. They are not
        // reading activity and must not overwrite the last visible page.
        if (didPop) _exiting = true;
      },
      child: ReaderVolumeKeys(
        enabled: !_loading && _failure == null && !_fontMenuVisible,
        onPrevious: () => unawaited(_previous()),
        onNext: () => unawaited(_next()),
        child: reader,
      ),
    );
  }
}

@visibleForTesting
class WenkuReaderSettingsOverlay extends StatelessWidget {
  const WenkuReaderSettingsOverlay({
    required this.currentFontSize,
    required this.palette,
    required this.japaneseOpacity,
    required this.onDismiss,
    required this.onFontSizeSelected,
    required this.onPaletteSelected,
    required this.onJapaneseOpacitySelected,
    super.key,
  });

  final double currentFontSize;
  final WenkuEpubPalette palette;
  final double japaneseOpacity;
  final VoidCallback onDismiss;
  final ValueChanged<double> onFontSizeSelected;
  final ValueChanged<WenkuEpubPalette> onPaletteSelected;
  final ValueChanged<double> onJapaneseOpacitySelected;

  @override
  Widget build(BuildContext context) {
    final window = ReaderWindow.of(context);
    final slot = window?.sideSlot;
    return Stack(
      children: [
        Positioned.fill(
          child: ModalBarrier(onDismiss: onDismiss, semanticsLabel: '关闭阅读设置'),
        ),
        Positioned.fill(
          child: DisplayFeatureSubScreen(
            anchorPoint: slot?.center,
            child: Builder(
              builder: (subContext) {
                final subMedia = MediaQuery.of(subContext);
                final insets = window?.controlInsets(subMedia) ?? subMedia.padding;
                final slotOnLeft =
                    slot != null && slot.center.dx < subMedia.size.width / 2;
                return Padding(
                  padding: EdgeInsets.fromLTRB(
                    insets.left + 12,
                    subMedia.padding.top + 12,
                    insets.right + 12,
                    subMedia.padding.bottom + (slot != null ? 12 : 72),
                  ),
                  child: Align(
                    alignment: slotOnLeft
                        ? Alignment.bottomLeft
                        : Alignment.bottomRight,
                    child: _buildPanel(subContext),
                  ),
                );
              },
            ),
          ),
        ),
      ],
    );
  }

  static double _nearestOpacityPreset(double value) {
    const presets = [.45, .68, .9];
    var best = presets.first;
    var bestDelta = (value - best).abs();
    for (final preset in presets.skip(1)) {
      final delta = (value - preset).abs();
      if (delta < bestDelta) {
        best = preset;
        bestDelta = delta;
      }
    }
    return best;
  }

  Widget _buildPanel(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    return Material(
      elevation: 8,
      color: colors.surfaceContainerHigh,
      borderRadius: BorderRadius.circular(12),
      clipBehavior: Clip.antiAlias,
      child: ConstrainedBox(
        constraints: BoxConstraints(
          maxWidth: 292,
          maxHeight: MediaQuery.sizeOf(context).height * .72,
        ),
        child: SingleChildScrollView(
            padding: const EdgeInsets.fromLTRB(16, 14, 16, 12),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text('阅读设置', style: Theme.of(context).textTheme.titleMedium),
                const SizedBox(height: 14),
                Text('背景', style: Theme.of(context).textTheme.labelLarge),
                const SizedBox(height: 8),
                Wrap(
                  spacing: 7,
                  runSpacing: 4,
                  children: [
                    for (final option in WenkuEpubPalette.values)
                      ChoiceChip(
                        key: ValueKey('wenku-reader-palette-${option.name}'),
                        label: Text(option.label),
                        selected: palette == option,
                        onSelected: (_) => onPaletteSelected(option),
                      ),
                  ],
                ),
                const SizedBox(height: 16),
                Text('日文原文', style: Theme.of(context).textTheme.labelLarge),
                const SizedBox(height: 8),
                SegmentedButton<double>(
                  key: const ValueKey('wenku-reader-japanese-opacity'),
                  showSelectedIcon: false,
                  segments: const [
                    ButtonSegment(value: .45, label: Text('弱')),
                    ButtonSegment(value: .68, label: Text('标准')),
                    ButtonSegment(value: .9, label: Text('清晰')),
                  ],
                  selected: {_nearestOpacityPreset(japaneseOpacity)},
                  onSelectionChanged: (value) =>
                      onJapaneseOpacitySelected(value.single),
                ),
                const SizedBox(height: 12),
                const Divider(),
                Text('字号', style: Theme.of(context).textTheme.labelLarge),
                for (final option in const <(double, String)>[
                  (15, '小字号'),
                  (18, '标准字号'),
                  (22, '大字号'),
                  (26, '特大字号'),
                ])
                  ListTile(
                    dense: true,
                    contentPadding: EdgeInsets.zero,
                    leading: Icon(
                      currentFontSize == option.$1
                          ? Icons.radio_button_checked
                          : Icons.radio_button_unchecked,
                      size: 20,
                    ),
                    title: Text(option.$2),
                    onTap: () => onFontSizeSelected(option.$1),
                  ),
              ],
            ),
          ),
      ),
    );
  }
}

Color _colorFromHex(String value) =>
    Color(int.parse(value.substring(1), radix: 16) | 0xff000000);

String _failureMessage(Object error) {
  if (error is NoveliaGatewayException) return error.message;
  return '$error';
}

class _ReaderFailure extends StatelessWidget {
  const _ReaderFailure({required this.onRetry, this.details});

  final VoidCallback onRetry;
  final String? details;

  @override
  Widget build(BuildContext context) => Center(
    child: Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        const Icon(Icons.broken_image_outlined, size: 42),
        const SizedBox(height: 12),
        const Text('EPUB 载入失败'),
        if (details != null && details!.isNotEmpty) ...[
          const SizedBox(height: 8),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 24),
            child: SelectableText(
              details!,
              textAlign: TextAlign.center,
              style: Theme.of(context).textTheme.bodySmall,
            ),
          ),
        ],
        const SizedBox(height: 14),
        FilledButton.tonal(onPressed: onRetry, child: const Text('重试')),
      ],
    ),
  );
}
