import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import { stripTypeScriptTypes } from 'node:module';
import { test } from 'node:test';
import { runInNewContext } from 'node:vm';

const plugins = new URL('../../ohos/entry/src/main/ets/plugins/', import.meta.url);
const script = stripTypeScriptTypes(['NativeError', 'SuperXdCalendarExportPlugin']
  .map(name => readFileSync(new URL(name + '.ets', plugins), 'utf8'))
  .join('\n').replace(/^import [^;]+;/gm, '').replace(/^export /gm, ''));
const account = { name: 'superxd_schedule', type: 'local', displayName: 'SuperXD 课表' };
const permissions = ['ohos.permission.READ_CALENDAR', 'ohos.permission.WRITE_CALENDAR'];
const termKey = '2026-0';
function event(title = '实验课', start = Date.UTC(2026, 8, 7)) {
  return new Map(Object.entries({
    title, location: '实验室', description: '第1周', startTime: start, endTime: start + 3600000,
  }));
}

class EventFilter {
  static filterByTime(start, end) {
    return Object.assign(new EventFilter(), { start, end });
  }
}

function setup(sdkApiVersion = 26) {
  const state = {
    granted: [], answers: [0, 0], requests: [], operations: [], events: [], account,
    exists: false, config: undefined, shared: [], logs: [], managers: 0, queries: [],
  };
  let next = 1;
  const calendar = state.calendar = {
    id: 1,
    getAccount: () => state.account,
    getConfig() {
      state.operations.push('getConfig');
      if (state.failConfig === 'get') throw { code: 41, message: '实验课' };
      return state.config;
    },
    async setConfig(config) {
      await Promise.resolve();
      state.operations.push('setConfig');
      if (state.failConfig === 'set') throw { code: 42, message: '实验课' };
      state.config = { ...config };
    },
    getEvents(...args) {
      state.queries.push(args);
      if (args.length && !(args[0] instanceof EventFilter)) {
        throw new TypeError('test (type == napi_object) failed: type error!');
      }
      state.operations.push('query');
      return Promise.resolve(state.events.map(({id, identifier}) => ({id, identifier})));
    },
    async addEvents(batch) {
      state.operations.push('add ' + batch.length);
      if (state.failBatch === batch.length) throw { code: 23900004, message: '实验课' };
      for (const item of batch) state.events.push({ ...item, id: next++ });
    },
    async deleteEvents(ids) {
      state.operations.push('delete ' + ids.length);
      state.events = state.events.filter(item => !ids.includes(item.id));
    },
  };
  const others = [
    { ...account, name: 'default' },
    { ...account, type: 'other' },
    { ...account, name: 'other' },
  ].map((other, i) => ({
    id: i + 2,
    getAccount: () => other,
    getConfig: () => state.operations.push('foreign config'),
    getEvents: () => state.operations.push('foreign query'),
  }));
  const manager = {
    async getAllCalendars() {
      state.operations.push('list');
      if (state.lookupError) throw { code: state.lookupError };
      return state.exists ? [...others, calendar] : others;
    },
    async createCalendar(input) {
      assert.deepEqual({ ...input }, account);
      state.operations.push('create');
      state.exists = true;
      return calendar;
    },
  };
  state.context = {
    applicationInfo: { accessTokenId: 1 },
    async startAbility(want) {
      state.want = want;
      if (state.noViewer) throw { code: 42 };
    },
  };
  const log = (...args) => state.logs.push(args);
  const Plugin = runInNewContext(script + '\nSuperXdCalendarExportPlugin', {
    SuperXdHostState: { getInstance: () => ({ getAbilityContext: () => state.context }) },
    abilityAccessCtrl: {
      GrantStatus: { PERMISSION_GRANTED: 0 },
      createAtManager: () => ({
        checkAccessTokenSync: (token, permission) => state.granted.includes(permission) ? 0 : -1,
        async requestPermissionsFromUser(context, list) {
          state.requests.push([...list]);
          state.granted.push(...list.filter((_, i) => state.answers[i] === 0));
          return { authResults: state.answers };
        },
      }),
    },
    deviceInfo: { sdkApiVersion },
    calendarManager: {
      EventFilter,
      CalendarType: { LOCAL: 'local' }, EventType: { NORMAL: 0 },
      getCalendarManager() { state.managers++; return manager; },
    },
    hilog: { warn: log, error: log },
    fileUri: { getUriFromPath: path => 'file://' + path },
    wantConstant: { Flags: { FLAG_AUTH_READ_URI_PERMISSION: 1 } },
    utd: { getUniformDataTypeByFilenameExtension: () => 'calendar' },
    systemShare: {
      SharedData: class { constructor(data) { Object.assign(this, data); } },
      ShareController: class {
        constructor(data) { this.data = data; }
        async show() { state.shared.push(this.data); }
      },
      SharePreviewMode: { DEFAULT: 0 }, SelectionMode: { SINGLE: 0 },
    },
  });
  const plugin = new Plugin();
  state.call = (method, args = {}) => new Promise((resolve, reject) => {
    plugin.onMethodCall({ method, argument: name => args[name] }, {
      success: value => resolve(typeof value === 'string' ? value : Object.fromEntries(value)),
      error: reject, notImplemented: reject,
    });
  });
  state.sync = (args = {}) => state.call('syncTerm', { termKey, termLabel: '第一学期', events: [event()], ...args });
  state.clear = () => state.call('clearTerm', { termKey });
  return state;
}

test('任一权限被拒不访问日历，清理不主动索权', async () => {
  const f = setup();
  f.answers = [0, -1];
  const denied = { ok: false, reason: 'permission_denied' };
  assert.deepEqual(await f.sync(), denied);
  assert.deepEqual(await f.clear(), denied);
  assert.deepEqual(f.requests, [permissions]);
  assert.equal(f.managers, 0);
});

for (const version of [19, 20, 26]) {
  test(`API ${version} 同步和清理按系统版本查询日程标识`, async () => {
    const f = setup(version);
    assert.deepEqual(await f.sync(), { ok: true, written: 1, removed: 0 });
    assert.deepEqual(await f.clear(), { ok: true, removed: 1 });
    assert.equal(f.queries.length, 2);
    for (const args of f.queries) {
      if (version >= 20) {
        assert.deepEqual(args, []);
      } else {
        assert.equal(args.length, 2);
        assert.deepEqual(args[0], EventFilter.filterByTime(1000000000000, 4102444800000));
        assert.deepEqual([...args[1]], ['id', 'identifier']);
      }
    }
  });
}

test('首次只创建本机专属账户，课前提醒默认 15 分钟，可自定或关闭', async () => {
  const f = setup();
  assert.deepEqual(await f.sync(), { ok: true, written: 1, removed: 0 });
  assert.deepEqual(f.operations, ['list', 'create', 'getConfig', 'setConfig', 'query', 'add 1']);
  assert.deepEqual(f.config, { enableReminder: true });
  const first = f.events[0];
  assert.equal(first.title, '实验课');
  assert.equal(first.location.location, '实验室');
  assert.equal(first.description, '第1周');
  assert.equal(first.type, 0);
  assert.deepEqual([...first.reminderTime], [15]);
  for (const minutes of [5, 0, -1]) {
    assert.equal((await f.sync({ reminderMinutes: minutes })).ok, true);
    assert.equal(f.events[0].identifier, first.identifier);
    if (minutes > 0) assert.deepEqual([...f.events[0].reminderTime], [minutes]);
    else assert.equal(Object.hasOwn(f.events[0], 'reminderTime'), false);
  }
  assert.deepEqual(f.requests, [permissions]);
});

test('已有专属账户只在提醒关闭时启用，空地点和纯空白地点省略字段', async () => {
  const f = setup();
  f.exists = true;
  f.config = { enableReminder: false };
  const events = ['', '  \t', ' 实验室 '].map(place => event().set('location', place));
  assert.deepEqual(await f.sync({ events }), { ok: true, written: 3, removed: 0 });
  assert.deepEqual(f.operations, ['list', 'getConfig', 'setConfig', 'query', 'add 3']);
  assert.deepEqual(f.config, { enableReminder: true });
  for (const item of f.events.slice(0, 2)) assert.equal(Object.hasOwn(item, 'location'), false);
  assert.deepEqual({ ...f.events[2].location }, { location: ' 实验室 ' });
});

test('读取或开启提醒失败只警告错误码，仍写入日程', async () => {
  for (const [step, code] of [['get', 41], ['set', 42]]) {
    const f = setup();
    f.failConfig = step;
    assert.deepEqual(await f.sync(), { ok: true, written: 1, removed: 0 });
    assert.equal(f.events.length, 1);
    assert.equal(f.logs.length, 1);
    assert.equal(f.logs[0].at(-1), code);
    assert.doesNotMatch(JSON.stringify(f.logs), /实验课/);
  }
});

test('连续调课先删后写，保留前缀相似的另一学期和无标记事件，按学期清理', async () => {
  const f = setup();
  await f.sync({ termKey: termKey + '1', events: [event('另一个学期')] });
  f.events.push({id: 99, title: '无标记'});
  f.operations.length = 0;
  const [, result] = await Promise.all([f.sync(), f.sync({ events: [event('调课', Date.UTC(2027, 0, 1))] })]);
  assert.deepEqual(result, { ok: true, written: 1, removed: 1 });
  assert.deepEqual(f.operations, ['list', 'getConfig', 'query', 'add 1', 'list', 'getConfig', 'query', 'delete 1', 'add 1']);
  assert.deepEqual(f.events.map(item => item.title), ['另一个学期', '无标记', '调课']);
  assert.deepEqual(await f.clear(), { ok: true, removed: 1 });
  assert.deepEqual(f.events.map(item => item.title), ['另一个学期', '无标记']);
  assert.deepEqual(await f.clear(), { ok: true, removed: 0 });
});

test('分批失败只返回错误码，重新同步清掉残留，批量清理也有限额', async () => {
  const f = setup();
  const events = Array.from({ length: 203 }, () => event());
  f.failBatch = 3;
  assert.deepEqual(await f.sync({ events }), { ok: false, reason: 'calendar_error', code: 23900004 });
  assert.deepEqual(f.logs, [[0, 'SuperXdCalendarExport', 'replaceTerm failed code=%{public}d', 23900004]]);
  f.failBatch = null;
  f.operations.length = 0;
  assert.deepEqual(await f.sync({ events }), { ok: true, written: 203, removed: 200 });
  assert.equal(new Set(f.events.map(item => item.identifier)).size, 203);
  assert.deepEqual(f.operations, ['list', 'getConfig', 'query', 'delete 100', 'delete 100', 'add 100', 'add 100', 'add 3']);
  assert.deepEqual(await f.clear(), { ok: true, removed: 203 });
  assert.equal(f.events.length, 0);
});

test('只有默认和其他账户时清理不创建，枚举异常不能当作账户缺失', async () => {
  const f = setup();
  f.granted = [...permissions];
  assert.deepEqual(await f.clear(), { ok: true, removed: 0 });
  f.lookupError = 23900003;
  assert.deepEqual(await f.clear(), { ok: false, reason: 'calendar_error', code: 23900003 });
  assert.deepEqual(f.logs, [[0, 'SuperXdCalendarExport', 'replaceTerm failed code=%{public}d', 23900003]]);
  assert.deepEqual(await f.sync(), { ok: false, reason: 'calendar_error', code: 23900003 });
  assert.deepEqual(f.operations, ['list', 'list', 'list']);
});

test('已有或新建日历的 ID 无效、创建返回错误账户时均不配置或读写日程', async () => {
  for (const [exists, id, result] of [
    [true, 0, account], [true, -1, account], [false, 0, account], [false, -1, account],
    [false, 1, { ...account, name: 'default' }], [false, 1, { ...account, type: 'other' }],
  ]) {
    const f = setup();
    f.exists = exists;
    f.calendar.id = id;
    f.account = result;
    assert.equal((await f.sync()).reason, 'calendar_error');
    assert.deepEqual(f.operations, exists ? ['list'] : ['list', 'create']);
  }
});

test('空学期、无效时段与缺少上下文不动旧日程', async () => {
  const f = setup();
  assert.equal((await f.sync({ termKey: ' ' })).ok, false);
  assert.equal((await f.sync({ events: [event(), event().set('endTime', 1)] })).ok, false);
  f.context = null;
  assert.equal((await f.sync()).ok, false);
  assert.equal(f.managers, 0);
  assert.deepEqual(f.requests, []);
});

test('open 仍用 viewData 打开 .ics，失败才交系统分享，均不索权', async () => {
  const f = setup();
  const path = '/cache/test.ics';
  assert.equal(await f.call('open', { path }), 'calendar');
  assert.equal(f.want.type, 'text/calendar');
  assert.equal(f.want.action, 'ohos.want.action.viewData');
  assert.equal(f.want.uri, 'file://' + path);
  assert.equal(f.shared.length, 0);
  f.noViewer = true;
  assert.equal(await f.call('open', { path: f.want.uri }), 'share');
  assert.equal(f.shared[0].uri, 'file://' + path);
  assert.deepEqual(f.requests, []);
  assert.equal(f.managers, 0);
});
