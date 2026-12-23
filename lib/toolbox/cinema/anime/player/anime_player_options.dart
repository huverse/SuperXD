import 'dart:async';
import 'dart:typed_data';

import 'package:flutter/foundation.dart' show ValueListenable;
import 'package:flutter/material.dart';

import 'package:superxd/domain/campus_log.dart';
import 'package:superxd/theme/campus_glass_controls.dart';
import 'package:superxd/theme/campus_icons.dart';
import 'package:superxd/theme/campus_loading.dart';
import 'package:superxd/theme/campus_tokens.dart';
import 'package:superxd/theme/campus_transitions.dart';
import 'package:superxd/toolbox/cinema/anime/player/anime_ohos_media_engine.dart';
import 'package:superxd/toolbox/cinema/anime/player/anime_shader_assets.dart';
import 'package:superxd/toolbox/cinema/cinema_engine.dart';
import 'package:superxd/toolbox/cinema/cinema_poster.dart';

Future<void> showAnimePlayerOptions(
  BuildContext context, {
  required CinemaEngine player,
  required AnimeShaderPreset preset,
  required Future<bool> Function(AnimeShaderPreset) onPreset,
  required ValueChanged<CinemaEngineKind> onEngine,
  required ValueChanged<Duration?> onSleep,
  required DateTime? sleepUntil,
  ValueListenable<AnimeShaderPreset>? activePreset,
  Future<void> Function()? onExternal,
  Future<void> Function()? onCast,
  Future<bool> Function(Uint8List png)? savePng,
}) async {
  final kind = await showCampusSheet<CinemaEngineKind>(
    context: context,
    builder: (_) => _Options(
      player: player,
      preset: preset,
      activePreset: activePreset,
      onPreset: onPreset,
      onSleep: onSleep,
      sleepUntil: sleepUntil,
      onExternal: onExternal,
      onCast: onCast,
      savePng: savePng,
    ),
  );
  if (context.mounted && kind != null) onEngine(kind);
}

class _Options extends StatefulWidget {
  const _Options({
    required this.player,
    required this.preset,
    required this.activePreset,
    required this.onPreset,
    required this.onSleep,
    required this.sleepUntil,
    required this.onExternal,
    required this.onCast,
    required this.savePng,
  });

  final CinemaEngine player;
  final AnimeShaderPreset preset;
  final ValueListenable<AnimeShaderPreset>? activePreset;
  final Future<bool> Function(AnimeShaderPreset) onPreset;
  final ValueChanged<Duration?> onSleep;
  final DateTime? sleepUntil;
  final Future<void> Function()? onExternal, onCast;
  final Future<bool> Function(Uint8List png)? savePng;

  @override
  State<_Options> createState() => _OptionsState();
}

enum _Action { preset, audio, video, capture, save, external }

class _OptionsState extends State<_Options> {
  CinemaEngine get _player => widget.player;
  late AnimeShaderPreset _preset = widget.preset;
  final _tracks = <_Action, List<CinemaTrack>?>{};
  _Action? _busy;
  MemoryImage? _preview;
  bool _saved = false;

  @override
  void initState() {
    super.initState();
    final supports = _player.capabilities;
    if (supports.audioTracks) unawaited(_read(_Action.audio));
    if (supports.videoTracks) unawaited(_read(_Action.video));
  }

  @override
  void dispose() {
    _clearPreview();
    super.dispose();
  }

  void _clearPreview() {
    final preview = _preview;
    _preview = null;
    _saved = false;
    // 退出预览时同步移除 Flutter 图片缓存里的截图。
    if (preview != null) imageCache.evict(preview);
  }

  Future<void> _read(_Action kind) async {
    List<CinemaTrack>? items;
    try {
      items = await (kind == _Action.video ? _player.videoTracks() : _player.audioTracks());
    } catch (error, stack) {
      campusLog('[AnimePlayer] action=read_${kind.name} errorType=${error.runtimeType}\n$stack');
    }
    if (mounted) setState(() => _tracks[kind] = items);
  }

  Future<void> _run(_Action action, Future<void> Function() operation) async {
    if (_busy != null) return;
    setState(() => _busy = action);
    try {
      await operation();
    } catch (error, stack) {
      campusLog('[AnimePlayer] action=${action.name} errorType=${error.runtimeType}\n$stack');
      if (mounted) showCampusToast(context, '操作失败，请重试');
    } finally {
      if (mounted) setState(() => _busy = null);
    }
  }

  Future<void> _capture() => _run(_Action.capture, () async {
    final bytes = await _player.capturePng();
    if (!mounted) return;
    if (bytes == null || bytes.isEmpty) {
      showCampusToast(context, '未能截取画面');
      return;
    }
    setState(() => _preview = MemoryImage(bytes));
  });

  Future<void> _save() => _run(_Action.save, () async {
    final saved = await widget.savePng!(_preview!.bytes);
    if (!mounted) return;
    setState(() => _saved = saved);
    if (!saved) showCampusToast(context, '截图保存失败');
  });

  Future<void> _changePreset(AnimeShaderPreset preset) => _run(_Action.preset, () async {
    final applied = await widget.onPreset(preset);
    if (mounted && widget.activePreset == null) _preset = applied ? preset : AnimeShaderPreset.off;
  });

  // mpv 可能在命令成功后才报告编译错误。已接入状态时以播放页回退后的档位为准。
  Widget _shaderSection(AnimeShaderPreset active) => _section('Anime4K', [
    for (final preset in AnimeShaderPreset.values)
      _button(preset.label, CampusIcons.parse, () => _changePreset(preset), selected: active == preset),
  ], action: _Action.preset);

  void _selectTrack(_Action kind, String? id) {
    unawaited(_run(kind, () async {
      if (kind == _Action.video) {
        await _player.selectVideoTrack(id);
      } else {
        await _player.selectAudioTrack(id!);
      }
      if (mounted) await _read(kind);
    }));
  }

  void _sleep(int? minutes) {
    Navigator.pop(context);
    widget.onSleep(minutes == null ? null : Duration(minutes: minutes));
  }

  Widget _button(String label, IconData icon, VoidCallback? tap, {bool selected = false, bool loading = false}) =>
      CampusGlassChip(
        label: label,
        selected: selected,
        leading: loading ? const CampusLoader(size: 18) : CampusIcon(icon, size: 18),
        onSelected: _busy == null && tap != null ? (select) {
          if (select && _busy == null && ModalRoute.isCurrentOf(context) == true) tap();
        } : null,
      );

  Widget _section(String title, List<Widget> children, {_Action? action}) => Padding(
    padding: const EdgeInsets.only(top: CampusGap.medium),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      spacing: CampusGap.tight,
      children: [
        Row(
          children: [
            Expanded(child: Text(title, style: Theme.of(context).textTheme.titleMedium)),
            if (action != null && action == _busy) const CampusLoader(size: 18),
          ],
        ),
        Wrap(spacing: CampusGap.small, runSpacing: CampusGap.tight, children: children),
      ],
    ),
  );

  Widget _trackSection(_Action kind) {
    final video = kind == _Action.video;
    final tracks = _tracks[kind];
    final icon = video ? CampusIcons.video : CampusIcons.audio;
    return _section(video ? '清晰度' : '音轨', [
      if (!_tracks.containsKey(kind))
        const CampusLoader(size: 24)
      else if (tracks == null)
        _button('重新读取', CampusIcons.sync, () => _run(kind, () => _read(kind)))
      else if (tracks.isEmpty)
        Text(video ? '自动' : '默认')
      else ...[
        if (video)
          _button('自动', CampusIcons.sync, () => _selectTrack(kind, null),
              selected: !tracks.any((track) => track.selected)),
        for (final track in tracks)
          _button(track.label.characters.take(64).toString(), icon,
              () => _selectTrack(kind, track.id), selected: track.selected),
      ],
    ], action: kind);
  }

  Widget _details() {
    final state = _player.state;
    return _section('视频详情', [
      if (!cinemaSupportsMpv) Text(_player.kind.label),
      if (state.width != null && state.height != null) Text('${state.width} × ${state.height}'),
      if (state.duration > Duration.zero) Text('片长 ${formatCinemaDuration(state.duration)}'),
      if (state.buffer > Duration.zero) Text('缓冲至 ${formatCinemaDuration(state.buffer)}'),
      Text('${state.rate}×'),
    ]);
  }

  Widget _timer() {
    final remaining = widget.sleepUntil?.difference(DateTime.now().toUtc());
    final timed = remaining != null && remaining > Duration.zero;
    return _section(timed ? '定时关闭（剩余 ${formatCinemaDuration(remaining)}）' : '定时关闭', [
      if (timed) _button('取消定时', CampusIcons.close, () => _sleep(null)),
      for (final minutes in [15, 30, 60, 90])
        _button('$minutes 分钟', CampusIcons.timer, () => _sleep(minutes)),
    ]);
  }

  Widget _options() {
    final capabilities = _player.capabilities;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text('播放设置', style: Theme.of(context).textTheme.titleLarge),
        if (widget.onCast case final cast?)
          _section('设备', [
            _button('投屏 / 外播', CampusIcons.swapDevice, () => _run(_Action.external, cast),
                loading: _busy == _Action.external),
          ]),
        if (_player case final AnimeOhosMediaEngine engine)
          ValueListenableBuilder<AnimeResolutionState>(
            valueListenable: engine.resolution,
            builder: (_, state, _) => _section('系统硬件超分（AVPlayer API 18+）', [
              if (!state.supported)
                const Text('当前设备或视频不支持')
              else
                for (final enabled in [true, false])
                  _button(enabled ? '开启' : '关闭', CampusIcons.parse,
                      () => _run(_Action.preset, () => engine.setSuperResolution(enabled)),
                      selected: state.enabled == enabled),
            ], action: _Action.preset),
          ),
        if (cinemaSupportsMpv) ...[
          _section('播放内核', [
            for (final kind in cinemaAvailableEngines)
              _button(kind.label, CampusIcons.cinema, () => Navigator.pop(context, kind), selected: kind == _player.kind),
          ]),
          if (_player.kind != CinemaEngineKind.mpv)
            _section('Anime4K', [
              _button('切至 mpv 启用超分', CampusIcons.parse, () => Navigator.pop(context, CinemaEngineKind.mpv)),
            ])
          else if (capabilities.shaders)
            if (widget.activePreset case final active?)
              ValueListenableBuilder<AnimeShaderPreset>(
                valueListenable: active,
                builder: (_, current, _) => _shaderSection(current),
              )
            else
              _shaderSection(_preset),
        ],
        if (capabilities.videoTracks) _trackSection(_Action.video),
        if (capabilities.audioTracks) _trackSection(_Action.audio),
        if (widget.sleepUntil == null)
          _timer()
        else
          StreamBuilder<int>(
            stream: Stream.periodic(const Duration(seconds: 1), (i) => i),
            builder: (_, _) => _timer(),
          ),
        _details(),
        if (capabilities.capture || widget.onExternal != null)
          Padding(
            padding: const EdgeInsets.only(top: CampusGap.large),
            child: Wrap(
              spacing: CampusGap.small,
              runSpacing: CampusGap.tight,
              children: [
                if (capabilities.capture)
                  _button('截图', CampusIcons.camera, _capture, loading: _busy == _Action.capture),
                if (widget.onExternal case final open?)
                  _button('外部播放', CampusIcons.open, () => _run(_Action.external, open), loading: _busy == _Action.external),
              ],
            ),
          ),
      ],
    );
  }

  Widget _screenshot(MemoryImage preview) => Column(
    spacing: CampusGap.medium,
    children: [
      Image(
        image: preview,
        height: MediaQuery.sizeOf(context).height * .35,
        fit: BoxFit.contain,
        semanticLabel: '截图预览',
        errorBuilder: (_, _, _) => const Text('无法预览截图'),
      ),
      Wrap(
        spacing: CampusGap.small,
        runSpacing: CampusGap.tight,
        children: [
          _button('返回设置', CampusIcons.back, () => setState(_clearPreview)),
          if (widget.savePng != null)
            _button(_saved ? '已保存' : '保存截图', CampusIcons.download, _saved ? null : _save,
                selected: _saved, loading: _busy == _Action.save),
        ],
      ),
    ],
  );

  @override
  Widget build(BuildContext context) => CampusSheetPanel(
    child: SingleChildScrollView(
      key: ValueKey(_preview != null),
      padding: const EdgeInsets.fromLTRB(CampusGap.large, 0, CampusGap.large, CampusGap.section),
      child: _preview == null ? _options() : _screenshot(_preview!),
    ),
  );
}
