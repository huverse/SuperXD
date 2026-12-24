import 'package:flutter/material.dart';

import 'package:superxd/toolbox/cinema/anime/anime_service.dart';

class AnimeStoragePage extends StatelessWidget {
  const AnimeStoragePage({super.key, required this.service});

  final AnimeService service;

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: const Text('存储与缓存')),
    body: const Center(child: Text('当前版本尚未接入')),
  );
}
