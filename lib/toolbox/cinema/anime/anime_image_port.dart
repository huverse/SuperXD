import 'dart:typed_data';

/// trace.moe 的 AniList 编号不等于 Bangumi 条目号，跳转时只按片名检索。
class AnimeImageMatch {
  const AnimeImageMatch({
    required this.title,
    required this.similarity,
    this.episodes = const [],
    this.from,
    this.to,
    this.image,
    this.videoUrl,
    this.anilistId,
  });

  final String title;
  final double similarity;
  final List<num> episodes;
  final double? from;
  final double? to;
  final Uri? image;
  final Uri? videoUrl;
  final int? anilistId;

  bool get lowConfidence => similarity < .87;
}

abstract interface class AnimeImagePort {
  /// 工作区在上传前负责转正、脱敏与压缩，并在发送链接前检查公网 HTTPS。
  Future<List<AnimeImageMatch>> searchByImageBytes(Uint8List bytes, {Future<void>? cancel});
  Future<List<AnimeImageMatch>> searchByImageUrl(String url, {Future<void>? cancel});
}
