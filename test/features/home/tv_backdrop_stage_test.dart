import 'dart:async';
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:watch_app/core/di/injector.dart';
import 'package:watch_app/core/metadata/title_logo_service.dart';
import 'package:watch_app/core/models/media_item.dart';
import 'package:watch_app/core/models/provider_info.dart';
import 'package:watch_app/features/home/home_screen_tv.dart';

/// Answers each title's backdrop lookup when the test says so.
class _FakeLogos implements TitleLogoService {
  final banners = <String, Completer<String?>>{};

  Completer<String?> of(String url) =>
      banners.putIfAbsent(url, Completer<String?>.new);

  @override
  String? cachedLogoFor(MediaItem item) => null;

  @override
  Future<String?> logoFor(MediaItem item) async => null;

  @override
  Future<String?> bannerFor(MediaItem item) => of(item.url).future;

  @override
  dynamic noSuchMethod(Invocation i) => super.noSuchMethod(i);
}

/// A picture that finishes loading when [ready] completes.
class _FakeImage extends ImageProvider<_FakeImage> {
  _FakeImage(this.ready);

  final Completer<ui.Image> ready;

  @override
  Future<_FakeImage> obtainKey(ImageConfiguration configuration) =>
      SynchronousFuture(this);

  @override
  ImageStreamCompleter loadImage(_FakeImage key, ImageDecoderCallback decode) =>
      OneFrameImageStreamCompleter(
        ready.future.then((image) => ImageInfo(image: image)),
      );
}

MediaItem _item(int n) => MediaItem(
  id: '$n',
  title: 'Title $n',
  url: '/$n',
  cover: 'cover$n',
  banner: 'own$n',
  type: ProviderType.anime,
  sourceId: 'test',
);

void main() {
  late _FakeLogos logos;
  late ValueNotifier<MediaItem?> focused;
  late Map<String, _FakeImage> images;
  late ui.Image pixel;

  setUp(() {
    logos = _FakeLogos();
    images = {};
    focused = ValueNotifier(null);
    sl.registerSingleton<TitleLogoService>(logos);
  });
  tearDown(() async {
    focused.dispose();
    PaintingBinding.instance.imageCache.clear();
    await sl.reset();
  });

  _FakeImage image(String url) =>
      images.putIfAbsent(url, () => _FakeImage(Completer<ui.Image>()));

  Finder art(String url) => find.byKey(ValueKey('tv-backdrop-$url'));

  Future<void> start(WidgetTester tester) async {
    pixel = (await tester.runAsync(() => createTestImage()))!;
    await tester.pumpWidget(
      MaterialApp(
        home: TvBackdropStage(
          focused: focused,
          fallback: _item(1),
          active: true,
          metaOf: (_) async => null,
          header: const SizedBox.shrink(),
          rows: const SizedBox.shrink(),
          coverProvider: (url, _) => image(url),
        ),
      ),
    );
    logos.of('/1').complete('hd1');
    image('hd1').ready.complete(pixel.clone());
    await tester.pumpAndSettle();
    expect(art('hd1'), findsOneWidget);
  }

  Future<void> focus(WidgetTester tester, int n) async {
    focused.value = _item(n);
    await tester.pump(const Duration(milliseconds: 301));
    await tester.pump();
  }

  testWidgets('keeps the old picture until the new one is loaded', (
    tester,
  ) async {
    await start(tester);
    await focus(tester, 2);
    logos.of('/2').complete('hd2');
    await tester.pump(const Duration(milliseconds: 100));

    // The text follows at once; the picture waits, with no fade to own art.
    expect(find.byKey(const ValueKey('tv-backdrop-info-/2')), findsOneWidget);
    expect(art('hd1'), findsOneWidget);
    expect(art('hd2'), findsNothing);
    expect(images.containsKey('own2'), isFalse);

    image('hd2').ready.complete(pixel.clone());
    await tester.pumpAndSettle();
    expect(art('hd2'), findsOneWidget);
    expect(art('hd1'), findsNothing);
    expect(images.containsKey('own2'), isFalse);
  });

  testWidgets('a slow lookup shows the own art, then the full-HD one', (
    tester,
  ) async {
    await start(tester);
    image('own2').ready.complete(pixel.clone());
    image('hd2').ready.complete(pixel.clone());
    await focus(tester, 2);
    await tester.pump(const Duration(milliseconds: 1501));
    await tester.pumpAndSettle();
    expect(art('own2'), findsOneWidget);

    logos.of('/2').complete('hd2');
    await tester.pumpAndSettle();
    expect(art('hd2'), findsOneWidget);
  });

  testWidgets('a picture that never loads does not keep the old one', (
    tester,
  ) async {
    await start(tester);
    await focus(tester, 2);
    logos.of('/2').complete('hd2');
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 3001));
    await tester.pumpAndSettle();
    expect(art('hd1'), findsNothing);
    expect(art('hd2'), findsOneWidget);
  });

  testWidgets('drops the picture of a title already left', (tester) async {
    await start(tester);
    await focus(tester, 2);
    logos.of('/2').complete('hd2');
    await tester.pump();
    await focus(tester, 3);
    logos.of('/3').complete('hd3');
    image('hd3').ready.complete(pixel.clone());
    await tester.pumpAndSettle();
    image('hd2').ready.complete(pixel.clone());
    await tester.pumpAndSettle();
    expect(art('hd3'), findsOneWidget);
    expect(art('hd2'), findsNothing);
  });
}
