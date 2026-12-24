import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:http/http.dart' as http;
import 'package:uuid/uuid.dart';

import 'package:superxd/domain/campus_http.dart';
import 'package:superxd/domain/campus_log.dart';
import 'package:superxd/toolbox/lab/panache/panache_models.dart';
import 'package:superxd/toolbox/lab/panache/panache_vault.dart';

// 对接 Panache 独立 Rust 服务（crates/handwriting-server）的 HTTP 客户端：
// 所有请求一律经共用内核 CampusHttp 发出，带显式超时、响应上限、取消中断与开发者请求日志，不写凭据或正文进日志。
class PanacheClient {
  PanacheClient({
    http.Client? client,
    this.pollInterval = const Duration(milliseconds: 350),
    this.generationTimeout = const Duration(minutes: 3),
  }) : _http = CampusHttp('panache', client: client, keepIdle: const Duration(seconds: 45));

  final CampusHttp _http;
  final Duration pollInterval;
  final Duration generationTimeout;
  static const _uuid = Uuid();

  void close() => _http.close();

  Map<String, String> _headers(PanacheEndpoint endpoint, {Map<String, String> extra = const {}}) => {
    'Authorization': 'Bearer ${endpoint.token}',
    'Origin': endpoint.originHeader,
    'Accept': 'application/json',
    ...extra,
  };

  Future<PanacheHealth> health(PanacheEndpoint endpoint, {Future<void>? cancel}) async {
    final healthResp = await _send(
      'GET',
      endpoint.resolve('/api/health'),
      endpoint: endpoint,
      timeout: const Duration(seconds: 12),
      limit: 64 * 1024,
      cancel: cancel,
    );
    final healthJson = _jsonMap(healthResp.bodyBytes);
    final rendering = healthJson['rendering_available'] == true;
    var version = '';
    try {
      final versionResp = await _send(
        'GET',
        endpoint.resolve('/api/version'),
        endpoint: endpoint,
        timeout: const Duration(seconds: 12),
        limit: 64 * 1024,
        cancel: cancel,
      );
      final versionJson = _jsonMap(versionResp.bodyBytes);
      if (versionJson['version'] is String) version = versionJson['version'] as String;
    } on PanacheException catch (error) {
      // 旧版或兼容端缺少 /api/version 时不阻断健康检查，取消仍要终止保存。
      if (error.failure == PanacheFailure.cancelled) rethrow;
    }
    return PanacheHealth(version: version, renderingAvailable: rendering);
  }

  Future<List<String>> fonts(PanacheEndpoint endpoint, {Future<void>? cancel}) async {
    final response = await _send(
      'GET',
      endpoint.resolve('/api/fonts_info'),
      endpoint: endpoint,
      timeout: const Duration(seconds: 12),
      limit: 256 * 1024,
      cancel: cancel,
    );
    final decoded = _decodeJson(response.bodyBytes);
    if (decoded is! List) {
      throw const PanacheException(PanacheFailure.server, '字体列表格式异常');
    }
    return [for (final item in decoded) if (item is String && item.isNotEmpty) item];
  }

  Future<String> extractTextFile(
    PanacheEndpoint endpoint, {
    required String filename,
    required Uint8List bytes,
    Future<void>? cancel,
  }) async {
    if (bytes.length > panacheMaxUploadBytes) {
      throw const PanacheException(PanacheFailure.limitExceeded, '文件超过 20MB 上限');
    }
    final response = await _send(
      'POST',
      endpoint.resolve('/api/textfileprocess'),
      endpoint: endpoint,
      timeout: const Duration(seconds: 45),
      idleTimeout: const Duration(seconds: 20),
      limit: 2 * 1024 * 1024,
      multipart: (
        fields: const {},
        files: [http.MultipartFile.fromBytes('file', bytes, filename: filename)],
      ),
      cancel: cancel,
    );
    final json = _jsonMap(response.bodyBytes);
    final text = json['text'];
    if (text is! String) {
      throw const PanacheException(PanacheFailure.server, '没有提取到正文内容');
    }
    return text;
  }

  Future<PanachePaperIdentification> identifyPaper(
    PanacheEndpoint endpoint, {
    required String filename,
    required Uint8List bytes,
    Future<void>? cancel,
  }) async {
    if (bytes.length > panacheMaxUploadBytes) {
      throw const PanacheException(PanacheFailure.limitExceeded, '纸张图片超过 20MB 上限');
    }
    final response = await _send(
      'POST',
      endpoint.resolve('/api/imagefileprocess'),
      endpoint: endpoint,
      timeout: const Duration(seconds: 45),
      idleTimeout: const Duration(seconds: 20),
      limit: 16 * 1024 * 1024,
      multipart: (
        fields: const {},
        files: [http.MultipartFile.fromBytes('file', bytes, filename: filename)],
      ),
      cancel: cancel,
    );
    return PanachePaperIdentification.fromJson(_jsonMap(response.bodyBytes));
  }

  Future<String> submitGeneration(
    PanacheEndpoint endpoint, {
    required Map<String, String> fields,
    String? taskId,
    Uint8List? backgroundBytes,
    String? backgroundFilename,
    Uint8List? customFontBytes,
    String? customFontFilename,
    Future<void>? cancel,
  }) async {
    if ((backgroundBytes?.length ?? 0) > panacheMaxUploadBytes ||
        (customFontBytes?.length ?? 0) > panacheMaxUploadBytes) {
      throw const PanacheException(PanacheFailure.limitExceeded, '附件超过 20MB 上限');
    }
    final files = <http.MultipartFile>[
      if (backgroundBytes != null)
        http.MultipartFile.fromBytes('background_image', backgroundBytes, filename: backgroundFilename ?? 'paper.jpg'),
      if (customFontBytes != null)
        http.MultipartFile.fromBytes('font_file', customFontBytes, filename: customFontFilename ?? 'custom.ttf'),
    ];
    final id = taskId ?? _uuid.v4();
    final response = await _send(
      'POST',
      endpoint.resolve('/api/generate_handwriting'),
      endpoint: endpoint,
      extraHeaders: {'X-Panache-Task-Id': id},
      timeout: const Duration(seconds: 60),
      idleTimeout: const Duration(seconds: 25),
      limit: 256 * 1024,
      multipart: (fields: fields, files: files),
      cancel: cancel,
    );
    final json = _jsonMap(response.bodyBytes);
    return json['task_id'] is String ? json['task_id'] as String : id;
  }

  Future<PanacheTaskState> taskStatus(
    PanacheEndpoint endpoint,
    String taskId, {
    Future<void>? cancel,
  }) async {
    final response = await _send(
      'GET',
      endpoint.resolve('/api/generate_handwriting/task/$taskId'),
      endpoint: endpoint,
      logUri: endpoint.resolve('/api/generate_handwriting/task/:id'),
      timeout: const Duration(seconds: 12),
      limit: 256 * 1024,
      cancel: cancel,
    );
    return PanacheTaskState.fromJson(_jsonMap(response.bodyBytes), fallbackId: taskId);
  }

  Future<void> cancelTask(PanacheEndpoint endpoint, String taskId) async {
    try {
      await _send(
        'POST',
        endpoint.resolve('/api/generate_handwriting/task/$taskId/cancel'),
        endpoint: endpoint,
        logUri: endpoint.resolve('/api/generate_handwriting/task/:id/cancel'),
        timeout: const Duration(seconds: 10),
        limit: 64 * 1024,
      );
    } on PanacheException catch (error) {
      campusLog('[Panache] action=cancel_task errorType=${error.failure}');
    }
  }

  Future<({Uint8List bytes, String contentType})> downloadResult(
    PanacheEndpoint endpoint,
    String taskId, {
    Future<void>? cancel,
  }) async {
    final response = await _send(
      'GET',
      endpoint.resolve('/api/generate_handwriting/task/$taskId/result'),
      endpoint: endpoint,
      logUri: endpoint.resolve('/api/generate_handwriting/task/:id/result'),
      extraHeaders: const {'Accept': '*/*'},
      timeout: const Duration(seconds: 90),
      idleTimeout: const Duration(seconds: 30),
      limit: panacheMaxResultBytes,
      cancel: cancel,
    );
    final contentType = (response.headers['content-type'] ?? '').split(';').first.trim().toLowerCase();
    return (bytes: response.bodyBytes, contentType: contentType);
  }

  // 提交渲染任务 → 轮询状态（可随时取消并同步通知服务端停止）→ 取回结果字节。
  Future<({Uint8List bytes, String contentType, String taskId})> renderAndFetch(
    PanacheEndpoint endpoint, {
    required Map<String, String> fields,
    Uint8List? backgroundBytes,
    String? backgroundFilename,
    Uint8List? customFontBytes,
    String? customFontFilename,
    Future<void>? cancel,
    void Function(PanacheTaskState state)? onProgress,
  }) async {
    final taskId = _uuid.v4();
    var cancelled = false;
    if (cancel != null) {
      unawaited(cancel.then((_) {
        cancelled = true;
        unawaited(cancelTask(endpoint, taskId));
      }, onError: (Object _) {}));
    }
    final acceptedId = await submitGeneration(
      endpoint,
      taskId: taskId,
      fields: fields,
      backgroundBytes: backgroundBytes,
      backgroundFilename: backgroundFilename,
      customFontBytes: customFontBytes,
      customFontFilename: customFontFilename,
      cancel: cancel,
    );
    final deadline = DateTime.now().add(generationTimeout);
    while (true) {
      if (cancelled) throw const PanacheException(PanacheFailure.cancelled, '已取消生成');
      if (DateTime.now().isAfter(deadline)) {
        unawaited(cancelTask(endpoint, acceptedId));
        throw const PanacheException(PanacheFailure.timeout, '生成超时，请缩短内容或稍后再试');
      }
      final state = await taskStatus(endpoint, acceptedId, cancel: cancel);
      onProgress?.call(state);
      if (state.isCompleted) break;
      if (state.isCancelled) {
        throw const PanacheException(PanacheFailure.cancelled, '已取消生成');
      }
      if (state.isFailed) {
        throw _mapErrorCode(state.errorCode);
      }
      await Future.any([
        Future<void>.delayed(pollInterval),
        ?cancel,
      ]);
    }
    final result = await downloadResult(endpoint, acceptedId, cancel: cancel);
    return (bytes: result.bytes, contentType: result.contentType, taskId: acceptedId);
  }

  static List<Uint8List> decodePreviewPages(Uint8List bytes, String contentType) {
    if (contentType == 'image/png' || (bytes.length >= 8 && bytes[0] == 0x89 && bytes[1] == 0x50)) {
      return [bytes];
    }
    final json = _jsonMap(bytes);
    final images = json['images'];
    if (images is! List || images.isEmpty) {
      throw const PanacheException(PanacheFailure.server, '预览结果为空');
    }
    final pages = <Uint8List>[];
    for (final item in images) {
      if (item is! String || item.isEmpty) continue;
      try {
        pages.add(base64Decode(item));
      } on FormatException {
        throw const PanacheException(PanacheFailure.server, '预览图像解码失败');
      }
    }
    if (pages.isEmpty) throw const PanacheException(PanacheFailure.server, '预览结果为空');
    return pages;
  }

  Future<http.Response> _send(
    String method,
    Uri uri, {
    required PanacheEndpoint endpoint,
    required Duration timeout,
    required int limit,
    Duration? idleTimeout,
    Map<String, String> extraHeaders = const {},
    ({Map<String, String> fields, List<http.MultipartFile> files})? multipart,
    Future<void>? cancel,
    Uri? logUri,
  }) async {
    try {
      final response = await _http.send(
        method,
        uri,
        timeout: timeout,
        idleTimeout: idleTimeout,
        limit: limit,
        headers: _headers(endpoint, extra: extraHeaders),
        followRedirects: false,
        multipart: multipart,
        cancel: cancel,
        logUri: logUri,
      );
      if (response.statusCode >= 200 && response.statusCode < 300) return response;
      throw _mapHttpError(response);
    } on PanacheException {
      rethrow;
    } on http.RequestAbortedException {
      throw const PanacheException(PanacheFailure.cancelled, '已取消操作');
    } on TimeoutException {
      throw const PanacheException(PanacheFailure.timeout, '连接服务超时，请稍后重试');
    } on CampusHttpTooLarge {
      throw const PanacheException(PanacheFailure.limitExceeded, '返回结果过大，请减少页数后重试');
    } on FormatException catch (error, stack) {
      // HTTP 字段校验错误可能原样回显 Authorization，只传递错误类别。
      campusLog('[Panache] action=request_format errorType=${error.runtimeType}\n$stack');
      throw const PanacheException(PanacheFailure.invalidParameter, '请检查服务地址与令牌格式');
    } on TlsException catch (error, stack) {
      campusLog('[Panache] action=tls_error errorType=${error.runtimeType}\n$stack');
      throw const PanacheException(PanacheFailure.network, 'HTTPS 证书校验失败');
    } on SocketException catch (error, stack) {
      campusLog('[Panache] action=network_error errorType=${error.runtimeType}\n$stack');
      throw const PanacheException(PanacheFailure.network, '无法连接手写服务，请检查网络或服务地址');
    } on IOException catch (error, stack) {
      campusLog('[Panache] action=io_error errorType=${error.runtimeType}\n$stack');
      throw const PanacheException(PanacheFailure.network, '连接意外中断，请重试');
    } on http.ClientException catch (error, stack) {
      campusLog('[Panache] action=client_error errorType=${error.runtimeType}\n$stack');
      throw const PanacheException(PanacheFailure.network, '网络请求未完成，请重试');
    }
  }

  // 反向代理和自托管服务的响应可能回显令牌或地址，只展示状态码和本机翻译的错误原因。
  static PanacheException _mapHttpError(http.Response response) {
    String? code;
    try {
      final decoded = jsonDecode(utf8.decode(response.bodyBytes));
      if (decoded is Map && decoded['error_code'] is String) code = decoded['error_code'] as String;
    } on FormatException {
      // 非 JSON 错误体按状态码兜底。
    }
    final status = response.statusCode;
    final error = switch (status) {
      401 => _mapErrorCode('unauthorized'),
      403 => _mapErrorCode('foreign_origin'),
      413 => const PanacheException(PanacheFailure.limitExceeded, '输入内容或文件超出服务上限', code: 'upload_limit'),
      429 => const PanacheException(PanacheFailure.queueFull, '请求过于频繁，请稍后再试', code: 'rate_limited'),
      _ => _mapErrorCode(code, fallback: switch (status) {
        >= 300 && < 400 => '服务地址发生跳转，请填写最终地址',
        404 => '找不到服务接口，请检查服务地址',
        502 || 503 || 504 => '手写服务暂不可用，请稍后再试',
        _ => '手写服务请求失败',
      }),
    };
    return PanacheException(error.failure, '${error.message}（HTTP $status）', code: error.code);
  }

  static PanacheException _mapErrorCode(String? code, {String fallback = '生成失败，请重试'}) {
    return switch (code) {
      'unauthorized' => const PanacheException(PanacheFailure.unauthorized, '访问令牌无效，请在服务设置中检查', code: 'unauthorized'),
      'foreign_origin' => const PanacheException(PanacheFailure.forbidden, '服务拒绝了本次访问来源', code: 'foreign_origin'),
      'queue_full' => const PanacheException(PanacheFailure.queueFull, '渲染队列已满，请稍后再试', code: 'queue_full'),
      'upload_limit' => const PanacheException(PanacheFailure.limitExceeded, '上传文件超出服务上限', code: 'upload_limit'),
      'archive_limit' => const PanacheException(PanacheFailure.limitExceeded, '文档内部体积超出上限', code: 'archive_limit'),
      'image_limit' => const PanacheException(PanacheFailure.limitExceeded, '图片尺寸超出服务上限', code: 'image_limit'),
      'text_limit' => const PanacheException(PanacheFailure.limitExceeded, '正文长度超出服务上限', code: 'text_limit'),
      'page_limit' => const PanacheException(PanacheFailure.limitExceeded, '生成页数超出服务上限', code: 'page_limit'),
      'identification_unreliable' =>
        const PanacheException(PanacheFailure.identificationUnreliable, '未能可靠识别横线，请手动调整行距与边距', code: 'identification_unreliable'),
      'cancelled' => const PanacheException(PanacheFailure.cancelled, '已取消生成', code: 'cancelled'),
      'unsupported_document' =>
        const PanacheException(PanacheFailure.invalidParameter, '不支持该文档格式，请改用 TXT、MD、DOCX、PDF 或 RTF', code: 'unsupported_document'),
      'invalid_font' => const PanacheException(PanacheFailure.invalidParameter, '字体文件无效或不受支持', code: 'invalid_font'),
      'invalid_image' => const PanacheException(PanacheFailure.invalidParameter, '图片无法读取，请更换一张照片', code: 'invalid_image'),
      'missing_background' => const PanacheException(PanacheFailure.invalidParameter, '缺少纸张背景图，请重新选纸', code: 'missing_background'),
      'invalid_parameter' => const PanacheException(PanacheFailure.invalidParameter, '请检查排版参数', code: 'invalid_parameter'),
      'invalid_upload' => const PanacheException(PanacheFailure.invalidParameter, '请检查上传文件', code: 'invalid_upload'),
      _ => PanacheException(PanacheFailure.server, fallback),
    };
  }

  static Object? _decodeJson(Uint8List bytes) {
    try {
      return jsonDecode(utf8.decode(bytes));
    } on FormatException {
      throw const PanacheException(PanacheFailure.server, '服务返回格式异常');
    }
  }

  static Map<String, Object?> _jsonMap(Uint8List bytes) {
    final decoded = _decodeJson(bytes);
    if (decoded is! Map) {
      throw const PanacheException(PanacheFailure.server, '服务返回格式异常');
    }
    return decoded.cast<String, Object?>();
  }
}
