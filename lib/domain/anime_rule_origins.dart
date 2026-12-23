import 'package:superxd/domain/anime_kazumi_rule.dart';
import 'package:superxd/domain/manga_remote_models.dart'
    show MangaRemoteException, mangaHttpsOrigin, validMangaHttpAuthority;

final _invalidTemplate = RegExp(r'[\x00-\x20\x7f\\#]|%(?![a-fA-F0-9]{2})');
final _placeholder = RegExp(r'@([a-zA-Z_][a-zA-Z0-9_]*)');

/// 只授权模板原文里的固定协议、主机和端口。相对路径可以继承来源，不能替换主机。
String? _origin(String raw, {Set<String> variables = const {}, String? relativeTo}) {
  if (raw.isEmpty || raw.length > 8192 || _invalidTemplate.hasMatch(raw)) return null;
  if (_placeholder.allMatches(raw).any((m) => !variables.contains(m[1]))) return null;
  final uri = Uri.tryParse(raw);
  if (uri == null) return null;
  if (!uri.hasScheme && !uri.hasAuthority) return relativeTo;
  if (!validMangaHttpAuthority(raw) || !uri.isScheme('https')) return null;
  try {
    if (const {'', 'home', 'arpa', 'localdomain'}.contains(uri.host.split('.').last)) return null;
    return mangaHttpsOrigin(uri.origin).origin;
  } on MangaRemoteException {
    return null;
  } on FormatException {
    return null;
  }
}

String? animeRuleSearchOrigin(AnimeKazumiRule rule) {
  final api = rule.searchMode == 'api';
  return _origin(
    api ? rule.searchApiConfig.request.url : rule.searchUrl,
    variables: const {'keyword'},
    relativeTo: api ? null : _origin(rule.baseUrl),
  );
}

String? animeRuleChapterApiOrigin(AnimeKazumiRule rule) =>
    rule.chapterMode == 'api' ? _origin(rule.chapterApiConfig.request.url, variables: const {'source'}) : null;

/// 启用确认、选集和播放共用这份清单。远端返回的链接和非活动模式的配置均不能扩权。
Set<String> animeRuleOrigins(AnimeKazumiRule rule) {
  final search = animeRuleSearchOrigin(rule);
  final chapter = animeRuleChapterApiOrigin(rule);
  final template = rule.searchApiConfig.sourceTemplate;
  final page = rule.chapterApiConfig.episodePage;
  return {
    ?_origin(rule.baseUrl),
    ?search,
    ?chapter,
    if (search != null &&
        rule.searchMode == 'api' &&
        rule.chapterMode != 'api' &&
        _placeholder.allMatches(template).any((m) => m[1] == 'source'))
      ?_origin(template, variables: const {'source'}, relativeTo: search),
    if (chapter != null && page != null)
      ?_origin(
        page.url,
        variables: {
          'source',
          'episodeUrl',
          'roadIndex',
          'roadNumber',
          'episodeIndex',
          'episodeNumber',
          for (final key in rule.chapterApiConfig.variables.keys) key.replaceFirst(RegExp('^@'), ''),
        },
        relativeTo: chapter,
      ),
  };
}
