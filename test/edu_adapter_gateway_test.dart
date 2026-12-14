import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import 'package:superxd/domain/account.dart';
import 'package:superxd/domain/campus_gateway.dart';
import 'package:superxd/domain/edu_adapter.dart';
import 'package:superxd/domain/schedule_store.dart';
import 'package:superxd/domain/school_profile.dart';
import 'package:superxd/edu/edu_adapters.dart';
import 'package:superxd/gateway/account_gateway.dart';
import 'package:superxd/gateway/edu_campus_gateway.dart';
import 'package:superxd/gateway/edu_errors.dart';
import 'package:superxd/local/account_store.dart';
import 'package:superxd/local/app_database.dart';

const _term = TermRef(xn: 'opaque/year', xq: '', label: '合成学期');
const _school = SchoolProfile(id: 'synthetic', name: '合成学校', adapterId: 'synthetic', origin: 'https://school.example');
final _courses = [CourseRecord(courseCode: 'C', courseName: '合成课', sectionId: 'A', credit: 1, teacherName: '', meetings: []), CourseRecord(courseCode: 'C', courseName: '合成课', sectionId: 'B', credit: 1, teacherName: '', meetings: [])];
const _grade = GradeCourse(courseCode: 'C', courseName: '合成课', credit: 2, score: 80);
const _bell = BellPeriod(period: 1, dayPart: '上午', dayPartCode: 'morning', start: '08:00', end: '08:45');

void main() {
  setUpAll(() { sqfliteFfiInit(); databaseFactory = databaseFactoryFfi; });
  late AppDatabase db;
  late _Adapter adapter;
  late EduCampusGateway gateway;
  setUp(() async {
    db = await AppDatabase.openMemory(); adapter = _Adapter(); gateway = EduCampusGateway(database: db, adapter: adapter);
    await db.writeSession(const SavedSession(loginId: 'A', displayName: '', className: '', cookieJson: '{"opaque":"state"}', savedAt: '2026-12-02T00:00:00Z'));
  });
  tearDown(() async { adapter.dispose(); await db.close(); });

  test('适配恢复坏快照返回错误而不向页面抛异常，不清本机会话', () async {
    adapter.badSnapshot = true;
    final result = await gateway.restoreSession();
    expect(result.error!.code, 'UPSTREAM_FORMAT');
    expect(await db.readSession(), isNotNull);
  });
  test('非青果不透明学期和快照原样往返，不支持能力不调用协议', () async {
    expect((await gateway.restoreSession()).ok, true);
    expect(adapter.snapshot, '{"opaque":"state"}');
    adapter.capabilities.remove(EduCapability.profile);
    expect((await gateway.syncTerms()).data!.single.key, _term.key);
    expect(adapter.profiles, 0);
    adapter.capabilities.remove(EduCapability.schedule);
    expect((await gateway.syncSchedule(_term)).error!.code, 'ADAPTER_UNSUPPORTED');
    expect(adapter.scheduleCalls, 0);
  });
  test('非青果未知空课表保留本地，多教学班全部保留，明确空可同步', () async {
    expect((await gateway.syncSchedule(_term)).ok, true);
    final head = await db.headRevisionId(_term);
    adapter.schedule = const EduSchedule(courses: [], empty: false);
    expect((await gateway.syncSchedule(_term)).error!.code, 'UPSTREAM_FORMAT');
    expect(await db.headRevisionId(_term), head);
    expect((await gateway.readSchedule(ScheduleScope.term(_term))).data!.courses.map((c) => c.sectionId), ['A','B']);
    adapter.schedule = const EduSchedule(courses: [], empty: true);
    expect((await gateway.syncSchedule(_term)).data!.empty, true);
  });
  test('非青果成绩抬头与显式空均校验，合计仅取教务提供', () async {
    expect((await gateway.syncGrades(_term)).data!.summary, isNull);
    final payload = await db.gradesPayload(_term.xn, _term.xq);
    for (final page in [const EduGradePage(courses: [_grade], empty: false, loginId: 'B', termLabel: '合成学期'), const EduGradePage(courses: [_grade], empty: false, loginId: 'A', termLabel: '错误学期'), const EduGradePage(courses: [], empty: false, loginId: 'A', termLabel: '合成学期')]) {
      adapter.grades = EduGrades(effective: page);
      expect((await gateway.syncGrades(_term)).error!.code, 'GRADE_DATA_INVALID');
      expect(await db.gradesPayload(_term.xn, _term.xq), payload);
    }
    adapter.grades = const EduGrades(effective: EduGradePage(courses: [_grade], empty: false, loginId: 'A', termLabel: '合成学期', summaries: [GradeSummary(earnedCredit: 'school total', gpa: null, averageScore: null, weightedAverage: null)]));
    expect((await gateway.syncGrades(_term)).data!.summary!.earnedCredit, 'school total');
  });
  test('无抬头空成绩双份加身份复核，已有非空永不自动清空', () async {
    await gateway.syncGrades(_term);
    final payload = await db.gradesPayload(_term.xn,_term.xq);
    adapter.grades = const EduGrades(effective: EduGradePage(courses: [], empty: true), original: EduGradePage(courses: [], empty: true));
    expect((await gateway.syncGrades(_term)).error!.code,'GRADE_DATA_INVALID');
    expect(adapter.profiles,1);
    expect(await db.gradesPayload(_term.xn,_term.xq),payload);
  });
  test('作息来源只引用原始缓存，非法空不覆盖；成绩同步与其他网络互斥', () async {
    await gateway.syncBells(_term);
    const second = TermRef(xn: 'second',xq:'');
    await gateway.useBellsSource(second,_term);
    adapter.bells = const EduBells(periods:[],empty:false);
    expect((await gateway.syncBells(_term)).error!.code,'UPSTREAM_FORMAT');
    expect((await gateway.readBells(second)).data!.periods.single.start,'08:00');
    final gate = Completer<EduGrades>(); adapter.gradePending=gate.future;
    final pending = gateway.syncGrades(_term);
    await Future<void>.delayed(Duration.zero);
    expect((await gateway.syncSchedule(_term)).error!.code,'SYNC_BUSY');
    gate.complete(adapter.grades);await pending;
  });
  test('所有适配错误映射，限流不丢本机会话，会话失效才清空', () async {
    final expected = ['PASSWORD_WRONG','ACCOUNT_LOCKED','CAPTCHA_REQUIRED','CAPTCHA_REQUIRED','SESSION_EXPIRED','RATE_LIMITED','UPSTREAM_FORMAT','SERVER_UNAVAILABLE','ADAPTER_UNSUPPORTED','ADAPTER_UNAVAILABLE','ADAPTER_FAILED','PASSWORD_WRONG_COUNT','SMS_REQUIRED','ACCOUNT_STATE','LOGIN_FAILED','UPSTREAM_HTTP','NETWORK_TIMEOUT','NETWORK_FAILED','ADAPTER_CONSENT_REQUIRED','PASSWORD_CHANGE_REQUIRED','PASSWORD_POLICY_INVALID'];
    expect(EduFailure.values.map(eduGatewayCode).toList(),expected);
    adapter.failure=EduFailure.rateLimited;
    expect((await gateway.syncSchedule(_term)).error!.code,'RATE_LIMITED');expect(await db.readSession(),isNotNull);
    adapter.failure=EduFailure.sessionExpired;
    expect((await gateway.syncSchedule(_term)).error!.code,'SESSION_EXPIRED');expect(await db.readSession(),isNull);
  });
  test('缺失适配可恢复本地账号，联网报不可用，不改活动账号', () async {
    final directory=await Directory.systemTemp.createTemp('edu-missing-');
    final store=await AccountStore.open(directory:directory.path);
    const identity=AccountIdentity(source:'https://school.example',loginId:'A');
    await store.activate(identity,binding:const AccountAdapterBinding(schoolId:'missing',adapterId:'missing',adapterVersion:'1'));
    final local=await store.openAccount(identity);
    await local.writeSession(const SavedSession(loginId:'A',displayName:'',className:'',cookieJson:'{"unavailable":"opaque"}',savedAt:'2026-12-02T00:00:00Z'));await local.close();
    final account=AccountGateway(store:store,adapters:const EduAdapters());
    expect((await account.restoreSession()).ok,true);
    expect((await account.syncSchedule(_term)).error!.code,'ADAPTER_UNAVAILABLE');
    expect(account.activeIdentity!.loginId,'A');
    expect((await account.listTerms()).ok,true);
    await account.close();await directory.delete(recursive:true);
  });
}

class _Adapter implements EduAdapter {
  @override SchoolProfile get school=>_school;
  @override String get version=>'1';
  @override final capabilities=EduCapability.values.toSet();
  bool badSnapshot=false;
  String snapshot='{}'; int profiles=0,scheduleCalls=0; EduFailure? failure;
  EduSchedule schedule=EduSchedule(courses:_courses,empty:false);
  EduGrades grades=const EduGrades(effective:EduGradePage(courses:[_grade],empty:false,loginId:'A',termLabel:'合成学期'));
  Future<EduGrades>? gradePending;
  EduBells bells=const EduBells(periods:[_bell],empty:false);
  @override bool get canRefreshCaptcha=>false;
  @override void cancelRequests(){}
  @override void clearSession(){snapshot='{}';}
  @override void dispose(){}
  @override String exportSession()=>snapshot;
  @override void restoreSession(String value){if(badSnapshot)throw const FormatException('synthetic snapshot');snapshot=value;}
  @override EduTerm term(TermRef stored)=>EduTerm(id:'opaque:${stored.xn}',name:stored.label,storage:stored);
  @override bool matchesGradeTerm(String label,EduTerm requested)=>label==requested.name;
  @override Future<EduLogin> login(String account,String password,{String captcha=''})async=>EduLogin(loginId:account,terms:[term(_term)],current:term(_term));
  @override Future<CaptchaView> refreshCaptcha()async=>throw const EduAdapterException(EduFailure.unsupported,'unsupported');
  @override Future<EduProfile> fetchProfile()async{profiles++;return EduProfile(loginId:'A',current:term(_term));}
  @override Future<EduTerms> listTerms()async=>EduTerms(terms:[term(_term)],current:term(_term));
  @override Future<EduSchedule> fetchSchedule(EduTerm term)async{scheduleCalls++;if(failure!=null)throw EduAdapterException(failure!,'synthetic');return schedule;}
  @override Future<EduGrades> fetchGrades(EduTerm term)=>gradePending??Future.value(grades);
  @override Future<EduBells> fetchBells(EduTerm term)async=>bells;
}
