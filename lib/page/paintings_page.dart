import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'package:superxd/domain/campus_platform.dart';
import 'package:superxd/domain/campus_log.dart';
import 'package:superxd/domain/limited_splash.dart';
import 'package:superxd/domain/painting.dart';
import 'package:superxd/page/dynamic_splash.dart';
import 'package:superxd/theme/campus_glass_button.dart';
import 'package:superxd/theme/campus_glass_controls.dart';
import 'package:superxd/theme/campus_glass_material.dart';
import 'package:superxd/theme/campus_icons.dart';
import 'package:superxd/theme/campus_loading.dart';
import 'package:superxd/theme/campus_motion.dart';
import 'package:superxd/theme/campus_palette.dart';
import 'package:superxd/theme/campus_surface.dart';
import 'package:superxd/theme/campus_tokens.dart';
import 'package:superxd/theme/campus_transitions.dart';
import 'package:superxd/theme/dot_separated_text.dart';
import 'package:superxd/theme/glass_panel.dart';
import 'package:superxd/theme/scroll_edge_fade.dart';

// 关于页「开屏画作」（人工决策见 painting_splash.dart）：全部画作按用户排的顺序列出，这次开屏的那幅、不在开屏播的标出来；顶栏「播放顺序」进排序页
// （人工决策见 domain/painting.dart 的 11-16 那条）；每幅可把原图存进相册，
// 按钮原地转圈、存好原地变成「已保存」；点画作从卡片里原地放大成全屏（同快递身份码的全屏出示），可双指缩放，点一下或返回原路缩回。
class PaintingsPage extends StatefulWidget {
  const PaintingsPage({super.key, required this.gallery});
  final PaintingGallery gallery;

  @override
  State<PaintingsPage> createState() => _PaintingsPageState();
}

// 保存状态：列表与全屏页共用，哪边点的另一边都跟着变。
class _SaveState extends ChangeNotifier {
  _SaveState(this.gallery);
  final PaintingGallery gallery;
  final saving = <String>{};
  final saved = <String>{};

  // 存好返回空，没存上返回要提示的原因。
  Future<String?> save(Painting painting) async {
    if (saving.contains(painting.id) || saved.contains(painting.id)) return null;
    saving.add(painting.id);
    notifyListeners();
    final ok = await gallery.save(painting);
    saving.remove(painting.id);
    if (ok) saved.add(painting.id);
    notifyListeners();
    if (!ok) return '保存失败，请重试';
    unawaited(HapticFeedback.lightImpact());
    return null;
  }
}

class _PaintingsPageState extends State<PaintingsPage> {
  late final _state = _SaveState(widget.gallery);
  final _frames = <String, GlobalKey>{};
  // 正在全屏看的那幅：卡片里那张隐藏、位置保留，飞行时只看得到一张。
  String? _zoomed;

  @override
  void dispose() {
    _state.dispose();
    super.dispose();
  }

  Future<void> _save(BuildContext context, Painting painting) async {
    final failure = await _state.save(painting);
    if (failure != null && context.mounted) showCampusToast(context, failure);
  }

  Future<void> _zoom(Painting painting) async {
    final box = _frames[painting.id]?.currentContext?.findRenderObject();
    if (_zoomed != null || box is! RenderBox || !box.hasSize) return;
    final route = _PaintingZoomRoute(
      painting: painting,
      source: _frames[painting.id]!,
      origin: box.localToGlobal(Offset.zero) & box.size,
      state: _state,
      onSave: _save,
      instant: MediaQuery.disableAnimationsOf(context),
    );
    setState(() => _zoomed = painting.id);
    final popped = Navigator.of(context).push(route);
    // 缩回动画结束的同一帧卡片里那张重新露出来（等路由销毁再换要晚一帧，中间会空一下）。
    late final AnimationStatusListener landed;
    landed = (status) {
      if (!status.isDismissed) return;
      route.animation!.removeStatusListener(landed);
      if (mounted) setState(() => _zoomed = null);
    };
    route.animation!.addStatusListener(landed);
    await popped;
  }

  Future<void> _replayLimited(LimitedSplash splash) async {
    await Navigator.of(context).push(DynamicSplashReplayRoute(splash: splash));
  }

  Future<void> _toggleLimited(bool enabled) async {
    try {
      await widget.gallery.setLimitedSplashEnabled(enabled);
      if (mounted) setState(() {});
    } catch (error, stack) {
      campusLog('[Painting] action=limited_splash errorType=${error.runtimeType}\n$stack');
      if (mounted) showCampusToast(context, '保存失败，请重试');
    }
  }

  @override
  Widget build(BuildContext context) {
    final palette = CampusPalette.of(context);
    final secondary = TextStyle(fontSize: 14, color: palette.onSurfaceVariant);
    final current = widget.gallery.current?.id;
    final now = debugLimitedSplashNowOverride ?? DateTime.now();
    final limited = activeLimitedSplash(now);
    return Scaffold(
      appBar: AppBar(
        leading: IconButton(tooltip: '返回', onPressed: () => Navigator.pop(context), icon: const CampusIcon(CampusIcons.back)),
        title: const Text('开屏画作'),
        actions: [
          if (widget.gallery.paintings.length > 1) Padding(
            padding: const EdgeInsets.only(right: 12),
            child: CampusGlassCircleButton(label: '播放顺序', size: 44, icon: const CampusIcon(CampusIcons.arrange), onPressed: () async {
              await Navigator.of(context).push(CampusPageRoute<void>(builder: (context) => PaintingOrderPage(gallery: widget.gallery)));
              if (mounted) setState(() {});
            }),
          ),
        ],
      ),
      body: CampusScrollFade(child: SafeArea(bottom: false, child: Center(child: ConstrainedBox(constraints: const BoxConstraints(maxWidth: 760), child: ListenableBuilder(
        listenable: _state,
        builder: (context, _) => ListView(
          padding: campusScrollPadding(context, const EdgeInsets.all(16)),
          children: [
            if (limited != null)
              CampusSurface(
                margin: const EdgeInsets.only(bottom: CampusGap.large),
                padding: EdgeInsets.zero,
                child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                  Semantics(
                    button: true,
                    label: '重温限时开屏《${limited.title}》',
                    child: GestureDetector(
                      onTap: () => _replayLimited(limited),
                      child: AspectRatio(
                        // 着色器开屏的底片近方形，卡片裁成 4:3，星团留在正中。
                        aspectRatio: limited.mode == LimitedSplashMode.shader ? 4 / 3 : limited.aspect,
                        child: Stack(fit: StackFit.expand, children: [
                          LayoutBuilder(
                            builder: (context, constraints) => Image.asset(
                              limited.posterAsset,
                              fit: BoxFit.cover,
                              cacheWidth: math.min(limited.width, (constraints.maxWidth * MediaQuery.devicePixelRatioOf(context)).round()),
                              filterQuality: FilterQuality.medium,
                              excludeFromSemantics: true,
                            ),
                          ),
                          Positioned(
                            top: CampusGap.medium,
                            left: CampusGap.medium,
                            child: DecoratedBox(
                              decoration: BoxDecoration(
                                color: const Color(0xFF141A22).withValues(alpha: .68),
                                borderRadius: BorderRadius.circular(999),
                                border: Border.all(color: Colors.white.withValues(alpha: .22)),
                              ),
                              child: Padding(
                                padding: const EdgeInsets.symmetric(horizontal: CampusGap.medium, vertical: CampusGap.small),
                                child: Text(
                                  '限时 ${limited.totalDays} 天 · 剩余 ${limited.remainingDaysAt(now)} 天',
                                  maxLines: 1,
                                  style: const TextStyle(color: Colors.white, fontSize: CampusFontSize.secondary, fontWeight: FontWeight.w600),
                                ),
                              ),
                            ),
                          ),
                          Center(
                            child: DecoratedBox(
                              decoration: BoxDecoration(
                                color: const Color(0xFF141A22).withValues(alpha: .54),
                                shape: BoxShape.circle,
                                border: Border.all(color: Colors.white.withValues(alpha: .36)),
                              ),
                              child: const Padding(
                                padding: EdgeInsets.all(CampusGap.medium),
                                child: CampusIcon(CampusIcons.resume, color: Colors.white),
                              ),
                            ),
                          ),
                        ]),
                      ),
                    ),
                  ),
                  Padding(
                    padding: const EdgeInsets.fromLTRB(CampusGap.large, CampusGap.medium, CampusGap.medium, CampusGap.medium),
                    child: Row(children: [
                      Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                        Text('《${limited.title}》', style: TextStyle(fontSize: CampusFontSize.body, fontWeight: FontWeight.w600, color: palette.onSurface)),
                        const SizedBox(height: CampusGap.hairline),
                        DotSeparatedText(
                          [
                            limited.note,
                            if (current == null && widget.gallery.limitedSplashEnabled) '这次开屏',
                            if (!widget.gallery.limitedSplashEnabled) '不在开屏播放',
                            '剩余 ${limited.remainingDaysAt(now)} 天',
                          ].join(' · '),
                          style: secondary,
                        ),
                        if (limited.credit.isNotEmpty) DotSeparatedText(limited.credit, style: secondary),
                      ])),
                      OutlinedButton.icon(
                        onPressed: () => _replayLimited(limited),
                        icon: const CampusIcon(CampusIcons.resume),
                        label: const Text('重温'),
                      ),
                    ]),
                  ),
                  Divider(height: 1, indent: CampusGap.large, endIndent: CampusGap.large, color: palette.outline.withValues(alpha: .35)),
                  CampusSwitchTile(
                    title: const Text('冷启动时播放'),
                    subtitle: Text(
                      widget.gallery.limitedSplashEnabled ? '档期内优先展示，关闭后恢复下方画作轮换' : '已关闭，冷启动按下方静态画作轮换',
                      style: secondary,
                    ),
                    value: widget.gallery.limitedSplashEnabled,
                    onChanged: _toggleLimited,
                  ),
                ]),
              ),
            for (final painting in widget.gallery.arranged)
              CampusSurface(
                margin: const EdgeInsets.only(bottom: 16),
                padding: EdgeInsets.zero,
                child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                  Semantics(
                    button: true,
                    label: '全屏看《${painting.title}》',
                    child: GestureDetector(
                      onTap: () => _zoom(painting),
                      child: AspectRatio(
                        aspectRatio: painting.aspect,
                        child: Visibility.maintain(
                          visible: _zoomed != painting.id,
                          child: LayoutBuilder(
                            key: _frames.putIfAbsent(painting.id, GlobalKey.new),
                            builder: (context, constraints) => Image.asset(
                              painting.asset,
                              fit: BoxFit.cover,
                              cacheWidth: math.min(painting.width, (constraints.maxWidth * MediaQuery.devicePixelRatioOf(context)).round()),
                              filterQuality: FilterQuality.medium,
                              excludeFromSemantics: true,
                            ),
                          ),
                        ),
                      ),
                    ),
                  ),
                  Padding(
                    padding: const EdgeInsets.fromLTRB(16, 12, 12, 12),
                    child: Row(children: [
                      Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                        Text('《${painting.title}》', style: TextStyle(fontSize: 16, fontWeight: FontWeight.w600, color: palette.onSurface)),
                        const SizedBox(height: 2),
                        // 说明与「这次开屏」按项换行，不在窄处折出孤字。
                        DotSeparatedText([painting.note, if (painting.id == current) '这次开屏', if (!widget.gallery.plays(painting)) '不在开屏播放'].join(' · '), style: secondary),
                      ])),
                      _SaveButton(painting: painting, state: _state, onSave: () => _save(context, painting)),
                    ]),
                  ),
                ]),
              ),
          ],
        ),
      ))))),
    );
  }
}

// 播放顺序：按住右侧把手拖动排顺序，勾上的开屏时按这个顺序轮换（至少留一幅）；点了就存。
class PaintingOrderPage extends StatefulWidget {
  const PaintingOrderPage({super.key, required this.gallery});
  final PaintingGallery gallery;

  @override
  State<PaintingOrderPage> createState() => _PaintingOrderPageState();
}

class _PaintingOrderPageState extends State<PaintingOrderPage> {
  late final _order = [...widget.gallery.arranged];
  late final _muted = {for (final painting in _order) if (!widget.gallery.plays(painting)) painting.id};

  Future<void> _save() async {
    try {
      await widget.gallery.arrange([for (final painting in _order) painting.id], {..._muted});
    } catch (error, stack) {
      campusLog('[Painting] action=arrange errorType=${error.runtimeType}\n$stack');
      if (mounted) showCampusToast(context, '保存失败，请重试');
    }
  }

  void _toggle(Painting painting) {
    final playing = !_muted.contains(painting.id);
    if (playing && _order.where((other) => !_muted.contains(other.id)).length == 1) {
      showCampusToast(context, '至少留一幅在开屏播放');
      return;
    }
    setState(() => playing ? _muted.add(painting.id) : _muted.remove(painting.id));
    unawaited(_save());
  }

  Future<void> _toggleLimited(bool enabled) async {
    try {
      await widget.gallery.setLimitedSplashEnabled(enabled);
      if (mounted) setState(() {});
    } catch (error, stack) {
      campusLog('[Painting] action=limited_splash errorType=${error.runtimeType}\n$stack');
      if (mounted) showCampusToast(context, '保存失败，请重试');
    }
  }

  @override
  Widget build(BuildContext context) {
    final palette = CampusPalette.of(context);
    final limited = activeLimitedSplash();
    return Scaffold(
      appBar: AppBar(
        leading: IconButton(tooltip: '返回', onPressed: () => Navigator.pop(context), icon: const CampusIcon(CampusIcons.back)),
        title: const Text('播放顺序'),
      ),
      body: CampusScrollFade(child: SafeArea(bottom: false, child: Center(child: ConstrainedBox(constraints: const BoxConstraints(maxWidth: 760), child: Column(
        children: [
          if (limited != null)
            Padding(
              padding: const EdgeInsets.fromLTRB(CampusGap.large, CampusGap.large, CampusGap.large, 0),
              child: CampusSurface(
                padding: EdgeInsets.zero,
                child: CampusSwitchTile(
                  title: Text('《${limited.title}》'),
                  subtitle: DotSeparatedText(
                    '限时 ${limited.totalDays} 天动态开屏 · ${widget.gallery.limitedSplashEnabled ? '优先于下方轮换' : '已关闭'}',
                    style: TextStyle(fontSize: CampusFontSize.secondary, color: palette.onSurfaceVariant),
                  ),
                  value: widget.gallery.limitedSplashEnabled,
                  onChanged: _toggleLimited,
                ),
              ),
            ),
          Expanded(
            child: ReorderableListView.builder(
              buildDefaultDragHandles: false,
              padding: campusScrollPadding(context, const EdgeInsets.all(16)),
              // 拖起的卡片保持圆角，投影只画在卡片本身（让出下边距），同学习通账号排序。
              proxyDecorator: (child, index, animation) => Stack(children: [
                Positioned.fill(bottom: 8, child: FadeTransition(
                  opacity: animation,
                  child: DecoratedBox(decoration: BoxDecoration(borderRadius: BorderRadius.circular(24), boxShadow: campusFloatingShadow)),
                )),
                child,
              ]),
              itemCount: _order.length,
        onReorderItem: (oldIndex, newIndex) {
          setState(() => _order.insert(newIndex, _order.removeAt(oldIndex)));
          unawaited(_save());
        },
        itemBuilder: (context, index) {
          final painting = _order[index];
          final playing = !_muted.contains(painting.id);
          return Padding(
            key: ValueKey(painting.id),
            padding: const EdgeInsets.only(bottom: 8),
            child: CampusSurface(
              padding: const EdgeInsets.fromLTRB(4, 8, 4, 8),
              onTap: () => _toggle(painting),
              child: Row(children: [
                Semantics(
                  label: '开屏时播放《${painting.title}》',
                  child: Checkbox(value: playing, onChanged: (_) => _toggle(painting)),
                ),
                ClipRRect(
                  borderRadius: BorderRadius.circular(8),
                  child: SizedBox(width: 72, height: 48, child: Image.asset(
                    painting.asset,
                    fit: BoxFit.cover,
                    cacheWidth: (72 * MediaQuery.devicePixelRatioOf(context)).round(),
                    excludeFromSemantics: true,
                  )),
                ),
                const SizedBox(width: 12),
                Expanded(child: Text('《${painting.title}》', style: TextStyle(fontSize: 16, color: playing ? palette.onSurface : palette.onSurfaceVariant))),
                // 拖动手柄只是按住拖的把手，不是按钮：读屏给标签，不伪装成可点的按钮。
                ReorderableDragStartListener(
                  index: index,
                  child: Semantics(
                    label: '按住拖动排序',
                    child: const Padding(padding: EdgeInsets.all(12), child: CampusIcon(CampusIcons.dragHandle)),
                  ),
                ),
              ]),
            ),
          );
        },
            ),
          ),
        ],
      ))))),
    );
  }
}

// 「保存到相册」：存的时候原地转圈，存好原地变成「已保存」（不可再点）；同名的已经存过时直接算存好。
class _SaveButton extends StatelessWidget {
  const _SaveButton({required this.painting, required this.state, required this.onSave, this.onDark = false});
  final Painting painting;
  final _SaveState state;
  final VoidCallback onSave;
  // 全屏页的黑底上：白字白边。
  final bool onDark;

  @override
  Widget build(BuildContext context) {
    final saved = state.saved.contains(painting.id), saving = state.saving.contains(painting.id);
    final content = CampusBusyContent(
      busy: saving,
      label: saved ? '已保存' : campusIsOhos ? '保存到下载目录' : '保存到相册',
      busyLabel: '保存中',
      icon: CampusIcon(saved ? CampusIcons.check : CampusIcons.download),
      color: onDark ? Colors.white : null,
    );
    return onDark
        ? OutlinedButton(
            style: OutlinedButton.styleFrom(foregroundColor: Colors.white, side: const BorderSide(color: Colors.white54), backgroundColor: Colors.white.withValues(alpha: .08)),
            onPressed: saved || saving ? null : onSave,
            child: content,
          )
        : OutlinedButton(onPressed: saved || saving ? null : onSave, child: content);
  }
}

// 全屏看画的路由：黑底渐显到不透明（半透明时下面卡片的标题、按钮会和全屏页的说明叠在一起），画作从卡片里那张的位置按页面转场同一条弹簧曲线飞到屏幕正中（完整显示、不裁），停稳后可双指缩放。
// 是浮层（登记层数，背景动效停住）；返回键、点一下都原路缩回。
class _PaintingZoomRoute extends PopupRoute<void> with CampusOverlayDepthRoute<void> {
  _PaintingZoomRoute({required this.painting, required this.source, required this.origin, required this.state, required this.onSave, required this.instant});
  final Painting painting;
  final GlobalKey source;
  final Rect origin;
  final _SaveState state;
  final Future<void> Function(BuildContext context, Painting painting) onSave;
  final bool instant;

  @override
  Color? get barrierColor => null;
  @override
  bool get barrierDismissible => false;
  @override
  String? get barrierLabel => null;
  @override
  Duration get transitionDuration => instant ? Duration.zero : campusEnter;
  @override
  Duration get reverseTransitionDuration => instant ? Duration.zero : campusExit;

  @override
  Widget buildPage(BuildContext context, Animation<double> animation, Animation<double> secondaryAnimation) => _PaintingZoom(route: this, animation: animation);
}

class _PaintingZoom extends StatefulWidget {
  const _PaintingZoom({required this.route, required this.animation});
  final _PaintingZoomRoute route;
  final Animation<double> animation;

  @override
  State<_PaintingZoom> createState() => _PaintingZoomState();
}

class _PaintingZoomState extends State<_PaintingZoom> {
  late final _progress = CurvedAnimation(parent: widget.animation, curve: campusSpringCurve, reverseCurve: campusSpringCurve.flipped);
  late Rect _origin = widget.route.origin;
  late bool _settled = widget.animation.status == AnimationStatus.completed;
  final _viewer = TransformationController();

  @override
  void initState() {
    super.initState();
    widget.animation.addStatusListener(_onStatusChanged);
  }

  @override
  void didUpdateWidget(_PaintingZoom oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.animation != widget.animation) {
      oldWidget.animation.removeStatusListener(_onStatusChanged);
      widget.animation.addStatusListener(_onStatusChanged);
      _settled = widget.animation.status == AnimationStatus.completed;
    }
  }

  void _onStatusChanged(AnimationStatus status) {
    final settled = status == AnimationStatus.completed;
    if (settled != _settled && mounted) setState(() => _settled = settled);
  }

  @override
  void dispose() {
    widget.animation.removeStatusListener(_onStatusChanged);
    _progress.dispose();
    _viewer.dispose();
    super.dispose();
  }

  // 卡片里那张此刻的位置：缩回时列表可能滚过，每帧重新取，取不到就用上一次的。
  Rect _source() {
    final box = widget.route.source.currentContext?.findRenderObject();
    if (box is RenderBox && box.attached && box.hasSize) _origin = box.localToGlobal(Offset.zero) & box.size;
    return _origin;
  }

  // 缩回前先把双指放大还原，画作从当前大小原路飞回卡片。
  void _close() {
    _viewer.value = Matrix4.identity();
    Navigator.of(context).pop();
  }

  @override
  Widget build(BuildContext context) {
    final route = widget.route;
    final painting = route.painting;
    final media = MediaQuery.of(context);
    final footerHeight = 24 + media.textScaler.scale(16) * 1.5 + media.textScaler.scale(14) * 1.5 + 56;
    final area = Rect.fromLTRB(16, media.padding.top + 64, media.size.width - 16, media.size.height - media.padding.bottom - footerHeight);
    final scale = math.min(area.width / painting.width, area.height / painting.height);
    final target = Rect.fromCenter(center: area.center, width: painting.width * scale, height: painting.height * scale);
    final decodeWidth = math.min(painting.width, math.max(1, (target.width * media.devicePixelRatio * 2).round()));
    final imageProvider = ResizeImage.resizeIfNeeded(decodeWidth, null, ExactAssetImage(painting.asset));
    return AnnotatedRegion<SystemUiOverlayStyle>(
      value: const SystemUiOverlayStyle(statusBarColor: Colors.transparent, systemNavigationBarColor: Colors.transparent, statusBarIconBrightness: Brightness.light, statusBarBrightness: Brightness.dark),
      child: Material(
        type: MaterialType.transparency,
        child: AnimatedBuilder(
          animation: _progress,
          // 停稳后才接双指缩放（飞行途中由路由进度决定大小）；点一下照样关闭。
          child: RepaintBoundary(
            child: GestureDetector(
              onTap: _close,
              child: InteractiveViewer(
                transformationController: _viewer,
                panEnabled: _settled,
                scaleEnabled: _settled,
                maxScale: 4,
                clipBehavior: Clip.none,
                child: SizedBox.expand(
                  child: Image(image: imageProvider, fit: BoxFit.cover, filterQuality: FilterQuality.medium, gaplessPlayback: true),
                ),
              ),
            ),
          ),
          builder: (context, viewer) {
            final progress = _progress.value.clamp(0.0, 1.0);
            final rect = Rect.lerp(_source(), target, progress)!;
            final chrome = Curves.easeOut.transform(((progress - .5) / .5).clamp(0.0, 1.0));
            return Stack(children: [
              Positioned.fill(child: GestureDetector(onTap: _close, child: ColoredBox(color: Colors.black.withValues(alpha: progress)))),
              Positioned.fromRect(
                rect: rect,
                child: Semantics(
                  label: '《${painting.title}》，${painting.note}',
                  image: true,
                  child: ClipRRect(
                    borderRadius: BorderRadius.circular(24 * (1 - progress)),
                    child: viewer,
                  ),
                ),
              ),
              // 关闭按钮与底部说明随画作停稳淡入；黑底上用半透明深色圆底加白色图标（同相机取景页的按钮）。
              Positioned(
                left: 8,
                top: media.padding.top + 8,
                child: Opacity(
                  opacity: chrome,
                  child: IconButton(
                    tooltip: '关闭',
                    onPressed: _close,
                    style: ButtonStyle(backgroundColor: WidgetStatePropertyAll(Colors.white.withValues(alpha: .14)), foregroundColor: const WidgetStatePropertyAll(Colors.white)),
                    icon: const CampusIcon(CampusIcons.close, color: Colors.white),
                  ),
                ),
              ),
              Positioned(
                left: 24,
                right: 24,
                bottom: media.padding.bottom + 16,
                child: Opacity(
                  opacity: chrome,
                  child: ListenableBuilder(
                    listenable: route.state,
                    builder: (context, _) => Row(crossAxisAlignment: CrossAxisAlignment.end, children: [
                      Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, mainAxisSize: MainAxisSize.min, children: [
                        Text('《${painting.title}》', style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w600, color: Colors.white)),
                        const SizedBox(height: 4),
                        Text(painting.note, style: const TextStyle(fontSize: 14, color: Colors.white70)),
                      ])),
                      _SaveButton(painting: painting, state: route.state, onSave: () => route.onSave(context, painting), onDark: true),
                    ]),
                  ),
                ),
              ),
            ]);
          },
        ),
      ),
    );
  }
}
