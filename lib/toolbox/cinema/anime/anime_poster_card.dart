import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';

import 'package:superxd/domain/anime_models.dart';
import 'package:superxd/domain/campus_log.dart';
import 'package:superxd/theme/campus_icons.dart';
import 'package:superxd/theme/campus_palette.dart';
import 'package:superxd/theme/campus_tokens.dart';
import 'package:superxd/theme/campus_transitions.dart';
import 'package:superxd/theme/campus_typesetting.dart';
import 'package:superxd/toolbox/cinema/anime/anime_browse_port.dart';
import 'package:superxd/toolbox/cinema/anime/anime_detail_port.dart';
import 'package:superxd/toolbox/cinema/anime/anime_service.dart';
import 'package:superxd/toolbox/toolbox_image.dart';

/// 每个页面或栏只持有一对检查函数，头图和封面仍可共用缓存。图片缓存仅弱引用页面。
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
  late final _owner = WeakReference(this);
  late final _manual = _guard(_owner, true);
  late final _automatic = _guard(_owner, false);
  ModalRoute<Object?>? _route;

  static bool Function() _guard(WeakReference<_AnimePosterScopeState> owner, bool manual) => () {
    final page = owner.target;
    if (page == null || !page.mounted || !page.widget.active || page._route?.isCurrent == false) return false;
    return manual ? page.widget.detail?.browseAllowed == true : page.widget.automatic?.autoBrowseAllowed == true;
  };

  @override
  Widget build(BuildContext context) {
    _route = ModalRoute.of(context);
    return _PosterAccess(
      manual: _manual,
      normal: widget.automatic == null ? _manual : _automatic,
      active: widget.active && (_route?.isCurrent ?? true),
      child: widget.child,
    );
  }
}

class _PosterAccess extends InheritedWidget {
  const _PosterAccess({required this.manual, required this.normal, required this.active, required super.child});
  final bool Function() manual, normal;
  final bool active;
  @override
  bool updateShouldNotify(_PosterAccess oldWidget) =>
      active != oldWidget.active || normal != oldWidget.normal || manual != oldWidget.manual;
}

bool _denyPoster() => false;

ToolboxRemoteImage animePosterProvider(
  BuildContext context, {
  required String url,
  String? fallbackUrl,
  required double width,
  required double height,
  bool manual = false,
}) {
  final ratio = MediaQuery.devicePixelRatioOf(context);
  final access = context.dependOnInheritedWidgetOfExactType<_PosterAccess>();
  return ToolboxRemoteImage(
    url,
    fallbackUrl: fallbackUrl,
    module: 'Anime',
    publicOnly: true,
    canRequest: access == null ? _denyPoster : manual ? access.manual : access.normal,
    targetWidth: (width * ratio).ceil(),
    targetHeight: (height * ratio).ceil(),
  );
}

/// 父级给尺寸和裁剪形状，同一张海报的占位、加载和失败态保持布局不变。
class AnimePosterImage extends StatelessWidget {
  const AnimePosterImage({super.key, required this.url, this.fallbackUrl, this.manual = false});

  factory AnimePosterImage.cover(AnimeSubject? subject, {bool large = false, bool manual = false}) {
    if (subject == null) return const AnimePosterImage(url: '');
    final candidates = {
      if (large) subject.coverLargeUrl else subject.coverMediumUrl,
      if (large) subject.coverMediumUrl else subject.coverLargeUrl,
      subject.coverUrl,
    }..remove('');
    return AnimePosterImage(
      url: candidates.firstOrNull ?? '',
      fallbackUrl: candidates.elementAtOrNull(1),
      manual: manual,
    );
  }

  final String url;
  final String? fallbackUrl;
  final bool manual;

  ToolboxRemoteImage provider(BuildContext context, double width, double height) => animePosterProvider(
    context,
    url: url,
    fallbackUrl: fallbackUrl,
    width: width,
    height: height,
    manual: manual,
  );

  @override
  Widget build(BuildContext context) {
    final palette = CampusPalette.of(context);
    final placeholder = DecoratedBox(
      decoration: BoxDecoration(
        gradient: LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: [palette.surfaceSelected, palette.surface],
        ),
      ),
      child: Center(child: CampusIcon(CampusIcons.cinema, color: palette.onSurfaceVariant)),
    );
    if (url.isEmpty || context.dependOnInheritedWidgetOfExactType<_PosterAccess>()?.active != true) return placeholder;
    return LayoutBuilder(
      builder: (context, box) => Image(
        image: provider(context, box.maxWidth, box.maxHeight),
        fit: BoxFit.cover,
        excludeFromSemantics: true,
        frameBuilder: (_, child, frame, _) => frame == null ? placeholder : child,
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

/// 放在纵向滚动区内，按可用宽度分 3、5、6 列。时间表已查询整周状态时直接复用。
class AnimePosterGrid extends StatelessWidget {
  const AnimePosterGrid({
    super.key,
    required this.service,
    required this.subjects,
    required this.onOpen,
    this.statuses,
    this.allowImages = true,
    this.manualFrom,
  });

  final AnimeService service;
  final List<AnimeSubject> subjects;
  final Map<String, AnimeFollowStatus>? statuses;
  final ValueChanged<AnimeSubject> onOpen;
  final bool allowImages;
  // 主动加载更多只授权新页，不能把首屏的自动加载一同放行。
  final int? manualFrom;

  @override
  Widget build(BuildContext context) {
    final known = statuses;
    if (known != null) return _grid(context, known);
    return AnimeFollowBadges(service: service, subjects: subjects, builder: _grid);
  }

  Widget _grid(BuildContext context, Map<String, AnimeFollowStatus> statuses) {
    final style = Theme.of(context).textTheme.bodyMedium!.copyWith(fontWeight: FontWeight.w600);
    final lines = campusTextHeight(context, '字', style: style).ceilToDouble() * 2;
    return SliverPadding(
      padding: const EdgeInsets.symmetric(horizontal: CampusGap.large),
      sliver: SliverLayoutBuilder(
        builder: (context, box) {
          const gap = CampusGap.medium;
          final columns = switch (box.crossAxisExtent + CampusGap.large * 2) {
            >= 900 => 6,
            >= 600 => 5,
            _ => 3,
          };
          final width = (box.crossAxisExtent - gap * (columns - 1)) / columns;
          return SliverGrid.builder(
            gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
              crossAxisCount: columns,
              mainAxisExtent: width * 1.5 + CampusGap.small + lines,
              mainAxisSpacing: CampusGap.large,
              crossAxisSpacing: gap,
            ),
            itemCount: subjects.length,
            itemBuilder: (context, index) {
              final subject = subjects[index];
              return _Poster(
                key: ValueKey(subject.subjectId),
                subject: subject,
                allowImages: allowImages,
                manual: manualFrom != null && index >= manualFrom!,
                style: style,
                status: statuses[subject.subjectId] ?? AnimeFollowStatus.none,
                onTap: () => onOpen(subject),
              );
            },
          );
        },
      ),
    );
  }
}

class _Poster extends StatelessWidget {
  const _Poster({
    super.key,
    required this.subject,
    required this.allowImages,
    required this.manual,
    required this.style,
    required this.status,
    required this.onTap,
  });

  final AnimeSubject subject;
  final bool allowImages;
  final bool manual;
  final TextStyle style;
  final AnimeFollowStatus status;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final score = subject.ratingScore > 0 ? subject.ratingScore.toStringAsFixed(1) : '';
    final title = subject.displayTitle.isEmpty ? '未命名番剧' : subject.displayTitle;
    final palette = CampusPalette.of(context);
    final followed = status != AnimeFollowStatus.none;
    const inset = CampusGap.tight + CampusGap.hairline;
    const radius = ToolboxImageButton.borderRadius;
    return Semantics(
      button: true,
      excludeSemantics: true,
      onTap: onTap,
      label: [title, if (score.isNotEmpty) '$score 分', if (followed) status.label].join('，'),
      child: ToolboxImageButton(
        onTap: onTap,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          spacing: CampusGap.small,
          children: [
            AspectRatio(
              aspectRatio: 2 / 3,
              child: ClipRRect(
                borderRadius: radius,
                child: Stack(
                  fit: StackFit.expand,
                  children: [
                    AnimePosterImage.cover(allowImages ? subject : null, manual: manual),
                    if (followed)
                      PositionedDirectional(
                        top: inset,
                        end: inset,
                        child: DecoratedBox(
                          decoration: BoxDecoration(color: palette.accent, shape: BoxShape.circle),
                          child: Padding(
                            padding: const EdgeInsets.all(CampusGap.tight),
                            child: CampusIcon(
                              status == AnimeFollowStatus.watching ? CampusIcons.eye : CampusIcons.bookmark,
                              color: palette.onPrimary,
                              size: 16,
                            ),
                          ),
                        ),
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
                        border: Border.all(color: palette.onSurface.withValues(alpha: .12)),
                      ),
                    ),
                  ],
                ),
              ),
            ),
            Expanded(child: Text(title, style: style, maxLines: 2, overflow: TextOverflow.ellipsis)),
          ],
        ),
      ),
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
                  const CampusIcon(CampusIcons.favorite, size: 14, color: Color(0xFFFFD875)),
                Flexible(child: Text(score, maxLines: 1, overflow: TextOverflow.ellipsis, style: style)),
              ],
            );
          },
        ),
      ),
    );
  }
}
