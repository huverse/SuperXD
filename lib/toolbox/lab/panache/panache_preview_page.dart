import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:path_provider/path_provider.dart';

import 'package:superxd/domain/campus_log.dart';
import 'package:superxd/theme/campus_smart_reach.dart';
import 'package:superxd/theme/native_glass.dart';

import 'package:superxd/theme/campus_glass_button.dart';
import 'package:superxd/theme/campus_icons.dart';
import 'package:superxd/theme/campus_palette.dart';
import 'package:superxd/theme/campus_surface.dart';
import 'package:superxd/theme/campus_tokens.dart';
import 'package:superxd/theme/campus_transitions.dart';
import 'package:superxd/toolbox/lab/panache/panache_models.dart';

// 全屏手写页缩放预览页：双指放大查看字迹细节，支持翻页与直接触发 PNG/PDF/ZIP 导出。
class PanachePreviewPage extends StatefulWidget {
  const PanachePreviewPage({
    super.key,
    required this.pages,
    required this.initialIndex,
    required this.onExport,
  });

  final List<Uint8List> pages;
  final int initialIndex;
  final Future<void> Function(PanacheExportFormat format, int pageIndex) onExport;

  @override
  State<PanachePreviewPage> createState() => _PanachePreviewPageState();
}

class _PanachePreviewPageState extends State<PanachePreviewPage> {
  late int _index = widget.initialIndex.clamp(0, widget.pages.length - 1);
  PanacheExportFormat? _exportFormat;
  bool get _exporting => _exportFormat != null;

  File? _preview;
  int _generation = 0;

  @override
  void initState() {
    super.initState();
    if (campusOhos) unawaited(_preparePage());
  }

  @override
  void didUpdateWidget(PanachePreviewPage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.pages != widget.pages) {
      _index = _index.clamp(0, widget.pages.length - 1);
      if (campusOhos) unawaited(_preparePage());
    }
  }

  void _turn(int delta) {
    setState(() => _index += delta);
    if (campusOhos) unawaited(_preparePage());
  }

  // 导出暂存文件交付后即删。仅为正在看的那一页另建私有临时副本，旧写入不能覆盖新页。
  Future<void> _preparePage() async {
    final generation = ++_generation;
    final bytes = widget.pages[_index];
    final previous = _preview;
    _preview = null;
    if (previous != null) unawaited(_remove(previous.parent));
    const png = [137, 80, 78, 71, 13, 10, 26, 10];
    if (bytes.length <= png.length || bytes.length > panacheMaxResultBytes) return;
    for (var i = 0; i < png.length; i++) {
      if (bytes[i] != png[i]) return;
    }
    Directory? folder;
    try {
      final cache = await getTemporaryDirectory();
      if (!mounted || generation != _generation) return;
      folder = await cache.createTemp('panache_share_');
      final file = File('${folder.path}/preview.png');
      await file.writeAsBytes(bytes, flush: true);
      if (!mounted || generation != _generation) return;
      setState(() => _preview = file);
      folder = null;
    } catch (error, stack) {
      campusLog('[Panache] action=preview_share errorType=${error.runtimeType}\n$stack');
    } finally {
      if (folder != null) await _remove(folder);
    }
  }

  Future<void> _remove(Directory folder) async {
    try {
      await folder.delete(recursive: true);
    } on FileSystemException catch (error, stack) {
      campusLog('[Panache] action=preview_cleanup errorType=${error.runtimeType}\n$stack');
    }
  }

  @override
  void dispose() {
    if (_preview case final file?) unawaited(_remove(file.parent));
    super.dispose();
  }

  Future<void> _triggerExport(PanacheExportFormat format) async {
    if (_exporting) return;
    setState(() => _exportFormat = format);
    try {
      await widget.onExport(format, _index);
    } finally {
      if (mounted) setState(() => _exportFormat = null);
    }
  }

  @override
  Widget build(BuildContext context) {
    final file = _preview;
    return CampusKnockShareScope(
      enabled: file != null,
      payloadKey: file?.path,
      onActivate: () => CampusOhosShare.setKnockFile(title: '手写文档', path: file!.path, mimeType: 'image/png'),
      child: _content(context),
    );
  }

  Widget _content(BuildContext context) {
    final palette = CampusPalette.of(context);
    final total = widget.pages.length;
    return Scaffold(
      appBar: AppBar(
        title: Text(total > 1 ? '第 ${_index + 1} / $total 页' : '手写预览'),
        leading: IconButton(
          tooltip: '返回',
          onPressed: () => Navigator.pop(context),
          icon: const CampusIcon(CampusIcons.back),
        ),
        actions: [
          Padding(
            padding: const EdgeInsets.only(right: CampusGap.small),
            child: CampusGlassCircleButton(
              label: '保存当前页图片',
              busy: _exportFormat == PanacheExportFormat.png,
              size: 44,
              onPressed: _exporting ? null : () => _triggerExport(PanacheExportFormat.png),
              icon: const CampusIcon(CampusIcons.download),
            ),
          ),
        ],
      ),
      body: SafeArea(
        top: true,
        bottom: true,
        child: Column(
          children: [
            Expanded(
              child: Padding(
                padding: const EdgeInsets.all(CampusGap.medium),
                child: CampusSurface(
                  padding: EdgeInsets.zero,
                  clipBehavior: Clip.antiAlias,
                  child: InteractiveViewer(
                    minScale: 0.8,
                    maxScale: 4.5,
                    child: Center(
                      child: Image.memory(
                        widget.pages[_index],
                        fit: BoxFit.contain,
                        gaplessPlayback: true,
                      ),
                    ),
                  ),
                ),
              ),
            ),
            CampusToastAnchor(
              child: Padding(
                padding: const EdgeInsets.fromLTRB(CampusGap.large, 0, CampusGap.large, CampusGap.medium),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    if (total > 1) ...[
                      Row(
                        mainAxisAlignment: MainAxisAlignment.center,
                        children: [
                          OutlinedButton.icon(
                            onPressed: _index > 0 ? () => _turn(-1) : null,
                            icon: const CampusIcon(CampusIcons.previous),
                            label: const Text('上一页'),
                          ),
                          const SizedBox(width: CampusGap.medium),
                          Text(
                            '${_index + 1} / $total',
                            style: TextStyle(
                              fontSize: CampusFontSize.secondary,
                              color: palette.onSurfaceVariant,
                            ),
                          ),
                          const SizedBox(width: CampusGap.medium),
                          OutlinedButton.icon(
                            onPressed: _index < total - 1 ? () => _turn(1) : null,
                            icon: const CampusIcon(CampusIcons.next),
                            label: const Text('下一页'),
                          ),
                        ],
                      ),
                      const SizedBox(height: CampusGap.small),
                    ],
                    Wrap(
                      spacing: CampusGap.small,
                      runSpacing: CampusGap.small,
                      alignment: WrapAlignment.center,
                      children: [
                        OutlinedButton.icon(
                          onPressed: _exporting ? null : () => _triggerExport(PanacheExportFormat.png),
                          icon: const CampusIcon(CampusIcons.image),
                          label: const Text('保存 PNG'),
                        ),
                        FilledButton.icon(
                          style: campusProminent,
                          onPressed: _exporting ? null : () => _triggerExport(PanacheExportFormat.pdf),
                          icon: const CampusIcon(CampusIcons.terms),
                          label: const Text('导出 PDF'),
                        ),
                        OutlinedButton.icon(
                          onPressed: _exporting ? null : () => _triggerExport(PanacheExportFormat.zip),
                          icon: const CampusIcon(CampusIcons.exportLogs),
                          label: const Text('导出 ZIP'),
                        ),
                      ],
                    ),
                  ],
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
