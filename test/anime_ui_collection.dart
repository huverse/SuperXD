import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:superxd/domain/anime_models.dart';
import 'package:superxd/theme/campus_progress_ring.dart';
import 'package:superxd/toolbox/cinema/anime/anime_collection.dart';
import 'package:superxd/toolbox/cinema/anime/anime_detail_page.dart';
import 'package:superxd/toolbox/cinema/anime/anime_follow_view.dart';
import 'package:superxd/toolbox/cinema/anime/anime_history_view.dart';
import 'package:superxd/toolbox/cinema/anime/anime_service.dart';

import 'anime_ui_support.dart';
import 'text_fit_support.dart';

final _now = DateTime.utc(2025, 11);
final _subject = AnimeSubject(
  subjectId: 'local:sky',
  title: '合成的长片名在不同屏宽下应能正常展开阅读',
  ratingScore: 8.5,
  totalEpisodes: 56,
  updatedAt: _now,
);

class _CollectionWorkspace extends FakeAnimeWorkspace {
  final record = AnimeFollowRecord(
    subjectId: _subject.subjectId,
    status: AnimeFollowStatus.watching,
    score: 9,
    subject: _subject,
    updatedAt: _now,
  );

  @override
  Future<AnimeFollowRecord?> loadFollow(String subjectId) async => record;

  @override
  Future<List<AnimeFollowRecord>> listFollows([AnimeFollowQuery query = const AnimeFollowQuery()]) async => [record];

  @override
  Future<List<AnimeWatchProgress>> listHistory({String keyword = '', int offset = 0, int limit = 50}) async => [
    for (var i = 1; i <= 2; i++)
      AnimeWatchProgress(
        subjectId: _subject.subjectId,
        subject: _subject,
        episodeId: 'e$i',
        episodeNumber: i.toDouble(),
        sourceId: 'sample',
        roadKey: 'road',
        durationMs: 600000,
        positionMs: i == 1 ? 300000 : 599999,
        completed: i == 2,
        updatedAt: _now,
      ),
  ];
}

void _collectionCase(
  String description,
  Future<void> Function(WidgetTester, AnimeService, List<AnimePlayLaunchRequest>, Completer<void>?) check, {
  bool history = false,
  bool hold = false,
  bool withPlayer = true,
}) {
  testWidgets(description, (tester) async {
    final launches = <AnimePlayLaunchRequest>[];
    final pending = hold ? Completer<void>() : null;
    final service = AnimeService(
      workspace: _CollectionWorkspace(),
      onOpenPlayer: withPlayer ? (request) async {
        launches.add(request);
        await pending?.future;
      } : null,
    );
    try {
      expect(await service.load(), isTrue);
      await animePump(tester, Scaffold(
        body: ListenableBuilder(
          listenable: service,
          builder: (_, _) => history ? AnimeHistoryView(service: service) : AnimeFollowView(service: service),
        ),
      ));
      await check(tester, service, launches, pending);
    } finally {
      if (pending != null && !pending.isCompleted) pending.complete();
      await tester.pumpWidget(const SizedBox.shrink());
      await service.close();
    }
  });
}

void _checkLayout(WidgetTester tester) {
  expect(tester.takeException(), isNull);
  expect(scanTexts(tester).where((it) => it.kind.contains('clip')), isEmpty);
}

void main() => collectionTests();

void collectionTests() {
  _collectionCase('追番网格保持海报比例，360dp 大字号切换列表后展示个人评分', (tester, service, _, _) async {
    final size = tester.getSize(find.byType(AnimeCollectionCover));
    expect(size.height, closeTo(size.width * 1.5, .01));
    expect(find.text('8.5'), findsOneWidget);
    _checkLayout(tester);
    await tester.tap(find.byTooltip('切换到列表'));
    await tester.pumpAndSettle();
    expect(service.settings.followLayout, AnimeFollowLayout.list);
    expect(findDotted('8.5 分 · 共 56 集 · 我评 9 分'), findsOneWidget);
    _checkLayout(tester);
  });

  _collectionCase('点击本机追番海报进入对应详情', (tester, _, _, _) async {
    await tester.tap(find.byType(AnimeCollectionCover));
    await tester.pumpAndSettle();
    expect(tester.widget<AnimeDetailPage>(find.byType(AnimeDetailPage)).subject, same(_subject));
  });

  _collectionCase('历史按分集显示进度，360dp 大字号点标题只打开详情', (tester, _, launches, _) async {
    final bars = tester.widgetList<LinearProgressIndicator>(find.byType(LinearProgressIndicator));
    expect(bars.map((bar) => bar.value), [.5, 1]);
    expect(find.byTooltip('重新播放'), findsOneWidget);
    _checkLayout(tester);
    await tester.tap(find.text(_subject.title).first);
    await tester.pumpAndSettle();
    expect(find.byType(AnimeDetailPage), findsOneWidget);
    expect(launches, isEmpty);
  }, history: true);

  _collectionCase('历史续播在原按钮等待，连续点击仅发一次请求，返回后可重播', (tester, _, launches, pending) async {
    final resume = find.byTooltip('继续播放');
    await tester.tap(resume);
    await tester.pump();
    expect(find.byType(CampusProgressRing), findsOneWidget);
    await tester.tap(resume);
    await tester.tap(find.byTooltip('重新播放'));
    await tester.tap(find.text(_subject.title).first);
    await tester.tap(find.byTooltip('删除历史').first);
    await tester.pump();
    expect(launches, hasLength(1));
    expect(find.text('删除这条历史？'), findsNothing);
    expect(launches.single.progress?.episodeId, 'e1');
    expect(launches.single.resumeMs, 300000);
    pending!.complete();
    await tester.pumpAndSettle();
    expect(find.byType(CampusProgressRing), findsNothing);
    expect(find.byType(AnimeDetailPage), findsNothing);
    await tester.tap(find.byTooltip('重新播放'));
    await tester.pumpAndSettle();
    expect(launches, hasLength(2));
    expect(launches.last.progress?.episodeId, 'e2');
    expect(launches.last.resumeMs, 0);
  }, history: true, hold: true);

  _collectionCase('未接入播放器时点续播明确提示，关闭后恢复历史页操作', (tester, _, _, _) async {
    await tester.tap(find.byTooltip('继续播放'));
    await tester.pumpAndSettle();
    expect(find.text('暂时无法播放'), findsOneWidget);
    await tester.tap(find.text('知道了'));
    await tester.pumpAndSettle();
    expect(find.byType(CampusProgressRing), findsNothing);
    expect(find.byTooltip('继续播放'), findsOneWidget);
  }, history: true, withPlayer: false);
}
