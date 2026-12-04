import 'dart:convert';
import 'dart:io';

import 'package:archive/archive.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import 'package:superxd/app_services.dart';
import 'package:superxd/gateway/account_gateway.dart';
import 'package:superxd/local/account_store.dart';
import 'package:superxd/local/developer_settings.dart';

import 'edu_plugin_manifest_test.dart' show sampleManifest;

List<int> plugin(String version, {Map<String, Object?>? fields}) {
  final manifest = sampleManifest()
    ..['version'] = version
    ..addAll(fields ?? {});
  return ZipEncoder().encode(
    Archive()
      ..add(ArchiveFile.string('manifest.json', jsonEncode(manifest)))
      ..add(
        ArchiveFile.string(
          'index.js',
          r'''defineAdapter({login:()=>{sxd.session.set('nonce','synthetic');return {status:'ok',loginId:'synthetic',terms:[{id:'2026-0',name:'合成学期',year:'2026'}]};},profile:()=>({loginId:'synthetic'}),terms:()=>{if(sxd.session.get('nonce')!=='synthetic')throw sxd.fail('SESSION_EXPIRED');return {terms:[{id:'2026-0',name:'合成学期',year:'2026'}]};}});''',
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
  test('插件同主版本保留会话、主版本清会话但保留本机，禁用再开启恢复', () async {
    final dir = await Directory.systemTemp.createTemp('edu-upgrade-');
    final developer = DeveloperSettings.memory(enabled: true);
    final store = await AccountStore.open(directory: '${dir.path}/db');
    final schools = await openEduSchools(
      dir,
      store,
      developer: developer,
      appBuild: 51,
    );
    final plugins = schools.plugins!;
    AccountGateway gateway() => AccountGateway(
      store: store,
      adaptersFactory: () => eduAdaptersOf(schools),
      schoolBindingGuard: schools.withSchoolBinding,
    );
    var accounts = gateway();
    try {
      expect((await plugins.install(plugin('1.0.0'), 'test.sxdedu')).ok, true);
      final entry = (await schools.addCustom(
        'io.github.synthetic.kingo',
        '合成学校',
        'https://synthetic.example',
      )).entry!;
      expect(
        (await accounts.login(
          'synthetic',
          'synthetic',
          schoolId: entry.profile.id,
        )).error?.code,
        'ADAPTER_CONSENT_REQUIRED',
      );
      final notice = plugins.distribution!.notice(entry.profile.adapterId)!;
      expect(
        (await plugins.distribution!.agree(notice.id, notice.digest)).ok,
        true,
      );
      expect(
        (await accounts.login(
          'synthetic',
          'synthetic',
          schoolId: entry.profile.id,
        )).ok,
        true,
      );
      final identity = accounts.activeIdentity!;
      final key = store.keyOf(identity);
      expect((await plugins.remove(entry.profile.adapterId)).accountsUsing, 1);
      await plugins.install(plugin('1.1.0'), 'test.sxdedu');
      expect((await accounts.syncTerms()).ok, true, reason: '当前已登录实例升级后也用新适配');
      expect((await store.bindingOf(identity))!.adapterVersion, '1.1.0');
      await developer.setEnabled(false);
      expect((await accounts.syncTerms()).error!.code, 'ADAPTER_UNAVAILABLE');
      expect((await accounts.listTerms()).ok, true);
      await developer.setEnabled(true);
      expect((await accounts.syncTerms()).ok, true);
      await plugins.install(plugin('2.0.0'), 'test.sxdedu');
      expect((await accounts.syncTerms()).error!.code, 'ADAPTER_UNAVAILABLE');
      expect((await accounts.listTerms()).ok, true);
      expect(store.keyOf(accounts.activeIdentity!), key);
      expect((await store.bindingOf(identity))!.adapterVersion, '2.0.0');
      expect(
        (await accounts.login(
          'synthetic',
          'synthetic',
          schoolId: entry.profile.id,
        )).ok,
        true,
      );
      expect((await accounts.syncTerms()).ok, true);
    } finally {
      await accounts.close();
      developer.dispose();
      schools.dispose();
      await dir.delete(recursive: true);
    }
  });
}
