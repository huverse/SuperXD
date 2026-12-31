import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';

import 'package:superxd/domain/anime_catalog.dart';
import 'package:superxd/domain/anime_models.dart';
import 'package:superxd/domain/campus_clock.dart';
import 'package:superxd/theme/campus_empty.dart';
import 'package:superxd/theme/campus_glass_button.dart';
import 'package:superxd/theme/campus_glass_menu.dart';
import 'package:superxd/theme/campus_icons.dart';
import 'package:superxd/theme/campus_loading.dart';
import 'package:superxd/theme/campus_palette.dart';
import 'package:superxd/theme/campus_skeleton.dart';
import 'package:superxd/theme/campus_tabs.dart';
import 'package:superxd/theme/campus_tokens.dart';
import 'package:superxd/theme/campus_typesetting.dart';
import 'package:superxd/toolbox/cinema/anime/anime_poster_card.dart';
import 'package:superxd/toolbox/cinema/anime/anime_source_port.dart';
import 'package:superxd/toolbox/cinema/cinema_poster.dart' show formatCinemaDuration;
import 'package:superxd/toolbox/endpoint_route_sheet.dart';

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
  CampusMenuItem(value: AnimePosterDensity.cover, label: '纯封面', icon: CampusIcons.coverView),
];

IconData animeDensityIcon(AnimePosterDensity density) => kAnimeDensityItems.firstWhere((e) => e.value == density).icon!;

/// [人工决策-2026-12-30 23:21:28] D6 动漫分栏局部采用 navAccent，固定底色避免透明页面和头图降低按压时的对比度。
class AnimeTabs<T> extends StatelessWidget {
  const AnimeTabs({
    super.key,
    required this.values,
    required this.label,
    required this.selected,
    required this.onSelected,
    this.count,
    this.controller,
    this.background,
    this.padding = const EdgeInsets.symmetric(horizontal: CampusGap.tight),
  });

  final List<T> values;
  final String Function(T value) label;
  final T selected;
  final ValueChanged<T> onSelected;
  final int? Function(T value)? count;
  final PageController? controller;
  /// 弹层内传 `Colors.transparent` 以透出弹层自身表面，常规页面默认使用不透明 `backgroundTop`。
  final Color? background;
  final EdgeInsetsGeometry padding;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final palette = CampusPalette.of(context);
    final color = background ?? palette.backgroundTop;
    final tabs = ClipRect(
      child: CampusTabs<T>(
        values: values,
        label: label,
        selected: selected,
        onSelected: onSelected,
        count: count,
        controller: controller,
        padding: padding,
      ),
    );
    return Theme(
      data: theme.copyWith(extensions: [
        ...theme.extensions.values.where((extension) => extension is! CampusPalette),
        palette.copyWith(accent: palette.navAccent),
      ]),
      child: color.a == 0 ? tabs : ColoredBox(color: color, child: tabs),
    );
  }
}

/// 仅判断可见的纵向视口。各页先核对查询代次、游标和在途操作，再占用自己的读取锁。
bool animeShouldAppend(BuildContext context, ScrollController controller) {
  if (!context.mounted || controller.positions.length != 1) return false;
  final position = controller.position;
  return position.axis == Axis.vertical &&
      position.hasContentDimensions &&
      position.hasViewportDimension &&
      position.viewportDimension > 0 &&
      position.hasPixels &&
      position.pixels >= 0 &&
      position.extentAfter <= position.viewportDimension * 1.5 &&
      TickerMode.valuesOf(context).enabled &&
      ModalRoute.isCurrentOf(context) != false;
}

class AnimePageFooter extends StatelessWidget {
  const AnimePageFooter({super.key, required this.loading, required this.failedAppend, required this.onRetry});

  final bool loading;
  final bool failedAppend;
  final VoidCallback? onRetry;

  @override
  Widget build(BuildContext context) {
    if (loading) {
      return SizedBox(
        height: kMinInteractiveDimension,
        child: Center(child: Semantics(label: '正在加载', child: const CampusLoader(size: 24))),
      );
    }
    if (!failedAppend) return const SizedBox.shrink();
    return Center(
      child: TextButton.icon(
        onPressed: onRetry,
        icon: const CampusIcon(CampusIcons.sync),
        label: const BalancedText('加载失败，点按重试', textAlign: TextAlign.center),
      ),
    );
  }
}

/// 两行片名、两行副文和评分胶囊共用同一行高预算，放送表骨架与实卡同步。
double animeAiringHeight(BuildContext context) {
  final text = Theme.of(context).textTheme;
  final title = campusTextHeight(context, '字', style: text.titleMedium);
  final detail = campusTextHeight(context, '字', style: text.bodyMedium);
  return math.max(132.0, 2 * (title + detail + CampusGap.medium + CampusGap.small));
}

SliverGridDelegateWithFixedCrossAxisCount animeAiringGrid(BuildContext context, double width) =>
    SliverGridDelegateWithFixedCrossAxisCount(
      crossAxisCount: width >= 840 ? 2 : 1,
      crossAxisSpacing: CampusGap.medium,
      mainAxisSpacing: CampusGap.medium,
      mainAxisExtent: animeAiringHeight(context),
    );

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
  }) => CampusSkeletonGroup(
    label: label,
    loading: loading,
    skeleton: _SkeletonColumn(
      width: AnimeWidth.grid,
      child: LayoutBuilder(
        builder: (context, constraints) {
          final grid = animeAiringGrid(context, constraints.maxWidth);
          return GridView.builder(
            primary: false,
            shrinkWrap: true,
            physics: const NeverScrollableScrollPhysics(),
            padding: _insets,
            gridDelegate: grid,
            itemCount: count * grid.crossAxisCount,
            itemBuilder: (_, _) => const Padding(
              padding: EdgeInsets.all(CampusGap.medium),
              child: _CoverRow(width: 72),
            ),
          );
        },
      ),
    ),
    child: child,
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
  const AnimeErrorCard({
    super.key,
    required this.error,
    required this.onRetry,
    this.divert = const [],
    this.routeStatus,
    this.onRoutes,
  });

  final Object error;
  final VoidCallback onRetry;
  final List<AnimeErrorAction> divert;
  final Widget? routeStatus;
  final VoidCallback? onRoutes;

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
    final routes = code != AnimeGatewayError.invalidInput && code != AnimeGatewayError.denied;
    return CampusActivityEmpty(
      icon: code == AnimeGatewayError.denied ? CampusIcons.cloudOff : CampusIcons.warning,
      title: title,
      subtitle: subtitle,
      action: unsupported ? null : Column(
        mainAxisSize: MainAxisSize.min,
        spacing: CampusGap.medium,
        children: [
          if (routes && widget.routeStatus != null) widget.routeStatus!,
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
              if (routes && widget.onRoutes != null)
                FilledButton.tonalIcon(
                  onPressed: widget.onRoutes,
                  icon: const CampusIcon(CampusIcons.speed),
                  label: const Text('线路与测速'),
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
  }
}

class AnimeStaleBar extends StatelessWidget {
  const AnimeStaleBar({super.key, required this.loadedAt, required this.onRetry, this.onRoutes});
  final DateTime loadedAt;
  final VoidCallback onRetry;
  final VoidCallback? onRoutes;

  @override
  Widget build(BuildContext context) => AnimeNoticeBar(
    message: '刷新失败，正在看 ${formatCampusClock(loadedAt)} 的内容',
    stackActions: onRoutes != null,
    action: Wrap(
      spacing: CampusGap.small,
      runSpacing: CampusGap.tight,
      children: [
        TextButton.icon(onPressed: onRetry, icon: const CampusIcon(CampusIcons.sync), label: const Text('重试')),
        if (onRoutes != null)
          TextButton.icon(onPressed: onRoutes, icon: const CampusIcon(CampusIcons.speed), label: const Text('切线')),
      ],
    ),
  );
}

class AnimeNoticeBar extends StatelessWidget {
  const AnimeNoticeBar({super.key, required this.message, this.action, this.stackActions = false});
  final String message;
  final Widget? action;
  final bool stackActions;

  @override
  Widget build(BuildContext context) {
    final palette = CampusPalette.of(context);
    final label = BalancedText(
      message,
      style: Theme.of(context).textTheme.bodyMedium?.copyWith(color: palette.attentionText),
    );
    return Container(
      constraints: const BoxConstraints(minHeight: 48),
      margin: const EdgeInsets.symmetric(horizontal: CampusGap.large),
      decoration: BoxDecoration(
        color: palette.attention.withValues(alpha: .08),
        borderRadius: BorderRadius.circular(CampusGap.large),
      ),
      padding: const EdgeInsets.symmetric(horizontal: CampusGap.medium),
      child: stackActions
          ? Padding(
              padding: const EdgeInsets.only(top: CampusGap.small),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [label, ?action],
              ),
            )
          : Row(spacing: CampusGap.small, children: [Expanded(child: label), ?action]),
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
  const AnimeProgressLine({super.key, required this.value, required this.label, this.color});
  final double value;
  final String label;
  final Color? color;

  @override
  Widget build(BuildContext context) {
    final palette = CampusPalette.of(context);
    return LinearProgressIndicator(
      value: value.clamp(0.0, 1.0),
      semanticsLabel: label,
      minHeight: 3,
      trackGap: 0,
      stopIndicatorRadius: 0,
      color: color ?? palette.accent,
      backgroundColor: palette.outlineSubtle,
    );
  }
}

class AnimeSourceStateBadge extends StatelessWidget {
  const AnimeSourceStateBadge({super.key, required this.state});

  factory AnimeSourceStateBadge.health(AnimeRouteHealth health, {Key? key}) => AnimeSourceStateBadge(
    key: key,
    state: switch (health) {
      AnimeRouteHealth.ok => AnimeSourceStatus.ok,
      AnimeRouteHealth.timeout => AnimeSourceStatus.timeout,
      AnimeRouteHealth.needVerify => AnimeSourceStatus.needVerify,
      AnimeRouteHealth.rateLimited => AnimeSourceStatus.rateLimited,
      AnimeRouteHealth.unavailable => AnimeSourceStatus.failed,
      AnimeRouteHealth.restricted => AnimeSourceStatus.denied,
    },
  );

  final AnimeSourceStatus state;

  @override
  Widget build(BuildContext context) {
    final p = CampusPalette.of(context);
    return switch (state) {
      AnimeSourceStatus.noMatch => const EndpointTag('没有这部番'),
      AnimeSourceStatus.cancelled => const EndpointTag('已停止'),
      AnimeSourceStatus.ok => EndpointStatusPill('可用', icon: CampusIcons.success, tone: p.tagColors[2]),
      AnimeSourceStatus.timeout => EndpointStatusPill('超时', icon: CampusIcons.timer, tone: p.danger),
      AnimeSourceStatus.needVerify => EndpointStatusPill('需验证', icon: CampusIcons.shieldAlert, tone: p.attentionText),
      AnimeSourceStatus.rateLimited => EndpointStatusPill('限流', icon: CampusIcons.speed, tone: p.attentionText),
      AnimeSourceStatus.failed => EndpointStatusPill('不可达', icon: CampusIcons.failed, tone: p.danger),
      AnimeSourceStatus.coolingDown => EndpointStatusPill('冷却中', icon: CampusIcons.timer, tone: p.attentionText),
      AnimeSourceStatus.denied => EndpointStatusPill('联网受限', icon: CampusIcons.lock, tone: p.onSurfaceVariant),
      AnimeSourceStatus.reselect => EndpointStatusPill('需重选', icon: CampusIcons.swapDevice, tone: p.attentionText),
    };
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
