import 'package:flutter/material.dart';

import 'package:superxd/theme/scroll_edge_fade.dart';
import 'package:superxd/domain/campus_clock.dart';
import 'package:superxd/theme/campus_glass_button.dart';
import 'package:superxd/theme/campus_icons.dart';
import 'package:superxd/theme/campus_loading.dart';
import 'package:superxd/theme/campus_palette.dart';
import 'package:superxd/theme/campus_tokens.dart';
import 'package:superxd/theme/campus_transitions.dart';
import 'package:superxd/toolbox/short_video/parse_source.dart';
import 'package:superxd/toolbox/short_video/short_video_store.dart';
import 'package:superxd/domain/campus_log.dart';
import 'package:superxd/theme/dot_separated_text.dart';

// 首页最近解析与历史页共用：点击整行重开解析结果，只展示本机保存的链接、标题、类型和来源。
class ParseHistoryTile extends StatelessWidget {
  const ParseHistoryTile({
    super.key,
    required this.row,
    required this.providers,
    required this.onTap,
    this.trailing,
  });
  final Map<String, Object?> row;
  final Map<String, ParseProvider> providers;
  final VoidCallback? onTap;
  final Widget? trailing;
  @override
  Widget build(BuildContext context) {
    final title = row['title'] as String;
    final gallery = row['kind'] == 'gallery';
    final providerId = row['provider_id'] as String;
    final palette = CampusPalette.of(context);
    final textTheme = Theme.of(context).textTheme;
    final subtitleText =
        '${gallery ? '图集' : '视频'} · ${providers[providerId]?.source.name ?? providerId} · ${formatCampusRelative(DateTime.fromMillisecondsSinceEpoch(row['created_at'] as int, isUtc: true).toIso8601String())}';
    // 直接用轻量化 Row/Column 替代重型 ListTile：避免 RenderListTile 对 Wrap/DotSeparatedText 触发多遍干排版，
    // 视频解析页 5 条最近历史可省去 ~100 个中间元素节点并保持相同间距、字号与 ≥56dp 触区。
    return InkWell(
      onTap: onTap,
      // 最近解析由分组卡片裁首尾，全部历史逐行使用列表主题的圆角。
      customBorder: ListTileTheme.of(context).shape,
      child: ConstrainedBox(
        constraints: const BoxConstraints(minHeight: 56),
        child: Padding(
          padding: EdgeInsets.fromLTRB(CampusGap.large, CampusGap.medium, trailing == null ? CampusGap.large : CampusGap.small, CampusGap.medium),
          child: Row(
            children: [
              CampusIcon(gallery ? CampusIcons.images : CampusIcons.video, color: palette.onSurfaceVariant),
              const SizedBox(width: 16),
              Expanded(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      title.isEmpty ? '作品链接' : title,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: textTheme.bodyLarge,
                    ),
                    const SizedBox(height: 2),
                    DotSeparatedText(subtitleText, style: textTheme.bodyMedium),
                  ],
                ),
              ),
              const SizedBox(width: 8),
              trailing ?? CampusIcon(CampusIcons.next, color: palette.onSurfaceVariant),
            ],
          ),
        ),
      ),
    );
  }
}

class ParseHistoryPage extends StatefulWidget {
  const ParseHistoryPage({
    super.key,
    required this.store,
    required this.providers,
  });
  final ShortVideoStore store;
  final Map<String, ParseProvider> providers;
  @override
  State<ParseHistoryPage> createState() => _ParseHistoryPageState();
}

class _ParseHistoryPageState extends State<ParseHistoryPage> {
  late Future<List<Map<String, Object?>>> _rows = _history();

  // 失败交给页面上的「重试」，这里先带堆栈记一笔（FutureBuilder 只拿来显示）。
  Future<List<Map<String, Object?>>> _history() async {
    try {
      return await widget.store.history();
    } catch (error, stack) {
      campusLog('[ShortVideo] action=history errorType=${error.runtimeType}\n$stack');
      rethrow;
    }
  }
  Future<void> _remove([String? id]) async {
    if (!await showCampusConfirm(
      context,
      title: id == null ? '清空解析历史？' : '删除这条历史？',
      message: '下载记录和已保存文件保持不变。',
      action: '删除', destructive: true,
    )) {
      return;
    }
    try {
      if (id == null) {
        await widget.store.clearHistory();
      } else {
        await widget.store.deleteHistory(id);
      }
      if (mounted) {
        setState(() {
          _rows = _history();
        });
      }
    } catch (error, stack) {
      campusLog(
        '[ParseHistory] action=delete errorType=${error.runtimeType}\n$stack',
      );
      if (mounted) showCampusToast(context, '删除未完成，请重试');
    }
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(
      title: const Text('解析历史'),
      leading: IconButton(
        tooltip: '返回',
        onPressed: () => Navigator.pop(context),
        icon: const CampusIcon(CampusIcons.back),
      ),
      actions: [
        Padding(
          padding: const EdgeInsets.only(right: 12),
          child: CampusGlassCircleButton(
            label: '清空历史',
            size: 44,
            onPressed: () => _remove(),
            icon: const CampusIcon(CampusIcons.delete),
          ),
        ),
      ],
    ),
    body: CampusScrollFade(child: SafeArea(
      bottom: false,
      child: FutureBuilder<List<Map<String, Object?>>>(
        future: _rows,
        builder: (context, snapshot) {
          final loading = snapshot.connectionState != ConnectionState.done;
          if (loading && !snapshot.hasData) {
            return const Center(child: CampusLoading(label: '读取历史'));
          }
          if (snapshot.hasError) {
            return CampusLoadError(
              message: '读取失败',
              onRetry: () => setState(() {
                _rows = _history();
              }),
            );
          }
          final rows = snapshot.data!;
          if (rows.isEmpty) return const Center(child: Text('还没有解析历史'));
          return CampusReloadGuard(
            loading: loading,
            child: ListView.builder(
              itemCount: rows.length,
              itemBuilder: (context, index) {
                final row = rows[index];
                return ParseHistoryTile(
                  row: row,
                  providers: widget.providers,
                  onTap: () => Navigator.pop(context, row),
                  trailing: IconButton(
                    tooltip: '删除此条',
                    onPressed: () => _remove(row['id'] as String),
                    icon: const CampusIcon(CampusIcons.delete),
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
