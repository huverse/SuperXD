import 'dart:async';
import 'dart:typed_data';

import 'package:wxscan/wxscan.dart';

import 'package:superxd/domain/campus_log.dart';

// [人工决策-2026-11-29 22:11:51] 用户选 wxscan 补认：保留 zxing-cpp 先解，失败再用微信算法的 Rust 移植版，取景与相册共用。
// 电脑上显示的饮水机照片，码上边紧贴深色边框，zxing-cpp 原图认不出、补白边后能认；wxscan 原图可解，且比 OpenCV 接法小。
// 不带识别模型、不下载内容，像素只在内存里交给后台线程；pubspec 关闭图片格式解码（相册继续用系统解码器，保留 HEIC 支持）。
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
}

abstract interface class QrFallbackReader {
  Future<String?> read(QrPixels pixels);
  Future<void> dispose();
}

class _WechatReader implements QrFallbackReader {
  _WechatReader(this.scanner);
  final WxScanner scanner;
  static Future<QrFallbackReader> open() async => _WechatReader(await WxScanner.create());

  @override
  Future<String?> read(QrPixels pixels) async {
    final outcome = await scanner.scanPixels(pixels.packed(), pixels.width, pixels.height, format: switch (pixels.format) {
      QrPixelFormat.gray => WxPixelFormat.gray,
      QrPixelFormat.rgba => WxPixelFormat.rgba,
      QrPixelFormat.bgra => WxPixelFormat.bgra,
    });
    return outcome.results.where((result) => result.text.isNotEmpty).firstOrNull?.text;
  }

  @override
  Future<void> dispose() => scanner.dispose();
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

  Future<String?> read(QrPixels pixels) async {
    if (_closed || _failed || _pending != null) return null;
    final now = _now();
    if (_next != null && now.isBefore(_next!)) return null;
    _next = now.add(const Duration(milliseconds: 500));
    try {
      return await (_pending = _read(pixels));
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

  Future<String?> _read(QrPixels pixels) async {
    final reader = await (_reader ??= _open());
    if (_closed) return null;
    final watch = Stopwatch()..start();
    final raw = await reader.read(pixels);
    if (_closed) return null;
    if (raw != null && raw != _lastCode && campusDiagnostics) campusLog('[QrScan] action=fallbackDecoded ms=${watch.elapsedMilliseconds}');
    if (raw != null) _lastCode = raw;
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
