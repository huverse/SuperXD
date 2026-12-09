import 'dart:math' as math;
import 'dart:ui' show lerpDouble;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'package:superxd/domain/week.dart';
import 'package:superxd/theme/campus_glass_surface.dart';
import 'package:superxd/theme/campus_icons.dart';
import 'package:superxd/theme/campus_motion.dart';
import 'package:superxd/theme/campus_palette.dart';
import 'package:superxd/theme/campus_tokens.dart';
import 'package:superxd/theme/glass_panel.dart';

// [人工决策-2026-12-09 23:09:51] 今天页顶栏日期/星期/周次长按罗盘：
// 长按日期周次栏激活圆形光感玻璃罗盘，支持「单指长按后不松手直接滑动旋转」与「长按松手留驻罗盘再拨动/点选」两种手势流；
// 上半圆顺时针/逆时针滑动旋转切换第 1..N 周（每格轻震、中心实时显示周次与日期范围），
// 下半圆滑动旋转切换「日程」卡片与「周课表」垂直网格，中心死区与点击外部取消。

enum TodayViewMode { daily, week }

extension TodayViewModeStorage on TodayViewMode {
  String get storageKey => this == TodayViewMode.week ? 'week' : 'daily';
  String get label => this == TodayViewMode.week ? '周课表' : '日程';

  static TodayViewMode fromStorage(String value) =>
      value == 'week' ? TodayViewMode.week : TodayViewMode.daily;
}

enum CompassZone { neutral, upperWeek, lowerMode }

// 上半圆周次刻度弧起止角（弧度）：-165°（左侧第 1 周）顺时针到 -15°（右侧末周），避开水平分界线防误跨区。
const _kUpperStartRad = -165.0 * math.pi / 180.0;
const _kUpperEndRad = -15.0 * math.pi / 180.0;
const _kLowerLeftStartRad = 96.0 * math.pi / 180.0;
const _kLowerLeftEndRad = 165.0 * math.pi / 180.0;
const _kLowerRightStartRad = 15.0 * math.pi / 180.0;
const _kLowerRightEndRad = 84.0 * math.pi / 180.0;

// 罗盘内部紧凑辅助标注字号（相对 14px 令牌下探，中心主数值仍保持 17–18px）。
const _kCompassMicroSize = CampusFontSize.secondary - 2;

class CompassResolution {
  const CompassResolution({
    required this.zone,
    required this.week,
    required this.mode,
    this.angle,
  });
  final CompassZone zone;
  final int week;
  final TodayViewMode mode;
  final double? angle;
}

// 纯函数：将相对原点的拖拽向量（长按起手点或罗盘圆心）映射为上半圆周次 / 下半圆视图模式 / 中心死区。
CompassResolution resolveCompassVector({
  required Offset delta,
  required double deadzone,
  required int weekCount,
  required int currentWeek,
  required TodayViewMode currentMode,
  required CompassZone previousZone,
  required TodayViewMode previousMode,
}) {
  final safeCount = math.max(1, weekCount);
  final clampedCurrent = currentWeek.clamp(1, safeCount);
  if (delta.distance < deadzone) {
    return CompassResolution(
      zone: CompassZone.neutral,
      week: clampedCurrent,
      mode: currentMode,
    );
  }
  final angle = math.atan2(delta.dy, delta.dx);
  // 上半圆（dy < 0）：从左（-165°）到右（-15°）单调映射第 1..N 周。
  if (delta.dy < 0) {
    final t = ((angle - _kUpperStartRad) / (_kUpperEndRad - _kUpperStartRad)).clamp(0.0, 1.0);
    final week = safeCount <= 1 ? 1 : (1 + (t * (safeCount - 1)).round()).clamp(1, safeCount);
    return CompassResolution(
      zone: CompassZone.upperWeek,
      week: week,
      mode: currentMode,
      angle: angle.clamp(_kUpperStartRad, _kUpperEndRad),
    );
  }
  // 下半圆（dy >= 0）：左侧日程、右侧周课表；中线附近保留 ±6dp 滞回防抖，垂直正下拉默认指向切换目标。
  final TodayViewMode mode;
  if (delta.dx < -6) {
    mode = TodayViewMode.daily;
  } else if (delta.dx > 6) {
    mode = TodayViewMode.week;
  } else if (previousZone == CompassZone.lowerMode) {
    mode = previousMode;
  } else {
    mode = currentMode == TodayViewMode.daily ? TodayViewMode.week : TodayViewMode.daily;
  }
  return CompassResolution(
    zone: CompassZone.lowerMode,
    week: clampedCurrent,
    mode: mode,
    angle: angle.clamp(_kLowerRightStartRad, _kLowerLeftEndRad),
  );
}

// 第 week 周在罗盘上半圆对应的弧度位置（与 resolveCompassVector 互逆，刻度与手势严格对齐）。
double weekAngleOnCompass(int week, int weekCount) {
  if (weekCount <= 1) return -math.pi / 2;
  final t = ((week - 1) / (weekCount - 1)).clamp(0.0, 1.0);
  return _kUpperStartRad + t * (_kUpperEndRad - _kUpperStartRad);
}

class _CompassState {
  const _CompassState({
    required this.anchorRect,
    required this.currentWeek,
    required this.todayWeek,
    required this.weekCount,
    required this.termStartDate,
    required this.currentMode,
    required this.zone,
    required this.selectedWeek,
    required this.selectedMode,
    required this.interactive,
    this.pointerAngle,
  });

  final Rect anchorRect;
  final int currentWeek;
  final int? todayWeek;
  final int weekCount;
  final String termStartDate;
  final TodayViewMode currentMode;
  final CompassZone zone;
  final int selectedWeek;
  final TodayViewMode selectedMode;
  final bool interactive;
  final double? pointerAngle;

  _CompassState copyWith({
    CompassZone? zone,
    int? selectedWeek,
    TodayViewMode? selectedMode,
    bool? interactive,
    double? pointerAngle,
    bool clearAngle = false,
  }) => _CompassState(
    anchorRect: anchorRect,
    currentWeek: currentWeek,
    todayWeek: todayWeek,
    weekCount: weekCount,
    termStartDate: termStartDate,
    currentMode: currentMode,
    zone: zone ?? this.zone,
    selectedWeek: selectedWeek ?? this.selectedWeek,
    selectedMode: selectedMode ?? this.selectedMode,
    interactive: interactive ?? this.interactive,
    pointerAngle: clearAngle ? null : (pointerAngle ?? this.pointerAngle),
  );
}

// 今天页罗盘生命周期控制器：挂载根 OverlayEntry，统一管理层数登记、背景云雾暂停、触觉反馈与安全释放。
class TodayCompassController {
  final ValueNotifier<bool> open = ValueNotifier<bool>(false);

  OverlayEntry? _entry;
  ValueNotifier<_CompassState>? _state;
  GlobalKey<_TodayCompassOverlayState>? _viewKey;
  Offset? _holdOrigin;
  bool _holdMovedOut = false;
  bool _overlayCounted = false;
  VoidCallback? _interactionHold;
  ValueChanged<int>? _onCommitWeek;
  ValueChanged<TodayViewMode>? _onCommitMode;

  bool get isOpen => _entry != null;

  void beginHold({
    required BuildContext context,
    required Offset origin,
    required Rect anchorRect,
    required int currentWeek,
    required int? todayWeek,
    required int weekCount,
    required String termStartDate,
    required TodayViewMode currentMode,
    required ValueChanged<int> onCommitWeek,
    required ValueChanged<TodayViewMode> onCommitMode,
  }) {
    _open(
      context: context,
      origin: origin,
      anchorRect: anchorRect,
      currentWeek: currentWeek,
      todayWeek: todayWeek,
      weekCount: weekCount,
      termStartDate: termStartDate,
      currentMode: currentMode,
      interactive: false,
      onCommitWeek: onCommitWeek,
      onCommitMode: onCommitMode,
    );
  }

  // 读屏或键盘无障碍路径：直接以留驻交互模式打开罗盘。
  void openInteractive({
    required BuildContext context,
    required Rect anchorRect,
    required int currentWeek,
    required int? todayWeek,
    required int weekCount,
    required String termStartDate,
    required TodayViewMode currentMode,
    required ValueChanged<int> onCommitWeek,
    required ValueChanged<TodayViewMode> onCommitMode,
  }) {
    _open(
      context: context,
      origin: null,
      anchorRect: anchorRect,
      currentWeek: currentWeek,
      todayWeek: todayWeek,
      weekCount: weekCount,
      termStartDate: termStartDate,
      currentMode: currentMode,
      interactive: true,
      onCommitWeek: onCommitWeek,
      onCommitMode: onCommitMode,
    );
  }

  void _open({
    required BuildContext context,
    required Offset? origin,
    required Rect anchorRect,
    required int currentWeek,
    required int? todayWeek,
    required int weekCount,
    required String termStartDate,
    required TodayViewMode currentMode,
    required bool interactive,
    required ValueChanged<int> onCommitWeek,
    required ValueChanged<TodayViewMode> onCommitMode,
  }) {
    dismiss(immediate: true);
    final overlay = Overlay.maybeOf(context, rootOverlay: true);
    if (overlay == null) return;
    HapticFeedback.mediumImpact();
    _holdOrigin = origin;
    _holdMovedOut = false;
    _onCommitWeek = onCommitWeek;
    _onCommitMode = onCommitMode;
    final safeCount = math.max(1, weekCount);
    final clampedWeek = currentWeek.clamp(1, safeCount);
    final notifier = ValueNotifier<_CompassState>(
      _CompassState(
        anchorRect: anchorRect,
        currentWeek: clampedWeek,
        todayWeek: todayWeek,
        weekCount: safeCount,
        termStartDate: termStartDate,
        currentMode: currentMode,
        zone: CompassZone.neutral,
        selectedWeek: clampedWeek,
        selectedMode: currentMode,
        interactive: interactive,
      ),
    );
    final key = GlobalKey<_TodayCompassOverlayState>();
    _state = notifier;
    _viewKey = key;
    if (!_overlayCounted) {
      _overlayCounted = true;
      shiftCampusOverlayDepth(1);
    }
    _interactionHold ??= campusInteractionActive.acquire();
    final entry = OverlayEntry(
      builder: (_) => _TodayCompassOverlay(
        key: key,
        state: notifier,
        onUpdateVector: _applyVector,
        onCommitCurrent: _commitAndClose,
        onCommitWeek: (week) {
          final callback = _onCommitWeek;
          dismiss();
          callback?.call(week);
        },
        onCommitMode: (mode) {
          final callback = _onCommitMode;
          dismiss();
          callback?.call(mode);
        },
        onCancel: dismiss,
      ),
    );
    _entry = entry;
    overlay.insert(entry);
    open.value = true;
  }

  void updateHold(Offset globalPosition) {
    final origin = _holdOrigin;
    final notifier = _state;
    if (origin == null || notifier == null || notifier.value.interactive) return;
    final delta = globalPosition - origin;
    if (delta.distance >= 18.0) _holdMovedOut = true;
    _applyVector(delta, deadzone: 18.0);
  }

  void endHold() {
    final notifier = _state;
    if (notifier == null || notifier.value.interactive) return;
    final current = notifier.value;
    _holdOrigin = null;
    if (current.zone != CompassZone.neutral) {
      _commitAndClose();
      return;
    }
    // 长按激活后手指未离开死区即抬起：罗盘留驻打开，用户可直接用拇指在圆盘上下半区旋转或点选；
    // 若曾划出选择区又特意退回中心死区松手，则视为取消并关闭。
    if (!_holdMovedOut) {
      notifier.value = current.copyWith(interactive: true, clearAngle: true);
    } else {
      dismiss();
    }
  }

  void _applyVector(Offset delta, {required double deadzone}) {
    final notifier = _state;
    if (notifier == null) return;
    final prev = notifier.value;
    final resolved = resolveCompassVector(
      delta: delta,
      deadzone: deadzone,
      weekCount: prev.weekCount,
      currentWeek: prev.currentWeek,
      currentMode: prev.currentMode,
      previousZone: prev.zone,
      previousMode: prev.selectedMode,
    );
    final haptic = switch (resolved.zone) {
      CompassZone.upperWeek => prev.zone != CompassZone.upperWeek || prev.selectedWeek != resolved.week,
      CompassZone.lowerMode => prev.zone != CompassZone.lowerMode || prev.selectedMode != resolved.mode,
      CompassZone.neutral => false,
    };
    if (haptic) HapticFeedback.selectionClick();
    notifier.value = prev.copyWith(
      zone: resolved.zone,
      selectedWeek: resolved.week,
      selectedMode: resolved.mode,
      pointerAngle: resolved.angle,
      clearAngle: resolved.angle == null,
    );
  }

  void _commitAndClose() {
    final current = _state?.value;
    if (current == null) {
      dismiss();
      return;
    }
    final commitWeek = _onCommitWeek;
    final commitMode = _onCommitMode;
    dismiss();
    switch (current.zone) {
      case CompassZone.upperWeek:
        if (current.selectedWeek != current.currentWeek) {
          commitWeek?.call(current.selectedWeek);
        }
      case CompassZone.lowerMode:
        if (current.selectedMode != current.currentMode) {
          commitMode?.call(current.selectedMode);
        }
      case CompassZone.neutral:
        break;
    }
  }

  void dismiss({bool immediate = false}) {
    if (_entry == null) return;
    _holdOrigin = null;
    _holdMovedOut = false;
    _onCommitWeek = null;
    _onCommitMode = null;
    _releaseOverlayFlags();
    final view = _viewKey?.currentState;
    if (immediate || view == null || !view.mounted) {
      _removeEntry();
    } else {
      final entry = _entry;
      final state = _state;
      _entry = null;
      _state = null;
      _viewKey = null;
      open.value = false;
      view.close().whenComplete(() {
        entry?.remove();
        state?.dispose();
      });
    }
  }

  void _releaseOverlayFlags() {
    if (_overlayCounted) {
      _overlayCounted = false;
      shiftCampusOverlayDepth(-1);
    }
    if (_interactionHold case final release?) {
      _interactionHold = null;
      release();
    }
  }

  void _removeEntry({bool notify = true}) {
    final entry = _entry;
    final state = _state;
    _entry = null;
    _state = null;
    _viewKey = null;
    entry?.remove();
    state?.dispose();
    if (notify && open.value) open.value = false;
  }

  void dispose() {
    _releaseOverlayFlags();
    _removeEntry(notify: false);
    open.dispose();
  }
}

class _TodayCompassOverlay extends StatefulWidget {
  const _TodayCompassOverlay({
    super.key,
    required this.state,
    required this.onUpdateVector,
    required this.onCommitCurrent,
    required this.onCommitWeek,
    required this.onCommitMode,
    required this.onCancel,
  });

  final ValueNotifier<_CompassState> state;
  final void Function(Offset delta, {required double deadzone}) onUpdateVector;
  final VoidCallback onCommitCurrent;
  final ValueChanged<int> onCommitWeek;
  final ValueChanged<TodayViewMode> onCommitMode;
  final VoidCallback onCancel;

  @override
  State<_TodayCompassOverlay> createState() => _TodayCompassOverlayState();
}

class _TodayCompassOverlayState extends State<_TodayCompassOverlay>
    with SingleTickerProviderStateMixin {
  late final _controller = AnimationController(
    vsync: CampusFirstFrameVsync(this),
    duration: const Duration(milliseconds: 220),
    reverseDuration: const Duration(milliseconds: 160),
  );
  late final _reveal = CurvedAnimation(
    parent: _controller,
    curve: Curves.easeOutCubic,
    reverseCurve: Curves.easeInCubic,
  );
  late final _scale = CurvedAnimation(
    parent: _controller,
    curve: Curves.easeOutBack,
    reverseCurve: Curves.easeInCubic,
  );
  bool _closing = false;
  bool _panning = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || _closing) return;
      if (MediaQuery.disableAnimationsOf(context)) {
        _controller.value = 1;
      } else {
        _controller.forward();
      }
    });
  }

  Future<void> close() async {
    if (_closing) return;
    _closing = true;
    if (!mounted || MediaQuery.disableAnimationsOf(context)) {
      _controller.value = 0;
      return;
    }
    await _controller.reverse();
  }

  @override
  void dispose() {
    _scale.dispose();
    _reveal.dispose();
    _controller.dispose();
    super.dispose();
  }

  String _weekRangeShort(String termStartDate, int week) {
    final range = weekRange(termStartDate, week);
    final s = parseIsoDate(range.start);
    final e = parseIsoDate(range.end);
    return '${s.month}/${s.day}–${e.month}/${e.day}';
  }

  @override
  Widget build(BuildContext context) {
    final media = MediaQuery.of(context);
    final palette = CampusPalette.of(context);
    final reduceMotion = media.disableAnimations;

    return LayoutBuilder(
      builder: (context, constraints) => ValueListenableBuilder<_CompassState>(
        valueListenable: widget.state,
        builder: (context, current, _) {
          final overlaySize = constraints.biggest.isFinite ? constraints.biggest : media.size;
          final maxVertical = math.max(180.0, overlaySize.height - media.padding.top - media.padding.bottom - 96);
          final diameter = math.min(math.min(overlaySize.width - 32.0, 268.0), maxVertical).clamp(180.0, 268.0);
          final radius = diameter / 2;
          final idealTop = math.max(media.padding.top + 12.0, current.anchorRect.bottom + 12.0);
          final maxTop = math.max(media.padding.top + 12.0, overlaySize.height - media.padding.bottom - diameter - 24.0);
          final top = idealTop.clamp(media.padding.top + 12.0, maxTop);
          final left = (overlaySize.width - diameter) / 2;
          final dialCenterLocal = Offset(radius, radius);
          final hubDeadzone = radius * .34;

        void handleDialLocal(Offset localPosition) {
          widget.onUpdateVector(localPosition - dialCenterLocal, deadzone: hubDeadzone);
        }

        final dialBody = _buildDialBody(
          context,
          current: current,
          palette: palette,
          diameter: diameter,
          radius: radius,
        );

        final interactiveDial = current.interactive
            ? GestureDetector(
                behavior: HitTestBehavior.opaque,
                onPanStart: (details) {
                  _panning = true;
                  handleDialLocal(details.localPosition);
                },
                onPanUpdate: (details) => handleDialLocal(details.localPosition),
                onPanEnd: (_) {
                  _panning = false;
                  widget.onCommitCurrent();
                },
                onPanCancel: () {
                  // 轻点扇区时 Tap 胜出也会触发 onPanCancel；仅在真正已开始拖拽被系统中断时才取消罗盘。
                  if (!_panning) return;
                  _panning = false;
                  widget.onCancel();
                },
                onTapUp: (details) {
                  handleDialLocal(details.localPosition);
                  if (widget.state.value.zone == CompassZone.neutral) {
                    widget.onCancel();
                  } else {
                    widget.onCommitCurrent();
                  }
                },
                child: dialBody,
              )
            : dialBody;

        return Stack(
          children: [
            // 轻压暗遮罩（无整屏逐帧模糊，遵守弹窗遮罩人工决策）；留驻态点击外部关闭。
            Positioned.fill(
              child: AnimatedBuilder(
                animation: _reveal,
                builder: (context, child) => ColoredBox(
                  color: Colors.black.withValues(alpha: (palette.isDark ? .42 : .20) * _reveal.value),
                  child: child,
                ),
                child: current.interactive
                    ? GestureDetector(
                        behavior: HitTestBehavior.opaque,
                        onTap: widget.onCancel,
                        child: const SizedBox.expand(),
                      )
                    : const IgnorePointer(child: SizedBox.expand()),
              ),
            ),
            Positioned(
              left: left,
              top: top,
              width: diameter,
              height: diameter,
              child: Semantics(
                key: const ValueKey('today-compass-dial'),
                scopesRoute: true,
                explicitChildNodes: true,
                label: '课表罗盘，上半圆切换周次，下半圆切换日程与周课表',
                child: CampusOverlayReveal(
                  animation: _reveal,
                  child: AnimatedBuilder(
                    animation: _scale,
                    child: CampusOverlayGlass(
                      radius: radius,
                      floating: true,
                      child: interactiveDial,
                    ),
                    builder: (context, child) => Transform.scale(
                      scale: reduceMotion ? 1.0 : lerpDouble(.88, 1.0, _scale.value)!,
                      child: child,
                    ),
                  ),
                ),
              ),
            ),
          ],
        );
      },
    ),
    );
  }

  Widget _buildDialBody(
    BuildContext context, {
    required _CompassState current,
    required CampusPalette palette,
    required double diameter,
    required double radius,
  }) {
    final upperActive = current.zone == CompassZone.upperWeek;
    final lowerActive = current.zone == CompassZone.lowerMode;
    final dailyHighlighted =
        (lowerActive && current.selectedMode == TodayViewMode.daily) ||
        (!lowerActive && current.currentMode == TodayViewMode.daily);
    final weekHighlighted =
        (lowerActive && current.selectedMode == TodayViewMode.week) ||
        (!lowerActive && current.currentMode == TodayViewMode.week);

    final centerTitle = switch (current.zone) {
      CompassZone.upperWeek => '第${current.selectedWeek}周',
      CompassZone.lowerMode => current.selectedMode.label,
      CompassZone.neutral => '第${current.currentWeek}周',
    };
    final centerSubtitle = switch (current.zone) {
      CompassZone.upperWeek =>
        current.selectedWeek == current.todayWeek
            ? '本周'
            : _weekRangeShort(current.termStartDate, current.selectedWeek),
      CompassZone.lowerMode =>
        current.selectedMode != current.currentMode ? '松手切换' : '当前视图',
      CompassZone.neutral => current.currentMode.label,
    };

    const tabular = [FontFeature.tabularFigures()];
    final hubWidth = radius * .72;

    Widget modeLabel({
      required TodayViewMode mode,
      required IconData icon,
      required bool highlighted,
      required bool targeted,
    }) {
      final color = targeted
          ? palette.navAccent
          : highlighted
          ? palette.primary
          : palette.onSurfaceVariant;
      final content = Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          CampusIcon(icon, size: 18, color: color),
          const SizedBox(height: CampusGap.hairline),
          Text(
            mode.label,
            maxLines: 1,
            style: TextStyle(
              fontSize: _kCompassMicroSize,
              fontWeight: targeted || highlighted ? FontWeight.w700 : FontWeight.w500,
              height: 1.15,
              color: color,
            ),
          ),
        ],
      );
      if (!current.interactive) return ExcludeSemantics(child: content);
      return Semantics(
        button: true,
        selected: current.currentMode == mode,
        label: '切换到${mode.label}',
        onTap: () => widget.onCommitMode(mode),
        excludeSemantics: true,
        child: content,
      );
    }

    return RepaintBoundary(
      child: Stack(
        fit: StackFit.expand,
        children: [
          CustomPaint(
            painter: _CompassDialPainter(
              palette: palette,
              weekCount: current.weekCount,
              currentWeek: current.currentWeek,
              todayWeek: current.todayWeek,
              selectedWeek: current.selectedWeek,
              currentMode: current.currentMode,
              selectedMode: current.selectedMode,
              zone: current.zone,
              pointerAngle: current.pointerAngle,
            ),
          ),
          // 上半圆「周次」轻量提示。
          Positioned(
            top: radius * .27,
            left: radius * .45,
            right: radius * .45,
            child: ExcludeSemantics(
              child: Text(
                upperActive ? '周次 · ${current.selectedWeek}/${current.weekCount}' : '上滑选周',
                textAlign: TextAlign.center,
                maxLines: 1,
                style: TextStyle(
                  fontSize: _kCompassMicroSize,
                  fontWeight: upperActive ? FontWeight.w600 : FontWeight.w500,
                  color: upperActive ? palette.navAccent : palette.onSurfaceVariant,
                  fontFeatures: tabular,
                ),
              ),
            ),
          ),
          // 下半圆左扇区：日程卡片。
          Positioned(
            left: radius * .17,
            top: radius * 1.34,
            width: radius * .68,
            child: Center(
              child: modeLabel(
                mode: TodayViewMode.daily,
                icon: CampusIcons.dailySchedule,
                highlighted: dailyHighlighted,
                targeted: lowerActive && current.selectedMode == TodayViewMode.daily,
              ),
            ),
          ),
          // 下半圆右扇区：周课表。
          Positioned(
            right: radius * .17,
            top: radius * 1.34,
            width: radius * .68,
            child: Center(
              child: modeLabel(
                mode: TodayViewMode.week,
                icon: CampusIcons.weekGrid,
                highlighted: weekHighlighted,
                targeted: lowerActive && current.selectedMode == TodayViewMode.week,
              ),
            ),
          ),
          // 中心圆盘读数（实时显示所选周次与日期区间，或即将切换的视图模式）。
          Center(
            child: SizedBox(
              width: hubWidth,
              child: ExcludeSemantics(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(
                      centerTitle,
                      key: const ValueKey('today-compass-title'),
                      textAlign: TextAlign.center,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: current.zone == CompassZone.lowerMode ? CampusFontSize.cardTitle : CampusFontSize.title,
                        fontWeight: FontWeight.w700,
                        height: 1.15,
                        color: current.zone == CompassZone.neutral ? palette.onSurface : palette.accentText,
                        fontFeatures: tabular,
                      ),
                    ),
                    const SizedBox(height: CampusGap.hairline),
                    Text(
                      centerSubtitle,
                      key: const ValueKey('today-compass-subtitle'),
                      textAlign: TextAlign.center,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: _kCompassMicroSize,
                        fontWeight: FontWeight.w500,
                        height: 1.15,
                        color: palette.onSurfaceVariant,
                        fontFeatures: tabular,
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _CompassDialPainter extends CustomPainter {
  const _CompassDialPainter({
    required this.palette,
    required this.weekCount,
    required this.currentWeek,
    required this.todayWeek,
    required this.selectedWeek,
    required this.currentMode,
    required this.selectedMode,
    required this.zone,
    required this.pointerAngle,
  });

  final CampusPalette palette;
  final int weekCount;
  final int currentWeek;
  final int? todayWeek;
  final int selectedWeek;
  final TodayViewMode currentMode;
  final TodayViewMode selectedMode;
  final CompassZone zone;
  final double? pointerAngle;

  @override
  void paint(Canvas canvas, Size size) {
    final center = size.center(Offset.zero);
    final radius = size.shortestSide / 2;
    final hubRadius = radius * .39;
    final outerTrack = radius - 14.0;
    final tickInner = radius - 22.0;
    final tickOuter = radius - 10.0;

    // 1. 水平赤道分割线（分隔上半圆周次区与下半圆视图区，避开中心圆盘）。
    final equatorPaint = Paint()
      ..color = palette.outlineSubtle.withValues(alpha: palette.isDark ? .45 : .65)
      ..strokeWidth = 1.0;
    canvas
      ..drawLine(Offset(14, center.dy), Offset(center.dx - hubRadius - 4, center.dy), equatorPaint)
      ..drawLine(Offset(center.dx + hubRadius + 4, center.dy), Offset(size.width - 14, center.dy), equatorPaint);

    // 2. 下半圆双扇区背景与激活外弧（左：日程，右：周课表）。
    void drawModeSector(TodayViewMode mode, double startRad, double endRad) {
      final targeted = zone == CompassZone.lowerMode && selectedMode == mode;
      final isCurrent = currentMode == mode;
      final outerR = radius - 10.0;
      final innerR = hubRadius + 4.0;
      final sectorPath = Path()
        ..arcTo(Rect.fromCircle(center: center, radius: outerR), startRad, endRad - startRad, false)
        ..arcTo(Rect.fromCircle(center: center, radius: innerR), endRad, -(endRad - startRad), false)
        ..close();
      if (targeted) {
        canvas.drawPath(
          sectorPath,
          Paint()..color = palette.accent.withValues(alpha: palette.isDark ? .32 : .18),
        );
        canvas.drawArc(
          Rect.fromCircle(center: center, radius: outerR),
          startRad,
          endRad - startRad,
          false,
          Paint()
            ..color = palette.accent
            ..strokeWidth = 3.0
            ..strokeCap = StrokeCap.round
            ..style = PaintingStyle.stroke,
        );
      } else if (isCurrent) {
        canvas.drawPath(
          sectorPath,
          Paint()..color = palette.selectedFill,
        );
        canvas.drawArc(
          Rect.fromCircle(center: center, radius: outerR),
          startRad,
          endRad - startRad,
          false,
          Paint()
            ..color = palette.accentText.withValues(alpha: .55)
            ..strokeWidth = 2.0
            ..strokeCap = StrokeCap.round
            ..style = PaintingStyle.stroke,
        );
      } else {
        canvas.drawArc(
          Rect.fromCircle(center: center, radius: outerR),
          startRad,
          endRad - startRad,
          false,
          Paint()
            ..color = palette.outlineSubtle.withValues(alpha: palette.isDark ? .32 : .48)
            ..strokeWidth = 1.2
            ..strokeCap = StrokeCap.round
            ..style = PaintingStyle.stroke,
        );
      }
    }

    drawModeSector(TodayViewMode.daily, _kLowerLeftStartRad, _kLowerLeftEndRad);
    drawModeSector(TodayViewMode.week, _kLowerRightStartRad, _kLowerRightEndRad);

    // 3. 上半圆周次刻度轨道与进度弧。
    final upperRect = Rect.fromCircle(center: center, radius: outerTrack);
    canvas.drawArc(
      upperRect,
      _kUpperStartRad,
      _kUpperEndRad - _kUpperStartRad,
      false,
      Paint()
        ..color = palette.outlineSubtle.withValues(alpha: palette.isDark ? .38 : .52)
        ..strokeWidth = 2.0
        ..strokeCap = StrokeCap.round
        ..style = PaintingStyle.stroke,
    );

    final activeWeek = zone == CompassZone.upperWeek ? selectedWeek : currentWeek;
    final activeAngle = weekAngleOnCompass(activeWeek, weekCount);
    if (zone == CompassZone.upperWeek) {
      // 上半圆激活态高光扇环与进度流光。
      final highlightSweep = weekCount <= 1 ? .24 : math.max(.12, (_kUpperEndRad - _kUpperStartRad) / weekCount);
      final wedgeStart = (activeAngle - highlightSweep / 2).clamp(_kUpperStartRad, _kUpperEndRad);
      final wedgeEnd = (activeAngle + highlightSweep / 2).clamp(_kUpperStartRad, _kUpperEndRad);
      final wedgePath = Path()
        ..arcTo(Rect.fromCircle(center: center, radius: outerTrack + 4), wedgeStart, wedgeEnd - wedgeStart, false)
        ..arcTo(Rect.fromCircle(center: center, radius: hubRadius + 4), wedgeEnd, -(wedgeEnd - wedgeStart), false)
        ..close();
      canvas.drawPath(
        wedgePath,
        Paint()..color = palette.accent.withValues(alpha: palette.isDark ? .26 : .15),
      );
      canvas.drawArc(
        upperRect,
        _kUpperStartRad,
        math.max(.01, activeAngle - _kUpperStartRad),
        false,
        Paint()
          ..color = palette.accent
          ..strokeWidth = 3.0
          ..strokeCap = StrokeCap.round
          ..style = PaintingStyle.stroke,
      );
    }

    // 批量画全部静态周次刻度（单路径一次提交，Impeller 零逐条提交开销）。
    final inactiveTicks = Path();
    for (var w = 1; w <= weekCount; w++) {
      if (w == activeWeek) continue;
      final a = weekAngleOnCompass(w, weekCount);
      final major = w == 1 || w == weekCount || w % 5 == 0;
      final r0 = major ? tickInner - 2.0 : tickInner + 1.5;
      final r1 = tickOuter;
      inactiveTicks
        ..moveTo(center.dx + math.cos(a) * r0, center.dy + math.sin(a) * r0)
        ..lineTo(center.dx + math.cos(a) * r1, center.dy + math.sin(a) * r1);
    }
    canvas.drawPath(
      inactiveTicks,
      Paint()
        ..color = palette.outline.withValues(alpha: palette.isDark ? .55 : .48)
        ..strokeWidth = 1.4
        ..strokeCap = StrokeCap.round
        ..style = PaintingStyle.stroke,
    );

    // 本周定位点（即使正在拨到别的周也能一眼辨认本周所在位置）。
    if (todayWeek != null && todayWeek! >= 1 && todayWeek! <= weekCount && todayWeek != activeWeek) {
      final todayAngle = weekAngleOnCompass(todayWeek!, weekCount);
      final dotCenter = Offset(
        center.dx + math.cos(todayAngle) * (tickInner - 6.0),
        center.dy + math.sin(todayAngle) * (tickInner - 6.0),
      );
      canvas.drawCircle(dotCenter, 3.0, Paint()..color = palette.navAccent);
    }

    // 当前/目标周次的加粗主刻度与罗盘指针尖。
    final activeColor = zone == CompassZone.upperWeek ? palette.accent : palette.primary;
    canvas.drawLine(
      Offset(center.dx + math.cos(activeAngle) * (tickInner - 5.0), center.dy + math.sin(activeAngle) * (tickInner - 5.0)),
      Offset(center.dx + math.cos(activeAngle) * (tickOuter + 3.0), center.dy + math.sin(activeAngle) * (tickOuter + 3.0)),
      Paint()
        ..color = activeColor
        ..strokeWidth = 3.2
        ..strokeCap = StrokeCap.round,
    );

    // 4. 实时指针指示针（位于中心圆盘外沿指向手指当前弧度）。
    if (pointerAngle case final a? when zone != CompassZone.neutral) {
      final tipAngle = zone == CompassZone.upperWeek ? activeAngle : a;
      final baseR = hubRadius + 2.0;
      final tipR = hubRadius + 11.0;
      final perp = tipAngle + math.pi / 2;
      final needle = Path()
        ..moveTo(center.dx + math.cos(tipAngle) * tipR, center.dy + math.sin(tipAngle) * tipR)
        ..lineTo(center.dx + math.cos(tipAngle) * baseR + math.cos(perp) * 4.5, center.dy + math.sin(tipAngle) * baseR + math.sin(perp) * 4.5)
        ..lineTo(center.dx + math.cos(tipAngle) * baseR - math.cos(perp) * 4.5, center.dy + math.sin(tipAngle) * baseR - math.sin(perp) * 4.5)
        ..close();
      canvas.drawPath(needle, Paint()..color = palette.accent);
    }

    // 5. 中心圆盘底与细边。
    canvas.drawCircle(
      center,
      hubRadius,
      Paint()..color = palette.surface.withValues(alpha: palette.isDark ? .84 : .92),
    );
    canvas.drawCircle(
      center,
      hubRadius,
      Paint()
        ..color = zone == CompassZone.neutral
            ? palette.outlineSubtle.withValues(alpha: palette.isDark ? .55 : .75)
            : palette.accent.withValues(alpha: .85)
        ..strokeWidth = zone == CompassZone.neutral ? 1.0 : 1.8
        ..style = PaintingStyle.stroke,
    );
  }

  @override
  bool shouldRepaint(_CompassDialPainter oldDelegate) =>
      oldDelegate.palette != palette ||
      oldDelegate.weekCount != weekCount ||
      oldDelegate.currentWeek != currentWeek ||
      oldDelegate.todayWeek != todayWeek ||
      oldDelegate.selectedWeek != selectedWeek ||
      oldDelegate.currentMode != currentMode ||
      oldDelegate.selectedMode != selectedMode ||
      oldDelegate.zone != zone ||
      oldDelegate.pointerAngle != pointerAngle;
}
