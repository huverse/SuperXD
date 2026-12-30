import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:superxd/domain/anime_subtitle_parser.dart';
import 'package:superxd/domain/campus_log.dart';
import 'package:superxd/theme/campus_glass_controls.dart';
import 'package:superxd/theme/campus_icons.dart';
import 'package:superxd/theme/campus_loading.dart';
import 'package:superxd/theme/campus_palette.dart';
import 'package:superxd/theme/campus_section_header.dart';
import 'package:superxd/theme/campus_setting_row.dart';
import 'package:superxd/theme/campus_theme.dart';
import 'package:superxd/theme/campus_tokens.dart';
import 'package:superxd/theme/campus_transitions.dart';
import 'package:superxd/theme/dot_separated_text.dart';
import 'package:superxd/toolbox/cinema/anime/danmaku/anime_danmaku_engine.dart';
import 'package:superxd/toolbox/cinema/anime/player/anime_player_args.dart';
import 'package:superxd/toolbox/cinema/anime/player/anime_player_options.dart';
import 'package:superxd/toolbox/cinema/anime/player/anime_player_overlays.dart';
import 'package:superxd/toolbox/cinema/cinema_engine.dart';

AnimeSubtitleTrack _parse(Uint8List bytes) => AnimeSubtitleParser.parse(utf8.decode(bytes));

void _log(String action, Object error, StackTrace stack) {
  campusLog('[AnimeSubtitle] action=$action errorType=${error.runtimeType}\n$stack');
}

enum _Source { embedded, attached, local, imported, off }

/// 每路媒体一份，首帧前接管内核的字幕流。除线路或离线附属外，只保留最后一次成功导入的外挂。
class AnimeSubtitleController extends ChangeNotifier {
  AnimeSubtitleController({required this.clock, required this.engine, this.sidecar}) {
    if (engine.capabilities.subtitleText) {
      _source = _Source.embedded;
      _subscription = engine.takeSubtitleText().listen(
        (text) {
          if (_disposed || _embedded == text) return;
          _embedded = text;
          if (_source == _Source.embedded) notifyListeners();
        },
        onError: (Object error, StackTrace stack) {
          _log('embedded', error, stack);
          if (_disposed) return;
          _embedded = '';
          notifyListeners();
        },
      );
    }
  }

  final AnimeMediaClock clock;
  final CinemaEngine engine;
  final AnimePlayerSidecar? Function()? sidecar;
  AnimePlayerSidecar? _loadedSidecar;
  Completer<void>? _reading;
  final _avoid = ValueNotifier(0.0);
  StreamSubscription<String>? _subscription;
  final _external = <_Source, AnimeSubtitleTrack>{};
  _Source _source = _Source.off;
  String _embedded = '';
  String? _selected;
  int _offsetMs = 0, _revision = 0;
  bool _disposed = false, _disabled = false;
  double _fontSize = CampusFontSize.dialogTitle, _stroke = 2, _bottom = .08, _background = 0;

  ValueListenable<double> get avoidBottomFraction => _avoid;
  int get offsetMs => _offsetMs;
  bool get hasExternalTrack => _external.isNotEmpty;
  AnimeSubtitleTrack? get _track => _external[_source];

  /// 仅限同集交接。保留已解析的外挂，旧内核的内嵌轨编号不能跨源使用。
  Future<void> restoreFrom(AnimeSubtitleController old) async {
    if (_disposed || identical(this, old)) return;
    _fontSize = old._fontSize;
    _stroke = old._stroke;
    _bottom = old._bottom;
    _background = old._background;
    _offsetMs = old.offsetMs;
    // 手动导入可以随同集交接，已缓存但未选中的线路字幕也必须核对媒体租约。
    _external.addAll(old._external);
    if (identical(old._loadedSidecar, sidecar?.call())) {
      _loadedSidecar = old._loadedSidecar;
    } else {
      _external.remove(_Source.attached);
    }
    if (_external[old._source] case final track?) {
      await _useExternal(track, ++_revision, old._source, origin: _loadedSidecar);
    } else if (old._disabled) {
      await selectEmbedded(null);
    } else if (_offsetMs != 0) {
      await setOffsetMs(_offsetMs);
    } else {
      notifyListeners();
    }
  }

  void _cancelReading() {
    _reading?.complete();
    _reading = null;
  }

  Future<void> loadSidecar({bool automatic = false}) async {
    final read = sidecar?.call();
    if (_disposed || read == null || _reading != null || automatic && (_disabled || hasExternalTrack)) return;
    final revision = ++_revision;
    final stop = _reading = Completer<void>();
    notifyListeners();
    try {
      final bytes = await read(stop.future, automatic: automatic);
      if (bytes != null) await _decode(bytes, revision, _Source.attached, origin: read);
    } catch (_) {
      if (!_disposed && revision == _revision) rethrow;
    } finally {
      if (_reading == stop) {
        _reading = null;
        if (!_disposed) notifyListeners();
      }
    }
  }

  Future<void> loadFile(String path) async {
    _cancelReading();
    final revision = ++_revision;
    final bytes = await readAnimeSidecar(path, AnimeSubtitleParser.maxBytes);
    await _decode(bytes, revision, _Source.local);
  }

  Future<void> _import(bool Function()? isCurrent) async {
    _cancelReading();
    final revision = ++_revision;
    final bytes = await pickAnimeSidecar(AnimeSubtitleParser.maxBytes);
    if (bytes != null && isCurrent?.call() != false) await _decode(bytes, revision, _Source.imported);
  }

  Future<void> _decode(Uint8List bytes, int revision, _Source source, {AnimePlayerSidecar? origin}) async {
    if (_disposed || revision != _revision) return;
    final track = bytes.length < 64 * 1024 ? _parse(bytes) : await compute(_parse, bytes);
    await _useExternal(track, revision, source, origin: origin);
  }

  @visibleForTesting
  Future<void> loadText(String text) async =>
      _useExternal(AnimeSubtitleParser.parse(text), ++_revision, _Source.imported);

  Future<void> _selectExternal(_Source source) {
    _cancelReading();
    return _useExternal(_external[source]!, ++_revision, source, origin: _loadedSidecar);
  }

  Future<void> _useExternal(
    AnimeSubtitleTrack track,
    int revision,
    _Source source, {
    AnimePlayerSidecar? origin,
  }) async {
    if (_disposed || revision != _revision) return;
    if (track.cues.isEmpty) throw const FormatException('没有有效字幕');
    if (engine.capabilities.subtitleTracks) await engine.selectSubtitleTrack(null);
    if (_disposed || revision != _revision) return;
    _external[source] = track..offsetMs = _offsetMs;
    if (source == _Source.attached) _loadedSidecar = origin;
    _source = source;
    _disabled = false;
    _embedded = '';
    _selected = null;
    notifyListeners();
  }

  Future<void> selectEmbedded(String? id) async {
    if (_disposed) return;
    _cancelReading();
    final revision = ++_revision;
    if (id != null && engine.capabilities.subtitleText) {
      await engine.setSubtitleDelay(Duration(milliseconds: _offsetMs));
    }
    if (_disposed || revision != _revision) return;
    final previous = _embedded;
    if (_source != _Source.embedded || _selected != id) _embedded = '';
    try {
      if (engine.capabilities.subtitleTracks) await engine.selectSubtitleTrack(id);
    } catch (_) {
      if (!_disposed && revision == _revision) {
        _embedded = previous;
        notifyListeners();
      }
      rethrow;
    }
    if (_disposed || revision != _revision) return;
    _source = id == null ? _Source.off : _Source.embedded;
    _disabled = id == null;
    if (id == null) _embedded = '';
    _selected = id;
    notifyListeners();
  }

  Future<void> setOffsetMs(int value) async {
    if (_disposed) return;
    final next = value.clamp(-30000, 30000);
    if (_source == _Source.embedded && engine.capabilities.subtitleText) {
      await engine.setSubtitleDelay(Duration(milliseconds: next));
      if (_disposed) return;
    }
    _offsetMs = next;
    _track?.offsetMs = next;
    notifyListeners();
  }

  void setStyle({double? fontSize, double? stroke, double? bottom, double? background}) {
    if (_disposed) return;
    _fontSize = (fontSize ?? _fontSize).clamp(CampusFontSize.secondary, 48.0);
    _stroke = (stroke ?? _stroke).clamp(0.0, 4.0);
    _bottom = (bottom ?? _bottom).clamp(0.0, .8);
    _background = (background ?? _background).clamp(0.0, 1.0);
    notifyListeners();
  }

  Widget overlay() => _SubtitleOverlay(key: ObjectKey(this), controller: this);

  Widget panel({bool Function()? isCurrent}) =>
      _SubtitlePanel(key: ObjectKey(this), controller: this, isCurrent: isCurrent);

  Future<void> show(BuildContext context, {bool Function()? isCurrent}) => showAnimePlayerSheet<void>(
    context: context,
    builder: (context) => CampusSheetPanel(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: CampusGap.large),
            child: Row(
              children: [
                Expanded(child: Text('字幕', style: Theme.of(context).textTheme.titleLarge)),
                IconButton(
                  tooltip: '关闭面板',
                  onPressed: () => Navigator.pop(context),
                  icon: const CampusIcon(CampusIcons.close),
                ),
              ],
            ),
          ),
          Flexible(child: panel(isCurrent: isCurrent)),
        ],
      ),
    ),
  );

  @override
  void dispose() {
    _disposed = true;
    _cancelReading();
    unawaited(_subscription?.cancel().catchError((Object error, StackTrace stack) => _log('cancel', error, stack)));
    _avoid.dispose();
    super.dispose();
  }
}

class _SubtitleOverlay extends StatefulWidget {
  const _SubtitleOverlay({super.key, required this.controller});
  final AnimeSubtitleController controller;

  @override
  State<_SubtitleOverlay> createState() => _SubtitleOverlayState();
}

class _SubtitleOverlayState extends State<_SubtitleOverlay> {
  AnimeSubtitleController get _controller => widget.controller;
  final _watch = Stopwatch()..start();
  Timer? _wake;
  int _wakeAt = 0;
  final _caption = GlobalKey();
  List<AnimeSubtitleCue>? _last;
  String _text = '';

  @override
  void initState() {
    super.initState();
    _controller.addListener(_changed);
    _controller.clock.addListener(_sample);
    _changed();
  }

  @override
  void dispose() {
    _controller.removeListener(_changed);
    _controller.clock.removeListener(_sample);
    _wake?.cancel();
    super.dispose();
  }

  void _changed() {
    _last = null;
    _sample();
    setState(() {});
  }

  // 仅在下一句开始或当前字幕结束时唤醒。对时、拖动或变速后允许提前唤醒，
  // 回调会按媒体时钟重新取样，正常的播放器位置回报无需反复销毁定时器。
  void _schedule(AnimeSubtitleTrack track, Duration position, List<AnimeSubtitleCue> active) {
    final time = position.inMilliseconds - track.offsetMs;
    var lo = 0, hi = track.cues.length;
    while (lo < hi) {
      final mid = (lo + hi) ~/ 2;
      if (track.cues[mid].startMs <= time) {
        lo = mid + 1;
      } else {
        hi = mid;
      }
    }
    int? next = lo < track.cues.length ? track.cues[lo].startMs : null;
    for (final cue in active.take(12)) {
      if (next == null || cue.endMs < next) next = cue.endMs;
    }
    if (next == null) {
      _wake?.cancel();
      return;
    }
    final remaining = (next + track.offsetMs) * 1000 - position.inMicroseconds;
    final delay = (remaining / _controller.clock.playbackRate / 1000).ceil();
    final target = _watch.elapsedMilliseconds + delay;
    if ((_wake?.isActive ?? false) && _wakeAt <= target + 1) return;
    _wake?.cancel();
    _wakeAt = target;
    _wake = Timer(Duration(milliseconds: delay), _sample);
  }

  void _sample() {
    final c = _controller;
    final track = c._track;
    final running = !c._disposed && track != null && c.clock.advancing;
    if (!running) _wake?.cancel();
    if (c._disposed) return;
    String next;
    if (track != null) {
      final position = c.clock.position;
      final active = track.activeAt(position);
      if (running) _schedule(track, position, active);
      if (identical(active, _last)) return;
      _last = active;
      // 文件上限远大于单帧可读量，限制病态重叠和超长正文的布局开销。
      next = active.take(12).map((cue) => cue.text).join('\n');
    } else {
      next = c._source == _Source.embedded ? c._embedded : '';
    }
    if (next.length > 2048) next = String.fromCharCodes(next.runes.take(2048));
    if (next != _text) setState(() => _text = next);
  }

  @override
  Widget build(BuildContext context) => IgnorePointer(
    child: RepaintBoundary(
      child: LayoutBuilder(
        builder: (context, constraints) {
          final c = _controller;
          final height = constraints.maxHeight;
          final bottom = height * c._bottom;
          // 实测换行和双语合排后的高度，横竖屏、字号和位置变化时重新计算。
          WidgetsBinding.instance.addPostFrameCallback((_) {
            if (!mounted || c._disposed) return;
            final size = _caption.currentContext?.size;
            c._avoid.value = size == null || height <= 0
                ? 0
                : ((bottom + size.height + c._stroke + CampusGap.tight) / height).clamp(0.0, 1.0);
          });
          if (_text.isEmpty || !height.isFinite || height <= 0) return const SizedBox.shrink();
          final style = TextStyle(
            fontSize: c._fontSize,
            height: 1.25,
            fontWeight: FontWeight.w600,
            color: Colors.white,
            decoration: TextDecoration.none,
          );
          Widget line(TextStyle style) => Text(
            _text,
            textAlign: TextAlign.center,
            textScaler: TextScaler.noScaling,
            style: style,
            overflow: TextOverflow.clip,
          );
          return Padding(
            padding: EdgeInsets.fromLTRB(CampusGap.medium, 0, CampusGap.medium, bottom),
            child: Align(
              alignment: Alignment.bottomCenter,
              child: Container(
                key: _caption,
                padding: c._background == 0
                    ? null
                    : const EdgeInsets.symmetric(horizontal: CampusGap.small, vertical: CampusGap.tight),
                decoration: c._background == 0
                    ? null
                    : BoxDecoration(
                        color: Colors.black.withValues(alpha: c._background),
                        borderRadius: BorderRadius.circular(CampusGap.small),
                      ),
                child: Stack(
                  children: [
                    if (c._stroke > 0)
                      ExcludeSemantics(
                        child: line(
                          style.copyWith(
                            foreground: Paint()
                              ..color = Colors.black
                              ..style = PaintingStyle.stroke
                              ..strokeWidth = c._stroke
                              ..strokeJoin = StrokeJoin.round,
                          ),
                        ),
                      ),
                    line(style),
                  ],
                ),
              ),
            ),
          );
        },
      ),
    ),
  );
}

class _SubtitlePanel extends StatefulWidget {
  const _SubtitlePanel({super.key, required this.controller, this.isCurrent});
  final AnimeSubtitleController controller;
  final bool Function()? isCurrent;

  @override
  State<_SubtitlePanel> createState() => _SubtitlePanelState();
}

class _SubtitlePanelState extends State<_SubtitlePanel> with AnimePlayerPanelWait {
  AnimeSubtitleController get _controller => widget.controller;
  bool get _current => mounted && !_controller._disposed && widget.isCurrent?.call() != false;
  late final _offset = TextEditingController(text: '${_controller.offsetMs}');
  List<CinemaTrack> _tracks = const [];
  bool _busy = false, _importing = false, _loading = false, _failed = false;

  @override
  void initState() {
    super.initState();
    _controller.addListener(_changed);
    if (_controller.engine.capabilities.subtitleTracks) unawaited(_enumerate());
  }

  void _changed() {
    if (mounted) setState(() {});
  }

  Future<void> _enumerate() async {
    if (!_current || _loading) return;
    setState(() {
      _loading = true;
      _failed = false;
    });
    try {
      final tracks = await waitForNative(_controller.engine.subtitleTracks());
      if (!_current || tracks == null) return;
      _tracks = tracks;
      if (_controller._source == _Source.embedded) {
        _controller._selected = tracks.where((t) => t.selected).firstOrNull?.id;
      }
    } catch (error, stack) {
      _log('tracks', error, stack);
      if (_current) _failed = true;
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  @override
  void dispose() {
    _controller.removeListener(_changed);
    _offset.dispose();
    super.dispose();
  }

  Future<void> _run(Future<void> Function() action, {bool importing = false}) async {
    if (_busy || !_current) return;
    setState(() {
      _busy = true;
      _importing = importing;
    });
    try {
      await action();
    } catch (error, stack) {
      _log(importing ? 'import' : 'change', error, stack);
      if (mounted && _current) showCampusToast(context, importing ? '选择 4 MiB 以内的 UTF-8 字幕' : '字幕设置未生效');
    } finally {
      if (mounted) {
        _offset.text = '${_controller.offsetMs}';
        setState(() {
          _busy = false;
          _importing = false;
        });
      }
    }
  }

  void _applyOffset([int? ms]) {
    final value = ms ?? int.tryParse(_offset.text.trim());
    if (value == null) {
      showCampusToast(context, '输入整数毫秒');
      return;
    }
    unawaited(_run(() => _controller.setOffsetMs(value)));
  }

  Widget _slider(String label, double value, double min, double max, int divisions, ValueChanged<double> change) => Row(
    children: [
      Expanded(
        child: Text(
          label,
          style: Theme.of(context).textTheme.bodyMedium?.copyWith(fontFeatures: const [FontFeature.tabularFigures()]),
        ),
      ),
      Expanded(
        flex: 2,
        child: CampusSlider(
          label: label,
          value: ((value - min) / (max - min)).clamp(0.0, 1.0),
          onChanged: !_current
              ? null
              : (fraction) {
                  if (_current) change(min + (fraction * divisions).round() * (max - min) / divisions);
                },
        ),
      ),
    ],
  );

  Widget _option({
    required String label,
    String? description,
    required IconData icon,
    required bool selected,
    required Future<void> Function() change,
  }) => Semantics(
    selected: selected,
    child: CampusSettingRow(
      title: label,
      subtitle: description,
      icon: icon,
      trailing: selected
          ? CampusIcon(CampusIcons.success, color: CampusPalette.of(context).accentText)
          : const SizedBox.shrink(),
      onTap: _busy || _loading || !_current ? null : () => _run(change),
    ),
  );

  Widget _external(_Source source, AnimeSubtitleTrack track) {
    final format = track.format == AnimeSubtitleFormat.webVtt ? 'VTT' : track.format.name.toUpperCase();
    return _option(
      label: switch (source) {
        _Source.attached => '线路附带',
        _Source.local => '离线字幕',
        _ => '本机文件',
      },
      description: '外挂 $format · ${track.cues.length} 条',
      icon: source == _Source.attached ? CampusIcons.route : CampusIcons.terms,
      selected: _controller._source == source,
      change: () => _controller._selectExternal(source),
    );
  }

  @override
  Widget build(BuildContext context) {
    final c = _controller;
    final busy = _busy || _loading || !_current;
    final hasTracks = c.engine.capabilities.subtitleTracks || c.hasExternalTrack;
    return SingleChildScrollView(
      primary: false,
      padding: const EdgeInsets.all(CampusGap.large),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: [
          if (c.engine.capabilities.audioTracks)
            AnimePlayerTracks(player: c.engine, audio: true, multipleOnly: true, isCurrent: () => _current),
          if (hasTracks)
            CampusSettingGroup(
              rows: [
                _option(
                  label: '关闭字幕',
                  icon: CampusIcons.eyeClosed,
                  selected:
                      c._source == _Source.off || c._selected == null && c._track == null && !_loading && !_failed,
                  change: () => c.selectEmbedded(null),
                ),
                if (_loading) const CampusSettingRow(icon: CampusIcons.captions, title: '正在读取内封字幕', busy: true),
                if (_failed)
                  CampusSettingRow(icon: CampusIcons.sync, title: '重新读取内封字幕', onTap: _busy ? null : _enumerate),
                for (final track in _tracks)
                  _option(
                    label: track.label,
                    description: '内封',
                    icon: CampusIcons.captions,
                    selected: c._source == _Source.embedded && c._selected == track.id,
                    change: () => c.selectEmbedded(track.id),
                  ),
                for (final source in const [_Source.attached, _Source.local, _Source.imported])
                  if (c._external[source] case final track?) _external(source, track),
              ],
            ),
          if (hasTracks) const SizedBox(height: CampusGap.medium),
          Wrap(
            spacing: CampusGap.small,
            runSpacing: CampusGap.small,
            children: [
              if (c.sidecar?.call() != null && c._loadedSidecar == null)
                OutlinedButton(
                  onPressed: busy || c._reading != null ? null : () => _run(() => c.loadSidecar()),
                  child: CampusBusyContent(
                    busy: c._reading != null,
                    label: '读取线路字幕',
                    busyLabel: '正在读取',
                    icon: const CampusIcon(CampusIcons.download),
                  ),
                ),
              OutlinedButton(
                onPressed: busy ? null : () => _run(() => c._import(widget.isCurrent), importing: true),
                child: CampusBusyContent(
                  busy: _importing,
                  label: '导入字幕',
                  busyLabel: '正在导入',
                  icon: const CampusIcon(CampusIcons.installFile),
                ),
              ),
            ],
          ),
          const SizedBox(height: CampusGap.small),
          DotSeparatedText(
            'SRT · VTT · ASS · SSA',
            style: Theme.of(context).textTheme.bodyMedium?.copyWith(color: CampusPalette.of(context).onSurfaceVariant),
          ),
          if (c.hasExternalTrack || _tracks.isNotEmpty) ...[
            const CampusSectionHeader(title: '字幕样式'),
            _slider(
              '字号 ${c._fontSize.round()}',
              c._fontSize,
              CampusFontSize.secondary,
              48,
              34,
              (v) => c.setStyle(fontSize: v),
            ),
            _slider('底距 ${(c._bottom * 100).round()}%', c._bottom, 0, .8, 80, (v) => c.setStyle(bottom: v)),
            _slider('描边 ${c._stroke.toStringAsFixed(1)}', c._stroke, 0, 4, 8, (v) => c.setStyle(stroke: v)),
            _slider('背景 ${(c._background * 100).round()}%', c._background, 0, 1, 20, (v) => c.setStyle(background: v)),
            const CampusSectionHeader(title: '时间偏移'),
            SizedBox(height: campusFieldGap(context)),
            TextField(
              controller: _offset,
              enabled: !busy,
              keyboardType: const TextInputType.numberWithOptions(signed: true),
              onSubmitted: (_) => _applyOffset(),
              decoration: InputDecoration(
                labelText: '延后毫秒',
                suffixIcon: IconButton(
                  tooltip: '应用偏移',
                  onPressed: busy ? null : _applyOffset,
                  icon: const CampusIcon(CampusIcons.check),
                ),
              ),
            ),
            const SizedBox(height: CampusGap.small),
            Wrap(
              spacing: CampusGap.small,
              runSpacing: CampusGap.small,
              children: [
                TextButton.icon(
                  onPressed: busy ? null : () => _applyOffset(c.offsetMs - 100),
                  icon: const CampusIcon(CampusIcons.operatorSubtract),
                  label: const Text('提前 100 毫秒'),
                ),
                TextButton.icon(
                  onPressed: busy ? null : () => _applyOffset(c.offsetMs + 100),
                  icon: const CampusIcon(CampusIcons.operatorAdd),
                  label: const Text('延后 100 毫秒'),
                ),
                IconButton(
                  tooltip: '偏移归零',
                  onPressed: busy ? null : () => _applyOffset(0),
                  icon: const CampusIcon(CampusIcons.restore),
                ),
              ],
            ),
          ],
        ],
      ),
    );
  }
}
