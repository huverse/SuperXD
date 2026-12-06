import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';

import 'package:superxd/theme/scroll_edge_fade.dart';
import 'package:superxd/theme/campus_icons.dart';
import 'package:superxd/theme/campus_loading.dart';
import 'package:superxd/theme/campus_surface.dart';
import 'package:superxd/theme/campus_transitions.dart';
import 'package:superxd/domain/campus_log.dart';

// [人工决策-2026-09-25 16:24:31] 应用署名按两行展示，LicenseRegistry原始版权和许可正文完整保留。
class GalaxyousAttribution extends StatelessWidget {
  const GalaxyousAttribution({super.key});
  @override
  Widget build(BuildContext context) => const Padding(
    padding: EdgeInsets.symmetric(vertical: 24),
    child: Column(
      children: [
        Text(
          'Powered&Design By Galaxyous',
          textAlign: TextAlign.center,
          style: TextStyle(fontSize: 16, fontWeight: FontWeight.w600),
        ),
        SizedBox(height: 8),
        Text(
          '基于Flutter框架',
          textAlign: TextAlign.center,
          style: TextStyle(fontSize: 14),
        ),
      ],
    ),
  );
}

List<MapEntry<String, List<LicenseEntry>>>? _cachedRegistryPackages;
Future<List<MapEntry<String, List<LicenseEntry>>>>? _loadingRegistryPackages;

Future<List<MapEntry<String, List<LicenseEntry>>>> _loadRegistryPackages() {
  if (_cachedRegistryPackages case final cached?) {
    return SynchronousFuture<List<MapEntry<String, List<LicenseEntry>>>>(cached);
  }
  return _loadingRegistryPackages ??= () async {
    final packages = <String, List<LicenseEntry>>{};
    var processed = 0;
    try {
      await for (final entry in LicenseRegistry.licenses) {
        for (final package in entry.packages) {
          packages.putIfAbsent(package, () => []).add(entry);
        }
        // 分片让出事件循环，避免两百余份许可一次性挤占高刷帧预算。
        if (++processed % 32 == 0) {
          await Future<void>.delayed(Duration.zero);
        }
      }
      final sorted = List<MapEntry<String, List<LicenseEntry>>>.unmodifiable(
        packages.entries.toList()
          ..sort((left, right) => left.key.toLowerCase().compareTo(right.key.toLowerCase())),
      );
      _cachedRegistryPackages = sorted;
      return sorted;
    } catch (error, stack) {
      campusLog('[Licenses] action=load errorType=${error.runtimeType}\n$stack');
      rethrow;
    } finally {
      _loadingRegistryPackages = null;
    }
  }();
}

Future<void> warmCampusLicenses() async {
  try {
    await _loadRegistryPackages();
  } catch (_) {}
}

class CampusLicensesPage extends StatefulWidget {
  const CampusLicensesPage({super.key, this.licenses});
  final Stream<LicenseEntry>? licenses;
  @override
  State<CampusLicensesPage> createState() => _CampusLicensesPageState();
}

class _CampusLicensesPageState extends State<CampusLicensesPage> {
  late final Future<List<MapEntry<String, List<LicenseEntry>>>> _licenses =
      widget.licenses == null ? _loadRegistryPackages() : _loadCustom(widget.licenses!);

  Future<List<MapEntry<String, List<LicenseEntry>>>> _loadCustom(Stream<LicenseEntry> stream) async {
    final packages = <String, List<LicenseEntry>>{};
    try {
      await for (final entry in stream) {
        for (final package in entry.packages) {
          packages.putIfAbsent(package, () => []).add(entry);
        }
      }
      return List<MapEntry<String, List<LicenseEntry>>>.unmodifiable(
        packages.entries.toList()
          ..sort((left, right) => left.key.toLowerCase().compareTo(right.key.toLowerCase())),
      );
    } catch (error, stack) {
      campusLog('[Licenses] action=load errorType=${error.runtimeType}\n$stack');
      rethrow;
    }
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(
      leading: IconButton(
        tooltip: '返回',
        onPressed: () => Navigator.pop(context),
        icon: const CampusIcon(CampusIcons.back),
      ),
      title: const Text('全部依赖许可'),
    ),
    body: CampusScrollFade(child: SafeArea(
      bottom: false,
      child: FutureBuilder<List<MapEntry<String, List<LicenseEntry>>>>(
        future: _licenses,
        initialData: widget.licenses == null ? _cachedRegistryPackages : null,
        builder: (context, snapshot) {
          if (snapshot.hasError) {
            return const Center(child: Text('许可读取失败，请返回后重试'));
          }
          if (!snapshot.hasData) {
            return const Center(child: CampusLoading(label: '正在读取依赖许可'));
          }
          final packages = snapshot.data!;
          return ListView.builder(
            padding: campusScrollPadding(context, const EdgeInsets.fromLTRB(20, 0, 20, 24)),
            itemCount: packages.length + 1,
            itemBuilder: (context, index) {
              if (index == 0) return const GalaxyousAttribution();
              final package = packages[index - 1];
              return Padding(
                padding: const EdgeInsets.only(bottom: 12),
                child: CampusSurface(
                  onTap: () => Navigator.push(
                    context,
                    CampusPageRoute<void>(
                      name: 'LicenseDetail',
                      builder: (context) => _LicenseDetail(
                        package: package.key,
                        entries: package.value,
                      ),
                    ),
                  ),
                  child: Row(
                    children: [
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              package.key,
                              style: Theme.of(context).textTheme.titleMedium,
                            ),
                            Text('${package.value.length} 份许可'),
                          ],
                        ),
                      ),
                      const CampusIcon(CampusIcons.next),
                    ],
                  ),
                ),
              );
            },
          );
        },
      ),
    )),
  );
}

class _LicenseDetail extends StatefulWidget {
  const _LicenseDetail({required this.package, required this.entries});
  final String package;
  final List<LicenseEntry> entries;

  @override
  State<_LicenseDetail> createState() => _LicenseDetailState();
}

class _LicenseDetailState extends State<_LicenseDetail> {
  late final List<List<LicenseParagraph?>> _tiles = _coalesceParagraphs(widget.entries);

  static List<List<LicenseParagraph?>> _coalesceParagraphs(List<LicenseEntry> entries) {
    const maxItems = 8;
    const maxChars = 480;
    final tiles = <List<LicenseParagraph?>>[];
    var current = <LicenseParagraph?>[];
    var chars = 0;
    void flush() {
      if (current.isEmpty) return;
      tiles.add(List<LicenseParagraph?>.unmodifiable(current));
      current = <LicenseParagraph?>[];
      chars = 0;
    }

    for (final entry in entries) {
      for (final paragraph in entry.paragraphs) {
        final cost = paragraph.text.length;
        if (current.isNotEmpty && (current.length >= maxItems || chars + cost > maxChars)) {
          flush();
        }
        current.add(paragraph);
        chars += cost;
      }
      current.add(null);
      flush();
    }
    flush();
    return List<List<LicenseParagraph?>>.unmodifiable(tiles);
  }

  Widget _buildItem(LicenseParagraph? paragraph) {
    if (paragraph == null) return const Divider(height: 32);
    return Padding(
      padding: EdgeInsets.only(
        left: paragraph.indent > 0 ? paragraph.indent * 12.0 : 0,
        bottom: 12,
      ),
      child: Text(
        paragraph.text,
        textAlign: paragraph.indent == LicenseParagraph.centeredIndent
            ? TextAlign.center
            : TextAlign.start,
        style: const TextStyle(fontSize: 14, height: 1.65),
      ),
    );
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(
      leading: IconButton(
        tooltip: '返回',
        onPressed: () => Navigator.pop(context),
        icon: const CampusIcon(CampusIcons.back),
      ),
      title: Text(widget.package),
    ),
    body: CampusScrollFade(child: SafeArea(
      bottom: false,
      child: SelectionArea(
        child: ListView.builder(
          addAutomaticKeepAlives: false,
          scrollCacheExtent: const ScrollCacheExtent.pixels(96),
          padding: campusScrollPadding(context, const EdgeInsets.all(20)),
          itemCount: _tiles.length,
          itemBuilder: (context, index) {
            final tile = _tiles[index];
            if (tile.length == 1) return _buildItem(tile.single);
            return Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [for (final item in tile) _buildItem(item)],
            );
          },
        ),
      ),
    )),
  );
}
