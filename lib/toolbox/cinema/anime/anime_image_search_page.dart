import 'dart:async';
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:image_picker/image_picker.dart';
import 'package:path_provider/path_provider.dart';

import 'package:superxd/domain/anime_catalog.dart';
import 'package:superxd/domain/anime_models.dart';
import 'package:superxd/domain/campus_http.dart';
import 'package:superxd/domain/campus_log.dart';
import 'package:superxd/domain/manga_remote_models.dart' show validMangaDnsHost, validMangaHttpAuthority;
import 'package:superxd/theme/campus_glass_button.dart';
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
import 'package:superxd/toolbox/cinema/anime/anime_ui_kit.dart';
import 'package:superxd/toolbox/cinema/cinema_engine.dart';
import 'package:superxd/toolbox/cinema/cinema_poster.dart';
import 'package:superxd/toolbox/toolbox_models.dart';
import 'package:superxd/toolbox/toolbox_url.dart';

class AnimeImageSearchPage extends StatefulWidget {
  const AnimeImageSearchPage({super.key, required this.service, required this.onOpen, this.previewClient});

  final AnimeService service;
  final void Function(BuildContext, AnimeSubject) onOpen;
  // 仅测试注入。截图与片段共用预览传输，不经过识别端口和封面磁盘缓存。
  @visibleForTesting
  final CampusHttp? previewClient;

  @override
  State<AnimeImageSearchPage> createState() => _AnimeImageSearchPageState();
}

const _maxImageBytes = 25 << 20;

// 链接方式沿用网关约定，确认后发送用户填写的原链接。每跳校验目标，直连另查实际对端。
Uri _publicUri(String raw) {
  const invalid = FormatException();
  if (raw.length > 8192 || raw.contains(RegExp(r'[\s\\#\x00-\x1f\x7f]')) || !validMangaHttpAuthority(raw)) {
    throw invalid;
  }
  final uri = toolboxPublicUrl(raw, httpsOnly: true, anyPort: true);
  if (uri.port < 1 || uri.port > 65535) throw invalid;
  if (InternetAddress.tryParse(uri.host) == null &&
      (!validMangaDnsHost(uri.host) ||
          const {'lan', 'home', 'arpa', 'localdomain'}.contains(uri.host.split('.').last))) {
    throw invalid;
  }
  return uri;
}

Future<Uint8List> _fetch(AnimeImageSearchPage page, String address, Completer<void> cancel, {bool clip = false}) async {
  var uri = _publicUri(address);
  final generation = page.service.dataGeneration;
  void checkAccess() {
    if (cancel.isCompleted || generation != page.service.dataGeneration) {
      throw const AnimeCatalogFailure(AnimeGatewayError.cancelled);
    }
    if (page.service.ports.detail?.browseAllowed != true) throw const AnimeCatalogFailure(AnimeGatewayError.denied);
  }

  final client = page.previewClient ?? CampusHttp.publicOnly('AnimeImage');
  final watch = Stopwatch()..start();
  try {
    for (var hop = 0; hop < 5; hop++) {
      checkAccess();
      final remaining = const Duration(seconds: 15) - watch.elapsed;
      if (remaining <= Duration.zero) throw TimeoutException('预览超时');
      final response = await client.send(
        'GET',
        uri,
        timeout: remaining,
        limit: clip ? 16 << 20 : _maxImageBytes,
        followRedirects: false,
        cancel: cancel.future,
        logUri: Uri(path: clip ? '/clip' : '/preview'),
      );
      checkAccess();
      if (response.statusCode == 200) return response.bodyBytes;
      final next = response.headers['location'];
      if (!response.isRedirect || next == null || next.contains(RegExp(r'[\s\\#]'))) break;
      uri = _publicUri(uri.resolve(next).toString());
    }
    throw const AnimeCatalogFailure(AnimeGatewayError.http);
  } finally {
    if (page.previewClient == null) client.close();
  }
}

// 只解第一帧。用户截图不进 Flutter 图片缓存，换图或退页即释放原图和解码后的画面。
Future<ui.Image> _decode(Uint8List bytes) async {
  final buffer = await ui.ImmutableBuffer.fromUint8List(bytes);
  ui.ImageDescriptor? descriptor;
  ui.Codec? codec;
  try {
    descriptor = await ui.ImageDescriptor.encoded(buffer);
    final (width, height) = (descriptor.width, descriptor.height);
    if (width * height > 16 * 1024 * 1024) throw const AnimeCatalogFailure(AnimeGatewayError.tooLarge);
    final scale = math.min(1, 1280 / math.max(width, height));
    codec = await descriptor.instantiateCodec(
      targetWidth: math.max(1, (width * scale).round()),
      targetHeight: math.max(1, (height * scale).round()),
    );
    return (await codec.getNextFrame()).image;
  } finally {
    codec?.dispose();
    descriptor?.dispose();
    buffer.dispose();
  }
}

enum _Input { gallery, camera, url }

typedef _Photo = ({ui.Image image, Uint8List bytes, String? url});

class _AnimeImageSearchPageState extends State<AnimeImageSearchPage> {
  final _url = TextEditingController();
  final _feedback = GlobalKey();
  _Input? _loading;
  Completer<void>? _cancel;
  String? _error;
  bool _denied = false;
  bool _byLink = false;
  bool _expanded = false;
  Timer? _countdown;
  int _wait = 0;
  // 无截图时选图，有截图时等待确认，只有识别成功后才切到结果。
  _Photo? _photo;
  List<AnimeImageMatch>? _matches;

  @override
  void dispose() {
    _reset();
    _url.dispose();
    super.dispose();
  }

  void _abort() {
    _cancel?.complete();
    _cancel = null;
    _loading = null;
  }

  void _reset() {
    _abort();
    _photo?.image.dispose();
    _photo = null;
    _matches = null;
    _error = null;
    _expanded = _byLink = _denied = false;
    _countdown?.cancel();
    _wait = 0;
    _url.clear();
  }

  void _finish(Completer<void> cancel) {
    if (!mounted || cancel.isCompleted) return;
    setState(() {
      _loading = null;
      _cancel = null;
    });
    if (_error == null) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      final target = _feedback.currentContext;
      if (target != null && mounted && ModalRoute.isCurrentOf(context) == true) {
        Scrollable.ensureVisible(target, alignmentPolicy: ScrollPositionAlignmentPolicy.keepVisibleAtEnd);
      }
    });
  }

  Future<Uint8List?> _pick(_Input input) async {
    final pick = widget.service.pickImage;
    if (pick == null) return null;
    final picked = await pick(
      source: input == _Input.gallery ? ImageSource.gallery : ImageSource.camera,
      maxSide: 1280,
      quality: 95,
    );
    if (picked == null) return null;
    try {
      if (!mounted || _cancel == null) return null;
      final file = File(picked.path);
      if (await file.length() > _maxImageBytes) throw const AnimeCatalogFailure(AnimeGatewayError.tooLarge);
      return await file.readAsBytes();
    } finally {
      // 预览和重试只持有内存副本。读取失败、用户已离开也归还系统选图副本。
      await picked.discard();
    }
  }

  Future<void> _choose(_Input input) async {
    if (_cancel != null || _photo != null) return;
    FocusScope.of(context).unfocus();
    final cancel = Completer<void>();
    setState(() {
      _cancel = cancel;
      _loading = input;
      _error = null;
    });
    final url = input == _Input.url ? _url.text.trim() : null;
    try {
      final bytes = url == null ? await _pick(input) : await _fetch(widget, url, cancel);
      if (bytes == null || cancel.isCompleted || !mounted) return;
      final image = await _decode(bytes);
      if (cancel.isCompleted || !mounted || ModalRoute.isCurrentOf(context) != true) {
        image.dispose();
        return;
      }
      _photo = (image: image, bytes: bytes, url: url);
      _url.clear();
    } catch (error, stack) {
      if (cancel.isCompleted) return;
      if (error is! FormatException && error is! ToolboxException) _log(input.name, error, stack);
      _error = switch (error) {
        ToolboxException() || FormatException() when url != null => '输入公网 HTTPS 图片链接',
        CampusHttpPrivateAddress() => '图片地址未连接到公网',
        SocketException() || TimeoutException() when url != null => '网络异常，检查连接后重试',
        CampusHttpTooLarge() || AnimeCatalogFailure(code: AnimeGatewayError.tooLarge) => '图片太大，换一张试试',
        AnimeCatalogFailure(code: AnimeGatewayError.denied) => '联网设置已关闭动漫浏览',
        _ => '无法预览，检查图片后再试',
      };
    } finally {
      _finish(cancel);
    }
  }

  // 唯一发送入口。选图、键盘提交、取消和倒计时结束都不会调用识别端口。
  Future<void> _recognize() async {
    final photo = _photo;
    final port = widget.service.ports.images;
    if (_cancel != null ||
        photo == null ||
        port == null ||
        _matches != null ||
        _wait > 0 ||
        ModalRoute.isCurrentOf(context) != true) {
      return;
    }
    final cancel = Completer<void>();
    setState(() {
      _cancel = cancel;
      _error = null;
      _denied = false;
    });
    try {
      final matches = switch (photo.url) {
        final url? => await port.searchByImageUrl(url, cancel: cancel.future),
        null => await port.searchByImageBytes(photo.bytes, cancel: cancel.future),
      };
      if (cancel.isCompleted || !mounted) return;
      // 同分沿用来源顺序，避免重排相邻时间点。
      final ordered = matches.indexed.toList()
        ..sort((a, b) {
          final order = b.$2.similarity.compareTo(a.$2.similarity);
          return order == 0 ? a.$1.compareTo(b.$1) : order;
        });
      _matches = [for (final entry in ordered) entry.$2];
    } catch (error, stack) {
      if (cancel.isCompleted) return;
      _log('recognize', error, stack);
      _denied = error is AnimeCatalogFailure && error.code == AnimeGatewayError.denied;
      _error = switch (error) {
        AnimeCatalogFailure(code: AnimeGatewayError.tooLarge) => '图片太大，换一张试试',
        AnimeCatalogFailure(code: AnimeGatewayError.quotaExceeded) => '今天的识别次数用完了',
        AnimeCatalogFailure(code: AnimeGatewayError.rateLimited) => '识别太频繁，稍后再试',
        AnimeCatalogFailure(code: AnimeGatewayError.denied) => '联网设置已关闭动漫浏览',
        AnimeCatalogFailure(code: AnimeGatewayError.network || AnimeGatewayError.timeout) => '网络异常，检查连接后重试',
        AnimeCatalogFailure(code: AnimeGatewayError.cancelled) => null,
        _ => '识别失败，检查图片后再试',
      };
      if (error
          case AnimeCatalogFailure(
            code: AnimeGatewayError.rateLimited || AnimeGatewayError.quotaExceeded,
            retryAfter: final delay?,
          )
          when delay > Duration.zero) {
        final seconds = _wait = (delay.inMicroseconds / Duration.microsecondsPerSecond).ceil();
        _countdown = Timer.periodic(const Duration(seconds: 1), (timer) {
          setState(() => _wait = math.max(0, seconds - timer.tick));
          if (_wait == 0) timer.cancel();
        });
      }
    } finally {
      _finish(cancel);
    }
  }

  void _search(String title) {
    final search = AnimeSearchPage(
      service: widget.service,
      initialQuery: title,
      literalTitle: true,
      onOpen: widget.onOpen,
    );
    widget.service.pushPage(context, CampusPageRoute<void>(builder: (_) => search));
  }

  void _clip(Uri uri) {
    widget.service.pushSheet<void>(context, (_) => _ClipPreview(page: widget, uri: uri));
  }

  Widget _message(String error) => Semantics(
    key: _feedback,
    container: true,
    liveRegion: true,
    child: BalancedText(
      error,
      style: Theme.of(context).textTheme.bodyMedium?.copyWith(color: CampusPalette.of(context).danger),
    ),
  );

  Widget _chooseButton(_Input input, IconData icon, String label) {
    final busy = _loading == input;
    final primary = input == _Input.url || (input == _Input.gallery && !_byLink);
    return FilledButton.icon(
      style: primary ? _prominent : null,
      onPressed: _loading == null ? () => _choose(input) : null,
      icon: _icon(icon, busy),
      label: Text(busy ? '读取中' : label),
    );
  }

  Widget _inputs() {
    final note = Theme.of(context).textTheme.bodyMedium;
    final picking = widget.service.pickImage != null;
    final byLink = _byLink || !picking;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      spacing: CampusGap.medium,
      children: [
        CampusSurface(
          child: Column(
            spacing: CampusGap.medium,
            children: [
              CampusIllustratedEmpty.illustration(icon: CampusIcons.scanImage),
              Text('选择动画截图', style: Theme.of(context).textTheme.titleMedium),
              if (picking) ...[
                BalancedText('确认后才会移除定位等元数据，压缩为 JPEG 发送。', style: note, textAlign: TextAlign.center),
                Wrap(
                  spacing: CampusGap.small,
                  runSpacing: CampusGap.small,
                  alignment: WrapAlignment.center,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    _chooseButton(_Input.camera, CampusIcons.camera, '拍照'),
                    _chooseButton(_Input.gallery, CampusIcons.images, '从相册选'),
                  ],
                ),
              ],
              if (!byLink && _error != null) _message(_error!),
            ],
          ),
        ),
        if (widget.service.ports.detail != null && !byLink)
          CampusSettingGroup(
            rows: [
              CampusSettingRow(
                icon: CampusIcons.web,
                title: '用图片链接',
                onTap: _loading == null ? () => setState(() => _byLink = true) : null,
              ),
            ],
          )
        else if (widget.service.ports.detail != null)
          CampusSurface(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                BalancedText('先从原网站取图预览。不要填写私密链接。', style: note),
                SizedBox(height: campusFieldGap(context)),
                TextField(
                  controller: _url,
                  autofocus: _byLink,
                  enabled: _loading == null,
                  keyboardType: TextInputType.url,
                  textInputAction: TextInputAction.done,
                  autocorrect: false,
                  enableSuggestions: false,
                  onSubmitted: (_) => _choose(_Input.url),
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
                    if (_loading == _Input.url)
                      _cancelButton()
                    else
                      CampusPasteButton(enabled: _loading == null, onPasted: (value) => _url.text = value.trim()),
                    _chooseButton(_Input.url, CampusIcons.eye, '预览图片'),
                  ],
                ),
                if (_error case final error?) _message(error),
              ],
            ),
          ),
      ],
    );
  }

  Widget _cancelButton() => FilledButton.icon(
    icon: const CampusIcon(CampusIcons.stop),
    label: const Text('取消'),
    onPressed: () => setState(_abort),
  );

  Widget _changeButton() => FilledButton.icon(
    icon: const CampusIcon(CampusIcons.swapDevice),
    label: const Text('换一张'),
    onPressed: () => setState(_reset),
  );

  Widget _preview(_Photo photo) {
    final sending = _cancel != null;
    final text = Theme.of(context).textTheme;
    final button = sending
        ? '识别中'
        : _wait > 0
        ? '$_wait 秒后重试'
        : _denied
        ? '仅这次识别'
        : '开始识别';
    return CampusSurface(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        spacing: CampusGap.medium,
        children: [
          _screenshot(photo.image),
          Text('你的截图  ${animeBytes(photo.bytes.length)}', style: text.titleMedium),
          BalancedText(
            photo.url == null ? '开始识别即同意将去除定位等元数据的 JPEG 缩略图发给 trace.moe。' : '开始识别即同意将完整图片链接和参数发给 trace.moe。',
            style: text.bodyMedium,
          ),
          if (_error case final error?) _message(error),
          Wrap(
            spacing: CampusGap.small,
            runSpacing: CampusGap.small,
            alignment: WrapAlignment.end,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              if (sending) _cancelButton() else _changeButton(),
              FilledButton.icon(
                style: _prominent,
                icon: _icon(CampusIcons.scanImage, sending),
                onPressed: sending || _wait > 0 ? null : _recognize,
                label: Text(button),
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _results(_Photo photo, List<AnimeImageMatch> matches, EdgeInsets padding) {
    final count = matches.takeWhile((row) => !row.lowConfidence).length;
    final low = matches.length - count;
    final toggle = low == 0 ? null : count + 1;
    return ListView.builder(
      key: const ValueKey('results'),
      padding: padding,
      itemCount: matches.isEmpty ? 2 : 1 + count + (low > 0 ? 1 : 0) + (_expanded ? low : 0),
      itemBuilder: (context, index) {
        if (index == 0) {
          return Padding(
            padding: const EdgeInsets.only(bottom: CampusGap.medium),
            child: Row(
              spacing: CampusGap.medium,
              children: [
                SizedBox(width: 88, child: _screenshot(photo.image)),
                Expanded(
                  child: Semantics(
                    container: true,
                    header: true,
                    liveRegion: true,
                    child: Text(
                      matches.isEmpty ? '没认出来' : '匹配结果',
                      semanticsLabel: matches.isEmpty ? null : '匹配结果，共 ${matches.length} 条',
                      style: Theme.of(context).textTheme.titleMedium,
                    ),
                  ),
                ),
              ],
            ),
          );
        }
        if (matches.isEmpty) {
          return CampusActivityEmpty(icon: CampusIcons.scanImage, title: '换一张没有字幕和黑边的截图', action: _changeButton());
        }
        if (index == toggle) {
          return Padding(
            padding: const EdgeInsets.only(bottom: CampusGap.medium),
            child: Semantics(
              expanded: _expanded,
              child: CampusSettingGroup(
                rows: [
                  CampusSettingRow(
                    title: '可能不准的 $low 个结果',
                    icon: CampusIcons.warning,
                    trailing: CampusIcon(_expanded ? CampusIcons.collapse : CampusIcons.expand),
                    onTap: () => setState(() => _expanded = !_expanded),
                  ),
                ],
              ),
            ),
          );
        }
        final match = matches[index - (toggle != null && index > toggle ? 2 : 1)];
        return _MatchCard(
          key: ObjectKey(match),
          match: match,
          service: widget.service,
          onSearch: _search,
          onOpen: widget.onOpen,
          onClip: _clip,
        );
      },
    );
  }

  @override
  Widget build(BuildContext context) {
    final photo = _photo;
    final results = _matches;
    final ports = widget.service.ports;
    final available = ports.images != null && (widget.service.pickImage != null || ports.detail != null);
    final padding = campusScrollPadding(context, const EdgeInsets.all(CampusGap.large));
    return PopScope<void>(
      onPopInvokedWithResult: (popped, _) {
        // 退出动画开始即撤回授权，不能等到页面销毁才阻止上传。
        if (popped) _abort();
      },
      child: Scaffold(
        appBar: CampusModuleBar(
          title: const Text('以图搜番'),
          actions: [
            if (results != null && results.isNotEmpty)
              CampusGlassCircleButton(
                size: 44,
                label: '换一张',
                icon: const CampusIcon(CampusIcons.swapDevice),
                onPressed: () => setState(_reset),
              ),
          ],
        ),
        body: CampusScrollFade(
          child: SafeArea(
            bottom: false,
            child: AnimePosterScope(
              detail: widget.service.ports.detail,
              automatic: widget.service.ports.browse,
              child: AnimeContent(
                width: AnimeWidth.list,
                child: !available
                    ? const CampusActivityEmpty(icon: CampusIcons.scanImage, title: '当前工作区未接入以图搜番')
                    : results != null && photo != null
                    ? _results(photo, results, padding)
                    : SingleChildScrollView(
                        key: ValueKey(photo == null),
                        padding: padding,
                        child: photo == null ? _inputs() : _preview(photo),
                      ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

final _prominent = campusProminent.copyWith(minimumSize: const WidgetStatePropertyAll(Size(40, 52)));

Widget _icon(IconData icon, bool busy) =>
    busy ? CampusProgressRing(size: 24, child: CampusIcon(icon, size: 16)) : CampusIcon(icon, size: 20);

Widget _screenshot(ui.Image image) => Semantics(
  label: '截图预览',
  image: true,
  child: ClipRRect(
    borderRadius: BorderRadius.circular(CampusGap.medium),
    child: AspectRatio(
      aspectRatio: 16 / 9,
      child: RawImage(image: image, fit: BoxFit.contain),
    ),
  ),
);

void _log(String action, Object error, StackTrace stack) {
  campusLog('[AnimeImage] action=$action errorType=${error.runtimeType}\n$stack');
}

class _MatchCard extends StatefulWidget {
  const _MatchCard({
    super.key,
    required this.match,
    required this.service,
    required this.onSearch,
    required this.onOpen,
    required this.onClip,
  });

  final AnimeImageMatch match;
  final AnimeService service;
  final ValueChanged<String> onSearch;
  final void Function(BuildContext, AnimeSubject) onOpen;
  final ValueChanged<Uri> onClip;

  @override
  State<_MatchCard> createState() => _MatchCardState();
}

class _MatchCardState extends State<_MatchCard> {
  Completer<void>? _cancel;
  AnimeImageMatch get _match => widget.match;

  @override
  void dispose() {
    _cancel?.complete();
    super.dispose();
  }

  String get _position {
    String clock(double seconds) => formatCinemaDuration(Duration(seconds: seconds.floor()));
    final start = _match.from;
    final end = _match.to;
    return [
      if (_match.episodes.isNotEmpty) '第 ${_match.episodes.join('、')} 集',
      if (start != null) end != null && end > start ? '${clock(start)}–${clock(end)}' : clock(start),
    ].join(' · ');
  }

  // trace.moe 给的是 AniList 编号。只有片名唯一精确命中才直达 Bangumi 详情。
  Future<void> _detail() async {
    final browse = widget.service.ports.browse;
    final title = _match.title.trim();
    if (browse == null || _cancel != null) return;
    final cancel = Completer<void>();
    setState(() => _cancel = cancel);
    try {
      final page = await browse.searchSubjects(
        title,
        structured: AnimeBangumiSearchQuery.structured(keyword: title),
        cancel: cancel.future,
      );
      if (!mounted || ModalRoute.isCurrentOf(context) != true) return;
      final exact = page.items.where(
        (item) => item.title == title || item.titleCn == title || item.aliases.contains(title),
      );
      if (exact.length == 1 && !page.hasMore) {
        widget.onOpen(context, exact.single);
      } else if (page.items.isEmpty) {
        showCampusToast(context, '番剧库没有找到这部番');
      } else {
        final choice = await widget.service.pushSheet<AnimeSubject>(
          context,
          (context) => CampusSheetPanel(
            child: ListView.builder(
              shrinkWrap: true,
              itemCount: page.items.length + 1,
              itemBuilder: (context, index) {
                if (index == 0) {
                  return Padding(
                    padding: const EdgeInsets.all(CampusGap.large),
                    child: Text('选择对应番剧', style: Theme.of(context).textTheme.titleMedium),
                  );
                }
                final item = page.items[index - 1];
                return CampusSettingRow(
                  icon: CampusIcons.video,
                  title: item.displayTitle,
                  subtitle: item.airDate?.year.toString(),
                  onTap: () => Navigator.pop(context, item),
                );
              },
            ),
          ),
        );
        if (mounted && choice != null) widget.onOpen(context, choice);
      }
    } catch (error, stack) {
      if (!mounted) return;
      _log('detail', error, stack);
      showCampusToast(context, '暂时无法查询番剧资料');
    } finally {
      if (mounted) setState(() => _cancel = null);
    }
  }

  @override
  Widget build(BuildContext context) {
    final colors = CampusPalette.of(context);
    final text = Theme.of(context).textTheme;
    final note = text.bodyMedium?.copyWith(fontFeatures: const [FontFeature.tabularFigures()]);
    final title = _match.title.trim();
    final position = _position;
    // 截到千分位，避免把低于 87% 的匹配四舍五入成 87.0%。
    final percent = (_match.similarity * 1000).floor() / 10;
    return CampusSurface(
      onTap: title.isEmpty || _cancel != null ? null : () => widget.onSearch(title),
      margin: const EdgeInsets.only(bottom: CampusGap.medium),
      padding: const EdgeInsets.all(CampusGap.medium),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        spacing: CampusGap.small,
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            spacing: CampusGap.small,
            children: [
              if (_match.image case final image?)
                ClipRRect(
                  borderRadius: BorderRadius.circular(CampusGap.medium),
                  child: SizedBox(
                    width: 128,
                    height: 72,
                    child: AnimePosterImage(url: image.toString(), placeholderIcon: CampusIcons.image),
                  ),
                ),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  spacing: CampusGap.tight,
                  children: [
                    Row(
                      spacing: CampusGap.tight,
                      children: [
                        Expanded(
                          child: Text(
                            title.isEmpty ? '未知番剧' : title,
                            maxLines: 2,
                            overflow: TextOverflow.ellipsis,
                            style: text.titleMedium,
                          ),
                        ),
                        if (title.isNotEmpty)
                          CampusIcon(CampusIcons.search, size: 18, color: colors.primary, semanticLabel: '搜索番剧'),
                      ],
                    ),
                    if (position.isNotEmpty) DotSeparatedText(position, style: note),
                    Text(
                      '相似度 ${percent.toStringAsFixed(1)}%',
                      style: _match.lowConfidence ? note?.copyWith(color: colors.attentionText) : note,
                    ),
                  ],
                ),
              ),
            ],
          ),
          Wrap(
            spacing: CampusGap.small,
            runSpacing: CampusGap.small,
            children: [
              if (_match.videoUrl case final video? when widget.service.ports.detail != null)
                FilledButton.icon(
                  onPressed: () => widget.onClip(video),
                  icon: const CampusIcon(CampusIcons.resume, size: 20),
                  label: const Text('预览片段'),
                ),
              if (title.isNotEmpty && widget.service.ports.browse != null)
                FilledButton.icon(
                  onPressed: _cancel == null ? _detail : null,
                  icon: _icon(CampusIcons.next, _cancel != null),
                  label: const Text('详情'),
                ),
            ],
          ),
        ],
      ),
    );
  }
}

class _ClipPreview extends StatefulWidget {
  const _ClipPreview({required this.page, required this.uri});

  final AnimeImageSearchPage page;
  final Uri uri;

  @override
  State<_ClipPreview> createState() => _ClipPreviewState();
}

class _ClipPreviewState extends State<_ClipPreview> {
  final _cancel = Completer<void>();
  late final Future<void> _opening;
  Directory? _temp;
  CinemaEngine? _player;
  bool _failed = false;

  @override
  void initState() {
    super.initState();
    _opening = _open();
  }

  Future<void> _open() async {
    try {
      final bytes = await _fetch(widget.page, widget.uri.toString(), _cancel, clip: true);
      if (_cancel.isCompleted) return;
      // 仅把短 MP4 文件交给播放器。拒绝播放列表，避免让内核按未校验的地址继续取流。
      if (bytes.length < 12 || String.fromCharCodes(bytes, 4, 8) != 'ftyp') throw const FormatException();
      final temp = _temp = await (await getTemporaryDirectory()).createTemp('anime_clip_');
      if (_cancel.isCompleted) return;
      final file = await File('${temp.path}/preview.mp4').writeAsBytes(bytes);
      if (_cancel.isCompleted) return;
      final player = _player = createAnimeCinemaEngine(cinemaDefaultEngine);
      await player.setVolume(0).timeout(const Duration(seconds: 5));
      if (_cancel.isCompleted) return;
      if (widget.page.service.ports.detail?.browseAllowed != true) {
        throw const AnimeCatalogFailure(AnimeGatewayError.denied);
      }
      await Future.any<void>([player.openLocal(file.path), _cancel.future]).timeout(const Duration(seconds: 10));
      if (mounted && !_cancel.isCompleted) setState(() {});
    } catch (error, stack) {
      if (_cancel.isCompleted) return;
      _log('clip', error, stack);
      if (mounted) setState(() => _failed = true);
      await _release();
    }
  }

  Future<void> _release() async {
    final temp = _temp;
    final player = _player;
    _player = null;
    _temp = null;
    try {
      await player?.dispose().timeout(const Duration(seconds: 5));
    } catch (error, stack) {
      _log('dispose_clip', error, stack);
    }
    try {
      await temp?.delete(recursive: true);
    } catch (error, stack) {
      _log('discard_clip', error, stack);
    }
  }

  @override
  void dispose() {
    if (!_cancel.isCompleted) _cancel.complete();
    unawaited(_opening.then((_) => _release()));
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => PopScope<void>(
    onPopInvokedWithResult: (popped, _) {
      if (popped && !_cancel.isCompleted) _cancel.complete();
    },
    child: CampusSheetPanel(
      child: SingleChildScrollView(
        padding: const EdgeInsets.symmetric(horizontal: CampusGap.large),
        child: AnimeContent(
          width: AnimeWidth.list,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Row(
                spacing: CampusGap.small,
                children: [
                  const CampusIcon(CampusIcons.mute),
                  Expanded(child: Text('静音预览', style: Theme.of(context).textTheme.titleMedium)),
                  IconButton(
                    tooltip: '关闭预览',
                    icon: const CampusIcon(CampusIcons.close),
                    onPressed: () => Navigator.pop(context),
                  ),
                ],
              ),
              Padding(
                padding: const EdgeInsets.only(bottom: CampusGap.large),
                child: ClipRRect(
                  borderRadius: BorderRadius.circular(CampusGap.medium),
                  child: AspectRatio(
                    aspectRatio: 16 / 9,
                    child: _failed
                        ? const Center(child: Text('无法预览这段视频'))
                        : _player?.view(fit: BoxFit.contain) ??
                              const Center(child: CampusProgressRing(size: 36, child: CampusIcon(CampusIcons.video))),
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    ),
  );
}
