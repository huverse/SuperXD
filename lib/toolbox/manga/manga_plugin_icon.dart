import 'dart:async';

import 'package:flutter/material.dart';

import 'package:superxd/domain/campus_log.dart';
import 'package:superxd/domain/manga_models.dart';
import 'package:superxd/domain/manga_plugin_models.dart';
import 'package:superxd/domain/manga_workspace_port.dart';
import 'package:superxd/theme/campus_icons.dart';
import 'package:superxd/theme/campus_palette.dart';
import 'package:superxd/toolbox/manga/manga_brand_icons.dart';
import 'package:superxd/toolbox/manga/manga_ui.dart';

/// 只展示工作区核验过的文件。目录行离屏或切换扩展时取消旧请求。
class MangaPluginIcon extends StatefulWidget {
  const MangaPluginIcon({super.key, this.iconPath, this.size = 40})
      : workspace = null, repoId = null, plugin = null, active = false;

  const MangaPluginIcon.catalog({
    super.key,
    required MangaWorkspacePort this.workspace,
    required String this.repoId,
    required MangaCatalogPlugin this.plugin,
    this.active = true,
    this.size = 40,
  }) : iconPath = null;

  final String? iconPath;
  final double size;
  final MangaWorkspacePort? workspace;
  final String? repoId;
  final MangaCatalogPlugin? plugin;
  final bool active;

  @override
  State<MangaPluginIcon> createState() => _MangaPluginIconState();
}

class _MangaPluginIconState extends State<MangaPluginIcon> {
  Completer<void>? _cancel;
  String? _resolved;

  @override
  void initState() {
    super.initState();
    if (widget.active) unawaited(_load());
  }

  @override
  void didUpdateWidget(MangaPluginIcon oldWidget) {
    super.didUpdateWidget(oldWidget);
    // 目录刷新后，未完成的请求须用新条目授权。相同摘要已显示的图标无需闪回占位。
    final changed = widget.workspace != oldWidget.workspace || widget.repoId != oldWidget.repoId ||
        widget.plugin?.sha256 != oldWidget.plugin?.sha256 || widget.plugin?.iconUrl != oldWidget.plugin?.iconUrl ||
        widget.plugin?.iconSha256 != oldWidget.plugin?.iconSha256;
    if (changed) _resolved = null;
    if (changed || widget.active != oldWidget.active || _resolved == null && widget.plugin != oldWidget.plugin) {
      unawaited(_load());
    }
  }

  Future<void> _load() async {
    _cancel?.complete();
    _cancel = null;
    final plugin = widget.plugin;
    if (!widget.active || plugin == null || plugin.iconUrl == null) return;
    final cancel = _cancel = Completer<void>();
    String? path;
    try {
      path = await widget.workspace!.resolvePluginIcon(widget.repoId!, plugin, cancel: cancel.future);
    } catch (error, stack) {
      if (!cancel.isCompleted) campusLog('[Manga] action=resolvePluginIcon errorType=${error.runtimeType}\n$stack');
    }
    if (!mounted || cancel.isCompleted) return;
    _cancel = null;
    if (_resolved != path) setState(() => _resolved = path);
  }

  @override
  void dispose() {
    _cancel?.complete();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final legacy = widget.iconPath == null && widget.plugin?.iconUrl == null;
    return MangaIconFrame(
      size: widget.size,
      child: MangaCover(
        path: widget.iconPath ?? _resolved,
        fit: BoxFit.contain,
        fallback: Center(
          child: CampusIcon(
            legacy ? CampusIcons.puzzle : CampusIcons.image,
            size: widget.size * .6,
            color: CampusPalette.of(context).onSurfaceVariant,
          ),
        ),
      ),
    );
  }
}

Widget mangaSourceIcon(MangaSourceDescriptor source, {double size = 32}) => switch (source.kind) {
  MangaRuntimeKind.local => CampusIcon(CampusIcons.manga, size: size),
  MangaRuntimeKind.javascript => MangaPluginIcon(iconPath: source.iconPath, size: size),
  MangaRuntimeKind.https => source.remoteKind == null
      ? CampusIcon(CampusIcons.web, size: size)
      : MangaServerBrandIcon(source.remoteKind!, size: size),
};
