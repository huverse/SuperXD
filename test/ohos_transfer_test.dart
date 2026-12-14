import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:superxd/domain/campus_platform.dart';
import 'package:superxd/toolbox/download/ohos_transfer.dart';
import 'package:superxd/toolbox/download/toolbox_download_manager.dart';
import 'package:superxd/toolbox/toolbox_models.dart';

import 'toolbox_test_support.dart';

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

  group('鸿蒙系统传输恢复', () {
    late ToolboxFixture fixture;
    late ToolboxDownloadManager manager;
    late List<String> calls;

    Future<void> seed(String id, {bool expired = false, ToolboxDownloadState state = ToolboxDownloadState.downloading}) async {
      final now = DateTime.now().toUtc();
      final item = ToolboxDownload(
        id: id, toolId: 'short_video', kind: ToolboxDownloadKind.video, filename: '$id.part',
        createdAt: expired ? now.subtract(const Duration(days: 2)) : now, updatedAt: now, submitted: true,
        state: expired ? ToolboxDownloadState.cancelling : state,
      );
      await fixture.store.putDownload(item);
      await manager.file(item).writeAsBytes([1, 2, 3]);
    }

    setUp(() async {
      fixture = ToolboxFixture();
      await fixture.initialize();
      debugCampusOsOverride = CampusOs.ohos;
      calls = [];
      manager = ToolboxDownloadManager(
        store: fixture.store, transfer: OhosTransfer(), publisher: fixture.publisher,
        directory: fixture.manager.directory, resources: fixture.resources,
      );
    });

    tearDown(() async {
      messenger.setMockMethodCallHandler(channel, null);
      debugCampusOsOverride = null;
      await manager.close();
      await fixture.close();
    });

    test('单项临时查询失败保留文件，其他任务正常恢复，回前台只补查未确定的任务', () async {
      await seed('waiting');
      await seed('good');
      var down = true;
      messenger.setMockMethodCallHandler(channel, (call) async {
        final id = call.arguments['id'] as String;
        calls.add('${call.method}-$id');
        if (id == 'waiting' && down) throw PlatformException(code: 'TRANSFER_FAILED', details: 13400003);
        return {'id': id, 'state': 'paused'};
      });
      await manager.initialize();
      expect(manager.byId('good')!.state, ToolboxDownloadState.paused);
      expect(manager.byId('waiting')!.state, ToolboxDownloadState.downloading);
      expect(await manager.file(manager.byId('waiting')!).readAsBytes(), [1, 2, 3]);
      expect(calls, unorderedEquals(['lookup-waiting', 'lookup-good']));
      down = false;
      calls.clear();
      await manager.resume();
      await manager.resume();
      expect(calls, ['lookup-waiting']);
      expect(manager.byId('waiting')!.state, ToolboxDownloadState.paused);
    });

    test('暂停或继续途中退出，回前台按查询结果纠正旧记录，普通回调不能撤销暂停', () async {
      await seed('pausing', state: ToolboxDownloadState.pausing);
      await seed('paused', state: ToolboxDownloadState.paused);
      var down = true;
      messenger.setMockMethodCallHandler(channel, (call) async {
        final id = call.arguments['id'] as String;
        calls.add(call.method);
        if (down) throw PlatformException(code: 'TRANSFER_FAILED', details: 13400003);
        return {'id': id, 'state': id == 'paused' ? 'waiting' : 'running'};
      });
      await manager.initialize();
      await messenger.handlePlatformMessage(channel.name, channel.codec.encodeMethodCall(
        const MethodCall('update', {'id': 'paused', 'state': 'running'}),
      ), (_) {});
      await Future<void>.delayed(Duration.zero);
      expect(manager.byId('paused')!.state, ToolboxDownloadState.paused);
      down = false;
      await manager.resume();
      expect(manager.byId('pausing')!.state, ToolboxDownloadState.downloading);
      expect(manager.byId('paused')!.state, ToolboxDownloadState.queued);
      final saved = {for (final item in await fixture.store.downloads()) item.id: item.state};
      expect(saved['pausing'], ToolboxDownloadState.downloading);
      expect(saved['paused'], ToolboxDownloadState.queued);
      expect(calls, List.filled(4, 'lookup'));
    });

    test('补查与取消交错，迟到完成不能复活或导出已取消的任务', () async {
      await seed('pending');
      final started = Completer<void>(), response = Completer<void>();
      var down = true;
      messenger.setMockMethodCallHandler(channel, (call) async {
        calls.add(call.method);
        if (call.method != 'lookup') return null;
        if (down) throw PlatformException(code: 'TRANSFER_FAILED', details: 13400003);
        started.complete();
        await response.future;
        return {'id': 'pending', 'state': 'complete'};
      });
      await manager.initialize();
      down = false;
      final restoring = manager.resume();
      await started.future;
      await manager.cancel('pending');
      response.complete();
      await restoring;
      await manager.resume();
      expect(manager.byId('pending')!.state, ToolboxDownloadState.cancelled);
      expect(calls, ['lookup', 'lookup', 'cancel', 'forget']);
    });

    test('过期且处于取消中的任务失败时不拖累启动，保留给用户再取消', () async {
      await seed('expired', expired: true);
      messenger.setMockMethodCallHandler(channel, (call) async {
        calls.add(call.method);
        throw PlatformException(code: 'TRANSFER_FAILED', details: 13400003);
      });
      await manager.initialize();
      await manager.resume();
      expect(calls, ['cancel']);
      final item = manager.byId('expired')!;
      expect(item.state, ToolboxDownloadState.cancelling);
      expect(item.error, isNotNull);
      expect(await manager.file(item).readAsBytes(), [1, 2, 3]);
    });
  });
}
