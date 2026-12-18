import 'dart:async';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:superxd/device/display_orientation_device.dart';
import 'package:superxd/domain/campus_platform.dart';
import 'package:superxd/domain/display_orientation.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  const nativeUi = MethodChannel('superxd/native_ui');
  late DeviceDisplayOrientation device;
  late List<List<String>> orientations;
  late List<String> chrome;
  late List<bool> private;
  late List<bool> ohos;
  Future<void> Function()? onRotate;
  var rejectPrivacy = false;

  setUp(() {
    debugCampusOsOverride = CampusOs.android;
    orientations = [];
    chrome = [];
    private = [];
    ohos = [];
    onRotate = null;
    rejectPrivacy = false;
    device = DeviceDisplayOrientation(setOhosCinemaLandscape: (value) async => ohos.add(value));
    messenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
      if (call.method == 'SystemChrome.setPreferredOrientations') {
        orientations.add((call.arguments as List).cast<String>());
        await onRotate?.call();
      }
      if (call.method == 'SystemChrome.setEnabledSystemUIMode') chrome.add(call.arguments as String);
      return null;
    });
    messenger.setMockMethodCallHandler(nativeUi, (call) async {
      expect(call.method, 'setPrivacyMode');
      if (rejectPrivacy) throw PlatformException(code: 'reject');
      private.add((call.arguments as Map)['enabled'] as bool);
      return null;
    });
  });
  tearDown(() {
    messenger.setMockMethodCallHandler(SystemChannels.platform, null);
    messenger.setMockMethodCallHandler(nativeUi, null);
    debugCampusOsOverride = null;
  });

  DisplayLease cinema() => device.acquire('cinema', DisplayOrientationRequest.landscape, DisplayUiChrome.immersiveSticky);
  DisplayLease reader([Object owner = 'reader']) => device.acquire(owner, DisplayOrientationRequest.free, DisplayUiChrome.edgeToEdge);

  test('影院被漫画覆盖，漫画退出后回影院，最后恢复主界面', () async {
    final a = cinema();
    await a.ready;
    final b = reader();
    await b.ready;
    await b.release();
    expect(orientations.last, ['DeviceOrientation.landscapeLeft', 'DeviceOrientation.landscapeRight']);
    expect(chrome.last, 'SystemUiMode.immersiveSticky');
    await Future.wait([a.release(), a.release()]);
    expect(orientations, [
      ['DeviceOrientation.landscapeLeft', 'DeviceOrientation.landscapeRight'],
      isEmpty,
      ['DeviceOrientation.landscapeLeft', 'DeviceOrientation.landscapeRight'],
      ['DeviceOrientation.portraitUp'],
    ]);
    expect(chrome.last, 'SystemUiMode.edgeToEdge');
  });

  test('原生回包晚到、旧代次乱序退出不能覆盖漫画意图', () async {
    final wait = Completer<void>();
    final started = Completer<void>();
    onRotate = () {
      started.complete();
      return wait.future;
    };
    final a = cinema();
    await started.future;
    final b = reader();
    final release = a.release();
    onRotate = null;
    wait.complete();
    await Future.wait([a.ready, b.ready, release]);
    expect(orientations.last, isEmpty);
    await b.release();
    expect(orientations.last, ['DeviceOrientation.portraitUp']);
  });

  test('方向申请失败也回滚系统栏，后续仍可重新申请', () async {
    onRotate = () async {
      onRotate = null;
      throw PlatformException(code: 'rotate');
    };
    final a = cinema();
    await expectLater(a.ready, throwsA(isA<PlatformException>()));
    expect(orientations.last, ['DeviceOrientation.portraitUp']);
    expect(chrome.last, 'SystemUiMode.edgeToEdge');
    await a.release();
    final b = device.acquire('reader', DisplayOrientationRequest.reversePortrait, DisplayUiChrome.edgeToEdge);
    await b.ready;
    expect(orientations.last, ['DeviceOrientation.portraitDown']);
    await b.release();
  });

  test('隐身按页面引用计数，同一页面重复开启、释放旧租约均不误关', () async {
    final a = reader();
    await a.ready;
    await device.setPrivacyCaptureSuppressed('reader', true);
    await device.setPrivacyCaptureSuppressed('reader', true);
    final b = reader();
    await b.ready;
    final c = reader('second');
    await c.ready;
    await device.setPrivacyCaptureSuppressed('second', true);
    await a.release();
    await c.release();
    expect(private, [true]);
    await b.release();
    await device.setPrivacyCaptureSuppressed('reader', false);
    expect(private, [true, false]);
  });

  test('隐身需要原生确认，开启失败不得给下一个页面虚假的成功', () async {
    rejectPrivacy = true;
    await expectLater(device.setPrivacyCaptureSuppressed('a', true), throwsA(isA<PlatformException>()));
    rejectPrivacy = false;
    await device.setPrivacyCaptureSuppressed('b', true);
    await device.setPrivacyCaptureSuppressed('b', false);
    expect(private, [true, false]);
  });

  test('鸿蒙横屏复用主窗口原生策略，不调用 Flutter 方向接口', () async {
    debugCampusOsOverride = CampusOs.ohos;
    final a = cinema();
    await a.ready;
    await a.release();
    expect(ohos, [true, false]);
    expect(orientations, isEmpty);
  });

  test('Android 隐身时不抓尾帧，已发起的异步抓取也失效', () {
    const dir = 'android/app/src/main/kotlin/com/superxd/superxd';
    final main = File('$dir/MainActivity.kt').readAsStringSync();
    final guard = File('$dir/ResumeSurfaceGuard.kt').readAsStringSync();
    expect(main, contains('guard.setPrivacyMode(enabled)'));
    expect(main, contains('power.onMethodCall(call, result)'));
    expect(guard, contains('if (!privacyMode) captureSnapshot()'));
    expect(guard, contains('privacyMode || captureGeneration != snapshotGeneration'));
    final mode = guard.substring(guard.indexOf('fun setPrivacyMode'), guard.indexOf('fun onPause'));
    expect(mode, contains('dismissCover()'));
    expect(mode, contains('recyclePendingSnapshot()'));
    expect(mode, contains('WindowManager.LayoutParams.FLAG_SECURE'));
    expect(mode, contains('window.clearFlags(secure)'));
  });
}
