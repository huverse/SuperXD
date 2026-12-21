import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import { stripTypeScriptTypes } from 'node:module';
import { test } from 'node:test';
import { runInNewContext } from 'node:vm';

const directory = new URL('../../ohos/entry/src/main/ets/', import.meta.url);
const page = readFileSync(new URL('pages/Index.ets', directory), 'utf8');
const plugin = stripTypeScriptTypes(
  readFileSync(new URL('plugins/SuperXdTabBarPlugin.ets', directory), 'utf8')
    .replace(/^import [^;]+;/gm, '')
    .replace(/^export /gm, '')
);

test('HdsTabs 使用分档宽度和系统渐隐，重新布局不重复上报占位', () => {
  assert.match(page, /if \(this\.tabMounted && this\.supportsFloatingHds/);
  const style = page.match(/\.barFloatingStyle\(\{([\s\S]*?)\}\)/)[1];
  assert.match(style, /barWidth:\s*\{\s*smallWidth: 320, mediumWidth: 344, largeWidth: 376\s*\}/);
  assert.match(style, /gradientMask:\s*\{\s*maskHeight: 92\s*\}/);
  assert.match(style, /barBottomMargin: FLOATING_BAR_BOTTOM_MARGIN/);
  assert.match(page, /\.barHeight\(FLOATING_BAR_HEIGHT\)/);
  assert.equal(page.match(/\.dispatchHeight\(/g).length, 1);
});

test('API 23 起原生底栏只上报可见高度，转场不重复上报，旧系统不创建控制器', () => {
  // 保留真实状态分发与 Index 观察回调，仅替换 ArkUI 控制器。
  const constants = page.match(/^const FLOATING_BAR_.*$/gm).join('\n');
  const observer = page.slice(
    page.indexOf('SuperXdTabBarCoordinator.getInstance().setObserver('),
    page.indexOf('SuperXdPasteButtonCoordinator.getInstance().setObserver(')
  );
  for (const sdkApiVersion of [22, 23, 26]) {
    const heights = [];
    const selections = [];
    const context = {
      deviceInfo: { sdkApiVersion },
      HdsTabsController: class {
        changeIndex(index) { selections.push(index); }
      },
    };
    const coordinator = runInNewContext(
      plugin + '\n' + constants + '\n' + stripTypeScriptTypes(observer) + '\nSuperXdTabBarCoordinator.getInstance()',
      context
    );
    coordinator.setCallbacks(null, height => heights.push(height));
    const items = [{ title: '今天' }, { title: '服务' }];
    coordinator.applyShow(items, 0, null);
    coordinator.applyGeometry(12, 280, true, false, 0.8, true);
    coordinator.applyShow(items, 1, null);
    assert.equal(context.supportsFloatingHds, sdkApiVersion >= 23);
    assert.equal(!!context.tabsController, sdkApiVersion >= 23);
    assert.deepEqual(selections, sdkApiVersion >= 23 ? [1] : []);
    assert.deepEqual(heights, sdkApiVersion >= 23 ? [78] : []);
    coordinator.applyHide();
    coordinator.applyShow(items, 1, null);
    assert.deepEqual(heights, sdkApiVersion >= 23 ? [78, 78] : []);
  }
});
