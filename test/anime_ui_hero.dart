import 'dart:async';
import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:superxd/domain/anime_models.dart';
import 'package:superxd/domain/anime_workspace_port.dart';
import 'package:superxd/theme/campus_field_table.dart';
import 'package:superxd/theme/campus_hero_backdrop.dart';
import 'package:superxd/theme/campus_palette.dart';
import 'package:superxd/theme/campus_theme.dart';
import 'package:superxd/toolbox/cinema/anime/anime_collection.dart';
import 'package:superxd/toolbox/cinema/anime/anime_detail_page.dart';
import 'package:superxd/toolbox/cinema/anime/anime_downloads_port.dart';
import 'package:superxd/toolbox/cinema/anime/anime_extensions_port.dart';
import 'package:superxd/toolbox/cinema/anime/anime_follow_sheet.dart';
import 'package:superxd/toolbox/cinema/anime/anime_routes.dart';
import 'package:superxd/toolbox/cinema/anime/anime_service.dart';
import 'package:superxd/toolbox/cinema/anime/anime_source_sheet.dart';
import 'package:superxd/toolbox/cinema/anime/anime_ui_kit.dart';
import 'package:superxd/toolbox/toolbox_cover_seal.dart';

import 'anime_ui_support.dart';

const _width = 48, _height = 72;

Uint8List _cover(int left, int right) {
  final bytes = ByteData(_width * _height * 4);
  for (var i = 0; i < _width * _height; i++) {
    bytes.setUint32(i * 4, i % _width < _width ~/ 2 ? left : right);
  }
  return bytes.buffer.asUint8List();
}

Widget _host(CampusPalette palette, ImageProvider<Object>? cover, {bool highContrast = false}) => Theme(
  data: campusTheme(palette: palette),
  child: MediaQuery(
    data: MediaQueryData(highContrast: highContrast, disableAnimations: true),
    child: Directionality(
      textDirection: TextDirection.ltr,
      child: Center(
        child: SizedBox(width: 360, height: 280, child: CampusHeroBackdrop(image: cover)),
      ),
    ),
  ),
);

void main() => heroTests();

final _subject = AnimeSubject(
  subjectId: 'bgm:23',
  bangumiId: 23,
  title: '合成系列',
  titleCn: '蓝星漫游记',
  aliases: const ['星海'],
  airDate: DateTime.utc(2026, 7),
  airWeekday: 5,
  totalEpisodes: 23,
  ratingScore: 8.3,
  votes: 12345,
  votesCount: const {'8': 12, '9': 102},
  summary: '播出简介' * 60,
  tags: ['合成', for (var i = 0; i < 25; i++) '校园剧集$i'],
  tagCounts: const {'合成': 60},
  updatedAt: DateTime.utc(2026),
);

class _Playback extends FakeAnimeWorkspace implements AnimeExtensionsPort, AnimeDownloadsPort {
  bool offline = true;
  bool installed = false;
  int? position;
  int reads = 0;
  Completer<void>? block;

  @override
  Future<List<AnimeExtensionItem>> installedSources() async => [
    if (installed) const AnimeExtensionItem(id: 'source', name: '合成番源', enabled: true),
  ];

  @override
  Future<void> downloadsReady({bool retry = false}) async {}

  @override
  Stream<void> get downloadChanges => const Stream.empty();

  @override
  List<AnimeDownloadItem> get downloadTasks => [
    if (offline)
      AnimeDownloadItem(
        taskKey: 'task',
        subject: _subject,
        episodeId: 'ep:main:2',
        episodeTitle: '第二集',
        episode: const AnimeEpisode(
          subjectId: 'bgm:23',
          seasonId: 'season-two',
          episodeId: 'ep:main:2',
          episodeNumber: 2,
          bangumiEpisodeId: 207,
        ),
        sourceId: 'source',
        roadKey: 'road:1',
        state: AnimeDownloadState.completed,
      ),
  ];

  @override
  Future<List<AnimeWatchProgress>> listContinueWatching(int limit) async {
    reads++;
    if (block case final gate?) await gate.future;
    return [
      if (position case final ms?)
        AnimeWatchProgress(
          subjectId: _subject.subjectId,
          episodeId: 'ep:main:4',
          seasonId: 'season-four',
          episodeTitle: '迟到的明信片',
          sourceId: 'source',
          roadKey: 'road:1',
          episodeNumber: 4,
          positionMs: ms,
          updatedAt: DateTime.utc(2026),
        ),
    ];
  }
}

class _DeepPlayback extends _Playback {
  final lookups = <Set<String>>[];

  @override
  Future<List<AnimeWatchProgress>> listContinueWatching(int limit) async => [
    for (var i = 0; i < limit; i++)
      AnimeWatchProgress(subjectId: 'local:$i', episodeId: 'ep:main:1', updatedAt: DateTime.utc(2026)),
  ];

  @override
  Future<Map<String, AnimeTimelineProgress>> loadTimelineProgress(Set<String> subjectIds) async {
    lookups.add(subjectIds);
    final id = _subject.subjectId;
    return {
      id: (
        latest: AnimeWatchProgress(
          subjectId: id, episodeId: 'ep:main:3', episodeNumber: 3, completed: true, updatedAt: DateTime.utc(2025),
        ),
        resume: AnimeWatchProgress(
          subjectId: id, episodeId: 'ep:main:4', episodeNumber: 4, sourceId: 'source',
          roadKey: 'road:2', seasonId: 'season-one', updatedAt: DateTime.utc(2025),
        ),
      ),
    };
  }
}

void heroTests() {
  testWidgets('头图随宽度限幅，深浅主题和大字号下分栏与正文互不遮挡', (tester) async {
    final service = AnimeService(workspace: FakeAnimeWorkspace());
    addTearDown(service.dispose);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    for (final width in [320.0, 360.0, 390.0, 411.0, 600.0, 720.0, 839.0, 840.0, 900.0]) {
      tester.view.physicalSize = Size(width, 940);
      for (final dark in [false, true]) {
        for (final scale in [1.0, 1.3, if (width == 360) 2.0]) {
          await tester.pumpWidget(
            MaterialApp(
              key: ValueKey((width, dark, scale)),
              theme: campusTheme(palette: dark ? CampusPalette.darkValues.first : CampusPalette.values.first),
              builder: (context, child) => MediaQuery(
                data: MediaQuery.of(context)
                    .copyWith(textScaler: TextScaler.linear(scale), highContrast: scale > 1.3, boldText: scale > 1.3),
                child: child!,
              ),
              home: AnimeDetailPage(service: service, subject: _subject),
            ),
          );
          await tester.pumpAndSettle();
          expect(tester.takeException(), isNull, reason: '$width / $dark / $scale');
          final poster = tester.getSize(find.byType(AnimeCollectionCover));
          final hero = tester.getRect(find.byType(CampusHeroBackdrop));
          final main = tester.getRect(find.byType(NestedScrollView));
          expect(hero.left, 0);
          expect(hero.right, width);
          if (width >= 840) {
            expect(main.left, greaterThanOrEqualTo(360));
            expect(main.right, width);
          }
          final contentWidth = width >= 840 ? 360.0 : width.clamp(0.0, 720.0);
          expect(poster.width, (contentWidth * .3).clamp(104.0, 148.0));
          expect(poster.height, poster.width * 1.5);
          expect(find.byType(ToolboxCoverSeal), findsOneWidget);
          expect(find.byType(AnimeFollowPill), findsOneWidget);
          expect(find.byTooltip('番源'), findsOneWidget);
          final tabs = find.byType(CampusTabs<AnimeDetailTab>);
          expect(tester.getBottomLeft(tabs).dy, lessThan(tester.getTopLeft(find.text(_subject.summary)).dy));
          expect(tester.getSize(find.byType(AnimeDetailPrimary)).height, greaterThanOrEqualTo(52));
        }
      }
    }
  });

  testWidgets('概览简介折叠三行，标签两行带票数并保留展开余数，滚动自动收放主按钮', (tester) async {
    final service = AnimeService(workspace: FakeAnimeWorkspace());
    addTearDown(service.dispose);
    await animePump(tester, AnimeDetailPage(service: service, subject: _subject));
    final primary = find.byType(AnimeDetailPrimary);
    expect(tester.getSize(primary).width, greaterThan(52));
    expect(tester.widget<Text>(find.text(_subject.summary)).maxLines, 3);
    expect(find.byTooltip('展开简介'), findsOneWidget);
    expect(find.text('合成 60'), findsOneWidget);
    expect(find.text('校园剧集24'), findsNothing);
    final more = find.textContaining(RegExp(r'^\+\d+$'));
    final hidden = int.parse(tester.widget<Text>(more).data!.substring(1));
    expect(hidden + find.textContaining('校园剧集').evaluate().length, 25);
    expect(find.byType(CampusFieldTable), findsOneWidget);
    await tester.drag(find.byType(NestedScrollView), const Offset(0, -340));
    await tester.pumpAndSettle();
    expect(tester.getSize(primary), const Size.square(52));
    await Scrollable.ensureVisible(tester.element(more), alignment: .5);
    await tester.pumpAndSettle();
    await tester.tap(more);
    await tester.pumpAndSettle();
    expect(find.text('校园剧集24'), findsOneWidget);
    await tester.drag(find.byType(NestedScrollView), const Offset(0, 110));
    await tester.pumpAndSettle();
    expect(tester.getSize(primary).width, greaterThan(52));
  });

  testWidgets('悬浮入口依次识别续播、同线路下一集、已下载、未安装番源和搜源观看', (tester) async {
    for (final (position, offline, label) in [
      (42000, true, '续播第 4 集'),
      (0, true, '看第 4 集'),
      (null, true, '播放已下载'),
      (null, false, '先添加番源'),
      (null, false, '搜源观看'),
    ]) {
      final workspace = _Playback()
        ..offline = offline
        ..installed = label == '搜源观看'
        ..position = position;
      AnimePlayLaunchRequest? request;
      final service = AnimeService(
        workspace: workspace,
        onOpenPlayer: (value) async {
          request = value;
        },
      );
      addTearDown(service.dispose);
      await animePump(tester, AnimeDetailPage(key: UniqueKey(), service: service, subject: _subject));
      expect(find.text(label), findsOneWidget);
      expect(workspace.reads, 1, reason: '主按钮和番源胶囊仅共读一次');
      if (position == null) continue;
      await tester.tap(find.text(label));
      await tester.pumpAndSettle();
      expect(request!.resumeMs, position);
      expect(request!.episodeId, 'ep:main:4');
    }
  });

  testWidgets('番源胶囊一步打开选源，保留续播、下一集和离线成品的真实分集', (tester) async {
    for (final position in <int?>[42000, 0, null]) {
      final workspace = _Playback()..position = position;
      final opened = <AnimePlayLaunchRequest>[];
      final service = AnimeService(workspace: workspace, onOpenPlayer: (request) async => opened.add(request));
      addTearDown(service.dispose);
      await animePump(tester, AnimeDetailPage(key: UniqueKey(), service: service, subject: _subject), width: 320);
      final button = find.byTooltip('番源');
      expect(tester.getSize(button).height, greaterThanOrEqualTo(48));
      expect(tester.getSize(button).width, greaterThanOrEqualTo(48));
      await tester.tap(button);
      await tester.pumpAndSettle();
      expect(opened, isEmpty);
      final sheet = tester.widget<AnimeSourceSheet>(find.byType(AnimeSourceSheet));
      expect(sheet.subject.subjectId, _subject.subjectId);
      final target = sheet.target!;
      expect(target.subjectId, _subject.subjectId);
      if (position != null) {
        expect(target.episodeId, 'ep:main:4');
        expect(target.seasonId, 'season-four');
        expect(target.title, '迟到的明信片');
      } else {
        expect(target.episodeId, 'ep:main:2');
        expect(target.seasonId, 'season-two');
        expect(target.bangumiEpisodeId, 207);
      }
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
    }
  });

  testWidgets('T17 无痕详情隐藏旧的本机进度，不查询续播', (tester) async {
    final workspace = _Playback()..position = 42000;
    await workspace.saveSettings(const AnimeSettings(incognito: true));
    final service = AnimeService(workspace: workspace);
    addTearDown(service.dispose);
    expect(await service.load(), isTrue);
    final reads = workspace.reads;
    await animePump(tester, AnimeDetailPage(service: service, subject: _subject));
    expect(find.text('播放已下载'), findsOneWidget);
    expect(find.textContaining('续播'), findsNothing);
    expect(workspace.reads, reads);
  });

  testWidgets('首批之外按当前番补查确认过的下一集，番源和主按钮使用同一目标', (tester) async {
    final workspace = _DeepPlayback();
    final service = AnimeService(workspace: workspace);
    addTearDown(service.dispose);
    await animePump(tester, AnimeDetailPage(service: service, subject: _subject));
    expect(workspace.lookups, [<String>{_subject.subjectId}]);
    expect(find.text('看第 4 集'), findsOneWidget);
    await tester.tap(find.byTooltip('番源'));
    await tester.pumpAndSettle();
    final target = tester.widget<AnimeSourceSheet>(find.byType(AnimeSourceSheet)).target!;
    expect(target.episodeId, 'ep:main:4');
    expect(target.seasonId, 'season-one');
  });

  testWidgets('读取续播时开启无痕，迟到的进度不能改写两个播放入口', (tester) async {
    final gate = Completer<void>();
    final workspace = _Playback()
      ..position = 42000
      ..block = gate;
    final service = AnimeService(workspace: workspace);
    addTearDown(service.dispose);
    // 只推进首帧。加载状态有持续动画，等待无痕切换成功后再收尾。
    await tester.pumpWidget(MaterialApp(
      theme: campusTheme(),
      home: AnimeDetailPage(service: service, subject: _subject),
    ));
    await tester.pump();
    expect(workspace.reads, 1);
    await tester.tap(find.byTooltip('番源'));
    await tester.pump();
    expect(find.byType(AnimeSourceSheet), findsNothing);
    expect(await service.setIncognito(true), isTrue);
    gate.complete();
    await tester.pumpAndSettle();
    expect(find.text('播放已下载'), findsOneWidget);
    expect(find.textContaining('续播'), findsNothing);
    await tester.tap(find.byTooltip('番源'));
    await tester.pumpAndSettle();
    expect(tester.widget<AnimeSourceSheet>(find.byType(AnimeSourceSheet)).target?.bangumiEpisodeId, 207);
    expect(workspace.reads, 1);
    expect(tester.takeException(), isNull);
  });

  test('八套配色逐像素核对模糊头图的标题、辅助文字与主色对比度', () {
    const palettes = [...CampusPalette.values, ...CampusPalette.darkValues];
    expect(palettes, hasLength(8));
    for (final palette in palettes) {
      final inks = [
        palette.onSurface,
        palette.onSurfaceVariant,
        palette.primary,
      ].map((ink) => ink.computeLuminance() + .05).toList();
      // 预乘 RGBA，含相反亮度的边界、彩色、半透明和全透明封面。
      for (final (left, right) in const [
        (0x000000ff, 0xffffffff),
        (0x2468dfff, 0xff5511ff),
        (0x7f007f7f, 0x00000000),
        (0xacb054ff, 0x505041ff),
      ]) {
        final pixels = _cover(left, right);
        applyCampusHeroVeil(pixels, palette);
        var minimum = double.infinity;
        for (var i = 0; i < pixels.length; i += 4) {
          final color = Color.fromARGB(pixels[i + 3], pixels[i], pixels[i + 1], pixels[i + 2]);
          if (pixels[i + 3] != 255) fail('头图露出未经校验的底色');
          if (i >= pixels.length - _width * 4) expect(color, palette.backgroundTop);
          final background = color.computeLuminance() + .05;
          for (final ink in inks) {
            minimum = math.min(minimum, math.max(background, ink) / math.min(background, ink));
          }
        }
        expect(minimum, greaterThanOrEqualTo(4.5), reason: '${palette.label} ${palette.brightness} $left $right');
      }
    }
  });

  test('模糊过渡保留左右色差，纯色封面向下逐渐融入背景', () {
    final palette = CampusPalette.values.first;
    final split = _cover(0x000000ff, 0xffffffff);
    applyCampusHeroVeil(split, palette);
    final top = [for (var i = 0; i < _width; i++) split[i * 4]];
    expect(top.first, lessThan(top.last));
    expect(top.toSet().length, greaterThan(3));

    final black = _cover(0x000000ff, 0x000000ff);
    applyCampusHeroVeil(black, palette);
    final column = [for (var i = 0; i < _height; i++) black[i * _width * 4]];
    expect(column.toSet().length, greaterThan(3));
    expect(column, orderedEquals(column.toList()..sort()));
  });

  testWidgets('无图和高对比度仅铺主题实色，高对比度不发起图片解码', (tester) async {
    final palette = CampusPalette.darkValues.last;
    final cover = MemoryImage(Uint8List(0));
    for (final highContrast in [false, true]) {
      await tester.pumpWidget(_host(palette, highContrast ? cover : null, highContrast: highContrast));
      final fill = find.descendant(of: find.byType(CampusHeroBackdrop), matching: find.byType(ColoredBox));
      expect(tester.widget<ColoredBox>(fill).color, palette.backgroundTop);
      expect(tester.getSize(fill), const Size(360, 280));
      expect(find.byType(RawImage), findsNothing);
      expect(imageCache.statusForKey(cover).untracked, isTrue);
    }
  });

  testWidgets('普通模式将封面降采样后铺满，切高对比度立即撤下图像', (tester) async {
    final palette = CampusPalette.values.first;
    final cover = await tester.runAsync(() async {
      final recorder = ui.PictureRecorder();
      Canvas(recorder).drawColor(Colors.black, BlendMode.src);
      final picture = recorder.endRecording();
      final image = await picture.toImage(240, 360);
      picture.dispose();
      try {
        final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
        return MemoryImage(Uint8List.sublistView(bytes!));
      } finally {
        image.dispose();
      }
    });
    await tester.pumpWidget(_host(palette, cover!));
    final loaded = find.byWidgetPredicate((widget) => widget is RawImage && widget.image != null);
    for (var i = 0; i < 250 && loaded.evaluate().isEmpty; i++) {
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 20)));
      await tester.pump();
    }
    expect(loaded, findsOneWidget, reason: 'Skia 和 Impeller 均需能将降采样像素还原为头图');
    final raw = tester.widget<RawImage>(loaded);
    expect([raw.image!.width, raw.image!.height], [_width, _height]);
    expect(tester.getSize(loaded), const Size(360, 280));
    final actual = await tester.runAsync(() => raw.image!.toByteData());
    final expected = _cover(0x000000ff, 0x000000ff);
    applyCampusHeroVeil(expected, palette);
    expect(Uint8List.sublistView(actual!), expected);
    await tester.pumpWidget(_host(palette, cover, highContrast: true));
    expect(find.byType(RawImage), findsNothing);
  });
}
