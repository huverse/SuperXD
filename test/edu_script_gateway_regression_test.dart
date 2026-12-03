import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import 'package:superxd/domain/edu_plugin.dart';
import 'package:superxd/domain/schedule_store.dart';
import 'package:superxd/domain/school_profile.dart';
import 'package:superxd/edu/script_adapter.dart';
import 'package:superxd/gateway/edu_campus_gateway.dart';
import 'package:superxd/local/app_database.dart';

import 'edu_plugin_manifest_test.dart' show sampleManifest;

const term = TermRef(xn: '2026', xq: '0', label: '所查学期');
const school = SchoolProfile(
  id: 'synthetic',
  name: '合成学校',
  adapterId: 'io.github.synthetic.kingo',
  origin: 'https://school.example',
);
const owner = 'account-a';

void main() {
  setUpAll(() {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
  });
  late Directory directory;
  late AppDatabase db;
  late EduCampusGateway gateway;
  late ScriptAdapter adapter;
  late Completer<void> requested;
  late Completer<http.Response> response;

  Future<void> open({
    String scheduleOwner = owner,
    String termId = '2026-0',
    String termName = '合成学期显示名',
    bool waitForHttp = false,
    bool reportExpired = false,
    bool login = true,
  }) async {
    final manifest = sampleManifest()
      ..['capabilities'] = [
        'password',
        'profile',
        'terms',
        'schedule',
        'grades',
        'bells',
      ];
    final script =
        """
      const terms = [{id:'2026-0',year:'2026',name:'所查学期'}];
      defineAdapter({
        login: () => ({status:'ok',loginId:'account-a',terms}),
        profile: () => ({loginId:'account-a'}),
        terms: () => ({terms}),
        schedule: async () => {
          ${waitForHttp ? "await sxd.http.request({url:'/schedule', method:'GET', purpose:'query'});" : ''}
          ${reportExpired ? "throw sxd.fail('SESSION_EXPIRED');" : ''}
          sxd.session.set('last', 'schedule');
          return {empty:false,student:{loginId:${jsonEncode(scheduleOwner)},name:'合成姓名'},courses:[
            {code:'C',name:'合成课程',sectionId:'S',meetings:[]}]};
        },
        bells: () => {
          sxd.session.set('beforeBells', sxd.session.get('last') ?? '');
          sxd.session.set('last','bells');
          return {empty:true,periods:[]};
        },
        grades: () => {
          sxd.session.set('beforeGrades',sxd.session.get('last') ?? '');
          sxd.session.set('last','grades');
          return {effective:{empty:false,header:{loginId:'account-a',termId:${jsonEncode(termId)},termName:${jsonEncode(termName)}},courses:[{name:'合成课程',code:'C',score:80}]}};
        }
      });
    """;
    adapter = ScriptAdapter(
      school: school,
      client: MockClient((_) {
        requested.complete();
        return response.future;
      }),
      plugin: EduPluginPackage(
        manifest: EduPluginManifest.decode(
          utf8.encode(jsonEncode(manifest)),
          appBuild: 51,
        ),
        script: script,
        digest: 'synthetic',
        bytes: Uint8List(0),
      ),
    );
    db = await AppDatabase.open(databasePath: '${directory.path}/account.db');
    gateway = EduCampusGateway(database: db, adapter: adapter);
    if (login) expect((await gateway.login(owner, 'synthetic')).ok, isTrue);
  }

  Future<void> close() async {
    adapter.dispose();
    await db.close();
  }

  setUp(() async {
    directory = await Directory.systemTemp.createTemp('edu-session-');
    requested = Completer();
    response = Completer();
  });
  tearDown(() async {
    await close();
    await directory.delete(recursive: true);
  });

  test('R1 课表抬头属于其他账号时保留本机版本、姓名及快照', () async {
    await open(scheduleOwner: 'account-b');
    await db.syncSchedule(
      term,
      [
        CourseRecord(
          courseCode: 'old',
          courseName: '已有课程',
          sectionId: 'old',
          credit: null,
          teacherName: '',
          meetings: [],
        ),
      ],
      confirm: false,
      now: '2026-01-01T00:00:00Z',
    );
    await db.updateSessionNames('原姓名', '原班级');
    final head = await db.headRevisionId(term),
        before = (await db.readSession())!;
    expect((await gateway.syncSchedule(term)).error?.code, 'UPSTREAM_FORMAT');
    expect(await db.headRevisionId(term), head);
    final session = (await db.readSession())!;
    expect(
      [
        session.loginId,
        session.displayName,
        session.className,
        session.cookieJson,
      ],
      [owner, '原姓名', '原班级', before.cookieJson],
    );
    expect(
      (await gateway.readSchedule(ScheduleScope.term(term)))
          .data!
          .courses
          .single
          .courseCode,
      'old',
    );
  });

  test('R2 成功方法的 Cookie 与 session 经 SQLite 重启和后续操作保留', () async {
    await open(waitForHttp: true);
    final pending = gateway.syncSchedule(term);
    await requested.future;
    response.complete(
      http.Response(
        'ok',
        200,
        headers: {'set-cookie': 'JSESSIONID=rotated; Path=/; HttpOnly'},
      ),
    );
    expect((await pending).ok, isTrue);
    Map<String, dynamic> saved(String json) =>
        jsonDecode(json) as Map<String, dynamic>;
    final snapshot = saved((await db.readSession())!.cookieJson);
    expect(snapshot['session']['last'], 'schedule');
    expect(
      snapshot['cookies'][school.origin]['JSESSIONID']['value'],
      'rotated',
    );
    await close();
    await open(login: false);
    expect((await gateway.restoreSession()).ok, isTrue);
    expect((await gateway.syncBells(term)).ok, isTrue);
    expect((await gateway.syncGrades(term)).ok, isTrue);
    final finalSession = (await db.readSession())!;
    expect(saved(finalSession.cookieJson)['session'], {
      'last': 'grades',
      'beforeBells': 'schedule',
      'beforeGrades': 'bells',
    });
    expect(finalSession.displayName, '合成姓名');
  });

  for (final replace in [false, true]) {
    test('R2 在途请求完成前会话被${replace ? '替换' : '清除'}，旧快照不能写回', () async {
      await open(waitForHttp: true);
      final pending = gateway.syncSchedule(term);
      await requested.future;
      if (replace) {
        await db.writeSession(
          const SavedSession(
            loginId: owner,
            displayName: '新会话',
            className: '',
            cookieJson: '{"session":{},"cookies":{}}',
            savedAt: '2027-01-01T00:00:00Z',
          ),
        );
      } else {
        await db.clearSession();
      }
      response.complete(
        http.Response('late', 200, headers: {'set-cookie': 'JSESSIONID=stale'}),
      );
      expect((await pending).error?.code, 'ACCOUNT_CHANGED');
      final remaining = await db.readSession();
      if (replace) {
        expect(remaining!.displayName, '新会话');
        expect(remaining.cookieJson, '{"session":{},"cookies":{}}');
      } else {
        expect(remaining, isNull);
      }
      expect(await db.headRevisionId(term), isNull);
    });
  }

  test('R2 排队或取消的操作不能回滚、保存或发布在途快照', () async {
    await open(waitForHttp: true);
    final before = (await db.readSession())!.cookieJson;
    final pending = gateway.syncSchedule(term);
    await requested.future;
    expect((await gateway.syncBells(term)).error?.code, 'SYNC_BUSY');
    adapter.cancelRequests();
    expect((await pending).ok, isFalse);
    response.complete(
      http.Response('late', 200, headers: {'set-cookie': 'JSESSIONID=stale'}),
    );
    await Future<void>.delayed(Duration.zero);
    expect((await db.readSession())!.cookieJson, before);
    expect(await db.headRevisionId(term), isNull);
  });

  test('R5 已缓存的插件成绩只存了学期编号时，离线使用所查学期名', () async {
    await open();
    expect((await gateway.syncGrades(term)).ok, true);
    final row = (await db.gradesRow(term))!;
    final payload =
        jsonDecode(row['payload_json'] as String) as Map<String, dynamic>;
    payload['term']['label'] = term.key;
    await db.writeGrades(
      term.xn,
      term.xq,
      row['fetched_at'] as String,
      jsonEncode(payload),
    );
    final cached = await gateway.readGrades(term);
    expect(cached.data!.term.label, term.label);
    expect(cached.data!.effective.single.score, 80);
  });

  test('R2 旧请求晚到的失效响应不能删除已替换的会话', () async {
    await open(waitForHttp: true, reportExpired: true);
    final pending = gateway.syncSchedule(term);
    await requested.future;
    await db.writeSession(
      const SavedSession(
        loginId: owner,
        displayName: '新会话',
        className: '',
        cookieJson: '{"session":{},"cookies":{}}',
        savedAt: '2027-01-01T00:00:00Z',
      ),
    );
    response.complete(http.Response('late', 200));
    expect((await pending).error?.code, 'ACCOUNT_CHANGED');
    expect((await db.readSession())?.displayName, '新会话');
  });

  for (final label in ['教务抬头显示名', '']) {
    test('R5 同一学期按 id 核对，显示名「$label」同步与读缓存一致', () async {
      await open(termName: label);
      final result = await gateway.syncGrades(term);
      expect(result.ok, isTrue);
      final display = label.isEmpty ? term.label : label;
      expect(result.data!.term.label, display);
      expect((await gateway.readGrades(term)).data!.term.label, display);
    });
  }
  for (final id in ['2026-1', '']) {
    test('R5 即使显示名相同，无效学期 id「$id」不能写成绩缓存', () async {
      await open(termId: id, termName: term.label);
      expect(
        (await gateway.syncGrades(term)).error?.code,
        'GRADE_DATA_INVALID',
      );
      expect(await db.gradesRow(term), isNull);
    });
  }
}
