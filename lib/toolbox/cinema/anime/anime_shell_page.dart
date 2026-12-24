import 'dart:async';

import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';

import 'package:superxd/domain/anime_models.dart';
import 'package:superxd/domain/anime_workspace_port.dart';
import 'package:superxd/domain/campus_log.dart';
import 'package:superxd/domain/feature_flags.dart';
import 'package:superxd/domain/network_policy.dart';
import 'package:superxd/domain/share_card.dart';
import 'package:superxd/theme/animated_branches.dart';
import 'package:superxd/theme/campus_glass_button.dart';
import 'package:superxd/theme/campus_icons.dart';
import 'package:superxd/theme/campus_loading.dart';
import 'package:superxd/theme/campus_navigation_bar.dart';
import 'package:superxd/theme/campus_tokens.dart';
import 'package:superxd/theme/campus_transitions.dart';
import 'package:superxd/theme/dot_separated_text.dart';
import 'package:superxd/theme/scroll_edge_fade.dart';
import 'package:superxd/toolbox/cinema/anime/anime_detail_page.dart';
import 'package:superxd/toolbox/cinema/anime/anime_discover_view.dart';
import 'package:superxd/toolbox/cinema/anime/anime_follow_view.dart';
import 'package:superxd/toolbox/cinema/anime/anime_history_view.dart';
import 'package:superxd/toolbox/cinema/anime/anime_more_view.dart';
import 'package:superxd/toolbox/cinema/anime/anime_poster_card.dart';
import 'package:superxd/toolbox/cinema/anime/anime_search_page.dart';
import 'package:superxd/toolbox/cinema/anime/anime_service.dart';
import 'package:superxd/toolbox/cinema/anime/anime_timeline_view.dart';
import 'package:superxd/toolbox/cinema/cinema_page.dart';
import 'package:superxd/toolbox/toolbox_runtime.dart';

enum _Section { discover, timeline, follow, history, more }

class AnimeShellPage extends StatefulWidget {
  const AnimeShellPage({
    super.key,
    required this.runtime,
    this.onSwitchToNormal,
    this.invitation,
    this.active = true,
    this.onOpenPlayer,
    this.bindUi,
  }) : assert(onSwitchToNormal != null || invitation != null);

  final AnimeOpenPlayer? onOpenPlayer;
  final AnimeUiBinding? bindUi;

  final ToolboxRuntime runtime;
  final VoidCallback? onSwitchToNormal;
  final AnimeSyncPlayShare? invitation;
  final bool active;

  @override
  State<AnimeShellPage> createState() => _AnimeShellPageState();
}

class _AnimeShellPageState extends State<AnimeShellPage> {
  static const _items = [
    CampusNavItem(label: '推荐', icon: CampusIcons.compass),
    CampusNavItem(label: '时间表', icon: CampusIcons.today),
    CampusNavItem(label: '追番', icon: CampusIcons.bookmark),
    CampusNavItem(label: '历史', icon: CampusIcons.history),
    CampusNavItem(label: '更多', icon: CampusIcons.manage),
  ];

  final _search = FocusNode();
  final _visited = {_Section.discover};
  _Section _section = _Section.discover;
  AnimeService? _service;
  bool _loading = true;
  StreamSubscription<void>? _features, _externalClears;

  void _dismiss() {
    final route = ModalRoute.of(context);
    if (widget.active && route != null && route.isActive && !route.isCurrent) {
      route.navigator?.popUntil((item) => item == route || item.settings is Page || item is CampusPageRoute);
    }
    _service?.dismissPages();
  }

  @override
  void didUpdateWidget(AnimeShellPage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!widget.active) _service?.cancelPreparation();
  }

  @override
  void initState() {
    super.initState();
    _features = widget.runtime.features?.changes.listen((_) {
      if (!mounted || !widget.active || widget.runtime.features!.isOn(animeFlag)) return;
      _dismiss();
      if (widget.invitation != null) {
        final route = ModalRoute.of(context);
        if (route != null && route.isActive) route.navigator?.removeRoute(route);
      }
    });
    unawaited(_open());
  }

  Future<void> _open() async {
    final runtime = widget.runtime;
    AnimeService? service;
    try {
      final open = runtime.openAnimeGatewayWorkspace;
      if (open == null) throw StateError('动漫库未配置');
      service = AnimeService(
        workspace: await open(),
        modePrefStore: runtime.cinemaModePrefStore,
        onOpenPlayer: widget.onOpenPlayer,
        launcher: runtime.openAnimePlayer,
        bindUi: widget.bindUi ?? runtime.bindAnimeUi,
        pickImage: runtime.pickImage,
        shareCard: runtime.shareCard,
        invitation: widget.invitation,
        mangaAvailable: runtime.openMangaWorkspace != null,
        mangaEnabled: () => runtime.features?.isOn(mangaFlag) ?? mangaFlag.fallback,
      );
      if (mounted && await service.load() && mounted) {
        if (service.workspace case final AnimeWorkspaceResets resets) {
          _externalClears = resets.externalClears.listen((_) {
            if (!mounted || _service != service) return;
            _dismiss();
            unawaited(_externalClears?.cancel());
            unawaited(service!.close());
            setState(() {
              _service = null;
              _loading = true;
            });
            unawaited(_open());
          });
        }
        setState(() {
          _service = service;
          _loading = false;
        });
        return;
      }
    } catch (error, stack) {
      campusLog('[Anime] action=open errorType=${error.runtimeType}\n$stack');
    }
    // 用户在开库或载入过程中离开，仍需归还这次取得的工作区。
    await service?.close();
    if (mounted) setState(() => _loading = false);
  }

  @override
  void dispose() {
    unawaited(_features?.cancel());
    unawaited(_externalClears?.cancel());
    unawaited(_service?.close());
    _search.dispose();
    super.dispose();
  }

  void _select(_Section section) {
    if (section == _section) return;
    _service?.cancelPreparation();
    FocusScope.of(context).unfocus();
    setState(() {
      _section = section;
      _visited.add(section);
    });
  }

  void _searchFollows() {
    _select(_Section.follow);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && widget.active && _section == _Section.follow) _search.requestFocus();
    });
  }

  Future<void> _showWatching() async {
    _select(_Section.follow);
    if (!await _service!.showWatching() && mounted && _section == _Section.follow) {
      showCampusToast(context, '读取在看列表失败');
    }
  }

  Widget _panel(_Section section, AnimeService service) {
    if (!_visited.contains(section)) return const SizedBox.shrink();
    // 切换目录模式或镜像后丢弃旧来源的分页偏移；隐藏栏等重新显示后再取数据。
    final settings = service.settings;
    final catalogKey = ValueKey((service.dataGeneration, settings.bangumiHostMode, settings.bangumiMirror));
    // 只暂停隐藏栏的内容。让 AnimatedBranches 正常收尾并释放全局交互标记。
    return TickerMode(
      enabled: widget.active,
      child: ExcludeFocus(
        excluding: section != _section,
        child: AnimePosterScope(
          key: ObjectKey(service.ports),
          detail: service.ports.detail,
          automatic: service.ports.browse,
          active: widget.active && section == _section,
          child: switch (section) {
            _Section.discover => AnimeDiscoverView(
              key: catalogKey,
              service: service,
              active: widget.active && section == _section,
              onShowWatching: _showWatching,
            ),
            _Section.timeline => AnimeTimelineView(
              key: catalogKey,
              service: service,
              active: widget.active && section == _section,
              onShowWatching: _showWatching,
            ),
            _Section.follow => AnimeFollowView(service: service, searchFocusNode: _search),
            _Section.history => AnimeHistoryView(service: service),
            _Section.more => AnimeMoreView(service: service),
          },
        ),
      ),
    );
  }

  Widget _body(BuildContext context, AnimeService service, bool keyboard, double reserved) {
    final changes = Listenable.merge([
      service,
      if (widget.runtime.network case final Listenable network) network,
    ]);
    if (widget.invitation case final invitation?) {
      return ListenableBuilder(
        listenable: changes,
        builder: (context, _) => CampusScrollFade(child: _invitation(context, service, invitation)),
      );
    }
    final media = MediaQuery.of(context);
    return Stack(
      children: [
        Positioned.fill(
          child: MediaQuery(
            data: keyboard ? media : media.copyWith(
              padding: media.padding.copyWith(bottom: reserved),
              viewPadding: media.viewPadding.copyWith(bottom: reserved),
            ),
            child: ListenableBuilder(
              listenable: changes,
              builder: (context, _) => AnimatedBranches(
                index: _section.index,
                children: [for (final section in _Section.values) _panel(section, service)],
              ),
            ),
          ),
        ),
        CampusFloatingBar(
          count: _items.length,
          keyboard: keyboard || !widget.active,
          child: CampusNavigationBar(
            items: _items,
            selected: _section.index,
            onSelected: (index) => _select(_Section.values[index]),
          ),
        ),
      ],
    );
  }

  // 收到邀请只展示本机信息。由用户选择同名番剧和分集，房间连接还需单独确认。
  Widget _invitation(BuildContext context, AnimeService service, AnimeSyncPlayShare card) {
    final allowed = widget.runtime.network?.allows(NetworkService.animeSync) ?? true;
    return ListView(
      padding: campusScrollPadding(context, const EdgeInsets.all(CampusGap.large)),
      children: [
        Text(card.title, style: Theme.of(context).textTheme.titleLarge),
        const SizedBox(height: CampusGap.small),
        DotSeparatedText('${card.episodeLabel} · ${card.episodeId}'),
        Text('房间「${card.room}」'),
        Text(card.endpoint.toString()),
        const SizedBox(height: CampusGap.large),
        if (!allowed)
          const Text('仅本机模式下无法加入房间')
        else ...[
          const Text('选择对应番剧和分集后，请核对服务器再加入。'),
          const SizedBox(height: CampusGap.medium),
          if (!service.settings.incognito)
            for (final row in service.history)
              if (row.episodeId == card.episodeId && row.subject != null && card.matchesSubject(row.subject!))
                ListTile(
                  leading: const CampusIcon(CampusIcons.history),
                  title: Text(row.subject!.displayTitle),
                  subtitle: DotSeparatedText('${row.subjectId} · ${row.episodeTitle}'),
                  onTap: () => service.resume(context, row),
                ),
          FilledButton.icon(
            icon: const CampusIcon(CampusIcons.search),
            label: const Text('搜索番剧'),
            onPressed: () => service.pushPage(context, CampusPageRoute<void>(
              builder: (_) => AnimeSearchPage(
                service: service,
                initialQuery: card.title,
                literalTitle: true,
                onOpen: (context, subject) {
                  if (card.matchesSubject(subject)) {
                    unawaited(openCollectionSubject(context, service, subject));
                  } else {
                    showCampusToast(context, '番剧名与邀请不符');
                  }
                },
              ),
            )),
          ),
        ],
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    final service = _service;
    // Scaffold 会消去 body 的键盘高度，浮栏位置与内容留白须使用外层视口。
    final keyboard = MediaQuery.viewInsetsOf(context).bottom > 0;
    final reserved = CampusFloatingBar.reservedOf(context);
    return Scaffold(
      appBar: widget.invitation != null ? AppBar(title: const Text('一起看邀请')) : AppBar(
        leading: IconButton(
          tooltip: '返回',
          onPressed: () => context.canPop() ? context.pop() : Navigator.pop(context),
          icon: const CampusIcon(CampusIcons.back),
        ),
        title: CinemaModeTitle(
          mode: CinemaMode.anime,
          onSwitch: widget.onSwitchToNormal,
          child: const Text('动漫模式'),
        ),
        actions: [
          CampusGlassCircleButton(
            label: '切回普通模式',
            size: 44,
            onPressed: widget.onSwitchToNormal,
            icon: const CampusIcon(CampusIcons.video),
          ),
          CampusGlassCircleButton(
            label: '搜索追番',
            size: 44,
            onPressed: service == null ? null : _searchFollows,
            icon: const CampusIcon(CampusIcons.search),
          ),
        ],
      ),
      body: SafeArea(
        bottom: false,
        child: service != null
            ? Builder(builder: (context) => _body(context, service, keyboard, reserved))
            : _loading
            ? TickerMode(enabled: widget.active, child: const Center(child: CampusLoading(label: '正在打开动漫库')))
            : CampusLoadError(
                message: '无法打开动漫库',
                onRetry: () {
                  setState(() => _loading = true);
                  unawaited(_open());
                },
              ),
      ),
    );
  }
}
