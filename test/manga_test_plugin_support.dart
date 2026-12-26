import 'dart:convert';
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:crypto/crypto.dart';
import 'package:http/http.dart' as http;
import 'package:superxd/device/manga_signed_verifier.dart';
import 'package:superxd/device/signed_content.dart';
import 'package:superxd/domain/manga_plugin_models.dart';
import 'package:superxd/domain/manga_workspace_port.dart';
import 'package:superxd/local/manga_plugin_package.dart';

import 'content_signing_support.dart';

/// 供网关与界面测试共用的签名 JSON 目录扩展夹具（真实 `.sxdmanga` 包，非内置源）。
final class MangaTestFeedPlugin {
  MangaTestFeedPlugin._({
    required this.keys,
    required this.package,
    required this.catalogBytes,
    required this.packageBytes,
  });

  static const pluginId = 'org.example.json_catalog';
  static const pluginName = '测试漫画目录';
  static final repoUri = Uri.https('repo.example.org', '/test-feed/catalog.json');
  static final packageUri = Uri.https('repo.example.org', '/test-feed/catalog.sxdmanga');

  static const _rule = {
    'origin': 'https://raw.githubusercontent.com',
    'pathPrefix': '/',
    'methods': ['GET'],
  };
  static const _filters = [
    {
      'id': 'status',
      'label': '状态',
      'type': 'select',
      'options': ['ongoing', 'completed'],
      'optionLabels': {'ongoing': '连载中', 'completed': '已完结'},
    },
  ];

  static final _script = 'const filters = ${jsonEncode(_filters)};\n'
      r'''
const done = value => ({type:'Done',value});
const fail = code => ({type:'Fail',code});
const summary = ({key,title,author,status,tags,genre,cover,description}) =>
  ({key,title,author,status,tags:tags || genre,cover,description});
const feed = (select, withQuery) => (input,state) => {
  if (!state) {
    const path = input.preferences.basePath;
    if (!/^[a-zA-Z0-9_.-]+(?:\/[a-zA-Z0-9_.-]+){2,12}$/.test(path) ||
        path.split('/').some(part => part === '.' || part === '..')) return fail('restricted');
    const q = withQuery && input.query ? '?q=' + __urlEncode(input.query) : '';
    return {type:'NeedHttp',plan:{method:'GET',uri:'https://raw.githubusercontent.com/'+path+'/catalog.json'+q},continuation:{loaded:true}};
  }
  const items = JSON.parse(input.response.body).items;
  if (!Array.isArray(items) || items.length > 500) return fail('corrupt');
  return done(select(items,input));
};
const browse = (latest, withQuery) => feed((items,input) => {
  const language = input.preferences.language;
  const status = input.filters && input.filters.status;
  const books = items.filter(item => (!status || item.status === status) &&
    (!language || !item.language || language === item.language));
  if (latest) {
    const date = book => book.chapters.reduce((value,chapter) => Math.max(value,chapter.uploadDate || 0),0);
    books.sort((a,b) => date(b)-date(a));
  }
  return {items:books.map(summary)};
}, withQuery);
const book = (items,input) => items.find(item => item.key === input.mangaKey);
defineMangaSource({
  popular:browse(false, false), latest:browse(true, false), search:browse(false, true),
  filters:() => done(filters),
  details:feed((items,input) => summary(book(items,input)), false),
  chapters:feed((items,input) => book(items,input).chapters.map(({key,title,number,uploadDate,scanlator,group}) =>
    ({key,title,number,uploadDate,scanlator,group})), false),
  pages:feed((items,input) => book(items,input).chapters.find(item => item.key === input.chapterKey).pages, false),
});
''';

  static final manifestJson = <String, Object?>{
    'id': pluginId,
    'name': pluginName,
    'version': '1.0.0',
    'apiVersion': 1,
    'license': 'MIT',
    'network': [
      {..._rule, 'purpose': 'metadata'},
      {..._rule, 'purpose': 'image'},
    ],
    'pacing': {'requests': 40, 'windowMs': 1000},
    'sources': [
      {
        'stableId': 'feed',
        'name': pluginName,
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
  };

  static Uint8List buildPackageBytes() {
    final archive = Archive()
      ..add(ArchiveFile.string('manifest.json', jsonEncode(manifestJson)))
      ..add(ArchiveFile.string('index.js', _script))
      ..add(ArchiveFile.string('LICENSE', 'MIT'));
    for (final file in archive.files) {
      file.lastModTime = 1700000000;
    }
    return Uint8List.fromList(ZipEncoder().encode(archive));
  }

  static MangaPluginPackage buildPackage() => parseMangaPluginPackage(buildPackageBytes());

  final TestSigning keys;
  final MangaPluginPackage package;
  final Uint8List catalogBytes;
  final Uint8List packageBytes;

  MangaPluginManifest get manifest => package.manifest;
  String get sourceId => manifest.sources.single.instanceId;
  DeviceMangaSignedVerifier get verifier => DeviceMangaSignedVerifier(keys: keys.keys);

  static Future<MangaTestFeedPlugin> create() async {
    final keys = await TestSigning.create();
    final packageBytes = buildPackageBytes();
    final package = parseMangaPluginPackage(packageBytes);
    final catalogBytes = Uint8List.fromList(
      utf8.encode(
        jsonEncode(
          await keys.seal(
            {
              'format': 1,
              'version': 1,
              'publishedAt': '2025-01-01T00:00:00Z',
              'plugins': [
                {
                  'id': pluginId,
                  'name': pluginName,
                  'version': '1.0.0',
                  'url': packageUri.toString(),
                  'sha256': sha256.convert(packageBytes).toString(),
                  'size': packageBytes.length,
                },
              ],
            },
            SignedContent.mangaPlugin,
            [keys.offline],
          ),
        ),
      ),
    );
    return MangaTestFeedPlugin._(
      keys: keys,
      package: package,
      catalogBytes: catalogBytes,
      packageBytes: packageBytes,
    );
  }

  /// 在 MockClient 中直接拦截仓库与扩展包请求，其余请求交回调用方处理。
  http.Response? handle(http.Request request) {
    if (request.url == repoUri) return http.Response.bytes(catalogBytes, 200);
    if (request.url == packageUri) return http.Response.bytes(packageBytes, 200);
    return null;
  }

  Future<void> installInto(MangaWorkspacePort workspace, {String? basePath, bool enabled = true}) async {
    await workspace.addExtensionRepo(repoUri, consent: true);
    final repo = (await workspace.extensionRepos()).singleWhere((r) => r.url == repoUri);
    await workspace.installPlugin(repo.id, pluginId);
    if (basePath != null) await workspace.saveSourcePreferences(sourceId, {'basePath': basePath});
    if (!enabled) await workspace.setPluginEnabled(pluginId, false);
  }
}
