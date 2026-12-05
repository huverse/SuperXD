import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:superxd/domain/edu_adapter.dart';
import 'package:superxd/domain/school_profile.dart';
import 'package:superxd/edu/edu_plugin_package.dart';
import 'package:superxd/edu/script_adapter.dart';

import 'edu_plugin_manifest_test.dart' show sampleManifest;
import 'edu_plugin_package_test.dart' show packageBytes;

const school = SchoolProfile(
  id: 'synthetic',
  name: '合成学校',
  adapterId: 'io.github.synthetic.kingo',
  origin: 'https://jw.example.edu',
);
void main() {
  test('ScriptAdapter 登录、会话跨方法和已登记错误码', () async {
    final adapter = ScriptAdapter(
      school: school,
      plugin: readEduPluginPackage(
        packageBytes(
          script: '''defineAdapter({
      login:()=>{sxd.session.set('value','kept');return {status:'ok',loginId:'synthetic',terms:[{id:'2026-0',year:'2026',name:'合成学期'}],currentTermId:'2026-0'};},
      profile:()=>({loginId:sxd.session.get('value')}),terms:()=>{throw sxd.fail('RATE_LIMITED','合成限流');}
    });''',
        ),
        appBuild: 51,
      ),
    );
    addTearDown(adapter.dispose);
    expect(
      (await adapter.login('synthetic', 'synthetic')).loginId,
      'synthetic',
    );
    expect((await adapter.fetchProfile()).loginId, 'kept');
    await expectLater(
      adapter.listTerms(),
      throwsA(
        isA<EduAdapterException>().having(
          (e) => e.failure,
          'failure',
          EduFailure.rateLimited,
        ),
      ),
    );
    final snapshot = adapter.exportSession();
    adapter.clearSession();
    adapter.restoreSession(snapshot);
    expect((await adapter.fetchProfile()).loginId, 'kept');
  });
  test('不合格 JSON 值、缺字段与普通错误不能作为成功结果', () async {
    for (final expression in [
      'return {status:"ok",loginId:NaN};',
      'return {};',
      'throw new Error("synthetic");',
      'throw "synthetic";',
    ]) {
      final adapter = ScriptAdapter(
        school: school,
        plugin: readEduPluginPackage(
          packageBytes(
            script:
                'defineAdapter({login:()=>{$expression},profile:()=>({loginId:"synthetic"}),terms:()=>({terms:[]})});',
          ),
          appBuild: 51,
        ),
      );
      try {
        await expectLater(
          adapter.login('synthetic', 'synthetic'),
          throwsA(isA<EduAdapterException>()),
        );
      } finally {
        adapter.dispose();
      }
    }
  });

  test('sxd.fail 文案若带额外来源 Cookie 或 8 字以上 session 值则回退标准文案', () async {
    final manifest = sampleManifest()
      ..['network'] = [
        {
          'origin': r'$school',
          'pathPrefix': '/',
          'methods': ['GET', 'POST'],
          'purposes': ['auth', 'query'],
        },
        {
          'origin': 'https://sso.example.edu',
          'pathPrefix': '/',
          'methods': ['GET'],
          'purposes': ['auth'],
        },
      ];
    final adapter = ScriptAdapter(
      school: school,
      client: MockClient(
        (_) async => http.Response(
          'ok',
          200,
          headers: {'set-cookie': 'CASTGC=SSO_SECRET_TOKEN'},
        ),
      ),
      plugin: readEduPluginPackage(
        packageBytes(
          manifest: manifest,
          script: '''defineAdapter({
            login:async()=>{
              await sxd.http.request({url:'https://sso.example.edu/',method:'GET',purpose:'auth'});
              sxd.session.set('tok','LONG_SESSION_VAL');
              return {status:'ok',loginId:'synthetic',terms:[{id:'2026-0',year:'2026',name:'合成学期'}]};
            },
            profile:()=>{throw sxd.fail('RATE_LIMITED','带SSO_SECRET_TOKEN的提示');},
            terms:()=>{throw sxd.fail('RATE_LIMITED','带LONG_SESSION_VAL的提示');}
          });''',
        ),
        appBuild: 51,
      ),
    );
    addTearDown(adapter.dispose);
    await adapter.login('synthetic', 'synthetic');
    await expectLater(
      adapter.fetchProfile(),
      throwsA(
        isA<EduAdapterException>().having(
          (e) => e.message,
          'message',
          isNot(contains('SSO_SECRET_TOKEN')),
        ),
      ),
    );
    await expectLater(
      adapter.listTerms(),
      throwsA(
        isA<EduAdapterException>().having(
          (e) => e.message,
          'message',
          isNot(contains('LONG_SESSION_VAL')),
        ),
      ),
    );
  });
}
