import 'package:flutter/material.dart';

import 'package:superxd/domain/campus_clock.dart';
import 'package:superxd/domain/campus_log.dart';
import 'package:superxd/domain/manga_maintenance_models.dart';
import 'package:superxd/domain/manga_storage_location.dart';
import 'package:superxd/domain/manga_workspace_port.dart';
import 'package:superxd/theme/campus_glass_menu.dart';
import 'package:superxd/theme/campus_icons.dart';
import 'package:superxd/theme/campus_loading.dart';
import 'package:superxd/theme/campus_palette.dart';
import 'package:superxd/theme/campus_setting_row.dart';
import 'package:superxd/theme/campus_surface.dart';
import 'package:superxd/theme/campus_tokens.dart';
import 'package:superxd/theme/campus_transitions.dart';
import 'package:superxd/theme/campus_typesetting.dart';
import 'package:superxd/theme/scroll_edge_fade.dart';
import 'package:superxd/toolbox/manga/manga_backup_page.dart';
import 'package:superxd/toolbox/manga/manga_import.dart' show MangaBackupGuard, mangaBackupGuard;
import 'package:superxd/toolbox/manga/manga_maintenance_controls.dart';
import 'package:superxd/toolbox/manga/manga_parts.dart';
import 'package:superxd/toolbox/manga/manga_service.dart';
import 'package:superxd/toolbox/manga/manga_setting_controls.dart';
import 'package:superxd/toolbox/manga/manga_sync_page.dart';
import 'package:superxd/toolbox/manga/manga_ui.dart';
import 'package:superxd/toolbox/toolbox_runtime.dart';

class MangaMaintenancePage extends StatelessWidget {
  const MangaMaintenancePage({super.key, required this.service, this.runtime});

  final MangaService service;
  final ToolboxRuntime? runtime;

  @override
  Widget build(BuildContext context) => _Maintenance(key: ObjectKey(service), service: service, runtime: runtime);
}

class _Maintenance extends StatefulWidget {
  const _Maintenance({required super.key, required this.service, required this.runtime});

  final MangaService service;
  final ToolboxRuntime? runtime;

  @override
  State<_Maintenance> createState() => _MaintenanceState();
}

enum _Action { save, run, backup, inspect, delete, acknowledge, sync }

typedef _Snapshot = ({
  MangaMaintenancePreferences prefs,
  List<MangaAutoBackupEntry>? backups,
  MangaStorageLocation? location,
});

class _MaintenanceState extends State<_Maintenance> {
  _Action? _busy;
  bool _cancelled = false;
  bool _restoring = false;
  String? _fileName;
  Future<_Snapshot>? _data;

  Future<_Snapshot> _read() => readMangaData(() async {
    final service = widget.service;
    final workspace = service.workspace;
    final prefs = await workspace.maintenancePreferences();
    MangaStorageLocation? location;
    try {
      location = await service.storageLocation();
    } catch (error, stack) {
      // 目录暂不可查时仍需告知可能的外部副本，同时允许撤回后台授权。
      campusLog('[Manga] action=backup_location errorType=${error.runtimeType}\n$stack');
    }
    List<MangaAutoBackupEntry>? backups;
    try {
      backups = await workspace.autoBackups();
    } catch (error, stack) {
      // 备份清单异常时仍允许撤回后台联网授权。
      campusLog('[Manga] action=backup_list errorType=${error.runtimeType}\n$stack');
    }
    return (prefs: prefs, backups: backups, location: location);
  });

  Future<void> _run(_Action action, Future<void> Function(MangaBackupGuard) task, {String? fileName}) async {
    if (_busy != null) return;
    final current = mangaBackupGuard(context, () => widget.service);
    if (!current()) return;
    setState(() {
      _fileName = fileName;
      _busy = action;
      _cancelled = false;
    });
    try {
      await task(current);
    } catch (error, stack) {
      final cause = error is MangaScheduleException ? error.cause : error;
      if (!mounted || !(current() || _restoring && current(restored: true))) {
        campusLog('[Manga] action=maintenance_${action.name} errorType=${cause.runtimeType}\n$stack');
      } else {
        final message = switch (action) {
          _ when error is MangaScheduleException => '设置已保存，排程更新失败',
          _Action.save => '保存设置失败，请核对当前设置',
          _Action.run => '维护中断，请核对结果',
          _Action.backup => '创建备份失败，请检查可用空间',
          _Action.inspect => '预检或恢复失败，请重新核对',
          _Action.delete => '删除失败，请核对备份列表',
          _Action.acknowledge => '提醒未解除，请重新核对外部目录',
          _Action.sync => '无法打开同步设置',
        };
        showMangaError(context, cause, stack, message: message);
      }
    } finally {
      if (mounted) {
        setState(() {
          _busy = null;
          _restoring = false;
          _fileName = null;
          _data = null;
        });
      }
    }
  }

  // [人工决策-2026-12-24 17:20:00] 与设置页一致，开关直接保存，恢复和删除另行确认。
  void _save(MangaMaintenanceEdit edit) => _run(
    _Action.save,
    (_) => widget.service.workspace.updateMaintenancePreferences(edit),
  );

  Future<void> _maintain(MangaBackupGuard current) async {
    final service = widget.service;
    final result = await service.workspace.runMaintenanceNow(keepGoing: () => mounted && !_cancelled);
    service.refresh();
    if (mounted && current()) {
      showCampusToast(
        context,
        _cancelled
            ? '已停止维护'
            : result.lastSummary.isEmpty
            ? '维护已结束'
            : result.lastSummary,
      );
    }
  }

  Future<void> _backup(MangaStorageMode? storage, MangaBackupGuard current) async {
    final entry = await widget.service.workspace.createAutoBackupNow();
    if (!mounted || !current()) return;
    final message = entry.mirrorRegistrationFailed
        ? entry.registrationSummary('私有备份已创建')
        : switch (storage) {
            MangaStorageMode.private => '私有备份已创建',
            MangaStorageMode.external => '私有备份已创建，请在 autobackup/ 核对外部副本',
            null => '私有备份已创建，暂无法核对外部目录',
          };
    showCampusToast(context, switch (entry.warning) {
      MangaBackupWarning.record => '$message，维护记录和排程未确认',
      MangaBackupWarning.schedule => '$message，排程更新失败',
      null => message,
    });
  }

  Future<void> _inspect(MangaAutoBackupEntry entry, MangaBackupGuard current) async {
    final service = widget.service;
    final plan = await service.workspace.inspectAutoBackup(entry.fileName);
    final result = await service.restoreBackup(plan, () async {
      if (!mounted || !current()) return false;
      final accepted = await showMangaBackupPreview(context, plan);
      _restoring = accepted && current();
      return _restoring;
    });
    if (mounted && result != null && current(restored: true)) {
      await showCampusNotice(context, mangaRestoreSummary(result), title: '恢复完成');
    }
  }

  Future<void> _delete(BuildContext anchor, MangaAutoBackupEntry entry) async {
    final current = mangaBackupGuard(context, () => widget.service);
    final delete = await showCampusMenu<bool>(
      anchor,
      items: const [CampusMenuItem(value: true, label: '删除备份', icon: CampusIcons.delete, destructive: true)],
    );
    if (delete != true || !mounted || !current()) return;
    final confirm = await showCampusConfirm(
      context,
      title: '删除私有备份？',
      message: '仅删除 ${_time(entry.createdAt)} 的私有备份，不影响外部副本。无法撤销。',
      action: '删除',
      destructive: true,
    );
    if (confirm != true || !mounted || !current()) return;
    await _run(_Action.delete, (_) async {
      await widget.service.workspace.deleteAutoBackup(entry.fileName);
      if (mounted && current()) showCampusToast(context, '私有备份已删除');
    }, fileName: entry.fileName);
  }

  String _time(DateTime instant) => formatCampusRelative(instant.toUtc().toIso8601String());

  Future<T?> _choose<T>(Future<T?> Function() open) async {
    final current = mangaBackupGuard(context, () => widget.service);
    if (_busy != null || !current()) return null;
    final result = await open();
    return current() ? result : null;
  }

  Widget _settings(MangaMaintenancePreferences prefs, MangaStorageMode? storage) {
    final runtime = widget.runtime;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        for (final group in MangaMaintenanceGroup.values) ...[
          MangaDateHeader(switch (group) {
            MangaMaintenanceGroup.update => '自动更新与下载',
            MangaMaintenanceGroup.tracking => '进度同步',
            MangaMaintenanceGroup.backup => '备份计划',
          }),
          CampusSettingGroup(rows: [
            ...mangaMaintenanceRows(
              group: group,
              prefs: prefs,
              storageMode: storage,
              onEdit: _save,
              busy: _busy != null,
            ),
            if (group == MangaMaintenanceGroup.tracking)
              CampusSettingRow(
                icon: CampusIcons.lock,
                title: 'WebDAV 自动同步',
                status: prefs.autoSyncEnabled ? '已开启' : '未开启',
                busy: _busy == _Action.sync,
                onTap: runtime == null || _busy != null ? null : () => _run(_Action.sync, (_) async {
                  await pushMangaPrivate<void>(
                    context,
                    runtime.displayOrientation,
                    MangaSyncPage(runtime: runtime, service: widget.service),
                  );
                }),
              ),
          ]),
        ],
        if (_busy == _Action.save) const CampusLoading(label: '保存中', inline: true),
      ],
    );
  }

  Widget _lastRun(String label, DateTime? time) {
    final secondary = Theme.of(context).textTheme.bodyMedium?.copyWith(color: CampusPalette.of(context).onSurfaceVariant);
    return MergeSemantics(
      child: SizedBox(
        width: double.infinity,
        child: Wrap(
          alignment: WrapAlignment.spaceBetween,
          crossAxisAlignment: WrapCrossAlignment.center,
          spacing: CampusGap.small,
          runSpacing: CampusGap.tight,
          children: [
            Text(label, style: secondary),
            BalancedText(time == null ? '未运行' : _time(time), style: Theme.of(context).textTheme.bodyMedium),
          ],
        ),
      ),
    );
  }

  Widget _status(MangaMaintenancePreferences p, MangaStorageMode? storage, String? warning) => CampusSurface(
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      spacing: CampusGap.small,
      children: [
        if (p.lastSummary.isNotEmpty) Text(p.lastSummary, style: Theme.of(context).textTheme.titleMedium),
        _lastRun('最近更新', p.lastUpdateAt),
        _lastRun('最近追踪', p.lastTrackAt),
        _lastRun('最近备份', p.lastBackupAt),
        _lastRun('最近同步', p.lastSyncedAt),
        if (storage != MangaStorageMode.private) ...[
          if (storage == null) const Text('无法核对存储位置，已绑定的外部目录仍可能收到副本。'),
          BalancedText(mangaBackupMirrorNotice, style: Theme.of(context).textTheme.bodyMedium),
        ],
        if (warning != null)
          const BalancedText('有未确认的外部副本，请核对 autobackup/。这些文件不会自动轮换。'),
        Wrap(
          spacing: CampusGap.small,
          runSpacing: CampusGap.tight,
          children: [
            if (warning != null && warning.isNotEmpty)
              OutlinedButton.icon(
                onPressed: _busy == null
                    ? () => _run(_Action.acknowledge, (_) => widget.service.workspace.acknowledgeBackupWarning(warning))
                    : null,
                icon: const CampusIcon(CampusIcons.check),
                label: const Text('已核对，解除提醒'),
              ),
            FilledButton(
              onPressed: _busy == null && p.enabled ? () => _run(_Action.run, _maintain) : null,
              child: CampusBusyContent(
                busy: _busy == _Action.run,
                label: '立即维护',
                busyLabel: _cancelled ? '停止中' : '维护中',
                icon: const CampusIcon(CampusIcons.sync),
              ),
            ),
            if (_busy == _Action.run)
              OutlinedButton.icon(
                onPressed: _cancelled
                    ? null
                    : () {
                        setState(() => _cancelled = true);
                        widget.service.workspace.cancelMaintenance();
                      },
                icon: const CampusIcon(CampusIcons.stop),
                label: const Text('停止维护'),
              ),
            OutlinedButton(
              onPressed: _busy == null ? () => _run(_Action.backup, (current) => _backup(storage, current)) : null,
              child: LayoutBuilder(builder: (context, box) {
                final private = storage == MangaStorageMode.private;
                final label = private ? '立即创建私有备份' : '立即创建备份';
                final compact = campusTextWidth(context, label) + 24 + CampusGap.small > box.maxWidth;
                return CampusBusyContent(
                  busy: _busy == _Action.backup,
                  label: compact ? (private ? '创建私有备份' : '创建备份') : label,
                  busyLabel: '备份中',
                  icon: const CampusIcon(CampusIcons.exportLogs),
                );
              }),
            ),
          ],
        ),
        if (!p.enabled)
          Text(
            '先开启任一自动任务',
            style: Theme.of(context).textTheme.bodyMedium?.copyWith(color: CampusPalette.of(context).onSurfaceVariant),
          ),
      ],
    ),
  );

  Widget _entry(MangaAutoBackupEntry entry) => CampusSettingRow(
    key: ValueKey(entry.fileName),
    icon: CampusIcons.restore,
    title: _time(entry.createdAt),
    subtitle: '${entry.mangaCount} 本，${entry.chapterCount} 章，${mangaByteSize(entry.bytes)}'
        '${entry.mirrorRegistrationFailed ? "\n外部副本待登记" : ""}',
    subtitleWarning: entry.mirrorRegistrationFailed,
    // 预检和完成弹层有自己的路由，用户选择期间暂停行内进度。
    busy: _fileName == entry.fileName && ModalRoute.isCurrentOf(context) == true,
    onTap: _busy == null
        ? () => _run(_Action.inspect, (current) => _inspect(entry, current), fileName: entry.fileName)
        : null,
    trailing: Builder(
      builder: (anchor) => IconButton(
        constraints: mangaIconTarget,
        tooltip: '备份操作',
        onPressed: _busy != null ? null : () => _delete(anchor, entry),
        icon: const CampusIcon(CampusIcons.manage),
      ),
    ),
  );

  String _title(BuildContext context) {
    const title = '后台维护与自动备份';
    final media = MediaQuery.of(context);
    final room = media.size.width - media.padding.horizontal - kToolbarHeight - CampusGap.large;
    return campusTextWidth(context, title, style: Theme.of(context).textTheme.titleLarge) <= room
        ? title
        : '维护与备份';
  }

  @override
  Widget build(BuildContext context) => MangaToolPage(
    title: _title(context),
    future: _data ??= _read(),
    saving: _busy != null,
    retry: () => setState(() {
      _data = null;
    }),
    content: (snapshot) => SingleChildScrollView(
      key: const PageStorageKey('manga-maintenance'),
      padding: campusScrollPadding(context, const EdgeInsets.all(CampusGap.large)),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          _status(snapshot.prefs, snapshot.location?.mode, snapshot.location?.backupWarningRevision),
          MangaSettingMenuScope(
            choose: _choose,
            child: _settings(snapshot.prefs, snapshot.location?.mode),
          ),
          const MangaDateHeader('私有备份'),
          if (snapshot.backups case final backups?)
            if (backups.isEmpty)
              Text('暂无私有备份', style: Theme.of(context).textTheme.bodyMedium)
            else
              CampusSettingGroup(rows: [for (final entry in backups) _entry(entry)])
          else
            const Text('备份清单读取失败，原有备份已保留'),
        ],
      ),
    ),
  );
}
