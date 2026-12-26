import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:superxd_qjs/superxd_qjs.dart';
import 'package:superxd/domain/manga_models.dart';
import 'package:superxd/domain/manga_ports.dart';
import 'package:superxd/domain/manga_remote_models.dart';
import 'package:superxd/domain/network_policy.dart';
import 'package:superxd/gateway/manga/manga_script_arbiter.dart';
import 'package:superxd/local/manga_native_adapter.dart';

import 'manga_test_plugin_support.dart';

const _spin = '''
defineMangaSource({
  popular: (input, state) => {
    if (input.ms < 0) while (true) {}
    const until = Date.now() + input.ms;
    while (Date.now() < until) {}
    return {type:'Done', value:[__hexDecode("41"), state.page]};
  }
});
''';

Future<MangaScriptStepResult> _step(QuickJsMangaScriptArbiter arbiter, int ms, {MangaRequest? request}) =>
    arbiter.step(
      request ?? mangaLocalRequest(MangaPurpose.browse),
      MangaSourceKey(runtimeKind: MangaRuntimeKind.javascript, issuerOrInstance: 'test',
        packageId: 'example.test', stableKey: 'feed'),
      'popular', inputJson: jsonEncode({'ms': ms}), continuation: '{"page":3}',
    );

Future<QuickJsMangaScriptArbiter> _warmArbiter() async {
  final arbiter = QuickJsMangaScriptArbiter(_spin);
  addTearDown(arbiter.close);
  expect(await _step(arbiter, 0), isA<Done>());
  return arbiter;
}

Future<void> _waitUntilRunning() async {
  final watch = Stopwatch()..start();
  while (true) {
    final probe = FlutterQjs.acquireHostLease(priority: HostPriority.manga);
    if (probe == null) break;
    probe.release();
    if (watch.elapsed > const Duration(seconds: 2)) fail('漫画未进入计算');
    await Future<void>.delayed(const Duration(milliseconds: 2));
  }
  // 等待热 worker 进入 JS 循环，避免只验证取槽后、求值前的抢占。
  await Future<void>.delayed(const Duration(milliseconds: 15));
}

void main() {
  test('漫画单步计算 120ms 后仍可调用宿主助手', () async {
    final arbiter = await _warmArbiter();
    final result = await _step(arbiter, 120);
    expect(jsonDecode((result as Done).value), ['A', 3]);
  });

  test('死循环在 300ms 左右由原生预算中断，工作线程仍可复用', () async {
    final arbiter = await _warmArbiter();
    final watch = Stopwatch()..start();
    final result = await _step(arbiter, -1);
    watch.stop();
    expect((result as Fail).code, MangaErrorCode.budgetExceeded);
    expect(watch.elapsedMilliseconds, inInclusiveRange(280, 450));
    expect(await _step(arbiter, 0), isA<Done>());
  });

  test('教务在 120ms 内抢占运行中的漫画，两次交还后仍按原输入和续跑状态完成', () async {
    final arbiter = await _warmArbiter();
    final task = _step(arbiter, 200);
    for (var attempt = 0; attempt < 2; attempt++) {
      await _waitUntilRunning();
      const window = Duration(milliseconds: 120);
      final watch = Stopwatch()..start();
      final wait = FlutterQjs.beginPriorityWait(HostPriority.edu);
      HostExecutionLease? lease;
      try {
        while (watch.elapsed < window) {
          lease = FlutterQjs.acquireHostLease(priority: HostPriority.edu);
          if (lease != null) break;
          await Future<void>.delayed(const Duration(milliseconds: 2));
        }
        watch.stop();
        expect(lease, isNotNull);
        expect(watch.elapsed, lessThan(window));
      } finally {
        lease?.release();
        wait.end();
      }
    }
    expect(jsonDecode((await task as Done).value), ['A', 3]);
  });

  test('主动取消运行中的漫画不会重跑或误报计算超限', () async {
    final arbiter = await _warmArbiter();
    final request = mangaLocalRequest(MangaPurpose.browse);
    final task = _step(arbiter, -1, request: request);
    await _waitUntilRunning();
    await arbiter.cancel(request.requestId);
    expect((await task as Fail).code, MangaErrorCode.cancelled);
  });

  final decrypt = MangaImageDecryptSpec.fromJson({'algorithm': 'aes-cbc', 'key': '合成测试', 'ivPrefixBytes': 16});
  final package = MangaTestFeedPlugin.buildPackage();
  final manifest = package.manifest;
  final target = manifest.network.singleWhere((rule) => rule.purpose == 'image').origin.resolve('/page');

  Future<Uint8List> read(http.Response response, {bool declared = true}) async {
    final executor = MangaScriptExecutor(
      network: const OnlineNetworkPolicy(),
      client: MockClient((request) async {
        expect(request.url, target);
        expect(request.headers.toString(), isNot(contains('合成测试')));
        return response;
      }),
    );
    try {
      return await executor.image(
        mangaLocalRequest(MangaPurpose.read),
        package,
        manifest.sources.single,
        target,
        decrypt: declared ? decrypt : null,
      );
    } finally {
      await executor.close();
    }
  }

  final corrupt = throwsA(isA<MangaRemoteException>().having((e) => e.code, 'code', MangaErrorCode.corrupt));

  test('带解密声明时 CDN 返回的 JPEG、PNG、WebP、GIF 在网关逐字节透传', () async {
    final gif = base64Decode('R0lGODlhAQABAIAAAAAAAP///ywAAAAAAQABAAACAUwAOw==');
    for (final data in [
      for (final type in ['jpg', 'png', 'webp']) await File('test/fixtures/manga_native/page.$type').readAsBytes(),
      gif,
    ]) {
      expect(await read(http.Response.bytes(data, 200)), data);
    }
    await expectLater(read(http.Response.bytes(gif, 200), declared: false), corrupt);
  });

  test('拒绝截断密文、错误填充和解密后的非图片，保留验证页及授权错误', () async {
    // OpenSSL AES-256-CBC，IV 为 00 至 0f，明文为 synthetic text。
    final text = base64Decode('AAECAwQFBgcICQoLDA0ODytq30Pl9b/M7UiN9vWq1pM=');
    for (final (response, code) in [
      (http.Response.bytes(text.sublist(1), 200), MangaErrorCode.corrupt),
      (http.Response.bytes(text, 200), MangaErrorCode.corrupt),
      (http.Response.bytes(Uint8List(32), 200), MangaErrorCode.corrupt),
      (http.Response('<html>challenge</html>', 200), MangaErrorCode.challengeRequired),
      (http.Response('', 401), MangaErrorCode.unauthorized),
    ]) {
      await expectLater(read(response), throwsA(isA<MangaRemoteException>().having((e) => e.code, 'code', code)));
    }
  });
}
