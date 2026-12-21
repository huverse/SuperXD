import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:superxd/domain/manga_storage_location.dart';
import 'package:superxd/local/manga_external_cache.dart';
import 'package:superxd/local/manga_local_files.dart';

/// 模拟 SAF 物化。相同路径、大小和修改时间只复制一次，桌面模式直接交还原件。
final class _Files extends Fake implements MangaExternalStoragePort {
  _Files(this.originals);
  final Directory originals;
  bool desktop = false;
  int copies = 0;

  Future<MangaExternalEntry> create(String name, {int bytes = 4, String root = 'local'}) async {
    final path = [root, name];
    final file = File(p.joinAll([originals.path, ...path]));
    await file.create(recursive: true);
    await file.writeAsBytes(List.filled(bytes, 42));
    return MangaExternalEntry(relativePath: path, name: name, isDirectory: false, size: bytes, modifiedMs: 1000);
  }

  @override
  Future<File> materializeFile(
    List<String> relativePath,
    Directory cacheDir, {
    int? expectedSize,
    int? expectedModifiedMs,
  }) async {
    final original = File(p.joinAll([originals.path, ...relativePath]));
    if (desktop) return original;
    expect(expectedSize, await original.length());
    expect(expectedModifiedMs, 1000);
    final path = p.join(cacheDir.path, '${relativePath.last}-$expectedSize-$expectedModifiedMs');
    if (await File(path).exists()) return File(path);
    copies++;
    return original.copy(path);
  }
}

final class _NativeFiles extends _Files implements MangaExternalCacheOwner {
  _NativeFiles(super.originals, this.native);
  final Directory native;

  @override
  Future<Directory> externalCacheDirectory() async => native;
}

void main() {
  late Directory root;
  late Directory bridge;
  late _Files storage;
  late MangaExternalCache cache;

  setUp(() async {
    root = await Directory.systemTemp.createTemp('manga-external-cache-');
    addTearDown(() => root.delete(recursive: true));
    bridge = Directory(p.join(root.path, 'cache', 'ext_bridge'));
    storage = _Files(Directory(p.join(root.path, 'external')));
    cache = MangaExternalCache(storage, bridge, maxBytes: 8);
    addTearDown(cache.close);
  });

  test('容量按字节计，命中更新最近使用次序，先淘汰较早归还的文件', () async {
    final a = await storage.create('a');
    final b = await storage.create('b');
    final c = await storage.create('c', bytes: 3);
    final first = await cache.acquire(a);
    await first.release();
    final second = await cache.acquire(b);
    await second.release();
    expect(cache.usedBytes, 8);
    final again = await cache.acquire(a);
    expect(again.file.path, first.file.path);
    await again.release();
    expect(storage.copies, 2);
    final third = await cache.acquire(c);
    expect(cache.usedBytes, 7);
    expect(await second.file.exists(), isFalse);
    expect(await first.file.exists(), isTrue);
    expect(await cache.clear(), 4);
    expect(await first.file.exists(), isFalse);
    expect(await third.file.exists(), isTrue);
    await third.release();
    expect(await cache.clear(), 3);
    expect(await bridge.list().isEmpty, isTrue);
  });

  test('并发借用同一份文件只复制一次，未归还前清理与淘汰都跳过该文件', () async {
    final entry = await storage.create('a');
    final (a, b) = await (cache.acquire(entry), cache.acquire(entry)).wait;
    expect(a.file.path, b.file.path);
    expect((cache.usedBytes, storage.copies), (4, 1));
    await a.release();
    await a.release();
    final second = await cache.acquire(await storage.create('b'));
    await second.release();
    final third = await cache.acquire(await storage.create('c'));
    expect(await second.file.exists(), isFalse);
    expect(await cache.clear(), 0);
    expect(await b.file.exists(), isTrue);
    await b.release();
    expect(await cache.clear(), 4);
    expect(await b.file.exists(), isFalse);
    expect(await third.file.exists(), isTrue);
    await third.release();
  });

  test('超预算归档只随在读租约保留，最后一次归还时立即删除临时副本', () async {
    final entry = await storage.create('大章.cbz', bytes: 9, root: 'downloads');
    final a = await cache.acquire(entry);
    final b = await cache.acquire(entry);
    expect((cache.usedBytes, storage.copies), (9, 1));
    await a.release();
    expect(await cache.clear(), 0);
    expect(await b.file.length(), 9);
    await b.release();
    expect(cache.usedBytes, 0);
    expect(await b.file.exists(), isFalse);
    expect(await File(p.joinAll([storage.originals.path, ...entry.relativePath])).length(), 9);
  });

  test('轮转时验证的备份只用临时租约，不常驻读图缓存', () async {
    final entry = await storage.create('backup.tachibk', root: 'autobackup');
    final lease = await cache.acquire(entry);
    expect(await lease.file.exists(), isTrue);
    await lease.release();
    expect(cache.usedBytes, 0);
    expect(await lease.file.exists(), isFalse);
  });

  test('桌面直读原件从不计入缓存，归还、清理和清除工具都不动原件', () async {
    storage.desktop = true;
    final entry = await storage.create('原件.cbz');
    final lease = await cache.acquire(entry);
    expect((cache.usedBytes, storage.copies), (0, 0));
    expect(await cache.clear(), 0);
    await lease.release();
    await cache.close(clearData: true);
    expect(await lease.file.readAsBytes(), [42, 42, 42, 42]);
    await expectLater(cache.acquire(entry), throwsStateError);
  });

  test('原生指定缓存目录内清理遗留副本，清除工具即使未开章也会回收', () async {
    final native = Directory(p.join(root.path, 'manga_ext_cache'));
    final port = _NativeFiles(storage.originals, native);
    final fresh = MangaExternalCache(port, bridge);
    expect(fresh.maxBytes, 128 << 20);
    final old = await File(p.join(native.path, 'old')).create(recursive: true);
    final other = await File(p.join(bridge.path, 'other')).create(recursive: true);
    await old.writeAsBytes([7, 8, 9]);
    await other.writeAsBytes([4]);
    expect(await fresh.measureBytes(), 3);
    expect(await old.exists(), isTrue);
    final first = await fresh.acquire(await port.create('新章.cbz'));
    expect(await old.exists(), isFalse);
    expect(p.dirname(first.file.path), native.path);
    await fresh.close();
    await first.release();
    expect(await first.file.exists(), isFalse);
    await old.create();
    await MangaExternalCache(port, bridge).close(clearData: true);
    expect(await old.exists(), isFalse);
    expect(await other.exists(), isTrue);
  });

  test('系统指定目录为链接时计量和清理都不进入用户原件目录', () async {
    final original = await storage.create('原件.cbz');
    final file = File(p.joinAll([storage.originals.path, ...original.relativePath]));
    final native = Directory(p.join(root.path, 'manga_ext_cache'));
    await Link(native.path).create(file.parent.path);
    final cache = MangaExternalCache(_NativeFiles(storage.originals, native), bridge);
    addTearDown(cache.close);
    expect(await cache.measureBytes(), 0);
    expect(await cache.clear(), 0);
    await expectLater(cache.acquire(original), throwsA(isA<FileSystemException>()));
    expect(await file.readAsBytes(), [42, 42, 42, 42]);
  }, skip: Platform.isWindows);

  test('尚未开章也能按实际字节回收桥接副本，避让链接与公有目录原件', () async {
    final original = await storage.create('原件.cbz');
    final file = File(p.joinAll([storage.originals.path, ...original.relativePath]));
    expect(await cache.measureBytes(), 0);
    expect(await bridge.exists(), isFalse);
    final stale = await File(p.join(bridge.path, '上次中断')).create(recursive: true);
    await stale.writeAsBytes([1, 2, 3]);
    await Link(p.join(bridge.path, '原件')).create(file.path);
    expect(await cache.measureBytes(), 3);
    expect(await cache.clear(), 3);
    expect(await stale.exists(), isFalse);
    final lease = await cache.acquire(original);
    expect(await cache.measureBytes(), 4);
    expect(await cache.clear(), 0);
    expect(await lease.file.length(), 4);
    await lease.release();
    await lease.file.writeAsBytes([5, 6]);
    expect(await cache.clear(), 2);
    expect(cache.usedBytes, 0);
    expect(await file.readAsBytes(), [42, 42, 42, 42]);
  }, skip: Platform.isWindows);

  test('目录和异常大小不进入物化，缓存路径是链接时不触及外部文件', () async {
    for (final size in [-1, mangaLocalImportLimit + 1, 0]) {
      final entry = MangaExternalEntry(
        relativePath: const ['local', 'a'],
        name: 'a',
        isDirectory: size == 0,
        size: size,
      );
      await expectLater(cache.acquire(entry), throwsFormatException);
    }
    expect(await bridge.exists(), isFalse);
    final entry = await storage.create('a');
    await bridge.parent.create();
    final folder = Directory(p.join(storage.originals.path, 'local'));
    await Link(bridge.path).create(folder.path);
    await expectLater(cache.acquire(entry), throwsA(isA<FileSystemException>()));
    expect(storage.copies, 0);
    expect(await File(p.join(folder.path, 'a')).length(), 4);
  }, skip: Platform.isWindows);
}
