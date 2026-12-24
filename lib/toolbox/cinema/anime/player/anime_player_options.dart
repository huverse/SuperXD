import 'dart:async';

import 'package:flutter/foundation.dart' show ValueListenable;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'package:superxd/domain/anime_models.dart' show AnimeDefault;
import 'package:superxd/domain/campus_log.dart';
import 'package:superxd/theme/campus_field_table.dart';
import 'package:superxd/theme/campus_glass_controls.dart';
import 'package:superxd/theme/campus_icons.dart';
import 'package:superxd/theme/campus_loading.dart';
import 'package:superxd/theme/campus_theme.dart';
import 'package:superxd/theme/campus_tokens.dart';
import 'package:superxd/theme/campus_transitions.dart';
import 'package:superxd/toolbox/cinema/anime/anime_ui_kit.dart' show AnimeContent, AnimeWidth;
import 'package:superxd/toolbox/cinema/anime/player/anime_ohos_media_engine.dart';
import 'package:superxd/toolbox/cinema/anime/player/anime_player_args.dart' show AnimePlayerRequest;
import 'package:superxd/toolbox/cinema/anime/player/anime_player_controls.dart' show AnimePlayerGestures;
import 'package:superxd/toolbox/cinema/anime/player/anime_shader_assets.dart';
import 'package:superxd/toolbox/cinema/cinema_engine.dart';
import 'package:superxd/toolbox/cinema/cinema_player_controls.dart' show CinemaFit, cinemaSpeedLabel, cinemaSpeeds;
import 'package:superxd/toolbox/cinema/cinema_poster.dart';

/// 只从类型确定的字段组装诊断。尤其不能复制内核原文、媒体地址、轨道名称或来源标识。
final class AnimePlayerDiagnostics {
  AnimePlayerDiagnostics._(this._rows, this._sourceNumber);

  final List<(String, String)> _rows;
  final int? _sourceNumber;

  // [人工决策-2026-12-24 17:20:00] 仅显示网关观测到的阶段、主机和 HTTP 状态，不从原始错误中取地址。
  static List<(String, String)> _upstream(AnimePlayerRequest? request) {
    if (request == null) return const [];
    final (:stage, :host, :status) = request;
    return [
      if (const {'清单', '视频流', '分片', '密钥'}.contains(stage)) ('阶段', stage),
      if (RegExp(r'^[a-zA-Z0-9.:-]{1,253}$').hasMatch(host)) ('主机', host),
      if (status == null) ('HTTP', '未收到响应') else if (status >= 100 && status <= 599) ('HTTP', status.toString()),
    ];
  }

  static String failure(AnimePlayerRequest? request) =>
      ['这条线路打不开', for (final (label, value) in _upstream(request)) label == 'HTTP' ? 'HTTP $value' : value].join(' · ');

  factory AnimePlayerDiagnostics.capture(
    CinemaEngine player, {
    int? sourceNumber,
    bool? hardwareDecoding,
    AnimePlayerRequest? request,
  }) {
    final state = player.state;
    final buffered = state.buffer - state.position;
    final rate = player.inputRate;
    return AnimePlayerDiagnostics._([
      if (state.width case final width? when width > 0)
        if (state.height case final height? when height > 0) ('分辨率', '$width × $height'),
      ('内核', player.kind.label),
      if (hardwareDecoding != null) ('硬解', hardwareDecoding ? '是' : '否'),
      if (state.buffer > Duration.zero)
        ('缓冲', '${(buffered.isNegative ? 0.0 : buffered.inMilliseconds / 1000).toStringAsFixed(1)} 秒'),
      if (rate != null && rate >= 0) ('下载速率', '${(rate / 1024).toStringAsFixed(1)} KiB/s'),
      ..._upstream(request),
    ], sourceNumber);
  }

  String get text => [
    if (_sourceNumber case final number? when number > 0) '番源 $number',
    for (final (label, value) in _rows) '$label $value',
  ].join('\n');

  // mpv 报告当前使用的解码器。未知值不推断是否硬解，也不向界面透传原文。
  static bool? hardwareDecoding(String description) {
    final name = RegExp(r'^engine=mpv hwdec=([a-z0-9-]+)(?: |$)').firstMatch(description)?[1];
    return switch (name) {
      'mediacodec' || 'mediacodec-copy' || 'videotoolbox' || 'videotoolbox-copy' => true,
      'no' => false,
      _ => null,
    };
  }
}

Future<void> showAnimePlayerOptions(
  BuildContext context, {
  required CinemaEngine player,
  required AnimeShaderPreset preset,
  required Future<bool> Function(AnimeShaderPreset) onPreset,
  required ValueChanged<CinemaEngineKind> onEngine,
  required ValueChanged<Duration?> onSleep,
  required DateTime? sleepUntil,
  ValueListenable<AnimeShaderPreset>? activePreset,
  VoidCallback? onSleepAtEnd,
  bool sleepAtEnd = false,
  int? sourceNumber,
  AnimePlayerRequest? Function()? lastRequest,
  VoidCallback? onSyncplay,
  VoidCallback? onOpEd,
  VoidCallback? onReload,
  bool? autoNext,
  Future<bool> Function(bool)? onAutoNext,
  CinemaFit? fit,
  ValueChanged<CinemaFit>? onFit,
  Future<void> Function(double)? onRate,
  bool? mirrored,
  ValueChanged<bool>? onMirror,
  Future<void> Function()? onExternal,
  Future<void> Function()? onCast,
  Future<bool> Function(Uint8List png)? savePng,
}) async {
  final action = await showCampusSheet<VoidCallback>(
    context: context,
    builder: (sheet) => CampusSheetPanel(
      child: AnimePlayerOptionsPanel(
        showTitle: true,
        player: player,
        preset: preset,
        activePreset: activePreset,
        onPreset: onPreset,
        onEngine: (kind) => Navigator.pop<VoidCallback>(sheet, () => onEngine(kind)),
        onSleep: (duration) => Navigator.pop<VoidCallback>(sheet, () => onSleep(duration)),
        sleepUntil: sleepUntil,
        onSleepAtEnd: onSleepAtEnd == null ? null : () => Navigator.pop(sheet, onSleepAtEnd),
        sleepAtEnd: sleepAtEnd,
        sourceNumber: sourceNumber,
        lastRequest: lastRequest,
        onSyncplay: onSyncplay == null ? null : () => Navigator.pop(sheet, onSyncplay),
        onOpEd: onOpEd == null ? null : () => Navigator.pop(sheet, onOpEd),
        onReload: onReload == null ? null : () => Navigator.pop(sheet, onReload),
        autoNext: autoNext,
        onAutoNext: onAutoNext,
        fit: fit,
        onFit: onFit,
        onRate: onRate,
        mirrored: mirrored,
        onMirror: onMirror,
        onExternal: onExternal,
        onCast: onCast,
        savePng: savePng,
      ),
    ),
  );
  if (context.mounted) action?.call();
}

/// 竖屏弹层和全屏抽屉共用。面板只转交操作，不负责收起承载它的路由。
class AnimePlayerOptionsPanel extends StatefulWidget {
  const AnimePlayerOptionsPanel({
    super.key,
    required this.player,
    required this.preset,
    required this.onPreset,
    required this.onEngine,
    required this.onSleep,
    required this.sleepUntil,
    this.onSleepAtEnd,
    this.sleepAtEnd = false,
    this.sourceNumber,
    this.lastRequest,
    this.onSyncplay,
    this.onOpEd,
    this.onReload,
    this.autoNext,
    this.onAutoNext,
    this.filterHlsAds,
    this.onFilterHlsAds,
    this.fit,
    this.onFit,
    this.onRate,
    this.mirrored,
    this.onMirror,
    this.gestures,
    this.onGestures,
    this.onSuperResolution,
    this.rotationLocked = true,
    this.onRotationLock,
    this.showTitle = false,
    this.activePreset,
    this.onExternal,
    this.onCast,
    this.savePng,
  });

  final CinemaEngine player;
  final bool showTitle, sleepAtEnd, rotationLocked;
  final ValueListenable<AnimePlayerGestures>? gestures;
  final Future<void> Function(AnimePlayerGestures)? onGestures;
  final Future<void> Function(bool)? onSuperResolution;
  final Future<void> Function(bool)? onRotationLock;
  final int? sourceNumber;
  final AnimePlayerRequest? Function()? lastRequest;
  final AnimeShaderPreset preset;
  final ValueListenable<AnimeShaderPreset>? activePreset;
  final Future<bool> Function(AnimeShaderPreset) onPreset;
  final ValueChanged<CinemaEngineKind> onEngine;
  final ValueChanged<Duration?> onSleep;
  final DateTime? sleepUntil;
  final VoidCallback? onSleepAtEnd, onSyncplay, onOpEd, onReload;
  final bool? autoNext, mirrored, filterHlsAds;
  final Future<bool> Function(bool)? onAutoNext, onFilterHlsAds;
  final CinemaFit? fit;
  final ValueChanged<CinemaFit>? onFit;
  final Future<void> Function(double)? onRate;
  final ValueChanged<bool>? onMirror;
  final Future<void> Function()? onExternal, onCast;
  final Future<bool> Function(Uint8List png)? savePng;

  @override
  State<AnimePlayerOptionsPanel> createState() => _OptionsState();
}

enum _Action {
  preset,
  audio,
  video,
  capture,
  save,
  external,
  copy,
  autoNext,
  filterAds,
  rate,
  rotation,
  holdSpeed,
  doubleTap,
  volumeOnLeft,
}

class _OptionsState extends State<AnimePlayerOptionsPanel> {
  CinemaEngine get _player => widget.player;
  late AnimeShaderPreset _preset = widget.preset;
  late bool? _autoNext = widget.autoNext, _mirrored = widget.mirrored;
  late bool? _filterHlsAds = widget.filterHlsAds;
  late CinemaFit? _fit = widget.fit;
  bool? _hardwareDecoding;
  final _tracks = <_Action, List<CinemaTrack>?>{};
  final _ticks = ValueNotifier(0);
  late final Timer _clock;
  _Action? _busy;
  MemoryImage? _preview;
  bool _saved = false;

  @override
  void initState() {
    super.initState();
    _clock = Timer.periodic(const Duration(seconds: 1), (timer) => _ticks.value = timer.tick);
    final supports = _player.capabilities;
    if (supports.audioTracks) unawaited(_read(_Action.audio));
    if (supports.videoTracks) unawaited(_read(_Action.video));
    if (_player.kind == CinemaEngineKind.mpv && _player is CinemaMpvEngine) unawaited(_readDecoder());
  }

  @override
  void didUpdateWidget(AnimePlayerOptionsPanel oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.autoNext != widget.autoNext) _autoNext = widget.autoNext;
    if (oldWidget.filterHlsAds != widget.filterHlsAds) _filterHlsAds = widget.filterHlsAds;
    if (oldWidget.mirrored != widget.mirrored) _mirrored = widget.mirrored;
    if (oldWidget.fit != widget.fit) _fit = widget.fit;
  }

  Future<void> _readDecoder() async {
    try {
      final description = await _player.describe().timeout(const Duration(seconds: 2));
      final value = AnimePlayerDiagnostics.hardwareDecoding(description);
      if (mounted && value != null) setState(() => _hardwareDecoding = value);
    } catch (error, stack) {
      campusLog('[AnimePlayer] action=decoder errorType=${error.runtimeType}\n$stack');
    }
  }

  @override
  void dispose() {
    _clock.cancel();
    _ticks.dispose();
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
      _button(preset.label, () => _changePreset(preset), selected: active == preset),
  ], action: _Action.preset);

  void _selectTrack(_Action kind, String? id) {
    unawaited(
      _run(kind, () async {
        if (kind == _Action.video) {
          await _player.selectVideoTrack(id);
        } else {
          await _player.selectAudioTrack(id!);
        }
        if (mounted) await _read(kind);
      }),
    );
  }

  Future<void> _customSleep() async {
    final field = GlobalKey<FormFieldState<String>>();
    final minutes = await showCampusDialog<int>(
      context: context,
      builder: (dialog) {
        void submit() {
          if (ModalRoute.isCurrentOf(dialog) != true || !field.currentState!.validate()) return;
          Navigator.pop(dialog, int.parse(field.currentState!.value!));
        }

        return CampusGlassDialog(
          title: const Text('自定义定时'),
          scrollable: true,
          content: Padding(
            padding: EdgeInsets.only(top: campusFieldGap(dialog)),
            child: TextFormField(
              key: field,
              autofocus: true,
              keyboardType: TextInputType.number,
              textInputAction: TextInputAction.done,
              inputFormatters: [FilteringTextInputFormatter.digitsOnly],
              decoration: const InputDecoration(labelText: '分钟', errorMaxLines: 2),
              onFieldSubmitted: (_) => submit(),
              validator: (input) {
                final value = int.tryParse(input ?? '');
                return value == null || value < 1 || value > 1440 ? '输入 1 到 1440 分钟' : null;
              },
            ),
          ),
          actions: [
            TextButton.icon(
              onPressed: () => Navigator.pop(dialog),
              icon: const CampusIcon(CampusIcons.close),
              label: const Text('取消'),
            ),
            FilledButton.icon(onPressed: submit, icon: const CampusIcon(CampusIcons.timer), label: const Text('开始定时')),
          ],
        );
      },
    );
    if (minutes != null && mounted && ModalRoute.isCurrentOf(context) == true) {
      widget.onSleep(Duration(minutes: minutes));
    }
  }

  Widget _button(String label, VoidCallback? tap, {IconData? icon, bool selected = false, bool loading = false}) =>
      CampusGlassChip(
        label: label,
        selected: selected,
        leading: loading
            ? const CampusLoader(size: 18)
            : icon == null
            ? null
            : CampusIcon(icon, size: 18),
        onSelected: _busy == null && tap != null
            ? (select) {
                if (select && _busy == null && ModalRoute.isCurrentOf(context) == true) tap();
              }
            : null,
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
    return _section(video ? '清晰度' : '音轨', [
      if (!_tracks.containsKey(kind))
        const CampusLoader(size: 24)
      else if (tracks == null)
        _button('重新读取', () => _run(kind, () => _read(kind)), icon: CampusIcons.sync)
      else if (tracks.isEmpty)
        Text(video ? '自动' : '默认')
      else ...[
        if (video) _button('自动', () => _selectTrack(kind, null), selected: !tracks.any((track) => track.selected)),
        for (final track in tracks)
          _button(
            track.label.characters.take(64).toString(),
            () => _selectTrack(kind, track.id),
            selected: track.selected,
          ),
      ],
    ], action: kind);
  }

  Widget _details() {
    final diagnostics = AnimePlayerDiagnostics.capture(
      _player,
      sourceNumber: widget.sourceNumber,
      request: widget.lastRequest?.call(),
      hardwareDecoding: _hardwareDecoding,
    );
    return _section('视频信息', [
      CampusFieldTable(rows: diagnostics._rows),
      _button(
        '复制诊断',
        () => _run(_Action.copy, () async {
          await Clipboard.setData(ClipboardData(text: diagnostics.text));
          if (mounted) showCampusToast(context, '已复制诊断');
        }),
        icon: CampusIcons.copy,
        loading: _busy == _Action.copy,
      ),
      if (widget.onReload case final reload?) _button('重新载入', reload, icon: CampusIcons.sync),
    ]);
  }

  Widget _timer() {
    final remaining = widget.sleepUntil?.difference(DateTime.now().toUtc());
    final timed = remaining != null && remaining > Duration.zero;
    final active = timed || widget.sleepAtEnd;
    return _section(timed ? '定时关闭（剩余 ${formatCinemaDuration(remaining)}）' : '定时关闭', [
      _button(active ? '取消定时' : '关', () => widget.onSleep(null), icon: CampusIcons.close, selected: !active),
      for (final minutes in [15, 30, 60]) _button('$minutes 分钟', () => widget.onSleep(Duration(minutes: minutes))),
      if (widget.onSleepAtEnd case final end?)
        _button('播完本集', end, icon: CampusIcons.stop, selected: widget.sleepAtEnd),
      _button('自定义分钟', _customSleep, icon: CampusIcons.edit),
    ]);
  }

  Widget _switch(String label, IconData icon, bool value, ValueChanged<bool> onChanged, {bool busy = false}) =>
      CampusSwitchTile(
        contentPadding: EdgeInsets.zero,
        leading: busy ? const CampusLoader(size: 18) : CampusIcon(icon),
        title: Text(label),
        value: value,
        onChanged: (next) {
          if (_busy == null && ModalRoute.isCurrentOf(context) == true) onChanged(next);
        },
      );

  Widget _gestureOptions(ValueListenable<AnimePlayerGestures> settings) => ValueListenableBuilder(
    valueListenable: settings,
    builder: (context, value, _) => Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _section('长按倍速', [
          for (final speed in AnimeDefault.holdSpeeds)
            _button(speed == 0 ? '关' : cinemaSpeedLabel(speed), () {
              _changeGestures(_Action.holdSpeed, (
                volumeOnLeft: value.volumeOnLeft,
                doubleTapPlayback: value.doubleTapPlayback,
                holdSpeed: speed,
              ));
            }, selected: speed == value.holdSpeed),
        ], action: _Action.holdSpeed),
        _switch('双击播放或暂停', CampusIcons.resume, value.doubleTapPlayback, (enabled) {
          _changeGestures(_Action.doubleTap, (
            volumeOnLeft: value.volumeOnLeft,
            doubleTapPlayback: enabled,
            holdSpeed: value.holdSpeed,
          ));
        }, busy: _busy == _Action.doubleTap),
        _switch('左侧音量，右侧亮度', CampusIcons.volume, value.volumeOnLeft, (left) {
          _changeGestures(_Action.volumeOnLeft, (
            volumeOnLeft: left,
            doubleTapPlayback: value.doubleTapPlayback,
            holdSpeed: value.holdSpeed,
          ));
        }, busy: _busy == _Action.volumeOnLeft),
      ],
    ),
  );

  void _changeGestures(_Action action, AnimePlayerGestures gestures) {
    unawaited(_run(action, () => widget.onGestures!(gestures)));
  }

  Widget _options() {
    final capabilities = _player.capabilities;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (widget.showTitle) Text('播放设置', style: Theme.of(context).textTheme.titleLarge),
        if (widget.onCast case final cast?)
          _section('设备', [
            _button(
              '投屏 / 外播',
              () => _run(_Action.external, cast),
              icon: CampusIcons.swapDevice,
              loading: _busy == _Action.external,
            ),
          ]),
        if (_player case final AnimeOhosMediaEngine engine)
          ValueListenableBuilder<AnimeResolutionState>(
            valueListenable: engine.resolution,
            builder: (_, state, _) => !state.supported
                ? const SizedBox.shrink()
                : _section('系统硬件超分', [
                    for (final enabled in [true, false])
                      _button(
                        enabled ? '开启' : '关闭',
                        () => _run(
                          _Action.preset,
                          () => (widget.onSuperResolution ?? engine.setSuperResolution)(enabled),
                        ),
                        selected: state.enabled == enabled,
                      ),
                  ], action: _Action.preset),
          ),
        if (cinemaSupportsMpv) ...[
          _section('播放内核', [
            for (final kind in cinemaAvailableEngines)
              _button(kind.label, () => widget.onEngine(kind), selected: kind == _player.kind),
          ]),
          if (_player.kind != CinemaEngineKind.mpv)
            _section('Anime4K', [
              _button('切至 mpv 启用超分', () => widget.onEngine(CinemaEngineKind.mpv), icon: CampusIcons.parse),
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
        if (widget.onRate case final setRate?)
          _section('倍速', [
            for (final rate in cinemaSpeeds)
              _button(
                cinemaSpeedLabel(rate),
                () => _run(_Action.rate, () => setRate(rate)),
                selected: rate == _player.state.rate,
              ),
          ], action: _Action.rate),
        if (widget.onAutoNext case final save? when _autoNext != null)
          _switch('自动播放下一集', CampusIcons.skipNext, _autoNext!, (next) {
            unawaited(
              _run(_Action.autoNext, () async {
                if (await save(next) && mounted) _autoNext = next;
              }),
            );
          }, busy: _busy == _Action.autoNext),
        if (widget.onFilterHlsAds case final save? when _filterHlsAds != null)
          _switch('过滤 HLS 插播广告', CampusIcons.filter, _filterHlsAds!, (next) {
            unawaited(
              _run(_Action.filterAds, () async {
                final saved = await save(next);
                if (!mounted) return;
                if (saved) _filterHlsAds = next;
                showCampusToast(context, saved ? '下次载入时生效' : '过滤设置未保存');
              }),
            );
          }, busy: _busy == _Action.filterAds),
        if (widget.onOpEd != null || widget.onSyncplay != null)
          _section('播放', [
            if (widget.onOpEd case final edit?) _button('片头片尾', edit, icon: CampusIcons.skipIntro),
            if (widget.onSyncplay case final room?) _button('一起看', room, icon: CampusIcons.switchAccount),
          ]),
        if (widget.sleepUntil == null) _timer() else ListenableBuilder(listenable: _ticks, builder: (_, _) => _timer()),
        if (widget.onFit case final setFit? when _fit != null)
          _section('画面比例', [
            for (final fit in CinemaFit.values)
              _button(fit.label, () {
                setFit(fit);
                setState(() => _fit = fit);
              }, selected: _fit == fit),
          ]),
        if (widget.onMirror case final mirror? when _mirrored != null)
          _switch('画面镜像', CampusIcons.mirror, _mirrored!, (next) {
            mirror(next);
            setState(() => _mirrored = next);
          }),
        if (widget.onRotationLock case final lock?)
          _switch('锁定全屏方向', CampusIcons.lock, widget.rotationLocked, (enabled) {
            unawaited(_run(_Action.rotation, () => lock(enabled)));
          }, busy: _busy == _Action.rotation),
        if (capabilities.videoTracks) _trackSection(_Action.video),
        if (capabilities.audioTracks) _trackSection(_Action.audio),
        if (capabilities.capture || widget.onExternal != null)
          Padding(
            padding: const EdgeInsets.only(top: CampusGap.large),
            child: Wrap(
              spacing: CampusGap.small,
              runSpacing: CampusGap.tight,
              children: [
                if (capabilities.capture)
                  _button('截图', _capture, icon: CampusIcons.camera, loading: _busy == _Action.capture),
                if (widget.onExternal case final open?)
                  _button(
                    '外部播放',
                    () => _run(_Action.external, open),
                    icon: CampusIcons.open,
                    loading: _busy == _Action.external,
                  ),
              ],
            ),
          ),
        if (widget.gestures case final gestures? when widget.onGestures != null) _gestureOptions(gestures),
        ListenableBuilder(listenable: _ticks, builder: (_, _) => _details()),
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
          _button('返回设置', () => setState(_clearPreview), icon: CampusIcons.back),
          if (widget.savePng != null)
            _button(
              _saved ? '已保存' : '保存截图',
              _saved ? null : _save,
              icon: CampusIcons.download,
              selected: _saved,
              loading: _busy == _Action.save,
            ),
        ],
      ),
    ],
  );

  @override
  Widget build(BuildContext context) => AnimeContent(
    width: AnimeWidth.form,
    child: SingleChildScrollView(
      key: ValueKey(_preview != null),
      padding: const EdgeInsets.fromLTRB(CampusGap.large, 0, CampusGap.large, CampusGap.section),
      child: _preview == null ? _options() : _screenshot(_preview!),
    ),
  );
}
