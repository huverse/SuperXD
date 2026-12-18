import 'dart:io';

import 'package:flutter/material.dart';

import 'package:superxd/domain/campus_log.dart';
import 'package:superxd/theme/campus_icons.dart';
import 'package:superxd/theme/campus_palette.dart';
import 'package:superxd/theme/campus_tokens.dart';
import 'package:superxd/theme/campus_transitions.dart';

void showMangaError(
  BuildContext context,
  Object error,
  StackTrace stack, {
  String message = '操作失败，请重试',
}) {
  // 不展示异常原文，避免泄露导入路径、备份数据或凭据。
  campusLog('[Manga] action=operation errorType=${error.runtimeType}\n$stack');
  if (context.mounted) showCampusToast(context, message);
}

class MangaSheet extends StatelessWidget {
  const MangaSheet({super.key, required this.title, required this.child});

  final String title;
  final Widget child;

  @override
  Widget build(BuildContext context) => CampusSheetPanel(
    child: Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(
            CampusGap.large,
            CampusGap.tight,
            CampusGap.small,
            CampusGap.small,
          ),
          child: Row(
            children: [
              Expanded(
                child: Text(
                  title,
                  style: Theme.of(context).textTheme.titleLarge,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                ),
              ),
              IconButton(
                tooltip: '关闭',
                onPressed: () => Navigator.maybePop(context),
                icon: const CampusIcon(CampusIcons.close),
              ),
            ],
          ),
        ),
        Flexible(child: child),
      ],
    ),
  );
}

/// 只读工作区生成的本机封面。备份里的远端缩略图不会触发联网。
class MangaCover extends StatelessWidget {
  const MangaCover({super.key, required this.path, this.fallback});

  final String? path;
  final Widget? fallback;

  @override
  Widget build(BuildContext context) {
    final palette = CampusPalette.of(context);
    final placeholder =
        fallback ??
        Center(
          child: CampusIcon(CampusIcons.manga, color: palette.onSurfaceVariant),
        );
    final file = path;
    return ColoredBox(
      color: palette.surfaceSelected,
      child: file == null
          ? placeholder
          : LayoutBuilder(
              builder: (context, bounds) {
                final scale = MediaQuery.devicePixelRatioOf(context);
                // 同时限制宽和高，避免长图作为封面时解码完整页。
                return Image(
                  image: ResizeImage(
                    FileImage(File(file)),
                    width: (bounds.maxWidth * scale).clamp(1, 1024).ceil(),
                    height: (bounds.maxHeight * scale).clamp(1, 1536).ceil(),
                    policy: ResizeImagePolicy.fit,
                  ),
                  width: double.infinity,
                  height: double.infinity,
                  fit: BoxFit.cover,
                  excludeFromSemantics: true,
                  errorBuilder: (context, error, stack) => placeholder,
                );
              },
            ),
    );
  }
}
