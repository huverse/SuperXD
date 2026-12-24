import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';

import 'package:superxd/domain/anime_models.dart';
import 'package:superxd/domain/campus_clock.dart';
import 'package:superxd/domain/campus_log.dart';
import 'package:superxd/theme/campus_icons.dart';
import 'package:superxd/theme/campus_motion.dart';
import 'package:superxd/theme/campus_palette.dart';
import 'package:superxd/theme/campus_tokens.dart';
import 'package:superxd/theme/campus_transitions.dart';
import 'package:superxd/theme/campus_typesetting.dart';
import 'package:superxd/theme/dot_separated_text.dart';
import 'package:superxd/toolbox/cinema/anime/anime_browse_port.dart';
import 'package:superxd/toolbox/cinema/anime/anime_detail_port.dart';
import 'package:superxd/toolbox/cinema/anime/anime_service.dart' show AnimeService;
import 'package:superxd/toolbox/cinema/anime/anime_shelf.dart' show AnimePosterDensity;
import 'package:superxd/toolbox/toolbox_image.dart';

export 'package:superxd/toolbox/cinema/anime/anime_shelf.dart' show AnimePosterDensity;

/// 每个页面或栏只持有一个检查函数，头图和封面共用缓存。图片缓存仅弱引用页面。
class AnimePosterScope extends StatefulWidget {
  const AnimePosterScope({super.key, required this.detail, this.automatic, this.active = true, required this.child});

  final AnimeDetailPort? detail;
  final AnimeBrowsePort? automatic;
  final bool active;
  final Widget child;

  @override
  State<AnimePosterScope> createState() => _AnimePosterScopeState();
}

class _AnimePosterScopeState extends State<AnimePosterScope> {
  late final _canRequest = _guard(WeakReference(this));
  ModalRoute<Object?>? _route;

  static bool Function() _guard(WeakReference<_AnimePosterScopeState> owner) => () {
    final page = owner.target;
    if (page == null || !page.mounted || !page.widget.active || page._route?.isCurrent == false) return false;
    return page.widget.detail?.browseAllowed ?? page.widget.automatic?.autoBrowseAllowed ?? false;
  };

  @override
  Widget build(BuildContext context) {
    _route = ModalRoute.of(context);
    return _PosterAccess(
      canRequest: _canRequest,
      active: _canRequest(),
      child: widget.child,
    );
  }
}

class _PosterAccess extends InheritedWidget {
  const _PosterAccess({required this.canRequest, required this.active, required super.child});
  final bool Function() canRequest;
  final bool active;
  @override
  bool updateShouldNotify(_PosterAccess oldWidget) =>
      active != oldWidget.active || canRequest != oldWidget.canRequest;
}

bool _denyPoster() => false;

// [人工决策-2026-12-24 21:00:00] Bangumi 公开图片直连连续失败后在本次会话优先用可达图床。
const _posterHosts = ['lain.bgm.tv', 'wsrv.nl', 'images.weserv.nl'];
final _posterRoutes = ToolboxImageRoutes(_posterHosts);

Iterable<String> _posterMirrors(String url) sync* {
  if (url.length > 8192) return;
  final uri = Uri.tryParse(url);
  if (uri == null || uri.scheme != 'https' || uri.authority != _posterHosts.first || uri.path.isEmpty) return;
  // 仅交付公开路径，查询串、片段与其他主机的图片不发往图床。
  final path = Uri.encodeQueryComponent(uri.path).replaceAll('%2F', '/');
  for (final host in _posterHosts.skip(1)) {
    yield 'https://$host/?url=${uri.host}$path';
  }
}

ToolboxRemoteImage animePosterProvider(
  BuildContext context, {
  required String url,
  String? fallbackUrl,
  required double width,
  required double height,
}) {
  final ratio = MediaQuery.devicePixelRatioOf(context);
  final access = context.dependOnInheritedWidgetOfExactType<_PosterAccess>();
  final mirrors = List<String>.unmodifiable({
    ..._posterMirrors(url),
    if (fallbackUrl != null && fallbackUrl != url) ..._posterMirrors(fallbackUrl),
  });
  return ToolboxRemoteImage(
    url,
    fallbackUrl: fallbackUrl,
    fallbackUrls: mirrors,
    routes: mirrors.isEmpty ? null : _posterRoutes,
    module: 'Anime',
    publicOnly: true,
    canRequest: access?.canRequest ?? _denyPoster,
    targetWidth: (width * ratio).ceil(),
    targetHeight: (height * ratio).ceil(),
  );
}

/// 父级给尺寸和裁剪形状，同一张海报的占位、加载和失败态保持布局不变。
class AnimePosterImage extends StatelessWidget {
  const AnimePosterImage({super.key, required this.url, this.fallbackUrl});

  factory AnimePosterImage.cover(AnimeSubject? subject, {bool large = false}) {
    if (subject == null) return const AnimePosterImage(url: '');
    final candidates = {
      if (large) subject.coverLargeUrl else subject.coverMediumUrl,
      if (large) subject.coverMediumUrl else subject.coverLargeUrl,
      subject.coverUrl,
    }..remove('');
    return AnimePosterImage(
      url: candidates.firstOrNull ?? '',
      fallbackUrl: candidates.elementAtOrNull(1),
    );
  }

  final String url;
  final String? fallbackUrl;

  ToolboxRemoteImage provider(BuildContext context, double width, double height) =>
      animePosterProvider(context, url: url, fallbackUrl: fallbackUrl, width: width, height: height);

  @override
  Widget build(BuildContext context) {
    final palette = CampusPalette.of(context);
    final placeholder = ColoredBox(
      color: palette.outlineSubtle,
      child: Center(child: CampusIcon(CampusIcons.cinema, size: 24, color: palette.onSurfaceVariant)),
    );
    if (url.isEmpty || context.dependOnInheritedWidgetOfExactType<_PosterAccess>()?.active != true) return placeholder;
    return LayoutBuilder(
      builder: (context, box) => Image(
        image: provider(context, box.maxWidth, box.maxHeight),
        fit: BoxFit.cover,
        excludeFromSemantics: true,
        frameBuilder: (context, child, frame, synchronous) {
          if (frame == null) return placeholder;
          if (synchronous || !CampusMotion.allowed(context)) return child;
          return TweenAnimationBuilder<double>(
            duration: const Duration(milliseconds: 160),
            tween: Tween(begin: 0, end: 1),
            builder: (context, opacity, image) => opacity == 1
                ? image!
                : Stack(
                    fit: StackFit.expand,
                    children: [
                      placeholder,
                      Opacity(opacity: opacity, child: image),
                    ],
                  ),
            child: child,
          );
        },
        errorBuilder: (_, _, _) => placeholder,
      ),
    );
  }
}

class AnimeFollowBadges extends StatefulWidget {
  const AnimeFollowBadges({super.key, required this.service, required this.subjects, required this.builder});

  final AnimeService service;
  final Iterable<AnimeSubject> subjects;
  final Widget Function(BuildContext, Map<String, AnimeFollowStatus>) builder;

  @override
  State<AnimeFollowBadges> createState() => _AnimeFollowBadgesState();
}

class _AnimeFollowBadgesState extends State<AnimeFollowBadges> {
  Set<String> _ids = const {};
  final _statuses = <String, AnimeFollowStatus>{};
  int _revision = -1;
  int _loadedRevision = -1;
  int _ticket = 0;

  @override
  void initState() {
    super.initState();
    widget.service.addListener(_changed);
    _read();
  }

  @override
  void didUpdateWidget(AnimeFollowBadges oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.service != widget.service) {
      oldWidget.service.removeListener(_changed);
      widget.service.addListener(_changed);
      _revision = _loadedRevision = -1;
    }
    _read();
  }

  @override
  void dispose() {
    widget.service.removeListener(_changed);
    super.dispose();
  }

  void _changed() {
    if (widget.service.followRevision != _revision) _read();
  }

  void _read() {
    final ids = {for (final subject in widget.subjects) subject.subjectId};
    final revision = widget.service.followRevision;
    if (revision == _revision && setEquals(ids, _ids)) return;
    final refresh = revision != _loadedRevision;
    _revision = revision;
    _ids = ids;
    _statuses.removeWhere((id, _) => !ids.contains(id));
    final missing = refresh ? ids : ids.difference(_statuses.keys.toSet());
    final ticket = ++_ticket;
    if (missing.isNotEmpty) unawaited(_load(missing, ticket));
  }

  Future<void> _load(Set<String> ids, int ticket) async {
    try {
      final statuses = await widget.service.followStatuses(ids);
      if (!mounted || ticket != _ticket) return;
      setState(() {
        _loadedRevision = _revision;
        for (final id in ids) {
          _statuses[id] = statuses[id] ?? AnimeFollowStatus.none;
        }
      });
    } catch (error, stack) {
      campusLog('[Anime] action=poster_badges errorType=${error.runtimeType}\n$stack');
      if (mounted && ticket == _ticket) showCampusToast(context, '读取追番标记失败');
    }
  }

  @override
  Widget build(BuildContext context) => widget.builder(context, _statuses);
}

extension AnimeFollowStatusStyle on AnimeFollowStatus {
  IconData get icon => switch (this) {
    AnimeFollowStatus.none => CampusIcons.follow,
    AnimeFollowStatus.watching => CampusIcons.resume,
    AnimeFollowStatus.wish => CampusIcons.bookmark,
    AnimeFollowStatus.watched => CampusIcons.success,
    AnimeFollowStatus.onHold => CampusIcons.pause,
    AnimeFollowStatus.dropped => CampusIcons.stop,
  };

  Color colorOf(CampusPalette palette) => switch (this) {
    AnimeFollowStatus.watching => palette.accent,
    AnimeFollowStatus.wish => palette.tagColors[1],
    AnimeFollowStatus.watched => palette.tagColors[2],
    AnimeFollowStatus.none || AnimeFollowStatus.onHold => palette.onSurfaceVariant,
    AnimeFollowStatus.dropped => palette.outline,
  };
}

extension AnimePosterGridLayout on AnimePosterDensity {
  TextStyle _titleStyle(BuildContext context) {
    final theme = Theme.of(context).textTheme;
    return this == AnimePosterDensity.comfortable
        ? theme.titleMedium!
        : theme.bodyMedium!.copyWith(fontWeight: FontWeight.w600, color: CampusPalette.of(context).onSurface);
  }

  /// 网格和骨架共用相同的行高与断点。width 包含两侧各一份 CampusGap.large。
  SliverGridDelegateWithFixedCrossAxisCount gridDelegate(BuildContext context, double width) {
    final largeType =
        MediaQuery.textScalerOf(context).scale(CampusFontSize.secondary) >= CampusFontSize.secondary * 1.3;
    final (normal, spacious, compact) = switch (width) {
      >= 840 => (6, 5, 8),
      >= 600 => (5, 4, 6),
      < 336 => (3, 2, 3),
      _ => (3, 2, largeType && width < 380 ? 3 : 4),
    };
    final (columns, gap, rowGap) = switch (this) {
      AnimePosterDensity.grid => (normal, CampusGap.medium, CampusGap.large),
      AnimePosterDensity.comfortable => (spacious, CampusGap.medium, 20.0),
      AnimePosterDensity.cover => (compact, CampusGap.small, CampusGap.small),
    };
    final imageWidth = (width - CampusGap.large * 2 - gap * (columns - 1)).clamp(0.0, width) / columns;
    double extent = imageWidth * 1.5;
    if (this != AnimePosterDensity.cover) {
      final title = campusTextHeight(context, '字', style: _titleStyle(context)).ceilToDouble();
      final secondary = campusTextHeight(context, '字', style: Theme.of(context).textTheme.bodyMedium).ceilToDouble();
      extent += CampusGap.small + title * 2 + secondary * (this == AnimePosterDensity.grid ? 1 : 2);
    }
    return SliverGridDelegateWithFixedCrossAxisCount(
      crossAxisCount: columns,
      mainAxisExtent: extent,
      mainAxisSpacing: rowGap,
      crossAxisSpacing: gap,
    );
  }
}

/// 放在纵向滚动区内。时间表已查询整周状态时直接复用。
class AnimePosterGrid extends StatelessWidget {
  const AnimePosterGrid({
    super.key,
    required this.service,
    required this.subjects,
    required this.onOpen,
    this.statuses,
    this.allowImages = true,
    this.density = AnimePosterDensity.grid,
    this.rankFrom,
    this.selection,
    this.onToggle,
    this.onLongPress,
    this.progressOf,
  });

  final AnimeService service;
  final List<AnimeSubject> subjects;
  final Map<String, AnimeFollowStatus>? statuses;
  final ValueChanged<AnimeSubject> onOpen;
  final bool allowImages;
  final AnimePosterDensity density;
  final int? rankFrom;
  final Set<String>? selection;
  final ValueChanged<AnimeSubject>? onToggle;
  final ValueChanged<AnimeSubject>? onLongPress;
  final String? Function(AnimeSubject)? progressOf;

  @override
  Widget build(BuildContext context) {
    final known = statuses;
    if (known != null) return _grid(context, known);
    return AnimeFollowBadges(service: service, subjects: subjects, builder: _grid);
  }

  Widget _grid(BuildContext context, Map<String, AnimeFollowStatus> statuses) => SliverLayoutBuilder(
    builder: (context, box) => SliverPadding(
      padding: const EdgeInsets.symmetric(horizontal: CampusGap.large),
      sliver: SliverGrid.builder(
        gridDelegate: density.gridDelegate(context, box.crossAxisExtent),
        itemCount: subjects.length,
        itemBuilder: (context, index) {
          final subject = subjects[index];
          final tap = selection == null ? onOpen : onToggle;
          return _Poster(
            key: ValueKey(subject.subjectId),
            subject: subject,
            allowImages: allowImages,
            density: density,
            rank: rankFrom == null ? null : rankFrom! + index,
            selected: selection?.contains(subject.subjectId),
            status: statuses[subject.subjectId] ?? AnimeFollowStatus.none,
            progress: density == AnimePosterDensity.grid ? progressOf?.call(subject)?.trim() : null,
            onTap: () => tap?.call(subject),
            onLongPress: onLongPress == null ? null : () => onLongPress!(subject),
          );
        },
      ),
    ),
  );
}

class _Poster extends StatelessWidget {
  const _Poster({
    super.key,
    required this.subject,
    required this.allowImages,
    required this.density,
    required this.rank,
    required this.selected,
    required this.status,
    required this.progress,
    required this.onTap,
    required this.onLongPress,
  });

  final AnimeSubject subject;
  final bool allowImages;
  final AnimePosterDensity density;
  final int? rank;
  final bool? selected;
  final AnimeFollowStatus status;
  final String? progress;
  final VoidCallback onTap;
  final VoidCallback? onLongPress;

  @override
  Widget build(BuildContext context) {
    final score = subject.ratingScore.isFinite && subject.ratingScore > 0 ? subject.ratingScore.toStringAsFixed(1) : '';
    final title = subject.displayTitle.isEmpty ? '未命名番剧' : subject.displayTitle;
    final compact = density == AnimePosterDensity.cover;
    final year = compact || subject.airDate == null ? '' : campusInstant(subject.airDate).year.toString();
    final subtitle = (progress?.isNotEmpty ?? false) ? progress! : year;
    final tile = ToolboxImageButton(
      onTap: onTap,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          AspectRatio(aspectRatio: 2 / 3, child: _cover(context, score)),
          if (!compact) ...[
            const SizedBox(height: CampusGap.small),
            Expanded(
              child: Text(title, style: density._titleStyle(context), maxLines: 2, overflow: TextOverflow.ellipsis),
            ),
            if (density == AnimePosterDensity.grid)
              Text(
                subtitle,
                style: Theme.of(context).textTheme.bodyMedium,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              )
            else ...[
              _InfoLine([
                if (subject.metaTags.isNotEmpty) subject.metaTags.first,
                if (subject.totalEpisodes > 0) '${subject.totalEpisodes} 话',
                if (year.isNotEmpty) year,
              ]),
              _InfoLine(subject.tags.where((tag) => tag != subject.metaTags.firstOrNull && tag != year).take(2)),
            ],
          ],
        ],
      ),
    );
    return Semantics(
      button: true,
      excludeSemantics: true,
      selected: selected,
      onTap: onTap,
      onLongPress: onLongPress,
      label: [
        title,
        if (score.isNotEmpty) '$score 分' else if (compact) '暂无评分',
        if (status != AnimeFollowStatus.none || compact) status.label,
        if (rank != null) '第 $rank 名',
        if (progress?.isNotEmpty ?? false) progress!,
      ].join('，'),
      child: compact && onLongPress == null
          ? Tooltip(message: title, child: tile)
          : GestureDetector(onLongPress: onLongPress, child: tile),
    );
  }

  Widget _cover(BuildContext context, String score) {
    final palette = CampusPalette.of(context);
    const radius = ToolboxImageButton.borderRadius;
    const inset = CampusGap.tight;
    return ClipRRect(
      borderRadius: radius,
      child: Stack(
        fit: StackFit.expand,
        alignment: AlignmentDirectional.centerStart,
        children: [
          AnimePosterImage.cover(allowImages ? subject : null),
          PositionedDirectional(
            top: inset,
            start: inset,
            end: inset,
            child: OverflowBar(
              alignment: MainAxisAlignment.spaceBetween,
              overflowSpacing: CampusGap.tight,
              overflowAlignment: OverflowBarAlignment.start,
              children: [
                if (rank != null) _RankBadge(rank!) else _SelectionMark(selected: selected),
                if (status != AnimeFollowStatus.none)
                  DecoratedBox(
                    decoration: BoxDecoration(color: palette.surface, shape: BoxShape.circle),
                    child: SizedBox.square(
                      dimension: 24,
                      child: Center(child: CampusIcon(status.icon, color: status.colorOf(palette), size: 14)),
                    ),
                  ),
              ],
            ),
          ),
          if (rank != null)
            PositionedDirectional(
              end: inset,
              child: _SelectionMark(selected: selected),
            ),
          if (score.isNotEmpty)
            PositionedDirectional(
              bottom: inset,
              start: inset,
              end: inset,
              child: Align(
                alignment: AlignmentDirectional.centerStart,
                child: AnimePosterScore(score: score),
              ),
            ),
          DecoratedBox(
            decoration: BoxDecoration(
              borderRadius: radius,
              border: selected == true
                  ? Border.all(color: palette.accent, width: CampusGap.hairline)
                  : Border.all(color: palette.onSurface.withValues(alpha: .12)),
            ),
          ),
        ],
      ),
    );
  }
}

/// 宽松档固定留两行元信息。只显示放得下的完整字段，单个过长标签才省略。
class _InfoLine extends StatelessWidget {
  const _InfoLine(this.fields);
  final Iterable<String> fields;

  @override
  Widget build(BuildContext context) {
    final style = Theme.of(context).textTheme.bodyMedium!;
    return LayoutBuilder(
      builder: (context, box) {
        var line = '';
        for (final field in fields) {
          final next = line.isEmpty ? field : '$line · $field';
          if (line.isNotEmpty && campusTextWidth(context, next, style: style) > box.maxWidth) break;
          line = next;
        }
        return DefaultTextStyle.merge(
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          child: DotSeparatedText(line, style: style),
        );
      },
    );
  }
}

class _RankBadge extends StatelessWidget {
  const _RankBadge(this.rank);
  final int rank;

  @override
  Widget build(BuildContext context) {
    final palette = CampusPalette.of(context);
    final (background, foreground) = switch (rank) {
      1 => (palette.medalGold, palette.medalGoldForeground),
      2 => (palette.medalSilver, palette.medalSilverForeground),
      3 => (palette.medalBronze, palette.medalBronzeForeground),
      _ => (Colors.black.withValues(alpha: MediaQuery.highContrastOf(context) ? 1 : .74), Colors.white),
    };
    final style = Theme.of(context).textTheme.bodyMedium!
        .copyWith(color: foreground, fontWeight: FontWeight.w700, fontFeatures: const [FontFeature.tabularFigures()]);
    return DecoratedBox(
      decoration: BoxDecoration(color: background, borderRadius: BorderRadius.circular(CampusGap.medium)),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: CampusGap.small),
        child: SizedBox(
          height: 24 + campusLineGrowth(context, style: style),
          child: Center(
            widthFactor: 1,
            child: Text('#$rank', style: style, maxLines: 1, overflow: TextOverflow.ellipsis),
          ),
        ),
      ),
    );
  }
}

class _SelectionMark extends StatelessWidget {
  const _SelectionMark({required this.selected});
  final bool? selected;

  @override
  Widget build(BuildContext context) {
    final palette = CampusPalette.of(context);
    final mark = selected == null
        ? const SizedBox.shrink()
        : DecoratedBox(
            key: ValueKey(selected),
            decoration: BoxDecoration(
              color: selected! ? palette.accent : palette.surface,
              border: Border.all(color: selected! ? palette.accent : palette.outline, width: CampusGap.hairline),
              shape: BoxShape.circle,
            ),
            child: SizedBox.square(
              dimension: 24,
              child: selected!
                  ? Center(child: CampusIcon(CampusIcons.check, size: 16, color: palette.onPrimary))
                  : null,
            ),
          );
    if (!CampusMotion.allowed(context)) return mark;
    return AnimatedSwitcher(
      duration: const Duration(milliseconds: 200),
      transitionBuilder: (child, animation) => ScaleTransition(scale: animation, child: child),
      child: mark,
    );
  }
}

class AnimePosterScore extends StatelessWidget {
  const AnimePosterScore({super.key, required this.score});
  final String score;

  @override
  Widget build(BuildContext context) {
    final style = Theme.of(context).textTheme.bodyMedium!.copyWith(
      color: Colors.white,
      fontWeight: FontWeight.w700,
      fontSize: CampusFontSize.secondary,
      height: 1.2,
      fontFeatures: const [FontFeature.tabularFigures()],
    );
    return DecoratedBox(
      decoration: BoxDecoration(
        color: Colors.black.withValues(alpha: MediaQuery.highContrastOf(context) ? 1 : .74),
        borderRadius: BorderRadius.circular(CampusGap.small),
      ),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: CampusGap.tight, vertical: CampusGap.hairline),
        child: LayoutBuilder(
          builder: (context, box) {
            final width = campusTextWidth(context, score, style: style);
            return Row(
              mainAxisSize: MainAxisSize.min,
              spacing: CampusGap.tight,
              children: [
                if (width + 14 + CampusGap.tight <= box.maxWidth)
                  CampusIcon(CampusIcons.favorite, size: 14, color: CampusPalette.of(context).medalGold),
                Flexible(
                  child: Text(score, maxLines: 1, overflow: TextOverflow.ellipsis, style: style),
                ),
              ],
            );
          },
        ),
      ),
    );
  }
}
