import 'dart:convert';
import 'dart:isolate';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:http/http.dart' as http;
import 'package:image/image.dart' as image;
import 'package:superxd/gateway/anime/anime_gateway_http.dart';

export 'package:superxd/gateway/anime/anime_gateway_http.dart'
    show AnimeGatewayError, AnimeGatewayException;

/// [人工决策-2026-12-23 19:05:06] 本地图仅上传校正方向并脱敏的 JPEG。
/// 链接搜索会把用户选择的公网图片地址交给 trace.moe，不在本机下载原图。
final class AnimeTraceMoeClient {
  AnimeTraceMoeClient({
    http.Client? client,
    AnimeBeforeRequest? onBeforeRequest,
    String? apiKey,
  }) : _apiKey = apiKey?.trim() ?? '',
       _http = AnimeGatewayHttp(
         'AnimeTrace',
         client: client,
         onBeforeRequest: onBeforeRequest,
       );

  final AnimeGatewayHttp _http;
  final String _apiKey;
  static const maxInputBytes = 25 << 20;
  static const maxUploadBytes = 4 << 20;
  static const maxEdge = 1280;

  Future<List<AnimeTraceResult>> searchByImageBytes(Uint8List bytes, {Future<void>? cancel}) async {
    if (bytes.length > maxInputBytes) {
      throw const AnimeGatewayException(AnimeGatewayError.tooLarge);
    }
    if (bytes.isEmpty) throw _invalidImage;
    final generation = _http.generation;
    _http.checkGeneration(generation);
    final input = TransferableTypedData.fromList([bytes]);
    final jpeg = await _encode(input, cancel);
    // 用户可能在解码期间撤回本次识别，旧图不能交给新的请求代次。
    _http.checkGeneration(generation);
    if (jpeg.length > maxUploadBytes) {
      throw const AnimeGatewayException(AnimeGatewayError.tooLarge);
    }
    return _search(jpeg: jpeg, cancel: cancel);
  }

  Future<List<AnimeTraceResult>> searchByImageUrl(String url, {Future<void>? cancel}) async {
    final uri = animePublicUri(url);
    if (uri == null) throw _invalidImage;
    return _search(url: uri, cancel: cancel);
  }

  Future<List<AnimeTraceResult>> _search({Uint8List? jpeg, Uri? url, Future<void>? cancel}) async {
    if (_apiKey.contains(RegExp(r'[^!-~]'))) throw _invalidImage;
    final body = await _http.send(
      'POST',
      Uri.https('api.trace.moe', '/search', {
        'anilistInfo': '2',
        if (url != null) 'url': url.toString(),
      }),
      followRedirects: false,
      action: 'search',
      headers: {
        if (_apiKey.isNotEmpty) 'x-trace-key': _apiKey,
        if (jpeg != null) 'Content-Type': 'image/jpeg',
      },
      bodyBytes: jpeg,
      cancel: cancel,
      timeout: const Duration(seconds: 30),
      limit: 2 << 20,
    );
    return _results(body);
  }

  void cancelPending() => _http.cancelPending();
  void close() => _http.close();
}

const _invalidImage = AnimeGatewayException(AnimeGatewayError.invalidInput);

// 单次撤回要能停止大图解码，不能让它和下一次选择同时占用内存。
Future<Uint8List> _encode(TransferableTypedData input, Future<void>? cancel) async {
  final result = ReceivePort();
  Isolate? worker;
  try {
    worker = await Isolate.spawn(_encodeImage, (result.sendPort, input),
        onExit: result.sendPort, onError: result.sendPort);
    const stopped = AnimeGatewayException(AnimeGatewayError.cancelled);
    final response = await Future.any<Object?>([
      if (cancel != null) cancel.then<Object?>((_) => stopped),
      result.first,
    ]);
    if (identical(response, stopped)) throw stopped;
    if (response is! Uint8List) throw _invalidImage;
    return response;
  } finally {
    worker?.kill(priority: Isolate.immediate);
    result.close();
  }
}

void _encodeImage((SendPort, TransferableTypedData) args) {
  final (output, input) = args;
  Isolate.exit(output, _prepareImage(input.materialize().asUint8List()));
}

// 同时限制压缩前像素和编码后字节，动画只解第一帧。
const _maxPixels = 16 * 1024 * 1024;
Uint8List _prepareImage(Uint8List bytes) {
  final png = image.PngDecoder(maxPixels: _maxPixels);
  final jpeg = image.JpegDecoder(maxPixels: _maxPixels);
  final webp = image.WebPDecoder()..maxPixels = _maxPixels;
  try {
    image.Image? frame;
    if (png.isValidFile(bytes)) {
      frame = png.decode(bytes, frame: 0);
      frame?.exif.imageIfd.orientation = _pngOrientation(bytes);
    } else if (jpeg.isValidFile(bytes)) {
      // JPEG 解码器已把方向应用到像素并移除该标记。
      frame = jpeg.decode(bytes);
    } else if (webp.isValidFile(bytes)) {
      frame = webp.decode(bytes, frame: 0);
    }
    if (frame == null) throw _invalidImage;
    final orientation = frame.exif.imageIfd.orientation;
    // 重编码器默认写回 EXIF 和 ICC。连同原图缩略图、GPS、相机信息一并丢弃。
    frame
      ..exif = image.ExifData()
      ..iccProfile = null
      ..textData = null;
    if (orientation != null && orientation >= 2 && orientation <= 8) {
      frame.exif.imageIfd.orientation = orientation;
      frame = image.bakeOrientation(frame);
    }
    final edge = math.max(frame.width, frame.height);
    if (edge > AnimeTraceMoeClient.maxEdge) {
      final scale = AnimeTraceMoeClient.maxEdge / edge;
      frame = image.copyResize(
        frame,
        width: math.max(1, (frame.width * scale).round()),
        height: math.max(1, (frame.height * scale).round()),
        interpolation: image.Interpolation.average,
      );
    }
    return image.encodeJpg(frame, quality: 85);
  } catch (_) {
    // 不透出第三方解码器可能包含原图数据的异常文本。
    throw _invalidImage;
  }
}

// image 的 PNG 解码器跳过 eXIf。只读取方向，块内容按 TIFF 交给同一 EXIF 解析器。
int? _pngOrientation(Uint8List bytes) {
  final data = ByteData.sublistView(bytes);
  var offset = 8;
  while (offset + 12 <= bytes.length) {
    final length = data.getUint32(offset);
    final end = offset + 8 + length;
    if (end + 4 > bytes.length) throw _invalidImage;
    final type = data.getUint32(offset + 4);
    if (type == 0x49454e44) break; // IEND
    if (type == 0x65584966) {
      // eXIf
      final chunk = Uint8List.sublistView(bytes, offset + 8, end);
      return image.ExifData.fromInputBuffer(image.InputBuffer(chunk))
          .imageIfd
          .orientation;
    }
    offset = end + 4;
  }
  return null;
}

Uri? _publicUri(Object? value) =>
    value is String ? animePublicUri(value) : null;

/// [episodes] 把单集、多集和未知集数统一为只读列表。时间均为秒。
final class AnimeTraceResult {
  const AnimeTraceResult._({
    required this.anilistId,
    required this.title,
    required this.episodes,
    required this.similarity,
    required this.from,
    required this.to,
    required this.image,
    required this.video,
  });

  final int? anilistId;
  final String title;
  final List<num> episodes;
  final double similarity;
  bool get isLowConfidence => similarity < 0.87;
  final double? from;
  final double? to;
  final Uri? image;
  final Uri? video;

  static AnimeTraceResult? _parse(Object? row) {
    if (row is! Map<String, dynamic>) return null;
    final similarity = row['similarity'];
    if (similarity is! num ||
        !similarity.isFinite ||
        similarity < 0 ||
        similarity > 1) {
      return null;
    }
    final anilist = row['anilist'];
    final info = anilist is Map<String, dynamic> ? anilist : null;
    final id = info?['id'] ?? anilist;
    final titles = info?['title'];
    final episode = row['episode'];
    final candidates = [
      if (titles is Map<String, dynamic>) ...[
        titles['chinese'],
        titles['native'],
        titles['romaji'],
        titles['english'],
      ],
      row['filename'],
    ];
    final episodes = episode is List<dynamic> ? episode : [episode];
    return AnimeTraceResult._(
      anilistId: id is int && id > 0 ? id : null,
      title: candidates
          .whereType<String>()
          .map((s) => s.trim())
          .firstWhere((s) => s.isNotEmpty, orElse: () => ''),
      episodes: List<num>.unmodifiable(
        episodes.whereType<num>().where((n) => n.isFinite && n >= 0),
      ),
      similarity: similarity.toDouble(),
      from: _seconds(row['from']),
      to: _seconds(row['to']),
      image: _publicUri(row['image']),
      video: _publicUri(row['video']),
    );
  }

  static double? _seconds(Object? value) =>
      value is num && value.isFinite && value >= 0 ? value.toDouble() : null;
}

List<AnimeTraceResult> _results(String body) {
  const invalid = AnimeGatewayException(AnimeGatewayError.invalidResponse);
  final Object? data;
  try {
    data = jsonDecode(body);
  } on FormatException {
    throw invalid;
  }
  if (data is! Map<String, dynamic> || (data['error'] ?? '') != '') {
    throw invalid;
  }
  final rows = data['result'];
  if (rows is! List<dynamic>) throw invalid;
  final results = [for (final row in rows) ?AnimeTraceResult._parse(row)];
  if (rows.isNotEmpty && results.isEmpty) throw invalid;
  results.sort((a, b) => b.similarity.compareTo(a.similarity));
  return List.unmodifiable(results);
}
