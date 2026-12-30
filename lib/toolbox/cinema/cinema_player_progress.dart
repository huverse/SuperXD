import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'package:superxd/theme/campus_palette.dart';
import 'package:superxd/toolbox/cinema/cinema_engine.dart';
import 'package:superxd/toolbox/cinema/cinema_poster.dart';

// 真实缓存可以不连续。明确为空时也不采用估算值，仅在内核读不到缓存段时回退。
List<(double, double)> cinemaCachedSpans(
  List<(Duration, Duration)>? ranges, {
  required Duration duration,
  required Duration position,
  required Duration bufferEnd,
}) {
  final total = duration.inMilliseconds;
  if (total <= 0) return const [];
  double fraction(Duration at) => (at.inMilliseconds / total).clamp(0.0, 1.0);
  return [
    for (final (start, end) in ranges ?? [(position, bufferEnd)])
      if (end > start && end > Duration.zero && start < duration) (fraction(start), fraction(end)),
  ];
}

/// 拖动时临时目标由画面手势层持有。播放位置只重绘轨道，不触发整层控件重建。
class PlayerProgress extends StatelessWidget {
  const PlayerProgress({
    super.key,
    required this.player,
    this.seekable,
    required this.preview,
    required this.enabled,
    required this.onStep,
    required this.onDown,
    required this.onMove,
    required this.onEnd,
  });

  final CinemaEngine player;
  final ValueListenable<List<(Duration, Duration)>?>? seekable;
  final Duration? preview;
  final bool enabled;
  final ValueChanged<Duration> onStep;
  final void Function(PointerDownEvent, double) onDown;
  final ValueChanged<PointerMoveEvent> onMove;
  final ValueChanged<PointerEvent> onEnd;

  @override
  Widget build(BuildContext context) {
    final accent = CampusPalette.byId(CampusPalette.of(context).id, brightness: Brightness.dark).navAccent;
    return SizedBox(
      height: 48,
      child: LayoutBuilder(
        builder: (context, box) => ValueListenableBuilder(
          key: ObjectKey(player),
          valueListenable: seekable ?? player.seekable,
          builder: (_, ranges, _) => StreamBuilder(
            stream: player.stream.duration,
            builder: (_, length) => StreamBuilder(
              stream: player.stream.position,
              builder: (_, progress) {
                final state = player.state;
                final total = length.data ?? state.duration;
                final known = total.inMilliseconds > 0;
                final active = enabled && known && box.maxWidth > 0;
                final at = progress.data ?? state.position;
                final current = preview ?? at;
                final played = known ? (current.inMilliseconds / total.inMilliseconds).clamp(0.0, 1.0) : 0.0;
                final cached = cinemaCachedSpans(ranges, duration: total, position: at, bufferEnd: state.buffer);
                Duration step(int seconds) => Duration(
                  milliseconds: (current.inMilliseconds + seconds * 1000).clamp(0, total.inMilliseconds),
                );
                String describe(Duration value) => '看到 ${formatCinemaDuration(value)}，共 ${formatCinemaDuration(total)}';
                // 读屏可在下一次位置流重建前连续操作。增减以操作当下的内核位置为准。
                void adjust(int seconds) {
                  if (!active) return;
                  onStep(player.state.position + Duration(seconds: seconds));
                }
                void increase() => adjust(10);
                void decrease() => adjust(-10);
                return Semantics(
                  key: const ValueKey('player-progress'),
                  container: true,
                  slider: true,
                  enabled: active,
                  label: '播放进度',
                  value: known ? describe(total * played) : '--:--',
                  increasedValue: active ? describe(step(10)) : null,
                  decreasedValue: active ? describe(step(-10)) : null,
                  onIncrease: active ? increase : null,
                  onDecrease: active ? decrease : null,
                  child: CallbackShortcuts(
                    bindings: {
                      const SingleActivator(LogicalKeyboardKey.arrowLeft): decrease,
                      const SingleActivator(LogicalKeyboardKey.arrowRight): increase,
                    },
                    child: Focus(
                      canRequestFocus: active,
                      child: Listener(
                        behavior: HitTestBehavior.opaque,
                        onPointerDown: active ? (event) => onDown(event, box.maxWidth) : null,
                        onPointerMove: onMove,
                        onPointerUp: onEnd,
                        onPointerCancel: onEnd,
                        child: CustomPaint(
                          size: box.biggest,
                          painter: _RailPainter(played, cached, accent, preview != null, known),
                        ),
                      ),
                    ),
                  ),
                );
              },
            ),
          ),
        ),
      ),
    );
  }
}

class _RailPainter extends CustomPainter {
  const _RailPainter(this.played, this.cached, this.accent, this.dragging, this.known);

  final double played;
  final List<(double, double)> cached;
  final Color accent;
  final bool dragging, known;

  @override
  void paint(Canvas canvas, Size size) {
    if (size.isEmpty) return;
    final center = size.height / 2;
    final height = dragging ? 6.0 : 4.0;
    void bar(double from, double to, double thickness, Color color) {
      if (from >= to) return;
      final rect = RRect.fromLTRBR(
        size.width * from, center - thickness / 2, size.width * to, center + thickness / 2,
        Radius.circular(thickness / 2),
      );
      canvas.drawRRect(rect, Paint()..color = color);
    }

    bar(0, 1, 10, Colors.black54);
    bar(0, 1, height, Colors.white24);
    for (final (start, end) in cached) {
      bar(start, end, height, Colors.white54);
    }
    bar(0, played, height, accent);
    if (known) canvas.drawCircle(Offset(size.width * played, center), dragging ? 10 : 7, Paint()..color = Colors.white);
  }

  @override
  bool shouldRepaint(_RailPainter old) =>
      played != old.played || !listEquals(cached, old.cached) || accent != old.accent || dragging != old.dragging || known != old.known;
}
