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
import 'package:superxd/theme/campus_segmented.dart';
import 'package:superxd/theme/campus_surface.dart';
import 'package:superxd/theme/campus_symbols.dart';
import 'package:superxd/theme/campus_theme.dart';
import 'package:superxd/theme/campus_tokens.dart';
import 'package:superxd/theme/campus_transitions.dart';
import 'package:superxd/theme/campus_typesetting.dart';
import 'package:superxd/theme/native_glass.dart';
import 'package:superxd/theme/scroll_edge_fade.dart';
import 'package:superxd/toolbox/cinema/anime/anime_section_host.dart';
import 'package:superxd/toolbox/cinema/anime/anime_service.dart';
import 'package:superxd/toolbox/cinema/anime/anime_settings_port.dart';
import 'package:superxd/toolbox/cinema/anime/anime_settings_shield.dart';

class AnimeSettingsPage extends StatelessWidget {
  const AnimeSettingsPage({super.key, required this.service, this.initialSection});

  final AnimeService service;
  final AnimeSettingsSection? initialSection;

  static Widget _group(BuildContext context, String title, List<Widget> rows) => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    spacing: CampusGap.small,
    children: [
      Padding(
        padding: const EdgeInsets.only(left: CampusGap.medium),
        child: Semantics(header: true, child: Text(title, style: Theme.of(context).textTheme.titleMedium)),
      ),
      CampusSurface(
        padding: EdgeInsets.zero,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            for (final (index, row) in rows.indexed) ...[
              if (index > 0) Divider(height: 1, indent: 56, color: CampusPalette.of(context).outlineSubtle),
              row,
            ],
          ],
        ),
      ),
    ],
  );

  AnimeDefaultsPort? get _defaults => service.ports.defaults;

  Widget _defaultToggle(AnimeDefault<bool> key, String label, IconData icon) => _Toggle(
    service: service,
    label: label,
    icon: icon,
    read: (_) => _defaults?.currentDefault(key),
    save: (value) => service.saveDefault(key, value),
  );

  Widget _defaultChoice<T extends Object>(
    AnimeDefault<T> key,
    String label,
    IconData icon,
    List<T> values,
    String Function(T) format,
  ) => _Choice<T>(
    service: service,
    label: label,
    icon: icon,
    read: (_) => _defaults?.currentDefault(key),
    values: values,
    format: format,
    save: (value) => service.saveDefault(key, value),
  );

  Widget _advancedDanmaku(BuildContext context) => _page(context, '弹幕高级设置', [
    _group(context, '显示方式', [
      _defaultToggle(AnimeDefault.scroll, '滚动弹幕', CampusIcons.skipIntro),
      _defaultToggle(AnimeDefault.top, '顶部弹幕', CampusIcons.arrowUp),
      _defaultToggle(AnimeDefault.bottom, '底部弹幕', CampusIcons.arrowDown),
      _defaultToggle(AnimeDefault.color, '彩色弹幕', CampusIcons.palette),
      _defaultToggle(AnimeDefault.bold, '粗体', CampusIcons.handwriting),
      _defaultChoice(AnimeDefault.lineHeight, '行距', CampusIcons.arrange,
          [1.0, 1.2, 1.4, 1.6, 1.8, 2.0, 2.5, 3.0], _speed),
      _defaultChoice(AnimeDefault.strokeWidth, '描边', CampusIcons.edit,
          [0.0, .5, 1.0, 1.5, 2.0, 2.5, 3.0], (v) => '${_number(v)} px'),
      _defaultChoice(AnimeDefault.avoidBottomFraction, '底部避让', CampusIcons.aspectRatio,
          [0.0, .1, .15, .2, .25, .3, .4, .5], _percent),
    ]),
    const SizedBox(height: CampusGap.section),
    _group(context, '播放与密度', [
      _defaultToggle(AnimeDefault.followSpeed, '跟随播放倍速', CampusIcons.speed),
      _defaultToggle(AnimeDefault.pauseOnEdit, '编辑时暂停', CampusIcons.pause),
      _defaultChoice(AnimeDefault.offsetSec, '默认时间偏移', CampusIcons.history,
          [-30, -15, -10, -5, -3, -2, -1, 0, 1, 2, 3, 5, 10, 15, 30], (v) => '$v 秒'),
      _defaultToggle(AnimeDefault.deduplication, '合并重复弹幕', CampusIcons.mergeSchedule),
      _defaultToggle(AnimeDefault.massive, '允许重叠', CampusIcons.hanoi),
      _defaultChoice(AnimeDefault.maxOnScreen, '同屏上限', CampusIcons.fullscreen,
          [10, 25, 50, 75, 100, 150, 200, 300, 500], (v) => '$v 条'),
      _defaultChoice(AnimeDefault.maxPerSecond, '每秒上限', CampusIcons.timer,
          [1, 5, 10, 20, 30, 50, 80, 100], (v) => '$v 条'),
    ]),
    const SizedBox(height: CampusGap.section),
    _group(context, '弹幕来源', [
      if (service.danDanConfigured) ...[
        _defaultToggle(AnimeDefault.danDan, '弹弹play', CampusIcons.messages),
        _defaultChoice(AnimeDefault.chConvert, '简繁转换', CampusIcons.swapDevice,
            [0, 1, 2], (v) => switch (v) { 1 => '转简体', 2 => '转繁体', _ => '原文' }),
      ] else
        ListTile(
          leading: _icon(context, CampusIcons.messages),
          title: const BalancedText('弹弹play 未配置'),
          subtitle: const Text('可导入本地弹幕'),
        ),
      _defaultToggle(AnimeDefault.bilibili, '哔哩哔哩', CampusIcons.video),
      _defaultToggle(AnimeDefault.gamer, '巴哈姆特', CampusIcons.cinema),
      _defaultToggle(AnimeDefault.local, '本地导入', CampusIcons.folder),
      _defaultToggle(AnimeDefault.room, '一起看', CampusIcons.nearby),
    ]),
  ]);

  Widget _danmaku(BuildContext context) => _group(context, '弹幕', [
    _Toggle(
      service: service,
      label: '默认开启弹幕',
      icon: CampusIcons.messages,
      read: (s) => s.danmakuEnabled,
      save: (value) => service.updateSettings((s) => s.copyWith(danmakuEnabled: value)),
    ),
    _Choice(
      service: service,
      label: '不透明度',
      icon: CampusIcons.brightness,
      read: (s) => s.danmakuOpacity,
      values: [for (var i = 1; i <= 10; i++) i / 10],
      format: _percent,
      save: (value) => service.updateSettings((s) => s.copyWith(danmakuOpacity: value)),
    ),
    _Choice(
      service: service,
      label: '滚动速度',
      icon: CampusIcons.speed,
      read: (s) => s.danmakuSpeed,
      values: const [.5, .75, 1.0, 1.25, 1.5, 1.75, 2.0, 2.5, 3.0, 4.0],
      format: _speed,
      save: (value) => service.updateSettings((s) => s.copyWith(danmakuSpeed: value)),
    ),
    _Choice(
      service: service,
      label: '弹幕字号',
      icon: CampusIcons.handwriting,
      read: (s) => s.danmakuFontSize,
      values: [for (var i = 14; i <= 48; i += 2) i.toDouble()],
      format: (value) => '${value.round()} px',
      save: (value) => service.updateSettings((s) => s.copyWith(danmakuFontSize: value)),
    ),
    _Choice(
      service: service,
      label: '显示区域',
      icon: CampusIcons.aspectRatio,
      read: (s) => s.danmakuArea,
      values: const [.125, .25, .375, .5, .625, .75, .875, 1.0],
      format: _percent,
      save: (value) => service.updateSettings((s) => s.copyWith(danmakuArea: value)),
    ),
    if (_defaults != null)
      ListenableBuilder(
        listenable: service,
        builder: (context, _) => ListTile(
          leading: _icon(context, CampusIcons.filter),
          title: const BalancedText('弹幕高级设置'),
          trailing: const CampusIcon(CampusIcons.next, size: 20),
          onTap: service.busy ? null : () => service.pushPage(context, CampusPageRoute<void>(builder: _advancedDanmaku)),
        ),
      ),
    ListenableBuilder(
      listenable: service,
      builder: (context, _) => ListTile(
        leading: _icon(context, CampusIcons.shieldAlert),
        title: const BalancedText('屏蔽词管理'),
        trailing: const CampusIcon(CampusIcons.next, size: 20),
        onTap: service.busy ? null : () => service.pushPage(
          context,
          CampusPageRoute<void>(builder: (_) => AnimeShieldPage(workspace: service.workspace)),
        ),
      ),
    ),
  ]);

  Widget _playback(BuildContext context) => _group(context, '启动与播放', [
    AnimeStartupControl(service: service),
    _defaultChoice(AnimeDefault.playbackSpeed, '默认倍速', CampusIcons.speed,
        [.5, .75, 1.0, 1.25, 1.5, 1.75, 2.0, 2.5, 3.0], _speed),
    _defaultToggle(AnimeDefault.autoNext, '自动连播', CampusIcons.skipNext),
    _Segments(
      service: service,
      label: '跳过片头片尾',
      icon: CampusIcons.skipIntro,
      read: (s) => s.skipMode,
      options: const {
        AnimeSkipMode.off: '关闭',
        AnimeSkipMode.ask: '询问',
        AnimeSkipMode.automatic: '自动',
      },
      save: (value) => service.updateSettings((s) => s.copyWith(skipMode: value)),
    ),
  ]);

  Widget _appearance(BuildContext context) => _group(context, '外观与隐私', [
    _Segments(
      service: service,
      label: '追番布局',
      icon: CampusIcons.services,
      read: (s) => s.followLayout,
      options: {
        AnimeFollowLayout.grid: '网格',
        AnimeFollowLayout.list: '列表',
        if (service.settings.followLayout == AnimeFollowLayout.cover) AnimeFollowLayout.cover: '纯封面',
      },
      save: service.setFollowLayout,
    ),
    _Choice(
      service: service,
      label: '追番排序',
      icon: CampusIcons.arrange,
      read: (s) => s.followSort,
      values: AnimeFollowSort.values,
      format: (value) => switch (value) {
        AnimeFollowSort.recent => '最近更新',
        AnimeFollowSort.title => '番剧名称',
        AnimeFollowSort.rating => '评分',
        AnimeFollowSort.airDate => '放送日期',
      },
      save: service.sortFollows,
    ),
    AnimeIncognitoControl(service: service),
  ]);

  @override
  Widget build(BuildContext context) => _page(context, '动漫设置', [
    _playback(context),
    const SizedBox(height: CampusGap.section),
    _danmaku(context),
    const SizedBox(height: CampusGap.section),
    _group(context, '离线下载', [
      AnimeQuotaControl(service: service),
      _defaultChoice(AnimeDefault.episodeConcurrency, '同时下载', CampusIcons.download,
          [1, 2, 3, 4, 5], (v) => '$v 集'),
      _defaultChoice(AnimeDefault.segmentConcurrency, '分片并发', CampusIcons.boxes,
          [1, 2, 3, 4, 5, 6, 7, 8], (v) => '$v 路'),
    ]),
    const SizedBox(height: CampusGap.section),
    if (service.ports.maintenance != null) ...[
      ListenableBuilder(
        listenable: service,
        builder: (context, _) => switch (service.ports.maintenance) {
          final port? => _MaintenanceGroup(
            key: ValueKey((port, service.dataGeneration)),
            service: service,
            port: port,
          ),
          null => const SizedBox.shrink(),
        },
      ),
      const SizedBox(height: CampusGap.section),
    ],
    _appearance(context),
    if (_defaults != null) ...[
      const SizedBox(height: CampusGap.section),
      _group(context, 'Bangumi 目录', [
        _Choice<AnimeBangumiHostMode>(
          service: service,
          label: '访问方式',
          icon: CampusIcons.web,
          read: (s) => s.bangumiHostMode,
          values: AnimeBangumiHostMode.values,
          format: (mode) => switch (mode) {
            AnimeBangumiHostMode.auto => '自动',
            AnimeBangumiHostMode.official => '仅官方',
            AnimeBangumiHostMode.apiFirst => 'API 优先',
          },
          save: (value) => service.updateSettings((s) => s.copyWith(bangumiHostMode: value)),
        ),
        _MirrorPreference(service: service),
      ]),
    ],
  ], dataMenu: true);

  Widget _page(BuildContext context, String title, List<Widget> groups, {bool dataMenu = false}) => Scaffold(
    appBar: AppBar(
      leading: IconButton(
        tooltip: '返回',
        icon: const CampusIcon(CampusIcons.back),
        onPressed: () => Navigator.maybePop(context),
      ),
      title: Text(title),
      actions: [if (dataMenu) AnimeDataMenu(service: service, navigation: true)],
    ),
    body: SafeArea(
      bottom: false,
      child: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 620),
          child: CampusScrollFade(
            child: ListView(
              padding: campusScrollPadding(context, const EdgeInsets.all(CampusGap.large)),
              children: groups,
            ),
          ),
        ),
      ),
    ),
  );
}

class _MirrorPreference extends _Preference<String> {
  _MirrorPreference({required super.service}) : super(
    label: '公共目录镜像',
    icon: CampusIcons.web,
    read: (s) => s.bangumiMirror,
    save: (value) => service.updateSettings((s) => s.copyWith(bangumiMirror: value)),
  );

  @override
  Widget control(BuildContext context, Widget leading, String selected, ValueChanged<String>? onChanged, GlobalKey anchor) {
    final official = service.settings.bangumiHostMode == AnimeBangumiHostMode.official;
    return ListTile(
      leading: leading,
      title: Text(label),
      subtitle: Text(official ? '仅官方模式下停用' : selected.isEmpty ? '未设置' : selected),
      trailing: const CampusIcon(CampusIcons.next, size: 20),
      onTap: official || onChanged == null ? null : () async {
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

class _MaintenanceGroup extends StatefulWidget {
  const _MaintenanceGroup({super.key, required this.service, required this.port});

  final AnimeService service;
  final AnimeMaintenancePort port;

  @override
  State<_MaintenanceGroup> createState() => _MaintenanceGroupState();
}

class _MaintenanceGroupState extends State<_MaintenanceGroup> {
  AnimeMaintenancePreferences? _saved;
  bool _loading = true;

  @override
  void initState() {
    super.initState();
    unawaited(_load());
  }

  Future<void> _load() async {
    if (!_loading) setState(() => _loading = true);
    try {
      _saved = await widget.port.load();
    } catch (error, stack) {
      campusLog('[Anime] action=read_maintenance errorType=${error.runtimeType}\n$stack');
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  Future<bool> _save(AnimeMaintenancePreferences Function(AnimeMaintenancePreferences) edit) async {
    String? notice;
    final port = widget.port;
    final ok = await widget.service.updateMaintenance(() async {
      // 后台检查也会更新检查时间，写入前只改本次选中的偏好。
      final latest = await port.load();
      final next = edit(latest);
      try {
        await port.save(next);
        _saved = next;
      } on AnimeNotificationDenied {
        _saved = latest;
        notice = '未获得通知权限，请在系统设置中允许通知';
      } on AnimeScheduleException {
        _saved = next;
        notice = '设置已保存，后台排程未确认';
        rethrow;
      }
    });
    if (mounted && notice != null) showCampusToast(context, notice!);
    return ok || notice != null;
  }

  @override
  Widget build(BuildContext context) => AnimeSettingsPage._group(context, '追番更新提醒', [
    if (_saved == null)
      ListTile(
        leading: _icon(context, CampusIcons.sync, saving: _loading),
        title: Text(_loading ? '正在读取设置' : '读取设置失败，点按重试'),
        onTap: _loading ? null : _load,
      )
    else ...[
      _Toggle(
        service: widget.service,
        label: '新集播出时提醒',
        icon: CampusIcons.reminder,
        consent: '按设定间隔向 Bangumi 查询在追番剧的播出进度。',
        read: (_) => _saved!.enabled,
        save: (value) => _save((latest) => latest.copyWith(enabled: value)),
      ),
      _Choice<int>(
        service: widget.service,
        label: '检查频率',
        icon: CampusIcons.timer,
        read: (_) => _saved!.intervalHours,
        values: AnimeMaintenancePreferences.intervals,
        format: (hours) => '每 $hours 小时',
        save: (value) => _save((latest) => latest.copyWith(intervalHours: value)),
      ),
      _Toggle(
        service: widget.service,
        label: '仅 Wi-Fi',
        icon: CampusIcons.web,
        read: (_) => _saved!.wifiOnly,
        save: (value) => _save((latest) => latest.copyWith(wifiOnly: value)),
      ),
      _Toggle(
        service: widget.service,
        label: '校园免打扰时段静音',
        icon: CampusIcons.mute,
        read: (_) => _saved!.respectQuietHours,
        save: (value) => _save((latest) => latest.copyWith(respectQuietHours: value)),
      ),
    ],
  ]);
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
    save: (value) => service.setIncognito(value, onWidgetClearFailed: () {
      if (context.mounted) showCampusToast(context, '无痕已开启，桌面卡片撤下未确认，回到前台时重试');
    }),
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
  final (shift, unit) = bytes >= 1 << 30 ? (30, 'GiB') : bytes >= 1 << 20 ? (20, 'MiB') : (10, 'KiB');
  final number = (bytes / (1 << shift)).toStringAsFixed(1).replaceFirst(RegExp(r'\.0$'), '');
  return '$number $unit';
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
    final proceed = await showCampusConfirm(
      context,
      title: '清除动漫数据？',
      message: '会删除本机追番、历史、规则、下载和设置，下次默认进入普通模式。普通影院数据保留。',
      action: '继续',
    );
    if (!proceed || !mounted || service.busy) return;
    final confirmed = await showCampusConfirm(
      context,
      title: '确认清除动漫数据？',
      message: '本机的动漫授权、同步凭据和密钥也会删除，无法撤销。请先保管好恢复码。',
      action: '确认清除',
      destructive: true,
    );
    if (!confirmed || !mounted || service.busy) return;
    setState(() => _clearing = true);
    final ok = await service.clearAll();
    if (!mounted) return;
    setState(() => _clearing = false);
    showCampusToast(context, ok ? '已清除动漫数据' : '未能全部清除，请核对动漫数据');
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
      if (value == null) {
        return ListTile(
          enabled: false,
          leading: CampusIcon(widget.icon),
          title: BalancedText(widget.label),
          trailing: const Text('未接入'),
        );
      }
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
    this.consent,
  });

  final String? consent;

  @override
  Widget control(BuildContext context, Widget leading, bool selected, ValueChanged<bool>? onChanged, GlobalKey anchor) => CampusGlassScope(
    mode: CampusGlassMode.off,
    capped: false,
    child: IgnorePointer(
      ignoring: onChanged == null,
      child: CampusSwitchTile(
        leading: leading,
        title: BalancedText(label),
        value: selected,
        onChanged: (value) async {
          if (value && consent != null) {
            final allowed = await showCampusConfirm(context, title: '允许自动联网？', message: consent!, action: '允许');
            if (!allowed || !context.mounted) return;
          }
          onChanged?.call(value);
        },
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
  Widget control(BuildContext context, Widget leading, T selected, ValueChanged<T>? onChanged, GlobalKey anchor) => Padding(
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
        CampusSegmented<T>(
          key: ValueKey(TickerMode.valuesOf(context).enabled ? null : selected),
          values: options.keys.toList(),
          label: (value) => options[value]!,
          selected: selected,
          onSelected: onChanged,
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
  });

  final List<T> values;
  final String Function(T) format;

  @override
  Widget control(BuildContext context, Widget leading, T selected, ValueChanged<T>? onChanged, GlobalKey anchor) {
    final palette = CampusPalette.of(context);
    final text = Theme.of(context).textTheme;
    final menuIcon = campusNativeMenu && campusSymbol(icon) == null ? CampusIcons.filter : icon;
    return ListTile(
      leading: leading,
      title: Wrap(
        alignment: WrapAlignment.spaceBetween,
        crossAxisAlignment: WrapCrossAlignment.center,
        spacing: CampusGap.small,
        runSpacing: CampusGap.tight,
        children: [
          BalancedText(label, style: text.bodyLarge),
          Text(format(selected), style: text.bodyMedium?.copyWith(color: palette.onSurfaceVariant)),
        ],
      ),
      trailing: CampusIcon(CampusIcons.expand, key: anchor, size: 20, color: palette.onSurfaceVariant),
      onTap: onChanged == null ? null : () async {
        final result = await showCampusMenu<T>(
          anchor.currentContext ?? context,
          selected: selected,
          items: [for (final value in values) CampusMenuItem(value: value, label: format(value), icon: menuIcon)],
        );
        if (context.mounted && result != null) onChanged(result);
      },
    );
  }
}
