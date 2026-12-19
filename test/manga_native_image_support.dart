import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:archive/archive.dart' show getCrc32;

// 64 行循环一次，颜色随横纵坐标变化，便于发现取错页、跨行偏移、忽略采样或遗漏预乘。
Uint8List mangaStrip(int width, int height) {
  final stride = 1 + width * 4;
  final rows = Uint8List(stride * 64);
  for (var y = 0; y < 64; y++) {
    for (var x = 0; x < width; x++) {
      final offset = y * stride + 1 + x * 4;
      rows[offset] = 200;
      rows[offset + 1] = 2 * y;
      rows[offset + 2] = 2 * (x % 128);
      rows[offset + 3] = 128;
    }
  }
  return mangaTestPng(width, height, (sink) {
    for (var y = 0; y < height; y += 64) {
      sink.add(y + 64 <= height ? rows : Uint8List.sublistView(rows, 0, (height - y) * stride));
    }
  });
}

// 分段压缩，不在构造夹具时分配整图 RGBA。每行首字节为 PNG 过滤器 0。
Uint8List mangaTestPng(int width, int height, void Function(ByteConversionSink) writeRows) {
  final png = BytesBuilder()..add([137, 80, 78, 71, 13, 10, 26, 10]);
  Uint8List u32(int n) => (ByteData(4)..setUint32(0, n)).buffer.asUint8List();
  void chunk(String type, List<int> bytes) {
    png
      ..add(u32(bytes.length))
      ..add(type.codeUnits)
      ..add(bytes)
      ..add(u32(getCrc32(bytes, getCrc32(type.codeUnits))));
  }

  chunk('IHDR', [...u32(width), ...u32(height), 8, 6, 0, 0, 0]);
  final sink = ZLibEncoder(level: 1).startChunkedConversion(ByteConversionSink.withCallback((data) => chunk('IDAT', data)));
  writeRows(sink);
  sink.close();
  chunk('IEND', const []);
  return png.takeBytes();
}
