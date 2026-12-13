import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import { stripTypeScriptTypes } from 'node:module';
import { test } from 'node:test';
import { runInNewContext } from 'node:vm';

const file = new URL('../../ohos/entry/src/main/ets/plugins/SuperXdDownloadPlugin.ets', import.meta.url);
const code = stripTypeScriptTypes(readFileSync(file,'utf8').replace(/^import [^;]+;/gm,'').replace('export class','class'));
const id = '12345678-0123-4567-8901-123456789012';
function setup() {
  const State = {INITIALIZED:0,WAITING:1,RUNNING:2,COMPLETED:3,STOPPED:4,REMOVED:5,PAUSED:6,FAILED:7};
  const tasks=[], values=new Map(), updates=[];
  const agent = {Action:{DOWNLOAD:1},Mode:{BACKGROUND:2},State,
    async create(ctx,config) {
      const events = new Map();
      const task={tid:String(tasks.length+1),events,config,progress:{state:0,processed:1,sizes:[10]},
        on:(k,v)=>events.set(k,v),off:k=>events.delete(k),
        async start(){this.progress.state=State.RUNNING;},
        async resume(){await this.start();},async pause(){this.progress.state=State.PAUSED;}};
      tasks.push(task);
      return task;
    },
    async getTask(ctx,tid){return tasks[Number(tid)-1];},
    async show(tid){return tasks[Number(tid)-1];},
    async remove(tid){tasks[Number(tid)-1].removed=true;},
  };
  const store={getSync:(k,v)=>values.get(k)??v, putSync:(k,v)=>values.set(k,v), deleteSync:k=>values.delete(k),flushSync(){}};
  const Plugin=runInNewContext(code+'\nSuperXdDownloadPlugin',{
    preferences:{getPreferencesSync:()=>store}, request:{agent},deviceInfo:{sdkApiVersion:26},
    setTimeout,clearTimeout,nativeErrorCode:()=>0,
    MethodChannel:class {
      setMethodCallHandler(){}
      invokeMethod(type,data,reply) {
        if(type==='update') updates.push(Object.fromEntries(data));
        if(type==='redirect') reply.success(data.get('location')==='/target'?'https://example.org/target':null);
      }
    }
  });
  const plugin=new Plugin();
  const attach=()=>plugin.onAttachedToEngine({getApplicationContext:()=>({filesDir:'/files'}),getBinaryMessenger(){}});
  attach();
  const invoke=(method,url='https://example.org/a')=>new Promise((resolve,reject)=>{
    plugin.onMethodCall({method,argument:k=>({id,url})[k]},{success:resolve,error:reject});
  });
  return {plugin,invoke,tasks,values,updates,attach};
}

test('系统下载重启重接，暂停与取消只操作原任务，迟到回调失效',async()=>{
  const f=setup();
  await f.invoke('enqueue');
  const task=f.tasks[0];
  assert.equal(task.config.saveas,'/files/toolbox/downloads/'+id+'.part');
  assert.equal(task.config.retry,false);
  assert.equal(task.config.redirect,false);
  assert.equal(task.config.mode,2);
  assert.equal(task.config.timeout.connectionTimeout,30);
  assert.equal(await f.invoke('pause'),true);
  f.plugin.onDetachedFromEngine({});
  f.attach();
  assert.equal((await f.invoke('lookup')).get('state'),'paused');
  assert.equal(await f.invoke('resume'),true);
  const complete=task.events.get('completed');
  await f.invoke('cancel');
  complete({state:3,processed:10,sizes:[10]});
  await f.plugin.pending;
  assert.equal(task.removed,true);
  assert.equal(f.values.size,0);
  assert.equal(f.updates.length,0);
});

test('跳转须经 Dart 逐跳批准，未批准不启动后续传输',async()=>{
  for(const location of ['/target','http://127.0.0.1/']){
    const f=setup();
    await f.invoke('enqueue');
    const task=f.tasks[0];
    task.events.get('response')({statusCode:302,headers:new Map([['Location',[location]]])});
    task.events.get('failed')({state:7,processed:0,sizes:[0]});
    await f.plugin.pending;
    assert.equal(f.tasks.length,location==='/target'?2:1);
    assert.equal(task.removed,true);
    if(location!=='/target')assert.equal(f.updates[0].state,'failed');
  }
});
