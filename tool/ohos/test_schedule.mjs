import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import { stripTypeScriptTypes } from 'node:module';
import { test } from 'node:test';
import { runInNewContext } from 'node:vm';

function load(file, name, api) {
  const src = readFileSync(new URL('../../ohos/entry/src/main/ets/' + file + '.ets', import.meta.url), 'utf8');
  const script = stripTypeScriptTypes(src.replace(/^import [^;]+;/gm, '').replace(/^export /gm, ''));
  return runInNewContext(script + '\n' + name, {
    hilog: {warn(){}, info(){}, debug(){}}, nativeErrorCode:e=>e.code ?? -1, ...api,
  });
}
function invoke(plugin,method,args={}) {
  return new Promise((resolve,reject)=>plugin.onMethodCall({method,argument:k=>args[k] ?? null},{
    success:resolve,error:code=>reject(new Error(code)),notImplemented:()=>reject(new Error('missing')),
  }));
}
function prefs() {
  const values = new Map();
  const store = {getSync:(k,v)=>values.get(k)??v, putSync:(k,v)=>values.set(k,v),
    deleteSync:k=>values.delete(k), flushSync(){}, async flush(){}};
  return {values,store,preferences:{getPreferencesSync:()=>store}};
}
test('重复打开应用不推迟相同排程，更新失败向 Dart 返回错误',async()=>{
  let current, starts=0, stops=0;
  const workScheduler={NetworkType:{NETWORK_TYPE_ANY:0},async obtainAllWorks(){return current?[current]:[];},
    stopWork(){stops++; current=null;},startWork(work){starts++;current=work;}};
  const Sync=load('plugins/SuperXdBackgroundSyncPlugin','SuperXdBackgroundSyncPlugin',{workScheduler});
  const plugin=new Sync();
  await invoke(plugin,'schedule',{intervalMinutes:120});
  await invoke(plugin,'schedule',{intervalMinutes:120});
  assert.equal(starts,1);
  assert.equal(stops,0);
  workScheduler.startWork=()=>{throw new Error('offline')};
  await assert.rejects(invoke(plugin,'schedule',{intervalMinutes:60}),/SCHEDULE/);
});

function reminders() {
  const {store,values}=prefs();
  const active=new Set();
  let seq=0;
  const service={ReminderType:{REMINDER_TYPE_CALENDAR:1},
    async publishReminder(){active.add(++seq);return seq;},
    async getAllValidReminders(){return [...active].map(reminderId=>({reminderId}));},
    async cancelReminder(id){active.delete(id);}
  };
  const notificationManager={SlotType:{SOCIAL_COMMUNICATION:1},async isNotificationEnabled(){return true;}};
  const Plugin=load('plugins/SuperXdReminderPlugin','SuperXdReminderPlugin',{reminderAgentManager:service,notificationManager});
  const plugin=new Plugin();
  plugin.store=store;
  function replace(signature,count=1){
    const items=Array.from({length:count},(_,i)=>new Map([['fireAtMs',Date.now()+3600000+i*60000],['title','fixture'],['body','fixture']]));
    return invoke(plugin,'replace',{items,signature});
  }
  return {active,service,replace,values,notificationManager};
}
test('同一计划对账系统撤销，保留其他提醒，滚动限制 28 条',async()=>{
  const f=reminders();
  f.active.add(101);
  await f.replace('a',30);
  assert.equal(f.active.size,29);
  const old=[...f.active];
  await f.replace('a',30);
  assert.deepEqual([...f.active],old);
  f.active.delete(1);
  await f.replace('a',30);
  assert.equal(f.active.size,29);
  await f.replace('b',0);
  assert.deepEqual([...f.active],[101]);
});
test('撤销失败保留编号，后续对账不能让旧课程残留',async()=>{
  const f=reminders();
  await f.replace('a',2);
  const cancel=f.service.cancelReminder;
  f.service.cancelReminder=async id=>{if (id===1) throw new Error();await cancel(id);};
  await assert.rejects(f.replace('b',0));
  assert.equal(f.values.get('published_signature'),'');
  f.service.cancelReminder=cancel;
  await f.replace('b',0);
  assert.equal(f.active.size,0);
});
test('权限变化重新检查，部分发布失败可恢复',async()=>{
  const f=reminders();
  await f.replace('a');
  f.notificationManager.isNotificationEnabled=async()=>false;
  await assert.rejects(f.replace('a'),/DISABLED/);
  f.notificationManager.isNotificationEnabled=async()=>true;
  await f.replace('a');
  const publish=f.service.publishReminder;
  let n=0;
  f.service.publishReminder=async()=>{if(++n===2)throw new Error();return publish();};
  await assert.rejects(f.replace('b',2));
  await f.replace('b',2);
  assert.equal(f.active.size,2);
});
test('卡片跨日、过期、换色、退出与删除后尺寸清理',()=>{
  const {preferences,values}=prefs();
  const ctx={getApplicationContext:()=>ctx};
  let now=Date.UTC(2026,0,1,15,59);
  class Clock extends Date {static now(){return now;}}
  const store=load('widget/CourseWidgetStore','CourseWidgetStore',{preferences,Date:Clock});
  const snap={status:'ready',until:now+3600000,items:[{date:'2026-01-02',start:now+120000,end:now+180000,startText:'00:01',endText:'00:02',name:'示例课',place:'示例地点'}]};
  store.saveSnapshot(ctx,JSON.stringify(snap));
  assert.match(store.buildBindData(ctx).header,/01-02/);
  now+=60000;
  assert.match(store.buildBindData(ctx).header,/今日/);
  store.saveTheme(ctx,JSON.stringify({mode:'dark',dark:{background:0xff123456}}));
  assert.equal(store.buildBindData(ctx).bgHex,'#123456');
  now=snap.until;
  assert.match(store.buildBindData(ctx).emptyHint,/过期/);
  store.saveSnapshot(ctx,JSON.stringify({status:'signedOut'}));
  assert.equal(store.buildBindData(ctx).primaryName,'');
  store.addFormId(ctx,'1');
  store.saveFormDimension(ctx,'1',4);
  store.removeFormId(ctx,'1');
  assert.equal(values.has('form_dim_1'),false);
});
