import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as path;

void main() {
  final scriptPath = File('tool/ci_ios_changes.py').absolute.path;

  Future<void> git(Directory repo, List<String> args) async {
    final result = await Process.run(
      'git',
      args,
      workingDirectory: repo.path,
      environment: {
        ...Platform.environment,
        'GIT_AUTHOR_NAME': 'SuperXD Test',
        'GIT_AUTHOR_EMAIL': 'test@example.com',
        'GIT_COMMITTER_NAME': 'SuperXD Test',
        'GIT_COMMITTER_EMAIL': 'test@example.com',
      },
    );
    expect(
      result.exitCode,
      0,
      reason: 'git ${args.join(' ')} failed: ${result.stderr}',
    );
  }

  Future<String> commitAll(Directory repo, String message) async {
    await git(repo, ['add', '-A']);
    await git(repo, ['commit', '-m', message]);
    final rev = await Process.run(
      'git',
      ['rev-parse', 'HEAD'],
      workingDirectory: repo.path,
    );
    expect(rev.exitCode, 0);
    return rev.stdout.toString().trim();
  }

  Future<Directory> initFixtureRepo() async {
    final repo = await Directory.systemTemp.createTemp('ci-ios-changes-');
    addTearDown(() => repo.delete(recursive: true));
    await git(repo, ['init', '-b', 'main']);

    Future<void> write(String rel, String content) async {
      final file = File(path.join(repo.path, rel));
      await file.parent.create(recursive: true);
      await file.writeAsString(content);
    }

    await write(
      'ios/Runner/NativeDialogs.swift',
      'let ch = FlutterMethodChannel(name: "superxd/native_ui", binaryMessenger: m)\n',
    );
    await write(
      'ohos/entry/src/main/ets/SuperXdPasteButtonPlugin.ets',
      "const ch = new MethodChannel(messenger, 'superxd/paste_button');\n"
          "const engine = 'flutter/platform';\n"
          "const vsync = 'flutter/nativevsync';\n",
    );
    await write(
      'android/app/src/main/kotlin/AppUpdate.kt',
      'MethodChannel(messenger, "superxd/app_update")\n',
    );
    await write(
      'lib/theme/campus_icons.dart',
      'import "package:flutter/foundation.dart";\n'
          'bool get isIosIcon => defaultTargetPlatform == TargetPlatform.iOS;\n'
          'const iconA = 1;\n',
    );
    await write(
      'lib/theme/campus_paste_button.dart',
      "import 'package:flutter/services.dart';\n"
          "const _ch = MethodChannel('superxd/paste_button');\n"
          'const double gap = 6;\n',
    );
    await write(
      'lib/app_background_sync.dart',
      "const _ohos = MethodChannel('superxd/background_sync');\n"
          'void cancelSync() {}\n',
    );
    await write(
      'lib/device/ohos_drop.dart',
      "const _drop = MethodChannel('superxd/ohos_drop');\n"
          'void handleDrop() {}\n',
    );
    await write(
      'lib/device/backup_exclusion.dart',
      "const _backup = MethodChannel('superxd/backup');\n",
    );
    await write(
      'lib/page/multiline_channel.dart',
      'const _ui = MethodChannel(\n'
          "  'superxd/native_ui',\n"
          ');\n'
          'const title = "hello";\n',
    );
    await write('lib/main.dart', 'void main() {}\n');
    await write('lib/device/CLAUDE.md', '# Device\n');
    await commitAll(repo, 'init fixture');
    return repo;
  }

  Future<({int exitCode, String outputValue, String stdout, String stderr})>
  runDetector(
    Directory repo, {
    required String base,
    String event = 'pull_request',
    String head = 'HEAD',
  }) async {
    final ghOut = File(path.join(repo.path, '.gh_output'));
    if (ghOut.existsSync()) ghOut.deleteSync();
    final result = await Process.run(
      'python3',
      [
        '-I',
        scriptPath,
        '--repo',
        repo.path,
        '--event',
        event,
        '--base',
        base,
        '--head',
        head,
        '--github-output',
        ghOut.path,
      ],
      workingDirectory: repo.path,
    );
    final rawOut = ghOut.existsSync() ? ghOut.readAsStringSync().trim() : '';
    return (
      exitCode: result.exitCode,
      outputValue: rawOut,
      stdout: result.stdout.toString(),
      stderr: result.stderr.toString(),
    );
  }

  test('ci.yml 的 changes 作业接入 tool/ci_ios_changes.py', () {
    final ci = File('.github/workflows/ci.yml').readAsStringSync();
    expect(ci, contains('python3 -I tool/ci_ios_changes.py'));
    expect(ci, contains('--github-output "\$GITHUB_OUTPUT"'));
  });

  test('非 pull_request 事件（push / workflow_dispatch）一律触发 iOS', () async {
    final repo = await initFixtureRepo();
    final base = (await Process.run(
      'git',
      ['rev-parse', 'HEAD'],
      workingDirectory: repo.path,
    )).stdout.toString().trim();
    for (final event in ['push', 'workflow_dispatch']) {
      final res = await runDetector(repo, base: base, event: event);
      expect(res.exitCode, 0, reason: res.stderr);
      expect(res.outputValue, 'ios=true', reason: event);
    }
  });

  test('不涉 iOS 的改动跳过 iOS 构建（复现 #542 / #543 / 鸿蒙专属通道与文档场景）', () async {
    final repo = await initFixtureRepo();
    final base = (await Process.run(
      'git',
      ['rev-parse', 'HEAD'],
      workingDirectory: repo.path,
    )).stdout.toString().trim();

    // 1. 改含有 TargetPlatform.iOS 的文件的无关行（#543 campus_icons.dart）
    await File(path.join(repo.path, 'lib/theme/campus_icons.dart')).writeAsString(
      'import "package:flutter/foundation.dart";\n'
      'bool get isIosIcon => defaultTargetPlatform == TargetPlatform.iOS;\n'
      'const iconA = 1;\n'
      'const iconEvaluation = 2;\n',
    );
    // 2. 改纯鸿蒙通道所在行与普通逻辑（#542 campus_paste_button.dart）
    await File(path.join(repo.path, 'lib/theme/campus_paste_button.dart'))
        .writeAsString(
      "import 'package:flutter/services.dart';\n"
      "static const _ch = MethodChannel('superxd/paste_button');\n"
      'const double gap = 8;\n',
    );
    // 3. 改 lib/app_background_sync.dart 纯 Dart 逻辑（#543）
    await File(path.join(repo.path, 'lib/app_background_sync.dart'))
        .writeAsString(
      "const _ohos = MethodChannel('superxd/background_sync');\n"
      'void cancelSync() { /* pure dart */ }\n',
    );
    // 4. 改纯鸿蒙 device 文件与 device 文档
    await File(path.join(repo.path, 'lib/device/ohos_drop.dart')).writeAsString(
      "const _drop = MethodChannel('superxd/ohos_drop');\n"
      'void handleDrop() { /* ohos only */ }\n',
    );
    await File(path.join(repo.path, 'lib/device/CLAUDE.md'))
        .writeAsString('# Device\n- doc update\n');
    // 5. 注释里提到 Platform.isIOS 或 superxd/native_ui 不应误触发
    await File(path.join(repo.path, 'lib/page/multiline_channel.dart'))
        .writeAsString(
      'const _ui = MethodChannel(\n'
      "  'superxd/native_ui',\n"
      ');\n'
      '// 说明：此处与 Platform.isIOS 和 superxd/native_ui 无关\n'
      'const title = "world";\n',
    );
    // 6. 鸿蒙专属 flutter/nativevsync 通道不触发 iOS
    await File(path.join(repo.path, 'lib/theme/campus_motion.dart'))
        .writeAsString(
      "const _vsync = MethodChannel('flutter/nativevsync');\n",
    );

    await commitAll(repo, 'non-ios changes');
    final res = await runDetector(repo, base: base);
    expect(res.exitCode, 0, reason: res.stderr);
    expect(res.outputValue, 'ios=false', reason: res.stdout);
  });

  test('涉及 iOS 路径、冷启动组合根、非鸿蒙 device 文件必触发 iOS', () async {
    final cases = <String, String>{
      'ios/Runner/AppDelegate.swift': '// changed\n',
      'packages/superxd_qjs/src/patch.c': '// changed\n',
      'packages/superxd_manga_native/src/lib.c': '// changed\n',
      'pubspec.yaml': 'name: superxd\n',
      '.github/workflows/ci.yml': 'name: CI\n',
      'tool/ios_engine_smoke.dart': 'void main() {}\n',
      'tool/ci_ios_changes.py': '# changed\n',
      'lib/main.dart': 'void main() { print(1); }\n',
      'lib/app_shell.dart': 'class Shell {}\n',
      'lib/app_new_startup.dart': 'class NewStartup {}\n',
      'lib/theme/native_glass.dart': 'class Glass {}\n',
      'lib/device/backup_exclusion.dart':
          "const _backup = MethodChannel('superxd/backup');\n// tweak\n",
    };

    for (final entry in cases.entries) {
      final repo = await initFixtureRepo();
      final base = (await Process.run(
        'git',
        ['rev-parse', 'HEAD'],
        workingDirectory: repo.path,
      )).stdout.toString().trim();
      final f = File(path.join(repo.path, entry.key));
      await f.parent.create(recursive: true);
      await f.writeAsString(entry.value);
      await commitAll(repo, 'touch ${entry.key}');
      final res = await runDetector(repo, base: base);
      expect(res.exitCode, 0, reason: '${entry.key}: ${res.stderr}');
      expect(
        res.outputValue,
        'ios=true',
        reason: '${entry.key} should trigger iOS, got ${res.stdout}',
      );
    }
  });

  test('变动行触及 iOS 平台判断、iOS 通道、未知新通道、多行通道或删除 iOS 判断均触发 iOS', () async {
    final diffCases = <String, ({String file, String content})>{
      '新增 Platform.isIOS': (
        file: 'lib/page/foo.dart',
        content: 'bool f() => Platform.isIOS;\n',
      ),
      '新增 TargetPlatform.iOS': (
        file: 'lib/device/ohos_drop.dart',
        content: "const _drop = MethodChannel('superxd/ohos_drop');\n"
            'bool g(dynamic p) => p == TargetPlatform.iOS;\n',
      ),
      '删除既有 TargetPlatform.iOS 行': (
        file: 'lib/theme/campus_icons.dart',
        content: 'import "package:flutter/foundation.dart";\n'
            'const iconA = 1;\n',
      ),
      '修改多行 iOS 通道字面量行': (
        file: 'lib/page/multiline_channel.dart',
        content: 'const _ui = MethodChannel(\n'
            "  'superxd/native_ui', // updated\n"
            ');\n'
            'const title = "hello";\n',
      ),
      '新增未归类通道（保守触发）': (
        file: 'lib/page/new_bridge.dart',
        content: "const _x = MethodChannel('superxd/brand_new_feature');\n",
      ),
      '动态通道名（保守触发）': (
        file: 'lib/page/dyn_bridge.dart',
        content: 'MethodChannel make(String name) => MethodChannel(name);\n',
      ),
      '单行混含鸿蒙通道与 iOS 通道': (
        file: 'lib/page/mixed.dart',
        content:
            "final pair = (MethodChannel('superxd/paste_button'), MethodChannel('superxd/native_ui'));\n",
      ),
      '标准 Flutter 引擎通道即使鸿蒙出现也保守触发': (
        file: 'lib/page/flutter_engine_channel.dart',
        content: "const _plat = MethodChannel('flutter/platform');\n",
      ),
    };

    for (final entry in diffCases.entries) {
      final repo = await initFixtureRepo();
      final base = (await Process.run(
        'git',
        ['rev-parse', 'HEAD'],
        workingDirectory: repo.path,
      )).stdout.toString().trim();
      final f = File(path.join(repo.path, entry.value.file));
      await f.parent.create(recursive: true);
      await f.writeAsString(entry.value.content);
      await commitAll(repo, entry.key);
      final res = await runDetector(repo, base: base);
      expect(res.exitCode, 0, reason: '${entry.key}: ${res.stderr}');
      expect(
        res.outputValue,
        'ios=true',
        reason: '${entry.key} should trigger iOS, got ${res.stdout}',
      );
    }
  });

  test('把 lib/device 下的非鸿蒙文件重命名迁出时仍触发 iOS', () async {
    final repo = await initFixtureRepo();
    final base = (await Process.run(
      'git',
      ['rev-parse', 'HEAD'],
      workingDirectory: repo.path,
    )).stdout.toString().trim();
    await git(repo, ['mv', 'lib/device/backup_exclusion.dart', 'lib/page/moved.dart']);
    await commitAll(repo, 'rename out of device');
    final res = await runDetector(repo, base: base);
    expect(res.exitCode, 0, reason: res.stderr);
    expect(res.outputValue, 'ios=true', reason: res.stdout);
  });

  test('git diff 失败（无效 base SHA）时非零退出，不静默返回 false', () async {
    final repo = await initFixtureRepo();
    final res = await runDetector(
      repo,
      base: '0000000000000000000000000000000000000000',
    );
    expect(res.exitCode, isNot(0));
    expect(res.outputValue, isEmpty);
  });
}
