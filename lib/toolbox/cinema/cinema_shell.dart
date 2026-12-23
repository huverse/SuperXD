import 'dart:async';

import 'package:flutter/material.dart';

import 'package:superxd/domain/anime_models.dart';
import 'package:superxd/domain/anime_workspace_port.dart';
import 'package:superxd/domain/campus_log.dart';
import 'package:superxd/domain/feature_flags.dart';
import 'package:superxd/theme/campus_loading.dart';
import 'package:superxd/theme/campus_transitions.dart';
import 'package:superxd/toolbox/cinema/anime/anime_shell_page.dart';
import 'package:superxd/toolbox/cinema/cinema_page.dart';
import 'package:superxd/toolbox/toolbox_runtime.dart';

// [人工决策-2026-12-23 19:05:06] D1 双模式共用电影院入口，按首次进入的顺序独立开库。
// 动漫直达不预热普通影院。普通规则与时长券出错时，切换按钮仍在顶栏。
class CinemaShell extends StatefulWidget {
  const CinemaShell({super.key, required this.runtime, this.initialMode});

  final ToolboxRuntime runtime;
  final CinemaMode? initialMode;

  @override
  State<CinemaShell> createState() => _CinemaShellState();
}

class _CinemaShellState extends State<CinemaShell> {
  late Key _normalKey;
  final _visited = <CinemaMode>{};
  StreamSubscription<void>? _features;
  late bool _enabled;
  CinemaMode? _mode;
  int _generation = 0;

  bool get _available => widget.runtime.features?.isOn(animeFlag) ?? animeFlag.fallback;

  @override
  void initState() {
    super.initState();
    _start();
  }

  @override
  void didUpdateWidget(CinemaShell oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.runtime != oldWidget.runtime || widget.initialMode != oldWidget.initialMode) {
      unawaited(_features?.cancel());
      _start();
    }
  }

  void _start() {
    _generation++;
    _normalKey = GlobalKey();
    _visited.clear();
    _enabled = _available;
    _features = widget.runtime.features?.changes.listen((_) {
      if (!mounted || _enabled == _available) return;
      // 开关变化只改变可用入口。已显示的普通页继续保留输入，关闭时立即释放动漫库。
      setState(() {
        _generation++;
        _enabled = _available;
        _visited.remove(CinemaMode.anime);
        _mode = CinemaMode.normal;
      });
    });
    final store = widget.runtime.cinemaModePrefStore;
    _mode = !_enabled ? CinemaMode.normal : widget.initialMode;
    if (_mode == null && store != null) {
      unawaited(_restore(store, _generation));
    } else {
      _mode ??= CinemaMode.normal;
      if (_enabled) unawaited(_remember(_mode!));
    }
  }

  Future<void> _restore(CinemaModePrefStore store, int generation) async {
    var mode = CinemaMode.normal;
    try {
      mode = switch (await store.loadStartupMode()) {
        CinemaStartupMode.normal => CinemaMode.normal,
        CinemaStartupMode.anime => CinemaMode.anime,
        CinemaStartupMode.rememberLast => await store.loadLastMode(),
      };
    } catch (error, stack) {
      campusLog('[Cinema] action=read_mode errorType=${error.runtimeType}\n$stack');
    }
    if (!mounted || generation != _generation) return;
    setState(() => _mode = mode);
    await _remember(mode);
  }

  Future<void> _remember(CinemaMode mode) async {
    try {
      await widget.runtime.cinemaModePrefStore?.saveLastMode(mode);
    } catch (error, stack) {
      campusLog('[Cinema] action=remember_mode errorType=${error.runtimeType}\n$stack');
      if (mounted && _mode == mode) showCampusToast(context, '未能记住上次模式');
    }
  }

  void _select(CinemaMode mode) {
    final previous = _mode;
    if (!_available || previous == null || previous == mode) return;
    FocusScope.of(context).unfocus();
    setState(() {
      _visited.add(previous);
      _mode = mode;
    });
    unawaited(_remember(mode));
  }

  @override
  void dispose() {
    unawaited(_features?.cancel());
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final runtime = widget.runtime;
    if (!_enabled) return CinemaPage(key: _normalKey, runtime: runtime);
    final current = _mode;
    if (current == null) return const Scaffold(body: Center(child: CampusLoading(label: '正在准备')));
    return Stack(
      fit: StackFit.expand,
      children: [
        for (final mode in CinemaMode.values)
          if (mode == current || _visited.contains(mode))
            Offstage(
              key: ValueKey(mode),
              offstage: current != mode,
              child: ExcludeFocus(
                excluding: current != mode,
                child: switch (mode) {
                  CinemaMode.normal => TickerMode(
                    enabled: current == mode,
                    child: CinemaPage(
                      key: _normalKey,
                      runtime: runtime,
                      onSwitchToAnime: () => _select(CinemaMode.anime),
                    ),
                  ),
                  CinemaMode.anime => AnimeShellPage(
                    key: ObjectKey(runtime),
                    runtime: runtime,
                    active: current == mode,
                    onSwitchToNormal: () => _select(CinemaMode.normal),
                  ),
                },
              ),
            ),
      ],
    );
  }
}
