import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:superxd/domain/anime_kazumi_rule.dart' as rule;
import 'package:superxd/domain/anime_models.dart';
import 'package:superxd/theme/campus_transitions.dart';
import 'package:superxd/toolbox/cinema/anime/anime_downloads_port.dart';
import 'package:superxd/toolbox/cinema/anime/anime_extensions_port.dart';
import 'package:superxd/toolbox/cinema/anime/anime_service.dart';
import 'package:superxd/toolbox/cinema/anime/anime_source_port.dart';
import 'package:superxd/toolbox/cinema/anime/anime_source_sheet.dart';

import 'anime_ui_support.dart';
import 'text_fit_support.dart';

final _subject = AnimeSubject(
  subjectId: 'sky',
  title: '合成星轨',
  aliases: const ['星海拾光'],
  updatedAt: DateTime.utc(2026),
);

rule.AnimeRuleRoad _road(String name, int count) => rule.AnimeRuleRoad(
  name,
  List.generate(count, (i) {
    final number = i + 1;
    return rule.AnimeRuleEpisode(
      '第$number集',
      'https://video.example.test/$number.mp4',
      number.toDouble(),
      rule.AnimeEpisodeKind.regular,
    );
  }),
);

AnimeSourceHit _hit(String sourceId, {bool captcha = false}) => AnimeSourceHit(
  sourceId: sourceId,
  status: AnimeSourceStatus.ok,
  value: rule.AnimeRuleSearchResult(
    captcha ? const [] : [rule.AnimeRuleSearchItem('合成正片', 'ref-$sourceId')],
    const [],
    captchaDetected: captcha,
  ),
);

class _Workspace extends FakeAnimeWorkspace implements AnimeSourcePort, AnimeExtensionsPort, AnimeDownloadsPort {
  final sources = <AnimeExtensionItem>[
    const AnimeExtensionItem(
      id: 'alpha',
      name: '源甲',
      enabled: true,
      rule: rule.AnimeKazumiRule(name: '源甲'),
    ),
    const AnimeExtensionItem(id: 'beta', name: '源乙', enabled: true, repoId: 'sample', canProbe: true),
    const AnimeExtensionItem(id: 'disabled', name: '已禁用', enabled: false),
  ];
  final searches = <(String, List<String>)>[];
  final bindings = <AnimeSourceBinding>[];

  @override
  Future<List<AnimeSourceBinding>> listSourceBindings(String subjectId) async => bindings;
  final probes = <String>[];
  final chapters = <(String, String)>[];
  final persistedEpisodes = <AnimeEpisode>[];
  final downloads = <int>[];
  final downloadSeasons = <String>[];
  final downloadRoads = <String>[];
  final legacyChoices = <bool?>[];
  bool hasLegacy = false;
  int? rejectIndex;
  Completer<void>? pendingList;
  Completer<void>? pendingSubject;
  Completer<void>? pendingDownload;
  bool holdProbe = false;
  bool probeCancelled = false;
  bool holdChapters = false;
  bool chaptersCancelled = false;
  StreamController<AnimeSourceHit>? _nextSearch;

  StreamController<AnimeSourceHit> holdSearch() => _nextSearch = StreamController<AnimeSourceHit>.broadcast();

  @override
  Future<List<AnimeExtensionItem>> installedSources() async {
    await pendingList?.future;
    return sources;
  }

  @override
  Stream<AnimeSourceHit> searchSources(String query, List<String> ids) {
    searches.add((query, List.of(ids)));
    final pending = _nextSearch;
    _nextSearch = null;
    return pending?.stream ?? Stream.fromIterable(ids.map(_hit));
  }

  @override
  Future<List<AnimeRouteMeasurement>> probeSource(String id, {required Future<void> cancel}) async {
    probes.add(id);
    if (holdProbe) {
      await cancel;
      probeCancelled = true;
    }
    return const [
      (id: 'main', health: AnimeRouteHealth.ok, rttMs: 48),
      (id: 'backup', health: AnimeRouteHealth.timeout, rttMs: null),
    ];
  }

  @override
  Future<rule.AnimeRuleChaptersResult> sourceChapters(
    String id,
    String sourceRef, {
    required Future<void> cancel,
    AnimeSourceHit? hit,
  }) async {
    expect(hit?.sourceId, id);
    chapters.add((id, sourceRef));
    if (holdChapters) {
      await cancel;
      chaptersCancelled = true;
    }
    return rule.AnimeRuleChaptersResult([_road('主线', 115), _road('备用线', 6)], const []);
  }

  @override
  Future<bool> enqueueEpisode(AnimePlayLaunchRequest request, {Future<bool?> Function()? confirmLegacy}) async {
    if (hasLegacy) {
      final choice = await confirmLegacy!();
      legacyChoices.add(choice);
      if (choice == null) return false;
    }
    downloads.add(request.episodeIndex);
    downloadSeasons.add(request.episode.seasonId);
    downloadRoads.add(request.road!.name);
    await pendingDownload?.future;
    return request.episodeIndex != rejectIndex;
  }

  @override
  Future<void> upsertSubject(AnimeSubject subject) async {}

  @override
  Future<void> upsertEpisode(AnimeEpisode episode) async {
    persistedEpisodes.add(episode);
  }

  @override
  Future<AnimeSubject?> loadSubject(String subjectId) async {
    await pendingSubject?.future;
    return _subject;
  }

  @override
  Future<List<AnimeSeason>> listSeasons(String subjectId) async => [
    AnimeSeason(subjectId: subjectId, seasonId: 's2', seasonNumber: 2),
  ];

  @override
  Future<List<AnimeEpisode>> listEpisodes(String subjectId, {String? seasonId}) async => [
    AnimeEpisode(
      subjectId: subjectId,
      seasonId: 's1',
      episodeId: 'ep:main:2',
      episodeNumber: 2,
      bangumiEpisodeId: 202,
    ),
  ];
}

class _Scene {
  _Scene(this.tester);

  final WidgetTester tester;
  final workspace = _Workspace();
  final played = <AnimePlayLaunchRequest>[];

  Future<void> open({double width = 411, double scale = 1, bool player = true}) async {
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    final service = AnimeService(
      workspace: workspace,
      onOpenPlayer: player ? (request) async => played.add(request) : null,
    );
    addTearDown(service.dispose);
    await animePump(
      tester,
      Scaffold(
        body: Builder(
          builder: (context) => FilledButton(
            onPressed: () => showAnimeSourceSheet(context, service: service, subject: _subject),
            child: const Text('打开选源'),
          ),
        ),
      ),
      width: width,
      scale: scale,
    );
    await tap(find.text('打开选源'));
    expect(find.byType(CampusSheetPanel), findsOneWidget);
  }

  // 在流尚未结束、搜索进度仍旋转时也能推进弹层转场。
  Future<void> frame() async {
    await tester.pump();
    for (var i = 0; i < 8 && tester.binding.hasScheduledFrame; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
    await tester.pump();
  }

  Future<void> tap(Finder target) async {
    expect(target, findsOneWidget);
    await Scrollable.ensureVisible(tester.element(target), alignment: .5);
    await tester.pump();
    expect(target.hitTestable(), findsOneWidget);
    await tester.tap(target);
    await frame();
  }

  Future<void> episodes() async {
    await tap(find.text('源甲'));
    await tap(find.text('合成正片'));
    expect(workspace.chapters.single, ('alpha', 'ref-alpha'));
  }

  void checkLayout() {
    expect(tester.takeException(), isNull);
    final clips = scanTexts(tester).where((issue) => issue.kind.startsWith('clip-') || issue.kind == 'parent-clip');
    expect(clips, isEmpty);
  }
}

void main() => sourceTests();

void sourceTests() {
  testWidgets('恢复的片源检索别名仅交给对应来源，搜索全部也保持隔离', (tester) async {
    final scene = _Scene(tester);
    scene.workspace.bindings.add(AnimeSourceBinding(
      subjectId: _subject.subjectId,
      sourceId: 'beta',
      sourceSubjectId: 'sample',
      searchAlias: '合成专名',
      updatedAt: DateTime.utc(2026),
    ));
    await scene.open();
    await scene.tap(find.text('搜索全部'));
    expect(scene.workspace.searches.map((r) => r.$1), [_subject.displayTitle, '合成专名', _subject.displayTitle, '合成专名']);
    expect(scene.workspace.searches.map((r) => r.$2.single), ['alpha', 'beta', 'alpha', 'beta']);
  });

  testWidgets('搜源按工作区置顶和手动顺序展示并排队，不按 ID 重排', (tester) async {
    final scene = _Scene(tester);
    final items = scene.workspace.sources;
    items.insert(0, items.removeAt(1));
    await scene.open();
    expect(scene.workspace.searches.single.$2, ['beta', 'alpha']);
    expect(tester.getTopLeft(find.text('源乙')).dy, lessThan(tester.getTopLeft(find.text('源甲')).dy));
  });

  testWidgets('无已启用片源时给出空态，未发起搜索', (tester) async {
    final scene = _Scene(tester);
    scene.workspace.sources.clear();
    await scene.open();
    expect(find.text('暂无已启用的片源'), findsOneWidget);
    expect(scene.workspace.searches, isEmpty);
  });

  testWidgets('双轨并发结果逐个显示，先返回的源乙不移到源甲前面', (tester) async {
    final scene = _Scene(tester);
    final stream = scene.workspace.holdSearch();
    await scene.open();
    expect(scene.workspace.searches.single.$1, _subject.displayTitle);
    expect(scene.workspace.searches.single.$2, unorderedEquals(['alpha', 'beta']));
    expect(find.text('已禁用'), findsNothing);
    final alpha = find.byKey(const ValueKey('alpha'));
    final beta = find.byKey(const ValueKey('beta'));
    expect(tester.getTopLeft(alpha).dy, lessThan(tester.getTopLeft(beta).dy));
    stream.add(_hit('beta'));
    await scene.frame();
    expect(find.descendant(of: beta, matching: find.textContaining('1 项匹配')), findsOneWidget);
    expect(find.descendant(of: alpha, matching: find.textContaining('1 项匹配')), findsNothing);
    expect(find.text('停止搜索'), findsOneWidget);
    stream.add(_hit('alpha', captcha: true));
    await stream.close();
    await scene.frame();
    expect(find.textContaining('需要验证'), findsOneWidget);
    expect(tester.getTopLeft(alpha).dy, lessThan(tester.getTopLeft(beta).dy));
    expect(find.text('搜索全部'), findsOneWidget);
  });

  testWidgets('手动停止取消未完成的查询，重新搜索仅展示新结果', (tester) async {
    final scene = _Scene(tester);
    final stream = scene.workspace.holdSearch();
    await scene.open();
    expect(stream.hasListener, isTrue);
    await scene.tap(find.text('停止搜索'));
    expect(stream.hasListener, isFalse);
    stream.add(_hit('alpha', captcha: true));
    await stream.close();
    await scene.tap(find.text('搜索全部'));
    expect(scene.workspace.searches, hasLength(2));
    expect(find.textContaining('需要验证'), findsNothing);
    expect(find.textContaining('1 项匹配'), findsNWidgets(2));
  });

  testWidgets('后台切换撤销搜索，返回前台不会自动重发', (tester) async {
    final scene = _Scene(tester);
    final stream = scene.workspace.holdSearch();
    await scene.open();
    try {
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      await scene.frame();
      expect(stream.hasListener, isFalse);
    } finally {
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    }
    await stream.close();
    await scene.frame();
    expect(scene.workspace.searches, hasLength(1));
    expect(find.text('搜索全部'), findsOneWidget);
  });

  testWidgets('源列表读取期间离开前台，迟到的列表不再触发联网', (tester) async {
    final scene = _Scene(tester);
    final pending = scene.workspace.pendingList = Completer<void>();
    await scene.open();
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    pending.complete();
    await scene.frame();
    expect(scene.workspace.searches, isEmpty);
    expect(find.text('已停止'), findsNWidgets(2));
    await scene.tap(find.text('搜索全部'));
    expect(scene.workspace.searches.single.$2, ['alpha', 'beta']);
  });

  testWidgets('关闭选源后取消仍在进行的搜索订阅', (tester) async {
    final scene = _Scene(tester);
    final stream = scene.workspace.holdSearch();
    await scene.open();
    expect(stream.hasListener, isTrue);
    await tester.binding.handlePopRoute();
    await scene.frame();
    expect(find.byType(CampusSheetPanel), findsNothing);
    expect(stream.hasListener, isFalse);
    await stream.close();
  });

  testWidgets('源乙未结束时单独重搜源甲，保留源乙的在途查询和后续结果', (tester) async {
    final scene = _Scene(tester);
    final stream = scene.workspace.holdSearch();
    await scene.open();
    stream.add(_hit('alpha', captcha: true));
    await scene.frame();
    expect(find.textContaining('需要验证'), findsOneWidget);
    await scene.tap(find.byTooltip('为源甲改词重搜'));
    await scene.tap(find.text('星海拾光'));
    await scene.tap(find.text('重搜'));
    expect(scene.workspace.searches.last.$1, '星海拾光');
    expect(scene.workspace.searches.last.$2, ['alpha']);
    expect(stream.hasListener, isTrue);
    stream.add(_hit('beta'));
    await stream.close();
    await scene.frame();
    expect(find.textContaining('需要验证'), findsNothing);
    expect(find.textContaining('1 项匹配'), findsNWidgets(2));
  });

  testWidgets('关闭弹层通知片源测速停止，晚回结果不再触发重绘', (tester) async {
    final scene = _Scene(tester);
    scene.workspace.holdProbe = true;
    await scene.open();
    await scene.tap(find.byTooltip('为源乙测速'));
    expect(scene.workspace.probes, ['beta']);
    expect(scene.workspace.probeCancelled, isFalse);
    await tester.binding.handlePopRoute();
    await scene.frame();
    expect(scene.workspace.probeCancelled, isTrue);
    expect(find.textContaining('48 ms'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('关闭弹层通知分集请求停止，晚回结果不再弹出选集', (tester) async {
    final scene = _Scene(tester);
    scene.workspace.holdChapters = true;
    await scene.open();
    await scene.episodes();
    expect(scene.workspace.chaptersCancelled, isFalse);
    await scene.tap(find.byTooltip('关闭选源'));
    expect(find.byType(CampusSheetPanel), findsNothing);
    expect(scene.workspace.chaptersCancelled, isTrue);
    expect(find.text('第1集'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('改词只重新查询当前来源，别名可回填后再修改', (tester) async {
    final scene = _Scene(tester);
    await scene.open();
    await scene.tap(find.byTooltip('为源甲改词重搜'));
    await scene.tap(find.text('星海拾光'));
    final input = find.byType(EditableText);
    expect(tester.widget<EditableText>(input).controller.text, '星海拾光');
    await tester.enterText(input, '星海续篇');
    await scene.tap(find.text('重搜'));
    expect(scene.workspace.searches, hasLength(2));
    expect(scene.workspace.searches.last.$1, '星海续篇');
    expect(scene.workspace.searches.last.$2, ['alpha']);
  });

  testWidgets('已签名片源体检展示本次 RTT 与健康状态', (tester) async {
    final scene = _Scene(tester);
    await scene.open();
    await scene.tap(find.byTooltip('为源乙测速'));
    expect(scene.workspace.probes, ['beta']);
    expect(find.textContaining('48 ms'), findsOneWidget);
    expect(find.text('正常'), findsOneWidget);
    expect(find.text('超时'), findsOneWidget);
    expect(find.byTooltip('为源甲测速'), findsNothing);
  });

  testWidgets('分集网格按 50 或 100 集分段，倒序播放按原始位置传集号', (tester) async {
    final scene = _Scene(tester);
    await scene.open();
    await scene.episodes();
    expect(find.text('1–50'), findsOneWidget);
    await scene.tap(find.text('51–100'));
    expect(find.text('第51集'), findsOneWidget);
    expect(find.text('第1集'), findsNothing);
    await scene.tap(find.text('100 集'));
    expect(find.text('1–100'), findsOneWidget);
    await tester.drag(find.byType(CustomScrollView), const Offset(0, -550));
    await scene.frame();
    expect(find.text('第1集').hitTestable(), findsNothing);
    await scene.tap(find.text('倒序'));
    expect(find.text('第115集').hitTestable(), findsOneWidget);
    await scene.tap(find.text('第114集'));
    expect(scene.played.single.subject.subjectId, _subject.subjectId);
    expect(scene.played.single.sourceId, 'alpha');
    expect(scene.played.single.sourceRef, 'ref-alpha');
    expect(scene.played.single.episodeIndex, 113);
    expect(scene.played.single.episode.episodeNumber, 114);
    expect(scene.played.single.episode.seasonId, 's2');
    expect(scene.played.single.road!.episodes[113].name, '第114集');
  });

  testWidgets('没注入播放器时选集显示明确提示，不申请下载', (tester) async {
    final scene = _Scene(tester);
    await scene.open(player: false);
    await scene.episodes();
    await scene.tap(find.text('第1集'));
    expect(find.text('暂时无法播放'), findsOneWidget);
    expect(find.textContaining('尚未接入动漫播放器'), findsOneWidget);
    expect(scene.workspace.downloads, isEmpty);
  });

  testWidgets('批量选择跨分段保存，取消单集后仅提交仍选中的集数', (tester) async {
    final scene = _Scene(tester);
    await scene.open();
    await scene.episodes();
    await scene.tap(find.text('批量下载'));
    await scene.tap(find.text('第1集'));
    await scene.tap(find.text('第2集'));
    await scene.tap(find.text('第1集'));
    await scene.tap(find.text('51–100'));
    await scene.tap(find.text('第53集'));
    await scene.tap(find.text('加入下载（2）'));
    expect(scene.played, isEmpty);
    expect(scene.workspace.downloads, [1, 52]);
    expect(scene.workspace.downloadSeasons, ['s1', 's2']);
    // 第 2 集已有真实 Bangumi 编号，不能被片源提供的临时元数据覆盖。
    expect(scene.workspace.persistedEpisodes.single.episodeNumber, 53);
    expect(scene.workspace.persistedEpisodes.single.seasonId, 's2');
    expect(find.text('已加入 2 集'), findsOneWidget);
  });

  testWidgets('旧版下载先选认领或另下，取消不提交该集', (tester) async {
    final scene = _Scene(tester);
    scene.workspace.hasLegacy = true;
    await scene.open(width: 360, scale: 1.3);
    await scene.episodes();
    await scene.tap(find.text('批量下载'));
    await scene.tap(find.text('第1集'));
    await scene.tap(find.text('加入下载（1）'));
    expect(find.text('发现旧版下载'), findsOneWidget);
    expect(find.text('另下此版本'), findsOneWidget);
    await scene.tap(find.text('取消'));
    expect(scene.workspace.downloads, isEmpty);
    await scene.tap(find.text('加入下载（1）'));
    await scene.tap(find.text('认领旧下载'));
    expect(scene.workspace.legacyChoices, [null, true]);
    expect(scene.workspace.downloads, [0]);
  });

  testWidgets('等待离线元数据时返回匹配，不再写入或排队原分集', (tester) async {
    final scene = _Scene(tester);
    final pending = scene.workspace.pendingSubject = Completer<void>();
    await scene.open();
    await scene.episodes();
    await scene.tap(find.text('批量下载'));
    await scene.tap(find.text('第3集'));
    await scene.tap(find.text('加入下载（1）'));
    await scene.tap(find.byTooltip('返回匹配'));
    pending.complete();
    await scene.frame();
    expect(scene.workspace.downloads, isEmpty);
    expect(scene.workspace.persistedEpisodes, isEmpty);
    expect(find.text('合成正片'), findsOneWidget);
  });

  testWidgets('切换线路不会将上一条线路选中的集数带入提交', (tester) async {
    final scene = _Scene(tester);
    await scene.open();
    await scene.episodes();
    await scene.tap(find.text('批量下载'));
    await scene.tap(find.text('第2集'));
    await scene.tap(find.text('备用线'));
    await scene.tap(find.text('第3集'));
    await scene.tap(find.text('加入下载（1）'));
    expect(scene.workspace.downloads, [2]);
    expect(scene.workspace.downloadRoads, ['备用线']);
  });

  testWidgets('全选本段可以撤销，停止加入只等待当前集回执', (tester) async {
    final scene = _Scene(tester);
    final pending = scene.workspace.pendingDownload = Completer<void>();
    await scene.open(width: 360, scale: 1.3);
    await scene.episodes();
    await scene.tap(find.text('批量下载'));
    await scene.tap(find.byTooltip('全选本段'));
    expect(find.text('加入下载（50）'), findsOneWidget);
    await scene.tap(find.byTooltip('取消本段全选'));
    expect(find.text('加入下载（0）'), findsOneWidget);
    await scene.tap(find.byTooltip('全选本段'));
    await scene.tap(find.text('加入下载（50）'));
    scene.checkLayout();
    expect(scene.workspace.downloads, [0]);
    await scene.tap(find.textContaining('停止加入'));
    expect(find.textContaining('正在停止'), findsOneWidget);
    pending.complete();
    await scene.frame();
    expect(scene.workspace.downloads, [0]);
    expect(find.text('加入下载（49）'), findsOneWidget);
  });

  testWidgets('部分失败保留失败项，重试不会重复提交已成功任务', (tester) async {
    final scene = _Scene(tester);
    scene.workspace.rejectIndex = 2;
    await scene.open();
    await scene.episodes();
    await scene.tap(find.text('批量下载'));
    await scene.tap(find.text('第2集'));
    await scene.tap(find.text('第3集'));
    await scene.tap(find.text('加入下载（2）'));
    expect(find.text('已加入 1 集，1 集未加入'), findsOneWidget);
    scene.workspace.rejectIndex = null;
    await tester.pump(const Duration(seconds: 5));
    await scene.frame();
    await scene.tap(find.text('加入下载（1）'));
    expect(scene.workspace.downloads, [1, 2, 2]);
  });

  testWidgets('窄屏大字号下选源、重搜、分集和批量选择无文字裁切', (tester) async {
    final scene = _Scene(tester);
    scene.workspace.sources[1] = const AnimeExtensionItem(
      id: 'beta',
      name: '已确认签名的合成长名称片源海外分组备用版',
      enabled: true,
      repoId: 'sample',
      canProbe: true,
    );
    await scene.open(width: 360, scale: 1.3);
    await scene.tap(find.byTooltip('为${scene.workspace.sources[1].name}测速'));
    scene.checkLayout();
    await scene.tap(find.byTooltip('为源甲改词重搜'));
    scene.checkLayout();
    await scene.tap(find.text('星海拾光'));
    await scene.tap(find.text('重搜'));
    await scene.episodes();
    scene.checkLayout();
    await scene.tap(find.text('批量下载'));
    await scene.tap(find.text('第1集'));
    scene.checkLayout();
  });
}
