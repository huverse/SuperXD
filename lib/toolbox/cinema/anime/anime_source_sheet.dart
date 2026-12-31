import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';

import 'package:superxd/domain/anime_kazumi_rule.dart';
import 'package:superxd/domain/anime_models.dart' show AnimeEpisode, AnimeSubject, animeSourceRefDigest;
import 'package:superxd/domain/campus_clock.dart';
import 'package:superxd/domain/campus_log.dart';
import 'package:superxd/domain/campus_platform.dart';
import 'package:superxd/domain/endpoint_route.dart';
import 'package:superxd/theme/campus_glass_menu.dart';
import 'package:superxd/theme/campus_glass_tier.dart';
import 'package:superxd/theme/campus_icons.dart';
import 'package:superxd/theme/campus_loading.dart';
import 'package:superxd/theme/campus_palette.dart';
import 'package:superxd/theme/campus_progress_ring.dart';
import 'package:superxd/theme/campus_surface.dart';
import 'package:superxd/theme/campus_theme.dart';
import 'package:superxd/theme/campus_tokens.dart';
import 'package:superxd/theme/campus_transitions.dart';
import 'package:superxd/theme/campus_typesetting.dart';
import 'package:superxd/theme/dot_separated_text.dart';
import 'package:superxd/theme/glass_panel.dart';
import 'package:superxd/toolbox/cinema/anime/anime_detail_page.dart';
import 'package:superxd/toolbox/cinema/anime/anime_downloads_port.dart';
import 'package:superxd/toolbox/cinema/anime/anime_extensions_port.dart';
import 'package:superxd/toolbox/cinema/anime/anime_routes.dart';
import 'package:superxd/toolbox/cinema/anime/anime_service.dart';
import 'package:superxd/toolbox/cinema/anime/anime_source_episodes.dart';
import 'package:superxd/toolbox/cinema/anime/anime_source_health.dart';
import 'package:superxd/toolbox/cinema/anime/anime_source_port.dart';
import 'package:superxd/toolbox/cinema/anime/anime_ui_kit.dart';
import 'package:superxd/toolbox/cinema/anime/player/anime_player_overlays.dart';
import 'package:superxd/toolbox/endpoint_route_sheet.dart';

/// 片名只交给启用的扩展，选择搜索结果后才加载分集。
Future<void> showAnimeSourceSheet(
  BuildContext context, {
  required AnimeService service,
  required AnimeSubject subject,
  AnimeEpisode? target,
}) => _showPicker(context, service, subject, target, false);

/// 下载入口不自动提交。与播放共享同一套授权、来源和线路选择。
Future<void> showAnimeCacheSheet(
  BuildContext context, {
  required AnimeService service,
  required AnimeSubject subject,
  AnimeEpisode? target,
}) => _showPicker(context, service, subject, target, true);

Future<void> _showPicker(
  BuildContext context,
  AnimeService service,
  AnimeSubject subject,
  AnimeEpisode? target,
  bool batch,
) async {
  final generation = service.dataGeneration;
  final openDetail = await showAnimePlayerSheet<bool>(
    context: context,
    service: service,
    builder: (_) => AnimeSourceSheet(service: service, subject: subject, target: target, initialBatch: batch),
  );
  if (openDetail == true && context.mounted && generation == service.dataGeneration) {
    await openAnimeDetailAfterPlayback(context, service, subject);
  }
}

/// 播放器退出后收起本次搜源，已有的同番详情沿用原来的分栏和滚动位置。
Future<void> openAnimeDetailAfterPlayback(BuildContext context, AnimeService service, AnimeSubject subject) async {
  T? owner<T extends Widget>() =>
      context.widget is T ? context.widget as T : context.findAncestorWidgetOfExactType<T>();
  final picker = owner<AnimeSourceSheet>();
  if (picker != null && picker.service == service && ModalRoute.of(context) is CampusSheetRoute<bool>) {
    Navigator.pop(context, true);
    return;
  }
  final detail = owner<AnimeDetailPage>();
  if (detail?.service == service && detail?.subject.subjectId == subject.subjectId) return;
  await AnimeRoutes.detail(context, service, subject);
}

/// 校验路径只用于本次打开。离开页面或清除工作区时丢弃迟到的结果。
Future<void> playAnimeDownload(BuildContext context, AnimeService service, AnimeDownloadItem item) async {
  final port = service.ports.downloads;
  final generation = service.dataGeneration;
  bool visible() =>
      context.mounted &&
      generation == service.dataGeneration &&
      ModalRoute.isCurrentOf(context) != false &&
      WidgetsBinding.instance.lifecycleState == AppLifecycleState.resumed;
  if (port == null || item.state != AnimeDownloadState.completed || !visible()) return;
  try {
    final path = await port.offlinePath(item.taskKey);
    if (!context.mounted || !visible()) return;
    if (path == null || path.isEmpty) {
      showCampusToast(context, '离线文件不可用，请重新下载');
      return;
    }
    final progress = service.settings.incognito
        ? null
        : await service.workspace.loadProgress(item.subject.subjectId, item.episodeId);
    if (!context.mounted || !visible()) return;
    if (!port.downloadTasks.any((row) => row.taskKey == item.taskKey && row.state == AnimeDownloadState.completed)) {
      showCampusToast(context, '下载记录已变更');
      return;
    }
    await service.openPlayer(
      context,
      AnimePlayLaunchRequest(
        subject: item.subject,
        offlinePath: path,
        offlineEpisode: item.episode,
        episodeId: item.episodeId,
        sourceId: item.sourceId,
        roadKey: item.roadKey,
        progress: progress,
      ),
    );
  } catch (error, stack) {
    _log('play_download', error, stack);
    if (context.mounted && visible()) showCampusToast(context, '离线文件校验失败');
  }
}

class AnimeSourceSheet extends StatefulWidget {
  const AnimeSourceSheet({
    super.key,
    required this.service,
    required this.subject,
    this.target,
    this.initialBatch = false,
  });

  final AnimeService service;
  final AnimeSubject subject;
  final AnimeEpisode? target;
  final bool initialBatch;

  @override
  State<AnimeSourceSheet> createState() => _SourceSheetState();
}

class _SourceRow {
  _SourceRow(this.item);
  final AnimeExtensionItem item;
  String query = '';
  AnimeSourceHit? hit;
  AnimeRuleSearchItem? challengedMatch;
  bool verifying = false;
  Completer<void>? probe;
  EndpointGroupSnapshot? routes;

  String get id => item.id;
  List<AnimeRuleSearchItem> get matches =>
      hit?.status == AnimeSourceStatus.ok && hit?.value?.captchaDetected == false ? hit!.value!.items : const [];

  AnimeSourceStatus? get status => switch (hit?.status) {
    _ when challengedMatch != null => AnimeSourceStatus.needVerify,
    AnimeSourceStatus.ok when hit?.value?.captchaDetected == true => AnimeSourceStatus.needVerify,
    AnimeSourceStatus.ok when matches.isEmpty => AnimeSourceStatus.noMatch,
    final status => status,
  };
  bool get cooling => hit?.retryAt?.isAfter(DateTime.now().toUtc()) ?? false;
}

void _log(String action, Object error, StackTrace stack) =>
    campusLog('[Anime] action=$action errorType=${error.runtimeType}\n$stack');

enum _Menu { probe, stop, edit }

/// 选集视图和在它之上打开的播放器共用一次选源结果。勿从后续搜索反查来源或线路。
final class _Selection {
  _Selection(this.subject, this.sourceId, this.match, this.roads, this.seasonId);

  final AnimeSubject subject;
  final String sourceId;
  final AnimeRuleSearchItem match;
  final List<AnimeRuleRoad> roads;
  final String? seasonId;
  Map<String, AnimeEpisode> page = const {};

  AnimePlayLaunchRequest request(int road, int index, [Map<String, AnimeEpisode>? known]) => AnimePlayLaunchRequest(
    subject: subject,
    seasonId: seasonId,
    knownEpisodes: known ?? page,
    sourceId: sourceId,
    sourceRef: match.sourceRef,
    roadIndex: road,
    road: roads[road],
    episodeIndex: index,
  );

  int? targetIndex(int road, AnimeEpisode target) {
    if (target.subjectId != subject.subjectId) return null;
    // 未完整匹配的目录键 bgmep: 可能与另一季、同号分集重合，只允许手选。
    final local = target.episodeId.startsWith('src:');
    if (!local && !target.episodeId.startsWith('ep:')) return null;
    for (final (index, entry) in roads[road].episodes.indexed) {
      if (!local && entry.number != target.episodeNumber) continue;
      if (request(road, index).episodeId == target.episodeId) return index;
    }
    return null;
  }
}

class _SourceSheetState extends State<AnimeSourceSheet> with WidgetsBindingObserver {
  final _subscriptions = <StreamSubscription<AnimeSourceHit>>{};
  final _sources = <_SourceRow>[];
  bool _loading = true;
  String? _error;
  _SourceRow? _selected;
  bool _autoExpand = true;
  String? _recommended;
  String? _offlineOpening;
  List<AnimeDownloadItem>? _offline;
  Timer? _unlock;
  late final int _workspaceGeneration;
  AnimeRuleSearchItem? _match;
  Completer<void>? _fetching;
  Completer<void>? _verification;
  _SourceRow? _verified;
  int _verifiedHandoffRank = -1;
  _Selection? _selection;
  Future<void>? _preparation;
  Map<String, AnimeEpisode>? _savedEpisodes;
  bool _downloadReady = false;
  bool _closed = false;
  int _generation = 0;

  AnimeSourcePort get _port => widget.service.ports.sources!;
  bool get _verificationOverlay => _verification != null || _verified != null;
  bool get _foreground =>
      !_closed &&
      mounted &&
      widget.service.dataGeneration == _workspaceGeneration &&
      WidgetsBinding.instance.lifecycleState == AppLifecycleState.resumed;

  @override
  void initState() {
    super.initState();
    _workspaceGeneration = widget.service.dataGeneration;
    WidgetsBinding.instance.addObserver(this);
    unawaited(_load());
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _close();
    super.dispose();
  }

  static int _lifecycleRank(AppLifecycleState? state) => switch (state) {
    AppLifecycleState.paused => 0,
    AppLifecycleState.hidden => 1,
    AppLifecycleState.inactive => 2,
    AppLifecycleState.resumed => 3,
    _ => -1,
  };

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (_closed) return;
    if (state == AppLifecycleState.resumed) {
      _verifiedHandoffRank = -1;
      setState(_scheduleUnlock);
      if (_verified case final row?) _retryVerified(row);
      return;
    }
    // 短暂失焦（三端验证窗）保留同时搜索的其他番源与验证会话；
    // Android 独立验证 Activity 覆盖宿主期间进入 hidden/paused 同样保留在途验证与并行搜索；
    // 验证完成后交接回程只允许单调回到 resumed，回退到后台立即撤销。
    if (state == AppLifecycleState.inactive && _verificationOverlay) {
      if (_verified != null) _verifiedHandoffRank = _lifecycleRank(state);
      return;
    }
    if (campusIsAndroid && state != AppLifecycleState.detached) {
      if (_verification != null) return;
      if (_verified != null) {
        final rank = _lifecycleRank(state);
        if (rank >= _verifiedHandoffRank) {
          _verifiedHandoffRank = rank;
          return;
        }
      }
    }
    setState(_cancelAll);
  }

  void _cancelPreparation() {
    final pending = _preparation;
    _preparation = null;
    if (pending != null && identical(widget.service.cancelPlayback, pending)) widget.service.cancelPreparation();
  }

  void _close() {
    _cancelPreparation();
    _closed = true;
    _unlock?.cancel();
    _cancelAll();
  }

  void _stopBackgroundWork() {
    _stopSearch();
    for (final source in _sources) {
      source.probe?.complete();
      source.probe = null;
    }
    _cancelChapters();
  }

  void _cancelAll() {
    _generation++;
    _verified = null;
    _verifiedHandoffRank = -1;
    _verification?.complete();
    _verification = null;
    _stopBackgroundWork();
    for (final source in _sources) {
      source.verifying = false;
    }
  }

  Future<void> _load({bool explicit = false}) async {
    final ticket = _generation;
    final ports = widget.service.ports;
    setState(() {
      _loading = true;
      _error = null;
      _offline = null;
    });
    try {
      if (ports.detail?.browseAllowed == false || !explicit && ports.browse?.autoBrowseAllowed == false) {
        final downloads = ports.downloads;
        await downloads?.downloadsReady();
        if (_closed) return;
        _offline = [
          for (final item in downloads?.downloadTasks ?? const <AnimeDownloadItem>[])
            if (item.subject.subjectId == widget.subject.subjectId && item.state == AnimeDownloadState.completed) item,
        ];
        return;
      }
      if (ports.extensions == null || ports.sources == null) {
        _error = '当前工作区未接入番源服务';
        return;
      }
      final installed = await ports.extensions!.installedSources();
      if (_closed) return;
      final bindings = await widget.service.workspace.listSourceBindings(widget.subject.subjectId);
      if (_closed) return;
      final aliases = {
        for (final binding in bindings)
          if (binding.searchAlias.isNotEmpty) binding.sourceId: binding.searchAlias,
      };
      _sources
        ..clear()
        ..addAll([
          // 端口已按用户顺序返回。稳定分区，搜源回执、推荐和测速都不参与排序。
          for (final pinned in const [true, false])
            for (final item in installed)
              if (item.pinned == pinned && item.enabled && item.canEnable)
                _SourceRow(item)..query = aliases[item.id] ?? widget.subject.displayTitle,
        ]);
      _recommended = null;
      if (_foreground && ticket == _generation) {
        _searchAll();
        if (!widget.service.settings.incognito) {
          final ids = _sources.map((row) => row.id).toSet();
          final previous = bindings.where((entry) => ids.contains(entry.sourceId)).toList()
            ..sort((a, b) => b.updatedAt.compareTo(a.updatedAt));
          if (previous.isNotEmpty) {
            final binding = previous.first;
            unawaited(_recommend(binding.sourceId, binding.roadKey, ticket));
          }
        }
      } else {
        _stopSearch();
      }
    } catch (error, stack) {
      _log('source_list', error, stack);
      _error = '读取番源失败';
    } finally {
      if (!_closed) setState(() => _loading = false);
    }
  }

  // 只核对上次播放的线路，样本不足、失败居多或本次搜不到都不推荐。
  Future<void> _recommend(String id, String road, int ticket) async {
    try {
      final stats = await widget.service.workspace.listRouteStats(id);
      if (!_foreground || _generation != ticket) return;
      if (stats.any((s) => s.roadKey == road && s.successes + s.failures >= 3 && s.successes > s.failures)) {
        setState(() => _recommended = id);
      }
    } catch (error, stack) {
      _log('source_stats', error, stack);
    }
  }

  void _searchAll({String? keyword}) {
    if (_selection != null) return;
    _cancelChapters();
    _selected = null;
    _stopSearch();
    final groups = <String, List<_SourceRow>>{};
    for (final row in _sources) {
      if (!row.cooling) (groups[keyword ?? row.query] ??= []).add(row);
    }
    for (final entry in groups.entries) {
      _search(entry.value, entry.key);
    }
  }

  void _search(List<_SourceRow> rows, String query) {
    if (!_foreground || rows.isEmpty) return;
    final pending = {for (final row in rows) row.id: row};
    setState(() {
      for (final row in rows) {
        row.query = query;
        row.hit = null;
        row.challengedMatch = null;
      }
    });

    // 每轮只负责尚未交付的行。一个源已返回就能改词，无需等待其他源。
    void finish() {
      if (_closed) return;
      setState(() {
        for (final row in pending.values) {
          row.hit = AnimeSourceHit(sourceId: row.id, status: AnimeSourceStatus.failed);
        }
      });
    }

    try {
      final stream = _port.searchSources(query, pending.keys.toList());
      late final StreamSubscription<AnimeSourceHit> job;
      job = stream.listen(
        (hit) {
          final row = pending.remove(hit.sourceId);
          // 用户验证页可见期间保留同时搜索的其他番源回执；验证页退后台或主页面退后台会立即撤销订阅。
          if (row == null || !_foreground && !_verificationOverlay) return;
          setState(() {
            row.hit = hit;
            if (row.matches.isNotEmpty && _autoExpand) {
              _selected = row;
              _autoExpand = false;
            }
          });
          if (row.cooling) _scheduleUnlock();
        },
        onError: (Object error, StackTrace stack) => _log('source_search', error, stack),
        onDone: () {
          if (_subscriptions.remove(job)) finish();
        },
      );
      _subscriptions.add(job);
    } catch (error, stack) {
      _log('source_search', error, stack);
      finish();
    }
  }

  // 只在冷却结束时解禁重试按钮，不自动重发。
  void _scheduleUnlock() {
    _unlock?.cancel();
    final now = DateTime.now().toUtc();
    final waits = [
      for (final row in _sources)
        if (row.hit?.retryAt case final date? when date.isAfter(now)) date,
    ]..sort();
    if (waits.isEmpty) return;
    _unlock = Timer(waits.first.difference(now), () {
      if (!_foreground) return;
      setState(() {});
      _scheduleUnlock();
    });
  }

  void _stopSearch() {
    for (final job in _subscriptions) {
      unawaited(job.cancel().catchError((Object error, StackTrace stack) => _log('source_stop', error, stack)));
    }
    _subscriptions.clear();
    for (final row in _sources) {
      row.hit ??= AnimeSourceHit(sourceId: row.id, status: AnimeSourceStatus.cancelled);
    }
  }

  Future<void> _edit([_SourceRow? row]) async {
    _autoExpand = false;
    if (_fetching != null) setState(_cancelChapters);
    final query = await showAnimePlayerDialog<String>(
      context: context,
      builder: (_) => _KeywordDialog(
        name: row?.item.name ?? '换个名字搜',
        subject: widget.subject,
        initial: row?.query ?? widget.subject.displayTitle,
      ),
    );
    if (!_foreground || query == null) return;
    if (row == null) {
      _searchAll(keyword: query);
    } else if (row.hit != null && !row.cooling) {
      _retry(row, query);
    }
  }

  void _retry(_SourceRow row, [String? query]) {
    _autoExpand = false;
    if (_selected == row) {
      _cancelChapters();
      _selected = null;
    }
    _search([row], query ?? row.query);
  }

  // [人工决策-2026-12-24 17:20:00] 仅点按验证时打开原生网页，手动完成后只重试这一项。
  Future<void> _verify(_SourceRow row) async {
    if (!_foreground || _verification != null || row.cooling) return;
    if (_fetching != null) setState(_cancelChapters);
    final port = _port;
    if (port is! AnimeSourceChallengePort) {
      showCampusToast(context, '当前设备不支持网页验证');
      return;
    }
    final pending = _verification = Completer<void>();
    setState(() => row.verifying = true);
    try {
      final done = await port.verifySource(
        row.id,
        cancel: pending.future,
        onBackground: () {
          // Android 独立验证页自身退入后台（如按 Home）时立即停止其他番源并行搜索与测速，不取消当前验证。
          if (!_closed && mounted && _verification == pending && !_foreground) {
            setState(_stopBackgroundWork);
          }
        },
      );
      if (pending.isCompleted || !mounted || !done) return;
      // 原生对话框或独立验证页关闭时可能先送达结果，稍后才恢复 Flutter 窗口焦点。
      _verified = row;
      _verifiedHandoffRank = _lifecycleRank(WidgetsBinding.instance.lifecycleState);
      if (_foreground) _retryVerified(row);
    } catch (error, stack) {
      if (pending.isCompleted) return;
      _log('verify_source', error, stack);
      if (mounted && _foreground) showCampusToast(context, '验证未完成，请重试');
    } finally {
      if (mounted && _verification == pending) {
        _verification = null;
        setState(() => row.verifying = false);
        // 若验证结束时宿主仍未在前台且没有待重试项（例如真正退后台后超时/取消），及时停掉并发搜索避免行内永久转圈。
        if (!_foreground && _verified == null) setState(_cancelAll);
      }
    }
  }

  void _retryVerified(_SourceRow row) {
    _verified = null;
    if (!_foreground || row.cooling || !_sources.contains(row) || row.status != AnimeSourceStatus.needVerify) return;
    final match = row.challengedMatch;
    if (match != null && _selected == row) {
      row.challengedMatch = null;
      unawaited(_chapters(row, match));
    } else {
      _retry(row);
    }
  }

  Future<void> _probe(_SourceRow row) async {
    if (!_foreground || !row.item.canProbe) return;
    final ticket = _generation;
    _autoExpand = false;
    if (row.probe case final active?) {
      active.complete();
      setState(() => row.probe = null);
      return;
    }
    final pending = Completer<void>();
    setState(() => row.probe = pending);
    try {
      final routes = await _port.probeSource(row.id, cancel: pending.future);
      if (pending.isCompleted || !_foreground || !mounted || ticket != _generation || row.probe != pending) return;
      final snapshot = animeSourceSnapshot(row.id, routes, DateTime.now().toUtc());
      if (snapshot.candidates.isEmpty) {
        row.routes = null;
        showCampusToast(context, '暂无可测速的线路');
      } else {
        row.routes = snapshot;
      }
    } catch (error, stack) {
      if (pending.isCompleted || ticket != _generation || !_foreground) return;
      _log('source_probe', error, stack);
      if (mounted) showCampusToast(context, '测速失败');
    } finally {
      if (mounted && row.probe == pending) setState(() => row.probe = null);
    }
  }

  void _cancelChapters() {
    _fetching?.complete();
    _fetching = null;
    _match = null;
  }

  Future<void> _chapters(_SourceRow source, AnimeRuleSearchItem match) async {
    if (!_foreground || source != _selected || _selection != null || !source.matches.contains(match)) return;
    if (_fetching != null) {
      final cancelled = _match == match;
      setState(_cancelChapters);
      if (cancelled) return;
    }
    final pending = Completer<void>();
    setState(() {
      _match = match;
      source.challengedMatch = null;
      _fetching = pending;
    });
    try {
      final result = await _port.sourceChapters(source.id, match.sourceRef, cancel: pending.future, hit: source.hit);
      if (pending.isCompleted || !mounted) return;
      if (result.roads.every((road) => road.episodes.isEmpty)) {
        showCampusToast(context, '没有可选分集，请尝试其他结果');
        return;
      }
      final seasons = await widget.service.workspace.listSeasons(widget.subject.subjectId);
      if (pending.isCompleted || !mounted) return;
      _selection = _Selection(widget.subject, source.id, match, result.roads, seasons.singleOrNull?.seasonId);
    } on AnimeSourceChallenge {
      if (!pending.isCompleted && mounted) source.challengedMatch = match;
    } catch (error, stack) {
      if (pending.isCompleted) return;
      _log('source_chapters', error, stack);
      if (mounted) showCampusToast(context, '读取分集失败，请重试');
    } finally {
      if (mounted && _fetching == pending) {
        setState(() {
          _fetching = null;
          _match = null;
        });
      }
    }
  }

  // 完整目录确认过的统一分集才可补真实编号。无痕、重号或本地已有其他映射时不覆盖。
  Future<void> _hydrateTarget(_Selection selection, int road, int index, bool Function() current) async {
    final target = widget.target;
    final service = widget.service;
    if (target == null ||
        !target.episodeId.startsWith('ep:') ||
        (target.bangumiEpisodeId ?? 0) <= 0 ||
        service.settings.incognito ||
        target.subjectId != widget.subject.subjectId ||
        selection.request(road, index).episodeId != target.episodeId) {
      return;
    }
    final workspace = service.workspace;
    final episodes =
        _savedEpisodes ?? {for (final entry in await workspace.listEpisodes(target.subjectId)) entry.episodeId: entry};
    if (!current() || service.settings.incognito) return;
    _savedEpisodes = episodes;
    final existing = episodes[target.episodeId];
    if (existing != null && (existing.seasonId != target.seasonId || existing.bangumiEpisodeId != null) ||
        episodes.values.any((item) => item.bangumiEpisodeId == target.bangumiEpisodeId)) {
      return;
    }
    await workspace.upsertEpisode(target);
    episodes[target.episodeId] = target;
  }

  Future<void> _play(_Selection selection, int road, int index) async {
    final ticket = _generation;
    final service = widget.service;
    bool current() =>
        _foreground && ticket == _generation && _selection == selection && ModalRoute.isCurrentOf(context) == true;
    if (!current()) return;
    try {
      await _hydrateTarget(selection, road, index, current);
    } catch (error, stack) {
      _log('source_episode', error, stack);
      if (mounted && current()) showCampusToast(context, '分集资料未保存');
    }
    if (!mounted || !current()) return;
    final known = _savedEpisodes ?? selection.page;
    AnimePlayLaunchRequest request(int road, int index) => selection.request(road, index, known);
    await AnimePlayingRoad.attach(service, request, (road, index) => _enqueue(selection, road, index), () async {
      // openPlayer 在真正异步准备前建立取消句柄。被互斥挡下时不能撤销别的调用方。
      final previous = service.cancelPlayback;
      final playing = service.openPlayer(context, request(road, index));
      final pending = service.cancelPlayback;
      if (!identical(previous, pending)) _preparation = pending;
      try {
        await playing;
      } finally {
        if (identical(_preparation, pending)) _preparation = null;
      }
    });
  }

  Future<bool> _enqueue(_Selection selection, int roadIndex, int episodeIndex) async {
    final ticket = _generation;
    bool active() => _foreground && ticket == _generation && _selection == selection;
    if (!active()) return false;
    final workspace = widget.service.workspace;
    final downloads = widget.service.ports.downloads;
    if (downloads == null) return false;
    final subject = widget.subject;
    // 只补离线列表所需的元数据，不用源给出的集名覆盖已有的 Bangumi 分集编号。
    if (!_downloadReady) {
      final saved = await workspace.loadSubject(subject.subjectId);
      if (!active()) return false;
      if (saved == null) await workspace.upsertSubject(subject);
      if (!active()) return false;
      final episodes = await workspace.listEpisodes(subject.subjectId);
      if (!active()) return false;
      _savedEpisodes = {for (final episode in episodes) episode.episodeId: episode};
      _downloadReady = true;
    }
    await _hydrateTarget(selection, roadIndex, episodeIndex, active);
    if (!active()) return false;
    final request = selection.request(roadIndex, episodeIndex, _savedEpisodes);
    if (!_savedEpisodes!.containsKey(request.episodeId)) {
      await workspace.upsertEpisode(request.episode);
      _savedEpisodes![request.episodeId] = request.episode;
    }
    if (!active()) return false;
    return downloads.enqueueEpisode(
      request,
      confirmLegacy: () async {
        if (!mounted || !active()) return null;
        final choice = await showAnimePlayerDialog<bool>(
          context: context,
          builder: (dialog) => CampusGlassDialog(
            title: const Text('发现旧版下载'),
            scrollable: true,
            content: Text('「${request.episode.title}」已有同线路下载。仅在确认版本一致时认领。'),
            actions: [
              FilledButton.icon(
                onPressed: () => Navigator.pop(dialog, false),
                icon: const CampusIcon(CampusIcons.download),
                label: const Text('另下此版本'),
              ),
              TextButton.icon(
                onPressed: () => Navigator.pop(dialog, true),
                icon: const CampusIcon(CampusIcons.check),
                label: const Text('认领旧下载'),
              ),
              TextButton.icon(
                onPressed: () => Navigator.pop(dialog),
                icon: const CampusIcon(CampusIcons.close),
                label: const Text('取消'),
              ),
            ],
          ),
        );
        return active() ? choice : null;
      },
    );
  }

  void _back() {
    setState(() {
      _cancelChapters();
      _generation++;
      _cancelPreparation();
      _selection = null;
    });
  }

  Future<void> _manage() async {
    setState(() {
      _cancelAll();
      _selected = null;
    });
    await AnimeRoutes.extensions(context, widget.service);
    if (!_closed && mounted) await _load();
  }

  Future<void> _menu(BuildContext anchor, _SourceRow row) async {
    _autoExpand = false;
    final active = row.probe;
    final ticket = _generation;
    final action = await showAnimePlayerMenu<_Menu>(
      anchor,
      items: [
        if (row.item.canProbe)
          active == null
              ? const CampusMenuItem(value: _Menu.probe, label: '测速', icon: CampusIcons.speed)
              : const CampusMenuItem(value: _Menu.stop, label: '停止测速', icon: CampusIcons.stop),
        if (row.hit != null && !row.cooling)
          const CampusMenuItem(value: _Menu.edit, label: '改词重搜', icon: CampusIcons.edit),
      ],
    );
    if (!mounted || !_foreground || ticket != _generation || _selection != null) return;
    switch (action) {
      case _Menu.probe:
      case _Menu.stop:
        // 打开菜单期间测速可能已完成，停止不能误启动新一轮。
        if (row.probe == active) await _probe(row);
      case _Menu.edit:
        if (row.hit != null && !row.cooling) await _edit(row);
      case null:
        break;
    }
  }

  void _toggle(_SourceRow row) {
    setState(() {
      _autoExpand = false;
      _cancelChapters();
      _selected = _selected == row ? null : row;
    });
  }

  String get _subtitle {
    final title = widget.subject.displayTitle;
    final target = widget.target;
    if (target == null) return title;
    final n = target.episodeNumber;
    final name = n > 0 && n.isFinite ? '第${n == n.truncate() ? n.truncate() : n}集' : target.title;
    return name.isEmpty ? title : '$title · $name';
  }

  Widget _summary() {
    final searching = _subscriptions.isNotEmpty;
    final pending = _sources.where((row) => row.hit == null).length;
    final total = _sources.length;
    final available = _sources.where((row) => row.matches.isNotEmpty).length;
    final description = ['$total个番源', '$available个可用', if (pending > 0) '$pending个还在搜'];
    final text = Theme.of(context).textTheme;
    final style = text.bodyMedium!;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text(_subtitle, style: text.titleMedium, maxLines: 1, overflow: TextOverflow.ellipsis),
        LayoutBuilder(builder: (context, bounds) {
          // 为搜索和停止预留相同的空间。按最宽汇总量行，最后一个搜索结果返回时列表不跳动。
          final width = campusTextWidth(context, '搜索全部', style: style) + 42;
          final widest = '$total个番源 · $total个可用 · $total个还在搜';
          final room = bounds.maxWidth - width - CampusGap.small;
          final lines = campusTextWidth(context, widest, style: style) <= room ? 1 : 2;
          final height = math.max(kMinInteractiveDimension, campusTextHeight(context, '字', style: style) * lines);
          final summary = DotSeparatedText(description.join(' · '), style: style);
          final button = SizedBox(
            width: width,
            child: TextButton.icon(
              style: TextButton.styleFrom(textStyle: style, padding: const EdgeInsets.symmetric(horizontal: 4)),
              onPressed: searching
                  ? () => setState(_stopSearch)
                  : _sources.every((item) => item.cooling)
                  ? null
                  : _searchAll,
              icon: searching
                  ? CampusProgressRing(
                      size: 24,
                      progress: (total - pending) / total,
                      child: const CampusIcon(CampusIcons.stop, size: 16),
                    )
                  : const CampusIcon(CampusIcons.sync, size: 16),
              label: Text(searching ? '停止' : '搜索全部'),
            ),
          );
          if (room < campusTextWidth(context, '$total个还在搜', style: style)) {
            return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [summary, button]);
          }
          return Row(spacing: CampusGap.small, children: [
            Expanded(child: ConstrainedBox(
              constraints: BoxConstraints(minHeight: height),
              child: Align(alignment: Alignment.centerLeft, child: summary),
            )),
            button,
          ]);
        }),
        const SizedBox(height: CampusGap.small),
      ],
    );
  }

  Widget _sourceList() {
    final selected = _selected;
    final expandedAt = selected == null ? -1 : _sources.indexOf(selected);
    final matches = selected?.matches ?? const <AnimeRuleSearchItem>[];
    final allFailed = _sources.every(
      (row) => row.hit != null && row.status != AnimeSourceStatus.cancelled && row.matches.isEmpty,
    );
    final length = _sources.length + matches.length;
    return CustomScrollView(
      key: const PageStorageKey('anime-source-list'),
      slivers: [
        SliverToBoxAdapter(child: _summary()),
        CampusSliverCard(
          sliver: SliverList.builder(
            itemCount: length,
            findChildIndexCallback: (key) {
              if (key is! ValueKey<String>) return null;
              final index = _sources.indexWhere((row) => row.id == key.value);
              if (index < 0) return null;
              return index > expandedAt ? index + matches.length : index;
            },
            itemBuilder: (context, i) {
              if (selected != null && i > expandedAt && i <= expandedAt + matches.length) {
                final match = matches[i - expandedAt - 1];
                final exact = {
                  widget.subject.displayTitle,
                  widget.subject.title,
                  ...widget.subject.aliases,
                }.any((alias) => alias.trim().toLowerCase() == match.name.trim().toLowerCase());
                return _MatchRow(
                  match: match,
                  busy: _match == match,
                  exact: exact,
                  onTap: () => _chapters(selected, match),
                  last: i == length - 1,
                );
              }
              final row = _sources[i > expandedAt ? i - matches.length : i];
              return _SourceCard(
                key: ValueKey(row.id),
                service: widget.service,
                row: row,
                first: i == 0,
                last: i == length - 1,
                selected: row == selected && row.matches.isNotEmpty,
                recommended: row.id == _recommended && row.matches.isNotEmpty,
                onMenu: (anchor) => _menu(anchor, row),
                onRetry: () => _retry(row),
                onVerify: () => _verify(row),
                onSelect: () => _toggle(row),
              );
            },
          ),
        ),
        if (allFailed)
          const SliverToBoxAdapter(child: CampusActivityEmpty(icon: CampusIcons.search, title: '所有番源都没有搜到')),
        SliverToBoxAdapter(
          child: Padding(
            padding: const EdgeInsets.symmetric(vertical: CampusGap.medium),
            child: Center(child: TextButton.icon(
              onPressed: _manage,
              icon: const CampusIcon(CampusIcons.toolbox),
              label: const Text('番源管理'),
            )),
          ),
        ),
      ],
    );
  }

  Future<void> _openOffline(AnimeDownloadItem item) async {
    if (!_foreground || _offlineOpening != null) return;
    setState(() => _offlineOpening = item.taskKey);
    try {
      await playAnimeDownload(context, widget.service, item);
    } finally {
      if (mounted) setState(() => _offlineOpening = null);
    }
  }

  Widget _offlineList(List<AnimeDownloadItem> tasks) {
    final ports = widget.service.ports;
    final search = ports.sources != null && ports.extensions != null && ports.detail?.browseAllowed != false
        ? FilledButton.icon(
            onPressed: () => _load(explicit: true),
            icon: const CampusIcon(CampusIcons.search),
            label: const Text('联网搜源'),
          )
        : null;
    if (tasks.isEmpty) {
      return CampusActivityEmpty(icon: CampusIcons.cloudOff, title: '动漫浏览未联网', subtitle: '还没有下载这部番', action: search);
    }
    return ListView.builder(
      padding: const EdgeInsets.symmetric(vertical: CampusGap.large),
      itemCount: 1 + tasks.length,
      itemBuilder: (context, index) {
        if (index == 0) {
          return Column(spacing: CampusGap.small, children: [const Text('动漫浏览未联网'), ?search]);
        }
        final item = tasks[index - 1];
        return CampusSurface(
          margin: const EdgeInsets.only(top: CampusGap.medium),
          selected: widget.target?.episodeId == item.episodeId,
          onTap: _offlineOpening == null ? () => _openOffline(item) : null,
          child: Row(
            spacing: CampusGap.small,
            children: [
              if (_offlineOpening == item.taskKey)
                const CampusLoader(size: 24)
              else
                const CampusIcon(CampusIcons.resume),
              Expanded(child: Text(item.episodeTitle.isEmpty ? item.subject.displayTitle : item.episodeTitle)),
            ],
          ),
        );
      },
    );
  }

  Widget _body() {
    if (_loading) return AnimeSkeleton.rows(label: '正在加载番源');
    if (_error case final message?) {
      return widget.service.ports.sources != null && widget.service.ports.extensions != null
          ? SingleChildScrollView(
              child: CampusLoadError(message: message, onRetry: _load),
            )
          : CampusActivityEmpty(icon: CampusIcons.toolbox, title: message);
    }
    if (_offline case final entries?) return _offlineList(entries);
    if (_sources.isEmpty) {
      return SingleChildScrollView(
        child: CampusActivityEmpty(
          title: '暂无已启用的番源',
          icon: CampusIcons.toolbox,
          action: FilledButton.icon(
            onPressed: _manage,
            icon: const CampusIcon(CampusIcons.add),
            label: const Text('去添加番源'),
          ),
        ),
      );
    }
    if (_selection case final selection?) {
      final target = widget.target;
      return AnimeSourceEpisodes(
        service: widget.service,
        sourceId: selection.sourceId,
        sourceDigest: animeSourceRefDigest(selection.match.sourceRef),
        onIdentities: (saved) => selection.page = saved,
        episodeAt: (road, index) => selection.request(road, index, _savedEpisodes).episode,
        roadKey: (road) => selection.request(road, 0).roadKey,
        roads: selection.roads,
        targetIndex: target == null ? null : (road) => selection.targetIndex(road, target),
        initialBatch: widget.initialBatch,
        onPlay: (road, index) => _play(selection, road, index),
        onDownload: widget.service.ports.downloads == null ? null : (road, index) => _enqueue(selection, road, index),
      );
    }
    return _sourceList();
  }

  @override
  Widget build(BuildContext context) {
    final second = _selection != null;
    return PopScope<void>(
      canPop: !second,
      onPopInvokedWithResult: (popped, _) {
        if (popped) {
          _close();
        } else if (second) {
          _back();
        }
      },
      child: CampusSheetPanel(
        initialMaxFraction: .88,
        child: CampusGlassScope(
          mode: CampusGlassMode.off,
          capped: false,
          child: GlassPanelScope(opaque: true, child: _content(second)),
        ),
      ),
    );
  }

  Widget _content(bool second) => AnimeContent(
    width: AnimeWidth.list,
    child: Padding(
      padding: const EdgeInsets.symmetric(horizontal: CampusGap.large),
      child: Column(
        children: [
          Row(
            spacing: CampusGap.tight,
            children: [
              if (second)
                _ActionButton(label: '返回匹配', icon: CampusIcons.back, onPressed: _back),
              Expanded(
                child: Text(
                  _selection?.match.name ?? '选择番源',
                  style: Theme.of(context).textTheme.titleLarge,
                  maxLines: second ? 1 : 2,
                  overflow: TextOverflow.ellipsis,
                ),
              ),
              if (!second && _sources.isNotEmpty && _offline == null)
                _ActionButton(label: '改词重搜', icon: CampusIcons.search, onPressed: _edit),
              _ActionButton(label: '关闭选源', icon: CampusIcons.close, onPressed: () => Navigator.pop(context)),
            ],
          ),
          Expanded(
            child: Listener(
              onPointerDown: (_) => _autoExpand = false,
              child: ClipRect(
                child: AnimatedSwitcher(
                  duration: MediaQuery.disableAnimationsOf(context)
                      ? Duration.zero
                      : const Duration(milliseconds: 220),
                  switchInCurve: Curves.easeOutCubic,
                  switchOutCurve: Curves.easeInCubic,
                  transitionBuilder: (child, animation) => IgnorePointer(
                    ignoring: animation.status == AnimationStatus.reverse,
                    child: FadeTransition(
                      opacity: animation,
                      child: SlideTransition(
                        position: Tween(
                          begin: Offset(child.key == const ValueKey(true) ? .15 : -.15, 0),
                          end: Offset.zero,
                        ).animate(animation),
                        child: child,
                      ),
                    ),
                  ),
                  child: KeyedSubtree(key: ValueKey(second), child: _body()),
                ),
              ),
            ),
          ),
        ],
      ),
    ),
  );
}

class _ActionButton extends StatelessWidget {
  const _ActionButton({required this.label, required this.icon, required this.onPressed});
  final String label;
  final IconData icon;
  final VoidCallback? onPressed;

  @override
  Widget build(BuildContext context) => SizedBox.square(
    dimension: kMinInteractiveDimension,
    child: IconButton(tooltip: label, icon: CampusIcon(icon, size: 20), onPressed: onPressed),
  );
}

class _MatchRow extends StatelessWidget {
  const _MatchRow({
    required this.match,
    required this.busy,
    required this.exact,
    required this.last,
    required this.onTap,
  });
  final AnimeRuleSearchItem match;
  final bool busy, exact, last;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final palette = CampusPalette.of(context);
    return CampusCardRow(
      first: false,
      last: last,
      child: Material(
        color: campusSurfaceFill(context),
        child: Semantics(
          button: true,
          label: busy ? '停止加载分集' : '选择条目',
          child: InkWell(
            onTap: onTap,
            child: Container(
              constraints: const BoxConstraints(minHeight: 56),
              padding: const EdgeInsets.symmetric(horizontal: CampusGap.medium, vertical: CampusGap.small),
              child: Row(
                spacing: CampusGap.small,
                children: [
                  if (busy)
                    const CampusProgressRing(size: 24, child: CampusIcon(CampusIcons.stop, size: 16))
                  else
                    CampusIcon(CampusIcons.episodes, color: palette.primary, size: 20),
                  Expanded(child: Text(match.name, maxLines: 3, overflow: TextOverflow.ellipsis)),
                  if (exact && !busy)
                    Text(
                      '匹配',
                      style: Theme.of(context).textTheme.bodyMedium?.copyWith(color: palette.onSurfaceVariant),
                    ),
                  CampusIcon(busy ? CampusIcons.close : CampusIcons.next, size: 20, color: palette.primary),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _SourceCard extends StatelessWidget {
  const _SourceCard({
    super.key,
    required this.service,
    required this.row,
    required this.first,
    required this.last,
    required this.selected,
    required this.recommended,
    required this.onMenu,
    required this.onRetry,
    required this.onVerify,
    required this.onSelect,
  });

  final AnimeService service;
  final _SourceRow row;
  final bool first, last, selected, recommended;
  final ValueChanged<BuildContext> onMenu;
  final VoidCallback onRetry, onVerify, onSelect;

  @override
  Widget build(BuildContext context) {
    final palette = CampusPalette.of(context);
    final text = Theme.of(context).textTheme;
    final item = row.item;
    final available = row.matches.isNotEmpty;
    final status = row.status;
    final verify = status == AnimeSourceStatus.needVerify;
    final retry = switch (status) {
      AnimeSourceStatus.timeout ||
      AnimeSourceStatus.failed ||
      AnimeSourceStatus.rateLimited ||
      AnimeSourceStatus.coolingDown ||
      AnimeSourceStatus.cancelled => true,
      _ => false,
    };
    final canAct = !row.cooling && (verify || retry);
    final group = row.routes;
    final probing = row.probe != null;
    // 未测量的行也预留两个槽位。状态字、首行名称和操作各按真实字号计高。
    final detail = text.bodyMedium!;
    final line = campusTextHeight(context, '字', style: detail);
    final titleHeight = math.max(campusTextHeight(context, '字', style: text.titleMedium), line + CampusGap.small);
    final statusHeight = math.max(kMinInteractiveDimension, line + CampusGap.small);
    final health = probing
        ? Semantics(label: '测速中', child: const CampusLoader(size: 20))
        : group == null
        ? null
        : AnimeSourceHealthPill(
            service: service,
            sourceName: item.name,
            group: group,
            // 全部失败时可查看各站原因，绝不展示失败请求的耗时。
            candidate: fastestAnimeSource(group) ?? group.candidates.first,
          );
    final state = status == null
        ? const CampusLoader(size: 20)
        : status == AnimeSourceStatus.ok
        ? Text('${row.matches.length}项匹配', style: detail, maxLines: 1, overflow: TextOverflow.ellipsis)
        : Tooltip(message: row.hit!.label, child: AnimeSourceStateBadge(state: status));
    final split = health != null && status != null && status != AnimeSourceStatus.ok;
    final title = Row(
      spacing: CampusGap.tight,
      children: [
        if (item.pinned) CampusIcon(CampusIcons.pin, size: 16, color: palette.onSurfaceVariant),
        Flexible(child: Text(item.name, style: text.titleMedium, maxLines: 1, overflow: TextOverflow.ellipsis)),
        if (recommended && !split) const EndpointTag('推荐'),
        if (available) CampusIcon(selected ? CampusIcons.collapse : CampusIcons.expand, size: 20, color: palette.primary),
        if (split) state,
      ],
    );
    Widget? action;
    if (canAct) {
      final label = row.verifying ? '验证中' : verify ? '进行验证' : '重试';
      final icon = verify ? CampusIcons.shieldAlert : CampusIcons.sync;
      final tap = row.verifying ? null : verify ? onVerify : onRetry;
      final buttonStyle = detail.copyWith(color: palette.primary, fontWeight: FontWeight.w600);
      action = LayoutBuilder(builder: (context, bounds) {
        if (campusTextWidth(context, label, style: buttonStyle) + 22 > bounds.maxWidth) {
          return _ActionButton(label: label, icon: icon, onPressed: tap);
        }
        return TextButton(
          style: TextButton.styleFrom(padding: const EdgeInsets.symmetric(horizontal: CampusGap.hairline)),
          onPressed: tap,
          child: Row(mainAxisSize: MainAxisSize.min, spacing: CampusGap.hairline, children: [
            if (row.verifying) const CampusLoader(size: 16) else CampusIcon(icon, size: 16),
            Text(label, style: buttonStyle, maxLines: 1),
          ]),
        );
      });
    }
    final heading = Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        SizedBox(height: titleHeight, child: title),
        SizedBox(
          height: statusHeight,
          child: Row(
            spacing: CampusGap.tight,
            children: [
              if (!split && action == null) Flexible(child: state),
              if (!split && action != null) state,
              ?health,
              if (row.cooling && health == null)
                Expanded(child: Text(
                  '${formatCampusClock(row.hit!.retryAt!, seconds: true)} 后重试',
                  style: detail,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                )),
              if (action != null) Expanded(child: Align(alignment: Alignment.centerRight, child: action)),
            ],
          ),
        ),
      ],
    );
    return CampusCardRow(
      first: first,
      last: last,
      child: DecoratedBox(
        decoration: BoxDecoration(
          border: first ? null : Border(top: BorderSide(color: palette.outlineSubtle)),
        ),
        child: Padding(
          padding: const EdgeInsetsDirectional.only(start: CampusGap.medium),
          child: Row(
            children: [
              Expanded(child: available
                  ? Semantics(
                      button: true,
                      expanded: selected,
                      child: InkWell(onTap: onSelect, child: heading),
                    )
                  : heading),
              Builder(builder: (anchor) => _ActionButton(
                label: '${item.name}的更多操作',
                icon: CampusIcons.manage,
                onPressed: item.canProbe || status != null && !row.cooling ? () => onMenu(anchor) : null,
              )),
            ],
          ),
        ),
      ),
    );
  }
}

class _KeywordDialog extends StatefulWidget {
  const _KeywordDialog({required this.name, required this.subject, required this.initial});
  final AnimeSubject subject;
  final String name, initial;

  @override
  State<_KeywordDialog> createState() => _KeywordDialogState();
}

class _KeywordDialogState extends State<_KeywordDialog> {
  late final _query = TextEditingController(text: widget.initial);
  final _field = GlobalKey<FormFieldState<String>>();

  @override
  void dispose() {
    _query.dispose();
    super.dispose();
  }

  void _submit() {
    if (ModalRoute.isCurrentOf(context) == true && _field.currentState!.validate()) {
      Navigator.pop(context, _query.text.trim());
    }
  }

  @override
  Widget build(BuildContext context) {
    final subject = widget.subject;
    final aliases = {subject.displayTitle, subject.title, ...subject.aliases}.where((name) => name.trim().isNotEmpty);
    return CampusGlassDialog(
      title: Text(widget.name, maxLines: 1, overflow: TextOverflow.ellipsis),
      scrollable: true,
      content: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        spacing: CampusGap.medium,
        children: [
          Padding(
            padding: EdgeInsets.only(top: campusFieldGap(context)),
            child: TextFormField(
              key: _field,
              controller: _query,
              decoration: const InputDecoration(labelText: '搜索词'),
              textInputAction: TextInputAction.search,
              onFieldSubmitted: (_) => _submit(),
              validator: (value) => switch (value?.trim().length ?? 0) {
                0 => '请输入搜索词',
                > 16384 => '搜索词过长',
                _ => null,
              },
            ),
          ),
          Wrap(
            spacing: CampusGap.small,
            runSpacing: CampusGap.small,
            children: [
              for (final alias in aliases)
                FilledButton.icon(
                  icon: const CampusIcon(CampusIcons.tag, size: 16),
                  label: Text(alias, maxLines: 2, overflow: TextOverflow.ellipsis),
                  onPressed: () => _query.value = TextEditingValue(
                    text: alias,
                    selection: TextSelection.collapsed(offset: alias.length),
                  ),
                ),
            ],
          ),
        ],
      ),
      actions: [
        TextButton(onPressed: () => Navigator.pop(context), child: const Text('取消')),
        FilledButton(onPressed: _submit, child: const Text('重搜')),
      ],
    );
  }
}
