import 'dart:async';

import 'package:flutter/material.dart';

import 'package:superxd/theme/campus_glass_menu.dart';
import 'package:superxd/theme/campus_transitions.dart';
import 'package:superxd/toolbox/cinema/anime/anime_service.dart';

/// 根导航器下的浮层不继承播放页的 Widget。按路由记录宿主，子弹层沿用同一会话。
class AnimePlayerOverlays {
  AnimePlayerOverlays({
    required this.service,
    required this.session,
    required this.alive,
    required this.onChanged,
  }) : _generation = service?.dataGeneration;

  final AnimeService? service;
  final Object? Function() session;
  final bool Function() alive;
  final VoidCallback onChanged;
  final int? _generation;
  static final _owners = Expando<AnimePlayerOverlays>();
  final _children = <Route<Object?>, Object?>{};
  VoidCallback? _stopWatching;
  int _revision = 0;
  ModalRoute<Object?>? _page;
  bool _disposed = false;
  int _holds = 0;
  bool get active => _holds > 0;

  void attach(BuildContext context) {
    final route = ModalRoute.of(context);
    if (route == null || route == _page) return;
    _stopWatching ??= service?.watchPlayerReset(dispose);
    _page = route;
    _owners[route] = this;
  }

  /// 用于从播放器发起并在异步回调中提交的动作（校准、编辑后恢复等）。
  static bool Function() capture(BuildContext context) {
    final route = ModalRoute.of(context);
    final host = route == null ? null : _owners[route];
    if (host == null) return () => true;
    final revision = host._revision;
    final captured = route == host._page ? host.session() : host._children[route];
    return () => host.valid && revision == host._revision && identical(captured, host.session());
  }

  bool get valid => !_disposed && alive() && service?.dataGeneration == _generation && _page?.isActive == true;

  static Route<Object?>? _top(NavigatorState navigator) {
    Route<Object?>? current;
    // 谓词始终在栈顶返回 true，不弹出页面。公共菜单和确认仅暴露 Future。
    navigator.popUntil((route) {
      current = route;
      return true;
    });
    return current;
  }

  /// Campus 弹层在返回 Future 前同步入栈。仅登记本次调用推入的浮层，保留其他业务页面。
  Future<T?> _run<T>(BuildContext context, Future<T?> Function() open) async {
    if (!valid || !context.mounted) return null;
    final parent = ModalRoute.of(context);
    final captured = session();
    final revision = _revision;
    if (parent != _page && (!_children.containsKey(parent) || !identical(captured, _children[parent]))) return null;
    final navigator = Navigator.of(context, rootNavigator: true);
    final before = _top(navigator);
    if (parent?.isCurrent != true && !_children.containsKey(before)) return null;
    if (_holds++ == 0) onChanged();
    try {
      final result = open();
      final child = _top(navigator);
      if (child is PopupRoute<Object?> && child != before) {
        _owners[child] = this;
        _children[child] = captured;
        service?.trackRoute(child);
        unawaited(child.popped.then((_) {
          _children.remove(child);
        }));
      }
      final value = await result;
      if (!valid || revision != _revision || !context.mounted || before?.isCurrent != true) return null;
      return identical(captured, session()) ? value : null;
    } finally {
      if (--_holds == 0 && valid) onChanged();
    }
  }

  void dispose() {
    if (_disposed) return;
    _disposed = true;
    _stopWatching?.call();
    dismiss();
  }

  void dismiss() {
    _revision++;
    final children = _children.keys.toList().reversed;
    _children.clear();
    // 播放页可在整个导航器被替换时卸载，等导航器解除构建锁。
    if (children.isEmpty) return;
    scheduleMicrotask(() {
      for (final route in children) {
        if (route.isActive && route.navigator?.mounted == true) route.navigator!.removeRoute(route);
      }
    });
  }
}

Future<T?> _present<T>(BuildContext context, Future<T?> Function() open) {
  if (!context.mounted) return Future.value();
  final route = ModalRoute.of(context);
  final host = route == null ? null : AnimePlayerOverlays._owners[route];
  return host == null ? open() : host._run(context, open);
}

Future<T?> showAnimePlayerSheet<T>({
  required BuildContext context,
  required WidgetBuilder builder,
  AnimeService? service,
}) => _present(
  context,
  () => service?.pushSheet<T>(context, builder) ?? showCampusSheet<T>(context: context, builder: builder),
);

Future<T?> showAnimePlayerDialog<T>({required BuildContext context, required WidgetBuilder builder}) =>
    _present(context, () => showCampusDialog<T>(context: context, builder: builder));

Future<T?> showAnimePlayerMenu<T>(BuildContext context, {required List<CampusMenuItem<T>> items, T? selected}) =>
    _present(context, () => showCampusMenu(context, items: items, selected: selected));

Future<bool> showAnimePlayerConfirm(
  BuildContext context, {
  required String title,
  required String message,
  required String action,
  String cancel = '取消',
  bool destructive = false,
}) async =>
    await _present<bool>(
      context,
      () => showCampusConfirm(
        context,
        title: title,
        message: message,
        action: action,
        cancel: cancel,
        destructive: destructive,
      ),
    ) == true;
