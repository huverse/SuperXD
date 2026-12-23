import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:http/http.dart' as http;
import 'package:path/path.dart' as p;
import 'package:superxd/gateway/anime/anime_media_gateway.dart';
import 'package:superxd/gateway/anime/anime_media_playlist.dart';

/// 单个文件描述符或 FileProvider 授权无法包含离线 HLS 的相对分片。
/// 复用媒体网关的随机租约、请求限额和清单改写，只注入本机文件传输。
final class AnimeOfflineLease {
  AnimeOfflineLease._(this._gateway, this.url, this.canCast);

  final AnimeMediaGateway _gateway;
  final Uri url;
  // 清单中的离线密钥只能由本机内核经租约读取，不能把同一租约交给其他应用或设备。
  final bool canCast;

  static Future<File> _published(
    Directory downloads,
    String path,
    String filename,
  ) async {
    final episode = File(path).parent;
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

  /// 将 readable 核验过的整集 MP4 交给只能读取 URL 的播放器。
  static Future<AnimeOfflineLease> openMp4(
    Directory downloads,
    String path,
  ) async {
    final file = await _published(downloads, path, 'video.mp4');
    final length = await file.length();
    if (length <= 0 || length > 32 << 30) throw _invalid;
    final video = _manifest.resolve('video.mp4');
    final gateway = AnimeMediaGateway(client: _OfflineFiles({video: file}));
    try {
      final lease = await gateway.registerStream(
        video,
        allowedHosts: {video.host},
        allowTarget: (uri) => uri == video,
        generation: 1,
      );
      return AnimeOfflineLease._(gateway, lease.url, true);
    } catch (_) {
      await gateway.close();
      rethrow;
    }
  }

  /// [playlistPath] 来自离线存储 readable 已核验摘要的成品。
  static Future<AnimeOfflineLease> open(
    Directory downloads,
    String playlistPath,
  ) async {
    final file = await _published(downloads, playlistPath, 'playlist.m3u8');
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
      final lease = await gateway.registerHls(
        _manifest,
        allowedHosts: {_manifest.host},
        allowTarget: (uri) => uri == _manifest || resources.containsKey(uri),
        generation: 1,
        body: playlist,
      );
      return AnimeOfflineLease._(
        gateway,
        lease.url,
        !resources.keys.any((uri) => uri.path.endsWith('.key')),
      );
    } catch (_) {
      await gateway.close();
      rethrow;
    }
  }

  Future<void> close() => _gateway.close();
}

const _invalid = FormatException('离线播放文件无效');
// 此地址只用于解析相对引用，_OfflineFiles 不持有任何联网客户端。
final _manifest = Uri.parse('https://anime.invalid/playlist.m3u8');
final _segment = RegExp(r'^seg_\d{1,5}\.ts$');
final _key = RegExp(r'^key_\d{1,5}\.key$');
final _duration = RegExp(r'^#EXTINF:(\d+(?:\.\d*)?)(?:,|$)');
// 只传递播放器需要的值，禁止通过自定义标签或属性夹带来源地址和凭据。
final _tag = RegExp(
  r'^#EXT-X-(?:DISCONTINUITY|INDEPENDENT-SEGMENTS|GAP|PLAYLIST-TYPE:(?:VOD|EVENT)|'
  r'(?:VERSION|TARGETDURATION|MEDIA-SEQUENCE|DISCONTINUITY-SEQUENCE):\d+|'
  r'BYTERANGE:\d+(?:@\d+)?|PROGRAM-DATE-TIME:[\dTZ:.+-]+)$',
);
final _attribute = RegExp(
  r'^(?:URI="(?:seg_\d{1,5}\.ts|key_\d{1,5}\.key)"|METHOD=(?:AES-128|NONE)|'
  r'IV=0[xX][0-9A-Fa-f]{1,32}|KEYFORMAT="identity"|KEYFORMATVERSIONS="[\d/]+"|'
  r'BYTERANGE="\d+(?:@\d+)?"|(?:INDEPENDENT|PRECISE|GAP)=(?:YES|NO)|'
  r'(?:TIME-OFFSET|DURATION)=-?\d+(?:\.\d*)?)$',
);

bool _safeTag(String line) {
  if (line.length > 1024) return false;
  if (_tag.hasMatch(line)) return true;
  final colon = line.indexOf(':');
  const withAttributes = {
    '#EXT-X-KEY',
    '#EXT-X-MAP',
    '#EXT-X-PART',
    '#EXT-X-START',
  };
  if (colon < 0 || !withAttributes.contains(line.substring(0, colon))) {
    return false;
  }
  return line
      .substring(colon + 1)
      .split(',')
      .every((value) => _attribute.hasMatch(value.trim()));
}

Future<void> _checkFile(File file) async {
  if (await FileSystemEntity.type(file.path, followLinks: false) !=
          FileSystemEntityType.file ||
      await file.resolveSymbolicLinks() != file.path) {
    throw _invalid;
  }
}

String _validate(String text, Directory directory, Map<Uri, File> resources) {
  final cleaned = StringBuffer();
  var media = false, ended = false;
  for (final raw in LineSplitter.split(text)) {
    final line = raw.trim();
    if (line.isEmpty) continue;
    if (ended) throw _invalid;
    if (cleaned.isEmpty) {
      if (line != '#EXTM3U') throw _invalid;
    } else if (line == '#EXT-X-ENDLIST') {
      ended = true;
    } else if (line.startsWith('#EXTINF:')) {
      // 时长后的标题由片源提供，不转交外部播放器。
      final duration = _duration.firstMatch(line)?[1];
      if (duration == null) throw _invalid;
      cleaned.writeln('#EXTINF:$duration,');
      continue;
    } else if (_segment.hasMatch(line)) {
      media = true;
    } else if (!_safeTag(line)) {
      throw _invalid;
    }
    cleaned.writeln(line);
  }
  if (!ended || !media) throw _invalid;
  final playlist = cleaned.toString();
  final checked = rewriteAnimeMediaPlaylist(playlist, _manifest, (uri, kind) {
    final name = uri.pathSegments.lastOrNull;
    final allowed = kind == AnimeMediaKind.key ? _key : _segment;
    if (name == null ||
        !allowed.hasMatch(name) ||
        _manifest.resolve(name) != uri) {
      throw _invalid;
    }
    resources[uri] = File(p.join(directory.path, name));
    return Uri(path: name);
  });
  // 禁止 URI 解析器规范化后才像合法文件名的引用，包括穿越、编码和绝对路径。
  if (checked.text != playlist) throw _invalid;
  return playlist;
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
