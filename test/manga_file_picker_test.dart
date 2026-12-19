import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

import 'package:superxd/device/manga_file_picker.dart';
import 'package:superxd/domain/campus_platform.dart';
import 'package:superxd/domain/manga_workspace_port.dart';
import 'package:superxd/toolbox/manga/manga_import.dart';
import 'package:superxd/toolbox/manga/manga_service.dart';
import 'package:superxd/toolbox/toolbox_models.dart';

class _Workspace extends Fake implements MangaWorkspacePort {
  @override
  Future<void> close() async {}
}

class _Publisher extends Fake implements ToolboxFilePublisher {}

void main() {
  final messenger = TestWidgetsFlutterBinding.ensureInitialized().defaultBinaryMessenger;
  const paths = MethodChannel('plugins.flutter.io/path_provider');
  const native = MethodChannel('superxd/manga_files');
  const desktop = MethodChannel('plugins.flutter.io/file_selector');
  const picker = DeviceMangaFilePicker();
  const session = '00000000-0000-4000-8000-000000000000';
  late Directory cache;
  late Directory root;
  late MangaService service;

  setUp(() async {
    debugCampusOsOverride = CampusOs.android;
    cache = await Directory.systemTemp.createTemp('manga-pick-');
    root = Directory(p.join(cache.path, 'manga_pick', session));
    await root.create(recursive: true);
    service = MangaService(workspace: _Workspace(), publisher: _Publisher(), filePicker: picker);
    messenger.setMockMethodCallHandler(paths, (_) async => cache.path);
  });

  tearDown(() async {
    debugCampusOsOverride = null;
    for (final channel in [native, desktop, paths]) {
      messenger.setMockMethodCallHandler(channel, null);
    }
    await service.close();
    await cache.delete(recursive: true);
  });

  Map<String, String> entry(String name) => {'path': p.join(root.path, name), 'name': name, 'root': root.path};

  for (final platform in [CampusOs.android, CampusOs.ios, CampusOs.ohos]) {
    test('${platform.wireName} 单选、多选和文件夹只传缓存引用，取消不创建选择结果', () async {
      debugCampusOsOverride = platform;
      final first = entry('页图.zip');
      final second = entry('页图 (2).zip');
      final folder = entry('星河');
      await File(first['path']!).create();
      await File(second['path']!).create();
      await Directory(folder['path']!).create();
      var cancelled = false;
      final calls = <MethodCall>[];
      messenger.setMockMethodCallHandler(native, (call) async {
        calls.add(call);
        if (call.method == 'pickDirectory') return cancelled ? null : {...folder, 'fileCount': 432};
        return [if (!cancelled) first, if (!cancelled && call.arguments['multiple'] == true) second];
      });
      final single = (await picker.pickFiles()).single;
      expect(single.file.path, first['path']);
      expect(single.sessionDirectory?.path, root.path);
      final batch = await picker.pickFiles(multiple: true);
      expect(batch.map((file) => file.name), ['页图.zip', '页图 (2).zip']);
      expect(batch.map((file) => file.sessionDirectory?.path), everyElement(root.path));
      final directory = (await picker.pickDirectory())!;
      expect(directory.directory.path, folder['path']);
      expect(directory.sessionDirectory?.path, root.path);
      expect(directory.fileCount, 432);
      expect(directory.name, '星河');
      expect(calls.map((call) => call.method), ['pickFiles', 'pickFiles', 'pickDirectory']);
      expect(calls.first.arguments, {'multiple': false});
      expect(calls[1].arguments, {'multiple': true});
      cancelled = true;
      expect(await withMangaSelection<bool>(service, (_) => fail('取消后不得读文件')), isNull);
      expect(await picker.pickDirectory(), isNull);
    });
  }

  test('处理多选成功或中途抛错，都在读取完成后清理整份会话，保留相邻文件', () async {
    final keep = await File(p.join(root.parent.path, 'keep')).create();
    final entries = [entry('第1话.zip'), entry('第2话.zip')];
    messenger.setMockMethodCallHandler(native, (_) async => entries);
    for (final failRead in [false, true]) {
      await root.create();
      for (final item in entries) {
        await File(item['path']!).create();
      }
      await File(p.join(root.path, 'extra')).create();
      final result = withMangaSelection<int>(service, (files) async {
        for (final file in files) {
          expect(await file.file.exists(), isTrue);
        }
        if (failRead) throw const FormatException();
        return files.length;
      }, multiple: true);
      if (failRead) {
        await expectLater(result, throwsFormatException);
      } else {
        expect(await result, 2);
      }
      expect(await root.exists(), isFalse);
      expect(await keep.exists(), isTrue);
    }
  });

  test('不能把越界路径、伪造根或符号链接作为可递归清理的会话目录', () async {
    final outside = await File(p.join(cache.path, 'keep.zip')).create();
    final file = entry('keep.zip');
    for (final invalid in [
      {...file, 'path': outside.path},
      {...file, 'root': cache.path, 'path': outside.path},
      {...file, 'name': '../keep.zip'},
      {...file, 'name': '.hidden'},
    ]) {
      await File(file['path']!).create(recursive: true);
      messenger.setMockMethodCallHandler(native, (_) async => [invalid]);
      await expectLater(picker.pickFiles(), throwsFormatException);
      expect(await outside.exists(), isTrue);
      expect(await root.exists(), invalid['root'] != root.path);
    }
    await Link(root.path).create(cache.path);
    messenger.setMockMethodCallHandler(native, (_) async => [file]);
    await expectLater(picker.pickFiles(), throwsFormatException);
    expect(await outside.exists(), isTrue);
  });

  test('混入其他会话的条目时拒收整批，只回收首条所属会话', () async {
    final first = entry('本章.cbz');
    await File(first['path']!).create();
    final other = Directory(p.join(root.parent.path, '00000000-0000-4000-8000-000000000001'));
    final unrelated = await File(p.join(other.path, '其他.cbz')).create(recursive: true);
    messenger.setMockMethodCallHandler(native, (_) async => [
      first,
      {'path': unrelated.path, 'name': '其他.cbz', 'root': other.path},
    ]);
    await expectLater(picker.pickFiles(multiple: true), throwsFormatException);
    expect(await root.exists(), isFalse);
    expect(await unrelated.exists(), isTrue);
  });

  test('读取后会话父目录被替换成链接，回收时也不跟随链接', () async {
    final first = entry('第1话.cbz');
    await File(first['path']!).create();
    messenger.setMockMethodCallHandler(native, (_) async => [first]);
    final moved = Directory(p.join(cache.path, 'moved'));
    await withMangaSelection<bool>(service, (_) async {
      await root.parent.rename(moved.path);
      await Link(root.parent.path).create(moved.path);
      return true;
    });
    expect(await File(p.join(moved.path, session, '第1话.cbz')).exists(), isTrue);
  });

  test('单选返回多个文件或多选超上限时不交付部分结果', () async {
    for (final multiple in [false, true]) {
      await root.create();
      messenger.setMockMethodCallHandler(native, (_) async => List.filled(multiple ? 5001 : 2, entry('第1话.zip')));
      await expectLater(picker.pickFiles(multiple: multiple), throwsFormatException);
      expect(await root.exists(), isFalse);
    }
  });

  test('文件夹计数越界或类型错误时回收选择器会话', () async {
    final folder = entry('星河');
    for (final count in [-1, 5001, '2']) {
      await Directory(folder['path']!).create(recursive: true);
      messenger.setMockMethodCallHandler(native, (_) async => {...folder, 'fileCount': count});
      await expectLater(picker.pickDirectory(), throwsFormatException);
      expect(await root.exists(), isFalse);
    }
  });

  test('鸿蒙文件夹不支持时提示改选文件，忙碌与复制失败不会误判为用户取消', () async {
    debugCampusOsOverride = CampusOs.ohos;
    messenger.setMockMethodCallHandler(native, (_) async => throw PlatformException(code: 'FOLDER_UNSUPPORTED'));
    await expectLater(picker.pickDirectory(), throwsUnsupportedError);
    for (final code in ['BUSY', 'PICK_FAILED']) {
      messenger.setMockMethodCallHandler(native, (_) async => throw PlatformException(code: code));
      await expectLater(picker.pickFiles(), throwsA(isA<PlatformException>().having((e) => e.code, 'code', code)));
    }
  });

  test('桌面沿用系统选择器，只引用原件，结束后原文件和目录仍存在', () async {
    debugCampusOsOverride = CampusOs.other;
    final book = await Directory(p.join(cache.path, '星河')).create();
    final first = await File(p.join(book.path, '第1话.zip')).create();
    final second = await File(p.join(book.path, '第2话.zip')).create();
    messenger.setMockMethodCallHandler(desktop, (call) async {
      if (call.method == 'getDirectoryPath') return book.path;
      return [first.path, if (call.arguments['multiple'] == true) second.path];
    });
    final selected = (await picker.pickFiles()).single;
    expect(selected.sessionDirectory, isNull);
    expect(selected.file.path, first.path);
    expect(selected.name, '第1话.zip');
    final names = await withMangaSelection<List<String>>(
      service,
      (files) async => [for (final file in files) file.name],
      multiple: true,
    );
    expect(names, ['第1话.zip', '第2话.zip']);
    for (final extra in ['a/b/c/page.JPG', 'ComicInfo.xml', 'a/b/c/d/too-deep.zip', '.hidden/01.jpg', 'note.txt']) {
      await File(p.join(book.path, extra)).create(recursive: true);
    }
    await Link(p.join(book.path, 'linked.zip')).create(first.path);
    final directory = (await picker.pickDirectory())!;
    expect(directory.directory.path, book.path);
    expect(directory.fileCount, 4);
    expect(directory.sessionDirectory, isNull);
    expect(await first.exists(), isTrue);
    expect(await second.exists(), isTrue);
  });
}
