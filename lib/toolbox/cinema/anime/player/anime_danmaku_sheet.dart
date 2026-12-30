import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:superxd/domain/anime_danmaku_models.dart';
import 'package:superxd/domain/anime_models.dart';
import 'package:superxd/domain/anime_sync_models.dart';
import 'package:superxd/domain/anime_workspace_port.dart';
import 'package:superxd/domain/campus_log.dart';
import 'package:superxd/theme/campus_glass_controls.dart';
import 'package:superxd/theme/campus_glass_menu.dart';
import 'package:superxd/theme/campus_icons.dart';
import 'package:superxd/theme/campus_loading.dart';
import 'package:superxd/theme/campus_palette.dart';
import 'package:superxd/theme/campus_tokens.dart';
import 'package:superxd/theme/campus_transitions.dart';
import 'package:superxd/theme/campus_typesetting.dart';
import 'package:superxd/toolbox/cinema/anime/danmaku/anime_danmaku_engine.dart';
import 'package:superxd/toolbox/cinema/anime/player/anime_player_args.dart';
import 'package:superxd/toolbox/cinema/anime/player/anime_player_overlays.dart';
import 'package:uuid/uuid.dart';

Future<List<AnimeDanmakuItem>> _decode(Uint8List bytes) async {
  if (bytes.length > AnimeDanmakuParser.maxBytes) throw const FormatException();
  return bytes.length < 128 * 1024 ? AnimeDanmakuParser.parseFile(bytes) : compute(AnimeDanmakuParser.parseFile, bytes);
}

String _pattern(AnimeShieldRule rule) => rule.regex ? '/${rule.pattern}/' : rule.pattern;

void _log(String action, Object error, StackTrace stack) {
  campusLog('[AnimeDanmaku] action=$action errorType=${error.runtimeType}\n$stack');
}

enum _ReadState { pending, ready, failed }

/// 每次播放一个分集持有一份。媒体时钟只联动独立画布，面板不参与逐帧重绘。
class AnimeDanmakuSession extends ChangeNotifier {
  AnimeDanmakuSession({
    required this.clock,
    required this.workspace,
    required this.episode,
    required this._settings,
    required this.offline,
    this.cachePath,
    this.sidecar,
    required this.avoidBottomFraction,
    this.sendChat,
    this.searchDanDan,
    this.matchDanDan,
    this.danmakuAutoAllowed,
  }) {
    controller = AnimeDanmakuController(clock: clock, visible: _settings.danmakuEnabled, config: _config);
    avoidBottomFraction.addListener(_style);
  }

  final AnimeMediaClock clock;
  final AnimeWorkspacePort workspace;
  final AnimeEpisode episode;
  final bool offline;
  final String? cachePath;
  final AnimePlayerSidecar? Function()? sidecar;
  Completer<void>? _sidecarCancel;
  AnimePlayerSidecar? _loadedSidecar;
  final ValueListenable<double> avoidBottomFraction;
  final Future<void> Function(String)? sendChat;
  final AnimeDanDanSearch? searchDanDan;
  final AnimeDanDanMatch? matchDanDan;
  final bool Function()? danmakuAutoAllowed;

  late final AnimeDanmakuController controller;
  AnimeSettings _settings;
  final _writes = AnimeSyncLock();
  // 与播放进度共用工作区代次。退场仍可收尾，但清库后的旧面板不得写入新库。
  bool Function()? canSave;
  Timer? _saveStyleTimer;
  final _pendingSliders = <_StyleSlider, double>{};
  late final Future<void> _ready = _preferences();
  AnimeDanmakuMap? _mapping;
  int? _temporaryId;
  _ReadState _mappingState = _ReadState.pending, _shieldState = _ReadState.pending;
  List<AnimeShieldRule> _rules = [];
  AnimeDanmakuShield _shield = AnimeDanmakuShield(const []);
  List<AnimeDanmakuItem> _items = const [];
  List<AnimeDanmakuItem>? _filtered;
  final _sent = <AnimeDanmakuItem>[];
  Set<AnimeDanmakuSource> get _sources => controller.config.sources;
  bool _disposed = false, _loading = false, _loaded = false;
  bool _imported = false, _unmatched = false;
  int _generation = 0;
  String? _error;
  bool _canRetry = false;

  bool get _active => !_disposed && canSave?.call() != false;
  bool get _mappingReady => _mappingState == _ReadState.ready;
  String? get _preferencesError {
    if (_mappingState == _ReadState.failed) return '弹幕映射读取失败';
    if (_shieldState == _ReadState.failed) return '屏蔽词读取失败';
    return null;
  }

  bool get enabled => controller.visible;
  int get count => _items.length + _sent.length;
  int get offsetMs => _mapping?.offsetMs.clamp(-180000, 180000) ?? _settings.readDefault(AnimeDefault.offsetSec) * 1000;
  String? get error => _preferencesError ?? _error;
  int? get mappedId => _mapping?.danDanEpisodeId ?? _temporaryId;

  AnimeGatewayPort? get _gateway {
    final port = workspace;
    if (offline || !_active || port is! AnimeGatewayPort || !port.danDanConfigured) return null;
    return port;
  }

  AnimeDanmakuConfig get _config => AnimeDanmakuConfig(
    sources: {
      if (_settings.readDefault(AnimeDefault.danDan)) AnimeDanmakuSource.danDan,
      if (_settings.readDefault(AnimeDefault.bilibili)) AnimeDanmakuSource.bilibili,
      if (_settings.readDefault(AnimeDefault.gamer)) AnimeDanmakuSource.gamer,
      if (_settings.readDefault(AnimeDefault.local)) AnimeDanmakuSource.local,
      if (_settings.readDefault(AnimeDefault.room)) AnimeDanmakuSource.room,
    },
    scroll: _settings.readDefault(AnimeDefault.scroll),
    top: _settings.readDefault(AnimeDefault.top),
    bottom: _settings.readDefault(AnimeDefault.bottom),
    color: _settings.readDefault(AnimeDefault.color),
    deduplication: _settings.readDefault(AnimeDefault.deduplication),
    followSpeed: _settings.readDefault(AnimeDefault.followSpeed),
    strokeWidth: _settings.readDefault(AnimeDefault.strokeWidth),
    fontWeight: _settings.readDefault(AnimeDefault.bold) ? FontWeight.w700 : FontWeight.w400,
    massive: _settings.readDefault(AnimeDefault.massive),
    maxOnScreen: _settings.readDefault(AnimeDefault.maxOnScreen),
    maxPerSecond: _settings.readDefault(AnimeDefault.maxPerSecond),
    opacity: _settings.danmakuOpacity,
    fontSize: _settings.danmakuFontSize.clamp(14, 48),
    area: _settings.danmakuArea,
    durationSec: 8 / _settings.danmakuSpeed,
    offsetSec: offsetMs / 1000,
    lineHeight: _settings.readDefault(AnimeDefault.lineHeight),
    chConvert: _settings.readDefault(AnimeDefault.chConvert),
    pauseOnEdit: _settings.readDefault(AnimeDefault.pauseOnEdit),
    avoidBottomFraction: avoidBottomFraction.value.clamp(_settings.readDefault(AnimeDefault.avoidBottomFraction), 1.0),
  );

  void _style() {
    if (_disposed) return;
    final noSpace = controller.noSpace;
    controller.config = _config;
    if (controller.noSpace != noSpace) _refresh();
  }

  void _refresh() {
    if (!_disposed) notifyListeners();
  }

  void _publish() {
    if (_disposed) return;
    // 只在更换弹幕或规则时重筛。发送时合并两条有序时间轴，避免重新全量排序。
    final filtered = _filtered ??= _rules.isEmpty
        ? _items
        : _items.where((item) => !_shield.blocks(item.text)).toList(growable: false);
    if (_sent.isEmpty) {
      controller.setItems(filtered);
    } else {
      final sent = AnimeDanmakuItem.ordered(_sent.where((item) => !_shield.blocks(item.text)));
      final merged = <AnimeDanmakuItem>[];
      var index = 0;
      for (final item in filtered.take(AnimeDanmakuParser.maxItems - sent.length)) {
        while (index < sent.length && sent[index].timeSec < item.timeSec) {
          merged.add(sent[index++]);
        }
        merged.add(item);
      }
      controller.setItems(merged..addAll(sent.skip(index)));
    }
    _refresh();
  }

  void _compileShield() {
    _filtered = null;
    _shield = AnimeDanmakuShield(_rules.where((rule) => rule.enabled).map(_pattern));
  }

  // 映射与屏蔽词分别记录读取结果。只有成功读到空映射，偏移才可新建 local 记录。
  Future<void> _preferences() async {
    if (!_active) return;
    if (!_mappingReady) {
      try {
        final mapping = await workspace.loadDanmakuMap(episode.subjectId, episode.episodeId);
        if (!_active) return;
        _mapping = mapping;
        _mappingState = _ReadState.ready;
        _style();
      } catch (error, stack) {
        if (!_active) return;
        _log('read_map', error, stack);
        _mappingState = _ReadState.failed;
      }
    }
    if (_shieldState != _ReadState.ready) {
      try {
        final rules = await workspace.listShieldRules();
        if (!_active) return;
        _rules = List.of(rules);
        _shieldState = _ReadState.ready;
        _compileShield();
      } catch (error, stack) {
        if (!_active) return;
        _log('read_shield', error, stack);
        _shieldState = _ReadState.failed;
      }
    }
    if (_loaded || _sent.isNotEmpty) {
      _publish();
    } else {
      _refresh();
    }
  }

  Future<void> _retryPreferences() async {
    final retryMap = !_mappingReady;
    await _writes.synchronized(_preferences);
    if (!retryMap || !_active || !_mappingReady) return;
    // 初次读错时可能已退到线路弹幕。重读出原分集后切回该映射，保留用户导入和离线副本。
    if (mappedId != null && !_imported && _gateway != null &&
        _sources.contains(AnimeDanmakuSource.danDan) && danmakuAutoAllowed?.call() != false) {
      if (_sidecarCancel != null) _invalidate();
      if (_loadedSidecar != null) _loaded = false;
    }
    await initialize();
  }

  /// 新媒体打开成功后、激活前调用。跨集不复用时间轴，换内核也不能让迟到的请求覆盖本机导入。
  void inheritFrom(AnimeDanmakuSession previous) {
    if (identical(previous, this) || _disposed) return;
    // 开关和来源在保存入队前就写入内存。激活时同步读取，包含排队中的修改。
    _settings = previous._settings.copyWith(incognito: _settings.incognito);
    _style();
    controller.visible = _settings.danmakuEnabled;
    if (previous.offline != offline ||
        episode.subjectId != previous.episode.subjectId ||
        episode.seasonId != previous.episode.seasonId ||
        episode.episodeId != previous.episode.episodeId) {
      return;
    }
    _temporaryId = previous._temporaryId;
    // 导入本机文件产生的临时可见性只属于当前集。
    controller.visible = previous.enabled;
    if (!previous._loaded && previous._sent.isEmpty) return;
    // 同集换源时保留用户导入和映射，扩展弹幕只能随同一租约换内核。
    if (previous._loadedSidecar == null || identical(previous._loadedSidecar, sidecar?.call())) {
      _loadedSidecar = previous._loadedSidecar;
      _loaded = previous._loaded;
      _imported = previous._imported;
      _items = previous._items;
    }
    _sent.addAll(previous._sent);
  }

  bool get _onlineSources =>
      _sources.contains(AnimeDanmakuSource.danDan) ||
      _sources.contains(AnimeDanmakuSource.bilibili) ||
      _sources.contains(AnimeDanmakuSource.gamer);

  Future<void> initialize({bool automatic = true}) async {
    if (!enabled || !_active) return;
    await _ready;
    if (!_active || !enabled) return;
    if (!offline && (!_onlineSources || automatic && danmakuAutoAllowed?.call() == false)) return;
    await _load(automatic: automatic);
  }

  Future<List<AnimeDanmakuItem>?> _loadSidecar(int generation, {required bool automatic}) async {
    final read = sidecar?.call();
    if (read == null || offline || !_active || !enabled || !_onlineSources || generation != _generation) return null;
    if (automatic && danmakuAutoAllowed?.call() == false) return null;
    final stop = _sidecarCancel = Completer<void>();
    try {
      final bytes = await read(stop.future, automatic: automatic);
      if (bytes == null || stop.isCompleted) return null;
      final items = await _decode(bytes);
      if (stop.isCompleted) return null;
      _loadedSidecar = read;
      _imported = false;
      return items;
    } finally {
      if (_sidecarCancel == stop) _sidecarCancel = null;
    }
  }

  Future<List<AnimeDanmakuItem>?> _loadOnline(int generation, {required bool automatic}) async {
    bool current() => _active && generation == _generation && enabled && !offline;
    bool mayMatch() => current() && _sources.contains(AnimeDanmakuSource.danDan) && danmakuAutoAllowed?.call() == true;
    final gateway = _gateway;
    if (gateway != null && _sources.contains(AnimeDanmakuSource.danDan)) {
      try {
        // 偏移可独立于分集保存。读取失败或已有其他来源时不自动覆盖。
        final match = matchDanDan;
        if (match != null &&
            mappedId == null &&
            _mappingReady &&
            (_mapping == null || _mapping?.provider == 'local') &&
            mayMatch()) {
          final id = await match(episode, mayMatch);
          if (!mayMatch()) return null;
          _unmatched = id == null || id <= 0;
          if (id != null && id > 0) await _saveMap(id: id, autoAllowed: mayMatch);
        }
        if (!current() || automatic && danmakuAutoAllowed?.call() == false) return null;
        if (mappedId case final id? when _sources.contains(AnimeDanmakuSource.danDan)) {
          final items = await gateway.fetchDanmaku(id);
          if (!current()) return null;
          _loadedSidecar = null;
          return items;
        }
      } catch (error, stack) {
        if (!current() || automatic && danmakuAutoAllowed?.call() == false) return null;
        final fallback = _loadedSidecar == null ? await _loadSidecar(generation, automatic: automatic) : _items;
        if (fallback == null) rethrow;
        _log('danDan', error, stack);
        return fallback;
      }
    }
    return _loadSidecar(generation, automatic: automatic);
  }

  // [人工决策-2026-12-23 19:05:06] D7 关闭时不预取，离线只查下载副本。
  Future<void> _load({bool automatic = false, bool sidecarOnly = false}) async {
    if (!enabled || !_active || _loading || _loaded && !sidecarOnly) return;
    final generation = ++_generation;
    _loading = true;
    if (_canRetry || sidecarOnly) {
      _error = null;
      _canRetry = false;
    }
    _refresh();
    try {
      final List<AnimeDanmakuItem> result;
      if (cachePath case final path?) {
        result = await _decode(await readAnimeSidecar(path, AnimeDanmakuParser.maxBytes));
      } else {
        if (offline) return;
        final online = sidecarOnly
            ? await _loadSidecar(generation, automatic: false)
            : await _loadOnline(generation, automatic: automatic);
        if (online == null) return;
        result = online;
      }
      if (!_active || generation != _generation) return;
      _items = result;
      _filtered = null;
      _loaded = true;
      _publish();
    } catch (e, stack) {
      if (!_active || generation != _generation) return;
      _log('load', e, stack);
      _error = cachePath != null ? '离线弹幕读取失败' : '弹幕加载失败';
      _canRetry = !sidecarOnly;
    } finally {
      if (generation == _generation) {
        _loading = false;
        _refresh();
      }
    }
  }

  void _invalidate() {
    _sidecarCancel?.complete();
    _sidecarCancel = null;
    _generation++;
    _loading = false;
    _canRetry = false;
    _error = null;
  }

  // 只把当前操作合入工作区最新设置，避免用开播时的快照覆盖其他页面的修改。
  Future<void> _saveSettings(AnimeSettings Function(AnimeSettings) change) =>
      _writes.synchronized(() async {
        if (canSave?.call() == false) return;
        await updateAnimePlayerSettings(workspace, (latest) {
          if (canSave?.call() == false) throw StateError('弹幕工作区已切换');
          return change(latest);
        });
      });

  // 仅写入末次预览值。手势中断、收起面板和切集都会提前提交，不等待防抖计时。
  Future<void> _commitSliders() async {
    _saveStyleTimer?.cancel();
    _saveStyleTimer = null;
    if (_pendingSliders.isEmpty) return;
    final changes = Map.of(_pendingSliders);
    _pendingSliders.clear();
    await _saveSettings((settings) {
      for (final entry in changes.entries) {
        settings = entry.key.apply(settings, entry.value);
      }
      return settings;
    });
  }

  Future<void> flushSettings() async {
    try {
      await _commitSliders();
      await _writes.synchronized(() async {});
    } catch (error, stack) {
      _log('flush_style', error, stack);
    }
  }

  Future<void> setEnabled(bool value) async {
    if (!_active || enabled == value) return;
    _settings = _settings.copyWith(danmakuEnabled: value);
    controller.visible = value;
    if (!value) _invalidate();
    _refresh();
    await _saveSettings((latest) => latest.copyWith(danmakuEnabled: value));
    if (value) await initialize(automatic: false);
  }

  Future<void> _saveMap({int? id, int? offset, bool Function()? autoAllowed}) {
    return _writes.synchronized(() async {
      if (!_active) return;
      await _ready;
      if (!_active || !_mappingReady || autoAllowed != null && (!autoAllowed() || mappedId != null)) return;
      // 无痕播放中的自动命中不能通过映射或同步快照留下观看记录。
      if (autoAllowed != null &&
          (_settings.incognito ||
              workspace is AnimeSettingsUpdater && (workspace as AnimeSettingsUpdater).currentSettings.incognito)) {
        _temporaryId = id;
        _refresh();
        return;
      }
      final next = AnimeDanmakuMap(
        subjectId: episode.subjectId,
        episodeId: episode.episodeId,
        danmakuId: id?.toString() ?? _mapping?.danmakuId ?? 'local',
        provider: id != null ? 'danDan' : _mapping?.provider ?? 'local',
        offsetMs: offset ?? offsetMs,
        updatedAt: DateTime.now().toUtc(),
      );
      await workspace.saveDanmakuMap(next);
      if (!_active) return;
      _mapping = next;
      if (id != null && autoAllowed == null) {
        _temporaryId = null;
        _invalidate();
        _loadedSidecar = null;
        _imported = false;
        _unmatched = false;
        _loaded = false;
        _items = const [];
        _filtered = null;
        _publish();
      }
      _style();
      _refresh();
    });
  }

  Future<void> mapEpisode(int id) async {
    if (id <= 0) throw const FormatException();
    await _saveMap(id: id);
    if (_active && _mappingReady && mappedId == id) await _load();
  }

  Future<void> setOffset(int ms) => _saveMap(offset: ms.clamp(-180000, 180000));

  Future<void> importFile(Uint8List bytes) async {
    await _ready;
    if (!_active) return;
    final items = await _decode(bytes);
    if (!_active) return;
    if (items.isEmpty) throw const FormatException('没有可用弹幕');
    _invalidate();
    _loadedSidecar = null;
    _imported = true;
    _loaded = true;
    _items = items;
    _filtered = null;
    // 导入只打开本集画布，不能顺带开启下集的联网偏好。
    controller.visible = true;
    _publish();
  }

  Future<void> addShield(String input, {AnimeShieldRule? replace}) => _writes.synchronized(() async {
    if (!_active) return;
    await _ready;
    if (!_active || _shieldState != _ReadState.ready) return;
    final text = input.trim();
    final regex = text.length >= 2 && text.startsWith('/') && text.endsWith('/');
    if (AnimeDanmakuShield([text]).errors.isNotEmpty ||
        replace == null && _rules.length >= AnimeDanmakuShield.maxRules ||
        replace != null && !_rules.contains(replace)) {
      throw const FormatException('屏蔽规则无效或已达上限');
    }
    final rule = AnimeShieldRule(
      ruleId: replace?.ruleId ?? const Uuid().v4(),
      pattern: regex ? text.substring(1, text.length - 1) : text,
      regex: regex,
      enabled: replace?.enabled ?? true,
      updatedAt: DateTime.now().toUtc(),
    );
    await workspace.saveShieldRule(rule);
    if (!_active) return;
    if (replace == null) {
      _rules.add(rule);
    } else {
      _rules[_rules.indexOf(replace)] = rule;
    }
    _compileShield();
    _publish();
  });

  Future<void> _removeShield(AnimeShieldRule rule) => _writes.synchronized(() async {
    if (!_active || _shieldState != _ReadState.ready || !_rules.contains(rule)) return;
    await workspace.deleteShieldRule(rule.ruleId);
    if (!_active) return;
    _rules.remove(rule);
    _compileShield();
    _publish();
  });

  Future<void> send(String text, {required bool room}) async {
    final message = text.trim();
    if (message.isEmpty || message.length > AnimeDanmakuParser.maxTextLength) throw const FormatException();
    if (room) {
      final callback = sendChat;
      if (callback == null || offline || !_active) throw StateError('房间未连接');
      await callback(message);
      return;
    }
    await _ready;
    if (!_active) return;
    // 仅留本集最近 200 条。为重新排轨预留少许时间，避免插入的弹幕刚好早于读头。
    if (_sent.length >= 200) _sent.removeAt(0);
    _sent.add(
      AnimeDanmakuItem(
        timeSec: (clock.position.inMilliseconds + 150 - offsetMs).clamp(0, double.infinity) / 1000,
        text: message,
        selfSend: true,
      ),
    );
    _publish();
  }

  Widget overlay() => AnimeDanmakuOverlay(controller: controller);

  Widget panel() => _DanmakuPanel(key: ObjectKey(this), session: this);

  Future<void> show(BuildContext context) => showAnimePlayerSheet<void>(
    context: context,
    builder: (_) => CampusSheetPanel(child: panel()),
  );

  @override
  void dispose() {
    _disposed = true;
    if (_pendingSliders.isNotEmpty) unawaited(flushSettings());
    _invalidate();
    avoidBottomFraction.removeListener(_style);
    controller.dispose();
    super.dispose();
  }
}

enum _StyleSlider {
  fontSize,
  opacity,
  area,
  speed,
  strokeWidth,
  maxOnScreen,
  maxPerSecond;

  AnimeSettings apply(AnimeSettings settings, double value) => switch (this) {
    fontSize => settings.copyWith(danmakuFontSize: value),
    opacity => settings.copyWith(danmakuOpacity: value),
    area => settings.copyWith(danmakuArea: value),
    speed => settings.copyWith(danmakuSpeed: value),
    strokeWidth => settings.withDefault(AnimeDefault.strokeWidth, value),
    maxOnScreen => settings.withDefault(AnimeDefault.maxOnScreen, value.round()),
    maxPerSecond => settings.withDefault(AnimeDefault.maxPerSecond, value.round()),
  };
}

class _DanmakuPanel extends StatefulWidget {
  const _DanmakuPanel({super.key, required this.session});
  final AnimeDanmakuSession session;

  @override
  State<_DanmakuPanel> createState() => _DanmakuPanelState();
}

class _DanmakuPanelState extends State<_DanmakuPanel> {
  AnimeDanmakuSession get session => widget.session;
  late final bool Function() _currentSession = AnimePlayerOverlays.capture(context);
  bool get _active => mounted && _currentSession() && session._active;
  final _message = TextEditingController();
  final _mapping = TextEditingController();
  final _patternInput = TextEditingController();
  final _search = TextEditingController();
  BuildContext? _focusedField;
  double _keyboard = 0;
  AnimeShieldRule? _editing;
  String? _busy;
  List<AnimeDanDanShow> _matches = const [];
  AnimeDanDanShow? _selected;
  List<AnimeDanDanChoice> _episodes = const [];

  // 抽屉和底部弹层分别收缩自己的滚动窗口。等新窗口完成布局后滚动整行，发送键随输入框一起露出。
  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final keyboard = MediaQuery.viewInsetsOf(context).bottom;
    if (_keyboard == keyboard) return;
    _keyboard = keyboard;
    if (_keyboard > 0) _revealField();
  }

  void _revealField() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      final field = _focusedField;
      if (!_active || field == null || !field.mounted) return;
      unawaited(Scrollable.ensureVisible(field, alignment: .5));
    });
  }

  Widget _field(Widget child) => Builder(
    builder: (field) => Focus(
      canRequestFocus: false,
      onFocusChange: (focused) {
        if (focused) {
          _focusedField = field;
          if (_keyboard > 0) _revealField();
        } else if (_focusedField == field) {
          _focusedField = null;
        }
      },
      child: child,
    ),
  );

  @override
  void dispose() {
    _flushStyle();
    for (final input in [_message, _mapping, _patternInput, _search]) {
      input.dispose();
    }
    super.dispose();
  }

  Future<void> _run(String action, Future<void> Function() task, {String? success, String? failure}) async {
    if (_busy != null || !_active) return;
    setState(() => _busy = action);
    try {
      await task();
      if (mounted && _active && success != null) showCampusToast(context, success);
    } catch (e, stack) {
      _log(action, e, stack);
      if (mounted && _active) showCampusToast(context, failure ?? '修改未保存，请重试');
    } finally {
      if (mounted) setState(() => _busy = null);
    }
  }

  Future<void> _toggle(bool value) async {
    if (!_active) return;
    try {
      await session.setEnabled(value);
    } catch (e, stack) {
      _log('toggle', e, stack);
      if (mounted && _active) showCampusToast(context, '弹幕开关未保存');
    }
  }

  Future<void> _pick() async {
    final bytes = await pickAnimeSidecar(AnimeDanmakuParser.maxBytes);
    if (bytes == null || !mounted || !_active) return;
    await session.importFile(bytes);
    if (mounted && _active) showCampusToast(context, '已导入 ${session._items.length} 条弹幕');
  }

  bool get _canMap =>
      _active &&
      session.enabled &&
      session._mappingReady &&
      session._gateway != null &&
      session._sources.contains(AnimeDanmakuSource.danDan);

  Future<void> _searchShows() async {
    final keyword = _search.text.trim();
    if (keyword.isEmpty || !_canMap) return;
    final matches = await session.searchDanDan!(keyword).timeout(const Duration(seconds: 20));
    if (!mounted || !_canMap) return;
    _selected = null;
    _matches = matches;
    _episodes = const [];
    if (_matches.isEmpty) showCampusToast(context, '未找到番剧');
  }

  Future<void> _expand(AnimeDanDanShow show) async {
    if (!_canMap) return;
    final episodes = await show.episodes().timeout(const Duration(seconds: 20));
    if (!mounted || !_canMap) return;
    if (episodes.isEmpty) {
      showCampusToast(context, '未找到分集');
      return;
    }
    _selected = show;
    _episodes = episodes;
  }

  Future<void> _choose(int? id) async {
    if (id == null || id <= 0) {
      showCampusToast(context, '请输入有效的分集编号');
      return;
    }
    // [人工决策-2026-12-24 17:20:00] 选择分集即切换映射。
    if (!_canMap) return;
    await session.mapEpisode(id);
    if (_active) {
      _matches = const [];
      _selected = null;
      _episodes = const [];
      _mapping.clear();
    }
  }

  Future<void> _manage(BuildContext anchor, AnimeShieldRule rule) async {
    final remove = await showAnimePlayerMenu(
      anchor,
      items: const [
        CampusMenuItem(value: false, label: '编辑', icon: CampusIcons.edit),
        CampusMenuItem(value: true, label: '删除', icon: CampusIcons.delete, destructive: true),
      ],
    );
    if (remove == null || !mounted || !_active) return;
    if (!remove) {
      _patternInput.text = _pattern(rule);
      setState(() => _editing = rule);
      return;
    }
    final ok = await showAnimePlayerConfirm(
      context,
      title: '删除屏蔽词？',
      message: '将不再屏蔽「${rule.pattern}」。',
      action: '删除',
      destructive: true,
    );
    if (!ok || !mounted || !_active) return;
    await _run('delete', () async {
      await session._removeShield(rule);
      if (_active && _editing == rule) _clearEditor();
    });
  }

  void _clearEditor() {
    _patternInput.clear();
    _editing = null;
  }

  Future<void> _send(bool room) => _run(
    'send',
    () async {
      await session.send(_message.text, room: room);
      if (_active) _message.clear();
    },
    success: room ? '已发送到房间' : '已加入本机弹幕',
    failure: room ? '发送失败，请检查房间连接' : '请输入弹幕内容',
  );

  Future<void> _addShield() async {
    await session.addShield(_patternInput.text, replace: _editing);
    if (_active) _clearEditor();
  }

  Widget _input(
    TextEditingController input,
    String hint,
    String action,
    IconData icon,
    VoidCallback submit, {
    bool number = false,
    int limit = 100,
  }) => _field(
    TextField(
      controller: input,
      enabled: _busy == null,
      maxLength: limit,
      keyboardType: number ? TextInputType.number : TextInputType.text,
      textInputAction: TextInputAction.done,
      scrollPadding: const EdgeInsets.symmetric(vertical: CampusGap.small),
      decoration: InputDecoration(
        hintText: hint,
        counterText: '',
        contentPadding: const EdgeInsets.symmetric(horizontal: CampusGap.medium, vertical: CampusGap.small),
        suffixIcon: IconButton(tooltip: action, icon: CampusIcon(icon), onPressed: _busy == null ? submit : null),
      ),
      onSubmitted: (_) => submit(),
    ),
  );

  void _setFlag(AnimeDefault<bool> key, bool value) {
    if (!_active) return;
    AnimeSettings change(AnimeSettings settings) => settings.withDefault(key, value);
    session._settings = change(session._settings);
    session._style();
    if (!value &&
        session._loading &&
        !session.offline &&
        (!session._onlineSources || key == AnimeDefault.danDan && session._sidecarCancel == null)) {
      session._invalidate();
    }
    session._refresh();
    unawaited(_persistStyle(session._saveSettings(change)));
  }

  Widget _chip(String name, AnimeDefault<bool> key) => CampusGlassChip(
    label: name,
    selected: session._settings.readDefault(key),
    leading: const CampusIcon(CampusIcons.filter, size: 16),
    onSelected: (value) => _setFlag(key, value),
  );

  Future<void> _persistStyle(Future<void> write) async {
    try {
      await write;
    } catch (e, stack) {
      _log('style', e, stack);
      if (mounted && _active) showCampusToast(context, '样式未保存');
    }
  }

  void _flushStyle() => unawaited(_persistStyle(session._commitSliders()));

  Widget _slider(String name, double value, double min, double max, int steps, _StyleSlider slider) {
    const style = TextStyle(fontFeatures: [FontFeature.tabularFigures()]);
    final label = Text(name, style: style);
    final control = CampusSlider(
      label: name,
      value: (value.clamp(min, max) - min) / (max - min),
      onChanged: (fraction) {
        if (!_active) return;
        final step = (fraction * steps).round();
        // 不透明度和设置页共用 5% 档位，整数换算确保满档精确回到 1。
        final next = slider == _StyleSlider.opacity ? (step + 2) / 20 : min + (max - min) * step / steps;
        if ((session._pendingSliders[slider] ?? value) == next) return;
        session._settings = slider.apply(session._settings, next);
        session._style();
        session._refresh();
        session._pendingSliders[slider] = next;
        session._saveStyleTimer?.cancel();
        session._saveStyleTimer = Timer(const Duration(milliseconds: 300), _flushStyle);
      },
      onChangeEnd: (_) => _flushStyle(),
    );
    return LayoutBuilder(
      builder: (context, constraints) {
        final width = constraints.maxWidth * .45;
        final stacked = campusTextWidth(context, name, style: style) > width;
        // 数值位数变化可能引起换行，保留同一滑杆，避免在手势中途卸载。
        return Wrap(
          runSpacing: CampusGap.tight,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            SizedBox(width: stacked ? constraints.maxWidth : width, child: label),
            SizedBox(width: stacked ? constraints.maxWidth : constraints.maxWidth - width, child: control),
          ],
        );
      },
    );
  }

  List<Widget> _preview() {
    final style = session.controller.config;
    final speed = 8 / style.durationSec;
    return [
      _slider('字号 ${style.fontSize.round()}', style.fontSize, CampusFontSize.secondary, 48, 34, _StyleSlider.fontSize),
      _slider('不透明度 ${(style.opacity * 100).round()}%', style.opacity, .1, 1, 18, _StyleSlider.opacity),
      _slider('显示区域 ${(style.area * 100).round()}%', style.area, .125, 1, 7, _StyleSlider.area),
      _slider('速度 ${speed.toStringAsFixed(2)}×', speed, .5, 4, 14, _StyleSlider.speed),
      if (session._mappingReady) _offset(),
    ];
  }

  Widget _danDanSwitch({required bool available}) {
    final title = available ? '弹弹play' : '弹弹play 未配置';
    final enabled = available && session._sources.contains(AnimeDanmakuSource.danDan);
    // 未配置时禁用在线来源，不过滤本机文件里已有的弹弹play 标签。
    return Semantics(
      enabled: available,
      child: CampusReloadGuard(
        loading: !available,
        child: CampusSwitchTile(
          contentPadding: EdgeInsets.zero,
          title: Text(title, style: available ? null : TextStyle(color: CampusPalette.of(context).onSurfaceVariant)),
          subtitle: available ? null : const Text('可导入本机弹幕'),
          value: enabled,
          onChanged: (on) {
            if (!available || session._gateway == null) return;
            _setFlag(AnimeDefault.danDan, on);
          },
        ),
      ),
    );
  }

  Widget _styles() {
    final style = session.controller.config;
    return ExpansionTile(
      title: const BalancedText('更多弹幕设置'),
      leading: const CampusIcon(CampusIcons.filter),
      tilePadding: EdgeInsets.zero,
      expandedCrossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (session._gateway != null) _danDanSwitch(available: true),
        Wrap(
          spacing: CampusGap.small,
          runSpacing: CampusGap.small,
          children: [
            if (session._gateway != null) ...[_chip('哔哩哔哩', AnimeDefault.bilibili), _chip('巴哈姆特', AnimeDefault.gamer)],
            _chip('本机', AnimeDefault.local),
            if (!session.offline && session.sendChat != null) _chip('房间弹幕', AnimeDefault.room),
          ],
        ),
        const Divider(),
        Wrap(
          spacing: CampusGap.small,
          runSpacing: CampusGap.small,
          children: [
            _chip('滚动', AnimeDefault.scroll),
            _chip('顶部', AnimeDefault.top),
            _chip('底部', AnimeDefault.bottom),
            _chip('彩色', AnimeDefault.color),
            _chip('粗体', AnimeDefault.bold),
            _chip('允许重叠', AnimeDefault.massive),
            _chip('合并重复', AnimeDefault.deduplication),
            _chip('跟随倍速', AnimeDefault.followSpeed),
          ],
        ),
        const SizedBox(height: CampusGap.large),
        _slider('描边 ${style.strokeWidth.toStringAsFixed(1)}', style.strokeWidth, 0, 3, 6, _StyleSlider.strokeWidth),
        _slider('同屏最多 ${style.maxOnScreen} 条', style.maxOnScreen.toDouble(), 10, 500, 49, _StyleSlider.maxOnScreen),
        _slider('每秒最多 ${style.maxPerSecond} 条', style.maxPerSecond.toDouble(), 1, 100, 99, _StyleSlider.maxPerSecond),
        if (session._shieldState == _ReadState.ready) _shields(),
        _field(
          Row(
            children: [
              Expanded(
                child: TextField(
                  controller: _message,
                  maxLength: 200,
                  scrollPadding: const EdgeInsets.symmetric(vertical: CampusGap.small),
                  decoration: const InputDecoration(
                    hintText: '写点什么',
                    counterText: '',
                    constraints: BoxConstraints(minHeight: kMinInteractiveDimension),
                    contentPadding: EdgeInsets.symmetric(horizontal: CampusGap.medium, vertical: CampusGap.small),
                  ),
                ),
              ),
              const SizedBox(width: CampusGap.small),
              IconButton(
                tooltip: '本机弹幕',
                onPressed: _busy == null ? () => _send(false) : null,
                icon: const CampusIcon(CampusIcons.send),
              ),
              if (!session.offline && session.sendChat != null)
                IconButton(
                  tooltip: '房间聊天',
                  onPressed: _busy == null ? () => _send(true) : null,
                  icon: const CampusIcon(CampusIcons.messagesSelected),
                ),
            ],
          ),
        ),
      ],
    );
  }

  Widget _shields() => ExpansionTile(
    title: Text('屏蔽词（${session._rules.length}）'),
    leading: const CampusIcon(CampusIcons.shieldAlert),
    tilePadding: EdgeInsets.zero,
    children: [
      _input(
        _patternInput,
        '关键词或 /正则/',
        _editing == null ? '添加屏蔽词' : '保存屏蔽词',
        _editing == null ? CampusIcons.add : CampusIcons.check,
        () => _run('shield', _addShield, failure: '请核对屏蔽规则与条数'),
        limit: AnimeDanmakuShield.maxLength + 2,
      ),
      if (_editing != null)
        TextButton.icon(
          onPressed: () => setState(_clearEditor),
          icon: const CampusIcon(CampusIcons.close),
          label: const Text('取消编辑'),
        ),
      for (final rule in session._rules)
        Row(
          key: ValueKey(rule.ruleId),
          children: [
            Expanded(child: Text(_pattern(rule))),
            CampusMenuButton(label: '管理屏蔽词', onOpen: _busy == null ? (anchor) => _manage(anchor, rule) : null),
          ],
        ),
    ],
  );

  Widget _map() => ExpansionTile(
    tilePadding: EdgeInsets.zero,
    title: const BalancedText('手动选择剧集'),
    subtitle: session.mappedId == null ? null : Text('弹弹play 分集 ${session.mappedId}'),
    leading: const {'search', 'expand', 'map'}.contains(_busy)
        ? const CampusLoader(size: 24)
        : const CampusIcon(CampusIcons.episodes),
    children: [
      if (!session._loaded &&
          !session._loading &&
          !session._canRetry &&
          session.mappedId != null &&
          session._onlineSources)
        TextButton.icon(
          onPressed: _busy == null ? () => _run('load', session._load) : null,
          icon: const CampusIcon(CampusIcons.sync),
          label: const Text('加载本集弹幕'),
        ),
      if (session.searchDanDan != null) ...[
        _input(_search, '番剧名称', '搜索弹弹play', CampusIcons.search, () => _run('search', _searchShows, failure: '番剧搜索失败')),
        if (_selected != null)
          TextButton.icon(
            onPressed: _busy != null ? null : () => setState(() => _selected = null),
            icon: const CampusIcon(CampusIcons.previous),
            label: const Text('返回番剧列表'),
          ),
        if (_matches.isNotEmpty)
          ConstrainedBox(
            constraints: const BoxConstraints(maxHeight: 240),
            child: ListView.builder(
              key: ValueKey(_selected?.title),
              shrinkWrap: true,
              itemCount: _selected == null ? _matches.length : _episodes.length,
              itemBuilder: (_, index) {
                if (_selected case final show?) {
                  final episode = _episodes[index];
                  return ListTile(
                    leading: const CampusIcon(CampusIcons.episodes),
                    title: Text(episode.title),
                    subtitle: Text(show.title),
                    onTap: _busy == null ? () => _run('map', () => _choose(episode.id)) : null,
                  );
                }
                final result = _matches[index];
                return ListTile(
                  leading: const CampusIcon(CampusIcons.video),
                  title: Text(result.title),
                  subtitle: result.description.isEmpty ? null : Text(result.description),
                  onTap: _busy == null ? () => _run('expand', () => _expand(result), failure: '读取分集失败') : null,
                );
              },
            ),
          ),
      ],
      _input(
        _mapping,
        '弹弹play 分集编号',
        '使用分集编号',
        CampusIcons.check,
        () => _run('map', () => _choose(int.tryParse(_mapping.text.trim(), radix: 10))),
        number: true,
        limit: 18,
      ),
    ],
  );

  Widget _offset() {
    final ms = session.offsetMs;
    final value = (ms / 1000).toStringAsFixed(ms % 100 == 0 ? 1 : 3);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          children: [
            Expanded(
              child: Text('偏移 $value 秒', style: const TextStyle(fontFeatures: [FontFeature.tabularFigures()])),
            ),
            if (_busy == 'offset') const CampusLoader(size: 20),
            IconButton(
              tooltip: '偏移归零',
              icon: const CampusIcon(CampusIcons.restore),
              onPressed: _busy != null || ms == 0 ? null : () => _run('offset', () => session.setOffset(0)),
            ),
          ],
        ),
        Wrap(
          spacing: CampusGap.small,
          runSpacing: CampusGap.tight,
          alignment: WrapAlignment.spaceEvenly,
          children: [
            for (final amount in const [-5000, -500, 500, 5000])
              FilledButton.tonalIcon(
                style: FilledButton.styleFrom(
                  minimumSize: const Size.square(kMinInteractiveDimension),
                  padding: const EdgeInsets.symmetric(horizontal: CampusGap.small),
                ),
                onPressed: _busy != null
                    ? null
                    : () => _run('offset', () => session.setOffset(session.offsetMs + amount)),
                icon: CampusIcon(amount < 0 ? CampusIcons.previous : CampusIcons.next, size: 16),
                label: Text(
                  '${amount < 0 ? '−' : '+'}${amount.abs() == 5000 ? '5' : '0.5'}',
                  semanticsLabel: '${amount < 0 ? '提前' : '延后'} ${amount.abs() == 5000 ? '5' : '0.5'} 秒',
                ),
              ),
          ],
        ),
      ],
    );
  }

  String? get _status {
    if (session.enabled && session.controller.noSpace) return '字幕占满画面，暂时无法显示弹幕';
    if (session._loading) return '正在加载弹幕';
    if (!session.enabled) return null;
    if (session._items.isEmpty && session._sent.isNotEmpty) return '本机弹幕 ${session._sent.length} 条';
    if (session._loaded) {
      if (session._items.isEmpty) return '没有匹配到弹幕';
      if (!session._imported &&
          !session.offline &&
          session._loadedSidecar == null &&
          !session._sources.contains(AnimeDanmakuSource.danDan)) {
        return '弹弹play 已关闭';
      }
      final source = switch ((session._imported, session.offline, session._loadedSidecar)) {
        (true, _, _) => '本机文件',
        (_, true, _) => '已下载',
        (_, _, != null) => '线路附带',
        _ => '弹弹play',
      };
      return '$source ${MaterialLocalizations.of(context).formatDecimal(session._items.length)} 条';
    }
    if (session.error != null) return null;
    if (session.offline) return '本集没有离线弹幕';
    if (session._unmatched) return '没有匹配到弹幕';
    if (session._gateway == null) return null;
    if (!session._sources.contains(AnimeDanmakuSource.danDan)) return '弹弹play 已关闭';
    return session.mappedId == null ? '尚未选择分集' : '尚未加载弹幕';
  }

  Widget _import() => OutlinedButton(
    onPressed: _busy == null ? () => _run('import', _pick, failure: '弹幕导入失败，检查文件后重试') : null,
    child: CampusBusyContent(
      busy: _busy == 'import',
      label: '导入 XML / JSON',
      busyLabel: '正在导入',
      icon: const CampusIcon(CampusIcons.installFile),
    ),
  );

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: session,
    builder: (_, _) => SingleChildScrollView(
      primary: false,
      padding: const EdgeInsets.all(CampusGap.large),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        spacing: CampusGap.small,
        children: [
          CampusSwitchTile(
            contentPadding: EdgeInsets.zero,
            title: const Text('显示弹幕'),
            subtitle: switch (_status) {
              final status? => Text(status),
              null => null,
            },
            leading: session._loading ? const CampusLoader(size: 24) : const CampusIcon(CampusIcons.messages),
            value: session.enabled,
            onChanged: _toggle,
          ),
          if (session._preferencesError case final error?)
            Wrap(
              spacing: CampusGap.small,
              runSpacing: CampusGap.small,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                Text(error),
                TextButton.icon(
                  icon: const CampusIcon(CampusIcons.sync),
                  label: const Text('重试读取设置'),
                  onPressed: _busy == null ? () => _run('preferences', session._retryPreferences) : null,
                ),
              ],
            ),
          if (session._error case final error?)
            Wrap(
              spacing: CampusGap.small,
              runSpacing: CampusGap.small,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                Text(error),
                if (session.enabled && session._canRetry)
                  TextButton.icon(
                    icon: const CampusIcon(CampusIcons.sync),
                    label: const Text('重试'),
                    onPressed: session._loading ? null : () => _run('retry', session._load),
                  ),
              ],
            ),
          if (!session.offline && session._gateway == null) _danDanSwitch(available: false) else if (_canMap) _map(),
          if (session.enabled &&
              !session.offline &&
              session._onlineSources &&
              session.sidecar?.call() != null &&
              session._loadedSidecar == null)
            OutlinedButton(
              onPressed: _busy != null || session._loading
                  ? null
                  : () => _run('sidecar', () => session._load(sidecarOnly: true)),
              child: CampusBusyContent(
                busy: _busy == 'sidecar',
                label: '加载线路弹幕',
                busyLabel: '正在加载',
                icon: const CampusIcon(CampusIcons.download),
              ),
            ),
          if (session.enabled) ...[..._preview(), _styles()],
          _import(),
        ],
      ),
    ),
  );
}
