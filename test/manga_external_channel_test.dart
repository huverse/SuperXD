import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

import 'package:superxd/device/manga_external_storage.dart';
import 'package:superxd/domain/campus_platform.dart';
import 'package:superxd/domain/manga_storage_location.dart';

void main() {
  final messenger = TestWidgetsFlutterBinding.ensureInitialized().defaultBinaryMessenger;
  const paths = MethodChannel('plugins.flutter.io/path_provider');
  const native = MethodChannel('superxd/manga_storage');
  const chapter = ['local', '星河', '第1话.cbz'];
  const entry = {
    'relativePath': chapter,
    'name': '第1话.cbz',
    'isDirectory': false,
    'size': 3,
    'modifiedMs': 1700000000000,
  };
  late Directory root;
  late Directory base;
  late Directory cache;
  late DeviceMangaExternalStorage storage;

  setUp(() async {
    root = await Directory.systemTemp.createTemp('manga-bridge-');
    base = await Directory(p.join(root.path, 'toolbox', 'manga')).create(recursive: true);
    cache = await Directory(p.join(root.path, 'cache')).create();
    storage = DeviceMangaExternalStorage(baseDirectory: base, os: CampusOs.android);
    messenger.setMockMethodCallHandler(paths, (_) async => cache.path);
  });

  tearDown(() async {
    messenger.setMockMethodCallHandler(paths, null);
    messenger.setMockMethodCallHandler(native, null);
    await root.delete(recursive: true);
  });

  for (final os in [CampusOs.android, CampusOs.ios, CampusOs.ohos]) {
    test('${os.wireName} 透传目录能力与绑定身份，取消和解绑不发出删除请求', () async {
      storage = DeviceMangaExternalStorage(baseDirectory: base, os: os);
      final calls = <String>[];
      final bind = os == CampusOs.android ? 'pickExternalDirectory' : 'bindAppPublicDirectory';
      var bound = false;
      messenger.setMockMethodCallHandler(native, (call) async {
        calls.add(call.method);
        if (call.method == bind) {
          if (bound) return null;
          bound = true;
        }
        if (call.method == 'clearExternalDirectory') {
          bound = false;
          return null;
        }
        return {
          'mode': bound ? 'external' : 'private',
          'displayPath': bound ? '星河' : '',
          if (bound) 'bindingId': 'book-tree',
          'available': true,
          'supportsCustomPicker': os != CampusOs.ohos,
          'supportsAppDocumentsShortcut': os == CampusOs.ios,
        };
      });
      final initial = await storage.currentLocation();
      expect(initial.mode, MangaStorageMode.private);
      expect(initial.supportsCustomPicker, os != CampusOs.ohos);
      expect(initial.supportsAppDocumentsShortcut, os == CampusOs.ios);
      final choose = os == CampusOs.android ? storage.pickExternalDirectory : storage.bindAppPublicDirectory;
      final selected = (await choose())!;
      expect(selected.mode, MangaStorageMode.external);
      expect(selected.displayPath, '星河');
      expect(selected.bindingId, 'book-tree');
      expect(await choose(), isNull);
      expect((await storage.currentLocation()).bindingId, selected.bindingId);
      await storage.clearExternalDirectory();
      expect((await storage.currentLocation()).mode, MangaStorageMode.private);
      expect(calls, ['currentLocation', bind, bind, 'currentLocation', 'clearExternalDirectory', 'currentLocation']);
    });
  }

  test('后台引擎缺通道时只恢复绑定身份，不把配置当成有效目录授权', () async {
    final config = File(p.join(base.path, 'external_storage.json'));
    final text = jsonEncode({'bindingId': 'book-tree', 'displayPath': '星河'});
    await config.writeAsString(text);
    final unavailable = await storage.currentLocation();
    expect(unavailable.mode, MangaStorageMode.external);
    expect(unavailable.available, isFalse);
    expect(unavailable.bindingId, 'book-tree');
    final outside = await config.rename(p.join(root.path, 'outside.json'));
    await Link(config.path).create(outside.path);
    expect((await storage.currentLocation()).bindingId, isNull);
    expect(await outside.readAsString(), text);
  });

  test('授权失效仍返回原绑定，避免把已登记离线章误当成私有文件', () async {
    messenger.setMockMethodCallHandler(
      native,
      (_) async => {
        'mode': 'external',
        'displayPath': '星河',
        'bindingId': 'book-tree',
        'available': false,
        'error': '目录授权已失效，请重新选择',
        'supportsCustomPicker': true,
        'supportsAppDocumentsShortcut': false,
      },
    );
    final location = await storage.currentLocation();
    expect(location.mode, MangaStorageMode.external);
    expect(location.bindingId, 'book-tree');
    expect(location.available, isFalse);
    expect(location.error, isNotEmpty);
  });

  test('发布只传私有源路径和目标段，计量可超过 32 位', () async {
    final staging = await Directory(p.join(base.path, 'staging', '1')).create(recursive: true);
    final page = await File(p.join(staging.path, '0001.jpg')).writeAsBytes([1]);
    const destination = ['downloads', '图源', '星河', '一'];
    final calls = <MethodCall>[];
    messenger.setMockMethodCallHandler(native, (call) async {
      calls.add(call);
      return switch (call.method) {
        'exists' => true,
        'measureBytes' => 20 << 30,
        _ => null,
      };
    });
    await storage.writeFile([...destination, '0001.jpg'], page);
    await storage.writeDirectory(destination, staging);
    expect(await storage.exists(destination), isTrue);
    expect(await storage.measureBytes(['downloads']), 20 << 30);
    expect(calls.map((e) => e.method), ['writeFile', 'writeDirectory', 'exists', 'measureBytes']);
    expect(calls[0].arguments['relativePath'], [...destination, '0001.jpg']);
    expect(calls[0].arguments['sourcePath'], page.path);
    expect(calls[1].arguments['relativePath'], destination);
    expect(calls[1].arguments['sourcePath'], staging.path);
    expect(calls[2].arguments['relativePath'], destination);
    expect(calls[3].arguments['relativePath'], ['downloads']);
  });

  test('越界路径与根目录删除在调用通道前拒绝，授权内删除按路径段传送', () async {
    final calls = <MethodCall>[];
    messenger.setMockMethodCallHandler(native, (call) async {
      calls.add(call);
      return null;
    });
    for (final path in const <List<String>>[
      [],
      ['local', '星河'],
      ['downloads'],
      ['autobackup'],
      ['downloads', '..', 'local'],
      ['autobackup', r'..\local'],
    ]) {
      await expectLater(() => storage.deleteEntry(path), throwsArgumentError);
    }
    const bad = ['local', '../星河'];
    await expectLater(() => storage.materializeFile(bad, cache), throwsArgumentError);
    await expectLater(() => storage.writeFile(bad, File(p.join(base.path, 'book.cbz'))), throwsArgumentError);
    await expectLater(() => storage.writeDirectory(bad, base), throwsArgumentError);
    await expectLater(() => storage.exists(bad), throwsArgumentError);
    await expectLater(() => storage.measureBytes(bad), throwsArgumentError);
    await expectLater(() => storage.listEntries(bad), throwsArgumentError);
    expect(calls, isEmpty);
    const allowed = [
      ['downloads', '图源', '星河', '第1话.cbz'],
      ['autobackup', 'backup.tachibk'],
    ];
    for (final path in allowed) {
      await storage.deleteEntry(path);
    }
    expect(calls.map((e) => e.method), ['deleteEntry', 'deleteEntry']);
    expect(calls.map((e) => e.arguments['relativePath']), allowed);
  });

  test('列表核对请求前缀、深度、名称和文件大小，拒绝混入其他书名的条目', () async {
    const book = ['local', '星河'];
    var rows = <Map<String, Object>>[entry];
    messenger.setMockMethodCallHandler(native, (call) async {
      expect(call.method, 'listEntries');
      expect(call.arguments['relativePath'], book);
      expect(call.arguments['maxDepth'], 1);
      return rows;
    });
    final item = (await storage.listEntries(book, maxDepth: 1)).single;
    expect(item.relativePath, chapter);
    expect(item.name, chapter.last);
    expect(item.size, entry['size']);
    expect(item.modifiedMs, entry['modifiedMs']);
    expect(item.isDirectory, isFalse);
    for (final bad in [
      {
        ...entry,
        'relativePath': ['local', '其他', '第1话.cbz'],
      },
      {
        ...entry,
        'relativePath': [...book, '一卷', '第1话.cbz'],
      },
      {...entry, 'name': '另一个名字.cbz'},
      {...entry, 'size': -1},
    ]) {
      rows = [entry, bad];
      await expectLater(storage.listEntries(book, maxDepth: 1), throwsFormatException);
    }
  });

  test('精确查找章节只取一个条目，拒绝同级另一章的数据', () async {
    Object? row = entry;
    messenger.setMockMethodCallHandler(native, (call) async {
      expect(call.method, 'statEntry');
      expect(call.arguments['relativePath'], chapter);
      return row;
    });
    expect((await storage.lookupEntry(chapter))?.size, 3);
    row = null;
    expect(await storage.lookupEntry(chapter), isNull);
    row = {
      ...entry,
      'relativePath': ['local', '星河', '第2话.cbz'],
      'name': '第2话.cbz',
    };
    await expectLater(storage.lookupEntry(chapter), throwsFormatException);
  });

  test('物化仅接受专属缓存内的散列文件，拒绝回传越界、伪造文件名和符号链接', () async {
    final dir = await Directory(p.join(cache.path, 'manga_ext_cache')).create();
    final user = await File(p.join(root.path, '${'a' * 64}.cbz')).writeAsBytes([4, 5, 6]);
    final invalidName = await File(p.join(dir.path, 'user.cbz')).writeAsBytes([4, 5, 6]);
    final link = await Link(p.join(dir.path, '${'b' * 64}.cbz')).create(user.path);
    final truncated = await File(p.join(dir.path, '${'c' * 64}.cbz')).writeAsBytes([1]);
    String? returned;
    messenger.setMockMethodCallHandler(native, (call) async {
      expect(call.method, 'copyToCache');
      expect(call.arguments['relativePath'], chapter);
      expect(call.arguments['expectedSize'], 3);
      expect(call.arguments['expectedModifiedMs'], entry['modifiedMs']);
      final path = call.arguments['cachePath'] as String;
      expect(p.dirname(path), dir.path);
      expect(p.basename(path), matches(RegExp(r'^[0-9a-f]{64}\.cbz$')));
      if (returned != null) return returned;
      return (await File(path).writeAsBytes([1, 2, 3])).path;
    });
    Future<File> read() =>
        storage.materializeFile(chapter, dir, expectedSize: 3, expectedModifiedMs: entry['modifiedMs'] as int);
    expect(await (await read()).readAsBytes(), [1, 2, 3]);
    for (final bad in [user, invalidName, link, truncated]) {
      returned = bad.path;
      await expectLater(read(), throwsFormatException);
    }
    expect(await user.readAsBytes(), [4, 5, 6]);
  });

  test('物化冻结进入通道前的路径，区分同名文件和元数据变化', () async {
    final dir = await storage.externalCacheDirectory();
    final targets = <String>[];
    final requests = <Object?>[];
    messenger.setMockMethodCallHandler(native, (call) async {
      final target = call.arguments['cachePath'] as String;
      final size = call.arguments['expectedSize'] as int;
      targets.add(target);
      requests.add(call.arguments['relativePath']);
      await File(target).writeAsBytes(List.filled(size, 1));
      return target;
    });
    Future<File> read(List<String> path, {int size = 3, int modified = 10}) =>
        storage.materializeFile(path, dir, expectedSize: size, expectedModifiedMs: modified);
    final path = [...chapter];
    final first = read(path);
    path[1] = '另一本书';
    await first;
    await read(chapter);
    await read(path);
    await read(chapter, size: 4);
    await read(chapter, modified: 11);
    expect(requests, [chapter, chapter, path, chapter, chapter]);
    expect(targets[0], targets[1]);
    expect(targets.toSet(), hasLength(4));
  });
}
