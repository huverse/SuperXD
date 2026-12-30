import 'dart:math' as math;

import 'package:flutter/material.dart';

import 'package:superxd/theme/campus_glass_button.dart';
import 'package:superxd/theme/campus_palette.dart';
import 'package:superxd/theme/campus_theme.dart';
import 'package:superxd/theme/campus_tokens.dart';
import 'package:superxd/theme/campus_typesetting.dart';
import 'package:superxd/toolbox/cinema/cinema_engine.dart';
import 'package:superxd/toolbox/cinema/cinema_poster.dart' show formatCinemaDuration;

enum CinemaFit {
  automatic('自动', BoxFit.contain, null),
  crop('裁切填充', BoxFit.cover, null),
  stretch('拉伸填充', BoxFit.fill, null),
  ratio16x9('16:9', BoxFit.contain, 16 / 9),
  ratio4x3('4:3', BoxFit.contain, 4 / 3);

  const CinemaFit(this.label, this.fit, this.ratio);
  final String label;
  final BoxFit fit;
  final double? ratio;
}

const cinemaSpeeds = [0.5, 0.75, 1.0, 1.25, 1.5, 2.0, 3.0];
const cinemaLongPressSpeed = 2.0;
const cinemaControlsHide = Duration(seconds: 3);
String cinemaSpeedLabel(double speed) => speed == speed.roundToDouble() ? '${speed.toInt()}×' : '$speed×';

double playerDrawerWidth(double screenWidth) => math.min(screenWidth, (screenWidth * .42).clamp(320.0, 420.0));

// [人工决策-2026-12-30 18:45:00] 横屏抽屉固定用当前配色的深色版，竖屏底部弹层沿用应用外观。
class PlayerDrawerTheme extends StatefulWidget {
  const PlayerDrawerTheme({super.key, required this.child});

  final Widget child;

  @override
  State<PlayerDrawerTheme> createState() => _PlayerDrawerThemeState();
}

class _PlayerDrawerThemeState extends State<PlayerDrawerTheme> {
  late ThemeData _dark;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final current = CampusPalette.of(context);
    final theme = Theme.of(context);
    _dark = current.isDark
        ? theme
        : campusTheme(
            palette: CampusPalette.byId(current.id, brightness: Brightness.dark),
            fontFamily: theme.textTheme.bodyMedium?.fontFamily,
          );
  }

  @override
  Widget build(BuildContext context) {
    final media = MediaQuery.of(context);
    final side = math.max(media.padding.left, media.padding.right);
    // 屏幕左右翻转时抽屉内的选项也不移动。窄分屏下抽屉可能一直抵达左侧切口。
    return Theme(
      data: _dark,
      child: MediaQuery(
        data: media.copyWith(
          padding: media.padding.copyWith(left: 0, right: side),
          textScaler: media.textScaler.clamp(maxScaleFactor: 1.3),
        ),
        child: Material(
          color: _dark.colorScheme.surface,
          child: LayoutBuilder(
            builder: (context, box) => Padding(
              padding: EdgeInsets.only(left: (box.maxWidth + side - media.size.width).clamp(0.0, side)),
              child: widget.child,
            ),
          ),
        ),
      ),
    );
  }
}

/// 倍速按列对齐，比例按实际字宽换行。两组按钮都由播放器回读当前选项。
class PlayerSpeedFit extends StatelessWidget {
  const PlayerSpeedFit({
    super.key,
    required this.speed,
    required this.fit,
    required this.onRate,
    required this.onFit,
  });

  final double speed;
  final CinemaFit fit;
  final ValueChanged<double> onRate;
  final ValueChanged<CinemaFit> onFit;

  @override
  Widget build(BuildContext context) => MediaQuery.withClampedTextScaling(
    maxScaleFactor: 1.3,
    child: Padding(
      padding: const EdgeInsets.symmetric(horizontal: CampusGap.small),
      child: LayoutBuilder(builder: _layout),
    ),
  );

  Widget _layout(BuildContext context, BoxConstraints constraints) {
    const gap = CampusGap.tight;
    final text = Theme.of(context).textTheme.bodyMedium!.copyWith(
      fontWeight: FontWeight.w600,
      letterSpacing: 0,
      height: 1.2,
    );
    double measure(String label) => campusTextWidth(context, label, style: text).ceilToDouble();
    final width = constraints.maxWidth;
    final longest = cinemaSpeeds.map(cinemaSpeedLabel).map(measure).reduce(math.max);
    final columns = (width - gap * 3) / 4 >= longest + gap * 2 ? 4 : 3;
    final cell = (width - gap * (columns - 1)) / columns;
    final fitWidths = [for (final value in CinemaFit.values) measure(value.label)];
    final rowSpace = width - 2 * gap;
    final padding = ((rowSpace - fitWidths.take(3).reduce((a, b) => a + b)) / 3).floorToDouble().clamp(0.0, 24.0);

    Widget option(String label, double size, bool selected, VoidCallback onPressed) => Semantics(
      selected: selected,
      child: SizedBox(
        width: size,
        height: 48,
        child: TextButton(
          clipBehavior: Clip.none,
          onPressed: onPressed,
          style: TextButton.styleFrom(
            foregroundColor: CampusPalette.of(context).primary,
            minimumSize: const Size.square(48),
            padding: EdgeInsets.zero,
            textStyle: text,
            backgroundBuilder: (context, states, child) => CampusTonalSurface(
              states: selected ? {...states, WidgetState.selected} : states,
              neutral: true,
              child: child!,
            ),
          ),
          child: Text(label, maxLines: 1),
        ),
      ),
    );

    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const SizedBox(height: CampusGap.small),
        if (columns == 4) ...[
          Text('倍速', style: text),
          const SizedBox(height: gap),
        ],
        Wrap(
          spacing: gap,
          runSpacing: gap,
          children: [
            for (final value in cinemaSpeeds)
              option(cinemaSpeedLabel(value), cell, value == speed, () => onRate(value)),
          ],
        ),
        const SizedBox(height: CampusGap.small),
        if (columns == 4) ...[
          Text('画面比例', style: text),
          const SizedBox(height: gap),
        ],
        Wrap(
          spacing: gap,
          runSpacing: gap,
          children: [
            for (final (index, value) in CinemaFit.values.indexed)
              option(value.label, math.max(48, fitWidths[index] + padding), value == fit, () => onFit(value)),
          ],
        ),
      ],
    );
  }
}

/// 底栏时刻优先保留当前播放位置。
class PlayerTime extends StatelessWidget {
  const PlayerTime({super.key, required this.player});

  final CinemaEngine player;

  @override
  Widget build(BuildContext context) => StreamBuilder<Duration>(
    key: ObjectKey(player),
    stream: player.stream.duration,
    initialData: player.state.duration,
    builder: (context, duration) => StreamBuilder<Duration>(
      stream: player.stream.position,
      initialData: player.state.position,
      builder: (context, position) => LayoutBuilder(
        builder: (context, constraints) {
          final total = duration.requireData;
          final at = position.requireData;
          final known = total > Duration.zero;
          final current = known ? formatCinemaDuration(at) : '--:--';
          final full = known ? '$current / ${formatCinemaDuration(total)}' : current;
          var style = Theme.of(context).textTheme.bodyMedium!.copyWith(
            color: Colors.white,
            fontFeatures: const [FontFeature.tabularFigures()],
            letterSpacing: 0,
          );
          bool fits(String value) => campusTextWidth(context, value, style: style) <= constraints.maxWidth;
          // 超窄竖屏以累计分钟代替小时，保留秒精度。
          var value = fits(full) ? full : current;
          if (known && !fits(value)) {
            value = '${at.inMinutes}:${(at.inSeconds % 60).toString().padLeft(2, '0')}';
            // 320dp 竖屏带下一集时只余 64dp。三位分钟在大字号下略超宽，只收紧字距。
            final excess = campusTextWidth(context, value, style: style) - constraints.maxWidth;
            if (excess > 0) {
              style = style.copyWith(letterSpacing: -math.min(1.0, excess.ceil() / (value.length - 1)));
            }
          }
          return Text(value, semanticsLabel: full, style: style, maxLines: 1, softWrap: false);
        },
      ),
    ),
  );
}

class PlayerSpeedButton extends StatelessWidget {
  const PlayerSpeedButton({super.key, required this.speed, required this.onPressed, this.width});

  final double speed;
  final VoidCallback? onPressed;
  final double? width;

  @override
  Widget build(BuildContext context) {
    final enlarged = MediaQuery.textScalerOf(context).scale(CampusFontSize.secondary) > CampusFontSize.secondary;
    return Tooltip(
      message: '倍速',
      child: SizedBox(
        width: width ?? (enlarged ? 72 : 64),
        height: 48,
        child: TextButton(
          clipBehavior: Clip.none,
          onPressed: onPressed,
          style: TextButton.styleFrom(
            foregroundColor: Colors.white,
            disabledForegroundColor: Colors.white38,
            minimumSize: const Size.square(48),
            padding: EdgeInsets.zero,
            backgroundBuilder: (context, states, child) => child!,
            textStyle: Theme.of(context).textTheme.bodyMedium!.copyWith(fontWeight: FontWeight.w600, letterSpacing: 0),
          ),
          child: Text(cinemaSpeedLabel(speed), maxLines: 1, softWrap: false),
        ),
      ),
    );
  }
}
