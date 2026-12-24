import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:superxd/toolbox/chaoxing/chaoxing_device.dart';
import 'package:superxd/toolbox/chaoxing/chaoxing_http.dart';

void main() {
  final login = Uri.parse('https://passport2.chaoxing.com/fanyalogin');
  final sso = Uri.parse('https://sso.chaoxing.com/apis/login/userLogin4Uname.do');
  final original = Uri.parse('https://mobilelearn.chaoxing.com/test');
  final routed = Uri.parse('https://data-xxt.aichaoxing.com/test');
  final other = Uri.parse('https://example.org/test');

  test('登录和用户信息各自的站点 Cookie 不外发，签到新线路和原站共享同一份', () async {
    final requests = <http.Request>[];
    final transport = ChaoxingHttp(
      client: MockClient((request) async {
        requests.add(request);
        final header = switch (request.url.host) {
          'passport2.chaoxing.com' => '_uid=demo; DoMaIn=.CHAOXING.COM, JSESSIONID=passport; Path=/, route=one; Domain=passport2.chaoxing.com',
          'sso.chaoxing.com' => 'fid=unit; Domain=chaoxing.com, JSESSIONID=sso; Path=/, route=two; Path=/',
          _ => 'ticket=local; Path=/',
        };
        return http.Response('', 200, headers: {'set-cookie': header});
      }),
    );
    addTearDown(transport.close);
    await transport.postForm(login, '');
    await transport.get(sso);
    await transport.get(original);
    expect(requests[1].headers['Cookie'], '_uid=demo');
    expect(requests.last.url, routed);
    expect(requests.last.headers['Cookie'], '_uid=demo; fid=unit');
    final jar = transport.cookies;
    expect(jar.session, {'_uid': 'demo', 'fid': 'unit'});
    expect(jar.load(login), {...jar.session, 'JSESSIONID': 'passport', 'route': 'one'});
    expect(jar.load(sso), {...jar.session, 'JSESSIONID': 'sso', 'route': 'two'});
    expect(jar.load(routed), {...jar.session, 'ticket': 'local'});
    expect(jar.load(original), jar.load(routed));
    jar.save(routed, ChaoxingCookieJar.parseSetCookie(['ticket=updated; Domain=data-xxt.aichaoxing.com']));
    expect(jar.load(original)['ticket'], 'updated');
    expect(jar.load(login), isNot(contains('ticket')));
    expect(jar.load(other), isEmpty);
  });

  test('账号键没有 Domain 也只归站点，域更新清掉同名旧值，其他域不受影响', () {
    final jar = ChaoxingCookieJar(session: {'_uid': 'previous'});
    void save(Uri url, List<String> headers) => jar.save(url, ChaoxingCookieJar.parseSetCookie(headers));
    save(login, ['fid=one; Path=/', 'vc3=only; Domain=.passport2.chaoxing.com']);
    expect(jar.session, isEmpty);
    save(sso, ['fid=two']);
    save(routed, ['fid=three']);
    save(other, ['fid=four', 'fid=foreign; Domain=chaoxing.com']);
    expect(jar.load(original)['fid'], 'three');
    save(sso, ['fid=shared; Domain=chaoxing.com']);
    for (final url in [login, sso, original, routed]) {
      expect(jar.load(url)['fid'], 'shared');
    }
    expect(jar.load(other)['fid'], 'four');
    save(original, ['fid=gone; Max-Age=0']);
    expect(jar.load(original)['fid'], 'shared');
    save(routed, ['fid=gone; Max-Age=0; Domain=.chaoxing.com']);
    expect(jar.load(sso), isEmpty);
    expect(jar.load(login), {'vc3': 'only'});
  });

  test('同一回复的重名 Cookie 保留各自作用域，更新身份后不再带站点旧值', () {
    final jar = ChaoxingCookieJar();
    jar.save(sso, ChaoxingCookieJar.parseSetCookie(['key=domain; Domain=chaoxing.com', 'key=local']));
    expect(jar.load(original), {'key': 'domain'});
    expect(jar.load(sso), {'key': 'local'});
    jar.save(original, ChaoxingCookieJar.parseSetCookie(['key=updated; Domain=chaoxing.com']));
    expect(jar.load(sso), {'key': 'updated'});
  });

  test('到期瞬间停止发送，Max-Age 优先，切换单位和从安全存储恢复都不延长有效期', () {
    var now = DateTime.utc(2026, 12, 24);
    final jar = ChaoxingCookieJar(now: () => now);
    final past = HttpDate.format(now.subtract(const Duration(days: 1)));
    final future = HttpDate.format(now.add(const Duration(seconds: 10)));
    jar.save(
      original,
      ChaoxingCookieJar.parseSetCookie([
        'fid=one; Max-Age=5; Domain=chaoxing.com; Expires=$past',
        'ticket=one; Expires=$future',
        'flag=two; Max-Age=-1; Expires=$future',
        'shared=three; Domain=.chaoxing.com; Expires=$future',
        'stay=four; Domain=.chaoxing.com',
      ], now: now),
    );
    jar.set('fid', 'two');
    final snapshot = jar.snapshot;
    expect(jar.load(routed), {'fid': 'two', 'ticket': 'one', 'shared': 'three', 'stay': 'four'});
    now = now.add(const Duration(seconds: 5));
    expect(jar.load(original), {'ticket': 'one', 'shared': 'three', 'stay': 'four'});
    expect(jar['fid'], isNull);
    final reopened = ChaoxingCookieJar(now: () => now, session: snapshot);
    expect(reopened.load(original), {'shared': 'three', 'stay': 'four'});
    now = now.add(const Duration(seconds: 5));
    expect(jar.load(routed), {'stay': 'four'});
    expect(reopened.session, {'stay': 'four'});
    expect(reopened.load(original), reopened.session);
  });

  test('新线路返回 404 或只读请求断网回退时，重新加载仍有效的最新 Cookie', () async {
    for (final disconnected in [false, true]) {
      var now = DateTime.utc(2026, 12, 24);
      final jar = ChaoxingCookieJar(now: () => now);
      jar.save(original, ChaoxingCookieJar.parseSetCookie(['ticket=one; Max-Age=1', 'key=old; Domain=chaoxing.com'], now: now));
      final requests = <http.Request>[];
      final transport = ChaoxingHttp(
        cookies: jar,
        client: MockClient((request) async {
          requests.add(request);
          if (requests.length == 1) {
            now = now.add(const Duration(seconds: 1));
            jar.save(sso, ChaoxingCookieJar.parseSetCookie(['key=new; Domain=chaoxing.com'], now: now));
            if (disconnected) throw const SocketException('offline');
            return http.Response('', 404);
          }
          return http.Response('', 200);
        }),
      );
      addTearDown(transport.close);
      await transport.get(original);
      expect(requests.map((request) => request.url), [routed, original]);
      expect(requests.first.headers['Cookie'], 'key=old; ticket=one');
      expect(requests.last.headers['Cookie'], 'key=new');
    }
  });

  test('恢复旧会话只接收已知身份键，过期信息损坏时丢弃对应 Cookie', () {
    final jar = ChaoxingCookieJar(session: {'_uid': 'demo', 'JSESSIONID': 'passport', 'route': 'sso'});
    expect(jar.load(routed), {'_uid': 'demo'});
    jar.restore({...jar.snapshot, ':_uid': 'invalid'});
    expect(jar.session, isEmpty);
  });

  test('华理在线预设和带账号机型的 UA 一致', () {
    final profile = ChaoxingClientProfile.presets.singleWhere((item) => item.label == '华理在线');
    expect(profile.packageName, 'com.chaoxing.hualionline');
    const product = 'com.chaoxing.hualionline/ChaoXingStudy_1000199_5.2.4_android_phone_854_81';
    expect(profile.userAgent, contains(product));
    expect(profile.forDevice('example-id', 'ModelDemo'), contains('(device:ModelDemo) Language/zh_CN $product (@Kalimdor)_example-id'));
    Map<String, Object?> info(Map<String, String> facts) =>
        chaoxingDeviceInfo(ChaoxingDeviceFacts.fromMap(facts), packageName: profile.packageName, now: DateTime.utc(2026));
    final fallback = info({});
    expect(fallback['app_ver'], '5.2.4');
    expect(fallback['versionCode'], '854');
    final installed = info({'appVersionName': '5.2.5', 'appVersionCode': '855'});
    expect(installed['app_ver'], '5.2.5');
    expect(installed['versionCode'], '855');
  });
}
