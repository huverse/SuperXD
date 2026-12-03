import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';

import 'package:superxd/domain/campus_log.dart';
import 'package:superxd/domain/edu_plugin.dart';

// 设备级文件，每插件只留当前包和安装时刻；编排层共用锁保护增删。
class FileEduPluginStorage implements EduPluginStorage {
  FileEduPluginStorage(this.directory);
  final Directory directory;
  File _file(String id) =>
      File('${directory.path}/${sha256.convert(utf8.encode(id))}.json');
  @override
  Future<List<EduPluginStoredFile>> load() async {
    if (!await directory.exists()) return [];
    final records = <EduPluginStoredFile>[];
    await for (final entry in directory.list()) {
      if (records.length >= eduPluginInstallLimit) break;
      if (entry is! File ||
          !RegExp(r'/[a-f0-9]{64}\.json$').hasMatch(entry.path)) {
        continue;
      }
      try {
        if (await entry.length() > 2 * eduPluginPackageLimit) {
          throw const FormatException('plugin file too large');
        }
        final chunks = <int>[];
        await for (final chunk in entry.openRead()) {
          if (chunks.length + chunk.length > 2 * eduPluginPackageLimit) {
            throw const FormatException('plugin file too large');
          }
          chunks.addAll(chunk);
        }
        final decoded = jsonDecode(utf8.decode(chunks));
        if (decoded is! Map ||
            decoded['version'] != 1 ||
            decoded['bytes'] is! String ||
            decoded['installedAt'] is! String) {
          throw const FormatException('plugin record');
        }
        final bytes = base64Decode(decoded['bytes'] as String),
            installed = DateTime.parse(decoded['installedAt'] as String)
                .toUtc();
        if (bytes.length > eduPluginPackageLimit) {
          throw const FormatException('plugin size');
        }
        records.add(EduPluginStoredFile(bytes, installed));
      } catch (error, stack) {
        campusLog(
          '[EduPlugins] action=read errorType=${error.runtimeType}\n$stack',
        );
      }
    }
    return records;
  }

  @override
  Future<void> save(InstalledEduPlugin plugin) async {
    await directory.create(recursive: true);
    final target = _file(plugin.package.manifest.id),
        pending = File('${_file(plugin.package.manifest.id).path}.tmp');
    await pending.writeAsString(
      jsonEncode({
        'version': 1,
        'installedAt': plugin.installedAt.toUtc().toIso8601String(),
        'bytes': base64Encode(plugin.package.bytes),
      }),
      flush: true,
    );
    await pending.rename(target.path);
  }

  @override
  Future<void> remove(String id) async {
    final file = _file(id);
    if (await file.exists()) await file.delete();
  }
}
