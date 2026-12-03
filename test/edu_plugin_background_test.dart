import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:superxd/app_background_sync.dart';
import 'package:superxd/app_services.dart';
import 'package:superxd/gateway/account_gateway.dart';
import 'package:superxd/local/account_store.dart';
import 'package:superxd/local/developer_settings.dart';

import 'edu_plugin_upgrade_test.dart' show plugin;

void main() {
  setUpAll(() {
    TestWidgetsFlutterBinding.ensureInitialized();
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
  });
  test('后台入口加载本机插件及自填学校，按绑定恢复并执行 JS', () async {
    final dir = await Directory.systemTemp.createTemp('edu-plugin-background-');
    final developer = DeveloperSettings.memory(enabled: true);
    final store = await AccountStore.open(directory: '${dir.path}/db');
    final schools = await openEduSchools(
      dir,
      store,
      developer: developer,
      appBuild: 51,
    );
    final accounts = AccountGateway(
      store: store,
      adaptersFactory: () => eduAdaptersOf(schools),
      schoolBindingGuard: schools.withSchoolBinding,
    );
    try {
      expect(
        (await schools.plugins!.install(
          plugin('1.0.0'),
          'synthetic.sxdedu',
        )).ok,
        true,
      );
      final school = (await schools.addCustom(
        'io.github.synthetic.kingo',
        '合成学校',
        'https://synthetic.example',
      )).entry!;
      final notice = schools.plugins!.distribution!.notice(school.profile.adapterId)!;
      expect((await schools.plugins!.distribution!.agree(notice.id, notice.digest)).ok, true);
      expect(
        (await accounts.login(
          'synthetic',
          'synthetic',
          schoolId: school.profile.id,
        )).ok,
        true,
      );
      await accounts.close();
      schools.dispose();
      await File('${dir.path}/developer.json')
          .writeAsString(jsonEncode({'enabled': true}));
      await File('${dir.path}/legal_notice.json')
          .writeAsString(jsonEncode({'agreedRevision': 19}));
      var opened = false, executed = false;
      await headlessAutoSync(
        DateTime.now().add(const Duration(seconds: 10)),
        support: dir,
        openGateway: () async {
          opened = true;
          final backgroundStore = await AccountStore.open(
            directory: '${dir.path}/db',
          );
          final registry = await openEduSchools(
            dir,
            backgroundStore,
            appBuild: 51,
          );
          final gateway = AccountGateway(
            store: backgroundStore,
            adaptersFactory: () => eduAdaptersOf(registry),
            schoolBindingGuard: registry.withSchoolBinding,
          );
          expect((await gateway.restoreLocalSession()).ok, true);
          expect(
            gateway.activeAdapterBinding!.adapterId,
            school.profile.adapterId,
          );
          expect((await gateway.syncTerms()).ok, true);
          executed = true;
          return gateway;
        },
      );
      expect(opened, true);
      expect(executed, true);
    } finally {
      developer.dispose();
      await accounts.close();
      await dir.delete(recursive: true);
    }
  });
}
