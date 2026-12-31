import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import 'package:superxd/domain/campus_log.dart';
import 'package:superxd/domain/manga_library_models.dart';
import 'package:superxd/domain/manga_maintenance_models.dart';
import 'package:superxd/domain/manga_reader_models.dart';
import 'package:superxd/domain/manga_remote_models.dart';
import 'package:superxd/domain/manga_sync_models.dart';
import 'package:superxd/domain/manga_workspace_port.dart';
import 'package:superxd/domain/network_policy.dart';
import 'package:superxd/gateway/manga/manga_gateway_workspace.dart';
import 'package:superxd/local/manga_auto_backup.dart';
import 'package:superxd/local/manga_remote_vault.dart';
import 'package:superxd/local/manga_sync_vault.dart';

class _Policy implements NetworkPolicy {
  NetworkMode mode = NetworkMode.online;
  NetworkService? denied;
  @override
  bool allows(NetworkService service) => service != denied && networkModeAllows(mode, service);
}

const _url = 'https://dav.example.org/dav/account';
const _config = MangaWebDavConfig(serverUrl: _url, username: 'reader', password: 'synthetic-only');

const _compat = MangaWebDavConfig(serverUrl: _url, username: 'reader', allowWeakEtagCompat: true);

class _Server {
  Uint8List? snapshot;
  Uint8List? manifest;
  final requests = <http.Request>[];
  String? tag;
  bool stale = false;
  bool redirect = false;
  bool failManifest = false;
  bool noTagOnPut = false;
  bool changedOnRead = false;
  bool weak = false;
  bool noTag = false;
  bool changeOnRejectedPut = false;
  bool omitRejectedTag = false;
  bool changeAfterWrite = false;
  bool failAfterWrite = false;
  int? mutateOnRead;
  String? modified;
  int? rejectConditions;
  List<http.Request> get reads => requests.where((r) => r.method == 'GET' && r.url.path.endsWith('.sxdenc')).toList();
  int versions = 0;
  List<http.Request> get puts => requests.where((r) => r.method == 'PUT' && r.url.path.endsWith('.sxdenc')).toList();

  Future<http.Response> respond(http.Request r) async {
    requests.add(r);
    if (redirect) return http.Response('', 302, headers: {'location': 'https://other.example.org/'});
    if (r.method == 'MKCOL') return http.Response('', versions == 0 ? 201 : 405);
    if (r.url.path.endsWith('/')) return http.Response('', 200);
    final info = r.url.path.endsWith('superxd-manga-manifest.json');
    if (info && failManifest) return http.Response('', 500);
    if (r.method == 'PUT') {
      if (info) {
        manifest = r.bodyBytes;
        return http.Response('', 204);
      }
      final match = r.headers['If-Match'];
      final absent = r.headers['If-None-Match'];
      final date = r.headers['If-Unmodified-Since'];
      if (rejectConditions != null && (match != null || absent != null || date != null)) {
        if (changeOnRejectedPut) snapshot![90] ^= 1;
        return http.Response('', rejectConditions!, headers: {if (!omitRejectedTag) 'etag': ?tag});
      }
      if (rejectConditions == null) {
        final valid = snapshot == null ? absent == '*' : weak || noTag
            ? modified == null ? match == '*' : date == modified
            : match == tag;
        if (stale || !valid) return http.Response('', 412);
      }
      snapshot = Uint8List.fromList(r.bodyBytes);
      if (changeAfterWrite) snapshot![90] ^= 1;
      if (failAfterWrite) throw const SocketException('synthetic');
      versions++;
      tag = noTag ? null : weak ? 'W/"v$versions"' : '"v$versions"';
      if (noTagOnPut) return http.Response('', 204);
      return http.Response('', 201, headers: {'etag': ?tag});
    }
    if (!info && r.method == 'GET' && mutateOnRead == reads.length) snapshot![90] ^= 1;
    if (changedOnRead && !info && r.method == 'GET') {
      snapshot![90] ^= 1;
      tag = '"concurrent"';
    }
    final bytes = info ? manifest : snapshot;
    if (bytes == null) return http.Response('', 404);
    return http.Response.bytes(r.method == 'GET' ? bytes : const [], 200, headers: {
      'etag': ?tag,
      'last-modified': ?modified,
    });
  }
}

void main() {
  setUpAll(() {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
  });
  late Directory base;
  late MangaWorkspacePort workspace;
  late _Policy policy;
  late _Server server;
  late MemoryMangaSyncCredentialVault credentials;
  late MemoryMangaSyncKeyVault keys;
  late MangaSyncKeyBackup key;
  late List<String> logs;
  var failSchedule = false;

  setUp(() async {
    base = await Directory.systemTemp.createTemp('manga-dav-');
    addTearDown(() async {
      if (await base.exists()) await base.delete(recursive: true);
    });
    final previous = campusLog;
    final diagnostics = campusDiagnostics;
    logs = [];
    campusLog = logs.add;
    campusDiagnostics = true;
    addTearDown(() {
      campusLog = previous;
      campusDiagnostics = diagnostics;
    });
    server = _Server();
    failSchedule = false;
    policy = _Policy();
    credentials = MemoryMangaSyncCredentialVault();
    keys = MemoryMangaSyncKeyVault();
    workspace = await openMangaGatewayWorkspace(
      base,
      network: policy,
      vault: MemoryMangaRemoteVault(),
      syncVault: credentials,
      syncKeyVault: keys,
      client: MockClient(server.respond),
      onMaintenanceChanged: (_) async {
        if (failSchedule) throw StateError('schedule');
      },
      wifiConnected: () async => true,
    );
    addTearDown(workspace.close);
    key = await workspace.generateSyncKey();
    await workspace.saveWebDavConfig(_config);
    await workspace.createCategory('合成分类');
  });

  test('强 ETag 保护创建和更新，快照和清单不含凭据或书目', () async {
    await workspace.testWebDavConnection(_config);
    final initial = await workspace.syncWebDav(pushOnly: true);
    expect(initial.status, MangaSyncStatus.uploaded, reason: initial.message);
    expect(server.puts.single.headers['if-none-match'], '*');
    expect(server.puts.single.url.path, '/dav/account/superxd-manga/superxd-manga-snapshot.sxdenc');
    expect(server.requests.every((r) => !r.followRedirects), isTrue);
    expect(ascii.decode(server.snapshot!.take(5).toList()), 'SXDW1');
    final previous = server.snapshot!;
    expect((await workspace.syncWebDav()).status, MangaSyncStatus.upToDate);
    expect((await workspace.syncWebDav(pushOnly: true)).status, MangaSyncStatus.uploaded);
    expect(server.puts.last.headers['if-match'], '"v1"');
    expect(server.snapshot, isNot(equals(previous)));
    expect((await workspace.webDavSummary()).lastEtag, '"v2"');
    final exposed = [
      utf8.decode(server.snapshot!, allowMalformed: true),
      utf8.decode(server.manifest!),
      logs.join(),
    ].join();
    for (final value in [_config.password, key.recoveryCode, '合成分类', '/dav/account', 'Basic ']) {
      expect(exposed, isNot(contains(value)));
    }
    expect(logs.join(), contains('/manga/webdav/snapshot'));
  });

  test('排程更新失败保留已提交配置、同步版本、远端预览警告与合并结果', () async {
    failSchedule = true;
    await expectLater(
      workspace.saveWebDavConfig(const MangaWebDavConfig(serverUrl: _url, username: 'reader', autoSyncEnabled: true)),
      throwsA(isA<MangaScheduleException>().having((e) => e.cause, 'cause', isA<StateError>())),
    );
    expect((await workspace.webDavSummary()).autoSyncEnabled, isTrue);
    server.failManifest = true;
    final upload = await workspace.syncWebDav(pushOnly: true);
    expect(upload.status, MangaSyncStatus.uploaded);
    expect(upload.message, contains('预览清单未确认'));
    expect(upload.message, contains('排程更新失败'));
    expect((await workspace.webDavSummary()).lastEtag, server.tag);
    expect((await workspace.syncWebDav()).status, MangaSyncStatus.upToDate);
    expect(server.puts, hasLength(1));
    final category = (await workspace.categories()).singleWhere((c) => c.name == '合成分类');
    await workspace.deleteCategory(category.id);
    final pull = await workspace.syncWebDav(pullOnly: true);
    expect(pull.status, MangaSyncStatus.downloaded);
    expect(pull.restoreSummary, isNotNull);
    expect(pull.message, contains('排程更新失败'));
    expect((await workspace.categories()).map((c) => c.name), contains('合成分类'));
    expect((await workspace.webDavSummary()).lastStatus, MangaSyncStatus.downloaded);
    await expectLater(workspace.removeWebDavConfig(), throwsA(isA<MangaScheduleException>()));
    expect((await workspace.webDavSummary()).configured, isFalse);
  });

  test('首次设置可在提交服务器草稿前安装密钥，回读指纹不保存凭据或触发同步', () async {
    await workspace.removeWebDavConfig();
    await keys.deleteKey();
    final initial = await workspace.webDavSummary();
    expect(initial.configured, isFalse);
    expect(initial.keyFingerprint, isEmpty);

    final candidate = MangaSyncKey.generate();
    await workspace.importSyncKey(candidate.recoveryCode);
    final keyed = await workspace.webDavSummary();
    expect(keyed.configured, isFalse);
    expect(keyed.autoSyncEnabled, isFalse);
    expect(keyed.keyFingerprint, candidate.fingerprint);
    expect(await credentials.read(), isNull);

    await workspace.saveWebDavConfig(_config);
    final saved = await workspace.webDavSummary();
    expect(saved.configured, isTrue);
    expect(saved.serverUrl, _url);
    expect(saved.username, _config.username);
    expect(saved.keyFingerprint, candidate.fingerprint);
    expect(saved.autoSyncEnabled, isFalse);
    expect(server.requests, isEmpty);
  });

  test('换密钥前撤销自动同步后排程失败，原密钥保持有效', () async {
    await workspace.saveWebDavConfig(const MangaWebDavConfig(serverUrl: _url, username: 'reader', autoSyncEnabled: true));
    expect((await workspace.webDavSummary()).autoSyncEnabled, isTrue);
    failSchedule = true;
    await expectLater(workspace.importSyncKey(MangaSyncKey.generate().recoveryCode), throwsA(isA<MangaScheduleException>()));
    final current = await workspace.webDavSummary();
    expect(current.autoSyncEnabled, isFalse);
    expect(current.keyFingerprint, key.fingerprint);
    expect((await keys.read())!.fingerprint, key.fingerprint);
    expect(server.puts, isEmpty);
  });

  test('远端确认上传后本机状态写入失败，保留上传结果且不重发', () async {
    final external = await openDatabase('${base.path}/manga.db', singleInstance: false);
    try {
      await external.execute('''CREATE TRIGGER reject_sync BEFORE UPDATE ON manga_sync_state
        BEGIN SELECT RAISE(ABORT, 'record'); END''');
    } finally {
      await external.close();
    }
    final result = await workspace.syncWebDav(pushOnly: true);
    expect(result.status, MangaSyncStatus.uploaded);
    expect(result.message, contains('本机同步记录和排程未确认'));
    expect(result.etag, server.tag);
    expect(server.puts, hasLength(1));
    expect((await workspace.webDavSummary()).lastEtag, isNull);
  });

  test('立即维护已提交私有备份，通知排程失败返回本轮结果和警告', () async {
    await workspace.saveMaintenancePreferences(const MangaMaintenancePreferences(autoBackup: true));
    failSchedule = true;
    final result = await workspace.runMaintenanceNow();
    expect(result.lastSummary, contains('已验证私有备份'));
    expect(result.lastSummary, contains('排程更新失败'));
    expect(await workspace.autoBackups(), hasLength(1));
    final stored = await workspace.maintenancePreferences();
    expect(stored.lastBackupAt, isNotNull);
    expect(stored.lastBackupAt, result.lastBackupAt);
  });

  test('确认期间远端再变要重新确认，412 不提交本机 ETag', () async {
    await workspace.syncWebDav();
    server.tag = '"new"';
    final mismatch = await workspace.syncWebDav();
    expect(mismatch.status, MangaSyncStatus.conflict);
    expect(mismatch.conflict!.localEtag, '"v1"');
    expect(server.puts, hasLength(1));
    server.tag = '"newer"';
    Future<MangaSyncOutcome> force() => workspace.syncWebDav(resolution: MangaSyncResolution.keepLocalForcePush);
    expect((await force()).status, MangaSyncStatus.conflict);
    expect(server.puts, hasLength(1));
    expect((await force()).status, MangaSyncStatus.uploaded);
    expect(server.puts.last.headers['if-match'], '"newer"');
    server.stale = true;
    expect((await workspace.syncWebDav(pushOnly: true)).status, MangaSyncStatus.conflict);
    expect((await workspace.webDavSummary()).lastEtag, '"v2"');
    server.tag = 'W/"weak"';
    expect((await workspace.syncWebDav(pushOnly: true)).status, MangaSyncStatus.failed);
    expect(server.puts, hasLength(3));
  });

  test('错误密钥、快照篡改和目录重放均不得改库，正确密钥在影子库合并', () async {
    await workspace.syncWebDav();
    final category = (await workspace.categories()).singleWhere((c) => c.name == '合成分类');
    await workspace.deleteCategory(category.id);
    await workspace.generateSyncKey();
    expect((await workspace.syncWebDav(pullOnly: true)).status, MangaSyncStatus.keyMismatch);
    await workspace.importSyncKey(key.recoveryCode);
    final ciphertext = server.snapshot!;
    ciphertext[ciphertext.length - 17] ^= 1;
    expect((await workspace.syncWebDav(pullOnly: true)).status, MangaSyncStatus.failed);
    ciphertext[ciphertext.length - 17] ^= 1;
    await workspace.saveWebDavConfig(const MangaWebDavConfig(serverUrl: _url, remotePath: '/other/'));
    expect((await workspace.syncWebDav(pullOnly: true)).status, MangaSyncStatus.failed);
    expect((await workspace.categories()).map((c) => c.name), isNot(contains('合成分类')));
    await workspace.saveWebDavConfig(_config);
    final conflict = (await workspace.syncWebDav()).conflict!;
    expect(conflict.remoteKeyFingerprint, key.fingerprint);
    final merge = await workspace.syncWebDav(resolution: MangaSyncResolution.applyRemoteMerge);
    expect(merge.status, MangaSyncStatus.downloaded, reason: merge.message);
    expect(merge.restoreSummary, isNotNull);
    expect((await workspace.categories()).map((c) => c.name), contains('合成分类'));
    expect((await workspace.webDavSummary()).lastEtag, server.tag);
  });

  test('禁用 WebDAV 时阻断测试和同步，私网需要启用开关，跨来源不跟随也不复用密码', () async {
    policy.denied = NetworkService.mangaSync;
    expect((await workspace.syncWebDav()).status, MangaSyncStatus.blockedLocalMode);
    await expectLater(workspace.testWebDavConnection(_config), throwsA(isA<MangaRemoteException>()));
    expect(server.requests, isEmpty);
    policy
      ..denied = null
      ..mode = NetworkMode.local;
    for (final url in [
      'http://127.0.0.1',
      'http://dav.example.org',
      'http://nas.local:4567',
      'http://192.168.1.50:25600',
      'https://u:p@dav.example.org',
      'https://127.0.0.1',
      'https://[::1]',
      'https://192.168.1.1',
      'https://private.local',
    ]) {
      await expectLater(
        workspace.testWebDavConnection(MangaWebDavConfig(serverUrl: url)),
        throwsA(isA<MangaRemoteException>()),
      );
    }
    await expectLater(
      workspace.saveWebDavConfig(const MangaWebDavConfig(serverUrl: 'https://other.example.org', username: 'reader')),
      throwsA(isA<MangaRemoteException>()),
    );
    expect(server.requests, isEmpty);
    await workspace.testWebDavConnection(
      const MangaWebDavConfig(serverUrl: 'https://192.168.1.1', allowPrivateNetwork: true),
    );
    server.redirect = true;
    expect((await workspace.syncWebDav()).status, MangaSyncStatus.failed);
    expect(server.requests, hasLength(2));
    expect(server.requests.last.followRedirects, isFalse);
  });

  test('局域网 HTTP WebDAV 保留反代目录与同源认证，密文可同步，重定向不外发', () async {
    const lan = MangaWebDavConfig(
      serverUrl: 'http://nas.local:4567/dav/account',
      username: 'reader',
      password: 'synthetic-only',
      allowPrivateNetwork: true,
    );
    await workspace.testWebDavConnection(lan);
    await workspace.saveWebDavConfig(lan);
    expect((await credentials.read())!.collectionUri, lan.collectionUri);
    expect((await workspace.syncWebDav(pushOnly: true)).status, MangaSyncStatus.uploaded);
    expect((await workspace.syncWebDav()).status, MangaSyncStatus.upToDate);
    expect(server.puts.single.url.path, '/dav/account/superxd-manga/superxd-manga-snapshot.sxdenc');
    expect(ascii.decode(server.snapshot!.take(5).toList()), 'SXDW1');
    final sent = server.requests.length;
    server.redirect = true;
    await expectLater(workspace.testWebDavConnection(lan), throwsA(isA<MangaRemoteException>()));
    expect(server.requests, hasLength(sent + 1));
    for (final request in server.requests) {
      expect(request.url.origin, 'http://nas.local:4567');
      expect(request.followRedirects, isFalse);
      expect(request.headers['authorization'], startsWith('Basic '));
    }
    for (final value in [lan.password, 'nas.local', 'Basic ', '/dav/account']) {
      expect(logs.join(), isNot(contains(value)));
    }
  });

  test('自动同步独立调度，遇到冲突只记状态，更换密钥撤销自动授权', () async {
    await workspace.runMaintenanceNow();
    expect(server.requests, isEmpty);
    await workspace.saveWebDavConfig(
      const MangaWebDavConfig(serverUrl: _url, username: 'reader', autoSyncEnabled: true),
    );
    expect((await credentials.read())!.password, _config.password);
    expect((await MangaAutoBackupStore(base).readSchedule()).syncDue(DateTime.now()), isTrue);
    policy.denied = NetworkService.mangaAuto;
    await workspace.runMaintenanceNow();
    expect(server.requests, isEmpty);
    policy
      ..denied = null
      ..mode = NetworkMode.local;
    await workspace.runMaintenanceNow();
    expect(server.puts, hasLength(1));
    server.tag = '"changed"';
    await workspace.runMaintenanceNow();
    expect((await workspace.webDavSummary()).lastStatus, MangaSyncStatus.conflict);
    expect(server.puts, hasLength(1));
    await workspace.generateSyncKey();
    expect((await workspace.webDavSummary()).autoSyncEnabled, isFalse);
    expect((await MangaAutoBackupStore(base).readSchedule()).enabled, isFalse);
  });

  test('冲突清单不完整时摘要未知，真实零计数仍可显示，版本证据独立保留', () async {
    await workspace.syncWebDav();
    server.tag = '"next"';
    final created = DateTime.utc(2026, 5);
    final valid = <String, Object?>{
      'etag': server.tag,
      'createdAtUtc': created.toIso8601String(),
      'mangaCount': 0,
      'chapterCount': 0,
    };
    Future<MangaSyncConflict> inspect(Map<String, Object?> manifest) async {
      server.manifest = utf8.encode(jsonEncode(manifest));
      final result = await workspace.syncWebDav();
      expect(result.status, MangaSyncStatus.conflict);
      expect(result.conflict!.remoteEtag, server.tag);
      return result.conflict!;
    }
    for (final field in ['mangaCount', 'chapterCount']) {
      final missing = Map.of(valid)..remove(field);
      expect((await inspect(missing)).remoteCreatedAt, isNull);
      for (final invalid in ['0', -1, 0x80000000]) {
        expect((await inspect({...valid, field: invalid})).remoteCreatedAt, isNull);
      }
    }
    expect((await inspect({...valid, 'createdAtUtc': '2026-05-01'})).remoteCreatedAt, isNull);
    final empty = await inspect(valid);
    expect(empty.remoteCreatedAt, created);
    expect((empty.remoteMangaCount, empty.remoteChapterCount), (0, 0));
    expect(server.puts, hasLength(1));
  });

  test('前台两次冲突分别绑定弹窗，旧弹窗不能替新版本确认覆盖', () async {
    await workspace.syncWebDav();
    server.tag = '"first"';
    final first = (await workspace.syncWebDav()).conflict!;
    server.tag = '"second"';
    final second = (await workspace.syncWebDav()).conflict!;
    expect(first.remoteEtag, isNot(second.remoteEtag));
    final renewed = await workspace.syncWebDav(
      resolution: MangaSyncResolution.keepLocalForcePush, confirmedConflict: first,
    );
    expect(renewed.status, MangaSyncStatus.conflict);
    expect(renewed.conflict!.remoteEtag, second.remoteEtag);
    expect(server.puts, hasLength(1));
    await workspace.syncWebDav(resolution: MangaSyncResolution.cancel, confirmedConflict: first);
    final push = await workspace.syncWebDav(
      resolution: MangaSyncResolution.keepLocalForcePush, confirmedConflict: renewed.conflict,
    );
    expect(push.status, MangaSyncStatus.uploaded);
    expect(server.puts.last.headers['if-match'], second.remoteEtag);
  });

  test('后台冲突不能替换用户正在确认的版本', () async {
    await workspace.saveWebDavConfig(
      const MangaWebDavConfig(serverUrl: _url, username: 'reader', autoSyncEnabled: true),
    );
    await workspace.syncWebDav();
    server.tag = '"shown"';
    expect((await workspace.syncWebDav()).conflict!.remoteEtag, server.tag);
    server.tag = '"after"';
    await workspace.runMaintenanceNow();
    final result = await workspace.syncWebDav(resolution: MangaSyncResolution.keepLocalForcePush);
    expect(result.conflict?.remoteEtag, server.tag);
    expect(server.puts, hasLength(1));
  });

  test('成功响应缺少强 ETag 时只认回读一致的快照，不能盲目接受另一次写入', () async {
    server.noTagOnPut = true;
    final result = await workspace.syncWebDav();
    expect(result.status, MangaSyncStatus.uploaded);
    expect((await workspace.webDavSummary()).lastEtag, server.tag);
    expect(server.puts, hasLength(1));
    expect(server.requests.any((r) => r.method == 'GET' && r.url.path.endsWith('.sxdenc')), isTrue);
    server.changedOnRead = true;
    final conflict = await workspace.syncWebDav(pushOnly: true);
    expect(conflict.status, MangaSyncStatus.conflict);
    expect((await workspace.webDavSummary()).lastEtag, result.etag);
    expect(server.puts, hasLength(2));
  });

  test('弱 ETag 网盘显式开启后核对密文，持久化校验信息，关闭时停止兼容', () async {
    server.weak = true;
    server.modified = HttpDate.format(DateTime.utc(2026, 12, 17));
    await workspace.saveWebDavConfig(_compat);
    expect((await credentials.read())!.allowWeakEtagCompat, isTrue);
    expect((await credentials.read())!.password, _config.password);
    final initial = await workspace.syncWebDav();
    expect(initial.status, MangaSyncStatus.uploaded, reason: initial.message);
    expect(server.puts.single.headers['if-none-match'], '*');
    final saved = await workspace.webDavSummary();
    expect(saved.allowWeakEtagCompat, isTrue);
    expect(saved.remote!.kind, MangaRemoteValidatorKind.weakCompat);
    expect(saved.lastEtag, 'W/"v1"');
    expect(saved.remote!.lastModified, DateTime.utc(2026, 12, 17));
    expect(saved.remote!.snapshotSha256, sha256.convert(server.snapshot!).toString());
    expect(saved.remote!.bytesLength, server.snapshot!.length);
    expect((await workspace.syncWebDav()).status, MangaSyncStatus.upToDate);
    expect((await workspace.syncWebDav(pushOnly: true)).status, MangaSyncStatus.uploaded);
    expect(server.puts.last.headers['if-unmodified-since'], server.modified);
    expect(server.reads.last.headers['cache-control'], 'no-cache');
    expect((await workspace.syncWebDav(pullOnly: true)).status, MangaSyncStatus.downloaded);
    server.modified = HttpDate.format(DateTime.utc(2026, 12, 18));
    expect((await workspace.syncWebDav()).status, MangaSyncStatus.conflict);
    await workspace.saveWebDavConfig(_config);
    expect((await workspace.syncWebDav(pushOnly: true)).status, MangaSyncStatus.failed);
    expect(server.puts, hasLength(2));
    expect((await workspace.webDavSummary()).remote!.lastModified, saved.remote!.lastModified);
  });

  test('无 ETag 的 204 网盘按密文摘要识别删除与同长度修改，弹窗结果不可重放', () async {
    server.noTag = server.noTagOnPut = true;
    await workspace.saveWebDavConfig(_compat);
    final initial = await workspace.syncWebDav();
    expect(initial.status, MangaSyncStatus.uploaded, reason: initial.message);
    expect(initial.etag, isNull);
    expect((await workspace.syncWebDav()).status, MangaSyncStatus.upToDate);
    expect((await workspace.syncWebDav(pushOnly: true)).status, MangaSyncStatus.uploaded);
    expect(server.puts.last.headers['if-match'], '*');
    final previous = (await workspace.webDavSummary()).remote!.snapshotSha256;
    server.snapshot![90] ^= 1;
    final first = await workspace.syncWebDav(pushOnly: true);
    expect(first.status, MangaSyncStatus.conflict);
    expect(first.conflict!.remoteSnapshotSha256, isNot(previous));
    expect(first.conflict!.remoteCreatedAt, isNull);
    server.snapshot![91] ^= 1;
    Future<MangaSyncOutcome> force() => workspace.syncWebDav(resolution: MangaSyncResolution.keepLocalForcePush);
    expect((await force()).status, MangaSyncStatus.conflict);
    expect((await workspace.webDavSummary()).remote!.snapshotSha256, previous);
    expect(server.puts, hasLength(2));
    expect((await force()).status, MangaSyncStatus.uploaded);
    expect((await force()).status, MangaSyncStatus.conflict);
    server.snapshot = null;
    expect((await workspace.syncWebDav()).status, MangaSyncStatus.conflict);
    expect(server.puts, hasLength(3));
  });

  for (final status in [400, 501, 412]) {
    test('弱 ETag 服务端拒绝条件头 $status，二次核对未变才回退一次', () async {
      server.weak = true;
      await workspace.saveWebDavConfig(_compat);
      expect((await workspace.syncWebDav()).status, MangaSyncStatus.uploaded);
      server.rejectConditions = status;
      server.requests.clear();
      final result = await workspace.syncWebDav(pushOnly: true);
      expect(result.status, MangaSyncStatus.uploaded, reason: result.message);
      expect(server.requests.where((r) => r.url.path.endsWith('.sxdenc')).map((r) => r.method),
          ['GET', 'GET', 'PUT', 'GET', 'PUT', 'GET']);
      expect(server.puts.first.headers['if-match'], '*');
      expect(server.puts.last.headers['if-match'], isNull);
      expect(server.puts.first.bodyBytes, server.puts.last.bodyBytes);
      expect(result.remote!.snapshotSha256, sha256.convert(server.snapshot!).toString());
      server.changeOnRejectedPut = true;
      final conflict = await workspace.syncWebDav(pushOnly: true);
      expect(conflict.status, MangaSyncStatus.conflict);
      expect(server.puts, hasLength(3));
      expect((await workspace.webDavSummary()).remote!.snapshotSha256, result.remote!.snapshotSha256);
    });
  }

  test('弱网盘返回 412 却没有回传原弱标签时不推断条件头被拒收', () async {
    server.weak = true;
    await workspace.saveWebDavConfig(_compat);
    final uploaded = await workspace.syncWebDav();
    server.rejectConditions = 412;
    server.omitRejectedTag = true;
    server.requests.clear();
    final result = await workspace.syncWebDav(pushOnly: true);
    expect(result.status, MangaSyncStatus.conflict);
    expect(server.puts.single.headers['if-match'], '*');
    expect((await workspace.webDavSummary()).remote!.snapshotSha256, uploaded.remote!.snapshotSha256);
  });

  test('拒收 If-None-Match 的网盘创建后仍强制回读，强 ETag 412 与未知错误均不降级', () async {
    server.rejectConditions = 501;
    await workspace.saveWebDavConfig(_compat);
    expect((await workspace.syncWebDav()).status, MangaSyncStatus.uploaded);
    expect(server.puts.first.headers['if-none-match'], '*');
    expect(server.puts.last.headers['if-none-match'], isNull);
    expect(server.puts, hasLength(2));
    expect((await workspace.webDavSummary()).remote!.kind, MangaRemoteValidatorKind.weakCompat);
    for (final status in [412, 500, 401, 307]) {
      server.requests.clear();
      server.rejectConditions = status;
      final result = await workspace.syncWebDav(pushOnly: true);
      expect(result.status, status == 412 ? MangaSyncStatus.conflict : MangaSyncStatus.failed);
      expect(server.puts.single.headers['if-match'], server.tag);
    }
  });

  test('兼容模式即使收到 ETag，也不提交被其他设备抢写的快照', () async {
    server.weak = true;
    await workspace.saveWebDavConfig(_compat);
    final initial = await workspace.syncWebDav();
    server.changeAfterWrite = true;
    final conflict = await workspace.syncWebDav(pushOnly: true);
    expect(conflict.status, MangaSyncStatus.conflict);
    expect(server.puts, hasLength(2));
    final summary = await workspace.webDavSummary();
    expect(summary.lastEtag, initial.etag);
    expect(summary.remote!.snapshotSha256, initial.remote!.snapshotSha256);
    expect(summary.lastSyncedAt!.millisecondsSinceEpoch, initial.syncedAt!.millisecondsSinceEpoch);
    expect((await workspace.syncWebDav()).status, MangaSyncStatus.conflict);
    expect(server.puts, hasLength(2));
  });

  test('打包中同长度远端内容改变，立即停止上传', () async {
    server.weak = true;
    await workspace.saveWebDavConfig(_compat);
    final uploaded = await workspace.syncWebDav();
    server.mutateOnRead = server.reads.length + 2;
    final conflict = await workspace.syncWebDav(pushOnly: true);
    expect(conflict.status, MangaSyncStatus.conflict);
    expect(server.puts, hasLength(1));
    expect((await workspace.webDavSummary()).remote!.snapshotSha256, uploaded.remote!.snapshotSha256);
  });

  test('条件上传结果未知时不重发，已写入的新版本仍需确认', () async {
    server.weak = true;
    await workspace.saveWebDavConfig(_compat);
    final uploaded = await workspace.syncWebDav();
    server.failAfterWrite = true;
    final unknown = await workspace.syncWebDav(pushOnly: true);
    expect(unknown.status, MangaSyncStatus.failed);
    expect(server.puts, hasLength(2));
    expect((await workspace.webDavSummary()).remote!.snapshotSha256, uploaded.remote!.snapshotSha256);
    expect((await workspace.syncWebDav()).status, MangaSyncStatus.conflict);
    expect(server.puts, hasLength(2));
  });

  test('弱校验的后台同步不降级写，换密钥清掉全部版本证据', () async {
    server.weak = true;
    await workspace.saveWebDavConfig(_compat);
    await workspace.syncWebDav();
    await workspace.saveWebDavConfig(
      const MangaWebDavConfig(serverUrl: _url, username: 'reader', allowWeakEtagCompat: true, autoSyncEnabled: true),
    );
    await workspace.createCategory('新分类');
    await workspace.runMaintenanceNow();
    expect(server.puts, hasLength(1));
    await workspace.generateSyncKey();
    expect((await workspace.webDavSummary()).remote, isNull);
    expect((await workspace.syncWebDav()).status, MangaSyncStatus.conflict);
    expect((await workspace.syncWebDav(pullOnly: true)).status, MangaSyncStatus.keyMismatch);
  });

  test('两端主键不同，只有章节偏好变化也能往返图源零值、获取时间和显式复位', () async {
    final otherBase = Directory('${base.path}/other');
    final other = await openMangaGatewayWorkspace(
      otherBase,
      network: policy,
      vault: MemoryMangaRemoteVault(),
      client: MockClient(server.respond),
    );
    addTearDown(other.close);
    await other.importSyncKey(key.recoveryCode);
    await other.saveWebDavConfig(_config);

    Future<int> scan(MangaWorkspacePort device, Directory root, String title) async {
      final dir = await Directory('${root.path}/local/$title/第1话').create(recursive: true);
      await File('test/fixtures/manga_native/page.png').copy('${dir.path}/1.png');
      await device.scanLocal();
      return (await device.library()).single.id;
    }

    Future<void> merge(MangaWorkspacePort device, MangaSyncResolution resolution) async {
      final preview = await device.syncWebDav();
      expect(preview.status, MangaSyncStatus.conflict, reason: preview.message);
      final result = await device.syncWebDav(resolution: resolution, confirmedConflict: preview.conflict!);
      expect(result.status, MangaSyncStatus.downloaded, reason: result.message);
    }

    final id = await scan(workspace, base, '同步样本');
    final otherOnly = await scan(other, otherBase, '独有样本');
    // 图源降序与未设置的标准交换位都为零。普通同步须感知仅侧车改变。
    expect((await workspace.syncWebDav()).status, MangaSyncStatus.uploaded);
    expect((await workspace.syncWebDav()).status, MangaSyncStatus.upToDate);
    const sourceOrder = MangaChapterFilter(sort: MangaChapterSort.sourceOrder);
    await workspace.saveMangaChapterFilter(id, sourceOrder);
    expect((await workspace.manga(id))!.data.chapterFlags, 0);
    expect((await workspace.syncWebDav()).status, MangaSyncStatus.uploaded);
    await merge(other, MangaSyncResolution.applyRemoteMerge);
    final otherId = (await other.library()).singleWhere((book) => book.title == '同步样本').id;
    expect(otherId, isNot(id));
    final saved = (await other.manga(otherId))!;
    expect(saved.chapterFilterOverride, MangaChapterFilterCodec.encode(sourceOrder));
    expect(saved.savedChapterFilter!.sort, MangaChapterSort.sourceOrder);
    expect(saved.savedChapterFilter!.descending, isFalse);
    expect((await other.manga(otherOnly))!.savedChapterFilter, isNull);

    const fetched = MangaChapterFilter(sort: MangaChapterSort.fetchDate, descending: true);
    await other.saveMangaChapterFilter(otherId, fetched);
    expect((await other.syncWebDav()).status, MangaSyncStatus.uploaded);
    await merge(workspace, MangaSyncResolution.useRemote);
    final restored = (await workspace.manga(id))!;
    expect(restored.data.chapterFlags, 0);
    expect(restored.savedChapterFilter!.sort, MangaChapterSort.fetchDate);
    expect(restored.savedChapterFilter!.descending, isTrue);

    await workspace.saveMangaChapterFilter(id, null);
    expect((await workspace.syncWebDav()).status, MangaSyncStatus.uploaded);
    await merge(other, MangaSyncResolution.applyRemoteMerge);
    expect((await other.manga(otherId))!.chapterFilterOverride, isNull);
    expect(server.puts, hasLength(4));
  });

  test('确认使用远端按同书章恢复笔记、收藏和进度，保留本机独有资料', () async {
    final dir = await Directory('${base.path}/local/合成书/第1话').create(recursive: true);
    await File('test/fixtures/manga_native/page.png').copy('${dir.path}/1.png');
    await workspace.scanLocal();
    final book = (await workspace.library()).single;
    final chapter = (await workspace.chapters(book.id)).single;
    await workspace.setNotes(book.id, '远端笔记');
    const filter = MangaChapterFilter(
      sort: MangaChapterSort.fetchDate,
      unread: MangaFilter.include,
      bookmarked: MangaFilter.exclude,
    );
    await workspace.saveMangaChapterFilter(book.id, filter);
    expect((await workspace.syncWebDav()).status, MangaSyncStatus.uploaded);
    await workspace.setNotes(book.id, '本机笔记');
    await workspace.saveMangaChapterFilter(book.id, const MangaChapterFilter(sort: MangaChapterSort.number));
    await workspace.saveBookReaderSettings(book.id, const MangaBookReaderSettings(doublePageShift: true));
    await workspace.setChapter(chapter.id, read: true, bookmark: true);
    await workspace.setFavorite({book.id}, false);
    await workspace.createCategory('本机分类');
    server.tag = '"changed"';
    expect((await workspace.syncWebDav()).status, MangaSyncStatus.conflict);
    final result = await workspace.syncWebDav(resolution: MangaSyncResolution.useRemote);
    expect(result.status, MangaSyncStatus.downloaded, reason: result.message);
    final restored = (await workspace.manga(book.id))!;
    expect(restored.notes, '远端笔记');
    expect(restored.chapterFilterOverride, MangaChapterFilterCodec.encode(filter));
    expect(restored.data.chapterFlags & 0x066, 0x042);
    expect((await workspace.bookReaderSettings(book.id)).doublePageShift, isTrue);
    expect(restored.favorite, isTrue);
    expect((await workspace.chapters(book.id)).single.read, isFalse);
    expect((await workspace.chapters(book.id)).single.bookmark, isFalse);
    expect((await workspace.categories()).map((c) => c.name), contains('本机分类'));
    expect(server.puts, hasLength(1));
  });

  test('清单上传失败不重发快照，清除数据同时清除两份安全存储', () async {
    server.failManifest = true;
    final result = await workspace.syncWebDav();
    expect(result.status, MangaSyncStatus.uploaded);
    expect(result.message, isNotEmpty);
    expect(server.puts, hasLength(1));
    await workspace.clearData();
    expect(await credentials.read(), isNull);
    expect(await keys.read(), isNull);
  });
}
