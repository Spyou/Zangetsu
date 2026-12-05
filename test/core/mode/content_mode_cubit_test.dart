import 'dart:io';
import 'package:flutter_test/flutter_test.dart';
import 'package:hive/hive.dart';
import 'package:watch_app/core/app_mode.dart';
import 'package:watch_app/core/di/injector.dart' show sl;
import 'package:watch_app/core/mode/content_mode.dart';
import 'package:watch_app/core/mode/content_mode_cubit.dart';
import 'package:watch_app/core/repository/source_repository.dart';
import 'package:watch_app/core/state/active_source_cubit.dart';

/// Minimal [SourceRepository] stub — only [loadedSources] is used by
/// [ContentModeCubit], the rest just isn't called from these tests.
class _FakeSourceRepository implements SourceRepository {
  _FakeSourceRepository(List<String> ids)
      : loadedSources = [for (final id in ids) (id: id, name: id)];

  @override
  noSuchMethod(Invocation i) => super.noSuchMethod(i);
  // Added with the on-demand resolver: SourceMatcher now asks whether a JS
  // provider is loaded before searching it. These fakes are already "loaded".
  @override
  Future<bool> ensureSourceLoaded(String sourceId) async => true;

  @override
  List<({String id, String name})> get pickableSources => loadedSources;

  @override
  final List<({String id, String name})> loadedSources;
}

void main() {
  late Directory dir;

  setUp(() async {
    dir = await Directory.systemTemp.createTemp('mode_test');
    Hive.init(dir.path);
  });

  tearDown(() async {
    await Hive.close();
    await dir.delete(recursive: true);
    if (sl.isRegistered<SourceRepository>()) sl.unregister<SourceRepository>();
  });

  test('defaults to anime and persists mode', () async {
    await ActiveSourceCubit.init();
    final active = ActiveSourceCubit(box: Hive.box(ActiveSourceCubit.boxName));
    final cubit = await ContentModeCubit.create(active);
    expect(cubit.state, ContentMode.anime);

    await cubit.setMode(ContentMode.manga);
    expect(cubit.state, ContentMode.manga);

    final reloaded = await ContentModeCubit.create(active);
    expect(reloaded.state, ContentMode.manga);
  });

  test('the TV always starts in anime, even with manga saved', () async {
    await ActiveSourceCubit.init();
    final active = ActiveSourceCubit(box: Hive.box(ActiveSourceCubit.boxName));
    final cubit = await ContentModeCubit.create(active);
    await cubit.setMode(ContentMode.manga);

    sl.registerSingleton<AppMode>(AppMode(isTv: true));
    addTearDown(() => sl.unregister<AppMode>());
    final reloaded = await ContentModeCubit.create(active);
    expect(reloaded.state, ContentMode.anime);
  });

  // Also pins the C.3 ordering trap: the outgoing source must be captured
  // BEFORE the incoming mode's source is restored, or a switch parks the
  // newly-restored source under the outgoing mode's key instead of what was
  // really active there. A plain anime->manga->anime check wouldn't surface
  // this on its own (the corruption lands in the mode you just left, not the
  // one you land on) — the giveaway only shows up on the *next* switch back,
  // which is why this test goes one hop further than a bare round trip.
  test('remembers a separate active source per mode', () async {
    await ActiveSourceCubit.init();
    final active = ActiveSourceCubit(box: Hive.box(ActiveSourceCubit.boxName));
    final cubit = await ContentModeCubit.create(active);

    active.setSource('js:animesrc');
    await cubit.setMode(ContentMode.manga); // stores js:animesrc under src.anime
    active.setSource('js:mangasrc');
    await cubit.setMode(ContentMode.anime); // stores js:mangasrc under src.manga
    expect(active.state, 'js:animesrc'); // anime source restored

    await cubit.setMode(ContentMode.manga);
    expect(active.state, 'js:mangasrc'); // manga source restored
  });

  // ── B: stale remembered source ─────────────────────────────────────────
  test('does not restore a remembered source that no longer exists', () async {
    await ActiveSourceCubit.init();
    final active = ActiveSourceCubit(box: Hive.box(ActiveSourceCubit.boxName));
    final cubit = await ContentModeCubit.create(active);

    active.setSource('js:animesrc');
    await cubit.setMode(ContentMode.manga);
    active.setSource('js:stale_manga_src');
    await cubit.setMode(ContentMode.anime); // parks js:stale_manga_src under src.manga

    // The manga source was uninstalled since it was parked.
    sl.registerSingleton<SourceRepository>(
      _FakeSourceRepository(['js:animesrc']),
    );

    await cubit.setMode(ContentMode.manga);
    // Left alone rather than pointed at a source that no longer loads.
    expect(active.state, 'js:animesrc');
  });

  test('a remembered source that still exists IS restored', () async {
    await ActiveSourceCubit.init();
    final active = ActiveSourceCubit(box: Hive.box(ActiveSourceCubit.boxName));
    final cubit = await ContentModeCubit.create(active);

    active.setSource('js:animesrc');
    await cubit.setMode(ContentMode.manga);
    active.setSource('js:mangasrc');
    await cubit.setMode(ContentMode.anime); // parks js:mangasrc under src.manga

    sl.registerSingleton<SourceRepository>(
      _FakeSourceRepository(['js:animesrc', 'js:mangasrc']),
    );

    await cubit.setMode(ContentMode.manga);
    expect(active.state, 'js:mangasrc');
  });

  // ── C: mode-appropriate fallback (the "Novel shows an anime source" bug) ──
  test('entering a reading mode with no remembered source lands on a source of '
      'that mode, not the active anime source', () async {
    await ActiveSourceCubit.init();
    final active = ActiveSourceCubit(box: Hive.box(ActiveSourceCubit.boxName));
    final cubit = await ContentModeCubit.create(active);
    active.setSource('allanime'); // an anime source is active
    sl.registerSingleton<SourceRepository>(
      _FakeSourceRepository(['allanime', 'lnr:wbnovel']),
    );

    await cubit.setMode(ContentMode.novel); // first time in novel — no memory
    expect(active.state, 'lnr:wbnovel'); // fell back to the novel source
  });

  test('setMode keeps the current source when it already belongs to the mode',
      () async {
    await ActiveSourceCubit.init();
    final active = ActiveSourceCubit(box: Hive.box(ActiveSourceCubit.boxName));
    final cubit = await ContentModeCubit.create(active);
    active.setSource('lnr:a');
    sl.registerSingleton<SourceRepository>(
      _FakeSourceRepository(['lnr:a', 'lnr:b']),
    );

    await cubit.setMode(ContentMode.novel);
    expect(active.state, 'lnr:a'); // not swapped to lnr:b — current pick fits
  });

  test('ensureSourceForMode() self-corrects a reading mode stuck on an anime '
      'source (boot safety net)', () async {
    await ActiveSourceCubit.init();
    final active = ActiveSourceCubit(box: Hive.box(ActiveSourceCubit.boxName));
    final cubit = await ContentModeCubit.create(active);
    await cubit.setMode(ContentMode.novel); // mode is novel (no repo yet → no-op)
    active.setSource('allanime'); // simulate boot restoring an anime source
    sl.registerSingleton<SourceRepository>(
      _FakeSourceRepository(['allanime', 'lnr:wbnovel']),
    );

    cubit.ensureSourceForMode();
    expect(active.state, 'lnr:wbnovel');
  });
}
