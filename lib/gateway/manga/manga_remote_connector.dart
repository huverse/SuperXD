import 'dart:convert';
import 'dart:typed_data';

import 'package:superxd/domain/manga_models.dart';
import 'package:superxd/domain/manga_ports.dart';
import 'package:superxd/domain/manga_remote_models.dart';

// 每次授权独享一个连接器，所有操作保留原始联网用途，页地址仅在内存中传递。
abstract class MangaRemoteConnector {
  /// 只允许重取只读清单或图片，不能连带重放凭据交换和有写入可能的扩展步骤。
  bool canRepeatDownload({required bool image});

  Future<MangaRemoteCatalogPage> browse({
    String query = '',
    String? cursor,
    MangaPurpose purpose = MangaPurpose.browse,
    Future<void>? cancel,
  });

  Future<List<MangaRemoteChapterItem>> chapters(
    String mangaKey, {
    MangaPurpose purpose = MangaPurpose.browse,
    Future<void>? cancel,
  });

  Future<List<MangaRemotePageItem>> pages(
    String mangaKey,
    String chapterKey, {
    MangaPurpose purpose = MangaPurpose.read,
    Future<void>? cancel,
  });

  Future<Uint8List> page(MangaRemotePageItem page, {MangaPurpose purpose = MangaPurpose.read, Future<void>? cancel});

  // 自托管图源与原图共用认证和取消；脚本图源可独立处理封面，跳过章节专用的 resolveImage。
  Future<Uint8List> cover(
    MangaRemoteCoverRef cover, {
    MangaPurpose purpose = MangaPurpose.browse,
    Future<void>? cancel,
  }) => page(
    MangaRemotePageItem(uri: cover.uri, headers: cover.headers, decrypt: cover.decrypt),
    purpose: purpose,
    cancel: cancel,
  );

  Future<void> close();
}

// 扩展可在取图前补全地址、请求头或重组声明。已解析的条目取图时不再重复执行脚本。
abstract interface class MangaImageResolver {
  bool get resolvesImages;

  Future<MangaRemotePageItem> resolvePage(
    MangaRemotePageItem page, {
    required MangaPurpose purpose,
    Future<void>? cancel,
  });

  Future<Uint8List> resolvedImage(
    MangaRemotePageItem page, {
    required MangaPurpose purpose,
    Future<void>? cancel,
  });
}

// 标题和章节名可能被服务端填成完整地址或认证信息。它们会进书库，不能原样信任。
String mangaRemoteLabel(MangaRemoteServerConfig config, String raw) {
  final text = raw.trim();
  return config.safeLabel(text) ? text : '未命名';
}

// 元数据按字节限长后，再给 JSON 容器与分隔符的总数设上限，避免大量空对象撑大内存。
Object? decodeMangaRemoteJson(String text) {
  if (RegExp(r'[\[{,]').allMatches(text).skip(131072).isNotEmpty) {
    throw const MangaRemoteException('图源返回的数据过多', code: MangaErrorCode.budgetExceeded);
  }
  return jsonDecode(text);
}
