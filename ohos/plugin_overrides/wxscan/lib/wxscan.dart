import 'dart:async';
import 'dart:typed_data';

/// Minimal HarmonyOS no-op stub matching the public API of package:wxscan.
///
/// HarmonyOS QR decoding uses native @kit.ScanKit instead of bundling Rust +
/// TensorFlow Lite binaries.
class ScanPoint {
  const ScanPoint(this.dx, this.dy);

  final double dx;
  final double dy;

  @override
  bool operator ==(Object other) =>
      other is ScanPoint && other.dx == dx && other.dy == dy;

  @override
  int get hashCode => Object.hash(dx, dy);
}

extension ScanQuad on List<ScanPoint> {
  ScanPoint get centre {
    if (isEmpty) return const ScanPoint(0, 0);
    var x = 0.0, y = 0.0;
    for (final p in this) {
      x += p.dx;
      y += p.dy;
    }
    return ScanPoint(x / length, y / length);
  }

  ({double left, double top, double right, double bottom}) get bounds {
    if (isEmpty) return (left: 0, top: 0, right: 0, bottom: 0);
    var left = first.dx, right = first.dx;
    var top = first.dy, bottom = first.dy;
    for (final p in skip(1)) {
      if (p.dx < left) left = p.dx;
      if (p.dx > right) right = p.dx;
      if (p.dy < top) top = p.dy;
      if (p.dy > bottom) bottom = p.dy;
    }
    return (left: left, top: top, right: right, bottom: bottom);
  }

  double get longestSide {
    final b = bounds;
    final w = b.right - b.left;
    final h = b.bottom - b.top;
    return w > h ? w : h;
  }
}

class ScanResult {
  ScanResult({
    required this.text,
    required this.bytes,
    required this.charset,
    required this.corners,
    required this.version,
    required this.ecLevel,
    required this.charsetMode,
    required this.binaryMethod,
  });

  final String text;
  final Uint8List bytes;
  final String charset;
  final List<ScanPoint> corners;
  final int version;
  final String ecLevel;
  final String charsetMode;
  final int binaryMethod;
}

class ScanOutcome {
  const ScanOutcome({
    required this.results,
    required this.candidates,
    required this.width,
    required this.height,
  });

  static const empty = ScanOutcome(
    results: [],
    candidates: [],
    width: 0,
    height: 0,
  );

  final List<ScanResult> results;
  final List<List<ScanPoint>> candidates;
  final int width;
  final int height;

  bool get isEmpty => results.isEmpty && candidates.isEmpty;
  bool get hasUndecodable => results.isEmpty && candidates.isNotEmpty;
}

enum PictureReadFailure { unreadable, unsupportedFormat }

class PictureUnreadable implements Exception {
  const PictureUnreadable(this.path, this.failure);
  final String? path;
  final PictureReadFailure failure;
}

enum WxPixelFormat {
  gray(0, 1),
  rgb(1, 3),
  rgba(2, 4),
  bgr(3, 3),
  bgra(4, 4);

  const WxPixelFormat(this.nativeValue, this.bytesPerPixel);
  final int nativeValue;
  final int bytesPerPixel;
}

ScanOutcome parseFrameJson(String json) => ScanOutcome.empty;

class WxScanner {
  WxScanner._();

  final bool hasDetector = false;
  final bool hasSuperResolution = false;
  bool get hasModels => false;
  static int get liveCount => 0;

  double scaleFactor = -1;
  double confidenceThreshold = -1;
  double nmsThreshold = -1;

  static Future<WxScanner> create({
    Uint8List? detectModel,
    Uint8List? srModel,
    String? detectModelPath,
    String? srModelPath,
  }) async => WxScanner._();

  static Future<R> use<R>(
    FutureOr<R> Function(WxScanner scanner) body, {
    Uint8List? detectModel,
    Uint8List? srModel,
    String? detectModelPath,
    String? srModelPath,
  }) async {
    final scanner = await create(
      detectModel: detectModel,
      srModel: srModel,
      detectModelPath: detectModelPath,
      srModelPath: srModelPath,
    );
    try {
      return await body(scanner);
    } finally {
      await scanner.dispose();
    }
  }

  Future<ScanOutcome> scanGray(Uint8List gray, int width, int height) async =>
      ScanOutcome.empty;

  Future<ScanOutcome> scanPixels(
    Uint8List pixels,
    int width,
    int height, {
    WxPixelFormat format = WxPixelFormat.rgba,
  }) async => ScanOutcome.empty;

  Future<ScanOutcome> scanFrame(
    Uint8List data,
    int width,
    int height, {
    int? rowStride,
    int rotation = 0,
    bool mirror = false,
  }) async => ScanOutcome.empty;

  Future<ScanOutcome> scanPath(String path) async => ScanOutcome.empty;
  ScanOutcome scanPathSync(String path) => ScanOutcome.empty;
  Future<ScanOutcome> scanImage(Uint8List data) async => ScanOutcome.empty;
  ScanOutcome scanImageSync(Uint8List data) => ScanOutcome.empty;
  ScanOutcome scanGraySync(Uint8List gray, int width, int height) =>
      ScanOutcome.empty;

  ScanOutcome scanPixelsSync(
    Uint8List pixels,
    int width,
    int height, {
    WxPixelFormat format = WxPixelFormat.rgba,
  }) => ScanOutcome.empty;

  ScanOutcome scanFrameSync(
    Uint8List data,
    int width,
    int height, {
    int? rowStride,
    int rotation = 0,
    bool mirror = false,
  }) => ScanOutcome.empty;

  Future<void> dispose() async {}
}
