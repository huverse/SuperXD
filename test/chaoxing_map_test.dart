import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:permission_handler/permission_handler.dart';
import 'package:webview_flutter/webview_flutter.dart';

import 'package:superxd/domain/campus_platform.dart';
import 'package:superxd/domain/china_coordinates.dart';
import 'package:superxd/theme/campus_theme.dart';
import 'package:superxd/theme/campus_transitions.dart';
import 'package:superxd/toolbox/chaoxing/chaoxing_location.dart';
import 'package:superxd/toolbox/chaoxing/chaoxing_map_page.dart';
import 'package:superxd/toolbox/chaoxing/chaoxing_map_view.dart';
import 'package:superxd/toolbox/chaoxing/chaoxing_web_map.dart';

// 选点页经地图端口（chaoxing_map_view.dart）操作地图：这里注入假地图，记下页面交给它的标记、范围圈、平面卫星与定位请求，
// 由用例代地图回报点按、定位结果与加载状态。定位权限与系统定位开关走 permission_handler 的方法通道，打开系统定位设置走本应用的原生通道，都由用例回答。
// 网页版地图本身（内嵌网页里的高德 JS API）在测试里跑不起来，只测它的纯逻辑：网页消息的校验、导航拦截、页面填参与内置页面的安全设置。

const _permissions = MethodChannel('flutter.baseflow.com/permissions/methods');
const _locationSettings = MethodChannel('superxd/location_settings');

class _Device {
  bool serviceOn = true;
  int settingsOpened = 0;
}

class _FakeEngine implements ChaoxingMapEngine {
  _FakeEngine(this.listener, this.center, this.zoom);
  final ChaoxingMapListener listener;
  final ChaoxingMapPoint center;
  final double zoom;
  ChaoxingMapPoint? marker;
  ChaoxingMapRange? range;
  bool satellite = false;
  int rangeUpdates = 0;
  int locateCalls = 0;
  int cancelLocateCalls = 0;
  int reloads = 0;
  bool disposed = false;
  final cameraMoves = <ChaoxingMapPoint>[];
  String? approval;

  @override
  final Widget view = const SizedBox.expand(key: Key('fake-map'));

  @override
  void setMarker(ChaoxingMapPoint? point) => marker = point;

  @override
  void setRange(ChaoxingMapRange? value) {
    range = value;
    rangeUpdates++;
  }

  @override
  void setSatellite(bool value) => satellite = value;

  @override
  void locate() => locateCalls++;

  @override
  void cancelLocate() => cancelLocateCalls++;

  @override
  void moveCamera(ChaoxingMapPoint target, double zoom) => cameraMoves.add(target);

  @override
  String? get satelliteApproval => approval;

  @override
  void reload() {
    reloads++;
    listener.onStatus(ChaoxingMapStatus.loading);
  }

  @override
  void dispose() => disposed = true;
}

class _FakeMaps implements ChaoxingMapBackend {
  _FakeEngine? last;

  _FakeEngine get engine => last!;

  @override
  ChaoxingMapEngine open({required ChaoxingMapPoint center, required double zoom, required Color background, required ChaoxingMapListener listener}) =>
      last = _FakeEngine(listener, center, zoom);
}

const ChaoxingMapPoint _school = (latitude: 36.67, longitude: 117.35);

ChaoxingMapFix _fix(double latitude, double accuracy) => (point: (latitude: latitude, longitude: 117.35), accuracy: accuracy);

void _answerDevice(WidgetTester tester, _Device device) {
  final messenger = tester.binding.defaultBinaryMessenger;
  messenger.setMockMethodCallHandler(_permissions, (call) async => switch (call.method) {
    'requestPermissions' => {for (final permission in call.arguments as List) permission: 1},
    'checkServiceStatus' => device.serviceOn ? 1 : 0,
    _ => null,
  });
  messenger.setMockMethodCallHandler(_locationSettings, (call) async {
    device.settingsOpened++;
    return null;
  });
  addTearDown(() {
    messenger.setMockMethodCallHandler(_permissions, null);
    messenger.setMockMethodCallHandler(_locationSettings, null);
  });
}

Future<ValueNotifier<ChaoxingLocation?>> _pumpMap(WidgetTester tester, _Device device, _FakeMaps maps, {ChaoxingLocation? selected, double textScale = 1}) async {
  _answerDevice(tester, device);
  final value = ValueNotifier<ChaoxingLocation?>(selected);
  await tester.pumpWidget(
    MaterialApp(
      theme: campusTheme(),
      builder: (context, child) => MediaQuery(data: MediaQuery.of(context).copyWith(textScaler: TextScaler.linear(textScale)), child: child!),
      home: Scaffold(
        body: ValueListenableBuilder(
          valueListenable: value,
          builder: (context, location, _) => ChaoxingInlineMap(selected: location, onPicked: (picked) => value.value = picked, onExpand: null, backend: maps),
        ),
      ),
    ),
  );
  await tester.pump();
  return value;
}

Future<void> _locate(WidgetTester tester, _FakeMaps maps, ChaoxingMapFix fix) async {
  maps.engine.listener.onFix(fix);
  await tester.pump();
}

const _remembered = ChaoxingLocation(latitude: 36.68, longitude: 117.36, address: '知敬楼', system: ChaoxingCoordinateSystem.gcj02);

void main() {
  testWidgets('系统定位关着：地图左上角写明没开并给「去打开」，打开回来第一次定位结果照样选中', (tester) async {
    final device = _Device()..serviceOn = false;
    final maps = _FakeMaps();
    final selected = await _pumpMap(tester, device, maps);
    expect(find.text('手机定位没开'), findsOneWidget);
    expect(find.text('正在定位…'), findsNothing);
    expect(maps.engine.locateCalls, 1, reason: '定位没开也照常开始定位，打开回来就能接着取到');

    await tester.tap(find.byTooltip('定位到我'));
    await tester.pump();
    expect(find.byTooltip('正在定位'), findsNothing, reason: '定位没开时按钮不转圈');
    await tester.tap(find.text('去打开'));
    await tester.pump();
    expect(device.settingsOpened, 1);

    device.serviceOn = true;
    await _locate(tester, maps, _fix(36.67, 550));
    expect(selected.value?.latitude, 36.67);
    expect(selected.value?.system, ChaoxingCoordinateSystem.gcj02);
    expect(find.text('手机定位没开'), findsNothing);
  });

  testWidgets('系统定位关着而已有选中的位置：平时不提示，点了定位到我才写明没开', (tester) async {
    final device = _Device()..serviceOn = false;
    // 弹层里地图约 300 宽，大字号下提示与「去打开」也排得下（溢出会让用例报错）。
    tester.view.physicalSize = const Size(900, 2400);
    tester.view.devicePixelRatio = 3;
    addTearDown(tester.view.reset);
    await _pumpMap(tester, device, _FakeMaps(), selected: _remembered, textScale: 1.6);
    expect(find.text('手机定位没开'), findsNothing);
    await tester.tap(find.byTooltip('定位到我'));
    await tester.pump();
    expect(find.text('手机定位没开'), findsOneWidget);
    expect(find.text('去打开'), findsOneWidget);
  });

  testWidgets('定位来的默认选点跟着更准的结果走，点过地图就不再动；标记跟着选中的位置', (tester) async {
    final maps = _FakeMaps();
    final selected = await _pumpMap(tester, _Device(), maps);
    expect(maps.engine.locateCalls, 1, reason: '进位置签到就开始定位');
    expect(maps.engine.marker, isNull);
    expect(find.text('正在定位…'), findsOneWidget);

    await _locate(tester, maps, _fix(36.671, 550));
    expect(selected.value?.latitude, 36.671, reason: '第一次定位结果就是默认选中');
    expect(maps.engine.cameraMoves.last.latitude, 36.671, reason: '镜头跟到定位结果');
    expect(maps.engine.marker?.latitude, 36.671);
    await _locate(tester, maps, _fix(36.672, 30));
    expect(selected.value?.latitude, 36.672, reason: '更准的结果来了就换过去');
    await _locate(tester, maps, _fix(36.673, 40));
    expect(selected.value?.latitude, 36.672, reason: '没更准的不换');

    final moves = maps.engine.cameraMoves.length;
    maps.engine.listener.onTap(_school);
    await tester.pump();
    expect(selected.value?.latitude, _school.latitude);
    expect(maps.engine.cameraMoves, hasLength(moves), reason: '自己点的点不挪镜头，免得点哪儿跳哪儿');
    await _locate(tester, maps, _fix(36.674, 5));
    expect(selected.value?.latitude, _school.latitude, reason: '自己点过地图就以点的为准');
  });

  testWidgets('全屏选点带着签到页已选的位置进来：标记画上、可以直接用；点地图时范围圈不重画；添加收藏不预选', (tester) async {
    _answerDevice(tester, _Device());
    final maps = _FakeMaps();
    await tester.pumpWidget(
      MaterialApp(theme: campusTheme(), home: ChaoxingMapPage(initial: _remembered, rangeCenter: _remembered, rangeMeters: 100, backend: maps)),
    );
    await tester.pump();
    // 以前进来是空的，标记不画、「用这个位置」灰着，要再点一次。
    expect(find.text('已选 36.680000, 117.360000'), findsOneWidget);
    final use = find.ancestor(of: find.text('用这个位置'), matching: find.byWidgetPredicate((widget) => widget is FilledButton));
    expect(tester.widget<FilledButton>(use).enabled, isTrue);
    expect(maps.engine.marker, (latitude: 36.68, longitude: 117.36));
    expect(maps.engine.range?.meters, 100);
    expect(maps.engine.range?.center, (latitude: 36.68, longitude: 117.36));
    expect(maps.engine.rangeUpdates, 1);
    expect(maps.engine.locateCalls, 0, reason: '全屏页不自动定位');
    maps.engine.listener.onTap(_school);
    await tester.pump();
    expect(find.text('已选 36.670000, 117.350000'), findsOneWidget);
    expect(maps.engine.marker, _school);
    expect(maps.engine.rangeUpdates, 1, reason: '范围圈按内容比较，点地图不重画（重画会闪）');

    await tester.pumpWidget(const SizedBox());
    expect(maps.engine.disposed, isTrue, reason: '离开页面时关掉地图');

    await tester.pumpWidget(MaterialApp(theme: campusTheme(), home: ChaoxingMapPage(initial: _remembered, favorite: true, backend: maps)));
    await tester.pump();
    expect(find.text('在教室的位置点一下地图'), findsOneWidget);
    expect(maps.engine.marker, isNull);
    expect(maps.engine.center, (latitude: 36.68, longitude: 117.36), reason: '最近的收藏只当镜头起点');
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('跟随最多 30 秒；外面换了位置（选收藏）也不再跟', (tester) async {
    final maps = _FakeMaps();
    final selected = await _pumpMap(tester, _Device(), maps);
    await _locate(tester, maps, _fix(36.671, 550));
    await tester.pump(const Duration(seconds: 31));
    await _locate(tester, maps, _fix(36.672, 10));
    expect(selected.value?.latitude, 36.671, reason: '过了跟随窗口不再换');

    // 点「定位到我」重新开始跟随：先用手上的结果选中，再来更准的接着换。
    await tester.tap(find.byTooltip('定位到我'));
    await tester.pump();
    expect(selected.value?.latitude, 36.672);
    await _locate(tester, maps, _fix(36.673, 8));
    expect(selected.value?.latitude, 36.673);
    const favorite = ChaoxingLocation(latitude: 36.68, longitude: 117.36, address: '知敬楼', system: ChaoxingCoordinateSystem.gcj02);
    selected.value = favorite;
    await tester.pump();
    expect(maps.engine.cameraMoves.last, (latitude: 36.68, longitude: 117.36), reason: '选了收藏镜头跟过去');
    await _locate(tester, maps, _fix(36.675, 5));
    expect(selected.value, favorite, reason: '选了收藏就以收藏为准');
  });

  testWidgets('已经有选中的位置（这门课上次用的）时不拿定位结果覆盖', (tester) async {
    final maps = _FakeMaps();
    final selected = await _pumpMap(tester, _Device(), maps, selected: _remembered);
    expect(maps.engine.center, (latitude: 36.68, longitude: 117.36), reason: '镜头从选中的位置开始');
    await _locate(tester, maps, _fix(36.671, 550));
    await _locate(tester, maps, _fix(36.672, 10));
    expect(selected.value, _remembered);
  });

  testWidgets('地图没加载出来：正中写明并给「重试」，重试时提示收起', (tester) async {
    final maps = _FakeMaps();
    await _pumpMap(tester, _Device(), maps);
    expect(find.text('正在定位…'), findsOneWidget);
    maps.engine.listener.onStatus(ChaoxingMapStatus.failed);
    await tester.pump();
    expect(find.text('地图没加载出来'), findsOneWidget);
    expect(find.text('正在定位…'), findsNothing, reason: '地图都没出来，不写「正在定位」「点一下地图」');
    await tester.tap(find.text('重试'));
    await tester.pump();
    expect(maps.engine.reloads, 1);
    expect(find.text('地图没加载出来'), findsNothing);
    expect(find.text('正在定位…'), findsOneWidget);
  });

  testWidgets('平面卫星切换交给地图，卫星图画好后标出审图号', (tester) async {
    final maps = _FakeMaps();
    await _pumpMap(tester, _Device(), maps);
    maps.engine.approval = 'GS(2025)1807';
    maps.engine.listener.onStatus(ChaoxingMapStatus.ready);
    await tester.pump();
    expect(find.text('GS(2025)1807'), findsNothing, reason: '平面图不标');
    await tester.tap(find.byTooltip('卫星地图'));
    await tester.pump();
    expect(maps.engine.satellite, isTrue);
    expect(find.text('GS(2025)1807'), findsOneWidget);
    await tester.tap(find.byTooltip('平面地图'));
    await tester.pump();
    expect(maps.engine.satellite, isFalse);
    expect(find.text('GS(2025)1807'), findsNothing);
  });

  group('网页版地图', () {
    test('网页消息按外部输入逐项校验，对不上的整条丢掉', () {
      expect(chaoxingMapMessage('{"type":"tap","latitude":36.67,"longitude":117.35}'), isA<ChaoxingMapTapped>().having((message) => message.point, 'point', (latitude: 36.67, longitude: 117.35)));
      expect(chaoxingMapMessage('{"type":"tap","latitude":91,"longitude":117.35}'), isNull);
      expect(chaoxingMapMessage('{"type":"tap","latitude":36.67,"longitude":-181}'), isNull);
      expect(chaoxingMapMessage('{"type":"tap","latitude":"36.67","longitude":117.35}'), isNull);
      expect(chaoxingMapMessage('{"type":"tap","latitude":36.67}'), isNull);
      expect(
        chaoxingMapMessage('{"type":"located","latitude":36.67,"longitude":117.35,"accuracy":550}'),
        isA<ChaoxingMapLocated>().having((message) => message.accuracy, 'accuracy', 550),
      );
      expect(chaoxingMapMessage('{"type":"located","latitude":36.67,"longitude":117.35,"accuracy":-1}'), isNull);
      expect(chaoxingMapMessage('{"type":"located","latitude":36.67,"longitude":117.35,"accuracy":1e9}'), isNull);
      expect(chaoxingMapMessage('{"type":"located","latitude":36.67,"longitude":117.35}'), isNull);
      expect(chaoxingMapMessage('{"type":"ready","approval":"GS(2025)1807"}'), isA<ChaoxingMapReady>().having((message) => message.approval, 'approval', 'GS(2025)1807'));
      expect(chaoxingMapMessage('{"type":"ready","approval":null}'), isA<ChaoxingMapReady>().having((message) => message.approval, 'approval', isNull));
      expect(chaoxingMapMessage('{"type":"ready","approval":"<b>GS</b>"}'), isNull);
      expect(chaoxingMapMessage('{"type":"ready","approval":"${'号' * 41}"}'), isNull);
      for (final reason in ['script', 'key', 'init']) {
        expect(chaoxingMapMessage('{"type":"failed","reason":"$reason"}'), isA<ChaoxingMapFailed>().having((message) => message.reason, 'reason', reason));
      }
      expect(chaoxingMapMessage('{"type":"failed","reason":"other"}'), isNull);
      expect(chaoxingMapMessage('{"type":"locateFailed","code":1}'), isA<ChaoxingMapLocateFailed>());
      expect(chaoxingMapMessage('{"type":"locateFailed","code":4}'), isNull);
      expect(chaoxingMapMessage('{"type":"locateFailed","code":1.5}'), isNull);
      expect(chaoxingMapMessage('{"type":"blocked","host":"g.alicdn.com"}'), isA<ChaoxingMapBlocked>().having((message) => message.host, 'host', 'g.alicdn.com'));
      expect(chaoxingMapMessage('{"type":"blocked","host":"a.com/?key=1"}'), isNull);
      expect(chaoxingMapMessage('{"type":"navigate","url":"https://example.com"}'), isNull);
      expect(chaoxingMapMessage('[1,2]'), isNull);
      expect(chaoxingMapMessage('not json'), isNull);
      expect(chaoxingMapMessage('{"type":"tap","latitude":36.67,"longitude":117.35,"pad":"${'x' * 600}"}'), isNull, reason: '超长的整条丢掉');
    });

    test('主框架只许停在内置页', () {
      expect(chaoxingMapNavigation(chaoxingMapPageUrl), NavigationDecision.navigate);
      expect(chaoxingMapNavigation('$chaoxingMapPageUrl#top'), NavigationDecision.navigate);
      for (final url in [
        'http://localhost/superxd/chaoxing_map.html',
        'https://localhost/superxd/other.html',
        'https://localhost.evil.com/superxd/chaoxing_map.html',
        'https://webapi.amap.com/maps?v=2.0',
        'https://www.amap.com/',
        'amapuri://route/plan',
        'intent://open#Intent;end',
        'about:blank',
        'javascript:alert(1)',
      ]) {
        expect(chaoxingMapNavigation(url), NavigationDecision.prevent, reason: url);
      }
    });

    test('页面填参：key、密钥、镜头与底色进 JSON，< 转义，占位不唯一就报错', () {
      const template = '<script>var config = /*CONFIG*/null;</script>';
      final html = chaoxingMapHtml(
        template,
        key: 'k</script><script>alert(1)',
        secret: 'secret',
        center: (latitude: 36.67, longitude: 117.35),
        zoom: 17,
        background: const Color(0xFF102030),
      );
      expect('</script>'.allMatches(html), hasLength(1), reason: 'key 里的 </script> 不能提前结束脚本');
      final json = html.substring('<script>var config = '.length, html.length - ';</script>'.length);
      expect(jsonDecode(json), {'key': 'k</script><script>alert(1)', 'secret': 'secret', 'center': [36.67, 117.35], 'zoom': 17, 'background': '#102030'});
      expect(() => chaoxingMapHtml('<script></script>', key: 'k', secret: 's', center: (latitude: 0, longitude: 0), zoom: 4, background: const Color(0xFFFFFFFF)), throwsStateError);
      expect(
        () => chaoxingMapHtml('/*CONFIG*/null /*CONFIG*/null', key: 'k', secret: 's', center: (latitude: 0, longitude: 0), zoom: 4, background: const Color(0xFFFFFFFF)),
        throwsStateError,
      );
    });

    test('内置页面：只许高德的域名，安全密钥在加载脚本之前设置，不画精度圈', () {
      final html = File('assets/chaoxing_map/map.html').readAsStringSync();
      expect(File('pubspec.yaml').readAsStringSync(), contains('    - assets/chaoxing_map/\n'));
      expect('/*CONFIG*/null'.allMatches(html), hasLength(1));
      final policy = RegExp(r'http-equiv="Content-Security-Policy" content="([^"]+)"').firstMatch(html)!.group(1)!;
      final directives = {for (final part in policy.split(';').map((part) => part.trim().split(' '))) part.first: part.skip(1).toSet()};
      expect(directives['default-src'], {"'none'"});
      const allowed = {"'unsafe-inline'", "'unsafe-eval'", 'data:', 'blob:', 'https://*.amap.com', 'https://*.is.autonavi.com'};
      for (final MapEntry(:key, :value) in directives.entries) {
        expect(allowed.containsAll(value) || value.contains("'none'"), isTrue, reason: '$key 放行了 ${value.difference(allowed)}');
      }
      expect(directives.keys, isNot(contains('frame-src')));
      final secret = html.indexOf('window._AMapSecurityConfig = { securityJsCode: config.secret }');
      final loader = html.indexOf("'https://webapi.amap.com/maps?v=2.0&key='");
      final append = html.indexOf('document.head.appendChild(script)');
      expect(secret, greaterThan(0));
      expect(loader, greaterThan(secret));
      expect(append, greaterThan(loader));
      expect('new AMap.Circle('.allMatches(html), hasLength(1), reason: '只有签到范围圈，定位不画精度圈');
      expect('watchPosition('.allMatches(html), hasLength(1), reason: '只在应用要定位时才取位置');
      expect(html, isNot(contains('AMap.Geolocation')), reason: '定位不经高德，位置不发给高德');
    });
  });

  group('鸿蒙原生定位', () {
    const locationChannel = MethodChannel('superxd/location');

    test('chaoxingOhosFix 校验边界并将 WGS-84 换算为 GCJ-02', () {
      final fix = chaoxingOhosFix({'latitude': 34.231, 'longitude': 108.918, 'accuracy': 15.5});
      final expected = wgs84ToGcj02(34.231, 108.918);
      expect(fix, isNotNull);
      expect(fix!.point.latitude, closeTo(expected.latitude, 1e-9));
      expect(fix.point.longitude, closeTo(expected.longitude, 1e-9));
      expect(fix.accuracy, 15.5);

      final missingAccuracy = chaoxingOhosFix({'latitude': 34.231, 'longitude': 108.918});
      expect(missingAccuracy?.accuracy, 0);

      expect(chaoxingOhosFix(null), isNull);
      expect(chaoxingOhosFix({'latitude': 91.0, 'longitude': 108.918}), isNull);
      expect(chaoxingOhosFix({'latitude': 34.231, 'longitude': -181.0}), isNull);
      expect(chaoxingOhosFix({'latitude': double.nan, 'longitude': 108.918}), isNull);
      expect(chaoxingOhosFix({'latitude': 34.231, 'longitude': 108.918, 'accuracy': -1.0}), isNull);
      expect(chaoxingOhosFix({'latitude': 34.231, 'longitude': 108.918, 'accuracy': 1e9}), isNull);
    });

    testWidgets('先快速定位，粗定位时再补一次高精度细化；已足够准时不重复请求', (tester) async {
      final calls = <Map<Object?, Object?>>[];
      final fixes = <ChaoxingMapFix>[];
      final messenger = tester.binding.defaultBinaryMessenger;
      messenger.setMockMethodCallHandler(locationChannel, (call) async {
        expect(call.method, 'current');
        final args = (call.arguments as Map<Object?, Object?>?) ?? const {};
        calls.add(args);
        if (calls.length == 1) return {'latitude': 34.231, 'longitude': 108.918, 'accuracy': 180.0};
        return {'latitude': 34.232, 'longitude': 108.919, 'accuracy': 8.0};
      });
      addTearDown(() => messenger.setMockMethodCallHandler(locationChannel, null));

      final locator = ChaoxingOhosLocator(onFix: fixes.add, channel: locationChannel);
      addTearDown(locator.dispose);
      await locator.start();
      expect(calls.map((arg) => arg['priority']), ['speed', 'accuracy']);
      expect(fixes.map((fix) => fix.accuracy), [180.0, 8.0]);

      // 已有高精度结果时回前台不再重复发定位请求。
      locator.onResumed();
      await tester.pump();
      expect(calls, hasLength(2));

      // 首帧精度已足够好（<= 20m）时不再发起二次高精度请求。
      calls.clear();
      fixes.clear();
      messenger.setMockMethodCallHandler(locationChannel, (call) async {
        calls.add((call.arguments as Map<Object?, Object?>?) ?? const {});
        return {'latitude': 34.232, 'longitude': 108.919, 'accuracy': 12.0};
      });
      final fast = ChaoxingOhosLocator(onFix: fixes.add, channel: locationChannel);
      addTearDown(fast.dispose);
      await fast.start();
      expect(calls.map((arg) => arg['priority']), ['speed']);
      expect(fixes.map((fix) => fix.accuracy), [12.0]);
    });

    testWidgets('定位关着失败时不发二次请求，回前台重取成功；销毁后丢弃迟到结果', (tester) async {
      final calls = <String>[];
      final fixes = <ChaoxingMapFix>[];
      var enabled = false;
      Completer<Map<String, Object>>? pending;
      final messenger = tester.binding.defaultBinaryMessenger;
      messenger.setMockMethodCallHandler(locationChannel, (call) async {
        calls.add(((call.arguments as Map<Object?, Object?>?)?['priority'] as String?) ?? '');
        if (pending != null) return pending.future;
        if (!enabled) throw PlatformException(code: 'disabled', message: '系统定位开关未开启');
        return {'latitude': 34.231, 'longitude': 108.918, 'accuracy': 10.0};
      });
      addTearDown(() => messenger.setMockMethodCallHandler(locationChannel, null));

      final locator = ChaoxingOhosLocator(onFix: fixes.add, channel: locationChannel);
      await locator.start();
      expect(calls, ['speed']);
      expect(fixes, isEmpty);

      enabled = true;
      locator.onResumed();
      await tester.pump();
      expect(calls, ['speed', 'speed']);
      expect(fixes, hasLength(1));

      // 在途期间再次 start 不叠加请求；销毁后迟到回复丢弃。
      calls.clear();
      fixes.clear();
      pending = Completer<Map<String, Object>>();
      final second = ChaoxingOhosLocator(onFix: fixes.add, channel: locationChannel);
      unawaited(second.start());
      unawaited(second.start());
      await tester.pump();
      expect(calls, ['speed']);
      second.dispose();
      pending.complete({'latitude': 34.231, 'longitude': 108.918, 'accuracy': 10.0});
      await tester.pump();
      expect(fixes, isEmpty);
    });

    testWidgets('鸿蒙选点页申请精确位置权限，用户仅给模糊位置时仍允许定位', (tester) async {
      debugCampusOsOverride = CampusOs.ohos;
      addTearDown(() => debugCampusOsOverride = null);
      final requested = <int>[];
      final checked = <int>[];
      final messenger = tester.binding.defaultBinaryMessenger;
      messenger.setMockMethodCallHandler(_permissions, (call) async {
        if (call.method == 'requestPermissions') {
          final permissions = (call.arguments as List).cast<int>();
          requested.addAll(permissions);
          // 模拟用户关闭「精确位置」、只给了模糊位置：location(3) 返回 denied(0)。
          return {for (final p in permissions) p: 0};
        }
        if (call.method == 'checkPermissionStatus') {
          final permission = call.arguments as int;
          checked.add(permission);
          return permission == Permission.locationWhenInUse.value ? 1 : 0;
        }
        if (call.method == 'checkServiceStatus') return 1;
        return null;
      });
      addTearDown(() => messenger.setMockMethodCallHandler(_permissions, null));

      final maps = _FakeMaps();
      await tester.pumpWidget(
        MaterialApp(
          theme: campusTheme(),
          home: Scaffold(body: ChaoxingInlineMap(selected: null, onPicked: (_) {}, onExpand: null, backend: maps)),
        ),
      );
      await tester.pump();
      await tester.pump();
      expect(requested, [Permission.location.value]);
      expect(checked, [Permission.locationWhenInUse.value]);
      expect(maps.engine.locateCalls, 1);
    });

    testWidgets('B-01: 首次高精度成功后，鸿蒙主动点击「定位到我」重新发起定位并更新选点', (tester) async {
      debugCampusOsOverride = CampusOs.ohos;
      addTearDown(() => debugCampusOsOverride = null);
      final device = _Device();
      final maps = _FakeMaps();
      final value = await _pumpMap(tester, device, maps);
      expect(maps.engine.locateCalls, 1);

      maps.engine.listener.onFix(_fix(36.6701, 10));
      await tester.pump();
      expect(value.value?.latitude, closeTo(36.6701, 1e-6));

      // 用户移动后点击「定位到我」：不复用旧缓存，必须重新触发 locate()。
      await tester.tap(find.byTooltip('定位到我'));
      await tester.pump();
      expect(maps.engine.locateCalls, 2);

      maps.engine.listener.onFix(_fix(36.6799, 9));
      await tester.pump();
      expect(value.value?.latitude, closeTo(36.6799, 1e-6));
    });

    testWidgets('B-02: 已有高精度结果后新一轮遇定位关闭，恢复前台重取；在途恢复不丢；后台不追发细化', (tester) async {
      final calls = <String>[];
      final fixes = <ChaoxingMapFix>[];
      final failures = <String>[];
      var mode = 'precise_a';
      Completer<Map<String, Object>>? pending;
      final messenger = tester.binding.defaultBinaryMessenger;
      messenger.setMockMethodCallHandler(locationChannel, (call) async {
        final priority = ((call.arguments as Map<Object?, Object?>?)?['priority'] as String?) ?? '';
        calls.add(priority);
        if (pending != null) return pending.future;
        switch (mode) {
          case 'precise_a':
            return {'latitude': 34.231, 'longitude': 108.918, 'accuracy': 10.0};
          case 'disabled':
            throw PlatformException(code: 'disabled', message: '系统定位开关未开启');
          case 'precise_b':
            return {'latitude': 34.239, 'longitude': 108.925, 'accuracy': 9.0};
          case 'coarse':
            return {'latitude': 34.235, 'longitude': 108.920, 'accuracy': 180.0};
        }
        return {'latitude': 34.231, 'longitude': 108.918, 'accuracy': 10.0};
      });
      addTearDown(() => messenger.setMockMethodCallHandler(locationChannel, null));

      final locator = ChaoxingOhosLocator(onFix: fixes.add, onFailed: failures.add, channel: locationChannel);
      addTearDown(locator.dispose);

      // 1) 首轮拿到高精度位置 A。
      await locator.start();
      expect(fixes, hasLength(1));
      expect(failures, isEmpty);

      // 2) 用户主动再定位时定位开关已关闭 → 上报 disabled，之后打开定位并回前台能重取到位置 B。
      mode = 'disabled';
      await locator.start();
      expect(failures, ['disabled']);
      mode = 'precise_b';
      locator.onResumed();
      await tester.pump();
      expect(fixes, hasLength(2));
      expect(fixes.last.accuracy, 9.0);

      // 3) 恢复前台时旧请求仍在途，随后旧请求失败 → 自动补发一轮且不误报失败。
      calls.clear();
      failures.clear();
      pending = Completer<Map<String, Object>>();
      unawaited(locator.start());
      await tester.pump();
      expect(calls, ['speed']);
      locator.onBackgrounded();
      locator.onResumed();
      final oldPending = pending;
      pending = null;
      mode = 'precise_b';
      oldPending.completeError(PlatformException(code: 'disabled', message: 'off'));
      await tester.pump();
      await tester.pump();
      expect(failures, isEmpty);
      expect(calls, ['speed', 'speed']);
      expect(fixes, hasLength(3));

      // 4) 切到后台后首次粗定位返回 → 后台不追发 accuracy 细化，回前台后再补。
      calls.clear();
      pending = Completer<Map<String, Object>>();
      unawaited(locator.start());
      await tester.pump();
      locator.onBackgrounded();
      final bgPending = pending;
      pending = null;
      bgPending.complete({'latitude': 34.235, 'longitude': 108.920, 'accuracy': 180.0});
      await tester.pump();
      expect(calls, ['speed']);
      mode = 'precise_b';
      locator.onResumed();
      await tester.pump();
      expect(calls, ['speed', 'speed']);
    });

    testWidgets('B-03: 首次未知精度被有效精度替换，较差二次精度被丢弃且选点与定位点保持一致', (tester) async {
      final fixes = <ChaoxingMapFix>[];
      var step = 0;
      final messenger = tester.binding.defaultBinaryMessenger;
      messenger.setMockMethodCallHandler(locationChannel, (call) async {
        step++;
        if (step == 1) return {'latitude': 34.231, 'longitude': 108.918, 'accuracy': 0.0};
        if (step == 2) return {'latitude': 34.232, 'longitude': 108.919, 'accuracy': 8.0};
        if (step == 3) return {'latitude': 34.233, 'longitude': 108.920, 'accuracy': 80.0};
        return {'latitude': 34.234, 'longitude': 108.921, 'accuracy': 300.0};
      });
      addTearDown(() => messenger.setMockMethodCallHandler(locationChannel, null));

      final locator = ChaoxingOhosLocator(onFix: fixes.add, channel: locationChannel);
      addTearDown(locator.dispose);
      // 首次 0（未知）→ 二次 8m：应上报两次。
      await locator.start();
      expect(fixes.map((fix) => fix.accuracy), [0.0, 8.0]);

      // 首次 80m → 二次 300m（更差）：二次结果应被丢弃，只保留首次 80m。
      fixes.clear();
      await locator.start();
      expect(fixes.map((fix) => fix.accuracy), [80.0]);

      // 页面层：首次 0（未知）选中后，跟随窗口内收到 8m 有效精度应更新选点。
      final device = _Device();
      final maps = _FakeMaps();
      final value = await _pumpMap(tester, device, maps);
      maps.engine.listener.onFix(_fix(36.6701, 0));
      await tester.pump();
      expect(value.value?.latitude, closeTo(36.6701, 1e-6));
      maps.engine.listener.onFix(_fix(36.6708, 8));
      await tester.pump();
      expect(value.value?.latitude, closeTo(36.6708, 1e-6));
    });

    testWidgets('B-04 与失败收尾: 鸿蒙两项权限均拒时主动点击给「去设置」（自动申请静默），首步失败结束等待并可重试', (tester) async {
      debugCampusOsOverride = CampusOs.ohos;
      addTearDown(() => debugCampusOsOverride = null);
      var appSettingsOpened = 0;
      var grantPermission = false;
      final messenger = tester.binding.defaultBinaryMessenger;
      messenger.setMockMethodCallHandler(_permissions, (call) async => switch (call.method) {
        'requestPermissions' => {for (final p in call.arguments as List) p: grantPermission ? 1 : 0},
        'checkPermissionStatus' => grantPermission ? 1 : 0,
        'checkServiceStatus' => 1,
        'openAppSettings' => () {
          appSettingsOpened++;
          return true;
        }(),
        _ => null,
      });
      addTearDown(() => messenger.setMockMethodCallHandler(_permissions, null));

      final maps = _FakeMaps();
      await tester.pumpWidget(
        MaterialApp(
          theme: campusTheme(),
          home: Scaffold(body: ChaoxingInlineMap(selected: null, onPicked: (_) {}, onExpand: null, backend: maps)),
        ),
      );
      await tester.pump();
      await tester.pump();
      // 自动申请被拒时保持静默。
      expect(find.text('去设置'), findsNothing);

      // 用户主动点击「定位到我」且精确与模糊位置均不可用 → 弹出「去设置」并能调起应用设置。
      await tester.tap(find.byTooltip('定位到我'));
      await tester.pump();
      expect(find.text('去设置'), findsOneWidget);
      await tester.tap(find.text('去设置'));
      await tester.pump();
      expect(appSettingsOpened, 1);

      // 授权后主动定位首次失败 → 结束转圈并允许立即重试。
      grantPermission = true;
      await tester.tap(find.byTooltip('定位到我'));
      await tester.pump();
      expect(find.byTooltip('正在定位'), findsOneWidget);
      maps.engine.listener.onLocateFailed?.call('unavailable');
      await tester.pump();
      expect(find.byTooltip('正在定位'), findsNothing);
      expect(find.byTooltip('定位到我'), findsOneWidget);
      expect(find.text('点一下地图选签到位置'), findsOneWidget);
      await tester.tap(find.byTooltip('定位到我'));
      await tester.pump();
      expect(maps.engine.locateCalls, 2);
    });

    testWidgets('B-v2-01: 主动点击「定位到我」同步使旧轮细化失效，旧细化不能抢占新选点', (tester) async {
      debugCampusOsOverride = CampusOs.ohos;
      addTearDown(() => debugCampusOsOverride = null);
      final calls = <String>[];
      final pending = <Completer<Map<String, Object>>>[];
      final messenger = tester.binding.defaultBinaryMessenger;
      messenger.setMockMethodCallHandler(locationChannel, (call) {
        calls.add(((call.arguments as Map<Object?, Object?>?)?['priority'] as String?) ?? '');
        final completer = Completer<Map<String, Object>>();
        pending.add(completer);
        return completer.future;
      });
      addTearDown(() => messenger.setMockMethodCallHandler(locationChannel, null));

      final device = _Device();
      final maps = _FakeMaps();
      ChaoxingOhosLocator? locator;
      final backend = _CallbackBackend((listener) {
        final engine = maps.open(center: _school, zoom: 17, background: Colors.white, listener: listener);
        locator = ChaoxingOhosLocator(onFix: listener.onFix, onFailed: listener.onLocateFailed, channel: locationChannel);
        return _LocatorEngine(engine, locator!);
      });
      addTearDown(() => locator?.dispose());

      _answerDevice(tester, device);
      final picked = ValueNotifier<ChaoxingLocation?>(null);
      await tester.pumpWidget(
        MaterialApp(
          theme: campusTheme(),
          home: Scaffold(
            body: ValueListenableBuilder(
              valueListenable: picked,
              builder: (context, selected, _) => ChaoxingInlineMap(
                selected: selected,
                onPicked: (location) => picked.value = location,
                onExpand: null,
                backend: backend,
              ),
            ),
          ),
        ),
      );
      await tester.pump();
      await tester.pump();
      expect(calls, ['speed']);

      // 旧轮快速定位返回粗点（180m），进入高精度细化等待（pending[1]）。
      pending[0].complete({'latitude': 34.231, 'longitude': 108.918, 'accuracy': 180.0});
      await tester.pump();
      expect(calls, ['speed', 'accuracy']);
      final firstSelected = picked.value!;

      // 用户移动后点击「定位到我」，只排空微任务不泵下一帧，在重建前确认新请求已发出并让旧细化 A(8m) 到达。
      await tester.tap(find.byTooltip('定位到我'));
      await tester.idle();
      expect(calls, ['speed', 'accuracy', 'speed']);
      pending[1].complete({'latitude': 34.232, 'longitude': 108.919, 'accuracy': 8.0});
      await tester.idle();
      await tester.pump();
      // 旧轮细化必须被新代次丢弃，不能抢占新选点。
      expect(picked.value!.latitude, closeTo(firstSelected.latitude, 1e-6));

      // 新轮定位返回当前位置 B(12m)，必须成为最终选点。
      final expectedB = wgs84ToGcj02(34.250, 108.950);
      pending[2].complete({'latitude': 34.250, 'longitude': 108.950, 'accuracy': 12.0});
      await tester.pump();
      expect(picked.value!.latitude, closeTo(expectedB.latitude, 1e-6));
      expect(picked.value!.longitude, closeTo(expectedB.longitude, 1e-6));
    });

    testWidgets('B-v2-02: 快速请求在途期间切后台再恢复，若旧快速返粗且细化失败则保留一次恢复补发', (tester) async {
      final calls = <String>[];
      final fixes = <ChaoxingMapFix>[];
      final pending = <Completer<Map<String, Object>>>[];
      final messenger = tester.binding.defaultBinaryMessenger;
      messenger.setMockMethodCallHandler(locationChannel, (call) {
        calls.add(((call.arguments as Map<Object?, Object?>?)?['priority'] as String?) ?? '');
        final completer = Completer<Map<String, Object>>();
        pending.add(completer);
        return completer.future;
      });
      addTearDown(() => messenger.setMockMethodCallHandler(locationChannel, null));

      final locator = ChaoxingOhosLocator(onFix: fixes.add, channel: locationChannel);
      addTearDown(locator.dispose);
      unawaited(locator.start());
      await tester.pump();
      expect(calls, ['speed']);

      // 在途期间切后台再回到前台，登记一次待补发。
      locator.onBackgrounded();
      locator.onResumed();

      // 旧快速请求返回粗定位（180m）→ 继续细化（accuracy）→ 细化失败 → 必须消费一次恢复补发。
      pending[0].complete({'latitude': 34.231, 'longitude': 108.918, 'accuracy': 180.0});
      await tester.pump();
      expect(calls, ['speed', 'accuracy']);
      pending[1].completeError(PlatformException(code: 'unavailable', message: 'timeout'));
      await tester.pump();
      await tester.pump();
      expect(calls, ['speed', 'accuracy', 'speed']);

      // 补发拿到高精度 9m 后彻底收尾，不再循环补发。
      pending[2].complete({'latitude': 34.233, 'longitude': 108.921, 'accuracy': 9.0});
      await tester.pump();
      expect(calls, ['speed', 'accuracy', 'speed']);
      expect(fixes.map((fix) => fix.accuracy), [180.0, 9.0]);
    });

    testWidgets('B-v2-03: 自动恢复返回较差精度时沿用最佳基准不移动蓝点，优于基准才更新', (tester) async {
      final fixes = <ChaoxingMapFix>[];
      var step = 0;
      final messenger = tester.binding.defaultBinaryMessenger;
      messenger.setMockMethodCallHandler(locationChannel, (call) async {
        step++;
        if (step == 1) return {'latitude': 34.231, 'longitude': 108.918, 'accuracy': 80.0};
        if (step == 2) throw PlatformException(code: 'unavailable', message: 'timeout');
        if (step == 3) return {'latitude': 34.240, 'longitude': 108.930, 'accuracy': 300.0};
        if (step == 4) return {'latitude': 34.241, 'longitude': 108.931, 'accuracy': 150.0};
        if (step == 5) return {'latitude': 34.242, 'longitude': 108.932, 'accuracy': 12.0};
        return {'latitude': 34.243, 'longitude': 108.933, 'accuracy': 12.0};
      });
      addTearDown(() => messenger.setMockMethodCallHandler(locationChannel, null));

      final locator = ChaoxingOhosLocator(onFix: fixes.add, channel: locationChannel);
      addTearDown(locator.dispose);
      // 首次取得 A(80m)，细化失败。
      await locator.start();
      expect(fixes.map((fix) => fix.accuracy), [80.0]);

      // 自动恢复返回 B(300m) 与 C(150m) 均劣于 80m：均不发射，蓝点与选点维持 A(80m)。
      locator.onBackgrounded();
      locator.onResumed();
      await tester.pump();
      await tester.pump();
      expect(fixes.map((fix) => fix.accuracy), [80.0]);

      // 再次恢复拿到 D(12m) 优于 80m：立即更新为 D(12m)。
      locator.onBackgrounded();
      locator.onResumed();
      await tester.pump();
      expect(fixes.map((fix) => fix.accuracy), [80.0, 12.0]);
    });

    testWidgets('全屏选点页：鸿蒙原生定位失败结束等待、提示并允许立即重试', (tester) async {
      debugCampusOsOverride = CampusOs.ohos;
      addTearDown(() => debugCampusOsOverride = null);
      final device = _Device();
      final maps = _FakeMaps();
      _answerDevice(tester, device);
      await tester.pumpWidget(MaterialApp(theme: campusTheme(), home: ChaoxingMapPage(backend: maps)));
      await tester.pump();

      await tester.tap(find.byTooltip('定位到我'));
      await tester.pump();
      expect(maps.engine.locateCalls, 1);
      expect(find.byTooltip('正在定位'), findsOneWidget);

      maps.engine.listener.onLocateFailed?.call('unavailable');
      await tester.pump();
      expect(find.byTooltip('正在定位'), findsNothing);
      expect(find.byTooltip('定位到我'), findsOneWidget);
      expect(find.text('暂时取不到当前位置，可以先在地图上点选'), findsOneWidget);

      // 允许立即重试，再遇定位关闭则提示「去打开」。
      await tester.tap(find.byTooltip('定位到我'));
      await tester.pump();
      expect(maps.engine.locateCalls, 2);
      maps.engine.listener.onLocateFailed?.call('disabled');
      await tester.pump();
      expect(find.byTooltip('正在定位'), findsNothing);
      expect(find.text('去打开'), findsOneWidget);
    });

    testWidgets('B-v3-01: 后台期间到达 start() 不发起原生定位，回到前台后再发起', (tester) async {
      final calls = <String>[];
      final fixes = <ChaoxingMapFix>[];
      final messenger = tester.binding.defaultBinaryMessenger;
      messenger.setMockMethodCallHandler(locationChannel, (call) async {
        calls.add(((call.arguments as Map<Object?, Object?>?)?['priority'] as String?) ?? '');
        return {'latitude': 34.231, 'longitude': 108.918, 'accuracy': 11.0};
      });
      addTearDown(() => messenger.setMockMethodCallHandler(locationChannel, null));

      final locator = ChaoxingOhosLocator(onFix: fixes.add, channel: locationChannel);
      addTearDown(locator.dispose);
      locator.onBackgrounded();
      await locator.start();
      await tester.pump();
      expect(calls, isEmpty);
      expect(fixes, isEmpty);

      locator.onResumed();
      await tester.pump();
      expect(calls, ['speed']);
      expect(fixes, hasLength(1));
    });

    testWidgets('B-v3-02: 首次定位在后台失败时不清除默认选点意图，回前台补发成功即默认选中', (tester) async {
      debugCampusOsOverride = CampusOs.ohos;
      addTearDown(() => debugCampusOsOverride = null);
      final pending = <Completer<Map<String, Object>>>[];
      final messenger = tester.binding.defaultBinaryMessenger;
      messenger.setMockMethodCallHandler(locationChannel, (call) {
        final completer = Completer<Map<String, Object>>();
        pending.add(completer);
        return completer.future;
      });
      addTearDown(() => messenger.setMockMethodCallHandler(locationChannel, null));

      final device = _Device();
      final maps = _FakeMaps();
      ChaoxingOhosLocator? locator;
      final backend = _CallbackBackend((listener) {
        final engine = maps.open(center: _school, zoom: 17, background: Colors.white, listener: listener);
        locator = ChaoxingOhosLocator(onFix: listener.onFix, onFailed: listener.onLocateFailed, channel: locationChannel);
        return _LocatorEngine(engine, locator!);
      });
      addTearDown(() => locator?.dispose());

      _answerDevice(tester, device);
      final picked = ValueNotifier<ChaoxingLocation?>(null);
      await tester.pumpWidget(
        MaterialApp(
          theme: campusTheme(),
          home: Scaffold(
            body: ValueListenableBuilder(
              valueListenable: picked,
              builder: (context, selected, _) => ChaoxingInlineMap(
                selected: selected,
                onPicked: (location) => picked.value = location,
                onExpand: null,
                backend: backend,
              ),
            ),
          ),
        ),
      );
      await tester.pump();
      await tester.pump();
      expect(pending, hasLength(1));

      // 切到后台后首次定位失败，再回到前台补发成功。
      locator!.onBackgrounded();
      pending[0].completeError(PlatformException(code: 'unavailable', message: 'bg_fail'));
      await tester.pump();
      expect(picked.value, isNull);

      locator!.onResumed();
      await tester.pump();
      expect(pending, hasLength(2));
      final expected = wgs84ToGcj02(34.236, 108.922);
      pending[1].complete({'latitude': 34.236, 'longitude': 108.922, 'accuracy': 10.0});
      await tester.pump();
      expect(picked.value?.latitude, closeTo(expected.latitude, 1e-6));
      expect(picked.value?.longitude, closeTo(expected.longitude, 1e-6));
    });

    testWidgets('B-v3-03: 主动定位等待期间外面切换收藏，立即结束转圈且 15 秒后不误报定位慢', (tester) async {
      debugCampusOsOverride = CampusOs.ohos;
      addTearDown(() => debugCampusOsOverride = null);
      final device = _Device();
      final maps = _FakeMaps();
      final selected = await _pumpMap(tester, device, maps);
      // 先点「定位到我」进入等待转圈态。
      await tester.tap(find.byTooltip('定位到我'));
      await tester.pump();
      expect(find.byTooltip('正在定位'), findsOneWidget);

      // 外部选择收藏位置：按钮立即停止转圈，超过 15 秒也不弹慢提示。
      selected.value = const ChaoxingLocation(latitude: 36.68, longitude: 117.36, address: '图书馆', system: ChaoxingCoordinateSystem.gcj02);
      await tester.pump();
      expect(find.byTooltip('正在定位'), findsNothing);
      expect(find.byTooltip('定位到我'), findsOneWidget);
      await tester.pump(const Duration(seconds: 16));
      expect(find.text('定位有点慢，可以先在地图上点选'), findsNothing);
    });

    testWidgets('B-v4-01: 外部切选同步撤销定位（下帧重建前旧回调不覆盖），全屏确认同坐标也能清掉等待态', (tester) async {
      debugCampusOsOverride = CampusOs.ohos;
      addTearDown(() => debugCampusOsOverride = null);
      final device = _Device();
      final maps = _FakeMaps();
      _answerDevice(tester, device);
      final controller = ChaoxingInlineMapController();
      final selected = ValueNotifier<ChaoxingLocation?>(null);
      await tester.pumpWidget(
        MaterialApp(
          theme: campusTheme(),
          home: Scaffold(
            body: ValueListenableBuilder(
              valueListenable: selected,
              builder: (context, location, _) => ChaoxingInlineMap(
                selected: location,
                onPicked: (picked) => selected.value = picked,
                onExpand: null,
                mapController: controller,
                backend: maps,
              ),
            ),
          ),
        ),
      );
      await tester.pump();
      // 初始自动定位已拿到一次结果（36.6701），随后用户再次点击「定位到我」进入等待态。
      maps.engine.listener.onFix(_fix(36.6701, 25));
      await tester.pump();
      expect(selected.value?.latitude, closeTo(36.6701, 1e-6));

      await tester.tap(find.byTooltip('定位到我'));
      await tester.pump();
      expect(find.byTooltip('正在定位'), findsOneWidget);

      // 场景 1：选择收藏 A 后、尚未泵下一帧重建前，旧定位结果 B 到达 -> 不能覆盖收藏 A。
      const favoriteA = ChaoxingLocation(latitude: 36.6888, longitude: 117.3666, address: '收藏A', system: ChaoxingCoordinateSystem.gcj02);
      controller.cancelPendingLocate();
      selected.value = favoriteA;
      maps.engine.listener.onFix(_fix(36.6999, 8));
      await tester.pump();
      expect(selected.value, same(favoriteA));
      expect(find.byTooltip('正在定位'), findsNothing);

      // 场景 2：全屏确认返回与上次 _reported 坐标完全一致的新对象 -> 仍识别为外部选点并清掉等待态与慢提示。
      await tester.tap(find.byTooltip('定位到我'));
      await tester.pump();
      expect(find.byTooltip('正在定位'), findsOneWidget);
      final sameCoordExternal = ChaoxingLocation(latitude: 36.6701, longitude: 117.35, address: '全屏确认', system: ChaoxingCoordinateSystem.gcj02);
      selected.value = sameCoordExternal;
      await tester.pump();
      expect(find.byTooltip('正在定位'), findsNothing);
      maps.engine.listener.onFix(_fix(36.6555, 6));
      await tester.pump();
      expect(selected.value, same(sameCoordExternal));
      await tester.pump(const Duration(seconds: 16));
      expect(find.text('定位有点慢，可以先在地图上点选'), findsNothing);
    });

    testWidgets('B-v4-02: 权限或定位开关检查挂起期间手动选点或外部切选，检查返回后不得重激活定位', (tester) async {
      debugCampusOsOverride = CampusOs.ohos;
      addTearDown(() => debugCampusOsOverride = null);
      Completer<int>? pendingService;
      final messenger = tester.binding.defaultBinaryMessenger;
      messenger.setMockMethodCallHandler(_permissions, (call) async {
        if (call.method == 'requestPermissions') {
          return {for (final permission in call.arguments as List) permission: 1};
        }
        if (call.method == 'checkServiceStatus') {
          if (pendingService != null) return pendingService.future;
          return 1;
        }
        return null;
      });
      addTearDown(() => messenger.setMockMethodCallHandler(_permissions, null));

      final maps = _FakeMaps();
      final selected = ValueNotifier<ChaoxingLocation?>(null);
      await tester.pumpWidget(
        MaterialApp(
          theme: campusTheme(),
          home: Scaffold(
            body: ValueListenableBuilder(
              valueListenable: selected,
              builder: (context, location, _) => ChaoxingInlineMap(
                selected: location,
                onPicked: (picked) => selected.value = picked,
                onExpand: null,
                backend: maps,
              ),
            ),
          ),
        ),
      );
      await tester.pump();
      expect(maps.engine.locateCalls, 1);

      // 嵌图：点击「定位到我」并挂起定位开关查询，期间用户手动点地图选点。
      pendingService = Completer<int>();
      await tester.tap(find.byTooltip('定位到我'));
      await tester.idle();
      maps.engine.listener.onTap((latitude: 36.6812, longitude: 117.3612));
      await tester.pump();
      expect(selected.value?.latitude, closeTo(36.6812, 1e-6));

      // 挂起的定位开关检查返回 -> 已被意图代次淘汰，不发 locate、不转圈、迟到定位不覆盖手选点。
      final serviceCompleter = pendingService;
      pendingService = null;
      serviceCompleter.complete(1);
      await tester.pump();
      expect(maps.engine.locateCalls, 1);
      expect(find.byTooltip('正在定位'), findsNothing);
      maps.engine.listener.onFix(_fix(36.6111, 5));
      await tester.pump();
      expect(selected.value?.latitude, closeTo(36.6812, 1e-6));

      // 全屏页同样受意图代次保护：权限/开关查询挂起期间点地图，释放后不重激活定位。
      final fullMaps = _FakeMaps();
      await tester.pumpWidget(MaterialApp(theme: campusTheme(), home: ChaoxingMapPage(backend: fullMaps)));
      await tester.pump();
      pendingService = Completer<int>();
      await tester.tap(find.byTooltip('定位到我'));
      await tester.idle();
      fullMaps.engine.listener.onTap((latitude: 36.6901, longitude: 117.3701));
      await tester.pump();
      final fullServiceCompleter = pendingService;
      pendingService = null;
      fullServiceCompleter.complete(1);
      await tester.pump();
      expect(fullMaps.engine.locateCalls, 0);
      expect(find.byTooltip('正在定位'), findsNothing);
    });

    testWidgets('B-v5-01: 合并在途权限申请，自动申请挂起期间点击「定位到我」与全屏连续点击均不触发并发冲突且仅最新意图生效', (tester) async {
      debugCampusOsOverride = CampusOs.ohos;
      addTearDown(() => debugCampusOsOverride = null);
      var nativePermissionCalls = 0;
      Completer<Map<int, int>>? pendingPermission;
      final messenger = tester.binding.defaultBinaryMessenger;
      messenger.setMockMethodCallHandler(_permissions, (call) async {
        if (call.method == 'requestPermissions') {
          if (pendingPermission != null && !pendingPermission!.isCompleted) {
            throw PlatformException(code: 'PermissionHandler.PermissionManager', message: 'already running');
          }
          nativePermissionCalls++;
          pendingPermission = Completer<Map<int, int>>();
          return pendingPermission!.future;
        }
        if (call.method == 'checkPermissionStatus') return 0;
        if (call.method == 'checkServiceStatus') return 1;
        return null;
      });
      addTearDown(() => messenger.setMockMethodCallHandler(_permissions, null));

      // 1) 嵌图自动申请权限挂起期间，用户主动点击「定位到我」-> 复用同一次原生申请，授权后进入定位并选中。
      final maps = _FakeMaps();
      final selected = ValueNotifier<ChaoxingLocation?>(null);
      await tester.pumpWidget(
        MaterialApp(
          theme: campusTheme(),
          home: Scaffold(
            body: ValueListenableBuilder(
              valueListenable: selected,
              builder: (context, location, _) => ChaoxingInlineMap(
                selected: location,
                onPicked: (picked) => selected.value = picked,
                onExpand: null,
                backend: maps,
              ),
            ),
          ),
        ),
      );
      await tester.idle();
      expect(nativePermissionCalls, 1);

      await tester.tap(find.byTooltip('定位到我'));
      await tester.idle();
      expect(nativePermissionCalls, 1, reason: '并发请求必须复用在途权限申请');

      pendingPermission!.complete({Permission.location.value: 1});
      await tester.pump();
      expect(maps.engine.locateCalls, 1);
      expect(find.byTooltip('正在定位'), findsOneWidget);
      maps.engine.listener.onFix(_fix(36.6777, 10));
      await tester.pump();
      expect(selected.value?.latitude, closeTo(36.6777, 1e-6));

      // 2) 权限申请挂起期间切选收藏，随后权限被拒 -> 过期提示不弹出，不发起定位。
      final controller = ChaoxingInlineMapController();
      await tester.pumpWidget(
        MaterialApp(
          theme: campusTheme(),
          home: Scaffold(
            body: ValueListenableBuilder(
              valueListenable: selected,
              builder: (context, location, _) => ChaoxingInlineMap(
                selected: location,
                onPicked: (picked) => selected.value = picked,
                onExpand: null,
                mapController: controller,
                backend: maps,
              ),
            ),
          ),
        ),
      );
      await tester.pump();
      await tester.tap(find.byTooltip('定位到我'));
      await tester.idle();
      const fav = ChaoxingLocation(latitude: 36.69, longitude: 117.37, address: '收藏', system: ChaoxingCoordinateSystem.gcj02);
      controller.cancelPendingLocate();
      selected.value = fav;
      pendingPermission!.complete({Permission.location.value: 0});
      await tester.pump();
      expect(find.text('去设置'), findsNothing);
      expect(maps.engine.locateCalls, 1);

      // 3) 全屏页权限申请挂起期间连点两次「定位到我」-> 只发一次原生申请，授权后仅触发一次定位。
      final fullMaps = _FakeMaps();
      await tester.pumpWidget(MaterialApp(theme: campusTheme(), home: ChaoxingMapPage(backend: fullMaps)));
      await tester.pump();
      final beforeFullCalls = nativePermissionCalls;
      await tester.tap(find.byTooltip('定位到我'));
      await tester.idle();
      await tester.tap(find.byTooltip('定位到我'));
      await tester.idle();
      expect(nativePermissionCalls, beforeFullCalls + 1);
      pendingPermission!.complete({Permission.location.value: 1});
      await tester.pump();
      expect(fullMaps.engine.locateCalls, 1);
    });

    testWidgets('B-v5-02 与 B-v5-03: 外部切选后下帧前再点「定位到我」不被二次取消，更换控制器后旧控制器彻底解绑', (tester) async {
      debugCampusOsOverride = CampusOs.ohos;
      addTearDown(() => debugCampusOsOverride = null);
      final device = _Device();
      final maps = _FakeMaps();
      _answerDevice(tester, device);
      final controller1 = ChaoxingInlineMapController();
      final controller2 = ChaoxingInlineMapController();
      final activeController = ValueNotifier<ChaoxingInlineMapController>(controller1);
      final selected = ValueNotifier<ChaoxingLocation?>(_remembered);
      await tester.pumpWidget(
        MaterialApp(
          theme: campusTheme(),
          home: Scaffold(
            body: ValueListenableBuilder(
              valueListenable: activeController,
              builder: (context, controller, _) => ValueListenableBuilder(
                valueListenable: selected,
                builder: (context, location, _) => ChaoxingInlineMap(
                  selected: location,
                  onPicked: (picked) => selected.value = picked,
                  onExpand: null,
                  mapController: controller,
                  backend: maps,
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pump();

      // 1) 外部选择收藏 A 后尚未重建，用户紧接着点击「定位到我」，下帧 didUpdateWidget 不得取消新定位。
      const favA = ChaoxingLocation(latitude: 36.685, longitude: 117.365, address: '收藏A', system: ChaoxingCoordinateSystem.gcj02);
      controller1.cancelPendingLocate();
      selected.value = favA;
      await tester.tap(find.byTooltip('定位到我'));
      await tester.pump();
      expect(find.byTooltip('正在定位'), findsOneWidget);
      maps.engine.listener.onFix(_fix(36.6722, 9));
      await tester.pump();
      expect(selected.value?.latitude, closeTo(36.6722, 1e-6));

      // 2) 替换控制器后，旧控制器调用 cancelPendingLocate 不得影响当前定位等待。
      activeController.value = controller2;
      await tester.pump();
      await tester.tap(find.byTooltip('定位到我'));
      await tester.pump();
      expect(find.byTooltip('正在定位'), findsOneWidget);
      controller1.cancelPendingLocate();
      await tester.pump();
      expect(find.byTooltip('正在定位'), findsOneWidget);
      maps.engine.listener.onFix(_fix(36.6733, 8));
      await tester.pump();
      expect(selected.value?.latitude, closeTo(36.6733, 1e-6));
    });

    testWidgets('B-v6-01: 全屏选点页退出转场期间撤销挂起开关查询、阻止粗定位追发细化并抑制过期失败提示', (tester) async {
      debugCampusOsOverride = CampusOs.ohos;
      addTearDown(() => debugCampusOsOverride = null);
      Completer<int>? pendingService;
      final locationCalls = <String>[];
      final pendingLocations = <Completer<Map<String, Object>>>[];
      final messenger = tester.binding.defaultBinaryMessenger;
      messenger.setMockMethodCallHandler(_permissions, (call) async {
        if (call.method == 'requestPermissions') {
          return {for (final p in call.arguments as List) p: 1};
        }
        if (call.method == 'checkServiceStatus') {
          if (pendingService != null) return pendingService.future;
          return 1;
        }
        return null;
      });
      messenger.setMockMethodCallHandler(locationChannel, (call) {
        locationCalls.add(((call.arguments as Map<Object?, Object?>?)?['priority'] as String?) ?? '');
        final completer = Completer<Map<String, Object>>();
        pendingLocations.add(completer);
        return completer.future;
      });
      addTearDown(() {
        messenger.setMockMethodCallHandler(_permissions, null);
        messenger.setMockMethodCallHandler(locationChannel, null);
      });

      final navigator = GlobalKey<NavigatorState>();
      final maps = _FakeMaps();
      ChaoxingOhosLocator? locator;
      final backend = _CallbackBackend((listener) {
        final engine = maps.open(center: _school, zoom: 17, background: Colors.white, listener: listener);
        locator = ChaoxingOhosLocator(onFix: listener.onFix, onFailed: listener.onLocateFailed, channel: locationChannel);
        return _LocatorEngine(engine, locator!);
      });
      addTearDown(() => locator?.dispose());

      await tester.pumpWidget(
        MaterialApp(
          navigatorKey: navigator,
          theme: campusTheme(),
          home: const Scaffold(body: Text('母页')),
        ),
      );

      // 1) 挂起定位开关查询时点击返回，在退出转场动画中释放查询 -> 不得调用 locate()。
      unawaited(navigator.currentState!.push(MaterialPageRoute<void>(builder: (_) => ChaoxingMapPage(backend: backend))));
      await tester.pumpAndSettle();
      pendingService = Completer<int>();
      await tester.tap(find.byTooltip('定位到我'));
      await tester.idle();
      await tester.tap(find.byTooltip('返回'));
      await tester.pump(const Duration(milliseconds: 50)); // 处于退场动画中，页面仍 mounted
      final s1 = pendingService;
      pendingService = null;
      s1.complete(1);
      await tester.idle();
      expect(maps.engine.locateCalls, 0);
      expect(maps.engine.cancelLocateCalls, greaterThanOrEqualTo(1));
      await tester.pumpAndSettle();

      // 2) 快速定位已发出时点确认退出，在退出转场中返回粗定位或失败 -> 不追发 accuracy 且不向母页弹提示。
      locationCalls.clear();
      pendingLocations.clear();
      unawaited(
        navigator.currentState!.push(
          MaterialPageRoute<ChaoxingLocation?>(
            builder: (_) => ChaoxingMapPage(initial: _remembered, backend: backend),
          ),
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('定位到我'));
      await tester.pump();
      expect(locationCalls, ['speed']);
      await tester.tap(find.text('用这个位置'));
      await tester.pump(const Duration(milliseconds: 50)); // 退场动画进行中
      pendingLocations.single.complete({'latitude': 34.231, 'longitude': 108.918, 'accuracy': 180.0});
      await tester.idle();
      expect(locationCalls, ['speed'], reason: '退出中收到粗定位不得追发高精度请求');
      maps.engine.listener.onLocateFailed?.call('unavailable');
      await tester.pump(const Duration(milliseconds: 50));
      expect(find.text('暂时取不到当前位置，可以先在地图上点选'), findsNothing);
      await tester.pumpAndSettle();
    });

    testWidgets('B-v6-02: 外部切选后下帧前再点「定位到我」若定位失败，镜头补回外部选点', (tester) async {
      debugCampusOsOverride = CampusOs.ohos;
      addTearDown(() => debugCampusOsOverride = null);
      final device = _Device();
      final maps = _FakeMaps();
      _answerDevice(tester, device);
      final controller = ChaoxingInlineMapController();
      final selected = ValueNotifier<ChaoxingLocation?>(_remembered);
      await tester.pumpWidget(
        MaterialApp(
          theme: campusTheme(),
          home: Scaffold(
            body: ValueListenableBuilder(
              valueListenable: selected,
              builder: (context, location, _) => ChaoxingInlineMap(
                selected: location,
                onPicked: (picked) => selected.value = picked,
                onExpand: null,
                mapController: controller,
                backend: maps,
              ),
            ),
          ),
        ),
      );
      await tester.pump();

      const favA = ChaoxingLocation(latitude: 36.685, longitude: 117.365, address: '收藏A', system: ChaoxingCoordinateSystem.gcj02);
      maps.engine.cameraMoves.clear();
      controller.cancelPendingLocate();
      selected.value = favA;
      await tester.tap(find.byTooltip('定位到我'));
      await tester.pump();
      expect(maps.engine.cameraMoves, isEmpty);

      maps.engine.listener.onLocateFailed?.call('unavailable');
      await tester.pump();
      expect(maps.engine.cameraMoves, hasLength(1));
      expect(maps.engine.cameraMoves.single.latitude, closeTo(favA.latitude, 1e-6));
      expect(maps.engine.cameraMoves.single.longitude, closeTo(favA.longitude, 1e-6));
    });

    testWidgets('B-v7-01 与 B-v7-02: 弹层退场撤销嵌图定位与挂起查询（含退场中晚挂载），disabled 同样补回收藏镜头并保留恢复选中', (tester) async {
      debugCampusOsOverride = CampusOs.ohos;
      addTearDown(() => debugCampusOsOverride = null);
      Completer<int>? pendingService;
      final locationCalls = <String>[];
      final pendingLocations = <Completer<Map<String, Object>>>[];
      final messenger = tester.binding.defaultBinaryMessenger;
      messenger.setMockMethodCallHandler(_permissions, (call) async {
        if (call.method == 'requestPermissions') {
          return {for (final p in call.arguments as List) p: 1};
        }
        if (call.method == 'checkServiceStatus') {
          if (pendingService != null) return pendingService.future;
          return 1;
        }
        return null;
      });
      messenger.setMockMethodCallHandler(locationChannel, (call) {
        locationCalls.add(((call.arguments as Map<Object?, Object?>?)?['priority'] as String?) ?? '');
        final completer = Completer<Map<String, Object>>();
        pendingLocations.add(completer);
        return completer.future;
      });
      addTearDown(() {
        messenger.setMockMethodCallHandler(_permissions, null);
        messenger.setMockMethodCallHandler(locationChannel, null);
      });

      final navigator = GlobalKey<NavigatorState>();
      late BuildContext hostContext;
      final maps = _FakeMaps();
      ChaoxingOhosLocator? locator;
      final backend = _CallbackBackend((listener) {
        final engine = maps.open(center: _school, zoom: 17, background: Colors.white, listener: listener);
        locator = ChaoxingOhosLocator(onFix: listener.onFix, onFailed: listener.onLocateFailed, channel: locationChannel);
        return _LocatorEngine(engine, locator!);
      });
      addTearDown(() => locator?.dispose());

      await tester.pumpWidget(
        MaterialApp(
          navigatorKey: navigator,
          theme: campusTheme(),
          home: Scaffold(
            body: Builder(
              builder: (context) {
                hostContext = context;
                return const Text('首页');
              },
            ),
          ),
        ),
      );

      // 1) CampusSheetRoute 挂起定位开关查询期间关闭弹层：退场动画中释放查询不得调 locate()。
      pendingService = Completer<int>();
      unawaited(
        showCampusSheet<void>(
          context: hostContext,
          builder: (_) => CampusSheetPanel(
            child: ChaoxingInlineMap(selected: null, onPicked: (_) {}, onExpand: null, backend: backend),
          ),
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));
      navigator.currentState!.pop();
      await tester.pump(const Duration(milliseconds: 50)); // 退场中，仍 mounted
      final s = pendingService;
      pendingService = null;
      s.complete(1);
      await tester.idle();
      expect(maps.engine.locateCalls, 0);
      await tester.pumpAndSettle();

      // 2) 弹层主动点击「定位到我」后关闭：退场中收到粗定位不追发 accuracy，失败也不向首页弹提示。
      locationCalls.clear();
      pendingLocations.clear();
      unawaited(
        showCampusSheet<void>(
          context: hostContext,
          builder: (_) => CampusSheetPanel(
            child: ChaoxingInlineMap(selected: _remembered, onPicked: (_) {}, onExpand: null, backend: backend),
          ),
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('定位到我'));
      await tester.pump();
      expect(locationCalls, ['speed']);
      navigator.currentState!.pop();
      await tester.pump(const Duration(milliseconds: 50));
      pendingLocations.single.complete({'latitude': 34.231, 'longitude': 108.918, 'accuracy': 180.0});
      await tester.idle();
      expect(locationCalls, ['speed']);
      maps.engine.listener.onLocateFailed?.call('unavailable');
      await tester.pump(const Duration(milliseconds: 50));
      expect(find.text('暂时取不到当前位置，可以先在地图上点选'), findsNothing);
      await tester.pumpAndSettle();

      // 3) 弹层退场动画期间活动详情才到达并新挂载嵌图：检测 route.isActive == false，不发起定位。
      final showLateMap = ValueNotifier<bool>(false);
      locationCalls.clear();
      unawaited(
        showCampusSheet<void>(
          context: hostContext,
          builder: (_) => CampusSheetPanel(
            child: ValueListenableBuilder<bool>(
              valueListenable: showLateMap,
              builder: (_, show, _) => show
                  ? ChaoxingInlineMap(selected: null, onPicked: (_) {}, onExpand: null, backend: backend)
                  : const SizedBox(height: 120),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      navigator.currentState!.pop();
      await tester.pump(const Duration(milliseconds: 50));
      showLateMap.value = true;
      await tester.pump(const Duration(milliseconds: 50));
      expect(locationCalls, isEmpty);
      await tester.pumpAndSettle();

      // 4) B-v7-02: 外部切选收藏 A 后立即点击「定位到我」遇 disabled -> 补回收藏 A 镜头且保留 _wantFix，恢复定位成功即选中新点。
      final device = _Device();
      final inlineMaps = _FakeMaps();
      _answerDevice(tester, device);
      final controller = ChaoxingInlineMapController();
      final selected = ValueNotifier<ChaoxingLocation?>(_remembered);
      await tester.pumpWidget(
        MaterialApp(
          theme: campusTheme(),
          home: Scaffold(
            body: ValueListenableBuilder(
              valueListenable: selected,
              builder: (context, location, _) => ChaoxingInlineMap(
                selected: location,
                onPicked: (picked) => selected.value = picked,
                onExpand: null,
                mapController: controller,
                backend: inlineMaps,
              ),
            ),
          ),
        ),
      );
      await tester.pump();
      const favA = ChaoxingLocation(latitude: 36.685, longitude: 117.365, address: '收藏A', system: ChaoxingCoordinateSystem.gcj02);
      inlineMaps.engine.cameraMoves.clear();
      controller.cancelPendingLocate();
      selected.value = favA;
      await tester.tap(find.byTooltip('定位到我'));
      await tester.pump();
      inlineMaps.engine.listener.onLocateFailed?.call('disabled');
      await tester.pump();
      expect(inlineMaps.engine.cameraMoves, hasLength(1));
      expect(inlineMaps.engine.cameraMoves.single.latitude, closeTo(favA.latitude, 1e-6));
      expect(find.text('手机定位没开'), findsOneWidget);
      // 打开定位后首次结果仍自动选中。
      inlineMaps.engine.listener.onFix(_fix(36.6744, 9));
      await tester.pump();
      expect(selected.value?.latitude, closeTo(36.6744, 1e-6));

      // 5) B-v8-01: 反向时序——disabled 在 didUpdateWidget 重建之前到达，下帧重建仍须立刻补回收藏 B 镜头并保留 _wantFix。
      const favB = ChaoxingLocation(latitude: 36.692, longitude: 117.372, address: '收藏B', system: ChaoxingCoordinateSystem.gcj02);
      inlineMaps.engine.cameraMoves.clear();
      controller.cancelPendingLocate();
      selected.value = favB;
      await tester.tap(find.byTooltip('定位到我'));
      await tester.idle();
      inlineMaps.engine.listener.onLocateFailed?.call('disabled');
      await tester.pump();
      expect(inlineMaps.engine.cameraMoves, hasLength(1));
      expect(inlineMaps.engine.cameraMoves.single.latitude, closeTo(favB.latitude, 1e-6));
      expect(find.text('手机定位没开'), findsOneWidget);
      inlineMaps.engine.listener.onFix(_fix(36.6755, 8));
      await tester.pump();
      expect(selected.value?.latitude, closeTo(36.6755, 1e-6));
    });
  });
}

class _CallbackBackend implements ChaoxingMapBackend {
  _CallbackBackend(this._open);
  final ChaoxingMapEngine Function(ChaoxingMapListener listener) _open;

  @override
  ChaoxingMapEngine open({required ChaoxingMapPoint center, required double zoom, required Color background, required ChaoxingMapListener listener}) => _open(listener);
}

class _LocatorEngine implements ChaoxingMapEngine {
  _LocatorEngine(this._inner, this._locator);
  final ChaoxingMapEngine _inner;
  final ChaoxingOhosLocator _locator;

  @override
  Widget get view => _inner.view;
  @override
  void setMarker(ChaoxingMapPoint? point) => _inner.setMarker(point);
  @override
  void setRange(ChaoxingMapRange? range) => _inner.setRange(range);
  @override
  void setSatellite(bool satellite) => _inner.setSatellite(satellite);
  @override
  void locate() {
    _inner.locate();
    unawaited(_locator.start());
  }
  @override
  void cancelLocate() {
    _inner.cancelLocate();
    _locator.cancel();
  }
  @override
  void moveCamera(ChaoxingMapPoint target, double zoom) => _inner.moveCamera(target, zoom);
  @override
  String? get satelliteApproval => _inner.satelliteApproval;
  @override
  void reload() => _inner.reload();
  @override
  void dispose() {
    _locator.dispose();
    _inner.dispose();
  }
}
