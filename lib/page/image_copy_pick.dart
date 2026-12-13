import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:image_picker/image_picker.dart';
import 'package:path/path.dart' as path;
import 'package:path_provider/path_provider.dart';

import 'package:superxd/domain/campus_platform.dart';

// 取到的一张图：path 是压缩后的副本，discard 删除这次取图在缓存里留下的全部副本，用完即删，不在缓存里累积。
typedef PickedImage = ({String path, Future<void> Function() discard});

// 插件在缓存根目录留下的副本都以随机 UUID 开头：相册选图拷进 UUID 文件夹，相机拍照存成「UUID+随机数.jpg」，
// 压缩版另存在缓存根目录（就是返回的 path），插件自己都不清理。取图前后对比，只删这次新出现的，不碰别的插件的缓存。
final _pickerCopy = RegExp(r'^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}');

// 鸿蒙 ImagePickerDelegate.saveFileUri 在拍摄前创建 IMG_yyyyMMdd_HHmmss.jpg，
// 取消也会留下空文件。只清理本次相机动作新建的普通文件，不能误删之前的缓存或链接。
final _ohosCapture = RegExp(r'^IMG_[0-9]{8}_[0-9]{6}\.jpg$');

@visibleForTesting
Future<Set<String>> ohosCaptureFiles(Directory cache) async => {
  await for (final entry in cache.list(followLinks: false))
    if (entry is File && _ohosCapture.hasMatch(path.basename(entry.path))) entry.path,
};

// 系统取图（相册走系统照片选择器、只给选中的那一张，不申请存储权限；相机现拍）；长边压到 maxSide、转成 JPEG。
// 壁纸、相册识别二维码与百宝箱的人脸、签到照片共用这一处（百宝箱经组合根注入）。
Future<PickedImage?> pickImageCopy({required ImageSource source, required double maxSide, required int quality}) async {
  final cache = await getTemporaryDirectory();
  Future<Map<String, FileSystemEntity>> copies() async => {
    await for (final entity in cache.list())
      if (_pickerCopy.hasMatch(path.basename(entity.path))) entity.path: entity,
  };
  final before = await copies();
  final camera = campusIsOhos && source == ImageSource.camera;
  final beforeCapture = camera ? await ohosCaptureFiles(cache) : const <String>{};
  Future<XFile?> take() async {
    XFile? result;
    try {
      result = await ImagePicker().pickImage(source: source, maxWidth: maxSide, maxHeight: maxSide, imageQuality: quality);
      return result;
    } finally {
      // 原始拍摄文件与返回的压缩副本分开保管，取图失败时也清理。
      if (camera) {
        for (final name in (await ohosCaptureFiles(cache)).difference(beforeCapture)) {
          if (name == result?.path) continue;
          final file = File(name);
          if (await file.exists()) await file.delete();
        }
      }
    }
  }

  final picked = await take();
  final created = (await copies())..removeWhere((key, _) => before.containsKey(key));
  Future<void> discard() async {
    for (final entity in created.values) {
      if (await entity.exists()) await entity.delete(recursive: true);
    }
    if (picked != null && await File(picked.path).exists()) await File(picked.path).delete();
  }

  if (picked == null) {
    await discard();
    return null;
  }
  return (path: picked.path, discard: discard);
}

// 从相册一次选多张（系统照片选择器，最多 limit 张）；副本与压缩版的清理同 pickImageCopy。一张没选返回空。
Future<({List<String> paths, Future<void> Function() discard})?> pickImagesCopy({
  required double maxSide,
  required int quality,
  required int limit,
}) async {
  final cache = await getTemporaryDirectory();
  Future<Map<String, FileSystemEntity>> copies() async => {
    await for (final entity in cache.list())
      if (_pickerCopy.hasMatch(path.basename(entity.path))) entity.path: entity,
  };
  final before = await copies();
  final picked = await ImagePicker().pickMultiImage(maxWidth: maxSide, maxHeight: maxSide, imageQuality: quality, limit: limit);
  final created = (await copies())..removeWhere((key, _) => before.containsKey(key));
  Future<void> discard() async {
    for (final entity in created.values) {
      if (await entity.exists()) await entity.delete(recursive: true);
    }
    for (final file in picked) {
      if (await File(file.path).exists()) await File(file.path).delete();
    }
  }

  if (picked.isEmpty) {
    await discard();
    return null;
  }
  return (paths: [for (final file in picked) file.path], discard: discard);
}
