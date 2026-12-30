import 'dart:async';
import 'dart:math';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:http/http.dart' as http;
import 'package:synchronized/synchronized.dart';
import 'package:wakelock_plus/wakelock_plus.dart';

import 'package:superxd/domain/campus_log.dart';
import 'package:superxd/domain/campus_platform.dart';
import 'package:superxd/domain/display_orientation.dart';
import 'package:superxd/theme/campus_glass_menu.dart';
import 'package:superxd/theme/campus_icons.dart';
import 'package:superxd/theme/campus_loading.dart';
import 'package:superxd/theme/campus_palette.dart';
import 'package:superxd/theme/campus_segmented.dart';
import 'package:superxd/theme/campus_surface.dart';
import 'package:superxd/theme/campus_theme.dart';
import 'package:superxd/theme/campus_tokens.dart';
import 'package:superxd/theme/campus_transitions.dart';
import 'package:superxd/theme/scroll_edge_fade.dart';
import 'package:superxd/toolbox/toolbox_image.dart';
import 'package:superxd/toolbox/cinema/cinema_consent.dart';
import 'package:superxd/toolbox/cinema/cinema_engine.dart';
import 'package:superxd/toolbox/cinema/cinema_episodes.dart';
import 'package:superxd/toolbox/cinema/cinema_http.dart';
import 'package:superxd/toolbox/cinema/cinema_models.dart';
import 'package:superxd/toolbox/cinema/cinema_playback_truth.dart';
import 'package:superxd/toolbox/cinema/cinema_player_controls.dart';
import 'package:superxd/toolbox/cinema/cinema_rule.dart';
import 'package:superxd/toolbox/cinema/cinema_service.dart';

// 播放页（播放内核见 cinema_engine.dart：安卓默认系统播放器 ExoPlayer、iOS 默认 mpv，可在「播放内核」里换；控件与手势在 cinema_player_controls.dart，人工决策在那里）：竖屏上面是画面、下面是选集与换源，
// 画面区的高度：横片至少按 16:9（比 16:9 更宽的电影在框里上下留边），竖片按比例、最多占屏高的 cinemaPortraitMaxHeight；
// 全屏在同一页里切（画面与控件经 GlobalKey 挪过去，不重建纹理、保留基础倍速），横片转成真横屏（左右两种横向都行），竖片保持竖屏，
// 退出全屏回到竖屏（应用平时锁竖屏，[人工决策] 在清单的 MainActivity 与 ios/Runner/Info.plist）。
// 首帧常要 10–20 秒（交接实测，腾讯系首屏要缓冲两三个分片），缓冲超过 15 秒才提示可以换源，不早报失败。
// 看片记录：每 10 秒、换集、离开时记一次看到哪。
// 选集页取到的选集直接带过来（roads），不再请求一次；「重新载入」才强制重取。每次打开记一次这个源能不能播（CinemaService.recordPlayback），
// 一集剩最后 2 分钟时预取下一集（CinemaService.warm）。换集、换源、离开时取消还在等的请求，并把上一路交回本机代理。
// 片源菜单：打开以后又来的源接在末尾；「找其他片源」点了才按片名补搜（人工决策见 CinemaService.findMoreSources）；换源按 cinemaMatchEpisode 找同一集。
class CinemaPlayerPage extends StatefulWidget {
  const CinemaPlayerPage.title({super.key, required this.service, this.displayOrientation, required this.title, required this.source, required this.road, required this.episode, this.start = Duration.zero, this.roads});
  final CinemaService service;
  final DisplayOrientationPort? displayOrientation;
  final CinemaTitle title;
  final CinemaSourceRef source;
  final int road;
  final int episode;
  final Duration start;
  // 选集页已经取到的这个源的选集（没有就自己取）。
  final List<CinemaRoad>? roads;

  @override
  State<CinemaPlayerPage> createState() => _CinemaPlayerPageState();

  // 同一服务的写入按调用顺序落库。页面销毁时已把最后一份进度快照入队。
  static final _history = Expando<Lock>();
  Lock get _writes => _history[service] ??= Lock();

  Future<void> push(BuildContext context) async {
    final route = CampusPageRoute<void>(name: 'CinemaPlayerPage', builder: (_) => this);
    unawaited(Navigator.of(context).push(route));
    await route.completed;
    await flushHistory();
  }

  Future<void> flushHistory() => _writes.synchronized(() async {});
}

// 竖屏时画面区最多占屏高的这么多（竖片）。
const cinemaPortraitMaxHeight = 0.6;
// 两次报来的位置之间往前超过这么多算跳转、不算播着走（系统播放器 250 毫秒问一次，长按两倍速时一次走 0.5 秒）。
const cinemaStallStep = Duration(milliseconds: 900);

class _CinemaPlayerPageState extends State<CinemaPlayerPage> {
  // 播放内核（人工决策见 cinema_engine.dart 文件头）：换内核或退回 mpv 时换掉，事件订阅跟着重挂（_attach）。
  late CinemaEngine _engine;
  final _subscriptions = <StreamSubscription<Object?>>[];
  // 这一页还能自动退回 mpv：按默认或本机记下的选择开的系统播放器首帧前打不开时退一次；退过、或在「播放内核」里手动选过之后不再自动换（人工决策见 cinema_engine.dart 文件头）。
  var _mayFallBack = true;
  // 系统播放器首帧前打不开、又不自动退回（手动选的）：画面中间的按钮换成「改用 mpv」。
  var _engineFailed = false;
  // 这一次打开从哪里开始，与打开中见过的最早位置（首帧要等时钟越过它们，见 cinemaFirstFrame）。
  var _openStart = Duration.zero;
  Duration? _firstSeen;
  late final CinemaSaveSchedule _saves;
  late final AppLifecycleListener _lifecycle;
  // 开发者模式的诊断：这一次卡住缓冲从什么时候开始、那时往前缓冲了多少毫秒。
  DateTime? _stalledAt;
  int? _stallAhead;
  // 这一次卡住缓冲时播到哪（位置照样连着往前走一秒多就不算卡住，见位置的监听）与上一次报来的位置（分清连着走与跳转）。
  Duration? _stallFrom;
  Duration? _lastPosition;
  Timer? _slowTimer;
  late CinemaSourceRef _source;
  CinemaRule? _rule;
  List<CinemaRoad>? _roads;
  var _road = 0;
  var _episode = 0;
  // 下面选集里正在看的线路（只是看它有哪些集，点了某一集才换过去播；为空就是正在播的那条）。
  int? _browsing;
  // 正在取选集或打开。
  // 打开后进度还没动（取选集、首屏缓冲），与播放中卡住缓冲（_stalled）：两者有一个就画加载圈，持续 15 秒提示可以换源。
  var _opening = true;
  var _stalled = false;
  var _slow = false;
  String? _error;
  // 只认最近一次打开：换集、换源快速连点时旧的结果不再写界面。
  var _generation = 0;
  CinemaSourceRef? _switchTarget;
  bool get _switching => _switchTarget != null;
  var _menuOpen = false;
  var _seekSequence = 0;
  var _prepared = false;
  var _hasFrame = false;
  bool get _waiting => _switching || (!_pauseIntent && (_opening || _stalled));
  Duration get _retryPosition => _hasFrame && _currentMedia ? _engine.state.position : _openStart;
  var _fullscreen = false;
  // 播放资格按页面代次维护。内核收到迟到的起播回执时，后台或用户暂停意图仍优先。
  var _foreground = true;
  var _leaving = false;
  var _foregroundGeneration = 0;
  var _pauseIntent = false;
  var _explicitPlayGeneration = -1;
  final _controlsKey = GlobalKey<CinemaPlayerControlsState>();
  DisplayLease? _displayLease;
  var _fit = CinemaFit.automatic;
  // 片子的宽高比（取到画面尺寸之前为空，按 16:9 排）。
  double? _aspect;
  // 从上次的位置接着看（只在进来的第一集），换集换源后为空。
  Duration? _resumedFrom;
  // 画面与控件：全屏与竖屏之间挪动时保留状态。
  final _stageKey = GlobalKey();
  // 这一次打开还在等的请求（换集、换源、离开时取消）与交给播放器的地址（本机代理的一路，换掉时交回）。
  Completer<void>? _cancel;
  CinemaPlayable? _playable, _preparing;
  // 这一次打开从什么时候算首帧、播放结果记过没有、下一集预取过没有。
  final _openWatch = Stopwatch();
  var _recorded = true;
  var _warmedNext = false;
  // 这一次交给播放器的媒体地址（交出去之前为空）与下一集预取的取消（离开时完成）。
  String? _mediaUri;
  var _warmCancel = Completer<void>();
  // 片源菜单的顺序（按本机播放记录排一次，之后来的源接在末尾，见 _onSources）。
  late List<CinemaSourceRef> _sources = rankCinemaSources(widget.title.sources, widget.service.knownStats);
  // 「找其他片源」正在搜（按钮原地转圈），离开时不再等。
  var _finding = false;
  final _findCancel = Completer<void>();
  StreamSubscription<void>? _sourceChanges;
  // 换源前那一集的片长（第几次打开的），新的片长出来后比一次（cinemaCutDiffers）。
  (int, Duration)? _cutFrom;
  // 本机记下的这部片的源有几个（片源只增不减，多了才再记，见 _save）。
  var _savedSources = 0;
  // 现在是否让屏幕常亮（见 _syncAwake）。
  var _awake = false;
  static final _wakeChanges = Lock();
  var _initialOpenScheduled = false;
  Animation<double>? _routeAnimation;
  AnimationStatusListener? _routeListener;

  @override
  void initState() {
    super.initState();
    _engine = createCinemaEngine(cinemaEngineOf(widget.service.enginePreference));
    final lifecycle = WidgetsBinding.instance.lifecycleState;
    _foreground = lifecycle == null || lifecycle == AppLifecycleState.resumed;
    _pauseIntent = !_foreground;
    _source = widget.source;
    _rule = widget.service.rule(widget.source.ruleId);
    _road = widget.road;
    _episode = widget.episode;
    _roads = widget.roads;
    _openStart = widget.start;
    _resumedFrom = widget.start > Duration.zero ? widget.start : null;
    // 每 10 秒记一次看到哪；暂停了等 1 秒合并着记，切到后台立即记（之后可能被系统杀掉）。
    _saves = CinemaSaveSchedule(_save);
    _attach();
    _syncAwake();
    _lifecycle = AppLifecycleListener(
      onInactive: _background,
      onPause: _background,
      onHide: _background,
      onResume: _foregroundResume,
    );
    _sourceChanges = widget.title.changes.listen((_) => _onSources());
  }

  void _background() {
    if (!_foreground) return;
    _controlsKey.currentState?.cancelGestures();
    setState(() {
      _foreground = false;
      _foregroundGeneration++;
      _pauseIntent = true;
    });
    _watchSlow();
    if (!_leaving) unawaited(_saves.now());
    unawaited(_setPlaying(false));
  }

  void _foregroundResume() {
    if (_foreground || _leaving) return;
    // 切后台的暂停意图须由用户明确解除，迟到的打开回执不能借回前台重新起播。
    setState(() => _foreground = true);
    _watchSlow();
  }

  bool _canContinue() =>
      mounted && _foreground && !_pauseIntent && !_waiting && !_menuOpen && _error == null &&
      _currentMedia && ModalRoute.isCurrentOf(context) != false;

  void _togglePlayback() {
    if (!_foreground || _error != null) return;
    final play = !_engine.state.playing;
    if (play) _explicitPlayGeneration = _foregroundGeneration;
    setState(() => _pauseIntent = !play);
    _watchSlow();
    if (!play || _prepared) unawaited(_setPlaying(play));
  }

  Future<void> _setPlaying(bool play) async {
    final engine = _engine, generation = _generation;
    try {
      await engine.setPlaying(play);
      if (!mounted || generation != _generation || engine != _engine) return;
      if (play && (_pauseIntent || !_foreground)) await engine.setPlaying(false);
    } catch (error, stack) {
      campusLog('[CinemaPlayer] action=play play=$play errorType=${error.runtimeType}\n$stack');
      if (mounted && generation == _generation && _foreground) showCampusToast(context, '播放操作失败');
    }
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_initialOpenScheduled) return;
    _initialOpenScheduled = true;
    final animation = ModalRoute.of(context)?.animation;
    if (animation == null || animation.isCompleted || MediaQuery.disableAnimationsOf(context)) {
      unawaited(_open(start: widget.start));
      return;
    }
    _routeAnimation = animation;
    void listener(AnimationStatus status) {
      if (status != AnimationStatus.completed) return;
      animation.removeStatusListener(listener);
      _routeAnimation = null;
      _routeListener = null;
      if (mounted && !_leaving && _generation == 0) unawaited(_open(start: widget.start));
    }
    _routeListener = listener;
    animation.addStatusListener(listener);
  }

  // 挂上播放内核的事件（换内核时先 _detach 再挂新的）。
  void _attach() {
    _subscriptions
      ..add(_engine.stream.buffering.listen((value) {
        if (_currentMedia && !_switching && _error == null) _buffering(value);
      }))
      ..add(_engine.stream.width.listen((_) => _measure()))
      ..add(_engine.stream.duration.listen(_compareCut))
      ..add(_engine.stream.height.listen((_) => _measure()))
      ..add(_engine.stream.error.listen((message) {
        campusLog('[CinemaPlayer] action=error id=$_generation engine=${_engine.kind.name} errorType=PlayerError message=${cinemaLogSafe(message)} current=$_currentMedia');
        // 换集、重新载入时上一个视频晚到的错误不算这一次的（见 _currentMedia）。
        if (!_currentMedia || _switching || _error != null) return;
        // 系统播放器首帧前就报错：这一页退回 mpv 再开一次（人工决策见 cinema_engine.dart 文件头）。
        if (_opening && _canFallBack) return unawaited(_fallBack(message));
        _record(ok: false);
        // 出错就结束这一次打开（首帧前出错也一样）：收起加载与缓冲提示、放开换源；还在等的旧请求照旧由 _cancel 取消。
        _slowTimer?.cancel();
        if (mounted) {
          setState(() {
            // 手动选的系统播放器首帧前就报错：支持 mpv 的平台原地写打不开、给「改用 mpv」；鸿蒙仅系统播放器，保留重新载入。
            _engineFailed = cinemaSupportsMpv && _opening && _engine.kind == CinemaEngineKind.system;
            _error = _engineFailed ? _systemCannotOpen : '播放出错，可以重新载入或换个源';
            _opening = false;
            _slow = false;
          });
        }
      }))
      ..add(_engine.stream.position.listen((position) {
        // 只认这一次交给播放器的媒体：重新载入时旧视频还在播，它的进度不能把这次记成播成、也不能收起加载动画。
        if (!_currentMedia || _switching || _error != null) return;
        if (_opening) {
          final seen = _firstSeen;
          if (seen == null || position < seen) _firstSeen = position;
        }
        if (cinemaFirstFrame(position, start: _openStart, firstSeen: _firstSeen) && mounted && _opening) {
          _record(ok: true);
          if (campusDiagnostics) {
            campusLog('[CinemaPlayer] action=first_frame id=$_generation ms=${_openWatch.elapsedMilliseconds}');
            final generation = _generation;
            unawaited(_engine.describe().then((info) => campusLog('[CinemaPlayer] action=decoder id=$generation $info')).catchError((Object error, StackTrace stack) => campusLog('[CinemaPlayer] action=decoder errorType=${error.runtimeType}\n$stack')));
          }
          setState(() {
            _hasFrame = true;
            _opening = false;
          });
          _watchSlow();
        }
        // 卡住缓冲时位置照样连着往前走了一秒多：内核的缓冲状态没及时收回（11-21 真机：ExoPlayer 已经在播还显示「还在缓冲」），按没卡住算。
        // 只认连着走：两次位置之间往回或一下跳过 cinemaStallStep 是跳转、换媒体，从跳到的位置重新起算（11-22 Codex 复核：原来卡住时往前一拖就收起转圈，
        // 还没出画、慢提示也没了，rebuffer 也记早了）。
        final last = _lastPosition;
        _lastPosition = position;
        final stallFrom = _stallFrom;
        if (_stalled && stallFrom != null) {
          if (last == null || position < last || position - last > cinemaStallStep) {
            _stallFrom = position;
          } else if (position >= stallFrom + const Duration(seconds: 1)) {
            _buffering(false);
          }
        }
        _warmNext(position);
      }))
      ..add(_engine.stream.playing.listen((playing) {
        if (playing && (!_foreground || _pauseIntent || _error != null || _mediaUri == null)) {
          unawaited(_setPlaying(false));
          return;
        }
        if (!playing) _saves.soon();
        if (mounted) _syncAwake();
      }));
  }

  void _detach() {
    for (final subscription in _subscriptions) {
      unawaited(subscription.cancel());
    }
    _subscriptions.clear();
  }

  bool get _canFallBack => cinemaSupportsMpv && _engine.kind == CinemaEngineKind.system && _mayFallBack;

  // 系统播放器打不开这个片源（名字同「播放内核」菜单：安卓写 ExoPlayer、与汉字之间空一格，iOS 与鸿蒙写系统播放器）。
  static String get _systemCannotOpen => defaultTargetPlatform == TargetPlatform.iOS || campusIsOhos ? '系统播放器打不开这个片源' : 'ExoPlayer 打不开这个片源';

  // 系统播放器在首帧前打不开：这一页退回 mpv，在同一个位置再开一次，并说一声（人工决策见 cinema_engine.dart 文件头）。
  Future<void> _fallBack(String reason) async {
    _mayFallBack = false;
    campusLog('[CinemaPlayer] action=engine_fallback id=$_generation from=system to=mpv errorType=EngineFallback reason=${cinemaLogSafe(reason)}');
    if (mounted) showCampusToast(context, '$_systemCannotOpen，这次改用 ${CinemaEngineKind.mpv.label}');
    await _switchEngine(CinemaEngineKind.mpv, start: _openStart);
  }

  // 换内核：先挂上新的再释放旧的，倍速与音量带过去，在 start 用新的重开。
  Future<void> _switchEngine(CinemaEngineKind kind, {required Duration start}) async {
    final old = _engine, before = old.state;
    final rate = _controlsKey.currentState?.baseRate ?? before.rate;
    final generation = _beginOperation();
    _detach();
    final engine = createCinemaEngine(kind);
    setState(() {
      _engine = engine;
      _mediaUri = null;
      _prepared = _hasFrame = false;
      _openStart = start;
      _opening = true;
      _error = null;
    });
    _attach();
    _watchSlow();
    unawaited(old.dispose().catchError((Object error, StackTrace stack) => campusLog('[CinemaPlayer] action=engine_dispose errorType=${error.runtimeType}\n$stack')));
    try {
      await engine.setRate(rate);
      if (!mounted || generation != _generation) return;
      await engine.setVolume(before.volume);
      if (!mounted || generation != _generation) return;
      await _open(start: start);
    } catch (error, stack) {
      campusLog('[CinemaPlayer] action=switch_engine errorType=${error.runtimeType}\n$stack');
      if (!mounted || generation != _generation) return;
      setState(() {
        _error = '切换内核失败，请重新载入';
        _opening = false;
      });
      _watchSlow();
    }
  }

  // 「播放内核」里换了（或打不开时点了「改用 mpv」）：记在本机，立即在当前位置用新内核重开；之后这一页不再自动换内核。
  Future<void> _chooseEngine(CinemaEngineKind kind) async {
    if (!mounted || !_foreground || !cinemaAvailableEngines.contains(kind) || kind == _engine.kind) return;
    // 系统播放器没打开成时读不到位置，照这一次打开的起点重开。
    final start = _retryPosition;
    unawaited(_saves.now());
    unawaited(widget.service.chooseEngine(kind.name).catchError((Object error, StackTrace stack) => campusLog('[CinemaPlayer] action=choose_engine errorType=${error.runtimeType}\n$stack')));
    _mayFallBack = false;
    await _switchEngine(kind, start: start);
  }

  // 打开以后又来的源（搜索晚回来的、「找其他片源」补到的）接在片源菜单末尾，已有的顺序与正在播的不动。
  void _onSources() => setState(() => _sources = appendCinemaSources(_sources, widget.title.sources));

  // 「找其他片源」（人工决策见 CinemaService.findMoreSources）：点了才按片名搜验签规则中的源，找到的接进片源菜单，由用户自己换。
  Future<void> _findSources() async {
    setState(() => _finding = true);
    try {
      final added = await widget.service.findMoreSources(widget.title, cancel: _findCancel.future);
      if (mounted) showCampusToast(context, added == 0 ? '没找到其他片源' : '又找到 $added 个片源，在「片源」里换');
    } on CinemaRuleException catch (error) {
      if (mounted) showCampusToast(context, error.message);
    } catch (error, stack) {
      campusLog('[CinemaPlayer] action=find_sources errorType=${error.runtimeType}\n$stack');
      if (mounted) showCampusToast(context, '没找成，稍后再试');
    } finally {
      if (mounted) setState(() => _finding = false);
    }
  }

  // 每次状态变了都对一下播放优先：打开中或卡住缓冲（没出错）时让小网络图先等等（人工决策见 toolbox_image.dart 的 ToolboxImageGate）。
  @override
  void setState(VoidCallback fn) {
    super.setState(fn);
    _syncGate();
    _syncAwake();
  }

  void _syncGate() => _foreground && _waiting && _error == null ? ToolboxImageGate.hold(this) : ToolboxImageGate.release(this);

  // [人工决策-2026-11-25 22:00:34] 屏幕常亮归播放页一处管（用户报看片时按系统的屏幕超时熄屏，要求参考主流流媒体应用，按最佳实践定）：
  // 打开中与播放中（没出错）常亮，暂停、播完、出错与离开放开、照系统超时熄屏，同 YouTube、Netflix、B 站与安卓播放器的 keepScreenOn。
  // 原来只有 mpv 的 Video 自带常亮，11-21 起安卓默认的系统播放器（video_player）不管，所以熄屏；mpv 的那份已关掉（wakelock: false），免得两处互相放开。
  void _syncAwake() {
    final awake = _foreground && !_pauseIntent && _error == null && (_opening || _engine.state.playing);
    if (awake == _awake) return;
    _awake = awake;
    _toggleAwake(awake);
  }

  static void _toggleAwake(bool awake) => unawaited(_wakeChanges.synchronized(() => WakelockPlus.toggle(enable: awake).timeout(const Duration(seconds: 3))).catchError((Object error, StackTrace stack) => campusLog('[CinemaPlayer] action=wakelock errorType=${error.runtimeType}\n$stack')));

  void _measure() {
    final width = _engine.state.width, height = _engine.state.height;
    if (!_currentMedia || _switching || width == null || height == null || width <= 0 || height <= 0 || !mounted) return;
    final aspect = width / height;
    if (aspect != _aspect) setState(() => _aspect = aspect);
  }

  void _buffering(bool buffering) {
    if (campusDiagnostics && _currentMedia) {
      // 卡住与收回时往前缓冲了多少、网络层的下载速率（mpv 才有）：分清线路慢还是缓冲策略（11-22《流浪地球2》在 ExoPlayer 上反复卡，Codex 复核）。
      final state = _engine.state, ahead = (state.buffer - state.position).inMilliseconds;
      final started = _stalledAt;
      if (buffering) {
        if (started == null) {
          _stalledAt = DateTime.now();
          _stallAhead = ahead;
        }
      } else if (started != null) {
        _stalledAt = null;
        final rate = _engine.inputRate;
        if (!_opening) {
          campusLog('[CinemaPlayer] action=rebuffer id=$_generation engine=${_engine.kind.name} ms=${DateTime.now().difference(started).inMilliseconds} aheadStartMs=$_stallAhead aheadEndMs=$ahead positionMs=${state.position.inMilliseconds} inputKbps=${rate == null ? '-' : rate * 8 ~/ 1000}');
        }
      }
    }
    if (!mounted || buffering == _stalled) return;
    _stallFrom = buffering ? _engine.state.position : null;
    setState(() => _stalled = buffering);
    _watchSlow();
  }

  // 在等（打开中或卡住缓冲）就开始计 15 秒，不等了就收起提示。
  void _watchSlow() {
    if (!_waiting || !_foreground || (!_switching && _error != null)) {
      _slowTimer?.cancel();
      if (_slow) setState(() => _slow = false);
      return;
    }
    // 首帧到达前，内核反复切换缓冲标记也不重置本次等待时长。
    if (_slow || (_slowTimer?.isActive ?? false)) return;
    _slowTimer = Timer(const Duration(seconds: 15), () {
      if (mounted) setState(() => _slow = true);
    });
  }

  // 播放器当前这一项是不是这一次交出去的媒体（事件不带是哪个媒体的，按播放列表的当前项对）。
  bool get _currentMedia {
    final uri = _mediaUri;
    return uri != null && _engine.currentUri == uri;
  }

  // 记一次这个源能不能播（每次打开只记一次）：出了首帧算播成，带首帧用时。
  void _record({required bool ok}) {
    final rule = _rule;
    if (_recorded || rule == null) return;
    _recorded = true;
    unawaited(widget.service.recordPlayback(rule.id, ok: ok, firstFrame: ok ? _openWatch.elapsed : null).catchError((Object error, StackTrace stack) => campusLog('[CinemaPlayer] action=record errorType=${error.runtimeType}\n$stack')));
  }

  // 换集、换源、离开时：等了 15 秒还没出首帧的算这个源没播成。
  void _abandon() {
    if (_opening && _slow) _record(ok: false);
  }

  // 一集剩最后 2 分钟时预取下一集（人工决策见 cinema_service.dart 的 warm）；打开中或卡住缓冲时先不取（播放优先，播顺了下一次进度再取）。
  void _warmNext(Duration position) {
    final roads = _roads, duration = _engine.state.duration;
    if (!_foreground || _warmedNext || !_hasNext || roads == null || _opening || _stalled || duration <= Duration.zero || duration - position > const Duration(minutes: 2)) return;
    _warmedNext = true;
    unawaited(widget.service.warm(roads[_road].episodes[_episode + 1].url, rule: _rule, cancel: _warmCancel.future));
  }

  CinemaEpisode? get _current {
    final roads = _roads;
    if (roads == null || _road >= roads.length || _episode >= roads[_road].episodes.length) return null;
    return roads[_road].episodes[_episode];
  }

  void _cancelRequest() {
    final pending = _cancel;
    if (pending != null && !pending.isCompleted) pending.complete();
    _cancel = null;
    if (_preparing case final playable?) {
      _preparing = null;
      widget.service.release(playable);
    }
  }

  // 任何可能替换当前媒体的动作都在第一个 await 前取代旧动作。
  int _beginOperation() {
    _controlsKey.currentState?.cancelGestures();
    _switchTarget = null;
    _slow = false;
    _cancelRequest();
    _slowTimer?.cancel();
    if (!_warmCancel.isCompleted) _warmCancel.complete();
    _warmCancel = Completer<void>();
    return ++_generation;
  }

  Future<void> _open({Duration start = Duration.zero, bool fresh = false}) async {
    if (!mounted || _leaving) return;
    final generation = _beginOperation();
    final foreground = _foregroundGeneration;
    final service = widget.service, source = _source, engine = _engine;
    bool current() => mounted && generation == _generation && identical(source, _source) && identical(engine, _engine);
    engine.resetSeeks();
    _openStart = start;
    _firstSeen = _lastPosition = _stallFrom = null;
    _stalledAt = null;
    _stallAhead = null;
    _prepared = _hasFrame = _stalled = false;
    final cancel = _cancel = Completer<void>();
    _openWatch
      ..reset()
      ..start();
    _recorded = false;
    _warmedNext = false;
    _mediaUri = null;
    setState(() {
      _opening = true;
      _slow = false;
      _error = null;
      _engineFailed = false;
    });
    _watchSlow();
    // 交给了内核却没打开成的这一路（系统播放器打不开时先交回再退回 mpv）。
    CinemaPlayable? opened;
    try {
      // 换源匹配阶段允许旧媒体播放。开始替换时先暂停，选集或预取失败也不能留下失控的旧音轨。
      if (engine.currentUri != null || engine.state.playing) {
        await engine.setPlaying(false);
        if (!mounted || generation != _generation) return;
      }
      final rule = _rule;
      if (rule == null) throw const CinemaRuleException('这个源已经下架，换一个源试试');
      // 搜索、续播与换源都直接按验签规则取选集，见 cinema_consent.dart。
      final roads = fresh || _roads == null
          ? await cinemaChapters(context, service, rule, source.source, fresh: fresh, cancel: cancel.future, carried: source.carried)
          : _roads!;
      if (!current()) return;
      _roads = roads;
      _road = _road.clamp(0, roads.length - 1);
      _episode = _episode.clamp(0, roads[_road].episodes.length - 1);
      _browsing = null;
      final playable = await service.playable(roads[_road].episodes[_episode].url, rule: rule, fresh: fresh, cancel: cancel.future);
      if (!current()) {
        service.release(playable);
        return;
      }
      _preparing = opened = playable;
      if (campusDiagnostics) {
        // 仅本机代理签发的编号可关联代理日志。直链查询参数不参与诊断。
        campusLog('[CinemaPlayer] action=open id=$generation engine=${engine.kind.name} rule=${rule.id} road=$_road episode=$_episode startMs=${start.inMilliseconds} fresh=$fresh stream=${playable.proxyStreamId ?? '-'} ms=${_openWatch.elapsedMilliseconds}');
      }
      final uri = _mediaUri = playable.uri.toString();
      await engine.prepareMedia(uri, playable.headers, start: start, playlist: playable.playlist);
      if (!current() || _error != null) return;
      _prepared = true;
      // 准备阶段不出声。回执到达后核对前台代次，退后台再回来也不能自动起播。
      final canStart = foreground == _foregroundGeneration || _explicitPlayGeneration == _foregroundGeneration;
      final startPlaying = _foreground && canStart && !_pauseIntent;
      await engine.setPlaying(startPlaying);
      if (!current() || _error != null) return;
      if (startPlaying && (!_foreground || _pauseIntent)) {
        await engine.setPlaying(false);
        if (!current() || _error != null) return;
      }
      final previous = _playable;
      _playable = playable;
      _preparing = opened = null;
      if (previous != null) service.release(previous);
      setState(() {});
    } on http.RequestAbortedException {
      return;
    } on CinemaRuleException catch (error) {
      if (current()) _error = error.message;
    } on CinemaHttpException catch (error) {
      if (current()) _error = '这个源${error.message}，换一个源试试';
    } on CinemaEngineException catch (error) {
      if (!current()) return;
      if (_canFallBack) return _fallBack(error.message);
      campusLog('[CinemaPlayer] action=engine_failed id=$generation engine=${engine.kind.name} errorType=CinemaEngineException reason=${cinemaLogSafe(error.message)}');
      _engineFailed = cinemaSupportsMpv && engine.kind == CinemaEngineKind.system;
      _error = engine.kind == CinemaEngineKind.system ? _systemCannotOpen : '没能打开，可以重新载入或换个源';
    } catch (error, stack) {
      campusLog('[CinemaPlayer] action=open errorType=${error.runtimeType}\n$stack');
      if (current()) _error = '没能打开，可以重新载入或换个源';
    } finally {
      // 已被取代的打开只能交回自己申请的代理租约。
      if (opened != null && identical(_preparing, opened)) {
        _preparing = null;
        service.release(opened);
      }
      if (current() && _error != null) {
        _record(ok: false);
        setState(() => _opening = false);
        _watchSlow();
      }
    }
  }

  // 记下看到哪；出错只记日志，不打扰播放。进度还没动（打开中、没打开成、出错了）时不记，免得接着看的位置被 0 盖掉。
  Future<void> _save() async {
    final title = widget.title, source = _source, episode = _current;
    if (episode == null || !_hasFrame || !_currentMedia || _error != null) return;
    final state = _engine.state, store = widget.service.store;
    final record = CinemaHistory(
      key: title.key,
      name: title.name,
      cover: title.cover,
      ruleId: source.ruleId,
      source: source.source,
      road: _road,
      episode: _episode,
      episodeName: episode.name,
      position: state.position,
      duration: state.duration,
      updatedAt: DateTime.now().toUtc(),
    );
    try {
      await widget._writes.synchronized(() async {
        await store.saveHistory(record);
        final sources = title.sources;
        if (sources.length != _savedSources) {
          await store.saveTitleSources(title.key, sources);
          _savedSources = sources.length;
        }
      });
    } catch (error, stack) {
      campusLog('[CinemaPlayer] action=save errorType=${error.runtimeType}\n$stack');
    }
  }

  // 换源后新的片长出来了：和换源前差得多就提示可能是别的剪辑版本（人工决策见 cinemaCutDiffers）。
  void _compareCut(Duration duration) {
    final from = _cutFrom;
    if (from == null || from.$1 != _generation || !_currentMedia || duration <= Duration.zero || !mounted) return;
    _cutFrom = null;
    final diff = cinemaCutDiffers(from.$2, duration);
    if (diff == null) return;
    showCampusToast(context, '这个源比原来${diff.isNegative ? '短' : '长'} ${diff.abs().inMinutes} 分钟，可能是别的剪辑，进度不一定对得上');
  }

  // 发出跳转（命令交给播放器之前，见 CinemaPlayerControls.onSeek）：等 1 秒合并着记看到哪。开发者模式下等跳转回报（见 cinema_playback_truth.dart）
  // 再记目标、发出时在不在缓存里（true、false、unknown）、原生恢复与目标处走起来各用了多久、结果与落点；连着跳只记最后一次（前面的记 superseded）。
  // 11-21 Codex 总交接第 12.5 节：原来 await seek 之后 1 秒读位置，seek 0–1 毫秒就返回、位置立刻报成目标，记到的是目标本身、不是恢复时间。
  void _seeked(Duration target) {
    if (!_foreground || _error != null) return;
    _resumedFrom = null;
    if (_opening || !_currentMedia) {
      if (campusDiagnostics) campusLog('[CinemaPlayer] action=seek_while_opening id=$_generation engine=${_engine.kind.name} targetMs=${target.inMilliseconds}');
      unawaited(_open(start: target));
      return;
    }
    unawaited(_seek(target));
  }

  Future<void> _seek(Duration target) async {
    final engine = _engine, generation = _generation, sequence = ++_seekSequence;
    bool current() => mounted && generation == _generation && engine == _engine && sequence == _seekSequence;
    try {
      if (campusDiagnostics) {
        unawaited(engine.beginSeek(target).then((seek) {
          if (!current()) return;
          campusLog('[CinemaPlayer] action=seek id=$generation engine=${engine.kind.name} seek=${seek.id} targetMs=${target.inMilliseconds} cached=${seek.cached ?? 'unknown'} result=${seek.result} restartMs=${seek.restartMs ?? '-'} playingMs=${seek.playingMs ?? '-'} landedMs=${engine.state.position.inMilliseconds}');
        }).catchError((Object error, StackTrace stack) => campusLog('[CinemaPlayer] action=seek_result errorType=${error.runtimeType}\n$stack')));
      }
      await engine.seek(target);
      if (current()) _saves.soon();
    } catch (error, stack) {
      campusLog('[CinemaPlayer] action=seek errorType=${error.runtimeType}\n$stack');
      if (mounted && current()) showCampusToast(context, '跳转失败');
    }
  }

  Future<void> _pickEpisode(int road, int episode, {bool automatic = false}) async {
    if (!_foreground || road == _road && episode == _episode && _error == null) return;
    _abandon();
    final generation = _beginOperation(), foreground = _foregroundGeneration, seek = _seekSequence;
    await _saves.now();
    if (!mounted || generation != _generation || foreground != _foregroundGeneration || !_foreground) return;
    // 保存期间仍可开面板、锁屏或回拖。倒数结束时的资格不能沿用到现在。
    if (automatic && (seek != _seekSequence || !_canContinue() || _controlsKey.currentState?.canAutoNext != true)) return;
    _road = road;
    _episode = episode;
    _pauseIntent = false;
    _resumedFrom = null;
    await _open();
  }

  bool get _hasNext {
    final roads = _roads;
    return roads != null && _road < roads.length && _episode + 1 < roads[_road].episodes.length;
  }

  // 换源：在新源里找同一集（cinemaMatchEpisode：原名、集号、两边都只有一集；先找同序号的线路，再找全部线路），找不到就留在原来的源。
  // 原来的源一直没取到选集（如续播时源已下架）时按第几集找，从记下的位置接着看。
  Future<void> _pickSource(CinemaSourceRef source, {bool fresh = false}) async {
    if (!mounted || !_foreground) return;
    final rule = widget.service.rule(source.ruleId);
    final name = _current?.name;
    final single = _roads != null && _road < _roads!.length && _roads![_road].episodes.length == 1;
    if (rule == null) {
      showCampusToast(context, '这个源已经下架');
      return;
    }
    _abandon();
    final generation = _beginOperation();
    final cancel = _cancel = Completer<void>();
    bool current() => mounted && generation == _generation && identical(source, _switchTarget);
    // 旧媒体可继续播放并保存自己的进度，但事件不得改变换源中的等待、错误和统计。
    final wasOpening = _opening;
    setState(() {
      _switchTarget = source;
      if (_error != null && _foreground) _pauseIntent = false;
    });
    _watchSlow();
    await _saves.now();
    if (!mounted || generation != _generation) return;
    void stay(String message) {
      if (!current()) return;
      setState(() {
        _switchTarget = null;
        if (wasOpening && !_prepared) {
          _opening = false;
          _error ??= '没能打开，可以重新载入或换个源';
        }
      });
      _watchSlow();
      showCampusToast(context, message);
    }
    try {
      // 验签规则已生效，换源不再逐源确认，见 cinema_consent.dart。
      final roads = await cinemaChapters(context, widget.service, rule, source.source, fresh: fresh, cancel: cancel.future, carried: source.carried);
      if (!current()) return;
      final order = [if (_road < roads.length) _road, for (var index = 0; index < roads.length; index++) if (index != _road) index];
      for (final road in order) {
        final episode = cinemaMatchEpisode(roads[road].episodes, name, index: _episode, single: single);
        if (episode < 0) continue;
        final start = _retryPosition;
        final before = _hasFrame ? _engine.state.duration : Duration.zero;
        _source = source;
        _rule = rule;
        _roads = roads;
        _road = road;
        _episode = episode;
        _resumedFrom = null;
        _cutFrom = before > Duration.zero ? (_generation + 1, before) : null;
        await _open(start: start);
        return;
      }
      stay(name == null ? '这个源没有这一集' : '这个源没有「$name」');
    } on CinemaRuleException catch (error) {
      stay(error.message);
    } on CinemaHttpException catch (error) {
      stay('这个源${error.message}');
    } on http.RequestAbortedException {
      return;
    } catch (error, stack) {
      campusLog('[CinemaPlayer] action=switch_source errorType=${error.runtimeType}\n$stack');
      stay('换源失败，请稍后再试');
    }
  }

  void _retry() {
    if (!_foreground) return;
    if (_switchTarget case final target?) {
      unawaited(_pickSource(target, fresh: true));
      return;
    }
    final start = _retryPosition;
    if (_error != null) _pauseIntent = false;
    unawaited(_open(start: start, fresh: true));
  }

  void _stopWaiting() {
    _abandon();
    _openStart = _retryPosition;
    unawaited(_saves.now());
    _beginOperation();
    setState(() {
      _opening = _stalled = _slow = false;
      _engineFailed = false;
      _pauseIntent = true;
      _error = '已停止等待';
      _mediaUri = null;
    });
    unawaited(_setPlaying(false));
    if (_playable case final playable?) {
      _playable = null;
      widget.service.release(playable);
    }
  }

  Future<void> _switchMenu(BuildContext anchor) async {
    final generation = _generation, foreground = _foregroundGeneration;
    bool current() => mounted && generation == _generation && foreground == _foregroundGeneration;
    if (_sources.length <= 1 && !_finding) await _findSources();
    if (!current() || !anchor.mounted || _sources.length <= 1) return;
    final picked = await showCampusMenu<CinemaSourceRef>(
      anchor,
      items: [for (final ref in _sources) CampusMenuItem(value: ref, label: cinemaSourceLabel(widget.service, ref))],
      selected: _source,
    );
    if (current() && picked != null && !picked.same(_source)) unawaited(_pickSource(picked));
  }

  void _menuChanged(bool open) {
    if (mounted) setState(() => _menuOpen = open);
  }

  // [人工决策-2026-12-18 17:20:23] 5A 只在全屏持有窗口租约。横片和比例未知时横屏，竖片保持竖屏。
  Future<void> _setFullscreen(bool on) async {
    if (on == _fullscreen) return;
    setState(() => _fullscreen = on);
    if (!on) _controlsKey.currentState?.cancelGestures();
    try {
      if (on) {
        final landscape = (_aspect ?? 16 / 9) >= 1;
        _displayLease = widget.displayOrientation?.acquire(
          this,
          landscape ? DisplayOrientationRequest.landscape : DisplayOrientationRequest.portraitLocked,
          DisplayUiChrome.immersiveSticky,
        );
        await _displayLease?.ready;
      } else {
        final lease = _displayLease;
        _displayLease = null;
        await lease?.release();
      }
    } catch (error, stack) {
      campusLog('[CinemaPlayer] action=fullscreen errorType=${error.runtimeType}\n$stack');
    }
  }

  @override
  void dispose() {
    if (_routeAnimation != null && _routeListener != null) {
      _routeAnimation!.removeStatusListener(_routeListener!);
      _routeAnimation = null;
      _routeListener = null;
    }
    ToolboxImageGate.release(this);
    if (_awake) _toggleAwake(false);
    unawaited(_sourceChanges?.cancel());
    _findCancel.complete();
    _abandon();
    _generation++;
    _cancelRequest();
    if (!_warmCancel.isCompleted) _warmCancel.complete();
    if (_playable case final playable?) widget.service.release(playable);
    if (_displayLease case final lease?) {
      unawaited(lease.release().catchError((Object error, StackTrace stack) => campusLog('[CinemaPlayer] action=fullscreen_exit errorType=${error.runtimeType}\n$stack')));
    }
    _saves.dispose();
    _lifecycle.dispose();
    _slowTimer?.cancel();
    _detach();
    unawaited(_save());
    unawaited(_engine.dispose().catchError((Object error, StackTrace stack) => campusLog('[CinemaPlayer] action=dispose errorType=${error.runtimeType}\n$stack')));
    super.dispose();
  }

  // 画面与控件（竖屏与全屏共用一份）。
  Widget _stage(String heading) {
    final roads = _roads;
    final episodes = roads == null || _road >= roads.length ? const <CinemaEpisode>[] : roads[_road].episodes;
    return KeyedSubtree(
      key: _stageKey,
      child: ColoredBox(
        color: Colors.black,
        child: Stack(
          fit: StackFit.expand,
          children: [
            _engine.view(fit: _fit.fit, ratio: _fit.ratio),
            CinemaPlayerControls(
              // 控件在 _bind 重新订阅，倍速和音量由 _switchEngine 带过去。
              key: _controlsKey,
              player: _engine,
              title: heading,
              subtitle: _current?.name ?? '',
              fullscreen: _fullscreen,
              busy: _waiting && (_switching || _error == null),
              error: _switching ? null : _error,
              hint: _slow ? '还在缓冲，可以换个源试试' : null,
              // 手动选的系统播放器打不开时，中间的按钮是「改用 mpv」（同在「播放内核」里选 mpv）。
              onReload: _engineFailed ? () => unawaited(_chooseEngine(CinemaEngineKind.mpv)) : _retry,
              reloadLabel: _engineFailed ? '改用 ${CinemaEngineKind.mpv.label}' : '重新载入',
              fit: _fit,
              onFit: (fit) => setState(() => _fit = fit),
              onBack: _fullscreen ? () => unawaited(_setFullscreen(false)) : () => Navigator.maybePop(context),
              onFullscreen: () => unawaited(_setFullscreen(!_fullscreen)),
              onNext: _hasNext ? () => unawaited(_pickEpisode(_road, _episode + 1)) : null,
              onAutoNext: () => unawaited(_pickEpisode(_road, _episode + 1, automatic: true)),
              episodes: [for (final episode in episodes) episode.name],
              episode: _episode,
              onEpisode: (index) => unawaited(_pickEpisode(_road, index)),
              resumedFrom: _resumedFrom,
              onSeek: _seeked,
              seekable: _engine.seekable,
              onToggle: _togglePlayback,
              autoNextAllowed: _canContinue,
              foreground: _foreground,
              generation: (_generation, _foregroundGeneration),
              menuOpen: _menuOpen,
              onStop: _stopWaiting,
              onRetry: _retry,
              onSwitchSource: _switchMenu,
            ),
          ],
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final heading = widget.title.name;
    return PopScope(
      canPop: !_fullscreen,
      onPopInvokedWithResult: (didPop, _) {
        if (didPop) {
          _leaving = true;
          _background();
          _generation++;
          _cancelRequest();
          return;
        }
        if (!_fullscreen) return;
        if (_controlsKey.currentState?.handleBack() ?? false) return;
        unawaited(_setFullscreen(false));
      },
      child: _fullscreen
          ? Scaffold(backgroundColor: Colors.black, body: _stage(heading))
          : AnnotatedRegion<SystemUiOverlayStyle>(
              // 画面区在最上面、底是黑的：状态栏用浅色图标。
              value: SystemUiOverlayStyle.light.copyWith(statusBarColor: Colors.transparent),
              child: Scaffold(
                body: Column(
                  children: [
                    ColoredBox(
                      color: Colors.black,
                      child: SafeArea(
                        bottom: false,
                        child: LayoutBuilder(
                          builder: (context, constraints) {
                            // 退出全屏的那一帧可能还是横屏尺寸：下限不超过上限。
                            final width = constraints.maxWidth, most = MediaQuery.sizeOf(context).height * cinemaPortraitMaxHeight;
                            // [人工决策-2026-11-21 22:23:30] 竖屏画面区至少 16:9（用户嫌 2.35:1 的电影画面区太小，同主流视频 App 的竖屏播放器）：
                            // 改 11-20 播放器重做时「跟片子的真实比例走」里横片那一半，原来最矮到 9:21；竖片照旧按比例、不超过 cinemaPortraitMaxHeight。
                            final height = (width / (_aspect ?? 16 / 9)).clamp(min(max(192.0, width * 9 / 16), most), most).toDouble();
                            return AnimatedContainer(duration: const Duration(milliseconds: 240), curve: Curves.easeOutCubic, height: height, child: _stage(heading));
                          },
                        ),
                      ),
                    ),
                    Expanded(child: _details(context, heading)),
                  ],
                ),
              ),
            ),
    );
  }

  // 画面下面：片名与这一集、重新载入、片源、线路与选集。
  Widget _details(BuildContext context, String heading) {
    final palette = CampusPalette.of(context);
    final text = Theme.of(context).textTheme;
    final roads = _roads;
    final subtitle = _current?.name ?? '';
    final browsing = roads == null ? 0 : (_browsing ?? _road).clamp(0, roads.length - 1);
    return CampusScrollFade(
      child: ListView(
        padding: const EdgeInsets.all(CampusGap.large),
        children: [
          Text(heading, style: text.titleMedium),
          if (subtitle.isNotEmpty) Text(subtitle, style: text.bodyMedium?.copyWith(color: palette.onSurfaceVariant)),
          const SizedBox(height: CampusGap.medium),
          Wrap(
            spacing: CampusGap.small,
            runSpacing: CampusGap.small,
            children: [
              OutlinedButton.icon(
                onPressed: _retry,
                icon: const CampusIcon(CampusIcons.sync),
                label: const Text('重新载入'),
              ),
              OutlinedButton(
                onPressed: _finding ? null : () => unawaited(_findSources()),
                child: CampusBusyContent(busy: _finding, label: '找其他片源', busyLabel: '正在找', icon: const CampusIcon(CampusIcons.search)),
              ),
            ],
          ),
          const SizedBox(height: CampusGap.large),
          // 片源与播放内核收在一张设置卡片里，一项一行（同主流视频 App 的设置列表；原来两个大下拉框各占一张卡，11-21 用户嫌不协调）。
          // 鸿蒙仅支持系统播放器，只有一个内核时不显示「播放内核」切换行，避免用户选中不可用的 mpv。
          if (_sources.length > 1 || cinemaAvailableEngines.length > 1)
            CampusSurface(
              padding: EdgeInsets.zero,
              child: Column(
                children: [
                  if (_sources.length > 1) ...[
                    CinemaSettingRow<CinemaSourceRef>(
                      label: '片源',
                      selected: _source,
                      items: [for (final ref in _sources) CampusMenuItem(value: ref, label: cinemaSourceLabel(widget.service, ref))],
                      onMenuChanged: _menuChanged,
                      onChanged: (_opening || _switching) && !_slow ? null : (ref) => unawaited(_pickSource(ref)),
                    ),
                    if (cinemaAvailableEngines.length > 1)
                      Divider(height: 1, indent: CampusGap.large, endIndent: CampusGap.large, color: palette.surfaceBorder),
                  ],
                  // 播放内核（人工决策见 cinema_engine.dart 文件头）：写正在用的（退回过 mpv 时就是 mpv），换了记在本机。
                  if (cinemaAvailableEngines.length > 1)
                    CinemaSettingRow<CinemaEngineKind>(
                      label: '播放内核',
                      selected: _engine.kind,
                      items: [for (final kind in cinemaAvailableEngines) CampusMenuItem(value: kind, label: kind == cinemaDefaultEngine ? '${kind.label}（推荐）' : kind.label)],
                      onMenuChanged: _menuChanged,
                      onChanged: (_opening || _switching) && !_slow ? null : (kind) => unawaited(_chooseEngine(kind)),
                    ),
                ],
              ),
            ),
          if (roads != null) ...[
            const SizedBox(height: CampusGap.large),
            if (roads.length > 1 && roads.length <= 3) ...[
              CampusSegmented<int>(
                values: [for (var index = 0; index < roads.length; index++) index],
                label: (index) => roads[index].name,
                selected: browsing,
                onSelected: (index) => setState(() => _browsing = index),
              ),
              const SizedBox(height: CampusGap.medium),
            ] else if (roads.length > 3) ...[
              // 四条以上线路分段放不下，同选集页用下拉（11-22 Codex 复核：原来播放页没有入口，只能留在当前线路）。
              CampusSurface(
                padding: EdgeInsets.fromLTRB(CampusGap.large, campusFieldGap(context), CampusGap.large, CampusGap.large),
                child: CampusMenuField<int>(
                  label: '线路',
                  onOpenChanged: _menuChanged,
                  value: browsing,
                  items: [for (final (index, road) in roads.indexed) CampusMenuItem(value: index, label: road.name)],
                  onChanged: (index) => setState(() => _browsing = index),
                ),
              ),
              const SizedBox(height: CampusGap.medium),
            ],
            CinemaEpisodeGrid(
              episodes: roads[browsing].episodes,
              selected: browsing == _road ? _episode : null,
              onPick: (index) => unawaited(_pickEpisode(browsing, index)),
            ),
          ],
        ],
      ),
    );
  }
}

// 播放器报错的原话进日志前去掉网址与 IP（11-21 模拟器上看到 mpv 的原话里有本机代理的口令与上游的完整地址，签名地址会原样进日志）：
// 网址与 IP 一律换成「<地址>」，主机名留着（解析不了域名时有用），截到 120 字。
String cinemaLogSafe(String message) {
  final text = message
      .replaceAll(RegExp(r'[a-z][a-z0-9+.-]*://\S+', caseSensitive: false), '<地址>')
      .replaceAll(RegExp(r'\?\S+'), '<参数>')
      .replaceAll(
        RegExp(r'(?<![\d.])(?:(?:25[0-5]|2[0-4]\d|1?\d?\d)\.){3}(?:25[0-5]|2[0-4]\d|1?\d?\d)(?::\d{1,5})?(?![\d.])'),
        '<地址>',
      )
      .replaceAll(RegExp(r'\[[0-9a-fA-F:]*:[0-9a-fA-F:]*:[0-9a-fA-F:]*\](?::\d{1,5})?'), '<地址>');
  return text.length > 120 ? text.substring(0, 120) : text;
}

// 设置卡片里的一行（片源、播放内核）：左边名字，右边当前选的、末尾一个箭头，点了从这一行弹出玻璃菜单；打开中（onChanged 为空）变淡、点不动。
class CinemaSettingRow<T> extends StatelessWidget {
  const CinemaSettingRow({super.key, required this.label, required this.selected, required this.items, required this.onChanged, this.onMenuChanged});
  final String label;
  final T selected;
  final List<CampusMenuItem<T>> items;
  final ValueChanged<T>? onChanged;
  final ValueChanged<bool>? onMenuChanged;

  @override
  Widget build(BuildContext context) {
    final text = Theme.of(context).textTheme;
    final palette = CampusPalette.of(context);
    final enabled = onChanged != null;
    final value = items.where((item) => item.value == selected).firstOrNull?.label ?? '';
    final muted = enabled ? palette.onSurfaceVariant : palette.onSurfaceVariant.withValues(alpha: 0.5);
    return InkWell(
      onTap: enabled
          ? () async {
              onMenuChanged?.call(true);
              try {
                final picked = await showCampusMenu<T>(context, items: items, selected: selected);
                if (context.mounted && picked != null && picked != selected) onChanged?.call(picked);
              } finally {
                onMenuChanged?.call(false);
              }
            }
          : null,
      child: Padding(
        padding: const EdgeInsets.all(CampusGap.large),
        child: Row(
          children: [
            Text(label, style: text.bodyLarge?.copyWith(color: enabled ? null : muted)),
            const SizedBox(width: CampusGap.large),
            Expanded(child: Text(value, textAlign: TextAlign.end, maxLines: 1, overflow: TextOverflow.ellipsis, style: text.bodyMedium?.copyWith(color: muted))),
            const SizedBox(width: CampusGap.tight),
            CampusIcon(CampusIcons.next, size: CampusFontSize.body, color: muted),
          ],
        ),
      ),
    );
  }
}

// 首帧（11-21 真机诊断发现）：从中途打开时播放器在出画之前就把位置报成起点（原来「位置大于零」把这一刻当首帧，从「看过的」打开记的 2.8 秒并不是真出画）。
// 从头开的照旧看位置动了；从中途开的要等时钟越过起点 playingLead，或越过打开中见过的最早位置 firstSeen（落点比起点早、或打开中跳回了片头，
// 11-21 真机：ExoPlayer 续播到 38 分时点了从头播放，只看起点就永远等不到，转圈不停）。
bool cinemaFirstFrame(Duration position, {required Duration start, required Duration? firstSeen}) {
  if (start <= Duration.zero) return position > Duration.zero;
  const lead = CinemaPlaybackTruth.playingLead;
  return position >= start + lead || (firstSeen != null && position >= firstSeen + lead);
}

// 记看到哪的时机（11-21 Codex 总交接第 6.6 节，用户说按最佳实践做；同主流视频 App 的进度保存）：播放中每 periodic 记一次；
// 暂停、跳转做完时等 settle 再记（连着拖几下只记最后一次）；切到后台、换集换源、离开时立即记（now）。被强杀时，最近一次暂停或跳转已经落库。
class CinemaSaveSchedule {
  CinemaSaveSchedule(this._save, {this.periodic = const Duration(seconds: 10), this.settle = const Duration(seconds: 1)}) {
    _timer = Timer.periodic(periodic, (_) => unawaited(_save()));
  }
  final Future<void> Function() _save;
  final Duration periodic;
  final Duration settle;
  late final Timer _timer;
  Timer? _pending;

  void soon() {
    _pending?.cancel();
    _pending = Timer(settle, () {
      _pending = null;
      unawaited(_save());
    });
  }

  Future<void> now() {
    _pending?.cancel();
    _pending = null;
    return _save();
  }

  void dispose() {
    _timer.cancel();
    _pending?.cancel();
  }
}
