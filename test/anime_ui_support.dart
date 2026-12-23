import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:superxd/domain/anime_models.dart';
import 'package:superxd/domain/anime_workspace_port.dart';
import 'package:superxd/theme/campus_theme.dart';

/// 只补上五栏共享的启动和关闭操作，各功能用例显式实现所需的其他端口。
class FakeAnimeWorkspace extends Fake implements AnimeWorkspacePort {
  AnimeSettings _settings = const AnimeSettings();

  @override
  Future<AnimeSettings> loadSettings() async => _settings;

  @override
  Future<void> saveSettings(AnimeSettings settings) async => _settings = settings;

  @override
  Future<List<AnimeFollowRecord>> listFollows([AnimeFollowQuery query = const AnimeFollowQuery()]) async => [];

  @override
  Future<AnimeFollowRecord?> loadFollow(String subjectId) async => null;

  @override
  Future<List<AnimeWatchProgress>> listHistory({String keyword = '', int offset = 0, int limit = 50}) async => [];

  @override
  Future<AnimeWorkspaceStats> stats() async => const AnimeWorkspaceStats();

  @override
  Future<void> close() async {}
}

Future<void> animePump(
  WidgetTester tester,
  Widget child, {
  double width = 360,
  double scale = 1.3,
  double height = 800,
}) async {
  tester.view.devicePixelRatio = 1;
  tester.view.physicalSize = Size(width, height);
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  await tester.pumpWidget(MaterialApp(
    theme: campusTheme(),
    builder: (context, child) => MediaQuery(
      data: MediaQuery.of(context).copyWith(textScaler: TextScaler.linear(scale)),
      child: child!,
    ),
    home: child,
  ));
  await tester.pumpAndSettle();
}
