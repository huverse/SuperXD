import 'dart:async';

import 'package:flutter/material.dart';

import 'package:superxd/domain/anime_kazumi_rule.dart';
import 'package:superxd/domain/anime_models.dart' show AnimeEpisode, AnimeSubject;
import 'package:superxd/domain/campus_log.dart';
import 'package:superxd/theme/campus_icons.dart';
import 'package:superxd/theme/campus_loading.dart';
import 'package:superxd/theme/campus_palette.dart';
import 'package:superxd/theme/campus_progress_ring.dart';
import 'package:superxd/theme/campus_surface.dart';
import 'package:superxd/theme/campus_theme.dart';
import 'package:superxd/theme/campus_tokens.dart';
import 'package:superxd/theme/campus_transitions.dart';
import 'package:superxd/toolbox/cinema/anime/anime_extensions_page.dart';
import 'package:superxd/toolbox/cinema/anime/anime_extensions_port.dart';
import 'package:superxd/toolbox/cinema/anime/anime_service.dart';
import 'package:superxd/toolbox/cinema/anime/anime_source_episodes.dart';
import 'package:superxd/toolbox/cinema/anime/anime_source_port.dart';

/// 由用户点「搜源选集」触发。片名只交给启用的扩展，选择搜索结果后才加载分集。
Future<void> showAnimeSourceSheet(
  BuildContext context, {
  required AnimeService service,
  required AnimeSubject subject,
  AnimeEpisode? target,
}) => service.pushSheet<void>(
  context,
  (_) => AnimeSourceSheet(service: service, subject: subject, target: target),
);

class AnimeSourceSheet extends StatefulWidget {
  const AnimeSourceSheet({super.key, required this.service, required this.subject, this.target});

  final AnimeService service;
  final AnimeSubject subject;
  final AnimeEpisode? target;

  @override
  State<AnimeSourceSheet> createState() => _SourceSheetState();
}

class _SourceRow {
  _SourceRow(this.item);
  final AnimeExtensionItem item;
  String query = '';
  AnimeSourceHit? hit;
  Completer<void>? probe;
  List<AnimeRouteMeasurement> routes = const [];

  String get id => item.id;
  List<AnimeRuleSearchItem> get matches => hit?.status == AnimeSourceStatus.ok && hit?.value?.captchaDetected == false
      ? hit!.value!.items
      : const [];

  String get status => hit?.label ?? '搜索中';
}

void _log(String action, Object error, StackTrace stack) =>
    campusLog('[Anime] action=$action errorType=${error.runtimeType}\n$stack');

class _SourceSheetState extends State<AnimeSourceSheet> with WidgetsBindingObserver {
  final _subscriptions = <StreamSubscription<AnimeSourceHit>>{};
  final _sources = <_SourceRow>[];
  bool _loading = true;
  String? _error;
  _SourceRow? _selected;
  AnimeRuleSearchItem? _match;
  Completer<void>? _fetching;
  List<AnimeRuleRoad>? _roads;
  String? _seasonId;
  Map<String, AnimeEpisode>? _savedEpisodes;
  bool _closed = false;
  int _generation = 0;

  AnimeSourcePort get _port => widget.service.ports.sources!;
  bool get _foreground => !_closed && mounted && WidgetsBinding.instance.lifecycleState == AppLifecycleState.resumed;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    unawaited(_load());
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _close();
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (_closed || state == AppLifecycleState.resumed) return;
    setState(_cancelAll);
  }

  void _close() {
    _closed = true;
    _cancelAll();
  }

  void _cancelAll() {
    _generation++;
    _stopSearch();
    for (final source in _sources) {
      source.probe?.complete();
      source.probe = null;
    }
    _cancelChapters();
  }

  Future<void> _load() async {
    final ticket = _generation;
    final ports = widget.service.ports;
    if (ports.extensions == null || ports.sources == null) {
      _error = '当前工作区未接入片源服务';
      _loading = false;
      return;
    }
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final installed = await ports.extensions!.installedSources();
      if (_closed) return;
      final bindings = await widget.service.workspace.listSourceBindings(widget.subject.subjectId);
      if (_closed) return;
      final aliases = {
        for (final binding in bindings)
          if (binding.searchAlias.isNotEmpty) binding.sourceId: binding.searchAlias,
      };
      _sources
        ..clear()
        ..addAll([
          for (final item in installed)
            if (item.enabled && item.canEnable) _SourceRow(item)..query = aliases[item.id] ?? widget.subject.displayTitle,
        ]);
      if (_foreground && ticket == _generation) {
        _searchAll();
      } else {
        _stopSearch();
      }
    } catch (error, stack) {
      _log('source_list', error, stack);
      _error = '读取片源失败';
    } finally {
      if (!_closed) setState(() => _loading = false);
    }
  }

  void _searchAll() {
    final groups = <String, List<_SourceRow>>{};
    for (final row in _sources) {
      (groups[row.query] ??= []).add(row);
    }
    for (final entry in groups.entries) {
      _search(entry.value, entry.key);
    }
  }

  void _search(List<_SourceRow> rows, String query) {
    if (!_foreground || rows.isEmpty) return;
    final pending = {for (final row in rows) row.id: row};
    setState(() {
      for (final row in rows) {
        row.query = query;
        row.hit = null;
      }
    });

    // 每轮只负责尚未交付的行。一个源已返回就能改词，无需等待其他源。
    void finish() {
      if (_closed) return;
      setState(() {
        for (final row in pending.values) {
          row.hit = AnimeSourceHit(sourceId: row.id, status: AnimeSourceStatus.failed);
        }
      });
    }

    try {
      final stream = _port.searchSources(query, pending.keys.toList());
      late final StreamSubscription<AnimeSourceHit> job;
      job = stream.listen(
        (hit) {
          final row = pending.remove(hit.sourceId);
          if (!_closed && row != null) setState(() => row.hit = hit);
        },
        onError: (Object error, StackTrace stack) => _log('source_search', error, stack),
        onDone: () {
          if (_subscriptions.remove(job)) finish();
        },
      );
      _subscriptions.add(job);
    } catch (error, stack) {
      _log('source_search', error, stack);
      finish();
    }
  }

  void _stopSearch() {
    for (final job in _subscriptions) {
      unawaited(job.cancel().catchError((Object error, StackTrace stack) => _log('source_stop', error, stack)));
    }
    _subscriptions.clear();
    for (final row in _sources) {
      row.hit ??= AnimeSourceHit(sourceId: row.id, status: AnimeSourceStatus.cancelled);
    }
  }

  Future<void> _edit(_SourceRow row) async {
    final query = await showCampusDialog<String>(
      context: context,
      builder: (_) => _KeywordDialog(name: row.item.name, subject: widget.subject, initial: row.query),
    );
    if (_foreground && query != null && row.hit != null) _search([row], query);
  }

  Future<void> _probe(_SourceRow row) async {
    if (!_foreground) return;
    if (row.probe case final active?) {
      active.complete();
      setState(() => row.probe = null);
      return;
    }
    final pending = Completer<void>();
    setState(() {
      row.probe = pending;
      row.routes = const [];
    });
    try {
      final routes = await _port.probeSource(row.id, cancel: pending.future);
      if (pending.isCompleted || !_foreground || !mounted) return;
      row.routes = routes;
      if (routes.isEmpty) showCampusToast(context, '暂无可测速的线路');
    } catch (error, stack) {
      if (pending.isCompleted) return;
      _log('source_probe', error, stack);
      if (mounted) showCampusToast(context, '测速失败');
    } finally {
      if (mounted && row.probe == pending) setState(() => row.probe = null);
    }
  }

  void _cancelChapters() {
    _fetching?.complete();
    _fetching = null;
    if (_roads == null) _match = null;
  }

  Future<void> _chapters(_SourceRow source, AnimeRuleSearchItem match) async {
    if (!_foreground || _fetching != null) return;
    final pending = Completer<void>();
    setState(() {
      _match = match;
      _fetching = pending;
    });
    try {
      final result = await _port.sourceChapters(source.id, match.sourceRef, cancel: pending.future, hit: source.hit);
      if (pending.isCompleted || !mounted) return;
      if (result.roads.every((road) => road.episodes.isEmpty)) {
        showCampusToast(context, '没有可选分集，请尝试其他结果');
        return;
      }
      final seasons = await widget.service.workspace.listSeasons(widget.subject.subjectId);
      if (pending.isCompleted || !mounted) return;
      _seasonId = seasons.singleOrNull?.seasonId;
      _roads = result.roads;
    } catch (error, stack) {
      if (pending.isCompleted) return;
      _log('source_chapters', error, stack);
      if (mounted) showCampusToast(context, '读取分集失败，请重试');
    } finally {
      if (mounted && _fetching == pending) {
        setState(() {
          _fetching = null;
          if (_roads == null) _match = null;
        });
      }
    }
  }

  AnimePlayLaunchRequest _request(int roadIndex, int episodeIndex) => AnimePlayLaunchRequest(
    subject: widget.subject,
    seasonId: _seasonId,
    knownEpisodes: _savedEpisodes,
    sourceId: _selected!.id,
    sourceRef: _match!.sourceRef,
    roadIndex: roadIndex,
    road: _roads![roadIndex],
    episodeIndex: episodeIndex,
  );

  Future<bool> _enqueue(int roadIndex, int episodeIndex) async {
    final workspace = widget.service.workspace;
    final downloads = widget.service.ports.downloads;
    final roads = _roads;
    final ticket = _generation;
    bool active() => _foreground && ticket == _generation && identical(_roads, roads);
    if (roads == null || !active() || downloads == null) return false;
    final subject = widget.subject;
    // 只补离线列表所需的元数据，不用源给出的集名覆盖已有的 Bangumi 分集编号。
    if (_savedEpisodes == null) {
      final saved = await workspace.loadSubject(subject.subjectId);
      if (!active()) return false;
      if (saved == null) await workspace.upsertSubject(subject);
      if (!active()) return false;
      final episodes = await workspace.listEpisodes(subject.subjectId);
      if (!active()) return false;
      _savedEpisodes = {for (final episode in episodes) episode.episodeId: episode};
    }
    final request = _request(roadIndex, episodeIndex);
    if (!_savedEpisodes!.containsKey(request.episodeId)) {
      await workspace.upsertEpisode(request.episode);
      _savedEpisodes![request.episodeId] = request.episode;
    }
    if (!active()) return false;
    return downloads.enqueueEpisode(
      request,
      confirmLegacy: () async {
        if (!mounted || !active()) return null;
        final choice = await showCampusDialog<bool>(
          context: context,
          builder: (dialog) => CampusGlassDialog(
            title: const Text('发现旧版下载'),
            scrollable: true,
            content: Text('「${request.episode.title}」已有同线路下载。仅在确认版本一致时认领。'),
            actions: [
              FilledButton.icon(
                onPressed: () => Navigator.pop(dialog, false),
                icon: const CampusIcon(CampusIcons.download),
                label: const Text('另下此版本'),
              ),
              TextButton.icon(
                onPressed: () => Navigator.pop(dialog, true),
                icon: const CampusIcon(CampusIcons.check),
                label: const Text('认领旧下载'),
              ),
              TextButton.icon(
                onPressed: () => Navigator.pop(dialog),
                icon: const CampusIcon(CampusIcons.close),
                label: const Text('取消'),
              ),
            ],
          ),
        );
        return active() ? choice : null;
      },
    );
  }

  void _back() {
    setState(() {
      _cancelChapters();
      if (_roads != null) {
        _generation++;
        _roads = null;
        _match = null;
      } else {
        _selected = null;
      }
    });
  }

  Widget _sourceList() {
    final searching = _subscriptions.isNotEmpty;
    final count = _sources.where((row) => row.hit != null).length;
    return ListView.builder(
      key: const PageStorageKey('anime-source-list'),
      padding: const EdgeInsets.only(bottom: CampusGap.large),
      itemCount: 1 + _sources.length,
      itemBuilder: (context, index) {
        if (index == 0) {
          return Wrap(
            alignment: WrapAlignment.spaceBetween,
            crossAxisAlignment: WrapCrossAlignment.center,
            spacing: CampusGap.small,
            runSpacing: CampusGap.tight,
            children: [
              Text('片源 $count / ${_sources.length}'),
              FilledButton.icon(
                onPressed: searching
                    ? () => setState(_stopSearch)
                    : _searchAll,
                icon: searching
                    ? CampusProgressRing(
                        size: 25,
                        progress: count / _sources.length,
                        child: const CampusIcon(CampusIcons.stop, size: 16),
                      )
                    : const CampusIcon(CampusIcons.search),
                label: Text(searching ? '停止搜索' : '搜索全部'),
              ),
            ],
          );
        }
        final row = _sources[index - 1];
        return _SourceCard(
          key: ValueKey(row.id),
          row: row,
          onEdit: () => _edit(row),
          onProbe: () => _probe(row),
          onSelect: () => setState(() => _selected = row),
        );
      },
    );
  }

  Widget _matches(_SourceRow source) => ListView.builder(
    key: PageStorageKey(('matches', source.id, source.query)),
    padding: const EdgeInsets.only(bottom: CampusGap.large),
    itemCount: source.matches.length,
    itemBuilder: (context, index) {
      final match = source.matches[index];
      final busy = _match == match;
      return CampusSurface(
        margin: const EdgeInsets.only(top: CampusGap.small),
        onTap: busy
            ? () => setState(_cancelChapters)
            : _fetching == null ? () => _chapters(source, match) : null,
        child: Row(
          spacing: CampusGap.small,
          children: [
            Expanded(child: Text(match.name, maxLines: 3, overflow: TextOverflow.ellipsis)),
            if (busy)
              Semantics(
                label: '停止加载分集',
                child: const CampusProgressRing(size: 28, child: CampusIcon(CampusIcons.stop, size: 16)),
              )
            else
              CampusIcon(CampusIcons.episodes, color: CampusPalette.of(context).primary),
          ],
        ),
      );
    },
  );

  Widget _body() {
    if (_loading) return const CampusLoading(label: '读取片源');
    if (_error case final message?) {
      return widget.service.ports.sources != null && widget.service.ports.extensions != null
          ? SingleChildScrollView(child: CampusLoadError(message: message, onRetry: _load))
          : Center(child: Text(message));
    }
    if (_sources.isEmpty) {
      return SingleChildScrollView(
        padding: const EdgeInsets.symmetric(vertical: CampusGap.section),
        child: Column(
          spacing: CampusGap.medium,
          children: [
            const Text('暂无已启用的片源'),
            FilledButton.icon(
              onPressed: () async {
                await widget.service.pushPage(context, CampusPageRoute<void>(
                  builder: (_) => AnimeExtensionsPage(service: widget.service),
                ));
                if (mounted && !_closed) await _load();
              },
              icon: const CampusIcon(CampusIcons.toolbox),
              label: const Text('管理扩展'),
            ),
          ],
        ),
      );
    }
    if (_roads case final roads?) {
      return AnimeSourceEpisodes(
        roads: roads,
        onPlay: (road, episode) => widget.service.openPlayer(context, _request(road, episode)),
        onDownload: widget.service.ports.downloads != null ? _enqueue : null,
      );
    }
    if (_selected case final source?) return _matches(source);
    return _sourceList();
  }

  @override
  Widget build(BuildContext context) => PopScope<void>(
    canPop: _selected == null,
    onPopInvokedWithResult: (popped, _) {
      if (popped) {
        _close();
      } else if (_selected != null) {
        _back();
      }
    },
    child: CampusSheetPanel(
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: CampusGap.large),
        child: Column(
          children: [
            Row(
              children: [
                if (_selected != null)
                  IconButton(
                    tooltip: _roads == null ? '返回片源' : '返回匹配',
                    onPressed: _back,
                    icon: const CampusIcon(CampusIcons.back),
                  ),
                Expanded(
                  child: Text(
                    _roads != null ? _match!.name : _selected?.item.name ?? widget.subject.displayTitle,
                    style: Theme.of(context).textTheme.titleMedium,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
                IconButton(
                  tooltip: '关闭选源',
                  onPressed: () => Navigator.pop(context),
                  icon: const CampusIcon(CampusIcons.close),
                ),
              ],
            ),
            Expanded(child: _body()),
          ],
        ),
      ),
    ),
  );
}

class _SourceCard extends StatelessWidget {
  const _SourceCard({
    super.key,
    required this.row,
    required this.onEdit,
    required this.onProbe,
    required this.onSelect,
  });

  final _SourceRow row;
  final VoidCallback onEdit, onProbe, onSelect;

  @override
  Widget build(BuildContext context) {
    final palette = CampusPalette.of(context);
    final text = Theme.of(context).textTheme;
    final item = row.item;
    final available = row.matches.isNotEmpty;
    return CampusSurface(
      onTap: available ? onSelect : null,
      margin: const EdgeInsets.only(top: CampusGap.small),
      padding: const EdgeInsets.all(CampusGap.medium),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        spacing: CampusGap.tight,
        children: [
          Row(
            spacing: CampusGap.small,
            children: [
              CampusIcon(item.isKazumi ? CampusIcons.sourceCode : CampusIcons.privacy, color: palette.primary),
              Expanded(child: Text(item.name, style: text.titleMedium, maxLines: 2, overflow: TextOverflow.ellipsis)),
              if (available) const CampusIcon(CampusIcons.next),
            ],
          ),
          Row(
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(row.status, style: text.bodyLarge),
                    Text(
                      item.isKazumi ? 'Kazumi' : '签名扩展',
                      style: text.bodyMedium?.copyWith(color: palette.onSurfaceVariant),
                    ),
                  ],
                ),
              ),
              if (item.canProbe)
                IconButton(
                  tooltip: row.probe == null ? '为${item.name}测速' : '停止测速',
                  onPressed: onProbe,
                  icon: row.probe == null
                      ? const CampusIcon(CampusIcons.speed)
                      : const CampusProgressRing(size: 28, child: CampusIcon(CampusIcons.stop, size: 16)),
                ),
              IconButton(
                tooltip: '为${item.name}改词重搜',
                onPressed: row.hit == null ? null : onEdit,
                icon: const CampusIcon(CampusIcons.edit),
              ),
            ],
          ),
          if (row.routes.isNotEmpty)
            Wrap(
              spacing: CampusGap.small,
              runSpacing: CampusGap.small,
              children: [for (final result in row.routes) _HealthBadge(result)],
            ),
        ],
      ),
    );
  }
}

class _HealthBadge extends StatelessWidget {
  const _HealthBadge(this.result);
  final AnimeRouteMeasurement result;

  @override
  Widget build(BuildContext context) {
    final palette = CampusPalette.of(context);
    final state = switch (result.health) {
      AnimeRouteHealth.ok => '正常',
      AnimeRouteHealth.needVerify => '需要验证',
      AnimeRouteHealth.rateLimited => '限流',
      AnimeRouteHealth.timeout => '超时',
      AnimeRouteHealth.unavailable => '不可用',
      AnimeRouteHealth.restricted => '未获授权',
    };
    final tone = switch (result.health) {
      AnimeRouteHealth.ok => palette.tagColors[2],
      AnimeRouteHealth.timeout || AnimeRouteHealth.unavailable => palette.danger,
      _ => palette.attentionText,
    };
    return DecoratedBox(
      decoration: ShapeDecoration(
        shape: const StadiumBorder(),
        color: Color.alphaBlend(tone.withValues(alpha: .09), palette.surface),
      ),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: CampusGap.medium, vertical: CampusGap.tight),
        child: Wrap(
          spacing: CampusGap.tight,
          runSpacing: CampusGap.tight,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            CampusIcon(result.health == AnimeRouteHealth.ok ? CampusIcons.success : CampusIcons.warning,
                size: 16, color: tone),
            Text(result.id, maxLines: 1, overflow: TextOverflow.ellipsis),
            Text(state),
            if (result.rttMs case final ms?) Text('$ms ms'),
          ],
        ),
      ),
    );
  }
}

class _KeywordDialog extends StatefulWidget {
  const _KeywordDialog({required this.name, required this.subject, required this.initial});
  final AnimeSubject subject;
  final String name, initial;

  @override
  State<_KeywordDialog> createState() => _KeywordDialogState();
}

class _KeywordDialogState extends State<_KeywordDialog> {
  late final _query = TextEditingController(text: widget.initial);
  final _field = GlobalKey<FormFieldState<String>>();

  @override
  void dispose() {
    _query.dispose();
    super.dispose();
  }

  void _submit() {
    if (ModalRoute.isCurrentOf(context) == true && _field.currentState!.validate()) {
      Navigator.pop(context, _query.text.trim());
    }
  }

  @override
  Widget build(BuildContext context) {
    final subject = widget.subject;
    final aliases = {subject.displayTitle, subject.title, ...subject.aliases}.where((name) => name.trim().isNotEmpty);
    return CampusGlassDialog(
      title: Text(widget.name, maxLines: 1, overflow: TextOverflow.ellipsis),
      scrollable: true,
      content: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        spacing: CampusGap.medium,
        children: [
          Padding(
            padding: EdgeInsets.only(top: campusFieldGap(context)),
            child: TextFormField(
              key: _field,
              controller: _query,
              decoration: const InputDecoration(labelText: '搜索词'),
              textInputAction: TextInputAction.search,
              onFieldSubmitted: (_) => _submit(),
              validator: (value) => switch (value?.trim().length ?? 0) {
                0 => '请输入搜索词',
                > 16384 => '搜索词过长',
                _ => null,
              },
            ),
          ),
          Wrap(
            spacing: CampusGap.small,
            runSpacing: CampusGap.small,
            children: [
              for (final alias in aliases)
                FilledButton.icon(
                  icon: const CampusIcon(CampusIcons.tag, size: 16),
                  label: Text(alias, maxLines: 2, overflow: TextOverflow.ellipsis),
                  onPressed: () => _query.value = TextEditingValue(
                    text: alias,
                    selection: TextSelection.collapsed(offset: alias.length),
                  ),
                ),
            ],
          ),
        ],
      ),
      actions: [
        TextButton(onPressed: () => Navigator.pop(context), child: const Text('取消')),
        FilledButton(onPressed: _submit, child: const Text('重搜')),
      ],
    );
  }
}
