import 'dart:async';
import 'dart:convert';

import 'package:enough_convert/enough_convert.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import 'package:superxd/edu/kingo_adapter.dart';
import 'package:superxd/domain/campus_log.dart';
import 'package:superxd/edu/kingo_client.dart';
import 'package:superxd/gateway/edu_campus_gateway.dart';
import 'package:superxd/local/app_database.dart';
import 'package:superxd/domain/schedule_store.dart';

void main() {
  test('合法空课表可读取，陌生HTML和HTTP错误不可当空课表', () async {
    for (final body in ['<h1>学生个人课表</h1><p>课程门数：0</p>', '<h1>学生个人课表</h1><p>暂无课程信息</p><tbody></tbody>', '<html><body><h1>学生个人课表</h1><center>没有检索到记录!</center></body></html>']) {
      final client = KingoClient(client: MockClient((_) async => http.Response(body, 200, headers: {'content-type': 'text/html; charset=utf-8'})));
      expect((await client.fetchSchedule(xn: '2026', xq: '1', userCode: 'test')).courses, isEmpty);
    }
    final unknown = KingoClient(client: MockClient((_) async => http.Response('系统维护', 200, headers: {'content-type': 'text/html; charset=utf-8'})));
    await expectLater(unknown.fetchSchedule(xn: '2026', xq: '1', userCode: 'test'), throwsA(isA<KingoCallException>().having((error) => error.failure.code, 'code', 'UPSTREAM_FORMAT')));
    final failed = KingoClient(client: MockClient((_) async => http.Response('server unavailable', 500)));
    await expectLater(failed.fetchSchedule(xn: '2026', xq: '1', userCode: 'test'), throwsA(isA<KingoCallException>().having((error) => error.failure.code, 'code', 'UPSTREAM_HTTP')));
  });

  test('带课表标题的权限错误不生成空版本覆盖已有教务课表', () async {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
    final db = await AppDatabase.openMemory();
    await db.writeSession(const SavedSession(loginId: 'test', displayName: '', className: '', cookieJson: '{"cookies":{},"userCode":"test"}', savedAt: 'stamp'));
    var body = '<h1>学生个人课表</h1><tbody><tr><td colspan="12">没有访问权限，请联系管理员</td></tr></tbody>';
    final client = KingoClient(client: MockClient((_) async => http.Response(body, 200, headers: {'content-type': 'text/html; charset=utf-8'})));
    final gateway = EduCampusGateway(database: db, adapter: KingoAdapter(client: client));
    const term = TermRef(xn: '2026', xq: '0');
    final original = [CourseRecord(courseCode: 'C1', courseName: '不能丢的课程', sectionId: 'S1', credit: 1, teacherName: '', meetings: [])];
    await gateway.commitScheduleSync(term, original, confirm: false);
    final denied = await gateway.syncSchedule(term);
    expect(denied.error?.code, 'UPSTREAM_FORMAT');
    expect((await gateway.readSchedule(const ScheduleScope.term(term))).data!.courses.single.courseName, '不能丢的课程');
    expect((await gateway.listScheduleRevisions(term)).data, hasLength(1));
    body = '<h1>学生个人课表</h1><tbody><tr><td colspan="12">没有课程记录</td></tr></tbody>';
    expect((await gateway.syncSchedule(term)).ok, isTrue);
    expect((await gateway.readSchedule(const ScheduleScope.term(term))).data!.courses, isEmpty);
    expect((await gateway.listScheduleRevisions(term)).data, hasLength(2));
    await db.close();
  });

  test('登录失效页和重定向被明确识别', () async {
    for (final response in [
      http.Response('<form action="/cas/logon.action">登录</form>', 200, headers: {'content-type': 'text/html; charset=utf-8'}),
      http.Response('', 302, headers: {'location': '/cas/login.action'}),
    ]) {
      final client = KingoClient(client: MockClient((_) async => response));
      await expectLater(client.fetchSchedule(xn: '2026', xq: '0', userCode: 'test'), throwsA(isA<KingoCallException>().having((error) => error.failure.code, 'code', 'SESSION_EXPIRED')));
    }
  });

  // 11-18 用户诊断包：会话失效时学期下拉回「凭证已失效」的脚本（不是 JSON），要报会话失效、交给上层自动重登，不能当格式错误。
  test('学期下拉回「凭证已失效」报会话失效；回别的非 JSON 才是格式错误', () async {
    KingoClient client(String dropBody) => KingoClient(client: MockClient((request) async => request.url.path.endsWith('SchoolTimetable.jsp')
        ? http.Response('<html>公开课表</html>', 200, headers: {'content-type': 'text/html; charset=utf-8'})
        : http.Response(dropBody, 200, headers: {'content-type': 'text/html; charset=utf-8'})));
    const expired = "<script>alert('温馨提示：凭证已失效，请重新登录!');window.top.location.href='/';</script>";
    await expectLater(client(expired).listTerms(), throwsA(isA<KingoCallException>().having((error) => error.failure.code, 'code', 'SESSION_EXPIRED')));
    await expectLater(client('<html>维护中</html>').listTerms(), throwsA(isA<FormatException>()));
    final ok = await client('[{"code":"2026-0","name":"2026-2027学年第一学期"}]').listTerms();
    expect(ok.terms, isNotEmpty);
  });

  test('作息明确未设置才是empty，未知内容拒绝', () async {
    final empty = KingoClient(client: MockClient((_) async => http.Response('未设置作息时间', 200, headers: {'content-type': 'text/html; charset=utf-8'})));
    expect((await empty.fetchBells(xn: '2026', xq: '0')).empty, isTrue);
    final bad = KingoClient(client: MockClient((_) async => http.Response('维护中', 200, headers: {'content-type': 'text/html; charset=utf-8'})));
    await expectLater(bad.fetchBells(xn: '2026', xq: '0'), throwsFormatException);
  });

  test('超时覆盖响应体，不只覆盖headers，发送取消信号', () async {
    final transport = _BodyStalls();
    final client = KingoClient(client: transport, requestTimeout: const Duration(milliseconds: 20));
    await expectLater(client.fetchSchedule(xn: '2026', xq: '0', userCode: 'test'), throwsA(isA<TimeoutException>()));
    await transport.aborted.future.timeout(const Duration(seconds: 1));
    await transport.body.close();
  });

  test('数据查询在任意窗口内至多配额次，超出的排到窗口之后，其他请求不排队', () async {
    final sent = <(String, Duration)>[];
    final watch = Stopwatch()..start();
    final client = KingoClient(dataQuota: 2, dataWindow: const Duration(milliseconds: 300), client: MockClient((request) async {
      sent.add((request.url.path, watch.elapsed));
      return http.Response('<h1>学生个人课表</h1><p>课程门数：0</p>', 200, headers: {'content-type': 'text/html; charset=utf-8'});
    }));
    await Future.wait([
      for (var round = 0; round < 3; round++) client.fetchSchedule(xn: '2026', xq: '0', userCode: 'test'),
      client.fetchCaptcha(),
    ]);
    final data = [for (final (path, at) in sent) if (path.contains('_data')) at];
    final other = [for (final (path, at) in sent) if (!path.contains('_data')) at];
    expect(data, hasLength(3));
    expect(data[2] - data[0], greaterThanOrEqualTo(const Duration(milliseconds: 280)));
    expect(other.single, lessThan(data[2]));
  });

  // [人工决策-2026-11-16 17:26:21] 成绩导出接口实测不限流，不进数据查询的排队（配额 1、窗口 5 秒时连查两学期也不用等）。
  test('成绩走导出接口不排队；查询页与公开课表页一个会话只取一次，重新登录后重取', () async {
    final sent = <String>[];
    final client = KingoClient(dataQuota: 1, dataWindow: const Duration(seconds: 5), client: MockClient((request) async {
      sent.add(request.url.path);
      if (request.url.path.endsWith('/xscj.stuckcj.jsp')) return http.Response('<input id="rxnj" value="2025"><input id="nj" value="2025">', 200, headers: {'content-type': 'text/html; charset=utf-8'});
      if (request.url.path.endsWith('SchoolTimetable.show.jsp')) return http.Response('作息时间 未设置作息时间', 200, headers: {'content-type': 'text/html; charset=utf-8'});
      if (request.url.path.endsWith('/cas/logon.action')) return http.Response('{"status":"0","message":"密码错误"}', 200, headers: {'content-type': 'application/json'});
      if (request.url.path.endsWith('/cas/login.action')) return http.Response('_ssessionid = "s"', 200);
      if (request.url.path.endsWith('/frame/homepage')) return http.Response('x', 200);
      return http.Response('<p>学生成绩</p><p>没有检索到记录!</p>', 200, headers: {'content-type': 'text/html; charset=utf-8'});
    }));
    final watch = Stopwatch()..start();
    for (final xq in ['0', '1']) {
      final form = await client.fetchGradeForm();
      await client.fetchGrades(xn: '2025', xq: xq, rxnj: form.rxnj, nj: form.nj);
      await client.fetchBells(xn: '2025', xq: xq);
    }
    expect(watch.elapsed, lessThan(const Duration(seconds: 2)));
    expect(sent.where((path) => path.endsWith('/xscj.stuckcj.jsp')), hasLength(1));
    expect(sent.where((path) => path.endsWith('/SchoolTimetable.jsp')), hasLength(1));
    expect(sent.where((path) => path.endsWith('/xscj.stuckcj_data_exp.jsp')), hasLength(4));
    expect(sent.where((path) => path.endsWith('/xscj.stuckcj_data.jsp')), isEmpty);
    await client.login('u', 'p');
    sent.clear();
    await client.fetchGradeForm();
    await client.fetchBells(xn: '2025', xq: '0');
    expect(sent, ['/student/xscj.stuckcj.jsp', '/public/SchoolTimetable.jsp', '/public/SchoolTimetable.show.jsp']);
    client.dispose();
  });

  test('教务整个不回应时按无进展超时放弃，不等满总时限', () async {
    final client = KingoClient(client: MockClient((_) => Completer<http.Response>().future), idleTimeout: const Duration(milliseconds: 30));
    final watch = Stopwatch()..start();
    await expectLater(client.fetchCaptcha(), throwsA(isA<TimeoutException>().having((error) => error.message, 'message', '教务请求超时')));
    expect(watch.elapsed, lessThan(const Duration(seconds: 2)));
  });

  test('排队中的数据查询被取消后立即结束且不再发出', () async {
    final transport = _CountingClient();
    final client = KingoClient(dataQuota: 1, dataWindow: const Duration(seconds: 5), client: transport);
    await client.fetchSchedule(xn: '2026', xq: '0', userCode: 'test');
    final watch = Stopwatch()..start();
    final queued = client.fetchSchedule(xn: '2026', xq: '0', userCode: 'test');
    client.cancelRequests();
    await expectLater(queued, throwsA(isA<http.RequestAbortedException>()));
    expect(watch.elapsed, lessThan(const Duration(seconds: 1)));
    expect(transport.sent, 1);
  });

  test('跳转教务频率限制页报RATE_LIMITED，不当作登录失效', () async {
    final client = KingoClient(client: MockClient((_) async => http.Response('', 302, headers: {'location': 'http://42.247.18.146/frame/errors/406.jsp'})));
    await expectLater(client.fetchSchedule(xn: '2026', xq: '0', userCode: 'test'), throwsA(isA<KingoCallException>().having((error) => error.failure.code, 'code', 'RATE_LIMITED')));
  });

  test('500与畸形回包不会覆盖已有版本或清空会话', () async {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
    final db = await AppDatabase.openMemory();
    await db.writeSession(const SavedSession(loginId: 'test', displayName: '', className: '', cookieJson: '{"cookies":{},"userCode":"test"}', savedAt: 'stamp'));
    final transport = MockClient((_) async => http.Response('server unavailable', 500));
    final gateway = EduCampusGateway(database: db, adapter: KingoAdapter(client: KingoClient(client: transport)));
    const term = TermRef(xn: '2026', xq: '0');
    final saved = await gateway.saveScheduleRevision(term, [], '原始本地记录', expectedRevisionId: null);
    final result = await gateway.syncSchedule(term);
    expect(result.error?.code, 'UPSTREAM_HTTP');
    expect((await gateway.listScheduleRevisions(term)).data!.single.id, saved.data!.id);
    expect((await db.readSession())?.loginId, 'test');
    await db.close();
  });

  test('登录后跳转给的地址不同源：不发出、报格式错误', () async {
    final sent = <Uri>[];
    final client = KingoClient(client: MockClient((request) async {
      sent.add(request.url);
      return switch (request.url.path) {
        '/cas/login.action' => http.Response('var _ssessionid = "S1";', 200),
        '/frame/homepage' => http.Response(request.url.query.contains('Deskey') ? 'k1' : '20261110', 200),
        '/cas/logon.action' => http.Response(jsonEncode({'status': '200', 'message': '', 'result': 'http://evil.example/frame/homes.action'}), 200),
        _ => http.Response('', 200),
      };
    }));
    await expectLater(client.login('合成学号', 'secret'), throwsA(isA<FormatException>().having((error) => error.message, 'message', '教务返回了非同源地址')));
    expect(sent.where((url) => url.host == 'evil.example'), isEmpty);
    expect(sent.last.path, '/cas/logon.action');
  });

  test('取消后迟到的响应不改写 cookie：在途请求立即结束，响应回来了也丢弃', () async {
    final gate = Completer<http.Response>();
    final started = Completer<void>();
    final client = KingoClient(client: MockClient((request) {
      if (!started.isCompleted) started.complete();
      return gate.future;
    }));
    client.jar['JSESSIONID'] = 'old';
    final pending = client.fetchCaptcha();
    final assertion = expectLater(pending, throwsA(isA<http.RequestAbortedException>()));
    await started.future;
    final watch = Stopwatch()..start();
    client.cancelRequests();
    await assertion;
    expect(watch.elapsed, lessThan(const Duration(seconds: 1)), reason: '底层不理会中断也不等响应');
    gate.complete(http.Response.bytes([1, 2], 200, headers: {'set-cookie': 'JSESSIONID=late; Path=/', 'content-type': 'image/jpeg'}));
    await pumpEventQueue();
    expect(client.jar, {'JSESSIONID': 'old'});
  });

  test('取消信号与迟到响应同时到：响应先到也按已取消丢弃', () async {
    late KingoClient client;
    client = KingoClient(client: MockClient((request) async {
      client.cancelRequests();
      return http.Response('<h1>学生个人课表</h1><p>课程门数：0</p>', 200, headers: {'set-cookie': 'JSESSIONID=late', 'content-type': 'text/html; charset=utf-8'});
    }));
    await expectLater(client.fetchSchedule(xn: '2026', xq: '0', userCode: 'test'), throwsA(isA<http.RequestAbortedException>()));
    expect(client.jar, isEmpty);
  });

  test('响应已经读完、交回之前被取消：照样按已取消丢弃，不改写 cookie', () async {
    late KingoClient client;
    final previous = campusLog;
    addTearDown(() {
      campusLog = previous;
      campusDiagnostics = false;
    });
    // 内核读完响应、记请求记录的那一刻取消：内核已经拿到结果，只剩教务客户端自己的代次核对挡住它。
    campusDiagnostics = true;
    campusLog = (line) {
      if (line.startsWith('[Http]')) client.cancelRequests();
    };
    client = KingoClient(client: MockClient((_) async => http.Response('<h1>学生个人课表</h1><p>课程门数：0</p>', 200, headers: {'set-cookie': 'JSESSIONID=late', 'content-type': 'text/html; charset=utf-8'})));
    await expectLater(client.fetchSchedule(xn: '2026', xq: '0', userCode: 'test'), throwsA(isA<http.RequestAbortedException>()));
    expect(client.jar, isEmpty);
  });

  test('dispose 之后拒绝发起请求，什么也不发', () async {
    var sent = 0;
    final client = KingoClient(client: MockClient((_) async {
      sent++;
      return http.Response('', 200);
    }));
    client.dispose();
    await expectLater(client.fetchCaptcha(), throwsA(isA<http.RequestAbortedException>()));
    expect(sent, 0);
  });

  test('成绩之外的页面也有响应上限：超了报格式错误，网关保留原数据', () async {
    expect(KingoClient.pageLimit, 4 * 1024 * 1024);
    final client = KingoClient(client: MockClient.streaming((request, body) async {
      await body.drain<void>();
      return http.StreamedResponse(Stream.fromIterable([List.filled(KingoClient.pageLimit, 0x20), utf8.encode('多')]), 200, headers: {'content-type': 'text/html; charset=utf-8'});
    }));
    await expectLater(client.fetchSchedule(xn: '2026', xq: '0', userCode: 'test'), throwsA(isA<FormatException>().having((error) => error.message, 'message', '教务响应超过容量上限')));
  });

  test('超时报 TimeoutException（网关按它报连接超时）', () async {
    final client = KingoClient(client: MockClient((_) => Completer<http.Response>().future), requestTimeout: const Duration(milliseconds: 20));
    await expectLater(client.fetchCaptcha(), throwsA(isA<TimeoutException>().having((error) => error.message, 'message', '教务请求超时')));
  });

  test('页面声明 GB 系字符集时按 GBK 解码', () async {
    final client = KingoClient(client: MockClient((_) async => http.Response.bytes(gbk.encode('<h1>学生个人课表</h1><p>课程门数：0</p>'), 200, headers: {'content-type': 'text/html; charset=GBK'})));
    expect((await client.fetchSchedule(xn: '2026', xq: '0', userCode: 'test')).courses, isEmpty);
  });
}

// 调用send即计数（早于任何await），用来区分“排队中取消”与“发出后取消”。
class _CountingClient extends http.BaseClient {
  int sent = 0;
  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) {
    sent++;
    return Future.value(http.StreamedResponse(Stream.value(utf8.encode('<h1>学生个人课表</h1><p>课程门数：0</p>')), 200, headers: {'content-type': 'text/html; charset=utf-8'}));
  }
}

class _BodyStalls extends http.BaseClient {
  final body = StreamController<List<int>>();
  final aborted = Completer<void>();
  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) async {
    final abortable = request as http.AbortableRequest;
    unawaited(abortable.abortTrigger!.then((_) => aborted.complete()));
    return http.StreamedResponse(body.stream, 200);
  }
}
