import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as path;
import 'package:synchronized/synchronized.dart';

import 'package:superxd/domain/anime_models.dart';
import 'package:superxd/domain/anime_workspace_port.dart';
import 'package:superxd/domain/campus_log.dart';

/// [人工决策-2026-12-23 19:05:06] D1 启动分流只读设备偏好，两种模式都不用预先开库。
final class FileCinemaModePrefStore implements CinemaModePrefStore {
  FileCinemaModePrefStore(Directory root) : this.lazy(() async => root);
  FileCinemaModePrefStore.lazy(this._root);

  // 账号应用重建时新旧外壳可能短暂共存。锁内重读合并，避免上次模式覆盖刚选的启动模式。
  static final _lock = Lock();
  static const _defaults = (startup: CinemaStartupMode.normal, last: CinemaMode.normal);
  final Future<Directory> Function() _root;

  Future<File> _file() async => File(path.join((await _root()).path, 'toolbox', 'cinema', 'mode_pref.json'));

  Future<({CinemaStartupMode startup, CinemaMode last})> _read(File file) async {
    try {
      if (!await file.exists()) return _defaults;
      if (await file.length() > 256) throw const FormatException('偏好文件过大');
      final data = jsonDecode(utf8.decode(await file.readAsBytes()));
      if (data is! Map<String, dynamic>) throw const FormatException('模式偏好格式错误');
      return (
        startup: CinemaStartupMode.values.firstWhere(
          (value) => value.name == data['startupMode'],
          orElse: () => CinemaStartupMode.normal,
        ),
        last: CinemaMode.values.firstWhere(
          (value) => value.name == data['lastMode'],
          orElse: () => CinemaMode.normal,
        ),
      );
    } on FormatException catch (error, stack) {
      campusLog('[CinemaMode] action=decode errorType=${error.runtimeType}\n$stack');
      return _defaults;
    }
  }

  Future<({CinemaStartupMode startup, CinemaMode last})> _load() async {
    try {
      return await _lock.synchronized(() async => _read(await _file()));
    } catch (error, stack) {
      campusLog('[CinemaMode] action=read errorType=${error.runtimeType}\n$stack');
      return _defaults;
    }
  }

  Future<void> _save({CinemaStartupMode? startup, CinemaMode? last}) => _lock.synchronized(() async {
    final file = await _file();
    final current = await _read(file);
    final data = jsonEncode({
      'startupMode': (startup ?? current.startup).name,
      'lastMode': (last ?? current.last).name,
    });
    await file.parent.create(recursive: true);
    final pending = File('${file.path}.tmp');
    await pending.writeAsString(data, flush: true);
    await pending.rename(file.path);
  });

  @override
  Future<CinemaStartupMode> loadStartupMode() async => (await _load()).startup;
  @override
  Future<void> saveStartupMode(CinemaStartupMode mode) => _save(startup: mode);
  @override
  Future<CinemaMode> loadLastMode() async => (await _load()).last;
  @override
  Future<void> saveLastMode(CinemaMode mode) => _save(last: mode);
}
