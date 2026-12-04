import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:synchronized/synchronized.dart';
import 'package:superxd/local/credential_store.dart';
import 'package:superxd/local/app_database.dart';
import 'package:superxd/edu/script_adapter.dart';
import 'package:superxd/edu/edu_adapters.dart';
import 'package:superxd/app_services.dart';
import 'package:superxd/application/edu_plugins.dart';
import 'package:superxd/application/edu_schools.dart';
import 'package:superxd/device/edu_distribution_source.dart';
import 'package:superxd/device/signed_content.dart';
import 'package:superxd/domain/school_profile.dart';
import 'package:superxd/edu/edu_plugin_package.dart';
import 'package:superxd/gateway/account_gateway.dart';
import 'package:superxd/local/account_store.dart';
import 'package:superxd/local/edu_plugin_store.dart';
import 'package:superxd/local/edu_distribution_storage.dart';

import 'content_signing_support.dart';
import 'edu_distribution_test.dart' show pluginEntry, pluginId, payload;
import 'edu_plugin_upgrade_test.dart' show plugin;
import 'edu_schools_test.dart' show MemorySchools;

void main() {
  test('从选校原地安装到登录、同步期间换版、跨主版本回滚、换适配与旧代次返回', () async {
    TestWidgetsFlutterBinding.ensureInitialized();
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
    final keys = await TestSigning.create(),
        dir = await Directory.systemTemp.createTemp('edu-signed-binding-');
    addTearDown(() => dir.delete(recursive: true));
    final store = await AccountStore.open(directory: '${dir.path}/db'),
        lock = Lock();
    var now = DateTime.utc(2026, 12, 1),
        bytes = Uint8List(0),
        envelope = Uint8List(0);
    const rawSchool = {
      'id': 'campus',
      'name': '合成学校',
      'origin': 'https://synthetic.example',
      'aliases': ['合成'],
      'options': <String, String>{},
    };
    const sid = '$pluginId:campus';
    Future<void> offer(String version) async {
      now = now.add(const Duration(days: 1));
      bytes = Uint8List.fromList(
        plugin(
          version,
          fields: {
            'schools': [rawSchool],
          },
        ),
      );
      final catalog = payload(
        now.day,
        plugins: [pluginEntry(bytes, version)],
        schools: [
          {...rawSchool, 'id': sid, 'adapterId': pluginId},
        ],
      );
      envelope = utf8.encode(
        jsonEncode(
          await keys.seal(catalog, SignedContent.eduPlugin, [keys.offline]),
        ),
      );
    }

    final source = RelayEduDistribution(
      [EduDistributionLocation.relay('https://relay.example')],
      keys: keys.keys,
      client: MockClient(
        (r) async => http.Response.bytes(
          r.url.path.endsWith('catalog') ? envelope : bytes,
          200,
        ),
      ),
    );
    addTearDown(source.close);
    final distribution = EduDistribution(
      storage: FileEduDistribution(dir),
      source: source,
      appBuild: 51,
      canDownload: () => true,
      canRefresh: () => true,
      now: () => now,
    );
    final manager = EduPlugins(
      distribution: distribution,
      storage: FileEduPluginStorage(dir),
      read: (b) => readEduPluginPackage(b, appBuild: 51),
      checkPackage: (_) async {},
      bindingCount: store.bindingCountForAdapter,
      developerMode: () => true,
      mutationLock: lock,
    );
    await manager.load();
    final schools = EduSchools(
      memory: MemorySchools(),
      builtins: [],
      bindingCount: store.bindingCountForSchool,
      plugins: manager,
      mutationLock: lock,
    );
    await schools.load();
    manager.addListener(schools.pluginsChanged);
    addTearDown(schools.dispose);
    final created = <ScriptAdapter>[];
    final accounts = AccountGateway(
      credentials: _SavedCredential(),
      store: store,
      adaptersFactory: () {
        final adapters = eduAdaptersOf(schools);
        return EduAdapters(
          schools: adapters.schools,
          factories: {
            for (final entry in adapters.factories.entries)
              entry.key: (school) {
                final adapter = entry.value(school);
                if (adapter is ScriptAdapter) created.add(adapter);
                return adapter;
              },
          },
        );
      },
      schoolBindingGuard: schools.withSchoolBinding,
    );
    addTearDown(accounts.close);
    await offer('1.0.0');
    await distribution.refresh();
    expect(
      schools.byId(sid)!.availability,
      EduSchoolAvailability.downloadRequired,
    );
    expect((await distribution.install(pluginId)).ok, true);
    expect(schools.byId(sid)!.availability, EduSchoolAvailability.available);
    expect(
      (await accounts.login('synthetic', 'secret', schoolId: sid)).error?.code,
      'ADAPTER_CONSENT_REQUIRED',
    );
    final notice = distribution.notice(pluginId)!;
    await distribution.agree(pluginId, notice.digest);
    expect(
      (await accounts.login('synthetic', 'secret', schoolId: sid)).ok,
      true,
    );
    final identity = accounts.activeIdentity!;
    await accounts.withSyncAdapter(() async {
      expect((await accounts.syncTerms()).ok, true);
      await offer('1.1.0');
      await distribution.refresh();
      expect(
        manager.byId(pluginId)!.package.manifest.version.toString(),
        '1.1.0',
      );
      expect((await accounts.syncTerms()).ok, true);
      expect(accounts.activeAdapterBinding!.adapterVersion, '1.0.0');
    });
    expect((await accounts.syncTerms()).ok, true);
    expect(accounts.activeAdapterBinding!.adapterVersion, '1.1.0');

    await accounts.withSyncAdapter(() async {
      final adapter = created.singleWhere(
        (a) => a.version == '1.1.0' && a.exportSession().contains('nonce'),
      );
      await offer('1.2.0');
      await distribution.refresh();
      // 合成插件缺少 nonce 时报告 SESSION_EXPIRED。
      adapter.clearSession();
      final database = await store.openAccount(identity);
      final saved = (await database.readSession())!;
      await database.writeSession(
        SavedSession(
          loginId: saved.loginId,
          displayName: saved.displayName,
          className: saved.className,
          cookieJson: adapter.exportSession(),
          savedAt: saved.savedAt,
        ),
      );
      final result = await accounts.syncTerms();
      expect(result.ok, true);
      expect(
        accounts.activeAdapterBinding!.adapterVersion,
        '1.1.0',
        reason: '自动重登与重放必须沿用本轮的包',
      );
    });
    expect((await accounts.syncTerms()).ok, true);
    expect(accounts.activeAdapterBinding!.adapterVersion, '1.2.0');
    await offer('2.0.0');
    await distribution.refresh();
    await distribution.install(pluginId);
    expect((await accounts.syncTerms()).error?.code, 'ADAPTER_UNAVAILABLE');
    expect(
      (await accounts.login('synthetic', 'secret', schoolId: sid)).ok,
      true,
    );
    expect((await distribution.rollback(pluginId)).ok, true);
    expect((await accounts.syncTerms()).error?.code, 'ADAPTER_UNAVAILABLE');
    expect((await accounts.listTerms()).ok, true);
    const alternate = 'io.synthetic.alternate',
        alternateSchool = '$alternate:campus';
    final second = await manager.install(
      plugin(
        '1.0.0',
        fields: {
          'id': alternate,
          'schools': [rawSchool],
        },
      ),
      'new.sxdedu',
    );
    expect(second.ok, true);
    final info = schools.accountInfo(
      accounts.activeAdapterBinding!,
      accounts.activeSchool!,
    );
    expect(info.alternatives.single.profile.id, alternateSchool);
    final generation = accounts.generation;
    expect(
      (await accounts.changeAdapter(
        alternateSchool,
        'secret',
        expectedGeneration: generation,
      )).error?.code,
      'ADAPTER_CONSENT_REQUIRED',
    );
    await distribution.agree(alternate, second.plugin!.package.digest);
    final entered = Completer<void>(), proceed = Completer<void>();
    final lateResult = accounts.withSyncAdapter(() async {
      entered.complete();
      await proceed.future;
      return accounts.syncTerms();
    });
    await entered.future;
    expect(
      (await accounts.changeAdapter(
        alternateSchool,
        'secret',
        expectedGeneration: generation,
      )).ok,
      true,
    );
    proceed.complete();
    expect((await lateResult).error?.code, 'ACCOUNT_CHANGED');
    expect(store.keyOf(accounts.activeIdentity!), store.keyOf(identity));
    expect(accounts.activeAdapterBinding!.adapterId, alternate);
    expect(
      (await accounts.changeAdapter(
        sid,
        'secret',
        expectedGeneration: generation,
      )).error?.code,
      'ACCOUNT_CHANGED',
    );
  });
}

class _SavedCredential implements CredentialStore {
  @override
  Future<RememberedCredential?> read(String accountKey) async =>
      const RememberedCredential(account: 'synthetic', password: 'secret');
  @override
  Future<void> write(
    String accountKey,
    RememberedCredential credential,
  ) async {}
  @override
  Future<void> delete(String accountKey) async {}
}
