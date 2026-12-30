import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:watch_app/features/reader/reader_auto_scroll.dart';

void main() {
  late ReaderAutoScroll auto;
  late ScrollController scroll;
  late PageController pages;

  Future<void> pump(WidgetTester tester, Widget child) async {
    auto = ReaderAutoScroll(vsync: tester)..speed = 10;
    addTearDown(auto.dispose);
    await tester.pumpWidget(MaterialApp(home: child));
  }

  Future<void> run(WidgetTester tester, int frames) async {
    for (var i = 0; i < frames; i++) {
      await tester.pump(const Duration(milliseconds: 16));
    }
  }

  Widget strip({double height = 20000}) {
    scroll = ScrollController(initialScrollOffset: 500);
    addTearDown(scroll.dispose);
    return SingleChildScrollView(
      controller: scroll,
      child: SizedBox(height: height),
    );
  }

  testWidgets('preview moves, stays near, and goes back', (tester) async {
    await pump(tester, strip());
    auto.beginPreview(scroll: scroll);
    var furthest = 0.0;
    var moved = false;
    scroll.addListener(() {
      expect(auto.previewing, isTrue, reason: 'listeners must ignore this');
      moved = true;
      if (scroll.offset > furthest) furthest = scroll.offset;
    });
    await run(tester, 600);
    expect(moved, isTrue);
    expect(furthest, lessThanOrEqualTo(500 + 600 * 1.5));
    auto.endPreview();
    expect(scroll.offset, 500);
    expect(auto.previewing, isFalse);
    expect(auto.running.value, isFalse);
    await run(tester, 30);
    expect(scroll.offset, 500, reason: 'nothing keeps scrolling');
  });

  testWidgets('preview turns pages and goes back', (tester) async {
    pages = PageController(initialPage: 3);
    addTearDown(pages.dispose);
    await pump(
      tester,
      PageView(controller: pages, children: List.filled(20, const SizedBox())),
    );
    auto.beginPreview(pages: pages);
    var furthest = 3;
    for (var i = 0; i < 700; i++) {
      await tester.pump(const Duration(milliseconds: 16));
      if (pages.page!.round() > furthest) furthest = pages.page!.round();
    }
    expect(furthest, 5);
    auto.endPreview();
    await tester.pump();
    expect(pages.page, 3);
  });

  testWidgets('a running auto-scroll carries on after the preview', (
    tester,
  ) async {
    await pump(tester, strip());
    auto.start(controller: scroll);
    await run(tester, 60);
    final place = scroll.offset;
    auto.beginPreview(scroll: scroll);
    await run(tester, 60);
    auto.endPreview();
    expect(scroll.offset, place);
    await run(tester, 60);
    expect(scroll.offset, greaterThan(place));
    auto.stop();
  });

  testWidgets('hold keeps it on, and a touch does not undo it', (tester) async {
    await pump(tester, strip());
    auto.start(controller: scroll);
    await run(tester, 30);
    auto.hold();
    final at = scroll.offset;
    auto
      ..pauseForTouch()
      ..resumeAfterTouch();
    await tester.pump(const Duration(seconds: 1));
    await run(tester, 30);
    expect(scroll.offset, at);
    expect((auto.running.value, auto.held), (true, true));
    auto.start(controller: scroll);
    await run(tester, 30);
    expect(auto.held, isFalse);
    expect(scroll.offset, greaterThan(at));
    auto.stop();
  });

  testWidgets('reaching the end holds instead of switching off', (
    tester,
  ) async {
    await pump(tester, strip(height: 1300));
    auto.start(controller: scroll);
    await run(tester, 200);
    expect(scroll.offset, scroll.position.maxScrollExtent);
    expect((auto.running.value, auto.held), (true, true));
    auto.stop();
  });
}
