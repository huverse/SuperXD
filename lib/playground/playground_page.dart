import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:go_router/go_router.dart';

import 'package:superxd/domain/campus_log.dart';
import 'package:superxd/domain/challenge.dart';
import 'package:superxd/domain/rollout.dart';
import 'package:superxd/domain/unlock.dart';
import 'package:superxd/playground/challenge/challenge_home.dart';
import 'package:superxd/playground/challenge/challenge_rules.dart';
import 'package:superxd/playground/challenge/points_page.dart';
import 'package:superxd/playground/play_frame.dart';
import 'package:superxd/playground/playground_game.dart';
import 'package:superxd/playground/playground_store.dart';
import 'package:superxd/theme/campus_icons.dart';
import 'package:superxd/theme/campus_loading.dart';
import 'package:superxd/theme/campus_motion.dart';
import 'package:superxd/theme/campus_palette.dart';
import 'package:superxd/theme/campus_segmented.dart';
import 'package:superxd/theme/campus_surface.dart';
import 'package:superxd/theme/campus_transitions.dart';
import 'package:superxd/theme/campus_typesetting.dart';
import 'package:superxd/theme/dot_separated_text.dart';
import 'package:superxd/theme/scroll_edge_fade.dart';

// 游乐场首页：最上面一行「最近玩过」，下面按子类分组列出游戏卡（同应用商店按分类分组的货架）；
// 有多个板块时顶部再加板块切换（现在只有益智一个，不显示）。配了中转时标题下有「自由 | 挑战」分段，挑战一栏见 challenge/challenge_home.dart。
// 新游戏抢先玩（解锁 game.<游戏 id>，人工决策见服务端 unlock_rules.ts）：锁着的卡写开放条件、点了能买的确认花积分、不能买的说明条件，
// 不进「最近玩过」；下架的不显示。
class PlaygroundPage extends StatefulWidget {
  const PlaygroundPage({super.key, required this.store, required this.games, required this.groups, this.challenges, this.unlocks, this.openAccount});
  final PlaygroundStore store;
  final List<PlaygroundGame> games;
  final List<PlaygroundGroup> groups;
  // 挑战与积分（没配中转时为空，不显示分段）与去登录应用账号（组合根给）。
  final ChallengeHub? challenges;
  // 解锁（没配中转时为空，游戏都照常开着）。
  final UnlockAccess? unlocks;
  final void Function(BuildContext context)? openAccount;

  @override
  State<PlaygroundPage> createState() => _PlaygroundPageState();
}

class _PlaygroundPageState extends State<PlaygroundPage> {
  var _challenge = false;
  var _challengeMounted = false;
  StreamSubscription<void>? _unlockChanges;
  final _recentVersion = ValueNotifier<int>(0);
  final _bestVersion = ValueNotifier<int>(0);
  late int _seenRecentRevision;
  late int _seenBestRevision;
  Animation<double>? _covering;
  var _recentDirty = false;
  var _bestDirty = false;
  var _unlockDirty = false;

  @override
  void initState() {
    super.initState();
    _watchStore();
    _unlockChanges = widget.unlocks?.changes.listen((_) {
      if (!mounted) return;
      if (_isCovered) {
        _unlockDirty = true;
        return;
      }
      setState(() {});
    });
  }

  bool get _isCovered => !(_covering?.isDismissed ?? true);

  void _watchStore() {
    _seenRecentRevision = widget.store.recentRevision;
    _seenBestRevision = widget.store.bestRevision;
    widget.store.addListener(_onStoreChanged);
  }

  void _attachCovering(Animation<double>? covering) {
    if (identical(covering, _covering)) return;
    _covering?.removeStatusListener(_onCoveringStatus);
    _covering = covering?..addStatusListener(_onCoveringStatus);
  }

  int _resolveColumns(BuildContext context, double maxWidth) {
    final innerWidth = math.max(0.0, maxWidth - 32);
    final least = campusTextWidth(context, '把一叠盘子挪到目标柱', style: const TextStyle(fontSize: 14)) + 20 + 28 + 20 + 12 + 24 + 20;
    return innerWidth >= 2 * least + 12 ? 2 : 1;
  }

  @override
  void didUpdateWidget(PlaygroundPage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.store != widget.store) {
      oldWidget.store.removeListener(_onStoreChanged);
      _watchStore();
    }
  }

  void _onStoreChanged() {
    if (!mounted) return;
    final recentChanged = widget.store.recentRevision != _seenRecentRevision;
    final bestChanged = widget.store.bestRevision != _seenBestRevision;
    if (!recentChanged && !bestChanged) return;
    _seenRecentRevision = widget.store.recentRevision;
    _seenBestRevision = widget.store.bestRevision;
    // 转场途中不挪动列表。对局已完全盖住首页时局部更新，避免返回末帧同时重排和卸载棋盘。
    if (_covering?.isAnimating ?? false) {
      if (recentChanged) _recentDirty = true;
      if (bestChanged) _bestDirty = true;
      return;
    }
    if (recentChanged) _recentVersion.value++;
    if (bestChanged) _bestVersion.value++;
  }

  void _onCoveringStatus(AnimationStatus status) {
    if (status.isAnimating || !mounted) return;
    if (_unlockDirty && status.isDismissed) {
      _unlockDirty = false;
      _recentDirty = false;
      _bestDirty = false;
      setState(() {});
      return;
    }
    if (_recentDirty) {
      _recentDirty = false;
      _recentVersion.value++;
    }
    if (_bestDirty) {
      _bestDirty = false;
      _bestVersion.value++;
    }
  }

  @override
  void dispose() {
    widget.store.removeListener(_onStoreChanged);
    _covering?.removeStatusListener(_onCoveringStatus);
    _recentVersion.dispose();
    _bestVersion.dispose();
    unawaited(_unlockChanges?.cancel());
    super.dispose();
  }

  bool _locked(PlaygroundGame game) => widget.unlocks?.locked(playgroundUnlockId(game.id)) ?? false;

  RolloutUnlock? _offer(PlaygroundGame game) => widget.unlocks?.offer(playgroundUnlockId(game.id));

  // 下架的游戏（锁着又没有开放条件）不显示。
  List<PlaygroundGame> get _shown => [for (final game in widget.games) if (!_locked(game) || _offer(game) != null) game];

  Future<void> _openLocked(PlaygroundGame game, RolloutUnlock offer) async {
    final unlocks = widget.unlocks!;
    if (offer.price == null) {
      await showCampusNotice(context, unlockTerms(offer), title: '${game.name}还没开放');
      return;
    }
    if (!await showCampusConfirm(context, title: '解锁「${game.name}」？', message: '花 ${offer.price} 积分，公开后不退', action: '解锁')) return;
    try {
      await unlocks.buy(offer.id);
      if (mounted) showCampusToast(context, '已解锁「${game.name}」');
    } on UnlockException catch (error) {
      if (mounted) showCampusToast(context, error.message);
    }
  }

  @override
  Widget build(BuildContext context) {
    final inset = MediaQuery.paddingOf(context).bottom;
    final hub = widget.challenges;
    return Scaffold(
      appBar: AppBar(
        leading: IconButton(tooltip: '返回', onPressed: () => context.pop(), icon: const CampusIcon(CampusIcons.back)),
        title: const Text('游乐场'),
      ),
      body: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        CampusRouteCoverObserver(onSecondaryChanged: _attachCovering),
        if (hub != null)
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 4, 16, 8),
            child: CampusSegmented<bool>(
              values: const [false, true],
              label: (challenge) => challenge ? '挑战' : '自由',
              selected: _challenge,
              onSelected: (value) => setState(() {
                _challenge = value;
                if (value) _challengeMounted = true;
              }),
            ),
          ),
        Expanded(child: CampusScrollFade(bottom: inset, child: IndexedStack(
          index: hub != null && _challenge ? 1 : 0,
          children: [
            TickerMode(
              enabled: !(hub != null && _challenge),
              child: FutureBuilder<void>(
                future: widget.store.isReady ? null : widget.store.ready,
                builder: (context, snapshot) => snapshot.connectionState == ConnectionState.waiting
                    ? const CampusLoading(label: '正在准备游乐场')
                    // LayoutBuilder 放在 store 监听外层：游戏纪录变更只刷新列表内容，不重复触发 campusTextWidth 列数重算。
                    : LayoutBuilder(
                        builder: (context, constraints) {
                          // 一张卡要放得下一句十个字的玩法不折行：按真实字体量，手机上与大字号下自然是一列（扣除列表左右各 16 内边距）。
                          final columns = _resolveColumns(context, constraints.maxWidth);
                          final shown = _shown;
                          void handleOpen(PlaygroundGame game) => switch (_locked(game) ? _offer(game) : null) {
                            final offer? => unawaited(_openLocked(game, offer)),
                            null => _open(context, game),
                          };
                          final builders = <Widget Function(BuildContext)>[
                            (_) => ListenableBuilder(
                              listenable: _recentVersion,
                              builder: (context, _) {
                                final recent = _recent;
                                if (recent.isEmpty) return const SizedBox.shrink();
                                return Padding(
                                  padding: const EdgeInsets.only(bottom: 24),
                                  child: Column(
                                    crossAxisAlignment: CrossAxisAlignment.stretch,
                                    children: [
                                      Text('最近玩过', style: Theme.of(context).textTheme.titleMedium),
                                      const SizedBox(height: 8),
                                      Wrap(spacing: 8, runSpacing: 8, children: [
                                        for (final game in recent) OutlinedButton.icon(onPressed: () => _open(context, game), icon: CampusIcon(game.icon), label: Text(game.name)),
                                      ]),
                                    ],
                                  ),
                                );
                              },
                            ),
                          ];
                          for (final group in widget.groups) {
                            final members = [for (final game in shown) if (game.group.id == group.id) game];
                            if (members.isEmpty) continue;
                            builders.add((context) => Padding(
                              padding: const EdgeInsets.only(bottom: 8),
                              child: Text(group.name, style: Theme.of(context).textTheme.titleMedium),
                            ));
                            for (var start = 0; start < members.length; start += columns) {
                              final lastInGroup = start + columns >= members.length;
                              final bottomGap = lastInGroup ? 24.0 : 12.0;
                              if (columns == 1) {
                                final game = members[start];
                                builders.add((_) => Padding(
                                  padding: EdgeInsets.only(bottom: bottomGap),
                                  child: _GameCard(game: game, store: widget.store, bestVersion: _bestVersion, offer: _locked(game) ? _offer(game) : null, onOpen: handleOpen),
                                ));
                              } else {
                                final slice = members.sublist(start, math.min(start + columns, members.length));
                                builders.add((_) => Padding(
                                  padding: EdgeInsets.only(bottom: bottomGap),
                                  child: IntrinsicHeight(child: Row(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                                    for (var index = 0; index < columns; index++) ...[
                                      if (index > 0) const SizedBox(width: 12),
                                      Expanded(child: index < slice.length
                                          ? _GameCard(game: slice[index], store: widget.store, bestVersion: _bestVersion, offer: _locked(slice[index]) ? _offer(slice[index]) : null, onOpen: handleOpen)
                                          : const SizedBox.shrink()),
                                    ],
                                  ])),
                                ));
                              }
                            }
                          }
                          return ListView.builder(
                            padding: EdgeInsets.fromLTRB(16, 8, 16, 16 + inset),
                            addAutomaticKeepAlives: false,
                            scrollCacheExtent: const ScrollCacheExtent.pixels(220),
                            itemCount: builders.length,
                            itemBuilder: (context, index) => builders[index](context),
                          );
                        },
                      ),
              ),
            ),
            TickerMode(
              enabled: hub != null && _challenge,
              child: hub != null && (_challenge || _challengeMounted)
                  ? ChallengeHome(hub: hub, games: widget.games, store: widget.store, openAccount: widget.openAccount!, bottom: inset, unlocks: widget.unlocks)
                  : const SizedBox.shrink(),
            ),
          ],
        ))),
      ]),
    );
  }

  List<PlaygroundGame> get _recent => [
    for (final id in widget.store.recent) ?widget.games.where((game) => game.id == id && !_locked(game)).firstOrNull,
  ];

  void _open(BuildContext context, PlaygroundGame game) => context.push('/playground/${game.id}');
}

class _GameCard extends StatelessWidget {
  const _GameCard({required this.game, required this.store, required this.bestVersion, required this.offer, required this.onOpen});
  final PlaygroundGame game;
  final PlaygroundStore store;
  final Listenable bestVersion;
  final RolloutUnlock? offer;
  final ValueChanged<PlaygroundGame> onOpen;

  @override
  Widget build(BuildContext context) {
    final palette = CampusPalette.of(context);
    final secondary = TextStyle(fontSize: 14, color: palette.onSurfaceVariant);
    // 同百宝箱入口卡的规格：内边距 20、图标 28、图标与文字间距 20、右侧「›」。
    return CampusSurface(
      onTap: () => onOpen(game),
      padding: const EdgeInsets.all(20),
      // 卡片表面在对局返回时会重画。文字和图标独立保留，成绩发生变化时仍由下面的监听更新。
      child: RepaintBoundary(child: Row(children: [
        CampusIcon(game.icon, size: 28, color: palette.primary),
        const SizedBox(width: 20),
        Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text(game.name, style: Theme.of(context).textTheme.titleMedium),
          const SizedBox(height: 2),
          BalancedText(game.summary, style: secondary),
          if (offer case final offer?) ...[
            const SizedBox(height: 6),
            // 条件折成几行时锁跟第一行对齐（高度取一行字的行高，随字号缩放）。
            Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
              SizedBox(height: MediaQuery.textScalerOf(context).scale(14) * 1.5, child: Center(child: CampusIcon(CampusIcons.lock, size: 16, color: palette.onSurfaceVariant))),
              const SizedBox(width: 6),
              Expanded(child: DotSeparatedText(unlockTerms(offer), style: secondary)),
            ]),
          ] else
            ListenableBuilder(
              listenable: bestVersion,
              builder: (context, _) {
                final top = store.topBest(game.id);
                if (top == null) return const SizedBox.shrink();
                return Padding(
                  padding: const EdgeInsets.only(top: 6),
                  child: Row(children: [
                    CampusIcon(CampusIcons.trophy, size: 16, color: palette.onSurfaceVariant),
                    const SizedBox(width: 6),
                    Flexible(child: Text('${top.tier.label} ${playDuration(Duration(milliseconds: top.best.millis), tenths: game.timeInTenths)}', style: secondary)),
                  ]),
                );
              },
            ),
        ])),
        const SizedBox(width: 12),
        CampusIcon(CampusIcons.next, color: palette.onSurfaceVariant),
      ])),
    );
  }
}

// 对局页的外壳：等本机记录读好再建对局页（对局页按记录取上次的档），打开时记进最近玩过。
// [人工决策-2026-11-15 19:18:31] 用户选「外壳读本机记录时顺便在后台把第一道题出好」（推荐）：专家档出一道题几十到上百毫秒，
// 以前在建对局页的那一帧里出，第一次打开会卡一下；现在读好记录就在另一个 isolate 里出第一道题，出好了交给对局页，界面不变。
// 只有纯 Dart 规则走 isolate。画线入杯的 forge2d 不是线程安全的，在当前线程分帧准备；舒尔特出题瞬间完成，由对局页当场出。
// 后台最多等 firstPatience，isolate 起不来或慢得反常时不让人干等，照旧由对局页当场出。
class PlaygroundGameHost extends StatefulWidget {
  const PlaygroundGameHost({super.key, required this.game, required this.store});
  final PlaygroundGame game;
  final PlaygroundStore store;

  static const firstPatience = Duration(milliseconds: 1500);

  @override
  State<PlaygroundGameHost> createState() => _PlaygroundGameHostState();
}

class _PlaygroundGameHostState extends State<PlaygroundGameHost> {
  late final Future<PlayFirst?> _first = _prepare();
  Timer? _patience;
  bool _recordedOpen = false;
  Animation<double>? _routeAnimation;
  AnimationStatusListener? _routeListener;

  void _recordOpened() {
    if (_recordedOpen) return;
    _recordedOpen = true;
    unawaited(widget.store.opened(widget.game.id).catchError((Object error, StackTrace stack) => campusLog('[Playground] action=recent_save errorType=${error.runtimeType}\n$stack')));
  }

  void _scheduleRecordOpened() {
    if (_recordedOpen) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _recordOpened();
    });
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_recordedOpen || _routeAnimation != null) return;
    // 用非订阅式路由句柄读取 animation，避免 PlaygroundGameHost 在退场第 0 帧因 ModalRoute.isCurrent 变化整页重建对局棋盘。
    final animation = peekCampusModalRoute(context)?.animation;
    if (animation == null || animation.isCompleted || MediaQuery.disableAnimationsOf(context)) {
      _scheduleRecordOpened();
      return;
    }
    _routeAnimation = animation;
    void listener(AnimationStatus status) {
      if (status != AnimationStatus.completed) return;
      animation.removeStatusListener(listener);
      _routeAnimation = null;
      _routeListener = null;
      if (mounted) _scheduleRecordOpened();
    }
    _routeListener = listener;
    animation.addStatusListener(listener);
  }

  @override
  void dispose() {
    if (_routeAnimation != null && _routeListener != null) {
      _routeAnimation!.removeStatusListener(_routeListener!);
      _routeAnimation = null;
      _routeListener = null;
    }
    _patience?.cancel();
    super.dispose();
  }

  Future<PlayFirst?> _prepare() async {
    await widget.store.ready;
    if (!mounted) return null;
    final steps = widget.game.drawSteps;
    final rules = challengeRules[widget.game.id];
    if (steps == null && rules == null) return null;
    final tier = widget.store.tierOf(widget.game.id), seed = math.Random().nextInt(1 << 32);
    if (steps != null) {
      final frame = WidgetsBinding.instance;
      final route = peekCampusModalRoute(context);
      await frame.endOfFrame;
      if (!mounted || route?.isActive == false) return null;
      final budget = Stopwatch()..start();
      for (final result in steps(seed, tier)) {
        if (result != null) return (seed: seed, tier: tier, draw: result);
        if (budget.elapsedMicroseconds >= 1400) {
          await frame.endOfFrame;
          if (!mounted || route?.isActive == false) return null;
          budget.reset();
        }
      }
      return null;
    }
    final first = Completer<PlayFirst?>();
    _patience = Timer(PlaygroundGameHost.firstPatience, () {
      if (!first.isCompleted) first.complete(null);
    });
    unawaited(playGenerateApart(rules!, seed, tier).then((draw) {
      if (!first.isCompleted) first.complete((seed: seed, tier: tier, draw: draw));
    }, onError: (Object error, StackTrace stack) {
      campusLog('[Playground] action=first_draw errorType=${error.runtimeType}\n$stack');
      if (!first.isCompleted) first.complete(null);
    }));
    final result = await first.future;
    _patience?.cancel();
    return result;
  }

  // 等第一道题时先画同对局页的顶栏（返回、游戏名），棋盘区放加载（11-17 设计审查：以前整页只有加载，慢设备上顶栏晚一拍才长出来，也没处返回）。
  @override
  Widget build(BuildContext context) => FutureBuilder<PlayFirst?>(
    future: _first,
    builder: (context, snapshot) => snapshot.connectionState == ConnectionState.done
        ? widget.game.builder(context, widget.game, widget.store, null, snapshot.data)
        : Scaffold(
            appBar: AppBar(leading: IconButton(tooltip: '返回', onPressed: () => Navigator.maybePop(context), icon: const CampusIcon(CampusIcons.back)), title: Text(widget.game.name)),
            body: const CampusLoading(label: '正在准备'),
          ),
  );
}

// 新游戏抢先玩的解锁编号：game.<游戏 id>（灰度配置 unlocks 里按这个写）。
String playgroundUnlockId(String gameId) => 'game.$gameId';
