import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:superxd/domain/anime_danmaku_models.dart';
import 'package:superxd/domain/anime_models.dart';
import 'package:superxd/domain/anime_sync_models.dart';
import 'package:superxd/domain/anime_workspace_port.dart';
import 'package:superxd/domain/campus_log.dart';
import 'package:superxd/theme/campus_glass_controls.dart';
import 'package:superxd/theme/campus_palette.dart';
import 'package:superxd/theme/campus_progress_ring.dart';
import 'package:superxd/theme/campus_search_field.dart';
import 'package:superxd/theme/campus_theme.dart';
import 'package:superxd/toolbox/cinema/anime/anime_settings_shield.dart';

import 'text_fit_support.dart';

class _Rules extends Fake implements AnimeWorkspacePort {
  _Rules([int count = 0]) {
    for (var i = 0; i < count; i++) {
      final id = 'r${i.toString().padLeft(3, '0')}';
      rows[id] = AnimeShieldRule(ruleId: id, pattern: '合成词$i', updatedAt: DateTime.utc(2026));
    }
  }

  final rows = <String, AnimeShieldRule>{};
  Completer<void>? delay;
  bool failRead = false;
  bool failWrite = false;
  int writes = 0;
  int? failAt;
  int? failAfterSaving;
  final deleted = <String>[];

  @override
  Future<List<AnimeShieldRule>> listShieldRules() async {
    if (failRead) throw StateError('合成读取失败');
    return rows.values.toList();
  }

  @override
  Future<void> saveShieldRule(AnimeShieldRule rule) async {
    writes++;
    await delay?.future;
    if (failWrite || writes == failAt) throw StateError('合成保存失败');
    rows[rule.ruleId] = AnimeShieldRule.fromJson(rule.toJson());
    if (writes == failAfterSaving) throw StateError('合成写入未确认');
  }

  @override
  Future<void> deleteShieldRule(String ruleId) async {
    deleted.add(ruleId);
    if (deleted.length == failAt) throw StateError('合成移除失败');
    rows.remove(ruleId);
  }
}

Future<void> _open(
  WidgetTester tester,
  _Rules data, {
  double width = 360,
  double scale = 1.3,
  bool dark = false,
}) async {
  tester.view.devicePixelRatio = 1;
  tester.view.physicalSize = Size(width, 760);
  addTearDown(tester.view.reset);
  await tester.pumpWidget(
    MaterialApp(
      theme: campusTheme(palette: dark ? CampusPalette.darkValues.first : null),
      builder: (context, child) => MediaQuery(
        data: MediaQuery.of(context).copyWith(textScaler: TextScaler.linear(scale)),
        child: child!,
      ),
      home: AnimeShieldPage(key: ObjectKey(data), workspace: data),
    ),
  );
  await tester.pumpAndSettle();
}

Future<void> _tap(WidgetTester tester, Finder finder) async {
  await tester.tap(finder);
  await tester.pumpAndSettle();
}

Future<void> _submit(WidgetTester tester, String text) async {
  await tester.enterText(find.byType(TextFormField), text);
  await _tap(tester, find.text('保存'));
}

Future<void> _action(WidgetTester tester, String label) async {
  await _tap(tester, find.byTooltip('管理屏蔽词').first);
  await _tap(tester, find.text(label));
}

Future<void> _select(WidgetTester tester, String word) async {
  await _action(tester, '批量管理');
  await _tap(tester, find.text(word));
}

void main() => shieldTests();

void shieldTests() {
  testWidgets('屏蔽词 360dp 大字下拒绝空白、过长及危险正则，提交后按正则存储', (tester) async {
    final data = _Rules();
    await _open(tester, data);
    expect(find.text('还没有屏蔽词'), findsOneWidget);
    await _tap(tester, find.byTooltip('添加屏蔽词'));
    await _submit(tester, '  ');
    expect(find.text('请输入屏蔽词'), findsOneWidget);
    await _submit(tester, '甲' * (AnimeDanmakuShield.maxLength + 1));
    expect(find.textContaining('个字符'), findsOneWidget);
    await _submit(tester, '/(a+)+/');
    expect(find.textContaining('过于复杂'), findsOneWidget);
    expect(data.writes, 0);
    await _submit(tester, r'/第\d+集/');
    final saved = data.rows.values.single;
    expect(saved.pattern, r'第\d+集');
    expect(saved.regex, isTrue);
    expect(saved.enabled, isTrue);
    expect(saved.updatedAt.isUtc, isTrue);
    expect(find.text('正则匹配'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('单条和批量均在写入前拒绝无法回读、无法同步的规则，定位原文行号', (tester) async {
    final data = _Rules();
    await _open(tester, data);
    await _tap(tester, find.byTooltip('添加屏蔽词'));
    await _submit(tester, '/  /');
    expect(find.text('正则内容不能为空'), findsOneWidget);
    await _submit(tester, 'https://example.test/');
    expect(find.textContaining('不支持同步'), findsOneWidget);
    expect(data.writes, 0);
    await _tap(tester, find.text('取消'));
    await _action(tester, '导入屏蔽词');
    await tester.enterText(find.byType(TextFormField), '第一词\n\n[停用] / /');
    await _tap(tester, find.text('导入'));
    expect(find.text('第 3 行正则内容不能为空'), findsOneWidget);
    await tester.enterText(find.byType(TextFormField), '第一词\n[停用] https://example.test/');
    await _tap(tester, find.text('导入'));
    expect(find.text('第 2 行含链接或不支持同步的内容'), findsOneWidget);
    expect(data.writes, 0);
    await tester.enterText(find.byType(TextFormField), '第一词\n[停用] / 合成 /');
    await _tap(tester, find.text('导入'));
    expect(data.writes, 2);
    final snapshot = AnimeSyncSnapshot(
      shields: [
        for (final item in data.rows.values)
          AnimeSyncShield(
            ruleId: item.ruleId,
            pattern: item.pattern,
            regex: item.regex,
            enabled: item.enabled,
            updatedAt: item.updatedAt,
          ),
      ],
    );
    expect(snapshot.shields.singleWhere((r) => !r.enabled).pattern, ' 合成 ');
  });

  testWidgets('新增或编辑失败再次打开仍有输入，按对应编号写入，成功后不再回填', (tester) async {
    final log = campusLog;
    addTearDown(() => campusLog = log);
    campusLog = (_) {};
    final data = _Rules(1)..failWrite = true;
    await _open(tester, data);
    await _tap(tester, find.byTooltip('添加屏蔽词'));
    await _submit(tester, '新增词');
    await _select(tester, '合成词0');
    await _tap(tester, find.byTooltip('编辑屏蔽词'));
    await _submit(tester, '/修改词/');
    expect(data.rows.values.single.pattern, '合成词0');
    data.failWrite = false;
    await _tap(tester, find.byTooltip('添加屏蔽词'));
    expect(tester.widget<TextFormField>(find.byType(TextFormField)).initialValue, '新增词');
    await _tap(tester, find.text('保存'));
    await _select(tester, '合成词0');
    await _tap(tester, find.byTooltip('编辑屏蔽词'));
    expect(tester.widget<TextFormField>(find.byType(TextFormField)).initialValue, '/修改词/');
    await _tap(tester, find.text('保存'));
    expect(data.rows['r000']!.pattern, '修改词');
    expect(data.rows['r000']!.regex, isTrue);
    expect(data.rows, hasLength(2));
    await _tap(tester, find.byTooltip('添加屏蔽词'));
    expect(tester.widget<TextFormField>(find.byType(TextFormField)).initialValue, isEmpty);
    await _tap(tester, find.text('取消'));
  });

  testWidgets('屏蔽词启停和编辑维持顺序与编号，重复内容不提交', (tester) async {
    final data = _Rules(2);
    await _open(tester, data);
    await _tap(tester, find.byType(CampusSwitchTile).first);
    expect(data.rows['r001']!.enabled, isFalse);
    expect(find.text('已停用'), findsOneWidget);
    await _select(tester, '合成词1');
    await _tap(tester, find.byTooltip('编辑屏蔽词'));
    await _submit(tester, ' 合成词0 ');
    expect(find.text('已有此屏蔽词'), findsOneWidget);
    final word = '乙' * AnimeDanmakuShield.maxLength;
    await _submit(tester, word);
    expect(data.rows['r001']!.pattern, word);
    expect(data.rows['r001']!.enabled, isFalse);
    expect(tester.getTopLeft(find.text(word)).dy, lessThan(tester.getTopLeft(find.text('合成词0')).dy));
    await _tap(tester, find.byType(CampusSwitchTile).first);
    expect(data.rows['r001']!.enabled, isTrue);
    expect(tester.takeException(), isNull);
  });

  testWidgets('屏蔽词删除须确认，取消后原记录仍可管理', (tester) async {
    final data = _Rules(1);
    await _open(tester, data);
    await _select(tester, '合成词0');
    await _tap(tester, find.byTooltip('删除选中项'));
    await _tap(tester, find.text('取消'));
    expect(data.rows, hasLength(1));
    await _tap(tester, find.byTooltip('删除选中项'));
    await _tap(tester, find.text('删除'));
    expect(data.rows, isEmpty);
    expect(find.text('还没有屏蔽词'), findsOneWidget);
  });

  testWidgets('屏蔽词读取失败可重试，写入时禁重复提交，写入失败回读原状态', (tester) async {
    final log = campusLog;
    final messages = <String>[];
    addTearDown(() => campusLog = log);
    campusLog = messages.add;
    final data = _Rules(1)..failRead = true;
    await _open(tester, data);
    expect(find.text('无法读取屏蔽词'), findsOneWidget);
    data.failRead = false;
    await _tap(tester, find.text('重试'));
    data.delay = Completer<void>();
    data.failWrite = true;
    await tester.tap(find.byType(CampusSwitchTile));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 500));
    expect(find.byType(CampusProgressRing), findsOneWidget);
    await tester.tap(find.byType(CampusSwitchTile), warnIfMissed: false);
    await tester.pump();
    expect(data.writes, 1);
    data.delay!.complete();
    await tester.pumpAndSettle();
    expect(data.writes, 1);
    expect(find.text('关键词匹配'), findsOneWidget);
    expect(find.text('已停用'), findsNothing);
    expect(messages.any((line) => line.contains('action=read_shields')), isTrue);
    expect(messages.any((line) => line.contains('action=write_shield')), isTrue);
    expect(messages.join(), isNot(contains('合成词0')));
  });

  testWidgets('屏蔽词达到引擎上限时不再新增，保留管理入口', (tester) async {
    final data = _Rules(AnimeDanmakuShield.maxRules);
    await _open(tester, data);
    await _tap(tester, find.byTooltip('添加屏蔽词'));
    expect(find.byType(TextFormField), findsNothing);
    expect(data.writes, 0);
    await _tap(tester, find.byType(CampusSwitchTile).first);
    expect(data.rows.values.last.enabled, isFalse);
  });

  testWidgets('搜索只筛本机屏蔽词，批量勾选和返回均不误删其他条目', (tester) async {
    final data = _Rules(12);
    await _open(tester, data, width: 320);
    final input = find.descendant(of: find.byType(CampusSearchField), matching: find.byType(TextField));
    await tester.enterText(input, '不存在');
    await tester.pumpAndSettle();
    expect(find.text('没找到屏蔽词'), findsOneWidget);
    await tester.enterText(input, '词1');
    await tester.pumpAndSettle();
    expect(find.byType(CampusSwitchTile), findsNWidgets(3));
    await _select(tester, '合成词1');
    await _tap(tester, find.text('合成词11'));
    expect(find.text('已选 2 条'), findsOneWidget);
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(find.byType(CampusSwitchTile), findsNWidgets(3));
    expect(data.deleted, isEmpty);
    await _action(tester, '批量管理');
    await _tap(tester, find.text('全选搜索结果'));
    expect(find.text('已选 3 条'), findsOneWidget);
    await _tap(tester, find.text('合成词10'));
    await _tap(tester, find.byTooltip('删除选中项'));
    expect(find.text('将移除选中的 2 条屏蔽词。'), findsOneWidget);
    expect(data.deleted, isEmpty);
    await _tap(tester, find.text('删除'));
    expect(data.deleted, unorderedEquals(['r001', 'r011']));
    expect(find.text('合成词10'), findsOneWidget);
    expect(data.rows, hasLength(10));
    expect(data.writes, 0);
    expect(tester.takeException(), isNull);
  });

  testWidgets('整批导入先校验、去重，不以外部内容覆盖本机规则，正则错误原地指出', (tester) async {
    final data = _Rules(1);
    await _open(tester, data);
    await _action(tester, '导入屏蔽词');
    final input = find.byType(TextFormField);
    await tester.enterText(input, '新词\n合成词0\n\n新词\n/([/');
    await _tap(tester, find.text('导入'));
    expect(find.text('第 5 行正则表达式无效'), findsOneWidget);
    expect(data.writes, 0);
    await tester.enterText(input, '新词\n/(a+)+/');
    await _tap(tester, find.text('导入'));
    expect(find.textContaining('过于复杂'), findsOneWidget);
    expect(data.writes, 0);
    await tester.enterText(input, List.generate(AnimeDanmakuShield.maxRules, (i) => '词$i').join('\n'));
    await _tap(tester, find.text('导入'));
    expect(find.textContaining('最多添加'), findsOneWidget);
    expect(data.writes, 0);
    await tester.enterText(input, '新词\n新词\r\n[停用] 合成词0\n/星河[0-9]/');
    await _tap(tester, find.text('导入'));
    expect(data.writes, 2);
    expect(data.rows['r000']!.enabled, isTrue);
    expect(data.rows.values.where((item) => item.regex).single.pattern, '星河[0-9]');
    expect(data.rows.values.where((item) => item.pattern == '新词'), hasLength(1));
    expect(tester.takeException(), isNull);
  });

  testWidgets('导出的剪贴板文本可再次导入，保留启停和正则，不带编号与时间', (tester) async {
    String? clipboard;
    final messenger = tester.binding.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
      if (call.method == 'Clipboard.setData') {
        clipboard = (call.arguments as Map<Object?, Object?>)['text'] as String;
      }
      return null;
    });
    addTearDown(() => messenger.setMockMethodCallHandler(SystemChannels.platform, null));
    final source = _Rules(1);
    source.rows['hidden'] = AnimeShieldRule(
      ruleId: 'hidden',
      pattern: r'第\d+集',
      regex: true,
      enabled: false,
      updatedAt: DateTime.utc(2026),
    );
    await _open(tester, source);
    expect(clipboard, isNull);
    await _action(tester, '导出到剪贴板');
    expect(clipboard, contains(r'[停用] /第\d+集/'));
    expect(clipboard, contains('[启用] 合成词0'));
    expect(clipboard, isNot(contains('hidden')));
    expect(clipboard, isNot(contains('2026')));
    final target = _Rules();
    await _open(tester, target);
    await _action(tester, '导入屏蔽词');
    await tester.enterText(find.byType(TextFormField), clipboard!);
    await _tap(tester, find.text('导入'));
    expect(target.rows, hasLength(2));
    final regex = target.rows.values.singleWhere((item) => item.regex);
    expect(regex.pattern, r'第\d+集');
    expect(regex.enabled, isFalse);
    expect(target.rows.values.singleWhere((item) => !item.regex).enabled, isTrue);
    expect(tester.takeException(), isNull);
  });

  testWidgets('导入部分失败即停止，回读已保存词，日志不记录输入', (tester) async {
    final log = campusLog;
    final messages = <String>[];
    addTearDown(() => campusLog = log);
    campusLog = messages.add;
    final data = _Rules()..failAt = 2;
    await _open(tester, data);
    await _action(tester, '导入屏蔽词');
    await tester.enterText(find.byType(TextFormField), '第一词\n第二词\n第三词');
    await _tap(tester, find.text('导入'));
    expect(data.writes, 2);
    expect(data.rows.values.single.pattern, '第一词');
    expect(find.text('第一词'), findsOneWidget);
    expect(find.text('第三词'), findsNothing);
    expect(messages.join(), contains('action=write_shield done=1 total=3'));
    expect(messages.join(), isNot(contains('第二词')));
    await _action(tester, '导入屏蔽词');
    expect(tester.widget<TextFormField>(find.byType(TextFormField)).initialValue, '第二词\n第三词');
    await _tap(tester, find.text('导入'));
    expect(data.writes, 4);
    expect(data.rows, hasLength(3));
  });

  testWidgets('已入库但回执失败时，重新打开只留下待处理词并保留正则和停用状态', (tester) async {
    final log = campusLog;
    addTearDown(() => campusLog = log);
    campusLog = (_) {};
    final data = _Rules()..failAfterSaving = 2;
    await _open(tester, data);
    await _action(tester, '导入屏蔽词');
    await tester.enterText(find.byType(TextFormField), '第一词\n第二词\n[停用] /第三词/');
    await _tap(tester, find.text('导入'));
    expect(data.rows, hasLength(2));
    await _action(tester, '导入屏蔽词');
    expect(tester.widget<TextFormField>(find.byType(TextFormField)).initialValue, '[停用] /第三词/');
    await _tap(tester, find.text('导入'));
    expect(data.writes, 3);
    expect(data.rows, hasLength(3));
    final last = data.rows.values.singleWhere((r) => r.pattern == '第三词');
    expect(last.regex, isTrue);
    expect(last.enabled, isFalse);
  });

  testWidgets('删除批次中断后停止发起删除，按原编号回读剩余屏蔽词', (tester) async {
    final log = campusLog;
    final messages = <String>[];
    addTearDown(() => campusLog = log);
    campusLog = messages.add;
    final data = _Rules(3)..failAt = 2;
    await _open(tester, data);
    await _action(tester, '批量管理');
    await _tap(tester, find.text('全选'));
    await _tap(tester, find.byTooltip('删除选中项'));
    await _tap(tester, find.text('删除'));
    expect(data.deleted, ['r002', 'r001']);
    expect(messages.join(), contains('action=write_shield done=1 total=3'));
    expect(messages.join(), isNot(contains('合成词')));
    expect(data.rows.keys, unorderedEquals(['r001', 'r000']));
    expect(find.text('合成词2'), findsNothing);
    expect(find.text('合成词1'), findsOneWidget);
    expect(find.text('合成词0'), findsOneWidget);
    expect(find.byType(CampusSwitchTile), findsNWidgets(2));
  });

  testWidgets('满额全选的大字号标题仍可见', (tester) async {
    final data = _Rules(AnimeDanmakuShield.maxRules);
    await _open(tester, data, scale: 2.0, dark: true);
    await _action(tester, '批量管理');
    await _tap(tester, find.text('全选'));
    expect(scanTexts(tester), isEmpty);
    expect(tester.takeException(), isNull);
  });

  testWidgets('窄屏与大字号下搜索、选择、单条开关不截字', (tester) async {
    for (final width in [320.0, 360.0, 411.0, 900.0]) {
      await _open(tester, _Rules(2), width: width, scale: width == 360 ? 2 : 1.3, dark: width == 360 || width == 900);
      expect(scanTexts(tester), isEmpty, reason: '宽度 $width');
      await _select(tester, '合成词0');
      expect(scanTexts(tester), isEmpty, reason: '宽度 $width');
      expect(tester.takeException(), isNull);
      await _tap(tester, find.byTooltip('关闭'));
    }
  });
}
