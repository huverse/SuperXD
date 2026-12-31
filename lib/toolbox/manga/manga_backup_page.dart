import 'package:flutter/material.dart';

import 'package:superxd/domain/campus_clock.dart';
import 'package:superxd/domain/campus_log.dart';
import 'package:superxd/domain/campus_platform.dart';
import 'package:superxd/domain/manga_backup.dart';
import 'package:superxd/domain/manga_library_models.dart';
import 'package:superxd/domain/manga_storage_location.dart';
import 'package:superxd/theme/campus_glass_button.dart';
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
import 'package:superxd/toolbox/manga/manga_import.dart';
import 'package:superxd/toolbox/manga/manga_parts.dart';
import 'package:superxd/toolbox/manga/manga_service.dart';
import 'package:superxd/toolbox/manga/manga_setting_controls.dart';
import 'package:superxd/toolbox/manga/manga_ui.dart';
import 'package:superxd/toolbox/toolbox_runtime.dart';

// [人工决策-2026-12-31 22:18:21] D6 标准与私有备份共用三段预检，仍按原合并范围恢复。
Future<bool> showMangaBackupPreview(BuildContext context, MangaBackupPlan backup) async {
  final report = backup.report;
  final plan = backup.plan;
  // 仓库和偏好未经授权。仅预览经筛选的展示名，不显示地址、签名键或偏好值。
  final metadata = report.metadata;
  final labels = <String>[
    for (final store in metadata.backupExtensionStores.take(2)) MangaBackupReviewItem.safeLabel(store.name),
    for (final pref in metadata.preferencesForReview.take(2))
      MangaBackupReviewItem.safeLabel(pref.key, sensitive: pref.review == BackupReview.sensitive),
  ];
  return await showCampusSheet<bool>(
    context: context,
    builder: (sheet) {
      final text = Theme.of(sheet).textTheme;
      final warning = text.bodyMedium?.copyWith(color: CampusPalette.of(sheet).attentionText);
      return MangaSheet(
        title: '备份预检',
        initialMaxFraction: .88,
        child: SingleChildScrollView(
          padding: const EdgeInsets.fromLTRB(CampusGap.large, 0, CampusGap.large, CampusGap.large),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              const MangaDateHeader('将恢复'),
              BalancedText('${report.mangaCount} 本漫画，${report.chapterCount} 章', style: text.bodyLarge),
              BalancedText('按名称映射 ${plan.conversions} 个分类', style: text.bodyMedium),
              const MangaDateHeader('需要留意'),
              if (plan.missingSources > 0)
                BalancedText('涉及 ${plan.missingSources} 个图源，恢复后需重新接入', style: warning),
              BalancedText('追踪冲突 ${plan.conflicts} 条', style: plan.conflicts > 0 ? warning : text.bodyMedium),
              BalancedText('合并到本机书库，部分漫画的分类会更新。', style: text.bodyMedium),
              BalancedText('需要约 ${mangaByteSize(plan.estimatedBytes)} 临时空间', style: text.bodyMedium),
              const MangaDateHeader('不会生效'),
              BalancedText('待审仓库 ${report.pendingStoreCount} 个，待审偏好 ${report.pendingPreferenceCount} 项'),
              BalancedText('其中敏感偏好 ${report.sensitivePreferenceCount} 项', style: text.bodyMedium),
              if (labels.isNotEmpty) BalancedText('待审示例  ${labels.join('、')}', style: text.bodyMedium),
              const SizedBox(height: CampusGap.large),
              Wrap(
                alignment: WrapAlignment.end,
                spacing: CampusGap.small,
                runSpacing: CampusGap.small,
                children: [
                  OutlinedButton.icon(
                    onPressed: () => Navigator.pop(sheet, false),
                    icon: const CampusIcon(CampusIcons.close),
                    label: const Text('取消'),
                  ),
                  FilledButton.icon(
                    style: campusProminent,
                    onPressed: () => Navigator.pop(sheet, true),
                    icon: const CampusIcon(CampusIcons.restore),
                    label: const Text('确认恢复'),
                  ),
                ],
              ),
            ],
          ),
        ),
      );
    },
  ) == true;
}

String mangaRestoreSummary(MangaRestoreSummary result) => [
  '${result.mangaCount} 本漫画，${result.chapterCount} 章',
  '历史 ${result.historyCount} 条，追踪 ${result.trackingCount} 条',
  if (result.skippedHistory > 0) '缺少章节，跳过历史 ${result.skippedHistory} 条',
  '追踪冲突 ${result.conflicts} 条，待审 ${result.reviewCount} 项',
].join('\n');

// [人工决策-2026-12-19 18:49:45] 书架空态直接开始导入。
// [人工决策-2026-12-22 18:33:42] 「更多」与「数据与存储」均保留「导入与备份」入口。
class MangaBackupPage extends StatelessWidget {
  const MangaBackupPage({super.key, required this.service, required this.runtime});

  final MangaService service;
  final ToolboxRuntime runtime;

  @override
  Widget build(BuildContext context) => _Backup(key: ObjectKey(service), service: service, runtime: runtime);
}

class _Backup extends StatefulWidget {
  const _Backup({required super.key, required this.service, required this.runtime});

  final MangaService service;
  final ToolboxRuntime runtime;

  @override
  State<_Backup> createState() => _MangaBackupPageState();
}

enum _Action {
  archive.import(MangaImportKind.archive),
  directory.import(MangaImportKind.directory),
  images.import(MangaImportKind.images),
  backup('恢复备份', '预检中', CampusIcons.restore),
  export('导出备份', '导出中', CampusIcons.download),
  sidecar('恢复侧车', '预检中', CampusIcons.unlock),
  encrypt('导出侧车', '导出中', CampusIcons.lock),
  card('添加桌面漫画续读卡片', '打开中', CampusIcons.add);

  const _Action(String label, this.busyLabel, IconData icon) : _label = label, _icon = icon, kind = null;
  const _Action.import(this.kind) : _label = null, _icon = null, busyLabel = '导入中';
  final MangaImportKind? kind;
  final String? _label;
  final IconData? _icon;
  String get label => _label ?? kind!.label;
  IconData get icon => _icon ?? kind!.icon;
  final String busyLabel;
}

class _MangaBackupPageState extends State<_Backup> {
  _Action? _busy;
  bool _restoring = false;
  String? _localResult;
  String? _backupResult;
  String? _sidecarResult;
  MangaBackupMirrorResult? _mirror;

  late Future<String> _standardTime = _exportTime(sidecar: false);
  late Future<String> _sidecarTime = _exportTime(sidecar: true);

  Future<String> _exportTime({required bool sidecar}) async {
    try {
      final workspace = widget.service.workspace;
      final date = await (sidecar ? workspace.lastSidecarExport() : workspace.lastBackupExport());
      return date == null ? '未导出' : formatCampusRelative(date.toUtc().toIso8601String());
    } catch (error, stack) {
      campusLog('[Manga] action=export_time sidecar=$sidecar errorType=${error.runtimeType}\n$stack');
      return '读取失败';
    }
  }

  Future<void> _restore(MangaBackupGuard current) async {
    final service = widget.service;
    final workspace = service.workspace;
    final backup = await withMangaSelection<MangaBackupPlan>(service, (files) async {
      if (!await current.acceptSelection()) return null;
      return workspace.inspectBackup(files.single.file);
    });
    if (backup == null) return;
    final result = await service.restoreBackup(backup, () async {
      if (!mounted || !current()) return false;
      final confirm = await showMangaBackupPreview(context, backup);
      if (!confirm || !current()) return false;
      setState(() => _restoring = true);
      return true;
    });
    if (!mounted || result == null || !current(restored: true)) return;
    final summary = mangaRestoreSummary(result);
    setState(() {
      _backupResult = summary;
    });
    await showCampusNotice(context, summary, title: '恢复完成');
  }

  String _exportSummary(String system) {
    final mirror = switch (_mirror) {
      MangaBackupMirrorResult.written => '外部副本已保存到 autobackup/',
      MangaBackupMirrorResult.indexFailed => '外部副本已保存，备份清单登记异常',
      MangaBackupMirrorResult.rotationFailed => '外部副本已保存，旧副本轮换异常',
      MangaBackupMirrorResult.unknown => '外部副本写入结果未知，请核对 autobackup/',
      MangaBackupMirrorResult.unconfirmed => '可能留下额外的未加密副本，请核对 autobackup/',
      MangaBackupMirrorResult.unverified => '外部副本未通过复核，请检查 autobackup/',
      MangaBackupMirrorResult.notWritten => '未写入外部副本，请检查存储目录',
      MangaBackupMirrorResult.unbound || null => null,
    };
    return [system, ?mirror].join('\n');
  }

  Future<void> _export(MangaBackupGuard current) async {
    _mirror = null;
    var mayMirror = true;
    try {
      mayMirror = (await widget.service.storageLocation()).mode == MangaStorageMode.external;
    } catch (error, stack) {
      campusLog('[Manga] action=export_location errorType=${error.runtimeType}\n$stack');
    }
    if (!mounted || !current()) return;
    final options = await showCampusSheet<MangaExportOptions>(
      context: context,
      builder: (_) => _ExportSheet(mayMirror: mayMirror, onMirrorResult: (result) => _mirror = result),
    );
    if (options == null || !current()) return;
    setState(() => _backupResult = null);
    final uri = await widget.service.exportBackup(options);
    // 交付已完成，同一书库保留卡片回执。前台授权仅控制即时提示。
    if (!mounted || !current.sameLibrary) return;
    if (uri == null) {
      _backupResult = _exportSummary('系统未返回保存位置，请先核对导出目录');
      if (current()) showCampusToast(context, _backupResult!);
      return;
    }
    _backupResult = _exportSummary('已导出漫画备份');
    _standardTime = _exportTime(sidecar: false);
    final location = switch (campusOs) {
      CampusOs.ios => '已保存到「文件」的 SuperXD 目录',
      CampusOs.android => '已保存到 Download/SuperXD',
      CampusOs.ohos => '已保存到系统下载目录',
      CampusOs.other => '已保存 .tachibk 文件',
    };
    if (current()) showCampusToast(context, _exportSummary(location));
  }

  // [人工决策-2026-12-24 17:20:00] 解密前说明选择顺序，预检后统一确认，摘要不匹配在同一处警告。
  Future<void> _sidecar(MangaBackupGuard current, {required bool export}) async {
    final service = widget.service;
    final workspace = service.workspace;
    Future<String?> authorize() => showMangaSecretSheet(
      context,
      title: export ? '加密侧车' : '解密侧车',
      label: '独立口令',
      hint: export ? '接下来选择配套的 .tachibk，请妥善保管口令或恢复码。' : '先选已恢复的 .tachibk 核对摘要，再选 .sxdsidecar。',
      allowSyncKey: true,
      display: widget.runtime.displayOrientation,
    );
    final secretLock = service.lockRevision;
    var secret = await authorize();
    if (!current() || secret == null) return;
    Future<bool> acceptSidecar() async {
      if (!await current.acceptSelection()) return false;
      if (service.lockRevision != secretLock) secret = await authorize();
      return secret != null && current();
    }
    String? getPhrase() => secret!.isEmpty ? null : secret;
    if (export) {
      final delivered = await withMangaSelection<bool>(service, (files) async {
        if (!await acceptSidecar()) return null;
        final phrase = getPhrase();
        return await service.exportSidecar(files.single.file, passphrase: phrase, useSyncKey: phrase == null) != null;
      });
      if (delivered == null || !current.sameLibrary) return;
      if (delivered) _sidecarTime = _exportTime(sidecar: true);
      _sidecarResult = delivered ? '已导出加密侧车' : '系统未返回保存位置，请先核对导出目录';
    } else {
      final sha = await withMangaSelection<String>(service, (files) async {
        if (!await current.acceptSelection()) return null;
        final plan = await workspace.inspectBackup(files.single.file);
        try {
          return plan.plan.input.sha256;
        } finally {
          await workspace.discardBackup(plan);
        }
      });
      if (!current() || sha == null) return;
      final restored = await withMangaSelection<String>(service, (files) async {
        if (!await acceptSidecar()) return null;
        final phrase = getPhrase();
        final report = await workspace.inspectSidecar(
          files.single.file,
          passphrase: phrase,
          useSyncKey: phrase == null,
          expectedBackupSha256: sha,
        );
        if (!mounted || !current()) return null;
        final mismatch = !report.backupSha256Matches;
        final ok = await showCampusConfirm(
          context,
          title: mismatch ? '摘要不匹配' : '侧车预检',
          message: [
            if (mismatch) '此侧车与所选标准备份不配套，阅读位置可能不一致。',
            '${report.bookSettingCount} 本设置，${report.anchorCount} 处阅读位置，${report.readingDayCount} 天记录',
            '合并阅读统计，覆盖匹配的偏好与位置，不会开启后台开关。',
          ].join('\n'),
          action: mismatch ? '仍然恢复' : '确认恢复',
          destructive: mismatch,
        );
        if (!ok || !current()) return null;
        setState(() => _restoring = true);
        final result = await service.restorePreferences(() => workspace.restoreSidecar(
          files.single.file,
          passphrase: phrase,
          useSyncKey: phrase == null,
          expectedBackupSha256: sha,
          allowHashMismatch: mismatch,
        ));
        return result.scheduleFailed ? '已合并侧车数据，排程更新失败' : '已合并侧车数据';
      });
      if (restored == null || !current(restored: true)) return;
      _sidecarResult = restored;
    }
    if (mounted && current(restored: !export)) showCampusToast(context, _sidecarResult!);
  }

  Future<void> _cardManager(MangaBackupGuard current) async {
    final port = widget.runtime.mangaWidget;
    if (port == null) return;
    final snapshot = await widget.service.workspace.readingWidgetSnapshot();
    if (!current()) return;
    await port.publish(snapshot);
    if (!current()) return;
    final opened = await port.openFormManager();
    if (!opened && mounted && current()) showCampusToast(context, '请从系统卡片管理添加漫画续读');
  }

  Future<void> _run(_Action action) async {
    if (_busy != null) return;
    final current = mangaBackupGuard(context, () => widget.service);
    if (!current()) return;
    setState(() => _busy = action);
    try {
      switch (action) {
        case _Action.backup:
          await _restore(current);
        case _Action.export:
          await _export(current);
        case _Action.card:
          await _cardManager(current);
        case _Action.sidecar || _Action.encrypt:
          await _sidecar(current, export: action == _Action.encrypt);
        case _Action.archive || _Action.directory || _Action.images:
          final result = await importMangaFiles(context, widget.service, action.kind!, guard: current);
          if (result != null && current()) _localResult = result;
      }
    } catch (error, stack) {
      final message = switch (action) {
        _Action.backup => _restoring ? '恢复失败，请重新预检' : '预检失败，请检查备份文件',
        _Action.export => _mirror == null
            ? '生成备份失败，请检查可用空间'
            : _exportSummary('系统导出异常，请先核对导出目录'),
        _Action.card => '无法打开桌面卡片管理',
        _Action.sidecar || _Action.encrypt => '侧车操作失败，请检查备份、口令或同步密钥',
        _ => action.kind!.failure(error),
      };
      if (mounted && (current() || _restoring && current(restored: true))) {
        showMangaError(context, error, stack, message: message);
      } else {
        campusLog('[Manga] action=${action.name} errorType=${error.runtimeType}\n$stack');
        if (!current.sameLibrary || action != _Action.export && action != _Action.encrypt) return;
      }
      if (action == _Action.backup || action == _Action.export) {
        _backupResult = message;
      } else if (action == _Action.sidecar || action == _Action.encrypt) {
        _sidecarResult = message;
      } else if (action != _Action.card) {
        _localResult = message;
      }
    } finally {
      if (mounted) {
        setState(() {
          _busy = null;
          _restoring = false;
        });
      }
    }
  }

  Widget _action(_Action action) {
    final busy = _busy == action;
    final label = !busy ? action.label : _restoring ? '恢复中' : action.busyLabel;
    return FilledButton(
      onPressed: _busy == null ? () => _run(action) : null,
      style: FilledButton.styleFrom(
        padding: const EdgeInsets.symmetric(horizontal: CampusGap.small, vertical: CampusGap.small),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        spacing: CampusGap.tight,
        children: [
          if (busy) const CampusLoader(size: 20) else CampusIcon(action.icon, size: 20),
          Flexible(child: BalancedText(label, textAlign: TextAlign.center)),
        ],
      ),
    );
  }

  Widget _card(String title, Future<String> time, _Action export, _Action restore, String? result) => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      MangaDateHeader(title),
      CampusSurface(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          spacing: CampusGap.small,
          children: [
            FutureBuilder<String>(
              future: time,
              builder: (context, snapshot) => BalancedText(
                '上次导出  ${snapshot.data ?? '读取中'}',
                style: Theme.of(context).textTheme.bodyMedium,
              ),
            ),
            Row(
              spacing: CampusGap.small,
              children: [Expanded(child: _action(export)), Expanded(child: _action(restore))],
            ),
            if (result != null) BalancedText(result, style: Theme.of(context).textTheme.bodyMedium),
          ],
        ),
      ),
    ],
  );

  @override
  Widget build(BuildContext context) => PopScope(
    canPop: _busy == null,
    child: Scaffold(
      appBar: AppBar(
        title: const Text('导入与备份'),
        leading: IconButton(
          constraints: mangaIconTarget,
          tooltip: '返回',
          onPressed: _busy == null ? () => Navigator.pop(context) : null,
          icon: const CampusIcon(CampusIcons.back),
        ),
      ),
      body: CampusScrollFade(
        child: SafeArea(
          bottom: false,
          child: Center(
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 720),
              child: ListView(
                padding: campusScrollPadding(context, const EdgeInsets.symmetric(horizontal: CampusGap.large)),
                children: [
                  const MangaDateHeader('导入漫画'),
                  CampusSurface(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      spacing: CampusGap.small,
                      children: [
                        for (final action in [_Action.archive, _Action.directory, _Action.images])
                          MangaImportOption(
                            action.kind!,
                            onTap: _busy == null ? () => _run(action) : null,
                            busy: _busy == action,
                          ),
                        if (_localResult case final result?)
                          BalancedText(result, style: Theme.of(context).textTheme.bodyMedium),
                      ],
                    ),
                  ),
                  _card('标准备份 .tachibk', _standardTime, _Action.export, _Action.backup, _backupResult),
                  _card('加密侧车 .sxdsidecar', _sidecarTime, _Action.encrypt, _Action.sidecar, _sidecarResult),
                  ListenableBuilder(
                    listenable: widget.service,
                    builder: (_, _) => _ReviewCard(
                      key: ValueKey(widget.service.restoreRevision),
                      service: widget.service,
                      enabled: _busy == null,
                    ),
                  ),
                  if (campusIsOhos && widget.runtime.mangaWidget != null) ...[
                    const SizedBox(height: CampusGap.medium),
                    _action(_Action.card),
                  ],
                ],
              ),
            ),
          ),
        ),
      ),
    ),
  );
}

class _ExportSheet extends StatefulWidget {
  const _ExportSheet({required this.mayMirror, required this.onMirrorResult});

  final bool mayMirror;
  final ValueChanged<MangaBackupMirrorResult> onMirrorResult;

  @override
  State<_ExportSheet> createState() => _ExportSheetState();
}

class _ExportSheetState extends State<_ExportSheet> {
  bool _categories = true;
  bool _chapters = true;
  bool _history = true;
  bool _tracking = true;
  bool _notes = true;
  bool _all = false;

  void _save() => Navigator.pop(
    context,
    MangaExportOptions(
      categories: _categories,
      chapters: _chapters,
      history: _history,
      tracking: _tracking,
      notes: _notes,
      includeNonFavorites: _all,
      onMirrorResult: widget.onMirrorResult,
    ),
  );

  Widget _option(String title, IconData icon, bool value, ValueChanged<bool> update, {String? subtitle}) =>
      mangaSettingToggle(title, icon, value, (next) => setState(() => update(next)), subtitle: subtitle);

  @override
  Widget build(BuildContext context) => MangaSheet(
    title: '导出范围',
    child: SingleChildScrollView(
      padding: const EdgeInsets.fromLTRB(CampusGap.large, 0, CampusGap.large, CampusGap.large),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: [
          const BalancedText('备份未加密，请妥善保管。漫画图片、自定义封面和待审项目不会导出。'),
          if (widget.mayMirror) ...[
            const SizedBox(height: CampusGap.small),
            const BalancedText('先向已绑定的外部目录写入副本，与自动备份一起轮换。系统导出失败也不撤销。'),
          ],
          const SizedBox(height: CampusGap.small),
          CampusSettingGroup(rows: [
            _option('分类', CampusIcons.tags, _categories, (value) => _categories = value),
            _option('章节与进度', CampusIcons.course, _chapters, (value) => _chapters = value),
            _option('阅读历史', CampusIcons.history, _history, (value) => _history = value,
              subtitle: _history && !_chapters ? '恢复时会跳过缺少章节的历史。' : null),
            _option('追踪记录', CampusIcons.sync, _tracking, (value) => _tracking = value),
            _option('笔记', CampusIcons.handwriting, _notes, (value) => _notes = value),
            _option('包含未收藏的漫画', CampusIcons.library, _all, (value) => _all = value),
          ]),
          const SizedBox(height: CampusGap.small),
          FilledButton.icon(
            style: campusProminent,
            onPressed: _save,
            icon: const CampusIcon(CampusIcons.download),
            label: const Text('导出'),
          ),
        ],
      ),
    ),
  );
}

class _ReviewCard extends StatefulWidget {
  const _ReviewCard({super.key, required this.service, required this.enabled});

  final MangaService service;
  final bool enabled;

  @override
  State<_ReviewCard> createState() => _ReviewCardState();
}

typedef _ReviewPage = ({int offset, List<MangaBackupReviewItem> items});

class _ReviewCardState extends State<_ReviewCard> {
  static const _pageSize = 10;
  int _offset = 0;
  bool _saving = false;
  late Future<_ReviewPage> _rows = _read();

  Future<_ReviewPage> _read() async {
    try {
      final offset = _offset;
      final items = await widget.service.workspace.reviewItems(offset: offset, limit: _pageSize + 1);
      return (offset: offset, items: items);
    } catch (error, stack) {
      campusLog('[Manga] action=review errorType=${error.runtimeType}\n$stack');
      rethrow;
    }
  }

  void _page(int offset) {
    setState(() {
      _offset = offset;
      _rows = _read();
    });
  }

  Future<void> _clear(BuildContext anchor, {int? id, bool last = false}) async {
    if (!widget.enabled || _saving) return;
    final current = mangaBackupGuard(context, () => widget.service);
    if (!current()) return;
    final all = id == null;
    final action = all ? '清空待审项目' : '忽略此项';
    final chosen = await showCampusMenu<bool>(
      anchor,
      items: [CampusMenuItem(value: true, label: action, icon: CampusIcons.delete, destructive: true)],
    );
    if (chosen != true || !mounted || !current() || !widget.enabled) return;
    final confirm = await showCampusConfirm(
      context,
      title: '$action？',
      message: all ? '将删除所有待审项目，不会更改漫画和本机设置。' : '将删除此待审项目，不会应用任何设置。',
      action: all ? '清空' : '忽略',
      destructive: true,
    );
    if (!confirm || !mounted || !current() || !widget.enabled) return;
    setState(() => _saving = true);
    try {
      await widget.service.workspace.clearReviewItems(id: id);
      if (!mounted) return;
      _page(
        all
            ? 0
            : last && _offset > 0
            ? _offset - _pageSize
            : _offset,
      );
      if (current()) showCampusToast(context, all ? '已清空待审项目' : '已忽略');
    } catch (error, stack) {
      if (mounted && current()) {
        showMangaError(context, error, stack);
      } else {
        campusLog('[Manga] action=clearReview errorType=${error.runtimeType}\n$stack');
      }
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  Widget _more({int? id, bool last = false}) => Builder(
    builder: (anchor) => IconButton(
      constraints: mangaIconTarget,
      tooltip: id == null ? '待审项目管理' : '待审项目操作',
      onPressed: _saving || !widget.enabled ? null : () => _clear(anchor, id: id, last: last),
      icon: _saving && id == null ? const CampusLoader(size: 24) : const CampusIcon(CampusIcons.manage),
    ),
  );

  Widget _row(MangaBackupReviewItem item, bool last) {
    final kind = switch (item.kind) {
      MangaReviewKind.store => '扩展仓库',
      MangaReviewKind.preference => '应用偏好',
      MangaReviewKind.sourcePreference => '图源偏好',
    };
    return ListTile(
      key: ValueKey(item.id),
      contentPadding: EdgeInsets.zero,
      title: Text(item.label),
      subtitle: Text(item.sensitive ? '$kind（敏感）' : kind),
      trailing: _more(id: item.id, last: last),
    );
  }

  @override
  Widget build(BuildContext context) => FutureBuilder<_ReviewPage>(
    future: _rows,
    builder: (context, snapshot) {
      final items = snapshot.data?.items ?? const [];
      final offset = snapshot.data?.offset ?? _offset;
      final loaded = snapshot.connectionState == ConnectionState.done;
      if (!loaded && items.isEmpty) return const CampusLoading(label: '读取待审项目', inline: true);
      if (items.isEmpty && !snapshot.hasError) return const SizedBox.shrink();
      final card = CampusSurface(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            if (snapshot.hasError)
              OutlinedButton.icon(
                onPressed: () => _page(_offset),
                icon: const CampusIcon(CampusIcons.sync),
                label: const Text('重试'),
              )
            else ...[
              const BalancedText('仅供查看，不会信任仓库或应用偏好。'),
              for (final item in items.take(_pageSize)) _row(item, items.length == 1),
              if (offset > 0 || items.length > _pageSize)
                Wrap(
                  spacing: CampusGap.small,
                  runSpacing: CampusGap.small,
                  children: [
                    if (offset > 0)
                      OutlinedButton.icon(
                        onPressed: () => _page(offset - _pageSize),
                        icon: const CampusIcon(CampusIcons.previous),
                        label: const Text('上一页'),
                      ),
                    if (items.length > _pageSize)
                      OutlinedButton.icon(
                        onPressed: () => _page(offset + _pageSize),
                        icon: const CampusIcon(CampusIcons.next),
                        label: const Text('下一页'),
                      ),
                  ],
                ),
            ],
          ],
        ),
      );
      return CampusReloadGuard(
        loading: !loaded || _saving,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              children: [
                const Expanded(child: MangaDateHeader('待审项目')),
                if (items.isNotEmpty) Padding(padding: const EdgeInsets.only(top: CampusGap.large), child: _more()),
              ],
            ),
            card,
          ],
        ),
      );
    },
  );
}
