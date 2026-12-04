import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

import 'package:superxd/domain/edu_adapter.dart';
import 'package:superxd/domain/schedule_store.dart';
import 'package:superxd/domain/school_profile.dart';
import 'package:superxd/edu/kingo_adapter.dart';
import 'package:superxd/edu/kingo_client.dart';

const _school = SchoolProfile(id:'synthetic.kingo',name:'合成学院',adapterId:'builtin.kingo',origin:'https://synthetic.example',options:{'userAgent':'Synthetic-UA','dataQuota':20,'dataWindowMs':10000,'bellsSchoolName':'合成学院'});

void main() {
  test('真实青果客户端和合成页面覆盖登录、验证码、学期、课表、成绩、作息，调用数不增加',()async {
    final requests=<http.Request>[];
    var captcha=true;
    final client=KingoClient(school:_school,client:MockClient((request)async{
      requests.add(request);
      String body='';
      final path=request.url.path;
      if(path.endsWith('/cas/login.action'))body='var _ssessionid="S";';
      if(request.url.queryParameters['method']=='getTempDeskey')body='a1b2c3d4e5f6a7b8';
      if(request.url.queryParameters['method']=='getTempNowtime')body='1790000000000';
      if(path.endsWith('/cas/logon.action'))body=captcha?'{"status":"401","message":"验证码"}':'{"status":"200","result":"/frame/homes.action"}';
      if(path.endsWith('/cas/genValidateCode'))return http.Response.bytes([1,2,3],200,headers:{'content-type':'image/png'});
      if(path.endsWith('SetMainInfo.jsp'))body="G_USER_CODE='internal';_currentXn='2026';_currentXq='0';_loginid='A';";
      if(path.endsWith('SchoolTimetable.jsp'))body='<input id="xn" value="2026"><input id="xq_m" value="0">';
      if(path.endsWith('getDropLists.action'))body='[{"code":"2026-0","name":"2026-2027学年第一学期"}]';
      if(path.contains('xkjg.ckdgxsxdkchj_data'))body='<h1>学生个人课表</h1><p>课程门数：0</p>';
      if(path.endsWith('xscj.stuckcj.jsp'))body='<input id="rxnj" value="2026"><input id="nj" value="2026">';
      if(path.endsWith('xscj.stuckcj_data_exp.jsp'))body='<p>学生成绩</p><p>没有检索到记录!</p>';
      if(path.endsWith('SchoolTimetable.show.jsp'))body='<h1>合成学院2026-2027学年第一学期作息时间</h1><table><tr><td>上午</td><td>1</td><td>08:00</td><td>08:45</td></tr></table>';
      return http.Response(body,200,headers:{'content-type':'text/html; charset=utf-8'});
    }));
    final adapter=KingoAdapter(school:_school,client:client);addTearDown(adapter.dispose);
    expect((await adapter.login('A','synthetic')).captcha!.imageBase64,base64Encode([1,2,3]));
    expect(adapter.canRefreshCaptcha,true);
    expect((await adapter.refreshCaptcha()).contentType,'image/png');
    captcha=false;requests.clear();
    final logged=await adapter.login('A','synthetic',captcha:'0000');
    expect(logged.loginId,'A');
    expect(requests,hasLength(9));
    expect(logged.current!.id,'2026-0');
    final snapshot=adapter.exportSession();expect((jsonDecode(snapshot) as Map)['userCode'],'internal');
    adapter.clearSession();adapter.restoreSession(snapshot);
    final listed=await adapter.listTerms();expect(listed.terms.single.id,'2026-0');
    final term=adapter.term(const TermRef(xn:'2026',xq:'0'));
    expect((await adapter.fetchSchedule(term)).empty,true);
    final grades=await adapter.fetchGrades(term);expect(grades.effective.empty,true);expect(grades.original!.empty,true);
    final bells=await adapter.fetchBells(term);expect(bells.periods.single.start,'08:00');expect(bells.termLabel,'2026-2027学年第一学期作息时间');
    expect(adapter.matchesGradeTerm('2026-2027 学年第一学期',term),true);
    expect(adapter.matchesGradeTerm('2026-2027学年第二学期',term),false);
    expect(requests.every((r)=>r.url.origin==_school.origin),true);
    expect(requests.every((r)=>r.headers['User-Agent']=='Synthetic-UA'),true);
    expect(requests.where((r)=>r.url.path.endsWith('xscj.stuckcj_data_exp.jsp')),hasLength(2));
    expect(requests.where((r)=>r.url.path.endsWith('xscj.stuckcj_data.jsp')),isEmpty);
  });
  test('会话失效与限流经适配变成公开协议异常',()async{
    for(final pair in [('请重新登录',200,EduFailure.sessionExpired),('',302,EduFailure.rateLimited)]){
      final adapter=KingoAdapter(client:KingoClient(client:MockClient((request)async=>http.Response(pair.$1,pair.$2,headers:pair.$2==302?{'location':'/frame/errors/406.jsp'}:{'content-type':'text/html; charset=utf-8'}))));
      adapter.restoreSession('{"userCode":"internal"}');
      await expectLater(adapter.fetchSchedule(adapter.term(const TermRef(xn:'2026',xq:'0'))),throwsA(isA<EduAdapterException>().having((e)=>e.failure,'failure',pair.$3)));
      adapter.dispose();
    }
  });

  test('带 /jwweb 基础路径时，登录跳转的根相对与相对地址都不重复拼基础路径', () async {
    const subSchool = SchoolProfile(
      id: 'synthetic.sub',
      name: '合成学院',
      adapterId: 'builtin.kingo',
      origin: 'https://jw.example.edu/jwweb',
    );
    for (final redirect in ['/jwweb/frame/homes.action', 'frame/homes.action']) {
      final seen = <http.Request>[];
      final adapter = KingoAdapter(
        school: subSchool,
        client: KingoClient(
          school: subSchool,
          client: MockClient((request) async {
            seen.add(request);
            final p = request.url.path;
            var body = '';
            if (p == '/jwweb/cas/login.action') body = 'var _ssessionid="S";';
            if (request.url.queryParameters['method'] == 'getTempDeskey') body = 'a1b2c3d4e5f6a7b8';
            if (request.url.queryParameters['method'] == 'getTempNowtime') body = '1790000000000';
            if (p == '/jwweb/cas/logon.action') body = '{"status":"200","result":"$redirect"}';
            if (p == '/jwweb/frame/home/js/SetMainInfo.jsp') {
              body = "G_USER_CODE='internal';_currentXn='2026';_currentXq='0';_loginid='A';";
            }
            if (p == '/jwweb/public/SchoolTimetable.jsp') {
              body = '<input id="xn" value="2026"><input id="xq_m" value="0">';
            }
            if (p == '/jwweb/frame/droplist/getDropLists.action') {
              body = '[{"code":"2026-0","name":"2026-2027学年第一学期"}]';
            }
            return http.Response(body, 200, headers: {'content-type': 'text/html; charset=utf-8'});
          }),
        ),
      );
      addTearDown(adapter.dispose);
      final logged = await adapter.login('A', 'synthetic');
      expect(logged.loginId, 'A');
      expect(
        seen.any((r) => r.url.path == '/jwweb/frame/homes.action'),
        isTrue,
        reason: 'redirect=$redirect 应请求 /jwweb/frame/homes.action',
      );
      expect(seen.any((r) => r.url.path.contains('/jwweb/jwweb/')), isFalse);
      final infoReq = seen.firstWhere((r) => r.url.path.endsWith('SetMainInfo.jsp'));
      expect(infoReq.headers['Referer'], 'https://jw.example.edu/jwweb/frame/homes.action');
    }
  });
}
