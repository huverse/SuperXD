import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:synchronized/synchronized.dart';
import 'package:uuid/uuid.dart';

import 'package:superxd/domain/anime_maintenance_models.dart';
import 'package:superxd/domain/campus_log.dart';

/// 只保留最近检查的番和已播水位，不存标题、链接或授权。
final class AnimeCheckState {
  const AnimeCheckState(this.preferences, {this.cursor = '', this.aired = const {}, this.revision = ''});
  final AnimeMaintenancePreferences preferences;
  final String cursor;
  final Map<String, int> aired;
  final String revision;
}

final class AnimeMaintenanceStore {
  AnimeMaintenanceStore(Directory support)
    : _file = File(p.join(support.path, 'toolbox', 'anime', 'maintenance_schedule.json'));

  static const limit = 2048;
  static final _lock = Lock();
  static final _key = RegExp(r'^bgm:[1-9][0-9]{0,9}$');
  final File _file;

  static Future<void> duringClear(Future<void> Function() clear) => _lock.synchronized(clear);

  Future<void> _check() async {
    for (final path in [_file.parent.parent.path, _file.parent.path, _file.path, '${_file.path}.tmp']) {
      if (await FileSystemEntity.isLink(path)) throw const FileSystemException('动漫偏好路径无效');
    }
  }

  Future<AnimeCheckState> _read() async {
    const empty = AnimeCheckState(AnimeMaintenancePreferences());
    await _check();
    if (!await _file.exists()) return empty;
    try {
      if (await _file.length() > 128 << 10) throw const FormatException();
      final data = jsonDecode(await _file.readAsString()) as Map<String, dynamic>;
      final cursor = data['cursor'] as String;
      final aired = (data['aired'] as Map<String, dynamic>).cast<String, int>();
      if (cursor.isNotEmpty && !_key.hasMatch(cursor) ||
          aired.length > limit ||
          aired.entries.any((item) => !_key.hasMatch(item.key) || item.value < 0)) {
        throw const FormatException();
      }
      return AnimeCheckState(
        AnimeMaintenancePreferences.fromJson(data),
        cursor: cursor,
        aired: aired,
        revision: data['revision'] as String,
      );
    } catch (error, stack) {
      if (error is FileSystemException) rethrow;
      campusLog('[Anime] action=read_schedule errorType=${error.runtimeType}\n$stack');
      return empty;
    }
  }

  Future<void> clear() => _lock.synchronized(() async {
    await _check();
    if (await _file.exists()) await _file.delete();
  });

  Future<AnimeCheckState> snapshot() => _lock.synchronized(_read);
  Future<AnimeMaintenancePreferences> read() async => (await snapshot()).preferences;

  Future<bool> _write(
    AnimeCheckState next,
    bool Function() current, {
    Future<AnimeNoticeResult> Function()? notify,
  }) async {
    await _file.parent.create(recursive: true);
    final tmp = File('${_file.path}.tmp');
    await tmp.writeAsString(
      jsonEncode({
        ...next.preferences.toJson(),
        'cursor': next.cursor,
        'aired': next.aired,
        'revision': const Uuid().v4(),
      }),
      flush: true,
    );
    // 先备好待提交的文件，再在同一把锁内确认投递。权限检查时被叫停保留旧水位，
    // 已经发起且结果未知则和成功一样完成提交，避免下一轮重复通知。
    if (!current() || notify != null && await notify() == AnimeNoticeResult.notSent) {
      await tmp.delete();
      return false;
    }
    await tmp.rename(_file.path);
    return true;
  }

  Future<AnimeMaintenancePreferences> save(AnimeMaintenancePreferences preferences) => _lock.synchronized(() async {
    final old = await _read();
    final next = preferences.copyWith(lastCheckedAt: old.preferences.lastCheckedAt);
    await _write(AnimeCheckState(next, cursor: old.cursor, aired: old.aired), () => true);
    return next;
  });

  /// 清空、改设置或另一轮先完成时，旧结果不得覆盖新偏好或再次提醒。
  Future<bool> commit(
    AnimeCheckState old,
    AnimeCheckState next,
    bool Function() current, {
    Future<bool> Function()? verify,
    Future<AnimeNoticeResult> Function()? notify,
  }) => _lock.synchronized(() async {
    if (!current() || (await _read()).revision != old.revision || (verify != null && !await verify()) || !current()) {
      return false;
    }
    return _write(next, current, notify: notify);
  });
}
