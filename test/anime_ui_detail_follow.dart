import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:superxd/domain/anime_models.dart';
import 'package:superxd/domain/campus_log.dart';
import 'package:superxd/theme/campus_glass_controls.dart';
import 'package:superxd/theme/campus_glass_menu.dart';
import 'package:superxd/toolbox/cinema/anime/anime_detail_page.dart';
import 'package:superxd/toolbox/cinema/anime/anime_detail_rating.dart';
import 'package:superxd/toolbox/cinema/anime/anime_service.dart';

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

  @override
  Future<AnimeFollowRecord?> loadFollow(String subjectId) async {
    if (failLoad) throw StateError('读取失败');
    return record;
  }

  @override
  Future<void> saveFollow(AnimeFollowRecord next) async {
    record = next;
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

Future<_Workspace> _open(WidgetTester tester, {bool followed = true, bool failLoad = false, int score = 0}) async {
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
  await animePump(tester, AnimeDetailPage(service: service, subject: _subject));
  return workspace;
}

Future<void> _tap(WidgetTester tester, Finder target) async {
  await tester.ensureVisible(target);
  await tester.pumpAndSettle();
  await tester.tap(target);
  await tester.pumpAndSettle();
}

void main() => detailFollowTests();

void detailFollowTests() {
  testWidgets('详情五态追番在窄屏逐一切换，重复点选不重写', (tester) async {
    final workspace = await _open(tester, followed: false);
    expect(find.text('我的评价'), findsNothing);
    for (final status in AnimeFollowStatus.values.skip(1)) {
      final chip = find.widgetWithText(CampusGlassChip, status.label);
      await _tap(tester, chip);
      expect(workspace.record?.status, status);
      expect(workspace.record?.subject, same(_subject));
      expect(tester.widget<CampusGlassChip>(chip).selected, isTrue);
      await _tap(tester, chip);
    }
    expect(workspace.writes, 5);
    expect(tester.takeException(), isNull);
  });

  testWidgets('详情取消追番必须二次确认，点取消保留记录', (tester) async {
    final workspace = await _open(tester);
    for (final confirm in [false, true]) {
      await _tap(tester, find.byType(CampusMenuButton));
      await _tap(tester, find.text('取消追番'));
      expect(find.text('取消追番？'), findsOneWidget);
      expect(workspace.writes, 0);
      await _tap(tester, find.text(confirm ? '取消追番' : '取消'));
      expect(workspace.record == null, confirm);
    }
    expect(workspace.writes, 1);
    expect(find.text('我的评价'), findsNothing);
  });

  testWidgets('读取失败时不会覆盖旧追番，重试恢复状态', (tester) async {
    final previous = campusLog;
    final logs = <String>[];
    addTearDown(() => campusLog = previous);
    campusLog = logs.add;
    final workspace = await _open(tester, failLoad: true);
    expect(logs, contains(contains('action=subject_follow errorType=StateError')));
    expect(logs.join(), isNot(contains(_subject.title)));
    expect(find.text('读取追番失败'), findsOneWidget);
    expect(find.text('在看'), findsNothing);
    workspace.failLoad = false;
    await _tap(tester, find.text('重试'));
    expect(tester.widget<CampusGlassChip>(find.widgetWithText(CampusGlassChip, '在看')).selected, isTrue);
    expect(workspace.writes, 0);
  });

  testWidgets('评分、吐槽和标签一起保存，去重后保留分组与追番状态', (tester) async {
    final workspace = await _open(tester);
    await _tap(tester, find.text('我的评价'));
    await _tap(tester, find.text('未评分'));
    await _tap(tester, find.text('8 分'));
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
    expect(find.text('我的评价 8 分'), findsOneWidget);
    await _tap(tester, find.text('我的评价 8 分'));
    expect(find.text('喜欢转场'), findsOneWidget);
    await _tap(tester, find.text('8 分'));
    await _tap(tester, find.text('未评分'));
    await _tap(tester, find.text('保存'));
    expect(workspace.record?.score, 0);
    expect(workspace.record?.tags, record.tags);
  });

  testWidgets('旧评分越界需重新选择，不静默改成未评分', (tester) async {
    final workspace = await _open(tester, score: 11);
    await _tap(tester, find.text('我的评价 11 分'));
    await _tap(tester, find.text('保存'));
    expect(workspace.writes, 0);
    expect(find.text('保存'), findsOneWidget);
    await _tap(tester, find.byType(CampusMenuField<int>));
    await _tap(tester, find.text('7 分'));
    await _tap(tester, find.text('保存'));
    expect(workspace.record?.score, 7);
  });

  testWidgets('输入链接或媒体名时保留编辑框，不写入无法备份的评价', (tester) async {
    final workspace = await _open(tester);
    await _tap(tester, find.text('我的评价'));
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
    await _tap(tester, find.text('我的评价'));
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
    await _tap(tester, find.text('我的评价'));
    await tester.enterText(find.byType(TextFormField).first, 'e\u0301' * 191);
    await _tap(tester, find.text('保存'));
    expect(find.text('吐槽最多 380 字'), findsOneWidget);
    await _tap(tester, find.text('取消'));
    expect(workspace.writes, 0);
  });

  testWidgets('360dp 及 1.3 倍字号展示十档评分分布，缺失档补零', (tester) async {
    await _open(tester);
    final chart = find.byType(AnimeRatingChart);
    await tester.ensureVisible(chart);
    await tester.pumpAndSettle();
    expect(find.text('评分分布'), findsOneWidget);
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
