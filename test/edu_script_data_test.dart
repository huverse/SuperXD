import 'package:flutter_test/flutter_test.dart';
import 'package:superxd/domain/edu_adapter.dart';
import 'package:superxd/edu/script_data.dart';

void main() {
  final cases = <String, void Function()>{
    'term id': () => scriptTerm({'id': 'opaque', 'year': '2026', 'name': '学期'}),
    'term year': () =>
        scriptTerm({'id': '2026-0', 'year': 'wrong', 'name': '学期'}),
    'term duplicate': () => scriptTerms({
      'terms': List.filled(2, {'id': '2026-0', 'year': '2026', 'name': '学期'}),
    }),
    'term current': () =>
        scriptTerms({'terms': <Object?>[], 'currentTermId': 'unknown'}),
    'captcha contentType': () =>
        scriptCaptcha({'imageBase64': 'AA==', 'contentType': 'text/html'}),
    'captcha size': () => scriptCaptcha({
      'imageBase64': 'A' * 699056,
      'contentType': 'image/png',
    }),
    'schedule implicit empty': () =>
        scriptSchedule({'empty': false, 'courses': <Object?>[]}),
    'schedule too many': () => scriptSchedule({
      'empty': false,
      'courses': List.filled(501, <String, Object?>{}),
    }),
    'schedule invalid meeting': () => scriptSchedule({
      'empty': false,
      'courses': [
        {
          'code': 'C',
          'name': '合成',
          'sectionId': 'S',
          'meetings': [
            {
              'weekday': 8,
              'periodStart': 1,
              'periodEnd': 2,
              'weeks': [1],
            },
          ],
        },
      ],
    }),
    'grades invalid score': () => scriptGrades({
      'effective': {
        'empty': false,
        'header': <String, Object?>{},
        'courses': [
          {'name': '合成', 'score': <String, Object?>{}},
        ],
      },
    }),
    'grades too many': () => scriptGrades({
      'effective': {
        'empty': false,
        'header': <String, Object?>{},
        'courses': List.filled(1001, <String, Object?>{}),
      },
    }),
    'grades implicit empty': () => scriptGrades({
      'effective': {
        'empty': false,
        'header': <String, Object?>{},
        'courses': <Object?>[],
      },
    }),
    'bells invalid time': () => scriptBells({
      'empty': false,
      'periods': [
        {'period': 1, 'dayPart': 'morning', 'start': '25:00', 'end': '26:00'},
      ],
    }),
    'bells duplicate': () => scriptBells({
      'empty': false,
      'periods': List.filled(2, {
        'period': 1,
        'dayPart': 'morning',
        'start': '08:00',
        'end': '08:45',
      }),
    }),
    'bells implicit empty': () =>
        scriptBells({'empty': false, 'periods': <Object?>[]}),
  };
  for (final entry in cases.entries) {
    test('拒绝 ${entry.key}，PAGE_CHANGED 保留本机数据', () {
      expect(
        entry.value,
        throwsA(
          isA<EduAdapterException>().having(
            (e) => e.failure,
            'failure',
            EduFailure.pageChanged,
          ),
        ),
      );
    });
  }
  test('无抬头显式空成绩留给通用网关的双空加身份核对', () {
    final result = scriptGrades({
      'effective': {
        'empty': true,
        'header': <String, Object?>{},
        'courses': <Object?>[],
      },
      'original': {
        'empty': true,
        'header': <String, Object?>{},
        'courses': <Object?>[],
      },
    });
    expect(result.effective.empty, true);
    expect(result.effective.termLabel, '');
  });

  test('作息 dayPart 允许空串（教务未写分段），显示名为空', () {
    final bells = scriptBells({
      'empty': false,
      'periods': [
        {'period': 1, 'dayPart': '', 'start': '12:00', 'end': '12:45'},
      ],
    });
    expect(bells.periods.single.dayPart, '');
    expect(bells.periods.single.dayPartCode, '');
  });
}
