import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:hive/hive.dart';
import 'package:watch_app/core/state/active_source_cubit.dart';

void main() {
  late Directory dir;
  late Box box;

  setUp(() async {
    dir = await Directory.systemTemp.createTemp('active_src');
    Hive.init(dir.path);
    box = await Hive.openBox('t');
  });

  tearDown(() async {
    await Hive.close();
    await dir.delete(recursive: true);
  });

  test('a saved Mihon source that is still loading is kept, not replaced', () {
    box.put('active_source', 'mihon:1');
    final c = ActiveSourceCubit(box: box, valid: {'allanime'});
    expect(c.state, 'mihon:1');
    expect(c.restoring, isTrue);
    expect(c.reapplySaved((_) => true), isTrue); // caller reloads Home
    expect(c.restoring, isFalse);
  });

  test('an unknown saved source still falls back', () {
    box.put('active_source', 'gone');
    final c = ActiveSourceCubit(box: box, valid: {'allanime'});
    expect(c.state, 'allanime');
    expect(c.restoring, isFalse);
  });

  test('picking a source while waiting stops the wait', () {
    box.put('active_source', 'ani:7');
    final c = ActiveSourceCubit(box: box, valid: {'allanime'});
    c.setSource('allanime');
    expect(c.restoring, isFalse);
    expect(c.state, 'allanime');
  });
}
