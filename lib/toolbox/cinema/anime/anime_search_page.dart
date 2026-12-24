import 'dart:async';

import 'package:flutter/material.dart';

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
import 'package:superxd/theme/campus_progress_ring.dart';
import 'package:superxd/theme/campus_search_field.dart';
import 'package:superxd/theme/campus_surface.dart';
import 'package:superxd/theme/campus_theme.dart';
import 'package:superxd/theme/campus_tokens.dart';
import 'package:superxd/theme/campus_transitions.dart';
import 'package:superxd/theme/scroll_edge_fade.dart';
import 'package:superxd/toolbox/cinema/anime/anime_browse_port.dart';
import 'package:superxd/toolbox/cinema/anime/anime_poster_card.dart';
import 'package:superxd/toolbox/cinema/anime/anime_service.dart';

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
  // 将来自详情和邀请的字面值与手写表达式分开，筛选往返时不重新解释值内的指令。
  late String? _literal = widget.literalTitle ? widget.initialQuery.trim() : widget.literalTag;
  String get _prefix => widget.literalTitle ? '$_literal' : 'tag:$_literal';
  int _historyVersion = 0;
  int? _next;
  bool _appending = false;
  bool _loading = false;
  bool _clearing = false;
  String _query = '';
  String? _error;

  @override
  void initState() {
    super.initState();
    _field.addListener(_changed);
    if (widget.initialQuery.trim().isEmpty) {
      _focus.requestFocus();
    } else {
      _field.text = widget.initialQuery;
      unawaited(_submit());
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

  void _changed() {
    final raw = _field.text.trim();
    if (_literal != null && raw != _prefix && !raw.startsWith('$_prefix ')) _literal = null;
    if (_query.isEmpty || raw == _query) return;
    if (_scroll.hasClients) _scroll.jumpTo(0);
    setState(() {
      _cancel();
      _query = '';
      _loading = false;
      _error = null;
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

  Future<void> _manage(BuildContext anchor) async {
    final clear = await showCampusMenu<bool>(anchor, items: const [
      CampusMenuItem(value: false, label: '删除单条记录', icon: CampusIcons.history, destructive: true),
      CampusMenuItem(value: true, label: '清空搜索历史', icon: CampusIcons.delete, destructive: true),
    ]);
    if (!mounted || clear == null) return;
    final keyword = clear ? null : await showCampusSheet<String>(
      context: context,
      builder: (context) => CampusSheetPanel(
        child: ListView.builder(
          shrinkWrap: true,
          itemCount: _history.length,
          itemBuilder: (context, index) {
            final word = _history[index];
            return ListTile(
              title: Text(word, maxLines: 2, overflow: TextOverflow.ellipsis),
              trailing: IconButton(
                tooltip: '删除这条搜索记录',
                onPressed: () => Navigator.of(context).pop(word),
                icon: const CampusIcon(CampusIcons.delete),
              ),
            );
          },
        ),
      ),
    );
    if (!mounted || !clear && keyword == null) return;
    final confirmed = await showCampusConfirm(
      context,
      title: clear ? '清空搜索历史？' : '删除这条搜索记录？',
      message: clear ? '本机的全部动漫搜索记录将被删除。' : '将删除「$keyword」。',
      action: clear ? '清空' : '删除',
      destructive: true,
    );
    if (!mounted || !confirmed) return;
    setState(() => _clearing = true);
    final cleared = keyword == null ? await _service.clearSearchHistory() : await _service.deleteSearchHistory(keyword);
    if (!mounted) return;
    setState(() {
      _clearing = false;
      if (cleared) {
        _historyVersion++;
        _history = clear ? const [] : _history.where((word) => word != keyword).toList();
      }
    });
    showCampusToast(context, cleared ? (clear ? '已清空搜索历史' : '已删除搜索记录') : '删除搜索记录失败');
  }

  void _log(String action, Object error, StackTrace stack) {
    campusLog('[AnimeSearch] action=$action errorType=${error.runtimeType}\n$stack');
  }

  String _expression(String raw) => _literal == null ? raw : raw.substring(_prefix.length).trim();

  AnimeBangumiSearchQuery? _structured(String expression) {
    final value = _literal;
    if (value == null) return null;
    final query = AnimeBangumiSearchQuery.parse(expression);
    return widget.literalTitle
        ? query.withKeyword(query.keyword.isEmpty ? value : '$value ${query.keyword}')
        : query.withAdditionalTags([value]);
  }

  Future<void> _submit({bool more = false}) async {
    final raw = _field.text.trim();
    final start = more ? _next : 0;
    if (_loading || _clearing || raw.isEmpty || start == null) return;
    _focus.unfocus();
    if (!more && _scroll.hasClients) _scroll.jumpTo(0);
    final pending = _pending = Completer<void>();
    final generation = _service.dataGeneration;
    setState(() {
      _loading = true;
      _appending = more;
      _error = null;
      _query = raw;
    });
    try {
      final browse = _service.ports.browse;
      if (raw.length > 4096) throw const FormatException();
      final tag = widget.literalTitle ? null : _literal;
      final expression = _expression(raw);
      final page = switch (browse) {
        null => await _service.searchLocal(raw, offset: start),
        _ when tag != null && expression.isEmpty =>
          await browse.discover(tag: tag, offset: start, cancel: pending.future),
        _ => await browse.searchSubjects(
          raw,
          offset: start,
          structured: _structured(expression),
          cancel: pending.future,
        ),
      };
      if (!mounted || pending.isCompleted) return;
      final previous = more ? _subjects : const <AnimeSubject>[];
      final seen = previous.map((s) => s.subjectId).toSet();
      _subjects = [...previous, ...page.items.where((s) => seen.add(s.subjectId))];
      // 偏移量沿用上游原始条数，星期过滤和跨页去重后可能整页为空。
      _next = page.hasMore && page.nextOffset > start ? page.nextOffset : null;
      if (!more && _literal == null) await _remember(raw, generation);
    } on FormatException {
      if (!pending.isCompleted) _error = '请检查检索条件和区间格式';
    } catch (error, stack) {
      if (pending.isCompleted) return;
      _log('search', error, stack);
      _error = error is AnimeCatalogFailure ? error.message : '搜索失败，请稍后重试';
    } finally {
      if (mounted && !pending.isCompleted) {
        _pending = null;
        setState(() => _loading = false);
      }
    }
  }

  Future<void> _filters() async {
    _focus.unfocus();
    final rawInput = _field.text.trim();
    if (rawInput.length > 4096) {
      showCampusToast(context, '检索条件过长，请精简后重试');
      return;
    }
    final result = await showCampusSheet<_FilterResult>(
      context: context,
      builder: (_) => _SearchFilters(initial: _expression(rawInput), literal: _literal),
    );
    if (!mounted || result == null) return;
    _literal = result.literal;
    _field.text = [if (_literal != null) _prefix, if (result.raw.isNotEmpty) result.raw].join(' ');
    await _submit();
  }

  Widget? _footer() {
    if (_loading) {
      return _appending ? const CampusLoading(label: '正在加载', network: true, remote: 'Bangumi', inline: true) : null;
    }
    if (_error case final error?) {
      return CampusLoadError(message: error, onRetry: () => _submit(more: _appending));
    }
    if (_next != null) {
      return FilledButton.icon(
        onPressed: () => _submit(more: true),
        icon: const CampusIcon(CampusIcons.expand),
        label: const Text('加载更多'),
      );
    }
    return _subjects.isEmpty ? const Text('没有匹配的番剧') : null;
  }

  Widget _suggestions(BuildContext context) {
    final text = Theme.of(context).textTheme;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      spacing: CampusGap.medium,
      children: [
        if (_history.isNotEmpty) ...[
          Text('最近搜索', style: text.titleMedium),
          Wrap(
            spacing: CampusGap.small,
            runSpacing: CampusGap.tight,
            children: [
              for (final raw in _history.take(10))
                FilledButton.icon(
                  onPressed: _clearing ? null : () {
                    _field.text = raw;
                    _submit();
                  },
                  icon: const CampusIcon(CampusIcons.history, size: 18),
                  label: Text(raw, maxLines: 1, overflow: TextOverflow.ellipsis),
                ),
            ],
          ),
        ],
        if (_service.ports.browse != null)
          CampusSurface(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              spacing: CampusGap.small,
              children: [
                Text('试试组合检索', style: text.titleMedium),
                Text('点选示例填入搜索框', style: text.bodyMedium?.copyWith(
                  color: CampusPalette.of(context).onSurfaceVariant,
                )),
                for (final sample in [
                  'tag:日常 score:8.. sort:score',
                  'season:${campusNow().year}Q1 weekday:1,3',
                  'date:2020-01-01..2024-12-31 rank:..100',
                  'id:100',
                ])
                  TextButton.icon(
                    onPressed: () {
                      _field.text = sample;
                      _focus.requestFocus();
                    },
                    icon: const CampusIcon(CampusIcons.edit, size: 18),
                    label: Text(sample),
                  ),
              ],
            ),
          ),
      ],
    );
  }

  @override
  Widget build(BuildContext context) => PopScope<void>(
    onPopInvokedWithResult: (popped, _) {
      // 退出动画期间页面仍挂载，迟到的搜索结果不能再写历史。
      if (popped) _cancel();
    },
    child: AnimePosterScope(
      detail: _service.ports.detail,
      child: Builder(builder: _content),
    ),
  );

  Widget _content(BuildContext context) => Scaffold(
    appBar: AppBar(
      leading: IconButton(
        tooltip: '返回',
        onPressed: () => Navigator.maybePop(context),
        icon: const CampusIcon(CampusIcons.back),
      ),
      title: Text(_service.ports.browse == null ? '搜索本机番剧' : '高级搜索'),
      actions: [
        if (_service.ports.browse != null)
          CampusGlassCircleButton(
            size: 44,
            label: '筛选条件',
            onPressed: _filters,
            icon: const CampusIcon(CampusIcons.filter),
          ),
        if (_history.isNotEmpty && _query.isEmpty)
          CampusMenuButton(label: '管理搜索历史', busy: _clearing, onOpen: _clearing ? null : _manage),
      ],
    ),
    body: SafeArea(
      bottom: false,
      child: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 1100),
          child: Column(
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(CampusGap.large, CampusGap.small, CampusGap.large, CampusGap.medium),
                child: Row(
                  spacing: CampusGap.small,
                  children: [
                    Expanded(
                      child: CampusSearchField(
                        controller: _field,
                        focusNode: _focus,
                        hint: _service.ports.browse == null ? '番名、别名或标签' : '番名或检索表达式',
                        onSubmitted: (_) => _submit(),
                      ),
                    ),
                    IconButton(
                      tooltip: '搜索番剧',
                      onPressed: _loading || _clearing ? null : _submit,
                      icon: _loading && !_appending
                          ? const CampusProgressRing(size: 30, child: CampusIcon(CampusIcons.search, size: 18))
                          : const CampusIcon(CampusIcons.search),
                    ),
                  ],
                ),
              ),
              Expanded(
                child: CampusScrollFade(
                  child: CustomScrollView(
                    controller: _scroll,
                    keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
                    slivers: [
                      if (_query.isEmpty)
                        SliverToBoxAdapter(
                          child: Padding(padding: const EdgeInsets.all(CampusGap.large), child: _suggestions(context)),
                        )
                      else ...[
                        if (_subjects.isNotEmpty)
                          AnimePosterGrid(
                            service: _service,
                            subjects: _subjects,
                            allowImages: _service.ports.browse != null,
                            onOpen: (subject) => widget.onOpen(context, subject),
                          ),
                        SliverToBoxAdapter(
                          child: Padding(
                            padding: const EdgeInsets.all(CampusGap.large),
                            child: Center(child: _footer()),
                          ),
                        ),
                      ],
                      const CampusScrollTail(),
                    ],
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    ),
  );
}

typedef _FilterResult = ({String raw, String? literal});

/// 表单只映射可直接编辑的检索条件。手写的复合表达式原样交给搜索端口解析。
class _SearchFilters extends StatefulWidget {
  const _SearchFilters({required this.initial, this.literal});
  final String initial;
  final String? literal;

  @override
  State<_SearchFilters> createState() => _SearchFiltersState();
}

class _SearchFiltersState extends State<_SearchFilters> {
  static const _sorts = {
    'heat': ('热度', CampusIcons.torch),
    'rank': ('排名', CampusIcons.trophy),
    'score': ('评分', CampusIcons.favorite),
    'match': ('相关度', CampusIcons.search),
  };
  final _fields = {
    for (final key in ['keyword', 'id', 'tag', 'season', 'date', 'rank', 'score'])
      key: TextEditingController(),
  };
  late String? _literal = widget.literal;
  final _weekdays = <int>{};
  String _sort = '';
  final _now = campusNow();

  @override
  void initState() {
    super.initState();
    final words = <String>[];
    final dayFormat = RegExp(r'^[1-7](?:,[1-7])*$');
    for (final token in widget.initial.split(RegExp(r'\s+'))) {
      final parts = token.split(':');
      final name = parts.first.toLowerCase();
      final value = parts.last;
      if (parts.length == 2 && value.isNotEmpty) {
        if (name == 'weekday' && dayFormat.hasMatch(value)) {
          _weekdays.addAll(value.split(',').map(int.parse));
          continue;
        }
        if (name == 'sort' && _sorts.containsKey(value)) {
          _sort = value;
          continue;
        }
        final field = _fields[name];
        if (name != 'keyword' && field != null) {
          if (field.text.isEmpty) {
            field.text = value;
            continue;
          }
          if (name == 'tag') {
            field.text = '${field.text},$value';
            continue;
          }
        }
      }
      words.add(token);
    }
    _fields['keyword']!.text = words.join(' ');
  }

  @override
  void dispose() {
    for (final field in _fields.values) {
      field.dispose();
    }
    super.dispose();
  }

  void _reset() {
    setState(() {
      _sort = '';
      _literal = null;
      _weekdays.clear();
      for (final item in _fields.entries) {
        if (item.key != 'keyword') item.value.clear();
      }
    });
  }

  void _apply() {
    final words = <String>[];
    for (final entry in _fields.entries) {
      var value = entry.value.text.trim();
      if (value.isEmpty) continue;
      if (entry.key == 'keyword') {
        words.add(value);
        continue;
      }
      if (entry.key == 'tag') {
        value = value.split(RegExp(r'[,，、\s]+')).where((s) => s.isNotEmpty).toSet().join(',');
      }
      words.add('${entry.key}:$value');
    }
    if (_sort.isNotEmpty) words.add('sort:$_sort');
    if (_weekdays.isNotEmpty) words.add('weekday:${(_weekdays.toList()..sort()).join(',')}');
    Navigator.of(context).pop((raw: words.join(' '), literal: _literal));
  }

  Widget _input(String key, String label, String hint) => Padding(
    padding: EdgeInsets.only(top: campusFieldGap(context)),
    child: TextField(
      controller: _fields[key],
      textInputAction: TextInputAction.next,
      keyboardType: key == 'id' ? TextInputType.number : TextInputType.text,
      decoration: InputDecoration(labelText: label, hintText: hint, hintMaxLines: 2),
    ),
  );

  Widget _preset(String field, String label, String value, IconData icon) {
    final controller = _fields[field]!;
    return ValueListenableBuilder<TextEditingValue>(
      valueListenable: controller,
      builder: (_, text, _) => CampusGlassChip(
        label: label,
        leading: CampusIcon(icon, size: 16),
        selected: text.text == value,
        onSelected: (selected) => controller.text = selected ? value : '',
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final text = Theme.of(context).textTheme;
    return CampusSheetPanel(
      initialMaxFraction: .78,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            padding: const EdgeInsets.only(left: CampusGap.large, right: CampusGap.small),
            child: Row(
              children: [
                Expanded(child: Text('筛选条件', style: text.titleLarge)),
                IconButton(
                  tooltip: '关闭',
                  onPressed: () => Navigator.of(context).pop(),
                  icon: const CampusIcon(CampusIcons.close),
                ),
              ],
            ),
          ),
          Flexible(
            child: SingleChildScrollView(
              padding: const EdgeInsets.symmetric(horizontal: CampusGap.large),
              keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text('排序', style: text.titleMedium),
                  Wrap(
                    spacing: CampusGap.small,
                    runSpacing: CampusGap.tight,
                    children: [
                      for (final sort in _sorts.entries)
                        CampusGlassChip(
                          label: sort.value.$1,
                          leading: CampusIcon(sort.value.$2, size: 16),
                          selected: _sort == sort.key,
                          onSelected: (selected) => setState(() => _sort = selected ? sort.key : ''),
                        ),
                    ],
                  ),
                  const SizedBox(height: CampusGap.medium),
                  Text('放送日', style: text.titleMedium),
                  Wrap(
                    spacing: CampusGap.small,
                    runSpacing: CampusGap.tight,
                    children: [
                      for (var day = 1; day <= 7; day++)
                        CampusGlassChip(
                          label: '周${weekdayLabel(day)}',
                          leading: const CampusIcon(CampusIcons.today, size: 16),
                          selected: _weekdays.contains(day),
                          onSelected: (selected) => setState(() {
                            if (selected) {
                              _weekdays.add(day);
                            } else {
                              _weekdays.remove(day);
                            }
                          }),
                        ),
                    ],
                  ),
                  const SizedBox(height: CampusGap.medium),
                  Text('快捷条件', style: text.titleMedium),
                  Wrap(
                    spacing: CampusGap.small,
                    runSpacing: CampusGap.tight,
                    children: [
                      _preset('season', '本季度', '${_now.year}Q${(_now.month + 2) ~/ 3}', CampusIcons.weekGrid),
                      _preset('score', '8 分以上', '8..', CampusIcons.favorite),
                      _preset('rank', '前 100 名', '..100', CampusIcons.trophy),
                    ],
                  ),
                  _input('keyword', '关键词', '番名或检索表达式'),
                  if (_literal case final tag?)
                    CampusGlassChip(
                      label: tag,
                      leading: const CampusIcon(CampusIcons.tag, size: 16),
                      selected: true,
                      onSelected: (_) => setState(() => _literal = null),
                    ),
                  _input('tag', '标签', '多个标签用逗号分隔'),
                  _input('season', '季度', '${_now.year}Q1'),
                  _input('score', '评分区间', '7.5..10'),
                  _input('rank', '排名区间', '1..100'),
                  _input('date', '开播日期区间', '2020-01-01..2024-12-31'),
                  _input('id', 'Bangumi 编号', '100'),
                  const SizedBox(height: CampusGap.large),
                ],
              ),
            ),
          ),
          Padding(
            padding: const EdgeInsets.all(CampusGap.small),
            child: Wrap(
              alignment: WrapAlignment.end,
              runSpacing: CampusGap.tight,
              spacing: CampusGap.small,
              children: [
                TextButton.icon(onPressed: _reset, icon: const CampusIcon(CampusIcons.restore), label: const Text('重置')),
                FilledButton.icon(
                  style: campusProminent,
                  onPressed: _apply,
                  icon: const CampusIcon(CampusIcons.search),
                  label: const Text('应用筛选'),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}
