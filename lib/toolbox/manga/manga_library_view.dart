import 'dart:async';
import 'dart:math';

import 'package:flutter/foundation.dart' show listEquals;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'package:superxd/domain/campus_log.dart';
import 'package:superxd/domain/manga_library_models.dart';
import 'package:superxd/domain/manga_query.dart';
import 'package:superxd/domain/manga_settings_models.dart';
import 'package:superxd/domain/manga_text_normalize.dart';
import 'package:superxd/domain/network_policy.dart';
import 'package:superxd/theme/campus_batch_bar.dart';
import 'package:superxd/theme/campus_empty.dart';
import 'package:superxd/theme/campus_glass_button.dart';
import 'package:superxd/theme/campus_glass_menu.dart';
import 'package:superxd/theme/campus_icons.dart';
import 'package:superxd/theme/campus_loading.dart';
import 'package:superxd/theme/campus_module_bar.dart';
import 'package:superxd/theme/campus_refresh.dart';
import 'package:superxd/theme/campus_tokens.dart';
import 'package:superxd/theme/campus_transitions.dart';
import 'package:superxd/theme/native_glass.dart';
import 'package:superxd/toolbox/manga/manga_category_picker.dart';
import 'package:superxd/toolbox/manga/manga_chapter_download.dart';
import 'package:superxd/toolbox/manga/manga_detail_page.dart';
import 'package:superxd/toolbox/manga/manga_global_search_page.dart';
import 'package:superxd/toolbox/manga/manga_library_settings.dart';
import 'package:superxd/toolbox/manga/manga_library_tiles.dart';
import 'package:superxd/toolbox/manga/manga_paged_list.dart';
import 'package:superxd/toolbox/manga/manga_parts.dart';
import 'package:superxd/toolbox/manga/manga_service.dart';
import 'package:superxd/toolbox/manga/manga_ui.dart';
import 'package:superxd/toolbox/manga/reader/manga_reader_page.dart';
import 'package:superxd/toolbox/toolbox_runtime.dart';

class MangaLibraryView extends StatefulWidget {
  const MangaLibraryView({
    super.key,
    required this.service,
    required this.runtime,
    required this.controller,
    required this.active,
    required this.searching,
    required this.onBack,
    required this.onSearch,
    required this.onImport,
    required this.onBrowse,
    required this.onMore,
    required this.incognito,
    required this.overview,
    required this.batch,
    this.host,
    this.onDownloadedOnlyChanged,
  });

  final MangaService service;
  final ToolboxRuntime runtime;
  final ScrollController controller;
  final bool active;
  final bool searching;
  final VoidCallback onBack;
  final VoidCallback onSearch;
  final VoidCallback onImport;
  final VoidCallback onBrowse;
  final VoidCallback onMore;
  final bool incognito;
  final MangaModuleOverview overview;
  final MangaLibraryBatch batch;
  final MangaShellHost? host;
  final ValueChanged<bool?>? onDownloadedOnlyChanged;

  @override
  State<MangaLibraryView> createState() => MangaLibraryViewState();
}

enum _Action { update, scan, random, select, layout }

// 全部用 null，默认分类是 0，其余分类都是正数。
const _uncollected = -1;
const _searchHint = '搜索书名或章节';

// 本机解析会去掉 AND，也会将残缺表达式当作普通词。发送前还要核对全角归一后的原文。
// 英文词内撇号和中文书名后的冒号不是语法符号。
final _querySyntax = RegExp(
  r'''[a-z]\s*:|[<=>"「」\u201c\u201d\u2018]|(?:^|[^a-z])['’]|['’](?:[^a-z]|$)|&&|\|\||(?:^|\s)(?:-|(?:and|or|not)(?:\s|$))''',
);

class _ShelfSlot {
  _ShelfSlot({this.scroll});

  final ScrollController? scroll;
  final memory = MangaPagedMemory();
  List<MangaLibraryEntry> items = const [];
  Future<bool>? reload;

  void release() {
    items = const [];
    reload = null;
  }
}

// [人工决策-2026-12-30 21:17:02] D2 书架跟手翻页，按分类分别记住位置。多选时只能点标签切栏。
class _ShelfPanel extends StatefulWidget {
  const _ShelfPanel({super.key, required this.keep, required this.slot, required this.child});

  final bool keep;
  final _ShelfSlot slot;
  final Widget child;

  @override
  State<_ShelfPanel> createState() => _ShelfPanelState();
}

class _ShelfPanelState extends State<_ShelfPanel> with AutomaticKeepAliveClientMixin {
  @override
  bool get wantKeepAlive => widget.keep;

  @override
  void didUpdateWidget(_ShelfPanel oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.keep != widget.keep) updateKeepAlive();
  }

  @override
  Widget build(BuildContext context) {
    super.build(context);
    return widget.child;
  }

  @override
  void dispose() {
    widget.slot.release();
    super.dispose();
  }
}

class MangaLibraryViewState extends State<MangaLibraryView> {
  MangaLibraryPreferences? _preferences;
  MangaModuleSettings _moduleSettings = const MangaModuleSettings();
  List<MangaCategory> _categories = const [];
  final _slots = <int?, _ShelfSlot>{};
  final _pages = PageController(keepPage: false);
  final _search = TextEditingController();
  final _focus = FocusNode();
  Object? _scope;
  List<int?> _order = const [null];
  int _pageIndex = 0;
  bool _aligning = false;
  int? _rangeStart;

  int? get _identity => _favorite ? _category : _uncollected;
  _ShelfSlot _slot(int? id) => _slots.putIfAbsent(
    id, () => _ShelfSlot(scroll: id == null ? null : ScrollController(keepScrollOffset: false)),
  );
  _ShelfSlot get _activeSlot => _slot(_identity);
  ScrollController get activeController => _activeSlot.scroll ?? widget.controller;
  List<MangaLibraryEntry> get _visibleItems => _activeSlot.items;

  int? _category;
  int? _resuming;
  String _query = '';
  bool _favorite = true;
  int _revision = 0;
  int _listRevision = 0;
  int _restoreRevision = 0;
  late int _filterRevision = widget.service.libraryFilterRevision;
  bool _failed = false;
  bool _busy = false;
  final _progress = ValueNotifier<double>(0);
  Completer<void>? _cancel;

  @override
  void initState() {
    super.initState();
    _search.addListener(_inputChanged);
    widget.service.addListener(_refresh);
    _refresh();
  }

  void _inputChanged() {
    final query = _search.text.trim();
    if (_query != query) setState(() => _query = query);
  }

  @override
  void didUpdateWidget(MangaLibraryView oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.service != widget.service) {
      oldWidget.service.removeListener(_refresh);
      widget.service.addListener(_refresh);
      _stop();
      _listRevision++;
      _category = null;
      _favorite = true;
      widget.batch.close();
      _search.clear();
      _preferences = null;
      _refresh();
    }
    if (!widget.searching && oldWidget.searching) _search.clear();
    final downloaded = widget.host?.downloadedOnly;
    if (downloaded != null && _preferences?.downloadedOnly != downloaded) {
      _preferences = _preferences?.copyWith(downloadedOnly: downloaded);
      if (downloaded) _stop();
    }
    if (!widget.active && oldWidget.active) {
      _listRevision++;
      _stop();
    }
  }

  void _stop() {
    if (_cancel?.isCompleted == false) _cancel!.complete();
  }

  @override
  void dispose() {
    _stop();
    _pages.dispose();
    for (final slot in _slots.values) {
      slot.scroll?.dispose();
    }
    _search.dispose();
    _focus.dispose();
    _progress.dispose();
    widget.service.removeListener(_refresh);
    super.dispose();
  }

  void _refresh() {
    final service = widget.service;
    if (_filterRevision != service.libraryFilterRevision) {
      // 重置包含临时选择的「未收藏」、分类及搜索词，不重建其他分支。
      _filterRevision = service.libraryFilterRevision;
      _favorite = true;
      _search.clear();
      _category = null;
    }
    if (_restoreRevision != service.restoreRevision) {
      _stop();
      _restoreRevision = service.restoreRevision;
      widget.batch.close();
      _category = null;
      // 列表收到同一次恢复通知就会开始回读。必须先作废旧代次，不能等下一帧误清新书库快照。
      _invalidateSlots();
    }
    unawaited(_readSettings());
  }

  Future<void> _readSettings() async {
    final revision = ++_revision;
    final workspace = widget.service.workspace;
    // 模式条不依赖分类或显示设置。复用同一笔查询，分类回读失败也能准确展示离线限制。
    Future<MangaLibraryPreferences> readPreferences() async {
      try {
        final value = await workspace.preferences();
        if (mounted && revision == _revision) widget.onDownloadedOnlyChanged?.call(value.downloadedOnly);
        return value;
      } catch (_) {
        if (mounted && revision == _revision) widget.onDownloadedOnlyChanged?.call(null);
        rethrow;
      }
    }
    final before = (_preferences, _moduleSettings);
    try {
      final (preferences, categories, settings) = await (
        readPreferences(), workspace.categories(), workspace.moduleSettings(),
      ).wait;
      if (!mounted || revision != _revision) return;
      setState(() {
        _failed = false;
        // 刷新期间若弹层刚保存了新值，旧的查询结果不得覆盖它。
        if (_preferences == before.$1) _preferences = preferences;
        _categories = categories;
        if (_moduleSettings == before.$2) _moduleSettings = settings;
        if (_preferences!.downloadedOnly) _stop();
        final live = {null, _uncollected, for (final category in categories) category.id};
        for (final id in _slots.keys.where((id) => !live.contains(id)).toList()) {
          final retired = _slots.remove(id)!;
          WidgetsBinding.instance.addPostFrameCallback((_) => retired.scroll?.dispose());
        }
      });
    } catch (error, stack) {
      campusLog('[Manga] action=librarySettings errorType=${error.runtimeType}\n$stack');
      if (mounted && revision == _revision) setState(() => _failed = true);
    }
  }

  Future<bool> _save(MangaLibraryPreferences updated, bool favorite, {bool Function()? canReport}) async {
    if (_busy || !mounted) return false;
    setState(() => _busy = true);
    final service = widget.service;
    final restore = service.restoreRevision;
    try {
      if (updated != _preferences) {
        updated = await service.editLibraryPreferences(
          (latest) => updated.copyWith(downloadedOnly: latest.downloadedOnly),
        );
      }
      if (!mounted || widget.service != service || service.restoreRevision != restore) return false;
      setState(() {
        if (_favorite != favorite) _category = null;
        _preferences = updated;
        _favorite = favorite;
      });
      return true;
    } catch (error, stack) {
      if (mounted && (canReport?.call() ?? _canNavigate(service, restore))) {
        showMangaError(context, error, stack, message: '书架设置未保存');
      } else {
        campusLog('[Manga] action=saveShelf errorType=${error.runtimeType}\n$stack');
      }
      return false;
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<bool> _saveModuleSettings(MangaModuleSettings before, MangaModuleSettings next, bool Function() canReport) async {
    if (_busy || !mounted) return false;
    setState(() => _busy = true);
    final service = widget.service;
    final restore = service.restoreRevision;
    bool current() => mounted && widget.service == service && service.restoreRevision == restore;
    try {
      // 保活书架和弹层都可能早于线路、下载或安全设置。只合并这次实际改过的显示项。
      final latest = await service.workspace.moduleSettings();
      if (!current()) return false;
      final settings = latest.copyWith(
        portraitColumns: before.portraitColumns == next.portraitColumns ? null : next.portraitColumns,
        landscapeColumns: before.landscapeColumns == next.landscapeColumns ? null : next.landscapeColumns,
        showUnreadBadge: before.showUnreadBadge == next.showUnreadBadge ? null : next.showUnreadBadge,
        showDownloadedBadge: before.showDownloadedBadge == next.showDownloadedBadge ? null : next.showDownloadedBadge,
        showLocalBadge: before.showLocalBadge == next.showLocalBadge ? null : next.showLocalBadge,
        showLanguageBadge: before.showLanguageBadge == next.showLanguageBadge ? null : next.showLanguageBadge,
        showContinueButton: before.showContinueButton == next.showContinueButton ? null : next.showContinueButton,
        showCategoryTabs: before.showCategoryTabs == next.showCategoryTabs ? null : next.showCategoryTabs,
        showLibraryCount: before.showLibraryCount == next.showLibraryCount ? null : next.showLibraryCount,
      );
      await service.saveModuleSettings(settings);
      if (!current()) return false;
      setState(() => _moduleSettings = settings);
      return true;
    } catch (error, stack) {
      if (mounted && canReport()) {
        showMangaError(context, error, stack, message: '书架显示设置未保存');
      } else {
        campusLog('[Manga] action=saveShelfDisplay errorType=${error.runtimeType}\n$stack');
      }
      return false;
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  void _settings() {
    FocusScope.of(context).unfocus();
    // 以弹层上次保存成功的值作差，连续操作时不把后台合并进来的字段当作用户修改。
    final service = widget.service;
    final restore = service.restoreRevision;
    bool current() => mounted && widget.service == service && service.restoreRevision == restore;
    final initial = _moduleSettings;
    final preferences = _preferences!;
    var saved = initial;
    showCampusSheet<void>(
      context: context,
      builder: (sheet) {
        // 弹层关闭后仍需写完连续修改，失败只提示仍在前台的原面板。
        bool canReport() => current() && widget.active && !widget.batch.active && mangaCanAct(sheet, service, restore);
        return MangaLibrarySettings(
          initial: preferences,
          favorite: _favorite,
          onChanged: (value, favorite) async => current() && await _save(value, favorite, canReport: canReport),
          moduleSettings: initial,
          onModuleSettingsChanged: (next) async {
            if (!current() || !await _saveModuleSettings(saved, next, canReport)) return false;
            saved = next;
            return true;
          },
        );
      },
    );
  }

  bool get _allowUpdate {
    final policy = widget.runtime.network;
    return _preferences?.downloadedOnly == false &&
        policy?.allows(NetworkService.mangaAuto) != false &&
        policy?.allows(NetworkService.mangaBrowse) != false &&
        policy?.allows(NetworkService.mangaRemote) != false;
  }

  Future<void> _menu(BuildContext anchor) async {
    FocusScope.of(context).unfocus();
    final service = widget.service;
    final revision = service.restoreRevision;
    final lock = service.lockRevision;
    bool current() => _canNavigate(service, revision, lock: lock) && anchor.mounted && !_busy;
    if (!current()) return;
    final list = _listRevision;
    final action = await showCampusMenu<_Action>(
      anchor,
      items: [
        if (_allowUpdate)
          const CampusMenuItem(value: _Action.update, icon: CampusIcons.sync, label: '检查更新'),
        const CampusMenuItem(value: _Action.scan, icon: CampusIcons.folder, label: '重扫本地漫画'),
        const CampusMenuItem(value: _Action.random, icon: CampusIcons.shuffle, label: '随机来一本'),
        if (_visibleItems.isNotEmpty)
          const CampusMenuItem(value: _Action.select, icon: CampusIcons.logicgrid, label: '批量选择'),
        const CampusMenuItem(value: _Action.layout, icon: CampusIcons.nonogram, label: '封面布局'),
      ],
    );
    if (!mounted || !anchor.mounted || action == null || !current()) return;
    switch (action) {
      case _Action.update:
        if (_allowUpdate) await _refreshShelf(pull: true);
      case _Action.scan:
        await _refreshShelf();
      case _Action.random:
        await _randomBook();
      case _Action.select:
        _select(list);
      case _Action.layout:
        final mode = await showCampusMenu<MangaViewMode>(
          anchor,
          selected: _preferences!.view,
          items: mangaLibraryLayouts,
        );
        if (!mounted || mode == null || mode == _preferences?.view || !current()) return;
        await _save(_preferences!.copyWith(view: mode), _favorite);
    }
  }

  Future<void> _randomBook() async {
    setState(() => _busy = true);
    final service = widget.service;
    final revision = service.restoreRevision;
    final lock = service.lockRevision;
    final list = _listRevision;
    final preferences = _preferences!;
    final category = _category;
    final query = _query;
    bool current() => _canNavigate(service, revision, lock: lock) && list == _listRevision &&
        category == _category && query == _query;
    try {
      // 复用书架随机排序和筛选条件，只取一本，不改变书架排序或滚动位置。
      final books = await widget.service.workspace.library(
        preferences: preferences.copyWith(sort: MangaSort.random, randomSeed: Random().nextInt(1 << 31)),
        categoryId: category,
        favorite: _favorite,
        downloadedOnly: preferences.downloadedOnly,
        query: query,
        limit: 1,
      );
      if (!mounted || !current()) return;
      if (books.isEmpty) {
        showCampusToast(context, '当前书架没有可选漫画');
      } else {
        _open(books.first, list);
      }
    } catch (error, stack) {
      if (mounted && current()) {
        showMangaError(context, error, stack, message: '随机选书失败');
      } else {
        campusLog('[Manga] action=randomShelf errorType=${error.runtimeType}\n$stack');
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  bool _canNavigate(MangaService service, int revision, {int? lock}) =>
      mounted && widget.active && !widget.batch.active && widget.service == service &&
      mangaCanAct(context, service, revision, lockRevision: lock);

  Future<void> _resume(MangaLibraryEntry entry) async {
    if (_resuming != null || _busy || widget.batch.active || !_visibleItems.contains(entry)) return;
    setState(() => _resuming = entry.id);
    final service = widget.service;
    final revision = service.restoreRevision;
    final list = _listRevision;
    final navigation = service.navigationRevision;
    try {
      final book = await service.workspace.manga(entry.id);
      if (!mounted || navigation != service.navigationRevision || list != _listRevision || !_canNavigate(service, revision)) return;
      final resume = book?.resume;
      if (resume == null) {
        showCampusToast(context, book?.downloadedOnly == true ? '暂无可读的离线章节' : '暂无可阅读章节');
        return;
      }
      Navigator.push(
        context,
        CampusPageRoute<void>(
          builder: (_) => MangaReaderPage(
            runtime: widget.runtime, service: service, chapterId: resume.chapterId, restart: resume.restart,
          ),
        ),
      );
    } catch (error, stack) {
      if (mounted && list == _listRevision && _canNavigate(service, revision)) {
        showMangaError(context, error, stack, message: '打开章节失败');
      } else {
        campusLog('[Manga] action=resumeShelf errorType=${error.runtimeType}\n$stack');
      }
    } finally {
      if (mounted) setState(() => _resuming = null);
    }
  }

  Future<void> _refreshShelf({bool pull = false}) async {
    final service = widget.service;
    final revision = service.restoreRevision;
    final lock = service.lockRevision;
    bool current() => _canNavigate(service, revision, lock: lock);
    if (_busy || !current()) return;
    final network = widget.runtime.network;
    // 书架下拉可能涉及多个图源。自动联网受限或仅限已下载时，与菜单重扫一样只读本地目录。
    bool localOnly() => !_allowUpdate;
    void checkPolicy() {
      if (localOnly()) _stop();
    }
    final cancel = pull && !localOnly() ? Completer<void>() : null;
    _progress.value = 0;
    setState(() {
      _busy = true;
      _cancel = cancel;
    });
    // 读图源分组期间也可能退到后台。离开后即便立即回来，本次下拉也不能继续发请求。
    final lifecycle = cancel == null ? null : AppLifecycleListener(onHide: _stop);
    final changes = cancel != null && network is Listenable ? network as Listenable : null;
    changes?.addListener(checkPolicy);
    if (cancel != null) service.lockChanges.addListener(_stop);
    try {
      final sources = cancel == null ? const <MangaSourceGroup>[] : await service.workspace.librarySources();
      if (!mounted || !current() || cancel?.isCompleted == true) return;
      final slot = _activeSlot;
      slot.reload = null;
      final String summary;
      if (cancel != null && !localOnly() && sources.any((source) => !source.sourceId.isLocal)) {
        final result = await service.workspace.updateLibrary(
          cancel: cancel.future,
          onProgress: (progress) {
            if (mounted && progress.total > 0) _progress.value = progress.completed / progress.total;
          },
        );
        summary = mangaUpdateSummary(result);
        service.refresh();
      } else {
        if (cancel != null) setState(() => _cancel = null);
        summary = mangaScanSummary(await service.scanLocal());
      }
      // refresh 同步通知列表，但回读期间屏上仍是不可点的旧封面。
      final reload = slot.reload;
      if (reload == null || !await reload || reload != slot.reload) return;
      if (mounted && current()) showCampusToast(context, summary);
    } catch (error, stack) {
      if (mounted && current()) {
        showMangaError(context, error, stack, message: mangaRemoteError(error, '刷新书架失败'));
      } else {
        campusLog('[Manga] action=refreshShelf errorType=${error.runtimeType}\n$stack');
      }
    } finally {
      if (cancel != null) service.lockChanges.removeListener(_stop);
      changes?.removeListener(checkPolicy);
      lifecycle?.dispose();
      if (mounted) {
        setState(() {
          _busy = false;
          _cancel = null;
        });
      }
    }
  }

  void _select(int list, [MangaLibraryEntry? entry]) {
    if (!mounted || !widget.active || _busy || list != _listRevision || !mangaCanAct(context, widget.service, _restoreRevision) ||
        _visibleItems.isEmpty || entry != null && !_visibleItems.contains(entry)) {
      return;
    }
    FocusScope.of(context).unfocus();
    final batch = widget.batch;
    final start = batch.active ? _rangeStart : null;
    _rangeStart = entry?.id;
    if (entry != null && start != null && entry.id != start) {
      final index = _visibleItems.indexWhere((item) => item.id == start);
      final end = _visibleItems.indexOf(entry);
      if (index >= 0 && end >= 0) {
        batch._selectRange(_visibleItems.getRange(min(index, end), max(index, end) + 1));
        return;
      }
    }
    batch.select(_favorite, entry);
  }

  void _open(MangaLibraryEntry entry, int list) {
    if (!mounted || !widget.active || list != _listRevision) return;
    if (widget.batch.active) {
      if (widget.batch._busy || !mangaCanAct(context, widget.service, _restoreRevision)) return;
      widget.batch.select(_favorite, entry);
      _rangeStart = widget.batch._selected.containsKey(entry.id) ? entry.id : null;
      return;
    }
    Navigator.push(
      context,
      CampusPageRoute<void>(
        builder: (_) => MangaDetailPage(
          service: widget.service, runtime: widget.runtime, mangaId: entry.id, initialEntry: entry,
        ),
      ),
    );
  }

  // 只有默认分类下确实有藏书时才计入。系统默认分类始终由数据库推导。
  List<MangaCategory> get _tabs {
    if (!_favorite || !_moduleSettings.showCategoryTabs) return const [];
    final nonempty = (widget.overview.categoryCounts[0] ?? 0) > 0;
    final tabs = _categories.where((c) => !c.isDefault || nonempty).toList();
    return tabs.length >= 2 ? tabs : const [];
  }

  bool get _filtered => !_favorite || (_preferences != null && hasMangaFilters(_preferences!));

  Future<void> _leaveOfflineMode() async {
    if (_busy) return;
    widget.batch.close();
    final host = widget.host;
    if (host != null) {
      await host.setDownloadedOnly(false);
      return;
    }
    final service = widget.service;
    final revision = service.restoreRevision;
    setState(() => _busy = true);
    try {
      await service.setDownloadedOnly(false);
    } catch (error, stack) {
      if (mounted && _canNavigate(service, revision)) {
        showMangaError(context, error, stack, message: '模式切换失败');
      } else {
        campusLog('[Manga] action=closeDownloadedOnly errorType=${error.runtimeType}\n$stack');
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Widget? _searchSources(String query, {bool empty = false}) {
    if (!widget.searching || widget.batch.active || query.isEmpty || query.length > 512) return null;
    // 书架筛选表达式只在本机使用，普通关键词由用户点按后交给全局搜源。
    if (_querySyntax.hasMatch(normalizeMangaSearchText(query))) return null;
    final groups = MangaQuery.parse(query).groups;
    if (groups.length != 1 || groups.single.any((term) => term.negated || term.field != MangaQueryField.any)) return null;
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: CampusGap.large),
      child: Center(
        child: FilledButton.tonalIcon(
          onPressed: () {
            if (query != _query || !_canNavigate(widget.service, _restoreRevision)) return;
            FocusScope.of(context).unfocus();
            Navigator.push(
              context,
              CampusPageRoute<void>(
                builder: (_) => MangaGlobalSearchPage(
                  service: widget.service, runtime: widget.runtime,
                  detailBuilder: MangaDetailPage.new,
                  initialQuery: query,
                ),
              ),
            );
          },
          icon: const CampusIcon(CampusIcons.search),
          label: Text(empty ? '在图源中搜索' : '在图源中搜索「$query」', maxLines: 1, overflow: TextOverflow.ellipsis),
        ),
      ),
    );
  }

  Widget _empty(int? id, String query) {
    final preferences = _preferences!;
    if (query.isNotEmpty) {
      return CampusActivityEmpty(
        icon: CampusIcons.search,
        title: '书架里没有找到',
        action: _searchSources(query, empty: true) ?? mangaAction('清除搜索', CampusIcons.close, () {
          widget.batch.close();
          _search.clear();
        }),
      );
    }
    if (hasMangaFilters(preferences)) {
      return CampusActivityEmpty(
        icon: CampusIcons.filter,
        title: '没有符合条件的漫画',
        action: mangaAction('清除筛选', CampusIcons.restore, () {
          widget.batch.close();
          unawaited(_save(clearMangaFilters(preferences), _favorite));
        }),
      );
    }
    if (preferences.downloadedOnly) {
      return CampusActivityEmpty(
        icon: CampusIcons.download,
        title: '还没有离线漫画',
        action: mangaAction('关闭仅限已下载', CampusIcons.close, _leaveOfflineMode),
      );
    }
    if (id == _uncollected) {
      return CampusActivityEmpty(
        icon: CampusIcons.library,
        title: '没有未收藏的漫画',
        action: mangaAction('返回书架', CampusIcons.library, () {
          widget.batch.close();
          unawaited(_save(preferences, true));
        }),
      );
    }
    if (id != null) {
      return CampusActivityEmpty(
        icon: CampusIcons.tags,
        title: '此分类还没有漫画',
        action: mangaAction('查看全部', CampusIcons.library, () => _selectPage(0)),
      );
    }
    return MangaLibraryEmpty(
      onImport: () {
        widget.batch.close();
        widget.onImport();
      },
      onBrowse: () {
        widget.batch.close();
        widget.onBrowse();
      },
    );
  }

  void _selectPage(int index) {
    if (!_pages.hasClients || _aligning || _busy || widget.batch._busy || !widget.active ||
        index >= _order.length || !_pages.position.hasContentDimensions) {
      return;
    }
    _focus.unfocus();
    // 跨越很多分类时不要为了过场而逐页查库。
    if ((_pageIndex - index).abs() > 1 || MediaQuery.disableAnimationsOf(context)) {
      _pages.jumpToPage(index);
    } else {
      unawaited(_pages.animateToPage(index, duration: const Duration(milliseconds: 260), curve: Curves.easeOutCubic));
    }
  }

  void _syncSelected(List<MangaLibraryEntry> items) {
    final batch = widget.batch;
    if (!batch.active || batch._busy) return;
    for (final item in items) {
      if (batch._selected.containsKey(item.id)) batch._selected[item.id] = item.categoryIds;
    }
  }

  void _pageChanged(int index) {
    if (_aligning || index == _pageIndex || index >= _order.length) return;
    if (widget.batch._busy || _busy) {
      _alignPage();
      return;
    }
    setState(() {
      _pageIndex = index;
      _category = _favorite ? _order[index] : null;
      _listRevision++;
      _rangeStart = null;
      _syncSelected(_visibleItems);
    });
  }

  // 数据顺序改变时按稳定分类定位，屏蔽旧物理页码在布局调整时发出的通知。
  void _alignPage() {
    if (_aligning) return;
    _aligning = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      if (_pages.hasClients) _pages.jumpToPage(_pageIndex);
      _aligning = false;
    });
  }

  void _preparePages(List<MangaCategory> tabs, MangaLibraryPreferences preferences) {
    final order = <int?>[if (_favorite) null else _uncollected, for (final tab in tabs) tab.id];
    final previous = _identity;
    if (!order.contains(previous)) _category = null;
    final selected = order.indexOf(_identity);
    // 读取失败会卸载 PageView。重试后控制器从 0 起步，分类未变也要恢复选中页。
    final remount = !_failed && !_pages.hasClients && selected != 0;
    if (remount || !listEquals(order, _order) || selected != _pageIndex) {
      _order = order;
      _pageIndex = selected;
      _alignPage();
    }
    final scope = (
      widget.service, _filterRevision, _query, _favorite,
      preferences.sort, preferences.descending, preferences.randomSeed, preferences.unread, preferences.started,
      preferences.downloaded, preferences.downloadedOnly, preferences.bookmarked, preferences.completed,
    );
    if (_scope != scope) {
      _scope = scope;
      _invalidateSlots();
    } else if (previous != _identity) {
      _listRevision++;
      _rangeStart = null;
    }
  }

  void _invalidateSlots() {
    _listRevision++;
    _rangeStart = null;
    // 未挂载页也失效，确保 A → B → A 不会复用初次 A 的窗口。
    for (final slot in _slots.values) {
      slot.release();
      slot.memory.clear();
    }
  }

  Widget _panel(int index, MangaLibraryPreferences preferences) {
    final id = _order[index];
    final categoryId = id == _uncollected ? null : id;
    final slot = _slot(id);
    final batch = widget.batch;
    final favorite = _favorite;
    final scope = _scope;
    final service = widget.service;
    bool current() => mounted && _identity == id && _scope == scope && widget.active;
    return _ShelfPanel(
      key: ValueKey<int?>(id),
      keep: (_pageIndex - index).abs() <= 1,
      slot: slot,
      child: IgnorePointer(
        ignoring: !current() || batch._busy,
        child: MangaPagedList<MangaLibraryEntry>(
          service: service,
          controller: slot.scroll ?? widget.controller,
          memory: slot.memory,
          active: current(),
          searching: widget.searching,
          hint: _searchHint,
          showSearchField: false,
          externalQuery: _query,
          incognito: widget.incognito,
          idOf: (item) => item.id,
          appendPaused: batch._busy,
          canChangeWindow: () => current() && !batch._busy,
          refreshControl: batch.active ? null : CampusRefreshControl(
            onRefresh: () async {
              if (current()) await _refreshShelf(pull: true);
            },
          ),
          // 只有列表需要查章节进度，切换时保留现有条目和滚动位置。
          projection: preferences.view == MangaViewMode.list,
          filter: (
            preferences.sort, preferences.descending, preferences.randomSeed, preferences.unread, preferences.started,
            preferences.downloaded, preferences.downloadedOnly, preferences.bookmarked, preferences.completed,
            categoryId, favorite, _filterRevision,
          ),
          load: (query, offset, limit) => service.workspace.library(
            preferences: preferences,
            categoryId: categoryId,
            favorite: favorite,
            downloadedOnly: preferences.downloadedOnly,
            query: query,
            offset: offset,
            limit: limit,
          ),
          onReload: (reload) => slot.reload = reload,
          onItemsChanged: (items) {
            if (!mounted || scope != _scope) return;
            slot.items = items;
            if (id != _identity) return;
            if (items.isEmpty) {
              _listRevision++;
              _rangeStart = null;
            }
            if (batch.active) {
              _syncSelected(items);
              setState(() {});
            }
          },
          sliverBuilder: (context, items) {
            final list = _listRevision;
            final tiles = mangaLibraryTiles(
              context,
              items: items,
              mode: preferences.view,
              settings: _moduleSettings,
              onResume: (entry) {
                if (current() && list == _listRevision) unawaited(_resume(entry));
              },
              resuming: _resuming,
              selected: batch.active ? batch._selected.keys.toSet() : null,
              onTap: _busy || batch._busy ? null : (entry) {
                if (current() && _visibleItems.contains(entry)) _open(entry, list);
              },
              onLongPress: _busy || batch._busy ? null : (entry) {
                if (current()) _select(list, entry);
              },
            );
            final search = _searchSources(_query);
            if (search == null) return tiles;
            return SliverMainAxisGroup(slivers: [
              SliverToBoxAdapter(child: Padding(padding: const EdgeInsets.only(bottom: CampusGap.small), child: search)),
              tiles,
            ]);
          },
          emptyBuilder: (_, query) => _empty(id, query),
        ),
      ),
    );
  }

  Widget _shelf(List<MangaCategory> tabs, MangaLibraryPreferences preferences) {
    final batch = widget.batch;
    final disableSwipe = tabs.isEmpty || batch.active || _busy || (campusIos && widget.searching);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (tabs.isNotEmpty)
          IgnorePointer(
            ignoring: batch._busy || _busy,
            child: MangaTabs(
              labels: ['全部', for (final tab in tabs) tab.name],
              counts: _moduleSettings.showLibraryCount ? [
                widget.overview.totalCount, for (final tab in tabs) widget.overview.categoryCounts[tab.id] ?? 0,
              ] : null,
              selected: _pageIndex,
              progress: _pages,
              onSelected: _selectPage,
            ),
          ),
        Expanded(
          child: PageView.builder(
            controller: _pages,
            physics: disableSwipe ? const NeverScrollableScrollPhysics() : null,
            onPageChanged: _pageChanged,
            itemCount: _order.length,
            findChildIndexCallback: (key) {
              final index = _order.indexOf((key as ValueKey<int?>).value);
              return index < 0 ? null : index;
            },
            itemBuilder: (_, index) => _panel(index, preferences),
          ),
        ),
      ],
    );
  }

  CampusModuleBar _bar() {
    final ready = _preferences != null && !_failed && !_busy;
    final batch = widget.batch;
    final text = Theme.of(context).textTheme;
    final count = _moduleSettings.showLibraryCount && _favorite ? widget.overview.totalCount : 0;
    return CampusModuleBar(
      title: batch.active
          ? Text(
              batch._selected.isEmpty ? '选择漫画' : mangaSelectionTitle(context, batch._selected.length, '本'),
              style: text.titleLarge, maxLines: 1, overflow: TextOverflow.ellipsis,
            )
          : Semantics(
              header: true,
              child: Row(
                mainAxisSize: MainAxisSize.min,
                spacing: CampusGap.tight + CampusGap.hairline,
                children: [
                  Text(_favorite ? '书架' : '未收藏', style: text.titleLarge, maxLines: 1),
                  if (count > 0)
                    Flexible(child: Text('$count', style: text.bodyMedium, maxLines: 1, overflow: TextOverflow.ellipsis)),
                ],
              ),
            ),
      onBack: widget.onBack,
      closing: batch.active,
      search: !widget.searching || batch.active ? null : CampusBarSearch(
        controller: _search,
        focusNode: _focus,
        hint: _searchHint,
        onExit: widget.onSearch,
        handleBack: false,
        enableIMEPersonalizedLearning: !widget.incognito,
      ),
      actions: batch.active ? mangaSelectionActions(
        allSelected: batch.allSelected(_visibleItems),
        enabled: ready && !batch._busy && _visibleItems.isNotEmpty,
        onToggleAll: () {
          _rangeStart = null;
          batch.toggleSelectAll(_visibleItems);
        },
        onInvert: () {
          _rangeStart = null;
          batch.invertSelection(_visibleItems);
        },
      ) : [
        CampusGlassCircleButton(
          label: '搜索', size: 44, onPressed: _busy ? null : widget.onSearch,
          icon: const CampusIcon(CampusIcons.search),
        ),
        CampusGlassCircleButton(
          label: '筛选与排序',
          size: 44,
          active: _filtered,
          onPressed: ready ? _settings : null,
          icon: const CampusIcon(CampusIcons.filter),
        ),
        if (_cancel case final cancel?)
          ValueListenableBuilder(
            valueListenable: _progress,
            builder: (_, progress, _) => CampusGlassCircleButton(
              label: '停止',
              size: 44,
              busy: true,
              progress: progress > 0 ? progress : null,
              onPressed: cancel.isCompleted ? null : () => setState(_stop),
              icon: const CampusIcon(CampusIcons.stop, size: 16),
            ),
          )
        else
          CampusMenuButton(label: '书架操作', busy: _busy, onOpen: ready ? _menu : null),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    final tabs = _tabs;
    if (_preferences != null) _preparePages(tabs, _preferences!);
    return Scaffold(
      appBar: _bar(),
      body: MangaModeStrip(
        host: widget.host,
        child: SafeArea(
          bottom: false,
          child: Center(
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 900),
              child: _failed || _preferences == null
                  ? mangaScrollPlaceholder(
                      controller: widget.controller,
                      child: _failed
                          ? CampusLoadError(message: '书架加载失败', onRetry: _refresh)
                          : const CampusLoading(label: '正在打开书架'),
                    )
                  : _shelf(tabs, _preferences!),
            ),
          ),
        ),
      ),
    );
  }
}

enum _Batch {
  categories('分类', '分配分类', CampusIcons.tags),
  read('标已读', '标记已读', CampusIcons.eye),
  unread('标未读', '标记未读', CampusIcons.eyeClosed),
  download('下载未读', '下载未读', CampusIcons.download),
  remove('移出书架', '移出书架', CampusIcons.unfavorite),
  add('加入书架', '加入书架', CampusIcons.favorite);

  const _Batch(this.label, this.action, this.icon);
  final String label;
  final String action;
  final IconData icon;
}

/// 书架持有选中的书和分类快照，外壳用同一份状态在底栏原位切换操作。
class MangaLibraryBatch extends ChangeNotifier {
  bool _active = false;
  bool get active => _active;
  bool _favorite = true;
  _Batch? _action;
  bool get _busy => _action != null;
  final _selected = <int, Set<int>>{};

  void select(bool favorite, [MangaLibraryEntry? entry]) {
    if (_busy) return;
    if (!active) unawaited(HapticFeedback.selectionClick());
    _favorite = favorite;
    if (entry != null && _selected.remove(entry.id) == null) _selected[entry.id] = entry.categoryIds;
    // 菜单可先进入选择模式；点掉最后一本时自动退出。
    _active = entry == null || _selected.isNotEmpty;
    notifyListeners();
  }

  bool allSelected(List<MangaLibraryEntry> items) =>
      items.isNotEmpty && items.every((entry) => _selected.containsKey(entry.id));

  void _selectRange(Iterable<MangaLibraryEntry> items) {
    if (_busy) return;
    for (final entry in items) {
      _selected[entry.id] = entry.categoryIds;
    }
    _active = _selected.isNotEmpty;
    notifyListeners();
  }

  // 只操作当前已加载的一组，其他分类或分页中已经选中的漫画保持不变。
  void toggleSelectAll(List<MangaLibraryEntry> items) {
    if (!active || _busy) return;
    if (allSelected(items)) return invertSelection(items);
    _selectRange(items);
  }

  void selectAll(List<MangaLibraryEntry> items) => toggleSelectAll(items);

  void invertSelection(List<MangaLibraryEntry> items) {
    if (!active || _busy) return;
    for (final entry in items) {
      if (_selected.remove(entry.id) == null) _selected[entry.id] = entry.categoryIds;
    }
    _active = _selected.isNotEmpty;
    notifyListeners();
  }

  void close() {
    if (!active || _busy) return;
    _selected.clear();
    _active = false;
    notifyListeners();
  }

  void _categoryDeleted(int id) {
    _selected.updateAll((_, groups) => groups.contains(id) ? (Set.of(groups)..remove(id)) : groups);
  }

  // 无需覆盖分类的书由调用方一次入架，只有补分类的子集单独提交。
  Future<bool> _addUngrouped(
    BuildContext context,
    MangaService service,
    bool Function() current,
    bool Function() ownsBatch,
    VoidCallback refreshLock,
  ) async {
    final ungrouped = Map.fromEntries(_selected.entries.where((item) => item.value.isEmpty));
    if (ungrouped.isEmpty) return true;
    final workspace = service.workspace;
    final target = (await workspace.moduleSettings()).defaultCategoryId;
    if (target == 0) return true;
    final groups = await workspace.categories();
    if (!context.mounted || !current()) return false;
    final editable = groups.where((group) => !group.isDefault);
    if (editable.isEmpty) return true;
    // 询问或失效时先选分类，取消不能提前收藏另一组。
    if (target != null && editable.any((group) => group.id == target)) {
      await workspace.setFavorite(ungrouped.keys.toSet(), true, categoryIds: {target});
    } else if (!await pickMangaCategories(
      context, service, ungrouped, addToLibrary: true, isCurrent: ownsBatch,
      onCategoryDeleted: _categoryDeleted,
    )) {
      return false;
    } else if (context.mounted && ownsBatch() && (!service.mangaPinEnabled || service.mangaUnlocked)) {
      // 用户在分类弹层解锁后主动点击「加入书架」重试成功时，刷新本轮锁定代次以便继续其余已分类书目。
      refreshLock();
    }
    // 混合批次第二步失败也不能重发已成功的分类覆盖。
    for (final id in ungrouped.keys) {
      _selected.remove(id);
    }
    return true;
  }

  Future<void> _run(BuildContext context, MangaService service, _Batch action, bool Function() owner) async {
    if (!active || _selected.isEmpty || _busy) return;
    final restore = service.restoreRevision;
    var lock = service.lockRevision;
    final count = _selected.length;
    bool ownsBatch() => context.mounted && active && owner();
    bool ownsLock() => ownsBatch() && service.lockRevision == lock;
    bool current() => ownsBatch() && mangaCanAct(context, service, restore, lockRevision: lock);
    if (!current()) return;
    _action = action;
    notifyListeners();
    try {
      if (action == _Batch.categories) {
        final saved = await pickMangaCategories(
          context, service, _selected, isCurrent: ownsBatch, onCategoryDeleted: _categoryDeleted,
        );
        if (!saved) return;
      } else if (action == _Batch.download) {
        if (!await downloadUnreadManga(context, service, _selected.keys, isCurrent: ownsLock)) return;
      } else {
        final favorite = action == _Batch.add || action == _Batch.remove;
        final confirmed = await showCampusConfirm(
          context,
          title: '将所选 ${_selected.length} 本漫画${action.action}？',
          message: favorite
              ? '会保留本地文件、阅读进度和笔记。'
              : action == _Batch.read
              ? '所选漫画的可见章节都会标记为已读。'
              : '所选漫画的可见章节都会重置页码并标记为未读。',
          action: action.action,
          destructive: action == _Batch.unread || action == _Batch.remove,
        );
        if (!context.mounted || !confirmed || !current()) return;
        if (favorite) {
          final add = action == _Batch.add;
          if (add && !await _addUngrouped(context, service, current, ownsBatch, () => lock = service.lockRevision)) {
            return;
          }
          if (_selected.isNotEmpty) {
            if (!current()) return;
            await service.workspace.setFavorite(_selected.keys.toSet(), add);
          }
        } else {
          await service.workspace.markAllRead(_selected.keys.toSet(), action == _Batch.read);
        }
        service.refresh();
        if (context.mounted && current()) {
          showCampusToast(context, '已更新 $count 本漫画');
        }
      }
      _selected.clear();
      _active = false;
    } catch (error, stack) {
      final added = count - _selected.length;
      if (context.mounted && current()) {
        showMangaError(context, error, stack, message: added > 0 ? '已加入 $added 本，其余漫画可重试' : '操作失败，请重试');
      } else {
        campusLog('[Manga] action=libraryBatch errorType=${error.runtimeType}\n$stack');
      }
    } finally {
      if (restore != service.restoreRevision || !ownsBatch()) {
        _selected.clear();
        _active = false;
      } else if (_active && _selected.length < count) {
        service.refresh();
      }
      _action = null;
      if (context.mounted) notifyListeners();
    }
  }
}

class MangaBatchBar extends StatefulWidget {
  const MangaBatchBar({super.key, required this.batch, required this.service, this.host});

  final MangaLibraryBatch batch;
  final MangaService service;
  final MangaShellHost? host;

  @override
  State<MangaBatchBar> createState() => _MangaBatchBarState();
}

class _MangaBatchBarState extends State<MangaBatchBar> {
  // 同一底栏可原位换服务或批次，旧弹层只能向发起它的那一代提交。
  Object _owner = Object();

  @override
  void didUpdateWidget(MangaBatchBar oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.batch != widget.batch || oldWidget.service != widget.service) _owner = Object();
  }

  @override
  Widget build(BuildContext context) {
    final batch = widget.batch;
    final owner = _owner;
    bool current() => mounted && owner == _owner && (widget.host?.ownsReplacement(batch) ?? true);
    final enabled = !batch._busy && batch._selected.isNotEmpty;
    return CampusBatchBar(
      count: batch._selected.length,
      actions: [
        for (final action in [
          _Batch.download, _Batch.read, _Batch.unread, _Batch.categories, batch._favorite ? _Batch.remove : _Batch.add,
        ])
          CampusBatchButton(
            action: action.action,
            label: action.label,
            compact: switch (action) {
              _Batch.download => '下载',
              _Batch.read => '已读',
              _Batch.unread => '未读',
              _Batch.remove => '移出',
              _Batch.add => '加入',
              _Batch.categories => null,
            },
            icon: action.icon,
            busy: batch._action == action,
            destructive: action == _Batch.remove,
            onTap: enabled ? () => batch._run(context, widget.service, action, current) : null,
          ),
      ],
    );
  }
}
