import 'dart:async';

import 'package:flutter/material.dart';

import 'package:superxd/domain/anime_models.dart';
import 'package:superxd/domain/campus_log.dart';
import 'package:superxd/theme/campus_glass_controls.dart';
import 'package:superxd/theme/campus_icons.dart';
import 'package:superxd/theme/campus_palette.dart';
import 'package:superxd/theme/campus_progress_ring.dart';
import 'package:superxd/theme/campus_refresh.dart';
import 'package:superxd/theme/campus_surface.dart';
import 'package:superxd/theme/campus_tokens.dart';
import 'package:superxd/theme/campus_transitions.dart';
import 'package:superxd/theme/scroll_edge_fade.dart';
import 'package:superxd/toolbox/cinema/anime/anime_browse_port.dart';
import 'package:superxd/toolbox/cinema/anime/anime_detail_page.dart';
import 'package:superxd/toolbox/cinema/anime/anime_image_search_page.dart';
import 'package:superxd/toolbox/cinema/anime/anime_poster_card.dart';
import 'package:superxd/toolbox/cinema/anime/anime_search_page.dart';
import 'package:superxd/toolbox/cinema/anime/anime_service.dart';
import 'package:superxd/toolbox/toolbox_image.dart';

const _tags = [
  '日常', '原创', '校园', '搞笑', '奇幻', '百合', '恋爱', '悬疑',
  '热血', '后宫', '机战', '轻改', '偶像', '治愈', '异世界',
];

class AnimeDiscoverView extends StatefulWidget {
  const AnimeDiscoverView({super.key, required this.service, required this.onShowWatching, this.active = true});

  final bool active;
  final AnimeService service;
  final VoidCallback onShowWatching;

  @override
  State<AnimeDiscoverView> createState() => _AnimeDiscoverViewState();
}

class _AnimeDiscoverViewState extends State<AnimeDiscoverView> {
  AnimeBrowsePort? get _browse => widget.service.ports.browse;

  String? _tag;
  bool _ranked = false;
  List<AnimeSubject> _items = const [];
  int? _next;
  AnimeCatalogSource? _source;
  Completer<void>? _pending;
  bool get _loading => _pending != null;
  bool _automatic = false;
  String? _error;
  bool get _failed => _error != null;
  bool _retryRefresh = false;
  bool _loaded = false;
  int? _manualFrom;

  @override
  void initState() {
    super.initState();
    _syncAccess();
  }

  @override
  void didUpdateWidget(AnimeDiscoverView oldWidget) {
    super.didUpdateWidget(oldWidget);
    _syncAccess();
  }

  void _syncAccess() {
    final allowed = _browse?.autoBrowseAllowed == true;
    if (!widget.active || !allowed && _automatic) _cancel();
    if (widget.active && allowed && !_loaded && !_loading && !_failed) {
      unawaited(_fetch(manual: false));
    }
  }

  void _cancel() {
    _pending?.complete();
    _pending = null;
  }

  @override
  void dispose() {
    _cancel();
    super.dispose();
  }

  Future<void> _fetch({bool append = false, bool refresh = false, bool manual = true}) async {
    final browse = _browse;
    if (!widget.active || browse == null || (append && (_loading || _next == null))) return;
    _cancel();
    final pending = Completer<void>();
    final offset = append ? _next! : 0;
    setState(() {
      _automatic = !manual;
      _pending = pending;
      _error = null;
    });
    try {
      final page = await browse.discover(
        tag: _tag,
        offset: offset,
        refresh: refresh,
        ranked: _ranked,
        source: append ? _source : null,
        userInitiated: manual,
        cancel: pending.future,
      );
      if (!mounted || pending.isCompleted) return;
      // 一页可能被完整滤除；仍须按上游原始偏移提供下一页。
      final seen = <String>{};
      setState(() {
        if (!append) _manualFrom = manual ? 0 : null;
        if (append && manual) _manualFrom ??= _items.length;
        _items = [
          for (final subject in [if (append) ..._items, ...page.items])
            if (seen.add(subject.subjectId)) subject,
        ];
        _next = page.hasMore && page.nextOffset > offset ? page.nextOffset : null;
        _source = page.source;
        _pending = null;
        _loaded = true;
      });
    } catch (error, stack) {
      if (!mounted || pending.isCompleted) return;
      if (!manual && !browse.autoBrowseAllowed) {
        setState(() => _pending = null);
        return;
      }
      campusLog('[Anime] action=discover errorType=${error.runtimeType}\n$stack');
      setState(() {
        _pending = null;
        _error = error is AnimeCatalogFailure ? error.message : '未能读取推荐';
        _retryRefresh = refresh;
      });
      if (refresh && _items.isNotEmpty && TickerMode.valuesOf(context).enabled) {
        showCampusToast(context, '刷新失败，已保留上次推荐');
      }
    }
  }

  void _choose(String? tag, {bool toggleRanking = false}) {
    if (!toggleRanking && tag == _tag) return;
    if (toggleRanking) _ranked = !_ranked;
    if (_browse == null) {
      setState(() => _tag = tag);
      return;
    }
    _tag = tag;
    _items = const [];
    _source = null;
    _next = null;
    _loaded = false;
    unawaited(_fetch());
  }

  Widget _search() {
    final service = widget.service;
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: CampusGap.large, vertical: CampusGap.small),
      child: Row(
        spacing: CampusGap.small,
        children: [
          Expanded(
            child: Material(
              color: campusSurfaceFill(context),
              shape: StadiumBorder(side: BorderSide(color: CampusPalette.of(context).surfaceBorder)),
              child: InkWell(
                customBorder: const StadiumBorder(),
                onTap: () => service.pushPage(context, CampusPageRoute<void>(
                  builder: (_) => AnimeSearchPage(
                    service: service,
                    onOpen: (context, subject) => openCollectionSubject(context, service, subject),
                  ),
                )),
                child: Padding(
                  padding: const EdgeInsets.symmetric(horizontal: CampusGap.large, vertical: CampusGap.medium),
                  child: Row(
                    spacing: CampusGap.small,
                    children: [
                      CampusIcon(CampusIcons.search, color: CampusPalette.of(context).primary, size: 20),
                      Flexible(
                        child: Text(
                          '搜索番剧',
                          style: Theme.of(context).textTheme.bodyLarge?.copyWith(
                            color: CampusPalette.of(context).onSurfaceVariant,
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
          if (_browse != null)
            IconButton.filledTonal(
              tooltip: _ranked ? '查看热门新番' : '查看排行榜',
              onPressed: () => _choose(_tag, toggleRanking: true),
              icon: CampusIcon(_ranked ? CampusIcons.compass : CampusIcons.trophy),
            ),
          IconButton.filledTonal(
            tooltip: '以图搜番',
            onPressed: () => service.pushPage(context, CampusPageRoute<void>(
              builder: (_) => AnimeImageSearchPage(
                service: service,
                onOpen: (context, subject) => openCollectionSubject(context, service, subject),
              ),
            )),
            icon: const CampusIcon(CampusIcons.scanImage),
          ),
        ],
      ),
    );
  }

  Widget _heading(String title, IconData icon, {bool watching = false}) => Padding(
    padding: const EdgeInsets.symmetric(horizontal: CampusGap.large, vertical: CampusGap.small),
    child: Wrap(
      spacing: CampusGap.small,
      runSpacing: CampusGap.tight,
      crossAxisAlignment: WrapCrossAlignment.center,
      alignment: WrapAlignment.spaceBetween,
      children: [
        Row(
          mainAxisSize: MainAxisSize.min,
          spacing: CampusGap.small,
          children: [
            CampusIcon(icon, color: CampusPalette.of(context).primary, size: 20),
            Flexible(child: Text(title, style: Theme.of(context).textTheme.titleMedium)),
          ],
        ),
        if (watching)
          TextButton.icon(
            onPressed: widget.onShowWatching,
            icon: const CampusIcon(CampusIcons.bookmark),
            label: const Text('查看在看'),
          ),
      ],
    ),
  );

  Widget _filters() => SingleChildScrollView(
    padding: const EdgeInsets.symmetric(horizontal: CampusGap.large),
    scrollDirection: Axis.horizontal,
    child: Row(
      spacing: CampusGap.small,
      children: [
        for (final tag in <String?>[null, ..._tags])
          CampusGlassChip(
            label: tag ?? '全部',
            selected: tag == _tag,
            leading: CampusIcon(tag == null ? CampusIcons.services : CampusIcons.tag, size: 16),
            onSelected: (selected) => _choose(selected ? tag : null),
          ),
      ],
    ),
  );

  List<AnimeSubject> _local(List<AnimeWatchProgress> recent) {
    final seen = <String>{};
    final subjects = [
      for (final record in widget.service.watching) record.subject,
      for (final record in recent) record.subject,
    ];
    return [
      for (final subject in subjects.whereType<AnimeSubject>())
        if (seen.add(subject.subjectId) && (_tag == null || subject.tags.contains(_tag))) subject,
    ];
  }

  Widget _footer(List<AnimeSubject> items) {
    if (_loading) {
      return const Center(child: CampusProgressRing(size: 36, child: CampusIcon(CampusIcons.compass)));
    }
    if (_failed || _next != null || !_loaded && _browse != null) {
      return Column(
        spacing: CampusGap.small,
        children: [
          if (_error case final message?) Text(message, textAlign: TextAlign.center)
          else if (!_loaded && _browse?.autoBrowseAllowed == false) const Text('仅本机模式，请手动加载'),
          OutlinedButton.icon(
            onPressed: () => _failed && _retryRefresh ? _fetch(refresh: true) : _fetch(append: _next != null),
            icon: CampusIcon(_failed ? CampusIcons.sync : CampusIcons.expand),
            label: Text(_failed ? '重试' : _next != null ? '加载更多' : '加载热门新番'),
          ),
        ],
      );
    }
    if (items.isNotEmpty) return const SizedBox.shrink();
    return Center(child: Text('暂无推荐', style: Theme.of(context).textTheme.bodyLarge));
  }

  @override
  Widget build(BuildContext context) {
    final service = widget.service;
    final recent = service.settings.incognito ? const <AnimeWatchProgress>[] : service.recentHistory;
    final watching = service.watching.isNotEmpty;
    final showCovers = _browse?.autoBrowseAllowed == true;
    final local = _browse == null;
    final subjects = local ? _local(recent) : _items;
    final title = switch (_source) {
      _ when local => '本机番剧',
      _ when _ranked => '排行榜',
      AnimeCatalogSource.api when _tag == null => '近期热门 · Bangumi 热度搜索',
      AnimeCatalogSource.mirror => '热门新番 · 目录镜像',
      _ => '热门新番',
    };
    return CampusScrollFade(
      bottom: MediaQuery.paddingOf(context).bottom,
      child: CustomScrollView(
        physics: const BouncingScrollPhysics(parent: AlwaysScrollableScrollPhysics()),
        slivers: [
          if (_browse != null) CampusRefreshControl(onRefresh: () => _fetch(refresh: true)),
          SliverToBoxAdapter(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                _search(),
                if (recent.isNotEmpty) ...[
                  _heading('继续观看', CampusIcons.history, watching: watching),
                  SingleChildScrollView(
                    scrollDirection: Axis.horizontal,
                    padding: const EdgeInsets.symmetric(horizontal: CampusGap.large),
                    child: Row(
                      spacing: CampusGap.medium,
                      children: [
                        for (final item in recent)
                          _ResumePoster(
                            key: ValueKey(item.subjectId),
                            service: service,
                            progress: item,
                            showCovers: showCovers,
                          ),
                      ],
                    ),
                  ),
                  const SizedBox(height: CampusGap.medium),
                ],
                _heading(
                  title,
                  _ranked ? CampusIcons.trophy : CampusIcons.compass,
                  watching: watching && recent.isEmpty,
                ),
                _filters(),
                const SizedBox(height: CampusGap.medium),
              ],
            ),
          ),
          if (subjects.isNotEmpty)
            AnimePosterGrid(
              service: service,
              subjects: subjects,
              allowImages: !local,
              manualFrom: _manualFrom,
              onOpen: (subject) => openCollectionSubject(context, service, subject),
            ),
          SliverToBoxAdapter(
            child: Padding(padding: const EdgeInsets.all(CampusGap.large), child: _footer(subjects)),
          ),
          const CampusScrollTail(),
        ],
      ),
    );
  }
}

class _ResumePoster extends StatefulWidget {
  const _ResumePoster({super.key, required this.service, required this.progress, required this.showCovers});
  final bool showCovers;
  final AnimeService service;
  final AnimeWatchProgress progress;

  @override
  State<_ResumePoster> createState() => _ResumePosterState();
}

class _ResumePosterState extends State<_ResumePoster> {
  bool _busy = false;

  Future<void> _resume() async {
    if (_busy) return;
    setState(() => _busy = true);
    try {
      await widget.service.resume(context, widget.progress);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final record = widget.progress;
    final title = record.subject?.displayTitle ?? record.subjectId;
    // 已看分集可能没有总时长。沿用历史页的完播标记，点击从头重播。
    final progress = record.playbackCompleted
        ? 1.0
        : record.durationMs > 0
        ? (record.positionMs / record.durationMs).clamp(0.0, 1.0)
        : 0.0;
    final play = record.playbackCompleted ? CampusIcons.restore : CampusIcons.resume;
    final number = record.episodeNumber.toString().replaceFirst(RegExp(r'\.0$'), '');
    final episode = record.episodeTitle.isNotEmpty
        ? record.episodeTitle
        : record.episodeNumber > 0
        ? '第 $number 集'
        : record.playbackCompleted ? '已看完' : '继续播放';
    final style = Theme.of(context).textTheme.bodyMedium;
    final palette = CampusPalette.of(context);
    const width = 108.0;
    return Semantics(
      label: record.playbackCompleted
          ? '重新播放，$title，$episode'
          : '继续观看，$title，$episode，已看 ${(progress * 100).round()}%',
      button: true,
      enabled: !_busy,
      onTap: _busy ? null : _resume,
      excludeSemantics: true,
      child: SizedBox(
        width: width,
        child: ToolboxImageButton(
          onTap: _resume,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              ClipRRect(
                borderRadius: ToolboxImageButton.borderRadius,
                child: AspectRatio(
                  aspectRatio: 2 / 3,
                  child: Stack(
                    fit: StackFit.expand,
                    children: [
                      AnimePosterImage.cover(widget.showCovers ? record.subject : null),
                      PositionedDirectional(
                        bottom: CampusGap.medium,
                        end: CampusGap.small,
                        child: DecoratedBox(
                          decoration: BoxDecoration(shape: BoxShape.circle, color: palette.surface),
                          child: SizedBox.square(
                            dimension: 32,
                            child: _busy
                                ? CampusProgressRing(size: 32, child: CampusIcon(play))
                                : CampusIcon(play, size: 18, color: palette.primary),
                          ),
                        ),
                      ),
                      Positioned(
                        bottom: 0,
                        left: 0,
                        right: 0,
                        child: LinearProgressIndicator(
                          value: progress,
                          minHeight: CampusGap.tight,
                          backgroundColor: palette.surfaceSelected,
                        ),
                      ),
                    ],
                  ),
                ),
              ),
              const SizedBox(height: CampusGap.tight),
              Text(title, style: style?.copyWith(fontWeight: FontWeight.w600), maxLines: 1, overflow: TextOverflow.ellipsis),
              Text(episode, style: style?.copyWith(color: palette.onSurfaceVariant), maxLines: 1, overflow: TextOverflow.ellipsis),
            ],
          ),
        ),
      ),
    );
  }
}
