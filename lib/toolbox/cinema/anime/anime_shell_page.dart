import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';

import 'package:superxd/domain/anime_models.dart';
import 'package:superxd/domain/anime_workspace_port.dart';
import 'package:superxd/domain/campus_clock.dart';
import 'package:superxd/domain/campus_log.dart';
import 'package:superxd/domain/feature_flags.dart';
import 'package:superxd/domain/network_policy.dart';
import 'package:superxd/domain/share_card.dart';
import 'package:superxd/theme/animated_branches.dart';
import 'package:superxd/theme/campus_icons.dart';
import 'package:superxd/theme/campus_loading.dart';
import 'package:superxd/theme/campus_navigation_bar.dart';
import 'package:superxd/theme/campus_palette.dart';
import 'package:superxd/theme/campus_tokens.dart';
import 'package:superxd/theme/campus_transitions.dart';
import 'package:superxd/theme/campus_typesetting.dart';
import 'package:superxd/theme/dot_separated_text.dart';
import 'package:superxd/theme/native_glass.dart';
import 'package:superxd/theme/scroll_edge_fade.dart';
import 'package:superxd/toolbox/cinema/anime/anime_browse_port.dart';
import 'package:superxd/toolbox/cinema/anime/anime_collection.dart';
import 'package:superxd/toolbox/cinema/anime/anime_discover_view.dart';
import 'package:superxd/toolbox/cinema/anime/anime_follow_view.dart';
import 'package:superxd/toolbox/cinema/anime/anime_history_view.dart';
import 'package:superxd/toolbox/cinema/anime/anime_more_view.dart';
import 'package:superxd/toolbox/cinema/anime/anime_poster_card.dart';
import 'package:superxd/toolbox/cinema/anime/anime_routes.dart';
import 'package:superxd/toolbox/cinema/anime/anime_section_host.dart';
import 'package:superxd/toolbox/cinema/anime/anime_service.dart';
import 'package:superxd/toolbox/cinema/anime/anime_timeline_view.dart';
import 'package:superxd/toolbox/cinema/anime/anime_ui_kit.dart';
import 'package:superxd/toolbox/toolbox_runtime.dart';

/// 再次从指标点入同一状态时，追番栏可能已经滑到其他分栏。
class _FollowTarget extends ChangeNotifier implements ValueListenable<AnimeFollowStatus?> {
  @override
  AnimeFollowStatus? value;

  void show(AnimeFollowStatus? status) {
    value = status;
    notifyListeners();
  }
}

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

/// 多选回调跟随分支实例。换栏后到下一帧之间，旧页仍可能收到手势或异步回执。
class _SectionHost implements AnimeSectionHost {
  _SectionHost(this.shell);

  final _AnimeShellPageState shell;
  final key = GlobalKey();

  @override
  void setReplacement(Widget? bar) => shell._setReplacement(this, bar);

  @override
  void select(AnimeSection section) => shell.select(section);

  @override
  ValueListenable<bool> get onlyDownloaded => shell._downloaded;

  @override
  void setOnlyDownloaded(bool value) => shell.setOnlyDownloaded(value);

  @override
  VoidCallback get switchToNormal => shell.switchToNormal;
}

class _AnimeShellPageState extends State<AnimeShellPage> {
  final _visited = {AnimeSection.discover};
  final _target = _FollowTarget();
  final _downloaded = ValueNotifier(false);
  final _pressed = <int>{};
  late final _hosts = {for (final section in AnimeSection.values) section: _SectionHost(this)};
  AnimeSection _section = AnimeSection.discover;
  AnimeSectionHandle? get _handle => _hosts[_section]!.key.currentState as AnimeSectionHandle?;
  Widget? _batch;
  bool _selecting = false;
  int _generation = 0;
  (AnimeBangumiHostMode, String, String, bool)? _catalog;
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
    if (!widget.active) {
      _cancelPointers();
      _service?.cancelPreparation();
    }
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
      final workspace = await open();
      if (!mounted) {
        await workspace.close();
        return;
      }
      service = AnimeService(
        workspace: workspace,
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
            service!.removeListener(_changed);
            unawaited(service.close());
            _resetSections();
            setState(() {
              _service = null;
              _loading = true;
            });
            unawaited(_open());
          });
        }
        setState(() {
          _service = service;
          _generation = service!.dataGeneration;
          _catalog = service.settings.catalogConfiguration;
          service.addListener(_changed);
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
    _service?.removeListener(_changed);
    unawaited(_service?.close());
    _downloaded.dispose();
    _target.dispose();
    super.dispose();
  }

  void _resetSections() {
    _batch = null;
    _selecting = false;
    _target.value = null;
    _downloaded.value = false;
    for (final section in AnimeSection.values) {
      _hosts[section] = _SectionHost(this);
    }
  }

  void _changed() {
    final service = _service!;
    if (_generation != service.dataGeneration) {
      _generation = service.dataGeneration;
      _resetSections();
    }
    final catalog = service.settings.catalogConfiguration;
    // 改目录来源或内容分级后旧游标不能继续使用。隐藏的页面在下一次进入时取新数据。
    if (catalog != _catalog) {
      _catalog = catalog;
      _hosts[AnimeSection.discover] = _SectionHost(this);
      _hosts[AnimeSection.timeline] = _SectionHost(this);
    }
    _downloaded.value = service.onlyDownloaded;
  }

  // [人工决策-2026-12-24 15:04:09] 只筛追番和历史，切回普通影院即结束本次筛选。
  void setOnlyDownloaded(bool value) => _service?.setOnlyDownloaded(value);

  VoidCallback get switchToNormal => () {
    setOnlyDownloaded(false);
    widget.onSwitchToNormal?.call();
  };

  void _setReplacement(_SectionHost owner, Widget? bar) {
    if (!mounted || owner != _hosts[_section] || (!_selecting && (bar == null || !widget.active))) return;
    setState(() {
      _selecting = bar != null;
      // 导航和操作共用同一块玻璃。保留上一个操作条，交给导航组件完成淡出。
      _batch = bar ?? _batch;
    });
  }

  void _cancelPointers() {
    for (final pointer in _pressed) {
      WidgetsBinding.instance.cancelPointer(pointer);
    }
    _pressed.clear();
  }

  void select(AnimeSection section) {
    if (!mounted || !widget.active || _section == section || _selecting) return;
    _cancelPointers();
    _service?.cancelPreparation();
    FocusScope.of(context).unfocus();
    setState(() {
      _section = section;
      _visited.add(section);
    });
  }

  void _showFollows(AnimeFollowStatus? status) {
    _target.show(status);
    select(AnimeSection.follow);
  }

  Widget _panel(AnimeSection section, AnimeService service) {
    if (!_visited.contains(section)) return const SizedBox.shrink();
    final active = widget.active && section == _section;
    final host = _hosts[section]!;
    final key = host.key;
    void watching() => _showFollows(AnimeFollowStatus.watching);
    return TickerMode(
      enabled: active,
      child: ExcludeFocus(
        excluding: !active,
        child: AnimePosterScope(
          key: ObjectKey(service.ports),
          browseService: service,
          detail: service.ports.detail,
          automatic: service.ports.browse,
          active: active,
          child: switch (section) {
            AnimeSection.discover => AnimeDiscoverView(
              key: key,
              service: service,
              host: host,
              active: active,
              onShowWatching: watching,
            ),
            AnimeSection.timeline => AnimeTimelineView(
              key: key,
              service: service,
              host: host,
              active: active,
              onShowWatching: watching,
            ),
            AnimeSection.follow => AnimeFollowView(key: key, service: service, host: host, active: active, target: _target),
            AnimeSection.history => AnimeHistoryView(key: key, service: service, host: host, active: active),
            AnimeSection.more => AnimeMoreView(
              key: key,
              service: service,
              host: host,
              active: active,
              onShowFollows: _showFollows,
            ),
          },
        ),
      ),
    );
  }

  Widget _body(BuildContext context, AnimeService service, bool keyboard, double reserved, double? nativeHeight) {
    if (widget.invitation case final invitation?) {
      return CampusScrollFade(
        child: AnimeContent(width: AnimeWidth.list, child: _invitation(context, service, invitation)),
      );
    }
    final hidden = service.settings.incognito;
    final media = MediaQuery.of(context);
    return PopScope<Object?>(
      // 原地搜索由 CampusBarSearch 按当前分支的 TickerMode 接管。多选时搜索框暂时撤下。
      // 安卓与鸿蒙在非「推荐」栏按系统返回先回到「推荐」（同主壳与漫画），iOS 保持侧滑直接退出。
      canPop: !widget.active || (!_selecting && (campusIos || _section == AnimeSection.discover)),
      onPopInvokedWithResult: (popped, _) {
        if (popped || !widget.active) return;
        if (_handle?.handleBack() ?? false) return;
        if (!campusIos && _section != AnimeSection.discover) select(AnimeSection.discover);
      },
      child: Stack(
        children: [
          Positioned.fill(
            child: MediaQuery(
              data: keyboard
                  ? media
                  : media.copyWith(
                      padding: media.padding.copyWith(bottom: reserved),
                      viewPadding: media.viewPadding.copyWith(bottom: reserved),
                    ),
              child: Listener(
                onPointerDown: (event) => _pressed.add(event.pointer),
                onPointerUp: (event) => _pressed.remove(event.pointer),
                onPointerCancel: (event) => _pressed.remove(event.pointer),
                child: AnimatedBranches(
                  index: _section.index,
                  children: [for (final section in AnimeSection.values) _panel(section, service)],
                ),
              ),
            ),
          ),
          CampusAdaptiveNavigationBar(
            items: [
              const CampusNavItem(label: '推荐', icon: CampusIcons.compass),
              const CampusNavItem(label: '时间表', icon: CampusIcons.today),
              const CampusNavItem(label: '追番', icon: CampusIcons.follow),
              const CampusNavItem(label: '历史', icon: CampusIcons.history),
              CampusNavItem(
                label: '更多',
                icon: CampusIcons.manage,
                dot: hidden,
                dotColor: CampusPalette.of(context).attention,
                semanticHint: hidden ? '无痕已开启' : null,
              ),
            ],
            selected: _section.index,
            onSelected: (index) => select(AnimeSection.values[index]),
            onReselected: (_) => _handle?.scrollToTop(),
            keyboard: keyboard,
            active: widget.active,
            nativeHeight: nativeHeight,
            replacement: _batch ?? const SizedBox.shrink(),
            showReplacement: _selecting,
          ),
        ],
      ),
    );
  }

  // 收到邀请只展示本机信息。由用户选择同名番剧和分集，房间连接还需单独确认。
  Widget _invitation(BuildContext context, AnimeService service, AnimeSyncPlayShare card) {
    final allowed = widget.runtime.network?.allows(NetworkService.animeSync) ?? true;
    return ListView(
      padding: campusScrollPadding(context, const EdgeInsets.all(CampusGap.large)),
      children: [
        BalancedText(card.title, style: Theme.of(context).textTheme.titleLarge),
        const SizedBox(height: CampusGap.small),
        DotSeparatedText('${card.episodeLabel} · ${card.episodeId}'),
        Text('房间「${card.room}」'),
        Text(card.endpoint.toString()),
        const SizedBox(height: CampusGap.large),
        if (!allowed)
          const Text('仅本机模式下无法加入房间')
        else ...[
          const BalancedText('选择对应番剧和分集后，核对服务器再加入。'),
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
          _InvitationLookup(key: ObjectKey(service), service: service, card: card),
        ],
      ],
    );
  }

  @override
  Widget build(BuildContext context) => CampusAdaptiveNavScope(
    builder: (context, nativeHeight) {
      final service = _service;
      final keyboard = MediaQuery.viewInsetsOf(context).bottom > 0;
      final reserved = CampusFloatingBar.reservedOf(context, nativeHeight: _selecting ? null : nativeHeight);
      return Scaffold(
        appBar: widget.invitation != null
            ? const CampusModuleBar(title: Text('一起看邀请'))
            : service == null
            ? CampusModuleBar(title: AnimeSectionTitle(host: _hosts[_section]))
            : null,
        body: SafeArea(
          top: false,
          bottom: false,
          child: service != null
              ? ListenableBuilder(
                  listenable: Listenable.merge([
                    service,
                    if (widget.runtime.network case final Listenable network) network,
                  ]),
                  builder: (context, _) => _body(context, service, keyboard, reserved, nativeHeight),
                )
              : _loading
              ? TickerMode(
                  enabled: widget.active,
                  child: const Center(child: CampusLoading(label: '正在打开动漫库')),
                )
              : CampusLoadError(
                  message: '无法打开动漫库',
                  onRetry: () {
                    setState(() => _loading = true);
                    unawaited(_open());
                  },
                ),
        ),
      );
    },
  );
}

/// 邀请标题来自私信，按字面匹配同名番剧，不能当作搜索指令执行或写入搜索历史。
class _InvitationLookup extends StatefulWidget {
  const _InvitationLookup({super.key, required this.service, required this.card});
  final AnimeService service;
  final AnimeSyncPlayShare card;

  @override
  State<_InvitationLookup> createState() => _InvitationLookupState();
}

class _InvitationLookupState extends State<_InvitationLookup> {
  final _matches = <String, AnimeSubject>{};
  Completer<void>? _pending;
  int? _offset = 0;
  Object? _error;

  @override
  void dispose() {
    _pending?.complete();
    super.dispose();
  }

  Future<void> _find() async {
    final offset = _offset;
    if (_pending != null || offset == null) return;
    final pending = Completer<void>();
    setState(() {
      _pending = pending;
      _error = null;
    });
    final card = widget.card;
    final browse = widget.service.ports.browse;
    try {
      final result = browse == null
          ? await widget.service.searchLocal(card.title, offset: offset)
          : await browse.searchSubjects(
              card.title,
              structured: AnimeBangumiSearchQuery.structured(keyword: card.title),
              offset: offset,
              cancel: pending.future,
            );
      if (!mounted) return;
      for (final subject in result.items.where(card.matchesSubject)) {
        _matches[subject.subjectId] = subject;
      }
      _offset = result.hasMore && result.nextOffset > offset ? result.nextOffset : null;
    } catch (error, stack) {
      if (!mounted) return;
      campusLog('[Anime] action=match_invitation errorType=${error.runtimeType}\n$stack');
      _error = error;
    } finally {
      if (mounted) setState(() => _pending = null);
    }
  }

  @override
  Widget build(BuildContext context) => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    spacing: CampusGap.small,
    children: [
      for (final subject in _matches.values)
        CampusSettingRow(
          title: subject.displayTitle,
          icon: CampusIcons.video,
          status: subject.airDate == null ? null : campusInstant(subject.airDate).year.toString(),
          onTap: () => AnimeRoutes.detail(context, widget.service, subject),
        ),
      if (_error case final error?)
        AnimeErrorCard(error: error, onRetry: _find)
      else if (_offset != null)
        FilledButton(
          onPressed: _pending == null ? _find : null,
          child: CampusBusyContent(
            busy: _pending != null,
            label: _offset == 0 ? '搜索番剧' : '加载更多',
            busyLabel: '正在搜索',
            icon: const CampusIcon(CampusIcons.search),
          ),
        )
      else if (_matches.isEmpty)
        const Text('没有找到与邀请同名的番剧', textAlign: TextAlign.center),
    ],
  );
}
