import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

import 'package:superxd/domain/anime_sync_models.dart';
import 'package:superxd/gateway/anime/anime_webdav_sync.dart' as engine;
import 'package:superxd/local/anime_sync_vault.dart';
import 'package:superxd/theme/campus_progress_ring.dart';
import 'package:superxd/theme/campus_smart_reach.dart';
import 'package:superxd/toolbox/cinema/anime/anime_detail_port.dart';
import 'package:superxd/toolbox/cinema/anime/anime_service.dart';
import 'package:superxd/toolbox/cinema/anime/anime_sync_webdav.dart';
import 'package:superxd/toolbox/cinema/anime/anime_sync_webdav_port.dart';

import 'anime_ui_support.dart';
import 'text_fit_support.dart';

const _endpoint = 'https://dav.example.org/files/';
const _fingerprint = '0123456789abcdef';
final _candidate = 'SXDA${'-TEST' * 12}';

class _Dav extends FakeAnimeWorkspace implements AnimeWebDavPort {
  String fingerprint = _fingerprint;
  String endpoint = _endpoint;
  int saves = 0;
  String? savedPassword;
  String? lanOrigin;
  bool weakEtag = false;
  bool syncAllowed = true;
  int requests = 0;
  bool canDownload = true;
  AnimeWebDavStatus? status;
  AnimeSyncTitleException? titleError;
  Completer<void>? gate;
  final busy = <bool>[];
  final resolved = <AnimeWebDavChoice>[];
  final imported = <(String, String)>[];
  AnimeWebDavConflict? changed;
  AnimeSyncMergePreview? preview;
  int skippedFollows = 0;

  @override
  Future<AnimeWebDavProfile> readWebDavProfile() async => AnimeWebDavProfile(
    endpointUrl: endpoint,
    username: 'fixture',
    keyFingerprint: fingerprint,
    allowWeakEtag: weakEtag,
    lanConsentOrigin: lanOrigin,
    syncAllowed: syncAllowed,
  );

  @override
  Future<void> saveWebDavConfig({
    required String endpointUrl,
    required String username,
    required String? password,
    required bool allowWeakEtag,
    required String? lanConsentOrigin,
  }) async {
    saves++;
    endpoint = endpointUrl;
    savedPassword = password;
    weakEtag = allowWeakEtag;
    lanOrigin = lanConsentOrigin;
  }

  @override
  Future<void> forgetWebDavConfig() async {
    endpoint = '';
    weakEtag = false;
    lanOrigin = null;
  }

  @override
  Future<AnimeWebDavResult> syncWebDav() async {
    requests++;
    await gate?.future;
    if (titleError case final error?) throw error;
    if (status case final value?) return AnimeWebDavReport(value);
    return AnimeWebDavConflict(
      canDownload: canDownload,
      preview: preview,
      skippedFollows: skippedFollows,
      reason: canDownload ? AnimeWebDavReason.diverged : AnimeWebDavReason.remoteDeleted,
      resolve: (choice) async {
        resolved.add(choice);
        if (changed case final latest?) return latest;
        return AnimeWebDavReport(switch (choice) {
          AnimeWebDavChoice.merge => AnimeWebDavStatus.merged,
          AnimeWebDavChoice.useLocal => AnimeWebDavStatus.uploaded,
          AnimeWebDavChoice.useRemote => AnimeWebDavStatus.downloaded,
        });
      },
    );
  }

  @override
  Future<String> generateWebDavCode() async => _candidate;

  @override
  Future<void> importWebDavCode(String code, {required String expectedFingerprint}) async {
    imported.add((code, expectedFingerprint));
    fingerprint = 'fedcba9876543210';
  }
}

class _RestoredDav extends _Dav implements AnimeDetailPort {
  final cursors = <String>[];
  final pending = [AnimePendingRule(ruleId: 'demo', kind: 'sxdAnime', name: '合成规则', updatedAt: DateTime.utc(2026))];
  int reads = 0;

  @override
  Future<AnimeSubjectHydration> hydrateMissingSubjects({
    String after = '',
    int limit = 24,
    Future<void>? cancel,
  }) async {
    cursors.add(after);
    return (updated: 1, failed: <String>[], failure: null, nextCursor: after.isEmpty ? 'bgm:42' : null);
  }

  @override
  Future<List<AnimePendingRule>> listPendingRestoredRules({int offset = 0, int limit = 100}) async {
    reads++;
    return pending;
  }

  @override
  Future<void> dismissPendingRestoredRule(AnimePendingRule rule) async => pending.remove(rule);
}

/// 同一会话原样交回引擎冲突，内存快照和检查点代替设备存储。
class _EngineDav extends _Dav {
  _EngineDav(this.sync, this.snapshot);

  final engine.AnimeWebDavSync sync;
  AnimeSyncSnapshot snapshot;
  engine.AnimeSyncCheckpoint? checkpoint;

  @override
  Future<AnimeWebDavResult> syncWebDav() async => _wrap(await sync.sync(snapshot, previous: checkpoint));

  AnimeWebDavResult _wrap(engine.AnimeSyncResult result) {
    if (result is engine.AnimeSyncSuccess) {
      snapshot = result.snapshot;
      checkpoint = result.checkpoint;
      return AnimeWebDavReport(
        AnimeWebDavStatus.values.byName(result.status.name),
        manifestWarning: result.manifestWarning,
      );
    }
    final conflict = result as engine.AnimeSyncConflict;
    if (!conflict.canConfirm) return const AnimeWebDavReport(AnimeWebDavStatus.writeUnknown);
    return AnimeWebDavConflict(
      reason: AnimeWebDavReason.values.byName(conflict.reason.name),
      canDownload: conflict.canDownload,
      resolve: (choice) async => _wrap(await sync.sync(
        snapshot,
        previous: checkpoint,
        confirmedConflict: conflict,
        resolution: engine.AnimeSyncResolution.values.byName(choice.name),
      )),
    );
  }
}

class _VaultDav extends _Dav {
  final keys = MemoryAnimeSyncKeyVault();

  @override
  Future<AnimeWebDavProfile> readWebDavProfile() async => AnimeWebDavProfile(
    endpointUrl: _endpoint,
    keyFingerprint: (await keys.read())?.fingerprint ?? '',
  );

  @override
  Future<String> generateWebDavCode() async => AnimeSyncKey.generate().recoveryCode;

  @override
  Future<void> importWebDavCode(String code, {required String expectedFingerprint}) async {
    final current = await keys.read();
    if (expectedFingerprint != (current?.fingerprint ?? '')) throw StateError('已更换密钥');
    await keys.importRecoveryCode(code, replaceExisting: current != null);
  }
}

Future<void> _awaitEngine(WidgetTester tester, String text) async {
  // SXDW1 在工作 isolate 中运行，等待真实消息并继续驱动组件的帧。
  for (var i = 0; i < 500 && find.text(text).evaluate().isEmpty; i++) {
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 10)));
    await tester.pump(const Duration(milliseconds: 16));
  }
  expect(find.text(text), findsOneWidget);
  await tester.pumpAndSettle();
}

Future<void> _open(WidgetTester tester, _Dav dav) async {
  final service = AnimeService(workspace: dav);
  addTearDown(service.dispose);
  await animePump(tester, Scaffold(body: AnimeWebDavPanel(service: service, onBusy: dav.busy.add)), height: 760);
  expect(dav.busy, isEmpty);
}

Future<void> _tap(WidgetTester tester, String label) async {
  final button = find.text(label);
  await Scrollable.ensureVisible(tester.element(button), alignment: .5);
  await tester.pumpAndSettle();
  await tester.tap(button);
  await tester.pumpAndSettle();
}

Finder _field(String label) => find.byWidgetPredicate((w) => w is TextField && w.decoration?.labelText == label);

void _checkLayout(WidgetTester tester) {
  expect(tester.takeException(), isNull);
  expect(scanTexts(tester).where((issue) => issue.kind.contains('clip')), isEmpty);
}

void main() => webdavTests();

void webdavTests() {
  testWidgets('恢复后补齐资料仅手动发起，待审摘要可核对后忽略', (tester) async {
    final dav = _RestoredDav();
    await _open(tester, dav);
    expect(dav.cursors, isEmpty);
    expect(dav.reads, 0);
    await _tap(tester, '补齐番剧资料');
    await _tap(tester, '继续补齐');
    expect(dav.cursors, ['', 'bgm:42']);
    await _tap(tester, '待审规则');
    expect(find.text('合成规则'), findsOneWidget);
    await tester.tap(find.byTooltip('忽略规则'));
    await tester.pumpAndSettle();
    expect(dav.pending, hasLength(1));
    await _tap(tester, '确认忽略');
    expect(dav.pending, isEmpty);
    expect(dav.requests, 0);
    _checkLayout(tester);
  });
  testWidgets('WebDAV 同步遇旧番单坏标题时提示追番检索词', (tester) async {
    final dav = _Dav()..titleError = AnimeSyncTitleException('local:shared:1a2b3c4d${'e' * 40}');
    await _open(tester, dav);
    await _tap(tester, '立即同步');
    expect(find.textContaining('追番中搜索「1a2b3c4d」'), findsOneWidget);
    expect(find.textContaining('核对网络'), findsNothing);
    _checkLayout(tester);
  });

  testWidgets('WebDAV 真密钥库按确认安装 SXDA 恢复码，拒绝校验失败的替换', (tester) async {
    final dav = _VaultDav();
    addTearDown(dav.keys.dispose);
    await _open(tester, dav);
    await _tap(tester, '生成恢复码');
    final candidate = tester.widget<Text>(find.textContaining('SXDA-')).data!;
    final key = AnimeSyncKey.parse(candidate);
    expect(await dav.keys.read(), isNull);
    await _tap(tester, '我已保存');
    expect((await dav.keys.read())!.fingerprint, key.fingerprint);
    expect(find.textContaining(key.fingerprint), findsOneWidget);
    await _tap(tester, '导入恢复码');
    await tester.enterText(_field('恢复码'), _candidate);
    await _tap(tester, '导入');
    await _tap(tester, '确认替换');
    expect(find.text('请检查恢复码和当前密钥指纹'), findsOneWidget);
    expect((await dav.keys.read())!.fingerprint, key.fingerprint);
    expect(find.textContaining('SXDA-'), findsNothing);
  });

  testWidgets('WebDAV 真引擎从弹窗合并 SXDW1 快照，条件写入并复用检查点', (tester) async {
    const path = '/files/SuperXD/anime/snapshot.sxdw';
    final key = AnimeSyncKey.generate();
    final now = DateTime.utc(2026, 12, 23);
    final other = AnimeSyncSnapshot(collections: [
      AnimeSyncCollection(subjectId: 12, status: AnimeSyncStatus.watching, updatedAt: now),
    ]);
    var bytes = (await tester.runAsync(() => engine.AnimeWebDavCodec.encode(other, key: key, remotePath: path)))!;
    var etag = '"original"';
    final transfers = <http.Request>[];
    final sync = engine.AnimeWebDavSync(
      config: const AnimeWebDavConfig(endpointUrl: _endpoint),
      key: key,
      onBeforeRequest: () => true,
      client: MockClient((request) async {
        if (request.url.path.endsWith('/manifest.json')) return http.Response('', request.method == 'HEAD' ? 404 : 204);
        if (request.url.path != path) return http.Response('', 403);
        if (request.method != 'HEAD') {
          transfers.add(request);
          if (request.headers['if-match'] != etag) return http.Response('', 412);
        }
        if (request.method == 'PUT') {
          bytes = Uint8List.fromList(request.bodyBytes);
          etag = '"merged"';
          return http.Response('', 204, headers: {'etag': etag});
        }
        return http.Response.bytes(request.method == 'GET' ? bytes : const [], 200, headers: {'etag': etag});
      }),
    );
    addTearDown(sync.close);
    final local = AnimeSyncSnapshot(progress: [
      AnimeSyncProgress(
        subjectId: 'bgm:12', episodeId: 'bgm:29', bangumiEpisodeId: 29, updatedAt: now,
        positionMs: 1000, durationMs: 2000,
      ),
    ]);
    final dav = _EngineDav(sync, local)..fingerprint = key.fingerprint;
    await _open(tester, dav);
    await tester.tap(find.text('立即同步'));
    await _awaitEngine(tester, '快照冲突');
    expect(transfers, isEmpty);
    await tester.tap(find.text('合并两端'));
    await _awaitEngine(tester, '已合并两端快照');
    expect(transfers.map((request) => request.method), ['GET', 'PUT']);
    expect(ascii.decode(bytes.take(5).toList()), 'SXDW1');
    final restored = await tester.runAsync(() => engine.AnimeWebDavCodec.decode(bytes, key: key, remotePath: path));
    expect(restored!.toJson(), local.merge(other).toJson());
    expect(dav.snapshot.toJson(), restored.toJson());
    expect(dav.checkpoint!.etag, '"merged"');
    await tester.tap(find.text('立即同步'));
    await _awaitEngine(tester, '已是最新');
    expect(transfers, hasLength(2));
  });

  testWidgets('WebDAV 工作区未接入时不索取密钥或凭据', (tester) async {
    final service = AnimeService(workspace: FakeAnimeWorkspace());
    addTearDown(service.dispose);
    await animePump(tester, Scaffold(body: AnimeWebDavPanel(service: service, onBusy: (_) {})));
    expect(find.text('当前工作区未接入 WebDAV'), findsOneWidget);
    expect(find.byType(TextField), findsNothing);
    _checkLayout(tester);
  });

  testWidgets('WebDAV 移除配置须先确认，本机密钥与远端文件不变', (tester) async {
    final dav = _Dav();
    await _open(tester, dav);
    await tester.tap(find.byTooltip('配置操作'));
    await tester.pumpAndSettle();
    await _tap(tester, '移除配置');
    expect(dav.endpoint, _endpoint);
    await _tap(tester, '移除');
    expect(dav.endpoint, isEmpty);
    expect(dav.requests, 0);
    expect(find.textContaining(_fingerprint), findsOneWidget);
    expect(find.byTooltip('配置操作'), findsNothing);
    _checkLayout(tester);
  });

  for (final (choice, label, confirm) in [
    (AnimeWebDavChoice.merge, '合并两端', null),
    (AnimeWebDavChoice.useLocal, '使用本机', '覆盖远端'),
    (AnimeWebDavChoice.useRemote, '使用远端', '覆盖本机'),
  ]) {
    testWidgets('WebDAV 分叉选择「$label」，覆盖需二次确认且只交付本次冲突', (tester) async {
      final dav = _Dav();
      await _open(tester, dav);
      await _tap(tester, '立即同步');
      expect(find.text('快照冲突'), findsOneWidget);
      expect(dav.resolved, isEmpty);
      _checkLayout(tester);
      await _tap(tester, label);
      if (confirm != null) {
        expect(dav.resolved, isEmpty);
        await _tap(tester, confirm);
      }
      expect(dav.requests, 1);
      expect(dav.resolved, [choice]);
      expect(dav.busy, [true, false]);
    });
  }

  testWidgets('WebDAV 提示两端合并影响和本机待修复数，取消时不交付覆盖许可', (tester) async {
    final dav = _Dav()
      ..preview = (
        local: (added: 1, updated: 2, deleted: 3, resurrected: 4),
        remote: (added: 5, updated: 6, deleted: 7, resurrected: 8),
      )
      ..skippedFollows = 2;
    await _open(tester, dav);
    await _tap(tester, '立即同步');
    expect(find.textContaining('本机新增 1，更新 2，移除 3，恢复 4'), findsOneWidget);
    expect(find.textContaining('远端新增 5，更新 6，移除 7，恢复 8'), findsOneWidget);
    expect(find.textContaining('2 条追番待修复'), findsOneWidget);
    _checkLayout(tester);
    await _tap(tester, '取消');
    expect(dav.resolved, isEmpty);
  });

  testWidgets('WebDAV 确认后又分叉，重新征询并只将新选择交给新冲突', (tester) async {
    final chosenAgain = <AnimeWebDavChoice>[];
    final dav = _Dav()
      ..changed = AnimeWebDavConflict(
        reason: AnimeWebDavReason.staleConfirmation,
        canDownload: true,
        resolve: (choice) async {
          chosenAgain.add(choice);
          return const AnimeWebDavReport(AnimeWebDavStatus.merged);
        },
      );
    await _open(tester, dav);
    await _tap(tester, '立即同步');
    await _tap(tester, '使用本机');
    await _tap(tester, '覆盖远端');
    expect(find.text('快照冲突'), findsOneWidget);
    expect(chosenAgain, isEmpty);
    await _tap(tester, '合并两端');
    expect(dav.requests, 1);
    expect(dav.resolved, [AnimeWebDavChoice.useLocal]);
    expect(chosenAgain, [AnimeWebDavChoice.merge]);
  });

  testWidgets('WebDAV 远端已删除时不能下载或合并，取消不覆盖', (tester) async {
    final dav = _Dav()..canDownload = false;
    await _open(tester, dav);
    await _tap(tester, '立即同步');
    expect(find.text('合并两端'), findsNothing);
    expect(find.text('使用远端'), findsNothing);
    expect(find.text('使用本机'), findsOneWidget);
    await _tap(tester, '取消');
    expect(dav.requests, 1);
    expect(dav.resolved, isEmpty);
    expect(dav.busy, [true, false]);
  });

  testWidgets('WebDAV 同步中原位反馈并锁定切换，写入未知时不重发也不提示覆盖', (tester) async {
    final gate = Completer<void>();
    final dav = _Dav()
      ..gate = gate
      ..status = AnimeWebDavStatus.writeUnknown;
    await _open(tester, dav);
    final sync = find.text('立即同步');
    await tester.tap(sync);
    await tester.pump();
    expect(dav.busy, [true]);
    expect(find.byType(CampusProgressRing), findsOneWidget);
    await tester.tapAt(tester.getCenter(find.byType(CampusProgressRing)));
    gate.complete();
    await tester.pumpAndSettle();
    expect(find.text('写入结果未知，请先核对远端'), findsWidgets);
    expect(find.text('快照冲突'), findsNothing);
    expect(dav.requests, 1);
    expect(dav.busy, [true, false]);
    _checkLayout(tester);
  });

  testWidgets('WebDAV 360dp 大字号下密码不回显，切换地址清空输入并要求重新授权', (tester) async {
    final dav = _Dav();
    await _open(tester, dav);
    await _tap(tester, '服务器配置');
    final password = _field('密码');
    final input = tester.widget<TextField>(password);
    expect(input.obscureText, isTrue);
    expect(input.controller!.text, isEmpty);
    _checkLayout(tester);
    await tester.enterText(password, 'synthetic');
    const changed = 'https://other.example.org/files/';
    await tester.enterText(_field('WebDAV 地址'), changed);
    await tester.pumpAndSettle();
    expect(tester.widget<TextField>(password).controller!.text, isEmpty);
    await _tap(tester, '保存配置');
    expect(dav.saves, 0);
    await tester.enterText(password, 'replacement');
    await _tap(tester, '保存配置');
    expect(dav.saves, 1);
    expect(dav.endpoint, changed);
    expect(dav.savedPassword, 'replacement');
    expect(dav.requests, 0);
  });

  testWidgets('WebDAV 本机模式允许查看配置，禁止同步联网', (tester) async {
    final dav = _Dav()..syncAllowed = false;
    await _open(tester, dav);
    expect(find.text('当前联网设置不允许同步'), findsOneWidget);
    await _tap(tester, '立即同步');
    expect(dav.requests, 0);
    await _tap(tester, '服务器配置');
    expect(tester.widget<TextField>(_field('WebDAV 地址')).controller!.text, _endpoint);
  });

  testWidgets('WebDAV 弱校验需确认，同一目标才沿用原密码，改地址即撤销兼容', (tester) async {
    final dav = _Dav();
    await _open(tester, dav);
    await _tap(tester, '服务器配置');
    await _tap(tester, '兼容弱 ETag');
    expect(find.textContaining('同时写入'), findsOneWidget);
    await _tap(tester, '开启兼容');
    await _tap(tester, '保存配置');
    expect(dav.saves, 1);
    expect(dav.weakEtag, isTrue);
    expect(dav.savedPassword, isNull);
    await tester.pump(const Duration(seconds: 5));
    await _tap(tester, '服务器配置');
    await tester.enterText(_field('WebDAV 地址'), 'https://dav.example.org/other/');
    await tester.enterText(_field('密码'), 'replacement');
    await _tap(tester, '保存配置');
    expect(dav.saves, 2);
    expect(dav.weakEtag, isFalse);
  });

  testWidgets('WebDAV 局域网明文访问须明确授权，授权不随地址迁移', (tester) async {
    final dav = _Dav();
    await _open(tester, dav);
    await _tap(tester, '服务器配置');
    const origin = 'http://192.168.1.2:8090';
    await tester.enterText(_field('WebDAV 地址'), '$origin/files/');
    await tester.enterText(_field('密码'), 'fixture');
    await _tap(tester, '保存配置');
    expect(dav.saves, 0);
    await _tap(tester, '允许局域网');
    expect(find.textContaining('明文传输'), findsOneWidget);
    await _tap(tester, '允许');
    await _tap(tester, '保存配置');
    expect(dav.saves, 1);
    expect(dav.lanOrigin, origin);
    await tester.pump(const Duration(seconds: 5));
    await _tap(tester, '服务器配置');
    await tester.enterText(_field('WebDAV 地址'), 'https://dav.example.org/new/');
    await tester.enterText(_field('密码'), 'replacement');
    await _tap(tester, '保存配置');
    expect(dav.saves, 2);
    expect(dav.lanOrigin, isNull);
  });

  testWidgets('WebDAV 生成的 SXDA 候选码在用户确认保存前不写安全库', (tester) async {
    final dav = _Dav()..fingerprint = '';
    await _open(tester, dav);
    await _tap(tester, '生成恢复码');
    expect(find.text(_candidate), findsOneWidget);
    expect(find.byType(CampusPrivacyGuard), findsWidgets);
    expect(dav.imported, isEmpty);
    _checkLayout(tester);
    await _tap(tester, '我已保存');
    expect(dav.imported, [(_candidate, '')]);
    expect(find.text(_candidate), findsNothing);
    expect(find.textContaining(dav.fingerprint), findsOneWidget);
  });

  testWidgets('WebDAV 一次性恢复码遮罩不可关闭，系统返回需明确放弃且不安装', (tester) async {
    final dav = _Dav()..fingerprint = '';
    await _open(tester, dav);
    await _tap(tester, '生成恢复码');
    await tester.tapAt(const Offset(8, 8));
    await tester.pumpAndSettle();
    expect(find.text(_candidate), findsOneWidget);
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    await _tap(tester, '放弃保存');
    expect(find.text(_candidate), findsNothing);
    expect(dav.imported, isEmpty);
    expect(dav.fingerprint, isEmpty);
  });

  testWidgets('WebDAV 导入恢复码须确认替换并提交原指纹', (tester) async {
    final dav = _Dav();
    await _open(tester, dav);
    await _tap(tester, '导入恢复码');
    final code = _field('恢复码');
    expect(tester.widget<TextField>(code).obscureText, isTrue);
    await tester.enterText(code, 'SXDA-TEST');
    await _tap(tester, '导入');
    expect(find.text('请填写完整的动漫恢复码'), findsOneWidget);
    expect(dav.imported, isEmpty);
    await tester.enterText(code, _candidate);
    await _tap(tester, '导入');
    expect(dav.imported, isEmpty);
    await _tap(tester, '确认替换');
    expect(dav.imported, [(_candidate, _fingerprint)]);
    expect(find.text(_candidate), findsNothing);
    expect(find.textContaining(dav.fingerprint), findsOneWidget);
  });
}
