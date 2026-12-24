import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import 'package:superxd/application/edu_schools.dart';
import 'package:superxd/domain/account.dart';
import 'package:superxd/domain/campus_log.dart';
import 'package:superxd/domain/school_profile.dart';
import 'package:superxd/edu/builtin_schools.dart';
import 'package:superxd/edu/edu_adapters.dart';
import 'package:superxd/edu/kingo_adapter.dart';
import 'package:superxd/local/account_store.dart';
import 'package:superxd/local/edu_school_memory.dart';

class MemorySchools implements EduSchoolMemory {
  EduSchoolMemoryState state = const EduSchoolMemoryState();
  int loads = 0, writes = 0;
  bool fail = false;
  Completer<void>? saving;
  @override
  Future<EduSchoolMemoryState> load() async {
    loads++;
    return state;
  }

  @override
  Future<void> save(EduSchoolMemoryState value) async {
    writes++;
    await saving?.future;
    if (fail) throw const FileSystemException('synthetic storage failure');
    state = value;
  }
}

void main() {
  setUpAll(() {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
  });
  late MemorySchools memory;
  late EduSchools schools;
  var count = 0;
  setUp(() async {
    memory = MemorySchools();
    count = 0;
    schools = EduSchools(
      memory: memory,
      builtins: [
        SchoolProfile(
          id: builtinKingoSchool.id,
          name: builtinKingoSchool.name,
          aliases: const ['SYNTHETIC ALIAS'],
          adapterId: builtinKingoSchool.adapterId,
          origin: builtinKingoSchool.origin,
        ),
      ],
      bindingCount: (_) async => count,
    );
    await schools.load();
  });
  tearDown(() => schools.dispose());

  test('加载一次；内置在前、自填按名字及固定id排序；名称简称主机搜索', () async {
    var notifications = 0;
    schools.changes.addListener(() => notifications++);
    await Future.wait([schools.load(), schools.load()]);
    expect(memory.loads, 1);
    final beta = (await schools.addCustom(
      'builtin.kingo',
      'Beta',
      'https://beta.example:8443/base/',
    )).entry!;
    await schools.addCustom('builtin.kingo', 'Alpha', 'https://alpha.example');
    expect(schools.schools.map((entry) => entry.profile.name), [
      builtinKingoSchool.name,
      'Alpha',
      'Beta',
    ]);
    expect(schools.search('  ALPHA ').single.profile.name, 'Alpha');
    expect(
      schools.search('synthetic alias').single.source,
      SchoolSource.builtin,
    );
    expect(
      schools.search('BETA.EXAMPLE:8443').single.addressHostPort,
      'beta.example:8443',
    );
    expect(schools.search('').length, 3);
    expect(schools.search('https://'), isEmpty);
    expect(notifications, 2);
    final order = schools.profiles.map((p) => p.id).toList();
    expect(await schools.rememberLoginSchool(beta.profile.id), isNull);
    expect(schools.loginSchool.profile.id, beta.profile.id);
    expect(schools.profiles.map((p) => p.id), order);
    expect(await schools.rememberLoginSchool(beta.profile.id), isNull);
    expect(notifications, 3);
    final reopened = EduSchools(
      memory: memory,
      builtins: const [builtinKingoSchool],
      bindingCount: (_) async => 0,
    );
    await reopened.load();
    expect(reopened.loginSchool.profile.id, beta.profile.id);
    reopened.dispose();
  });

  test('地址与AccountStore身份键使用同一规范；协议、端口与base path仍区分身份', () async {
    final directory = await Directory.systemTemp.createTemp('school-key-');
    final store = await AccountStore.open(directory: directory.path);
    try {
      final source = schools
          .check(
            'builtin.kingo',
            ' 合成 ',
            ' HTTPS://CAMPUS.EXAMPLE:443/base/./ ',
          )
          .normalized!;
      expect(source.origin, 'https://campus.example/base');
      expect(source.name, '合成');
      expect(
        store.keyOf(AccountIdentity(source: source.origin, loginId: 'A')),
        store.keyOf(
          const AccountIdentity(
            source: ' HTTPS://CAMPUS.EXAMPLE:443/base/./ ',
            loginId: 'A',
          ),
        ),
      );
      final result = await schools.addCustom(
        'builtin.kingo',
        '重名',
        source.origin,
      );
      expect(result.ok, isTrue);
      expect(
        schools
            .check(
              'builtin.kingo',
              '另一个名字',
              'https://campus.example:443/base///',
            )
            .errors['address'],
        '这所学校已经在列表里',
      );
      expect(
        schools.check('builtin.kingo', '重名', 'http://campus.example/base').ok,
        isTrue,
      );
      expect(
        schools
            .check('builtin.kingo', '重名', 'https://campus.example:8443/base')
            .ok,
        isTrue,
      );
      expect(
        schools.check('builtin.kingo', '重名', 'https://campus.example/other').ok,
        isTrue,
      );
      expect(
        schools
            .check('builtin.kingo', '默认重复', '$builtinKingoOrigin/')
            .errors['address'],
        '这所学校已经在列表里',
      );
      final ipv6 = (await schools.addCustom(
        'builtin.kingo',
        'IPv6',
        'https://[2001:db8::1]:8443/base',
      )).entry!;
      expect(ipv6.addressHostPort, '[2001:db8::1]:8443');
    } finally {
      await store.close();
      await directory.delete(recursive: true);
    }
  });

  test('逐字段校验：坏地址、不支持的系统、名称空白与字数', () {
    for (final address in [
      '',
      'example.edu',
      '//example.edu',
      'https://',
      'ftp://example.edu',
      'file:///tmp/a',
      'https://u:p@example.edu',
      'https://@example.edu',
      'https://example.edu?',
      'https://example.edu#',
      'https://a b.example',
      'https://example.edu:99999',
      r'https://example.edu\path',
      'https://example.edu/${'x' * schoolAddressLimit}',
    ]) {
      expect(
        schools.check('builtin.kingo', '合成', address).errors['address'],
        isNotNull,
        reason: address,
      );
    }
    expect(
      schools.check('unknown', ' ', 'https://school.example').errors.keys,
      containsAll(['adapterId', 'name']),
    );
    expect(
      schools.check('builtin.kingo', '甲' * 40, 'https://school.example').ok,
      true,
    );
    expect(
      schools
          .check('builtin.kingo', '甲' * 41, 'https://school.example')
          .errors['name'],
      isNotNull,
    );
  });

  test('二十所上限和重复添加在并发写入中同样成立；失败不通知不改内存', () async {
    var notifications = 0;
    schools.addListener(() => notifications++);
    for (var i = 0; i < 19; i++) {
      expect(
        (await schools.addCustom(
          'builtin.kingo',
          '学校$i',
          'https://school$i.example',
        )).ok,
        true,
      );
    }
    final results = await Future.wait([
      schools.addCustom('builtin.kingo', '甲', 'https://same.example'),
      schools.addCustom('builtin.kingo', '乙', 'https://other.example'),
    ]);
    expect(results.where((result) => result.ok).length, 1);
    expect(results.last.error, '自己添加的学校已达到20所上限');
    expect(notifications, 20);
    expect(
      (await schools.addCustom(
        'builtin.kingo',
        '重复',
        'https://same.example',
      )).errors['address'],
      '这所学校已经在列表里',
    );
  });

  test('在用学校可改址，沿用校名和适配，重复与坏地址拒绝，失败不改已选学校', () async {
    final previous = (await schools.addCustom(
      'builtin.kingo',
      '合成',
      'https://old.example',
    )).entry!.profile;
    await schools.rememberLoginSchool(previous.id);
    count = 2;
    final writes = memory.writes;
    var notifications = 0;
    schools.addListener(() => notifications++);
    expect(
      (await schools.updateCustomAddress(
        builtinKingoSchool.id,
        'https://new.example',
      )).ok,
      isFalse,
    );
    for (final address in [builtinKingoOrigin, 'https://a:b@example.edu']) {
      final result = await schools.updateCustomAddress(previous.id, address);
      expect(result.errors, contains('address'));
    }
    final same = await schools.updateCustomAddress(
      previous.id,
      'https://OLD.example:443/',
    );
    expect(same.entry!.profile.id, previous.id);
    expect(memory.writes, writes);
    memory.fail = true;
    expect(
      (await schools.updateCustomAddress(previous.id, 'https://new.example')).ok,
      isFalse,
    );
    expect(notifications, 0);
    expect(schools.loginSchool.profile.id, previous.id);
    memory.fail = false;
    final updates = await Future.wait([
      schools.updateCustomAddress(previous.id, 'https://NEW.example/base/'),
      schools.updateCustomAddress(previous.id, 'https://late.example'),
    ]);
    expect(updates.last.ok, isFalse);
    final current = updates.first.entry!.profile;
    expect(current.origin, 'https://new.example/base');
    expect(current.id, customSchoolId(previous.adapterId, current.origin));
    expect(current.name, previous.name);
    expect(current.adapterId, previous.adapterId);
    expect(schools.byId(previous.id), isNull);
    expect(schools.search('old.example'), isEmpty);
    expect(schools.search('new.example').single.profile, current);
    expect(schools.loginSchool.profile, current);
    expect(memory.state.lastSelectedSchoolId, current.id);
    expect(memory.state.custom.single, current);
    expect(notifications, 1);
  });

  test('占用检查、删掉即移除、最近选校回退；查询或写盘失败原状态保留', () async {
    final entry = (await schools.addCustom(
      'builtin.kingo',
      '合成',
      'https://delete.example',
    )).entry!;
    await schools.rememberLoginSchool(entry.profile.id);
    count = 2;
    final blocked = await schools.removeCustom(entry.profile.id);
    expect(blocked.accountsUsing, 2);
    expect(blocked.error, '有2个账号在用，不能删除');
    count = 0;
    memory.fail = true;
    expect((await schools.removeCustom(entry.profile.id)).removed, false);
    expect(schools.byId(entry.profile.id), isNotNull);
    expect(
      (await schools.addCustom(
        'builtin.kingo',
        '失败',
        'https://failed.example',
      )).error,
      '学校配置未能保存，请重试',
    );
    expect(schools.search('failed.example'), isEmpty);
    memory.fail = false;
    expect((await schools.removeCustom(entry.profile.id)).removed, true);
    expect(schools.byId(entry.profile.id), isNull);
    expect(schools.loginSchool.profile.id, builtinKingoSchool.id);
    expect(
      (await schools.removeCustom(builtinKingoSchool.id)).error,
      '内置学校不能删除',
    );
  });

  test('持久化完成前不发布新学校；等待中的选择不丢失', () async {
    memory.saving = Completer<void>();
    final adding = schools.addCustom(
      'builtin.kingo',
      '合成',
      'https://pending.example',
    );
    await Future<void>.delayed(Duration.zero);
    expect(schools.search('pending.example'), isEmpty);
    final selecting = schools.rememberLoginSchool(builtinKingoSchool.id);
    memory.saving!.complete();
    await adding;
    await selecting;
    expect(memory.state.custom.length, 1);
    expect(memory.state.lastSelectedSchoolId, builtinKingoSchool.id);
  });

  test('自填青果沿用UA和配额，作息校名用用户填写的名称', () async {
    final profile = (await schools.addCustom(
      'builtin.kingo',
      '合成学院',
      'https://synthetic.example',
    )).entry!.profile;
    final adapter = EduAdapters(
      schools: schools.profiles,
    ).create(schoolId: profile.id) as KingoAdapter;
    expect(adapter.client.base, profile.origin);
    expect(adapter.client.userAgent, builtinKingoUserAgent);
    expect(adapter.client.dataQuota, builtinKingoSchool.options['dataQuota']);
    expect(
      adapter.client.dataWindow.inMilliseconds,
      builtinKingoSchool.options['dataWindowMs'],
    );
    expect(adapter.client.bellsSchoolName, '合成学院');
    adapter.dispose();
  });

  test('文件往返、坏项、重复项、超量、版本未知与日志脱敏', () async {
    final directory = await Directory.systemTemp.createTemp('schools-file-');
    final file = File('${directory.path}/edu_schools.json');
    final messages = <String>[];
    final previous = campusLog;
    campusLog = messages.add;
    try {
      final profile = checkCustomSchool(
        'builtin.kingo',
        '合成',
        'https://stored.example',
      ).normalized!;
      final memory = await FileEduSchoolMemory.open(file);
      await memory.save(
        EduSchoolMemoryState(
          custom: [profile],
          lastSelectedSchoolId: profile.id,
        ),
      );
      var loaded = await (await FileEduSchoolMemory.open(file)).load();
      expect(loaded.custom.single.origin, profile.origin);
      expect(loaded.lastSelectedSchoolId, profile.id);
      final raw = jsonDecode(await file.readAsString()) as Map;
      final good = (raw['custom'] as List).single;
      raw['custom'] = [
        {'id': 'bad'},
        {...good, 'origin': 'https://u:private-password@secret.example'},
        {...good, 'name': 'x' * 41},
        good,
        good,
      ];
      await file.writeAsString(jsonEncode(raw));
      loaded = await (await FileEduSchoolMemory.open(file)).load();
      expect(loaded.custom.length, 1);
      expect(messages.join(), isNot(contains('private-password')));
      expect(messages.join(), isNot(contains('secret.example')));
      for (final value in [
        '{',
        '[]',
        '{"version":42,"custom":[]}',
        '{"version":1,"custom":{}}',
        'x' * (eduSchoolFileLimit + 1),
      ]) {
        await file.writeAsString(value);
        expect(
          (await (await FileEduSchoolMemory.open(file)).load()).custom,
          isEmpty,
        );
      }
      await file.writeAsString(
        jsonEncode({
          'version': 1,
          'custom': [
            for (var i = 0; i < 25; i++)
              {
                'id': customSchoolId(
                  'builtin.kingo',
                  'https://school$i.example',
                ),
                'adapterId': 'builtin.kingo',
                'name': '合成$i',
                'origin': 'https://school$i.example',
              },
          ],
        }),
      );
      expect(
        (await (await FileEduSchoolMemory.open(file)).load()).custom.length,
        20,
      );
      // 同时调用save也按顺序原子落盘，最后一次写入可重新读取。
      final writing = await FileEduSchoolMemory.open(file);
      await Future.wait([
        writing.save(EduSchoolMemoryState(custom: [profile])),
        writing.save(const EduSchoolMemoryState()),
      ]);
      expect(
        (await (await FileEduSchoolMemory.open(file)).load()).custom,
        isEmpty,
      );
    } finally {
      campusLog = previous;
      await directory.delete(recursive: true);
    }
  });
}
