import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:path/path.dart' as path;
import 'package:path_provider/path_provider.dart';

import 'package:superxd/domain/anime_models.dart';
import 'package:superxd/domain/campus_log.dart';
import 'package:superxd/domain/campus_platform.dart';
import 'package:superxd/theme/campus_glass_button.dart';
import 'package:superxd/theme/campus_icons.dart';
import 'package:superxd/theme/campus_loading.dart';
import 'package:superxd/theme/campus_module_bar.dart';
import 'package:superxd/theme/campus_palette.dart';
import 'package:superxd/theme/campus_surface.dart';
import 'package:superxd/theme/campus_tokens.dart';
import 'package:superxd/theme/campus_transitions.dart';
import 'package:superxd/theme/campus_typesetting.dart';
import 'package:superxd/toolbox/cinema/anime/anime_poster_card.dart';
import 'package:superxd/toolbox/download/channel_file_publisher.dart';

class AnimeRatingChart extends StatelessWidget {
  const AnimeRatingChart({super.key, required this.subject, this.score = 0});

  final AnimeSubject subject;
  final int score;

  @override
  Widget build(BuildContext context) {
    final palette = CampusPalette.of(context);
    final text = Theme.of(context).textTheme;
    final counts = [for (var i = 1; i <= 10; i++) subject.votesCount['$i'] ?? 0];
    final peak = counts.reduce(math.max);
    final total = subject.votes > 0 ? subject.votes : counts.reduce((a, b) => a + b);
    final style = text.bodyMedium!.copyWith(
      color: palette.onSurfaceVariant,
      fontFeatures: const [FontFeature.tabularFigures()],
    );
    final mark = style.copyWith(color: palette.onSurface, fontWeight: FontWeight.w600);
    final digitWidth = campusTextWidth(context, '10', style: mark).ceilToDouble();
    final percentWidth = campusTextWidth(context, '100%', style: mark).ceilToDouble();
    final hintWidth = campusTextWidth(context, '我的评分', style: mark).ceilToDouble();
    final height = 24.0 + math.max(0.0, campusLineGrowth(context, style: style));
    return CampusSurface(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        spacing: CampusGap.medium,
        children: [
          Wrap(
            spacing: CampusGap.small,
            runSpacing: CampusGap.tight,
            crossAxisAlignment: WrapCrossAlignment.center,
            alignment: WrapAlignment.spaceBetween,
            children: [
              Text('评分分布', style: text.titleMedium),
              Text(total < counts.length ? '评分人数较少' : '$total 人评分', style: style),
            ],
          ),
          LayoutBuilder(
            builder: (context, constraints) {
              // 预留相同的柱宽。大字号下把个人标记放在本行下方，避免挤掉短柱。
              final inline =
                  score > 0 &&
                  constraints.maxWidth >=
                      digitWidth + percentWidth + hintWidth + 5 * CampusGap.small + kMinInteractiveDimension;
              Widget row(int value) {
                final mine = score == value;
                final count = counts[value - 1];
                final label = mine ? mark : style;
                final percentage = total == 0 ? 0 : (100 * count / total).round();
                final hint = mine ? Text('我的评分', style: mark) : null;
                return Tooltip(
                  message: '$value 分，$count 票',
                  child: Container(
                    alignment: Alignment.center,
                    constraints: BoxConstraints(minHeight: height),
                    padding: const EdgeInsets.symmetric(horizontal: CampusGap.small),
                    decoration: mine
                        ? BoxDecoration(
                            color: palette.selectedFill,
                            borderRadius: BorderRadius.circular(CampusGap.small),
                          )
                        : null,
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.end,
                      children: [
                        Row(
                          spacing: CampusGap.small,
                          children: [
                            SizedBox(
                              width: digitWidth,
                              child: Text('$value', textAlign: TextAlign.end, style: label),
                            ),
                            Expanded(
                              child: FractionallySizedBox(
                                alignment: Alignment.centerLeft,
                                widthFactor: peak == 0 ? 0 : count / peak,
                                child: Container(
                                  height: CampusGap.small,
                                  decoration: ShapeDecoration(
                                    shape: const StadiumBorder(),
                                    color: mine ? palette.accent : palette.outline,
                                  ),
                                ),
                              ),
                            ),
                            SizedBox(
                              width: percentWidth,
                              child: Text('$percentage%', style: label, textAlign: TextAlign.end),
                            ),
                            if (inline) SizedBox(width: hintWidth, child: hint),
                          ],
                        ),
                        if (!inline && hint != null) hint,
                      ],
                    ),
                  ),
                );
              }

              return Column(children: [for (var value = 10; value > 0; value--) row(value)]);
            },
          ),
        ],
      ),
    );
  }
}

/// 取图沿用当前页面的 AnimePosterScope。保存与分享直接导出已经展示的画面，不再请求原地址。
class AnimeCoverViewer extends StatefulWidget {
  const AnimeCoverViewer({super.key, required this.url, required this.title, this.fallbackUrl});

  final String url;
  final String title;
  final String? fallbackUrl;

  @override
  State<AnimeCoverViewer> createState() => _AnimeCoverViewerState();
}

enum _CoverAction { save, share }

class _AnimeCoverViewerState extends State<AnimeCoverViewer> {
  late final _listener = ImageStreamListener(_ready, onError: _failed, reportErrors: false);
  ImageStream? _stream;
  ImageInfo? _frame;
  bool _error = false;
  _CoverAction? _pending;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_frame == null && _stream == null && !_error) _load();
  }

  void _load() {
    final size = MediaQuery.sizeOf(context);
    final provider = animePosterProvider(
      context,
      url: widget.url,
      fallbackUrl: widget.fallbackUrl,
      width: size.width,
      height: size.height,
      manual: true,
    );
    _stream = provider.resolve(createLocalImageConfiguration(context));
    _stream!.addListener(_listener);
  }

  void _detach() {
    _stream?.removeListener(_listener);
    _stream = null;
  }

  void _ready(ImageInfo info, bool synchronous) {
    _detach();
    setState(() => _frame = info);
  }

  void _failed(Object error, StackTrace? stack) {
    _detach();
    setState(() => _error = true);
  }

  @override
  void dispose() {
    _detach();
    _frame?.dispose();
    super.dispose();
  }

  Future<void> _export(_CoverAction action) async {
    final frame = _frame;
    if (frame == null || _pending != null) return;
    setState(() => _pending = action);
    final image = frame.image.clone();
    final share = action == _CoverAction.share;
    File? file;
    try {
      final data = await image.toByteData(format: ui.ImageByteFormat.png);
      if (data == null) throw const FormatException('图片无法导出');
      final name = 'SuperXD-anime-${DateTime.now().microsecondsSinceEpoch}.png';
      final cache = await getTemporaryDirectory();
      file = File(path.join(cache.path, name));
      await file.writeAsBytes(Uint8List.sublistView(data), flush: true);
      if (!mounted || ModalRoute.isCurrentOf(context) != true) return;
      final ok = share
          ? await ChannelFilePublisher.shareImage(source: file.path, filename: name, mimeType: 'image/png')
          : await ChannelFilePublisher().publishExternal(source: file.path, filename: name, mimeType: 'image/png') !=
                null;
      if (mounted) {
        if (!ok) {
          showCampusToast(context, share ? '未能打开分享' : '图片未保存');
        } else if (!share) {
          showCampusToast(context, campusIsOhos ? '已保存到下载目录' : '已保存到相册');
        }
      }
    } catch (error, stack) {
      campusLog('[Anime] action=cover_${action.name} errorType=${error.runtimeType}\n$stack');
      if (mounted) showCampusToast(context, share ? '分享失败' : '保存失败');
    } finally {
      image.dispose();
      try {
        if (file != null && await file.exists()) await file.delete();
      } catch (error, stack) {
        campusLog('[Anime] action=cover_cleanup errorType=${error.runtimeType}\n$stack');
      }
      if (mounted) setState(() => _pending = null);
    }
  }

  Widget _button(_CoverAction action, String label, IconData icon) => CampusGlassCircleButton(
    label: label,
    icon: CampusIcon(icon),
    size: 44,
    busy: action == _pending,
    onPressed: _pending == null ? () => _export(action) : null,
  );

  @override
  Widget build(BuildContext context) {
    final frame = _frame;
    return Scaffold(
      appBar: CampusModuleBar(
        title: Text(widget.title, maxLines: 1, overflow: TextOverflow.ellipsis),
        actions: [
          if (frame != null && campusOs != CampusOs.other)
            _button(_CoverAction.save, campusIsOhos ? '保存到下载目录' : '保存到相册', CampusIcons.download),
          // iOS 的图片分享通道仅接收漫画临时目录中的单页。
          if (frame != null && (campusIsAndroid || campusIsOhos))
            _button(_CoverAction.share, '分享图片', CampusIcons.share),
        ],
      ),
      body: _error
          ? CampusLoadError(
              message: '图片加载失败',
              onRetry: () {
                setState(() => _error = false);
                _load();
              },
            )
          : frame == null
          ? const Center(child: CampusLoader())
          : InteractiveViewer(
              maxScale: 5,
              child: SizedBox.expand(
                child: Semantics(
                  image: true,
                  label: widget.title,
                  child: RawImage(image: frame.image, fit: BoxFit.contain),
                ),
              ),
            ),
    );
  }
}
