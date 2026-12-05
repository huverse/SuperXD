import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:superxd/domain/campus_log.dart';
import 'package:superxd/domain/compact_storage.dart';
import 'package:superxd/domain/edu_plugin.dart';

class FileEduDistribution implements EduDistributionStorage {
  FileEduDistribution(this.directory, {this.readSnapshot});
  final Directory directory;
  final Future<Uint8List?> Function()? readSnapshot;
  @override
  Future<Uint8List?> snapshot() async => readSnapshot?.call();

  String _key(String id) => sha256.convert(utf8.encode(id)).toString();
  File _file(String name) => File('${directory.path}/$name.json');
  Future<void> _write(File file, Object? value, {bool compress = false}) async {
    await directory.create(recursive: true);
    final tmp = File('${file.path}.tmp');
    try {
      final raw = utf8.encode(jsonEncode(value));
      await tmp.writeAsBytes(
        compress ? encodeCompactFileBytes(raw) : raw,
        flush: true,
      );
      await tmp.rename(file.path);
    } finally {
      if (await tmp.exists()) await tmp.delete();
    }
  }

  Future<Map<String, dynamic>?> _read(File file, int limit) async {
    if (!await file.exists()) return null;
    if (await file.length() > limit) {
      throw const FormatException('file too large');
    }
    final bytes = decodeCompactFileBytes(
      await file.readAsBytes(),
      maxExpandedBytes: limit,
    );
    return jsonDecode(utf8.decode(bytes)) as Map<String, dynamic>;
  }

  @override
  Future<EduCachedCatalog> catalog() async {
    try {
      final map = await _read(_file('catalog'), eduCatalogEnvelopeLimit * 2);
      return (
        bytes: map?['bytes'] == null
            ? null
            : base64Decode(map!['bytes'] as String),
        etag: map?['etag'] as String?,
        checkedAt: DateTime.tryParse(map?['checkedAt'] as String? ?? ''),
      );
    } catch (error, stack) {
      campusLog(
        '[EduPlugins] action=read_catalog errorType=${error.runtimeType}\n$stack',
      );
      return (bytes: null, etag: null, checkedAt: null);
    }
  }

  @override
  Future<void> saveCatalog(EduCachedCatalog catalog) =>
      _write(
        _file('catalog'),
        {
          'bytes': catalog.bytes == null ? null : base64Encode(catalog.bytes!),
          'etag': catalog.etag,
          'checkedAt': catalog.checkedAt?.toUtc().toIso8601String(),
        },
        compress: true,
      );
  @override
  Future<List<EduSignedVersions>> versions(EduPluginReader read) async {
    final records = <EduSignedVersions>[];
    if (!await directory.exists()) return records;
    await for (final file in directory.list(followLinks: false)) {
      if (file is! File ||
          !RegExp(r'/signed-[a-f0-9]{64}\.json$').hasMatch(file.path)) {
        continue;
      }
      try {
        final map = await _read(file, eduPluginPackageLimit * 3);
        InstalledEduPlugin? decode(Object? value) {
          if (value == null) return null;
          try {
            final record = value as Map,
                bytes = base64Decode(record['bytes'] as String);
            if (bytes.length > eduPluginPackageLimit ||
                sha256.convert(bytes).toString() != record['hash']) {
              throw const FormatException('digest');
            }
            final package = read(bytes);
            if (_file('signed-${_key(package.manifest.id)}').path !=
                file.path) {
              throw const FormatException('plugin id');
            }
            return InstalledEduPlugin(
              package: package,
              installedAt: DateTime.parse(record['at'] as String).toUtc(),
              source: EduPluginSource.catalog,
            );
          } catch (error, stack) {
            campusLog(
              '[EduPlugins] action=read_version errorType=${error.runtimeType}\n$stack',
            );
            return null;
          }
        }

        final current = decode(map?['current']);
        if (current != null) {
          records.add(EduSignedVersions(current, decode(map?['previous'])));
        }
      } catch (error, stack) {
        campusLog(
          '[EduPlugins] action=read_versions errorType=${error.runtimeType}\n$stack',
        );
      }
      if (records.length == eduSignedInstallLimit) break;
    }
    return records;
  }

  @override
  Future<void> saveVersions(EduSignedVersions versions) {
    Map<String, Object?> encode(InstalledEduPlugin p) => {
      'bytes': base64Encode(p.package.bytes),
      'at': p.installedAt.toUtc().toIso8601String(),
      'hash': p.package.digest,
    };
    return _write(
      _file('signed-${_key(versions.current.package.manifest.id)}'),
      {
        'current': encode(versions.current),
        'previous': versions.previous == null
            ? null
            : encode(versions.previous!),
      },
    );
  }

  Future<void> _delete(String name) async {
    final file = _file(name);
    if (await file.exists()) await file.delete();
  }

  @override
  Future<void> removeVersions(String id) => _delete('signed-${_key(id)}');
  @override
  Future<EduPluginScope?> consent(String id) async {
    try {
      final map = await _read(
        _file('consent-${_key(id)}'),
        eduPluginExpandedLimit,
      );
      return map == null ? null : EduPluginScope.fromJson(map);
    } catch (error, stack) {
      campusLog(
        '[EduPlugins] action=read_consent errorType=${error.runtimeType}\n$stack',
      );
      return null;
    }
  }

  @override
  Future<void> saveConsent(String id, EduPluginScope? scope) => scope == null
      ? _delete('consent-${_key(id)}')
      : _write(_file('consent-${_key(id)}'), scope.toJson());

  @override
  Future<List<EduCatalogSchool>> retainedSchools(
    Set<String> bound, {
    required bool prune,
  }) async {
    final keep = {for (final id in bound) 'school-${_key(id)}.json': id};
    final result = <EduCatalogSchool>[];
    if (!await directory.exists()) return result;
    await for (final file in directory.list(followLinks: false)) {
      if (file is! File) continue;
      final name = file.uri.pathSegments.last;
      if (!RegExp(r'^school-[0-9a-f]{64}\.json$').hasMatch(name)) continue;
      try {
        if (!keep.containsKey(name)) {
          if (prune) await file.delete();
          continue;
        }
        final map = await _read(file, eduCatalogPayloadLimit);
        final school = EduCatalogSchool.parse(map, 'school', {});
        if (school.profile.id == keep[name]) result.add(school);
      } catch (error, stack) {
        campusLog(
          '[EduPlugins] action=read_school errorType=${error.runtimeType}\n$stack',
        );
      }
    }
    return result;
  }

  @override
  Future<void> retainSchool(EduCatalogSchool school) =>
      _write(_file('school-${_key(school.profile.id)}'), school.toJson());
  @override
  Future<EduPluginNotice?> candidate(String id) async {
    try {
      final map = await _read(
        _file('candidate-${_key(id)}'),
        eduPluginExpandedLimit,
      );
      if (map == null) return null;
      return EduPluginNotice(
        id,
        map['hash'] as String,
        EduPluginScope.fromJson(map['scope']),
        EduPluginScope.fromJson(map['added']),
        List<String>.from(map['maintainers'] as List),
        true,
      );
    } catch (error, stack) {
      campusLog(
        '[EduPlugins] action=read_candidate errorType=${error.runtimeType}\n$stack',
      );
      return null;
    }
  }

  @override
  Future<void> saveCandidate(String id, EduPluginNotice? notice) =>
      notice == null
      ? _delete('candidate-${_key(id)}')
      : _write(_file('candidate-${_key(id)}'), {
          'hash': notice.digest,
          'scope': notice.scope.toJson(),
          'added': notice.added.toJson(),
          'maintainers': notice.maintainers,
        });
}
