import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:image/image.dart' as picture;
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:superxd/domain/campus_log.dart';
import 'package:superxd/toolbox/chaoxing/chaoxing_accounts.dart';
import 'package:superxd/toolbox/chaoxing/chaoxing_controller.dart';
import 'package:superxd/toolbox/chaoxing/chaoxing_client.dart';
import 'package:superxd/toolbox/chaoxing/chaoxing_credential_pack.dart';
import 'package:superxd/toolbox/chaoxing/chaoxing_device.dart';
import 'package:superxd/toolbox/chaoxing/chaoxing_face.dart';
import 'package:superxd/toolbox/chaoxing/chaoxing_http.dart';
import 'package:superxd/toolbox/chaoxing/chaoxing_im.dart';
import 'package:superxd/toolbox/chaoxing/chaoxing_location.dart';
import 'package:superxd/toolbox/chaoxing/chaoxing_models.dart';
import 'package:superxd/toolbox/chaoxing/chaoxing_photo.dart';
import 'package:superxd/toolbox/chaoxing/chaoxing_qrcode.dart';
import 'package:superxd/toolbox/chaoxing/chaoxing_sign_flow.dart';
import 'package:superxd/toolbox/chaoxing/chaoxing_signer.dart';
import 'package:superxd/toolbox/chaoxing/chaoxing_store.dart';
import 'package:superxd/toolbox/chaoxing/chaoxing_vault.dart';

import 'chaoxing_fake_server.dart';

const _activity = ChaoxingActivity(activeId: 501, courseId: 9001, classId: 88, title: '合成签到', subtitle: '',
    signType: ChaoxingSignType.password, startTime: null, status: 1, userStatus: 0, ext: '');

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  sqfliteFfiInit();
  databaseFactory = databaseFactoryFfi;

  test('新线路与原站合并签到 Cookie，其他域不能收到会话', () async {
    final requests = <http.Request>[];
    final jar = ChaoxingCookieJar(session: {'_uid': 'synthetic'});
    final transport = ChaoxingHttp(cookies: jar, client: MockClient((request) async {
      requests.add(request);
      return http.Response('', 200, headers: {'set-cookie': requests.length == 1 ? 'sign_ticket=one; Path=/' : 'sign_extra=two; Path=/'});
    }));
    addTearDown(transport.close);
    await transport.get(Uri.parse('https://mobilelearn.chaoxing.com/newsign/preSign'));
    await transport.postForm(Uri.parse(chaoxingSignUri), 'test=synthetic');
    expect(requests.first.url.host, 'data-xxt.aichaoxing.com');
    expect(requests.first.headers['Host'], 'mobilelearn.chaoxing.com');
    expect(requests.last.headers['Cookie'], contains('sign_ticket=one'));
    expect(jar.load(Uri.parse(chaoxingSignUri)), containsPair('sign_extra', 'two'));
    expect(jar.load(Uri.parse('https://evilchaoxing.com/x')), isEmpty);
    expect(jar.load(Uri.parse('https://example.com/x')), isEmpty);
  });

  test('只读网络故障与明确 404 回原站，结果未知的签到绝不重发', () async {
    for (final mode in ['read', 'submit', 'legacy-submit', '404']) {
      final requests = <http.Request>[];
      final transport = ChaoxingHttp(client: MockClient((request) async {
        requests.add(request);
        if (requests.length == 1) {
          if (mode == '404') return http.Response('', 404);
          throw http.ClientException('synthetic connection closed');
        }
        return http.Response('success', 200);
      }));
      final Future<ChaoxingResponse> operation;
      if (mode == 'legacy-submit') {
        operation = transport.get(Uri.parse('https://mobilelearn.chaoxing.com/sign/stuSignajax'));
      } else if (mode == 'read') {
        operation = transport.get(Uri.parse('https://mobilelearn.chaoxing.com/newsign/preSign'));
      } else {
        operation = transport.postForm(Uri.parse(chaoxingSignUri), 'test=synthetic');
      }
      if (mode == 'submit' || mode == 'legacy-submit') {
        await expectLater(operation, throwsA(isA<ChaoxingFailure>()));
        expect(requests.length, 1);
      } else {
        await operation;
        expect(requests.length, 2);
        expect(requests.last.url.host, 'mobilelearn.chaoxing.com');
        expect(requests.last.headers.containsKey('Host'), isFalse);
      }
      transport.close();
    }
  });

  test('人脸 code 透传，faceFail 确认重提同一表单且最多一次', () async {
    final fake = await FakeChaoxing.create();
    final client = await _client(fake);
    addTearDown(client.close);
    final activity = _activity.change(signType: ChaoxingSignType.qrCode);
    fake.clientId = 'synthetic-device';
    client.account = await client.loadAccount();
    final face = await chaoxingFaceVerification(
      client,
      activeId: 501,
      objectId: 'face-test',
      referer: chaoxingPreSignRequestUri(activity: activity, account: client.account!),
      decodeClientId: decodeSyntheticClientId,
    );
    expect(face.enc, 'FACE-ENC');
    expect(face.code, 'FACE-CODE');
    fake.signResponses.addAll(['faceFail_2', 'success']);
    await chaoxingSubmit(client, ChaoxingSignSubmission(activity: activity, enc: 'qr-test',
      faceObjectId: 'face-test', faceEnc: face.enc, faceCode: face.code));
    expect(fake.signQueries.length, 2);
    expect(fake.signQueries.first['faceCode'], 'FACE-CODE');
    expect(fake.signQueries.last['faceFailConfirmed'], '1');
    expect(fake.signQueries.last['faceFailCode'], '2');
    expect(fake.signQueries.first['faceEnc'], fake.signQueries.last['faceEnc']);
    fake.signQueries.clear();
    fake.signResponses.addAll(['faceFail_2', 'faceFail_2', 'success']);
    await expectLater(chaoxingSubmit(client, ChaoxingSignSubmission(activity: activity, enc: 'qr-test', faceObjectId: 'face-test')),
        throwsA(isA<ChaoxingFailure>().having((f) => f.code, 'code', ChaoxingFailureCode.faceRequired)));
    expect(fake.signQueries.length, 2);
  });

  test('验证码重发时使用最新 Cookie 和正文长度，已有 validate 被拒绝时不再调解题', () async {
    final fake = await FakeChaoxing.create();
    final session = await _client(fake);
    addTearDown(session.close);
    final requests = <http.Request>[];
    final client = ChaoxingClient(
      phoneNumber: session.phoneNumber,
      encryptedPassword: '',
      deviceCode: session.deviceCode,
      account: session.account,
      http: ChaoxingHttp(client: MockClient((request) async {
        requests.add(request);
        if (requests.length == 1) return http.Response('validate', 200, headers: {'set-cookie': 'ticket=second; Path=/'});
        return http.Response(requests.length == 2 ? 'success' : 'validate_again', 200);
      })),
    );
    addTearDown(client.close);
    client.http.cookies.save(Uri.parse(chaoxingSignUri), {'ticket': 'first'});
    await chaoxingSubmit(client, const ChaoxingSignSubmission(activity: _activity, signCode: '1234'), solveCaptcha: () async => 'proof +');
    expect(requests.first.headers['cookie'], 'ticket=first');
    expect(requests.last.headers['cookie'], 'ticket=second');
    expect(requests.last.body, '${requests.first.body}&validate=proof+%2B');
    expect(requests.last.contentLength, requests.last.bodyBytes.length);
    expect(requests.last.headers['content-length'], isNot('${requests.first.contentLength}'));
    await expectLater(
      chaoxingSubmit(client, const ChaoxingSignSubmission(activity: _activity, signCode: '1234', captchaValidate: 'old'),
          solveCaptcha: () async => fail('重复请求验证码')),
      throwsA(isA<ChaoxingFailure>().having((error) => error.code, 'code', ChaoxingFailureCode.captchaRequired)),
    );
    expect(requests, hasLength(3));
  });

  test('静态码与字段乱序可解析，静态码不做过期轮询', () async {
    final code = chaoxingParseQrCode('SIGNIN:Code=static&aid=501')!;
    expect(code.isStatic, isTrue);
    expect(code.activeId, 501);
    expect(chaoxingParseQrCode('SIGNIN:enc=dynamic&Code=rotate&aid=501')!.code, 'rotate');
    final fake = await FakeChaoxing.create();
    final client = await _client(fake);
    addTearDown(client.close);
    final count = fake.calls.length;
    expect(await chaoxingQrCodeExpired(client, code: code, activeId: 501), isNull);
    expect(fake.calls.length, count);
  });

  test('旧群聊无课程信息仍可定位群并用旧协议提交', () async {
    final parsed = chaoxingImActivityOf({'attachmentType': 15, 'att_chat_course': {'aid': 501, 'atype': 2, 'title': '合成群签到'}}, '合成群', chatId: '77')!;
    expect(parsed.legacy, isTrue);
    expect(parsed.chatId, '77');
    final fake = await FakeChaoxing.create();
    fake.preSignHtml = '<script>signstatus=0;</script>拍照签到';
    final client = await _client(fake);
    addTearDown(client.close);
    const activity = ChaoxingActivity(activeId: 501, courseId: 0, classId: 0, title: '合成群签到', subtitle: '',
      signType: ChaoxingSignType.photo, startTime: null, status: 1, userStatus: 0, ext: '', legacy: true, chatId: '77');
    final info = await chaoxingLegacyInfo(client, activity);
    expect(info.needPhoto, isTrue);
    expect(chaoxingPreSignRequestUri(activity: activity, account: client.account!).queryParameters['chatId'], '77');
    await chaoxingPreSign(client, activity);
    expect(fake.calls.where((c) => c.contains('/pptSign/analysis')), isEmpty);
    await chaoxingSubmit(client, const ChaoxingSignSubmission(activity: activity, objectId: 'synthetic-photo'));
    expect(fake.calls.last, 'GET mobilelearn.chaoxing.com/sign/stuSignajax');
    expect(fake.signQuery!['objectId'], 'synthetic-photo');
  });

  test('第三版凭据保存来源、冲突状态与账号设备信息，拒绝坏标记及尾部数据', () {
    final pack = ChaoxingCredentialPack(phoneNumber: '13800138000', encryptedPassword: 'synthetic', name: '同学甲',
      deviceCode: 'random-device', deviceCodeBound: false, deviceCodeReset: true,
      uniqueId: chaoxingUniqueId(), deviceModel: 'Pixel 8');
    final bytes = encodeChaoxingCredentialPack(pack);
    final decoded = decodeChaoxingCredentialPack(bytes);
    expect(decoded.deviceCodeReset, isTrue);
    expect(decoded.deviceCodeBound, isFalse);
    expect(decoded.uniqueId, pack.uniqueId);
    expect(decoded.deviceModel, pack.deviceModel);
    expect(() => decodeChaoxingCredentialPack([...bytes, 0]), throwsA(isA<ChaoxingFailure>()));
  });

  group('设备码恢复与迁移', () {
    late Directory directory;
    late ChaoxingStore store;
    late FakeChaoxing fake;
    late ChaoxingController controller;
    var disposed = false;
    setUp(() async {
      disposed = false;
      directory = await Directory.systemTemp.createTemp('chaoxing-upgrade-');
      store = await ChaoxingStore.open('${directory.path}/accounts.db');
      fake = await FakeChaoxing.create();
      fake.clientId = 'synthetic-device';
      controller = ChaoxingController(accounts: ChaoxingAccounts(store: store, vault: MemoryChaoxingVault(),
        device: FakeChaoxingDevice(oaidValue: 'synthetic-device-oaid'), transport: (cookies) => ChaoxingHttp(client: fake.client(), cookies: cookies)));
      await controller.signIn('13800138000', 'myPassword123');
      await controller.refresh();
    });
    tearDown(() async { if (!disposed) controller.dispose(); await store.close(); await directory.delete(recursive: true); });

    Future<void> sign() async => controller.signTarget(controller.signTargets().first, _activity,
      info: const ChaoxingActiveInfo(), inputs: const ChaoxingSignInputs(signCode: '1234'), solveCaptcha: (_, _) async => null, force: true);

    test('普通拍照签到的实际上传保留整幅画面，验证码续提不再上传', () async {
      final photo = picture.encodePng(picture.Image(width: 64, height: 48));
      final target = controller.signTargets().first..photoBytes = photo;
      fake.signResponses.addAll(['validate', 'success']);
      await controller.signTarget(
        target,
        _activity.change(signType: ChaoxingSignType.photo),
        force: true,
        info: const ChaoxingActiveInfo(needPhoto: true),
        inputs: const ChaoxingSignInputs(),
        solveCaptcha: (_, _) async => 'proof',
      );
      expect(fake.uploadBody, contains(String.fromCharCodes(chaoxingPrepareSignPhoto(photo))));
      expect(fake.calls.where((call) => call.endsWith('/upload')), hasLength(1));
      expect(fake.calls.where((call) => call.endsWith('/check-face-result')), isEmpty);
      expect(fake.signQueries.last, {...fake.signQueries.first, 'validate': 'proof'});
    });

    test('人脸校验续传和验证码分开，验证码续提只换 validate，不重取人脸或位置', () async {
      final target = controller.signTargets().first..faceObjectId = 'face-test';
      await store.putFaceImage(target.phoneNumber, target.faceObjectId!);
      var captchas = 0;
      final flow = ChaoxingSignFlow(controller.signFlow.context, decodeClientId: decodeSyntheticClientId);
      fake.signResponses.addAll(['checkFace_enc-next', 'faceFail_2', 'validate_ignore', 'success']);
      await flow.sign(
        target,
        _activity.change(signType: ChaoxingSignType.location),
        force: true,
        info: const ChaoxingActiveInfo(needFace: true),
        inputs: const ChaoxingSignInputs(location: ChaoxingLocation(latitude: 36.6, longitude: 117, address: '教学楼')),
        solveCaptcha: (_, _) async {
          captchas++;
          return 'answer &+=';
        },
      );
      expect(fake.calls.where((c) => c.endsWith('/check-face-result')), hasLength(2));
      expect(captchas, 1);
      expect(fake.signQueries, hasLength(4));
      final rejected = fake.signQueries[2];
      expect(rejected, containsPair('faceEnc', fake.faceEnc));
      expect(rejected, containsPair('faceCode', 'FACE-CODE'));
      expect(rejected, containsPair('faceFailConfirmed', '1'));
      expect(rejected, containsPair('enc2', 'enc-next'));
      expect(fake.signQueries.last, {...rejected, 'validate': 'answer &+='});
      final face = (await store.faceImages(target.phoneNumber)).single;
      expect(face.failedBefore, isFalse);
      expect(face.useCount, 1);
    });

    test('已有 validate 仍被要求验证就结束，不重复调用滑块或人脸校验', () async {
      final target = controller.signTargets().first..faceObjectId = 'face-test';
      var captchas = 0;
      final flow = ChaoxingSignFlow(controller.signFlow.context, decodeClientId: decodeSyntheticClientId);
      fake.signResponses.addAll(['validate', 'validate_next', 'success']);
      await expectLater(
        flow.sign(
          target,
          _activity.change(signType: ChaoxingSignType.location),
          force: true,
          info: const ChaoxingActiveInfo(needFace: true),
          inputs: const ChaoxingSignInputs(location: ChaoxingLocation(latitude: 36.6, longitude: 117, address: '教学楼')),
          solveCaptcha: (_, _) async {
            captchas++;
            return 'answer';
          },
        ),
        throwsA(isA<ChaoxingFailure>().having((error) => error.code, 'code', ChaoxingFailureCode.captchaRequired)),
      );
      expect(fake.calls.where((c) => c.endsWith('/check-face-result')), hasLength(1));
      expect(captchas, 1);
      expect(fake.signQueries, hasLength(2));
      expect(fake.signQueries.last, {...fake.signQueries.first, 'validate': 'answer'});
    });

    test('拒绝后换码一次、持久保存，重登与重新开会话仍用它', () async {
      final original = (await store.accounts()).single;
      fake.signResponses.addAll(['同一设备不允许重复签到', 'success']);
      await sign();
      final changed = (await store.accounts()).single;
      expect(changed.deviceCode, isNot(original.deviceCode));
      expect(changed.deviceCodeReset, isTrue);
      expect(changed.deviceCodeBound, isFalse);
      expect(fake.signQueries.map((q) => q['deviceCode']), [original.deviceCode, changed.deviceCode]);
      await controller.accounts.signIn(phoneNumber: original.phoneNumber, password: 'myPassword123');
      final client = (await controller.accounts.clientFor(original.phoneNumber))!;
      expect(client.deviceCode, changed.deviceCode);
      expect(client.http.uniqueId, original.uniqueId);
      client.close();
    });

    test('第二次仍冲突就停止，普通失败不换码', () async {
      fake.signResponses.addAll(['同一设备不允许重复签到', '同一设备不允许重复签到', 'success']);
      await expectLater(sign(), throwsA(isA<ChaoxingFailure>().having((f) => f.code, 'code', ChaoxingFailureCode.duplicateDevice)));
      expect(fake.signQueries.length, 2);
      final code = (await store.accounts()).single.deviceCode;
      fake.signResponses..clear()..add('服务端拒绝');
      await expectLater(sign(), throwsA(isA<ChaoxingFailure>()));
      expect((await store.accounts()).single.deviceCode, code);
      expect(fake.signQueries.length, 3);
    });

    test('后台资料刷新拿到旧快照也不能覆盖新码，账号设备标识彼此独立', () async {
      final old = (await store.accounts()).single;
      final client = (await controller.accounts.clientFor(old.phoneNumber))!;
      await controller.accounts.resetDeviceCode(client);
      await store.updateAccountDetails(old.change(schoolName: '合成单位'));
      expect((await store.accounts()).single.deviceCode, client.deviceCode);
      await fake.addUser('13900139000', 'myPassword123', name: '同学乙');
      await controller.accounts.signIn(phoneNumber: '13900139000', password: 'myPassword123');
      final other = (await controller.accounts.clientFor('13900139000'))!;
      expect(other.http.uniqueId, isNot(client.http.uniqueId));
      expect(other.http.profile.forDevice(other.http.uniqueId, other.http.deviceModel), isNot(client.http.profile.forDevice(client.http.uniqueId, client.http.deviceModel)));
      client.close(); other.close();
    });

    test('同账号并发恢复只保存一次新码', () async {
      final one = (await controller.accounts.clientFor('13800138000'))!;
      final two = (await controller.accounts.clientFor('13800138000'))!;
      await Future.wait([controller.accounts.resetDeviceCode(one), controller.accounts.resetDeviceCode(two)]);
      expect(one.deviceCode, two.deviceCode);
      expect((await store.accounts()).single.deviceCode, one.deviceCode);
      one.close(); two.close();
    });

    test('v10 升级保留设备码，新标识生成后重开稳定', () async {
      final original = (await store.accounts()).single;
      controller.dispose();
      disposed = true;
      await store.close();
      final db = await databaseFactory.openDatabase('${directory.path}/accounts.db');
      await db.execute('ALTER TABLE accounts DROP COLUMN unique_id');
      await db.execute('ALTER TABLE accounts DROP COLUMN device_model');
      await db.execute('ALTER TABLE accounts DROP COLUMN device_code_reset');
      await db.setVersion(10);
      await db.close();
      store = await ChaoxingStore.open('${directory.path}/accounts.db');
      final migrated = (await store.accounts()).single;
      expect(migrated.deviceCode, original.deviceCode);
      expect(migrated.deviceCodeReset, isFalse);
      final accounts = ChaoxingAccounts(store: store, vault: MemoryChaoxingVault());
      final first = (await accounts.clientFor(original.phoneNumber))!;
      final second = (await accounts.clientFor(original.phoneNumber))!;
      expect(first.http.uniqueId, isNotEmpty);
      expect(first.http.uniqueId, second.http.uniqueId);
      first.close(); second.close();
    });

    test('Cookie 异常 Expires 不抛 HttpException，且关闭客户端中断请求不二次回退或刷错误日志', () async {
      final parsed = ChaoxingCookieJar.parseSetCookie([
        'vc3=token_ok; Path=/; Expires=Invalid-Date-String',
        'stale=gone; Path=/; Max-Age=0',
      ]);
      expect(parsed['vc3'], 'token_ok');
      expect(parsed.containsKey('stale') && parsed['stale'] == null, isTrue);

      final logs = <String>[];
      final previousLog = campusLog;
      campusLog = logs.add;
      addTearDown(() => campusLog = previousLog);

      var calls = 0;
      late ChaoxingHttp transport;
      transport = ChaoxingHttp(
        client: MockClient((request) async {
          calls++;
          transport.close();
          throw http.ClientException('closed', request.url);
        }),
      );
      await expectLater(
        transport.get(Uri.parse('https://mobilelearn.chaoxing.com/v2/apis/active/student/activelist?fid=0&courseId=1&classId=2')),
        throwsA(isA<ChaoxingFailure>()),
      );
      expect(calls, 1, reason: '客户端已关闭时不再向原站发起二次回退请求');
      expect(logs.where((line) => line.startsWith('[Chaoxing] action=http')), isEmpty);
    });
  });
}

Future<ChaoxingClient> _client(FakeChaoxing fake) async {
  // 此辅助只开协议会话，合成账号不会访问真实学习通。
  final transport = ChaoxingHttp(client: fake.client());
  return ChaoxingClient.signIn(http: transport, phoneNumber: '13800138000', password: 'myPassword123');
}
