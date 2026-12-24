import 'dart:async';

import 'package:flutter/material.dart';

import 'package:superxd/domain/anime_catalog.dart';
import 'package:superxd/domain/anime_models.dart';
import 'package:superxd/domain/campus_clock.dart';
import 'package:superxd/theme/campus_glass_button.dart';
import 'package:superxd/theme/campus_glass_menu.dart';
import 'package:superxd/theme/campus_icons.dart';
import 'package:superxd/theme/campus_loading.dart';
import 'package:superxd/theme/campus_palette.dart';
import 'package:superxd/theme/campus_skeleton.dart';
import 'package:superxd/theme/campus_surface.dart';
import 'package:superxd/theme/campus_tokens.dart';
import 'package:superxd/theme/campus_transitions.dart';
import 'package:superxd/theme/campus_typesetting.dart';
import 'package:superxd/toolbox/cinema/anime/anime_poster_card.dart';
import 'package:superxd/toolbox/cinema/anime/anime_service.dart';
import 'package:superxd/toolbox/cinema/anime/anime_source_port.dart';
import 'package:superxd/toolbox/cinema/cinema_poster.dart' show formatCinemaDuration;

export 'package:superxd/theme/campus_batch_bar.dart';
export 'package:superxd/theme/campus_empty.dart';
export 'package:superxd/theme/campus_metrics.dart';
export 'package:superxd/theme/campus_module_bar.dart';
export 'package:superxd/theme/campus_section_header.dart';
export 'package:superxd/theme/campus_setting_row.dart';
export 'package:superxd/theme/campus_skeleton.dart';
export 'package:superxd/theme/campus_swipe_action.dart';
export 'package:superxd/theme/campus_tabs.dart';
export 'package:superxd/toolbox/cinema/anime/anime_poster_card.dart' show AnimeFollowStatusStyle, AnimePosterDensity;

abstract final class AnimeWidth {
  static const grid = 900.0, list = 720.0, form = 620.0;
}

const kAnimeDensityItems = [
  CampusMenuItem(value: AnimePosterDensity.grid, label: '标准', icon: CampusIcons.gridView),
  CampusMenuItem(value: AnimePosterDensity.comfortable, label: '宽松', icon: CampusIcons.images),
  CampusMenuItem(value: AnimePosterDensity.cover, label: '紧凑', icon: CampusIcons.coverView),
];

/// 内容列只负责限宽。横向留白由各自的 sliver 或横滚条提供。
/// 使用顶部居中且 heightFactor: 1，在松高度弹层（如 CampusSheetPanel）中紧贴顶部不产生大段留白，
/// 在紧高度容器（Scaffold/Expanded）中照常铺满可用高度。
class AnimeContent extends StatelessWidget {
  const AnimeContent({super.key, required this.width, required this.child});

  final double width;
  final Widget child;

  @override
  Widget build(BuildContext context) => Align(
    alignment: Alignment.topCenter,
    heightFactor: 1,
    child: ConstrainedBox(
      constraints: BoxConstraints(maxWidth: width),
      child: child,
    ),
  );
}

class AnimeEdgeStrip extends StatelessWidget {
  const AnimeEdgeStrip({
    super.key,
    required this.height,
    required this.itemCount,
    required this.itemBuilder,
    this.gap = CampusGap.small,
    this.controller,
  });

  final double height;
  final int itemCount;
  final IndexedWidgetBuilder itemBuilder;
  final double gap;
  final ScrollController? controller;

  @override
  Widget build(BuildContext context) => SizedBox(
    height: height,
    child: AnimeContent(
      width: AnimeWidth.grid,
      // 翻页中途也只画到本页内容列边缘，首尾留白跟随列表滚走。
      child: ClipRect(
        clipBehavior: Clip.hardEdge,
        child: ListView.separated(
          controller: controller,
          scrollDirection: Axis.horizontal,
          padding: const EdgeInsets.symmetric(horizontal: CampusGap.large),
          clipBehavior: Clip.none,
          itemCount: itemCount,
          itemBuilder: itemBuilder,
          separatorBuilder: (_, _) => SizedBox(width: gap),
        ),
      ),
    ),
  );
}

/// 首次加载期间保持整组挂载，结果返回时传入 loading: false 和 child，
/// 由 CampusSkeletonGroup 统一控制延迟、最短停留、动效与读屏。
abstract final class AnimeSkeleton {
  static const _insets = EdgeInsets.symmetric(horizontal: CampusGap.large);

  static Widget posters({
    required AnimePosterDensity density,
    required int count,
    String label = '正在加载番剧',
    bool loading = true,
    bool preview = false,
    Widget child = const SizedBox.shrink(),
  }) {
    final skeleton = _SkeletonColumn(
      width: AnimeWidth.grid,
      child: LayoutBuilder(
        builder: (context, constraints) => GridView.builder(
          primary: false,
          shrinkWrap: true,
          physics: const NeverScrollableScrollPhysics(),
          padding: _insets,
          gridDelegate: density.gridDelegate(context, constraints.maxWidth),
          itemCount: count,
          itemBuilder: (_, _) => Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              const AspectRatio(
                aspectRatio: 2 / 3,
                child: CampusSkeletonBox(height: double.infinity),
              ),
              if (density != AnimePosterDensity.cover) ...[
                const SizedBox(height: CampusGap.small),
                const Expanded(child: _TextBars()),
              ],
            ],
          ),
        ),
      ),
    );
    // 横向翻页可能早于普通加载提示结束，预览页从第一帧起保留占位。
    if (loading && preview) return Semantics(label: label, excludeSemantics: true, child: skeleton);
    return CampusSkeletonGroup(label: label, loading: loading, skeleton: skeleton, child: child);
  }

  static Widget airing({
    int count = 5,
    String label = '正在加载放送表',
    bool loading = true,
    Widget child = const SizedBox.shrink(),
  }) => _list(
    label,
    count,
    const Padding(padding: EdgeInsets.all(CampusGap.medium), child: _CoverRow(width: 72)),
    loading,
    child,
  );

  static Widget rows({
    int count = 6,
    double height = 72,
    String label = '正在加载列表',
    bool loading = true,
    Widget child = const SizedBox.shrink(),
  }) => _list(label, count, CampusSkeletonBox(height: height), loading, child);

  static Widget detail({String label = '正在加载番剧详情', bool loading = true, Widget child = const SizedBox.shrink()}) =>
      CampusSkeletonGroup(
        label: label,
        loading: loading,
        skeleton: const _SkeletonColumn(
          child: SingleChildScrollView(
            primary: false,
            physics: NeverScrollableScrollPhysics(),
            padding: _insets,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              spacing: CampusGap.section,
              children: [
                _CoverRow(width: 108),
                CampusSkeletonBox(height: 16),
                CampusSkeletonBox(height: 16),
                CampusSkeletonBox(height: 16),
              ],
            ),
          ),
        ),
        child: child,
      );

  static Widget episodes({
    int count = 6,
    String label = '正在加载分集',
    bool loading = true,
    Widget child = const SizedBox.shrink(),
  }) => _list(
    label,
    count,
    const SizedBox(
      height: 72,
      child: Row(
        spacing: CampusGap.medium,
        children: [
          CampusSkeletonBox(width: 40, height: 40),
          Expanded(child: _TextBars()),
          CampusSkeletonBox(width: 24, height: 24),
        ],
      ),
    ),
    loading,
    child,
  );

  static Widget _list(String label, int count, Widget row, bool loading, Widget child) => CampusSkeletonGroup(
    label: label,
    loading: loading,
    skeleton: _SkeletonColumn(
      child: ListView.separated(
        primary: false,
        shrinkWrap: true,
        physics: const NeverScrollableScrollPhysics(),
        padding: _insets,
        itemCount: count,
        itemBuilder: (_, _) => row,
        separatorBuilder: (_, _) => const SizedBox(height: CampusGap.medium),
      ),
    ),
    child: child,
  );
}

// 首屏不足时从内容起点排起，换入结果后首项不会从页面中间跳到顶部。
class _SkeletonColumn extends StatelessWidget {
  const _SkeletonColumn({this.width = AnimeWidth.list, required this.child});
  final double width;
  final Widget child;

  @override
  Widget build(BuildContext context) => Align(
    alignment: Alignment.topCenter,
    child: ConstrainedBox(
      constraints: BoxConstraints(maxWidth: width),
      child: child,
    ),
  );
}

class _CoverRow extends StatelessWidget {
  const _CoverRow({required this.width});
  final double width;

  @override
  Widget build(BuildContext context) => Row(
    spacing: CampusGap.medium,
    children: [
      CampusSkeletonBox(width: width, height: width * 1.5),
      const Expanded(child: _TextBars()),
    ],
  );
}

class _TextBars extends StatelessWidget {
  const _TextBars();

  @override
  Widget build(BuildContext context) => const Column(
    mainAxisAlignment: MainAxisAlignment.center,
    crossAxisAlignment: CrossAxisAlignment.start,
    spacing: CampusGap.small,
    children: [
      FractionallySizedBox(widthFactor: .88, child: CampusSkeletonBox(height: 14)),
      FractionallySizedBox(widthFactor: .56, child: CampusSkeletonBox(height: 14)),
    ],
  );
}

typedef AnimeErrorAction = ({String label, IconData icon, VoidCallback onPressed});

/// 只按已知的错误分类展示文案，未知异常与服务端原文都不进入界面。
class AnimeErrorCard extends StatefulWidget {
  const AnimeErrorCard({super.key, required this.error, required this.onRetry, this.divert = const []});

  final Object error;
  final VoidCallback onRetry;
  final List<AnimeErrorAction> divert;

  @override
  State<AnimeErrorCard> createState() => _AnimeErrorCardState();
}

class _AnimeErrorCardState extends State<AnimeErrorCard> {
  Timer? _countdown;
  int _remaining = 0;

  AnimeCatalogFailure? get _failure => switch (widget.error) {
    final AnimeCatalogFailure failure => failure,
    _ => null,
  };

  @override
  void initState() {
    super.initState();
    _reset();
  }

  @override
  void didUpdateWidget(AnimeErrorCard oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(widget.error, oldWidget.error)) _reset();
  }

  void _reset() {
    _countdown?.cancel();
    _remaining = 0;
    final failure = _failure;
    if (failure?.code != AnimeGatewayError.rateLimited && failure?.code != AnimeGatewayError.quotaExceeded) return;
    final wait = failure?.retryAfter;
    if (wait == null || wait <= Duration.zero) return;
    final seconds = wait.inSeconds;
    final fraction = wait - Duration(seconds: seconds);

    // HTTP 日期可能给出不足一秒的尾数。向上取整显示，在允许重试的时刻解禁。
    void countSeconds() {
      _remaining = seconds;
      if (seconds == 0) return;
      _countdown = Timer.periodic(const Duration(seconds: 1), (timer) {
        setState(() => _remaining = (seconds - timer.tick).clamp(0, seconds));
        if (_remaining == 0) timer.cancel();
      });
    }

    if (fraction == Duration.zero) {
      countSeconds();
    } else {
      _remaining = seconds + 1;
      _countdown = Timer(fraction, () => setState(countSeconds));
    }
  }

  @override
  void dispose() {
    _countdown?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final failure = _failure;
    final code = failure?.code;
    final status = failure?.statusCode ?? 0;
    final unsupported = widget.error is UnsupportedError;
    if (code == AnimeGatewayError.cancelled) return const SizedBox.shrink();
    final (title, subtitle) = switch (code) {
      AnimeGatewayError.denied => ('联网设置已关闭动漫浏览', null),
      AnimeGatewayError.timeout => ('番剧库响应太慢', null),
      AnimeGatewayError.rateLimited ||
      AnimeGatewayError.quotaExceeded => ('请求太频繁', _remaining > 0 ? '$_remaining 秒后可以重试' : null),
      AnimeGatewayError.http when status >= 500 && status < 600 => ('番剧库暂时不可用', '对方服务出了问题'),
      AnimeGatewayError.http || AnimeGatewayError.network => ('连不上番剧库', '检查网络后重试'),
      AnimeGatewayError.tooLarge || AnimeGatewayError.invalidResponse => ('番剧库返回了异常数据', null),
      AnimeGatewayError.invalidInput => ('筛选条件无效', '检查标签、日期或评分范围'),
      null when unsupported => ('当前版本尚未接入', null),
      null || AnimeGatewayError.cancelled => ('加载失败', '稍后再试'),
    };
    final (action, icon) = switch (code) {
      AnimeGatewayError.invalidInput => ('修改条件', CampusIcons.filter),
      _ => ('重试', CampusIcons.sync),
    };
    final text = Theme.of(context).textTheme;
    final palette = CampusPalette.of(context);
    final card = CampusSurface(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        spacing: CampusGap.small,
        children: [
          CampusIcon(
            code == AnimeGatewayError.denied ? CampusIcons.cloudOff : CampusIcons.warning,
            size: 32,
            color: palette.onSurfaceVariant,
          ),
          BalancedText(title, style: text.titleMedium, textAlign: TextAlign.center),
          if (subtitle != null) BalancedText(subtitle, style: text.bodyMedium, textAlign: TextAlign.center),
          if (!unsupported)
            Wrap(
              spacing: CampusGap.small,
              runSpacing: CampusGap.small,
              alignment: WrapAlignment.center,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                FilledButton.icon(
                  style: campusProminent.copyWith(minimumSize: const WidgetStatePropertyAll(Size(48, 52))),
                  onPressed: _remaining == 0 ? widget.onRetry : null,
                  icon: CampusIcon(icon),
                  label: Text(action),
                ),
                if (code != AnimeGatewayError.invalidInput)
                  for (final item in widget.divert.take(2))
                    FilledButton.tonalIcon(
                      onPressed: item.onPressed,
                      icon: CampusIcon(item.icon),
                      label: Text(item.label),
                    ),
              ],
            ),
        ],
      ),
    );
    return AnimeContent(
      width: 420,
      child: Scrollable.maybeOf(context, axis: Axis.vertical) == null
          ? SingleChildScrollView(primary: false, child: card)
          : card,
    );
  }
}

class AnimeStaleBar extends StatelessWidget {
  const AnimeStaleBar({super.key, required this.loadedAt, required this.onRetry});
  final DateTime loadedAt;
  final VoidCallback onRetry;

  @override
  Widget build(BuildContext context) => AnimeNoticeBar(
    message: '刷新失败，正在看 ${formatCampusClock(loadedAt)} 的内容',
    action: TextButton.icon(onPressed: onRetry, icon: const CampusIcon(CampusIcons.sync), label: const Text('重试')),
  );
}

class AnimeIncognitoBar extends StatefulWidget {
  const AnimeIncognitoBar({super.key, required this.service, this.onTurnOff});
  final AnimeService service;
  final VoidCallback? onTurnOff;

  @override
  State<AnimeIncognitoBar> createState() => _AnimeIncognitoBarState();
}

class _AnimeIncognitoBarState extends State<AnimeIncognitoBar> {
  bool _saving = false;

  @override
  void didUpdateWidget(AnimeIncognitoBar oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.service != widget.service) _saving = false;
  }

  Future<void> _turnOff() async {
    if (_saving) return;
    setState(() => _saving = true);
    final service = widget.service;
    final saved = await service.setIncognito(false);
    if (!mounted || service != widget.service) return;
    setState(() => _saving = false);
    if (saved) {
      widget.onTurnOff?.call();
    } else {
      showCampusToast(context, '关闭无痕模式失败');
    }
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: widget.service,
    builder: (_, _) => widget.service.settings.incognito
        ? AnimeNoticeBar(
            message: '无痕中，不会新增记录',
            action: TextButton.icon(
              onPressed: _saving ? null : _turnOff,
              icon: _saving ? const CampusLoader(size: 20) : const CampusIcon(CampusIcons.close),
              label: const Text('关闭'),
            ),
          )
        : const SizedBox.shrink(),
  );
}

class AnimeNoticeBar extends StatelessWidget {
  const AnimeNoticeBar({super.key, required this.message, this.action});
  final String message;
  final Widget? action;

  @override
  Widget build(BuildContext context) {
    final palette = CampusPalette.of(context);
    return Container(
      constraints: const BoxConstraints(minHeight: 48),
      margin: const EdgeInsets.symmetric(horizontal: CampusGap.large),
      decoration: BoxDecoration(
        color: palette.attention.withValues(alpha: .08),
        borderRadius: BorderRadius.circular(CampusGap.large),
      ),
      padding: const EdgeInsets.symmetric(horizontal: CampusGap.medium),
      child: Row(
        spacing: CampusGap.small,
        children: [
          Expanded(
            child: BalancedText(
              message,
              style: Theme.of(context).textTheme.bodyMedium?.copyWith(color: palette.attentionText),
            ),
          ),
          ?action,
        ],
      ),
    );
  }
}

class AnimeScorePill extends StatelessWidget {
  const AnimeScorePill({super.key, required this.score});
  final double score;

  @override
  Widget build(BuildContext context) {
    if (score <= 0 || !score.isFinite) return const SizedBox.shrink();
    final palette = CampusPalette.of(context);
    final value = score.toStringAsFixed(1);
    return Semantics(
      label: '评分 $value',
      excludeSemantics: true,
      child: _Badge(icon: CampusIcons.favorite, color: palette.attentionText, child: Text(value)),
    );
  }
}

class AnimeProgressLine extends StatelessWidget {
  const AnimeProgressLine({super.key, required this.value, required this.label});
  final double value;
  final String label;

  @override
  Widget build(BuildContext context) {
    final palette = CampusPalette.of(context);
    return LinearProgressIndicator(
      value: value.clamp(0.0, 1.0),
      semanticsLabel: label,
      minHeight: 3,
      trackGap: 0,
      stopIndicatorRadius: 0,
      color: palette.accent,
      backgroundColor: palette.outlineSubtle,
    );
  }
}

class AnimeSourceStateBadge extends StatelessWidget {
  const AnimeSourceStateBadge({super.key, required this.state, this.rttMs});

  factory AnimeSourceStateBadge.health(AnimeRouteHealth health, {Key? key, int? rttMs}) => AnimeSourceStateBadge(
    key: key,
    state: switch (health) {
      AnimeRouteHealth.ok => AnimeSourceStatus.ok,
      AnimeRouteHealth.timeout => AnimeSourceStatus.timeout,
      AnimeRouteHealth.needVerify => AnimeSourceStatus.needVerify,
      AnimeRouteHealth.rateLimited => AnimeSourceStatus.rateLimited,
      AnimeRouteHealth.unavailable => AnimeSourceStatus.failed,
      AnimeRouteHealth.restricted => AnimeSourceStatus.denied,
    },
    rttMs: rttMs,
  );

  final AnimeSourceStatus state;
  final int? rttMs;

  @override
  Widget build(BuildContext context) {
    final palette = CampusPalette.of(context);
    final (label, icon, color) = switch (state) {
      AnimeSourceStatus.ok => ('可用', CampusIcons.success, palette.tagColors[2]),
      AnimeSourceStatus.timeout => ('超时', CampusIcons.timer, palette.attentionText),
      AnimeSourceStatus.needVerify => ('需验证', CampusIcons.shieldAlert, palette.attentionText),
      AnimeSourceStatus.rateLimited => ('限流', CampusIcons.speed, palette.attentionText),
      AnimeSourceStatus.failed || AnimeSourceStatus.coolingDown => ('打不开', CampusIcons.failed, palette.danger),
      AnimeSourceStatus.noMatch => ('没有这部番', CampusIcons.search, palette.onSurfaceVariant),
      AnimeSourceStatus.denied => ('未允许访问', CampusIcons.lock, palette.onSurfaceVariant),
      AnimeSourceStatus.cancelled => ('已停止', CampusIcons.stop, palette.onSurfaceVariant),
      AnimeSourceStatus.reselect => ('需重选', CampusIcons.swapDevice, palette.attentionText),
    };
    return _Badge(
      icon: icon,
      color: color,
      child: Wrap(
        spacing: CampusGap.small,
        runSpacing: CampusGap.tight,
        children: [Text(label), if (rttMs case final ms? when ms >= 0) Text('$ms ms')],
      ),
    );
  }
}

class _Badge extends StatelessWidget {
  const _Badge({required this.icon, required this.color, required this.child});
  final IconData icon;
  final Color color;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final palette = CampusPalette.of(context);
    return DecoratedBox(
      decoration: ShapeDecoration(shape: const StadiumBorder(), color: palette.surface),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: CampusGap.small, vertical: CampusGap.hairline),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          spacing: CampusGap.tight,
          children: [
            CampusIcon(icon, size: 14, color: color),
            Flexible(
              child: DefaultTextStyle(
                style: Theme.of(context).textTheme.bodyMedium!.copyWith(
                  fontSize: CampusFontSize.secondary,
                  fontFeatures: const [FontFeature.tabularFigures()],
                  color: palette.onSurfaceVariant,
                ),
                child: child,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

String animeBytes(int bytes) {
  if (bytes <= 0) return '0 B';
  if (bytes < 1024) return '$bytes B';
  final (shift, unit) = switch (bytes) {
    >= 1 << 40 => (40, 'TB'),
    >= 1 << 30 => (30, 'GB'),
    >= 1 << 20 => (20, 'MB'),
    _ => (10, 'KB'),
  };
  final digits = (bytes / (1 << shift)).toStringAsFixed(1);
  return '${digits.endsWith('.0') ? digits.substring(0, digits.length - 2) : digits} $unit';
}

String animeEpisodeLabel(AnimeWatchProgress progress) {
  final number = progress.episodeNumber;
  if (number > 0 && number.isFinite) return '第 ${number == number.truncate() ? number.toInt() : number} 集';
  final title = progress.episodeTitle.trim();
  return title.isEmpty || title == '第 0 集' ? '正片' : title;
}

String animePositionLabel(Duration position, Duration total) {
  final played = formatCinemaDuration(position.isNegative ? Duration.zero : position);
  return total > Duration.zero ? '$played / ${formatCinemaDuration(total)}' : played;
}

const kAnimeSuggestedTags = <String>[
  '日常',
  '奇幻',
  '校园',
  '原创',
  '百合',
  '战斗',
  '冒险',
  '科幻',
  '恋爱',
  '搞笑',
  '治愈',
  '悬疑',
  '运动',
  '音乐',
  '青春',
  '机战',
];
