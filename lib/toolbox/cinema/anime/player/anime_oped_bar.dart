import 'dart:async';

import 'package:flutter/material.dart';

import 'package:superxd/domain/anime_models.dart';
import 'package:superxd/domain/anime_workspace_port.dart';
import 'package:superxd/domain/campus_log.dart';
import 'package:superxd/theme/campus_icons.dart';
import 'package:superxd/theme/campus_loading.dart';
import 'package:superxd/theme/campus_segmented.dart';
import 'package:superxd/theme/campus_tokens.dart';
import 'package:superxd/theme/campus_transitions.dart';
import 'package:superxd/toolbox/cinema/anime/player/anime_player_args.dart';
import 'package:superxd/toolbox/cinema/anime/player/anime_player_overlays.dart';
import 'package:superxd/toolbox/cinema/cinema_poster.dart';

/// 工具栏展开时将 OP 紧贴快进钮。撤销和片尾提示留在画面上，不挤占工具栏。
class AnimeOpEdSlot extends InheritedWidget {
  const AnimeOpEdSlot({super.key, required this.inline, this.showIntro = true, required super.child});

  final bool inline, showIntro;

  /// 片尾和撤销在画面中央显示时，让出中央播放键，避免窄屏两处点击区域重叠。
  static Widget unobstructed({required Widget bar, required Widget child}) {
    if (bar case ListenableBuilder(listenable: final AnimeOpEdController controller)) {
      return ListenableBuilder(
        listenable: controller,
        child: child,
        builder: (_, child) {
          final credits = controller._active == _Part.credits && controller.mode != AnimeSkipMode.off;
          return credits || controller._undo != null ? const SizedBox.shrink() : child!;
        },
      );
    }
    return child;
  }

  @override
  bool updateShouldNotify(AnimeOpEdSlot oldWidget) => oldWidget.inline != inline || oldWidget.showIntro != showIntro;
}

enum _Part {
  intro('片头'),
  credits('片尾');

  const _Part(this.label);
  final String label;

  (int?, int?) bounds(AnimeOpEdSegment? segment) => switch (this) {
    intro => (segment?.opStartMs, segment?.opEndMs),
    credits => (segment?.edStartMs, segment?.edEndMs),
  };
}

/// 每次换集或更换剪辑版都重新创建。只向播放器请求跳转，清单和分片保持完整。
class AnimeOpEdController extends ChangeNotifier {
  AnimeOpEdController({
    required this.workspace,
    required this.episode,
    required this.cutKey,
    required this._mode,
    required this.seek,
    this.readPosition,
  });

  final AnimeWorkspacePort workspace;
  final AnimeEpisode episode;
  final String cutKey;
  final Future<void> Function(Duration) seek;
  final Duration Function()? readPosition;

  AnimeSkipMode _mode;
  AnimeSkipMode get mode => _mode;
  AnimeOpEdSegment? _segment;
  bool _disposed = false, _editing = false, _writing = false, _seeking = false;
  bool _loading = false, _ready = false, _playing = false;
  Duration _position = Duration.zero, _duration = Duration.zero;
  _Part? _active;
  final _handled = <_Part>{};
  ({_Part part, Duration from, Duration? manualIntroTarget})? _undo;
  Timer? _expiry;

  Future<void> initialize() async {
    if (_disposed || _loading || _ready) return;
    _loading = true;
    notifyListeners();
    try {
      final saved = await workspace.loadSegment(episode.subjectId, episode.seasonId, cutKey);
      if (_disposed) return;
      _segment = saved;
      _ready = true;
    } catch (error, stack) {
      campusLog('[AnimeOpEd] action=load errorType=${error.runtimeType}\n$stack');
    } finally {
      _loading = false;
      if (!_disposed) _evaluate(refresh: true);
    }
  }

  void update(Duration position, Duration duration, bool playing) {
    if (_disposed) return;
    final changedDuration = (_duration > Duration.zero) != (duration > Duration.zero);
    _position = position;
    _duration = duration;
    _playing = playing;
    _evaluate(refresh: _editing && changedDuration);
  }

  _Part? _partAt(int ms) {
    final segment = _segment;
    if (segment == null) return null;
    final opEnd = segment.opEndMs, edStart = segment.edStartMs;
    if (opEnd != null && edStart != null && opEnd > edStart) return null;
    for (final part in _Part.values) {
      final (start, end) = part.bounds(segment);
      // 可以提前手动跳过片头，但不能提前触发自动跳转或片尾。
      if (start != null &&
          end != null &&
          start >= 0 &&
          start < end &&
          (part == _Part.intro || start <= ms) &&
          ms >= 0 &&
          ms < end &&
          end <= _duration.inMilliseconds) {
        return part;
      }
    }
    return null;
  }

  void _evaluate({bool refresh = false}) {
    final previous = _active;
    _active = _partAt(_position.inMilliseconds);
    final part = _active;
    // 跳转中播放器可能反复报出原位置。撤销后也只给手动按钮，避免循环跳过。
    if (part != null &&
        _mode == AnimeSkipMode.automatic &&
        _playing &&
        _position.inMilliseconds >= part.bounds(_segment).$1! &&
        !_editing &&
        !_seeking &&
        !_writing &&
        !_handled.contains(part)) {
      unawaited(_jump(part, automatic: true));
    } else if (previous != part || refresh) {
      notifyListeners();
    }
  }

  void _forgetUndo() {
    _expiry?.cancel();
    _undo = null;
  }

  Future<void> _jump(_Part part, {bool undo = false, bool automatic = false}) async {
    if (_disposed || _seeking || _editing) return;
    if (_mode == AnimeSkipMode.off && (part != _Part.intro || automatic)) return;
    if (undo ? _undo?.part != part : _active != part) return;
    final from = _position;
    final target = undo ? _undo!.from : Duration(milliseconds: part.bounds(_segment).$2!);
    _handled.add(part);
    _seeking = true;
    if (!undo) _forgetUndo();
    notifyListeners();
    try {
      await seek(target);
      if (_disposed) return;
      _forgetUndo();
      if (!undo) {
        final manualIntro = !automatic && part == _Part.intro;
        _undo = (part: part, from: from, manualIntroTarget: manualIntro ? target : null);
        _expiry = Timer(Duration(seconds: manualIntro ? 2 : 6), () {
          _undo = null;
          notifyListeners();
        });
      }
    } catch (error, stack) {
      campusLog('[AnimeOpEd] action=seek errorType=${error.runtimeType}\n$stack');
    } finally {
      _seeking = false;
      if (!_disposed) notifyListeners();
    }
  }

  Widget bar({bool Function()? canSeek}) => ListenableBuilder(
    listenable: this,
    builder: (context, _) {
      final undo = _undo != null;
      final part = _undo?.part ?? _active;
      if (part == null) return const SizedBox.shrink();
      final slot = context.dependOnInheritedWidgetOfExactType<AnimeOpEdSlot>();
      final intro = !undo && part == _Part.intro;
      // 关闭跳过提示时，已校准的工具栏手动键仍可用，不在画面上主动显示提示。
      if (_mode == AnimeSkipMode.off && !undo && slot?.inline != true) return const SizedBox.shrink();
      if ((slot?.inline == true && !intro) || (slot?.showIntro == false && intro)) {
        return const SizedBox.shrink();
      }
      void jump() {
        if (canSeek?.call() == false) {
          showCampusToast(context, '只有房主可以拖动进度');
          return;
        }
        unawaited(_jump(part, undo: undo));
      }

      if (slot?.inline == true) {
        return SizedBox.square(
          dimension: 48,
          child: IconButton(
            tooltip: '跳过片头',
            onPressed: _seeking ? null : jump,
            padding: EdgeInsets.zero,
            icon: _seeking
                ? const CampusLoader(size: 20)
                : const FittedBox(
                    fit: BoxFit.scaleDown,
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Text(
                          'OP',
                          style: TextStyle(color: Colors.white, fontSize: CampusFontSize.secondary),
                        ),
                        CampusIcon(CampusIcons.skipNext, size: 16, color: Colors.white),
                      ],
                    ),
                  ),
          ),
        );
      }
      final target = _undo?.manualIntroTarget;
      return TextButton.icon(
        style: TextButton.styleFrom(
          minimumSize: const Size(48, 48),
          foregroundColor: Colors.white,
          backgroundColor: Colors.black54,
        ),
        onPressed: _seeking ? null : jump,
        icon: _seeking
            ? const CampusLoader(size: CampusFontSize.body)
            : CampusIcon(undo ? CampusIcons.undo : CampusIcons.skipIntro, size: CampusFontSize.body),
        label: target == null
            ? Text('${undo ? '撤销' : ''}跳过${part.label}')
            : FittedBox(fit: BoxFit.scaleDown, child: Text('已跳到 ${formatCinemaDuration(target)} · 撤销', maxLines: 1)),
      );
    },
  );

  Future<void> _save(BuildContext context, Future<void> Function(bool Function() current) write) async {
    if (_disposed || _writing) return;
    final valid = AnimePlayerOverlays.capture(context);
    bool current() => !_disposed && valid();
    if (!current()) return;
    _writing = true;
    notifyListeners();
    try {
      await write(current);
    } catch (error, stack) {
      campusLog('[AnimeOpEd] action=save errorType=${error.runtimeType}\n$stack');
      if (current() && context.mounted) showCampusToast(context, '未能保存，请核对片头片尾设置');
    } finally {
      _writing = false;
      if (current()) _evaluate(refresh: true);
    }
  }

  Future<void> _select(BuildContext context, AnimeSkipMode mode) async {
    if (mode == _mode) return;
    await _save(context, (current) async {
      await updateAnimePlayerSettings(workspace, (settings) {
        if (!current()) throw StateError('播放会话已结束');
        return settings.copyWith(skipMode: mode);
      });
      if (!current()) return;
      _mode = mode;
      _forgetUndo();
    });
  }

  Future<void> _mark(BuildContext context, _Part part, bool start) async {
    if (_disposed || !_ready || _writing || _duration <= Duration.zero) return;
    final ms = (readPosition?.call() ?? _position).inMilliseconds.clamp(0, _duration.inMilliseconds);
    final (oldStart, oldEnd) = part.bounds(_segment);
    final nextStart = start ? ms : oldStart, nextEnd = start ? oldEnd : ms;
    if (nextEnd != null && (nextStart ?? 0) >= nextEnd) {
      showCampusToast(context, '${part.label}终点须晚于起点');
      return;
    }
    final intro = part == _Part.intro;
    final next = AnimeOpEdSegment(
      subjectId: episode.subjectId,
      seasonId: episode.seasonId,
      cutKey: cutKey,
      opStartMs: intro ? nextStart : _segment?.opStartMs,
      opEndMs: intro ? nextEnd : _segment?.opEndMs,
      edStartMs: intro ? _segment?.edStartMs : nextStart,
      edEndMs: intro ? _segment?.edEndMs : nextEnd,
      updatedAt: DateTime.now().toUtc(),
      userCalibrated: true,
    );
    if (next.opEndMs != null && next.edStartMs != null && next.opEndMs! > next.edStartMs!) {
      showCampusToast(context, '片头与片尾不能重叠');
      return;
    }
    await _save(context, (current) async {
      await workspace.saveSegment(next);
      if (!current()) return;
      _segment = next;
      _handled.remove(part);
      _forgetUndo();
    });
  }

  Widget _marker(BuildContext context, _Part part, bool start) {
    final (a, b) = part.bounds(_segment);
    final ms = start ? a : b;
    final time = ms == null
        ? '未标记'
        : '${formatCinemaDuration(Duration(milliseconds: ms))}.${(ms % 1000).toString().padLeft(3, '0')}';
    return FilledButton.tonalIcon(
      icon: const CampusIcon(CampusIcons.flag, size: CampusFontSize.body),
      onPressed: _writing || _duration <= Duration.zero ? null : () => _mark(context, part, start),
      label: Column(
        mainAxisSize: MainAxisSize.min,
        children: [Text('${part.label}${start ? '起点' : '终点'}'), Text(time)],
      ),
    );
  }

  Future<void> show(BuildContext context) async {
    if (_editing || _disposed) return;
    final valid = AnimePlayerOverlays.capture(context);
    _editing = true;
    try {
      await showAnimePlayerSheet<void>(
        context: context,
        builder: (context) => CampusSheetPanel(
          child: SingleChildScrollView(
            padding: const EdgeInsets.all(CampusGap.large),
            child: ListenableBuilder(
              listenable: this,
              builder: (context, _) => Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                spacing: CampusGap.medium,
                children: [
                  Row(
                    children: [
                      Expanded(child: Text('片头片尾', style: Theme.of(context).textTheme.titleMedium)),
                      if (_writing || _loading) const CampusLoader(size: CampusFontSize.title),
                      IconButton(
                        tooltip: '关闭设置',
                        icon: const CampusIcon(CampusIcons.close),
                        onPressed: () => Navigator.pop(context),
                      ),
                    ],
                  ),
                  CampusSegmented<AnimeSkipMode>(
                    values: AnimeSkipMode.values,
                    selected: _mode,
                    label: (mode) => switch (mode) {
                      AnimeSkipMode.off => '关闭',
                      AnimeSkipMode.ask => '提示',
                      AnimeSkipMode.automatic => '自动跳过',
                    },
                    onSelected: _writing ? null : (mode) => _select(context, mode),
                  ),
                  if (_ready) ...[
                    const Text('按当前时间校准本季这个剪辑版'),
                    Wrap(
                      spacing: CampusGap.small,
                      runSpacing: CampusGap.small,
                      children: [
                        for (final part in _Part.values) ...[
                          _marker(context, part, true),
                          _marker(context, part, false),
                        ],
                      ],
                    ),
                  ] else if (!_loading)
                    TextButton.icon(
                      onPressed: initialize,
                      icon: const CampusIcon(CampusIcons.sync),
                      label: const Text('重试读取时间点'),
                    ),
                ],
              ),
            ),
          ),
        ),
      );
    } finally {
      _editing = false;
      if (!_disposed && valid()) _evaluate();
    }
  }

  @override
  void dispose() {
    _disposed = true;
    _forgetUndo();
    super.dispose();
  }
}
