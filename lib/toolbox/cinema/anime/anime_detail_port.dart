import 'package:superxd/domain/anime_catalog.dart' show AnimeCatalogFailure;
import 'package:superxd/domain/anime_models.dart';

/// 分页补齐换机后仅有编号的标题和封面。失败条目仍保留占位，可重新从头检查。
typedef AnimeSubjectHydration = ({
  int updated,
  List<String> failed,
  String? nextCursor,
  AnimeCatalogFailure? failure,
});

/// 名称优先选中文名，同一人的岗位在适配器按人员编号合并，沿用 Bangumi 原有顺序。
typedef AnimePerson = ({int id, String name, String image, List<String> positions});

class AnimeCharacterProfile {
  const AnimeCharacterProfile({
    required this.id,
    required this.name,
    this.originalName = '',
    this.image = '',
    this.relation = '',
    this.summary = '',
    this.actors = const [],
  });

  final int id;
  final String name;
  final String originalName;
  final String image;
  final String relation;
  final String summary;
  final List<AnimePerson> actors;
}

class AnimeDetailComment {
  const AnimeDetailComment({
    required this.content,
    this.nickname = '',
    this.avatar = '',
    this.rate = 0,
    this.createdAt,
    this.replies = const [],
  });

  final String content;
  final String nickname;
  final String avatar;
  final int rate;
  final DateTime? createdAt;
  final List<AnimeDetailComment> replies;
}

/// 关联的书籍可能只有书名和「原作」关系。未确认媒介时不推断它是漫画还是轻小说。
enum AnimeBookKind { manga, novel, unknown }

typedef AnimeRelatedBook = ({int bangumiId, String title, String image, AnimeBookKind kind, String relation});

/// watchOrder 是观看建议。真实前传和续集来自有向关系，不能靠列表位置推断。
final class AnimeSeries {
  const AnimeSeries({
    required this.watchOrder,
    required this.books,
    required this.truncated,
    this.successors = const {},
    this.prequels = const [],
    this.sequels = const [],
    this.moviesOva = const [],
    this.sideStories = const [],
    this.otherAnime = const [],
  });

  final List<AnimeSubject> watchOrder;
  final Map<int, Set<int>> successors;
  final List<AnimeSubject> prequels;
  final List<AnimeSubject> sequels;
  final List<AnimeSubject> moviesOva;
  final List<AnimeSubject> sideStories;
  final List<AnimeSubject> otherAnime;
  final List<AnimeRelatedBook> books;
  final bool truncated;
}

/// 详情分集只读取当前页。片源自己的线路和选集仍从搜源入口获取。
typedef AnimeEpisodesPage = ({List<AnimeEpisode> items, bool hasMore, int nextOffset});

abstract interface class AnimeDetailPort {
  bool get browseAllowed;
  Future<AnimeSubject> fetchSubjectDetail(int subjectId, {bool refresh = false});
  Future<AnimeSubjectHydration> hydrateMissingSubjects({String after = '', int limit = 24, Future<void>? cancel});
  Future<AnimeEpisodesPage> fetchSubjectEpisodes(int subjectId, {int offset = 0});
  Future<List<AnimeDetailComment>> fetchEpisodeComments(int episodeId);
  Future<List<AnimeDetailComment>> fetchSubjectComments(int subjectId, {int limit = 20, int offset = 0});
  Future<List<AnimeCharacterProfile>> fetchSubjectCharacters(int subjectId);
  Future<AnimeCharacterProfile> fetchCharacterDetail(int characterId);
  Future<List<AnimeDetailComment>> fetchCharacterComments(int characterId);
  Future<List<AnimePerson>> fetchSubjectStaff(int subjectId);
  Future<AnimeSeries> fetchRelationGraph(int subjectId, {AnimeSubject? root});
}
