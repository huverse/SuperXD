import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:superxd/domain/anime_danmaku_models.dart';
import 'package:superxd/domain/anime_models.dart';
import 'package:superxd/domain/anime_workspace_port.dart';
import 'package:superxd/domain/campus_log.dart';
import 'package:superxd/theme/campus_progress_ring.dart';
import 'package:superxd/theme/campus_theme.dart';
import 'package:superxd/toolbox/cinema/anime/anime_settings_shield.dart';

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

  @override
  Future<List<AnimeShieldRule>> listShieldRules() async {
    if (failRead) throw StateError('合成读取失败');
    return rows.values.toList();
  }

  @override
  Future<void> saveShieldRule(AnimeShieldRule rule) async {
    writes++;
    await delay?.future;
    if (failWrite) throw StateError('合成保存失败');
    rows[rule.ruleId] = rule;
  }

  @override
  Future<void> deleteShieldRule(String ruleId) async {
    rows.remove(ruleId);
  }
}

Future<void> _open(WidgetTester tester, _Rules data) async {
  tester.view.devicePixelRatio = 1;
  tester.view.physicalSize = const Size(360, 760);
  addTearDown(tester.view.reset);
  await tester.pumpWidget(MaterialApp(
    theme: campusTheme(),
    builder: (context, child) => MediaQuery(
      data: MediaQuery.of(context).copyWith(textScaler: const TextScaler.linear(1.3)),
      child: child!,
    ),
    home: AnimeShieldPage(workspace: data),
  ));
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

  testWidgets('屏蔽词启停和编辑维持顺序与编号，重复内容不提交', (tester) async {
    final data = _Rules(2);
    await _open(tester, data);
    await _action(tester, '停用');
    expect(data.rows['r001']!.enabled, isFalse);
    expect(find.text('已停用'), findsOneWidget);
    await _action(tester, '编辑');
    await _submit(tester, ' 合成词0 ');
    expect(find.text('已有此屏蔽词'), findsOneWidget);
    final word = '乙' * AnimeDanmakuShield.maxLength;
    await _submit(tester, word);
    expect(data.rows['r001']!.pattern, word);
    expect(data.rows['r001']!.enabled, isFalse);
    expect(tester.getTopLeft(find.text(word)).dy, lessThan(tester.getTopLeft(find.text('合成词0')).dy));
    await _action(tester, '启用');
    expect(data.rows['r001']!.enabled, isTrue);
    expect(tester.takeException(), isNull);
  });

  testWidgets('屏蔽词删除须确认，取消后原记录仍可管理', (tester) async {
    final data = _Rules(1);
    await _open(tester, data);
    await _action(tester, '删除');
    await _tap(tester, find.text('取消'));
    expect(data.rows, hasLength(1));
    await _action(tester, '删除');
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
    await _tap(tester, find.byTooltip('管理屏蔽词'));
    await tester.tap(find.text('停用'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 500));
    expect(find.byType(CampusProgressRing), findsOneWidget);
    final manage = find.ancestor(of: find.byTooltip('管理屏蔽词'), matching: find.byType(IconButton));
    expect(tester.widget<IconButton>(manage).onPressed, isNull);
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
    await _action(tester, '停用');
    expect(data.rows.values.last.enabled, isFalse);
  });
}
