import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:superxd/device/ble_nearby_radio.dart';
import 'package:superxd/domain/campus_platform.dart';
import 'package:superxd/domain/nearby_radio.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  const channel = MethodChannel('superxd/ohos_nearby');
  late BleNearbyRadio radio;
  late List<MethodCall> calls;
  late int session;
  late String status;
  late List<Uint8List> received;
  late bool accept;

  Future<Object?> event(String name, {int? generation, Uint8List? bytes}) async {
    final result = Completer<Object?>();
    final call = MethodCall(name, {'session': generation ?? session, 'peer': 'fixture', 'bytes': bytes});
    await messenger.handlePlatformMessage(channel.name, channel.codec.encodeMethodCall(call), (data) {
      result.complete(data == null ? null : channel.codec.decodeEnvelope(data));
    });
    return result.future;
  }

  Future<void> start() => radio.start(
    presence: () => Uint8List.fromList([3, 5]),
    onPayload: (bytes) async {
      received.add(bytes);
      return accept;
    },
  );

  setUp(() {
    debugCampusOsOverride = CampusOs.ohos;
    radio = BleNearbyRadio();
    calls = [];
    received = [];
    status = 'ready';
    accept = true;
    session = 0;
    messenger.setMockMethodCallHandler(channel, (call) async {
      calls.add(call);
      final args = call.arguments as Map;
      if (call.method == 'start') {
        session = args['session'] as int;
        expect(args['service'], nearbyServiceUuid.toString());
        return status;
      }
      if (call.method == 'connect') return 20;
      if (call.method == 'read') return Uint8List.fromList([7, 9]);
      if (call.method == 'write' && !accept) throw PlatformException(code: 'rejected');
      return null;
    });
  });
  tearDown(() async {
    await radio.stop();
    messenger.setMockMethodCallHandler(channel, null);
    debugCampusOsOverride = null;
  });

  test('打开页面才申请权限，拒绝与蓝牙关闭分别反馈', () async {
    expect(calls, isEmpty);
    for (final state in [NearbyRadioState.denied, NearbyRadioState.bluetoothOff, NearbyRadioState.unsupported]) {
      status = state.name;
      await start();
      expect(radio.state, state);
      await radio.stop();
    }
  });

  test('广播读取最新出现标记，按本次可写长度切帧，失败区分拒收和未送达', () async {
    await start();
    expect(radio.state, NearbyRadioState.ready);
    expect(await event('presence'), [3, 5]);
    await event('seen');
    await pumpEventQueue();
    expect(radio.peers.single.presence, [7, 9]);
    final data = Uint8List.fromList(List.generate(100, (i) => i));
    await radio.send('fixture', data);
    final writes = calls.where((call) => call.method == 'write').map((call) => (call.arguments as Map)['bytes']);
    expect(writes, nearbyFrames(data, 20));
    expect(calls.last.method, 'disconnect');
    accept = false;
    for (final length in [1, 30]) {
      await expectLater(radio.send('fixture', Uint8List(length)), throwsA(isA<NearbyRadioException>().having((e) => e.rejected, '末帧拒收', length == 1)));
    }
    radio.refresh();
    await pumpEventQueue();
    expect(calls.where((call) => call.method == 'read'), hasLength(2));
  });

  test('收件最后一帧才确认，断连丢弃半包，退出再进入后旧回调失效', () async {
    await start();
    final old = session;
    final frames = nearbyFrames(Uint8List(25), 20);
    expect(await event('frame', bytes: frames.first), true);
    expect(received, isEmpty);
    await event('disconnected');
    expect(await event('frame', bytes: frames.last), false);
    accept = false;
    expect(await event('frame', bytes: frames.first), true);
    expect(await event('frame', bytes: frames.last), false);
    expect(received.single, Uint8List(25));
    await radio.stop();
    await start();
    expect(await event('presence', generation: old), isNull);
    expect(await event('frame', bytes: frames.first, generation: old), isNull);
    expect(await event('frame', bytes: frames.last), false);
    await event('bluetoothOff');
    expect(radio.state, NearbyRadioState.bluetoothOff);
    expect(radio.peers, isEmpty);
  });
}
