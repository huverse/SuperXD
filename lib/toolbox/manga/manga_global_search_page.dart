import 'dart:async';
import 'dart:collection';
import 'dart:math' as math;

import 'package:flutter/foundation.dart' show mapEquals;
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart' show RenderProxySliver, SliverGeometry;

import 'package:superxd/domain/campus_clock.dart';
import 'package:superxd/domain/campus_log.dart';
import 'package:superxd/domain/manga_challenge.dart';
import 'package:superxd/domain/manga_models.dart';
import 'package:superxd/domain/manga_plugin_models.dart';
import 'package:superxd/domain/manga_remote_models.dart';
import 'package:superxd/theme/campus_glass_button.dart';
import 'package:superxd/theme/campus_glass_controls.dart';
import 'package:superxd/theme/campus_icons.dart';
import 'package:superxd/theme/campus_loading.dart';
import 'package:superxd/theme/campus_palette.dart';
import 'package:superxd/theme/campus_search_field.dart';
import 'package:superxd/theme/campus_tokens.dart';
import 'package:superxd/theme/campus_transitions.dart';
import 'package:superxd/theme/campus_typesetting.dart';
import 'package:superxd/theme/glass_panel.dart';
import 'package:superxd/theme/scroll_edge_fade.dart';
import 'package:superxd/toolbox/endpoint_route_sheet.dart';
import 'package:superxd/toolbox/manga/manga_catalog.dart';
import 'package:superxd/toolbox/manga/manga_plugin_icon.dart';
import 'package:superxd/toolbox/manga/manga_route_sheet.dart';
import 'package:superxd/toolbox/manga/manga_search_progress.dart';
import 'package:superxd/toolbox/manga/manga_ui.dart';

class MangaGlobalSearchPage extends MangaCatalogView {
  const MangaGlobalSearchPage({
    super.key,
    required super.runtime,
    required super.service,
    required super.detailBuilder,
    this.initialQuery,
    this.searchOnOpen = true,
  });
  final String? initialQuery;
  final bool searchOnOpen;

  @override
  State<MangaGlobalSearchPage> createState() => _MangaGlobalSearchPageState();
}

enum _Scope { all, pinned, custom }
enum _Phase { queued, searching, stopped, finished }

/// 一组只对应一次提交的词、图源和筛选。换词或换筛选时替换整个对象，旧回包和旧手势同时失效。
class _Group {
  _Group(this.source, this.query, this.filters, this.definitions);
  final MangaSourceDescriptor source;
  final String query;
  late final String effectiveQuery = effectiveMangaSearchQuery(source.pluginId, query);
  final Map<String, String> filters;
  final List<MangaPluginFilterDef> definitions;
  String get id => source.instanceId;
  final items = <MangaRemoteMangaItem>[];
  final _seen = <String>{};
  final _cursors = <String>{};
  int visible = 0;
  String? cursor;
  _Phase phase = _Phase.queued;
  Completer<void>? request;
  MangaChallengeRequest? verified;
  MangaRemoteException? failure;
  Timer? cooldown;
  bool get pending => phase == _Phase.queued || phase == _Phase.searching;
  bool get empty => phase == _Phase.finished && failure == null && items.isEmpty && cursor == null;

  void append(MangaRemoteCatalogPage page) {
    final first = cursor == null;
    items.addAll(page.items.where((item) => _seen.add(item.id)));
    visible = first ? math.min(5, items.length) : items.length;
    cursor = page.nextCursor;
    if (cursor != null && !_cursors.add(cursor!)) cursor = null;
  }

  void stop() {
    if (!pending) return;
    phase = _Phase.stopped;
    request?.complete();
    request = null;
    verified = null;
  }

  void dispose() {
    stop();
    cooldown?.cancel();
  }
}

class _MangaGlobalSearchPageState extends MangaCatalogState<MangaGlobalSearchPage> {
  final _field = TextEditingController();
  final _scroll = ScrollController();
  final _waiting = Queue<_Group>();
  final _groups = <String, _Group>{};
  final _needsSubmit = <String>{};
  late final StreamSubscription<String> _authorization;
  late Future<List<MangaSourceDescriptor>> _sources = _load();
  late int _limit;
  late Set<String> _selected;
  _Scope _scope = _Scope.all;
  bool _onlyResults = false, _pauseCovers = false;
  String? _query;
  MangaSourceDescriptor? _single;
  Iterable<_Group> get _active => _groups.values.where(_current);
  bool _current(_Group group) => mounted && _groups[group.id] == group && _selected.contains(group.id);

  @override
  void initState() {
    super.initState();
    _authorization = widget.service.authorizationChanges.listen(_invalidate);
  }

  Future<List<MangaSourceDescriptor>> _load() => readMangaData(() async {
    final workspace = widget.service.workspace;
    final sources = await workspace.allSources();
    final settings = await workspace.moduleSettings();
    _limit = settings.globalSearchConcurrency;
    final languages = settings.defaultSourceLanguages.map(mangaLanguageCode).toSet();
    _selected = {
      for (final source in sources)
        if (source.kind != MangaRuntimeKind.javascript || languages.isEmpty ||
            languages.contains(mangaLanguageCode(source.language))) source.instanceId,
    };
    _scope = _selected.length == sources.length ? _Scope.all : _Scope.custom;
    _single = _selected.length == 1 ? sources.firstWhere((s) => s.instanceId == _selected.single) : null;
    if (widget.initialQuery case final query? when mounted) {
      _field.text = query;
      if (widget.searchOnOpen) {
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted && ModalRoute.of(context)?.isCurrent == true) _submit(sources);
        });
      }
    }
    return sources;
  });

  @override
  void dispose() {
    unawaited(_authorization.cancel());
    _clear();
    _scroll.dispose();
    _field.dispose();
    super.dispose();
  }

  void _clear() {
    for (final group in _groups.values) {
      group.dispose();
    }
    _groups.clear();
    _waiting.clear();
    clearCatalogChanges();
  }

  void _invalidate(String id) {
    if (!mounted || _query == null) return;
    _needsSubmit.add(id);
    setState(() {
      final group = _groups.remove(id);
      group?.dispose();
      _waiting.remove(group);
      clearCatalogChanges(id);
      _drain();
    });
  }

  @override
  void resetDirectory(MangaRemoteServerSummary server) {
    _invalidate(server.instanceId);
    unawaited(_openRoot(server));
  }

  Future<void> _openRoot(MangaRemoteServerSummary server) async {
    if (!await directoryAccess() || !mounted) return;
    await openMangaCatalog(context, widget.service, widget.runtime, server.instanceId, server.displayName,
        detailBuilder: widget.detailBuilder, server: server, remember: false);
  }

  Future<void> _filter(List<MangaSourceDescriptor> sources, MangaSourceDescriptor source) async {
    if (syncing) return;
    FocusScope.of(context).unfocus();
    final access = MangaInteraction(() => widget.service, source.instanceId, matches: () => _single == source);
    final definitions = source.dynamicFilters ? await loadFilters(source.instanceId) : source.filters;
    if (!mounted || definitions == null || !access.current(context)) return;
    final previous = _groups[source.instanceId]?.filters ?? const <String, String>{};
    Map<String, String> filters = const {};
    if (definitions.isEmpty) {
      showCampusToast(context, '暂无筛选项');
      if (previous.isEmpty) return;
    } else {
      final values = await showMangaSourceForm(context, '筛选', mangaFilterFields(definitions), previous,
          filters: true, incognito: widget.service.confirmedIncognito);
      if (values == null || !mounted || !access.current(context)) return;
      filters = values;
    }
    if (filters.isEmpty && _field.text.trim().isEmpty) {
      setState(() {
        _clear();
        _query = null;
      });
      return;
    }
    _submit(sources, filters: filters, definitions: definitions);
  }

  void _submit(List<MangaSourceDescriptor> sources, {
    Map<String, String>? filters, List<MangaPluginFilterDef>? definitions,
  }) {
    if (syncing || _selected.isEmpty) return;
    FocusScope.of(context).unfocus();
    final query = _field.text.trim();
    final previous = _groups[_single?.instanceId];
    final values = filters ?? previous?.filters ?? const <String, String>{};
    final fields = definitions ?? previous?.definitions;
    if (query == _query && _selected.every(_groups.containsKey) &&
        (_single == null || mapEquals(values, previous?.filters))) {
      return;
    }
    if (_scroll.hasClients) _scroll.jumpTo(0);
    setState(() {
      if (query != _query) {
        _clear();
        _query = query;
      } else if (previous != null && !mapEquals(values, previous.filters)) {
        previous.dispose();
        _waiting.remove(previous);
        _groups.remove(previous.id);
        clearCatalogChanges(previous.id);
      }
      _pauseCovers = false;
      _needsSubmit.removeAll(_selected);
      _fill(sources, filters: values, definitions: fields);
    });
  }

  void _fill(List<MangaSourceDescriptor> sources, {
    Map<String, String> filters = const {}, List<MangaPluginFilterDef>? definitions,
  }) {
    if (_query == null) return;
    for (final source in sources) {
      final id = source.instanceId;
      if (!_selected.contains(id) || _groups.containsKey(id) || _needsSubmit.contains(id)) continue;
      final group = _Group(source, _query!, filters, definitions ?? source.filters);
      _groups[id] = group;
      _waiting.add(group);
    }
    _drain();
  }

  void _changeScope(List<MangaSourceDescriptor> sources, _Scope scope, [Set<String>? selected]) {
    if (syncing) return;
    FocusScope.of(context).unfocus();
    final ids = selected ?? {for (final s in sources) if (scope == _Scope.all || s.pinned) s.instanceId};
    setState(() {
      _scope = scope;
      final added = ids.difference(_selected);
      _selected = ids;
      _single = ids.length == 1 ? sources.firstWhere((s) => s.instanceId == ids.single) : null;
      _waiting.removeWhere((g) => !ids.contains(g.id));
      for (final group in _groups.values) {
        if (!ids.contains(group.id)) {
          group.stop();
        } else if (added.contains(group.id) && group.phase == _Phase.stopped) {
          _enqueue(group);
        }
      }
      if (added.isNotEmpty) _pauseCovers = false;
      _fill(sources);
    });
  }

  Future<void> _pick(List<MangaSourceDescriptor> sources) async {
    FocusScope.of(context).unfocus();
    final service = widget.service;
    final lock = service.lockRevision, extension = service.extensionRevision, restore = service.restoreRevision;
    final selected = await showCampusSheet<Set<String>>(
      context: context,
      builder: (_) => _SourcePicker(sources, _selected, service.confirmedIncognito),
    );
    if (!mounted || selected == null || !mangaRouteForeground(service) || service.applyingPrivacy ||
        lock != service.lockRevision || extension != service.extensionRevision || restore != service.restoreRevision ||
        ModalRoute.isCurrentOf(context) != true) {
      return;
    }
    _changeScope(sources, _Scope.custom, selected);
  }

  void _stop() => setState(() {
    _pauseCovers = true;
    _waiting.clear();
    for (final group in _active) {
      group.stop();
    }
  });

  void _resume() => setState(() {
    _pauseCovers = false;
    for (final group in _active.where((g) => g.phase == _Phase.stopped)) {
      _enqueue(group);
    }
    _drain();
  });

  void _enqueue(_Group group, {MangaChallengeRequest? verified, bool first = false}) {
    group.phase = _Phase.queued;
    group.failure = null;
    group.verified = verified;
    if (first) {
      _waiting.addFirst(group);
    } else {
      _waiting.add(group);
    }
  }

  void _retry(_Group group, {MangaChallengeRequest? verified}) {
    if (!_current(group) || group.pending || group.cooldown?.isActive == true) return;
    setState(() {
      _pauseCovers = false;
      _enqueue(group, verified: verified, first: true);
      _drain();
    });
  }

  // 首屏、单源重试、验证重放及翻页都用同一并发上限。每次只查一个源，不重复枚举整份图源目录。
  void _drain() {
    var available = _limit - _active.where((g) => g.phase == _Phase.searching).length;
    while (available-- > 0 && _waiting.isNotEmpty) {
      final group = _waiting.removeFirst();
      group.phase = _Phase.searching;
      final request = group.request = Completer<void>();
      unawaited(_read(group, request));
    }
  }

  Future<void> _read(_Group group, Completer<void> request) async {
    bool current() => _current(group) && group.request == request;
    final verified = group.verified;
    group.verified = null;
    Future<MangaRemoteCatalogPage> read() => widget.service.workspace.browseSource(
      group.id, query: group.effectiveQuery, filters: group.filters, cursor: group.cursor, cancel: request.future,
    );
    try {
      final page = await (verified == null ? read() : verified.retry(read));
      if (!current()) return;
      widget.service.setNeedsVerification(group.id, false);
      group.append(page);
    } catch (error, stack) {
      if (!current()) return;
      campusLog('[Manga] action=search errorType=${error.runtimeType}\n$stack');
      group.failure = error is MangaRemoteException ? error : const MangaRemoteException('搜索失败', code: MangaErrorCode.corrupt);
      if (group.failure?.code == MangaErrorCode.challengeRequired) widget.service.setNeedsVerification(group.id, true);
      final delay = group.failure?.retryAt?.difference(DateTime.now());
      if (delay != null && delay > Duration.zero) {
        group.cooldown = Timer(delay, () {
          if (_current(group)) setState(() {});
        });
      }
    } finally {
      if (current() && group.phase == _Phase.searching) {
        setState(() {
          group.phase = _Phase.finished;
          group.request = null;
          _drain();
        });
      }
    }
  }

  Future<void> _verify(_Group group, MangaChallengeRequest request) async {
    final access = MangaInteraction(
      () => widget.service, group.id, source: group.source,
      matches: () => _current(group) && group.failure?.challenge == request,
    );
    final done = await confirmMangaInteraction(context, access, widget.runtime.displayOrientation, request);
    if (done && mounted && access.current(context)) _retry(group, verified: request);
  }

  void _viewAll(_Group group) {
    if (!_current(group) || syncing) return;
    FocusScope.of(context).unfocus();
    final source = group.source;
    unawaited(openMangaCatalog(
      context, widget.service, widget.runtime, group.id, source.name,
      detailBuilder: widget.detailBuilder,
      initialQuery: group.query, initialFilters: group.filters, initialDefinitions: group.definitions,
      dynamicFilters: source.dynamicFilters, remember: !widget.service.confirmedIncognito,
      server: source.remoteKind == null ? null : MangaRemoteServerSummary(
        instanceId: group.id, kind: source.remoteKind!, displayName: source.name,
      ),
    ));
  }

  Widget _chip(String label, bool selected, VoidCallback? onPressed, {bool dropdown = false}) {
    final palette = CampusPalette.of(context);
    return MergeSemantics(child: Semantics(selected: selected, child: FilledButton(
      onPressed: onPressed,
      style: FilledButton.styleFrom(
        foregroundColor: selected ? palette.primary : palette.onSurface,
        textStyle: Theme.of(context).textTheme.bodyMedium!.copyWith(fontWeight: FontWeight.w600),
        minimumSize: const Size(48, 36), padding: const EdgeInsets.symmetric(horizontal: 10),
        backgroundBuilder: (context, states, child) => CampusTonalSurface(
          states: {...states, if (selected) WidgetState.selected}, neutral: true, child: child!,
        ),
      ),
      child: Row(mainAxisSize: MainAxisSize.min, spacing: CampusGap.tight, children: [
        if (selected && MediaQuery.highContrastOf(context)) const CampusIcon(CampusIcons.check, size: 16),
        Text(label),
        if (dropdown) const CampusIcon(CampusIcons.expand, size: 16),
      ]),
    )));
  }

  Widget _controls(List<MangaSourceDescriptor> sources) {
    final active = _active.toList();
    final busy = active.any((g) => g.pending);
    final stopped = active.any((g) => g.phase == _Phase.stopped);
    final filtered = _groups[_single?.instanceId]?.filters.isNotEmpty == true;
    return Padding(
      padding: const EdgeInsets.fromLTRB(CampusGap.large, CampusGap.small, CampusGap.large, 0),
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, mainAxisSize: MainAxisSize.min, children: [
        catalogSearch(_field, syncing || _selected.isEmpty ? null : () => _submit(sources)),
        const SizedBox(height: CampusGap.tight),
        SingleChildScrollView(scrollDirection: Axis.horizontal, child: Row(spacing: CampusGap.small, children: [
          _chip('全部', _scope == _Scope.all, syncing ? null : () => _changeScope(sources, _Scope.all)),
          _chip('已置顶', _scope == _Scope.pinned, syncing ? null : () => _changeScope(sources, _Scope.pinned)),
          _chip('图源 ${_selected.length}', _scope == _Scope.custom, syncing ? null : () => _pick(sources), dropdown: true),
          _chip('有结果', _onlyResults, () => setState(() => _onlyResults = !_onlyResults)),
          if (_single case final source? when source.dynamicFilters || source.filters.isNotEmpty)
            mangaAction(filtered ? '已筛选' : '筛选', CampusIcons.filter, syncing ? null : () => _filter(sources, source),
                busy: loadingFilters),
        ])),
        if (_query != null)
          MangaSearchProgress(
            completed: active.where((g) => g.phase == _Phase.finished).length,
            total: active.length, withResults: active.where((g) => g.items.isNotEmpty).length,
            onStop: busy ? _stop : null, onResume: !busy && stopped ? _resume : null,
          ),
      ]),
    );
  }

  Widget _header(_Group group) {
    final source = group.source;
    final text = Theme.of(context).textTheme;
    final title = text.bodyLarge!.copyWith(fontWeight: FontWeight.w600);
    final count = group.items.isEmpty ? '' : '${group.items.length}本';
    final label = '在${source.name}中查看全部';
    const more = '查看全部';
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      LayoutBuilder(builder: (context, box) {
        final needed = 24 + CampusGap.small * 3 + campusTextWidth(context, '图源标题字', style: title)
            + campusTextWidth(context, count, style: text.bodyMedium) + campusTextWidth(context, more, style: text.bodyMedium)
            + 36;
        final compact = box.maxWidth < needed;
        return Row(spacing: CampusGap.small, children: [
          mangaSourceIcon(source, size: 24),
          Expanded(child: Text(source.name, style: title, maxLines: 1, overflow: TextOverflow.ellipsis)),
          if (count.isNotEmpty) Text(count, style: text.bodyMedium),
          Semantics(
            button: true, label: label, excludeSemantics: true, onTap: syncing ? null : () => _viewAll(group),
            child: TextButton(
              onPressed: syncing ? null : () => _viewAll(group),
              style: TextButton.styleFrom(
                minimumSize: const Size.square(48), padding: const EdgeInsets.symmetric(horizontal: CampusGap.small),
                textStyle: text.bodyMedium!.copyWith(fontWeight: FontWeight.w600),
              ),
              child: Row(mainAxisSize: MainAxisSize.min, spacing: CampusGap.tight, children: [
                if (!compact) const Text(more),
                const CampusIcon(CampusIcons.next, size: 16),
              ]),
            ),
          ),
        ]);
      }),
      if (group.effectiveQuery != group.query)
        const Padding(padding: EdgeInsets.only(bottom: CampusGap.small), child: Row(spacing: CampusGap.tight, children: [
          CampusIcon(CampusIcons.info, size: 14),
          Flexible(child: EndpointTag('漫本仅搜前三词，结果更宽')),
        ])),
    ]);
  }

  Widget _failure(_Group group, MangaRemoteException error) {
    final palette = CampusPalette.of(context);
    final challenge = error.code == MangaErrorCode.challengeRequired;
    final limited = error.code == MangaErrorCode.rateLimited || error.retryAt != null;
    final verify = error.challenge;
    final canVerify = challenge && verify != null && verify.sourceId == group.id &&
        verify.targetUrl.scheme == 'https' && verify.allowedHosts.contains(verify.targetUrl.host) &&
        !error.hasPost && widget.service.challengeBridge != null;
    final waiting = group.cooldown?.isActive == true;
    return Wrap(spacing: CampusGap.small, runSpacing: CampusGap.tight, crossAxisAlignment: WrapCrossAlignment.center, children: [
      EndpointStatusPill(
        challenge ? '需验证' : limited ? '限流' : '失败',
        tone: challenge || limited ? palette.attentionText : palette.danger,
        icon: challenge ? CampusIcons.shieldAlert : limited ? CampusIcons.timer : CampusIcons.failed,
      ),
      if (limited && error.retryAt != null)
        Text(waiting ? '${formatCampusClock(error.retryAt!)} 后可重试' : '可以重试')
      else if (!challenge)
        Text(mangaRemoteError(error, '搜索失败')),
      if (canVerify)
        mangaAction('进行验证', CampusIcons.web, () => _verify(group, verify))
      else
        mangaAction('重试', CampusIcons.sync, waiting ? null : () => _retry(group)),
      if (!canVerify && !limited && group.source.kind != MangaRuntimeKind.local)
        mangaAction('线路', CampusIcons.speed, () => showMangaRouteSheet(
          context, widget.service, group.id, group.source.name, display: widget.runtime.displayOrientation,
        )),
    ]);
  }

  Widget _footer(_Group group) {
    switch (group.phase) {
      case _Phase.queued:
        return const Text('等待中');
      case _Phase.searching:
        return const Row(spacing: CampusGap.small, children: [CampusLoader(size: 18), Text('正在搜索')]);
      case _Phase.stopped:
        return Row(spacing: CampusGap.small, children: [
          const Text('已停止'), mangaAction('继续', CampusIcons.resume, () => _retry(group)),
        ]);
      case _Phase.finished:
        if (group.failure case final failure?) return _failure(group, failure);
        if (group.empty) return const Text('未找到漫画');
        if (group.visible == group.items.length && group.cursor == null) {
          return const Center(child: Text('已全部显示'));
        }
        return Center(child: mangaAction('继续加载', CampusIcons.expand, () {
          if (group.visible < group.items.length) {
            setState(() => group.visible = group.items.length);
          } else {
            _retry(group);
          }
        }));
    }
  }

  Widget _section(_Group group) {
    final visible = group.visible;
    return _AnchoredGroup(
      key: ObjectKey(group),
      child: _onlyResults && group.empty ? const SliverToBoxAdapter() : SliverPadding(
        padding: const EdgeInsets.symmetric(horizontal: CampusGap.large, vertical: CampusGap.small),
        sliver: SliverMainAxisGroup(slivers: [
          SliverToBoxAdapter(child: _header(group)),
          SliverList.builder(
            itemCount: visible,
            itemBuilder: (_, index) {
              final item = group.items[index];
              return catalogTile(group.id, item, pauseCovers: _pauseCovers,
                  isCurrent: () => _current(group) && identical(item, group.items[index]));
            },
          ),
          SliverToBoxAdapter(child: _footer(group)),
        ]),
      ),
    );
  }

  @override
  Widget build(BuildContext context) => MangaToolPage(
    title: '全局搜源',
    future: _sources,
    retry: () => setState(() {
      _sources = _load();
    }),
    content: (sources) => Column(children: [
      ListenableBuilder(listenable: widget.service, builder: (_, _) => _controls(sources)),
      Expanded(child: NotificationListener<Notification>(
        onNotification: (notice) => notice is ScrollNotification || notice is ScrollMetricsNotification,
        child: CampusScrollFade(child: CustomScrollView(
          controller: _scroll,
          slivers: [
            for (final source in sources)
              if (_groups[source.instanceId] case final group? when _selected.contains(group.id)) _section(group),
            const CampusScrollTail(),
          ],
        )),
      )),
    ]),
  );
}

/// 上方慢源回包后，布局阶段就按实际增高量补偿视口。不调用 jumpTo 打断用户拖动或惯性滚动。
class _AnchoredGroup extends SingleChildRenderObjectWidget {
  const _AnchoredGroup({super.key, required super.child});
  @override
  RenderProxySliver createRenderObject(BuildContext context) => _RenderAnchoredGroup();
}

class _RenderAnchoredGroup extends RenderProxySliver {
  double? _extent;

  @override
  void performLayout() {
    final old = _extent;
    super.performLayout();
    if (geometry!.scrollOffsetCorrection != null) return;
    final next = _extent = geometry!.scrollExtent;
    if (old != null && old > 0 && constraints.scrollOffset >= old && (next - old).abs() > .01) {
      geometry = SliverGeometry(scrollOffsetCorrection: next - old);
    }
  }
}

class _SourcePicker extends StatefulWidget {
  const _SourcePicker(this.sources, this.selected, this.incognito);
  final List<MangaSourceDescriptor> sources;
  final Set<String> selected;
  final bool incognito;

  @override
  State<_SourcePicker> createState() => _SourcePickerState();
}

class _SourcePickerState extends State<_SourcePicker> {
  final _field = TextEditingController();
  late final _ids = {...widget.selected};
  late final _languages = {for (final s in widget.sources) mangaLanguageCode(s.language)}.toList()..sort();
  String? _language;

  @override
  void dispose() {
    _field.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => CampusSheetPanel(
    child: GlassPanelScope(opaque: true, child: Padding(
      padding: const EdgeInsets.symmetric(horizontal: CampusGap.large, vertical: CampusGap.small),
      child: ListenableBuilder(listenable: _field, builder: (context, _) {
        final term = _field.text.trim().toLowerCase();
        final visible = [
          for (final s in widget.sources)
            if ((_language == null || mangaLanguageCode(s.language) == _language) &&
                (term.isEmpty || s.name.toLowerCase().contains(term))) s,
        ];
        void apply(Set<String> value) => Navigator.pop(context, value);
        return Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          CampusSearchField(controller: _field, hint: '搜索图源', enableIMEPersonalizedLearning: !widget.incognito),
          Flexible(child: CustomScrollView(shrinkWrap: true, slivers: [
            SliverToBoxAdapter(child: SingleChildScrollView(scrollDirection: Axis.horizontal, child: Row(
              spacing: CampusGap.small,
              children: [
                CampusGlassChip(label: '全部语言', selected: _language == null, onSelected: (_) => setState(() => _language = null)),
                for (final language in _languages)
                  CampusGlassChip(label: mangaLanguageLabel(language), selected: _language == language,
                      onSelected: (_) => setState(() => _language = language)),
              ],
            ))),
            SliverToBoxAdapter(child: Wrap(spacing: CampusGap.small, runSpacing: CampusGap.tight, children: [
              mangaAction('全选', CampusIcons.selectMultiple, () => setState(() => _ids.addAll(visible.map((s) => s.instanceId)))),
              mangaAction('清空', CampusIcons.close, () => setState(_ids.clear)),
            ])),
            if (visible.isEmpty) const SliverToBoxAdapter(child: Text('未找到图源')),
            SliverList.builder(itemCount: visible.length, itemBuilder: (context, index) {
              final source = visible[index];
              final id = source.instanceId;
              return Row(key: ValueKey(id), spacing: CampusGap.tight, children: [
                Expanded(child: CheckboxListTile(
                  value: _ids.contains(id),
                  onChanged: (checked) => setState(() {
                    if (checked == true) {
                      _ids.add(id);
                    } else {
                      _ids.remove(id);
                    }
                  }),
                  title: Text(source.name),
                  subtitle: Text(mangaLanguageLabel(source.language)),
                  controlAffinity: ListTileControlAffinity.leading, contentPadding: EdgeInsets.zero,
                )),
                TextButton.icon(
                  onPressed: () => apply({id}),
                  icon: const CampusIcon(CampusIcons.next, size: 16), label: const Text('仅此源'),
                ),
              ]);
            }),
          ])),
          FilledButton.icon(onPressed: () => apply(_ids), style: campusProminent,
              icon: const CampusIcon(CampusIcons.check), label: const Text('应用')),
        ]);
      }),
    )),
  );
}
