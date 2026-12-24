import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:path/path.dart' as path;
import 'package:path_provider/path_provider.dart';

import 'package:superxd/domain/campus_log.dart';
import 'package:superxd/toolbox/download/channel_file_publisher.dart';
import 'package:superxd/toolbox/lab/panache/panache_client.dart';
import 'package:superxd/toolbox/lab/panache/panache_models.dart';
import 'package:superxd/toolbox/lab/panache/panache_store.dart';
import 'package:superxd/toolbox/lab/panache/panache_text_prep.dart';
import 'package:superxd/toolbox/lab/panache/panache_vault.dart';
import 'package:superxd/toolbox/toolbox_models.dart';
import 'package:superxd/toolbox/toolbox_module.dart';

// [人工决策-2026-12-08 23:24:52] 百宝箱「手写文档」（Panache）服务层：
// 原生界面对接自建（或用户自填的）Panache 独立 Rust HTTP 服务，不复制任何 AGPL 代码；
// 默认服务地址与访问令牌在构建期经 --dart-define 注入，用户自定义服务凭据独立存入系统安全存储（superxd_panache），
// 草稿与最多 20 组命名预设存本机 toolbox/panache_state.json；成品经原生一次性导出落到公共目录（不删用户已导出的文件）。
class PanacheService implements ToolboxService {
  PanacheService({
    required this.vault,
    required this.store,
    PanacheClient? client,
    ToolboxFilePublisher? publisher,
    PanacheEndpoint? defaultEndpoint,
    Future<Directory> Function()? cacheDirectory,
  }) : client = client ?? PanacheClient(),
       _publisher = publisher ?? ChannelFilePublisher(),
       _defaultEndpoint = defaultEndpoint ?? buildDefaultPanacheEndpoint(),
       _cacheDirectory = cacheDirectory ?? getTemporaryDirectory;

  static const serviceId = 'lab.panache';

  final PanacheVault vault;
  final PanacheStore store;
  final PanacheClient client;
  final ToolboxFilePublisher _publisher;
  final PanacheEndpoint? _defaultEndpoint;
  final Future<Directory> Function() _cacheDirectory;

  bool get hasDefaultEndpoint => _defaultEndpoint != null;

  static Future<PanacheService> open(ToolboxServiceContext context) async => PanacheService(
    vault: SecurePanacheVault(),
    store: FilePanacheStore(File(path.join(context.base.path, 'panache_state.json'))),
  );

  Future<PanacheCustomConfig?> customConfig() => vault.load();

  Future<PanacheEndpoint?> resolveEndpoint() async {
    final custom = await vault.load();
    if (custom != null) {
      try {
        return custom.toEndpoint();
      } on PanacheException {
        return _defaultEndpoint;
      }
    }
    return _defaultEndpoint;
  }

  Future<PanacheEndpoint> requireEndpoint() async {
    final endpoint = await resolveEndpoint();
    if (endpoint == null) {
      throw const PanacheException(PanacheFailure.unconfigured, '尚未配置手写服务，请先在服务设置里填写地址和令牌');
    }
    return endpoint;
  }

  Future<PanacheHealth> saveCustomServer(String url, String token, {Future<void>? cancel}) async {
    final cleanToken = token.trim();
    // [人工决策-2026-12-24 17:20:00] 自托管令牌只要求非空，连通性验证通过后再保存。
    if (cleanToken.isEmpty) {
      throw const PanacheException(PanacheFailure.invalidParameter, '请填写访问令牌');
    }
    final endpoint = PanacheEndpoint(origin: parsePanacheOrigin(url), token: cleanToken, custom: true);
    var cancelled = false;
    if (cancel != null) {
      unawaited(cancel.then<void>((_) => cancelled = true, onError: (Object _) => cancelled = true));
    }
    final health = await client.health(endpoint, cancel: cancel);
    if (cancelled) throw const PanacheException(PanacheFailure.cancelled, '已取消验证');
    await vault.save(PanacheCustomConfig(url: endpoint.originHeader, token: cleanToken));
    return health;
  }

  Future<void> resetCustomServer() => vault.deleteAll();

  Future<PanacheHealth> testConnection({Future<void>? cancel}) async =>
      client.health(await requireEndpoint(), cancel: cancel);

  Future<List<String>> fonts({Future<void>? cancel}) async =>
      client.fonts(await requireEndpoint(), cancel: cancel);

  Future<String> extractTextFile({
    required String filename,
    required Uint8List bytes,
    Future<void>? cancel,
  }) async => client.extractTextFile(
    await requireEndpoint(),
    filename: filename,
    bytes: bytes,
    cancel: cancel,
  );

  Future<PanachePaperIdentification> identifyPaper({
    required String filename,
    required Uint8List bytes,
    Future<void>? cancel,
  }) async => client.identifyPaper(
    await requireEndpoint(),
    filename: filename,
    bytes: bytes,
    cancel: cancel,
  );

  Future<List<Uint8List>> renderPreview({
    required String text,
    required PanacheSettings settings,
    required bool fullPreview,
    Uint8List? backgroundBytes,
    String? backgroundFilename,
    Uint8List? customFontBytes,
    String? customFontFilename,
    String? fallbackFont,
    Future<void>? cancel,
    void Function(PanacheTaskState state)? onProgress,
  }) async {
    final endpoint = await requireEndpoint();
    final preparedText = settings.autoFormat ? preparePanacheText(text) : text;
    final fields = settings.toFormFields(
      text: preparedText,
      preview: true,
      fullPreview: fullPreview,
      pdfSave: false,
      hasPhotoBackground: backgroundBytes != null,
      fallbackFont: fallbackFont,
    );
    final result = await client.renderAndFetch(
      endpoint,
      fields: fields,
      backgroundBytes: backgroundBytes,
      backgroundFilename: backgroundFilename,
      customFontBytes: customFontBytes,
      customFontFilename: customFontFilename,
      cancel: cancel,
      onProgress: onProgress,
    );
    return PanacheClient.decodePreviewPages(result.bytes, result.contentType);
  }

  Future<({Uri uri, String filename, String mimeType})> exportDocument({
    required PanacheExportFormat format,
    required String text,
    required PanacheSettings settings,
    Uint8List? currentPngBytes,
    Uint8List? backgroundBytes,
    String? backgroundFilename,
    Uint8List? customFontBytes,
    String? customFontFilename,
    String? fallbackFont,
    Future<void>? cancel,
    void Function(PanacheTaskState state)? onProgress,
  }) async {
    final Uint8List bytes;
    if (format == PanacheExportFormat.png && currentPngBytes != null) {
      bytes = currentPngBytes;
    } else {
      final endpoint = await requireEndpoint();
      final preparedText = settings.autoFormat ? preparePanacheText(text) : text;
      final fields = settings.toFormFields(
        text: preparedText,
        preview: format == PanacheExportFormat.png,
        fullPreview: false,
        pdfSave: format == PanacheExportFormat.pdf,
        hasPhotoBackground: backgroundBytes != null,
        fallbackFont: fallbackFont,
      );
      final result = await client.renderAndFetch(
        endpoint,
        fields: fields,
        backgroundBytes: backgroundBytes,
        backgroundFilename: backgroundFilename,
        customFontBytes: customFontBytes,
        customFontFilename: customFontFilename,
        cancel: cancel,
        onProgress: onProgress,
      );
      bytes = result.bytes;
    }
    return publishBytes(bytes: bytes, format: format);
  }

  Future<({Uri uri, String filename, String mimeType})> publishBytes({
    required Uint8List bytes,
    required PanacheExportFormat format,
  }) async {
    final now = DateTime.now();
    String two(int value) => value.toString().padLeft(2, '0');
    final stamp = '${now.year}${two(now.month)}${two(now.day)}-${two(now.hour)}${two(now.minute)}${two(now.second)}';
    final filename = '手写文档-$stamp.${format.extension}';
    final cache = await _cacheDirectory();
    final staging = Directory(path.join(cache.path, 'panache_export'));
    await staging.create(recursive: true);
    final temp = File(path.join(staging.path, filename));
    try {
      await temp.writeAsBytes(bytes, flush: true);
      final uri = await _publisher.publishExternal(
        source: temp.path,
        filename: filename,
        mimeType: format.mimeType,
      );
      if (uri == null) {
        throw const PanacheException(PanacheFailure.cancelled, '未完成保存');
      }
      return (uri: uri, filename: filename, mimeType: format.mimeType);
    } finally {
      try {
        if (await temp.exists()) await temp.delete();
      } catch (error) {
        campusLog('[Panache] action=cleanup_export errorType=${error.runtimeType}');
      }
    }
  }

  Future<void> openExported(Uri uri, String mimeType) => _publisher.open(uri, mimeType);

  Future<PanacheWorkspaceState> loadWorkspace() => store.load();
  Future<void> saveWorkspace(PanacheWorkspaceState state) => store.save(state);

  @override
  Future<void> close() async => client.close();

  @override
  Future<void> clearData() async {
    client.close();
    await vault.deleteAll();
    await store.clear();
  }
}
