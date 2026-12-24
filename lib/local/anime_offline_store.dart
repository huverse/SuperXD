import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:path/path.dart' as p;
import 'package:superxd/domain/anime_export.dart';
import 'package:superxd/domain/anime_models.dart';
import 'package:superxd/domain/anime_sync_models.dart' show AnimeSyncLocalFollow;
import 'package:superxd/domain/campus_log.dart';

const _invalid = FormatException('动漫离线文件不完整或已损坏');
const _video = 'video.mp4';
const _playlist = 'playlist.m3u8';
const _meta = 'meta.json';
const _fileLimit = 16388;
const _metaLimit = 2 << 20;
const _previewMediaBytes = 64 << 10;
const _subtitleNames = ['subtitle.srt', 'subtitle.vtt', 'subtitle.ass'];
const _sidecarNames = ['danmaku.json', ..._subtitleNames];
AnimeSidecarKind _sidecarKind(String name) =>
    name == 'danmaku.json' ? AnimeSidecarKind.danmaku : AnimeSidecarKind.subtitle;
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
    this.sourceDigest,
    this._sourceRef,
    this._searchAlias = '',
  });

  final String subjectId, episodeId, sourceId, roadKey;
  final String? sourceDigest;
  final String? _sourceRef;
  final String _searchAlias;

  // [人工决策-2026-12-24 17:20:00] 暂存记录携带公开条目与别名供恢复使用，不参与任务键。
  String? get sourceRef => animeResumableSourceRef(_sourceRef, sourceDigest);
  String get searchAlias => sourceDigest != null && AnimeSyncLocalFollow.isPortableTitle(_searchAlias) ? _searchAlias : '';

  Map<String, Object?> get _recovery => {
    'sourceRef': ?sourceRef,
    if (searchAlias.isNotEmpty) 'searchAlias': searchAlias,
  };

  // 旧任务没有保存来源条目，保留原目录和原键，不能按片名猜测所属版本。
  AnimeOfflineId get legacy => AnimeOfflineId(
    subjectId: subjectId,
    episodeId: episodeId,
    sourceId: sourceId,
    roadKey: roadKey,
  );

  List<String> get _fields => [
    subjectId, episodeId, sourceId, roadKey, ?animeSourceDigest(sourceDigest),
  ];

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
  _Task(this.id, {this.claimed = false});
  AnimeOfflineId id;
  bool claimed;
  String? plan, etag, targetHash;
  int? total;
  int metaBytes = 0, partialBytes = 0;
  _Asset? paused;
  String get partialName => '${paused?.staged(_video) ?? _video}.part';
  _ContentDigest? resumeDigest;
  final files = <String, _Asset>{};
  final requested = <AnimeSidecarKind>{};
  bool missingSidecar = false;
  Map<AnimeSidecarKind, AnimeSidecarStatus> get sidecarStatus => {
    for (final kind in requested) kind: AnimeSidecarStatus.failed,
    if (files.containsKey('danmaku.json'))
      AnimeSidecarKind.danmaku: AnimeSidecarStatus.completed,
    if (_subtitleNames.any(files.containsKey))
      AnimeSidecarKind.subtitle: AnimeSidecarStatus.completed,
  };
  final writing = <String>{};
  bool publishing = false;

  void ensureIdle() {
    if (publishing || writing.isNotEmpty) throw StateError('该任务仍在写入');
  }

  Map<String, Object?> metadata(bool publish) => {
    'id': id._fields,
    if (!publish || requested.isNotEmpty) ...id._recovery,
    if (claimed) 'claim': true,
    'plan': ?plan,
    if (!publish) ...{
      'etag': ?etag,
      'targetHash': ?targetHash,
      'total': ?total,
    },
    if (publish && requested.isNotEmpty)
      'sidecars': [for (final kind in requested) kind.name],
    if (publish)
      'files': {
        for (final e in files.entries) e.key: [e.value.length, e.value.digest],
      },
  };

  static _Task decode(Object? data, String key) {
    if (data case {
      'id': [String subject, String episode, String source, String road, ...final tail],
    }) {
      var id = AnimeOfflineId(
        subjectId: subject,
        episodeId: episode,
        sourceId: source,
        roadKey: road,
        sourceRef: data['sourceRef'] is String ? data['sourceRef'] as String : null,
        searchAlias: data['searchAlias'] is String ? data['searchAlias'] as String : '',
        sourceDigest: switch (tail) {
          [] => null,
          [String digest] => digest,
          _ => throw _invalid,
        },
      );
      // 换键时先写双身份清单，目录原子更名是提交点。此前中断仍按旧任务读取。
      if (id.taskKey != key) {
        if (data['claim'] != true || id.sourceDigest == null || id.legacy.taskKey != key) throw _invalid;
        id = id.legacy;
      }
      final task = _Task(id, claimed: id.sourceDigest != null && data['claim'] == true);
      final json = data as Map<String, Object?>;
      String? field(String name, RegExp pattern) => switch (json[name]) {
        null => null,
        String text when pattern.hasMatch(text) => text,
        _ => throw _invalid,
      };
      task.plan = field('plan', _hash);
      task.targetHash = field('targetHash', _hash);
      task.etag = field('etag', AnimeOfflineStore.strongTag);
      if (json['sidecars'] case final List<Object?> names) {
        for (final kind in AnimeSidecarKind.values) {
          if (names.take(AnimeSidecarKind.values.length).contains(kind.name)) task.requested.add(kind);
        }
      }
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
          final sidecar = _sidecarNames.contains(entry.key);
          if (entry.value case [int length, String digest]
              when length > 0 && _hash.hasMatch(digest) && (!sidecar || length <= 8 << 20)) {
            task.files[entry.key] = _Asset(length, digest);
          } else if (sidecar) {
            task.requested.add(_sidecarKind(entry.key));
            task.missingSidecar = true;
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
  final task = _Task.decode(
    jsonDecode(await _text(_file(dir, _meta), _metaLimit)),
    p.basename(dir.path),
  );
  // 附件先登记摘要再原子移入文件。两步之间进程退出时，仅把缺失附件恢复为待重试。
  if (p.basename(dir.parent.path) != '.staging') {
    for (final name in _sidecarNames) {
      if (!task.files.containsKey(name)) continue;
      // 旧成品没有单列附件声明，仍可由原清单中的文件名识别附件。
      task.requested.add(_sidecarKind(name));
      if (await _type(_file(dir, name)) == FileSystemEntityType.notFound) {
        task.missingSidecar = true;
        task.files.remove(name);
      }
    }
  }
  return task;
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
  // 与计费目录同生共灭。清除队列显示记录不应导致历史续播转向网络。
  final _published = <String, AnimeOfflineId>{};

  // 旧进度无摘要，只能使用用户认领的确切版本。删除成品时一并释放别名。
  final _claims = <String, AnimeOfflineId>{};
  AnimeOfflineId resumeLegacy(AnimeOfflineId id) {
    final key = id.taskKey;
    return _published[key] ?? _claims[key] ?? id;
  }

  void _rememberPublished(String key, _Task task) {
    _published[key] = task.id;
    if (task.claimed) _claims[task.id.legacy.taskKey] = task.id;
  }

  bool hasPublished(String key) => _published.containsKey(key);
  Iterable<AnimeOfflineId> publishedFor(String subjectId) => _published.values.where((id) => id.subjectId == subjectId);
  int _quota;
  int _used = 0;
  bool _quotaReady = false;
  int get usedBytes => _used;
  int get quotaBytes => _quota;
  set quotaBytes(int value) {
    if (value < 0) throw RangeError.value(value);
    _quota = value;
  }

  Future<void> _tail = Future.value();
  Future<void>? _closing;
  final _publications = <String, AnimeOfflinePublication>{};
  void Function(String key, AnimeSidecarKind kind)? onInvalidSidecar;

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
    if (!existing && !_quotaReady) throw StateError('离线配额尚未核算');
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
    final id = _published.remove(key);
    if (_claims.isNotEmpty && id != null) {
      final legacy = id.legacy.taskKey;
      if (identical(_claims[legacy], id)) _claims.remove(legacy);
    }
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
    _quotaReady = false;
    await _checkRoot(create: true);
    _tasks.clear();
    _charges.clear();
    _published.clear();
    _claims.clear();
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
    _quotaReady = true;
    return [for (final task in _tasks.values) task.id];
  });

  /// 复用对账时找到的目录，只读成品身份，不提前扫描视频内容。播放前仍须经 readable 复验。
  Future<List<AnimeOfflineId>> publishedIds({
    required int limit,
    required Set<String> exclude,
    void Function(String, Map<AnimeSidecarKind, AnimeSidecarStatus>)? onSidecars,
  }) => _serial(() async {
    await _checkRoot();
    final result = <AnimeOfflineId>[];
    for (final key in _charges.keys) {
      if (result.length >= limit && _published.containsKey(key)) continue;
      if (_tasks.containsKey(key) || exclude.contains(key)) continue;
      try {
        final task = await _load(_path(key, published: true));
        if (task.files.containsKey(_video) ==
            task.files.containsKey(_playlist)) {
          throw _invalid;
        }
        _rememberPublished(key, task);
        if (result.length >= limit) continue;
        result.add(task.id);
        onSidecars?.call(key, task.sidecarStatus);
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

  /// 只在用户认领后换键。新旧元数据共存期间仍受配额约束，文件和分片不复制。
  Future<void> claimLegacy(AnimeOfflineId id, {required bool published}) => _serial(() async {
    await _checkRoot();
    final key = id.taskKey;
    final oldKey = id.legacy.taskKey;
    if (key == oldKey || _readers.containsKey(oldKey) || _charges.containsKey(key) ||
        await _type(_path(key, published: true)) != FileSystemEntityType.notFound ||
        await _type(_path(key)) != FileSystemEntityType.notFound) {
      throw StateError('离线任务正在使用或已有此版本');
    }
    final dir = _path(oldKey, published: published);
    final task = published ? await _load(dir) : await _task(oldKey);
    task.ensureIdle();
    final meta = _file(dir, _meta);
    final previous = await _length(meta);
    if (task.id.sourceDigest != null || previous == 0 || !published && previous != task.metaBytes) throw _invalid;
    final bytes = utf8.encode(jsonEncode({
      ...task.metadata(published),
      'id': id._fields,
      if (!published || task.requested.isNotEmpty) ...id._recovery,
      'claim': true,
    }));
    if (bytes.length > _metaLimit) throw _invalid;
    final temp = _file(_staging, '.claim-$key');
    _charge(oldKey, bytes.length);
    var saved = false;
    try {
      await temp.create(exclusive: true);
      await temp.writeAsBytes(bytes, flush: true);
      await temp.rename(meta.path);
      saved = true;
      task.metaBytes = bytes.length;
      await _publications.remove(oldKey)?._revoke();
      await dir.rename(_path(key, published: published).path);
    } finally {
      _charge(oldKey, saved ? -previous : -bytes.length);
      if (!saved && await _type(temp) == FileSystemEntityType.file) await temp.delete();
    }
    _charges[key] = _charges.remove(oldKey)!;
    task.id = id;
    task.claimed = true;
    if (published) {
      _published.remove(oldKey);
      _rememberPublished(key, task);
    } else {
      _tasks.remove(oldKey);
      _tasks[key] = task;
    }
  });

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

  // 只用于判断是否尝试复用断点，实际写入仍经 prepare 和 open 复核。
  bool matchesPlan(String key, String fingerprint) => _tasks[key]?.plan == fingerprint;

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
    final replacement = _Task(task.id, claimed: task.claimed)..plan = fingerprint;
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

  Future<bool> hasFile(String key, String name) async =>
      await verifiedLength(key, name) != null;

  /// 复用暂存前校验摘要，将实际长度交给下载进度，避免再次读取文件。
  Future<int?> verifiedLength(String key, String name) async {
    final task = await _serial(() async {
      final task = await _task(key);
      if (!task.writing.add(name)) throw StateError('文件正在使用');
      return task;
    });
    try {
      final asset = task.files[name];
      if (asset == null) return null;
      final file = _file(_path(key), asset.staged(name));
      if (await _matches(file, asset)) return asset.length;
      await _removeFile(key, file, asset.length);
      task.files.remove(name);
      return null;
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
        final updated = _Task(task.id, claimed: task.claimed)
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
  Future<void> commit(String key, {
    void Function()? beforePublish,
    Set<AnimeSidecarKind> sidecars = const {},
  }) async {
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
      task.requested
        ..clear()
        ..addAll(sidecars);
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
          _rememberPublished(key, task);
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

  /// 只给已发布的同一集补齐声明过的附件。正文、清单都先在暂存区写完，
  /// 失败或取消时不移动主视频，也不撤销已有播放租约。
  Future<void> addSidecar(
    String key,
    String name,
    List<int> data, {
    required Future<void> Function() authorize,
    required void Function() beforePublish,
    required Future<void> cancel,
  }) async {
    while (true) {
      // 网络授权回调可能等待系统状态，不能占用其它剧集的元数据锁。
      await authorize();
      Future<void>? wait;
      await _serial(() async {
        if (_readers.containsKey(key)) {
          wait = (_readersDone[key] ??= Completer<void>()).future;
          return;
        }
        await _writeSidecar(key, name, data, beforePublish);
      });
      if (wait == null) return;
      // 当前集导出、校验期间不持有全局锁。取消时可立即释放队列并发槽。
      if (!await Future.any([wait!.then((_) => true), cancel.then((_) => false)])) {
        throw StateError('附件下载已取消');
      }
    }
  }

  Future<void> _writeSidecar(
    String key, String name, List<int> data, void Function() beforePublish,
  ) async {
    final kind = switch (name) {
      'danmaku.json' => AnimeSidecarKind.danmaku,
      'subtitle.srt' || 'subtitle.vtt' || 'subtitle.ass' => AnimeSidecarKind.subtitle,
      _ => throw _invalid,
    };
    if (data.isEmpty || data.length > (kind == AnimeSidecarKind.danmaku ? 8 << 20 : 2 << 20)) throw _invalid;
    await _checkRoot();
    final dir = _path(key, published: true);
    final task = await _load(dir);
    final staged = _path(key);
    final target = _file(dir, name);
    if (task.sidecarStatus[kind] != AnimeSidecarStatus.failed ||
        task.files.length >= _fileLimit ||
        await _type(target) != FileSystemEntityType.notFound ||
        await _type(staged) != FileSystemEntityType.notFound) {
      throw _invalid;
    }
    final oldMeta = _file(dir, _meta);
    final previous = await _length(oldMeta);
    final file = _file(staged, name);
    var saved = false, published = false;
    beforePublish();
    _charge(key, data.length);
    try {
      await staged.create();
      await file.create(exclusive: true);
      await file.writeAsBytes(data, flush: true);
      final digest = (await sha256.bind(file.openRead()).first).toString();
      task.files[name] = _Asset(data.length, digest);
      await _save(key, task, publish: true);
      beforePublish();
      await _file(staged, _meta).rename(oldMeta.path);
      saved = true;
      beforePublish();
      await file.rename(target.path);
      published = true;
    } finally {
      _charge(key, saved ? -previous : -task.metaBytes);
      if (!published) _charge(key, -data.length);
      if (await _type(staged) == FileSystemEntityType.directory) {
        await staged.delete(recursive: true);
      }
    }
  }

  /// 已登记的附件损坏只移除这一份缓存，不能让损坏清理误删正常主片。
  /// 清单保留附件声明，重启后仍能确认哪些附件需要补齐。
  Future<void> _checkSidecar(FileSystemEntity file, String name, _Task task) async {
    final entry = task.files[name];
    if (entry != null && file is File && await _matches(file, entry)) return;
    await _serial(() async {
      final current = await _type(file);
      if (current == FileSystemEntityType.link) {
        await Link(file.path).delete();
      } else if (current == FileSystemEntityType.file) {
        await File(file.path).delete();
      } else if (current != FileSystemEntityType.notFound) {
        // 非普通附件不跟随、不递归清除。避免把异常目录归为损坏的主视频。
        throw StateError('离线附件路径无效');
      }
    });
    task.files.remove(name);
    task.missingSidecar = true;
  }

  Future<void> _validate(
    Directory dir,
    _Task task, {
    bool staged = false,
    bool preview = false,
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
      final name = p.basename(file.path);
      if (!staged && _sidecarNames.contains(name)) {
        expected.remove(name);
        await _checkSidecar(file, name, task);
      } else if (file is! File || !expected.remove(name)) {
        throw _invalid;
      }
    }
    if (!staged && expected.isNotEmpty) {
      // 并发校验可能已清掉损坏附件。复核剩余清单时只允许缺少附件。
      for (final name in _sidecarNames) {
        if (expected.remove(name)) {
          files.remove(name);
          task.missingSidecar = true;
        }
      }
    }
    if (expected.isNotEmpty) throw _invalid;
    // 每集只预读有界的短媒体。目录成品先写媒体、最后写清单，清单之后改动的媒体须提前复验。
    final publishedAt = preview ? await _file(dir, _meta).lastModified() : null;
    var previewBudget = _previewMediaBytes;
    for (final entry in files.entries) {
      if (!staged && _sidecarNames.contains(entry.key)) continue;
      if (publishedAt != null && (entry.key == _video || entry.key.startsWith('seg_'))) {
        if (entry.value.length > previewBudget) {
          final stat = await asset(entry.key).stat();
          if (stat.type != FileSystemEntityType.file || stat.size != entry.value.length) throw _invalid;
          if (!stat.modified.isAfter(publishedAt)) continue;
        } else {
          previewBudget -= entry.value.length;
        }
      }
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
    if (!staged && task.missingSidecar) {
      final key = p.basename(dir.path);
      final length = files.values.fold<int>(await _length(_file(dir, _meta)), (sum, file) => sum + file.length);
      _charge(key, length - (_charges[key] ?? 0), existing: true);
      for (final entry in task.sidecarStatus.entries) {
        if (entry.value == AnimeSidecarStatus.failed) onInvalidSidecar?.call(key, entry.key);
      }
    }
  }

  Future<Directory?> _readable(
    String key, {
    required bool preview,
    void Function(Map<AnimeSidecarKind, AnimeSidecarStatus>)? onSidecars,
  }) async {
    final dir = _path(key, published: true);
    if (await _type(dir) == FileSystemEntityType.notFound) return null;
    try {
      final task = await _load(dir);
      await _validate(dir, task, preview: preview);
      onSidecars?.call(task.sidecarStatus);
      return dir;
    } on FormatException catch (error, stack) {
      campusLog(
        '[AnimeOffline] action=validate errorType=${error.runtimeType}\n$stack',
      );
      return null;
    }
  }

  final _readers = <String, int>{};
  final _readersDone = <String, Completer<void>>{};

  Future<Directory?> readable(
    String key, {
    void Function(Map<AnimeSidecarKind, AnimeSidecarStatus>)? onSidecars,
  }) => _verify(key, (dir) => dir, onSidecars: onSidecars);

  Future<AnimeOfflinePublication?> publication(String key) => _verify(
    key,
    (dir) => _publications[key] ??= AnimeOfflinePublication._(dir),
  );

  /// 选集仅取得成品代次，切集时复验该代次的完整摘要后才交付播放与投屏权限。
  Future<({Directory directory, bool Function() isCurrent, Future<AnimeOfflinePublication> Function() verify})?>
  previewEpisode(String key) => _verify(key, (dir) {
    final original = _publications[key] ??= AnimeOfflinePublication._(dir);
    return (
      directory: dir,
      isCurrent: original.isCurrent,
      verify: () async {
        if (!original.isCurrent() || !identical(await publication(key), original) || !original.isCurrent()) {
          throw _invalid;
        }
        return original;
      },
    );
  }, preview: true);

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
    bool preview = false,
    void Function(AnimeCorruptArtifact)? onCorrupt,
    void Function(Map<AnimeSidecarKind, AnimeSidecarStatus>)? onSidecars,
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
      final result = await _readable(key, preview: preview, onSidecars: onSidecars);
      if (result == null && onCorrupt != null) {
        await _serial(() async {
          if (_tasks.containsKey(key)) return;
          final dir = _path(key, published: true);
          if (await _type(dir) != FileSystemEntityType.directory) return;
          final artifact = (taskKey: key, bytes: _charges[key] ?? 0);
          if (clean) {
            if (_readers[key] != 1) return;
            await _publications.remove(key)?._revoke();
            await dir.delete(recursive: true);
            _forget(key);
          }
          onCorrupt(artifact);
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
      _readersDone.remove(key)?.complete();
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

  /// 仅由用户主动触发整库校验。跳过仍在补写附件的队列项与暂存区。
  Future<List<AnimeCorruptArtifact>> listCorruptArtifacts({
    bool Function(String key)? skip,
  }) async {
    if (_closing != null) throw StateError('动漫离线存储已关闭');
    await _checkRoot();
    final result = <AnimeCorruptArtifact>[];
    await for (final dir in _root.list(followLinks: false)) {
      final key = p.basename(dir.path);
      if (dir is! Directory || !_hash.hasMatch(key) || skip?.call(key) == true) continue;
      await _verify(key, (dir) => dir, onCorrupt: result.add);
    }
    return result;
  }

  /// 预览后内容可能已修复。清理时在同一份读锁下再校验，成功才释放配额。
  Future<bool> cleanCorruptArtifact(String key) async {
    var removed = false;
    await _verify(key, (dir) => dir, clean: true, onCorrupt: (_) => removed = true);
    return removed;
  }

  Future<void> cleanCorrupt() async {
    for (final item in await listCorruptArtifacts()) {
      await cleanCorruptArtifact(item.taskKey);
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
