import 'dart:async';

import 'package:flutter/material.dart';

import 'package:superxd/domain/anime_models.dart';
import 'package:superxd/domain/campus_clock.dart';
import 'package:superxd/domain/campus_log.dart';
import 'package:superxd/theme/campus_glass_controls.dart';
import 'package:superxd/theme/campus_glass_menu.dart';
import 'package:superxd/theme/campus_icons.dart';
import 'package:superxd/theme/campus_loading.dart';
import 'package:superxd/theme/campus_motion.dart';
import 'package:superxd/theme/campus_palette.dart';
import 'package:superxd/theme/campus_surface.dart';
import 'package:superxd/theme/campus_tokens.dart';
import 'package:superxd/theme/campus_transitions.dart';
import 'package:superxd/theme/dot_separated_text.dart';
import 'package:superxd/theme/scroll_edge_fade.dart';
import 'package:superxd/toolbox/cinema/anime/anime_character_sheet.dart';
import 'package:superxd/toolbox/cinema/anime/anime_detail_port.dart';
import 'package:superxd/toolbox/cinema/anime/anime_detail_related.dart';
import 'package:superxd/toolbox/cinema/anime/anime_downloads_port.dart';
import 'package:superxd/toolbox/cinema/anime/anime_poster_card.dart';
import 'package:superxd/toolbox/cinema/anime/anime_section_host.dart';
import 'package:superxd/toolbox/cinema/anime/anime_service.dart';
import 'package:superxd/toolbox/cinema/anime/anime_source_sheet.dart';
import 'package:superxd/toolbox/cinema/anime/anime_ui_kit.dart';

void _log(String action, Object error, StackTrace stack) =>
    campusLog('[Anime] action=$action errorType=${error.runtimeType}\n$stack');

class AnimeDetailTabs extends StatefulWidget {
  const AnimeDetailTabs({
    super.key,
    required this.service,
    required this.subject,
    required this.port,
    required this.overview,
    required this.onOpen,
    required this.controller,
    required this.initialTab,
    required this.onPageChanged,
    this.animatingTo,
    this.onRepositioned,
  });

  final AnimeService service;
  final AnimeSubject subject;
  final AnimeDetailPort? port;
  final WidgetBuilder overview;
  final ValueChanged<AnimeSubject> onOpen;
  final PageController controller;
  final AnimeDetailTab initialTab;
  final ValueChanged<int> onPageChanged;
  final int? Function()? animatingTo;
  final VoidCallback? onRepositioned;

  @override
  State<AnimeDetailTabs> createState() => _AnimeDetailTabsState();
}

class _AnimeDetailTabsState extends State<AnimeDetailTabs> {
  // 拖动露出相邻页时先不发请求。真正选中过的页分别保留自己的分页、错误和滚动位置。
  late int _active = widget.initialTab.index;
  late final _visited = {_active};

  double? _width;

  void _activate(int index) {
    setState(() {
      _visited.add(index);
      _active = index;
    });
    widget.onPageChanged(index);
  }

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, constraints) {
      final width = constraints.maxWidth;
      if (_width != null && _width != width) {
        // animateToPage 仍在追旧像素终点。等新视口完成布局，再按选中的页码取消动画并对齐。
        final target = widget.animatingTo?.call() ?? _active;
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (!mounted || _width != width || !widget.controller.hasClients) return;
          if (widget.animatingTo?.call() == null && widget.controller.page == target) return;
          widget.controller.jumpToPage(target);
          if (_active != target) _activate(target);
          widget.onRepositioned?.call();
        });
      }
      _width = width;
      return _pages();
    },
  );

  Widget _pages() => CampusSlideScope(
    listenable: widget.controller,
    child: PageView.builder(
      controller: widget.controller,
      itemCount: AnimeDetailTab.values.length,
      onPageChanged: (index) {
        final target = widget.animatingTo?.call();
        if (target != null && index != target) return;
        _activate(index);
      },
      itemBuilder: (context, index) => ClipRect(
        key: ValueKey((widget.subject.subjectId, index)),
        child: _visited.contains(index)
            ? _DetailPane(tabs: widget, tab: AnimeDetailTab.values[index], active: index == _active)
            : _preview(context),
      ),
    ),
  );

  // 翻页经过的时间可能短于加载骨架的延迟，直接画静态占位，不接入当前页的滚动控制器。
  Widget _preview(BuildContext context) => AnimeContent(
    width: AnimeWidth.list,
    child: CustomScrollView(
      primary: false,
      physics: const NeverScrollableScrollPhysics(),
      slivers: [
        SliverOverlapInjector(handle: NestedScrollView.sliverOverlapAbsorberHandleFor(context)),
        SliverPadding(
          padding: const EdgeInsets.all(CampusGap.large),
          sliver: SliverList.separated(
            itemCount: 6,
            itemBuilder: (_, _) => const CampusSkeletonBox(height: 72),
            separatorBuilder: (_, _) => const SizedBox(height: CampusGap.medium),
          ),
        ),
      ],
    ),
  );
}

// NestedScrollView 把纵向拖动分给所有接入的内层列表。保活的非当前页仅保留
// 原来的位置，不跟着活动页滚。切回时仍由同一个 NestedScrollView 协调手势。
class _InactivePaneController extends ScrollController {
  _InactivePaneController(this.nested);

  final ScrollController nested;
  @override
  ScrollPosition createScrollPosition(ScrollPhysics physics, ScrollContext context, ScrollPosition? oldPosition) =>
      nested.createScrollPosition(physics, context, oldPosition);
}

class _DetailPane extends StatefulWidget {
  const _DetailPane({required this.tabs, required this.tab, required this.active});

  final bool active;

  final AnimeDetailTabs tabs;
  final AnimeDetailTab tab;

  @override
  State<_DetailPane> createState() => _DetailPaneState();
}

class _DetailPaneState extends State<_DetailPane> with AutomaticKeepAliveClientMixin {
  static const _limit = 20;
  _InactivePaneController? _inactive;

  @override
  void dispose() {
    _inactive?.dispose();
    super.dispose();
  }

  final _comments = <AnimeDetailComment>[];
  bool _more = true, _loading = false, _failed = false;
  List<AnimeCharacterProfile> _cast = const [];
  final _staff = <String, List<AnimePerson>>{};
  String? _position;
  AnimeSeries? _series;

  @override
  bool get wantKeepAlive => true;

  @override
  void initState() {
    super.initState();
    unawaited(_load());
  }

  Future<void> _load() async {
    final port = widget.tabs.port;
    final subject = widget.tabs.subject;
    final id = subject.bangumiId;
    if (id == null || port == null || !port.browseAllowed || _loading) return;
    if (widget.tab == AnimeDetailTab.overview || widget.tab == AnimeDetailTab.episodes) return;
    setState(() {
      _loading = true;
      _failed = false;
    });
    try {
      switch (widget.tab) {
        case AnimeDetailTab.overview || AnimeDetailTab.episodes:
          return;
        case AnimeDetailTab.reviews:
          final next = await port.fetchSubjectComments(id, limit: _limit, offset: _comments.length);
          _comments.addAll(next);
          _more = next.length >= _limit;
        case AnimeDetailTab.characters:
          _cast = await port.fetchSubjectCharacters(id);
        case AnimeDetailTab.relations:
          _series = await port.fetchRelationGraph(id, root: subject);
        case AnimeDetailTab.staff:
          final staff = await port.fetchSubjectStaff(id);
          for (final person in staff) {
            final roles = person.positions.where((role) => role.isNotEmpty).toSet();
            if (roles.isEmpty) roles.add('其他');
            for (final role in roles) {
              (_staff[role] ??= []).add(person);
            }
          }
      }
    } catch (error, stack) {
      final section = widget.tab == AnimeDetailTab.reviews ? 'comments' : widget.tab.name;
      _log('detail_$section', error, stack);
      _failed = true;
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  Widget _characters(AnimeDetailPort port) {
    if (_cast.isEmpty) return _message('暂无角色资料', CampusIcons.account);
    final text = Theme.of(context).textTheme;
    final meta = text.bodyMedium?.copyWith(color: CampusPalette.of(context).onSurfaceVariant);
    return SliverLayoutBuilder(
      builder: (context, constraints) {
        final count = constraints.crossAxisExtent + 2 * CampusGap.large >= 600 ? 3 : 2;
        return SliverList.separated(
          itemCount: (_cast.length / count).ceil(),
          separatorBuilder: (_, _) => const SizedBox(height: CampusGap.medium),
          itemBuilder: (context, row) => Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            spacing: CampusGap.medium,
            children: List.generate(count, (column) {
              final index = row * count + column;
              if (index >= _cast.length) return const Spacer();
              final person = _cast[index];
              return Expanded(
                child: CampusSurface(
                  padding: const EdgeInsets.all(CampusGap.medium),
                  onTap: () => widget.tabs.service.pushSheet<void>(
                    context,
                    (_) => AnimeCharacterSheet(service: widget.tabs.service, port: port, character: person),
                  ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    spacing: CampusGap.tight,
                    children: [
                      Align(
                        alignment: AlignmentDirectional.centerStart,
                        child: AnimePortrait(url: person.image, size: 56, radius: CampusGap.medium),
                      ),
                      Text(person.name, style: text.titleMedium),
                      if (person.relation.isNotEmpty) Text(person.relation, style: meta),
                      if (person.actors.isNotEmpty)
                        DotSeparatedText('配音 · ${person.actors.map((actor) => actor.name).join('、')}', style: meta),
                    ],
                  ),
                ),
              );
            }),
          ),
        );
      },
    );
  }

  Future<void> _filter(BuildContext anchor) async {
    final selected = await showCampusMenu<String>(
      anchor,
      selected: _position ?? '',
      items: [
        const CampusMenuItem(value: '', label: '全部岗位', icon: CampusIcons.switchAccount),
        for (final role in _staff.keys) CampusMenuItem(value: role, label: role, icon: CampusIcons.account),
      ],
    );
    if (mounted && selected != null) setState(() => _position = selected.isEmpty ? null : selected);
  }

  Widget _people() {
    if (_staff.isEmpty) return _message('暂无制作人员', CampusIcons.switchAccount);
    final text = Theme.of(context).textTheme;
    return SliverMainAxisGroup(
      slivers: [
        if (_staff.length > 1)
          SliverToBoxAdapter(
            child: Align(
              alignment: AlignmentDirectional.centerStart,
              child: Builder(
                builder: (anchor) => FilledButton.tonalIcon(
                  onPressed: () => _filter(anchor),
                  icon: const CampusIcon(CampusIcons.filter),
                  label: Text(_position ?? '全部岗位'),
                ),
              ),
            ),
          ),
        for (final group in _staff.entries.where((group) => _position == null || _position == group.key)) ...[
          SliverToBoxAdapter(
            child: Padding(
              padding: const EdgeInsets.only(top: CampusGap.large, bottom: CampusGap.small),
              child: Text(group.key, style: text.titleMedium),
            ),
          ),
          CampusSliverCard(
            sliver: SliverList.builder(
              itemCount: group.value.length,
              itemBuilder: (_, i) {
                final person = group.value[i];
                return Padding(
                  padding: const EdgeInsets.all(CampusGap.medium),
                  child: Row(
                    spacing: CampusGap.medium,
                    children: [
                      AnimePortrait(url: person.image, size: 48, radius: CampusGap.medium),
                      Expanded(child: Text(person.name, style: text.bodyLarge)),
                    ],
                  ),
                );
              },
            ),
          ),
        ],
      ],
    );
  }

  Widget _body(BuildContext context) {
    final tabs = widget.tabs;
    if (widget.tab == AnimeDetailTab.overview) return SliverToBoxAdapter(child: tabs.overview(context));
    if (tabs.subject.bangumiId == null) return _message('本机番剧暂无 Bangumi 资料');
    final port = tabs.port;
    if (port == null) return _message('当前工作区暂时无法读取资料');
    if (!port.browseAllowed) return _message('联网设置已关闭动漫浏览', CampusIcons.cloudOff);
    if (widget.tab == AnimeDetailTab.episodes) {
      return AnimeDetailEpisodes(service: tabs.service, subject: tabs.subject, port: port);
    }
    if (widget.tab == AnimeDetailTab.reviews) {
      if (_comments.isEmpty && !_more) return _message('暂无吐槽', CampusIcons.messages);
      return SliverMainAxisGroup(
        slivers: [
          SliverList.separated(
            itemCount: _comments.length,
            itemBuilder: (_, i) => AnimeCommentCard(comment: _comments[i]),
            separatorBuilder: (_, _) => const SizedBox(height: CampusGap.medium),
          ),
          if (_more) _footer('吐槽', _loading, _failed, _load),
        ],
      );
    }
    if (_failed || _loading) {
      return _footer(
        switch (widget.tab) {
          AnimeDetailTab.characters => '角色',
          AnimeDetailTab.staff => '制作人员',
          _ => '关联',
        },
        _loading,
        _failed,
        _load,
      );
    }
    return switch (widget.tab) {
      AnimeDetailTab.characters => _characters(port),
      AnimeDetailTab.relations =>
        _series == null
            ? _footer('关联', false, true, _load)
            : AnimeRelatedSliver(service: tabs.service, subject: tabs.subject, series: _series!, onOpen: tabs.onOpen),
      AnimeDetailTab.staff => _people(),
      _ => const SliverToBoxAdapter(),
    };
  }

  @override
  Widget build(BuildContext context) {
    super.build(context);
    // 切换 primary 会让 ScrollView 插拔一层 PrimaryScrollController.none，卸载分集分页。
    // 保持视口层级不变，只切换接收嵌套滚动的控制器。
    final nested = PrimaryScrollController.of(context);
    return AnimeContent(
      width: AnimeWidth.list,
      child: PrimaryScrollController(
        controller: widget.active ? nested : (_inactive ??= _InactivePaneController(nested)),
        child: CustomScrollView(
          key: PageStorageKey((widget.tabs.subject.subjectId, widget.tab)),
          primary: true,
          slivers: [
            SliverOverlapInjector(handle: NestedScrollView.sliverOverlapAbsorberHandleFor(context)),
            SliverPadding(
              padding: campusScrollPadding(
                context,
                const EdgeInsets.fromLTRB(CampusGap.large, CampusGap.large, CampusGap.large, 52 + CampusGap.section),
              ),
              sliver: _body(context),
            ),
          ],
        ),
      ),
    );
  }
}

Widget _message(String label, [IconData icon = CampusIcons.info]) => SliverToBoxAdapter(
  child: CampusActivityEmpty(title: label, icon: icon),
);

Widget _footer(String section, bool loading, bool failed, VoidCallback load) => SliverToBoxAdapter(
  child: Padding(
    padding: const EdgeInsets.symmetric(vertical: CampusGap.medium),
    child: loading
        ? const Center(child: CampusLoader())
        : failed
        ? CampusLoadError(message: '$section加载失败', onRetry: load)
        : Center(
            child: TextButton.icon(
              onPressed: load,
              icon: const CampusIcon(CampusIcons.expand),
              label: Text('加载更多$section'),
            ),
          ),
  ),
);

/// 详情和播放器共用单集评论，真实编号改变时丢弃旧列表和防剧透开关。
class AnimePlayerCommentsPanel extends StatelessWidget {
  const AnimePlayerCommentsPanel({
    super.key,
    required this.service,
    required this.episode,
    required this.completed,
  });

  final AnimeService? service;
  final AnimeEpisode episode;
  final bool completed;

  @override
  Widget build(BuildContext context) {
    final id = episode.bangumiEpisodeId;
    final port = service?.ports.detail;
    if (id == null || id <= 0 || port == null) {
      return const CampusActivityEmpty(title: '这一集没有对应的讨论', icon: CampusIcons.messages);
    }
    if (!port.browseAllowed) return const CampusActivityEmpty(title: '联网设置已关闭动漫浏览', icon: CampusIcons.cloudOff);
    return AnimePosterScope(
      detail: port,
      child: _EpisodeComments(
        key: ValueKey((port, service!.dataGeneration, id)),
        port: port,
        id: id,
        completed: completed,
      ),
    );
  }
}

class _EpisodeComments extends StatefulWidget {
  const _EpisodeComments({
    super.key,
    required this.port,
    required this.id,
    required this.completed,
  });

  final AnimeDetailPort port;
  final int id;
  final bool completed;

  @override
  State<_EpisodeComments> createState() => _EpisodeCommentsState();
}

class _EpisodeCommentsState extends State<_EpisodeComments> {
  bool? _collapsed;

  @override
  Widget build(BuildContext context) {
    final collapsed = _collapsed ?? !widget.completed;
    return CustomScrollView(
      primary: false,
      slivers: [
        SliverToBoxAdapter(
          child: CampusSwitchTile(
            leading: const CampusIcon(CampusIcons.eyeClosed),
            title: const Text('先折叠内容'),
            subtitle: collapsed ? const Text('评论可能剧透') : null,
            value: collapsed,
            onChanged: (value) => setState(() => _collapsed = value),
          ),
        ),
        SliverPadding(
          padding: campusScrollPadding(context, const EdgeInsets.all(CampusGap.large)),
          sliver: AnimeCommentsSliver(
            action: 'episode_comments',
            collapsed: collapsed,
            load: () {
              if (!widget.port.browseAllowed) throw StateError('联网设置已关闭动漫浏览');
              return widget.port.fetchEpisodeComments(widget.id);
            },
          ),
        ),
      ],
    );
  }
}

class AnimeEpisodeThreadSheet extends StatelessWidget {
  const AnimeEpisodeThreadSheet({super.key, required this.service, required this.episode, required this.completed});

  final AnimeService service;
  final AnimeEpisode episode;
  final bool completed;

  @override
  Widget build(BuildContext context) => CampusSheetPanel(
    child: Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: CampusGap.large),
          child: Row(
            children: [
              Expanded(child: Text('分集评论', style: Theme.of(context).textTheme.titleLarge)),
              IconButton(
                tooltip: '关闭',
                onPressed: () => Navigator.maybePop(context),
                icon: const CampusIcon(CampusIcons.close),
              ),
            ],
          ),
        ),
        Flexible(
          child: AnimePlayerCommentsPanel(
            service: service,
            episode: episode,
            completed: completed,
          ),
        ),
      ],
    ),
  );
}

enum _EpisodeAction { switchSource, mark, unmark, download, comments }

String _number(double number) => number == number.truncate() ? number.toInt().toString() : number.toString();

String _group(AnimeEpisodeKind kind) => switch (kind) {
  AnimeEpisodeKind.main => '正片',
  AnimeEpisodeKind.sp => '特别篇',
  AnimeEpisodeKind.ova => 'OVA',
  AnimeEpisodeKind.movie => '剧场版',
  AnimeEpisodeKind.recap => '总集篇',
  AnimeEpisodeKind.pv => '预告',
  AnimeEpisodeKind.op || AnimeEpisodeKind.ed => 'OP / ED',
  AnimeEpisodeKind.mad => 'MAD',
  AnimeEpisodeKind.other => '其他',
};

String _title(AnimeEpisode episode) {
  if (episode.titleCn.isNotEmpty) return episode.titleCn;
  if (episode.title.isNotEmpty) return episode.title;
  return switch (episode.kind) {
    AnimeEpisodeKind.op => 'OP',
    AnimeEpisodeKind.ed => 'ED',
    _ => _group(episode.kind),
  };
}

String _episodeDay(DateTime date) {
  final day = campusInstant(date);
  return '${day.month}月${day.day}日';
}

String _duration(String duration) {
  final match = RegExp(r'^(\d{1,2}):([0-5]\d):00$').firstMatch(duration);
  if (match == null) return duration;
  return '${int.parse(match[1]!) * 60 + int.parse(match[2]!)}分';
}

bool _unaired(AnimeEpisode episode) =>
    episode.airDate != null && formatCampusDate(campusInstant(episode.airDate)).compareTo(campusToday()) > 0;

/// 按原始偏移翻页。只有真实编号相同，或完整目录内类型和集号唯一，才能接到本机播放键。
class AnimeDetailEpisodes extends StatefulWidget {
  const AnimeDetailEpisodes({super.key, required this.service, required this.subject, required this.port});
  final AnimeService service;
  final AnimeSubject subject;
  final AnimeDetailPort port;

  @override
  State<AnimeDetailEpisodes> createState() => _AnimeDetailEpisodesState();
}

class _AnimeDetailEpisodesState extends State<AnimeDetailEpisodes> {
  final _catalog = <String, AnimeEpisode>{};
  final _progress = <String, AnimeWatchProgress?>{};
  Map<String, AnimeDownloadItem> _offline = {};
  List<AnimeEpisode> _episodes = const [];
  Map<int, AnimeEpisode?>? _known;
  final _assignedKeys = <String, int>{};
  int _resolveTicket = 0;
  bool _resolving = false;
  (int, int, bool) get _revision =>
      (widget.service.dataGeneration, widget.service.historyRevision, widget.service.settings.incognito);
  late (int, int, bool) _loadedRevision;

  int? _downloadFrame;
  StreamSubscription<void>? _downloads;
  int _offset = 0;
  bool _loading = false, _more = true, _failed = false, _reverse = false;
  String? _busy;

  @override
  void initState() {
    super.initState();
    _loadedRevision = _revision;
    widget.service.addListener(_historyChanged);
    unawaited(_load());
    unawaited(_listenDownloads());
  }

  @override
  void dispose() {
    widget.service.removeListener(_historyChanged);
    if (_downloadFrame case final frame?) WidgetsBinding.instance.cancelFrameCallbackWithId(frame);
    unawaited(_downloads?.cancel().catchError(_downloadError));
    super.dispose();
  }

  void _historyChanged() {
    if (_loadedRevision == _revision) return;
    _loadedRevision = _revision;
    _known = null;
    _progress.clear();
    if (_catalog.isNotEmpty) {
      unawaited(_resolveEpisodes().catchError((Object error, StackTrace stack) {
        _log('detail_episode_refresh', error, stack);
      }));
    }
  }

  void _downloadError(Object error, StackTrace stack) => _log('detail_downloads', error, stack);

  Future<void> _listenDownloads() async {
    final port = widget.service.ports.downloads;
    if (port == null) return;
    void refresh() {
      if (!mounted) return;
      final ready = <String, AnimeDownloadItem>{
        for (final row in port.downloadTasks)
          if (row.subject.subjectId == widget.subject.subjectId && row.state == AnimeDownloadState.completed)
            row.episodeId: row,
      };
      if (ready.length == _offline.length &&
          ready.entries.every((item) => item.value.taskKey == _offline[item.key]?.taskKey)) {
        return;
      }
      setState(() => _offline = ready);
    }

    try {
      await port.downloadsReady();
      if (!mounted) return;
      _downloads = port.downloadChanges.listen((_) {
        _downloadFrame ??= WidgetsBinding.instance.scheduleFrameCallback((_) {
          _downloadFrame = null;
          try {
            refresh();
          } catch (error, stack) {
            _downloadError(error, stack);
          }
        });
      }, onError: _downloadError);
      refresh();
    } catch (error, stack) {
      _log('detail_downloads', error, stack);
    }
  }

  Future<void> _load() async {
    if (_loading || !_more || !widget.port.browseAllowed) return;
    setState(() {
      _loading = true;
      _failed = false;
    });
    try {
      final page = await widget.port.fetchSubjectEpisodes(widget.subject.bangumiId!, offset: _offset);
      if (!mounted) return;
      if (page.hasMore && page.nextOffset <= _offset ||
          page.items.any((item) => item.subjectId != widget.subject.subjectId)) {
        throw const FormatException('分集目录异常');
      }
      for (final item in page.items) {
        _catalog[item.episodeId] = item;
      }
      _offset = page.nextOffset;
      _more = page.hasMore;
      await _resolveEpisodes();
    } catch (error, stack) {
      _log('detail_episodes', error, stack);
      _failed = true;
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  Future<void> _resolveEpisodes() async {
    final ticket = ++_resolveTicket;
    final revision = _revision;
    bool current() => mounted && ticket == _resolveTicket && revision == _revision;
    setState(() => _resolving = true);
    try {
      await _readEpisodes(current);
    } finally {
      if (current()) setState(() => _resolving = false);
    }
  }

  Future<void> _readEpisodes(bool Function() current) async {
    final service = widget.service;
    final subjectId = widget.subject.subjectId;
    if (_known == null) {
      final known = <int, AnimeEpisode?>{};
      _assignedKeys.clear();
      try {
        final saved = await service.workspace.listEpisodes(subjectId);
        if (!current()) return;
        for (final item in saved) {
          if (item.bangumiEpisodeId case final id? when id > 0 && item.subjectId == subjectId) {
            known.update(id, (_) => null, ifAbsent: () => item);
            _assignedKeys[item.episodeId] = id;
          }
        }
      } catch (error, stack) {
        _log('detail_episode_keys', error, stack);
      }
      if (!current()) return;
      _known = known;
    }
    final counts = <(AnimeEpisodeKind, double), int>{};
    if (!_more && _offset == _catalog.length) {
      for (final item in _catalog.values) {
        counts.update((item.kind, item.episodeNumber), (n) => n + 1, ifAbsent: () => 1);
      }
    }
    const numbered = {
      AnimeEpisodeKind.main,
      AnimeEpisodeKind.sp,
      AnimeEpisodeKind.ova,
      AnimeEpisodeKind.movie,
      AnimeEpisodeKind.pv,
    };
    final mapped = <String, String>{};
    for (final row in _catalog.values) {
      final id = row.bangumiEpisodeId;
      if (id == null || id <= 0 || !row.episodeId.startsWith('bgmep:')) continue;
      final match = _known![id];
      if (match != null && match.seasonId == row.seasonId && match.kind == row.kind) {
        mapped[row.episodeId] = match.episodeId;
      } else if (!_known!.containsKey(id) &&
          numbered.contains(row.kind) &&
          row.episodeNumber > 0 &&
          counts[(row.kind, row.episodeNumber)] == 1) {
        final key = 'ep:${row.kind.storageName}:${_number(row.episodeNumber)}';
        // 目录修正过集号时，旧键可能已经明确属于另一集。
        if (!_assignedKeys.containsKey(key)) mapped[row.episodeId] = key;
      }
    }
    final ids = {..._catalog.keys, ...mapped.values}..removeAll(_progress.keys);
    if (!service.settings.incognito && ids.isNotEmpty) {
      try {
        final rows = await service.workspace.loadTrackingProgress(subjectId, ids);
        if (!current()) return;
        for (final id in ids) {
          _progress[id] = rows[id];
        }
      } catch (error, stack) {
        _log('detail_progress', error, stack);
      }
    }
    if (!current()) return;
    // 翻到最后一页才确认了集号时，保留此前按真实编号写入的手动标记。
    _episodes = [
      for (final row in _catalog.values)
        if (mapped[row.episodeId] case final key?
            when key != row.episodeId &&
                (_progress[key] != null || _progress[row.episodeId] == null || _offline.containsKey(key)))
          AnimeEpisode.fromJson({...row.toJson(), 'episodeId': key})
        else
          row,
    ];
  }

  AnimeWatchProgress? _record(AnimeEpisode row) {
    if (widget.service.settings.incognito) return null;
    final value = _progress[row.episodeId];
    return value?.seasonId == null || value!.seasonId == row.seasonId ? value : null;
  }

  AnimeDownloadItem? _download(AnimeEpisode row) {
    final item = _offline[row.episodeId];
    final stored = item?.episode;
    if (stored == null) return item;
    if (stored.seasonId != row.seasonId || stored.subjectId != row.subjectId) return null;
    return stored.bangumiEpisodeId == null || stored.bangumiEpisodeId == row.bangumiEpisodeId ? item : null;
  }

  void _discussion(AnimeEpisode row) {
    final service = widget.service;
    final completed = _record(row)?.completed == true;
    unawaited(
      service.pushSheet<void>(
        context,
        (_) => AnimeEpisodeThreadSheet(service: service, episode: row, completed: completed),
      ),
    );
  }

  Future<void> _play(AnimeEpisode row, {_EpisodeAction? action}) async {
    if (_busy != null || _resolving || _unaired(row)) return;
    final service = widget.service;
    setState(() => _busy = row.episodeId);
    try {
      if (action == _EpisodeAction.download) {
        await showAnimeCacheSheet(context, service: service, subject: widget.subject, target: row);
        return;
      }
      if (action == _EpisodeAction.switchSource) {
        await showAnimeSourceSheet(context, service: service, subject: widget.subject, target: row);
      } else if (_download(row) case final download?) {
        await playAnimeDownload(context, service, download);
      } else if (_record(row) case final progress? when progress.sourceId.isNotEmpty && progress.lastPlayedAt != null) {
        await service.openPlayer(
          context,
          AnimePlayLaunchRequest(subject: widget.subject, sourceId: progress.sourceId, progress: progress),
        );
      } else {
        await showAnimeSourceSheet(context, service: service, subject: widget.subject, target: row);
      }
    } catch (error, stack) {
      _log('detail_episode_open', error, stack);
      if (mounted) showCampusToast(context, '暂时无法打开这一集');
    } finally {
      if (mounted) setState(() => _busy = null);
    }
  }

  Future<void> _mark(AnimeEpisode row, bool watched) async {
    if (_busy != null || _resolving || widget.service.settings.incognito) return;
    final service = widget.service;
    final generation = service.dataGeneration;
    final workspace = service.workspace;
    setState(() => _busy = row.episodeId);
    try {
      final previous = await workspace.loadProgress(row.subjectId, row.episodeId);
      if (!mounted || generation != service.dataGeneration || service.settings.incognito) return;
      if (previous?.seasonId != null && previous!.seasonId != row.seasonId) {
        throw StateError('分集所属季已变化');
      }
      // 与收藏服务标记共用独立的状态时刻。保持本机播放时间和播放轴，包括从未播放时的空值。
      final now = DateTime.now().toUtc();
      await workspace.saveProgress(
        AnimeWatchProgress(
          subject: widget.subject,
          subjectId: row.subjectId,
          episodeId: row.episodeId,
          seasonId: row.seasonId,
          episodeNumber: row.episodeNumber,
          episodeTitle: _title(row),
          sourceId: previous?.sourceId ?? '',
          sourceDigest: previous?.sourceDigest,
          sourceRef: previous?.sourceRef,
          roadKey: previous?.roadKey ?? '',
          positionMs: previous?.positionMs ?? 0,
          durationMs: previous?.durationMs ?? row.durationMs,
          cutDurationMs: previous?.cutDurationMs ?? 0,
          nextEpisode: previous?.nextEpisode,
          completed: watched,
          playbackCompleted: previous?.playbackCompleted ?? false,
          lastPlayedAt: previous?.lastPlayedAt,
          updatedAt: now,
          syncedAt: now,
        ),
      );
      service.progressSaved(generation);
      if (!mounted || generation != service.dataGeneration) return;
      final saved = await workspace.loadProgress(row.subjectId, row.episodeId);
      if (!mounted || generation != service.dataGeneration) return;
      if (saved?.completed != watched) throw StateError('分集标记未保存');
      showCampusToast(context, watched ? '已标为看过' : '已标为没看');
    } catch (error, stack) {
      _log('detail_episode_mark', error, stack);
      if (mounted) showCampusToast(context, '未能更新分集标记');
    } finally {
      if (mounted) setState(() => _busy = null);
    }
  }

  Future<void> _menu(BuildContext anchor, AnimeEpisode row) async {
    final watched = _record(row)?.completed == true;
    final actions = [
      if (!_unaired(row))
        const CampusMenuItem(value: _EpisodeAction.switchSource, label: '换番源看', icon: CampusIcons.swapDevice),
      if (!widget.service.settings.incognito)
        if (watched)
          const CampusMenuItem(value: _EpisodeAction.unmark, label: '标为没看', icon: CampusIcons.eyeClosed)
        else
          const CampusMenuItem(value: _EpisodeAction.mark, label: '标为看过', icon: CampusIcons.success),
      if (widget.service.ports.downloads != null && _download(row) == null && !_unaired(row))
        const CampusMenuItem(value: _EpisodeAction.download, label: '下载这一集', icon: CampusIcons.download),
      if ((row.bangumiEpisodeId ?? 0) > 0)
        const CampusMenuItem(value: _EpisodeAction.comments, label: '看评论', icon: CampusIcons.messages),
    ];
    if (_busy != null || actions.isEmpty) return;
    final action = await showCampusMenu(anchor, items: actions);
    if (!mounted || action == null) return;
    switch (action) {
      case _EpisodeAction.mark || _EpisodeAction.unmark:
        await _mark(row, action == _EpisodeAction.mark);
      case _EpisodeAction.switchSource || _EpisodeAction.download:
        await _play(row, action: action);
      case _EpisodeAction.comments:
        _discussion(row);
    }
  }

  Widget _row(BuildContext context, AnimeEpisode row) {
    final palette = CampusPalette.of(context);
    final text = Theme.of(context).textTheme;
    final progress = _record(row);
    final watched = progress?.completed == true;
    final continuing = progress != null && !progress.playbackCompleted && progress.positionMs > 0;
    final pending = _unaired(row);
    final downloaded = _download(row) != null;
    final meta = [
      if (row.airDate case final date?) _episodeDay(date),
      if (row.duration.isNotEmpty) _duration(row.duration),
      if (pending) '未播出',
      if (row.commentCount > 0) '${row.commentCount}条评论',
    ];
    final color = continuing
        ? palette.primary
        : watched
        ? palette.onSurfaceVariant
        : palette.onSurface;
    final hasActions = !pending || !widget.service.settings.incognito || (row.bangumiEpisodeId ?? 0) > 0;
    final more = _busy == null && !_resolving && hasActions ? () => _menu(context, row) : null;
    return Row(
      children: [
        Expanded(
          child: InkWell(
            onTap: pending || _busy != null || _resolving ? null : () => _play(row),
            onLongPress: more,
            child: Container(
              constraints: const BoxConstraints(minHeight: 72),
              padding: const EdgeInsets.all(CampusGap.small),
              child: Row(
                spacing: CampusGap.small,
                children: [
                  SizedBox(
                    width: 40,
                    child: Center(
                      child: _busy == row.episodeId
                          ? const CampusLoader(size: 20)
                          : row.episodeNumber > 0
                          ? FittedBox(
                              fit: BoxFit.scaleDown,
                              child: Text(
                                _number(row.episodeNumber),
                                style: text.titleMedium?.copyWith(
                                  color: color,
                                  fontFeatures: const [FontFeature.tabularFigures()],
                                ),
                              ),
                            )
                          : CampusIcon(CampusIcons.episodes, color: color),
                    ),
                  ),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      spacing: CampusGap.tight,
                      children: [
                        Text(
                          _title(row),
                          style: text.titleMedium?.copyWith(color: pending ? palette.onSurfaceVariant : null),
                        ),
                        if (meta.isNotEmpty || downloaded || watched)
                          Row(
                            spacing: CampusGap.tight,
                            children: [
                              if (downloaded)
                                Tooltip(
                                  message: '已下载',
                                  child: CampusIcon(CampusIcons.download, size: 16, color: palette.onSurfaceVariant),
                                ),
                              if (watched)
                                Tooltip(
                                  message: '看过',
                                  child: CampusIcon(CampusIcons.success, size: 16, color: palette.onSurfaceVariant),
                                ),
                              if (meta.isNotEmpty)
                                Expanded(
                                  child: DotSeparatedText(
                                    meta.join(' · '),
                                    style: text.bodyMedium?.copyWith(color: palette.onSurfaceVariant),
                                  ),
                                ),
                            ],
                          ),
                        if (row.summary.isNotEmpty)
                          Text(row.summary, style: text.bodyMedium, maxLines: 2, overflow: TextOverflow.ellipsis),
                        if (continuing) ...[
                          Text(
                            '看到 ${animePositionLabel(Duration(milliseconds: progress.positionMs), Duration.zero)}',
                            style: text.bodyMedium?.copyWith(fontFeatures: const [FontFeature.tabularFigures()]),
                          ),
                          if (progress.durationMs > 0)
                            AnimeProgressLine(
                              value: progress.positionMs / progress.durationMs,
                              label: '看到 ${progress.positionMs ~/ 60000} 分钟，共 ${progress.durationMs ~/ 60000} 分钟',
                            ),
                        ],
                      ],
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
        SizedBox.square(
          dimension: kMinInteractiveDimension,
          child: IconButton(
            tooltip: '分集操作',
            onPressed: more,
            icon: const CampusIcon(CampusIcons.manage),
          ),
        ),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    if (_episodes.isEmpty && !_more) return _message('暂无分集', CampusIcons.episodes);
    final groups = <String, List<AnimeEpisode>>{};
    for (final row in _episodes) {
      (groups[_group(row.kind)] ??= []).add(row);
    }
    final count = widget.subject.totalEpisodes;
    final recent = widget.service.recentHistory.where((item) => item.subjectId == widget.subject.subjectId).firstOrNull;
    return SliverMainAxisGroup(
      slivers: [
        if (_episodes.isNotEmpty)
          SliverToBoxAdapter(
            child: Row(
              children: [
                Expanded(
                  child: DotSeparatedText(
                    [
                      if (count > 0) '共 $count 集' else '已加载 ${_episodes.length} 集',
                      if (recent != null && !widget.service.settings.incognito) '看到${animeEpisodeLabel(recent)}',
                    ].join(' · '),
                  ),
                ),
                TextButton.icon(
                  onPressed: () => setState(() => _reverse = !_reverse),
                  icon: const CampusIcon(CampusIcons.arrange, size: 18),
                  label: Text(_reverse ? '正序' : '倒序'),
                ),
              ],
            ),
          ),
        for (final group in groups.entries) ...[
          if (groups.length > 1)
            SliverToBoxAdapter(
              child: Padding(
                padding: const EdgeInsets.symmetric(vertical: CampusGap.medium),
                child: Text(group.key, style: Theme.of(context).textTheme.titleMedium),
              ),
            ),
          CampusSliverCard(
            sliver: SliverList.builder(
              itemCount: group.value.length,
              itemBuilder: (context, i) {
                final row = group.value[_reverse ? group.value.length - i - 1 : i];
                return CampusCardRow(
                  key: ValueKey(row.episodeId),
                  first: i == 0,
                  last: i == group.value.length - 1,
                  child: Builder(builder: (anchor) => _row(anchor, row)),
                );
              },
            ),
          ),
        ],
        if (_more) _footer('分集', _loading, _failed, _load),
      ],
    );
  }
}
