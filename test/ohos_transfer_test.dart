import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:superxd/toolbox/download/ohos_transfer.dart';
import 'package:superxd/toolbox/toolbox_models.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const channel = MethodChannel('superxd/ohos_download');
  final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;

  test('系统下载不接受本机与明文跳转，完成只进入现有文件核验流程', () async {
    final transfer = OhosTransfer();
    await transfer.initialize();
    addTearDown(transfer.close);
    Future<Object?> send(String name, Object args) async {
      final result = Completer<Object?>();
      await messenger.handlePlatformMessage(channel.name, channel.codec.encodeMethodCall(MethodCall(name, args)), (data) {
        result.complete(data == null ? null : channel.codec.decodeEnvelope(data));
      });
      return result.future;
    }
    Future<Object?> redirect(String value) => send('redirect', {'base': 'https://example.org/media', 'location': value});
    expect(await redirect('/next'), 'https://example.org/next');
    expect(await redirect('https://127.0.0.1/private'), isNull);
    expect(await redirect('http://example.org/file'), isNull);
    expect(await redirect('https://localhost/file'), isNull);
    final next = transfer.updates.first;
    await send('update', {'state': 'complete', 'id': 'sample', 'done': 200, 'size': 200});
    final result = await next;
    expect(result.state, ToolboxDownloadState.verifying);
    expect(result.progress, 1);
  });
}
