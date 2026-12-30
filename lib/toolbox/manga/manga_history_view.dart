import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'package:superxd/domain/campus_clock.dart';
import 'package:superxd/domain/campus_log.dart';
import 'package:superxd/domain/manga_library_models.dart';
import 'package:superxd/domain/manga_workspace_port.dart';
import 'package:superxd/theme/campus_animated_list.dart';
import 'package:superxd/theme/campus_batch_bar.dart';
import 'package:superxd/theme/campus_glass_button.dart';
import 'package:superxd/theme/campus_glass_menu.dart';
import 'package:superxd/theme/campus_icons.dart';
import 'package:superxd/theme/campus_loading.dart';
import 'package:superxd/theme/campus_module_bar.dart';
import 'package:superxd/theme/campus_palette.dart';
import 'package:superxd/theme/campus_progress_ring.dart';
import 'package:superxd/theme/campus_surface.dart';
import 'package:superxd/theme/campus_tokens.dart';
import 'package:superxd/theme/campus_transitions.dart';
import 'package:superxd/theme/campus_typesetting.dart';
import 'package:superxd/theme/dot_separated_text.dart';
import 'package:superxd/toolbox/manga/manga_category_picker.dart';
import 'package:superxd/toolbox/manga/manga_chapter_download.dart';
import 'package:superxd/toolbox/manga/manga_cover.dart';
import 'package:superxd/toolbox/manga/manga_detail_page.dart';
import 'package:superxd/toolbox/manga/manga_import.dart';
import 'package:superxd/toolbox/manga/manga_paged_list.dart';
import 'package:superxd/toolbox/manga/manga_parts.dart';
import 'package:superxd/toolbox/manga/manga_service.dart';
import 'package:superxd/toolbox/manga/manga_ui.dart';
import 'package:superxd/toolbox/manga/reader/manga_reader_page.dart';
import 'package:superxd/toolbox/toolbox_runtime.dart';

final _wideDigits = RegExp('[０-９]');

/// 仅折叠数字宽度，保留图源原始章名字形。
String mangaChapterDigits(String name) => name.replaceAllMapped(
  _wideDigits, (match) => String.fromCharCode(match[0]!.codeUnitAt(0) - 0xfee0),
);

/// 清空还会删除已经重置、仅保留阅读时长的记录。
Future<void> clearMangaHistory(
  BuildContext context,
  MangaService service, {
  bool Function()? isCurrent,
}) async {
  final restore = service.restoreRevision;
  final lock = service.lockRevision;
  bool current() => context.mounted && (isCurrent?.call() ?? true) &&
      mangaCanAct(context, service, restore, lockRevision: lock);
  if (!current()) return;
  final agreed = await showCampusConfirm(
    context,
    title: '清空全部阅读历史？',
    message: '所有漫画的阅读历史、时长和热力图都会清空，已读状态不变。',
    action: '清空',
    destructive: true,
  );
  if (!agreed || !context.mounted || !current()) return;
  final workspace = service.workspace;
  try {
    await showCampusWaiting<void>(
      context,
      label: '清空历史',
      operation: workspace.clearHistory,
    );
    service.refresh();
    if (context.mounted && current()) showCampusToast(context, '已清空阅读历史');
  } on MangaHistoryWidgetSyncException catch (error, stack) {
    // 清库已提交。只允许重新发布当前快照，避免再次删除清空后产生的进度。
    service.refresh();
    campusLog('[Manga] action=clearHistoryWidget errorType=${error.cause.runtimeType}\n$stack');
    if (!context.mounted || !current()) return;
    Future<void> sync() async {
      if (!context.mounted || !current() || workspace is! MangaActivityWorkspacePort) return;
      try {
        await showCampusWaiting<void>(
          context,
          label: '同步桌面卡片',
          operation: (workspace as MangaActivityWorkspacePort).syncReadingWidget,
        );
        if (context.mounted && current()) showCampusToast(context, '桌面卡片已更新');
      } catch (error, stack) {
        if (context.mounted && current()) {
          showMangaError(context, error, stack, message: '桌面卡片同步失败');
        } else {
          campusLog('[Manga] action=syncReadingWidget errorType=${error.runtimeType}\n$stack');
        }
      }
    }
    showCampusToast(
      context, '阅读历史已清空，桌面卡片未更新',
      action: workspace is MangaActivityWorkspacePort ? '重试同步卡片' : null,
      onAction: sync,
    );
  } catch (error, stack) {
    if (context.mounted && current()) {
      showMangaError(context, error, stack);
    } else {
      campusLog('[Manga] action=clearHistory errorType=${error.runtimeType}\n$stack');
    }
  }
}

/// 历史与桌面卡片展示上次阅读位置，进入时按当前离线设置和阅读进度重新选择。
Future<void> resumeMangaHistory(
  BuildContext context,
  MangaService service,
  ToolboxRuntime runtime,
  MangaHistoryRecord row, {
  bool Function()? canRead,
}) => openActivityChapter(context, service, runtime, row.mangaId, canRead: canRead);

/// 更新指定一章，历史按当前进度续读。仅限已下载时以点击后读到的离线索引为准，
/// 不能依据更新行的旧角标，也不能把历史里上次读过的章节当成续读目标。
Future<void> openActivityChapter(
  BuildContext context,
  MangaService service,
  ToolboxRuntime runtime,
  int mangaId, {
  int? chapterId,
  bool local = false,
  bool Function()? canRead,
}) async {
  if (!context.mounted) return;
  final currentList = mangaListGuard(context);
  final navigation = service.navigationRevision;
  final revision = service.restoreRevision;
  final lock = service.lockRevision;
  bool current() => currentList() && navigation == service.navigationRevision &&
      mangaCanAct(context, service, revision, lockRevision: lock) &&
      (canRead?.call() ?? context.findAncestorWidgetOfExactType<MangaHistoryView>()?.active ?? true);
  if (!current()) return;
  try {
    final workspace = service.workspace;
    final int target;
    final bool restart;
    final bool checkOffline;
    if (chapterId == null) {
      final book = await workspace.manga(mangaId);
      if (!context.mounted || !current()) return;
      final resume = book?.resume;
      if (book == null || resume == null) {
        showCampusToast(context, book?.downloadedOnly == true ? '暂无可读的离线章节' : '暂无可读章节');
        return;
      }
      target = resume.chapterId;
      restart = resume.restart;
      checkOffline = book.downloadedOnly && (book.remoteInstanceId != null || !book.data.source.isLocal);
    } else {
      target = chapterId;
      restart = false;
      checkOffline = !local && (await workspace.preferences()).downloadedOnly;
      if (!context.mounted || !current()) return;
    }
    final ids = checkOffline ? await workspace.offlineChapterIds(mangaId) : null;
    if (ids != null && !ids.contains(target)) {
      if (!context.mounted || !current()) return;
      showCampusToast(context, chapterId == null ? '暂无可读的离线章节' : '本章尚未下载');
      return;
    }
    if (!context.mounted || !current()) return;
    await Navigator.push(
      context,
      CampusPageRoute<void>(
        builder: (_) => MangaReaderPage(
          runtime: runtime,
          service: service,
          chapterId: target,
          restart: restart,
        ),
      ),
    );
  } catch (error, stack) {
    if (context.mounted && current()) {
      showMangaError(context, error, stack, message: chapterId == null ? '无法继续阅读，请重试' : '无法核对章节下载状态');
    } else {
      campusLog('[Manga] action=openActivityChapter errorType=${error.runtimeType}\n$stack');
    }
  }
}

Widget mangaActivityEmpty(
  BuildContext context,
  IconData icon,
  String title, {
  String? subtitle,
  Widget? action,
}) {
  final palette = CampusPalette.of(context);
  final text = Theme.of(context).textTheme;
  return Align(
    alignment: const Alignment(0, -0.16),
    child: Padding(
      padding: const EdgeInsets.symmetric(horizontal: CampusGap.section, vertical: CampusGap.large),
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 340),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Container(
              width: 64,
              height: 64,
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                color: palette.primary.withValues(alpha: 0.10),
                border: Border.all(color: palette.outlineSubtle),
              ),
              child: Center(child: CampusIcon(icon, size: 28, color: palette.primary)),
            ),
            const SizedBox(height: CampusGap.large),
            Text(title, style: text.titleLarge, textAlign: TextAlign.center),
            if (subtitle != null && subtitle.isNotEmpty) ...[
              const SizedBox(height: CampusGap.small),
              BalancedText(
                subtitle,
                style: text.bodyMedium?.copyWith(color: palette.onSurfaceVariant),
                textAlign: TextAlign.center,
              ),
            ],
            if (action != null) ...[
              const SizedBox(height: CampusGap.section),
              action,
            ],
          ],
        ),
      ),
    ),
  );
}

class MangaHistoryView extends StatefulWidget {
  const MangaHistoryView({
    super.key,
    required this.service,
    required this.runtime,
    this.host,
    this.downloadedOnly = false,
    this.searching = false,
    this.controller,
    this.onBack,
    this.onSearch,
    this.onLibrary,
    this.onBrowse,
    this.incognito = false,
    this.active = true,
    this.bookCount = 0,
  });

  final MangaService service;
  final ToolboxRuntime runtime;
  final MangaShellHost? host;
  final bool downloadedOnly;
  final bool searching;
  final ScrollController? controller;
  final VoidCallback? onBack;
  final VoidCallback? onSearch;
  final VoidCallback? onLibrary;
  final VoidCallback? onBrowse;
  final bool incognito;
  final bool active;
  final int bookCount;

  @override
  State<MangaHistoryView> createState() => MangaHistoryViewState();
}

enum _HistoryMenu { select, clear }
enum _HistoryAction { detail, add, chapter, book }
enum _HistoryBatch { add, remove }

class MangaHistoryViewState extends State<MangaHistoryView> {
  final _search = TextEditingController();
  final _focus = FocusNode();
  late bool _localSearch = widget.searching;
  bool get _searching => widget.host == null ? _localSearch : widget.searching;
  late int _restore = widget.service.restoreRevision;
  List<MangaHistoryRecord> _loaded = const [];
  final _selected = <int, bool>{}; // 跨窗口按书号保留是否已收藏。
  bool _selecting = false;
  bool get selecting => _selecting;
  _HistoryBatch? _applying;
  Timer? _opening;
  int? _progress;
  int? _openingLock;
  bool _confirming = false;
  bool get _reading => _opening != null && _openingLock == widget.service.lockRevision;
  bool get _busy => _applying != null || _reading || _confirming;

  void _cancelOpening() {
    _opening?.cancel();
    _opening = null;
    _progress = null;
  }

  @override
  void didUpdateWidget(MangaHistoryView oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.host != oldWidget.host || widget.service != oldWidget.service || !widget.active) {
      if (selecting) oldWidget.host?.clearReplacement(this);
      _cancelOpening();
      _clearSelection();
      _applying = null;
      if (widget.service != oldWidget.service) {
        _loaded = const [];
        _restore = widget.service.restoreRevision;
      }
    }
    if (oldWidget.searching != widget.searching) _localSearch = widget.searching;
    if (!_searching && _search.text.isNotEmpty) _search.clear();
  }

  @override
  void dispose() {
    if (selecting) widget.host?.clearReplacement(this);
    _cancelOpening();
    _search.dispose();
    _focus.dispose();
    super.dispose();
  }

  void _toggleSearch() {
    _focus.unfocus();
    if (widget.host == null) {
      if (_localSearch) _search.clear();
      setState(() => _localSearch = !_localSearch);
    }
    widget.onSearch?.call();
  }

  // 操作前后均复核前台、当前路由、服务和锁定代次。恢复备份可以复用原书号。
  bool get _ready => widget.active && mangaCanAct(context, widget.service, _restore);

  bool Function() _guard() {
    final service = widget.service;
    final restore = service.restoreRevision;
    final lock = service.lockRevision;
    return () => mounted && widget.active && widget.service == service &&
        mangaCanAct(context, service, restore, lockRevision: lock);
  }

  void _itemsChanged(List<MangaHistoryRecord> rows) {
    final replacing = _restore != widget.service.restoreRevision;
    final editing = selecting;
    setState(() {
      if (replacing) {
        _restore = widget.service.restoreRevision;
        _clearSelection();
        _applying = null;
      }
      if (rows.isEmpty || replacing) _cancelOpening();
      _loaded = rows;
      if (selecting) {
        for (final row in rows) {
          if (_selected.containsKey(row.mangaId)) _selected[row.mangaId] = row.favorite;
        }
      }
    });
    if (editing) _publish();
  }

  void _publish() {
    if (selecting) {
      if (widget.host?.setReplacement(this, _bar()) == false) {
        _clearSelection();
        _applying = null;
      }
    } else {
      widget.host?.clearReplacement(this);
    }
  }

  void _clearSelection() {
    _selected.clear();
    _selecting = false;
  }

  bool closeSelection() {
    if (!selecting) return false;
    if (!_busy) {
      setState(_clearSelection);
      _publish();
    }
    return true;
  }

  // [人工决策-2026-12-29 21:46:00] D2 长按进入整书多选，不拦截系统边缘返回做滑动删除。
  void _select([MangaHistoryRecord? row]) {
    if (_busy || !_ready) return;
    if (!selecting) {
      _focus.unfocus();
      unawaited(HapticFeedback.selectionClick());
    }
    setState(() {
      if (row != null && _selected.remove(row.mangaId) == null) _selected[row.mangaId] = row.favorite;
      _selecting = row == null || _selected.isNotEmpty;
    });
    _publish();
  }

  bool get _all => _loaded.isNotEmpty && _loaded.every((row) => _selected.containsKey(row.mangaId));

  void _selectLoaded({required bool invert}) {
    if (!selecting || _busy || !_ready || _loaded.isEmpty) return;
    final clear = !invert && _all;
    setState(() {
      for (final row in _loaded) {
        if (clear || (invert && _selected.containsKey(row.mangaId))) {
          _selected.remove(row.mangaId);
        } else {
          _selected[row.mangaId] = row.favorite;
        }
      }
      _selecting = _selected.isNotEmpty;
    });
    _publish();
  }

  Widget _bar() {
    final enabled = _applying == null && _loaded.isNotEmpty;
    return CampusBatchBar(
      count: _selected.length,
      actions: [
        CampusBatchButton(
          icon: CampusIcons.favorite, label: '加入书架', busy: _applying == _HistoryBatch.add,
          onTap: enabled && _selected.containsValue(false) ? () => _apply(_HistoryBatch.add) : null,
        ),
        CampusBatchButton(
          icon: CampusIcons.delete, label: '移除历史', destructive: true, busy: _applying == _HistoryBatch.remove,
          onTap: enabled && _selected.isNotEmpty ? () => _apply(_HistoryBatch.remove) : null,
        ),
      ],
    );
  }

  Future<void> _apply(_HistoryBatch action) async {
    if (!mounted || !selecting || _busy || _loaded.isEmpty) return;
    final service = widget.service;
    final workspace = service.workspace;
    final ready = _guard();
    bool current() => ready() && (widget.host?.ownsReplacement(this) ?? true);
    final add = action == _HistoryBatch.add;
    final ids = {for (final entry in _selected.entries) if (!add || !entry.value) entry.key};
    if (ids.isEmpty || !current()) return;
    final restore = service.restoreRevision;
    final applied = <int>{};
    bool owns() => mounted && widget.service == service && restore == service.restoreRevision && _applying == action;
    _confirming = true;
    try {
      final ok = await showCampusConfirm(
        context,
        title: add ? '将所选${ids.length}本漫画加入书架？' : '移除所选${ids.length}本漫画的历史？',
        message: add ? '已分配的分类会保留。' : '移除所选漫画的全部历史，已读状态和阅读时长不变。',
        action: add ? '加入书架' : '移除',
        destructive: !add,
      );
      if (!ok || !current() || !selecting || _loaded.isEmpty) return;
      setState(() => _applying = action);
      _publish();
      if (!current()) return;
      if (add) {
        await workspace.setFavorite(ids, true);
        applied.addAll(ids);
      } else if (workspace is MangaActivityWorkspacePort) {
        await (workspace as MangaActivityWorkspacePort).resetHistoryBooks(ids);
        applied.addAll(ids);
      } else {
        // 兼容旧工作区。中途失败只保留尚未完成的条目。
        for (final id in ids) {
          if (!owns() || !current()) return;
          await workspace.resetHistory(mangaId: id);
          applied.add(id);
        }
      }
      if (mounted && current()) {
        showCampusToast(context, add ? '已加入${applied.length}本漫画' : '已移除${applied.length}本漫画的历史');
      }
    } catch (error, stack) {
      if (mounted && current()) {
        showMangaError(context, error, stack, message: applied.isEmpty ? '操作失败，请重试' : '已移除${applied.length}本，其余可重试');
      } else {
        campusLog('[Manga] action=historyBatch errorType=${error.runtimeType}\n$stack');
      }
    } finally {
      _confirming = false;
      if (owns()) {
        setState(() {
          _applying = null;
          if (applied.length == ids.length) {
            _clearSelection();
          } else {
            _selected.removeWhere((id, _) => applied.contains(id));
          }
        });
        _publish();
      }
      if (applied.isNotEmpty) service.refresh();
    }
  }

  Future<void> _menu(BuildContext anchor) async {
    if (_busy || selecting || _searching || !_ready) return;
    final current = _guard();
    final service = widget.service;
    final action = await showCampusMenu<_HistoryMenu>(
      anchor,
      items: [
        if (_loaded.isNotEmpty)
          const CampusMenuItem(value: _HistoryMenu.select, icon: CampusIcons.logicgrid, label: '批量选择'),
        const CampusMenuItem(value: _HistoryMenu.clear, icon: CampusIcons.delete, label: '清空全部历史', destructive: true),
      ],
    );
    if (!mounted || !current() || _busy || selecting || _searching) return;
    if (action == _HistoryMenu.select && _loaded.isNotEmpty) _select();
    if (action == _HistoryMenu.clear) {
      await clearMangaHistory(context, service, isCurrent: current);
    }
  }

  void _detail(MangaHistoryRecord row) {
    if (_busy || !_ready) return;
    final service = widget.service;
    final runtime = widget.runtime;
    unawaited(Navigator.push(context, CampusPageRoute<void>(
      builder: (_) => MangaDetailPage(service: service, runtime: runtime, mangaId: row.mangaId),
    )));
  }

  // [人工决策-2026-12-29 21:46:00] D1 以单个行菜单取代续读圆钮和直删。移除前明确选择范围，不默认删除整书。
  Future<void> _rowMenu(BuildContext anchor, MangaHistoryRecord row) async {
    if (_busy || selecting || !_ready) return;
    final current = _guard();
    final sameList = mangaListGuard(anchor);
    final service = widget.service;
    final action = await showCampusMenu<_HistoryAction>(
      anchor,
      items: [
        const CampusMenuItem(value: _HistoryAction.detail, icon: CampusIcons.info, label: '查看详情'),
        if (!row.favorite)
          const CampusMenuItem(value: _HistoryAction.add, icon: CampusIcons.favorite, label: '加入书架'),
        const CampusMenuItem(value: _HistoryAction.chapter, icon: CampusIcons.history, label: '移除本章历史', destructive: true),
        const CampusMenuItem(value: _HistoryAction.book, icon: CampusIcons.delete, label: '移除本书全部历史', destructive: true),
      ],
    );
    if (!mounted || !current() || !sameList() || _busy || selecting || action == null) return;
    if (action == _HistoryAction.detail) {
      _detail(row);
      return;
    }
    try {
      if (action == _HistoryAction.add) {
        final book = await service.workspace.manga(row.mangaId);
        if (book == null || !mounted || !current() || !sameList() || selecting) return;
        final lock = service.lockRevision;
        // 新建分类会刷新列表。面板接管后由 _CategoryAccess 核对当前路由和恢复代次。
        await addMangaToLibrary(context, service, book, isCurrent: () =>
            mounted && widget.active && identical(widget.service, service) && lock == service.lockRevision);
        return;
      }
      final chapter = action == _HistoryAction.chapter;
      final ok = await showCampusConfirm(
        context,
        title: chapter ? '移除本章历史？' : '移除本书全部历史？',
        message: chapter
            ? '仅从阅读历史移除「${row.chapterName}」，已读状态和阅读时长不变。'
            : '将从阅读历史移除「${row.title}」的全部记录，已读状态和阅读时长不变。',
        action: '移除',
        destructive: true,
      );
      if (!ok || !mounted || !current() || !sameList()) return;
      await showCampusWaiting<void>(
        context,
        label: '移除历史',
        operation: () => chapter
            ? service.workspace.resetHistory(chapterId: row.chapterId)
            : service.workspace.resetHistory(mangaId: row.mangaId),
      );
      service.refresh();
      if (!mounted || !current()) return;
      final older = chapter && await _hasPrevious(service.workspace, row);
      if (mounted && current()) {
        showCampusToast(context, older ? '已移除本章，显示上一次阅读记录' : chapter ? '已移除本章历史' : '已移除本书全部历史');
      }
    } catch (error, stack) {
      if (mounted && current()) {
        showMangaError(context, error, stack);
      } else {
        campusLog('[Manga] action=historyRow errorType=${error.runtimeType}\n$stack');
      }
    }
  }

  Future<bool> _hasPrevious(MangaWorkspacePort workspace, MangaHistoryRecord row) async {
    try {
      final recent = (await workspace.manga(row.mangaId))?.recentChapterId;
      if (recent != null) return recent != row.chapterId;
      // 仅限已下载或隐藏的旧章不会成为续读候选，仍可能出现在历史里。
      final matches = await workspace.history(query: row.title);
      return matches.any((item) => item.mangaId == row.mangaId && item.chapterId != row.chapterId);
    } catch (error, stack) {
      // 移除已提交，核对失败不能提示重新移除。
      campusLog('[Manga] action=historyPrevious errorType=${error.runtimeType}\n$stack');
      return false;
    }
  }

  Future<void> _resume(BuildContext rowContext, MangaHistoryRecord row) async {
    if (_busy || selecting || !_ready) return;
    _cancelOpening();
    final current = _guard();
    _openingLock = widget.service.lockRevision;
    // 以本次延时器标记所有权。换窗、切栏或恢复后旧请求不得导航，也不能清掉新请求的进度。
    final delay = _opening = Timer(const Duration(milliseconds: 150), () {
      if (current()) setState(() => _progress = row.mangaId);
    });
    try {
      await resumeMangaHistory(
        rowContext, widget.service, widget.runtime, row,
        canRead: () => _opening == delay && current(),
      );
    } finally {
      if (_opening == delay) {
        final visible = _progress != null;
        _cancelOpening();
        if (mounted && visible) setState(() {});
      }
    }
  }

  Widget _days(BuildContext context, List<MangaHistoryRecord> rows) {
    final days = <String, List<MangaHistoryRecord>>{};
    DateTime time(MangaHistoryRecord row) => DateTime.fromMillisecondsSinceEpoch(row.readAt, isUtc: true);
    for (final row in rows) {
      final day = formatCampusDate(campusInstant(time(row)));
      (days[day] ??= []).add(row);
    }
    final now = DateTime.now().toUtc();
    final more = mangaListHasMore(context);
    final downloaded = widget.host?.downloadedOnly ?? widget.downloadedOnly;
    final palette = CampusPalette.of(context);
    final style = Theme.of(context).textTheme.bodyMedium!.copyWith(color: palette.onSurfaceVariant);
    return SliverPadding(
      padding: const EdgeInsets.symmetric(horizontal: CampusGap.large),
      sliver: SliverMainAxisGroup(
        slivers: [
          for (final (i, MapEntry(key: day, value: entries)) in days.entries.indexed) ...[
            SliverToBoxAdapter(
              child: Padding(
                padding: EdgeInsets.fromLTRB(
                  CampusGap.medium, i == 0 ? CampusGap.medium : CampusGap.section, CampusGap.medium, CampusGap.small,
                ),
                child: Wrap(
                  children: [
                    Text(
                      formatCampusRelative(time(entries.first).toIso8601String(), now: now).split(' ').first,
                      style: style.copyWith(fontWeight: FontWeight.w600),
                    ),
                    if (entries.length > 1 && (!more || i < days.length - 1))
                      DotSeparatedText(' · ${entries.length}本', style: style),
                  ],
                ),
              ),
            ),
            CampusSliverCard(
              key: ValueKey(day),
              sliver: CampusAnimatedSliverList<MangaHistoryRecord>(
                items: entries,
                keyOf: (row) => ValueKey(row.mangaId),
                itemBuilder: (context, row, index, count) => CampusCardRow(
                  first: index == 0,
                  last: index == count - 1,
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      if (index > 0)
                        Divider(
                          height: 1, indent: _coverArea, endIndent: CampusGap.medium, color: palette.outlineSubtle,
                        ),
                      MangaHistoryRow(
                        row: row,
                        dim: downloaded && !row.offlineReadable,
                        selected: selecting ? _selected.containsKey(row.mangaId) : null,
                        loading: _reading && _progress == row.mangaId,
                        onSelect: () => _select(row),
                        onResume: () => _resume(context, row),
                        onDetails: () => _detail(row),
                        onMenu: (anchor) => _rowMenu(anchor, row),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ],
        ],
      ),
    );
  }

  Widget _empty(BuildContext context, String query) => mangaActivityEmpty(
    context,
    CampusIcons.history,
    query.isEmpty ? '还没有阅读历史' : '没有匹配的历史',
    subtitle: query.isNotEmpty
        ? '试试换个书名或章节关键词'
        : widget.incognito ? '无痕阅读不会新增历史' : '开始阅读后，这里会记录你的最近进度',
    action: query.isNotEmpty ? null : Wrap(
      alignment: WrapAlignment.center,
      spacing: CampusGap.small,
      runSpacing: CampusGap.small,
      children: [
        if (widget.bookCount > 0) mangaAction('去书架', CampusIcons.library, widget.onLibrary, primary: true),
        mangaAction('导入本地漫画', CampusIcons.folder, () => importLocalManga(context, widget.service)),
        mangaAction('接入图源', CampusIcons.compass, widget.onBrowse),
      ],
    ),
  );

  @override
  Widget build(BuildContext context) {
    const hint = '搜索书名或章名';
    final title = !selecting ? '历史' : _selected.isEmpty ? '选择漫画' : '已选${_selected.length}本';
    final page = Scaffold(
      appBar: CampusModuleBar(
        title: Text(title, maxLines: 1, overflow: TextOverflow.ellipsis, style: Theme.of(context).textTheme.titleLarge),
        closing: selecting,
        onBack: selecting ? closeSelection : widget.onBack,
        search: !_searching || selecting ? null : CampusBarSearch(
          controller: _search,
          focusNode: _focus,
          hint: hint,
          onExit: _toggleSearch,
          handleBack: false,
          enableIMEPersonalizedLearning: !widget.incognito,
        ),
        actions: selecting ? mangaSelectionActions(
          allSelected: _all,
          enabled: !_busy && _loaded.isNotEmpty,
          onToggleAll: () => _selectLoaded(invert: false),
          onInvert: () => _selectLoaded(invert: true),
        ) : [
          if (_loaded.isNotEmpty)
            CampusGlassCircleButton(
              label: '搜索历史',
              size: 44,
              onPressed: _toggleSearch,
              icon: const CampusIcon(CampusIcons.search),
            ),
          CampusMenuButton(label: '历史操作', onOpen: _menu),
        ],
      ),
      body: MangaModeStrip(
        host: widget.host,
        child: SafeArea(
          bottom: false,
          child: Center(
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 720),
              child: ValueListenableBuilder(
                valueListenable: _search,
                builder: (context, value, _) => MangaPagedList<MangaHistoryRecord>(
                  service: widget.service,
                  controller: widget.controller,
                  active: widget.active,
                  searching: _searching,
                  hint: hint,
                  showSearchField: false,
                  externalQuery: _searching ? value.text : '',
                  incognito: widget.incognito,
                  idOf: (row) => row.mangaId,
                  onItemsChanged: _itemsChanged,
                  load: (query, offset, limit) =>
                      widget.service.workspace.history(query: query, offset: offset, limit: limit),
                  sliverBuilder: _days,
                  emptyBuilder: _empty,
                ),
              ),
            ),
          ),
        ),
      ),
      bottomNavigationBar: widget.host == null && selecting ? CampusToastAnchor(
        child: SafeArea(top: false, child: _bar()),
      ) : null,
    );
    if (widget.host != null) return page;
    return PopScope(
      canPop: !selecting && !_searching,
      onPopInvokedWithResult: (popped, _) {
        if (!popped && !closeSelection() && _searching) _toggleSearch();
      },
      child: page,
    );
  }
}

const _coverArea = kMinInteractiveDimension + 2 * CampusGap.medium;

class MangaHistoryRow extends StatelessWidget {
  const MangaHistoryRow({
    super.key,
    required this.row,
    required this.dim,
    required this.selected,
    required this.loading,
    required this.onSelect,
    required this.onResume,
    required this.onDetails,
    required this.onMenu,
  });

  final MangaHistoryRecord row;
  final bool dim;
  final bool? selected;
  final bool loading;
  final VoidCallback onSelect;
  final VoidCallback onResume;
  final VoidCallback onDetails;
  final ValueChanged<BuildContext> onMenu;

  Widget _subtitle(BuildContext context) {
    final chapter = mangaChapterDigits(row.chapterName);
    final time = DateTime.fromMillisecondsSinceEpoch(row.readAt, isUtc: true);
    final info = [
      if (row.read) '已读完' else if (row.lastPageRead > 0) '第${row.lastPageRead + 1}页',
      formatCampusClock(time),
    ].join(' · ');
    final style = Theme.of(context).textTheme.bodyMedium!.copyWith(
      fontFeatures: const [FontFeature.tabularFigures()],
      color: CampusPalette.of(context).onSurfaceVariant,
    );
    if (chapter.isEmpty) return DotSeparatedText(info, style: style);
    return LayoutBuilder(
      builder: (context, box) {
        final name = Text(chapter, style: style, maxLines: 1, overflow: TextOverflow.ellipsis);
        final width = campusTextWidth(context, chapter, style: style) + campusTextWidth(context, ' · $info', style: style);
        if (width <= box.maxWidth) {
          return Row(children: [name, DotSeparatedText(' · $info', style: style)]);
        }
        return Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          spacing: CampusGap.hairline,
          children: [name, DotSeparatedText(info, style: style)],
        );
      },
    );
  }

  Widget _tail(BuildContext context) {
    final check = selected;
    final Widget slot;
    if (check != null) {
      slot = Checkbox(
        value: check,
        visualDensity: VisualDensity.standard,
        materialTapTargetSize: MaterialTapTargetSize.padded,
        onChanged: (_) => onSelect(),
        semanticLabel: '选择${row.title}',
      );
    } else if (loading) {
      slot = Semantics(
        label: '正在续读',
        child: const CampusProgressRing(size: 28, child: SizedBox.shrink()),
      );
    } else {
      slot = Builder(
        builder: (anchor) => IconButton(
          tooltip: '历史记录操作',
          enableFeedback: false,
          icon: CampusIcon(CampusIcons.manage, size: 20, color: CampusPalette.of(context).onSurfaceVariant),
          onPressed: () => onMenu(anchor),
          onLongPress: onSelect,
        ),
      );
    }
    return SizedBox.square(
      key: ValueKey('manga-history-tail-${row.mangaId}'),
      dimension: kMinInteractiveDimension,
      child: AnimatedSwitcher(
        duration: MediaQuery.disableAnimationsOf(context) ? Duration.zero : campusListDuration,
        layoutBuilder: (current, previous) => Stack(
          alignment: Alignment.center,
          children: [
            for (final old in previous) ExcludeSemantics(child: ExcludeFocus(child: IgnorePointer(child: old))),
            ?current,
          ],
        ),
        child: slot,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final palette = CampusPalette.of(context);
    final title = Theme.of(context).textTheme.titleMedium!.copyWith(
      color: dim ? palette.onSurfaceVariant : palette.onSurface,
    );
    return Ink(
      color: selected == true ? palette.selectedFill : Colors.transparent,
      child: Semantics(
        button: true,
        selected: selected,
        label: selected == null ? '继续阅读' : '切换选择',
        child: InkWell(
          splashFactory: NoSplash.splashFactory,
          enableFeedback: false,
          onTap: selected == null ? onResume : onSelect,
          onLongPress: onSelect,
          child: Padding(
            padding: const EdgeInsets.symmetric(vertical: CampusGap.medium),
            child: Row(
              children: [
                Semantics(
                  key: ValueKey('manga-history-cover-${row.mangaId}'),
                  container: true,
                  button: true,
                  label: selected == null ? '查看${row.title}详情' : '切换选择${row.title}',
                  child: SizedBox(
                    width: _coverArea,
                    child: Stack(
                      children: [
                        Padding(
                          padding: const EdgeInsets.symmetric(horizontal: CampusGap.medium),
                          child: ExcludeSemantics(
                            child: Opacity(
                              opacity: dim ? .5 : 1,
                              child: MangaCoverTile(path: row.coverPath, thumbnail: true, fallbackTitle: row.title),
                            ),
                          ),
                        ),
                        Positioned.fill(
                          child: Material(
                            type: MaterialType.transparency,
                            child: InkWell(
                              enableFeedback: false,
                              splashFactory: NoSplash.splashFactory,
                              onTap: selected == null ? onDetails : onSelect,
                              onLongPress: onSelect,
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    spacing: CampusGap.tight,
                    children: [
                      MangaBookTitle(row.title, style: title, maxLines: 2),
                      _subtitle(context),
                    ],
                  ),
                ),
                const SizedBox(width: CampusGap.tight),
                _tail(context),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
