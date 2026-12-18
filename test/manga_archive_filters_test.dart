import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:superxd_manga_native/superxd_manga_native.dart';

void main() {
  const bridge = MangaNativeBridge();
  const fixtures = 'test/fixtures/manga_native';
  // 各夹具由同一份 page.tar 分别经 gzip -n、bzip2、xz、xz --format=lzma、lz4、zstd 压缩。
  for (final extension in ['gz', 'bz2', 'xz', 'lzma', 'lz4', 'zst']) {
    test('TAR.$extension 内置过滤器可列出、解包并限制解压量', () {
      final path = '$fixtures/page.tar.$extension';
      final page = File('$fixtures/page.png').readAsBytesSync();
      final entry = bridge.listFile(path).single;
      expect((entry.name, entry.size), ('page.png', page.length));
      expect(bridge.extractEntryToMemory(path, entry.index), page);
      expect(
        () => bridge.extractEntryToMemory(
          path,
          entry.index,
          limits: MangaArchiveLimits(maxTotalUncompressedBytes: page.length - 1),
        ),
        throwsA(isA<MangaNativeException>().having((e) => e.status, 'status', MangaNativeStatus.limitExceeded)),
      );
    });
  }
}
