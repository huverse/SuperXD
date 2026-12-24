import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/semantics.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:superxd/domain/anime_models.dart';
import 'package:superxd/domain/anime_workspace_port.dart';
import 'package:superxd/domain/campus_clock.dart';
import 'package:superxd/theme/campus_glass_button.dart';
import 'package:superxd/theme/campus_progress_ring.dart';
import 'package:superxd/theme/campus_segmented.dart';
import 'package:superxd/theme/campus_transitions.dart';
import 'package:superxd/toolbox/cinema/anime/anime_collection.dart';
import 'package:superxd/toolbox/cinema/anime/anime_detail_page.dart';
import 'package:superxd/toolbox/cinema/anime/anime_downloads_port.dart';
import 'package:superxd/toolbox/cinema/anime/anime_extensions_port.dart';
import 'package:superxd/toolbox/cinema/anime/anime_follow_view.dart';
import 'package:superxd/toolbox/cinema/anime/anime_history_view.dart';
import 'package:superxd/toolbox/cinema/anime/anime_poster_card.dart';
import 'package:superxd/toolbox/cinema/anime/anime_service.dart';
import 'package:superxd/toolbox/cinema/anime/anime_source_sheet.dart';
import 'package:superxd/toolbox/cinema/anime/anime_sync_bangumi_port.dart';
import 'package:superxd/toolbox/cinema/anime/anime_ui_kit.dart';
import 'package:superxd/toolbox/toolbox_image.dart';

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

class _EmptyTracker extends FakeAnimeWorkspace implements AnimeTrackingPort {
  @override
  Future<AnimeTrackingAccount?> trackingAccount() async => null;
}

class _CollectionWorkspace extends FakeAnimeWorkspace
    implements AnimeUndoPort, AnimeDownloadsPort, AnimeOfflineIndexPort, AnimeExtensionsPort {
  _CollectionWorkspace({required bool allStates, required int episodes, required this.sourceRemoved}) {
    for (final status in allStates ? AnimeFollowStatus.values.skip(1) : [AnimeFollowStatus.watching]) {
      final subject = status == AnimeFollowStatus.watching
          ? _subject
          : AnimeSubject(subjectId: 'local:${status.name}', title: '合成番剧${status.label}', updatedAt: _now);
      follows[subject.subjectId] = AnimeFollowRecord(
        subjectId: subject.subjectId,
        status: status,
        score: 9,
        subject: subject,
        updatedAt: _now,
      );
    }
    // 同一个 UTC 日期，分属校园时区的两天。同步更新时刻与播放时刻也不同。
    if (episodes > 0) {
      final midnight = campusMoment('2025-11-01', 0);
      for (var i = 1; i <= episodes; i++) {
        records['e$i'] = AnimeWatchProgress(
          subjectId: _subject.subjectId,
          subject: _subject,
          episodeId: 'e$i',
          episodeNumber: i.toDouble(),
          sourceId: 'sample',
          roadKey: 'road:0',
          durationMs: 600000,
          positionMs: i == 1 ? 300000 : 599999,
          completed: i == 2,
          lastPlayedAt: midnight.add(Duration(minutes: i == 1 ? 1 : 1 - i)),
          updatedAt: _now,
        );
      }
    }
  }

  final bool sourceRemoved;

  @override
  Future<List<AnimeExtensionItem>> installedSources() async =>
      sourceRemoved ? [] : const [AnimeExtensionItem(id: 'sample', name: '合成番源', enabled: true)];

  final follows = <String, AnimeFollowRecord>{};
  final records = <String, AnimeWatchProgress>{};

  @override
  Future<AnimeWorkspaceStats> stats() async => AnimeWorkspaceStats(
    followCount: follows.length,
    watchingCount: follows.values.where((row) => row.status == AnimeFollowStatus.watching).length,
  );

  @override
  Future<AnimeFollowRecord?> loadFollow(String subjectId) async => follows[subjectId];

  @override
  Future<List<AnimeFollowRecord>> listFollows([AnimeFollowQuery query = const AnimeFollowQuery()]) async => follows
      .values
      .where((row) => query.status == null || query.status == row.status)
      .where((row) => query.customGroup == null || query.customGroup == row.customGroup)
      .where((row) => row.subject!.title.contains(query.keyword))
      .skip(query.offset)
      .take(query.limit)
      .toList();

  @override
  Future<Map<AnimeFollowStatus?, int>> countFollowsByStatus() async => {
    null: follows.length,
    for (final status in AnimeFollowStatus.values.skip(1))
      status: follows.values.where((row) => row.status == status).length,
  };

  @override
  Future<List<String>> listCustomGroups() async =>
      follows.values.map((row) => row.customGroup).where((group) => group.isNotEmpty).toSet().toList();

  @override
  Future<void> saveFollow(AnimeFollowRecord record) async => follows[record.subjectId] = record;

  @override
  Future<void> batchUpdateFollows(Iterable<String> subjectIds, {AnimeFollowStatus? status, String? customGroup}) async {
    for (final id in subjectIds) {
      follows[id] = follows[id]!.copyWith(status: status, customGroup: customGroup);
    }
  }

  @override
  Future<void> batchDeleteFollows(Iterable<String> subjectIds) async {
    for (final id in subjectIds) {
      follows.remove(id);
    }
  }

  @override
  Future<void> renameCustomGroup(String group, String newGroup) =>
      batchUpdateFollows(follows.keys.where((id) => follows[id]!.customGroup == group), customGroup: newGroup);

  @override
  Future<void> deleteCustomGroup(String group) => renameCustomGroup(group, '');

  @override
  Future<List<AnimeWatchProgress>> listHistory({String keyword = '', int offset = 0, int limit = 50}) async {
    final rows =
        records.values.where((row) => row.subject!.title.contains(keyword) || row.subjectId.contains(keyword)).toList()
          ..sort((a, b) => b.lastPlayedAt!.compareTo(a.lastPlayedAt!));
    return rows.skip(offset).take(limit).toList();
  }

  @override
  Future<AnimeWatchProgress?> loadProgress(String subjectId, String episodeId) async =>
      records[episodeId]?.subjectId == subjectId ? records[episodeId] : null;

  @override
  Future<void> deleteHistory(String subjectId, String episodeId) async {
    if (records[episodeId]?.subjectId == subjectId) records.remove(episodeId);
  }

  @override
  Future<void> restoreDeletedHistory(AnimeWatchProgress progress) async => records[progress.episodeId] = progress;

  @override
  Future<void> clearHistory() async => records.clear();

  @override
  Future<void> downloadsReady({bool retry = false}) async {}

  @override
  Stream<void> get downloadChanges => const Stream.empty();

  @override
  List<AnimeDownloadItem> get downloadTasks => const [];

  @override
  AnimeOfflineIndex get offlineIndex => (
    hasSubject: (id) => id == _subject.subjectId,
    hasEpisode: (row) => row.subjectId == _subject.subjectId && row.episodeId == 'e2',
  );
}

void _collectionCase(
  String description,
  Future<void> Function(WidgetTester, AnimeService, List<AnimePlayLaunchRequest>, Completer<void>?) check, {
  bool history = false,
  bool hold = false,
  bool withPlayer = true,
  bool allStates = false,
  int? episodes,
  bool sourceRemoved = false,
}) {
  testWidgets(description, (tester) async {
    final launches = <AnimePlayLaunchRequest>[];
    final pending = hold ? Completer<void>() : null;
    final service = AnimeService(
      workspace: _CollectionWorkspace(
        allStates: allStates,
        episodes: episodes ?? (history ? 2 : 0),
        sourceRemoved: sourceRemoved,
      ),
      onOpenPlayer: withPlayer
          ? (request) async {
              launches.add(request);
              await pending?.future;
            }
          : null,
    );
    try {
      expect(await service.load(), isTrue);
      await animePump(
        tester,
        ListenableBuilder(
          listenable: service,
          builder: (_, _) => history ? AnimeHistoryView(service: service) : AnimeFollowView(service: service),
        ),
      );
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

Future<void> _tap(WidgetTester tester, Finder target) async {
  await tester.tap(target);
  await tester.pumpAndSettle();
}

Future<void> _chooseLayout(WidgetTester tester, String name) async {
  await _tap(tester, find.byTooltip('追番布局'));
  await _tap(tester, find.text(name));
}

Finder get _tabs => find.byType(CampusTabs<AnimeFollowStatus?>);
Finder _tab(String label) => find.descendant(of: _tabs, matching: find.text(label));

Finder get _confirmation {
  final button = find.descendant(of: find.byType(CampusGlassDialog), matching: find.byType(FilledButton));
  expect(button, findsOneWidget);
  return button;
}

void main() => collectionTests();

void collectionTests() {
  _collectionCase('T3 追番六栏在 360dp 大字号独占整行，逐页滑动后选中标签与数量完整可见', (tester, _, _, _) async {
    expect(tester.getSize(_tabs).width, 360);
    final pages = find.byType(PageView);
    final statuses = [null, ...AnimeFollowStatus.values.skip(1)];
    for (final (index, status) in statuses.indexed) {
      if (index > 0) {
        await tester.drag(pages, const Offset(-290, 0));
        await tester.pumpAndSettle();
      }
      final tabs = tester.widget<CampusTabs<AnimeFollowStatus?>>(_tabs);
      expect(tabs.selected, status);
      expect(tabs.controller!.page, index);
      final label = status?.label ?? '全部';
      final name = _tab(label);
      final badge = status == null ? '5' : '1';
      final count = find.descendant(
        of: find.ancestor(of: name, matching: find.byType(Row)).first,
        matching: find.text(badge),
      );
      expect(name.hitTestable(), findsOneWidget);
      expect(tester.getRect(name).left, greaterThanOrEqualTo(0));
      expect(tester.getRect(count).right, lessThanOrEqualTo(360));
      expect(scanTexts(tester).where((it) => it.text == label || it.text == badge), isEmpty);
      _checkLayout(tester);
    }
    await tester.drag(_tabs, const Offset(500, 0));
    await tester.pumpAndSettle();
    await _tap(tester, _tab('全部'));
    expect(tester.widget<CampusTabs<AnimeFollowStatus?>>(_tabs).selected, isNull);
  }, allStates: true);

  _collectionCase('追番网格保持海报比例，列表显示个人评分，纯封面隐藏文字并能轮换回网格', (tester, service, _, _) async {
    final size = tester.getSize(find.byType(AnimePosterImage));
    expect(size.height, closeTo(size.width * 1.5, .01));
    expect(find.text('8.5'), findsOneWidget);
    _checkLayout(tester);
    await _chooseLayout(tester, '列表');
    expect(service.settings.followLayout, AnimeFollowLayout.list);
    expect(tester.getSize(find.byType(AnimeCollectionCover)), const Size(56, 84));
    expect(findDotted('8.5 分 · 共 56 集 · 我评 9 分'), findsOneWidget);
    _checkLayout(tester);
    await _chooseLayout(tester, '纯封面');
    expect(service.settings.followLayout, AnimeFollowLayout.cover);
    expect(find.byType(AnimePosterImage), findsOneWidget);
    expect(find.text(_subject.title), findsNothing);
    await _chooseLayout(tester, '网格');
    expect(service.settings.followLayout, AnimeFollowLayout.grid);
    expect(find.text(_subject.title), findsOneWidget);
  });

  _collectionCase('追番列表中段切网格保留首个可见项，全选覆盖未展开的下一页', (tester, service, _, _) async {
    for (var i = 1; i <= AnimeShelf.pageSize; i++) {
      final id = 'local:series$i';
      await service.workspace.saveFollow(
        AnimeFollowRecord(
          subjectId: id,
          subject: AnimeSubject(subjectId: id, title: '合成剧目 $i', updatedAt: _now),
          status: AnimeFollowStatus.watching,
          updatedAt: _now,
        ),
      );
    }
    expect(await service.load(), isTrue);
    await tester.pumpAndSettle();
    final shelf = service.followShelf(null);
    expect(shelf.hasMore, isTrue);
    await _chooseLayout(tester, '列表');
    final title = find.text('合成剧目 18');
    final list = find.byWidgetPredicate((widget) => widget is Scrollable && widget.axisDirection == AxisDirection.down);
    await tester.scrollUntilVisible(title, 350, scrollable: list);
    await tester.pumpAndSettle();
    final top = tester.getTopLeft(list).dy;
    expect(tester.getTopLeft(title).dy, closeTo(top, 1));
    await _chooseLayout(tester, '网格');
    final card = find.widgetWithText(ToolboxImageButton, '合成剧目 18');
    expect(card.hitTestable(), findsOneWidget);
    expect(tester.getTopLeft(card).dy, closeTo(top, 1));
    await tester.longPress(card);
    await tester.pumpAndSettle();
    expect(shelf.hasMore, isTrue);
    await _tap(tester, find.text('全选'));
    expect(shelf.hasMore, isFalse);
    expect(tester.widget<CampusBatchBar>(find.byType(CampusBatchBar)).count, AnimeShelf.pageSize + 1);
    await _tap(tester, find.text('取消全选'));
    expect(tester.widget<CampusBatchBar>(find.byType(CampusBatchBar)).count, 0);
  });

  _collectionCase('追番快捷播放按需回查首屏之外的进度，同前缀的番剧不能串集', (tester, service, launches, _) async {
    final workspace = service.workspace as _CollectionWorkspace;
    for (var i = 0; i < AnimeShelf.pageSize; i++) {
      final id = '${_subject.subjectId}-$i';
      workspace.records[id] = AnimeWatchProgress(
        subjectId: id,
        subject: AnimeSubject(subjectId: id, title: '同前缀番剧 $i', updatedAt: _now),
        episodeId: 'e16',
        lastPlayedAt: _now.add(Duration(days: 2, minutes: i)),
        updatedAt: _now,
      );
    }
    expect(await service.load(), isTrue);
    expect(service.history.any((row) => row.subjectId == _subject.subjectId), isFalse);
    await tester.pumpAndSettle();
    await _chooseLayout(tester, '列表');
    await _tap(tester, find.byTooltip('播放'));
    expect(launches.single.subject.subjectId, _subject.subjectId);
    expect(launches.single.progress?.episodeId, 'e1');
    expect(launches.single.resumeMs, 300000);
  }, episodes: 1);

  _collectionCase('点按追番布局可直达纯封面，继续观看使用本机进度', (tester, service, launches, _) async {
    await _chooseLayout(tester, '纯封面');
    expect(service.settings.followLayout, AnimeFollowLayout.cover);
    await _chooseLayout(tester, '网格');
    await _chooseLayout(tester, '列表');
    expect(findDotted('在看 · 看到第 1 集', containing: true), findsOneWidget);
    await _tap(tester, find.byTooltip('继续观看'));
    expect(launches.single.episodeId, 'e1');
    expect(launches.single.resumeMs, 300000);
    _checkLayout(tester);
  }, episodes: 2);

  _collectionCase('批量修改状态后即时更新分栏计数与已访问的货架', (tester, service, _, _) async {
    await _tap(tester, _tab('在看'));
    await _tap(tester, _tab('全部'));
    await tester.longPress(find.widgetWithText(ToolboxImageButton, _subject.title).hitTestable());
    await tester.pumpAndSettle();
    await _tap(tester, find.text('状态'));
    await _tap(tester, find.text('想看').hitTestable());
    expect(find.byType(CampusBatchBar), findsNothing);
    final tabs = tester.widget<CampusTabs<AnimeFollowStatus?>>(_tabs);
    expect(tabs.count!(AnimeFollowStatus.watching), 0);
    expect(tabs.count!(AnimeFollowStatus.wish), 2);
    expect(service.followShelf(AnimeFollowStatus.watching).items, isEmpty);
    await _tap(tester, _tab('想看'));
    expect(find.widgetWithText(ToolboxImageButton, _subject.title).hitTestable(), findsOneWidget);
  }, allStates: true);

  _collectionCase('点击本机追番海报进入对应详情', (tester, _, _, _) async {
    await _tap(tester, find.byType(ToolboxImageButton));
    expect(tester.widget<AnimeDetailPage>(find.byType(AnimeDetailPage)).subject, same(_subject));
  });

  _collectionCase('追番搜索防抖后跨状态查找，退出恢复先前分栏', (tester, _, _, _) async {
    await _tap(tester, _tab('在看'));
    await _tap(tester, find.byTooltip('搜索追番'));
    expect(_tabs, findsNothing);
    await tester.enterText(find.byType(TextField), '不存在');
    await tester.pump(const Duration(milliseconds: 249));
    expect(find.byType(CampusActivityEmpty), findsNothing);
    await tester.pump(const Duration(milliseconds: 1));
    await tester.pumpAndSettle();
    expect(find.byType(CampusActivityEmpty), findsOneWidget);
    expect(find.text('去番剧库搜索'), findsOneWidget);
    await tester.enterText(find.byType(TextField), '抛弃');
    await tester.pump(const Duration(milliseconds: 250));
    await tester.pumpAndSettle();
    expect(find.text('在全部追番中找到 1 部'), findsOneWidget);
    expect(find.text('合成番剧抛弃'), findsOneWidget);
    await _tap(tester, find.byTooltip('退出搜索'));
    expect(tester.widget<CampusTabs<AnimeFollowStatus?>>(_tabs).selected, AnimeFollowStatus.watching);
    expect(find.widgetWithText(ToolboxImageButton, _subject.title).hitTestable(), findsOneWidget);
  }, allStates: true);

  _collectionCase('追番长按锁住翻页，批量移除先确认并保留观看记录', (tester, service, _, _) async {
    final poster = find.byType(ToolboxImageButton);
    final top = tester.getTopLeft(poster).dy;
    await tester.longPress(poster);
    await tester.pumpAndSettle();
    expect(find.text('已选 1 部'), findsOneWidget);
    expect(tester.getTopLeft(poster).dy, top);
    expect(_tabs, findsOneWidget);
    expect(_tab('在看').hitTestable(), findsNothing);
    expect(find.byTooltip('追番布局'), findsOneWidget);
    final layout = find.byWidgetPredicate((w) => w is IconButton && w.tooltip == '追番布局');
    expect(tester.widget<IconButton>(layout).onPressed, isNull);
    final batch = tester.widget<CampusBatchBar>(find.byType(CampusBatchBar));
    expect(batch.actions.map((item) => item.label), ['状态', '分组', '分享', '移除']);
    final page = tester.widget<PageView>(find.byType(PageView)).controller!;
    await tester.drag(find.byType(PageView), const Offset(-280, 0));
    await tester.pumpAndSettle();
    expect(page.page, 0);
    await _tap(tester, find.text('移除'));
    expect(find.textContaining('观看记录会保留'), findsOneWidget);
    expect(service.follows, hasLength(1));
    expect(tester.widget<FilledButton>(_confirmation).style, same(campusDestructive));
    await _tap(tester, _confirmation);
    expect(service.follows, isEmpty);
    expect(await service.workspace.listHistory(), hasLength(2));
    expect(find.byType(CampusBatchBar), findsNothing);
    expect(find.byType(CampusIllustratedEmpty), findsOneWidget);
    expect(find.byType(CampusActionCard), findsNothing);
    expect(tester.widget<CampusIllustratedEmpty>(find.byType(CampusIllustratedEmpty)).action, isNull);
    expect(find.text('同步 Bangumi'), findsNothing);
    expect(find.text('手动添加'), findsNothing);
    _checkLayout(tester);
  }, episodes: 2);

  testWidgets('已接追踪端口的追番空态只保留同步小按钮', (tester) async {
    final service = AnimeService(workspace: _EmptyTracker());
    try {
      expect(await service.load(), isTrue);
      await animePump(tester, AnimeFollowView(service: service));
      expect(tester.widget<CampusIllustratedEmpty>(find.byType(CampusIllustratedEmpty)).action, isA<TextButton>());
      expect(find.text('去发现新番'), findsNothing);
      expect(find.text('手动添加'), findsNothing);
      await _tap(tester, find.text('同步 Bangumi'));
      expect(find.text('动漫同步'), findsOneWidget);
    } finally {
      await tester.pumpWidget(const SizedBox.shrink());
      await service.close();
    }
  });

  _collectionCase('从选择多部进入分组，新建并改名、删除后番剧与评分仍在', (tester, service, _, _) async {
    await _tap(tester, find.byTooltip('更多操作'));
    await _tap(tester, find.text('选择多部'));
    await _tap(tester, find.text('全选'));
    await _tap(tester, find.text('分组'));
    await _tap(tester, find.text('新建分组'));
    await tester.enterText(find.byType(TextField), '冬番');
    await _tap(tester, find.text('新建'));
    expect(service.followGroups, [(name: '冬番', count: 1)]);
    await _tap(tester, find.byTooltip('排序与分组'));
    await tester.ensureVisible(find.text('管理分组'));
    await _tap(tester, find.text('管理分组'));
    await _tap(tester, find.byTooltip('管理分组「冬番」'));
    await _tap(tester, find.text('改名'));
    await tester.enterText(find.byType(TextField).last, '假期');
    await _tap(tester, find.text('保存'));
    expect(service.followGroups, [(name: '假期', count: 1)]);
    await _tap(tester, find.text('已更新分组'));
    await _tap(tester, find.byTooltip('管理分组「假期」'));
    await _tap(tester, find.text('删除分组'));
    await _tap(tester, _confirmation);
    expect(service.followGroups, isEmpty);
    expect(service.follows.single.subjectId, _subject.subjectId);
    expect(service.follows.single.score, 9);
  });

  _collectionCase('手动添加拒绝媒体文件名并保留输入，修正后加入在看', (tester, service, _, _) async {
    await _tap(tester, find.byTooltip('更多操作'));
    await _tap(tester, find.text('手动添加'));
    expect(find.text('先在番剧库找一下'), findsOneWidget);
    await tester.enterText(find.byType(TextField), '测试.mp4');
    await _tap(tester, find.text('添加'));
    expect(find.text('测试.mp4'), findsOneWidget);
    expect(find.textContaining('媒体文件名'), findsOneWidget);
    expect(service.follows, hasLength(1));
    await tester.enterText(find.byType(TextField), '夏日列车');
    await _tap(tester, find.text('添加'));
    expect(service.follows.singleWhere((row) => row.subject!.title == '夏日列车').status, AnimeFollowStatus.watching);
  });

  _collectionCase('筛选未看完后重新计算六栏计数，清除恢复全部条目', (tester, service, _, _) async {
    await _tap(tester, find.byTooltip('排序与分组'));
    final toggle = find.text('只看没看完的');
    await tester.ensureVisible(toggle);
    await _tap(tester, toggle);
    expect(service.followFilter.unwatchedOnly, isFalse);
    await _tap(tester, find.text('应用'));
    final tabs = tester.widget<CampusTabs<AnimeFollowStatus?>>(_tabs);
    expect(tabs.count!(null), 4);
    expect(tabs.count!(AnimeFollowStatus.watched), 0);
    expect(find.text('合成番剧看过'), findsNothing);
    await _tap(tester, find.text('清除'));
    expect(tester.widget<CampusTabs<AnimeFollowStatus?>>(_tabs).count!(null), 5);
    expect(find.text('合成番剧看过'), findsOneWidget);
  }, allStates: true);

  _collectionCase('无对应状态时展示圆形空态，不能误报整库为空', (tester, _, _, _) async {
    await _tap(tester, _tab('想看'));
    expect(find.byType(CampusActivityEmpty), findsOneWidget);
    expect(find.byType(CampusIllustratedEmpty), findsNothing);
    expect(find.text('没有「想看」的番'), findsOneWidget);
  });

  _collectionCase('追番原地搜索期间切换仅看已下载，命中数和卡片随会话筛选更新', (tester, service, _, _) async {
    await _tap(tester, find.byTooltip('搜索追番'));
    await tester.enterText(find.byType(TextField), '合成');
    await tester.pump(const Duration(milliseconds: 250));
    await tester.pumpAndSettle();
    expect(find.text('在全部追番中找到 5 部'), findsOneWidget);
    service.setOnlyDownloaded(true);
    await tester.pumpAndSettle();
    expect(find.text('在全部追番中找到 1 部'), findsOneWidget);
    expect(find.text(_subject.title), findsOneWidget);
    expect(find.text('合成番剧抛弃'), findsNothing);
    service.setOnlyDownloaded(false);
    await tester.pumpAndSettle();
    expect(find.text('在全部追番中找到 5 部'), findsOneWidget);
    await _tap(tester, find.byTooltip('退出搜索'));
    expect(tester.widget<CampusTabs<AnimeFollowStatus?>>(_tabs).count!(null), 5);
  }, allStates: true);

  _collectionCase('仅看已下载会话筛选切换后历史立即更新', (tester, service, _, _) async {
    service.setOnlyDownloaded(true);
    await tester.pumpAndSettle();
    expect(find.byType(CampusSwipeAction), findsOneWidget);
    expect(find.text('看完'), findsOneWidget);
    expect(find.text('已下载'), findsOneWidget);
    service.setOnlyDownloaded(false);
    await tester.pumpAndSettle();
    expect(find.byType(CampusSwipeAction), findsNWidgets(2));
  }, history: true);

  _collectionCase('历史多选保留并锁定分段，退出后仍停在原页', (tester, _, _, _) async {
    await _tap(tester, find.text('在线'));
    final row = find.byType(CampusSwipeAction);
    final top = tester.getTopLeft(row).dy;
    await tester.longPress(row);
    await tester.pumpAndSettle();
    expect(find.text('已选 1 集'), findsOneWidget);
    expect(tester.getTopLeft(row).dy, top);
    final segment = tester.widget<CampusSegmented<AnimeHistoryScope>>(find.byType(CampusSegmented<AnimeHistoryScope>));
    expect(segment.selected, AnimeHistoryScope.online);
    expect(segment.onSelected, isNull);
    await _tap(tester, find.byTooltip('关闭'));
    expect(tester.getTopLeft(row).dy, top);
    await _tap(tester, find.text('离线'));
    expect(find.text('已下载'), findsOneWidget);
  }, history: true);

  _collectionCase('历史范围为空仍可切换，只有开启仅看已下载才显示关闭按钮', (tester, service, _, _) async {
    await _tap(tester, find.text('离线'));
    expect(find.text('没有离线观看记录'), findsOneWidget);
    expect(tester.widget<CampusActivityEmpty>(find.byType(CampusActivityEmpty)).action, isNull);
    await _tap(tester, find.text('在线'));
    service.setOnlyDownloaded(true);
    await tester.pumpAndSettle();
    expect(find.text('没有在线观看记录'), findsOneWidget);
    await _tap(tester, find.text('关闭仅看已下载'));
    expect(service.onlyDownloaded, isFalse);
    expect(find.byType(CampusSwipeAction), findsOneWidget);
    final segment = tester.widget<CampusSegmented<AnimeHistoryScope>>(find.byType(CampusSegmented<AnimeHistoryScope>));
    expect(segment.selected, AnimeHistoryScope.online);
  }, history: true, episodes: 1);

  _collectionCase('历史按校园日分组，已看完不画进度，点击封面只进入详情', (tester, service, launches, _) async {
    expect(find.byType(PageView), findsNothing);
    final dates = tester.widgetList<CampusSectionHeader>(find.byType(CampusSectionHeader));
    expect(dates.map((header) => header.title), [
      for (final row in service.history) formatCampusRelative(row.lastPlayedAt!.toIso8601String()).split(' ').first,
    ]);
    expect(find.text('1 集'), findsNWidgets(2));
    expect(findDotted('合成番源 · 线路 1'), findsOneWidget);
    expect(find.text('已下载'), findsOneWidget);
    final bars = tester.widgetList<LinearProgressIndicator>(find.byType(LinearProgressIndicator));
    expect(bars.map((bar) => bar.value), [.5]);
    expect(find.text('看完'), findsOneWidget);
    expect(tester.getSize(find.byType(AnimeCollectionCover).first), const Size(56, 84));
    _checkLayout(tester);
    await _tap(tester, find.byType(AnimeCollectionCover).first);
    expect(find.byType(AnimeDetailPage), findsOneWidget);
    expect(launches, isEmpty);
  }, history: true);

  _collectionCase(
    '历史点整行续播原地等待，连续点击只发一次，返回后可重播',
    (tester, _, launches, pending) async {
      final title = find.text(_subject.title);
      await tester.tap(title.first);
      await tester.pump();
      expect(find.byType(CampusProgressRing), findsOneWidget);
      await tester.tap(title.first);
      await tester.tap(title.last);
      await tester.tap(find.byType(AnimeCollectionCover).first);
      await tester.pump();
      expect(launches, hasLength(1));
      expect(launches.single.progress?.episodeId, 'e1');
      expect(launches.single.resumeMs, 300000);
      pending!.complete();
      await tester.pumpAndSettle();
      expect(find.byType(CampusProgressRing), findsNothing);
      expect(find.byType(AnimeDetailPage), findsNothing);
      await _tap(tester, title.last);
      expect(launches, hasLength(2));
      expect(launches.last.progress?.episodeId, 'e2');
      expect(launches.last.resumeMs, 0);
    },
    history: true,
    hold: true,
  );

  _collectionCase(
    '未接入播放器时点续播明确提示，关闭后恢复历史页操作',
    (tester, _, _, _) async {
      await _tap(tester, find.text(_subject.title).first);
      expect(find.text('暂时无法播放'), findsOneWidget);
      await _tap(tester, find.text('知道了'));
      expect(find.byType(CampusProgressRing), findsNothing);
      expect(find.byType(CampusSwipeAction), findsNWidgets(2));
    },
    history: true,
    withPlayer: false,
  );

  _collectionCase('T8 历史左滑只露出 88dp 按钮，单删后撤销还原播放时刻、更新时刻与进度', (tester, service, _, _) async {
    final original = service.history.first;
    final rows = find.byType(CampusSwipeAction);
    final x = tester.getCenter(find.text(_subject.title).first).dx;
    await tester.drag(rows.first, const Offset(-240, 0));
    await tester.pumpAndSettle();
    expect(tester.getCenter(find.text(_subject.title).first).dx, closeTo(x - 88, .01));
    expect(service.history, hasLength(2));
    await _tap(tester, find.text('删除'));
    expect(find.byType(CampusGlassDialog), findsNothing);
    expect(find.text('已删除 1 条记录'), findsOneWidget);
    expect(service.history.single.episodeId, 'e2');
    expect(await service.workspace.loadProgress(original.subjectId, original.episodeId), isNull);
    expect(rows, findsOneWidget);
    await _tap(tester, find.text('撤销'));
    final restored = await service.workspace.loadProgress(original.subjectId, original.episodeId);
    expect(restored!.toJson(), original.toJson());
    expect(service.history.first.toJson(), original.toJson());
    expect(rows, findsNWidgets(2));
    expect(tester.widget<LinearProgressIndicator>(find.byType(LinearProgressIndicator)).value, .5);
  }, history: true);

  _collectionCase('无痕下撤销单删，明确同意前不关无痕也不写入', (tester, service, _, _) async {
    final original = service.history.first;
    expect(await service.setIncognito(true), isTrue);
    await tester.pumpAndSettle();
    await _tap(tester, find.byTooltip('更多操作').first);
    await _tap(tester, find.text('删除这条'));
    await _tap(tester, find.text('撤销'));
    expect(find.text('关闭无痕并撤销删除？'), findsOneWidget);
    expect(service.settings.incognito, isTrue);
    expect(service.history, hasLength(1));
    await _tap(tester, find.text('关闭并撤销'));
    expect(service.settings.incognito, isFalse);
    expect(service.history.first.toJson(), original.toJson());
  }, history: true);

  _collectionCase('撤销前已有新进度时不覆盖新记录', (tester, service, _, _) async {
    final old = service.history.first;
    await _tap(tester, find.byTooltip('更多操作').first);
    await _tap(tester, find.text('删除这条'));
    expect(find.text('已删除 1 条记录'), findsOneWidget);
    final newer = AnimeWatchProgress(
      subjectId: old.subjectId,
      episodeId: old.episodeId,
      subject: old.subject,
      positionMs: old.positionMs + 10000,
      durationMs: old.durationMs,
      updatedAt: old.updatedAt.add(const Duration(minutes: 1)),
    );
    (service.workspace as _CollectionWorkspace).records[old.episodeId] = newer;
    await _tap(tester, find.text('撤销'));
    expect(service.history.first.toJson(), newer.toJson());
    expect(find.textContaining('未能恢复'), findsOneWidget);
  }, history: true);

  _collectionCase('历史读屏可直接单删，同一操作可撤销', (tester, service, _, _) async {
    final row = find.byType(CampusSwipeAction).first;
    final node = tester.getSemantics(row);
    final action = CustomSemanticsAction.getIdentifier(const CustomSemanticsAction(label: '删除'));
    expect(node.getSemanticsData().customSemanticsActionIds, contains(action));
    node.owner!.performAction(node.id, SemanticsAction.customAction, action);
    await tester.pumpAndSettle();
    expect(service.history.single.episodeId, 'e2');
    await _tap(tester, find.text('撤销'));
    expect(service.history, hasLength(2));
  }, history: true);

  _collectionCase('历史按离线成品切换，原地搜索无结果和无痕仍可查看旧记录', (tester, service, _, _) async {
    await _tap(tester, find.text('离线'));
    expect(find.text('已下载'), findsOneWidget);
    expect(find.byType(CampusSwipeAction), findsOneWidget);
    await _tap(tester, find.text('在线'));
    expect(find.text('已下载'), findsNothing);
    expect(find.byType(CampusSwipeAction), findsOneWidget);
    await _tap(tester, find.text('全部'));
    await _tap(tester, find.byTooltip('搜索历史'));
    await tester.enterText(find.byType(TextField), '不存在');
    await tester.pump(const Duration(milliseconds: 250));
    await tester.pumpAndSettle();
    expect(find.byType(CampusActivityEmpty), findsOneWidget);
    await _tap(tester, find.byTooltip('退出搜索'));
    expect(await service.setIncognito(true), isTrue);
    await tester.pumpAndSettle();
    expect(find.byType(AnimeIncognitoBar), findsOneWidget);
    expect(tester.widget<CampusModuleBar>(find.byType(CampusModuleBar)).incognito, isTrue);
    expect(find.byType(CampusSwipeAction), findsNWidgets(2));
  }, history: true);

  _collectionCase('T8 离线历史搜索内单删撤销保持查询和范围', (tester, service, _, _) async {
    await _tap(tester, find.text('离线'));
    await _tap(tester, find.byTooltip('搜索历史'));
    await tester.enterText(find.byType(TextField), '长片名');
    await tester.pump(const Duration(milliseconds: 250));
    await tester.pumpAndSettle();
    expect(find.byType(CampusSwipeAction), findsOneWidget);
    await _tap(tester, find.byTooltip('更多操作'));
    await _tap(tester, find.text('删除这条'));
    expect(find.byType(CampusActivityEmpty), findsOneWidget);
    expect(service.history.single.episodeId, 'e1');
    await _tap(tester, find.text('撤销'));
    expect(service.historyKeyword, '长片名');
    expect(find.text('看完'), findsOneWidget);
    expect(find.byType(CampusSwipeAction), findsOneWidget);
    await _tap(tester, find.byTooltip('退出搜索'));
    expect(find.byType(CampusSwipeAction), findsOneWidget);
    expect(find.text('已下载'), findsOneWidget);
  }, history: true);

  _collectionCase(
    '历史番源已移除时携带目标集换源，离线成品仍能直接播放',
    (tester, _, launches, _) async {
      await _tap(tester, find.text(_subject.title).first);
      final sheet = tester.widget<AnimeSourceSheet>(find.byType(AnimeSourceSheet));
      expect(sheet.subject, same(_subject));
      expect(sheet.target!.episodeId, 'e1');
      expect(launches, isEmpty);
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      await _tap(tester, find.text(_subject.title).last);
      expect(launches.single.episodeId, 'e2');
    },
    history: true,
    sourceRemoved: true,
  );

  _collectionCase(
    '历史全选读取跨页记录，取消选择不写入',
    (tester, service, _, _) async {
      final shelf = service.historyShelf(AnimeHistoryScope.all);
      expect(shelf.hasMore, isTrue);
      await _tap(tester, find.byTooltip('选择'));
      await _tap(tester, find.text('全选'));
      final batch = find.byType(CampusBatchBar);
      expect(tester.widget<CampusBatchBar>(batch).count, AnimeShelf.pageSize + 1);
      expect(shelf.hasMore, isFalse);
      await _tap(tester, find.text('取消全选'));
      expect(tester.widget<CampusBatchBar>(batch).count, 0);
      expect(await service.workspace.listHistory(), hasLength(AnimeShelf.pageSize + 1));
    },
    history: true,
    episodes: AnimeShelf.pageSize + 1,
  );

  _collectionCase('历史菜单区分单集和整部番，整部删除确认前不改记录', (tester, service, _, _) async {
    await _tap(tester, find.byTooltip('更多操作').first);
    for (final label in ['继续看', '番剧详情', '换番源看', '删除这条']) {
      expect(find.text(label), findsOneWidget);
    }
    await _tap(tester, find.text('删除这部番的全部记录'));
    expect(tester.widget<FilledButton>(_confirmation).style, same(campusDestructive));
    expect(service.history, hasLength(2));
    await _tap(tester, find.text('取消'));
    expect(service.history, hasLength(2));
  }, history: true);

  for (final clear in [false, true]) {
    _collectionCase('历史${clear ? '清空' : '批量删除'}需要破坏性确认，完成后只有整页空态', (tester, service, _, _) async {
      await _tap(tester, find.byTooltip('选择'));
      if (clear) {
        await _tap(tester, find.text('更多'));
        await _tap(tester, find.text('清空历史'));
      } else {
        await _tap(tester, find.text('全选'));
        expect(tester.widget<CampusBatchBar>(find.byType(CampusBatchBar)).count, 2);
        await _tap(tester, find.text('删除'));
      }
      expect(service.history, hasLength(2));
      expect(tester.widget<FilledButton>(_confirmation).style, same(campusDestructive));
      await _tap(tester, _confirmation);
      expect(await service.workspace.listHistory(), isEmpty);
      expect(service.history, isEmpty);
      expect(find.byType(CampusIllustratedEmpty), findsOneWidget);
      expect(find.byType(CampusSegmented<AnimeHistoryScope>), findsNothing);
      expect(find.byTooltip('选择'), findsNothing);
      expect(find.text('撤销'), findsNothing);
    }, history: true);
  }
}
