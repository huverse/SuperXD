import 'dart:async';
import 'dart:collection';
import 'dart:math' as math;

import 'package:flutter/scheduler.dart';
import 'package:flutter/widgets.dart';
import 'package:superxd/domain/anime_danmaku_models.dart';

// [人工决策-2026-12-23 19:05:06] 动漫模式用单调媒体时钟和独立画布逐帧绘制弹幕。
// 播放器的低频位置事件只校时，运动轨迹按实际播放的时间积分，不随轮询误差倒退。
const _second = Duration.microsecondsPerSecond;

typedef _Sample = ({int position, int elapsed, int scaled});

class AnimeMediaClock extends ChangeNotifier {
  AnimeMediaClock({Duration Function()? now}) : _now = now ?? _stopwatch();

  static Duration Function() _stopwatch() {
    final watch = Stopwatch()..start();
    return () => watch.elapsed;
  }

  final Duration Function() _now;
  _Sample _anchor = (position: 0, elapsed: 0, scaled: 0);
  int _at = 0;
  bool _playing = false, _buffering = false;
  double _rate = 1;
  int _revision = 0, _source = 0;

  bool get playing => _playing;
  bool get buffering => _buffering;
  bool get advancing => playing && !buffering;
  double get playbackRate => _rate;
  Duration get position => Duration(microseconds: _sample().position);

  _Sample _sample([int? now]) {
    if (!advancing) return _anchor;
    final elapsed = math.max(0, (now ?? _now().inMicroseconds) - _at);
    final scaled = (elapsed * _rate).round();
    return (
      position: _anchor.position + scaled,
      elapsed: _anchor.elapsed + elapsed,
      scaled: _anchor.scaled + scaled,
    );
  }

  /// 返回是否需要重新定位弹幕。主动拖动即使距离很短也应传 seek。
  bool update({
    Duration? position,
    bool? playing,
    bool? buffering,
    double? playbackRate,
    bool seek = false,
    bool sourceChanged = false,
  }) {
    final rate = playbackRate ?? _rate;
    if (!rate.isFinite || rate <= 0) {
      throw ArgumentError.value(rate, 'playbackRate');
    }
    final now = _now().inMicroseconds;
    final previous = _sample(now);
    final target = math.max(
      0,
      position?.inMicroseconds ?? (sourceChanged ? 0 : previous.position),
    );
    final jump =
        sourceChanged ||
        seek ||
        (target - previous.position).abs() > 1.5 * _second * rate;
    if (sourceChanged) _source++;
    if (jump) _revision++;
    _anchor = (
      position: target,
      elapsed: previous.elapsed,
      scaled: previous.scaled,
    );
    _at = now;
    _playing = playing ?? _playing;
    _buffering = buffering ?? _buffering;
    _rate = rate;
    notifyListeners();
    return jump;
  }
}

class AnimeDanmakuConfig {
  AnimeDanmakuConfig({
    this.scroll = true,
    this.top = true,
    this.bottom = false,
    Set<AnimeDanmakuSource>? sources,
    this.color = true,
    this.massive = false,
    this.deduplication = false,
    this.followSpeed = true,
    this.fontWeight = FontWeight.w400,
    double fontSize = 16,
    double lineHeight = 1.6,
    double strokeWidth = 1.5,
    double opacity = 1,
    double area = 1,
    double avoidBottomFraction = 0,
    double durationSec = 8,
    double offsetSec = 0,
    int maxOnScreen = 100,
    int maxPerSecond = 30,
    int chConvert = 0,
    this.pauseOnEdit = true,
  }) : sources = Set.unmodifiable(sources ?? AnimeDanmakuSource.values),
       fontSize = fontSize.clamp(10.0, 48.0),
       lineHeight = lineHeight.clamp(0.0, 3.0),
       strokeWidth = strokeWidth.clamp(0.0, 3.0),
       opacity = opacity.clamp(0.1, 1.0),
       area = area.clamp(0.125, 1.0),
       avoidBottomFraction = avoidBottomFraction.clamp(0.0, 1.0),
       durationSec = durationSec.clamp(2.0, 16.0),
       offsetSec = offsetSec.clamp(-180.0, 180.0),
       maxOnScreen = maxOnScreen.clamp(0, 1024),
       maxPerSecond = maxPerSecond.clamp(0, 1024),
       chConvert = chConvert.clamp(0, 2);

  final bool scroll, top, bottom, color, massive, deduplication, followSpeed;
  final Set<AnimeDanmakuSource> sources;
  final FontWeight fontWeight;
  final double fontSize,
      lineHeight,
      strokeWidth,
      opacity,
      area,
      avoidBottomFraction;
  final double durationSec, offsetSec;
  final int maxOnScreen, maxPerSecond;

  // 分别由弹幕请求与编辑面板消费，画布只接收已转换的文字。
  final int chConvert;
  final bool pauseOnEdit;

  bool _allows(AnimeDanmakuItem item) {
    final enabled = switch (item.mode) {
      AnimeDanmakuMode.scroll => scroll,
      AnimeDanmakuMode.top => top,
      AnimeDanmakuMode.bottom => bottom,
    };
    return enabled &&
        (sources.contains(item.source) || item.sources.any(sources.contains));
  }

  // 强制单行，防碰撞时至少保留一个字高和两侧描边。
  double get _padding => math.max(1, strokeWidth);
  double get _glyphHeight => fontSize.ceilToDouble() + 2 * _padding;
  double get _rowHeight => math.max(fontSize * lineHeight, _glyphHeight);
  int get _duration => (durationSec * _second).round();
  int get _offset => (offsetSec * _second).round();
}

class _Glyph {
  _Glyph(String text, this.color, AnimeDanmakuConfig style)
    : padding = style._padding {
    final size = style.fontSize;
    final weight = style.fontWeight;
    TextPainter layout(Paint ink) => TextPainter(
      text: TextSpan(
        text: text,
        style: TextStyle(
          fontSize: size,
          fontWeight: weight,
          foreground: ink,
          height: 1,
        ),
      ),
      textDirection: TextDirection.ltr,
      strutStyle: StrutStyle(
        fontSize: size,
        fontWeight: weight,
        height: 1,
        forceStrutHeight: true,
      ),
      maxLines: 1,
    )..layout();

    fill = layout(Paint()..color = color);
    if (style.strokeWidth > 0) {
      outline = layout(
        Paint()
          ..style = PaintingStyle.stroke
          ..strokeJoin = StrokeJoin.round
          ..strokeWidth = style.strokeWidth
          ..color = Color.fromRGBO(0, 0, 0, style.opacity),
      );
    }
    width = fill.width.ceilToDouble() + padding * 2;
    height = fill.height + padding * 2;
  }

  final Color color;
  final double padding;
  late final _frame = Paint()
    ..style = PaintingStyle.stroke
    ..color = color;
  late final TextPainter fill;
  TextPainter? outline;
  late final double width, height;
  int pins = 0;
  bool cached = true;

  // 活动轨道仍持有的排版对象随最后一条弹幕过期释放，避免海量模式下每帧重排。
  void disposeIfUnused() {
    if (cached || pins != 0) return;
    fill.dispose();
    outline?.dispose();
  }

  void paint(Canvas canvas, Offset origin, bool selfSend) {
    final offset = origin.translate(padding, padding);
    outline?.paint(canvas, offset);
    fill.paint(canvas, offset);
    if (selfSend) {
      canvas.drawRect((origin & Size(width, height)).deflate(0.5), _frame);
    }
  }
}

class _Active {
  _Active(this.item, this.glyph, this.lane, this.start, this.y);

  final AnimeDanmakuItem item;
  final _Glyph glyph;
  final int lane, start;
  final double y;

  bool get scrolling => item.mode == AnimeDanmakuMode.scroll;

  Offset origin(double width, int now, int duration) {
    final x = scrolling
        ? width - (width + glyph.width) * ((now - start) / duration)
        : (width - glyph.width) / 2;
    return Offset(x, y);
  }
}

typedef AnimeDanmakuSnapshot = ({AnimeDanmakuItem item, Rect bounds, int lane});

/// 调用方持有时钟与控制器，Overlay 只在挂载期间提供帧信号。
class AnimeDanmakuController extends ChangeNotifier {
  AnimeDanmakuController({
    required this.clock,
    AnimeDanmakuConfig? config,
    Iterable<AnimeDanmakuItem> items = const [],
    this._visible = true,
    this.shield,
  }) : _config = config ?? AnimeDanmakuConfig(),
       _revision = clock._revision,
       _source = clock._source {
    setItems(items);
    clock.addListener(_synchronize);
  }

  static const textCacheCapacity = 128;

  final AnimeMediaClock clock;
  final AnimeDanmakuShield? shield;
  AnimeDanmakuConfig _config;
  bool _visible, _enabled = false, _disposed = false;
  int _revision, _source;
  List<AnimeDanmakuItem> _loaded = const [], _timeline = const [];
  int _index = 0, _travel = 0, _nextLane = 0;
  final _active = Queue<_Active>();
  final _recent = Queue<int>();
  final _cache = <(String, int), _Glyph>{};
  List<_Active?> _lanes = const [];
  TickerProvider? _owner;
  Ticker? _ticker;
  Timer? _wake;
  Size _size = Size.zero;

  bool get isTickerActive => _ticker?.isActive ?? false;
  int get activeCount => _active.length;
  int get cachedTextCount => _cache.length;

  bool get noSpace => _owner != null && !_size.isEmpty && _height < config._glyphHeight;

  List<AnimeDanmakuSnapshot> get snapshot => [
    for (final entry in _active)
      (
        item: entry.item,
        lane: entry.lane,
        bounds:
            entry.origin(_size.width, _travel, config._duration) &
            Size(entry.glyph.width, entry.glyph.height),
      ),
  ];

  bool get visible => _visible;
  set visible(bool value) {
    if (_visible == value) return;
    _visible = value;
    _reset();
  }

  AnimeDanmakuConfig get config => _config;
  set config(AnimeDanmakuConfig value) {
    final old = _config;
    if (identical(value, old)) return;
    _config = value;
    if (old.fontWeight != value.fontWeight ||
        old.fontSize != value.fontSize ||
        old.strokeWidth != value.strokeWidth ||
        old.opacity != value.opacity ||
        old.color != value.color) {
      _clearCache();
    }
    final regroup =
        old.deduplication != value.deduplication ||
        old.sources.length != value.sources.length ||
        !old.sources.containsAll(value.sources);
    final refilter =
        regroup ||
        old.scroll != value.scroll ||
        old.top != value.top ||
        old.bottom != value.bottom;
    final reflow = !regroup && old._offset == value._offset;
    if (refilter) {
      // 模式开关不影响其他模式的合并结果，保留已发射的轨道与滑动窗口。
      final consumed = _index == 0 ? null : _due(_index - 1);
      _filter();
      if (reflow && _lanes.isNotEmpty) {
        final position = clock.position.inMicroseconds;
        _index = _lowerBound(math.max(position, (consumed ?? -1) + 1));
      }
    }
    _reset(previousStyle: reflow ? old : null);
  }

  void setItems(Iterable<AnimeDanmakuItem> items) {
    _loaded = AnimeDanmakuItem.ordered(items);
    if (shield != null) {
      _loaded.removeWhere((item) => shield!.blocks(item.text));
    }
    _filter();
    _reset();
  }

  void _filter() {
    final accepted = _loaded.where(config._allows);
    _timeline = config.deduplication
        ? AnimeDanmakuDedup.merge(accepted)
        : accepted.toList(growable: false);
  }

  int _due(int index) =>
      (_timeline[index].timeSec * _second).round() + config._offset;

  int _lowerBound(int position) {
    var lo = 0, hi = _timeline.length;
    while (lo < hi) {
      final mid = (lo + hi) ~/ 2;
      if (_due(mid) < position) {
        lo = mid + 1;
      } else {
        hi = mid;
      }
    }
    return lo;
  }

  // 面积偏好至少容纳一行。字幕避让是硬边界，必要时只缩行间距，不裁字或盖住字幕。
  double get _height => math.min(
    _size.height * (1 - config.avoidBottomFraction),
    math.max(_size.height * config.area, config._rowHeight),
  );

  void _attach(TickerProvider owner, Size size, bool enabled) {
    if (_disposed) return;
    if (_owner != null && _owner != owner) throw StateError('一个弹幕控制器只能挂载一层画布');
    if (_owner == owner && size == _size && enabled == _enabled) return;
    // 首挂最多回看一次位置轮询，处理播放器先开始、画布随后挂载的情况。
    final firstFrame =
        _owner == null &&
        clock._sample().elapsed - clock._anchor.elapsed <= _second ~/ 4;
    _owner = owner;
    _ticker ??= owner.createTicker((_) => _step());
    _enabled = enabled;
    _size = size;
    _reset(
      position: firstFrame ? clock._anchor.position : null,
      notify: false,
      previousStyle: config,
    );
  }

  void _detach(TickerProvider owner) {
    if (owner != _owner) return;
    _enabled = false;
    _stop();
    _ticker?.dispose();
    _ticker = null;
    _owner = null;
    _clearActive();
  }

  void _stop() {
    _wake?.cancel();
    _wake = null;
    _ticker?.stop();
  }

  void _clearActive({bool keepWindow = false}) {
    for (final entry in _active) {
      entry.glyph.pins--;
      entry.glyph.disposeIfUnused();
    }
    _active.clear();
    if (!keepWindow) _recent.clear();
    _nextLane = 0;
    _lanes = const [];
  }

  void _reset({
    int? position,
    bool notify = true,
    AnimeDanmakuConfig? previousStyle,
  }) {
    _stop();
    final reflow = _lanes.isNotEmpty && previousStyle != null;
    final entries = reflow
        ? _active.toList(growable: false)
        : const <_Active>[];
    _clearActive(keepWindow: reflow);
    if (!reflow) {
      _index = _lowerBound(position ?? clock.position.inMicroseconds);
    }
    if (_enabled &&
        visible &&
        !_size.isEmpty &&
        !noSpace &&
        config.maxOnScreen > 0 &&
        config.maxPerSecond > 0) {
      final laneCount = math.max(1, (_height / config._rowHeight).floor());
      _lanes = List.filled(laneCount, null);
      // 屏幕旋转或调整外观只重排在屏项。保留行程比例和限流窗口，暂停时也能预览。
      if (_lanes.isNotEmpty && reflow) {
        final sample = clock._sample();
        final oldTravel = previousStyle.followSpeed
            ? sample.scaled
            : sample.elapsed;
        _travel = config.followSpeed ? sample.scaled : sample.elapsed;
        for (final entry in entries) {
          if (_active.length >= config.maxOnScreen) break;
          if (!config._allows(entry.item)) continue;
          final progress = (oldTravel - entry.start) / previousStyle._duration;
          if (progress < 1) {
            _place(entry.item, _travel - (progress * config._duration).round());
          }
        }
      }
      _step(notify: false);
    }
    if (notify) notifyListeners();
  }

  void _synchronize() {
    if (_revision != clock._revision) {
      _revision = clock._revision;
      if (_source != clock._source) {
        _source = clock._source;
        _timeline = _loaded = const [];
        _clearCache();
      }
      _reset(position: clock._anchor.position);
      return;
    }
    _step();
  }

  void _step({bool notify = true}) {
    if (_disposed || _lanes.isEmpty) return;
    final sample = clock._sample();
    _travel = config.followSpeed ? sample.scaled : sample.elapsed;
    final hadActive = _active.isNotEmpty;
    final duration = config._duration;
    // 所有轨道时长相同，先进先出，不在每帧复制或遍历整张表查找过期项。
    while (_active.isNotEmpty && _travel - _active.first.start >= duration) {
      final entry = _active.removeFirst();
      if (_lanes[entry.lane] == entry) _lanes[entry.lane] = null;
      entry.glyph.pins--;
      entry.glyph.disposeIfUnused();
    }
    while (_recent.isNotEmpty && sample.elapsed - _recent.first >= _second) {
      _recent.removeFirst();
    }

    if (clock.advancing) {
      _emit(sample);
    }
    if (!clock.advancing || _active.isEmpty) {
      _stop();
      // 两条弹幕之间无需空转。只登记一次唤醒，暂停、校时及变速都会重算。
      if (clock.advancing && _index < _timeline.length) {
        final delay = (_due(_index) - sample.position) / clock.playbackRate;
        _wake = Timer(
          Duration(milliseconds: math.max(1, (delay / 1000).ceil())),
          _step,
        );
      }
    } else if (!isTickerActive) {
      _wake?.cancel();
      _wake = null;
      _ticker!.start();
    }
    if (notify && (hadActive || _active.isNotEmpty)) notifyListeners();
  }

  void _emit(_Sample sample) {
    var misses = 0;
    while (_index < _timeline.length && _due(_index) <= sample.position) {
      // 拥塞时整段丢弃，避免同一帧为密集的冲突项反复测量文字。
      if (_active.length >= config.maxOnScreen ||
          _recent.length >= config.maxPerSecond ||
          misses >= 32) {
        _index = _lowerBound(sample.position + 1);
        return;
      }
      if (_place(_timeline[_index++], _travel)) {
        _recent.add(sample.elapsed);
      } else {
        misses++;
      }
    }
  }

  bool _place(AnimeDanmakuItem item, int start) {
    final glyph = _glyph(item);
    final lane = _chooseLane(item.mode, glyph.width, start);
    if (lane == null) return false;
    glyph.pins++;
    final rowHeight = math.min(_height, config._rowHeight);
    final y = lane * rowHeight + (rowHeight - glyph.height) / 2;
    final entry = _Active(item, glyph, lane, start, y);
    _lanes[lane] = entry;
    _active.add(entry);
    return true;
  }

  int? _chooseLane(AnimeDanmakuMode mode, double width, int start) {
    final count = _lanes.length;
    if (config.massive) {
      final slot = _nextLane++ % count;
      return mode == AnimeDanmakuMode.bottom ? count - slot - 1 : slot;
    }
    for (var i = 0; i < count; i++) {
      final lane = mode == AnimeDanmakuMode.bottom ? count - i - 1 : i;
      final last = _lanes[lane];
      if (last == null) return lane;
      if (!last.scrolling || mode != AnimeDanmakuMode.scroll) continue;
      // 同时长、匀速运动，两条之间的间距是线性函数。只需检查两个端点：
      // 此刻前条尾部已入屏，前条出屏时后条头部仍在左边界右侧。
      final age = (start - last.start) / config._duration;
      final widest = math.max(last.glyph.width, width);
      if ((_size.width + widest) * age >= widest + 1) return lane;
    }
    return null;
  }

  _Glyph _glyph(AnimeDanmakuItem item) {
    final argb = config.color ? item.colorArgb : 0xffffffff;
    final key = (item.text, argb);
    final ink = Color(argb);
    final result =
        _cache.remove(key) ??
        _Glyph(
          item.text,
          ink.withValues(alpha: ink.a * config.opacity),
          config,
        );
    _cache[key] = result;
    if (_cache.length > textCacheCapacity) {
      final oldest = _cache.remove(_cache.keys.first)!;
      oldest.cached = false;
      oldest.disposeIfUnused();
    }
    return result;
  }

  void _clearCache() {
    for (final glyph in _cache.values) {
      glyph.cached = false;
      glyph.disposeIfUnused();
    }
    _cache.clear();
  }

  void _paint(Canvas canvas) {
    if (_active.isEmpty) return;
    canvas.save();
    canvas.clipRect(Rect.fromLTWH(0, 0, _size.width, _height));
    for (final entry in _active) {
      entry.glyph.paint(
        canvas,
        entry.origin(_size.width, _travel, config._duration),
        entry.item.selfSend,
      );
    }
    canvas.restore();
  }

  @override
  void dispose() {
    _disposed = true;
    clock.removeListener(_synchronize);
    final owner = _owner;
    if (owner != null) _detach(owner);
    _clearCache();
    _timeline = _loaded = const [];
    super.dispose();
  }
}

class AnimeDanmakuOverlay extends StatefulWidget {
  const AnimeDanmakuOverlay({super.key, required this.controller});

  final AnimeDanmakuController controller;

  @override
  State<AnimeDanmakuOverlay> createState() => _AnimeDanmakuOverlayState();
}

class _AnimeDanmakuOverlayState extends State<AnimeDanmakuOverlay>
    with TickerProviderStateMixin {
  @override
  void didUpdateWidget(AnimeDanmakuOverlay oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.controller != oldWidget.controller) {
      oldWidget.controller._detach(this);
    }
  }

  @override
  Widget build(BuildContext context) {
    final enabled = TickerMode.valuesOf(context).enabled;
    return IgnorePointer(
      child: RepaintBoundary(
        child: LayoutBuilder(
          builder: (context, constraints) {
            final size = constraints.biggest;
            widget.controller._attach(
              this,
              size.isFinite ? size : Size.zero,
              enabled,
            );
            return CustomPaint(
              size: size.isFinite ? size : Size.zero,
              painter: _DanmakuPainter(widget.controller, enabled),
            );
          },
        ),
      ),
    );
  }

  @override
  void dispose() {
    widget.controller._detach(this);
    super.dispose();
  }
}

class _DanmakuPainter extends CustomPainter {
  _DanmakuPainter(this.controller, this.enabled) : super(repaint: controller);

  final AnimeDanmakuController controller;
  final bool enabled;

  @override
  void paint(Canvas canvas, Size size) => controller._paint(canvas);

  @override
  bool shouldRepaint(_DanmakuPainter oldDelegate) =>
      controller != oldDelegate.controller || enabled != oldDelegate.enabled;
}
