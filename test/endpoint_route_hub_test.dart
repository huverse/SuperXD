import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:superxd/domain/endpoint_route.dart';
import 'package:superxd/gateway/endpoint_route_hub.dart';

EndpointRouteKey _key(String id, {int network = 0, int workspace = 0, int auth = 0, String package = 'sha',
    int configuration = 0, String operation = 'list', String protocol = 'api'}) => EndpointRouteKey(
  scope: EndpointScope.mangaSource, workspaceId: 'workspace', serviceId: 'source', operation: operation,
  protocol: protocol, groupId: 'site', candidateId: id, networkGeneration: network, workspaceGeneration: workspace,
  authGeneration: auth, packageRevision: package, configurationRevision: configuration,
);

const _budget = Duration(seconds: 6);
const _ok = EndpointObservation(evidence: EndpointEvidenceLevel.protocolValid, rttMs: 300, statusCode: 200);

void main() {
  late EndpointRouteHub hub;
  late DateTime now;
  setUp(() {
    now = DateTime.utc(2026);
    hub = EndpointRouteHub(clock: () => now);
  });
  tearDown(() => hub.dispose());

  test('推荐须协议有效，内容核验优先，慢线路可达，过期保留读数', () {
    final key = _key('site');
    hub.record(key, rttMs: 1, evidence: EndpointEvidenceLevel.connectivity);
    expect(hub.snapshot(key).candidates.single.isRecommended, isFalse);
    hub.record(_key('two'), rttMs: 300, evidence: EndpointEvidenceLevel.protocolValid);
    hub.record(_key('three'), rttMs: 950, evidence: EndpointEvidenceLevel.contentVerified);
    final rows = hub.snapshot(key).candidates;
    expect(rows.map((r) => r.isSlow), [false, true, true]);
    expect(rows.singleWhere((r) => r.isRecommended).candidateId, 'three');
    expect(rows.last.status, EndpointHealthStatus.available);
    expect(rows.clear, throwsUnsupportedError);
    now = now.add(const Duration(minutes: 10));
    final stale = hub.snapshot(key).candidates;
    expect(stale.last.isStale(now), isTrue);
    expect(stale.last.rttMs, 950);
    expect(stale.any((r) => r.isRecommended), isFalse);
  });

  test('按完整业务键隔离，最近使用的候选保留在有界缓存中', () {
    final small = EndpointRouteHub(capacity: 2);
    addTearDown(small.dispose);
    final key = _key('a');
    small.record(key, rttMs: 12);
    for (final variant in [_key('a', auth: 1), _key('a', package: 'new'), _key('a', configuration: 1),
        _key('a', operation: 'image'), _key('a', protocol: 'html'), _key('a', workspace: 1)]) {
      expect(small.snapshot(variant).candidates, isEmpty);
    }
    small.record(_key('b'), rttMs: 15);
    expect(small.tryBegin(_key('a')), isTrue);
    small.record(_key('c'), rttMs: 16);
    expect(small.snapshot(key).candidates.map((r) => r.candidateId), ['a', 'c']);
  });

  test('两仓共用本机选择和镜像读数，熔断与候选证据按操作分开', () async {
    final shared = EndpointRouteHub(readMirror: () async => 'cdn', writeMirror: (id) async {
      if (id == 'pages') throw StateError('保存失败');
    });
    addTearDown(shared.dispose);
    await shared.ready;
    final manga = shared.mirrorKey(EndpointHubMirrorId.cdn, 'manga/catalog');
    final anime = shared.mirrorKey(EndpointHubMirrorId.cdn, 'anime/catalog');
    expect(shared.mirrorSnapshot.selectionOrigin, EndpointSelectionOrigin.manual);
    shared.record(manga, rttMs: 20, evidence: EndpointEvidenceLevel.contentVerified);
    expect(shared.snapshot(anime).candidates, isEmpty);
    expect(shared.mirrorSnapshot.activeMirrorId, EndpointHubMirrorId.cdn);
    shared.record(anime, rttMs: 20, failureClass: EndpointFailureClass.timeout);
    shared.record(anime, rttMs: 20, failureClass: EndpointFailureClass.timeout);
    expect(shared.tryBegin(anime), isFalse);
    expect(shared.tryBegin(manga), isTrue);
    expect(shared.mirrorSnapshot.lastFailureClass, EndpointFailureClass.timeout);
    await expectLater(shared.selectMirror(EndpointHubMirrorId.pages), throwsStateError);
    expect(shared.preferredMirror, EndpointHubMirrorId.cdn);
    await shared.selectMirror(null);
    expect(shared.preferredMirror, isNull);
    expect(shared.mirrorSnapshot.selectionOrigin, EndpointSelectionOrigin.auto);
  });

  test('复测等候和取消时保留旧读数，排队用完预算无失败记录', () async {
    final key = _key('a');
    hub.record(key, rttMs: 72, evidence: EndpointEvidenceLevel.protocolValid);
    final cancel = Completer<void>();
    final pending = hub.probe(key, host: 'host', budget: _budget, cancel: cancel.future, run: (_, stop) async {
      await stop;
      return _ok;
    });
    final row = hub.snapshot(key).candidates.single;
    expect(row.isProbing, isTrue);
    expect(row.rttMs, 72);
    cancel.complete();
    expect((await pending).failureClass, EndpointFailureClass.cancelled);
    final skipped = await hub.probe(key, host: 'host', budget: Duration.zero, run: (_, _) async => _ok);
    expect(skipped.failureClass, EndpointFailureClass.localQueueExhausted);
    expect(hub.snapshot(key).candidates.single.rttMs, 72);
    expect(hub.snapshot(key).candidates.single.isProbing, isFalse);
  });

  test('两次临时故障熔断，半开只放一条，失败延长冷却，取消和本地限制不熔断', () {
    final key = _key('a');
    void fail(EndpointFailureClass failure) => hub.record(key, rttMs: 2, failureClass: failure);
    for (final failure in [EndpointFailureClass.cancelled, EndpointFailureClass.localQueueExhausted, EndpointFailureClass.policyDenied]) {
      fail(failure);
      fail(failure);
      expect(hub.tryBegin(key), isTrue);
    }
    fail(EndpointFailureClass.transportError);
    expect(hub.tryBegin(key), isTrue);
    fail(EndpointFailureClass.timeout);
    expect(hub.tryBegin(key), isFalse);
    now = now.add(const Duration(seconds: 30));
    expect(hub.tryBegin(key), isTrue);
    expect(hub.tryBegin(key), isFalse);
    fail(EndpointFailureClass.cancelled);
    expect(hub.tryBegin(key), isTrue);
    fail(EndpointFailureClass.serverTransient);
    now = now.add(const Duration(seconds: 59));
    expect(hub.tryBegin(key), isFalse);
    now = now.add(const Duration(seconds: 1));
    expect(hub.tryBegin(key), isTrue);
    hub.record(key, rttMs: 10);
    expect(hub.tryBegin(key), isTrue);
    hub.record(key, rttMs: 50, failureClass: EndpointFailureClass.rateLimited, retryAfter: now.add(_budget));
    expect(hub.tryBegin(key), isFalse);
  });

  test('全局四路、同主机一路，忙主机不阻塞后续其他主机', () async {
    final gate = Completer<void>();
    final running = <String>{};
    var calls = 0;
    final results = [
      for (final (i, host) in ['a','A','b','c','d','e'].indexed)
        hub.probe(_key('$i'), host: host, budget: _budget, run: (remaining, cancel) async {
          calls++;
          expect(running.add(host.toLowerCase()), isTrue);
          expect(running.length, lessThanOrEqualTo(4));
          await gate.future;
          running.remove(host.toLowerCase());
          return _ok;
        }),
    ];
    await Future<void>.delayed(Duration.zero);
    expect(running, {'a', 'b', 'c', 'd'});
    gate.complete();
    expect(await Future.wait(results), everyElement(_ok));
    expect(calls, 6);
  });

  test('排队前计时，传入剩余时长；未发送不记超时', () async {
    final gate = Completer<EndpointObservation>();
    final first = hub.probe(_key('a'), host: 'host', budget: _budget, run: (_, _) => gate.future);
    Duration? left;
    final second = hub.probe(_key('b'), host: 'host', budget: _budget, run: (remaining, _) async {
      left = remaining;
      return _ok;
    });
    final last = hub.probe(_key('c'), host: 'host', budget: const Duration(seconds: 1), run: (_, _) => throw StateError('未发送'));
    await Future<void>.delayed(Duration.zero);
    now = now.add(const Duration(seconds: 2));
    gate.complete(_ok);
    await Future.wait([first, second]);
    expect(left, const Duration(seconds: 4));
    expect((await last).failureClass, EndpointFailureClass.localQueueExhausted);
    expect(hub.snapshot(_key('c')).candidates.last.status, EndpointHealthStatus.unknown);
  });

  test('相同键合并，只有最后一个订阅者退出才中断底层传输', () async {
    final first = Completer<void>(), second = Completer<void>();
    var calls = 0, aborts = 0;
    Future<EndpointObservation> subscribe(Completer<void> stop) => hub.probe(
      _key('a'), host: 'host', budget: _budget, cancel: stop.future, run: (_, abort) async {
        calls++;
        await abort;
        aborts++;
        return _ok;
      },
    );
    final one = subscribe(first), two = subscribe(second);
    await Future<void>.delayed(Duration.zero);
    expect(calls, 1);
    first.complete();
    expect((await one).failureClass, EndpointFailureClass.cancelled);
    expect(aborts, 0);
    second.complete();
    expect((await two).failureClass, EndpointFailureClass.cancelled);
    expect(aborts, 1);
    expect(hub.snapshot(_key('a')).candidates.single.probedAt, isNull);
  });

  for (final (before, after, change) in [(400, 320, true), (300, 221, false), (500, 410, false)]) {
    test('自动切线须同时满足 80ms 和 20% · $before 到 $after', () async {
      final active = _key('a');
      hub.select(active);
      hub.record(active, rttMs: before, evidence: EndpointEvidenceLevel.protocolValid);
      await hub.probe(_key('b'), host: 'host', budget: _budget, autoSwitch: true, run: (_, _) async =>
          EndpointObservation(rttMs: after, evidence: EndpointEvidenceLevel.protocolValid));
      expect(hub.snapshot(active).currentCandidateId, change ? 'b' : 'a');
    });
  }

  test('手选修订防止同值回切后旧探测覆盖', () async {
    final key = _key('a');
    hub.select(key);
    hub.record(key, rttMs: 620, evidence: EndpointEvidenceLevel.protocolValid);
    final pending = hub.probe(_key('b'), host: 'host', budget: _budget, autoSwitch: true, run: (_, _) async => _ok);
    hub.select(_key('c'));
    final event = hub.selections.first;
    hub.select(key);
    final saved = await event;
    await pending;
    expect(saved.previousCandidateId, 'c');
    expect(hub.snapshot(key).currentCandidateId, 'a');
    expect(hub.snapshot(key).selectionRevision, saved.selectionRevision);
  });

  test('网络和工作区换代丢弃迟到结果，恢复前台标记旧读数，关闭取消在途任务', () async {
    final key = _key('a');
    hub.record(key, rttMs: 91);
    final changed = hub.changes.first;
    hub.onForegroundResumed();
    await changed;
    expect(hub.snapshot(key).candidates.single.isStale(now), isTrue);
    hub.record(key, rttMs: 10);
    expect(hub.snapshot(key).candidates.single.rttMs, 91);
    hub.onNetworkChanged();
    final next = _key('a', network: hub.networkGeneration);
    final pending = hub.probe(next, host: 'host', budget: _budget, run: (_, stop) async {
      await stop;
      return _ok;
    });
    await Future<void>.delayed(Duration.zero);
    hub.bumpWorkspaceGeneration(EndpointScope.mangaSource, 'workspace');
    expect((await pending).failureClass, EndpointFailureClass.cancelled);
    expect(hub.tryBegin(next), isFalse);
    expect(hub.snapshot(next).candidates, isEmpty);
  });
}
