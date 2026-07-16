import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:ares_debugger/storage/image_store.dart';

final pngHeader = Uint8List.fromList([
  0x89,
  0x50,
  0x4e,
  0x47,
  0x0d,
  0x0a,
  0x1a,
  0x0a,
  1,
  2,
]);

void main() {
  late Directory tmp;

  setUp(() async {
    tmp = await Directory.systemTemp.createTemp('image_store_test');
  });

  tearDown(() async {
    await tmp.delete(recursive: true);
  });

  AresImageStore storeAt(DateTime t) =>
      AresImageStore(baseDirProvider: () async => tmp, clock: () => t);

  test(
    'saves with second-resolution timestamp name and sniffed extension',
    () async {
      final store = storeAt(DateTime(2026, 7, 16, 15, 39, 5));
      final file = await store.save(pngHeader);

      expect(file.uri.pathSegments.last, 'ares_2026-07-16_15-39-05.png');
      expect(await file.readAsBytes(), pngHeader);
    },
  );

  test('same-second saves get a numeric suffix', () async {
    final store = storeAt(DateTime(2026, 7, 16, 15, 39, 5));
    final first = await store.save(pngHeader);
    final second = await store.save(pngHeader);
    final third = await store.save(pngHeader);

    expect(first.uri.pathSegments.last, 'ares_2026-07-16_15-39-05.png');
    expect(second.uri.pathSegments.last, 'ares_2026-07-16_15-39-05-2.png');
    expect(third.uri.pathSegments.last, 'ares_2026-07-16_15-39-05-3.png');
  });

  test('unknown bytes fall back to .bin', () async {
    final store = storeAt(DateTime(2026, 1, 2, 3, 4, 5));
    final file = await store.save(Uint8List.fromList([1, 2, 3]));
    expect(file.uri.pathSegments.last, 'ares_2026-01-02_03-04-05.bin');
  });

  test('list returns newest first', () async {
    await storeAt(DateTime(2026, 7, 16, 10, 0, 0)).save(pngHeader);
    await storeAt(DateTime(2026, 7, 16, 12, 0, 0)).save(pngHeader);
    await storeAt(DateTime(2026, 7, 16, 11, 0, 0)).save(pngHeader);

    final files = await storeAt(DateTime(2026, 7, 16, 23, 0, 0)).list();
    expect(files.map((f) => f.uri.pathSegments.last).toList(), [
      'ares_2026-07-16_12-00-00.png',
      'ares_2026-07-16_11-00-00.png',
      'ares_2026-07-16_10-00-00.png',
    ]);
  });
}
