import 'dart:async';

import 'package:flutter/foundation.dart' show ValueListenable;
import 'package:flutter/material.dart';

import 'package:superxd/domain/manga_library_models.dart';
import 'package:superxd/domain/manga_models.dart';
import 'package:superxd/domain/manga_reader_models.dart';
import 'package:superxd/theme/campus_glass_controls.dart';
import 'package:superxd/theme/campus_glass_menu.dart';
import 'package:superxd/theme/campus_glass_surface.dart';
import 'package:superxd/theme/campus_icons.dart';
import 'package:superxd/theme/campus_palette.dart';
import 'package:superxd/theme/campus_smart_reach.dart';
import 'package:superxd/theme/campus_tokens.dart';
import 'package:superxd/theme/campus_transitions.dart';
import 'package:superxd/theme/campus_typesetting.dart';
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

  MangaReaderController get _reader => widget.controller;
  double? _preview;
  int? _pointer;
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
    // Cupertino 读屏调整不触发 onChangeEnd，普通拖动先让控件交回最终值。
    scheduleMicrotask(() {
      if (mounted && _pointer == null && _preview != null) _commit(_preview!);
    });
  }

  Widget _slider({required bool vertical}) {
    final count = _reader.pageCount;
    final available = count > 1 && !_reader.loading;
    final slider = Listener(
      onPointerDown: (event) {
        _pointer ??= event.pointer;
        _reader.pauseAutoScroll();
      },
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
        textDirection: !vertical && _reader.mode == MangaReadingMode.rtl ? TextDirection.rtl : TextDirection.ltr,
        child: CampusSlider(
          key: const ValueKey('manga-reader-progress'),
          value: _preview ?? (count > 1 ? _reader.pageIndex / (count - 1) : 0),
          label: '阅读进度',
          onChanged: !available
              ? null
              : (value) {
                  setState(() => _preview = value);
                  final target = _pageAt(value);
                  if (_lastPrefetched != target) {
                    _lastPrefetched = target;
                    _reader.prefetchPage(target);
                  }
                  if (_pointer == null) _finishPreview();
                },
          onChangeEnd: available ? _commit : null,
        ),
      ),
    );
    return vertical ? RotatedBox(quarterTurns: 1, child: slider) : slider;
  }

  Future<void> _showChapters() async {
    final chapter = _reader.session?.chapter;
    if (chapter == null || _reader.loading || ModalRoute.isCurrentOf(context) != true) return;
    _reader.pauseAutoScroll();
    final service = widget.service;
    final id = await showCampusSheet<int>(
      context: context,
      builder: (_) => _ReaderChapters(service: service, current: chapter),
    );
    if (mounted && id != null && _reader.session?.chapter.id == chapter.id) {
      await _reader.openChapter(id);
    }
  }

  Widget _title(TextTheme theme) {
    final palette = CampusPalette.of(context);
    final chapterName = _reader.session?.chapter.name ?? '';
    return Semantics(
      button: true,
      child: Tooltip(
        message: '章节目录',
        child: InkWell(
          borderRadius: BorderRadius.circular(CampusGap.large),
          onTap: _showChapters,
          child: ConstrainedBox(
            constraints: const BoxConstraints(minHeight: 44),
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: CampusGap.tight, vertical: CampusGap.hairline),
              child: Align(
                alignment: Alignment.centerLeft,
                child: ValueListenableBuilder(
                  valueListenable: widget.bookTitle,
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.center,
                    children: [
                      Flexible(
                        child: Text(
                          chapterName,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: theme.titleMedium?.copyWith(fontWeight: FontWeight.w600, height: 1.25),
                        ),
                      ),
                      if (chapterName.isNotEmpty) ...[
                        const SizedBox(width: CampusGap.hairline),
                        Padding(
                          padding: const EdgeInsets.only(top: 1),
                          child: CampusIcon(CampusIcons.expand, size: 15, color: palette.onSurfaceVariant),
                        ),
                      ],
                    ],
                  ),
                  builder: (context, title, chapter) => Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      if (title.isNotEmpty)
                        Text(
                          title,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: theme.bodySmall?.copyWith(color: palette.onSurfaceVariant, height: 1.25),
                        ),
                      chapter!,
                    ],
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _header(BuildContext context, String counter) {
    final palette = CampusPalette.of(context);
    return CampusOverlayGlass(
      radius: CampusGap.section,
      floating: true,
      child: Padding(
        padding: _padding,
        child: Row(
          children: [
            IconButton(
              tooltip: '返回',
              constraints: const BoxConstraints(minWidth: 44, minHeight: 44),
              icon: const CampusIcon(CampusIcons.back),
              onPressed: widget.onBack,
            ),
            if (_reader.incognito)
              Padding(
                padding: const EdgeInsets.only(right: CampusGap.tight),
                child: CampusIcon(CampusIcons.hatGlasses, semanticLabel: '无痕模式', size: 18, color: palette.attentionText),
              ),
            Expanded(
              child: LayoutBuilder(
                builder: (context, bounds) {
                  final theme = Theme.of(context).textTheme;
                  final title = _title(theme);
                  if (counter.isEmpty) return title;
                  final style = theme.bodyMedium?.copyWith(fontFeatures: _digits);
                  final pages = Text(counter, style: style, maxLines: 1, overflow: TextOverflow.ellipsis);
                  final count = _reader.pageCount;
                  final width = campusTextWidth(context, '$count / $count', style: style);
                  if (width + CampusGap.section * 3 > bounds.maxWidth) {
                    return Column(mainAxisSize: MainAxisSize.min, children: [title, pages]);
                  }
                  return Row(
                    spacing: CampusGap.small,
                    children: [
                      Expanded(child: title),
                      SizedBox(width: width, child: Align(alignment: Alignment.centerRight, child: pages)),
                    ],
                  );
                },
              ),
            ),
            const SizedBox(width: CampusGap.small),
            IconButton(
              tooltip: _reader.bookmark ? '取消书签' : '添加书签',
              constraints: const BoxConstraints(minWidth: 44, minHeight: 44),
              style: _reader.bookmark
                  ? ButtonStyle(backgroundColor: WidgetStatePropertyAll(palette.accent.withValues(alpha: .16)))
                  : null,
              icon: CampusIcon(CampusIcons.bookmark, color: _reader.bookmark ? palette.accentText : palette.onSurfaceVariant),
              onPressed: _reader.loading || _reader.session == null
                  ? null
                  : () async {
                      _reader.pauseAutoScroll();
                      final previous = _reader.bookmark;
                      final session = _reader.session;
                      await _reader.toggleBookmark();
                      if (context.mounted && session == _reader.session && previous != _reader.bookmark) {
                        showCampusToast(context, _reader.bookmark ? '已添加书签' : '已取消书签');
                      }
                    },
            ),
          ],
        ),
      ),
    );
  }

  Widget _menu<T>({
    required String label,
    required IconData icon,
    required List<CampusMenuItem<T>> items,
    required T selected,
    required Future<void> Function(T) save,
  }) => Builder(
    builder: (anchor) => IconButton(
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

  Widget _actions(BuildContext context) {
    final shifted = _reader.book.doublePageShift;
    return Wrap(
      alignment: WrapAlignment.spaceEvenly,
      runSpacing: CampusGap.tight,
      children: [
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
          selected: _reader.book.orientation,
          save: (choice) => _reader.updateBook(_reader.book.copyWith(orientation: choice)),
        ),
        if (MangaReaderLayout.usesDoublePages(_reader, MediaQuery.sizeOf(context)))
          Semantics(
            toggled: shifted,
            child: IconButton(
              tooltip: '双页纠偏',
              icon: CampusIcon(CampusIcons.images, color: shifted ? CampusPalette.of(context).primary : null),
              onPressed: () {
                _reader.pauseAutoScroll();
                _reader.updateBook(_reader.book.copyWith(doublePageShift: !shifted));
              },
            ),
          ),
        IconButton(
          tooltip: _reader.autoScrolling ? '暂停自动滚动' : '自动滚动',
          icon: CampusIcon(_reader.autoScrolling ? CampusIcons.pause : CampusIcons.resume),
          onPressed: _reader.loading ? null : _reader.toggleAutoScroll,
        ),
        IconButton(tooltip: '阅读设置', icon: const CampusIcon(CampusIcons.settings), onPressed: widget.onSettings),
      ],
    );
  }

  Widget _horizontalProgress(int page) => LayoutBuilder(
    builder: (context, bounds) {
      final rtl = _reader.mode == MangaReadingMode.rtl;
      final count = _reader.pageCount;
      final style = Theme.of(context).textTheme.bodyMedium?.copyWith(fontFeatures: _digits);
      // 两端按总页数预留相同宽度，拖动跨过十位、百位时滑轨和触点不动。
      final width = campusTextWidth(context, '$count', style: style).clamp(0.0, bounds.maxWidth / 4);
      Widget endpoint(int value) => SizedBox(
        width: width,
        child: FittedBox(fit: BoxFit.scaleDown, child: Text('$value', style: style, maxLines: 1)),
      );
      return Row(
        textDirection: TextDirection.ltr,
        spacing: bounds.maxWidth >= 128 ? CampusGap.small : CampusGap.tight,
        children: [
          endpoint(rtl ? count : page + 1),
          Expanded(child: _slider(vertical: false)),
          endpoint(rtl ? page + 1 : count),
        ],
      );
    },
  );

  Widget _footer(bool vertical, String counter, int page) => LayoutBuilder(
    builder: (context, bounds) {
      // 宽屏把章节、进度与快捷项排成一行，给横屏的画布和竖向滑杆留空间。
      final singleRow = bounds.maxWidth >= 520;
      final progress = Row(
        textDirection: TextDirection.ltr,
        children: [
          _chapter(right: false),
          Expanded(
            child: vertical
                ? Text(
                    counter,
                    maxLines: 1,
                    textAlign: TextAlign.center,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(fontFeatures: _digits),
                  )
                : _horizontalProgress(page),
          ),
          _chapter(right: true),
        ],
      );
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
                          Expanded(child: _actions(context)),
                        ],
                      )
                    : Column(
                        mainAxisSize: MainAxisSize.min,
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [progress, _actions(context)],
                      ),
              ),
            ),
          ),
        ),
      );
    },
  );

  @override
  Widget build(BuildContext context) {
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
    return Padding(
      padding: safe + const EdgeInsets.all(CampusGap.small),
      child: Column(
        children: [
          slide(-.35, _header(context, vertical ? '' : counter)),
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
                // 预览不挤压滑轨，保持手指位置与页码的映射稳定。
                if (_preview != null)
                  IgnorePointer(
                    child: Align(
                      alignment: Alignment.bottomCenter,
                      child: Padding(
                        padding: const EdgeInsets.only(bottom: CampusGap.small),
                        child: CampusOverlayGlass(
                          key: const ValueKey('manga-reader-scrub-preview'),
                          radius: CampusGap.section,
                          floating: true,
                          child: Padding(
                            padding: const EdgeInsets.symmetric(horizontal: CampusGap.large, vertical: CampusGap.small),
                            child: Text(
                              '第 $counter 页',
                              style: Theme.of(context).textTheme.titleMedium?.copyWith(fontFeatures: _digits),
                              maxLines: 1,
                            ),
                          ),
                        ),
                      ),
                    ),
                  ),
              ],
            ),
          ),
          slide(.35, _footer(vertical, counter, page)),
        ],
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
                child: Text('章节目录', style: Theme.of(context).textTheme.titleLarge, maxLines: 1, overflow: TextOverflow.ellipsis),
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
          color: current ? palette.selectedFill : Colors.transparent,
          child: InkWell(
            customBorder: shape,
            onTap: () => Navigator.pop(context, chapter.id),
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
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                          style: text.bodyLarge?.copyWith(
                            color: current ? palette.primary : chapter.read ? palette.onSurfaceVariant : palette.onSurface,
                          ),
                        ),
                        if (group.isNotEmpty)
                          Text(group, maxLines: 1, overflow: TextOverflow.ellipsis, style: text.bodyMedium),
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
