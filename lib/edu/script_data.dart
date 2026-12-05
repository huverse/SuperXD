import 'dart:convert';

import 'package:superxd/domain/campus_gateway.dart';
import 'package:superxd/domain/edu_adapter.dart';
import 'package:superxd/domain/schedule_edit.dart';
import 'package:superxd/domain/schedule_store.dart';

Never invalidScriptData(String field) => throw EduAdapterException(
  EduFailure.pageChanged,
  '教务返回的数据格式不符合规范',
  cause: field,
);
Map<String, Object?> scriptObject(
  Object? value,
  String field,
  Set<String> keys,
) {
  if (value is! Map<String, dynamic> ||
      value.keys.any((key) => !keys.contains(key))) {
    invalidScriptData(field);
  }
  return value;
}

String scriptText(Object? value, String field, {int max = 200, int min = 0}) {
  if (value == null && min == 0) return '';
  if (value is! String) invalidScriptData(field);
  final text = value.trim();
  if (text.runes.length < min || text.runes.length > max) {
    invalidScriptData(field);
  }
  return text;
}

List<Object?> scriptList(Object? value, String field, int max) {
  if (value is! List || value.length > max) invalidScriptData(field);
  return value;
}

int scriptInt(Object? value, String field, int min, int max) {
  if (value is! int || value < min || value > max) invalidScriptData(field);
  return value;
}

bool _empty(Object? value, String field, List<Object?> values) {
  if (value is! bool || value != values.isEmpty) invalidScriptData(field);
  return value;
}

EduTerm scriptTerm(Object? value) {
  final map = scriptObject(value, 'term', {
    'id',
    'name',
    'year',
    'yearName',
    'order',
  });
  final id = scriptText(map['id'], 'term.id', min: 1, max: 33);
  if (!RegExp(r'^[0-9A-Za-z_]{1,16}-[0-9A-Za-z_]{1,16}$').hasMatch(id)) {
    invalidScriptData('term.id');
  }
  final parts = id.split('-');
  if (map['year'] != parts[0]) invalidScriptData('term.year');
  scriptText(map['yearName'], 'term.yearName', max: 40);
  if (map['order'] != null && map['order'] is! int) {
    invalidScriptData('term.order');
  }
  final name = scriptText(map['name'], 'term.name', min: 1, max: 40);
  return EduTerm(
    id: id,
    name: name,
    storage: TermRef(xn: parts[0], xq: parts[1], label: name),
  );
}

EduTerms scriptTerms(Object? value) {
  final map = scriptObject(value, 'terms', {'terms', 'currentTermId'});
  final terms = scriptList(
    map['terms'],
    'terms.terms',
    100,
  ).map(scriptTerm).toList();
  if (terms.map((term) => term.id).toSet().length != terms.length) {
    invalidScriptData('terms.terms');
  }
  final current = scriptText(map['currentTermId'], 'currentTermId', max: 33);
  final selected = terms.where((term) => term.id == current).firstOrNull;
  if (current.isNotEmpty && selected == null) {
    invalidScriptData('currentTermId');
  }
  return EduTerms(terms: terms, current: selected);
}

CaptchaView scriptCaptcha(Object? value) {
  final map = scriptObject(value, 'captcha', {
    'imageBase64',
    'contentType',
    'prompt',
    'hint',
  });
  final image = scriptText(
    map['imageBase64'],
    'captcha.imageBase64',
    min: 1,
    max: 700000,
  );
  try {
    if (base64Decode(image).length > 512 * 1024) {
      invalidScriptData('captcha.imageBase64');
    }
  } on FormatException {
    invalidScriptData('captcha.imageBase64');
  }
  final type = map['contentType'];
  if (!{'image/png', 'image/jpeg', 'image/gif', 'image/bmp'}.contains(type)) {
    invalidScriptData('captcha.contentType');
  }
  return CaptchaView(
    imageBase64: image,
    contentType: type as String,
    prompt: scriptText(map['prompt'], 'captcha.prompt'),
    hint: scriptText(map['hint'], 'captcha.hint'),
  );
}

EduSchedule scriptSchedule(Object? value) {
  final map = scriptObject(value, 'schedule', {
    'empty',
    'courses',
    'termName',
    'student',
  });
  final raw = scriptList(map['courses'], 'courses', 500);
  final empty = _empty(map['empty'], 'empty', raw);
  final courses = <CourseRecord>[];
  for (var index = 0; index < raw.length; index++) {
    final field = 'courses[$index]';
    final course = scriptObject(raw[index], field, {
      'code',
      'name',
      'sectionId',
      'credit',
      'teacher',
      'meetings',
    });
    final meetings = <CourseMeeting>[];
    final rawMeetings = scriptList(course['meetings'], '$field.meetings', 100);
    for (var i = 0; i < rawMeetings.length; i++) {
      final where = '$field.meetings[$i]';
      final meeting = scriptObject(rawMeetings[i], where, {
        'weekday',
        'periodStart',
        'periodEnd',
        'place',
        'weeks',
        'parity',
      });
      final weeks = scriptList(
        meeting['weeks'],
        '$where.weeks',
        53,
      ).map((week) => scriptInt(week, '$where.weeks', 1, 53)).toList();
      if (weeks.toSet().length != weeks.length) {
        invalidScriptData('$where.weeks');
      }
      final parity = meeting['parity'] ?? 'all';
      if (!{'all', 'odd', 'even'}.contains(parity)) {
        invalidScriptData('$where.parity');
      }
      meetings.add(
        CourseMeeting(
          weekday: scriptInt(meeting['weekday'], '$where.weekday', 1, 7),
          periodStart: scriptInt(
            meeting['periodStart'],
            '$where.periodStart',
            1,
            30,
          ),
          periodEnd: scriptInt(meeting['periodEnd'], '$where.periodEnd', 1, 30),
          place: scriptText(meeting['place'], '$where.place'),
          weeks: weeks,
          parity: parity as String,
        ),
      );
    }
    final credit = course['credit'];
    if (credit != null && (credit is! num || !credit.isFinite)) {
      invalidScriptData('$field.credit');
    }
    courses.add(
      CourseRecord(
        courseCode: scriptText(course['code'], '$field.code', min: 1),
        courseName: scriptText(course['name'], '$field.name', min: 1),
        sectionId: scriptText(course['sectionId'], '$field.sectionId', min: 1),
        credit: credit as num?,
        teacherName: scriptText(course['teacher'], '$field.teacher'),
        meetings: meetings,
      ),
    );
  }
  try {
    validateSchedule(courses);
  } on ScheduleValidation {
    invalidScriptData('courses');
  }
  final student = map['student'] == null
      ? <String, Object?>{}
      : scriptObject(map['student'], 'student', {
          'loginId',
          'name',
          'className',
        });
  return EduSchedule(
    courses: courses,
    empty: empty,
    termLabel: scriptText(map['termName'], 'termName'),
    loginId: scriptText(student['loginId'], 'student.loginId'),
    name: scriptText(student['name'], 'student.name'),
    className: scriptText(student['className'], 'student.className'),
  );
}

Object? _grade(Object? value, String field) {
  if (value == null) return null;
  if (value is num && value.isFinite) return value;
  if (value is String) return scriptText(value, field, max: 2000);
  invalidScriptData(field);
}

EduGradePage scriptGradePage(Object? value, String field) {
  final map = scriptObject(value, field, {
    'empty',
    'header',
    'courses',
    'summaries',
  });
  final raw = scriptList(map['courses'], '$field.courses', 1000);
  final empty = _empty(map['empty'], '$field.empty', raw);
  final header = scriptObject(map['header'], '$field.header', {
    'loginId',
    'termId',
    'termName',
    'name',
    'className',
  });
  final courses = <GradeCourse>[];
  for (var i = 0; i < raw.length; i++) {
    final at = '$field.courses[$i]';
    final course = scriptObject(raw[i], at, {
      'code',
      'name',
      'credit',
      'score',
      'earnedCredit',
      'gradePoint',
      'usualScore',
      'midtermScore',
      'finalScore',
      'skillScore',
      'totalScore',
      'attributes',
    });
    final attributes = course['attributes'] ?? <String, Object?>{};
    if (attributes is! Map<String, dynamic> || attributes.length > 20) {
      invalidScriptData('$at.attributes');
    }
    courses.add(
      GradeCourse(
        courseCode: scriptText(course['code'], '$at.code', max: 2000),
        courseName: scriptText(course['name'], '$at.name', min: 1, max: 2000),
        credit: _grade(course['credit'], '$at.credit'),
        score: _grade(course['score'], '$at.score'),
        earnedCredit: _grade(course['earnedCredit'], '$at.earnedCredit'),
        gradePoint: _grade(course['gradePoint'], '$at.gradePoint'),
        usualScore: _grade(course['usualScore'], '$at.usualScore'),
        midtermScore: _grade(course['midtermScore'], '$at.midtermScore'),
        finalScore: _grade(course['finalScore'], '$at.finalScore'),
        skillScore: _grade(course['skillScore'], '$at.skillScore'),
        totalScore: _grade(course['totalScore'], '$at.totalScore'),
        attributes: attributes.map(
          (key, value) => MapEntry(
            scriptText(key, '$at.attributes.key', max: 2000),
            scriptText(value, '$at.attributes.$key', max: 2000),
          ),
        ),
      ),
    );
  }
  final summaries = <GradeSummary>[];
  for (final item in scriptList(
    map['summaries'] ?? [],
    '$field.summaries',
    1000,
  )) {
    final row = scriptObject(item, '$field.summaries', {
      'category',
      'earnedCredit',
      'gpa',
      'averageScore',
      'weightedAverage',
    });
    summaries.add(
      GradeSummary(
        category: scriptText(
          row['category'],
          '$field.summaries.category',
          max: 2000,
        ),
        earnedCredit: _grade(row['earnedCredit'], 'earnedCredit'),
        gpa: _grade(row['gpa'], 'gpa'),
        averageScore: _grade(row['averageScore'], 'averageScore'),
        weightedAverage: _grade(row['weightedAverage'], 'weightedAverage'),
      ),
    );
  }
  return EduGradePage(
    courses: courses,
    empty: empty,
    loginId: scriptText(header['loginId'], '$field.header.loginId', max: 2000),
    termId: scriptText(header['termId'], '$field.header.termId', max: 33),
    termLabel: scriptText(header['termName'], '$field.header.termName', max: 2000),
    name: scriptText(header['name'], '$field.header.name', max: 2000),
    className: scriptText(
      header['className'],
      '$field.header.className',
      max: 2000,
    ),
    summaries: summaries,
  );
}

EduGrades scriptGrades(Object? value) {
  final map = scriptObject(value, 'grades', {'effective', 'original'});
  return EduGrades(
    effective: scriptGradePage(map['effective'], 'effective'),
    original: map['original'] == null
        ? null
        : scriptGradePage(map['original'], 'original'),
  );
}

EduBells scriptBells(Object? value) {
  final map = scriptObject(value, 'bells', {
    'empty',
    'periods',
    'message',
    'termName',
  });
  final raw = scriptList(map['periods'], 'periods', 30);
  final empty = _empty(map['empty'], 'empty', raw);
  final periods = <BellPeriod>[];
  final used = <int>{};
  for (final item in raw) {
    final row = scriptObject(item, 'periods', {
      'period',
      'dayPart',
      'start',
      'end',
    });
    final period = scriptInt(row['period'], 'period', 1, 30);
    final name = switch (row['dayPart']) {
      'morning' => '上午',
      'afternoon' => '下午',
      'evening' => '晚上',
      '' => '',
      _ => null,
    };
    if (name == null || !used.add(period)) invalidScriptData('periods');
    final start = scriptText(row['start'], 'start'),
        end = scriptText(row['end'], 'end');
    final clock = RegExp(r'^(?:[01]\d|2[0-3]):[0-5]\d$');
    if (!clock.hasMatch(start) ||
        !clock.hasMatch(end) ||
        start.compareTo(end) >= 0) {
      invalidScriptData('periods.time');
    }
    periods.add(
      BellPeriod(
        period: period,
        dayPart: name,
        dayPartCode: row['dayPart'] as String,
        start: start,
        end: end,
      ),
    );
  }
  return EduBells(
    periods: periods,
    empty: empty,
    message: scriptText(map['message'], 'message', max: 60),
    termLabel: scriptText(map['termName'], 'termName'),
  );
}
