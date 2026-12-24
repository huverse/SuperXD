import 'package:flutter/widgets.dart';

import 'package:superxd/domain/anime_models.dart';
import 'package:superxd/theme/campus_transitions.dart';
import 'package:superxd/toolbox/cinema/anime/anime_detail_page.dart';
import 'package:superxd/toolbox/cinema/anime/anime_downloads_page.dart';
import 'package:superxd/toolbox/cinema/anime/anime_extensions_page.dart';
import 'package:superxd/toolbox/cinema/anime/anime_follow_sheet.dart';
import 'package:superxd/toolbox/cinema/anime/anime_image_search_page.dart';
import 'package:superxd/toolbox/cinema/anime/anime_search_page.dart';
import 'package:superxd/toolbox/cinema/anime/anime_section_host.dart';
import 'package:superxd/toolbox/cinema/anime/anime_service.dart';
import 'package:superxd/toolbox/cinema/anime/anime_settings_page.dart';
import 'package:superxd/toolbox/cinema/anime/anime_source_sheet.dart';
import 'package:superxd/toolbox/cinema/anime/anime_storage_page.dart';
import 'package:superxd/toolbox/cinema/anime/anime_sync_page.dart';

export 'package:superxd/toolbox/cinema/anime/anime_section_host.dart'
    show AnimeDetailTab, AnimeExtensionsTab, AnimeSettingsSection, AnimeSyncTab;

/// 同一工作区的页面与弹层统一由服务登记，灰度关闭时只撤回该工作区的路由。
abstract final class AnimeRoutes {
  static Future<void> _push(BuildContext context, AnimeService service, Widget page) =>
      service.pushPage<void>(context, CampusPageRoute(builder: (_) => page));

  static Future<void> detail(
    BuildContext context,
    AnimeService service,
    AnimeSubject subject, {
    AnimeDetailTab tab = AnimeDetailTab.overview,
  }) => openCollectionSubject(context, service, subject, tab: tab);

  static Future<void> search(BuildContext context, AnimeService service, {String query = '', String? literalTag}) =>
      _push(
        context,
        service,
        AnimeSearchPage(
          service: service,
          initialQuery: query.isEmpty && literalTag != null ? 'tag:$literalTag' : query,
          literalTag: literalTag,
          onOpen: (context, subject) => detail(context, service, subject),
        ),
      );

  static Future<void> imageSearch(BuildContext context, AnimeService service) => _push(
    context,
    service,
    AnimeImageSearchPage(service: service, onOpen: (context, subject) => detail(context, service, subject)),
  );

  static Future<void> sources(
    BuildContext context,
    AnimeService service,
    AnimeSubject subject, {
    AnimeEpisode? target,
  }) => showAnimeSourceSheet(context, service: service, subject: subject, target: target);

  static Future<bool> editFollow(BuildContext context, AnimeService service, AnimeSubject subject) =>
      showAnimeFollowSheet(context, service, subject);

  // 旧版 picture 入口仍可直达播放设置，目录和搜索只登记合并后的分区。
  static final settingsSections = List<AnimeSettingsSection>.unmodifiable(
    AnimeSettingsSection.values.where((section) => section != AnimeSettingsSection.picture),
  );

  static Future<void> settings(BuildContext context, AnimeService service, {AnimeSettingsSection? section}) =>
      _push(context, service, AnimeSettingsPage(service: service, initialSection: section));

  static Future<void> downloads(BuildContext context, AnimeService service) =>
      _push(context, service, AnimeDownloadsPage(service: service));

  static Future<void> extensions(
    BuildContext context,
    AnimeService service, {
    AnimeExtensionsTab tab = AnimeExtensionsTab.installed,
  }) => _push(context, service, AnimeExtensionsPage(service: service, initialTab: tab));

  static Future<void> sync(BuildContext context, AnimeService service, {AnimeSyncTab tab = AnimeSyncTab.bangumi}) =>
      _push(context, service, AnimeSyncPage(service: service, initialTab: tab));

  static Future<void> storage(BuildContext context, AnimeService service) =>
      _push(context, service, AnimeStoragePage(service: service));
}
