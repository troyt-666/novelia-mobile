import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:jfzreader/core/layout/reader_window.dart';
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
          themeMode: ThemeMode.light,
          onThemeModeChanged: (_) {},
        ),
      ),
    );
    await tester.pumpAndSettle();
    final book = find.byKey(const ValueKey('reader-stream'));
    expect(book, findsOneWidget);
    final frame = tester.getRect(book);
    final slot = tester
        .widget<ReaderWindow>(find.byType(ReaderWindow))
        .sideSlot;
    if (slot != null) {
      expect(frame.overlaps(slot), isFalse);
      expect(find.byType(ReaderSideTools), findsOneWidget);
    } else {
      expect(find.byKey(const ValueKey('reader-top-chrome')), findsOneWidget);
    }
    await tester.tapAt(frame.center);
    await tester.pumpAndSettle();
    expect(tester.getRect(book), frame);
    expect(tester.takeException(), isNull);
  }, skip: !Platform.isIOS);
}
