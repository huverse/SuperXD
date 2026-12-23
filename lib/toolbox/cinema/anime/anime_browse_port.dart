import 'package:superxd/domain/anime_models.dart';

/// 分页偏移取 Bangumi 原始响应的条数，去重或排除条目不会改变下一页起点。
typedef AnimeSubjectsPage = ({List<AnimeSubject> items, bool hasMore, int nextOffset});

/// 工作区按需提供的浏览能力。仅本机时，推荐和时间表须由用户主动请求。
abstract interface class AnimeBrowsePort {
  bool get autoBrowseAllowed;

  /// 默认读取热门新番。榜单和热门均可按标签字面值检索。
  Future<AnimeSubjectsPage> discover({String? tag, int offset = 0, bool refresh = false, bool ranked = false});

  /// 网关统一解析高级检索表达式，非法参数抛出 FormatException。
  Future<AnimeSubjectsPage> searchSubjects(String query, {int offset = 0});

  /// 年与季度同时留空时取本周，季度按 1 到 4 编号。
  Future<Map<int, List<AnimeSubject>>> calendar({int? year, int? quarter, bool refresh = false});
}
