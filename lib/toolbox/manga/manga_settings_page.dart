import 'dart:async';

import 'package:flutter/material.dart';

import 'package:superxd/domain/campus_log.dart';
import 'package:superxd/domain/manga_library_models.dart';
import 'package:superxd/domain/manga_maintenance_models.dart';
import 'package:superxd/domain/manga_plugin_models.dart';
import 'package:superxd/domain/manga_reader_models.dart';
import 'package:superxd/domain/manga_remote_models.dart';
import 'package:superxd/domain/manga_settings_models.dart';
import 'package:superxd/domain/manga_tracker_models.dart';
import 'package:superxd/domain/manga_workspace_port.dart';
import 'package:superxd/theme/campus_glass_controls.dart';
import 'package:superxd/theme/campus_glass_menu.dart';
import 'package:superxd/theme/campus_icons.dart';
import 'package:superxd/theme/campus_loading.dart';
import 'package:superxd/theme/campus_palette.dart';
import 'package:superxd/theme/campus_surface.dart';
import 'package:superxd/theme/campus_tokens.dart';
import 'package:superxd/theme/campus_transitions.dart';
import 'package:superxd/theme/campus_typesetting.dart';
import 'package:superxd/theme/scroll_edge_fade.dart';
import 'package:superxd/toolbox/manga/manga_backup_page.dart';
import 'package:superxd/toolbox/manga/manga_downloads_page.dart';
import 'package:superxd/toolbox/manga/manga_extensions_page.dart';
import 'package:superxd/toolbox/manga/manga_import.dart';
import 'package:superxd/toolbox/manga/manga_library_settings.dart';
import 'package:superxd/toolbox/manga/manga_maintenance_page.dart';
import 'package:superxd/toolbox/manga/manga_parts.dart';
import 'package:superxd/toolbox/manga/manga_pin_lock.dart';
import 'package:superxd/toolbox/manga/manga_service.dart';
import 'package:superxd/toolbox/manga/manga_trackers_page.dart';
import 'package:superxd/toolbox/manga/manga_ui.dart';
import 'package:superxd/toolbox/manga/reader/manga_reader_settings_sheet.dart';
import 'package:superxd/toolbox/toolbox_runtime.dart';

part 'package:superxd/toolbox/manga/manga_settings_sections.dart';
part 'package:superxd/toolbox/manga/manga_storage_settings.dart';

class MangaSettingsPage extends StatelessWidget {
  const MangaSettingsPage({super.key, required this.runtime, required this.service, required this.onClearData});

  final ToolboxRuntime runtime;
  final MangaService service;
  final Future<void> Function(BuildContext) onClearData;

  @override
  Widget build(BuildContext context) {
    Widget link(String label, IconData icon, Widget page) => MangaSettingRow(
      icon: icon,
      label: label,
      onTap: () => Navigator.push(context, CampusPageRoute<void>(builder: (_) => page)),
    );

    return Scaffold(
      appBar: mangaAppBar(context, '设置', onBack: () => Navigator.pop(context), incognito: false),
      body: CampusScrollFade(
        child: SafeArea(
          bottom: false,
          child: Center(
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 620),
              child: ListView(
                padding: campusScrollPadding(context, const EdgeInsets.all(CampusGap.large)),
                children: [
                  mangaSettingGroup(context, [
                    link('书架', CampusIcons.library, MangaLibrarySettingsPage(runtime: runtime, service: service)),
                    link('阅读器', CampusIcons.course, MangaReaderGlobalSettingsPage(runtime: runtime, service: service)),
                    link('下载', CampusIcons.download, MangaDownloadSettingsPage(runtime: runtime, service: service)),
                  ]),
                  const SizedBox(height: CampusGap.medium),
                  mangaSettingGroup(context, [
                    link('浏览与图源', CampusIcons.compass, MangaBrowseSettingsPage(runtime: runtime, service: service)),
                    link('追踪', CampusIcons.bookmark, MangaTrackerSettingsPage(runtime: runtime, service: service)),
                  ]),
                  const SizedBox(height: CampusGap.medium),
                  mangaSettingGroup(context, [
                    link('数据与存储', CampusIcons.folder, MangaStorageSettingsPage(runtime: runtime, service: service)),
                    link('安全与隐私', CampusIcons.privacy, MangaSecuritySettingsPage(runtime: runtime, service: service)),
                    link('高级', CampusIcons.filter, MangaAdvancedSettingsPage(
                      runtime: runtime, service: service, onClearData: onClearData,
                    )),
                  ]),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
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

  // 先等写入，再取回工作区确认的设置。保留当前列表和滚动位置，失败时回读权威值。
  Future<void> run(Future<void> Function() task, {String? label, bool notify = true}) async {
    if (_busy != null || !mounted) return;
    final service = widget.service;
    setState(() => _busy = label ?? '');
    try {
      await task();
      if (notify) service.refresh();
    } catch (error, stack) {
      if (mounted) {
        showMangaError(context, error, stack, message: mangaRemoteError(error, '操作未完成，请核对当前设置'));
      } else {
        campusLog('[Manga] action=settings errorType=${error.runtimeType}\n$stack');
      }
    } finally {
      if (mounted) {
        try {
          _current = await load();
        } catch (error, stack) {
          campusLog('[Manga] action=reloadSettings errorType=${error.runtimeType}\n$stack');
          _current = null;
          _initial = null;
        }
        if (mounted) setState(() => _busy = null);
      }
    }
  }

  Future<void> save(MangaModuleSettings value) => run(() => workspace.saveModuleSettings(value));

  Future<void> saveMaintenance(MangaMaintenancePreferences value, {String? consent}) => run(() async {
    if (consent != null) {
      final ok = await showCampusConfirm(context, title: '允许自动联网？', message: consent, action: '允许');
      if (!ok || !mounted) return;
    }
    await workspace.saveMaintenancePreferences(value);
  }, notify: false);

  Future<void> push(Widget page) => Navigator.push(context, CampusPageRoute<void>(builder: (_) => page));

  Widget group(String heading, List<Widget> rows) => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      if (heading.isNotEmpty) MangaDateHeader(heading),
      mangaSettingGroup(context, rows),
    ],
  );

  Widget toggle(String label, IconData icon, bool value, ValueChanged<bool> change) => CampusSwitchTile(
    title: BalancedText(label),
    leading: CampusIcon(icon, color: CampusPalette.of(context).primary),
    value: value,
    onChanged: change,
  );

  Widget choice<V>(String label, IconData icon, V value, Map<V, String> options, ValueChanged<V> change) =>
      _SettingChoiceRow<V>(label: label, icon: icon, value: value, options: options, onChanged: change);

  Widget action(String label, IconData icon, Future<void> Function() task, {String? summary, bool notify = true}) => MangaSettingRow(
    label: label,
    icon: icon,
    summary: summary,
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
