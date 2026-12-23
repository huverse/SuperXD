import 'dart:io';

import 'package:flutter/services.dart';
import 'package:path/path.dart' as path;
import 'package:path_provider/path_provider.dart';

import 'package:superxd/domain/campus_log.dart';
import 'package:superxd/domain/campus_platform.dart';
import 'package:superxd/theme/campus_smart_reach.dart';
import 'package:superxd/toolbox/toolbox_models.dart';

class ChannelFilePublisher implements ToolboxFilePublisher {
  static const _channel = MethodChannel('superxd/toolbox_files');

  // 安卓复用已授权的缓存根，子目录不放日历文件。鸿蒙由 ShareKit 按路径授权。
  static Future<Directory> _shareDirectory() async {
    final cache = await getTemporaryDirectory();
    final root = campusIsAndroid ? Directory(path.join(cache.path, 'calendar_export')) : cache;
    if (await FileSystemEntity.isLink(root.path)) throw const FileSystemException('分享目录异常');
    return Directory(path.join(root.path, 'manga_share'));
  }

  static Future<void> _clear(Directory directory) async {
    if (await FileSystemEntity.isLink(directory.path)) throw const FileSystemException('分享目录异常');
    if (await directory.exists()) await directory.delete(recursive: true);
  }

  static Future<void> clearSharedImage() async {
    if (campusIsAndroid || campusIsOhos) await _clear(await _shareDirectory());
  }

  static Future<bool> shareText({required String title, required String text}) async {
    if (campusIsOhos) return CampusOhosShare.shareText(title: title, text: text);
    return await _channel.invokeMethod<bool>('shareText', {'text': text}) ?? false;
  }

  static Future<bool> shareImage({
    required String source,
    required String filename,
    required String mimeType,
  }) async {
    // iOS 等操作完成才回调。安卓与鸿蒙拉起面板即返回，接收方此时可能尚未读取。
    File? copy;
    var opened = false;
    try {
      if (campusIsAndroid || campusIsOhos) {
        final directory = await _shareDirectory();
        if (path.basename(filename) != filename || filename.startsWith('.')) throw const FormatException('无效图片名');
        await _clear(directory);
        await directory.create(recursive: true);
        copy = await File(source).rename(path.join(directory.path, filename));
      }
      opened = campusIsOhos
          ? await CampusOhosShare.shareFile(title: '分享图片', path: copy!.path, mimeType: mimeType)
          : await _channel.invokeMethod<bool>('shareImage', {
              'source': copy?.path ?? source,
              'mimeType': mimeType,
            }) ?? false;
      return opened;
    } finally {
      if (!opened && copy != null && await copy.exists()) await copy.delete();
    }
  }

  @override
  Future<Uri?> publish({
    required String id,
    required String source,
    required String filename,
    required String mimeType,
  }) async {
    try {
      final value = await _channel.invokeMethod<String>('publish', {
        'id': id,
        'source': source,
        'filename': filename,
        'mimeType': mimeType,
      });
      return value == null ? null : Uri.parse(value);
    } on PlatformException catch (error) {
      // 原生的错误码（没权限、相册拒收、参数不对）与系统错误号记下来，堆栈由下载管理记；只记种类分不清为什么存不进去。
      campusLog('[ToolboxFiles] action=publish errorType=${error.code} details=${error.details}');
      rethrow;
    }
  }

  @override
  Future<Uri?> publishExternal({
    required String source,
    required String filename,
    required String mimeType,
  }) async {
    final value = await _channel.invokeMethod<String>('publishExternal', {
      'source': source,
      'filename': filename,
      'mimeType': mimeType,
    });
    return value == null ? null : Uri.parse(value);
  }

  @override
  Future<void> open(Uri uri, String mimeType) => _channel.invokeMethod<void>(
    'open',
    {'uri': uri.toString(), 'mimeType': mimeType},
  );
}
