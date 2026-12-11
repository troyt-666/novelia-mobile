import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:jfzreader/core/layout/reader_window.dart';
import 'package:jfzreader/core/model/reader_models.dart';
import 'package:jfzreader/features/reader/reader_screen.dart';
import 'package:jfzreader/fixtures/reader_fixture.dart';

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  testWidgets('iOS window publishes geometry to the fixture reader', (
    tester,
  ) async {
    // Exercise the storyboard/controller registration, including the empty
    // snapshot that an older SDK legitimately returns. A missing handler fails.
    const channel = EventChannel(
      'io.github.troyt666.jfzreader/window_geometry',
    );
    final first = await channel.receiveBroadcastStream().first.timeout(
      const Duration(seconds: 10),
    );
    expect(first, isA<Map>());
    final geometry = first as Map;
    if (geometry.isNotEmpty) {
      expect(geometry['width'], greaterThan(0));
      expect(geometry['height'], greaterThan(0));
      expect(geometry['edge'], isIn(['', 'left', 'right']));
      expect(geometry['regions'], isA<List>());
    }

    await tester.pumpWidget(
      MaterialApp(
        builder: (_, child) => ReaderWindowHost(child: child!),
        home: ReaderScreen(
          novel: fixtureNovel,
          initialSettings: const ReaderSettings(
            layoutMode: ReaderLayoutMode.pages,
          ),
          themeMode: ThemeMode.light,
          onThemeModeChanged: (_) {},
        ),
      ),
    );
    await tester.pumpAndSettle();
    final book = find.byKey(const ValueKey('reader-stream'));
    expect(book, findsOneWidget);
    // The stream can deliver the window snapshot after the first Flutter frame.
    if (geometry['edge'] == 'right' || geometry['edge'] == 'left') {
      for (
        var n = 0;
        n < 30 &&
            tester.widget<ReaderWindow>(find.byType(ReaderWindow)).sideSlot ==
                null;
        n++
      ) {
        await tester.pump(const Duration(milliseconds: 50));
      }
    }
    final slot = tester
        .widget<ReaderWindow>(find.byType(ReaderWindow))
        .sideSlot;
    final frame = tester.getRect(book);
    if (slot != null) {
      expect(frame.contains(slot.center), isTrue);
      expect(find.byType(ReaderSideTools), findsOneWidget);
    } else {
      expect(find.byKey(const ValueKey('reader-top-chrome')), findsOneWidget);
    }
    await tester.tapAt(frame.center);
    await tester.pumpAndSettle();
    expect(tester.getRect(book), frame);
    if (slot != null) {
      final controller = tester
          .widget<PageView>(find.byType(PageView))
          .controller!;
      final page = controller.page!;
      final onRight = slot.center.dx > frame.center.dx;
      final point = Offset(slot.center.dx, slot.top + 72);
      if (!onRight) {
        controller.jumpToPage(1);
        await tester.pumpAndSettle();
      }
      await tester.tapAt(point);
      await tester.pumpAndSettle();
      expect(controller.page, onRight ? page + 1 : 0);
      await tester.tapAt(frame.center);
      await tester.pumpAndSettle();
      final beforeMenu = controller.page;
      if (find.byTooltip('目录').evaluate().isNotEmpty) {
        await tester.tap(find.byTooltip('目录'));
        await tester.pumpAndSettle();
        expect(find.byType(BottomSheet), findsOneWidget);
        expect(controller.page, beforeMenu);
      }
    }
    expect(tester.takeException(), isNull);
  }, skip: !Platform.isIOS);
}
