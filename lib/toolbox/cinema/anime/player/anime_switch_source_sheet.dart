import 'dart:async';

import 'package:flutter/material.dart';

import 'package:superxd/domain/anime_catalog.dart';
import 'package:superxd/domain/anime_models.dart';
import 'package:superxd/domain/anime_workspace_port.dart';
import 'package:superxd/domain/campus_clock.dart';
import 'package:superxd/domain/campus_log.dart';
import 'package:superxd/domain/endpoint_route.dart';
import 'package:superxd/theme/campus_icons.dart';
import 'package:superxd/theme/campus_loading.dart';
import 'package:superxd/theme/campus_palette.dart';
import 'package:superxd/theme/campus_progress_ring.dart';
import 'package:superxd/theme/campus_surface.dart';
import 'package:superxd/theme/campus_tokens.dart';
import 'package:superxd/theme/campus_transitions.dart';
import 'package:superxd/theme/dot_separated_text.dart';
import 'package:superxd/toolbox/cinema/anime/anime_extensions_port.dart';
import 'package:superxd/toolbox/cinema/anime/anime_source_health.dart';
import 'package:superxd/toolbox/cinema/anime/anime_source_port.dart';
import 'package:superxd/toolbox/cinema/anime/anime_ui_kit.dart';
import 'package:superxd/toolbox/cinema/anime/player/anime_player_args.dart';
import 'package:superxd/toolbox/cinema/anime/player/anime_player_overlays.dart';
import 'package:superxd/toolbox/cinema/cinema_models.dart';

typedef _Choice = ({AnimePlayerSource source, bool automatic});
typedef _Route = (String, String);

extension on AnimePlayerSource {
  _Route get route => (sourceId, roadKey);
}

void _log(String action, Object error, StackTrace stack) =>
    campusLog('[AnimePlayer] action=$action errorType=${error.runtimeType}\n$stack');

/// 单独打开时也复用同一换源面板。只有按「重新检测」才向其他番源发起查询。
Future<({AnimePlayerSource source, bool automatic})?> showAnimeSwitchSourceSheet(
  BuildContext context, {
  required List<AnimePlayerSource> sources,
  required AnimePlayerSource current,
  required String episodeId,
  required AnimeWorkspacePort workspace,
  Stream<AnimePlayerSourceBatch> Function()? loadSources,
}) {
  final episode = current.episodes.where((item) => item.episodeId == episodeId).singleOrNull;
  if (episode == null) return Future.value();
  return showAnimePlayerSheet<_Choice>(
    context: context,
    builder: (context) => CampusSheetPanel(
      initialMaxFraction: .88,
      child: AnimePlayerSourcesPanel(
        current: current,
        episode: episode,
        sources: sources,
        workspace: workspace,
        loadSources: loadSources,
        onSwitch: (source, {automatic = false}) async {
          Navigator.pop<_Choice>(context, (source: source, automatic: automatic));
          return true;
        },
      ),
    ),
  );
}

/// 竖屏分栏与全屏抽屉共用。播放页持有交接任务与租约，关闭面板只取消检测。
class AnimePlayerSourcesPanel extends StatefulWidget {
  const AnimePlayerSourcesPanel({
    super.key,
    required this.current,
    required this.episode,
    required this.sources,
    required this.workspace,
    required this.onSwitch,
    this.loadSources,
    this.retrySource,
    this.port,
    this.extensions,
    this.onInvalidate,
    this.onDiscovered,
    this.switching,
    this.onCancel,
    this.incognito = false,
    this.busy = false,
  });

  final AnimePlayerSource current;
  final AnimeEpisode episode;
  final List<AnimePlayerSource> sources;
  final AnimeWorkspacePort workspace;
  final Stream<AnimePlayerSourceBatch> Function()? loadSources;
  final Stream<AnimePlayerSourceBatch> Function(String id)? retrySource;
  final AnimeSourcePort? port;
  final AnimeExtensionsPort? extensions;
  final ValueChanged<String>? onInvalidate;
  final ValueChanged<List<AnimePlayerSource>>? onDiscovered;
  final Future<bool> Function(AnimePlayerSource source, {bool automatic}) onSwitch;
  final AnimePlayerSource? switching;
  final VoidCallback? onCancel;
  final bool incognito, busy;

  @override
  State<AnimePlayerSourcesPanel> createState() => _SourcesPanelState();
}

class _Option {
  _Option(this.source, this.durationMs);
  final AnimePlayerSource source;
  final int durationMs;
  ({EndpointGroupSnapshot group, EndpointCandidateSnapshot candidate, AnimeRouteHealth health})? probe;
  bool failed = false;

  bool get authorized => source.isAuthorized?.call() != false;
  DateTime? get expiresAt => (probe?.candidate.probedAt ?? source.probedAt)?.add(EndpointCandidateSnapshot.ttl);
  bool get _stale => expiresAt?.isAfter(DateTime.now()) == false;
  AnimeRouteHealth? get health {
    if (!authorized) return AnimeRouteHealth.restricted;
    if (failed) return AnimeRouteHealth.unavailable;
    if (_stale || probe?.candidate.status == EndpointHealthStatus.unknown) return null;
    return probe?.health ?? source.health;
  }

  int? get rttMs {
    if (_stale) return null;
    if (probe case final result?) return result.candidate.rttMs;
    return source.health == null || source.health == AnimeRouteHealth.ok ? source.rttMs : null;
  }
}

typedef _Report = ({String id, String name, AnimeSourceStatus? status, DateTime? retryAt});

class _SourcesPanelState extends State<AnimePlayerSourcesPanel> with WidgetsBindingObserver {
  // 只按首次出现的顺序展示。每个番源保留最近一轮命中的线路或未命中原因。
  final _groups = <String, Map<_Route, _Option>>{};
  final _reports = <String, _Report>{};
  final _canProbe = <String, bool>{};
  final _stats = <_Route, AnimeRouteStat>{};
  final _reads = <String, Object>{};
  final _seen = <String>{};
  final _probes = <String, Completer<void>>{};
  Completer<void>? _verification;
  String? _verifying, _verified;
  StreamSubscription<AnimePlayerSourceBatch>? _search;
  Timer? _timeout, _expiry;
  DateTime? _expiryAt;
  String? _message;
  AnimePlayerSource? _pending;
  bool _cancelled = false;
  int _catalogGeneration = 0;
  bool get _busy => widget.busy || _pending != null || widget.switching != null || _verification != null;
  bool get _foreground => mounted && WidgetsBinding.instance.lifecycleState == AppLifecycleState.resumed;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _initial();
  }

  void _initial() {
    _append([widget.current, ...widget.sources, ?widget.switching]);
    final extensions = widget.extensions;
    if (extensions != null && widget.loadSources != null) unawaited(_readInstalled(extensions));
  }

  // 清单来自本机。只为确实有匹配线路的番源读统计，未检测项不逐源发请求。
  Future<void> _readInstalled(AnimeExtensionsPort extensions) async {
    final generation = ++_catalogGeneration;
    try {
      final installed = await extensions.installedSources();
      if (!mounted || generation != _catalogGeneration) return;
      setState(() {
        final ordered = <String, Map<_Route, _Option>>{};
        for (final item in installed) {
          if (!item.enabled || !item.canEnable) continue;
          final id = item.id;
          _canProbe[id] = item.canProbe;
          ordered[id] = _groups[id] ?? {};
          if (ordered[id]!.isEmpty) _reports[id] ??= (id: id, name: item.name, status: null, retryAt: null);
        }
        ordered.addAll(_groups);
        _groups
          ..clear()
          ..addAll(ordered);
      });
    } catch (error, stack) {
      _log('installed_sources', error, stack);
      if (mounted && generation == _catalogGeneration) setState(() => _message = '读取本机番源失败');
    }
  }

  @override
  void didUpdateWidget(AnimePlayerSourcesPanel oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.episode.episodeId != oldWidget.episode.episodeId ||
        widget.episode.seasonId != oldWidget.episode.seasonId ||
        widget.episode.subjectId != oldWidget.episode.subjectId ||
        widget.workspace != oldWidget.workspace ||
        widget.port != oldWidget.port ||
        widget.extensions != oldWidget.extensions ||
        widget.incognito != oldWidget.incognito) {
      _stop();
      _catalogGeneration++;
      _canProbe.clear();
      _pending = null;
      _message = null;
      _reports.clear();
      _groups.clear();
      _seen.clear();
      _reads.clear();
      _stats.clear();
      _initial();
    } else if (widget.current != oldWidget.current || widget.switching != oldWidget.switching) {
      final current = widget.current;
      if (current != oldWidget.current) {
        final option = _groups[current.sourceId]?[current.route];
        if (option?.source == current) {
          option!.failed = false;
        } else {
          _append([current], replace: true);
        }
        if (!_reads.containsKey(current.sourceId)) unawaited(_readStats(current.sourceId));
      }
      if (widget.switching case final source?) _append([source]);
    }
  }

  // 只交回本集的精确匹配。集名、集号和下标都不代表同一集。
  void _append(List<AnimePlayerSource> sources, {bool replace = false}) {
    final episode = widget.episode;
    for (final source in sources) {
      final id = source.sourceId;
      if (!replace && _groups[id]?.containsKey(source.route) == true) continue;
      if (source.route == widget.current.route && source != widget.current) continue;
      final match = source == widget.current
          ? episode
          : source.episodes
                .where(
                  (item) =>
                      item.subjectId == episode.subjectId &&
                      item.seasonId == episode.seasonId &&
                      item.episodeId == episode.episodeId,
                )
                .singleOrNull;
      if (match == null) continue;
      if (!_groups.containsKey(id) || _reports.containsKey(id)) unawaited(_readStats(id));
      final option = _Option(source, match.durationMs);
      (_groups[id] ??= {})[source.route] = option;
      _trackExpiry(option);
      _reports.remove(id);
    }
  }

  // 胶囊自行更新颜色，面板还要在读数过期时重新评估「推荐」与「自动择优」。
  void _trackExpiry(_Option option) {
    final at = option.expiresAt;
    if (at == null || _expiryAt?.isAfter(at) == false) return;
    final delay = at.difference(DateTime.now());
    if (delay <= Duration.zero) return;
    _expiry?.cancel();
    _expiryAt = at;
    _expiry = Timer(delay, () {
      setState(() => _expiryAt = null);
      for (final group in _groups.values) {
        group.values.forEach(_trackExpiry);
      }
    });
  }

  Future<void> _readStats(String id) async {
    if (widget.incognito) return;
    final ticket = _reads[id] = Object();
    try {
      final stats = await widget.workspace.listRouteStats(id);
      if (!mounted || _reads[id] != ticket) return;
      for (final stat in stats) {
        if (stat.sourceId == id) _stats[(id, stat.roadKey)] = stat;
      }
    } catch (error, stack) {
      _log('route_stats', error, stack);
    } finally {
      if (mounted && _reads[id] == ticket) setState(() => _reads.remove(id));
    }
  }

  Future<void> _verify(String id, AnimeSourceChallengePort port) async {
    if (!_foreground || _busy || _search != null || _probes.isNotEmpty) return;
    final pending = _verification = Completer<void>();
    setState(() => _verifying = id);
    try {
      final done = await port.verifySource(id, cancel: pending.future);
      if (done && mounted && !pending.isCompleted) _verified = id;
    } catch (error, stack) {
      if (pending.isCompleted) return;
      _log('verify_source', error, stack);
      if (mounted) showCampusToast(context, '验证未完成，请重试');
    } finally {
      if (mounted && _verification == pending) {
        _verification = null;
        setState(() => _verifying = null);
        if (_foreground && _verified == id) _detect(id);
      }
    }
  }

  void _detect([String? retry]) {
    final load = widget.loadSources;
    if (load == null || !_foreground || _search != null || _busy) return;
    _seen.clear();
    _verified = null;
    _message = null;
    try {
      final batches = retry == null ? load() : widget.retrySource!(retry);
      _search = batches.listen(
        (batch) {
          _resetTimeout();
          final id = batch.hit.sourceId;
          final group = _groups[id];
          // 再检测时失效路由不能再次被选中。不同批次中相同线路只保留一条。
          if (_seen.add(id)) {
            group?.removeWhere((key, _) => key != widget.current.route);
            widget.onInvalidate?.call(id);
          }
          final status = batch.hit.value?.captchaDetected == true ? AnimeSourceStatus.needVerify : batch.hit.status;
          if (status == AnimeSourceStatus.ok) _append(batch.sources, replace: true);
          if (_groups[id]?.isNotEmpty != true) {
            _groups[id] ??= {};
            _reports[id] = (id: id, name: batch.name, status: status, retryAt: batch.hit.retryAt);
          }
          setState(() {});
          if (status == AnimeSourceStatus.ok && _groups[id]!.isNotEmpty && batch.sources.isNotEmpty) {
            widget.onDiscovered?.call(batch.sources);
          }
        },
        onError: (Object error, StackTrace stack) => setState(() => _failed(error, stack)),
        onDone: () => setState(() {
          _timeout?.cancel();
          _search = null;
          if (_seen.isEmpty) _message ??= '没有搜到其他番源';
        }),
      );
      _resetTimeout();
    } catch (error, stack) {
      _failed(error, stack);
    }
    setState(() {});
  }

  // 路由器限制每站耗时。另防宿主在准备清单时一直不返回。
  void _resetTimeout() {
    _timeout?.cancel();
    _timeout = Timer(const Duration(minutes: 1), () {
      _stop();
      setState(() => _failed(TimeoutException('番源检测超时'), StackTrace.current));
    });
  }

  void _failed(Object error, StackTrace stack) {
    _log('search_sources', error, stack);
    _message = switch (error) {
      AnimeCatalogFailure(code: AnimeGatewayError.denied) => '仅本机模式或联网权限受限',
      TimeoutException() || AnimeCatalogFailure(code: AnimeGatewayError.timeout) => '检测超时，已保留现有番源',
      _ => '查找其他番源失败',
    };
  }

  Future<void> _probe(_Option option) async {
    final port = widget.port;
    if (!_foreground || port == null || _busy || _search != null || !option.authorized) return;
    final id = option.source.sourceId;
    final probing = _probes.remove(id);
    if (probing != null) {
      probing.complete();
      setState(() {});
      return;
    }
    final cancel = Completer<void>();
    final current = AnimePlayerOverlays.capture(context);
    setState(() => _probes[id] = cancel);
    try {
      final routes = await port.probeSource(id, cancel: cancel.future);
      if (cancel.isCompleted || !_foreground || !current() || !option.authorized) return;
      final group = animeSourceSnapshot(id, routes, DateTime.now().toUtc());
      var matched = false;
      for (final entry in _groups[id]!.values) {
        if (!entry.authorized) continue;
        final source = entry.source;
        final route = animePlayerMeasurement(
          routes,
          roadName: source.roadName,
          probeRouteId: source.probeRouteId,
          multiSite: source.multiSite,
        );
        if (route == null) continue;
        final candidate = group.candidates.singleWhere((item) => item.candidateId == route.id);
        matched = true;
        entry.probe = (group: group, candidate: candidate, health: route.health);
        _trackExpiry(entry);
      }
      if (!matched && mounted) showCampusToast(context, '没有匹配的测速线路');
    } catch (error, stack) {
      if (cancel.isCompleted) return;
      _log('probe', error, stack);
      if (mounted) showCampusToast(context, '测速失败');
    } finally {
      if (mounted && _probes[id] == cancel) setState(() => _probes.remove(id));
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed && _verified != null) _detect(_verified);
    if (state != AppLifecycleState.resumed && (_search != null || _probes.isNotEmpty)) _cancelSearch();
  }

  void _cancelSearch() {
    _stop();
    setState(() => _message = '已停止查找');
  }

  void _stop() {
    _timeout?.cancel();
    final search = _search;
    _search = null;
    unawaited(search?.cancel().catchError((Object error, StackTrace stack) => _log('cancel_sources', error, stack)));
    for (final cancel in _probes.values) {
      cancel.complete();
    }
    _probes.clear();
    _verification?.complete();
    _verification = null;
    _verified = _verifying = null;
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _expiry?.cancel();
    _stop();
    super.dispose();
  }

  Future<void> _select(_Option option, {bool automatic = false}) async {
    if (_busy || !_foreground || !option.authorized || ModalRoute.isCurrentOf(context) != true) return;
    final source = option.source;
    // [人工决策-2026-12-24 17:20:00] 允许直接切换，验证只在用户打开验证窗口后进行。
    _stop();
    setState(() {
      _pending = source;
      _cancelled = false;
      _message = null;
    });
    var success = false;
    try {
      success = await widget.onSwitch(source, automatic: automatic);
    } catch (error, stack) {
      _log('switch_source', error, stack);
    } finally {
      if (mounted && _pending == source) {
        setState(() {
          _pending = null;
          if (!_cancelled) option.failed = !success;
        });
      }
    }
  }

  // 自动择优沿用工作区的综合分。无综合分时依次参考成功率、首帧、延迟和原有排序。
  // 推荐徽标要求有三次以上实播样本，单次低延迟不能代替成功播放。
  _Option? _best(Iterable<_Option> options, {bool recommendation = false}) {
    _Option? best;
    for (final option in options) {
      final stat = _stats[option.source.route];
      if (option.health != null && option.health != AnimeRouteHealth.ok) continue;
      if (recommendation) {
        if (option.health != AnimeRouteHealth.ok ||
            stat == null ||
            stat.successes < 1 ||
            stat.successes + stat.failures < 3) {
          continue;
        }
      } else if (option.health == null &&
          option.rttMs == null &&
          option.source.score == null &&
          (stat?.successes ?? 0) <= 0) {
        continue;
      }
      if (best == null || _better(option, best)) best = option;
    }
    return best;
  }

  bool _better(_Option a, _Option b) {
    if (a.health != b.health) return a.health == AnimeRouteHealth.ok;
    if (a.source.score != b.source.score) return (a.source.score ?? -1) > (b.source.score ?? -1);

    double successRate(AnimeRouteStat? stat) {
      final total = (stat?.successes ?? 0) + (stat?.failures ?? 0);
      return total == 0 ? 0.5 : stat!.successes / total;
    }

    final left = _stats[a.source.route], right = _stats[b.source.route];
    final rate = successRate(left).compareTo(successRate(right));
    if (rate != 0) return rate > 0;
    final first = left?.firstFrameMs ?? 0, second = right?.firstFrameMs ?? 0;
    if (first != second) return first > 0 && (second <= 0 || first < second);
    if (a.rttMs != b.rttMs) return (a.rttMs ?? double.infinity) < (b.rttMs ?? double.infinity);
    return (a.source.rank ?? double.infinity) < (b.source.rank ?? double.infinity);
  }

  Widget _header(_Option? best, bool hasChoices) {
    final searching = _search != null;
    return Wrap(
      spacing: CampusGap.small,
      runSpacing: CampusGap.tight,
      alignment: WrapAlignment.spaceBetween,
      crossAxisAlignment: WrapCrossAlignment.center,
      children: [
        Text('其他番源', style: Theme.of(context).textTheme.titleMedium),
        if (searching)
          FilledButton.tonalIcon(
            icon: const CampusProgressRing(size: 25, child: CampusIcon(CampusIcons.stop, size: 16)),
            label: const Text('停止查找'),
            onPressed: _cancelSearch,
          )
        else ...[
          if (widget.loadSources != null)
            FilledButton.tonalIcon(
              icon: const CampusIcon(CampusIcons.sync),
              label: const Text('重新检测'),
              onPressed: _busy || _probes.isNotEmpty ? null : _detect,
            ),
          if (hasChoices)
            if (_reads.isNotEmpty)
              const CampusLoading(label: '读取线路记录', inline: true)
            else
              FilledButton.tonalIcon(
                icon: const CampusIcon(CampusIcons.speed),
                label: const Text('自动择优'),
                onPressed: _busy || best == null ? null : () => _select(best, automatic: true),
              ),
        ],
      ],
    );
  }

  Widget _report(_Report row) {
    final number = widget.episode.episodeNumber;
    final missing = number > 0 ? '没有第 ${number == number.truncate() ? number.toInt() : number} 集' : '没有这一集';
    return CampusSurface(
      padding: const EdgeInsets.all(CampusGap.medium),
      child: Wrap(
        alignment: WrapAlignment.spaceBetween,
        spacing: CampusGap.small,
        runSpacing: CampusGap.tight,
        crossAxisAlignment: WrapCrossAlignment.center,
        children: [
          Text(row.name, style: Theme.of(context).textTheme.titleMedium),
          switch (row.status) {
            null => Text(_search == null ? '未检测' : '检测中'),
            AnimeSourceStatus.ok || AnimeSourceStatus.noMatch => Text(missing),
            final status => AnimeSourceStateBadge(state: status),
          },
          if (row.retryAt case final retry?) Text('${formatCampusClock(retry, seconds: true)} 后重试'),
          if (row.status == AnimeSourceStatus.needVerify && widget.retrySource != null)
            if (widget.port case final AnimeSourceChallengePort port)
              FilledButton.tonalIcon(
                icon: _verifying == row.id ? const CampusLoader(size: 18) : const CampusIcon(CampusIcons.web),
                label: Text(_verifying == row.id ? '验证中' : '去验证'),
                onPressed: _busy || _search != null || _probes.isNotEmpty ? null : () => _verify(row.id, port),
              ),
        ],
      ),
    );
  }

  Widget _row(_Option option, {bool selected = false, bool recommended = false}) {
    final source = option.source;
    final switching = !selected && (widget.switching ?? _pending)?.route == source.route;
    final restricted = option.health == AnimeRouteHealth.restricted;
    final canSelect = !selected && !_busy && !restricted;
    final stat = _stats[source.route];
    final difference = cinemaCutDiffers(
      Duration(milliseconds: widget.episode.durationMs),
      Duration(milliseconds: option.durationMs),
    );
    final palette = CampusPalette.of(context);
    final theme = Theme.of(context).textTheme;
    final labels = {source.roadName, source.ruleName}..removeAll(['', source.name]);
    final measuring = _probes.containsKey(source.sourceId);
    final secondary = (theme.bodyMedium ?? DefaultTextStyle.of(context).style).copyWith(
      color: palette.onSurfaceVariant,
      fontFeatures: const [FontFeature.tabularFigures()],
    );
    return Semantics(
      selected: selected,
      child: CampusSurface(
        selected: selected,
        padding: const EdgeInsets.all(CampusGap.medium),
        onTap: canSelect ? () => _select(option) : null,
        child: Column(
          spacing: CampusGap.tight,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              spacing: CampusGap.small,
              children: [
                CampusIcon(selected ? CampusIcons.check : CampusIcons.swapDevice),
                Expanded(child: Text(source.name, style: theme.titleMedium)),
                if (selected)
                  const Text('当前')
                else if (!restricted && !switching)
                  Text(
                    switch (option.health) {
                      AnimeRouteHealth.needVerify => '验证',
                      AnimeRouteHealth.timeout || AnimeRouteHealth.unavailable => '重试',
                      _ => '切换',
                    },
                    style: theme.bodyMedium?.copyWith(color: canSelect ? palette.accentText : palette.onSurfaceVariant),
                  ),
                if (widget.port != null && !restricted && _canProbe[source.sourceId] != false)
                  IconButton(
                    tooltip: measuring ? '停止测速' : '测速',
                    onPressed: _busy || _search != null ? null : () => _probe(option),
                    icon: measuring
                        ? const CampusProgressRing(size: 24, child: CampusIcon(CampusIcons.stop, size: 16))
                        : const CampusIcon(CampusIcons.speed),
                  ),
              ],
            ),
            if (labels.isNotEmpty) DotSeparatedText(labels.join(' · '), style: secondary),
            DefaultTextStyle(
              style: secondary,
              child: Wrap(
                spacing: CampusGap.small,
                runSpacing: CampusGap.tight,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [
                  if (recommended) const Text('推荐'),
                  if (option.probe case final probe? when option.authorized) ...[
                    AnimeSourceHealthPill(
                      service: null,
                      sourceName: source.name,
                      group: probe.group,
                      candidate: probe.candidate,
                    ),
                    if (option.failed) const AnimeSourceStateBadge(state: AnimeSourceStatus.failed),
                  ] else if (option.health case final health?)
                    AnimeSourceStateBadge.health(health)
                  else if (source.rttMs == null)
                    Text(switch (stat) {
                      AnimeRouteStat(successes: > 0) => '曾播成功',
                      AnimeRouteStat(failures: > 0) => '曾播失败',
                      _ => '未测速',
                    }),
                  if (source.rttMs case final ms? when option.probe == null && option.authorized &&
                      (source.health == null || source.health == AnimeRouteHealth.ok)) Text('上次 $ms ms'),
                  if (stat?.firstFrameMs case final ms? when ms > 0) Text('首帧 $ms ms'),
                  if (stat != null) ...[Text('成功 ${stat.successes} 次'), Text('失败 ${stat.failures} 次')],
                  if (difference case final delta? when !selected)
                    Text(
                      '比当前${delta.isNegative ? '短' : '长'} ${delta.abs().inMinutes} 分钟',
                      style: theme.bodyMedium?.copyWith(color: palette.attentionText),
                    ),
                ],
              ),
            ),
            if (switching)
              Wrap(
                spacing: CampusGap.medium,
                runSpacing: CampusGap.tight,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [
                  const Text('正在切换'),
                  if (widget.onCancel != null)
                    TextButton.icon(
                      icon: const CampusIcon(CampusIcons.stop),
                      label: const Text('取消'),
                      onPressed: _cancelled
                          ? null
                          : () {
                              setState(() => _cancelled = true);
                              widget.onCancel!();
                            },
                    ),
                ],
              ),
          ],
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final current = widget.current;
    final other = <Object>[];
    for (final group in _groups.entries) {
      if (_reports[group.key] case final report?) other.add(report);
      for (final entry in group.value.entries) {
        if (entry.key != current.route) other.add(entry.value);
      }
    }
    final alternatives = other.whereType<_Option>();
    final canRank = _search == null && _reads.isEmpty && !_busy;
    final recommended = canRank ? _best(alternatives, recommendation: true) : null;
    final empty = other.isEmpty && _search == null && (widget.loadSources == null || _seen.isNotEmpty);
    return AnimeContent(
      width: AnimeWidth.list,
      child: ListView.separated(
        padding: const EdgeInsets.all(CampusGap.large),
        itemCount: 2 + other.length + (_message != null || empty ? 1 : 0),
        separatorBuilder: (_, _) => const SizedBox(height: CampusGap.medium),
        itemBuilder: (context, index) {
          if (index == 0) return _row(_groups[current.sourceId]![current.route]!, selected: true);
          if (index == 1) return _header(canRank ? _best(alternatives) : null, alternatives.isNotEmpty);
          if (index - 2 == other.length) return Text(_message ?? '没有其他线路提供本集');
          final row = other[index - 2];
          if (row is _Report) return _report(row);
          return _row(row as _Option, recommended: row == recommended);
        },
      ),
    );
  }
}
