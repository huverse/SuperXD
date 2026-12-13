import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import { stripTypeScriptTypes } from 'node:module';
import { test } from 'node:test';
import { runInNewContext } from 'node:vm';

const src = new URL('../../ohos/entry/src/main/ets/plugins/SuperXdRequestsPlugin.ets', import.meta.url);
const script = stripTypeScriptTypes(readFileSync(src,'utf8').replace(/^import [^;]+;/gm,'').replace(/^export /gm,''));

function setup() {
  let now=300, timer;
  const host={isForeground:()=>true,addBackgroundListener:f=>host.hide=f,addForegroundListener:f=>host.show=f};
  const events=[];
  const Requests=runInNewContext(script+'\nSuperXdRequestsPlugin',{
    SuperXdHostState:{getInstance:()=>host},
    systemShare:{getSharedData:async want=>({getRecords:()=>want.records})},
    MethodChannel:class {setMethodCallHandler(){} invokeMethod(method,args,reply){events.push({method,args,reply});}},
    Date:{now:()=>now},setTimeout:cb=>{timer=cb;return 1;},clearTimeout(){},
  });
  const plugin=new Requests();
  const ready=()=>{
    plugin.onAttachedToEngine({getBinaryMessenger(){}});
    plugin.onMethodCall({method:'ready'},{success(){}});
  };
  return {Requests,events,ready,host,expire(){now+=30001;timer();}};
}
test('小艺冷启动等待引擎，重复调用不复用首次授权，后台和超时不返回课程',async()=>{
  const f=setup();
  const request=f.Requests.queryCourse();
  assert.equal(f.events.length,0);
  f.ready();
  assert.equal(f.events[0].args.get('value'),'course');
  assert.equal(await f.Requests.queryCourse(),'');
  f.events[0].reply.success('fixture');
  assert.equal(await request,'fixture');
  const second=f.Requests.queryCourse();
  f.host.hide();
  assert.equal(await second,'');
  const third=f.Requests.queryCourse();
  f.events[1].reply.success('stale');
  f.expire();
  assert.equal(await third,'');
});

test('只接受专用类型单条载荷，不把普通分享或未知内容交给 Dart',async()=>{
  const f=setup();
  f.ready();
  const record={utd:'com.superxd.superxd.exchange',content:'SXD1C:fixture'};
  const send=(...records)=>f.Requests.incoming({action:'ohos.want.action.sendData',records});
  await send({...record,utd:'general.plain-text'});
  await send(record,record);
  await send({...record,content:'unknown'});
  await send({...record,content:'SXD1C:'+'a'.repeat(92160)});
  assert.equal(f.events.length,0);
  await send(record);
  assert.equal(f.events.length,1);
  assert.equal(f.events[0].args.get('value'),record.content);
});

test('小艺等待用户授权期间必须让 Ability 进入前台，授权后只答复原实例',async()=>{
  const file = new URL('../../ohos/entry/src/main/ets/insightintents/SuperXdInsightExecutor.ets', import.meta.url);
  const code = stripTypeScriptTypes(readFileSync(file,'utf8').replace(/^import [^;]+;/gm,'').replace('export default class','class'));
  let respond,mode;
  const sent=[];
  const Executor=runInNewContext(code+'\nSuperXdInsightExecutor',{
    InsightIntentExecutor:class {},deviceInfo:{sdkApiVersion:26},hilog:{info(){},warn(){}},
    insightIntent:{ReturnMode:{FUNCTION:1}},
    insightIntentProvider:{async sendExecuteResult(id,r){sent.push([id,r.code,r.result?.answer]);}},
    SuperXdRequestsPlugin:{queryCourse:()=>new Promise(resolve=>respond=resolve)},
  });
  const instance=new Executor();
  instance.context={instanceId:77,setReturnModeForUIAbilityForeground:m=>mode=m};
  let free=false;
  const callback=instance.onExecuteInUIAbilityForegroundMode('QueryNextCourse',{},{}).then(()=>free=true);
  await new Promise(resolve=>setImmediate(resolve));
  assert.equal(free,true);
  assert.equal(mode,1);
  assert.equal(sent.length,0);
  instance.context.instanceId=88;
  respond('fixture');
  await callback;
  await new Promise(resolve=>setImmediate(resolve));
  assert.deepEqual(sent,[[77,0,'fixture']]);
});
