import 'dart:async';

import 'package:pool/pool.dart';

import 'package:superxd/domain/manga_models.dart';
import 'package:superxd/domain/manga_plugin_models.dart';
import 'package:superxd/domain/manga_remote_models.dart';
import 'package:superxd/domain/manga_route_probe.dart';
import 'package:superxd/gateway/manga/manga_remote_http.dart';

const _cancelled = MangaRemoteException('测速已停止', code: MangaErrorCode.cancelled);

/// 只测清单可推导的目标。调用方持有图源租约，切换时再核对该租约和偏好快照。
final class MangaRouteProbeService {
  MangaRouteProbeService(this._http, {this._isForeground, DateTime Function()? now})
    : _now = now ?? DateTime.now;

  final MangaRemoteHttp _http;
  final bool Function()? _isForeground;
  final DateTime Function() _now;
  final _pool = Pool(MangaRemoteHttp.globalLimit);
  final _running = <Completer<void>>{};

  bool get allowed => !_pool.isClosed && (_isForeground?.call() ?? true) && _http.allowsProbe;

  void cancelAll() {
    for (final stop in _running) {
      if (!stop.isCompleted) stop.complete();
    }
  }

  Future<void> close() async {
    cancelAll();
    await _pool.close();
  }

  Future<T> _run<T>(Future<void>? cancel, Future<T> Function(Completer<void>, bool) action) async {
    if (_pool.isClosed) throw _cancelled;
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
    if (fastest.health != MangaRouteHealth.available || fastest.rttMs == null ||
        current.optionValue == fastest.optionValue || current.health == MangaRouteHealth.blocked) {
      return false;
    }
    // 本机清单窗口没有余量时请求尚未发出，只有主机返回的限流才是线路故障。
    if (current.health == MangaRouteHealth.rateLimited && current.statusCode == null) return false;
    if (current.health != MangaRouteHealth.available) return true;
    final before = current.rttMs;
    if (before == null) return false;
    final gain = before - fastest.rttMs!;
    return gain >= 80 && gain * 5 >= before;
  }

  Future<MangaSourceRouteProbeReport> probe(
    MangaPluginManifest manifest,
    MangaPluginSourceDef source,
    Map<String, String> values, {
    bool autoSwitch = false,
    bool failover = false,
    Future<void> Function(Map<String, String> changes)? save,
    Future<void>? cancel,
  }) => _run(cancel, (stop, online) async {
    if (!manifest.sources.contains(source)) throw const MangaRemoteException('未知图源', code: MangaErrorCode.restricted);
    final groups = deriveMangaSourceRouteGroups(manifest, source);
    final changes = <String, String>{};
    Future<MangaRouteGroupReport> measure(MangaPluginRouteGroupDef group) async {
      final field = source.preferences.firstWhere((p) => p.id == group.prefId);
      final current = values[field.id] ?? field.defaultValue;
      final results = await Future.wait([
        for (final option in group.options)
          if (option.probeUri != null && (!failover || option.purpose == 'metadata'))
            _measure(stop, online, manifest: manifest, option: option, field: field,
                isCurrent: option.value == current, reserveReload: autoSwitch),
      ]);
      MangaRouteProbeResult? best;
      for (final result in results) {
        if (result.health != MangaRouteHealth.available) continue;
        if (best == null || result.rttMs! < best.rttMs! || result.rttMs == best.rttMs && result.isCurrent) {
          best = result;
        }
      }
      final active = results.where((r) => r.isCurrent).firstOrNull;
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
        if (!failover || _catalogGroup(group)) measure(group),
    ]);
    if (stop.isCompleted || online && !allowed) throw _cancelled;
    if (changes.isNotEmpty) await save!(Map.unmodifiable(changes));
    return MangaSourceRouteProbeReport(
      instanceId: source.instanceId,
      sourceName: source.name,
      version: manifest.version,
      groups: List.unmodifiable(reports),
      checkedAt: _now().toUtc(),
      autoSwitched: changes.isNotEmpty,
    );
  });

  static bool _catalogGroup(MangaPluginRouteGroupDef group) =>
      group.kind != MangaPluginRouteKind.reader && group.kind != MangaPluginRouteKind.image &&
      group.options.any((o) => o.purpose == 'metadata' && o.probeUri != null);

  /// 体检只测一个当前入口。优先目录组，再选阅读或图片组，无线路的包取授权前缀。
  Future<MangaSourceHealthSummary> inspect(
    MangaSourceDescriptor descriptor, {
    MangaPluginManifest? manifest,
    MangaPluginSourceDef? source,
    Map<String, String> values = const {},
    MangaRemoteServerConfig? server,
    Future<void>? cancel,
  }) => _run(cancel, (stop, online) async {
    MangaPluginRouteOptionDef? option;
    if (manifest != null && source != null && manifest.sources.contains(source)) {
      final groups = deriveMangaSourceRouteGroups(manifest, source);
      for (final group in groups) {
        final field = source.preferences.firstWhere((p) => p.id == group.prefId);
        final current = values[field.id] ?? field.defaultValue;
        final route = group.options.where((o) => o.value == current && o.probeUri != null).firstOrNull;
        if (route == null) continue;
        if (_catalogGroup(group) && route.purpose == 'metadata') {
          option = route;
          break;
        }
        option ??= route;
      }
      if (option == null && !groups.any((g) => g.options.any((o) => o.probeUri != null))) {
        final rules = manifest.network.where((r) => r.methods.contains('GET'));
        final rule = rules.where((r) => r.purpose == 'metadata').firstOrNull ?? rules.firstOrNull;
        if (rule != null) {
          option = MangaPluginRouteOptionDef(
            value: '', purpose: rule.purpose, probeUri: rule.origin.replace(path: rule.pathPrefix),
          );
        }
      }
    }
    final result = await _measure(stop, online, manifest: manifest, option: option, server: server);
    if (stop.isCompleted || online && !allowed) throw _cancelled;
    final available = result.health == MangaRouteHealth.available;
    return MangaSourceHealthSummary(
      instanceId: descriptor.instanceId,
      sourceName: descriptor.name,
      health: result.health,
      bestRttMs: available ? result.rttMs : null,
      availableRoutes: available ? 1 : 0,
      totalRoutes: option == null && server == null ? 0 : 1,
      summary: available ? '${result.rttMs} ms' : result.reason,
      checkedAt: result.checkedAt,
    );
  });

  Future<MangaRouteProbeResult> _measure(
    Completer<void> stop,
    bool online, {
    MangaPluginManifest? manifest,
    MangaPluginRouteOptionDef? option,
    MangaPluginPreferenceDef? field,
    MangaRemoteServerConfig? server,
    bool isCurrent = false,
    bool reserveReload = false,
  }) => _pool.withResource(() async {
    if (stop.isCompleted || online && !allowed) throw _cancelled;
    int? status, ms;
    var health = online ? MangaRouteHealth.unavailable : MangaRouteHealth.blocked;
    if (online && (option != null || server != null)) {
      try {
        final response = await _http.probe(
          manifest: manifest, option: option, server: server, reserveReload: reserveReload,
          active: () => allowed && !stop.isCompleted, cancel: stop.future,
        );
        status = response.statusCode;
        ms = response.rttMs;
        final expected = option?.expectedStatuses;
        final accepted = expected == null || expected.isEmpty
            ? status >= 200 && status < 400
            : expected.contains(status);
        health = switch (status) {
          429 => MangaRouteHealth.rateLimited,
          403 || 503 when response.challenge => MangaRouteHealth.challengeRequired,
          _ => accepted ? MangaRouteHealth.available : MangaRouteHealth.unavailable,
        };
      } on MangaRemoteException catch (error) {
        status = error.statusCode;
        health = switch (error.code) {
          MangaErrorCode.cancelled => throw _cancelled,
          MangaErrorCode.timeout => MangaRouteHealth.timeout,
          MangaErrorCode.rateLimited => MangaRouteHealth.rateLimited,
          MangaErrorCode.restricted => MangaRouteHealth.blocked,
          _ => MangaRouteHealth.unavailable,
        };
      }
    }
    return MangaRouteProbeResult(
      prefId: field?.id ?? '',
      optionValue: option?.value ?? '',
      optionLabel: field == null ? '' : field.labelOf(option!.value),
      isCurrent: isCurrent,
      statusCode: status,
      rttMs: ms,
      health: health,
      reason: health.label,
      checkedAt: _now().toUtc(),
    );
  });
}
