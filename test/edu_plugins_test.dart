import 'dart:convert';
import 'dart:io';

import 'package:archive/archive.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import 'package:superxd/app_services.dart';
import 'package:superxd/domain/edu_adapter.dart';
import 'package:superxd/application/edu_plugins.dart';
import 'package:superxd/local/edu_plugin_store.dart';
import 'package:superxd/edu/edu_plugin_package.dart';
import 'package:synchronized/synchronized.dart';
import 'package:superxd/local/account_store.dart';
import 'package:superxd/local/developer_settings.dart';

import 'edu_plugin_manifest_test.dart' show sampleManifest;

List<int> bundle({String version = '1.0.0'}) {
  final manifest = sampleManifest()..['version'] = version;
  return ZipEncoder().encode(
    Archive()
      ..add(ArchiveFile.string('manifest.json', jsonEncode(manifest)))
      ..add(
        ArchiveFile.string(
          'index.js',
          r'''defineAdapter({login:()=>({status:'ok',loginId:'synthetic'}),profile:()=>({loginId:'synthetic'}),terms:()=>({terms:[]})});''',
        ),
      ),
  );
}

void main() {
  setUpAll(() {
    TestWidgetsFlutterBinding.ensureInitialized();
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
  });
  test('最多10个插件、同版本内容不可变、坏文件忽略与删除落盘', () async {
    final dir = await Directory.systemTemp.createTemp('edu-plugins-limit-');
    final storage = FileEduPluginStorage(dir);
    final plugins = EduPlugins(
      storage: storage,
      read: (bytes) => readEduPluginPackage(bytes, appBuild: 51),
      checkPackage: (_) async {},
      bindingCount: (_) async => 0,
      developerMode: () => true,
      mutationLock: Lock(),
    );
    try {
      await plugins.load();
      List<int> custom(String id, {String description = 'synthetic'}) {
        final manifest = sampleManifest()
          ..['id'] = id
          ..['description'] = description;
        return ZipEncoder().encode(
          Archive()
            ..add(ArchiveFile.string('manifest.json', jsonEncode(manifest)))
            ..add(ArchiveFile.string('index.js', 'defineAdapter({});')),
        );
      }

      for (var index = 0; index < 10; index++) {
        expect(
          (await plugins.install(
            custom('io.synthetic.plugin$index'),
            'test.sxdedu',
          )).ok,
          true,
        );
      }
      expect(
        (await plugins.install(
          custom('io.synthetic.extra'),
          'test.sxdedu',
        )).error,
        '本机插件已达到10个上限',
      );
      expect(
        (await plugins.install(
          custom('io.synthetic.plugin0', description: 'changed'),
          'test.sxdedu',
        )).error,
        '同一版本的插件内容不能改变',
      );
      expect(
        (await plugins.install([1, 2, 3], 'test.sxdedu')).error,
        startsWith('包：'),
      );
      expect((await plugins.remove('io.synthetic.plugin0')).ok, true);
      expect(await storage.load(), hasLength(9));
      await File('${dir.path}/${'a' * 64}.json').writeAsString('broken');
      expect(await storage.load(), hasLength(9));
    } finally {
      plugins.dispose();
      await dir.delete(recursive: true);
    }
  });
  test('系统选择器将合法插件改名为 .bin 时仍可安装，伪装的包被拒绝', () async {
    final dir = await Directory.systemTemp.createTemp('edu-picked-');
    final store = await AccountStore.open(directory: '${dir.path}/db');
    final developer = DeveloperSettings.memory(enabled: true);
    final schools = await openEduSchools(
      dir,
      store,
      developer: developer,
      appBuild: 51,
    );
    final plugins = schools.plugins!;
    try {
      final valid = await plugins.install(bundle(), 'kingo-reference.bin');
      expect(valid.error, isNull);
      expect(valid.plugin!.package.manifest.id, 'io.github.synthetic.kingo');
      for (final name in ['invalid.bin', 'invalid.sxdedu']) {
        expect(
          (await plugins.install([1, 2, 3], name)).error,
          startsWith('包：'),
        );
      }
      expect(plugins.installed, hasLength(1));
    } finally {
      schools.dispose();
      developer.dispose();
      await store.close();
      await dir.delete(recursive: true);
    }
  });

  test('安装与自检、设备文件重启、开发者模式隐藏恢复及删除通知', () async {
    final dir = await Directory.systemTemp.createTemp('edu-plugins-');
    final accounts = await AccountStore.open(directory: '${dir.path}/db');
    final developer = DeveloperSettings.memory(enabled: true);
    final schools = await openEduSchools(
      dir,
      accounts,
      developer: developer,
      appBuild: 51,
    );
    final plugins = schools.plugins!;
    var notifications = 0;
    plugins.addListener(() => notifications++);
    try {
      final result = await plugins.install(bundle(), 'synthetic.sxdedu');
      expect(result.ok, true);
      expect(plugins.installed, hasLength(1));
      expect(notifications, 1);
      expect(
        (await plugins.check(result.plugin!.package.manifest.id)).ok,
        true,
      );
      final custom = await schools.addCustom(
        result.plugin!.package.manifest.id,
        '合成学校',
        'https://example.edu',
      );
      expect(custom.ok, true);
      expect(
        eduAdaptersOf(schools)
            .create(schoolId: custom.entry!.profile.id)
            .capabilities,
        contains(EduCapability.password),
      );
      await developer.setEnabled(false);
      expect(schools.byId(custom.entry!.profile.id), null);
      expect(plugins.installed, hasLength(1));
      await developer.setEnabled(true);
      expect(schools.byId(custom.entry!.profile.id), isNotNull);
      final restored = await openEduSchools(
        dir,
        accounts,
        developer: developer,
        appBuild: 51,
      );
      expect(restored.plugins!.installed, hasLength(1));
      expect(restored.byId(custom.entry!.profile.id), isNotNull);
      for (var i = 0; i < 205; i++) {
        plugins.record(result.plugin!.package.manifest.id, 'info', 'synthetic');
      }
      expect(plugins.logs(result.plugin!.package.manifest.id), hasLength(200));
      expect(
        (await plugins.remove(result.plugin!.package.manifest.id)).ok,
        true,
      );
      expect(plugins.installed, isEmpty);
    } finally {
      await accounts.close();
      schools.dispose();
      developer.dispose();
      await dir.delete(recursive: true);
    }
  });
}
