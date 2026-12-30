import 'dart:async';
import 'dart:math';

import 'package:synchronized/synchronized.dart';

import 'package:superxd/domain/campus_log.dart';
import 'package:superxd/domain/endpoint_route.dart';

final class EndpointObservation {
  const EndpointObservation({
    this.evidence = EndpointEvidenceLevel.none, this.failureClass = EndpointFailureClass.none,
    this.rttMs, this.statusCode, this.retryAfter,
  });

  final EndpointEvidenceLevel evidence;
  final EndpointFailureClass failureClass;
  final int? rttMs, statusCode;
  final DateTime? retryAfter;

  EndpointHealthStatus get status => switch (failureClass) {
    EndpointFailureClass.none => EndpointHealthStatus.available,
    EndpointFailureClass.localQueueExhausted || EndpointFailureClass.cancelled => EndpointHealthStatus.unknown,
    EndpointFailureClass.policyDenied || EndpointFailureClass.privateHostDenied => EndpointHealthStatus.blocked,
    EndpointFailureClass.challengeRequired || EndpointFailureClass.authRejected => EndpointHealthStatus.challengeRequired,
    EndpointFailureClass.rateLimited => EndpointHealthStatus.rateLimited,
    EndpointFailureClass.timeout => EndpointHealthStatus.timeout,
    EndpointFailureClass.signatureOrHashInvalid || EndpointFailureClass.corruptContent => EndpointHealthStatus.verificationFailed,
    EndpointFailureClass.rollbackDetected => EndpointHealthStatus.rollbackRejected,
    _ => EndpointHealthStatus.unreachable,
  };
}

const _cancelled = EndpointObservation(failureClass: EndpointFailureClass.cancelled);
const _skipped = EndpointObservation(failureClass: EndpointFailureClass.localQueueExhausted);

/// 每次合并探测只跟踪实际派发的那条传输。等待正文期间，订阅截止也不能覆盖已知拒绝。
final class EndpointProbeProgress {
  bool _sent = false;
  bool get sent => _sent;
  EndpointObservation? _refusal;

  void queued() => _sent = false;
  void sending() => _sent = true;

  EndpointObservation _transportFailure(EndpointObservation failure) => _refusal ?? (sent ? failure : _skipped);

  void received(int status, {required bool challenge, int? rttMs, DateTime? retryAfter}) {
    final failure = switch (status) {
      429 => EndpointFailureClass.rateLimited,
      _ when challenge => EndpointFailureClass.challengeRequired,
      401 || 403 => EndpointFailureClass.authRejected,
      _ => null,
    };
    if (failure != null) {
      _refusal = EndpointObservation(statusCode: status, evidence: EndpointEvidenceLevel.connectivity,
          failureClass: failure, rttMs: rttMs, retryAfter: retryAfter);
    }
  }
}

final class _Reading {
  _Reading(this.key, this.label, this.host, this.order);
  final EndpointRouteKey key;
  final String label, host;
  final int order;
  int failures = 0, sequence = 0;
  double? ewma;
  DateTime? at, cooldown;
  EndpointObservation? sample;
}

final class _Subscriber {
  _Subscriber(this.deadline);
  final DateTime deadline;
  final result = Completer<EndpointObservation>();
  late final Timer timer;

  void complete(EndpointObservation sample) {
    timer.cancel();
    result.complete(sample);
  }
}

final class _Probe {
  _Probe(this.key, this.host, this.run, this.progress);
  final EndpointProbeProgress? progress;
  EndpointObservation get expired => running
      ? progress?._transportFailure(EndpointRouteHub._timedOut) ?? EndpointRouteHub._timedOut
      : _skipped;
  final EndpointRouteKey key;
  final String host;
  final Future<EndpointObservation> Function(Duration, Future<void>) run;
  final stop = Completer<void>();
  final subscribers = <_Subscriber>{};
  int? revision;
  bool running = false;
}

/// 只调度主动探测。阅读、下载和签名分发保持原传输池，通过 tryBegin 和 record 回报真实结果。
final class EndpointRouteHub implements EndpointRoutePort, PluginHubCatalogHistory {
  EndpointRouteHub({
    DateTime Function()? clock, this.capacity = 256, this._readMirror, this._writeMirror,
  }) : assert(capacity > 0), _clock = clock ?? DateTime.now;

  final DateTime Function() _clock;
  DateTime get _now => _clock().toUtc();
  final int capacity;
  final _cache = <EndpointRouteKey, _Reading>{};
  final _halfOpen = <EndpointRouteKey>{};
  final _workspace = <(EndpointScope, String), int>{};
  final _selected = <Record, EndpointSelectionEvent>{};
  final _changes = StreamController<void>.broadcast();
  final _events = StreamController<EndpointSelectionEvent>.broadcast();
  final _probes = <EndpointRouteKey, _Probe>{};
  final _hosts = <String>{};
  int _serial = 0, _network = 0;
  bool _disposed = false;

  @override
  Stream<void> get changes => _changes.stream;
  @override
  Stream<EndpointSelectionEvent> get selections => _events.stream;
  int get networkGeneration => _network;
  DateTime retryAt(Duration? delay) => _now.add(Duration(seconds: (delay?.inSeconds ?? 30).clamp(1, 86400)));
  int workspaceGeneration(EndpointScope scope, String workspaceId) => _workspace[(scope, workspaceId)] ?? 0;

  // 镜像共用展示，但请求仍随原工作区失效。
  static EndpointScope _owner(EndpointRouteKey key) {
    if (key.scope == EndpointScope.pluginHub) {
      if (key.operation.startsWith('manga/')) return EndpointScope.mangaSource;
      if (key.operation.startsWith('anime/')) return EndpointScope.animeBangumi;
    }
    return key.scope;
  }

  bool _current(EndpointRouteKey key) => !_disposed && key.networkGeneration == _network &&
      key.workspaceGeneration == workspaceGeneration(_owner(key), key.workspaceId);

  void onForegroundResumed() => onNetworkChanged();

  // 会话或授权整批换代时合并重绘，不发布选线事件。
  bool _pendingRefresh = false;
  void onBindingsChanged() {
    if (_disposed || _pendingRefresh) return;
    _pendingRefresh = true;
    scheduleMicrotask(() {
      _pendingRefresh = false;
      if (!_disposed) _changes.add(null);
    });
  }

  void onNetworkChanged() {
    if (_disposed) return;
    _network++;
    _invalidate();
  }

  void bumpWorkspaceGeneration(EndpointScope scope, String workspaceId) {
    if (_disposed) return;
    final id = (scope, workspaceId);
    if (!_workspace.containsKey(id) && _workspace.length >= capacity) {
      _workspace.clear();
      _network++; // 换代后才能复用已遗忘的工作区编号。
    }
    _workspace[id] = ++_serial;
    _catalogs.remove(scope);
    _cache.removeWhere((key, _) => _owner(key) == scope && key.workspaceId == workspaceId);
    _invalidate();
  }

  void _invalidate() {
    _halfOpen.removeWhere((key) => !_current(key));
    for (final job in _probes.values.toList()) {
      if (!_current(job.key)) _finish(job, _cancelled);
    }
    if (!_disposed) _changes.add(null);
  }

  void dispose() {
    if (_disposed) return;
    _disposed = true;
    _invalidate();
    _cache.clear();
    _selected.clear();
    _unverified.clear();
    unawaited(_changes.close());
    unawaited(_events.close());
  }

  // [人工决策-2026-12-30 14:11:46] 漫画和动漫共用本机镜像选择与展示快照。各签名域仍按操作独立熔断。
  final _mirrorLock = Lock();
  final Future<void> Function(String)? _writeMirror;
  final Future<String?> Function()? _readMirror;
  // 首次读取插件中心时再访问设备目录，应用启动和纯本机工具无需加载镜像偏好。
  late final Future<void> ready = _loadMirror(_readMirror);
  EndpointHubMirrorId? _preferred, _active, _failed;
  EndpointFailureClass? _failure;
  DateTime? _success;
  EndpointSelectionEvent? _mirrorSelection;
  final _catalogs = <EndpointScope, PluginCatalogStatus>{};

  @override
  PluginCatalogStatus? catalogStatus(Uri url) => switch (url.toString()) {
    kOfficialPluginHubMangaCatalogUrl => _catalogs[EndpointScope.mangaSource],
    kOfficialPluginHubAnimeCatalogUrl => _catalogs[EndpointScope.animeBangumi],
    _ => null,
  };

  // 不随普通健康读数淘汰。operation 含签名域，包和图标再按摘要区分。
  // 单镜像超过上限时保留末次失败，本次 Hub 生命周期内继续禁止手选。
  static const _verificationLimit = 1024;
  final _unverified = <EndpointHubMirrorId, Map<(String, String), _Reading>>{};

  void _verifyMirror(EndpointHubMirrorId mirror, _Reading item) {
    final key = item.key, sample = item.sample!;
    final resource = (key.operation, key.packageRevision);
    final pending = _unverified.putIfAbsent(mirror, () => {});
    if (pending.length > _verificationLimit) return;
    if (sample.status == EndpointHealthStatus.verificationFailed) {
      pending.remove(resource);
      pending[resource] = _Reading(key, item.label, item.host, item.order)
        ..sample = sample
        ..at = item.at
        ..sequence = item.sequence;
    } else if (sample.status == EndpointHealthStatus.available && sample.evidence == EndpointEvidenceLevel.contentVerified) {
      pending.remove(resource);
    }
  }

  @override
  EndpointHubMirrorId? get preferredMirror => _preferred;

  Future<void> _loadMirror(Future<String?> Function()? read) async {
    if (read == null) return;
    try {
      final id = await read();
      if (_disposed) return;
      _preferred = EndpointHubMirrorId.values.where((m) => m.name == id).firstOrNull;
      _changes.add(null);
    } catch (error, stack) {
      campusLog('[EndpointRouteHub] action=readMirror errorType=${error.runtimeType}\n$stack');
    }
  }

  EndpointRouteKey mirrorKey(EndpointHubMirrorId mirror, String operation, {
    String packageRevision = '', int authGeneration = 0, String? workspaceId, int? workspaceGeneration,
  }) => EndpointRouteKey(scope: EndpointScope.pluginHub, serviceId: 'pluginHub', groupId: 'mirrors',
      operation: operation, protocol: 'https', candidateId: mirror.name, packageRevision: packageRevision,
      workspaceId: workspaceId, workspaceGeneration: workspaceGeneration ?? 0,
      networkGeneration: _network, authGeneration: authGeneration);

  @override
  Future<void> selectMirror(EndpointHubMirrorId? mirror) => _mirrorLock.synchronized(() async {
    await ready;
    if (_disposed) throw StateError('工作区已关闭');
    final before = mirrorSnapshot;
    bool blocked() => mirror != null && (_unverified[mirror]?.isNotEmpty ?? false);
    if (blocked()) throw StateError('镜像校验未通过');
    await _writeMirror?.call(mirror?.name ?? 'auto');
    if (_disposed) return;
    if (blocked()) {
      // 等待落盘期间收到失败回报，持锁恢复原偏好，不发布此次手选。
      await _writeMirror?.call(_preferred?.name ?? 'auto');
      throw StateError('镜像校验未通过');
    }
    _preferred = mirror;
    final key = mirrorKey(mirror ?? _active ?? EndpointHubMirrorId.testingCf, 'selection');
    _mirrorSelection = _publish(key, before.currentCandidateId,
        mirror == null ? EndpointSelectionOrigin.auto : EndpointSelectionOrigin.manual);
  });

  EndpointSelectionEvent _publish(EndpointRouteKey key, String? previous, EndpointSelectionOrigin origin, [int? revision]) {
    final event = EndpointSelectionEvent(scope: key.scope, serviceId: key.serviceId, groupId: key.groupId,
        candidateId: key.candidateId, previousCandidateId: previous, origin: origin, selectionRevision: revision ?? ++_serial, at: _now);
    _events.add(event);
    _changes.add(null);
    return event;
  }

  /// 业务层确认写入后发布。先前发起的测速即使更晚完成也不能覆盖这次手选。
  void select(EndpointRouteKey key, {EndpointSelectionOrigin origin = EndpointSelectionOrigin.manual,
      String? previousCandidateId, int? selectionRevision}) {
    if (!_current(key) || key.scope == EndpointScope.pluginHub) return;
    final previous = _selected.remove(key.group);
    if (_selected.length >= capacity) _selected.remove(_selected.keys.first);
    _selected[key.group] = _publish(key, previousCandidateId ?? previous?.candidateId, origin, selectionRevision);
  }

  /// 首次绑定从持久偏好恢复，不发布事件，避免旧页面误收一次选线通知。
  void restoreSelection(EndpointRouteKey key, {
    required int selectionRevision, required EndpointSelectionOrigin origin,
  }) {
    if (!_current(key) || key.scope == EndpointScope.pluginHub) return;
    final previous = _selected[key.group];
    if (previous != null && previous.selectionRevision >= selectionRevision) return;
    _selected.remove(key.group);
    if (_selected.length >= capacity) _selected.remove(_selected.keys.first);
    _selected[key.group] = EndpointSelectionEvent(
      scope: key.scope, serviceId: key.serviceId, groupId: key.groupId,
      candidateId: key.candidateId, previousCandidateId: previous?.candidateId,
      origin: origin, selectionRevision: selectionRevision, at: _now,
    );
  }

  _Reading _touch(EndpointRouteKey key, [String? label, String? host]) {
    final existing = _cache.remove(key);
    if (_cache.length >= capacity) _cache.remove(_cache.keys.first);
    if (existing != null) return _cache[key] = existing;
    if (key.scope == EndpointScope.pluginHub) {
      final mirror = EndpointHubMirrorId.values.byName(key.candidateId);
      label ??= mirror.label;
      host ??= Uri.parse(mirror.baseUrl).host;
    }
    return _cache[key] = _Reading(key, label ?? key.candidateId, host ?? '', ++_serial);
  }

  /// 已授权但仍在服务端限流窗口内的图片可以读缓存，不派发新请求。
  bool isRateLimited(EndpointRouteKey key) {
    final item = _cache[key];
    return item?.sample?.failureClass == EndpointFailureClass.rateLimited &&
        (item?.cooldown?.isAfter(_now) ?? false);
  }

  bool tryBegin(EndpointRouteKey key) {
    if (!_current(key) || _halfOpen.contains(key)) return false;
    if (!_cache.containsKey(key)) return true;
    final until = _touch(key).cooldown;
    return until == null || !_now.isBefore(until) && _halfOpen.add(key);
  }

  void record(EndpointRouteKey key, {
    required int rttMs, EndpointEvidenceLevel evidence = EndpointEvidenceLevel.none,
    EndpointFailureClass failureClass = EndpointFailureClass.none, int? statusCode, DateTime? retryAfter,
    String? label, String? host, bool probing = false,
  }) {
    _halfOpen.remove(key);
    if (!_current(key) || failureClass == EndpointFailureClass.cancelled) return;
    final item = _touch(key, label, host);
    final now = _now;
    // 同时在途的封面和探测可能先后交付。旧成功或较短的 429 不应提前解封。
    if (key.scope == EndpointScope.animeBangumi && isRateLimited(key) &&
        (failureClass != EndpointFailureClass.rateLimited || retryAfter == null || !retryAfter.isAfter(item.cooldown!))) {
      if (probing) _changes.add(null);
      return;
    }
    final skipped = failureClass == EndpointFailureClass.localQueueExhausted;
    if (!skipped || item.at == null) {
      item.sample = EndpointObservation(evidence: evidence, failureClass: failureClass, statusCode: statusCode,
          retryAfter: retryAfter, rttMs: skipped ? null : rttMs);
    }
    if (!skipped) {
      item.at = now;
      item.sequence = ++_serial;
      if (failureClass.transient) {
        if (++item.failures >= 2) item.cooldown = now.add(Duration(seconds: min(600, 30 << min(5, item.failures - 2))));
      } else if (failureClass == EndpointFailureClass.none) {
        item.ewma = item.ewma == null ? rttMs.toDouble() : item.ewma! * .75 + rttMs * .25;
        item.failures = 0;
        item.cooldown = null;
      } else {
        item.failures = 0;
        item.cooldown = failureClass == EndpointFailureClass.rateLimited ? retryAfter : null;
      }
      if (key.scope == EndpointScope.pluginHub) {
        final mirror = EndpointHubMirrorId.values.byName(key.candidateId);
        _verifyMirror(mirror, item);
        if (!probing && (key.operation == 'manga/catalog' || key.operation == 'anime/catalog')) {
          final scope = _owner(key);
          _catalogs[scope] = (success: failureClass == EndpointFailureClass.none ? now : _catalogs[scope]?.success,
              mirror: mirror, failure: failureClass);
        }
        if (!probing && failureClass == EndpointFailureClass.none) {
          _active = mirror;
          _success = now;
        } else if (!probing) {
          _failure = failureClass;
          _failed = mirror;
        }
      }
    }
    _changes.add(null);
  }

  @override
  EndpointGroupSnapshot get mirrorSnapshot {
    unawaited(ready);
    return _snapshot(mirrorKey(EndpointHubMirrorId.testingCf, 'summary'), mirrors: true);
  }

  @override
  EndpointGroupSnapshot snapshot(EndpointRouteKey key, {String? currentCandidateId, String? label,
    Iterable<(String, String, String)>? declared,
  }) {
    if (_cache.containsKey(key)) _touch(key);
    return _snapshot(key, currentCandidateId: currentCandidateId, label: label, declared: declared);
  }

  EndpointGroupSnapshot _snapshot(EndpointRouteKey key, {bool mirrors = false, String? currentCandidateId,
    String? label, Iterable<(String, String, String)>? declared,
  }) {
    final now = _now;
    bool included(EndpointRouteKey other) => mirrors ? other.scope == EndpointScope.pluginHub : key.group == other.group;
    final rows = <String, _Reading>{};
    _Reading? last, best;
    final pluginHub = key.scope == EndpointScope.pluginHub;
    final selected = pluginHub ? _mirrorSelection : _selected[key.group];
    final current = pluginHub ? (_preferred ?? _active ?? EndpointHubMirrorId.testingCf).name :
        selected?.candidateId ?? currentCandidateId;
    for (final item in _cache.values) {
      if (!included(item.key)) continue;
      if (item.sequence > (last?.sequence ?? 0)) last = item;
      final id = item.key.candidateId;
      if (item.sequence >= (rows[id]?.sequence ?? 0)) rows[id] = item;
    }
    if (mirrors) {
      for (final entry in _unverified.entries) {
        if (entry.value.isNotEmpty) rows[entry.key.name] = entry.value.values.last;
      }
    }
    final probing = {for (final k in _probes.keys) if (included(k)) k.candidateId};
    for (final item in rows.values) {
      final sample = item.sample;
      if (sample == null || sample.status != EndpointHealthStatus.available || !_current(item.key) ||
          now.difference(item.at!) >= EndpointCandidateSnapshot.ttl ||
          sample.evidence.index < EndpointEvidenceLevel.protocolValid.index) {
        continue;
      }
      if (best == null || sample.evidence.index > best.sample!.evidence.index ||
          sample.evidence == best.sample!.evidence && (item.ewma! < best.ewma! ||
              item.ewma == best.ewma && item.key.candidateId == current)) {
        best = item;
      }
    }
    // 证据相同且当前线路可用时，推荐与自动切线共用同一速度门槛。
    final active = rows[current];
    if (best != null && active != null && best != active && _current(active.key) &&
        active.sample?.status == EndpointHealthStatus.available && active.sample!.evidence == best.sample!.evidence &&
        now.difference(active.at!) < EndpointCandidateSnapshot.ttl && !faster(active.sample!.rttMs!, best.sample!.rttMs!)) {
      best = null;
    }
    EndpointCandidateSnapshot candidate(String id, String label, String host) {
      final item = rows[id], busy = probing.contains(id);
      final sample = item?.sample;
      return EndpointCandidateSnapshot(candidateId: id, label: label, host: host,
          status: sample?.status ?? (busy ? EndpointHealthStatus.probing : EndpointHealthStatus.unknown),
          evidence: sample?.evidence ?? EndpointEvidenceLevel.none, isProbing: busy, probedAt: item?.at,
          rttMs: sample?.rttMs, statusCode: sample?.statusCode, retryAfter: sample?.retryAfter,
          failureClass: sample?.failureClass ?? EndpointFailureClass.none, isRecommended: item != null && best == item,
          invalidated: item != null && !_current(item.key));
    }
    return EndpointGroupSnapshot(scope: key.scope, serviceId: key.serviceId, groupId: key.groupId,
        currentKey: !mirrors && key.candidateId == current && _current(key) ? key : null,
        label: mirrors ? 'SuperXD 插件中心' : label ?? key.groupId, currentCandidateId: current,
        selectionOrigin: pluginHub && _preferred != null ? EndpointSelectionOrigin.manual : selected?.origin ?? EndpointSelectionOrigin.auto,
        selectionRevision: selected?.selectionRevision ?? 0,
        lastProbedAt: last?.at, lastSuccessAt: mirrors ? _success : null, activeMirrorId: mirrors ? _active : null,
        lastFailureClass: mirrors ? _failure : null, lastFailureMirrorId: mirrors ? _failed : null,
        candidates: mirrors ? [
          for (final mirror in EndpointHubMirrorId.values) candidate(mirror.name, mirror.label, Uri.parse(mirror.baseUrl).host),
        ] : [
          if (declared != null)
            for (final (id, name, host) in declared) candidate(id, name, host)
          else
            for (final r in rows.values.toList()..sort((a, b) => a.order.compareTo(b.order))) candidate(r.key.candidateId, r.label, r.host),
        ]);
  }

  /// 每个订阅者独立计时。最后一位离开时才中断请求，排队耗尽的候选不计为网络故障。
  Future<EndpointObservation> probe(EndpointRouteKey key, {
    required String host, required Duration budget,
    required Future<EndpointObservation> Function(Duration remaining, Future<void> cancel) run,
    Future<void>? cancel,
    bool autoSwitch = false,
    EndpointProbeProgress? progress,
  }) async {
    if (!_current(key)) return _cancelled;
    if (budget <= Duration.zero) return _skipped;
    final until = _now.add(budget);
    var job = _probes[key];
    if (job == null) {
      if (_probes.length >= capacity) return _skipped;
      if (!tryBegin(key)) return _cache[key]?.sample ?? _skipped;
      _touch(key, null, host);
      job = _Probe(key, host.toLowerCase(), run, progress)..revision = _selected[key.group]?.selectionRevision;
      _probes[key] = job;
      _changes.add(null);
    }
    final request = job;
    final ticket = _Subscriber(until);
    request.subscribers.add(ticket);
    ticket.timer = Timer(budget, () => _leave(request, ticket, request.expired));
    void stop(Object? _) => _leave(request, ticket, _cancelled);
    final subscription = cancel?.asStream().listen(stop, onError: stop);
    scheduleMicrotask(_drain);
    final sample = await ticket.result.future;
    if (subscription != null) await subscription.cancel();
    if (autoSwitch && sample.status == EndpointHealthStatus.available && _current(key) &&
        request.revision == _selected[key.group]?.selectionRevision) {
      _switchIfFaster(key);
    }
    return sample;
  }

  static bool faster(int before, int after) => before - after >= 80 && (before - after) * 5 >= before;

  void _switchIfFaster(EndpointRouteKey key) {
    final state = snapshot(key);
    final active = state.candidates.where((c) => c.candidateId == state.currentCandidateId).firstOrNull;
    final best = state.candidates.where((c) => c.isRecommended).firstOrNull;
    if (active == null || active.isStale(_now) || best?.candidateId != key.candidateId || active == best) return;
    if (!active.failureClass.transient) {
      if (active.status != EndpointHealthStatus.available || active.rttMs == null) return;
      if (!faster(active.rttMs!, best!.rttMs!)) return;
    }
    select(key, origin: EndpointSelectionOrigin.autoSwitched);
  }

  static const _timedOut = EndpointObservation(failureClass: EndpointFailureClass.timeout);

  void _leave(_Probe job, _Subscriber ticket, EndpointObservation reason) {
    if (!job.subscribers.remove(ticket)) return;
    if (job.subscribers.isEmpty) _finish(job, reason);
    ticket.complete(reason);
  }

  // 排队期间可能有订阅者退出或加入，派发时才计算存活者的最长剩余时长。
  Duration _remaining(_Probe job) {
    final now = _now;
    var remaining = Duration.zero;
    for (final ticket in job.subscribers.toList()) {
      final left = ticket.deadline.difference(now);
      if (left <= Duration.zero) {
        _leave(job, ticket, job.expired);
      } else if (left > remaining) {
        remaining = left;
      }
    }
    return remaining;
  }

  void _drain() {
    if (_disposed) return;
    for (final job in _probes.values.toList()) {
      if (_hosts.length >= 4) break;
      if (job.running || _hosts.contains(job.host)) continue;
      final remaining = _remaining(job);
      if (remaining == Duration.zero) continue;
      // 等待主机名额期间，另一条真实请求可能已收到限流。
      if (job.key.scope == EndpointScope.animeBangumi && isRateLimited(job.key)) {
        _finish(job, _cancelled);
        continue;
      }
      job.running = true;
      _hosts.add(job.host);
      unawaited(_execute(job, remaining));
    }
  }

  Future<void> _execute(_Probe job, Duration remaining) async {
    final watch = Stopwatch()..start();
    try {
      // 订阅超时只通知调用方并请求取消。即使传输仍在清理，也必须等原 Future 结束再让出槽位。
      final result = await job.run(remaining, job.stop.future);
      // 同步解码可能让定时器晚于传输结果执行，交付时按各自的绝对截止时间再筛一次。
      if (_remaining(job) > Duration.zero) _finish(job, result, watch.elapsedMilliseconds);
    } on TimeoutException {
      _finish(job, job.expired, watch.elapsedMilliseconds);
    } catch (error, stack) {
      if (!job.stop.isCompleted) {
        campusLog('[EndpointRouteHub] action=probe errorType=${error.runtimeType}\n$stack');
        _finish(job, const EndpointObservation(failureClass: EndpointFailureClass.corruptContent));
      }
    } finally {
      _hosts.remove(job.host);
      _drain();
    }
  }

  void _finish(_Probe job, EndpointObservation result, [int elapsed = 0]) {
    if (!identical(_probes[job.key], job)) return;
    _probes.remove(job.key);
    if (job.subscribers.isEmpty || result == _cancelled || result == _timedOut || result == _skipped) job.stop.complete();
    // 传输自己的截止也可能先于订阅计时器触发，沿用同一份派发与响应证据。
    if (result.failureClass.transient) result = job.progress?._transportFailure(result) ?? result;
    for (final ticket in job.subscribers) {
      ticket.complete(result);
    }
    job.subscribers.clear();
    record(job.key, rttMs: result.rttMs ?? elapsed, evidence: result.evidence, failureClass: result.failureClass,
        statusCode: result.statusCode, retryAfter: result.retryAfter, host: job.host, probing: true);
    if (!_disposed && result == _cancelled) _changes.add(null);
  }
}
