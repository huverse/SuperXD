import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';

import 'package:superxd/theme/scroll_edge_fade.dart';
import 'package:superxd/theme/campus_icons.dart';
import 'package:superxd/page/licenses_page.dart';
import 'package:superxd/theme/campus_loading.dart';
import 'package:superxd/theme/campus_prose.dart';
import 'package:superxd/theme/campus_transitions.dart';

List<String>? _cachedNoticeBlocks;
Future<List<String>>? _loadingNoticeBlocks;

// 以自然段为界，避免短标题下的第一项把整节声明带进首屏排版。保留长段落的连续选择。
List<String> _splitNoticeBlocks(String text) {
  const maxChunkChars = 480;
  final blocks = <String>[];
  for (final section in text.split(RegExp(r'\n{2,}(?=[一二三四五六七八九十]+、)'))) {
    final trimmed = section.trimRight();
    if (trimmed.isEmpty) continue;
    if (trimmed.startsWith('七、')) {
      for (final paragraph in trimmed.split(RegExp(r'\n{2,}'))) {
        final piece = paragraph.trimRight();
        if (piece.isNotEmpty) blocks.add(piece);
      }
      continue;
    }
    if (trimmed.length <= maxChunkChars) {
      blocks.add(trimmed);
      continue;
    }
    final buffer = StringBuffer();
    for (final paragraph in trimmed.split(RegExp(r'\n{2,}'))) {
      final piece = paragraph.trimRight();
      if (piece.isEmpty) continue;
      if (buffer.isNotEmpty && buffer.length + 2 + piece.length > maxChunkChars) {
        blocks.add(buffer.toString());
        buffer.clear();
      }
      if (buffer.isNotEmpty) buffer.write('\n\n');
      buffer.write(piece);
    }
    if (buffer.isNotEmpty) blocks.add(buffer.toString());
  }
  return List<String>.unmodifiable(blocks);
}

Future<List<String>> _loadNoticeBlocks() {
  if (_cachedNoticeBlocks case final cached?) {
    return SynchronousFuture<List<String>>(cached);
  }
  return _loadingNoticeBlocks ??= rootBundle.loadString('assets/third_party_notices.txt').then((raw) {
    final parsed = _splitNoticeBlocks(raw);
    _cachedNoticeBlocks = parsed;
    _loadingNoticeBlocks = null;
    return parsed;
  }, onError: (Object error, StackTrace stack) {
    _loadingNoticeBlocks = null;
    Error.throwWithStackTrace(error, stack);
  });
}

Future<void> warmThirdPartyNotices() async {
  try {
    await _loadNoticeBlocks();
  } catch (_) {}
}

class ThirdPartyPage extends StatefulWidget {
  const ThirdPartyPage({super.key});
  @override
  State<ThirdPartyPage> createState() => _ThirdPartyPageState();
}

class _ThirdPartyPageState extends State<ThirdPartyPage> {
  late final Future<List<String>> _blocks = _loadNoticeBlocks();

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(
      leading: IconButton(
        tooltip: '返回',
        onPressed: () => Navigator.pop(context),
        icon: const CampusIcon(CampusIcons.back),
      ),
      title: const Text('开源许可'),
    ),
    body: CampusScrollFade(child: SafeArea(
      bottom: false,
      child: FutureBuilder<List<String>>(
        future: _blocks,
        initialData: _cachedNoticeBlocks,
        builder: (context, snapshot) {
          if (snapshot.hasError) return const Center(child: Text('声明资源读取失败'));
          final blocks = snapshot.data;
          if (blocks == null) {
            return const Center(child: CampusLoading(label: '正在读取开源许可'));
          }
          // 按自然段交给 SelectionArea + ListView.builder 按需渲染轻量 Text，预取恒定 96px 消除转场结束跳变尖峰。
          return SelectionArea(
            child: ListView.builder(
              addRepaintBoundaries: true,
              addAutomaticKeepAlives: false,
              scrollCacheExtent: const ScrollCacheExtent.pixels(96),
              padding: campusScrollPadding(context, const EdgeInsets.all(16)),
              itemCount: blocks.length + 1,
              itemBuilder: (context, index) {
                if (index == 0) {
                  return Padding(
                    padding: const EdgeInsets.only(bottom: 16),
                    child: Align(
                      alignment: AlignmentDirectional.centerStart,
                      child: OutlinedButton.icon(
                        onPressed: () => Navigator.push(context, CampusPageRoute<void>(name: 'CampusLicensesPage', builder: (context) => const CampusLicensesPage())),
                        icon: const CampusIcon(CampusIcons.info),
                        label: const Text('全部依赖许可'),
                      ),
                    ),
                  );
                }
                return Padding(
                  padding: const EdgeInsets.only(bottom: 14),
                  child: CampusProse.paragraph(
                    blocks[index - 1],
                    style: const TextStyle(fontSize: 14, height: 1.6),
                    splitForSlide: CampusProse.splitOnEntry(context),
                    // 许可页混排较多英文和链接，片段稍长可减少排版开销。
                    runLength: 8,
                  ),
                );
              },
            ),
          );
        },
      ),
    )),
  );
}
