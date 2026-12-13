import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:superxd/theme/campus_animated_list.dart';
import 'package:superxd/theme/campus_loading.dart';
import 'package:superxd/theme/campus_marquee.dart';
import 'package:superxd/theme/campus_prose.dart';
import 'package:superxd/theme/campus_surface.dart';
import 'package:superxd/theme/campus_theme.dart';
import 'package:superxd/theme/campus_transitions.dart';
import 'package:superxd/theme/scroll_anchor.dart';
import 'package:superxd/theme/scroll_edge_fade.dart';
import 'package:superxd/theme/status_bar_scroll.dart';

void main() {
  // 11-23 用户视频：转场后一闪而过的加载提示像闪烁。先占位不显示，等 campusLoadingDelay 还在加载才淡入；减少动画时到点直接出。
  testWidgets('加载提示先占位不显示，过 0.3 秒还在加载才淡入', (tester) async {
    double opacity() => tester.widget<AnimatedOpacity>(find.ancestor(of: find.text('正在读取'), matching: find.byType(AnimatedOpacity))).opacity;
    await tester.pumpWidget(MaterialApp(theme: campusTheme(), home: const Scaffold(body: CampusLoading(label: '正在读取'))));
    expect(opacity(), 0);
    final size = tester.getSize(find.byType(CampusLoading));
    await tester.pump(campusLoadingDelay - const Duration(milliseconds: 50));
    expect(opacity(), 0);
    await tester.pump(const Duration(milliseconds: 60));
    expect(opacity(), 1, reason: '到点开始淡入（目标不透明）');
    expect(tester.getSize(find.byType(CampusLoading)), size, reason: '等的时候已经占着位置，出来不挤动周围');
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('长说明：编号与正文两列悬挂缩进，段内小标题与小节标题半粗', (tester) async {
    await tester.pumpWidget(MaterialApp(theme: campusTheme(), home: const Scaffold(body: SizedBox(width: 200, child: CampusProse('本机：\n1. 课表、成绩主要存在本机，教务账号只发给学校教务系统。\n登录：账号、密码直接发给学校。\n点「同意」即表示同意。')))));
    // 编号单独一列，正文折行后仍从正文左缘起，不回到编号下面。
    final number = tester.getRect(find.text('1. '));
    final body = tester.getRect(find.text('课表、成绩主要存在本机，教务账号只发给学校教务系统。'));
    expect(body.left, greaterThan(number.right - 1));
    expect(body.height, greaterThan(number.height * 1.5));
    expect(tester.widget<Text>(find.text('本机：')).style!.fontWeight, FontWeight.w600);
    final labelled = tester.widget<Text>(find.byWidgetPredicate((widget) => widget is Text && widget.textSpan?.toPlainText() == '登录：账号、密码直接发给学校。'));
    expect((labelled.textSpan! as TextSpan).children!.first.style!.fontWeight, FontWeight.w600);
    // 普通句子里的冒号（前面带逗号、句号）不当小标题。
    expect(tester.widget<Text>(find.text('点「同意」即表示同意。')).style!.fontWeight, isNot(FontWeight.w600));
  });

  testWidgets('鸿蒙长文分段绘制仍是一个可读段落，保留组合字符、末尾短句和小标题', (tester) async {
    const body = '甲乙丙👩🏽‍💻丁戊己e\u0301换行后的文字也要完整保留。';
    const text = '说明：$body';
    final line = CampusProse.parse(text).single;
    Future<Rect> showLine(bool split) async {
      await tester.pumpWidget(MaterialApp(
        home: Scaffold(body: SizedBox(width: 180, child: CampusProse.buildLine(
          line,
          base: const TextStyle(fontSize: 16),
          strong: const TextStyle(fontSize: 16, fontWeight: FontWeight.w600),
          bottomGap: 10,
          spacerHeight: 10,
          splitForSlide: split,
        ))),
      ));
      expect(find.text(text), findsOneWidget);
      expect(find.bySemanticsLabel(text), findsOneWidget);
      return tester.getRect(find.text(text));
    }

    final original = await showLine(false);
    expect(await showLine(true), original);
    final parts = (tester.widget<Text>(find.text(text)).textSpan! as TextSpan).children!;
    expect(parts.first.style!.fontWeight, FontWeight.w600);
    expect(parts.length, greaterThan(2));
    expect(parts.skip(1).expand((part) => part.toPlainText().characters), body.characters);
    await tester.pumpWidget(const MaterialApp(home: Scaffold(body: CampusProse(text))));
    expect((tester.widget<Text>(find.text(text)).textSpan! as TextSpan).children!, hasLength(2));
  });

  testWidgets('列表增删：第一次不动画，新条目展开，去掉的条目原地收起后才移除', (tester) async {
    Widget list(List<String> items) => MaterialApp(home: Scaffold(body: CampusAnimatedColumn(children: [for (final item in items) SizedBox(key: ValueKey(item), height: 40, child: Text(item))])));
    await tester.pumpWidget(list(['甲', '乙']));
    expect(tester.getSize(find.byType(CampusAnimatedColumn)).height, 80);
    await tester.pumpWidget(list(['甲', '乙', '丙']));
    await tester.pump(const Duration(milliseconds: 100));
    final growing = tester.getSize(find.byType(CampusAnimatedColumn)).height;
    expect(growing, inExclusiveRange(80, 120));
    await tester.pumpAndSettle();
    expect(tester.getSize(find.byType(CampusAnimatedColumn)).height, 120);
    await tester.pumpWidget(list(['甲', '丙']));
    await tester.pump(const Duration(milliseconds: 100));
    // 收起途中「乙」还在原位，排在甲和丙之间。
    expect(find.text('乙'), findsOneWidget);
    expect(tester.getTopLeft(find.text('乙')).dy, lessThan(tester.getTopLeft(find.text('丙')).dy));
    await tester.pumpAndSettle();
    expect(find.text('乙'), findsNothing);
    expect(tester.getSize(find.byType(CampusAnimatedColumn)).height, 80);
  });

  // 11-18 性能审查 P2-4：好友列表按需建，增删过渡照 campus_animated_list.dart 的人工决策保留。
  testWidgets('按需建的列表：只建看得见的几行；第一次不动画，新条目展开，去掉的条目原地收起后才移除；首尾行裁成卡片圆角', (tester) async {
    var built = 0;
    Widget list(List<String> items) => MaterialApp(home: Scaffold(body: SizedBox(height: 400, child: CustomScrollView(slivers: [
      CampusSliverCard(sliver: CampusAnimatedSliverList<String>(
        items: items,
        keyOf: ValueKey.new,
        itemBuilder: (context, item, index, count) {
          built++;
          return CampusCardRow(first: index == 0, last: index == count - 1, child: SizedBox(height: 40, child: Text(item)));
        },
      )),
    ]))));
    final many = [for (var index = 0; index < 500; index++) '第$index'];
    await tester.pumpWidget(list(many));
    expect(built, lessThan(30), reason: '500 行只建看得见的');
    expect(find.text('第0'), findsOneWidget);
    expect(find.text('第499'), findsNothing);
    // 行自己那层圆角裁剪（走解析式 ClipRRect，避免 ClipPath 触发路径剖分）。
    Clip clipOf(String label) => tester.widget<ClipRRect>(find.ancestor(of: find.text(label), matching: find.byType(ClipRRect)).first).clipBehavior;
    expect(clipOf('第0'), Clip.antiAlias);
    expect(clipOf('第1'), Clip.none, reason: '中间的行不裁');
    double top(String label) => tester.getTopLeft(find.text(label)).dy;
    final second = top('第1');
    await tester.pumpWidget(list(['新', ...many]));
    await tester.pump(const Duration(milliseconds: 100));
    expect(top('第1'), inExclusiveRange(second, second + 40), reason: '新条目展开途中，下面的往下让');
    await tester.pumpAndSettle();
    expect(top('第1'), second + 40);
    await tester.pumpWidget(list(many.where((item) => item != '第1').toList()));
    await tester.pump(const Duration(milliseconds: 100));
    expect(find.text('第1'), findsOneWidget, reason: '收起途中还在原位');
    expect(top('第1'), lessThan(top('第2')));
    await tester.pumpAndSettle();
    expect(find.text('第1'), findsNothing);
    expect(top('第2'), second, reason: '「新」也去掉了，第2 补到原来第1 的位置');
  });

  testWidgets('列表过渡不改条目的横向排布：按内容收窄的条目照旧靠左、靠右，展开途中也不被居中', (tester) async {
    Widget item(CrossAxisAlignment alignment, String label) => Column(crossAxisAlignment: alignment, children: [SizedBox(width: 100, height: 20, child: Text(label))]);
    Widget list(List<String> items) => MaterialApp(home: Align(alignment: Alignment.topLeft, child: SizedBox(width: 400, height: 300, child: ListView(children: [
      CampusAppear(animate: false, child: item(CrossAxisAlignment.start, '左')),
      CampusAppear(animate: true, child: item(CrossAxisAlignment.end, '右')),
      CampusAnimatedColumn(children: [for (final label in items) KeyedSubtree(key: ValueKey(label), child: item(CrossAxisAlignment.end, label))]),
    ]))));
    await tester.pumpWidget(list(['甲']));
    await tester.pumpWidget(list(['甲', '乙']));
    await tester.pump(const Duration(milliseconds: 100));
    expect(tester.getTopLeft(find.text('左')).dx, 0);
    expect(tester.getTopRight(find.text('右')).dx, 400);
    expect(tester.getTopRight(find.text('甲')).dx, 400);
    expect(tester.getTopRight(find.text('乙')).dx, 400);
    await tester.pumpAndSettle();
    expect(tester.getTopRight(find.text('右')).dx, 400);
  });

  testWidgets('滚动边缘渐隐：正序列表滚过上缘才渐隐，倒序列表（最新在下）打开时上方已有内容就渐隐', (tester) async {
    double top() => tester.widget<ScrollEdgeFade>(find.byType(ScrollEdgeFade)).top;
    Widget list({required bool reverse}) => MaterialApp(home: Scaffold(body: CampusScrollFade(child: ListView(reverse: reverse, children: [for (var index = 0; index < 40; index++) SizedBox(height: 60, child: Text('第$index行'))]))));
    await tester.pumpWidget(list(reverse: false));
    await tester.pump();
    expect(top(), 0);
    await tester.drag(find.byType(ListView), const Offset(0, -200));
    await tester.pump();
    expect(top(), 24);

    await tester.pumpWidget(const SizedBox());
    await tester.pumpWidget(list(reverse: true));
    await tester.pump();
    expect(top(), 24, reason: '倒序列表停在最新处，上面还有更早的内容');
    // 滚到最早一条（视觉上缘）就不再渐隐。
    await tester.drag(find.byType(ListView), const Offset(0, 4000));
    await tester.pumpAndSettle();
    expect(top(), 0);
  });

  testWidgets('滚动锚定：锚点上方变高变矮时锚点停在原位；放开后或有别的滚动时不再拉回', (tester) async {
    final controller = CampusAnchoredScrollController();
    addTearDown(controller.dispose);
    final anchor = GlobalKey();
    var above = 300.0;
    late StateSetter update;
    await tester.pumpWidget(MaterialApp(home: Scaffold(body: StatefulBuilder(builder: (context, setState) {
      update = setState;
      return ListView(controller: controller, children: [
        SizedBox(height: above),
        SizedBox(key: anchor, height: 60),
        const SizedBox(height: 2000),
      ]);
    }))));
    controller.jumpTo(200);
    await tester.pump();
    final before = tester.getTopLeft(find.byKey(anchor)).dy;
    controller.hold(anchor, const Duration(seconds: 1));
    for (final height in [280.0, 240.0, 330.0]) {
      update(() => above = height);
      await tester.pump();
      expect(tester.getTopLeft(find.byKey(anchor)).dy, closeTo(before, .5));
    }
    // 锚定期间代码发起的滚动照常滚到位，不被拉回。
    controller.animateTo(500, duration: const Duration(milliseconds: 100), curve: Curves.linear);
    await tester.pumpAndSettle();
    expect(controller.offset, 500);
    update(() => above = 200);
    await tester.pump();
    expect(controller.offset, 500, reason: '放开后照常排版，不再按锚点校正');
    await tester.pump(const Duration(seconds: 1));
  });

  // 界面页换字体后马上「滚到字号那一行」（ensureVisible 是直接跳）曾被锚定拽回原处，点到了屏幕外。
  testWidgets('滚动锚定：锚定期间代码直接跳到某处也放开，之后的排版不把位置拽回', (tester) async {
    final controller = CampusAnchoredScrollController();
    addTearDown(controller.dispose);
    final anchor = GlobalKey();
    var above = 300.0;
    late StateSetter update;
    await tester.pumpWidget(MaterialApp(home: Scaffold(body: StatefulBuilder(builder: (context, setState) {
      update = setState;
      return ListView(controller: controller, children: [SizedBox(height: above), SizedBox(key: anchor, height: 60), const SizedBox(height: 2000)]);
    }))));
    controller.jumpTo(200);
    await tester.pump();
    controller.hold(anchor, const Duration(seconds: 1));
    controller.jumpTo(500);
    update(() => above = 280);
    await tester.pump();
    expect(controller.offset, 500);
    await tester.pump(const Duration(seconds: 1));
  });

  testWidgets('滚动锚定：过了最短时长还有晚到的排版变化照样校正，稳下来才放开（慢设备上过渡的最后一帧会晚到）', (tester) async {
    final controller = CampusAnchoredScrollController();
    addTearDown(controller.dispose);
    final anchor = GlobalKey();
    var above = 300.0;
    late StateSetter update;
    await tester.pumpWidget(MaterialApp(home: Scaffold(body: StatefulBuilder(builder: (context, setState) {
      update = setState;
      return ListView(controller: controller, children: [SizedBox(height: above), SizedBox(key: anchor, height: 60), const SizedBox(height: 2000)]);
    }))));
    controller.jumpTo(200);
    await tester.pump();
    final before = tester.getTopLeft(find.byKey(anchor)).dy;
    controller.hold(anchor, const Duration(milliseconds: 300));
    // 最短时长过去时一帧也没排（慢设备），之后才来的大变化照样校正。
    await tester.binding.delayed(const Duration(milliseconds: 400));
    update(() => above = 600);
    await tester.pump();
    expect(tester.getTopLeft(find.byKey(anchor)).dy, closeTo(before, .5));
    // 再排一次、内容尺寸不变（只改宽度，各项高度固定）：稳下来了，放开；之后的变化不再按锚点校正。
    await tester.binding.setSurfaceSize(const Size(700, 600));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await tester.pump();
    final offset = controller.offset;
    update(() => above = 200);
    await tester.pump();
    expect(controller.offset, offset);
    await tester.pump(CampusAnchoredScrollController.settleLimit);
  });

  testWidgets('底部弹层挂根导航器：从嵌套导航器里打开也盖住外层，返回键先关弹层', (tester) async {
    final root = GlobalKey<NavigatorState>();
    await tester.pumpWidget(MaterialApp(navigatorKey: root, theme: campusTheme(), home: Scaffold(body: Navigator(onGenerateRoute: (_) => MaterialPageRoute<void>(builder: (context) => Center(child: TextButton(
      onPressed: () => showCampusSheet<void>(context: context, builder: (_) => const CampusSheetPanel(child: Text('弹层内容'))),
      child: const Text('打开'),
    )))))));
    await tester.tap(find.text('打开'));
    await tester.pumpAndSettle();
    expect(tester.state<NavigatorState>(find.ancestor(of: find.text('弹层内容'), matching: find.byType(Navigator)).first), root.currentState);
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(find.text('弹层内容'), findsNothing);
    expect(find.text('打开'), findsOneWidget);
  });

  // iOS 点状态栏回顶：系统经 flutter/status_bar 发 handleScrollToTop；回到顶的是最近拖过的那个竖向滚动区（倒序列表回到视觉上的顶端）。
  testWidgets('点状态栏把最近拖过的列表滚回顶部，没拖过的不动', (tester) async {
    Future<void> statusBarTap() async {
      await tester.binding.defaultBinaryMessenger.handlePlatformMessage('flutter/status_bar', const JSONMethodCodec().encodeMethodCall(const MethodCall('handleScrollToTop')), (_) {});
      await tester.pumpAndSettle();
    }
    final list = ScrollController(), reversed = ScrollController();
    addTearDown(list.dispose);
    addTearDown(reversed.dispose);
    Widget items(ScrollController controller, {bool reverse = false}) => Expanded(child: ListView(controller: controller, reverse: reverse, children: [for (var index = 0; index < 60; index++) SizedBox(height: 48, child: Text('第$index行'))]));
    await tester.pumpWidget(MaterialApp(home: CampusStatusBarScroll(child: Row(children: [items(list), items(reversed, reverse: true)]))));
    await statusBarTap();
    expect(list.offset, 0);
    await tester.drag(find.byType(ListView).first, const Offset(0, -600));
    await tester.pumpAndSettle();
    expect(list.offset, greaterThan(0));
    await statusBarTap();
    expect(list.offset, 0);
    await tester.drag(find.byType(ListView).last, const Offset(0, 600));
    await tester.pumpAndSettle();
    expect(reversed.offset, greaterThan(0));
    await statusBarTap();
    expect(reversed.offset, reversed.position.maxScrollExtent);
  });

  // iOS 惯例：拖动滚动区收起键盘；安卓照旧（CampusScrollBehavior）。
  testWidgets('iOS 拖动滚动区收起键盘，安卓不收', (tester) async {
    final focus = FocusNode();
    addTearDown(focus.dispose);
    await tester.pumpWidget(MaterialApp(scrollBehavior: const CampusScrollBehavior(), home: Scaffold(body: ListView(children: [
      TextField(focusNode: focus),
      for (var index = 0; index < 40; index++) SizedBox(height: 48, child: Text('第$index行')),
    ]))));
    await tester.showKeyboard(find.byType(TextField));
    expect(focus.hasFocus, isTrue);
    await tester.drag(find.text('第3行'), const Offset(0, -200));
    await tester.pumpAndSettle();
    expect(focus.hasFocus, debugDefaultTargetPlatformOverride == TargetPlatform.android);
  }, variant: const TargetPlatformVariant({TargetPlatform.android, TargetPlatform.iOS}));

  // [人工决策-2026-11-27 13:51:18] 见 lib/theme/campus_marquee.dart：放不下才滚，停 3 秒、滚一遍、首尾接上，最多 3 遍；不能动时显示原来的排法。
  group('跑马灯', () {
    const long = '思想道德与法治（实践课） · 恒毅篮球场003';
    Future<void> show(WidgetTester tester, String text, {double width = 160, bool reduce = false}) => tester.pumpWidget(MaterialApp(
      theme: campusTheme(),
      home: MediaQuery(
        data: MediaQueryData(disableAnimations: reduce),
        child: Scaffold(body: Center(child: SizedBox(width: width, child: CampusMarquee(text, style: const TextStyle(fontSize: 16), child: Text('原来的排法：$text', maxLines: 1))))),
      ),
    ));
    double offset(WidgetTester tester) => tester.widget<SingleChildScrollView>(find.byType(SingleChildScrollView)).controller!.offset;

    testWidgets('放得下照原样显示，不滚、不留计时器', (tester) async {
      await show(tester, '体育', width: 300);
      await tester.pump();
      expect((find.text('原来的排法：体育').evaluate().length, find.byType(SingleChildScrollView).evaluate().length), (1, 0));
      await tester.pump(const Duration(seconds: 10));
      expect(tester.binding.hasScheduledFrame, isFalse);
    });

    testWidgets('放不下：先停 3 秒，匀速往左滚完一遍回到开头再停；滚满 3 遍停在开头、不再出帧', (tester) async {
      await show(tester, long);
      await tester.pump();
      expect((find.text(long).evaluate().length, find.text('原来的排法：$long').evaluate().length), (2, 0), reason: '原文两份首尾接上');
      await tester.pump(const Duration(milliseconds: 2900));
      expect(offset(tester), 0, reason: '先停 3 秒');
      expect(tester.binding.hasScheduledFrame, isFalse, reason: '停着时不出帧');
      await tester.pump(const Duration(milliseconds: 200));
      await tester.pump(const Duration(milliseconds: 500));
      final moved = offset(tester);
      expect(moved, greaterThan(0));
      await tester.pump(const Duration(milliseconds: 500));
      expect(offset(tester), greaterThan(moved), reason: '一直往左滚');
      for (var round = 0; round < 3; round++) {
        await tester.pumpAndSettle();
        expect(offset(tester), 0, reason: '第 ${round + 1} 遍滚完回到开头');
        await tester.pump(const Duration(seconds: 4));
      }
      await tester.pump(const Duration(seconds: 30));
      expect((offset(tester), tester.binding.hasScheduledFrame), (0, false), reason: '3 遍后停在开头');
    });

    testWidgets('减少动画时不滚，显示原来的排法；换了内容从头停 3 秒再滚', (tester) async {
      await show(tester, long, reduce: true);
      await tester.pump(const Duration(seconds: 5));
      expect((find.text('原来的排法：$long').evaluate().length, find.byType(SingleChildScrollView).evaluate().length), (1, 0));
      await show(tester, long);
      await tester.pump();
      await tester.pump(const Duration(seconds: 3));
      await tester.pump(const Duration(milliseconds: 500));
      expect(offset(tester), greaterThan(0));
      await show(tester, '$long（换了一节）');
      await tester.pump();
      expect(offset(tester), 0, reason: '换了内容回到开头');
      await tester.pump(const Duration(milliseconds: 2900));
      expect(offset(tester), 0, reason: '重新停 3 秒');
    });
  });
}
