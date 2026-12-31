import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/foundation.dart' show listEquals, setEquals;
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart' show SliverConstraints;

import 'package:superxd/domain/anime_kazumi_rule.dart' hide AnimeEpisodeKind;
import 'package:superxd/domain/anime_models.dart';
import 'package:superxd/domain/anime_workspace_port.dart';
import 'package:superxd/domain/campus_log.dart';
import 'package:superxd/theme/campus_glass_button.dart';
import 'package:superxd/theme/campus_glass_controls.dart';
import 'package:superxd/theme/campus_glass_menu.dart';
import 'package:superxd/theme/campus_glass_tier.dart';
import 'package:superxd/theme/campus_icons.dart';
import 'package:superxd/theme/campus_loading.dart';
import 'package:superxd/theme/campus_motion.dart';
import 'package:superxd/theme/campus_palette.dart';
import 'package:superxd/theme/campus_progress_ring.dart';
import 'package:superxd/theme/campus_segmented.dart';
import 'package:superxd/theme/campus_surface.dart';
import 'package:superxd/theme/campus_tokens.dart';
import 'package:superxd/theme/campus_transitions.dart';
import 'package:superxd/theme/campus_typesetting.dart';
import 'package:superxd/theme/glass_panel.dart';
import 'package:superxd/theme/scroll_edge_fade.dart';
import 'package:superxd/toolbox/cinema/anime/anime_downloads_port.dart';
import 'package:superxd/toolbox/cinema/anime/anime_service.dart';
import 'package:superxd/toolbox/cinema/anime/anime_ui_kit.dart' show AnimeContent, AnimeProgressLine, AnimeTabs, AnimeWidth;
import 'package:superxd/toolbox/cinema/anime/player/anime_player_args.dart';
import 'package:superxd/toolbox/cinema/anime/player/anime_player_overlays.dart';

// 未出现在视口里的分集尚未构建。用同一份分栏布局几何定位，默认保留可见的线路和分段。
void _revealEpisode(
  ScrollController scroll,
  SliverConstraints constraints, {
  required int index,
  required int columns,
  required double height,
  required double spacing,
  bool animate = false,
}) {
  final top = constraints.precedingScrollExtent + index ~/ columns * (height + spacing);
  final viewport = constraints.viewportMainAxisExtent;
  final offset = top + height <= viewport ? 0.0 : top - (viewport - height) / 2;
  WidgetsBinding.instance.addPostFrameCallback((_) {
    if (!scroll.hasClients) return;
    final target = offset.clamp(0.0, scroll.position.maxScrollExtent);
    if (animate) {
      unawaited(scroll.animateTo(target, duration: const Duration(milliseconds: 200), curve: Curves.easeOut));
    } else if (scroll.offset != target) {
      scroll.jumpTo(target);
    }
  });
}

/// 只保留当前段。播放器切到批量缓存时借用同一份状态和下载订阅。
class _EpisodePageStatus extends ChangeNotifier {
  _EpisodePageStatus(this.workspace, this.service, {bool offline = false})
      : _generation = service?.dataGeneration,
        _history = service?.historyRevision {
    service?.addListener(_serviceChanged);
    final port = service?.ports.downloads;
    if (!offline && port != null) unawaited(_watchDownloads(port));
  }

  final AnimeWorkspacePort workspace;
  final AnimeService? service;
  final int? _generation;
  int? _history;
  bool _closed = false, _skip = false, _hidden = false;
  int _revision = 0;
  (String, String?, String)? _origin;
  List<(String, String, String)> _ids = const [];
  Map<String, AnimeWatchProgress?> _progress = const {};
  Set<String> downloaded = const {};
  StreamSubscription<void>? _subscription;
  Timer? _refresh;

  bool get _current => !_closed && service?.dataGeneration == _generation;
  bool get _private => _skip || service?.settings.incognito == true;

  AnimeWatchProgress? progressFor(AnimeEpisode? episode) {
    if (episode == null || !_current || _private) return null;
    final record = _progress[episode.episodeId];
    if (record == null ||
        record.subjectId != episode.subjectId ||
        record.episodeId != episode.episodeId ||
        record.seasonId != null && record.seasonId != episode.seasonId) {
      return null;
    }
    return record;
  }

  void show({
    required Iterable<AnimeEpisode> episodes,
    required String sourceId,
    required String? sourceDigest,
    required String roadKey,
    required bool skip,
  }) {
    if (!_current) return;
    final origin = (sourceId, sourceDigest, roadKey);
    final ids = [for (final item in episodes) (item.subjectId, item.seasonId, item.episodeId)];
    final changed = _origin != origin || !listEquals(_ids, ids);
    _skip = skip;
    if (!changed && _hidden == _private) return;
    _ids = ids;
    _origin = origin;
    unawaited(_readProgress());
    if (changed) {
      downloaded = const {};
      _readDownloads(notify: false);
    }
  }

  void _serviceChanged() {
    if (!_current) {
      _progress = const {};
      downloaded = const {};
      _stopDownloads();
    } else {
      if (_history == service?.historyRevision && _hidden == _private) return;
      _history = service?.historyRevision;
      unawaited(_readProgress());
    }
    notifyListeners();
  }

  Future<void> _readProgress() async {
    final revision = ++_revision;
    _progress = const {};
    _hidden = _private;
    if (_hidden || _ids.isEmpty) return;
    try {
      final rows = await workspace.loadTrackingProgress(_ids.first.$1, {for (final id in _ids) id.$3});
      if (!_current || _private || revision != _revision) return;
      _progress = rows;
      notifyListeners();
    } catch (error, stack) {
      campusLog('[Anime] action=episode_progress errorType=${error.runtimeType}\n$stack');
    }
  }

  Future<void> _watchDownloads(AnimeDownloadsPort port) async {
    try {
      await port.downloadsReady();
      if (!_current) return;
      _subscription = port.downloadChanges.listen(
        (_) {
          // 首次发布即时可见。下载分片密集通知时只在窗口末尾再核对一次。
          if (!_current || _refresh != null) return;
          _readDownloads();
          _refresh = Timer(const Duration(milliseconds: 500), () {
            _refresh = null;
            _readDownloads();
          });
        },
        onError: (Object error, StackTrace stack) {
          campusLog('[Anime] action=watch_downloads errorType=${error.runtimeType}\n$stack');
        },
      );
      _readDownloads();
    } catch (error, stack) {
      campusLog('[Anime] action=downloads_ready errorType=${error.runtimeType}\n$stack');
    }
  }

  void _readDownloads({bool notify = true}) {
    if (!_current || _subscription == null || _ids.isEmpty) return;
    final port = service?.ports.downloads;
    if (port == null) return;
    final (sourceId, digest, road) = _origin!;
    try {
      final Set<String> done;
      if (port case final AnimeOfflineIndexPort index) {
        final offline = index.offlineIndex;
        final stamp = DateTime.now().toUtc();
        done = {
          for (final (subjectId, seasonId, episodeId) in _ids)
            if (offline.hasEpisode(AnimeWatchProgress(
              subjectId: subjectId,
              seasonId: seasonId,
              episodeId: episodeId,
              sourceId: sourceId,
              sourceDigest: digest,
              roadKey: road,
              updatedAt: stamp,
            ))) episodeId,
        };
      } else {
        final ids = {for (final id in _ids) id.$3};
        done = {
          for (final task in port.downloadTasks)
            if (task.state == AnimeDownloadState.completed &&
                task.subject.subjectId == _ids.first.$1 &&
                task.sourceId == sourceId && task.roadKey == road &&
                task.sourceDigest == digest && ids.contains(task.episodeId))
              task.episodeId,
        };
      }
      if (setEquals(done, downloaded)) return;
      downloaded = done;
      if (notify) notifyListeners();
    } catch (error, stack) {
      campusLog('[Anime] action=episode_downloads errorType=${error.runtimeType}\n$stack');
    }
  }

  void _stopDownloads() {
    _refresh?.cancel();
    unawaited(_subscription?.cancel().catchError((Object error, StackTrace stack) {
      campusLog('[Anime] action=unsubscribe_downloads errorType=${error.runtimeType}\n$stack');
    }));
    _subscription = null;
  }

  @override
  void dispose() {
    _closed = true;
    service?.removeListener(_serviceChanged);
    _stopDownloads();
    super.dispose();
  }
}

double _columnGap(double width) => width >= 268 && width < 280 ? CampusGap.tight : CampusGap.small;

Widget _progressBar(BuildContext context, AnimeWatchProgress record) => Positioned(
  left: CampusGap.small,
  right: CampusGap.small,
  bottom: CampusGap.tight,
  child: AnimeProgressLine(
    value: record.positionMs / record.durationMs,
    label: '看到 ${record.positionMs ~/ 60000} 分钟，共 ${record.durationMs ~/ 60000} 分钟',
    color: CampusPalette.of(context).primary,
  ),
);

/// 线路与集号始终使用规则返回的原始下标。倒序、分段和多选只改变显示。
class AnimeSourceEpisodes extends StatefulWidget {
  const AnimeSourceEpisodes({
    super.key,
    required this.roads,
    required this.onPlay,
    required this.onDownload,
    required this.service,
    required this.sourceId,
    required this.sourceDigest,
    required this.episodeAt,
    required this.onIdentities,
    required this.roadKey,
    this.incognito = false,
    this.targetIndex,
    this.initialBatch = false,
    this.onBatchEnd,
  }) : _shared = null;

  AnimeSourceEpisodes._playing({
    required this.service,
    required this.incognito,
    required AnimePlayerSource source,
    required _BatchRoad batch,
    required this.targetIndex,
    required this.onPlay,
    required this.onBatchEnd,
    required _EpisodePageStatus status,
  }) : _shared = status,
       onIdentities = null,
       sourceId = source.sourceId,
       sourceDigest = source.sourceDigest,
       episodeAt = ((_, index) => source.episodes[index]),
       roadKey = ((_) => source.roadKey),
       roads = [batch.road],
       initialBatch = true,
       onDownload = batch.enqueue;

  final _EpisodePageStatus? _shared;

  final List<AnimeRuleRoad> roads;
  final Future<void> Function(int roadIndex, int episodeIndex) onPlay;
  final Future<bool> Function(int roadIndex, int episodeIndex)? onDownload;
  // 只使用播放入口提供的分集和线路身份，网格下标只负责展示。
  final AnimeService service;
  final bool incognito;
  final String sourceId;
  final String? sourceDigest;
  final AnimeEpisode Function(int roadIndex, int episodeIndex) episodeAt;
  final ValueChanged<Map<String, AnimeEpisode>>? onIdentities;
  final String Function(int roadIndex) roadKey;
  // 分集身份由播放入口匹配。未传时自由选集，返回 null 表示该线路没有匹配目标。
  final int? Function(int roadIndex)? targetIndex;
  final bool initialBatch;
  final VoidCallback? onBatchEnd;

  @override
  State<AnimeSourceEpisodes> createState() => _AnimeSourceEpisodesState();
}

class _AnimeSourceEpisodesState extends State<AnimeSourceEpisodes> with WidgetsBindingObserver {
  late final _roads = [
    for (final (index, road) in widget.roads.indexed)
      if (road.episodes.isNotEmpty) index,
  ];
  late int _road = _roads.firstOrNull ?? -1;
  int? _target;
  bool _locate = false;
  final _scroll = ScrollController();
  final _selections = <int, Set<int>>{};
  final _queued = <(int, int)>{};
  int _page = 0;
  bool _reverse = false, _batch = false, _stop = false;
  int _processed = 0, _total = 0;
  int? _playing;
  late _EpisodePageStatus _status;
  List<AnimeEpisode> _items = const [];
  int get _first => _page * _episodePageSize;
  int get _end => math.min(_first + _episodePageSize, _episodes.length);

  List<AnimeRuleEpisode> get _episodes => widget.roads[_road].episodes;
  Set<int> get _selected => _selections.putIfAbsent(_road, () => <int>{});
  int get _last => (_episodes.length - 1) ~/ _episodePageSize;
  int _pageTicket = 0;
  bool _readingPage = false, _pageFailed = false;
  bool get _busy => _total > 0 || _playing != null;
  bool get _active =>
      mounted &&
      ModalRoute.isCurrentOf(context) == true &&
      WidgetsBinding.instance.lifecycleState == AppLifecycleState.resumed;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _batch = widget.initialBatch && widget.onDownload != null;
    // 只在初次选线时寻找包含目标的第一条。手动切换后不抢回原线路。
    if (widget.targetIndex case final find?) {
      for (final road in _roads) {
        final index = find(road);
        if (index == null) continue;
        _road = road;
        _target = index;
        _page = index ~/ _episodePageSize;
        _locate = true;
        if (_batch) _selected.add(index);
        break;
      }
    }
    _bindStatus();
  }

  void _bindStatus() {
    _status = widget._shared ?? _EpisodePageStatus(widget.service.workspace, widget.service);
    _status.addListener(_changed);
    _readPage();
  }

  void _changed() => setState(() {});

  void _readPage() {
    if (_road < 0) return;
    _items = [for (var i = _first; i < _end; i++) widget.episodeAt(_road, i)];
    _pageFailed = false;
    _readingPage = widget.onIdentities != null;
    if (_readingPage) {
      unawaited(_resolvePage());
    } else {
      _showPage();
    }
  }

  Future<void> _resolvePage() async {
    final ticket = ++_pageTicket;
    final service = widget.service;
    final generation = service.dataGeneration;
    bool current() => mounted && ticket == _pageTicket && service.dataGeneration == generation;
    try {
      final saved = await service.workspace.loadEpisodeIdentities(
        _items.first.subjectId, {for (final item in _items) item.episodeId},
      );
      if (!current()) return;
      widget.onIdentities!(saved);
      _items = [for (var i = _first; i < _end; i++) widget.episodeAt(_road, i)];
      _showPage();
      setState(() => _readingPage = false);
    } catch (error, stack) {
      campusLog('[Anime] action=episode_identities errorType=${error.runtimeType}\n$stack');
      if (current()) {
        setState(() {
          _readingPage = false;
          _pageFailed = true;
        });
      }
    }
  }

  void _showPage() {
    _status.show(
      episodes: _items,
      sourceId: widget.sourceId,
      sourceDigest: widget.sourceDigest,
      roadKey: widget.roadKey(_road),
      skip: widget.incognito,
    );
  }

  @override
  void didUpdateWidget(AnimeSourceEpisodes oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.service != widget.service || oldWidget._shared != widget._shared) {
      _status.removeListener(_changed);
      if (oldWidget._shared == null) _status.dispose();
      _bindStatus();
    } else if (widget.roads != oldWidget.roads || widget.incognito != oldWidget.incognito) {
      _readPage();
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state != AppLifecycleState.resumed && _total > 0) _stop = true;
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _status.removeListener(_changed);
    if (widget._shared == null) _status.dispose();
    _scroll.dispose();
    super.dispose();
  }

  void _switchView({int? road, bool? reverse, int? page}) {
    if (_busy) return;
    setState(() {
      if (road != null) {
        _road = road;
        _target = widget.targetIndex?.call(road);
      }
      _reverse = reverse ?? _reverse;
      _locate = _target != null && road != null;
      _page = page ?? (_locate ? _target! ~/ _episodePageSize : (_reverse ? _last : 0));
      _readPage();
    });
    // 倒序按钮常驻，用户可能已经滚到分段末尾。切换后从新分段首集展示。
    _scroll.jumpTo(0);
  }

  Future<void> _tap(int index) async {
    if (_busy || !_active) return;
    if (_batch) {
      setState(() {
        if (!_selected.remove(index)) _selected.add(index);
      });
      return;
    }
    setState(() => _playing = index);
    try {
      await widget.onPlay(_road, index);
    } catch (error, stack) {
      campusLog('[Anime] action=source_play errorType=${error.runtimeType}\n$stack');
      if (mounted && _active) showCampusToast(context, '暂时无法播放');
    } finally {
      if (mounted) setState(() => _playing = null);
    }
  }

  // 只提交当前线路的勾选。退出或退后台时等本集回执，不再启动下一集。
  Future<void> _submit() async {
    final download = widget.onDownload;
    if (download == null || _busy || _selected.isEmpty || !_active) return;
    final road = _road;
    final selected = _selected;
    final indices = selected.toList()..sort();
    setState(() {
      _total = indices.length;
      _processed = 0;
      _stop = false;
    });
    var added = 0;
    var unknown = false;
    try {
      for (final index in indices) {
        if (_stop || !_active) break;
        final success = await download(road, index);
        if (!mounted) return;
        setState(() {
          _processed++;
          if (success) {
            added++;
            _queued.add((road, index));
            selected.remove(index);
          }
        });
      }
    } catch (error, stack) {
      campusLog('[Anime] action=source_download errorType=${error.runtimeType}\n$stack');
      unknown = true;
    } finally {
      if (mounted) {
        setState(() {
          _total = 0;
          _batch = _selections.values.any((items) => items.isNotEmpty);
        });
        if (_active) {
          final message = unknown
              ? '有任务未确认，请核对下载列表'
              : selected.isEmpty
              ? '已加入 $added 集'
              : '已加入 $added 集，${selected.length} 集未加入';
          showCampusToast(context, message);
          if (!_batch) widget.onBatchEnd?.call();
        }
      }
    }
  }

  String _roadName(int index) {
    final name = widget.roads[index].name.trim().replaceAll(RegExp(r'[\r\n]+'), ' ');
    return name.isEmpty ? '线路 ${index + 1}' : name;
  }

  Widget _roadSelector() => LayoutBuilder(
    builder: (context, bounds) {
      final style = Theme.of(context).textTheme.bodyLarge?.copyWith(fontWeight: FontWeight.w600);
      if (_roads.length < 6 &&
          _roads.every(
            (i) =>
                campusTextWidth(context, _roadName(i), style: style) + CampusGap.section <=
                bounds.maxWidth / _roads.length,
          )) {
        return CampusSegmented<int>(
          values: _roads,
          label: _roadName,
          selected: _road,
          onSelected: _busy ? null : (i) => _switchView(road: i),
        );
      }
      return ClipRect(
        child: AnimeTabs<int>(
          values: _roads,
          label: _roadName,
          selected: _road,
          background: Colors.transparent,
          onSelected: (i) => _switchView(road: i),
        ),
      );
    },
  );

  Widget _segments() => AnimeTabs<int>(
    values: [for (var i = 0; i <= _last; i++) _reverse ? _last - i : i],
    label: (i) => '${i * _episodePageSize + 1}–${math.min((i + 1) * _episodePageSize, _episodes.length)}',
    selected: _page,
    background: Colors.transparent,
    onSelected: (i) => _switchView(page: i),
  );

  Widget _grid(BuildContext context, int start, int end) {
    final style = Theme.of(context).textTheme.bodyMedium!.copyWith(fontFeatures: const [FontFeature.tabularFigures()]);
    final labels = <String>[];
    var width = 64.0;
    for (var i = start; i < end; i++) {
      final episode = _items[i - start];
      final title = _episodes[i].name.trim().replaceAll(RegExp(r'[\r\n]+'), ' ');
      final label = _numbered(episode) || title.isEmpty ? _episodeName(episode) : title;
      labels.add(label);
      width = math.max(width, campusTextWidth(context, label, style: style) + CampusGap.small);
    }
    final height = kMinInteractiveDimension + math.max(0.0, campusLineGrowth(context, style: style));
    return SliverLayoutBuilder(
      builder: (context, constraints) {
        final gap = _columnGap(constraints.crossAxisExtent);
        final columns = math.max(1, (constraints.crossAxisExtent + gap) ~/ (width + gap));
        if (_locate) {
          _locate = false;
          _revealEpisode(
            _scroll,
            constraints,
            index: _reverse ? end - _target! - 1 : _target! - start,
            columns: columns,
            height: height,
            spacing: CampusGap.tight,
          );
        }
        return SliverGrid.builder(
          gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
            crossAxisCount: columns,
            mainAxisExtent: height,
            crossAxisSpacing: gap,
            mainAxisSpacing: CampusGap.tight,
          ),
          itemCount: end - start,
          itemBuilder: (context, i) {
            final index = _reverse ? end - i - 1 : start + i;
            return _episode(context, index, labels[index - start], style);
          },
        );
      },
    );
  }

  Widget _episode(BuildContext context, int index, String label, TextStyle style) {
    final episode = _items[index - _first];
    final raw = _episodes[index].name;
    final name = raw.trim().isEmpty ? label : raw;
    final target = _target == index;
    final selected = _batch ? _selected.contains(index) : target;
    final queued = _batch && _queued.contains((_road, index));
    final record = _readingPage ? null : _status.progressFor(episode);
    final watched = record?.completed == true;
    final cached = !_readingPage && _status.downloaded.contains(episode.episodeId);
    final partial = record != null && !record.playbackCompleted && record.positionMs > 0 && record.durationMs > 0;
    final palette = CampusPalette.of(context);
    final color = selected ? palette.primary : watched || queued ? palette.onSurfaceVariant : palette.onSurface;
    final enabled = !_busy && !_readingPage && !queued;
    return Semantics(
      key: ValueKey((_road, index)),
      selected: selected,
      enabled: enabled,
      button: true,
      excludeSemantics: true,
      onTap: enabled ? () => _tap(index) : null,
      label: [
        name,
        if (target) '目标集',
        if (watched) '看过',
        if (cached) '已下载',
        if (partial) '看到 ${record.positionMs ~/ 1000} 秒',
        !_batch ? '播放' : queued ? '已加入' : '选择下载',
      ].join('，'),
      child: Tooltip(
        message: name,
        child: Material(
          color: campusSurfaceFill(context, selected: selected, solid: true),
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(CampusGap.medium),
            side: selected ? palette.selectedEdge().copyWith(strokeAlign: BorderSide.strokeAlignInside) : BorderSide.none,
          ),
          child: InkWell(
            onTap: enabled ? () => _tap(index) : null,
            borderRadius: BorderRadius.circular(CampusGap.medium),
            child: Stack(
              alignment: Alignment.center,
              children: [
                if (_playing == index)
                  const CampusProgressRing(size: 24, child: CampusIcon(CampusIcons.resume, size: 14))
                else
                  Padding(
                    padding: const EdgeInsets.symmetric(horizontal: CampusGap.tight),
                    child: Text(label, maxLines: 1, overflow: TextOverflow.ellipsis, style: style.copyWith(color: color)),
                  ),
                if (watched || queued || selected && MediaQuery.highContrastOf(context))
                  Positioned(
                    left: CampusGap.tight,
                    top: CampusGap.hairline,
                    child: CampusIcon(queued ? CampusIcons.success : CampusIcons.check, size: 12, color: color),
                  ),
                if (cached)
                  Positioned(
                    right: CampusGap.tight,
                    top: CampusGap.hairline,
                    child: CampusIcon(CampusIcons.download, size: 12, color: palette.onSurfaceVariant),
                  ),
                if (partial) _progressBar(context, record),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _actions(int start, int end) {
    if (!_batch) {
      return Wrap(
        alignment: WrapAlignment.spaceBetween,
        crossAxisAlignment: WrapCrossAlignment.center,
        spacing: CampusGap.small,
        runSpacing: CampusGap.tight,
        children: [
          TextButton.icon(
            onPressed: _busy ? null : () => _switchView(reverse: !_reverse),
            icon: const CampusIcon(CampusIcons.arrange, size: 16),
            label: Text(_reverse ? '正序' : '倒序'),
          ),
          if (widget.onDownload != null)
            FilledButton.icon(
              onPressed: _busy ? null : () => setState(() => _batch = true),
              icon: const CampusIcon(CampusIcons.download, size: 16),
              label: const Text('批量下载'),
            ),
        ],
      );
    }
    if (_total > 0) {
      return FilledButton.icon(
        onPressed: _stop ? null : () => setState(() => _stop = true),
        icon: CampusProgressRing(
          size: 26,
          progress: _processed / _total,
          child: const CampusIcon(CampusIcons.stop, size: 16),
        ),
        label: Text('${_stop ? '正在停止' : '停止加入'}  $_processed/$_total'),
      );
    }
    final available = [
      for (var i = start; i < end; i++)
        if (!_queued.contains((_road, i))) i,
    ];
    final all = available.every(_selected.contains);
    return Row(
      spacing: CampusGap.tight,
      children: [
        IconButton(
          tooltip: '取消多选',
          onPressed: () {
            setState(() {
              _batch = false;
              _selections.clear();
            });
            widget.onBatchEnd?.call();
          },
          icon: const CampusIcon(CampusIcons.close),
        ),
        IconButton(
          tooltip: all ? '取消本段全选' : '全选本段',
          onPressed: available.isEmpty
              ? null
              : () => setState(() {
                  if (all) {
                    _selected.removeAll(available);
                  } else {
                    _selected.addAll(available);
                  }
                }),
          icon: CampusIcon(all ? CampusIcons.invertSelection : CampusIcons.selectMultiple),
        ),
        Expanded(
          child: FilledButton.icon(
            style: campusProminent,
            onPressed: _selected.isEmpty || _readingPage || _pageFailed ? null : _submit,
            icon: const CampusIcon(CampusIcons.download, size: 16),
            label: Text('加入下载（${_selected.length}）', textAlign: TextAlign.center),
          ),
        ),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    if (_road < 0) return const Center(child: Text('暂无可选分集'));
    final start = _first;
    final end = _end;
    return GlassPanelScope(
      opaque: true,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Expanded(
            child: CustomScrollView(
              controller: _scroll,
              slivers: [
                SliverToBoxAdapter(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      if (_roads.length > 1) _roadSelector(),
                      if (widget.targetIndex != null && _target == null) const Text('这条线路没有匹配到目标集'),
                      if (_episodes.length > _episodePageSize) _segments(),
                      const SizedBox(height: CampusGap.small),
                    ],
                  ),
                ),
                if (_pageFailed)
                  SliverToBoxAdapter(
                    child: CampusLoadError(message: '读取分集归属失败', onRetry: () => setState(_readPage)),
                  )
                else
                  _grid(context, start, end),
              ],
            ),
          ),
          CampusToastAnchor(
            child: Padding(
              padding: const EdgeInsets.symmetric(vertical: CampusGap.small),
              child: _actions(start, end),
            ),
          ),
        ],
      ),
    );
  }
}

/// 仅在手选播放页存活期间借用搜源弹层的授权和入队操作。续播或切到别的
/// 番源后需重新选源，不能用播放器的回环地址或同名线路拼装下载请求。
final class AnimePlayingRoad {
  AnimePlayingRoad._(this._request, this._enqueue);
  static final _active = Expando<AnimePlayingRoad>();
  final AnimePlayLaunchRequest Function(int, int) _request;
  final Future<bool> Function(int, int) _enqueue;

  static Future<void> attach(
    AnimeService service,
    AnimePlayLaunchRequest Function(int, int) request,
    Future<bool> Function(int, int) enqueue,
    Future<void> Function() play,
  ) async {
    if (_active[service] != null) return;
    _active[service] = AnimePlayingRoad._(request, enqueue);
    try {
      await play();
    } finally {
      _active[service] = null;
    }
  }

  _BatchRoad? _for(AnimePlayerArgs args, AnimePlayerSource source) {
    if (!args.sources.contains(source) || !source.roadKey.startsWith('road:')) return null;
    final index = int.tryParse(source.roadKey.substring(5));
    if (index == null || index < 0 || source.episodes.isEmpty) return null;
    final request = _request(index, 0);
    final road = request.road;
    if (road == null ||
        request.subject.subjectId != args.subject.subjectId ||
        request.sourceId != source.sourceId ||
        request.roadKey != source.roadKey ||
        road.episodes.length != source.episodes.length) {
      return null;
    }
    return (
      road: road,
      enqueue: (_, item) async {
        final current = _request(index, item);
        if (!identical(road, current.road) || current.episodeId != source.episodes[item].episodeId) return false;
        return _enqueue(index, item);
      },
    );
  }
}

typedef _BatchRoad = ({AnimeRuleRoad road, Future<bool> Function(int, int) enqueue});

bool _numbered(AnimeEpisode episode) =>
    episode.kind == AnimeEpisodeKind.main &&
    !episode.episodeId.startsWith('src:') &&
    episode.episodeNumber > 0 &&
    episode.episodeNumber <= 0x7fffffff &&
    episode.episodeNumber == episode.episodeNumber.truncate();

bool animeOfflineGap(AnimeEpisode from, AnimeEpisode next) =>
    from.subjectId == next.subjectId &&
    from.seasonId == next.seasonId &&
    _numbered(from) &&
    _numbered(next) &&
    next.episodeNumber > from.episodeNumber + 1;

typedef _EpisodeCell = ({AnimeEpisode? episode, String label});

String _episodeName(AnimeEpisode item) {
  if (_numbered(item)) return item.episodeNumber.toInt().toString();
  final label = (item.titleCn.trim().isEmpty ? item.title : item.titleCn).trim();
  if (label.isNotEmpty) return label.replaceAll(RegExp(r'[\n\r]+'), ' ');
  final number = item.episodeNumber;
  if (number <= 0 || !number.isFinite) return '正片';
  return number == number.truncate() ? number.truncate().toString() : number.toString();
}

String _fullEpisodeName(_EpisodeCell cell) {
  final episode = cell.episode;
  if (episode == null || !_numbered(episode)) return cell.label;
  final number = '第 ${cell.label} 集';
  final title = (episode.titleCn.trim().isEmpty ? episode.title : episode.titleCn).trim().replaceAll(
    RegExp(r'[\r\n]+'),
    ' ',
  );
  if (title.isEmpty || title == cell.label || title.replaceAll(' ', '') == '第${cell.label}集') return number;
  return '$number · $title';
}

// 只给明确的正片编号补空位，不虚构可播放对象。异常的大跨度只作一行提示。
List<_EpisodeCell> _episodeCells(AnimePlayerSource source, AnimePlayerArgs args) {
  final cells = <_EpisodeCell>[];
  // 外部总集数和编号跨度不作为分配上限，超长的缺集区间合并展示。
  var remainingGaps = 10000;
  void gap(int first, int last) {
    if (last < first) return;
    if (last - first >= remainingGaps) {
      cells.add((episode: null, label: '$first–$last'));
    } else {
      remainingGaps -= last - first + 1;
      for (int n = first; n <= last; n++) {
        cells.add((episode: null, label: '$n'));
      }
    }
  }

  final offline = args.offline != null;
  final singleSeason = offline && source.episodes.every((item) => item.seasonId == args.episode.seasonId);
  AnimeEpisode? previous;
  for (final item in source.episodes) {
    if (offline && _numbered(item)) {
      if (previous == null && singleSeason) {
        gap(1, item.episodeNumber.toInt() - 1);
      } else if (previous != null && animeOfflineGap(previous, item)) {
        gap(previous.episodeNumber.toInt() + 1, item.episodeNumber.toInt() - 1);
      }
    }
    if (singleSeason && previous != null && _numbered(previous) && item.kind != AnimeEpisodeKind.main) {
      gap(previous.episodeNumber.toInt() + 1, args.subject.totalEpisodes);
    }
    cells.add((episode: item, label: _episodeName(item)));
    previous = item;
  }
  if (singleSeason && previous != null && _numbered(previous)) {
    gap(previous.episodeNumber.toInt() + 1, args.subject.totalEpisodes);
  }
  return cells;
}

// [人工决策-2026-12-30 23:35:09] 选集固定每段 50 集，网格去掉逐格播放图标。
const _episodePageSize = 50;

/// 竖屏和横屏抽屉共用。浏览线路只改变本面板的列表，点分集才向播放页提交。
class AnimePlayerEpisodesPanel extends StatefulWidget {
  const AnimePlayerEpisodesPanel({
    super.key,
    required this.args,
    required this.workspace,
    required this.service,
    required this.current,
    required this.episode,
    required this.sources,
    required this.autoNext,
    required this.onAutoNext,
    required this.onPlay,
    this.busy = false,
    this.incognito = false,
    this.onCache,
  });

  final AnimePlayerArgs args;
  final AnimeWorkspacePort workspace;
  final AnimeService? service;
  final AnimePlayerSource current;
  final AnimeEpisode episode;
  final List<AnimePlayerSource> sources;
  final bool autoNext, busy, incognito;
  final ValueChanged<bool> onAutoNext;
  final void Function(AnimePlayerSource, AnimeEpisode) onPlay;
  final VoidCallback? onCache;

  @override
  State<AnimePlayerEpisodesPanel> createState() => _AnimePlayerEpisodesPanelState();
}

class _AnimePlayerEpisodesPanelState extends State<AnimePlayerEpisodesPanel> with AutomaticKeepAliveClientMixin {
  final _scroll = ScrollController();
  int? _target;
  late AnimePlayerSource _road;
  late List<_EpisodeCell> _cells;
  int _page = 0;
  bool _list = false, _flash = false;
  Timer? _blink;
  _BatchRoad? _batch;
  late _EpisodePageStatus _status;
  bool get _offline => widget.args.offline != null;
  int get _first => _page * _episodePageSize;
  int get _end => math.min(_first + _episodePageSize, _cells.length);
  bool _selected(AnimeEpisode? item) =>
      item?.episodeId == widget.episode.episodeId && item?.seasonId == widget.episode.seasonId;
  @override
  bool get wantKeepAlive => true;

  @override
  void initState() {
    super.initState();
    _bindStatus();
    _showRoad(widget.current);
  }

  @override
  void didUpdateWidget(AnimePlayerEpisodesPanel oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.workspace != oldWidget.workspace || widget.service != oldWidget.service ||
        (widget.args.offline == null) != (oldWidget.args.offline == null)) {
      _status.dispose();
      _bindStatus();
      _showRoad(widget.current);
    } else if (widget.current != oldWidget.current ||
        !_selected(oldWidget.episode) ||
        widget.sources != oldWidget.sources && _road != widget.current && !widget.sources.contains(_road)) {
      _showRoad(widget.current);
    } else if (_batch == null && (widget.incognito != oldWidget.incognito || oldWidget.busy != widget.busy)) {
      _readPage();
    }
  }

  @override
  void dispose() {
    _blink?.cancel();
    _status.dispose();
    _scroll.dispose();
    super.dispose();
  }

  void _showRoad(AnimePlayerSource road, {bool locate = false}) {
    _batch = null;
    _road = road;
    _cells = _episodeCells(road, widget.args);
    final index = _cells.indexWhere((cell) => _selected(cell.episode));
    _page = math.max(0, index) ~/ _episodePageSize;
    _readPage();
    _target = math.max(0, index) - _first;
    _blink?.cancel();
    _flash = locate && CampusMotion.allowed(context);
    if (_flash) {
      _blink = Timer(const Duration(milliseconds: 720), () => setState(() => _flash = false));
    }
  }

  void _selectPage(int page) {
    if (page == _page) return;
    setState(() {
      _page = page;
      _readPage();
    });
    _scroll.jumpTo(0);
  }

  void _bindStatus() {
    _status = _EpisodePageStatus(widget.workspace, widget.service, offline: _offline)
      ..addListener(() => setState(() {}));
  }

  void _readPage() => _status.show(
    episodes: _cells.getRange(_first, _end).map((cell) => cell.episode).whereType<AnimeEpisode>(),
    sourceId: _road.sourceId,
    sourceDigest: _road.sourceDigest,
    roadKey: _road.roadKey,
    skip: widget.incognito || widget.busy,
  );

  List<AnimePlayerSource> get _roads {
    final current = widget.current;
    final roads = {
      for (final item in widget.sources)
        if (item.sourceId == current.sourceId && item.sourceDigest == current.sourceDigest && item.episodes.isNotEmpty)
          item.roadKey: item,
      current.roadKey: current,
    };
    return roads.values.toList();
  }

  String _roadName(AnimePlayerSource source, int i) => source.roadName.trim().isEmpty ? '线路 ${i + 1}' : source.roadName;

  Future<void> _pickRoad(BuildContext anchor, List<AnimePlayerSource> roads) async {
    final selected = await showAnimePlayerMenu<AnimePlayerSource>(
      anchor,
      selected: _road,
      items: [
        for (final (i, item) in roads.indexed)
          CampusMenuItem(value: item, label: _roadName(item, i), icon: CampusIcons.route),
      ],
    );
    if (mounted && !widget.busy && selected != null && selected != _road && _roads.contains(selected)) {
      setState(() => _showRoad(selected));
    }
  }

  Widget _roadCard(BuildContext context) {
    final roads = _roads;
    final choice = roads.length > 1;
    final name = _roadName(_road, math.max(0, roads.indexOf(_road)));
    final source = _road.name.trim();
    final palette = CampusPalette.of(context);
    return CampusSurface(
      onTap: !choice || widget.busy ? null : () => _pickRoad(context, roads),
      padding: const EdgeInsets.symmetric(horizontal: CampusGap.large),
      radius: CampusGap.medium,
      child: ConstrainedBox(
        constraints: const BoxConstraints(minHeight: 56),
        child: Row(
          spacing: CampusGap.small,
          children: [
            CampusIcon(_offline ? CampusIcons.download : CampusIcons.route, color: palette.accentText),
            Expanded(
              child: LayoutBuilder(
                builder: (context, bounds) {
                  final style = Theme.of(context).textTheme.titleMedium;
                  final label = _offline
                      ? '离线播放'
                      : source.isEmpty
                      ? name
                      : '$name · $source';
                  if (campusTextWidth(context, label, style: style) <= bounds.maxWidth) {
                    return Text(label, maxLines: 1, style: style);
                  }
                  return Padding(
                    padding: const EdgeInsets.symmetric(vertical: CampusGap.small),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Text(_offline ? '离线播放' : name, style: style),
                        if (!_offline && source.isNotEmpty)
                          Text(
                            source,
                            style: Theme.of(context).textTheme.bodyMedium?.copyWith(color: palette.onSurfaceVariant),
                          ),
                      ],
                    ),
                  );
                },
              ),
            ),
            if (choice) ...[
              Text(
                '共 ${roads.length} 条',
                style: Theme.of(context).textTheme.bodyMedium?.copyWith(color: palette.onSurfaceVariant),
              ),
              const CampusIcon(CampusIcons.next),
            ],
          ],
        ),
      ),
    );
  }

  void _cache() {
    final service = widget.service!;
    final batch = AnimePlayingRoad._active[service]?._for(widget.args, _road);
    if (batch == null) {
      widget.onCache?.call();
      return;
    }
    setState(() => _batch = batch);
  }

  Widget _toolbar(bool long) => Row(
    children: [
      Expanded(
        child: Text(
          _offline ? '已下载 ${_road.episodes.length} 集' : '共 ${_cells.length} 集',
          style: Theme.of(context).textTheme.titleMedium,
        ),
      ),
      IconButton(
        tooltip: '定位当前集',
        onPressed: () => setState(() => _showRoad(widget.current, locate: true)),
        icon: const CampusIcon(CampusIcons.jumpToday),
      ),
      if (!long)
        IconButton(
          tooltip: _list ? '切换为网格' : '切换为列表',
          onPressed: () => setState(() => _list = !_list),
          icon: CampusIcon(_list ? CampusIcons.gridView : CampusIcons.dailySchedule),
        ),
      if (!_offline &&
          widget.service?.ports.downloads != null &&
          (widget.onCache != null || AnimePlayingRoad._active[widget.service!] != null))
        IconButton(
          tooltip: '批量缓存',
          onPressed: widget.busy ? null : _cache,
          icon: const CampusIcon(CampusIcons.download),
        ),
    ],
  );

  Widget _entry(_EpisodeCell cell, TextStyle style, bool list) {
    final episode = cell.episode;
    final disabled = episode == null || _offline && !widget.current.canAutoPlayEpisode(episode);
    final current = _road == widget.current && _selected(episode);
    final cached = !disabled && (_offline || _status.downloaded.contains(episode.episodeId));
    final record = _status.progressFor(episode);
    final watched = record?.completed == true;
    final palette = CampusPalette.of(context);
    final color = disabled || watched && !current
        ? palette.onSurfaceVariant
        : current
        ? palette.primary
        : palette.onSurface;
    final full = _fullEpisodeName(cell);
    final label = list ? full : cell.label;
    final progressLine =
        !disabled && record != null && !record.playbackCompleted && record.positionMs > 0 && record.durationMs > 0;
    final icon = disabled
        ? null
        : current
        ? CampusIcons.resume
        : watched
        ? CampusIcons.check
        : null;

    return Tooltip(
      message: full,
      child: Semantics(
        selected: current,
        enabled: !disabled && !widget.busy,
        label: [if (current) '当前集', if (cached) '已下载', if (watched) '看过'].join('，'),
        child: Material(
          color: campusSurfaceFill(context, selected: current, solid: true),
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(CampusGap.medium),
            side: current && _flash ? BorderSide(color: palette.accentText, width: 2) : BorderSide.none,
          ),
          child: InkWell(
            onTap: disabled || widget.busy || current ? null : () => widget.onPlay(_road, episode),
            borderRadius: BorderRadius.circular(CampusGap.medium),
            child: Stack(
              alignment: list
                  ? Alignment.centerLeft
                  : disabled
                  ? Alignment.topCenter
                  : Alignment.center,
              children: [
                Padding(
                  padding: EdgeInsets.only(
                    top: !list && disabled ? CampusGap.hairline : 0,
                    left: list ? CampusGap.medium : CampusGap.hairline,
                    right: list ? CampusGap.medium : CampusGap.hairline,
                  ),
                  child: Row(
                    mainAxisAlignment: list ? MainAxisAlignment.start : MainAxisAlignment.center,
                    spacing: CampusGap.tight,
                    children: [
                      if (icon != null) CampusIcon(icon, size: 16, color: color),
                      Flexible(
                        child: Text(
                          label,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: style.copyWith(color: color),
                        ),
                      ),
                      if (list && disabled) Text('未下载', style: style.copyWith(color: palette.onSurfaceVariant)),
                      if (list && cached) CampusIcon(CampusIcons.download, size: 16, color: palette.onSurfaceVariant),
                    ],
                  ),
                ),
                if (!list && cached)
                  Positioned(
                    right: CampusGap.hairline,
                    top: CampusGap.hairline,
                    child: CampusIcon(CampusIcons.download, size: 12, color: palette.onSurfaceVariant),
                  ),
                if (!list && disabled)
                  Align(
                    alignment: Alignment.bottomCenter,
                    child: Text('未下载', style: style.copyWith(color: palette.onSurfaceVariant)),
                  ),
                if (progressLine) _progressBar(context, record),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _episodesView(BuildContext context) {
    final entries = _cells.sublist(_first, _end);
    final style = Theme.of(context).textTheme.bodyMedium!.copyWith(fontFeatures: const [FontFeature.tabularFigures()]);
    final long = entries.any((cell) => cell.label.characters.length > 6);
    final list = _list || long;
    final gaps =
        _offline && entries.any((cell) => cell.episode == null || !widget.current.canAutoPlayEpisode(cell.episode!));
    final minimum = gaps ? math.max(64.0, campusTextWidth(context, '未下载', style: style) + CampusGap.small) : 64.0;
    final width = list
        ? minimum
        : entries.fold(
            minimum,
            (size, cell) => math.max(size, campusTextWidth(context, cell.label, style: style) + 24),
          );
    final labelHeight = campusTextHeight(context, '未下载', style: style);
    final height = math.max(
      gaps && !list ? labelHeight * 2 + CampusGap.small : 48.0,
      48.0 + campusLineGrowth(context, style: style),
    );
    final extent = list ? height + CampusGap.medium : height;
    return CustomScrollView(
      controller: _scroll,
      slivers: [
        SliverToBoxAdapter(
          child: Padding(
            padding: const EdgeInsets.only(top: CampusGap.medium, bottom: CampusGap.small),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              spacing: CampusGap.small,
              children: [
                Builder(builder: _roadCard),
                _toolbar(long),
                if (_cells.length > _episodePageSize)
                  ClipRect(
                    child: AnimeTabs<int>(
                      values: List.generate((_cells.length + _episodePageSize - 1) ~/ _episodePageSize, (i) => i),
                      label: (i) =>
                          '${i * _episodePageSize + 1}–${math.min((i + 1) * _episodePageSize, _cells.length)}',
                      selected: _page,
                      background: Colors.transparent,
                      onSelected: _selectPage,
                    ),
                  ),
              ],
            ),
          ),
        ),
        SliverLayoutBuilder(
          builder: (context, bounds) {
            final gap = _columnGap(bounds.crossAxisExtent);
            final columns = list ? 1 : math.max(1, (bounds.crossAxisExtent + gap) ~/ (width + gap));
            if (_target case final index?) {
              _target = null;
              _revealEpisode(
                _scroll,
                bounds,
                index: index,
                columns: columns,
                height: extent,
                spacing: CampusGap.small,
                animate: _flash,
              );
            }
            return SliverGrid.builder(
              gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
                crossAxisCount: columns,
                mainAxisExtent: extent,
                crossAxisSpacing: gap,
                mainAxisSpacing: CampusGap.small,
              ),
              itemCount: entries.length,
              itemBuilder: (_, i) => _entry(entries[i], style, list),
            );
          },
        ),
        SliverToBoxAdapter(
          child: CampusSurface(
            padding: EdgeInsets.zero,
            margin: const EdgeInsets.symmetric(vertical: CampusGap.medium),
            child: CampusSwitchTile(
              leading: const CampusIcon(CampusIcons.episodes),
              title: const BalancedText('自动播放下一集'),
              value: widget.autoNext,
              onChanged: widget.onAutoNext,
            ),
          ),
        ),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    super.build(context);
    return CampusGlassScope(
      mode: CampusGlassMode.off,
      capped: false,
      child: AnimeContent(
        width: AnimeWidth.list,
        child: Padding(
          padding: campusScrollPadding(context, const EdgeInsets.symmetric(horizontal: CampusGap.large)),
          child: _batch != null
              ? AnimeSourceEpisodes._playing(
                  service: widget.service!,
                  source: _road,
                  batch: _batch!,
                  status: _status,
                  incognito: widget.incognito || widget.busy,
                  targetIndex: (_) {
                    final index = _road.episodes.indexWhere(_selected);
                    return index < 0 ? null : index;
                  },
                  onPlay: (_, index) async => widget.onPlay(_road, _road.episodes[index]),
                  onBatchEnd: () => setState(() {
                    _batch = null;
                    _readPage();
                  }),
                )
              : _episodesView(context),
        ),
      ),
    );
  }
}
