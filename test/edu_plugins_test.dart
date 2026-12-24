import 'dart:convert';
import 'dart:io';

import 'package:archive/archive.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import 'package:superxd/app_services.dart';
import 'package:superxd/domain/account.dart';
import 'package:superxd/domain/edu_adapter.dart';
import 'package:superxd/domain/school_profile.dart';
import 'package:superxd/application/edu_plugins.dart';
import 'package:superxd/gateway/account_gateway.dart';
import 'package:superxd/local/app_database.dart';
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

  test('安装与自检、设备文件重启、切换开发者模式不影响插件及删除通知', () async {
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
      final disabledEntry = schools.byId(custom.entry!.profile.id);
      expect(disabledEntry, isNotNull);
      expect(disabledEntry!.availability, EduSchoolAvailability.available);
      final pluginId = result.plugin!.package.manifest.id;
      expect((await plugins.check(pluginId)).ok, isFalse);
      plugins.record(pluginId, 'info', 'synthetic');
      expect(plugins.logs(pluginId), isEmpty);
      expect(disabledEntry.isCustom, true);
      expect(disabledEntry.system.displayName, '合成教务');
      expect(schools.profiles.any((p) => p.id == custom.entry!.profile.id), true);
      expect(plugins.installed, hasLength(1));
      await developer.setEnabled(true);
      expect(
        schools.byId(custom.entry!.profile.id)?.availability,
        EduSchoolAvailability.available,
      );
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

      // 绑定账号后关开发者模式冷启动恢复：仍保留学校名，且有账号占用时不能删该自填学校。
      final altStore = await AccountStore.open(directory: '${dir.path}/alt-db');
      final altSchools = await openEduSchools(
        dir,
        altStore,
        developer: developer,
        appBuild: 51,
      );
      final gateway = AccountGateway(
        store: altStore,
        adaptersFactory: () => eduAdaptersOf(altSchools),
        schoolBindingGuard: altSchools.withSchoolBinding,
      );
      final identity = const AccountIdentity(
        source: 'https://example.edu',
        loginId: '20260001',
      );
      final accountDb = await altStore.openAccount(identity);
      await accountDb.writeSession(
        const SavedSession(
          loginId: '20260001',
          displayName: '同学甲',
          className: '',
          cookieJson: '{"requiresLogin":false,"cookies":{},"session":{},"terms":[]}',
          savedAt: '2026-12-04T00:00:00Z',
        ),
      );
      await accountDb.close();
      await altStore.activate(
        identity,
        displayName: '同学甲',
        binding: AccountAdapterBinding(
          schoolId: custom.entry!.profile.id,
          adapterId: result.plugin!.package.manifest.id,
          adapterVersion: '1.0.0',
        ),
      );
      await developer.setEnabled(false);
      expect((await gateway.restoreSession()).ok, true);
      expect(gateway.activeSchool?.name, '合成学校', reason: '本机插件可用并保留校名');
      expect(
        (await altSchools.removeCustom(custom.entry!.profile.id)).accountsUsing,
        1,
      );
      await gateway.logout();
      await gateway.close();
      altSchools.dispose();
      await developer.setEnabled(true);

      expect(
        (await plugins.remove(result.plugin!.package.manifest.id)).ok,
        true,
      );
      expect(plugins.installed, isEmpty);
      final orphan = schools.byId(custom.entry!.profile.id);
      expect(orphan?.availability, EduSchoolAvailability.incompatible, reason: '插件删掉后自填学校仍可看见并删除');
      expect((await schools.removeCustom(custom.entry!.profile.id)).removed, true);
      expect(schools.byId(custom.entry!.profile.id), isNull);
      restored.dispose();
    } finally {
      await accounts.close();
      schools.dispose();
      developer.dispose();
      await dir.delete(recursive: true);
    }
  });
}
