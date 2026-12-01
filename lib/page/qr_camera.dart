import 'dart:async';
import 'dart:math' as math;

import 'package:camera/camera.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_zxing/flutter_zxing.dart' show DecodeParams, Format, cameraImageFormat, zx;

import 'package:superxd/domain/campus_log.dart';
import 'package:superxd/page/qr_decode.dart';
import 'package:superxd/page/qr_exposure.dart';
import 'package:superxd/page/qr_tracking.dart';

// 扫码取景 QrCameraView：自己接相机（camera 插件），先用 zxing-cpp（flutter_zxing）解码，失败后限频交给 wxscan 补认（人工决策见 qr_decode.dart）。
// 自带组件不给画面、不设测光，夜里只能等相机自己慢慢收敛。识别引擎、1080p 整帧找码与解码参数同原来（人工决策见 qr_scan_page.dart 文件头）。
// [人工决策-2026-11-29 13:49:26] 夜里扫码优化（用户反馈夜里对准后码的那块一片亮白、要等相机自己调过来才可能认出，大多认不出；两项都选推荐）：
// 1. 测光对准取景框中间；安卓 CameraX 的测光点 5 秒后自动撤销、回到整帧测光，所以每 4 秒补设一次，iOS 设一次一直有效。
// 2. 每帧解码前看框里的亮度（qr_exposure.dart）：过曝就压低曝光补偿，压过的看清了再调回来。
// 3. 环境暗时出「轻触照亮」，点了开手电筒、变「轻触关闭」（同微信、支付宝）；框里有发亮的东西（屏幕上的码）时不出，开灯只会反光。不自动开灯。
//    [人工决策-2026-11-29 16:13:56] 按钮放在取景框正下方、框外（用户从「框外正下方」「顶替底部提示」「框内只放图标」里选了推荐）：原来在框里靠底边，码占满框时压在码上。
//    暗不暗按环境照度：安卓读环境光传感器（android 的 AmbientLight.kt），iOS 按每帧的曝光参数算；都拿不到时才看画面亮度（规则见 qr_exposure.dart）。
// 4. 点画面对焦：点哪里就对哪里对焦并按那里测光，出一个圈，5 秒后回到框中间。
// 自动追踪的追加决定见 qr_tracking.dart：稳定定位时测光与对焦跟随目标，无目标时仍按上述规则处理。
// [人工决策-2026-11-30 23:30:32] 用户确认激进变焦合适，要求继续优化变焦后失焦与暗背景亮码曝光；暂无新诊断，授权按最佳实践做样板。
// 新目标撤销过时追焦，变焦后重新按裁切追焦与统计目标亮度；曝光等实际应用与测光收敛后再调。具体阈值是工程取舍，真实镜头效果待复测。
class QrCameraView extends StatefulWidget {
  const QrCameraView({super.key, required this.focusSide, required this.torch, required this.onCamera, required this.onCode, required this.onDark, this.decode, this.fallback, this.onZoom, this.now = DateTime.now});
  // 取景框边长（逻辑像素，框在本组件正中）：亮度统计只看框里那一块。
  final double focusSide;
  // 手电筒开着时不判断环境暗不暗（见 QrExposure）。
  final bool torch;
  // 相机开好（切后台回来会重开一个）、关掉（camera 与 error 都为空）或打不开时回调。
  final void Function(CameraController? camera, Object? error, StackTrace? stack) onCamera;
  final ValueChanged<String> onCode;
  final ValueChanged<bool> onDark;
  // 测试注入的解码与时钟；不给解码就用 zxing-cpp。
  final Future<String?> Function(CameraImage image)? decode;
  final DateTime Function() now;
  final QrFallback Function()? fallback;
  final ValueChanged<double>? onZoom;
  @override
  State<QrCameraView> createState() => QrCameraViewState();
}

// 没认出码时两次解码之间停一会儿，认出后多停一会儿（同原来 ReaderWidget 的 scanDelay 与 scanDelaySuccess）。
const _betweenFrames = Duration(milliseconds: 150);
const _afterCode = Duration(milliseconds: 500);
const _meterEvery = Duration(seconds: 4);
const _tapHold = Duration(seconds: 5);
// 关相机卡住时最多等这么久再开新的，免得一直黑屏。
const _closeTimeout = Duration(seconds: 2);
const _center = Offset(.5, .5);
// 安卓的环境光传感器（见文件头第 3 条），扫码页开着相机时才听。
const _ambientLight = EventChannel('superxd/ambient_light');

class QrCameraViewState extends State<QrCameraView> with WidgetsBindingObserver, SingleTickerProviderStateMixin {
  CameraController? _camera;
  QrExposure? _exposure;
  QrFallback? _fallback;
  QrTracking _tracking = QrTracking();
  Offset? _trackedFocus;
  Rect? _lightTarget;
  DateTime? _lightTargetAt;
  Size _lightImageSize = Size.zero;
  Object? _exposureOperation;
  double _zoom = 1, _minZoom = 1, _maxZoom = 1;
  double? _wantedZoom;
  Future<void>? _zooming;
  int _interaction = 0;
  Object? _trackingOperation, _focusOperation;
  Future<void>? _decoder, _closing;
  StreamSubscription<Object?>? _luxSubscription;
  double? _sensorLux;
  bool _decoderReady = false, _busy = false, _opening = false, _closedForLifecycle = false, _frameFailed = false;
  // 这台相机不支持测光点或对焦点（定焦相机、模拟器）：第一次失败记一次，之后不再设。
  bool _meterFailed = false, _focusFailed = false;
  // 相机每重开一次加一，旧相机在路上的帧与回调按它丢掉。
  int _generation = 0;
  DateTime? _readyAt, _lastTrackingLog;
  String? _lastCode;
  Timer? _meter, _tapEnd;
  Offset? _tap;
  late final _ring = AnimationController(vsync: this, duration: const Duration(milliseconds: 900));
  // 画面在本组件里铺开的大小（按 cover 裁切）与取景框占画面短边的比例，帧回调与点按换算用。
  Size _view = Size.zero, _shown = Size.zero;
  double _focus = 1;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    unawaited(_open());
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _generation++;
    unawaited(_luxSubscription?.cancel());
    _meter?.cancel();
    _tapEnd?.cancel();
    _ring.dispose();
    final camera = _camera;
    _camera = null;
    unawaited(_fallback?.dispose());
    _fallback = null;
    if (camera != null) unawaited(_release(camera));
    unawaited(_decoder?.whenComplete(() {
      if (_decoderReady) zx.stopCameraProcessing();
    }));
    super.dispose();
  }

  // 切后台或被系统界面盖住（下拉通知栏、来电）时关相机，回来重开（camera 插件的建议做法）；相机还没开好时（等授权弹窗）不动。
  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    switch (state) {
      case AppLifecycleState.resumed:
        if (_closedForLifecycle) {
          _closedForLifecycle = false;
          unawaited(_open());
        }
      case AppLifecycleState.inactive || AppLifecycleState.hidden || AppLifecycleState.paused:
        if (_camera != null) {
          _closedForLifecycle = true;
          _close();
        }
      case AppLifecycleState.detached:
        break;
    }
  }

  Future<void> _open() async {
    if (_opening || _camera != null) return;
    _opening = true;
    final generation = ++_generation;
    CameraController? camera;
    try {
      await _closing?.timeout(_closeTimeout, onTimeout: () {});
      final cameras = await availableCameras();
      if (!mounted || generation != _generation) return;
      if (cameras.isEmpty) throw CameraException('cameraNotFound', 'no camera');
      final back = cameras.firstWhere((description) => description.lensDirection == CameraLensDirection.back, orElse: () => cameras.first);
      // 指定帧格式（同原来的取景组件）：安卓第一个平面是亮度，iOS 是交错的 BGRA，都能直接交给解码。
      camera = CameraController(back, ResolutionPreset.veryHigh, enableAudio: false, imageFormatGroup: defaultTargetPlatform == TargetPlatform.iOS ? ImageFormatGroup.bgra8888 : ImageFormatGroup.yuv420);
      if (widget.decode == null) {
        _decoder ??= zx.startCameraProcessing().then<void>((_) => _decoderReady = true, onError: (Object error, StackTrace stack) {
          campusLog('[QrScan] action=decoder errorType=${error.runtimeType}\n$stack');
        });
      }
      await camera.initialize();
      if (!mounted || generation != _generation) {
        unawaited(_release(camera));
        return;
      }
      _meterFailed = _focusFailed = _frameFailed = false;
      _tracking = QrTracking();
      _trackedFocus = null;
      _lightTarget = null;
      _lightTargetAt = null;
      _exposureOperation = null;
      _zoom = 1;
      _zooming = null;
      _wantedZoom = null;
      _trackingOperation = null;
      _focusOperation = null;
      _minZoom = _maxZoom = 1;
      try {
        final range = await Future.wait([camera.getMinZoomLevel(), camera.getMaxZoomLevel()]);
        _minZoom = range[0];
        _maxZoom = range[1];
      } catch (error, stack) {
        campusLog('[QrScan] action=zoomRange errorType=${error.runtimeType}\n$stack');
      }
      if (!mounted || generation != _generation) {
        unawaited(_release(camera));
        return;
      }
      _exposure = await _exposureOf(camera);
      _readyAt = widget.now();
      await camera.startImageStream((image) => _onFrame(image, generation));
      if (!mounted || generation != _generation) {
        unawaited(_release(camera));
        return;
      }
      setState(() => _camera = camera);
      widget.onCamera(camera, null, null);
      if (defaultTargetPlatform == TargetPlatform.android) _listenLux();
      unawaited(_meterCenter());
      if (defaultTargetPlatform == TargetPlatform.android) _meter = Timer.periodic(_meterEvery, (_) => unawaited(_meterCenter()));
    } catch (error, stack) {
      if (camera != null) unawaited(_release(camera));
      if (mounted && generation == _generation) widget.onCamera(null, error, stack);
    } finally {
      _opening = false;
    }
  }

  // 曝光补偿范围拿不到就当不支持，只判断环境暗不暗。
  Future<QrExposure> _exposureOf(CameraController camera) async {
    try {
      final [min, max, step] = await Future.wait([camera.getMinExposureOffset(), camera.getMaxExposureOffset(), camera.getExposureOffsetStepSize()]);
      if (campusDiagnostics) {
        campusLog('[QrScan] action=open preview=${camera.value.previewSize?.width.toInt()}x${camera.value.previewSize?.height.toInt()} zoom=$_minZoom..$_maxZoom ev=$min..$max step=$step meter=${camera.value.exposurePointSupported} focus=${camera.value.focusPointSupported}');
      }
      return QrExposure(min: min, max: max, step: math.max(0, step), start: widget.now());
    } catch (error, stack) {
      campusLog('[QrScan] action=exposureRange errorType=${error.runtimeType}\n$stack');
      return QrExposure(min: 0, max: 0, step: 0, start: widget.now());
    }
  }

  // 先把画面从树上拿掉再停流、释放：停流会改相机的值，画面若还在，下一帧会在已释放的相机上重画而报错。
  void _close() {
    final camera = _camera;
    if (camera == null) return;
    _generation++;
    _interaction++;
    _wantedZoom = null;
    unawaited(_fallback?.dispose());
    _fallback = null;
    unawaited(_luxSubscription?.cancel());
    _luxSubscription = null;
    _sensorLux = null;
    _meter?.cancel();
    _tapEnd?.cancel();
    _exposure = null;
    setState(() {
      _camera = null;
      _tap = null;
    });
    widget.onCamera(null, null, null);
    _closing = _release(camera);
  }

  Future<void> _release(CameraController camera) async {
    try {
      if (camera.value.isStreamingImages) await camera.stopImageStream();
    } catch (error, stack) {
      campusLog('[QrScan] action=stopStream errorType=${error.runtimeType}\n$stack');
    }
    try {
      await camera.dispose();
    } catch (error, stack) {
      campusLog('[QrScan] action=dispose errorType=${error.runtimeType}\n$stack');
    }
  }

  // 上一帧还在解时丢掉新来的帧：只解最新的，不排队。
  void _onFrame(CameraImage image, int generation) {
    if (_busy || generation != _generation) return;
    _busy = true;
    unawaited(_scan(image, generation));
  }

  Future<void> _scan(CameraImage image, int generation) async {
    try {
      _observe(image);
      final raw = await _decode(image, generation);
      if (!mounted || generation != _generation || raw == null || raw.isEmpty) return;
      // 码一直在画面里时每一帧都会认出：只在换了内容时记一次（不记内容本身）。
      if (campusDiagnostics && raw != _lastCode) {
        campusLog('[QrScan] action=decoded ms=${widget.now().difference(_readyAt!).inMilliseconds} ev=${_exposure?.offset} torch=${widget.torch} dark=${_exposure?.dark}');
      }
      _interaction++; // 在途自动对焦回来不能再拉近已识别的码。
      _tracking.decoded(widget.now());
      _lastCode = raw;
      widget.onCode(raw);
      await Future<void>.delayed(_afterCode);
    } catch (error, stack) {
      if (!mounted || generation != _generation) return;
      // 每一帧都可能撞上同一个错，只记第一次。
      if (!_frameFailed) campusLog('[QrScan] action=frame errorType=${error.runtimeType}\n$stack');
      _frameFailed = true;
    } finally {
      await Future<void>.delayed(_betweenFrames);
      _busy = false;
    }
  }

  Future<String?> _decode(CameraImage image, int generation) async {
    final interaction = _interaction;
    final frameZoom = _zoom;
    final rotation = _camera == null ? 0 : _frameRotation(_camera!);
    if (widget.decode case final decode?) {
      final raw = await decode(image);
      if (raw != null || widget.fallback == null) return raw;
    } else {
      if (!_decoderReady) return null;
      final code = await zx.processCameraImage(image, DecodeParams(imageFormat: cameraImageFormat(image), format: Format.qrCode, width: image.width, height: image.height, tryHarder: true, tryDownscale: true, tryInverted: true));
      if (code.isValid) return code.text;
    }
    if (!mounted || generation != _generation) return null;
    final plane = image.planes.first;
    return (_fallback ??= widget.fallback?.call() ?? QrFallback(now: widget.now)).read(QrPixels(
      plane.bytes, image.width, image.height,
      format: image.format.group == ImageFormatGroup.bgra8888 ? QrPixelFormat.bgra : QrPixelFormat.gray,
      rowStride: plane.bytesPerRow,
      rotation: rotation,
    ), onCandidates: (candidates) {
      if (mounted && generation == _generation && interaction == _interaction && frameZoom == _zoom) {
        unawaited(_track(candidates, Size(image.width.toDouble(), image.height.toDouble())));
      }
    });
  }

  int _frameRotation(CameraController camera) {
    if (defaultTargetPlatform != TargetPlatform.android) return 0;
    final degrees = switch (camera.value.deviceOrientation) {
      DeviceOrientation.portraitUp => 0,
      DeviceOrientation.portraitDown => 180,
      DeviceOrientation.landscapeLeft => 90,
      DeviceOrientation.landscapeRight => 270,
    };
    return (camera.description.sensorOrientation - degrees + 360) % 360;
  }

  Future<void> _track(List<Rect> candidates, Size imageSize) async {
    final camera = _camera;
    if (camera == null || _trackingOperation != null || _zooming != null) return;
    final action = _tracking.observe(candidates, widget.now(), zoom: _zoom, maxZoom: _maxZoom, imageSize: imageSize);
    if (_tracking.target case final target?) {
      _lightTarget = target;
      _lightTargetAt = widget.now();
      _lightImageSize = imageSize;
    }
    if (campusDiagnostics && (_lastTrackingLog == null || widget.now().difference(_lastTrackingLog!) >= const Duration(seconds: 2))) {
      _lastTrackingLog = widget.now();
      campusLog('[QrScan] action=candidates count=${candidates.length} central=${candidates.where((r) => qrCentralSmallTarget(r, imageSize)).length} frame=${imageSize.width.toInt()}x${imageSize.height.toInt()} zoom=$_zoom next=${action?.zoom}');
    }
    if (action == null) return;
    if (action.reset) {
      _interaction++; // 复位要取消旧的追焦，旧回调不再改新状态。
      _lightTarget = null;
    }
    final interaction = _interaction;
    final operation = _trackingOperation = Object();
    try {
      final previousZoom = _zoom;
      // CameraX 的点对焦可能等数秒，不能让它挡住变焦；先拉近，再把焦点换算到裁切后的画面。
      if (action.zoom case final zoom?) await _setZoom(zoom);
      if (!mounted || !identical(camera, _camera) || interaction != _interaction) return;
      if (action.reset || action.focus != null) {
        final adjusted = action.focus == null ? null : _center + (action.focus! - _center) * (_zoom / previousZoom);
        final point = adjusted == null ? null : qrRotatePoint(adjusted, _frameRotation(camera));
        unawaited(_focusTarget(camera, point, interaction));
      }
      if (!mounted || !identical(camera, _camera) || interaction != _interaction) return;
      if (campusDiagnostics && mounted && identical(camera, _camera)) campusLog('[QrScan] action=tracking zoom=$_zoom reset=${action.reset}');
    } finally {
      if (identical(_trackingOperation, operation)) _trackingOperation = null;
    }
  }

  // CameraX 改 AE 点会保留旧 AF 点并再次等它合焦。先撤掉旧 AF，再设新 AE/AF；
  // 新动作可以取消旧动作，旧回调按令牌丢弃，不把正常取消误记成设备不支持。变焦始终不等待合焦。
  Future<void> _focusTarget(CameraController camera, Offset? point, int interaction) async {
    // iOS 插件设置新点时会重新启用连续 AF，无需先向中央再扫一遍。
    final cancel = point == null || (defaultTargetPlatform == TargetPlatform.android && (_trackedFocus != null || _focusOperation != null));
    final operation = _focusOperation = Object();
    bool current() => mounted && identical(camera, _camera) && interaction == _interaction && identical(_focusOperation, operation);
    _trackedFocus = point;
    final started = widget.now();
    try {
      if (cancel && camera.value.focusPointSupported && !_focusFailed) await camera.setFocusPoint(null);
      if (!current()) return;
      if (camera.value.exposurePointSupported && !_meterFailed) {
        try {
          await camera.setExposurePoint(point ?? _center);
          if (current()) _exposure?.settle(widget.now());
        } catch (error, stack) {
          if (!current()) return;
          _meterFailed = true;
          campusLog('[QrScan] action=meter errorType=${error.runtimeType}\n$stack');
        }
      }
      if (!current()) return;
      if (point != null && camera.value.focusPointSupported && !_focusFailed) await camera.setFocusPoint(point);
      if (current() && campusDiagnostics) {
        campusLog('[QrScan] action=targetFocus ms=${widget.now().difference(started).inMilliseconds} x=${point?.dx.toStringAsFixed(2)} y=${point?.dy.toStringAsFixed(2)} zoom=$_zoom');
      }
    } catch (error, stack) {
      if (!current()) return;
      _focusFailed = true;
      campusLog('[QrScan] action=trackingFocus errorType=${error.runtimeType}${error is CameraException ? ' code=${error.code}' : ''}\n$stack');
    } finally {
      if (identical(_focusOperation, operation)) _focusOperation = null;
    }
  }

  // 手势与快捷倍率共用一个串行入口：连续手势只保留最后一个值，旧相机的回调不改新相机。
  Future<void> setZoom(double zoom) async {
    final interaction = ++_interaction;
    final camera = _camera;
    _tracking.manual(widget.now(), zoom: true);
    _lightTarget = null;
    await _setZoom(zoom);
    if (camera != null && mounted && identical(camera, _camera) && interaction == _interaction) unawaited(_focusTarget(camera, null, interaction));
  }

  Future<void> _setZoom(double zoom) {
    _wantedZoom = zoom.clamp(_minZoom, _maxZoom);
    if (_zooming case final pending?) return pending;
    final pending = _zooming = _drainZoom();
    unawaited(pending.whenComplete(() {
      if (identical(_zooming, pending)) _zooming = null;
    }));
    return pending;
  }

  Future<void> _drainZoom() async {
    final camera = _camera;
    if (camera == null) { _wantedZoom = null; return; }
    while (_wantedZoom != null && mounted && identical(camera, _camera)) {
      final next = _wantedZoom!;
      _wantedZoom = null;
      if ((next - _zoom).abs() < .01) continue;
      try {
        await camera.setZoomLevel(next);
        if (!mounted || !identical(camera, _camera)) return;
        if (_lightTarget case final target?) {
          final factor = next / _zoom;
          _lightTarget = Rect.fromCenter(center: _center + (target.center - _center) * factor, width: target.width * factor, height: target.height * factor);
        }
        _zoom = next;
        _exposure?.settle(widget.now());
        widget.onZoom?.call(next);
      } catch (error, stack) {
        if (!mounted || !identical(camera, _camera)) return;
        // 自动变焦失败后停止争抢控制；手动仍可再试。
        _tracking.manual(widget.now(), zoom: true);
        campusLog('[QrScan] action=zoom errorType=${error.runtimeType}\n$stack');
      }
    }
  }

  void _observe(CameraImage image) {
    final (camera, exposure) = (_camera, _exposure);
    if (camera == null || exposure == null || _zooming != null || _exposureOperation != null) return;
    final plane = image.planes.first;
    final light = measureQrLight(
      plane.bytes,
      width: image.width,
      height: image.height,
      rowStride: plane.bytesPerRow,
      pixelStride: image.format.group == ImageFormatGroup.bgra8888 ? 4 : 1,
      focus: _focus,
      target: _lightTargetAt != null && widget.now().difference(_lightTargetAt!) < const Duration(milliseconds: 1500) &&
          _lightImageSize == Size(image.width.toDouble(), image.height.toDouble()) ? _lightTarget : null,
    );
    final wasDark = exposure.dark;
    final lux = _sensorLux ?? _frameLux(image, exposure.offset);
    final target = exposure.observe(light, widget.now(), torch: widget.torch, lux: lux);
    if (target != null) {
      if (campusDiagnostics) {
        campusLog('[QrScan] action=exposure ev=${target.toStringAsFixed(2)} clipped=${light.focusClipped.toStringAsFixed(2)} bright=${light.focusBright} low=${light.focusDark} target=${light.targeted} local=${light.localClipped.toStringAsFixed(2)} mean=${light.mean.round()}');
      }
      final operation = _exposureOperation = Object();
      unawaited(camera.setExposureOffset(target).then<void>((actual) {
        if (mounted && identical(camera, _camera)) exposure.applied(actual, widget.now());
      }, onError: (Object error, StackTrace stack) {
        if (!mounted || !identical(camera, _camera)) return;
        exposure.stopAdjusting();
        campusLog('[QrScan] action=exposureOffset errorType=${error.runtimeType}\n$stack');
      }).whenComplete(() {
        if (identical(operation, _exposureOperation)) _exposureOperation = null;
      }));
    }
    if (exposure.dark != wasDark) {
      if (campusDiagnostics) campusLog('[QrScan] action=dark dark=${exposure.dark} lux=${lux?.round()} mean=${light.mean.round()} bright=${light.focusBright}');
      widget.onDark(exposure.dark);
    }
  }

  // 没有光线传感器时流直接结束，_sensorLux 留空，按画面亮度判断。
  void _listenLux() {
    _luxSubscription = _ambientLight.receiveBroadcastStream().listen(
      (value) => _sensorLux = (value as num).toDouble(),
      onError: (Object error, StackTrace stack) => campusLog('[QrScan] action=ambientLight errorType=${error.runtimeType}\n$stack'),
    );
  }

  // iOS 每帧带光圈、快门时间与感光度（安卓的相机插件不给，为空）。
  double? _frameLux(CameraImage image, double offset) {
    final (aperture, exposure, iso) = (image.lensAperture, image.sensorExposureTime, image.sensorSensitivity);
    if (aperture == null || exposure == null || iso == null || aperture <= 0 || exposure <= 0 || iso <= 0) return null;
    return qrSceneLux(aperture: aperture, exposureNanoseconds: exposure, iso: iso, offset: offset);
  }

  // 测光对准取景框中间（见文件头第 1 条）；点按对焦的 5 秒里不动。这台相机不支持测光点时只记一次，不再设。
  Future<void> _meterCenter() async {
    final camera = _camera;
    if (camera == null || _meterFailed || _focusOperation != null || _trackedFocus != null || (_tapEnd?.isActive ?? false) || !camera.value.exposurePointSupported) return;
    final interaction = _interaction;
    try {
      await camera.setExposurePoint(_trackedFocus ?? _center);
    } catch (error, stack) {
      if (!mounted || !identical(camera, _camera) || interaction != _interaction || _focusOperation != null || _trackedFocus != null) return;
      _meterFailed = true;
      campusLog('[QrScan] action=meter errorType=${error.runtimeType}\n$stack');
    }
  }

  // 点画面对焦（见文件头第 4 条）：position 是本组件里的位置，按画面的 cover 裁切换算成画面上的比例。
  // 测光点与对焦点都设不了的相机点了没有反应，不画圈。
  Future<void> focusAt(Offset position) async {
    final camera = _camera;
    if (camera == null || _shown.isEmpty || (_meterFailed && _focusFailed)) return;
    final interaction = ++_interaction;
    _tracking.manual(widget.now());
    _lightTarget = null;
    final point = Offset(
      ((position.dx + (_shown.width - _view.width) / 2) / _shown.width).clamp(0, 1),
      ((position.dy + (_shown.height - _view.height) / 2) / _shown.height).clamp(0, 1),
    );
    setState(() => _tap = position);
    unawaited(_ring.forward(from: 0));
    _tapEnd?.cancel();
    _tapEnd = Timer(_tapHold, () => unawaited(_endTap(camera)));
    await _focusTarget(camera, point, interaction);
  }

  // 点按的 5 秒到了：撤掉对焦点（回到连续自动对焦），测光回到框中间。
  Future<void> _endTap(CameraController camera) async {
    if (!identical(camera, _camera)) return;
    await _focusTarget(camera, null, ++_interaction);
  }

  @override
  Widget build(BuildContext context) {
    final camera = _camera;
    if (camera == null) return const ColoredBox(color: Colors.black);
    final still = MediaQuery.disableAnimationsOf(context);
    return LayoutBuilder(
      builder: (context, constraints) => ValueListenableBuilder<CameraValue>(
        valueListenable: camera,
        builder: (context, value, _) {
          _view = constraints.biggest;
          _shown = _coverSize(value, _view);
          _focus = widget.focusSide / math.min(_shown.width, _shown.height);
          final tap = _tap;
          return Stack(fit: StackFit.expand, children: [
            ClipRect(child: OverflowBox(minWidth: _shown.width, maxWidth: _shown.width, minHeight: _shown.height, maxHeight: _shown.height, child: CameraPreview(camera))),
            if (tap != null)
              Positioned(
                left: tap.dx - 36,
                top: tap.dy - 36,
                child: IgnorePointer(child: AnimatedBuilder(
                  animation: _ring,
                  builder: (context, child) {
                    final progress = _ring.value;
                    return Opacity(
                      opacity: progress < .7 ? 1 : (1 - (progress - .7) / .3).clamp(0, 1),
                      child: Transform.scale(scale: still ? 1 : 1.3 - .3 * Curves.easeOut.transform(math.min(1, progress / .3)), child: child),
                    );
                  },
                  child: Container(width: 72, height: 72, decoration: BoxDecoration(shape: BoxShape.circle, border: Border.all(color: Colors.white, width: 2))),
                )),
              ),
          ]);
        },
      ),
    );
  }
}

// 相机画面按 cover 铺满 view 时的大小：横竖跟 CameraPreview 自己判断的方向一致（同原来取景组件的算法），否则画面会被拉伸。
Size _coverSize(CameraValue value, Size view) {
  final orientation = value.previewPauseOrientation ?? value.lockedCaptureOrientation ?? value.deviceOrientation;
  // 只读相机报的方向，不改屏幕方向；屏幕方向的设置入口由 test/shell_layout_test.dart 守护。
  final landscape = orientation != DeviceOrientation.portraitUp && orientation != DeviceOrientation.portraitDown;
  final aspect = landscape ? value.aspectRatio : 1 / value.aspectRatio;
  return view.width / view.height > aspect ? Size(view.width, view.width / aspect) : Size(view.height * aspect, view.height);
}
