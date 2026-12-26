// 执行真实通道分发和日期回调，只替换宿主窗口与系统接口。
import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import { stripTypeScriptTypes } from 'node:module';
import { test } from 'node:test';
import { runInNewContext } from 'node:vm';

const file = new URL('../../ohos/entry/src/main/ets/plugins/SuperXdNativeUiPlugin.ets', import.meta.url);
const source = stripTypeScriptTypes(readFileSync(file, 'utf8').replace(/^import [^;]+;/gm, '').replace('export class', 'class'));

function setup(api = 26) {
  const modes = [];
  const bars = [];
  const dialogs = [];
  const win = {
    setWindowSystemBarProperties: properties => bars.push(properties),
    getUIContext: () => ({ showDatePickerDialog: options => dialogs.push(options) }),
  };
  const Plugin = runInNewContext(source + '\nSuperXdNativeUiPlugin', {
    deviceInfo: { sdkApiVersion: api },
    SuperXdHostState: { getInstance: () => ({ getMainWindow: () => win }) },
    ConfigurationConstant: { ColorMode: { COLOR_MODE_DARK: 0, COLOR_MODE_LIGHT: 1, COLOR_MODE_NOT_SET: -1 } },
  });
  const plugin = new Plugin();
  plugin.appContext = { getApplicationContext: () => ({ setColorMode: mode => modes.push(mode) }) };
  function call(method, args = {}) {
    const replies = [];
    plugin.onMethodCall({ method, argument: key => args[key] ?? null }, {
      success: value => replies.push(value),
      error: code => replies.push(code),
      notImplemented: () => replies.push('notImplemented'),
    });
    return replies;
  }
  return { modes, bars, dialogs, call };
}

const dates = { first: '2000-01-01', last: '2100-01-01', initial: '2028-02-29' };

test('外观同步覆盖与跟随系统，滚轮和按钮使用最新颜色，确认与取消只响应一次', () => {
  const { modes, bars, dialogs, call } = setup();
  assert.deepEqual(call('appearance', { mode: 'dark', dark: true, tint: 0xffab1234 }), [null]);
  const accepted = call('date', dates);
  const dark = dialogs[0];
  assert.equal(dark.selectedTextStyle.color, '#AB1234');
  assert.equal(dark.acceptButtonStyle.fontColor, '#AB1234');
  assert.equal(dark.cancelButtonStyle.fontColor, '#9AA5B4');
  assert.equal(dark.start.getFullYear(), 2000);
  assert.equal(dark.end.getFullYear(), 2100);
  dark.onDateAccept(dark.selected);
  dark.onCancel();
  assert.deepEqual(accepted, ['2028-02-29']);
  call('appearance', { mode: 'dark', dark: true, tint: 0xff123456 });
  call('appearance', { mode: 'light', dark: false, tint: 0xff00abcd });
  call('appearance', { mode: 'system', dark: false });
  assert.deepEqual(modes, [0, 1, -1]);
  assert.equal(bars[0].statusBarContentColor, '#FFFFFFFF');
  assert.equal(bars.at(-1).statusBarContentColor, '#FF111827');
  const canceled = call('date', dates);
  const light = dialogs[1];
  assert.equal(light.selectedTextStyle.color, '#00ABCD');
  assert.equal(light.acceptButtonStyle.fontColor, '#00ABCD');
  assert.equal(light.cancelButtonStyle.fontColor, '#5F6B7A');
  light.onCancel();
  light.onDateAccept(light.selected);
  assert.deepEqual(canceled, [null]);
  assert.deepEqual(call('date', { ...dates, initial: 'invalid' }), ['BAD_ARGUMENTS']);
  assert.equal(dialogs.length, 2);
});

test('日期选择器防并发叠弹且异常消失（onDidDisappear）绝不挂起 Future', () => {
  const { dialogs, call } = setup();
  const first = call('date', dates);
  assert.equal(dialogs.length, 1);
  // 正在打开时并发再次调用直接返回 null，不再叠弹第二个滚轮
  const concurrent = call('date', dates);
  assert.deepEqual(concurrent, [null]);
  assert.equal(dialogs.length, 1);

  // 未触发 onCancel/onDateAccept 时的异常消失由 onDidDisappear 兜底收尾
  dialogs[0].onDidDisappear();
  assert.deepEqual(first, [null]);

  // 正常确认后重新打开新选择器，前一次迟到的 onDidDisappear 不得误解当前活动锁
  const second = call('date', dates);
  assert.equal(dialogs.length, 2);
  dialogs[1].onDateAccept(dialogs[1].selected);
  assert.deepEqual(second, ['2028-02-29']);

  const third = call('date', dates);
  assert.equal(dialogs.length, 3);
  dialogs[1].onDidDisappear(); // 上一个对话框的迟到回调
  assert.deepEqual(third, []); // 第三个仍在屏
  assert.deepEqual(call('date', dates), [null]); // 活动锁未被上一个误清
  dialogs[2].onCancel();
  assert.deepEqual(third, [null]);
});

test('按系统 API 返回材质能力，菜单和确认不再由原生处理', () => {
  for (const api of [23, 25, 26]) {
    const { call } = setup(api);
    const [info] = call('materialInfo');
    assert.equal(info.get('sdkApiVersion'), api);
    assert.equal(info.get('immersiveSupported'), api >= 26);
    assert.deepEqual(call('menu'), ['notImplemented']);
    assert.deepEqual(call('alert'), ['notImplemented']);
  }
});
