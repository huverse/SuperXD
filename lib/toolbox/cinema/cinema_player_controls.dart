import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';

import 'package:superxd/domain/campus_log.dart';
import 'package:superxd/theme/campus_icons.dart';
import 'package:superxd/theme/campus_loading.dart';
import 'package:superxd/theme/campus_palette.dart';
import 'package:superxd/theme/campus_tokens.dart';
import 'package:superxd/theme/campus_transitions.dart';
import 'package:superxd/toolbox/cinema/cinema_engine.dart';
import 'package:superxd/toolbox/cinema/cinema_player_chrome.dart';

export 'package:superxd/toolbox/cinema/cinema_player_chrome.dart';

// [人工决策-2026-11-20 16:40:37] 播放器整体重做（用户嫌原来单调、别扭、黑边大，要求深度借鉴 Kazumi 与主流流媒体平台；用户选定双击暂停或继续、全屏真横屏）：
// 控件全部自己画（不用 media_kit 自带的，它的转圈会和我们的加载动画叠在一起），手势与布局照 Kazumi（GPL-3.0，与本项目同许可，出处见 assets/third_party_notices.txt）
// 的 player_item.dart 与 B 站、爱奇艺的常见做法：
// - 单击显示或收起控件（播放中 cinemaControlsHide 后自动收起），双击暂停或继续，长按 cinemaLongPressSpeed 倍速、松手恢复；
// - 播放暂停在下栏与画面中间各一颗（同 YouTube、Netflix 手机端），共用播放状态，图标都写「点了会怎样」；中间那颗只在控件显示着、中间没别的东西时出现。
//   11-21 用户截图：原来中间闪 0.6 秒的是刚进入的状态（暂停了闪暂停），下栏写的是点了会怎样（暂停时是播放），两处正好相反，还会叠在加载动画上。
// - 左右滑动调进度（滑满屏宽是 3 分钟，同 Kazumi），中间写目标时刻与跨度，松手才跳；左半边上下滑调亮度（只改本应用窗口），右半边调音量（播放器音量）；
// - 锁定后只认单击、只露出锁。上下栏位置调整见下方 12-30 的决定；
// - 画面比例同 Kazumi 的 PlayerAspectRatio（自动、裁切填充、拉伸填充、16:9、4:3），倍速 0.5–3 倍；
// - 接着看的给「从头播放」；播完有下一集时倒数 cinemaAutoNext 自动连播，可取消。
// [人工决策-2026-11-21 17:24:56] 删掉「跳过片头」（用户要求直接删除）：原来片头 5 分钟内一直显示，每点一次从当前位置往后跳 80 秒，能连着点、也不记住，
// 片源又没有片头片尾的时间数据，固定 80 秒常跳多或跳少，用户嫌鸡肋；没选「记住每部剧的片头片尾」与「只修按钮」。要跳过片头用左右滑或进度条。
// [人工决策-2026-11-25 22:00:34] 续播的「从头播放」改短、能关（用户嫌停太久又关不掉、影响观影，要求参考主流流媒体应用，按最佳实践定）：
// 出画后只停 cinemaResumeHint（原 8 秒），旁边一颗「关闭」随时收起；点画面收起控件、或拖进度条与左右滑跳转了也一并收起（已经自己挑了位置）；
// 按钮只写「从头播放」（看到哪下栏已经写了），竖屏时它在就不放中间的播放暂停（画面矮会叠在一起）。
// 同爱奇艺、腾讯视频、B 站续播时左下角几秒就走的那条提示；Netflix、YouTube 续播不弹提示，从头看放在详情页。

// [人工决策-2026-12-30 18:45:00] 两个播放器移除跟手切边，锁键固定左侧。全屏倍速与画面比例移到底栏，竖屏比例仍在顶栏。
// 中间保留后退十秒、播放或暂停、前进十秒，全区双击仍只暂停或继续。横屏抽屉固定当前配色的深色版，锁定后两秒内再按返回才退出全屏。
const cinemaAutoNext = Duration(seconds: 5);
const cinemaResumeHint = Duration(seconds: 5);

enum _Panel { speedFit, episodes }

class CinemaPlayerControls extends StatefulWidget {
  const CinemaPlayerControls({
    super.key,
    required this.player,
    required this.title,
    required this.subtitle,
    required this.fullscreen,
    required this.busy,
    required this.fit,
    required this.onFit,
    required this.onBack,
    required this.onFullscreen,
    this.error,
    this.hint,
    this.onReload,
    this.reloadLabel = '重新载入',
    this.onNext,
    this.onAutoNext,
    this.episodes = const [],
    this.episode = 0,
    this.onEpisode,
    this.resumedFrom,
    this.onSeek,
    this.seekable,
    this.onToggle,
    this.onStop,
    this.onSwitchSource,
    this.onRetry,
    this.autoNextAllowed,
    this.foreground = true,
    this.menuOpen = false,
    this.generation = 0,
    this.chromeKey,
  });

  final CinemaEngine player;
  final String title, subtitle;
  final bool fullscreen, busy, foreground, menuOpen;
  final CinemaFit fit;
  final ValueChanged<CinemaFit> onFit;
  final VoidCallback onBack, onFullscreen;
  final String? error, hint;
  final VoidCallback? onReload, onNext, onAutoNext, onToggle, onStop, onRetry;
  final Future<void> Function(BuildContext)? onSwitchSource;
  final String reloadLabel;
  final List<String> episodes;
  final int episode;
  final Object generation;
  final ValueChanged<int>? onEpisode;
  final Duration? resumedFrom;
  // 页面掌握媒体代次，决定这一次是重开还是直接跳转。两者只能选择一个。
  final ValueChanged<Duration>? onSeek;
  final ValueListenable<List<(Duration, Duration)>?>? seekable;
  final bool Function()? autoNextAllowed;
  final GlobalKey<PlayerChromeState>? chromeKey;

  @override
  State<CinemaPlayerControls> createState() => CinemaPlayerControlsState();
}

class CinemaPlayerControlsState extends State<CinemaPlayerControls> with WidgetsBindingObserver {
  final _localChrome = GlobalKey<PlayerChromeState>();
  GlobalKey<PlayerChromeState> get _chrome => widget.chromeKey ?? _localChrome;
  late StreamSubscription<bool> _playingEvents, _completionEvents;
  late bool _playing;
  late double _rate;
  int _rateSequence = 0;
  double get baseRate => _rate;
  _Panel? _drawer;
  bool _sheet = false, _resumeShown = false, _routeVisible = true;
  int? _countdown;
  Timer? _countdownTimer, _resumeTimer;

  bool get canAutoNext {
    final state = WidgetsBinding.instance.lifecycleState;
    final chrome = _chrome.currentState;
    return mounted &&
        widget.foreground &&
        (state == null || state == AppLifecycleState.resumed) &&
        _routeVisible &&
        widget.error == null &&
        !widget.busy &&
        !widget.menuOpen &&
        !_sheet &&
        _drawer == null &&
        chrome?.locked != true &&
        chrome?.holding != true;
  }

  bool get _canContinue => canAutoNext && widget.onNext != null && (widget.autoNextAllowed?.call() ?? true);

  bool handleBack() {
    if (_drawer != null) {
      _closeDrawer();
      return true;
    }
    return _chrome.currentState?.guardBack() ?? false;
  }

  void cancelGestures() {
    _chrome.currentState?.cancelInteraction();
    _cancelCountdown();
  }

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _bind();
    _showResume();
  }

  void _bind() {
    final player = widget.player;
    _rate = player.state.rate;
    _playing = player.state.playing;
    _playingEvents = player.stream.playing.listen((playing) {
      if (!mounted || player != widget.player) return;
      if (playing) _cancelCountdown();
      if (playing != _playing) setState(() => _playing = playing);
    });
    _completionEvents = player.stream.completed.listen((done) {
      if (!mounted || player != widget.player) return;
      if (!done || !_canContinue) return _cancelCountdown();
      _startCountdown();
    });
  }

  void _unbind() {
    unawaited(_playingEvents.cancel());
    unawaited(_completionEvents.cancel());
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _routeVisible = ModalRoute.isCurrentOf(context) != false;
    if (!_routeVisible) _cancelCountdown();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state != AppLifecycleState.resumed) _cancelCountdown();
  }

  @override
  void didUpdateWidget(CinemaPlayerControls oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.player != widget.player) {
      _unbind();
      _bind();
    }
    final changedMedia = oldWidget.title != widget.title || oldWidget.subtitle != widget.subtitle || oldWidget.episode != widget.episode;
    if (changedMedia || oldWidget.generation != widget.generation || oldWidget.player != widget.player || oldWidget.fullscreen != widget.fullscreen) {
      _drawer = null;
      _cancelCountdown();
    }
    if (changedMedia || oldWidget.resumedFrom != widget.resumedFrom) {
      _showResume();
    } else if (oldWidget.busy && !widget.busy) {
      _expireResume();
    }
    if (_countdown != null && !_canContinue) _cancelCountdown();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _unbind();
    _countdownTimer?.cancel();
    _resumeTimer?.cancel();
    super.dispose();
  }

  // 打开中可以从头重开。出画后才计时，首屏缓冲不吃掉关闭提示的时间。
  void _showResume() {
    _resumeTimer?.cancel();
    _resumeShown = (widget.resumedFrom ?? Duration.zero) > const Duration(seconds: 5);
    if (!widget.busy) _expireResume();
  }

  void _expireResume() {
    if (!_resumeShown) return;
    _resumeTimer?.cancel();
    _resumeTimer = Timer(cinemaResumeHint, _dismissResume);
  }

  void _dismissResume() {
    _resumeTimer?.cancel();
    if (_resumeShown && mounted) setState(() => _resumeShown = false);
  }

  void _startCountdown() {
    if (_countdown != null) return;
    _dismissResume();
    _chrome.currentState?.wake();
    setState(() => _countdown = cinemaAutoNext.inSeconds);
    _countdownTimer = Timer.periodic(const Duration(seconds: 1), (timer) {
      if (!_canContinue) return _cancelCountdown();
      final left = _countdown! - 1;
      if (left > 0) return setState(() => _countdown = left);
      _continueNow();
    });
  }

  void _continueNow() {
    _cancelCountdown();
    if (_canContinue) (widget.onAutoNext ?? widget.onNext)?.call();
  }

  void _cancelCountdown() {
    _countdownTimer?.cancel();
    if (_countdown != null && mounted) setState(() => _countdown = null);
  }

  void _interact() {
    _cancelCountdown();
    _dismissResume();
  }

  Future<void> _run(String action, Future<void> Function() command, {VoidCallback? onError}) async {
    final generation = widget.generation;
    final player = widget.player;
    try {
      await command();
    } catch (error, stack) {
      campusLog('[CinemaPlayer] action=$action errorType=${error.runtimeType}\n$stack');
      if (!mounted || generation != widget.generation || player != widget.player) return;
      onError?.call();
      showCampusToast(context, '播放操作失败');
    }
  }

  void _seek(Duration target) {
    _interact();
    if (widget.onSeek case final seek?) {
      seek(target);
    } else {
      unawaited(_run('seek', () => widget.player.seek(target)));
    }
  }

  void _playOrPause() {
    _cancelCountdown();
    if (widget.onToggle case final toggle?) {
      toggle();
    } else {
      unawaited(_run('toggle', widget.player.playOrPause));
    }
  }

  void _setRate(double speed) {
    final previous = _rate;
    final sequence = ++_rateSequence;
    setState(() => _rate = speed);
    unawaited(_run('rate', () => widget.player.setRate(speed), onError: () {
      if (sequence == _rateSequence) setState(() => _rate = previous);
    }));
  }

  void _closeDrawer() {
    setState(() => _drawer = null);
    _chrome.currentState?.wake();
  }

  Future<void> _openSheet(Future<void> Function() open) async {
    if (_sheet) return;
    cancelGestures();
    setState(() => _sheet = true);
    try {
      await _run('panel', open);
    } finally {
      if (mounted) {
        setState(() => _sheet = false);
        _chrome.currentState?.wake();
      }
    }
  }

  void _openPanel(_Panel panel) {
    if (widget.fullscreen) {
      cancelGestures();
      setState(() => _drawer = panel);
      return;
    }
    final generation = widget.generation, player = widget.player;
    unawaited(_openSheet(() async {
      var current = panel;
      final choice = await showCampusSheet<Object>(
        context: context,
        builder: (context) => MediaQuery.withClampedTextScaling(
          maxScaleFactor: 1.3,
          child: CampusSheetPanel(
            child: StatefulBuilder(builder: (context, update) => _panelContent(
              context,
              current,
              (choice) => Navigator.pop(context, choice),
              switchPanel: (next) => update(() => current = next),
            )),
          ),
        ),
      );
      if (!mounted || generation != widget.generation || player != widget.player) return;
      _select(choice);
    }));
  }

  void _select(Object? choice) {
    switch (choice) {
      case double rate:
        _setRate(rate);
      case CinemaFit fit:
        widget.onFit(fit);
      case int index:
        widget.onEpisode?.call(index);
    }
  }

  Widget _panelContent(
    BuildContext context,
    _Panel panel,
    ValueChanged<Object?> close, {
    ValueChanged<_Panel>? switchPanel,
  }) {
    final sheet = switchPanel != null;
    final speedFit = panel == _Panel.speedFit;
    return Column(
      mainAxisSize: sheet ? MainAxisSize.min : MainAxisSize.max,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        SizedBox(
          height: 48,
          child: Row(
            children: [
              const SizedBox(width: CampusGap.large),
              Expanded(
                child: Text(
                  speedFit ? '倍速与画面' : '选集',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: Theme.of(context).textTheme.titleMedium,
                ),
              ),
              // 竖屏主栏不重复摆下方已有的选集网格，弹层内可直接切到本集。
              if (sheet && _hasEpisodes)
                SizedBox.square(
                  dimension: 48,
                  child: IconButton(
                    tooltip: speedFit ? '选集' : '倍速与画面',
                    icon: CampusIcon(speedFit ? CampusIcons.episodes : CampusIcons.speed),
                    onPressed: () => switchPanel(speedFit ? _Panel.episodes : _Panel.speedFit),
                  ),
                ),
              SizedBox.square(
                dimension: 48,
                child: IconButton(tooltip: '关闭', icon: const CampusIcon(CampusIcons.close), onPressed: () => close(null)),
              ),
            ],
          ),
        ),
        Flexible(
          fit: sheet ? FlexFit.loose : FlexFit.tight,
          child: switch (panel) {
            _Panel.speedFit => SingleChildScrollView(
              child: PlayerSpeedFit(speed: _rate, fit: widget.fit, onRate: close, onFit: close),
            ),
            _Panel.episodes => _Episodes(names: widget.episodes, current: widget.episode, onSelect: close),
          },
        ),
      ],
    );
  }

  Widget _button(String label, IconData icon, VoidCallback? onPressed) => SizedBox.square(
    dimension: 48,
    child: IconButton(
      tooltip: label,
      onPressed: onPressed,
      icon: CampusIcon(icon, color: onPressed == null ? Colors.white38 : Colors.white, size: 24),
    ),
  );

  bool get _hasEpisodes => widget.episodes.length > 1 && widget.onEpisode != null;

  Widget _fitButton() => _button('画面比例', CampusIcons.aspectRatio, () => _openPanel(_Panel.speedFit));

  Widget _episodeButton() => _button('选集', CampusIcons.episodes, () => _openPanel(_Panel.episodes));

  // 竖版全屏的时刻随标题放到上栏，给倍速和选集保留完整的命中区。
  bool _timeOnTop(double width) => widget.fullscreen && width < 396;

  Widget _topBar() => LayoutBuilder(builder: (context, constraints) {
    final subtitle = widget.subtitle;
    return Row(
      children: [
        _button('返回', CampusIcons.back, widget.onBack),
        Expanded(
          child: Text(
            subtitle.isEmpty ? widget.title : '${widget.title} · $subtitle',
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: Theme.of(context).textTheme.titleMedium?.copyWith(color: Colors.white),
          ),
        ),
        if (_timeOnTop(constraints.maxWidth)) SizedBox(width: 96, child: PlayerTime(player: widget.player)),
        if (widget.fullscreen && constraints.maxWidth < 264 && _hasEpisodes) _episodeButton(),
        if (!widget.fullscreen || constraints.maxWidth < 312) _fitButton(),
      ],
    );
  });

  Widget _bottomBar() => LayoutBuilder(builder: (context, constraints) {
    final width = constraints.maxWidth;
    return Row(
      children: [
        _button(
          _playing ? '暂停' : '播放',
          _playing ? CampusIcons.pause : CampusIcons.resume,
          widget.error == null ? _playOrPause : null,
        ),
        if (widget.onNext != null) _button('下一集', CampusIcons.skipNext, () {
          _cancelCountdown();
          widget.onNext?.call();
        }),
        if (_timeOnTop(width)) const Spacer() else Expanded(child: PlayerTime(player: widget.player)),
        PlayerSpeedButton(speed: _rate, onPressed: () => _openPanel(_Panel.speedFit)),
        if (widget.fullscreen && _hasEpisodes && width >= 264) _episodeButton(),
        if (widget.fullscreen && width >= 312) _fitButton(),
        _button(
          widget.fullscreen ? '退出全屏' : '全屏',
          widget.fullscreen ? CampusIcons.exitFullscreen : CampusIcons.fullscreen,
          widget.onFullscreen,
        ),
      ],
    );
  });

  Widget _action(String label, IconData icon, VoidCallback onPressed) => TextButton.icon(
    style: TextButton.styleFrom(
      minimumSize: const Size(48, 48),
      padding: const EdgeInsets.symmetric(horizontal: CampusGap.tight),
      foregroundColor: Colors.white,
      iconColor: Colors.white,
      tapTargetSize: MaterialTapTargetSize.shrinkWrap,
      backgroundBuilder: (context, states, child) => child!,
    ),
    onPressed: onPressed,
    icon: CampusIcon(icon, size: 18, color: Colors.white),
    label: Text(label, maxLines: 1),
  );

  Widget? _status() {
    if (widget.error case final error?) {
      return Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Flexible(child: Text(error, maxLines: 2, overflow: TextOverflow.ellipsis)),
          if (widget.onReload case final reload?) _action(widget.reloadLabel, CampusIcons.sync, reload),
        ],
      );
    }
    if (_countdown case final seconds?) {
      return Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Flexible(child: Text('$seconds 秒后播放下一集', maxLines: 1, overflow: TextOverflow.ellipsis)),
          _button('取消', CampusIcons.close, _cancelCountdown),
          _button('立即播放', CampusIcons.skipNext, _continueNow),
        ],
      );
    }
    if (widget.busy && widget.hint != null) {
      return Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Flexible(child: Text(widget.hint!, maxLines: 2, overflow: TextOverflow.ellipsis)),
          if (widget.onStop case final stop?) _button('停止', CampusIcons.stop, stop),
          if (widget.onSwitchSource case final open?)
            Builder(builder: (context) => _button(
              '换源',
              CampusIcons.swapDevice,
              () => unawaited(_openSheet(() => open(context))),
            )),
          if (widget.onRetry ?? widget.onReload case final retry?) _button('重试', CampusIcons.sync, retry),
        ],
      );
    }
    const loader = IgnorePointer(child: CampusLoader(size: 28, color: Colors.white));
    if (_resumeShown) {
      return Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (widget.busy) loader,
          _action('从头播放', CampusIcons.undo, () => _seek(Duration.zero)),
          _button('关闭', CampusIcons.close, _dismissResume),
        ],
      );
    }
    return widget.busy ? loader : null;
  }

  @override
  Widget build(BuildContext context) {
    final player = widget.player;
    return LayoutBuilder(builder: (context, constraints) {
      final width = constraints.maxWidth;
      final drawerWidth = playerDrawerWidth(width);
      return Stack(
        fit: StackFit.expand,
        children: [
          PlayerChrome(
            key: _chrome,
            player: player,
            playing: _playing,
            fullscreen: widget.fullscreen,
            top: _topBar(),
            bottom: _bottomBar(),
            onPlayPause: _playOrPause,
            onSeek: _seek,
            onTemporaryRate: (rate) => unawaited(_run('temporary_rate', () => player.setRate(rate))),
            baseRate: _rate,
            drawerOpen: _drawer != null,
            panelOpen: _sheet || widget.menuOpen,
            keepVisible: _countdown != null || widget.error != null,
            holdAutoHide: _resumeShown || widget.busy,
            gesturesEnabled: widget.foreground && widget.error == null,
            allowLock: _countdown == null && widget.error == null,
            mediaId: (widget.generation, widget.episode, widget.title, widget.subtitle),
            onInteraction: _interact,
            onHide: _dismissResume,
            seekable: widget.seekable,
            status: _status(),
          ),
          if (_drawer case final panel?) ...[
            GestureDetector(behavior: HitTestBehavior.opaque, onTap: _closeDrawer),
            if (widget.error == null && widget.foreground && (!widget.busy || _playing))
              PlayerDrawerPlay(playing: _playing, onPlayPause: _playOrPause, width: width, drawerWidth: drawerWidth),
            Positioned(
              right: 0, width: drawerWidth, top: 0, bottom: 0,
              child: PlayerDrawerTheme(
                child: Builder(builder: (context) => SafeArea(
                  left: false,
                  child: _panelContent(context, panel, (choice) {
                    _closeDrawer();
                    _select(choice);
                  }),
                )),
              ),
            ),
          ],
        ],
      );
    });
  }
}

class _Episodes extends StatefulWidget {
  const _Episodes({required this.names, required this.current, required this.onSelect});
  final List<String> names;
  final int current;
  final ValueChanged<int> onSelect;

  @override
  State<_Episodes> createState() => _EpisodesState();
}

class _EpisodesState extends State<_Episodes> {
  late final _scroll = ScrollController(initialScrollOffset: widget.current * 48.0);

  @override
  void dispose() {
    _scroll.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => ListView.builder(
    controller: _scroll,
    itemExtent: 48,
    itemCount: widget.names.length,
    padding: EdgeInsets.zero,
    itemBuilder: (context, index) {
      final selected = index == widget.current;
      return ListTile(
        selected: selected,
        selectedColor: CampusPalette.of(context).navAccent,
        title: Text(widget.names[index], maxLines: 1, overflow: TextOverflow.ellipsis),
        leading: CampusIcon(selected ? CampusIcons.check : CampusIcons.resume, size: 20),
        onTap: () => widget.onSelect(index),
      );
    },
  );
}
