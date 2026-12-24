import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';

import 'package:superxd/domain/anime_models.dart';
import 'package:superxd/domain/campus_clock.dart';
import 'package:superxd/domain/campus_log.dart';
import 'package:superxd/theme/campus_glass_button.dart';
import 'package:superxd/theme/campus_glass_controls.dart';
import 'package:superxd/theme/campus_glass_menu.dart';
import 'package:superxd/theme/campus_hero_backdrop.dart';
import 'package:superxd/theme/campus_icons.dart';
import 'package:superxd/theme/campus_loading.dart';
import 'package:superxd/theme/campus_palette.dart';
import 'package:superxd/theme/campus_progress_ring.dart';
import 'package:superxd/theme/campus_surface.dart';
import 'package:superxd/theme/campus_tokens.dart';
import 'package:superxd/theme/campus_transitions.dart';
import 'package:superxd/theme/campus_typesetting.dart';
import 'package:superxd/theme/dot_separated_text.dart';
import 'package:superxd/theme/scroll_edge_fade.dart';
import 'package:superxd/toolbox/cinema/anime/anime_collection.dart';
import 'package:superxd/toolbox/cinema/anime/anime_detail_port.dart';
import 'package:superxd/toolbox/cinema/anime/anime_detail_rating.dart';
import 'package:superxd/toolbox/cinema/anime/anime_detail_tabs.dart';
import 'package:superxd/toolbox/cinema/anime/anime_poster_card.dart';
import 'package:superxd/toolbox/cinema/anime/anime_search_page.dart';
import 'package:superxd/toolbox/cinema/anime/anime_section_host.dart';
import 'package:superxd/toolbox/cinema/anime/anime_service.dart';
import 'package:superxd/toolbox/cinema/anime/anime_source_sheet.dart';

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
    CampusPageRoute(builder: (_) => AnimeDetailPage(service: service, subject: subject, initialTab: tab)),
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

class _AnimeDetailPageState extends State<AnimeDetailPage> {
  final _scroll = ScrollController();
  final _heading = GlobalKey();
  final _title = GlobalKey();
  final _collapsed = ValueNotifier(false);
  final _heroExtent = ValueNotifier<double>(0);
  double _titleBottom = double.infinity;
  late AnimeSubject _subject = widget.subject;
  AnimeFollowRecord? _record;
  bool _reading = false;
  AnimeFollowStatus? _pendingStatus;
  bool get _saving => _pendingStatus != null;
  bool _failed = false;
  bool _loading = false;
  bool _detailFailed = false;
  bool _expanded = false;

  AnimeService get _service => widget.service;
  AnimeDetailPort? get _port => _subject.bangumiId == null ? null : _service.ports.detail;
  bool get _allowImages => _service.ports.detail?.browseAllowed == true;

  @override
  void initState() {
    super.initState();
    _scroll.addListener(_onScroll);
    unawaited(_readFollow());
    if (_port != null) unawaited(_refresh(refresh: false));
  }

  @override
  void dispose() {
    _scroll.dispose();
    _collapsed.dispose();
    _heroExtent.dispose();
    super.dispose();
  }

  void _onScroll() {
    if (_scroll.hasClients) _collapsed.value = _scroll.offset >= _titleBottom;
  }

  Future<void> _refresh({bool refresh = true}) async {
    final port = _port;
    if (port == null || _loading) return;
    setState(() {
      _loading = true;
      _detailFailed = false;
    });
    try {
      final service = _service;
      final generation = service.dataGeneration;
      final data = await port.fetchSubjectDetail(_subject.bangumiId!, refresh: refresh);
      if (data.subjectId != _subject.subjectId || data.bangumiId != _subject.bangumiId) {
        throw const FormatException('番剧编号不一致');
      }
      if (mounted) setState(() => _subject = data);
      // 路由刚退回也要让追番和历史从库中取得已补齐的标题与封面。
      if (!await service.refreshHydratedSubjects(generation, subjectId: data.subjectId) && mounted) {
        showCampusToast(context, '资料已读取，请刷新本机列表');
      }
    } catch (error, stack) {
      campusLog('[Anime] action=subject_detail errorType=${error.runtimeType}\n$stack');
      if (mounted) setState(() => _detailFailed = true);
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  Future<void> _readFollow() async {
    if (_saving || _reading) return;
    setState(() {
      _reading = true;
      _failed = false;
    });
    try {
      final record = await _service.workspace.loadFollow(_subject.subjectId);
      if (mounted) setState(() => _record = record);
    } catch (error, stack) {
      campusLog('[Anime] action=subject_follow errorType=${error.runtimeType}\n$stack');
      if (mounted) setState(() => _failed = true);
    } finally {
      if (mounted) setState(() => _reading = false);
    }
  }

  Future<void> _save(AnimeFollowRecord? record) async {
    if (_reading || _saving || _failed) return;
    setState(() => _pendingStatus = record?.status ?? AnimeFollowStatus.none);
    final ok = record == null
        ? await _service.deleteFollow(_subject.subjectId)
        : await _service.saveFollow(record.copyWith(subject: _subject));
    if (!mounted) return;
    setState(() {
      if (ok) _record = record;
      _pendingStatus = null;
    });
    if (!ok) {
      showCampusToast(context, '追番可能未更新，请核对');
      await _readFollow();
    } else {
      showCampusToast(context, record == null ? '已取消追番' : '已保存至${record.status.label}');
    }
  }

  Future<void> _menu(BuildContext anchor) async {
    final remove = await showCampusMenu<bool>(
      anchor,
      items: const [
        CampusMenuItem(value: true, label: '取消追番', icon: CampusIcons.delete, destructive: true),
      ],
    );
    if (!mounted || remove != true) return;
    final confirmed = await showCampusConfirm(
      context,
      title: '取消追番？',
      message: '「${_subject.displayTitle}」的个人评价和标签也会移除，保留观看历史。',
      action: '取消追番',
      destructive: true,
    );
    if (confirmed && mounted) await _save(null);
  }

  Future<void> _edit() async {
    final result = await editAnimeFollow(context, _record!);
    if (mounted && result != null) await _save(result);
  }

  Future<void> _search(String tag) async {
    final service = _service;
    await service.pushPage<void>(context, CampusPageRoute(builder: (_) => AnimeSearchPage(
      service: service,
      initialQuery: 'tag:$tag',
      literalTag: tag.contains(RegExp(r'[\s,:]')) ? tag : null,
      onOpen: (context, subject) => openCollectionSubject(context, service, subject),
    )));
    if (mounted) await _readFollow();
  }

  Widget _header(BuildContext context, double width) {
    final subject = _subject;
    final palette = CampusPalette.of(context);
    final text = Theme.of(context).textTheme;
    final meta = [
      if (subject.airDate case final day?) formatCampusDate(campusInstant(day)),
      if (subject.totalEpisodes > 0) '共 ${subject.totalEpisodes} 集',
    ];
    final pop = [
      if (subject.ratingScore > 0) '${subject.ratingScore.toStringAsFixed(1)} 分',
      if (subject.rank > 0) '#${subject.rank}',
    ];
    return Material(
      type: MaterialType.transparency,
      key: _heading,
      child: Padding(
        padding: const EdgeInsets.all(CampusGap.large),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          spacing: CampusGap.large,
          children: [
            AnimeCollectionCover(subject: subject, width: width, allowImages: _allowImages, large: true),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                spacing: CampusGap.small,
                children: [
                  Text(subject.displayTitle, key: _title, style: text.titleLarge?.copyWith(color: palette.onSurface)),
                  if (subject.title != subject.displayTitle && subject.title.isNotEmpty)
                    Text(subject.title, style: text.bodyMedium?.copyWith(color: palette.onSurfaceVariant)),
                  if (meta.isNotEmpty)
                    DotSeparatedText(meta.join(' · '), style: text.bodyMedium?.copyWith(color: palette.onSurfaceVariant)),
                  if (pop.isNotEmpty)
                    Row(spacing: CampusGap.tight, children: [
                      CampusIcon(CampusIcons.favorite, color: palette.primary, size: 18),
                      Expanded(child: DotSeparatedText(pop.join(' · '), style: text.titleMedium)),
                    ]),
                  FilledButton.icon(
                    style: campusProminent,
                    onPressed: () => showAnimeSourceSheet(context, service: _service, subject: subject),
                    icon: const CampusIcon(CampusIcons.episodes),
                    label: const Text('搜源选集'),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _actions() {
    if (_failed) return CampusLoadError(message: '读取追番失败', onRetry: _readFollow);
    final current = _record;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        SingleChildScrollView(
          padding: const EdgeInsets.symmetric(horizontal: CampusGap.large),
          scrollDirection: Axis.horizontal,
          child: Row(
            spacing: CampusGap.small,
            children: [
              for (final entry in animeFollowIcons.entries)
                CampusGlassChip(
                  label: entry.key.label,
                  leading: _pendingStatus == entry.key || (_reading && entry.key == animeFollowIcons.keys.first)
                      ? CampusProgressRing(size: 20, child: CampusIcon(entry.value, size: 12))
                      : CampusIcon(entry.value, size: 16),
                  selected: current?.status == entry.key,
                  onSelected: _reading || _saving ? null : (selected) {
                    if (!selected) return;
                    final now = DateTime.now().toUtc();
                    unawaited(_save(current?.copyWith(status: entry.key, updatedAt: now) ??
                        AnimeFollowRecord(subjectId: _subject.subjectId, status: entry.key, updatedAt: now)));
                  },
                ),
            ],
          ),
        ),
        if (current != null)
          Align(
            alignment: Alignment.centerLeft,
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: CampusGap.large),
              child: TextButton.icon(
                onPressed: _saving || _reading ? null : _edit,
                icon: const CampusIcon(CampusIcons.edit),
                label: Text(current.score == 0 ? '我的评价' : '我的评价 ${current.score} 分'),
              ),
            ),
          ),
      ],
    );
  }

  Widget _overview(BuildContext context) {
    final style = Theme.of(context).textTheme.bodyLarge;
    final summary = _subject.summary.trim();
    final tags = _subject.tags;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      spacing: CampusGap.medium,
      children: [
        if (_detailFailed) CampusLoadError(message: '详情加载失败，已保留现有资料', onRetry: _refresh),
        if (summary.isNotEmpty || tags.isNotEmpty)
          CampusSurface(
            child: LayoutBuilder(builder: (context, constraints) {
              final painter = campusTextPainter(context, summary, style: style, maxLines: 4, maxWidth: constraints.maxWidth);
              final canExpand = painter.didExceedMaxLines;
              painter.dispose();
              return Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                spacing: CampusGap.small,
                children: [
                  if (summary.isNotEmpty)
                    Text(summary, style: style, maxLines: _expanded ? null : 4, overflow: _expanded ? null : TextOverflow.ellipsis),
                  if (canExpand)
                    TextButton.icon(
                      icon: CampusIcon(_expanded ? CampusIcons.collapse : CampusIcons.expand),
                      label: Text(_expanded ? '收起简介' : '展开简介'),
                      onPressed: () => setState(() => _expanded = !_expanded),
                    ),
                  if (tags.isNotEmpty)
                    Wrap(
                      spacing: CampusGap.small,
                      runSpacing: CampusGap.small,
                      children: [
                        for (final tag in tags)
                          FilledButton.icon(
                            icon: const CampusIcon(CampusIcons.search, size: 16),
                            onPressed: () => _search(tag),
                            label: Text(tag),
                          ),
                      ],
                    ),
                ],
              );
            }),
          ),
        if (_subject.votesCount.isNotEmpty) AnimeRatingChart(subject: _subject),
        if (summary.isEmpty && tags.isEmpty && _subject.votesCount.isEmpty && !_loading && !_detailFailed)
          const Center(child: Text('暂无番剧资料')),
      ],
    );
  }

  @override
  Widget build(BuildContext context) => AnimePosterScope(
    detail: _service.ports.detail,
    child: Builder(builder: _content),
  );

  Widget _content(BuildContext context) {
    final top = MediaQuery.paddingOf(context).top + kToolbarHeight;
    final width = math.min(150.0, MediaQuery.sizeOf(context).width * .31);
    final cover = AnimePosterImage.cover(_allowImages ? _subject : null, large: true);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      final header = _heading.currentContext?.findRenderObject() as RenderBox?;
      final title = _title.currentContext?.findRenderObject() as RenderBox?;
      if (header != null && title != null) {
        _heroExtent.value = top + header.size.height;
        _titleBottom = title.localToGlobal(Offset(0, title.size.height), ancestor: header).dy;
        _onScroll();
      }
    });
    return Scaffold(
      extendBodyBehindAppBar: true,
      appBar: AppBar(
        leading: IconButton(
          tooltip: '返回',
          icon: const CampusIcon(CampusIcons.back),
          onPressed: () => Navigator.pop(context),
        ),
        title: ValueListenableBuilder<bool>(
          valueListenable: _collapsed,
          builder: (context, visible, _) => AnimatedSwitcher(
            duration: const Duration(milliseconds: 180),
            child: visible ? Text(_subject.displayTitle, maxLines: 1, overflow: TextOverflow.ellipsis) : null,
          ),
        ),
        actions: [
          if (_port != null)
            CampusRefreshButton(label: '刷新详情', busy: _loading, onPressed: _refresh),
          if (_record != null && !_failed)
            CampusMenuButton(label: '追番操作', busy: _saving, onOpen: _saving || _reading ? null : _menu),
          const SizedBox(width: CampusGap.small),
        ],
      ),
      body: Stack(
        fit: StackFit.expand,
        children: [
          Positioned(
            top: 0,
            left: 0,
            right: 0,
            child: AnimatedBuilder(
              animation: _scroll,
              builder: (_, child) => Transform.translate(
                offset: Offset(0, _scroll.hasClients ? -math.max(0.0, _scroll.offset) : 0),
                child: child,
              ),
              child: ValueListenableBuilder<double>(
                valueListenable: _heroExtent,
                builder: (_, extent, child) => SizedBox(height: extent, child: child),
                child: CampusHeroBackdrop(
                  image: cover.url.isEmpty ? null : cover.provider(context, width, width * 1.5),
                ),
              ),
            ),
          ),
          SafeArea(
            top: false,
            bottom: false,
            child: Padding(
              padding: EdgeInsets.only(top: top),
              child: CampusScrollFade(
                fogVeil: false,
                child: Center(
                  child: ConstrainedBox(
                    constraints: const BoxConstraints(maxWidth: 720),
                    child: CustomScrollView(
                      controller: _scroll,
                      slivers: [
                        SliverToBoxAdapter(child: _header(context, width)),
                        SliverToBoxAdapter(child: _actions()),
                        AnimeDetailTabs(
                          subject: _subject,
                          port: _port,
                          canOpenManga: () => _service.mangaAvailable,
                          overview: _overview,
                          onOpen: (subject) async {
                            await openCollectionSubject(context, _service, subject);
                            if (mounted) await _readFollow();
                          },
                        ),
                        const CampusScrollTail(),
                      ],
                    ),
                  ),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}
