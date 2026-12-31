import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/foundation.dart' show ValueListenable;
import 'package:flutter/gestures.dart' show EagerGestureRecognizer;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'package:superxd/domain/campus_log.dart';
import 'package:superxd/domain/manga_library_models.dart';
import 'package:superxd/domain/manga_models.dart';
import 'package:superxd/domain/manga_reader_models.dart';
import 'package:superxd/theme/campus_glass_controls.dart';
import 'package:superxd/theme/campus_glass_menu.dart';
import 'package:superxd/theme/campus_glass_surface.dart';
import 'package:superxd/theme/campus_glass_tier.dart';
import 'package:superxd/theme/campus_icons.dart';
import 'package:superxd/theme/campus_palette.dart';
import 'package:superxd/theme/campus_tokens.dart';
import 'package:superxd/theme/campus_transitions.dart';
import 'package:superxd/theme/campus_typesetting.dart';
import 'package:superxd/theme/glass_panel.dart';
import 'package:superxd/theme/native_glass.dart';
import 'package:superxd/toolbox/manga/manga_service.dart';
import 'package:superxd/toolbox/manga/reader/manga_reader_chapters.dart';
import 'package:superxd/toolbox/manga/reader/manga_reader_controller.dart';
import 'package:superxd/toolbox/manga/reader/manga_reader_layout.dart';
import 'package:superxd/toolbox/manga/reader/manga_reader_settings_sheet.dart';
import 'package:superxd/toolbox/manga/reader/manga_reader_sheet.dart';

class MangaReaderOverlay extends StatefulWidget {
  const MangaReaderOverlay({
    super.key,
    required this.controller,
    required this.service,
    required this.bookTitle,
    required this.onBack,
    required this.onSettings,
    this.hinge,
    this.canvasSize,
    this.onToast,
  });

  final MangaReaderController controller;
  final MangaService service;
  final ValueListenable<String> bookTitle;
  final VoidCallback onBack;
  final VoidCallback onSettings;
  final Rect? hinge;
  final Size? canvasSize;
  final ValueChanged<String>? onToast;

  @override
  State<MangaReaderOverlay> createState() => _MangaReaderOverlayState();
}

class _MangaReaderOverlayState extends State<MangaReaderOverlay> {
  static const _padding = EdgeInsets.symmetric(horizontal: CampusGap.tight, vertical: CampusGap.hairline);
  static const _digits = [FontFeature.tabularFigures()];
  static const _buttonBounds = BoxConstraints(minWidth: kMinInteractiveDimension, minHeight: kMinInteractiveDimension);
  // 备份中的标题还可能含竖向制表符和换页符，Flutter 同样按硬换行处理。
  static final _lineBreaks = RegExp(r'[\r\n\u000B\u000C\u0085\u2028\u2029]+');

  MangaReaderController get _reader => widget.controller;
  void _toast(String message) {
    final show = widget.onToast;
    if (show != null) {
      show(message);
    } else {
      showCampusToast(context, message);
    }
  }

  double? _preview;
  int? _pointer;
  double _thumbOffset = 0;
  ({Duration event, Duration frame})? _lastClick;
  int? _lastPrefetched;

  // 瓦片解码也会通知，工具栏只在可见状态变化时重建。
  Record get _controls => (
    _reader.session,
    _reader.loading,
    _reader.preferences,
    _reader.book,
    _reader.incognito,
    _reader.bookmark,
    _reader.autoScrolling,
    _reader.autoScrollUsed,
    _reader.overlayVisible,
    _reader.canAutoScroll,
    _reader.pageIndex,
  );
  late Record _last;
  MangaReaderChapterSession? _session;

  @override
  void initState() {
    super.initState();
    _listen();
  }

  void _listen() {
    _last = _controls;
    _session = _reader.session;
    _reader.addListener(_changed);
  }

  @override
  void didUpdateWidget(MangaReaderOverlay oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.controller != _reader) {
      oldWidget.controller.removeListener(_changed);
      _resetPreview();
      _listen();
    } else if (_pointer != null && (widget.hinge != oldWidget.hinge || widget.canvasSize != oldWidget.canvasSize)) {
      _resetPreview(clearPrefetch: true);
    }
  }

  void _changed() {
    final next = _controls;
    if (_last == next) return;
    setState(() {
      _last = next;
      if (_session != _reader.session || _reader.loading || !_reader.overlayVisible) {
        _session = _reader.session;
        _resetPreview(clearPrefetch: _pointer != null);
      }
    });
  }

  @override
  void dispose() {
    _reader.removeListener(_changed);
    super.dispose();
  }

  int _pageAt(double fraction) => (fraction * (_reader.pageCount - 1)).round();

  void _resetPreview({bool clearPrefetch = false}) {
    _preview = _pointer = _lastPrefetched = null;
    if (clearPrefetch) _reader.prefetchPage(null);
  }

  void _scrub(double fraction, Duration timestamp) {
    final previous = _preview == null ? _reader.pageIndex : _pageAt(_preview!);
    setState(() => _preview = fraction);
    final target = _pageAt(fraction);
    if (_lastPrefetched != target) {
      _lastPrefetched = target;
      _reader.prefetchPage(target);
    }
    if (target == previous) return;
    // 指针时间与帧时间的起点可能不同。事件缺少时间戳时，两端都按系统帧时间计算。
    final frame = WidgetsBinding.instance.currentSystemFrameTimeStamp;
    if (_lastClick case final last?) {
      final elapsed = last.event > Duration.zero && timestamp >= last.event
          ? timestamp - last.event
          : frame - last.frame;
      if (elapsed < const Duration(milliseconds: 40)) return;
    }
    _lastClick = (event: timestamp, frame: frame);
    unawaited(HapticFeedback.selectionClick().catchError((Object error, StackTrace stack) {
      campusLog('[MangaReader] action=scrubHaptic errorType=${error.runtimeType}\n$stack');
    }));
  }

  // [人工决策-2026-12-30 22:20:15] 滑轨只增加描边，激活色沿用 accent。
  Widget _slider(_BarLayout layout, {required bool vertical}) {
    final count = _reader.pageCount;
    final available = count > 1 && !_reader.loading;
    final page = _reader.pageIndex;
    final canIncrease = available && page < count - 1;
    final canDecrease = available && page > 0;
    String spoken(int index) => '第 ${index + 1} 页，共 $count 页';
    void adjust(int step) {
      if (_pointer != null || _reader.loading) return;
      _reader.pauseAutoScroll();
      _reader.jumpToPage(_reader.pageIndex + step, focusInSpread: true);
    }

    final rtl = !vertical && _reader.mode == MangaReadingMode.rtl;
    final value = _preview ?? (count > 1 ? page / (count - 1) : 0.0);
    final palette = CampusPalette.of(context);
    final glass = layout.glassSlider;
    final solid = !glass && !campusIos;
    // 轨道描边用实际绘制矩形。这里的半径仅用于换算手指与滑块中心位置。
    final inset = campusIos ? 22.0 : solid ? 24.0 : 15.0;
    Widget control = CampusSlider(
      value: value,
      label: '阅读进度',
      // Material 取消也可能通知 onChangeEnd。统一由外层有效指针预览和提交。
      onChanged: available ? (_) {} : null,
    );
    if (solid) {
      control = SliderTheme(
        data: SliderTheme.of(context).copyWith(
          inactiveTrackColor: palette.outline,
          trackShape: _ReaderTrackShape(palette.onSurfaceVariant),
        ),
        child: control,
      );
    } else {
      control = CustomPaint(
        painter: _ReaderTrackBorder(palette.onSurfaceVariant, ios: campusIos),
        child: control,
      );
    }
    if (campusIos && available) {
      // CupertinoSlider 在端点自行触发触感。只在滑轨内接管指针和手势竞争，
      // 让页面其他位置仍能侧滑返回，横竖两种轨道都不会被返回手势抢占。
      control = RawGestureDetector(
        behavior: HitTestBehavior.opaque,
        gestures: {
          EagerGestureRecognizer: GestureRecognizerFactoryWithHandlers<EagerGestureRecognizer>(
            EagerGestureRecognizer.new,
            (_) {},
          ),
        },
        child: IgnorePointer(child: control),
      );
    }
    final slider = Padding(
      padding: EdgeInsets.symmetric(horizontal: glass ? 1 : 0),
      child: SizedBox(
        height: kMinInteractiveDimension,
        child: LayoutBuilder(
          builder: (context, bounds) {
            final travel = math.max(1.0, bounds.maxWidth - inset * 2);
            void scrub(PointerEvent event) {
              if (!available || event.pointer != _pointer) return;
              final x = event.localPosition.dx - _thumbOffset;
              final fraction = ((x - inset) / travel).clamp(0.0, 1.0);
              _scrub(rtl ? 1 - fraction : fraction, event.timeStamp);
            }

            return Listener(
              key: const ValueKey('manga-reader-progress'),
              behavior: HitTestBehavior.opaque,
              onPointerDown: (event) {
                if (_pointer != null || !available) return;
                _pointer = event.pointer;
                _reader.pauseAutoScroll();
                final position = event.localPosition;
                final dx = position.dx - inset - travel * (rtl ? 1 - value : value);
                final dy = position.dy - bounds.maxHeight / 2;
                // 保留 iOS 拇指相对拖动，其余区域按轨道位置绝对选页。
                _thumbOffset = campusIos && dx.abs() < inset && dy >= -inset && dy < inset ? dx : 0;
                scrub(event);
              },
              onPointerMove: scrub,
              onPointerCancel: (event) {
                if (event.pointer == _pointer) setState(() => _resetPreview(clearPrefetch: true));
              },
              onPointerUp: (event) {
                if (event.pointer != _pointer) return;
                final target = _pageAt(_preview!);
                // 新可见窗接手预取中的解码。否则先清预览会取消还没交回的目标页。
                final jump = available && target != _reader.pageIndex;
                setState(() => _resetPreview(clearPrefetch: !jump));
                if (jump) _reader.jumpToPage(target);
              },
              // 键盘方向键仍交给页面，避免底层滑杆抢走逐页操作。
              child: ExcludeFocus(
                child: Directionality(textDirection: rtl ? TextDirection.rtl : TextDirection.ltr, child: control),
              ),
            );
          },
        ),
      ),
    );
    // 三种滑杆的默认读屏步长均是百分比，改用独立的逐页操作。
    return Semantics(
      container: true,
      excludeSemantics: true,
      slider: true,
      enabled: available,
      label: '阅读进度',
      value: count > 0 ? spoken(page) : null,
      increasedValue: canIncrease ? spoken(page + 1) : null,
      decreasedValue: canDecrease ? spoken(page - 1) : null,
      onIncrease: canIncrease ? () => adjust(1) : null,
      onDecrease: canDecrease ? () => adjust(-1) : null,
      child: vertical ? RotatedBox(quarterTurns: 1, child: slider) : slider,
    );
  }

  Future<void> _showChapters() async {
    final reader = _reader;
    final chapter = reader.session?.chapter;
    if (chapter == null || reader.expired || reader.loading || ModalRoute.isCurrentOf(context) != true) return;
    reader.pauseAutoScroll();
    final service = widget.service;
    final selection = await showCampusSheet<({MangaChapterRecord chapter, int revision})>(
      context: context,
      builder: (_) => MangaReaderSheet(
        controller: reader,
        child: MangaReaderChapters(service: service, current: chapter),
      ),
    );
    if (mounted && reader == _reader && !reader.expired && service == widget.service && selection != null &&
        selection.revision == service.restoreRevision && reader.session?.chapter.id == chapter.id) {
      await reader.openDirectoryChapter(selection.chapter);
    }
  }

  // 书名与章名都可读完。章名允许换行，特别长的标题可横拖查看，
  // 不让上百字的远端标题挤掉画布、预览或底栏。
  Widget _titleLine(String value, TextStyle style, {int lines = 1}) => LayoutBuilder(
    builder: (context, bounds) {
      final title = Text(value, style: style);
      final width = campusTextWidth(context, value, style: style);
      if (width <= bounds.maxWidth) return title;
      if (lines > 1 && width <= bounds.maxWidth * lines) {
        final painter = campusTextPainter(context, value, style: style, maxWidth: bounds.maxWidth, maxLines: lines);
        final fits = !painter.didExceedMaxLines;
        painter.dispose();
        if (fits) return title;
      }
      return SingleChildScrollView(
        key: ValueKey(value),
        scrollDirection: Axis.horizontal,
        child: title,
      );
    },
  );

  TextStyle _digitsStyle(BuildContext context) => Theme.of(context).textTheme.bodyMedium!.copyWith(
    color: CampusPalette.of(context).onSurface,
    fontFeatures: _digits,
  );

  String get _widestCounter => '${_reader.pageCount} / ${_reader.pageCount}';

  double _wrappedHeight(BuildContext context, String value, TextStyle style, double width, {TextScaler? scaler}) {
    final painter = campusTextPainter(context, value, style: style, maxWidth: width, textScaler: scaler);
    final height = painter.height;
    painter.dispose();
    return height;
  }

  Widget _counter(BuildContext context, String counter) => Center(
    child: DecoratedBox(
      decoration: ShapeDecoration(
        color: CampusPalette.of(context).surface.withValues(alpha: .74),
        shape: const RoundedRectangleBorder(borderRadius: BorderRadius.all(Radius.circular(CampusGap.section))),
      ),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: CampusGap.small, vertical: CampusGap.tight),
        child: LayoutBuilder(
          builder: (context, bounds) {
            // 按实际可用宽度给最多位数的页码留足换行高度，拖动时上下栏和竖轨都不动。
            final style = _digitsStyle(context);
            final height = _wrappedHeight(context, _widestCounter, style, bounds.maxWidth);
            return ConstrainedBox(
              constraints: BoxConstraints(minHeight: height),
              child: Center(
                widthFactor: 1,
                heightFactor: 1,
                child: Text(counter, textAlign: TextAlign.center, style: style),
              ),
            );
          },
        ),
      ),
    ),
  );

  Widget _panel(String name, Widget child) => Listener(
    behavior: HitTestBehavior.opaque,
    child: CampusOverlayGlass(
      key: ValueKey('manga-reader-$name'),
      radius: CampusGap.section,
      floating: true,
      child: Padding(padding: _padding, child: child),
    ),
  );

  // [人工决策-2026-12-30 22:20:15] 页码留在横轨两端或竖轨配套底栏，只有极矮窗改到标题行首。
  Widget _header(BuildContext context, {required bool split, String? inlineCounter}) {
    final palette = CampusPalette.of(context);
    final theme = Theme.of(context).textTheme;
    final bookStyle = theme.bodySmall!.copyWith(color: palette.onSurface, height: 1.25);
    final chapterStyle = theme.titleMedium!.copyWith(color: palette.onSurface, height: 1.25);
    final chapter = _reader.session?.chapter.name.replaceAll(_lineBreaks, ' ') ?? '';
    final lines = MediaQuery.sizeOf(context).height >= 600 ? 2 : 1;
    return _panel('header', Row(
      textDirection: TextDirection.ltr,
      children: [
        IconButton(
          tooltip: '返回',
          constraints: _buttonBounds,
          icon: const CampusIcon(CampusIcons.back),
          onPressed: widget.onBack,
        ),
        if (_reader.incognito)
          Padding(
            padding: const EdgeInsets.only(right: CampusGap.tight),
            child: CampusIcon(CampusIcons.hatGlasses, semanticLabel: '无痕模式', size: 18, color: palette.onSurfaceVariant),
          ),
        Expanded(
          child: ValueListenableBuilder(
            valueListenable: widget.bookTitle,
            builder: (context, value, _) {
              final book = value.replaceAll(_lineBreaks, ' ');
              if (inlineCounter != null) {
                // 极矮窗改成一条可读完的横行，开始拖动时回到行首显示实时页码。
                return SingleChildScrollView(
                  key: ValueKey((book, chapter, _preview != null)),
                  scrollDirection: Axis.horizontal,
                  child: Row(
                    spacing: CampusGap.small,
                    children: [
                      Text(inlineCounter, style: _digitsStyle(context)),
                      if (book.isNotEmpty) Text(book, style: bookStyle),
                      Text(chapter, style: chapterStyle),
                    ],
                  ),
                );
              }
              return Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  if (book.isNotEmpty) _titleLine(book, bookStyle),
                  _titleLine(chapter, chapterStyle, lines: lines),
                ],
              );
            },
          ),
        ),
        if (!split) _bookmark(palette),
      ],
    ));
  }

  Widget _bookmark(CampusPalette palette) => IconButton(
    constraints: _buttonBounds,
    tooltip: _reader.bookmark ? '取消书签' : '添加书签',
    style: _reader.bookmark ? ButtonStyle(backgroundColor: WidgetStatePropertyAll(palette.surfaceSelected)) : null,
    icon: CampusIcon(CampusIcons.bookmark, color: _reader.bookmark ? palette.accentText : palette.onSurfaceVariant),
    onPressed: _reader.loading || _reader.session == null
        ? null
        : () async {
            _reader.pauseAutoScroll();
            final previous = _reader.bookmark;
            final session = _reader.session;
            await _reader.toggleBookmark();
            if (mounted && session == _reader.session && previous != _reader.bookmark) {
              _toast(_reader.bookmark ? '已添加书签' : '已取消书签');
            }
          },
  );

  Widget _menu<T>({
    required String label,
    required IconData icon,
    required List<CampusMenuItem<T>> items,
    required T selected,
    required Future<void> Function(T) save,
  }) => MangaReaderMenuScope(
    controller: _reader,
    child: Builder(
      builder: (anchor) => IconButton(
        constraints: _buttonBounds,
        tooltip: label,
        icon: CampusIcon(icon),
        onPressed: () async {
          _reader.pauseAutoScroll();
          final choice = await showCampusMenu(anchor, items: items, selected: selected);
          if (anchor.mounted && choice != null && choice != selected) await save(choice);
        },
      ),
    ),
  );

  Widget _chapter({required bool right}) {
    final forward = right != (_reader.mode == MangaReadingMode.rtl);
    final target = forward ? _reader.session?.next : _reader.session?.previous;
    return IconButton(
      constraints: _buttonBounds,
      tooltip: forward ? '下一章' : '上一章',
      icon: right
          ? const CampusIcon(CampusIcons.skipNext)
          : Transform.flip(flipX: true, child: const CampusIcon(CampusIcons.skipNext)),
      onPressed: _reader.loading || target == null
          ? null
          : () {
              _reader.pauseAutoScroll();
              _reader.changeChapter(forward);
            },
    );
  }

  Widget _toggle(String tooltip, IconData icon, bool enabled, VoidCallback toggle) {
    final palette = CampusPalette.of(context);
    return Semantics(
      toggled: enabled,
      child: IconButton(
        constraints: _buttonBounds,
        tooltip: tooltip,
        style: enabled ? ButtonStyle(backgroundColor: WidgetStatePropertyAll(palette.surfaceSelected)) : null,
        icon: CampusIcon(icon, color: enabled ? palette.accentText : palette.onSurfaceVariant),
        onPressed: () {
          _reader.pauseAutoScroll();
          toggle();
        },
      ),
    );
  }

  List<Widget> _actions(Size canvas) {
    final cropped = _reader.preferences.cropBorders;
    final shifted = _reader.book.doublePageShift;
    return [
      IconButton(
        constraints: _buttonBounds,
        tooltip: '章节目录',
        icon: const CampusIcon(CampusIcons.weekGrid),
        onPressed: _reader.loading || _reader.session == null ? null : _showChapters,
      ),
      _menu(
        label: '阅读模式',
        icon: CampusIcons.course,
        items: mangaReaderModeItems,
        selected: _reader.book.mode,
        save: (choice) => _reader.updateBook(_reader.book.copyWith(mode: choice)),
      ),
      _menu(
        label: '屏幕方向',
        icon: CampusIcons.phone,
        items: mangaReaderOrientationItems,
        selected: mangaReaderOrientationChoice(_reader.book.orientation),
        save: (choice) => _reader.updateBook(_reader.book.copyWith(orientation: choice)),
      ),
      _toggle('自动裁边', CampusIcons.fullscreen, cropped, () {
        _reader.updatePreferences(_reader.preferences.copyWith(cropBorders: !cropped));
        _toast(cropped ? '已关闭自动裁边' : '已开启自动裁边');
      }),
      if (MangaReaderLayout.usesDoublePages(_reader, canvas))
        _toggle('双页纠偏', CampusIcons.images, shifted, () {
          _reader.updateBook(_reader.book.copyWith(doublePageShift: !shifted));
        }),
      IconButton(
        constraints: _buttonBounds,
        tooltip: _reader.autoScrolling ? '暂停自动滚动' : '自动滚动',
        icon: CampusIcon(_reader.autoScrolling ? CampusIcons.pause : CampusIcons.resume),
        onPressed: _reader.canAutoScroll ? _reader.toggleAutoScroll : null,
      ),
      IconButton(
        constraints: _buttonBounds,
        tooltip: '阅读设置',
        icon: const CampusIcon(CampusIcons.settings),
        onPressed: widget.onSettings,
      ),
    ];
  }

  Widget _actionRow(List<Widget> actions) {
    final row = Row(
      textDirection: TextDirection.ltr,
      mainAxisAlignment: MainAxisAlignment.spaceEvenly,
      children: actions,
    );
    return SizedBox(
      height: kMinInteractiveDimension,
      child: LayoutBuilder(
        builder: (context, bounds) => bounds.maxWidth >= actions.length * kMinInteractiveDimension
            ? row
            : SingleChildScrollView(scrollDirection: Axis.horizontal, child: row),
      ),
    );
  }

  Widget _speed(BuildContext context) {
    final seconds = _reader.autoScrollSeconds;
    void change(int by) {
      final next = (_reader.autoScrollSeconds + by).clamp(1, 120);
      _reader.updateBook(_reader.book.copyWith(autoScrollSeconds: next));
    }

    final style = _digitsStyle(context);
    return _panel('speed', SingleChildScrollView(
      scrollDirection: Axis.horizontal,
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          IconButton(
            constraints: _buttonBounds,
            tooltip: '缩短滚动间隔',
            icon: const CampusIcon(CampusIcons.operatorSubtract),
            onPressed: seconds > 1 ? () => change(-1) : null,
          ),
          SizedBox(
            width: campusTextWidth(context, '120秒', style: style).ceilToDouble(),
            child: Text('$seconds秒', style: style, textAlign: TextAlign.center),
          ),
          IconButton(
            constraints: _buttonBounds,
            tooltip: '延长滚动间隔',
            icon: const CampusIcon(CampusIcons.add),
            onPressed: seconds < 120 ? () => change(1) : null,
          ),
          IconButton(
            constraints: _buttonBounds,
            tooltip: '继续自动滚动',
            icon: const CampusIcon(CampusIcons.resume),
            onPressed: _reader.canAutoScroll ? _reader.toggleAutoScroll : null,
          ),
        ],
      ),
    ));
  }

  Widget _horizontalProgress(int page, _BarLayout layout) {
    final rtl = _reader.mode == MangaReadingMode.rtl;
    final count = _reader.pageCount;
    final style = _digitsStyle(context);
    final left = rtl ? count : page + 1;
    final right = rtl ? page + 1 : count;
    final track = _slider(layout, vertical: false);
    if (layout.inline) return track;
    if (layout.stackedEndpoints) {
      return Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text('$left', style: style, textAlign: TextAlign.left),
          Text('$right', style: style, textAlign: TextAlign.right),
          track,
        ],
      );
    }
    Widget endpoint(int value, TextAlign align) => SizedBox(
      width: layout.endpointWidth,
      child: Text('$value', style: style, textAlign: align, maxLines: 1),
    );
    final row = Row(
      textDirection: TextDirection.ltr,
      mainAxisAlignment: MainAxisAlignment.spaceBetween,
      spacing: layout.spacing,
      children: [
        endpoint(left, TextAlign.left),
        if (!layout.foldEndpoints) Expanded(child: track),
        endpoint(right, TextAlign.right),
      ],
    );
    return layout.foldEndpoints ? Column(mainAxisSize: MainAxisSize.min, children: [row, track]) : row;
  }

  Widget _footer(BuildContext context, _BarLayout layout, String counter, int page, List<Widget> actions) {
    final progress = Row(
      textDirection: TextDirection.ltr,
      children: [
        _chapter(right: false),
        Expanded(child: layout.vertical ? _counter(context, counter) : _horizontalProgress(page, layout)),
        _chapter(right: true),
      ],
    );
    final shortcuts = _actionRow(actions);
    final left = layout.split
        ? progress
        : layout.single
        ? Row(
            textDirection: TextDirection.ltr,
            children: [
              Expanded(child: progress),
              SizedBox(width: layout.actionsWidth, child: shortcuts),
            ],
          )
        : Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [progress, shortcuts],
          );
    return Align(
      alignment: Alignment.bottomCenter,
      child: ConstrainedBox(
        constraints: BoxConstraints(maxWidth: layout.width),
        child: CampusToastAnchor(
          child: layout.panels(
            _panel('footer', left),
            layout.split ? _panel('footer-right', shortcuts) : null,
          ),
        ),
      ),
    );
  }

  Widget _previewBubble(String counter, {required bool constrained}) => LayoutBuilder(
    builder: (context, bounds) {
      // 上下栏、气泡底距和竖轨避让已由外层扣除。标准字号也放不下时只保留栏内实时页码。
      final padding = constrained ? CampusGap.medium : CampusGap.large;
      final width = bounds.maxWidth - padding * 2;
      if (width <= 0) return const SizedBox.shrink();
      final title = Theme.of(context).textTheme.titleMedium!.copyWith(
        color: CampusPalette.of(context).onSurface,
        fontFeatures: _digits,
      );
      final requested = MediaQuery.textScalerOf(context);
      for (final limit in const [double.infinity, 1.3, 1.0]) {
        final style = limit == 1 ? title.copyWith(height: 1.25) : title;
        final scaler = requested.clamp(maxScaleFactor: limit);
        if (limit == 1.3 && scaler == requested) continue;
        final height = _wrappedHeight(context, '第 $_widestCounter 页', style, width, scaler: scaler);
        if (height + CampusGap.hairline * 2 > bounds.maxHeight) continue;
        final inset = ((bounds.maxHeight - height) / 2).clamp(CampusGap.hairline, CampusGap.small);
        return CampusOverlayGlass(
          key: const ValueKey('manga-reader-scrub-preview'),
          radius: CampusGap.section,
          floating: true,
          child: Padding(
            padding: EdgeInsets.symmetric(horizontal: padding, vertical: inset),
            child: Text('第 $counter 页', textAlign: TextAlign.center, style: style, textScaler: scaler),
          ),
        );
      }
      return const SizedBox.shrink();
    },
  );

  @override
  Widget build(BuildContext context) {
    // 横屏和分屏按安全区内高度判断。大字号再计入书名、两行章名及页码、端点的行高增量。
    final height = MediaQuery.sizeOf(context).height - MediaQuery.viewPaddingOf(context).vertical;
    final text = Theme.of(context).textTheme;
    final growth = campusLineGrowth(context, style: text.bodySmall!.copyWith(height: 1.25)) +
        2 * campusLineGrowth(context, style: text.titleMedium!.copyWith(height: 1.25)) +
        3 * campusLineGrowth(context, style: _digitsStyle(context));
    final compact = height <= 360 + growth.clamp(0.0, double.infinity);
    final bars = ValueListenableBuilder(
      valueListenable: campusGlassReady,
      builder: (context, ready, _) => _bars(context, compact: compact, ready: ready),
    );
    return compact ? MediaQuery.withClampedTextScaling(maxScaleFactor: 1.3, child: bars) : bars;
  }

  Widget _bars(BuildContext context, {required bool compact, required bool ready}) {
    final visibility = CampusOverlayReveal.maybeOf(context) ?? kAlwaysCompleteAnimation;
    Widget slide(double dy, Widget child) => SlideTransition(
      position: visibility.drive(Tween(begin: Offset(0, dy), end: Offset.zero)),
      child: child,
    );
    final media = MediaQuery.of(context);
    final actions = _actions(widget.canvasSize ?? media.size);
    final layout = _BarLayout(
      context, media, widget.hinge,
      compact: compact,
      ready: ready,
      actions: actions.length,
      reader: _reader,
      digits: _digitsStyle(context),
    );
    final page = _preview == null ? _reader.pageIndex : _pageAt(_preview!);
    final counter = _reader.pageCount == 0 ? '' : '${page + 1} / ${_reader.pageCount}';
    final header = layout.panels(
      _header(context, split: layout.split, inlineCounter: layout.inline ? counter : null),
      layout.split
          ? _panel('header-right', Align(
              alignment: Alignment.centerRight,
              heightFactor: 1,
              child: _bookmark(CampusPalette.of(context)),
            ))
          : null,
    );

    return Padding(
      padding: layout.padding,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          slide(-.35, Align(alignment: Alignment.topCenter, child: SizedBox(width: layout.width, child: header))),
          Expanded(
            child: LayoutBuilder(
              builder: (context, bounds) {
                final left = _reader.preferences.progressPosition == MangaProgressPosition.verticalLeft;
                final inset = math.max(CampusGap.large, left ? media.systemGestureInsets.left : media.systemGestureInsets.right);
                final height = math.max(0.0, bounds.maxHeight - CampusGap.small * 2);
                final railHeight = compact ? height : math.min(height, math.max(240.0, height * .65));
                final avoid = layout.vertical ? inset + 2 * kMinInteractiveDimension : 0.0;
                final otherPane = layout.split ? bounds.maxWidth - layout.leftWidth : 0.0;
                // 左屏足够宽时两边对称留空，竖轨靠左也让气泡对齐该屏中心。
                final centered = layout.split && left && layout.leftWidth >= avoid * 2 + kMinInteractiveDimension;
                return Stack(
                  fit: StackFit.expand,
                  children: [
                    if (layout.vertical)
                      Positioned(
                        left: left ? inset : null,
                        right: left ? null : inset,
                        bottom: CampusGap.small,
                        width: kMinInteractiveDimension,
                        height: railHeight,
                        child: Listener(
                          behavior: HitTestBehavior.opaque,
                          child: CampusOverlayGlass(radius: CampusGap.section, floating: true, child: _slider(layout, vertical: true)),
                        ),
                      ),
                    if (_preview != null)
                      Positioned(
                        left: left ? avoid : 0,
                        right: layout.split ? otherPane + (centered ? avoid : 0) : left ? 0 : avoid,
                        bottom: CampusGap.small,
                        top: 0,
                        child: Align(
                          alignment: Alignment.bottomCenter,
                          child: Listener(
                            behavior: HitTestBehavior.opaque,
                            child: _previewBubble(counter, constrained: centered),
                          ),
                        ),
                      ),
                  ],
                );
              },
            ),
          ),
          if (layout.speed)
            Padding(
              padding: EdgeInsets.only(
                bottom: CampusGap.small,
                right: layout.split ? layout.width - layout.leftWidth : 0,
              ),
              child: Align(alignment: Alignment.center, child: CampusToastAnchor(child: _speed(context))),
            ),
          slide(.35, _footer(context, layout, counter, page, actions)),
        ],
      ),
    );
  }
}

/// 同一次计算决定两栏宽度、进度区与端点降级。章内预览只改变读数，不改变几何。
class _BarLayout {
  _BarLayout(
    BuildContext context,
    MediaQueryData media,
    Rect? hinge, {
    required bool compact,
    required bool ready,
    required int actions,
    required MangaReaderController reader,
    required TextStyle digits,
  }) {
    const gap = CampusGap.small;
    const button = kMinInteractiveDimension;
    const inner = _MangaReaderOverlayState._padding;
    final safe = media.viewPadding;
    var left = safe.left + gap;
    var right = safe.right + gap;
    if (hinge != null) {
      leftWidth = hinge.left - left - gap;
      rightWidth = media.size.width - hinge.right - right - gap;
      // 296 是六格按钮与两侧内边距，只约束操作栏，不影响画布双页配对。
      split = math.min(leftWidth, rightWidth) >= 6 * button + inner.horizontal;
      if (!split) {
        if (leftWidth > rightWidth) {
          right = media.size.width - hinge.left + gap;
        } else {
          left = hinge.right + gap;
        }
      }
    }
    padding = EdgeInsets.fromLTRB(left, safe.top + gap, right, safe.bottom + gap);
    final available = media.size.width - padding.horizontal;
    final height = media.size.height - padding.vertical;
    final count = reader.pageCount;
    endpointWidth = campusTextWidth(context, '$count', style: digits).ceilToDouble();
    final row = math.min(640.0, available);
    final shortcuts = actions * button;
    const chapters = 2 * button;
    // 玻璃两端各空出 1dp 描边，实际滑杆仍保留 120dp（窄窗至少 96dp）。
    glassSlider = !campusIos && ready && CampusGlassScope.tierOf(context, ready: ready) != CampusGlassTier.solid;
    final glassSpace = glassSlider ? 2.0 : 0.0;
    speed = !compact && reader.autoScrollUsed && reader.overlayVisible;
    final text = Theme.of(context).textTheme;
    final title = campusTextHeight(context, '书', style: text.bodySmall!.copyWith(height: 1.25)) +
        campusTextHeight(context, '章', style: text.titleMedium!.copyWith(height: 1.25));
    final header = math.max(button, title) + inner.vertical;
    final body = height - header - inner.vertical - (speed ? button + inner.vertical + gap : 0);
    final base = inner.horizontal + chapters;
    // 先按竖轨配套页码实测，余高不足再切回横轨。宽屏优先让快捷项横滚。
    bool oneRow(double requiredWidth) =>
        hinge == null && (available >= (compact ? 520 : 640) || !compact && row >= requiredWidth);
    final preferVertical = reader.preferences.progressPosition != MangaProgressPosition.horizontal;
    var counterWidth = 0.0;
    var verticalSingle = false;
    var fitsVertical = false;
    if (preferVertical) {
      final label = '$count / $count';
      counterWidth = campusTextWidth(context, label, style: digits).ceilToDouble() + 2 * gap;
      verticalSingle = oneRow(base + shortcuts + counterWidth);
      final center = verticalSingle
          ? math.min(row - base - button, math.max(counterWidth, row - base - shortcuts))
          : (split ? leftWidth : available) - base;
      final counter = campusTextPainter(context, label, style: digits, maxWidth: math.max(1, center - 2 * gap));
      final growth = math.max(0.0, counter.height + CampusGap.tight * 2 - button);
      counter.dispose();
      final footer = verticalSingle || split ? button : 2 * button;
      fitsVertical = body - footer - growth - 2 * gap >= 2 * button;
    }
    vertical = fitsVertical;
    final fixed = base + 2 * endpointWidth + glassSpace;
    final remaining = row - fixed - shortcuts - 120;
    single = vertical ? verticalSingle : oneRow(fixed + shortcuts + 120 + 2 * CampusGap.tight);
    final room = single ? remaining : (split ? leftWidth : available) - fixed - 2 * button;
    spacing = compact || room < 2 * gap ? CampusGap.tight : gap;
    width = single ? row : available;
    final reserved = vertical ? base + counterWidth : fixed + 2 * spacing + 120;
    actionsWidth = single ? (row - reserved).clamp(button, shortcuts) : 0;
    final center = (split ? leftWidth : width) - base - actionsWidth;
    final free = body - (single || split ? button : 2 * button);
    foldEndpoints = !vertical && 2 * (endpointWidth + spacing) + 2 * button + glassSpace > center;
    stackedEndpoints = foldEndpoints && 2 * endpointWidth + spacing > center;
    final extra = foldEndpoints ? campusTextHeight(context, '$count', style: digits) * (stackedEndpoints ? 2 : 1) : 0.0;
    inline = !vertical && (endpointWidth > center || compact && free - extra < button + gap);
  }

  late final EdgeInsets padding;
  late final double width;
  late final double leftWidth;
  late final double rightWidth;
  late final double actionsWidth;
  late final double endpointWidth;
  late final double spacing;
  bool split = false;
  late final bool glassSlider;
  late final bool single;
  late final bool speed;
  late final bool vertical;
  late final bool foldEndpoints;
  late final bool stackedEndpoints;
  late final bool inline;

  Widget panels(Widget primary, Widget? secondary) => secondary == null
      ? primary
      : Row(
          textDirection: TextDirection.ltr,
          mainAxisAlignment: MainAxisAlignment.spaceBetween,
          children: [SizedBox(width: leftWidth, child: primary), SizedBox(width: rightWidth, child: secondary)],
        );
}

// 画空心描边，保留玻璃未读段的半透明底色。
void _outlineTrack(Canvas canvas, Rect track, Color color) {
  final bounds = track.inflate(.5);
  canvas.drawRRect(
    RRect.fromRectAndRadius(bounds, Radius.circular(bounds.height / 2)),
    Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1
      ..color = color,
  );
}

class _ReaderTrackBorder extends CustomPainter {
  const _ReaderTrackBorder(this.color, {required this.ios});

  final Color color;
  final bool ios;

  @override
  void paint(Canvas canvas, Size size) {
    final track = Rect.fromCenter(
      center: size.center(Offset.zero),
      width: size.width - (ios ? 16 : 0),
      height: ios ? 2 : 6,
    );
    _outlineTrack(canvas, track, color);
  }

  @override
  bool shouldRepaint(_ReaderTrackBorder oldDelegate) => color != oldDelegate.color || ios != oldDelegate.ios;
}

class _ReaderTrackShape extends RoundedRectSliderTrackShape {
  const _ReaderTrackShape(this.color);

  final Color color;

  @override
  void paint(
    PaintingContext context,
    Offset offset, {
    required RenderBox parentBox,
    required SliderThemeData sliderTheme,
    required Animation<double> enableAnimation,
    required TextDirection textDirection,
    required Offset thumbCenter,
    Offset? secondaryOffset,
    bool isDiscrete = false,
    bool isEnabled = false,
    double additionalActiveTrackHeight = 0,
  }) {
    final track = getPreferredRect(
      parentBox: parentBox,
      offset: offset,
      sliderTheme: sliderTheme,
      isEnabled: isEnabled,
      isDiscrete: isDiscrete,
    );
    _outlineTrack(context.canvas, track, color);
    super.paint(
      context, offset,
      parentBox: parentBox,
      sliderTheme: sliderTheme,
      enableAnimation: enableAnimation,
      textDirection: textDirection,
      thumbCenter: thumbCenter,
      secondaryOffset: secondaryOffset,
      isDiscrete: isDiscrete,
      isEnabled: isEnabled,
      additionalActiveTrackHeight: 0,
    );
  }
}
