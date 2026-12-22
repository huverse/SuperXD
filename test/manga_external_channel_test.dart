import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

import 'package:superxd/device/manga_external_storage.dart';
import 'package:superxd/domain/campus_platform.dart';
import 'package:superxd/domain/manga_library_models.dart';
import 'package:superxd/domain/manga_models.dart';
import 'package:superxd/domain/manga_remote_models.dart';
import 'package:superxd/domain/manga_storage_location.dart';
import 'package:superxd/local/manga_auto_backup.dart';

import 'manga_backup_support.dart';

void main() {
  final messenger = TestWidgetsFlutterBinding.ensureInitialized().defaultBinaryMessenger;
  const paths = MethodChannel('plugins.flutter.io/path_provider');
  const native = MethodChannel('superxd/manga_storage');
  final saf = File('android/app/src/main/kotlin/com/superxd/superxd/MangaExternalStorage.kt');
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

    test('${os.wireName} 仅把明确拒写的同名冲突转为 conflict，其他发布失败保留原码', () async {
      storage = DeviceMangaExternalStorage(baseDirectory: base, os: os);
      const target = ['autobackup', 'manual.tachibk'];
      final backup = File(p.join(base.path, 'autobackup', target.last));
      final staging = Directory(p.join(base.path, 'staging', '1'));
      final methods = <String>[];
      var code = 'STORAGE_CONFLICT';
      messenger.setMockMethodCallHandler(native, (call) async {
        methods.add(call.method);
        throw PlatformException(code: code, message: '提供方原始信息');
      });
      final conflict = throwsA(
        isA<MangaException>()
            .having((error) => error.code, 'code', MangaErrorCode.conflict)
            .having((error) => error.message, 'message', '外部目录已有同名文件'),
      );
      await expectLater(storage.writeFile(target, backup), conflict);
      await expectLater(storage.writeDirectory(['downloads', '图源', '星河', '一'], staging), conflict);
      code = os == CampusOs.android ? 'STORAGE_FAILED' : 'MANGA_STORAGE';
      await expectLater(
        storage.writeFile(target, backup),
        throwsA(isA<PlatformException>().having((error) => error.code, 'code', code)),
      );
      expect(methods, ['writeFile', 'writeDirectory', 'writeFile']);
    });
  }

  // 方法通道替身无法执行 SAF。另守护 Kotlin 的错误分支，设备上仍需注入目录加载和改名竞态。
  test('Android SAF 两次判空遇到 EXTRA_LOADING 或游标错误均早于发布，清理不明保留未确认状态', () async {
    final source = await saf.readAsString();
    expect(source, contains('!extras.getBoolean(DocumentsContract.EXTRA_LOADING)'));
    expect(source, contains('extras.getString(DocumentsContract.EXTRA_ERROR) == null'));
    final write = source.substring(
      source.indexOf('private fun publish(call:'),
      source.indexOf('private fun operate('),
    );
    expect(write, contains('tree?.publicationStarted == true'));
    expect(write, contains('error is StorageConflict || error is StorageUnconfirmed'));
    expect(write, contains('throw StorageNotPublished(error)'));
    expect(source, contains('result.error("STORAGE_NOT_PUBLISHED"'));

    final publish = source.substring(
      source.indexOf('fun publish(path:'),
      source.indexOf('val published = stat(renamed)'),
    );
    final first = publish.indexOf('requireVacant(parent, name)');
    final stage = publish.indexOf('write(source, temp)');
    final last = publish.lastIndexOf('requireVacant(parent, name)');
    final rename = publish.indexOf('DocumentsContract.renameDocument');
    expect(first, isNonNegative);
    expect(stage, greaterThan(first));
    expect(last, greaterThan(stage));
    expect(rename, greaterThan(last));
    expect(RegExp('publicationStarted = true').allMatches(publish), hasLength(2));
    expect(publish.substring(last, rename), contains('publicationStarted = true'));
    expect(publish.substring(first, stage), matches(RegExp(r'publicationStarted = true\s+write\(source, existing\)')));
    final cleanup = publish.substring(publish.indexOf('catch (error: Exception)', rename));
    expect(cleanup, contains('verifyPublication {'));
    expect(cleanup, contains('check(DocumentsContract.deleteDocument(resolver, uri))'));
    expect(cleanup, contains('else check(publicationStarted)'));
  });

  test('Android SAF 末次判空发现重名，只在暂存回收成功后透传冲突，删除失败转未确认', () async {
    final source = await saf.readAsString();
    final verify = source.substring(
      source.indexOf('private fun verifyPublication'),
      source.indexOf('private fun create(parent:'),
    );
    expect(verify, matches(RegExp(r'catch \(_: Exception\) \{\s*throw StorageUnconfirmed\(\)')));
    final cleanup = source.substring(
      source.indexOf('if (publicationStarted && error !is StorageConflict)'),
      source.indexOf('val published = stat(renamed)'),
    );
    final guard = cleanup.indexOf('verifyPublication {');
    final remove = cleanup.indexOf(
      'if (stat(uri).name == temp.name) check(DocumentsContract.deleteDocument(resolver, uri))',
    );
    expect(guard, isNonNegative);
    expect(remove, greaterThan(guard));
    expect(cleanup.lastIndexOf('throw error'), greaterThan(remove));
  });

  for (final os in [CampusOs.android, CampusOs.ios, CampusOs.ohos]) {
    test('${os.wireName} 暂存或判空失败传递未发布，不能当成同名冲突或发布回执丢失', () async {
      storage = DeviceMangaExternalStorage(baseDirectory: base, os: os);
      const target = ['autobackup', 'manual.tachibk'];
      final backup = File(p.join(base.path, 'autobackup', target.last));
      final staging = Directory(p.join(base.path, 'staging', '1'));
      final methods = <String>[];
      messenger.setMockMethodCallHandler(native, (call) async {
        methods.add(call.method);
        throw PlatformException(code: 'STORAGE_NOT_PUBLISHED');
      });
      final notPublished = throwsA(
        isA<MangaExternalWriteNotPublished>().having((error) => error.code, 'code', MangaErrorCode.notPublished),
      );
      await expectLater(storage.writeFile(target, backup), notPublished);
      await expectLater(storage.writeDirectory(['downloads', '图源', '星河', '一'], staging), notPublished);
      expect(methods, ['writeFile', 'writeDirectory']);
    });
  }

  test('Android SAF 改名抛错仅在目标缺失且确认原位暂存删除成功后报告未发布', () async {
    final source = await saf.readAsString();
    final rename = source.substring(
      source.indexOf('checkNotNull(DocumentsContract.renameDocument'),
      source.indexOf('val published = stat(renamed)'),
    );
    final guard = rename.indexOf('try {', rename.indexOf('catch (failure: Exception)'));
    final first = rename.indexOf('val current = stat(uri)');
    final original = rename.indexOf('check(current.name == temp.name');
    final vacant = rename.indexOf('requireVacant(parent, name, exceptId = temp.id)');
    final recheck = rename.indexOf('val checked = stat(uri)');
    final cleanup = rename.indexOf('check(checked.name == temp.name');
    final deleted = rename.indexOf('check(DocumentsContract.deleteDocument(resolver, uri))');
    final failed = rename.indexOf('catch (_: Exception)');
    final isolated = rename.indexOf('throw StorageUnconfirmed()');
    final refused = rename.indexOf('throw StorageNotPublished(failure)');
    expect(guard, isNonNegative);
    expect(first, greaterThan(guard));
    expect(original, greaterThan(first));
    expect(vacant, greaterThan(original));
    expect(recheck, greaterThan(vacant));
    expect(cleanup, greaterThan(recheck));
    expect(deleted, greaterThan(cleanup));
    expect(failed, greaterThan(deleted));
    expect(isolated, greaterThan(failed));
    expect(refused, greaterThan(isolated));
    expect(rename, isNot(contains('throw failure')));
    expect(rename, contains('if (publicationStarted && error !is StorageConflict) throw error'));
    expect(source, contains('result.error("STORAGE_FAILED"'));
  });

  test('iOS 外部写入从绑定检查到暂存复制均早于独占改名，缓存复制不参与发布分流', () async {
    final source = await File('ios/Runner/MangaExternalStorage.swift').readAsString();
    expect(source, contains('FlutterError(code: "STORAGE_NOT_PUBLISHED"'));
    expect(source, contains('try perform(method, args) { publicationStarted = true }'));
    expect(source, contains('!publicationStarted && (method == "writeFile" || method == "writeDirectory")'));
    expect(source, contains('publish(origin, to: target, folder: isFolder, beginPublication: beginPublication)'));
    expect(source, contains('publish(source, to: target, folder: false)'));
    final publish = source.substring(source.indexOf('private func publish('));
    final check = publish.indexOf('guard try inspect(target) == nil');
    final copy = publish.indexOf('try copy(source, to: temp)');
    final start = publish.indexOf('beginPublication()');
    expect(check, isNonNegative);
    expect(copy, greaterThan(check));
    expect(start, greaterThan(copy));
    expect(publish.indexOf('Darwin.renamex_np'), greaterThan(start));
  });

  test('iOS 独占改名重名或普通失败，原暂存回收未确认时优先提示额外副本', () async {
    final source = await File('ios/Runner/MangaExternalStorage.swift').readAsString();
    final rename = source.substring(source.indexOf('Darwin.renamex_np'), source.indexOf('private func copy('));
    final conflict = rename.indexOf('let conflict = errno == EEXIST');
    final recheck = rename.indexOf('if !conflict {');
    final vacant = rename.indexOf('guard try inspect(target) == nil');
    final check = rename.indexOf('guard try inspect(temp) == staged');
    final cleanup = rename.indexOf('try files.removeItem(at: temp)');
    final failed = rename.indexOf('catch {', cleanup);
    final isolated = rename.indexOf('throw Failure.unconfirmed', failed);
    final confirmed = rename.indexOf('if conflict { throw Failure.conflict }');
    expect(conflict, isNonNegative);
    expect(recheck, greaterThan(conflict));
    expect(vacant, greaterThan(recheck));
    expect(check, greaterThan(vacant));
    expect(cleanup, greaterThan(check));
    expect(failed, greaterThan(cleanup));
    expect(isolated, greaterThan(failed));
    expect(rename.indexOf('throw Failure.conflict'), greaterThan(isolated));
    expect(confirmed, greaterThan(isolated));
    expect(rename.indexOf('throw Failure.notPublished'), greaterThan(confirmed));
    expect(rename, isNot(contains('try?')));
    expect(source, contains('catch MangaDirectory.Failure.unconfirmed'));
    expect(source, contains('FlutterError(code: "STORAGE_UNCONFIRMED"'));
  });

  for (final os in [CampusOs.android, CampusOs.ios, CampusOs.ohos]) {
    test('${os.wireName} 改名失败按暂存清理结果区分未发布和归属不明', () async {
      storage = DeviceMangaExternalStorage(baseDirectory: base, os: os);
      const target = ['autobackup', 'manual.tachibk'];
      final backup = File(p.joinAll([base.path, ...target]));
      var code = 'STORAGE_NOT_PUBLISHED';
      messenger.setMockMethodCallHandler(native, (call) async {
        expect(call.method, 'writeFile');
        throw PlatformException(code: code);
      });
      await expectLater(storage.writeFile(target, backup), throwsA(isA<MangaExternalWriteNotPublished>()));
      code = 'STORAGE_UNCONFIRMED';
      await expectLater(storage.writeFile(target, backup), throwsA(isA<MangaExternalWriteUnconfirmed>()));
    });

    test('${os.wireName} 重名后暂存清理失败，重启保留未确认提醒且不认领同摘要原件', () async {
      storage = DeviceMangaExternalStorage(baseDirectory: base, os: os);
      const name = 'manga_00000000-0000-4000-8000-000000000001.tachibk';
      final exportDir = await Directory(p.join(cache.path, 'manga_temp_export')).create();
      final backup = await File(p.join(exportDir.path, name)).writeAsBytes([1, 2, 3]);
      final original = File(p.join(root.path, name));
      final temporary = File(p.join(root.path, '.temporary'));
      final calls = <String>[];
      messenger.setMockMethodCallHandler(native, (call) async {
        calls.add(call.method);
        switch (call.method) {
          case 'currentLocation':
            return {'mode': 'external', 'displayPath': '合成目录', 'bindingId': 'book-tree', 'available': true};
          case 'exists':
            return original.exists();
          case 'writeFile':
            expect(call.arguments['relativePath'], ['autobackup', name]);
            await backup.copy(temporary.path);
            await backup.copy(original.path);
            throw PlatformException(code: 'STORAGE_UNCONFIRMED');
          default:
            fail('未预期的目录操作 ${call.method}');
        }
      });
      final store = MangaAutoBackupStore(base, externalStorage: storage);
      expect(await store.mirrorExport(backup, keepCount: 1), MangaBackupMirrorResult.unconfirmed);
      final reopened = MangaAutoBackupStore(base, externalStorage: storage);
      await reopened.resumeMirrors(keepCount: 1);
      expect(await reopened.backupWarningRevision(await storage.currentLocation()), isNotEmpty);
      expect(calls, ['currentLocation', 'exists', 'writeFile', 'currentLocation', 'currentLocation']);
      final index = File(p.join(base.path, 'autobackup', 'mirrors.json'));
      final data = jsonDecode(await index.readAsString()) as Map<String, Object?>;
      final target = (data['targets'] as List<Object?>).single as Map<String, Object?>;
      expect(target['unconfirmed'], [name]);
      for (final key in ['pending', 'unknown', 'written']) {
        expect(target[key], isEmpty);
      }
      expect(await original.readAsBytes(), [1, 2, 3]);
      expect(await temporary.readAsBytes(), [1, 2, 3]);
    });
  }

  for (final fault in MangaRenameFault.values) {
    test('桌面改名抛错 ${fault.name}，只在原位暂存回收成功且目标不存在时确认未发布', () async {
      final selected = await Directory(p.join(root.path, 'selected')).create();
      storage = DeviceMangaExternalStorage(
        baseDirectory: base,
        os: CampusOs.other,
        directoryPicker: () async => selected.path,
      );
      await storage.pickExternalDirectory();
      const target = ['autobackup', 'manual.tachibk'];
      final backup = await File(p.join(root.path, target.last)).writeAsBytes([1, 2, 3]);
      final script = MangaRenameOverrides(fault);
      final refused = fault == MangaRenameFault.refused;
      await expectLater(
        IOOverrides.runWithIOOverrides(() => storage.writeFile(target, backup), script),
        throwsA(refused ? isA<MangaExternalWriteNotPublished>() : isA<MangaExternalWriteUnconfirmed>()),
      );
      expect(script.attempts, 1);
      expect(script.cleanups, refused || fault == MangaRenameFault.cleanup ? 1 : 0);
      final original = File(p.joinAll([selected.path, ...target]));
      if (fault == MangaRenameFault.occupied || fault == MangaRenameFault.moved) {
        expect(await original.readAsBytes(), [1, 2, 3]);
      } else {
        expect(await original.exists(), isFalse);
        expect(await original.parent.list().isEmpty, refused);
        if (fault == MangaRenameFault.replaced) {
          final folder = await original.parent.list().single;
          expect(await File(p.join(folder.path, 'entry')).readAsBytes(), [4, 5, 6, 7]);
        }
      }
    });
  }

  test('桌面写入前无法读取备份源时报告未发布，目标与暂存均未生成', () async {
    final selected = await Directory(p.join(root.path, 'selected')).create();
    storage = DeviceMangaExternalStorage(
      baseDirectory: base,
      os: CampusOs.other,
      directoryPicker: () async => selected.path,
    );
    await storage.pickExternalDirectory();
    const target = ['autobackup', 'manual.tachibk'];
    await expectLater(
      storage.writeFile(target, File(p.joinAll([base.path, ...target]))),
      throwsA(isA<MangaException>().having((error) => error.code, 'code', MangaErrorCode.notPublished)),
    );
    expect(await Directory(p.join(selected.path, 'autobackup')).list().isEmpty, isTrue);
  });

  // 设备上还需在末次判空后注入 FLAG_PARTIAL 或多个同名节点，让 renameDocument 返回 null 或抛错。
  test('Android SAF 判空遇不同 ID 同名项即冲突，改名抛错后复查遇同名项一律隔离', () async {
    final source = await saf.readAsString();
    final vacancy = source.substring(
      source.indexOf('private fun requireVacant'),
      source.indexOf('private fun verifyPublication'),
    );
    expect(vacancy, contains('children(parent, name)'));
    expect(vacancy, contains('if (it.id != exceptId) throw StorageConflict()'));
    expect(vacancy, isNot(contains('.usable')));
    final rename = source.substring(
      source.indexOf('checkNotNull(DocumentsContract.renameDocument'),
      source.indexOf('val published = stat(renamed)'),
    );
    expect(rename, isNot(contains('failure is FileAlreadyExistsException')));
    expect(rename, isNot(contains('throw StorageConflict()')));
    expect(rename, contains('throw StorageUnconfirmed()'));
    expect(rename, contains('current.name == temp.name'));
    expect(rename, contains('requireVacant(parent, name, exceptId = temp.id)'));
    expect(rename, isNot(contains('child(parent, name)')));
    expect(source, contains('result.error("STORAGE_CONFLICT"'));
  });

  test('Android SAF 自动另名仅回收返回的文档，确认 ID 消失后才能报告冲突', () async {
    final source = await saf.readAsString();
    final publish = source.substring(
      source.indexOf('val published = stat(renamed)'),
      source.indexOf('fun deleteEntry('),
    );
    expect(publish, contains('renamed == document(published.id)'));
    expect(publish, contains('if (published.name != name)'));
    expect(publish, contains('it.id == published.id'));
    expect(publish, contains('it.name == published.name'));
    expect(publish, isNot(contains('deleteDocument(resolver, uri)')));
    final deleted = publish.indexOf('check(found && DocumentsContract.deleteDocument(resolver, renamed))');
    final confirmed = publish.indexOf('children(parent) { check(it.id != published.id) }');
    expect(deleted, isNonNegative);
    expect(confirmed, greaterThan(deleted));
    expect(publish.indexOf('throw StorageConflict()'), greaterThan(confirmed));
    expect(source, contains('throw StorageUnconfirmed()'));
    expect(source, contains('result.error("STORAGE_UNCONFIRMED"'));
  });

  test('Android SAF 冲突复查或另名回收不明，单独传递未确认状态且不按请求名清理', () async {
    const target = ['autobackup', 'manual.tachibk'];
    final backup = File(p.join(base.path, 'autobackup', target.last));
    final staging = Directory(p.join(base.path, 'staging', '1'));
    final methods = <String>[];
    messenger.setMockMethodCallHandler(native, (call) async {
      methods.add(call.method);
      throw PlatformException(code: 'STORAGE_UNCONFIRMED');
    });
    final unconfirmed = throwsA(isA<MangaExternalWriteUnconfirmed>());
    await expectLater(storage.writeFile(target, backup), unconfirmed);
    await expectLater(storage.writeDirectory(['downloads', '图源', '星河', '一'], staging), unconfirmed);
    expect(methods, ['writeFile', 'writeDirectory']);
  });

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
      {...entry, 'size': -2},
    ]) {
      rows = [entry, bad];
      await expectLater(storage.listEntries(book, maxDepth: 1), throwsFormatException);
    }
  });

  test('SAF 缺失大小按未知传递，单项查询和目录枚举均保留真实零字节', () async {
    expect(await saf.readAsString(), contains('if (cursor.isNull(4)) -1L else cursor.getLong(4).coerceAtLeast(-1L)'));
    const path = ['autobackup', 'manual.tachibk'];
    for (final size in <int?>[null, -1, 0, 3]) {
      final row = {...entry, 'relativePath': path, 'name': path.last, 'size': size};
      messenger.setMockMethodCallHandler(native, (call) async => call.method == 'statEntry' ? row : [row]);
      expect((await storage.lookupEntry(path))?.size, size ?? -1);
      expect((await storage.listEntries(['autobackup'])).single.size, size ?? -1);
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
