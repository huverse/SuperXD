import 'dart:async';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pretty_qr_code/pretty_qr_code.dart';

import 'package:superxd/theme/campus_glass_controls.dart';
import 'package:superxd/theme/campus_loading.dart';
import 'package:superxd/theme/campus_theme.dart';
import 'package:superxd/theme/dot_separated_text.dart';
import 'package:superxd/toolbox/chaoxing/chaoxing_controller.dart';
import 'package:superxd/toolbox/chaoxing/chaoxing_delegate_controller.dart';
import 'package:superxd/toolbox/chaoxing/chaoxing_face_controller.dart';
import 'package:superxd/toolbox/chaoxing/chaoxing_face_sheet.dart';
import 'package:superxd/toolbox/chaoxing/chaoxing_models.dart';
import 'package:superxd/toolbox/chaoxing/chaoxing_share_page.dart';
import 'package:superxd/toolbox/chaoxing/chaoxing_store.dart';

typedef _Ticket = ({String ticket, String pickupId, String? revokeToken});

class _Tickets extends Fake implements ChaoxingDelegateController {
  final submitted = <List<String>>[];
  final revoked = <String>[];
  final requests = <Completer<_Ticket>>[];
  bool failRevoke = false;

  @override
  Future<_Ticket> createTicket({List<String> faceObjectIds = const []}) {
    submitted.add(faceObjectIds);
    final request = Completer<_Ticket>();
    requests.add(request);
    return request.future;
  }

  void succeed(String id) => requests.last.complete((ticket: 'sample-$id', pickupId: id, revokeToken: 'token-$id'));

  @override
  Future<void> revokeTicket({required String pickupId, required String? revokeToken}) async {
    revoked.add('$pickupId/$revokeToken');
    if (failRevoke) throw StateError('模拟作废失败');
  }
}

class _Faces extends Fake implements ChaoxingFaceController {
  final previews = <Completer<Uint8List>>[];
  List<ChaoxingFaceImage> images = const [ChaoxingFaceImage(objectId: 'photo', useCount: 0, failedBefore: false)];

  @override
  Future<List<ChaoxingFaceImage>> faceImages(ChaoxingAccountRecord record) async => images;

  @override
  Future<Uint8List> faceImageBytes(String objectId) {
    final preview = Completer<Uint8List>();
    previews.add(preview);
    return preview.future;
  }
}

class _Owner extends Fake implements ChaoxingController {
  @override
  final _Tickets delegate = _Tickets();
  @override
  final _Faces faces = _Faces();
  @override
  final ChaoxingAccountRecord current = ChaoxingAccountRecord(
    phoneNumber: 'account',
    uid: 1,
    puid: 1,
    fid: 1,
    name: '账号甲',
    schoolName: '',
    deviceCode: '',
    isOtherUser: false,
    createdAt: DateTime.utc(2026),
  );
}

Future<_Tickets> _show(WidgetTester tester) async {
  await tester.binding.setSurfaceSize(const Size(390, 900));
  addTearDown(() => tester.binding.setSurfaceSize(null));
  final owner = _Owner();
  await tester.pumpWidget(MaterialApp(theme: campusTheme(), home: const Scaffold()));
  unawaited(showChaoxingTicketPage(tester.element(find.byType(Scaffold)), controller: owner));
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 600));
  await tester.pump();
  return owner.delegate;
}

void main() {
  final qr = find.byWidgetPredicate((widget) => widget is Semantics && widget.properties.label == '我的代签二维码');
  final qrView = find.byType(PrettyQrView, skipOffstage: false);
  final countdown = find.byWidgetPredicate((widget) => widget is DotSeparatedText && widget.text.contains('后失效'));
  final face = find.byType(CampusGlassChip);
  const failure = ChaoxingFailure(ChaoxingFailureCode.server, '模拟投递失败');

  for (final remove in [true, false]) {
    testWidgets('出示页${remove ? '取消附带照片' : '手动重新生成'}立即撤下并作废含照码，换码失败也不恢复', (tester) async {
      final tickets = await _show(tester);
      tickets.succeed('first');
      await tester.idle();
      await tester.pump();
      await tester.tap(face);
      await tester.pump();
      expect(tickets.submitted.last, ['photo']);
      tickets.succeed('with-photo');
      await tester.idle();
      await tester.pump();
      expect(qr, findsOneWidget);
      expect(qrView, findsOneWidget);
      expect(countdown, findsOneWidget);

      // 远端作废失败也不能恢复到含照码。
      tickets.failRevoke = remove;
      await tester.tap(remove ? face : find.text('重新生成'));
      await tester.pump();
      expect(tickets.submitted, <List<String>>[[], ['photo'], if (remove) [] else ['photo']]);
      expect(tickets.revoked, ['first/token-first', 'with-photo/token-with-photo']);
      expect(qr, findsNothing);
      expect(qrView, findsNothing);
      expect(countdown, findsNothing);
      tickets.requests.last.completeError(failure);
      await tester.idle();
      await tester.pump();
      expect(find.text(failure.message), findsOneWidget);
      expect(qr, findsNothing);
      expect(qrView, findsNothing);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox());
      expect(tickets.revoked, hasLength(2));
    });
  }

  for (final pending in [false, true]) {
    testWidgets('出示页退场中迟到的码立即作废且不展示、不补发（${pending ? '已改选照片' : '首次投递'}）', (tester) async {
      final tickets = await _show(tester);
      final page = tester.element(find.byType(ChaoxingTicketPage));
      final route = ModalRoute.of(page)!;
      if (pending) {
        await tester.tap(face);
        await tester.pump();
        expect(tester.widget<CampusGlassChip>(face).selected, isTrue);
      }
      await tester.binding.handlePopRoute();
      await tester.pump();
      expect(route.animation!.status, AnimationStatus.reverse);
      tickets.succeed('late');
      await tester.idle();
      expect(tickets.revoked, ['late/token-late']);
      await tester.pump(const Duration(milliseconds: 16));
      expect(page.mounted, isTrue);
      expect(qrView, findsNothing);
      expect(qr, findsNothing);
      expect(tickets.submitted, <List<String>>[[]]);
      await tester.pumpAndSettle();
      expect(page.mounted, isFalse);
      expect(tickets.submitted, hasLength(1));
      expect(tickets.revoked, ['late/token-late']);
    });
  }

  testWidgets('左上返回立即撤下二维码，远端作废失败也不恢复或重复作废', (tester) async {
    final tickets = await _show(tester);
    tickets.succeed('shown');
    await tester.idle();
    await tester.pump();
    expect(qrView, findsOneWidget);
    tickets.failRevoke = true;
    await tester.tap(find.byTooltip('返回'));
    expect(tickets.revoked, ['shown/token-shown']);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 16));
    expect(find.byType(ChaoxingTicketPage), findsOneWidget);
    expect(qrView, findsNothing);
    expect(qr, findsNothing);
    expect(countdown, findsNothing);
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    expect(tickets.revoked, ['shown/token-shown']);
  });

  testWidgets('投递中多次切换照片只补投最后的勾选，旧码和离页后晚回的码立即作废', (tester) async {
    final tickets = await _show(tester);
    for (final selected in [true, false, true]) {
      await tester.tap(face);
      await tester.pump();
      expect(tester.widget<CampusGlassChip>(face).selected, selected);
    }
    expect(tickets.submitted, <List<String>>[[]]);
    tickets.succeed('stale');
    await tester.idle();
    await tester.pump();
    expect(tickets.revoked, ['stale/token-stale']);
    expect(tickets.submitted, <List<String>>[[], ['photo']]);
    expect(qr, findsNothing);

    await tester.tap(face);
    await tester.pump();
    tickets.requests.last.completeError(failure);
    await tester.idle();
    await tester.pump();
    expect(find.text(failure.message), findsNothing);
    expect(tickets.submitted, <List<String>>[[], ['photo'], []]);
    tickets.succeed('latest');
    await tester.idle();
    await tester.pump();
    expect(qr, findsOneWidget);

    await tester.tap(face);
    await tester.pumpWidget(const SizedBox());
    tickets.succeed('late');
    await tester.pump();
    expect(tickets.revoked, ['stale/token-stale', 'latest/token-latest', 'late/token-late']);
    expect(tickets.submitted, hasLength(4));
  });

  testWidgets('人脸照片满 15 张时按滚动位置加载预览，滑到底能看到上限提示', (tester) async {
    await tester.binding.setSurfaceSize(const Size(390, 780));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final owner = _Owner();
    owner.faces.images = List.generate(15, (i) => ChaoxingFaceImage(objectId: 'photo-$i', useCount: i, failedBefore: false));
    await tester.pumpWidget(MaterialApp(theme: campusTheme(), home: const Scaffold()));
    final sheet = showChaoxingFaceSheet(
      tester.element(find.byType(Scaffold)),
      controller: owner,
      record: owner.current,
      pickImage: null,
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 500));
    await tester.pump();
    final initial = owner.faces.previews.length;
    expect(initial, inInclusiveRange(1, 8));
    expect(find.byKey(const ValueKey('photo-0')), findsOneWidget);
    expect(find.byKey(const ValueKey('photo-14')), findsNothing);

    final scroll = tester.state<ScrollableState>(find.byType(Scrollable));
    // 第一遍滚到列表尾部，操作区换行后的实际高度要到下一帧才能量出。
    for (var i = 0; i < 2; i++) {
      scroll.position.jumpTo(scroll.position.maxScrollExtent);
      await tester.pump();
    }
    expect(owner.faces.previews.length, greaterThan(initial));
    expect(find.byKey(const ValueKey('photo-14')), findsOneWidget);
    expect(find.text('最多存 15 张，删掉一张再加'), findsOneWidget);
    await tester.tap(find.byTooltip('关闭'));
    await tester.pumpAndSettle();
    await sheet;
  });

  testWidgets('照片预览失败后重试只显示加载，等待期间不能重复提交', (tester) async {
    final owner = _Owner();
    await tester.pumpWidget(MaterialApp(theme: campusTheme(), home: const Scaffold(body: SizedBox())));
    final sheet = showChaoxingFaceSheet(
      tester.element(find.byType(Scaffold)),
      controller: owner,
      record: owner.current,
      pickImage: null,
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 500));
    await tester.pump();
    owner.faces.previews.single.completeError(failure);
    await tester.pumpAndSettle();
    final retry = find.byTooltip('重新加载照片');
    await tester.tap(retry);
    await tester.pump();
    expect(retry, findsNothing);
    expect(find.byType(CampusLoader), findsOneWidget);
    expect(owner.faces.previews, hasLength(2));
    owner.faces.previews.last.completeError(failure);
    await tester.pumpAndSettle();
    expect(retry, findsOneWidget);
    await tester.tap(find.byTooltip('关闭'));
    await tester.pumpAndSettle();
    await sheet;
  });
}
