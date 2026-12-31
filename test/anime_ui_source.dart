import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:superxd/domain/anime_kazumi_rule.dart' as rule;
import 'package:superxd/domain/anime_models.dart';
import 'package:superxd/domain/campus_platform.dart';
import 'package:superxd/domain/endpoint_route.dart';
import 'package:superxd/theme/campus_empty.dart';
import 'package:superxd/theme/campus_glass_button.dart';
import 'package:superxd/theme/campus_icons.dart';
import 'package:superxd/theme/campus_palette.dart';
import 'package:superxd/theme/campus_surface.dart';
import 'package:superxd/theme/campus_transitions.dart';
import 'package:superxd/toolbox/cinema/anime/anime_browse_port.dart';
import 'package:superxd/toolbox/cinema/anime/anime_detail_page.dart';
import 'package:superxd/toolbox/cinema/anime/anime_downloads_port.dart';
import 'package:superxd/toolbox/cinema/anime/anime_extensions_port.dart';
import 'package:superxd/toolbox/cinema/anime/anime_service.dart';
import 'package:superxd/toolbox/cinema/anime/anime_source_port.dart';
import 'package:superxd/toolbox/cinema/anime/anime_source_sheet.dart';
import 'package:superxd/toolbox/cinema/anime/anime_ui_kit.dart' show AnimeProgressLine;
import 'package:superxd/toolbox/cinema/anime/player/anime_player_page.dart';
import 'package:superxd/toolbox/endpoint_route_sheet.dart';

import 'anime_player_flow.dart' show FlowFixture;
import 'anime_ui_support.dart';
import 'form_layout_support.dart';
import 'text_fit_support.dart';

final _subject = AnimeSubject(subjectId: 'sky', title: '合成星轨', aliases: const ['星海拾光'], updatedAt: DateTime.utc(2026));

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

class _Workspace extends FakeAnimeWorkspace
    implements AnimeSourcePort, AnimeSourceChallengePort, AnimeExtensionsPort, AnimeDownloadsPort, AnimeBrowsePort {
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
  final verifications = <String>[];
  final verify = Completer<bool>();
  void Function()? verifyBackground;
  bool challengeChapters = false;

  @override
  Future<bool> verifySource(String id, {required Future<void> cancel, void Function()? onBackground}) {
    verifications.add(id);
    verifyBackground = onBackground;
    return verify.future;
  }

  final bindings = <AnimeSourceBinding>[];
  @override
  bool autoBrowseAllowed = true;
  @override
  final downloadTasks = <AnimeDownloadItem>[];
  @override
  Future<void> downloadsReady({bool retry = false}) async {}
  @override
  Stream<void> get downloadChanges => changes?.stream ?? const Stream.empty();
  StreamController<void>? changes;
  final identityReads = <Set<String>>[];
  final trackingReads = <(String, Set<String>)>[];
  final progress = <String, AnimeWatchProgress?>{};
  Completer<Map<String, AnimeWatchProgress?>>? pendingProgress;

  @override
  Future<Map<String, AnimeWatchProgress?>> loadTrackingProgress(String subjectId, Set<String> episodeIds) async {
    trackingReads.add((subjectId, Set.of(episodeIds)));
    final waiting = pendingProgress;
    pendingProgress = null;
    if (waiting != null) return waiting.future;
    return {for (final id in episodeIds) if (progress.containsKey(id)) id: progress[id]};
  }

  @override
  Future<String?> offlinePath(String taskKey) async => 'sample.mp4';
  @override
  Future<AnimeWatchProgress?> loadProgress(String subjectId, String episodeId) async => null;
  @override
  Future<List<AnimeRouteStat>> listRouteStats(String sourceId) async => [
    AnimeRouteStat(
      sourceId: sourceId,
      roadKey: 'road:0',
      successes: 3,
      firstFrameMs: 220,
      updatedAt: DateTime.utc(2026),
    ),
  ];
  List<rule.AnimeRuleRoad>? roads;

  @override
  Future<List<AnimeSourceBinding>> listSourceBindings(String subjectId) async => bindings;
  final probes = <String>[];
  List<AnimeRouteMeasurement> measurements = const [
    (id: 'main', health: AnimeRouteHealth.ok, rttMs: 901),
    (id: 'backup', health: AnimeRouteHealth.timeout, rttMs: 7),
    (id: 'other', health: AnimeRouteHealth.ok, rttMs: 48),
  ];
  final chapters = <(String, String)>[];
  final persistedEpisodes = <AnimeEpisode>[];
  final writes = <String>[];
  @override
  Future<void> saveSearchHistory(AnimeSearchHistoryItem item) async => writes.add('search');
  @override
  Future<void> saveProgress(AnimeWatchProgress progress) async => writes.add('progress');
  @override
  Future<void> saveSourceBinding(AnimeSourceBinding binding) async => writes.add('binding');
  final downloads = <int>[];
  final downloadSeasons = <String>[];
  final downloadRoads = <String>[];
  final legacyChoices = <bool?>[];
  bool hasLegacy = false;
  int? rejectIndex;
  Completer<void>? pendingList;
  Completer<void>? pendingSubject;
  Completer<void>? pendingDownload;
  Completer<void>? pendingProbe;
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
    await pendingProbe?.future;
    if (holdProbe) {
      await cancel;
      probeCancelled = true;
    }
    return measurements;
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
    if (challengeChapters) throw const AnimeSourceChallenge();
    if (holdChapters) {
      await cancel;
      chaptersCancelled = true;
    }
    return rule.AnimeRuleChaptersResult(roads ?? [_road('主线', 115), _road('备用线', 6)], const []);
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
  Future<Map<String, AnimeEpisode>> loadEpisodeIdentities(String subjectId, Set<String> episodeIds) async {
    identityReads.add(episodeIds);
    return {
      for (final item in await listEpisodes(subjectId))
        if (episodeIds.contains(item.episodeId)) item.episodeId: item,
    };
  }

  @override
  Future<List<AnimeEpisode>> listEpisodes(String subjectId, {String? seasonId}) async => [
    AnimeEpisode(subjectId: subjectId, seasonId: 's1', episodeId: 'ep:main:2', episodeNumber: 2, bangumiEpisodeId: 202),
  ];
}

class _MultiSeasonWorkspace extends _Workspace {
  @override
  Future<List<AnimeSeason>> listSeasons(String subjectId) async => [
    for (final number in [1, 2]) AnimeSeason(subjectId: subjectId, seasonId: 's$number', seasonNumber: number),
  ];

  @override
  Future<List<AnimeEpisode>> listEpisodes(String subjectId, {String? seasonId}) async => [
    AnimeEpisode(subjectId: subjectId, seasonId: 's2', episodeId: 'ep:main:13', episodeNumber: 13),
  ];
}

class _IndexedWorkspace extends _Workspace implements AnimeOfflineIndexPort {
  final indexed = <(String, String, String, String, String?)>{};

  @override
  AnimeOfflineIndex get offlineIndex => (
    hasSubject: (subjectId) => indexed.any((entry) => entry.$1 == subjectId),
    hasEpisode: (row) => indexed.contains((row.subjectId, row.episodeId, row.sourceId, row.roadKey, row.sourceDigest)),
  );
}

Finder _episode(int number, {int road = 0}) => find.byKey(ValueKey((road, number - 1)));

Finder _sourceCard(String id) => find.byKey(ValueKey(id));

Finder get _milliseconds => find.textContaining(RegExp(r'\d+\s*ms'), findRichText: true);

class _Scene {
  _Scene(this.tester, {_Workspace? workspace}) : workspace = workspace ?? _Workspace();

  final WidgetTester tester;
  final _Workspace workspace;
  final played = <AnimePlayLaunchRequest>[];

  late final AnimeService service;

  Future<void> open({
    double width = 411,
    double scale = 1,
    bool player = true,
    AnimeEpisode? target,
    bool cache = false,
    bool incognito = false,
    AnimePlayerLauncher? launcher,
  }) async {
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    service = AnimeService(
      workspace: workspace,
      launcher: launcher,
      onOpenPlayer: player && launcher == null ? (request) async => played.add(request) : null,
    );
    addTearDown(service.dispose);
    if (incognito) await service.setIncognito(true);
    await animePump(
      tester,
      Scaffold(
        body: Builder(
          builder: (context) => FilledButton(
            onPressed: () => (cache ? showAnimeCacheSheet : showAnimeSourceSheet)(
              context,
              service: service,
              subject: _subject,
              target: target,
            ),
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

  Future<void> menu(String source, String action) async {
    await tap(find.byTooltip('$source的更多操作'));
    await tap(find.text(action));
  }

  Future<void> episodes() async {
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
  const target = AnimeEpisode(
    subjectId: 'sky',
    episodeId: 'ep:main:95',
    seasonId: 's2',
    episodeNumber: 95,
    bangumiEpisodeId: 295,
  );

  testWidgets('搜源选集后从播放器查看详情，先退出旧会话并收起选源', (tester) async {
    final scene = _Scene(tester);
    final flow = FlowFixture();
    await scene.open(
      launcher: (context, service, request) {
        final generated = flow.args();
        final source = AnimePlayerSource(
          sourceId: request.sourceId,
          name: '源甲',
          roadKey: request.roadKey,
          roadName: '主线',
          episodes: [request.episode],
          resolve: generated.current!.resolve,
        );
        return AnimePlayerPage(
          args: AnimePlayerArgs.online(
            subject: request.subject,
            episode: request.episode,
            current: source,
            sources: [source],
          ),
          workspace: flow.workspace,
          service: service,
          createEngine: flow.createEngine,
          setAwake: flow.setAwake,
        ).push(context, trackRoute: service.trackRoute);
      },
    );
    await scene.episodes();
    await scene.tap(_episode(1));
    await tester.pumpAndSettle();
    expect(flow.engine.state.playing, isTrue);
    await tester.tap(find.text('简介'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('打开番剧详情'));
    await tester.pumpAndSettle();
    expect(scene.service.cancelPlayback, isNull);
    expect(flow.engine.disposed, isTrue);
    expect(find.byType(AnimePlayerPage, skipOffstage: false), findsNothing);
    expect(find.byType(AnimeSourceSheet, skipOffstage: false), findsNothing);
    expect(find.byType(AnimeDetailPage), findsOneWidget);
    await tester.tap(find.text('搜源观看'));
    await tester.pumpAndSettle();
    expect(find.text('选择番源'), findsOneWidget);
    await flow.close(tester);
  });

  testWidgets('首个可用番源只展开一次，用户收起后迟到结果不再展开', (tester) async {
    final scene = _Scene(tester);
    final stream = scene.workspace.holdSearch();
    await scene.open();
    expect(tester.widget<CampusSheetPanel>(find.byType(CampusSheetPanel)).initialMaxFraction, .88);
    expect(find.text('选择番源'), findsOneWidget);
    stream.add(_hit('beta'));
    await scene.frame();
    expect(find.text('合成正片'), findsOneWidget);
    await scene.tap(find.text('源乙'));
    expect(find.text('合成正片'), findsNothing);
    stream.add(_hit('alpha'));
    await stream.close();
    await scene.frame();
    expect(find.text('1项匹配'), findsNWidgets(2));
    expect(find.text('合成正片'), findsNothing);
    await scene.tap(find.text('源甲'));
    await scene.episodes();
    await tester.binding.handlePopRoute();
    await scene.frame();
    expect(find.text('选择番源'), findsOneWidget);
    expect(find.text('合成正片'), findsOneWidget);
  });

  testWidgets('番源共用一张惰性分组卡，改词和测速在菜单内，顶栏与行尾为普通按钮', (tester) async {
    final scene = _Scene(tester);
    await scene.open(width: 392);
    expect(find.byType(CampusSliverCard), findsOneWidget);
    expect(find.descendant(of: find.byType(CampusSliverCard), matching: find.byType(SliverList)), findsOneWidget);
    expect(find.descendant(of: _sourceCard('beta'), matching: find.byType(CampusCardRow)), findsOneWidget);
    final name = find.text('源乙');
    final state = find.descendant(of: _sourceCard('beta'), matching: find.text('1项匹配'));
    expect(tester.getSize(_sourceCard('alpha')).height, inInclusiveRange(72, 76));
    expect(tester.getTopLeft(state).dy, greaterThanOrEqualTo(tester.getBottomLeft(name).dy));
    expect(find.text('测速'), findsNothing);
    expect(find.text('改词重搜'), findsNothing);
    expect(find.byType(CampusGlassCircleButton), findsNothing);
    void checkButton(String label) {
      final button = find.byWidgetPredicate((w) => w is IconButton && w.tooltip == label);
      expect(tester.getSize(button), const Size.square(48));
    }

    for (final label in ['改词重搜', '关闭选源', '源乙的更多操作']) {
      checkButton(label);
    }
    await scene.tap(find.byTooltip('源甲的更多操作'));
    expect(find.text('测速'), findsNothing);
    expect(find.text('改词重搜'), findsOneWidget);
    await tester.binding.handlePopRoute();
    await scene.frame();
    await scene.tap(state);
    await scene.tap(find.text('合成正片'));
    expect(scene.workspace.chapters.single.$1, 'beta');
    expect(find.byType(CampusGlassCircleButton), findsNothing);
    checkButton('返回匹配');
    checkButton('关闭选源');
  });

  testWidgets('置顶优先，最近常用的成功番源只加推荐标记', (tester) async {
    final scene = _Scene(tester);
    scene.workspace.sources[1] = const AnimeExtensionItem(id: 'beta', name: '源乙', enabled: true, pinned: true);
    scene.workspace.bindings.add(
      AnimeSourceBinding(
        subjectId: 'sky',
        sourceId: 'alpha',
        sourceSubjectId: 'test',
        roadKey: 'road:0',
        updatedAt: DateTime.utc(2026),
      ),
    );
    await scene.open();
    expect(scene.workspace.searches.single.$2, ['beta', 'alpha']);
    expect(tester.getTopLeft(find.text('源乙')).dy, lessThan(tester.getTopLeft(find.text('源甲')).dy));
    expect(find.descendant(of: find.byKey(const ValueKey('alpha')), matching: find.text('推荐')), findsOneWidget);
  });

  testWidgets('验证仅点按后发起，原生对话框关闭恢复焦点后只重试当前番源', (tester) async {
    final scene = _Scene(tester);
    final stream = scene.workspace.holdSearch();
    await scene.open(width: 320, scale: 1.3);
    stream.add(const AnimeSourceHit(sourceId: 'alpha', status: AnimeSourceStatus.timeout));
    stream.add(_hit('beta', captcha: true));
    await stream.close();
    await scene.frame();
    expect(find.text('超时'), findsOneWidget);
    expect(find.text('需验证'), findsOneWidget);
    expect(find.text('所有番源都没有搜到'), findsOneWidget);
    expect(find.text('换个名字搜'), findsNothing);
    expect(find.byTooltip('改词重搜'), findsOneWidget);
    expect(find.text('番源管理'), findsOneWidget);
    scene.checkLayout();
    await scene.tap(find.text('重试'));
    expect(scene.workspace.searches.last.$2, ['alpha']);
    expect(find.text('1项匹配'), findsOneWidget);
    expect(scene.workspace.verifications, isEmpty);
    await scene.tap(find.text('进行验证'));
    expect(scene.workspace.verifications, ['beta']);
    expect(find.text('验证中'), findsOneWidget);
    debugCampusOsOverride = CampusOs.android;
    addTearDown(() => debugCampusOsOverride = null);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
    await scene.frame();
    expect(find.text('验证中'), findsOneWidget);
    scene.workspace.verify.complete(true);
    await scene.frame();
    expect(scene.workspace.searches, hasLength(2));
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await scene.frame();
    expect(scene.workspace.searches.last.$2, ['beta']);
    expect(find.text('1项匹配'), findsNWidgets(2));
    expect(find.text('合成正片'), findsNothing);
    scene.checkLayout();
  });

  testWidgets('验证期间保留另一番源在途搜索，完成验证回前台后只重试已验证源', (tester) async {
    debugCampusOsOverride = CampusOs.android;
    addTearDown(() => debugCampusOsOverride = null);
    final scene = _Scene(tester);
    final stream = scene.workspace.holdSearch();
    await scene.open();
    stream.add(_hit('beta', captcha: true));
    await scene.frame();
    expect(find.text('需验证'), findsOneWidget);
    await scene.tap(find.text('进行验证'));
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
    await scene.frame();
    expect(stream.hasListener, isTrue);
    stream.add(_hit('alpha'));
    await stream.close();
    scene.workspace.verify.complete(true);
    await scene.frame();
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await scene.frame();
    expect(scene.workspace.searches.last.$2, ['beta']);
    expect(find.text('1项匹配'), findsNWidgets(2));
  });

  testWidgets('Android 验证期间退后台且未完成验证时取消并发搜索，回前台无永久转圈', (tester) async {
    debugCampusOsOverride = CampusOs.android;
    addTearDown(() => debugCampusOsOverride = null);
    final scene = _Scene(tester);
    final hanging = scene.workspace.holdSearch();
    await scene.open();
    hanging.add(_hit('beta', captcha: true));
    await scene.frame();
    await scene.tap(find.text('进行验证'));
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
    await scene.frame();
    scene.workspace.verify.complete(false);
    await scene.frame();
    expect(hanging.hasListener, isFalse);
    await hanging.close();
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await scene.frame();
    expect(find.text('已停止'), findsOneWidget);
    expect(find.text('验证中'), findsNothing);
  });

  testWidgets('Android 验证页内按 Home 退后台时立即停止其他番源搜索，返回完成验证仅重试已验证源', (tester) async {
    debugCampusOsOverride = CampusOs.android;
    addTearDown(() => debugCampusOsOverride = null);
    final scene = _Scene(tester);
    final stream = scene.workspace.holdSearch();
    await scene.open();
    stream.add(_hit('beta', captcha: true));
    await scene.frame();
    await scene.tap(find.text('进行验证'));
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
    await scene.frame();
    expect(stream.hasListener, isTrue);

    // 用户在验证页按 Home：原生通知宿主退后台，立即取消其他番源搜索但保留当前验证。
    scene.workspace.verifyBackground?.call();
    await scene.frame();
    expect(stream.hasListener, isFalse);
    await stream.close();
    expect(find.text('验证中'), findsOneWidget);

    // 用户返回并完成验证：仅重试已验证的 beta，alpha 保持已停止。
    scene.workspace.verify.complete(true);
    await scene.frame();
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await scene.frame();
    expect(scene.workspace.searches.last.$2, ['beta']);
    expect(find.text('1项匹配'), findsOneWidget);
    expect(find.text('已停止'), findsOneWidget);
  });

  testWidgets('非 Android 平台验证中仅短暂失焦保留搜索，真实退后台立即撤销', (tester) async {
    debugCampusOsOverride = CampusOs.ios;
    addTearDown(() => debugCampusOsOverride = null);
    final scene = _Scene(tester);
    final stream = scene.workspace.holdSearch();
    await scene.open();
    stream.add(_hit('beta', captcha: true));
    await scene.frame();
    await scene.tap(find.text('进行验证'));
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    await scene.frame();
    expect(stream.hasListener, isTrue);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
    await scene.frame();
    expect(stream.hasListener, isFalse);
    scene.workspace.verify.complete(true);
    await stream.close();
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await scene.frame();
    expect(scene.workspace.searches, hasLength(1));
  });

  testWidgets('分集遇验证保留原条目，完成后只重试分集', (tester) async {
    final scene = _Scene(tester);
    scene.workspace.challengeChapters = true;
    await scene.open();
    await scene.tap(find.text('合成正片'));
    expect(find.text('需验证'), findsOneWidget);
    expect(scene.workspace.verifications, isEmpty);
    await scene.tap(find.text('进行验证'));
    scene.workspace.challengeChapters = false;
    scene.workspace.verify.complete(true);
    await scene.frame();
    expect(scene.workspace.searches, hasLength(1));
    expect(scene.workspace.chapters, [('alpha', 'ref-alpha'), ('alpha', 'ref-alpha')]);
    expect(scene.workspace.verifications, ['alpha']);
    scene.checkLayout();
  });

  testWidgets('全局改词重搜撤销旧请求，未授权、限流、没有这部番和打不开逐一显示', (tester) async {
    final scene = _Scene(tester);
    final stream = scene.workspace.holdSearch();
    await scene.open();
    final second = scene.workspace.holdSearch();
    await scene.tap(find.byTooltip('改词重搜'));
    await scene.tap(find.text('星海拾光'));
    await scene.tap(find.text('重搜'));
    expect(stream.hasListener, isFalse);
    await stream.close();
    expect(scene.workspace.searches.last.$1, '星海拾光');
    expect(scene.workspace.searches.last.$2, ['alpha', 'beta']);
    second.add(const AnimeSourceHit(sourceId: 'alpha', status: AnimeSourceStatus.denied));
    second.add(const AnimeSourceHit(sourceId: 'beta', status: AnimeSourceStatus.rateLimited));
    await second.close();
    await scene.frame();
    expect(find.text('联网受限'), findsOneWidget);
    expect(find.text('限流'), findsOneWidget);
    final third = scene.workspace.holdSearch();
    await scene.tap(find.text('搜索全部'));
    third.add(const AnimeSourceHit(sourceId: 'alpha', status: AnimeSourceStatus.failed));
    third.add(const AnimeSourceHit(sourceId: 'beta', status: AnimeSourceStatus.noMatch));
    await third.close();
    await scene.frame();
    expect(find.text('不可达'), findsOneWidget);
    expect(find.text('没有这部番'), findsOneWidget);
  });

  testWidgets('取线路时可直接切换番源，旧回执作废', (tester) async {
    final scene = _Scene(tester);
    scene.workspace.holdChapters = true;
    await scene.open();
    await scene.episodes();
    await scene.tap(find.text('源乙'));
    expect(scene.workspace.chaptersCancelled, isTrue);
    scene.workspace.holdChapters = false;
    await scene.tap(find.text('合成正片'));
    await scene.tap(_episode(2));
    expect(scene.played.single.sourceId, 'beta');
    expect(scene.played.single.episodeIndex, 1);
  });

  testWidgets('目标集跨段定位，只有同类型唯一集号可补齐真实分集编号', (tester) async {
    final scene = _Scene(tester);
    await scene.open(width: 360, scale: 1.3, target: target);
    expect(find.textContaining('第95集'), findsOneWidget);
    await scene.episodes();
    expect(_episode(95).hitTestable(), findsOneWidget);
    final semantics = tester.widget<Semantics>(find.byKey(const ValueKey((0, 94))));
    expect(semantics.properties.selected, isTrue);
    expect(semantics.properties.label, contains('目标集'));
    final number = find.descendant(of: _episode(95), matching: find.text('95'));
    expect(tester.widget<Text>(number).style?.color, CampusPalette.of(tester.element(number)).primary);
    expect(scene.workspace.trackingReads.single.$2, {for (var i = 51; i <= 100; i++) 'ep:main:$i'});
    await scene.tap(_episode(95));
    expect(scene.played.single.episodeId, 'ep:main:95');
    expect(scene.played.single.episode.bangumiEpisodeId, 295);
    expect(scene.workspace.persistedEpisodes.single.bangumiEpisodeId, 295);
    await tester.drag(find.byType(CustomScrollView), const Offset(0, 2000));
    await scene.frame();
    await scene.tap(find.text('备用线'));
    expect(find.text('这条线路没有匹配到目标集'), findsOneWidget);
    scene.checkLayout();
  });

  testWidgets('缓存入口预选目标集，确认前不提交，重号不预选', (tester) async {
    final scene = _Scene(tester);
    await scene.open(target: target, cache: true);
    await scene.episodes();
    expect(scene.workspace.downloads, isEmpty);
    await scene.tap(find.text('加入下载（1）'));
    expect(scene.workspace.downloads, [94]);
    await scene.tap(find.byTooltip('返回匹配'));
    final road = _road('重号线路', 95);
    scene.workspace.roads = [
      rule.AnimeRuleRoad('重号线路', [road.episodes.last, road.episodes.last]),
    ];
    await scene.tap(find.text('合成正片'));
    expect(find.text('加入下载（0）'), findsOneWidget);
    expect(find.text('这条线路没有匹配到目标集'), findsOneWidget);
  });

  for (final close in [false, true]) {
    testWidgets('播放准备未完成时${close ? '关闭选源' : '返回匹配'}，取消本次准备并丢弃迟到结果', (tester) async {
      final scene = _Scene(tester);
      final waiting = Completer<void>();
      await scene.open(
        launcher: (_, service, request) async {
          await waiting.future;
          if (!service.preparationCancelled) scene.played.add(request);
        },
      );
      await scene.episodes();
      await scene.tap(_episode(1));
      expect(scene.service.cancelPlayback, isNotNull);
      expect(scene.service.preparationCancelled, isFalse);
      await scene.tap(find.byTooltip(close ? '关闭选源' : '返回匹配'));
      expect(scene.service.preparationCancelled, isTrue);
      waiting.complete();
      await scene.frame();
      expect(scene.played, isEmpty);
      if (close) {
        expect(find.byType(CampusSheetPanel), findsNothing);
      } else {
        await scene.tap(find.text('源乙'));
        await scene.tap(find.text('合成正片'));
        await scene.tap(_episode(2));
        expect(scene.played.single.sourceId, 'beta');
        expect(scene.played.single.episodeIndex, 1);
      }
    });
  }

  testWidgets('另一个入口占用播放器时返回匹配，不撤销其他入口的准备', (tester) async {
    final scene = _Scene(tester);
    final waiting = Completer<void>();
    await scene.open(launcher: (_, service, request) => waiting.future);
    await scene.episodes();
    final pending = scene.service.openPlayer(
      tester.element(find.byType(AnimeSourceSheet)),
      AnimePlayLaunchRequest(subject: _subject, sourceId: 'beta', episodeId: 'ep:main:3'),
    );
    await scene.tap(_episode(1));
    await scene.tap(find.byTooltip('返回匹配'));
    expect(scene.service.preparationCancelled, isFalse);
    waiting.complete();
    await pending;
    await scene.frame();
  });

  testWidgets('目录重号或未查完只传真实键，即使番源内同号唯一也不自动勾选', (tester) async {
    final scene = _Scene(tester);
    final ambiguous = AnimeEpisode.fromJson({...target.toJson(), 'episodeId': 'bgmep:295'});
    await scene.open(target: ambiguous, cache: true);
    await scene.episodes();
    expect(find.text('加入下载（0）'), findsOneWidget);
    expect(find.text('这条线路没有匹配到目标集'), findsOneWidget);
    expect(scene.workspace.persistedEpisodes, isEmpty);
    expect(scene.workspace.downloads, isEmpty);
  });

  testWidgets('T17 无痕搜源播放不写搜索、进度和分集映射', (tester) async {
    final scene = _Scene(tester);
    await scene.open(target: target, incognito: true);
    expect(scene.service.settings.incognito, isTrue);
    await scene.episodes();
    await scene.tap(_episode(95));
    expect(scene.played.single.episodeId, 'ep:main:95');
    expect(scene.workspace.persistedEpisodes, isEmpty);
    expect(scene.workspace.writes, isEmpty);
    expect(scene.workspace.trackingReads, isEmpty);
  });

  testWidgets('自动浏览关闭时先列出已下载，显式联网后才发起搜索', (tester) async {
    final scene = _Scene(tester);
    scene.workspace.autoBrowseAllowed = false;
    scene.workspace.downloadTasks.addAll([
      for (final state in [AnimeDownloadState.completed, AnimeDownloadState.failed])
        AnimeDownloadItem(
          taskKey: state.name,
          subject: _subject,
          episodeId: target.episodeId,
          episodeTitle: state == AnimeDownloadState.completed ? '本机正片' : '不可播放',
          sourceId: 'alpha',
          roadKey: 'road:0',
          state: state,
          episode: target,
        ),
    ]);
    await scene.open();
    expect(find.text('动漫浏览未联网'), findsOneWidget);
    expect(find.text('不可播放'), findsNothing);
    await scene.tap(find.text('本机正片'));
    expect(scene.played.single.offlinePath, 'sample.mp4');
    expect(scene.workspace.searches, isEmpty);
    await scene.tap(find.text('联网搜源'));
    expect(scene.workspace.searches, hasLength(1));
    expect(find.text('1项匹配'), findsNWidgets(2));
  });

  testWidgets('窄屏大字且无离线成品时空态保留联网搜源', (tester) async {
    final scene = _Scene(tester);
    scene.workspace.autoBrowseAllowed = false;
    await scene.open(width: 320, scale: 1.5);
    final empty = tester.widget<CampusActivityEmpty>(find.byType(CampusActivityEmpty));
    expect(empty.title, '动漫浏览未联网');
    expect(empty.subtitle, '还没有下载这部番');
    expect(scene.workspace.searches, isEmpty);
    scene.checkLayout();
    await scene.tap(find.text('联网搜源'));
    expect(scene.workspace.searches, hasLength(1));
    expect(find.byType(CampusActivityEmpty), findsNothing);
    scene.checkLayout();
  });

  testWidgets('恢复的片源检索别名仅交给对应来源，搜索全部也保持隔离', (tester) async {
    final scene = _Scene(tester);
    scene.workspace.bindings.add(
      AnimeSourceBinding(
        subjectId: _subject.subjectId,
        sourceId: 'beta',
        sourceSubjectId: 'sample',
        searchAlias: '合成专名',
        updatedAt: DateTime.utc(2026),
      ),
    );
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
    expect(find.text('暂无已启用的番源'), findsOneWidget);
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
    expect(find.descendant(of: beta, matching: find.text('1项匹配')), findsOneWidget);
    expect(find.descendant(of: alpha, matching: find.text('1项匹配')), findsNothing);
    expect(find.text('停止'), findsOneWidget);
    stream.add(_hit('alpha', captcha: true));
    await stream.close();
    await scene.frame();
    expect(find.textContaining('需验证'), findsOneWidget);
    expect(tester.getTopLeft(alpha).dy, lessThan(tester.getTopLeft(beta).dy));
    expect(find.text('搜索全部'), findsOneWidget);
  });

  testWidgets('手动停止取消未完成的查询，重新搜索仅展示新结果', (tester) async {
    final scene = _Scene(tester);
    final stream = scene.workspace.holdSearch();
    await scene.open();
    expect(stream.hasListener, isTrue);
    await scene.tap(find.text('停止'));
    expect(stream.hasListener, isFalse);
    stream.add(_hit('alpha', captcha: true));
    await stream.close();
    await scene.tap(find.text('搜索全部'));
    expect(scene.workspace.searches, hasLength(2));
    expect(find.textContaining('需验证'), findsNothing);
    expect(find.text('1项匹配'), findsNWidgets(2));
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
    expect(find.textContaining('需验证'), findsOneWidget);
    await scene.menu('源甲', '改词重搜');
    await scene.tap(find.text('星海拾光'));
    await scene.tap(find.text('重搜'));
    expect(scene.workspace.searches.last.$1, '星海拾光');
    expect(scene.workspace.searches.last.$2, ['alpha']);
    expect(stream.hasListener, isTrue);
    stream.add(_hit('beta'));
    await stream.close();
    await scene.frame();
    expect(find.textContaining('需验证'), findsNothing);
    expect(find.text('1项匹配'), findsNWidgets(2));
  });

  testWidgets('关闭弹层通知片源测速停止，晚回结果不再触发重绘', (tester) async {
    final scene = _Scene(tester);
    scene.workspace.holdProbe = true;
    await scene.open();
    await scene.menu('源乙', '测速');
    expect(scene.workspace.probes, ['beta']);
    expect(scene.workspace.probeCancelled, isFalse);
    await tester.binding.handlePopRoute();
    await scene.frame();
    expect(scene.workspace.probeCancelled, isTrue);
    expect(_milliseconds, findsNothing);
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
    expect(_episode(1), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('改词只重新查询当前来源，别名可回填后再修改', (tester) async {
    final scene = _Scene(tester);
    await scene.open();
    await scene.menu('源甲', '改词重搜');
    await scene.tap(find.text('星海拾光'));
    final input = find.byType(EditableText);
    expect(tester.widget<EditableText>(input).controller.text, '星海拾光');
    await tester.enterText(input, '星海续篇');
    await scene.tap(find.text('重搜'));
    expect(scene.workspace.searches, hasLength(2));
    expect(scene.workspace.searches.last.$1, '星海续篇');
    expect(scene.workspace.searches.last.$2, ['alpha']);
  });

  testWidgets('搜源和验证不显示耗时，测速只汇总可达线路，全部阶段行高和顺序稳定', (tester) async {
    final scene = _Scene(tester);
    final stream = scene.workspace.holdSearch();
    await scene.open(width: 320, scale: 1.3);
    final first = _sourceCard('alpha');
    final second = _sourceCard('beta');
    final height = tester.getSize(first).height;
    expect(height, greaterThanOrEqualTo(72));
    void checkRows() {
      expect(tester.getSize(first).height, height);
      expect(tester.getSize(second).height, height);
      expect(tester.getTopLeft(first).dy, lessThan(tester.getTopLeft(second).dy));
      scene.checkLayout();
    }

    checkRows();
    await tester.pump(const Duration(milliseconds: 523));
    stream.add(_hit('alpha'));
    stream.add(_hit('beta', captcha: true));
    await stream.close();
    await scene.frame();
    checkRows();
    expect(_milliseconds, findsNothing);
    expect(find.byType(EndpointHealthPill), findsNothing);
    await scene.tap(find.text('进行验证'));
    checkRows();
    scene.workspace.verify.complete(true);
    await scene.frame();
    checkRows();
    expect(find.text('1项匹配'), findsNWidgets(2));
    expect(_milliseconds, findsNothing);
    expect(scene.workspace.probes, isEmpty);
    final pending = scene.workspace.pendingProbe = Completer<void>();
    await scene.menu('源乙', '测速');
    checkRows();
    expect(_milliseconds, findsNothing);
    pending.complete();
    await scene.frame();
    checkRows();
    expect(find.text('48ms'), findsOneWidget);
    expect(_milliseconds, findsOneWidget);
    expect(find.descendant(of: second, matching: find.byType(EndpointHealthPill)), findsOneWidget);
    expect(scene.workspace.probes, ['beta']);
  });

  testWidgets('测速和搜索各自保留状态，测速全失败仍可查线路且没有耗时读数', (tester) async {
    final scene = _Scene(tester);
    final workspace = scene.workspace;
    final stream = workspace.holdSearch();
    await scene.open();
    stream.add(_hit('alpha'));
    stream.add(_hit('beta', captcha: true));
    await stream.close();
    await scene.frame();
    await scene.menu('源乙', '测速');
    final row = _sourceCard('beta');
    expect(find.descendant(of: row, matching: find.text('需验证')), findsOneWidget);
    expect(find.descendant(of: row, matching: find.text('48ms')), findsOneWidget);
    expect(workspace.verifications, isEmpty);
    workspace.measurements = const [
      (id: 'main', health: AnimeRouteHealth.timeout, rttMs: 4000),
      (id: 'backup', health: AnimeRouteHealth.unavailable, rttMs: 220),
    ];
    await scene.menu('源乙', '测速');
    expect(_milliseconds, findsNothing);
    expect(find.descendant(of: row, matching: find.text('需验证')), findsOneWidget);
    await scene.tap(find.text('进行验证'));
    workspace.verify.complete(true);
    await scene.frame();
    expect(find.descendant(of: row, matching: find.text('1项匹配')), findsOneWidget);
    expect(find.descendant(of: row, matching: find.text('超时')), findsOneWidget);
    await scene.tap(find.byType(EndpointHealthPill));
    final sheet = find.byType(EndpointRouteSheet);
    expect(find.descendant(of: sheet, matching: find.text('不可达')), findsOneWidget);
    expect(_milliseconds, findsNothing);
    expect(workspace.probes, ['beta', 'beta']);
    expect(workspace.verifications, ['beta']);
  });

  testWidgets('诊断只读单次 UTC 测量，重新打开不刷新、不切线，撤权连同子弹层一起回收', (tester) async {
    final scene = _Scene(tester);
    await scene.open();
    await scene.menu('源乙', '测速');
    final pill = find.byType(EndpointHealthPill);
    final at = tester.widget<EndpointHealthPill>(pill).snapshot.probedAt!;
    expect(at.isUtc, isTrue);
    for (var i = 0; i < 2; i++) {
      await scene.tap(pill);
      final sheet = find.byType(EndpointRouteSheet);
      final diagnostic = tester.widget<EndpointRouteSheet>(sheet);
      expect(diagnostic.diagnostic, '');
      expect(diagnostic.subtitle, '源乙');
      expect([
        diagnostic.onSelect, diagnostic.onProbe, diagnostic.onProbeOne, diagnostic.onReset,
        diagnostic.onCancel, diagnostic.onEdit, diagnostic.onVerify,
      ], everyElement(isNull));
      final group = diagnostic.groups.single;
      expect(group.scope, EndpointScope.animeSource);
      expect(group.currentCandidateId, isNull);
      expect(group.selectionRevision, 0);
      expect(group.selectionOrigin, EndpointSelectionOrigin.auto);
      expect(group.lastProbedAt, at);
      expect(group.candidates.map((c) => c.probedAt), everyElement(at));
      expect(group.candidates.map((c) => c.candidateId), ['main', 'backup', 'other']);
      expect(group.candidates.map((c) => c.rttMs), [901, null, 48]);
      expect(group.candidates.map((c) => c.isRecommended), everyElement(isFalse));
      expect(find.descendant(of: sheet, matching: find.text('超时')), findsOneWidget);
      expect(find.descendant(of: sheet, matching: _milliseconds), findsNWidgets(2));
      if (i == 0) {
        await tester.binding.handlePopRoute();
        await scene.frame();
        expect(tester.widget<EndpointHealthPill>(pill).snapshot.probedAt, at);
      }
    }
    scene.service.dismissPages();
    await scene.frame();
    expect(find.byType(EndpointRouteSheet, skipOffstage: false), findsNothing);
    expect(find.byType(AnimeSourceSheet, skipOffstage: false), findsNothing);
    expect(scene.workspace.probes, ['beta']);
    expect(scene.workspace.searches, hasLength(1));
    expect(scene.workspace.chapters, isEmpty);
    expect(scene.workspace.verifications, isEmpty);
    expect(scene.workspace.writes, isEmpty);
  });

  testWidgets('分集网格固定每段 50 集，倒序播放按原始位置传集号', (tester) async {
    await loadCampusFonts(tester);
    final scene = _Scene(tester);
    await scene.open(width: 320, scale: 1.3);
    await scene.episodes();
    expect(find.text('1–50'), findsOneWidget);
    final sort = tester.getRect(find.text('倒序'));
    final download = tester.getRect(find.text('批量下载'));
    expect(download.height, sort.height);
    expect(download.center.dy, sort.center.dy);
    expect(download.left, greaterThan(sort.right));
    await scene.tap(find.text('51–100'));
    expect(_episode(51), findsOneWidget);
    expect(_episode(1), findsNothing);
    expect(find.text('100 集'), findsNothing);
    expect(find.text('101–115'), findsOneWidget);
    expect(scene.workspace.trackingReads.map((entry) => entry.$2.length), [50, 50]);
    await tester.drag(find.byType(CustomScrollView), const Offset(0, -550));
    await scene.frame();
    expect(_episode(51).hitTestable(), findsNothing);
    await scene.tap(find.text('倒序'));
    expect(_episode(115).hitTestable(), findsOneWidget);
    expect(scene.workspace.trackingReads.map((entry) => entry.$2.length), [50, 50, 15]);
    expect(tester.widget<Semantics>(_episode(114)).properties.label, contains('第114集'));
    await scene.tap(_episode(114));
    expect(scene.played.single.subject.subjectId, _subject.subjectId);
    expect(scene.played.single.sourceId, 'alpha');
    expect(scene.played.single.sourceRef, 'ref-alpha');
    expect(scene.played.single.episodeIndex, 113);
    expect(scene.played.single.episode.episodeNumber, 114);
    expect(scene.played.single.episode.seasonId, 's2');
    expect(scene.played.single.road!.episodes[113].name, '第114集');
  });

  testWidgets('窄屏四列按本段读取进度，已看和半看并存，已下载复核离线五元组', (tester) async {
    final workspace = _IndexedWorkspace();
    final scene = _Scene(tester, workspace: workspace);
    final changes = workspace.changes = StreamController<void>.broadcast();
    addTearDown(changes.close);
    final digest = animeSourceRefDigest('ref-alpha');
    workspace.indexed.addAll([
      ('sky', 'ep:main:1', 'alpha', 'road:0', digest),
      ('sky', 'ep:main:2', 'alpha', 'road:0', animeSourceRefDigest('other')),
      ('sky', 'ep:main:3', 'alpha', 'road:1', digest),
      ('sky', 'ep:main:4', 'beta', 'road:0', digest),
      ('sea', 'ep:main:5', 'alpha', 'road:0', digest),
    ]);
    workspace.progress['ep:main:1'] = AnimeWatchProgress(
      subjectId: 'sky',
      episodeId: 'ep:main:1',
      seasonId: 's2',
      completed: true,
      playbackCompleted: false,
      positionMs: 30000,
      durationMs: 60000,
      updatedAt: DateTime.utc(2026),
    );
    await scene.open(width: 320, scale: 1.3);
    await scene.episodes();
    expect(workspace.identityReads.single, workspace.trackingReads.single.$2);
    expect(workspace.trackingReads.single.$1, 'sky');
    expect(workspace.trackingReads.single.$2, {for (var i = 1; i <= 50; i++) 'ep:main:$i'});
    final first = tester.getRect(_episode(1));
    expect(first.width, greaterThanOrEqualTo(64));
    expect(first.height, greaterThanOrEqualTo(48));
    for (var n = 2; n <= 4; n++) {
      final rect = tester.getRect(_episode(n));
      expect(rect.top, first.top);
      expect(rect.left - tester.getRect(_episode(n - 1)).right, 4);
    }
    expect(tester.getRect(_episode(5)).top, greaterThan(first.bottom));
    expect(find.descendant(of: _episode(1), matching: find.byIcon(CampusIcons.resume)), findsNothing);
    expect(find.descendant(of: _episode(1), matching: find.byIcon(CampusIcons.check)), findsOneWidget);
    final download = find.descendant(of: _episode(1), matching: find.byIcon(CampusIcons.download));
    expect(tester.widget<Icon>(download).size, 12);
    final progress = find.descendant(of: _episode(1), matching: find.byType(AnimeProgressLine));
    expect(tester.widget<AnimeProgressLine>(progress).value, .5);
    expect(tester.getSize(progress).height, 3);
    String label(int episode, {int road = 0}) =>
        tester.widget<Semantics>(_episode(episode, road: road)).properties.label!;
    expect(label(1), allOf(contains('第1集'), contains('看过'), contains('已下载')));
    for (var n = 2; n <= 5; n++) {
      expect(label(n), isNot(contains('已下载')));
    }
    workspace.indexed.remove(('sky', 'ep:main:1', 'alpha', 'road:0', digest));
    changes.add(null);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 250));
    await scene.frame();
    expect(label(1), isNot(contains('已下载')));
    expect(workspace.trackingReads, hasLength(1));
    await scene.tap(find.text('备用线'));
    expect(label(3, road: 1), contains('已下载'));
    expect(workspace.trackingReads.map((read) => read.$2.length), [50, 6]);
    scene.checkLayout();
    await scene.tap(find.byTooltip('关闭选源'));
    expect(changes.hasListener, isFalse);
  });

  testWidgets('旧下载端口只承认同线路同摘要的成品，迟到的进度不能覆盖新线路', (tester) async {
    final scene = _Scene(tester);
    final workspace = scene.workspace;
    final waiting = workspace.pendingProgress = Completer<Map<String, AnimeWatchProgress?>>();
    workspace.downloadTasks.addAll([
      for (final (index, state, digest) in [
        (1, AnimeDownloadState.completed, 'ref-alpha'),
        (2, AnimeDownloadState.running, 'ref-alpha'),
        (3, AnimeDownloadState.completed, 'another'),
      ])
        AnimeDownloadItem(
          taskKey: 't$index',
          subject: _subject,
          episodeId: 'ep:main:$index',
          episodeTitle: '第$index集',
          sourceId: 'alpha',
          roadKey: 'road:1',
          sourceDigest: animeSourceRefDigest(digest),
          state: state,
        ),
    ]);
    await scene.open();
    await scene.episodes();
    expect(tester.widget<Semantics>(_episode(1)).properties.label, isNot(contains('已下载')));
    await scene.tap(find.text('备用线'));
    waiting.complete({
      'ep:main:1': AnimeWatchProgress(
        subjectId: 'sky', episodeId: 'ep:main:1', completed: true, updatedAt: DateTime.utc(2026),
      ),
    });
    await scene.frame();
    expect(workspace.trackingReads, hasLength(2));
    final first = tester.widget<Semantics>(_episode(1, road: 1));
    expect(first.properties.label, contains('已下载'));
    expect(first.properties.label, isNot(contains('看过')));
    for (var n = 2; n <= 3; n++) {
      expect(tester.widget<Semantics>(_episode(n, road: 1)).properties.label, isNot(contains('已下载')));
    }
  });

  testWidgets('多季首次选集按已存第二季显示进度、起播和入队', (tester) async {
    final workspace = _MultiSeasonWorkspace();
    workspace.progress['ep:main:13'] = AnimeWatchProgress(
      subjectId: 'sky', episodeId: 'ep:main:13', seasonId: 's2', positionMs: 60000,
      durationMs: 1200000, updatedAt: DateTime.utc(2026),
    );
    final scene = _Scene(tester, workspace: workspace);
    await scene.open();
    await scene.episodes();
    expect(workspace.identityReads.single, {for (var i = 1; i <= 50; i++) 'ep:main:$i'});
    expect(workspace.trackingReads.single.$2, workspace.identityReads.single);
    expect(tester.widget<Semantics>(_episode(13)).properties.label, contains('看到 60 秒'));
    await scene.tap(_episode(13));
    expect(scene.played.single.episode.seasonId, 's2');
    await scene.tap(find.text('批量下载'));
    await scene.tap(_episode(13));
    await scene.tap(find.text('加入下载（1）'));
    expect(workspace.downloadSeasons, ['s2']);
  });

  testWidgets('读进度期间改为无痕会丢弃迟到结果，关闭无痕后排除同号跨季记录', (tester) async {
    final scene = _Scene(tester);
    final workspace = scene.workspace;
    final waiting = workspace.pendingProgress = Completer<Map<String, AnimeWatchProgress?>>();
    for (final number in [1, 2, 3]) {
      final id = 'ep:main:$number';
      workspace.progress[id] = AnimeWatchProgress(
        subjectId: 'sky',
        episodeId: id,
        seasonId: number == 1 ? 's2' : 's1',
        completed: true,
        updatedAt: DateTime.utc(2026),
      );
    }
    await scene.open();
    await scene.episodes();
    expect(await scene.service.setIncognito(true), isTrue);
    waiting.complete(workspace.progress);
    await scene.frame();
    expect(workspace.trackingReads, hasLength(1));
    expect(tester.widget<Semantics>(_episode(1)).properties.label, isNot(contains('看过')));
    expect(await scene.service.setIncognito(false), isTrue);
    await scene.frame();
    expect(workspace.trackingReads, hasLength(2));
    expect(tester.widget<Semantics>(_episode(1)).properties.label, contains('看过'));
    expect(tester.widget<Semantics>(_episode(2)).properties.label, contains('看过'));
    expect(tester.widget<Semantics>(_episode(3)).properties.label, isNot(contains('看过')));
    await scene.tap(_episode(2));
    expect(scene.played.single.episode.seasonId, 's1');
  });

  testWidgets('重号与缺号保留来源内身份，长分集名按段重排并保留完整提示与读屏', (tester) async {
    final scene = _Scene(tester);
    const title = '终章 云端车站的最后一封来信';
    const road = rule.AnimeRuleRoad('剧场版', [
      rule.AnimeRuleEpisode('前篇', '', 1, rule.AnimeEpisodeKind.regular),
      rule.AnimeRuleEpisode('后篇', '', 1, rule.AnimeEpisodeKind.regular),
      rule.AnimeRuleEpisode(title, '', null, rule.AnimeEpisodeKind.unknown),
    ]);
    scene.workspace.roads = [road];
    await scene.open(width: 320, scale: 1.3);
    await scene.episodes();
    final ids = scene.workspace.trackingReads.single.$2;
    expect(ids, hasLength(3));
    expect(ids, everyElement(startsWith('src:')));
    expect(tester.getCenter(_episode(2)).dy, greaterThan(tester.getCenter(_episode(1)).dy));
    expect(find.descendant(of: _episode(3), matching: find.byTooltip(title)), findsOneWidget);
    expect(tester.widget<Semantics>(_episode(3)).properties.label, contains(title));
    await scene.tap(_episode(3));
    expect(ids, contains(scene.played.single.episodeId));
    expect(scene.played.single.episode.title, title);
    scene.checkLayout();
  });

  testWidgets('没注入播放器时选集显示明确提示，不申请下载', (tester) async {
    final scene = _Scene(tester);
    await scene.open(player: false);
    await scene.episodes();
    await scene.tap(_episode(1));
    expect(find.text('暂时无法播放'), findsOneWidget);
    expect(find.textContaining('尚未接入动漫播放器'), findsOneWidget);
    expect(scene.workspace.downloads, isEmpty);
  });

  testWidgets('批量选择跨分段保存，取消单集后仅提交仍选中的集数', (tester) async {
    final scene = _Scene(tester);
    await scene.open();
    await scene.episodes();
    await scene.tap(find.text('批量下载'));
    await scene.tap(_episode(1));
    await scene.tap(_episode(2));
    await scene.tap(_episode(1));
    await scene.tap(find.text('51–100'));
    await scene.tap(_episode(53));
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
    await scene.tap(_episode(1));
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
    await scene.tap(_episode(3));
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
    await scene.tap(_episode(2));
    await scene.tap(find.text('备用线'));
    await scene.tap(_episode(3, road: 1));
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
    await scene.tap(_episode(2));
    await scene.tap(_episode(3));
    await scene.tap(find.text('加入下载（2）'));
    expect(find.text('已加入 1 集，1 集未加入'), findsOneWidget);
    scene.workspace.rejectIndex = null;
    await tester.pump(const Duration(seconds: 5));
    await scene.frame();
    await scene.tap(find.text('加入下载（1）'));
    expect(scene.workspace.downloads, [1, 2, 2]);
    expect(tester.widget<Semantics>(_episode(2)).properties.label, isNot(contains('已下载')));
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
    await scene.menu(scene.workspace.sources[1].name, '测速');
    scene.checkLayout();
    await scene.menu('源甲', '改词重搜');
    scene.checkLayout();
    await scene.tap(find.text('星海拾光'));
    await scene.tap(find.text('重搜'));
    await scene.tap(find.text('源甲'));
    await scene.episodes();
    scene.checkLayout();
    await scene.tap(find.text('批量下载'));
    await scene.tap(_episode(1));
    scene.checkLayout();
  });
}
