import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import { stripTypeScriptTypes } from 'node:module';
import { test } from 'node:test';
import { runInNewContext } from 'node:vm';

function load(file, name, api) {
  const src = readFileSync(new URL('../../ohos/entry/src/main/ets/' + file + '.ets', import.meta.url), 'utf8');
  const script = stripTypeScriptTypes(src.replace(/^import [^;]+;/gm, '').replace(/^export (?:default )?/gm, ''));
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
  const workScheduler={NetworkType:{NETWORK_TYPE_ANY:0},StorageRequest:{STORAGE_LEVEL_OKAY:1},async obtainAllWorks(){return current?[current]:[];},
    stopWork(){stops++; current=null;},startWork(work){starts++;current=work;}};
  const Sync=load('plugins/SuperXdBackgroundSyncPlugin','SuperXdBackgroundSyncPlugin',{workScheduler});
  const plugin=new Sync();
  await invoke(plugin,'schedule',{intervalMinutes:120});
  await invoke(plugin,'schedule',{intervalMinutes:120});
  assert.equal(starts,1);
  assert.equal(stops,0);
  assert.equal(current.networkType,0);
  await invoke(plugin,'schedule',{intervalMinutes:120,requiresNetwork:false});
  await invoke(plugin,'schedule',{intervalMinutes:120,requiresNetwork:false});
  assert.equal(starts,2);
  assert.equal(stops,1);
  assert.equal(current.networkType,undefined);
  assert.equal(current.storageRequest,1);
  await invoke(plugin,'schedule',{intervalMinutes:120});
  assert.equal(current.networkType,0);
  assert.equal(current.storageRequest,undefined);
  workScheduler.startWork=()=>{throw new Error('offline')};
  await assert.rejects(invoke(plugin,'schedule',{intervalMinutes:60}),/SCHEDULE/);
});

function reminders(api = {}) {
  const {store,values,preferences}=prefs();
  const active=new Set();
  let seq=0;
  const service={ReminderType:{REMINDER_TYPE_CALENDAR:1},
    async publishReminder(){active.add(++seq);return seq;},
    async getAllValidReminders(){return [...active].map(reminderId=>({reminderId}));},
    async cancelReminder(id){active.delete(id);}
  };
  const notificationManager={SlotType:{SOCIAL_COMMUNICATION:1},async isNotificationEnabled(){return true;}};
  const Plugin=load('plugins/SuperXdReminderPlugin','SuperXdReminderPlugin',{
    reminderAgentManager:service,notificationManager,preferences,...api,
  });
  const plugin=new Plugin();
  plugin.store=store;
  function replace(signature,count=1){
    const items=Array.from({length:count},(_,i)=>new Map([['fireAtMs',Date.now()+3600000+i*60000],['title','fixture'],['body','fixture']]));
    return invoke(plugin,'replace',{items,signature});
  }
  return {active,service,replace,values,notificationManager,plugin};
}

test('追番先查权限，投递后异常回报未知，教务通知仍返回未送达', async () => {
  const {plugin, notificationManager} = reminders();
  let checks = 0, attempts = 0;
  notificationManager.isNotificationEnabled = async () => ++checks > 1;
  notificationManager.SlotType.CONTENT_INFORMATION = 2;
  notificationManager.publish = async request => {
    attempts++;
    if (attempts > 1) throw new Error('unconfirmed');
    assert.equal(request.id, 620001);
    assert.equal(request.content.normal.text, '有 2 部在追番剧更新了');
  };
  assert.equal((await invoke(plugin, 'capability')).get('notifications'), false);
  assert.equal((await invoke(plugin, 'capability')).get('notifications'), true);
  assert.equal(await invoke(plugin, 'showAnimeNotice', {count: 0}), false);
  // 构造通知失败时尚未向系统投递。
  assert.equal(await invoke(plugin, 'showAnimeNotice', {count: 2}), false);
  assert.equal(attempts, 0);
  notificationManager.ContentType = {NOTIFICATION_CONTENT_BASIC_TEXT: 1};
  assert.equal(await invoke(plugin, 'showAnimeNotice', {count: 2}), true);
  await assert.rejects(invoke(plugin, 'showAnimeNotice', {count: 2}), /ANIME_NOTICE_UNCONFIRMED/);
  assert.equal(checks, 2);
  assert.equal(await invoke(plugin, 'showSyncNotice', {title: '同步', body: '完成'}), false);
  assert.equal(checks, 3);
  assert.equal(attempts, 3);
});

for (const name of ['org.example.selfsigned', '']) {
  const expected = name || 'com.superxd.superxd';
  const ctx = {applicationInfo: {name}, getApplicationContext: () => ctx};
  const binding = {getApplicationContext: () => ctx, getBinaryMessenger: () => ({})};
  const MethodChannel = class { setMethodCallHandler() {} };
  const wantAgent = {
    OperationType: {START_ABILITY: 1}, WantAgentFlags: {UPDATE_PRESENT_FLAG: 1},
    async getWantAgent(info) { return info.wants[0]; },
  };

  test(`卡片预览和后台同步使用安装包名 ${expected}`, async () => {
    const card = cards();
    card.ctx.applicationInfo = ctx.applicationInfo;
    let preview, work;
    card.formProvider.openFormManager = want => { preview = want; };
    assert.equal(await invoke(card.plugin, 'openFormManager'), true);
    assert.equal(preview.bundleName, expected);

    const workScheduler = {
      NetworkType: {NETWORK_TYPE_ANY: 0}, async obtainAllWorks() { return []; },
      startWork(info) { work = info; },
    };
    const Sync = load('plugins/SuperXdBackgroundSyncPlugin', 'SuperXdBackgroundSyncPlugin', {workScheduler, MethodChannel});
    const plugin = new Sync();
    plugin.onAttachedToEngine(binding);
    await invoke(plugin, 'schedule');
    assert.equal(work.bundleName, expected);
  });

  test(`没有前台页面时课前提醒和同步通知使用安装包名 ${expected}`, async () => {
    const f = reminders({MethodChannel, wantAgent});
    f.plugin.onAttachedToEngine(binding);
    let reminder, notice;
    f.service.publishReminder = async req => { reminder = req; return 1; };
    await f.replace('plan');
    assert.equal(reminder.wantAgent.pkgName, expected);
    f.notificationManager.ContentType = {NOTIFICATION_CONTENT_BASIC_TEXT: 1};
    f.notificationManager.publish = async req => { notice = req; };
    assert.equal(await invoke(f.plugin, 'showSyncNotice', {title: '同步', body: '完成'}), true);
    assert.equal(notice.wantAgent.bundleName, expected);
  });

  test(`实况窗设置、后台唤醒和点击跳转使用安装包名 ${expected}`, async () => {
    let settings, stopped, started;
    const ability = {...ctx, async startAbility(want) { settings = want; }};
    const Live = load('plugins/SuperXdLiveViewPlugin', 'SuperXdLiveViewPlugin', {
      SuperXdHostState: {getInstance: () => ({getAbilityContext: () => ability})},
      workScheduler: {
        NetworkType: {NETWORK_TYPE_ANY: 0},
        stopWork(info) { stopped = info; }, startWork(info) { started = info; },
      },
      wantAgent,
    });
    await invoke(new Live(), 'openSettings');
    assert.equal(settings.bundleName, 'com.huawei.hmos.settings');
    assert.equal(settings.parameters.pushParams, expected);
    await Live.reconcileWithContext(ctx);
    assert.equal(stopped.bundleName, expected);
    // 当前未申请实况窗权益，单独验证排程和点击参数。
    Live.syncBackgroundWakeup(ctx, Date.now() + 60000);
    assert.equal(started.bundleName, expected);
    assert.equal((await Live.buildClickAction(ctx)).bundleName, expected);
  });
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

test('旧版计划即使缓存命中也要换成独立通知编号，随后对账不重复发布', async () => {
  const f = reminders();
  f.active.add(91);
  f.active.add(92);
  f.values.set('published_ids', '91,92');
  f.values.set('published_signature', 'a');
  const published = [];
  const publish = f.service.publishReminder;
  f.service.publishReminder = async req => {
    published.push(req.notificationId ?? 0);
    return publish(req);
  };
  await f.replace('a', 2);
  assert.equal(published.length, 2);
  assert.equal(new Set(published).size, 2);
  await f.replace('a', 2);
  assert.equal(published.length, 2);
  published.length = 0;
  await f.replace('next', 28);
  assert.equal(new Set(published).size, 28);
  assert.ok(published.every(id => id > 0 && id !== 620000));
});

function cards(sdkApiVersion = 26) {
  const f = prefs();
  const ctx = {getApplicationContext: () => ctx};
  const CourseWidgetStore = load('widget/CourseWidgetStore','CourseWidgetStore',f);
  const sent = [];
  const formProvider = {async updateForm(id, binding) { sent.push({id, binding}); }};
  const Widget = load('plugins/SuperXdWidgetPlugin', 'SuperXdWidgetPlugin', {
    CourseWidgetStore, formProvider, deviceInfo: {sdkApiVersion}, formBindingData:{createFormBindingData: data => data},
  });
  const plugin = new Widget();
  plugin.appContext = ctx;
  CourseWidgetStore.addFormId(ctx, '123');
  CourseWidgetStore.saveSnapshot(ctx, JSON.stringify({status:'ready', items:[
    {start:Date.now()+60000,end:Date.now()+120000,name:'示例课',date:'2026-12-14',place:'示例',startText:'01:00',endText:'01:01'}
  ]}));
  return {...f, ctx, CourseWidgetStore, sent, formProvider, plugin};
}

test('卡片存储写失败时不重发旧课表，撤下旧内容并告知调用方', async () => {
  const f = cards();
  f.store.putSync = () => { throw new Error('full'); };
  await assert.rejects(invoke(f.plugin, 'publish', {snapshot:'{"status":"signedOut"}'}), /WIDGET/);
  assert.equal(f.sent.length, 1);
  assert.equal(f.sent[0].binding.hasCourse, false);
  assert.equal(f.CourseWidgetStore.buildBindData(f.ctx).hasCourse, false);
});

test('逐张等待卡片回包，临时失败仍刷新其他实例，只有已删除的实例移除', async () => {
  const f = cards();
  for (const id of ['456', '789']) f.CourseWidgetStore.addFormId(f.ctx, id);
  f.formProvider.updateForm = async id => {
    if (id === '123') throw {code:16500050};
    if (id === '456') throw {code:16501001};
    f.sent.push(id);
  };
  await assert.rejects(invoke(f.plugin, 'publish', {snapshot:'{"status":"signedOut"}'}), /WIDGET/);
  assert.deepEqual(f.sent, ['789']);
  assert.deepEqual([...f.CourseWidgetStore.getFormIds(f.ctx)], ['123','789']);
  f.formProvider.updateForm = async id => { f.sent.push(id); };
  await invoke(f.plugin, 'theme', {theme:'{"mode":"dark"}'});
  assert.deepEqual(f.sent, ['789','123','789']);
});

test('卡片列表读取失败不等于没有卡片，下一次对账可重发', async () => {
  const f = cards();
  const get = f.store.getSync;
  f.store.getSync = () => { throw new Error('read'); };
  await assert.rejects(invoke(f.plugin, 'publish', {snapshot:'{"status":"signedOut"}'}), /WIDGET/);
  f.store.getSync = get;
  await invoke(f.plugin, 'publish', {snapshot:'{"status":"signedOut"}'});
  assert.equal(f.sent.length, 1);
});

test('无效卡片清理失败仍尝试更新后面的卡片', async () => {
  const f = cards();
  f.CourseWidgetStore.addFormId(f.ctx, '456');
  f.formProvider.updateForm = async id => {
    if (id === '123') throw {code:16501001};
    f.sent.push(id);
  };
  f.CourseWidgetStore.saveFormDimension(f.ctx, '123', 4);
  const del = f.store.deleteSync;
  f.store.deleteSync = () => { throw new Error('write'); };
  await assert.rejects(invoke(f.plugin, 'publish', {snapshot:'{"status":"signedOut"}'}), /WIDGET/);
  assert.deepEqual(f.sent, ['456']);
  f.store.deleteSync = del;
  await invoke(f.plugin, 'publish', {snapshot:'{"status":"signedOut"}'});
  assert.equal(f.values.has('form_dim_123'), false);
  assert.deepEqual([...f.CourseWidgetStore.getFormIds(f.ctx)], ['456']);
});

test('主动发布用本次快照，存储回读暂时失败也不会把已有课表渲染成空', async () => {
  const f = cards();
  const get = f.store.getSync;
  f.store.getSync = (key, fallback) => {
    if (key === 'snapshot_json') throw new Error('read');
    return get(key, fallback);
  };
  const now = Date.now();
  const snapshot = JSON.stringify({status:'ready',until:now+3600000,items:[{
    date:new Date(now+8*3600000).toISOString().slice(0,10), start:now+60000, end:now+120000,
    startText:'01:00', endText:'01:01', name:'示例课', place:'示例地点'
  }]});
  await invoke(f.plugin, 'publish', {snapshot});
  assert.equal(f.sent[0].binding.primaryName, '示例课');
});

test('排程中断后找回系统已收但本机未写盘的课前提醒，只撤销本应用专用的日历通知', async () => {
  const f = reminders();
  f.service.getAllValidReminders = async () => [
    {reminderId:12, reminderReq:{reminderType:1, notificationId:610000}},
    {reminderId:13, reminderReq:{reminderType:1, notificationId:610027}},
    {reminderId:14, reminderReq:{reminderType:1, notificationId:610028}},
    {reminderId:15, reminderReq:{reminderType:0, notificationId:610000}},
    {reminderId:16, reminderReq:{reminderType:1}},
  ];
  for (const id of [12,13,14,15,16]) f.active.add(id);
  await f.replace('off', 0);
  assert.deepEqual([...f.active], [14,15,16]);
});

test('系统查询失败时不撤销相同计划，不重复排程，退出时仍清理记录内的课程', async () => {
  const f = reminders();
  await f.replace('a');
  f.service.getAllValidReminders = async () => { throw new Error('temporary'); };
  await assert.rejects(f.replace('a'));
  assert.deepEqual([...f.active], [1]);
  await assert.rejects(f.replace('off', 0));
  assert.equal(f.active.size, 0);
});

test('系统额度不足单独回报已排条数，保留部分编号但不能缓存成功签名', async () => {
  for (const scheduled of [0, 1]) {
    const f = reminders();
    const publish = f.service.publishReminder;
    f.service.publishReminder = async req => {
      if (f.active.size === scheduled) throw {code:1700002};
      return publish(req);
    };
    await assert.rejects(f.replace('a', 2), /REMINDER_LIMIT/);
    assert.equal(f.values.get('published_ids'), scheduled ? '1' : '');
    assert.equal(f.values.get('published_signature'), '');
    await f.replace('off', 0);
    assert.equal(f.active.size, 0);
  }
});

test('实例独立切换明日全部课，刷新保持，跨校园午夜失效，移除清理', () => {
  const f = prefs();
  let now = Date.UTC(2026, 11, 31, 15, 59);
  class Clock extends Date { static now() { return now; } }
  const store = load('widget/CourseWidgetStore', 'CourseWidgetStore', {...f, Date: Clock});
  const sent = [];
  const Form = load('widget/SuperXdFormAbility', 'SuperXdFormAbility', {
    CourseWidgetStore: store, FormExtensionAbility: class {},
    formInfo: {FormParam:{NAME_KEY:'name', IDENTITY_KEY:'id', DIMENSION_KEY:'dim'}},
    formProvider: {async updateForm(id, data) { sent.push({id, data}); }},
    formBindingData: {createFormBindingData: data => data},
  });
  const form = new Form();
  const ctx = form.context = {getApplicationContext: () => ctx};
  for (const id of ['1','2']) form.onAddForm({parameters:{name:'course_card', id, dim:4}});
  const card = form.onAddForm({parameters:{name:'toolbox_card', id:'3', dim:2}});
  assert.equal(card.dimension, 2);
  assert.equal('header' in card, false);
  assert.deepEqual([...store.getFormIds(ctx)], ['1','2']);
  const item = {date:'2027-01-01',start:now+120000,end:now+180000,name:'示例',place:'',startText:'00:01',endText:'00:02'};
  store.saveSnapshot(ctx, JSON.stringify({items:[{...item,date:'2026-12-31'}, ...Array(7).fill(item), {...item,date:'2027-01-02'}]}));
  const cardSrc = readFileSync(new URL('../../ohos/entry/src/main/ets/widget/pages/CourseCard.ets', import.meta.url), 'utf8');
  const messagePayloads = [...cardSrc.matchAll(/postCardAction\s*\(\s*this\s*,\s*(\{[\s\S]*?\})\s*\)/g)]
    .map(match => runInNewContext('(' + match[1] + ')'))
    .filter(entry => entry.action === 'message')
    .map(entry => entry.params);
  assert.ok(messagePayloads.length >= 2);
  const toggleParams = messagePayloads.find(params => Object.values(params).includes('toggleDay'));
  assert.ok(toggleParams);
  // 模拟 OpenHarmony FormManagerDelegate::ParseAction 覆写 params.action = 'message'
  const toggle = () => form.onFormEvent('1', JSON.stringify({...toggleParams, action: 'message'}));
  toggle();
  assert.equal(sent.at(-1).data.header, '明日课表 · 共7节');
  for (const params of messagePayloads) assert.equal('action' in params, false);
  assert.equal(JSON.parse(sent.at(-1).data.rowsJson).length, 7);
  form.onFormEvent('1','invalid');
  assert.equal(sent.at(-1).data.dayOffset, 1);
  assert.equal(store.getDayOffset(ctx, '2'), 0);
  toggle();
  assert.equal(sent.at(-1).data.dayOffset, 0);
  store.saveSnapshot(ctx, JSON.stringify({items:[{...item,date:'2027-01-02'}]}));
  toggle();
  assert.equal(sent.at(-1).data.emptyHint, '明天没有课');
  now += 60000;
  form.onUpdateForm('1');
  assert.equal(sent.at(-1).data.dayOffset, 0);
  form.onUpdateForm('3');
  assert.equal('rowsJson' in sent.at(-1).data, false);
  toggle();
  form.onRemoveForm('1');
  form.onRemoveForm('3');
  assert.equal(f.values.has('form_day_1'), false);
  assert.equal(store.getFormIds(ctx, 'toolbox_card').length, 0);
});

test('发布只更新课表，主题更新同时刷新工具卡且不附带课程', async () => {
  const f = cards();
  f.CourseWidgetStore.addFormId(f.ctx, 'tools', 'toolbox_card');
  f.CourseWidgetStore.toggleDay(f.ctx, '123');
  await invoke(f.plugin, 'publish', {snapshot: '{"items":[]}'});
  assert.deepEqual(f.sent.map(entry => entry.id), ['123']);
  assert.equal(f.sent[0].binding.dayOffset, 1);
  // 模拟偏好仍读到旧配色，工具卡应立即使用本次下发的主题。
  const previous = JSON.stringify({mode:'dark',dark:{accent:0xff445566}});
  const getSync = f.store.getSync;
  f.store.getSync = (key, fallback) => key === 'theme_json' ? previous : getSync(key, fallback);
  await invoke(f.plugin, 'theme', {theme: JSON.stringify({mode:'dark',dark:{accent:0xff112233}})});
  assert.equal(f.sent.at(-1).id, 'tools');
  assert.equal(f.sent.at(-1).binding.accentHex, '#112233');
  assert.equal('primaryName' in f.sent.at(-1).binding, false);
  assert.equal(f.CourseWidgetStore.buildWidgetData(f.ctx, 2).accentHex, '#445566');
});

test('漫画卡片注册、预览和续读入口独立于课表', async () => {
  const base = new URL('../../ohos/entry/src/main/', import.meta.url);
  const forms = JSON.parse(readFileSync(new URL('resources/base/profile/form_config.json', base))).forms;
  const manga = forms.find(form => form.name === 'manga_card');
  assert.equal(manga.src, './ets/widget/pages/MangaCard.ets');
  assert.equal(manga.isDefault, false);
  assert.equal(manga.updateEnabled, false);
  assert.deepEqual(manga.supportDimensions, ['2*2', '2*4']);
  const resources = JSON.parse(readFileSync(new URL('resources/base/element/string.json', base))).string;
  const value = key => resources.find(item => '$string:' + item.name === key)?.value;
  assert.equal(value(manga.displayName), '漫画续读');
  assert.equal(value(manga.description), '免教务登录，在桌面查看最近阅读进度并一键继续');
  const source = readFileSync(new URL(manga.src, base), 'utf8');
  assert.match(source, /action: 'router',[\s\S]*abilityName: 'EntryAbility',[\s\S]*shortcutId: 'nav.manga'/);
  assert.equal(await invoke(cards(17).plugin, 'openMangaFormManager'), false);
  const fixture = cards(18);
  let preview;
  fixture.formProvider.openFormManager = want => { preview = want; };
  assert.equal(await invoke(fixture.plugin, 'openMangaFormManager'), true);
  assert.equal(preview.parameters['ohos.extra.param.key.form_name'], 'manga_card');
  assert.equal(await invoke(fixture.plugin, 'openFormManager'), true);
  assert.equal(preview.parameters['ohos.extra.param.key.form_name'], 'course_card');
});

test('漫画卡只收续读快照，教务退出保留阅读，主题同步且清除后不再出现旧内容', async () => {
  const fixture = cards();
  const {CourseWidgetStore, formProvider, ctx, plugin, sent, values} = fixture;
  const Form = load('widget/SuperXdFormAbility', 'SuperXdFormAbility', {
    CourseWidgetStore, formProvider, FormExtensionAbility: class {},
    formInfo: {FormParam: {NAME_KEY: 'name', IDENTITY_KEY: 'id', DIMENSION_KEY: 'dim'}},
    formBindingData: {createFormBindingData: data => data},
  });
  const form = new Form();
  form.context = ctx;
  const add = (name, id, dim) => form.onAddForm({parameters: {name, id, dim}});
  add('toolbox_card', 'tools', 2);
  const empty = add('manga_card', 'reading', 3);
  assert.equal(empty.emptyHint, '打开 SuperXD 继续阅读');
  assert.equal(empty.hasReading, false);
  assert.equal('hasCourse' in empty, false);
  const snapshot = JSON.stringify({hasReading: true, title: '星海', chapterName: '第一话', pageLabel: '第 3 页'});
  await invoke(plugin, 'publishManga', {snapshot});
  assert.deepEqual(sent.map(entry => entry.id), ['reading']);
  assert.equal(sent[0].binding.title, '星海');
  assert.equal(sent[0].binding.pageLabel, '第 3 页');
  assert.equal(sent[0].binding.dimension, 3);
  const small = add('manga_card', 'small', 2);
  assert.equal(small.chapterName, '第一话');
  assert.equal(small.dimension, 2);
  assert.equal(values.get('manga_form_ids'), 'reading,small');
  assert.equal(values.get('form_ids'), '123');
  assert.equal(values.get('toolbox_form_ids'), 'tools');
  sent.length = 0;
  await invoke(plugin, 'publish', {snapshot: '{"status":"signedOut"}'});
  assert.deepEqual(sent.map(entry => entry.id), ['123']);
  sent.length = 0;
  await invoke(plugin, 'theme', {theme: JSON.stringify({mode: 'dark', dark: {accent: 0xff112233}})});
  assert.deepEqual(sent.map(entry => entry.id).sort(), ['123', 'reading', 'small', 'tools']);
  for (const {id, binding} of sent) {
    assert.equal(binding.accentHex, '#112233');
    if (['reading', 'small'].includes(id)) {
      assert.equal(binding.title, '星海');
      assert.equal('primaryName' in binding, false);
    } else {
      assert.equal('title' in binding, false);
    }
  }
  sent.length = 0;
  await invoke(plugin, 'publishManga', {snapshot: '{"hasReading":false,"title":"旧记录"}'});
  assert.equal(values.has('manga_snapshot'), false);
  form.onUpdateForm('reading');
  assert.deepEqual(sent.map(entry => entry.id), ['reading', 'small', 'reading']);
  assert.ok(sent.every(entry => !entry.binding.hasReading && !entry.binding.title && !entry.binding.chapterName));
  add('course_card', 'small', 4);
  assert.equal(values.get('manga_form_ids'), 'reading');
  assert.equal(values.get('form_ids'), '123,small');
  form.onRemoveForm('reading');
  assert.equal(values.get('manga_form_ids'), '');
  assert.equal(values.has('form_dim_reading'), false);
  assert.equal(values.get('toolbox_form_ids'), 'tools');
});

test('漫画快照写入失败撤下旧内容，课表快照保持不变', async () => {
  const fixture = cards();
  const {CourseWidgetStore, ctx, plugin, values, store, sent} = fixture;
  CourseWidgetStore.addFormId(ctx, 'reading', 'manga_card');
  const before = values.get('snapshot_json');
  const snapshot = JSON.stringify({hasReading: true, title: '星海', chapterName: '第一话', pageLabel: '第 3 页'});
  await invoke(plugin, 'publishManga', {snapshot});
  store.putSync = () => { throw new Error('full'); };
  await assert.rejects(invoke(plugin, 'publishManga', {snapshot}), /WIDGET/);
  assert.equal(sent.at(-1).binding.hasReading, false);
  assert.equal(values.has('manga_snapshot'), false);
  assert.equal(values.get('snapshot_json'), before);
});
