import 'dart:async';

import 'package:flutter/services.dart';

import 'package:superxd/domain/campus_log.dart';
import 'package:superxd/toolbox/toolbox_models.dart';
import 'package:superxd/toolbox/toolbox_url.dart';

// 系统只管理到应用沙箱的传输。核验、导出、清理仍由 ToolboxDownloadManager 统一执行。
class OhosTransfer implements ToolboxTransfer {
  static const _channel = MethodChannel('superxd/ohos_download');
  final _updates = StreamController<ToolboxTransferUpdate>.broadcast();
  final _started = <String, Stopwatch>{};

  @override
  Stream<ToolboxTransferUpdate> get updates => _updates.stream;

  Future<T?> _invoke<T>(String method, String id, {Uri? url}) =>
      _channel.invokeMethod<T>(method, {'id': id, if (url != null) 'url': url.toString()}).timeout(const Duration(seconds: 30));

  @override
  Future<void> initialize() async {
    _channel.setMethodCallHandler((call) async {
      if (_updates.isClosed) return null;
      final args = call.arguments;
      if (args is! Map) return null;
      if (call.method == 'redirect') {
        try {
          final base = toolboxPublicUrl(args['base'] as String, httpsOnly: true);
          final target = base.resolve(args['location'] as String);
          return toolboxPublicUrl(target.toString(), httpsOnly: true).toString();
        } catch (_) {
          return null;
        }
      }
      if (call.method == 'update') _updates.add(_decode(args));
      return null;
    });
  }

  ToolboxTransferUpdate _decode(Map<Object?, Object?> input) {
    final id = input['id']! as String;
    final state = switch (input['state']) {
      'running' => ToolboxDownloadState.downloading,
      'waiting' => ToolboxDownloadState.queued,
      'paused' => ToolboxDownloadState.paused,
      'complete' => ToolboxDownloadState.verifying,
      'cancelled' => ToolboxDownloadState.cancelled,
      _ => ToolboxDownloadState.failed,
    };
    final size = (input['size'] as num?)?.toInt() ?? -1;
    final done = (input['done'] as num?)?.toInt() ?? 0;
    if (state == ToolboxDownloadState.failed || state == ToolboxDownloadState.cancelled || state == ToolboxDownloadState.verifying) {
      final clock = _started.remove(id);
      if (clock != null) {
        campusRequestLog('toolbox_download', 'GET', Uri(path: '/media'), elapsed: clock.elapsed, bytes: done,
          error: state == ToolboxDownloadState.verifying ? null : state.name);
      }
    }
    return ToolboxTransferUpdate(id, state, progress: size > 0 ? (done / size).clamp(0, 1) : 0, totalBytes: size,
      error: state == ToolboxDownloadState.failed ? '下载失败，链接可能已失效，请重新解析' : null);
  }

  @override
  Future<void> enqueue(ToolboxDownload download) async {
    final url = toolboxPublicUrl(download.url.toString(), httpsOnly: true);
    if (download.filename != '${download.id}.part') throw const ToolboxException('无效的下载任务');
    _started[download.id] = Stopwatch()..start();
    try {
      await _invoke<void>('enqueue', download.id, url: url);
    } catch (_) {
      _started.remove(download.id);
      await forget(download.id);
      rethrow;
    }
  }

  @override
  Future<ToolboxTransferUpdate?> lookup(String id) async {
    final data = await _invoke<Map<Object?, Object?>>('lookup', id);
    return data == null ? null : _decode(data);
  }

  @override
  Future<bool> pause(String id) async => await _invoke<bool>('pause', id) ?? false;

  @override
  Future<bool> resume(String id) async => await _invoke<bool>('resume', id) ?? false;

  @override
  Future<void> cancel(String id) async {
    await _invoke<void>('cancel', id);
    _started.remove(id);
  }

  @override
  Future<void> forget(String id) async {
    _started.remove(id);
    try {
      await _invoke<void>('forget', id);
    } catch (error, stack) {
      campusLog('[ToolboxDownload] action=forget errorType=${error.runtimeType}\n$stack');
    }
  }

  // 后台任务由系统管理其进度通知，不在启动时弹权限框。
  @override
  Future<void> requestNotifications() async {}

  @override
  Future<void> close() async {
    _channel.setMethodCallHandler(null);
    _started.clear();
    await _updates.close();
  }
}
