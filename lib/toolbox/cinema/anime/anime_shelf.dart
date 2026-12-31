import 'package:flutter/foundation.dart';

import 'package:superxd/domain/campus_log.dart';

enum AnimePosterDensity { grid, comfortable, cover }

typedef AnimeFollowFilter = ({String? group, Set<String> tags, bool unwatchedOnly, bool offlineOnly});

const AnimeFollowFilter kEmptyAnimeFollowFilter = (
  group: null,
  tags: <String>{},
  unwatchedOnly: false,
  offlineOnly: false,
);

enum AnimeHistoryScope { all, online, offline }

typedef AnimeBatchResult = ({int done, int failed});

typedef AnimeHistoryFollowResult = ({int added, int skipped, int failed});

enum AnimeShelfFailure { initial, refresh, append }

typedef AnimeShelfPage<T> = ({List<T> items, int nextOffset, bool hasMore});

/// 按原查询的偏移翻页。客户端筛选可能丢弃整页，下一页从尚未消费的第一项接续。
Future<AnimeShelfPage<T>> readAnimeShelfPage<T>(
  Future<List<T>> Function(int offset, int limit) read,
  int offset,
  int limit, {
  bool Function(T)? matches,
}) async {
  final items = <T>[];
  final batch = matches == null ? limit + 1 : 128;
  while (true) {
    final rows = await read(offset, batch);
    for (final row in rows) {
      if (matches == null || matches(row)) {
        if (items.length == limit) return (items: items, nextOffset: offset, hasMore: true);
        items.add(row);
      }
      offset++;
    }
    if (rows.length < batch) return (items: items, nextOffset: offset, hasMore: false);
  }
}

/// 一个查询对应一份货架。加载失败保留上次的内容和游标，清库时作废排队中的请求。
final class AnimeShelf<T> extends ChangeNotifier {
  AnimeShelf({required this._read, required this._run});

  static const pageSize = 40;
  final Future<AnimeShelfPage<T>> Function(int offset, int limit) _read;
  final Future<bool> Function(AsyncCallback task) _run;
  List<T> _items = const [];
  List<T> get items => _items;
  bool _loading = false;
  bool get loading => _loading;
  bool _hasMore = false;
  bool get hasMore => _hasMore;
  bool _loaded = false;
  AnimeShelfFailure? _failure;
  AnimeShelfFailure? get failure => _failure;
  bool get failed => _failure != null;
  bool get failedAppend => _failure == AnimeShelfFailure.append;
  int _offset = 0;
  int _generation = 0;
  bool _disposed = false;

  Future<bool> reload() => _load();

  Future<bool> more() => _loading || !_hasMore ? Future.value(false) : _load(append: true);

  /// 服务正在串行处理写入时直接回读，不能排在自己后面等待。
  Future<bool> refreshInQueue({bool keepPages = true}) {
    if (loading) {
      // 已受理的读取会在本次写入后执行，翻页改为重读，避免拼入旧查询。
      _restart = true;
      return Future.value(true);
    }
    return _load(inQueue: true, keepPages: keepPages);
  }

  bool _restart = false;

  Future<bool> _load({bool append = false, bool inQueue = false, bool keepPages = false}) async {
    if (_disposed) return false;
    final ticket = ++_generation;
    _loading = true;
    _failure = null;
    notifyListeners();
    Future<void> fetch() async {
      if (ticket != _generation) return;
      if (_restart) {
        append = false;
        _restart = false;
      }
      final limit = keepPages && items.length > pageSize ? items.length : pageSize;
      final page = await _read(append ? _offset : 0, limit);
      if (ticket != _generation) return;
      _items = List.unmodifiable([if (append) ...items, ...page.items]);
      _offset = page.nextOffset;
      _hasMore = page.hasMore;
      _loaded = true;
    }

    var ok = false;
    try {
      if (inQueue) {
        await fetch();
        ok = true;
      } else {
        ok = await _run(fetch);
      }
    } catch (error, stack) {
      campusLog('[Anime] action=read_shelf errorType=${error.runtimeType}\n$stack');
    } finally {
      if (ticket == _generation) {
        _loading = false;
        if (!ok) {
          // 追加失败保留游标。刷新失败可能已经切换筛选，不能拿旧游标拼接另一份查询。
          if (append) {
            _failure = AnimeShelfFailure.append;
          } else {
            _failure = _loaded ? AnimeShelfFailure.refresh : AnimeShelfFailure.initial;
            _restart = true;
          }
        }
        notifyListeners();
      }
    }
    return ok && ticket == _generation;
  }

  void reset() {
    _generation++;
    _items = const [];
    _offset = 0;
    _restart = _loading = _loaded = _hasMore = false;
    _failure = null;
    if (!_disposed) notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    _generation++;
    super.dispose();
  }
}
