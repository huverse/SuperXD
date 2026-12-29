import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:superxd/theme/campus_glass_surface.dart';
import 'package:superxd/theme/campus_icons.dart';
import 'package:superxd/theme/campus_loading.dart';
import 'package:superxd/theme/campus_palette.dart';
import 'package:superxd/theme/campus_theme.dart';
import 'package:superxd/toolbox/manga/manga_parts.dart';

import 'form_layout_support.dart';
import 'text_fit_support.dart';

class _Modes extends ChangeNotifier implements MangaShellHost {
  @override
  bool incognito = true;
  @override
  bool downloadedOnly = false;
  Completer<bool>? confirm;
  final changes = <bool>[];
  final opened = <bool>[];

  @override
  Future<bool> setIncognito(bool value) async {
    changes.add(value);
    if (confirm != null && !await confirm!.future) return false;
    incognito = value;
    notifyListeners();
    return true;
  }

  @override
  Future<bool> setDownloadedOnly(bool value) async {
    changes.add(value);
    downloadedOnly = value;
    notifyListeners();
    return true;
  }

  @override
  void openModeSetting({required bool incognito}) => opened.add(incognito);

  @override
  bool setReplacement(Object owner, Widget bar) => throw UnimplementedError();
  @override
  bool ownsReplacement(Object owner) => throw UnimplementedError();
  @override
  void clearReplacement(Object owner) => throw UnimplementedError();
}

const _content = ValueKey('正文');

Widget _app(_Modes host, {double scale = 1, bool reduced = false, CampusPalette? palette}) => MaterialApp(
  theme: campusTheme(palette: palette),
  themeAnimationDuration: Duration.zero,
  builder: (context, child) => MediaQuery(
    data: MediaQuery.of(context).copyWith(textScaler: TextScaler.linear(scale), disableAnimations: reduced),
    child: child!,
  ),
  home: Scaffold(
    body: ListenableBuilder(
      listenable: host,
      builder: (_, _) => MangaModeStrip(host: host, child: const SizedBox.expand(key: _content)),
    ),
  ),
);

Finder _fill(String name) => find.byKey(ValueKey('manga-mode-$name'));
Finder _close(String name) => find.byWidgetPredicate((widget) => widget is IconButton && widget.tooltip == '关闭$name');

double _contrast(Color a, Color b) {
  final x = a.computeLuminance(), y = b.computeLuminance();
  return (math.max(x, y) + .05) / (math.min(x, y) + .05);
}

void main() {
  testWidgets('模式单开和双开在 360dp 的深浅色与 1.0、1.3 倍字号下保留触区和可读对比度', (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(360, 730);
    addTearDown(tester.view.reset);
    await loadCampusFonts(tester);
    final host = _Modes();
    addTearDown(host.dispose);
    for (final palette in [...CampusPalette.values, ...CampusPalette.darkValues]) {
      for (final scale in [1.0, 1.3]) {
        for (final (private, offline) in [(true, false), (false, true), (true, true)]) {
          host.incognito = private;
          host.downloadedOnly = offline;
          await tester.pumpWidget(_app(host, scale: scale, palette: palette));
          await tester.pumpAndSettle();
          final first = _fill(private ? '无痕模式' : '仅限已下载');
          expect(tester.getTopLeft(first), const Offset(16, 8));
          expect(tester.getTopLeft(find.byKey(_content)).dy, 48);
          expect(find.byType(CampusOverlayGlass), findsNothing);
          expect(scanTexts(tester), isEmpty);
          expect(tester.takeException(), isNull);
          if (private && offline) {
            expect(tester.getTopLeft(_fill('仅限已下载')).dx - tester.getTopRight(first).dx, closeTo(8, .01));
          }
          for (final incognito in [if (private) true, if (offline) false]) {
            final name = incognito ? '无痕模式' : '仅限已下载';
            final short = incognito && offline && scale == 1.3;
            final label = find.text(short ? '无痕' : name);
            final text = tester.widget<Text>(label).style!;
            final fill = _fill(name);
            final decor = tester.widget<DecoratedBox>(fill).decoration as ShapeDecoration;
            expect(decor.shape, isA<StadiumBorder>());
            expect(decor.color, incognito ? palette.attention.withValues(alpha: .14) : palette.selectedFill);
            expect(tester.getSize(fill).height, 32);
            expect(tester.getTopRight(fill).dx, lessThanOrEqualTo(344));
            expect(tester.getSize(_close(name)), const Size.square(48));
            final body = find.ancestor(of: label, matching: find.byType(InkWell)).first;
            expect(tester.getSize(body).height, 48);
            expect(tester.getSize(body).width, greaterThanOrEqualTo(48));
            final symbol = find.byIcon(incognito ? CampusIcons.hatGlasses : CampusIcons.download);
            final close = find.descendant(of: _close(name), matching: find.byIcon(CampusIcons.close));
            expect(tester.getTopLeft(symbol).dx - tester.getTopLeft(fill).dx, closeTo(12, .01));
            expect(tester.getTopLeft(label).dx - tester.getTopRight(symbol).dx, closeTo(4, .01));
            expect(tester.getTopLeft(close).dx - tester.getTopRight(label).dx, closeTo(incognito && offline ? 12 : 4, .01));
            expect(tester.getTopRight(fill).dx - tester.getTopRight(close).dx, closeTo(12, .01));
            expect(text.color, palette.onSurface);
            expect(text.fontSize, 14);
            expect(text.fontWeight, FontWeight.w500);
            for (final base in [palette.backgroundTop, palette.backgroundBottom]) {
              final composite = Color.alphaBlend(decor.color!, base);
              expect(_contrast(text.color!, composite), greaterThanOrEqualTo(4.5));
              expect(_contrast(tester.widget<Icon>(symbol).color!, composite), greaterThanOrEqualTo(3));
              expect(_contrast(tester.widget<Icon>(close).color!, composite), greaterThanOrEqualTo(3));
            }
          }
        }
      }
    }
  });

  for (final scale in [1.0, 1.3]) {
    testWidgets('360dp × $scale 双模式文字右缘只定位更多，关闭触区独占 48dp', (tester) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(360, 730);
      addTearDown(tester.view.reset);
      await loadCampusFonts(tester);
      final host = _Modes()..downloadedOnly = true;
      addTearDown(host.dispose);
      await tester.pumpWidget(_app(host, scale: scale));
      await tester.pumpAndSettle();
      for (final incognito in [true, false]) {
        final name = incognito ? '无痕模式' : '仅限已下载';
        final label = find.text(incognito && scale == 1.3 ? '无痕' : name);
        final body = find.ancestor(of: label, matching: find.byType(InkWell)).first;
        final close = _close(name);
        final rect = tester.getRect(close);
        expect(tester.getRect(body).right, lessThanOrEqualTo(rect.left));
        expect(rect.size, const Size.square(48));
        expect(rect.right, lessThanOrEqualTo(360));
        expect(close.hitTestable(at: const Alignment(-.96, 0)), findsOneWidget);
        expect(close.hitTestable(at: const Alignment(.96, 0)), findsOneWidget);
        await tester.tapAt(tester.getRect(label).centerRight - const Offset(2, 0));
        await tester.pump();
        expect(host.opened, incognito ? [true] : [true, false]);
        expect(host.changes, isEmpty);
      }
    });
  }

  testWidgets('关闭无痕需等待窗口确认，失败可重试，确认后收起并可撤销', (tester) async {
    final host = _Modes()..confirm = Completer<bool>();
    addTearDown(host.dispose);
    await tester.pumpWidget(_app(host));
    final content = find.byKey(_content);
    final initial = tester.element(content);
    final close = _close('无痕模式');
    await tester.tap(close);
    await tester.pump();
    await tester.tap(close);
    await tester.pump(const Duration(milliseconds: 300));
    expect(host.changes, [false]);
    expect(find.byType(CampusLoader), findsOneWidget);
    expect(find.text('已关闭无痕模式'), findsNothing);
    expect(tester.getTopLeft(content).dy, 48);
    host.confirm!.complete(false);
    await tester.pumpAndSettle();
    expect(find.byType(CampusLoader), findsNothing);
    expect(find.text('已关闭无痕模式'), findsNothing);
    expect(close, findsOneWidget);
    host.confirm = Completer<bool>();
    await tester.tap(close);
    await tester.pump();
    host.confirm!.complete(true);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));
    expect(tester.getTopLeft(content).dy, allOf(greaterThan(0), lessThan(48)));
    await tester.pumpAndSettle();
    expect(tester.getTopLeft(content).dy, 0);
    expect(close, findsNothing);
    expect(find.text('已关闭无痕模式'), findsOneWidget);
    await tester.tap(find.text('撤销'));
    await tester.pumpAndSettle();
    expect(host.changes, [false, false, true]);
    expect(tester.getTopLeft(content).dy, 48);
    expect(tester.element(content), same(initial));
  });

  testWidgets('胶囊正文只打开对应设置，减少动画时关闭后即时收起', (tester) async {
    final host = _Modes()..downloadedOnly = true;
    addTearDown(host.dispose);
    await tester.pumpWidget(_app(host, reduced: true));
    await tester.tap(find.text('无痕模式'));
    await tester.tap(find.text('仅限已下载'));
    final edge = tester.getRect(_fill('仅限已下载')).centerLeft;
    await tester.tapAt(edge + const Offset(2, 0));
    expect(host.opened, [true, false, false]);
    expect(host.changes, isEmpty);
    final close = tester.getRect(_close('无痕模式'));
    expect(close.right, edge.dx);
    expect(close.width, 48);
    expect(_close('无痕模式').hitTestable(at: const Alignment(.96, 0)), findsOneWidget);
    expect(_close('无痕模式').hitTestable(at: const Alignment(-.96, 0)), findsOneWidget);
    await tester.tap(_close('仅限已下载'));
    await tester.pump();
    expect(host.downloadedOnly, isFalse);
    expect(find.text('仅限已下载'), findsNothing);
    expect(find.text('无痕模式'), findsOneWidget);
    await host.setIncognito(false);
    await tester.pump();
    expect(tester.getTopLeft(find.byKey(_content)).dy, 0);
  });

  testWidgets('五栏标题不重复显示无痕，子页保留图标，换行摘要使用提醒色', (tester) async {
    final palette = CampusPalette.values.first;
    for (final root in [true, false]) {
      await tester.pumpWidget(MaterialApp(
        theme: campusTheme(palette: palette),
        home: Builder(builder: (context) => Scaffold(
          appBar: root
              ? mangaAppBar(context, '更多', incognito: true, showIncognitoIcon: false, onBack: () {})
              : mangaAppBar(context, '详情', incognito: true, onBack: () {}),
          body: const MangaSettingRow(
            icon: CampusIcons.lock, label: '同步', subtitle: '本地', summary: '待处理', wrapSummary: true, attention: true,
          ),
        )),
      ));
      expect(find.byIcon(CampusIcons.hatGlasses), root ? findsNothing : findsOneWidget);
      expect(tester.widget<Text>(find.text('待处理')).style!.color, palette.attentionText);
    }
  });
}
