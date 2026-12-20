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
import 'package:superxd/theme/campus_theme.dart';
import 'package:superxd/theme/campus_tokens.dart';
import 'package:superxd/theme/campus_transitions.dart';
import 'package:superxd/toolbox/manga/manga_service.dart';
import 'package:superxd/toolbox/manga/manga_ui.dart';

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
  archive('导入归档', CampusIcons.exportLogs),
  directory('导入文件夹', CampusIcons.folder),
  images('导入图片', CampusIcons.images);

  const MangaImportKind(this.label, this.icon);
  final String label;
  final IconData icon;

  String failure(Object error) => this == directory && error is UnsupportedError
      ? '此设备不支持选择文件夹，请改选归档或图片'
      : '导入失败，请检查文件和章节名';
}

// [人工决策-2026-12-19 18:49:45] 书架空态直接选归档或图片，与更多里的导入共用文件选择、校验和临时副本回收。
Future<String?> importLocalManga(BuildContext context, MangaService service) async {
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
              FilledButton.icon(
                onPressed: () => Navigator.pop(sheet, option),
                icon: CampusIcon(option.icon),
                label: Text(option.label),
              ),
          ],
        ),
      ),
    ),
  );
  if (kind == null || !context.mounted || ModalRoute.isCurrentOf(context) != true) return null;
  try {
    return await importMangaFiles(context, service, kind, showProgress: true);
  } catch (error, stack) {
    if (context.mounted && ModalRoute.isCurrentOf(context) == true) {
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
}) async {
  final workspace = service.workspace;

  Future<MangaImportResult?> confirm(List<MangaPickedFile> files, [MangaPickedDirectory? directory]) async {
    if (!context.mounted || ModalRoute.isCurrentOf(context) != true) return null;
    final titles = await workspace.localMangaTitles();
    if (!context.mounted || ModalRoute.isCurrentOf(context) != true) return null;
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
      try {
        final result = await run(title, chapter);
        if (result.chapterCount > 0) service.refresh();
        return result;
      } catch (error, stack) {
        if (sheet.mounted && ModalRoute.isCurrentOf(sheet) == true) {
          showMangaError(sheet, error, stack, message: kind.failure(error));
        } else {
          campusLog('[Manga] action=import errorType=${error.runtimeType}\n$stack');
        }
        return null;
      }
    }

    // 即使上层路由被移除，也要等写入结束才能归还选择器副本。
    Future<MangaImportResult?>? pending;
    ModalRoute<Object?>? route;
    await showCampusSheet<void>(
      context: context,
      builder: (sheet) {
        route = ModalRoute.of(sheet);
        return _ImportSheet(
          kind: kind, fileNames: fileNames, directory: directory, titles: titles,
          onImport: (title, chapter) => pending = commit(sheet, title, chapter),
        );
      },
    );
    // 等确认面板彻底离场，底层列表显现后再交回选择器副本并显示完成提示。
    await route?.completed;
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
  if (context.mounted && ModalRoute.isCurrentOf(context) == true) {
    final success = showProgress ? '导入完成，$summary' : '导入完成$skipped';
    showCampusToast(context, imported ? success : summary);
  }
  return summary;
}

class _ImportSheet extends StatefulWidget {
  const _ImportSheet({required this.kind, required this.fileNames, required this.directory, required this.titles, required this.onImport});

  final MangaImportKind kind;
  final List<String> fileNames;
  final MangaPickedDirectory? directory;
  final List<String> titles;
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
  }

  @override
  void dispose() {
    _title.dispose();
    super.dispose();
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
    if (_importing || ModalRoute.isCurrentOf(context) != true) return;
    final form = _form.currentState!;
    if (!form.validate()) return;
    form.save();
    FocusScope.of(context).unfocus();
    setState(() => _importing = true);
    final result = await widget.onImport(_auto ? null : _title.text.trim(), _chapter ?? '');
    if (!mounted) return;
    if (result == null) {
      setState(() => _importing = false);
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
    final summary = switch (widget.kind) {
      MangaImportKind.archive when count == 1 => widget.fileNames.single,
      MangaImportKind.archive => '已选 $count 个归档，将按章节顺序导入',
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
                validator: _auto ? null : _validate,
                onChanged: (_) {
                  if (_auto) setState(() => _auto = false);
                },
                onFieldSubmitted: _chapter == null ? (_) => _save() : null,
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
                onPressed: _importing ? null : _save,
                child: CampusBusyContent(
                  busy: _importing,
                  icon: const CampusIcon(CampusIcons.installFile),
                  label: '导入',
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
