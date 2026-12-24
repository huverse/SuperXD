import 'dart:convert';
import 'dart:io';
import 'dart:isolate';

import 'package:archive/archive_io.dart' show ArchiveFile, ZipFileEncoder;
import 'package:flutter/services.dart';
import 'package:path/path.dart' as p;
import 'package:uuid/uuid.dart';

import 'package:superxd/domain/anime_danmaku_models.dart';
import 'package:superxd/domain/anime_export.dart';
import 'package:superxd/domain/anime_offline_playlist.dart';
import 'package:superxd/domain/anime_sync_models.dart';
import 'package:superxd/domain/campus_log.dart';
import 'package:superxd/domain/campus_platform.dart';
import 'package:superxd/domain/share_card.dart';

const _invalid = FormatException('动漫导出文件无效');
const _channel = MethodChannel('superxd/toolbox_files');
const _mime = {
  '.mp4': 'video/mp4',
  '.zip': 'application/zip',
  '.srt': 'application/x-subrip',
  '.vtt': 'text/vtt',
  '.ass': 'text/x-ssa',
  '.xml': 'application/xml',
  '.json': 'application/json',
};

Future<FileSystemEntityType> _type(String path) => FileSystemEntity.type(path, followLinks: false);

// [人工决策-2026-12-24 17:20:00] 导出按公开番名和集号命名。禁用路径、双向控制符和隐藏文件名。
String _episodeName(String? title, String? label) {
  String clean(String? raw, int limit, String fallback) {
    if (raw == null || !isPublicAnimeLabel(raw)) return fallback;
    final safe = raw.replaceAll(RegExp(r'[/\\:*?"<>|#%]+'), ' ').replaceAll(RegExp(r'\s+'), ' ');
    final part = String.fromCharCodes(safe.runes.take(limit)).replaceAll(RegExp(r'^[. ]+|[. ]+$'), '');
    return part.isEmpty ? fallback : part;
  }

  final number = RegExp(r'^(?:ep:)?(\d{1,5}(?:\.\d+)?)$').firstMatch(label ?? '')?[1];
  final episode = number == null ? clean(label, 16, '正片') : '第$number集';
  return '${clean(title, 40, '动漫')} - $episode';
}

/// 只接受组合根给出的私有动漫目录。文件名、类型和导出路径均由本机生成。
final class AnimeExternalExport {
  const AnimeExternalExport(this._base);

  final Directory _base;
  static final _staging = AnimeSyncLock();
  static final _session = RegExp(r'^export_[A-Za-z0-9]{6}$');

  Future<void> _checkBase() async {
    if (!p.isAbsolute(_base.path) ||
        p.normalize(_base.path) != _base.path ||
        p.basename(_base.parent.path) != 'toolbox' ||
        p.basename(_base.path) != 'anime' ||
        await _type(_base.parent.path) != FileSystemEntityType.directory ||
        await _type(_base.path) != FileSystemEntityType.directory) {
      throw _invalid;
    }
  }

  Future<bool> episode(
    String taskKey,
    AnimeExportKind kind,
    File source, {
    required bool Function() current,
    String? title,
    String? episodeLabel,
  }) async {
    if (!current()) return false;
    await _checkBase();
    final downloads = p.join(_base.path, 'downloads');
    final directory = p.join(downloads, taskKey);
    final name = p.basename(source.path);
    final valid = switch (kind) {
      AnimeExportKind.mp4 => name == 'video.mp4',
      AnimeExportKind.hls => name == 'playlist.m3u8',
      AnimeExportKind.danmakuJson || AnimeExportKind.danmakuXml => name == 'danmaku.json',
      AnimeExportKind.subtitle => const {'subtitle.srt', 'subtitle.vtt', 'subtitle.ass'}.contains(name),
    };
    if (!valid ||
        !RegExp(r'^[0-9a-f]{64}$').hasMatch(taskKey) ||
        source.path != p.join(directory, name) ||
        await _type(downloads) != FileSystemEntityType.directory ||
        await _type(directory) != FileSystemEntityType.directory ||
        await _type(source.path) != FileSystemEntityType.file) {
      throw _invalid;
    }
    final display = _episodeName(title, episodeLabel);
    if (kind == AnimeExportKind.mp4 || kind == AnimeExportKind.subtitle) {
      return _publish(source, current, display: display);
    }
    return _prepared(current, (folder) {
      final filename = switch (kind) {
        AnimeExportKind.hls => 'hls.zip',
        AnimeExportKind.danmakuXml => 'danmaku.xml',
        _ => 'danmaku.json',
      };
      final target = File(p.join(folder.path, filename));
      return _prepare(source, target, kind);
    }, display: display);
  }

  /// 等上一份临时包释放后再取快照，避免排队期间密钥变化或同时持有多份归档。
  Future<bool> backup(Future<Uint8List> Function() encryptedZip, {required bool Function() current}) =>
      _prepared(current, (folder) async {
        final bytes = await encryptedZip();
        return File(p.join(folder.path, 'backup.zip')).writeAsBytes(bytes, flush: true);
      });

  /// 上次异常退出留下的临时包在下次导出前回收。大文件串行打包，避免同时占用多份磁盘空间。
  Future<bool> _prepared(bool Function() current, Future<File> Function(Directory) prepare, {String? display}) =>
      _staging.synchronized(() async {
        if (!current()) return false;
        await _checkBase();
        final cache = Directory(p.join(_base.path, 'cache'));
        if (await _type(cache.path) == FileSystemEntityType.notFound) await cache.create();
        if (await _type(cache.path) != FileSystemEntityType.directory) throw _invalid;
        await for (final old in cache.list(followLinks: false)) {
          if (old is Directory && _session.hasMatch(p.basename(old.path))) await old.delete(recursive: true);
        }
        final folder = await cache.createTemp('export_');
        try {
          if (!_session.hasMatch(p.basename(folder.path))) throw _invalid;
          final source = await prepare(folder);
          return await _publish(source, current, display: display);
        } finally {
          try {
            if (await folder.exists()) await folder.delete(recursive: true);
          } catch (error, stack) {
            campusLog('[AnimeExport] action=cleanup errorType=${error.runtimeType}\n$stack');
          }
        }
      });

  Future<bool> _publish(File source, bool Function() current, {String? display}) async {
    if (await _type(source.path) != FileSystemEntityType.file || await source.length() == 0) throw _invalid;
    if (!current()) return false;
    final extension = p.extension(source.path);
    // 原生导出器只接受随机名。完成后用返回的单个 URI 和本次随机名核对归属，再独占改名。
    final temporary = 'Anime_${const Uuid().v4().replaceAll('-', '')}$extension';
    final uri = await _channel.invokeMethod<String>('publishAnime', {
      'source': source.path,
      'filename': temporary,
      'mimeType': _mime[extension]!,
    });
    if (uri == null || uri.isEmpty) return false;
    if (display == null) return true;
    final rename = MethodChannel(campusIsOhos ? 'superxd/anime_resolve' : 'superxd/anime_cast');
    try {
      final renamed = await rename
          .invokeMethod<bool>('renameExport', {'uri': uri, 'filename': temporary, 'displayName': '$display$extension'})
          .timeout(const Duration(seconds: 10));
      if (renamed != true) throw const AnimeExportRenameFailed();
      return true;
    } catch (error, stack) {
      campusLog('[AnimeExport] action=rename errorType=${error.runtimeType}\n$stack');
      throw const AnimeExportRenameFailed();
    }
  }
}

Future<File> _prepare(File source, File target, AnimeExportKind kind) => Isolate.run(() {
  if (kind == AnimeExportKind.hls) {
    _packPlaylist(source, target);
  } else {
    _writeComments(source, target, xml: kind == AnimeExportKind.danmakuXml);
  }
  return target;
});

/// 清单已通过离线库的本地引用校验。移除标题与注释，不复制来源标识和未引用的文件。
void _packPlaylist(File source, File target) {
  if (source.lengthSync() > 4 << 20) throw _invalid;
  final playlist = sanitizeAnimeOfflinePlaylist(source.readAsStringSync(), forExport: true);
  final zip = ZipFileEncoder()..create(target.path, level: ZipFileEncoder.store);
  try {
    zip.addArchiveFile(ArchiveFile.bytes('playlist.m3u8', utf8.encode(playlist.text)));
    for (final name in playlist.resources) {
      final file = File(p.join(source.parent.path, name));
      if (FileSystemEntity.typeSync(file.path, followLinks: false) != FileSystemEntityType.file) throw _invalid;
      zip.addFileSync(file, name);
    }
  } finally {
    zip.closeSync();
  }
}

void _writeComments(File source, File target, {required bool xml}) {
  if (source.lengthSync() > AnimeDanmakuParser.maxBytes) throw _invalid;
  final rows = AnimeDanmakuParser.parseFile(source.readAsBytesSync());
  final file = target.openSync(mode: FileMode.write);
  try {
    final invalid = RegExp(r'[\x00-\x08\x0B\x0C\x0E-\x1F\uFFFE\uFFFF]');
    const escape = HtmlEscape(HtmlEscapeMode.element);
    var size = 0;
    void write(String text) {
      final bytes = utf8.encode(text);
      size += bytes.length;
      if (size > AnimeDanmakuParser.maxBytes) throw _invalid;
      file.writeFromSync(bytes);
    }

    write(xml ? '<?xml version="1.0" encoding="UTF-8"?>\n<i>\n' : '[');
    for (final (index, row) in rows.indexed) {
      if (!xml) {
        write('${index == 0 ? '' : ','}${jsonEncode(row)}');
        continue;
      }
      final mode = switch (row.mode) {
        AnimeDanmakuMode.scroll => 1,
        AnimeDanmakuMode.top => 5,
        AnimeDanmakuMode.bottom => 4,
      };
      final text = escape.convert(row.text.replaceAll(invalid, ''));
      write('<d p="${row.timeSec},$mode,25,${row.colorArgb & 0xffffff},0,0,0,0">$text</d>\n');
    }
    write(xml ? '</i>' : ']');
  } finally {
    file.closeSync();
  }
}
