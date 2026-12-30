import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:superxd/domain/anime_models.dart';
import 'package:superxd/theme/campus_glass_menu.dart';
import 'package:superxd/theme/campus_transitions.dart';
import 'package:superxd/toolbox/cinema/anime/anime_service.dart';
import 'package:superxd/toolbox/cinema/anime/player/anime_player_overlays.dart';
import 'package:superxd/toolbox/cinema/anime/player/anime_syncplay_sheet.dart';
import 'package:superxd/toolbox/cinema/cinema_engine.dart';

import 'anime_ui_support.dart';

class _Workspace extends FakeAnimeWorkspace {
  @override
  Future<void> clearAll() async {}
}

void main() {
  late AnimeService service;
  late AnimePlayerOverlays overlays;
  late Object session;
  final holds = <bool>[];

  Future<BuildContext> attach(WidgetTester tester) async {
    service = AnimeService(workspace: _Workspace());
    addTearDown(service.dispose);
    holds.clear();
    session = Object();
    overlays = AnimePlayerOverlays(
      service: service,
      session: () => session,
      alive: () => true,
      onChanged: () => holds.add(overlays.active),
    );
    addTearDown(overlays.dispose);
    await animePump(tester, const Scaffold(body: Center(child: Text('播放器'))));
    final context = tester.element(find.text('播放器'));
    overlays.attach(context);
    return context;
  }

  Future<String?> open(BuildContext context) => showAnimePlayerSheet<String>(
    context: context,
    builder: (_) => const CampusSheetPanel(child: Text('设置面板')),
  );

  testWidgets('子弹层入栈当帧已登记，灰度撤回不会遗留未构建的弹层', (tester) async {
    final context = await attach(tester);
    final result = open(context);
    expect(overlays.active, isTrue);
    service.dismissPages();
    await tester.pumpAndSettle();
    expect(await result, isNull);
    expect(overlays.active, isFalse);
    expect(find.text('设置面板'), findsNothing);
    expect(find.text('播放器'), findsOneWidget);
  });

  testWidgets('清除工作区撤回嵌套确认框和面板，保留其他页面', (tester) async {
    final context = await attach(tester);
    final result = open(context);
    await tester.pumpAndSettle();
    final dialog = showAnimePlayerConfirm(
      tester.element(find.text('设置面板')),
      title: '移除屏蔽词？',
      message: '将不再屏蔽此内容。',
      action: '移除',
      destructive: true,
    );
    await tester.pumpAndSettle();
    expect(find.text('移除屏蔽词？'), findsOneWidget);
    expect(holds, [true]);
    final retained = Navigator.of(context).push(CampusPageRoute<void>(
      name: 'Retained',
      builder: (_) => const Scaffold(body: Text('其他页面')),
    ));
    await tester.pumpAndSettle();
    expect(await service.clearAll(), isTrue);
    await tester.pumpAndSettle();
    expect(await result, isNull);
    expect(await dialog, isFalse);
    expect(overlays.active, isFalse);
    expect(find.text('其他页面'), findsOneWidget);
    Navigator.of(context).pop();
    await tester.pumpAndSettle();
    await retained;
    expect(find.text('播放器'), findsOneWidget);
    expect(find.text('设置面板'), findsNothing);
    expect(find.text('移除屏蔽词？'), findsNothing);
  });

  testWidgets('一起看等待握手准备时工作区失效，迟到的房间只关闭，不连接', (tester) async {
    final context = await attach(tester);
    final wait = Completer<void>();
    bool opened = false, connected = false, closed = false;
    final room = AnimeSyncplayController(
      title: '合成番剧',
      episode: const AnimeEpisode(subjectId: 'show', seasonId: 's1', episodeId: 'ep1'),
      state: () => const CinemaEngineState(duration: Duration(minutes: 24)),
      seek: (_) async {},
      setPlaying: (_) async {},
      setRate: (_) async {},
      open: ({required endpoint, required username, required room, required identity, password}) async {
        opened = true;
        await wait.future;
        return AnimeSyncplayRoom(
          events: const Stream.empty(),
          chats: const Stream.empty(),
          rttMs: () => null,
          connect: () async => connected = true,
          close: () async => closed = true,
          sendChat: (_) async {},
          setIdentity: (_) async {},
          updatePlayback: ({
            required positionMs, required paused, required rate, required buffering, required doSeek, required fromRemote,
          }) async {},
          takeInvitation: (_, _) => const {},
        );
      },
    );
    addTearDown(room.dispose);
    final sheet = room.show(context);
    await tester.pumpAndSettle();
    final fields = find.byType(TextField);
    await tester.enterText(fields.at(0), 'tls://room.example.org');
    await tester.enterText(fields.at(1), '账号甲');
    final create = find.text('创建房间');
    await tester.ensureVisible(create);
    await tester.pumpAndSettle();
    await tester.tap(create);
    expect(opened, isTrue);
    service.dismissPages();
    await tester.pumpAndSettle();
    await sheet;
    wait.complete();
    await tester.pump();
    expect((connected, closed), (false, true));
    expect(overlays.active, isFalse);
  });

  testWidgets('短菜单与自定义定时分层占用控件，旧会话返回的选择无效', (tester) async {
    final context = await attach(tester);
    final result = open(context);
    await tester.pumpAndSettle();
    final sheet = tester.element(find.text('设置面板'));
    final menu = showAnimePlayerMenu<int>(
      sheet,
      items: const [CampusMenuItem(value: 1, label: '管理')],
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('管理'));
    await tester.pumpAndSettle();
    expect(await menu, 1);
    expect(overlays.active, isTrue);
    final dialog = showAnimePlayerDialog<int>(
      context: sheet,
      builder: (_) => const CampusGlassDialog(title: Text('自定义定时')),
    );
    await tester.pumpAndSettle();
    session = Object();
    Navigator.of(context).pop(15);
    await tester.pumpAndSettle();
    expect(await dialog, isNull);
    overlays.dismiss();
    await tester.pumpAndSettle();
    expect(await result, isNull);
    expect(holds, [true, false]);
    expect(find.text('设置面板'), findsNothing);
  });
}
