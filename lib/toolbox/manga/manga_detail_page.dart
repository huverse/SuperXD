import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart' show mapEquals;
import 'package:flutter/material.dart';
import 'package:image_picker/image_picker.dart';

import 'package:superxd/domain/campus_log.dart';
import 'package:superxd/domain/campus_platform.dart';
import 'package:superxd/domain/manga_library_models.dart';
import 'package:superxd/domain/manga_models.dart';
import 'package:superxd/domain/manga_reader_models.dart';
import 'package:superxd/domain/manga_remote_models.dart';
import 'package:superxd/domain/manga_workspace_port.dart';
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
import 'package:superxd/toolbox/manga/manga_downloads_page.dart';
import 'package:superxd/toolbox/manga/manga_migration_page.dart';
import 'package:superxd/toolbox/manga/manga_service.dart';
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

enum _BookAction { migrate, track, writeback, downloadUnread, deleteOffline, cover, resetCover, remove }

enum _ChapterAction { read, bookmark, previous, deleteOffline }

class _MangaDetailPageState extends State<MangaDetailPage> {
  static const _pageSize = 50;
  final _chapterHead = GlobalKey();
  final _scroll = ScrollController();
  MangaWorkspacePort get _workspace => widget.service.workspace;
  MangaRecord? _book;
  MangaChapterRecord? _firstChapter;
  List<MangaChapterRecord> _chapters = const [];
  MangaChapterRecord? _previous;
  int _offset = 0;
  bool _hasNext = false;
  bool _busy = false;
  bool _failed = false;
  bool _expanded = false;
  String? _knockText;
  bool _refreshing = false;
  StreamSubscription<List<MangaDownloadTask>>? _watch;
  Map<int, MangaDownloadStatus> _tasks = const {};
  Set<int> _offline = {};
  final _enqueuing = <int>{};
  bool get _connected => _book?.remoteInstanceId?.isNotEmpty == true;
  MangaChapterFilter _filter = const MangaChapterFilter(sort: MangaChapterSort.number);

  @override
  void initState() {
    super.initState();
    unawaited(_load());
  }

  @override
  void dispose() {
    unawaited(_watch?.cancel());
    _scroll.dispose();
    super.dispose();
  }

  Future<void> _load({int? offset, MangaChapterFilter? filter, bool refreshBook = true, bool moveToChapters = false}) async {
    if (_busy) return;
    setState(() {
      _busy = true;
      _failed = false;
    });
    var start = offset ?? _offset;
    final selected = filter ?? _filter;
    try {
      final book = refreshBook ? await _workspace.manga(widget.mangaId) : _book;
      if (!mounted) return;
      if (book == null) {
        setState(() => _book = null);
        return;
      }
      if (refreshBook && campusIsOhos) {
        _knockText = null;
        try {
          _knockText = (await _workspace.buildPublicReadingList([book.id])).toPublicShareText();
        } catch (error, stack) {
          campusLog('[Manga] action=preparePublicBook errorType=${error.runtimeType}\n$stack');
        }
        if (!mounted) return;
      }
      if (refreshBook && book.remoteInstanceId != null) {
        _offline = {...await _workspace.offlineChapterIds(book.id)};
        if (!mounted) return;
        _watch ??= widget.service.watchDownloads().listen(
          _updateTasks,
          onError: (Object error, StackTrace stack) {
            if (mounted) showMangaError(context, error, stack, message: '下载状态更新失败');
          },
        );
      } else if (book.remoteInstanceId == null && _watch != null) {
        await _watch!.cancel();
        if (!mounted) return;
        _watch = null;
        _offline = {};
        _tasks = const {};
      }
      // 前后各多取一章。上一章用于跨页缺章提示，下一章只判断是否还有下一页。
      Future<List<MangaChapterRecord>> page() => _workspace.chapters(
        book.id,
        offset: start > 0 ? start - 1 : 0,
        limit: start > 0 ? _pageSize + 2 : _pageSize + 1,
        filter: selected,
      );
      var rows = await page();
      // 按未读、书签等过滤时，刚操作的末项可能从当前页消失。
      if (start > 0 && rows.length <= 1) {
        start -= _pageSize;
        rows = await page();
        if (start > 0 && rows.length <= 1) {
          start = 0;
          rows = await page();
        }
      }
      if (!mounted) return;
      // 从后续分页进入阅读器也能跨章改动首页的已读和书签状态。
      final filtered = selected.unread != MangaFilter.any || selected.bookmarked != MangaFilter.any;
      var first = start == 0 ? rows.firstOrNull : _firstChapter;
      if (start > 0 && refreshBook && filtered) {
        first = (await _workspace.chapters(book.id, limit: 1, filter: selected)).firstOrNull;
        if (!mounted) return;
      }
      setState(() {
        _book = book;
        _filter = selected;
        _offset = start;
        _firstChapter = first;
        _previous = start == 0 ? null : rows.first;
        final current = rows.skip(start == 0 ? 0 : 1);
        _hasNext = current.length > _pageSize;
        _chapters = current.take(_pageSize).toList();
      });
      if (moveToChapters) {
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (!mounted || !_scroll.hasClients) return;
          final head = _chapterHead.currentContext;
          if (head != null) unawaited(Scrollable.ensureVisible(head));
        });
      }
    } catch (error, stack) {
      campusLog('[Manga] action=detail errorType=${error.runtimeType}\n$stack');
      if (mounted) setState(() => _failed = true);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _save(
    Future<void> Function() write,
    String message, {
    bool resetPage = false,
    MangaChapterFilter? filter,
    bool refreshBook = true,
  }) async {
    if (_busy) return;
    setState(() => _busy = true);
    final service = widget.service;
    try {
      await write();
      service.refresh();
    } catch (error, stack) {
      if (mounted) showMangaError(context, error, stack, message: mangaRemoteError(error, '操作失败，请重试'));
      return;
    } finally {
      if (mounted) setState(() => _busy = false);
    }
    if (!mounted) return;
    showCampusToast(context, message);
    await _load(offset: resetPage ? 0 : null, filter: filter, refreshBook: refreshBook);
  }

  void _updateTasks(List<MangaDownloadTask> tasks) {
    if (!mounted) return;
    final current = {
      for (final task in tasks)
        if (task.mangaId == widget.mangaId && task.status != MangaDownloadStatus.cancelled) task.chapterId: task.status,
    };
    // 详情只显示章节状态，不随每一页的下载进度重建。
    if (mapEquals(current, _tasks)) return;
    setState(() {
      _tasks = current;
      // 清空已结束的队列记录仍保留离线副本。删除或读后清理离开子页时重新查库。
      for (final entry in current.entries) {
        if (entry.value == MangaDownloadStatus.published) _offline.add(entry.key);
      }
    });
  }

  Future<void> _refresh(MangaRecord book) async {
    setState(() => _refreshing = true);
    try {
      await _save(
        () => mangaManualRead(
          context, widget.service.challengeBridge, widget.runtime.displayOrientation,
          () => _workspace.refreshRemoteManga(book.id),
          saveSession: _workspace.saveSourceSession,
        ),
        '章节已刷新',
        resetPage: true,
      );
    } finally {
      if (mounted) setState(() => _refreshing = false);
    }
  }

  Future<void> _downloads() async {
    await Navigator.push(
      context,
      CampusPageRoute<void>(
        builder: (_) => MangaDownloadsPage(service: widget.service, runtime: widget.runtime),
      ),
    );
    if (mounted) await _load();
  }

  Future<void> _enqueue(int? chapterId) async {
    if (_busy) return;
    final batch = chapterId == null;
    if (!batch && _enqueuing.contains(chapterId)) return;
    setState(() {
      if (batch) {
        _busy = true;
      } else {
        _enqueuing.add(chapterId);
      }
    });
    try {
      final ids = <int>{?chapterId};
      if (batch) {
        final available = MangaDownloadPreferences.maxTasks - (await _workspace.downloads()).length;
        var offset = 0;
        while (mounted && ids.length < available) {
          final page = await _workspace.chapters(
            widget.mangaId,
            offset: offset,
            limit: _pageSize,
            filter: const MangaChapterFilter(sort: MangaChapterSort.number, unread: MangaFilter.include),
          );
          for (final chapter in page) {
            if (!_offline.contains(chapter.id) && !_tasks.containsKey(chapter.id)) ids.add(chapter.id);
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
      }
      await _workspace.enqueueDownloads(ids);
      if (mounted) showCampusToast(context, '已加入下载队列');
    } catch (error, stack) {
      if (mounted) showMangaError(context, error, stack, message: mangaRemoteError(error, '加入下载队列失败'));
    } finally {
      if (mounted) {
        setState(() {
          if (batch) {
            _busy = false;
          } else {
            _enqueuing.remove(chapterId);
          }
        });
      }
    }
  }

  Future<void> _deleteOffline({int? chapterId}) async {
    final ok = await showCampusConfirm(
      context,
      title: chapterId == null ? '删除全书离线？' : '删除离线章节？',
      message: chapterId == null ? '删除这本漫画的所有离线副本，保留阅读记录。' : '删除本章离线副本，保留阅读记录。',
      action: '删除',
      destructive: true,
    );
    if (!mounted || !ok) return;
    await _save(
      () => chapterId == null ? _workspace.deleteOfflineManga(widget.mangaId) : _workspace.deleteOfflineChapter(chapterId),
      '已删除离线副本',
    );
  }

  Future<void> _menu(BuildContext anchor, MangaRecord book) async {
    final pick = widget.runtime.pickImage;
    MangaRemoteKind? enhanced;
    // 只在展开操作菜单时查询连接器类型，读取授权失败不阻止本机操作。
    if (_connected) {
      try {
        final servers = await _workspace.remoteServers();
        enhanced = servers.where((s) => s.instanceId == book.remoteInstanceId && s.kind != MangaRemoteKind.opds).firstOrNull?.kind;
      } catch (error, stack) {
        campusLog('[Manga] action=enhancedAvailability errorType=${error.runtimeType}\n$stack');
      }
      if (!mounted || !anchor.mounted || _busy || _book != book) return;
    }
    final action = await showCampusMenu<_BookAction>(
      anchor,
      items: [
        if (_connected) const CampusMenuItem(value: _BookAction.downloadUnread, label: '下载未读章节', icon: CampusIcons.download),
        if (pick != null) const CampusMenuItem(value: _BookAction.cover, label: '自定义封面', icon: CampusIcons.image),
        const CampusMenuItem(value: _BookAction.track, label: '追踪进度', icon: CampusIcons.bookmark),
        if (enhanced case final provider?)
          CampusMenuItem(value: _BookAction.writeback, label: '回写 ${provider.label} 进度', icon: CampusIcons.send),
        const CampusMenuItem(value: _BookAction.migrate, label: '迁源', icon: CampusIcons.swapDevice),
        if (_offline.isNotEmpty)
          const CampusMenuItem(value: _BookAction.deleteOffline, label: '删除全书离线', icon: CampusIcons.delete, destructive: true),
        if (book.customCover)
          const CampusMenuItem(value: _BookAction.resetCover, label: '重置封面', icon: CampusIcons.restore, destructive: true),
        if (book.favorite)
          const CampusMenuItem(value: _BookAction.remove, label: '移出书架', icon: CampusIcons.unfavorite, destructive: true),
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
      case _BookAction.track:
        await Navigator.push(
          context,
          CampusPageRoute<void>(
            builder: (_) => MangaBookTrackPage(service: widget.service, runtime: widget.runtime, book: book),
          ),
        );
      case _BookAction.migrate:
        await Navigator.push(
          context,
          CampusPageRoute<void>(
            builder: (_) => MangaMigrationPage(service: widget.service, book: book),
          ),
        );
        if (mounted) await _load();
      case _BookAction.downloadUnread:
        await _enqueue(null);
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
      case _BookAction.remove:
        final ok = await showCampusConfirm(context, title: '移出书架', message: '保留本地文件、笔记和阅读记录。', action: '移出', destructive: true);
        if (mounted && ok) await _save(() => _workspace.setFavorite({book.id}, false), '已移出书架');
    }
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
      await _load(offset: 0, filter: filter, refreshBook: false);
    }
  }

  void _read(int chapterId) {
    if (_busy || ModalRoute.isCurrentOf(context) != true) return;
    Navigator.push(
      context,
      CampusPageRoute<void>(
        builder: (_) => MangaReaderPage(
          runtime: widget.runtime,
          service: widget.service,
          chapterId: chapterId,
          filter: _filter,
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
      builder: (_) => _ChapterPreview(chapter: chapter, offline: _offline.contains(chapter.id)),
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
          refreshBook: false,
        );
      case _ChapterAction.bookmark:
        await _save(
          () => _workspace.setChapter(chapter.id, bookmark: !chapter.bookmark),
          chapter.bookmark ? '已取消书签' : '已添加书签',
          refreshBook: false,
        );
      case _ChapterAction.previous:
        final ok = await showCampusConfirm(context, title: '标记此前已读', message: '按话号和图源顺序标记此前章节，跳过已排除的汉化组。', action: '标记已读');
        if (mounted && ok) {
          await _save(() => _workspace.markPreviousRead(chapter.id), '已标记此前章节', resetPage: true, refreshBook: false);
        }
      case _ChapterAction.deleteOffline:
        await _deleteOffline(chapterId: chapter.id);
    }
  }

  @override
  Widget build(BuildContext context) {
    final book = _book;
    final text = _knockText;
    return CampusKnockShareScope(
      enabled: text != null && !_busy && !_failed && book != null,
      payloadKey: text,
      onActivate: () => CampusOhosShare.setKnockText(title: '漫画书单', text: text!),
      child: Scaffold(
        appBar: AppBar(
          title: const Text('漫画详情'),
          leading: IconButton(tooltip: '返回', icon: const CampusIcon(CampusIcons.back), onPressed: () => Navigator.pop(context)),
          actions: [
            if (!_failed && book?.remoteInstanceId != null)
              CampusGlassCircleButton(
                label: '离线下载',
                size: 44,
                onPressed: _busy ? null : _downloads,
                icon: const CampusIcon(CampusIcons.download),
              ),
            if (!_failed && book != null)
              Builder(
                builder: (anchor) => CampusGlassCircleButton(
                  size: 44,
                  icon: _busy ? const CampusLoader(size: 20) : const CampusIcon(CampusIcons.manage),
                  label: _busy ? '处理中' : '漫画操作',
                  onPressed: _busy ? null : () => _menu(anchor, book),
                ),
              ),
          ],
        ),
        body: CampusScrollFade(
          child: SafeArea(
            bottom: false,
            child: Center(
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 800),
                child: _failed
                    ? CampusLoadError(message: '加载漫画失败', onRetry: _load)
                    : book == null
                    ? _busy
                          ? const CampusLoading(label: '加载漫画')
                          : const Text('漫画不存在')
                    : _content(book),
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _content(MangaRecord book) {
    final filtered =
        _filter.unread != MangaFilter.any || _filter.bookmarked != MangaFilter.any || book.excludedScanlators.isNotEmpty;
    return CustomScrollView(
      controller: _scroll,
      slivers: [
        SliverPadding(
          padding: const EdgeInsets.fromLTRB(CampusGap.large, CampusGap.large, CampusGap.large, 0),
          sliver: SliverToBoxAdapter(child: _header(book, filtered)),
        ),
        SliverPadding(
          padding: const EdgeInsets.fromLTRB(CampusGap.large, 0, CampusGap.large, CampusGap.large),
          sliver: SliverList.builder(
            itemCount: _chapters.length + 1,
            itemBuilder: (context, index) {
              if (index == _chapters.length) {
                if (_chapters.isEmpty) return Center(child: Text(filtered ? '没有符合条件的章节' : '暂无章节'));
                if (_offset == 0 && !_hasNext) return const SizedBox.shrink();
                return Wrap(
                  alignment: WrapAlignment.center,
                  spacing: CampusGap.small,
                  runSpacing: CampusGap.small,
                  children: [
                    if (_offset > 0)
                      OutlinedButton.icon(
                        onPressed: _busy
                            ? null
                            : () => _load(offset: _offset - _pageSize, moveToChapters: true, refreshBook: false),
                        icon: const CampusIcon(CampusIcons.previous),
                        label: const Text('上一页'),
                      ),
                    if (_hasNext)
                      OutlinedButton.icon(
                        onPressed: _busy
                            ? null
                            : () => _load(offset: _offset + _pageSize, moveToChapters: true, refreshBook: false),
                        icon: const CampusIcon(CampusIcons.next),
                        label: const Text('下一页'),
                      ),
                  ],
                );
              }
              final chapter = _chapters[index];
              final task = _tasks[chapter.id];
              final offline = _offline.contains(chapter.id);
              final previous = index > 0 ? _chapters[index - 1] : _previous;
              final group = _scanlators(chapter);
              final gap = !filtered && _filter.sort == MangaChapterSort.number && previous != null
                  ? mangaMissingChapters(previous, chapter)
                  : 0;
              final palette = CampusPalette.of(context);
              return Column(
                key: ValueKey(chapter.id),
                children: [
                  if (gap > 0)
                    Padding(
                      padding: const EdgeInsets.only(bottom: CampusGap.small),
                      child: Text('可能缺少 $gap 话', style: TextStyle(color: palette.onSurfaceVariant)),
                    ),
                  CampusSurface(
                    margin: const EdgeInsets.only(bottom: CampusGap.small),
                    padding: const EdgeInsets.fromLTRB(CampusGap.large, CampusGap.small, CampusGap.tight, CampusGap.small),
                    onTap: _busy ? null : () => _read(chapter.id),
                    child: Row(
                      children: [
                        CampusIcon(
                          chapter.read ? CampusIcons.success : CampusIcons.course,
                          semanticLabel: chapter.read ? '已读' : '未读',
                          color: chapter.read ? palette.onSurfaceVariant : palette.primary,
                        ),
                        const SizedBox(width: CampusGap.medium),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                chapter.name,
                                style: Theme.of(context).textTheme.titleMedium,
                                maxLines: 2,
                                overflow: TextOverflow.ellipsis,
                              ),
                              if (group.isNotEmpty)
                                Text(
                                  group,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: TextStyle(color: palette.onSurfaceVariant),
                                ),
                              if (offline || task != null)
                                Text(
                                  offline ? '已离线' : mangaDownloadLabel(task!),
                                  style: TextStyle(color: palette.onSurfaceVariant),
                                ),
                            ],
                          ),
                        ),
                        if (chapter.bookmark) const CampusIcon(CampusIcons.bookmark, semanticLabel: '已加书签'),
                        if (_connected && !offline)
                          IconButton(
                            tooltip: task == null ? '下载' : '管理下载',
                            onPressed: _busy || _enqueuing.contains(chapter.id)
                                ? null
                                : task == null
                                ? () => _enqueue(chapter.id)
                                : _downloads,
                            icon: _enqueuing.contains(chapter.id)
                                ? const CampusLoader(size: 20)
                                : CampusIcon(task == null ? CampusIcons.download : CampusIcons.orders),
                          ),
                        IconButton(
                          tooltip: '章节操作',
                          onPressed: _busy ? null : () => _preview(chapter),
                          icon: const CampusIcon(CampusIcons.manage),
                        ),
                      ],
                    ),
                  ),
                ],
              );
            },
          ),
        ),
        const CampusScrollTail(),
      ],
    );
  }

  Widget _header(MangaRecord book, bool filtered) {
    final data = book.data;
    final recent = _filter.unread == MangaFilter.any && _filter.bookmarked == MangaFilter.any ? book.recentChapterId : null;
    final start = recent ?? _firstChapter?.id;
    final resume = recent != null || (_firstChapter?.data.lastPageRead ?? 0) > 0;
    final text = Theme.of(context).textTheme;
    final status = data.status < 0 ? null : MangaStatus.values.elementAtOrNull(data.status);
    final description = data.description ?? '';
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            SizedBox.fromSize(
              size: const Size(96, 138),
              child: ClipRRect(
                borderRadius: BorderRadius.circular(14),
                child: MangaCover(path: book.coverPath),
              ),
            ),
            const SizedBox(width: CampusGap.large),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(book.title, style: text.titleLarge),
                  if (data.author?.isNotEmpty ?? false) Text('作者 ${data.author}'),
                  if (data.artist?.isNotEmpty ?? false) Text('作画 ${data.artist}'),
                  const SizedBox(height: CampusGap.tight),
                  DotSeparatedText(
                    [
                      book.sourceName,
                      if (status != null && status != MangaStatus.unknown) mangaStatusLabel(status),
                      if (data.language?.isNotEmpty ?? false) data.language!,
                    ].join(' · '),
                    style: text.bodyMedium?.copyWith(color: CampusPalette.of(context).onSurfaceVariant),
                  ),
                ],
              ),
            ),
          ],
        ),
        if (data.genre.isNotEmpty) ...[const SizedBox(height: CampusGap.small), DotSeparatedText(data.genre.join(' · '))],
        if (description.isNotEmpty) ...[
          const SizedBox(height: CampusGap.small),
          LayoutBuilder(
            builder: (context, bounds) {
              final painter = campusTextPainter(context, description, maxLines: 3, maxWidth: bounds.maxWidth);
              final showMore = painter.didExceedMaxLines;
              painter.dispose();
              return Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(description, maxLines: _expanded ? null : 3, overflow: _expanded ? null : TextOverflow.ellipsis),
                  if (showMore)
                    TextButton.icon(
                      icon: CampusIcon(_expanded ? CampusIcons.collapse : CampusIcons.expand),
                      onPressed: () => setState(() => _expanded = !_expanded),
                      label: Text(_expanded ? '收起' : '展开简介'),
                    ),
                ],
              );
            },
          ),
        ],
        if (book.notes.isNotEmpty) ...[
          const SizedBox(height: CampusGap.small),
          Text(book.notes, maxLines: 3, overflow: TextOverflow.ellipsis),
        ],
        const SizedBox(height: CampusGap.medium),
        Wrap(
          spacing: CampusGap.small,
          runSpacing: CampusGap.small,
          children: [
            if (start != null)
              FilledButton.icon(
                style: campusProminent,
                onPressed: _busy ? null : () => _read(start),
                icon: const CampusIcon(CampusIcons.course),
                label: Text(resume ? '继续阅读' : '开始阅读'),
              ),
            if (!book.favorite)
              FilledButton.icon(
                onPressed: _busy ? null : () => _save(() => _workspace.setFavorite({book.id}, true), '已加入书架'),
                icon: const CampusIcon(CampusIcons.favorite),
                label: const Text('加入书架'),
              ),
            FilledButton.icon(
              onPressed: _busy ? null : () => _categories(book),
              icon: const CampusIcon(CampusIcons.tags),
              label: const Text('分类'),
            ),
            FilledButton.icon(
              onPressed: _busy ? null : () => _notes(book),
              icon: const CampusIcon(CampusIcons.edit),
              label: const Text('笔记'),
            ),
            if (_connected)
              FilledButton(
                onPressed: _busy ? null : () => _refresh(book),
                child: CampusBusyContent(
                  busy: _refreshing,
                  label: '刷新章节',
                  busyLabel: '刷新中',
                  icon: const CampusIcon(CampusIcons.sync),
                ),
              ),
          ],
        ),
        const SizedBox(height: CampusGap.large),
        Row(
          key: _chapterHead,
          children: [
            Expanded(child: Text('章节', style: text.titleLarge)),
            OutlinedButton.icon(
              onPressed: _busy ? null : () => _filterChapters(book),
              icon: const CampusIcon(CampusIcons.filter),
              label: Text(filtered ? '已筛选' : '筛选和排序'),
            ),
          ],
        ),
        const SizedBox(height: CampusGap.small),
      ],
    );
  }
}

String _scanlators(MangaChapterRecord chapter) =>
    chapter.data.scanlators.isNotEmpty ? chapter.data.scanlators.join('、') : chapter.data.scanlator ?? '';

class _ChapterPreview extends StatelessWidget {
  const _ChapterPreview({required this.chapter, required this.offline});

  final MangaChapterRecord chapter;
  final bool offline;

  @override
  Widget build(BuildContext context) {
    final data = chapter.data;
    final group = _scanlators(chapter);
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
              if (offline)
                OutlinedButton.icon(
                  onPressed: () => Navigator.pop(context, _ChapterAction.deleteOffline),
                  icon: const CampusIcon(CampusIcons.delete),
                  label: const Text('删除离线'),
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
