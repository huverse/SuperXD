import 'dart:async';
import 'dart:collection';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart' as crypto;
import 'package:cryptography/cryptography.dart' as crypt;
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

import 'package:superxd/domain/anime_sync_models.dart';
import 'package:superxd/domain/campus_crypto.dart';
import 'package:superxd/gateway/anime/anime_bangumi_sync.dart';
import 'package:superxd/gateway/anime/anime_gateway_http.dart';
import 'package:superxd/gateway/anime/anime_webdav_sync.dart';
import 'package:superxd/local/anime_sync_vault.dart';
import 'package:superxd/local/anime_tracker_vault.dart';

void main() {
  group('动漫安全存储', _vaultTests);
  group('Bangumi', _bangumiTests);
  group('Bangumi 边界', _bgmEdgeTests);
  group('Bangumi 并发与失败回执', _bgmRaceTests);
  group('动漫快照', _snapshotTests);
  group('WebDAV', _davTests);
}

const _davPath = '/dav/reader/SuperXD/anime/snapshot.sxdw';
const _davBase = 'https://dav.example.org/dav/reader';

AnimeSyncSnapshot _davSnapshot(int id) => AnimeSyncSnapshot(
  collections: [
    AnimeSyncCollection(
      subjectId: id,
      status: AnimeSyncStatus.watching,
      comment: '合成短评',
      updatedAt: DateTime.utc(2026, 12, 23),
    ),
  ],
);

/// 不调用生产端编码，独立按 SXDW1 布局生成带有效认证标签的离线样本。
Future<Uint8List> _davEnvelope(AnimeSyncKey key, Uint8List plain, {int lengthDelta = 0}) async {
  final salt = secureRandomBytes(32);
  final nonce = secureRandomBytes(12);
  final packed = gzip.encode(plain);
  final header = [
    ...ascii.encode('SXDW1'),
    1,
    ...ascii.encode(key.fingerprint),
    ...crypto.sha256.convert(plain).bytes,
    ...salt,
    ...nonce,
  ];
  final length = ByteData(4)..setUint32(0, packed.length + lengthDelta);
  final derived = await crypt.Hkdf(
    hmac: crypt.Hmac.sha256(),
    outputLength: 32,
  ).deriveKey(secretKey: crypt.SecretKey(key.key), nonce: salt, info: ascii.encode('SXD1-anime-webdav-v1'));
  final box = await crypt.AesGcm.with256bits().encrypt(
    packed,
    secretKey: derived,
    nonce: nonce,
    aad: [...header, ...length.buffer.asUint8List(), ...utf8.encode(_davPath)],
  );
  return Uint8List.fromList([...header, ...box.cipherText, ...box.mac.bytes]);
}

final class _DavServer {
  final requests = <http.Request>[];
  Uint8List? bytes;
  Uint8List? manifest;
  String? etag;
  String? modified;
  int version = 0;
  bool weak = false;
  bool noTag = false;
  bool noPutTag = false;
  bool stale = false;
  bool corruptUpload = false;
  bool loseReply = false;
  bool failManifest = false;
  int? mutateOnRead;
  int? redirect;

  List<http.Request> get puts => requests.where((r) => r.method == 'PUT' && r.url.path.endsWith('.sxdw')).toList();
  List<http.Request> get reads => requests.where((r) => r.method == 'GET' && r.url.path.endsWith('.sxdw')).toList();

  Future<http.Response> respond(http.Request request) async {
    requests.add(request);
    if (redirect case final status?) {
      return http.Response('', status, headers: {'location': 'https://other.example.org/'});
    }
    if (request.method == 'MKCOL') return http.Response('', 201);
    if (request.url.path.endsWith('manifest.json')) {
      if (failManifest) return http.Response('', 500);
      if (request.method == 'PUT') {
        manifest = request.bodyBytes;
        return http.Response('', 204);
      }
      return http.Response('', manifest == null ? 404 : 200, headers: {'etag': '"preview"'});
    }
    if (request.method == 'PUT') {
      final valid = bytes == null
          ? request.headers['if-none-match'] == '*'
          : weak || noTag
          ? modified != null
                ? request.headers['if-unmodified-since'] == modified
                : request.headers['if-match'] == '*'
          : request.headers['if-match'] == etag;
      if (stale || !valid) return http.Response('', 412);
      bytes = Uint8List.fromList(request.bodyBytes);
      if (corruptUpload) bytes![100] ^= 1;
      version++;
      etag = noTag
          ? null
          : weak
          ? 'W/"weak"'
          : '"v$version"';
      if (loseReply) throw const SocketException('合成断线');
      return http.Response('', 204, headers: {if (!noPutTag) 'etag': ?etag});
    }
    if (bytes == null) return http.Response('', 404);
    if (request.method == 'GET' && reads.length == mutateOnRead) bytes![100] ^= 1;
    return http.Response.bytes(
      request.method == 'GET' ? bytes! : const [],
      200,
      headers: {'etag': ?etag, 'last-modified': ?modified},
    );
  }
}

void _davTests() {
  late AnimeSyncKey key;
  late _DavServer server;
  final local = _davSnapshot(8);
  final edited = _davSnapshot(9);
  final corrupt = isA<AnimeWebDavException>().having((e) => e.code, '错误码', AnimeWebDavError.corrupt);

  setUp(() {
    server = _DavServer();
    key = AnimeSyncKey.generate();
  });

  AnimeWebDavSync service({
    bool compat = false,
    AnimeSyncKey? other,
    AnimeBeforeRequest? gate,
    AnimeWebDavConfig? config,
  }) {
    final result = AnimeWebDavSync(
      config:
          config ??
          AnimeWebDavConfig(
            endpointUrl: _davBase,
            username: 'reader',
            password: 'synthetic-only',
            allowWeakEtag: compat,
          ),
      key: other ?? key,
      onBeforeRequest: gate ?? () => true,
      client: MockClient(server.respond),
    );
    addTearDown(result.close);
    return result;
  }

  Future<Uint8List> encode() => AnimeWebDavCodec.encode(local, key: key, remotePath: _davPath);
  Future<AnimeSyncSnapshot> decode(Uint8List bytes, {AnimeSyncKey? other, String path = _davPath}) =>
      AnimeWebDavCodec.decode(bytes, key: other ?? key, remotePath: path);

  test('SXDW1 往返，每次重抽盐和 nonce', () async {
    final first = await encode();
    final second = await encode();
    expect(ascii.decode(first.sublist(0, 5)), 'SXDW1');
    expect(first.sublist(54, 86), isNot(second.sublist(54, 86)));
    expect(first.sublist(86, 98), isNot(second.sublist(86, 98)));
    expect((await decode(first)).toJson(), local.toJson());
  });

  test('拒绝错误密钥', () async {
    await expectLater(
      decode(await encode(), other: AnimeSyncKey.generate()),
      throwsA(isA<AnimeWebDavException>().having((e) => e.code, '错误码', AnimeWebDavError.wrongKey)),
    );
  });

  test('篡改魔数、摘要、盐、nonce、密文或认证标签均拒收', () async {
    final bytes = await encode();
    for (final index in [0, 5, 22, 54, 86, 98, bytes.length - 1]) {
      final altered = Uint8List.fromList(bytes);
      altered[index] ^= 1;
      await expectLater(decode(altered), throwsA(corrupt));
    }
    await expectLater(decode(bytes.sublist(0, bytes.length - 1)), throwsA(corrupt));
    await expectLater(decode(Uint8List(10)), throwsA(corrupt));
  });

  test('AAD 绑定带反代目录的绝对路径与密文字节数', () async {
    final plain = utf8.encode(jsonEncode(local.toJson()));
    final sample = await _davEnvelope(key, plain);
    expect((await decode(sample)).toJson(), local.toJson());
    await expectLater(decode(sample, path: '/else/SuperXD/anime/snapshot.sxdw'), throwsA(corrupt));
    await expectLater(decode(await _davEnvelope(key, plain, lengthDelta: 1)), throwsA(corrupt));
  });

  test('认证正确且 JSON 合法，解压超过 64 MiB 也拒收', () async {
    final json = utf8.encode(jsonEncode(local.toJson()));
    final padded = Uint8List((64 << 20) + 1)..setAll(0, json);
    padded.fillRange(json.length, padded.length, 32);
    final bomb = await _davEnvelope(key, padded);
    expect(bomb.length, lessThan(128 << 10));
    await expectLater(decode(bomb), throwsA(corrupt));
  });

  test('首写条件创建两个独立目录与快照，预览仅版本和密文摘要', () async {
    final dav = service();
    final result = await dav.sync(local) as AnimeSyncSuccess;
    expect(result.status, AnimeWebDavStatus.uploaded);
    expect(server.puts.single.url.path, _davPath);
    expect(server.puts.single.headers['if-none-match'], '*');
    final manifestHead = server.requests.singleWhere((r) => r.method == 'HEAD' && r.url.path.endsWith('manifest.json'));
    expect(server.requests.indexOf(manifestHead), lessThan(server.requests.indexOf(server.puts.single)));
    expect(server.requests.last.headers['if-none-match'], '*');
    expect(server.requests.where((r) => r.method == 'MKCOL').map((r) => r.url.path), [
      '/dav/reader/SuperXD/',
      '/dav/reader/SuperXD/anime/',
    ]);
    expect(server.requests.last.url.path, '/dav/reader/SuperXD/anime/manifest.json');
    expect(
      server.requests.every((r) => !r.followRedirects && r.headers['authorization']!.startsWith('Basic ')),
      isTrue,
    );
    expect(server.requests.every((r) => {'MKCOL', 'HEAD', 'GET', 'PUT'}.contains(r.method)), isTrue);
    expect(jsonDecode(utf8.decode(server.manifest!)), {
      'version': 1,
      'snapshotSha256': crypto.sha256.convert(server.bytes!).toString(),
    });
    final exposed =
        utf8.decode(server.bytes!, allowMalformed: true) +
        utf8.decode(server.manifest!) +
        jsonEncode(result.checkpoint.toJson());
    for (final secret in ['synthetic-only', '合成短评', key.recoveryCode, 'Basic ', '/dav/reader']) {
      expect(exposed, isNot(contains(secret)));
    }
  });

  test('持久化基线复用强 ETag，不变跳过，变化只写一次', () async {
    final original = await service().sync(local) as AnimeSyncSuccess;
    final stored = AnimeSyncCheckpoint.fromJson(original.checkpoint.toJson());
    final dav = service();
    expect((await dav.sync(local, previous: stored) as AnimeSyncSuccess).status, AnimeWebDavStatus.upToDate);
    expect(server.puts, hasLength(1));
    await dav.sync(edited, previous: stored);
    expect(server.puts.last.headers['if-match'], '"v1"');
    expect(server.puts, hasLength(2));
    expect(server.reads, isEmpty);
    expect(
      () => AnimeSyncCheckpoint.fromJson({...stored.toJson(), 'etag': '"one", "two"'}),
      throwsA(isA<AnimeWebDavException>()),
    );
  });

  test('412 返回冲突，不降级重试或修改预览', () async {
    final dav = service();
    final original = await dav.sync(local) as AnimeSyncSuccess;
    final manifest = server.manifest;
    server.stale = true;
    final result = await dav.sync(edited, previous: original.checkpoint) as AnimeSyncConflict;
    expect(result.reason, AnimeSyncConflictReason.preconditionFailed);
    expect(server.puts.last.headers['if-match'], '"v1"');
    expect(server.puts, hasLength(2));
    expect(server.manifest, same(manifest));
  });

  test('双端分叉提示，选择本机用新版本作强条件', () async {
    final dav = service();
    final original = await dav.sync(local) as AnimeSyncSuccess;
    server.etag = '"peer"';
    final conflict = await dav.sync(edited, previous: original.checkpoint) as AnimeSyncConflict;
    expect(conflict.reason, AnimeSyncConflictReason.diverged);
    expect(server.puts, hasLength(1));
    await dav.sync(
      edited,
      previous: original.checkpoint,
      confirmedConflict: conflict,
      resolution: AnimeSyncResolution.useLocal,
    );
    expect(server.puts.last.headers['if-match'], '"peer"');
    expect((await decode(server.bytes!)).toJson(), edited.toJson());
  });

  test('选择远端，GET 绑定已确认的 ETag，仅交还本机待落库结果', () async {
    await service().sync(local);
    final dav = service();
    final conflict = await dav.sync(edited) as AnimeSyncConflict;
    expect(conflict.reason, AnimeSyncConflictReason.remoteExists);
    final result = await dav.sync(
      edited,
      confirmedConflict: conflict,
      resolution: AnimeSyncResolution.useRemote,
    ) as AnimeSyncSuccess;
    expect(server.reads.single.headers['if-match'], '"v1"');
    expect(result.snapshot.toJson(), local.toJson());
    expect(result.status, AnimeWebDavStatus.downloaded);
    expect(server.puts, hasLength(1));
  });

  test('合并一次完成拉取和条件推送，保留双端条目', () async {
    await service().sync(local);
    final dav = service();
    final conflict = await dav.sync(edited) as AnimeSyncConflict;
    final result =
        await dav.sync(edited, confirmedConflict: conflict, resolution: AnimeSyncResolution.merge) as AnimeSyncSuccess;
    expect(result.snapshot.collections.map((c) => c.subjectId), unorderedEquals([8, 9]));
    expect((await decode(server.bytes!)).toJson(), result.snapshot.toJson());
    expect(result.status, AnimeWebDavStatus.merged);
    expect(server.puts.last.headers['if-match'], '"v1"');
  });

  test('预览只读，确认时相同强标签下密文被替换仍要重新预览', () async {
    final dav = service();
    await service().sync(local);
    final first = await dav.sync(edited, includeConflictPreview: true) as AnimeSyncConflict;
    expect(first.preview!.local.added, 1);
    expect(first.preview!.remote.added, 1);
    expect(server.reads.single.headers['if-match'], '"v1"');
    expect(server.puts, hasLength(1));
    server.bytes = await AnimeWebDavCodec.encode(edited, key: key, remotePath: _davPath);
    final second = await dav.sync(
      edited,
      includeConflictPreview: true,
      confirmedConflict: first,
      resolution: AnimeSyncResolution.merge,
    ) as AnimeSyncConflict;
    expect(second.reason, AnimeSyncConflictReason.remoteChanged);
    expect(second.preview!.local.added, 0);
    expect(server.puts, hasLength(1));
  });

  test('不把跳过的旧追番当成静默移除授权，预览排除本机保留项', () async {
    final dav = service();
    final original = await dav.sync(local) as AnimeSyncSuccess;
    final conflict = await dav.sync(
      edited,
      previous: original.checkpoint,
      includeConflictPreview: true,
      skippedFollows: {'bgm:8'},
    ) as AnimeSyncConflict;
    expect(conflict.preview!.local.added, 0);
    expect(conflict.preview!.remote.added, 1);
    expect(server.puts, hasLength(1));
    final stale = await dav.sync(
      edited,
      previous: original.checkpoint,
      confirmedConflict: conflict,
      resolution: AnimeSyncResolution.useLocal,
    ) as AnimeSyncConflict;
    expect(stale.reason, AnimeSyncConflictReason.staleConfirmation);
    expect(server.puts, hasLength(1));
  });

  test('本地、远端改变或复用旧弹窗都不能覆盖', () async {
    final dav = service();
    await dav.sync(local);
    final first = await dav.sync(edited) as AnimeSyncConflict;
    Future<AnimeSyncConflict> confirm(AnimeSyncSnapshot current, AnimeSyncConflict confirmation) async =>
        await dav.sync(current, confirmedConflict: confirmation, resolution: AnimeSyncResolution.useLocal)
            as AnimeSyncConflict;
    final second = await confirm(local, first);
    expect(second.reason, AnimeSyncConflictReason.staleConfirmation);
    server.etag = '"later"';
    expect((await confirm(local, second)).reason, AnimeSyncConflictReason.staleConfirmation);
    expect((await confirm(local, second)).reason, AnimeSyncConflictReason.staleConfirmation);
    expect(server.puts, hasLength(1));
  });

  test('跨实例、换密钥或换账号均须重新确认', () async {
    final dav = service();
    final original = await dav.sync(local) as AnimeSyncSuccess;
    final conflict = await dav.sync(edited) as AnimeSyncConflict;
    expect(
      await service().sync(edited, confirmedConflict: conflict, resolution: AnimeSyncResolution.useLocal),
      isA<AnimeSyncConflict>(),
    );
    expect(
      await service(other: AnimeSyncKey.generate()).sync(edited, previous: original.checkpoint),
      isA<AnimeSyncConflict>(),
    );
    expect(
      await service(
        config: const AnimeWebDavConfig(endpointUrl: _davBase, username: 'other'),
      ).sync(edited, previous: original.checkpoint),
      isA<AnimeSyncConflict>(),
    );
    expect(server.puts, hasLength(1));
  });

  test('远端删除不能无声重建', () async {
    final dav = service();
    final original = await dav.sync(local) as AnimeSyncSuccess;
    server.bytes = null;
    final conflict = await dav.sync(edited, previous: original.checkpoint) as AnimeSyncConflict;
    expect(conflict.reason, AnimeSyncConflictReason.remoteDeleted);
    expect(conflict.canDownload, isFalse);
    expect(server.puts, hasLength(1));
  });

  test('弱标签默认禁写，非法标签即使兼容也拒收', () async {
    await service().sync(local);
    server.etag = 'W/"weak"';
    await expectLater(
      service().sync(edited),
      throwsA(isA<AnimeWebDavException>().having((e) => e.code, '错误码', AnimeWebDavError.strongEtagRequired)),
    );
    server.etag = 'not-a-tag';
    await expectLater(
      service(compat: true).sync(edited),
      throwsA(isA<AnimeWebDavException>().having((e) => e.code, '错误码', AnimeWebDavError.invalidValidator)),
    );
    expect(server.puts, hasLength(1));
  });

  test('显式弱标签使用时间条件、写前摘要和写后逐字节校验', () async {
    server.weak = true;
    server.modified = HttpDate.format(DateTime.utc(2026));
    final dav = service(compat: true);
    final original = await dav.sync(local) as AnimeSyncSuccess;
    final reads = server.reads.length;
    final result = await dav.sync(edited, previous: original.checkpoint) as AnimeSyncSuccess;
    expect(server.puts.last.headers['if-unmodified-since'], server.modified);
    expect(server.puts.last.headers.containsKey('if-match'), isFalse);
    expect(server.reads.length - reads, 3);
    expect(result.checkpoint.snapshotSha256, crypto.sha256.convert(server.bytes!).toString());
    expect(server.requests.last.headers['if-match'], '"preview"');
  });

  test('同一弱标签基线并发推送只提交一份，后到者报告分叉', () async {
    server.weak = true;
    final initial = await service(compat: true).sync(local) as AnimeSyncSuccess;
    final results = await Future.wait([
      service(compat: true).sync(edited, previous: initial.checkpoint),
      service(compat: true).sync(_davSnapshot(10), previous: initial.checkpoint),
    ]);
    expect(results.first, isA<AnimeSyncSuccess>());
    expect((results.last as AnimeSyncConflict).reason, AnimeSyncConflictReason.diverged);
    expect(server.puts, hasLength(2));
    expect((await decode(server.bytes!)).toJson(), edited.toJson());
  });

  test('标签未变但写前密文漂移，立即停写', () async {
    server.weak = true;
    final dav = service(compat: true);
    final original = await dav.sync(local) as AnimeSyncSuccess;
    server.mutateOnRead = server.reads.length + 2;
    final conflict = await dav.sync(edited, previous: original.checkpoint) as AnimeSyncConflict;
    expect(conflict.remoteSnapshotSha256, isNot(original.checkpoint.snapshotSha256));
    expect(server.puts, hasLength(1));
  });

  test('弱标签云盘回读时密文不符，不能提交基线或清单', () async {
    server.weak = true;
    server.corruptUpload = true;
    final conflict = await service(compat: true).sync(local) as AnimeSyncConflict;
    expect(conflict.reason, AnimeSyncConflictReason.readBackFailed);
    expect(conflict.canConfirm, isFalse);
    expect(server.manifest, isNull);
    expect(server.puts, hasLength(1));
  });

  test('无标签兼容更新仍检查资源存在，412 也不去条件重发', () async {
    server.noTag = true;
    final dav = service(compat: true);
    final original = await dav.sync(local) as AnimeSyncSuccess;
    server.stale = true;
    expect(await dav.sync(edited, previous: original.checkpoint), isA<AnimeSyncConflict>());
    expect(server.puts.last.headers['if-match'], '*');
    expect(server.puts, hasLength(2));
  });

  test('强校验模式 PUT 缺标签，必须回读原文件', () async {
    server.noPutTag = true;
    final result = await service().sync(local) as AnimeSyncSuccess;
    expect(result.checkpoint.etag, '"v1"');
    expect(server.reads, hasLength(1));
  });

  test('写入后断线结果未知，不重发、不改清单', () async {
    server.loseReply = true;
    await expectLater(
      service().sync(local),
      throwsA(isA<AnimeWebDavException>().having((e) => e.code, '错误码', AnimeWebDavError.writeUnknown)),
    );
    expect(server.puts, hasLength(1));
    expect(server.manifest, isNull);
  });

  test('预览失败保留已确认的快照结果', () async {
    server.failManifest = true;
    final result = await service().sync(local) as AnimeSyncSuccess;
    expect(result.manifestWarning, isTrue);
    expect(result.checkpoint.etag, '"v1"');
    expect(server.puts, hasLength(1));
  });

  test('跨源 307 不跟随，认证头与正文不转交', () async {
    server.redirect = 307;
    await expectLater(
      service().sync(local),
      throwsA(isA<AnimeGatewayException>().having((e) => e.statusCode, 'HTTP', 307)),
    );
    expect(server.requests.single.url.host, 'dav.example.org');
    expect(server.requests.single.followRedirects, isFalse);
  });

  test('精确局域网同意只用于原地址，发每次请求前重查联网策略', () async {
    const config = AnimeWebDavConfig(
      endpointUrl: 'http://192.168.1.23:8080/data',
      lanConsentOrigin: 'http://192.168.1.23:8080',
    );
    var checks = 0;
    final dav = service(config: config, gate: () => ++checks == 1);
    await expectLater(
      dav.sync(local),
      throwsA(isA<AnimeGatewayException>().having((e) => e.code, '门禁', AnimeGatewayError.denied)),
    );
    expect(server.requests.single.url.origin, config.lanConsentOrigin);
    expect(server.puts, isEmpty);
  });

  test('等待门禁时关闭实例，迟到放行不发请求', () async {
    final waiting = Completer<void>();
    final allowed = Completer<bool>();
    final dav = service(
      gate: () {
        waiting.complete();
        return allowed.future;
      },
    );
    final pending = dav.sync(local);
    await waiting.future;
    dav.close();
    allowed.complete(true);
    await expectLater(
      pending,
      throwsA(isA<AnimeGatewayException>().having((e) => e.code, '门禁', AnimeGatewayError.cancelled)),
    );
    expect(server.requests, isEmpty);
  });
}

void _vaultTests() {
  const config = AnimeWebDavConfig(
    endpointUrl: 'https://sync.example.org/dav',
    username: 'test-user',
    password: 'synthetic-webdav',
  );
  const tracker = AnimeTrackerTokenRecord(
    accessToken: 'synthetic-pat',
    username: 'viewer-a',
    nickname: '账号甲',
    authMode: AnimeTrackerAuthMode.pat,
    linkedFromShared: true,
  );
  const other = AnimeTrackerTokenRecord(
    accessToken: 'synthetic-other',
    username: 'viewer-b',
    nickname: '账号乙',
    authMode: AnimeTrackerAuthMode.pat,
  );
  final pending = (
    stateHash: crypto.sha256.convert(ascii.encode('synthetic-state')).toString(),
    verifier: base64UrlNoPad(secureRandomBytes(32)),
    clientId: 'sample-client',
    expiresAt: DateTime.utc(2026, 12, 23, 16),
  );

  test('Android 关闭出错重置，iOS 使用独立的仅本机服务', () {
    for (final suffix in ['tracker', 'sync', 'keys']) {
      final file = suffix == 'tracker' ? 'anime_tracker_vault' : 'anime_sync_vault';
      final source = File('lib/local/$file.dart').readAsStringSync().replaceAll(RegExp(r'\s+'), '');
      final namespace = 'superxd_anime_$suffix';
      expect(source, contains("AndroidOptions(storageNamespace:'$namespace',resetOnError:false"));
      expect(
        source,
        contains("IOSOptions(accountName:'$namespace',accessibility:KeychainAccessibility.first_unlock_this_device"),
      );
    }
  });

  test('三个库各自读写和清除，凭据与密钥互不串用', () async {
    final accounts = MemoryAnimeTrackerVault();
    final credentials = MemoryAnimeSyncCredentialVault();
    final keys = MemoryAnimeSyncKeyVault();
    await accounts.save(tracker);
    await credentials.write(config);
    final key = await keys.generate();
    final account = (await accounts.read())!;
    expect(account.linkedFromShared, isTrue);
    expect(account.authMode, AnimeTrackerAuthMode.pat);
    expect(account.accessToken, tracker.accessToken);
    expect((await credentials.read())!.password, config.password);
    await credentials.deleteAll();
    expect(await credentials.read(), isNull);
    expect((await accounts.read())!.username, tracker.username);
    await accounts.remove();
    expect(await accounts.read(), isNull);
    expect((await keys.read())!.fingerprint, key.fingerprint);
    await keys.deleteKey();
    expect(await keys.read(), isNull);
  });

  test('OAuth 授权跨实例读取保留期限、刷新令牌与重新授权标记', () async {
    final values = <String, String>{};
    final expiresAt = DateTime.utc(2027, 1, 1);
    await MemoryAnimeTrackerVault(values: values).save(
      AnimeTrackerTokenRecord(
        accessToken: 'synthetic-access',
        username: tracker.username,
        nickname: tracker.nickname,
        authMode: AnimeTrackerAuthMode.oauthPkce,
        refreshToken: 'synthetic-refresh',
        clientId: 'sample-client',
        expiresAt: expiresAt,
        needsReauth: true,
      ),
    );
    final account = (await MemoryAnimeTrackerVault(values: values).read())!;
    expect(account.expiresAt, expiresAt);
    expect(account.refreshToken, 'synthetic-refresh');
    expect(account.clientId, 'sample-client');
    expect(account.needsReauth, isTrue);
  });

  test('不接受非法授权字段，保留先前有效账号', () async {
    final accounts = MemoryAnimeTrackerVault();
    await accounts.save(tracker);
    for (final record in [
      const AnimeTrackerTokenRecord(
        accessToken: 'a\nb',
        username: 'a',
        nickname: '甲',
        authMode: AnimeTrackerAuthMode.pat,
      ),
      const AnimeTrackerTokenRecord(
        accessToken: 'a',
        username: '../',
        nickname: '甲',
        authMode: AnimeTrackerAuthMode.pat,
      ),
      const AnimeTrackerTokenRecord(
        accessToken: 'a',
        username: 'a',
        nickname: '甲',
        authMode: AnimeTrackerAuthMode.oauthPkce,
      ),
      const AnimeTrackerTokenRecord(
        accessToken: 'a',
        username: 'a',
        nickname: '甲',
        authMode: AnimeTrackerAuthMode.pat,
        refreshToken: 'b',
      ),
    ]) {
      await expectLater(accounts.save(record), throwsFormatException);
    }
    expect((await accounts.read())!.accessToken, tracker.accessToken);
  });

  test('授权记录损坏时拒读拒写，错误不回显原文，仅显式清理可移除', () async {
    const damaged = '{"accessToken":"sensitive-body"';
    final values = {'record': damaged};
    final accounts = MemoryAnimeTrackerVault(values: values);
    await expectLater(
      accounts.read(),
      throwsA(isA<FormatException>().having((e) => e.toString(), 'message', isNot(contains('sensitive-body')))),
    );
    await expectLater(accounts.save(tracker), throwsFormatException);
    await expectLater(accounts.discardPending(), throwsFormatException);
    expect(values.values.single, damaged);
    await accounts.deleteAll();
    expect(values, isEmpty);
  });

  test('重启和并发取票仅成功一次，取票不影响现有授权', () async {
    final values = <String, String>{};
    final first = MemoryAnimeTrackerVault(values: values);
    final second = MemoryAnimeTrackerVault(values: values);
    await first.save(tracker);
    await first.savePending(pending);
    expect(values.values.single, isNot(contains('synthetic-state')));
    final result = await Future.wait([first.takePending(), second.takePending()]);
    expect(result.whereType<AnimeTrackerPendingAuth>().single, pending);
    expect(await first.takePending(), isNull);
    expect((await second.read())!.username, tracker.username);
  });

  test('系统按状态摘要原子取票，错配不写回且两个入口只能消费一次', () async {
    final values = <String, String>{};
    final first = MemoryAnimeTrackerVault(values: values);
    final second = MemoryAnimeTrackerVault(values: values);
    await first.savePending(pending);
    final previous = values.values.single;
    expect(await second.takePending(matchingStateHash: 'unrelated'), isNull);
    expect(values.values.single, previous);
    final result = await Future.wait([
      first.takePending(matchingStateHash: pending.stateHash),
      second.takePending(matchingStateHash: pending.stateHash),
    ]);
    expect(result.whereType<AnimeTrackerPendingAuth>().single, pending);
    expect(values, isEmpty);
  });

  test('损坏的 PKCE 待办拒绝使用也保留原记录', () async {
    final values = <String, String>{};
    final accounts = MemoryAnimeTrackerVault(values: values);
    await accounts.savePending(pending);
    final damaged = values.values.single.replaceFirst(pending.verifier, 'invalid');
    values['record'] = damaged;
    await expectLater(accounts.takePending(), throwsFormatException);
    await expectLater(accounts.savePending(pending), throwsFormatException);
    expect(values.values.single, damaged);
  });

  test('意向先写先得，过时回执不能清除，换绑前先核对', () async {
    final values = <String, String>{};
    final accounts = MemoryAnimeTrackerVault(values: values);
    await accounts.save(tracker);
    final result = await Future.wait([
      accounts.compareAndSetIntent(tracker.username, null, 'intent-a'),
      accounts.compareAndSetIntent(tracker.username, null, 'intent-b'),
    ]);
    expect(result, [true, false]);
    expect(await accounts.compareAndSetIntent(tracker.username, 'intent-b', null), isFalse);
    await expectLater(accounts.save(other), throwsStateError);
    await expectLater(accounts.readIntent(other.username), throwsStateError);
    expect(await MemoryAnimeTrackerVault(values: values).readIntent(tracker.username), 'intent-a');
    expect(await accounts.compareAndSetIntent(tracker.username, 'intent-a', null), isTrue);
    await accounts.save(other);
    expect(await accounts.readIntent(other.username), isNull);
  });

  test('按 UTF-8 字节限制意向，超限保持原件', () async {
    final accounts = MemoryAnimeTrackerVault();
    await accounts.save(tracker);
    await accounts.compareAndSetIntent(tracker.username, null, 'intent');
    await expectLater(accounts.compareAndSetIntent(tracker.username, 'intent', '番' * 12000), throwsFormatException);
    expect(await accounts.readIntent(tracker.username), 'intent');
  });

  test('刷新回执不覆盖切号、退出或更新的凭据', () async {
    final accounts = MemoryAnimeTrackerVault();
    const updated = AnimeTrackerTokenRecord(
      accessToken: 'synthetic-renewed',
      username: 'viewer-a',
      nickname: '账号甲',
      authMode: AnimeTrackerAuthMode.pat,
    );
    await accounts.save(tracker);
    expect(await accounts.replaceIfCurrent(tracker, other), isFalse);
    expect(await accounts.replaceIfCurrent(tracker, updated), isTrue);
    expect(await accounts.replaceIfCurrent(tracker, tracker), isFalse);
    await accounts.save(other);
    expect(await accounts.replaceIfCurrent(updated, tracker), isFalse);
    await accounts.remove();
    expect(await accounts.replaceIfCurrent(updated, tracker), isFalse);
    expect(await accounts.read(), isNull);
  });

  test('WebDAV 反代路径与局域网授权、弱校验选项完整往返', () async {
    const origin = 'http://192.168.1.7:8080';
    const lan = AnimeWebDavConfig(endpointUrl: '$origin/dav', lanConsentOrigin: origin, allowWeakEtag: true);
    final credentials = MemoryAnimeSyncCredentialVault();
    await credentials.write(lan);
    final saved = (await credentials.read())!;
    expect(saved.allowWeakEtag, isTrue);
    expect(saved.isLan, isTrue);
    expect(saved.lanConsentOrigin, origin);
    expect(saved.collectionUri.toString(), '$origin/dav/SuperXD/anime/');
    expect(config.isLan, isFalse);
    expect(config.allowWeakEtag, isFalse);
    expect(config.collectionUri.path, '/dav/SuperXD/anime/');
  });

  test('局域网按协议、地址、端口核对，明文域名与非局域网不能靠同意豁免', () {
    const origin = 'http://192.168.1.7:8080';
    for (final otherOrigin in [
      null,
      'https://192.168.1.7:8080',
      'http://192.168.1.6:8080',
      'http://192.168.1.7',
      '$origin/dav',
    ]) {
      expect(
        AnimeWebDavConfig(endpointUrl: '$origin/dav', lanConsentOrigin: otherOrigin).validate,
        throwsFormatException,
      );
    }
    for (final other in [
      'http://example.org',
      'http://nas.local',
      'http://127.0.0.1',
      'http://169.254.1.1',
      'http://8.8.8.8',
      'http://[fc00::1]',
      'http://[::1]',
    ]) {
      expect(AnimeWebDavConfig(endpointUrl: other, lanConsentOrigin: other).validate, throwsFormatException);
    }
    const ula = 'https://[fd00::1]:8443';
    expect(const AnimeWebDavConfig(endpointUrl: ula, lanConsentOrigin: ula).isLan, isTrue);
  });

  test('拒收地址歧义、路径穿越和非法 Basic 账号', () {
    for (final raw in [
      'https://user@sync.example.org',
      'https://@sync.example.org',
      'https://sync.example.org:65536',
      'https://sync.example.org:0',
      'https://127.1',
      'https://sync.example.org/a/../b',
      'https://sync.example.org/a/%2e%2e/b',
      'https://sync.example.org/a%2Fb',
      'https://sync.example.org/a%255Cb',
      'https://sync.example.org/a%00',
      'https://sync.example.org/x?token=demo',
      'https://sync.example.org/x#fragment',
    ]) {
      expect(AnimeWebDavConfig(endpointUrl: raw).validate, throwsFormatException, reason: raw);
    }
    for (final name in ['', ' ', 'name:bad', 'broken\n']) {
      expect(
        AnimeWebDavConfig(endpointUrl: config.endpointUrl, username: name, password: 'synthetic').validate,
        throwsFormatException,
      );
    }
  });

  test('WebDAV 凭据缺损或协议版本异常时拒绝覆盖', () async {
    final values = <String, String>{};
    final credentials = MemoryAnimeSyncCredentialVault(values: values);
    await credentials.write(config);
    final damaged = values.values.single.replaceFirst('"version":1', '"version":2');
    values['record'] = damaged;
    await expectLater(credentials.read(), throwsFormatException);
    await expectLater(credentials.write(config), throwsFormatException);
    expect(values.values.single, damaged);
  });

  test('并发首次生成只产生一把 256 位密钥，指纹和恢复码稳定', () async {
    final values = <String, String>{};
    final first = MemoryAnimeSyncKeyVault(values: values);
    final second = MemoryAnimeSyncKeyVault(values: values);
    final result = await Future.wait([first.generate(), second.generate()]);
    expect(result.first.key, hasLength(32));
    expect(result.first.fingerprint, matches(RegExp(r'^[a-f0-9]{16}$')));
    expect(result.first.recoveryCode, matches(RegExp(r'^SXDA(?:-[A-Za-z0-9_-]{4}){12}$')));
    expect(result.first.recoveryCode, result.last.recoveryCode);
    expect((await second.read())!.fingerprint, result.first.fingerprint);
    expect(values.values.single, isNot(contains(result.first.recoveryCode)));
  });

  test('密钥复制输入、禁止原地修改，恢复码保留数据内的连字符', () {
    final source = Uint8List.fromList(List.filled(32, 0xfb));
    final key = AnimeSyncKey.fromBytes(source, DateTime.utc(2026));
    source[0] = 0;
    expect(key.key.first, 0xfb);
    expect(() => key.key[0] = 0, throwsUnsupportedError);
    expect(key.recoveryCode, startsWith('SXDA--'));
    expect(AnimeSyncKey.parse(key.recoveryCode).key, orderedEquals(key.key));
    expect(() => AnimeSyncKey.fromBytes(Uint8List(31), DateTime.utc(2026)), throwsFormatException);
  });

  test('密钥与校验和任一位翻转均拒绝，拒收异域前缀和错位分隔', () {
    final code = AnimeSyncKey.fromBytes(Uint8List(32), DateTime.utc(2026)).recoveryCode;
    final raw = [for (var i = 5; i < code.length; i += 5) code.substring(i, i + 4)].join();
    final bytes = base64Url.decode(raw);
    expect(bytes, hasLength(36));
    for (var bit = 0; bit < 288; bit++) {
      final changed = Uint8List.fromList(bytes);
      changed[bit ~/ 8] ^= 1 << (bit % 8);
      final body = base64UrlNoPad(changed);
      final altered = 'SXDA${[for (var i = 0; i < body.length; i += 4) '-${body.substring(i, i + 4)}'].join()}';
      expect(() => AnimeSyncKey.parse(altered), throwsFormatException);
    }
    for (final invalid in [code.replaceFirst('SXDA-', 'SXDM-'), code.replaceRange(9, 10, '_'), ' $code', '$code=']) {
      expect(() => AnimeSyncKey.parse(invalid), throwsFormatException);
    }
  });

  test('恢复导入默认不覆盖当前密钥，确认替换后可轮换和销毁', () async {
    final keys = MemoryAnimeSyncKeyVault();
    final initial = AnimeSyncKey.generate();
    final imported = await keys.importRecoveryCode(initial.recoveryCode);
    expect(imported.key, orderedEquals(initial.key));
    final next = AnimeSyncKey.generate();
    await expectLater(keys.importRecoveryCode(next.recoveryCode), throwsStateError);
    await expectLater(keys.importRecoveryCode('broken', replaceExisting: true), throwsFormatException);
    expect((await keys.read())!.fingerprint, initial.fingerprint);
    await keys.importRecoveryCode(next.recoveryCode, replaceExisting: true);
    expect((await keys.read())!.fingerprint, next.fingerprint);
    final rotated = await keys.rotate();
    expect(rotated.key, isNot(orderedEquals(next.key)));
    expect((await keys.read())!.fingerprint, rotated.fingerprint);
    await keys.deleteKey();
    expect(await keys.read(), isNull);
    await expectLater(keys.rotate(), throwsStateError);
  });

  test('密钥指纹损坏时生成、轮换及确认替换均不能抹掉原件', () async {
    final values = <String, String>{};
    final keys = MemoryAnimeSyncKeyVault(values: values);
    final key = await keys.generate();
    final damaged = values.values.single.replaceFirst(key.fingerprint, 'invalid');
    values['record'] = damaged;
    await expectLater(keys.read(), throwsFormatException);
    await expectLater(keys.generate(), throwsFormatException);
    await expectLater(keys.rotate(), throwsFormatException);
    await expectLater(keys.importRecoveryCode(key.recoveryCode, replaceExisting: true), throwsFormatException);
    expect(values.values.single, damaged);
  });
}

class _TrackerStorage extends MapView<String, String> {
  _TrackerStorage() : super({});

  void Function()? onRead;
  @override
  String? operator [](Object? key) {
    onRead?.call();
    return super[key];
  }
}

void _bangumiTests() {
  final stamp = DateTime.utc(2026, 12, 23);
  final rejected = throwsA(isA<AnimeGatewayException>());
  final conflict = throwsA(isA<AnimeBangumiWriteConflict>());
  Matcher failure(AnimeGatewayError code) => throwsA(isA<AnimeGatewayException>().having((e) => e.code, 'code', code));
  http.Response reply(Object body) => http.Response.bytes(utf8.encode(jsonEncode(body)), 200);
  http.Response me() => reply({'username': 'viewer', 'nickname': '追番测试'});
  http.Response page(List<Object?> rows, {int? total}) => reply({'total': total ?? rows.length, 'data': rows});
  Map<String, Object> row(int id, int type) => {
    'subject_id': id,
    'subject_type': 2,
    'type': type,
    'updated_at': '2026-12-23T08:00:00+08:00',
    'private': true,
    'rate': 7,
    'comment': '好看',
    'tags': ['奇幻', '冒险'],
  };
  Map<String, Object> ep(int id, int type) => {
    'episode': {'id': id, 'subject_id': 77, 'ep': 1},
    'type': type,
  };
  AnimeSyncCollection item(int id, AnimeSyncStatus status, {int day = 0, int rate = 0}) => AnimeSyncCollection(
    subjectId: id,
    status: status,
    updatedAt: stamp.add(Duration(days: day)),
    rate: rate,
  );
  late MemoryAnimeTrackerVault vault;
  late DateTime now;
  late List<http.Request> requests;
  late String token;
  setUp(() async {
    requests = [];
    now = stamp;
    token = base64UrlNoPad(secureRandomBytes(24));
    vault = MemoryAnimeTrackerVault();
    await vault.save(
      AnimeTrackerTokenRecord(
        accessToken: token,
        username: 'viewer',
        nickname: '追番测试',
        authMode: AnimeTrackerAuthMode.pat,
      ),
    );
  });
  AnimeBangumiSync gateway(MockClientHandler respond, {AnimeBeforeRequest? guard}) {
    final sync = AnimeBangumiSync(
      vault: vault,
      now: () => now,
      onBeforeRequest: guard ?? () => true,
      client: MockClient((request) async {
        requests.add(request);
        expect(request.followRedirects, isFalse);
        expect(request.url.scheme, 'https');
        expect(request.headers['User-Agent'], startsWith('SuperXD/'));
        return respond(request);
      }),
    );
    addTearDown(sync.close);
    return sync;
  }

  Future<void> setOAuth({bool expired = true}) => vault.save(
    AnimeTrackerTokenRecord(
      username: 'viewer',
      nickname: '追番测试',
      accessToken: token,
      refreshToken: 'fake-refresh',
      clientId: 'demo-id',
      expiresAt: expired ? stamp : stamp.add(const Duration(hours: 1)),
      authMode: AnimeTrackerAuthMode.oauthPkce,
    ),
  );
  Uri callback(Uri auth) => AnimeBangumiSync.redirectUri.replace(
    queryParameters: {'code': 'sample-code', 'state': auth.queryParameters['state']!},
  );

  test('PAT 仅在 /me 通过后保存，并标记显式联合来源', () async {
    await vault.remove();
    final sync = gateway((request) async => me());
    final result = await sync.connectPat(token, linkedFromShared: true);
    expect(requests.single.url.toString(), 'https://api.bgm.tv/v0/me');
    expect(requests.single.method, 'GET');
    expect(requests.single.headers['Authorization'], 'Bearer $token');
    expect(result.nickname, '追番测试');
    expect(result.authMode, AnimeTrackerAuthMode.pat);
    expect(result.linkedFromShared, isTrue);
    expect((await vault.read())?.accessToken, token);
    expect(result.toString(), isNot(contains(token)));
  });
  test('错误 PAT 不覆盖有效授权，且不追随重定向', () async {
    final sync = gateway((_) async => http.Response('', 302, headers: {'location': 'https://other.example/'}));
    await expectLater(sync.connectPat('bad-token'), rejected);
    expect((await vault.read())?.accessToken, token);
    expect(requests, hasLength(1));
  });
  test('PAT 拒绝控制字符和令牌回显', () async {
    final sync = gateway((_) async => reply({'username': 'viewer', 'nickname': token}));
    await expectLater(sync.connectPat('invalid\nvalue'), rejected);
    await expectLater(sync.connectPat(token), failure(AnimeGatewayError.invalidResponse));
    expect(requests, hasLength(1));
  });
  test('PKCE S256 跨实例完成，挑战绑定 verifier，授权码只能换票一次', () async {
    final auth = await gateway((_) async => fail('发起授权不应直接换票')).beginOAuth(clientId: 'demo-id');
    expect(auth.host, 'bgm.tv');
    expect(auth.path, '/oauth/authorize');
    expect(auth.queryParameters['code_challenge_method'], 'S256');
    final sync = gateway(
      (r) async => r.method == 'POST'
          ? reply({'access_token': token, 'refresh_token': 'fake-refresh', 'expires_in': 3600, 'token_type': 'Bearer'})
          : me(),
    );
    final result = await sync.completeOAuth(callback(auth));
    expect(result.authMode, AnimeTrackerAuthMode.oauthPkce);
    expect(result.expiresAt, stamp.add(const Duration(hours: 1)));
    expect(requests.first.url.toString(), 'https://bgm.tv/oauth/access_token');
    expect(requests.first.headers['Authorization'], isNull);
    final form = requests.first.bodyFields;
    expect(form.keys, unorderedEquals(['grant_type', 'client_id', 'redirect_uri', 'code', 'code_verifier']));
    expect(form['grant_type'], 'authorization_code');
    expect(form['code'], 'sample-code');
    expect(form['redirect_uri'], auth.queryParameters['redirect_uri']);
    expect(
      base64UrlNoPad(crypto.sha256.convert(ascii.encode(form['code_verifier']!)).bytes),
      auth.queryParameters['code_challenge'],
    );
    expect((await vault.read())?.refreshToken, 'fake-refresh');
    await expectLater(sync.completeOAuth(callback(auth)), rejected);
    expect(requests, hasLength(2));
  });
  test('系统回调迟到不消耗重新授权，当前回调只可兑换一次', () async {
    final sync = gateway((r) async => r.method == 'POST' ? reply({'access_token': 'new-token'}) : me());
    final old = callback(await sync.beginOAuth(clientId: 'first'));
    final current = callback(await sync.beginOAuth(clientId: 'second'));
    Future<bool> accept(Uri uri) => sync.completeSystemOAuth(uri, AnimeOAuthAttempt(() => true));
    expect(await accept(old), isFalse);
    expect(await accept(Uri.parse('$current&state=duplicate')), isFalse);
    expect(requests, isEmpty);
    expect(await Future.wait([accept(current), accept(current)]), [true, false]);
    expect(requests.map((r) => r.url.path), ['/oauth/access_token', '/v0/me']);
    expect(requests.first.bodyFields['client_id'], 'second');
    expect((await vault.read())?.accessToken, 'new-token');
  });
  test('系统回调匹配过期待办后不能倒拨时钟重放', () async {
    final sync = gateway((_) async => fail('过期待办不能换票'));
    final uri = callback(await sync.beginOAuth(clientId: 'demo-id'));
    now = now.add(const Duration(minutes: 10));
    await expectLater(sync.completeSystemOAuth(uri, AnimeOAuthAttempt(() => true)), rejected);
    now = stamp;
    expect(await sync.completeSystemOAuth(uri, AnimeOAuthAttempt(() => true)), isFalse);
    expect(requests, isEmpty);
  });
  for (final path in ['/oauth/access_token', '/v0/me']) {
    test('自动授权等待 $path 时撤销灰度，停止后续请求且不覆盖已有凭据', () async {
      final received = Completer<void>();
      final response = Completer<void>();
      final sync = gateway((r) async {
        if (r.url.path == path) {
          received.complete();
          await response.future;
        }
        return r.method == 'POST' ? reply({'access_token': 'new-token'}) : me();
      });
      final uri = callback(await sync.beginOAuth(clientId: 'demo-id'));
      var enabled = true;
      final attempt = AnimeOAuthAttempt(() => enabled);
      final current = sync.captureSession();
      final done = expectLater(sync.completeSystemOAuth(uri, attempt), failure(AnimeGatewayError.cancelled));
      await received.future;
      enabled = false;
      if (path == '/oauth/access_token') {
        attempt.cancel();
        enabled = true;
      }
      response.complete();
      await done;
      expect(requests.map((r) => r.url.path), ['/oauth/access_token', if (path == '/v0/me') path]);
      expect((await vault.read())?.accessToken, token);
      expect(await vault.takePending(), isNull);
      expect(current(), isTrue);
    });
  }
  test('自动授权验证等待联网许可时灰度到期不再发出请求', () async {
    var enabled = true;
    final sync = gateway(
      (r) async => reply({'access_token': 'new-token'}),
      guard: () async {
        if (requests.isNotEmpty) enabled = false;
        return true;
      },
    );
    final uri = callback(await sync.beginOAuth(clientId: 'demo-id'));
    await expectLater(sync.completeSystemOAuth(uri, AnimeOAuthAttempt(() => enabled)), failure(AnimeGatewayError.cancelled));
    expect(requests.single.url.path, '/oauth/access_token');
    expect((await vault.read())?.accessToken, token);
  });
  test('自动授权提交锁内回读期间灰度到期，保留原账号', () async {
    final previous = (await vault.read())!;
    final storage = _TrackerStorage();
    vault = MemoryAnimeTrackerVault(values: storage);
    await vault.save(previous);
    var enabled = true;
    final sync = gateway((r) async {
      if (r.method == 'POST') return reply({'access_token': 'new-token'});
      storage.onRead = () => enabled = false;
      return me();
    });
    final uri = callback(await sync.beginOAuth(clientId: 'demo-id'));
    await expectLater(sync.completeSystemOAuth(uri, AnimeOAuthAttempt(() => enabled)), failure(AnimeGatewayError.cancelled));
    expect(enabled, isFalse);
    expect(requests.map((r) => r.url.path), ['/oauth/access_token', '/v0/me']);
    expect((await vault.read())?.accessToken, token);
  });
  for (final mode in ['过期', '伪造状态', '重复参数', '其它回调', '签发方不符', '倒拨时间']) {
    test('PKCE $mode 在校验前已消费', () async {
      final sync = gateway((_) async => me());
      final uri = callback(await sync.beginOAuth(clientId: 'demo-id'));
      if (mode == '过期') now = now.add(const Duration(minutes: 10));
      if (mode == '倒拨时间') now = now.subtract(const Duration(seconds: 1));
      final bad = switch (mode) {
        '伪造状态' => uri.replace(query: 'code=demo&state=evil'),
        '重复参数' => Uri.parse('$uri&code=other'),
        '其它回调' => uri.replace(scheme: 'superxd-manga'),
        '签发方不符' => Uri.parse('$uri&iss=other'),
        _ => uri,
      };
      await expectLater(sync.completeOAuth(bad), rejected);
      now = stamp;
      await expectLater(sync.completeOAuth(uri), rejected);
      expect(requests, isEmpty);
    });
  }
  test('并发请求共享单次刷新，验证账号后统一使用新令牌', () async {
    await setOAuth();
    final sync = gateway((r) async {
      if (r.method == 'POST') return reply({'access_token': 'fresh-access', 'expires_in': 7200});
      if (r.url.path == '/v0/me') return me();
      return page([]);
    });
    await Future.wait([sync.pullCollections(), sync.pullEpisodes(77)]);
    expect(requests.where((r) => r.method == 'POST'), hasLength(1));
    expect(requests.first.bodyFields['grant_type'], 'refresh_token');
    expect(requests.skip(1).map((r) => r.headers['Authorization']), everyElement('Bearer fresh-access'));
    expect((await vault.read())?.refreshToken, 'fake-refresh');
    expect(requests, hasLength(4));
  });
  test('明确 401 至多刷新重放一次', () async {
    await setOAuth(expired: false);
    final sync = gateway((r) async {
      if (r.method == 'POST') return reply({'access_token': 'fresh-access'});
      if (r.url.path == '/v0/me') return me();
      return http.Response('', 401);
    });
    await expectLater(sync.pullCollections(), rejected);
    expect(requests.map((r) => r.method), ['GET', 'POST', 'GET', 'GET']);
  });
  test('令牌刷新换错账号时阻止落盘并要求重新授权', () async {
    await setOAuth();
    final sync = gateway(
      (r) async => r.method == 'POST' ? reply({'access_token': 'fresh-access'}) : reply({'username': 'other'}),
    );
    await expectLater(sync.pullCollections(), rejected);
    expect((await vault.read())?.needsReauth, isTrue);
    expect((await vault.read())?.accessToken, token);
    await expectLater(sync.pullCollections(), rejected);
    expect(requests, hasLength(2));
  });
  test('429 冷却期间不重复访问上游，冷却结束可手动再试', () async {
    final sync = gateway(
      (r) async => requests.length == 1 ? http.Response('', 429, headers: {'retry-after': '5'}) : page([]),
    );
    await expectLater(sync.pullCollections(), failure(AnimeGatewayError.rateLimited));
    await expectLater(sync.pullEpisodes(77), failure(AnimeGatewayError.rateLimited));
    expect(requests, hasLength(1));
    now = now.add(const Duration(seconds: 6));
    expect(await sync.pullCollections(), isEmpty);
  });
  test('每页独立查询联网门禁，禁止后续页时不返回半份数据', () async {
    var checks = 0;
    final sync = gateway((_) async => page([row(1, 3)], total: 2), guard: () async => ++checks == 1);
    await expectLater(sync.pullCollections(), failure(AnimeGatewayError.denied));
    expect(checks, 2);
    expect(requests, hasLength(1));
  });
  test('仅本机时拒绝授权、验证与读取', () async {
    final sync = gateway((_) async => me(), guard: () => false);
    for (final operation in <Future<Object> Function()>[
      () => sync.beginOAuth(clientId: 'demo-id'),
      () => sync.connectPat(token),
      sync.pullCollections,
    ]) {
      await expectLater(operation(), failure(AnimeGatewayError.denied));
    }
    expect(requests, isEmpty);
  });
  test('收藏每页 50 条，保留五态、评分、短评、标签与偏移时间', () async {
    final elapsed = Stopwatch()..start();
    final times = <Duration>[];
    final sync = gateway((r) async {
      times.add(elapsed.elapsed);
      final offset = int.parse(r.url.queryParameters['offset']!);
      return page([for (var i = offset; i < offset + 50 && i < 51; i++) row(i + 1, i % 5 + 1)], total: 51);
    });
    final list = await sync.pullCollections();
    expect(requests.first.url.path, '/v0/users/viewer/collections');
    expect(requests.first.url.queryParameters, {'subject_type': '2', 'limit': '50', 'offset': '0'});
    expect(requests.last.url.queryParameters['offset'], '50');
    expect(times.last - times.first, greaterThanOrEqualTo(const Duration(milliseconds: 200)));
    expect(list, hasLength(51));
    expect(list.take(5).map((r) => r.status), [
      AnimeSyncStatus.wish,
      AnimeSyncStatus.watched,
      AnimeSyncStatus.watching,
      AnimeSyncStatus.onHold,
      AnimeSyncStatus.dropped,
    ]);
    final first = list.first;
    expect(first.updatedAt, stamp);
    expect(first.tags, ['奇幻', '冒险']);
    expect(first.comment, '好看');
    expect(first.rate, 7);
  });
  test('越界日期、非法时间和缺少时区的更新不能参与合并', () async {
    for (final invalid in ['2026-11-31T00:00:00Z', '2026-11-30T24:30:00Z', '2026-11-30T13:30:00']) {
      final sync = gateway(
        (_) async => page([
          {...row(7, 3), 'updated_at': invalid},
        ]),
      );
      await expectLater(sync.pullCollections(), failure(AnimeGatewayError.invalidResponse));
    }
  });
  test('重复编号、非动画条目与空截断页均拒收', () async {
    for (final rows in [
      [row(1, 3), row(1, 2)],
      [
        {...row(1, 3), 'subject_type': 1},
      ],
      <Map<String, Object>>[],
    ]) {
      final sync = gateway((r) async => page(rows, total: 2));
      await expectLater(sync.pullCollections(), failure(AnimeGatewayError.invalidResponse));
    }
  });
  for (final strategy in AnimeCollectionStrategy.values) {
    test('双向收藏按 $strategy 列出冲突明细与本机待推送项', () {
      final report = AnimeCollectionMergeReport.merge(
        local: [
          item(5, AnimeSyncStatus.onHold),
          item(4, AnimeSyncStatus.dropped),
          item(1, AnimeSyncStatus.watching),
          item(2, AnimeSyncStatus.wish, day: 2),
        ],
        remote: [
          item(3, AnimeSyncStatus.watched),
          item(1, AnimeSyncStatus.dropped, day: 1),
          item(2, AnimeSyncStatus.onHold),
          item(5, AnimeSyncStatus.onHold),
        ],
        strategy: strategy,
      );
      expect(report.merged.map((r) => r.subjectId), [1, 2, 3, 4, 5]);
      expect(report.conflicts.map((c) => c.merged.subjectId), [1, 2]);
      expect(report.pendingPush.map((r) => r.subjectId), switch (strategy) {
        AnimeCollectionStrategy.localFirst => [1, 2, 4],
        AnimeCollectionStrategy.remoteFirst => [4],
        AnimeCollectionStrategy.newestFirst => [2, 4],
      });
      expect(report.changes.last.decision, AnimeCollectionDecision.unchanged);
      expect(
        report.merged.first.status,
        strategy == AnimeCollectionStrategy.localFirst ? AnimeSyncStatus.watching : AnimeSyncStatus.dropped,
      );
    });
  }
  test('按层合并仅接受远端评分，不改本机追番状态', () {
    final report = AnimeCollectionMergeReport.merge(
      local: [item(77, AnimeSyncStatus.watched, rate: 8)],
      remote: [item(77, AnimeSyncStatus.dropped, rate: 3)],
      strategy: AnimeCollectionStrategy.remoteFirst,
      layer: AnimeCollectionLayer.review,
    );
    expect(report.merged.single.status, AnimeSyncStatus.watched);
    expect(report.merged.single.rate, 3);
  });
  test('按报告推送评价保留远端追番状态，不能提交非待办条目', () async {
    final sync = gateway((r) async {
      if (r.method == 'POST') return http.Response('', 204);
      if (r.url.hasQuery) return page([row(77, 3)]);
      return reply(row(77, 3));
    });
    final plan = await sync.planCollections(
      [item(77, AnimeSyncStatus.watched, rate: 9)],
      strategy: AnimeCollectionStrategy.localFirst,
      layer: AnimeCollectionLayer.review,
    );
    await expectLater(sync.pushPlanned(plan, 66), conflict);
    await expectLater(sync.pushPlanned(plan, 77), conflict);
    expect(await sync.pendingWrite(), isNull);
    expect(
      await sync.pushPlanned(plan, plan.pendingPush.single.subjectId, confirmedReview: plan.changes.single.remote),
      AnimeBangumiWriteResult.applied,
    );
    expect(requests.map((r) => r.method), ['GET', 'GET', 'GET', 'POST']);
    final body = jsonDecode(requests.last.body) as Map<String, Object?>;
    expect(body['type'], 3);
    expect(body['rate'], 9);
  });
  test('预览之后发生远端编辑或重新授权，旧报告无法覆盖', () async {
    final sync = gateway((r) async {
      if (r.url.path == '/v0/me') return me();
      return r.url.hasQuery ? page([row(77, 3)]) : reply(row(77, 4));
    });
    final plan = await sync.planCollections([
      item(77, AnimeSyncStatus.watched),
    ], strategy: AnimeCollectionStrategy.localFirst);
    await expectLater(sync.pushPlanned(plan, 77), conflict);
    expect(await sync.pendingWrite(), isNull);
    await sync.connectPat(token);
    await expectLater(sync.pushPlanned(plan, 77), conflict);
    expect(requests.map((r) => r.method), ['GET', 'GET', 'GET']);
  });
  test('收藏 POST 不写分集数，保留既有私密设置', () async {
    final sync = gateway((r) async => r.method == 'GET' ? reply(row(77, 1)) : http.Response('', 204));
    final draft = AnimeSyncCollection(
      subjectId: 77,
      status: AnimeSyncStatus.watching,
      updatedAt: stamp,
      rate: 10,
      comment: '又一季',
      tags: ['原创'],
    );
    final before = await sync.currentCollection(77);
    await expectLater(sync.pushCollection(draft, layer: AnimeCollectionLayer.all), conflict);
    expect(
      await sync.pushCollection(draft, layer: AnimeCollectionLayer.all, confirmedReview: before),
      AnimeBangumiWriteResult.applied,
    );
    expect(requests.last.method, 'POST');
    expect(requests.last.url.path, '/v0/users/-/collections/77');
    expect(jsonDecode(requests.last.body), {
      'type': 3,
      'rate': 10,
      'comment': '又一季',
      'tags': ['原创'],
      'private': true,
    });
    expect(await vault.readIntent('viewer'), isNull);
  });
  test('仅状态变动保留远端评分短评和标签', () async {
    final sync = gateway((r) async => r.method == 'GET' ? reply(row(77, 3)) : http.Response('', 204));
    await sync.pushCollection(item(77, AnimeSyncStatus.watched), layer: AnimeCollectionLayer.status);
    expect(jsonDecode(requests.last.body), {
      'type': 2,
      'rate': 7,
      'comment': '好看',
      'tags': ['奇幻', '冒险'],
      'private': true,
    });
  });
  test('收藏新建短评按 Unicode 码点限长，超限不截断推送', () async {
    final sync = gateway((r) async => r.method == 'GET' ? http.Response('', 404) : http.Response('', 204));
    AnimeSyncCollection draft({int rate = 0, String text = '', List<String> tags = const []}) => AnimeSyncCollection(
      subjectId: 77,
      status: AnimeSyncStatus.wish,
      updatedAt: stamp,
      rate: rate,
      comment: text,
      tags: tags,
    );
    for (final bad in [
      () => draft(rate: 11),
      () => draft(rate: -1),
      () => draft(text: '😀' * 381),
      () => draft(tags: ['太' * 11]),
      () => draft(tags: List.filled(11, '词')),
    ]) {
      expect(bad, throwsFormatException);
    }
    await sync.pushCollection(draft(text: '😀' * 380, tags: ['词' * 10]), layer: AnimeCollectionLayer.all);
    expect(requests.last.method, 'POST');
    expect((jsonDecode(requests.last.body) as Map<String, Object?>)['comment'], '😀' * 380);
  });
  test('分集分页以 episode.id 为准，同一集序号不合并', () async {
    final sync = gateway(
      (r) async => r.url.queryParameters['offset'] == '0'
          ? page([for (int i = 0; i < 100; i++) ep(501 + i, i % 4)], total: 101)
          : page([
              {'episode_id': 908, 'type': 2},
            ], total: 101),
    );
    final episodes = await sync.pullEpisodes(77);
    expect(requests.last.url.path, '/v0/users/-/collections/77/episodes');
    expect(requests.last.url.queryParameters, {'limit': '100', 'offset': '100'});
    expect(episodes.take(4).map((e) => e.status), AnimeBangumiEpisodeStatus.values);
    expect(episodes.last.bangumiEpisodeId, 908);
    expect(episodes.last.subjectId, 77);
  });
  test('错误条目、分集 ID 矛盾、状态越界或仅有第几集时拒收', () async {
    for (final invalid in [
      {...ep(303, 2), 'subject_id': 66},
      {...ep(303, 1), 'episode_id': 1},
      ep(303, 4),
      {'ep': 3, 'type': 2},
    ]) {
      final sync = gateway((_) async => page([invalid]));
      await expectLater(sync.pullEpisodes(77), failure(AnimeGatewayError.invalidResponse));
    }
  });
  test('批量 PATCH 仅推进未看和想看，不覆盖已看与抛弃', () async {
    final sync = gateway(
      (r) async => r.method == 'GET' ? page([ep(501, 0), ep(517, 1), ep(604, 2), ep(799, 3)]) : http.Response('', 204),
    );
    await sync.pushEpisodes(77, [501, 517, 604, 799, 501]);
    expect(requests.last.method, 'PATCH');
    expect(requests.last.url.path, '/v0/users/-/collections/77/episodes');
    expect(jsonDecode(requests.last.body), {
      'episode_id': [501, 517],
      'type': 2,
    });
  });
  test('PUT 单集使用真实编号，只有明确手动改状态才允许回退', () async {
    final sync = gateway((r) async => r.method == 'GET' ? page([ep(601, 2)]) : http.Response('', 204));
    await expectLater(sync.pushEpisode(77, 601, status: AnimeBangumiEpisodeStatus.unwatched), rejected);
    expect(requests, isEmpty);
    await sync.pushEpisode(77, 601, status: AnimeBangumiEpisodeStatus.unwatched, action: AnimeEpisodeAction.manual);
    expect(requests.last.method, 'PUT');
    expect(requests.last.url.path, '/v0/users/-/collections/-/episodes/601');
    expect(jsonDecode(requests.last.body), {'type': 0});
  });
  test('重看零请求，不使用集序号替代真实编号', () async {
    final sync = gateway((r) async => page([ep(601, 2)]));
    expect(await sync.pushEpisode(77, 601, action: AnimeEpisodeAction.rewatch), AnimeBangumiWriteResult.skipped);
    expect(requests, isEmpty);
    await expectLater(sync.pushEpisode(77, 1), failure(AnimeGatewayError.invalidInput));
    expect(requests.single.method, 'GET');
  });
  test('写前已持久化，响应丢失后跨实例回读已生效，不重复 PUT', () async {
    String? saved;
    final first = gateway((r) async {
      if (r.method == 'GET') return page([ep(601, 0)]);
      saved = await vault.readIntent('viewer');
      throw TimeoutException('模拟上游已处理');
    });
    await expectLater(first.pushEpisode(77, 601), failure(AnimeGatewayError.timeout));
    expect(saved, isNotNull);
    expect(saved, isNot(contains(token)));
    await expectLater(first.pushCollection(item(77, AnimeSyncStatus.wish)), conflict);
    final second = gateway((_) async => page([ep(601, 2)]));
    expect(await second.retryPending(), AnimeBangumiWriteResult.alreadyApplied);
    expect(requests.map((r) => r.method), ['GET', 'PUT', 'GET']);
    expect(await second.retryPending(), AnimeBangumiWriteResult.nothingPending);
  });
  test('分集部分成功只补写漏掉的 ID，回读有冲突时不重放', () async {
    final first = gateway((r) async => r.method == 'GET' ? page([ep(661, 0), ep(662, 1)]) : http.Response('', 503));
    await expectLater(first.pushEpisodes(77, [661, 662]), rejected);
    final blocked = gateway((r) async => page([ep(661, 2), ep(662, 3)]));
    await expectLater(blocked.retryPending(), conflict);
    final second = gateway((r) async => r.method == 'GET' ? page([ep(661, 2), ep(662, 1)]) : http.Response('', 204));
    expect(await second.retryPending(), AnimeBangumiWriteResult.applied);
    expect(requests.last.method, 'PATCH');
    expect(jsonDecode(requests.last.body), {
      'type': 2,
      'episode_id': [662],
    });
    expect(await vault.readIntent('viewer'), isNull);
  });
  test('收藏失败保留意向，明确未生效后才重交', () async {
    final first = gateway((r) async => r.method == 'GET' ? reply(row(77, 1)) : reply({'error': 'failed'}));
    await expectLater(
      first.pushCollection(item(77, AnimeSyncStatus.watching)),
      failure(AnimeGatewayError.invalidResponse),
    );
    final second = gateway((r) async => r.method == 'GET' ? reply(row(77, 1)) : http.Response('', 204));
    expect(await second.retryPending(), AnimeBangumiWriteResult.applied);
    expect(requests.map((r) => r.method), ['GET', 'POST', 'GET', 'POST']);
    expect(await vault.readIntent('viewer'), isNull);
  });
}

void _snapshotTests() {
  final now = DateTime.utc(2026, 12, 23, 5, 4, 3, 2, 1);
  final later = now.add(const Duration(milliseconds: 1));

  AnimeSyncCollection collection(int id, {String comment = '合成短评', DateTime? at, List<String> tags = const ['合成']}) =>
      AnimeSyncCollection(
        subjectId: id,
        status: AnimeSyncStatus.watching,
        updatedAt: at ?? now,
        comment: comment,
        rate: 9,
        tags: tags,
        isPrivate: true,
      );

  AnimeSyncProgress progress({
    String episode = 'ep:main:1',
    int position = 35770,
    bool completed = false,
    DateTime? at,
  }) => AnimeSyncProgress(
    subjectId: 'bgm:42',
    episodeId: episode,
    updatedAt: at ?? now,
    positionMs: position,
    durationMs: 72000,
    cutDurationMs: 72000,
    completed: completed,
    bangumiEpisodeId: 901,
  );

  AnimeSyncSegment segment(String cut) => AnimeSyncSegment(
    subjectId: 'bgm:42',
    seasonId: 's1',
    cutKey: cut,
    updatedAt: now,
    opStartMs: 0,
    opEndMs: 5000,
    edStartMs: 62000,
    edEndMs: 71500,
    userCalibrated: true,
  );

  AnimeSyncShield shield({bool deleted = false, DateTime? at}) =>
      AnimeSyncShield(ruleId: 'shield-1', pattern: '已删除的文本', updatedAt: at ?? now, deleted: deleted);

  AnimeSyncSnapshot sample() => AnimeSyncSnapshot(
    collections: [collection(42)],
    progress: [progress()],
    segments: [segment('bd'), segment('tv')],
    danmaku: [
      AnimeSyncDanmaku(
        subjectId: 'bgm:42',
        episodeId: 'ep:main:1',
        danmakuId: 'dd:9',
        updatedAt: now,
        provider: 'danDan',
        offsetMs: -1300,
      ),
    ],
    shields: [
      shield(deleted: true),
      AnimeSyncShield(ruleId: 'shield-2', pattern: '预告[0-9]', regex: true, updatedAt: now),
    ],
    preferences: [
      AnimeSyncPreference(name: 'danmakuOpacity', value: 0.66, updatedAt: now),
      AnimeSyncPreference(name: 'followLayout', value: 'grid', updatedAt: now),
    ],
    pendingRules: [
      AnimePendingRule(ruleId: 'sample', name: '合成规则', kind: 'sxdAnime', version: '1.0.0', updatedAt: now),
    ],
  );

  test('所有分区经 SXDW1 往返，保留真实集号、毫秒、负偏移和分剪辑校准', () async {
    final original = sample();
    final key = AnimeSyncKey.generate();
    final encoded = await AnimeWebDavCodec.encode(original, key: key, remotePath: _davPath);
    final restored = await AnimeWebDavCodec.decode(encoded, key: key, remotePath: _davPath);
    expect(restored.toJson(), original.toJson());
    expect(restored.collections.single.isPrivate, isTrue);
    expect(restored.progress.single.bangumiEpisodeId, 901);
    expect(restored.progress.single.updatedAt, now);
    expect(restored.progress.single.positionMs, 35770);
    expect(restored.segments.map((s) => s.cutKey), ['bd', 'tv']);
    expect(restored.segments.first.opStartMs, 0);
    expect(restored.danmaku.single.offsetMs, -1300);
    expect(restored.preferences.first.value, 0.66);
    expect(restored.shields.last.regex, isTrue);
    expect(
      restored.pendingRules.single.toJson().keys,
      unorderedEquals(['ruleId', 'name', 'kind', 'version', 'updatedAt']),
    );
  });

  AnimeSyncTombstone removedFollow(String id, DateTime at) =>
      AnimeSyncTombstone(kind: AnimeSyncTombstone.follow, subjectId: id, updatedAt: at);

  AnimeSyncTombstone removedEpisode(String id, DateTime at) => AnimeSyncTombstone(
    kind: AnimeSyncTombstone.history,
    subjectId: 'bgm:42',
    episodeId: id,
    updatedAt: at,
  );

  test('追番与单集删除优先于同刻旧值，较新修改允许恢复，预览四项互斥', () {
    final left = AnimeSyncSnapshot(
      collections: [collection(42), collection(43)],
      progress: [progress()],
      tombstones: [removedFollow('local:one', now), removedEpisode('ep:main:2', now)],
    );
    final right = AnimeSyncSnapshot(
      collections: [collection(43, at: later, comment: '更新'), collection(44)],
      localFollows: [
        AnimeSyncLocalFollow(subjectId: 'local:one', title: '合成番名', status: AnimeSyncStatus.watching, updatedAt: later),
      ],
      progress: [progress(episode: 'ep:main:2', at: later)],
      tombstones: [removedFollow('bgm:42', now), removedEpisode('ep:main:1', later)],
    );
    final merged = left.merge(right);
    expect(merged.collections.map((item) => item.subjectId), [43, 44]);
    expect(merged.localFollows.single.subjectId, 'local:one');
    expect(merged.progress.single.episodeId, 'ep:main:2');
    expect(merged.tombstones, hasLength(2));
    expect(merged.changesFrom(left), (added: 1, updated: 1, deleted: 2, resurrected: 2));
    expect(merged.changesFrom(right), (added: 0, updated: 0, deleted: 0, resurrected: 0));
    expect(merged.merge(left).toJson(), merged.toJson());
    expect(right.merge(left).toJson(), merged.toJson());
    final removed = merged.merge(AnimeSyncSnapshot(tombstones: [removedFollow('local:one', later)]));
    expect(removed.localFollows, isEmpty);
    expect(removed.merge(right).localFollows, isEmpty);
  });

  test('旧快照缺元数据的 bgm 追番与另一端真实收藏按同一身份更新，保留较新的评价', () {
    for (final time in [now.subtract(const Duration(seconds: 1)), later]) {
      final placeholder = AnimeSyncSnapshot(localFollows: [
        AnimeSyncLocalFollow(
          subjectId: 'bgm:42', title: 'bgm:42', status: AnimeSyncStatus.wish, updatedAt: time, comment: '旧库评价',
        ),
      ]);
      final catalog = AnimeSyncSnapshot(collections: [collection(42)]);
      final merged = placeholder.merge(catalog);
      expect(merged.collections.single.subjectId, 42);
      expect(merged.collections.single.comment, time == later ? '旧库评价' : '合成短评');
      expect(merged.collections.single.isPrivate, isTrue);
      expect(merged.localFollows, isEmpty);
      expect(merged.changesFrom(placeholder), (added: 0, updated: 1, deleted: 0, resurrected: 0));
      expect(catalog.merge(placeholder).toJson(), merged.toJson());
    }
  });

  test('全清水位取最新且保留之后的新进度和单删，跨 SXDW1 与初版快照合并不复活', () async {
    final newer = later.add(const Duration(microseconds: 1));
    final left = AnimeSyncSnapshot(
      tombstones: [
        AnimeSyncTombstone(kind: AnimeSyncTombstone.clearHistory, updatedAt: now),
        removedEpisode('ep:main:5', later),
      ],
      progress: [progress(at: later), progress(episode: 'ep:main:2', at: newer)],
    );
    final right = AnimeSyncSnapshot(tombstones: [
      AnimeSyncTombstone(kind: AnimeSyncTombstone.clearHistory, updatedAt: later),
      removedEpisode('ep:main:3', newer),
      removedFollow('bgm:42', now),
    ]);
    final merged = left.merge(right);
    expect(merged.historyClearedAt, later);
    expect(merged.tombstones, hasLength(3));
    expect(merged.progress.single.episodeId, 'ep:main:2');
    final key = AnimeSyncKey.generate();
    final legacy = AnimeSyncSnapshot(collections: [collection(42)], progress: [progress()]);
    expect(legacy.toJson(), isNot(contains('tombstones')));
    expect(legacy.toJson()['version'], 1);
    final old = await AnimeWebDavCodec.decode(
      await _davEnvelope(key, utf8.encode(jsonEncode(legacy))),
      key: key,
      remotePath: _davPath,
    );
    final restored = await AnimeLocalBackup.decode(await AnimeLocalBackup.encode(merged, key), key);
    expect(restored.toJson(), merged.toJson());
    expect(old.merge(restored).toJson(), merged.toJson());
  });

  test('删除后另端拉取已看，更新的同步时间不能使已删除的真实播放复活', () {
    final synced = later.add(const Duration(days: 1));
    final stale = AnimeSyncSnapshot(progress: [
      AnimeSyncProgress(
        subjectId: 'bgm:42', episodeId: 'ep:main:1',
        updatedAt: synced, lastPlayedAt: now, syncedAt: synced,
        positionMs: 123, durationMs: 234, completed: true,
      ),
    ]);
    for (final deletion in [
      removedEpisode('ep:main:1', later),
      AnimeSyncTombstone(kind: AnimeSyncTombstone.clearHistory, updatedAt: later),
    ]) {
      final left = AnimeSyncSnapshot(tombstones: [deletion]);
      final merged = left.merge(stale);
      expect(merged.progress, isEmpty);
      expect(stale.merge(left).toJson(), merged.toJson());
      expect(merged.tombstones.single.kind, deletion.kind);
      final played = AnimeSyncSnapshot(progress: [
        progress(at: later.add(const Duration(hours: 1))),
      ]);
      expect(merged.merge(played).progress.single.positionMs, 35770);
    }
  });

  test('墓碑仅接收合法编号与时间，同键重复、同时生效、缺失分区或私有字段整批拒收', () {
    final item = removedFollow('bgm:42', now);
    expect(() => removedFollow('https://example.org', now), throwsFormatException);
    expect(() => removedEpisode('Bearer fixture', now), throwsFormatException);
    expect(() => AnimeSyncTombstone(kind: 'plugin', updatedAt: now), throwsFormatException);
    expect(() => AnimeSyncSnapshot(tombstones: [item, item]), throwsFormatException);
    expect(() => AnimeSyncSnapshot(collections: [collection(42)], tombstones: [item]), throwsFormatException);
    final data = AnimeSyncSnapshot(tombstones: [item]).toJson();
    expect(() => AnimeSyncSnapshot.fromJson({...data}..remove('tombstones')), throwsFormatException);
    expect(() => AnimeSyncSnapshot.fromJson({...data, 'version': 1}), throwsFormatException);
    expect(
      () => AnimeSyncSnapshot.fromJson({...data, 'tombstones': [{...item.toJson(), 'token': 'fixture'}]}),
      throwsFormatException,
    );
  });

  test('先仲裁再回收最旧单删，清空水位永不占用单删额度', () {
    final left = AnimeSyncSnapshot(
      tombstones: [
        AnimeSyncTombstone(kind: AnimeSyncTombstone.clearHistory, updatedAt: now),
        for (var i = 0; i < AnimeSyncTombstone.limit; i++) removedFollow('local:$i', later),
      ],
      collections: [collection(42)],
    );
    final right = AnimeSyncSnapshot(tombstones: [removedFollow('bgm:42', now)]);
    final merged = left.merge(right);
    expect(merged.collections, isEmpty);
    expect(merged.tombstones, hasLength(AnimeSyncTombstone.limit + 1));
    expect(merged.historyClearedAt, now);
    expect(merged.tombstones.any((item) => item.subjectId == 'bgm:42'), isFalse);
    expect(merged.toJson(), right.merge(left).toJson());
  });
  test('手动添加的追番独立合并，不伪造 Bangumi 编号或泄漏本地标题', () async {
    AnimeSyncSnapshot local(AnimeSyncStatus status, DateTime time) => AnimeSyncSnapshot(
      localFollows: [
        AnimeSyncLocalFollow(
          subjectId: 'local:sample-1',
          title: '测试用番名',
          status: status,
          rate: 10,
          comment: '短评',
          tags: ['短片'],
          updatedAt: time,
        ),
      ],
    );
    final snapshot = local(AnimeSyncStatus.wish, now).merge(local(AnimeSyncStatus.onHold, later));
    final key = AnimeSyncKey.generate();
    final sealed = await AnimeWebDavCodec.encode(snapshot, key: key, remotePath: _davPath);
    expect(utf8.decode(sealed, allowMalformed: true), isNot(contains('测试用番名')));
    final restored = await AnimeWebDavCodec.decode(sealed, key: key, remotePath: _davPath);
    expect(restored.collections, isEmpty);
    expect(restored.localFollows.single.subjectId, 'local:sample-1');
    expect(restored.localFollows.single.status, AnimeSyncStatus.onHold);
    expect(restored.localFollows.single.tags, ['短片']);
    expect(restored.toJson(), snapshot.toJson());
  });

  test('初版快照的纯远端已看没有播放时间，往返保持原字段集合', () {
    final original = AnimeSyncSnapshot(progress: [progress(position: 0, completed: true)]).toJson();
    final fields = (original['progress'] as List<Object?>).single as Map<String, Object?>;
    expect(fields.keys, isNot(contains('syncedAt')));
    expect(fields.keys, isNot(contains('lastPlayedAt')));
    final restored = AnimeSyncSnapshot.fromJson(original);
    expect(restored.progress.single.lastPlayedAt, isNull);
    expect(restored.progress.single.syncedAt, now);
    expect(restored.toJson(), original);
  });

  test('播放与已看同步时间相同也能往返，不丢播放时间', () {
    final first = AnimeSyncSnapshot(progress: [progress()]);
    final second = AnimeSyncSnapshot(progress: [progress(position: 0, completed: true)]);
    final merged = first.merge(second);
    final copy = AnimeSyncSnapshot.fromJson(merged.toJson());
    expect(copy.toJson(), merged.toJson());
    final item = copy.progress.single;
    expect((item.lastPlayedAt, item.syncedAt, item.playbackCompleted, item.completed), (now, now, false, true));
  });

  test('相同本机集号对应不同真实编号或季号时，合并预览拒绝拼接播放轴', () {
    AnimeSyncSnapshot episode(String season, int id) => AnimeSyncSnapshot(progress: [
      AnimeSyncProgress(
        subjectId: 'bgm:42', episodeId: 'ep:main:1', seasonId: season, updatedAt: now,
        positionMs: 1, durationMs: 20, bangumiEpisodeId: id,
      ),
    ]);
    final left = episode('s2', 901);
    expect(() => left.merge(episode('s3', 901)), throwsFormatException);
    expect(() => left.merge(episode('s2', 902)), throwsFormatException);
  });

  test('远端已看晚于真实播放时独立合并，较新播放轴的未完播与剪辑仍保留', () {
    final synced = later.add(const Duration(minutes: 1));
    final first = AnimeSyncSnapshot(progress: [progress(at: later)]);
    for (final previous in [null, now]) {
      final second = AnimeSyncSnapshot(progress: [
        AnimeSyncProgress(
          subjectId: 'bgm:42', episodeId: 'ep:main:1', updatedAt: synced, syncedAt: synced,
          lastPlayedAt: previous, positionMs: previous == null ? 0 : 5000,
          completed: true, durationMs: 36000, bangumiEpisodeId: 901,
        ),
      ]);
      final merged = first.merge(second);
      final entry = merged.progress.single;
      expect((entry.lastPlayedAt, entry.positionMs, entry.cutDurationMs), (later, 35770, 72000));
      expect((entry.syncedAt, entry.updatedAt, entry.completed, entry.playbackCompleted), (synced, synced, true, false));
      expect(merged.toJson(), second.merge(first).toJson());
      expect(merged.toJson(), merged.merge(second).toJson());
      expect(merged.toJson(), AnimeSyncSnapshot.fromJson(merged.toJson()).toJson());
    }
  });

  test('同一剧集取新时间，主动重看保留新播放位置，不丢其他集', () {
    final left = AnimeSyncSnapshot(
      progress: [
        progress(position: 72000, completed: true),
        progress(episode: 'sp:1'),
      ],
    );
    final right = AnimeSyncSnapshot(progress: [progress(position: 5, at: later)]);
    final merged = left.merge(right);
    expect(merged.progress, hasLength(2));
    expect(merged.progress.first.positionMs, 5);
    expect(merged.progress.first.completed, isFalse);
    expect(merged.toJson(), right.merge(left).toJson());
    expect(merged.toJson(), merged.merge(right).toJson());
  });

  test('毫秒相同时完播优先，分剪辑和分偏好合并', () {
    final a = AnimeSyncSnapshot(
      progress: [progress(completed: true, position: 70000)],
      segments: [segment('bd')],
      preferences: [AnimeSyncPreference(name: 'skipMode', value: 'ask', updatedAt: now)],
    );
    final b = AnimeSyncSnapshot(
      progress: [progress(position: 71000)],
      segments: [segment('tv')],
      preferences: [AnimeSyncPreference(name: 'followSort', value: 'title', updatedAt: now)],
    );
    expect(a.merge(b).progress.single.completed, isTrue);
    expect(a.merge(b).segments.length, 2);
    expect(a.merge(b).preferences.length, 2);
    expect(jsonEncode(a.merge(b)), jsonEncode(b.merge(a)));
  });

  test('屏蔽词删除在等时与旧副本回流时均优先，墓碑抹去原词', () {
    final before = AnimeSyncSnapshot(shields: [shield()]);
    for (final time in [now, later]) {
      final removed = AnimeSyncSnapshot(shields: [shield(at: time, deleted: true)]);
      final merged = before.merge(removed);
      expect(merged.shields.single.deleted, isTrue);
      expect(merged.shields.single.enabled, isFalse);
      expect(jsonEncode(merged), isNot(contains('已删除的文本')));
      expect(merged.merge(before).toJson(), removed.toJson());
    }
  });

  test('新建同号屏蔽词只有在时间更新时才覆盖墓碑', () {
    final a = AnimeSyncSnapshot(shields: [shield(at: later)]);
    final b = AnimeSyncSnapshot(shields: [shield(deleted: true)]);
    expect(b.merge(a).shields.single.deleted, isFalse);
    expect(a.merge(b).shields.single.updatedAt, later);
  });

  test('列表顺序和标签快照不可回改，同一内容具有稳定编码', () {
    final tags = ['短篇'];
    final rows = [collection(2, tags: tags), collection(1)];
    final snapshot = AnimeSyncSnapshot(collections: rows);
    final encoded = jsonEncode(snapshot);
    expect(encoded, jsonEncode(AnimeSyncSnapshot(collections: rows.reversed.toList())));
    tags.clear();
    rows.clear();
    expect(jsonEncode(snapshot), encoded);
    expect(() => snapshot.collections.clear(), throwsUnsupportedError);
    expect(() => snapshot.collections.last.tags.clear(), throwsUnsupportedError);
  });

  test('解码前限制容器与层数，短评中的括号、转义引号和逗号不占结构预算', () {
    final text = jsonEncode({'comment': '"[,\\}],' * 30000});
    expect(decodeAnimeSyncJson(text)['comment'], jsonDecode(text)['comment']);
    expect(() => decodeAnimeSyncJson('{"a":[[[[0]]]]}', snapshot: true), throwsFormatException);
    expect(() => decodeAnimeSyncJson('{"a":[${'{},' * 33000}{}]}'), throwsFormatException);
    expect(() => decodeAnimeSyncJson('{"a":[${'0,' * 140000}0]}'), throwsFormatException);
  });
  test('拒收重复键、溢出数据、非法时间及缺失分区', () {
    expect(() => AnimeSyncSnapshot(progress: [progress(), progress()]), throwsFormatException);
    expect(() => progress(position: 72001), throwsFormatException);
    expect(() => AnimeSyncSnapshot.fromJson(sample().toJson()..remove('shields')), throwsFormatException);
    final row = sample().toJson();
    ((row['progress'] as List<Object?>).single as Map<String, Object?>)['updatedAt'] = '2026-11-31T00:00:00.000Z';
    expect(() => AnimeSyncSnapshot.fromJson(row), throwsFormatException);
    expect(
      () => AnimeSyncSnapshot.fromJson({...sample().toJson(), 'collections': List<Object?>.filled(100001, null)}),
      throwsFormatException,
    );
  });
  test('恢复拒收脚本、地址、授权、启用标记与新增凭据分区', () {
    for (final key in ['permissions', 'script', 'repoUrl', 'enabled', 'trust', 'cookie', 'token', 'password']) {
      final data = sample().toJson();
      ((data['pendingRules'] as List<Object?>).single as Map<String, Object?>)[key] = '合成';
      expect(() => AnimeSyncSnapshot.fromJson(data), throwsFormatException, reason: key);
      expect(() => AnimeSyncSnapshot.fromJson(sample().toJson()..[key] = '合成'), throwsFormatException);
    }
  });

  test('短评、映射与标识符不透传访问凭据、临时媒体或设备路径', () {
    for (final value in [
      'https://video.example.org/watch?signature=fixture',
      'file:///private/tmp/clip.mp4',
      'content://media/1',
      '/storage/emulated/0/clip',
      'Bearer fixture',
      'Set-Cookie: fixture',
      'accessToken=fixture',
      'password:fixture',
      '合成.m3u8',
      'token%3Afixture',
      'access_token%3Dfixture',
      'session=fixture',
      'eyJhbGciOiJIUzI1NiJ9.eyJ0ZXN0IjoxfQ.fixture',
      'SXDA-XXXX-XXXX',
    ]) {
      expect(
        () => AnimeSyncSnapshot(collections: [collection(1, comment: value)]),
        throwsFormatException,
        reason: value,
      );
      expect(() => progress(episode: value), throwsFormatException, reason: value);
    }
  });

  test('偏好白名单拒绝联网操作、设备授权及嵌套字段', () {
    for (final name in ['autoUpdate', 'incognito', 'danmakuEnabled', 'storageUri', 'cookies', 'headers']) {
      expect(() => AnimeSyncPreference(name: name, value: true, updatedAt: now), throwsFormatException);
    }
    for (final value in [
      double.nan,
      double.infinity,
      -1,
      0,
      1.2,
      {'token': '合成'},
    ]) {
      expect(() => AnimeSyncPreference(name: 'danmakuOpacity', value: value, updatedAt: now), throwsFormatException);
    }
  });

  test('拒绝不可运行的正则与反向校准片段', () {
    expect(() => AnimeSyncShield(ruleId: 'bad', regex: true, pattern: '(a+)+', updatedAt: now), throwsFormatException);
    expect(
      () => AnimeSyncSegment(subjectId: 'id', seasonId: 's1', cutKey: 'tv', updatedAt: now, opStartMs: 7, opEndMs: 3),
      throwsFormatException,
    );
  });
}

void _bgmEdgeTests() {
  final now = DateTime.utc(2026, 12, 23);
  final local = AnimeSyncCollection(
    subjectId: 77,
    status: AnimeSyncStatus.wish,
    rate: 4,
    updatedAt: now,
    isPrivate: false,
  );
  final remote = AnimeSyncCollection(
    subjectId: 77,
    status: AnimeSyncStatus.watching,
    rate: 8,
    comment: '合成短评',
    tags: ['治愈'],
    updatedAt: now.add(const Duration(hours: 2)),
    isPrivate: true,
  );
  final rejected = throwsA(isA<AnimeGatewayException>());
  late MemoryAnimeTrackerVault vault;
  setUp(() async {
    vault = MemoryAnimeTrackerVault();
    await vault.save(
      AnimeTrackerTokenRecord(
        accessToken: base64UrlNoPad(secureRandomBytes(32)),
        username: 'viewer',
        nickname: '账号甲',
        authMode: AnimeTrackerAuthMode.pat,
      ),
    );
  });

  AnimeBangumiSync gateway(MockClientHandler respond, {AnimeBeforeRequest? guard}) {
    final sync = AnimeBangumiSync(vault: vault, client: MockClient(respond), onBeforeRequest: guard ?? () => true);
    addTearDown(sync.close);
    return sync;
  }

  test('仅拉状态不夹带评价，只同步评价不创建追番', () {
    AnimeCollectionMergeReport report(AnimeCollectionLayer layer) => AnimeCollectionMergeReport.merge(
      local: [],
      remote: [remote],
      strategy: AnimeCollectionStrategy.remoteFirst,
      layer: layer,
    );
    final value = report(AnimeCollectionLayer.status).merged.single;
    expect(value.rate, 0);
    expect(value.status, remote.status);
    expect(value.isPrivate, isTrue);
    expect(value.comment, isEmpty);
    expect(value.tags, isEmpty);
    expect(report(AnimeCollectionLayer.review).merged, isEmpty);
  });
  test('未选中的本机评价不被远端追番时间覆盖', () {
    final value = AnimeCollectionMergeReport.merge(
      local: [local],
      remote: [remote],
      strategy: AnimeCollectionStrategy.newestFirst,
      layer: AnimeCollectionLayer.status,
    ).merged.single;
    expect(value.rate, 4);
    expect(value.updatedAt, local.updatedAt);
    expect(value.status, remote.status);
  });
  test('过时的本机公开标记不能把私密收藏改为公开', () async {
    Map<String, Object?>? sent;
    final sync = gateway((r) async {
      if (r.method == 'GET') {
        return http.Response(
          jsonEncode({
            'subject_id': 77,
            'type': 3,
            'private': true,
            'rate': 0,
            'comment': '',
            'tags': <String>[],
            'updated_at': now.toIso8601String(),
          }),
          200,
        );
      }
      sent = jsonDecode(r.body) as Map<String, Object?>;
      return http.Response('', 204);
    });
    await sync.pushCollection(local);
    expect(sent?['private'], isTrue);
  });
  test('202 不清账，旧确认不能丢弃后续同一集的新意向', () async {
    final sync = gateway(
      (r) async =>
          r.method == 'GET' ? http.Response('{"data":[{"episode_id":805,"type":0}]}', 200) : http.Response('', 202),
    );
    await expectLater(sync.pushEpisode(77, 805), rejected);
    final first = (await sync.pendingWrite())!;
    expect(first.episodeIds, [805]);
    expect(first.episodeStatus, AnimeBangumiEpisodeStatus.watched);
    await sync.discardPending(first);
    expect(await sync.pendingWrite(), isNull);
    await expectLater(sync.pushEpisode(77, 805), rejected);
    await expectLater(sync.discardPending(first), throwsA(isA<AnimeBangumiWriteConflict>()));
    expect((await sync.pendingWrite())?.episodeIds, [805]);
  });
  test('异步门禁等待时解除授权，不转发旧令牌', () async {
    final allowed = Completer<bool>();
    final started = Completer<void>();
    var sent = false;
    final sync = gateway(
      (r) async {
        sent = true;
        return http.Response('{"data":[]}', 200);
      },
      guard: () {
        started.complete();
        return allowed.future;
      },
    );
    final read = expectLater(sync.pullCollections(), rejected);
    await started.future;
    await sync.disconnect();
    allowed.complete(true);
    await read;
    expect(sent, isFalse);
    expect(await vault.read(), isNull);
  });
}

void _bgmRaceTests() {
  final now = DateTime.utc(2026, 12, 23);
  final draft = AnimeSyncCollection(subjectId: 77, status: AnimeSyncStatus.watching, updatedAt: now);
  final record = <String, Object>{
    'subject_id': 77,
    'type': 3,
    'private': true,
    'updated_at': now.toIso8601String(),
    'rate': 0,
    'comment': '',
    'tags': <String>[],
  };
  late MemoryAnimeTrackerVault vault;
  final rejected = throwsA(isA<AnimeGatewayException>());
  late List<String> calls;
  setUp(() async {
    calls = [];
    vault = MemoryAnimeTrackerVault();
    await vault.save(
      AnimeTrackerTokenRecord(
        accessToken: base64UrlNoPad(secureRandomBytes(32)),
        username: 'viewer',
        nickname: '账号甲',
        authMode: AnimeTrackerAuthMode.pat,
      ),
    );
  });
  AnimeBangumiSync gateway(MockClientHandler respond, {AnimeBeforeRequest? guard}) {
    final sync = AnimeBangumiSync(
      vault: vault,
      client: MockClient((request) async {
        calls.add(request.method);
        return respond(request);
      }),
      onBeforeRequest: guard ?? () => true,
    );
    addTearDown(sync.close);
    return sync;
  }

  test('另一实例在 PUT 门禁时解绑，放行后旧请求不能出站', () async {
    final permit = Completer<bool>();
    final ready = Completer<void>();
    final a = gateway(
      (r) async => http.Response('{"data":[{"episode_id":421,"type":0}]}', 200),
      guard: () {
        if (calls.isEmpty) return true;
        ready.complete();
        return permit.future;
      },
    );
    final b = gateway((r) async => fail('解除授权不得联网'));
    final work = expectLater(a.pushEpisode(77, 421), rejected);
    await ready.future;
    await b.disconnect();
    permit.complete(true);
    await work;
    expect(calls, ['GET']);
    expect(await vault.read(), isNull);
  });
  test('跨实例解绑后迟到的收藏回执不能交回界面', () async {
    final ready = Completer<void>();
    final response = Completer<http.Response>();
    final a = gateway((_) {
      ready.complete();
      return response.future;
    });
    final b = gateway((r) async => fail('解除授权不得联网'));
    final work = expectLater(a.pullCollections(), rejected);
    await ready.future;
    await b.disconnect();
    response.complete(
      http.Response(
        jsonEncode({
          'data': [record],
        }),
        200,
      ),
    );
    await work;
    expect(calls, ['GET']);
  });
  test('刷新请求仍在等待门禁时另一实例解绑，不发送刷新凭据', () async {
    final ready = Completer<void>();
    final permit = Completer<bool>();
    await vault.save(
      AnimeTrackerTokenRecord(
        accessToken: base64UrlNoPad(secureRandomBytes(32)),
        username: 'viewer',
        nickname: '账号甲',
        authMode: AnimeTrackerAuthMode.oauthPkce,
        clientId: 'demo-id',
        expiresAt: DateTime.utc(1970),
        refreshToken: base64UrlNoPad(secureRandomBytes(32)),
      ),
    );
    final a = gateway(
      (r) async => http.Response('', 401),
      guard: () {
        ready.complete();
        return permit.future;
      },
    );
    final b = gateway((r) async => fail('解除授权不得联网'));
    final work = expectLater(a.pullCollections(), rejected);
    await ready.future;
    await b.disconnect();
    permit.complete(true);
    await work;
    expect(calls, isEmpty);
    expect(await vault.read(), isNull);
  });
  test('单独推状态时任一评价字段缺失都拒绝覆盖', () async {
    for (final field in ['rate', 'comment', 'tags']) {
      final partial = {...record, 'type': 2}..remove(field);
      final sync = gateway((_) async => http.Response(jsonEncode(partial), 200));
      await expectLater(sync.pushCollection(draft, layer: AnimeCollectionLayer.status), rejected);
    }
    expect(calls, ['GET', 'GET', 'GET']);
    expect(await vault.readIntent('viewer'), isNull);
  });
  for (final ack in ['{"code":400}', '{"success":false}']) {
    test('HTTP 200 中 $ack 不能清账，重试时缺字段也须保留待办', () async {
      final sync = gateway((r) async => r.method == 'GET' ? http.Response('', 404) : http.Response(ack, 200));
      await expectLater(sync.pushCollection(draft), rejected);
      expect((await sync.pendingWrite())?.collection?.isPrivate, isTrue);
      final partial = {...record}..remove('rate');
      final second = gateway((_) async => http.Response(jsonEncode(partial), 200));
      await expectLater(second.retryPending(), rejected);
      expect(await vault.readIntent('viewer'), isNotNull);
      final third = gateway((_) async => http.Response(jsonEncode(record), 200));
      expect(await third.retryPending(), AnimeBangumiWriteResult.alreadyApplied);
      expect(calls, ['GET', 'POST', 'GET', 'GET']);
    });
  }
  test('短评与标签 JSON 转义后的令牌回显也不能进入合并数据', () async {
    await vault.save(
      const AnimeTrackerTokenRecord(
        accessToken: 'fake-a',
        username: 'viewer',
        nickname: '账号甲',
        authMode: AnimeTrackerAuthMode.oauthPkce,
        clientId: 'demo-id',
        refreshToken: 'fake-r',
      ),
    );
    for (final payload in [
      {'comment': 'fake-a'},
      {
        'tags': ['fake-r'],
      },
    ]) {
      final body = jsonEncode({
        'data': [
          {...record, ...payload},
        ],
      }).replaceAll('fake-', r'\u0066ake-');
      final sync = gateway((_) async => http.Response(body, 200));
      await expectLater(sync.pullCollections(), rejected);
    }
  });
}
