import 'package:flutter/widgets.dart';

import 'package:superxd/toolbox/cinema/anime/anime_service.dart';

/// 同步恢复向导的入口，待管理页接入后再展示待办。
class AnimeRestoreGuide extends StatelessWidget {
  const AnimeRestoreGuide({super.key, required this.service});

  final AnimeService service;

  @override
  Widget build(BuildContext context) => const SizedBox.shrink();
}
