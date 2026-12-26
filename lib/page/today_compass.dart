import 'dart:math' as math;
import 'dart:ui' show lerpDouble;

import 'package:flutter/material.dart';
import 'package:flutter/physics.dart' show SpringSimulation;
import 'package:flutter/services.dart';

import 'package:superxd/domain/week.dart';
import 'package:superxd/theme/campus_glass_surface.dart';
import 'package:superxd/theme/campus_icons.dart';
import 'package:superxd/theme/campus_motion.dart';
import 'package:superxd/theme/campus_palette.dart';
import 'package:superxd/theme/campus_smart_reach.dart';
import 'package:superxd/theme/native_glass.dart';
import 'package:superxd/theme/campus_tokens.dart';
import 'package:superxd/theme/glass_panel.dart';

// [人工决策-2026-12-09 23:09:51] 今天页顶栏日期/星期/周次长按罗盘：
// 长按日期周次栏激活圆形光感玻璃罗盘，支持「单指长按后不松手直接滑动旋转」与「长按松手留驻罗盘再拨动/点选」两种手势流；
// 上半圆顺时针/逆时针滑动旋转切换第 1..N 周（每格轻震、实时显示周次与日期范围），
// 下半圆滑动旋转切换「日程」卡片与「周课表」垂直网格，中心死区与点击外部取消。
// [人工决策-2026-12-10 13:12:00] 罗盘人机工程与防断触优化（用户真机实测反馈选周时手挡视线且滑动位置过高易断触）：
// 1）罗盘主体下移至屏幕中段拇指舒适区（约 52% 高度），彻底远离顶部状态栏与刘海边缘；
// 2）在罗盘上方悬浮独立玻璃读数 HUD（显示大号周次、日期区间与 5 周联动刻度条），手指在下方罗盘旋转或顶栏横滑时均完全不遮挡视线；
// 3）顶栏连续长按支持水平左右拨动选周（无需向上顶入状态栏）、下滑入盘 1:1 跟随视觉圆心，并对系统 PointerCancel 自动转入居中留驻态防卡死；
// 4）留驻交互态改为全屏范围追踪拖拽并加赤道滞回保护，手指滑出圆环或贴近第 1 周/末周边缘不断触、不误跳视图。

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

class CompassLayout {
  const CompassLayout({
    required this.overlaySize,
    required this.dialRect,
    required this.hudRect,
  });

  final Size overlaySize;
  final Rect dialRect;
  final Rect hudRect;

  // 读数和盘面共用安全边界与水平偏移，命中检测也使用平移后的圆心。
  CompassLayout biased(double side, EdgeInsets safe) {
    final room = side < 0
        ? math.min(dialRect.left, hudRect.left) - safe.left
        : overlaySize.width - math.max(dialRect.right, hudRect.right) - safe.right;
    final shift = Offset(side * (room - CampusGap.large).clamp(0.0, radius * .36), 0);
    return CompassLayout(overlaySize: overlaySize, dialRect: dialRect.shift(shift), hudRect: hudRect.shift(shift));
  }

  double get diameter => dialRect.width;
  double get radius => dialRect.width / 2;
  Offset get dialCenter => dialRect.center;
}

// 计算罗盘主体与上方悬浮读数 HUD 的人机布局：
// 罗盘居中落在屏幕中段拇指区（约 52% 高度），彻底远离状态栏与顶边防断触；HUD 悬浮于罗盘上方，视线完全避开手部操作区。
CompassLayout computeCompassLayout({
  required Size overlaySize,
  required EdgeInsets safePadding,
  required Rect anchorRect,
}) {
  const hudHeight = 82.0;
  const hudGap = 16.0;
  final safeTop = math.max(safePadding.top + 8.0, anchorRect.bottom + 8.0);
  final safeBottom = overlaySize.height - safePadding.bottom - 18.0;
  final usableHeight = math.max(210.0, safeBottom - safeTop);
  final maxDialHeight = math.max(168.0, usableHeight - hudHeight - hudGap);
  final diameter = math
      .min(math.min(overlaySize.width - 36.0, 268.0), maxDialHeight)
      .clamp(168.0, 268.0);
  final minDialTop = safeTop + hudHeight + hudGap;
  final maxDialTop = math.max(minDialTop, safeBottom - diameter);
  // 贴合单手握持拇指自然扇区（约 56% 屏高），上下半圆均落在拇指舒适可达区内，同时彻底远离顶部边缘并给上方 HUD 留足视线空间。
  final desiredDialTop = overlaySize.height * .56 - diameter / 2;
  final dialTop = desiredDialTop.clamp(minDialTop, maxDialTop);
  final dialLeft = (overlaySize.width - diameter) / 2;
  final dialRect = Rect.fromLTWH(dialLeft, dialTop, diameter, diameter);
  final hudWidth = math.min(overlaySize.width - 40.0, 272.0).clamp(180.0, 272.0);
  final hudTop = math.max(safePadding.top + 8.0, dialTop - hudGap - hudHeight);
  final hudRect = Rect.fromLTWH((overlaySize.width - hudWidth) / 2, hudTop, hudWidth, hudHeight);
  return CompassLayout(
    overlaySize: overlaySize,
    dialRect: dialRect,
    hudRect: hudRect,
  );
}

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

// 纯函数：将相对原点的拖拽向量（罗盘圆心或起手点）映射为上半圆周次 / 下半圆视图模式 / 中心死区。
// 含赤道滞回保护：选周贴近左端第 1 周或右端末周略向下偏时不误跳视图，选视图略向上抖动时不误跳周次。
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
  final bool inUpper;
  if (previousZone == CompassZone.upperWeek) {
    final deepLower = delta.dy > 26.0 && angle > _kLowerRightStartRad && angle < _kLowerLeftEndRad;
    inUpper = !deepLower;
  } else if (previousZone == CompassZone.lowerMode) {
    inUpper = delta.dy < -18.0;
  } else {
    inUpper = delta.dy < 0;
  }
  if (inUpper) {
    final clampedAngle = angle >= 0
        ? (delta.dx < 0 ? _kUpperStartRad : _kUpperEndRad)
        : angle.clamp(_kUpperStartRad, _kUpperEndRad);
    final t = ((clampedAngle - _kUpperStartRad) / (_kUpperEndRad - _kUpperStartRad)).clamp(0.0, 1.0);
    final week = safeCount <= 1 ? 1 : (1 + (t * (safeCount - 1)).round()).clamp(1, safeCount);
    return CompassResolution(
      zone: CompassZone.upperWeek,
      week: week,
      mode: currentMode,
      angle: clampedAngle,
    );
  }
  // 下半圆：左侧日程、右侧周课表；中线附近保留 ±6dp 滞回防抖，垂直正下拉默认指向切换目标。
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
    angle: angle < 0
        ? (mode == TodayViewMode.daily ? _kLowerLeftEndRad : _kLowerRightStartRad)
        : angle.clamp(_kLowerRightStartRad, _kLowerLeftEndRad),
  );
}

// 纯函数：顶栏长按不松手连续滑动的坐标解析。
// 1）若手指已滑入居中罗盘本体（capturedByDial），1:1 按罗盘视觉圆心解析上下半圆；
// 2）仍在顶栏附近时：明显向下快划切视图模式，水平左右或轻度上滑按相对步距平滑拨动周次（无需推向状态栏边缘防断触）。
CompassResolution resolveHoldCompassVector({
  required Offset origin,
  required Offset globalPosition,
  required CompassLayout layout,
  required bool capturedByDial,
  required int weekCount,
  required int currentWeek,
  required TodayViewMode currentMode,
  required CompassZone previousZone,
  required TodayViewMode previousMode,
}) {
  final safeCount = math.max(1, weekCount);
  final clampedCurrent = currentWeek.clamp(1, safeCount);
  if (capturedByDial) {
    return resolveCompassVector(
      delta: globalPosition - layout.dialCenter,
      deadzone: layout.radius * .30,
      weekCount: safeCount,
      currentWeek: clampedCurrent,
      currentMode: currentMode,
      previousZone: previousZone,
      previousMode: previousMode,
    );
  }
  final delta = globalPosition - origin;
  if (delta.distance < 18.0) {
    return CompassResolution(
      zone: CompassZone.neutral,
      week: clampedCurrent,
      mode: currentMode,
    );
  }
  final clearDownFlick = delta.dy >= 36.0 && delta.dy > delta.dx.abs() * .65;
  if (clearDownFlick) {
    return resolveCompassVector(
      delta: delta,
      deadzone: 18.0,
      weekCount: safeCount,
      currentWeek: clampedCurrent,
      currentMode: currentMode,
      previousZone: previousZone == CompassZone.lowerMode ? CompassZone.lowerMode : CompassZone.neutral,
      previousMode: previousMode,
    );
  }
  final stepPx = (layout.overlaySize.width / 22.0).clamp(14.0, 22.0);
  final targetWeek = (clampedCurrent + (delta.dx / stepPx).round()).clamp(1, safeCount);
  return CompassResolution(
    zone: CompassZone.upperWeek,
    week: targetWeek,
    mode: currentMode,
    angle: weekAngleOnCompass(targetWeek, safeCount),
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
  CompassLayout? _layout;
  Offset? _holdOrigin;
  bool _holdMovedOut = false;
  bool _holdOnDial = false;
  bool _overlayCounted = false;
  VoidCallback? _releaseMounted;
  final Set<VoidCallback> _closingEntries = {};
  VoidCallback? _interactionHold;
  ValueChanged<int>? _onCommitWeek;
  ValueChanged<TodayViewMode>? _onCommitMode;

  bool get isOpen => _entry != null;
  bool get isHolding => _entry != null && !(_state?.value.interactive ?? true);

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
    final media = MediaQuery.of(context);
    _layout = computeCompassLayout(
      overlaySize: media.size,
      safePadding: media.padding,
      anchorRect: anchorRect,
    );
    _holdOrigin = origin;
    _holdMovedOut = false;
    _holdOnDial = false;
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
    shiftCampusOverlayMountedDepth(1);
    var mountedReleased = false;
    void releaseMounted() {
      if (mountedReleased) return;
      mountedReleased = true;
      shiftCampusOverlayMountedDepth(-1);
    }
    _releaseMounted = releaseMounted;
    _interactionHold ??= campusInteractionActive.acquire();
    final entry = OverlayEntry(
      builder: (_) => _TodayCompassOverlay(
        key: key,
        state: notifier,
        onLayoutChanged: (layout) {
          if (_state == notifier) _layout = layout;
        },
        onUpdateVector: _applyVector,
        onResetNeutral: _resetToNeutral,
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
    final layout = _layout;
    if (origin == null || notifier == null || layout == null || notifier.value.interactive) return;
    final deltaFromOrigin = globalPosition - origin;
    if (!_holdMovedOut && deltaFromOrigin.distance >= 18.0) {
      _holdMovedOut = true;
      _viewKey?.currentState?.freezeGrip();
    }
    if (!_holdOnDial && globalPosition.dy >= layout.dialRect.top - 24.0) {
      _holdOnDial = true;
    }
    final prev = notifier.value;
    final resolved = resolveHoldCompassVector(
      origin: origin,
      globalPosition: globalPosition,
      layout: layout,
      capturedByDial: _holdOnDial,
      weekCount: prev.weekCount,
      currentWeek: prev.currentWeek,
      currentMode: prev.currentMode,
      previousZone: prev.zone,
      previousMode: prev.selectedMode,
    );
    _applyResolution(resolved);
  }

  void endHold() {
    final notifier = _state;
    if (notifier == null || notifier.value.interactive) return;
    final current = notifier.value;
    _holdOrigin = null;
    _holdOnDial = false;
    if (current.zone != CompassZone.neutral) {
      _commitAndClose();
      return;
    }
    // 长按激活后手指未离开死区即抬起：罗盘留驻打开于屏幕中段，用户可直接用拇指旋转或点选；
    // 若曾划出选择区又特意退回死区松手，则视为取消并关闭。
    if (!_holdMovedOut) {
      notifier.value = current.copyWith(interactive: true, clearAngle: true);
    } else {
      dismiss();
    }
  }

  // 系统顶边/防误触在长按已激活后发出 PointerCancelEvent 时，Flutter LongPressGestureRecognizer 不会回调
  // onLongPressEnd/Cancel；此处兜底将罗盘平滑转入居中留驻交互态，彻底避免断触卡死。
  void handleHoldPointerCancel() {
    final notifier = _state;
    if (notifier == null || notifier.value.interactive) return;
    _holdOrigin = null;
    _holdOnDial = false;
    _holdMovedOut = false;
    _viewKey?.currentState?.resumeGrip();
    notifier.value = notifier.value.copyWith(
      zone: CompassZone.neutral,
      selectedWeek: notifier.value.currentWeek,
      selectedMode: notifier.value.currentMode,
      interactive: true,
      clearAngle: true,
    );
  }

  void _resetToNeutral() {
    final notifier = _state;
    if (notifier == null) return;
    final prev = notifier.value;
    if (prev.zone == CompassZone.neutral && prev.pointerAngle == null) return;
    notifier.value = prev.copyWith(
      zone: CompassZone.neutral,
      selectedWeek: prev.currentWeek,
      selectedMode: prev.currentMode,
      clearAngle: true,
    );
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
    _applyResolution(resolved);
  }

  void _applyResolution(CompassResolution resolved) {
    final notifier = _state;
    if (notifier == null) return;
    final prev = notifier.value;
    final haptic = switch (resolved.zone) {
      CompassZone.upperWeek => prev.zone != CompassZone.upperWeek || prev.selectedWeek != resolved.week,
      CompassZone.lowerMode => prev.zone != CompassZone.lowerMode || prev.selectedMode != resolved.mode,
      CompassZone.neutral => false,
    };
    if (haptic) {
      // 拨过「本周」时给予区别于普通周次的轻微顿挫手感，单手盲操也能凭触感定位本周。
      if (resolved.zone == CompassZone.upperWeek && resolved.week == prev.todayWeek) {
        HapticFeedback.lightImpact();
      } else {
        HapticFeedback.selectionClick();
      }
    }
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

  void dismiss({bool immediate = false, bool notify = true}) {
    if (_entry == null) return;
    _holdOrigin = null;
    _holdMovedOut = false;
    _holdOnDial = false;
    _layout = null;
    _onCommitWeek = null;
    _onCommitMode = null;
    _releaseOverlayFlags();
    final view = _viewKey?.currentState;
    if (immediate || view == null || !view.mounted) {
      _removeEntry(notify: notify);
    } else {
      final entry = _entry;
      final state = _state;
      final releaseMounted = _releaseMounted;
      _entry = null;
      _state = null;
      _viewKey = null;
      _releaseMounted = null;
      if (notify && open.value) open.value = false;
      late final VoidCallback finalize;
      var finalized = false;
      finalize = () {
        if (finalized) return;
        finalized = true;
        _closingEntries.remove(finalize);
        entry?.remove();
        releaseMounted?.call();
        state?.dispose();
      };
      _closingEntries.add(finalize);
      view.close().whenComplete(() {
        if (_closingEntries.contains(finalize)) finalize();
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
    final releaseMounted = _releaseMounted;
    _entry = null;
    _state = null;
    _viewKey = null;
    _releaseMounted = null;
    entry?.remove();
    releaseMounted?.call();
    state?.dispose();
    if (notify && open.value) open.value = false;
  }

  void dispose() {
    _releaseOverlayFlags();
    _removeEntry(notify: false);
    for (final finalize in _closingEntries.toList()) {
      finalize();
    }
    open.dispose();
  }
}

class _TodayCompassOverlay extends StatefulWidget {
  const _TodayCompassOverlay({
    super.key,
    required this.state,
    required this.onLayoutChanged,
    required this.onUpdateVector,
    required this.onResetNeutral,
    required this.onCommitCurrent,
    required this.onCommitWeek,
    required this.onCommitMode,
    required this.onCancel,
  });

  final ValueNotifier<_CompassState> state;
  final ValueChanged<CompassLayout> onLayoutChanged;
  final void Function(Offset delta, {required double deadzone}) onUpdateVector;
  final VoidCallback onResetNeutral;
  final VoidCallback onCommitCurrent;
  final ValueChanged<int> onCommitWeek;
  final ValueChanged<TodayViewMode> onCommitMode;
  final VoidCallback onCancel;

  @override
  State<_TodayCompassOverlay> createState() => _TodayCompassOverlayState();
}

class _TodayCompassOverlayState extends State<_TodayCompassOverlay>
    with TickerProviderStateMixin {
  AnimationController? _grip;
  bool _frozen = false;

  double get _side => switch (CampusSmartReach.hand.value) {
    SmartReachHand.left => -1,
    SmartReachHand.right => 1,
    _ => 0,
  };

  void freezeGrip() {
    _frozen = true;
    _grip?.stop();
  }

  void resumeGrip() {
    _frozen = false;
    _moveGrip();
  }

  void _moveGrip() {
    final grip = _grip;
    if (grip == null || _closing || _frozen) return;
    if (MediaQuery.disableAnimationsOf(context)) {
      grip.value = _side;
    } else {
      grip.animateWith(SpringSimulation(campusSmartReachSwapSpring, grip.value, _side, grip.velocity, snapToEnd: true));
    }
  }

  void _releaseGrip() {
    if (_grip == null) return;
    CampusSmartReach.hand.removeListener(_moveGrip);
    CampusSmartReach.release();
    _grip!.stop();
  }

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
    if (campusOhos) {
      CampusSmartReach.retain();
      _grip = AnimationController.unbounded(vsync: this, value: _side);
      CampusSmartReach.hand.addListener(_moveGrip);
    }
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
    _releaseGrip();
    if (!mounted || MediaQuery.disableAnimationsOf(context)) {
      _controller.value = 0;
      return;
    }
    await _controller.reverse();
  }

  @override
  void dispose() {
    if (!_closing) _releaseGrip();
    _grip?.dispose();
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
    final rawScale = media.textScaler.scale(CampusFontSize.secondary) / CampusFontSize.secondary;
    final overlayScaler = TextScaler.linear(rawScale.clamp(.85, 1.22));

    return MediaQuery(
      data: media.copyWith(textScaler: overlayScaler),
      child: LayoutBuilder(
        builder: (context, constraints) => ValueListenableBuilder<_CompassState>(
          valueListenable: widget.state,
          builder: (context, current, _) {
            final overlaySize = constraints.biggest.isFinite ? constraints.biggest : media.size;
            final layout = computeCompassLayout(
              overlaySize: overlaySize,
              safePadding: media.padding,
              anchorRect: current.anchorRect,
            );
            var activeLayout = layout;
            final radius = layout.radius;
            final hubDeadzone = radius * .30;

            final dialBody = _buildDialBody(
              context,
              current: current,
              palette: palette,
              diameter: layout.diameter,
              radius: radius,
            );
            final hudBody = _buildReadoutHud(
              context,
              current: current,
              palette: palette,
            );

            // 轻压暗遮罩（无整屏逐帧模糊）。
            final backdrop = Positioned.fill(
              child: IgnorePointer(
                child: AnimatedBuilder(
                  animation: _reveal,
                  builder: (context, _) => ColoredBox(
                    color: Colors.black.withValues(alpha: (palette.isDark ? .42 : .20) * _reveal.value),
                  ),
                ),
              ),
            );
            final content = Stack(
              children: [
                // 独立悬浮读数 HUD：固定在罗盘上方，无论拇指在罗盘上如何旋转或顶栏如何横滑都绝不挡住视线。
                Positioned(
                  left: layout.hudRect.left,
                  top: layout.hudRect.top,
                  width: layout.hudRect.width,
                  child: IgnorePointer(
                    child: CampusOverlayReveal(
                      animation: _reveal,
                      child: AnimatedBuilder(
                        animation: _reveal,
                        child: CampusOverlayGlass(
                          key: const ValueKey('today-compass-hud'),
                          radius: 20,
                          floating: true,
                          child: ConstrainedBox(
                            constraints: const BoxConstraints(minHeight: 76),
                            child: Center(child: hudBody),
                          ),
                        ),
                        builder: (context, child) => Transform.translate(
                          offset: Offset(0, reduceMotion ? 0 : lerpDouble(10, 0, _reveal.value)!),
                          child: child,
                        ),
                      ),
                    ),
                  ),
                ),
                Positioned(
                  left: layout.dialRect.left,
                  top: layout.dialRect.top,
                  width: layout.diameter,
                  height: layout.diameter,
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
                          child: dialBody,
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

            // 弹簧帧只平移盘面与读数，遮罩保持原位，拖动期间冻结视觉与命中圆心。
            Widget positioned = content;
            if (_grip case final grip?) {
              positioned = AnimatedBuilder(
                animation: grip,
                child: content,
                builder: (_, child) {
                  activeLayout = layout.biased(grip.value.clamp(-1.0, 1.0), media.padding);
                  widget.onLayoutChanged(activeLayout);
                  return Transform.translate(offset: activeLayout.dialCenter - layout.dialCenter, child: child);
                },
              );
            } else {
              widget.onLayoutChanged(layout);
            }
            final overlay = Stack(children: [backdrop, positioned]);
            if (!current.interactive) return overlay;

            // 留驻交互态由整屏统一接管手势：起手位于罗盘或外围缓冲环内即开始旋转追踪，
            // 拖动过程中即使手指滑出圆环也能继续顺滑控周（半径越大角度越细腻）、绝不断触；点圆盘外或圆心关闭。
            return GestureDetector(
              behavior: HitTestBehavior.opaque,
              onPanStart: (details) {
                final delta = details.localPosition - activeLayout.dialCenter;
                if (delta.distance <= radius + 72.0) {
                  freezeGrip();
                  _panning = true;
                  widget.onUpdateVector(delta, deadzone: hubDeadzone);
                }
              },
              onPanUpdate: (details) {
                if (!_panning) return;
                widget.onUpdateVector(details.localPosition - activeLayout.dialCenter, deadzone: hubDeadzone);
              },
              onPanEnd: (_) {
                if (!_panning) return;
                _panning = false;
                if (widget.state.value.zone == CompassZone.neutral) {
                  widget.onCancel();
                } else {
                  widget.onCommitCurrent();
                }
              },
              onPanCancel: () {
                if (!_panning) return;
                _panning = false;
                resumeGrip();
                widget.onResetNeutral();
              },
              onTapUp: (details) {
                final delta = details.localPosition - activeLayout.dialCenter;
                if (delta.distance > radius + 24.0 || delta.distance < hubDeadzone) {
                  widget.onCancel();
                  return;
                }
                widget.onUpdateVector(delta, deadzone: hubDeadzone);
                if (widget.state.value.zone == CompassZone.neutral) {
                  widget.onCancel();
                } else {
                  widget.onCommitCurrent();
                }
              },
              child: overlay,
            );
          },
        ),
      ),
    );
  }

  // 罗盘上方的无遮挡悬浮读数栏：选周时显示大号周次、日期区间与 5 周滑动标尺，切视图时显示目标图标与状态。
  Widget _buildReadoutHud(
    BuildContext context, {
    required _CompassState current,
    required CampusPalette palette,
  }) {
    const tabular = [FontFeature.tabularFigures()];
    final titleColor = current.zone == CompassZone.neutral ? palette.onSurface : palette.accentText;

    if (current.zone == CompassZone.lowerMode) {
      final icon = current.selectedMode == TodayViewMode.week
          ? CampusIcons.weekGrid
          : CampusIcons.dailySchedule;
      final subtitle = current.selectedMode != current.currentMode ? '松手切换视图' : '当前视图';
      return Padding(
        padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 14),
        child: Row(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            CampusIcon(icon, size: 22, color: palette.navAccent),
            const SizedBox(width: 10),
            Flexible(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    current.selectedMode.label,
                    key: const ValueKey('today-compass-title'),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: CampusFontSize.title,
                      fontWeight: FontWeight.w700,
                      height: 1.15,
                      color: titleColor,
                    ),
                  ),
                  const SizedBox(height: 2),
                  Text(
                    subtitle,
                    key: const ValueKey('today-compass-subtitle'),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: _kCompassMicroSize,
                      fontWeight: FontWeight.w500,
                      height: 1.15,
                      color: palette.onSurfaceVariant,
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
      );
    }

    if (current.zone == CompassZone.upperWeek) {
      final isTodayWeek = current.selectedWeek == current.todayWeek;
      final rangeText = _weekRangeShort(current.termStartDate, current.selectedWeek);
      return Padding(
        padding: const EdgeInsets.fromLTRB(14, 10, 14, 10),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Row(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                Text(
                  '第${current.selectedWeek}周',
                  key: const ValueKey('today-compass-title'),
                  maxLines: 1,
                  style: TextStyle(
                    fontSize: CampusFontSize.title,
                    fontWeight: FontWeight.w700,
                    height: 1.15,
                    color: titleColor,
                    fontFeatures: tabular,
                  ),
                ),
                const SizedBox(width: 8),
                if (isTodayWeek) ...[
                  Container(
                    padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                    decoration: BoxDecoration(
                      color: palette.accent.withValues(alpha: palette.isDark ? .26 : .14),
                      borderRadius: BorderRadius.circular(6),
                    ),
                    child: Text(
                      '本周',
                      maxLines: 1,
                      style: TextStyle(
                        fontSize: _kCompassMicroSize - 1,
                        fontWeight: FontWeight.w600,
                        height: 1.1,
                        color: palette.navAccent,
                      ),
                    ),
                  ),
                  const SizedBox(width: 6),
                ],
                Flexible(
                  child: Text(
                    rangeText,
                    key: const ValueKey('today-compass-subtitle'),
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
                ),
              ],
            ),
            const SizedBox(height: 8),
            // 5 周滑动标尺：以所选周居中、左右展示相邻周次与本周小圆点，拇指在下方拨动时无需低头看刻度环。
            FittedBox(
              fit: BoxFit.scaleDown,
              child: Row(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  for (var delta = -2; delta <= 2; delta++)
                    _weekRulerSlot(
                      week: current.selectedWeek + delta,
                      weekCount: current.weekCount,
                      delta: delta,
                      isTodayWeek: current.selectedWeek + delta == current.todayWeek,
                      palette: palette,
                    ),
                ],
              ),
            ),
          ],
        ),
      );
    }

    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Row(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              Text(
                '第${current.currentWeek}周',
                key: const ValueKey('today-compass-title'),
                maxLines: 1,
                style: TextStyle(
                  fontSize: CampusFontSize.cardTitle,
                  fontWeight: FontWeight.w700,
                  height: 1.15,
                  color: titleColor,
                  fontFeatures: tabular,
                ),
              ),
              Text(
                ' · ${current.currentMode.label}',
                maxLines: 1,
                style: TextStyle(
                  fontSize: CampusFontSize.secondary,
                  fontWeight: FontWeight.w500,
                  height: 1.15,
                  color: palette.onSurfaceVariant,
                ),
              ),
            ],
          ),
          const SizedBox(height: 4),
          Text(
            '上半圆滑转选周 · 下半圆切换视图',
            key: const ValueKey('today-compass-subtitle'),
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
              fontSize: _kCompassMicroSize,
              fontWeight: FontWeight.w500,
              height: 1.15,
              color: palette.onSurfaceVariant,
            ),
          ),
        ],
      ),
    );
  }

  Widget _weekRulerSlot({
    required int week,
    required int weekCount,
    required int delta,
    required bool isTodayWeek,
    required CampusPalette palette,
  }) {
    const tabular = [FontFeature.tabularFigures()];
    final inRange = week >= 1 && week <= weekCount;
    final selected = delta == 0;
    final opacity = selected ? 1.0 : (delta.abs() == 1 ? .82 : .42);
    return SizedBox(
      width: selected ? 42 : 34,
      child: !inRange
          ? const SizedBox(height: 22)
          : Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Container(
                  padding: EdgeInsets.symmetric(horizontal: selected ? 8 : 4, vertical: 2),
                  decoration: selected
                      ? BoxDecoration(
                          color: palette.accent,
                          borderRadius: BorderRadius.circular(10),
                        )
                      : null,
                  child: Text(
                    '$week',
                    textAlign: TextAlign.center,
                    maxLines: 1,
                    style: TextStyle(
                      fontSize: selected ? _kCompassMicroSize : _kCompassMicroSize - 1,
                      fontWeight: selected ? FontWeight.w700 : FontWeight.w500,
                      height: 1.15,
                      color: selected
                          ? Colors.white
                          : palette.onSurfaceVariant.withValues(alpha: opacity),
                      fontFeatures: tabular,
                    ),
                  ),
                ),
                const SizedBox(height: 2),
                SizedBox(
                  height: 4,
                  child: isTodayWeek
                      ? Center(
                          child: Container(
                            width: 4,
                            height: 4,
                            decoration: BoxDecoration(
                              color: selected ? palette.navAccent : palette.accent.withValues(alpha: opacity),
                              shape: BoxShape.circle,
                            ),
                          ),
                        )
                      : null,
                ),
              ],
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

    final endLabelStyle = TextStyle(
      fontSize: _kCompassMicroSize - 2,
      fontWeight: FontWeight.w600,
      height: 1.0,
      color: palette.onSurfaceVariant.withValues(alpha: .72),
      fontFeatures: tabular,
    );
    final labelR = radius - 34.0;
    final startLabelPos = Offset(
      radius + math.cos(_kUpperStartRad) * labelR,
      radius + math.sin(_kUpperStartRad) * labelR,
    );
    final endLabelPos = Offset(
      radius + math.cos(_kUpperEndRad) * labelR,
      radius + math.sin(_kUpperEndRad) * labelR,
    );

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
          if (current.weekCount > 1) ...[
            Positioned(
              left: startLabelPos.dx - 12,
              top: startLabelPos.dy - 8,
              width: 24,
              height: 16,
              child: ExcludeSemantics(
                child: Center(child: Text('1', maxLines: 1, style: endLabelStyle)),
              ),
            ),
            Positioned(
              left: endLabelPos.dx - 14,
              top: endLabelPos.dy - 8,
              width: 28,
              height: 16,
              child: ExcludeSemantics(
                child: Center(child: Text('${current.weekCount}', maxLines: 1, style: endLabelStyle)),
              ),
            ),
          ],
          // 上半圆「周次」轻量提示。
          Positioned(
            top: radius * .26,
            left: radius * .45,
            right: radius * .45,
            child: ExcludeSemantics(
              child: Text(
                upperActive ? '${current.selectedWeek}/${current.weekCount}' : '周次',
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
          // 中心圆盘读数（与上方悬浮 HUD 同步，指尖在外环旋转时也可一眼对照）。
          Center(
            child: SizedBox(
              width: hubWidth,
              child: ExcludeSemantics(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(
                      centerTitle,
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
