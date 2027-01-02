import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:pointycastle/export.dart' as castle;

import 'package:superxd/toolbox/leave/leave_client.dart';
import 'package:superxd/toolbox/leave/leave_crypto.dart';
import 'package:superxd/toolbox/leave/leave_models.dart';
import 'package:superxd/toolbox/leave/leave_service.dart';
import 'package:superxd/toolbox/leave/leave_store.dart';
import 'package:superxd/toolbox/leave/leave_vault.dart';

String _encryptCookieUserInfoForTest(Map<String, Object?> payload) {
  final key = Uint8List.fromList(base64.decode('anZHRFg2ekNaVmliZmExTA=='));
  final cipher = castle.PaddedBlockCipherImpl(
    castle.PKCS7Padding(),
    castle.ECBBlockCipher(castle.AESEngine()),
  )..init(
    true,
    castle.PaddedBlockCipherParameters<castle.CipherParameters, castle.CipherParameters?>(
      castle.KeyParameter(key),
      null,
    ),
  );
  return base64.encode(cipher.process(Uint8List.fromList(utf8.encode(jsonEncode(payload)))));
}

String _encryptLinkValsForTest(List<Object?> payload) {
  final key = Uint8List.fromList(base64.decode('ZDI1VE9XVnBTR2x0VlVaRg=='));
  final cipher = castle.PaddedBlockCipherImpl(
    castle.PKCS7Padding(),
    castle.ECBBlockCipher(castle.AESEngine()),
  )..init(
    true,
    castle.PaddedBlockCipherParameters<castle.CipherParameters, castle.CipherParameters?>(
      castle.KeyParameter(key),
      null,
    ),
  );
  return base64.encode(cipher.process(Uint8List.fromList(utf8.encode(jsonEncode(payload)))));
}

List<Map<String, Object?>> _sampleEncData() => [
  {
    'id': 1,
    'alias': 'xm',
    'compt': 'contact',
    'fields': [
      {
        'values': [
          {'val': ''},
        ],
      },
    ],
    'groupValues': [
      {
        'values': [
          [
            {'puid': 10001, 'uname': '测试同学'},
          ],
        ],
        'isShow': true,
      },
    ],
  },
  {'id': 2, 'alias': 'xh', 'compt': 'editinput', 'fields': [{'values': [{'val': ''}]}]},
  {'id': 10, 'alias': 'qjsqsj', 'compt': 'date', 'fields': [{'values': [{'val': ''}]}]},
  {'id': 11, 'alias': 'qjkssj', 'compt': 'date', 'fields': [{'values': [{'val': ''}]}]},
  {'id': 12, 'alias': 'qjjssj', 'compt': 'date', 'fields': [{'values': [{'val': ''}]}]},
  {'id': 13, 'alias': 'qjsc', 'compt': 'editinput', 'fields': [{'values': [{'val': ''}]}]},
  {'id': 14, 'alias': 'qjlx', 'compt': 'selectbox', 'fields': [{'values': [{'val': ''}]}]},
  {'id': 15, 'alias': 'sfcx', 'compt': 'radiobutton', 'fields': [{'values': [{'val': ''}]}]},
  {'id': 16, 'alias': 'sfcshi', 'compt': 'radiobutton', 'fields': [{'values': [{'val': ''}]}]},
  {'id': 17, 'alias': 'sfcsheng', 'compt': 'radiobutton', 'fields': [{'values': [{'val': ''}]}]},
  {'id': 23, 'alias': '', 'compt': 'editinput', 'fields': [{'values': [{'val': ''}]}]},
  {'id': 25, 'alias': '', 'compt': 'sign', 'fields': [{'values': [{'val': ''}]}]},
  {'id': 26, 'alias': '', 'compt': 'upload', 'fields': [{'values': [{'val': ''}]}]},
];

http.Response _jsonResp(Object? body, [int status = 200]) => http.Response.bytes(
  utf8.encode(jsonEncode(body)),
  status,
  headers: const {'content-type': 'application/json; charset=utf-8'},
);

void main() {
  test('defaultLeaveSchedule matches Leave/leave.sh weekday & 18:00 rollover', () {
    // 2027-01-04 is Monday (UTC+8)
    final mon = defaultLeaveSchedule(DateTime.utc(2027, 1, 4, 2, 0));
    expect(mon.applyDate, '2027-01-07');
    expect(mon.startTime, '2027-01-08 12:00');
    expect(mon.endTime, '2027-01-10 18:00');
    expect(mon.duration, '2.2');

    // Thursday 10:00 CST -> same day Thursday
    final thuMorning = defaultLeaveSchedule(DateTime.utc(2027, 1, 7, 2, 0));
    expect(thuMorning.applyDate, '2027-01-07');

    // Thursday 19:00 CST -> next Thursday
    final thuEvening = defaultLeaveSchedule(DateTime.utc(2027, 1, 7, 11, 0));
    expect(thuEvening.applyDate, '2027-01-14');
    expect(thuEvening.startTime, '2027-01-15 12:00');
    expect(thuEvening.endTime, '2027-01-17 18:00');

    // Saturday CST -> next Thursday
    final sat = defaultLeaveSchedule(DateTime.utc(2027, 1, 9, 4, 0));
    expect(sat.applyDate, '2027-01-14');
  });

  test('leave_crypto round-trips cookie/userinfo, link filter, and formIdValueData', () {
    final userPayload = {
      'oaCookieUserInfo': {'oaUidEnc': 'enc-abc', 'oaUid': 10001, 'oaName': '测试同学'},
    };
    final encUser = _encryptCookieUserInfoForTest(userPayload);
    final decodedUser = leaveDecodeCookieUserInfo(encUser);
    expect((decodedUser['oaCookieUserInfo'] as Map)['oaUidEnc'], 'enc-abc');

    final filter = {'model': 0, 'filters': [{'val': [10001]}]};
    final encFilter = leaveEncryptLinkFilter(filter);
    expect(encFilter, isNotEmpty);

    final encVals = _encryptLinkValsForTest([{'val': 'QJ-20270108-001'}]);
    final decodedVals = leaveDecryptLinkResult(encVals);
    expect((decodedVals.first as Map)['val'], 'QJ-20270108-001');

    final fvd = {'1': {'val': '测试中文'}, '23': {'val': '1012'}};
    final encodedFvd = leaveEncodeFormIdValueData(fvd);
    expect(leaveDecodeFormIdValueData(encodedFvd), fvd);
  });

  test('LeaveClient.submitLeave builds full OA save payload and masks secretsMode logs', () async {
    String? savedBody;
    final mock = MockClient((request) async {
      final path = request.url.path;
      if (path == '/data/common/cookie/userinfo') {
        final enc = _encryptCookieUserInfoForTest({
          'oaCookieUserInfo': {'oaUidEnc': 'enc-uid-1234567890', 'oaUid': 10001, 'oaName': '测试同学'},
        });
        return _jsonResp({'success': true, 'data': enc});
      }
      if (path == '/apps/forms/web/apply.html') {
        return http.Response('<html>ok</html>', 200);
      }
      if (path == '/data/approve/apps/forms/fore/user/verify/info') {
        return _jsonResp({
          'success': true,
          'data': {
            'encData': _sampleEncData(),
            'forms': {'version': 3, 'updatetime': 1700000000},
          },
        });
      }
      if (path == '/front/sign/find/user/signature') {
        return _jsonResp({'data': {'sign': jsonEncode({'signature': 'https://example.com/sig.png'})}});
      }
      if (path == '/front/open/share/apps/forms/fore/events/requesturl') {
        return _jsonResp({
          'success': true,
          'data': [
            {'cid': 2, 'val': '20250001'},
            {'cid': 4, 'val': '计算机学院'},
            {'cid': 6, 'val': '软件2501'},
          ],
        });
      }
      if (path == '/api/objectid2DownloadUrl') {
        return _jsonResp({
          'data': {
            'objectId': 'a1b2c3d4e5f60718293a4b5c6d7e8f90',
            'name': 'face.jpg',
            'size': 12345,
          },
        });
      }
      if (path == '/data/approve/apps/forms/fore/list/approvers') {
        return _jsonResp({
          'success': true,
          'data': {
            'userList': '[]',
            'userDeptJson': '{}',
            'conditionIdList': [1, 2],
            'roleList': [{'roleId': 9, 'roleName': '学生', 'show': true}],
          },
        });
      }
      if (path == '/data/approve/apps/forms/fore/user/save') {
        savedBody = request.body;
        return _jsonResp({'success': true, 'data': {'aprvId': 987654}});
      }
      return http.Response('not found', 404);
    });

    final client = LeaveClient(client: mock);
    addTearDown(client.close);

    final result = await client.submitLeave(
      rawCookies: 'UID=10001; _uid=10001',
      draft: const LeaveDraft(
        startTime: '2027-01-08 12:00',
        endTime: '2027-01-10 18:00',
        applyDate: '2027-01-07',
        duration: '2.2',
        photoObjectId: 'a1b2c3d4e5f60718293a4b5c6d7e8f90',
        photoFileName: 'face.jpg',
      ),
      secretsMode: true,
    );

    expect(result.success, isTrue);
    expect(result.aprvId, '987654');
    expect(result.logs.join('\n'), isNot(contains('987654')));
    expect(result.logs.join('\n'), isNot(contains('enc-uid-1234567890')));
    expect(result.logs.join('\n'), contains('secrets_mode=1'));

    expect(savedBody, isNotNull);
    final params = Uri.splitQueryString(savedBody!);
    expect(params['formId'], '82987');
    expect(params['version'], '3');
    expect(params['cdtnIdStr'], '1,2');
    final fvd = leaveDecodeFormIdValueData(params['formIdValueData']!);
    final photoSlot = (((fvd['26'] as Map)['groupValues'] as List).first as Map)['values'] as List;
    expect(((photoSlot.first as List).first as Map)['objectId'], 'a1b2c3d4e5f60718293a4b5c6d7e8f90');
    final typeSlot = (((fvd['14'] as Map)['groupValues'] as List).first as Map)['values'] as List;
    expect(((typeSlot.first as List).first as Map)['val'], '事假');
  });

  test('LeaveClient.submitCancel queries link fields and posts cancel form', () async {
    String? savedBody;
    final mock = MockClient((request) async {
      final path = request.url.path;
      if (path == '/data/common/cookie/userinfo') {
        final enc = _encryptCookieUserInfoForTest({
          'oaCookieUserInfo': {'oaUidEnc': 'enc-cancel-uid', 'oaUid': 10001, 'oaName': '测试同学'},
        });
        return _jsonResp({'success': true, 'data': enc});
      }
      if (path == '/apps/forms/mobile/apply.html') {
        return http.Response('<html>ok</html>', 200);
      }
      if (path == '/data/approve/apps/forms/fore/user/verify/info') {
        return _jsonResp({
          'success': true,
          'data': {
            'encData': _sampleEncData(),
            'forms': {'version': 5, 'updatetime': 1700000123},
          },
        });
      }
      if (path == '/front/open/share/apps/forms/fore/events/requesturl') {
        return _jsonResp({'success': true, 'data': [{'cid': 2, 'val': '20250001'}]});
      }
      if (path == '/data/apps/forms/fore/forms/user/link/field/data') {
        final params = Uri.splitQueryString(request.body);
        final val = params['currentFieldId'] == '12' ? 'QJ-888' : '2';
        return _jsonResp({'success': true, 'data': {'detailVal': _encryptLinkValsForTest([{'val': val}])}});
      }
      if (path == '/data/approve/apps/forms/fore/list/approvers') {
        return _jsonResp({'success': true, 'data': {'userList': '[]', 'userDeptJson': '{}', 'conditionIdList': <int>[], 'roleList': <Object?>[]}});
      }
      if (path == '/data/approve/apps/forms/fore/user/save') {
        savedBody = request.body;
        return _jsonResp({'success': true, 'data': {'aprvId': 456789}});
      }
      return http.Response('not found', 404);
    });

    final client = LeaveClient(client: mock);
    addTearDown(client.close);

    final result = await client.submitCancel(
      rawCookies: 'UID=10001',
      draft: const LeaveCancelDraft(
        cancelTime: '2027-01-10 20:00',
        lat: '36.6512',
        lng: '117.1201',
        address: '测试校区东门',
      ),
    );
    expect(result.success, isTrue);
    expect(result.aprvId, '456789');
    final params = Uri.splitQueryString(savedBody!);
    expect(params['formId'], '82988');
    final fvd = leaveDecodeFormIdValueData(params['formIdValueData']!);
    final qjbhSlot = (((fvd['12'] as Map)['groupValues'] as List).first as Map)['values'] as List;
    expect(((qjbhSlot.first as List).first as Map)['val'], 'QJ-888');
    final statusSlot = (((fvd['13'] as Map)['groupValues'] as List).first as Map)['values'] as List;
    expect(((statusSlot.first as List).first as Map)['val'], 2);
    final locSlot = (((fvd['14'] as Map)['groupValues'] as List).first as Map)['values'] as List;
    expect(((locSlot.first as List).first as Map)['address'], '测试校区东门');
  });

  test('LeaveService persists settings/history and clears vault/store', () async {
    final vault = MemoryLeaveVault();
    final store = MemoryLeaveStore();
    final service = LeaveService(vault: vault, store: store);
    addTearDown(service.close);

    await vault.writeCookies('UID=10001');
    await service.saveSettings(const LeaveSettings(cancelLat: '36.65', cancelAddress: '测试地址'));
    await service.appendHistory(const LeaveHistoryRecord(
      kind: LeaveRecordKind.leave,
      timestamp: '2027-01-08 12:00',
      summary: '事假',
      success: true,
      aprvId: '111',
    ));

    final loaded = await service.loadState();
    expect(loaded.settings.cancelLat, '36.65');
    expect(loaded.history, hasLength(1));

    await service.clearData();
    expect(await vault.readCookies(), isNull);
    expect((await service.loadState()).history, isEmpty);
  });

  test('LeaveSimulationProfile maps only non-empty basic personal info fields', () {
    const account = LeaveAccountInfo(
      uid: 10001,
      uname: ' 张三 ',
      oaUidEnc: 'enc-uid',
      studentNo: '20250001',
      grade: '2025级',
      department: '计算机学院',
      major: '软件工程',
      className: '软件2501',
      counselorName: '李老师',
      counselorId: ' ',
    );
    final profile = LeaveSimulationProfile.fromAccount(account);
    expect(profile.hasAnyField, isTrue);
    final payload = profile.toJsPayload();
    expect(payload, {
      'studentNameInput': '张三',
      'studentIdInput': '20250001',
      'gradeInput': '2025级',
      'deptInput': '计算机学院',
      'majorInput': '软件工程',
      'classNameInput': '软件2501',
      'counselorNameInput': '李老师',
    });
    expect(payload.containsKey('counselorIdInput'), isFalse);
    expect(payload.containsKey('dormInput'), isFalse);
    expect(payload.containsKey('facePhoto'), isFalse);
    expect(payload.containsKey('signature'), isFalse);
  });

  test('LeaveClient.fetchUserInfo follows redirects preserving cookies and warms apply page', () async {
    final seenRequests = <String>[];
    final seenCookies = <String, String>{};
    final mock = MockClient((request) async {
      seenRequests.add(request.url.path);
      seenCookies[request.url.path] = request.headers['cookie'] ?? '';
      if (request.url.path == '/') {
        return http.Response(
          '',
          302,
          headers: {
            'location': '/sso/callback',
            'set-cookie': 'OA_HOP1=h1; Path=/',
          },
        );
      }
      if (request.url.path == '/sso/callback') {
        return http.Response('ok', 200, headers: {'set-cookie': 'OA_WARM=1; Path=/'});
      }
      if (request.url.path == '/data/common/cookie/userinfo') {
        final enc = _encryptCookieUserInfoForTest({
          'oaCookieUserInfo': {'oaUidEnc': 'enc-uid', 'oaUid': 10001, 'oaName': '测试同学'},
        });
        return http.Response(
          jsonEncode({'success': true, 'data': enc}),
          200,
          headers: {'content-type': 'application/json', 'set-cookie': 'OA_SESSION=abc; Path=/'},
        );
      }
      if (request.url.path == '/apps/forms/web/apply.html') {
        return http.Response('<html>apply</html>', 200, headers: {'set-cookie': 'OA_FORM=f1; Path=/'});
      }
      if (request.url.path == '/front/open/share/apps/forms/fore/events/requesturl') {
        return _jsonResp({
          'success': true,
          'data': [
            {'cid': 2, 'val': '20250001'},
            {'cid': 3, 'val': '2025级'},
            {'cid': 4, 'val': '计算机学院'},
            {'cid': 5, 'val': '软件工程'},
            {'cid': 6, 'val': '软件2501'},
            {'cid': 7, 'val': '李辅导'},
            {'cid': 8, 'val': 'T001'},
          ],
        });
      }
      return http.Response('not found', 404);
    });

    final client = LeaveClient(client: mock);
    addTearDown(client.close);

    final info = await client.fetchUserInfo('UID=10001', warmup: true);
    expect(seenRequests, [
      '/',
      '/sso/callback',
      '/data/common/cookie/userinfo',
      '/apps/forms/web/apply.html',
      '/front/open/share/apps/forms/fore/events/requesturl',
    ]);
    expect(seenCookies['/sso/callback'], contains('OA_HOP1=h1'));
    expect(seenCookies['/data/common/cookie/userinfo'], contains('OA_HOP1=h1'));
    expect(seenCookies['/data/common/cookie/userinfo'], contains('OA_WARM=1'));
    expect(seenCookies['/apps/forms/web/apply.html'], contains('OA_SESSION=abc'));
    expect(seenCookies['/front/open/share/apps/forms/fore/events/requesturl'], contains('OA_FORM=f1'));
    expect(info.uid, 10001);
    expect(info.uname, '测试同学');
    expect(info.studentNo, '20250001');
    expect(info.grade, '2025级');
    expect(info.department, '计算机学院');
    expect(info.major, '软件工程');
    expect(info.className, '软件2501');
    expect(info.counselorName, '李辅导');
    expect(info.counselorId, 'T001');
  });

  test('LeaveClient.loginWithEncryptedPassword accumulates multi-hop OA cookies', () async {
    String? postedPassword;
    final mock = MockClient((request) async {
      if (request.url.path == '/fanyalogin') {
        final params = Uri.splitQueryString(request.body);
        postedPassword = params['password'];
        return http.Response(
          jsonEncode({'status': true}),
          200,
          headers: {'content-type': 'application/json', 'set-cookie': 'UID=10001; Path=/'},
        );
      }
      if (request.url.path == '/') {
        return http.Response('', 302, headers: {'location': '/oa/home', 'set-cookie': 'OA_STEP1=1; Path=/'});
      }
      if (request.url.path == '/oa/home') {
        return http.Response('ok', 200, headers: {'set-cookie': 'OA_STEP2=2; Path=/'});
      }
      if (request.url.path == '/data/common/cookie/userinfo') {
        return http.Response(
          jsonEncode({'success': true, 'data': ''}),
          200,
          headers: {'content-type': 'application/json', 'set-cookie': 'OA_STEP3=3; Path=/'},
        );
      }
      return http.Response('not found', 404);
    });

    final client = LeaveClient(client: mock);
    addTearDown(client.close);

    final cookies = await client.loginWithEncryptedPassword('13800000000', 'ENC_PASS_VALUE');
    expect(postedPassword, 'ENC_PASS_VALUE');
    expect(cookies, contains('UID=10001'));
    expect(cookies, contains('OA_STEP1=1'));
    expect(cookies, contains('OA_STEP2=2'));
    expect(cookies, contains('OA_STEP3=3'));
  });

  test('LeaveSimulationProfile mergeFallback and LeaveService cachedProfile persistence', () async {
    const fresh = LeaveSimulationProfile(name: '张三');
    const cached = LeaveSimulationProfile(
      name: '旧名',
      studentNo: '20250001',
      grade: '2025级',
      department: '计算机学院',
    );
    final merged = fresh.mergeFallback(cached);
    expect(merged.name, '张三');
    expect(merged.studentNo, '20250001');
    expect(merged.filledCount, 4);

    final vault = MemoryLeaveVault();
    final store = MemoryLeaveStore();
    final service = LeaveService(vault: vault, store: store);
    addTearDown(service.close);

    await service.saveCachedProfile(merged);
    final encoded = encodeLeaveState(await service.loadState());
    final decoded = decodeLeaveState(encoded);
    expect(decoded.cachedProfile.studentNo, '20250001');
    expect(decoded.cachedProfile.department, '计算机学院');
    expect(decoded.cachedProfile.hasAcademicFields, isTrue);

    await service.clearData();
    expect((await service.loadState()).cachedProfile.hasAnyField, isFalse);
  });

  test('leave simulation assets define visible button and 8-field basic-only whitelist', () {
    final html = File('assets/leave_simulation/index.html').readAsStringSync();
    final js = File('assets/leave_simulation/simulation.js').readAsStringSync();
    final btnMatch = RegExp(r'<button[^>]*id="autoFillBtn"[^>]*>').firstMatch(html);
    expect(btnMatch, isNotNull);
    expect(btnMatch!.group(0)!, isNot(contains('display:none')));
    expect(js, contains('window.__setLeaveAutoFillAvailable'));
    expect(js, contains('window.__applyLeaveBasicProfile'));
    final match = RegExp(r'const AUTO_FILL_BASIC_FIELDS = \[([\s\S]*?)\];').firstMatch(js);
    expect(match, isNotNull);
    final fields = match!.group(1)!;
    for (final expected in [
      'studentNameInput',
      'studentIdInput',
      'gradeInput',
      'deptInput',
      'majorInput',
      'classNameInput',
      'counselorNameInput',
      'counselorIdInput',
    ]) {
      expect(fields, contains(expected));
    }
    for (final excluded in [
      'facePhoto',
      'signature',
      'dormInput',
      'leaveTypeSelect',
      'leaveCampusSelect',
      'leaveCitySelect',
      'leaveProvinceSelect',
      'startTimeInput',
      'endTimeInput',
      'applyDateInput',
      'avatarPreview',
      'counselorAvatarPreview',
    ]) {
      expect(fields, isNot(contains(excluded)));
    }
  });

  test('LeaveClient.loginWithPassword and uploadPhoto handle success and error responses', () async {
    final mock = MockClient((request) async {
      if (request.url.path == '/fanyalogin') {
        return http.Response(
          jsonEncode({'status': true}),
          200,
          headers: {'content-type': 'application/json', 'set-cookie': 'UID=10002; Path=/'},
        );
      }
      if (request.url.path == '/') {
        return http.Response('ok', 200, headers: {'set-cookie': 'OA_OK=1; Path=/'});
      }
      if (request.url.path == '/data/common/cookie/userinfo') {
        return _jsonResp({'success': true, 'data': ''});
      }
      if (request.url.path == '/api/token/uservalid') {
        return _jsonResp({'result': true, 'token': 'pan-tok-123'});
      }
      if (request.url.path == '/upload') {
        return _jsonResp({'objectId': 'A1B2C3D4E5F60718293A4B5C6D7E8F90'});
      }
      return http.Response('not found', 404);
    });

    final client = LeaveClient(client: mock);
    addTearDown(client.close);

    await expectLater(
      client.loginWithPassword('', 'secret123'),
      throwsA(isA<LeaveException>().having((e) => e.code, 'code', LeaveFailureCode.invalidInput)),
    );
    final cookies = await client.loginWithPassword('13800000000', 'secret123');
    expect(cookies, contains('UID=10002'));
    expect(cookies, contains('OA_OK=1'));

    final objectId = await client.uploadPhoto(
      cookies,
      uid: 10002,
      bytes: Uint8List.fromList([0xff, 0xd8, 0xff]),
      filename: 'face.jpg',
    );
    expect(objectId, 'a1b2c3d4e5f60718293a4b5c6d7e8f90');

    await expectLater(
      client.uploadPhoto(cookies, uid: 10002, bytes: Uint8List(0), filename: 'empty.jpg'),
      throwsA(isA<LeaveException>().having((e) => e.code, 'code', LeaveFailureCode.invalidInput)),
    );
  });

  test('LeaveClient.fetchUserInfo throws authExpired when cookie rejected', () async {
    final mock = MockClient((request) async {
      if (request.url.path == '/data/common/cookie/userinfo') {
        return _jsonResp({'success': false, 'msg': 'not logged in'});
      }
      return http.Response('ok', 200);
    });

    final client = LeaveClient(client: mock);
    addTearDown(client.close);

    await expectLater(
      client.fetchUserInfo('UID=expired'),
      throwsA(isA<LeaveException>().having((e) => e.code, 'code', LeaveFailureCode.authExpired)),
    );
    await expectLater(
      client.fetchUserInfo('   '),
      throwsA(isA<LeaveException>().having((e) => e.code, 'code', LeaveFailureCode.invalidInput)),
    );
  });

  test('FileLeaveStore saves, loads, handles corrupt JSON, and destroys cleanly', () async {
    final tempDir = await Directory.systemTemp.createTemp('leave_store_test_');
    addTearDown(() async {
      if (await tempDir.exists()) await tempDir.delete(recursive: true);
    });
    final storeFile = File('${tempDir.path}/leave_state.json');
    final store = FileLeaveStore(storeFile);

    expect((await store.load()).history, isEmpty);

    const state = LeaveStateData(
      settings: LeaveSettings(
        photoObjectId: 'a1b2c3d4e5f60718293a4b5c6d7e8f90',
        photoFileName: 'selfie.jpg',
        leaveType: '病假',
        outOfCampus: true,
        outOfCity: false,
        outOfProvince: false,
        contact: '2024',
        cancelLat: '36.65',
        cancelLng: '117.12',
        cancelAddress: '教学楼东门',
        manualUid: '10001',
        manualName: '测试同学',
        secretsMode: true,
      ),
      history: [
        LeaveHistoryRecord(
          kind: LeaveRecordKind.cancel,
          timestamp: '2027-01-02 18:00',
          summary: '销假 教学楼东门',
          success: true,
          aprvId: '9988',
        ),
      ],
      cachedProfile: LeaveSimulationProfile(
        name: '测试同学',
        studentNo: '20250001',
        grade: '2025级',
        department: '计算机学院',
        major: '软件工程',
        className: '软件2501',
        counselorName: '李老师',
        counselorId: 'T001',
      ),
    );
    await store.save(state);
    final loaded = await store.load();
    expect(loaded.settings.leaveType, '病假');
    expect(loaded.settings.outOfCity, isFalse);
    expect(loaded.settings.secretsMode, isTrue);
    expect(loaded.history.single.kind, LeaveRecordKind.cancel);
    expect(loaded.history.single.aprvId, '9988');
    expect(loaded.cachedProfile.counselorId, 'T001');

    await storeFile.writeAsString('{broken-json');
    expect((await store.load()).history, isEmpty);

    await store.destroy();
    expect(await storeFile.exists(), isFalse);
  });

  test('LeaveSimulationProfile.fromJson handles invalid inputs gracefully', () {
    expect(LeaveSimulationProfile.fromJson(null).hasAnyField, isFalse);
    expect(LeaveSimulationProfile.fromJson('not-a-map').hasAnyField, isFalse);
    expect(LeaveSimulationProfile.fromJson({'name': '  王五  '}).name, '王五');
    expect(LeaveSimulationProfile.fromJson({'name': '王五'}).hasAcademicFields, isFalse);
  });
}
