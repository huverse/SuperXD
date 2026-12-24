import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:superxd/domain/anime_models.dart';
import 'package:superxd/domain/anime_workspace_port.dart';
import 'package:superxd/theme/campus_theme.dart';
import 'package:superxd/toolbox/cinema/anime/player/anime_oped_bar.dart';
import 'package:superxd/toolbox/cinema/anime/player/anime_player_args.dart';

const _length = Duration(minutes: 22);
const _episode = AnimeEpisode(subjectId: 'subject', seasonId: 'spring', episodeId: 'episode');

class _Workspace extends Fake implements AnimeWorkspacePort {
  var settings = const AnimeSettings(incognito: true, danmakuOpacity: 0.43);
  final cuts = <(String, String, String), AnimeOpEdSegment>{};
  int writes = 0;

  @override
  Future<AnimeSettings> loadSettings() async => settings;

  @override
  Future<void> saveSettings(AnimeSettings settings) async => this.settings = settings;

  @override
  Future<AnimeOpEdSegment?> loadSegment(String subjectId, String seasonId, String cutKey) async =>
      cuts[(subjectId, seasonId, cutKey)];

  @override
  Future<void> saveSegment(AnimeOpEdSegment segment) async {
    writes++;
    cuts[(segment.subjectId, segment.seasonId, segment.cutKey)] = segment;
  }
}

void main() => registerOpEdTests();

void registerOpEdTests() {
  group('动漫播放器按剪辑版跳过片头片尾', () {
    late _Workspace workspace;
    late AnimeOpEdController oped;
    late List<Duration> jumps;
    Duration? exact;
    Completer<void>? waiting;

    setUp(() async {
      workspace = _Workspace();
      jumps = [];
      exact = null;
      waiting = null;
      await workspace.saveSegment(
        AnimeOpEdSegment(
          subjectId: _episode.subjectId,
          seasonId: _episode.seasonId,
          cutKey: 'full',
          updatedAt: DateTime.utc(2026),
          opStartMs: 0,
          opEndMs: 63123,
          edStartMs: 1240000,
          edEndMs: 1310000,
        ),
      );
    });

    Future<void> open({String cut = 'full', AnimeSkipMode mode = AnimeSkipMode.automatic}) async {
      oped = AnimeOpEdController(
        workspace: workspace,
        episode: _episode,
        cutKey: cut,
        mode: mode,
        readPosition: () => exact!,
        seek: (target) async {
          jumps.add(target);
          await waiting?.future;
        },
      );
      addTearDown(oped.dispose);
      await oped.initialize();
    }

    Future<void> showBar(WidgetTester tester, {bool inline = false, bool Function()? canSeek}) async {
      final bar = oped.bar(canSeek: canSeek);
      await tester.pumpWidget(
        MaterialApp(
          theme: campusTheme(),
          home: Scaffold(
            body: Builder(
              builder: (context) => Column(
                children: [
                  TextButton(onPressed: () => oped.show(context), child: const Text('校准')),
                  if (inline) AnimeOpEdSlot(inline: true, child: bar),
                  if (inline) AnimeOpEdSlot.unobstructed(bar: bar, child: const Text('中央播放')),
                  AnimeOpEdSlot(inline: false, showIntro: !inline, child: bar),
                ],
              ),
            ),
          ),
        ),
      );
    }

    test('片头从零有效，暂停、时长未知或跳过边界外不触发', () async {
      await open();
      oped.update(Duration.zero, Duration.zero, true);
      oped.update(Duration.zero, _length, false);
      oped.update(const Duration(milliseconds: 63123), _length, true);
      oped.update(const Duration(milliseconds: 1310000), _length, true);
      expect(jumps, isEmpty);
      oped.update(Duration.zero, _length, true);
      expect(jumps, [const Duration(milliseconds: 63123)]);
    });

    test('同季剪辑版不混用，超出当前片长的片尾不跳转', () async {
      await open(cut: 'short');
      oped.update(Duration.zero, _length, true);
      await open();
      oped.update(const Duration(minutes: 21), const Duration(minutes: 21, seconds: 10), true);
      expect(jumps, isEmpty);
    });

    test('快速切换弹幕与跳过设置时保留两次更新和原无痕偏好', () async {
      await Future.wait([
        updateAnimePlayerSettings(workspace, (old) => old.copyWith(danmakuEnabled: true)),
        updateAnimePlayerSettings(workspace, (old) => old.copyWith(skipMode: AnimeSkipMode.ask)),
      ]);
      expect(workspace.settings.danmakuEnabled, isTrue);
      expect(workspace.settings.skipMode, AnimeSkipMode.ask);
      expect(workspace.settings.incognito, isTrue);
    });

    testWidgets('关闭时没有提示按钮也不跳转', (tester) async {
      await open(mode: AnimeSkipMode.off);
      await showBar(tester);
      oped.update(Duration.zero, _length, true);
      await tester.pump();
      expect(find.text('跳过片头'), findsNothing);
      expect(jumps, isEmpty);
    });

    testWidgets('关闭自动提示时仍可主动点工具栏 OP，片尾与校准范围外不展示', (tester) async {
      await open(mode: AnimeSkipMode.off);
      await showBar(tester, inline: true);
      oped.update(const Duration(seconds: 13), _length, true);
      await tester.pump();
      expect(jumps, isEmpty);
      await tester.tap(find.text('OP'));
      await tester.pump();
      expect(jumps, [const Duration(milliseconds: 63123)]);
      oped.update(jumps.single, _length, true);
      await tester.pump(const Duration(seconds: 2));
      expect(find.text('OP'), findsNothing);
      oped.update(const Duration(minutes: 21), _length, true);
      await tester.pump();
      expect(find.text('跳过片尾'), findsNothing);
      expect(jumps, hasLength(1));
    });

    testWidgets('片头开始前可主动跳过，自动模式不提前跳，撤销仅保留两秒', (tester) async {
      await workspace.saveSegment(
        AnimeOpEdSegment(
          subjectId: _episode.subjectId,
          seasonId: _episode.seasonId,
          cutKey: 'delayed',
          updatedAt: DateTime.utc(2026),
          opStartMs: 50000,
          opEndMs: 92000,
        ),
      );
      await open(cut: 'delayed');
      await showBar(tester, inline: true);
      oped.update(const Duration(seconds: 8), _length, true);
      await tester.pump();
      expect(jumps, isEmpty);
      expect(find.text('跳过片头'), findsNothing);
      expect(find.text('中央播放'), findsOneWidget);
      final button = find.byTooltip('跳过片头');
      expect(tester.getSize(button), const Size.square(48));
      await tester.tap(button);
      await tester.pump();
      expect(jumps, [const Duration(seconds: 92)]);
      oped.update(jumps.single, _length, true);
      await tester.pump(const Duration(milliseconds: 1999));
      final undo = find.text('已跳到 01:32 · 撤销');
      expect(undo, findsOneWidget);
      expect(button, findsNothing);
      expect(find.text('中央播放'), findsNothing);
      await tester.pump(const Duration(milliseconds: 1));
      expect(undo, findsNothing);
      expect(button, findsNothing);
      expect(find.text('中央播放'), findsOneWidget);
    });

    testWidgets('片头跳转与撤销均在点按时检查房间权限，恢复原毫秒', (tester) async {
      await open(mode: AnimeSkipMode.ask);
      var permitted = false;
      await showBar(tester, inline: true, canSeek: () => permitted);
      const from = Duration(milliseconds: 13714);
      oped.update(from, _length, true);
      await tester.pump();
      await tester.tap(find.text('OP'));
      await tester.pumpAndSettle();
      expect(jumps, isEmpty);
      expect(find.text('只有房主可以拖动进度'), findsOneWidget);
      await tester.pump(const Duration(seconds: 5));
      await tester.pumpAndSettle();
      permitted = true;
      await tester.tap(find.text('OP'));
      await tester.pump();
      const target = Duration(milliseconds: 63123);
      expect(jumps, [target]);
      oped.update(target, _length, true);
      await tester.pump();
      final undo = find.text('已跳到 01:03 · 撤销');
      permitted = false;
      await tester.tap(undo);
      await tester.pump();
      expect(jumps, [target]);
      permitted = true;
      await tester.tap(undo);
      await tester.pump();
      expect(jumps, [target, from]);
      await tester.pump(const Duration(seconds: 5));
      await tester.pumpAndSettle();
    });

    testWidgets('提示模式仅点击才跳，撤销在六秒后收起', (tester) async {
      await open(mode: AnimeSkipMode.ask);
      await showBar(tester);
      oped.update(const Duration(minutes: 21), _length, true);
      await tester.pump();
      expect(jumps, isEmpty);
      await tester.tap(find.text('跳过片尾'));
      oped.update(const Duration(seconds: 1310), _length, true);
      await tester.pump();
      expect(jumps, [const Duration(seconds: 1310)]);
      expect(find.text('撤销跳过片尾'), findsOneWidget);
      await tester.pump(const Duration(seconds: 6));
      expect(find.text('撤销跳过片尾'), findsNothing);
    });

    testWidgets('撤销恢复原毫秒，重复时钟不会立即再跳，片尾仍自动跳', (tester) async {
      await open();
      await showBar(tester);
      const from = Duration(milliseconds: 9301);
      oped.update(from, _length, true);
      oped.update(from, _length, true);
      await tester.pump();
      expect(jumps, [const Duration(milliseconds: 63123)]);
      oped.update(jumps.single, _length, true);
      await tester.tap(find.text('撤销跳过片头'));
      await tester.pump();
      oped.update(from, _length, true);
      await tester.pump();
      expect(jumps, [const Duration(milliseconds: 63123), from]);
      expect(find.text('跳过片头'), findsOneWidget);
      oped.update(const Duration(minutes: 21), _length, true);
      await tester.pump();
      expect(jumps.last, const Duration(seconds: 1310));
      expect(find.text('撤销跳过片尾'), findsOneWidget);
      await tester.pump(const Duration(seconds: 6));
    });

    testWidgets('打开校准面板后四个时间点和模式独立持久化', (tester) async {
      await open(cut: 'short', mode: AnimeSkipMode.off);
      oped.update(Duration.zero, _length, false);
      await showBar(tester);
      await tester.tap(find.text('校准'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('自动跳过'));
      await tester.pumpAndSettle();
      expect(workspace.settings.skipMode, AnimeSkipMode.automatic);
      expect(workspace.settings.incognito, isTrue);
      expect(workspace.settings.danmakuOpacity, 0.43);
      for (final (marker, ms) in [('片头起点', 30), ('片头终点', 58001), ('片尾起点', 1200100), ('片尾终点', 1290345)]) {
        exact = Duration(milliseconds: ms);
        await tester.ensureVisible(find.text(marker));
        await tester.tap(find.text(marker));
        await tester.pumpAndSettle();
      }
      expect(workspace.writes, 5);
      final segment = (await workspace.loadSegment('subject', 'spring', 'short'))!;
      expect(segment.userCalibrated, isTrue);
      expect(segment.updatedAt.isUtc, isTrue);
      expect([segment.opStartMs, segment.opEndMs, segment.edStartMs, segment.edEndMs], [30, 58001, 1200100, 1290345]);
      expect((await workspace.loadSegment('subject', 'spring', 'full'))?.opEndMs, 63123);
      oped.update(const Duration(seconds: 2), _length, true);
      expect(jumps, isEmpty);
      await tester.tap(find.byTooltip('关闭设置'));
      await tester.pumpAndSettle();
      expect(jumps, [const Duration(milliseconds: 58001)]);
      await tester.pump(const Duration(seconds: 6));
    });

    testWidgets('反向标记、区间交叉均拒绝写入', (tester) async {
      await open();
      oped.update(Duration.zero, _length, false);
      await showBar(tester);
      await tester.tap(find.text('校准'));
      await tester.pumpAndSettle();
      exact = const Duration(minutes: 2);
      await tester.tap(find.text('片头起点'));
      await tester.pump(const Duration(milliseconds: 500));
      expect(find.text('片头终点须晚于起点'), findsOneWidget);
      await tester.pump(const Duration(seconds: 6));
      await tester.pumpAndSettle();
      exact = const Duration(seconds: 40);
      await tester.ensureVisible(find.text('片尾起点'));
      await tester.tap(find.text('片尾起点'));
      await tester.pump(const Duration(milliseconds: 500));
      expect(find.text('片头与片尾不能重叠'), findsOneWidget);
      expect(workspace.writes, 1);
      await tester.pump(const Duration(seconds: 6));
      await tester.pumpAndSettle();
    });

    testWidgets('旧控制器释放后在途跳转结束不再发通知或创建定时器', (tester) async {
      waiting = Completer<void>();
      final previous = AnimeOpEdController(
        workspace: workspace,
        episode: _episode,
        cutKey: 'full',
        mode: AnimeSkipMode.automatic,
        seek: (_) => waiting!.future,
      );
      await previous.initialize();
      previous.update(Duration.zero, _length, true);
      previous.dispose();
      waiting!.complete();
      await tester.pump();
      expect(tester.takeException(), isNull);
    });
  });
}
