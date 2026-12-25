import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:watch_app/core/provider/cloudstream_provider.dart';
import 'package:watch_app/features/player/anime_enhance.dart';

List<String> files(bool upscale, bool sharpen, String mode) =>
    AnimeEnhance.files(upscale: upscale, sharpen: sharpen, mode: mode);

void main() {
  test('knows anime without a MAL id', () {
    expect(AnimeEnhance.isAnime(malId: 1, sourceId: 'cs:x'), isTrue);
    expect(AnimeEnhance.isAnime(scrobbleTitle: 'x', sourceId: 'cs:x'), isTrue);
    expect(AnimeEnhance.isAnime(sourceId: 'ani:123'), isTrue);
    expect(AnimeEnhance.isAnime(), isFalse);
    // Nothing is registered here: a failed lookup means no, not a crash.
    expect(AnimeEnhance.isAnime(sourceId: 'js-source'), isFalse);
    expect(AnimeEnhance.isAnime(sourceId: 'cs:x'), isFalse);
    CloudStreamProvider source(List<String> types) => CloudStreamProvider(
      name: 'x',
      lang: 'en',
      mainUrl: 'https://x.test',
      types: types,
    );
    expect(source(['Anime', 'OVA']).animeOnly, isTrue);
    expect(source(['Anime', 'Movie']).animeOnly, isFalse);
    expect(source([]).animeOnly, isFalse);
  });

  test('both switches off runs nothing', () {
    expect(files(false, false, 'quality'), isEmpty);
  });

  test('cleans up, upscales, then sharpens', () {
    expect(files(true, true, 'quality'), [
      'Anime4K_Restore_CNN_S.glsl',
      'Anime4K_Darken_HQ.glsl',
      'Anime4K_Thin_HQ.glsl',
      'Anime4K_Upscale_CNN_x2_S.glsl',
      'Line_Sharpen.glsl',
    ]);
    expect(files(true, false, 'quality'), ['Anime4K_Upscale_CNN_x2_S.glsl']);
    expect(files(false, true, 'performance'), ['Line_Sharpen.glsl']);
  });

  test('every shader is bundled, and every upscale pass aims for 1440p', () {
    for (final f in files(true, true, 'quality')) {
      expect(File('assets/anime4k/$f').existsSync(), isTrue, reason: f);
    }
    final when = File(
      'assets/anime4k/Anime4K_Upscale_CNN_x2_S.glsl',
    ).readAsLinesSync().where((l) => l.startsWith('//!WHEN'));
    expect(when, hasLength(5));
    // The plain `gpu` renderer rejects a condition of more than 32 words.
    expect(when.every((l) => l.split(' ').length <= 32), isTrue);
    expect(when.every((l) => l.contains('MAIN.w MAIN.h * 2560000 <')), isTrue);
  });

  test('no shader reads the picture through an alias Adreno GPUs reject', () {
    // gpu-next makes MAIN_tex and HOOKED_tex aliases of another macro. Adreno
    // drivers fail to compile those, and mpv then plays with no shaders at all.
    // MAIN_mul * texture(MAIN_raw, ...) is the same thing and works everywhere.
    for (final f in files(true, true, 'quality')) {
      expect(
        File('assets/anime4k/$f').readAsStringSync(),
        isNot(matches(RegExp(r'\b(MAIN|HOOKED)_tex(Off)?\('))),
        reason: f,
      );
    }
  });
}
