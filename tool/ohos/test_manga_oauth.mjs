import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import { stripTypeScriptTypes } from 'node:module';
import { test } from 'node:test';
import { runInNewContext } from 'node:vm';

const read = path => readFileSync(new URL('../../ohos/entry/src/main/' + path, import.meta.url), 'utf8');
const source = read('ets/plugins/SuperXdMangaOAuthPlugin.ets');
const script = stripTypeScriptTypes(source.replace(/^import [^;]+;/gm, '').replace(/^export /gm, ''));
const action = 'ohos.want.action.viewData';
const callback = 'superxd-manga://oauth/mangabaka?code=synthetic&state=nonce';
const addRepo = 'superxd-manga://add-repo?url=' + encodeURIComponent('https://repo.example.com/catalog.json');

const setup = () => {
  const events = [];
  let handler;
  let timer;
  const Plugin = runInNewContext(script + '\nSuperXdMangaOAuthPlugin', {
    MethodChannel: class {
      constructor(_messenger, name) { assert.equal(name, 'superxd/manga_oauth'); }
      setMethodCallHandler(listener) { handler = listener; }
      invokeMethod(method, value) { events.push([method, value]); }
    },
    setTimeout(expire, milliseconds) {
      assert.equal(milliseconds, 600000);
      timer = expire;
      return 1;
    },
    clearTimeout() { timer = undefined; },
  });
  const plugin = new Plugin();
  const attach = () => plugin.onAttachedToEngine({ getBinaryMessenger() {} });
  const take = () => {
    let result;
    handler.onMethodCall({ method: 'takePending' }, { success(value) { result = value; } });
    return result;
  };
  return { plugin, events, attach, take, expire: () => timer() };
};

test('漫画授权冷启动只领取一次，Dart 就绪后热启动直接交付原始片段', () => {
  const { plugin, events, attach, take } = setup();
  const want = { action, uri: callback, parameters: { route: 'nav.today' } };
  assert.equal(plugin.consume(want), true);
  assert.equal(want.uri, '');
  assert.equal(Object.keys(want.parameters).length, 0);
  attach();
  assert.equal(events.length, 0);
  assert.equal(take(), callback);
  assert.equal(take(), null);
  for (const provider of ['bangumi', 'mangabaka', 'anilist', 'myanimelist', 'shikimori']) {
    const uri = 'superxd-manga://oauth/' + provider + '#error=access_denied&state=fixture';
    assert.equal(plugin.consume({ action, uri }), true);
    assert.deepEqual(events.pop(), ['callback', uri]);
    assert.equal(take(), null);
  }
});

test('仓库链接冷启动只领取一次，热启动原样交付指纹和编码后的目录地址', () => {
  const { plugin, events, attach, take } = setup();
  const want = { action, uri: addRepo, parameters: { route: 'nav.today' } };
  assert.equal(plugin.consume(want), true);
  assert.equal(want.uri, '');
  assert.equal(Object.keys(want.parameters).length, 0);
  attach();
  assert.equal(take(), addRepo);
  assert.equal(take(), null);
  const uri = addRepo + '&fingerprint=' + 'AB'.repeat(32);
  assert.equal(plugin.consume({ action, uri }), true);
  assert.deepEqual(events, [['callback', uri]]);
  assert.equal(take(), null);
});

test('引擎已挂载但 Dart 未就绪时先暂存，超时或卸载后清除', () => {
  const { plugin, events, attach, take, expire } = setup();
  attach();
  plugin.consume({ action, uri: callback });
  expire();
  assert.equal(take(), null);
  plugin.onDetachedFromEngine();
  attach();
  plugin.consume({ action, uri: callback });
  plugin.onDetachedFromEngine();
  attach();
  assert.equal(take(), null);
  assert.equal(events.length, 0);
});

test('拒收非法协议、伪造来源和非授权动作，错误输入不覆盖有效回调也不记日志', () => {
  const { plugin, events, attach, take } = setup();
  attach();
  const invalid = [
    callback.replace('superxd-manga:', 'https:'),
    callback.replace('oauth/', 'oauth.invalid/'),
    callback.replace('oauth/', 'user@oauth/'),
    callback.replace('oauth/', 'oauth:443/'),
    callback.replace('oauth/', '%6fauth/'),
    callback.replace('mangabaka', 'unknown'),
    callback.replace('mangabaka', 'bangumi/../mangabaka'),
    callback + '\n&state=duplicate',
    callback + 'x'.repeat(8192),
    'superxd-manga://oauth/mangabaka',
    addRepo.replace('superxd-manga:', 'http:'),
    addRepo.replace('add-repo', 'user@add-repo'),
    addRepo.replace('add-repo', 'add-repo:443'),
    addRepo.replace('add-repo', 'add-repo/other'),
    addRepo.replace('?', '#'),
    addRepo + '\n',
    addRepo + 'x'.repeat(8192),
    'superxd-manga://add-repo?',
  ];
  const reject = () => {
    for (const uri of invalid) plugin.consume({ action, uri });
    plugin.consume({ action: 'ohos.want.action.sendData', uri: callback });
    assert.equal(plugin.consume({ action: 'action.system.home' }), false);
  };
  plugin.consume({ action, uri: callback });
  reject();
  assert.equal(take(), callback);
  reject();
  assert.equal(events.length, 0);
  assert.equal(take(), null);
  assert.doesNotMatch(source, /hilog|console\.|[Ll]og\./);
});

test('EntryAbility 先拦截漫画 OAuth 和仓库链接，再分发其它 Want', () => {
  const ability = JSON.parse(read('module.json5')).module.abilities.find(item => item.name === 'EntryAbility');
  assert.deepEqual(ability.skills.find(skill => skill.actions.includes(action)), {
    actions: [action], entities: ['entity.system.browsable'],
    uris: [{ scheme: 'superxd-manga', host: 'oauth' }, { scheme: 'superxd-manga', host: 'add-repo' }],
  });
  const entry = read('ets/entryability/EntryAbility.ets');
  assert.match(entry, /onCreate\(want:[^}]*this\.mangaOAuth\.consume\(want\)/);
  assert.match(entry, /onNewWant\(want:[^}]*this\.mangaOAuth\.consume\(want\)[^}]*super\.onNewWant/);
  assert.match(entry, /plugins\.add\(this\.mangaOAuth\)/);
});
