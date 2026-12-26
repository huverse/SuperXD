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

test('HdsTabs 支持 4/5 栏分档宽度、自定义圆点色和系统渐隐，重新布局不重复上报占位', () => {
  assert.match(page, /if \(this\.tabMounted && this\.supportsFloatingHds/);
  const style = page.match(/\.barFloatingStyle\(\{([\s\S]*?)\}\)/)[1];
  assert.match(style, /smallWidth: 320, mediumWidth: 344, largeWidth: 376/);
  assert.match(style, /smallWidth: 344, mediumWidth: 368, largeWidth: 396/);
  assert.match(style, /gradientMask:\s*\{\s*maskHeight: 92\s*\}/);
  assert.match(style, /barBottomMargin: FLOATING_BAR_BOTTOM_MARGIN/);
  assert.match(page, /\.barHeight\(FLOATING_BAR_HEIGHT\)/);
  assert.match(page, /badgeColor:\s*this\.tabItems\[index\]\.dotColorHex/);
  assert.match(page, /if \(this\.tabItems\.length >= 5\)/);
  assert.equal(page.match(/\.dispatchHeight\(/g).length, 1);
});

test('支持主壳 4 栏与漫画/动漫 5 栏全量鸿蒙符号解析、自动实心推导及自定义 dotColorHex', () => {
  const invoked = [];
  class MockMethodChannel {
    setMethodCallHandler(handler) { this.handler = handler; }
    invokeMethod(method, args) { invoked.push({ method, args }); }
  }
  const exportsObj = runInNewContext(
    plugin + '\n({ resolveTabSymbol, resolveSelectedSymbolName, SuperXdTabBarCoordinator, SuperXdTabBarPlugin })',
    {
      deviceInfo: { sdkApiVersion: 26 },
      MethodChannel: MockMethodChannel,
      hilog: { debug() {} },
      $r: name => name,
    }
  );
  const expectedSymbols = {
    'calendar': 'sys.symbol.calendar',
    'calendar.fill': 'sys.symbol.calendar_fill',
    'square.grid.2x2': 'sys.symbol.square_grid_2x2',
    'square.grid.2x2.fill': 'sys.symbol.square_fill_grid_2x2',
    'message': 'sys.symbol.message',
    'message.fill': 'sys.symbol.message_fill',
    'person': 'sys.symbol.person',
    'person.fill': 'sys.symbol.person_fill',
    'books.vertical': 'sys.symbol.bookshelf',
    'books.vertical.fill': 'sys.symbol.books_vertical_fill',
    'bell': 'sys.symbol.bell',
    'bell.fill': 'sys.symbol.bell_fill',
    'clock.arrow.circlepath': 'sys.symbol.arrow_counterclockwise_clock',
    'clock.arrow.circlepath.fill': 'sys.symbol.arrow_counterclockwise_clock_fill',
    'safari': 'sys.symbol.discover',
    'safari.fill': 'sys.symbol.discover_fill',
    'heart': 'sys.symbol.heart',
    'heart.fill': 'sys.symbol.heart_fill',
    'ellipsis': 'sys.symbol.more',
    'ellipsis.fill': 'sys.symbol.more_fill',
  };
  for (const [sf, ohosSym] of Object.entries(expectedSymbols)) {
    assert.equal(exportsObj.resolveTabSymbol(sf), ohosSym);
  }
  for (const base of ['calendar', 'books.vertical', 'bell', 'clock.arrow.circlepath', 'safari', 'heart', 'ellipsis']) {
    assert.equal(exportsObj.resolveSelectedSymbolName(base, base), `${base}.fill`);
  }

  const tabPlugin = new exportsObj.SuperXdTabBarPlugin(null);
  tabPlugin.onAttachedToEngine({ getBinaryMessenger: () => ({}) });
  const rawItems = [
    new Map([['title', '书架'], ['symbol', 'books.vertical'], ['selectedSymbol', 'books.vertical'], ['badge', 0], ['dot', false]]),
    new Map([['title', '更新'], ['symbol', 'bell'], ['selectedSymbol', 'bell.fill'], ['badge', 4], ['dot', false]]),
    new Map([['title', '历史'], ['symbol', 'clock.arrow.circlepath'], ['selectedSymbol', 'clock.arrow.circlepath'], ['badge', 0], ['dot', false]]),
    new Map([['title', '浏览'], ['symbol', 'safari'], ['selectedSymbol', 'safari.fill'], ['badge', 0], ['dot', false]]),
    new Map([['title', '更多'], ['symbol', 'ellipsis'], ['selectedSymbol', 'ellipsis'], ['badge', 0], ['dot', true], ['dotColor', 0xFFD97706]]),
  ];
  const replies = [];
  tabPlugin.onMethodCall(
    {
      method: 'show',
      argument: key => ({ items: rawItems, selected: 1, tint: 0xFF1E7E6C }[key] ?? null),
    },
    { success: v => replies.push(v), notImplemented: () => replies.push('ni') }
  );
  const snap = exportsObj.SuperXdTabBarCoordinator.getInstance().getSnapshot();
  assert.equal(snap.items.length, 5);
  assert.equal(snap.items[0].selectedSymbol, 'books.vertical.fill');
  assert.equal(snap.items[2].selectedSymbol, 'clock.arrow.circlepath.fill');
  assert.equal(snap.items[4].selectedSymbol, 'ellipsis.fill');
  assert.equal(snap.items[4].dot, true);
  assert.equal(snap.items[4].dotColorHex, '#D97706');
  assert.equal(snap.items[0].dotColorHex, '#E53935');
});

test('API 23 起原生底栏支持 4↔5 栏安全重建控制器与重新上报高度，旧系统不创建控制器', () => {
  // 保留真实状态分发与 Index 观察回调，仅替换 ArkUI 控制器。
  const constants = page.match(/^const FLOATING_BAR_.*$/gm).join('\n');
  const observer = page.slice(
    page.indexOf('SuperXdTabBarCoordinator.getInstance().setObserver('),
    page.indexOf('SuperXdPasteButtonCoordinator.getInstance().setObserver(')
  );
  for (const sdkApiVersion of [22, 23, 26]) {
    const heights = [];
    const selections = [];
    let controllerCreates = 0;
    const context = {
      deviceInfo: { sdkApiVersion },
      HdsTabsController: class {
        constructor() { controllerCreates++; }
        changeIndex(index) { selections.push(index); }
      },
    };
    const coordinator = runInNewContext(
      plugin + '\n' + constants + '\n' + stripTypeScriptTypes(observer) + '\nSuperXdTabBarCoordinator.getInstance()',
      context
    );
    coordinator.setCallbacks(null, height => heights.push(height));
    const fourTabs = [
      { title: '今天', symbol: 'calendar' },
      { title: '服务', symbol: 'square.grid.2x2' },
      { title: '消息', symbol: 'message' },
      { title: '我的', symbol: 'person' },
    ];
    const fiveTabs = [
      { title: '书架', symbol: 'books.vertical' },
      { title: '更新', symbol: 'bell' },
      { title: '历史', symbol: 'clock.arrow.circlepath' },
      { title: '浏览', symbol: 'safari' },
      { title: '更多', symbol: 'ellipsis' },
    ];
    coordinator.applyShow(fourTabs, 0, null);
    coordinator.applyGeometry(12, 280, true, false, 0.8, true);
    coordinator.applyShow(fourTabs, 1, null);
    assert.equal(context.supportsFloatingHds, sdkApiVersion >= 23);
    assert.equal(!!context.tabsController, sdkApiVersion >= 23);
    assert.deepEqual(selections, sdkApiVersion >= 23 ? [1] : []);
    assert.deepEqual(heights, sdkApiVersion >= 23 ? [78] : []);
    assert.equal(controllerCreates, sdkApiVersion >= 23 ? 1 : 0);

    // 4 栏 → 5 栏接管：重建 HdsTabsController（不对旧控制器调 changeIndex）并重新上报高度
    coordinator.applyShow(fiveTabs, 4, null);
    assert.equal(controllerCreates, sdkApiVersion >= 23 ? 2 : 0);
    assert.deepEqual(selections, sdkApiVersion >= 23 ? [1] : []);
    assert.deepEqual(heights, sdkApiVersion >= 23 ? [78, 78] : []);

    // 5 栏内部切栏复用控制器并调 changeIndex，不重复上报高度
    coordinator.applyShow(fiveTabs, 2, null);
    assert.equal(controllerCreates, sdkApiVersion >= 23 ? 2 : 0);
    assert.deepEqual(selections, sdkApiVersion >= 23 ? [1, 2] : []);
    assert.deepEqual(heights, sdkApiVersion >= 23 ? [78, 78] : []);

    // 5 栏 → 4 栏归还主壳：重建控制器并重新上报高度
    coordinator.applyShow(fourTabs, 1, null);
    assert.equal(controllerCreates, sdkApiVersion >= 23 ? 3 : 0);
    assert.deepEqual(heights, sdkApiVersion >= 23 ? [78, 78, 78] : []);

    coordinator.applyHide();
    coordinator.applyShow(fourTabs, 1, null);
    assert.deepEqual(heights, sdkApiVersion >= 23 ? [78, 78, 78, 78] : []);
  }
});

test('离散显隐 160ms 动画存在代次序号守卫，迟到的隐藏 onFinish 不得隐藏已恢复显示的底栏', () => {
  const constants = page.match(/^const FLOATING_BAR_.*$/gm).join('\n');
  const observer = page.slice(
    page.indexOf('SuperXdTabBarCoordinator.getInstance().setObserver('),
    page.indexOf('SuperXdPasteButtonCoordinator.getInstance().setObserver(')
  );
  const pendingFinishes = [];
  const context = {
    deviceInfo: { sdkApiVersion: 26 },
    Curve: { EaseOut: 'EaseOut' },
    HdsTabsController: class { changeIndex() {} },
    getUIContext: () => ({
      animateTo(opts, fn) {
        fn();
        pendingFinishes.push(opts.onFinish);
      },
    }),
  };
  const coordinator = runInNewContext(
    plugin + '\n' + constants + '\n' + stripTypeScriptTypes(observer) + '\nSuperXdTabBarCoordinator.getInstance()',
    context
  );
  const items = [{ title: '今天', symbol: 'calendar' }];
  coordinator.applyShow(items, 0, null);
  coordinator.applyGeometry(0, 100000, true, true, 1, false);
  assert.equal(context.tabShown, true);
  assert.equal(context.tabOpacity, 1);

  // 1 -> 0 离散淡出启动
  coordinator.applyGeometry(0, 100000, false, false, 0, false);
  const staleHideFinish = pendingFinishes.at(-1);
  assert.equal(typeof staleHideFinish, 'function');

  // 淡出尚未完成时又恢复显示 0 -> 1
  coordinator.applyGeometry(0, 100000, true, true, 1, false);
  assert.equal(context.tabShown, true);
  assert.equal(context.tabOpacity, 1);

  // 即使模拟旧淡出动画的 onFinish 延迟触发（且即便此时短暂 opacity<=0），序号已过期，不得误关 tabShown
  staleHideFinish();
  assert.equal(context.tabShown, true);

  // 若又一次正常淡出且没有新代次打断，最新 onFinish 正确将 tabShown 置 false
  coordinator.applyGeometry(0, 100000, false, false, 0, false);
  const latestHideFinish = pendingFinishes.at(-1);
  latestHideFinish();
  assert.equal(context.tabShown, false);
});
