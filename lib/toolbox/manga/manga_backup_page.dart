import 'package:flutter/material.dart';

import 'package:superxd/domain/campus_log.dart';
import 'package:superxd/domain/campus_platform.dart';
import 'package:superxd/domain/manga_backup.dart';
import 'package:superxd/domain/manga_library_models.dart';
import 'package:superxd/domain/manga_storage_location.dart';
import 'package:superxd/theme/campus_glass_button.dart';
import 'package:superxd/theme/campus_glass_controls.dart';
import 'package:superxd/theme/campus_glass_menu.dart';
import 'package:superxd/theme/campus_icons.dart';
import 'package:superxd/theme/campus_loading.dart';
import 'package:superxd/theme/campus_surface.dart';
import 'package:superxd/theme/campus_tokens.dart';
import 'package:superxd/theme/campus_transitions.dart';
import 'package:superxd/theme/campus_typesetting.dart';
import 'package:superxd/theme/scroll_edge_fade.dart';
import 'package:superxd/toolbox/manga/manga_import.dart';
import 'package:superxd/toolbox/manga/manga_service.dart';
import 'package:superxd/toolbox/manga/manga_ui.dart';
import 'package:superxd/toolbox/toolbox_runtime.dart';

String mangaBackupPreview(MangaBackupPlan backup) {
  final report = backup.report;
  final plan = backup.plan;
  final size = (plan.estimatedBytes / (1 << 20)).ceil();
  // 仓库和偏好未经授权。仅预览经筛选的展示名，不显示地址、签名键或偏好值。
  final metadata = report.metadata;
  final labels = <String>[
    for (final store in metadata.backupExtensionStores.take(2)) MangaBackupReviewItem.safeLabel(store.name),
    for (final pref in metadata.preferencesForReview.take(2))
      MangaBackupReviewItem.safeLabel(pref.key, sensitive: pref.review == BackupReview.sensitive),
  ];
  return [
    '${report.mangaCount} 本漫画，${report.chapterCount} 章',
    '按名称映射 ${plan.conversions} 个分类',
    if (plan.missingSources > 0) '缺少 ${plan.missingSources} 个图源，仅保留记录',
    '追踪冲突 ${plan.conflicts} 条',
    '待审仓库 ${report.pendingStoreCount} 个，待审偏好 ${report.pendingPreferenceCount} 项',
    '其中敏感偏好 ${report.sensitivePreferenceCount} 项',
    if (labels.isNotEmpty) '待审示例  ${labels.join('、')}',
    '仓库与偏好将隔离，不会生效。',
    '预计影子库约 $size MiB。',
    '合并到本机书库，部分漫画的分类会更新。',
  ].join('\n');
}

String mangaRestoreSummary(MangaRestoreSummary result) => [
  '${result.mangaCount} 本漫画，${result.chapterCount} 章',
  '历史 ${result.historyCount} 条，追踪 ${result.trackingCount} 条',
  if (result.skippedHistory > 0) '缺少章节，跳过历史 ${result.skippedHistory} 条',
  '追踪冲突 ${result.conflicts} 条，待审 ${result.reviewCount} 项',
].join('\n');

// [人工决策-2026-12-19 18:49:45] 书架空态直接开始导入。
// [人工决策-2026-12-22 18:33:42] 「更多」与「数据与存储」均保留「导入与备份」入口。
class MangaBackupPage extends StatefulWidget {
  const MangaBackupPage({super.key, required this.service, required this.runtime});

  final MangaService service;
  final ToolboxRuntime runtime;

  @override
  State<MangaBackupPage> createState() => _MangaBackupPageState();
}

enum _Action {
  archive.import(MangaImportKind.archive),
  directory.import(MangaImportKind.directory),
  images.import(MangaImportKind.images),
  backup('选择备份', '预检中', CampusIcons.installFile),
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

class _MangaBackupPageState extends State<MangaBackupPage> {
  _Action? _busy;
  bool _restoring = false;
  String? _localResult;
  String? _backupResult;
  String? _sidecarResult;
  MangaBackupMirrorResult? _mirror;

  bool get _visible => mounted && ModalRoute.isCurrentOf(context) != false;

  Future<void> _restore() async {
    final service = widget.service;
    final workspace = service.workspace;
    final backup = await withMangaSelection<MangaBackupPlan>(service, (files) async {
      if (!_visible) return null;
      return workspace.inspectBackup(files.single.file);
    });
    if (backup == null) return;
    final result = await service.restoreBackup(backup, () async {
      if (!mounted || !_visible) return false;
      final confirm = await showCampusConfirm(context, title: '备份预检', message: mangaBackupPreview(backup), action: '确认恢复');
      if (!confirm || !_visible) return false;
      setState(() => _restoring = true);
      return true;
    });
    if (!mounted || result == null) return;
    final summary = mangaRestoreSummary(result);
    setState(() {
      _backupResult = summary;
    });
    if (_visible) await showCampusNotice(context, summary, title: '恢复完成');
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

  Future<void> _export() async {
    _mirror = null;
    var mayMirror = true;
    try {
      mayMirror = (await widget.service.storageLocation()).mode == MangaStorageMode.external;
    } catch (error, stack) {
      campusLog('[Manga] action=export_location errorType=${error.runtimeType}\n$stack');
    }
    if (!mounted || !_visible) return;
    final options = await showCampusSheet<MangaExportOptions>(
      context: context,
      builder: (_) => _ExportSheet(mayMirror: mayMirror, onMirrorResult: (result) => _mirror = result),
    );
    if (options == null || !_visible) return;
    setState(() => _backupResult = null);
    final uri = await widget.service.exportBackup(options);
    if (!mounted) return;
    if (uri == null) {
      _backupResult = _exportSummary('系统未返回保存位置，请先核对导出目录');
      if (_visible) showCampusToast(context, _backupResult!);
      return;
    }
    _backupResult = _exportSummary('已导出漫画备份');
    if (!_visible) return;
    final location = switch (campusOs) {
      CampusOs.ios => '已保存到「文件」的 SuperXD 目录',
      CampusOs.android => '已保存到 Download/SuperXD',
      CampusOs.ohos => '已保存到系统下载目录',
      CampusOs.other => '已保存 .tachibk 文件',
    };
    showCampusToast(context, _exportSummary(location));
  }

  Future<void> _sidecar({required bool export}) async {
    final service = widget.service;
    final workspace = service.workspace;
    final secret = await showMangaSecretSheet(
      context,
      title: export ? '加密侧车' : '解密侧车',
      label: '独立口令',
      allowSyncKey: true,
      display: widget.runtime.displayOrientation,
    );
    if (!_visible || secret == null) return;
    final phrase = secret.isEmpty ? null : secret;
    if (!mounted ||
        !await showCampusConfirm(
          context,
          title: '选择配套的 .tachibk',
          message: export ? '将当前增强数据与选中的标准备份关联，请妥善保管口令或恢复码。' : '请先恢复对应的标准备份。接下来选择它核对摘要，不会重复导入。',
          action: '选择标准备份',
        ) ||
        !_visible) {
      return;
    }
    if (export) {
      final result = await withMangaSelection<Uri>(service, (files) async {
        if (!_visible) return null;
        return service.exportSidecar(files.single.file, passphrase: phrase, useSyncKey: phrase == null);
      });
      if (result == null || !mounted) return;
      _sidecarResult = '已导出加密侧车';
    } else {
      final sha = await withMangaSelection<String>(service, (files) async {
        if (!_visible) return null;
        final plan = await workspace.inspectBackup(files.single.file);
        try {
          return plan.plan.input.sha256;
        } finally {
          await workspace.discardBackup(plan);
        }
      });
      if (!mounted || !_visible || sha == null) return;
      if (!await showCampusConfirm(context, title: '选择 .sxdsidecar', message: '即将解密并预检增强数据。', action: '选择侧车') || !_visible) {
        return;
      }
      final restored = await withMangaSelection<String>(service, (files) async {
        if (!_visible) return null;
        final report = await workspace.inspectSidecar(
          files.single.file,
          passphrase: phrase,
          useSyncKey: phrase == null,
          expectedBackupSha256: sha,
        );
        if (!mounted || !_visible) return null;
        final mismatch = !report.backupSha256Matches;
        final ok = await showCampusConfirm(
          context,
          title: mismatch ? '标准备份摘要不匹配' : '侧车预检',
          message: [
            if (mismatch) '此侧车与选中的备份不配套，阅读位置可能不一致。',
            '${report.bookSettingCount} 本设置，${report.anchorCount} 处阅读位置，${report.readingDayCount} 天记录',
            '合并阅读统计，覆盖匹配的偏好与位置，不会开启后台开关。',
          ].join('\n'),
          action: mismatch ? '仍然恢复' : '确认恢复',
          destructive: mismatch,
        );
        if (!ok || !_visible) return null;
        setState(() => _restoring = true);
        final result = await workspace.restoreSidecar(
          files.single.file,
          passphrase: phrase,
          useSyncKey: phrase == null,
          expectedBackupSha256: sha,
          allowHashMismatch: mismatch,
        );
        service.refresh(restored: true);
        return result.scheduleFailed ? '已合并侧车数据，排程更新失败' : '已合并侧车数据';
      });
      if (!mounted || restored == null) return;
      _sidecarResult = restored;
    }
    if (_visible) showCampusToast(context, _sidecarResult!);
  }

  Future<void> _cardManager() async {
    final port = widget.runtime.mangaWidget;
    if (port == null) return;
    await port.publish(await widget.service.workspace.readingWidgetSnapshot());
    if (!_visible) return;
    final opened = await port.openFormManager();
    if (!opened && mounted && _visible) showCampusToast(context, '请从系统卡片管理添加漫画续读');
  }

  Future<void> _run(_Action action) async {
    if (_busy != null) return;
    setState(() => _busy = action);
    try {
      switch (action) {
        case _Action.backup:
          await _restore();
        case _Action.export:
          await _export();
        case _Action.card:
          await _cardManager();
        case _Action.sidecar || _Action.encrypt:
          await _sidecar(export: action == _Action.encrypt);
        case _Action.archive || _Action.directory || _Action.images:
          final result = await importMangaFiles(context, widget.service, action.kind!);
          if (result != null) _localResult = result;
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
      if (mounted && _visible) {
        showMangaError(context, error, stack, message: message);
      } else {
        campusLog('[Manga] action=${action.name} errorType=${error.runtimeType}\n$stack');
      }
      if (!mounted) return;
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

  Widget _action(_Action action) => FilledButton(
    onPressed: _busy == null ? () => _run(action) : null,
    child: CampusBusyContent(
      busy: _busy == action,
      label: action.label,
      busyLabel: _restoring && _busy == action ? '恢复中' : action.busyLabel,
      icon: CampusIcon(action.icon),
    ),
  );

  Widget _card(String title, String? result, List<Widget> buttons) => CampusSurface(
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Semantics(header: true, child: Text(title, style: Theme.of(context).textTheme.titleMedium)),
        const SizedBox(height: CampusGap.medium),
        Wrap(spacing: CampusGap.small, runSpacing: CampusGap.small, children: buttons),
        if (result != null) ...[
          const SizedBox(height: CampusGap.small),
          Text(result, style: Theme.of(context).textTheme.bodyMedium),
        ],
      ],
    ),
  );

  @override
  Widget build(BuildContext context) => PopScope(
    canPop: _busy == null,
    child: Scaffold(
      appBar: AppBar(
        title: const Text('导入与备份'),
        leading: IconButton(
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
                padding: campusScrollPadding(context, const EdgeInsets.all(CampusGap.large)),
                children: [
                  _card('导入漫画', _localResult, [_action(_Action.archive), _action(_Action.directory), _action(_Action.images)]),
                  const SizedBox(height: CampusGap.medium),
                  _card('标准备份 .tachibk', _backupResult, [_action(_Action.backup), _action(_Action.export)]),
                  const SizedBox(height: CampusGap.medium),
                  _card('加密侧车 .sxdsidecar', _sidecarResult, [_action(_Action.encrypt), _action(_Action.sidecar)]),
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

  Widget _option(String title, bool value, ValueChanged<bool> update) => CampusSwitchTile(
    contentPadding: EdgeInsets.zero,
    title: Text(title),
    value: value,
    onChanged: (next) => setState(() => update(next)),
  );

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
          _option('分类', _categories, (value) => _categories = value),
          _option('章节与进度', _chapters, (value) => _chapters = value),
          _option('阅读历史', _history, (value) => _history = value),
          if (_history && !_chapters) const Text('恢复时会跳过缺少章节的历史。'),
          _option('追踪记录', _tracking, (value) => _tracking = value),
          _option('笔记', _notes, (value) => _notes = value),
          _option('包含未收藏的漫画', _all, (value) => _all = value),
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
    final all = id == null;
    final action = all ? '清空待审项目' : '忽略此项';
    final chosen = await showCampusMenu<bool>(
      anchor,
      items: [CampusMenuItem(value: true, label: action, icon: CampusIcons.delete, destructive: true)],
    );
    if (chosen != true || !mounted || !widget.enabled) return;
    final confirm = await showCampusConfirm(
      context,
      title: '$action？',
      message: all ? '将删除所有待审项目，不会更改漫画和本机设置。' : '将删除此待审项目，不会应用任何设置。',
      action: all ? '清空' : '忽略',
      destructive: true,
    );
    if (!confirm || !mounted || !widget.enabled) return;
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
      showCampusToast(context, all ? '已清空待审项目' : '已忽略');
    } catch (error, stack) {
      if (mounted) showMangaError(context, error, stack);
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  Widget _more({int? id, bool last = false}) => Builder(
    builder: (anchor) => IconButton(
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
        margin: const EdgeInsets.only(top: CampusGap.medium),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Expanded(child: Text('待审项目', style: Theme.of(context).textTheme.titleMedium)),
                if (items.isNotEmpty) _more(),
              ],
            ),
            if (snapshot.hasError)
              OutlinedButton.icon(
                onPressed: () => _page(_offset),
                icon: const CampusIcon(CampusIcons.sync),
                label: const Text('重试'),
              )
            else ...[
              const Text('仅供查看，不会信任仓库或应用偏好。'),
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
      return CampusReloadGuard(loading: !loaded || _saving, child: card);
    },
  );
}
