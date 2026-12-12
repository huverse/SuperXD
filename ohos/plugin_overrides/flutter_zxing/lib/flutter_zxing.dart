import 'dart:typed_data';

import 'package:camera/camera.dart';
export 'package:camera/camera.dart';

/// Minimal HarmonyOS no-op stub matching the symbols of package:flutter_zxing
/// imported by lib/page/qr_scan_page.dart and lib/page/qr_camera.dart.
abstract final class Format {
  static const int qrCode = 1 << 13;
  static const int any = 0xFFFF;
}

abstract final class ImageFormat {
  static const int lum = 0;
  static const int rgb = 1;
  static const int bgr = 2;
  static const int rgbx = 3;
  static const int xrgb = 4;
  static const int bgrx = 5;
  static const int xbgr = 6;
  static const int rgba = 3;
}

int cameraImageFormat(CameraImage image) => ImageFormat.lum;

class DecodeParams {
  const DecodeParams({
    this.imageFormat = ImageFormat.lum,
    this.format = Format.any,
    this.width = 0,
    this.height = 0,
    this.cropLeft = 0,
    this.cropTop = 0,
    this.cropWidth = 0,
    this.cropHeight = 0,
    this.tryHarder = false,
    this.tryRotate = true,
    this.tryInverted = false,
    this.tryDownscale = false,
    this.isMultiScan = false,
  });

  final int imageFormat;
  final int format;
  final int width;
  final int height;
  final int cropLeft;
  final int cropTop;
  final int cropWidth;
  final int cropHeight;
  final bool tryHarder;
  final bool tryRotate;
  final bool tryInverted;
  final bool tryDownscale;
  final bool isMultiScan;
}

class Code {
  const Code({this.isValid = false, this.text});
  final bool isValid;
  final String? text;
}

class Zxing {
  const Zxing();

  Future<void> startCameraProcessing() async {}
  void stopCameraProcessing() {}

  Code readBarcode(Uint8List bytes, DecodeParams params) => const Code();

  Future<Code> processCameraImage(
    CameraImage image,
    DecodeParams params,
  ) async => const Code();
}

const zx = Zxing();
