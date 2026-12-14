import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import { stripTypeScriptTypes } from 'node:module';
import { test } from 'node:test';
import { runInNewContext } from 'node:vm';

const source = readFileSync(new URL('../../ohos/entry/src/main/ets/plugins/SuperXdDropPlugin.ets', import.meta.url), 'utf8');
const code = stripTypeScriptTypes(source.replace(/^import [^;]+;/gm,'').replace(/^export /gm,'')) + '\nSuperXdDropPlugin';
const type = {PLAIN_TEXT:'text', HYPERLINK:'link', IMAGE:'image', FILE:'file', FILE_URI:'uri', PDF:'pdf'};
const record = (kind, value) => ({getType:()=>kind, getValue:()=>value});
const root = '/cache/ohos_drop';

function setup(applicationInfo) {
  const events = [], errors = [], opened = [], closed = [];
  let exists = false, cleared = 0, remaining = 0;
  const fs = {
    size: 5, written: 0, OpenMode:{READ_ONLY:0, CREATE:1, WRITE_ONLY:2, TRUNC:4},
    accessSync(path) { assert.equal(path,root); return exists; },
    rmdirSync(path) { assert.equal(path,root); exists=false; cleared++; },
    mkdirSync(path) { assert.equal(path,root); exists=true; },
    openSync(path,mode) {
      opened.push({path,mode});
      if (!mode) remaining = fs.size;
      return {fd: mode ? 2 : 1};
    },
    statSync() { return {size:fs.size,isFile:()=>true}; },
    async read(_, buffer) {
      const count = Math.min(remaining,buffer.byteLength);
      remaining -= count;
      return count;
    },
    async write(_, buffer, {length}) { fs.written+=length; return length; },
    closeSync(file) { closed.push(file.fd); },
  };
  const Plugin = runInNewContext(code, {
    fileIo:fs, uniformTypeDescriptor:{UniformDataType:type,
      getUniformDataTypeByFilenameExtension:ext=>ext,
      getTypeDescriptor:ext=>ext==='.unknown'?null:{mimeTypes:[ext==='.pdf'?'application/pdf':'image/png']}},
    hilog:{warn(...args){errors.push(args);}}, nativeErrorCode:e=>e.code??-1,
    MethodChannel:class {
      setMethodCallHandler() {}
      invokeMethod(method, value) { events.push({method,...Object.fromEntries(value)}); }
    },
  });
  const plugin = new Plugin();
  const attach = () => plugin.onAttachedToEngine({getBinaryMessenger(){}});
  const take = () => {
    let result;
    plugin.onMethodCall({method:'takePending'}, {success:value=>result=value&&Object.fromEntries(value)});
    return result;
  };
  const drop = (...records) => {
    Plugin.handleDropEvent({cacheDir:'/cache',applicationInfo}, {getData:()=>({getRecords:()=>records})});
    return Plugin.queue;
  };
  return {attach,take,drop,plugin,fs,events,errors,opened,closed,cleared:()=>cleared};
}

test('冷启动只取一次，热启动直推，控制字符、长度、引擎解绑和连续拖入', async () => {
  const f=setup();
  await f.drop(record('text',{textContent:'过期'}));
  f.attach();
  await f.drop(record('link',{url:'https://b23.tv/\x00demo\n'}));
  assert.deepEqual(f.take(),{kind:'link',text:'https://b23.tv/demo'});
  assert.equal(f.take(),null);
  await f.drop(record('text','x'.repeat(6000)));
  assert.deepEqual(f.events.pop(),{method:'onDrop',kind:'text',text:'x'.repeat(4096)});
  await f.drop({getType:()=>type.PLAIN_TEXT, getValue(){throw {code:401};}, textContent:'旧式记录'});
  assert.equal(f.events.pop().text,'旧式记录');
  f.plugin.onDetachedFromEngine({});
  await Promise.all([f.drop(record('text','旧')),f.drop(record('text','新'))]);
  f.attach();
  assert.deepEqual(f.take(),{kind:'text',text:'新'});
  assert.equal(f.events.length,0);
});

test('文件和图片只用外部授权 URI，拷入固定缓存，下一次拖入清理', async () => {
  const f=setup();
  f.attach();
  f.take();
  await f.drop(...['/data/private','file:///data/private','file://docs/%2e%2e/private','https://example.org/a.pdf',
    'file://com.superxd.superxd/data/private'].map(uri=>record('file',{uri})));
  assert.equal(f.opened.length,0);
  await f.drop(record('uri',{oriUri:'file://docs/fixture.pdf?key=hidden'}));
  assert.equal(f.opened[0].mode,0);
  assert.equal(f.fs.written,5);
  assert.deepEqual(f.closed,[2,1]);
  assert.deepEqual(f.events.pop(),{method:'onDrop',kind:'file',path:root+'/drop-2.pdf',mimeType:'application/pdf'});
  await f.drop(record('image',{imageUri:'file://media/demo.png'}));
  assert.equal(f.cleared(),1);
  assert.equal(f.events.pop().mimeType,'image/png');
  await f.drop(record('text','文字'));
  assert.equal(f.cleared(),2);
});

test('拒绝当前沙盒包的文件，包名为空时回退到默认包名', async () => {
  const sandbox = 'com.superxd.superxd.sandbox0';
  for (const name of [sandbox, '']) {
    const f = setup({name});
    await f.drop(record('file', `file://${name || 'com.superxd.superxd'}/data/private`));
    assert.equal(f.opened.length, 0);
    assert.equal(f.take(), null);
  }
});

test('未知扩展名没有类型描述符时保留记录的 MIME 类型且不报错', async () => {
  const f = setup();
  await f.drop(record('image', 'file://media/demo.unknown'));
  assert.equal(f.take().mimeType, 'image/*');
  assert.deepEqual(f.errors, []);
});

test('20 MiB 上限含边界，拒绝过大和途中增长，写入失败关句柄且只记错误码', async () => {
  const f=setup();
  f.attach();
  f.take();
  const file = record('pdf','file://docs/private.pdf');
  f.fs.size=20*1024*1024;
  await f.drop(file);
  assert.equal(f.events.pop().mimeType,'application/pdf');
  assert.equal(f.fs.written,f.fs.size);
  f.fs.size++;
  await f.drop(file);
  assert.deepEqual(f.closed,[2,1,1]);
  f.fs.size=1;
  f.fs.read=async (_,buffer)=>buffer.byteLength;
  await f.drop(file);
  f.fs.write=async ()=>{throw Object.assign(new Error('private.pdf'),{code:42});};
  await f.drop(file);
  assert.equal(f.errors.at(-1).at(-1),42);
  assert.doesNotMatch(JSON.stringify(f.errors),/private|file:|cache/);
  assert.equal(f.events.length,0);
  assert.deepEqual(f.closed,[2,1,1,2,1,2,1]);
  assert.equal(f.cleared(),3);
});
