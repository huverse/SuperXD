part of 'package:superxd/gateway/manga/manga_gateway_workspace.dart';

mixin _RouteWorkspace on _Maintenance implements MangaEndpointPort {
  late final _routeProbes = MangaRouteProbeService(
    _http, now: _clock, hub: _routeHub, workspaceId: _db.dbPath,
    isForeground: () => !_closed && !_background && (_isForeground?.call() ?? true),
  );

  final _healthChecks = <Completer<void>>{};

  void _cancelRouteProbes() {
    for (final stop in _healthChecks) {
      if (!stop.isCompleted) stop.complete();
    }
    _routeProbes.cancelAll();
  }

  @override
  Future<void> prepareRouteSnapshots(String instanceId) async {
    await _binding(instanceId);
  }

  @override
  List<EndpointGroupSnapshot> routeSnapshots(String instanceId) {
    final binding = _bindings[instanceId], hub = _routeHub;
    if (binding == null || _closed || _revoking.contains(instanceId) || _withdrawing.contains(instanceId)) {
      return const [];
    }
    final connector = binding.connector;
    final script = connector is _ScriptConnector ? connector : null;
    final groups = script?.routes ?? const <MangaPluginRouteGroupDef>[];
    final snapshots = groups.map((group) {
      final pref = script!.source.preferences.firstWhere((f) => f.id == group.prefId);
      final current = script.preferences[pref.id] ?? pref.defaultValue;
      final option = group.options.firstWhere((o) => o.value == current);
      final key = _routeKey(hub, script.package, instanceId, group, option, script);
      return hub.snapshot(key, currentCandidateId: current, label: group.label,
          declared: group.options.map((o) => (o.value, pref.labelOf(o.value), o.probeUri?.host ?? '')));
    }).toList(growable: false);
    if (script != null && mangaHealthGroup(groups, (id) => script.preferences[id]) != null) return snapshots;
    // 纯手选组不拥有入口读数，单独保留诊断组和它的测速状态。
    final server = binding.config;
    final option = MangaRouteProbeService.entryOption(script?.package.manifest);
    final uri = server?.origin ?? option?.probeUri;
    final key = EndpointRouteKey(
      scope: EndpointScope.mangaSource, serviceId: instanceId, workspaceId: _db.dbPath,
      workspaceGeneration: hub.workspaceGeneration(EndpointScope.mangaSource, _db.dbPath),
      operation: option?.purpose ?? 'server', protocol: uri?.scheme ?? '', groupId: mangaEntryGroup(groups), candidateId: 'entry',
      packageRevision: script?.package.sha256 ?? '', configurationRevision: _configuration(connector),
      authGeneration: _distributionGeneration, networkGeneration: hub.networkGeneration,
    );
    return [
      hub.snapshot(key, currentCandidateId: 'entry', label: server?.allowPrivateNetwork == true ? '局域网' : '公网',
          declared: [('entry', server?.displayName ?? script!.source.name, uri?.host ?? '')]),
      ...snapshots,
    ];
  }

  @override
  Future<void> probeRouteCandidate(String instanceId, String groupId, String candidateId, {Future<void>? cancel}) async {
    final binding = await _binding(instanceId);
    final connector = binding.connector;
    final script = connector is _ScriptConnector ? connector : null;
    MangaPluginPreferenceDef? field;
    MangaPluginRouteOptionDef? option;
    if (script != null) {
      final groups = script.routes;
      if (groupId == mangaEntryGroup(groups) && mangaHealthGroup(groups, (id) => script.preferences[id]) == null) {
        option = MangaRouteProbeService.entryOption(script.package.manifest);
      } else {
        final group = groups.where((g) => g.prefId == groupId).firstOrNull;
        field = script.source.preferences.where((f) => f.id == groupId).firstOrNull;
        option = group?.options.where((o) => o.value == candidateId).firstOrNull;
        if (field == null || option?.probeUri == null) throw _invalid;
      }
    }
    if (field == null && (script == null && groupId != 'entry' || candidateId != 'entry')) throw _invalid;
    await binding.use((signal) => _routeProbes.probeOne(instanceId, cancel: signal, option: option, entryGroup: groupId,
        field: field, server: binding.config, manifest: script?.package.manifest, packageRevision: script?.package.sha256 ?? '',
        configurationRevision: _configuration(connector), authGeneration: _distributionGeneration), cancel: cancel);
  }

  @override
  Future<void> resetSourceRoutes(String instanceId, {required MangaPluginVersion expectedVersion}) =>
      _changeExtension(() => _gate(() async {
        final (package, source) = await _source(instanceId, running: true);
        if (package.manifest.version != expectedVersion) throw _changed;
        final groups = mangaSourceRouteChoices(package.manifest, source);
        final stored = await _db.pluginPreferences(instanceId);
        final changes = {for (final field in source.preferences)
          if (stored.containsKey(field.id) && groups.any((g) => g.prefId == field.id)) field.id: field.defaultValue};
        if (changes.isNotEmpty) await _saveRoutes(package, source, changes, reset: true);
      }, write: true));

  @override
  Future<MangaSourceRoutes> sourceRoutes(String instanceId) => _gate(() async {
    final (package, source) = await _source(instanceId);
    return MangaSourceRoutes(
      source: source,
      groups: mangaSourceRouteChoices(package.manifest, source),
      values: Map.unmodifiable(await _values(source, includeSensitive: false)),
      version: package.manifest.version,
    );
  });

  @override
  Future<MangaSourceRouteProbeReport> probeSourceRoutes(String instanceId, {Future<void>? cancel}) async =>
      (await _probe(instanceId, cancel: cancel))!;

  @override
  Future<MangaSourceRouteProbeReport?> tryAutoFailoverRoute(String instanceId, {MangaRemoteException? failure, Future<void>? cancel}) async {
    if (failure == null || !failure.canFailoverRoute) return null;
    final script = _failovers[failure]?.target;
    _failovers[failure] = null;
    final key = failure.failoverRoute!;
    if (script == null || !_routeProbes.allowed || key.serviceId != instanceId ||
        _bindings[instanceId]?.connector != script || script.package.sha256 != key.packageRevision ||
        _configuration(script) != key.configurationRevision || script.preferences[key.groupId] != key.candidateId ||
        key.authGeneration != _distributionGeneration || key.networkGeneration != _routeHub.networkGeneration ||
        key.workspaceGeneration != _routeHub.workspaceGeneration(EndpointScope.mangaSource, _db.dbPath)) {
      return null;
    }
    final report = await _probe(instanceId, failed: script, group: key.groupId, cancel: cancel);
    return report?.autoSwitched == true ? report : null;
  }

  Future<MangaSourceRouteProbeReport?> _probe(String id, {_ScriptConnector? failed, String? group, Future<void>? cancel}) async {
    final failover = failed != null;
    if (!_isJs(id)) throw _missing;
    final stop = Completer<void>();
    if (cancel != null) _Binding._forward(cancel, WeakReference(stop));
    final auth = _distributionGeneration;
    final failedRevision = failed == null ? null : _configuration(failed);
    final network = _routeHub.networkGeneration;
    final workspace = _routeHub.workspaceGeneration(EndpointScope.mangaSource, _db.dbPath);
    void checkGeneration() {
      if (stop.isCompleted || _closed || _revoking.contains(id) || _withdrawing.contains(id) ||
          failed != null && failedRevision != _configuration(failed) ||
          auth != _distributionGeneration || network != _routeHub.networkGeneration ||
          workspace != _routeHub.workspaceGeneration(EndpointScope.mangaSource, _db.dbPath)) {
        throw _cancelled;
      }
    }
    final auto = (await _gate(_db.moduleSettings)).autoSwitchFastestRoute;
    if (failover && (!auto || !_routeProbes.allowed)) return null;
    checkGeneration();
    final binding = await _binding(id);
    final script = binding.connector as _ScriptConnector;
    if (failed != null && script != failed) return null;
    final configuration = _configuration(script);
    final revision = await _gate(() async => (await _db.pluginPreferenceSnapshot(id)).revision);
    checkGeneration();
    if (binding.connector != script || configuration != _configuration(script)) throw _changed;
    return binding.use((signal) {
      _Binding._forward(signal, WeakReference(stop));
      return _routeProbes.probe(
        script.package.manifest, script.source, script.preferences,
        autoSwitch: auto, failedGroup: group, cancel: stop.future,
        packageRevision: script.package.sha256, configurationRevision: configuration,
        authGeneration: auth, selectionRevision: revision,
        save: (changes) => _gate(() async {
          // 只进存储锁。扩展升级可能正持有变更锁等待当前租约释放。
          void check() {
            binding.check();
            checkGeneration();
            if (!_routeProbes.allowed) throw _cancelled;
            if (binding.connector != script || configuration != _configuration(script)) throw _changed;
          }
          check();
          if (!(await _db.moduleSettings()).autoSwitchFastestRoute) throw _cancelled;
          return _saveRoutes(script.package, script.source, changes, check: check, expectedRevision: revision);
        }, write: true),
      );
    }, cancel: stop.future);
  }

  @override
  Future<void> revertSourceRoutes(MangaSourceRouteProbeReport report) => _changeExtension(() => _gate(() async {
    final id = report.instanceId;
    final (package, source) = await _source(id, running: true);
    if (!report.autoSwitched || package.manifest.version != report.version || package.sha256 != report.packageRevision ||
        report.selectionRevision == null) {
      throw _changed;
    }
    final values = await _values(source, includeSensitive: false);
    final groups = mangaSourceRouteChoices(package.manifest, source);
    final changes = <String, String>{};
    for (final item in report.groups) {
      if (item.switchedToValue == null) continue;
      final key = item.group.prefId;
      final previous = item.previousValue;
      if (values[key] != item.switchedToValue || previous == null ||
          !groups.any((g) => g.prefId == key && g.options.any((o) => o.value == previous))) {
        throw _changed;
      }
      changes[key] = previous;
    }
    if (changes.isEmpty) throw _changed;
    await _saveRoutes(package, source, changes, expectedRevision: report.selectionRevision);
  }, write: true));

  @override
  Stream<MangaSourceHealthSummary> probeEnabledSources({Future<void>? cancel}) {
    final stop = Completer<void>();
    if (cancel != null) _Binding._forward(cancel, WeakReference(stop));
    final output = StreamController<MangaSourceHealthSummary>();
    bool stopped() => stop.isCompleted || _closed;
    Future<void> run() async {
      _healthChecks.add(stop);
      try {
        if (stopped()) return;
        final round = Stopwatch()..start();
        final online = _routeProbes.allowed;
        final sources = (await allSources()).where((s) => s.enabled && s.kind != MangaRuntimeKind.local).toList();
        await _parallel(sources.length, MangaRemoteHttp.globalLimit, (index) async {
          if (stopped()) return;
          final item = sources[index];
          final id = item.instanceId;
          void unavailable(MangaRouteHealth health) => output.add(MangaSourceHealthSummary(
            instanceId: id, sourceName: item.name, health: health, summary: health.label,
            availableRoutes: 0, totalRoutes: 0, checkedAt: _clock().toUtc(),
          ));
          try {
            final binding = await _binding(id);
            if (stopped()) return;
            final connector = binding.connector;
            final script = connector is _ScriptConnector ? connector : null;
            final summary = await binding.use((signal) => _routeProbes.inspect(
              item, source: script?.source, manifest: script?.package.manifest, budget: MangaRemoteHttp.probeTimeout - round.elapsed,
              values: script?.preferences ?? const {}, server: binding.config, cancel: signal, allowNetwork: online,
              packageRevision: script?.package.sha256 ?? '', configurationRevision: _configuration(connector),
              authGeneration: _distributionGeneration,
            ), cancel: stop.future);
            if (!stopped() && binding.connector == connector) output.add(summary);
          } catch (error, stack) {
            if (stopped() || error is MangaRemoteException && error.code == MangaErrorCode.cancelled) return;
            campusLog('[Manga] action=source_health errorType=${error.runtimeType}\n$stack');
            final health = error is MangaRemoteException && error.code == MangaErrorCode.restricted
                ? MangaRouteHealth.blocked : MangaRouteHealth.unavailable;
            unavailable(health);
          }
        });
      } catch (error, stack) {
        if (!stopped()) output.addError(error, stack);
      } finally {
        _healthChecks.remove(stop);
        await output.close();
      }
    }

    output.onListen = () => unawaited(run());
    output.onCancel = () {
      if (!stop.isCompleted) stop.complete();
    };
    return output.stream;
  }
}
