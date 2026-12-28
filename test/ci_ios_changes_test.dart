import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as path;

void main() {
  final scriptPath = File('tool/ci_ios_changes.py').absolute.path;

  Map<String, String> isolatedGitEnv() {
    final env = <String, String>{};
    for (final key in ['PATH', 'HOME', 'TMPDIR', 'TEMP', 'TMP', 'LANG', 'LC_ALL']) {
      final value = Platform.environment[key];
      if (value != null) env[key] = value;
    }
    env['GIT_CONFIG_NOSYSTEM'] = '1';
    env['GIT_CONFIG_GLOBAL'] = '/dev/null';
    env['GIT_AUTHOR_NAME'] = 'SuperXD Test';
    env['GIT_AUTHOR_EMAIL'] = 'test@example.com';
    env['GIT_COMMITTER_NAME'] = 'SuperXD Test';
    env['GIT_COMMITTER_EMAIL'] = 'test@example.com';
    return env;
  }

  Future<void> git(Directory repo, List<String> args) async {
    final result = await Process.run(
      'git',
      ['-c', 'commit.gpgsign=false', '-c', 'core.hooksPath=/dev/null', ...args],
      workingDirectory: repo.path,
      environment: isolatedGitEnv(),
      includeParentEnvironment: false,
    );
    expect(
      result.exitCode,
      0,
      reason: 'git ${args.join(' ')} failed: ${result.stderr}',
    );
  }

  Future<String> revHead(Directory repo) async {
    final rev = await Process.run(
      'git',
      ['rev-parse', 'HEAD'],
      workingDirectory: repo.path,
      environment: isolatedGitEnv(),
      includeParentEnvironment: false,
    );
    expect(rev.exitCode, 0, reason: rev.stderr.toString());
    return rev.stdout.toString().trim();
  }

  Future<String> commitAll(Directory repo, String message) async {
    await git(repo, ['add', '-A']);
    await git(repo, ['commit', '-m', message]);
    return revHead(repo);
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
      'let ch = FlutterMethodChannel(name: "superxd/native_ui", binaryMessenger: m)\n'
          'let clip = FlutterMethodChannel(name: "superxd/sensitive_clipboard", binaryMessenger: m)\n'
          'let cal = FlutterMethodChannel(name: "superxd/calendar_export", binaryMessenger: m)\n',
    );
    await write(
      'ohos/entry/src/main/ets/SuperXdPasteButtonPlugin.ets',
      "const ch = new MethodChannel(messenger, 'superxd/paste_button');\n"
          "const media = new MethodChannel(messenger, 'superxd/anime_ohos_media');\n"
          "const mediaEvents = new EventChannel(messenger, 'superxd/anime_ohos_media/events');\n"
          "const drop = new MethodChannel(messenger, 'superxd/ohos_drop');\n"
          "const bg = new MethodChannel(messenger, 'superxd/background_sync');\n"
          "const engine = 'flutter/platform';\n",
    );
    await write(
      'android/app/src/main/kotlin/AppUpdate.kt',
      'MethodChannel(messenger, "superxd/app_update")\n',
    );
    await write(
      'lib/domain/campus_platform.dart',
      'enum CampusOs { android, ios, ohos, other }\n'
          'bool get campusIsIos => false;\n',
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
          "const _channel = MethodChannel('superxd/paste_button');\n"
          'Future<void> mount() => _channel.invokeMethod<void>(\n'
          "  'mount',\n"
          "  {'gap': 6},\n"
          ');\n',
    );
    await write(
      'lib/page/sensitive_clipboard.dart',
      "import 'package:flutter/services.dart';\n"
          "const _channel = MethodChannel('superxd/sensitive_clipboard');\n"
          'const label = "copy";\n'
          'Future<void> copySensitive(String text) => _channel.invokeMethod<void>(\n'
          "  'copy',\n"
          "  {'text': text, 'clearAfterMs': 60000},\n"
          ');\n',
    );
    await write(
      'lib/app_background_sync.dart',
      "const _ohos = MethodChannel('superxd/background_sync');\n"
          'Duration get budget => campusIsIos ? const Duration(seconds: 25) : const Duration(minutes: 8);\n'
          'void cancelSync() {}\n',
    );
    await write(
      'lib/device/ohos_drop.dart',
      "const _drop = MethodChannel('superxd/ohos_drop');\n"
          'void handleDrop() {}\n',
    );
    await write(
      'lib/device/anime_ohos_media.dart',
      "const _events = EventChannel(\n"
          "  'superxd/anime_ohos_media/events',\n"
          ');\n',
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
          'const _plat = MethodChannel(\n'
          "  'flutter/platform',\n"
          ');\n'
          'const BasicMessageChannel<Object?> system = BasicMessageChannel<Object?>(\n'
          "  'flutter/system',\n"
          '  JSONMessageCodec(),\n'
          ');\n'
          'Future<void> pingSys() => system.send({"a": 1});\n'
          'Future<void> pingHttp(dynamic client) => client.send("ok");\n'
          'const title = "hello";\n',
    );
    await write(
      'lib/page/calendar_export.dart',
      "import 'package:flutter/services.dart';\n"
          "const _channel = MethodChannel('superxd/calendar_export');\n"
          "const label = 'cal';\n"
          'String makeName(String name) {\n'
          "  return 'SuperXD_课表_\${name.replaceAll(RegExp(r'[\\\\/:*?\"<>|\\s]+'), '_')}.ics';\n"
          '}\n'
          'Future<void> openCalendar(String p) => _channel.invokeMethod<void>(\n'
          "  'open',\n"
          "  {'path': p},\n"
          ');\n',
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
      environment: isolatedGitEnv(),
      includeParentEnvironment: false,
    );
    final rawOut = ghOut.existsSync() ? ghOut.readAsStringSync().trim() : '';
    return (
      exitCode: result.exitCode,
      outputValue: rawOut,
      stdout: result.stdout.toString(),
      stderr: result.stderr.toString(),
    );
  }

  test('ci.yml 接线与 iOS build 必需检查失败传播契约完整', () async {
    final ci = File('.github/workflows/ci.yml').readAsStringSync();
    expect(ci, contains('python3 -I tool/ci_ios_changes.py'));
    expect(ci, contains('--github-output "\$GITHUB_OUTPUT"'));
    expect(
      ci,
      contains(
        "if: \${{ !cancelled() && !(needs.changes.result == 'success' && needs.changes.outputs.ios == 'false') }}",
      ),
    );

    // 直接抽取并执行 ios-build 的判定脚本，核对四态真值表。
    final gateLine = ci
        .split('\n')
        .map((line) => line.trim())
        .singleWhere(
          (line) =>
              line.contains(r'"$CHANGES" = success') &&
              line.contains(r'"$IOS_NEEDED" = true'),
        );

    bool shouldRunIosBuild(String changesResult, String iosOutput) =>
        !(changesResult == 'success' && iosOutput == 'false');

    Future<int> runGate(
      String changes,
      String iosNeeded,
      String release,
      String smoke,
    ) async {
      final res = await Process.run(
        'bash',
        ['-euo', 'pipefail', '-c', gateLine],
        environment: {
          ...Platform.environment,
          'CHANGES': changes,
          'IOS_NEEDED': iosNeeded,
          'RELEASE': release,
          'SMOKE': smoke,
        },
      );
      return res.exitCode;
    }

    // 1. changes=success & ios=false -> 合法跳过（不进入 ios-build 步骤）
    expect(shouldRunIosBuild('success', 'false'), isFalse);
    // 2. changes=success & ios=true -> 进入 ios-build，全绿才通过
    expect(shouldRunIosBuild('success', 'true'), isTrue);
    expect(await runGate('success', 'true', 'success', 'success'), 0);
    expect(await runGate('success', 'true', 'success', 'failure'), isNot(0));
    // 3. changes=failure & ios='' -> 必须进入 ios-build 并失败
    expect(shouldRunIosBuild('failure', ''), isTrue);
    expect(await runGate('failure', '', 'skipped', 'skipped'), isNot(0));
    // 4. changes=success & ios='' 或非法值 -> 必须进入 ios-build 并失败
    expect(shouldRunIosBuild('success', ''), isTrue);
    expect(await runGate('success', '', 'skipped', 'skipped'), isNot(0));
    expect(shouldRunIosBuild('success', 'invalid'), isTrue);
    expect(await runGate('success', 'invalid', 'skipped', 'skipped'), isNot(0));
  });

  test('非 pull_request 事件（push / workflow_dispatch）允许空 BASE 且一律触发 iOS', () async {
    final repo = await initFixtureRepo();
    for (final event in ['push', 'workflow_dispatch']) {
      final res = await runDetector(repo, base: '', event: event);
      expect(res.exitCode, 0, reason: res.stderr);
      expect(res.outputValue, 'ios=true', reason: event);
    }
  });

  test('不涉 iOS 的改动跳过 iOS 构建（涵盖 #542 / #543 / 鸿蒙专属调用与多段通道）', () async {
    final repo = await initFixtureRepo();
    final base = await revHead(repo);

    // 1. 改含有 TargetPlatform.iOS 的文件的无关行（#543 campus_icons.dart）
    await File(path.join(repo.path, 'lib/theme/campus_icons.dart')).writeAsString(
      'import "package:flutter/foundation.dart";\n'
      'bool get isIosIcon => defaultTargetPlatform == TargetPlatform.iOS;\n'
      'const iconA = 1;\n'
      'const iconEvaluation = 2;\n',
    );
    // 2. 改纯鸿蒙通道声明与 invokeMethod 调用（#542 campus_paste_button.dart）
    await File(path.join(repo.path, 'lib/theme/campus_paste_button.dart'))
        .writeAsString(
      "import 'package:flutter/services.dart';\n"
      "static const _channel = MethodChannel('superxd/paste_button');\n"
      'Future<void> mount() => _channel.invokeMethod<void>(\n'
      "  'mount',\n"
      "  {'gap': 8, 'font': 'Maple'},\n"
      ');\n',
    );
    // 3. 改 lib/app_background_sync.dart 无关纯 Dart 行（#543）
    await File(path.join(repo.path, 'lib/app_background_sync.dart'))
        .writeAsString(
      "const _ohos = MethodChannel('superxd/background_sync');\n"
      'Duration get budget => campusIsIos ? const Duration(seconds: 25) : const Duration(minutes: 8);\n'
      'void cancelSync() { /* pure dart */ }\n',
    );
    // 4. 改纯鸿蒙 device 文件（含多段 /events 通道）与 device 文档
    await File(path.join(repo.path, 'lib/device/ohos_drop.dart')).writeAsString(
      "const _drop = MethodChannel('superxd/ohos_drop');\n"
      'void handleDrop() { /* ohos only */ }\n',
    );
    await File(path.join(repo.path, 'lib/device/anime_ohos_media.dart'))
        .writeAsString(
      "static const _events = EventChannel(\n"
      "  'superxd/anime_ohos_media/events',\n"
      ');\n',
    );
    await File(path.join(repo.path, 'lib/device/CLAUDE.md'))
        .writeAsString('# Device\n- doc update\n');
    // 5. 改含 iOS 通道文件的无关常量与注释，以及 HTTP client.send 与含正则插值文件的无关常量
    await File(path.join(repo.path, 'lib/page/sensitive_clipboard.dart'))
        .writeAsString(
      "import 'package:flutter/services.dart';\n"
      "const _channel = MethodChannel('superxd/sensitive_clipboard');\n"
      'const label = "copy_secret";\n'
      '// 说明：此处与 Platform.isIOS 和 superxd/native_ui 无关\n'
      'Future<void> copySensitive(String text) => _channel.invokeMethod<void>(\n'
      "  'copy',\n"
      "  {'text': text, 'clearAfterMs': 60000},\n"
      ');\n',
    );
    await File(path.join(repo.path, 'lib/page/multiline_channel.dart'))
        .writeAsString(
      'const _ui = MethodChannel(\n'
      "  'superxd/native_ui',\n"
      ');\n'
      'const _plat = MethodChannel(\n'
      "  'flutter/platform',\n"
      ');\n'
      'const BasicMessageChannel<Object?> system = BasicMessageChannel<Object?>(\n'
      "  'flutter/system',\n"
      '  JSONMessageCodec(),\n'
      ');\n'
      'Future<void> pingSys() => system.send({"a": 1});\n'
      'Future<void> pingHttp(dynamic client) => client.send("still_http");\n'
      'const title = "world";\n',
    );
    await File(path.join(repo.path, 'lib/page/calendar_export.dart'))
        .writeAsString(
      "import 'package:flutter/services.dart';\n"
      "const _channel = MethodChannel('superxd/calendar_export');\n"
      "const label = 'cal_v2';\n"
      'String makeName(String name) {\n'
      "  return 'SuperXD_课表_\${name.replaceAll(RegExp(r'[\\\\/:*?\"<>|\\s]+'), '_')}.ics';\n"
      '}\n'
      'Future<void> openCalendar(String p) => _channel.invokeMethod<void>(\n'
      "  'open',\n"
      "  {'path': p},\n"
      ');\n',
    );

    await commitAll(repo, 'non-ios changes');
    final res = await runDetector(repo, base: base);
    expect(res.exitCode, 0, reason: res.stderr);
    expect(res.outputValue, 'ios=false', reason: res.stdout);
  });

  test('涉及 iOS 路径、平台入口、冷启动组合根与非鸿蒙 device 文件必触发 iOS', () async {
    final cases = <String, String>{
      'ios/Runner/AppDelegate.swift': '// changed\n',
      'packages/superxd_qjs/src/patch.c': '// changed\n',
      'packages/superxd_manga_native/src/lib.c': '// changed\n',
      'pubspec.yaml': 'name: superxd\n',
      '.github/workflows/ci.yml': 'name: CI\n',
      'tool/ios_engine_smoke.dart': 'void main() {}\n',
      'tool/ci_ios_changes.py': '# changed\n',
      'lib/domain/campus_platform.dart': 'bool get campusIsIos => true;\n',
      'lib/main.dart': 'void main() { print(1); }\n',
      'lib/app_shell.dart': 'class Shell {}\n',
      'lib/app_startup_v2.dart': 'class StartupV2 {}\n',
      'lib/theme/native_glass.dart': 'class Glass {}\n',
      'lib/device/backup_exclusion.dart':
          "const _backup = MethodChannel('superxd/backup');\n// tweak\n",
    };

    for (final entry in cases.entries) {
      final repo = await initFixtureRepo();
      final base = await revHead(repo);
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

  test('变动行触及 iOS 平台判断、iOS 通道调用参数及动态/多行/未归类通道必触发 iOS', () async {
    final diffCases = <String, ({String file, String content})>{
      '新增 Platform.isIOS': (
        file: 'lib/page/foo.dart',
        content: 'bool f() => Platform.isIOS;\n',
      ),
      '修改 campusIsIos 预算判断（P1-1）': (
        file: 'lib/app_background_sync.dart',
        content: "const _ohos = MethodChannel('superxd/background_sync');\n"
            'Duration get budget => campusIsIos ? const Duration(seconds: 20) : const Duration(minutes: 8);\n'
            'void cancelSync() {}\n',
      ),
      '新增 CampusOs.ios 判断（P1-1）': (
        file: 'lib/app_anime_player.dart',
        content: 'bool check(dynamic os) => os == CampusOs.ios;\n',
      ),
      '新增 Platform.operatingSystem 判断（P1-1）': (
        file: 'lib/page/os_check.dart',
        content: "bool isIos() => Platform.operatingSystem == 'ios';\n",
      ),
      '删除既有 TargetPlatform.iOS 行': (
        file: 'lib/theme/campus_icons.dart',
        content: 'import "package:flutter/foundation.dart";\n'
            'const iconA = 1;\n',
      ),
      '修改多行标准 Flutter 通道参数行（P1-2）': (
        file: 'lib/page/multiline_channel.dart',
        content: 'const _ui = MethodChannel(\n'
            "  'superxd/native_ui',\n"
            ');\n'
            'const _plat = MethodChannel(\n'
            "  'flutter/textinput',\n"
            ');\n'
            'const BasicMessageChannel<Object?> system = BasicMessageChannel<Object?>(\n'
            "  'flutter/system',\n"
            '  JSONMessageCodec(),\n'
            ');\n'
            'Future<void> pingSys() => system.send({"a": 1});\n'
            'Future<void> pingHttp(dynamic client) => client.send("ok");\n'
            'const title = "hello";\n',
      ),
      '修改泛型 BasicMessageChannel<Object?> 通道名（Post-R2 P1-2）': (
        file: 'lib/page/multiline_channel.dart',
        content: 'const _ui = MethodChannel(\n'
            "  'superxd/native_ui',\n"
            ');\n'
            'const _plat = MethodChannel(\n'
            "  'flutter/platform',\n"
            ');\n'
            'const BasicMessageChannel<Object?> system = BasicMessageChannel<Object?>(\n'
            "  'flutter/keyevent',\n"
            '  JSONMessageCodec(),\n'
            ');\n'
            'Future<void> pingSys() => system.send({"a": 1});\n'
            'Future<void> pingHttp(dynamic client) => client.send("ok");\n'
            'const title = "hello";\n',
      ),
      '仅修改泛型 BasicMessageChannel<Object?>.send 参数（Post-R2 P1-2）': (
        file: 'lib/page/multiline_channel.dart',
        content: 'const _ui = MethodChannel(\n'
            "  'superxd/native_ui',\n"
            ');\n'
            'const _plat = MethodChannel(\n'
            "  'flutter/platform',\n"
            ');\n'
            'const BasicMessageChannel<Object?> system = BasicMessageChannel<Object?>(\n'
            "  'flutter/system',\n"
            '  JSONMessageCodec(),\n'
            ');\n'
            'Future<void> pingSys() => system.send({"a": 2});\n'
            'Future<void> pingHttp(dynamic client) => client.send("ok");\n'
            'const title = "hello";\n',
      ),
      '含正则嵌套引号插值之后的共享通道调用变更（Post-R2 P1-3）': (
        file: 'lib/page/calendar_export.dart',
        content: "import 'package:flutter/services.dart';\n"
            "const _channel = MethodChannel('superxd/calendar_export');\n"
            "const label = 'cal';\n"
            'String makeName(String name) {\n'
            "  return 'SuperXD_课表_\${name.replaceAll(RegExp(r'[\\\\/:*?\"<>|\\s]+'), '_')}.ics';\n"
            '}\n'
            'Future<void> openCalendar(String p) => _channel.invokeMethod<void>(\n'
            "  'open',\n"
            "  {'filePath': p},\n"
            ');\n',
      ),
      '动态插值 superxd/ohos_\$name 通道（P1-2）': (
        file: 'lib/page/interp_ch.dart',
        content: "MethodChannel mk(String name) => MethodChannel('superxd/ohos_\$name');\n",
      ),
      '未登记的 superxd/ohos_unknown 通道（P1-2）': (
        file: 'lib/page/unknown_ohos_ch.dart',
        content: "const _x = MethodChannel('superxd/ohos_unknown');\n",
      ),
      '相邻字符串拼接伪装已知鸿蒙通道（P1-2）': (
        file: 'lib/page/concat_ch.dart',
        content: "const _x = MethodChannel('superxd/paste_button' '_v2');\n",
      ),
      '多行动态变量通道参数修改（P1-2）': (
        file: 'lib/page/multiline_dyn.dart',
        content: 'MethodChannel mk(String chName) => MethodChannel(\n'
            '  chName,\n'
            ');\n',
      ),
      '仅修改既有 iOS 通道 invokeMethod 参数名（P1-3）': (
        file: 'lib/page/sensitive_clipboard.dart',
        content: "import 'package:flutter/services.dart';\n"
            "const _channel = MethodChannel('superxd/sensitive_clipboard');\n"
            'const label = "copy";\n'
            'Future<void> copySensitive(String text) => _channel.invokeMethod<void>(\n'
            "  'copy',\n"
            "  {'text': text, 'clearMs': 60000},\n"
            ');\n',
      ),
      '仅修改未登记通道调用（P1-3 保守触发）': (
        file: 'lib/page/injected_call.dart',
        content: 'Future<void> f(dynamic ch) => ch.invokeMethod<void>("ping");\n',
      ),
      '修改多行 iOS 通道字面量行': (
        file: 'lib/page/multiline_channel.dart',
        content: 'const _ui = MethodChannel(\n'
            "  'superxd/native_ui', // updated\n"
            ');\n'
            'const _plat = MethodChannel(\n'
            "  'flutter/platform',\n"
            ');\n'
            'const title = "hello";\n',
      ),
      '单行混含鸿蒙通道与 iOS 通道': (
        file: 'lib/page/mixed.dart',
        content:
            "final pair = (MethodChannel('superxd/paste_button'), MethodChannel('superxd/native_ui'));\n",
      ),
    };

    for (final entry in diffCases.entries) {
      final repo = await initFixtureRepo();
      final base = await revHead(repo);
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
    final base = await revHead(repo);
    await git(repo, ['mv', 'lib/device/backup_exclusion.dart', 'lib/page/moved.dart']);
    await commitAll(repo, 'rename out of device');
    final res = await runDetector(repo, base: base);
    expect(res.exitCode, 0, reason: res.stderr);
    expect(res.outputValue, 'ios=true', reason: res.stdout);
  });

  test('分叉分支中在基线开头插入行后删除 iOS 判断，按 merge-base 仍准确命中（P2）', () async {
    final repo = await initFixtureRepo();
    await git(repo, ['checkout', '-b', 'feat-diverge']);
    // PR 分支删除了 lib/app_background_sync.dart 中含 campusIsIos 的行
    await File(path.join(repo.path, 'lib/app_background_sync.dart'))
        .writeAsString(
      "const _ohos = MethodChannel('superxd/background_sync');\n"
      'Duration get budget => const Duration(minutes: 8);\n'
      'void cancelSync() {}\n',
    );
    final featHead = await commitAll(repo, 'remove campusIsIos on feature');

    // main 分支同步前进，在该文件顶部插入 3 行注释使行号偏移
    await git(repo, ['checkout', 'main']);
    await File(path.join(repo.path, 'lib/app_background_sync.dart'))
        .writeAsString(
      '// main line 1\n// main line 2\n// main line 3\n'
      "const _ohos = MethodChannel('superxd/background_sync');\n"
      'Duration get budget => campusIsIos ? const Duration(seconds: 25) : const Duration(minutes: 8);\n'
      'void cancelSync() {}\n',
    );
    final mainHead = await commitAll(repo, 'advance main');

    final res = await runDetector(repo, base: mainHead, head: featHead);
    expect(res.exitCode, 0, reason: res.stderr);
    expect(res.outputValue, 'ios=true', reason: res.stdout);
  });

  test('无效或空的 BASE / HEAD 在 pull_request 模式下均非零失败，不写出 ios=false（P1-5）', () async {
    final repo = await initFixtureRepo();
    final validHead = await revHead(repo);

    final invalidCases = <({String label, String base, String head})>[
      (label: '空 BASE', base: '', head: validHead),
      (label: '无效 BASE', base: '0000000000000000000000000000000000000000', head: validHead),
      (label: '空 HEAD', base: validHead, head: ''),
      (label: '无效 HEAD', base: validHead, head: '0000000000000000000000000000000000000000'),
      (label: '短横线开头 BASE', base: '--all', head: validHead),
      (label: '短横线开头 HEAD', base: validHead, head: '--all'),
    ];

    for (final c in invalidCases) {
      final res = await runDetector(repo, base: c.base, head: c.head);
      expect(res.exitCode, isNot(0), reason: '${c.label} should exit non-zero');
      expect(res.outputValue, isEmpty, reason: '${c.label} must not emit ios=false');
    }
  });
}
