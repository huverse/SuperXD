import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:superxd/toolbox/life/life_http_brake.dart';

void main() {
  const host = 'service.example';

  test('手动重试只跳过点击前的拦截，同时段自动请求仍冷却，新拦截立即生效', () async {
    final brake = LifeHttpBrake();
    final previous = brake.observe(host, 403)!;
    final resume = Completer<void>();
    final manual = LifeHttpBrake.manualRetry(() async {
      expect(brake.blockedUntil(host), isNull);
      await resume.future;
      brake.observe(host, 200);
      return brake.blockedUntil(host);
    });
    expect(brake.blockedUntil(host), previous);
    expect(brake.blockedStatus(host), 403);
    final next = brake.observe(host, 429)!;
    resume.complete();
    expect(await manual, next);
    expect(brake.blockedStatus(host), 429);
    expect(brake.blockedUntil('other.example'), isNull);
  });

  test('仅手动重试收到 HTTP 200 能为查单解除该域名的旧冷却', () async {
    final brake = LifeHttpBrake();
    final previous = brake.observe(host, 403)!;
    brake.observe('other.example', 405);
    brake.observe(host, 200);
    expect(brake.blockedUntil(host), previous);
    await LifeHttpBrake.manualRetry(() async => brake.observe(host, 502));
    expect(brake.blockedUntil(host), previous);
    await LifeHttpBrake.manualRetry(() async => brake.observe(host, 200));
    expect(brake.blockedUntil(host), isNull);
    expect(brake.blockedStatus(host), isNull);
    expect(brake.blockedStatus('other.example'), 405);
  });

  test('手动操作成功或抛错后，延后的后台回调沿用原冷却', () async {
    for (final fail in [false, true]) {
      final brake = LifeHttpBrake();
      final previous = brake.observe(host, 405)!;
      final resume = Completer<void>();
      late Future<DateTime?> background;
      final manual = LifeHttpBrake.manualRetry(() async {
        await Future<void>.value();
        expect(brake.blockedUntil(host), isNull);
        background = resume.future.then((_) => brake.blockedUntil(host));
        if (fail) throw StateError('模拟失败');
        return 42;
      });
      if (fail) {
        await expectLater(manual, throwsStateError);
      } else {
        expect(await manual, 42);
      }
      resume.complete();
      expect(await background, previous);
    }
  });
}
