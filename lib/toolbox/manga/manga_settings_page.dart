import 'dart:async';

import 'package:flutter/material.dart';

import 'package:superxd/domain/campus_log.dart';
import 'package:superxd/domain/manga_library_models.dart';
import 'package:superxd/domain/manga_maintenance_models.dart';
import 'package:superxd/domain/manga_plugin_models.dart';
import 'package:superxd/domain/manga_reader_models.dart';
import 'package:superxd/domain/manga_remote_models.dart';
import 'package:superxd/domain/manga_settings_models.dart';
import 'package:superxd/domain/manga_storage_location.dart';
import 'package:superxd/domain/manga_text_normalize.dart';
import 'package:superxd/domain/manga_workspace_port.dart';
import 'package:superxd/theme/campus_glass_controls.dart';
import 'package:superxd/theme/campus_glass_menu.dart';
import 'package:superxd/theme/campus_icons.dart';
import 'package:superxd/theme/campus_loading.dart';
import 'package:superxd/theme/campus_palette.dart';
import 'package:superxd/theme/campus_search_field.dart';
import 'package:superxd/theme/campus_surface.dart';
import 'package:superxd/theme/campus_tokens.dart';
import 'package:superxd/theme/campus_transitions.dart';
import 'package:superxd/theme/campus_typesetting.dart';
import 'package:superxd/theme/native_glass.dart';
import 'package:superxd/theme/scroll_edge_fade.dart';
import 'package:superxd/toolbox/manga/manga_backup_page.dart';
import 'package:superxd/toolbox/manga/manga_chapter_download.dart' show mangaCanAct;
import 'package:superxd/toolbox/manga/manga_detail_page.dart';
import 'package:superxd/toolbox/manga/manga_downloads_page.dart';
import 'package:superxd/toolbox/manga/manga_extensions_page.dart';
import 'package:superxd/toolbox/manga/manga_history_view.dart';
import 'package:superxd/toolbox/manga/manga_import.dart';
import 'package:superxd/toolbox/manga/manga_library_settings.dart';
import 'package:superxd/toolbox/manga/manga_maintenance_page.dart';
import 'package:superxd/toolbox/manga/manga_parts.dart';
import 'package:superxd/toolbox/manga/manga_pin_lock.dart';
import 'package:superxd/toolbox/manga/manga_service.dart';
import 'package:superxd/toolbox/manga/manga_trackers_page.dart';
import 'package:superxd/toolbox/manga/manga_ui.dart';
import 'package:superxd/toolbox/manga/reader/manga_reader_settings_sheet.dart';
import 'package:superxd/toolbox/toolbox_module.dart';
import 'package:superxd/toolbox/toolbox_runtime.dart';

part 'package:superxd/toolbox/manga/manga_settings_sections.dart';
part 'package:superxd/toolbox/manga/manga_storage_settings.dart';

const mangaTrackerSummary = 'Bangumi 等进度同步';

enum _Section {
  library('书架', CampusIcons.library, [
    '网格布局', '竖屏列数', '横屏列数', '卡片与顶栏', '未读角标', '已下载角标', '本地角标', '语言角标',
    '快捷续读按钮', '显示分类标签栏', '显示藏书数量', '收藏与更新', '默认入架分类', '智能周期跳过',
    '跳过已完结', '跳过有未读章', '跳过未开始阅读', '同步刷新元数据', '排除分类',
  ]),
  reader('阅读器', CampusIcons.course, [
    '默认阅读模式', '默认屏幕方向', '双页模式', '双页封面独立单页', '宽图处理', '缩放模式', '缩放起点',
    '缩放后先平移', '自动裁边', '显示与交互', '反转点击热区', '始终显示底部信息栏', '翻页过渡动画', '刘海屏铺满显示',
    '长按图片菜单', '双击缩放倍率', '进度条位置', '音量键翻页', '反转音量键', '屏幕常亮', '沉浸全屏',
    '低内存模式', '自动滚动默认间隔', '条漫与连续竖向', '左右留白边距', '允许双指缩出', '独立点击热区',
    '章节导航', '跳过已读章节', '跳过重复话号章节', '跳过筛选隐藏章节', '色彩与显示', '灰阶', '反色',
    '自定义亮度', '阅读背景', '墨水屏翻页刷新', '滤镜与显示', '颜色滤镜', '颜色混合', '不透明度', '红', '绿', '蓝',
  ]),
  download('下载', CampusIcons.download, [
    '下载队列', '配额上限', '最大并发数', '失败重试次数', '仅 Wi-Fi 下载', '保存为 CBZ',
    '离线清理', '读后删除', '延迟时间', '自动更新与下载', '自动更新书架', '更新间隔', '新章自动下载', '排除分类',
  ]),
  browse('浏览与图源', CampusIcons.compass, [
    '管理扩展仓库', '默认图源语言', '自动切至最快线路', '测速', '封面大陆中继', 'wsrv', '内容分级上限', '全局搜索', '全局搜源并发数',
  ]),
  tracking('追踪', CampusIcons.bookmark, ['进度同步', '读完自动同步进度', '仅 Wi-Fi 同步', '管理追踪账号', '直连', '增强', '迁移记录']),
  storage('数据与存储', CampusIcons.folder, [
    '存储位置', '目录结构', '外部目录', '选择外部存储目录', '更换存储目录', '应用私有目录', '恢复默认私有目录',
    '文件 App', '选择其他目录', '启用公共下载目录', 'local', 'downloads', 'autobackup', '外部副本',
    '存储占用', '本地漫画', '离线章节', '封面缓存', '读图缓存上限', '自动备份', '数据库', '总计',
    '缓存清理', '清理读图页缓存', '清理封面缓存', '回收数据库空间',
    '本地管理', '导入归档', '导入文件夹', '重新扫描本地目录', '导入与备份', '恢复', '备份与侧车',
    '自动私有备份', '自动备份并保存外部副本', '备份间隔', '保留份数', 'tachibk', 'sxdsidecar',
  ]),
  privacy('安全与隐私', CampusIcons.privacy, [
    '无痕模式', '防截屏策略', '截图', '漫画独立密码锁', '设置密码', '修改密码', '切后台自动锁定', '关闭密码锁', 'PIN',
  ]),
  advanced('高级', CampusIcons.filter, [
    '会话与书架', '清除全部图源验证会话', '重置书架筛选与排序', '本机索引', '重建中文与拼音搜索索引',
    '重建书架章节统计摘要', '清除全部漫画数据', '清除数据',
  ]);

  const _Section(this.label, this.icon, this.keywords);
  final String label;
  final IconData icon;
  final List<String> keywords;
}

final _searchSeparator = RegExp(r'[\s‐‑–-]');
String _searchKey(String text) => normalizeMangaSearchText(text).replaceAll(_searchSeparator, '');
final _index = {for (final s in _Section.values) s: [s.label, ...s.keywords].map(_searchKey).join('\n')};

class MangaSettingsPage extends StatefulWidget {
  const MangaSettingsPage({super.key, required this.runtime, required this.service, required this.onClearData});

  final ToolboxRuntime runtime;
  final MangaService service;
  final Future<void> Function(BuildContext) onClearData;

  @override
  State<MangaSettingsPage> createState() => _SettingsHub();
}

class _SettingsHub extends State<MangaSettingsPage> {
  final _search = TextEditingController();
  late var _summaries = readMangaData(_read);

  @override
  void dispose() {
    _search.dispose();
    super.dispose();
  }

  Future<Map<_Section, String>> _read() async {
    final service = widget.service;
    final workspace = service.workspace;
    final (s, library, reader, maintenance, download) = await (
      workspace.moduleSettings(), workspace.preferences(), workspace.readerPreferences(),
      workspace.maintenancePreferences(), workspace.downloadPreferences(),
    ).wait;
    final layout = mangaLibraryLayouts.firstWhere((item) => item.value == library.view).label;
    final mode = mangaReaderModeItems.firstWhere((item) => item.value == reader.mode).label;
    final zoom = reader.doubleTapZoom ? '双击 ${reader.doubleTapScale.toStringAsFixed(1)}×' : '双击缩放已关闭';
    final languages = switch (s.defaultSourceLanguages.length) {
      0 => '全部语言',
      1 => mangaLanguageLabel(s.defaultSourceLanguages.first),
      final n => '$n 种语言',
    };
    final privacy = campusIos ? (reader.incognito ? '无痕模式' : '普通模式') : switch (s.secureScreenMode) {
      MangaSecureScreenMode.off => '防截屏关闭',
      MangaSecureScreenMode.incognito => '无痕防截屏',
      MangaSecureScreenMode.always => '全程防截屏',
    };
    final filters = [library.unread, library.started, library.downloaded, library.bookmarked, library.completed];
    final count = filters.where((value) => value != MangaFilter.any).length;
    return {
      _Section.library: '$layout · ${s.portraitColumns == 0 ? '自动列数' : '竖屏 ${s.portraitColumns} 列'}',
      _Section.reader: '$mode · $zoom',
      _Section.download: '${mangaByteSize(download.quotaBytes)} · ${s.downloadWifiOnly ? '仅 Wi-Fi' : '${s.downloadConcurrency} 个并发'}',
      _Section.browse: '$languages · 并发 ${s.globalSearchConcurrency} 路',
      _Section.tracking: '${maintenance.autoTrack ? '自动同步' : '手动同步'} · ${maintenance.wifiOnly ? '仅 Wi-Fi' : '不限网络'}',
      _Section.storage: '${maintenance.autoBackup ? '自动备份' : '手动备份'} · 保留 ${mangaBackupKeepOptions[maintenance.backupKeepCount]}',
      _Section.privacy: '$privacy · ${service.mangaPinEnabled ? '密码锁已开' : '未设密码'}',
      _Section.advanced: '${count == 0 ? '无筛选' : '$count 项筛选'} · ${library.descending ? '降序' : '升序'}',
    };
  }

  void _refresh() => setState(() {
    _summaries = readMangaData(_read);
  });

  Future<void> _open(_Section section) async {
    FocusScope.of(context).unfocus();
    final runtime = widget.runtime;
    final service = widget.service;
    final page = switch (section) {
      _Section.library => MangaLibrarySettingsPage(runtime: runtime, service: service),
      _Section.reader => MangaReaderGlobalSettingsPage(runtime: runtime, service: service),
      _Section.download => MangaDownloadSettingsPage(runtime: runtime, service: service),
      _Section.browse => MangaBrowseSettingsPage(runtime: runtime, service: service),
      _Section.tracking => MangaTrackerSettingsPage(runtime: runtime, service: service),
      _Section.storage => MangaStorageSettingsPage(runtime: runtime, service: service),
      _Section.privacy => MangaSecuritySettingsPage(runtime: runtime, service: service),
      _Section.advanced => MangaAdvancedSettingsPage(runtime: runtime, service: service, onClearData: widget.onClearData),
    };
    await Navigator.push(context, CampusPageRoute<void>(builder: (_) => page));
    if (mounted && ModalRoute.of(context)?.isCurrent == true) _refresh();
  }

  Widget _list(BuildContext context, AsyncSnapshot<Map<_Section, String>> snapshot) {
    final query = _searchKey(_search.text);
    final labels = snapshot.data;
    final matches = _Section.values.where((s) =>
        _index[s]!.contains(query) || _searchKey(labels?[s] ?? '').contains(query)).toList();
    const groups = [
      [_Section.library, _Section.reader, _Section.download],
      [_Section.browse, _Section.tracking],
      [_Section.storage, _Section.privacy, _Section.advanced],
    ];
    return Column(
      children: [
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: CampusGap.large, vertical: CampusGap.tight),
          child: CampusSearchField(
            controller: _search,
            hint: '搜索设置',
            enableIMEPersonalizedLearning: !widget.service.confirmedIncognito,
            onSubmitted: (_) {
              if (matches.length == 1) unawaited(_open(matches.single));
            },
          ),
        ),
        Expanded(
          child: CampusScrollFade(
            child: ListView(
              keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
              padding: campusScrollPadding(context, const EdgeInsets.all(CampusGap.large)),
              children: [
                if (snapshot.hasError) CampusLoadError(message: '当前设置读取失败', onRetry: _refresh),
                if (matches.isEmpty)
                  mangaActivityEmpty(context, CampusIcons.search, '没有匹配的设置', subtitle: '试试换个关键词'),
                for (final group in query.isEmpty ? groups : [matches])
                  if (group.isNotEmpty)
                    Padding(
                      padding: const EdgeInsets.only(bottom: CampusGap.medium),
                      child: mangaSettingGroup(context, [
                        for (final s in group)
                          MangaSettingRow(
                            icon: s.icon,
                            label: s.label,
                            subtitle: labels?[s] ?? '—',
                            onTap: () => _open(s),
                          ),
                      ]),
                    ),
              ],
            ),
          ),
        ),
      ],
    );
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: mangaAppBar(context, '设置', onBack: () => Navigator.pop(context), incognito: widget.service.confirmedIncognito),
    body: SafeArea(
      bottom: false,
      child: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 620),
          child: FutureBuilder(
            future: _summaries,
            builder: (context, snapshot) {
              final loading = snapshot.connectionState != ConnectionState.done;
              if (loading && !snapshot.hasData) return const CampusLoading(label: '读取设置');
              return CampusReloadGuard(
                loading: loading,
                child: ListenableBuilder(
                  listenable: _search, builder: (context, _) => _list(context, snapshot),
                ),
              );
            },
          ),
        ),
      ),
    ),
  );
}

Widget mangaSettingGroup(BuildContext context, List<Widget> rows) => CampusSurface(
  padding: EdgeInsets.zero,
  child: Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      for (final (index, row) in rows.indexed) ...[
        if (index != 0) Divider(height: 1, indent: 52, color: CampusPalette.of(context).outlineSubtle),
        row,
      ],
    ],
  ),
);

abstract class _SettingsPage extends StatefulWidget {
  const _SettingsPage({super.key, required this.runtime, required this.service});
  final ToolboxRuntime runtime;
  final MangaService service;
}

abstract class _SettingsState<W extends _SettingsPage, T extends Object> extends State<W> {
  String get title;
  Future<T> load();
  List<Widget> sections(T data);

  MangaWorkspacePort get workspace => widget.service.workspace;
  Future<T>? _initial;
  T? _current;
  String? _busy;
  bool get saving => _busy != null;

  @override
  void didUpdateWidget(W oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (identical(oldWidget.service, widget.service)) return;
    _initial = null;
    _current = null;
    _busy = null;
  }

  bool Function() _guardSettings(MangaService service) {
    final restore = service.restoreRevision;
    final lock = service.lockRevision;
    return () => mounted && identical(widget.service, service) && service.mangaUnlocked &&
        mangaCanAct(context, service, restore, lockRevision: lock);
  }

  // 先等写入，再取回工作区确认的设置。保留当前列表和滚动位置，失败时回读权威值。
  Future<void> run(Future<void> Function() task, {String? label, bool notify = true}) async {
    if (_busy != null || !mounted) return;
    final service = widget.service;
    bool sameService() => identical(service, widget.service);
    setState(() => _busy = label ?? '');
    try {
      await task();
      if (notify && mounted && sameService()) service.refresh();
    } on MangaProtectionSaved catch (error, stack) {
      campusLog('[Manga] action=settingsCleanup errorType=${error.cause.runtimeType}\n$stack');
      if (mounted && sameService()) showCampusToast(context, '防截屏策略已保存，缓存或队列调整失败');
    } on MangaScheduleException catch (error, stack) {
      if (mounted && sameService()) {
        showMangaError(context, error.cause, stack, message: '设置已保存，排程更新失败');
      } else {
        campusLog('[Manga] action=settings_schedule errorType=${error.cause.runtimeType}\n$stack');
      }
    } catch (error, stack) {
      if (mounted && sameService() && !service.applyingPrivacy) {
        showMangaError(context, error, stack, message: mangaRemoteError(error, '操作未完成，请核对当前设置'));
      } else {
        campusLog('[Manga] action=settings errorType=${error.runtimeType}\n$stack');
      }
    } finally {
      // 失败期间由根遮罩统一重试，避免设置页提前读出尚未受保护的策略或缓存同一次错误。
      if (service.privacyRecovery case final recovery?) await recovery;
      if (mounted && sameService()) {
        try {
          final data = await load();
          if (mounted && sameService()) _current = data;
        } catch (error, stack) {
          campusLog('[Manga] action=reloadSettings errorType=${error.runtimeType}\n$stack');
          if (mounted && sameService()) {
            _current = null;
            _initial = null;
          }
        }
        if (mounted && sameService()) setState(() => _busy = null);
      }
    }
  }

  Future<void> save(MangaModuleSettings value) => run(() => widget.service.saveModuleSettings(value));

  // [人工决策-2026-12-24 17:20:00] 直接按用户切换的开关更新维护偏好，不再重复询问联网。
  Future<void> saveMaintenance(MangaMaintenanceEdit edit) =>
      run(() => workspace.updateMaintenancePreferences(edit), notify: false);

  Future<void> push(Widget page) => Navigator.push(context, CampusPageRoute<void>(builder: (_) => page));

  Widget group(String heading, List<Widget> rows) => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      if (heading.isNotEmpty) MangaDateHeader(heading),
      mangaSettingGroup(context, rows),
    ],
  );

  Widget toggle(String label, IconData icon, bool value, ValueChanged<bool> change, {String? subtitle}) => CampusSwitchTile(
    title: BalancedText(label),
    subtitle: subtitle == null ? null : Text(subtitle),
    leading: CampusIcon(icon, color: CampusPalette.of(context).primary),
    value: value,
    onChanged: change,
  );

  Widget choice<V>(String label, IconData icon, V value, Map<V, String> options, ValueChanged<V> change) =>
      _SettingChoiceRow<V>(label: label, icon: icon, value: value, options: options, onChanged: change);

  Widget action(String label, IconData icon, Future<void> Function() task, {String? summary, String? subtitle, bool notify = true}) => MangaSettingRow(
    label: label,
    icon: icon,
    summary: summary,
    wrapSummary: summary != null,
    subtitle: subtitle,
    onTap: () => run(task, label: label, notify: notify),
    trailing: _busy == label ? const CampusLoader(size: 20) : null,
  );

  Widget multi<V>(
    String label,
    IconData icon,
    Map<V, String> options,
    Set<V> selected,
    ValueChanged<Set<V>> change, {
    String emptyLabel = '未选择',
  }) {
    final current = selected.where(options.containsKey).toSet();
    return MangaSettingRow(
      label: label,
      icon: icon,
      summary: current.isEmpty ? emptyLabel : current.length == 1 ? options[current.first] : '已选 ${current.length} 项',
      wrapSummary: true,
      onTap: () async {
        final choices = options.entries.toList(growable: false);
        final values = {...current};
        final result = await showCampusSheet<Set<V>>(
          context: context,
          builder: (sheet) => MangaSheet(
            title: label,
            child: StatefulBuilder(
              builder: (context, update) => Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Flexible(
                    child: ListView.builder(
                      shrinkWrap: true,
                      itemCount: choices.length,
                      itemBuilder: (_, index) {
                        final entry = choices[index];
                        return toggle(entry.value, icon, values.contains(entry.key), (v) => update(() {
                          if (v) {
                            values.add(entry.key);
                          } else {
                            values.remove(entry.key);
                          }
                        }));
                      },
                    ),
                  ),
                  Padding(
                    padding: const EdgeInsets.all(CampusGap.large),
                    child: FilledButton.icon(
                      icon: const CampusIcon(CampusIcons.check),
                      label: const Text('完成'),
                      onPressed: () => Navigator.pop(sheet, values),
                    ),
                  ),
                ],
              ),
            ),
          ),
        );
        if (mounted && result != null && (current.length != result.length || !current.containsAll(result))) {
          change(result);
        }
      },
    );
  }

  @override
  Widget build(BuildContext context) => MangaToolPage<T>(
    title: title,
    maxWidth: 620,
    saving: saving,
    future: _initial ??= readMangaData(load),
    retry: () => setState(() {
      _initial = null;
    }),
    content: (data) => IgnorePointer(
      ignoring: _busy != null,
      child: ListView(
        padding: campusScrollPadding(context, const EdgeInsets.symmetric(horizontal: CampusGap.large, vertical: CampusGap.small)),
        children: sections(_current ?? data),
      ),
    ),
  );
}

String mangaByteSize(int bytes) {
  if (bytes == 0) return '0 B';
  final (scale, unit) = switch (bytes) {
    >= 1 << 30 => (30, 'GiB'),
    >= 1 << 20 => (20, 'MiB'),
    >= 1 << 10 => (10, 'KiB'),
    _ => (0, 'B'),
  };
  return '${mangaSizeNumber(bytes, scale)} $unit';
}

String mangaSizeNumber(int bytes, int scale) => (bytes / (1 << scale)).toStringAsFixed(1).replaceFirst(RegExp(r'\.0$'), '');

/// 把弹出菜单锚定在右侧下拉箭头，确保在右半屏贴近当前值展开而非左漂。
class _SettingChoiceRow<V> extends StatefulWidget {
  const _SettingChoiceRow({
    required this.label,
    required this.icon,
    required this.value,
    required this.options,
    required this.onChanged,
  });

  final String label;
  final IconData icon;
  final V value;
  final Map<V, String> options;
  final ValueChanged<V> onChanged;

  @override
  State<_SettingChoiceRow<V>> createState() => _SettingChoiceRowState<V>();
}

class _SettingChoiceRowState<V> extends State<_SettingChoiceRow<V>> {
  final _anchor = GlobalKey();

  Future<void> _open() async {
    final target = _anchor.currentContext ?? context;
    final result = await showCampusMenu<V>(
      target,
      selected: widget.value,
      items: [for (final item in widget.options.entries) CampusMenuItem(value: item.key, label: item.value)],
    );
    if (mounted && result != null && result != widget.value) widget.onChanged(result);
  }

  @override
  Widget build(BuildContext context) => MangaSettingRow(
    label: widget.label,
    icon: widget.icon,
    summary: widget.options[widget.value],
    wrapSummary: true,
    trailing: SizedBox(
      key: _anchor,
      height: kMinInteractiveDimension,
      child: Center(
        widthFactor: 1,
        child: CampusIcon(CampusIcons.expand, size: 20, color: CampusPalette.of(context).onSurfaceVariant),
      ),
    ),
    onTap: _open,
  );
}
