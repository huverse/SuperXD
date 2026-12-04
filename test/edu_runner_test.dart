import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:superxd/domain/campus_log.dart';

import '../tool/edu_runner.dart';
import '../tool/edu_types.dart';

void main() {
  test('青果参考插件全部能力由同一运行器通过合成样本', () async {
    await runEduSamples(Directory('edu_plugins/kingo'), appBuild: 51);
  });
  test('请求方法、地址、正文与输出不符均给出差异路径', () async {
    final dir = await Directory.systemTemp.createTemp('edu-runner-');
    addTearDown(() => dir.delete(recursive: true));
    await File('edu_plugins/kingo/index.js').copy('${dir.path}/index.js');
    await File('edu_plugins/kingo/manifest.json')
        .copy('${dir.path}/manifest.json');
    await Directory('${dir.path}/samples').create();
    final original = await File('edu_plugins/kingo/samples/suite.json')
        .readAsString();
    for (final key in ['method', 'url', 'body']) {
      final suite = jsonDecode(original) as Map;
      suite['scenarios'][0]['requests'][0][key] = 'bad';
      await File('${dir.path}/samples/suite.json')
          .writeAsString(jsonEncode(suite));
      await expectLater(
        runEduSamples(dir),
        throwsA(
          isA<FormatException>().having(
            (e) => e.message,
            'path',
            allOf(
              contains('requests[0].$key'),
              contains('expected='),
              contains('actual='),
            ),
          ),
        ),
      );
    }
    final suite = jsonDecode(original) as Map;
    suite['scenarios'][0]['calls'][0]['expect'] = {'wrong': true};
    await File('${dir.path}/samples/suite.json')
        .writeAsString(jsonEncode(suite));
    await expectLater(
      runEduSamples(dir),
      throwsA(
        isA<FormatException>().having(
          (e) => e.message,
          'path',
          contains('expect'),
        ),
      ),
    );
  });
  test('运行器沿用请求范围、连续执行预算及输出契约', () async {
    final dir = await Directory.systemTemp.createTemp('edu-limits-');
    addTearDown(() => dir.delete(recursive: true));
    await Directory('${dir.path}/samples').create();
    final manifest = jsonDecode(
      await File('edu_plugins/kingo/manifest.json').readAsString(),
    ) as Map;
    manifest['capabilities'] = ['password', 'profile', 'terms'];
    await File('${dir.path}/manifest.json').writeAsString(jsonEncode(manifest));
    await File('${dir.path}/samples/suite.json').writeAsString(
      jsonEncode({
        'format': 1,
        'scenarios': [
          {
            'school': {
              'name': '合成',
              'origin': 'https://school.example',
              'options': <String, String>{},
            },
            'requests': <Object?>[],
            'calls': [
              {
                'method': 'login',
                'input': {
                  'account': 'synthetic',
                  'password': 'synthetic',
                  'captcha': '',
                },
                'expect': <String, Object?>{},
              },
            ],
          },
        ],
      }),
    );
    for (final (body, reason) in [
      (
        "await sxd.http.request({url:'https://outside.example',method:'GET',purpose:'auth'});",
        'failed',
      ),
      ("while(true){}", 'failed'),
      ("return {status:'ok',loginId:[]};", 'pageChanged'),
    ]) {
      await File('${dir.path}/index.js').writeAsString(
        'defineAdapter({login:async()=>{$body},profile:()=>({}),terms:()=>({})});',
      );
      await expectLater(
        runEduSamples(dir),
        throwsA(
          isA<FormatException>().having(
            (e) => e.message,
            'reason',
            contains(reason),
          ),
        ),
      );
    }
  });

  test('预期失败只报告步骤，意外失败保留宿主诊断，日志出口恢复', () async {
    final dir = await Directory.systemTemp.createTemp('edu-expected-');
    addTearDown(() => dir.delete(recursive: true));
    await Directory('${dir.path}/samples').create();
    final manifest = jsonDecode(
      await File('edu_plugins/kingo/manifest.json').readAsString(),
    ) as Map;
    manifest['capabilities'] = ['password', 'profile', 'terms'];
    await File('${dir.path}/manifest.json').writeAsString(jsonEncode(manifest));
    await File('${dir.path}/index.js').writeAsString(
      "defineAdapter({login:({password})=>{if(password==='synthetic-wrong')throw sxd.fail('INVALID_CREDENTIALS');return {status:'ok',loginId:'synthetic'};},profile:()=>({loginId:'synthetic'}),terms:()=>({terms:[]})});",
    );
    final suite = {
      'format': 1,
      'scenarios': [
        {
          'school': {
            'name': '示例学院',
            'origin': 'https://example.edu',
            'options': <String, String>{},
          },
          'requests': <Object?>[],
          'calls': [
            {
              'method': 'login',
              'input': {
                'account': 'synthetic',
                'password': 'synthetic-wrong',
                'captcha': '',
              },
              'failure': 'invalidCredentials',
            },
            {
              'method': 'login',
              'input': {
                'account': 'synthetic',
                'password': 'synthetic',
                'captcha': '',
              },
              'expect': {'status': 'ok', 'loginId': 'synthetic'},
            },
            {
              'method': 'profile',
              'input': <String, Object?>{},
              'expect': {'loginId': 'synthetic'},
            },
            {
              'method': 'terms',
              'input': <String, Object?>{},
              'expect': {'terms': <Object?>[]},
            },
          ],
        },
      ],
    };
    final file = File('${dir.path}/samples/suite.json');
    await file.writeAsString(jsonEncode(suite));
    final original = campusLog, logs = <String>[];
    void record(String line) => logs.add(line);
    campusLog = record;
    try {
      await runEduSamples(dir);
      expect(
        logs.where(
          (line) => line.contains('expectedFailure=invalidCredentials'),
        ),
        hasLength(1),
      );
      expect(logs.join(), isNot(contains('ScriptAdapter')));
      expect(identical(campusLog, record), isTrue);
      final unexpected = jsonDecode(jsonEncode(suite)) as Map;
      unexpected['scenarios'][0]['calls'][0]['failure'] = 'sessionExpired';
      await file.writeAsString(jsonEncode(unexpected));
      logs.clear();
      await expectLater(runEduSamples(dir), throwsFormatException);
      expect(logs.join(), contains('ScriptAdapter'));
      expect(identical(campusLog, record), isTrue);
    } finally {
      campusLog = original;
    }
  });
  test('生成声明与公开契约和宿主源码一致', () {
    expect(
      File('types/edu_plugin.d.ts').readAsStringSync(),
      generateEduTypes(),
    );
  });
}
