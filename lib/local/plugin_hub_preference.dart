import 'dart:io';

import 'package:path/path.dart' as path;

/// 设备级单值偏好。两端共用 Hub 的写锁，不进入任一工作区的备份和同步快照。
final class PluginHubPreference {
  PluginHubPreference(this._root);

  final Future<Directory> Function() _root;
  Future<File> _file() async => File(path.join((await _root()).path, 'toolbox', 'plugin_hub_mirror'));

  Future<String?> read() async {
    final file = await _file();
    if (!await file.exists() || await file.length() > 32) return null;
    return file.readAsString();
  }

  Future<void> write(String id) async {
    final file = await _file();
    await file.parent.create(recursive: true);
    final next = File('${file.path}.tmp');
    await next.writeAsString(id, flush: true);
    await next.rename(file.path);
  }
}
