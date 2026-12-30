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

  test('镜像校验失败独立于健康缓存，仅同签名域、用途和资源重新核验才能解除', () async {
    final shared = EndpointRouteHub(capacity: 1);
    addTearDown(shared.dispose);
    const mirror = EndpointHubMirrorId.cdn;
    final manga = shared.mirrorKey(mirror, 'manga/catalog');
    final icon = shared.mirrorKey(mirror, 'anime/icon', packageRevision: 'a');
    final other = shared.mirrorKey(mirror, 'anime/icon', packageRevision: 'b');
    void reject(EndpointRouteKey key) => shared.record(key, rttMs: 50, failureClass: EndpointFailureClass.signatureOrHashInvalid);
    void verify(EndpointRouteKey key) => shared.record(key, rttMs: 10, evidence: EndpointEvidenceLevel.contentVerified);
    EndpointHealthStatus status() => shared.mirrorSnapshot.candidates[mirror.index].status;
    reject(manga);
    verify(icon);
    expect(shared.snapshot(icon).candidates.single.status, EndpointHealthStatus.available);
    expect(status(), EndpointHealthStatus.verificationFailed);
    await expectLater(shared.selectMirror(mirror), throwsStateError);
    shared.record(manga, rttMs: 8, evidence: EndpointEvidenceLevel.connectivity);
    expect(status(), EndpointHealthStatus.verificationFailed);
    reject(icon);
    verify(manga);
    verify(other);
    verify(shared.mirrorKey(mirror, 'anime/package', packageRevision: 'a'));
    expect(status(), EndpointHealthStatus.verificationFailed);
    await expectLater(shared.selectMirror(mirror), throwsStateError);
    verify(icon);
    expect(status(), EndpointHealthStatus.available);
    await shared.selectMirror(mirror);
    expect(shared.preferredMirror, mirror);
  });

  test('镜像偏好写入期间收到验签失败，恢复前值且不发布此次手选', () async {
    final writing = Completer<void>(), release = Completer<void>();
    var saved = 'cdn';
    final shared = EndpointRouteHub(readMirror: () async => saved, writeMirror: (id) async {
      if (id == 'pages') {
        writing.complete();
        await release.future;
      }
      saved = id;
    });
    addTearDown(shared.dispose);
    const mirror = EndpointHubMirrorId.pages;
    final pending = shared.selectMirror(mirror);
    await writing.future;
    shared.record(shared.mirrorKey(mirror, 'manga/catalog'), rttMs: 1, failureClass: EndpointFailureClass.corruptContent);
    release.complete();
    await expectLater(pending, throwsStateError);
    expect(saved, 'cdn');
    expect(shared.preferredMirror, EndpointHubMirrorId.cdn);
    expect(shared.mirrorSnapshot.selectionRevision, 0);
  });

  test('镜像回报仅在原工作区代次生效，不影响另一签名域', () {
    const mirror = EndpointHubMirrorId.cdn;
    final manga = hub.mirrorKey(mirror, 'manga/catalog', workspaceId: 'ws');
    final anime = hub.mirrorKey(mirror, 'anime/icon', workspaceId: 'ws');
    hub.bumpWorkspaceGeneration(EndpointScope.animeBangumi, 'ws');
    hub.record(manga, rttMs: 2, evidence: EndpointEvidenceLevel.contentVerified);
    hub.record(anime, rttMs: 1, failureClass: EndpointFailureClass.corruptContent);
    expect(hub.tryBegin(anime), isFalse);
    expect(hub.tryBegin(manga), isTrue);
    expect(hub.mirrorSnapshot.candidates[mirror.index].status, EndpointHealthStatus.available);
    expect(hub.mirrorSnapshot.lastFailureClass, isNull);
    final current = hub.mirrorKey(mirror, 'anime/icon', workspaceId: 'ws',
        workspaceGeneration: hub.workspaceGeneration(EndpointScope.animeBangumi, 'ws'));
    expect(hub.tryBegin(current), isTrue);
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

  testWidgets('短订阅和最后一位订阅到期都保留已收拒绝证据，最后才中断传输', (tester) async {
    for (final (status, challenge, failure) in [
      (401, false, EndpointFailureClass.authRejected),
      (403, false, EndpointFailureClass.authRejected),
      (429, false, EndpointFailureClass.rateLimited),
      (200, true, EndpointFailureClass.challengeRequired),
    ]) {
      final key = _key('site$status');
      final progress = EndpointProbeProgress();
      var cancelled = false;
      final retry = status == 429 ? now.add(const Duration(seconds: 30)) : null;
      final short = hub.probe(key, host: 'host', budget: const Duration(seconds: 1), progress: progress,
          run: (_, stop) async {
        progress.sending();
        progress.received(status, challenge: challenge, rttMs: 30, retryAfter: retry);
        await stop;
        cancelled = true;
        return _ok;
      });
      final long = hub.probe(key, host: 'host', budget: const Duration(seconds: 2),
          run: (_, _) async => fail('同键探测应合并'));
      await tester.pump();
      await tester.pump(const Duration(seconds: 1));
      expect((await short).failureClass, failure);
      expect(cancelled, isFalse);
      await tester.pump(const Duration(seconds: 1));
      expect((await long).failureClass, failure);
      expect(cancelled, isTrue);
      final row = hub.snapshot(key).candidates.singleWhere((item) => item.candidateId == key.candidateId);
      expect((row.failureClass, row.statusCode, row.rttMs, row.retryAfter), (failure, status, 30, retry));
    }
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

  test('同站排队期间真实取图触发限流，待发探测停止且保留冷却', () async {
    final locked = Completer<void>();
    final started = Completer<void>();
    const host = 'lain.bgm.tv';
    final busy = hub.probe(_key('other'), host: host, budget: _budget, run: (_, _) async {
      started.complete();
      await locked.future;
      return _ok;
    });
    await started.future;
    const key = EndpointRouteKey(
      scope: EndpointScope.animeBangumi, serviceId: 'bangumi', operation: 'cover',
      protocol: 'https', groupId: 'cover', candidateId: 'lain', networkGeneration: 0,
    );
    var sent = false;
    final waiting = hub.probe(key, host: host, budget: _budget, run: (_, _) async {
      sent = true;
      return _ok;
    });
    hub.record(key, rttMs: 15, failureClass: EndpointFailureClass.rateLimited, retryAfter: hub.retryAt(null));
    locked.complete();
    await busy;
    expect((await waiting).failureClass, EndpointFailureClass.cancelled);
    expect(sent, isFalse);
    expect(hub.snapshot(key).candidates.single.cooling(now), isTrue);
    hub.onNetworkChanged();
    expect(hub.snapshot(key).candidates.single.cooling(now), isFalse);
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

  testWidgets('两批四主机，首批超时立即通知并取消，底层清理完毕后才允许下一批发送', (tester) async {
    final release = List.generate(4, (_) => Completer<void>());
    final done = Completer<void>();
    final hosts = <String, int>{};
    var calls = 0, cancelled = 0, running = 0, peak = 0, hostPeak = 0;
    List<Future<EndpointObservation>> batch(int index) => [
      for (var i = 0; i < 4; i++)
        hub.probe(_key('$i'), host: 'host$i', budget: Duration(milliseconds: index == 0 ? 100 : 700),
            run: (_, cancel) async {
          calls++;
          final count = hosts.update('host$i', (value) => value + 1, ifAbsent: () => 1);
          running++;
          if (running > peak) peak = running;
          if (count > hostPeak) hostPeak = count;
          if (index == 0) {
            await cancel;
            cancelled++;
            await release[i].future;
          } else {
            await done.future;
          }
          hosts['host$i'] = count - 1;
          running--;
          return _ok;
        }),
    ];
    final first = batch(0);
    await tester.pump();
    expect(calls, 4);
    await tester.pump(const Duration(milliseconds: 100));
    expect((await Future.wait(first)).map((r) => r.failureClass), everyElement(EndpointFailureClass.timeout));
    expect((cancelled, running, calls), (4, 4, 4));
    final second = batch(1);
    await tester.pump();
    expect(calls, 4);
    for (var i = 0; i < release.length; i++) {
      release[i].complete();
      await tester.pump();
      expect(calls, 5 + i);
    }
    done.complete();
    await tester.pump();
    expect(await Future.wait(second), everyElement(_ok));
    expect((peak, hostPeak, running), (4, 1, 0));
  });

  for (final cancelFirst in [false, true]) {
    test('派发后长预算加入，短预算${cancelFirst ? '取消' : '超时'}不影响同键传输', () async {
      var calls = 0, cancellations = 0;
      final stop = Completer<void>();
      Future<EndpointObservation> subscribe(int ms, [Future<void>? cancel]) => hub.probe(
        _key('a'), host: 'host', budget: Duration(milliseconds: ms), cancel: cancel, run: (_, abort) async {
          calls++;
          unawaited(abort.then<void>((_) => cancellations++));
          await Future<void>.delayed(const Duration(milliseconds: 250));
          return _ok;
        },
      );
      final first = subscribe(100, stop.future);
      await Future<void>.delayed(Duration.zero);
      expect(calls, 1);
      final second = subscribe(700);
      if (cancelFirst) stop.complete();
      expect((await first).failureClass, cancelFirst ? EndpointFailureClass.cancelled : EndpointFailureClass.timeout);
      expect(hub.snapshot(_key('a')).candidates.single.probedAt, isNull);
      expect(await second, _ok);
      expect((calls, cancellations), (1, 0));
      expect(hub.snapshot(_key('a')).candidates.single.status, EndpointHealthStatus.available);
    });
  }

  test('计时器尚未执行但传输完成时已过短截止，只交付给长预算订阅者', () async {
    final gate = Completer<EndpointObservation>();
    Future<EndpointObservation> subscribe(int milliseconds) => hub.probe(
      _key('a'), host: 'host', budget: Duration(milliseconds: milliseconds), run: (_, _) => gate.future,
    );
    final short = subscribe(100), long = subscribe(700);
    await Future<void>.delayed(Duration.zero);
    now = now.add(const Duration(milliseconds: 200));
    gate.complete(_ok);
    expect((await short).failureClass, EndpointFailureClass.timeout);
    expect(await long, _ok);
  });

  test('同键排队按仍存活的最长截止预算派发，已取消和超时的订阅者均不计入', () async {
    final gate = Completer<EndpointObservation>(), stop = Completer<void>();
    final waiting = hub.probe(_key('a'), host: 'host', budget: _budget, run: (_, _) => gate.future);
    Duration? left;
    Future<EndpointObservation> subscribe(int ms, [Future<void>? cancel]) => hub.probe(
      _key('b'), host: 'host', budget: Duration(milliseconds: ms), cancel: cancel, run: (remaining, _) async {
        left = remaining;
        return _ok;
      },
    );
    final short = subscribe(100), normal = subscribe(700), long = subscribe(900, stop.future);
    await Future<void>.delayed(Duration.zero);
    stop.complete();
    expect((await long).failureClass, EndpointFailureClass.cancelled);
    now = now.add(const Duration(milliseconds: 200));
    gate.complete(_ok);
    expect(await waiting, _ok);
    expect((await short).failureClass, EndpointFailureClass.localQueueExhausted);
    expect(await normal, _ok);
    expect(left, const Duration(milliseconds: 500));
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
      final state = hub.snapshot(active);
      expect(state.currentCandidateId, change ? 'b' : 'a');
      expect(state.candidates.singleWhere((r) => r.candidateId == 'b').isRecommended, change);
    });
  }

  test('同级证据只快 1ms 不推荐，更强证据与真实故障不受速度门槛限制', () {
    final active = _key('a'), candidate = _key('b');
    hub.select(active);
    hub.record(active, rttMs: 400, evidence: EndpointEvidenceLevel.protocolValid);
    bool recommended() => hub.snapshot(active).candidates.singleWhere((row) => row.candidateId == 'b').isRecommended;
    hub.record(candidate, rttMs: 399, evidence: EndpointEvidenceLevel.protocolValid);
    expect(recommended(), isFalse);
    hub.record(candidate, rttMs: 500, evidence: EndpointEvidenceLevel.contentVerified);
    expect(recommended(), isTrue);
    hub.record(active, rttMs: 400, failureClass: EndpointFailureClass.transportError);
    hub.record(candidate, rttMs: 501, evidence: EndpointEvidenceLevel.protocolValid);
    expect(recommended(), isTrue);
  });

  test('首次绑定静默恢复最新选线及修订，不覆盖更晚的手选', () async {
    final events = <EndpointSelectionEvent>[];
    final subscription = hub.selections.listen(events.add);
    addTearDown(subscription.cancel);
    final active = _key('a');
    hub.restoreSelection(active, selectionRevision: 9, origin: EndpointSelectionOrigin.manual);
    hub.restoreSelection(_key('b'), selectionRevision: 8, origin: EndpointSelectionOrigin.autoSwitched);
    expect(hub.snapshot(active).currentCandidateId, 'a');
    expect(hub.snapshot(active).selectionRevision, 9);
    expect(hub.snapshot(active).selectionOrigin, EndpointSelectionOrigin.manual);
    hub.select(_key('c'), selectionRevision: 10);
    hub.restoreSelection(active, selectionRevision: 10, origin: EndpointSelectionOrigin.autoSwitched);
    expect(hub.snapshot(active).currentCandidateId, 'c');
    expect(hub.snapshot(active).selectionRevision, 10);
    await Future<void>.delayed(Duration.zero);
    expect(events.single.candidateId, 'c');
  });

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
