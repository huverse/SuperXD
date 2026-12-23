import 'dart:async';
import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart' show listEquals;
import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';
import 'package:synchronized/synchronized.dart';

import 'package:superxd/domain/app_shortcut.dart';
import 'package:superxd/domain/campus_log.dart';
import 'package:superxd/domain/feature_flags.dart';
import 'package:superxd/local/display_settings.dart';
import 'package:superxd/theme/campus_palette.dart';
import 'package:superxd/toolbox/toolbox_module.dart';
import 'package:superxd/toolbox/toolbox_page.dart';

// 顶层路由快捷入口 ID（小艺意图 ViewTodaySchedule、桌面课程卡片与同步结果通知直达）：
const todayShortcutId = 'nav.today';
const syncRecordsShortcutId = 'nav.sync_records';

// 快捷入口的接线（人工决策见 toolbox/express/express_page.dart 的 _openIdentity）：百宝箱注册表里登记的入口（ToolboxShortcut）
// 画好图标交给系统（长按应用图标的菜单、添加到桌面）；点了入口要去的页面先记在 pending，由账号应用等会话恢复好再推入（openShortcut）。
// 入口 id 是「工具 id.入口 id」，页面是 /toolbox/工具 id/入口 id；子模块的入口同理（life.zhuli.scan，/toolbox/life/zhuli/scan）。
// 顶层导航入口（nav.*）也走同一套冷热启动分发，热启动切回首页并清掉上方叠着的二级页。
class AppShortcuts {
  AppShortcuts({required this.port, required this.tools, required this.pixelRatio, this.features, this.cacheDirectory, this.renderIcons = true});
  final AppShortcutPort port;
  final List<ToolboxModule> tools;
  final double pixelRatio;
  final FeatureGate? features;
  final Directory? cacheDirectory;
  // iOS 的 AppShortcuts.swift 只认 SF Symbols、不用 PNG 图标，跳过画图编码。
  final bool renderIcons;
  final pending = ValueNotifier<String?>(null);
  final _icons = <String, Uint8List>{};
  StreamSubscription<String>? _launches;
  StreamSubscription<void>? _featureChanges;
  final _publishLock = Lock();
  List<String>? _publishedIds;
  bool _disposed = false;

  Iterable<({String id, ToolboxShortcut shortcut, String location})> get _entries sync* {
    for (final tool in toolboxRoutable(tools)) {
      for (final shortcut in tool.shortcuts) {
        yield (id: '${tool.id}.${shortcut.id}', shortcut: shortcut, location: '${toolboxPath(tool)}/${shortcut.id}');
      }
    }
  }

  // 保留已关闭入口的登记，系统残留的快捷方式、鸿蒙传入的路由都能安全回到所属工具。
  String? _toolLocation(String id) {
    final entry = _entries.where((entry) => entry.id == id || entry.location == id).firstOrNull;
    if (entry == null) return null;
    return toolboxRedirect(tools, entry.location, features: features) ?? entry.location;
  }

  // 点了入口：记下要去的页面。认不出的 id（以后删掉了的入口还留在桌面上）照常打开应用。
  void open(String id) {
    final location = switch (id) {
      todayShortcutId || '/today' => '/today',
      syncRecordsShortcutId || '/academic/records' => '/academic/records',
      'nav.schedule' => '/schedule',
      'nav.grades' => '/grades',
      'nav.video_parse' => '/toolbox/short_video',
      'nav.chaoxing' => '/toolbox/chaoxing',
      'nav.manga' => '/toolbox/manga',
      _ => _toolLocation(id),
    };
    if (location == null) {
      campusLog('[Shortcuts] action=launch errorType=unknown_shortcut');
      return;
    }
    pending.value = location;
  }

  // 立即接听快捷入口流，避免开屏动画期间漏掉后台唤醒事件；图标绘制与系统发布可延后到开屏结束。
  void listenLaunches() {
    _launches ??= port.launches.listen(open);
  }

  // 发布到长按应用图标的菜单，并接住应用在后台时点的入口；图标由组合根在开屏结束后再画，不和启动及开屏抢帧预算。
  Future<void> start() async {
    listenLaunches();
    _featureChanges ??= features?.changes.listen((_) {
      unawaited(_publish().catchError((Object error, StackTrace stack) {
        campusLog('[Shortcuts] action=publish errorType=${error.runtimeType}\n$stack');
      }));
    });
    await _publish();
  }

  // 图标绘制与系统替换菜单均为异步。串行读取最新开关，避免旧菜单晚到覆盖新菜单。
  Future<void> _publish() => _publishLock.synchronized(() async {
    if (_disposed) return;
    final entries = _entries.where((entry) => _visible(entry.location)).toList();
    final ids = [for (final entry in entries) entry.id];
    if (listEquals(ids, _publishedIds)) return;
    final items = [for (final entry in entries) await _shortcut(entry)];
    if (_disposed || entries.any((entry) => !_visible(entry.location))) return;
    // 系统调用报错时菜单可能已替换，下次按最新状态重新核对。
    _publishedIds = null;
    await port.publish(items);
    _publishedIds = ids;
  });

  bool _visible(String location) => toolboxRedirect(tools, location, features: features) == null;

  // 把工具的一个入口放到桌面：桌面弹窗请用户确认，不支持时返回 false。
  Future<bool> pin(String toolId, String shortcutId) async {
    final entry = _entries.where((entry) => entry.id == '$toolId.$shortcutId').firstOrNull;
    if (entry == null || !_visible(entry.location)) return false;
    final shortcut = await _shortcut(entry);
    if (_disposed || !_visible(entry.location)) return false;
    return port.pin(shortcut);
  }

  Future<AppShortcut> _shortcut(({String id, ToolboxShortcut shortcut, String location}) entry) async =>
      AppShortcut(id: entry.id, label: entry.shortcut.label, icon: renderIcons ? (_icons[entry.id] ??= await _loadOrRenderIcon(entry.shortcut.icon)) : Uint8List(0));

  Future<Uint8List> _loadOrRenderIcon(IconData icon) async {
    final dir = cacheDirectory;
    if (dir == null) return shortcutIcon(icon, pixelRatio);
    final palette = CampusPalette.byId(DisplaySettings.defaultPaletteId);
    final side = (108 * pixelRatio).round();
    final key = 'v1_${icon.codePoint}_${side}_${palette.backgroundTop.toARGB32().toRadixString(16)}_${palette.accent.toARGB32().toRadixString(16)}.png';
    final file = File('${dir.path}/$key');
    try {
      if (await file.exists()) {
        final bytes = await file.readAsBytes();
        if (bytes.length > 8) return bytes;
      }
    } catch (_) {}
    final png = await shortcutIcon(icon, pixelRatio);
    try {
      await dir.create(recursive: true);
      final temp = File('${file.path}.tmp');
      await temp.writeAsBytes(png);
      await temp.rename(file.path);
    } catch (_) {}
    return png;
  }

  void dispose() {
    _disposed = true;
    _featureChanges?.cancel();
    _launches?.cancel();
    pending.dispose();
  }
}

// 快捷入口的图标：自适应图标的规格（108dp 见方，内容在中间 72dp 的安全区里），默认配色的浅底上画激活色的图标（同启动窗口底色），
// 桌面再按自己的形状裁切。
Future<Uint8List> shortcutIcon(IconData icon, double pixelRatio) async {
  final palette = CampusPalette.byId(DisplaySettings.defaultPaletteId);
  final side = (108 * pixelRatio).round();
  final recorder = ui.PictureRecorder();
  final canvas = Canvas(recorder)..drawColor(palette.backgroundTop, BlendMode.src);
  final glyph = TextPainter(
    text: TextSpan(text: String.fromCharCode(icon.codePoint), style: TextStyle(fontFamily: icon.fontFamily, package: icon.fontPackage, fontSize: 46 * pixelRatio, color: palette.accent)),
    textDirection: TextDirection.ltr,
  )..layout();
  glyph.paint(canvas, Offset((side - glyph.width) / 2, (side - glyph.height) / 2));
  glyph.dispose();
  final image = await recorder.endRecording().toImage(side, side);
  final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
  image.dispose();
  return bytes!.buffer.asUint8List();
}

// 账号应用里推入快捷入口要去的页面：等会话恢复好（离开启动页），回到首页（今天或登录页，返回就回到那里，也不和已经开着的同一个工具叠两份）再推入；
// 没恢复好时路由每次变化都要再调一次。不在首页时回首页与推入在同一帧里做，只走一次转场（原来那页直接被新页面推开），
// 不先退回首页、等它退完再推（两段转场，11-23 全应用切换走查；go 的门禁是同步的，同一帧里接着 push 就推在首页上）。
void openShortcut(GoRouter router, ValueNotifier<String?> pending, {required String home}) {
  final location = pending.value;
  final config = router.routerDelegate.currentConfiguration;
  final path = config.isEmpty ? '' : config.last.matchedLocation;
  if (location == null || path == '/boot' || path.isEmpty) return;
  pending.value = null;
  // 先清掉命令式推在根导航器上的二级页/弹窗（路由配置看不到它们），再切回目标路由。
  router.routerDelegate.navigatorKey.currentState?.popUntil((route) => route.settings is Page);
  // 注意：router.push(...) 在 go_router 中产生 ImperativeRouteMatch，currentConfiguration.uri.path
  // 仍停留在底层首页，因此必须按 last.matchedLocation / matches.length 判断并调 router.go(home) 清栈。
  final needsReset = path != home || config.matches.length > 1;
  if (location == '/today' || location == home) {
    if (needsReset) router.go(home);
    return;
  }
  if (needsReset) router.go(home);
  // 只有桌面续读卡片申请继续阅读，直接打开同一路径仍看书架。
  router.push(location, extra: location == '/toolbox/manga' ? 'nav.manga' : null);
}
