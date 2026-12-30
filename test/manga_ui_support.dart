import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:superxd/domain/display_orientation.dart';
import 'package:superxd/domain/manga_library_models.dart';
import 'package:superxd/domain/manga_workspace_port.dart';
import 'package:superxd/gateway/manga/manga_gateway_workspace.dart';
import 'package:superxd/local/manga_remote_vault.dart';
import 'package:superxd/toolbox/manga/manga_service.dart';
import 'package:superxd/toolbox/toolbox_models.dart';
import 'package:superxd/toolbox/toolbox_runtime.dart';

import 'text_fit_support.dart';
import 'toolbox_test_support.dart';

const mangaLayoutWidths = [320.0, 360.0, 390.0, 411.0, 600.0, 720.0];
const mangaLayoutScales = [1.0, 1.3, 2.0];

Finder mangaActionButton(String label) => find.ancestor(
  of: find.text(label), matching: find.bySubtype<ButtonStyleButton>(),
);

// 让单章失败可重复地落在批次边界，核对详情与更新页只重试尚未提交的部分。
mixin MangaBatchWrites implements MangaWorkspacePort {
  final chapterFilterOverrides = <int, int?>{};
  final favoriteTitles = <int, String>{};

  @override
  Future<void> saveMangaChapterFilter(int mangaId, MangaChapterFilter? filter, {Set<String>? excludedScanlators}) async {
    if (excludedScanlators != null) await setExcludedScanlators(mangaId, Set.of(excludedScanlators));
    chapterFilterOverrides[mangaId] = filter == null ? null : MangaChapterFilterCodec.encode(filter);
  }

  @override
  Future<int?> findExactFavoriteByTitle(String title, {required int excludeMangaId}) async =>
      favoriteTitles.entries.where((e) => e.key != excludeMangaId && e.value == title).firstOrNull?.key;

  @override
  Future<void> setChapters(
    Set<int> chapterIds, {
    bool? read,
    bool? bookmark,
    required void Function(Iterable<int>) onApplied,
  }) async {
    for (final id in chapterIds) {
      await setChapter(id, read: read, bookmark: bookmark);
      onApplied([id]);
    }
  }
}

Future<MangaTestRuntime> openMangaTestRuntime(WidgetTester tester, {DisplayOrientationPort? displayOrientation}) async {
  final root = Directory.systemTemp.createTempSync('manga-ui-');
  addTearDown(() => root.delete(recursive: true));
  final workspace = await tester.resolve(openMangaGatewayWorkspace(
    Directory('${root.path}/manga'),
    cacheDirectory: Directory('${root.path}/cache'),
    vault: MemoryMangaRemoteVault(),
    network: null,
  ));
  return MangaTestRuntime(
    MangaService(workspace: workspace, publisher: FakePublisher()),
    displayOrientation: displayOrientation,
  );
}

class MangaTestRuntime extends ToolboxRuntime {
  MangaTestRuntime(this.manga, {super.displayOrientation, super.network}) : super(catalog: (_) => const []);

  final MangaService manga;

  @override
  Future<void> initialize() async {}

  @override
  Future<T> service<T extends ToolboxService>(String id) async {
    expect(id, MangaService.serviceId);
    return manga as T;
  }
}

// 文件和原生任务走真实时钟，组件动画和工作区的后续微任务走测试时钟。
extension MangaWidgetTest on WidgetTester {
  void checkMangaLayout(String reason) {
    final issues = scanTexts(this).where((issue) =>
        issue.kind.startsWith('clip-') || issue.kind == 'parent-clip' || issue.kind == 'truncate');
    expect(issues, isEmpty, reason: reason);
    expect(takeException(), isNull, reason: reason);
  }

  // 传入实际控件。滚动列表允许屏边部分露出，滚到目标后须能完整容纳它的触区。
  Future<Rect> checkMangaTarget(Finder target) async {
    expect(target, findsOneWidget);
    await Scrollable.ensureVisible(element(target), alignment: .5);
    await pumpAndSettle();
    final rect = getRect(target);
    final reason = '$target $rect';
    final control = widget(target);
    if (control is ButtonStyleButton) expect(control.enabled, isTrue, reason: reason);
    if (control is InkWell) expect(control.onTap, isNotNull, reason: reason);
    expect(rect.shortestSide, greaterThanOrEqualTo(kMinInteractiveDimension - 1e-6), reason: reason);
    var visible = Offset.zero & (view.physicalSize / view.devicePixelRatio);
    for (var node = renderObject(target).parent; node != null; node = node.parent) {
      if (node is RenderBox && (node is RenderAbstractViewport || node is RenderClipRect ||
          node is RenderClipRRect || node is RenderClipRSuperellipse || node is RenderClipPath)) {
        visible = visible.intersect(MatrixUtils.transformRect(node.getTransformTo(null), Offset.zero & node.size));
      }
    }
    expect(visible.inflate(.5).contains(rect.topLeft) && visible.inflate(.5).contains(rect.bottomRight),
        isTrue, reason: '$reason 超出可见范围 $visible');
    expect(target.hitTestable(), findsOneWidget, reason: reason);
    return rect;
  }

  Future<void> until(bool Function() ready, String reason) async {
    for (var i = 0; !ready() && i < 750; i++) {
      await runAsync(() => Future<void>.delayed(const Duration(milliseconds: 4)));
      await pump(const Duration(milliseconds: 24));
    }
    expect(ready(), isTrue, reason: reason);
  }

  Future<T> resolve<T>(Future<T> operation) async {
    late T result;
    var done = false;
    (Object, StackTrace)? failure;
    unawaited(
      operation.then<void>(
        (value) {
          result = value;
          done = true;
        },
        onError: (Object error, StackTrace stack) {
          done = true;
          failure = (error, stack);
        },
      ),
    );
    await until(() => done, '等待工作区完成');
    if (failure case (final error, final stack)) Error.throwWithStackTrace(error, stack);
    return result;
  }

  Future<void> see(Finder target) async {
    await until(() => target.evaluate().length == 1, '等待 $target');
    await pump();
    await pump(const Duration(milliseconds: 500));
    await pump();
    expect(target, findsOneWidget);
  }

  Future<void> tapWhenReady(Finder target) async {
    await see(target);
    if (target.hitTestable().evaluate().isEmpty) {
      await ensureVisible(target);
      await pump();
    }
    await tap(target);
    await pump();
  }
}
