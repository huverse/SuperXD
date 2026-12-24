import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as path;

import 'package:superxd/domain/campus_clock.dart';
import 'package:superxd/domain/campus_log.dart';
import 'package:superxd/theme/campus_glass_controls.dart';
import 'package:superxd/theme/campus_loading.dart';
import 'package:superxd/theme/campus_palette.dart';
import 'package:superxd/theme/campus_surface.dart';
import 'package:superxd/theme/campus_theme.dart';
import 'package:superxd/theme/campus_transitions.dart';
import 'package:superxd/toolbox/chaoxing/chaoxing_accounts.dart';
import 'package:superxd/toolbox/chaoxing/chaoxing_activity_card.dart';
import 'package:superxd/toolbox/chaoxing/chaoxing_captcha_dialog.dart';
import 'package:superxd/toolbox/chaoxing/chaoxing_code_cells.dart';
import 'package:superxd/toolbox/chaoxing/chaoxing_controller.dart';
import 'package:superxd/toolbox/chaoxing/chaoxing_face_controller.dart';
import 'package:superxd/toolbox/chaoxing/chaoxing_face_sheet.dart';
import 'package:superxd/toolbox/chaoxing/chaoxing_gesture_field.dart';
import 'package:superxd/toolbox/chaoxing/chaoxing_course_page.dart';
import 'package:superxd/toolbox/chaoxing/chaoxing_http.dart';
import 'package:superxd/toolbox/chaoxing/chaoxing_credential_pack.dart';
import 'package:superxd/toolbox/chaoxing/chaoxing_group_page.dart';
import 'package:superxd/toolbox/chaoxing/chaoxing_history_page.dart';
import 'package:superxd/toolbox/chaoxing/chaoxing_crypto.dart';
import 'package:superxd/toolbox/chaoxing/chaoxing_location.dart';
import 'package:superxd/toolbox/chaoxing/chaoxing_models.dart';
import 'package:superxd/toolbox/chaoxing/chaoxing_pack_client.dart';
import 'package:superxd/toolbox/chaoxing/chaoxing_page.dart';
import 'package:superxd/toolbox/chaoxing/chaoxing_service.dart';
import 'package:superxd/toolbox/chaoxing/chaoxing_store.dart';
import 'package:superxd/toolbox/chaoxing/chaoxing_vault.dart';
import 'package:superxd/toolbox/toolbox_page.dart';
import 'package:superxd/toolbox/toolbox_catalog.dart';
import 'package:superxd/toolbox/toolbox_runtime.dart';

import 'chaoxing_fake_hub.dart';
import 'chaoxing_fake_server.dart';
import 'toolbox_test_support.dart';

class _PhotoAccount extends Fake implements ChaoxingAccountRecord {}

class _PhotoPicker extends Fake implements ChaoxingController {
  @override
  final _PhotoPreviews faces = _PhotoPreviews();
}

class _PhotoPreviews extends Fake implements ChaoxingFaceController {
  final requests = <Completer<Uint8List>>[];

  @override
  Future<List<ChaoxingFaceImage>> faceImages(ChaoxingAccountRecord record) async =>
      const [ChaoxingFaceImage(objectId: 'photo', useCount: 0, failedBefore: false)];

  @override
  Future<Uint8List> faceImageBytes(String objectId) {
    final request = Completer<Uint8List>();
    requests.add(request);
    return request.future;
  }
}

Future<void> waitUntil(WidgetTester tester, bool Function() done) async {
  for (var attempt = 0; attempt < 200 && !done(); attempt++) {
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 10)),
    );
    await tester.pump(const Duration(milliseconds: 16));
  }
  if (!done()) {
    campusLog('[ChaoxingTest] visible=${find.byType(Text).evaluate().map((element) => (element.widget as Text).data).join(' | ')}');
  }
  expect(done(), isTrue);
}

// 默认测试画布是 800x600 的横向尺寸，竖排弹层会被挤出屏幕，这里按手机比例跑。
void usePhoneScreen(WidgetTester tester) {
  tester.view.physicalSize = const Size(1080, 2400);
  tester.view.devicePixelRatio = 3;
  addTearDown(tester.view.reset);
}

Future<void> login(WidgetTester tester) async {
  await waitUntil(tester, () => find.text('学习通手机号').evaluate().isNotEmpty);
  await tester.enterText(find.byType(TextField).at(0), '13800138000');
  await tester.enterText(find.byType(TextField).at(1), 'myPassword123');
  await tester.pump();
  await tester.tap(find.widgetWithText(FilledButton, '登录'));
  await waitUntil(tester, () => find.text('同意并登录').evaluate().isNotEmpty);
  await tester.tap(find.text('同意并登录'));
  await tester.pump();
  await waitUntil(tester, () => find.widgetWithText(FilledButton, '去签到').evaluate().isNotEmpty);
  // 登录后有一轮后台刷新用户信息（跨几个库与网络回合），给它走完，免得测试结束时还挂着计时器。
  for (var attempt = 0; attempt < 20; attempt++) {
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 10)));
    await tester.pump(const Duration(milliseconds: 16));
  }
}

// 签到弹层里有循环加载动画，pumpAndSettle 等不到静止；入场动画走完再点，否则按钮还在屏幕外。
Future<void> openSignSheet(WidgetTester tester, {String button = '去签到'}) async {
  await tester.tap(find.widgetWithText(FilledButton, button));
  await tester.pump();
  // 详情到位主按钮才出现；入场动画走完再点，否则按钮还在屏幕外。
  await waitUntil(tester, () => find.widgetWithText(FilledButton, '签到').evaluate().isNotEmpty);
  await tester.pump(const Duration(milliseconds: 400));
}

// 二维码签到的弹层没有「签到」主按钮，等「扫码签到」出现、入场动画走完再点。
Future<void> startQrSign(WidgetTester tester) async {
  await tester.tap(find.widgetWithText(FilledButton, '去签到'));
  await tester.pump();
  await waitUntil(tester, () => find.widgetWithText(FilledButton, '扫码签到').evaluate().isNotEmpty);
  await tester.pump(const Duration(milliseconds: 400));
  await tester.ensureVisible(find.widgetWithText(FilledButton, '扫码签到'));
  await tester.pump();
  await tester.tap(find.widgetWithText(FilledButton, '扫码签到'));
  await tester.pump();
}

// 签到码是格子输入：先点格子聚焦（真正的输入框藏在格子底下），输满自动校验并提交；
// 详情里没给位数时退回普通输入框，直接往里输。
Future<void> enterCode(WidgetTester tester, String code) async {
  if (find.byType(ChaoxingCodeCells).evaluate().isNotEmpty) {
    await tester.tap(find.byType(ChaoxingCodeCells));
    await tester.pump();
    await tester.enterText(find.descendant(of: find.byType(ChaoxingCodeCells), matching: find.byType(EditableText)), code);
  } else {
    await tester.enterText(find.widgetWithText(TextField, '签到码'), code);
  }
  await tester.pump();
}

Future<void> tapSign(WidgetTester tester) async {
  // 弹层入场还没滑完时量到的坐标在屏幕外，先让动画走完。
  await tester.pump(const Duration(milliseconds: 400));
  final button = find.widgetWithText(FilledButton, '签到');
  await tester.ensureVisible(button);
  await tester.pump();
  await tester.tap(button);
  await tester.pump();
}

// 首页底部的入口按钮在列表最下面，先滚到可见再点。
Future<void> tapEntry(WidgetTester tester, String label) async {
  final entry = find.widgetWithText(OutlinedButton, label);
  // 入口在 busy（登录后的收尾还没完）时是禁用的，直接点会静默落空，先等它可点。
  await waitUntil(tester, () => tester.widget<OutlinedButton>(entry).enabled);
  await tester.ensureVisible(entry);
  await tester.pump();
  await tester.tap(entry);
  await tester.pump();
}

Future<void> openGroups(WidgetTester tester) => tapEntry(tester, '群聊签到');

// 群聊页先列群：等这一项出来、推入转场走完，再点进去看它的签到。
Future<void> openChat(WidgetTester tester, String name) async {
  final row = find.descendant(of: find.byType(ChaoxingGroupPage), matching: find.text(name));
  await waitUntil(tester, () => row.evaluate().isNotEmpty);
  await tester.pump(const Duration(milliseconds: 400));
  await tester.tap(row);
  await tester.pump();
}

// 造一条环信漫游消息：Meta.field6 里是 MessageBody，它的 ext 里 key=attachment 的那项是签到附件。
List<int> _imVarint(int value) {
  final bytes = <int>[];
  var remaining = value;
  while (remaining > 0x7f) {
    bytes.add((remaining & 0x7f) | 0x80);
    remaining >>= 7;
  }
  bytes.add(remaining);
  return bytes;
}

List<int> _imBytesField(int field, List<int> bytes) => [..._imVarint((field << 3) | 2), ..._imVarint(bytes.length), ...bytes];

List<int> _imAttachmentMessage({
  required int activeId,
  required int atype,
  required String atypeName,
  required String title,
}) {
  final attachment = jsonEncode({
    'attachmentType': 15,
    'att_chat_course': {
      'aid': activeId,
      'atype': atype,
      'atypeName': atypeName,
      'title': title,
      'courseInfo': {'classid': 88, 'courseid': 9001, 'coursename': '高等数学'},
    },
  });
  return _imBytesField(6, _imBytesField(5, [..._imBytesField(1, utf8.encode('attachment')), ..._imBytesField(6, utf8.encode(attachment))]));
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late ToolboxFixture fixture;
  late FakeChaoxing fake;
  late ChaoxingStore store;
  late ToolboxRuntime runtime;


  ToolboxRuntime buildRuntime({
    ToolboxQrScan? scanQrCode,
    ToolboxQrWatch? watchQrCode,
    ChaoxingPackHub? hub,
    ToolboxImagePick? pickImage,
    ToolboxImagesPick? pickImages,
  }) => ToolboxRuntime.testing(
    catalog: toolboxCatalog,
    store: fixture.store,
    downloads: fixture.manager,
    scanQrCode: scanQrCode,
    watchQrCode: watchQrCode,
    pickImage: pickImage,
    pickImages: pickImages,
    services: {
      ChaoxingService.serviceId: ChaoxingService(
        accounts: ChaoxingAccounts(
          store: store,
          vault: MemoryChaoxingVault(),
          transport: (cookies) => ChaoxingHttp(client: fake.client(), cookies: cookies),
        ),
        hub: hub,
      ),
    },
  );

  setUp(() async {
    fixture = ToolboxFixture();
    await fixture.initialize();
    fake = await FakeChaoxing.create();
    fake.courses = [
      {
        'content': {
          'id': 88,
          'course': {
            'data': [
              {'id': 9001, 'name': '高等数学', 'teacherfactor': '张老师'},
            ],
          },
        },
      },
    ];
    fake.activities = [
      {'id': 501, 'type': 2, 'otherId': '5', 'nameOne': '签到', 'nameFour': '高等数学', 'startTime': 1760000000000, 'status': 1, 'userStatus': 0, 'ext': {'a': 1}},
    ];
    fake.activeInfo = {'numberCount': 4, 'signOutPublishTimeStamp': 4999};
    fake.preSignHtml = '<script>signstatus = 0;</script>';
    store = await ChaoxingStore.open(path.join(fixture.directory.path, 'chaoxing.db'));
    runtime = buildRuntime();
  });


  tearDown(() async {
    await store.close();
    await fixture.close();
  });

  // 没有地图时（测试里就是）位置签到默认预填上次签到用的位置；不关心坐标的签到用例先记一个，免得经纬度框空着签不出去。
  Future<void> rememberLocation(WidgetTester tester) => tester.runAsync(
    () => store.putSignedLocation(1, const ChaoxingLocation(latitude: 36.6, longitude: 117.0, address: '教学楼', system: ChaoxingCoordinateSystem.bd09)),
  );

  testWidgets('百宝箱里能看到学习通签到入口', (tester) async {
    await tester.pumpWidget(
      MaterialApp(theme: campusTheme(), home: ToolboxPage(runtime: runtime)),
    );
    await tester.pumpAndSettle();
    expect(find.text('学习通签到'), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('选人脸照片重试中再点原位不误选，照片操作菜单仍可打开', (tester) async {
    usePhoneScreen(tester);
    final picker = _PhotoPicker();
    await tester.pumpWidget(MaterialApp(theme: campusTheme(), home: const Scaffold()));
    final sheet = showChaoxingFaceSheet(
      tester.element(find.byType(Scaffold)),
      controller: picker,
      record: _PhotoAccount(),
      pickImage: null,
      pick: true,
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 500));
    await tester.pump();
    final menu = find.byTooltip('照片操作');
    final card = find.ancestor(of: menu, matching: find.byType(CampusSurface));
    expect(tester.widget<CampusSurface>(card).onTap, isNull);
    picker.faces.requests.single.completeError(StateError('模拟预览失败'));
    await tester.pumpAndSettle();
    final retry = find.byTooltip('重新加载照片');
    final position = tester.getCenter(retry);
    await tester.tapAt(position);
    await tester.pump();
    expect(retry, findsNothing);
    expect(tester.widget<CampusSurface>(card).onTap, isNull);
    await tester.tapAt(position);
    await tester.pump();
    expect(ModalRoute.of(tester.element(card))!.isCurrent, isTrue);
    expect(picker.faces.requests, hasLength(2));
    await tester.tap(menu);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 500));
    expect(find.text('保存到本机'), findsOneWidget);
    await tester.binding.handlePopRoute();
    picker.faces.requests.last.complete(Uint8List.fromList(fake.facePhotoBytes));
    await tester.pumpAndSettle();
    expect(tester.widget<CampusSurface>(card).onTap, isNotNull);
    await tester.tap(find.text('用过 0 次'));
    await tester.pumpAndSettle();
    expect(find.text('选这次用的人脸照片'), findsNothing);
    expect(await sheet, 'photo');
  });

  testWidgets('未登录时先登录，登录后能完成签到码签到', (tester) async {
    usePhoneScreen(tester);
    await tester.pumpWidget(
      MaterialApp(theme: campusTheme(), home: ChaoxingPage(runtime: runtime)),
    );
    await waitUntil(tester, () => find.text('学习通手机号').evaluate().isNotEmpty);
    expect(find.text('密码'), findsOneWidget);
    await login(tester);
    expect(find.text('高等数学'), findsOneWidget);
    // 首页账号卡的手机号打码（人工决策见 chaoxingMaskedPhone）。
    expect(find.bySemanticsLabel(RegExp(r'138\*\*\*\*8000')), findsOneWidget);
    expect(find.bySemanticsLabel(RegExp('13800138000')), findsNothing);
    expect(find.textContaining('签到码签到'), findsOneWidget);

    await openSignSheet(tester);
    int calls(String path) => fake.calls.where((call) => call.endsWith(path)).length;
    final courseLists = calls('/backclazzdata');
    final activityLists = calls('/activelist');
    await enterCode(tester, '1234');
    await waitUntil(tester, () => find.text('签到成功').evaluate().isNotEmpty);
    expect(fake.signQuery!['signCode'], '1234');
    expect(fake.signQuery!['activeId'], '501');
    expect(fake.signQuery!['uid'], '7007');
    // 签完只重拉这门课的签到，不再整份重拉（整份会连课程列表一起拉）。
    await waitUntil(tester, () => calls('/activelist') > activityLists);
    expect(calls('/backclazzdata'), courseLists);
    await tester.pumpWidget(const SizedBox());
  });

  // 测试环境不加载应用字体，这里守的是顺序与折行关系；真实字体下的宽度在模拟器上量（见 chaoxing_page.dart 的人工决策）。
  testWidgets('账号卡头像位一开始就占好：头像地址晚到或没有时，名字不跳位置', (tester) async {
    usePhoneScreen(tester);
    fake.photo = '';
    await tester.pumpWidget(MaterialApp(theme: campusTheme(), home: ChaoxingPage(runtime: runtime)));
    await login(tester);
    final card = find.byType(CampusSurface).first;
    Finder name() => find.descendant(of: card, matching: find.byType(Text)).first;
    final withoutPhoto = tester.getTopLeft(name()).dx;
    expect(find.descendant(of: card, matching: find.byType(Image)), findsNothing);
    // 换成有头像，重新打开：照片随用户信息刷新晚到，名字位置不变。
    fake.photo = 'http://p.ananas.chaoxing.com/star3/photo.jpg';
    await tester.pumpWidget(const SizedBox());
    await tester.pumpWidget(MaterialApp(theme: campusTheme(), home: ChaoxingPage(runtime: runtime)));
    await waitUntil(tester, () => find.byType(CampusSurface).evaluate().isNotEmpty && find.descendant(of: find.byType(CampusSurface).first, matching: find.byType(Image)).evaluate().isNotEmpty);
    expect(tester.getTopLeft(name()).dx, withoutPhoto);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('首页三个去处：群聊排第二，与往期同一行，按课程在下一行左起', (tester) async {
    usePhoneScreen(tester);
    fake.activities = [
      ...fake.activities,
      for (var index = 0; index < 120; index++)
        {'id': 600 + index, 'type': 2, 'otherId': '2', 'nameOne': '签到', 'nameFour': '高等数学', 'startTime': 1750000000000 + index, 'status': 2, 'userStatus': 0, 'ext': {'a': 1}},
    ];
    await tester.pumpWidget(MaterialApp(theme: campusTheme(), home: ChaoxingPage(runtime: runtime)));
    await login(tester);
    Finder button(Finder label) => find.ancestor(of: label, matching: find.byWidgetPredicate((widget) => widget is OutlinedButton));
    final past = button(find.text('往期签到（120）'));
    final group = button(find.text('群聊签到'));
    final course = button(find.textContaining('按课程查看'));
    await tester.ensureVisible(course);
    await tester.pump();
    expect(tester.getTopLeft(group).dy, tester.getTopLeft(past).dy);
    expect(tester.getTopLeft(group).dx, greaterThan(tester.getTopRight(past).dx));
    expect(tester.getTopLeft(course).dx, tester.getTopLeft(past).dx);
    expect(tester.getTopLeft(course).dy, greaterThan(tester.getBottomLeft(past).dy));
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('签到码不对时不提交，只提示', (tester) async {
    usePhoneScreen(tester);
    fake.checkSignCodeResult = 0;
    await tester.pumpWidget(
      MaterialApp(theme: campusTheme(), home: ChaoxingPage(runtime: runtime)),
    );
    await login(tester);

    await openSignSheet(tester);
    await enterCode(tester, '9999');
    await waitUntil(tester, () => find.text('签到码不对，请重输').evaluate().isNotEmpty);
    expect(fake.signQuery, isNull);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('签到码格子输满自动校验并提交，不用点签到', (tester) async {
    usePhoneScreen(tester);
    await tester.pumpWidget(MaterialApp(theme: campusTheme(), home: ChaoxingPage(runtime: runtime)));
    await login(tester);

    await openSignSheet(tester);
    await enterCode(tester, '1234');
    await waitUntil(tester, () => find.text('签到成功').evaluate().isNotEmpty);
    expect(fake.signQuery!['signCode'], '1234');
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('手势签到画 3×3 图案，画完自动校验提交', (tester) async {
    usePhoneScreen(tester);
    fake.activities = [
      {'id': 501, 'type': 2, 'otherId': '3', 'nameOne': '签到', 'nameFour': '高等数学', 'startTime': 1760000000000, 'status': 1, 'userStatus': 0, 'ext': {'a': 1}},
    ];
    await tester.pumpWidget(MaterialApp(theme: campusTheme(), home: ChaoxingPage(runtime: runtime)));
    await login(tester);

    await openSignSheet(tester);
    final field = find.byType(ChaoxingGestureField);
    await waitUntil(tester, () => field.evaluate().isNotEmpty);
    // 按九宫格的行列表出圆点中心，滑过 1、5、9 三个点。
    final topLeft = tester.getTopLeft(field);
    final width = tester.getSize(field).width;
    Offset dot(int row, int col) => topLeft + Offset((col + 0.5) * width / 3, (row + 0.5) * width / 3);
    final gesture = await tester.startGesture(dot(0, 0));
    // pan 手势要滑过系统触摸阈值才算开始，先在起点附近微移一下，否则起始点会丢。
    await gesture.moveBy(const Offset(20, 20));
    await gesture.moveTo(dot(1, 1));
    await gesture.moveTo(dot(2, 2));
    await gesture.up();
    await tester.pump();
    await waitUntil(tester, () => find.text('签到成功').evaluate().isNotEmpty);
    expect(fake.signQuery!['signCode'], '159');
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('手势获取只填入，确认签到后才提交', (tester) async {
    usePhoneScreen(tester);
    fake.activities.first['otherId'] = '3';
    await tester.pumpWidget(MaterialApp(theme: campusTheme(), home: ChaoxingPage(runtime: runtime)));
    await login(tester);
    await openSignSheet(tester);
    await tester.tap(find.text('获取手势'));
    await waitUntil(tester, () => find.text('已获取手势').evaluate().isNotEmpty);
    expect(fake.signQuery, isNull);
    final submit = find.widgetWithText(FilledButton, '签到');
    await tester.ensureVisible(submit);
    await tester.tap(submit);
    await waitUntil(tester, () => find.text('签到成功').evaluate().isNotEmpty);
    expect(fake.signQuery!['signCode'], '159');
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('首页扫描静态码只扫一次，签到弹层直接提交', (tester) async {
    usePhoneScreen(tester);
    fake.activeInfo = {'otherId': '2', 'clazzid': 88, 'courseId': 9001};
    var scans = 0;
    runtime = buildRuntime(scanQrCode: (context, hint, accept, {then}) async {
      scans++;
      return 'SIGNIN:aid=501&Code=static';
    });
    await tester.pumpWidget(MaterialApp(theme: campusTheme(), home: ChaoxingPage(runtime: runtime)));
    await login(tester);
    await tester.tap(find.byTooltip('扫签到二维码'));
    await waitUntil(tester, () => find.widgetWithText(FilledButton, '签到').evaluate().isNotEmpty);
    final submit = find.widgetWithText(FilledButton, '签到');
    await tester.ensureVisible(submit);
    await tester.pumpAndSettle();
    await tester.tap(submit);
    // 收到提交请求时还可能在重读账号。等查询完成后的成功提示再拆页，避免留下 sqflite 的事务计时器。
    await waitUntil(tester, () => find.text('签到成功').evaluate().isNotEmpty);
    expect(scans, 1);
    expect(fake.signQuery!.containsKey('enc'), isFalse);
    expect(fake.signDetailQueries, isEmpty);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('二维码签到：扫码后带 enc 提交', (tester) async {
    usePhoneScreen(tester);
    fake.activities = [
      {'id': 501, 'type': 2, 'otherId': '2', 'nameOne': '签到', 'nameFour': '高等数学', 'startTime': 1760000000000, 'status': 1, 'userStatus': 0, 'ext': {'a': 1}},
    ];
    runtime = buildRuntime(scanQrCode: (context, hint, accept, {then}) async => 'SIGNIN:id=501&enc=ENCV-1.2.3');
    await tester.pumpWidget(MaterialApp(theme: campusTheme(), home: ChaoxingPage(runtime: runtime)));
    await login(tester);

    await startQrSign(tester);
    await waitUntil(tester, () => find.text('签到成功').evaluate().isNotEmpty);
    expect(fake.signQuery!['enc'], 'ENCV');
    expect(fake.signQuery!['activeId'], '501');
    expect(fake.signQuery!['latitude'], '-1');
    await tester.pumpWidget(const SizedBox());
  });

  group('二维码连续扫码的过期检查只作提示', () {
    // 假取景页：打开就认下 first，之后测试经 push 递新码；所有人签完（until）自己关，status 的每次变化记进 statuses。
    late void Function(String raw) push;
    late List<String?> statuses;
    ToolboxQrWatch watchWith(String first) => (context, {required hint, required accept, required onCode, required until, required status}) async {
      push = onCode;
      status.addListener(() => statuses.add(status.value));
      onCode(first);
      await until;
    };

    setUp(() {
      statuses = [];
      fake.activities = [
        {'id': 501, 'type': 2, 'otherId': '2', 'nameOne': '签到', 'nameFour': '高等数学', 'startTime': 1760000000000, 'status': 1, 'userStatus': 0, 'ext': {'a': 1}},
      ];
    });

    testWidgets('新格式的 c 就是活动号：不查过期，扫到就提交', (tester) async {
      usePhoneScreen(tester);
      // 拿 c 比 signCode 永远对不上：以前每张新码都判过期、一直等新码，签不上。
      fake.signDetail = {'isOver': 0, 'signCode': '7788'};
      runtime = buildRuntime(watchQrCode: watchWith('https://mobilelearn.chaoxing.com/widget/sign/e?id=501&c=501&enc=ENCNEW'));
      await tester.pumpWidget(MaterialApp(theme: campusTheme(), home: ChaoxingPage(runtime: runtime)));
      await login(tester);

      await startQrSign(tester);
      await waitUntil(tester, () => find.text('签到成功').evaluate().isNotEmpty);
      expect(fake.signQuery!['enc'], 'ENCNEW');
      expect(fake.signDetailQueries, isEmpty);
      await tester.pumpWidget(const SizedBox());
    });

    testWidgets('老格式查出过期只在取景页提示，照常提交；提交说过期再等新码', (tester) async {
      usePhoneScreen(tester);
      fake.signDetail = {'isOver': 0, 'signCode': '0000'};
      fake.signResponses.add('签到失败，请重新扫描。');
      runtime = buildRuntime(watchQrCode: watchWith('SIGNIN:aid=501&source=15&Code=7788&enc=ENC1'));
      await tester.pumpWidget(MaterialApp(theme: campusTheme(), home: ChaoxingPage(runtime: runtime)));
      await login(tester);

      await startQrSign(tester);
      await waitUntil(tester, () => fake.signQuery?['enc'] == 'ENC1');
      await waitUntil(tester, () => statuses.contains('二维码过期了，正在等新的码'));
      expect(statuses, contains('这个二维码已过期，请对准老师屏幕上的新码'));
      expect(fake.signDetailQueries.first['msg'], '7788');
      push('SIGNIN:aid=501&source=15&Code=7789&enc=ENC2');
      await waitUntil(tester, () => find.text('签到成功').evaluate().isNotEmpty);
      expect(fake.signQuery!['enc'], 'ENC2');
      await tester.pumpWidget(const SizedBox());
    });

    testWidgets('过期查询出错算不确定，照常提交', (tester) async {
      usePhoneScreen(tester);
      fake.signDetail = null;
      runtime = buildRuntime(watchQrCode: watchWith('SIGNIN:aid=501&source=15&Code=7788&enc=ENC1'));
      await tester.pumpWidget(MaterialApp(theme: campusTheme(), home: ChaoxingPage(runtime: runtime)));
      await login(tester);

      await startQrSign(tester);
      await waitUntil(tester, () => find.text('签到成功').evaluate().isNotEmpty);
      expect(fake.signQuery!['enc'], 'ENC1');
      expect(fake.signDetailQueries, hasLength(1));
      expect(statuses, isNot(contains('这个二维码已过期，请对准老师屏幕上的新码')));
      await tester.pumpWidget(const SizedBox());
    });
  });

  testWidgets('首页扫课堂签到二维码直接打开那场签到（参考项目 1.19.2）', (tester) async {
    usePhoneScreen(tester);
    // 详情没给课程号：按班级到课程列表里找，课程名一起补上。
    fake.activeInfos = {
      777: {'otherId': '5', 'nameOne': '扫码打开的签到', 'clazzid': 88, 'courseId': 0, 'numberCount': 4, 'signOutPublishTimeStamp': 4999},
    };
    runtime = buildRuntime(scanQrCode: (context, hint, accept, {then}) async => 'SIGNIN:aid=777&source=15&Code=777&enc=ENC777');
    await tester.pumpWidget(MaterialApp(theme: campusTheme(), home: ChaoxingPage(runtime: runtime)));
    await login(tester);

    await tester.tap(find.byTooltip('扫签到二维码'));
    await tester.pump();
    await waitUntil(tester, () => find.text('扫码打开的签到\u00A0· ').evaluate().isNotEmpty);
    await tester.pump(const Duration(milliseconds: 400));
    expect(find.text('高等数学'), findsWidgets);
    await enterCode(tester, '1234');
    await waitUntil(tester, () => find.text('签到成功').evaluate().isNotEmpty);
    expect(fake.signQuery!['activeId'], '777');
    expect(fake.signQuery!['signCode'], '1234');
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('otherId 0 在列表里只叫普通签到，老师要拍照时弹层里说明要交照片', (tester) async {
    usePhoneScreen(tester);
    fake.activities = [
      {'id': 501, 'type': 2, 'otherId': '0', 'nameOne': '普通签到', 'nameFour': '高等数学', 'startTime': 1760000000000, 'status': 1, 'userStatus': 0, 'ext': {'a': 1}},
    ];
    fake.activeInfo = {'otherId': '0', 'ifphoto': 1, 'signOutPublishTimeStamp': 4999};
    await tester.pumpWidget(MaterialApp(theme: campusTheme(), home: ChaoxingPage(runtime: runtime)));
    await login(tester);
    // 活动名与类型名相同只显示一个，不再叠成「普通签到 · 拍照签到」（真机反馈看着像两种签到）。
    expect(find.text('普通签到'), findsOneWidget);
    expect(find.textContaining('拍照签到'), findsNothing);

    await openSignSheet(tester, button: '去签到');
    expect(find.text('这场签到要交一张照片'), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('主签到能跳到它发布的签退活动', (tester) async {
    usePhoneScreen(tester);
    fake.activeInfo = {'numberCount': 4, 'signOutId': 503, 'signOutPublishTimeStamp': 1760000000000};
    fake.activeInfos = {
      503: {'otherId': '5', 'nameOne': '签退', 'ifNeedVCode': 0, 'numberCount': 4},
    };
    await tester.pumpWidget(MaterialApp(theme: campusTheme(), home: ChaoxingPage(runtime: runtime)));
    await login(tester);

    await openSignSheet(tester, button: '去签到');
    expect(find.text('这次签到还发布了签退活动'), findsOneWidget);
    await tester.tap(find.widgetWithText(TextButton, '去签退'));
    await waitUntil(tester, () => find.text('签退\u00A0· ').evaluate().isNotEmpty);
    await enterCode(tester, '1234');
    await waitUntil(tester, () => find.text('签到成功').evaluate().isNotEmpty);
    expect(fake.signQuery!['activeId'], '503');
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('要求安全验证时弹滑块，过了自动把签到重发一遍', (tester) async {
    usePhoneScreen(tester);
    fake.activeInfo = {'numberCount': 4, 'ifNeedVCode': 1, 'signOutPublishTimeStamp': 4999};
    fake.signResponses.addAll(['validate_enc-two', 'success']);
    await tester.pumpWidget(MaterialApp(theme: campusTheme(), home: ChaoxingPage(runtime: runtime)));
    await login(tester);

    await openSignSheet(tester, button: '去签到');
    await enterCode(tester, '1234');
    await waitUntil(tester, () => find.text('安全验证').evaluate().isNotEmpty);
    await waitUntil(tester, () => find.byType(Image).evaluate().length >= 2);
    await tester.drag(find.descendant(of: find.byType(ChaoxingCaptchaDialog), matching: find.byType(Image)).first, const Offset(60, 0));
    await tester.pump();
    await waitUntil(tester, () => find.text('签到成功').evaluate().isNotEmpty);
    expect(fake.signQuery!['validate'], 'captcha-validate');
    expect(fake.signQuery!['enc2'], 'enc-two');
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('要求安全验证时先自动识别：认出来就不弹滑块，直接把签到重发一遍', (tester) async {
    usePhoneScreen(tester);
    fake.activeInfo = {'numberCount': 4, 'ifNeedVCode': 1, 'signOutPublishTimeStamp': 4999};
    fake.signResponses.addAll(['validate_enc-two', 'success']);
    final puzzle = syntheticCaptcha(gap: 150, decoy: 30);
    fake
      ..captchaShade = puzzle.shade
      ..captchaCutout = puzzle.cutout;
    await tester.pumpWidget(MaterialApp(theme: campusTheme(), home: ChaoxingPage(runtime: runtime)));
    await login(tester);
    await openSignSheet(tester, button: '去签到');
    await enterCode(tester, '1234');
    await waitUntil(tester, () => find.text('签到成功').evaluate().isNotEmpty);
    expect(find.text('安全验证'), findsNothing);
    expect(fake.captchaResultQuery, contains('textClickArr=%5B%7B%22x%22%3A148%7D%5D'));
    expect(fake.signQuery!['validate'], 'captcha-validate');
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('自动识别没过时照旧弹滑块，手动拖过了再重发签到', (tester) async {
    usePhoneScreen(tester);
    fake.activeInfo = {'numberCount': 4, 'ifNeedVCode': 1, 'signOutPublishTimeStamp': 4999};
    fake.signResponses.addAll(['validate_enc-two', 'success']);
    final puzzle = syntheticCaptcha(gap: 150, decoy: 30);
    fake
      ..captchaShade = puzzle.shade
      ..captchaCutout = puzzle.cutout
      ..captchaRejections = 1;
    await tester.pumpWidget(MaterialApp(theme: campusTheme(), home: ChaoxingPage(runtime: runtime)));
    await login(tester);
    await openSignSheet(tester, button: '去签到');
    await enterCode(tester, '1234');
    await waitUntil(tester, () => find.text('安全验证').evaluate().isNotEmpty);
    await waitUntil(tester, () => find.byType(Image).evaluate().length >= 2);
    await tester.drag(find.descendant(of: find.byType(ChaoxingCaptchaDialog), matching: find.byType(Image)).first, const Offset(60, 0));
    await tester.pump();
    await waitUntil(tester, () => find.text('签到成功').evaluate().isNotEmpty);
    expect(fake.signQuery!['validate'], 'captcha-validate');
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('位置刚出界时收紧偏移自动重试一次', (tester) async {
    await rememberLocation(tester);
    usePhoneScreen(tester);
    fake.activities = [
      {'id': 501, 'type': 2, 'otherId': '4', 'nameOne': '签到', 'nameFour': '高等数学', 'startTime': 1760000000000, 'status': 1, 'userStatus': 0, 'ext': {'a': 1}},
    ];
    fake.activeInfo = {
      'ifopenAddress': 1,
      'locationLatitude': 36.6,
      'locationLongitude': 117.0,
      'locationRange': 300,
      'signOutPublishTimeStamp': 4999,
    };
    fake.signResponses.addAll(['errorLocation_88.8', 'success']);
    await tester.pumpWidget(MaterialApp(theme: campusTheme(), home: ChaoxingPage(runtime: runtime)));
    await login(tester);

    await openSignSheet(tester, button: '去签到');
    // 没有收藏位置时直接是手输，坐标已按签到点预填。
    expect(find.widgetWithText(TextField, '纬度'), findsOneWidget);
    // 经纬度要能输小数点与负号（有的输入法的纯数字键盘没有「.」）。
    for (final label in ['纬度', '经度']) {
      expect(tester.widget<TextField>(find.widgetWithText(TextField, label)).keyboardType, const TextInputType.numberWithOptions(decimal: true, signed: true));
    }
    await tapSign(tester);
    // 位置签到成功后先弹「收藏这次的位置？」（附近无收藏时），点不收藏后再等主页面的成功提示。
    await waitUntil(tester, () => find.text('收藏这次的位置？').evaluate().isNotEmpty);
    await tester.tap(find.text('不收藏'));
    await tester.pump();
    await waitUntil(tester, () => find.text('签到成功').evaluate().isNotEmpty);
    expect(fake.calls.where((call) => call.contains('stuSignajax')).length, 2);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('地图用不了时位置直接摊开经纬度，收藏的位置也还能选', (tester) async {
    usePhoneScreen(tester);
    fake.activities = [
      {'id': 501, 'type': 2, 'otherId': '4', 'nameOne': '签到', 'nameFour': '高等数学', 'startTime': 1760000000000, 'status': 1, 'userStatus': 0, 'ext': {'a': 1}},
    ];
    fake.activeInfo = {
      'ifopenAddress': 1,
      'locationLatitude': 36.6,
      'locationLongitude': 117.0,
      'locationRange': 300,
      'signOutPublishTimeStamp': 4999,
    };
    // 本机库走真实异步（后台 isolate），在 widget 测试的假时钟里必须用 runAsync 包住，否则永远等不回来。
    await tester.runAsync(
      () => store.putLocation(
        '知敬楼402',
        const ChaoxingLocation(latitude: 36.6, longitude: 117.0, address: '知敬楼402', system: ChaoxingCoordinateSystem.gcj02),
      ),
    );
    await tester.pumpWidget(MaterialApp(theme: campusTheme(), home: ChaoxingPage(runtime: runtime)));
    await login(tester);

    await openSignSheet(tester, button: '去签到');
    // 没有地图 key（测试进程里也没有 arm 设备）时经纬度是默认路径，不是藏在「手动输入」后面。
    expect(find.text('这个安装包没有带地图，填经纬度（按高德 GCJ-02）或用收藏的位置'), findsOneWidget);
    expect(find.widgetWithText(TextField, '纬度'), findsOneWidget);
    expect(find.widgetWithText(OutlinedButton, '在地图上选点'), findsNothing);
    expect(find.widgetWithText(OutlinedButton, '用收藏的位置'), findsOneWidget);

    // 换成收藏的位置照样能签。收藏是选择标签，手动输入与管理收藏是带图标的按钮（操作不做成选择标签）。
    await tester.tap(find.widgetWithText(OutlinedButton, '用收藏的位置'));
    await tester.pump();
    expect(find.widgetWithText(OutlinedButton, '手动输入'), findsOneWidget);
    expect(find.widgetWithText(OutlinedButton, '管理收藏'), findsOneWidget);
    expect(find.widgetWithText(CampusGlassChip, '手动输入'), findsNothing);
    await tester.tap(find.widgetWithText(CampusGlassChip, '知敬楼402'));
    await tester.pump();
    await tapSign(tester);
    await waitUntil(tester, () => find.text('签到成功').evaluate().isNotEmpty);
    // 用的就是收藏里的位置（500 米内已有收藏），不会再问要不要收藏。
    expect(find.text('收藏这次的位置？'), findsNothing);
    expect(fake.signQuery!['address'], '知敬楼402');
    await tester.pumpWidget(const SizedBox());
  });

  void useLocationActivity({bool face = false}) {
    fake.activities = [
      {'id': 501, 'type': 2, 'otherId': '4', 'nameOne': '签到', 'nameFour': '高等数学', 'startTime': 1760000000000, 'status': 1, 'userStatus': 0, 'ext': {'a': 1}},
    ];
    fake.activeInfo = {
      if (face) 'openCheckFaceFlag': 1,
      'ifopenAddress': 1,
      'locationLatitude': 36.6,
      'locationLongitude': 117.0,
      'locationRange': 300,
      'signOutPublishTimeStamp': 4999,
    };
  }

  testWidgets('签完问收藏时收藏名当场可改，存下的就是改过的名字', (tester) async {
    await rememberLocation(tester);
    usePhoneScreen(tester);
    useLocationActivity();
    await tester.pumpWidget(MaterialApp(theme: campusTheme(), home: ChaoxingPage(runtime: runtime)));
    await login(tester);

    await openSignSheet(tester);
    await tapSign(tester);
    await waitUntil(tester, () => find.text('收藏这次的位置？').evaluate().isNotEmpty);
    expect(find.text('这附近不再问'), findsOneWidget);
    await tester.enterText(find.widgetWithText(TextField, '收藏名'), '一号楼');
    await tester.tap(find.widgetWithText(FilledButton, '收藏'));
    await tester.pump();
    // 收藏了要有回应：弹层随后就关，并进签到结果那一条提示（单独发会马上被它顶掉）。
    await waitUntil(tester, () => find.text('签到成功，位置已收藏').evaluate().isNotEmpty);
    final saved = await tester.runAsync(() => store.locations()) ?? const <ChaoxingSavedLocation>[];
    expect(saved.map((item) => item.label), ['一号楼']);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('签完问收藏时选「这附近不再问」：不收藏，之后在附近签到不再问', (tester) async {
    await rememberLocation(tester);
    usePhoneScreen(tester);
    useLocationActivity();
    await tester.pumpWidget(MaterialApp(theme: campusTheme(), home: ChaoxingPage(runtime: runtime)));
    await login(tester);
    // 弹层关掉后还有一串收尾：重读账号（本机库）、出提示，最后只重拉这门课（请求一次活动列表）。
    // 等这次请求发出再往下走：库的查询没走完测试就结束，sqflite 的加锁计时器还挂着（CI 偶发）。
    int listCalls() => fake.calls.where((call) => call.contains('/active/student/activelist')).length;
    final loaded = listCalls();

    await openSignSheet(tester);
    await tapSign(tester);
    await waitUntil(tester, () => find.text('收藏这次的位置？').evaluate().isNotEmpty);
    await tester.tap(find.text('这附近不再问'));
    await tester.pump();
    await waitUntil(tester, () => find.text('签到成功').evaluate().isNotEmpty);
    await waitUntil(tester, () => listCalls() == loaded + 1);
    // 签好就关：等弹层退场走完再开下一次，不然「签到」按钮可能还是旧弹层的。
    await waitUntil(tester, () => find.widgetWithText(FilledButton, '签到').evaluate().isEmpty);
    expect(await tester.runAsync(() => store.locations()), isEmpty);
    expect(await tester.runAsync(() => store.quietPlaces()), hasLength(1));

    // 同一个位置再签一次：签好就关，不再问。
    await openSignSheet(tester);
    await tapSign(tester);
    await waitUntil(tester, () => fake.calls.where((call) => call.contains('stuSignajax')).length == 2);
    await waitUntil(tester, () => find.widgetWithText(FilledButton, '签到').evaluate().isEmpty);
    expect(find.text('收藏这次的位置？'), findsNothing);
    await waitUntil(tester, () => listCalls() == loaded + 2);
    await tester.pumpWidget(const SizedBox());
  });

  // 11-09 删掉「签到点附近」（人工决策见 chaoxing_map_page.dart）：老师的签到点只画范围圈，不当默认选点，
  // 也不读签到前检查网页里的坐标（#latitude/#longitude 是学生自己的位置，#locationLatitude 在真实页面上从没见过）。
  testWidgets('老师设了签到点也不拿它当默认：没有地图时经纬度框留空，没有「签到点附近」', (tester) async {
    usePhoneScreen(tester);
    useLocationActivity();
    fake.preSignHtml = '<script>signstatus = 0;</script>'
        '<input type="hidden" id="latitude" value="36.680000">'
        '<input type="hidden" id="longitude" value="117.360000">'
        '<input type="hidden" id="locationLatitude" value="36.600000">'
        '<input type="hidden" id="locationLongitude" value="117.000000">';
    await tester.pumpWidget(MaterialApp(theme: campusTheme(), home: ChaoxingPage(runtime: runtime)));
    await login(tester);

    await openSignSheet(tester);
    expect(find.text('签到点附近'), findsNothing);
    for (final label in ['纬度', '经度']) {
      expect(tester.widget<TextField>(find.widgetWithText(TextField, label)).controller!.text, isEmpty);
    }
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('没有地图时预填上次签到用的位置，提交的就是它', (tester) async {
    usePhoneScreen(tester);
    useLocationActivity();
    const remembered = ChaoxingLocation(latitude: 36.7, longitude: 117.1, address: '图书馆', system: ChaoxingCoordinateSystem.gcj02);
    await tester.runAsync(() => store.putSignedLocation(1, remembered));
    await tester.pumpWidget(MaterialApp(theme: campusTheme(), home: ChaoxingPage(runtime: runtime)));
    await login(tester);

    await openSignSheet(tester);
    String text(String label) => tester.widget<TextField>(find.widgetWithText(TextField, label)).controller!.text;
    expect((text('纬度'), text('经度'), text('位置名称')), ('36.700000', '117.100000', '图书馆'));

    await tapSign(tester);
    await waitUntil(tester, () => find.text('收藏这次的位置？').evaluate().isNotEmpty);
    await tester.tap(find.text('不收藏'));
    await tester.pump();
    await waitUntil(tester, () => find.text('签到成功').evaluate().isNotEmpty);
    // 提交按 BD-09 换算后叠小偏移：离记住的位置不到 10 米，名称照填。
    final submitted = ChaoxingLocation(
      latitude: double.parse(fake.signQuery!['latitude']!),
      longitude: double.parse(fake.signQuery!['longitude']!),
      address: '',
      system: ChaoxingCoordinateSystem.bd09,
    );
    expect(chaoxingDistanceMeters(submitted, remembered), lessThan(10));
    expect(fake.signQuery!['address'], '图书馆');
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('服务端回中文的出界：照常收紧偏移再试一次', (tester) async {
    await rememberLocation(tester);
    usePhoneScreen(tester);
    fake.activities = [
      {'id': 501, 'type': 2, 'otherId': '4', 'nameOne': '签到', 'nameFour': '高等数学', 'startTime': 1760000000000, 'status': 1, 'userStatus': 0, 'ext': {'a': 1}},
    ];
    fake.activeInfo = {'ifopenAddress': 1, 'locationLatitude': 36.6, 'locationLongitude': 117.0, 'locationRange': 300, 'signOutPublishTimeStamp': 4999};
    fake.signResponses.addAll(['不在可签到范围内，距教师指定签到地点312.6米', 'success']);
    await tester.pumpWidget(MaterialApp(theme: campusTheme(), home: ChaoxingPage(runtime: runtime)));
    await login(tester);

    await openSignSheet(tester, button: '去签到');
    await tapSign(tester);
    await waitUntil(tester, () => find.text('收藏这次的位置？').evaluate().isNotEmpty);
    await tester.tap(find.text('不收藏'));
    await tester.pump();
    await waitUntil(tester, () => find.text('签到成功').evaluate().isNotEmpty);
    expect(fake.calls.where((call) => call.contains('stuSignajax')).length, 2);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('开签前现拍的人脸照片签好后才问存不存：答应了才进人脸照片，并算用过一次', (tester) async {
    await rememberLocation(tester);
    usePhoneScreen(tester);
    useLocationActivity(face: true);
    // 学习通里没存人脸照片：开签前直接进拍摄。相机与裁剪页是原生的，取图给一张临时文件，裁剪原样交回。
    fake.profileFaceObjectId = '';
    final shot = File(path.join(fixture.directory.path, 'shot.jpg'))..writeAsBytesSync([1, 2, 3]);
    const cropper = MethodChannel('plugins.hunghd.vn/image_cropper');
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(cropper, (call) async => (call.arguments as Map)['source_path']);
    addTearDown(() => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(cropper, null));
    runtime = buildRuntime(pickImage: ({required source, required maxSide, required quality}) async => (path: shot.path, discard: () async {}));
    await tester.pumpWidget(MaterialApp(theme: campusTheme(), home: ChaoxingPage(runtime: runtime)));
    await login(tester);

    await openSignSheet(tester);
    await tapSign(tester);
    await waitUntil(tester, () => find.text('收藏这次的位置？').evaluate().isNotEmpty);
    await tester.tap(find.text('不收藏'));
    await tester.pump();
    await waitUntil(tester, () => find.text('保存刚拍的人脸照片？').evaluate().isNotEmpty);
    // 签到用的是现拍上传的那张，但问之前还没进人脸照片列表。
    expect(fake.signQuery!['currentFaceId'], 'obj-1');
    expect(await tester.runAsync(() => store.faceImages('13800138000')), isEmpty);
    await tester.tap(find.widgetWithText(FilledButton, '保存'));
    await tester.pump();
    var faces = const <ChaoxingFaceImage>[];
    // 存进列表与记用过一次是先后两步，等两步都落库再看。
    for (var round = 0; round < 200 && !faces.any((face) => face.useCount > 0); round++) {
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 10)));
      await tester.pump();
      faces = await tester.runAsync(() => store.faceImages('13800138000')) ?? const [];
    }
    expect([for (final face in faces) (face.objectId, face.useCount)], [('obj-1', 1)]);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('多人拍照签到能从相册一次选多张，按签到对象的顺序分给还缺照片的人', (tester) async {
    usePhoneScreen(tester);
    fake.activities = [
      {'id': 501, 'type': 2, 'otherId': '0', 'nameOne': '普通签到', 'nameFour': '高等数学', 'startTime': 1760000000000, 'status': 1, 'userStatus': 0, 'ext': {'a': 1}},
    ];
    fake.activeInfo = {'otherId': '0', 'ifphoto': 1, 'signOutPublishTimeStamp': 4999};
    int? requestedLimit;
    var discarded = false;
    // 选择器多给一张（老系统不认张数上限），多出来的不用。
    final picks = [
      for (var index = 0; index < 3; index++) (File(path.join(fixture.directory.path, 'pick-$index.jpg'))..writeAsBytesSync([index + 1])).path,
    ];
    runtime = buildRuntime(
      pickImages: ({required maxSide, required quality, required limit}) async {
        requestedLimit = limit;
        return (paths: picks, discard: () async => discarded = true);
      },
    );
    await fake.addUser('13900139000', 'otherPassword1', name: '同学乙');
    final accounts = (await runtime.service<ChaoxingService>(ChaoxingService.serviceId)).accounts;
    await tester.runAsync(() async {
      await accounts.importOther(
        ChaoxingCredentialPack(phoneNumber: '13900139000', encryptedPassword: await chaoxingEncrypt('otherPassword1'), name: '同学乙', deviceCode: 'device-of-b'),
      );
      await accounts.signIn(phoneNumber: '13800138000', password: 'myPassword123');
    });
    await tester.pumpWidget(MaterialApp(theme: campusTheme(), home: ChaoxingPage(runtime: runtime)));
    await waitUntil(tester, () => find.text('学习通签到的说明更新了').evaluate().isNotEmpty);
    await tester.tap(find.widgetWithText(FilledButton, '同意'));
    await tester.pump();
    await waitUntil(tester, () => find.widgetWithText(FilledButton, '去签到').evaluate().isNotEmpty);
    await openSignSheet(tester);
    // 只勾了本人、只缺一张时不给一次多选。
    expect(find.textContaining('从相册选'), findsNothing);
    await tester.ensureVisible(find.byType(Checkbox).last);
    await tester.pump();
    await tester.tap(find.byType(Checkbox).last);
    await tester.pump();
    final pickMany = find.widgetWithText(OutlinedButton, '从相册选 2 张');
    expect(pickMany, findsOneWidget);
    await tester.tap(pickMany);
    await tester.pump();
    await waitUntil(tester, () => find.widgetWithText(OutlinedButton, '相册照片').evaluate().length == 2);
    expect(requestedLimit, 2);
    expect(discarded, isTrue);
    // 都有照片了，一次多选的按钮收起。
    expect(find.textContaining('从相册选'), findsNothing);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('账号菜单里有出示与扫码导入两个代签入口', (tester) async {
    usePhoneScreen(tester);
    runtime = buildRuntime(hub: ChaoxingPackHub(baseUrl: Uri.parse('http://relay.test'), client: FakePackHub().client()));
    await tester.pumpWidget(
      MaterialApp(
        theme: campusTheme(),
        builder: (context, child) => MediaQuery(data: MediaQuery.of(context).copyWith(disableAnimations: true), child: child!),
        home: ChaoxingPage(runtime: runtime),
      ),
    );
    await login(tester);

    await tester.tap(find.byTooltip('账号操作'));
    await tester.pump();
    await waitUntil(tester, () => find.text('出示我的代签码').evaluate().isNotEmpty);
    expect(find.text('扫别人的代签码'), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('没配中转时不显示代签入口', (tester) async {
    usePhoneScreen(tester);
    await tester.pumpWidget(
      MaterialApp(
        theme: campusTheme(),
        builder: (context, child) => MediaQuery(data: MediaQuery.of(context).copyWith(disableAnimations: true), child: child!),
        home: ChaoxingPage(runtime: runtime),
      ),
    );
    await login(tester);

    await tester.tap(find.byTooltip('账号操作'));
    await tester.pump();
    await waitUntil(tester, () => find.text('登录其他账号').evaluate().isNotEmpty);
    expect(find.text('出示我的代签码'), findsNothing);
    expect(find.text('扫别人的代签码'), findsNothing);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('整页登录输错密码：学习通给的原因写在表单里，按钮回到可点', (tester) async {
    usePhoneScreen(tester);
    await tester.pumpWidget(MaterialApp(theme: campusTheme(), home: ChaoxingPage(runtime: runtime)));
    await waitUntil(tester, () => find.text('学习通手机号').evaluate().isNotEmpty);
    await tester.enterText(find.byType(TextField).at(0), '13800138000');
    await tester.enterText(find.byType(TextField).at(1), 'wrongPassword9');
    await tester.pump();
    await tester.tap(find.widgetWithText(FilledButton, '登录'));
    await waitUntil(tester, () => find.text('同意并登录').evaluate().isNotEmpty);
    await tester.tap(find.text('同意并登录'));
    await tester.pump();
    // 以前原因只写在控制器上，整页表单不显示，输错密码界面上什么都没有。
    await waitUntil(tester, () => find.text('用户名或密码错误').evaluate().isNotEmpty);
    expect(tester.widget<FilledButton>(find.widgetWithText(FilledButton, '登录')).enabled, isTrue);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('登录其他账号：弹层开着等登录结果，失败原因写在弹层里，登录成功才关', (tester) async {
    usePhoneScreen(tester);
    await fake.addUser('13900139000', 'otherPassword1', name: '同学乙');
    await tester.pumpWidget(
      MaterialApp(
        theme: campusTheme(),
        builder: (context, child) => MediaQuery(data: MediaQuery.of(context).copyWith(disableAnimations: true), child: child!),
        home: ChaoxingPage(runtime: runtime),
      ),
    );
    await login(tester);
    await tester.tap(find.byTooltip('账号操作'));
    await tester.pump();
    await waitUntil(tester, () => find.text('登录其他账号').evaluate().isNotEmpty);
    await tester.tap(find.text('登录其他账号'));
    await tester.pump();
    final form = find.byType(ChaoxingLoginForm);
    await waitUntil(tester, () => form.evaluate().isNotEmpty);
    await tester.pump(const Duration(milliseconds: 400));
    final fields = find.descendant(of: form, matching: find.byType(TextField));
    final submit = find.descendant(of: form, matching: find.widgetWithText(FilledButton, '登录'));
    await tester.enterText(fields.at(0), '13900139000');
    await tester.enterText(fields.at(1), 'wrongPassword9');
    await tester.pump();
    await tester.tap(submit);
    await tester.pump();
    // 以前点了登录弹层就关，原因落到首页，旁边的「重试」重拉的是列表。
    await waitUntil(tester, () => find.descendant(of: form, matching: find.text('用户名或密码错误')).evaluate().isNotEmpty);
    await tester.enterText(fields.at(1), 'otherPassword1');
    await tester.pump();
    await tester.tap(submit);
    await tester.pump();
    await waitUntil(tester, () => form.evaluate().isEmpty);
    await waitUntil(tester, () => find.text('同学乙').evaluate().isNotEmpty);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('往期签到与按课程查看：列表还没读到时显示加载，不写「还没有」「暂无课程」', (tester) async {
    usePhoneScreen(tester);
    final controller = ChaoxingController(
      accounts: ChaoxingAccounts(
        store: store,
        vault: MemoryChaoxingVault(),
        transport: (cookies) => ChaoxingHttp(client: fake.client(), cookies: cookies),
      ),
    );
    await tester.runAsync(() async {
      await controller.signIn('13800138000', 'myPassword123');
      await controller.refresh();
      // 换客户端会清空列表重拉；闸门卡住重拉，停在「还没读到」。
      fake.activityListGate = Completer<void>();
      await controller.setProfile(ChaoxingClientProfile.chaoxing);
    });
    final launcher = ChaoxingSignLauncher(controller: controller);
    await tester.pumpWidget(MaterialApp(theme: campusTheme(), home: ChaoxingHistoryPage(launcher: launcher)));
    await tester.pump();
    expect(find.text('正在读取签到活动…'), findsOneWidget);
    expect(find.text('还没有已结束的签到'), findsNothing);
    await tester.pumpWidget(MaterialApp(theme: campusTheme(), home: ChaoxingCoursePage(launcher: launcher)));
    await tester.pump();
    expect(find.text('正在读取课程…'), findsOneWidget);
    expect(find.textContaining('暂无课程'), findsNothing);
    fake.activityListGate!.complete();
    await tester.runAsync(() => controller.refresh());
    await tester.pump();
    expect(find.text('高等数学'), findsOneWidget);
    await tester.pumpWidget(MaterialApp(theme: campusTheme(), home: ChaoxingHistoryPage(launcher: launcher)));
    await tester.pump();
    expect(find.text('还没有已结束的签到'), findsOneWidget);
    await tester.runAsync(() => controller.signOut());
    controller.dispose();
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('扫码导入：确认后把对方账号存进本机', (tester) async {
    usePhoneScreen(tester);
    await fake.addUser('13900139000', 'otherPassword1', name: '同学乙');
    final packs = FakePackHub();
    final hub = ChaoxingPackHub(baseUrl: Uri.parse('http://relay.test'), client: packs.client());
    // 对方出示的代签码：先封包投递，再拼出二维码文本。
    final sealed = await sealChaoxingCredentialPack(
      ChaoxingCredentialPack(
        phoneNumber: '13900139000',
        encryptedPassword: await chaoxingEncrypt('otherPassword1'),
        name: '同学乙',
        deviceCode: 'device-of-b',
      ),
    );
    final pickupId = (await hub.submit(sealed.cipherText)).id;
    final ticket = encodeChaoxingPackTicket(ChaoxingPackTicket(pickupId: pickupId, key: sealed.key));

    final controller = ChaoxingController(
      accounts: ChaoxingAccounts(
        store: store,
        vault: MemoryChaoxingVault(),
        transport: (cookies) => ChaoxingHttp(client: fake.client(), cookies: cookies),
      ),
      hub: hub,
    );
    // 登录要读本机库与网络桩，在假时钟里只能靠 runAsync 驱动。
    await tester.runAsync(() => controller.signIn('13800138000', 'myPassword123'));

    await tester.pumpWidget(MaterialApp(theme: campusTheme(), home: const Scaffold(body: Center(child: Text('宿主')))));
    unawaited(
      importChaoxingTicket(
        tester.element(find.text('宿主')),
        controller: controller,
        scan: (context, hint, accept, {then}) async => ticket,
      ),
    );
    await waitUntil(tester, () => find.text('导入代签账号').evaluate().isNotEmpty);
    await tester.tap(find.text('导入'));
    await tester.pump();
    await waitUntil(tester, () => find.text('已导入 同学乙').evaluate().isNotEmpty);
    expect(controller.accountList.map((item) => item.phoneNumber), contains('13900139000'));
    expect(controller.accountList.where((item) => item.isOtherUser), hasLength(1));
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('要人脸识别的位置签到会带上学习通里的人脸照片与 faceEnc', (tester) async {
    await rememberLocation(tester);
    usePhoneScreen(tester);
    fake.activities = [
      {'id': 501, 'type': 2, 'otherId': '4', 'nameOne': '签到', 'nameFour': '高等数学', 'startTime': 1760000000000, 'status': 1, 'userStatus': 0},
    ];
    fake.activeInfo = {
      'openCheckFaceFlag': 1,
      'ifopenAddress': 1,
      'locationLatitude': 36.6,
      'locationLongitude': 117.0,
      'signOutPublishTimeStamp': 4999,
    };
    await tester.pumpWidget(MaterialApp(theme: campusTheme(), home: ChaoxingPage(runtime: runtime)));
    await login(tester);

    await openSignSheet(tester, button: '去签到');
    expect(find.textContaining('人脸识别'), findsOneWidget);
    await tapSign(tester);
    // 开签前补给：本机没存人脸照片时先问，选重处理学习通存的默认照片（下载→随机裁剪旋转→重新上传换新 id）。
    await waitUntil(tester, () => find.text('重处理默认照片').evaluate().isNotEmpty);
    await tester.tap(find.text('重处理默认照片'));
    await tester.pump();
    // 位置签到成功后先弹「收藏这次的位置？」（附近无收藏时），点不收藏后再等主页面的成功提示。
    await waitUntil(tester, () => find.text('收藏这次的位置？').evaluate().isNotEmpty);
    await tester.tap(find.text('不收藏'));
    await tester.pump();
    await waitUntil(tester, () => find.text('签到成功').evaluate().isNotEmpty);
    // 用的是重处理上传后的新 objectId（fake 的云盘上传固定回 obj-1），不再是学习通里那张的原 objectId。
    expect(fake.signQuery!['currentFaceId'], 'obj-1');
    expect(fake.signQuery!['faceEnc'], 'FACE-ENC');
    expect(fake.signQuery!['ifCFP'], '0');
    expect(fake.faceQuery!['activeId'], '501');
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('人脸照片里「用学习通里存的那张」先重处理再上传，列表里是新照片而不是原图编号', (tester) async {
    usePhoneScreen(tester);
    await tester.pumpWidget(MaterialApp(theme: campusTheme(), home: ChaoxingPage(runtime: runtime)));
    await login(tester);

    await tester.tap(find.byTooltip('账号操作'));
    await tester.pump();
    await waitUntil(tester, () => find.text('人脸照片').evaluate().isNotEmpty);
    await tester.tap(find.text('人脸照片'));
    await tester.pump();
    await waitUntil(tester, () => find.text('用学习通里存的那张').evaluate().isNotEmpty);
    // 弹层入场滑完再点，转场中途量到的坐标还在屏幕外。
    await tester.pump(const Duration(milliseconds: 400));
    await tester.ensureVisible(find.text('用学习通里存的那张'));
    await tester.pump();
    await tester.tap(find.text('用学习通里存的那张'));
    await tester.pump();
    // 下载原图 → 随机裁剪旋转 → 上传到云盘换新编号（fake 的上传固定回 obj-1），与签到弹层的补给同一条路。
    var stored = const <String>[];
    for (var round = 0; round < 250 && stored.isEmpty; round++) {
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 20)));
      await tester.pump();
      stored = [for (final face in await tester.runAsync(() => store.faceImages('13800138000')) ?? const []) face.objectId];
    }
    expect(stored, ['obj-1']);
    expect(stored, isNot(contains(fake.profileFaceObjectId)));
    expect(fake.uploadQuery, isNotNull);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('checkFace_ 是校验没完成：带着 enc2 自动重发，不给人脸照片记失败', (tester) async {
    await rememberLocation(tester);
    usePhoneScreen(tester);
    fake.activities = [
      {'id': 501, 'type': 2, 'otherId': '4', 'nameOne': '签到', 'nameFour': '高等数学', 'startTime': 1760000000000, 'status': 1, 'userStatus': 0},
    ];
    fake.activeInfo = {
      'openCheckFaceFlag': 1,
      'ifopenAddress': 1,
      'locationLatitude': 36.6,
      'locationLongitude': 117.0,
      'signOutPublishTimeStamp': 4999,
    };
    fake.signResponses.addAll(['checkFace_enc-next', 'success']);
    await tester.pumpWidget(MaterialApp(theme: campusTheme(), home: ChaoxingPage(runtime: runtime)));
    await login(tester);

    await openSignSheet(tester, button: '去签到');
    await tapSign(tester);
    await waitUntil(tester, () => find.text('重处理默认照片').evaluate().isNotEmpty);
    await tester.tap(find.text('重处理默认照片'));
    await tester.pump();
    // 位置签到成功后先弹「收藏这次的位置？」（附近无收藏时），点不收藏后再等主页面的成功提示。
    await waitUntil(tester, () => find.text('收藏这次的位置？').evaluate().isNotEmpty);
    await tester.tap(find.text('不收藏'));
    await tester.pump();
    await waitUntil(tester, () => find.text('签到成功').evaluate().isNotEmpty);
    // 第二次提交把 checkFace_ 的后缀作为 enc2 续传上去。
    expect(fake.signQuery!['enc2'], 'enc-next');
    // 校验没完成不算人脸未通过：照片不该被标失败（失败标记只在 [face] 时打）。
    final faces = await tester.runAsync(() => store.faceImages('13800138000')) ?? [];
    expect(faces.where((face) => face.failedBefore), isEmpty);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('群聊里的签到能从群聊页直接签', (tester) async {
    usePhoneScreen(tester);
    fake.imGroups.addAll([
      {'id': 'g1', 'name': '高等数学群'},
    ]);
    fake.imMessages.addAll([
      _imAttachmentMessage(activeId: 777, atype: 2, atypeName: '密码签到', title: '群里签到'),
    ]);
    await tester.pumpWidget(MaterialApp(theme: campusTheme(), home: ChaoxingPage(runtime: runtime)));
    await login(tester);

    await openGroups(tester);
    await openChat(tester, '高等数学群');
    await waitUntil(tester, () => find.text('群里签到\u00A0· ').evaluate().isNotEmpty);
    // 等页面转场滑完再点，转场中途量到的坐标还在屏幕外。
    await tester.pump(const Duration(milliseconds: 400));
    // 群的签到页是推上去的，底下主页面也有“去签到”，按页面类型限定一下。
    await tester.tap(
      find.descendant(
        of: find.byType(ChaoxingActivitiesPage),
        matching: find.widgetWithText(FilledButton, '去签到'),
      ),
    );
    await tester.pump();
    await waitUntil(tester, () => find.byType(ChaoxingCodeCells).hitTestable().evaluate().isNotEmpty);
    await enterCode(tester, '1234');
    await waitUntil(tester, () => find.text('签到成功').evaluate().isNotEmpty);
    expect(fake.signQuery!['activeId'], '777');
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('群名是空的用描述里的课程名，群聊活动按发起时间排序', (tester) async {
    usePhoneScreen(tester);
    // 群描述是 JSON 信封，课程名在 courseInfo.coursename；纯文本描述解析不出课程名、群名又为空时整群跳过。
    fake.imGroups.addAll([
      {'id': 'g1', 'name': '', 'description': jsonEncode({'courseInfo': {'coursename': '高等数学（周二三四节）'}})},
      {'id': 'g2', 'name': '', 'description': '不是 JSON 的纯文本'},
    ]);
    // 附件里没带课程名时，卡片说明行落到群名（这里是描述）上。
    List<int> messageOf(int activeId, String title) => _imBytesField(
      6,
      _imBytesField(5, [
        ..._imBytesField(1, utf8.encode('attachment')),
        ..._imBytesField(
          6,
          utf8.encode(
            jsonEncode({
              'attachmentType': 15,
              'att_chat_course': {'aid': activeId, 'atype': 2, 'atypeName': '密码签到', 'title': title, 'courseInfo': {'classid': 88, 'courseid': 9001}},
            }),
          ),
        ),
      ]),
    );
    fake.imMessages.addAll([messageOf(888, '较早的签到'), messageOf(777, '刚发起的签到')]);
    fake.imTimestamps.addAll([1700000000000, 1800000000000]);
    await tester.pumpWidget(MaterialApp(theme: campusTheme(), home: ChaoxingPage(runtime: runtime)));
    await login(tester);

    await openGroups(tester);
    // 纯文本描述又没群名的那个群不列出来。
    await waitUntil(tester, () => find.text('高等数学（周二三四节）').evaluate().isNotEmpty);
    expect(find.descendant(of: find.byType(ChaoxingGroupPage), matching: find.byType(CampusSurface)), findsOneWidget);
    await openChat(tester, '高等数学（周二三四节）');
    await waitUntil(tester, () => find.text('较早的签到\u00A0· ').evaluate().isNotEmpty);
    // 发起晚的排在上面。
    final recent = tester.getTopLeft(find.text('刚发起的签到\u00A0· '));
    final older = tester.getTopLeft(find.text('较早的签到\u00A0· '));
    expect(recent.dy < older.dy, isTrue);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('签到弹层读活动详情失败：原地给「重试」，重试读到就能接着签', (tester) async {
    usePhoneScreen(tester);
    fake.failingActiveInfoIds.add(501);
    await tester.pumpWidget(MaterialApp(theme: campusTheme(), home: ChaoxingPage(runtime: runtime)));
    await login(tester);
    await tester.tap(find.widgetWithText(FilledButton, '去签到'));
    await tester.pump();
    final retry = find.widgetWithText(OutlinedButton, '重试');
    // 以前只有一行红字，要关掉弹层重开。
    await waitUntil(tester, () => retry.evaluate().isNotEmpty);
    await tester.pump(const Duration(milliseconds: 400));
    fake.failingActiveInfoIds.remove(501);
    await tester.tap(retry);
    await tester.pump();
    await waitUntil(tester, () => find.widgetWithText(FilledButton, '签到').evaluate().isNotEmpty);
    await tester.pump(const Duration(milliseconds: 400));
    await enterCode(tester, '1234');
    await waitUntil(tester, () => find.text('签到成功').evaluate().isNotEmpty);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('群聊里单条活动详情读不到时只跳过那一条', (tester) async {
    usePhoneScreen(tester);
    fake.imGroups.addAll([
      {'id': 'g1', 'name': '高等数学群'},
    ]);
    fake.imMessages.addAll([
      // 类型名认不出来，必须去详情里问；这条详情读不到，应只跳过它，不能让整页失败。
      _imAttachmentMessage(activeId: 777, atype: 2, atypeName: '签到', title: '认不出类型的签到'),
      _imAttachmentMessage(activeId: 888, atype: 2, atypeName: '密码签到', title: '群里签到'),
    ]);
    fake.failingActiveInfoIds.add(777);
    await tester.pumpWidget(MaterialApp(theme: campusTheme(), home: ChaoxingPage(runtime: runtime)));
    await login(tester);

    await openGroups(tester);
    await openChat(tester, '高等数学群');
    await waitUntil(tester, () => find.text('群里签到\u00A0· ').evaluate().isNotEmpty);
    expect(find.textContaining('认不出类型的签到'), findsNothing);
    expect(find.text('1 场签到没读到'), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('群聊页只列群、点进一项才拉那几个群的消息；同名群合并，可置顶、可搜', (tester) async {
    usePhoneScreen(tester);
    fake.imGroups.addAll([
      {'id': 'g1', 'name': '高等数学群'},
      {'id': 'g2', 'name': '大学英语群'},
      {'id': 'g3', 'name': '高等数学群'},
    ]);
    fake.imMessages.add(_imAttachmentMessage(activeId: 777, atype: 2, atypeName: '密码签到', title: '群里签到'));
    await tester.pumpWidget(MaterialApp(theme: campusTheme(), home: ChaoxingPage(runtime: runtime)));
    await login(tester);

    await openGroups(tester);
    Finder inList(Finder finder) => find.descendant(of: find.byType(ChaoxingGroupPage), matching: finder);
    await waitUntil(tester, () => inList(find.text('大学英语群')).evaluate().isNotEmpty);
    // 只列群、不拉任何群的消息：工作量不随群数增长。
    expect(fake.imRoamingQueues, isEmpty);
    // 两个同名群合并成一项。
    expect(inList(find.text('高等数学群')), findsOneWidget);
    expect(inList(find.text('2 个群')), findsOneWidget);

    // 置顶大学英语群：排到最前，按账号记进本机库。
    await tester.pump(const Duration(milliseconds: 400));
    final english = find.ancestor(of: inList(find.text('大学英语群')), matching: find.byType(CampusSurface));
    await tester.tap(find.descendant(of: english, matching: find.byTooltip('置顶')));
    await waitUntil(tester, () => find.descendant(of: english, matching: find.byTooltip('取消置顶')).evaluate().isNotEmpty);
    expect(tester.getTopLeft(inList(find.text('大学英语群'))).dy, lessThan(tester.getTopLeft(inList(find.text('高等数学群'))).dy));
    expect(await tester.runAsync(() => store.pinnedChats('13800138000')), {'g2'});

    // 按群名搜。
    await tester.enterText(inList(find.byType(TextField)), '数学');
    await tester.pump();
    expect(inList(find.text('大学英语群')), findsNothing);
    expect(inList(find.text('高等数学群')), findsOneWidget);

    // 点进合并的那一项：只拉这两个群。
    await openChat(tester, '高等数学群');
    await waitUntil(tester, () => find.text('群里签到\u00A0· ').evaluate().isNotEmpty);
    expect(fake.imRoamingQueues.toSet(), {'g1@conference.easemob.com', 'g3@conference.easemob.com'});
    expect(find.text('同名的有 2 个群，签到已合并显示'), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('签到对象按标签一起勾选：带标签的人都勾上时标签算选中，再点一起取消', (tester) async {
    usePhoneScreen(tester);
    await fake.addUser('13900139000', 'otherPassword1', name: '同学乙');
    final accounts = (await runtime.service<ChaoxingService>(ChaoxingService.serviceId)).accounts;
    await tester.runAsync(() async {
      await accounts.importOther(
        ChaoxingCredentialPack(phoneNumber: '13900139000', encryptedPassword: await chaoxingEncrypt('otherPassword1'), name: '同学乙', deviceCode: 'device-of-b'),
      );
      await accounts.signIn(phoneNumber: '13800138000', password: 'myPassword123');
      await accounts.saveTag(name: '室友', colorIndex: 3);
      await accounts.store.setAccountTags('13900139000', {(await accounts.store.tags()).single.id});
    });
    await tester.pumpWidget(MaterialApp(theme: campusTheme(), home: ChaoxingPage(runtime: runtime)));
    await waitUntil(tester, () => find.text('学习通签到的说明更新了').evaluate().isNotEmpty);
    await tester.tap(find.widgetWithText(FilledButton, '同意'));
    await tester.pump();
    await waitUntil(tester, () => find.widgetWithText(FilledButton, '去签到').evaluate().isNotEmpty);
    await openSignSheet(tester);
    final chip = find.widgetWithText(CampusGlassChip, '室友');
    expect(chip, findsOneWidget);
    expect(tester.widget<CampusGlassChip>(chip).selected, isFalse);
    expect(tester.widget<Checkbox>(find.byType(Checkbox).last).value, isFalse);
    await tester.ensureVisible(chip);
    await tester.pump();
    await tester.tap(chip);
    await tester.pump();
    expect(tester.widget<Checkbox>(find.byType(Checkbox).last).value, isTrue);
    expect(tester.widget<CampusGlassChip>(chip).selected, isTrue);
    // 本人不带这个标签，不受影响。
    expect(tester.widget<Checkbox>(find.byType(Checkbox).first).value, isTrue);
    await tester.tap(chip);
    await tester.pump();
    expect(tester.widget<Checkbox>(find.byType(Checkbox).last).value, isFalse);
    expect(tester.widget<Checkbox>(find.byType(Checkbox).first).value, isTrue);
    // 点名字那一行也能勾选、再点取消，不只勾选框能点。
    final otherName = find.descendant(of: find.byType(MergeSemantics), matching: find.text('同学乙'));
    await tester.ensureVisible(otherName);
    await tester.pump();
    await tester.tap(otherName);
    await tester.pump();
    expect(tester.widget<Checkbox>(find.byType(Checkbox).last).value, isTrue);
    await tester.tap(otherName);
    await tester.pump();
    expect(tester.widget<Checkbox>(find.byType(Checkbox).last).value, isFalse);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('多个账号时可以一次给本人与代签账号连签', (tester) async {
    usePhoneScreen(tester);
    await fake.addUser('13900139000', 'otherPassword1', name: '同学乙');
    final accounts = (await runtime.service<ChaoxingService>(ChaoxingService.serviceId)).accounts;
    await tester.runAsync(
      () async => accounts.importOther(
        ChaoxingCredentialPack(
          phoneNumber: '13900139000',
          encryptedPassword: await chaoxingEncrypt('otherPassword1'),
          name: '同学乙',
          deviceCode: 'device-of-b',
        ),
      ),
    );
    await tester.runAsync(() => accounts.signIn(phoneNumber: '13800138000', password: 'myPassword123'));
    final callsBefore = fake.calls.length;
    await tester.pumpWidget(MaterialApp(theme: campusTheme(), home: ChaoxingPage(runtime: runtime)));
    // 本机已有账号但没同意过当前版本的说明：先重新征得同意才联网。
    await waitUntil(tester, () => find.text('学习通签到的说明更新了').evaluate().isNotEmpty);
    expect(fake.calls.skip(callsBefore), isEmpty);
    await tester.tap(find.widgetWithText(FilledButton, '同意'));
    await tester.pump();
    // 本人账号排在前面，打开就是本人；代签账号在签到对象里，默认不勾。
    await waitUntil(tester, () => find.widgetWithText(FilledButton, '去签到').evaluate().isNotEmpty);
    await openSignSheet(tester);
    expect(find.text('签到对象'), findsOneWidget);
    expect(find.text('同学乙'), findsOneWidget);
    final second = find.byType(Checkbox).last;
    await tester.ensureVisible(second);
    await tester.pump();
    await tester.tap(second);
    await tester.pump();
    // 签到码输满即自动连签两人，不用点签到。
    await enterCode(tester, '1234');
    await waitUntil(tester, () => find.text('已为 2 人签到').evaluate().isNotEmpty);
    // 最后签的是代签账号，带的是对方的设备码。
    expect(fake.signQuery!['deviceCode'], 'device-of-b');
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('只有一个账号时打开即发现已签到：关掉弹窗再签不会要人去选（没有勾选框），照常报原因给强制签到', (tester) async {
    usePhoneScreen(tester);
    fake.preSignHtml = '<script>signstatus = 1;</script>';
    await tester.pumpWidget(MaterialApp(theme: campusTheme(), home: ChaoxingPage(runtime: runtime)));
    await login(tester);
    await openSignSheet(tester);
    await waitUntil(tester, () => find.text('这场已经签过了').evaluate().isNotEmpty);
    // 点弹窗外关掉，留在签到页。
    await tester.tapAt(const Offset(8, 8));
    await tester.pump();
    await waitUntil(tester, () => find.text('这场已经签过了').evaluate().isEmpty);
    await enterCode(tester, '1234');
    await waitUntil(tester, () => find.widgetWithText(OutlinedButton, '强制签到').evaluate().isNotEmpty);
    expect(find.text('请先选要签到的人'), findsNothing);
    expect(find.text('这场签到已经完成了'), findsOneWidget);
    expect(fake.signQuery, isNull);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('本人已签过、还有没勾的代签账号时，弹窗给「为其他账号签到」并留在签到页', (tester) async {
    usePhoneScreen(tester);
    fake.preSignHtml = '<script>signstatus = 1;</script>';
    await fake.addUser('13900139000', 'otherPassword1', name: '同学乙');
    final accounts = (await runtime.service<ChaoxingService>(ChaoxingService.serviceId)).accounts;
    await tester.runAsync(
      () async => accounts.importOther(
        ChaoxingCredentialPack(
          phoneNumber: '13900139000',
          encryptedPassword: await chaoxingEncrypt('otherPassword1'),
          name: '同学乙',
          deviceCode: 'device-of-b',
        ),
      ),
    );
    await tester.runAsync(() => accounts.signIn(phoneNumber: '13800138000', password: 'myPassword123'));
    await tester.pumpWidget(MaterialApp(theme: campusTheme(), home: ChaoxingPage(runtime: runtime)));
    await waitUntil(tester, () => find.text('学习通签到的说明更新了').evaluate().isNotEmpty);
    await tester.tap(find.widgetWithText(FilledButton, '同意'));
    await tester.pump();
    await waitUntil(tester, () => find.widgetWithText(FilledButton, '去签到').evaluate().isNotEmpty);
    await openSignSheet(tester);
    await waitUntil(tester, () => find.text('为其他账号签到').evaluate().isNotEmpty);
    expect(find.text('这场已经签过了'), findsOneWidget);
    // 全面对齐参考项目：已签过也保留「仍然签到」（放行强制，防 preSign 误判），与「为其他账号签到」行为上区分开。
    expect(find.text('仍然签到'), findsOneWidget);
    await tester.tap(find.text('为其他账号签到'));
    await tester.pump();
    await waitUntil(tester, () => find.text('为其他账号签到').evaluate().isEmpty);
    expect(find.text('签到对象'), findsOneWidget);
    // 「为其他账号签到」真的把没签的代签账号勾上（本人仍取消勾选），不再只是关掉弹窗。
    final ticked = tester.widgetList<Checkbox>(find.byType(Checkbox)).where((box) => box.value == true).length;
    expect(ticked, 1);
    expect(fake.signQuery, isNull);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('打开时被检查拦下、关掉提示后点这一行的「强制签到」：直接给这个人签，不再提示「请先选要签到的人」', (tester) async {
    usePhoneScreen(tester);
    fake.activities = [
      {'id': 501, 'type': 2, 'otherId': '0', 'nameOne': '签到', 'startTime': 1760000000000, 'status': 1, 'userStatus': 0},
    ];
    fake.activeInfo = {'signOutPublishTimeStamp': 4999};
    fake.preSignHtml = '<script>signstatus = 1;</script>';
    await fake.addUser('13900139000', 'otherPassword1', name: '同学乙');
    final accounts = (await runtime.service<ChaoxingService>(ChaoxingService.serviceId)).accounts;
    await tester.runAsync(
      () async => accounts.importOther(
        ChaoxingCredentialPack(phoneNumber: '13900139000', encryptedPassword: await chaoxingEncrypt('otherPassword1'), name: '同学乙', deviceCode: 'device-of-b'),
      ),
    );
    await tester.runAsync(() => accounts.signIn(phoneNumber: '13800138000', password: 'myPassword123'));
    await tester.pumpWidget(MaterialApp(theme: campusTheme(), home: ChaoxingPage(runtime: runtime)));
    await waitUntil(tester, () => find.text('学习通签到的说明更新了').evaluate().isNotEmpty);
    await tester.tap(find.widgetWithText(FilledButton, '同意'));
    await tester.pump();
    await waitUntil(tester, () => find.widgetWithText(FilledButton, '去签到').evaluate().isNotEmpty);
    await openSignSheet(tester);
    await waitUntil(tester, () => find.text('这场已经签过了').evaluate().isNotEmpty);
    // 用返回键关掉提示：本人已被取消勾选，代签账号默认也没勾，这时没有人勾着。
    await tester.binding.handlePopRoute();
    await tester.pump();
    await waitUntil(tester, () => find.text('这场已经签过了').evaluate().isEmpty);
    await tester.pump(const Duration(milliseconds: 400));
    final force = find.widgetWithText(OutlinedButton, '强制签到');
    await tester.ensureVisible(force);
    await tester.pump();
    await tester.tap(force);
    await tester.pump();
    await waitUntil(tester, () => find.widgetWithText(FilledButton, '强制签到').evaluate().isNotEmpty);
    int activityLists() => fake.calls.where((call) => call.endsWith('/activelist')).length;
    final before = activityLists();
    await tester.tap(find.widgetWithText(FilledButton, '强制签到'));
    await tester.pump();
    await waitUntil(tester, () => fake.signQuery != null);
    expect(find.text('请先选要签到的人'), findsNothing);
    // 弹层关掉后才重读账号、再重拉这门课的签到：等到重拉再拆页面。拆早了，CI 上本机库慢时重读账号还在查库，测试结束时留着 sqflite 的计时器（11-14 main 偶发）。
    await waitUntil(tester, () => activityLists() > before);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('账号管理里直接删代签账号：行右侧⋯里删除标警示色并确认，不用先切过去', (tester) async {
    usePhoneScreen(tester);
    await fake.addUser('13900139000', 'otherPassword1', name: '同学乙');
    final accounts = (await runtime.service<ChaoxingService>(ChaoxingService.serviceId)).accounts;
    await tester.runAsync(
      () async => accounts.importOther(
        ChaoxingCredentialPack(phoneNumber: '13900139000', encryptedPassword: await chaoxingEncrypt('otherPassword1'), name: '同学乙', deviceCode: 'device-of-b'),
      ),
    );
    await tester.runAsync(() => accounts.signIn(phoneNumber: '13800138000', password: 'myPassword123'));
    // 玻璃菜单的弹簧展开在测试时钟里收不住，关掉动画走静态路径。
    await tester.pumpWidget(
      MediaQuery(
        data: MediaQueryData.fromView(tester.view).copyWith(disableAnimations: true),
        child: MaterialApp(theme: campusTheme(), home: ChaoxingPage(runtime: runtime)),
      ),
    );
    await waitUntil(tester, () => find.text('学习通签到的说明更新了').evaluate().isNotEmpty);
    await tester.tap(find.widgetWithText(FilledButton, '同意'));
    await tester.pump();
    await waitUntil(tester, () => find.widgetWithText(FilledButton, '去签到').evaluate().isNotEmpty);

    await tester.tap(find.byTooltip('账号操作'));
    await tester.pump();
    await tester.tap(find.text('账号管理'));
    await waitUntil(tester, () => find.text('代签账号').evaluate().isNotEmpty);
    // 每行都有⋯（读屏标签「更多操作」）；代签账号那一行是第二个。
    final rows = find.byTooltip('更多操作');
    expect(rows, findsNWidgets(2));
    await tester.tap(rows.last);
    await tester.pump();
    final remove = find.text('删除');
    expect(tester.widget<Text>(remove).style?.color, CampusPalette.of(tester.element(remove)).danger);
    await tester.tap(remove);
    await tester.pump();
    expect(find.text('删除同学乙？'), findsOneWidget);
    await tester.tap(find.widgetWithText(FilledButton, '删除'));
    await waitUntil(tester, () => find.byTooltip('更多操作').evaluate().length == 1);
    final left = (await tester.runAsync(accounts.list))!;
    expect([for (final record in left) record.phoneNumber], ['13800138000']);
    // 当前账号没动：首页仍是本人的账号。
    expect(find.text('代签账号'), findsNothing);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('往期签到照样能签，签到页提示可能记为迟到', (tester) async {
    usePhoneScreen(tester);
    fake.activities = [
      {'id': 601, 'type': 2, 'otherId': '5', 'nameOne': '上周的签到', 'startTime': 1760000000000, 'endTime': 1760000600000, 'status': 2, 'userStatus': 0},
    ];
    await tester.pumpWidget(MaterialApp(theme: campusTheme(), home: ChaoxingPage(runtime: runtime)));
    await waitUntil(tester, () => find.text('学习通手机号').evaluate().isNotEmpty);
    await tester.enterText(find.byType(TextField).at(0), '13800138000');
    await tester.enterText(find.byType(TextField).at(1), 'myPassword123');
    await tester.pump();
    await tester.tap(find.widgetWithText(FilledButton, '登录'));
    await waitUntil(tester, () => find.text('同意并登录').evaluate().isNotEmpty);
    await tester.tap(find.text('同意并登录'));
    await tester.pump();
    await waitUntil(tester, () => find.text('往期签到（1）').evaluate().isNotEmpty);

    await tapEntry(tester, '往期签到（1）');
    await waitUntil(tester, () => find.text('往期签到').evaluate().isNotEmpty);
    await tester.pump(const Duration(milliseconds: 400));
    await openSignSheet(tester);
    expect(find.textContaining('可能会记为迟到'), findsOneWidget);
    await enterCode(tester, '1234');
    await waitUntil(tester, () => find.text('签到成功，不过已经迟到').evaluate().isNotEmpty);
    expect(fake.signQuery!['activeId'], '601');
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('打开签到页就发现已签到，弹窗直说原因；仍然签到只放行，留在签到页，签时跳过检查', (tester) async {
    usePhoneScreen(tester);
    fake.preSignHtml = '<script>signstatus = 1;</script>';
    await tester.pumpWidget(MaterialApp(theme: campusTheme(), home: ChaoxingPage(runtime: runtime)));
    await login(tester);

    await openSignSheet(tester);
    // 打开即检查：勾选的人全被拦时弹窗，标题按原因直说。单账号、已签过：没有其他账号可签，不给「为其他账号签到」；
    // 全面对齐参考项目，仍然保留「仍然签到」（放行强制，防 preSign 误判）。
    await waitUntil(tester, () => find.text('仍然签到').evaluate().isNotEmpty);
    expect(find.text('这场已经签过了'), findsOneWidget);
    expect(find.text('关闭'), findsOneWidget);
    expect(find.text('为其他账号签到'), findsNothing);
    expect(fake.signQuery, isNull);
    // 仍然签到只关弹窗：不提交、不催输入，被拦的原因与行内强制签到也收起，留在签到页接着操作。
    await tester.tap(find.text('仍然签到'));
    await tester.pump();
    await waitUntil(tester, () => find.text('仍然签到').evaluate().isEmpty);
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.text('请填写签到码'), findsNothing);
    expect(find.text('这场签到已经完成了'), findsNothing);
    expect(find.widgetWithText(OutlinedButton, '强制签到'), findsNothing);
    expect(fake.signQuery, isNull);
    // 填满码自动提交：这个人跳过签到前检查，直接签上，不再被同一个检查拦一次。
    await enterCode(tester, '1234');
    await waitUntil(tester, () => find.text('签到成功').evaluate().isNotEmpty);
    expect(fake.signQuery!['signCode'], '1234');
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('打开就发现已截止，给仍然签到；仍然签到只放行，留在签到页，签时跳过检查', (tester) async {
    usePhoneScreen(tester);
    // preSign 判定已截止（「下次早点哦」），活动本身未结束，强制签上仍算正常成功。
    fake.preSignHtml = '<div>下次早点哦</div>';
    await tester.pumpWidget(MaterialApp(theme: campusTheme(), home: ChaoxingPage(runtime: runtime)));
    await login(tester);

    await openSignSheet(tester);
    // 已截止给「仍然签到（强制试一次）」；单账号没有其他账号可签，不给「为其他账号签到」。
    await waitUntil(tester, () => find.text('仍然签到').evaluate().isNotEmpty);
    expect(find.text('签到已经结束'), findsOneWidget);
    expect(find.text('关闭'), findsOneWidget);
    expect(find.text('为其他账号签到'), findsNothing);
    expect(fake.signQuery, isNull);
    // 仍然签到只关弹窗：不提交、不催输入，被拦的原因与行内强制签到也收起，留在签到页接着操作。
    await tester.tap(find.text('仍然签到'));
    await tester.pump();
    await waitUntil(tester, () => find.text('仍然签到').evaluate().isEmpty);
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.text('请填写签到码'), findsNothing);
    expect(find.text('签到已截止'), findsNothing);
    expect(find.widgetWithText(OutlinedButton, '强制签到'), findsNothing);
    expect(fake.signQuery, isNull);
    // 填满码自动提交：这个人跳过签到前检查，直接签上，不再被同一个检查拦一次。
    await enterCode(tester, '1234');
    await waitUntil(tester, () => find.text('签到成功').evaluate().isNotEmpty);
    expect(fake.signQuery!['signCode'], '1234');
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('按课程查看：同名课合并，进行中与已结束分开', (tester) async {
    usePhoneScreen(tester);
    // 同一门课两个班：假服务对两个班给回同一批活动，首页按活动号去重，不能出现重复条目。
    fake.courses = [
      for (final classId in [88, 89])
        {
          'content': {
            'id': classId,
            'course': {
              'data': [
                {'id': 9001, 'name': '高等数学', 'teacherfactor': '张老师'},
              ],
            },
          },
        },
    ];
    fake.activities = [
      {'id': 501, 'type': 2, 'otherId': '5', 'nameOne': '今天的签到', 'startTime': 1760000000000, 'status': 1, 'userStatus': 0},
      {'id': 502, 'type': 2, 'otherId': '5', 'nameOne': '上周的签到', 'startTime': 1759000000000, 'status': 2, 'userStatus': 0},
    ];
    await tester.pumpWidget(MaterialApp(theme: campusTheme(), home: ChaoxingPage(runtime: runtime)));
    await login(tester);

    expect(find.text('今天的签到\u00A0· '), findsOneWidget);
    await tapEntry(tester, '按课程查看（1）');
    await waitUntil(tester, () => find.text('搜索课程、老师或学校').evaluate().isNotEmpty);
    await tester.pump(const Duration(milliseconds: 400));
    expect(find.text('高等数学'), findsWidgets);
    // 说明行由 DotSeparatedText 按项拆开渲染，按拆分后的项断言。
    expect(find.text('张老师\u00A0· '), findsOneWidget);
    expect(find.text('2 个班'), findsOneWidget);
    // 首次读取：只有页面正中的加载在转，顶栏刷新按钮不同时转（不让两段加载动画同时演）。
    fake.activityListGate = Completer<void>();
    await tester.tap(find.descendant(of: find.byType(ChaoxingCoursePage), matching: find.text('高等数学')));
    await waitUntil(tester, () => find.text('正在读取签到活动…').evaluate().isNotEmpty);
    expect(find.byTooltip('正在刷新'), findsNothing);
    fake.activityListGate!.complete();
    await waitUntil(tester, () => find.text('进行中（1）').evaluate().isNotEmpty);
    expect(find.text('已结束（1）'), findsOneWidget);
    expect(find.text('这门课有 2 个班，签到已合并显示'), findsOneWidget);

    // 刷新保留旧列表、只在顶栏按钮上原地转，不整页换成加载圈（局部刷新保留同一范围旧内容）。
    // 首页分组标题上也有「刷新」（在下面的页面里），限定在课程详情页里找。
    Finder inDetail(Finder finder) => find.descendant(of: find.byType(ChaoxingActivitiesPage), matching: finder);
    // 推入转场走完再点，否则按钮还在滑动中，点按落空。让活动列表的响应先卡住，看得到刷新中的那一段。
    await tester.pump(const Duration(milliseconds: 400));
    fake.activityListGate = Completer<void>();
    await tester.tap(inDetail(find.byTooltip('刷新')));
    await waitUntil(tester, () => inDetail(find.byTooltip('正在刷新')).evaluate().isNotEmpty);
    expect(find.text('进行中（1）'), findsOneWidget);
    expect(find.text('正在读取签到活动…'), findsNothing);
    fake.activityListGate!.complete();
    await waitUntil(tester, () => inDetail(find.byTooltip('刷新')).evaluate().isNotEmpty);
    expect(find.text('进行中（1）'), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
  });

  // 用户反馈：下拉时三个加载动画同时转（顶部指示、标题旁的刷新按钮、列表里的加载），标题旁的刷新按钮与下拉重复。
  testWidgets('首页下拉刷新只转顶部一个指示：标题旁没有刷新按钮，列表里不另显示加载，刷新中「群聊签到」照常可点', (tester) async {
    usePhoneScreen(tester);
    // 下拉刷新靠越界回弹，要挂应用的滚动行为（测试平台默认不回弹，拉不出指示）。
    await tester.pumpWidget(MaterialApp(theme: campusTheme(), scrollBehavior: const CampusScrollBehavior(), home: ChaoxingPage(runtime: runtime)));
    await login(tester);
    expect(find.byTooltip('刷新'), findsNothing);
    Future<void> pull() async {
      final gesture = await tester.startGesture(tester.getCenter(find.text('进行中的签到')));
      await gesture.moveBy(const Offset(0, 20));
      await gesture.moveBy(const Offset(0, 40));
      await gesture.moveBy(const Offset(0, 160));
      await tester.pump();
      await gesture.up();
      await tester.pump();
    }

    // 活动列表卡在闸门上：旧列表照常显示，只有顶部的下拉指示在转。
    fake.activities = [];
    fake.activityListGate = Completer<void>();
    await pull();
    await waitUntil(tester, () => find.byType(CampusLoader).evaluate().isNotEmpty);
    expect(find.byType(CampusLoader), findsOneWidget);
    expect(find.widgetWithText(FilledButton, '去签到'), findsOneWidget);
    expect(tester.widget<OutlinedButton>(find.widgetWithText(OutlinedButton, '群聊签到')).enabled, isTrue);
    fake.activityListGate!.complete();
    await waitUntil(tester, () => find.text('现在没有可签到的活动').evaluate().isNotEmpty);
    await waitUntil(tester, () => find.byType(CampusLoader).evaluate().isEmpty);

    // 列表为空时再下拉：「没有活动」照常显示，不换成列表里的加载。
    fake.activityListGate = Completer<void>();
    await pull();
    await waitUntil(tester, () => find.byType(CampusLoader).evaluate().isNotEmpty);
    expect(find.byType(CampusLoader), findsOneWidget);
    expect(find.text('现在没有可签到的活动'), findsOneWidget);
    expect(find.text('正在读取签到活动…'), findsNothing);
    fake.activityListGate!.complete();
    await waitUntil(tester, () => find.byType(CampusLoader).evaluate().isEmpty);
    await tester.pumpWidget(const SizedBox());
  });

  // 用户反馈：签到设置里切学校单位或客户端，别的选项也跟着变（整个弹层变灰到列表拉完），切换过程割裂、卡顿。
  testWidgets('签到设置：点了就勾上，两组都不变灰也不等列表；切了单位首页清空并在列表位置显示加载；点回正在用的客户端不重拉', (tester) async {
    usePhoneScreen(tester);
    fake.unitConfigInfos = [
      {'fid': 1234, 'schoolname': '示例大学'},
      {'fid': 5678, 'schoolname': '乙培训'},
    ];
    await tester.pumpWidget(
      MaterialApp(
        theme: campusTheme(),
        builder: (context, child) => MediaQuery(data: MediaQuery.of(context).copyWith(disableAnimations: true), child: child!),
        home: ChaoxingPage(runtime: runtime),
      ),
    );
    await login(tester);
    await tester.tap(find.byTooltip('账号操作'));
    await tester.pump();
    await waitUntil(tester, () => find.text('签到设置').evaluate().isNotEmpty);
    await tester.tap(find.text('签到设置'));
    await tester.pump();
    await waitUntil(tester, () => find.widgetWithText(CampusGlassChip, '乙培训').evaluate().isNotEmpty);
    CampusGlassChip chip(String label) => tester.widget<CampusGlassChip>(find.widgetWithText(CampusGlassChip, label));

    fake.activityListGate = Completer<void>();
    await tester.tap(find.widgetWithText(CampusGlassChip, '乙培训'));
    await tester.pump();
    expect(chip('乙培训').selected, isTrue);
    expect(chip('示例大学').selected, isFalse);
    for (final label in ['示例大学', '乙培训', '学习通', '学在西电', '自定义']) {
      expect(chip(label).onSelected, isNotNull, reason: label);
    }
    // 存好后首页旧列表清空，列表位置显示加载（只此一处在转）；放行后换上新列表。
    await waitUntil(tester, () => find.text('正在读取签到活动…').evaluate().isNotEmpty);
    expect(find.widgetWithText(FilledButton, '去签到'), findsNothing);
    expect(find.byType(CampusLoader), findsOneWidget);
    expect(chip('学在西电').onSelected, isNotNull);
    fake.activityListGate!.complete();
    await waitUntil(tester, () => find.widgetWithText(FilledButton, '去签到').evaluate().isNotEmpty);
    expect(find.text('正在读取签到活动…'), findsNothing);

    // 先点「自定义」看一眼再点回正在用的「学习通」：不保存，首页列表不清空。
    await tester.tap(find.widgetWithText(CampusGlassChip, '自定义'));
    await tester.pump();
    expect(find.widgetWithText(TextField, '完整的 UserAgent'), findsOneWidget);
    await tester.tap(find.widgetWithText(CampusGlassChip, '学习通'));
    await tester.pump();
    expect(chip('学习通').selected, isTrue);
    expect(find.widgetWithText(TextField, '完整的 UserAgent'), findsNothing);
    await tester.pump(const Duration(milliseconds: 100));
    expect(find.widgetWithText(FilledButton, '去签到'), findsOneWidget);
    expect(find.text('正在读取签到活动…'), findsNothing);
    await tester.pumpWidget(const SizedBox());
  });

  // 用户反馈：签到设置里找不到学校单位（只挂一个单位时以前整组藏起来）。
  testWidgets('签到设置：只挂一个学校单位时照样显示，只读写明是哪个', (tester) async {
    usePhoneScreen(tester);
    await tester.pumpWidget(MaterialApp(theme: campusTheme(), home: ChaoxingPage(runtime: runtime)));
    await login(tester);
    await tester.tap(find.byTooltip('账号操作'));
    await tester.pump();
    await waitUntil(tester, () => find.text('签到设置').evaluate().isNotEmpty);
    await tester.tap(find.text('签到设置'));
    await tester.pump();
    await waitUntil(tester, () => find.text('学校单位').evaluate().isNotEmpty);
    expect(find.text('示例大学'), findsWidgets);
    expect(find.text('这个学习通账号只在这一个单位下'), findsOneWidget);
    expect(find.widgetWithText(CampusGlassChip, '示例大学'), findsNothing);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('签到码格子：位数多时按屏宽收窄不溢出；输错标红并震动，重新输入第一位才熄灭', (tester) async {
    usePhoneScreen(tester);
    final code = TextEditingController();
    addTearDown(code.dispose);
    final haptics = <Object?>[];
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
      if (call.method == 'HapticFeedback.vibrate') haptics.add(call.arguments);
      return null;
    });
    addTearDown(() => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(SystemChannels.platform, null));
    // 位数由学习通下发、没有上限：8 位码放进 360 宽屏幕里签到弹层的内容宽度（约 280）。
    Future<void> show(String? error) => tester.pumpWidget(
      MaterialApp(
        theme: campusTheme(),
        home: Scaffold(
          body: Center(child: SizedBox(width: 280, child: ChaoxingCodeCells(controller: code, length: 8, onFilled: () {}, error: error))),
        ),
      ),
    );
    await show(null);
    expect(tester.takeException(), isNull);
    final cells = find.descendant(
      of: find.byType(ChaoxingCodeCells),
      matching: find.byWidgetPredicate((widget) => widget is Container && widget.decoration is BoxDecoration && (widget.decoration! as BoxDecoration).border != null),
    );
    expect(cells, findsNWidgets(8));
    expect(tester.getRect(cells.last).right - tester.getRect(cells.first).left, lessThanOrEqualTo(280.5));
    Color border(int index) => ((tester.widget<Container>(cells.at(index)).decoration! as BoxDecoration).border! as Border).top.color;
    final palette = CampusPalette.of(tester.element(find.byType(ChaoxingCodeCells)));

    await show('签到码不对');
    expect(border(0), palette.danger);
    expect(haptics, ['HapticFeedbackType.heavyImpact']);
    // 调用方把码清空后仍是红的，直到重新输入第一位。
    code.text = '';
    await tester.pump();
    expect(border(3), palette.danger);
    code.text = '1';
    await tester.pump();
    expect(border(3), isNot(palette.danger));
    // 再错一次（调用方先熄后亮）：重新标红、再震一次。
    await show(null);
    await show('签到码不对');
    expect(border(0), palette.danger);
    expect(haptics, hasLength(2));
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('手势画错：图案留在原处标红并震动，下一次按下才清空', (tester) async {
    usePhoneScreen(tester);
    final drawn = <String>[];
    final haptics = <Object?>[];
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
      if (call.method == 'HapticFeedback.vibrate') haptics.add(call.arguments);
      return null;
    });
    addTearDown(() => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(SystemChannels.platform, null));
    Future<void> show(String? error) => tester.pumpWidget(
      MaterialApp(
        theme: campusTheme(),
        home: Scaffold(body: Center(child: SizedBox(width: 300, child: ChaoxingGestureField(onCompleted: drawn.add, error: error)))),
      ),
    );
    await show(null);
    final field = find.byType(ChaoxingGestureField);
    final topLeft = tester.getTopLeft(field);
    Offset dot(int row, int col) => topLeft + Offset((col + 0.5) * 100, (row + 0.5) * 100);
    final gesture = await tester.startGesture(dot(0, 0));
    await gesture.moveBy(const Offset(20, 20));
    await gesture.moveTo(dot(1, 1));
    await gesture.moveTo(dot(2, 2));
    await gesture.up();
    await tester.pump();
    expect(drawn, ['159']);

    // 画错：图案不清空，整条连线与圆点标红（以前一标错就清空，红色根本看不到）。
    dynamic painter() => tester.widget<CustomPaint>(find.descendant(of: field, matching: find.byType(CustomPaint)).last).painter;
    final palette = CampusPalette.of(tester.element(field));
    await show('手势码不对');
    expect(painter().selected, [0, 4, 8]);
    expect(painter().color, palette.danger);
    // 滑过每个点有轻触感（selectionClick），画错多一次重震。
    expect(haptics.where((type) => type == 'HapticFeedbackType.heavyImpact'), hasLength(1));
    // 下一次按下才清空、回到正常颜色，从新的点开始。
    final again = await tester.startGesture(dot(0, 2));
    await tester.pump();
    expect(painter().selected, [2]);
    expect(painter().color, palette.accent);
    await again.up();
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('按学习通课表推断正在上的课里刚发起的签到', (tester) async {
    usePhoneScreen(tester);
    final now = DateTime.now().toUtc();
    final local = campusInstant(now);
    fake.lessons = {
      'curriculum': {'lessonTimeConfigArray': ['00:00-23:59'], 'firstWeekDate': now.millisecondsSinceEpoch},
      'lessonArray': [
        {'name': '高等数学（一）', 'dayOfWeek': local.weekday, 'beginNumber': 1, 'length': 1, 'weeks': '1', 'classId': 0, 'courseId': 0},
      ],
    };
    fake.activities = [
      {'id': 501, 'type': 2, 'otherId': '5', 'nameOne': '刚发起的签到', 'startTime': now.subtract(const Duration(minutes: 2)).millisecondsSinceEpoch, 'status': 1, 'userStatus': 0},
    ];
    await tester.pumpWidget(MaterialApp(theme: campusTheme(), home: ChaoxingPage(runtime: runtime)));
    await login(tester);
    // 推断是主列表之后的一步异步（拉课表再匹配），登录回来不保证已经算完，显式等它出现。
    await waitUntil(tester, () => find.text('可能正在签到（按学习通课表）').evaluate().isNotEmpty);
    expect(find.text('可能正在签到（按学习通课表）'), findsOneWidget);
    // 推断里已经列出的，不在「进行中」里重复。
    expect(find.text('刚发起的签到\u00A0· '), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('课表班级不在课程列表时，推断直查活动列表也能翻出来', (tester) async {
    usePhoneScreen(tester);
    final now = DateTime.now().toUtc();
    final local = campusInstant(now);
    // 课表自带的班级号不在课程列表里（隐藏班）：推断对这个班直查一次活动列表（对齐参考项目）。
    fake.lessons = {
      'curriculum': {'lessonTimeConfigArray': ['00:00-23:59'], 'firstWeekDate': now.millisecondsSinceEpoch},
      'lessonArray': [
        {'name': '体育', 'dayOfWeek': local.weekday, 'beginNumber': 1, 'length': 1, 'weeks': '1', 'classId': 999, 'courseId': 8001},
      ],
    };
    fake.activities = [
      {'id': 701, 'type': 2, 'otherId': '5', 'nameOne': '隐藏班刚发起的签到', 'startTime': now.subtract(const Duration(minutes: 2)).millisecondsSinceEpoch, 'status': 1, 'userStatus': 0},
    ];
    await tester.pumpWidget(MaterialApp(theme: campusTheme(), home: ChaoxingPage(runtime: runtime)));
    await login(tester);
    await waitUntil(tester, () => find.text('可能正在签到（按学习通课表）').evaluate().isNotEmpty);
    expect(find.text('隐藏班刚发起的签到\u00A0· '), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('缺开始时间的进行中签到不进课表推断，只留在进行中', (tester) async {
    usePhoneScreen(tester);
    final now = DateTime.now().toUtc();
    final local = campusInstant(now);
    fake.lessons = {
      'curriculum': {'lessonTimeConfigArray': ['00:00-23:59'], 'firstWeekDate': now.millisecondsSinceEpoch},
      'lessonArray': [
        {'name': '高等数学（一）', 'dayOfWeek': local.weekday, 'beginNumber': 1, 'length': 1, 'weeks': '1', 'classId': 0, 'courseId': 0},
      ],
    };
    fake.activities = [
      {'id': 501, 'type': 2, 'otherId': '5', 'nameOne': '刚发起的签到', 'startTime': now.subtract(const Duration(minutes: 2)).millisecondsSinceEpoch, 'status': 1, 'userStatus': 0},
      {'id': 502, 'type': 2, 'otherId': '5', 'nameOne': '没时间的签到', 'status': 1, 'userStatus': 0},
    ];
    await tester.pumpWidget(MaterialApp(theme: campusTheme(), home: ChaoxingPage(runtime: runtime)));
    await login(tester);
    await waitUntil(tester, () => find.text('可能正在签到（按学习通课表）').evaluate().isNotEmpty);
    // 推断那组在「进行中的签到」之上：没时间的那条要排在「进行中」标题下面，刚发起的在上面。
    final ongoingTitle = tester.getTopLeft(find.text('进行中的签到')).dy;
    expect(tester.getTopLeft(find.text('刚发起的签到\u00A0· ')).dy, lessThan(ongoingTitle));
    expect(tester.getTopLeft(find.text('没时间的签到\u00A0· ')).dy, greaterThan(ongoingTitle));
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('活动卡片：缺开始时间不亮刚发起，有截止写截止，都没有不显示时间行', (tester) async {
    usePhoneScreen(tester);
    final now = DateTime.now().toUtc();
    ChaoxingActivity activity(DateTime? startTime, DateTime? endTime) => ChaoxingActivity(activeId: 1, courseId: 1, classId: 1, title: '签到', subtitle: '高等数学', signType: ChaoxingSignType.password, startTime: startTime, endTime: endTime, status: 1, userStatus: 0, ext: '');
    Future<void> show(ChaoxingActivity activity) => tester.pumpWidget(
      MaterialApp(theme: campusTheme(), home: Scaffold(body: ChaoxingActivityCard(activity: activity, onSign: () {}))),
    );
    final freshBadge = find.byWidgetPredicate((widget) => widget is Container && widget.decoration is BoxDecoration && (widget.decoration! as BoxDecoration).shape == BoxShape.circle);
    await show(activity(now, null));
    expect(freshBadge, findsOneWidget);
    expect(find.textContaining('开始 '), findsOneWidget);
    await show(activity(null, null));
    expect(freshBadge, findsNothing);
    expect(find.textContaining('开始 '), findsNothing);
    expect(find.textContaining('截止 '), findsNothing);
    await show(activity(null, now.add(const Duration(minutes: 10))));
    expect(freshBadge, findsNothing);
    expect(find.text('截止 ${formatCampusRelative(now.add(const Duration(minutes: 10)).toIso8601String())}'), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('本机已有账号时不同意新版说明就退出工具，不联网', (tester) async {
    usePhoneScreen(tester);
    await tester.runAsync(() async => (await runtime.service<ChaoxingService>(ChaoxingService.serviceId)).accounts
        .signIn(phoneNumber: '13800138000', password: 'myPassword123'));
    final callsBefore = fake.calls.length;
    await tester.pumpWidget(
      MaterialApp(
        theme: campusTheme(),
        home: Builder(
          builder: (context) => Scaffold(
            body: Center(
              child: TextButton(
                onPressed: () => Navigator.of(context).push<void>(MaterialPageRoute(builder: (_) => ChaoxingPage(runtime: runtime))),
                child: const Text('打开'),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('打开'));
    await tester.pump();
    await waitUntil(tester, () => find.text('学习通签到的说明更新了').evaluate().isNotEmpty);
    // 第 5 版起写明在本机读本应用课表，不再说「与教务账号无关」；第 6 版地图写网页版高德与系统定位，不再说高德 SDK。
    expect(find.textContaining('在本机读本应用里当前教务账号的课表'), findsOneWidget);
    expect(find.textContaining('本功能与教务账号无关'), findsNothing);
    expect(find.textContaining('网页版高德地图'), findsOneWidget);
    expect(find.textContaining('高德 SDK'), findsNothing);
    await tester.tap(find.widgetWithText(TextButton, '取消'));
    await tester.pump();
    await waitUntil(tester, () => find.byType(ChaoxingPage).evaluate().isEmpty);
    expect(fake.calls.skip(callsBefore), isEmpty);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('百宝箱首页清除学习通数据：左滑只揭示入口（读屏菜单里也有），取消不动；确认后删库、删凭据、撤同意', (tester) async {
    usePhoneScreen(tester);
    await tester.pumpWidget(MaterialApp(theme: campusTheme(), home: ChaoxingPage(runtime: runtime)));
    await login(tester);
    await tester.pumpWidget(const SizedBox());
    final service = await runtime.service<ChaoxingService>(ChaoxingService.serviceId);
    final vault = service.accounts.vault as MemoryChaoxingVault;
    final database = File(path.join(fixture.directory.path, 'chaoxing.db'));
    expect(vault.passwords, isNotEmpty);
    expect(database.existsSync(), isTrue);
    expect(await tester.runAsync(() => fixture.store.consent(chaoxingConsentService, chaoxingConsentVersion)), isTrue);

    await tester.pumpWidget(MaterialApp(theme: campusTheme(), home: ToolboxPage(runtime: runtime)));
    await tester.pumpAndSettle();
    // 卡片右侧不再有⋯；左滑只揭示「清除数据」，点了先确认；取消什么都不删。
    expect(find.byTooltip('清除数据'), findsNothing);
    await tester.drag(find.text('学习通签到'), const Offset(-260, 0));
    await tester.pumpAndSettle();
    await tester.tap(find.text('清除数据'));
    await tester.pumpAndSettle();
    expect(find.text('清除学习通签到的数据？'), findsOneWidget);
    expect(find.textContaining('学习通账号、密码、收藏位置与设置'), findsOneWidget);
    await tester.tap(find.widgetWithText(TextButton, '取消'));
    await tester.pumpAndSettle();
    expect(vault.passwords, isNotEmpty);
    expect(database.existsSync(), isTrue);

    // 读屏用户经卡片的读屏操作菜单进同一个确认；确认后清掉本工具在本机的全部数据。
    final semantics = tester.ensureSemantics();
    final node = tester.getSemantics(find.text('学习通签到'));
    node.owner!.performAction(node.id, SemanticsAction.customAction, CustomSemanticsAction.getIdentifier(const CustomSemanticsAction(label: '清除数据')));
    semantics.dispose();
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(FilledButton, '清除'));
    await waitUntil(tester, () => find.text('已清除学习通签到的数据').evaluate().isNotEmpty);
    expect(vault.passwords, isEmpty);
    expect(vault.cookies, isEmpty);
    expect(database.existsSync(), isFalse);
    expect(await tester.runAsync(() => fixture.store.consent(chaoxingConsentService, chaoxingConsentVersion)), isFalse);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('人脸照片保存到下载目录走一次性导出，文件名用 objectId 的摘要且按名幂等', (tester) async {
    final publisher = FakePublisher();
    final controller = ChaoxingController(
      accounts: ChaoxingAccounts(
        store: store,
        vault: MemoryChaoxingVault(),
        transport: (cookies) => ChaoxingHttp(client: fake.client(), cookies: cookies),
      ),
      filePublisher: () => publisher,
      temporaryDirectory: () async => Directory.systemTemp,
    );
    await tester.runAsync(() => controller.signIn('13800138000', 'myPassword123'));

    // objectId 是学习通云盘给的外部输入：文件名只用它的 md5 前 12 位，不安全字符进不了文件名，
    // 过滤或截断后会撞名的两张照片（以前都变成 faceobj1）也各是各的名字。
    final uri = await tester.runAsync(() => controller.faces.saveFaceImage('face/obj:1'));
    final expected = '人脸照片-${chaoxingMd5('face/obj:1').substring(0, 12)}.jpg';
    expect(Uri.decodeComponent(uri.toString()), 'content://media/external/$expected');
    expect(publisher.externalFilename, expected);
    final other = await tester.runAsync(() => controller.faces.saveFaceImage('face:obj/1'));
    expect(other.toString(), isNot(uri.toString()));

    // 同一张照片重复保存：原生按文件名幂等，直接拿回同一个地址。
    final again = await tester.runAsync(() => controller.faces.saveFaceImage('face/obj:1'));
    expect(again.toString(), uri.toString());
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('切换账号弹层：选中行自带透明 Material，向上滚出视口时着色框不溢出盖住固定标题栏', (tester) async {
    tester.view.physicalSize = const Size(400, 480);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.runAsync(() async {
      await fixture.store.grantConsent(chaoxingConsentService, chaoxingConsentVersion);
      final accounts = (await runtime.service<ChaoxingService>(ChaoxingService.serviceId)).accounts;
      await accounts.signIn(phoneNumber: '13800138000', password: 'myPassword123');
      for (var i = 1; i <= 7; i++) {
        await fake.addUser('1380013800$i', 'myPassword123', name: '测试账号$i');
        await accounts.signIn(phoneNumber: '1380013800$i', password: 'myPassword123');
      }
    });
    final boundaryKey = GlobalKey();
    await tester.pumpWidget(
      RepaintBoundary(
        key: boundaryKey,
        child: MaterialApp(theme: campusTheme(), home: ChaoxingPage(runtime: runtime)),
      ),
    );
    await waitUntil(tester, () => find.byTooltip('账号操作').evaluate().isNotEmpty);
    await tester.tap(find.byTooltip('账号操作'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('切换账号'));
    await tester.pumpAndSettle();

    final sheetList = find.descendant(of: find.byType(CampusSheetPanel), matching: find.byType(ListView));
    expect(sheetList, findsOneWidget);
    final tiles = find.descendant(of: sheetList, matching: find.byType(ListTile));
    expect(tiles, findsWidgets);
    for (final element in tiles.evaluate()) {
      // 每行 ListTile 在 ListView 内自带透明 Material，InkDecoration 必须画在视口裁剪之内。
      final innerMaterial = find.ancestor(of: find.byElementPredicate((e) => e == element), matching: find.byWidgetPredicate((w) => w is Material && w.type == MaterialType.transparency));
      expect(find.descendant(of: sheetList, matching: innerMaterial), findsAtLeastNWidgets(1));
    }

    // 采样标题栏「切换账号」上方区域的像素，确认当前选中行向上滚到标题栏背后时没有任何 surfaceSelected 蓝色溢出。
    expect(tester.widget<ListTile>(tiles.first).selected, isTrue);
    final headerRect = tester.getRect(find.text('切换账号'));
    final firstTileRect = tester.getRect(tiles.first);
    final selectedColor = CampusPalette.values.first.surfaceSelected;
    bool matchesSelected(int r, int g, int b) =>
        (r - (selectedColor.r * 255).round()).abs() <= 14 &&
        (g - (selectedColor.g * 255).round()).abs() <= 14 &&
        (b - (selectedColor.b * 255).round()).abs() <= 14;

    final boundary = boundaryKey.currentContext!.findRenderObject()! as RenderRepaintBoundary;
    Future<ByteData> capture() async => (await tester.runAsync(() async {
      final image = await boundary.toImage(pixelRatio: 1);
      final data = await image.toByteData(format: ui.ImageByteFormat.rawRgba);
      image.dispose();
      return data!;
    }))!;
    final width = boundary.size.width.round();
    int countSelectedRow(ByteData data, int y, int xStart, int xEnd) {
      var hits = 0;
      for (var x = xStart; x < xEnd; x++) {
        final offset = (y * width + x) * 4;
        if (matchesSelected(data.getUint8(offset), data.getUint8(offset + 1), data.getUint8(offset + 2))) hits++;
      }
      return hits;
    }

    // 滚动前先确认第一行本身确实绘出了 surfaceSelected 着色框（验证采样器有效，不是空通过）。
    final beforeBytes = await capture();
    expect(
      countSelectedRow(beforeBytes, (firstTileRect.top + 8).round(), (firstTileRect.left + 24).round(), (firstTileRect.right - 24).round()),
      greaterThan(20),
      reason: '选中行自身应正常绘出 surfaceSelected 着色框',
    );

    final listWidget = tester.widget<ListView>(sheetList);
    expect(listWidget.shrinkWrap, isTrue);
    await tester.drag(sheetList, const Offset(0, -40));
    await tester.pumpAndSettle();
    final scroll = tester.state<ScrollableState>(find.descendant(of: sheetList, matching: find.byType(Scrollable))).position;
    expect(scroll.pixels, greaterThan(15), reason: '列表已确实向上滚动使选中行进入标题栏背后');

    final afterBytes = await capture();
    // 在标题栏空白区逐像素检查，修复前整条蓝框会直接穿透视口横穿这里。
    final bleedPixels = countSelectedRow(afterBytes, (headerRect.top + headerRect.height / 2).round(), (headerRect.left + 120).round(), (headerRect.right - 20).round());
    expect(bleedPixels, 0, reason: '选中行的 surfaceSelected 蓝色背景不得穿透 ListView 视口盖住固定标题栏');
    await tester.pumpWidget(const SizedBox());
  });
}
