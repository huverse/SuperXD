import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:superxd/domain/anime_models.dart';
import 'package:superxd/domain/anime_sync_models.dart';
import 'package:superxd/domain/campus_log.dart';
import 'package:superxd/theme/campus_glass_controls.dart';
import 'package:superxd/theme/campus_glass_menu.dart';
import 'package:superxd/theme/campus_palette.dart';
import 'package:superxd/theme/campus_theme.dart';
import 'package:superxd/toolbox/cinema/anime/anime_browse_port.dart';
import 'package:superxd/toolbox/cinema/anime/anime_detail_page.dart';
import 'package:superxd/toolbox/cinema/anime/anime_detail_rating.dart';
import 'package:superxd/toolbox/cinema/anime/anime_follow_sheet.dart';
import 'package:superxd/toolbox/cinema/anime/anime_service.dart';
import 'package:superxd/toolbox/cinema/anime/anime_sync_bangumi_port.dart';
import 'package:superxd/toolbox/cinema/anime/anime_timeline_view.dart';

import 'anime_ui_support.dart';
import 'text_fit_support.dart';

final _subject = AnimeSubject(
  subjectId: 'local:rain',
  title: '云上小镇',
  ratingScore: 7.6,
  votesCount: const {'1': 5, '8': 100, '10': 10},
  updatedAt: DateTime.utc(2026),
);

class _Workspace extends FakeAnimeWorkspace {
  AnimeFollowRecord? record;
  int writes = 0;
  bool failLoad = false;
  bool failSave = false;

  @override
  Future<AnimeFollowRecord?> loadFollow(String subjectId) async {
    if (failLoad) throw StateError('读取失败');
    return record?.subjectId == subjectId ? record : null;
  }

  @override
  Future<void> saveFollow(AnimeFollowRecord next) async {
    if (failSave) throw StateError('模拟保存失败');
    record = next;
    writes++;
  }

  @override
  Future<void> setFollowCustomGroup(String subjectId, String? group) async {
    if (subjectId != record?.subjectId) return;
    record = record!.copyWith(customGroup: group);
    writes++;
  }

  @override
  Future<void> deleteFollow(String subjectId) async {
    if (subjectId == record?.subjectId) record = null;
    writes++;
  }

  @override
  Future<List<AnimeFollowRecord>> listFollows([AnimeFollowQuery query = const AnimeFollowQuery()]) async => [
    if (record case final current? when query.status == null || current.status == query.status) current,
  ];
}

class _Tracker extends _Workspace implements AnimeTrackingPort {
  String? username = 'account-a';
  var overwrite = true;
  var fail = false;
  final pushes = <Set<int>>[];
  Completer<void>? preview;

  @override
  Future<AnimeTrackingAccount?> trackingAccount() async => username == null
      ? null
      : (nickname: '合成账号', username: username!, pkce: true, linkedFromShared: false, needsReauth: false, pending: null);

  @override
  Future<AnimeTrackingPreview> previewTracking(
    AnimeTrackingStrategy strategy, {
    AnimeCollectionLayer layer = AnimeCollectionLayer.status,
  }) async {
    expect(strategy, AnimeTrackingStrategy.localFirst);
    expect(layer, AnimeCollectionLayer.all);
    await preview?.future;
    final next = record!;
    final local = AnimeSyncCollection(
      subjectId: 42,
      status: next.status == AnimeFollowStatus.dropped ? AnimeSyncStatus.dropped : AnimeSyncStatus.watching,
      updatedAt: next.updatedAt,
      rate: next.score,
    );
    final other = AnimeSyncCollection(subjectId: 43, status: AnimeSyncStatus.wish, updatedAt: next.updatedAt);
    return (
      reviewOverwrites: {if (overwrite) 42},
      changes: [
        for (final item in [local, other])
          (title: '云上', local: item, remote: null, merged: item, direction: AnimeTrackingDirection.push),
      ],
      apply:
          (
            Set<int> selected,
            void Function(int) progress,
            bool Function() stopped, {
            Set<int> confirmedReviewOverwrites = const {},
          }) async {
            expect(confirmedReviewOverwrites, {if (overwrite) 42});
            pushes.add(selected);
            if (fail) throw StateError('提交超时');
          },
      episodes: (int id) async => throw UnimplementedError(),
    );
  }
}

class _TimelineTracker extends _Tracker implements AnimeBrowsePort {
  @override
  bool get autoBrowseAllowed => true;

  @override
  Future<AnimeCatalogCalendar<AnimeSubject>> calendar({
    int? year, int? quarter, bool refresh = false, bool userInitiated = true, Future<void>? cancel,
  }) async => AnimeCatalogCalendar({
    1: [AnimeSubject(subjectId: 'bgm:42', bangumiId: 42, title: _subject.title, updatedAt: _subject.updatedAt)],
  }, source: AnimeCatalogSource.next);
}

Future<_Tracker> _editor(WidgetTester tester, {String? user = 'account-a'}) async {
  final subject = AnimeSubject(
    subjectId: 'bgm:42',
    bangumiId: 42,
    title: _subject.title,
    updatedAt: _subject.updatedAt,
  );
  final workspace = _Tracker()..username = user;
  workspace.record = AnimeFollowRecord(
    subjectId: subject.subjectId,
    subject: subject,
    status: AnimeFollowStatus.watching,
    updatedAt: subject.updatedAt,
  );
  final service = AnimeService(workspace: workspace);
  addTearDown(service.dispose);
  await service.load();
  await animePump(
    tester,
    Scaffold(
      body: Center(
        child: AnimeFollowPill(service: service, subject: subject, iconOnly: true),
      ),
    ),
  );
  await _tap(tester, find.byTooltip('追番状态 · 在看'));
  return workspace;
}

Future<_Workspace> _open(
  WidgetTester tester, {
  bool followed = true,
  bool failLoad = false,
  int score = 0,
  double width = 360,
}) async {
  final workspace = _Workspace()..failLoad = failLoad;
  if (followed) {
    workspace.record = AnimeFollowRecord(
      subjectId: _subject.subjectId,
      status: AnimeFollowStatus.watching,
      subject: _subject,
      score: score,
      customGroup: '本季',
      updatedAt: _subject.updatedAt,
    );
  }
  final service = AnimeService(workspace: workspace);
  addTearDown(service.dispose);
  expect(await service.load(), isTrue);
  await animePump(tester, AnimeDetailPage(service: service, subject: _subject), width: width);
  return workspace;
}

Future<void> _tap(WidgetTester tester, Finder target) async {
  await tester.ensureVisible(target);
  await tester.pumpAndSettle();
  await tester.tap(target);
  await tester.pumpAndSettle();
}

Finder _inSheet(String label) => find.descendant(of: find.byType(AnimeFollowSheet), matching: find.text(label));
Future<void> _score(WidgetTester tester, int score) => _tap(tester, _inSheet('$score'));

List<String> _captureErrors() {
  final previous = campusLog;
  final logs = <String>[];
  addTearDown(() => campusLog = previous);
  campusLog = logs.add;
  return logs;
}

void main() => detailFollowTests();

void detailFollowTests() {
  testWidgets('时间表隐藏已抛弃卡片后仍提交所选 Bangumi 同步', (tester) async {
    final workspace = _TimelineTracker()..overwrite = false;
    final pending = workspace.preview = Completer<void>();
    final service = AnimeService(workspace: workspace);
    addTearDown(service.dispose);
    expect(await service.load(), isTrue);
    await animePump(tester, AnimeTimelineView(
      service: service, now: DateTime.utc(2026, 5, 4), onShowWatching: () {},
    ), scale: 1);
    await _tap(tester, find.byTooltip('排序与筛选'));
    await _tap(tester, find.text('隐藏已抛弃的番'));
    await _tap(tester, find.text('查看 1 部'));
    await _tap(tester, find.byTooltip('加入追番'));
    await _tap(tester, _inSheet('抛弃'));
    await _tap(tester, _inSheet('同步到 Bangumi'));
    await _tap(tester, _inSheet('保存'));
    expect(workspace.record?.status, AnimeFollowStatus.dropped);
    expect(find.text(_subject.title), findsNothing);
    expect(workspace.pushes, isEmpty);
    pending.complete();
    await tester.pumpAndSettle();
    expect(workspace.pushes.single, {42});
  });

  testWidgets('评分条八套底色使用白字，播放器图标入口保留完整状态和评分', (tester) async {
    final workspace = _Workspace()
      ..record = AnimeFollowRecord(
        subjectId: _subject.subjectId,
        subject: _subject,
        status: AnimeFollowStatus.watching,
        score: 8,
        updatedAt: _subject.updatedAt,
      );
    final service = AnimeService(workspace: workspace);
    addTearDown(service.dispose);
    for (final palette in [...CampusPalette.values, ...CampusPalette.darkValues]) {
      await tester.pumpWidget(MaterialApp(
        key: ValueKey(palette),
        theme: campusTheme(palette: palette),
        home: Scaffold(
          body: Center(child: AnimeFollowPill(service: service, subject: _subject, iconOnly: true)),
        ),
      ));
      await tester.pumpAndSettle();
      final button = find.byTooltip('追番状态 · 在看 · 8 分');
      expect(tester.getSize(button), const Size.square(48));
      expect(find.text('在看 · 8 分'), findsNothing);
      await _tap(tester, button);
      final number = _inSheet('8');
      final ink = tester.widget<Text>(number).style!.color!;
      final box = tester.element(number).findAncestorWidgetOfExactType<DecoratedBox>()!;
      final fill = (box.decoration as ShapeDecoration).color!;
      expect(fill, palette.accent);
      expect(ink, Colors.white);
      final contrast = (ink.computeLuminance() + .05) / (fill.computeLuminance() + .05);
      expect(contrast, greaterThanOrEqualTo(4.5), reason: '${palette.label} ${palette.brightness}');
      await _tap(tester, find.text('保存'));
    }
    expect(workspace.writes, 0);
  });

  testWidgets('窄屏优先省略追番评分，保留读屏评分和番源文字', (tester) async {
    await _open(tester, score: 10, width: 320);
    final pill = find.byType(AnimeFollowPill);
    expect(tester.widget<AnimeFollowPill>(pill).hideScore, isTrue);
    final status = find.descendant(of: pill, matching: find.text('在看'));
    expect(tester.widget<Text>(status).semanticsLabel, '在看 · 10 分');
    expect(find.text('番源'), findsOneWidget);
    expect(tester.getRect(pill).right, lessThan(tester.getRect(find.byTooltip('番源')).left));
    tester.view.physicalSize = const Size(600, 800);
    await tester.pumpAndSettle();
    expect(find.text('在看 · 10 分'), findsOneWidget);
    expect(find.text('番源'), findsOneWidget);
  });

  testWidgets('一键加入想看，提示条能改状态，窄屏五种状态可换行选择，重复点选不重写', (tester) async {
    final workspace = await _open(tester, followed: false);
    expect(find.byType(CampusGlassChip), findsNothing);
    await _tap(tester, find.text('加入追番'));
    expect(workspace.record?.status, AnimeFollowStatus.wish);
    expect(find.text('已加入想看'), findsOneWidget);
    await _tap(tester, find.text('改状态'));
    expect(find.text('同步到 Bangumi'), findsNothing);
    for (final status in AnimeFollowStatus.values.skip(1)) {
      final chip = find.widgetWithText(CampusGlassChip, status.label);
      await _tap(tester, chip);
      expect(tester.widget<CampusGlassChip>(chip).selected, isTrue);
      await _tap(tester, chip);
      await _tap(tester, find.text('保存'));
      expect(workspace.record?.status, status);
      expect(workspace.record?.subject, same(_subject));
      await _tap(tester, find.text(status.label));
    }
    await _tap(tester, find.text('保存'));
    expect(workspace.writes, 6);
    expect(tester.takeException(), isNull);
  });

  testWidgets('新建分组只改本地归类，保留跨端版本时刻', (tester) async {
    final workspace = await _open(tester);
    final before = workspace.record!;
    await _tap(tester, find.text('在看'));
    await _tap(tester, find.byTooltip('新建分组'));
    await tester.enterText(find.byType(TextFormField).last, '春季');
    await _tap(tester, find.text('添加'));
    expect(workspace.writes, 0);
    await _tap(tester, find.text('保存'));
    expect(workspace.record!.customGroup, '春季');
    expect(workspace.record!.updatedAt, before.updatedAt);
    expect(workspace.writes, 1);
  });

  testWidgets('评分整条可读屏调节，按实际宽度拖动选分，重复点选清零', (tester) async {
    final workspace = await _open(tester);
    await _tap(tester, find.text('在看'));
    final bar = find.bySemanticsLabel('个人评分');
    expect(tester.getSize(bar).height, greaterThanOrEqualTo(48));
    final rect = tester.getRect(bar);
    final finger = await tester.startGesture(Offset(rect.left + 2, rect.center.dy));
    await finger.moveTo(Offset(rect.right - 2, rect.center.dy));
    await tester.pump();
    await finger.up();
    await tester.pumpAndSettle();
    expect(find.text('超神作'), findsOneWidget);
    await _score(tester, 10);
    expect(find.text('未评分'), findsOneWidget);
    await _tap(tester, find.text('保存'));
    expect(workspace.writes, 0);
  });

  testWidgets('移除追番须确认，取消时保留记录，移除后可恢复原评价与分组', (tester) async {
    final workspace = await _open(tester, score: 8);
    final before = workspace.record!;
    await _tap(tester, find.text('在看 · 8 分'));
    for (final confirm in [false, true]) {
      await _tap(tester, find.byTooltip('追番操作'));
      await _tap(tester, find.text('移除追番'));
      expect(find.text('移除追番？'), findsOneWidget);
      expect(find.textContaining('观看记录保留'), findsOneWidget);
      expect(workspace.writes, 0);
      await _tap(tester, find.text(confirm ? '移除追番' : '取消'));
      expect(workspace.record == null, confirm);
    }
    expect(workspace.writes, 1);
    expect(find.text('加入追番'), findsOneWidget);
    await _tap(tester, find.text('撤销'));
    expect(workspace.record!.sameRevision(before), isTrue);
  });

  testWidgets('T10 追番保存失败时状态、评分、吐槽、标签及分组均保留，修复后原地重试', (tester) async {
    final workspace = await _open(tester);
    await _tap(tester, find.text('在看'));
    await _tap(tester, _inSheet('搁置'));
    await _score(tester, 9);
    await tester.enterText(find.byType(TextFormField).first, '留待周末');
    await tester.enterText(find.byType(TextFormField).last, '校园');
    await _tap(tester, find.byTooltip('添加标签'));
    await tester.enterText(find.byType(TextFormField).last, '漫改');
    await _tap(tester, find.byType(CampusMenuField<String>));
    await _tap(tester, find.text('未分组'));
    final logs = _captureErrors();
    workspace.failSave = true;
    await _tap(tester, find.text('保存'));
    expect(find.textContaining('保存失败'), findsOneWidget);
    expect(logs, contains(contains('action=save_follow errorType=StateError')));
    expect(logs.join(), isNot(contains('留待周末')));
    expect(tester.widget<CampusGlassChip>(find.widgetWithText(CampusGlassChip, '搁置')).selected, isTrue);
    expect(find.text('神作'), findsOneWidget);
    expect(find.text('留待周末'), findsOneWidget);
    expect(find.text('校园'), findsOneWidget);
    expect(find.text('漫改'), findsOneWidget);
    expect(find.text('未分组'), findsOneWidget);
    expect(workspace.writes, 0);
    workspace.failSave = false;
    await _tap(tester, find.text('保存'));
    final record = workspace.record!;
    expect(record.comment, '留待周末');
    expect(record.tags, ['校园', '漫改']);
    expect(record.customGroup, '');
    expect(record.score, 9);
    expect(record.status, AnimeFollowStatus.onHold);
    expect(workspace.writes, 1);
  });

  testWidgets('遮罩、拖动及返回都须确认，未保存的草稿在同一工作区按番剧恢复', (tester) async {
    final workspace = await _open(tester);
    await _tap(tester, find.text('在看'));
    await _score(tester, 8);
    await tester.enterText(find.byType(TextFormField).first, '待补');
    await tester.pumpAndSettle();
    await tester.tapAt(const Offset(16, 20));
    await tester.pumpAndSettle();
    expect(find.text('放弃修改？'), findsOneWidget);
    await _tap(tester, find.text('继续编辑'));
    await tester.drag(find.text('我的追番'), const Offset(0, 200));
    await tester.pumpAndSettle();
    expect(find.text('放弃修改？'), findsOneWidget);
    await _tap(tester, find.text('继续编辑'));
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(find.text('放弃修改？'), findsOneWidget);
    await _tap(tester, find.text('放弃修改'));
    expect(workspace.writes, 0);
    final pill = tester.widget<AnimeFollowPill>(find.byType(AnimeFollowPill));
    final other = AnimeSubject(subjectId: 'local:else', title: '海边', updatedAt: DateTime.utc(2026));
    final result = showAnimeFollowSheet(tester.element(find.byType(AnimeFollowPill)), pill.service, other);
    await tester.pumpAndSettle();
    expect(find.text('待补'), findsNothing);
    await _tap(tester, find.byTooltip('关闭'));
    expect(await result, isFalse);
    await _tap(tester, find.text('在看'));
    expect(find.text('待补'), findsOneWidget);
    expect(find.text('力荐'), findsOneWidget);
    await _tap(tester, find.text('保存'));
    expect(workspace.record!.comment, '待补');
  });

  testWidgets('T18 仅绑定可用账号才显示同步开关，换号不得推送到另一个账号', (tester) async {
    final workspace = await _editor(tester, user: null);
    expect(find.text('同步到 Bangumi'), findsNothing);
    await _tap(tester, find.byTooltip('关闭'));
    workspace.username = 'account-a';
    await _tap(tester, find.byTooltip('追番状态 · 在看'));
    await _score(tester, 7);
    await _tap(tester, find.text('同步到 Bangumi'));
    final logs = _captureErrors();
    workspace.username = 'account-b';
    await _tap(tester, find.text('保存'));
    expect(workspace.record?.score, 7);
    expect(workspace.pushes, isEmpty);
    expect(logs.join(), isNot(contains('account-b')));
    expect(find.text('已存在本机，同步失败'), findsOneWidget);
  });

  testWidgets('覆盖远端评价须确认，只提交当前番剧且失败不回滚本机', (tester) async {
    final workspace = await _editor(tester);
    await _score(tester, 6);
    await _tap(tester, find.text('同步到 Bangumi'));
    await _tap(tester, find.text('保存'));
    expect(find.text('覆盖远端已有评价？'), findsOneWidget);
    expect(workspace.pushes, isEmpty);
    expect(workspace.record?.score, 6);
    final logs = _captureErrors();
    workspace.fail = true;
    await _tap(tester, find.text('确认覆盖'));
    expect(workspace.pushes.single, {42});
    expect(logs, contains(contains('action=sync_follow errorType=StateError')));
    expect(find.text('已存在本机，同步失败'), findsOneWidget);
    expect(workspace.record?.score, 6);
    expect(find.byType(AnimeFollowSheet), findsNothing);
  });

  testWidgets('读取失败时不会覆盖旧追番，重试恢复状态', (tester) async {
    final logs = _captureErrors();
    final workspace = await _open(tester, failLoad: true);
    expect(logs, contains(contains('action=subject_follow errorType=StateError')));
    expect(logs.join(), isNot(contains(_subject.title)));
    expect(find.text('读取追番失败'), findsOneWidget);
    expect(find.text('在看'), findsNothing);
    workspace.failLoad = false;
    await tester.tap(find.text('重试'));
    await tester.pumpAndSettle();
    expect(find.text('在看'), findsOneWidget);
    expect(workspace.writes, 0);
  });

  testWidgets('评分、吐槽和标签一起保存，去重后保留分组与追番状态', (tester) async {
    final workspace = await _open(tester);
    await _tap(tester, find.text('在看'));
    await _score(tester, 8);
    await tester.enterText(find.byType(TextFormField).first, '喜欢转场');
    await tester.enterText(find.byType(TextFormField).last, '原创, 校园，原创、日常');
    await _tap(tester, find.text('保存'));
    final record = workspace.record!;
    expect(record.score, 8);
    expect(record.comment, '喜欢转场');
    expect(record.tags, ['原创', '校园', '日常']);
    expect(record.customGroup, '本季');
    expect(record.status, AnimeFollowStatus.watching);
    expect(record.updatedAt.isUtc, isTrue);
    expect(find.text('在看 · 8 分'), findsOneWidget);
    await _tap(tester, find.text('在看 · 8 分'));
    expect(find.text('喜欢转场'), findsOneWidget);
    await _score(tester, 8);
    expect(find.text('未评分'), findsOneWidget);
    await _tap(tester, find.text('保存'));
    expect(workspace.record?.score, 0);
    expect(workspace.record?.tags, record.tags);
  });

  testWidgets('旧评分越界需重新选择，不静默改成未评分', (tester) async {
    final workspace = await _open(tester, score: 11, width: 390);
    await _tap(tester, find.text('在看 · 11 分'));
    await _tap(tester, find.text('保存'));
    expect(workspace.writes, 0);
    expect(find.text('保存'), findsOneWidget);
    await _score(tester, 7);
    await _tap(tester, find.text('保存'));
    expect(workspace.record?.score, 7);
  });

  testWidgets('输入链接或媒体名时保留编辑框，不写入无法备份的评价', (tester) async {
    final workspace = await _open(tester);
    await _tap(tester, find.text('在看'));
    final tags = find.byType(TextFormField).last;
    final comment = find.byType(TextFormField).first;
    await tester.enterText(comment, 'https://example.test');
    await tester.enterText(tags, '合成.mp4');
    await _tap(tester, find.text('保存'));
    expect(workspace.writes, 0);
    expect(find.textContaining('请移除'), findsNWidgets(2));
    await tester.enterText(comment, '合成短评');
    await tester.enterText(tags, '日常');
    await _tap(tester, find.text('保存'));
    expect(workspace.writes, 1);
    expect(workspace.record?.comment, '合成短评');
    expect(workspace.record?.tags, ['日常']);
  });

  testWidgets('吐槽 380 字及标签 10 项边界，拦截超限标签后可修改保存', (tester) async {
    final workspace = await _open(tester);
    await _tap(tester, find.text('在看'));
    final labels = List.generate(11, (i) => '组$i');
    final tags = find.byType(TextFormField).last;
    await tester.enterText(tags, labels.join(','));
    await _tap(tester, find.text('保存'));
    expect(find.text('标签最多 10 个'), findsOneWidget);
    await tester.enterText(tags, '长' * 11);
    await _tap(tester, find.text('保存'));
    expect(find.text('每个标签限 10 字'), findsOneWidget);
    expect(workspace.writes, 0);
    await tester.enterText(tags, labels.take(10).join(','));
    await tester.enterText(find.byType(TextFormField).first, '评' * 381);
    await _tap(tester, find.text('保存'));
    expect(workspace.record?.comment, '评' * 380);
    expect(workspace.record?.tags, labels.take(10));
  });

  testWidgets('复合字素按同步口径校验码点数，取消编辑不写回', (tester) async {
    final workspace = await _open(tester);
    await _tap(tester, find.text('在看'));
    await tester.enterText(find.byType(TextFormField).first, 'e\u0301' * 191);
    await _tap(tester, find.text('保存'));
    expect(find.text('吐槽最多 380 字'), findsOneWidget);
    await _tap(tester, find.byTooltip('关闭'));
    await _tap(tester, find.text('放弃修改'));
    expect(workspace.writes, 0);
  });

  testWidgets('360dp 及 1.3 倍字号展示十档评分分布，缺失档补零', (tester) async {
    await _open(tester, score: 8);
    final chart = find.byType(AnimeRatingChart);
    await tester.ensureVisible(chart);
    await tester.pumpAndSettle();
    expect(find.text('评分分布'), findsOneWidget);
    expect(find.text('我的评分'), findsOneWidget);
    expect(find.text('115 人评分'), findsOneWidget);
    final bars = find.descendant(of: chart, matching: find.byType(Tooltip));
    expect(bars, findsNWidgets(10));
    expect(find.byTooltip('1 分，5 票'), findsOneWidget);
    expect(find.byTooltip('2 分，0 票'), findsOneWidget);
    expect(find.byTooltip('8 分，100 票'), findsOneWidget);
    expect(find.byTooltip('10 分，10 票'), findsOneWidget);
    expect(scanTexts(tester).where((it) => it.kind.contains('clip')), isEmpty);
    expect(tester.takeException(), isNull);
  });
}
