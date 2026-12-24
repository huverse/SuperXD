import 'dart:async';

import 'package:flutter/material.dart';

import 'package:superxd/domain/anime_maintenance_models.dart';
import 'package:superxd/domain/anime_models.dart';
import 'package:superxd/domain/campus_log.dart';
import 'package:superxd/theme/campus_glass_controls.dart';
import 'package:superxd/theme/campus_glass_menu.dart';
import 'package:superxd/theme/campus_glass_tier.dart';
import 'package:superxd/theme/campus_icons.dart';
import 'package:superxd/theme/campus_palette.dart';
import 'package:superxd/theme/campus_progress_ring.dart';
import 'package:superxd/theme/campus_search_field.dart';
import 'package:superxd/theme/campus_segmented.dart';
import 'package:superxd/theme/campus_symbols.dart';
import 'package:superxd/theme/campus_theme.dart';
import 'package:superxd/theme/campus_tokens.dart';
import 'package:superxd/theme/campus_transitions.dart';
import 'package:superxd/theme/campus_typesetting.dart';
import 'package:superxd/theme/native_glass.dart';
import 'package:superxd/theme/scroll_edge_fade.dart';
import 'package:superxd/toolbox/cinema/anime/anime_routes.dart';
import 'package:superxd/toolbox/cinema/anime/anime_service.dart';
import 'package:superxd/toolbox/cinema/anime/anime_settings_shield.dart';
import 'package:superxd/toolbox/cinema/anime/anime_sync_bangumi_port.dart';
import 'package:superxd/toolbox/cinema/anime/anime_ui_kit.dart';
import 'package:superxd/toolbox/cinema/anime/player/anime_shader_assets.dart';
import 'package:superxd/toolbox/cinema/cinema_engine.dart';

class AnimeSettingsPage extends StatelessWidget {
  const AnimeSettingsPage({super.key, required this.service, this.initialSection});

  final AnimeService service;
  final AnimeSettingsSection? initialSection;

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, constraints) {
      final wide = constraints.maxWidth >= 840;
      return _SettingsHub(
        key: ValueKey((service, initialSection, wide && initialSection != null)),
        service: service,
        wide: wide,
        initialSection: initialSection,
      );
    },
  );
}

extension _SectionStyle on AnimeSettingsSection {
  (String, IconData) get style => switch (this) {
    AnimeSettingsSection.browse => ('浏览与追番', CampusIcons.gridView),
    AnimeSettingsSection.player => ('播放器与手势', CampusIcons.resume),
    AnimeSettingsSection.picture => ('画面与解码', CampusIcons.image),
    AnimeSettingsSection.danmaku => ('弹幕与字幕', CampusIcons.messages),
    AnimeSettingsSection.downloads => ('下载与存储', CampusIcons.download),
    AnimeSettingsSection.network => ('番源与网络', CampusIcons.route),
    AnimeSettingsSection.sync => ('账号与同步', CampusIcons.sync),
    AnimeSettingsSection.reminders => ('追番提醒', CampusIcons.reminder),
    AnimeSettingsSection.privacy => ('隐私与高级', CampusIcons.hatGlasses),
  };
}

final _separator = RegExp(r'[\s‐‑–-]');
String _searchKey(String text) => text.toLowerCase().replaceAll(_separator, '');

class _SettingsHub extends StatefulWidget {
  const _SettingsHub({super.key, required this.service, required this.wide, required this.initialSection});

  final AnimeService service;
  final bool wide;
  final AnimeSettingsSection? initialSection;

  @override
  State<_SettingsHub> createState() => _SettingsHubState();
}

class _SettingsHubState extends State<_SettingsHub> {
  final _search = TextEditingController();
  late final _data = _SettingsData(widget.service, widget.wide ? null : widget.initialSection);
  late AnimeSettingsSection _selected = widget.initialSection ?? AnimeSettingsSection.browse;
  String? _target;
  int _selection = 0;

  @override
  void dispose() {
    _search.dispose();
    _data.dispose();
    super.dispose();
  }

  Future<void> _open(AnimeSettingsSection section, String? target, bool wide) async {
    FocusScope.of(context).unfocus();
    if (wide) {
      setState(() {
        _selected = section;
        _target = target;
        _selection++;
      });
      return;
    }
    await widget.service.pushPage<void>(context, CampusPageRoute(builder: (_) => _detailPage(section, target)));
  }

  Widget _detailPage(AnimeSettingsSection section, String? target) => Scaffold(
    appBar: CampusModuleBar(title: Text(section.style.$1)),
    body: SafeArea(
      bottom: false,
      child: _SectionContent(data: _data, section: section, target: target),
    ),
  );

  Widget _directory(BuildContext context, bool wide) => ListenableBuilder(
    listenable: Listenable.merge([_search, _data]),
    builder: (context, _) {
      final query = _searchKey(_search.text);
      final rows = <Widget>[];
      final hits = <(AnimeSettingsSection, String?)>[];
      for (final section in AnimeSettingsSection.values) {
        final (label, icon) = section.style;
        final summary = _data.summary(section);
        if (summary == null) continue;
        if (query.isEmpty || _searchKey(label).contains(query)) {
          final active = wide && section == _selected;
          hits.add((section, null));
          Widget tile(String status) => Semantics(
            selected: wide ? active : null,
            child: Ink(
              color: active ? CampusPalette.of(context).selectedFill : null,
              child: CampusSettingRow(
                title: label,
                icon: icon,
                status: status,
                onTap: () => _open(section, null, wide),
              ),
            ),
          );
          rows.add(
            section == AnimeSettingsSection.downloads
                ? ValueListenableBuilder<String?>(
                    valueListenable: _data._usage,
                    builder: (_, _, _) => tile(_data.summary(section)!),
                  )
                : tile(summary),
          );
        }
        if (query.isEmpty) continue;
        for (final group in _data.groups(section, context)) {
          for (final row in group.rows) {
            if (!_searchKey('${row.title}\n${row.aliases}').contains(query)) continue;
            hits.add((section, row.id));
            rows.add(
              CampusSettingRow(
                key: ValueKey('setting-hit-${row.id}'),
                icon: row.icon,
                title: row.title,
                subtitle: label,
                onTap: () => _open(section, row.id, wide),
              ),
            );
          }
        }
      }
      return AnimeContent(
        width: AnimeWidth.form,
        child: Column(
          children: [
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: CampusGap.large, vertical: CampusGap.tight),
              child: CampusSearchField(
                controller: _search,
                hint: '搜索设置',
                onSubmitted: (_) {
                  if (hits.length == 1) unawaited(_open(hits.single.$1, hits.single.$2, wide));
                },
              ),
            ),
            Expanded(
              child: CampusScrollFade(
                child: ListView(
                  key: PageStorageKey(query.isEmpty ? 'settings' : 'matches'),
                  primary: false,
                  keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
                  padding: campusScrollPadding(context, const EdgeInsets.all(CampusGap.large)),
                  children: [
                    if (rows.isEmpty)
                      const CampusActivityEmpty(icon: CampusIcons.search, title: '没有匹配的设置')
                    else
                      CampusSettingGroup(rows: rows),
                  ],
                ),
              ),
            ),
          ],
        ),
      );
    },
  );

  @override
  Widget build(BuildContext context) {
    final wide = widget.wide;
    final initial = widget.initialSection;
    if (!wide && initial != null) return _detailPage(initial, null);
    return Scaffold(
      appBar: CampusModuleBar(
        title: const Text('动漫设置'),
        actions: [AnimeDataMenu(service: widget.service, navigation: true)],
      ),
      body: SafeArea(
        bottom: false,
        child: wide
            ? AnimeContent(
                width: AnimeWidth.form * 2,
                child: Row(
                  children: [
                    Expanded(flex: 2, child: _directory(context, true)),
                    VerticalDivider(width: 1, color: CampusPalette.of(context).outlineSubtle),
                    Expanded(
                      flex: 3,
                      child: _SectionContent(
                        key: ValueKey(_selection),
                        data: _data,
                        section: _selected,
                        target: _target,
                        heading: true,
                      ),
                    ),
                  ],
                ),
              )
            : _directory(context, false),
      ),
    );
  }
}

/// 每区只有本机定义的有限行。把行放在同一个滚动区里，按实际字号排好后再定位。
class _SectionContent extends StatefulWidget {
  const _SectionContent({super.key, required this.data, required this.section, this.target, this.heading = false});

  final _SettingsData data;
  final AnimeSettingsSection section;
  final String? target;
  final bool heading;

  @override
  State<_SectionContent> createState() => _SectionContentState();
}

class _SectionContentState extends State<_SectionContent> {
  final _focus = GlobalKey();
  Timer? _timer;
  late bool _highlight = widget.target != null;

  @override
  void initState() {
    super.initState();
    if (_highlight) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        final target = _focus.currentContext;
        if (target == null) return;
        unawaited(Scrollable.ensureVisible(target, alignment: .35));
        _timer = Timer(const Duration(milliseconds: 1200), () {
          if (mounted) setState(() => _highlight = false);
        });
      });
    }
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  Widget _item(BuildContext context, _Setting item) {
    final target = item.id == widget.target;
    return KeyedSubtree(
      key: ValueKey('setting-${item.id}'),
      child: Ink(
        key: target ? _focus : null,
        color: target && _highlight ? CampusPalette.of(context).selectedFill : null,
        child: item.child,
      ),
    );
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: widget.data,
    builder: (context, _) {
      final groups = widget.data.groups(widget.section, context);
      return AnimeContent(
        width: AnimeWidth.form,
        child: SizedBox.expand(
          child: CampusScrollFade(
            child: SingleChildScrollView(
              key: PageStorageKey(widget.section),
              primary: false,
              padding: campusScrollPadding(context, const EdgeInsets.all(CampusGap.large)),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  if (widget.heading)
                    Padding(
                      padding: const EdgeInsets.only(bottom: CampusGap.medium),
                      child: Semantics(
                        header: true,
                        child: Text(widget.section.style.$1, style: Theme.of(context).textTheme.titleLarge),
                      ),
                    ),
                  if (groups.isEmpty) const CampusActivityEmpty(icon: CampusIcons.info, title: '当前系统不支持'),
                  for (final group in groups) ...[
                    if (group.title case final title?) CampusSectionHeader(title: title),
                    CampusSettingGroup(rows: [for (final row in group.rows) _item(context, row)]),
                  ],
                ],
              ),
            ),
          ),
        ),
      );
    },
  );
}

/// 目录、搜索结果和分区复用同一份条目，能力不可用时连搜索命中一起隐藏。
class _Setting {
  const _Setting(this.id, this.title, this.icon, this.child, [this.aliases = '']);

  factory _Setting.preference(String id, _Preference<Object> item, [String aliases = '']) =>
      _Setting(id, item.label, item.icon, item, aliases);

  final String id, title, aliases;
  final IconData icon;
  final Widget child;
}

typedef _Group = ({String? title, List<_Setting> rows});
_Group _group(List<_Setting> rows, [String? title]) => (title: title, rows: rows);

/// 分区与目录共用本机快照。换工作区后抛弃旧读取，返回扩展或同步页时只重新读相关项。
class _SettingsData extends ChangeNotifier {
  _SettingsData(this.service, this.direct) {
    service.addListener(_changed);
    _bind();
  }

  final AnimeService service;
  final AnimeSettingsSection? direct;
  late AnimeUiPorts _ports;
  late int _generation;
  bool _disposed = false;
  AnimeMaintenancePreferences? _maintenance;
  bool _readingReminder = false;
  bool? _danDan;

  // 清除期间旧引擎已经关闭，等工作区重绑后再读取来源能力。
  bool get _supportsDanDan {
    if (_danDan case final available?) return available;
    if (service.busy || !_current(_generation)) return false;
    return _danDan = service.danDanConfigured;
  }

  AnimeTrackingAccount? _account;
  String? _tracking, _sources;
  final _usage = ValueNotifier<String?>(null);
  StreamSubscription<void>? _downloads;

  bool _current(int generation) => !_disposed && generation == service.dataGeneration && generation == _generation;

  void _changed() {
    if (!service.busy && (service.ports != _ports || service.dataGeneration != _generation)) _bind();
    notifyListeners();
  }

  void _bind() {
    _generation = service.dataGeneration;
    _ports = service.ports;
    _account = null;
    _danDan = null;
    _maintenance = null;
    _tracking = _sources = null;
    _usage.value = null;
    unawaited(_stopDownloads());
    // 从下载页直达配额等场景不读取无关账号、番源和提醒设置。
    bool needs(AnimeSettingsSection section) => direct == null || direct == section;
    if (needs(AnimeSettingsSection.reminders) && _ports.maintenance != null) unawaited(_readReminder());
    if (needs(AnimeSettingsSection.network) && _ports.extensions != null) unawaited(_readSources());
    if (needs(AnimeSettingsSection.sync) && _ports.tracking != null) unawaited(_readAccount());
    if (direct == null && _ports.downloads != null) unawaited(_readDownloads());
  }

  @override
  void dispose() {
    _disposed = true;
    service.removeListener(_changed);
    _usage.dispose();
    unawaited(_stopDownloads());
    super.dispose();
  }

  Future<void> _stopDownloads() async {
    final active = _downloads;
    _downloads = null;
    try {
      await active?.cancel();
    } catch (error, stack) {
      campusLog('[Anime] action=stop_setting_quota errorType=${error.runtimeType}\n$stack');
    }
  }

  Future<void> _readSources() async {
    final ports = _ports;
    final generation = _generation;
    try {
      final sources = await ports.extensions!.installedSources();
      if (!_current(generation)) return;
      _sources = '${sources.length} 个番源';
    } catch (error, stack) {
      if (!_current(generation)) return;
      campusLog('[Anime] action=read_setting_sources errorType=${error.runtimeType}\n$stack');
      _sources = '读取失败';
    }
    notifyListeners();
  }

  Future<void> _readDownloads() async {
    final ports = _ports;
    final generation = _generation;
    final port = ports.downloads!;
    void error(Object error, StackTrace stack) {
      if (!_current(generation)) return;
      campusLog('[Anime] action=read_setting_quota errorType=${error.runtimeType}\n$stack');
      _usage.value = null;
    }

    void refresh() {
      if (!_current(generation)) return;
      try {
        _usage.value = animeBytes(port.downloadUsedBytes);
      } catch (e, stack) {
        error(e, stack);
      }
    }

    try {
      await port.downloadsReady();
      if (!_current(generation)) return;
      _downloads = port.downloadChanges.listen((_) => refresh(), onError: error);
      refresh();
    } catch (e, stack) {
      error(e, stack);
    }
  }

  int _accountRevision = 0;

  Future<void> _readAccount() async {
    final revision = ++_accountRevision;
    final ports = _ports;
    final generation = _generation;
    try {
      final account = await ports.tracking!.trackingAccount();
      if (!_current(generation) || revision != _accountRevision) return;
      _account = account;
      _tracking = account == null
          ? '未绑定'
          : account.needsReauth
          ? '需重新授权'
          : '已绑定';
    } catch (error, stack) {
      if (!_current(generation) || revision != _accountRevision) return;
      campusLog('[Anime] action=read_setting_tracker errorType=${error.runtimeType}\n$stack');
      _account = null;
      _tracking = '读取失败';
    }
    notifyListeners();
  }

  Future<void> _readReminder() async {
    final ports = _ports;
    final generation = _generation;
    _readingReminder = true;
    notifyListeners();
    try {
      final saved = await ports.maintenance!.load();
      if (_current(generation)) _maintenance = saved;
    } catch (error, stack) {
      campusLog('[Anime] action=read_maintenance errorType=${error.runtimeType}\n$stack');
    } finally {
      if (_current(generation)) {
        _readingReminder = false;
        notifyListeners();
      }
    }
  }

  Future<bool> _saveReminder(
    BuildContext context,
    AnimeMaintenancePreferences Function(AnimeMaintenancePreferences) edit,
  ) async {
    String? notice;
    final port = _ports.maintenance!;
    final ok = await service.updateMaintenance(() async {
      // 后台检查也会更新检查时间，写入前只改本次选中的偏好。
      final latest = await port.load();
      final next = edit(latest);
      try {
        await port.save(next);
        _maintenance = next;
      } on AnimeNotificationDenied {
        _maintenance = latest;
        notice = '未获得通知权限，请在系统设置中允许通知';
      } on AnimeScheduleException {
        _maintenance = next;
        notice = '设置已保存，后台排程未确认';
        rethrow;
      }
    });
    if (context.mounted && notice != null) showCampusToast(context, notice!);
    return ok || notice != null;
  }

  Future<bool> _setAutoPush(AnimeAutoTrackingPort port, String username, bool enabled) async {
    try {
      await port.setAutoPush(enabled, username: username);
      return true;
    } catch (error, stack) {
      campusLog('[Anime] action=save_auto_push errorType=${error.runtimeType}\n$stack');
      return false;
    } finally {
      if (!_disposed && identical(_ports.tracking, port)) await _readAccount();
    }
  }

  Future<void> _openSync(BuildContext context, AnimeSyncTab tab) async {
    final ports = _ports;
    final generation = _generation;
    await AnimeRoutes.sync(context, service, tab: tab);
    if (_current(generation) && ports.tracking != null) await _readAccount();
  }

  String? summary(AnimeSettingsSection section) {
    final settings = service.settings;
    final defaults = _ports.defaults;
    final quota = animeBytes(settings.offlineQuotaBytes);
    return switch (section) {
      AnimeSettingsSection.browse => '${_layouts[settings.followLayout]} · ${_sort(settings.followSort)}',
      AnimeSettingsSection.player =>
        defaults == null
            ? '片头片尾${_skip[settings.skipMode]}'
            : '${_speed(defaults.currentDefault(AnimeDefault.playbackSpeed))} · '
                  '${defaults.currentDefault(AnimeDefault.autoNext) ? '连播' : '不连播'}',
      AnimeSettingsSection.picture => cinemaSupportsMpv ? 'Anime4K' : '系统超分',
      AnimeSettingsSection.danmaku => settings.danmakuEnabled ? '已开启 · ${_percent(settings.danmakuOpacity)}' : '默认关闭',
      AnimeSettingsSection.downloads => _usage.value == null ? '上限 $quota' : '${_usage.value} / $quota',
      AnimeSettingsSection.network =>
        _ports.extensions == null
            ? defaults == null
                  ? null
                  : _host(settings.bangumiHostMode)
            : _sources ?? '读取中',
      AnimeSettingsSection.sync =>
        _ports.tracking != null
            ? _tracking ?? '读取中'
            : _ports.webDav != null
            ? 'WebDAV'
            : null,
      AnimeSettingsSection.reminders =>
        _ports.maintenance == null
            ? null
            : switch (_maintenance) {
                null => _readingReminder ? '读取中' : '读取失败',
                final value when value.enabled => '每 ${value.intervalHours} 小时',
                _ => '已关闭',
              },
      AnimeSettingsSection.privacy => settings.incognito ? '无痕中' : '无痕关闭',
    };
  }
}

const _layouts = {AnimeFollowLayout.grid: '网格', AnimeFollowLayout.list: '列表', AnimeFollowLayout.cover: '纯封面'};

const _skip = {AnimeSkipMode.off: '关闭', AnimeSkipMode.ask: '询问', AnimeSkipMode.automatic: '自动'};

String _sort(AnimeFollowSort value) => switch (value) {
  AnimeFollowSort.recent => '最近更新',
  AnimeFollowSort.title => '番剧名称',
  AnimeFollowSort.rating => '评分',
  AnimeFollowSort.airDate => '放送日期',
};

String _host(AnimeBangumiHostMode mode) => switch (mode) {
  AnimeBangumiHostMode.auto => '自动',
  AnimeBangumiHostMode.official => '仅官方',
  AnimeBangumiHostMode.apiFirst => 'API 优先',
};

extension _SettingsSections on _SettingsData {
  List<_Group> groups(AnimeSettingsSection section, BuildContext context) => switch (section) {
    AnimeSettingsSection.browse => [
      _group([
        _Setting('startup', '默认启动模式', CampusIcons.cinema, AnimeStartupControl(service: service), '记住上次 普通'),
        _Setting.preference(
          'layout',
          _Segments<AnimeFollowLayout>(
            service: service,
            label: '追番布局',
            icon: CampusIcons.gridView,
            read: (s) => s.followLayout,
            options: _layouts,
            save: service.setFollowLayout,
          ),
          '列表 网格 纯封面',
        ),
        _Setting.preference(
          'sort',
          _Choice<AnimeFollowSort>(
            service: service,
            label: '追番排序',
            icon: CampusIcons.arrange,
            read: (s) => s.followSort,
            values: AnimeFollowSort.values,
            format: _sort,
            save: service.sortFollows,
          ),
          '放送日期 评分 最近更新',
        ),
        _Setting.preference(
          'density',
          _Choice<AnimePosterDensity>(
            service: service,
            label: '推荐海报密度',
            icon: CampusIcons.coverView,
            read: (_) => service.discoverDensity,
            values: AnimePosterDensity.values,
            format: (density) => switch (density) {
              AnimePosterDensity.grid => '标准',
              AnimePosterDensity.comfortable => '宽松',
              AnimePosterDensity.cover => '紧凑',
            },
            subtitle: '仅本次会话',
            save: (value) async {
              service.setDiscoverDensity(value);
              return true;
            },
          ),
          '版式 宽松 紧凑 标准',
        ),
        if (_ports.browse != null || _ports.defaults != null)
          _Setting.preference(
            'showNsfw',
            _Toggle(
              service: service,
              label: '显示成人条目',
              icon: CampusIcons.eye,
              subtitle: '限成年人开启，按 Bangumi 分级显示',
              read: (s) => s.showNsfw,
              save: (value) => service.updateSettings((s) => s.copyWith(showNsfw: value)),
            ),
            'NSFW R18 Bangumi 内容分级',
          ),
      ]),
    ],
    AnimeSettingsSection.player => [
      _group([
        if (_ports.defaults != null) ...[
          _defaultChoice(
            AnimeDefault.playbackSpeed,
            '默认倍速',
            CampusIcons.speed,
            [.5, .75, 1.0, 1.25, 1.5, 1.75, 2.0, 2.5, 3.0],
            _speed,
            '播放速度',
          ),
          _defaultToggle(AnimeDefault.autoNext, '自动连播', CampusIcons.skipNext, '自动下一集 连续播放'),
          _Setting.preference(
            'filterHlsAds',
            _Toggle(
              service: service,
              label: '过滤 HLS 插播广告',
              icon: CampusIcons.filter,
              subtitle: '若正片缺失，请关闭后重播',
              read: (s) => s.filterHlsAds,
              save: (value) => service.updateSettings((s) => s.copyWith(filterHlsAds: value)),
            ),
            'M3U8 分片 跳过广告',
          ),
        ],
        _Setting.preference(
          'skip',
          _Segments<AnimeSkipMode>(
            service: service,
            label: '跳过片头片尾',
            icon: CampusIcons.skipIntro,
            read: (s) => s.skipMode,
            options: _skip,
            save: (value) => service.updateSettings((s) => s.copyWith(skipMode: value)),
          ),
          '片尾 OP ED',
        ),
      ]),
    ],
    AnimeSettingsSection.picture => [
      _group([
        // 当前引擎只能在播放中确认硬件支持与实际生效档位，没有全局持久化开关。
        if (cinemaSupportsMpv)
          _Setting(
            'shader',
            'Anime4K 超分',
            CampusIcons.parse,
            CampusSettingRow(
              title: 'Anime4K 超分',
              icon: CampusIcons.parse,
              subtitle: '播放时切至 mpv，可选${AnimeShaderPreset.values.skip(1).map((p) => p.label).join('、')}。',
            ),
            '锐化 效率 质量 mpv',
          )
        else
          const _Setting(
            'hardware',
            '系统硬件超分',
            CampusIcons.parse,
            CampusSettingRow(title: '系统硬件超分', icon: CampusIcons.parse, subtitle: '鸿蒙 API 18 起，设备和视频支持时可在播放设置中开启。'),
          ),
      ]),
    ],
    AnimeSettingsSection.danmaku => _danmaku(context),
    AnimeSettingsSection.downloads => [
      _group([
        _Setting('quota', '离线配额', CampusIcons.folder, AnimeQuotaControl(service: service), '离线上限 下载上限 空间'),
        if (_ports.defaults != null) ...[
          _defaultChoice(
            AnimeDefault.episodeConcurrency,
            '同时下载',
            CampusIcons.download,
            [1, 2, 3, 4, 5],
            (v) => '$v 集',
            '并行集数 同时下载集数',
          ),
          _defaultChoice(
            AnimeDefault.segmentConcurrency,
            '分片并发',
            CampusIcons.boxes,
            [1, 2, 3, 4, 5, 6, 7, 8],
            (v) => '$v 路',
            '每集并发 线程',
          ),
        ],
        _link(
          'storage',
          '存储与缓存',
          CampusIcons.folder,
          () => AnimeRoutes.storage(context, service),
          aliases: '封面 图片缓存 清理残留',
        ),
      ]),
    ],
    AnimeSettingsSection.network => [
      if (_ports.extensions != null || _ports.defaults != null)
        _group([
          if (_ports.extensions != null)
            _link(
              'sources',
              '番源管理',
              CampusIcons.puzzle,
              () async {
                final generation = _generation;
                await AnimeRoutes.extensions(context, service);
                if (_current(generation)) await _readSources();
              },
              aliases: '扩展管理 插件 仓库 规则 Kazumi',
              status: _sources,
            ),
          if (_ports.defaults != null) ...[
            _Setting.preference(
              'host',
              _Choice<AnimeBangumiHostMode>(
                service: service,
                label: '访问方式',
                icon: CampusIcons.web,
                read: (s) => s.bangumiHostMode,
                values: AnimeBangumiHostMode.values,
                format: _host,
                save: (value) => service.updateSettings((s) => s.copyWith(bangumiHostMode: value)),
                subtitle: 'Bangumi 公共目录',
              ),
              '番剧库 公共目录访问策略 官方 API',
            ),
            _Setting.preference('mirror', _MirrorPreference(service: service), '自定义镜像 加速'),
          ],
        ]),
    ],
    AnimeSettingsSection.sync => [
      if (_ports.tracking != null || _ports.webDav != null)
        _group([
          if (_ports.tracking != null)
            _link(
              'bangumi',
              'Bangumi',
              CampusIcons.follow,
              () => _openSync(context, AnimeSyncTab.bangumi),
              status: _tracking,
              aliases: '绑定 追踪 授权 收藏',
            ),
          if ((_ports.tracking, _account) case (final AnimeAutoTrackingPort tracker, final account?)
              when !account.needsReauth)
            _Setting.preference(
              'autoPush',
              _Toggle(
                service: service,
                label: '看完自动同步',
                icon: CampusIcons.sync,
                subtitle: service.settings.incognito ? '无痕时暂停' : '同步已看分集到 Bangumi',
                read: (_) => tracker.autoPushEnabled,
                save: (value) => _setAutoPush(tracker, account.username, value),
              ),
              '完播 已看分集',
            ),
          if (_ports.webDav != null)
            _link(
              'webdav',
              'WebDAV',
              CampusIcons.web,
              () => _openSync(context, AnimeSyncTab.webDav),
              aliases: '备份 恢复 同步密钥 恢复码',
            ),
        ]),
    ],
    AnimeSettingsSection.reminders => _ports.maintenance == null ? [] : [_reminders(context)],
    AnimeSettingsSection.privacy => [
      _group([
        _Setting('incognito', '无痕模式', CampusIcons.hatGlasses, AnimeIncognitoControl(service: service), '不记录 隐身'),
        _Setting('history', '清空观看历史', CampusIcons.history, _ClearHistory(service: service, search: false), '清空历史 观看记录'),
        _Setting(
          'search',
          '清空搜索记录',
          CampusIcons.search,
          _ClearHistory(service: service, search: true),
          '清空搜索 最近搜索 搜索历史',
        ),
        _Setting('clear', '清除全部动漫数据', CampusIcons.delete, AnimeClearAllControl(service: service), '重置 清除数据'),
      ]),
    ],
  };

  _Setting _link(
    String id,
    String title,
    IconData icon,
    Future<void> Function() open, {
    String aliases = '',
    String? status,
  }) => _Setting(
    id,
    title,
    icon,
    CampusSettingRow(title: title, icon: icon, status: status, onTap: service.busy ? null : open),
    aliases,
  );

  _Setting _defaultToggle(AnimeDefault<bool> key, String label, IconData icon, [String aliases = '']) =>
      _Setting.preference(
        key.name,
        _Toggle(
          service: service,
          label: label,
          icon: icon,
          read: (_) => _ports.defaults?.currentDefault(key),
          save: (value) => service.saveDefault(key, value),
        ),
        aliases,
      );

  _Setting _defaultChoice<T extends Object>(
    AnimeDefault<T> key,
    String label,
    IconData icon,
    List<T> values,
    String Function(T) format, [
    String aliases = '',
  ]) => _Setting.preference(
    key.name,
    _Choice<T>(
      service: service,
      label: label,
      icon: icon,
      read: (_) => _ports.defaults?.currentDefault(key),
      values: values,
      format: format,
      save: (value) => service.saveDefault(key, value),
    ),
    aliases,
  );

  List<_Group> _danmaku(BuildContext context) => [
    _group([
      _Setting.preference(
        'danmaku',
        _Toggle(
          service: service,
          label: '默认开启弹幕',
          icon: CampusIcons.messages,
          read: (s) => s.danmakuEnabled,
          save: (value) => service.updateSettings((s) => s.copyWith(danmakuEnabled: value)),
        ),
        '弹幕开关',
      ),
      _link(
        'shield',
        '屏蔽词管理',
        CampusIcons.shieldAlert,
        () => service.pushPage<void>(
          context,
          CampusPageRoute(builder: (_) => AnimeShieldPage(workspace: service.workspace)),
        ),
        aliases: '屏蔽词 正则 过滤 黑名单 导入导出',
      ),
      _Setting.preference(
        'opacity',
        _Choice<double>(
          service: service,
          label: '不透明度',
          icon: CampusIcons.brightness,
          read: (s) => s.danmakuOpacity,
          values: [for (var i = 2; i <= 20; i++) i / 20],
          format: _percent,
          slider: true,
          save: (value) => service.updateSettings((s) => s.copyWith(danmakuOpacity: value)),
        ),
        '弹幕透明度',
      ),
      _Setting.preference(
        'speed',
        _Choice<double>(
          service: service,
          label: '滚动速度',
          icon: CampusIcons.speed,
          read: (s) => s.danmakuSpeed,
          values: [for (var i = 2; i <= 16; i++) i / 4],
          format: _speed,
          slider: true,
          save: (value) => service.updateSettings((s) => s.copyWith(danmakuSpeed: value)),
        ),
        '弹幕速度',
      ),
      _Setting.preference(
        'fontSize',
        _Choice<double>(
          service: service,
          label: '弹幕字号',
          icon: CampusIcons.handwriting,
          read: (s) => s.danmakuFontSize,
          values: [for (var i = 14; i <= 48; i++) i.toDouble()],
          format: (value) => '${value.round()} px',
          slider: true,
          save: (value) => service.updateSettings((s) => s.copyWith(danmakuFontSize: value)),
        ),
        '弹幕大小 字体',
      ),
      _Setting.preference(
        'area',
        _Choice<double>(
          service: service,
          label: '显示区域',
          icon: CampusIcons.aspectRatio,
          read: (s) => s.danmakuArea,
          values: const [.125, .25, .375, .5, .625, .75, .875, 1.0],
          format: _percent,
          slider: true,
          save: (value) => service.updateSettings((s) => s.copyWith(danmakuArea: value)),
        ),
        '弹幕区域',
      ),
    ]),
    if (_ports.defaults != null) ...[
      _group([
        _defaultToggle(AnimeDefault.scroll, '滚动弹幕', CampusIcons.skipIntro),
        _defaultToggle(AnimeDefault.top, '顶部弹幕', CampusIcons.arrowUp),
        _defaultToggle(AnimeDefault.bottom, '底部弹幕', CampusIcons.arrowDown),
        _defaultToggle(AnimeDefault.color, '彩色弹幕', CampusIcons.palette),
        _defaultToggle(AnimeDefault.bold, '粗体', CampusIcons.handwriting),
        _defaultChoice(
          AnimeDefault.lineHeight,
          '行距',
          CampusIcons.arrange,
          [1.0, 1.2, 1.4, 1.6, 1.8, 2.0, 2.5, 3.0],
          _speed,
          '行高',
        ),
        _defaultChoice(AnimeDefault.strokeWidth, '描边', CampusIcons.edit, [
          0.0,
          .5,
          1.0,
          1.5,
          2.0,
          2.5,
          3.0,
        ], (v) => '${_number(v)} px'),
        _defaultChoice(
          AnimeDefault.avoidBottomFraction,
          '底部避让',
          CampusIcons.aspectRatio,
          [0.0, .1, .15, .2, .25, .3, .4, .5],
          _percent,
          '字幕避让',
        ),
      ], '显示方式'),
      _group([
        _defaultToggle(AnimeDefault.followSpeed, '跟随播放倍速', CampusIcons.speed),
        _defaultToggle(AnimeDefault.pauseOnEdit, '编辑时暂停', CampusIcons.pause),
        _defaultChoice(AnimeDefault.offsetSec, '默认时间偏移', CampusIcons.history, [
          -30,
          -15,
          -10,
          -5,
          -3,
          -2,
          -1,
          0,
          1,
          2,
          3,
          5,
          10,
          15,
          30,
        ], (v) => '$v 秒'),
        _defaultToggle(AnimeDefault.deduplication, '合并重复弹幕', CampusIcons.mergeSchedule, '去重'),
        _defaultToggle(AnimeDefault.massive, '允许重叠', CampusIcons.hanoi),
        _defaultChoice(AnimeDefault.maxOnScreen, '同屏上限', CampusIcons.fullscreen, [
          10,
          25,
          50,
          75,
          100,
          150,
          200,
          300,
          500,
        ], (v) => '$v 条'),
        _defaultChoice(AnimeDefault.maxPerSecond, '每秒上限', CampusIcons.timer, [
          1,
          5,
          10,
          20,
          30,
          50,
          80,
          100,
        ], (v) => '$v 条'),
      ], '播放与密度'),
      _group([
        if (_supportsDanDan) ...[
          _defaultToggle(AnimeDefault.danDan, '弹弹play', CampusIcons.messages),
          _defaultChoice(
            AnimeDefault.chConvert,
            '简繁转换',
            CampusIcons.swapDevice,
            [0, 1, 2],
            (v) => switch (v) {
              1 => '转简体',
              2 => '转繁体',
              _ => '原文',
            },
          ),
        ],
        _defaultToggle(AnimeDefault.bilibili, '哔哩哔哩', CampusIcons.video, 'B站'),
        _defaultToggle(AnimeDefault.gamer, '巴哈姆特', CampusIcons.cinema),
        _defaultToggle(AnimeDefault.local, '本地导入', CampusIcons.folder),
        _defaultToggle(AnimeDefault.room, '一起看', CampusIcons.nearby),
      ], '弹幕来源'),
    ],
  ];

  _Group _reminders(BuildContext context) => _group([
    if (_maintenance == null)
      _Setting(
        'reload',
        '追番提醒',
        CampusIcons.sync,
        CampusSettingRow(
          title: _readingReminder ? '正在读取设置' : '读取设置失败，点按重试',
          icon: CampusIcons.sync,
          busy: _readingReminder,
          onTap: _readingReminder ? null : _readReminder,
        ),
      )
    else ...[
      _Setting.preference(
        'reminder',
        _Toggle(
          service: service,
          label: '新集播出时提醒',
          icon: CampusIcons.reminder,
          // [人工决策-2026-12-24 17:20:00] 开关直接生效，仍按系统流程申请通知权限。
          subtitle: '定时查询 Bangumi，开启时申请通知权限',
          read: (_) => _maintenance!.enabled,
          save: (value) => _saveReminder(context, (latest) => latest.copyWith(enabled: value)),
        ),
        '追番更新提醒 通知权限',
      ),
      _Setting.preference(
        'interval',
        _Choice<int>(
          service: service,
          label: '检查频率',
          icon: CampusIcons.timer,
          read: (_) => _maintenance!.intervalHours,
          values: AnimeMaintenancePreferences.intervals,
          format: (hours) => '每 $hours 小时',
          save: (value) => _saveReminder(context, (latest) => latest.copyWith(intervalHours: value)),
        ),
        '检查间隔',
      ),
      _Setting.preference(
        'wifi',
        _Toggle(
          service: service,
          label: '仅 Wi-Fi',
          icon: CampusIcons.web,
          read: (_) => _maintenance!.wifiOnly,
          save: (value) => _saveReminder(context, (latest) => latest.copyWith(wifiOnly: value)),
        ),
        '无线网络',
      ),
      _Setting.preference(
        'quietHours',
        _Toggle(
          service: service,
          label: '校园免打扰时段静音',
          icon: CampusIcons.mute,
          read: (_) => _maintenance!.respectQuietHours,
          save: (value) => _saveReminder(context, (latest) => latest.copyWith(respectQuietHours: value)),
        ),
        '静音时段',
      ),
    ],
  ]);
}

class _MirrorPreference extends _Preference<String> {
  _MirrorPreference({required super.service})
    : super(
        label: '公共目录镜像',
        icon: CampusIcons.web,
        read: (s) => s.bangumiMirror,
        save: (value) => service.updateSettings((s) => s.copyWith(bangumiMirror: value)),
      );

  @override
  Widget control(
    BuildContext context,
    Widget leading,
    String selected,
    ValueChanged<String>? onChanged,
    GlobalKey anchor,
  ) {
    final official = service.settings.bangumiHostMode == AnimeBangumiHostMode.official;
    return ListTile(
      leading: leading,
      title: Text(label),
      subtitle: Text(
        official
            ? '仅官方模式下停用'
            : selected.isEmpty
            ? '未设置'
            : selected,
      ),
      trailing: const CampusIcon(CampusIcons.next, size: 20),
      onTap: official || onChanged == null
          ? null
          : () async {
              final generation = service.dataGeneration;
              final field = GlobalKey<FormFieldState<String>>();
              String? normalize(String? raw) => service.ports.defaults?.normalizeBangumiMirror(raw ?? '');
              final result = await showCampusDialog<String>(
                context: context,
                builder: (dialog) {
                  void submit() {
                    if (ModalRoute.isCurrentOf(dialog) != true || !field.currentState!.validate()) return;
                    Navigator.pop(dialog, normalize(field.currentState!.value));
                  }

                  return CampusGlassDialog(
                    title: Text(label),
                    scrollable: true,
                    content: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      spacing: campusFieldGap(dialog),
                      children: [
                        const Text('镜像可收到搜索词、筛选条件和日历请求。账号授权只发给官方。'),
                        TextFormField(
                          key: field,
                          initialValue: selected,
                          keyboardType: TextInputType.url,
                          autocorrect: false,
                          enableSuggestions: false,
                          maxLength: 512,
                          decoration: const InputDecoration(labelText: 'HTTPS 地址，留空停用', errorMaxLines: 2),
                          onFieldSubmitted: (_) => submit(),
                          validator: (input) => normalize(input) == null ? '仅填写公网 HTTPS 域名及可选端口' : null,
                        ),
                      ],
                    ),
                    actions: [
                      TextButton.icon(
                        onPressed: () => Navigator.pop(dialog),
                        icon: const CampusIcon(CampusIcons.close),
                        label: const Text('取消'),
                      ),
                      FilledButton.icon(
                        onPressed: submit,
                        icon: const CampusIcon(CampusIcons.check),
                        label: const Text('保存'),
                      ),
                    ],
                  );
                },
              );
              if (context.mounted && result != null && generation == service.dataGeneration) onChanged(result);
            },
    );
  }
}

String _number(double value) => value.toStringAsFixed(2).replaceFirst(RegExp(r'\.?0+$'), '');
String _percent(double value) => '${_number(value * 100)}%';
String _speed(double value) => '${_number(value)}×';

Widget _icon(BuildContext context, IconData icon, {bool saving = false}) {
  final glyph = CampusIcon(icon, color: CampusPalette.of(context).primary, size: saving ? 16 : 24);
  return saving ? CampusProgressRing(size: 24, child: glyph) : glyph;
}

/// 更多页与设置共用启动偏好。隐藏栏不启动滑块动画，避免占住全局交互标记。
class AnimeStartupControl extends StatelessWidget {
  const AnimeStartupControl({super.key, required this.service});
  final AnimeService service;

  @override
  Widget build(BuildContext context) => _Segments(
    service: service,
    label: '默认启动模式',
    icon: CampusIcons.cinema,
    read: (s) => s.startupMode,
    options: const {
      CinemaStartupMode.normal: '普通',
      CinemaStartupMode.anime: '动漫',
      CinemaStartupMode.rememberLast: '记住上次',
    },
    save: service.setStartupMode,
  );
}

class AnimeIncognitoControl extends StatelessWidget {
  const AnimeIncognitoControl({super.key, required this.service});
  final AnimeService service;

  @override
  Widget build(BuildContext context) => _Toggle(
    service: service,
    label: '无痕模式',
    icon: CampusIcons.hatGlasses,
    read: (s) => s.incognito,
    save: (value) => service.setIncognito(
      value,
      onWidgetClearFailed: () {
        if (context.mounted) showCampusToast(context, '无痕已开启，桌面卡片撤下未确认，回到前台时重试');
      },
    ),
  );
}

/// 下载页和设置共用同一份配额，工作区写回后再更新数值。
class AnimeQuotaControl extends StatelessWidget {
  const AnimeQuotaControl({super.key, required this.service});
  final AnimeService service;

  @override
  Widget build(BuildContext context) => _Choice(
    service: service,
    label: '离线配额',
    icon: CampusIcons.folder,
    read: (s) => s.offlineQuotaBytes,
    values: [for (var i = 0; i <= 8; i++) 1 << (30 + i)],
    format: (value) => '${_number(value / (1 << 30))} GiB',
    save: (value) => service.updateSettings((s) => s.copyWith(offlineQuotaBytes: value)),
  );
}

String animeStorageSize(int bytes) {
  if (bytes < 1024) return '$bytes B';
  final (shift, unit) = bytes >= 1 << 30
      ? (30, 'GiB')
      : bytes >= 1 << 20
      ? (20, 'MiB')
      : (10, 'KiB');
  final number = (bytes / (1 << shift)).toStringAsFixed(1).replaceFirst(RegExp(r'\.0$'), '');
  return '$number $unit';
}

/// 入口共用同一套清除范围、凭据提醒和工作区重绑流程。
Future<bool?> clearAnimeData(BuildContext context, AnimeService service) async {
  final generation = service.dataGeneration;
  // [人工决策-2026-12-24 17:20:00] 一次确认完整说明本机清除范围与凭据风险。
  final confirmed = await showCampusConfirm(
    context,
    title: '确认清除动漫数据？',
    // 长文案：列出数据、授权和密钥范围，说明不可撤销、恢复码及普通影院保留。
    message: '将删除本机追番、历史、番源、离线文件、缓存、设置、动漫授权、同步凭据和密钥。无法撤销，请先保管好恢复码。普通影院数据保留，下次默认进入普通模式。',
    action: '确认清除',
    destructive: true,
  );
  if (!context.mounted || !confirmed || service.busy || generation != service.dataGeneration) return null;
  // 存储页清除后会按工作区代次重建内容，提示条绑定路由，避免随原按钮销毁。
  final route = ModalRoute.of(context);
  final navigator = Navigator.of(context);
  final ok = await service.clearAll();
  if (navigator.mounted && route?.isCurrent == true) {
    showCampusToast(navigator.context, ok ? '已清除动漫数据' : '未能全部清除，请核对动漫数据');
  }
  return ok;
}

class AnimeClearAllControl extends StatelessWidget {
  const AnimeClearAllControl({super.key, required this.service});
  final AnimeService service;
  @override
  Widget build(BuildContext context) =>
      _DataRemoval(service: service, title: '清除全部动漫数据', onTap: () => clearAnimeData(context, service));
}

class _ClearHistory extends StatelessWidget {
  const _ClearHistory({required this.service, required this.search});

  final AnimeService service;
  final bool search;

  @override
  Widget build(BuildContext context) {
    final title = search ? '清空搜索记录' : '清空观看历史';
    return _DataRemoval(
      service: service,
      title: title,
      icon: search ? CampusIcons.search : CampusIcons.history,
      onTap: () async {
        final generation = service.dataGeneration;
        final confirmed = await showCampusConfirm(
          context,
          title: '$title？',
          message: search ? '将删除本机所有动漫搜索记录。' : '将删除本机观看记录和播放进度，追番和离线文件会保留。',
          action: '清空',
          destructive: true,
        );
        if (!context.mounted || !confirmed || service.busy || generation != service.dataGeneration) return;
        final ok = await (search ? service.clearSearchHistory() : service.clearHistory());
        if (context.mounted) showCampusToast(context, ok ? '已$title' : '清空未确认，核对后再试');
      },
    );
  }
}

class _DataRemoval extends StatefulWidget {
  const _DataRemoval({required this.service, required this.title, required this.onTap, this.icon = CampusIcons.delete});

  final AnimeService service;
  final String title;
  final IconData icon;
  final Future<void> Function() onTap;

  @override
  State<_DataRemoval> createState() => _DataRemovalState();
}

class _DataRemovalState extends State<_DataRemoval> {
  bool _active = false;
  Future<void> _remove() async {
    if (_active || widget.service.busy) return;
    setState(() => _active = true);
    try {
      await widget.onTap();
    } finally {
      if (mounted) setState(() => _active = false);
    }
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: widget.service,
    builder: (context, _) {
      final danger = CampusPalette.of(context).danger;
      return ListTile(
        minTileHeight: 60,
        leading: _active && widget.service.busy
            ? _icon(context, widget.icon, saving: true)
            : CampusIcon(widget.icon, color: danger),
        title: BalancedText(widget.title, style: TextStyle(color: danger)),
        onTap: widget.service.busy || _active ? null : _remove,
      );
    },
  );
}

enum _DataAction { covers, all }

class AnimeDataMenu extends StatefulWidget {
  const AnimeDataMenu({super.key, required this.service, this.navigation = false});
  final AnimeService service;
  final bool navigation;

  @override
  State<AnimeDataMenu> createState() => _AnimeDataMenuState();
}

class _AnimeDataMenuState extends State<AnimeDataMenu> {
  bool _clearing = false;

  Future<void> _clearCovers() async {
    final service = widget.service;
    setState(() => _clearing = true);
    final int bytes;
    try {
      bytes = await service.coverCacheBytes();
    } catch (error, stack) {
      campusLog('[Anime] action=cover_cache_bytes errorType=${error.runtimeType}\n$stack');
      if (mounted) showCampusToast(context, '封面缓存统计失败，请重试');
      return;
    } finally {
      if (mounted) setState(() => _clearing = false);
    }
    if (!mounted || service.busy) return;
    if (bytes == 0) {
      showCampusToast(context, '暂无封面缓存');
      return;
    }
    final confirmed = await showCampusConfirm(
      context,
      title: '清除封面缓存？',
      message: '动漫封面占用 ${animeStorageSize(bytes)}。已下载的剧集和普通影院海报会保留。',
      action: '清除',
      destructive: true,
    );
    if (!confirmed || !mounted || service.busy) return;
    setState(() => _clearing = true);
    final ok = await service.clearCoverCache();
    if (!mounted) return;
    setState(() => _clearing = false);
    showCampusToast(context, ok ? '已清除封面缓存' : '封面缓存清除失败，请重试');
  }

  Future<void> _manage(BuildContext anchor) async {
    final service = widget.service;
    final action = await showCampusMenu<_DataAction>(
      anchor,
      items: const [
        CampusMenuItem(value: _DataAction.covers, label: '清除封面缓存', icon: CampusIcons.images),
        CampusMenuItem(value: _DataAction.all, label: '清除动漫数据', icon: CampusIcons.delete, destructive: true),
      ],
    );
    if (action == null || !mounted || service.busy) return;
    if (action == _DataAction.covers) return _clearCovers();
    setState(() => _clearing = true);
    try {
      await clearAnimeData(context, service);
    } finally {
      if (mounted) setState(() => _clearing = false);
    }
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: widget.service,
    builder: (anchor, _) => widget.navigation
        ? CampusMenuButton(label: '数据管理', busy: _clearing, onOpen: _clearing || widget.service.busy ? null : _manage)
        : IconButton(
            tooltip: '数据管理',
            onPressed: _clearing || widget.service.busy ? null : () => _manage(anchor),
            icon: _icon(context, CampusIcons.manage, saving: _clearing),
          ),
  );
}

/// 每项从工作区已提交的值渲染。保存中在原处显示进度，其余设置暂不接受重复写入。
abstract class _Preference<T extends Object> extends StatefulWidget {
  const _Preference({
    required this.service,
    required this.label,
    required this.icon,
    required this.read,
    required this.save,
  });

  final AnimeService service;
  final String label;
  final IconData icon;
  final T? Function(AnimeSettings) read;
  final Future<bool> Function(T) save;

  Widget control(BuildContext context, Widget leading, T selected, ValueChanged<T>? onChanged, GlobalKey anchor);

  @override
  State<_Preference<T>> createState() => _PreferenceState<T>();
}

class _PreferenceState<T extends Object> extends State<_Preference<T>> {
  bool _saving = false;
  late final _anchor = GlobalKey();

  Future<void> _change(T value) async {
    if (!mounted || _saving || widget.service.busy || value == widget.read(widget.service.settings)) return;
    setState(() => _saving = true);
    final ok = await widget.save(value);
    if (!mounted) return;
    setState(() => _saving = false);
    if (!ok) showCampusToast(context, '设置未保存，请重试');
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: widget.service,
    builder: (context, _) {
      final value = widget.read(widget.service.settings);
      if (value == null) return const SizedBox.shrink();
      return widget.control(
        context,
        _icon(context, widget.icon, saving: _saving),
        value,
        _saving || widget.service.busy ? null : _change,
        _anchor,
      );
    },
  );
}

class _Toggle extends _Preference<bool> {
  const _Toggle({
    required super.service,
    required super.label,
    required super.icon,
    required super.read,
    required super.save,
    this.subtitle,
  });

  final String? subtitle;

  @override
  Widget control(
    BuildContext context,
    Widget leading,
    bool selected,
    ValueChanged<bool>? onChanged,
    GlobalKey anchor,
  ) => CampusGlassScope(
    mode: CampusGlassMode.off,
    capped: false,
    child: IgnorePointer(
      ignoring: onChanged == null,
      child: CampusSwitchTile(
        leading: leading,
        title: BalancedText(label),
        subtitle: subtitle == null ? null : BalancedText(subtitle!),
        value: selected,
        onChanged: (value) => onChanged?.call(value),
      ),
    ),
  );
}

class _Segments<T extends Object> extends _Preference<T> {
  const _Segments({
    required super.service,
    required super.label,
    required super.icon,
    required super.read,
    required super.save,
    required this.options,
  });

  final Map<T, String> options;

  @override
  Widget control(BuildContext context, Widget leading, T selected, ValueChanged<T>? onChanged, GlobalKey anchor) =>
      Padding(
        padding: const EdgeInsets.fromLTRB(CampusGap.medium, CampusGap.large, CampusGap.medium, CampusGap.small),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          spacing: CampusGap.small,
          children: [
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: CampusGap.tight),
              child: Row(
                spacing: CampusGap.large,
                children: [
                  leading,
                  Expanded(child: BalancedText(label, style: Theme.of(context).textTheme.bodyLarge)),
                ],
              ),
            ),
            LayoutBuilder(
              builder: (context, box) {
                final style = Theme.of(context).textTheme.labelLarge;
                final needed = options.values.fold<double>(
                  0,
                  (sum, label) => sum + campusTextWidth(context, label, style: style) + 22,
                );
                if (needed > box.maxWidth) {
                  return CampusGlassScope(
                    mode: CampusGlassMode.off,
                    capped: false,
                    child: Wrap(
                      spacing: CampusGap.small,
                      runSpacing: CampusGap.tight,
                      children: [
                        for (final entry in options.entries)
                          CampusGlassChip(
                            label: entry.value,
                            selected: selected == entry.key,
                            onSelected: onChanged == null ? null : (_) => onChanged(entry.key),
                          ),
                      ],
                    ),
                  );
                }
                return CampusSegmented<T>(
                  key: ValueKey(TickerMode.valuesOf(context).enabled ? null : selected),
                  values: options.keys.toList(),
                  label: (value) => options[value]!,
                  selected: selected,
                  onSelected: onChanged,
                );
              },
            ),
          ],
        ),
      );
}

class _Choice<T extends Object> extends _Preference<T> {
  const _Choice({
    required super.service,
    required super.label,
    required super.icon,
    required super.read,
    required super.save,
    required this.values,
    required this.format,
    this.subtitle,
    this.slider = false,
  });

  final List<T> values;
  final String Function(T) format;
  final String? subtitle;
  final bool slider;

  @override
  Widget control(BuildContext context, Widget leading, T selected, ValueChanged<T>? onChanged, GlobalKey anchor) {
    final palette = CampusPalette.of(context);
    final text = Theme.of(context).textTheme;
    final menuIcon = campusNativeMenu && campusSymbol(icon) == null ? CampusIcons.filter : icon;
    Widget row(T value) => ListTile(
      leading: leading,
      minTileHeight: 60,
      title: Wrap(
        alignment: WrapAlignment.spaceBetween,
        crossAxisAlignment: WrapCrossAlignment.center,
        spacing: CampusGap.small,
        runSpacing: CampusGap.tight,
        children: [
          BalancedText(label, style: text.bodyLarge),
          Text(
            format(value),
            style: text.bodyMedium?.copyWith(
              color: palette.onSurfaceVariant,
              fontFeatures: const [FontFeature.tabularFigures()],
            ),
          ),
        ],
      ),
      subtitle: subtitle == null ? null : BalancedText(subtitle!),
      trailing: CampusIcon(CampusIcons.expand, key: anchor, size: 20, color: palette.onSurfaceVariant),
      onTap: onChanged == null
          ? null
          : () async {
              final generation = service.dataGeneration;
              final result = await showCampusMenu<T>(
                anchor.currentContext ?? context,
                selected: selected,
                items: [for (final value in values) CampusMenuItem(value: value, label: format(value), icon: menuIcon)],
              );
              if (context.mounted && result != null && generation == service.dataGeneration) onChanged(result);
            },
    );
    if (!slider) return row(selected);
    return _PreviewSlider<T>(label: label, values: values, selected: selected, onChanged: onChanged, header: row);
  }
}

/// 拖动只更新行内预览。精确档位仍可通过箭头菜单选择，保存结果以工作区回读为准。
class _PreviewSlider<T extends Object> extends StatefulWidget {
  const _PreviewSlider({
    required this.label,
    required this.values,
    required this.selected,
    required this.onChanged,
    required this.header,
  });

  final String label;
  final List<T> values;
  final T selected;
  final ValueChanged<T>? onChanged;
  final Widget Function(T) header;

  @override
  State<_PreviewSlider<T>> createState() => _PreviewSliderState<T>();
}

class _PreviewSliderState<T extends Object> extends State<_PreviewSlider<T>> {
  double? _position;
  int? _pointer;

  int get _last => widget.values.length - 1;
  T _choice(double value) => widget.values[(value * _last).round()];

  // 播放器可能保存旧版或带舍入误差的值。只把滑块吸附到最近档位，不回写原值。
  double get _selectedPosition {
    final List<Object> values = widget.values;
    final selected = widget.selected;
    if (selected is num && values is List<num>) {
      var best = 0;
      for (var i = 1; i <= _last; i++) {
        if ((values[i] - selected).abs() < (values[best] - selected).abs()) best = i;
      }
      return best / _last;
    }
    return values.indexOf(selected).clamp(0, _last) / _last;
  }

  void _change(double value) {
    if (_pointer == null) {
      // iOS 读屏直接发 onChanged，不会发 onChangeEnd。
      widget.onChanged?.call(_choice(value));
      return;
    }
    setState(() => _position = value);
  }

  void _finish(double value) {
    if (_position == null) return;
    setState(() => _position = null);
    widget.onChanged?.call(_choice(value));
  }

  @override
  Widget build(BuildContext context) {
    final position = _position;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        widget.header(position == null ? widget.selected : _choice(position)),
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: CampusGap.small),
          child: Listener(
            onPointerDown: (event) => _pointer ??= event.pointer,
            onPointerUp: (event) {
              if (_pointer != event.pointer) return;
              _pointer = null;
              if (_position case final value?) _finish(value);
            },
            onPointerCancel: (event) {
              if (_pointer != event.pointer) return;
              _pointer = null;
              setState(() => _position = null);
            },
            child: CampusGlassScope(
              mode: CampusGlassMode.off,
              capped: false,
              child: CampusSlider(
                value: position ?? _selectedPosition,
                label: widget.label,
                onChanged: widget.onChanged == null ? null : _change,
                onChangeEnd: _finish,
              ),
            ),
          ),
        ),
      ],
    );
  }
}
