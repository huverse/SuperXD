import 'package:flutter/material.dart';

import 'package:superxd/domain/manga_maintenance_models.dart';
import 'package:superxd/domain/manga_storage_location.dart';
import 'package:superxd/domain/manga_workspace_port.dart';
import 'package:superxd/theme/campus_icons.dart';
import 'package:superxd/theme/campus_tokens.dart';
import 'package:superxd/theme/campus_typesetting.dart';
import 'package:superxd/toolbox/manga/manga_setting_controls.dart';

const mangaBackupMirrorNotice = '外部目录的 autobackup/ 副本未加密，可能含阅读历史、追踪和笔记。';
final mangaBackupKeepOptions = Map<int, String>.unmodifiable({
  for (var count = 1; count <= 10; count++) count: '$count 份',
});

enum MangaMaintenanceGroup { update, tracking, backup }

enum MangaMaintenanceSetting {
  autoUpdate(MangaMaintenanceGroup.update, '自动更新书架'),
  updateInterval(MangaMaintenanceGroup.update, '更新间隔', autoUpdate),
  autoDownload(MangaMaintenanceGroup.update, '新章自动下载'),
  autoTrack(MangaMaintenanceGroup.tracking, '读完自动同步进度'),
  wifiOnly(MangaMaintenanceGroup.tracking, '仅 Wi-Fi 同步'),
  autoBackup(MangaMaintenanceGroup.backup, '自动私有备份'),
  backupInterval(MangaMaintenanceGroup.backup, '备份间隔'),
  backupKeep(MangaMaintenanceGroup.backup, '保留份数');

  const MangaMaintenanceSetting(this.group, this.label, [this.parent]);

  final MangaMaintenanceGroup group;
  final String label;
  final MangaMaintenanceSetting? parent;

  String labelFor(MangaStorageMode? mode) => this != autoBackup ? label : switch (mode) {
    MangaStorageMode.private => label,
    MangaStorageMode.external => '自动备份并保存外部副本',
    null => '自动备份',
  };
}

// [人工决策-2026-12-31 22:16:06] D10 设置与后台维护保留两处入口，共用维护开关、间隔和新章联动。
List<Widget> mangaMaintenanceRows({
  required MangaMaintenanceGroup group,
  required MangaMaintenancePreferences prefs,
  required MangaStorageMode? storageMode,
  required ValueChanged<MangaMaintenanceEdit> onEdit,
  required bool busy,
  Widget Function(MangaMaintenanceSetting item, Widget child)? anchor,
}) {
  Widget row(MangaMaintenanceSetting item) {
    final label = item.labelFor(storageMode);
    final m = prefs;
    Widget toggle(IconData icon, bool value, MangaMaintenanceEdit Function(bool) edit, {String? subtitle}) =>
        mangaSettingToggle(label, icon, value, busy ? null : (v) => onEdit(edit(v)), subtitle: subtitle);

    Widget choice(IconData icon, int value, Map<int, String> options, MangaMaintenanceEdit Function(int) edit) =>
        mangaSettingChoice<int>(label, icon, value, options, busy ? null : (v) => onEdit(edit(v)));

    final child = switch (item) {
      MangaMaintenanceSetting.autoUpdate => toggle(CampusIcons.sync, m.autoUpdate, (v) => (latest) =>
          latest.copyWith(autoUpdate: v, autoDownloadNewChapters: v && latest.autoDownloadNewChapters)),
      MangaMaintenanceSetting.updateInterval => choice(CampusIcons.schulte, m.updateIntervalHours, {
        for (final hours in MangaMaintenancePreferences.updateIntervals) hours: '$hours 小时',
      }, (v) => (latest) => latest.copyWith(updateIntervalHours: v)),
      MangaMaintenanceSetting.autoDownload => toggle(
        CampusIcons.download,
        m.autoDownloadNewChapters,
        (v) => (latest) {
          // 其他入口已关闭自动更新时，不用旧页面状态重新打开。
          final update = latest.autoUpdate || (v && !m.autoUpdate);
          return latest.copyWith(autoUpdate: update, autoDownloadNewChapters: v && update);
        },
        subtitle: m.autoUpdate ? null : '将同时开启自动更新书架',
      ),
      MangaMaintenanceSetting.autoTrack => toggle(CampusIcons.sync, m.autoTrack, (v) => (latest) =>
          latest.copyWith(autoTrack: v)),
      MangaMaintenanceSetting.wifiOnly => toggle(
        CampusIcons.web,
        m.wifiOnly,
        (v) => (latest) => latest.copyWith(wifiOnly: v),
        subtitle: m.wifiOnly
            ? '自动更新与同步仅在启动时检查，切换网络后可能用移动数据'
            : '也适用于书架更新与 WebDAV 自动同步',
      ),
      MangaMaintenanceSetting.autoBackup => Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          toggle(
            switch (storageMode) {
              MangaStorageMode.private => CampusIcons.lock,
              MangaStorageMode.external => CampusIcons.copy,
              null => CampusIcons.exportLogs,
            },
            m.autoBackup,
            (v) => (latest) => latest.copyWith(autoBackup: v),
          ),
          if (storageMode != MangaStorageMode.private)
            LayoutBuilder(builder: (context, bounds) {
              final style = Theme.of(context).textTheme.bodyMedium;
              final indent = bounds.maxWidth - 52 - CampusGap.large <
                  campusTextWidth(context, '阅读历史、追踪', style: style) ? CampusGap.large : 52.0;
              return Padding(
                padding: EdgeInsets.fromLTRB(indent, 0, CampusGap.large, CampusGap.medium),
                child: BalancedText(mangaBackupMirrorNotice, style: style),
              );
            }),
        ],
      ),
      MangaMaintenanceSetting.backupInterval => choice(CampusIcons.schulte, m.backupIntervalHours, {
        for (final hours in MangaMaintenancePreferences.backupIntervals) hours: '$hours 小时',
      }, (v) => (latest) => latest.copyWith(backupIntervalHours: v)),
      MangaMaintenanceSetting.backupKeep => choice(CampusIcons.copy, m.backupKeepCount,
          mangaBackupKeepOptions, (v) => (latest) => latest.copyWith(backupKeepCount: v)),
    };
    return anchor?.call(item, child) ?? child;
  }

  return [
    for (final item in MangaMaintenanceSetting.values)
      if (item.group == group && (item != MangaMaintenanceSetting.updateInterval || prefs.autoUpdate))
        row(item),
  ];
}
