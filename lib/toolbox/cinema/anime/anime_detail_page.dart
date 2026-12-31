import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/foundation.dart' show ValueListenable;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:url_launcher/url_launcher.dart';

import 'package:superxd/domain/anime_models.dart';
import 'package:superxd/domain/campus_clock.dart';
import 'package:superxd/domain/campus_log.dart';
import 'package:superxd/domain/schedule_edit.dart' show weekdayLabel;
import 'package:superxd/theme/campus_field_table.dart';
import 'package:superxd/theme/campus_glass_button.dart';
import 'package:superxd/theme/campus_glass_menu.dart';
import 'package:superxd/theme/campus_hero_backdrop.dart';
import 'package:superxd/theme/campus_icons.dart';
import 'package:superxd/theme/campus_loading.dart';
import 'package:superxd/theme/campus_palette.dart';
import 'package:superxd/theme/campus_surface.dart';
import 'package:superxd/theme/campus_tokens.dart';
import 'package:superxd/theme/campus_transitions.dart';
import 'package:superxd/theme/campus_typesetting.dart';
import 'package:superxd/theme/glass_panel.dart';
import 'package:superxd/theme/scroll_edge_fade.dart';
import 'package:superxd/toolbox/cinema/anime/anime_collection.dart';
import 'package:superxd/toolbox/cinema/anime/anime_detail_port.dart';
import 'package:superxd/toolbox/cinema/anime/anime_detail_rating.dart';
import 'package:superxd/toolbox/cinema/anime/anime_detail_tabs.dart';
import 'package:superxd/toolbox/cinema/anime/anime_downloads_port.dart';
import 'package:superxd/toolbox/cinema/anime/anime_follow_sheet.dart';
import 'package:superxd/toolbox/cinema/anime/anime_poster_card.dart';
import 'package:superxd/toolbox/cinema/anime/anime_routes.dart';
import 'package:superxd/toolbox/cinema/anime/anime_service.dart';
import 'package:superxd/toolbox/cinema/anime/anime_source_sheet.dart';
import 'package:superxd/toolbox/cinema/anime/anime_ui_kit.dart';
import 'package:superxd/toolbox/download/channel_file_publisher.dart';

Future<void> openCollectionSubject(
  BuildContext context,
  AnimeService service,
  AnimeSubject? subject, {
  AnimeDetailTab tab = AnimeDetailTab.overview,
}) async {
  if (subject == null) {
    showCampusToast(context, '暂无番剧资料');
    return;
  }
  await service.pushPage<void>(
    context,
    CampusPageRoute(
      builder: (_) => AnimeDetailPage(service: service, subject: subject, initialTab: tab),
    ),
  );
}

class AnimeDetailPage extends StatefulWidget {
  const AnimeDetailPage({
    super.key,
    required this.service,
    required this.subject,
    this.initialTab = AnimeDetailTab.overview,
  });

  final AnimeService service;
  final AnimeSubject subject;
  final AnimeDetailTab initialTab;

  @override
  State<AnimeDetailPage> createState() => _AnimeDetailPageState();
}

enum _Action { copy, original, aliases, browser, cache, refresh }

class _AnimeDetailPageState extends State<AnimeDetailPage> {
  final _main = GlobalKey<NestedScrollViewState>();
  final _scroll = ScrollController();
  final _leftScroll = ScrollController();
  final _heroOffset = ValueNotifier<double>(0);
  final _header = GlobalKey();
  double _singleOffset = 0;
  final _heading = GlobalKey();
  final _title = GlobalKey();
  final _collapsed = ValueNotifier(false);
  final _compact = ValueNotifier(false);
  final _heroExtent = ValueNotifier<double>(0);
  late final _pages = PageController(initialPage: widget.initialTab.index);
  late AnimeDetailTab _tab = widget.initialTab;
  int? _animatingTo;
  double _titleBottom = double.infinity;
  late AnimeSubject _subject = widget.subject;
  bool _loading = false, _failed = false, _expanded = false, _sharing = false;
  AnimeFollowRecord? _follow;

  AnimeService get _service => widget.service;
  AnimeDetailPort? get _port => _subject.bangumiId == null ? null : _service.ports.detail;
  Uri? get _url => (_subject.bangumiId ?? 0) > 0 ? Uri.https('bgm.tv', '/subject/${_subject.bangumiId}') : null;

  @override
  void initState() {
    super.initState();
    _scroll.addListener(_onScroll);
    _leftScroll.addListener(_onScroll);
    _entryRevision = _revision;
    _service.addListener(_entryChanged);
    if (_port?.browseAllowed == true) unawaited(_refresh(refresh: false));
  }

  @override
  void dispose() {
    _service.removeListener(_entryChanged);
    _stop();
    _scroll.dispose();
    _leftScroll.dispose();
    _heroOffset.dispose();
    _pages.dispose();
    _collapsed.dispose();
    _compact.dispose();
    _heroExtent.dispose();
    super.dispose();
  }

  AnimeWatchProgress? _progress;
  AnimeDownloadItem? _offline;
  bool _empty = false;
  bool _busy = false, _reading = false;
  bool _active = false;
  int _ticket = 0;
  StreamSubscription<void>? _downloads;
  late (int, int, bool) _entryRevision;
  (int, int, bool) get _revision => (_service.dataGeneration, _service.historyRevision, _service.settings.incognito);
  AnimeWatchProgress? get _currentProgress => _service.settings.incognito ? null : _progress;

  void _entryChanged() {
    if (_entryRevision == _revision) return;
    _entryRevision = _revision;
    _stop();
    setState(() => _progress = null);
    if (_active) unawaited(_read());
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final active = ModalRoute.isCurrentOf(context) ?? true;
    if (_active == active) return;
    _active = active;
    if (active) {
      unawaited(_read());
    } else {
      _stop();
    }
  }

  int? _frame;
  void _stop() {
    _ticket++;
    if (_frame case final id?) WidgetsBinding.instance.cancelFrameCallbackWithId(id);
    _frame = null;
    unawaited(_downloads?.cancel().catchError(_logDownloads));
    _downloads = null;
  }

  void _logDownloads(Object error, StackTrace stack) {
    campusLog('[Anime] action=detail_downloads errorType=${error.runtimeType}\n$stack');
  }

  void _schedule(AnimeDownloadsPort downloads) {
    _frame ??= WidgetsBinding.instance.scheduleFrameCallback((_) {
      _frame = null;
      try {
        _readDownloads(downloads);
      } catch (error, stack) {
        _logDownloads(error, stack);
      }
    });
  }

  void _readDownloads(AnimeDownloadsPort downloads) {
    if (!mounted || !_active) return;
    AnimeDownloadItem? selected;
    for (final row in downloads.downloadTasks) {
      if (row.subject.subjectId != _subject.subjectId || row.state != AnimeDownloadState.completed) continue;
      if (selected == null || (row.episode?.sortOrder ?? 0) < (selected.episode?.sortOrder ?? 0)) selected = row;
    }
    if (_offline?.taskKey != selected?.taskKey) setState(() => _offline = selected);
  }

  Future<void> _read() async {
    final ticket = ++_ticket;
    _reading = true;
    try {
      await _readEntry(ticket);
    } finally {
      if (mounted && ticket == _ticket) setState(() => _reading = false);
    }
  }

  Future<void> _readEntry(int ticket) async {
    final id = _subject.subjectId;
    final ports = _service.ports;
    final generation = _service.dataGeneration;
    bool active() => mounted && _active && _ticket == ticket && generation == _service.dataGeneration;
    if (!_service.settings.incognito) {
      try {
        // 续播查询已排除仅从远端同步的已看记录，完播后只会返回同一线路确认过的下一集。
        final rows = await _service.workspace.listContinueWatching(AnimeShelf.pageSize);
        if (!active()) return;
        var row = rows.where((row) => row.subjectId == id && !row.playbackCompleted).firstOrNull;
        // 首批之外按番索引查续播，仍可识别同线路已确认的下一集。
        if (row == null && rows.length == AnimeShelf.pageSize) {
          row = (await _service.workspace.loadTimelineProgress({id}))[id]?.resume;
          if (!active()) return;
        }
        if (_progress != row) setState(() => _progress = row);
      } catch (error, stack) {
        campusLog('[Anime] action=detail_progress errorType=${error.runtimeType}\n$stack');
      }
    } else if (_progress != null) {
      setState(() => _progress = null);
    }
    if (!active() || _progress != null) return;
    if (ports.downloads case final downloads?) {
      try {
        await downloads.downloadsReady();
        if (!active()) return;
        _downloads = downloads.downloadChanges.listen(
          (_) => _schedule(downloads),
          onError: _logDownloads,
          cancelOnError: true,
        );
        _readDownloads(downloads);
      } catch (error, stack) {
        _logDownloads(error, stack);
      }
    }
    if (!active()) return;
    if (ports.extensions case final extensions?) {
      try {
        final sources = await extensions.installedSources();
        if (active() && _empty != sources.isEmpty) setState(() => _empty = sources.isEmpty);
      } catch (error, stack) {
        campusLog('[Anime] action=detail_extensions errorType=${error.runtimeType}\n$stack');
      }
    }
  }

  Future<void> _play({bool switchSource = false}) async {
    if (!_active || _busy || _reading) return;
    setState(() => _busy = true);
    try {
      final progress = _currentProgress;
      final request = progress == null
          ? null
          : AnimePlayLaunchRequest(subject: _subject, sourceId: progress.sourceId, progress: progress);
      if (switchSource) {
        await AnimeRoutes.sources(context, _service, _subject, target: request?.episode ?? _offline?.episode);
      } else if (request != null) {
        await _service.openPlayer(context, request);
      } else if (_offline case final item?) {
        await playAnimeDownload(context, _service, item);
      } else if (_empty) {
        await AnimeRoutes.extensions(context, _service);
      } else {
        await AnimeRoutes.sources(context, _service, _subject);
      }
    } catch (error, stack) {
      campusLog('[Anime] action=detail_play errorType=${error.runtimeType}\n$stack');
      if (mounted) showCampusToast(context, '无法打开播放入口');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Widget _actions(BuildContext context, BoxConstraints constraints) {
    final style = Theme.of(context).filledButtonTheme.style?.textStyle?.resolve({});
    double width(String label) => campusTextWidth(context, label, style: style).ceilToDouble();
    const sourceIcons = 2 * CampusGap.small + 20 + CampusGap.tight;
    final source = sourceIcons + width('番源');
    final followIcons = 2 * CampusGap.small + 20 + CampusGap.tight + (_follow == null ? 0 : 18 + CampusGap.tight);
    final remaining = constraints.maxWidth - followIcons - CampusGap.small - source;
    final hideScore = width(AnimeFollowPill.label(_follow)) > remaining;
    final iconOnly = hideScore && width(AnimeFollowPill.label(_follow, hideScore: true)) > remaining;
    return Row(
      spacing: CampusGap.small,
      children: [
        Flexible(
          child: AnimeFollowPill(
            service: _service,
            subject: _subject,
            hideScore: hideScore,
            onChanged: (record) {
              if (mounted && record != _follow) setState(() => _follow = record);
            },
          ),
        ),
        Tooltip(
          message: '番源',
          child: FilledButton(
            style: FilledButton.styleFrom(
              minimumSize: const Size.square(kMinInteractiveDimension),
              padding: const EdgeInsets.symmetric(horizontal: CampusGap.small),
            ),
            onPressed: _busy || _reading ? null : () => _play(switchSource: true),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              spacing: CampusGap.tight,
              children: [
                const CampusIcon(CampusIcons.swapDevice, size: 20),
                if (!iconOnly) const Text('番源'),
              ],
            ),
          ),
        ),
      ],
    );
  }

  void _onScroll() {
    final controller = _leftScroll.hasClients ? _leftScroll : _scroll;
    if (!controller.hasClients) return;
    final offset = math.max(0.0, controller.offset);
    if (controller == _scroll && _scroll.position.maxScrollExtent > 0) _singleOffset = offset;
    _heroOffset.value = offset;
    _collapsed.value = offset >= _titleBottom;
  }

  double _restoreHeader(double extent) {
    final positions = _main.currentState?.innerController.positions;
    if (positions != null && positions.any((position) => position.hasPixels && position.pixels > 0)) return extent;
    return math.min(extent, _singleOffset);
  }

  void _measure(double top) {
    if (!mounted) return;
    final header = _heading.currentContext?.findRenderObject() as RenderBox?;
    final title = _title.currentContext?.findRenderObject() as RenderBox?;
    if (header == null || title == null || !header.hasSize || !title.hasSize) return;
    _heroExtent.value = top + header.size.height;
    _titleBottom = title.localToGlobal(Offset(0, title.size.height), ancestor: header).dy;
    _onScroll();
  }

  Future<void> _refresh({bool refresh = true}) async {
    final port = _port;
    if (port == null || _loading || !port.browseAllowed) return;
    setState(() {
      _loading = true;
      _failed = false;
    });
    try {
      final service = _service;
      final generation = service.dataGeneration;
      final data = await port.fetchSubjectDetail(_subject.bangumiId!, refresh: refresh);
      if (data.subjectId != _subject.subjectId || data.bangumiId != _subject.bangumiId) {
        throw const FormatException('番剧编号不一致');
      }
      if (generation != service.dataGeneration) return;
      if (mounted) setState(() => _subject = data);
      // 路由刚退回也要让追番和历史从库中取得已补齐的标题与封面。
      if (!await service.refreshHydratedSubjects(generation, subjectId: data.subjectId) && mounted) {
        showCampusToast(context, '资料已读取，刷新本机列表后可见');
      } else if (refresh && mounted) {
        showCampusToast(context, '已刷新资料');
      }
    } catch (error, stack) {
      campusLog('[Anime] action=subject_detail errorType=${error.runtimeType}\n$stack');
      if (mounted) setState(() => _failed = true);
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  Future<void> _copy(String value, String field) async {
    try {
      await Clipboard.setData(ClipboardData(text: value));
      if (mounted) showCampusToast(context, '已复制$field');
    } catch (error, stack) {
      campusLog('[Anime] action=detail_copy errorType=${error.runtimeType}\n$stack');
      if (mounted) showCampusToast(context, '复制失败');
    }
  }

  Future<void> _share() async {
    if (_sharing) return;
    setState(() => _sharing = true);
    final title = _subject.displayTitle;
    // 分享只含公开番名和条目页，绝不带本机追番、来源和进度。
    final text = [title, if (_url case final page?) page.toString()].join('\n');
    try {
      final opened = await ChannelFilePublisher.shareText(title: title, text: text);
      if (mounted && !opened) showCampusToast(context, '系统分享未完成');
    } catch (error, stack) {
      campusLog('[Anime] action=detail_share errorType=${error.runtimeType}\n$stack');
      if (mounted) showCampusToast(context, '系统分享不可用', action: '复制', onAction: () => _copy(text, '分享内容'));
    } finally {
      if (mounted) setState(() => _sharing = false);
    }
  }

  Future<void> _menu(BuildContext anchor) async {
    final subject = _subject;
    final url = _url;
    final selected = await showCampusMenu<_Action>(
      anchor,
      items: [
        const CampusMenuItem(value: _Action.copy, label: '复制番名', icon: CampusIcons.copy),
        if (subject.title.isNotEmpty && subject.title != subject.displayTitle)
          const CampusMenuItem(value: _Action.original, label: '复制原名', icon: CampusIcons.copy),
        if (subject.aliases.isNotEmpty)
          const CampusMenuItem(value: _Action.aliases, label: '查看别名', icon: CampusIcons.info),
        if (url != null) const CampusMenuItem(value: _Action.browser, label: '在浏览器打开番剧页', icon: CampusIcons.open),
        if (_service.ports.downloads != null && _service.ports.sources != null)
          const CampusMenuItem(value: _Action.cache, label: '缓存番剧', icon: CampusIcons.download),
        if (_port?.browseAllowed == true && !_loading)
          const CampusMenuItem(value: _Action.refresh, label: '刷新资料', icon: CampusIcons.sync),
      ],
    );
    if (!mounted || selected == null) return;
    switch (selected) {
      case _Action.copy:
        await _copy(subject.displayTitle, '番名');
      case _Action.original:
        await _copy(subject.title, '原名');
      case _Action.aliases:
        await showCampusNotice(context, subject.aliases.join('\n'), title: '别名');
      case _Action.browser:
        try {
          final opened = await launchUrl(url!, mode: LaunchMode.externalApplication);
          if (mounted && !opened) showCampusToast(context, '无法打开浏览器');
        } catch (error, stack) {
          campusLog('[Anime] action=detail_browser errorType=${error.runtimeType}\n$stack');
          if (mounted) showCampusToast(context, '无法打开浏览器');
        }
      case _Action.cache:
        await showAnimeCacheSheet(context, service: _service, subject: subject);
      case _Action.refresh:
        await _refresh();
    }
  }

  Widget _overview(BuildContext context) {
    final subject = _subject;
    final text = Theme.of(context).textTheme;
    final summary = subject.summary.trim();
    final tags = {...subject.tags, ...subject.tagCounts.keys}.where((e) => e.trim().isNotEmpty).toList();
    // 放送时刻未标时区，仅展示日期和星期。
    final rows = <(String, String)>[
      if (subject.airDate case final date?) ('首播', formatCampusDate(campusInstant(date))),
      if (subject.airWeekday >= 1 && subject.airWeekday <= 7) ('放送日', '每周${weekdayLabel(subject.airWeekday)}'),
      if (subject.totalEpisodes > 0) ('集数', '${subject.totalEpisodes} 集'),
      if (subject.metaTags.isNotEmpty) ('分类', subject.metaTags.join(' · ')),
    ];
    final empty = summary.isEmpty && tags.isEmpty && rows.isEmpty && subject.votesCount.isEmpty;
    if (empty && _loading) return AnimeSkeleton.rows(count: 3, label: '正在加载番剧概览');
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      spacing: CampusGap.medium,
      children: [
        if (_failed) CampusLoadError(message: '详情加载失败，已保留现有资料', onRetry: _refresh),
        if (summary.isNotEmpty)
          LayoutBuilder(
            builder: (context, constraints) {
              const lines = 3;
              final painter = campusTextPainter(
                context,
                summary,
                style: text.bodyLarge,
                maxLines: lines,
                maxWidth: constraints.maxWidth - 2 * CampusGap.large - kMinInteractiveDimension,
              );
              final expandable = painter.didExceedMaxLines;
              painter.dispose();
              final expanded = expandable && _expanded;
              final body = Text(
                summary,
                style: text.bodyLarge,
                maxLines: expanded ? null : lines,
                overflow: expanded ? null : TextOverflow.ellipsis,
              );
              if (!expandable) return CampusSurface(child: body);
              return CampusSurface(
                onTap: () => setState(() => _expanded = !_expanded),
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Expanded(child: body),
                    Tooltip(
                      message: expanded ? '收起简介' : '展开简介',
                      child: SizedBox.square(
                        dimension: kMinInteractiveDimension,
                        child: Center(
                          child: CampusIcon(
                            expanded ? CampusIcons.collapse : CampusIcons.expand,
                            color: CampusPalette.of(context).primary,
                          ),
                        ),
                      ),
                    ),
                  ],
                ),
              );
            },
          ),
        if (tags.isNotEmpty)
          _Tags(
            tags: tags,
            counts: subject.tagCounts,
            onTap: (tag) => AnimeRoutes.search(context, _service, literalTag: tag),
          ),
        if (subject.votesCount.isNotEmpty) AnimeRatingChart(subject: subject, score: _follow?.score ?? 0),
        if (rows.isNotEmpty)
          CampusSurface(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              spacing: CampusGap.small,
              children: [
                Text('放送信息', style: text.titleMedium),
                CampusFieldTable(rows: rows),
              ],
            ),
          ),
        if (empty && !_failed) const CampusActivityEmpty(title: '暂无番剧资料', icon: CampusIcons.cinema),
      ],
    );
  }

  void _select(AnimeDetailTab tab) {
    if (tab == _tab || !_pages.hasClients) return;
    if (MediaQuery.disableAnimationsOf(context)) {
      _animatingTo = null;
      _pages.jumpToPage(tab.index);
    } else {
      final delta = tab.index - _tab.index;
      _animatingTo = tab.index;
      if (delta.abs() > 2) _pages.jumpToPage(tab.index - delta.sign);
      unawaited(
        _pages
            .animateToPage(
              tab.index,
              duration: Duration(milliseconds: delta.abs() > 1 ? 260 : 200),
              curve: Curves.easeOutCubic,
            )
            .whenComplete(() {
              if (mounted && _animatingTo == tab.index) _animatingTo = null;
            }),
      );
    }
  }

  Widget _tabs() => AnimeContent(
    width: AnimeWidth.list,
    child: AnimeTabs<AnimeDetailTab>(
      values: AnimeDetailTab.values,
      label: (tab) => switch (tab) {
        AnimeDetailTab.overview => '概览',
        AnimeDetailTab.episodes => '分集',
        AnimeDetailTab.reviews => '吐槽',
        AnimeDetailTab.characters => '角色',
        AnimeDetailTab.relations => '关联',
        AnimeDetailTab.staff => '制作人员',
      },
      selected: _tab,
      controller: _pages,
      onSelected: _select,
    ),
  );

  Widget _backdrop(BuildContext context, double width, {double? totalWidth, double? fadeRightBefore}) {
    final cover = AnimePosterImage.cover(
      _subject,
      large: true,
      allowImages: _service.ports.detail?.browseAllowed == true,
    );
    final color = CampusPalette.of(context).backgroundTop;
    final horizontalFade = totalWidth != null && fadeRightBefore != null && totalWidth > 0;
    final fadeStart = horizontalFade ? ((fadeRightBefore - 120) / totalWidth).clamp(0.0, 1.0) : 0.0;
    final fadeEnd = horizontalFade ? (fadeRightBefore / totalWidth).clamp(fadeStart, 1.0) : 1.0;
    return ValueListenableBuilder<double>(
      valueListenable: _heroOffset,
      builder: (_, offset, child) => Transform.translate(offset: Offset(0, -offset), child: child),
      child: ValueListenableBuilder<double>(
        valueListenable: _heroExtent,
        builder: (_, extent, child) => SizedBox(height: extent, child: child),
        child: Stack(
          fit: StackFit.expand,
          children: [
            CampusHeroBackdrop(image: cover.url.isEmpty ? null : cover.provider(context, width, width * 1.5)),
            if (horizontalFade)
              Positioned.fill(
                child: DecoratedBox(
                  decoration: BoxDecoration(
                    gradient: LinearGradient(
                      begin: AlignmentDirectional.centerStart,
                      end: AlignmentDirectional.centerEnd,
                      stops: [0, fadeStart, fadeEnd, 1],
                      colors: [color.withValues(alpha: 0), color.withValues(alpha: 0), color, color],
                    ),
                  ),
                ),
              ),
            Positioned(
              left: 0,
              right: 0,
              bottom: 0,
              height: 96,
              child: DecoratedBox(
                decoration: BoxDecoration(
                  gradient: LinearGradient(
                    begin: Alignment.topCenter,
                    end: Alignment.bottomCenter,
                    colors: [color.withValues(alpha: 0), color],
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) => AnimePosterScope(
    detail: _service.ports.detail,
    child: Builder(builder: _content),
  );

  Widget _content(BuildContext context) {
    final top = MediaQuery.paddingOf(context).top + kToolbarHeight;
    final color = CampusPalette.of(context).backgroundTop;
    final instant = MediaQuery.disableAnimationsOf(context);
    return Scaffold(
      backgroundColor: color,
      extendBodyBehindAppBar: true,
      appBar: CampusModuleBar(
        title: ValueListenableBuilder<bool>(
          valueListenable: _collapsed,
          builder: (_, visible, _) => AnimatedSwitcher(
            duration: instant ? Duration.zero : const Duration(milliseconds: 180),
            child: visible ? Text(_subject.displayTitle, maxLines: 1, overflow: TextOverflow.ellipsis) : null,
          ),
        ),
        actions: [
          CampusGlassCircleButton(
            size: 44,
            label: '分享番剧',
            busy: _sharing,
            icon: const CampusIcon(CampusIcons.share),
            onPressed: _sharing ? null : _share,
          ),
          CampusMenuButton(label: '更多操作', busy: _loading, onOpen: _menu),
        ],
      ),
      body: SafeArea(
        top: false,
        bottom: false,
        child: LayoutBuilder(
          builder: (context, box) {
            // [人工决策-2026-12-30 23:28:55] D8 安全区净宽达到 840 时把头图与操作移至独立左栏。
            const leftWidth = 360.0;
            const gap = CampusGap.section;
            final wide = box.maxWidth >= 840;
            final width = wide ? leftWidth : math.min(AnimeWidth.list, box.maxWidth);
            final posterWidth = (width * .3).clamp(104.0, 148.0);
            final contentMaxWidth = leftWidth + gap + AnimeWidth.list;
            final rightPaneLeft = wide ? math.max(0.0, (box.maxWidth - contentMaxWidth) / 2) + leftWidth + gap : null;
            WidgetsBinding.instance.addPostFrameCallback((_) => _measure(top));
            return Stack(
              fit: StackFit.expand,
              children: [
                Positioned(
                  top: 0,
                  left: 0,
                  right: 0,
                  child: _backdrop(context, posterWidth, totalWidth: box.maxWidth, fadeRightBefore: rightPaneLeft),
                ),
                Center(
                  child: ConstrainedBox(
                    constraints: BoxConstraints(maxWidth: wide ? contentMaxWidth : double.infinity),
                    child: Row(
                      spacing: gap,
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        if (wide)
                          SizedBox(
                            width: leftWidth,
                            child: Padding(
                              padding: EdgeInsets.only(top: top),
                              child: CampusScrollFade(
                                fogVeil: false,
                                child: CustomScrollView(
                                  key: PageStorageKey((_subject.subjectId, 'detail-header')),
                                  controller: _leftScroll,
                                  primary: false,
                                  slivers: [
                                    _hero(posterWidth),
                                    SliverToBoxAdapter(child: SizedBox(height: MediaQuery.paddingOf(context).bottom + CampusGap.large)),
                                  ],
                                ),
                              ),
                            ),
                          ),
                        Expanded(
                          key: const ValueKey('anime-detail-main'),
                          child: Stack(
                            fit: StackFit.expand,
                            children: [
                              Padding(
                                padding: EdgeInsets.only(top: top),
                                child: _body(context, color, wide, posterWidth),
                              ),
                              _primary(),
                            ],
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ],
            );
          },
        ),
      ),
    );
  }

  Widget _hero(double width) => SliverToBoxAdapter(
    key: _header,
    child: AnimeContent(
      width: AnimeWidth.list,
      child: Column(
        children: [
          AnimeDetailHero(
            key: _heading,
            titleKey: _title,
            subject: _subject,
            service: _service,
            width: width,
          ),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: CampusGap.large),
            child: LayoutBuilder(builder: _actions),
          ),
        ],
      ),
    ),
  );

  Widget _body(BuildContext context, Color color, bool wide, double posterWidth) =>
      NotificationListener<ScrollUpdateNotification>(
        onNotification: (event) {
          if (event.metrics.axis == Axis.vertical && event.dragDetails != null && event.scrollDelta != null) {
            final delta = event.scrollDelta!;
            if (delta.abs() > .1) _compact.value = delta > 0;
          }
          return false;
        },
        child: CampusScrollFade(
          fogVeil: false,
          child: NestedScrollView(
            key: _main,
            controller: _scroll,
            physics: _HeaderPhysics(_restoreHeader),
            headerSliverBuilder: (context, _) => [
              if (!wide) _hero(posterWidth),
              SliverOverlapAbsorber(
                handle: NestedScrollView.sliverOverlapAbsorberHandleFor(context),
                sliver: PinnedHeaderSliver(
                  child: ColoredBox(color: color, child: _tabs()),
                ),
              ),
            ],
            body: AnimeDetailTabs(
              service: _service,
              subject: _subject,
              port: _port,
              overview: _overview,
              onOpen: (subject) => openCollectionSubject(context, _service, subject),
              controller: _pages,
              initialTab: widget.initialTab,
              animatingTo: () => _animatingTo,
              onPageChanged: (index) => setState(() => _tab = AnimeDetailTab.values[index]),
              onRepositioned: () => _animatingTo = null,
            ),
          ),
        ),
      );

  Widget _primary() => SafeArea(
    top: false,
    child: AnimeContent(
      width: AnimeWidth.list,
      child: Padding(
        padding: const EdgeInsets.all(CampusGap.large),
        // [人工决策-2026-12-30 23:24:46] D1 主按钮固定右下，另设带当前分集的番源胶囊。
        child: Align(
          alignment: Alignment.bottomRight,
          child: CampusToastAnchor(
            child: AnimeDetailPrimary(
              compact: _compact,
              progress: _currentProgress,
              offline: _offline != null,
              empty: _empty,
              busy: _busy || _reading,
              onPlay: _play,
            ),
          ),
        ),
      ),
    ),
  );
}

// NestedScrollView 的外层 jumpTo 同时会改写内层偏移。只在布局恢复头部时校正外层。
class _HeaderPhysics extends ScrollPhysics {
  const _HeaderPhysics(this.restore, {super.parent});

  final double Function(double extent) restore;

  @override
  _HeaderPhysics applyTo(ScrollPhysics? ancestor) => _HeaderPhysics(restore, parent: buildParent(ancestor));

  @override
  double adjustPositionForNewDimensions({
    required ScrollMetrics oldPosition,
    required ScrollMetrics newPosition,
    required bool isScrolling,
    required double velocity,
  }) {
    if (newPosition.maxScrollExtent == 0) return 0;
    if (oldPosition.maxScrollExtent == 0) return restore(newPosition.maxScrollExtent);
    return super.adjustPositionForNewDimensions(
      oldPosition: oldPosition,
      newPosition: newPosition,
      isScrolling: isScrolling,
      velocity: velocity,
    );
  }
}

class AnimeDetailHero extends StatelessWidget {
  const AnimeDetailHero({
    super.key,
    required this.titleKey,
    required this.subject,
    required this.service,
    required this.width,
  });

  final Key titleKey;
  final AnimeSubject subject;
  final AnimeService service;
  final double width;

  String _season(DateTime instant) {
    final day = campusInstant(instant);
    final season = '冬春夏秋'[(day.month - 1) ~/ 3];
    return '${day.year}年$season';
  }

  // 可见行只放完整字段，读屏始终保留完整信息。
  Widget _fields(List<String> values, TextStyle style) => LayoutBuilder(
    builder: (context, constraints) {
      final visible = <String>[];
      for (final value in values) {
        final label = [...visible, value].join(' · ');
        if (campusTextWidth(context, label, style: style) <= constraints.maxWidth) visible.add(value);
      }
      return Text(
        visible.join(' · '),
        semanticsLabel: values.join(' · '),
        style: style,
        maxLines: 1,
      );
    },
  );

  @override
  Widget build(BuildContext context) {
    final text = Theme.of(context).textTheme;
    final detail = service.ports.detail;
    final allow = detail?.browseAllowed == true;
    final cover = AnimePosterImage.cover(subject, large: true, allowImages: allow);
    final poster = AnimeCollectionCover(subject: subject, width: width, large: true, allowImages: allow);
    final format = subject.metaTags.where(const {'TV', 'OVA', 'OAD', 'WEB', '剧场版', '电影'}.contains).firstOrNull;
    final meta = [
      ?format,
      if (subject.totalEpisodes > 0) '共${subject.totalEpisodes}集',
      if (subject.airDate case final day?) _season(day),
    ];
    final rating = [
      if (subject.ratingScore > 0) subject.ratingScore.toStringAsFixed(1),
      if (subject.votes >= 10000)
        '${(subject.votes / 10000).toStringAsFixed(1)}万人'
      else if (subject.votes > 0)
        '${subject.votes}人',
      if (subject.rank > 0) '#${subject.rank}',
    ];
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: CampusGap.large, vertical: CampusGap.medium),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        spacing: CampusGap.large,
        children: [
          if (cover.url.isEmpty)
            poster
          else
            Semantics(
              label: '查看封面',
              button: true,
              child: InkWell(
                onTap: () => service.pushPage<void>(
                  context,
                  CampusPageRoute(
                    builder: (_) => AnimePosterScope(
                      detail: detail,
                      child: AnimeCoverViewer(
                        url: cover.url,
                        fallbackUrl: cover.fallbackUrl,
                        title: subject.displayTitle,
                      ),
                    ),
                  ),
                ),
                borderRadius: BorderRadius.circular(CampusGap.medium),
                child: poster,
              ),
            ),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              spacing: CampusGap.tight,
              children: [
                Text(
                  subject.displayTitle,
                  key: titleKey,
                  style: text.titleLarge,
                  maxLines: 3,
                  overflow: TextOverflow.ellipsis,
                ),
                if (subject.title.isNotEmpty && subject.displayTitle != subject.title)
                  Text(subject.title, style: text.bodyMedium, maxLines: 1, overflow: TextOverflow.ellipsis),
                if (meta.isNotEmpty) _fields(meta, text.bodyMedium!),
                if (rating.isNotEmpty)
                  Row(
                    spacing: CampusGap.tight,
                    children: [
                      CampusIcon(CampusIcons.favorite, color: CampusPalette.of(context).attentionText, size: 18),
                      Expanded(child: _fields(rating, text.titleMedium!)),
                    ],
                  ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class _Tags extends StatefulWidget {
  const _Tags({required this.tags, required this.counts, required this.onTap});
  final List<String> tags;
  final Map<String, int> counts;
  final ValueChanged<String> onTap;

  @override
  State<_Tags> createState() => _TagsState();
}

class _TagsState extends State<_Tags> {
  bool _expanded = false;

  @override
  Widget build(BuildContext context) {
    final text = Theme.of(context).textTheme;
    final style = text.bodyMedium!.copyWith(color: CampusPalette.of(context).primary);
    final labels = [for (final tag in widget.tags) (widget.counts[tag] ?? 0) > 0 ? '$tag ${widget.counts[tag]}' : tag];
    return CampusSurface(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        spacing: CampusGap.tight,
        children: [
          Text('标签', style: text.titleMedium),
          LayoutBuilder(
            builder: (context, constraints) {
              final max = constraints.maxWidth;
              double width(String label) =>
                  (campusTextWidth(context, label, style: style).ceilToDouble() + 2 * CampusGap.medium).clamp(
                    kMinInteractiveDimension,
                    math.max(max, kMinInteractiveDimension),
                  );
              // 与 Wrap 使用相同的字宽和留白。记录第二排每个可放下展开钮的断点。
              var line = 1, visible = 0;
              var used = 0.0;
              for (final (index, label) in labels.indexed) {
                final size = width(label);
                if (used != 0 && used + size > max) {
                  if (++line > 2) break;
                  used = 0;
                }
                used += size + CampusGap.small;
                final left = labels.length - index - 1;
                if (line == 1 || left == 0 || used + width('+$left') <= max) visible = index + 1;
              }
              Widget tagButton(String label, VoidCallback onTap) => SizedBox(
                width: width(label),
                child: FilledButton(
                  onPressed: onTap,
                  style: FilledButton.styleFrom(
                    minimumSize: const Size(kMinInteractiveDimension, 36),
                    padding: const EdgeInsets.symmetric(horizontal: CampusGap.medium, vertical: CampusGap.tight),
                    textStyle: style,
                  ),
                  child: Text(label, style: style),
                ),
              );
              return Wrap(
                spacing: CampusGap.small,
                runSpacing: CampusGap.tight,
                children: [
                  for (var i = 0; i < (_expanded ? labels.length : visible); i++)
                    tagButton(labels[i], () => widget.onTap(widget.tags[i])),
                  if (visible < labels.length)
                    tagButton(
                      _expanded ? '收起' : '+${labels.length - visible}',
                      () => setState(() => _expanded = !_expanded),
                    ),
                ],
              );
            },
          ),
        ],
      ),
    );
  }
}

class AnimeDetailPrimary extends StatelessWidget {
  const AnimeDetailPrimary({
    super.key,
    required this.compact,
    required this.progress,
    required this.offline,
    required this.empty,
    required this.busy,
    required this.onPlay,
  });

  final ValueListenable<bool> compact;
  final AnimeWatchProgress? progress;
  final bool offline, empty, busy;
  final VoidCallback onPlay;

  @override
  Widget build(BuildContext context) {
    final progress = this.progress;
    final add = empty && progress == null && !offline;
    final label = progress != null
        ? '${progress.positionMs > 0 ? '续播' : '看'}${animeEpisodeLabel(progress)}'
        : offline
        ? '播放已下载'
        : add
        ? '先添加番源'
        : '搜源观看';
    Widget caption(bool compact) {
      final child = compact
          ? const SizedBox.shrink()
          : Padding(
              padding: const EdgeInsetsDirectional.only(end: CampusGap.large),
              child: Text(label, maxLines: 1, overflow: TextOverflow.ellipsis),
            );
      // 零时长 AnimatedSize 会在布局中同步回写尺寸。减少动画时直接切换正文。
      if (MediaQuery.disableAnimationsOf(context)) return child;
      return AnimatedSize(
        alignment: AlignmentDirectional.centerStart,
        duration: const Duration(milliseconds: 180),
        curve: Curves.easeOutCubic,
        child: child,
      );
    }

    return ValueListenableBuilder<bool>(
      valueListenable: compact,
      builder: (context, compact, _) => CampusChrome(
        child: Semantics(
          label: label,
          button: true,
          enabled: !busy,
          excludeSemantics: true,
          onTap: busy ? null : onPlay,
          child: FilledButton(
            style: campusProminent.copyWith(
              padding: const WidgetStatePropertyAll(EdgeInsets.zero),
              minimumSize: const WidgetStatePropertyAll(Size.square(52)),
            ),
            onPressed: busy ? null : onPlay,
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                SizedBox.square(
                  dimension: 52,
                  child: Center(
                    child: busy
                        ? const CampusLoader(size: 20, color: Colors.white)
                        : CampusIcon(add ? CampusIcons.add : CampusIcons.resume),
                  ),
                ),
                Flexible(child: caption(compact)),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
