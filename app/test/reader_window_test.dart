import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:jfzreader/core/layout/reader_window.dart';
import 'package:jfzreader/core/model/reader_models.dart';
import 'package:jfzreader/features/reader/reader_pagination.dart';
import 'package:jfzreader/features/reader/reader_screen.dart';
import 'package:jfzreader/fixtures/reader_fixture.dart';

void main() {
  testWidgets(
    'window bridge replaces stale bounds after rotating and folding',
    (tester) async {
      const channel = EventChannel(
        'io.github.troyt666.jfzreader/window_geometry',
      );
      late MockStreamHandlerEventSink native;
      tester.binding.defaultBinaryMessenger.setMockStreamHandler(
        channel,
        MockStreamHandler.inline(
          onListen: (_, events) {
            native = events;
          },
        ),
      );
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(920, 620);
      addTearDown(tester.view.resetDevicePixelRatio);
      addTearDown(tester.view.resetPhysicalSize);
      await tester.pumpWidget(
        const MaterialApp(home: ReaderWindowHost(child: SizedBox())),
      );
      native.success({
        'width': 920,
        'height': 620,
        'edge': 'right',
        'hasFold': true,
        'regions': [
          [true, 444, 0, 476, 620],
          [false, 865, 0, 920, 125],
        ],
      });
      await tester.pumpAndSettle();
      ReaderWindow state() =>
          tester.widget<ReaderWindow>(find.byType(ReaderWindow));
      expect(state().sideSlot?.top, 125);
      expect(state().fold?.width, 32);
      tester.view.physicalSize = const Size(620, 920);
      await tester.pump();
      expect(state().sideSlot, isNull);
      expect(state().fold, isNull);
      native.success({
        'width': 620,
        'height': 920,
        'edge': '',
        'hasFold': true,
        'regions': [],
      });
      await tester.pumpAndSettle();
      expect(state().useHorizontalBars, isTrue);
    },
    variant: TargetPlatformVariant.only(TargetPlatform.iOS),
  );

  test('side buttons avoid system activity, folds and the keyboard', () {
    const media = MediaQueryData(
      size: Size(440, 520),
      viewInsets: EdgeInsets.only(bottom: 80),
    );
    final regions = [
      const Rect.fromLTRB(0, 0, 80, 100),
      const Rect.fromLTRB(0, 260, 440, 300),
    ];
    final left = ReaderWindow.toolbarSlot(media, 'left', regions)!;
    expect(left.top, 100);
    expect(left.bottom, 260);
    expect(ReaderWindow.toolbarSlot(media, 'right', regions)!.top, 0);
    expect(ReaderWindow.toolbarSlot(media, '', regions), isNull);
    expect(
      ReaderWindow.toolbarSlot(media, 'left', [Offset.zero & media.size]),
      isNull,
    );
  });

  test(
    'two readable columns respect line width, fold and accessibility text',
    () {
      const duo = ReaderWindow(
        fold: Rect.fromLTRB(455.5, 0, 495.5, 669),
        child: SizedBox(),
      );
      expect(
        usesReaderParallelColumns(
          const ReaderSettings(),
          783,
          TextScaler.noScaling,
          duo.columnGap,
        ),
        isTrue,
      );
      const settings = ReaderSettings(readingWidth: 860);
      expect(
        usesReaderParallelColumns(settings, 825, TextScaler.noScaling, 48),
        isTrue,
      );
      expect(
        usesReaderParallelColumns(settings, 430, TextScaler.noScaling, 48),
        isFalse,
      );
      expect(
        usesReaderParallelColumns(
          settings,
          825,
          const TextScaler.linear(1.6),
          48,
        ),
        isFalse,
      );
      const media = MediaQueryData(size: Size(920, 620));
      const window = ReaderWindow(
        sideSlot: Rect.fromLTRB(872, 80, 920, 600),
        fold: Rect.fromLTRB(432, 0, 472, 620),
        child: SizedBox(),
      );
      final insets = window.readingInsets(media, centerOnFold: true);
      expect(
        (insets.left + media.size.width - insets.right) / 2,
        window.fold!.center.dx,
      );
      expect(window.columnGap, greaterThanOrEqualTo(window.fold!.width));
    },
  );

  test('book reclaims only the system toolbar edge', () {
    const media = MediaQueryData(
      size: Size(466, 678),
      padding: EdgeInsets.only(left: 8, right: 84),
    );
    const right = ReaderWindow(
      sideSlot: Rect.fromLTWH(400, 174, 48, 470),
      child: SizedBox(),
    );
    const left = ReaderWindow(
      sideSlot: Rect.fromLTWH(18, 174, 48, 470),
      child: SizedBox(),
    );
    expect(right.readingInsets(media), const EdgeInsets.only(left: 8));
    expect(left.readingInsets(media), const EdgeInsets.only(right: 84));
    expect(right.controlInsets(media), media.padding);
    expect(
      const ReaderWindow(child: SizedBox()).readingInsets(media),
      media.padding,
    );
  });

  testWidgets(
    'reading tools change edges and collapse without moving the page',
    (tester) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(920, 620);
      addTearDown(tester.view.resetDevicePixelRatio);
      addTearDown(tester.view.resetPhysicalSize);
      final slot = ValueNotifier<Rect?>(const Rect.fromLTRB(872, 80, 920, 580));
      addTearDown(slot.dispose);
      await tester.pumpWidget(
        MaterialApp(
          builder: (_, child) => ValueListenableBuilder(
            valueListenable: slot,
            builder: (_, value, _) =>
                ReaderWindow(sideSlot: value, child: child!),
          ),
          home: ReaderScreen(
            novel: fixtureNovel,
            themeMode: ThemeMode.light,
            onThemeModeChanged: (_) {},
            initialSettings: const ReaderSettings(
              layoutMode: ReaderLayoutMode.pages,
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      final book = find.byKey(const ValueKey('reader-stream'));
      final viewport = tester.getRect(book);
      expect(viewport.right, 920);
      expect(tester.getCenter(find.byTooltip('目录')).dx, slot.value!.center.dx);
      final controller = tester
          .widget<PageView>(find.byType(PageView))
          .controller!;
      final page = controller.page;
      await tester.tapAt(viewport.center);
      await tester.pumpAndSettle();
      expect(find.byType(ReaderSideTools), findsNothing);
      expect(tester.getRect(book), viewport);
      expect(controller.page, page);
      // The exact same point belongs to the book when the buttons are hidden.
      final catalogPoint = Offset(slot.value!.center.dx, slot.value!.top + 72);
      await tester.tapAt(catalogPoint);
      await tester.pumpAndSettle();
      expect(controller.page, page! + 1);
      final nextPage = controller.page;
      await tester.tapAt(viewport.center);
      await tester.pumpAndSettle();
      await tester.tapAt(catalogPoint);
      await tester.pumpAndSettle();
      expect(find.byType(BottomSheet), findsOneWidget);
      expect(controller.page, nextPage);
      Navigator.of(tester.element(find.byType(BottomSheet))).pop();

      await tester.pumpAndSettle();
      slot.value = const Rect.fromLTWH(0, 100, 48, 96);
      await tester.pumpAndSettle();
      expect(tester.getRect(book).left, 0);
      expect(tester.getCenter(find.byTooltip('返回')).dx, lessThan(48));
      await tester.tap(find.byTooltip('更多'));
      await tester.pumpAndSettle();
      expect(find.text('目录'), findsOneWidget);
      expect(find.text('阅读进度'), findsOneWidget);
      await tester.tap(find.text('目录'));
      await tester.pumpAndSettle();
      expect(find.byType(BottomSheet), findsOneWidget);
      Navigator.of(tester.element(find.byType(BottomSheet))).pop();
      await tester.pumpAndSettle();
      slot.value = null;
      await tester.pumpAndSettle();
      expect(find.byType(ReaderSideTools), findsNothing);
      expect(
        find.byKey(const ValueKey('reader-bottom-chrome')),
        findsOneWidget,
      );
      expect(tester.takeException(), isNull);
    },
  );
}
