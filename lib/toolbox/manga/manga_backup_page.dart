import 'dart:io';

import 'package:file_selector/file_selector.dart';
import 'package:flutter/material.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

import 'package:superxd/domain/campus_log.dart';
import 'package:superxd/domain/campus_platform.dart';
import 'package:superxd/domain/manga_backup.dart';
import 'package:superxd/domain/manga_library_models.dart';
import 'package:superxd/domain/ohos_selector_copy.dart';
import 'package:superxd/theme/campus_glass_button.dart';
import 'package:superxd/theme/campus_glass_controls.dart';
import 'package:superxd/theme/campus_glass_menu.dart';
import 'package:superxd/theme/campus_icons.dart';
import 'package:superxd/theme/campus_loading.dart';
import 'package:superxd/theme/campus_palette.dart';
import 'package:superxd/theme/campus_surface.dart';
import 'package:superxd/theme/campus_theme.dart';
import 'package:superxd/theme/campus_tokens.dart';
import 'package:superxd/theme/campus_transitions.dart';
import 'package:superxd/theme/scroll_edge_fade.dart';
import 'package:superxd/toolbox/manga/manga_categories_page.dart';
import 'package:superxd/toolbox/manga/manga_service.dart';
import 'package:superxd/toolbox/manga/manga_ui.dart';
import 'package:superxd/toolbox/toolbox_runtime.dart';

// 支持系统不能识别的自定义后缀。文件内容由本地图源和备份编解码器核验。
// 图片走文件选择器，保留原尺寸、编码和文件名，避免经相册压缩长图。
Future<List<File>> _pick(bool multiple) async {
  // 某些平台的 XFile 还持有完整内容，选完仅保留文件引用。
  final selected = multiple ? await openFiles() : [?await openFile()];
  return [for (final item in selected) File(item.path)];
}

Future<T?> _withSelection<T>(Future<T?> Function(List<File>) read, {bool multiple = false}) async {
  final files = await _pick(multiple);
  if (files.isEmpty) return null;
  try {
    return await read(files);
  } finally {
    await _discardCopies(files);
  }
}

Future<void> _discardCopies(List<File> files) async {
  // iOS 选择器始终以 asCopy 返回副本。桌面平台拿到原文件，不能删除。
  if (campusOs == CampusOs.other) return;
  final Directory? cache;
  try {
    cache = campusIsIos ? null : await getTemporaryDirectory();
  } catch (error, stack) {
    campusLog('[Manga] action=selectorCache errorType=${error.runtimeType}\n$stack');
    return;
  }
  for (final file in files) {
    if (file.path.isEmpty) continue;
    try {
      if (campusIsOhos) {
        await discardOhosSelectorCopy(file.path, cache!);
        continue;
      }
      // Android 在缓存根下按 URI 新建一层目录。仅清理本次选中的普通文件及其空目录。
      if (campusIsAndroid && (file.parent.parent.path != cache!.path || await FileSystemEntity.isLink(file.parent.path))) continue;
      if (await FileSystemEntity.type(file.path, followLinks: false) != FileSystemEntityType.file) continue;
      await file.delete();
      if (campusIsAndroid && await file.parent.list(followLinks: false).isEmpty) {
        await file.parent.delete();
      }
    } catch (error, stack) {
      campusLog('[Manga] action=discardSelectorCopy errorType=${error.runtimeType}\n$stack');
    }
  }
}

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

enum MangaDiscovery {
  search('全局搜源', CampusIcons.search),
  extensions('扩展图源', CampusIcons.puzzle),
  updates('更新与日历', CampusIcons.today),
  trackers('追踪服务', CampusIcons.bookmark),
  stats('阅读统计热力图', CampusIcons.weekGrid),
  maintenance('后台维护与自动备份', CampusIcons.manageSchedule),
  sync('WebDAV 加密同步', CampusIcons.lock),
  shareList('分享公开书单', CampusIcons.share);

  const MangaDiscovery(this.label, this.icon);
  final String label;
  final IconData icon;
}

class MangaBackupPage extends StatefulWidget {
  const MangaBackupPage({
    super.key,
    required this.service,
    required this.runtime,
    required this.onSources,
    required this.onDownloads,
    required this.onDiscover,
    this.active = true,
  });

  final MangaService service;
  final ToolboxRuntime runtime;
  final VoidCallback onSources;
  final VoidCallback onDownloads;
  final ValueChanged<MangaDiscovery> onDiscover;
  final bool active;

  @override
  State<MangaBackupPage> createState() => _MangaBackupPageState();
}

enum _Action {
  archive('导入归档', '导入中', CampusIcons.exportLogs),
  images('导入图片', '导入中', CampusIcons.images),
  scan('扫描本地源', '扫描中', CampusIcons.sync),
  backup('选择备份', '预检中', CampusIcons.installFile),
  export('导出备份', '导出中', CampusIcons.download),
  sidecar('恢复侧车', '预检中', CampusIcons.unlock),
  encrypt('导出侧车', '导出中', CampusIcons.lock),
  card('添加桌面漫画续读卡片', '打开中', CampusIcons.add);

  const _Action(this.label, this.busyLabel, this.icon);
  final String label;
  final String busyLabel;
  final IconData icon;
}

class _MangaBackupPageState extends State<MangaBackupPage> {
  _Action? _busy;
  bool _restoring = false;
  String? _localResult;
  String? _backupResult;
  String? _sidecarResult;

  bool get _visible => mounted && widget.active && ModalRoute.isCurrentOf(context) != false;

  Future<MangaImportResult?> _import(bool images) => _withSelection((files) async {
    if (!_visible) return null;
    final fileName = p.basename(files.first.path);
    final names = await showCampusSheet<({String title, String chapter})>(
      context: context,
      builder: (_) => _ImportSheet(fileName: images ? null : fileName, count: files.length),
    );
    if (names == null || !_visible) return null;
    final workspace = widget.service.workspace;
    if (images) {
      return workspace.importImages(files, title: names.title, chapterName: names.chapter);
    }
    final extension = p.extension(fileName);
    final supported = mangaArchiveExtensions.contains(extension.toLowerCase());
    return workspace.importArchive(
      files.single,
      title: names.title,
      fileName: supported && !mangaArchiveExtensions.contains(p.extension(names.chapter).toLowerCase())
          ? '${names.chapter}$extension'
          : names.chapter,
    );
  }, multiple: images);

  Future<void> _local(_Action action) async {
    final service = widget.service;
    final result = action == _Action.scan ? await service.workspace.scanLocal() : await _import(action == _Action.images);
    if (result == null) return;
    service.refresh();
    if (!mounted) return;
    final skipped = result.skipped == 0 ? '' : '，跳过 ${result.skipped} 项';
    _localResult = '共 ${result.mangaCount} 本，${result.chapterCount} 章$skipped';
    if (_visible) showCampusToast(context, action == _Action.scan ? '扫描完成' : '导入完成');
  }

  Future<void> _restore() async {
    final service = widget.service;
    final workspace = service.workspace;
    final backup = await _withSelection<MangaBackupPlan>((files) async {
      if (!_visible) return null;
      return workspace.inspectBackup(files.single);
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

  Future<void> _export() async {
    final options = await showCampusSheet<MangaExportOptions>(context: context, builder: (_) => const _ExportSheet());
    if (options == null || !_visible) return;
    final uri = await widget.service.exportBackup(options);
    if (!mounted) return;
    _backupResult = uri == null ? '未导出漫画备份' : '已导出漫画备份';
    if (_visible && uri != null) {
      showCampusToast(context, switch (campusOs) {
        CampusOs.ios => '已保存到「文件」的 SuperXD 目录',
        CampusOs.android => '已保存到 Download/SuperXD',
        CampusOs.ohos => '已保存到系统下载目录',
        CampusOs.other => '已保存 .tachibk 文件',
      });
    }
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
      final result = await _withSelection<Uri>((files) async {
        if (!_visible) return null;
        return service.exportSidecar(files.single, passphrase: phrase, useSyncKey: phrase == null);
      });
      if (result == null || !mounted) return;
      _sidecarResult = '已导出加密侧车';
    } else {
      final sha = await _withSelection<String>((files) async {
        if (!_visible) return null;
        final plan = await workspace.inspectBackup(files.single);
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
      final restored = await _withSelection<bool>((files) async {
        if (!_visible) return false;
        final report = await workspace.inspectSidecar(
          files.single,
          passphrase: phrase,
          useSyncKey: phrase == null,
          expectedBackupSha256: sha,
        );
        if (!mounted || !_visible) return false;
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
        if (!ok || !_visible) return false;
        setState(() => _restoring = true);
        await workspace.restoreSidecar(
          files.single,
          passphrase: phrase,
          useSyncKey: phrase == null,
          expectedBackupSha256: sha,
          allowHashMismatch: mismatch,
        );
        service.refresh(restored: true);
        return true;
      });
      if (!mounted || restored != true) return;
      _sidecarResult = '已合并侧车数据';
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
        default:
          await _local(action);
      }
    } catch (error, stack) {
      final message = switch (action) {
        _Action.backup => _restoring ? '恢复失败，请重新预检' : '预检失败，请检查备份文件',
        _Action.export => '导出失败，请检查可用空间',
        _Action.card => '无法打开桌面卡片管理',
        _Action.sidecar || _Action.encrypt => '侧车操作失败，请检查备份、口令或同步密钥',
        _Action.scan => '扫描失败，请重新扫描本地源',
        _ => '导入失败，请检查文件和章节名',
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
        Text(title, style: Theme.of(context).textTheme.titleMedium),
        const SizedBox(height: CampusGap.small),
        Wrap(spacing: CampusGap.small, runSpacing: CampusGap.tight, children: buttons),
        if (result != null) ...[
          const SizedBox(height: CampusGap.small),
          Text(result, style: TextStyle(color: CampusPalette.of(context).onSurfaceVariant)),
        ],
      ],
    ),
  );

  Widget _entry(IconData icon, String title, VoidCallback onTap) => CampusSurface(
    onTap: _busy == null ? onTap : null,
    child: Row(
      children: [
        CampusIcon(icon),
        const SizedBox(width: CampusGap.medium),
        Expanded(child: Text(title, style: Theme.of(context).textTheme.titleMedium)),
        const CampusIcon(CampusIcons.next),
      ],
    ),
  );

  Widget _group(String title, List<MangaDiscovery> targets) => _card(title, null, [
    for (final target in targets)
      OutlinedButton.icon(
        onPressed: _busy == null ? () => widget.onDiscover(target) : null,
        icon: CampusIcon(target.icon),
        label: Text(target.label),
      ),
  ]);

  @override
  Widget build(BuildContext context) => CampusScrollFade(
    child: ListView(
      padding: campusScrollPadding(context, const EdgeInsets.all(CampusGap.large)),
      children: [
        _card('本地漫画', _localResult, [
          _action(_Action.archive),
          _action(_Action.images),
          _action(_Action.scan),
          OutlinedButton.icon(
            onPressed: _busy != null
                ? null
                : () =>
                      Navigator.of(context)
                          .push(CampusPageRoute<void>(builder: (_) => MangaCategoriesPage(service: widget.service))),
            icon: const CampusIcon(CampusIcons.tags),
            label: const Text('分类管理'),
          ),
        ]),
        const SizedBox(height: CampusGap.medium),
        _card('Mihon 备份 .tachibk', _backupResult, [_action(_Action.backup), _action(_Action.export)]),
        const SizedBox(height: CampusGap.medium),
        _entry(CampusIcons.web, '远端自托管图源', widget.onSources),
        const SizedBox(height: CampusGap.medium),
        _entry(CampusIcons.download, '离线下载管理', widget.onDownloads),
        const SizedBox(height: CampusGap.medium),
        _group('发现与更新', const [MangaDiscovery.search, MangaDiscovery.extensions, MangaDiscovery.updates]),
        const SizedBox(height: CampusGap.medium),
        ListenableBuilder(
          listenable: widget.service,
          builder: (_, _) =>
              _ReviewCard(key: ValueKey(widget.service.restoreRevision), service: widget.service, enabled: _busy == null),
        ),
        const SizedBox(height: CampusGap.medium),
        _group('阅读与维护', const [MangaDiscovery.trackers, MangaDiscovery.stats, MangaDiscovery.maintenance]),
        const SizedBox(height: CampusGap.medium),
        _group('同步与分享', const [MangaDiscovery.sync, MangaDiscovery.shareList]),
        const SizedBox(height: CampusGap.medium),
        _card('加密侧车 .sxdsidecar', _sidecarResult, [_action(_Action.encrypt), _action(_Action.sidecar)]),
        if (campusIsOhos && widget.runtime.mangaWidget != null) ...[
          const SizedBox(height: CampusGap.medium),
          _action(_Action.card),
        ],
      ],
    ),
  );
}

class _ImportSheet extends StatefulWidget {
  const _ImportSheet({required this.fileName, required this.count});

  final String? fileName;
  final int count;

  @override
  State<_ImportSheet> createState() => _ImportSheetState();
}

class _ImportSheetState extends State<_ImportSheet> {
  final _form = GlobalKey<FormState>();
  String _title = '';
  String _chapter = '';

  String? _validate(String? value) {
    final name = value?.trim() ?? '';
    if (name.isEmpty) return '请填写名称';
    if (name.startsWith('.') || RegExp(r'[/\\\x00-\x1F]').hasMatch(name)) {
      return '请使用不含路径的名称';
    }
    return null;
  }

  void _save() {
    final form = _form.currentState!;
    if (!form.validate()) return;
    form.save();
    Navigator.pop(context, (title: _title, chapter: _chapter));
  }

  @override
  Widget build(BuildContext context) {
    final archive = widget.fileName;
    final extension = p.extension(archive ?? '').toLowerCase();
    // 选择器可能丢失后缀。保留「第 1.5」的小数部分，归档类型由本地图源探测。
    final stem = switch (archive) {
      null => '',
      _ when extension == '.bin' || mangaArchiveExtensions.contains(extension) => p.basenameWithoutExtension(archive),
      _ => archive,
    };
    return MangaSheet(
      title: archive == null ? '导入图片' : '导入归档',
      child: SingleChildScrollView(
        padding: const EdgeInsets.fromLTRB(CampusGap.large, 0, CampusGap.large, CampusGap.large),
        child: Form(
          key: _form,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text(archive ?? '按选择顺序将 ${widget.count} 张图片导入同一章', maxLines: 2, overflow: TextOverflow.ellipsis),
              SizedBox(height: campusFieldGap(context)),
              TextFormField(
                initialValue: stem,
                textInputAction: TextInputAction.next,
                decoration: const InputDecoration(labelText: '漫画名'),
                validator: _validate,
                onSaved: (value) => _title = value!.trim(),
              ),
              SizedBox(height: campusFieldGap(context)),
              TextFormField(
                initialValue: archive == null ? '第1话' : stem,
                textInputAction: TextInputAction.done,
                decoration: const InputDecoration(labelText: '章节名'),
                validator: _validate,
                onSaved: (value) => _chapter = value!.trim(),
                onFieldSubmitted: (_) => _save(),
              ),
              const SizedBox(height: CampusGap.large),
              FilledButton.icon(
                style: campusProminent,
                onPressed: _save,
                icon: const CampusIcon(CampusIcons.installFile),
                label: const Text('导入'),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _ExportSheet extends StatefulWidget {
  const _ExportSheet();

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
          const Text('备份未加密，请妥善保管。漫画图片、自定义封面和待审项目不会导出。'),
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

class _ReviewCardState extends State<_ReviewCard> {
  static const _pageSize = 10;
  int _offset = 0;
  bool _saving = false;
  late Future<List<MangaBackupReviewItem>> _rows = _read();

  Future<List<MangaBackupReviewItem>> _read() async {
    try {
      return await widget.service.workspace.reviewItems(offset: _offset, limit: _pageSize + 1);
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
      icon: const CampusIcon(CampusIcons.manage),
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
      title: Text(item.label, maxLines: 2, overflow: TextOverflow.ellipsis),
      subtitle: Text(item.sensitive ? '$kind（敏感）' : kind),
      trailing: _more(id: item.id, last: last),
    );
  }

  @override
  Widget build(BuildContext context) => CampusSurface(
    child: FutureBuilder<List<MangaBackupReviewItem>>(
      future: _rows,
      builder: (context, snapshot) {
        final items = snapshot.data ?? const [];
        final loaded = snapshot.connectionState == ConnectionState.done;
        return Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Expanded(child: Text('待审项目', style: Theme.of(context).textTheme.titleMedium)),
                if (loaded && items.isNotEmpty) _more(),
              ],
            ),
            if (!loaded || _saving)
              const CampusLoading(label: '正在更新', inline: true)
            else if (snapshot.hasError)
              OutlinedButton.icon(
                onPressed: () => _page(_offset),
                icon: const CampusIcon(CampusIcons.sync),
                label: const Text('重试'),
              )
            else if (items.isEmpty)
              const Text('暂无待审项目')
            else ...[
              const Text('仅供查看，不会信任仓库或应用偏好。'),
              for (final item in items.take(_pageSize)) _row(item, items.length == 1),
              if (_offset > 0 || items.length > _pageSize)
                Wrap(
                  spacing: CampusGap.small,
                  runSpacing: CampusGap.small,
                  children: [
                    if (_offset > 0)
                      OutlinedButton.icon(
                        onPressed: () => _page(_offset - _pageSize),
                        icon: const CampusIcon(CampusIcons.previous),
                        label: const Text('上一页'),
                      ),
                    if (items.length > _pageSize)
                      OutlinedButton.icon(
                        onPressed: () => _page(_offset + _pageSize),
                        icon: const CampusIcon(CampusIcons.next),
                        label: const Text('下一页'),
                      ),
                  ],
                ),
            ],
          ],
        );
      },
    ),
  );
}
