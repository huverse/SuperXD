import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:path/path.dart' as p;
import 'package:superxd/domain/manga_plugin_models.dart';
import 'package:superxd/domain/manga_ports.dart';
import 'package:superxd/domain/manga_reader_models.dart';
import 'package:superxd/domain/manga_remote_models.dart';
import 'package:superxd/domain/network_policy.dart';
import 'package:superxd/local/manga_cover_cache.dart';
import 'package:superxd/local/manga_native_adapter.dart';
import 'package:superxd/local/manga_plugin_package.dart';
import 'package:superxd_manga_native/superxd_manga_native.dart';

const _invalid = FormatException('漫画扩展图标无效');

/// 包内图标和目录预览共用原生验证。仅探图不能发现保留了文件尾的截断图片。
Future<String> verifyMangaPluginIcon(Uint8List bytes, {Future<void>? cancel}) async {
  final extension = mangaPluginIconExtension(bytes);
  if (extension == null) throw _invalid;
  final request = mangaLocalRequest(MangaPurpose.prefetch, cancel: cancel, timeout: const Duration(seconds: 15));
  try {
    return await MangaNativeImageService.run(request, (bridge) {
      final info = bridge.probeMemory(bytes);
      final format = extension == 'png' ? MangaNativeFormat.png : MangaNativeFormat.webp;
      if (info.format != format || info.isAnimated ||
          info.width < 1 || info.height < 1 || info.width > 1024 || info.height > 1024 ||
          MangaReaderPageProbe(width: info.width, height: info.height).giant) {
        throw _invalid;
      }
      bridge.decodeTileMemory(bytes, MangaTileRequest(
        x: 0, y: 0, width: info.width, height: info.height, maxOutputBytes: 4 << 20, maxWorkingBytes: 16 << 20,
      ));
      return extension;
    });
  } on MangaNativeException catch (error) {
    if (error.status == MangaNativeStatus.cancelled) rethrow;
    throw _invalid;
  }
}

/// 只处理目录小图，和安装槽位分开。无摘要的旧目录按包和图标地址隔离。
final class MangaPluginIconCache extends MangaPreviewCache {
  MangaPluginIconCache(Directory cacheDirectory, {int limit = maxBytes})
    : super(Directory(p.join(cacheDirectory.path, folder)), limit.clamp(0, maxBytes), mangaPluginIconByteLimit);

  static const folder = 'manga_plugin_icons';
  static const maxBytes = 8 << 20;

  Future<String?> resolve(
    MangaCatalogPlugin plugin, {
    required NetworkPolicy network,
    required Future<Uint8List> Function(Uri, Future<void>?) fetch,
    Future<void>? cancel,
    bool offline = false,
  }) async {
    final url = plugin.iconUrl;
    if (url == null || plugin.withdrawn) return null;
    if (mangaHttpsOrigin(url.toString()).origin != plugin.url.origin) throw _invalid;
    final expected = plugin.iconSha256;
    final key = expected ?? sha256.convert(utf8.encode('${plugin.sha256}:$url')).toString();
    final start = generation;
    final path = await lookup(key, expectedDigest: expected);
    if (start != generation) return null;
    bool allowed() => !offline && network.allows(NetworkService.mangaBrowse) &&
        network.allows(NetworkService.mangaExtensions);
    if (path != null || !allowed()) return path;
    final bytes = await fetch(url, cancel);
    if (start != generation || !allowed()) return null;
    if (bytes.length > mangaPluginIconByteLimit) throw _invalid;
    final digest = sha256.convert(bytes).toString();
    if (expected != null && digest != expected) throw _invalid;
    final ext = await verifyMangaPluginIcon(bytes, cancel: cancel);
    if (start != generation || !allowed()) return null;
    return storeVerified(key, digest, ext, bytes, start);
  }
}
