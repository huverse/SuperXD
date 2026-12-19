import 'dart:io';

import 'package:file_selector/file_selector.dart';
import 'package:flutter/material.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

import 'package:superxd/domain/campus_log.dart';
import 'package:superxd/domain/campus_platform.dart';
import 'package:superxd/domain/manga_library_models.dart';
import 'package:superxd/domain/ohos_selector_copy.dart';
import 'package:superxd/theme/campus_glass_button.dart';
import 'package:superxd/theme/campus_icons.dart';
import 'package:superxd/theme/campus_loading.dart';
import 'package:superxd/theme/campus_theme.dart';
import 'package:superxd/theme/campus_tokens.dart';
import 'package:superxd/theme/campus_transitions.dart';
import 'package:superxd/toolbox/manga/manga_service.dart';
import 'package:superxd/toolbox/manga/manga_ui.dart';

// 支持系统不能识别的自定义后缀。文件内容由本地图源和备份编解码器核验。
// 图片走文件选择器，保留原尺寸、编码和文件名，避免经相册压缩长图。
Future<List<File>> _pick(bool multiple) async {
  // 某些平台的 XFile 还持有完整内容，选完仅保留文件引用。
  final selected = multiple ? await openFiles() : [?await openFile()];
  return [for (final item in selected) File(item.path)];
}

Future<T?> withMangaSelection<T>(Future<T?> Function(List<File>) read, {bool multiple = false}) async {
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

enum MangaImportKind {
  archive('导入归档', CampusIcons.exportLogs),
  images('导入图片', CampusIcons.images);

  const MangaImportKind(this.label, this.icon);
  final String label;
  final IconData icon;
}

// [人工决策-2026-12-19 18:49:45] 书架空态直接选归档或图片，与更多里的导入共用文件选择、校验和临时副本回收。
Future<void> importLocalManga(BuildContext context, MangaService service) async {
  final kind = await showCampusSheet<MangaImportKind>(
    context: context,
    builder: (sheet) => MangaSheet(
      title: '导入本地漫画',
      child: SingleChildScrollView(
        padding: const EdgeInsets.fromLTRB(CampusGap.large, 0, CampusGap.large, CampusGap.large),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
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
  if (kind == null || !context.mounted || ModalRoute.isCurrentOf(context) != true) return;
  try {
    await importMangaFiles(context, service, kind, showProgress: true);
  } catch (error, stack) {
    if (context.mounted && ModalRoute.isCurrentOf(context) == true) {
      showMangaError(context, error, stack, message: '导入失败，请检查文件和章节名');
    } else {
      campusLog('[Manga] action=import errorType=${error.runtimeType}\n$stack');
    }
  }
}

Future<String?> importMangaFiles(
  BuildContext context,
  MangaService service,
  MangaImportKind kind, {
  bool showProgress = false,
}) async {
  final images = kind == MangaImportKind.images;
  final result = await withMangaSelection<MangaImportResult>((files) async {
    if (!context.mounted || ModalRoute.isCurrentOf(context) != true) return null;
    final fileName = p.basename(files.first.path);
    final names = await showCampusSheet<({String title, String chapter})>(
      context: context,
      builder: (_) => _ImportSheet(fileName: images ? null : fileName, count: files.length),
    );
    if (names == null || !context.mounted || ModalRoute.isCurrentOf(context) != true) return null;
    Future<MangaImportResult> run() {
      final workspace = service.workspace;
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
    }

    return showProgress ? showCampusWaiting(context, label: '导入中', operation: run) : run();
  }, multiple: images);
  if (result == null) return null;
  service.refresh();
  final skipped = result.skipped == 0 ? '' : '，跳过 ${result.skipped} 项';
  if (context.mounted && ModalRoute.isCurrentOf(context) == true) showCampusToast(context, '导入完成$skipped');
  return '共 ${result.mangaCount} 本，${result.chapterCount} 章$skipped';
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
