import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'package:superxd/domain/anime_catalog.dart' show AnimeGatewayError;
import 'package:superxd/domain/anime_models.dart';
import 'package:superxd/domain/campus_clock.dart';
import 'package:superxd/domain/campus_log.dart';
import 'package:superxd/domain/schedule_edit.dart' show weekdayLabel;
import 'package:superxd/theme/campus_glass_button.dart';
import 'package:superxd/theme/campus_glass_controls.dart';
import 'package:superxd/theme/campus_glass_menu.dart';
import 'package:superxd/theme/campus_icons.dart';
import 'package:superxd/theme/campus_loading.dart';
import 'package:superxd/theme/campus_palette.dart';
import 'package:superxd/theme/campus_segmented.dart';
import 'package:superxd/theme/campus_surface.dart';
import 'package:superxd/theme/campus_theme.dart';
import 'package:superxd/theme/campus_tokens.dart';
import 'package:superxd/theme/campus_transitions.dart';
import 'package:superxd/theme/campus_typesetting.dart';
import 'package:superxd/theme/scroll_edge_fade.dart';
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
  final _scroll = ScrollController();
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
  AnimePosterDensity _density = AnimePosterDensity.grid;
  _SearchTerms? _query;
  List<_Filter> _draft = const [];

  bool _localOnly({bool manualTag = false}) {
    try {
      return _browse?.autoBrowseAllowed != true;
    } on UnimplementedError {
      // 未提供自动浏览策略时，仅详情中主动点选的这次标签可沿用手动浏览权限。
      return !manualTag || _service.ports.detail?.browseAllowed != true;
    }
  }

  @override
  void initState() {
    super.initState();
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
      final manualTag = !widget.literalTitle && (tag != null || terms.has('tag')) && terms.keyword.isEmpty;
      unawaited(_submit(terms, local: _localOnly(manualTag: manualTag)));
    }
    if (!_service.settings.incognito) unawaited(_readHistory());
  }

  void _cancel() {
    _pending?.complete();
    _pending = null;
  }

  @override
  void dispose() {
    _cancel();
    _field.dispose();
    _scroll.dispose();
    _focus.dispose();
    super.dispose();
  }

  void _reset({bool keepFilters = false}) {
    if (_scroll.hasClients) _scroll.jumpTo(0);
    setState(() {
      _cancel();
      _draft = keepFilters && _invalid == null && _query?.has('id') == false ? _query!.filters : const [];
      _query = null;
      _error = null;
      _invalid = null;
      _subjects = const [];
      _next = null;
    });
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

  Future<void> _submit(_SearchTerms terms, {bool more = false, bool? local, bool direct = false}) async {
    final start = more ? _next : 0;
    if (_clearing || start == null || (_loading && (more || terms == _query))) return;
    if (terms.raw.isEmpty) {
      _field.clear();
      _reset();
      return;
    }
    _focus.unfocus();
    if (!more) _reset();
    final pending = Completer<void>();
    final generation = _service.dataGeneration;
    final browse = _browse;
    setState(() {
      _query = terms;
      _pending = pending;
      _local = browse == null || (local ?? _localOnly());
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
          cancel: pending.future,
        ),
        final port => await port.searchSubjects(terms.raw, offset: start, structured: parsed, cancel: pending.future),
      };
      if (!mounted || pending.isCompleted || generation != _service.dataGeneration) return;
      final seen = _subjects.map((s) => s.subjectId).toSet();
      _subjects = [..._subjects, ...page.items.where((s) => seen.add(s.subjectId))];
      // 偏移量沿用上游原始条数，星期过滤和跨页去重后可能整页为空。
      _next = page.hasMore && page.nextOffset > start ? page.nextOffset : null;
      if (!more && !terms.literalTitle && tag == null) await _remember(terms.raw, generation);
      if (direct && mounted && !pending.isCompleted && generation == _service.dataGeneration) {
        final subject = _subjects.where((s) => s.bangumiId == parsed.id).firstOrNull;
        if (subject != null && ModalRoute.of(context)?.isCurrent == true) widget.onOpen(context, subject);
      }
    } on FormatException {
      if (pending.isCompleted) return;
      _field.text = terms.raw;
      _invalid = terms.problem;
      _error = const AnimeCatalogFailure(AnimeGatewayError.invalidInput);
    } catch (error, stack) {
      if (pending.isCompleted) return;
      _log('search', error, stack);
      _error = error;
    } finally {
      if (mounted && !pending.isCompleted) setState(() => _pending = null);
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
      (_) => AnimeSearchFiltersSheet._(initial: _input(), local: _localOnly()),
    );
    if (!mounted || result == null) return;
    if (result.replaced) showCampusToast(context, '相同条件已改用点选的值');
    await _submit(result.terms, local: false, direct: result.direct);
  }

  Future<void> _chooseDensity(BuildContext anchor) async {
    final next = await showCampusMenu<AnimePosterDensity>(
      anchor,
      selected: _density,
      items: const [
        CampusMenuItem(value: AnimePosterDensity.grid, label: '标准', icon: CampusIcons.gridView),
        CampusMenuItem(value: AnimePosterDensity.comfortable, label: '宽松', icon: CampusIcons.coverView),
        CampusMenuItem(value: AnimePosterDensity.cover, label: '紧凑', icon: CampusIcons.nonogram),
      ],
    );
    if (!mounted || next == null || next == _density) return;
    if (_scroll.hasClients) {
      final width = _scroll.position.context.storageContext.size!.width;
      final old = _density.gridDelegate(context, width);
      final target = next.gridDelegate(context, width);
      final row = _scroll.offset ~/ (old.mainAxisExtent! + old.mainAxisSpacing);
      final newRow = row * old.crossAxisCount ~/ target.crossAxisCount;
      if (row > 0) {
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (!_scroll.hasClients) return;
          final offset = newRow * (target.mainAxisExtent! + target.mainAxisSpacing);
          _scroll.jumpTo(offset.clamp(0.0, _scroll.position.maxScrollExtent));
        });
      }
    }
    setState(() => _density = next);
  }

  Future<void> _actions(AnimeSubject subject) async {
    final generation = _service.dataGeneration;
    final action = await _service.pushSheet<_PosterAction>(
      context,
      (context) => CampusSheetPanel(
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
                  if (_service.ports.sources != null &&
                      _service.ports.extensions != null &&
                      (_service.invitation?.matchesSubject(subject) ?? true))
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
    if (!mounted || action == null || generation != _service.dataGeneration) return;
    if (action == _PosterAction.sources) {
      await AnimeRoutes.sources(context, _service, subject);
      return;
    }
    try {
      if (action == _PosterAction.copy) {
        await Clipboard.setData(ClipboardData(text: subject.displayTitle));
        if (mounted) showCampusToast(context, '已复制番名');
        return;
      }
      final previous = await _service.workspace.loadFollow(subject.subjectId);
      if (!mounted || generation != _service.dataGeneration) return;
      if (previous != null && previous.status != AnimeFollowStatus.none) {
        showCampusToast(context, '已在「${previous.status.label}」中');
        return;
      }
      final saved = await _service.saveFollow(
        AnimeFollowRecord(
          subjectId: subject.subjectId,
          status: AnimeFollowStatus.wish,
          updatedAt: DateTime.now().toUtc(),
          subject: subject,
        ),
      );
      if (mounted) showCampusToast(context, saved ? '已加入想看' : '加入想看失败');
    } catch (error, stack) {
      _log(action.name, error, stack);
      if (mounted) showCampusToast(context, action == _PosterAction.copy ? '复制番名失败' : '加入想看失败');
    }
  }

  Widget _searchField(BuildContext context) {
    final palette = CampusPalette.of(context);
    final border = OutlineInputBorder(
      borderRadius: BorderRadius.circular(999),
      borderSide: BorderSide(color: palette.surfaceBorder),
    );
    final images = _service.ports.images != null && _service.invitation == null;
    return ListenableBuilder(
      listenable: _field,
      builder: (context, _) => TextField(
        controller: _field,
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
              ? '番名、别名或标签'
              : '添加关键词',
          hintStyle: Theme.of(context).textTheme.bodyMedium,
          hintMaxLines: 2,
          isDense: true,
          filled: true,
          fillColor: campusSurfaceFill(context),
          prefixIcon: IconButton(
            tooltip: '提交搜索',
            style: _searchIconStyle,
            onPressed: _loading || _clearing ? null : () => _submit(_input(notify: true)),
            icon: const CampusIcon(CampusIcons.search, size: 20),
          ),
          suffixIcon: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              if (_field.text.isNotEmpty || _query != null || _draft.isNotEmpty)
                IconButton(
                  tooltip: '清空搜索',
                  style: _searchIconStyle,
                  onPressed: () {
                    _field.clear();
                    _reset();
                    _focus.requestFocus();
                  },
                  icon: const CampusIcon(CampusIcons.close, size: 20),
                ),
              if (images)
                IconButton(
                  tooltip: '以图搜番',
                  style: _searchIconStyle,
                  onPressed: () {
                    _focus.unfocus();
                    AnimeRoutes.imageSearch(context, _service);
                  },
                  icon: const CampusIcon(CampusIcons.scanImage, size: 20),
                ),
            ],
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
              trailing: TextButton.icon(
                onPressed: _clearing ? null : _removeHistory,
                icon: _clearing ? const CampusLoader(size: 20) : const CampusIcon(CampusIcons.delete, size: 18),
                label: const Text('清空'),
              ),
            ),
            Wrap(
              spacing: CampusGap.small,
              runSpacing: CampusGap.small,
              children: [
                for (final raw in _history.take(12))
                  _RemovablePill(
                    label: raw,
                    tooltip: '删除搜索记录「$raw」',
                    onTap: _clearing ? null : () => _submit(_SearchTerms.parse(raw)),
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

  Widget _localNotice() => Container(
    color: CampusPalette.of(context).attention.withValues(alpha: .08),
    padding: const EdgeInsets.symmetric(horizontal: CampusGap.large, vertical: CampusGap.tight),
    child: Row(
      spacing: CampusGap.small,
      children: [
        Expanded(
          child: BalancedText(
            _service.settings.incognito ? '仅搜索本机追番' : '仅搜索本机追番和历史',
            style: Theme.of(context).textTheme.bodyMedium,
          ),
        ),
        if (_browse != null && _query != null)
          TextButton.icon(
            onPressed: () => _submit(_query!, local: false),
            icon: const CampusIcon(CampusIcons.web, size: 18),
            label: const Text('联网搜索'),
          ),
      ],
    ),
  );

  Widget _filterStrip(List<_Filter> filters) {
    return AnimeEdgeStrip(
      height:
          kMinInteractiveDimension +
          math.max(0, campusLineGrowth(context, style: Theme.of(context).textTheme.bodyMedium)),
      itemCount: filters.length,
      itemBuilder: (context, index) {
        final filter = filters[index];
        final label = _filterLabel(filter);
        return _RemovablePill(
          label: label,
          tooltip: '移除$label',
          onRemove: () => _submit(_input().without(filter), local: _query == null ? null : _local),
        );
      },
    );
  }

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
            spacing: CampusGap.small,
            children: [
              Expanded(
                child: Text(_next == null ? '找到 ${_subjects.length} 部' : '已加载 ${_subjects.length} 部', style: style),
              ),
              if (!_local && !query.has('id'))
                Builder(
                  builder: (anchor) => TextButton.icon(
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
              if (_browse != null)
                IconButton(tooltip: '筛选条件', icon: const CampusIcon(CampusIcons.filter), onPressed: _filters),
            ],
          ),
        ),
      ],
    );
  }

  Widget _footer() {
    if (_loading) return const CampusLoading(label: '正在加载', inline: true);
    if (_error case final error?) {
      return Column(
        spacing: CampusGap.small,
        children: [
          if (_invalid case final problem?) Text(problem),
          AnimeErrorCard(
            error: error,
            onRetry: _invalid != null
                ? _focus.requestFocus
                : () => _submit(_query!, more: _appending, local: _local, direct: _direct),
            divert: [
              if (!_local) (label: '搜本机记录', icon: CampusIcons.history, onPressed: () => _submit(_query!, local: true)),
            ],
          ),
        ],
      );
    }
    if (_next != null) {
      return FilledButton.icon(
        onPressed: () => _submit(_query!, more: true, local: _local),
        icon: const CampusIcon(CampusIcons.expand),
        label: const Text('加载更多'),
      );
    }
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
            FilledButton.icon(
              onPressed: _filters,
              icon: const CampusIcon(CampusIcons.filter),
              label: const Text('按条件查找'),
            ),
          if (!_local)
            FilledButton.icon(
              onPressed: () => _submit(_query!, local: true),
              icon: const CampusIcon(CampusIcons.history),
              label: const Text('搜本机记录'),
            ),
        ],
      ),
    );
  }

  Widget _content(BuildContext context) => Scaffold(
    appBar: CampusModuleBar(
      title: const Text('搜索番剧'),
      actions: [
        if (_subjects.isNotEmpty)
          Builder(
            builder: (anchor) => CampusGlassCircleButton(
              size: 44,
              label: '海报版式',
              onPressed: () => _chooseDensity(anchor),
              icon: const CampusIcon(CampusIcons.gridView),
            ),
          ),
      ],
    ),
    body: SafeArea(
      bottom: false,
      child: AnimeContent(
        width: AnimeWidth.grid,
        child: Column(
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(CampusGap.large, CampusGap.small, CampusGap.large, CampusGap.medium),
              child: _searchField(context),
            ),
            Expanded(
              child: LayoutBuilder(
                builder: (context, box) {
                  final grid = _density.gridDelegate(context, box.maxWidth);
                  return AnimeSkeleton.posters(
                    density: _density,
                    count: grid.crossAxisCount * (1 + (box.maxHeight / grid.mainAxisExtent!).ceil()),
                    loading: _loading && !_appending,
                    child: CampusScrollFade(
                      child: CustomScrollView(
                        controller: _scroll,
                        keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
                        physics: const AlwaysScrollableScrollPhysics(),
                        slivers: [
                          if (_query == null ? _localOnly() : _local) SliverToBoxAdapter(child: _localNotice()),
                          if (_draft.isNotEmpty)
                            SliverPadding(
                              padding: const EdgeInsets.only(bottom: CampusGap.medium),
                              sliver: SliverToBoxAdapter(child: _filterStrip(_draft)),
                            ),
                          if (_query == null)
                            SliverToBoxAdapter(child: _suggestions(context))
                          else ...[
                            if (_invalid == null && (_subjects.isNotEmpty || _query!.filters.isNotEmpty))
                              SliverToBoxAdapter(child: _resultHeader(_query!)),
                            if (_subjects.isNotEmpty)
                              AnimePosterGrid(
                                service: _service,
                                subjects: _subjects,
                                density: _density,
                                allowImages: !_local,
                                onOpen: (subject) => widget.onOpen(context, subject),
                                onLongPress: _actions,
                              ),
                            if (_subjects.isEmpty || _loading || _next != null || _error != null)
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
                },
              ),
            ),
          ],
        ),
      ),
    ),
  );

  @override
  Widget build(BuildContext context) => PopScope<void>(
    onPopInvokedWithResult: (popped, _) {
      if (popped) _cancel();
    },
    child: AnimePosterScope(
      detail: _service.ports.detail,
      child: Builder(builder: _content),
    ),
  );
}

enum _PosterAction { wish, sources, copy }

class _RemovablePill extends StatelessWidget {
  const _RemovablePill({required this.label, required this.tooltip, required this.onRemove, this.onTap});

  final String label;
  final String tooltip;
  final VoidCallback? onRemove;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final palette = CampusPalette.of(context);
    final text = Padding(
      padding: const EdgeInsets.only(left: CampusGap.large),
      child: Text(label, style: Theme.of(context).textTheme.bodyMedium?.copyWith(color: palette.onSurface)),
    );
    return Material(
      color: palette.outlineSubtle,
      shape: const StadiumBorder(),
      clipBehavior: Clip.antiAlias,
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Flexible(
            child: onTap == null
                ? text
                : InkWell(
                    onTap: onTap,
                    child: ConstrainedBox(
                      constraints: const BoxConstraints(minWidth: 48, minHeight: 48),
                      child: Align(alignment: Alignment.centerLeft, widthFactor: 1, heightFactor: 1, child: text),
                    ),
                  ),
          ),
          IconButton(
            tooltip: tooltip,
            style: _searchIconStyle,
            onPressed: onRemove,
            icon: const CampusIcon(CampusIcons.close, size: 18),
          ),
        ],
      ),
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
  Widget build(BuildContext context) => CampusSheetPanel(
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
