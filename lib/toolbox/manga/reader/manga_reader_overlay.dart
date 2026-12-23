import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/foundation.dart' show ValueListenable;
import 'package:flutter/material.dart';

import 'package:superxd/domain/manga_library_models.dart';
import 'package:superxd/domain/manga_models.dart';
import 'package:superxd/domain/manga_reader_models.dart';
import 'package:superxd/theme/campus_glass_controls.dart';
import 'package:superxd/theme/campus_glass_menu.dart';
import 'package:superxd/theme/campus_glass_surface.dart';
import 'package:superxd/theme/campus_glass_tier.dart';
import 'package:superxd/theme/campus_icons.dart';
import 'package:superxd/theme/campus_palette.dart';
import 'package:superxd/theme/campus_smart_reach.dart';
import 'package:superxd/theme/campus_surface.dart';
import 'package:superxd/theme/campus_tokens.dart';
import 'package:superxd/theme/campus_transitions.dart';
import 'package:superxd/theme/campus_typesetting.dart';
import 'package:superxd/theme/glass_panel.dart';
import 'package:superxd/theme/native_glass.dart';
import 'package:superxd/toolbox/manga/manga_paged_list.dart';
import 'package:superxd/toolbox/manga/manga_service.dart';
import 'package:superxd/toolbox/manga/reader/manga_reader_controller.dart';
import 'package:superxd/toolbox/manga/reader/manga_reader_layout.dart';
import 'package:superxd/toolbox/manga/reader/manga_reader_settings_sheet.dart';

class MangaReaderOverlay extends StatefulWidget {
  const MangaReaderOverlay({
    super.key,
    required this.controller,
    required this.service,
    required this.bookTitle,
    required this.onBack,
    required this.onSettings,
  });

  final MangaReaderController controller;
  final MangaService service;
  final ValueListenable<String> bookTitle;
  final VoidCallback onBack;
  final VoidCallback onSettings;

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
  double? _preview;
  int? _pointer;
  double? _scrubInset;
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
    }
  }

  void _changed() {
    final next = _controls;
    if (_last == next) return;
    setState(() {
      _last = next;
      if (_session != _reader.session) {
        _session = _reader.session;
        _resetPreview();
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
    _scrubInset = null;
    _preview = _pointer = _lastPrefetched = null;
    if (clearPrefetch) _reader.prefetchPage(null);
  }

  void _commit(double value) {
    if (_preview == null) return;
    setState(() => _resetPreview(clearPrefetch: true));
    final target = _pageAt(value);
    if (target != _reader.pageIndex) _reader.jumpToPage(target);
  }

  void _finishPreview() {
    // 先让控件交回最终值，未收到 onChangeEnd 时再提交预览。
    scheduleMicrotask(() {
      if (mounted && _pointer == null && _preview != null) _commit(_preview!);
    });
  }

  Widget _slider({required bool vertical}) {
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

    void preview(double value) {
      setState(() => _preview = value);
      final target = _pageAt(value);
      if (_lastPrefetched != target) {
        _lastPrefetched = target;
        _reader.prefetchPage(target);
      }
      if (_pointer == null) _finishPreview();
    }

    final rtl = !vertical && _reader.mode == MangaReadingMode.rtl;
    final value = _preview ?? (count > 1 ? page / (count - 1) : 0.0);
    final slider = SizedBox(
      height: kMinInteractiveDimension,
      child: LayoutBuilder(
        builder: (context, bounds) {
          // 与 CampusSlider 的刻度行程一致。按下时确定由谁处理，跨过中线后也不换手。
          void scrub(PointerEvent event) {
            final inset = _scrubInset;
            if (!available || inset == null || event.pointer != _pointer) return;
            final extent = math.max(1.0, bounds.maxWidth - inset * 2);
            final fraction = ((event.localPosition.dx - inset) / extent).clamp(0.0, 1.0);
            preview(rtl ? 1 - fraction : fraction);
          }

          return Listener(
            key: const ValueKey('manga-reader-progress'),
            behavior: HitTestBehavior.opaque,
            onPointerDown: (event) {
              if (_pointer != null || !available) return;
              _pointer = event.pointer;
              _reader.pauseAutoScroll();
              final position = event.localPosition;
              final dy = position.dy - bounds.maxHeight / 2;
              if (campusIos) {
                // Cupertino 只接收拇指附近的相对拖动，其余区域按轨道位置选页。
                const inset = 22.0;
                final thumb = inset + (bounds.maxWidth - inset * 2) * (rtl ? 1 - value : value);
                if (dy >= -inset && dy < inset && (position.dx - thumb).abs() < inset) return;
                _scrubInset = inset;
              } else if (dy < -3 || dy >= 3) {
                // 玻璃控件的鼠标区域会命中，内部识别器却依赖 6dp 轨道或滑块命中。
                final ready = campusGlassReady.value;
                if (!ready || CampusGlassScope.tierOf(context, ready: ready) == CampusGlassTier.solid) return;
                _scrubInset = 15;
              }
              scrub(event);
            },
            onPointerMove: scrub,
            onPointerCancel: (event) {
              if (event.pointer != _pointer) return;
              setState(() => _resetPreview(clearPrefetch: true));
            },
            onPointerUp: (event) {
              if (event.pointer != _pointer) return;
              _pointer = null;
              _finishPreview();
            },
            child: Directionality(
              textDirection: rtl ? TextDirection.rtl : TextDirection.ltr,
              child: CampusSlider(
                value: value,
                label: '阅读进度',
                onChanged: !available ? null : (next) {
                  if (_scrubInset == null) preview(next);
                },
                onChangeEnd: !available ? null : (last) {
                  if (_scrubInset == null) _commit(last);
                },
              ),
            ),
          );
        },
      ),
    );
    // 三种滑杆的默认读屏步长均是百分比，短章会舍入到原页，长章会跳过数页。
    // 触摸仍按连续值预览，读屏改用独立的逐页操作。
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
    final chapter = _reader.session?.chapter;
    if (chapter == null || _reader.loading || ModalRoute.isCurrentOf(context) != true) return;
    _reader.pauseAutoScroll();
    final service = widget.service;
    final selection = await showCampusSheet<MangaChapterRecord>(
      context: context,
      builder: (_) => _ReaderChapters(service: service, current: chapter),
    );
    if (mounted && selection != null && _reader.session?.chapter.id == chapter.id) {
      await _reader.openDirectoryChapter(selection);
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

  Widget _title(BuildContext context, String book, String chapter, TextStyle bookStyle, TextStyle chapterStyle, {
    required bool compact,
    String? inlineCounter,
  }) => Semantics(
    button: true,
    child: Tooltip(
      message: '章节目录',
      child: InkWell(
        borderRadius: BorderRadius.circular(CampusGap.large),
        onTap: _showChapters,
        child: Container(
          constraints: const BoxConstraints(minHeight: kMinInteractiveDimension),
          padding: _padding,
          alignment: Alignment.centerLeft,
          child: inlineCounter != null
              ? SingleChildScrollView(
                  // 横拖读完长标题后，开始预览时回到行首显示实时页码。
                  key: ValueKey((book, chapter, _preview != null)),
                  scrollDirection: Axis.horizontal,
                  child: Row(
                    spacing: CampusGap.small,
                    children: [
                      if (inlineCounter.isNotEmpty) Text(inlineCounter, style: _digitsStyle(context)),
                      CampusIcon(CampusIcons.expand, size: 16, color: chapterStyle.color),
                      if (book.isNotEmpty) Text(book, style: bookStyle),
                      Text(chapter, style: chapterStyle),
                    ],
                  ),
                )
              : Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    if (book.isNotEmpty) _titleLine(book, bookStyle),
                    Row(
                      mainAxisSize: MainAxisSize.min,
                      spacing: CampusGap.hairline,
                      children: [
                        Flexible(child: _titleLine(chapter, chapterStyle, lines: compact ? 1 : 2)),
                        CampusIcon(CampusIcons.expand, size: 16, color: chapterStyle.color),
                      ],
                    ),
                  ],
                ),
        ),
      ),
    ),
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

  Widget _header(BuildContext context, String counter, {required bool compact, required double maxHeight}) {
    final palette = CampusPalette.of(context);
    final theme = Theme.of(context).textTheme;
    // 玻璃面板直接叠在任意明暗的原画上，次要字也使用高对比度的正文色。
    final bookStyle = theme.bodySmall!.copyWith(color: palette.onSurface, height: 1.25);
    final chapterStyle = theme.titleMedium!.copyWith(color: palette.onSurface, height: 1.25);
    final chapter = _reader.session?.chapter.name.replaceAll(_lineBreaks, ' ') ?? '';
    final width = campusTextWidth(context, _widestCounter, style: _digitsStyle(context)).ceilToDouble() +
        CampusGap.large + 2;
    return CampusOverlayGlass(
      radius: CampusGap.section,
      floating: true,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: CampusGap.tight),
        child: ValueListenableBuilder(
          valueListenable: widget.bookTitle,
          builder: (context, value, _) => LayoutBuilder(
            builder: (context, bounds) {
              final book = value.replaceAll(_lineBreaks, ' ');
              // 用总页数预留最宽页码，拖过十位、百位时标题与滑轨都不会跳动。
              final centerWidth = bounds.maxWidth - kMinInteractiveDimension * 2 - (_reader.incognito ? 22 : 0);
              final remaining = centerWidth - width - CampusGap.small - _padding.horizontal;
              final stacked = counter.isNotEmpty && (compact
                  ? remaining < kMinInteractiveDimension * 2
                  : campusTextWidth(context, book, style: bookStyle) > remaining ||
                      campusTextWidth(context, chapter, style: chapterStyle) + 16 + CampusGap.hairline > remaining);
              // 底栏已预留滑轨和操作行。紧凑顶栏还要计入两行标题和页码实际折行的高度。
              bool needsSingleLine() {
                if (!maxHeight.isFinite) return false;
                final bookHeight = book.isEmpty ? 0.0 : campusTextHeight(context, book, style: bookStyle);
                final chapterHeight = math.max(16.0, campusTextHeight(context, chapter, style: chapterStyle));
                var needed = _padding.vertical +
                    math.max(kMinInteractiveDimension, bookHeight + chapterHeight + _padding.vertical);
                if (stacked) {
                  final room = centerWidth - 2 * CampusGap.small;
                  if (room <= 0) return true;
                  final height = _wrappedHeight(context, _widestCounter, _digitsStyle(context), room);
                  needed += math.max(kMinInteractiveDimension, height + 2 * CampusGap.tight) + CampusGap.small;
                }
                return needed > maxHeight;
              }

              final inline = needsSingleLine();
              final title = _title(
                context, book, chapter, bookStyle, chapterStyle,
                compact: compact,
                inlineCounter: inline ? counter : null,
              );
              final controls = Row(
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
                      child: CampusIcon(CampusIcons.hatGlasses, semanticLabel: '无痕模式', size: 18, color: palette.attentionText),
                    ),
                  Expanded(child: stacked && !inline ? _counter(context, counter) : title),
                  if (counter.isNotEmpty && !stacked && !inline)
                    SizedBox(width: width, child: _counter(context, counter)),
                  _bookmark(palette),
                ],
              );
              if (inline) return controls;
              return Padding(
                padding: const EdgeInsets.symmetric(vertical: CampusGap.hairline),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    controls,
                    if (stacked)
                      Padding(
                        padding: const EdgeInsets.fromLTRB(CampusGap.small, 0, CampusGap.small, CampusGap.small),
                        child: title,
                      ),
                  ],
                ),
              );
            },
          ),
        ),
      ),
    );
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
              showCampusToast(context, _reader.bookmark ? '已添加书签' : '已取消书签');
            }
          },
  );

  Widget _menu<T>({
    required String label,
    required IconData icon,
    required List<CampusMenuItem<T>> items,
    required T selected,
    required Future<void> Function(T) save,
  }) => Builder(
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
  );

  Widget _chapter({required bool right}) {
    final forward = right != (_reader.mode == MangaReadingMode.rtl);
    final target = forward ? _reader.session?.next : _reader.session?.previous;
    return IconButton(
      constraints: _buttonBounds,
      tooltip: forward ? '下一章' : '上一章',
      icon: CampusIcon(right ? CampusIcons.next : CampusIcons.previous),
      onPressed: _reader.loading || target == null
          ? null
          : () {
              _reader.pauseAutoScroll();
              _reader.changeChapter(forward);
            },
    );
  }

  Widget _actions(BuildContext context, {required bool compact}) {
    final shifted = _reader.book.doublePageShift;
    final actions = <Widget>[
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
      if (MangaReaderLayout.usesDoublePages(_reader, MediaQuery.sizeOf(context)))
        Semantics(
          toggled: shifted,
          child: IconButton(
            constraints: _buttonBounds,
            tooltip: '双页纠偏',
            icon: CampusIcon(CampusIcons.images, color: shifted ? CampusPalette.of(context).primary : null),
            onPressed: () {
              _reader.pauseAutoScroll();
              _reader.updateBook(_reader.book.copyWith(doublePageShift: !shifted));
            },
          ),
        ),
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
    if (!compact) {
      return Wrap(alignment: WrapAlignment.spaceEvenly, runSpacing: CampusGap.tight, children: actions);
    }
    final row = Row(mainAxisAlignment: MainAxisAlignment.spaceEvenly, children: actions);
    return SizedBox(
      height: kMinInteractiveDimension,
      child: LayoutBuilder(
        builder: (context, bounds) => bounds.maxWidth >= actions.length * kMinInteractiveDimension
            ? row
            : SingleChildScrollView(scrollDirection: Axis.horizontal, child: row),
      ),
    );
  }

  Widget _horizontalProgress(int page, {required bool compact}) => LayoutBuilder(
    builder: (context, bounds) {
      final rtl = _reader.mode == MangaReadingMode.rtl;
      final count = _reader.pageCount;
      final style = _digitsStyle(context);
      // 两端按总页数预留相同宽度，拖动跨过十位、百位时滑轨和触点不动。
      final width = campusTextWidth(context, '$count', style: style).ceilToDouble();
      // 实色档 Material 滑杆两端光圈各占 24dp，扣除后至少还要有一指宽的有效行程。
      final spacing = compact ? CampusGap.tight : CampusGap.small;
      final split = width * 2 + kMinInteractiveDimension * 2 + spacing * 2 > bounds.maxWidth;
      final stackedEndpoints = split && width * 2 + CampusGap.small > bounds.maxWidth;
      final leftValue = rtl ? count : page + 1;
      final rightValue = rtl ? page + 1 : count;
      final track = _slider(vertical: false);
      if (compact && split) {
        // 顶栏已实时显示页码。余高放不下端点时保留整条滑轨及其触区。
        final line = campusTextHeight(context, '$count', style: style);
        final needed = kMinInteractiveDimension + line * (stackedEndpoints ? 2 : 1);
        if (needed > bounds.maxHeight || width > bounds.maxWidth) return track;
      }
      if (stackedEndpoints) {
        return Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Align(alignment: Alignment.centerLeft, child: Text('$leftValue', style: style)),
            Align(alignment: Alignment.centerRight, child: Text('$rightValue', style: style)),
            track,
          ],
        );
      }
      Widget endpoint(int value, TextAlign align) => split
          ? Text('$value', style: style, textAlign: align)
          : SizedBox(width: width, child: Text('$value', style: style, textAlign: align, maxLines: 1));
      final row = Row(
        textDirection: TextDirection.ltr,
        mainAxisAlignment: MainAxisAlignment.spaceBetween,
        spacing: spacing,
        children: [
          endpoint(leftValue, TextAlign.start),
          if (!split) Expanded(child: track),
          endpoint(rightValue, TextAlign.end),
        ],
      );
      return split ? Column(mainAxisSize: MainAxisSize.min, children: [row, track]) : row;
    },
  );

  static bool _wideFooter(double width) => width >= 520;

  static double _minimumFooterHeight(double width) =>
      _padding.vertical + (_wideFooter(width) ? 1 : 2) * kMinInteractiveDimension;

  Widget _footer(BuildContext context, BoxConstraints bounds, String counter, int page, {
    required bool vertical,
    required bool compact,
  }) {
    // 宽屏把章节、进度与快捷项排成一行，给横屏的画布和竖向滑杆留空间。
    final singleRow = _wideFooter(bounds.maxWidth);
    final extra = math.max(0.0, bounds.maxHeight - _minimumFooterHeight(bounds.maxWidth));
    final progress = ConstrainedBox(
      constraints: compact && !vertical
          ? BoxConstraints(minHeight: kMinInteractiveDimension, maxHeight: kMinInteractiveDimension + extra)
          : const BoxConstraints(),
      child: Row(
        textDirection: TextDirection.ltr,
        children: [
          _chapter(right: false),
          Expanded(
            child: vertical ? _counter(context, counter) : _horizontalProgress(page, compact: compact),
          ),
          _chapter(right: true),
        ],
      ),
    );
    final actions = _actions(context, compact: compact);
    return CampusSmartReachAnchor(
      defaultAlignment: Alignment.bottomCenter,
      child: ConstrainedBox(
        constraints: BoxConstraints(maxWidth: singleRow ? 640 : 360),
        child: CampusToastAnchor(
          child: CampusOverlayGlass(
            radius: CampusGap.section,
            floating: true,
            child: Padding(
              padding: _padding,
              child: singleRow
                  ? Row(
                      children: [
                        Expanded(child: progress),
                        Expanded(child: actions),
                      ],
                    )
                  : Column(
                      mainAxisSize: MainAxisSize.min,
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [progress, actions],
                    ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _previewBubble(String counter) => LayoutBuilder(
    builder: (context, bounds) {
      // 上下栏、气泡底距和竖轨避让已由外层扣除。标准字号也放不下时只保留栏内实时页码。
      final width = bounds.maxWidth - CampusGap.large * 2;
      if (width <= 0) return const SizedBox.shrink();
      final title = Theme.of(context).textTheme.titleMedium!.copyWith(fontFeatures: _digits);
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
            padding: EdgeInsets.symmetric(horizontal: CampusGap.large, vertical: inset),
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
    if (height < 360 + growth.clamp(0.0, double.infinity)) {
      return MediaQuery.withClampedTextScaling(
        maxScaleFactor: 1.3,
        child: Builder(builder: (context) => _bars(context, compact: true)),
      );
    }
    return _bars(context, compact: false);
  }

  Widget _bars(BuildContext context, {required bool compact}) {
    final visibility = CampusOverlayReveal.maybeOf(context) ?? kAlwaysCompleteAnimation;
    Widget slide(double dy, Widget child) => SlideTransition(
      position: visibility.drive(Tween(begin: Offset(0, dy), end: Offset.zero)),
      child: child,
    );
    final position = _reader.preferences.progressPosition;
    final vertical = position != MangaProgressPosition.horizontal;
    final page = _preview == null ? _reader.pageIndex : _pageAt(_preview!);
    final counter = _reader.pageCount == 0 ? '' : '${page + 1} / ${_reader.pageCount}';
    final safe = MediaQuery.viewPaddingOf(context);
    final gesture = MediaQuery.systemGestureInsetsOf(context);
    // 按安全区和顶栏布局后的实际余高安排底栏与预览。
    Widget belowHeader(BuildContext context, BoxConstraints bounds) {
      return Column(
        children: [
          Expanded(
            child: Stack(
              fit: StackFit.expand,
              children: [
                if (vertical)
                  Align(
                    alignment: position == MangaProgressPosition.verticalLeft ? Alignment.centerLeft : Alignment.centerRight,
                    child: Padding(
                      padding: EdgeInsets.fromLTRB(gesture.left, CampusGap.small, gesture.right, CampusGap.small),
                      child: CampusOverlayGlass(radius: CampusGap.section, floating: true, child: _slider(vertical: true)),
                    ),
                  ),
                // 只收窄预览区域。竖向滑轨侧避开系统手势、滑轨本身，再留一指宽。
                if (_preview != null)
                  IgnorePointer(
                    child: Align(
                      alignment: Alignment.bottomCenter,
                      child: Padding(
                        padding: EdgeInsets.only(
                          left: position == MangaProgressPosition.verticalLeft ? gesture.left + 2 * kMinInteractiveDimension : 0,
                          right: position == MangaProgressPosition.verticalRight ? gesture.right + 2 * kMinInteractiveDimension : 0,
                          bottom: CampusGap.small,
                        ),
                        child: _previewBubble(counter),
                      ),
                    ),
                  ),
              ],
            ),
          ),
          slide(.35, _footer(context, bounds, counter, page, vertical: vertical, compact: compact)),
        ],
      );
    }

    return Padding(
      padding: safe + const EdgeInsets.all(CampusGap.small),
      child: LayoutBuilder(
        builder: (context, bounds) {
          final headerHeight = compact && !vertical
              ? bounds.maxHeight - _minimumFooterHeight(bounds.maxWidth)
              : double.infinity;
          return Column(
            children: [
              slide(-.35, _header(context, vertical ? '' : counter, compact: compact, maxHeight: headerHeight)),
              Expanded(child: LayoutBuilder(builder: belowHeader)),
            ],
          );
        },
      ),
    );
  }
}

class _ReaderChapters extends StatefulWidget {
  const _ReaderChapters({required this.service, required this.current});

  final MangaService service;
  final MangaChapterRecord current;

  @override
  State<_ReaderChapters> createState() => _ReaderChaptersState();
}

class _ReaderChaptersState extends State<_ReaderChapters> {
  bool _descending = false;

  @override
  Widget build(BuildContext context) {
    final filter = MangaChapterFilter(
      sort: MangaChapterSort.number,
      includeExcluded: true,
      descending: _descending,
    );
    return CampusSheetPanel(
      child: MangaPagedList<MangaChapterRecord>(
        service: widget.service,
        shrinkWrap: true,
        searching: false,
        hint: '',
        filter: _descending,
        header: Padding(
          padding: const EdgeInsets.symmetric(horizontal: CampusGap.large),
          child: Row(
            children: [
              Expanded(
                child: Text('章节目录', style: Theme.of(context).textTheme.titleLarge),
              ),
              IconButton(
                tooltip: _descending ? '正序' : '倒序',
                icon: CampusIcon(_descending ? CampusIcons.arrowUp : CampusIcons.arrowDown),
                onPressed: () => setState(() => _descending = !_descending),
              ),
              IconButton(
                tooltip: '关闭',
                icon: const CampusIcon(CampusIcons.close),
                onPressed: () => Navigator.maybePop(context),
              ),
            ],
          ),
        ),
        load: (_, offset, limit) => widget.service.workspace.chapters(
          widget.current.mangaId,
          filter: filter,
          offset: offset,
          limit: limit,
        ),
        sliverBuilder: (context, chapters) => SliverList.builder(
          itemCount: chapters.length,
          itemBuilder: (context, index) => _row(context, chapters[index]),
        ),
        emptyBuilder: (_, _) => const Center(child: Text('暂无章节')),
      ),
    );
  }

  Widget _row(BuildContext context, MangaChapterRecord chapter) {
    final current = widget.current.id == chapter.id;
    final palette = CampusPalette.of(context);
    final text = Theme.of(context).textTheme;
    final group = chapter.scanlatorLabel;
    final shape = RoundedRectangleBorder(
      borderRadius: BorderRadius.circular(CampusGap.large),
      side: current ? palette.selectedEdge() : BorderSide.none,
    );
    return Semantics(
      key: ValueKey('manga-reader-chapter-${chapter.id}'),
      button: true,
      selected: current,
      label: current ? '正在阅读' : chapter.read ? '已读' : '未读',
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: CampusGap.small, vertical: CampusGap.hairline),
        child: Material(
          shape: shape,
          color: campusSurfaceFill(context, selected: current),
          child: InkWell(
            customBorder: shape,
            onTap: () => Navigator.pop(context, chapter),
            child: Padding(
              padding: const EdgeInsets.all(CampusGap.medium),
              child: Row(
                spacing: CampusGap.small,
                children: [
                  CampusIcon(
                    current ? CampusIcons.course : chapter.read ? CampusIcons.check : CampusIcons.resume,
                    color: current ? palette.primary : palette.onSurfaceVariant,
                  ),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          chapter.name,
                          style: text.bodyLarge?.copyWith(
                            color: current ? palette.primary : chapter.read ? palette.onSurfaceVariant : palette.onSurface,
                          ),
                        ),
                        if (group.isNotEmpty)
                          Text(group, style: text.bodyMedium),
                      ],
                    ),
                  ),
                  if (chapter.bookmark)
                    CampusIcon(CampusIcons.bookmark, color: palette.attentionText, size: 18, semanticLabel: '已加书签'),
                  if (chapter.offline)
                    CampusIcon(CampusIcons.download, color: palette.onSurfaceVariant, size: 18, semanticLabel: '已离线'),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}
