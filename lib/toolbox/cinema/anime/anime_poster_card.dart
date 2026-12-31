import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart' show RenderAbstractViewport;
import 'package:http/http.dart' show RequestAbortedException;

import 'package:superxd/domain/anime_bangumi_routes.dart';
import 'package:superxd/domain/anime_models.dart';
import 'package:superxd/domain/campus_clock.dart';
import 'package:superxd/domain/campus_http.dart' show CampusHttpPrivateAddress;
import 'package:superxd/domain/campus_log.dart';
import 'package:superxd/theme/campus_icons.dart';
import 'package:superxd/theme/campus_motion.dart';
import 'package:superxd/theme/campus_palette.dart';
import 'package:superxd/theme/campus_tokens.dart';
import 'package:superxd/theme/campus_transitions.dart';
import 'package:superxd/theme/campus_typesetting.dart';
import 'package:superxd/theme/dot_separated_text.dart';
import 'package:superxd/toolbox/cinema/anime/anime_bangumi_sheet.dart' show setAnimeCoverRelay;
import 'package:superxd/toolbox/cinema/anime/anime_browse_port.dart';
import 'package:superxd/toolbox/cinema/anime/anime_detail_port.dart';
import 'package:superxd/toolbox/cinema/anime/anime_service.dart' show AnimeService;
import 'package:superxd/toolbox/cinema/anime/anime_shelf.dart' show AnimePosterDensity;
import 'package:superxd/toolbox/toolbox_cover_seal.dart';
import 'package:superxd/toolbox/toolbox_image.dart';

export 'package:superxd/toolbox/cinema/anime/anime_shelf.dart' show AnimePosterDensity;

/// 每个页面或栏只持有一个检查函数，头图和封面共用缓存。图片缓存仅弱引用页面。
class AnimePosterScope extends StatefulWidget {
  const AnimePosterScope({
    super.key, required this.detail, this.automatic, this.browseService, this.active = true, required this.child,
  });

  final AnimeDetailPort? detail;
  final AnimeBrowsePort? automatic;
  /// 只在浏览列表统计整页失败，头像、预览和详情单图不提示。
  final AnimeService? browseService;
  final bool active;
  final Widget child;

  @override
  State<AnimePosterScope> createState() => _AnimePosterScopeState();
}

class _AnimePosterScopeState extends State<AnimePosterScope> {
  late final _owner = WeakReference(this);
  late final _canRequest = _guard(_owner);
  late final _allowTarget = _targetGuard(_owner);
  late final _canSend = _sendGuard(_owner);
  ModalRoute<Object?>? _route;
  final _posters = <_AnimePosterImageState>{};
  bool _scheduled = false;

  AnimePosterRoutePort? get _routes {
    if (widget.detail case final AnimePosterRoutePort port) return port;
    if (widget.automatic case final AnimePosterRoutePort port) return port;
    return null;
  }
  AnimeSettings get _settings => _routes?.currentSettings ?? widget.browseService?.settings ?? const AnimeSettings();

  static bool Function() _guard(WeakReference<_AnimePosterScopeState> owner) => () {
    final page = owner.target;
    if (page == null || !page.mounted || !page.widget.active || page._route?.isCurrent == false) return false;
    return page.widget.detail?.browseAllowed ?? page.widget.automatic?.autoBrowseAllowed ?? false;
  };

  static bool Function(Uri) _sendGuard(WeakReference<_AnimePosterScopeState> owner) => (target) {
    final page = owner.target;
    return page != null && page.mounted && (page._routes?.canSendCover(target) ?? true);
  };

  static bool Function(Uri) _targetGuard(WeakReference<_AnimePosterScopeState> owner) => (target) {
    final page = owner.target;
    return page != null && page.mounted && allowAnimePoster(target, page._settings);
  };

  bool get _canOffer => mounted && _canRequest() && widget.browseService?.coverRelayPrompted == false &&
      _settings.bangumiHostMode != AnimeBangumiHostMode.official && !_settings.allowCoverRelay;

  // Sliver 预取区域和保留状态但隐藏的分栏不计入当前页。
  static bool _visible(RenderObject? box, Rect screen) {
    if (box is! RenderBox || !box.attached || !box.hasSize || box.size.isEmpty) return false;
    RenderObject child = box;
    for (var parent = child.parent; parent != null; parent = child.parent) {
      if (!parent.paintsChild(child)) return false;
      if (parent is RenderAbstractViewport &&
          !parent.paintBounds.overlaps(box.localToGlobal(Offset.zero, ancestor: parent) & box.size)) {
        return false;
      }
      child = parent;
    }
    return screen.overlaps(box.localToGlobal(Offset.zero) & box.size);
  }

  bool _allFailed() {
    final screen = Offset.zero & MediaQuery.sizeOf(context);
    final epoch = _routes?.coverCancel;
    var canRelay = false;
    for (final poster in _posters) {
      if (!_visible(poster.context.findRenderObject(), screen)) continue;
      // 加载中、命中缓存和成功显示都阻止提示。
      if (poster._provider?.cancel != epoch || poster._loaded != false) return false;
      canRelay |= poster._relayCandidate;
    }
    return canRelay;
  }

  // [人工决策-2026-12-30 17:33:36] 可见页的原生封面全都失败才提示。本次进入动漫只提示一次，仍须确认后才开启。
  void _checkFailures() {
    if (_scheduled || !_posters.any((p) => p._loaded == false) || !_canOffer) return;
    _scheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _scheduled = false;
      if (!_canOffer || WidgetsBinding.instance.lifecycleState != AppLifecycleState.resumed || !_allFailed()) return;
      final service = widget.browseService!;
      final generation = service.dataGeneration;
      service.coverRelayPrompted = true;
      showCampusToast(context, '封面图床连不上', action: '开启中继', onAction: () async {
        if (!_canRequest() || generation != service.dataGeneration || _settings.allowCoverRelay ||
            _settings.bangumiHostMode == AnimeBangumiHostMode.official) {
          return;
        }
        final saved = await setAnimeCoverRelay(context, service, true, prompt: true);
        if (!mounted || !_canRequest() || generation != service.dataGeneration) return;
        if (!saved) {
          showCampusToast(context, '保存中继设置失败');
        } else if (_settings.allowCoverRelay) {
          setState(() {});
        }
      });
    });
  }

  @override
  Widget build(BuildContext context) {
    _route = ModalRoute.of(context);
    final settings = _settings;
    final active = _canRequest();
    return _PosterAccess(
      scope: this,
      active: active,
      configuration: (settings.bangumiHostMode, settings.allowCoverRelay, settings.bangumiPinnedCoverCandidate,
          active ? _routes?.coverCancel : null),
      child: NotificationListener<ScrollEndNotification>(
        onNotification: (_) {
          _checkFailures();
          return false;
        },
        child: widget.child,
      ),
    );
  }
}

class _PosterAccess extends InheritedWidget {
  const _PosterAccess({required this.scope, required this.active, required this.configuration, required super.child});

  final _AnimePosterScopeState scope;
  final bool active;
  final Record configuration;

  @override
  bool updateShouldNotify(_PosterAccess oldWidget) =>
      active != oldWidget.active || scope != oldWidget.scope || configuration != oldWidget.configuration;
}

bool _denyPoster() => false;

// [人工决策-2026-12-30 14:20:13] 取代原自动图床回退。未单独同意前，只走原生图片，备选和每跳均复核。
bool _nativePoster(Uri target) => allowAnimePoster(target, const AnimeSettings());

// 中继只能直接交付图片；原生候选的跳转仍由 allowTarget 按当前权限逐跳复核。
bool _posterRedirect(Uri from, Uri to) => from.host != 'wsrv.nl' && to.host != 'wsrv.nl';

ToolboxRemoteImage animePosterProvider(
  BuildContext context, {
  required String url,
  String? fallbackUrl,
  required double width,
  required double height,
}) {
  final ratio = MediaQuery.devicePixelRatioOf(context);
  final access = context.dependOnInheritedWidgetOfExactType<_PosterAccess>();
  final scope = access?.scope;
  final settings = scope?._settings ?? const AnimeSettings();
  final routes = access?.active == true ? scope?._routes : null;
  final native = <String>[], relay = <String>{};
  for (final raw in {url, ?fallbackUrl}) {
    if (raw.length > 8192) continue;
    final uri = Uri.tryParse(raw);
    if (uri == null || !allowAnimePoster(uri, settings)) continue;
    if (uri.host == 'wsrv.nl') {
      relay.add(raw);
    } else {
      if (settings.bangumiPinnedCoverCandidate == BangumiCandidate.lain && uri.authority == 'lain.bgm.tv' &&
          native.isNotEmpty && Uri.parse(native.first).authority != 'lain.bgm.tv') {
        native.insert(0, raw);
      } else {
        native.add(raw);
      }
      if (settings.allowCoverRelay) {
        final mirror = animeCoverRelayUri(uri);
        if (mirror != null) relay.add(mirror.toString());
      }
    }
  }
  final relayFirst = relay.isNotEmpty && (routes?.relayFirst ??
      settings.bangumiPinnedCoverCandidate == BangumiCandidate.wsrv);
  final useRelay = relayFirst || native.isEmpty;
  final first = useRelay ? relay : native;
  return ToolboxRemoteImage(
    first.firstOrNull ?? '',
    fallbackUrl: first.elementAtOrNull(1),
    fallbackUrls: List.unmodifiable(useRelay ? native : relay),
    allowTarget: scope?._allowTarget ?? _nativePoster,
    allowRedirect: _posterRedirect,
    canSend: scope?._canSend,
    shareTransportBudget: true,
    module: 'Anime',
    publicOnly: true,
    canRequest: scope?._canRequest ?? _denyPoster,
    cancel: routes?.coverCancel,
    onNetwork: routes?.onCoverNetwork,
    targetWidth: (width * ratio).ceil(),
    targetHeight: (height * ratio).ceil(),
  );
}

/// 父级给尺寸和裁剪形状，同一张海报的占位、加载和失败态保持布局不变。
class AnimePosterImage extends StatefulWidget {
  const AnimePosterImage({
    super.key,
    required this.url,
    this.fallbackUrl,
    this.title = '',
    this.placeholderIcon,
    this.fullTitle = false,
    this.padding = EdgeInsets.zero,
  });

  factory AnimePosterImage.cover(
    AnimeSubject? subject, {
    bool large = false,
    bool allowImages = true,
    bool fullTitle = false,
    EdgeInsets padding = EdgeInsets.zero,
  }) {
    // 授权只决定能否提供候选地址。片名始终留给占位图，禁图时也能认出番剧。
    final candidates = <String>{
      if (subject != null && allowImages) ...[
        if (large) subject.coverLargeUrl else subject.coverMediumUrl,
        if (large) subject.coverMediumUrl else subject.coverLargeUrl,
        subject.coverUrl,
      ],
    }..remove('');
    return AnimePosterImage(
      url: candidates.firstOrNull ?? '',
      fallbackUrl: candidates.elementAtOrNull(1),
      title: subject?.displayTitle ?? '',
      fullTitle: fullTitle,
      padding: padding,
    );
  }

  final String url;
  final String? fallbackUrl;
  final String title;
  final bool fullTitle;
  final EdgeInsets padding;
  /// 头像与截图沿用各自的图标，无需绘制片名。
  final IconData? placeholderIcon;

  ToolboxRemoteImage provider(BuildContext context, double width, double height) =>
      animePosterProvider(context, url: url, fallbackUrl: fallbackUrl, width: width, height: height);

  @override
  State<AnimePosterImage> createState() => _AnimePosterImageState();
}

class _AnimePosterImageState extends State<AnimePosterImage> {
  _AnimePosterScopeState? _page;
  ToolboxRemoteImage? _provider;
  bool? _loaded;
  bool _relayCandidate = false;

  void _register(_AnimePosterScopeState? page) {
    if (page == _page) return;
    _page?._posters.remove(this);
    _loaded = null;
    _page = page;
    page?._posters.add(this);
  }

  @override
  void dispose() {
    _register(null);
    super.dispose();
  }

  Widget _fade(BuildContext context, Widget background, Widget child) {
    if (!CampusMotion.allowed(context)) return child;
    return TweenAnimationBuilder<double>(
      key: ValueKey(('poster', widget.title)),
      duration: const Duration(milliseconds: 160),
      tween: Tween(begin: 0, end: 1),
      builder: (context, opacity, image) => opacity == 1
          ? image!
          : Stack(
              fit: StackFit.expand,
              children: [background, Opacity(opacity: opacity, child: image)],
            ),
      child: child,
    );
  }

  Widget _fallback(BuildContext context, Widget background) {
    if (widget.placeholderIcon != null) return background;
    final title = widget.title;
    if (!widget.fullTitle || title.trim().isEmpty) {
      return _fade(context, background, ToolboxCoverSeal(
        title: title, fallbackGlyph: '番', largeMinWidth: 80, padding: widget.padding,
      ));
    }
    final palette = CampusPalette.of(context);
    final style = Theme.of(context).textTheme.bodyMedium!.copyWith(
      color: palette.onSurface, fontWeight: FontWeight.w600, fontSize: CampusFontSize.secondary, height: 1.25,
    );
    return _fade(context, background, DecoratedBox(
      decoration: ToolboxCoverSeal.decoration(palette, title),
      child: Padding(
        padding: widget.padding,
        child: LayoutBuilder(builder: (context, bounds) {
          final height = campusTextHeight(context, '字', style: style);
          return Center(
            child: AnimeBalancedTitle(
              title,
              style: style,
              textAlign: TextAlign.center,
              maxLines: (bounds.maxHeight / height).floor().clamp(1, 3),
            ),
          );
        }),
      ),
    ));
  }

  @override
  Widget build(BuildContext context) {
    final palette = CampusPalette.of(context);
    final icon = widget.placeholderIcon;
    final placeholder = icon == null
        ? DecoratedBox(decoration: ToolboxCoverSeal.decoration(palette, widget.title))
        : ColoredBox(
            color: palette.surfaceSelected,
            child: Center(child: CampusIcon(icon, size: 24, color: palette.onSurfaceVariant)),
          );
    final access = context.dependOnInheritedWidgetOfExactType<_PosterAccess>();
    if (widget.url.isEmpty || access == null || !access.active || !TickerMode.valuesOf(context).enabled) {
      _register(null);
      _provider = null;
      _loaded = null;
      // 路由暂时隐藏时仍可能再次收到原图，不能闪出字层或参与失败统计。
      if (widget.url.isNotEmpty && access != null && (!access.scope.widget.active ||
          access.scope._route?.isCurrent == false || !TickerMode.valuesOf(context).enabled)) {
        return placeholder;
      }
      return _fallback(context, placeholder);
    }
    final scope = access.scope;
    return LayoutBuilder(builder: (context, box) {
      final provider = widget.provider(context, box.maxWidth, box.maxHeight);
      if (_provider != provider) {
        _provider = provider;
        _loaded = null;
      }
      final urls = [provider.url, ?provider.fallbackUrl];
      final native = icon == null && scope._canOffer && urls.any((raw) => Uri.tryParse(raw)?.authority == 'lain.bgm.tv');
      _relayCandidate = native && urls.any((raw) => animeCoverRelayUri(Uri.parse(raw)) != null);
      _register(native ? scope : null);
      if (provider.url.isEmpty) return _fallback(context, placeholder);
      return Image(
        key: ValueKey(provider),
        image: provider,
        fit: BoxFit.cover,
        excludeFromSemantics: true,
        frameBuilder: (context, child, frame, synchronous) {
          if (frame == null) return placeholder;
          _loaded = true;
          return synchronous ? child : _fade(context, placeholder, child);
        },
        errorBuilder: (context, error, _) {
          if (_provider != provider || error is RequestAbortedException) return placeholder;
          if (error is! CampusHttpPrivateAddress && scope._canRequest()) {
            _loaded ??= false;
            _page?._checkFailures();
          }
          return _fallback(context, placeholder);
        },
      );
    });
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
      _revision = -1;
    }
    _read();
  }

  @override
  void dispose() {
    widget.service.removeListener(_changed);
    super.dispose();
  }

  void _changed() {
    if (widget.service.followRevision != _revision) setState(_read);
  }

  void _read() {
    final ids = {for (final subject in widget.subjects) subject.subjectId};
    final revision = widget.service.followRevision;
    if (revision == _revision && setEquals(ids, _ids)) return;
    // 追番变更后先撤下旧结果。未知和已确认未追不可混用，特别是历史菜单的加入入口。
    if (revision != _revision) _statuses.clear();
    _revision = revision;
    _ids = ids;
    _statuses.removeWhere((id, _) => !ids.contains(id));
    final missing = ids.difference(_statuses.keys.toSet());
    final ticket = ++_ticket;
    if (missing.isNotEmpty) unawaited(_load(missing, ticket));
  }

  Future<void> _load(Set<String> ids, int ticket) async {
    try {
      final generation = widget.service.dataGeneration;
      final statuses = await widget.service.followStatuses(ids);
      if (!mounted || ticket != _ticket || generation != widget.service.dataGeneration) return;
      setState(() {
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
    AnimeFollowStatus.watching => palette.navAccent,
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
    this.subtitleOf,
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
  /// 返回 null 沿用年份；空串表示此栏没有可用的副行。
  final String? Function(AnimeSubject)? subtitleOf;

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
            subtitle: density == AnimePosterDensity.cover ? null : subtitleOf?.call(subject),
            onTap: () => tap?.call(subject),
            onLongPress: onLongPress == null ? null : () => onLongPress!(subject),
          );
        },
      ),
    ),
  );
}

/// 放进目标行数内且会折行时用 [BalancedText] 避免末行孤字，放不下时维持原行数省略不增高卡片。
class AnimeBalancedTitle extends StatelessWidget {
  const AnimeBalancedTitle(
    this.text, {
    super.key,
    this.style,
    this.maxLines = 2,
    this.textAlign,
  });

  final String text;
  final TextStyle? style;
  final int maxLines;
  final TextAlign? textAlign;

  @override
  Widget build(BuildContext context) {
    final defaults = DefaultTextStyle.of(context);
    var effective = defaults.style.merge(style);
    if (MediaQuery.boldTextOf(context)) effective = effective.merge(const TextStyle(fontWeight: FontWeight.bold));
    final direction = Directionality.of(context);
    final locale = Localizations.maybeLocaleOf(context);
    final scaler = MediaQuery.textScalerOf(context);
    return LayoutBuilder(
      builder: (context, bounds) {
        if (maxLines > 1 && bounds.maxWidth.isFinite && bounds.maxWidth > 0) {
          final probe = TextPainter(
            text: TextSpan(text: text, style: effective),
            textDirection: direction,
            textAlign: textAlign ?? TextAlign.start,
            textScaler: scaler,
            locale: locale,
            maxLines: maxLines,
          )..layout(maxWidth: bounds.maxWidth);
          final fits = !probe.didExceedMaxLines && probe.computeLineMetrics().length > 1;
          probe.dispose();
          if (fits) {
            return BalancedText(
              text,
              style: style,
              textAlign: textAlign,
              expandWhenWrapped: textAlign != TextAlign.center,
            );
          }
        }
        return Text(
          text,
          style: style,
          textAlign: textAlign,
          maxLines: maxLines,
          overflow: TextOverflow.ellipsis,
        );
      },
    );
  }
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
    required this.subtitle,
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
  final String? subtitle;
  final VoidCallback onTap;
  final VoidCallback? onLongPress;

  @override
  Widget build(BuildContext context) {
    final score = subject.ratingScore.isFinite && subject.ratingScore > 0 ? subject.ratingScore.toStringAsFixed(1) : '';
    final title = subject.displayTitle.isEmpty ? '未命名番剧' : subject.displayTitle;
    final compact = density == AnimePosterDensity.cover;
    final year = compact || subject.airDate == null ? '' : campusInstant(subject.airDate).year.toString();
    final caption = (progress?.isNotEmpty ?? false) ? progress! : subtitle ?? year;
    final tile = ToolboxImageButton(
      onTap: onTap,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          AspectRatio(aspectRatio: 2 / 3, child: _cover(context, score)),
          if (!compact) ...[
            const SizedBox(height: CampusGap.small),
            Expanded(
              child: AnimeBalancedTitle(title, style: density._titleStyle(context), maxLines: 2),
            ),
            if (density == AnimePosterDensity.grid)
              Text(
                caption,
                style: Theme.of(context).textTheme.bodyMedium,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              )
            else ...[
              _InfoLine([
                if (subtitle != null && caption.isNotEmpty) caption,
                if (subject.metaTags.isNotEmpty) subject.metaTags.first,
                if (subject.totalEpisodes > 0) '${subject.totalEpisodes} 话',
                if (subtitle == null && year.isNotEmpty) year,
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
    final ranked = rank != null;
    final hasStatus = status != AnimeFollowStatus.none;
    final selectAtBottom = ranked && selected != null;
    final top = ranked ? _RankBadge.heightOf(context) : (hasStatus || selected != null ? 24.0 : 0.0);
    final bottom = score.isEmpty ? 0.0 : AnimePosterScore.heightOf(context);
    return ClipRRect(
      borderRadius: radius,
      child: Stack(
        fit: StackFit.expand,
        alignment: AlignmentDirectional.centerStart,
        children: [
          AnimePosterImage.cover(
            subject,
            allowImages: allowImages,
            fullTitle: density == AnimePosterDensity.cover,
            padding: EdgeInsets.fromLTRB(
              inset, top + inset, inset,
              selectAtBottom && bottom < 24 ? 24 + inset : bottom + inset,
            ),
          ),
          PositionedDirectional(
            top: inset,
            start: inset,
            end: inset,
            child: Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                if (ranked) Flexible(child: _RankBadge(rank!)) else _SelectionMark(selected: selected),
                if (hasStatus)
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
          if (score.isNotEmpty || selectAtBottom)
            PositionedDirectional(
              bottom: inset,
              start: inset,
              end: inset,
              child: Row(
                spacing: CampusGap.tight,
                children: [
                  Expanded(
                    child: Align(
                      alignment: AlignmentDirectional.centerStart,
                      child: score.isEmpty ? null : AnimePosterScore(score: score),
                    ),
                  ),
                  if (selectAtBottom) _SelectionMark(selected: selected),
                ],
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

  static double heightOf(BuildContext context) => 24 + campusLineGrowth(
    context, style: Theme.of(context).textTheme.bodyMedium!.copyWith(fontWeight: FontWeight.w700),
  );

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
          height: heightOf(context),
          child: Center(
            widthFactor: 1,
            child: FittedBox(fit: BoxFit.scaleDown, child: Text('#$rank', style: style, maxLines: 1)),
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
              color: selected! ? palette.accent : Colors.black.withAlpha((255 * .55).ceil()),
              border: selected! ? null : Border.all(color: Colors.white, width: 1.5),
              shape: BoxShape.circle,
            ),
            child: SizedBox.square(
              dimension: 24,
              child: selected!
                  ? Center(child: CampusIcon(CampusIcons.check, size: 16, color: Colors.white))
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

  static TextStyle _style(BuildContext context) => Theme.of(context).textTheme.bodyMedium!.copyWith(
    color: Colors.white,
    fontWeight: FontWeight.w700,
    fontSize: CampusFontSize.secondary,
    height: 1.2,
    fontFeatures: const [FontFeature.tabularFigures()],
  );

  static double heightOf(BuildContext context) =>
      campusTextHeight(context, '0.0', style: _style(context)) + 2 * CampusGap.hairline;

  @override
  Widget build(BuildContext context) {
    final style = _style(context);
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
                  child: FittedBox(fit: BoxFit.scaleDown, child: Text(score, maxLines: 1, style: style)),
                ),
              ],
            );
          },
        ),
      ),
    );
  }
}
