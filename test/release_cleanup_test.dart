import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as path;

void main() {
  test('发版清理保留整个教务发布目录、当前包和字体，仍删除过期文件', () async {
    final workflow = File('.github/workflows/release.yml').readAsLinesSync();
    final cleanup = workflow
        .map((line) => line.trim())
        .singleWhere(
          (line) => line.startsWith('rsync ') && line.contains('--delete '),
        );
    const remote = r'"$RELAY_TARGET:"';
    expect(cleanup, contains(remote));
    // 执行工作流本身的清理命令，只把远端目标替换成本机临时目录。
    final command = cleanup.replaceFirst(remote, r'"$RELEASE_TEST_TARGET"');
    final root = await Directory.systemTemp.createTemp('release-cleanup-');
    addTearDown(() => root.delete(recursive: true));
    final keep = Directory(path.join(root.path, 'keep'));
    final target = Directory(path.join(root.path, 'releases'));
    await keep.create();
    await target.create();

    const retained = {
      'SuperXD-current.apk': 'current apk',
      'font-current.ttf': 'current font',
      'font-older-supported.ttf': 'older supported font',
      'alpha.json': 'release manifest',
      'ohos.json': 'independent signed release manifest',
      'developer_notes.json': 'developer notes',
      'challenge/bank/synthetic.json': 'challenge bank',
      'edu/catalog.json': 'signed catalog',
      'edu/previous.json': 'previous catalog',
      'edu/plugins/current.sxdedu': 'current plugin',
      'edu/plugins/previous.sxdedu': 'previous plugin',
      'edu/plugins/nested/package.sxdedu': 'nested plugin',
      'edu/plugins/.incoming.sxdedu.tmp': 'upload in progress',
      'edu/publish-state.txt': 'adapter pipeline state',
    };
    for (final entry in retained.entries) {
      final file = File(path.join(target.path, entry.key));
      await file.parent.create(recursive: true);
      await file.writeAsString(entry.value);
    }
    await Directory(path.join(target.path, 'edu/empty')).create();
    for (final name in [
      'SuperXD-current.apk',
      'font-current.ttf',
      'font-older-supported.ttf',
      'alpha.json',
    ]) {
      // 清理阶段不应改写刚上传的内容。
      await File(path.join(keep.path, name)).writeAsString('keep placeholder');
    }
    await File(path.join(keep.path, 'not-uploaded.apk'))
        .writeAsString('missing');
    const obsolete = ['SuperXD-old.apk', 'font-removed.ttf', 'stale.tmp'];
    for (var pass = 0; pass < 2; pass++) {
      for (final name in obsolete) {
        await File(path.join(target.path, name)).writeAsString('obsolete');
      }
      final result = await Process.run(
        'bash',
        ['-euo', 'pipefail', '-c', command],
        workingDirectory: root.path,
        environment: {'RELEASE_TEST_TARGET': target.path},
      );
      expect(result.exitCode, 0, reason: result.stderr.toString());
      for (final entry in retained.entries) {
        final file = File(path.join(target.path, entry.key));
        expect(file.existsSync(), isTrue, reason: entry.key);
        expect(await file.readAsString(), entry.value, reason: entry.key);
      }
      expect(
        Directory(path.join(target.path, 'edu/empty')).existsSync(),
        isTrue,
      );
      for (final name in obsolete) {
        expect(
          File(path.join(target.path, name)).existsSync(),
          isFalse,
          reason: name,
        );
      }
      expect(
        File(path.join(target.path, 'not-uploaded.apk')).existsSync(),
        isFalse,
      );
    }
  });
}
