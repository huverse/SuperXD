import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:superxd/domain/edu_plugin.dart';

Map<String, Object?> sampleManifest() => {
  'id': 'io.github.synthetic.kingo',
  'name': '合成青果',
  'description': '合成插件',
  'version': '1.0.0',
  'apiVersion': 1,
  'kind': 'script',
  'minAppBuild': 51,
  'system': 'kingo',
  'systemName': '合成教务',
  'capabilities': ['password', 'profile', 'terms'],
  'schools': [],
  'customAddress': true,
  'addressExample': 'https://jw.example.edu',
  'network': [
    {
      'origin': r'$school',
      'pathPrefix': '/',
      'methods': ['GET', 'POST'],
      'purposes': ['auth', 'query'],
    },
  ],
  'pacing': [],
  'license': 'GPL-3.0-or-later',
  'repository': 'https://example.org/plugin',
  'maintainers': [
    {'name': 'synthetic'},
  ],
  'readCookies': ['JSESSIONID'],
};
EduPluginManifest parse(Map<String, Object?> input) =>
    EduPluginManifest.decode(utf8.encode(jsonEncode(input)), appBuild: 51);
void main() {
  test('pacing 的多个前缀属于同一配额，旧字段与空列表拒收', () {
    final input = sampleManifest()
      ..['pacing'] = [
        {
          'pathPrefixes': ['/wsxk/data', '/student/data.jsp'],
          'max': 6,
          'windowMs': 10000,
        },
      ];
    final rules = parse(input).pacing;
    expect(rules, hasLength(1));
    expect(rules.single.pathPrefixes, ['/wsxk/data', '/student/data.jsp']);
    expect(rules.single.max, 6);
    for (final rule in [
      {'pathPrefix': '/', 'max': 6, 'windowMs': 10000},
      {'pathPrefixes': <String>[], 'max': 6, 'windowMs': 10000},
    ]) {
      expect(
        () => parse(sampleManifest()..['pacing'] = [rule]),
        throwsA(
          isA<EduPluginInvalid>().having(
            (error) => error.field,
            'field',
            startsWith('pacing[0].'),
          ),
        ),
      );
    }
  });

  test('清单解析生成学校与系统；版本与名单保持原值', () {
    final input = sampleManifest();
    input['schools'] = [
      {
        'id': 'sample',
        'name': '合成学校',
        'aliases': ['SAMPLE'],
        'origin': 'HTTPS://JW.EXAMPLE.EDU:443/base/',
        'options': {'a': 'b'},
      },
    ];
    final parsed = parse(input);
    expect(parsed.readCookies, {'JSESSIONID'});
    expect(parsed.schools.single.id, 'io.github.synthetic.kingo:sample');
    expect(parsed.schools.single.origin, 'https://jw.example.edu/base');
    expect(parsed.system.supportsCustomAddress, true);
    expect(
      EduPluginVersion.parse('2.0.0').compareTo(parsed.version),
      greaterThan(0),
    );
  });
  final invalid = <String, List<Object?>>{
    'id': ['builtin.test', 'A.b', 'a', 'a.*'],
    'name': ['', 'a' * 41],
    'description': ['a' * 201, 42],
    'version': ['1.0', '01.0.0', '1.0.0-beta'],
    'apiVersion': [2, 1.0],
    'kind': ['config'],
    'minAppBuild': [52, '51'],
    'system': ['x', 'Xxx'],
    'systemName': ['', 'a' * 21],
    'capabilities': [
      ['terms'],
      ['password', 'profile', 'terms', 'fetch'],
      ['password', 'profile', 'terms', 'terms'],
    ],
    'schools': [{}, List.filled(501, <String, Object?>{})],
    'customAddress': ['true'],
    'addressExample': [
      'file:///tmp',
      'https://user:secret@example.org',
      'https://example.org?a=1',
    ],
    'network': [[], List.filled(33, <String, Object?>{})],
    'pacing': [List.filled(17, <String, Object?>{})],
    'userAgent': ['a' * 301],
    'charset': ['utf16'],
    'license': [null, 42, '', '  ', ' MIT', 'MIT\n', 'MIT OR ISC', 'a/b', '+'],
    'repository': ['http://example.org'],
    'maintainers': [[], List.filled(6, <String, Object?>{})],
    'verified': ['a' * 201],
    'changelog': ['a' * 501],
    'readCookies': [
      null,
      'JSESSIONID',
      List.filled(9, 'x'),
      [''],
      ['bad name'],
      ['a' * 65],
    ],
  };
  for (final field in invalid.entries) {
    for (var index = 0; index < field.value.length; index++) {
      test('拒绝 ${field.key} 的非法值 $index 并定位字段', () {
        final input = sampleManifest()..[field.key] = field.value[index];
        expect(
          () => parse(input),
          throwsA(
            isA<EduPluginInvalid>().having(
              (e) => e.field,
              'field',
              startsWith(field.key),
            ),
          ),
        );
      });
    }
  }
  test('未知字段以及嵌套的未知字段不忽略', () {
    expect(
      () => parse(sampleManifest()..['extra'] = true),
      throwsA(isA<EduPluginInvalid>().having((e) => e.field, 'field', 'extra')),
    );
    final input = sampleManifest();
    (input['network'] as List).first['wildcard'] = true;
    expect(
      () => parse(input),
      throwsA(
        isA<EduPluginInvalid>().having(
          (e) => e.field,
          'field',
          'network[0].wildcard',
        ),
      ),
    );
  });
  test('SPDX 许可标识符不限于原名单，保留原值', () {
    for (final license in [
      ...eduPluginLicenses,
      'GPL-2.0-only',
      'AGPL-3.0-only',
      'GPL-2.0+',
      '0BSD',
      'CC0-1.0',
      'Zlib',
    ]) {
      expect(
        parse(sampleManifest()..['license'] = license).json['license'],
        license,
      );
    }
  });
  test('清单 UTF-8、JSON 与字节上限', () {
    for (final bytes in [
      [255],
      utf8.encode('not json'),
      List.filled(65537, 32),
    ]) {
      expect(
        () => EduPluginManifest.decode(bytes, appBuild: 51),
        throwsA(
          isA<EduPluginInvalid>().having(
            (e) => e.field,
            'field',
            'manifest.json',
          ),
        ),
      );
    }
  });
}
