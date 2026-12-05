import 'dart:convert';
import 'dart:io';

import '../tool/edu_plugin_pack.dart' as pack;

import 'package:archive/archive.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:superxd/domain/edu_plugin.dart';
import 'package:superxd/edu/edu_plugin_package.dart';

import 'edu_plugin_manifest_test.dart' show sampleManifest;

List<int> packageBytes({
  Map<String, Object?>? manifest,
  String script = 'defineAdapter({});',
  String scriptName = 'index.js',
  List<ArchiveFile> extra = const [],
}) {
  final archive = Archive()
    ..add(
      ArchiveFile.string(
        'manifest.json',
        jsonEncode(manifest ?? sampleManifest()),
      ),
    )
    ..add(ArchiveFile.string(scriptName, script));
  for (final file in extra) {
    archive.add(file);
  }
  return ZipEncoder().encode(archive);
}

void main() {
  test('同一插件目录两次打包逐字节一致', () async {
    final dir = await Directory.systemTemp.createTemp('edu-pack-');
    try {
      await pack.main(['edu_plugins/kingo', '${dir.path}/first.sxdedu']);
      // ZIP 时间以两秒为一格，连续调用可能掩盖使用当前时间的缺陷。
      await Future<void>.delayed(const Duration(milliseconds: 2100));
      await pack.main(['edu_plugins/kingo', '${dir.path}/second.sxdedu']);
      expect(
        await File('${dir.path}/first.sxdedu').readAsBytes(),
        await File('${dir.path}/second.sxdedu').readAsBytes(),
      );
    } finally {
      await dir.delete(recursive: true);
    }
  });

  test('合格包与可选 LICENSE', () {
    final bytes = packageBytes(
      extra: [ArchiveFile.string('LICENSE', 'synthetic')],
    );
    final read = readEduPluginPackage(bytes, appBuild: 51);
    expect(read.script, 'defineAdapter({});');
    expect(read.digest, hasLength(64));
  });
  for (final name in [
    '../index.js',
    '/index.js',
    'folder/index.js',
    'index.js/',
    'extra.js',
  ]) {
    test('拒绝路径或多余文件 $name', () {
      expect(
        () =>
            readEduPluginPackage(packageBytes(scriptName: name), appBuild: 51),
        throwsA(isA<EduPluginInvalid>()),
      );
    });
  }
  test('拒绝文件大小、包大小、损坏 ZIP 与链接', () {
    for (final bytes in [
      List<int>.filled(1024 * 1024 + 1, 0),
      [1, 2, 3],
      packageBytes(script: 'a' * (1024 * 1024 + 1)),
      packageBytes(extra: [ArchiveFile.symlink('LICENSE', '/tmp')]),
    ]) {
      expect(
        () => readEduPluginPackage(bytes, appBuild: 51),
        throwsA(isA<EduPluginInvalid>()),
      );
    }
  });
}
