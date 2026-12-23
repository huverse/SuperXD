import 'dart:async';
import 'dart:convert';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:crypto/crypto.dart';

// [人工决策-2026-12-18 17:20:23] 2A+C 本地、自托管 HTTPS 与审核脚本共用内部身份。
// 脚本随包或签名分发，安装版本、授权代次和分发渠道都不参与书架主键。
enum MangaRuntimeKind { local, https, javascript }

final class MangaSourceKey {
  MangaSourceKey({
    required this.runtimeKind,
    required this.issuerOrInstance,
    required this.packageId,
    required this.stableKey,
  }) {
    if (issuerOrInstance.trim().isEmpty || packageId.trim().isEmpty || stableKey.trim().isEmpty) {
      throw const FormatException('漫画源身份不完整');
    }
  }

  final MangaRuntimeKind runtimeKind;
  final String issuerOrInstance;
  final String packageId;
  final String stableKey;

  @override
  bool operator ==(Object other) =>
      other is MangaSourceKey &&
      other.runtimeKind == runtimeKind &&
      other.issuerOrInstance == issuerOrInstance &&
      other.packageId == packageId &&
      other.stableKey == stableKey;

  @override
  int get hashCode => Object.hash(runtimeKind, issuerOrInstance, packageId, stableKey);
}

// Mihon 的原始 Long 只用于互操作。缺源用 null，0 专指本地，跨 JS、JSON 和平台通道只传 decimal。
final class MihonSourceId {
  const MihonSourceId(this.value) : assert(value >= -0x8000000000000000 && value <= 0x7fffffffffffffff);
  static const local = MihonSourceId(0);

  factory MihonSourceId.remote(int value) {
    if (value == 0) throw const FormatException('本地源编号不能绑定远端');
    return MihonSourceId(value);
  }

  factory MihonSourceId.parse(String decimal) {
    final value = decimal.length <= 20 ? int.tryParse(decimal, radix: 10) : null;
    if (value == null || value.toString() != decimal) throw const FormatException('无效的漫画源编号');
    return MihonSourceId(value);
  }

  // 对齐 Mihon HttpSource.generateId。仅为默认别名，来源可自定义，不能据此授信。
  static MihonSourceId computeDefaultId(String name, String legacyLang, int versionId) {
    final key = '${name.toLowerCase()}/$legacyLang/$versionId';
    final bytes = md5.convert(utf8.encode(key)).bytes;
    var id = 0;
    for (var i = 0; i < 8; i++) {
      id = (id << 8) | bytes[i];
    }
    return MihonSourceId.remote(id & 0x7fffffffffffffff);
  }

  final int value;
  bool get isLocal => value == local.value;
  String get decimal => value.toString();
  String toJson() => decimal;
  @override
  String toString() => decimal;
  @override
  bool operator ==(Object other) => other is MihonSourceId && other.value == value;
  @override
  int get hashCode => value.hashCode;
}

// 以下顺序对应冻结基线。阅读模式取用户 viewer_flags 的低三位，源建议另行映射。
enum MangaReadingMode { followDefault, ltr, rtl, vertical, webtoon, continuousVertical }

enum MangaStatus { unknown, ongoing, completed, licensed, publishingFinished, cancelled, onHiatus, dropped, upcoming }

enum ContentRating { everyone, teen, mature, adults }

enum UpdateStrategy { alwaysUpdate, onlyFetchOnce }

enum ChapterAccessState {
  open,
  unlocked,
  locked,
  scheduled;

  static ChapterAccessState fromCode(int code, {DateTime? unlockAt}) => switch (code) {
    0 => open,
    1 => unlocked,
    3 when unlockAt != null => scheduled,
    _ => locked,
  };
}

enum MangaErrorCode {
  unauthorized,
  sourceMissing,
  unsupported,
  restricted,
  challengeRequired,
  rateLimited,
  budgetExceeded,
  noSpace,
  corrupt,
  hostExited,
  cancelled,
  writeUnknown,
  conflict,
  network,
  timeout,
  externalStorageUnavailable,
  notPublished,
}

typedef MangaBookKey = ({MangaSourceKey source, String bookId});
typedef MangaChapterKey = ({MangaBookKey book, String chapterId});

const mangaRemotePageByteLimit = 32 << 20;

/// 仅在取图期间使用。密钥不进入阅读锚点、封面缓存、离线清单或错误信息。
final class MangaImageDecryptSpec {
  MangaImageDecryptSpec._(Uint8List bytes) : keyBytes = bytes.asUnmodifiableView();

  static const _algorithm = 'aes-cbc';
  static const _ivPrefixBytes = 16;
  String get algorithm => _algorithm;
  int get ivPrefixBytes => _ivPrefixBytes;
  final Uint8List keyBytes;

  factory MangaImageDecryptSpec.fromJson(Object? input) {
    const invalid = FormatException('图片解密声明无效');
    if (input is! Map<String, Object?> ||
        input.length != 3 ||
        input['algorithm'] != _algorithm ||
        input['ivPrefixBytes'] is! int ||
        input['ivPrefixBytes'] != _ivPrefixBytes) {
      throw invalid;
    }
    final key = input['key'];
    if (key is String && key.isNotEmpty) {
      // 按字节截断。多读一个 UTF-16 码元，保留跨截断点的代理对。
      final prefix = utf8.encoder.convert(key, 0, math.min(key.length, 33));
      return MangaImageDecryptSpec._(Uint8List(32)..setRange(0, math.min(prefix.length, 32), prefix));
    }
    final encoded = input['keyBase64'];
    if (encoded is! String || encoded.length > 44) throw invalid;
    final Uint8List bytes;
    try {
      bytes = base64Decode(encoded);
    } on FormatException {
      throw invalid;
    }
    if (!const {16, 24, 32}.contains(bytes.length) || base64Encode(bytes) != encoded) throw invalid;
    return MangaImageDecryptSpec._(bytes);
  }

  @override
  bool operator ==(Object other) {
    if (other is! MangaImageDecryptSpec || other.keyBytes.length != keyBytes.length) return false;
    for (var i = 0; i < keyBytes.length; i++) {
      if (keyBytes[i] != other.keyBytes[i]) return false;
    }
    return true;
  }

  @override
  int get hashCode => Object.hashAll(keyBytes);
}

// 原始零基页序，不受拆页、拼页、裁边或窗口变化影响。revision 标记内容清单。
final class PageRef {
  PageRef({required this.chapter, required this.pageIndex, required this.revision}) {
    RangeError.checkNotNegative(pageIndex, 'pageIndex');
    if (revision.isEmpty || chapter.book.bookId.isEmpty || chapter.chapterId.isEmpty) {
      throw const FormatException('漫画页面身份不完整');
    }
  }

  final MangaChapterKey chapter;
  final int pageIndex;
  final String revision;

  @override
  bool operator ==(Object other) =>
      other is PageRef && other.chapter == chapter && other.pageIndex == pageIndex && other.revision == revision;
  @override
  int get hashCode => Object.hash(chapter, pageIndex, revision);
}

// 仅允许授权代次内重开只读句柄。永不向脚本或界面暴露磁盘路径、原生指针和请求头。
final class PageLease {
  PageLease({
    required this.opaqueHandle,
    required this.mime,
    required this.length,
    required this.digest,
    required this.generation,
    required this._release,
  });

  final String opaqueHandle;
  final String mime;
  final int length;
  final String digest;
  final int generation;
  final Future<void> Function() _release;
  late final Future<void> _closed = Future<void>.sync(_release);
  Future<void> close() => _closed;
}

enum PageHalf { left, right }

// 锚点用原图坐标。相同会话代次内只提交更大的 sequence，用户主动回翻也会递增。
final class ReadingAnchor {
  ReadingAnchor({required this.page, required this.x, required this.y, this.half, required this.sequence}) {
    if (!(x >= 0 && x <= 1 && y >= 0 && y <= 1)) throw const FormatException('无效的阅读坐标');
    RangeError.checkNotNegative(sequence, 'sequence');
  }

  final PageRef page;
  final double x;
  final double y;
  final PageHalf? half;
  final int sequence;
  int get pageIndex => page.pageIndex;
  String get revision => page.revision;
}
