import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:synchronized/synchronized.dart';
import 'package:superxd/application/edu_plugins.dart';
import 'package:superxd/application/edu_schools.dart';
import 'package:superxd/device/edu_distribution_source.dart';
import 'package:superxd/device/signed_content.dart';
import 'package:superxd/domain/edu_plugin.dart';
import 'package:superxd/edu/edu_plugin_package.dart';
import 'package:superxd/local/edu_distribution_storage.dart';
import 'package:superxd/local/edu_plugin_store.dart';

import '../tool/content_signing.dart';
import '../tool/edu_catalog.dart';
import '../tool/edu_repository.dart' show eduCheckSigner, verifyEduSite;
import 'content_signing_support.dart';
import 'edu_plugin_manifest_test.dart' show sampleManifest;
import 'edu_schools_test.dart' show MemorySchools;

const pluginId = 'io.github.synthetic.kingo';
Uint8List bundle(
  String version, {
  List<String> cookies = const ['ONE'],
  String id = pluginId,
}) {
  final manifest = sampleManifest()
    ..['version'] = version
    ..['readCookies'] = cookies
    ..['id'] = id;
  return Uint8List.fromList(
    ZipEncoder().encode(
      Archive()
        ..add(ArchiveFile.string('manifest.json', jsonEncode(manifest)))
        ..add(ArchiveFile.string('index.js', 'defineAdapter({});')),
      modified: DateTime.utc(1980),
    ),
  );
}

Map<String, Object?> pluginEntry(Uint8List bytes, String version) => {
  'id': pluginId,
  'version': version,
  'apiVersion': 1,
  'minAppBuild': 51,
  'name': '合成',
  'description': '',
  'systemName': '合成系统',
  'file': 'synthetic.sxdedu',
  'size': bytes.length,
  'sha256': sha256.convert(bytes).toString(),
  'maintainers': ['合成维护者'],
};
Map<String, Object?> school(int i) => {
  'id': 'catalog:school-$i',
  'name': '合成学校$i',
  'aliases': ['简称$i'],
  'initials': 'hcxx',
  'origin': 'https://school-$i.example',
  'options': {'dataQuota': '6'},
  'adapterId': 'builtin.kingo',
};
Map<String, Object?> payload(
  int number, {
  List<Map<String, Object?>> plugins = const [],
  List<Map<String, Object?>> schools = const [],
}) => {
  'format': 1,
  'version': number,
  'publishedAt': '2026-12-02T08:00:00Z',
  'schools': schools,
  'plugins': plugins,
};
EduCatalog decode(Map<String, Object?> data) =>
    EduCatalog.decode(utf8.encode(jsonEncode(data)));

void main() {
  late TestSigning signing;
  late SigningKey key;
  setUpAll(() async {
    signing = await TestSigning.create();
    key = await SigningKey.fromSeed(
      List.filled(32, 4),
      SignedContent.eduPlugin,
      keys: signing.keys,
    );
  });
  Future<Uint8List> seal(Map<String, Object?> data) async => utf8.encode(
    jsonEncode(await signing.seal(data, SignedContent.eduPlugin, [key])),
  );
  test('目录字段和上限逐项校验，错误带字段路径', () {
    final plugin = pluginEntry(bundle('1.0.0'), '1.0.0'), config = school(0);
    final ok = decode(payload(1, plugins: [plugin], schools: [config]));
    expect(ok.schools.single.profile.options['dataQuota'], 6);
    void reject(Map<String, Object?> data, String field) {
      expect(
        () => decode(data),
        throwsA(isA<EduPluginInvalid>().having((e) => e.field, 'field', field)),
      );
    }

    for (final entry in {
      'format': 2,
      'version': 0,
      'publishedAt': '2026-02-30T12:00:00Z',
      'schools': 42,
      'plugins': false,
    }.entries) {
      reject({...payload(1), entry.key: entry.value}, entry.key);
    }
    reject({...payload(1), 'other': 1}, 'catalog.other');
    for (final entry in {
      'id': 'builtin.kingo',
      'version': '1.0',
      'minAppBuild': '51',
      'apiVersion': 0,
      'file': '../a.sxdedu',
      'name': '',
      'description': 'x' * 201,
      'systemName': '',
      'size': 0,
      'sha256': 'A' * 64,
      'maintainers': <String>[],
      'withdrawn': null,
      'other': 0,
    }.entries) {
      reject(
        payload(
          1,
          plugins: [
            {...plugin, entry.key: entry.value},
          ],
        ),
        'plugins[0].${entry.key}',
      );
    }
    for (final entry in {
      'id': 'other',
      'name': '',
      'adapterId': 'missing',
      'aliases': false,
      'origin': 'file:///example',
      'options': <String>[],
      'initials': 'Ab',
      'unknown': 1,
    }.entries) {
      reject(
        payload(
          1,
          schools: [
            {...config, entry.key: entry.value},
          ],
        ),
        'schools[0].${entry.key}',
      );
    }
    reject(
      payload(
        1,
        schools: [
          {
            ...config,
            'options': {'unknown': '1'},
          },
        ],
      ),
      'schools[0].options.unknown',
    );
    reject(payload(1, plugins: [plugin, plugin]), 'plugins[1].version');
    reject(
      payload(
        1,
        plugins: [
          plugin,
          {...plugin, 'version': '1.0.1'},
        ],
      ),
      'plugins[1].id',
    );
    reject(payload(1, schools: [config, config]), 'schools[1].id');
    reject(payload(1, plugins: List.filled(201, plugin)), 'plugins');
    reject(payload(1, schools: List.filled(3001, config)), 'schools');
    expect(
      () => EduCatalog.decode(Uint8List(eduCatalogPayloadLimit + 1)),
      throwsA(isA<EduPluginInvalid>()),
    );
  });

  test('签名校验、错域、错钥、篡改；坏签名源本轮不再下载，连接失败也换源', () async {
    final bytes = bundle('1.0.0'),
        data = payload(1, plugins: [pluginEntry(bytes, '1.0.0')]);
    final good = await seal(data);
    final wrong = await signing.seal(data, SignedContent.eduPlugin, [
      signing.release,
    ]);
    final wrongDomain = await signing.seal(data, SignedContent.notes, [
      signing.offline,
    ]);
    final tampered = jsonDecode(utf8.decode(good)) as Map<String, dynamic>
      ..['signed'] = base64Url.encode([0, 1, 2]);
    final calls = <String>[];
    final source = RelayEduDistribution(
      [
        for (final host in ['bad', 'offline', 'ok'])
          EduDistributionLocation.relay('https://$host.example'),
      ],
      keys: signing.keys,
      client: MockClient((request) async {
        calls.add(request.url.host);
        if (request.url.host == 'offline.example') {
          throw const SocketException('offline');
        }
        if (request.url.path.endsWith('catalog')) {
          return http.Response.bytes(
            request.url.host == 'bad.example'
                ? utf8.encode(jsonEncode(wrong))
                : good,
            200,
          );
        }
        return http.Response.bytes(bytes, 200);
      }),
    );
    addTearDown(source.close);
    for (final invalid in [wrongDomain, wrong, tampered]) {
      await expectLater(
        source.verify(utf8.encode(jsonEncode(invalid))),
        throwsA(isA<SignedEnvelopeException>()),
      );
    }
    final copy = (await source.refresh(null)).copy!;
    expect(copy.catalog.version, 1);
    expect(calls, ['bad.example', 'offline.example', 'ok.example']);
    calls.clear();
    expect(
      await source.download(
        copy.catalog.plugins.single,
        cancel: Completer<void>().future,
        progress: (_) {},
      ),
      bytes,
    );
    expect(calls, ['offline.example', 'ok.example']);
  });

  test('P5 来源表固定中转在前，没配中转也保留 Pages', () {
    final locations = eduDistributionLocations('https://relay.example');
    expect(
      locations.first.catalog.toString(),
      'https://relay.example/v1/app/edu/catalog',
    );
    expect(
      locations.last.catalog.toString(),
      'https://huverse.github.io/superxd-edu-plugins/edu/catalog.json',
    );
    expect(eduDistributionLocations(null), hasLength(1));
  });
  test('中转非成功、超大与超时换到 Pages，Pages ETag 支持304', () async {
    final good = await seal(payload(1));
    for (final mode in ['status', 'large', 'timeout']) {
      final requested = <String>[];
      final source = RelayEduDistribution(
        eduDistributionLocations('https://relay.example'),
        keys: signing.keys,
        client: MockClient((r) async {
          requested.add(r.url.host);
          if (r.url.host == 'relay.example') {
            if (mode == 'timeout') throw TimeoutException('synthetic');
            if (mode == 'large') {
              return http.Response.bytes(
                Uint8List(eduCatalogEnvelopeLimit + 1),
                200,
              );
            }
            return http.Response('', 503);
          }
          if (r.headers['if-none-match'] == '"pages"') {
            return http.Response('', 304);
          }
          return http.Response.bytes(good, 200, headers: {'etag': '"pages"'});
        }),
      );
      final first = await source.refresh(null);
      expect(first.copy!.catalog.version, 1);
      expect(first.etag, '"pages"');
      final next = await source.refresh(first.etag);
      expect(next.copy, isNull);
      expect(next.etag, '"pages"');
      expect(requested, [
        'relay.example',
        'huverse.github.io',
        'relay.example',
        'huverse.github.io',
      ]);
      source.close();
    }
  });

  test('目录来源的404错误只带一个字段前缀', () async {
    final source = RelayEduDistribution(
      eduDistributionLocations(null),
      client: MockClient((_) async => http.Response('', 404)),
    );
    addTearDown(source.close);
    await expectLater(
      source.refresh(null),
      throwsA(
        isA<EduPluginInvalid>().having(
          (error) => error.message,
          'message',
          'catalog：目录服务器返回 404',
        ),
      ),
    );
  });
  late Directory dir;
  late EduPlugins manager;
  late EduDistribution distribution;
  late FileEduDistribution storage;
  late Uint8List bytes, envelope;
  Uint8List? snapshot;
  String? responseEtag, sentEtag;
  late DateTime now;
  late bool online;
  bool bothOffline = false;
  int requests = 0, downloads = 0;
  Completer<void>? downloadWait, started;
  Future<void> open({
    EduDistributionSource Function(EduDistributionSource)? wrapSource,
  }) async {
    final feed = RelayEduDistribution(
      eduDistributionLocations('https://relay.example'),
      keys: signing.keys,
      client: MockClient((req) async {
        if (bothOffline) throw const SocketException('synthetic outage');
        if (req.url.path.endsWith('/catalog')) {
          requests++;
          sentEtag = req.headers['if-none-match'];
          if (responseEtag != null && responseEtag == sentEtag) {
            return http.Response('', 304);
          }
          return http.Response.bytes(
            envelope,
            200,
            headers: {'etag': responseEtag ?? '"tag"'},
          );
        }
        downloads++;
        started?.complete();
        await downloadWait?.future;
        return http.Response.bytes(bytes, 200);
      }),
    );
    storage = FileEduDistribution(dir, readSnapshot: () async => snapshot);
    distribution = EduDistribution(
      storage: storage,
      source: wrapSource?.call(feed) ?? feed,
      appBuild: 51,
      canRefresh: () => online,
      canDownload: () => true,
      now: () => now,
    );
    manager = EduPlugins(
      distribution: distribution,
      storage: FileEduPluginStorage(Directory('${dir.path}/local')),
      read: (b) => readEduPluginPackage(b, appBuild: 51),
      checkPackage: (_) async {},
      bindingCount: (_) async => 0,
      developerMode: () => true,
      mutationLock: Lock(),
    );
    await manager.load();
    manager.onDispose = feed.close;
  }

  Future<void> publish(
    String version, {
    List<String> cookies = const ['ONE'],
    bool withdrawn = false,
  }) async {
    bytes = bundle(version, cookies: cookies);
    now = now.add(const Duration(days: 1));
    envelope = await seal(
      payload(
        now.day,
        plugins: [
          {...pluginEntry(bytes, version), if (withdrawn) 'withdrawn': true},
        ],
      ),
    );
    await distribution.refresh();
  }

  group('分发编排', () {
    setUp(() async {
      now = DateTime.utc(2026, 12, 1);
      online = true;
      bothOffline = false;
      requests = downloads = 0;
      snapshot = null;
      responseEtag = sentEtag = null;
      downloadWait = started = null;
      dir = await Directory.systemTemp.createTemp('edu-dist-');
      bytes = bundle('1.0.0');
      envelope = await seal(payload(1, plugins: [pluginEntry(bytes, '1.0.0')]));
      await open();
    });
    tearDown(() async {
      manager.dispose();
      await dir.delete(recursive: true);
    });
    test('重启后带回 ETag，304 复用已签目录，同版本不同内容也不覆盖', () async {
      responseEtag = '"one"';
      await distribution.refresh();
      expect(sentEtag, isNull);
      manager.dispose();
      await open();
      now = now.add(const Duration(days: 1));
      envelope = Uint8List(0);
      await distribution.refresh();
      expect(sentEtag, '"one"');
      expect(distribution.refreshError, isNull);
      expect(distribution.catalog!.current, contains(pluginId));
      expect(distribution.lastRefresh, now);
      now = now.add(const Duration(days: 1));
      responseEtag = '"two"';
      envelope = await seal(payload(1));
      await distribution.refresh();
      expect(distribution.catalog!.current, contains(pluginId));
      expect(distribution.refreshError, isNull);
    });
    test('中转和 Pages 均失败时保留已验签目录', () async {
      await distribution.refresh();
      final old = distribution.catalog;
      bothOffline = true;
      now = now.add(const Duration(days: 1));
      await distribution.refresh();
      expect(distribution.catalog, same(old));
      expect(distribution.refreshError, isNotNull);
    });
    test('前台日界、页面一小时、同版降级、离线与快照择新', () async {
      await distribution.refresh();
      await distribution.refresh();
      expect(requests, 1);
      now = now.add(const Duration(hours: 1));
      await distribution.refresh(fromPage: true);
      expect(requests, 1);
      now = now.add(const Duration(seconds: 1));
      await distribution.refresh(fromPage: true);
      expect(requests, 2);
      online = false;
      now = now.add(const Duration(days: 1));
      await distribution.refresh();
      expect(requests, 2);
      expect((await distribution.install(pluginId)).ok, true);
      online = true;
      envelope = await seal(payload(3));
      await distribution.refresh();
      expect(distribution.catalog!.version, 3);
      now = now.add(const Duration(days: 1));
      envelope = await seal(payload(2));
      await distribution.refresh();
      expect(distribution.refreshError, contains('低于'));
      expect(distribution.catalog!.version, 3);
      manager.dispose();
      snapshot = await seal(payload(2));
      await open();
      expect(distribution.catalog!.version, 3);
      manager.dispose();
      snapshot = await seal(payload(4));
      await open();
      expect(distribution.catalog!.version, 4);
    });
    test('首次同意、自动更新、待同意重启与二次下载、主版本更新、回滚、下架与移除', () async {
      await distribution.refresh();
      expect((await distribution.install(pluginId)).ok, true);
      final notice = distribution.notice(pluginId)!;
      expect(notice.scope.addresses, {(r'$school', '/')});
      expect(notice.added.cookies, {'ONE'});
      expect(manager.consented(manager.byId(pluginId)!), false);
      expect((await distribution.agree(pluginId, notice.digest)).ok, true);
      await publish('1.1.0');
      expect(
        manager.byId(pluginId)!.package.manifest.version.toString(),
        '1.1.0',
      );
      await publish('1.2.0', cookies: ['ONE', 'TWO']);
      expect(distribution.pending(pluginId), EduUpdatePending.consent);
      expect(distribution.canRollback(pluginId), true);
      manager.dispose();
      await open();
      expect(distribution.notice(pluginId)!.added.cookies, {'TWO'});
      final before = downloads;
      expect(
        (await distribution.agree(
          pluginId,
          distribution.notice(pluginId)!.digest,
        )).ok,
        true,
      );
      expect(downloads, before + 1);
      expect(
        manager.byId(pluginId)!.package.manifest.version.toString(),
        '1.2.0',
      );
      await publish('2.0.0');
      expect(distribution.pending(pluginId), EduUpdatePending.update);
      expect((await distribution.install(pluginId)).ok, true);
      await publish('2.0.0', withdrawn: true);
      expect(manager.usable, isEmpty);
      expect(distribution.canRollback(pluginId), true);
      expect((await distribution.rollback(pluginId)).ok, true);
      expect(
        manager.byId(pluginId)!.package.manifest.version.toString(),
        '1.2.0',
      );
      expect(distribution.canRollback(pluginId), false);
      now = now.add(const Duration(days: 1));
      envelope = await seal(payload(now.day));
      await distribution.refresh();
      expect(manager.usable, hasLength(1));
      expect((await manager.remove(pluginId)).ok, true);
      expect(await storage.consent(pluginId), null);
    });
    test('取消和目录替换都能阻止晚到的包落盘', () async {
      await distribution.refresh();
      for (final cancel in [true, false]) {
        downloadWait = Completer<void>();
        started = Completer<void>();
        final install = distribution.install(pluginId);
        await started!.future;
        if (cancel) {
          distribution.cancel(pluginId);
        } else {
          now = now.add(const Duration(days: 1));
          envelope = await seal(payload(2));
          await distribution.refresh();
        }
        downloadWait!.complete();
        expect((await install).ok, false);
        expect(manager.installed, isEmpty);
        expect(distribution.received(pluginId), null);
      }
    });
    for (final restart in [false, true]) {
      test('取消后底层响应迟到不会恢复进度或覆盖新下载 restart=$restart', () async {
        await distribution.refresh();
        final oldResponse = Completer<void>();
        downloadWait = oldResponse;
        started = Completer<void>();
        final first = distribution.install(pluginId);
        await started!.future;
        distribution.cancel(pluginId);
        expect((await first).error, endsWith('下载已取消'));
        expect(distribution.received(pluginId), isNull);

        Future<EduPluginAction>? second;
        final newResponse = Completer<void>();
        if (restart) {
          downloadWait = newResponse;
          started = Completer<void>();
          second = distribution.install(pluginId);
          await started!.future;
          expect(distribution.received(pluginId), 0);
        }
        var notifications = 0;
        void changed() => notifications++;
        manager.addListener(changed);
        oldResponse.complete();
        // 真实 CampusHttp 的取消已结束，而 MockClient 的旧响应现在才进入 collect。
        await pumpEventQueue();
        expect(distribution.received(pluginId), restart ? 0 : null);
        expect(notifications, 0, reason: '迟到块也不能触发页面重建');
        expect(manager.installed, isEmpty);
        manager.removeListener(changed);
        if (second != null) {
          newResponse.complete();
          expect((await second).ok, isTrue);
          expect(distribution.received(pluginId), isNull);
          expect(manager.installed, hasLength(1));
        }
      });
    }
    test('超时结束的下载不再报进度，也不覆盖随后重试', () async {
      manager.dispose();
      final progress = <void Function(int)>[];
      final replies = <Completer<Uint8List>>[];
      await open(
        wrapSource: (feed) => _ControlledDownload(feed, (callback) {
          progress.add(callback);
          final reply = Completer<Uint8List>();
          replies.add(reply);
          return reply.future;
        }),
      );
      await distribution.refresh();
      final first = distribution.install(pluginId);
      replies.first.completeError(TimeoutException('synthetic timeout'));
      expect((await first).ok, isFalse);
      progress.first(99);
      expect(distribution.received(pluginId), isNull);
      final retry = distribution.install(pluginId);
      progress.last(12);
      progress.first(99);
      expect(distribution.received(pluginId), 12);
      replies.last.complete(bytes);
      expect((await retry).ok, isTrue);
      progress.last(bytes.length);
      expect(distribution.received(pluginId), isNull);
    });
    test('目录大小、哈希、包清单、安装来源互斥、兼容和在架状态', () async {
      final entry = pluginEntry(bytes, '1.0.0');
      for (final (overrides, message) in [
        ({'size': bytes.length - 1}, '大小'),
        ({'sha256': '0' * 64}, '哈希'),
        ({'version': '1.0.1'}, '清单'),
        ({'apiVersion': 2}, '不兼容'),
        ({'minAppBuild': 52}, '不兼容'),
        ({'withdrawn': true}, '没有可安装'),
      ]) {
        now = now.add(const Duration(days: 1));
        envelope = await seal(
          payload(
            now.day,
            plugins: [
              {...entry, ...overrides},
            ],
          ),
        );
        await distribution.refresh();
        expect((await distribution.install(pluginId)).error, contains(message));
      }
      await publish('1.0.0');
      expect((await manager.install(bytes, 'local.sxdedu')).ok, true);
      expect((await distribution.install(pluginId)).error, contains('本机插件'));
      expect((await manager.remove(pluginId)).ok, true);
      expect((await distribution.install(pluginId)).ok, true);
      expect(
        (await manager.install(bytes, 'local.sxdedu')).error,
        contains('签名插件'),
      );
      final file = dir.listSync().whereType<File>().singleWhere(
        (f) => f.path.contains('/signed-'),
      );
      final record = jsonDecode(await file.readAsString()) as Map;
      record['current']['hash'] = '0' * 64;
      await file.writeAsString(jsonEncode(record));
      manager.dispose();
      await open();
      expect(manager.installed, isEmpty);
    });
    test('已绑定的目录学校离线保留，配置跟随新版，只有前台清理无绑定项', () async {
      final config = school(1);
      envelope = await seal(payload(1, schools: [config]));
      await distribution.refresh();
      final registry = EduSchools(
        memory: MemorySchools(),
        builtins: [],
        bindingCount: (_) async => 1,
        plugins: manager,
        mutationLock: manager.mutationLock,
      );
      manager.addListener(registry.pluginsChanged);
      await registry.load();
      final chosen = registry.schools.single.profile;
      await registry.withSchoolBinding(chosen, () async => true);
      now = now.add(const Duration(days: 1));
      envelope = await seal(
        payload(
          2,
          schools: [
            {
              ...config,
              'options': {'dataQuota': '3'},
            },
          ],
        ),
      );
      await distribution.refresh();
      expect(
        (await storage.retainedSchools({
          chosen.id,
        }, prune: false)).single.profile.options['dataQuota'],
        3,
      );
      now = now.add(const Duration(days: 1));
      envelope = await seal(payload(3));
      await distribution.refresh();
      expect(registry.schools.single.profile.options['dataQuota'], 3);
      expect(await storage.retainedSchools({}, prune: false), isEmpty);
      expect(
        await storage.retainedSchools({chosen.id}, prune: false),
        hasLength(1),
      );
      await storage.retainedSchools({}, prune: true);
      expect(await storage.retainedSchools({chosen.id}, prune: false), isEmpty);
    });
    test('20 个签名插件上限，下载前拒绝第 21 个', () async {
      final entries = <Map<String, Object?>>[], packages = <Uint8List>[];
      for (var i = 0; i <= eduSignedInstallLimit; i++) {
        final id = 'io.synthetic.plugin$i', data = bundle('1.0.0', id: id);
        packages.add(data);
        entries.add({
          ...pluginEntry(data, '1.0.0'),
          'id': id,
          'file': 'sample-$i.sxdedu',
        });
      }
      envelope = await seal(payload(1, plugins: entries));
      await distribution.refresh();
      for (var i = 0; i < eduSignedInstallLimit; i++) {
        bytes = packages[i];
        expect(
          (await distribution.install(entries[i]['id'] as String)).ok,
          true,
        );
      }
      expect(
        (await distribution.install(entries.last['id'] as String)).error,
        contains('20个上限'),
      );
      expect(downloads, 20);
    });
    test('扩大地址路径需重问，收窄地址与 cookie 不重问', () {
      final allowed = EduPluginScope(
        {(r'$school', '/api/v1'), ('https://synthetic.example', '/auth')},
        {'ONE', 'TWO'},
      );
      expect(
        EduPluginScope(
          {(r'$school', '/api/v1/profile')},
          {'ONE'},
        ).difference(allowed).isEmpty,
        true,
      );
      final delta = EduPluginScope(
        {(r'$school', '/api'), ('https://extra.example', '/auth')},
        {'THREE'},
      ).difference(allowed);
      expect(delta.addresses, hasLength(2));
      expect(delta.cookies, {'THREE'});
    });
    test('3000 所学校首字母、简称和名称搜索并记录全匹配与未命中耗时', () async {
      envelope = await seal(payload(1, schools: List.generate(3000, school)));
      await distribution.refresh();
      final registry = EduSchools(
        memory: MemorySchools(),
        builtins: [],
        bindingCount: (_) async => 0,
        plugins: manager,
      );
      await registry.load();
      expect(
        registry.search('简称2999').single.profile.id,
        'catalog:school-2999',
      );
      expect(registry.search('HCXX'), hasLength(3000));
      final times = <int>[];
      for (var i = 0; i < 300; i++) {
        final timer = Stopwatch()..start();
        registry.search(['hcxx', '不存在', '合成学校2999'][i % 3]);
        times.add(timer.elapsedMicroseconds);
      }
      times.sort();
      // ignore: avoid_print
      print(
        'schools=3000 searches=300 p50_us=${times[150]} p95_us=${times[285]} max_us=${times.last}',
      );
    });
  });

  test('发布工具同输入同输出，快照与目录一致，检查上一版不可变字段', () async {
    final temp = await Directory.systemTemp.createTemp('edu-publish-');
    addTearDown(() => temp.delete(recursive: true));
    final packs = await Directory('${temp.path}/in').create(),
        out = Directory('${temp.path}/out'),
        snap = File('${temp.path}/snapshot.json');
    final bytes = bundle('1.0.0');
    await File('${packs.path}/test.sxdedu').writeAsBytes(bytes);
    final config = {
      'version': 1,
      'publishedAt': '2026-12-02T08:00:00Z',
      'schools': [
        {...school(1)}..remove('initials'),
      ],
    };
    Future<void> build() => buildEduCatalog(
      config: config,
      packages: packs,
      output: out,
      signers: [key],
      keys: signing.keys,
      snapshot: snap,
    );
    await build();
    final first = await snap.readAsBytes();
    await build();
    expect(await File('${out.path}/catalog.json').readAsBytes(), first);
    expect(await snap.readAsBytes(), first);
    final copy = decode(
      jsonDecode(
        utf8.decode(
          await openSignedEnvelope(
            jsonDecode(utf8.decode(first)),
            SignedContent.eduPlugin,
            keys: signing.keys,
          ),
        ),
      ) as Map<String, dynamic>,
    );
    expect(copy.schools.single.initials, 'hcxx');
    final entry = pluginEntry(bytes, '1.0.0'),
        ss = {...school(1), 'id': '$pluginId:a', 'adapterId': pluginId};
    final old = decode(payload(1, plugins: [entry], schools: [ss]));
    for (final next in [
      old,
      decode(
        payload(
          2,
          plugins: [
            {...entry, 'sha256': 'a' * 64},
          ],
          schools: [ss],
        ),
      ),
      decode(
        payload(
          2,
          plugins: [entry],
          schools: [
            {...ss, 'origin': 'https://other.example'},
          ],
        ),
      ),
      decode(
        payload(
          2,
          plugins: [entry],
          schools: [
            {...ss, 'id': '$pluginId:b'},
          ],
        ),
      ),
      decode(
        payload(
          2,
          plugins: [
            {...entry, 'version': '1.1.0'},
          ],
        ),
      ),
    ]) {
      expect(() => checkEduPublication(next, old), throwsFormatException);
    }
  });

  test('授权范围比较按路径段边界判断子集，/auth 改成 /authorize-export 算新增', () {
    const consented = EduPluginScope({
      (r'$school', '/auth'),
      ('https://cas.example.edu', '/api/'),
    }, {'SID'});
    final narrow = const EduPluginScope({
      (r'$school', '/auth'),
      (r'$school', '/auth/callback'),
      ('https://cas.example.edu', '/api/v2'),
    }, {'SID'}).difference(consented);
    expect(narrow.isEmpty, isTrue);

    final expanded = const EduPluginScope({
      (r'$school', '/authorize-export'),
      ('https://cas.example.edu', '/api'),
    }, {'SID'}).difference(consented);
    expect(expanded.addresses, {
      (r'$school', '/authorize-export'),
      ('https://cas.example.edu', '/api'),
    });
  });

  test('下架标记结转进后续目录，但 retain 与公网核对不再要求下架版本的包存在', () async {
    final root = await Directory.systemTemp.createTemp('edu_withdrawn_stage_');
    addTearDown(() => root.delete(recursive: true));
    final dry = await eduCheckSigner();
    final v1Bytes = bundle('1.0.0');
    final v2Bytes = bundle('1.1.0');
    final pkgs1 = Directory('${root.path}/pkgs1')..createSync();
    await File('${pkgs1.path}/v1.sxdedu').writeAsBytes(v1Bytes);
    final out1 = Directory('${root.path}/out1');
    await buildEduCatalog(
      config: {
        'version': 1,
        'publishedAt': '2026-12-03T00:00:00Z',
        'schools': <Object?>[],
      },
      packages: pkgs1,
      output: out1,
      signers: [dry.signer],
      keys: dry.keys,
    );

    // 第 2 版下架 1.0.0，且远端已人工删掉 1.0.0 的包文件。
    final emptyPkgs = Directory('${root.path}/pkgs2')..createSync();
    final out2 = Directory('${root.path}/out2');
    await buildEduCatalog(
      config: {
        'version': 2,
        'publishedAt': '2026-12-03T01:00:00Z',
        'schools': <Object?>[],
        'withdrawn': [
          {'id': pluginId, 'version': '1.0.0'},
        ],
      },
      packages: emptyPkgs,
      output: out2,
      signers: [dry.signer],
      keys: dry.keys,
      previous: await File('${out1.path}/catalog.json').readAsBytes(),
    );

    final served = Directory('${root.path}/served/plugins')..createSync(recursive: true);
    await File('${out2.path}/catalog.json').copy('${root.path}/served/catalog.json');
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    addTearDown(server.close);
    server.listen((req) async {
      final rel = req.uri.path.startsWith('/') ? req.uri.path.substring(1) : req.uri.path;
      final file = File('${root.path}/served/$rel');
      if (!await file.exists()) {
        req.response.statusCode = 404;
      } else {
        req.response.statusCode = 200;
        req.response.add(await file.readAsBytes());
      }
      await req.response.close();
    });
    final baseUrl = 'http://127.0.0.1:${server.port}';

    final retain2 = await Process.run('dart', [
      'run',
      'tool/edu_stage.dart',
      'retain',
      out2.path,
      '${out1.path}/catalog.json',
      '$baseUrl/plugins/',
      '--test-key',
    ], environment: {...Platform.environment, 'PUB_HOSTED_URL': 'https://pub.dev'});
    expect(retain2.exitCode, 0, reason: '${retain2.stdout}\n${retain2.stderr}');
    expect(Directory('${out2.path}/plugins').listSync(), isEmpty);
    await verifyEduSite(
      out2,
      Uri.parse('$baseUrl/catalog.json'),
      Uri.parse('$baseUrl/plugins/'),
      keys: dry.keys,
    );

    // 第 3 版上架 1.1.0：1.0.0 下架标记仍在目录里，但只保留与核对 1.1.0 的包。
    final pkgs3 = Directory('${root.path}/pkgs3')..createSync();
    await File('${pkgs3.path}/v2.sxdedu').writeAsBytes(v2Bytes);
    final out3 = Directory('${root.path}/out3');
    await buildEduCatalog(
      config: {
        'version': 3,
        'publishedAt': '2026-12-03T02:00:00Z',
        'schools': <Object?>[],
      },
      packages: pkgs3,
      output: out3,
      signers: [dry.signer],
      keys: dry.keys,
      previous: await File('${out2.path}/catalog.json').readAsBytes(),
    );
    for (final file in Directory('${out3.path}/plugins').listSync().whereType<File>()) {
      await file.copy('${served.path}/${file.uri.pathSegments.last}');
    }
    await File('${out3.path}/catalog.json').copy('${root.path}/served/catalog.json');
    final retain3 = await Process.run('dart', [
      'run',
      'tool/edu_stage.dart',
      'retain',
      out3.path,
      '${out2.path}/catalog.json',
      '$baseUrl/plugins/',
      '--test-key',
    ], environment: {...Platform.environment, 'PUB_HOSTED_URL': 'https://pub.dev'});
    expect(retain3.exitCode, 0, reason: '${retain3.stdout}\n${retain3.stderr}');
    expect(Directory('${out3.path}/plugins').listSync(), hasLength(1));
    await verifyEduSite(
      out3,
      Uri.parse('$baseUrl/catalog.json'),
      Uri.parse('$baseUrl/plugins/'),
      keys: dry.keys,
    );
  });
}

class _ControlledDownload implements EduDistributionSource {
  _ControlledDownload(this.delegate, this.start);
  final EduDistributionSource delegate;
  final Future<Uint8List> Function(void Function(int)) start;
  @override
  Future<EduCatalogCopy> verify(Uint8List envelope) =>
      delegate.verify(envelope);
  @override
  Future<({EduCatalogCopy? copy, String? etag})> refresh(String? etag) =>
      delegate.refresh(etag);
  @override
  Future<Uint8List> download(
    EduCatalogPlugin plugin, {
    required Future<void> cancel,
    required void Function(int) progress,
  }) => start(progress);
}
