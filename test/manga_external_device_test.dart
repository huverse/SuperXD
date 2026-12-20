import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:superxd/device/manga_external_storage.dart';
import 'package:superxd/domain/campus_platform.dart';
import 'package:superxd/domain/manga_remote_models.dart';
import 'package:superxd/domain/manga_storage_location.dart';

void main() {
  late Directory sandbox;
  late Directory base;
  late Directory books;
  late String selected;
  late DeviceMangaExternalStorage storage;

  setUp(() async {
    sandbox = await Directory.systemTemp.createTemp('external-device-');
    addTearDown(() => sandbox.delete(recursive: true));
    base = await Directory(p.join(sandbox.path, 'private')).create();
    books = await Directory(p.join(sandbox.path, 'books')).create();
    selected = books.path;
    storage = DeviceMangaExternalStorage(
      baseDirectory: base,
      os: CampusOs.other,
      directoryPicker: () async => selected,
    );
    await storage.pickExternalDirectory();
  });

  test('拒绝绑定私有工作区及其上级、下级和链接，失败时保留原绑定', () async {
    final cache = await Directory(p.join(base.path, 'cache')).create();
    final link = await Link(p.join(sandbox.path, 'link')).create(books.path);
    final rejected = throwsA(isA<FileSystemException>());
    for (final path in [base.path, sandbox.path, cache.path, link.path]) {
      selected = path;
      await expectLater(storage.pickExternalDirectory(), rejected);
      expect((await storage.currentLocation()).bindingId, books.path);
    }
    expect(await cache.list().isEmpty, isTrue);
    expect(await storage.bindAppPublicDirectory(), isNull);
    expect((await storage.externalCacheDirectory()).path, p.join(cache.path, 'ext_bridge'));
  });

  test('已有绑定的根被链接替换时禁止读取和写入，解绑仅删除私有配置', () async {
    final original = await books.rename(p.join(sandbox.path, 'old'));
    final link = await Link(books.path).create(base.path);
    final value = await storage.currentLocation();
    expect(value.mode, MangaStorageMode.external);
    expect(value.available, isFalse);
    await expectLater(storage.listEntries(['local']), throwsA(isA<FileSystemException>()));
    await expectLater(storage.deleteEntry(['downloads', 'chapter']), throwsA(isA<FileSystemException>()));
    await storage.clearExternalDirectory();
    expect((await storage.currentLocation()).mode, MangaStorageMode.private);
    expect(await link.exists(), isTrue);
    expect(await Directory(p.join(original.path, 'local')).exists(), isTrue);
  });

  test('本地书名含非法字符时跳过该书，其余书目仍可扫描', () async {
    await Directory(p.join(books.path, 'local', '漫画')).create();
    await Directory(p.join(books.path, 'local', '无效\n目录')).create();
    final entries = await storage.listEntries(['local']);
    expect(entries.single.name, '漫画');
    await expectLater(storage.listEntries(['local', '无效\n目录']), throwsArgumentError);
  }, skip: Platform.isWindows);

  test('私有库、插件、缓存和暂存不得通过错误目标导出', () async {
    for (final name in [
      'manga.db',
      'plugins/source',
      'covers/1.jpg',
      'cache/a',
      'staging/b',
      'external_storage.json',
    ]) {
      final file = File(p.join(base.path, name));
      if (!await file.exists()) await file.create(recursive: true);
      await expectLater(storage.writeFile(['local', '测试文件'], file), throwsFormatException);
    }
    await expectLater(storage.writeDirectory(['local', '书'], base), throwsFormatException);
    expect(await storage.listEntries(['local']), isEmpty);
  });

  test('文件原子发布、拒绝同名覆盖，物化核对元数据且直接引用原件', () async {
    final first = await File(p.join(sandbox.path, 'first')).writeAsBytes([1, 2, 3]);
    final second = await File(p.join(sandbox.path, 'second')).writeAsBytes([4, 5]);
    const path = ['downloads', '图源', '漫画', '章节.cbz'];
    expect(await storage.statEntry(path), isNull);
    await storage.writeFile(path, first);
    await expectLater(storage.writeFile(path, second), throwsA(isA<MangaException>()));
    final item = (await storage.statEntry(path))!;
    expect((item.name, item.isDirectory, item.size), ('章节.cbz', false, 3));
    final cache = await storage.externalCacheDirectory();
    final file = await storage.materializeFile(path, cache, expectedSize: 3, expectedModifiedMs: item.modifiedMs);
    expect(file.path, p.joinAll([books.path, ...path]));
    expect(await file.readAsBytes(), [1, 2, 3]);
    expect(await cache.exists(), isFalse);
    await expectLater(storage.materializeFile(path, cache, expectedSize: 1), throwsA(isA<FileSystemException>()));
    await expectLater(
      storage.materializeFile(path, cache, expectedModifiedMs: item.modifiedMs + 1),
      throwsA(isA<FileSystemException>()),
    );
    await storage.deleteEntry(path);
    expect(await storage.listEntries(['downloads']), isEmpty);
    expect(await first.readAsBytes(), [1, 2, 3]);
  });

  test('发布目录拒绝源内链接，删除前拒绝下载目录内链接与被替换成目录的备份', () async {
    const path = ['downloads', '源', '书', '章'];
    final dir = await Directory(p.join(sandbox.path, 'source')).create();
    final page = await File(p.join(dir.path, '1.png')).writeAsBytes([1, 2, 3]);
    final link = await Link(p.join(dir.path, '2.png')).create(page.path);
    await expectLater(storage.writeDirectory(path, dir), throwsFormatException);
    expect(await storage.exists(path), isFalse);
    await link.delete();
    await storage.writeDirectory(path, dir);
    expect(await storage.measureBytes(['downloads']), 3);
    expect((await storage.listEntries(['downloads'], maxDepth: 1)).single.name, '源');
    expect((await storage.listEntries(path)).single.relativePath, [...path, '1.png']);
    final chapter = Directory(p.joinAll([books.path, ...path]));
    await Link(p.join(chapter.path, '2.png')).create(page.path);
    await expectLater(storage.deleteEntry(path), throwsFormatException);
    final copy = Directory(p.join(books.path, 'autobackup', 'backup.tachibk'));
    await copy.create();
    await expectLater(storage.deleteEntry(['autobackup', 'backup.tachibk']), throwsFormatException);
    expect(await copy.exists(), isTrue);
    expect(await chapter.exists(), isTrue);
    expect(await page.readAsBytes(), [1, 2, 3]);
  });
}
