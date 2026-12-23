import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:http/http.dart' as http;
import 'package:path/path.dart' as p;
import 'package:superxd/domain/anime_offline_playlist.dart';
import 'package:superxd/gateway/anime/anime_media_gateway.dart';
import 'package:superxd/local/anime_offline_store.dart';

/// 单个文件描述符或 FileProvider 授权无法包含离线 HLS 的相对分片。
/// 复用媒体网关的随机租约、请求限额和清单改写，只注入本机文件传输。
final class AnimeOfflineLease {
  AnimeOfflineLease._(this._publication, this._gateway, this.url, this.canCast);

  final AnimeOfflinePublication _publication;
  final AnimeMediaGateway _gateway;
  final Uri url;
  // 清单中的离线密钥只能由本机内核经租约读取，不能把同一租约交给其他应用或设备。
  final bool canCast;

  static Future<File> _published(
    AnimeOfflinePublication publication,
    String path,
    String filename,
  ) async {
    if (!publication.isCurrent()) throw StateError('离线成品已撤销');
    final episode = publication.directory;
    final downloads = episode.parent;
    final key = p.basename(episode.path);
    final support = downloads.parent.parent.parent;
    if (!downloads.isAbsolute ||
        p.normalize(downloads.path) != downloads.path ||
        downloads.path !=
            p.join(support.path, 'toolbox', 'anime', 'downloads') ||
        !RegExp(r'^[a-f0-9]{64}$').hasMatch(key) ||
        path != p.join(downloads.path, key, filename)) {
      throw _invalid;
    }
    // iOS 的系统目录本身可有别名，从应用支持目录的真实位置开始逐层拒绝软链。
    final root = await support.resolveSymbolicLinks();
    final directory = Directory(
      p.join(root, 'toolbox', 'anime', 'downloads', key),
    );
    final file = File(p.join(directory.path, filename));
    await _checkFile(file);
    return file;
  }

  /// 将已核验的整集 MP4 交给只能读取 URL 的播放器。
  static Future<AnimeOfflineLease> openMp4(
    AnimeOfflinePublication publication,
    String path,
  ) async {
    final file = await _published(publication, path, 'video.mp4');
    final length = await file.length();
    if (length <= 0 || length > 32 << 30) throw _invalid;
    final video = _manifest.resolve('video.mp4');
    final gateway = AnimeMediaGateway(client: _OfflineFiles({video: file}));
    try {
      publication.attach(gateway.close);
      final lease = await gateway.registerStream(
        video,
        allowedHosts: {video.host},
        allowTarget: (uri) => uri == video,
        generation: 1,
        isAuthorized: publication.isCurrent,
      );
      return AnimeOfflineLease._(publication, gateway, lease.url, true);
    } catch (_) {
      await gateway.close();
      publication.detach(gateway.close);
      rethrow;
    }
  }

  /// [playlistPath] 必须属于离线存储已核验摘要的这一代成品。
  static Future<AnimeOfflineLease> open(
    AnimeOfflinePublication publication,
    String playlistPath,
  ) async {
    final file = await _published(publication, playlistPath, 'playlist.m3u8');
    final directory = file.parent;
    final handle = await file.open();
    final String text;
    try {
      final length = await handle.length();
      if (length <= 0 ||
          length > 2 << 20 ||
          await file.resolveSymbolicLinks() != file.path) {
        throw _invalid;
      }
      final data = await handle.read(length);
      if (data.length != length) throw _invalid;
      text = utf8.decode(data);
    } finally {
      await handle.close();
    }
    final resources = <Uri, File>{};
    final playlist = _validate(text, directory, resources);
    final missing = resources.values.map((file) => file.path).toSet();
    await for (final entry in directory.list(followLinks: false)) {
      if (entry is File) missing.remove(entry.path);
    }
    if (missing.isNotEmpty) throw _invalid;

    final gateway = AnimeMediaGateway(client: _OfflineFiles(resources));
    try {
      publication.attach(gateway.close);
      final lease = await gateway.registerHls(
        _manifest,
        allowedHosts: {_manifest.host},
        allowTarget: (uri) => uri == _manifest || resources.containsKey(uri),
        generation: 1,
        isAuthorized: publication.isCurrent,
        body: playlist,
      );
      return AnimeOfflineLease._(
        publication,
        gateway,
        lease.url,
        !resources.keys.any((uri) => uri.path.endsWith('.key')),
      );
    } catch (_) {
      await gateway.close();
      publication.detach(gateway.close);
      rethrow;
    }
  }

  Future<void> close() async {
    await _gateway.close();
    _publication.detach(_gateway.close);
  }
}

const _invalid = FormatException('离线播放文件无效');
// 此地址只用于解析相对引用，_OfflineFiles 不持有任何联网客户端。
final _manifest = Uri.parse('https://anime.invalid/playlist.m3u8');

Future<void> _checkFile(File file) async {
  if (await FileSystemEntity.type(file.path, followLinks: false) !=
          FileSystemEntityType.file ||
      await file.resolveSymbolicLinks() != file.path) {
    throw _invalid;
  }
}

String _validate(String text, Directory directory, Map<Uri, File> resources) {
  final playlist = sanitizeAnimeOfflinePlaylist(text, forExport: false);
  for (final name in playlist.resources) {
    resources[_manifest.resolve(name)] = File(p.join(directory.path, name));
  }
  return playlist.text;
}

final class _OfflineFiles extends http.BaseClient {
  _OfflineFiles(this.files);
  final Map<Uri, File> files;

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) async {
    final file = files[request.url];
    if (file == null) throw _invalid;
    await _checkFile(file);
    final size = await file.length();
    final key = file.path.endsWith('.key');
    if (size <= 0 || size > 32 << 30 || key && size != 16) throw _invalid;
    final headers = {
      'accept-ranges': 'bytes',
      'content-type': switch (p.extension(file.path)) {
        '.mp4' => 'video/mp4',
        '.ts' => 'video/mp2t',
        _ => 'application/octet-stream',
      },
    };
    var start = 0, end = size;
    final range = request.headers['range'];
    if (range != null) {
      // AnimeMediaGateway 已验证单个 bytes 范围。隐式 BYTERANGE 会重复读取同一文件。
      final parts = range.substring(6).split('-');
      if (parts.first.isEmpty) {
        start = max(0, size - int.parse(parts.last));
      } else {
        start = int.parse(parts.first);
        if (parts.last.isNotEmpty) end = min(end, int.parse(parts.last) + 1);
      }
      if (start >= end) {
        return http.StreamedResponse(
          const Stream.empty(),
          416,
          headers: {'content-range': 'bytes */$size'},
        );
      }
      headers['content-range'] = 'bytes $start-${end - 1}/$size';
    }
    return http.StreamedResponse(
      request.method == 'HEAD'
          ? const Stream.empty()
          : _read(file, size, start, end),
      range == null ? 200 : 206,
      headers: headers,
      contentLength: end - start,
    );
  }

  Stream<List<int>> _read(File file, int size, int start, int end) async* {
    final input = await file.open();
    try {
      await _checkFile(file);
      if (await input.length() != size) throw _invalid;
      await input.setPosition(start);
      while (start < end) {
        final Uint8List chunk = await input.read(min(64 << 10, end - start));
        if (chunk.isEmpty) throw _invalid;
        start += chunk.length;
        yield chunk;
      }
    } finally {
      await input.close();
    }
  }
}
