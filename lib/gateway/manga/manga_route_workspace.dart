part of 'package:superxd/gateway/manga/manga_gateway_workspace.dart';

mixin _RouteWorkspace on _Maintenance {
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
        key.authGeneration != _distributionGeneration || key.networkGeneration != (_routeHub?.networkGeneration ?? 0) ||
        key.workspaceGeneration != (_routeHub?.workspaceGeneration(EndpointScope.mangaSource, _db.dbPath) ?? 0)) {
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
    final network = _routeHub?.networkGeneration;
    final workspace = _routeHub?.workspaceGeneration(EndpointScope.mangaSource, _db.dbPath);
    void checkGeneration() {
      if (stop.isCompleted || _closed || _revoking.contains(id) || _withdrawing.contains(id) ||
          auth != _distributionGeneration || network != _routeHub?.networkGeneration ||
          workspace != _routeHub?.workspaceGeneration(EndpointScope.mangaSource, _db.dbPath)) {
        throw _cancelled;
      }
    }
    final auto = (await _gate(_db.moduleSettings)).autoSwitchFastestRoute;
    if (failover && (!auto || !_routeProbes.allowed)) return null;
    checkGeneration();
    final binding = await _binding(id);
    final script = binding.connector as _ScriptConnector;
    if (failed != null && script != failed) return null;
    final revision = await _gate(() async => (await _db.pluginPreferenceSnapshot(id)).revision);
    checkGeneration();
    if (binding.connector != script) throw _changed;
    return binding.use((signal) {
      _Binding._forward(signal, WeakReference(stop));
      return _routeProbes.probe(
        script.package.manifest, script.source, script.preferences,
        autoSwitch: auto, failedGroup: group, cancel: stop.future,
        packageRevision: script.package.sha256, configurationRevision: _configuration(script),
        authGeneration: auth, selectionRevision: revision,
        save: (changes) => _gate(() async {
          // 只进存储锁。扩展升级可能正持有变更锁等待当前租约释放。
          void check() {
            binding.check();
            checkGeneration();
            if (!_routeProbes.allowed) throw _cancelled;
            if (binding.connector != script) throw _changed;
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
          if (!online || !_routeProbes.allowed) {
            unavailable(MangaRouteHealth.blocked);
            return;
          }
          try {
            final binding = await _binding(id);
            if (stopped()) return;
            final connector = binding.connector;
            final script = connector is _ScriptConnector ? connector : null;
            final summary = await binding.use((signal) => _routeProbes.inspect(
              item, source: script?.source, manifest: script?.package.manifest, budget: MangaRemoteHttp.probeTimeout - round.elapsed,
              values: script?.preferences ?? const {}, server: binding.config, cancel: signal,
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
