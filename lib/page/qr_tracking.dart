import 'dart:math' as math;
import 'dart:ui';

// [人工决策-2026-11-30 12:18:13] 用户选择内置定位与小码增强模型，自动追踪、对焦和拉近；仍在本机处理。
// [人工决策-2026-11-30 22:12:43] 用户两轮真机反馈仍不灵敏，要求「激进一点试试」：中央小码首次出现即拉近。
// 助手据此设定每步最多两倍、间隔600ms、自动上限八倍（仍受硬件与边缘裁切限制）；未解码时漏检五秒才复位，解出后仍两秒。
// 非中央小码保留两次稳定确认。手动缩放接管本次相机会话，点按让位五秒；空白画面不自动放大。
class QrTracking {
  Rect? _previous;
  // 最近一次 observe 选中的当前帧目标；漏检或手动让位时为空，不把旧框当新证据。
  Rect? get target => _target;
  Rect? _target;
  Offset? _focused;
  DateTime? _seen, _acted, _manualUntil;
  bool _manualZoom = false, _adjusted = false, _decoded = false;

  void manual(DateTime now, {bool zoom = false}) {
    _manualUntil = now.add(const Duration(seconds: 5));
    _manualZoom |= zoom;
    _previous = null;
    _focused = null;
    _seen = null;
    _adjusted = false;
  }

  void decoded(DateTime now) {
    _decoded = true;
    _previous = null;
    _seen = now;
  }

  ({Offset? focus, double? zoom, bool reset})? observe(List<Rect> candidates, DateTime now, {required double zoom, required double maxZoom, required Size imageSize}) {
    _target = null;
    if (_manualUntil != null && now.isBefore(_manualUntil!)) return null;
    // 优先框中央。过滤退化框与铺满整帧的假候选（无模型 wxscan 的返回值），也不追出画面的目标。
    final valid = candidates.where((r) => r.left.isFinite && r.top.isFinite && r.right.isFinite && r.bottom.isFinite &&
      r.width > 0 && r.height > 0 && r.left >= 0 && r.top >= 0 && r.right <= 1 && r.bottom <= 1 &&
      r.width < .9 && r.height < .9 && _qrShape(r, imageSize) && (r.center - const Offset(.5, .5)).distance < .35).toList()
      ..sort((a, b) => (a.center - const Offset(.5, .5)).distanceSquared.compareTo((b.center - const Offset(.5, .5)).distanceSquared));
    if (valid.isEmpty) {
      if (_seen != null && now.difference(_seen!) >= Duration(seconds: _decoded ? 2 : 5)) {
        _previous = null;
        _seen = null;
        if (_adjusted) {
          _adjusted = false;
          _focused = null;
          _acted = now;
          return (focus: null, zoom: _manualZoom ? null : 1.0, reset: true);
        }
      }
      return null;
    }
    // 小码优先于套在外面的屏幕大框；同类候选仍选中间的。
    final target = valid.where((r) => qrQuickTarget(r, imageSize)).firstOrNull ?? valid.first;
    _target = target;
    final old = _previous, lastSeen = _seen;
    _decoded = false;
    _previous = target;
    _seen = now;
    if (!qrQuickTarget(target, imageSize) && (old == null || lastSeen == null || now.difference(lastSeen) > const Duration(milliseconds: 1500) ||
        (old.center - target.center).distance > .08 || target.width / old.width < .65 || target.width / old.width > 2.2)) {
      return null;
    }
    if (_acted != null && now.difference(_acted!) < const Duration(milliseconds: 600)) return null;
    final moved = _focused == null || (_focused! - target.center).distance > .06;
    final refocus = moved || (_acted != null && now.difference(_acted!) >= const Duration(seconds: 3));
    double? next;
    if (!_manualZoom && !imageSize.isEmpty) {
      final side = math.max(target.width * imageSize.width, target.height * imageSize.height);
      final fraction = side / imageSize.shortestSide;
      if (fraction < .42) {
        // 变焦围绕画面中点裁切：离中心越远，允许拉近越少，保证整个码和静区留在画面内。
        final edge = [(.5 - target.left).abs(), (.5 - target.right).abs(), (.5 - target.top).abs(), (.5 - target.bottom).abs()].reduce(math.max);
        final factor = math.min(2.0, math.min(.5 / fraction, .43 / edge));
        final proposed = math.min(zoom * factor, math.min(8.0, maxZoom));
        if (proposed > zoom * 1.08) next = proposed;
      }
    }
    if (!refocus && next == null) return null;
    _acted = now;
    _adjusted = true;
    _focused = target.center;
    // 倍率改变会改变目标在预览中的位置与镜头焦距，即使原帧中心没变也要重新追焦。
    return (focus: refocus || next != null ? target.center : null, zoom: next, reset: false);
  }
}

// Android 的图像平面按传感器方向，预览与点测光按设备方向；iOS 的帧已经随预览转正。
Offset qrRotatePoint(Offset point, int clockwiseDegrees) => switch (clockwiseDegrees % 360) {
  90 => Offset(1 - point.dy, point.dx),
  180 => Offset(1 - point.dx, 1 - point.dy),
  270 => Offset(point.dy, 1 - point.dx),
  _ => point,
};

// 只有中央的局部小码才足以停止放大精查。按像素比较宽高，横长传感器中的方码不能按归一化宽高判断。
bool qrCentralSmallTarget(Rect r, Size size) {
  if (size.isEmpty || r.width <= 0 || r.height <= 0 || !r.left.isFinite || !r.top.isFinite || !r.right.isFinite || !r.bottom.isFinite) return false;
  if (r.left < 0 || r.top < 0 || r.right > 1 || r.bottom > 1 || (r.center - const Offset(.5, .5)).distance > .22) return false;
  final width = r.width * size.width, height = r.height * size.height;
  return math.max(width, height) < size.shortestSide * .18 && width / height >= .4 && width / height <= 2.5;
}

// 中央小码可立即动作；偏心目标仍需两次确认，所有动作仍受边缘裁切限制。
bool qrQuickTarget(Rect r, Size size) => !size.isEmpty && _qrShape(r, size) &&
    (r.center - const Offset(.5, .5)).distance <= .3 &&
    math.max(r.width * size.width, r.height * size.height) < size.shortestSide * .3;

bool _qrShape(Rect r, Size size) {
  if (size.isEmpty) return false;
  final ratio = r.width * size.width / (r.height * size.height);
  return ratio >= .4 && ratio <= 2.5;
}
