import 'dart:async';
import 'dart:io';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:image_picker/image_picker.dart';

import 'package:superxd/domain/campus_clock.dart';
import 'package:superxd/domain/campus_log.dart';
import 'package:superxd/domain/campus_platform.dart';
import 'package:superxd/domain/manga_library_models.dart';
import 'package:superxd/domain/manga_models.dart';
import 'package:superxd/domain/manga_reader_models.dart';
import 'package:superxd/domain/manga_remote_models.dart';
import 'package:superxd/domain/manga_workspace_port.dart';
import 'package:superxd/theme/campus_animated_list.dart';
import 'package:superxd/theme/campus_glass_button.dart';
import 'package:superxd/theme/campus_glass_controls.dart';
import 'package:superxd/theme/campus_glass_menu.dart';
import 'package:superxd/theme/campus_icons.dart';
import 'package:superxd/theme/campus_loading.dart';
import 'package:superxd/theme/campus_palette.dart';
import 'package:superxd/theme/campus_segmented.dart';
import 'package:superxd/theme/campus_smart_reach.dart';
import 'package:superxd/theme/campus_surface.dart';
import 'package:superxd/theme/campus_theme.dart';
import 'package:superxd/theme/campus_tokens.dart';
import 'package:superxd/theme/campus_transitions.dart';
import 'package:superxd/theme/campus_typesetting.dart';
import 'package:superxd/theme/dot_separated_text.dart';
import 'package:superxd/theme/scroll_edge_fade.dart';
import 'package:superxd/toolbox/manga/manga_category_picker.dart';
import 'package:superxd/toolbox/manga/manga_chapter_download.dart';
import 'package:superxd/toolbox/manga/manga_cover.dart';
import 'package:superxd/toolbox/manga/manga_service.dart';
import 'package:superxd/toolbox/manga/manga_share_sheet.dart';
import 'package:superxd/toolbox/manga/manga_trackers_page.dart';
import 'package:superxd/toolbox/manga/manga_ui.dart';
import 'package:superxd/toolbox/manga/reader/manga_reader_page.dart';
import 'package:superxd/toolbox/toolbox_runtime.dart';

class MangaDetailPage extends StatefulWidget {
  const MangaDetailPage({super.key, required this.runtime, required this.service, required this.mangaId});

  final ToolboxRuntime runtime;
  final MangaService service;
  final int mangaId;

  @override
  State<MangaDetailPage> createState() => _MangaDetailPageState();
}

enum _BookAction { writeback, deleteOffline, cover, resetCover }

enum _ChapterAction { read, bookmark, previous }

typedef _Chapters = ({int gap, List<MangaChapterRecord> items, bool more});

class _MangaDetailPageState extends State<MangaDetailPage> {
  static const _pageSize = 50;
  static const _retainedPages = 4;
  final _scroll = ScrollController();
  final _headerKey = GlobalKey();
  final _heroExtent = ValueNotifier<double>(0);
  final _heroVisible = ValueNotifier<bool>(true);
  static const _readingOrder = MangaChapterFilter(sort: MangaChapterSort.number);
  MangaWorkspacePort get _workspace => widget.service.workspace;
  MangaRecord? _book;
  MangaChapterRecord? _firstChapter;
  // 章节只保留视口附近的有限页，滑回已释放的页时再按偏移取数。
  final _pages = <int, _Chapters>{};
  int _count = 0;
  Object? _loadingPage;
  int? _failedPage;
  bool _hasNext = false;
  bool _busy = false;
  bool _failed = false;
  bool _expanded = false;
  String? _knockText;
  bool _refreshing = false;
  bool _batch = false;
  Set<int> _offline = {};
  bool get _connected => _book?.remoteInstanceId?.isNotEmpty == true;
  MangaChapterFilter _filter = _readingOrder;

  @override
  void initState() {
    super.initState();
    _scroll.addListener(_checkBackdrop);
    unawaited(_load());
  }

  @override
  void dispose() {
    _heroVisible.dispose();
    _heroExtent.dispose();
    _scroll.dispose();
    super.dispose();
  }

  void _checkBackdrop() {
    _heroVisible.value = !_scroll.hasClients || _scroll.offset < _heroExtent.value;
  }

  // 前后各多查一条，返回已释放的分页时仍能显示跨页缺章，不需要连带加载前一页。
  Future<_Chapters> _query(int start, MangaChapterFilter filter) async {
    final skip = start == 0 ? 0 : 1;
    final rows = await _workspace.chapters(
      widget.mangaId,
      offset: start - skip,
      limit: _pageSize + skip + 1,
      filter: filter,
    );
    return (
      gap: skip > 0 && rows.length > 1 ? mangaMissingChapters(rows.first, rows[1]) : 0,
      items: rows.skip(skip).take(_pageSize).toList(),
      more: rows.length > _pageSize + skip,
    );
  }

  Future<void> _load({bool reset = false, MangaChapterFilter? filter}) async {
    if (_busy) return;
    setState(() {
      _busy = true;
      _failed = false;
    });
    _loadingPage = null;
    final selected = filter ?? _filter;
    try {
      final book = await _workspace.manga(widget.mangaId);
      if (!mounted) return;
      if (book == null) {
        setState(() => _book = null);
        return;
      }
      if (campusIsOhos) {
        _knockText = null;
        try {
          _knockText = (await _workspace.buildPublicReadingList([book.id])).toPublicShareText();
        } catch (error, stack) {
          campusLog('[Manga] action=preparePublicBook errorType=${error.runtimeType}\n$stack');
        }
        if (!mounted) return;
      }
      final offline = book.remoteInstanceId == null ? <int>{} : {...await _workspace.offlineChapterIds(book.id)};
      if (!mounted) return;
      final pages = <int, _Chapters>{};
      var count = 0;
      var more = false;
      // 读完、改标记后，跨章进度与已读筛选可能改变。只重查首页和驻留页。
      final starts = <int>{0, if (!reset && filter == null) ..._pages.keys}.toList()..sort();
      for (final start in starts) {
        final page = await _query(start, selected);
        if (!mounted) return;
        if (page.items.isEmpty && start > 0) break;
        pages[start] = page;
        count = start + page.items.length;
        more = page.more;
        if (!more) break;
      }
      // 重读始终从第一话开始，不受当前列表倒序、只看书签或只看未读的影响。
      final finished = book.totalCount > 0 && book.unreadCount == 0;
      final first = finished && selected != _readingOrder
          ? (await _workspace.chapters(book.id, filter: _readingOrder, limit: 1)).firstOrNull
          : pages[0]!.items.firstOrNull;
      if (!mounted) return;
      setState(() {
        _book = book;
        _offline = offline;
        _filter = selected;
        _firstChapter = first;
        _pages
          ..clear()
          ..addAll(pages);
        if (_pages.length > _retainedPages) _pages.remove(0);
        _failedPage = null;
        _hasNext = more;
        _count = count;
      });
    } catch (error, stack) {
      campusLog('[Manga] action=detail errorType=${error.runtimeType}\n$stack');
      if (mounted) setState(() => _failed = true);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _page(int start) async {
    if (_busy || _loadingPage != null || _pages.containsKey(start) || start > _count) return;
    final request = _loadingPage = Object();
    try {
      final page = await _query(start, _filter);
      if (!mounted || _loadingPage != request) return;
      setState(() {
        _failedPage = null;
        _pages[start] = page;
        if (_pages.length > _retainedPages) {
          final farthest = _pages.keys.reduce((a, b) => (a - start).abs() > (b - start).abs() ? a : b);
          _pages.remove(farthest);
        }
        if (start == _count || !page.more) {
          _count = start + page.items.length;
          _hasNext = page.more;
        }
      });
    } catch (error, stack) {
      campusLog('[Manga] action=chapterPage errorType=${error.runtimeType}\n$stack');
      if (mounted && _loadingPage == request) setState(() => _failedPage = start);
    } finally {
      if (_loadingPage == request) _loadingPage = null;
    }
  }

  Future<void> _save(
    Future<void> Function() write,
    String message, {
    bool resetPage = false,
    MangaChapterFilter? filter,
  }) async {
    if (_busy) return;
    setState(() => _busy = true);
    final service = widget.service;
    try {
      await write();
      service.refresh();
    } catch (error, stack) {
      if (error case MangaRemoteException(challenge: final request?)) {
        service.setNeedsVerification(request.sourceId, true);
      }
      if (mounted) showMangaError(context, error, stack, message: mangaRemoteError(error, '操作失败，请重试'));
      return;
    } finally {
      if (mounted) setState(() => _busy = false);
    }
    if (!mounted) return;
    showCampusToast(context, message);
    await _load(reset: resetPage, filter: filter);
  }

  Future<void> _refresh(MangaRecord book) async {
    final service = widget.service;
    setState(() => _refreshing = true);
    try {
      await _save(
        () async {
          await mangaManualRead(
            context, widget.service.challengeBridge, widget.runtime.displayOrientation,
            () => _workspace.refreshRemoteManga(book.id),
            saveSession: _workspace.saveSourceSession,
          );
          service.setNeedsVerification(book.remoteInstanceId!, false);
        },
        '章节已刷新',
        resetPage: true,
      );
    } finally {
      if (mounted) setState(() => _refreshing = false);
    }
  }

  Future<void> _downloadUnread() async {
    if (_busy || _batch) return;
    setState(() => _batch = true);
    try {
      final ids = <int>{};
      final queued = await _workspace.downloads();
      final available = MangaDownloadPreferences.maxTasks - queued.length;
      final skip = {
        ...await _workspace.offlineChapterIds(widget.mangaId),
        for (final item in queued)
          if (item.status != MangaDownloadStatus.cancelled) item.chapterId,
      };
      var offset = 0;
      while (mounted && ids.length < available) {
        final page = await _workspace.chapters(
          widget.mangaId,
          offset: offset,
          limit: _pageSize,
          filter: const MangaChapterFilter(sort: MangaChapterSort.number, unread: MangaFilter.include),
        );
        for (final chapter in page) {
          if (!skip.contains(chapter.id)) ids.add(chapter.id);
          if (ids.length == available) break;
        }
        if (page.length < _pageSize) break;
        offset += page.length;
      }
      if (!mounted || ModalRoute.isCurrentOf(context) != true) return;
      if (ids.isEmpty) {
        showCampusToast(context, available <= 0 ? '队列已满，请先清空已结束的下载' : '没有待下载的未读章节');
        return;
      }
      final ok = await showCampusConfirm(context, title: '下载未读章节？', message: '按话号顺序下载 ${ids.length} 章。', action: '下载');
      if (!mounted || !ok) return;
      await _workspace.enqueueDownloads(ids);
      if (mounted) showCampusToast(context, '已加入下载队列');
    } catch (error, stack) {
      if (mounted) showMangaError(context, error, stack, message: mangaRemoteError(error, '加入下载队列失败'));
    } finally {
      if (mounted) setState(() => _batch = false);
    }
  }

  Future<void> _deleteOffline() async {
    final ok = await showCampusConfirm(
      context,
      title: '删除全书离线？',
      message: '删除这本漫画的所有离线副本，保留阅读记录。',
      action: '删除',
      destructive: true,
    );
    if (mounted && ok) await _save(() => _workspace.deleteOfflineManga(widget.mangaId), '已删除离线副本');
  }

  Future<void> _menu(BuildContext anchor, MangaRecord book) async {
    final pick = widget.runtime.pickImage;
    MangaRemoteKind? enhanced;
    // 只在展开操作菜单时查询连接器类型，读取授权失败不阻止本机操作。
    if (book.remoteInstanceId != null) {
      try {
        _offline = {...await _workspace.offlineChapterIds(book.id)};
        final servers = await _workspace.remoteServers();
        enhanced = servers.where((s) => s.instanceId == book.remoteInstanceId && s.kind != MangaRemoteKind.opds).firstOrNull?.kind;
      } catch (error, stack) {
        campusLog('[Manga] action=enhancedAvailability errorType=${error.runtimeType}\n$stack');
      }
      if (!mounted || !anchor.mounted || _busy || _book != book) return;
    }
    if (enhanced == null && _offline.isEmpty && pick == null && !book.customCover) {
      showCampusToast(context, '暂无可用操作');
      return;
    }
    final action = await showCampusMenu<_BookAction>(
      anchor,
      items: [
        if (pick != null) const CampusMenuItem(value: _BookAction.cover, label: '自定义封面', icon: CampusIcons.image),
        if (enhanced case final provider?)
          CampusMenuItem(value: _BookAction.writeback, label: '回写 ${provider.label} 进度', icon: CampusIcons.send),
        if (_offline.isNotEmpty)
          const CampusMenuItem(value: _BookAction.deleteOffline, label: '删除全书离线', icon: CampusIcons.delete, destructive: true),
        if (book.customCover)
          const CampusMenuItem(value: _BookAction.resetCover, label: '重置封面', icon: CampusIcons.restore, destructive: true),
      ],
    );
    if (!mounted || action == null) return;
    switch (action) {
      case _BookAction.writeback:
        final ok = await showCampusConfirm(
          context,
          title: '回写 ${enhanced?.label} 进度？',
          message: '将最近阅读的章节与页码发送到已连接的书库，可能覆盖远端进度。',
          action: '确认回写',
        );
        if (mounted && ok) await _save(() => _workspace.syncEnhancedRemoteProgress(book.id), '已回写阅读进度');
      case _BookAction.deleteOffline:
        await _deleteOffline();
      case _BookAction.cover:
        if (pick == null) return;
        try {
          final image = await pick(source: ImageSource.gallery, maxSide: 1600, quality: 92);
          if (image == null) return;
          try {
            if (mounted) await _save(() => _workspace.setCover(book.id, File(image.path)), '封面已更新');
          } finally {
            await image.discard();
          }
        } catch (error, stack) {
          if (mounted) showMangaError(context, error, stack, message: '选图或清理临时图片失败');
        }
      case _BookAction.resetCover:
        final ok = await showCampusConfirm(context, title: '重置封面', message: '删除自定义封面，恢复原封面？', action: '重置', destructive: true);
        if (mounted && ok) await _save(() => _workspace.setCover(book.id, null), '已恢复原封面');
    }
  }

  Future<void> _favorite(MangaRecord book) async {
    if (book.favorite) {
      final ok = await showCampusConfirm(context, title: '移出书架', message: '保留本地文件、笔记和阅读记录。', action: '移出', destructive: true);
      if (mounted && ok) await _save(() => _workspace.setFavorite({book.id}, false), '已移出书架');
      return;
    }
    if (_busy) return;
    setState(() => _busy = true);
    final saved = await addMangaToLibrary(context, widget.service, book);
    if (!mounted) return;
    setState(() => _busy = false);
    if (saved) await _load();
  }

  Future<void> _track(MangaRecord book) async {
    await Navigator.push(
      context,
      CampusPageRoute<void>(builder: (_) => MangaBookTrackPage(service: widget.service, runtime: widget.runtime, book: book)),
    );
    if (mounted) await _load();
  }

  Future<void> _notes(MangaRecord book) async {
    var value = book.notes;
    var saving = false;
    final service = widget.service;
    final saved = await showCampusSheet<bool>(
      context: context,
      builder: (_) => StatefulBuilder(
        builder: (context, update) => PopScope(
          canPop: !saving,
          child: MangaSheet(
            title: '编辑笔记',
            child: Padding(
              padding: const EdgeInsets.fromLTRB(CampusGap.large, 0, CampusGap.large, CampusGap.large),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Flexible(
                    child: SingleChildScrollView(
                      padding: EdgeInsets.only(top: campusFieldGap(context)),
                      child: TextFormField(
                        initialValue: book.notes,
                        enabled: !saving,
                        autofocus: true,
                        minLines: 3,
                        maxLines: 8,
                        decoration: const InputDecoration(labelText: '笔记'),
                        onChanged: (text) => value = text,
                      ),
                    ),
                  ),
                  const SizedBox(height: CampusGap.medium),
                  CampusToastAnchor(
                    child: FilledButton(
                      style: campusProminent,
                      onPressed: saving
                          ? null
                          : () async {
                              if (value == book.notes) {
                                Navigator.pop(context, false);
                                return;
                              }
                              update(() => saving = true);
                              try {
                                await service.workspace.setNotes(book.id, value);
                                service.refresh();
                                if (context.mounted) Navigator.pop(context, true);
                              } catch (error, stack) {
                                if (!context.mounted) return;
                                update(() => saving = false);
                                showMangaError(context, error, stack, message: '笔记保存失败，请重试');
                              }
                            },
                      child: CampusBusyContent(
                        busy: saving,
                        icon: const CampusIcon(CampusIcons.check),
                        label: '保存',
                        busyLabel: '保存中',
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
    if (mounted && saved == true) {
      showCampusToast(context, '笔记已保存');
      await _load();
    }
  }

  Future<void> _categories(MangaRecord book) async {
    final saved = await pickMangaCategories(context, widget.service, {book.id: book.categoryIds});
    if (saved && mounted) await _load();
  }

  Future<void> _filterChapters(MangaRecord book) async {
    final result = await showCampusSheet<(MangaChapterFilter, Set<String>)>(
      context: context,
      builder: (_) => _ChapterFilterSheet(book: book, filter: _filter),
    );
    if (!mounted || result == null) return;
    final (filter, excluded) = result;
    if (excluded.length != book.excludedScanlators.length || !excluded.containsAll(book.excludedScanlators)) {
      await _save(() => _workspace.setExcludedScanlators(book.id, excluded), '汉化组已更新', resetPage: true, filter: filter);
    } else {
      await _load(filter: filter);
    }
  }

  void _read(int chapterId, {bool restart = false}) {
    if (_busy || ModalRoute.isCurrentOf(context) != true) return;
    Navigator.push(
      context,
      CampusPageRoute<void>(
        builder: (_) => MangaReaderPage(
          runtime: widget.runtime,
          service: widget.service,
          chapterId: chapterId,
          restart: restart,
          filter: restart ? _readingOrder : _filter,
          // 系统返回时进度写入可能晚于转场，等控制器收尾再回读当前分页。
          onClosed: () async {
            if (mounted) await _load();
          },
        ),
      ),
    );
  }

  Future<void> _preview(MangaChapterRecord chapter) async {
    final action = await showCampusSheet<_ChapterAction>(
      context: context,
      builder: (_) => _ChapterPreview(chapter: chapter),
    );
    if (!mounted || action == null) return;
    switch (action) {
      case _ChapterAction.read:
        if (chapter.read && chapter.data.lastPageRead > 0) {
          final confirmed = await showCampusConfirm(
            context,
            title: '标记未读？',
            message: '将重置本章阅读页码，保留历史和书签。',
            action: '标记未读',
            destructive: true,
          );
          if (!mounted || !confirmed) return;
        }
        await _save(
          () => _workspace.setChapter(chapter.id, read: !chapter.read),
          chapter.read ? '已标记未读' : '已标记已读',
        );
      case _ChapterAction.bookmark:
        await _save(
          () => _workspace.setChapter(chapter.id, bookmark: !chapter.bookmark),
          chapter.bookmark ? '已取消书签' : '已添加书签',
        );
      case _ChapterAction.previous:
        final ok = await showCampusConfirm(context, title: '标记此前已读', message: '按话号和图源顺序标记此前章节，跳过已排除的汉化组。', action: '标记已读');
        if (mounted && ok) {
          await _save(() => _workspace.markPreviousRead(chapter.id), '已标记此前章节');
        }
    }
  }

  @override
  Widget build(BuildContext context) {
    final book = _failed ? null : _book;
    final text = _knockText;
    return CampusKnockShareScope(
      enabled: text != null && !_busy && book != null,
      payloadKey: text,
      onActivate: () => CampusOhosShare.setKnockText(title: '漫画书单', text: text!),
      child: Scaffold(
        extendBodyBehindAppBar: true,
        appBar: AppBar(
          leading: IconButton(tooltip: '返回', icon: const CampusIcon(CampusIcons.back), onPressed: () => Navigator.pop(context)),
          actions: [
            if (book != null && _connected)
              CampusGlassCircleButton(
                label: _refreshing ? '刷新中' : '刷新章节',
                size: 44,
                onPressed: _busy || _batch ? null : () => _refresh(book),
                icon: _refreshing ? const CampusLoader(size: 20) : const CampusIcon(CampusIcons.sync),
              ),
            if (book != null)
              Builder(
                builder: (anchor) => CampusGlassCircleButton(
                  size: 44,
                  icon: _busy && !_refreshing ? const CampusLoader(size: 20) : const CampusIcon(CampusIcons.manage),
                  label: _busy ? '处理中' : '漫画操作',
                  onPressed: _busy || _batch ? null : () => _menu(anchor, book),
                ),
              ),
            const SizedBox(width: CampusGap.small),
          ],
        ),
        body: book != null
            ? _content(book)
            : Center(
                child: _failed
                    ? CampusLoadError(message: '加载漫画失败', onRetry: _load)
                    : _busy
                    ? const CampusLoading(label: '加载漫画')
                    : const Text('漫画不存在'),
              ),
      ),
    );
  }

  Widget _content(MangaRecord book) {
    final top = MediaQuery.paddingOf(context).top + kToolbarHeight;
    final width = MediaQuery.sizeOf(context).width;
    final buttonHeight = 52.0 + math.max(0.0, campusLineGrowth(context, style: Theme.of(context).textTheme.bodyLarge));
    final bottom = MediaQuery.paddingOf(context).bottom + CampusGap.medium;
    final hero = book.coverPath != null && !MediaQuery.highContrastOf(context);
    if (hero) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) return;
        final header = _headerKey.currentContext?.size;
        if (header != null) _heroExtent.value = top + header.height;
        _checkBackdrop();
      });
    }
    return Stack(
      fit: StackFit.expand,
      children: [
        if (hero)
          Positioned(
            left: 0,
            right: 0,
            top: 0,
            child: ValueListenableBuilder<double>(
              valueListenable: _heroExtent,
              builder: (context, extent, _) => extent == 0
                  ? const SizedBox.shrink()
                  : AnimatedBuilder(
                      animation: _scroll,
                      child: SizedBox(height: extent, child: MangaHeroBackdrop(path: book.coverPath)),
                      builder: (context, child) => Transform.translate(
                        offset: Offset(0, _scroll.hasClients ? -math.max(0.0, _scroll.offset) : 0),
                        child: child,
                      ),
                    ),
            ),
          ),
        SafeArea(
          top: false,
          bottom: false,
          child: Padding(
            padding: EdgeInsets.only(top: top),
            child: Center(
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 720),
                child: ValueListenableBuilder<bool>(
                  valueListenable: _heroVisible,
                  builder: (context, visible, child) => CampusScrollFade(
                    fogVeil: !hero || !visible,
                    bottom: bottom + buttonHeight,
                    child: child!,
                  ),
                  child: MangaChapterDownloads(
                    service: widget.service,
                    onDeleted: (id) => setState(() => _offline.remove(id)),
                    child: CustomScrollView(
                      controller: _scroll,
                      slivers: [
                        SliverToBoxAdapter(child: _header(book, width >= 411 ? 128 : 120)),
                        SliverToBoxAdapter(child: _description(book)),
                        SliverToBoxAdapter(child: _chapterTools(book)),
                        if (_count > 0)
                          SliverPadding(
                            padding: const EdgeInsets.symmetric(horizontal: CampusGap.large),
                            sliver: CampusSliverCard(sliver: _chapters()),
                          )
                        else
                          SliverToBoxAdapter(
                            child: Center(child: Text(_filtered ? '没有符合条件的章节' : '暂无章节')),
                          ),
                        SliverToBoxAdapter(child: SizedBox(height: bottom + buttonHeight + CampusGap.medium)),
                      ],
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
        Positioned(
          left: CampusGap.large,
          right: CampusGap.large,
          bottom: bottom,
          child: Center(
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 420),
              child: CampusToastAnchor(child: _primaryAction(book, buttonHeight)),
            ),
          ),
        ),
      ],
    );
  }

  bool get _filtered =>
      _filter.unread != MangaFilter.any || _filter.bookmarked != MangaFilter.any || _book!.excludedScanlators.isNotEmpty;

  Widget _primaryAction(MangaRecord book, double height) {
    final finished = book.totalCount > 0 && book.unreadCount == 0;
    final recent = !finished && _filter.unread == MangaFilter.any && _filter.bookmarked == MangaFilter.any
        ? book.recentChapterId
        : null;
    final start = recent ?? _firstChapter?.id;
    final resume = recent != null || (_firstChapter?.data.lastPageRead ?? 0) > 0;
    final verb = finished ? '重读' : resume ? '继续阅读' : '开始阅读';
    final number = recent != null ? book.recentChapterNumber : _firstChapter?.chapterNumber;
    final name = recent != null ? book.recentChapterName : _firstChapter?.name;
    final chapter = name?.isNotEmpty == true
        ? name
        : number != null && number.isFinite && number > 0
        ? '第 ${number.toString().replaceFirst(RegExp(r'\.0$'), '')} 章'
        : null;
    return SizedBox(
      height: height,
      width: double.infinity,
      child: FilledButton(
        style: campusProminent,
        onPressed: start == null || _busy ? null : () => _read(start, restart: finished),
        child: Row(
          mainAxisAlignment: MainAxisAlignment.center,
          spacing: CampusGap.small,
          children: [
            const CampusIcon(CampusIcons.resume, size: 20),
            Text(verb),
            if (!finished && resume && chapter != null)
              Flexible(child: Text(chapter, maxLines: 1, overflow: TextOverflow.ellipsis)),
          ],
        ),
      ),
    );
  }

  Widget _header(MangaRecord book, double width) {
    final data = book.data;
    final palette = CampusPalette.of(context);
    final text = Theme.of(context).textTheme;
    final status = data.status < 0 ? null : MangaStatus.values.elementAtOrNull(data.status);
    final creators = {
      if (data.author?.isNotEmpty == true) data.author!,
      if (data.artist?.isNotEmpty == true) data.artist!,
    };
    Widget action(String label, IconData icon, VoidCallback onTap, {bool selected = false}) {
      final color = selected ? palette.accentText : palette.onSurfaceVariant;
      return Expanded(
        child: Semantics(
          button: true,
          selected: selected,
          child: InkWell(
            borderRadius: BorderRadius.circular(12),
            onTap: _busy ? null : onTap,
            child: ConstrainedBox(
              constraints: const BoxConstraints(minHeight: 64),
              child: Column(
                mainAxisAlignment: MainAxisAlignment.center,
                spacing: CampusGap.tight,
                children: [
                  CampusIcon(icon, size: 22, color: color),
                  BalancedText(label, style: text.bodyMedium?.copyWith(color: color), textAlign: TextAlign.center),
                ],
              ),
            ),
          ),
        ),
      );
    }
    return Padding(
      key: _headerKey,
      padding: const EdgeInsets.fromLTRB(CampusGap.large, CampusGap.medium, CampusGap.large, 0),
      child: Column(
        spacing: CampusGap.medium,
        children: [
          Row(
            spacing: CampusGap.large,
            children: [
              Container(
                width: width,
                height: width * 1.5,
                decoration: BoxDecoration(
                  borderRadius: BorderRadius.circular(12),
                  boxShadow: [
                    BoxShadow(color: Colors.black.withValues(alpha: .18), blurRadius: 24, offset: const Offset(0, 8)),
                  ],
                ),
                child: MangaCoverTile(path: book.coverPath),
              ),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  spacing: CampusGap.small,
                  children: [
                    Text(
                      book.title,
                      maxLines: 3,
                      overflow: TextOverflow.ellipsis,
                      style: text.titleLarge?.copyWith(fontSize: CampusFontSize.dialogTitle),
                    ),
                    if (creators.isNotEmpty)
                      Text(creators.join('、'), maxLines: 2, overflow: TextOverflow.ellipsis, style: text.bodyMedium),
                    DotSeparatedText(
                      [
                        if (status != null && status != MangaStatus.unknown) mangaStatusLabel(status),
                        book.sourceName,
                        if (data.language?.isNotEmpty ?? false) data.language!,
                      ].join(' · '),
                      style: text.bodyMedium,
                    ),
                  ],
                ),
              ),
            ],
          ),
          Material(
            type: MaterialType.transparency,
            child: Row(
              children: [
                action(book.favorite ? '已入架' : '加入书架', CampusIcons.favorite, () => _favorite(book), selected: book.favorite),
                action('分类', CampusIcons.tags, () => _categories(book), selected: book.categoryIds.isNotEmpty),
                action('追踪', CampusIcons.bookmark, () => _track(book), selected: book.tracks.isNotEmpty),
                action('分享', CampusIcons.share, () => showCampusSheet<void>(
                  context: context,
                  builder: (_) => MangaShareListSheet(service: widget.service, runtime: widget.runtime, mangaId: book.id),
                )),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _description(MangaRecord book) {
    final description = book.data.description?.trim() ?? '';
    final genres = book.data.genre;
    final text = Theme.of(context).textTheme.bodyMedium;
    final palette = CampusPalette.of(context);
    return Padding(
      padding: const EdgeInsets.fromLTRB(CampusGap.large, CampusGap.medium, CampusGap.large, 0),
      child: LayoutBuilder(
        builder: (context, bounds) {
          final painter = campusTextPainter(context, description, style: text, maxLines: 3, maxWidth: bounds.maxWidth);
          var overflow = painter.didExceedMaxLines;
          painter.dispose();
          final tags = <Widget>[];
          var free = bounds.maxWidth;
          for (final genre in genres) {
            final width = campusTextWidth(context, genre, style: text) + 2 * CampusGap.medium;
            if (width > free && tags.isNotEmpty) {
              overflow = true;
              if (!_expanded) break;
            }
            free -= width + CampusGap.small;
            tags.add(Container(
              constraints: const BoxConstraints(minHeight: 28),
              decoration: ShapeDecoration(color: palette.surfaceSelected, shape: const StadiumBorder()),
              padding: const EdgeInsets.symmetric(horizontal: CampusGap.medium, vertical: CampusGap.tight),
              child: Text(genre, style: text, maxLines: 1, overflow: TextOverflow.ellipsis),
            ));
          }
          return Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            spacing: CampusGap.small,
            children: [
              if (description.isNotEmpty)
                Text(
                  description,
                  style: text?.copyWith(color: palette.onSurface),
                  maxLines: _expanded ? null : 3,
                  overflow: _expanded ? null : TextOverflow.ellipsis,
                ),
              if (tags.isNotEmpty) Wrap(spacing: CampusGap.small, runSpacing: CampusGap.small, children: tags),
              if (overflow)
                TextButton.icon(
                  icon: CampusIcon(_expanded ? CampusIcons.collapse : CampusIcons.expand),
                  onPressed: () => setState(() => _expanded = !_expanded),
                  label: Text(_expanded ? '收起' : '展开'),
                ),
              Material(
                type: MaterialType.transparency,
                child: InkWell(
                  borderRadius: BorderRadius.circular(12),
                  onTap: _busy ? null : () => _notes(book),
                  child: ConstrainedBox(
                    constraints: const BoxConstraints(minHeight: kMinInteractiveDimension),
                    child: Row(
                      spacing: CampusGap.small,
                      children: [
                        CampusIcon(CampusIcons.edit, size: 18, color: palette.primary),
                        Expanded(
                          child: Text(
                            book.notes.isEmpty ? '添加笔记' : book.notes,
                            style: text,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ],
          );
        },
      ),
    );
  }

  Widget _chapterTools(MangaRecord book) => Padding(
    padding: const EdgeInsets.symmetric(horizontal: CampusGap.large),
    child: Row(
      children: [
        Expanded(child: Text('章节 ${book.totalCount}', style: Theme.of(context).textTheme.titleMedium)),
        IconButton(
          tooltip: '筛选和排序',
          icon: CampusIcon(CampusIcons.filter, color: _filtered ? CampusPalette.of(context).accentText : null),
          onPressed: _busy || _batch ? null : () => _filterChapters(book),
        ),
        if (_connected)
          IconButton(
            tooltip: '下载未读章节',
            onPressed: _busy || _batch ? null : _downloadUnread,
            icon: _batch ? const CampusLoader(size: 20) : const CampusIcon(CampusIcons.download),
          ),
      ],
    ),
  );

  MangaChapterRecord? _at(int index) => index < 0 ? null : _pages[index ~/ _pageSize * _pageSize]?.items.elementAtOrNull(index % _pageSize);

  Widget _chapters() {
    if (!_hasNext && _count <= _pageSize) {
      return CampusAnimatedSliverList<MangaChapterRecord>(
        items: _pages[0]!.items,
        keyOf: (chapter) => ValueKey(chapter.id),
        itemBuilder: (context, chapter, index, count) => _chapterRow(chapter, index, count),
      );
    }
    return SliverList.builder(
      itemCount: _count + (_hasNext ? 1 : 0),
      itemBuilder: (context, index) {
        final chapter = _at(index);
        if (chapter != null) return _chapterRow(chapter, index, _count);
        final start = index ~/ _pageSize * _pageSize;
        final failed = start == _failedPage;
        if (!failed && _loadingPage == null && !_busy) {
          WidgetsBinding.instance.addPostFrameCallback((_) {
            if (mounted && _failedPage != start) unawaited(_page(start));
          });
        }
        return ConstrainedBox(
          constraints: const BoxConstraints(minHeight: 60),
          child: Center(
            child: failed
                ? OutlinedButton.icon(onPressed: () => _page(start), icon: const CampusIcon(CampusIcons.sync), label: const Text('重试'))
                : const CampusLoader(size: 20),
          ),
        );
      },
    );
  }

  Widget _chapterRow(MangaChapterRecord chapter, int index, int count) {
    final group = chapter.scanlatorLabel;
    final previous = _at(index - 1);
    final gap = _filtered || _filter.sort != MangaChapterSort.number
        ? 0
        : previous == null
        ? _pages[index]?.gap ?? 0
        : mangaMissingChapters(previous, chapter);
    final palette = CampusPalette.of(context);
    final text = Theme.of(context).textTheme;
    final contrast = MediaQuery.highContrastOf(context);
    Color ink(Color color) => !chapter.read ? color : contrast ? palette.onSurfaceVariant : color.withValues(alpha: .55);
    final data = chapter.data;
    final when = data.dateUpload > 0 ? data.dateUpload : data.dateFetch;
    final info = [
      if (when > 0 && when < 8640000000000000)
        formatCampusRelative(DateTime.fromMillisecondsSinceEpoch(when, isUtc: true).toIso8601String()).split(' ').first,
      if (group.isNotEmpty) group,
      if (!chapter.read && data.lastPageRead > 0) '读到第 ${data.lastPageRead + 1} 页',
    ];
    return CampusCardRow(
      first: index == 0,
      last: index == count - 1,
      child: Column(
        children: [
          if (gap > 0) Text('可能缺少 $gap 话', style: text.bodyMedium),
          Semantics(
            button: true,
            onLongPressHint: '章节操作',
            label: chapter.read ? '已读' : '未读',
            child: InkWell(
              enableFeedback: false,
              onTap: _busy ? null : () => _read(chapter.id),
              onLongPress: _busy ? null : () => _preview(chapter),
              child: Container(
                constraints: const BoxConstraints(minHeight: 60),
                padding: const EdgeInsets.fromLTRB(CampusGap.large, CampusGap.tight, CampusGap.small, CampusGap.tight),
                child: Row(
                  children: [
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            chapter.name,
                            style: text.bodyLarge?.copyWith(color: ink(palette.onSurface)),
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                          ),
                          if (info.isNotEmpty)
                            Text(
                              info.join(' · '),
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: text.bodyMedium?.copyWith(color: ink(palette.onSurfaceVariant)),
                            ),
                        ],
                      ),
                    ),
                    if (chapter.bookmark)
                      CampusIcon(CampusIcons.bookmark, size: 16, color: palette.attentionText, semanticLabel: '已加书签'),
                    if (_connected || _offline.contains(chapter.id))
                      MangaChapterDownloadButton(
                        key: ValueKey(chapter.id),
                        chapterId: chapter.id,
                        offline: _offline.contains(chapter.id),
                        enabled: !_busy,
                      ),
                  ],
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _ChapterPreview extends StatelessWidget {
  const _ChapterPreview({required this.chapter});

  final MangaChapterRecord chapter;

  @override
  Widget build(BuildContext context) {
    final data = chapter.data;
    final group = chapter.scanlatorLabel;
    final pages = chapter.pageCount;
    final n = chapter.chapterNumber;
    final number = (data.number?.isNotEmpty ?? false)
        ? data.number
        : n.isFinite && n > 0
        ? n.toString().replaceFirst(RegExp(r'\.0$'), '')
        : null;
    return MangaSheet(
      title: '章节预览',
      child: ListView(
        shrinkWrap: true,
        padding: const EdgeInsets.fromLTRB(CampusGap.large, 0, CampusGap.large, CampusGap.large),
        children: [
          Text(chapter.name, style: Theme.of(context).textTheme.titleMedium),
          const SizedBox(height: CampusGap.tight),
          DotSeparatedText(
            [
              if (data.volume?.isNotEmpty ?? false) '第 ${data.volume} 卷',
              if (number != null) '第 $number 话',
              chapter.read ? '已读' : '未读',
              if (chapter.bookmark) '已加书签',
              pages == null ? '无本地页清单' : '$pages 页',
            ].join(' · '),
          ),
          if (group.isNotEmpty) Text('汉化组 $group'),
          if (chapter.pageNames.isNotEmpty) Text(chapter.pageNames.take(3).join('、'), maxLines: 2, overflow: TextOverflow.ellipsis),
          const SizedBox(height: CampusGap.medium),
          Wrap(
            spacing: CampusGap.small,
            runSpacing: CampusGap.small,
            children: [
              FilledButton.icon(
                onPressed: () => Navigator.pop(context, _ChapterAction.read),
                icon: CampusIcon(chapter.read ? CampusIcons.eyeClosed : CampusIcons.check),
                label: Text(chapter.read ? '标记未读' : '标记已读'),
              ),
              FilledButton.icon(
                onPressed: () => Navigator.pop(context, _ChapterAction.bookmark),
                icon: const CampusIcon(CampusIcons.bookmark),
                label: Text(chapter.bookmark ? '取消书签' : '添加书签'),
              ),
              OutlinedButton.icon(
                onPressed: () => Navigator.pop(context, _ChapterAction.previous),
                icon: const CampusIcon(CampusIcons.history),
                label: const Text('标记此前已读'),
              ),
            ],
          ),
        ],
      ),
    );
  }
}

class _ChapterFilterSheet extends StatefulWidget {
  const _ChapterFilterSheet({required this.book, required this.filter});

  final MangaRecord book;
  final MangaChapterFilter filter;

  @override
  State<_ChapterFilterSheet> createState() => _ChapterFilterSheetState();
}

class _ChapterFilterSheetState extends State<_ChapterFilterSheet> {
  late MangaChapterSort _sort = widget.filter.sort;
  late bool _descending = widget.filter.descending;
  late MangaFilter _unread = widget.filter.unread;
  late MangaFilter _bookmarked = widget.filter.bookmarked;
  late final _groups = {...widget.book.scanlators, ...widget.book.excludedScanlators}.toList()..sort();
  late final _excluded = widget.book.excludedScanlators.toSet();

  void _apply() {
    final filter = MangaChapterFilter(sort: _sort, descending: _descending, unread: _unread, bookmarked: _bookmarked);
    Navigator.pop(context, (filter, _excluded));
  }

  @override
  Widget build(BuildContext context) => MangaSheet(
    title: '筛选和排序',
    child: Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Flexible(
          child: ListView.builder(
            padding: EdgeInsets.fromLTRB(CampusGap.large, campusFieldGap(context), CampusGap.large, CampusGap.small),
            shrinkWrap: true,
            itemCount: _groups.length + 1,
            itemBuilder: (context, i) {
              if (i == 0) {
                return Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  spacing: CampusGap.small,
                  children: [
                    CampusMenuField<MangaChapterSort>(
                      label: '排序',
                      value: _sort,
                      onChanged: (v) => setState(() => _sort = v),
                      items: const [
                        CampusMenuItem(value: MangaChapterSort.number, label: '话号', icon: CampusIcons.course),
                        CampusMenuItem(value: MangaChapterSort.sourceOrder, label: '图源顺序', icon: CampusIcons.dailySchedule),
                        CampusMenuItem(value: MangaChapterSort.uploadDate, label: '上传时间', icon: CampusIcons.today),
                        CampusMenuItem(value: MangaChapterSort.fetchDate, label: '获取时间', icon: CampusIcons.download),
                      ],
                    ),
                    CampusSegmented<bool>(
                      values: const [false, true],
                      label: (descending) => descending ? '降序' : '升序',
                      selected: _descending,
                      onSelected: (v) => setState(() => _descending = v),
                    ),
                    CampusSegmented<MangaFilter>(
                      values: MangaFilter.values,
                      label: (f) => switch (f) {
                        MangaFilter.any => '全部',
                        MangaFilter.include => '未读',
                        MangaFilter.exclude => '已读',
                      },
                      selected: _unread,
                      onSelected: (v) => setState(() => _unread = v),
                    ),
                    CampusSegmented<MangaFilter>(
                      values: MangaFilter.values,
                      label: (f) => switch (f) {
                        MangaFilter.any => '全部',
                        MangaFilter.include => '有书签',
                        MangaFilter.exclude => '无书签',
                      },
                      selected: _bookmarked,
                      onSelected: (v) => setState(() => _bookmarked = v),
                    ),
                    if (_groups.isNotEmpty) Text('排除汉化组', style: Theme.of(context).textTheme.titleMedium),
                  ],
                );
              }
              final name = _groups[i - 1];
              return CampusSwitchTile(
                title: Text(name.isEmpty ? '未署名' : name),
                contentPadding: EdgeInsets.zero,
                value: _excluded.contains(name),
                onChanged: (selected) => setState(() {
                  if (selected) {
                    _excluded.add(name);
                  } else {
                    _excluded.remove(name);
                  }
                }),
              );
            },
          ),
        ),
        Padding(
          padding: const EdgeInsets.all(CampusGap.large),
          child: FilledButton.icon(
            style: campusProminent,
            onPressed: _apply,
            icon: const CampusIcon(CampusIcons.check),
            label: const Text('应用'),
          ),
        ),
      ],
    ),
  );
}
