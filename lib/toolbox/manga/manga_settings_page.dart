import 'dart:async';

import 'package:flutter/material.dart';

import 'package:superxd/domain/campus_log.dart';
import 'package:superxd/domain/manga_library_models.dart';
import 'package:superxd/domain/manga_maintenance_models.dart';
import 'package:superxd/domain/manga_models.dart' show ContentRating;
import 'package:superxd/domain/manga_plugin_models.dart';
import 'package:superxd/domain/manga_reader_models.dart';
import 'package:superxd/domain/manga_remote_models.dart';
import 'package:superxd/domain/manga_settings_models.dart';
import 'package:superxd/domain/manga_storage_location.dart';
import 'package:superxd/domain/manga_text_normalize.dart';
import 'package:superxd/domain/manga_workspace_port.dart';
import 'package:superxd/theme/campus_icons.dart';
import 'package:superxd/theme/campus_loading.dart';
import 'package:superxd/theme/campus_palette.dart';
import 'package:superxd/theme/campus_search_field.dart';
import 'package:superxd/theme/campus_setting_row.dart';
import 'package:superxd/theme/campus_surface.dart';
import 'package:superxd/theme/campus_tokens.dart';
import 'package:superxd/theme/campus_transitions.dart';
import 'package:superxd/theme/campus_typesetting.dart';
import 'package:superxd/theme/native_glass.dart';
import 'package:superxd/theme/scroll_edge_fade.dart';
import 'package:superxd/toolbox/manga/manga_backup_page.dart';
import 'package:superxd/toolbox/manga/manga_chapter_download.dart' show mangaCanAct;
import 'package:superxd/toolbox/manga/manga_detail_page.dart';
import 'package:superxd/toolbox/manga/manga_extensions_page.dart';
import 'package:superxd/toolbox/manga/manga_import.dart';
import 'package:superxd/toolbox/manga/manga_library_settings.dart';
import 'package:superxd/toolbox/manga/manga_maintenance_controls.dart';
import 'package:superxd/toolbox/manga/manga_parts.dart';
import 'package:superxd/toolbox/manga/manga_pin_lock.dart';
import 'package:superxd/toolbox/manga/manga_service.dart';
import 'package:superxd/toolbox/manga/manga_setting_controls.dart';
import 'package:superxd/toolbox/manga/manga_trackers_page.dart';
import 'package:superxd/toolbox/manga/manga_ui.dart';
import 'package:superxd/toolbox/manga/reader/manga_reader_settings_sheet.dart';
import 'package:superxd/toolbox/toolbox_module.dart';
import 'package:superxd/toolbox/toolbox_runtime.dart';

part 'package:superxd/toolbox/manga/manga_settings_sections.dart';
part 'package:superxd/toolbox/manga/manga_storage_settings.dart';

const mangaTrackerSummary = 'Bangumi 等进度同步';

abstract interface class _Setting {
  String get label;
}

final mangaQuotaOptions = Map<int, String>.unmodifiable({
  for (final bytes in [512 << 20, for (final gib in const [1, 2, 4, 8, 16]) gib << 30]) bytes: mangaByteSize(bytes),
});

Future<bool> confirmMangaDeleteAfterRead(BuildContext context) => showCampusConfirm(
  context,
  title: '开启读后删除？',
  message: '读完后自动删除离线副本（含外部下载），保留有书签、已固定和正在阅读的章节。',
  action: '开启',
  destructive: true,
);

enum _Section {
  library('书架', CampusIcons.library),
  reader('阅读器', CampusIcons.course),
  download('下载', CampusIcons.download),
  browse('浏览与图源', CampusIcons.compass),
  tracking('追踪', CampusIcons.bookmark),
  storage('数据与存储', CampusIcons.folder),
  privacy('安全与隐私', CampusIcons.privacy),
  advanced('高级', CampusIcons.filter);

  const _Section(this.label, this.icon);
  final String label;
  final IconData icon;
}

final _searchSeparator = RegExp(r'[\s‐‑–-]');
String _searchKey(String text) => normalizeMangaSearchText(text).replaceAll(_searchSeparator, '');

/// 只在这里补充同义词。搜索和实际控件共用分区、标题与独立的枚举标识。
const _aliases = <Object, List<String>>{
  _Item.quota: ['离线配额', '暂存', '下载预留', '保留余量'],
  _Item.fastest: ['测速'],
  _Item.relay: ['wsrv'],
  _Item.trackers: ['直连', '增强', '迁移记录', 'Bangumi'],
  _Item.secure: ['截图'],
  _Item.pin: ['PIN'],
  MangaReaderSetting.filterColor: ['滤镜与显示'],
  _StorageItem.usage: ['总计', '漫画内容', '备份与数据库'],
  _StorageItem.location: ['外部目录', '应用私有目录'],
  _StorageItem.structure: ['local', 'downloads', 'autobackup'],
  _StorageItem.publicDirectory: ['文件 App'],
  _StorageItem.pageCache: ['清理读图页缓存'],
  _StorageItem.coverCache: ['清理封面缓存'],
  _StorageItem.database: ['回收数据库空间'],
  _StorageItem.backup: ['恢复', 'tachibk', 'sxdsidecar'],
};

// 一项有多个平台或状态标题时，精确输入哪个就展示哪个。是否可用仍以详情页为准。
const _changePin = '修改密码';
const _iosCapture = '防截屏';
const _iosDirectory = '使用「文件」App 目录';
const _changeDirectory = '更换存储目录';
const _otherDirectory = '选择其他目录';
final _alternateTitles = <Object, List<String>>{
  _Item.pin: [_changePin],
  _Item.secure: [_iosCapture],
  _StorageItem.publicDirectory: [_iosDirectory],
  _StorageItem.pickDirectory: [_changeDirectory, _otherDirectory],
  MangaMaintenanceSetting.autoBackup: [MangaMaintenanceSetting.autoBackup.labelFor(MangaStorageMode.external)],
};

class _SearchEntry {
  _SearchEntry(this.item, this.section, String group, this.label)
      : path = '${section.label} › $group',
        name = _searchKey(label),
        titles = {for (final t in _alternateTitles[item] ?? const <String>[]) _searchKey(t): t},
        keywords = [section.label, group, ...?_aliases[item]].map(_searchKey).join('\n');

  final Object item;
  final _Section section;
  final String path;
  final String label;
  final String name;
  final Map<String, String> titles;
  final String keywords;

  String titleFor(String query) => titles[query] ?? (name.contains(query)
      ? label
      : titles.entries.where((e) => e.key.contains(query)).firstOrNull?.value ?? label);
}

_SearchEntry _maintenanceEntry(MangaMaintenanceSetting item) {
  final (section, group) = switch (item.group) {
    MangaMaintenanceGroup.update => (_Section.download, _Item.downloadExcluded.group),
    MangaMaintenanceGroup.tracking => (_Section.tracking, '进度同步'),
    MangaMaintenanceGroup.backup => (_Section.storage, _StorageItem.backup.group),
  };
  return _SearchEntry(item, section, group, item.label);
}

final _index = [
  for (final i in _Item.values) _SearchEntry(i, i.section, i.group, i.label),
  for (final i in MangaReaderSetting.values) _SearchEntry(i, _Section.reader, i.section.label, i.label),
  for (final i in _StorageItem.values) _SearchEntry(i, _Section.storage, i.group, i.label),
  for (final i in MangaMaintenanceSetting.values) _maintenanceEntry(i),
];

/// 请求归属搜索页。宽窄切换即使重建详情，也只消费每次点击一次。
final class MangaSettingTarget {
  MangaSettingTarget._(this._item, this._request);

  final Object _item;
  final int _request;
  bool _consumed = false;
}

class MangaSettingsPage extends StatefulWidget {
  const MangaSettingsPage({super.key, required this.runtime, required this.service, required this.onClearData});

  final ToolboxRuntime runtime;
  final MangaService service;
  final Future<void> Function(BuildContext) onClearData;

  @override
  State<MangaSettingsPage> createState() => _SettingsHub();
}

class _SettingsHub extends State<MangaSettingsPage> {
  _Section _selected = _Section.library;
  MangaSettingTarget? _target;
  int _request = 0;
  bool _busy = false;
  bool _pushed = false;
  void _writing(bool value) => setState(() => _busy = value);
  final _search = TextEditingController();
  late var _summaries = readMangaData(_read);

  @override
  void didUpdateWidget(MangaSettingsPage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(widget.service, oldWidget.service)) {
      _summaries = readMangaData(_read);
      _busy = false;
      _target = null;
    }
  }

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

  _SettingsPage _detail(_Section section, MangaSettingTarget? target, {required bool embedded}) {
    final runtime = widget.runtime;
    final service = widget.service;
    final saved = embedded ? _refresh : null;
    return switch (section) {
      _Section.library => MangaLibrarySettingsPage(
        runtime: runtime, service: service, embedded: embedded, target: target, onSaved: saved,
      ),
      _Section.reader => MangaReaderGlobalSettingsPage(
        runtime: runtime, service: service, embedded: embedded, target: target, onSaved: saved,
      ),
      _Section.download => MangaDownloadSettingsPage(
        runtime: runtime, service: service, embedded: embedded, target: target, onSaved: saved,
      ),
      _Section.browse => MangaBrowseSettingsPage(
        runtime: runtime, service: service, embedded: embedded, target: target, onSaved: saved,
      ),
      _Section.tracking => MangaTrackerSettingsPage(
        runtime: runtime, service: service, embedded: embedded, target: target, onSaved: saved,
      ),
      _Section.storage => MangaStorageSettingsPage(
        runtime: runtime, service: service, embedded: embedded, target: target, onSaved: saved,
      ),
      _Section.privacy => MangaSecuritySettingsPage(
        runtime: runtime, service: service, embedded: embedded, target: target, onSaved: saved,
      ),
      _Section.advanced => MangaAdvancedSettingsPage(
        runtime: runtime, service: service, embedded: embedded, target: target, onSaved: saved,
        onClearData: widget.onClearData,
      ),
    };
  }

  Future<void> _open(_Section section, bool wide, [_SearchEntry? match]) async {
    if (_busy || !mounted) return;
    FocusScope.of(context).unfocus();
    final target = match == null ? null : MangaSettingTarget._(match.item, ++_request);
    if (wide) {
      setState(() {
        _selected = section;
        _target = target;
      });
      return;
    }
    // 独立详情仍在栈顶时展开窗口，不提前挂载可能读到旧偏好的右栏。
    final page = _detail(section, target, embedded: false);
    _pushed = true;
    try {
      await Navigator.push(context, CampusPageRoute<void>(builder: (_) => page));
    } finally {
      _pushed = false;
      if (mounted && ModalRoute.of(context)?.isCurrent == true) _refresh();
    }
  }

  Widget _list(AsyncSnapshot<Map<_Section, String>> snapshot, bool wide) {
    final query = _searchKey(_search.text);
    final labels = snapshot.data;
    // 完整标题先于包含它的词条，两个分区中的同名操作都保留。
    final matches = query.isEmpty ? const <_SearchEntry>[] : [
      for (final i in _index) if (i.name == query) i,
      for (final i in _index) if (i.name != query && i.name.contains(query)) i,
      for (final i in _index) if (!i.name.contains(query) && (i.keywords.contains(query) || i.titles.keys.any((t) => t.contains(query)))) i,
    ];
    final summaries = query.isEmpty || matches.isNotEmpty ? const <_Section>[] : [
      for (final section in _Section.values)
        if (_searchKey(labels?[section] ?? '').contains(query)) section,
    ];
    const groups = [
      [_Section.library, _Section.reader, _Section.download],
      [_Section.browse, _Section.tracking],
      [_Section.storage, _Section.privacy, _Section.advanced],
    ];
    Widget entry(_Section section, [_SearchEntry? match]) {
      final selected = wide && section == _selected && match?.item == _target?._item;
      final row = CampusSettingRow(
        key: ValueKey(match?.item ?? section),
        icon: section.icon,
        title: match?.titleFor(query) ?? section.label,
        subtitle: match?.path ?? labels?[section] ?? '—',
        onTap: () => _open(section, wide, match),
      );
      return selected
          ? Semantics(selected: true, child: ColoredBox(color: CampusPalette.of(context).selectedFill, child: row))
          : row;
    }
    return Column(
      children: [
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: CampusGap.large, vertical: CampusGap.tight),
          child: CampusSearchField(
            controller: _search,
            hint: '搜索设置',
            enableIMEPersonalizedLearning: !widget.service.confirmedIncognito,
            onSubmitted: (_) {
              if (matches.length == 1) unawaited(_open(matches.single.section, wide, matches.single));
              if (summaries.length == 1) unawaited(_open(summaries.single, wide));
            },
          ),
        ),
        Expanded(
          child: CampusScrollFade(
            child: ListView(
              key: ValueKey(query),
              primary: false,
              keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
              padding: campusScrollPadding(context, const EdgeInsets.all(CampusGap.large)),
              children: [
                if (snapshot.hasError) CampusLoadError(message: '当前设置读取失败', onRetry: _refresh),
                if (query.isEmpty)
                  for (final group in groups)
                    Padding(
                      padding: const EdgeInsets.only(bottom: CampusGap.medium),
                      child: CampusSettingGroup(rows: [for (final section in group) entry(section)]),
                    )
                else if (summaries.isNotEmpty)
                  CampusSettingGroup(rows: [for (final section in summaries) entry(section)])
                else if (matches.isEmpty)
                  mangaActivityEmpty(
                    context, CampusIcons.search, '没有匹配的设置',
                    action: mangaAction('查看全部设置', CampusIcons.settings, _search.clear),
                  )
                else
                  CampusSettingGroup(rows: [for (final match in matches) entry(match.section, match)]),
              ],
            ),
          ),
        ),
      ],
    );
  }

  Widget _layout(BuildContext context, AsyncSnapshot<Map<_Section, String>> snapshot) {
    final loading = snapshot.connectionState != ConnectionState.done;
    if (loading && !snapshot.hasData) return const CampusLoading(label: '读取设置');
    // [人工决策-2026-12-31 22:31:35] D9 先按窗口宽度分栏，再分别限制目录和详情宽度。
    return LayoutBuilder(builder: (context, box) {
      final wide = box.maxWidth >= 840 && !_pushed;
      final list = CampusReloadGuard(
        loading: loading || _busy,
        child: ListenableBuilder(listenable: _search, builder: (context, _) => _list(snapshot, wide)),
      );
      return Center(
        child: ConstrainedBox(
          constraints: BoxConstraints(maxWidth: wide ? 940 : 620),
          // 写入中窗口变窄时保留原详情，直到它完成保存、回读并解除目录门禁。
          child: Row(
            children: [
              SizedBox(
                key: wide ? const ValueKey('manga-settings-master') : null,
                width: wide ? 320 : box.maxWidth.clamp(0, 620).toDouble(),
                child: list,
              ),
              if (wide || _busy)
                Offstage(
                  offstage: !wide,
                  child: SizedBox(
                    width: (box.maxWidth - 320).clamp(520, 620).toDouble(),
                    child: _detail(_selected, _target, embedded: true),
                  ),
                ),
            ],
          ),
        ),
      );
    });
  }

  @override
  Widget build(BuildContext context) => PopScope(
    canPop: !_busy,
    child: Scaffold(
      appBar: mangaAppBar(
        context, '设置',
        onBack: () {
          if (!_busy) Navigator.pop(context);
        },
        incognito: widget.service.confirmedIncognito,
      ),
      body: SafeArea(
        bottom: false,
        child: FutureBuilder(
          key: ObjectKey(widget.service),
          future: _summaries,
          builder: _layout,
        ),
      ),
    ),
  );
}

abstract class _SettingsPage extends StatefulWidget {
  const _SettingsPage({
    super.key,
    required this.runtime,
    required this.service,
    this.target,
    this.embedded = false,
    this.onSaved,
  });
  final MangaSettingTarget? target;
  final bool embedded;
  final VoidCallback? onSaved;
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
  Object? get initialItem => null;

  void _setWriting(bool writing) {
    if (widget.embedded) context.findAncestorStateOfType<_SettingsHub>()?._writing(writing);
  }

  String? _busy;
  bool get saving => _busy != null;

  @override
  void didUpdateWidget(W oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (identical(oldWidget.service, widget.service)) return;
    _initial = null;
    _current = null;
    _busy = null;
    _consumed = null;
    _timer?.cancel();
    _rows.clear();
    _fade.value = null;
  }

  bool Function() _guardSettings(MangaService service) {
    final restore = service.restoreRevision;
    final lock = service.lockRevision;
    return () => mounted && identical(widget.service, service) && service.mangaUnlocked &&
        mangaCanAct(context, service, restore, lockRevision: lock);
  }

  Future<V?> _choose<V>(Future<V?> Function() open) async {
    if (saving || !mounted) return null;
    final service = widget.service;
    final lock = service.lockRevision;
    final restore = service.restoreRevision;
    _setWriting(true);
    try {
      final result = await open();
      if (!mounted || !identical(widget.service, service) ||
          !mangaCanAct(context, service, restore, lockRevision: lock)) {
        return null;
      }
      return result;
    } finally {
      if (mounted && identical(widget.service, service)) _setWriting(false);
    }
  }

  // 先等写入，再取回工作区确认的设置。保留当前列表和滚动位置，失败时回读权威值。
  Future<void> run(Future<void> Function() task, {String? label, bool notify = true}) async {
    if (_busy != null || !mounted) return;
    final service = widget.service;
    bool sameService() => identical(service, widget.service);
    final lock = service.lockRevision;
    final restore = service.restoreRevision;
    bool current() => mounted && sameService() && mangaCanAct(context, service, restore, lockRevision: lock);
    setState(() => _busy = label ?? '');
    _setWriting(true);
    try {
      await task();
      if (notify && mounted && sameService()) service.refresh();
    } on MangaProtectionSaved catch (error, stack) {
      campusLog('[Manga] action=settingsCleanup errorType=${error.cause.runtimeType}\n$stack');
      if (mounted && current()) showCampusToast(context, '防截屏策略已保存，缓存或队列调整失败');
    } on MangaScheduleException catch (error, stack) {
      if (mounted && current()) {
        showMangaError(context, error.cause, stack, message: '设置已保存，排程更新失败');
      } else {
        campusLog('[Manga] action=settings_schedule errorType=${error.cause.runtimeType}\n$stack');
      }
    } catch (error, stack) {
      if (mounted && current()) {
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
        if (mounted && sameService()) {
          setState(() => _busy = null);
          _setWriting(false);
          widget.onSaved?.call();
        }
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
      CampusSettingGroup(rows: rows),
    ],
  );

  List<Widget> maintenanceRows(MangaMaintenanceGroup group, MangaMaintenancePreferences prefs, {MangaStorageMode? storageMode}) =>
      mangaMaintenanceRows(
        group: group,
        prefs: prefs,
        storageMode: storageMode,
        onEdit: saveMaintenance,
        busy: saving,
        anchor: anchor,
      );

  Widget toggle(_Setting item, IconData icon, bool value, ValueChanged<bool> change, {String? subtitle}) =>
      anchor(item, mangaSettingToggle(item.label, icon, value, change, subtitle: subtitle));

  Widget choice<V>(
    _Setting item, IconData icon, V value, Map<V, String> options, ValueChanged<V> change, {String? subtitle}
  ) => anchor(item, mangaSettingChoice<V>(item.label, icon, value, options, change, subtitle: subtitle));

  Widget action(
    _Setting item, IconData icon, Future<void> Function() task, {
    String? title, String? summary, String? subtitle, bool notify = true,
  }) => anchor(item, CampusSettingRow(
    title: title ?? item.label,
    icon: icon,
    status: summary,
    subtitle: subtitle,
    onTap: () => run(task, label: item.label, notify: notify),
    busy: _busy == item.label,
  ));

  Widget multi<V>(
    _Setting item,
    IconData icon,
    Map<V, String> options,
    Set<V> selected,
    ValueChanged<Set<V>> change, {
    String emptyLabel = '未选择',
  }) {
    final current = selected.where(options.containsKey).toSet();
    return anchor(item, CampusSettingRow(
      title: item.label,
      icon: icon,
      status: current.isEmpty ? emptyLabel : current.length == 1 ? options[current.first] : '已选 ${current.length} 项',
      onTap: () async {
        final choices = options.entries.toList(growable: false);
        final values = {...current};
        final result = await _choose<Set<V>>(() => showCampusSheet<Set<V>>(
          context: context,
          builder: (sheet) => StatefulBuilder(
            builder: (context, update) => MangaSheet(
              title: item.label,
              trailing: TextButton.icon(
                icon: const CampusIcon(CampusIcons.erase),
                label: const Text('清空'),
                onPressed: values.isEmpty ? null : () => update(values.clear),
              ),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Flexible(
                    child: ListView.builder(
                      shrinkWrap: true,
                      itemCount: choices.length,
                      itemBuilder: (_, index) {
                        final entry = choices[index];
                        final selected = values.contains(entry.key);
                        return MergeSemantics(
                          child: Semantics(
                            selected: selected,
                            child: CampusSettingRow(
                              title: entry.value,
                              trailing: selected ? const CampusIcon(CampusIcons.check) : const SizedBox(width: CampusGap.section),
                              onTap: () => update(() {
                                if (!values.remove(entry.key)) values.add(entry.key);
                              }),
                            ),
                          ),
                        );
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
        ));
        if (mounted && result != null && (current.length != result.length || !current.containsAll(result))) {
          change(result);
        }
      },
    ));
  }

  final _scroll = ScrollController();
  final _rows = <Object, GlobalKey>{};
  final _fade = ValueNotifier<Object?>(null);
  Timer? _timer;
  int? _consumed;

  @override
  void dispose() {
    _scroll.dispose();
    _timer?.cancel();
    _fade.dispose();
    super.dispose();
  }

  Widget anchor(Object item, Widget child) {
    final key = _rows[item];
    if (key == null) return child;
    return ValueListenableBuilder<Object?>(
      valueListenable: _fade,
      child: KeyedSubtree(key: key, child: child),
      builder: (context, selected, child) {
        final active = selected == item;
        final reduce = MediaQuery.disableAnimationsOf(context);
        final color = CampusPalette.of(context).selectedFill;
        return TweenAnimationBuilder<Color?>(
          duration: active || reduce ? Duration.zero : const Duration(milliseconds: 200),
          tween: ColorTween(end: active ? color : Colors.transparent),
          child: child,
          builder: (context, fill, child) => ColoredBox(
            key: active ? const ValueKey('manga-setting-highlight') : null,
            color: fill ?? Colors.transparent,
            child: child,
          ),
        );
      },
    );
  }

  void _locate() {
    final target = widget.target;
    final request = target?._request ?? 0;
    final item = target?._item ?? initialItem;
    if (item == null || _consumed == request || target?._consumed == true) return;
    _consumed = request;
    _timer?.cancel();

    // 只给目标和可能回退的上级挂锚点，阅读器的项在子组件中才会完成布局。
    final candidates = <Object>[];
    Object? candidate = item;
    while (candidate != null) {
      candidates.add(candidate);
      _rows.putIfAbsent(candidate, GlobalKey.new);
      candidate = switch (candidate) {
        _Item i => i.parent,
        _StorageItem i => i.parent,
        MangaReaderSetting i => i.parent,
        MangaMaintenanceSetting i => i.parent,
        _ => null,
      };
    }
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || _consumed != request || !_scroll.hasClients || widget.target != target) return;
      for (final candidate in candidates) {
        final row = _rows[candidate]?.currentContext;
        if (row == null) continue;
        target?._consumed = true;
        unawaited(Scrollable.ensureVisible(row, alignment: 1 / 3, duration: Duration.zero));
        _fade.value = candidate;
        _timer = Timer(const Duration(milliseconds: 1200), () => _fade.value = null);
        break;
      }
    });
  }

  @override
  Widget build(BuildContext context) => MangaToolPage<T>(
    title: title,
    maxWidth: 620,
    embedded: widget.embedded,
    saving: saving,
    future: _initial ??= readMangaData(load),
    retry: () => setState(() {
      _initial = null;
    }),
    content: (data) => MangaSettingMenuScope(
      choose: _choose,
      child: IgnorePointer(
        ignoring: _busy != null,
        child: LayoutBuilder(builder: (context, bounds) {
          _locate();
          return SingleChildScrollView(
            key: PageStorageKey(title),
            controller: _scroll,
            padding: campusScrollPadding(context, const EdgeInsets.symmetric(horizontal: CampusGap.large, vertical: CampusGap.small)),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                ...sections(_current ?? data),
                if (widget.target != null || initialItem != null) SizedBox(height: bounds.maxHeight * 2 / 3),
              ],
            ),
          );
        }),
      ),
    ),
  );
}
