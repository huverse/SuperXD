import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' show RequestAbortedException;

import 'package:superxd/domain/anime_bangumi_routes.dart';
import 'package:superxd/domain/anime_models.dart';
import 'package:superxd/theme/campus_icons.dart';
import 'package:superxd/theme/campus_palette.dart';
import 'package:superxd/toolbox/cinema/anime/anime_detail_port.dart';
import 'package:superxd/toolbox/cinema/anime/anime_poster_card.dart';
import 'package:superxd/toolbox/cinema/anime/anime_service.dart';
import 'package:superxd/toolbox/toolbox_cover_seal.dart';
import 'package:superxd/toolbox/toolbox_image.dart';

import 'anime_ui_support.dart';

const _medium = 'https://lain.bgm.tv/pic/cover/m/42.jpg';
const _large = 'https://lain.bgm.tv/pic/cover/l/42.jpg';

class _Detail extends Fake implements AnimeDetailPort {
  @override
  bool browseAllowed = true;
}

void main() {
  tearDown(() => imageCache.clear());

  testWidgets('仅官方拦截原图和备选里的镜像、中继，撤回同意后旧提供者也拒绝中继跳转', (tester) async {
    final service = AnimeService(workspace: FakeAnimeWorkspace());
    addTearDown(service.dispose);
    late BuildContext context;
    await animePump(tester, AnimePosterScope(
      detail: _Detail(), browseService: service,
      child: Builder(builder: (value) {
        context = value;
        return const SizedBox();
      }),
    ));
    ToolboxRemoteImage image(String url, [String? fallback]) =>
        animePosterProvider(context, url: url, fallbackUrl: fallback, width: 40, height: 60);
    final relay = animeCoverRelayUri(Uri.parse(_medium))!, alternate = animeCoverRelayUri(Uri.parse(_large))!;
    expect(image(relay.toString(), _medium).url, _medium);
    expect(image(_medium, relay.toString()).fallbackUrl, isNull);
    await service.updateSettings((s) => s.copyWith(coverRelayEnabled: true));
    expect(image(_medium).fallbackUrls, isEmpty);
    await service.updateSettings((s) => s.copyWith(
      coverRelayEnabled: true, coverRelayConsentGiven: true, bangumiPinnedCoverCandidate: BangumiCandidate.lain,
    ));
    final native = image(_medium, _large);
    expect((native.url, native.fallbackUrl), (_medium, _large));
    expect(image('https://other.example/42.jpg', _large).url, _large);
    expect(native.fallbackUrls, [relay.toString(), alternate.toString()]);
    expect(native.allowTarget!(relay), isTrue);
    expect(image('$_medium?tag=x').fallbackUrls, isEmpty);
    expect(image('$_medium#y').fallbackUrls, isEmpty);
    await service.updateSettings((s) => s.copyWith(bangumiPinnedCoverCandidate: BangumiCandidate.wsrv));
    final pinned = image(_medium, _large);
    expect((pinned.url, pinned.fallbackUrl), (relay.toString(), alternate.toString()));
    expect(pinned.fallbackUrls, [_medium, _large]);
    expect(pinned.allowRedirect!(relay, Uri.parse('https://third.example/cover')), isFalse);
    expect(pinned.allowRedirect!(Uri.parse(_medium), Uri.parse(_large)), isTrue);
    expect(pinned.allowRedirect!(Uri.parse(_medium), relay), isFalse);
    final scaled = Uri.parse('https://lain.bgm.tv/r/800/pic/cover/l/13/c5/1_ZI8Y9.jpg');
    expect(image(scaled.toString()).url, animeCoverRelayUri(scaled)!.toString());
    for (final target in [
      'https://wsrv.nl/?url=https://other.example/pic/a.jpg', 'https://images.weserv.nl/cover',
      'https://images.weserv.nl./cover', 'https://cdn.wsrv.nl/cover', 'https://wsrv.nl./cover',
      'https://wsrv.nl/?url=%FF',
    ]) {
      expect(pinned.allowTarget!(Uri.parse(target)), isFalse);
    }
    await service.updateSettings((s) => s.copyWith(coverRelayEnabled: false));
    expect(pinned.allowTarget!(relay), isFalse);
    await service.updateSettings((s) => s.copyWith(
      coverRelayEnabled: true, bangumiHostMode: AnimeBangumiHostMode.official,
    ));
    for (final target in [relay.toString(), 'https://api.bgmapi.com/m.jpg', 'https://proxy.example/m.jpg']) {
      expect(pinned.allowTarget!(Uri.parse(target)), isFalse);
      expect(image(target, _medium).url, _medium);
      expect(image(_medium, target).fallbackUrl, isNull);
    }
    expect(image(_medium, _large).fallbackUrls, isEmpty);
  });

  testWidgets('禁图保留片名，动漫 80dp 起用大印，空名在大小两档都显示番', (tester) async {
    final subject = AnimeSubject(
      subjectId: 'bgm:42', title: '星港', coverLargeUrl: _large, coverMediumUrl: _medium, updatedAt: DateTime.utc(2026),
    );
    final denied = AnimePosterImage.cover(subject, allowImages: false);
    expect((denied.url, denied.fallbackUrl), ('', null));
    await animePump(tester, Scaffold(body: Row(children: [
      for (final image in [denied, const AnimePosterImage(url: '')])
        for (final width in [79.0, 80.0]) SizedBox(width: width, height: width * 1.5, child: image),
    ])));
    expect(find.byType(Image), findsNothing);
    final seals = find.byType(ToolboxCoverSeal);
    expect(seals, findsNWidgets(4));
    for (final (i, (label, size)) in const [('星\n港', 18), ('星\n港', 28), ('番', 26), ('番', 40)].indexed) {
      final text = tester.widget<RichText>(find.descendant(of: seals.at(i), matching: find.byType(RichText)));
      expect(text.text.toPlainText(), label);
      expect(text.text.style!.fontSize, size);
    }
  });

  testWidgets('封面加载和成功淡入都没有字，换图撤下上次失败印，取消和头像失败不提示中继', (tester) async {
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    final service = AnimeService(workspace: FakeAnimeWorkspace());
    addTearDown(service.dispose);
    final selected = ValueNotifier(0);
    addTearDown(selected.dispose);
    final responses = List.generate(4, (_) => Completer<ImageInfo>());
    await animePump(tester, Scaffold(body: AnimePosterScope(
      detail: _Detail(), browseService: service,
      child: ValueListenableBuilder<int>(
        valueListenable: selected,
        builder: (context, index, _) {
          final url = 'https://lain.bgm.tv/pic/cover/m/${index + 1}.jpg';
          final provider = animePosterProvider(context, url: url, width: 80, height: 120);
          imageCache.putIfAbsent(provider, () => OneFrameImageStreamCompleter(responses[index].future));
          return SizedBox(
            width: 80,
            height: 120,
            child: AnimePosterImage(url: url, title: '月港', placeholderIcon: index == 1 ? CampusIcons.account : null),
          );
        },
      ),
    )));
    final seals = find.byType(ToolboxCoverSeal);
    final gradient = find.descendant(of: find.byType(AnimePosterImage), matching: find.byType(DecoratedBox));
    expect(seals, findsNothing);
    expect(tester.widget<DecoratedBox>(gradient).decoration,
        ToolboxCoverSeal.decoration(CampusPalette.of(tester.element(gradient)), '月港'));
    responses.first.completeError(RequestAbortedException());
    await tester.pumpAndSettle();
    expect(seals, findsNothing);
    expect(service.coverRelayPrompted, isFalse);
    selected.value = 1;
    await tester.pump();
    responses[1].completeError(const FormatException('头像损坏'));
    await tester.pumpAndSettle();
    expect(find.byIcon(CampusIcons.account), findsOneWidget);
    expect(seals, findsNothing);
    expect(service.coverRelayPrompted, isFalse);
    selected.value = 2;
    await tester.pump();
    responses[2].completeError(const FormatException('封面损坏'));
    await tester.pump();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 80));
    expect(seals, findsOneWidget);
    final fade = find.ancestor(of: seals, matching: find.byType(Opacity)).first;
    expect(tester.widget<Opacity>(fade).opacity, closeTo(.5, .01));
    await tester.pump(const Duration(milliseconds: 80));
    expect(seals, findsOneWidget);
    expect(service.coverRelayPrompted, isTrue);
    selected.value = 3;
    await tester.pump();
    expect(seals, findsNothing);
    responses.last.complete(ImageInfo(image: (await tester.runAsync(() => createTestImage()))!));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 80));
    expect(seals, findsNothing);
    await tester.pumpAndSettle();
    final raw = find.descendant(of: find.byType(AnimePosterImage), matching: find.byType(RawImage));
    expect(tester.widget<RawImage>(raw).image, isNotNull);
    expect(seals, findsNothing);
  });

  for (final scenario in ['全部失败', '取消后重试', '有图成功', '不可见', '仅官方']) {
    testWidgets('可见页原生封面全部失败才提示，$scenario', (tester) async {
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      final service = AnimeService(workspace: FakeAnimeWorkspace());
      addTearDown(service.dispose);
      if (scenario == '仅官方') {
        await service.updateSettings((s) => s.copyWith(bangumiHostMode: AnimeBangumiHostMode.official));
      }
      final results = [Completer<ImageInfo>(), Completer<ImageInfo>()];
      final providers = <ToolboxRemoteImage>[];
      await animePump(tester, Scaffold(body: AnimePosterScope(
        detail: _Detail(), browseService: service,
        child: Offstage(offstage: scenario == '不可见', child: Row(children: [
          for (final (index, url) in [_medium, _large].indexed)
            Builder(builder: (context) {
              final provider = animePosterProvider(context, url: url, width: 40, height: 60);
              providers.add(provider);
              imageCache.putIfAbsent(provider, () => OneFrameImageStreamCompleter(results[index].future));
              return SizedBox(width: 40, height: 60, child: AnimePosterImage(url: url));
            }),
        ])),
      )));
      results.first.completeError(const FormatException('不可用'));
      await tester.pump();
      await tester.pumpAndSettle();
      expect(find.text('封面图床连不上'), findsNothing);
      if (scenario == '有图成功') {
        results.last.complete(ImageInfo(image: (await tester.runAsync(() => createTestImage()))!));
      } else {
        results.last.completeError(const FormatException('不可用'));
      }
      await tester.pump();
      await tester.pumpAndSettle();
      final prompt = scenario == '全部失败' || scenario == '取消后重试';
      expect(service.coverRelayPrompted, prompt);
      expect(find.text('封面图床连不上'), prompt ? findsOneWidget : findsNothing);
      if (!prompt) return;
      await tester.tap(find.text('开启中继'));
      await tester.pumpAndSettle();
      expect(find.text('开启封面大陆中继？'), findsOneWidget);
      expect(service.settings.allowCoverRelay, isFalse);
      expect(providers.every((p) => p.fallbackUrls.isEmpty), isTrue);
      final cancel = scenario == '取消后重试';
      await tester.tap(find.text(cancel ? '取消' : '开启'));
      await tester.pumpAndSettle();
      expect(service.settings.allowCoverRelay, !cancel);
      if (cancel) {
        expect(providers.every((p) => p.fallbackUrls.isEmpty), isTrue);
      } else {
        expect(Uri.parse(providers.last.fallbackUrls.single).host, 'wsrv.nl');
      }
      expect(find.text('封面图床连不上'), findsNothing);
    });
  }
}
