import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:path/path.dart' as p;

import 'package:superxd/domain/campus_log.dart';
import 'package:superxd/domain/manga_chapter_recognition.dart';
import 'package:superxd/domain/manga_library_models.dart';
import 'package:superxd/domain/manga_ports.dart';
import 'package:superxd/theme/campus_glass_button.dart';
import 'package:superxd/theme/campus_glass_controls.dart';
import 'package:superxd/theme/campus_icons.dart';
import 'package:superxd/theme/campus_loading.dart';
import 'package:superxd/theme/campus_palette.dart';
import 'package:superxd/theme/campus_theme.dart';
import 'package:superxd/theme/campus_tokens.dart';
import 'package:superxd/theme/campus_transitions.dart';
import 'package:superxd/theme/campus_typesetting.dart';
import 'package:superxd/toolbox/manga/manga_chapter_download.dart' show mangaCanAct;
import 'package:superxd/toolbox/manga/manga_service.dart';
import 'package:superxd/toolbox/manga/manga_ui.dart';

MangaBackupGuard mangaBackupGuard(BuildContext context, MangaService Function() serviceOf) =>
    MangaBackupGuard._(context, serviceOf, serviceOf());

/// 普通确认严格绑定锁代次。只有系统选择器返回的文件允许在解锁后重新询问。
final class MangaBackupGuard {
  MangaBackupGuard._(this.context, this.serviceOf, this.service)
      : revision = service.restoreRevision, _lock = service.lockRevision;

  final BuildContext context;
  final MangaService Function() serviceOf;
  final MangaService service;
  final int revision;
  int _lock;

  bool get sameLibrary => context.mounted && identical(service, serviceOf()) && service.restoreRevision == revision;

  bool call({bool restored = false, BuildContext? sheet}) => context.mounted && identical(service, serviceOf()) &&
      mangaCanAct(sheet ?? context, service, restored ? revision + 1 : revision, lockRevision: _lock);

  Future<bool> acceptSelection({bool directory = false}) async {
    if (call()) return true;
    if (_lock != service.lockRevision && !service.lockedByBackground) return false;
    if (!sameLibrary || !context.mounted || !await waitMangaForeground(context, service)) return false;
    if (call()) return true;
    if (!sameLibrary || !service.lockedByBackground || !context.mounted ||
        !mangaCanAct(context, service, revision)) {
      return false;
    }
    final lock = service.lockRevision;
    final approved = await showCampusConfirm(
      context,
      title: directory ? '继续处理所选文件夹？' : '继续处理所选文件？',
      message: '选择期间漫画已锁定，请重新确认后继续。',
      action: '继续处理',
    );
    if (!approved || !sameLibrary || !context.mounted ||
        !mangaCanAct(context, service, revision, lockRevision: lock)) {
      return false;
    }
    _lock = lock;
    return true;
  }
}

Future<T?> withMangaSelection<T>(
  MangaService service,
  Future<T?> Function(List<MangaPickedFile>) read, {
  bool multiple = false,
  BuildContext? progressContext,
}) async {
  Future<List<MangaPickedFile>> pick() => service.filePicker.pickFiles(multiple: multiple);
  final files = await (progressContext == null
      ? pick()
      : showCampusWaiting(progressContext, label: '读取文件中', operation: pick));
  if (files.isEmpty) return null;
  final sessions = {for (final item in files) ?item.sessionDirectory?.path};
  try {
    return await read(files);
  } finally {
    for (final path in sessions) {
      await discardMangaPickSession(Directory(path));
    }
  }
}

enum MangaImportKind {
  archive('导入归档', CampusIcons.exportLogs, '归档文件', 'CBZ、ZIP、EPUB 等，多选会合为一本'),
  directory('导入文件夹', CampusIcons.folder, '文件夹', '可按子文件夹分成多本'),
  images('导入图片', CampusIcons.images, '图片', '多张图片合为一章');

  const MangaImportKind(this.label, this.icon, this.title, this.description);
  final String label;
  final IconData icon;
  final String title;
  final String description;

  String failure(Object error) => this == directory && error is UnsupportedError
      ? '此设备不支持选择文件夹，请改选归档或图片'
      : '导入失败，请检查文件和章节名';
}

class MangaImportOption extends StatelessWidget {
  const MangaImportOption(this.kind, {super.key, required this.onTap, this.busy = false});

  final MangaImportKind kind;
  final VoidCallback? onTap;
  final bool busy;

  @override
  Widget build(BuildContext context) {
    final palette = CampusPalette.of(context);
    final text = Theme.of(context).textTheme;
    return Semantics(
      button: true,
      enabled: onTap != null && !busy,
      child: InkWell(
        onTap: busy ? null : onTap,
        child: ConstrainedBox(
          constraints: const BoxConstraints(minHeight: 64),
          child: Row(
            children: [
              CampusIcon(kind.icon, size: 24, color: palette.primary),
              const SizedBox(width: CampusGap.medium),
              Expanded(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(busy ? '导入中' : kind.title, style: text.bodyLarge),
                    BalancedText(kind.description, style: text.bodyMedium),
                  ],
                ),
              ),
              const SizedBox(width: CampusGap.small),
              if (busy)
                const CampusLoader(size: 20)
              else
                CampusIcon(CampusIcons.next, size: 20, color: palette.onSurfaceVariant),
            ],
          ),
        ),
      ),
    );
  }
}

// [人工决策-2026-12-19 18:49:45] 书架空态直接选归档或图片，与更多里的导入共用文件选择、校验和临时副本回收。
Future<String?> importLocalManga(BuildContext context, MangaService service, {MangaService Function()? serviceOf}) async {
  final current = mangaBackupGuard(context, serviceOf ?? () => service);
  if (!current()) return null;
  final kind = await showCampusSheet<MangaImportKind>(
    context: context,
    builder: (sheet) => MangaSheet(
      title: '导入本地漫画',
      child: SingleChildScrollView(
        padding: const EdgeInsets.fromLTRB(CampusGap.large, 0, CampusGap.large, CampusGap.large),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          spacing: CampusGap.small,
          children: [
            for (final option in MangaImportKind.values)
              MangaImportOption(option, onTap: () => Navigator.pop(sheet, option)),
          ],
        ),
      ),
    ),
  );
  if (kind == null || !context.mounted || !current()) return null;
  try {
    return await importMangaFiles(context, service, kind, showProgress: true, guard: current);
  } catch (error, stack) {
    if (context.mounted && current()) {
      showMangaError(context, error, stack, message: kind.failure(error));
    } else {
      campusLog('[Manga] action=import errorType=${error.runtimeType}\n$stack');
    }
    return null;
  }
}

Future<String?> importMangaFiles(
  BuildContext context,
  MangaService service,
  MangaImportKind kind, {
  bool showProgress = false,
  MangaService Function()? serviceOf,
  MangaBackupGuard? guard,
}) async {
  final current = guard ?? mangaBackupGuard(context, serviceOf ?? () => service);
  if (!current()) return null;
  final workspace = service.workspace;

  Future<MangaImportResult?> confirm(List<MangaPickedFile> files, [MangaPickedDirectory? directory]) async {
    if (!await current.acceptSelection(directory: directory != null)) return null;
    final titles = await workspace.localMangaTitles();
    if (!context.mounted || !current()) return null;
    final fileNames = [for (final item in files) item.name];
    Future<MangaImportResult> run(String? name, String chapter) {
      if (directory != null) {
        return workspace.importDirectory(directory.directory, title: name);
      }
      final title = name!;
      if (kind == MangaImportKind.images) {
        return workspace.importImages([for (final item in files) item.file], title: title, chapterName: chapter);
      }
      if (files.length > 1) {
        return workspace.importArchives([for (final item in files) (file: item.file, fileName: item.name)], title: title);
      }
      final extension = p.extension(files.single.name);
      final supported = mangaArchiveExtensions.contains(extension.toLowerCase());
      return workspace.importArchive(
        files.single.file,
        title: title,
        fileName: supported && !mangaArchiveExtensions.contains(p.extension(chapter).toLowerCase())
            ? '$chapter$extension'
            : chapter,
      );
    }

    Future<MangaImportResult?> commit(BuildContext sheet, String? title, String chapter) async {
      if (!current(sheet: sheet)) {
        if (sheet.mounted && ModalRoute.isCurrentOf(sheet) == true) Navigator.pop(sheet);
        return null;
      }
      try {
        final result = await run(title, chapter);
        if (result.chapterCount > 0) service.refresh();
        return result;
      } catch (error, stack) {
        if (sheet.mounted && current(sheet: sheet)) {
          showMangaError(sheet, error, stack, message: kind.failure(error));
        } else {
          campusLog('[Manga] action=import errorType=${error.runtimeType}\n$stack');
        }
        return null;
      }
    }

    // 选择器只列一页收藏。预检和实际写入均使用目录键，自动分书按子目录逐一核对。
    Future<int?> check(BuildContext sheet, String? title) async {
      if (!current(sheet: sheet)) return null;
      try {
        final keys = title == null
            ? await workspace.existingLocalBookKeys(const [], autoDirectory: directory!.directory)
            : await workspace.existingLocalBookKeys([title]);
        return sheet.mounted && current(sheet: sheet) ? keys.length : null;
      } catch (error, stack) {
        campusLog('[Manga] action=checkImport errorType=${error.runtimeType}\n$stack');
        return null;
      }
    }

    // 即使上层路由被移除，也要等目录预检和写入结束才能归还选择器副本。
    Future<int?>? scanning;
    Future<int?> preflight(BuildContext sheet, String? title) {
      if (title != null) return check(sheet, title);
      return scanning ??= check(sheet, null).whenComplete(() {
        scanning = null;
      });
    }

    Future<MangaImportResult?>? pending;
    ModalRoute<Object?>? route;
    await showCampusSheet<void>(
      context: context,
      builder: (sheet) {
        route = ModalRoute.of(sheet);
        return _ImportSheet(
          kind: kind, fileNames: fileNames, directory: directory, titles: titles,
          preflight: (title) => preflight(sheet, title),
          onImport: (title, chapter) => pending = commit(sheet, title, chapter),
        );
      },
    );
    // 等确认面板彻底离场，底层列表显现后再交回选择器副本并显示完成提示。
    await route?.completed;
    await scanning;
    return pending;
  }

  final MangaImportResult? result;
  if (kind == MangaImportKind.directory) {
    final directory = await (showProgress
        ? showCampusWaiting(context, label: '读取文件夹中', operation: service.filePicker.pickDirectory)
        : service.filePicker.pickDirectory());
    if (directory == null) return null;
    try {
      result = await confirm(const [], directory);
    } finally {
      await discardMangaPickSession(directory.sessionDirectory);
    }
  } else {
    result = await withMangaSelection(service, confirm, multiple: true, progressContext: showProgress ? context : null);
  }
  if (result == null) return null;
  final skipped = result.skipped == 0 ? '' : '，跳过 ${result.skipped} 项';
  final imported = result.chapterCount > 0;
  final summary = imported ? '共 ${result.mangaCount} 本，${result.chapterCount} 章$skipped' : '未导入新章节$skipped';
  if (context.mounted && current()) {
    final success = showProgress ? '导入完成，$summary' : '导入完成$skipped';
    showCampusToast(context, imported ? success : summary);
  }
  return summary;
}

class _ImportSheet extends StatefulWidget {
  const _ImportSheet({
    required this.kind,
    required this.fileNames,
    required this.directory,
    required this.titles,
    required this.preflight,
    required this.onImport,
  });

  final MangaImportKind kind;
  final List<String> fileNames;
  final MangaPickedDirectory? directory;
  final List<String> titles;
  final Future<int?> Function(String? title) preflight;
  final Future<MangaImportResult?> Function(String? title, String chapter) onImport;

  @override
  State<_ImportSheet> createState() => _ImportSheetState();
}

class _ImportSheetState extends State<_ImportSheet> {
  final _form = GlobalKey<FormState>();
  final _title = TextEditingController();
  String? _chapter;
  bool _auto = false;
  bool _importing = false;
  Timer? _debounce;
  int _checkSeq = 0;
  bool _checking = false;
  int? _matches;

  String? get _target => _auto ? null : _title.text.trim();

  @override
  void initState() {
    super.initState();
    switch (widget.kind) {
      case MangaImportKind.archive:
        if (widget.fileNames.length == 1) {
          final names = splitMangaFileName(widget.fileNames.single);
          _title.text = names.title;
          _chapter = names.chapter;
        } else {
          _title.text = inferCommonMangaTitle(widget.fileNames);
        }
      case MangaImportKind.directory:
        _auto = true;
        _title.text = widget.directory!.name;
      case MangaImportKind.images:
        _chapter = '第1话';
    }
    _checkTitle();
  }

  @override
  void dispose() {
    _debounce?.cancel();
    _title.dispose();
    super.dispose();
  }

  // 手输、推断、选择已有书和自动分书共用同一代次。核对结束前键盘提交也不能跳过提示。
  void _checkTitle({bool typing = false}) {
    _debounce?.cancel();
    final seq = ++_checkSeq;
    final title = _target;
    _checking = title == null || _validate(title) == null;
    _matches = _checking ? null : 0;
    if (!_checking) return;

    Future<void> load() async {
      final count = await widget.preflight(title);
      if (!mounted || seq != _checkSeq) return;
      setState(() {
        _checking = false;
        _matches = count;
      });
    }

    if (typing) {
      _debounce = Timer(const Duration(milliseconds: 150), load);
    } else {
      unawaited(load());
    }
  }

  Future<void> _chooseTitle() async {
    FocusScope.of(context).unfocus();
    final title = await showCampusSheet<String>(
      context: context,
      builder: (sheet) => MangaSheet(
        title: '选择本地漫画',
        child: ListView.builder(
          shrinkWrap: true,
          padding: const EdgeInsets.fromLTRB(CampusGap.large, 0, CampusGap.large, CampusGap.large),
          itemCount: widget.titles.length,
          itemBuilder: (_, index) {
            final name = widget.titles[index];
            return ListTile(
              leading: const CampusIcon(CampusIcons.manga),
              title: Text(name),
              onTap: () => Navigator.pop(sheet, name),
            );
          },
        ),
      ),
    );
    if (!mounted || title == null) return;
    setState(() {
      _title.text = title;
      _auto = false;
      _checkTitle();
    });
  }

  String? _validate(String? value) {
    final name = value?.trim() ?? '';
    if (name.isEmpty) return '请填写名称';
    if (name.startsWith('.') || RegExp(r'[/\\\x00-\x1F]').hasMatch(name)) {
      return '请使用不含路径的名称';
    }
    return null;
  }

  Future<void> _save() async {
    if (_importing || _checking || _matches == null || ModalRoute.isCurrentOf(context) != true) return;
    final form = _form.currentState!;
    if (!form.validate()) return;
    form.save();
    FocusScope.of(context).unfocus();
    setState(() => _importing = true);
    final result = await widget.onImport(_target, _chapter ?? '');
    if (!mounted) return;
    if (result == null) {
      setState(() {
        _importing = false;
        _checkTitle();
      });
      return;
    }
    final route = ModalRoute.of(context)!;
    if (route.isCurrent) {
      Navigator.pop(context);
    } else if (route.isActive) {
      Navigator.of(context).removeRoute(route);
    }
  }

  @override
  Widget build(BuildContext context) => PopScope(
    canPop: !_importing,
    // 系统底部弹层下滑直接 pop，写入期间让手势留在面板内。
    child: GestureDetector(
      behavior: HitTestBehavior.opaque,
      excludeFromSemantics: true,
      onVerticalDragStart: _importing ? (_) {} : null,
      child: AbsorbPointer(absorbing: _importing, child: _panel()),
    ),
  );

  Widget _panel() {
    final count = widget.fileNames.length;
    final retry = !_checking && _matches == null;
    final label = switch (_matches) {
      null => _checking ? '核对书名中' : '重新核对',
      0 => '导入',
      _ => '追加导入',
    };
    final notice = switch (_matches) {
      null => _checking ? null : '无法核对本地书目',
      0 => null,
      1 => '将追加到已有的这本书',
      final n => '将追加到已有的 $n 本书',
    };
    final summary = switch (widget.kind) {
      MangaImportKind.archive when count == 1 => widget.fileNames.single,
      MangaImportKind.archive => '$count 个归档将合为一本',
      MangaImportKind.directory => '${widget.directory!.name}（${widget.directory!.fileCount} 个文件）',
      MangaImportKind.images => '按选择顺序将 $count 张图片导入同一章',
    };
    return MangaSheet(
      title: widget.kind.label,
      child: SingleChildScrollView(
        padding: const EdgeInsets.fromLTRB(CampusGap.large, 0, CampusGap.large, CampusGap.large),
        child: Form(
          key: _form,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text(summary, maxLines: 2, overflow: TextOverflow.ellipsis),
              if (widget.kind == MangaImportKind.archive && count > 1) ...[
                const SizedBox(height: CampusGap.tight),
                for (final name in widget.fileNames.take(3))
                  Text(name, style: Theme.of(context).textTheme.bodyMedium, maxLines: 1, overflow: TextOverflow.ellipsis),
                if (count > 3) Text('另有 ${count - 3} 个', style: Theme.of(context).textTheme.bodyMedium),
              ],
              SizedBox(height: campusFieldGap(context)),
              TextFormField(
                controller: _title,
                textInputAction: _chapter == null ? TextInputAction.done : TextInputAction.next,
                decoration: InputDecoration(
                  labelText: '漫画名',
                  suffixIcon: widget.titles.isEmpty
                      ? null
                      : IconButton(
                          tooltip: '选择本地漫画',
                          icon: const CampusIcon(CampusIcons.library),
                          onPressed: _chooseTitle,
                        ),
                ),
                validator: (value) => _auto ? null : _validate(value),
                onChanged: (_) => setState(() {
                  _auto = false;
                  _checkTitle(typing: true);
                }),
                onFieldSubmitted: _chapter == null ? (_) => _save() : null,
              ),
              if (notice != null)
                Padding(
                  padding: const EdgeInsets.only(top: CampusGap.small),
                  child: Semantics(
                    liveRegion: true,
                    child: BalancedText(notice, style: Theme.of(context).textTheme.bodyMedium),
                  ),
                ),
              if (widget.directory case final directory?)
                CampusSwitchTile(
                  contentPadding: EdgeInsets.zero,
                  title: const Text('自动识别多本漫画'),
                  subtitle: Text(_auto ? '多本漫画按子文件夹命名' : '所有章节导入同一本漫画'),
                  value: _auto,
                  onChanged: (value) => setState(() {
                    _auto = value;
                    if (value) _title.text = directory.name;
                    _checkTitle();
                  }),
                ),
              if (_chapter != null) ...[
                SizedBox(height: campusFieldGap(context)),
                TextFormField(
                  initialValue: _chapter,
                  textInputAction: TextInputAction.done,
                  decoration: const InputDecoration(labelText: '章节名'),
                  validator: _validate,
                  onSaved: (value) => _chapter = value!.trim(),
                  onFieldSubmitted: (_) => _save(),
                ),
              ],
              const SizedBox(height: CampusGap.large),
              FilledButton(
                style: campusProminent,
                onPressed: _importing || _checking ? null : retry ? () => setState(_checkTitle) : _save,
                child: CampusBusyContent(
                  busy: _importing,
                  icon: CampusIcon(retry ? CampusIcons.sync : CampusIcons.installFile),
                  label: label,
                  busyLabel: '正在导入...',
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
