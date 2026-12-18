import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';

import 'package:superxd/domain/campus_log.dart';
import 'package:superxd/domain/manga_models.dart';
import 'package:superxd/domain/manga_reader_models.dart';
import 'package:superxd/domain/manga_remote_models.dart';
import 'package:superxd/theme/campus_icons.dart';
import 'package:superxd/theme/campus_palette.dart';
import 'package:superxd/theme/campus_tokens.dart';
import 'package:superxd/theme/campus_transitions.dart';

String mangaRemoteError(Object? error, String fallback) {
  if (error is! MangaRemoteException) return fallback;
  final retryAt = error.retryAt;
  if (retryAt != null) return mangaRetryMessage(retryAt);
  return switch (error.code) {
    MangaErrorCode.unauthorized => '认证失败，请检查凭据',
    MangaErrorCode.restricted => '请检查联网设置与图源权限',
    MangaErrorCode.sourceMissing => '请重新配置图源',
    MangaErrorCode.unsupported => '图源不支持此操作',
    MangaErrorCode.timeout => '连接超时，请重试',
    MangaErrorCode.rateLimited => '请求过多，请稍后重试',
    MangaErrorCode.noSpace => '离线配额或设备空间不足',
    MangaErrorCode.budgetExceeded => '已超出大小或数量限制',
    MangaErrorCode.challengeRequired => '图源要求额外验证',
    MangaErrorCode.writeUnknown => '保存结果未知，请先核对图源配置',
    MangaErrorCode.corrupt => '图源内容不完整或格式异常',
    _ => fallback,
  };
}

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
                  image: _BoundedCoverImage(
                    FileImage(File(file)),
                    width: (bounds.maxWidth * scale).clamp(1, 1024).ceil(),
                    height: (bounds.maxHeight * scale).clamp(1, 1536).ceil(),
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

// 旧库可能保有超预算原图。先检查编码尺寸，不能靠 ResizeImage 的输出尺寸约束解码器临时内存。
class _BoundedCoverImage extends ResizeImage {
  const _BoundedCoverImage(
    super.imageProvider, {
    required super.width,
    required super.height,
  }) : super(policy: ResizeImagePolicy.fit);

  @override
  ImageStreamCompleter loadImage(
    ResizeImageKey key,
    ImageDecoderCallback decode,
  ) => super.loadImage(key, (
    ui.ImmutableBuffer buffer, {
    ui.TargetImageSizeCallback? getTargetSize,
  }) {
    return decode(
      buffer,
      getTargetSize: (width, height) {
        if (MangaReaderPageProbe(width: width, height: height).giant) {
          throw const FormatException('请重新生成漫画封面');
        }
        final size = getTargetSize!(width, height);
        return ui.TargetImageSize(
          width: size.width == 0 ? 1 : size.width,
          height: size.height == 0 ? 1 : size.height,
        );
      },
    );
  });
}
