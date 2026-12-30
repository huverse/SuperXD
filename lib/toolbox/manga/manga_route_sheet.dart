import 'dart:async';

import 'package:flutter/material.dart';

import 'package:superxd/domain/campus_log.dart';
import 'package:superxd/domain/display_orientation.dart';
import 'package:superxd/domain/endpoint_route.dart';
import 'package:superxd/domain/manga_models.dart';
import 'package:superxd/domain/manga_plugin_models.dart';
import 'package:superxd/domain/manga_remote_models.dart';
import 'package:superxd/domain/manga_route_probe.dart';
import 'package:superxd/theme/campus_glass_controls.dart';
import 'package:superxd/theme/campus_icons.dart';
import 'package:superxd/theme/campus_loading.dart';
import 'package:superxd/theme/campus_transitions.dart';
import 'package:superxd/toolbox/endpoint_route_sheet.dart';
import 'package:superxd/toolbox/manga/manga_service.dart';
import 'package:superxd/toolbox/manga/manga_ui.dart';

bool mangaRouteForeground(MangaService service) =>
    WidgetsBinding.instance.lifecycleState == AppLifecycleState.resumed &&
    (!service.mangaPinEnabled || service.mangaUnlocked);

Future<void> showMangaRouteSheet(
  BuildContext context,
  MangaService service,
  String instanceId,
  String sourceName, {
  MangaPluginSourceDef? source,
  MangaRemoteServerSummary? server,
  EndpointCandidateSnapshot? initial,
  EndpointRouteKey? initialKey,
  VoidCallback? onEdit,
  VoidCallback? onVerify,
  VoidCallback? onRouteChanged,
  ValueChanged<MangaPluginRouteKind>? onGroupChanged,
  ValueChanged<MangaSourceRouteProbeReport?>? onSwitchReport,
  DisplayOrientationPort? display,
}) => showCampusSheet<void>(
  context: context,
  builder: (_) => MangaRouteSheet(
    service: service, instanceId: instanceId, sourceName: sourceName, server: server,
    source: source, onRouteChanged: onRouteChanged, display: display, initial: initial,
    onEdit: onEdit, onVerify: onVerify, initialKey: initialKey,
    onGroupChanged: onGroupChanged, onSwitchReport: onSwitchReport,
  ),
);

String _switchedLabel(String label, int? latency) =>
    latency == null ? '已切至 $label' : '已切至 $label（${latency}ms）';

MangaPluginRouteKind _impact(Iterable<MangaPluginRouteGroupDef> groups) {
  var impact = MangaPluginRouteKind.reader;
  for (final group in groups) {
    if (group.isCover) {
      impact = MangaPluginRouteKind.image;
    } else if (group.kind != MangaPluginRouteKind.reader && group.kind != MangaPluginRouteKind.image) {
      return group.kind;
    }
  }
  return impact;
}

/// 无共享线路端口的工作区才用回调。有端口时只处理已提交选线事件，防止重读两次。
void _changed(MangaService service, VoidCallback? callback, ValueChanged<MangaPluginRouteKind>? group,
    Iterable<MangaPluginRouteGroupDef> changed) {
  if (service.workspace case EndpointRouteProvider provider when provider.endpointRoutes != null) return;
  if (group != null) {
    group(_impact(changed));
  } else {
    callback?.call();
  }
}

void showMangaRouteSwitchToast(
  BuildContext context,
  MangaService service,
  MangaSourceRouteProbeReport report, {
  VoidCallback? onRouteChanged,
  ValueChanged<MangaPluginRouteKind>? onGroupChanged,
  ValueChanged<MangaSourceRouteProbeReport?>? onSwitchReport,
}) {
  final changed = report.groups.where((g) => g.switchedToValue != null).toList();
  if (!report.autoSwitched || changed.isEmpty || !context.mounted || !mangaRouteForeground(service)) return;
  service.setNeedsVerification(report.instanceId, false);
  final first = changed.first;
  final result = first.results.where((r) => r.optionValue == first.switchedToValue).firstOrNull;
  final label = _switchedLabel(result?.optionLabel ?? first.switchedToValue!, result?.rttMs);
  final lock = service.lockRevision;
  showCampusToast(
    context, changed.length == 1 ? label : '$label 等 ${changed.length} 组',
    action: '切回',
    onAction: () async {
      if (!context.mounted || !mangaRouteForeground(service) || service.lockRevision != lock) return;
      await revertMangaRoutes(context, service, report, onRouteChanged: onRouteChanged,
          onGroupChanged: onGroupChanged, onSwitchReport: onSwitchReport);
    },
  );
}

Future<void> revertMangaRoutes(
  BuildContext context,
  MangaService service,
  MangaSourceRouteProbeReport report, {
  VoidCallback? onRouteChanged,
  ValueChanged<MangaPluginRouteKind>? onGroupChanged,
  ValueChanged<MangaSourceRouteProbeReport?>? onSwitchReport,
}) async {
  if (!context.mounted || !mangaRouteForeground(service)) return;
  final lock = service.lockRevision;
  hideCampusToast();
  try {
    await service.workspace.revertSourceRoutes(report);
    if (!context.mounted || !mangaRouteForeground(service) || service.lockRevision != lock) return;
    service.setNeedsVerification(report.instanceId, false);
    onSwitchReport?.call(null);
    _changed(service, onRouteChanged, onGroupChanged,
        report.groups.where((g) => g.switchedToValue != null).map((g) => g.group));
    showCampusToast(context, '已切回原线路');
  } catch (error, stack) {
    if (context.mounted && mangaRouteForeground(service) && service.lockRevision == lock) {
      showMangaError(context, error, stack, message: mangaRemoteError(error, '切回失败'));
    }
  }
}

// 未注入 Hub 的工作区沿用本轮体检或本次测速报告，不另建持久健康缓存。
EndpointCandidateSnapshot mangaHealthSnapshot(MangaRouteHealth health, {
  DateTime? checkedAt, int? rttMs, String id = 'entry', String label = '', String host = '',
  MangaRouteProbeResult? result,
}) => EndpointCandidateSnapshot(
  candidateId: id, label: label, host: host, rttMs: result?.rttMs ?? rttMs,
  status: switch (health) {
    MangaRouteHealth.available => EndpointHealthStatus.available,
    MangaRouteHealth.challengeRequired => EndpointHealthStatus.challengeRequired,
    MangaRouteHealth.rateLimited => EndpointHealthStatus.rateLimited,
    MangaRouteHealth.timeout => EndpointHealthStatus.timeout,
    MangaRouteHealth.unavailable => EndpointHealthStatus.unreachable,
    MangaRouteHealth.unprobed || MangaRouteHealth.unfinished => EndpointHealthStatus.unknown,
    MangaRouteHealth.blocked => EndpointHealthStatus.blocked,
  },
  failureClass: health == MangaRouteHealth.unfinished ? EndpointFailureClass.localQueueExhausted :
      result?.failureClass ?? EndpointFailureClass.none,
  probedAt: result?.checkedAt ?? checkedAt, statusCode: result?.statusCode,
  evidence: result?.evidence ?? EndpointEvidenceLevel.none, isRecommended: result?.isRecommended == true,
);

class MangaRouteSheet extends StatefulWidget {
  const MangaRouteSheet({
    super.key, required this.service, required this.instanceId, required this.sourceName,
    this.source, this.server, this.initial, this.initialKey, this.onEdit, this.onVerify,
    this.onRouteChanged, this.onGroupChanged, this.onSwitchReport, this.display,
  });

  final MangaService service;
  final String instanceId, sourceName;
  final MangaPluginSourceDef? source;
  final MangaRemoteServerSummary? server;
  final EndpointCandidateSnapshot? initial;
  final EndpointRouteKey? initialKey;
  final VoidCallback? onEdit, onVerify, onRouteChanged;
  final ValueChanged<MangaPluginRouteKind>? onGroupChanged;
  final ValueChanged<MangaSourceRouteProbeReport?>? onSwitchReport;
  final DisplayOrientationPort? display;

  @override
  State<MangaRouteSheet> createState() => _MangaRouteSheetState();
}

typedef _Candidate = (String, String);

class _MangaRouteSheetState extends State<MangaRouteSheet> with MangaCoverRelayObserver<MangaRouteSheet> {
  @override
  MangaService get relayService => _service;

  MangaSourceRoutes? _routes;
  String? _error;
  bool _auto = false, _loaded = false;
  final _values = <String, String>{};
  final _results = <_Candidate, MangaRouteProbeResult>{};
  final _probes = <_Candidate?, Completer<void>>{};
  DateTime? _started;
  StreamSubscription<void>? _changes;
  late EndpointCandidateSnapshot? _initial = widget.initial;
  Object? _saving;
  late final _service = widget.service;
  int? _savingLock;
  late final _port = switch (_service.workspace) {MangaEndpointPort port => port, _ => null};
  String get _id => widget.instanceId;
  bool get _foreground => mounted && ModalRoute.isCurrentOf(context) == true &&
      (_savingLock == null || _service.lockRevision == _savingLock) && mangaRouteForeground(_service);

  @override
  void initState() {
    super.initState();
    _service.lockChanges.addListener(_cancel);
    _changes = _port?.endpointRoutes?.changes.listen((_) {
      if (mounted) setState(() {});
    });
    unawaited(_load());
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (ModalRoute.isCurrentOf(context) == false) _cancel();
  }

  void _cancel() {
    for (final stop in _probes.values) {
      if (!stop.isCompleted) stop.complete();
    }
  }

  @override
  void dispose() {
    _service.lockChanges.removeListener(_cancel);
    unawaited(_changes?.cancel());
    _cancel();
    super.dispose();
  }

  Future<void> _load() async {
    if (_error != null) setState(() => _error = null);
    final workspace = _service.workspace;
    beginRelayEligibilityRead();
    try {
      if (_port?.routeSnapshots(_id).isEmpty == true) await _port!.prepareRouteSnapshots(_id);
      final routes = widget.server == null && (widget.source != null || _id.startsWith('js_'))
          ? await workspace.sourceRoutes(_id) : null;
      final settings = await _service.readCoverSettings();
      if (!mounted) return;
      setState(() {
        _routes = routes;
        _values..clear()..addAll(routes?.values ?? const {});
        _auto = settings.autoSwitchFastestRoute;
        _loaded = true;
      });
    } catch (error, stack) {
      campusLog('[Manga] action=loadRoutes errorType=${error.runtimeType}\n$stack');
      if (mounted) setState(() => _error = mangaRemoteError(error, '无法读取图源线路'));
    }
  }

  Future<void> _probe([_Candidate? key]) async {
    if (!_foreground || _saving != null || _probes.containsKey(key) || _probes.containsKey(null) ||
        key == null && _probes.isNotEmpty) {
      return;
    }
    hideCampusToast();
    final stop = Completer<void>();
    setState(() {
      if (key == null) _started = DateTime.now().toUtc();
      _probes[key] = stop;
    });
    try {
      final routes = _routes?.groups ?? const <MangaPluginRouteGroupDef>[];
      if (key != null || !routes.any((g) => g.options.any((o) => o.probeUri != null))) {
        await _port!.probeRouteCandidate(_id, key?.$1 ?? mangaEntryGroup(routes), key?.$2 ?? 'entry', cancel: stop.future);
        return;
      }
      final report = await _service.workspace.probeSourceRoutes(_id, cancel: stop.future);
      if (!mounted || !_foreground || stop.isCompleted) return;
      if (_port == null) {
        for (final group in report.groups) {
          _values[group.group.prefId] = group.switchedToValue ?? group.currentValue;
          for (final result in group.results) {
            _results[(group.group.prefId, result.optionValue)] = result;
          }
        }
      }
      if (!report.autoSwitched) return;
      widget.onSwitchReport?.call(report);
      _changed(_service, widget.onRouteChanged, widget.onGroupChanged,
          report.groups.where((g) => g.switchedToValue != null).map((g) => g.group));
      final notify = widget.onSwitchReport;
      showMangaRouteSwitchToast(Navigator.of(context).context, _service, report,
        onRouteChanged: widget.onRouteChanged, onGroupChanged: widget.onGroupChanged, onSwitchReport: (value) {
          notify?.call(value);
          if (mounted && _port == null) unawaited(_load());
        });
    } catch (error, stack) {
      if (stop.isCompleted || error is MangaRemoteException && error.code == MangaErrorCode.cancelled) return;
      if (mounted && _foreground) showMangaError(context, error, stack, message: mangaRemoteError(error, '测速失败'));
    } finally {
      if (mounted) setState(() => _probes.remove(key));
    }
  }

  Future<void> _save(Object key, Future<void> Function() action) async {
    if (_saving != null || !_foreground) return;
    _cancel();
    if (key != 'auto') hideCampusToast();
    _savingLock = _service.lockRevision;
    setState(() => _saving = key);
    try {
      await action();
    } catch (error, stack) {
      if (mounted && _foreground) showMangaError(context, error, stack, message: mangaRemoteError(error, '无法保存图源设置'));
    } finally {
      _savingLock = null;
      if (mounted) setState(() => _saving = null);
    }
  }

  Future<void> _toggle(bool value) => _save('auto', () async {
    final settings = await _service.workspace.moduleSettings();
    if (!_foreground) return;
    await _service.saveModuleSettings(settings.copyWith(autoSwitchFastestRoute: value));
    if (_foreground) setState(() => _auto = value);
  });

  Future<void> _select(String id, String value) => _save((id, value), () async {
    final routes = _routes!;
    final field = routes.source.preferences.firstWhere((field) => field.id == id);
    final group = _groups.firstWhere((g) => g.groupId == id);
    final item = group.candidates.firstWhere((c) => c.candidateId == value);
    await _service.workspace.saveSourcePreferences(_id, {id: value}, expectedVersion: routes.version);
    if (!mounted || !_foreground) return;
    _values[id] = value;
    _initial = null;
    showCampusToast(context, _switchedLabel(field.labelOf(value),
        item.status == EndpointHealthStatus.available ? item.rttMs : null));
    _service.setNeedsVerification(_id, false);
    widget.onSwitchReport?.call(null);
    _changed(_service, widget.onRouteChanged, widget.onGroupChanged, routes.groups.where((g) => g.prefId == id));
  });

  Future<void> _reset() => _save('reset', () async {
    final routes = _routes!;
    await _port!.resetSourceRoutes(_id, expectedVersion: routes.version);
    if (!mounted || !_foreground) return;
    widget.onSwitchReport?.call(null);
    _changed(_service, widget.onRouteChanged, widget.onGroupChanged, routes.groups);
    showCampusToast(context, '已恢复自动选择');
  });

  Future<void> _more(List<MangaPluginPreferenceDef> fields) => _save('more', () async {
    final workspace = widget.service.workspace;
    final id = widget.instanceId;
    final routes = _routes!;
    final display = widget.display;
    final owner = Object();
    try {
      await display?.setPrivacyCaptureSuppressed(owner, true);
      if (!_foreground) return;
      final sensitive = fields.any((field) => field.sensitive);
      final values = sensitive ? await workspace.sourcePreferences(id) : null;
      // 不可将新版本的敏感值交给旧版本的普通输入框。
      final current = await workspace.sourceRoutes(id);
      if (current.version != routes.version) {
        if (mounted && _foreground) showCampusToast(context, '扩展已变化，请重新打开线路设置');
        return;
      }
      if (!mounted || !_foreground) return;
      final initial = values ?? current.values;
      final result = await showMangaSourceForm(context, routes.source.name, fields, initial,
          incognito: _service.confirmedIncognito);
      if (!mounted || !_foreground || result == null) return;
      final changes = {
        for (final field in fields)
          if (result[field.id] case final value? when value != initial[field.id]) field.id: value,
      };
      if (changes.isEmpty) return;
      await workspace.saveSourcePreferences(id, changes, expectedVersion: routes.version);
      if (!mounted || !_foreground) return;
      showCampusToast(context, '图源偏好已保存');
      widget.onRouteChanged?.call();
      await _load();
    } finally {
      await display?.setPrivacyCaptureSuppressed(owner, false);
    }
  });

  EndpointCandidateSnapshot _at(String id, String label, String host, EndpointCandidateSnapshot? initial) =>
      EndpointCandidateSnapshot(candidateId: id, label: label, host: host,
          status: initial?.status ?? EndpointHealthStatus.unknown, rttMs: initial?.rttMs, probedAt: initial?.probedAt,
          failureClass: initial?.failureClass ?? EndpointFailureClass.none);

  List<EndpointGroupSnapshot> get _groups {
    final groups = _port?.routeSnapshots(_id) ?? const [];
    if (groups.isNotEmpty) {
      final first = groups.indexWhere((g) => g.groupId == widget.initialKey?.groupId);
      final rows = first > 0 ? [groups[first], ...groups.take(first), ...groups.skip(first + 1)] : groups;
      // Hub 保留上次读数时，仅在同一配置、会话、网络和候选下补充本轮未测完。
      final reading = _initial, g = rows.first;
      final row = g.candidates.where((c) => c.candidateId == g.currentCandidateId).firstOrNull;
      if (row == null || row.isProbing || reading?.failureClass != EndpointFailureClass.localQueueExhausted ||
          g.currentKey == null || g.currentKey != widget.initialKey || reading!.candidateId != row.candidateId ||
          row.probedAt != null && reading.probedAt?.isAfter(row.probedAt!) != true) {
        return rows;
      }
      return [EndpointGroupSnapshot(
        scope: g.scope, serviceId: g.serviceId, groupId: g.groupId, label: g.label,
        currentKey: g.currentKey, currentCandidateId: g.currentCandidateId, selectionOrigin: g.selectionOrigin,
        selectionRevision: g.selectionRevision, lastProbedAt: g.lastProbedAt,
        candidates: [for (final c in g.candidates) if (c != row) c else _at(c.candidateId, c.label, c.host, reading)],
      ), ...rows.skip(1)];
    }
    if (_port != null || !_loaded && _initial == null) return const [];
    final routes = _routes;
    if (routes == null || routes.groups.isEmpty) {
      final item = _at('entry', widget.sourceName, '', _initial);
      return [EndpointGroupSnapshot(
        scope: EndpointScope.mangaSource, serviceId: _id, groupId: 'entry', label: '',
        currentCandidateId: item.candidateId, selectionOrigin: EndpointSelectionOrigin.auto,
        selectionRevision: 0, lastProbedAt: item.probedAt, candidates: [item],
      )];
    }
    return routes.groups.map((g) {
      final field = routes.source.preferences.firstWhere((f) => f.id == g.prefId);
      final current = _values[field.id] ?? field.defaultValue;
      EndpointCandidateSnapshot candidate(MangaPluginRouteOptionDef option) {
        final id = option.value, label = field.labelOf(option.value), host = option.probeUri?.host ?? '';
        final result = _results[(g.prefId, id)];
        if (result != null) return mangaHealthSnapshot(result.health, id: id, label: label, host: host, result: result);
        return _at(id, label, host, current == id && g == routes.groups.first ? _initial : null);
      }
      return EndpointGroupSnapshot(
        scope: EndpointScope.mangaSource, serviceId: _id, groupId: g.prefId, label: g.label,
        currentCandidateId: current, selectionOrigin: EndpointSelectionOrigin.auto,
        selectionRevision: 0, lastProbedAt: null, candidates: g.options.map(candidate),
      );
    }).toList();
  }

  VoidCallback? _leave(VoidCallback? action) => action == null ? null : () {
    if (!_foreground || _saving != null) return;
    final lock = _service.lockRevision;
    Navigator.pop(context);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (lock == _service.lockRevision && mangaRouteForeground(_service)) action();
    });
  };

  @override
  Widget build(BuildContext context) {
    final routes = _routes;
    final groups = _groups;
    final script = routes?.source ?? widget.source;
    final choices = routes?.groups ?? const <MangaPluginRouteGroupDef>[];
    final entryGroup = mangaEntryGroup(choices);
    final entry = groups.where((g) => g.groupId == entryGroup).firstOrNull;
    final diagnostic = groups.length == 1 && entry != null && choices.isEmpty;
    final targets = <_Candidate>{
      if (entry != null && entry.candidates.first.host.isNotEmpty) (entryGroup, 'entry'),
      for (final group in choices)
        for (final option in group.options)
          if (option.probeUri != null) (group.prefId, option.value),
    };
    final other = [
      for (final field in script?.preferences ?? const <MangaPluginPreferenceDef>[])
        if (!groups.any((g) => g.groupId == field.id) && (!field.sensitive || widget.display != null)) field,
    ];
    final ready = _loaded && _error == null;
    final progress = _probes.containsKey(null) ? (
      groups.expand((g) => g.candidates).where((c) =>
          !c.isProbing && c.probedAt != null && !c.probedAt!.isBefore(_started!)).length,
      targets.length,
    ) : null;
    final text = Theme.of(context).textTheme;
    return EndpointRouteSheet(
      subtitle: script?.name ?? widget.sourceName,
      groups: groups,
      onProbe: ready && targets.isNotEmpty && (!diagnostic || _port != null) ? _probe : null,
      onCancel: _cancel, progress: progress,
      probingCandidate: _probes.keys.firstOrNull,
      canProbe: (group, id) => !ready || group == entryGroup || targets.contains((group, id)),
      onProbeOne: ready && _port != null && !diagnostic && targets.isNotEmpty ? (group, id) => _probe((group, id)) : null,
      onSelect: ready && !diagnostic ? _select : null,
      onReset: ready && _port != null && !diagnostic ? _reset : null,
      saving: _saving != null, savingCandidate: _saving is _Candidate ? _saving as _Candidate : null,
      diagnostic: diagnostic ? groups.first.label : null,
      onEdit: diagnostic && ready ? other.isNotEmpty ? () => _more(other) : _leave(widget.onEdit) : null,
      onVerify: ready ? _leave(widget.onVerify) : null,
      footer: _error != null ? CampusLoadError(message: _error!, onRetry: _load)
          : !ready ? const Center(child: CampusLoader())
          : Column(children: [
              if (entry == null && targets.isNotEmpty) CampusSwitchTile(
                title: Text('自动切至最快线路', style: text.bodyLarge),
                subtitle: Text('作用于全部图源', style: text.bodyMedium),
                contentPadding: EdgeInsets.zero, value: _auto, onChanged: _toggle,
              ),
              if (relayEligibilityCurrent && routes?.source.allowsCoverRelay == true) relaySwitch(
                (value) => _save('relay', () => toggleMangaCoverRelay(context, _service, value)),
              ),
              if (!diagnostic && other.isNotEmpty) ListTile(
                contentPadding: EdgeInsets.zero, leading: const CampusIcon(CampusIcons.settings),
                title: const Text('更多图源设置'), trailing: const CampusIcon(CampusIcons.next),
                onTap: () => _more(other),
              ),
            ]),
    );
  }
}
