import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:superxd/theme/campus_glass_controls.dart';
import 'package:superxd/theme/campus_glass_surface.dart';
import 'package:superxd/theme/campus_surface.dart';
import 'package:superxd/theme/campus_theme.dart';
import 'package:superxd/theme/campus_tokens.dart';

void main() {
  for (final count in [1, 3]) {
    testWidgets('分组卡 $count 行的高亮贴齐卡片，只有外侧四角裁圆', (tester) async {
      await tester.pumpWidget(MaterialApp(
        theme: campusTheme(),
        home: Scaffold(body: CustomScrollView(slivers: [
          CampusSliverCard(sliver: SliverList.builder(
            itemCount: count,
            itemBuilder: (_, index) => CampusCardRow(
              first: index == 0,
              last: index == count - 1,
              child: ListTile(title: Text('第 $index 行'), onTap: () {}),
            ),
          )),
        ])),
      ));
      final card = find.byType(CampusSliverCard);
      final sliver = tester.renderObject<RenderSliver>(card);
      expect(tester.widget<CampusSliverCard>(card).inset, 0);
      expect(tester.widget<CampusSliverCard>(card).radius, 24);
      var y = 0.0;
      for (var index = 0; index < count; index++) {
        final row = find.byType(CampusCardRow).at(index);
        expect(tester.widget<CampusCardRow>(row).inset, 0);
        final clip = tester.renderObject<RenderClipRRect>(row);
        final ink = find.descendant(of: row, matching: find.byType(InkWell));
        expect(tester.getRect(ink), tester.getRect(row));
        expect(clip.localToGlobal(Offset.zero, ancestor: sliver), Offset(0, y));
        final top = index == 0 ? const Radius.circular(24) : Radius.zero;
        final bottom = index == count - 1 ? const Radius.circular(24) : Radius.zero;
        expect(clip.clipBehavior, index == 0 || index == count - 1 ? Clip.antiAlias : Clip.none);
        expect(clip.clipper!.getClip(clip.size), RRect.fromRectAndCorners(
          Offset.zero & clip.size, topLeft: top, topRight: top, bottomLeft: bottom, bottomRight: bottom,
        ));
        y += clip.size.height;
      }
      expect(y, sliver.geometry!.scrollExtent);
    });
  }

  testWidgets('分组内列表与开关共用外缘，独立行和弹层选项各自裁圆', (tester) async {
    await tester.pumpWidget(MaterialApp(
      theme: campusTheme(),
      home: Scaffold(body: Column(children: [
        CampusSurface(padding: EdgeInsets.zero, child: Column(children: [
          ListTile(title: const Text('首行'), onTap: () {}),
          CampusSwitchTile(title: const Text('末行'), value: false, onChanged: (_) {}),
        ])),
        CampusSurface(child: ListTile(title: const Text('独立行'), onTap: () {})),
        const ListTileTheme(
          data: ListTileThemeData(shape: Border()),
          child: CampusOverlayGlass(radius: 24, solid: true, child: CheckboxListTile(
            title: Text('弹层选项'), value: true, onChanged: null,
          )),
        ),
      ])),
    ));
    Finder ink(String label) => find.ancestor(of: find.text(label), matching: find.byType(InkWell));
    final group = find.byType(CampusSurface).first;
    final material = find.descendant(of: group, matching: find.byType(Material)).first;
    expect(tester.widget<Material>(material).clipBehavior, Clip.antiAlias);
    expect(tester.getTopLeft(ink('首行')), tester.getTopLeft(group));
    expect(tester.getBottomRight(ink('末行')), tester.getBottomRight(group));
    for (final label in ['首行', '末行']) {
      expect(tester.getSize(ink(label)).height, greaterThanOrEqualTo(56));
      expect(tester.widget<InkWell>(ink(label)).customBorder, const Border());
    }
    for (final label in ['独立行', '弹层选项']) {
      final shape = tester.widget<InkWell>(ink(label)).customBorder! as RoundedRectangleBorder;
      expect(shape.borderRadius, BorderRadius.circular(CampusGap.medium));
    }
  });
}
