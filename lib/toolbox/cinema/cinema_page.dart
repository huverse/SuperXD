import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';

import 'package:superxd/domain/anime_models.dart';
import 'package:superxd/domain/campus_clock.dart';
import 'package:superxd/domain/campus_log.dart';
import 'package:superxd/domain/pass.dart';
import 'package:superxd/domain/display_orientation.dart';
import 'package:superxd/theme/campus_glass_button.dart';
import 'package:superxd/theme/campus_glass_menu.dart';
import 'package:superxd/theme/campus_icons.dart';
import 'package:superxd/theme/campus_loading.dart';
import 'package:superxd/theme/campus_palette.dart';
import 'package:superxd/theme/campus_segmented.dart';
import 'package:superxd/theme/campus_surface.dart';
import 'package:superxd/theme/campus_tokens.dart';
import 'package:superxd/theme/campus_transitions.dart';
import 'package:superxd/theme/glass_panel.dart';
import 'package:superxd/theme/scroll_edge_fade.dart';
import 'package:superxd/toolbox/cinema/cinema_models.dart';
import 'package:superxd/toolbox/cinema/cinema_rule.dart';
import 'package:superxd/toolbox/cinema/cinema_service.dart';
import 'package:superxd/toolbox/toolbox_module.dart';
import 'package:superxd/toolbox/toolbox_page.dart';
import 'package:superxd/toolbox/toolbox_runtime.dart';

// 电影院各段共用的接线：段落经它取服务，开始忙（搜索中、解析中）与忙完时报上来，忙着时不能切到别的段（同改成子模块之前）。
// 段落在页面里一直挂着（切走只是不显示），输入的字、搜到的结果切回来都还在。
class CinemaScope extends InheritedWidget {
  const CinemaScope({super.key, required this.service, this.displayOrientation, required this.history, required this.busy, this.modeEpoch, required super.child});
  final CinemaService service;
  final DisplayOrientationPort? displayOrientation;
  // 准备页面时一起读好的「看过的」：页面一出来就带着，不先空着再跳出一行。
  final List<CinemaHistory> history;
  final void Function(String section, bool busy) busy;
  final ValueListenable<int>? modeEpoch;

  // 不建立依赖：服务在页面准备好之后不再换，initState 里也能取。
  static CinemaScope of(BuildContext context) => context.getInheritedWidgetOfExactType<CinemaScope>()!;

  @override
  bool updateShouldNotify(CinemaScope oldWidget) => service != oldWidget.service;
}

// 电影院首页：准备规则包与时长券，再摆注册表里登记的段（子模块，人工决策见 toolbox_module.dart 与下面的 _sections）：
// 现在是找片（cinema_search_section.dart）与解析（cinema_parse_section.dart，在功能开关 cinemaParseFlag 后面，关着时只有找片、不显示切换）。
class CinemaPage extends StatefulWidget {
  const CinemaPage({super.key, required this.runtime, this.titleWidget, this.onSwitchToAnime, this.onClearData});
  final ToolboxRuntime runtime;
  final Widget? titleWidget;
  final VoidCallback? onSwitchToAnime;
  final Future<void> Function()? onClearData;
  @override
  State<CinemaPage> createState() => _CinemaPageState();
}

class _CinemaPageState extends State<CinemaPage> {
  late CinemaService _service;
  List<CinemaHistory> _history = const [];
  late Future<void> _ready;
  String? _picked;
  final _busy = <String>{};
  StreamSubscription<void>? _passChanges;
  StreamSubscription<void>? _featureChanges;
  var _buying = false;
  var _clearing = false;
  final _modeEpoch = ValueNotifier(0);

  // [人工决策-2026-11-22 18:46:09] 找片、解析改成电影院登记的两个子模块（用户选「框架统一子模块」，行为不变）：段落只在 toolbox_catalog.dart 的
  // 电影院 children 里登记，这里按登记的先后摆、两段以上才出分段切换；灰度中的段（解析）开关没开不显示，页面开着时被关掉就回到第一段。
  List<ToolboxModule> get _sections => [
    for (final section in widget.runtime.module(CinemaService.serviceId)?.children ?? const <ToolboxModule>[])
      if (toolboxVisible(section, features: widget.runtime.features)) section,
  ];

  @override
  void initState() {
    super.initState();
    final warmed = widget.runtime.isInitialized
        ? widget.runtime.peekService<CinemaService>(CinemaService.serviceId)
        : null;
    final cachedHistory = warmed?.peekHistory();
    if (warmed != null && warmed.package != null && cachedHistory != null) {
      _service = warmed;
      _history = cachedHistory;
      _ready = SynchronousFuture<void>(null);
      unawaited(widget.runtime.passes?.refresh().catchError((Object error, StackTrace stack) => campusLog('[Cinema] action=passes errorType=${error.runtimeType}\n$stack')));
      unawaited(warmed.rules().then<void>((_) {}, onError: (Object error, StackTrace stack) => campusLog('[Cinema] action=rules_background errorType=${error.runtimeType}\n$stack')));
    } else {
      _ready = _initialize();
    }
    _passChanges = widget.runtime.passes?.changes.listen((_) {
      if (mounted) setState(() {});
    });
    _featureChanges = widget.runtime.features?.changes.listen((_) {
      if (mounted) setState(() {});
    });
  }

  // 本机已有规则包时先显示页面、在后台更新（拉不到照旧用本机的）；第一次用要等规则包。看过的记录与规则包一起读，交给找片那一段。
  // 时长券不挡页面：先照本机记的判定，拉到新的经 changes 刷新（人工决策见 domain/pass.dart）。force 是页面上的「重试」，都不等间隔。
  Future<void> _initialize({bool force = false}) async {
    try {
      await widget.runtime.initialize();
      final service = _service = await widget.runtime.service<CinemaService>(CinemaService.serviceId);
      unawaited(widget.runtime.passes?.refresh(force: force).catchError((Object error, StackTrace stack) => campusLog('[Cinema] action=passes errorType=${error.runtimeType}\n$stack')));
      final history = service.store.history(DateTime.now());
      if (service.package == null || force) {
        await service.rules(force: force);
      } else {
        unawaited(service.rules().then<void>((_) {}, onError: (Object error, StackTrace stack) => campusLog('[Cinema] action=rules_background errorType=${error.runtimeType}\n$stack')));
      }
      _history = await history;
    } on CinemaRuleException catch (error) {
      campusLog('[Cinema] action=initialize errorType=CinemaRuleException message=${error.message}');
      rethrow;
    } catch (error, stack) {
      campusLog('[Cinema] action=initialize errorType=${error.runtimeType}\n$stack');
      rethrow;
    }
  }

  void _onBusy(String section, bool busy) {
    if (!mounted || _busy.contains(section) == busy) return;
    setState(() => busy ? _busy.add(section) : _busy.remove(section));
  }

  // 花积分换一段时长（人工决策见 domain/pass.dart）：成功后原地换成找片，提示到哪天。
  Future<void> _buyPass() async {
    final passes = widget.runtime.passes;
    if (passes == null || _buying) return;
    setState(() => _buying = true);
    try {
      await passes.buy(CinemaService.passId);
      final until = passes.until(CinemaService.passId);
      if (mounted && until != null) showCampusToast(context, '可以用到 ${formatCampusMoment(until.toIso8601String())}');
    } on PassException catch (error) {
      if (mounted) showCampusToast(context, error.message);
    } finally {
      if (mounted) setState(() => _buying = false);
    }
  }

  @override
  void dispose() {
    _modeEpoch.dispose();
    unawaited(_passChanges?.cancel());
    unawaited(_featureChanges?.cancel());
    super.dispose();
  }

  Future<void> _manage(BuildContext anchor) async {
    final clear = await showCampusMenu<bool>(anchor, items: const [
      CampusMenuItem(value: true, label: '清除普通模式数据', icon: CampusIcons.delete, destructive: true),
    ]);
    if (!mounted || clear != true) return;
    final confirmed = await showCampusConfirm(
      context,
      title: '清除普通模式数据？',
      message: '本机的普通影院记录、规则与设置会被删除，动漫数据保留。',
      action: '清除',
      destructive: true,
    );
    if (!mounted || !confirmed || widget.onClearData == null) return;
    setState(() => _clearing = true);
    try {
      await widget.onClearData!();
      if (mounted) showCampusToast(context, '已清除普通模式数据');
    } catch (error, stack) {
      campusLog('[Cinema] action=clear errorType=${error.runtimeType}\n$stack');
      if (mounted) showCampusToast(context, '清除失败，请核对普通影院数据');
    } finally {
      if (mounted) setState(() => _clearing = false);
    }
  }

  // 顶栏先于正文重建。门禁已收回的分段即使尚未从 _busy 移除，也不再阻止切换。
  bool get _canManage => !_clearing && (
    _busy.isEmpty ||
    widget.runtime.passes?.locked(CinemaService.passId) == true ||
    !_sections.any((section) => _busy.contains(section.id))
  );

  void _switchToAnime() {
    final switchMode = widget.onSwitchToAnime;
    if (!_canManage || switchMode == null) return;
    // 同步撤回普通页尚在等同意或在读续播片源的操作，切回来也不能自动继续。
    _modeEpoch.value++;
    switchMode();
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(
      title: widget.onSwitchToAnime == null
          ? widget.titleWidget ?? const Text('电影院')
          : CinemaModeTitle(
              mode: CinemaMode.normal,
              onSwitch: _canManage ? _switchToAnime : null,
              child: widget.titleWidget ?? const Text('电影院'),
            ),
      actions: widget.onClearData == null ? null : [
        CampusMenuButton(label: '普通模式管理', busy: _clearing, onOpen: _canManage ? _manage : null),
      ],
      leading: IconButton(
        tooltip: '返回',
        onPressed: () => context.canPop() ? context.pop() : Navigator.pop(context),
        icon: const CampusIcon(CampusIcons.back),
      ),
    ),
    body: CampusScrollFade(
      child: SafeArea(
        bottom: false,
        child: FutureBuilder<void>(
          future: _ready,
          builder: (context, snapshot) {
            if (snapshot.connectionState != ConnectionState.done) return const Center(child: CampusLoading(label: '正在准备', network: true, remote: '中转服务'));
            if (snapshot.hasError) {
              final error = snapshot.error;
              return CampusLoadError(
                message: error is CinemaRuleException ? error.message : '准备失败',
                onRetry: () => setState(() {
                  _ready = _initialize(force: true);
                }),
              );
            }
            final passes = widget.runtime.passes;
            if (passes != null && passes.locked(CinemaService.passId)) {
              // 门禁会卸载所有分段，已卸载的搜索与解析不会再回报忙完。
              _busy.clear();
              return _passCard(context, passes);
            }
            final sections = _sections;
            // 远程关闭的分段同样会被卸载，重新开放时不沿用它之前的忙碌状态。
            if (_busy.isNotEmpty) _busy.retainAll(sections.map((section) => section.id));
            final shown = sections.where((section) => section.id == _picked).firstOrNull ?? sections.firstOrNull;
            final until = passes?.until(CinemaService.passId);
            return CinemaScope(
              service: _service,
              modeEpoch: _modeEpoch,
              displayOrientation: widget.runtime.displayOrientation,
              history: _history,
              busy: _onBusy,
              child: Center(
                child: ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 800),
                  child: CustomScrollView(
                    slivers: [
                      SliverPadding(
                        padding: const EdgeInsets.only(top: 8),
                        sliver: SliverMainAxisGroup(
                          slivers: [
                            if (sections.length > 1 || until != null)
                              SliverPadding(
                                padding: const EdgeInsets.symmetric(horizontal: 16),
                                sliver: SliverToBoxAdapter(child: _header(context, sections, shown, until)),
                              ),
                            for (final section in sections) SliverOffstage(key: ValueKey(section.id), offstage: section != shown, sliver: section.builder!(context)),
                          ],
                        ),
                      ),
                      const SliverToBoxAdapter(child: SizedBox(height: CampusGap.section)),
                      const CampusScrollTail(),
                    ],
                  ),
                ),
              ),
            );
          },
        ),
      ),
    ),
  );

  Widget _passCard(BuildContext context, PassAccess passes) {
    final offer = passes.offer(CinemaService.passId)!;
    final text = Theme.of(context).textTheme;
    final palette = CampusPalette.of(context);
    return ListView(
      padding: campusScrollPadding(context, const EdgeInsets.all(16)),
      children: [
        CampusSurface(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text('用积分换时长', style: text.titleMedium),
              const SizedBox(height: CampusGap.tight),
              Text('${offer.price} 积分用 ${offer.days} 天', style: text.bodyMedium?.copyWith(color: palette.onSurfaceVariant)),
              const SizedBox(height: CampusGap.medium),
              if (passes.canBuy)
                FilledButton(
                  style: campusProminent,
                  onPressed: _buying ? null : () => unawaited(_buyPass()),
                  child: CampusBusyContent(busy: _buying, label: '兑换', busyLabel: '兑换中', icon: const CampusIcon(CampusIcons.resume)),
                )
              else
                Text('登录应用账号并联网后才能兑换', style: text.bodyMedium?.copyWith(color: palette.onSurfaceVariant)),
            ],
          ),
        ),
      ],
    );
  }

  Widget _header(BuildContext context, List<ToolboxModule> sections, ToolboxModule? shown, DateTime? until) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (sections.length > 1 && shown != null) ...[
          CampusSegmented<ToolboxModule>(
            // 切入动漫时释放分段控件尚未结束的交互，输入和搜索结果继续留在各段。
            key: widget.onSwitchToAnime != null && !TickerMode.valuesOf(context).enabled ? ValueKey(shown.id) : null,
            values: sections,
            label: (section) => section.name,
            selected: shown,
            onSelected: _busy.isNotEmpty ? null : (section) => setState(() => _picked = section.id),
          ),
          const SizedBox(height: CampusGap.medium),
        ],
        if (until != null) ...[
          Text('时长到 ${formatCampusMoment(until.toIso8601String())}', style: Theme.of(context).textTheme.bodyMedium?.copyWith(color: CampusPalette.of(context).onSurfaceVariant)),
          const SizedBox(height: CampusGap.medium),
        ],
      ],
    );
  }
}

/// 菜单只切换模式，普通规则、时长券与动漫库都不参与选项判断。
class CinemaModeTitle extends StatelessWidget {
  const CinemaModeTitle({super.key, required this.mode, required this.onSwitch, required this.child});
  final CinemaMode mode;
  final VoidCallback? onSwitch;
  final Widget child;

  Future<void> _choose(BuildContext context) async {
    final selected = await showCampusMenu<CinemaMode>(
      context,
      selected: mode,
      items: const [
        CampusMenuItem(value: CinemaMode.normal, label: '普通模式（影视找片与解析）', icon: CampusIcons.video),
        CampusMenuItem(value: CinemaMode.anime, label: '动漫模式（番剧追更与弹幕）', icon: CampusIcons.favorite),
      ],
    );
    if (context.mounted && selected != null && selected != mode) onSwitch?.call();
  }

  @override
  Widget build(BuildContext context) => CampusChrome(
    child: Tooltip(
      message: '切换模式',
      child: TextButton.icon(
        onPressed: onSwitch == null ? null : () => _choose(context),
        icon: const CampusIcon(CampusIcons.expand, size: 18),
        iconAlignment: IconAlignment.end,
        label: MediaQuery.withClampedTextScaling(maxScaleFactor: 1.3, child: child),
      ),
    ),
  );
}
