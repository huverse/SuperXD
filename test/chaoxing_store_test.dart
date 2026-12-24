import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as path;
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import 'package:superxd/toolbox/chaoxing/chaoxing_accounts.dart';
import 'package:superxd/toolbox/chaoxing/chaoxing_client.dart';
import 'package:superxd/toolbox/chaoxing/chaoxing_http.dart';
import 'package:superxd/toolbox/chaoxing/chaoxing_location.dart';
import 'package:superxd/toolbox/chaoxing/chaoxing_models.dart';
import 'package:superxd/toolbox/chaoxing/chaoxing_store.dart';
import 'package:superxd/toolbox/chaoxing/chaoxing_vault.dart';

ChaoxingAccountRecord _account(String phoneNumber, {bool isOtherUser = false, String clientId = ''}) => ChaoxingAccountRecord(
  phoneNumber: phoneNumber,
  uid: 1,
  puid: 2,
  fid: 3,
  name: '同学$phoneNumber',
  schoolName: '示例大学',
  deviceCode: 'device-$phoneNumber',
  isOtherUser: isOtherUser,
  createdAt: DateTime.now().toUtc(),
  clientId: clientId,
);

// 只数重登次数的会话：重登要等一拍，好让并发请求都撞上同一次。
class _CountingClient extends ChaoxingClient {
  _CountingClient() : super(http: ChaoxingHttp(), phoneNumber: '138', encryptedPassword: 'cipher', deviceCode: 'device');
  int reLogins = 0;

  @override
  Future<void> reLogin() async {
    reLogins++;
    await Future<void>.delayed(const Duration(milliseconds: 20));
  }
}

void main() {
  late Directory directory;
  late ChaoxingStore store;

  setUp(() async {
    TestWidgetsFlutterBinding.ensureInitialized();
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
    final root = await Directory(
      path.join(Directory.current.path, 'build', 'chaoxing_tests'),
    ).create(recursive: true);
    directory = await root.createTemp('case_');
    store = await ChaoxingStore.open(path.join(directory.path, 'chaoxing.db'));
  });

  tearDown(() async {
    await store.close();
    await directory.delete(recursive: true);
  });

  test('账号索引只存账号信息，同为默认排序时新登录的在前', () async {
    await store.putAccount(_account('139', isOtherUser: true));
    // 登录时间精确到毫秒：隔开一点，免得同一毫秒里先后无从比较。
    await Future<void>.delayed(const Duration(milliseconds: 5));
    await store.putAccount(_account('138'));
    final accounts = await store.accounts();
    expect(accounts.map((item) => item.phoneNumber), ['138', '139']);
    expect(accounts.first.deviceCode, 'device-138');
    expect(accounts.first.isOtherUser, isFalse);

    await store.putAccount(_account('138'));
    expect((await store.accounts()).length, 2);

    await store.removeAccount('138');
    expect((await store.accounts()).map((item) => item.phoneNumber), ['139']);
  });

  test('收藏位置同标签覆盖，并按最近使用裁剪到上限', () async {
    for (var index = 0; index < ChaoxingStore.locationLimit + 5; index++) {
      await store.putLocation(
        '教室$index',
        ChaoxingLocation(latitude: 39.9 + index / 1000, longitude: 116.4, address: '教学楼$index'),
      );
    }
    final locations = await store.locations();
    expect(locations.length, ChaoxingStore.locationLimit);
    expect(locations.first.label, '教室54');

    await store.putLocation('教室54', const ChaoxingLocation(latitude: 30.1, longitude: 120.2, address: '新教室'));
    final updated = await store.locations();
    expect(updated.length, ChaoxingStore.locationLimit);
    expect(updated.first.location.latitude, 30.1);
    expect(updated.first.location.system, ChaoxingCoordinateSystem.bd09);
  });

  test('账号满 21 个时拒绝写入新账号，已有的账号照常', () async {
    final accounts = ChaoxingAccounts(store: store, vault: MemoryChaoxingVault());
    for (var index = 0; index < ChaoxingStore.accountLimit; index++) {
      await store.putAccount(_account('1380000${index.toString().padLeft(4, '0')}', isOtherUser: index > 0));
    }
    await expectLater(accounts.ensureRoomFor('13900000000'), throwsA(isA<ChaoxingFailure>()));
    await accounts.ensureRoomFor('13800000005');
  });

  test('同一会话的并发请求一起过期时只重登一次，各自重放', () async {
    final accounts = ChaoxingAccounts(store: store, vault: MemoryChaoxingVault());
    final client = _CountingClient();
    final attempts = <int, int>{};
    Future<int> request(int id) => accounts.run(client, () async {
      attempts[id] = (attempts[id] ?? 0) + 1;
      if (attempts[id] == 1) throw const ChaoxingFailure(ChaoxingFailureCode.sessionExpired, '登录已过期');
      return id;
    });
    expect(await Future.wait([request(1), request(2), request(3)]), [1, 2, 3]);
    expect(client.reLogins, 1);
    client.close();
  });

  test('安全存储里读写账号密码与 Cookie', () async {
    final vault = MemoryChaoxingVault();
    expect(await vault.readPassword('138'), isNull);
    await vault.writePassword('138', 'cipher');
    await vault.writeCookies('138', {'_uid': '1'});
    expect(await vault.readPassword('138'), 'cipher');
    expect(await vault.readCookies('138'), {'_uid': '1'});
    await vault.delete('138');
    expect(await vault.readPassword('138'), isNull);
    expect(await vault.readCookies('138'), isNull);
  });

  test('账号记录带上 clientId', () async {
    await store.putAccount(_account('138', clientId: 'cid-1'));
    expect((await store.accounts()).single.clientId, 'cid-1');
  });

  Future<List<String>> faceIds(ChaoxingStore target, String phoneNumber) async =>
      [for (final image in await target.faceImages(phoneNumber)) image.objectId];

  test('人脸照片按账号各留最近 15 张，旧索引重开后保留使用记录', () async {
    for (var index = 0; index < 5; index++) {
      await store.putFaceImage('138', 'obj-$index');
    }
    await store.markFaceImageUsed('138', 'obj-4', failed: true);
    await store.close();
    store = await ChaoxingStore.open(path.join(directory.path, 'chaoxing.db'));
    expect(await faceIds(store, '138'), ['obj-4', 'obj-3', 'obj-2', 'obj-1', 'obj-0']);
    for (var index = 5; index < 17; index++) {
      await store.putFaceImage('138', 'obj-$index');
    }
    final recent = [for (var index = 16; index >= 2; index--) 'obj-$index'];
    expect(await faceIds(store, '138'), recent);

    await store.putFaceImage('138', 'obj-4');
    expect(await faceIds(store, '138'), ['obj-4', ...recent.where((id) => id != 'obj-4')]);
    final previous = (await store.faceImages('138')).first;
    expect(previous.useCount, 1);
    expect(previous.failedBefore, isTrue);

    await store.putFaceImage('139', 'other');
    expect(await faceIds(store, '139'), ['other']);
    expect(await store.faceImages('138'), hasLength(15));

    await store.removeFaceImage('138', 'obj-4');
    expect(await faceIds(store, '138'), isNot(contains('obj-4')));
  });

  test('人脸照片记用过几次与是否失败过，重新存一次不清零', () async {
    await store.putFaceImage('138', 'obj-1');
    await store.markFaceImageUsed('138', 'obj-1', failed: false);
    await store.markFaceImageUsed('138', 'obj-1', failed: true);
    await store.markFaceImageUsed('138', 'obj-1', failed: false);
    var image = (await store.faceImages('138')).single;
    expect(image.useCount, 3);
    expect(image.failedBefore, isTrue);
    await store.putFaceImage('138', 'obj-1');
    image = (await store.faceImages('138')).single;
    expect(image.useCount, 3);
    expect(image.failedBefore, isTrue);
  });

  test('学校单位与设备码来源跟着账号存取', () async {
    await store.putAccount(
      _account('138').change(units: const [ChaoxingUnit(fid: 3, name: '甲大学'), ChaoxingUnit(fid: 4, name: '乙培训')]),
    );
    var stored = (await store.accounts()).single;
    expect(stored.units.map((unit) => unit.fid), [3, 4]);
    expect(stored.deviceCodeBound, isFalse);
    await store.putAccount(stored.change(fid: 4, schoolName: '乙培训'));
    stored = (await store.accounts()).single;
    expect(stored.fid, 4);
    expect(stored.schoolName, '乙培训');
    expect(stored.units, hasLength(2));
  });

  test('设置、置顶课程与课表缓存；删账号时连带清掉', () async {
    await store.putAccount(_account('138'));
    expect(await store.preference('client_profile'), isNull);
    await store.setPreference('client_profile', 'xuezaixidian');
    expect(await store.preference('client_profile'), 'xuezaixidian');
    await store.setPreference('client_profile', null);
    expect(await store.preference('client_profile'), isNull);

    await store.setCoursesPinned('138', [11, 12], pinned: true);
    expect(await store.pinnedCourses('138'), {11, 12});
    await store.setCoursesPinned('138', [11], pinned: false);
    expect(await store.pinnedCourses('138'), {12});

    await store.putLessonCache('138', '{"lessonArray":[]}');
    expect((await store.lessonCache('138'))?.payload, '{"lessonArray":[]}');

    await store.putFaceImage('138', 'obj-1');
    await store.removeAccount('138');
    expect(await store.pinnedCourses('138'), isEmpty);
    expect(await store.lessonCache('138'), isNull);
    expect(await store.faceImages('138'), isEmpty);
  });

  test('签到位置按班级记住：本班的优先，没有取最近一次签到的，同班覆盖，按最近使用裁剪到上限', () async {
    expect(await store.signedLocation(1), isNull);
    await store.putSignedLocation(1, const ChaoxingLocation(latitude: 36.1, longitude: 117.1, address: '知敬楼', system: ChaoxingCoordinateSystem.gcj02));
    // 时间戳到毫秒，隔一拍才分得出先后。
    await Future<void>.delayed(const Duration(milliseconds: 5));
    await store.putSignedLocation(2, const ChaoxingLocation(latitude: 36.6, longitude: 117.0, address: '图书馆'));
    expect((await store.signedLocation(1))?.address, '知敬楼');
    expect((await store.signedLocation(1))?.system, ChaoxingCoordinateSystem.gcj02);
    expect((await store.signedLocation(3))?.address, '图书馆');
    await store.putSignedLocation(1, const ChaoxingLocation(latitude: 36.2, longitude: 117.2, address: '博学楼'));
    expect((await store.signedLocation(1))?.address, '博学楼');
    // 收藏是另一回事：记住的签到位置不进收藏。
    expect(await store.locations(), isEmpty);

    await Future<void>.delayed(const Duration(milliseconds: 5));
    for (var classId = 10; classId < 10 + ChaoxingStore.classLocationLimit; classId++) {
      await store.putSignedLocation(classId, ChaoxingLocation(latitude: 30 + classId / 1000, longitude: 120, address: '教室$classId'));
    }
    // 最早签的 1、2 两个班被裁掉，本班没记录时退回最近签过的位置。
    expect((await store.signedLocation(1))?.address, startsWith('教室'));
    expect((await store.signedLocation(2))?.address, startsWith('教室'));
    expect((await store.signedLocation(10))?.address, '教室10');
  });

  test('v5 的库升到 v6：建出按班级的签到位置表，删掉旧的「上次地图选点」偏好', () async {
    final legacyPath = path.join(directory.path, 'v5.db');
    await (await ChaoxingStore.open(legacyPath)).close();
    final raw = await openDatabase(legacyPath);
    await raw.execute('DROP TABLE class_locations');
    await raw.insert('preferences', {'key': 'map_center', 'value': '36.65,117.03'});
    await raw.setVersion(5);
    await raw.close();

    final upgraded = await ChaoxingStore.open(legacyPath);
    expect(await upgraded.preference('map_center'), isNull);
    await upgraded.putSignedLocation(1, const ChaoxingLocation(latitude: 36.1, longitude: 117.1, address: '知敬楼'));
    expect((await upgraded.signedLocation(1))?.address, '知敬楼');
    await upgraded.close();
  });

  test('v6 的库升到 v7：按升级前看到的顺序（自己的在前）给 sort 编号，升级后顺序不跳', () async {
    final legacyPath = path.join(directory.path, 'v6.db');
    final legacy = await ChaoxingStore.open(legacyPath);
    ChaoxingAccountRecord at(String phoneNumber, {required bool other, required int minutes, int sort = 0}) => ChaoxingAccountRecord(
      phoneNumber: phoneNumber,
      uid: 1,
      puid: 2,
      fid: 3,
      name: '同学$phoneNumber',
      schoolName: '示例大学',
      deviceCode: 'device-$phoneNumber',
      isOtherUser: other,
      createdAt: DateTime.utc(2026, 10, 1).add(Duration(minutes: minutes)),
      sort: sort,
    );
    // v6 的顺序是「自己的在前，各段内按 sort、再按登录时间新的在前」：136、138、139、137。
    await legacy.putAccount(at('138', other: false, minutes: 0));
    await legacy.putAccount(at('136', other: false, minutes: 5));
    await legacy.putAccount(at('137', other: true, minutes: 9, sort: 1));
    await legacy.putAccount(at('139', other: true, minutes: 1));
    await legacy.close();
    final raw = await openDatabase(legacyPath);
    await raw.setVersion(6);
    await raw.close();

    final upgraded = await ChaoxingStore.open(legacyPath);
    final accounts = await upgraded.accounts();
    expect(accounts.map((item) => item.phoneNumber), ['136', '138', '139', '137']);
    expect(accounts.map((item) => item.sort), [0, 1, 2, 3]);
    await upgraded.close();
  });

  test('置顶的群按账号存，有上限，删账号一起清；v7 的库升到 v8 建出这张表', () async {
    await store.setChatsPinned('138', ['g1', 'g2'], pinned: true);
    await store.setChatsPinned('139', ['g1'], pinned: true);
    expect(await store.pinnedChats('138'), {'g1', 'g2'});
    await store.setChatsPinned('138', ['g1'], pinned: false);
    expect(await store.pinnedChats('138'), {'g2'});
    await store.setChatsPinned('139', [for (var index = 0; index < ChaoxingStore.pinnedChatLimit + 5; index++) 'group-$index'], pinned: true);
    expect(await store.pinnedChats('139'), hasLength(ChaoxingStore.pinnedChatLimit));
    await store.putAccount(_account('138'));
    await store.removeAccount('138');
    expect(await store.pinnedChats('138'), isEmpty);

    final legacyPath = path.join(directory.path, 'v7.db');
    await (await ChaoxingStore.open(legacyPath)).close();
    final raw = await openDatabase(legacyPath);
    await raw.execute('DROP TABLE pinned_chats');
    await raw.setVersion(7);
    await raw.close();
    final upgraded = await ChaoxingStore.open(legacyPath);
    await upgraded.setChatsPinned('138', ['g9'], pinned: true);
    expect(await upgraded.pinnedChats('138'), {'g9'});
    await upgraded.close();
  });

  test('账号标签：名字要有、不超过 12 个字、不重名，最多 20 个；删标签或删账号连带拿掉关联', () async {
    final accounts = ChaoxingAccounts(store: store, vault: MemoryChaoxingVault());
    Future<String?> failureOf(Future<void> Function() action) async {
      try {
        await action();
        return null;
      } on ChaoxingFailure catch (failure) {
        return failure.message;
      }
    }

    expect(await failureOf(() => accounts.saveTag(name: '  ', colorIndex: 0)), '标签名不能为空');
    expect(await failureOf(() => accounts.saveTag(name: '一二三四五六七八九十十一十二', colorIndex: 0)), contains('最多'));
    await accounts.saveTag(name: ' 室友 ', colorIndex: 2);
    final tag = (await store.tags()).single;
    expect((tag.name, tag.colorIndex), ('室友', 2));
    expect(await failureOf(() => accounts.saveTag(name: '室友', colorIndex: 1)), contains('已经有'));
    // 改名换色不算重名。
    await accounts.saveTag(id: tag.id, name: '室友', colorIndex: 4);
    expect((await store.tags()).single.colorIndex, 4);
    for (var index = 1; index < ChaoxingStore.tagLimit; index++) {
      await accounts.saveTag(name: '标签$index', colorIndex: index % 6);
    }
    expect(await failureOf(() => accounts.saveTag(name: '再来一个', colorIndex: 0)), contains('最多'));

    await store.putAccount(_account('138'));
    await store.putAccount(_account('139', isOtherUser: true));
    final second = (await store.tags())[1];
    await store.setAccountTags('138', {tag.id, second.id});
    await store.setAccountTags('139', {tag.id});
    expect((await store.accountTags())['138'], {tag.id, second.id});
    await store.removeTag(tag.id);
    expect((await store.accountTags())['138'], {second.id});
    expect((await store.accountTags())['139'], isNull);
    await store.removeAccount('138');
    expect(await store.accountTags(), isEmpty);
  });

  test('v8 的库升到 v9：账号补出登录失效标记（默认没失效），建出标签表', () async {
    final legacyPath = path.join(directory.path, 'v8.db');
    await (await ChaoxingStore.open(legacyPath)).close();
    final raw = await openDatabase(legacyPath);
    await raw.execute('DROP TABLE tags');
    await raw.execute('DROP TABLE account_tags');
    // 旧库没有这一列：重建一张不带它的账号表。
    await raw.execute('DROP TABLE accounts');
    await raw.execute(
      'CREATE TABLE accounts (phone_number TEXT PRIMARY KEY, uid INTEGER NOT NULL, puid INTEGER NOT NULL, '
      'fid INTEGER NOT NULL, name TEXT NOT NULL, school_name TEXT NOT NULL, device_code TEXT NOT NULL, '
      'is_other_user INTEGER NOT NULL, created_at INTEGER NOT NULL, client_id TEXT NOT NULL DEFAULT \'\', '
      'units TEXT NOT NULL DEFAULT \'[]\', device_code_bound INTEGER NOT NULL DEFAULT 0, '
      'label TEXT NOT NULL DEFAULT \'\', sort INTEGER NOT NULL DEFAULT 0)',
    );
    await raw.insert('accounts', {
      'phone_number': '138', 'uid': 1, 'puid': 2, 'fid': 3, 'name': '同学甲', 'school_name': '示例大学',
      'device_code': 'device', 'is_other_user': 0, 'created_at': 0,
    });
    await raw.setVersion(8);
    await raw.close();

    final upgraded = await ChaoxingStore.open(legacyPath);
    expect((await upgraded.accounts()).single.sessionExpired, isFalse);
    await upgraded.setSessionExpired('138', expired: true);
    expect((await upgraded.accounts()).single.sessionExpired, isTrue);
    await upgraded.putTag(name: '室友', colorIndex: 0);
    expect((await upgraded.tags()).single.name, '室友');
    await upgraded.close();
  });

  test('「这附近不再问」的地点只留最近 50 个；v9 的库升到 v10 建出这张表', () async {
    for (var index = 0; index < ChaoxingStore.quietPlaceLimit + 3; index++) {
      await store.putQuietPlace(ChaoxingLocation(latitude: 30 + index * .01, longitude: 117, address: '', system: ChaoxingCoordinateSystem.gcj02));
    }
    final places = await store.quietPlaces();
    expect(places, hasLength(ChaoxingStore.quietPlaceLimit));
    // 留下的是最近记的，最早那几个被裁掉。
    expect(places.first.latitude, closeTo(30 + (ChaoxingStore.quietPlaceLimit + 2) * .01, 1e-9));
    expect(places.first.system, ChaoxingCoordinateSystem.gcj02);

    final legacyPath = path.join(directory.path, 'v9.db');
    await (await ChaoxingStore.open(legacyPath)).close();
    final raw = await openDatabase(legacyPath);
    await raw.execute('DROP TABLE quiet_places');
    await raw.setVersion(9);
    await raw.close();
    final upgraded = await ChaoxingStore.open(legacyPath);
    expect(await upgraded.quietPlaces(), isEmpty);
    await upgraded.putQuietPlace(const ChaoxingLocation(latitude: 36.6, longitude: 117, address: ''));
    expect(await upgraded.quietPlaces(), hasLength(1));
    await upgraded.close();
  });

  test('置顶课程每个账号有上限', () async {
    await store.setCoursesPinned('138', [for (var index = 0; index < ChaoxingStore.pinnedCourseLimit + 5; index++) index], pinned: true);
    expect(await store.pinnedCourses('138'), hasLength(ChaoxingStore.pinnedCourseLimit));
  });

  test('v1 的库升到 v2 会补出 clientId 列与人脸照片表', () async {
    final legacyPath = path.join(directory.path, 'legacy.db');
    final legacy = await openDatabase(
      legacyPath,
      version: 1,
      onCreate: (database, _) async {
        await database.execute(
          'CREATE TABLE accounts (phone_number TEXT PRIMARY KEY, uid INTEGER NOT NULL, puid INTEGER NOT NULL, '
          'fid INTEGER NOT NULL, name TEXT NOT NULL, school_name TEXT NOT NULL, device_code TEXT NOT NULL, '
          'is_other_user INTEGER NOT NULL, created_at INTEGER NOT NULL)',
        );
        await database.execute(
          'CREATE TABLE locations (id INTEGER PRIMARY KEY AUTOINCREMENT, label TEXT NOT NULL, address TEXT NOT NULL, '
          'latitude REAL NOT NULL, longitude REAL NOT NULL, system TEXT NOT NULL, updated_at INTEGER NOT NULL)',
        );
        await database.execute(
          'CREATE TABLE sign_records (id INTEGER PRIMARY KEY AUTOINCREMENT, phone_number TEXT NOT NULL, '
          'active_id INTEGER NOT NULL, course_id INTEGER NOT NULL, sign_type TEXT NOT NULL, result TEXT NOT NULL, '
          'created_at INTEGER NOT NULL)',
        );
      },
    );
    await legacy.insert('accounts', {
      'phone_number': '138',
      'uid': 1,
      'puid': 2,
      'fid': 3,
      'name': '同学甲',
      'school_name': '示例大学',
      'device_code': 'device',
      'is_other_user': 0,
      'created_at': DateTime.now().toUtc().millisecondsSinceEpoch,
    });
    await legacy.close();

    final upgraded = await ChaoxingStore.open(legacyPath);
    final accounts = await upgraded.accounts();
    expect(accounts.single.phoneNumber, '138');
    expect(accounts.single.clientId, '');
    expect(await upgraded.faceImages('138'), isEmpty);
    await upgraded.putFaceImage('138', 'obj-1');
    expect(await faceIds(upgraded, '138'), ['obj-1']);
    // 一路升到 v3：学校单位、设备码来源、人脸统计与新表都在。
    expect(accounts.single.units, isEmpty);
    expect(accounts.single.deviceCodeBound, isFalse);
    expect((await upgraded.faceImages('138')).single.useCount, 0);
    await upgraded.setPreference('k', 'v');
    expect(await upgraded.pinnedCourses('138'), isEmpty);
    expect(await upgraded.lessonCache('138'), isNull);
    await upgraded.close();
    // 升到 v4 去掉只写不读的签到记录表。
    final raw = await openDatabase(legacyPath);
    expect(await raw.query('sqlite_master', where: 'type = ? AND name = ?', whereArgs: ['table', 'sign_records']), isEmpty);
    await raw.close();
  });
}
