import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';

import 'package:superxd/domain/campus_log.dart';
import 'package:superxd/domain/manga_library_models.dart';
import 'package:superxd/theme/campus_icons.dart';
import 'package:superxd/theme/campus_loading.dart';
import 'package:superxd/theme/campus_palette.dart';
import 'package:superxd/theme/campus_surface.dart';
import 'package:superxd/theme/campus_tokens.dart';
import 'package:superxd/theme/campus_transitions.dart';
import 'package:superxd/theme/dot_separated_text.dart';
import 'package:superxd/theme/scroll_edge_fade.dart';
import 'package:superxd/toolbox/manga/manga_service.dart';

// [人工决策-2026-12-30 22:21:23] 目录按当前章的查询排位直达，不从首章逐页加载。
/// 目录始终展示本书全部章节，临时换序不改变邻章规则或详情页筛选。
class MangaReaderChapters extends StatefulWidget {
  const MangaReaderChapters({super.key, required this.service, required this.current});

  final MangaService service;
  final MangaChapterRecord current;

  @override
  State<MangaReaderChapters> createState() => _MangaReaderChaptersState();
}

class _MangaReaderChaptersState extends State<MangaReaderChapters> {
  static const _page = 60;
  static const _window = 10 * _page;
  static const _target = 1 / 3;
  static const _button = BoxConstraints.tightFor(width: kMinInteractiveDimension, height: kMinInteractiveDimension);
  final _rows = <MangaChapterRecord>[];
  int _start = 0;
  int _total = 0;
  int _center = 0;
  int get _end => _start + _rows.length;
  double _anchor = _target;
  double? _height;
  var _before = GlobalKey();
  var _after = GlobalKey();
  var _scroll = ScrollController(keepScrollOffset: false);
  double? _correction;
  bool _descending = false;
  bool _replacing = false;
  bool _extending = false;
  bool _hasMoreAfter = false;
  bool _failed = false;
  int _generation = 0;
  late final _restore = widget.service.restoreRevision;

  MangaChapterFilter get _filter => MangaChapterFilter(
    sort: MangaChapterSort.number,
    includeExcluded: true,
    descending: _descending,
  );

  @override
  void initState() {
    super.initState();
    widget.service.addListener(_onService);
    _locate();
  }

  @override
  void dispose() {
    widget.service.removeListener(_onService);
    _scroll.dispose();
    super.dispose();
  }

  void _onService() {
    if (!mounted || _restore != widget.service.restoreRevision) return;
    if (_rows.isNotEmpty) _hasMoreAfter = true;
  }

  bool _valid(int generation) =>
      mounted && _generation == generation && _restore == widget.service.restoreRevision;

  void _locate({bool reverse = false, ({int id, double pixels})? visible}) {
    if (_restore != widget.service.restoreRevision) return;
    setState(() {
      _generation++;
      if (reverse) _descending = !_descending;
      _failed = false;
      _replacing = true;
      _extending = false;
    });
    unawaited(_firstWindow(_generation, visible));
  }

  Future<void> _firstWindow(int generation, ({int id, double pixels})? visible) async {
    final current = widget.current;
    final target = visible?.id ?? current.id;
    final workspace = widget.service.workspace;
    final filter = _filter;
    try {
      // 排位和首窗之间可能同步了目录。错位时再核对一次，绝不把相邻章当作当前章。
      for (var attempt = 0; attempt < 2; attempt++) {
        final (:rank, :total) = await workspace.chapterRank(current.mangaId, target, filter: filter);
        if (!_valid(generation)) return;
        if (rank == null) break;
        final start = (rank - _page ~/ 3).clamp(0, math.max(0, total - _page)).toInt();
        final limit = math.min(total - start, _page);
        final rows = await workspace.chapters(current.mangaId, filter: filter, offset: start, limit: limit);
        if (!_valid(generation)) return;
        if (rows.length != limit || rows[rank - start].id != target ||
            rows.any((row) => row.mangaId != current.mangaId)) {
          continue;
        }
        setState(() {
          _start = start;
          _total = total;
          _rows
            ..clear()
            ..addAll(rows);
          _hasMoreAfter = start + rows.length < total;
          _replacing = false;
          _recenter(rank, pixels: visible?.pixels);
        });
        return;
      }
      throw StateError('无法定位当前章');
    } catch (error, stack) {
      campusLog('[MangaReader] action=locateChapter errorType=${error.runtimeType}\n$stack');
      if (_valid(generation)) setState(() => _failed = true);
    }
  }

  void _recenter(int rank, {double? pixels}) {
    _center = rank;
    _anchor = rank == 0 ? 0 : _target;
    _before = GlobalKey();
    _after = GlobalKey();
    if (pixels == null) {
      _correction = null;
      _scroll.dispose();
      _scroll = ScrollController(keepScrollOffset: false)..addListener(_nearEdge);
    } else {
      // 换窗保留 Scrollable 与当前拖动。下一次排版只校正原点，期间新增的滚动量照常生效。
      _correction = pixels - _scroll.offset;
    }
  }

  void _nearEdge() {
    if (_replacing || _extending || _failed || !_scroll.hasClients) return;
    final position = _scroll.position;
    if (!position.hasContentDimensions) return;
    final before = _start > 0 && position.extentBefore < 300;
    if (!before && (!_hasMoreAfter || position.extentAfter >= 300)) return;
    _extending = true;
    unawaited(_extend(_generation, before));
  }

  Future<void> _extend(int generation, bool before) async {
    final start = before ? math.max(0, _start - _page) : _end;
    final limit = before ? _start - start + 1 : _page + 1;
    try {
      // 书架更新不一定推进恢复代次。多读一行核对章号与同号排序主键；向后补页不按旧总数截断。
      final boundary = before ? _rows.first : _rows.last;
      final rows = await widget.service.workspace.chapters(
        widget.current.mangaId,
        filter: _filter,
        offset: before ? start : start - 1,
        limit: limit,
      );
      if (!_valid(generation)) return;
      final overlap = before ? rows.lastOrNull : rows.firstOrNull;
      final ids = {for (final row in _rows) row.id}..remove(boundary.id);
      if ((before ? rows.length != limit : rows.isEmpty) || overlap?.id != boundary.id ||
          overlap?.chapterNumber != boundary.chapterNumber ||
          rows.any((row) => row.mangaId != widget.current.mangaId || !ids.add(row.id))) {
        await WidgetsBinding.instance.endOfFrame;
        if (_valid(generation)) _locate(visible: _visibleRow());
        return;
      }
      final batch = before ? rows.sublist(0, rows.length - 1) : rows.sublist(1);
      final moreAfter = !before && rows.length == _page + 1;
      if (!before && batch.isEmpty) {
        setState(() {
          _hasMoreAfter = false;
          _total = _end;
        });
        _extending = false;
        return;
      }
      final trim = _rows.length + batch.length > _window;
      if (trim) {
        // 查询可能先于本次滚动的排版返回，等可见行的坐标更新再记录锚点。
        await WidgetsBinding.instance.endOfFrame;
        if (!_valid(generation)) return;
      }
      final visible = trim ? _visibleRow() : null;
      if (trim && visible == null) {
        // 大幅弹性越界时可能整屏无行。等待下一次滚动，不在空白帧重复查询。
        _extending = false;
        return;
      }
      setState(() {
        // 慢查询期间可能已经滚回另一端。不能淘汰用户正在看的页。
        if (visible != null) {
          final index = _rows.indexWhere((row) => row.id == visible.id);
          if (index < 0 || (before ? index >= _rows.length - _page : index < _page)) return;
          _recenter(_start + index, pixels: visible.pixels);
          if (before) {
            _rows.removeRange(_rows.length - _page, _rows.length);
            _hasMoreAfter = true;
          } else {
            _rows.removeRange(0, _page);
            _start += _page;
          }
        }
        if (before) {
          _rows.insertAll(0, batch);
          _start = start;
        } else {
          _rows.addAll(batch);
          _hasMoreAfter = moreAfter;
          _total = moreAfter ? math.max(_total, _end + 1) : _end;
        }
      });
      // 新窗口排版前 extent 仍然属于旧窗口，不能据此再补一页。
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (_valid(generation)) _extending = false;
      });
    } catch (error, stack) {
      campusLog('[MangaReader] action=extendDirectory errorType=${error.runtimeType}\n$stack');
      if (_valid(generation)) {
        setState(() {
          _extending = false;
          _failed = true;
        });
      }
    }
  }

  // 换窗或边界错位时查看实际布局的行。章名和汉化组可换行，行号不能换算像素。
  ({int id, double pixels})? _visibleRow() {
    ({int id, double pixels})? nearest;
    for (final key in [_before, _after]) {
      final list = key.currentContext?.findRenderObject() as RenderSliverList?;
      if (list == null || !list.attached || list.geometry?.visible != true) continue;
      final viewport = RenderAbstractViewport.of(list);
      final height = _scroll.position.viewportDimension;
      for (var child = list.firstChild; child != null; child = list.childAfter(child)) {
        final top = child.localToGlobal(Offset.zero, ancestor: viewport).dy;
        if (top >= height || top + child.size.height <= 0) continue;
        final pixels = height * _target - top;
        if (nearest != null && nearest.pixels.abs() <= pixels.abs()) continue;
        final index = list.indexOf(child);
        final rank = key == _before ? _center - 1 - index : _center + index;
        nearest = (id: _rows[rank - _start].id, pixels: pixels);
      }
    }
    return nearest;
  }

  // center 两侧的空白不会自动夹紧。按实际内容把首尾贴边，短目录同时收高。
  void _fit(double available) {
    final before = (_before.currentContext?.findRenderObject() as RenderSliverList?)?.geometry;
    final after = (_after.currentContext?.findRenderObject() as RenderSliverList?)?.geometry;
    if (before == null || after == null) return;
    final height = math.min(available, before.scrollExtent + after.scrollExtent);
    if (height <= 0) return;
    final cap = height < available ? height : null;
    final anchor = math.min(before.scrollExtent, math.max(height * _target, height - after.scrollExtent)) / height;
    if (((_height ?? available) - height).abs() > .01 || (_anchor - anchor).abs() * height > .01) {
      setState(() {
        _height = cap;
        _anchor = anchor;
      });
    }
  }

  Widget _list(BuildContext context, BoxConstraints bounds) {
    final generation = _generation;
    final scroll = _scroll;
    if (_correction case final correction?) {
      _correction = null;
      scroll.position.correctBy(correction);
    }
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!_valid(generation) || _scroll != scroll || !scroll.hasClients || _replacing) return;
      _fit(bounds.maxHeight);
      _nearEdge();
    });
    Widget row(int rank) => IndexedSemantics(
      index: rank,
      child: _row(_rows[rank - _start], generation),
    );
    return SizedBox(
      height: _height,
      child: CampusScrollFade(
        child: CustomScrollView(
          key: ObjectKey(scroll),
          controller: scroll,
          center: _after,
          anchor: _anchor,
          semanticChildCount: _total,
          slivers: [
            SliverList.builder(
              key: _before,
              itemCount: _center - _start,
              addSemanticIndexes: false,
              itemBuilder: (_, i) => row(_center - 1 - i),
            ),
            SliverList.builder(
              key: _after,
              itemCount: _end - _center,
              addSemanticIndexes: false,
              itemBuilder: (_, i) => row(_center + i),
            ),
          ],
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) => CampusSheetPanel(
    child: Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: CampusGap.large),
          child: Row(
            children: [
              Expanded(child: Text('章节目录', style: Theme.of(context).textTheme.titleLarge)),
              IconButton(
                tooltip: '回到当前',
                constraints: _button,
                icon: const CampusIcon(CampusIcons.jumpToday),
                onPressed: _locate,
              ),
              IconButton(
                tooltip: _descending ? '正序' : '倒序',
                constraints: _button,
                icon: CampusIcon(_descending ? CampusIcons.arrowUp : CampusIcons.arrowDown),
                onPressed: () => _locate(reverse: true),
              ),
              IconButton(
                tooltip: '关闭',
                constraints: _button,
                icon: const CampusIcon(CampusIcons.close),
                onPressed: () => Navigator.maybePop(context),
              ),
            ],
          ),
        ),
        Flexible(
          child: Stack(
            alignment: Alignment.center,
            children: [
              if (_rows.isNotEmpty)
                CampusReloadGuard(loading: _replacing, child: LayoutBuilder(builder: _list))
              else if (!_failed)
                const Padding(
                  padding: EdgeInsets.symmetric(vertical: CampusGap.section),
                  child: CampusLoading(label: '加载中', inline: true),
                ),
              if (_failed)
                FilledButton.icon(
                  onPressed: _locate,
                  icon: const CampusIcon(CampusIcons.sync),
                  label: const Text('重新加载目录'),
                ),
            ],
          ),
        ),
      ],
    ),
  );

  Widget _row(MangaChapterRecord chapter, int generation) {
    final current = chapter.id == widget.current.id;
    final palette = CampusPalette.of(context);
    final text = Theme.of(context).textTheme;
    final color = current ? palette.primary : chapter.read ? palette.onSurfaceVariant : palette.onSurface;
    final group = chapter.scanlatorLabel;
    final details = [
      if (group.isNotEmpty) group,
      if (!chapter.read && chapter.data.lastPageRead > 0) '读到第${chapter.data.lastPageRead + 1}页',
    ].join(' · ');
    return Semantics(
      key: ValueKey('manga-reader-chapter-${chapter.id}'),
      button: true,
      selected: current,
      label: current ? '正在阅读' : chapter.read ? '已读' : '未读',
      child: CampusSurface(
        selected: current,
        radius: CampusGap.large,
        margin: const EdgeInsets.symmetric(horizontal: CampusGap.small, vertical: CampusGap.hairline),
        padding: const EdgeInsets.all(CampusGap.medium),
        onTap: () {
          if (_valid(generation) && !_replacing && ModalRoute.isCurrentOf(context) == true) {
            Navigator.pop(context, (chapter: chapter, revision: _restore));
          }
        },
        child: Row(
          spacing: CampusGap.small,
          children: [
            SizedBox.square(
              dimension: CampusGap.section,
              child: current || chapter.read
                  ? CampusIcon(current ? CampusIcons.course : CampusIcons.check, color: color)
                  : Center(
                      child: Container(
                        width: CampusGap.small,
                        height: CampusGap.small,
                        decoration: BoxDecoration(shape: BoxShape.circle, color: palette.unreadMark),
                      ),
                    ),
            ),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(chapter.name, style: text.bodyLarge?.copyWith(color: color)),
                  if (details.isNotEmpty)
                    DotSeparatedText(details, style: text.bodyMedium?.copyWith(color: palette.onSurfaceVariant)),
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
    );
  }
}
