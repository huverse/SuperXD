import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:image_picker/image_picker.dart';

import 'package:superxd/domain/anime_models.dart';
import 'package:superxd/domain/campus_log.dart';
import 'package:superxd/theme/campus_icons.dart';
import 'package:superxd/theme/campus_palette.dart';
import 'package:superxd/theme/campus_paste_button.dart';
import 'package:superxd/theme/campus_progress_ring.dart';
import 'package:superxd/theme/campus_surface.dart';
import 'package:superxd/theme/campus_theme.dart';
import 'package:superxd/theme/campus_tokens.dart';
import 'package:superxd/theme/campus_transitions.dart';
import 'package:superxd/theme/campus_typesetting.dart';
import 'package:superxd/theme/dot_separated_text.dart';
import 'package:superxd/theme/scroll_edge_fade.dart';
import 'package:superxd/toolbox/cinema/anime/anime_image_port.dart';
import 'package:superxd/toolbox/cinema/anime/anime_poster_card.dart';
import 'package:superxd/toolbox/cinema/anime/anime_search_page.dart';
import 'package:superxd/toolbox/cinema/anime/anime_service.dart';
import 'package:superxd/toolbox/cinema/cinema_poster.dart';
import 'package:superxd/toolbox/toolbox_models.dart';
import 'package:superxd/toolbox/toolbox_url.dart';

class AnimeImageSearchPage extends StatefulWidget {
  const AnimeImageSearchPage({super.key, required this.service, required this.onOpen});

  final AnimeService service;
  final void Function(BuildContext, AnimeSubject) onOpen;

  @override
  State<AnimeImageSearchPage> createState() => _AnimeImageSearchPageState();
}

enum _Input { gallery, url }

class _AnimeImageSearchPageState extends State<AnimeImageSearchPage> {
  final _url = TextEditingController();
  final _feedback = GlobalKey();
  _Input? _pending;
  Completer<void>? _cancel;
  String? _error;
  List<AnimeImageMatch>? _matches;

  @override
  void dispose() {
    _abort();
    _url.dispose();
    super.dispose();
  }

  void _abort() {
    _cancel?.complete();
    _cancel = null;
    _pending = null;
  }

  Future<Uint8List?> _pick() async {
    final pick = widget.service.pickImage;
    if (pick == null) return null;
    final picked = await pick(source: ImageSource.gallery, maxSide: 1280, quality: 95);
    if (picked == null) return null;
    try {
      if (!mounted) return null;
      final file = File(picked.path);
      if (await file.length() > (25 << 20)) throw const FormatException();
      return await file.readAsBytes();
    } finally {
      // image_picker 的临时副本在联网前归还，取消、退页、读取失败也要清理。
      await picked.discard();
    }
  }

  Future<void> _search(_Input input) async {
    if (_pending != null) return;
    FocusScope.of(context).unfocus();
    final port = widget.service.ports.images;
    if (port == null) {
      showCampusToast(context, '当前工作区未接入以图搜番');
      return;
    }
    final cancel = Completer<void>();
    setState(() {
      _cancel = cancel;
      _pending = input;
      _error = null;
    });
    try {
      final List<AnimeImageMatch> matches;
      if (input == _Input.gallery) {
        final bytes = await _pick();
        if (bytes == null || cancel.isCompleted || !mounted || ModalRoute.of(context)?.isCurrent != true) return;
        matches = await port.searchByImageBytes(bytes, cancel: cancel.future);
      } else {
        final url = _url.text.trim();
        if (url.contains(RegExp(r'[\s\\#]'))) throw const FormatException();
        toolboxPublicUrl(url, httpsOnly: true, anyPort: true);
        matches = await port.searchByImageUrl(url, cancel: cancel.future);
      }
      if (cancel.isCompleted || !mounted) return;
      // 同分沿用来源顺序，避免重排相邻时间点。
      final ordered = matches.indexed.toList()..sort((a, b) {
        final order = b.$2.similarity.compareTo(a.$2.similarity);
        return order == 0 ? a.$1.compareTo(b.$1) : order;
      });
      _matches = [for (final entry in ordered) entry.$2];
    } on FormatException {
      if (cancel.isCompleted) return;
      _error = input == _Input.gallery ? '请选择不超过 25 MiB 的有效图片' : '请输入公网 HTTPS 图片链接';
    } on ToolboxException {
      if (cancel.isCompleted) return;
      _error = '请输入公网 HTTPS 图片链接';
    } catch (error, stack) {
      if (cancel.isCompleted) return;
      campusLog('[AnimeImage] action=${input.name} errorType=${error.runtimeType}\n$stack');
      _error = '识别失败，请检查图片或稍后重试';
    } finally {
      if (mounted && !cancel.isCompleted) {
        setState(() {
          _cancel = null;
          _pending = null;
          if (_error != null) _matches = null;
        });
        WidgetsBinding.instance.addPostFrameCallback((_) {
          final target = _feedback.currentContext;
          if (target == null || !mounted || ModalRoute.isCurrentOf(context) != true) return;
          // 键盘尚未退场时，首卡可能比视口还高。优先露出标题，否则只滚动被遮住的部分。
          final viewport = Scrollable.of(target).position.viewportDimension;
          Scrollable.ensureVisible(
            target,
            alignmentPolicy: target.size!.height > viewport
                ? ScrollPositionAlignmentPolicy.explicit
                : ScrollPositionAlignmentPolicy.keepVisibleAtEnd,
          );
        });
      }
    }
  }

  void _open(String title) {
    final search = AnimeSearchPage(
      service: widget.service, initialQuery: title, literalTitle: true, onOpen: widget.onOpen,
    );
    widget.service.pushPage(context, CampusPageRoute<void>(builder: (_) => search));
  }

  Widget _action(_Input input) {
    final gallery = input == _Input.gallery;
    final busy = input == _pending;
    final icon = CampusIcon(gallery ? CampusIcons.images : CampusIcons.search, size: 18);
    final leading = busy ? CampusProgressRing(size: 24, child: icon) : icon;
    final label = Text(busy ? '识别中' : gallery ? '从相册选图' : '识别链接');
    final onPressed = _pending == null ? () => _search(input) : null;
    return gallery
        ? FilledButton.icon(icon: leading, label: label, onPressed: onPressed)
        : FilledButton.tonalIcon(icon: leading, label: label, onPressed: onPressed);
  }

  Widget _inputs(BuildContext context) {
    final text = Theme.of(context).textTheme;
    final colors = CampusPalette.of(context);
    final note = text.bodyMedium?.copyWith(color: colors.onSurfaceVariant);
    return CampusSurface(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            spacing: CampusGap.small,
            children: [
              CampusIcon(CampusIcons.scanImage, color: colors.primary),
              Expanded(child: Text('trace.moe', style: text.titleMedium)),
            ],
          ),
          if (widget.service.pickImage != null) ...[
            const SizedBox(height: CampusGap.small),
            BalancedText('选图后会移除定位等元数据，压缩成 JPEG 再上传识别。', style: note),
            const SizedBox(height: CampusGap.medium),
            _action(_Input.gallery),
            const SizedBox(height: CampusGap.large),
          ],
          BalancedText('公网 HTTPS 链接会连同参数发给 trace.moe，请勿填写私密链接。', style: note),
          SizedBox(height: campusFieldGap(context)),
          TextField(
            controller: _url,
            enabled: _pending == null,
            keyboardType: TextInputType.url,
            textInputAction: TextInputAction.search,
            autocorrect: false,
            enableSuggestions: false,
            onSubmitted: (_) => _search(_Input.url),
            decoration: const InputDecoration(
              labelText: '公网图片链接',
              hintText: 'https://',
              prefixIcon: CampusIcon(CampusIcons.web),
            ),
          ),
          const SizedBox(height: CampusGap.small),
          Wrap(
            spacing: CampusGap.small,
            runSpacing: CampusGap.small,
            crossAxisAlignment: WrapCrossAlignment.center,
            alignment: WrapAlignment.spaceBetween,
            children: [
              CampusPasteButton(enabled: _pending == null, onPasted: (value) => _url.text = value.trim()),
              _action(_Input.url),
              if (_pending != null)
                TextButton.icon(
                  icon: const CampusIcon(CampusIcons.stop),
                  label: const Text('取消识别'),
                  onPressed: () => setState(_abort),
                ),
            ],
          ),
          if (_error case final error?) ...[
            const SizedBox(height: CampusGap.medium),
            Semantics(
              key: _feedback,
              container: true,
              liveRegion: true,
              child: BalancedText(error, style: text.bodyMedium?.copyWith(color: colors.danger)),
            ),
          ],
        ],
      ),
    );
  }

  Widget _card(AnimeImageMatch match) {
    final title = match.title.trim();
    return _MatchCard(match: match, onOpen: title.isEmpty ? null : () => _open(title));
  }

  // 输入区与首条反馈共用一个列表项，短视口下也能取得定位锚点。其余匹配继续按需构建。
  Widget _first(BuildContext context, List<AnimeImageMatch>? matches) => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      _inputs(context),
      if (matches != null)
        Column(
          key: _feedback,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(CampusGap.medium, CampusGap.section, 0, CampusGap.small),
              child: Semantics(
                container: true,
                header: true,
                liveRegion: true,
                child: Text(
                  matches.isEmpty ? '暂无匹配，换张画面试试' : '匹配结果',
                  semanticsLabel: matches.isEmpty ? null : '匹配结果，共 ${matches.length} 条',
                  style: Theme.of(context).textTheme.titleMedium,
                ),
              ),
            ),
            if (matches.isNotEmpty) _card(matches.first),
          ],
        ),
    ],
  );

  @override
  Widget build(BuildContext context) => PopScope<void>(
    onPopInvokedWithResult: (popped, _) {
      // 退出动画开始即撤回授权，不能等到页面销毁才阻止上传。
      if (popped) _abort();
    },
    child: AnimePosterScope(
      detail: widget.service.ports.detail,
      child: Builder(builder: _content),
    ),
  );

  Widget _content(BuildContext context) {
    final matches = _pending == null ? _matches : null;
    return Scaffold(
      appBar: AppBar(
        leading: IconButton(
          tooltip: '返回',
          onPressed: () => Navigator.pop(context),
          icon: const CampusIcon(CampusIcons.back),
        ),
        title: const Text('以图搜番'),
      ),
      body: CampusScrollFade(
        child: SafeArea(
          bottom: false,
          child: Center(
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 720),
              child: ListView.builder(
                padding: campusScrollPadding(context, const EdgeInsets.all(CampusGap.large)),
                itemCount: matches == null || matches.isEmpty ? 1 : matches.length,
                itemBuilder: (context, index) => index == 0 ? _first(context, matches) : _card(matches![index]),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _MatchCard extends StatelessWidget {
  const _MatchCard({required this.match, required this.onOpen});

  final AnimeImageMatch match;
  final VoidCallback? onOpen;

  String get _position {
    String clock(double seconds) => formatCinemaDuration(Duration(seconds: seconds.floor()));
    final start = match.from;
    final end = match.to;
    return [
      if (match.episodes.isNotEmpty) '第 ${match.episodes.join('、')} 集',
      if (start != null) end != null && end > start ? '${clock(start)}–${clock(end)}' : clock(start),
    ].join(' · ');
  }

  @override
  Widget build(BuildContext context) {
    final colors = CampusPalette.of(context);
    final text = Theme.of(context).textTheme;
    final position = _position;
    // 截到千分位，避免把低于 87% 的匹配四舍五入成 87.0%。
    final percent = (match.similarity * 1000).floor() / 10;
    return CampusSurface(
      onTap: onOpen,
      margin: const EdgeInsets.only(bottom: CampusGap.medium),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        spacing: CampusGap.small,
        children: [
          Row(
            spacing: CampusGap.small,
            children: [
              Expanded(
                child: Text(
                  onOpen == null ? '未知番剧' : match.title,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: text.titleMedium,
                ),
              ),
              if (onOpen != null) CampusIcon(CampusIcons.search, color: colors.primary, semanticLabel: '搜索番剧'),
            ],
          ),
          if (position.isNotEmpty)
            DotSeparatedText(position, style: text.bodyMedium?.copyWith(color: colors.onSurfaceVariant)),
          Wrap(
            spacing: CampusGap.small,
            runSpacing: CampusGap.tight,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              Text('相似度 ${percent.toStringAsFixed(1)}%', style: text.bodyMedium),
              if (match.lowConfidence)
                Row(
                  mainAxisSize: MainAxisSize.min,
                  spacing: CampusGap.tight,
                  children: [
                    CampusIcon(CampusIcons.warning, size: 16, color: colors.attentionText),
                    Flexible(child: Text('低置信度', style: text.bodyMedium?.copyWith(color: colors.attentionText))),
                  ],
                ),
            ],
          ),
          if (match.image case final image?)
            ClipRRect(
              borderRadius: BorderRadius.circular(CampusGap.medium),
              child: AspectRatio(aspectRatio: 16 / 9, child: AnimePosterImage(url: image.toString())),
            ),
        ],
      ),
    );
  }
}
