import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:archive/archive.dart' show ZipDecoder;
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import 'package:superxd/app_anime_binding.dart';
import 'package:superxd/domain/anime_kazumi_rule.dart' show AnimeKazumiRule, exportRuleForShare;
import 'package:superxd/domain/anime_models.dart';
import 'package:superxd/domain/anime_sync_models.dart';
import 'package:superxd/domain/network_policy.dart';
import 'package:superxd/domain/share_card.dart';
import 'package:superxd/gateway/anime/anime_gateway_http.dart';
import 'package:superxd/gateway/anime/anime_gateway_workspace.dart';
import 'package:superxd/gateway/anime/anime_webdav_sync.dart' as dav;
import 'package:superxd/local/anime_sync_vault.dart';
import 'package:superxd/toolbox/cinema/anime/anime_sync_webdav_port.dart';

const _endpoint = 'https://dav.example.test/app/';
const _remotePath = '/app/SuperXD/anime/snapshot.sxdw';
final _date = DateTime.utc(2026, 12, 23);

class _Policy implements NetworkPolicy {
  bool online = true;
  @override
  bool allows(NetworkService service) => online || service != NetworkService.animeSync;
}

class _Server {
  final requests = <http.Request>[];
  Uint8List? bytes;
  int version = 0;
  String get etag => '"v$version"';
  void change(Uint8List snapshot) {
    bytes = snapshot;
    version++;
  }

  Future<http.Response> send(http.Request request) async {
    requests.add(request);
    if (request.method == 'PROPFIND') return http.Response('', 207);
    if (request.method == 'MKCOL') return http.Response('', 201);
    if (request.url.path.endsWith('/manifest.json')) return http.Response('', request.method == 'PUT' ? 204 : 404);
    if (request.url.path != _remotePath) return http.Response('', 404);
    if (request.method == 'PUT') {
      if (bytes == null ? request.headers['if-none-match'] != '*' : request.headers['if-match'] != etag) {
        return http.Response('', 412);
      }
      change(request.bodyBytes);
      return http.Response('', 201, headers: {'ETag': etag});
    }
    if (bytes == null) return http.Response('', 404);
    return http.Response.bytes(request.method == 'GET' ? bytes! : const [], 200, headers: {'ETag': etag});
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory root;
  late _Policy policy;
  late _Server server;
  late MemoryAnimeSyncCredentialVault credentials;
  late MemoryAnimeSyncKeyVault keys;
  late AnimeGatewayWorkspace workspace;
  late AnimeWebDavBinding port;

  setUpAll(() {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
  });

  http.Client createClient() => MockClient(server.send);

  Future<void> open() async {
    workspace = await openAnimeGatewayWorkspace(
      root,
      network: policy,
      syncCredentialVault: credentials,
      syncKeyVault: keys,
      createClient: createClient,
    );
    addTearDown(workspace.close);
    port = bindAnimeGatewayUi(workspace).webDav! as AnimeWebDavBinding;
  }

  setUp(() async {
    root = await Directory.systemTemp.createTemp('anime-sync-');
    addTearDown(() => root.delete(recursive: true));
    policy = _Policy();
    server = _Server();
    keys = MemoryAnimeSyncKeyVault();
    credentials = MemoryAnimeSyncCredentialVault();
    addTearDown(credentials.dispose);
    addTearDown(keys.dispose);
    await open();
  });

  Future<void> configure({String endpoint = _endpoint, String? password = 'demo'}) => port.saveWebDavConfig(
    endpointUrl: endpoint,
    username: 'viewer',
    password: password,
    allowWeakEtag: false,
    lanConsentOrigin: null,
  );

  Future<void> seed() async {
    final show = AnimeSubject(subjectId: 'bgm:42', title: '合成新番', updatedAt: _date, bangumiId: 42);
    await workspace.saveFollow(
      AnimeFollowRecord(subjectId: show.subjectId, updatedAt: _date, subject: show, status: AnimeFollowStatus.watching),
    );
    await workspace.saveProgress(
      AnimeWatchProgress(
        subjectId: show.subjectId,
        episodeId: 'ep:main:1',
        positionMs: 9000,
        durationMs: 20000,
        updatedAt: _date,
        sourceId: 'device-only',
        roadKey: 'road:1',
      ),
    );
    await workspace.saveSegment(
      AnimeOpEdSegment(
        subjectId: show.subjectId,
        seasonId: 's1',
        cutKey: 'cut:0',
        updatedAt: _date,
        opStartMs: 100,
        opEndMs: 1234,
      ),
    );
    await workspace.saveDanmakuMap(
      AnimeDanmakuMap(subjectId: show.subjectId, episodeId: 'ep:main:1', danmakuId: '26', updatedAt: _date),
    );
    await workspace.saveShieldRule(AnimeShieldRule(ruleId: 'one', pattern: '合成', updatedAt: _date));
    await workspace.saveSettings(const AnimeSettings(followLayout: AnimeFollowLayout.list, danmakuOpacity: .4));
  }

  test('连接测试只读服务器目录，账号和目录一致才沿用密码；同步门禁在发出前生效', () async {
    await configure();
    await configure(password: null);
    await expectLater(configure(endpoint: '${_endpoint}new', password: null), throwsFormatException);
    expect((await credentials.read())!.password, 'demo');
    await port.testWebDavConnection();
    final request = server.requests.single;
    expect(request.method, 'PROPFIND');
    expect(request.headers['depth'], '0');
    expect(request.url.toString(), _endpoint);
    expect(await keys.read(), isNull);
    policy.online = false;
    await expectLater(port.testWebDavConnection(), throwsA(isA<AnimeGatewayException>()));
    expect((await port.syncWebDav() as AnimeWebDavReport).status, AnimeWebDavStatus.denied);
    expect(server.requests, hasLength(1));
  });

  test('密钥轮换必须匹配已确认指纹，移除配置保留密钥', () async {
    await configure();
    final old = await keys.generate();
    final code = await port.generateWebDavCode();
    final changed = await keys.rotate();
    await expectLater(port.importWebDavCode(code, expectedFingerprint: old.fingerprint), throwsStateError);
    expect((await keys.read())!.fingerprint, changed.fingerprint);
    await port.importWebDavCode(code, expectedFingerprint: changed.fingerprint);
    await port.forgetWebDavConfig();
    expect((await port.readWebDavProfile()).keyFingerprint, AnimeSyncKey.parse(code).fingerprint);
    expect(await credentials.read(), isNull);
  });

  test('另一入口更换账号后，旧页面不能移除、覆盖或用新凭据发起请求', () async {
    await configure();
    await keys.generate();
    await port.readWebDavProfile();
    await credentials.write(const AnimeWebDavConfig(endpointUrl: _endpoint, username: 'other', password: 'demo'));
    await expectLater(port.forgetWebDavConfig(), throwsStateError);
    await expectLater(configure(), throwsStateError);
    await expectLater(port.testWebDavConnection(), throwsStateError);
    await expectLater(port.syncWebDav(), throwsStateError);
    expect(server.requests, isEmpty);
    expect((await credentials.read())?.username, 'other');
  });

  test('多入口只回收持有者的 WebDAV 会话，退出后不能再用旧会话发请求', () async {
    await configure();
    await keys.generate();
    final first = workspace;
    final session = await first.openWebDavSync();
    await open();
    await first.close();
    await expectLater(
      session.sync(AnimeSyncSnapshot()),
      throwsA(isA<AnimeGatewayException>().having((e) => e.code, '状态', AnimeGatewayError.cancelled)),
    );
    expect(server.requests, isEmpty);
    await port.testWebDavConnection();
    expect(server.requests.single.method, 'PROPFIND');
  });

  test('真传输绑定上传 SXDW1，重开后检查点仍有效，远端恢复落库并刷新偏好缓存', () async {
    await configure();
    final key = await keys.generate();
    await seed();
    expect((await port.syncWebDav() as AnimeWebDavReport).status, AnimeWebDavStatus.uploaded);
    expect(ascii.decode(server.bytes!.take(5).toList()), 'SXDW1');
    final uploaded = await dav.AnimeWebDavCodec.decode(server.bytes!, key: key, remotePath: _remotePath);
    expect(uploaded.collections.single.subjectId, 42);
    expect(uploaded.progress.single.positionMs, 9000);
    expect(jsonEncode(uploaded), isNot(contains('device-only')));
    await workspace.close();
    await open();
    expect((await port.syncWebDav() as AnimeWebDavReport).status, AnimeWebDavStatus.upToDate);
    final remote = AnimeSyncSnapshot(
      localFollows: [
        AnimeSyncLocalFollow(subjectId: 'local:other', title: '合成番剧', updatedAt: _date, status: AnimeSyncStatus.wish),
      ],
      preferences: [AnimeSyncPreference(name: 'danmakuOpacity', value: .7, updatedAt: _date)],
    );
    server.change(await dav.AnimeWebDavCodec.encode(remote, key: key, remotePath: _remotePath));
    final conflict = await port.syncWebDav() as AnimeWebDavConflict;
    expect(conflict.reason, AnimeWebDavReason.remoteChanged);
    final restored = await conflict.resolve(AnimeWebDavChoice.useRemote) as AnimeWebDavReport;
    expect(restored.status, AnimeWebDavStatus.downloaded);
    expect((await workspace.listFollows()).single.subject?.title, '合成番剧');
    expect(workspace.currentSettings.danmakuOpacity, .7);
    expect(workspace.currentSettings.followLayout, const AnimeSettings().followLayout);
    expect((await port.syncWebDav() as AnimeWebDavReport).status, AnimeWebDavStatus.upToDate);
    expect(await workspace.listHistory(), isEmpty);
    expect(server.version, 2);
  });

  test('合并保留两端字段，确认前本机变化使先前授权失效', () async {
    await configure();
    await seed();
    final key = await keys.generate();
    final remote = AnimeSyncSnapshot(
      localFollows: [
        AnimeSyncLocalFollow(subjectId: 'local:remote', title: '合成番剧', status: AnimeSyncStatus.wish, updatedAt: _date),
      ],
    );
    server.change(await dav.AnimeWebDavCodec.encode(remote, key: key, remotePath: _remotePath));
    final conflict = await port.syncWebDav() as AnimeWebDavConflict;
    await workspace.deleteShieldRule('one');
    final stale = await conflict.resolve(AnimeWebDavChoice.useLocal) as AnimeWebDavConflict;
    expect(stale.reason, AnimeWebDavReason.staleConfirmation);
    expect(server.version, 1);
    final merged = await stale.resolve(AnimeWebDavChoice.merge) as AnimeWebDavReport;
    expect(merged.status, AnimeWebDavStatus.merged);
    expect((await workspace.listFollows()).length, 2);
    expect((await workspace.loadSubject('bgm:42'))?.title, '合成新番');
    expect((await workspace.listHistory()).single.sourceId, 'device-only');
    expect(await workspace.listShieldRules(), isEmpty);
    expect(server.version, 2);
    expect((await port.syncWebDav() as AnimeWebDavReport).status, AnimeWebDavStatus.upToDate);
  });

  test('无编号番单导入前核对同键旧番名，失败时整单不写入', () async {
    const item = AnimeWatchListItem(title: '合成星河');
    final list = AnimeWatchListShare(items: const [item]);
    expect(await workspace.importWatchList(list), 1);
    final id = (await workspace.listFollows()).single.subjectId;
    await workspace.deleteFollow(id);
    await workspace.upsertSubject(
      AnimeSubject(subjectId: id, title: item.title, titleCn: 'C:/作品', updatedAt: _date),
    );
    final mixed = AnimeWatchListShare(items: const [AnimeWatchListItem(title: '合成星海', bangumiId: 42), item]);
    await expectLater(workspace.importWatchList(mixed), throwsA(isA<AnimeSyncTitleException>()));
    expect(await workspace.listFollows(), isEmpty);
    expect(await workspace.loadSubject('bgm:42'), isNull);
    expect((await workspace.readSyncState()).snapshot.localFollows, isEmpty);
  });

  test('旧番单坏标题在备份、恢复与同步时可定位，移除后恢复正常', () async {
    await configure();
    final key = await keys.generate();
    final list = AnimeWatchListShare(items: const [AnimeWatchListItem(title: '合成星河')]);
    expect(await workspace.importWatchList(list), 1);
    final backup = await port.exportBackup(key.fingerprint);
    final follow = (await workspace.listFollows()).single;
    final id = follow.subjectId;
    await workspace.upsertSubject(
      AnimeSubject(subjectId: id, title: 'C:/作品', updatedAt: follow.updatedAt.add(const Duration(seconds: 1))),
    );
    final searchKey = id.split(':').last.substring(0, 8);
    final blocked = throwsA(
      isA<AnimeSyncTitleException>()
          .having((e) => e.searchKey, '追番检索词', searchKey)
          .having((e) => e.toString(), '不回显原文', isNot(contains('C:/作品'))),
    );
    await expectLater(port.exportBackup(key.fingerprint), blocked);
    await expectLater(port.previewBackup(backup, key.fingerprint), blocked);
    await expectLater(port.syncWebDav(), blocked);
    expect(server.requests, isEmpty);
    expect((await workspace.listFollows(AnimeFollowQuery(keyword: searchKey))).single.subjectId, id);
    await workspace.deleteFollow(id);
    final restore = await port.previewBackup(backup, key.fingerprint);
    await restore();
    expect((await workspace.readSyncState()).snapshot.localFollows.single.title, '合成星河');
    expect((await port.syncWebDav() as AnimeWebDavReport).status, AnimeWebDavStatus.uploaded);
  });

  test('无网盘配置时本地加密备份可往返，损坏与过期覆盖确认均拒绝写入', () async {
    policy.online = false;
    await seed();
    final key = await keys.generate();
    final bytes = await port.exportBackup(key.fingerprint);
    final entry = ZipDecoder().decodeBytes(bytes, verify: true).single;
    expect(entry.name, 'SuperXD/anime/snapshot.sxdw');
    expect(ascii.decode(entry.content.take(5).toList()), 'SXDW1');
    await expectLater(port.previewBackup(Uint8List(10), key.fingerprint), throwsA(isA<dav.AnimeWebDavException>()));
    final pending = await port.previewBackup(bytes, key.fingerprint);
    await workspace.clearHistory();
    await expectLater(pending(), throwsStateError);
    expect(await workspace.listHistory(), isEmpty);
    await workspace.saveSettings(const AnimeSettings(incognito: true));
    final restore = await port.previewBackup(bytes, key.fingerprint);
    await restore();
    expect((await workspace.listHistory()).single.positionMs, 9000);
    expect((await workspace.listShieldRules()).single.pattern, '合成');
    expect((await workspace.loadSegment('bgm:42', 's1', 'cut:0'))!.opEndMs, 1234);
    expect((await workspace.loadDanmakuMap('bgm:42', 'ep:main:1'))!.danmakuId, '26');
    expect(workspace.currentSettings.incognito, isTrue);
    expect(workspace.currentSettings.danmakuOpacity, .4);
    expect(server.requests, isEmpty);
    expect((await workspace.readSyncState()).checkpoint, isNull);
  });

  test('空库恢复真实分集编号，备份和本机编号冲突时整批回滚', () async {
    final key = await keys.generate();
    Future<Uint8List> backup(int episodeId) => dav.AnimeLocalBackup.encode(
      AnimeSyncSnapshot(
        progress: [
          AnimeSyncProgress(
            subjectId: 'bgm:42',
            episodeId: 'ep:main:2',
            bangumiEpisodeId: episodeId,
            positionMs: episodeId,
            durationMs: 1000,
            updatedAt: _date,
          ),
        ],
      ),
      key,
    );
    final restore = await port.previewBackup(await backup(12), key.fingerprint);
    await restore();
    expect((await workspace.listHistory()).single.subject?.bangumiId, 42);
    expect((await workspace.listEpisodes('bgm:42')).single.bangumiEpisodeId, 12);
    final exported = await dav.AnimeLocalBackup.decode(await port.exportBackup(key.fingerprint), key);
    expect(exported.progress.single.bangumiEpisodeId, 12);
    final conflict = await port.previewBackup(await backup(13), key.fingerprint);
    await expectLater(conflict(), throwsFormatException);
    expect((await workspace.listHistory()).single.positionMs, 12);
  });

  test('旧版末帧超时长只在快照钳位，未知时长保留进度', () async {
    for (final duration in [0, 1000]) {
      await workspace.saveProgress(
        AnimeWatchProgress(
          subjectId: 'bgm:42',
          episodeId: 'ep:main:$duration',
          durationMs: duration,
          positionMs: 1001,
          updatedAt: _date,
        ),
      );
    }
    final snapshot = (await workspace.readSyncState()).snapshot;
    expect(snapshot.progress.map((p) => p.positionMs), [1001, 1000]);
    expect((await workspace.listHistory()).every((p) => p.positionMs == 1001), isTrue);
  });

  test('真实已启用的扩展只导出待确认摘要，恢复不会重新安装、联网或授权', () async {
    const rule = AnimeKazumiRule(
      name: '合成星河',
      baseUrl: 'https://source.example.test',
      searchUrl: '/find?q=@keyword',
      searchList: '//a',
      chapterRoads: '//section',
      chapterResult: '//a',
    );
    final id = (await workspace.extensions.importKazumi(exportRuleForShare(rule).link)).single;
    await workspace.extensions.setEnabled(id, true);
    final key = await keys.generate();
    final bytes = await port.exportBackup(key.fingerprint);
    final snapshot = await dav.AnimeLocalBackup.decode(bytes, key);
    expect(snapshot.pendingRules.single.ruleId, id);
    expect(jsonEncode(snapshot), isNot(contains('source.example.test')));
    await workspace.extensions.uninstall(id);
    final restore = await port.previewBackup(bytes, key.fingerprint);
    await restore();
    expect((await workspace.readSyncState()).snapshot.pendingRules.single.ruleId, id);
    expect(await workspace.extensions.installed(), isEmpty);
    expect(server.requests, isEmpty);
  });
}
