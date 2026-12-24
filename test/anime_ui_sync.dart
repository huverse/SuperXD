import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:superxd/domain/anime_models.dart';
import 'package:superxd/domain/anime_sync_models.dart';
import 'package:superxd/domain/campus_log.dart';
import 'package:superxd/theme/campus_glass_controls.dart';
import 'package:superxd/theme/campus_palette.dart';
import 'package:superxd/theme/campus_progress_ring.dart';
import 'package:superxd/theme/campus_theme.dart';
import 'package:superxd/theme/campus_transitions.dart';
import 'package:superxd/toolbox/cinema/anime/anime_service.dart';
import 'package:superxd/toolbox/cinema/anime/anime_sync_bangumi_auth.dart';
import 'package:superxd/toolbox/cinema/anime/anime_sync_bangumi_port.dart';
import 'package:superxd/toolbox/cinema/anime/anime_sync_page.dart';

import 'anime_ui_support.dart';
import 'anime_ui_sync_merge.dart' show syncMergeTests;
import 'text_fit_support.dart';

class _Tracker extends FakeAnimeWorkspace implements AnimeTrackingPort {
  bool connected = true;
  bool patFailed = false;
  bool episodeTimeout = false;
  bool readFailed = false;
  String username = 'demo';
  int accountReads = 0;
  bool addUnchanged = false;
  bool emptyReview = false;
  bool pkce = false;
  bool shared = false;
  String? expectedUser;
  bool pending = false;
  AnimeSyncCollection? pendingReview;
  bool needsReauth = false;
  int disconnects = 0;
  List<int> outgoingEpisodes = [15342];
  int retries = 0;
  int discards = 0;
  int episodeCommits = 0;
  int reloads = 0;
  bool incognito = false;
  Completer<void>? gate;
  final tokens = <String>[];
  final callbacks = <Uri>[];
  final plans = <AnimeTrackingStrategy>[];
  final layers = <AnimeCollectionLayer>[];
  final writes = <Set<int>>[];
  final requests = <int>[];

  @override
  Future<void> disconnectTracker() async {
    disconnects++;
    await gate?.future;
    connected = false;
  }

  @override
  Future<AnimeSettings> loadSettings() async {
    reloads++;
    return AnimeSettings(incognito: incognito);
  }

  @override
  Future<void> connectPat(String token, {bool linkedFromShared = false, String? expectedUsername}) async {
    shared = linkedFromShared;
    expectedUser = expectedUsername;
    tokens.add(token);
    await gate?.future;
    if (patFailed) throw StateError(token);
    connected = true;
  }

  @override
  Future<void> completeOAuth(Uri callback) async {
    callbacks.add(callback);
    pkce = true;
    connected = true;
  }

  @override
  Future<AnimeTrackingAccount?> trackingAccount() async {
    accountReads++;
    if (!connected) return null;
    return (
      nickname: username == 'demo' ? '合成账号甲' : '合成账号乙',
      username: username,
      pkce: pkce,
      linkedFromShared: shared,
      needsReauth: needsReauth,
      pending: pending
          ? (
              subjectId: 42,
              collection: pendingReview,
              overwritesReview: pendingReview != null,
              episodeIds: pendingReview == null ? [15342, 15433] : <int>[],
              retry: ({bool confirmReviewOverwrite = false}) async {
                expect(confirmReviewOverwrite, pendingReview != null);
                retries++;
                pending = false;
              },
              discard: () async {
                discards++;
                pending = false;
              },
            )
          : null,
    );
  }

  @override
  Future<AnimeTrackingPreview> previewTracking(
    AnimeTrackingStrategy strategy, {
    AnimeCollectionLayer layer = AnimeCollectionLayer.status,
  }) async {
    plans.add(strategy);
    layers.add(layer);
    if (readFailed) throw TimeoutException('预览中断');
    final local = AnimeSyncCollection(
      subjectId: 42,
      status: AnimeSyncStatus.watching,
      updatedAt: DateTime.utc(2026, 12, 2),
      rate: emptyReview ? 0 : 8,
      comment: emptyReview ? '' : '合成短评',
      tags: emptyReview ? [] : ['日常'],
    );
    final remote = AnimeSyncCollection(
      subjectId: 42,
      status: AnimeSyncStatus.wish,
      rate: 9,
      comment: '旧评价',
      tags: ['冒险'],
      updatedAt: DateTime.utc(2026, 12),
    );
    final additional = AnimeSyncCollection(
      subjectId: 91,
      status: AnimeSyncStatus.watched,
      updatedAt: DateTime.utc(2026),
    );
    final pull = strategy == AnimeTrackingStrategy.remoteFirst;
    final overwrites = !pull && layer != AnimeCollectionLayer.status;
    return (
      reviewOverwrites: overwrites ? {42} : <int>{},
      changes: [
        (
          title: '合成星轨',
          local: local,
          remote: remote,
          merged: pull ? remote : local,
          direction: pull ? AnimeTrackingDirection.pull : AnimeTrackingDirection.push,
        ),
        if (layer != AnimeCollectionLayer.review)
          (title: '合成归航', local: null, remote: additional, merged: additional, direction: AnimeTrackingDirection.pull),
        if (addUnchanged && layer == AnimeCollectionLayer.review)
          (
            title: '合成原野',
            local: additional,
            remote: additional,
            merged: additional,
            direction: AnimeTrackingDirection.unchanged,
          ),
      ],
      apply:
          (
            Set<int> selected,
            void Function(int) progress,
            bool Function() stopped, {
            Set<int> confirmedReviewOverwrites = const {},
          }) async {
            if (overwrites && selected.contains(42)) expect(confirmedReviewOverwrites, {42});
            final written = <int>{};
            writes.add(written);
            for (final id in selected) {
              if (stopped()) break;
              written.add(id);
              progress(written.length);
              await gate?.future;
            }
          },
      episodes: (int id) async {
        requests.add(id);
        if (readFailed) throw TimeoutException('分集读取中断');
        return (
          push: outgoingEpisodes,
          pull: [15433],
          apply: () async {
            episodeCommits++;
            if (episodeTimeout) {
              pending = true;
              throw TimeoutException('合成错误信息');
            }
          },
        );
      },
    );
  }
}

class _AutoTracker extends _Tracker implements AnimeAutoTrackingPort {
  @override
  bool autoPushEnabled = false;

  @override
  Future<void> setAutoPush(bool enabled, {required String username}) async {
    expect(username, 'demo');
    autoPushEnabled = enabled;
  }
}

class _Scene {
  _Scene(this.tester, [_Tracker? tracker]) : tracker = tracker ?? _Tracker();

  final WidgetTester tester;
  final _Tracker tracker;
  late final service = AnimeService(workspace: tracker);

  Future<void> open({bool connected = true, bool pending = false}) async {
    tracker.connected = connected;
    tracker.pending = pending;
    expect(await service.load(), isTrue);
    await animePump(tester, AnimeSyncPage(service: service));
    checkLayout();
  }

  Future<void> tap(String label) => press(find.text(label).first);

  Future<void> press(Finder target) async {
    expect(target, findsOneWidget);
    await Scrollable.ensureVisible(tester.element(target), alignment: .5);
    await tester.pump();
    expect(target.hitTestable(), findsOneWidget);
    await tester.tap(target);
    await tester.pumpAndSettle();
    checkLayout();
  }

  Future<void> startBatch() async {
    await tap('预览变更');
    await press(find.textContaining('合并收藏'));
    tracker.gate = Completer<void>();
    await tester.tap(find.text('确认合并'));
    for (var frame = 0; frame < 20 && find.byType(CampusGlassDialog).evaluate().isNotEmpty; frame++) {
      await tester.pump(const Duration(milliseconds: 60));
    }
    expect(find.byType(CampusGlassDialog), findsNothing);
    expect(find.text('已处理 1 / 2'), findsOneWidget);
    expect(tester.widget<CampusProgressRing>(find.byType(CampusProgressRing)).progress, .5);
  }

  void checkLayout() {
    expect(tester.takeException(), isNull);
    final clips = scanTexts(tester).where((issue) => issue.kind.startsWith('clip-') || issue.kind == 'parent-clip');
    expect(clips, isEmpty);
  }
}

void _syncTest(String name, Future<void> Function(WidgetTester tester, _Scene scene) run) {
  testWidgets(name, (tester) async {
    final scene = _Scene(tester);
    try {
      await run(tester, scene);
    } finally {
      if (scene.tracker.gate case final gate? when !gate.isCompleted) gate.complete();
      await tester.pumpWidget(const SizedBox.shrink());
      await scene.service.close();
    }
  });
}

void _failedReadTest(String name, Future<void> Function(WidgetTester tester, _Scene scene) run) {
  _syncTest(name, (tester, scene) async {
    final original = campusLog;
    final logs = <String>[];
    campusLog = logs.add;
    addTearDown(() => campusLog = original);
    await run(tester, scene);
    expect(logs.any((line) => line.contains('errorType=TimeoutException')), isTrue);
    expect(logs.join(), isNot(contains('预览中断')));
    expect(logs.join(), isNot(contains('分集读取中断')));
  });
}

void main() => syncTests();

void syncTests() {
  syncMergeTests();

  testWidgets('自动完播开关按当前授权切换，页面重读已保存的值', (tester) async {
    final tracker = _AutoTracker();
    final scene = _Scene(tester, tracker);
    try {
      await scene.open();
      for (final enabled in [true, false]) {
        await scene.tap('看完自动同步');
        expect(tracker.autoPushEnabled, enabled);
      }
    } finally {
      await tester.pumpWidget(const SizedBox.shrink());
      await scene.service.close();
    }
  });

  _syncTest('PAT 空输入不消耗授权，验证后显示同步入口', (tester, scene) async {
    await scene.open(connected: false);
    expect(find.text('用系统浏览器登录'), findsOneWidget);
    expect(find.text('个人访问令牌'), findsNothing);
    await scene.tap('其他方式');
    await scene.tap('验证并绑定');
    expect(find.text('请填写个人访问令牌'), findsOneWidget);
    expect(scene.tracker.tokens, isEmpty);
    await tester.enterText(find.byType(TextField), '  synthetic-token  ');
    await scene.tap('验证并绑定');
    expect(scene.tracker.tokens, ['synthetic-token']);
    expect(find.text('预览变更'), findsOneWidget);
    expect(find.byType(TextField), findsNothing);
  });

  _syncTest('联合追踪需另填同账号用户名，授权后展示联合标志', (tester, scene) async {
    await scene.open(connected: false);
    await scene.tap('其他方式');
    await scene.tap('与漫画同账号联合追踪');
    final fields = find.byType(TextField);
    expect(fields, findsNWidgets(2));
    await tester.enterText(fields.last, 'synthetic-shared');
    await scene.tap('验证并绑定');
    expect(scene.tracker.tokens, isEmpty);
    await tester.enterText(fields.first, 'demo');
    await scene.tap('验证并绑定');
    expect(scene.tracker.tokens, ['synthetic-shared']);
    expect(scene.tracker.expectedUser, 'demo');
    expect(scene.tracker.shared, isTrue);
    expect(find.text('漫画同账号联合追踪'), findsOneWidget);
  });

  _syncTest('T13 默认只勾状态与已看，关闭评价后重做预览，不提交旧评价', (tester, scene) async {
    await scene.open();
    bool toggled(String title) => tester
        .widget<CampusSwitchTile>(find.ancestor(of: find.text(title), matching: find.byType(CampusSwitchTile)))
        .value;
    expect(toggled('我的评价'), isFalse);
    expect(toggled('追番状态'), isTrue);
    expect(toggled('已看分集'), isTrue);
    await scene.tap('我的评价');
    await scene.tap('预览变更');
    expect(scene.tracker.layers.single, AnimeCollectionLayer.all);
    await scene.tap('我的评价');
    expect(find.textContaining('合并收藏'), findsNothing);
    await scene.tap('预览变更');
    expect(scene.tracker.layers.last, AnimeCollectionLayer.status);
    await scene.press(find.byKey(const ValueKey('tracker-select-42')));
    expect(find.text('上传到 Bangumi'), findsOneWidget);
    expect(find.text('追番状态  想看 → 在看'), findsOneWidget);
    expect(find.textContaining('旧评价'), findsNothing);
    expect(find.textContaining('合成短评'), findsNothing);
    await scene.press(find.byKey(const ValueKey('tracker-select-42')));
    await scene.press(find.textContaining('合并收藏'));
    await scene.tap('确认合并');
    expect(scene.tracker.writes.single, {42, 91});
    expect(scene.tracker.episodeCommits, 0);
  });

  _syncTest('仅同步分集时只展示远端番剧，不提交收藏或自动拉取分集', (tester, scene) async {
    await scene.open();
    await scene.tap('追番状态');
    await scene.tap('预览变更');
    expect(find.text('逐部核对已看分集'), findsOneWidget);
    expect(scene.tracker.requests, isEmpty);
    expect(find.textContaining('合并收藏'), findsNothing);
    await scene.tap('分集进度');
    await scene.tap('同步分集');
    await scene.tap('确认同步');
    expect(scene.tracker.episodeCommits, 1);
    expect(scene.tracker.writes, isEmpty);
    expect(scene.tracker.requests, [42]);
  });

  _syncTest('只同步评价时无变化独立分组，关闭分集后无分集操作', (tester, scene) async {
    scene.tracker.addUnchanged = true;
    await scene.open();
    await scene.tap('追番状态');
    await scene.tap('我的评价');
    await scene.tap('已看分集');
    await scene.tap('预览变更');
    await scene.press(find.byKey(const ValueKey('tracker-select-42')));
    expect(find.text('无变化'), findsOneWidget);
    expect(find.text('合成原野'), findsOneWidget);
    expect(find.text('分集进度'), findsNothing);
    expect(scene.tracker.requests, isEmpty);
  });

  _syncTest('更换收藏层级撤回原预览，覆盖已有远端评价须单独确认', (tester, scene) async {
    await scene.open();
    await scene.tap('预览变更');
    expect(scene.tracker.layers, [AnimeCollectionLayer.status]);
    await scene.tap('我的评价');
    await scene.tap('追番状态');
    expect(find.textContaining('合并收藏'), findsNothing);
    await scene.tap('预览变更');
    expect(scene.tracker.layers.last, AnimeCollectionLayer.review);
    await scene.tap('追番状态');
    await scene.tap('预览变更');
    expect(scene.tracker.layers.last, AnimeCollectionLayer.all);
    const checkbox = ValueKey('tracker-select-42');
    expect(find.text('会清空或覆盖远端评价'), findsOneWidget);
    expect(tester.widget<Checkbox>(find.byKey(checkbox)).value, isFalse);
    await scene.press(find.byTooltip('批量选择收藏'));
    await scene.tap('选择不覆盖评价的条目');
    expect(tester.widget<Checkbox>(find.byKey(checkbox)).value, isFalse);
    await scene.press(find.byKey(checkbox));
    expect(find.text('评分  9 分 → 8 分'), findsOneWidget);
    expect(find.text('吐槽  旧评价 → 合成短评'), findsOneWidget);
    expect(find.text('标签  冒险 → 日常'), findsOneWidget);
    await scene.press(find.textContaining('合并收藏'));
    await scene.tap('确认合并');
    expect(scene.tracker.writes, isEmpty);
    await scene.tap('取消');
    expect(scene.tracker.writes, isEmpty);
    await scene.press(find.textContaining('合并收藏'));
    await scene.tap('确认合并');
    await scene.tap('确认覆盖');
    expect(scene.tracker.writes, [
      {42, 91},
    ]);
  });

  _syncTest('仅评价预览列明清空字段，无安全差异时不提供直接提交', (tester, scene) async {
    scene.tracker.emptyReview = true;
    await scene.open();
    await scene.tap('追番状态');
    await scene.tap('我的评价');
    await scene.tap('预览变更');
    expect(find.text('会清空远端评分、吐槽、标签'), findsOneWidget);
    expect(find.text('评分  9 分 → 未评分'), findsOneWidget);
    expect(find.text('吐槽  旧评价 → 无'), findsOneWidget);
    expect(find.text('标签  冒险 → 无'), findsOneWidget);
    expect(find.textContaining('合并收藏'), findsNothing);
    expect(scene.tracker.writes, isEmpty);
  });

  _failedReadTest('预览失败回读到授权过期，撤回过期预览并提供系统登录', (tester, scene) async {
    await scene.open();
    await scene.tap('预览变更');
    expect(find.textContaining('合并收藏'), findsOneWidget);
    scene.tracker
      ..needsReauth = true
      ..readFailed = true;
    await scene.tap('预览变更');
    expect(scene.tracker.accountReads, 2);
    expect(find.textContaining('合并收藏'), findsNothing);
    expect(find.text('授权已失效，请重新绑定'), findsOneWidget);
    expect(find.text('用系统浏览器登录'), findsOneWidget);
    expect(scene.tracker.writes, isEmpty);
  });

  _failedReadTest('分集读取失败回读到待办，先展示待办且不自动重试', (tester, scene) async {
    await scene.open();
    await scene.tap('预览变更');
    scene.tracker
      ..pending = true
      ..readFailed = true;
    await scene.tap('分集进度');
    expect(scene.tracker.accountReads, 2);
    expect(find.text('1 项同步待核对'), findsOneWidget);
    expect(find.textContaining('合并收藏'), findsNothing);
    expect(find.text('预览变更'), findsNothing);
    expect(scene.tracker.retries, 0);
    expect(scene.tracker.episodeCommits, 0);
  });

  _failedReadTest('分集读取失败发现换号，旧预览和旧账号的评价选择都失效', (tester, scene) async {
    await scene.open();
    await scene.tap('我的评价');
    await scene.tap('预览变更');
    scene.tracker
      ..username = 'demo2'
      ..readFailed = true;
    await scene.tap('分集进度');
    expect(find.text('合成账号乙'), findsOneWidget);
    expect(find.text('账号已切换，请重新预览'), findsOneWidget);
    expect(find.textContaining('合并收藏'), findsNothing);
    scene.tracker.readFailed = false;
    await scene.tap('预览变更');
    expect(scene.tracker.layers, [AnimeCollectionLayer.all, AnimeCollectionLayer.status]);
    expect(scene.tracker.writes, isEmpty);
  });

  _failedReadTest('网络波动且授权未变保留收藏勾选和分集预览，不重放请求', (tester, scene) async {
    await scene.open();
    await scene.tap('预览变更');
    await scene.press(find.byKey(const ValueKey('tracker-select-42')));
    await scene.tap('分集进度');
    scene.tracker.readFailed = true;
    await scene.tap('分集进度');
    expect(find.text('读取失败，保留上次预览'), findsOneWidget);
    expect(find.text('推送已看 #15342'), findsOneWidget);
    expect(scene.tracker.requests, [42, 42]);
    await scene.tap('预览变更');
    expect(scene.tracker.accountReads, 3);
    expect(scene.tracker.plans, hasLength(2));
    expect(find.text('合并收藏（1）'), findsOneWidget);
    await tester.ensureVisible(find.byKey(const ValueKey('tracker-select-42')));
    await tester.pumpAndSettle();
    expect(tester.widget<Checkbox>(find.byKey(const ValueKey('tracker-select-42'))).value, isFalse);
    expect(find.text('推送已看 #15342'), findsOneWidget);
    expect(scene.tracker.episodeCommits, 0);
    expect(scene.tracker.writes, isEmpty);
  });

  _syncTest('同步预览与分层开关在窄屏、大字号和宽屏下可读可操作', (tester, scene) async {
    expect(await scene.service.load(), isTrue);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    for (final (width, scale) in [(320, 1.3), (360, 2.0), (411, 1.0), (900, 1.3)]) {
      tester.view.physicalSize = Size(width.toDouble(), 800);
      await tester.pumpWidget(
        MaterialApp(
          key: ValueKey(width),
          theme: campusTheme(
            palette: width == 360 || width == 900 ? CampusPalette.darkValues.first : CampusPalette.values.first,
          ),
          builder: (context, child) => MediaQuery(
            data: MediaQuery.of(context).copyWith(textScaler: TextScaler.linear(scale), boldText: scale > 1.3),
            child: child!,
          ),
          home: AnimeSyncPage(service: scene.service),
        ),
      );
      await tester.pumpAndSettle();
      scene.checkLayout();
      await scene.tap('我的评价');
      await scene.tap('预览变更');
      await scene.press(find.byKey(const ValueKey('tracker-select-42')));
      expect(find.text('合并收藏（2）').hitTestable(), findsOneWidget);
      expect(scene.tracker.writes, isEmpty);
    }
  });

  _syncTest('PAT 验证中显示原地进度并禁用授权切换', (tester, scene) async {
    await scene.open(connected: false);
    await scene.tap('其他方式');
    final gate = scene.tracker.gate = Completer<void>();
    await tester.enterText(find.byType(TextField), 'synthetic-token');
    await tester.tap(find.text('验证并绑定'));
    await tester.pump();
    expect(find.text('正在验证'), findsOneWidget);
    expect(find.byType(CampusProgressRing), findsOneWidget);
    await tester.tap(find.text('返回系统登录'));
    await tester.pump();
    expect(find.text('客户端 ID'), findsNothing);
    await tester.tap(find.text('WebDAV'));
    await tester.pump();
    expect(find.text('正在验证'), findsOneWidget);
    gate.complete();
    await tester.pumpAndSettle();
    expect(find.text('预览变更'), findsOneWidget);
    expect(scene.tracker.tokens, hasLength(1));
  });

  _syncTest('PAT 失败清空输入，异常中的原值不进提示与日志', (tester, scene) async {
    scene.tracker.patFailed = true;
    final logs = <String>[];
    final original = campusLog;
    campusLog = logs.add;
    addTearDown(() => campusLog = original);
    await scene.open(connected: false);
    await scene.tap('其他方式');
    const value = 'synthetic-token-invalid';
    final field = find.byType(TextField);
    expect(tester.widget<TextField>(field).obscureText, isTrue);
    await tester.enterText(field, value);
    await scene.tap('验证并绑定');
    expect(find.text('绑定失败，请检查令牌和网络'), findsOneWidget);
    expect(tester.widget<TextField>(field).controller!.text, isEmpty);
    expect(find.textContaining(value), findsNothing);
    expect(logs.join(), isNot(contains(value)));
  });

  testWidgets('PKCE 仅向浏览器交付已核对的 Bangumi 授权地址', (tester) async {
    final scene = _Scene(tester);
    final opened = <Uri>[];
    final busy = <bool>[];
    final logs = <String>[];
    final original = campusLog;
    campusLog = logs.add;
    addTearDown(() => campusLog = original);
    final approved = Uri.https('bgm.tv', '/oauth/authorize', {'state': 'example'});
    await animePump(
      tester,
      Scaffold(
        body: ListView(
          children: [
            AnimeBangumiAuth(
              onConnect: scene.tracker.connectPat,
              onComplete: scene.tracker.completeOAuth,
              onBegin: (id) async => id == 'valid' ? approved : Uri.https('example.test', '/oauth/authorize'),
              onBusy: busy.add,
              openBrowser: (uri) async {
                opened.add(uri);
                return true;
              },
            ),
          ],
        ),
      ),
    );
    expect(find.text('个人访问令牌'), findsNothing);
    final client = find.byType(TextField).first;
    await tester.enterText(client, 'invalid');
    await scene.tap('用系统浏览器登录');
    expect(opened, isEmpty);
    expect(find.text('请检查客户端 ID、网络和浏览器'), findsOneWidget);
    await tester.enterText(client, 'valid');
    await scene.tap('用系统浏览器登录');
    expect(opened, [approved]);
    expect(busy, [true, false, true, false]);
    expect(find.text('重新授权'), findsOneWidget);
  });

  _syncTest('PKCE 拒绝错误回调来源，完整回调只交给授权端口一次', (tester, scene) async {
    await scene.open(connected: false);
    await scene.tap('未自动返回');
    final field = find.byType(TextField).last;
    await tester.enterText(field, 'https://example.test/oauth');
    await scene.tap('完成授权');
    expect(scene.tracker.callbacks, isEmpty);
    await scene.tap('请粘贴完整回调地址');
    const callback = 'superxd-anime://oauth/bangumi?code=example&state=example';
    await tester.enterText(field, callback);
    await scene.tap('完成授权');
    expect(scene.tracker.callbacks, [Uri.parse(callback)]);
    expect(find.text('预览变更'), findsOneWidget);
  });

  _syncTest('解除绑定需要确认，完成后显示新的绑定表单', (tester, scene) async {
    await scene.open();
    await scene.press(find.byTooltip('授权管理'));
    await scene.tap('解除绑定');
    expect(scene.tracker.connected, isTrue);
    await scene.tap('解除绑定');
    expect(scene.tracker.connected, isFalse);
    expect(find.text('用系统浏览器登录'), findsOneWidget);
  });

  _syncTest('授权过期后 PAT 验证与解绑互斥', (tester, scene) async {
    scene.tracker.needsReauth = true;
    await scene.open();
    await scene.tap('其他方式');
    final bind = find.text('验证并绑定');
    final manage = find.byTooltip('授权管理');
    final verify = scene.tracker.gate = Completer<void>();
    await tester.enterText(find.byType(TextField), 'synthetic-first');
    await tester.ensureVisible(bind);
    await tester.pump();
    await tester.tap(bind);
    await tester.pump();
    expect(scene.tracker.tokens, ['synthetic-first']);
    expect(find.text('正在验证'), findsOneWidget);
    await tester.ensureVisible(manage);
    await tester.pump();
    await tester.tapAt(tester.getCenter(manage));
    await tester.pump();
    expect(find.text('解除绑定'), findsNothing);
    verify.complete();
    await tester.pumpAndSettle();

    // 模拟回读仍要求重新授权。先填好第二份凭据，解绑期间的点击不能再次发起绑定。
    await tester.enterText(find.byType(TextField), 'synthetic-second');
    await scene.press(manage);
    await scene.tap('解除绑定');
    final disconnect = scene.tracker.gate = Completer<void>();
    await tester.tap(find.text('解除绑定'));
    for (var frame = 0; frame < 20 && find.byType(CampusGlassDialog).evaluate().isNotEmpty; frame++) {
      await tester.pump(const Duration(milliseconds: 60));
    }
    expect(find.byType(CampusGlassDialog), findsNothing);
    expect(scene.tracker.disconnects, 1);
    expect(scene.tracker.connected, isTrue);
    await tester.ensureVisible(bind);
    await tester.pump();
    await tester.tapAt(tester.getCenter(bind));
    await tester.pump();
    expect(scene.tracker.tokens, ['synthetic-first']);
    disconnect.complete();
    await tester.pumpAndSettle();
    expect(scene.tracker.connected, isFalse);
    expect(manage, findsNothing);
  });

  _syncTest('三种策略各自预览，改选后旧方案不可提交', (tester, scene) async {
    await scene.open();
    await scene.tap('预览变更');
    await scene.tap('不一致时');
    await scene.tap('本机优先');
    expect(find.textContaining('合并收藏'), findsNothing);
    await scene.tap('预览变更');
    await scene.tap('不一致时');
    await scene.tap('远端优先');
    await scene.tap('预览变更');
    expect(scene.tracker.plans, [
      AnimeTrackingStrategy.newestFirst,
      AnimeTrackingStrategy.localFirst,
      AnimeTrackingStrategy.remoteFirst,
    ]);
    expect(scene.tracker.writes, isEmpty);
  });

  _syncTest('收藏取消确认不写，勾选变化只提交选中条目', (tester, scene) async {
    await scene.open();
    await scene.tap('预览变更');
    await scene.press(find.byKey(const ValueKey('tracker-select-42')));
    expect(tester.widget<Checkbox>(find.byKey(const ValueKey('tracker-select-42'))).value, isFalse);
    await scene.press(find.textContaining('合并收藏'));
    await scene.tap('取消');
    expect(scene.tracker.writes, isEmpty);
    await scene.press(find.textContaining('合并收藏'));
    await scene.tap('确认合并');
    expect(scene.tracker.writes, [
      {91},
    ]);
    expect(scene.tracker.reloads, 2);
    expect(scene.tracker.episodeCommits, 0);
  });

  _syncTest('批量收藏合并可在当前条目结束后停止', (tester, scene) async {
    await scene.open();
    await scene.startBatch();
    final stop = find.text('停止');
    await tester.ensureVisible(stop);
    await tester.pump();
    await tester.tap(stop);
    await tester.pump();
    expect(find.text('正在收尾'), findsOneWidget);
    scene.tracker.gate!.complete();
    await tester.pumpAndSettle();
    expect(scene.tracker.writes, [
      {42},
    ]);
    expect(find.text('已停止，已处理 1 部'), findsOneWidget);
  });

  _syncTest('退出合并页时等待中的提交可安全收尾，不再处理下一条', (tester, scene) async {
    await scene.open();
    await scene.startBatch();
    await tester.pumpWidget(const SizedBox.shrink());
    scene.tracker.gate!.complete();
    await tester.pumpAndSettle();
    expect(scene.tracker.writes, [
      {42},
    ]);
    expect(tester.takeException(), isNull);
  });

  _syncTest('分集预览分开列真实推送与拉取编号，确认后单独回写', (tester, scene) async {
    await scene.open();
    await scene.tap('预览变更');
    await scene.tap('分集进度');
    expect(scene.tracker.requests, [42]);
    expect(find.text('推送已看 #15342'), findsOneWidget);
    expect(find.text('拉取已看 #15433'), findsOneWidget);
    await scene.tap('同步分集');
    expect(scene.tracker.episodeCommits, 0);
    await scene.tap('确认同步');
    expect(scene.tracker.episodeCommits, 1);
    expect(scene.tracker.reloads, 2);
    expect(scene.tracker.writes, isEmpty);
  });

  _syncTest('分集提交超时只展示待办，不自动重放', (tester, scene) async {
    scene.tracker.episodeTimeout = true;
    final logs = <String>[];
    final original = campusLog;
    campusLog = logs.add;
    addTearDown(() => campusLog = original);
    await scene.open();
    await scene.tap('预览变更');
    await scene.tap('分集进度');
    await scene.tap('同步分集');
    await scene.tap('确认同步');
    expect(scene.tracker.episodeCommits, 1);
    expect(scene.tracker.retries, 0);
    expect(find.text('重试'), findsOneWidget);
    expect(find.text('预览变更'), findsNothing);
    expect(find.textContaining('合成错误信息'), findsNothing);
    expect(logs.join(), isNot(contains('合成错误信息')));
  });

  _syncTest('长篇分集通过明细查看真实编号，首屏不展开所有编号', (tester, scene) async {
    scene.tracker.outgoingEpisodes = List.generate(500, (index) => 25000 + index);
    await scene.open();
    await scene.tap('预览变更');
    await scene.tap('分集进度');
    expect(find.text('#25000'), findsNothing);
    await scene.tap('推送已看 500 集');
    expect(find.text('#25000'), findsOneWidget);
    expect(find.text('#25499'), findsNothing);
    expect(scene.tracker.episodeCommits, 0);
  });

  _syncTest('WebDAV 还原后切回 Bangumi 撤回旧合并预览', (tester, scene) async {
    await scene.open();
    await scene.tap('预览变更');
    expect(find.textContaining('合并收藏'), findsOneWidget);
    await scene.tap('WebDAV');
    expect(await scene.service.load(), isTrue);
    await scene.tap('Bangumi');
    expect(find.textContaining('合并收藏'), findsNothing);
    expect(find.text('预览变更'), findsOneWidget);
  });

  _syncTest('无痕可以预览收藏，隐藏分集进度操作', (tester, scene) async {
    scene.tracker.incognito = true;
    await scene.open();
    await scene.tap('预览变更');
    expect(find.text('无痕模式下暂停分集同步'), findsOneWidget);
    await scene.press(find.byKey(const ValueKey('tracker-select-42')));
    expect(tester.widget<Checkbox>(find.byKey(const ValueKey('tracker-select-42'))).value, isFalse);
    expect(find.text('分集进度'), findsNothing);
    expect(scene.tracker.requests, isEmpty);
  });

  _syncTest('取消分集确认不影响本机与远端收藏', (tester, scene) async {
    await scene.open();
    await scene.tap('预览变更');
    await scene.tap('分集进度');
    await scene.tap('同步分集');
    await scene.tap('取消');
    expect(scene.tracker.episodeCommits, 0);
    expect(scene.tracker.writes, isEmpty);
  });

  _syncTest('未确认写入通过待办核对，不开启新预览', (tester, scene) async {
    await scene.open(pending: true);
    await scene.tap('重试');
    expect(scene.tracker.retries, 1);
    expect(scene.tracker.discards, 0);
    expect(scene.tracker.plans, isEmpty);
    expect(find.text('重试'), findsNothing);
    expect(find.text('预览变更'), findsOneWidget);
  });

  _syncTest('旧待办重试会改写评价时，取消不写，确认后才核对并重试', (tester, scene) async {
    scene.tracker.pendingReview = AnimeSyncCollection(
      subjectId: 42,
      status: AnimeSyncStatus.watching,
      updatedAt: DateTime.utc(2026),
      rate: 6,
      comment: '合成短评',
    );
    await scene.open(pending: true);
    expect(find.text('会清空或覆盖远端评价'), findsOneWidget);
    expect(find.text('合成短评'), findsOneWidget);
    await scene.tap('重试');
    await scene.tap('取消');
    expect(scene.tracker.retries, 0);
    expect(scene.tracker.pending, isTrue);
    await scene.tap('重试');
    await scene.tap('确认覆盖');
    expect(scene.tracker.retries, 1);
    expect(scene.tracker.pending, isFalse);
    expect(find.text('预览变更'), findsOneWidget);
  });

  _syncTest('无痕隐藏分集待办重试，仍可确认放弃', (tester, scene) async {
    scene.tracker.incognito = true;
    await scene.open(pending: true);
    expect(find.text('重试'), findsNothing);
    await scene.tap('放弃');
    await scene.tap('确认放弃');
    expect(scene.tracker.discards, 1);
    expect(scene.tracker.retries, 0);
  });

  _syncTest('分集待办点击时重新核对无痕，拒绝按旧设置重试', (tester, scene) async {
    await scene.open(pending: true);
    scene.tracker.incognito = true;
    expect(scene.service.settings.incognito, isFalse);
    await scene.tap('重试');
    expect(scene.tracker.retries, 0);
    expect(scene.tracker.discards, 0);
    expect(scene.tracker.pending, isTrue);
    expect(find.text('放弃'), findsOneWidget);
  });

  _syncTest('放弃待办二次确认，可取消且不触发重试', (tester, scene) async {
    await scene.open(pending: true);
    await scene.tap('放弃');
    await scene.tap('取消');
    expect(scene.tracker.discards, 0);
    await scene.tap('放弃');
    await scene.tap('确认放弃');
    expect(scene.tracker.discards, 1);
    expect(scene.tracker.retries, 0);
    expect(find.text('放弃'), findsNothing);
    expect(find.text('预览变更'), findsOneWidget);
  });
}
