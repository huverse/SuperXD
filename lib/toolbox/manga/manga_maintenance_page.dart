import 'package:flutter/material.dart';

import 'package:superxd/domain/campus_clock.dart';
import 'package:superxd/domain/campus_log.dart';
import 'package:superxd/domain/manga_maintenance_models.dart';
import 'package:superxd/domain/manga_storage_location.dart';
import 'package:superxd/domain/manga_workspace_port.dart';
import 'package:superxd/theme/campus_glass_controls.dart';
import 'package:superxd/theme/campus_glass_menu.dart';
import 'package:superxd/theme/campus_icons.dart';
import 'package:superxd/theme/campus_loading.dart';
import 'package:superxd/theme/campus_palette.dart';
import 'package:superxd/theme/campus_surface.dart';
import 'package:superxd/theme/campus_theme.dart';
import 'package:superxd/theme/campus_tokens.dart';
import 'package:superxd/theme/campus_transitions.dart';
import 'package:superxd/theme/campus_typesetting.dart';
import 'package:superxd/theme/scroll_edge_fade.dart';
import 'package:superxd/toolbox/manga/manga_backup_page.dart';
import 'package:superxd/toolbox/manga/manga_service.dart';
import 'package:superxd/toolbox/manga/manga_ui.dart';

const mangaTrackingConsent = '向已授权的追踪服务同步绑定书目的编号和进度，不自动新增远端记录。';
const mangaBackupMirrorNotice = '外部目录的 autobackup/ 副本未加密，可能含阅读历史、追踪和笔记。';
final mangaBackupKeepOptions = Map<int, String>.unmodifiable({
  for (var count = 1; count <= 10; count++) count: '$count 份',
});

class MangaMaintenancePage extends StatefulWidget {
  const MangaMaintenancePage({super.key, required this.service});
  final MangaService service;

  @override
  State<MangaMaintenancePage> createState() => _MaintenanceState();
}

enum _Action { save, run, backup, inspect, delete, acknowledge }

typedef _Snapshot = ({
  MangaMaintenancePreferences prefs,
  List<MangaAutoBackupEntry>? backups,
  MangaStorageLocation? location,
});

class _MaintenanceState extends State<MangaMaintenancePage> {
  _Action? _busy;
  bool _cancelled = false;
  String? _fileName;
  Future<_Snapshot>? _data;

  Future<_Snapshot> _read() => readMangaData(() async {
    final workspace = widget.service.workspace;
    final prefs = await workspace.maintenancePreferences();
    MangaStorageLocation? location;
    try {
      location = await widget.service.storageLocation();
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

  Future<void> _run(_Action action, Future<void> Function() task, {String? fileName}) async {
    if (_busy != null) return;
    setState(() {
      _fileName = fileName;
      _busy = action;
      _cancelled = false;
    });
    try {
      await task();
    } on MangaScheduleException catch (error, stack) {
      if (mounted) {
        showMangaError(context, error.cause, stack, message: '设置已保存，排程更新失败');
      } else {
        campusLog('[Manga] action=maintenance_schedule errorType=${error.cause.runtimeType}\n$stack');
      }
    } catch (error, stack) {
      if (mounted) {
        showMangaError(
          context,
          error,
          stack,
          message: switch (action) {
            _Action.save => '保存设置失败，请核对当前设置',
            _Action.run => '维护中断，请核对结果',
            _Action.backup => '创建备份失败，请检查可用空间',
            _Action.inspect => '预检或恢复失败，请重新核对',
            _Action.delete => '删除失败，请核对备份列表',
            _Action.acknowledge => '提醒未解除，请重新核对外部目录',
          },
        );
      }
    } finally {
      if (mounted) {
        setState(() {
          _busy = null;
          _fileName = null;
          _data = null;
        });
      }
    }
  }

  void _save(MangaMaintenanceEdit edit, {String? consent}) => _run(_Action.save, () async {
    if (consent != null) {
      final ok = await showCampusConfirm(context, title: '允许自动联网？', message: consent, action: '允许');
      if (!mounted || !ok) return;
    }
    await widget.service.workspace.updateMaintenancePreferences(edit);
  });

  Future<void> _maintain() async {
    final result = await widget.service.workspace.runMaintenanceNow(keepGoing: () => mounted && !_cancelled);
    widget.service.refresh();
    if (mounted) {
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

  Future<void> _backup(MangaStorageMode? storage) async {
    final entry = await widget.service.workspace.createAutoBackupNow();
    if (!mounted) return;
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

  Future<void> _inspect(MangaAutoBackupEntry entry) async {
    final service = widget.service;
    final plan = await service.workspace.inspectAutoBackup(entry.fileName);
    final result = await service.restoreBackup(plan, () async {
      if (!mounted || ModalRoute.of(context)?.isCurrent != true) return false;
      return showCampusConfirm(context, title: '备份预检', message: mangaBackupPreview(plan), action: '确认恢复');
    });
    if (mounted && result != null) await showCampusNotice(context, mangaRestoreSummary(result), title: '恢复完成');
  }

  Future<void> _delete(BuildContext anchor, MangaAutoBackupEntry entry) async {
    final delete = await showCampusMenu<bool>(
      anchor,
      items: const [CampusMenuItem(value: true, label: '删除备份', icon: CampusIcons.delete, destructive: true)],
    );
    if (delete != true || !mounted) return;
    final confirm = await showCampusConfirm(
      context,
      title: '删除私有备份？',
      message: '仅删除 ${_time(entry.createdAt)} 的私有备份，不影响外部副本。无法撤销。',
      action: '删除',
      destructive: true,
    );
    if (confirm != true || !mounted) return;
    await _run(_Action.delete, () async {
      await widget.service.workspace.deleteAutoBackup(entry.fileName);
      if (mounted) showCampusToast(context, '私有备份已删除');
    }, fileName: entry.fileName);
  }

  String _time(DateTime instant) => formatCampusRelative(instant.toUtc().toIso8601String());

  Widget _toggle(String label, bool value, ValueChanged<bool> change) => CampusSwitchTile(
    contentPadding: const EdgeInsets.symmetric(horizontal: CampusGap.large),
    title: BalancedText(label),
    value: value,
    onChanged: change,
  );

  Widget _choice(String label, int value, Map<int, String> choices, ValueChanged<int> change) => Padding(
    padding: EdgeInsets.fromLTRB(CampusGap.large, campusFieldGap(context), CampusGap.large, CampusGap.small),
    child: CampusMenuField(
      label: label,
      value: value,
      items: [
        for (final entry in choices.entries) CampusMenuItem(value: entry.key, label: entry.value),
      ],
      onChanged: change,
    ),
  );

  Widget _settings(MangaMaintenancePreferences p, MangaStorageMode? storage) => CampusReloadGuard(
    loading: _busy != null,
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        CampusSurface(
          padding: EdgeInsets.zero,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              _toggle(
                '自动更新书架',
                p.autoUpdate,
                (v) => _save(
                  (latest) => latest.copyWith(autoUpdate: v, autoDownloadNewChapters: v && latest.autoDownloadNewChapters),
                  consent: v ? '按设定间隔向已授权图源查询书架作品的章节列表。' : null,
                ),
              ),
              if (p.autoUpdate) ...[
                _choice(
                  '更新间隔',
                  p.updateIntervalHours,
                  {for (final h in MangaMaintenancePreferences.updateIntervals) h: '$h 小时'},
                  (v) => _save((latest) => latest.copyWith(updateIntervalHours: v)),
                ),
                _toggle(
                  '新章自动加入下载',
                  p.autoDownloadNewChapters,
                  (v) => _save(
                    (latest) => latest.copyWith(autoDownloadNewChapters: v && latest.autoUpdate),
                    consent: v ? '从已授权图源下载新章，将使用网络流量和离线配额。' : null,
                  ),
                ),
              ],
              _toggle(
                '自动同步追踪进度',
                p.autoTrack,
                (v) => _save(
                  (latest) => latest.copyWith(autoTrack: v),
                  consent: v ? mangaTrackingConsent : null,
                ),
              ),
              _toggle('仅 Wi-Fi', p.wifiOnly, (v) => _save((latest) => latest.copyWith(wifiOnly: v))),
              if (p.wifiOnly)
                Padding(
                  padding: const EdgeInsets.fromLTRB(CampusGap.large, 0, CampusGap.large, CampusGap.large),
                  child: Text(
                    '仅在启动时检查 Wi-Fi，网络切换后可能使用移动数据。',
                    style: TextStyle(fontSize: CampusFontSize.secondary, color: CampusPalette.of(context).onSurfaceVariant),
                  ),
                ),
            ],
          ),
        ),
        const SizedBox(height: CampusGap.medium),
        CampusSurface(
          padding: EdgeInsets.zero,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              _toggle(
                switch (storage) {
                  MangaStorageMode.private => '自动私有备份',
                  MangaStorageMode.external => '自动备份并保存外部副本',
                  null => '自动备份',
                },
                p.autoBackup,
                (v) => _save((latest) => latest.copyWith(autoBackup: v)),
              ),
              if (storage != MangaStorageMode.private)
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: CampusGap.large),
                  child: BalancedText(mangaBackupMirrorNotice, style: Theme.of(context).textTheme.bodyMedium),
                ),
              if (p.autoBackup)
                _choice(
                  '备份间隔',
                  p.backupIntervalHours,
                  {for (final h in MangaMaintenancePreferences.backupIntervals) h: '$h 小时'},
                  (v) => _save((latest) => latest.copyWith(backupIntervalHours: v)),
                ),
              _choice(
                '保留最近备份',
                p.backupKeepCount,
                mangaBackupKeepOptions,
                (v) => _save((latest) => latest.copyWith(backupKeepCount: v)),
              ),
              const SizedBox(height: CampusGap.small),
            ],
          ),
        ),
        if (_busy == _Action.save) const CampusLoading(label: '保存中', inline: true),
      ],
    ),
  );

  Widget _status(MangaMaintenancePreferences p, MangaStorageMode? storage, String? warning) => CampusSurface(
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      spacing: CampusGap.small,
      children: [
        if (p.lastSummary.isNotEmpty) Text(p.lastSummary, style: Theme.of(context).textTheme.titleMedium),
        if (p.lastUpdateAt case final time?) Text('最近更新  ${_time(time)}'),
        if (p.lastTrackAt case final time?) Text('最近同步  ${_time(time)}'),
        if (p.lastBackupAt case final time?) Text('最近备份  ${_time(time)}'),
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
                    ? () => _run(_Action.acknowledge, () => widget.service.workspace.acknowledgeBackupWarning(warning))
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
              onPressed: _busy == null ? () => _run(_Action.backup, () => _backup(storage)) : null,
              child: CampusBusyContent(
                busy: _busy == _Action.backup,
                label: storage == MangaStorageMode.private ? '立即创建私有备份' : '立即创建备份',
                busyLabel: '备份中',
                icon: const CampusIcon(CampusIcons.exportLogs),
              ),
            ),
          ],
        ),
      ],
    ),
  );

  Widget _entry(MangaAutoBackupEntry entry) => CampusSurface(
    key: ValueKey(entry.fileName),
    margin: const EdgeInsets.only(top: CampusGap.small),
    padding: EdgeInsets.zero,
    child: ListTile(
      contentPadding: const EdgeInsets.symmetric(horizontal: CampusGap.medium),
      leading: _fileName == entry.fileName ? const CampusLoader(size: 24) : const CampusIcon(CampusIcons.restore),
      title: Text(_time(entry.createdAt)),
      subtitle: Text(
        '${entry.mangaCount} 本，${entry.chapterCount} 章，${(entry.bytes / 1024).ceil()} KiB'
        '${entry.mirrorRegistrationFailed ? "\n外部副本待登记" : ""}',
      ),
      onTap: _busy == null ? () => _run(_Action.inspect, () => _inspect(entry), fileName: entry.fileName) : null,
      trailing: Builder(
        builder: (anchor) => IconButton(
          tooltip: '备份操作',
          onPressed: _busy != null ? null : () => _delete(anchor, entry),
          icon: const CampusIcon(CampusIcons.manage),
        ),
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
    maxWidth: 620,
    future: _data ??= _read(),
    saving: _busy != null,
    retry: () => setState(() {
      _data = null;
    }),
    content: (snapshot) => ListView(
      key: const PageStorageKey('manga-maintenance'),
      padding: campusScrollPadding(context, const EdgeInsets.all(CampusGap.large)),
      children: [
        _status(snapshot.prefs, snapshot.location?.mode, snapshot.location?.backupWarningRevision),
        const SizedBox(height: CampusGap.medium),
        _settings(snapshot.prefs, snapshot.location?.mode),
        const SizedBox(height: CampusGap.medium),
        Text('私有备份', style: Theme.of(context).textTheme.titleMedium),
        if (snapshot.backups case final backups?) ...[
          if (backups.isEmpty)
            CampusSurface(
              margin: const EdgeInsets.only(top: CampusGap.small),
              child: Text('暂无私有备份', textAlign: TextAlign.center, style: Theme.of(context).textTheme.bodyMedium),
            ),
          for (final entry in backups) _entry(entry),
        ] else
          const Text('备份清单读取失败，原有备份已保留'),
      ],
    ),
  );
}
