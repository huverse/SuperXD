import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:path/path.dart' as p;
import 'package:superxd/domain/anime_export.dart';
import 'package:superxd/domain/campus_log.dart';

const _invalid = FormatException('动漫离线文件不完整或已损坏');
const _video = 'video.mp4';
const _playlist = 'playlist.m3u8';
const _meta = 'meta.json';
const _fileLimit = 16388;
const _metaLimit = 2 << 20;
final _hash = RegExp(r'^[0-9a-f]{64}$');
final _paused = RegExp(r'^video\.mp4\.(\d{1,16})\.([0-9a-f]{64})\.part$');
final _assetName = RegExp(
  r'^(?:video\.mp4|seg_\d{1,5}\.ts|key_\d{1,5}\.key|playlist\.m3u8|danmaku\.json|subtitle\.(?:srt|vtt|ass))$',
);
final _finished = RegExp(r'^(.+)\.(\d{1,16})\.([0-9a-f]{64})$');

/// [人工决策-2026-12-23 19:05:06] 同集不同来源或线路分别保存，目录名不含上游文本。
final class AnimeOfflineId {
  const AnimeOfflineId({
    required this.subjectId,
    required this.episodeId,
    required this.sourceId,
    required this.roadKey,
  });

  final String subjectId, episodeId, sourceId, roadKey;

  List<String> get _fields => [subjectId, episodeId, sourceId, roadKey];

  String get taskKey {
    final fields = _fields;
    if (fields.any(
      (s) => s.trim().isEmpty || s.length > 512 || s.contains('\x00'),
    )) {
      throw const FormatException('动漫离线标识无效');
    }
    return sha256.convert(utf8.encode(jsonEncode(fields))).toString();
  }
}

final class AnimeOfflineQuotaExceeded implements Exception {
  const AnimeOfflineQuotaExceeded();
}

final class _Asset {
  _Asset(this.length, this.digest, {this.verified = false});
  final int length;
  final String digest;
  bool verified;

  String staged(String name) => '$name.$length.$digest';
}

final class _Task {
  _Task(this.id);
  final AnimeOfflineId id;
  String? plan, etag, targetHash;
  int? total;
  int metaBytes = 0, partialBytes = 0;
  _Asset? paused;
  String get partialName => '${paused?.staged(_video) ?? _video}.part';
  _ContentDigest? resumeDigest;
  final files = <String, _Asset>{};
  final writing = <String>{};
  bool publishing = false;

  void ensureIdle() {
    if (publishing || writing.isNotEmpty) throw StateError('该任务仍在写入');
  }

  Map<String, Object?> metadata(bool publish) => {
    'id': id._fields,
    'plan': ?plan,
    if (!publish) ...{
      'etag': ?etag,
      'targetHash': ?targetHash,
      'total': ?total,
    },
    if (publish)
      'files': {
        for (final e in files.entries) e.key: [e.value.length, e.value.digest],
      },
  };

  static _Task decode(Object? data, String key) {
    if (data case {
      'id': [String subject, String episode, String source, String road],
    }) {
      final id = AnimeOfflineId(
        subjectId: subject,
        episodeId: episode,
        sourceId: source,
        roadKey: road,
      );
      if (id.taskKey != key) throw _invalid;
      final task = _Task(id);
      final json = data as Map<String, Object?>;
      String? field(String name, RegExp pattern) => switch (json[name]) {
        null => null,
        String text when pattern.hasMatch(text) => text,
        _ => throw _invalid,
      };
      task.plan = field('plan', _hash);
      task.targetHash = field('targetHash', _hash);
      task.etag = field('etag', AnimeOfflineStore.strongTag);
      task.total = switch (json['total']) {
        null => null,
        int n when n > 0 => n,
        _ => throw _invalid,
      };
      if (json['files'] case final files?) {
        if (files is! Map<String, Object?> || files.length > _fileLimit) {
          throw _invalid;
        }
        for (final entry in files.entries) {
          if (!_assetName.hasMatch(entry.key)) throw _invalid;
          if (entry.value case [int length, String digest]
              when length > 0 && _hash.hasMatch(digest)) {
            task.files[entry.key] = _Asset(length, digest);
          } else {
            throw _invalid;
          }
        }
      }
      return task;
    }
    throw _invalid;
  }
}

Future<FileSystemEntityType> _type(FileSystemEntity file) =>
    FileSystemEntity.type(file.path, followLinks: false);

Future<void> _directory(Directory dir, {bool create = false}) async {
  if (create && await _type(dir) == FileSystemEntityType.notFound) {
    await dir.create();
  }
  if (await _type(dir) != FileSystemEntityType.directory) throw _invalid;
}

Future<int> _length(File file) async {
  switch (await _type(file)) {
    case FileSystemEntityType.notFound:
      return 0;
    case FileSystemEntityType.file:
      return file.length();
    default:
      throw _invalid;
  }
}

Future<String> _text(File file, int limit) async {
  final size = await _length(file);
  if (size == 0 || size > limit) throw _invalid;
  final input = await file.open();
  try {
    final bytes = await input.read(size);
    if (bytes.length != size || await input.length() != size) throw _invalid;
    return utf8.decode(bytes);
  } finally {
    await input.close();
  }
}

File _file(Directory dir, String name) => File(p.join(dir.path, name));

Future<_Task> _load(Directory dir) async {
  await _directory(dir);
  return _Task.decode(
    jsonDecode(await _text(_file(dir, _meta), _metaLimit)),
    p.basename(dir.path),
  );
}

Future<bool> _matches(File file, _Asset asset) async {
  if (asset.length <= 0 || await _length(file) != asset.length) return false;
  if (!asset.verified) {
    asset.verified =
        (await sha256.bind(file.openRead()).first).toString() == asset.digest;
  }
  return asset.verified;
}

/// 同键重下会复用目录名，播放和投屏必须始终绑定首次校验的这一次发布。
final class AnimeOfflinePublication {
  AnimeOfflinePublication._(this.directory);

  final Directory directory;
  final _leases = <Future<void> Function()>{};
  bool _revoked = false;

  bool isCurrent() => !_revoked;

  void attach(Future<void> Function() close) {
    if (_revoked) throw StateError('离线成品已撤销');
    _leases.add(close);
  }

  void detach(Future<void> Function() close) => _leases.remove(close);

  Future<void> _revoke() async {
    _revoked = true;
    await Future.wait([for (final close in _leases.toList()) close()]);
    _leases.clear();
  }
}

/// 每个动漫工作区共用一个实例。只有元数据和预扣变更串行，文件流独立背压。
/// 成品、暂存和在途预扣共用配额，仍在写的任务不能发布或删除。
final class AnimeOfflineStore {
  AnimeOfflineStore(Directory base, {int quotaBytes = defaultQuotaBytes})
    : _root = Directory(p.join(base.path, 'downloads')),
      _quota = quotaBytes {
    if (quotaBytes < 0) throw RangeError.value(quotaBytes);
  }

  static const defaultQuotaBytes = 8 << 30;
  static final strongTag = RegExp(r'^"[!#-~]{0,512}"$');
  final Directory _root;

  /// 已发布动漫成品的私有根目录。仅供播放与导出核对路径。
  Directory get root => _root;
  late final _staging = Directory(p.join(_root.path, '.staging'));
  final _tasks = <String, _Task>{};
  final _charges = <String, int>{};
  int _quota;
  int _used = 0;
  int get usedBytes => _used;
  int get quotaBytes => _quota;
  set quotaBytes(int value) {
    if (value < 0) throw RangeError.value(value);
    _quota = value;
  }

  Future<void> _tail = Future.value();
  Future<void>? _closing;
  final _publications = <String, AnimeOfflinePublication>{};

  /// 下载队列已停止后撤销旧存储的文件访问权，避免旧页面操作新一代的同名目录。
  Future<void> close() => _closing ??= _close();

  Future<void> _close() async {
    await _tail;
    await Future.wait([
      for (final published in _publications.values) published._revoke(),
      ..._exports,
    ]);
    _publications.clear();
  }

  Future<T> _serial<T>(Future<T> Function() action) async {
    if (_closing != null) throw StateError('动漫离线存储已关闭');
    final before = _tail;
    final done = Completer<void>();
    _tail = done.future;
    await before;
    try {
      return await action();
    } finally {
      done.complete();
    }
  }

  void _charge(String key, int delta, {bool existing = false}) {
    if (!existing && delta > 0 && delta > _quota - _used) {
      throw const AnimeOfflineQuotaExceeded();
    }
    final old = _charges[key] ?? 0;
    final next = (old + delta).clamp(0, 0x7fffffffffffffff);
    _charges[key] = next;
    _used += next - old;
  }

  void _forget(String key) {
    _used -= _charges.remove(key) ?? 0;
    _tasks.remove(key);
  }

  Directory _path(String key, {bool published = false}) {
    if (!_hash.hasMatch(key)) throw _invalid;
    return Directory(p.join(published ? _root.path : _staging.path, key));
  }

  Future<void> _checkRoot({bool create = false}) async {
    await _directory(_root.parent, create: create);
    await _directory(_root, create: create);
    await _directory(_staging, create: create);
  }

  Future<_Task> _task(String key) async {
    await _checkRoot();
    await _directory(_path(key));
    final task = _tasks[key] ?? (throw StateError('动漫离线任务不存在'));
    if (task.publishing) throw StateError('该任务正在发布');
    return task;
  }

  /// 启动只恢复暂存身份，不恢复网络地址或输送权限。摘要在实际续传时按片复验。
  Future<List<AnimeOfflineId>> initialize() => _serial(() async {
    for (final task in _tasks.values) {
      task.ensureIdle();
    }
    await _checkRoot(create: true);
    _tasks.clear();
    _charges.clear();
    _used = 0;
    await for (final entry in _root.list(followLinks: false)) {
      final key = p.basename(entry.path);
      if (entry is! Directory || !_hash.hasMatch(key)) continue;
      await for (final file in entry.list(followLinks: false)) {
        if (file is File) _charge(key, await file.length(), existing: true);
      }
    }
    await for (final dir in _staging.list(followLinks: false)) {
      final key = p.basename(dir.path);
      if (dir is! Directory ||
          !_hash.hasMatch(key) ||
          _charges.containsKey(key)) {
        await dir.delete(recursive: true);
        continue;
      }
      try {
        final task = await _load(dir);
        await _restore(key, dir, task);
        _tasks[key] = task;
      } on FormatException catch (error, stack) {
        campusLog(
          '[AnimeOffline] action=invalid_stage errorType=${error.runtimeType}\n$stack',
        );
        await dir.delete(recursive: true);
        _forget(key);
      }
    }
    return [for (final task in _tasks.values) task.id];
  });

  /// 复用对账时找到的目录，只读成品身份，不提前扫描视频内容。播放前仍须经 readable 复验。
  Future<List<AnimeOfflineId>> publishedIds({
    required int limit,
    required Set<String> exclude,
  }) => _serial(() async {
    await _checkRoot();
    final result = <AnimeOfflineId>[];
    for (final key in _charges.keys) {
      if (result.length >= limit) break;
      if (_tasks.containsKey(key) || exclude.contains(key)) continue;
      try {
        final task = await _load(_path(key, published: true));
        if (task.files.containsKey(_video) ==
            task.files.containsKey(_playlist)) {
          throw _invalid;
        }
        result.add(task.id);
      } on FormatException catch (error, stack) {
        // 无法核实身份的成品仍计入配额，交由显式清理回收。
        campusLog(
          '[AnimeOffline] action=read_published errorType=${error.runtimeType}\n$stack',
        );
      }
    }
    return result;
  });

  Future<void> _restore(String key, Directory dir, _Task task) async {
    // 发布中断可能只改了部分文件名。以发布前写入的摘要还原暂存命名。
    final staged = <String, _Asset>{};
    var hasPartial = false;
    await for (final file in dir.list(followLinks: false)) {
      if (file is! File) throw _invalid;
      final name = p.basename(file.path);
      final size = await file.length();
      final checkpoint = _paused.firstMatch(name);
      if (name == _meta ||
          (checkpoint != null || name == '$_video.part') &&
              task.etag != null &&
              task.targetHash != null) {
        if (name == _meta) {
          task.metaBytes = size;
        } else {
          if (hasPartial) throw _invalid;
          hasPartial = true;
          task.partialBytes = size;
        }
        if (checkpoint != null) {
          task.paused = _Asset(int.parse(checkpoint[1]!), checkpoint[2]!);
        }
        _charge(key, size, existing: true);
        continue;
      }
      if (_finished.firstMatch(name) case final match?
          when _assetName.hasMatch(match[1]!)) {
        if (size == int.parse(match[2]!) && size > 0) {
          if (staged.containsKey(match[1]!)) throw _invalid;
          staged[match[1]!] = _Asset(size, match[3]!);
        } else {
          await file.delete();
          continue;
        }
      } else if (task.files[name] case final asset?) {
        if (staged.containsKey(name) || size != asset.length) throw _invalid;
        await file.rename(p.join(dir.path, asset.staged(name)));
        staged[name] = asset;
      } else {
        await file.delete();
        continue;
      }
      if (staged.length > _fileLimit) throw _invalid;
      _charge(key, size, existing: true);
    }
    if (hasPartial && staged.containsKey(_video)) throw _invalid;
    task.files
      ..clear()
      ..addAll(staged);
  }

  Future<void> _save(String key, _Task task, {bool publish = false}) async {
    final bytes = utf8.encode(jsonEncode(task.metadata(publish)));
    if (bytes.length > _metaLimit) throw _invalid;
    final dir = _path(key);
    final temp = _file(dir, '.writing');
    final meta = _file(dir, _meta);
    final oldSize = _tasks[key]?.metaBytes ?? 0;
    if (await _length(meta) != oldSize) throw _invalid;
    _charge(key, bytes.length);
    try {
      await temp.create(exclusive: true);
      await temp.writeAsBytes(bytes, flush: true);
      await temp.rename(meta.path);
    } catch (_) {
      _charge(key, -bytes.length);
      if (await _type(temp) == FileSystemEntityType.file) await temp.delete();
      rethrow;
    }
    _charge(key, -oldSize);
    task.metaBytes = bytes.length;
  }

  Future<void> stage(AnimeOfflineId id) => _serial(() async {
    final key = id.taskKey;
    await _checkRoot();
    if (_tasks.containsKey(key)) return;
    if (await _type(_path(key, published: true)) !=
        FileSystemEntityType.notFound) {
      throw StateError('该集已下载');
    }
    final dir = _path(key);
    if (await _type(dir) != FileSystemEntityType.notFound) throw _invalid;
    await dir.create();
    final task = _Task(id);
    try {
      await _save(key, task);
      _tasks[key] = task;
    } catch (_) {
      await dir.delete(recursive: true);
      _forget(key);
      rethrow;
    }
  });

  Future<void> prepare(String key, String fingerprint) => _serial(() async {
    if (!_hash.hasMatch(fingerprint)) throw _invalid;
    final task = await _task(key);
    task.ensureIdle();
    if (task.plan == fingerprint) {
      // 同一进程内暂停也可能遭遇文件等长替换，再次使用前逐片核实。
      for (final asset in task.files.values) {
        asset.verified = false;
      }
      return;
    }
    if (task.plan != null || task.files.isNotEmpty || task.etag != null) {
      await for (final file in _path(key).list(followLinks: false)) {
        if (file is! File) throw _invalid;
        if (p.basename(file.path) != _meta) await file.delete();
      }
      // 仅按原登记额度退扣。缺失、变长或缩短的文件均不能挪用其它任务的预扣。
      _charge(key, task.metaBytes - _charges[key]!);
      task.files.clear();
      task.partialBytes = 0;
      task.paused = null;
    }
    final replacement = _Task(task.id)..plan = fingerprint;
    await _save(key, replacement);
    _tasks[key] = replacement;
  });

  Future<void> _removeFile(String key, File file, int charge) async {
    final type = await _type(file);
    if (type == FileSystemEntityType.file ||
        type == FileSystemEntityType.link) {
      await file.delete();
    } else if (type != FileSystemEntityType.notFound) {
      throw _invalid;
    }
    _charge(key, -charge);
  }

  Future<bool> hasFile(String key, String name) async {
    final task = await _serial(() async {
      final task = await _task(key);
      if (!task.writing.add(name)) throw StateError('文件正在使用');
      return task;
    });
    try {
      final asset = task.files[name];
      if (asset == null) return false;
      final file = _file(_path(key), asset.staged(name));
      if (await _matches(file, asset)) return true;
      await _removeFile(key, file, asset.length);
      task.files.remove(name);
      return false;
    } finally {
      task.writing.remove(name);
    }
  }

  /// 在发起 Range 前核验断点，不把大文件的读取时间算到 HTTP 首包上。
  /// 正常暂停时文件名带有摘要。进程被系统强杀留下的裸 .part 仍按长度与强 ETag 复核。
  Future<
    ({
      int length,
      String? etag,
      String? targetHash,
      int? total,
      List<int> prefix,
    })
  >
  partial(String key, {void Function()? check}) async {
    final task = await _serial(() async {
      final task = await _task(key);
      task.ensureIdle();
      task.writing.add(_video);
      return task;
    });
    task.resumeDigest = null;
    try {
      final part = _file(_path(key), task.partialName);
      final length = await _length(part);
      const empty = (
        length: 0,
        etag: null,
        targetHash: null,
        total: null,
        prefix: <int>[],
      );
      if (length == 0 || length != task.partialBytes) return empty;
      final paused = task.paused;
      if ((paused != null && paused.length != length) ||
          (task.total != null && length >= task.total!)) {
        return empty;
      }
      final prefix = <int>[];
      final digest = _ContentDigest();
      final previous = paused == null ? null : _ContentDigest();
      await for (final block in part.openRead(0, length)) {
        check?.call();
        if (prefix.length < 64) prefix.addAll(block.take(64 - prefix.length));
        digest.input.add(block);
        previous?.input.add(block);
      }
      if (previous != null) {
        previous.input.close();
        if (previous.value != paused!.digest) return empty;
      }
      task.resumeDigest = digest;
      return (
        length: length,
        etag: task.etag,
        targetHash: task.targetHash,
        total: task.total,
        prefix: prefix,
      );
    } finally {
      task.writing.remove(_video);
    }
  }

  Future<AnimeOfflineWriter> open(
    String key,
    String name, {
    int? expectedBytes,
    int appendOffset = 0,
    String? etag,
    String? targetHash,
  }) async {
    if (!_assetName.hasMatch(name) ||
        appendOffset < 0 ||
        (expectedBytes ?? 0) < 0 ||
        (etag != null && !strongTag.hasMatch(etag)) ||
        (targetHash != null && !_hash.hasMatch(targetHash)) ||
        (name != _video &&
            (appendOffset != 0 || etag != null || targetHash != null))) {
      throw _invalid;
    }
    return _serial(() async {
      final task = await _task(key);
      if (task.writing.contains(name)) throw StateError('同一文件正在下载');
      if (task.files.length + task.writing.length >= _fileLimit) throw _invalid;
      final dir = _path(key);
      final part = _file(dir, '$name.part');
      final stored = name == _video ? _file(dir, task.partialName) : part;
      final total = expectedBytes == null || expectedBytes == 0
          ? null
          : appendOffset + expectedBytes;
      if (appendOffset != 0) {
        if (etag == null ||
            targetHash == null ||
            task.etag != etag ||
            task.targetHash != targetHash ||
            task.resumeDigest == null ||
            task.partialBytes != appendOffset ||
            (task.total != null && task.total != total) ||
            await _length(stored) != appendOffset) {
          throw _invalid;
        }
      } else {
        await _removeFile(key, stored, name == _video ? task.partialBytes : 0);
        if (name == _video) {
          task.partialBytes = 0;
          task.paused = null;
          task.resumeDigest = null;
        }
      }
      if (name == _video &&
          (task.etag != etag ||
              task.targetHash != targetHash ||
              task.total != total)) {
        // 丢弃旧正文后才登记新校验器，任一步中断都不会把旧字节认作新版。
        final updated = _Task(task.id)
          ..plan = task.plan
          ..etag = etag
          ..targetHash = targetHash
          ..total = total;
        await _save(key, updated);
        task.etag = etag;
        task.targetHash = targetHash;
        task.total = total;
        task.metaBytes = updated.metaBytes;
      }
      if (task.files[name] case final old?) {
        await _removeFile(key, _file(dir, old.staged(name)), old.length);
        task.files.remove(name);
      }
      final reserve = expectedBytes ?? 0;
      _charge(key, reserve);
      try {
        if (appendOffset == 0) {
          await part.create(exclusive: true);
        } else if (stored.path != part.path) {
          await stored.rename(part.path);
          task.paused = null;
        }
        final file = await part.open(mode: FileMode.writeOnlyAppend);
        task.writing.add(name);
        final digest = appendOffset == 0
            ? _ContentDigest()
            : task.resumeDigest!;
        if (name == _video) task.resumeDigest = null;
        return AnimeOfflineWriter._(
          this,
          task,
          key,
          name,
          part,
          file,
          appendOffset,
          expectedBytes,
          digest,
        );
      } catch (_) {
        _charge(key, -reserve);
        rethrow;
      }
    });
  }

  Future<void> write(String key, String name, List<int> bytes) async {
    final writer = await open(key, name, expectedBytes: bytes.length);
    try {
      await writer.write(bytes);
      await writer.finish();
    } finally {
      await writer.close();
    }
  }

  /// 整集逐片核验和改名仅锁本任务。只有最后一次目录改名会改变离线可见性。
  Future<void> commit(String key, {void Function()? beforePublish}) async {
    final dir = _path(key);
    final target = _path(key, published: true);
    final task = await _serial(() async {
      final task = await _task(key);
      task.ensureIdle();
      if (await _type(target) != FileSystemEntityType.notFound) throw _invalid;
      if (_used > _quota) throw const AnimeOfflineQuotaExceeded();
      task.publishing = true;
      return task;
    });
    try {
      await _validate(dir, task, staged: true);
      await _save(key, task, publish: true);
      final renamed = <MapEntry<String, _Asset>>[];
      try {
        for (final entry in task.files.entries) {
          await _file(
            dir,
            entry.value.staged(entry.key),
          ).rename(p.join(dir.path, entry.key));
          renamed.add(entry);
        }
        await _serial(() async {
          if (await _type(target) != FileSystemEntityType.notFound) {
            throw _invalid;
          }
          if (_used > _quota) throw const AnimeOfflineQuotaExceeded();
          await _publications.remove(key)?._revoke();
          beforePublish?.call();
          await dir.rename(target.path);
          _tasks.remove(key);
        });
      } catch (_) {
        // 维持同一会话可重试。如果设备中途退出，initialize 也能靠成品清单恢复。
        for (final entry in renamed) {
          await _file(
            dir,
            entry.key,
          ).rename(p.join(dir.path, entry.value.staged(entry.key)));
        }
        rethrow;
      }
    } finally {
      task.publishing = false;
    }
  }

  Future<void> _validate(
    Directory dir,
    _Task task, {
    bool staged = false,
  }) async {
    final files = task.files;
    final hls = files.containsKey(_playlist);
    if (files.containsKey(_video) == hls) throw _invalid;
    File asset(String name) =>
        _file(dir, staged ? files[name]!.staged(name) : name);
    final expected = {
      _meta,
      for (final e in files.entries) staged ? e.value.staged(e.key) : e.key,
    };
    await for (final file in dir.list(followLinks: false)) {
      if (file is! File || !expected.remove(p.basename(file.path))) {
        throw _invalid;
      }
    }
    if (expected.isNotEmpty) throw _invalid;
    for (final entry in files.entries) {
      if (!await _matches(asset(entry.key), entry.value)) throw _invalid;
    }
    if (hls) {
      final text = await _text(asset(_playlist), 4 << 20);
      var ended = false, media = false;
      final locator = RegExp(
        r'(URI|URL|X-ASSET-LIST)\s*=',
        caseSensitive: false,
      );
      final reference = RegExp(r'[:,]\s*URI="([^"]+)"\s*(?=,|$)');
      final unsafe = RegExp(
        r'^#(?:EXTVLCOPT|KODIPROP|EXTHTTP|EXT-X-(?:DEFINE|CONTENT-STEERING|STREAM-INF))\b',
        caseSensitive: false,
      );
      for (final line in LineSplitter.split(text).map((line) => line.trim())) {
        if (line == '#EXT-X-ENDLIST') ended = true;
        if (line.isEmpty) continue;
        if (!line.startsWith('#')) {
          if (!line.startsWith('seg_') || !files.containsKey(line)) {
            throw _invalid;
          }
          media = true;
        } else if (unsafe.hasMatch(line)) {
          throw _invalid;
        } else if (line.toUpperCase().startsWith('#EXT-X-') &&
            locator.hasMatch(line)) {
          // 成品只接受网关规范化后的单个本地引用。额外 URI、未加引号及未知播放器指令均拒绝。
          if (locator.allMatches(line).length != 1 || line.contains(r'\')) {
            throw _invalid;
          }
          final ref = reference.firstMatch(line)?[1];
          if (ref == null || !files.containsKey(ref)) throw _invalid;
          if (line.startsWith('#EXT-X-KEY:')) {
            if (!ref.startsWith('key_') || files[ref]!.length != 16) {
              throw _invalid;
            }
          } else if (!(line.startsWith('#EXT-X-MAP:') ||
                  line.startsWith('#EXT-X-PART:')) ||
              !ref.startsWith('seg_')) {
            throw _invalid;
          }
        }
      }
      if (!text.startsWith('#EXTM3U') || !media || !ended) throw _invalid;
    }
  }

  Future<Directory?> _readable(String key) async {
    final dir = _path(key, published: true);
    if (await _type(dir) == FileSystemEntityType.notFound) return null;
    try {
      await _validate(dir, await _load(dir));
      return dir;
    } on FormatException catch (error, stack) {
      campusLog(
        '[AnimeOffline] action=validate errorType=${error.runtimeType}\n$stack',
      );
      return null;
    }
  }

  final _readers = <String, int>{};

  Future<Directory?> readable(String key) => _verify(key, (dir) => dir);

  Future<AnimeOfflinePublication?> publication(String key) => _verify(
    key,
    (dir) => _publications[key] ??= AnimeOfflinePublication._(dir),
  );

  final _exports = <Future<void>>{};

  Future<List<AnimeExportKind>> exportChoices(String key) => _serial(() async {
    await _checkRoot();
    final files = (await _load(_path(key, published: true))).files;
    return [
      if (files.containsKey(_video)) AnimeExportKind.mp4,
      if (files.containsKey(_playlist) && !files.keys.any((name) => name.endsWith('.key'))) AnimeExportKind.hls,
      if (files.containsKey('danmaku.json')) ...[AnimeExportKind.danmakuJson, AnimeExportKind.danmakuXml],
      if (files.keys.any((name) => name.startsWith('subtitle.'))) AnimeExportKind.subtitle,
    ];
  });

  /// 持有本集读锁到原生复制结束，避免另一入口删除、重下或清空同名文件。
  /// 导出弹幕与字幕时只核对本次读取的文件，不重复扫描数 GiB 的视频。
  Future<bool> readForExport(
    String key,
    AnimeExportKind kind,
    Future<bool> Function(File source) publish,
  ) async {
    final done = Completer<void>();
    final dir = _path(key, published: true);
    await _serial(() async {
      await _checkRoot();
      _readers[key] = (_readers[key] ?? 0) + 1;
      _exports.add(done.future);
    });
    try {
      final task = await _load(dir);
      final files = task.files;
      final name = switch (kind) {
        AnimeExportKind.mp4 => _video,
        AnimeExportKind.hls => _playlist,
        AnimeExportKind.subtitle => files.keys.singleWhere((name) => name.startsWith('subtitle.')),
        _ => 'danmaku.json',
      };
      final asset = files[name];
      if (asset == null) throw _invalid;
      final source = _file(dir, name);
      if (kind == AnimeExportKind.hls) {
        if (files.keys.any((name) => name.endsWith('.key'))) throw const AnimeProtectedMedia();
        await _validate(dir, task);
      } else if (!await _matches(source, asset)) {
        throw _invalid;
      }
      return await publish(source);
    } finally {
      _releaseReader(key);
      _exports.remove(done.future);
      done.complete();
    }
  }

  Future<T?> _verify<T>(
    String key,
    T Function(Directory dir) verified, {
    bool clean = false,
  }) async {
    final available = await _serial(() async {
      // 清空工作区后尚无队列任务，首次只读查询不用重建下载目录。
      if (await _type(_root.parent) == FileSystemEntityType.notFound ||
          await _type(_root) == FileSystemEntityType.notFound) {
        return false;
      }
      await _checkRoot();
      if (await _type(_path(key, published: true)) ==
          FileSystemEntityType.notFound) {
        return false;
      }
      _readers[key] = (_readers[key] ?? 0) + 1;
      return true;
    });
    if (!available) return null;
    try {
      final result = await _readable(key);
      if (clean && result == null) {
        await _serial(() async {
          if (_readers[key] != 1 || _tasks.containsKey(key)) return;
          final dir = _path(key, published: true);
          await _publications.remove(key)?._revoke();
          if (await _type(dir) != FileSystemEntityType.notFound) {
            await dir.delete(recursive: true);
          }
          _forget(key);
        });
      }
      if (result == null || _closing != null) return null;
      // 在读锁内取得代次。即使播放器稍后才申请租约，也不得认领同键的新成品。
      return verified(result);
    } finally {
      _releaseReader(key);
    }
  }

  void _releaseReader(String key) {
    if (_readers[key] == 1) {
      _readers.remove(key);
    } else {
      _readers[key] = _readers[key]! - 1;
    }
  }

  Future<void> _delete(String key) async {
    if (_readers.containsKey(key)) throw StateError('正在校验离线文件');
    _tasks[key]?.ensureIdle();
    await _publications.remove(key)?._revoke();
    for (final published in [true, false]) {
      final dir = _path(key, published: published);
      if (await _type(dir) != FileSystemEntityType.notFound) {
        await dir.delete(recursive: true);
      }
    }
    _forget(key);
  }

  Future<void> discard(String key) => _serial(() async {
    await _checkRoot();
    if (_tasks.containsKey(key)) await _delete(key);
  });

  Future<void> deleteEpisode(String key) => _serial(() async {
    await _checkRoot();
    await _delete(key);
  });

  Future<void> deleteSubject(String subjectId) => _serial(() async {
    await _checkRoot();
    final selected = <String>[];
    for (final entry in _tasks.entries) {
      if (entry.value.id.subjectId == subjectId) {
        entry.value.ensureIdle();
        selected.add(entry.key);
      }
    }
    await for (final dir in _root.list(followLinks: false)) {
      final key = p.basename(dir.path);
      if (dir is! Directory || !_hash.hasMatch(key)) continue;
      try {
        if ((await _load(dir)).id.subjectId == subjectId) selected.add(key);
      } on FormatException catch (error, stack) {
        // 无法核实归属的目录只交给显式的损坏清理。
        campusLog(
          '[AnimeOffline] action=read_subject errorType=${error.runtimeType}\n$stack',
        );
      }
    }
    if (selected.any(_readers.containsKey)) throw StateError('正在校验离线文件');
    for (final key in selected) {
      await _delete(key);
    }
  });

  Future<void> cleanCorrupt() async {
    if (_closing != null) throw StateError('动漫离线存储已关闭');
    await _checkRoot();
    await for (final dir in _root.list(followLinks: false)) {
      final key = p.basename(dir.path);
      if (_hash.hasMatch(key)) await _verify(key, (dir) => dir, clean: true);
    }
  }
}

final class _ContentDigest implements Sink<Digest> {
  late final input = sha256.startChunkedConversion(this);
  late final String value;
  @override
  void add(Digest data) => value = data.toString();
  @override
  void close() {}
}

/// onChunk 串行等待 write。无声明长度时按块预扣，流中断只保留可续写的 MP4。
final class AnimeOfflineWriter {
  AnimeOfflineWriter._(
    this._store,
    this._task,
    this._key,
    this._name,
    this._part,
    this._file,
    this._offset,
    this._expected,
    this._digest,
  ) : _reserved = _expected ?? 0;

  final AnimeOfflineStore _store;
  final _Task _task;
  final String _key, _name;
  final File _part;
  final RandomAccessFile _file;
  final int _offset;
  final int? _expected;
  final _ContentDigest _digest;
  int _reserved;
  int _written = 0;
  Future<void>? _closing;

  Future<void> write(List<int> bytes) async {
    if (_closing != null) throw StateError('离线文件已关闭');
    if (_expected == null) {
      _store._charge(_key, bytes.length);
      _reserved += bytes.length;
    } else if (bytes.length > _expected - _written) {
      throw _invalid;
    }
    await _file.writeFrom(bytes);
    _digest.input.add(bytes);
    _written += bytes.length;
  }

  Future<void> finish() => _closing ??= _end(true);
  Future<void> close() => _closing ??= _end(false);

  Future<void> _end(bool publish) async {
    var saved = false;
    try {
      try {
        if (publish) {
          if (_written == 0 ||
              _expected != null && _expected != _written ||
              await _file.length() != _offset + _written) {
            throw _invalid;
          }
          await _file.flush();
        }
      } finally {
        await _file.close();
      }
      if (publish) {
        _digest.input.close();
        final asset = _Asset(_offset + _written, _digest.value, verified: true);
        await _part.rename(p.join(_part.parent.path, asset.staged(_name)));
        _task.files[_name] = asset;
        if (_name == _video) _task.partialBytes = 0;
        saved = true;
      }
    } finally {
      try {
        if (!saved) {
          if (_name == _video &&
              _task.etag != null &&
              _task.targetHash != null) {
            final size = await _length(_part);
            _task.partialBytes = size;
            _store._charge(_key, size - _offset - _reserved, existing: true);
            if (!publish && size > 0 && size == _offset + _written) {
              _digest.input.close();
              final checkpoint = _Asset(size, _digest.value);
              await _part.rename(
                p.join(_part.parent.path, '${checkpoint.staged(_name)}.part'),
              );
              _task.paused = checkpoint;
            }
          } else {
            await _part.delete();
            _store._charge(_key, -_reserved);
          }
        }
      } finally {
        _task.writing.remove(_name);
      }
    }
  }
}
