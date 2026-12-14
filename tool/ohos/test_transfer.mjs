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
    setTimeout,clearTimeout,nativeErrorCode:error=>error.code ?? -1,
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
  return {plugin,invoke,tasks,values,updates,attach,agent,State};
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

test('创建后未启动就退出，再次进入只启动原任务一次',async()=>{
  const f=setup();
  const task=await f.agent.create({}, {url:'https://example.org/a'});
  f.values.set(id,task.tid+':0');
  let starts=0;
  task.start=async()=>{
    assert.ok(task.events.has('completed'));
    starts++;
    task.progress.state=f.State.RUNNING;
  };
  assert.equal((await f.invoke('lookup')).get('state'),'running');
  assert.equal((await f.invoke('lookup')).get('state'),'running');
  assert.equal(starts,1);
  assert.equal(f.tasks.length,1);
  assert.equal(task.removed,undefined);
});

test('进程重启时运行中、等待中和失败的任务都不重新启动',async()=>{
  for(const name of ['RUNNING','WAITING','PAUSED','FAILED','COMPLETED']){
    const f=setup();
    const task=await f.agent.create({}, {url:'https://example.org/a'});
    f.values.set(id,task.tid+':0');
    task.progress.state=f.State[name];
    task.start=async()=>assert.fail('unexpected start');
    await f.invoke('lookup');
    assert.equal(f.tasks.length,1);
    assert.equal(task.removed,undefined);
  }
});

test('重接时部分事件注册失败，保留原任务且下次可以重新注册',async()=>{
  const f=setup();
  const task=await f.agent.create({}, {url:'https://example.org/a'});
  f.values.set(id,task.tid+':0');
  task.progress.state=f.State.RUNNING;
  const on=task.on;
  task.on=(name,fn)=>{
    if(name==='completed')throw {code:13400003};
    on(name,fn);
  };
  await assert.rejects(f.invoke('lookup'));
  assert.equal(task.removed,undefined);
  assert.equal(f.values.size,1);
  task.on=on;
  assert.equal((await f.invoke('lookup')).get('state'),'running');
  assert.ok(task.events.has('completed'));
});

test('重新挂接后系统复查一度中断，下一轮仍能启动未开始的旧任务',async()=>{
  const f=setup();
  const task=await f.agent.create({}, {url:'https://example.org/a'});
  f.values.set(id,task.tid+':0');
  const show=f.agent.show;
  let count=0;
  f.agent.show=async tid=>{
    if(++count===2)throw {code:13400003};
    return show(tid);
  };
  await assert.rejects(f.invoke('lookup'));
  assert.equal((await f.invoke('lookup')).get('state'),'running');
  assert.equal(f.tasks.length,1);
  assert.equal(task.removed,undefined);
});

test('补启动和紧随的查询都失败时，下一次按系统真实状态收尾，不无限等待或重启', async () => {
  for (const actual of ['INITIALIZED', 'RUNNING']) {
    const f = setup();
    const task = await f.agent.create({}, {url:'https://example.org/a'});
    f.values.set(id, task.tid + ':0');
    const show = f.agent.show;
    let queries = 0, starts = 0;
    task.start = async () => { starts++; throw {code:13400003}; };
    f.agent.show = async tid => {
      if (++queries === 3) throw {code:13400003};
      return show(tid);
    };
    await assert.rejects(f.invoke('lookup'));
    task.progress.state = f.State[actual];
    assert.equal((await f.invoke('lookup')).get('state'), actual === 'INITIALIZED' ? 'failed' : 'running');
    assert.equal(starts, 1);
    assert.equal(f.tasks.length, 1);
  }
});
