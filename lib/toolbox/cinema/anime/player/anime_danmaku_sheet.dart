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
import 'package:superxd/theme/campus_tokens.dart';
import 'package:superxd/theme/campus_transitions.dart';
import 'package:superxd/toolbox/cinema/anime/danmaku/anime_danmaku_engine.dart';
import 'package:superxd/toolbox/cinema/anime/player/anime_player_args.dart';
import 'package:uuid/uuid.dart';

Future<List<AnimeDanmakuItem>> _decode(Uint8List bytes) async {
  if (bytes.length > AnimeDanmakuParser.maxBytes) throw const FormatException();
  return bytes.length < 128 * 1024 ? AnimeDanmakuParser.parseFile(bytes) : compute(AnimeDanmakuParser.parseFile, bytes);
}

String _pattern(AnimeShieldRule rule) => rule.regex ? '/${rule.pattern}/' : rule.pattern;

void _log(String action, Object error, StackTrace stack) {
  campusLog('[AnimeDanmaku] action=$action errorType=${error.runtimeType}\n$stack');
}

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
    _sources = {
      if (_settings.readDefault(AnimeDefault.danDan)) AnimeDanmakuSource.danDan,
      if (_settings.readDefault(AnimeDefault.bilibili)) AnimeDanmakuSource.bilibili,
      if (_settings.readDefault(AnimeDefault.gamer)) AnimeDanmakuSource.gamer,
      if (_settings.readDefault(AnimeDefault.local)) AnimeDanmakuSource.local,
      if (_settings.readDefault(AnimeDefault.room)) AnimeDanmakuSource.room,
    };
    _scroll = _settings.readDefault(AnimeDefault.scroll);
    _top = _settings.readDefault(AnimeDefault.top);
    _bottom = _settings.readDefault(AnimeDefault.bottom);
    _color = _settings.readDefault(AnimeDefault.color);
    _merge = _settings.readDefault(AnimeDefault.deduplication);
    _followSpeed = _settings.readDefault(AnimeDefault.followSpeed);
    _bold = _settings.readDefault(AnimeDefault.bold);
    _massive = _settings.readDefault(AnimeDefault.massive);
    _perSecond = _settings.readDefault(AnimeDefault.maxPerSecond);
    _onScreen = _settings.readDefault(AnimeDefault.maxOnScreen);
    _stroke = _settings.readDefault(AnimeDefault.strokeWidth);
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
  late final Future<void> _ready = _preferences();
  AnimeDanmakuMap? _mapping;
  int? _temporaryId;
  bool _mappingRead = false;
  List<AnimeShieldRule> _rules = [];
  AnimeDanmakuShield _shield = AnimeDanmakuShield(const []);
  List<AnimeDanmakuItem> _items = const [];
  List<AnimeDanmakuItem>? _filtered;
  final _sent = <AnimeDanmakuItem>[];
  late final Set<AnimeDanmakuSource> _sources;
  late bool _scroll, _top, _bottom, _color, _merge, _followSpeed, _bold, _massive;
  late int _perSecond, _onScreen;
  late double _stroke;
  bool _disposed = false, _loading = false, _loaded = false;
  int _generation = 0;
  String? _error;
  bool _canRetry = false;

  bool get enabled => controller.visible;
  int get count => _items.length + _sent.length;
  int get offsetMs => _mapping?.offsetMs.clamp(-180000, 180000) ?? _settings.readDefault(AnimeDefault.offsetSec) * 1000;
  String? get error => _error;
  int? get mappedId => _mapping?.danDanEpisodeId ?? _temporaryId;

  AnimeGatewayPort? get _gateway {
    final port = workspace;
    if (offline || _disposed || port is! AnimeGatewayPort || !port.danDanConfigured) return null;
    return port;
  }

  AnimeDanmakuConfig get _config => AnimeDanmakuConfig(
    sources: _sources,
    scroll: _scroll,
    top: _top,
    bottom: _bottom,
    color: _color,
    deduplication: _merge,
    followSpeed: _followSpeed,
    strokeWidth: _stroke,
    fontWeight: _bold ? FontWeight.w700 : FontWeight.w400,
    massive: _massive,
    maxOnScreen: _onScreen,
    maxPerSecond: _perSecond,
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
    if (!_disposed) controller.config = _config;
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

  Future<void> _preferences() async {
    try {
      final mapping = await workspace.loadDanmakuMap(episode.subjectId, episode.episodeId);
      if (_disposed) return;
      _mapping = mapping;
      _mappingRead = true;
      _style();
      _rules = List.of(await workspace.listShieldRules());
      _compileShield();
    } catch (e, stack) {
      _log('preferences', e, stack);
      _error = '弹幕设置读取失败';
    }
    if (_loaded || _sent.isNotEmpty) _publish();
    _refresh();
  }

  /// 新媒体打开成功后、激活前调用。跨集不复用时间轴，换内核也不能让迟到的请求覆盖本机导入。
  void inheritFrom(AnimeDanmakuSession previous) {
    if (identical(previous, this) ||
        _disposed ||
        previous.offline != offline ||
        episode.subjectId != previous.episode.subjectId ||
        episode.seasonId != previous.episode.seasonId ||
        episode.episodeId != previous.episode.episodeId) {
      return;
    }
    _settings = previous._settings;
    _temporaryId = previous._temporaryId;
    _sources
      ..clear()
      ..addAll(previous._sources);
    _scroll = previous._scroll;
    _top = previous._top;
    _bottom = previous._bottom;
    _color = previous._color;
    _merge = previous._merge;
    _followSpeed = previous._followSpeed;
    _stroke = previous._stroke;
    _bold = previous._bold;
    _massive = previous._massive;
    _perSecond = previous._perSecond;
    _onScreen = previous._onScreen;
    controller.visible = previous.enabled;
    _style();
    if (!previous._loaded && previous._sent.isEmpty) return;
    // 同集换源时保留用户导入和映射，扩展弹幕只能随同一租约换内核。
    if (previous._loadedSidecar == null || identical(previous._loadedSidecar, sidecar?.call())) {
      _loadedSidecar = previous._loadedSidecar;
      _loaded = previous._loaded;
      _items = previous._items;
    }
    _sent.addAll(previous._sent);
  }

  bool get _onlineSources =>
      _sources.contains(AnimeDanmakuSource.danDan) ||
      _sources.contains(AnimeDanmakuSource.bilibili) ||
      _sources.contains(AnimeDanmakuSource.gamer);

  Future<void> initialize({bool automatic = true}) async {
    if (!enabled || _disposed) return;
    await _ready;
    if (_disposed || !enabled) return;
    if (!offline && (!_onlineSources || automatic && danmakuAutoAllowed?.call() == false)) return;
    await _load(automatic: automatic);
  }

  Future<List<AnimeDanmakuItem>?> _loadSidecar(int generation, {required bool automatic}) async {
    final read = sidecar?.call();
    if (read == null || offline || _disposed || !enabled || !_onlineSources || generation != _generation) return null;
    final stop = _sidecarCancel = Completer<void>();
    try {
      final bytes = await read(stop.future, automatic: automatic);
      if (bytes == null || stop.isCompleted) return null;
      final items = await _decode(bytes);
      if (stop.isCompleted) return null;
      _loadedSidecar = read;
      return items;
    } finally {
      if (_sidecarCancel == stop) _sidecarCancel = null;
    }
  }

  Future<List<AnimeDanmakuItem>?> _loadOnline(int generation, {required bool automatic}) async {
    bool current() => !_disposed && generation == _generation && enabled && !offline;
    bool mayMatch() => current() && _sources.contains(AnimeDanmakuSource.danDan) && danmakuAutoAllowed?.call() == true;
    final gateway = _gateway;
    if (gateway != null && _sources.contains(AnimeDanmakuSource.danDan)) {
      try {
        // 偏移可独立于分集保存。读取失败或已有其他来源时不自动覆盖。
        final match = matchDanDan;
        if (match != null &&
            mappedId == null &&
            _mappingRead &&
            (_mapping == null || _mapping?.provider == 'local') &&
            mayMatch()) {
          final id = await match(episode, mayMatch);
          if (!mayMatch()) return null;
          if (id != null && id > 0) await _saveMap(id: id, autoAllowed: mayMatch);
        }
        if (!current() || automatic && danmakuAutoAllowed?.call() == false) return null;
        if (mappedId case final id?) return await gateway.fetchDanmaku(id);
      } catch (error, stack) {
        if (!current() || automatic && danmakuAutoAllowed?.call() == false) return null;
        final fallback = await _loadSidecar(generation, automatic: automatic);
        if (fallback == null) rethrow;
        _log('danDan', error, stack);
        return fallback;
      }
    }
    return _loadSidecar(generation, automatic: automatic);
  }

  // [人工决策-2026-12-23 19:05:06] D7 关闭时不预取，离线只查下载副本。
  Future<void> _load({bool automatic = false, bool sidecarOnly = false}) async {
    if (!enabled || _disposed || _loading || _loaded && !sidecarOnly) return;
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
      if (_disposed || generation != _generation) return;
      _items = result;
      _filtered = null;
      _loaded = true;
      _publish();
    } catch (e, stack) {
      if (_disposed || generation != _generation) return;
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

  Future<void> _saveSettings() {
    final settings = _settings;
    return _writes.synchronized(
      () => updateAnimePlayerSettings(
        workspace,
        (latest) => latest.copyWith(
          danmakuEnabled: settings.danmakuEnabled,
          danmakuOpacity: settings.danmakuOpacity,
          danmakuFontSize: settings.danmakuFontSize,
          danmakuArea: settings.danmakuArea,
          danmakuSpeed: settings.danmakuSpeed,
        ),
      ),
    );
  }

  Future<void> setEnabled(bool value) async {
    if (_disposed || enabled == value) return;
    _settings = _settings.copyWith(danmakuEnabled: value);
    controller.visible = value;
    if (!value) _invalidate();
    _refresh();
    await _saveSettings();
    if (value) await initialize(automatic: false);
  }

  Future<void> _saveMap({int? id, int? offset, bool Function()? autoAllowed}) async {
    await _ready;
    await _writes.synchronized(() async {
      if (_disposed || autoAllowed != null && (!autoAllowed() || mappedId != null)) return;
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
      if (_disposed) return;
      _mapping = next;
      if (id != null && autoAllowed == null) {
        _temporaryId = null;
        _invalidate();
        _loadedSidecar = null;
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
    await _load();
  }

  Future<void> setOffset(int ms) => _saveMap(offset: ms.clamp(-180000, 180000));

  Future<void> importFile(Uint8List bytes) async {
    await _ready;
    final items = await _decode(bytes);
    if (_disposed) return;
    if (items.isEmpty) throw const FormatException('没有可用弹幕');
    _invalidate();
    _loadedSidecar = null;
    _loaded = true;
    _items = items;
    _filtered = null;
    // 导入只打开本集画布，不能顺带开启下集的联网偏好。
    controller.visible = true;
    _publish();
  }

  Future<void> addShield(String input, {AnimeShieldRule? replace}) async {
    await _ready;
    final text = input.trim();
    final regex = text.length >= 2 && text.startsWith('/') && text.endsWith('/');
    if (AnimeDanmakuShield([text]).errors.isNotEmpty ||
        replace == null && _rules.length >= AnimeDanmakuShield.maxRules) {
      throw const FormatException('屏蔽规则无效或已达上限');
    }
    final rule = AnimeShieldRule(
      ruleId: replace?.ruleId ?? const Uuid().v4(),
      pattern: regex ? text.substring(1, text.length - 1) : text,
      regex: regex,
      updatedAt: DateTime.now().toUtc(),
    );
    await workspace.saveShieldRule(rule);
    if (_disposed) return;
    if (replace == null) {
      _rules.add(rule);
    } else {
      _rules[_rules.indexOf(replace)] = rule;
    }
    _compileShield();
    _publish();
  }

  Future<void> _removeShield(AnimeShieldRule rule) async {
    await workspace.deleteShieldRule(rule.ruleId);
    _rules.remove(rule);
    _compileShield();
    _publish();
  }

  Future<void> send(String text, {required bool room}) async {
    final message = text.trim();
    if (message.isEmpty || message.length > AnimeDanmakuParser.maxTextLength) throw const FormatException();
    if (room) {
      final callback = sendChat;
      if (callback == null || offline || _disposed) throw StateError('房间未连接');
      await callback(message);
      return;
    }
    await _ready;
    if (_disposed) return;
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

  Future<void> show(BuildContext context) => showCampusSheet<void>(
    context: context,
    builder: (_) => _DanmakuSheet(session: this),
  );

  @override
  void dispose() {
    _disposed = true;
    _invalidate();
    avoidBottomFraction.removeListener(_style);
    controller.dispose();
    super.dispose();
  }
}

class _DanmakuSheet extends StatefulWidget {
  const _DanmakuSheet({required this.session});
  final AnimeDanmakuSession session;

  @override
  State<_DanmakuSheet> createState() => _DanmakuSheetState();
}

class _DanmakuSheetState extends State<_DanmakuSheet> {
  AnimeDanmakuSession get session => widget.session;
  final _message = TextEditingController();
  final _mapping = TextEditingController();
  final _patternInput = TextEditingController();
  final _search = TextEditingController();
  AnimeShieldRule? _editing;
  String? _busy;
  List<AnimeDanDanShow> _matches = const [];
  AnimeDanDanShow? _selected;
  List<AnimeDanDanChoice> _episodes = const [];

  @override
  void dispose() {
    for (final input in [_message, _mapping, _patternInput, _search]) {
      input.dispose();
    }
    super.dispose();
  }

  Future<void> _run(String action, Future<void> Function() task, {String? success, String? failure}) async {
    if (_busy != null || session._disposed) return;
    setState(() => _busy = action);
    try {
      await task();
      if (mounted && success != null) showCampusToast(context, success);
    } catch (e, stack) {
      _log(action, e, stack);
      if (mounted) showCampusToast(context, failure ?? '修改未保存，请重试');
    } finally {
      if (mounted) setState(() => _busy = null);
    }
  }

  Future<void> _toggle(bool value) async {
    try {
      await session.setEnabled(value);
    } catch (e, stack) {
      _log('toggle', e, stack);
      if (mounted) showCampusToast(context, '弹幕开关未保存');
    }
  }

  Future<void> _pick() async {
    final bytes = await pickAnimeSidecar(AnimeDanmakuParser.maxBytes);
    if (bytes == null || !mounted || session._disposed) return;
    await session.importFile(bytes);
    if (mounted) showCampusToast(context, '已导入 ${session._items.length} 条弹幕');
  }

  Future<void> _searchShows() async {
    final keyword = _search.text.trim();
    if (keyword.isEmpty || !session.enabled || session._gateway == null) return;
    final matches = await session.searchDanDan!(keyword).timeout(const Duration(seconds: 20));
    if (!mounted || !session.enabled || session._disposed) return;
    _selected = null;
    _matches = matches;
    _episodes = const [];
    if (_matches.isEmpty) showCampusToast(context, '未找到番剧');
  }

  Future<void> _expand(AnimeDanDanShow show) async {
    if (!session.enabled || session._gateway == null) return;
    final episodes = await show.episodes().timeout(const Duration(seconds: 20));
    if (!mounted || !session.enabled || session._disposed) return;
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
    if (session.mappedId != null && session.mappedId != id) {
      final ok = await showCampusConfirm(context, title: '更换弹幕分集？', message: '本集将改用弹弹play 分集 $id。', action: '更换');
      if (!ok || !mounted || session._disposed) return;
    }
    await session.mapEpisode(id);
    if (mounted) {
      _matches = const [];
      _selected = null;
      _episodes = const [];
      _mapping.clear();
    }
  }

  Future<void> _manage(BuildContext anchor, AnimeShieldRule rule) async {
    final remove = await showCampusMenu(
      anchor,
      items: const [
        CampusMenuItem(value: false, label: '编辑', icon: CampusIcons.edit),
        CampusMenuItem(value: true, label: '删除', icon: CampusIcons.delete, destructive: true),
      ],
    );
    if (remove == null || !mounted || session._disposed) return;
    if (!remove) {
      _patternInput.text = _pattern(rule);
      setState(() => _editing = rule);
      return;
    }
    final ok = await showCampusConfirm(
      context,
      title: '删除屏蔽词？',
      message: '将不再屏蔽「${rule.pattern}」。',
      action: '删除',
      destructive: true,
    );
    if (!ok || !mounted) return;
    await _run('delete', () async {
      await session._removeShield(rule);
      if (mounted && _editing == rule) _clearEditor();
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
      if (mounted) _message.clear();
    },
    success: room ? '已发送到房间' : '已加入本机弹幕',
    failure: room ? '发送失败，请检查房间连接' : '请输入弹幕内容',
  );

  Future<void> _addShield() async {
    await session.addShield(_patternInput.text, replace: _editing);
    if (mounted) _clearEditor();
  }

  Widget _input(
    TextEditingController input,
    String hint,
    String action,
    IconData icon,
    VoidCallback submit, {
    bool number = false,
    int limit = 100,
  }) => TextField(
    controller: input,
    enabled: _busy == null,
    maxLength: limit,
    keyboardType: number ? TextInputType.number : TextInputType.text,
    textInputAction: TextInputAction.done,
    decoration: InputDecoration(
      hintText: hint,
      counterText: '',
      suffixIcon: IconButton(tooltip: action, icon: CampusIcon(icon), onPressed: _busy == null ? submit : null),
    ),
    onSubmitted: (_) => submit(),
  );

  Widget _chip(String name, bool selected, ValueChanged<bool> change) => CampusGlassChip(
    label: name,
    selected: selected,
    leading: const CampusIcon(CampusIcons.filter, size: 16),
    onSelected: (value) {
      change(value);
      session._style();
      session._refresh();
    },
  );

  Widget _slider(
    String name,
    double value,
    double min,
    double max,
    int steps,
    ValueChanged<double> change, {
    bool save = true,
  }) => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      Text(name),
      Slider(
        value: value.clamp(min, max),
        min: min,
        max: max,
        divisions: steps,
        onChanged: (next) {
          change(next);
          session._style();
          session._refresh();
        },
        onChangeEnd: save
            ? (_) async {
                try {
                  await session._saveSettings();
                } catch (e, stack) {
                  _log('style', e, stack);
                  if (mounted) showCampusToast(context, '样式未保存');
                }
              }
            : null,
      ),
    ],
  );

  Widget _styles() {
    final style = session.controller.config;
    final speed = 8 / style.durationSec;
    return ExpansionTile(
      title: const Text('来源与样式'),
      leading: const CampusIcon(CampusIcons.filter),
      tilePadding: EdgeInsets.zero,
      children: [
        Wrap(
          spacing: CampusGap.small,
          runSpacing: CampusGap.small,
          children: [
            for (final source in AnimeDanmakuSource.values)
              _chip(
                switch (source) {
                  AnimeDanmakuSource.danDan => '弹弹play',
                  AnimeDanmakuSource.bilibili => '哔哩哔哩',
                  AnimeDanmakuSource.gamer => '巴哈姆特',
                  AnimeDanmakuSource.local => '本机',
                  AnimeDanmakuSource.room => '房间弹幕',
                },
                session._sources.contains(source),
                (on) {
                  if (on) {
                    session._sources.add(source);
                  } else {
                    session._sources.remove(source);
                    if (!session._onlineSources && session._loading && !session.offline) session._invalidate();
                  }
                },
              ),
          ],
        ),
        const Divider(),
        Wrap(
          spacing: CampusGap.small,
          runSpacing: CampusGap.small,
          children: [
            _chip('滚动', style.scroll, (v) => session._scroll = v),
            _chip('顶部', style.top, (v) => session._top = v),
            _chip('底部', style.bottom, (v) => session._bottom = v),
            _chip('彩色', style.color, (v) => session._color = v),
            _chip('粗体', session._bold, (v) => session._bold = v),
            _chip('允许重叠', style.massive, (v) => session._massive = v),
            _chip('合并重复', style.deduplication, (v) => session._merge = v),
            _chip('跟随倍速', style.followSpeed, (v) => session._followSpeed = v),
          ],
        ),
        const SizedBox(height: CampusGap.large),
        _slider(
          '字号 ${style.fontSize.round()}',
          style.fontSize,
          14,
          48,
          34,
          (v) => session._settings = session._settings.copyWith(danmakuFontSize: v),
        ),
        _slider(
          '描边 ${style.strokeWidth.toStringAsFixed(1)}',
          style.strokeWidth,
          0,
          3,
          6,
          (v) => session._stroke = v,
          save: false,
        ),
        _slider(
          '不透明度 ${(style.opacity * 100).round()}%',
          style.opacity,
          .1,
          1,
          18,
          (v) => session._settings = session._settings.copyWith(danmakuOpacity: v),
        ),
        _slider(
          '显示区域 ${(style.area * 100).round()}%',
          style.area,
          .125,
          1,
          7,
          (v) => session._settings = session._settings.copyWith(danmakuArea: v),
        ),
        _slider(
          '同屏最多 ${style.maxOnScreen} 条',
          style.maxOnScreen.toDouble(),
          10,
          200,
          19,
          (v) => session._onScreen = v.round(),
          save: false,
        ),
        _slider(
          '每秒最多 ${style.maxPerSecond} 条',
          style.maxPerSecond.toDouble(),
          1,
          60,
          59,
          (v) => session._perSecond = v.round(),
          save: false,
        ),
        _slider(
          '速度 ${speed.toStringAsFixed(2)}×',
          speed,
          .5,
          4,
          14,
          (v) => session._settings = session._settings.copyWith(danmakuSpeed: v),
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
    title: Text(session.mappedId == null ? '选择弹弹play 分集' : '弹弹play 分集 ${session.mappedId}'),
    leading: const CampusIcon(CampusIcons.episodes),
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

  Widget _offset() => Wrap(
    spacing: CampusGap.small,
    runSpacing: CampusGap.small,
    crossAxisAlignment: WrapCrossAlignment.center,
    children: [
      Text('偏移 ${session.offsetMs} ms'),
      for (final amount in [-500, 500, 0])
        TextButton.icon(
          onPressed: _busy != null
              ? null
              : () => _run('offset', () => session.setOffset(amount == 0 ? 0 : session.offsetMs + amount)),
          icon: CampusIcon(
            amount == 0
                ? CampusIcons.restore
                : amount < 0
                ? CampusIcons.previous
                : CampusIcons.next,
          ),
          label: Text(
            amount == 0
                ? '重置'
                : amount < 0
                ? '提前 0.5 秒'
                : '延后 0.5 秒',
          ),
        ),
    ],
  );

  @override
  Widget build(BuildContext context) => CampusSheetPanel(
    child: ListenableBuilder(
      listenable: session,
      builder: (_, _) => SingleChildScrollView(
        padding: const EdgeInsets.all(CampusGap.large),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          spacing: CampusGap.small,
          children: [
            SwitchListTile(
              contentPadding: EdgeInsets.zero,
              title: const Text('显示弹幕'),
              subtitle: session.enabled ? Text('共 ${session.count} 条') : null,
              secondary: session._loading || _busy != null
                  ? const CampusLoader(size: 24)
                  : const CampusIcon(CampusIcons.messages),
              value: session.enabled,
              onChanged: _toggle,
            ),
            if (session.error case final error?)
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
            if (session.enabled && !session.offline)
              if (session._gateway == null)
                const Text('弹弹play 未配置，可导入本地弹幕')
              else if (session._sources.contains(AnimeDanmakuSource.danDan))
                _map(),
            if (session.enabled &&
                !session.offline &&
                session._onlineSources &&
                session.sidecar?.call() != null &&
                session._loadedSidecar == null)
              OutlinedButton.icon(
                icon: const CampusIcon(CampusIcons.download),
                label: const Text('加载片源弹幕'),
                onPressed: _busy != null || session._loading
                    ? null
                    : () => _run('sidecar', () => session._load(sidecarOnly: true)),
              ),
            OutlinedButton.icon(
              icon: const CampusIcon(CampusIcons.installFile),
              label: const Text('导入 XML / JSON'),
              onPressed: _busy == null ? () => _run('import', _pick, failure: '弹幕导入失败，请检查文件') : null,
            ),
            if (session.enabled) ...[
              TextField(
                controller: _message,
                maxLength: 200,
                decoration: const InputDecoration(hintText: '写点什么', counterText: ''),
              ),
              Wrap(
                spacing: CampusGap.small,
                runSpacing: CampusGap.small,
                children: [
                  FilledButton.tonalIcon(
                    onPressed: _busy == null ? () => _send(false) : null,
                    label: const Text('本机弹幕'),
                    icon: const CampusIcon(CampusIcons.send),
                  ),
                  if (!session.offline && session.sendChat != null)
                    OutlinedButton.icon(
                      onPressed: _busy == null ? () => _send(true) : null,
                      label: const Text('房间聊天'),
                      icon: const CampusIcon(CampusIcons.messagesSelected),
                    ),
                ],
              ),
              _offset(),
              _styles(),
              _shields(),
            ],
          ],
        ),
      ),
    ),
  );
}
