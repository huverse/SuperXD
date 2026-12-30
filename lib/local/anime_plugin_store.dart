import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:path/path.dart' as p;

import 'package:superxd/domain/campus_log.dart';
import 'package:superxd/local/anime_plugin_package.dart';

// [人工决策-2026-12-24 17:20:00] 增加已安装扩展容量，索引同时容纳仓库目录与设备规则。
const animePluginInstallLimit = 100;
const _registryLimit = 16 << 20;
const _headerLimit = 4096;
const _invalid = FormatException('动漫扩展存储异常');
final _hash = RegExp(r'^[0-9a-f]{64}$');

/// 三个槽位和授权状态在同一文件。回滚只消费上版，不能降低已经核对的最高版本。
final class AnimePluginState {
  const AnimePluginState._({
    required this.repoId,
    required this.current,
    this.previous,
    this.pending,
    this.enabled = false,
    this.revoked = false,
    required this._highest,
    required this._digest,
  });

  final String repoId;
  final AnimePluginPackage current;
  final AnimePluginPackage? previous;
  final AnimePluginPackage? pending;
  final bool enabled;
  final bool revoked;
  final int _highest;
  // 最高版撤回后保留版本号，清空摘要，禁止原包再次装入。
  final String? _digest;

  AnimePluginState _activate(AnimePluginPackage next) => AnimePluginState._(
    repoId: repoId,
    current: next,
    previous: revoked ? previous : current,
    enabled: enabled,
    highest: next.manifest.version,
    digest: next.sha256,
  );

  // 头部只记录长度和状态，紧接三个槽的原包。尾部校验和覆盖头部及原包，防止损坏改变启用位。
  Uint8List _encode() {
    final slots = [current, previous, pending];
    final bytes = BytesBuilder(copy: false)
      ..add(
        utf8.encode(
          jsonEncode({
            'format': 1,
            'repoId': repoId,
            'enabled': enabled,
            'revoked': revoked,
            'highest': _highest,
            'digest': _digest,
            'lengths': [for (final slot in slots) slot?.bytes.length ?? 0],
          }),
        ),
      )
      ..addByte(10);
    if (bytes.length > _headerLimit) throw _invalid;
    for (final slot in slots.nonNulls) {
      bytes.add(slot.bytes);
    }
    final content = bytes.takeBytes();
    return (BytesBuilder(copy: false)
          ..add(content)
          ..add(sha256.convert(content).bytes))
        .takeBytes();
  }

  static AnimePluginState _decode(String id, Uint8List bytes) {
    try {
      final end = bytes.length - 32;
      final body = Uint8List.sublistView(bytes, 0, end);
      if (sha256.convert(body) != Digest(Uint8List.sublistView(bytes, end))) throw _invalid;
      var offset = body.indexOf(10) + 1;
      if (offset == 0 || offset > _headerLimit) throw _invalid;
      final header = jsonDecode(utf8.decode(Uint8List.sublistView(body, 0, offset)));
      if (header case {
        'format': 1,
        'repoId': String repoId,
        'enabled': bool enabled,
        'revoked': bool revoked,
        'highest': int highest,
        'digest': String? digest,
        'lengths': [int currentLength, int previousLength, int pendingLength],
      }) {
        AnimePluginPackage? read(int size) {
          if (size == 0) return null;
          if (size < 0 || size > animePluginByteLimit || offset + size > end) throw _invalid;
          final package = parseAnimePluginPackage(Uint8List.sublistView(body, offset, offset + size));
          offset += size;
          if (package.manifest.id != id || package.manifest.version > highest) throw _invalid;
          return package;
        }

        final current = read(currentLength)!;
        final previous = read(previousLength);
        final pending = read(pendingLength);
        final version = current.manifest.version;
        if (!validAnimePluginId(repoId) ||
            offset != end ||
            enabled && revoked ||
            digest != null && !_hash.hasMatch(digest) ||
            version == highest && (revoked ? digest != null : digest != current.sha256) ||
            previous != null && previous.manifest.version >= version ||
            pending != null &&
                (pending.manifest.version <= version ||
                    pending.manifest.version != highest ||
                    pending.sha256 != digest)) {
          throw _invalid;
        }
        return AnimePluginState._(
          repoId: repoId,
          current: current,
          previous: previous,
          pending: pending,
          enabled: enabled,
          revoked: revoked,
          highest: highest,
          digest: digest,
        );
      }
    } catch (_) {
      // JSON 和解码异常中可能含有原包内容。
      throw _invalid;
    }
    throw _invalid;
  }
}

/// [base] 为设备的应用支持目录。仓库索引保留一份，每个扩展最多留三个原包。
final class AnimePluginStore {
  AnimePluginStore(Directory base) : _base = p.normalize(base.absolute.path);

  final String _base;
  String get _root => p.join(_base, 'toolbox', 'anime', 'extensions');

  // 同一 isolate 的多个工作区按目录互斥。服务层复合操作和底层单文件操作分别排队。
  static final _tails = <(String, bool), Completer<void>>{};

  Future<T> withRegistry<T>(Future<T> Function() action) => _serialize(action, registry: true);

  Future<T> _serialize<T>(Future<T> Function() action, {bool registry = false}) async {
    final key = (_root, registry);
    final previous = _tails[key];
    final done = Completer<void>();
    _tails[key] = done;
    try {
      if (previous != null) await previous.future;
      if (!registry) await _prepare();
      return await action();
    } finally {
      if (identical(_tails[key], done)) _tails.remove(key);
      done.complete();
    }
  }

  Future<FileSystemEntityType> _type(String path) => FileSystemEntity.type(path, followLinks: false);

  Future<void> _prepare() async {
    var path = _base;
    for (final segment in ['', 'toolbox', 'anime', 'extensions']) {
      if (segment.isNotEmpty) path = p.join(path, segment);
      final type = await _type(path);
      if (type == FileSystemEntityType.directory) continue;
      if (type != FileSystemEntityType.notFound) throw _invalid;
      await Directory(path).create(recursive: segment.isEmpty);
      if (await _type(path) != FileSystemEntityType.directory) throw _invalid;
    }
  }

  File _file(String id) {
    if (!validAnimePluginId(id)) throw _invalid;
    // 扩展标识区分大小写。按 ASCII 字节编码，避免在不区分大小写的卷上误删另一个来源。
    final name = id.codeUnits.map((unit) => unit.toRadixString(16)).join();
    return File(p.join(_root, '$name.slots'));
  }

  Future<List<String>> list() => _serialize(_list);

  Future<List<String>> _list() async {
    final ids = <String>[];
    await for (final entry in Directory(_root).list(followLinks: false)) {
      if (p.extension(entry.path) != '.slots') continue;
      final name = p.basenameWithoutExtension(entry.path);
      if (entry is! File ||
          name.length.isOdd ||
          !RegExp(r'^[0-9a-f]+$').hasMatch(name) ||
          ids.length >= animePluginInstallLimit) {
        throw _invalid;
      }
      final id = String.fromCharCodes([
        for (var i = 0; i < name.length; i += 2) int.parse(name.substring(i, i + 2), radix: 16),
      ]);
      if (!validAnimePluginId(id)) throw _invalid;
      ids.add(id);
    }
    return ids..sort();
  }

  Future<Uint8List?> _read(File file, int limit) async {
    final type = await _type(file.path);
    if (type == FileSystemEntityType.notFound) return null;
    if (type != FileSystemEntityType.file) throw _invalid;
    final handle = await file.open();
    try {
      final length = await handle.length();
      if (length <= 0 || length > limit) throw _invalid;
      final bytes = await handle.read(length + 1);
      if (bytes.length != length) throw _invalid;
      return bytes;
    } finally {
      await handle.close();
    }
  }

  Future<File> _cleanStage() async {
    final temp = File(p.join(_root, '.writing'));
    final type = await _type(temp.path);
    if (type == FileSystemEntityType.notFound) return temp;
    if (type != FileSystemEntityType.file) throw _invalid;
    await temp.delete();
    return temp;
  }

  Future<void> _write(File file, Uint8List bytes, [void Function()? beforeCommit]) async {
    final type = await _type(file.path);
    if (type != FileSystemEntityType.notFound && type != FileSystemEntityType.file) throw _invalid;
    final temp = await _cleanStage();
    await temp.create(exclusive: true);
    try {
      await temp.writeAsBytes(bytes, flush: true);
      beforeCommit?.call();
      await temp.rename(file.path);
    } catch (_) {
      await _cleanStage();
      rethrow;
    }
  }

  File get _registry => File(p.join(_root, 'registry.json'));

  // 多个句柄即使在文件时间戳精度内连续提交，也不能复用提交前的图标目录。
  // 跨进程替换或删除另核对文件状态。序号只用于判定内存缓存，不作持久水位。
  static int _registryWrites = 0;

  Future<Object> registryRevision() => _serialize(() async {
    final file = _registry;
    final type = await _type(file.path);
    if (type == FileSystemEntityType.notFound) return (_registryWrites, type);
    if (type != FileSystemEntityType.file) throw _invalid;
    final stat = await file.stat();
    if (stat.type != FileSystemEntityType.file) throw _invalid;
    return (_registryWrites, stat.changed, stat.modified, stat.size);
  });

  Future<Map<String, dynamic>> readRegistry() => _serialize(() async {
    final bytes = await _read(_registry, _registryLimit);
    if (bytes == null) return <String, dynamic>{};
    try {
      return jsonDecode(utf8.decode(bytes)) as Map<String, dynamic>;
    } catch (_) {
      throw _invalid;
    }
  });

  Future<void> writeRegistry(Map<String, dynamic> data, {void Function()? beforeCommit}) => _serialize(() async {
    final bytes = utf8.encode(jsonEncode(data));
    if (bytes.length > _registryLimit) throw _invalid;
    await _write(_registry, bytes, beforeCommit);
    _registryWrites++;
  });

  Future<AnimePluginState?> read(String id) => _serialize(() => _load(id));

  Future<AnimePluginState?> _load(String id) async {
    final bytes = await _read(_file(id), _headerLimit + 3 * animePluginByteLimit + 32);
    return bytes == null ? null : AnimePluginState._decode(id, bytes);
  }

  Future<void> _save(AnimePluginState state, [void Function()? beforeCommit]) =>
      _write(_file(state.current.manifest.id), state._encode(), beforeCommit);

  Future<AnimePluginState> _require(String id) async => await _load(id) ?? (throw StateError('动漫扩展未安装'));

  Future<void> install(AnimePluginPackage package, {required String repoId, void Function()? beforeCommit}) =>
      _serialize(() async {
    if (!validAnimePluginId(repoId)) throw _invalid;
    final id = package.manifest.id;
    final old = await _load(id);
    final version = package.manifest.version;
    if (old == null) {
      if ((await _list()).length >= animePluginInstallLimit) throw StateError('动漫扩展存储已满');
      // [人工决策-2026-12-24 17:20:00] 首次安装直接启用。升级沿用用户开关，不恢复已撤销的授权。
      return _save(AnimePluginState._(
        repoId: repoId,
        current: package,
        enabled: true,
        highest: version,
        digest: package.sha256,
      ), beforeCommit);
    }
    if (old.repoId != repoId || version < old._highest || version == old._highest && package.sha256 != old._digest) {
      throw StateError('扩展来源或版本不符');
    }
    if (old.current.sha256 == package.sha256 || old.pending?.sha256 == package.sha256) return;
    if (package.manifest.expandsPermissions(old.current.manifest)) {
      return _save(
        AnimePluginState._(
          repoId: repoId,
          current: old.current,
          previous: old.previous,
          pending: package,
          enabled: old.enabled,
          revoked: old.revoked,
          highest: version,
          digest: package.sha256,
        ), beforeCommit,
      );
    }
    await _save(old._activate(package), beforeCommit);
  });

  Future<void> approvePending(String id, {required String expectedSha256}) => _serialize(() async {
    final old = await _require(id);
    final pending = old.pending;
    if (pending == null || pending.sha256 != expectedSha256) throw StateError('待审扩展已变更');
    await _save(old._activate(pending));
  });

  Future<void> rollback(String id) => _serialize(() async {
    final old = await _require(id);
    final previous = old.previous ?? (throw StateError('没有可用的上版'));
    await _save(
      AnimePluginState._(
        repoId: old.repoId,
        current: previous,
        enabled: old.enabled && !previous.manifest.expandsPermissions(old.current.manifest),
        highest: old._highest,
        digest: old._digest,
      ),
    );
  });

  Future<void> setEnabled(String id, bool enabled) => _serialize(() async {
    final old = await _require(id);
    if (enabled && old.revoked) throw StateError('扩展已撤回');
    if (old.enabled == enabled) return;
    await _save(
      AnimePluginState._(
        repoId: old.repoId,
        current: old.current,
        previous: old.previous,
        pending: old.pending,
        enabled: enabled,
        revoked: old.revoked,
        highest: old._highest,
        digest: old._digest,
      ),
    );
  });

  Future<void> withdraw(String id, int version, {required String repoId}) => withdrawAll(id, {version}, repoId: repoId);

  /// 移仓只取消运行授权和待审版本，保留当前及上版与最高版本校验。可在中断后重放。
  Future<bool> detach(String id, {required String repoId}) => _serialize(() async {
    final AnimePluginState? old;
    try {
      old = await _load(id);
    } on FormatException catch (error, stack) {
      // 损坏包不可运行，不阻止其他包撤权。写入错误必须透传，留待重开补做。
      campusLog('[Anime] action=detachExtension errorType=${error.runtimeType}\n$stack');
      return false;
    }
    if (old == null || old.repoId != repoId) return false;
    if (old.enabled || old.pending != null) {
      await _save(AnimePluginState._(
        repoId: repoId,
        current: old.current,
        previous: old.previous,
        revoked: old.revoked,
        highest: old._highest,
        digest: old._digest,
      ));
    }
    return true;
  });

  Future<void> withdrawAll(String id, Set<int> versions, {required String repoId}) => _serialize(() async {
    final old = await _load(id);
    if (old == null || old.repoId != repoId) return;
    final current = !old.revoked && versions.contains(old.current.manifest.version);
    final previous = versions.contains(old.previous?.manifest.version);
    final pending = versions.contains(old.pending?.manifest.version);
    final highest = old._digest != null && versions.contains(old._highest);
    if (!current && !previous && !pending && !highest) return;
    await _save(
      AnimePluginState._(
        repoId: repoId,
        current: old.current,
        previous: previous ? null : old.previous,
        pending: pending ? null : old.pending,
        enabled: old.enabled && !current,
        revoked: old.revoked || current,
        highest: old._highest,
        digest: highest ? null : old._digest,
      ),
    );
  });

  Future<void> uninstall(String id) => _serialize(() async {
    final file = _file(id);
    await _cleanStage();
    final type = await _type(file.path);
    if (type == FileSystemEntityType.notFound) return;
    if (type != FileSystemEntityType.file) throw _invalid;
    await file.delete();
  });
}
