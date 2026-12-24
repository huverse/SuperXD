import 'package:flutter/material.dart';

import 'package:superxd/domain/anime_models.dart';
import 'package:superxd/theme/campus_icons.dart';
import 'package:superxd/theme/campus_tokens.dart';
import 'package:superxd/theme/campus_transitions.dart';
import 'package:superxd/toolbox/cinema/anime/anime_service.dart';

/// 编辑入口先保留真实弹层与撤回语义，未保存或关闭一律返回 false。
Future<bool> showAnimeFollowSheet(BuildContext context, AnimeService service, AnimeSubject subject) async {
  final saved = await service.pushSheet<bool>(
    context,
    (context) => CampusSheetPanel(
      child: Padding(
        padding: const EdgeInsets.all(CampusGap.large),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          spacing: CampusGap.small,
          children: [
            Text(
              subject.displayTitle,
              style: Theme.of(context).textTheme.titleMedium,
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
            ),
            const Text('当前版本尚未接入'),
            TextButton.icon(
              onPressed: () => Navigator.pop(context, false),
              icon: const CampusIcon(CampusIcons.close),
              label: const Text('关闭'),
            ),
          ],
        ),
      ),
    ),
  );
  return saved ?? false;
}
