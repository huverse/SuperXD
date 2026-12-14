import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:superxd/domain/edu_adapter.dart';
import 'package:superxd/domain/edu_plugin.dart';
import 'package:superxd/domain/schedule_store.dart';
import 'package:superxd/domain/school_profile.dart';
import 'package:superxd/edu/builtin_schools.dart';
import 'package:superxd/edu/kingo_adapter.dart';
import 'package:superxd/edu/kingo_client.dart';
import 'package:superxd/edu/script_adapter.dart';
import 'package:superxd/domain/grades.dart';

import 'grades_test.dart' show transcript;

Future<EduPluginPackage> kingoPackage() async => EduPluginPackage(
  manifest: EduPluginManifest.decode(
    await File('edu_plugins/kingo/manifest.json').readAsBytes(),
    appBuild: 51,
  ),
  script: await File('edu_plugins/kingo/index.js').readAsString(),
  digest: 'synthetic',
  bytes: Uint8List(0),
);

class SyntheticKingo {
  String? salt;
  bool captcha = false;
  bool cookieOnly = false;
  String? error;
  bool populated = false;
  bool fallback = false;
  final requests = <http.Request>[];
  http.Client client() => MockClient((request) async {
    requests.add(request);
    String body = '';
    final path = request.url.path;
    if (salt != null && path.endsWith('/SetKingoEncypt.jsp')) body = 'getEncParams_salt';
    if (request.url.queryParameters['method'] == 'getTempSalt') body = salt!;
    if (path.endsWith('/cas/login.action')) {
      return http.Response(
        cookieOnly ? '<html>合成登录</html>' : 'var _ssessionid="S";',
        200,
        headers: {
          'content-type': 'text/html; charset=utf-8',
          'set-cookie': 'JSESSIONID=S; Path=/; HttpOnly',
        },
      );
    }
    if (request.url.queryParameters['method'] == 'getTempDeskey') {
      body = 'a1b2c3d4e5f6a7b8';
    }
    if (request.url.queryParameters['method'] == 'getTempNowtime') {
      body = '1790000000000';
    }
    if (path.endsWith('/cas/logon.action')) {
      body = captcha
          ? '{"status":"401","message":"验证码"}'
          : '{"status":"200","result":"/frame/homes.action"}';
    }
    if (path.endsWith('/cas/genValidateCode')) {
      return http.Response.bytes(
        [1, 2, 3],
        200,
        headers: {'content-type': 'image/png'},
      );
    }
    if (path.endsWith('SetMainInfo.jsp')) body = "G_USER_CODE='internal';_currentXn='2026';_currentXq='0';_loginid='A';";
    if (path.endsWith('SchoolTimetable.jsp')) {
      body = '<input id="xn" value="2026"><input id="xq_m" value="0">';
    }
    if (path.endsWith('getDropLists.action')) {
      body = '[{"code":"2026-0","name":"2026-2027学年第一学期"}]';
    }
    if (path.contains('xkjg.ckdgxsxdkchj_data')) {
      if (error == 'expired') {
        return http.Response(
          '请重新登录',
          200,
          headers: {'content-type': 'text/html; charset=utf-8'},
        );
      }
      if (error == 'rate') {
        return http.Response(
          '',
          302,
          headers: {'location': '/frame/errors/406.jsp'},
        );
      }
      body = populated
          ? '<h1>学生个人课表</h1><p>课程门数：1</p><table><tr><th>上课时间地点</th></tr>${[
              for (final section in ['A', 'B']) '<tr><td>$section</td><td></td><td>[C]合成课程</td><td></td><td>2</td><td></td><td>[T]合成教师</td><td></td><td></td><td></td><td>1-4周 一[1-2] 合成教室</td><td></td></tr>',
            ].join()}</table>'
          : '<h1>学生个人课表</h1><p>课程门数：0</p>';
    }
    if (path.endsWith('xscj.stuckcj.jsp')) {
      body = '<input id="rxnj" value="2026"><input id="nj" value="2026">';
    }
    if (path.endsWith('xscj.stuckcj_data_exp.jsp') ||
        path.endsWith('xscj.stuckcj_data.jsp')) {
      body = fallback && path.endsWith('_exp.jsp')
          ? ''
          : populated
          ? transcript(
              original: request.body.contains('ysyx=yscj'),
              account: 'A',
              label: '2026-2027学年第一学期',
            )
          : '<p>学生成绩</p><p>没有检索到记录!</p>';
    }
    if (path.endsWith('SchoolTimetable.show.jsp')) body = '<h1>合成学院2026-2027学年第一学期作息时间</h1><table><tr><td>上午</td><td>1</td><td>08:00</td><td>08:45</td></tr></table>';
    return http.Response(
      body,
      200,
      headers: {'content-type': 'text/html; charset=utf-8'},
    );
  });
}

const _school = SchoolProfile(
  id: 'synthetic',
  name: '合成学院',
  adapterId: 'builtin.kingo',
  origin: 'https://synthetic.example',
);
void main() {
  for (final salt in [null, '', ' salt ']) {
    test('脚本与内置签名一致，盐为 $salt', () async {
      final native = SyntheticKingo()..salt = salt;
      final js = SyntheticKingo()..salt = salt;
      final builtin = KingoClient(school: _school, client: native.client());
      final script = ScriptAdapter(school: _school, plugin: await kingoPackage(), client: js.client());
      addTearDown(builtin.dispose);
      addTearDown(script.dispose);
      await builtin.login('A', 'synthetic');
      await script.login('A', 'synthetic');
      String body(SyntheticKingo server) => server.requests.singleWhere((r) => r.url.path.endsWith('logon.action')).body;
      expect(body(js), body(native));
      expect(js.requests.where((r) => r.url.queryParameters['method'] == 'getTempSalt'), hasLength(salt == null ? 0 : 1));
    });
  }
  for (final cookieOnly in [false, true]) {
    test('同一合成页面对拍登录、验证码、学期、空课表、成绩两份、作息、错误（Cookie回退=$cookieOnly）', () async {
      final native = SyntheticKingo()..cookieOnly = cookieOnly,
          js = SyntheticKingo()..cookieOnly = cookieOnly;
      final builtin = KingoAdapter(
        school: _school,
        client: KingoClient(school: _school, client: native.client()),
      );
      final script = ScriptAdapter(
        school: _school,
        plugin: await kingoPackage(),
        client: js.client(),
      );
      addTearDown(builtin.dispose);
      addTearDown(script.dispose);
      native.captcha = js.captcha = true;
      final first = await builtin.login('A', 'synthetic'),
          second = await script.login('A', 'synthetic');
      expect(second.captcha!.imageBase64, first.captcha!.imageBase64);
      expect(second.captcha!.hint, first.captcha!.hint);
      expect(
        (await script.refreshCaptcha()).imageBase64,
        (await builtin.refreshCaptcha()).imageBase64,
      );
      native.captcha = js.captcha = false;
      native.requests.clear();
      js.requests.clear();
      final left = await builtin.login('A', 'synthetic', captcha: '0000'),
          right = await script.login('A', 'synthetic', captcha: '0000');
      expect(right.loginId, left.loginId);
      expect(right.current!.id, left.current!.id);
      expect(
        right.terms.map((term) => term.name),
        left.terms.map((term) => term.name),
      );
      expect(native.requests, hasLength(9));
      expect(
        js.requests.map((r) => r.url.path),
        native.requests.map((r) => r.url.path),
      );
      expect(
        js.requests.firstWhere((r) => r.url.path.endsWith('logon.action')).body,
        native.requests
            .firstWhere((r) => r.url.path.endsWith('logon.action'))
            .body,
      );
      expect(
        (await script.fetchProfile()).loginId,
        (await builtin.fetchProfile()).loginId,
      );
      expect(
        (await script.listTerms()).terms.map((term) => term.id),
        (await builtin.listTerms()).terms.map((term) => term.id),
      );
      final term = builtin.term(const TermRef(xn: '2026', xq: '0'));
      expect(
        (await script.fetchSchedule(term)).empty,
        (await builtin.fetchSchedule(term)).empty,
      );
      final gradesA = await builtin.fetchGrades(term),
          gradesB = await script.fetchGrades(term);
      expect(gradesB.effective.empty, gradesA.effective.empty);
      expect(gradesB.original!.empty, gradesA.original!.empty);
      final bellsA = await builtin.fetchBells(term),
          bellsB = await script.fetchBells(term);
      expect(bellsB.termLabel, bellsA.termLabel);
      expect(bellsB.periods.single.start, bellsA.periods.single.start);
      expect(bellsB.periods.single.dayPart, bellsA.periods.single.dayPart);
      expect(
        js.requests.map((r) => '${r.method} ${r.url.path}'),
        native.requests.map((r) => '${r.method} ${r.url.path}'),
      );
      native.populated = js.populated = true;
      native.fallback = js.fallback = true;
      final scheduleA = await builtin.fetchSchedule(term),
          scheduleB = await script.fetchSchedule(term);
      expect(
        scheduleB.courses.map((row) => row.toJson()).toList(),
        scheduleA.courses.map((row) => row.toJson()).toList(),
      );
      expect(scheduleB.courses, hasLength(2));
      final nonemptyA = await builtin.fetchGrades(term),
          nonemptyB = await script.fetchGrades(term);
      expect(nonemptyB.effective.courses, hasLength(1));
      expect(nonemptyB.original!.courses, hasLength(1));
      expect(
        js.requests.where((r) => r.url.path.endsWith('xscj.stuckcj_data.jsp')),
        hasLength(2),
      );
      expect(
        nonemptyB.effective.courses.map(gradeCourseJson).toList(),
        nonemptyA.effective.courses.map(gradeCourseJson).toList(),
      );
      expect(
        nonemptyB.original!.courses.map(gradeCourseJson).toList(),
        nonemptyA.original!.courses.map(gradeCourseJson).toList(),
      );
      expect(
        nonemptyB.effective.summaries.map(gradeSummaryJson).toList(),
        nonemptyA.effective.summaries.map(gradeSummaryJson).toList(),
      );
      expect(
        script.matchesGradeTerm(nonemptyB.effective.termId!, term),
        builtin.matchesGradeTerm(nonemptyA.effective.termLabel, term),
      );
      expect(
        js.requests.map((r) => '${r.method} ${r.url.path}'),
        native.requests.map((r) => '${r.method} ${r.url.path}'),
      );
      for (final error in ['expired', 'rate']) {
        native.error = js.error = error;
        final code = error == 'expired'
            ? EduFailure.sessionExpired
            : EduFailure.rateLimited;
        for (final adapter in [builtin, script]) {
          await expectLater(
            adapter.fetchSchedule(term),
            throwsA(
              isA<EduAdapterException>().having(
                (e) => e.failure,
                'failure',
                code,
              ),
            ),
          );
        }
      }
    });
  }

  test('青果 JS 参考插件：User-Agent 与内置一致、子路径跳转对拍一致、学期 JSON 损坏报 PAGE_CHANGED', () async {
    final pkg = await kingoPackage();
    expect(pkg.manifest.userAgent, builtinKingoUserAgent);

    const subSchool = SchoolProfile(
      id: 'synthetic.sub',
      name: '合成学院',
      adapterId: 'io.github.huverse.kingo',
      origin: 'https://jw.example.edu/jwweb',
    );
    for (final redirect in ['/jwweb/frame/homes.action', 'frame/homes.action']) {
      var badTermsJson = false;
      List<http.Request> wire(List<http.Request> log) => log;
      http.Client mockFor(List<http.Request> log) => MockClient((request) async {
        log.add(request);
        final p = request.url.path;
        var body = '';
        if (p == '/jwweb/cas/login.action') body = 'var _ssessionid="S";';
        if (request.url.queryParameters['method'] == 'getTempDeskey') body = 'a1b2c3d4e5f6a7b8';
        if (request.url.queryParameters['method'] == 'getTempNowtime') body = '1790000000000';
        if (p == '/jwweb/cas/logon.action') body = '{"status":"200","result":"$redirect"}';
        if (p == '/jwweb/frame/home/js/SetMainInfo.jsp') {
          body = "G_USER_CODE='internal';_currentXn='2026';_currentXq='0';_loginid='A';";
        }
        if (p == '/jwweb/public/SchoolTimetable.jsp') {
          body = '<input id="xn" value="2026"><input id="xq_m" value="0">';
        }
        if (p == '/jwweb/frame/droplist/getDropLists.action') {
          body = badTermsJson ? '<html>系统维护</html>' : '[{"code":"2026-0","name":"2026-2027学年第一学期"}]';
        }
        return http.Response(body, 200, headers: {'content-type': 'text/html; charset=utf-8'});
      });
      final nativeReqs = wire(<http.Request>[]), jsReqs = wire(<http.Request>[]);
      final builtin = KingoAdapter(
        school: subSchool,
        client: KingoClient(school: subSchool, client: mockFor(nativeReqs)),
      );
      final script = ScriptAdapter(
        school: subSchool,
        plugin: pkg,
        client: mockFor(jsReqs),
      );
      addTearDown(builtin.dispose);
      addTearDown(script.dispose);

      await builtin.login('A', 'synthetic');
      await script.login('A', 'synthetic');
      expect(
        jsReqs.map((r) => '${r.method} ${r.url.origin}${r.url.path} ${r.headers['User-Agent']} ${r.headers['Referer'] ?? ''}'),
        nativeReqs.map((r) => '${r.method} ${r.url.origin}${r.url.path} ${r.headers['User-Agent']} ${r.headers['Referer'] ?? ''}'),
      );
      expect(jsReqs.any((r) => r.url.path.contains('/jwweb/jwweb/')), isFalse);

      badTermsJson = true;
      await expectLater(
        script.listTerms(),
        throwsA(
          isA<EduAdapterException>().having(
            (e) => e.failure,
            'failure',
            EduFailure.pageChanged,
          ),
        ),
      );
    }
  });
}
