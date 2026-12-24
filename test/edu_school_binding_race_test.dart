import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import 'package:superxd/application/edu_schools.dart';
import 'package:superxd/domain/account.dart';
import 'package:superxd/domain/edu_adapter.dart';
import 'package:superxd/domain/school_profile.dart';
import 'package:superxd/edu/builtin_schools.dart';
import 'package:superxd/edu/edu_adapters.dart';
import 'package:superxd/gateway/account_gateway.dart';
import 'package:superxd/local/account_store.dart';
import 'package:superxd/local/app_database.dart';
import 'package:superxd/local/credential_store.dart';

class _Memory implements EduSchoolMemory {
  EduSchoolMemoryState state = const EduSchoolMemoryState();
  Completer<void>? entered, unblock;
  bool fail = false;
  @override
  Future<EduSchoolMemoryState> load() async => state;
  @override
  Future<void> save(EduSchoolMemoryState value) async {
    entered?.complete();
    await unblock?.future;
    if (fail) throw const FileSystemException('synthetic write failure');
    state = value;
  }
}

// 暂停在写绑定之前，仍用真实索引库和账号库；没有替换存储行为。
class _Store implements AccountStore {
  _Store(this.inner);
  final AccountStore inner;
  Completer<void>? entered, unblock;
  @override
  Future<AppDatabase> openAccount(AccountIdentity identity) async {
    entered?.complete();
    await unblock?.future;
    return inner.openAccount(identity);
  }

  @override
  String keyOf(AccountIdentity identity) => inner.keyOf(identity);
  @override
  Future<AccountIdentity?> currentIdentity() => inner.currentIdentity();
  @override
  Future<String> displayNameOf(AccountIdentity identity) =>
      inner.displayNameOf(identity);
  @override
  Future<AccountAdapterBinding?> bindingOf(AccountIdentity identity) =>
      inner.bindingOf(identity);
  @override
  Future<void> activate(
    AccountIdentity identity, {
    String displayName = '',
    AccountAdapterBinding? binding,
  }) => inner.activate(identity, displayName: displayName, binding: binding);
  @override
  Future<void> saveBinding(
    AccountIdentity identity,
    AccountAdapterBinding? binding,
  ) => inner.saveBinding(identity, binding);
  @override
  Future<void> clearCurrent() => inner.clearCurrent();
  @override
  Future<void> close() => inner.close();
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _Credentials implements CredentialStore {
  int writes = 0;
  @override
  Future<RememberedCredential?> read(String key) async => null;
  @override
  Future<void> write(String key, RememberedCredential value) async {
    writes++;
  }

  @override
  Future<void> delete(String key) async {}
}

class _Adapter implements EduAdapter {
  _Adapter(this.school, this.authenticated, this.network);
  @override
  final SchoolProfile school;
  final Completer<void> authenticated;
  final Future<void> network;
  @override
  String get version => '1';
  @override
  Set<EduCapability> get capabilities => {EduCapability.password};
  @override
  void cancelRequests() {}
  @override
  void clearSession() {}
  @override
  void dispose() {}
  @override
  String exportSession() => '{}';
  @override
  Future<EduLogin> login(
    String account,
    String password, {
    String captcha = '',
  }) async {
    authenticated.complete();
    await network;
    return EduLogin(loginId: account);
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  setUpAll(() {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
  });
  late Directory directory;
  late AccountStore store;
  late _Store gatedStore;
  late _Memory memory;
  late EduSchools schools;
  late SchoolProfile school;
  late AccountGateway gateway;
  late Completer<void> authenticated, network;
  late _Credentials credentials;
  setUp(() async {
    directory = await Directory.systemTemp.createTemp('school-binding-race-');
    store = await AccountStore.open(directory: directory.path);
    gatedStore = _Store(store);
    memory = _Memory();
    schools = EduSchools(
      memory: memory,
      builtins: const [builtinKingoSchool],
      bindingCount: store.bindingCountForSchool,
    );
    await schools.load();
    school = (await schools.addCustom(
      'builtin.kingo',
      '合成学校',
      'https://school.example',
    )).entry!.profile;
    authenticated = Completer<void>();
    network = Completer<void>();
    credentials = _Credentials();
    gateway = AccountGateway(
      store: gatedStore,
      credentials: credentials,
      schoolBindingGuard: schools.withSchoolBinding,
      adaptersFactory: () => EduAdapters(
        schools: schools.profiles,
        factories: {
          'builtin.kingo': (profile) =>
              _Adapter(profile, authenticated, network.future),
        },
      ),
    );
  });
  tearDown(() async {
    await gateway.close();
    schools.dispose();
    await directory.delete(recursive: true);
  });

  test('先删：登录网络已开始，删除完成后拒绝旧结果，不写索引/账号库/凭据', () async {
    final login = gateway.loginRemembered(
      'synthetic',
      'password',
      schoolId: school.id,
      remember: true,
    );
    await authenticated.future;
    memory.entered = Completer<void>();
    memory.unblock = Completer<void>();
    final deleting = schools.removeCustom(school.id);
    await memory.entered!.future;
    var completed = false;
    final settled = login.then((value) {
      completed = true;
      return value;
    });
    network.complete();
    await Future<void>.delayed(const Duration(milliseconds: 40));
    final completedBeforeDelete = completed;
    memory.unblock!.complete();
    expect((await deleting).removed, true);
    final result = await settled;
    expect(completedBeforeDelete, false, reason: '登录落库等删除释放学校锁');
    expect(result.error?.code, 'ADAPTER_UNAVAILABLE');
    expect(result.error?.message, '学校已变更或不可用，请重新选择');
    expect(await store.currentIdentity(), isNull);
    expect(await store.bindingCountForSchool(school.id), 0);
    expect(credentials.writes, 0);
    expect(gateway.generation, 0);
    final accounts = Directory('${directory.path}/accounts');
    expect(
      await accounts.exists() ? await accounts.list().toList() : <FileSystemEntity>[],
      isEmpty,
    );
  });

  test('登录途中学校改址，旧地址的结果不写入新账号、索引或凭据', () async {
    final login = gateway.loginRemembered(
      'synthetic',
      'password',
      schoolId: school.id,
      remember: true,
    );
    await authenticated.future;
    final updated = await schools.updateCustomAddress(
      school.id,
      'https://new.example',
    );
    network.complete();
    expect(updated.ok, isTrue);
    expect((await login).error?.code, 'ADAPTER_UNAVAILABLE');
    expect(await store.currentIdentity(), isNull);
    expect(await store.bindingCountForSchool(school.id), 0);
    expect(await store.bindingCountForSchool(updated.entry!.profile.id), 0);
    expect(credentials.writes, 0);
  });

  test('先绑：在账号库打开处暂停，删除必须等绑定提交后再检查占用', () async {
    gatedStore.entered = Completer<void>();
    gatedStore.unblock = Completer<void>();
    final login = gateway.loginRemembered(
      'synthetic',
      'password',
      schoolId: school.id,
      remember: true,
    );
    await authenticated.future;
    network.complete();
    await gatedStore.entered!.future;
    var completed = false;
    final deleting = schools.removeCustom(school.id).then((value) {
      completed = true;
      return value;
    });
    await Future<void>.delayed(const Duration(milliseconds: 40));
    final completedBeforeBind = completed;
    gatedStore.unblock!.complete();
    expect((await login).ok, true);
    final result = await deleting;
    expect(completedBeforeBind, false, reason: '占用检查不能越过尚未写绑定的登录');
    expect(result.removed, false);
    expect(result.accountsUsing, 1);
    expect(result.error, '有1个账号在用，不能删除');
    expect(schools.byId(school.id), isNotNull);
    expect(gateway.activeAdapterBinding?.schoolId, school.id);
    expect(await store.bindingCountForSchool(school.id), 1);
  });

  test('删除写盘失败后旧学校仍可绑定；锁不会因失败留住', () async {
    final login = gateway.login('synthetic', 'password', schoolId: school.id);
    await authenticated.future;
    memory.entered = Completer<void>();
    memory.unblock = Completer<void>();
    memory.fail = true;
    final deleting = schools.removeCustom(school.id);
    await memory.entered!.future;
    network.complete();
    memory.unblock!.complete();
    expect((await deleting).removed, false);
    expect((await login).ok, true);
    expect(await store.bindingCountForSchool(school.id), 1);
  });

  test('持锁写绑定前取消，回滚后等待的删除可以完成', () async {
    gatedStore.entered = Completer<void>(); gatedStore.unblock = Completer<void>();
    final login = gateway.loginRemembered('synthetic', 'password', schoolId: school.id, remember: true);
    await authenticated.future; network.complete(); await gatedStore.entered!.future;
    final deleting = schools.removeCustom(school.id);
    await gateway.cancelLogin(); gatedStore.unblock!.complete();
    expect((await login).error?.code, 'ACCOUNT_CHANGED');
    expect((await deleting).removed, true);
    expect(await store.bindingCountForSchool(school.id), 0);
    expect(await store.currentIdentity(), isNull);
    expect(credentials.writes, 0);
  });

  test('等待删除期间取消登录，晚回结果不得发布或保存', () async {
    final login = gateway.login('synthetic', 'password', schoolId: school.id);
    await authenticated.future;
    memory.entered = Completer<void>();
    memory.unblock = Completer<void>();
    final deleting = schools.removeCustom(school.id);
    await memory.entered!.future;
    network.complete();
    await gateway.cancelLogin();
    memory.unblock!.complete();
    await deleting;
    expect((await login).error?.code, 'ACCOUNT_CHANGED');
    expect(await store.currentIdentity(), isNull);
  });
}
