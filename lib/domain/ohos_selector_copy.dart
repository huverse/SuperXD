import 'dart:io';

import 'package:superxd/domain/campus_log.dart';
import 'package:superxd/domain/campus_platform.dart';

// file_selector_ohos 的 FileSelectorApiImpl.getUrisForPaths 用 mkdtemp 为每个副本建一个目录。
// 只接受缓存根下这一层的普通文件。选择器将来若返回原文件、空路径或链接，一律不删。
Future<void> discardOhosSelectorCopy(String selected, Directory cache) async {
  if (!campusIsOhos || selected.isEmpty) return;
  final copy = File(selected);
  final folder = copy.parent;
  if (folder.parent.path != cache.path || !RegExp(r'^file_selector-[A-Za-z0-9]{6}$').hasMatch(folder.path.split('/').last)) return;
  try {
    if (await FileSystemEntity.type(folder.path, followLinks: false) != FileSystemEntityType.directory ||
        await FileSystemEntity.type(selected, followLinks: false) != FileSystemEntityType.file) {
      return;
    }
    await copy.delete();
    if (await folder.list(followLinks: false).isEmpty) await folder.delete();
  } catch (error, stack) {
    campusLog('[FileSelector] action=discard errorType=${error.runtimeType}\n$stack');
  }
}
