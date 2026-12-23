import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import { stripTypeScriptTypes } from 'node:module';
import { test } from 'node:test';
import { runInNewContext } from 'node:vm';

const root = new URL('../../ohos/entry/src/main/', import.meta.url);
const read = path => readFileSync(new URL(path, root), 'utf8');
const load = (file, mocks) => {
  const script = stripTypeScriptTypes(read('ets/' + file + '.ets')
    .replace(/^import [^;]+;/gm, '').replace(/^export (?:default )?/gm, ''));
  return runInNewContext(script + '\n' + file.split('/').at(-1), {
    hilog: {info() {}, warn() {}}, nativeErrorCode: error => error.code ?? -1, ...mocks,
  });
};
const invoke = (plugin, method, args = {}) => new Promise((resolve, reject) =>
  plugin.onMethodCall({method, argument: key => args[key] ?? null}, {
    success: resolve, error: code => reject(new Error(code)), notImplemented: () => reject(new Error(method)),
  }));

const sunday = {weekday: 7, title: '星海', time: '23:00'};
const monday = {weekday: 1, title: '云间', time: '待定'};
const recent = {title: '星海', episodeLabel: '第 4 集', progressLabel: '已看 42%'};
const snapshot = {...recent, items: [monday, sunday]};
const widgets = (sdkApiVersion = 18, values = new Map()) => {
  const context = {applicationInfo: {name: 'org.example.selfsigned'}, getApplicationContext: () => context};
  const store = {
    getSync: (key, fallback) => values.get(key) ?? fallback,
    putSync: (key, value) => values.set(key, value),
    deleteSync: key => values.delete(key),
    flushSync() {},
  };
  const clock = {now: Date.UTC(2026, 0, 4, 15, 59)};
  class Clock extends Date {
    constructor(...args) { super(...(args.length ? args : [clock.now])); }
    static now() { return clock.now; }
  }
  const CourseWidgetStore = load('widget/CourseWidgetStore', {
    preferences: {getPreferencesSync: () => store}, Date: Clock,
  });
  const sent = [];
  const formProvider = {
    async updateForm(id, data) { sent.push({id, data}); },
    openFormManager(want) { sent.push(want); },
  };
  const mocks = {CourseWidgetStore, formProvider, formBindingData: {createFormBindingData: data => data}};
  const Form = load('widget/SuperXdFormAbility', {
    ...mocks, FormExtensionAbility: class {},
    formInfo: {FormParam: {NAME_KEY: 'name', IDENTITY_KEY: 'id', DIMENSION_KEY: 'dimension'}},
  });
  const form = new Form();
  form.context = context;
  const Widget = load('plugins/SuperXdWidgetPlugin', {
    ...mocks, deviceInfo: {sdkApiVersion}, MethodChannel: class {
      constructor(messenger, channel) { assert.equal(channel, 'superxd/course_widget'); }
      setMethodCallHandler() {}
    },
  });
  const plugin = new Widget();
  plugin.onAttachedToEngine({getApplicationContext: () => context, getBinaryMessenger() {}});
  const add = (id, dimension, name = 'anime_card') => form.onAddForm({parameters: {id, dimension, name}});
  const publish = value => invoke(plugin, 'publishAnime', {
    snapshot: JSON.stringify({timeZone: 'Asia/Shanghai', ...value}),
  });
  return {add, clock, form, formProvider, plugin, publish, sent, store, values};
};

test('追番卡片配置三种尺寸、三套语言，点击只传动漫快捷入口，冷热启动各交付一次', async () => {
  const forms = JSON.parse(read('resources/base/profile/form_config.json')).forms;
  const anime = forms.find(form => form.name === 'anime_card');
  assert.equal(anime.src, './ets/widget/pages/AnimeCard.ets');
  assert.equal(anime.isDefault, false);
  assert.equal(anime.updateEnabled, true);
  assert.deepEqual(anime.supportDimensions, ['2*2', '2*4', '4*4']);
  assert.equal(anime.displayName, '$string:widget_anime_name');
  assert.equal(anime.description, '$string:widget_anime_desc');
  for (const locale of ['base', 'zh_CN', 'en_US']) {
    const resources = JSON.parse(read('resources/' + locale + '/element/string.json')).string;
    for (const key of [anime.displayName, anime.description]) {
      assert.ok(resources.find(item => '$string:' + item.name === key)?.value.trim());
    }
  }
  const payload = read(anime.src).match(/postCardAction\s*\(\s*this\s*,\s*(\{[\s\S]*?\})\s*\)/);
  assert.ok(payload);
  const action = structuredClone(runInNewContext('(' + payload[1] + ')'));
  assert.deepEqual(action, {action: 'router', abilityName: 'EntryAbility', params: {shortcutId: 'cinema.anime'}});
  const events = [];
  const Shortcuts = load('plugins/SuperXdShortcutsPlugin', {
    MethodChannel: class {
      setMethodCallHandler() {}
      invokeMethod(...args) { events.push(args); }
    },
  });
  const plugin = new Shortcuts();
  Shortcuts.handleIncomingWant({parameters: {params: JSON.stringify(action.params)}}, false);
  plugin.onAttachedToEngine({getBinaryMessenger() {}});
  assert.equal(await invoke(plugin, 'takeLaunch'), 'cinema.anime');
  assert.equal(await invoke(plugin, 'takeLaunch'), null);
  Shortcuts.handleIncomingWant({parameters: {params: action.params}}, true);
  assert.deepEqual(events, [['launch', 'cinema.anime']]);
});

test('API 18 起可预览追番卡片，使用安装包名，旧版或系统拒绝时返回不支持', async () => {
  const old = widgets(17);
  assert.equal(await invoke(old.plugin, 'openAnimeFormManager'), false);
  assert.deepEqual(old.sent, []);
  const {plugin, sent, formProvider} = widgets();
  assert.equal(await invoke(plugin, 'openAnimeFormManager'), true);
  assert.equal(sent[0].bundleName, 'org.example.selfsigned');
  assert.equal(sent[0].abilityName, 'SuperXdFormAbility');
  assert.equal(sent[0].parameters['ohos.extra.param.key.form_name'], 'anime_card');
  formProvider.openFormManager = () => { throw new Error('unavailable'); };
  assert.equal(await invoke(plugin, 'openAnimeFormManager'), false);
  plugin.onDetachedFromEngine();
  await assert.rejects(invoke(plugin, 'openAnimeFormManager'), /WIDGET_UNAVAILABLE/);
});

test('续播、今日更新、本周排期分别绑定，校园午夜后仅凭已存快照切换日期', async () => {
  const {add, clock, form, publish, sent} = widgets();
  assert.equal(add('recent', 2).hasRecent, false);
  assert.equal(add('today', 3).rowsJson, '[]');
  assert.equal(add('week', 4).rowsJson, '[]');
  for (const name of ['course_card', 'toolbox_card', 'manga_card']) add(name, 3, name);
  assert.equal(await publish(snapshot), null);
  assert.deepEqual(sent.map(entry => entry.id), ['recent', 'today', 'week']);
  const [small, today, week] = sent.map(entry => entry.data);
  assert.equal(small.hasRecent, true);
  for (const [key, value] of Object.entries(recent)) assert.equal(small[key], value);
  assert.deepEqual(JSON.parse(today.rowsJson), [sunday]);
  assert.deepEqual(JSON.parse(week.rowsJson), [monday, sunday]);
  clock.now += 60000;
  form.onUpdateForm('today');
  assert.deepEqual(JSON.parse(sent.at(-1).data.rowsJson), [monday]);
  form.onUpdateForm('week');
  assert.deepEqual(JSON.parse(sent.at(-1).data.rowsJson), [monday, sunday]);
});

test('Flutter 退出后，三种尺寸重读快照均在点名截止时刻回退为空态', async () => {
  const first = widgets();
  const targetUntilMs = first.clock.now + 1000;
  await first.publish({...snapshot, targetUntilMs});
  assert.equal(JSON.parse(first.values.get('anime_snapshot')).targetUntilMs, targetUntilMs);
  const reopened = widgets(18, first.values);
  reopened.clock.now = targetUntilMs - 1;
  assert.equal(reopened.add('recent', 2).title, recent.title);
  assert.deepEqual(JSON.parse(reopened.add('today', 3).rowsJson), [sunday]);
  assert.deepEqual(JSON.parse(reopened.add('week', 4).rowsJson), [monday, sunday]);
  reopened.clock.now = targetUntilMs;
  for (const id of ['recent', 'today', 'week']) reopened.form.onUpdateForm(id);
  for (const entry of reopened.sent) {
    assert.equal(entry.data.hasRecent, false);
    assert.equal(entry.data.title, '');
    assert.equal(entry.data.rowsJson, '[]');
  }
  assert.equal(reopened.sent.length, 3);
  assert.equal(reopened.add('new', 2).hasRecent, false);
});

test('更新多张卡片期间点名到期，后续交付与已过期的发布均为空态', async () => {
  const {add, clock, formProvider, publish, sent, values} = widgets();
  add('recent', 2);
  add('week', 4);
  const targetUntilMs = clock.now + 1000;
  const update = formProvider.updateForm;
  formProvider.updateForm = async (id, data) => {
    await update(id, data);
    clock.now = targetUntilMs;
  };
  await publish({...snapshot, targetUntilMs});
  assert.equal(sent[0].data.hasRecent, true);
  assert.equal(sent[1].data.rowsJson, '[]');
  await publish({...snapshot, targetUntilMs});
  assert.equal(sent[2].data.hasRecent, false);
  assert.equal(values.has('anime_snapshot'), false);
});

test('主题按队列刷新所有种类，重开后保留续播，复用编号与删除不会串卡', async () => {
  const {add, publish, plugin, values, sent} = widgets();
  add('small', 2);
  add('wide', 3);
  add('reading', 2, 'manga_card');
  assert.equal(values.get('anime_form_ids'), 'small,wide');
  await Promise.all([
    publish(snapshot),
    invoke(plugin, 'theme', {theme: JSON.stringify({mode: 'dark', dark: {accent: 0xff123456}})}),
  ]);
  const refreshed = sent.slice(2);
  assert.deepEqual(refreshed.map(entry => entry.id).sort(), ['reading', 'small', 'wide']);
  assert.ok(refreshed.every(entry => entry.data.accentHex === '#123456'));
  assert.equal(refreshed.find(entry => entry.id === 'small').data.title, recent.title);
  assert.equal(refreshed.find(entry => entry.id === 'reading').data.title, '');
  const reopened = widgets(18, values);
  reopened.form.onUpdateForm('small');
  assert.equal(reopened.sent[0].data.title, recent.title);
  reopened.add('wide', 4, 'course_card');
  reopened.form.onRemoveForm('small');
  assert.equal(values.get('anime_form_ids'), '');
  assert.equal(values.has('form_dim_small'), false);
  await reopened.publish(snapshot);
  assert.equal(reopened.sent.length, 1);
  assert.equal(values.get('form_ids'), 'wide');
  assert.equal(values.get('manga_form_ids'), 'reading');
});

test('每天最多三条，已知时间升序，日期和时间异常条目不入卡', async () => {
  const {add, publish, sent} = widgets();
  add('today', 3);
  add('week', 4);
  const items = [
    {weekday: 8, title: '无效星期', time: '08:00'},
    {weekday: 7, title: '无效时刻', time: '24:00'},
    ...['09:00', '08:00', '10:00', '11:00'].map(time => ({weekday: 7, title: '排期' + time, time})),
    monday,
  ];
  await publish({items});
  const rows = JSON.parse(sent[0].data.rowsJson);
  assert.deepEqual(rows.map(row => row.time), ['08:00', '09:00', '10:00']);
  assert.deepEqual(JSON.parse(sent[1].data.rowsJson), [monday, ...rows]);
  const fullWeek = Array.from({length: 7}, (_, day) => rows.map(row => ({...row, weekday: day + 1}))).flat();
  await publish({items: fullWeek});
  assert.deepEqual(JSON.parse(sent.at(-1).data.rowsJson), fullWeek);
});

test('只保留安全的展示字段，标题、进度、集标签与排期均不能携带凭据或私有直链', async () => {
  const {add, publish, sent, values} = widgets();
  add('small', 2);
  add('week', 4);
  const link = 'https://private.example.test/watch?id=123';
  for (const invalid of [{title: link}, {episodeLabel: 'Cookie: session=abc'}, {progressLabel: 'tOkEn=abc'}]) {
    await publish({
      ...recent, ...invalid, source: link, items: [
        {...monday, cookie: 'session=abc'},
        {...sunday, title: 'token=abc'},
        {...sunday, title: link},
        {...sunday, title: '星'.repeat(81)},
      ],
    });
    assert.equal(sent.at(-2).data.hasRecent, false);
    assert.deepEqual(JSON.parse(sent.at(-1).data.rowsJson), [monday]);
    assert.doesNotMatch(values.get('anime_snapshot'), /cookie|token|session=abc|private\.example|source/i);
    assert.doesNotMatch(JSON.stringify(sent), /cookie|token|session=abc|private\.example|source/i);
  }
});

test('恢复时重验存储边界，损坏或手动修改的快照不能泄漏敏感文本', () => {
  const {add, values} = widgets();
  values.set('anime_snapshot', 'malformed');
  assert.equal(add('small', 2).hasRecent, false);
  assert.equal(add('week', 4).rowsJson, '[]');
  values.set('anime_snapshot', JSON.stringify({
    ...recent, timeZone: 'Asia/Shanghai', episodeLabel: 'token=abc',
    items: [{...sunday, title: 'Cookie: id=abc'}],
  }));
  const reopened = widgets(18, values);
  reopened.form.onUpdateForm('small');
  reopened.form.onUpdateForm('week');
  assert.equal(reopened.sent[0].data.hasRecent, false);
  assert.equal(reopened.sent[1].data.rowsJson, '[]');
  assert.doesNotMatch(JSON.stringify(reopened.sent), /cookie|token/i);
});

test('清空、损坏、超限与写失败均撤下旧内容，课表和漫画快照不受影响', async () => {
  const {add, form, plugin, publish, sent, store, values} = widgets();
  add('small', 2);
  add('week', 4);
  values.set('snapshot_json', 'course');
  values.set('manga_snapshot', 'reading');
  const expectCleared = () => {
    assert.equal(sent.at(-2).data.hasRecent, false);
    assert.equal(sent.at(-2).data.title, '');
    assert.equal(sent.at(-1).data.rowsJson, '[]');
    assert.equal(values.has('anime_snapshot'), false);
    assert.equal(values.get('snapshot_json'), 'course');
    assert.equal(values.get('manga_snapshot'), 'reading');
  };
  await publish(snapshot);
  await publish({items: []});
  expectCleared();
  for (const invalid of [
    '{', '{}', JSON.stringify({items: [], extra: 'x'.repeat(8192)}),
    JSON.stringify({...snapshot, timeZone: 'invalid/zone'}),
    ...[null, 'invalid', 1.5].map(targetUntilMs => JSON.stringify({...recent, targetUntilMs, items: []})),
  ]) {
    await publish(snapshot);
    await assert.rejects(invoke(plugin, 'publishAnime', {snapshot: invalid}), /WIDGET_UPDATE_FAILED/);
    expectCleared();
  }
  await publish(snapshot);
  store.putSync = () => { throw new Error('full'); };
  await assert.rejects(publish(snapshot), /WIDGET_UPDATE_FAILED/);
  expectCleared();
  form.onUpdateForm('small');
  form.onUpdateForm('week');
  expectCleared();
});

test('无痕撤卡部分失败后重启仍可重试，全部刷新成功才清除待撤标记', async () => {
  const first = widgets();
  first.add('recent', 2);
  first.add('week', 4);
  first.add('course', 2, 'course_card');
  await first.publish(snapshot);
  const update = first.formProvider.updateForm;
  first.formProvider.updateForm = async (id, data) => {
    if (id === 'recent') throw new Error('ipc');
    await update(id, data);
  };
  await assert.rejects(first.publish({items: []}), /WIDGET_UPDATE_FAILED/);
  assert.equal(first.sent.at(-1).data.rowsJson, '[]');
  assert.equal(first.values.has('anime_snapshot'), false);
  assert.equal(first.values.get('anime_clear_pending'), true);
  const retry = widgets(18, first.values);
  retry.formProvider.updateForm = async () => { throw new Error('ipc'); };
  await assert.rejects(invoke(retry.plugin, 'retryAnimeClear'), /WIDGET_UPDATE_FAILED/);
  assert.equal(first.values.get('anime_clear_pending'), true);
  const recovered = widgets(18, first.values);
  assert.equal(await invoke(recovered.plugin, 'retryAnimeClear'), null);
  assert.deepEqual(recovered.sent.map(entry => entry.id), ['recent', 'week']);
  assert.equal(recovered.sent[0].data.hasRecent, false);
  assert.equal(recovered.sent[1].data.rowsJson, '[]');
  assert.equal(first.values.has('anime_clear_pending'), false);
  assert.equal(await invoke(recovered.plugin, 'retryAnimeClear'), null);
  assert.equal(recovered.sent.length, 2);
});

test('撤卡重试在发布队列内复核待撤状态，不覆盖已替代的新快照', async () => {
  const first = widgets();
  first.add('recent', 2);
  first.formProvider.updateForm = async () => { throw new Error('ipc'); };
  await assert.rejects(first.publish({items: []}), /WIDGET_UPDATE_FAILED/);
  const reopened = widgets(18, first.values);
  await Promise.all([reopened.publish(snapshot), invoke(reopened.plugin, 'retryAnimeClear')]);
  assert.equal(reopened.sent.length, 1);
  assert.equal(reopened.sent[0].data.title, recent.title);
  assert.equal(JSON.parse(first.values.get('anime_snapshot')).title, recent.title);
  assert.equal(first.values.has('anime_clear_pending'), false);
});

test('撤卡确认写盘失败时保留待撤标记，恢复前台仍能核实并补撤', async () => {
  const current = widgets();
  current.add('recent', 2);
  await current.publish(snapshot);
  const flush = current.store.flushSync;
  current.store.flushSync = () => {
    if (!current.values.has('anime_clear_pending')) throw new Error('failed');
  };
  await assert.rejects(current.publish({items: []}), /WIDGET_UPDATE_FAILED/);
  assert.equal(current.values.get('anime_clear_pending'), true);
  current.store.flushSync = flush;
  const before = current.sent.length;
  await invoke(current.plugin, 'retryAnimeClear');
  assert.equal(current.sent.length, before + 1);
  assert.equal(current.sent.at(-1).data.hasRecent, false);
  assert.equal(current.values.has('anime_clear_pending'), false);
});
