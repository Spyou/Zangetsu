import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:watch_app/core/nuvio/nuvio_script_store.dart';

void main() {
  late Directory dir;
  late NuvioScriptStore store;

  setUp(() async {
    dir = await Directory.systemTemp.createTemp('nuvio_store_test_');
    store = NuvioScriptStore(directoryProvider: () async => dir);
  });

  tearDown(() => dir.delete(recursive: true));

  test('reads, overwrites and deletes scripts', () async {
    expect(await store.read('missing'), isNull);
    await store.write('one', 'first');
    expect(await store.read('one'), 'first');
    await store.write('one', 'second');
    expect(await store.read('one'), 'second');
    expect(await dir.list().length, 1);
    await store.delete('one');
    expect(await store.read('one'), isNull);
  });

  test('keeps hostile and colliding names inside the directory', () async {
    const first = '../../evil:/a';
    const second = '../../evil::a';
    await store.write(first, 'first');
    await store.write(second, 'second');
    expect(await store.read(first), 'first');
    expect(await store.read(second), 'second');
    final files = await dir.list().toList();
    expect(files, hasLength(2));
    for (final file in files.cast<File>()) {
      expect(file.parent.path, dir.path);
    }
    await store.deleteAll([first, second, 'missing']);
    expect(await dir.list().isEmpty, isTrue);
  });

  test('cleans up when rename fails', () async {
    await store.write('one', 'first');
    final target = await dir.list().single;
    await target.delete();
    await Directory(target.path).create();
    await expectLater(
      store.write('one', 'second'),
      throwsA(isA<FileSystemException>()),
    );
    expect((await dir.list().single).path, target.path);
  });
}
