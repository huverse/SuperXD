import 'dart:async';

import 'package:superxd/domain/endpoint_route.dart';
import 'package:superxd/domain/manga_models.dart';
import 'package:superxd/domain/manga_plugin_models.dart';
import 'package:superxd/domain/manga_remote_models.dart';
import 'package:superxd/domain/manga_route_probe.dart';
import 'package:superxd/gateway/endpoint_route_hub.dart';
import 'package:superxd/gateway/manga/manga_remote_http.dart';

const _cancelled = MangaRemoteException('测速已停止', code: MangaErrorCode.cancelled);

/// 只测清单可推导的目标。调用方持有图源租约，切换时再核对该租约和偏好快照。
final class MangaRouteProbeService {
  MangaRouteProbeService(this._http, {this._isForeground, DateTime Function()? now,
    EndpointRouteHub? hub, this._workspaceId = '',
  }) : _now = now ?? DateTime.now, _hub = hub ?? EndpointRouteHub(clock: now), _ownsHub = hub == null;

  final MangaRemoteHttp _http;
  final bool Function()? _isForeground;
  final DateTime Function() _now;
  final EndpointRouteHub _hub;
  final String _workspaceId;
  final bool _ownsHub;
  bool _closed = false;
  final _running = <Completer<void>>{};

  bool get allowed => !_closed && (_isForeground?.call() ?? true) && _http.allowsProbe;

  void cancelAll() {
    for (final stop in _running) {
      if (!stop.isCompleted) stop.complete();
    }
  }

  Future<void> close() async {
    _closed = true;
    cancelAll();
    if (_ownsHub) _hub.dispose();
  }

  Future<T> _run<T>(Future<void>? cancel, Future<T> Function(Completer<void>, bool) action) async {
    if (_closed) throw _cancelled;
    final stop = Completer<void>();
    _running.add(stop);
    if (cancel != null) {
      void abort(Object? _) {
        if (!stop.isCompleted) stop.complete();
      }
      unawaited(cancel.then<void>(abort, onError: abort));
    }
    try {
      return await action(stop, allowed);
    } finally {
      _running.remove(stop);
    }
  }

  static bool shouldSwitch(MangaRouteProbeResult current, MangaRouteProbeResult fastest) {
    if (fastest.evidence.index < EndpointEvidenceLevel.protocolValid.index ||
        fastest.health != MangaRouteHealth.available || fastest.rttMs == null ||
        current.optionValue == fastest.optionValue || current.health == MangaRouteHealth.blocked) {
      return false;
    }
    if (current.health != MangaRouteHealth.available) return current.failureClass.transient;
    final before = current.rttMs;
    if (before == null) return false;
    return EndpointRouteHub.faster(before, fastest.rttMs!);
  }

  Future<MangaSourceRouteProbeReport> probe(
    MangaPluginManifest manifest,
    MangaPluginSourceDef source,
    Map<String, String> values, {
    String packageRevision = '', int configurationRevision = 0, int authGeneration = 0,
    int selectionRevision = 0,
    Duration budget = MangaRemoteHttp.probeTimeout,
    bool autoSwitch = false,
    String? failedGroup,
    Future<int> Function(Map<String, String> changes)? save,
    Future<void>? cancel,
  }) => _run(cancel, (stop, online) async {
    if (!manifest.sources.contains(source)) throw const MangaRemoteException('未知图源', code: MangaErrorCode.restricted);
    final failover = failedGroup != null;
    final clock = Stopwatch()..start();
    final groups = deriveMangaSourceRouteGroups(manifest, source);
    final changes = <String, String>{};
    Future<MangaRouteGroupReport> measure(MangaPluginRouteGroupDef group) async {
      final field = source.preferences.firstWhere((p) => p.id == group.prefId);
      final current = values[field.id] ?? field.defaultValue;
      final measurements = await Future.wait([
        for (final option in group.options)
          if (option.probeUri != null && (!failover || option.purpose == 'metadata'))
            _measure(stop, online, source.instanceId, manifest: manifest, option: option, field: field,
                budget: budget - clock.elapsed, packageRevision: packageRevision,
                configurationRevision: configurationRevision, authGeneration: authGeneration,
                isCurrent: option.value == current, reserveReload: autoSwitch),
      ]);
      final results = measurements.map((m) => m.result);
      final active = results.where((r) => r.isCurrent).firstOrNull;
      final key = measurements.where((m) => m.result.isCurrent).firstOrNull?.key ?? measurements.firstOrNull?.key;
      // 本轮没发出的候选可以保留旧读数，但不得据此改线。
      final recommended = key == null ? null : _hub.snapshot(key, currentCandidateId: current)
          .candidates.where((r) => r.isRecommended).firstOrNull;
      final best = results.where((r) => r.optionValue == recommended?.candidateId &&
          r.health == MangaRouteHealth.available && r.evidence.index >= EndpointEvidenceLevel.protocolValid.index).firstOrNull;
      // 没有测试地址的当前项无法判定为故障，保留用户选择。
      final change = autoSwitch && save != null && active != null && best != null && shouldSwitch(active, best);
      if (change) changes[field.id] = best.optionValue;
      return MangaRouteGroupReport(
        group: group,
        currentValue: current,
        results: List.unmodifiable([
          for (final result in results) result == best ? result.copyWith(isRecommended: true) : result,
        ]),
        recommendedValue: best?.optionValue,
        previousValue: change ? current : null,
        switchedToValue: changes[field.id],
      );
    }

    final reports = await Future.wait([
      for (final group in groups)
        if (!failover || mangaCatalogProbeGroup(group) && group.prefId == failedGroup) measure(group),
    ]);
    if (stop.isCompleted || online && !allowed) throw _cancelled;
    // 工作区共用序号，其他图源可能已在本轮测速期间换线。
    final committed = changes.isEmpty ? selectionRevision : await save!(Map.unmodifiable(changes));
    return MangaSourceRouteProbeReport(
      instanceId: source.instanceId,
      sourceName: source.name,
      version: manifest.version,
      packageRevision: packageRevision,
      selectionRevision: committed,
      groups: List.unmodifiable(reports),
      checkedAt: _now().toUtc(),
      autoSwitched: changes.isNotEmpty,
    );
  });

  static MangaPluginRouteOptionDef? entryOption(MangaPluginManifest? manifest) {
    if (manifest == null) return null;
    final rules = manifest.network.where((r) => r.methods.contains('GET'));
    final rule = rules.where((r) => r.purpose == 'metadata').firstOrNull ?? rules.firstOrNull;
    return rule == null ? null : MangaPluginRouteOptionDef(
      value: 'entry', purpose: rule.purpose, probeUri: rule.origin.replace(path: rule.pathPrefix),
    );
  }

  Future<void> probeOne(String id, {required int configurationRevision, required int authGeneration,
    required String packageRevision, MangaPluginManifest? manifest, MangaPluginPreferenceDef? field,
    MangaPluginRouteOptionDef? option, MangaRemoteServerConfig? server, String entryGroup = 'entry', Future<void>? cancel,
  }) => _run(cancel, (stop, online) async {
    await _measure(stop, online, id, manifest: manifest, field: field, option: option, server: server, entryGroup: entryGroup,
        packageRevision: packageRevision, configurationRevision: configurationRevision, authGeneration: authGeneration);
  });

  /// 体检只测一个当前入口。优先目录组，再选阅读或图片组，无线路的包取授权前缀。
  Future<MangaSourceHealthSummary> inspect(
    MangaSourceDescriptor descriptor, {
    Duration budget = MangaRemoteHttp.probeTimeout,
    bool allowNetwork = true,
    String packageRevision = '', int configurationRevision = 0, int authGeneration = 0,
    MangaPluginManifest? manifest,
    MangaPluginSourceDef? source,
    Map<String, String> values = const {},
    MangaRemoteServerConfig? server,
    Future<void>? cancel,
  }) => _run(cancel, (stop, online) async {
    MangaPluginRouteOptionDef? option, protocol;
    MangaPluginPreferenceDef? selected;
    var entryGroup = 'entry';
    if (manifest != null && source != null && manifest.sources.contains(source)) {
      final groups = mangaSourceRouteChoices(manifest, source);
      String current(String id) => values[id] ?? source.preferences.firstWhere((p) => p.id == id).defaultValue;
      final group = mangaHealthGroup(groups, current);
      if (group == null) {
        entryGroup = mangaEntryGroup(groups);
        option = entryOption(manifest);
      } else {
        selected = source.preferences.firstWhere((p) => p.id == group.prefId);
        final id = current(group.prefId);
        option = group.options.firstWhere((o) => o.value == id);
        protocol = mangaRouteProtocol(group, option);
      }
    }
    final (:result, :key) = await _measure(stop, online && allowNetwork, descriptor.instanceId, field: selected, budget: budget,
        protocol: protocol, entryGroup: entryGroup,
        manifest: manifest, option: option, server: server, packageRevision: packageRevision,
        configurationRevision: configurationRevision, authGeneration: authGeneration);
    if (stop.isCompleted || online && !allowed) throw _cancelled;
    final available = result.health == MangaRouteHealth.available;
    return MangaSourceHealthSummary(
      instanceId: descriptor.instanceId,
      sourceName: descriptor.name,
      health: result.health,
      bestRttMs: available ? result.rttMs : null,
      availableRoutes: available ? 1 : 0,
      totalRoutes: result.health == MangaRouteHealth.unprobed ? 0 : 1,
      summary: available ? '${result.rttMs}ms' : result.reason,
      checkedAt: result.checkedAt,
      routeKey: key,
    );
  });

  Future<({MangaRouteProbeResult result, EndpointRouteKey key})> _measure(
    Completer<void> stop,
    bool online,
    String source, {
    required String packageRevision, required int configurationRevision, required int authGeneration,
    Duration budget = MangaRemoteHttp.probeTimeout,
    MangaPluginManifest? manifest,
    MangaPluginRouteOptionDef? option,
    MangaPluginRouteOptionDef? protocol,
    String entryGroup = 'entry',
    MangaPluginPreferenceDef? field,
    MangaRemoteServerConfig? server,
    bool isCurrent = false,
    bool reserveReload = false,
  }) async {
    if (stop.isCompleted || online && !allowed) throw _cancelled;
    final progress = EndpointProbeProgress();
    Future<EndpointObservation> run(Duration _, Future<void> cancel) async {
      try {
        // 合并请求可在发出后加入较长预算。传输保留自身上限，Hub 在最后一位离开时取消。
        final response = await _http.probe(
          manifest: manifest, option: option, server: server, reserveReload: reserveReload,
          active: () => allowed, cancel: cancel, progress: progress,
        );
        final status = response.statusCode;
        final expected = option?.expectedStatuses;
        final accepted = expected == null || expected.isEmpty ? status >= 200 && status < 400 : expected.contains(status);
        final failure = switch (status) {
          429 => EndpointFailureClass.rateLimited,
          _ when response.challenge => EndpointFailureClass.challengeRequired,
          401 || 403 => EndpointFailureClass.authRejected,
          408 || 500 || 502 || 503 || 504 => EndpointFailureClass.serverTransient,
          200 when option?.responseFormat != null && !response.protocolValid => EndpointFailureClass.corruptContent,
          _ when accepted => EndpointFailureClass.none,
          _ => EndpointFailureClass.notFound,
        };
        return EndpointObservation(statusCode: status, rttMs: response.rttMs, failureClass: failure,
            retryAfter: response.retryAfter, evidence: response.protocolValid
                ? EndpointEvidenceLevel.protocolValid : EndpointEvidenceLevel.connectivity);
      } on MangaRemoteException catch (error) {
        final failure = switch (error.code) {
          MangaErrorCode.cancelled => EndpointFailureClass.cancelled,
          MangaErrorCode.timeout => progress.sent ? EndpointFailureClass.timeout : EndpointFailureClass.localQueueExhausted,
          MangaErrorCode.rateLimited => error.statusCode == null
              ? EndpointFailureClass.localQueueExhausted : EndpointFailureClass.rateLimited,
          MangaErrorCode.restricted => EndpointFailureClass.policyDenied,
          MangaErrorCode.network => EndpointFailureClass.transportError,
          _ => EndpointFailureClass.corruptContent,
        };
        return EndpointObservation(statusCode: error.statusCode, failureClass: failure, retryAfter: error.retryAt);
      }
    }

    final uri = server?.origin ?? option?.probeUri;
    final key = EndpointRouteKey(
      scope: EndpointScope.mangaSource, serviceId: source, workspaceId: _workspaceId,
      workspaceGeneration: _hub.workspaceGeneration(EndpointScope.mangaSource, _workspaceId),
      operation: protocol?.purpose ?? option?.purpose ?? 'server', protocol: protocol?.probeUri?.scheme ?? uri?.scheme ?? '',
      groupId: field?.id ?? entryGroup,
      candidateId: field == null ? 'entry' : option!.value,
      packageRevision: packageRevision, configurationRevision: configurationRevision,
      authGeneration: authGeneration, networkGeneration: _hub.networkGeneration,
    );
    if (uri == null) {
      return (key: key, result: MangaRouteProbeResult(
        prefId: key.groupId, optionValue: key.candidateId, optionLabel: field?.labelOf(key.candidateId) ?? '',
        health: MangaRouteHealth.unprobed, reason: MangaRouteHealth.unprobed.label, checkedAt: _now().toUtc(),
      ));
    }
    final result = switch (online) {
      false => const EndpointObservation(failureClass: EndpointFailureClass.policyDenied),
      true when budget <= Duration.zero => const EndpointObservation(failureClass: EndpointFailureClass.localQueueExhausted),
      _ => await _hub.probe(key, host: uri.host, budget: budget, cancel: stop.future, progress: progress, run: run),
    };
    if (!online || budget <= Duration.zero) {
      _hub.record(key, host: uri.host, rttMs: 0, failureClass: result.failureClass);
    }
    final health = switch (result.failureClass) {
      EndpointFailureClass.cancelled => throw _cancelled,
      EndpointFailureClass.none => MangaRouteHealth.available,
      EndpointFailureClass.timeout => MangaRouteHealth.timeout,
      EndpointFailureClass.rateLimited => MangaRouteHealth.rateLimited,
      EndpointFailureClass.challengeRequired => MangaRouteHealth.challengeRequired,
      EndpointFailureClass.policyDenied => MangaRouteHealth.blocked,
      EndpointFailureClass.localQueueExhausted => MangaRouteHealth.unfinished,
      _ => MangaRouteHealth.unavailable,
    };
    return (key: key, result: MangaRouteProbeResult(
      prefId: field?.id ?? '',
      optionValue: option?.value ?? '',
      optionLabel: field == null ? '' : field.labelOf(option!.value),
      isCurrent: isCurrent,
      statusCode: result.statusCode,
      rttMs: result.rttMs,
      health: health,
      evidence: result.evidence,
      failureClass: result.failureClass,
      reason: health.label,
      checkedAt: _now().toUtc(),
    ));
  }
}
