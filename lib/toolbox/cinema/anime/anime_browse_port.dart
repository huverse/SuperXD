import 'package:superxd/domain/anime_catalog.dart';
import 'package:superxd/domain/anime_models.dart';

export 'package:superxd/domain/anime_catalog.dart'
    show AnimeBangumiSearchQuery, AnimeCatalogCalendar, AnimeCatalogFailure, AnimeCatalogSource;

/// 分页偏移取 Bangumi 原始响应的条数，去重或排除条目不会改变下一页起点。
final class AnimeSubjectsPage {
  const AnimeSubjectsPage({required this.items, required this.hasMore, required this.nextOffset, this.source});

  final List<AnimeSubject> items;
  final bool hasMore;
  final int nextOffset;
  final AnimeCatalogSource? source;
}

/// [人工决策-2026-12-24 17:20:00] 前台打开动漫页面即读取推荐、放送表和图片。
/// autoBrowseAllowed 只反映动漫浏览服务是否可用，与后台任务的自动联网偏好分开。
abstract interface class AnimeBrowsePort {
  bool get autoBrowseAllowed;

  /// 热门翻页沿用首批来源，避免将趋势榜偏移用在热度搜索上。
  Future<AnimeSubjectsPage> discover({
    String? tag,
    int offset = 0,
    bool refresh = false,
    bool ranked = false,
    bool userInitiated = true,
    AnimeCatalogSource? source,
    Future<void>? cancel,
  });

  /// 有结构化条件时按其检索，query 仅为输入框展示文本。非法参数抛出 FormatException。
  Future<AnimeSubjectsPage> searchSubjects(
    String query, {
    int offset = 0,
    bool refresh = false,
    AnimeBangumiSearchQuery? structured,
    Future<void>? cancel,
  });

  /// 年与季度同时留空时取本周，季度按 1 到 4 编号。
  Future<AnimeCatalogCalendar<AnimeSubject>> calendar({
    int? year,
    int? quarter,
    bool refresh = false,
    bool userInitiated = true,
    Future<void>? cancel,
  });
}
