import 'package:superxd/domain/anime_bangumi_routes.dart';
import 'package:superxd/domain/anime_models.dart';
import 'package:superxd/domain/anime_workspace_port.dart';
import 'package:superxd/domain/endpoint_route.dart';
import 'package:superxd/toolbox/cinema/anime/anime_browse_port.dart';
import 'package:superxd/toolbox/cinema/anime/anime_detail_port.dart';
import 'package:superxd/toolbox/cinema/anime/anime_downloads_port.dart';
import 'package:superxd/toolbox/cinema/anime/anime_extensions_port.dart';
import 'package:superxd/toolbox/cinema/anime/anime_image_port.dart';
import 'package:superxd/toolbox/cinema/anime/anime_rule_test_port.dart';
import 'package:superxd/toolbox/cinema/anime/anime_settings_port.dart';
import 'package:superxd/toolbox/cinema/anime/anime_source_port.dart';
import 'package:superxd/toolbox/cinema/anime/anime_sync_bangumi_port.dart';
import 'package:superxd/toolbox/cinema/anime/anime_sync_webdav_port.dart';

/// 组合根可按句柄注入各引擎适配器，不要求网关反向依赖界面。
/// 适配器借用工作区资源，清除后仍从同一工作区取新一代引擎。
typedef AnimeUiBinding = AnimeUiPorts Function(AnimeGatewayPort workspace);

/// 离线成品与展示中的下载记录生命周期不同，清掉记录的成品仍可续播。
typedef AnimeOfflineIndex = ({
  bool Function(String subjectId) hasSubject,
  bool Function(AnimeWatchProgress row) hasEpisode,
});

abstract interface class AnimeOfflineIndexPort {
  AnimeOfflineIndex get offlineIndex;
}

final class AnimeUiPorts {
  const AnimeUiPorts({
    this.browse,
    this.detail,
    this.images,
    this.sources,
    this.extensions,
    this.officialCenter,
    this.pluginIcons,
    this.endpointRoutes,
    this.bangumiRoutes,
    this.ruleTest,
    this.runRuleSample,
    this.downloads,
    this.tracking,
    this.webDav,
    this.defaults,
    this.maintenance,
    this.onCleared,
    this.publishAnimeWidget,
    this.openAnimeFormManager,
  });

  final AnimeBrowsePort? browse;
  final AnimeDetailPort? detail;
  final AnimeImagePort? images;
  final AnimeSourcePort? sources;
  final AnimeExtensionsPort? extensions;
  final Uri? officialCenter;
  final AnimePluginIconPort? pluginIcons;
  final EndpointRoutePort? endpointRoutes;
  final AnimeBangumiRoutePort? bangumiRoutes;
  final AnimeRuleTestPort? ruleTest;
  final AnimeRuleSampleRunner? runRuleSample;
  final AnimeDownloadsPort? downloads;
  final AnimeTrackingPort? tracking;
  final AnimeWebDavPort? webDav;
  final AnimeDefaultsPort? defaults;
  final AnimeMaintenancePort? maintenance;
  final Future<void> Function()? onCleared;
  final Future<void> Function()? publishAnimeWidget;
  final Future<bool> Function()? openAnimeFormManager;

  factory AnimeUiPorts.fromWorkspace(AnimeWorkspacePort workspace) {
    T? read<T>() => workspace is T ? workspace as T : null;
    return AnimeUiPorts(
      browse: read<AnimeBrowsePort>(),
      detail: read<AnimeDetailPort>(),
      images: read<AnimeImagePort>(),
      sources: read<AnimeSourcePort>(),
      extensions: read<AnimeExtensionsPort>(),
      pluginIcons: read<AnimePluginIconPort>(),
      endpointRoutes: read<EndpointRouteProvider>()?.endpointRoutes,
      bangumiRoutes: read<AnimeBangumiRoutePort>(),
      ruleTest: read<AnimeRuleTestPort>(),
      downloads: read<AnimeDownloadsPort>(),
      tracking: read<AnimeTrackingPort>(),
      webDav: read<AnimeWebDavPort>(),
      defaults: read<AnimeDefaultsPort>(),
    );
  }
}
