import 'dart:convert';

import 'package:crypto/crypto.dart';

import 'package:superxd/domain/manga_plugin_models.dart';
import 'package:superxd/domain/manga_text_normalize.dart';

const _title = '公开漫画目录（JSON Feed 参考源）';
const _license = 'GPL-3.0-only';
const _rule = {
  'origin': 'https://raw.githubusercontent.com',
  'pathPrefix': '/',
  'methods': ['GET'],
};
const _filters = [
  {
    'id': 'status',
    'label': '状态',
    'type': 'select',
    'options': ['ongoing', 'completed'],
    'optionLabels': {'ongoing': '连载中', 'completed': '已完结'},
  },
];
final _bytes = utf8.encode(_script);

/// 随应用审核的源码不走远程安装。目录路径由用户指定，初始没有可用地址。
final bundledMangaPlugin = MangaPluginPackage(
  manifest: MangaPluginManifest.decode(const {
    'id': 'superxd.builtin.json_catalog',
    'name': _title,
    'version': '1.0.0',
    'apiVersion': 1,
    'license': _license,
    'network': [
      {..._rule, 'purpose': 'metadata'},
      {..._rule, 'purpose': 'image'},
    ],
    'pacing': {'requests': 40, 'windowMs': 1000},
    'sources': [
      {
        'stableId': 'feed',
        'name': _title,
        'language': 'all',
        'rating': 'teen',
        'capabilities': ['popular', 'latest', 'search', 'filters', 'details', 'chapters', 'pages'],
        'preferences': [
          {'id': 'basePath', 'label': '目录路径（用户/仓库/分支）', 'type': 'text', 'defaultValue': ''},
          {'id': 'language', 'label': '语言', 'type': 'text', 'defaultValue': ''},
        ],
        'filters': _filters,
      },
    ],
  }),
  script: _script,
  license: _license,
  sha256: sha256.convert(_bytes).toString(),
  bytes: _bytes,
);

// 脚本先清除章节和图片地址。宿主再复用书架的中文索引，字符表只保留一份。
Object? searchBundledFeed(Object? result, String query) {
  final data = result as Map<String, dynamic>;
  final items = data['items'] as List<dynamic>;
  final search = normalizeMangaSearchText(query);
  items.removeWhere(
    (dynamic item) =>
        !mangaSearchIndexText([item['title'] as String, item['author'] as String? ?? '']).contains(search),
  );
  return data;
}

// 清单和动态入口共用同一份选项及显示名。
final _script = 'const filters = ${jsonEncode(_filters)};\n'
    r'''
const done = value => ({type:'Done',value});
const fail = code => ({type:'Fail',code});
const summary = ({key,title,author,status,tags,genre,cover,description}) =>
  ({key,title,author,status,tags:tags || genre,cover,description});
const feed = select => (input,state) => {
  if (!state) {
    const path = input.preferences.basePath;
    if (!/^[a-zA-Z0-9_.-]+(?:\/[a-zA-Z0-9_.-]+){2,12}$/.test(path) ||
        path.split('/').some(part => part === '.' || part === '..')) return fail('restricted');
    return {type:'NeedHttp',plan:{method:'GET',uri:'https://raw.githubusercontent.com/'+path+'/catalog.json'},continuation:{loaded:true}};
  }
  const items = JSON.parse(input.response.body).items;
  if (!Array.isArray(items) || items.length > 500) return fail('corrupt');
  return done(select(items,input));
};
const browse = latest => feed((items,input) => {
  const language = input.preferences.language;
  const status = input.filters && input.filters.status;
  const books = items.filter(item => (!status || item.status === status) &&
    (!language || !item.language || language === item.language));
  if (latest) {
    const date = book => book.chapters.reduce((value,chapter) => Math.max(value,chapter.uploadDate || 0),0);
    books.sort((a,b) => date(b)-date(a));
  }
  return {items:books.map(summary)};
});
const book = (items,input) => items.find(item => item.key === input.mangaKey);
defineMangaSource({
  popular:browse(false), latest:browse(true), search:browse(false),
  filters:() => done(filters),
  details:feed((items,input) => summary(book(items,input))),
  chapters:feed((items,input) => book(items,input).chapters.map(({key,title,number,uploadDate,scanlator,group}) =>
    ({key,title,number,uploadDate,scanlator,group}))),
  pages:feed((items,input) => book(items,input).chapters.find(item => item.key === input.chapterKey).pages),
});
''';
