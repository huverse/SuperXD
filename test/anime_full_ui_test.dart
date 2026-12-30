import 'package:flutter_test/flutter_test.dart';

import 'anime_ui_collection.dart' show collectionTests;
import 'anime_ui_detail.dart' show detailTests;
import 'anime_ui_discover.dart' show discoverTests;
import 'anime_ui_downloads.dart' show downloadsTests;
import 'anime_ui_editor.dart' show editorTests;
import 'anime_ui_extensions.dart' show extensionsTests;
import 'anime_ui_hero.dart' show heroTests;
import 'anime_ui_image.dart' show imageTests;
import 'anime_ui_search.dart' show searchTests;
import 'anime_ui_settings.dart' show bangumiRouteTests, settingsTests;
import 'anime_ui_shell.dart' show shellTests;
import 'anime_ui_source.dart' show sourceTests;
import 'anime_ui_sync.dart' show syncTests;
import 'anime_ui_typography.dart' show typographyTests;
import 'anime_ui_webdav.dart' show webdavTests;

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  group('五栏联动', shellTests);
  group('共享头图', heroTests);
  group('推荐与时间表', discoverTests);
  group('追番与历史', collectionTests);
  group('高级搜索', searchTests);
  group('以图搜番', imageTests);
  group('番剧详情与原作', detailTests);
  group('选源与分集', sourceTests);
  group('双轨扩展', extensionsTests);
  group('规则编辑与测试', editorTests);
  group('独立下载', downloadsTests);
  group('Bangumi', syncTests);
  group('加密WebDAV', webdavTests);
  group('动漫设置', settingsTests);
  group('Bangumi 线路与测速', bangumiRouteTests);
  group('字体与布局', typographyTests);
}
