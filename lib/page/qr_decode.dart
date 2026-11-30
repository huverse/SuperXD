import 'dart:async';

import 'package:flutter/services.dart';

import 'package:wxscan/wxscan.dart';

import 'package:superxd/domain/campus_log.dart';

// [人工决策-2026-11-29 22:11:51] 用户选 wxscan 补认：保留 zxing-cpp 先解，失败再用微信算法的 Rust 移植版，取景与相册共用。
// 电脑上显示的饮水机照片，码上边紧贴深色边框，zxing-cpp 原图认不出、补白边后能认；wxscan 原图可解，且比 OpenCV 接法小。
// [人工决策-2026-11-30 12:18:13] 用户选择内置定位与小码增强模型，供远处二维码的自动追踪、对焦和拉近使用；取代上一轮不带模型的取舍。
// 模型随安装包提供，不下载内容，像素只在内存里交给后台线程；pubspec 关闭图片格式解码（相册继续用系统解码器，保留 HEIC 支持）。
enum QrPixelFormat { gray, rgba, bgra }

class QrPixels {
  const QrPixels(this.bytes, this.width, this.height, {this.format = QrPixelFormat.gray, required this.rowStride});
  final Uint8List bytes;
  final int width, height, rowStride;
  final QrPixelFormat format;

  // 相机的行可能有填充，最后一行又不一定补满。按有效像素打包，不能把行尾当下一行，也不能把缺少的末尾填充当坏帧。
  Uint8List packed() {
    final rowBytes = width * (format == QrPixelFormat.gray ? 1 : 4);
    if (width <= 0 || height <= 0 || rowStride < rowBytes || bytes.length < (height - 1) * rowStride + rowBytes) {
      throw const FormatException('invalid camera plane');
    }
    if (rowStride == rowBytes) return Uint8List.sublistView(bytes, 0, rowBytes * height);
    final result = Uint8List(rowBytes * height);
    for (var row = 0; row < height; row++) {
      result.setRange(row * rowBytes, (row + 1) * rowBytes, bytes, row * rowStride);
    }
    return result;
  }
  // 精查中央半幅时按有效行裁出，兼容亮度与 RGBA/BGRA 的行尾填充。
  QrPixels crop(int left, int top, int cropWidth, int cropHeight) {
    if (left < 0 || top < 0 || cropWidth <= 0 || cropHeight <= 0 || left + cropWidth > width || top + cropHeight > height) {
      throw const FormatException('invalid camera crop');
    }
    final data = packed(), stride = format == QrPixelFormat.gray ? 1 : 4;
    final rowBytes = cropWidth * stride, out = Uint8List(cropWidth * cropHeight * stride);
    for (var y = 0; y < cropHeight; y++) {
      out.setRange(y * rowBytes, (y + 1) * rowBytes, data, ((top + y) * width + left) * stride);
    }
    return QrPixels(out, cropWidth, cropHeight, format: format, rowStride: rowBytes);
  }

}

abstract interface class QrFallbackReader {
  Future<String?> read(QrPixels pixels);
  List<Rect> get candidates;
  Future<void> dispose();
}

class _WechatReader implements QrFallbackReader {
  _WechatReader(this.scanner);
  final WxScanner scanner;
  WxScanner? _plain;
  @override
  List<Rect> candidates = const [];

  static Future<QrFallbackReader> open() async {
    try {
      // AssetBundle 在缓存命中时可能同步完成；包一层 async，让 Future.wait 的计数先建好。
      final weights = await Future.wait(['detect', 'sr'].map((name) async => rootBundle.load('assets/qr_models/$name.tflite')));
      final scanner = await WxScanner.create(detectModel: Uint8List.sublistView(weights[0]), srModel: Uint8List.sublistView(weights[1]));
      if (!scanner.hasModels) campusLog('[QrScan] action=models errorType=ModelsUnavailable');
      return _WechatReader(scanner);
    } catch (error, stack) {
      campusLog('[QrScan] action=models errorType=${error.runtimeType}\n$stack');
      return _WechatReader(await WxScanner.create());
    }
  }

  @override
  Future<String?> read(QrPixels pixels) async {
    final bytes = pixels.packed();
    final format = switch (pixels.format) {
      QrPixelFormat.gray => WxPixelFormat.gray,
      QrPixelFormat.rgba => WxPixelFormat.rgba,
      QrPixelFormat.bgra => WxPixelFormat.bgra,
    };
    final outcome = await scanner.scanPixels(bytes, pixels.width, pixels.height, format: format);
    // 无模型时返回的是整帧假候选，不能交给自动变焦。
    candidates = scanner.hasDetector ? [for (final quad in outcome.candidates)
      Rect.fromLTRB(quad.bounds.left / pixels.width, quad.bounds.top / pixels.height, quad.bounds.right / pixels.width, quad.bounds.bottom / pixels.height)] : const [];
    var raw = outcome.results.where((result) => result.text.isNotEmpty).firstOrNull?.text;
    if (raw != null || !scanner.hasDetector) return raw;
    // 整帧模型会缩到约 400×400 的面积，小码容易丢失。没有局部候选时精查中央半幅，再映射回原帧。
    // 一轮最多加一次；已有稳定小候选无需再算，外侧目标仍由整帧路径覆盖。
    if (!candidates.any((r) => r.width < .3 && r.height < .3) && pixels.width >= 4 && pixels.height >= 4) {
      final left = pixels.width ~/ 4, top = pixels.height ~/ 4;
      final crop = pixels.crop(left, top, pixels.width ~/ 2, pixels.height ~/ 2);
      final detail = await scanner.scanPixels(crop.packed(), crop.width, crop.height, format: format);
      raw = detail.results.where((result) => result.text.isNotEmpty).firstOrNull?.text;
      candidates = [...candidates, for (final q in detail.candidates)
        Rect.fromLTRB((left + q.bounds.left) / pixels.width, (top + q.bounds.top) / pixels.height,
          (left + q.bounds.right) / pixels.width, (top + q.bounds.bottom) / pixels.height)];
      if (raw != null) return raw;
    }
    // 模型有漏检：保留上一轮整帧补认，紧贴边框的码不能因加模型退回去。
    final plain = _plain ??= await WxScanner.create();
    final full = await plain.scanPixels(bytes, pixels.width, pixels.height, format: format);
    return full.results.where((result) => result.text.isNotEmpty).firstOrNull?.text;
  }

  @override
  Future<void> dispose() async {
    await scanner.dispose();
    await _plain?.dispose();
  }
}

// 每个相机实例一份，第一次需要补认才建；最多每 500ms 一次，忙时丢新帧、不排队。离开或切后台先拒收，等在途识别结束再释放。
// 出错只记一次并停用这一份补认，zxing-cpp 仍能继续；重新开相机会建新的一份。
class QrFallback {
  QrFallback({Future<QrFallbackReader> Function()? open, DateTime Function()? now}) : _open = open ?? _WechatReader.open, _now = now ?? DateTime.now;
  final Future<QrFallbackReader> Function() _open;
  final DateTime Function() _now;
  Future<QrFallbackReader>? _reader;
  Future<String?>? _pending;
  Future<void>? _closing;
  DateTime? _next;
  String? _lastCode;
  bool _closed = false, _failed = false;

  Future<String?> read(QrPixels pixels, {void Function(List<Rect>)? onCandidates}) async {
    if (_closed || _failed || _pending != null) return null;
    final now = _now();
    if (_next != null && now.isBefore(_next!)) return null;
    _next = now.add(const Duration(milliseconds: 500));
    try {
      return await (_pending = _read(pixels, onCandidates));
    } catch (error, stack) {
      if (!_closed) {
        _failed = true;
        campusLog('[QrScan] action=fallback errorType=${error.runtimeType}\n$stack');
      }
      return null;
    } finally {
      _pending = null;
    }
  }

  Future<String?> _read(QrPixels pixels, void Function(List<Rect>)? onCandidates) async {
    final reader = await (_reader ??= _open());
    if (_closed) return null;
    final watch = Stopwatch()..start();
    final raw = await reader.read(pixels);
    if (_closed) return null;
    if (raw != null && raw != _lastCode && campusDiagnostics) campusLog('[QrScan] action=fallbackDecoded ms=${watch.elapsedMilliseconds}');
    if (raw != null) _lastCode = raw;
    if (raw == null) onCandidates?.call(reader.candidates);
    return raw;
  }

  Future<void> dispose() {
    _closed = true;
    return _closing ??= _dispose();
  }

  Future<void> _dispose() async {
    try {
      await _pending;
    } catch (_) {
      // read 已记录识别错误；释放仍要继续。
    }
    try {
      await (await _reader)?.dispose();
    } catch (error, stack) {
      if (!_failed) campusLog('[QrScan] action=fallbackDispose errorType=${error.runtimeType}\n$stack');
    }
  }
}
