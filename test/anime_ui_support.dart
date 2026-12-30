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
  Future<AnimeFollowStatus?> addWishIfMissing(AnimeSubject subject, {required DateTime requestedAt}) async {
    final previous = await loadFollow(subject.subjectId);
    if (previous != null && previous.status != AnimeFollowStatus.none) return previous.status;
    await saveFollow(AnimeFollowRecord(
      subjectId: subject.subjectId, subject: subject, status: AnimeFollowStatus.wish, updatedAt: requestedAt,
    ));
    return null;
  }

  @override
  Future<Map<String, AnimeFollowStatus>> loadFollowStatuses(Set<String> subjectIds) async => {
    for (final id in subjectIds) if (await loadFollow(id) case final record?) id: record.status,
  };

  @override
  Future<List<AnimeFollowRecord>> listWatchingForTimeline() =>
      listFollows(const AnimeFollowQuery(status: AnimeFollowStatus.watching));

  @override
  Future<List<AnimeWatchProgress>> listContinueWatching(int limit) async {
    final seen = <String>{};
    return (await listHistory()).where((row) => row.lastPlayedAt != null && seen.add(row.subjectId)).take(limit).toList();
  }

  @override
  Future<List<AnimeWatchProgress>> listHistory({String keyword = '', int offset = 0, int limit = 50}) async => [];

  @override
  Future<Map<String, AnimeTimelineProgress>> loadTimelineProgress(Set<String> subjectIds) async {
    final result = <String, AnimeTimelineProgress>{};
    for (final row in await listHistory()) {
      if (subjectIds.contains(row.subjectId) && row.lastPlayedAt != null) {
        result.putIfAbsent(row.subjectId, () => (latest: row, resume: row.playbackCompleted ? null : row));
      }
    }
    return result;
  }

  @override
  Future<Map<String, AnimeWatchProgress?>> loadTrackingProgress(String subjectId, Set<String> episodeIds) async => {};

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
