// 合成样本运行器：PUB_HOSTED_URL=https://pub.dev dart run tool/edu_runner.dart <插件目录>
// samples/suite.json 的格式见 docs/edu_plugins/platform.md 第16节。
// ScriptAdapter 负责运行时、网络边界与结果契约，传输只由样本应答。对不上请求立即失败。
import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:synchronized/synchronized.dart';
import 'package:superxd/domain/campus_log.dart';

import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:superxd/domain/edu_adapter.dart';
import 'package:superxd/domain/edu_plugin.dart';
import 'package:superxd/domain/school_profile.dart';
import 'package:superxd/edu/script_adapter.dart';
import 'package:superxd/edu/script_data.dart';

// 固定样本环境的时钟与随机数，使缓存破除参数也能逐字节匹配。
const eduSamplePrelude =
    'Date.now = () => 1790000000000; Math.random = () => 0.5;\n';

Object? readJson(File file, int limit) {
  if (file.lengthSync() > limit) throw const FormatException('样本文件超过上限');
  return jsonDecode(file.readAsStringSync());
}

// JSON 比较忽略对象键顺序，只写第一个不同字段，避免将凭据输出到 CI 日志。
String? eduSampleDifference(
  Object? expected,
  Object? actual, [
  String path = r'$',
]) {
  if (expected is Map && actual is Map) {
    if (expected.length != actual.length ||
        !expected.keys.toSet().containsAll(actual.keys)) {
      return '$path.keys';
    }
    for (final key in expected.keys) {
      final difference = eduSampleDifference(
        expected[key],
        actual[key],
        '$path.$key',
      );
      if (difference != null) return difference;
    }
    return null;
  }
  if (expected is List && actual is List) {
    if (expected.length != actual.length) return '$path.length';
    for (var i = 0; i < expected.length; i++) {
      final difference = eduSampleDifference(
        expected[i],
        actual[i],
        '$path[$i]',
      );
      if (difference != null) return difference;
    }
    return null;
  }
  return expected == actual ? null : path;
}

// 工具独占这一段日志出口；成功及预期失败只报告一步，异常仍保留宿主诊断。
final _sampleRunLock = Lock();
Future<void> runEduSamples(Directory directory, {int appBuild = 0x7fffffff}) =>
    _sampleRunLock.synchronized(() async {
      final previous = campusLog;
      final diagnostics = <String>[];
      campusLog = (message) {
        diagnostics.add(message);
        if (diagnostics.length > 4) diagnostics.removeAt(0);
      };
      try {
        await _runEduSamples(
          directory,
          appBuild: appBuild,
          report: previous,
          diagnostics: diagnostics,
        );
      } catch (_) {
        for (final line in diagnostics) {
          previous(line);
        }
        rethrow;
      } finally {
        campusLog = previous;
      }
    });

// 只对离线样本提供短预览，凭据键值掩码，长正文指出第一个不同字符的位置。
String _preview(Object? value) {
  var text = value is String ? value : jsonEncode(value);
  text = text.replaceAllMapped(
    RegExp(
      r'("?(?:password|passwd|pwd|cookie|token|secret|account|xh|loginId)"?\s*[:=]\s*)("[^"]*"|[^&\s,}]+)',
      caseSensitive: false,
    ),
    (match) => '${match[1]}[redacted]',
  );
  return jsonEncode(text.length > 240 ? '${text.substring(0, 240)}…' : text);
}

String _requestDifference(Object? expected, String actual) {
  final text = expected is String ? expected : jsonEncode(expected);
  var offset = 0;
  while (offset < text.length &&
      offset < actual.length &&
      text[offset] == actual[offset]) {
    offset++;
  }
  return 'offset=$offset expectedLength=${text.length} actualLength=${actual.length} expected=${_preview(expected)} actual=${_preview(actual)}';
}

Future<void> _runEduSamples(
  Directory directory, {
  required int appBuild,
  required void Function(String) report,
  required List<String> diagnostics,
}) async {
  final manifest = EduPluginManifest.decode(
    await File('${directory.path}/manifest.json').readAsBytes(),
    appBuild: appBuild,
  );
  final script = File('${directory.path}/index.js');
  if (await script.length() > eduPluginPackageLimit) {
    throw const FormatException('index.js 过大');
  }
  final package = EduPluginPackage(
    manifest: manifest,
    script: eduSamplePrelude + await script.readAsString(),
    digest: 'samples',
    bytes: Uint8List(0),
  );
  final suite = readJson(
    File('${directory.path}/samples/suite.json'),
    16 * 1024 * 1024,
  ) as Map<String, dynamic>;
  if (suite['format'] != 1 ||
      suite['scenarios'] is! List ||
      (suite['scenarios'] as List).length > 100) {
    throw const FormatException('samples.scenarios 格式或数量不合格');
  }
  final succeeded = <String>{};
  for (final (scenarioIndex, raw) in (suite['scenarios'] as List).indexed) {
    final scenario = raw as Map<String, dynamic>;
    final school = scenario['school'] as Map<String, dynamic>;
    final requests = scenario['requests'] as List;
    final calls = scenario['calls'] as List;
    if (requests.length > 4096 || calls.length > 100) {
      throw const FormatException('样本步骤过多');
    }
    var cursor = 0;
    String? mismatch;
    Object? output;
    final client = MockClient((request) async {
      if (cursor >= requests.length) {
        mismatch = 'scenarios[$scenarioIndex].requests[$cursor] 缺少样本';
        throw FormatException(mismatch!);
      }
      final expected = requests[cursor++] as Map<String, dynamic>;
      for (final entry in {
        'method': request.method,
        'url': request.url.toString(),
        'body': request.body,
      }.entries) {
        if (expected[entry.key] != entry.value) {
          mismatch =
              'samples/suite.json scenarios[$scenarioIndex].requests[${cursor - 1}].${entry.key} 不匹配 ${_requestDifference(expected[entry.key], entry.value)}';
          throw FormatException(mismatch!);
        }
      }
      final response = expected['response'] as Map<String, dynamic>;
      final bytes = response.containsKey('bodyBase64')
          ? base64Decode(response['bodyBase64'] as String)
          : utf8.encode(response['body'] as String);
      if (bytes.length > 4 * 1024 * 1024) throw const FormatException('样本响应过大');
      return http.Response.bytes(
        bytes,
        response['status'] as int,
        headers: Map<String, String>.from(response['headers'] as Map),
      );
    });
    final adapter = ScriptAdapter(
      school: SchoolProfile(
        id: 'synthetic',
        name: school['name'] as String,
        adapterId: manifest.id,
        origin: school['origin'] as String,
        options: Map<String, Object?>.from(school['options'] as Map),
      ),
      plugin: package,
      client: client,
      deterministicSamples: true,
      onMeasured: (method, result) {
        output = result.output['value'];
      },
    );
    try {
      await adapter.check();
      for (final (callIndex, item) in calls.indexed) {
        final call = item as Map<String, dynamic>,
            method = call['method'] as String;
        final input = call['input'] as Map<String, dynamic>;
        output = null;
        diagnostics.clear();
        EduAdapterException? failure;
        try {
          switch (method) {
            case 'login':
              await adapter.login(
                input['account'] as String,
                input['password'] as String,
                captcha: input['captcha'] as String,
              );
            case 'refreshCaptcha':
              await adapter.refreshCaptcha();
            case 'profile':
              await adapter.fetchProfile();
            case 'terms':
              await adapter.listTerms();
            case 'schedule':
              await adapter.fetchSchedule(scriptTerm(input['term']));
            case 'grades':
              await adapter.fetchGrades(scriptTerm(input['term']));
            case 'bells':
              await adapter.fetchBells(scriptTerm(input['term']));
            default:
              throw FormatException('不认识的方法 $method');
          }
        } on EduAdapterException catch (error) {
          failure = error;
        }
        if (mismatch != null) throw FormatException(mismatch!);
        if (call.containsKey('failure')) {
          if (failure?.failure.name != call['failure']) {
            throw FormatException(
              'scenarios[$scenarioIndex].calls[$callIndex].failure 不匹配',
            );
          }
          report(
            '[EduRunner] scenario=${scenarioIndex + 1} step=${callIndex + 1} method=$method expectedFailure=${failure!.failure.name}',
          );
        } else {
          if (failure != null) {
            throw FormatException(
              'scenarios[$scenarioIndex].calls[$callIndex] ${failure.failure.name} ${failure.cause ?? ''}',
            );
          }
          if (!call.containsKey('expect')) {
            throw const FormatException('每步必须写 expect 或 failure');
          }
          final difference = eduSampleDifference(call['expect'], output);
          if (difference != null) {
            throw FormatException(
              'scenarios[$scenarioIndex].calls[$callIndex].expect$difference',
            );
          }
          succeeded.add(method);
          report(
            '[EduRunner] scenario=${scenarioIndex + 1} step=${callIndex + 1} method=$method result=ok',
          );
        }
      }
      if (cursor != requests.length) {
        throw FormatException('scenarios[$scenarioIndex] 有未使用的请求样本');
      }
    } finally {
      adapter.dispose();
    }
  }
  final methods = {
    for (final capability in manifest.capabilities)
      switch (capability) {
        EduCapability.password => 'login',
        EduCapability.captcha => 'refreshCaptcha',
        _ => capability.name,
      },
  };
  if (!succeeded.containsAll(methods)) {
    throw FormatException(
      '缺少能力的成功样本 ${methods.difference(succeeded).join(',')}',
    );
  }
}

Future<void> main(List<String> args) async {
  if (args.length != 1) {
    stderr.writeln('用法：edu_runner.dart <插件目录>');
    exitCode = 64;
    return;
  }
  try {
    await runEduSamples(Directory(args.single));
    stdout.writeln('[EduRunner] action=check result=ok');
  } catch (error) {
    stderr.writeln(
      error is FormatException
          ? error.message
          : error is EduPluginInvalid
          ? error.message
          : '运行失败 ${error.runtimeType}',
    );
    exitCode = 1;
  }
}
