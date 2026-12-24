import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import 'package:superxd/app_services.dart';
import 'package:superxd/app_background_sync.dart';
import 'package:superxd/application/edu_schools.dart';
import 'package:superxd/domain/auto_sync.dart';
import 'package:superxd/domain/campus_gateway.dart';
import 'package:superxd/domain/edu_adapter.dart';
import 'package:superxd/domain/school_profile.dart';
import 'package:superxd/domain/schedule_store.dart';
import 'package:superxd/edu/edu_adapters.dart';
import 'package:superxd/edu/builtin_schools.dart';
import 'package:superxd/gateway/account_gateway.dart';
import 'package:superxd/gateway/account_access.dart';
import 'package:superxd/local/account_store.dart';
import 'package:superxd/local/credential_store.dart';

const _term = TermRef(xn: '2026', xq: '0', label: '合成学期');

void main() {
  setUpAll(() {
    TestWidgetsFlutterBinding.ensureInitialized();
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
  });
  late Directory directory;
  late AccountStore store;
  late EduSchools schools;
  late AccountGateway gateway;
  final made = <SchoolProfile>[];
  final logins = <String>[];
  final queried = <String>[];
  var expired = false;
  _FakeAdapter adapter(SchoolProfile school) {
    made.add(school);
    return _FakeAdapter(
      school,
      onLogin: () => logins.add(school.origin),
      onQuery: () {
        queried.add(school.origin);
        if (expired) {
          expired = false;
          throw const EduAdapterException(
            EduFailure.sessionExpired,
            'synthetic expired',
          );
        }
      },
    );
  }

  setUp(() async {
    directory = await Directory.systemTemp.createTemp('school-accounts-');
    made.clear();
    logins.clear();
    queried.clear();
    expired = false;
    store = await AccountStore.open(directory: '${directory.path}/databases');
    schools = await openEduSchools(directory, store, appBuild: 51);
    gateway = AccountGateway(
      schoolBindingGuard: schools.withSchoolBinding,
      store: store,
      credentials: _Credentials(),
      adaptersFactory: () => EduAdapters(
        schools: schools.profiles,
        factories: {'builtin.kingo': adapter},
      ),
    );
  });
  tearDown(() async {
    await gateway.close();
    schools.dispose();
    await directory.delete(recursive: true);
  });

  test('通过AccountAccess选择学校，绑定与来源正确，同学号的两份课表和库互不可见', () async {
    final first = (await schools.addCustom(
      'builtin.kingo',
      '合成甲',
      'https://first.example',
    )).entry!.profile;
    final second = (await schools.addCustom(
      'builtin.kingo',
      '合成乙',
      'https://second.example',
    )).entry!.profile;
    final AccountAccess access = gateway;
    expect(
      (await access.loginRemembered(
        'same',
        'synthetic',
        remember: true,
        schoolId: first.id,
      )).ok,
      true,
    );
    expect(access.activeAdapterBinding!.schoolId, first.id);
    expect(access.activeSchool!.name, '合成甲');
    expect(access.activeIdentity!.source, first.origin);
    final keyA = store.keyOf(access.activeIdentity!);
    expect(
      (await gateway.syncSchedule(_term)).data!.courses.single.courseName,
      '合成甲',
    );
    expect(
      (await access.login('same', 'synthetic', schoolId: second.id)).ok,
      true,
    );
    final keyB = store.keyOf(access.activeIdentity!);
    expect(keyA, isNot(keyB));
    expect(
      (await gateway.readSchedule(const ScheduleScope.term(_term)))
          .data!
          .courses,
      isEmpty,
    );
    expect(
      (await gateway.syncSchedule(_term)).data!.courses.single.courseName,
      '合成乙',
    );
    expect(
      (await access.login('same', 'synthetic', schoolId: first.id)).ok,
      true,
    );
    expect(
      (await gateway.readSchedule(const ScheduleScope.term(_term)))
          .data!
          .courses
          .single
          .courseName,
      '合成甲',
    );
    expect(
      File('${directory.path}/databases/accounts/$keyA.db').existsSync(),
      true,
    );
    expect(
      File('${directory.path}/databases/accounts/$keyB.db').existsSync(),
      true,
    );
    final blocked = await schools.removeCustom(first.id);
    expect(blocked.accountsUsing, 1);
    expect(blocked.removed, false);
    await gateway.logout();
    expect(
      (await schools.removeCustom(first.id)).accountsUsing,
      1,
      reason: '退出仍保留账号索引绑定',
    );
    expect((await access.login('legacy', 'synthetic')).ok, true);
    expect(access.activeSchool!.id, builtinKingoSchool.id);
  });

  test('在用学校改址后重启仍能读旧课表，新来源须重新登录并使用独立账号库', () async {
    final old = (await schools.addCustom(
      'builtin.kingo',
      '合成学校',
      'https://old.example',
    )).entry!.profile;
    await schools.rememberLoginSchool(old.id);
    expect(
      (await gateway.loginRemembered(
        'same',
        'synthetic',
        remember: true,
        schoolId: old.id,
      )).ok,
      isTrue,
    );
    await gateway.syncSchedule(_term);
    final key = store.keyOf(gateway.activeIdentity!);
    final credentials = gateway.credentials!;
    expect(await credentials.read(key), isNotNull);
    final updated = (await schools.updateCustomAddress(
      old.id,
      'https://new.example',
    )).entry!.profile;
    expect(gateway.activeIdentity!.source, old.origin);
    expect(await store.bindingCountForSchool(old.id), 1);
    expect(await store.bindingCountForSchool(updated.id), 0);
    await gateway.close();
    schools.dispose();
    store = await AccountStore.open(directory: '${directory.path}/databases');
    schools = await openEduSchools(directory, store, appBuild: 51);
    gateway = AccountGateway(
      schoolBindingGuard: schools.withSchoolBinding,
      store: store,
      credentials: credentials,
      adaptersFactory: () => EduAdapters(
        schools: schools.profiles,
        factories: {'builtin.kingo': adapter},
      ),
    );
    expect(schools.loginSchool.profile.id, updated.id);
    expect((await gateway.restoreSession()).ok, isTrue);
    expect(gateway.activeIdentity!.source, old.origin);
    const scope = ScheduleScope.term(_term);
    expect(
      (await gateway.readSchedule(scope)).data!.courses.single.courseName,
      old.name,
    );
    expect((await gateway.syncSchedule(_term)).error?.code, 'ADAPTER_UNAVAILABLE');
    expect(logins, [old.origin]);
    expect(queried, [old.origin]);
    final login = await gateway.login('same', 'fresh', schoolId: updated.id);
    expect(login.ok, isTrue);
    expect(logins, [old.origin, updated.origin]);
    expect(gateway.activeIdentity!.source, updated.origin);
    final newKey = store.keyOf(gateway.activeIdentity!);
    expect(newKey, isNot(key));
    expect(await credentials.read(newKey), isNull);
    expect(await credentials.read(key), isNotNull);
    expect((await gateway.readSchedule(scope)).data!.courses, isEmpty);
    expect(await store.bindingCountForSchool(old.id), 1);
    expect(await store.bindingCountForSchool(updated.id), 1);
  });

  test('验证码续提交仍使用发起时的学校，上次选择不改正在认证的适配', () async {
    final first = (await schools.addCustom('builtin.kingo', '验证码甲', 'https://captcha-a.example')).entry!.profile;
    final second = (await schools.addCustom('builtin.kingo', '验证码乙', 'https://captcha-b.example')).entry!.profile;
    expect((await gateway.loginRemembered('same', 'captcha', remember: true, schoolId: first.id)).needsInput, 'captcha');
    await schools.rememberLoginSchool(second.id);
    expect((await gateway.submitLoginCaptcha('accepted')).ok, true);
    expect(gateway.activeAdapterBinding!.schoolId, first.id);
    expect(logins, [first.origin, first.origin]);
    expect(schools.loginSchool.profile.id, second.id);
  });

  test('v2索引补学校索引，统计包含非活动账号且查询走索引', () async {
    await gateway.close();
    final filename = '${directory.path}/databases/account_index.db';
    final old = await openDatabase(filename, singleInstance: false);
    await old.execute('DROP INDEX account_school_binding');
    await old.setVersion(2);
    await old.close();
    store = await AccountStore.open(directory: '${directory.path}/databases');
    gateway = AccountGateway(store: store);
    final raw = await openReadOnlyDatabase(filename, singleInstance: false);
    final plan = await raw.rawQuery('EXPLAIN QUERY PLAN SELECT COUNT(*) FROM account WHERE school_id = ?', ['synthetic']);
    expect(plan.map((row) => row['detail']).join(), contains('account_school_binding'));
    await raw.close();
    expect(await store.bindingCountForSchool('synthetic'), 0);
  });

  test('重启先读学校文件再同步造适配；自动重登仍是同一学校且只重放一次', () async {
    final custom = (await schools.addCustom(
      'builtin.kingo',
      '合成',
      'https://custom.example/base',
    )).entry!.profile;
    expect(
      (await gateway.loginRemembered(
        'same',
        'synthetic',
        remember: true,
        schoolId: custom.id,
      )).ok,
      true,
    );
    expired = true;
    expect((await gateway.syncSchedule(_term)).ok, true);
    expect(logins, [custom.origin, custom.origin]);
    expect(queried, [custom.origin, custom.origin]);
    await gateway.close();
    schools.dispose();
    store = await AccountStore.open(directory: '${directory.path}/databases');
    schools = await openEduSchools(directory, store, appBuild: 51);
    gateway = AccountGateway(
      schoolBindingGuard: schools.withSchoolBinding,
      store: store,
      adaptersFactory: () => EduAdapters(
        schools: schools.profiles,
        factories: {'builtin.kingo': adapter},
      ),
    );
    final before = logins.length;
    expect((await gateway.restoreSession()).ok, true);
    expect(logins.length, before);
    expect(made.last.id, custom.id);
    expect(made.last.origin, custom.origin);
    expect(gateway.activeSchool!.name, '合成');
    expect(
      (await gateway.readSchedule(const ScheduleScope.term(_term)))
          .data!
          .courses
          .single
          .courseName,
      '合成',
    );
  });

  test('后台入口使用前台同一加载函数，按自填绑定同步并记录结果', () async {
    final custom = (await schools.addCustom(
      'builtin.kingo',
      '后台合成',
      'https://background.example',
    )).entry!.profile;
    await gateway.login('same', 'synthetic', schoolId: custom.id);
    await gateway.saveAutoSyncSetting(
      const AutoSyncSetting(
        enabled: true,
        years: {'2026'},
        contents: {SyncContent.schedule},
      ),
    );
    await File('${directory.path}/legal_notice.json')
        .writeAsString('{"agreedRevision":18,"seenRevision":18}');
    await gateway.close();
    await headlessAutoSync(
      DateTime.now().add(const Duration(seconds: 20)),
      support: directory,
      openGateway: () async {
        final backgroundStore = await AccountStore.open(
          directory: '${directory.path}/databases',
        );
        final backgroundSchools = await openEduSchools(
          directory,
          backgroundStore,
          appBuild: 51,
        );
        return AccountGateway(
          schoolBindingGuard: backgroundSchools.withSchoolBinding,
          store: backgroundStore,
          adaptersFactory: () => EduAdapters(
            schools: backgroundSchools.profiles,
            factories: {'builtin.kingo': adapter},
          ),
        );
      },
    );
    store = await AccountStore.open(directory: '${directory.path}/databases');
    gateway = AccountGateway(
      schoolBindingGuard: schools.withSchoolBinding,
      store: store,
      adaptersFactory: () => EduAdapters(
        schools: schools.profiles,
        factories: {'builtin.kingo': adapter},
      ),
    );
    expect((await gateway.restoreLocalSession()).ok, true);
    expect(
      (await gateway.readSchedule(const ScheduleScope.term(_term)))
          .data!
          .courses
          .single
          .courseName,
      '后台合成',
    );
    expect((await gateway.readAutoSync()).data!.status.state, AutoSyncState.ok);
    expect(queried.last, custom.origin);
  });

  test('文件中的学校被删后仍读本机，联网报ADAPTER_UNAVAILABLE且不会回默认学校', () async {
    final custom = (await schools.addCustom(
      'builtin.kingo',
      '留存',
      'https://removed.example',
    )).entry!.profile;
    await gateway.login('same', 'synthetic', schoolId: custom.id);
    await gateway.syncSchedule(_term);
    await gateway.close();
    schools.dispose();
    await File('${directory.path}/edu_schools.json')
        .writeAsString('{"version":1,"custom":[]}');
    store = await AccountStore.open(directory: '${directory.path}/databases');
    schools = await openEduSchools(directory, store, appBuild: 51);
    gateway = AccountGateway(
      schoolBindingGuard: schools.withSchoolBinding,
      store: store,
      adaptersFactory: () => EduAdapters(
        schools: schools.profiles,
        factories: {'builtin.kingo': adapter},
      ),
    );
    final madeBefore = made.length;
    expect((await gateway.restoreSession()).ok, true);
    expect(made.length, madeBefore);
    expect(gateway.activeAdapterBinding!.schoolId, custom.id);
    expect(
      (await gateway.readSchedule(const ScheduleScope.term(_term)))
          .data!
          .courses
          .single
          .courseName,
      '留存',
    );
    expect(
      (await gateway.syncSchedule(_term)).error!.code,
      'ADAPTER_UNAVAILABLE',
    );
    expect(gateway.activeIdentity!.source, custom.origin);
    final generation = gateway.generation;
    expect(
      (await gateway.login(
        'same',
        'synthetic',
        schoolId: 'missing',
      )).error!.code,
      'ADAPTER_UNAVAILABLE',
    );
    expect(gateway.generation, generation);
  });
}

class _Credentials implements CredentialStore {
  final _values = <String, RememberedCredential>{};
  @override
  Future<RememberedCredential?> read(String key) async => _values[key];
  @override
  Future<void> write(String key, RememberedCredential value) async {
    _values[key] = value;
  }

  @override
  Future<void> delete(String key) async {
    _values.remove(key);
  }
}

class _FakeAdapter implements EduAdapter {
  _FakeAdapter(this.school, {required this.onLogin, required this.onQuery});
  final void Function() onLogin, onQuery;
  @override
  final SchoolProfile school;
  @override
  String get version => '1';
  @override
  Set<EduCapability> get capabilities => EduCapability.values.toSet();
  String account = '';
  @override
  bool get canRefreshCaptcha => false;
  @override
  String exportSession() => jsonEncode({'account': account});
  @override
  void restoreSession(String snapshot) {
    account = (jsonDecode(snapshot) as Map)['account'] as String? ?? '';
  }

  @override
  void clearSession() {
    account = '';
  }

  @override
  void cancelRequests() {}
  @override
  void dispose() {}
  @override
  EduTerm term(TermRef stored) =>
      EduTerm(id: stored.key, name: stored.label, storage: stored);
  @override
  bool matchesGradeTerm(String label, EduTerm requested) =>
      label == requested.name;
  @override
  Future<EduLogin> login(
    String account,
    String password, {
    String captcha = '',
  }) async {
    onLogin();
    this.account = account;
    if (password == 'captcha' && captcha.isEmpty) return const EduLogin(captcha: CaptchaView(prompt: '合成验证码', hint: '', contentType: 'image/png', imageBase64: ''));
    return EduLogin(
      loginId: account,
      terms: [term(_term)],
      current: term(_term),
    );
  }

  @override
  Future<CaptchaView> refreshCaptcha() async =>
      throw const EduAdapterException(EduFailure.unsupported, '不支持');
  @override
  Future<EduProfile> fetchProfile() async =>
      EduProfile(loginId: account, current: term(_term));
  @override
  Future<EduTerms> listTerms() async =>
      EduTerms(terms: [term(_term)], current: term(_term));
  @override
  Future<EduSchedule> fetchSchedule(EduTerm term) async {
    onQuery();
    return EduSchedule(
      courses: [
        CourseRecord(
          courseCode: 'synthetic',
          courseName: school.name,
          sectionId: 'S',
          credit: 1,
          teacherName: '',
          meetings: [],
        ),
      ],
      empty: false,
    );
  }

  @override
  Future<EduGrades> fetchGrades(EduTerm term) async =>
      const EduGrades(effective: EduGradePage(courses: [], empty: true));
  @override
  Future<EduBells> fetchBells(EduTerm term) async =>
      const EduBells(periods: [], empty: true);
}
