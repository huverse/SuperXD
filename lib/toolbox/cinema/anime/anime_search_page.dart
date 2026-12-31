import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart' show RenderSliver;
import 'package:flutter/services.dart';

import 'package:superxd/domain/anime_catalog.dart' show AnimeGatewayError;
import 'package:superxd/domain/anime_models.dart';
import 'package:superxd/domain/campus_clock.dart';
import 'package:superxd/domain/campus_log.dart';
import 'package:superxd/domain/schedule_edit.dart' show weekdayLabel;
import 'package:superxd/theme/campus_glass_button.dart';
import 'package:superxd/theme/campus_glass_controls.dart';
import 'package:superxd/theme/campus_glass_menu.dart';
import 'package:superxd/theme/campus_glass_tier.dart';
import 'package:superxd/theme/campus_icons.dart';
import 'package:superxd/theme/campus_loading.dart';
import 'package:superxd/theme/campus_palette.dart';
import 'package:superxd/theme/campus_segmented.dart';
import 'package:superxd/theme/campus_surface.dart';
import 'package:superxd/theme/campus_theme.dart';
import 'package:superxd/theme/campus_tokens.dart';
import 'package:superxd/theme/campus_transitions.dart';
import 'package:superxd/theme/campus_typesetting.dart';
import 'package:superxd/theme/glass_panel.dart';
import 'package:superxd/theme/scroll_edge_fade.dart';
import 'package:superxd/toolbox/cinema/anime/anime_bangumi_sheet.dart';
import 'package:superxd/toolbox/cinema/anime/anime_browse_port.dart';
import 'package:superxd/toolbox/cinema/anime/anime_poster_card.dart';
import 'package:superxd/toolbox/cinema/anime/anime_routes.dart';
import 'package:superxd/toolbox/cinema/anime/anime_service.dart';
import 'package:superxd/toolbox/cinema/anime/anime_ui_kit.dart';

const _searchIconStyle = ButtonStyle(
  minimumSize: WidgetStatePropertyAll(Size.square(kMinInteractiveDimension)),
  visualDensity: VisualDensity.standard,
);

class AnimeSearchPage extends StatefulWidget {
  const AnimeSearchPage({
    super.key,
    required this.service,
    required this.onOpen,
    this.initialQuery = '',
    this.literalTitle = false,
    this.literalTag,
  });

  final AnimeService service;
  final void Function(BuildContext, AnimeSubject) onOpen;
  final String initialQuery;
  final bool literalTitle;

  /// 含空格、逗号或指令片段的标签需要按字面检索，不能拆成多个条件。
  final String? literalTag;

  @override
  State<AnimeSearchPage> createState() => _AnimeSearchPageState();
}

class _AnimeSearchPageState extends State<AnimeSearchPage> {
  final _field = TextEditingController();
  final _grid = GlobalKey();
  late final _scroll = ScrollController(keepScrollOffset: false, onAttach: (_) => _scheduleFill());
  final _focus = FocusNode();
  AnimeService get _service => widget.service;
  List<AnimeSubject> _subjects = const [];
  List<String> _history = const [];
  Completer<void>? _pending;

  AnimeBrowsePort? get _browse => _service.ports.browse;
  int _historyVersion = 0;
  int? _next;
  bool _appending = false;
  bool _clearing = false;
  bool _local = false;
  bool _direct = false;
  bool get _loading => _pending != null;
  Object? _error;
  String? _invalid;
  AnimePosterDensity get _density => _service.discoverDensity;
  bool _savingDensity = false;
  bool _managing = false;
  bool _fill = false;
  bool _waitForDrag = false;
  bool _reloadCatalog = false;
  bool _popped = false;
  late Record _catalog;
  late int _generation;
  AnimeCatalogSource? _source;
  _SearchTerms? _recorded;
  final _seen = <String>{};
  _SearchTerms? _query;
  List<_Filter> _draft = const [];

  bool get _localOnly => _browse?.autoBrowseAllowed != true;

  @override
  void initState() {
    super.initState();
    _catalog = _service.settings.catalogConfiguration;
    _generation = _service.dataGeneration;
    _service.addListener(_onServiceChanged);
    _scroll.addListener(_prefetch);
    final input = widget.initialQuery.trim();
    final tag = widget.literalTag;
    if (input.isEmpty && tag == null) {
      _focus.requestFocus();
    } else {
      // 不把邀请中的片名或详情中的字面标签当成指令。
      final terms = widget.literalTitle
          ? _SearchTerms(input, [], literalTitle: true)
          : tag == null
          ? _SearchTerms.parse(input)
          : _SearchTerms(input == 'tag:$tag' ? '' : input, [('literal', tag)]);
      unawaited(_submit(terms));
    }
    if (!_service.settings.incognito) unawaited(_readHistory());
  }

  void _onServiceChanged() {
    if (!mounted || _popped) return;
    final catalog = _service.settings.catalogConfiguration;
    final changed = _catalog != catalog;
    _catalog = catalog;
    if (_generation != _service.dataGeneration) {
      _generation = _service.dataGeneration;
      _historyVersion++;
      _history = const [];
      _field.clear();
      _reset();
    } else if (changed && _query != null && !_local && _invalid == null) {
      // 手选线路、切换目录或分级先作废在途页，面板收起后再用原条件发起一次首读。
      _cancel();
      setState(() {
        _next = null;
        _error = null;
        _subjects = const [];
        _reloadCatalog = true;
      });
    }
  }

  void _scheduleFill() {
    if (!_fill) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !_fill || !_scroll.hasClients) return;
      _fill = false;
      _prefetch();
    });
  }

  void _prefetch() {
    final query = _query;
    if (!mounted || _popped || _loading || _clearing || _savingDensity || _error != null ||
        _next == null || query == null || _waitForDrag || !_local && _localOnly || !animeShouldAppend(context, _scroll)) {
      return;
    }
    unawaited(_submit(query, more: true, local: _local));
  }

  bool _onScroll(ScrollNotification event) {
    if (event.depth != 0) return false;
    if (event is ScrollStartNotification && event.dragDetails != null) _waitForDrag = false;
    // 短列表及连续两页均被过滤时，Android 的上拖不会改变 pixels。
    if (event is OverscrollNotification && event.dragDetails != null && event.overscroll > 0) _prefetch();
    return false;
  }

  void _cancel() {
    _pending?.complete();
    _pending = null;
  }

  @override
  void dispose() {
    _cancel();
    _service.removeListener(_onServiceChanged);
    _field.dispose();
    _scroll.dispose();
    _focus.dispose();
    super.dispose();
  }

  void _reset({bool keepFilters = false}) {
    setState(() {
      _cancel();
      _fill = _waitForDrag = _reloadCatalog = _appending = _managing = false;
      _seen.clear();
      _source = null;
      _draft = keepFilters && _invalid == null && _query?.has('id') == false ? _query!.filters : const [];
      _query = null;
      _error = null;
      _invalid = null;
      _subjects = const [];
      _next = null;
    });
    if (_scroll.hasClients) _scroll.jumpTo(0);
  }

  Future<void> _readHistory() async {
    final version = ++_historyVersion;
    try {
      final items = await _service.workspace.listSearchHistory();
      if (mounted && version == _historyVersion) {
        setState(() => _history = items.map((e) => e.keyword).toList());
      }
    } catch (error, stack) {
      _log('history', error, stack);
      if (mounted) showCampusToast(context, '无法读取最近搜索');
    }
  }

  Future<void> _remember(String raw, int generation) async {
    if (_service.settings.incognito) return;
    final saved = await _service.rememberSearch(raw, generation);
    if (!mounted || generation != _service.dataGeneration) return;
    if (saved) {
      await _readHistory();
    } else {
      showCampusToast(context, '搜索记录未保存');
    }
  }

  Future<void> _removeHistory([String? word]) async {
    if (_clearing) return;
    if (word == null) {
      final confirmed = await showCampusConfirm(
        context,
        title: '清空搜索历史？',
        message: '本机的全部动漫搜索记录将被删除。',
        action: '清空',
        destructive: true,
      );
      if (!mounted || !confirmed) return;
    }
    setState(() => _clearing = true);
    final cleared = word == null ? await _service.clearSearchHistory() : await _service.deleteSearchHistory(word);
    if (!mounted) return;
    setState(() {
      _clearing = false;
      if (cleared) {
        _historyVersion++;
        _history = word == null ? const [] : _history.where((item) => item != word).toList();
        if (_history.isEmpty) _managing = false;
      }
    });
    showCampusToast(context, cleared ? (word == null ? '已清空搜索历史' : '已删除搜索记录') : '删除搜索记录失败');
  }

  void _log(String action, Object error, StackTrace stack) {
    campusLog('[AnimeSearch] action=$action errorType=${error.runtimeType}\n$stack');
  }

  _SearchTerms _input({bool notify = false}) {
    if (_query case final query?) return query;
    final typed = _SearchTerms.parse(_field.text.trim());
    if (_draft.isEmpty || typed.has('id')) return typed;
    final selected = _draft.map((f) => f.$1 == 'literal' ? 'tag' : f.$1).toSet();
    if (notify && typed.filters.any((f) => selected.contains(f.$1))) {
      showCampusToast(context, '相同条件已改用点选的值');
    }
    return _SearchTerms(typed.keyword, [..._draft, ...typed.filters.where((f) => !selected.contains(f.$1))]);
  }

  Future<void> _submit(
    _SearchTerms terms, {
    bool more = false,
    bool? local,
    bool direct = false,
    bool refresh = false,
  }) async {
    final start = more ? _next : 0;
    if (_popped || _clearing || start == null || (_loading && (more || terms == _query))) return;
    if (terms.raw.isEmpty) {
      _field.clear();
      _reset();
      return;
    }
    if (!more) {
      _focus.unfocus();
      _reset();
    }
    final pending = Completer<void>();
    final generation = _service.dataGeneration;
    final browse = _browse;
    setState(() {
      _query = terms;
      _pending = pending;
      _local = browse == null || (local ?? _localOnly);
      _direct = direct;
      _appending = more;
      _error = null;
      _invalid = null;
    });
    try {
      final parsed = terms.validate(boundRank: !_local);
      // 可视条件放在胶囊中，输入框只保留关键词。无效表达式仍原样留在输入框。
      if (!more) _field.text = terms.keyword;
      final tag = terms.literalTag;
      final page = switch (_local ? null : browse) {
        null => await _localPage(parsed, start),
        final port when tag != null && terms.filters.length == 1 && terms.keyword.isEmpty => await port.discover(
          tag: tag,
          offset: start,
          refresh: refresh,
          source: _source,
          userInitiated: !more || refresh,
          cancel: pending.future,
        ),
        final port => await port.searchSubjects(
          terms.raw,
          offset: start,
          structured: parsed,
          refresh: refresh,
          cancel: pending.future,
        ),
      };
      if (!mounted || pending.isCompleted || generation != _service.dataGeneration) return;
      if (!more) _source = page.source;
      final previous = _subjects.length;
      _subjects = [..._subjects, ...page.items.where((s) => _seen.add(s.subjectId))];
      _waitForDrag = more && (previous == _subjects.length || _scroll.hasClients && _scroll.position.extentAfter == 0);
      // 偏移量沿用上游原始条数，星期过滤和跨页去重后可能整页为空。
      _next = page.hasMore && page.nextOffset > start ? page.nextOffset : null;
      if (!more && !terms.literalTitle && tag == null && _recorded != terms) {
        _recorded = terms;
        await _remember(terms.raw, generation);
      }
      if (direct && mounted && !pending.isCompleted && generation == _service.dataGeneration) {
        final subject = _subjects.where((s) => s.bangumiId == parsed.id).firstOrNull;
        if (subject != null && ModalRoute.of(context)?.isCurrent == true) widget.onOpen(context, subject);
      }
    } on FormatException {
      if (!mounted || pending.isCompleted || generation != _service.dataGeneration) return;
      _field.text = terms.raw;
      _invalid = terms.problem;
      _error = const AnimeCatalogFailure(AnimeGatewayError.invalidInput);
    } catch (error, stack) {
      if (!mounted || pending.isCompleted || generation != _service.dataGeneration) return;
      _log('search', error, stack);
      _error = error;
    } finally {
      if (mounted && !pending.isCompleted) {
        setState(() => _pending = null);
        // 骨架退场可能迟于查询完成，控制器重新挂载时再检查。每次检索最多主动补一页。
        _fill = !more && _error == null && _next != null;
        _scheduleFill();
      }
    }
  }

  Future<AnimeSubjectsPage> _localPage(AnimeBangumiSearchQuery query, int offset) async {
    if (query.id case final id?) {
      final page = await _service.searchLocal('bgm:$id', offset: offset);
      final items = page.items.where((item) => item.bangumiId == id).toList();
      return AnimeSubjectsPage(items: items, nextOffset: page.nextOffset, hasMore: items.isEmpty && page.hasMore);
    }
    final words = [if (query.keyword.isNotEmpty) query.keyword, ...query.tags].join(' ');
    if (words.isNotEmpty) return _service.searchLocal(words, offset: offset);
    // 纯条件没有可以交给本机关键词索引的内容，保留条件供用户主动联网。
    return const AnimeSubjectsPage(items: [], nextOffset: 0, hasMore: false);
  }

  Future<void> _filters() async {
    _focus.unfocus();
    if (_field.text.length > 4096) {
      showCampusToast(context, '检索条件过长，精简后再试');
      return;
    }
    final result = await _service.pushSheet<_FilterResult>(
      context,
      (_) => AnimeSearchFiltersSheet._(initial: _input(), local: _localOnly),
    );
    if (!mounted || result == null) return;
    if (result.replaced) showCampusToast(context, '相同条件已改用点选的值');
    await _submit(result.terms, local: false, direct: result.direct);
  }

  Future<void> _chooseDensity(BuildContext anchor) async {
    final generation = _service.dataGeneration;
    final query = _query;
    final next = await showCampusMenu(anchor, selected: _density, items: kAnimeDensityItems);
    if (!mounted || _savingDensity || next == null || next == _density || generation != _service.dataGeneration) return;
    final target = animeDensityOffset(context, _grid, _density, next);
    setState(() => _savingDensity = true);
    final saved = await _service.setDiscoverDensity(next);
    if (!mounted) return;
    setState(() => _savingDensity = false);
    if (_popped || generation != _service.dataGeneration) return;
    if (!saved) {
      showCampusToast(context, '保存海报版式失败');
    } else if (target case final offset?) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && query == _query && _scroll.hasClients) {
          _scroll.jumpTo(offset.clamp(0.0, _scroll.position.maxScrollExtent));
        }
      });
    }
  }

  Widget _searchField(BuildContext context, BoxConstraints bounds) {
    final palette = CampusPalette.of(context);
    final hintStyle = Theme.of(context).textTheme.bodyMedium;
    final hintWidth = bounds.maxWidth - 2 * kMinInteractiveDimension;
    final addKeyword = campusTextWidth(context, '添加关键词', style: hintStyle) <= hintWidth ? '添加关键词' : '关键词';
    final border = OutlineInputBorder(
      borderRadius: BorderRadius.circular(999),
      borderSide: BorderSide(color: palette.surfaceBorder),
    );
    return ListenableBuilder(
      listenable: _field,
      builder: (context, _) => TextField(
        controller: _field,
        // 短输入也由编辑区接收横拖，避免 iOS 全屏返回手势抢走光标操作。
        scrollPhysics: const AlwaysScrollableScrollPhysics(),
        enableIMEPersonalizedLearning: !_service.settings.incognito,
        style: Theme.of(context).textTheme.bodyLarge,
        focusNode: _focus,
        textInputAction: TextInputAction.search,
        textAlignVertical: TextAlignVertical.center,
        onSubmitted: (_) => _submit(_input(notify: true)),
        onChanged: (_) {
          if (_query != null) _reset(keepFilters: true);
        },
        decoration: InputDecoration(
          hintText: _field.text.isNotEmpty
              ? null
              : _query == null
              ? '搜索番剧'
              : addKeyword,
          hintStyle: hintStyle,
          hintMaxLines: 1,
          isDense: true,
          filled: true,
          fillColor: campusSurfaceFill(context),
          prefixIcon: IconButton(
            tooltip: '提交搜索',
            style: _searchIconStyle,
            onPressed: _loading || _clearing ? null : () => _submit(_input(notify: true)),
            icon: const CampusIcon(CampusIcons.search, size: 20),
          ),
          suffixIcon: _field.text.isEmpty && _query == null && _draft.isEmpty
              ? null
              : IconButton(
                  tooltip: '清空搜索',
                  style: _searchIconStyle,
                  onPressed: () {
                    _field.clear();
                    _reset();
                    _focus.requestFocus();
                  },
                  icon: const CampusIcon(CampusIcons.close, size: 20),
                ),
          contentPadding: const EdgeInsets.symmetric(vertical: CampusGap.small),
          border: border,
          enabledBorder: border,
          focusedBorder: border.copyWith(borderSide: BorderSide(color: palette.primary)),
        ),
      ),
    );
  }

  Widget _suggestions(BuildContext context) {
    final text = Theme.of(context).textTheme;
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: CampusGap.large),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (_browse != null)
            CampusSettingGroup(
              rows: [
                CampusSettingRow(title: '按条件查找', subtitle: '题材、年份、评分和放送日', icon: CampusIcons.filter, onTap: _filters),
              ],
            ),
          if (_service.settings.incognito)
            Padding(
              padding: const EdgeInsets.only(top: CampusGap.section),
              child: Text('无痕中，不记录搜索', style: text.bodyMedium),
            )
          else if (_history.isNotEmpty) ...[
            CampusSectionHeader(
              title: '最近搜索',
              trailing: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  if (_managing)
                    IconButton(
                      tooltip: '清空搜索历史',
                      style: _searchIconStyle,
                      onPressed: _clearing ? null : _removeHistory,
                      icon: _clearing ? const CampusLoader(size: 20) : const CampusIcon(CampusIcons.delete, size: 18),
                    ),
                  TextButton.icon(
                    onPressed: _clearing ? null : () {
                      _focus.unfocus();
                      setState(() => _managing = !_managing);
                    },
                    icon: CampusIcon(_managing ? CampusIcons.check : CampusIcons.edit, size: 18),
                    label: Text(_managing ? '完成' : '管理'),
                  ),
                ],
              ),
            ),
            Wrap(
              spacing: CampusGap.small,
              runSpacing: CampusGap.small,
              children: [
                for (final raw in _history.take(12))
                  _RemovablePill(
                    label: raw,
                    tooltip: _managing ? '删除搜索记录「$raw」' : null,
                    onTap: _clearing || _managing ? null : () => _submit(_SearchTerms.parse(raw)),
                    onRemove: _clearing ? null : () => _removeHistory(raw),
                  ),
              ],
            ),
          ],
          const CampusSectionHeader(title: '热门标签'),
          Wrap(
            spacing: CampusGap.small,
            runSpacing: CampusGap.small,
            children: [
              for (final tag in kAnimeSuggestedTags)
                CampusGlassChip(
                  label: tag,
                  selected: false,
                  onSelected: (_) => _submit(_SearchTerms('', [('literal', tag)])),
                ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _localNotice() => AnimeNoticeBar(
    message: _service.settings.incognito ? '仅搜索本机追番' : '仅搜索本机追番和历史',
    action: _browse != null && _query != null
        ? TextButton.icon(
            onPressed: () => _submit(_query!, local: false),
            icon: const CampusIcon(CampusIcons.web, size: 18),
            label: const Text('联网搜索'),
          )
        : null,
  );

  Widget _filterStrip(List<_Filter> filters) => LayoutBuilder(
    builder: (context, box) => AnimeEdgeStrip(
      height: math.max(kMinInteractiveDimension, _pillHeight(context)),
      itemCount: filters.length,
      itemBuilder: (context, index) {
        final filter = filters[index];
        final label = _filterLabel(filter);
        return ConstrainedBox(
          constraints: BoxConstraints(maxWidth: box.maxWidth - 2 * CampusGap.large),
          child: _RemovablePill(
            label: label,
            tooltip: '移除$label',
            onRemove: () => _submit(_input().without(filter), local: _query == null ? null : _local),
          ),
        );
      },
    ),
  );

  Widget _resultHeader(_SearchTerms query) {
    final style = Theme.of(context).textTheme.bodyMedium;
    final filters = query.filters.where((item) => !_local || const {'literal', 'tag'}.contains(item.$1)).toList();
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (filters.isNotEmpty) _filterStrip(filters),
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: CampusGap.large, vertical: CampusGap.small),
          child: Row(
            spacing: CampusGap.tight,
            children: [
              Expanded(
                child: Align(
                  alignment: Alignment.centerLeft,
                  child: FittedBox(
                    fit: BoxFit.scaleDown,
                    child: Text('${_subjects.length}部', style: style),
                  ),
                ),
              ),
              if (!_local && !query.has('id'))
                Builder(
                  builder: (anchor) => TextButton.icon(
                    style: TextButton.styleFrom(padding: const EdgeInsets.symmetric(horizontal: CampusGap.small)),
                    iconAlignment: IconAlignment.end,
                    icon: const CampusIcon(CampusIcons.expand, size: 18),
                    label: Text(_sorts[query.sort]!),
                    onPressed: () async {
                      final sort = await showCampusMenu(anchor, items: _sortOptions, selected: query.sort);
                      if (mounted && sort != null && sort != query.sort) {
                        await _submit(query.sortedBy(sort), local: false);
                      }
                    },
                  ),
                ),
              Builder(
                builder: (anchor) => IconButton(
                  tooltip: '海报版式',
                  style: _searchIconStyle,
                  onPressed: _savingDensity ? null : () => _chooseDensity(anchor),
                  icon: _savingDensity ? const CampusLoader(size: 20) : CampusIcon(animeDensityIcon(_density)),
                ),
              ),
              if (_browse != null)
                IconButton(
                  tooltip: '筛选条件',
                  style: _searchIconStyle,
                  icon: const CampusIcon(CampusIcons.filter),
                  onPressed: _filters,
                ),
            ],
          ),
        ),
      ],
    );
  }

  Widget _footer() {
    if (_appending && (_loading || _error != null)) {
      return AnimePageFooter(
        loading: _loading,
        failedAppend: _error != null,
        onRetry: () => _submit(_query!, more: true, local: _local, refresh: true),
      );
    }
    if (_error case final error?) {
      return Column(
        spacing: CampusGap.small,
        children: [
          if (_invalid case final problem?) Text(problem),
          AnimeErrorCard(
            error: error,
            onRetry: _invalid != null
                ? _focus.requestFocus
                : () => _submit(_query!, local: _local, direct: _direct, refresh: true),
            routeStatus: _local ? null : AnimeCatalogRouteStatus(service: _service),
            onRoutes: _local ? null : () => showAnimeBangumiRoutes(context, _service),
            divert: [
              if (!_local) (label: '搜本机记录', icon: CampusIcons.history, onPressed: () => _submit(_query!, local: true)),
            ],
          ),
        ],
      );
    }
    if (_next != null) return const SizedBox.shrink();
    return CampusActivityEmpty(
      icon: CampusIcons.search,
      title: '没有找到相关番剧',
      subtitle: _local ? '本机只匹配番名、别名和标签' : '换个关键词，或按条件查找',
      action: Wrap(
        spacing: CampusGap.small,
        runSpacing: CampusGap.small,
        alignment: WrapAlignment.center,
        children: [
          if (_browse != null)
            TextButton.icon(
              onPressed: _filters,
              icon: const CampusIcon(CampusIcons.filter),
              label: const Text('按条件查找'),
            ),
          if (!_local)
            TextButton.icon(
              onPressed: () => _submit(_query!, local: true),
              icon: const CampusIcon(CampusIcons.history),
              label: const Text('搜本机记录'),
            ),
        ],
      ),
    );
  }

  Widget _content(BuildContext context) => Scaffold(
    // 保留普通态返回箭头和 iOS 跟手退出，输入框不接管路由的返回手势。
    appBar: CampusModuleBar(
      title: MediaQuery.withClampedTextScaling(maxScaleFactor: 1.3, child: LayoutBuilder(builder: _searchField)),
      actions: [
        if (_service.ports.images != null && _service.invitation == null)
          IconButton(
            tooltip: '以图搜番',
            style: _searchIconStyle,
            onPressed: () {
              _focus.unfocus();
              AnimeRoutes.imageSearch(context, _service);
            },
            icon: const CampusIcon(CampusIcons.scanImage),
          ),
      ],
    ),
    body: SafeArea(
      bottom: false,
      child: AnimeContent(
        width: AnimeWidth.grid,
        child: LayoutBuilder(
          builder: (context, box) {
            final grid = _density.gridDelegate(context, box.maxWidth);
            final results = _query != null && _invalid == null && (_subjects.isNotEmpty || _query!.filters.isNotEmpty);
            // 普通高度保持版式与排序可见，软键盘打开后仍为结果留出滚动空间。
            final pinned = results && box.maxHeight >= 240;
            final list = CampusScrollFade(
              child: NotificationListener<ScrollNotification>(
                onNotification: _onScroll,
                child: CustomScrollView(
                  controller: _scroll,
                  keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
                  physics: const AlwaysScrollableScrollPhysics(),
                  slivers: [
                    if (_query == null ? _localOnly : _local) SliverToBoxAdapter(child: _localNotice()),
                    if (_draft.isNotEmpty)
                      SliverPadding(
                        padding: const EdgeInsets.only(bottom: CampusGap.medium),
                        sliver: SliverToBoxAdapter(child: _filterStrip(_draft)),
                      ),
                    if (_query == null)
                      SliverToBoxAdapter(child: _suggestions(context))
                    else ...[
                      if (results && !pinned) SliverToBoxAdapter(child: _resultHeader(_query!)),
                      if (_subjects.isNotEmpty)
                        AnimePosterGrid(
                          key: _grid,
                          service: _service,
                          subjects: _subjects,
                          density: _density,
                          allowImages: !_local,
                          onOpen: (subject) => widget.onOpen(context, subject),
                          onLongPress: (subject) => showAnimePosterActions(context, _service, subject),
                        ),
                      if (_subjects.isEmpty || _loading || _error != null)
                        SliverPadding(
                          padding: const EdgeInsets.all(CampusGap.large),
                          sliver: SliverToBoxAdapter(child: Center(child: _footer())),
                        ),
                    ],
                    const CampusScrollTail(),
                  ],
                ),
              ),
            );
            return AnimeSkeleton.posters(
              label: '正在加载搜索结果',
              density: _density,
              count: grid.crossAxisCount * (1 + (box.maxHeight / grid.mainAxisExtent!).ceil()),
              loading: _reloadCatalog || _loading && !_appending,
              child: Column(
                children: [
                  if (pinned) _resultHeader(_query!),
                  Expanded(child: list),
                ],
              ),
            );
          },
        ),
      ),
    ),
  );

  @override
  Widget build(BuildContext context) {
    if (_reloadCatalog && ModalRoute.isCurrentOf(context) != false) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted || !_reloadCatalog || _popped || ModalRoute.isCurrentOf(context) == false) return;
        unawaited(_submit(_query!, local: _localOnly, direct: _direct, refresh: true));
      });
    }
    return PopScope<void>(
      onPopInvokedWithResult: (popped, _) {
        if (popped) {
          _popped = true;
          _cancel();
        }
      },
      child: AnimePosterScope(
        detail: _service.ports.detail,
        automatic: _browse,
        browseService: _service,
        child: Builder(builder: _content),
      ),
    );
  }
}

/// 按真实网格起点换算首个可见项，排除前面的筛选条、续看条等内容高度。
double? animeDensityOffset(
  BuildContext context,
  GlobalKey grid,
  AnimePosterDensity oldDensity,
  AnimePosterDensity density,
) {
  final sliver = grid.currentContext?.findRenderObject();
  if (sliver is! RenderSliver || sliver.geometry == null || sliver.constraints.scrollOffset <= 0) return null;
  final bounds = sliver.constraints;
  final old = oldDensity.gridDelegate(context, bounds.crossAxisExtent);
  final next = density.gridDelegate(context, bounds.crossAxisExtent);
  final row = bounds.scrollOffset ~/ (old.mainAxisExtent! + old.mainAxisSpacing);
  final targetRow = row * old.crossAxisCount ~/ next.crossAxisCount;
  return bounds.precedingScrollExtent + targetRow * (next.mainAxisExtent! + next.mainAxisSpacing);
}

Widget _searchPanel({required Widget child, double initialMaxFraction = .62}) => CampusSheetPanel(
  initialMaxFraction: initialMaxFraction,
  child: CampusGlassScope(
    mode: CampusGlassMode.off,
    capped: false,
    child: GlassPanelScope(opaque: true, child: child),
  ),
);

enum _PosterAction { wish, sources, copy }

Future<void> showAnimePosterActions(BuildContext context, AnimeService service, AnimeSubject subject) async {
  final generation = service.dataGeneration;
  final action = await service.pushSheet<_PosterAction>(
    context,
    (context) => _searchPanel(
      child: SingleChildScrollView(
        padding: const EdgeInsets.all(CampusGap.large),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          spacing: CampusGap.medium,
          children: [
            BalancedText(subject.displayTitle, style: Theme.of(context).textTheme.titleMedium),
            CampusActionCard(
              actions: [
                CampusEmptyAction(
                  icon: CampusIcons.bookmark,
                  label: '加入想看',
                  onTap: () => Navigator.pop(context, _PosterAction.wish),
                ),
                if (service.ports.sources != null &&
                    service.ports.extensions != null &&
                    (service.invitation?.matchesSubject(subject) ?? true))
                  CampusEmptyAction(
                    icon: CampusIcons.resume,
                    label: '搜源观看',
                    onTap: () => Navigator.pop(context, _PosterAction.sources),
                  ),
                CampusEmptyAction(
                  icon: CampusIcons.copy,
                  label: '复制番名',
                  onTap: () => Navigator.pop(context, _PosterAction.copy),
                ),
              ],
            ),
          ],
        ),
      ),
    ),
  );
  if (!context.mounted || action == null || generation != service.dataGeneration) return;
  if (action == _PosterAction.sources) {
    await AnimeRoutes.sources(context, service, subject);
    return;
  }
  try {
    if (action == _PosterAction.copy) {
      await Clipboard.setData(ClipboardData(text: subject.displayTitle));
      if (context.mounted && generation == service.dataGeneration) showCampusToast(context, '已复制番名');
      return;
    }
    final result = await service.addWishIfMissing(subject);
    if (!context.mounted || generation != service.dataGeneration) return;
    if (result.previous case final previous?) {
      showCampusToast(context, '已在「${previous.label}」中');
    } else {
      showCampusToast(context, result.saved ? '已加入想看' : '加入想看失败');
    }
  } catch (error, stack) {
    campusLog('[Anime] action=poster_${action.name} errorType=${error.runtimeType}\n$stack');
    if (context.mounted && generation == service.dataGeneration) showCampusToast(context, action == _PosterAction.copy ? '复制番名失败' : '加入想看失败');
  }
}

double _pillHeight(BuildContext context) =>
    math.max(36.0, campusTextHeight(context, '字', style: Theme.of(context).textTheme.bodyMedium) + CampusGap.small);

class _RemovablePill extends StatelessWidget {
  const _RemovablePill({required this.label, required this.tooltip, required this.onRemove, this.onTap});

  final String label;
  final String? tooltip;
  final VoidCallback? onRemove;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final palette = CampusPalette.of(context);
    final text = Padding(
      padding: EdgeInsets.only(left: CampusGap.large, right: tooltip == null ? CampusGap.large : 0),
      child: Text(
        label,
        semanticsLabel: label,
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        style: Theme.of(context).textTheme.bodyMedium?.copyWith(color: palette.onSurface),
      ),
    );
    return Stack(
      alignment: Alignment.center,
      children: [
        Positioned.fill(
          child: Center(
            child: Container(
              height: _pillHeight(context),
              decoration: ShapeDecoration(color: palette.outlineSubtle, shape: const StadiumBorder()),
            ),
          ),
        ),
        Material(
          type: MaterialType.transparency,
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Flexible(
                child: InkWell(
                  onTap: onTap,
                  customBorder: const StadiumBorder(),
                  child: ConstrainedBox(
                    constraints: const BoxConstraints(minWidth: 48, minHeight: 48),
                    child: Align(alignment: Alignment.centerLeft, widthFactor: 1, heightFactor: 1, child: text),
                  ),
                ),
              ),
              if (tooltip case final action?)
                IconButton(
                  tooltip: action,
                  style: _searchIconStyle,
                  onPressed: onRemove,
                  icon: const CampusIcon(CampusIcons.close, size: 18),
                ),
            ],
          ),
        ),
      ],
    );
  }
}

typedef _Filter = (String, String);
typedef _FilterResult = ({_SearchTerms terms, bool replaced, bool direct});

const _sorts = {'match': '匹配度', 'heat': '热度', 'rank': '排名', 'score': '评分'};
final _sortOptions = [for (final option in _sorts.entries) CampusMenuItem(value: option.key, label: option.value)];

const _quarters = ['全年', '冬', '春', '夏', '秋'];

String _filterLabel(_Filter filter) {
  final (key, value) = filter;
  switch (key) {
    case 'weekday':
      return '周${weekdayLabel(int.parse(value))}';
    case 'season':
      return '${value.substring(0, 4)} 年${_quarters[int.parse(value[5])]}';
    case 'date':
      if (value.endsWith('-12-31') && value == _yearRange(value.substring(0, 4))) {
        return '${value.substring(0, 4)} 年';
      }
      return value.replaceAll('..', ' 至 ');
    case 'rank':
    case 'score':
      final name = key == 'rank' ? '排名' : '评分';
      if (key == 'rank' && value.startsWith('1..') && value.length > 3) return '排名前 ${value.substring(3)}';
      if (value.startsWith('..')) return '$name ≤ ${value.substring(2)}';
      if (value.endsWith('..')) return '$name ≥ ${value.substring(0, value.length - 2)}';
      return '$name ${value.replaceAll('..', ' 至 ')}';
    case 'sort':
      return '按${_sorts[value.toLowerCase()]}排序';
    case 'id':
      return '编号 $value';
    default:
      return value;
  }
}

String _yearRange(String year) => '$year-01-01..$year-12-31';

/// 只拆分可编辑的指令位置与胶囊，所有范围、格式和实际查询语义都交给领域解析器。
class _SearchTerms {
  _SearchTerms(this.keyword, this.filters, {this.literalTitle = false, String? original}) {
    raw =
        original ??
        [
          if (keyword.isNotEmpty) keyword,
          for (final key in filters.map((item) => item.$1).toSet())
            if (key == 'tag' || key == 'weekday')
              '$key:${values(key).join(',')}'
            else
              for (final value in values(key)) '${key == 'literal' ? 'tag' : key}:$value',
        ].join(' ');
  }

  static final _names = RegExp(r'(?:tag|sort|rank|score|id|weekday|date|season|nsfw):', caseSensitive: false);
  factory _SearchTerms.parse(String raw) {
    if (raw.length > 4096) return _SearchTerms(raw, []);
    final keywords = <String>[];
    final filters = <_Filter>{};
    for (final word in raw.split(RegExp(r'\s+'))) {
      if (word.isEmpty) continue;
      if (_names.matchAsPrefix(word) == null) {
        keywords.add(word);
        continue;
      }
      final parts = _names.allMatches(word).toList();
      for (final (index, part) in parts.indexed) {
        final key = word.substring(part.start, part.end - 1).toLowerCase();
        final value = word.substring(part.end, parts.elementAtOrNull(index + 1)?.start);
        if (key == 'nsfw') continue;
        if (key == 'sort') filters.removeWhere((item) => item.$1 == 'sort');
        for (final single in key == 'tag' || key == 'weekday' ? value.split(',') : [value]) {
          filters.add((key, single));
        }
      }
    }
    return _SearchTerms(keywords.join(' '), filters.toList(), original: raw);
  }

  final String keyword;
  final List<_Filter> filters;
  final bool literalTitle;
  late final String raw;

  Iterable<String> values(String key) => filters.where((item) => item.$1 == key).map((item) => item.$2);
  bool has(String key) => values(key).isNotEmpty;
  String? get literalTag => values('literal').firstOrNull;
  String get sort => values('sort').lastOrNull?.toLowerCase() ?? 'heat';

  AnimeBangumiSearchQuery validate({bool boundRank = false}) {
    if (raw.length > 4096) throw const FormatException();
    final extraRank = boundRank && sort == 'rank' && !has('rank') && !has('id');
    if (literalTitle || literalTag != null) {
      final text = _SearchTerms(
        literalTitle ? '' : keyword,
        [...filters.where((f) => f.$1 != 'literal'), if (extraRank) ('rank', '1..')],
      );
      final query = AnimeBangumiSearchQuery.parse(text.raw);
      if (literalTitle) return query.withKeyword(keyword);
      return query.withAdditionalTags([literalTag!]);
    }
    return AnimeBangumiSearchQuery.parse(extraRank ? '$raw rank:1..' : raw);
  }

  String get problem {
    if (raw.length > 4096) return '检索条件过长，精简后再试';
    for (final (key, value) in filters) {
      try {
        AnimeBangumiSearchQuery.parse('$key:$value');
      } on FormatException {
        final sample = value.characters.take(18).toString();
        return sample == value ? '检查「$key:$value」' : '检查「$key:$sample…」';
      }
    }
    if (values('id').length > 1) return '只能指定一个番剧编号';
    return '检查关键词和区间格式';
  }

  _SearchTerms without(_Filter filter) =>
      _SearchTerms(keyword, [...filters]..remove(filter), literalTitle: literalTitle);
  _SearchTerms sortedBy(String sort) =>
      _SearchTerms(keyword, [...filters.where((f) => f.$1 != 'sort'), ('sort', sort)], literalTitle: literalTitle);
}

/// 题材、季度等视觉控件只覆盖用户实际改动的同类表达式，复合区间原样保留。
class AnimeSearchFiltersSheet extends StatefulWidget {
  const AnimeSearchFiltersSheet._({required this._initial, required this.local});

  final _SearchTerms _initial;
  final bool local;

  @override
  State<AnimeSearchFiltersSheet> createState() => _AnimeSearchFiltersSheetState();
}

class _AnimeSearchFiltersSheetState extends State<AnimeSearchFiltersSheet> {
  final _text = TextEditingController();
  final _id = TextEditingController();
  final _now = campusNow().year;
  final _edits = <String>{};
  final _tags = <String>{};
  final _days = <int>{};
  final _advancedKey = GlobalKey();
  final _numberKey = GlobalKey();
  int _year = 0;
  int _quarter = 0;
  int _rank = 0;
  double _score = 0;
  String _sort = 'heat';
  String? _literal;
  bool _number = false;
  bool _advanced = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    final terms = widget._initial;
    _literal = terms.literalTag;
    _text.text = _SearchTerms(
      terms.literalTitle ? '' : terms.keyword,
      terms.filters.where((f) => f.$1 != 'literal').toList(),
    ).raw;
    _tags.addAll(terms.values('tag').where((tag) => tag.isNotEmpty));
    _days.addAll(terms.values('weekday').map(int.tryParse).whereType<int>().where((day) => day >= 1 && day <= 7));
    if (_sorts.containsKey(terms.sort)) _sort = terms.sort;
    if (terms.values('season').firstOrNull case final value?) {
      final season = RegExp(r'^(\d{4})[Qq]([1-4])$').firstMatch(value);
      if (season != null) {
        _year = int.parse(season[1]!);
        _quarter = int.parse(season[2]!);
      }
    } else if (terms.values('date').firstOrNull case final value? when value.length >= 4) {
      final year = value.substring(0, 4);
      if (value == _yearRange(year)) _year = int.tryParse(year) ?? 0;
    }
    final rank = terms.values('rank').firstOrNull;
    if (rank == '..100' || rank == '1..100' || rank == '..500' || rank == '1..500') {
      _rank = int.parse(rank!.split('..').last);
    }
    final score = terms.values('score').firstOrNull?.split('..').first;
    if (score != null) _score = (double.tryParse(score) ?? 0).clamp(0, 10);
  }

  @override
  void dispose() {
    _text.dispose();
    _id.dispose();
    super.dispose();
  }

  void _reset() {
    setState(() {
      _text.text = widget._initial.literalTitle ? '' : widget._initial.keyword;
      _id.clear();
      _literal = null;
      _edits.clear();
      _tags.clear();
      _days.clear();
      _year = _quarter = _rank = 0;
      _score = 0;
      _sort = 'heat';
      _number = _advanced = false;
      _error = null;
    });
  }

  void _edit(String key, VoidCallback change) {
    setState(() {
      _error = null;
      _edits.add(key);
      change();
    });
  }

  void _apply({bool direct = false}) {
    if (direct) {
      final id = int.tryParse(_id.text);
      if (id == null || id <= 0) {
        setState(() => _error = '输入有效的番剧编号');
        return;
      }
      Navigator.pop(context, (terms: _SearchTerms.parse('id:$id'), direct: true, replaced: false));
      return;
    }
    final parsed = _SearchTerms.parse(_text.text.trim());
    final year = _year.toString().padLeft(4, '0');
    bool replaced(_Filter f) =>
        _edits.contains(f.$1) || (_edits.contains('season') && f.$1 == 'date') || (_edits.isNotEmpty && f.$1 == 'id');
    final terms = _SearchTerms(widget._initial.literalTitle ? widget._initial.keyword : parsed.keyword, [
      if (_literal case final tag?) ('literal', tag),
      ...parsed.filters.where((item) => !replaced(item)),
      if (_edits.contains('tag'))
        for (final tag in _tags) ('tag', tag),
      if (_edits.contains('season') && _year > 0)
        if (_quarter == 0) ('date', _yearRange(year)) else ('season', '${year}Q$_quarter'),
      if (_edits.contains('rank') && _rank != 0) ('rank', '1..$_rank'),
      if (_edits.contains('score') && _score > 0) ('score', '${_score.toStringAsFixed(1)}..'),
      if (_edits.contains('sort')) ('sort', _sort),
      if (_edits.contains('weekday'))
        for (final day in _days.toList()..sort()) ('weekday', '$day'),
    ], literalTitle: widget._initial.literalTitle);
    try {
      terms.validate();
    } on FormatException {
      setState(() {
        _advanced = true;
        _error = terms.problem;
      });
      _reveal(_advancedKey);
      return;
    }
    Navigator.pop(context, (terms: terms, direct: false, replaced: parsed.filters.any(replaced)));
  }

  void _reveal(GlobalKey key) {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      final target = key.currentContext;
      if (target != null) Scrollable.ensureVisible(target, alignment: .5);
    });
  }

  Widget _dates() => LayoutBuilder(
    builder: (context, box) {
      final years = <int>{
        if (_year > _now + 1 || _year > 0 && _year < 1900) _year,
        for (var y = _now + 1; y >= 1900; y--) y,
      };
      final year = CampusMenuField<int>(
        label: '首播年份',
        value: _year,
        items: [
          const CampusMenuItem(value: 0, label: '不限'),
          for (final y in years) CampusMenuItem(value: y, label: '$y 年'),
        ],
        onChanged: (value) => _edit('season', () {
          _year = value;
          if (value == 0) _quarter = 0;
        }),
      );
      final quarter = CampusMenuField<int>(
        label: '季度',
        value: _quarter,
        items: [for (final (i, label) in _quarters.indexed) CampusMenuItem(value: i, label: label)],
        onChanged: (value) => _edit('season', () {
          _quarter = value;
          if (_year == 0) _year = _now;
        }),
      );
      final needed = campusTextWidth(context, '2026 年', style: Theme.of(context).textTheme.titleMedium);
      if (box.maxWidth < (needed + 66) * 2 + CampusGap.medium) {
        return Column(spacing: campusFieldGap(context), children: [year, quarter]);
      }
      return Row(
        spacing: CampusGap.medium,
        children: [
          Expanded(child: year),
          Expanded(child: quarter),
        ],
      );
    },
  );

  Widget _section(String title, {String? detail}) => Padding(
    padding: const EdgeInsets.only(top: CampusGap.medium, bottom: CampusGap.tight),
    child: Row(
      spacing: CampusGap.small,
      children: [
        Expanded(child: Text(title, style: Theme.of(context).textTheme.titleMedium)),
        if (detail != null) Text(detail, style: Theme.of(context).textTheme.bodyMedium),
      ],
    ),
  );

  Widget _rankControl(BuildContext context, BoxConstraints box) {
    const choices = [0, 100, 500];
    String label(int value) => value == 0 ? '不限' : '前 $value';
    void select(int value) => _edit('rank', () => _rank = value);
    final style = Theme.of(context).textTheme.labelLarge;
    final requiredWidth = choices.fold<double>(
      0,
      (sum, value) => sum + campusTextWidth(context, label(value), style: style) + CampusGap.section,
    );
    if (requiredWidth <= box.maxWidth) {
      return CampusSegmented<int>(values: choices, label: label, selected: _rank, onSelected: select);
    }
    return Wrap(
      spacing: CampusGap.small,
      runSpacing: CampusGap.tight,
      children: [
        for (final value in choices)
          CampusGlassChip(label: label(value), selected: _rank == value, onSelected: (_) => select(value)),
      ],
    );
  }

  Widget _content(BuildContext context) {
    final tags = {...kAnimeSuggestedTags, ..._tags};
    final line = Theme.of(context).textTheme.bodyMedium;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _section('题材'),
        Wrap(
          spacing: CampusGap.small,
          runSpacing: CampusGap.tight,
          children: [
            if (_literal case final tag?)
              CampusGlassChip(label: tag, selected: true, onSelected: (_) => setState(() => _literal = null)),
            for (final tag in tags)
              if (_literal != tag)
                CampusGlassChip(
                  label: tag,
                  selected: _tags.contains(tag),
                  onSelected: (selected) => _edit('tag', () {
                    if (selected) {
                      _tags.add(tag);
                    } else {
                      _tags.remove(tag);
                    }
                  }),
                ),
          ],
        ),
        SizedBox(height: campusFieldGap(context)),
        _dates(),
        _section('放送日'),
        Wrap(
          spacing: CampusGap.small,
          runSpacing: CampusGap.tight,
          children: [
            for (var day = 1; day <= 7; day++)
              CampusGlassChip(
                label: '周${weekdayLabel(day)}',
                selected: _days.contains(day),
                onSelected: (selected) => _edit('weekday', () {
                  if (selected) {
                    _days.add(day);
                  } else {
                    _days.remove(day);
                  }
                }),
              ),
          ],
        ),
        _section('评分', detail: _score > 0 ? '不低于 ${_score.toStringAsFixed(1)}' : '不限'),
        CampusSlider(
          value: _score / 10,
          label: '最低评分',
          onChanged: (value) => _edit('score', () => _score = (value * 100).round() / 10),
        ),
        _section('排名'),
        LayoutBuilder(builder: _rankControl),
        SizedBox(height: campusFieldGap(context)),
        CampusMenuField<String>(
          label: '排序',
          value: _sort,
          items: _sortOptions,
          onChanged: (value) => _edit('sort', () => _sort = value),
        ),
        const SizedBox(height: CampusGap.medium),
        const Divider(),
        CampusSettingRow(
          title: '按番剧编号打开',
          icon: CampusIcons.deviceNumber,
          onTap: () {
            setState(() {
              _number = !_number;
              _error = null;
            });
            if (_number) _reveal(_numberKey);
          },
          trailing: CampusIcon(_number ? CampusIcons.collapse : CampusIcons.next),
        ),
        if (_number)
          Padding(
            key: _numberKey,
            padding: EdgeInsets.only(top: campusFieldGap(context)),
            child: TextField(
              controller: _id,
              keyboardType: TextInputType.number,
              inputFormatters: [FilteringTextInputFormatter.digitsOnly],
              onSubmitted: (_) => _apply(direct: true),
              decoration: InputDecoration(
                labelText: '番剧编号',
                suffixIcon: IconButton(
                  tooltip: widget.local ? '联网打开' : '打开',
                  onPressed: () => _apply(direct: true),
                  icon: const CampusIcon(CampusIcons.next),
                ),
              ),
            ),
          ),
        CampusSettingRow(
          title: '使用搜索表达式',
          icon: CampusIcons.sourceCode,
          onTap: () {
            setState(() => _advanced = !_advanced);
            if (_advanced) _reveal(_advancedKey);
          },
          trailing: CampusIcon(_advanced ? CampusIcons.collapse : CampusIcons.next),
        ),
        if (_advanced) ...[
          Padding(
            key: _advancedKey,
            padding: EdgeInsets.only(top: campusFieldGap(context)),
            child: TextField(
              controller: _text,
              minLines: 1,
              maxLines: 5,
              textInputAction: TextInputAction.search,
              onSubmitted: (_) => _apply(),
              decoration: const InputDecoration(labelText: '搜索表达式'),
            ),
          ),
          const SizedBox(height: CampusGap.medium),
          for (final example in const [
            '用空格组合关键词和条件',
            '题材 tag:校园,日常',
            '季度 season:2024Q1',
            '首播 date:2024-01-01..2024-03-31',
            '排名 rank:1..100',
            '评分 score:8..',
            '放送日 weekday:1,3',
            '排序 sort:heat / rank / score / match',
            '按编号单独查找 id:100',
          ])
            Text(example, style: line),
        ],
        const SizedBox(height: CampusGap.large),
      ],
    );
  }

  @override
  Widget build(BuildContext context) => _searchPanel(
    initialMaxFraction: .88,
    child: AnimeContent(
      width: AnimeWidth.form,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: CampusGap.large),
            child: Row(
              children: [
                Expanded(child: BalancedText('按条件查找', style: Theme.of(context).textTheme.titleLarge)),
                TextButton.icon(
                  onPressed: _reset,
                  icon: const CampusIcon(CampusIcons.restore),
                  label: const Text('重置'),
                ),
              ],
            ),
          ),
          Expanded(
            child: CampusScrollFade(
              child: SingleChildScrollView(
                padding: const EdgeInsets.symmetric(horizontal: CampusGap.large),
                keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
                child: Material(type: MaterialType.transparency, child: _content(context)),
              ),
            ),
          ),
          CampusToastAnchor(
            child: Padding(
              padding: const EdgeInsets.all(CampusGap.medium),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                mainAxisSize: MainAxisSize.min,
                children: [
                  if (_error case final error?)
                    Semantics(
                      liveRegion: true,
                      child: Text(
                        error,
                        style: Theme.of(context).textTheme.bodyMedium
                            ?.copyWith(color: CampusPalette.of(context).danger),
                      ),
                    ),
                  FilledButton.icon(
                    style: campusProminent.copyWith(minimumSize: const WidgetStatePropertyAll(Size(48, 52))),
                    onPressed: _apply,
                    icon: const CampusIcon(CampusIcons.search),
                    label: Text(widget.local ? '联网查找番剧' : '查找番剧'),
                  ),
                ],
              ),
            ),
          ),
        ],
      ),
    ),
  );
}
