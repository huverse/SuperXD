import 'dart:async';
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';

import 'package:superxd/domain/campus_log.dart';
import 'package:superxd/domain/manga_challenge.dart';
import 'package:superxd/domain/manga_library_models.dart';
import 'package:superxd/domain/manga_models.dart';
import 'package:superxd/domain/manga_ports.dart';
import 'package:superxd/domain/manga_reader_models.dart';
import 'package:superxd/domain/manga_remote_models.dart';
import 'package:superxd/domain/manga_settings_models.dart';
import 'package:superxd/domain/manga_workspace_port.dart';
import 'package:superxd/toolbox/manga/manga_service.dart';
import 'package:superxd/toolbox/manga/manga_ui.dart';
import 'package:superxd/toolbox/manga/reader/manga_reader_textures.dart';

/// 一个阅读路由持有一份会话。邻章预读清单，临近章末再预热下一章首页底图。
class MangaReaderController extends ChangeNotifier {
  MangaReaderController({
    required this._service,
    required int chapterId,
    this._filter = const MangaChapterFilter(sort: MangaChapterSort.number),
    bool? incognito,
    this._restart = false,
    this._onError,
  }) : _readerRevision = _service.readerRevision,
       _target = chapterId,
       _initialIncognito = incognito,
       preferences = MangaReaderPreferences(incognito: incognito ?? false);

  final MangaService _service;
  final MangaChapterFilter _filter;
  final bool? _initialIncognito;
  final bool _restart;
  final void Function(String message)? _onError;
  MangaWorkspacePort get _workspace => _service.workspace;
  int _target;
  final _neighbors = <int, Future<MangaReaderChapterSession?>>{};
  MangaReaderChapterSession? _nextChapter;
  MangaReaderTextures? _textures;
  MangaReaderChapterSession? session;
  MangaReaderPreferences preferences;
  MangaBookReaderSettings book = const MangaBookReaderSettings();
  bool? _remoteBook;
  bool loading = true;
  bool failed = false;
  MangaChallengeRequest? chapterChallenge;
  MangaChallengeRequest? pageChallenge(int index) => _textures?.challenge(index);
  bool bookmark = false;
  bool overlayVisible = true;
  bool _foreground = true;
  bool _changingBookmark = false;
  bool _finished = false;
  bool _listening = false;
  bool get expired => _readerRevision != _service.readerRevision;
  bool get _closed => _finished || expired;
  bool get incognito => preferences.incognito;
  bool get requiresPrivacy => incognito && _service.secureScreenMode != MangaSecureScreenMode.off;
  int get pageCount => session?.pages.length ?? 0;
  int pageIndex = 0;
  int jumpGeneration = 0;
  bool focusJumpInSpread = false;
  MangaChapterAnchor? initialAnchor;
  MangaReadingMode get mode => book.mode == MangaReadingMode.followDefault ? preferences.mode : book.mode;
  bool get continuous => mode == MangaReadingMode.webtoon || mode == MangaReadingMode.continuousVertical;
  MangaTapLayout get tapLayout =>
      continuous ? preferences.webtoonTapLayout ?? preferences.tapLayout : preferences.tapLayout;
  MangaChapterFilter get _chapterFilter => MangaChapterFilter(
    sort: _filter.sort,
    descending: _filter.descending,
    unread: preferences.skipFilteredChapters ? _filter.unread : MangaFilter.any,
    bookmarked: preferences.skipFilteredChapters ? _filter.bookmarked : MangaFilter.any,
    includeExcluded: !preferences.skipFilteredChapters || _filter.includeExcluded,
    skipRead: preferences.skipReadChapters,
    skipDuplicates: preferences.skipDuplicateChapters,
  );
  MangaReaderOrientation get orientation =>
      book.orientation == MangaReaderOrientation.followDefault ? preferences.orientation : book.orientation;

  Future<void>? _opening;
  Completer<void>? _cancelOpen;
  Completer<void>? _cancelNeighbor;
  int? _prefetchId;
  Future<void>? _closing;
  Future<void> _writes = Future.value();
  Timer? _saveTimer;
  Timer? _settingsTimer;
  Timer? _prefetchTimer;
  Future<void>? _prefetching;
  Future<void>? _reloading;
  Future<void>? _resetting;
  bool _preferencesChanged = false;
  int? _readerRevision;
  bool get _currentMode => !expired && !_service.applyingPrivacy;
  bool _bookChanged = false;
  final _readingTime = Stopwatch();
  MangaChapterAnchor? _anchor;
  int _sequence = 0;
  bool _completed = false;
  bool _progressChanged = false;
  String? _exitProgressError;
  String? get exitProgressError => _exitProgressError;

  void Function(bool forward)? onStep;
  bool _autoScrolling = false;
  // [人工决策-2026-12-30 22:20:15] 本章开启过自动滚动后，再唤出阅读栏才提供本书调速，矮窗隐藏。
  bool _autoScrollUsed = false;
  bool? _pageCompleted;
  Timer? _scrollTimer;
  Timer? _tapZoneTimer;
  MangaTapLayout? _previewLayout;
  bool get autoScrolling => _autoScrolling;
  bool get autoScrollUsed => _autoScrollUsed;
  bool get canAutoScroll => autoScrolling || (!_closed && !loading && !failed && _foreground && !_autoBlocked);
  bool get continuousAutoScroll => autoScrolling && continuous;
  int get autoScrollSeconds => book.autoScrollSeconds ?? preferences.autoScrollSeconds;
  bool get _autoBlocked {
    if (pageFailed(pageIndex)) return true;
    // 读屏可选中末组的前一页。排版前暂按页码判断，排版后以能否继续平移或翻组为准。
    final atEnd = _pageCompleted ?? (pageIndex == pageCount - 1);
    if (continuous) return atEnd;
    if (_textures?.failedSpread(pageIndex) ?? false) return true;
    return atEnd && session?.next == null;
  }
  bool get tapZonePreviewVisible => _tapZoneTimer != null;
  MangaTapLayout get previewLayout => _previewLayout ?? tapLayout;

  bool changesTapZone(MangaReaderPreferences value) =>
      value.tapLayout != preferences.tapLayout ||
      value.webtoonTapLayout != preferences.webtoonTapLayout ||
      value.invertTap != preferences.invertTap;

  void showTapZonePreview({MangaTapLayout? layout}) {
    if (_closed) return;
    _tapZoneTimer?.cancel();
    _previewLayout = layout;
    _tapZoneTimer = Timer(const Duration(milliseconds: 1200), () {
      _tapZoneTimer = null;
      _previewLayout = null;
      _changed();
    });
    _changed();
  }

  void _changed() {
    if (_closed) return;
    if (autoScrolling && _autoBlocked) _stopAutoScroll();
    notifyListeners();
  }

  void _error(String action, Object error, StackTrace stack, [String? message]) {
    campusLog('[MangaReader] action=$action errorType=${error.runtimeType}\n$stack');
    if (!_closed && message != null) _onError?.call(message);
  }

  void _remoteError(Object error) {
    if (!_closed && _foreground && error is MangaRemoteException && error.code != MangaErrorCode.cancelled) {
      if (error.challenge case final request?) _service.setNeedsVerification(request.sourceId, true);
      _onError?.call(mangaRemoteError(error, '图源访问失败'));
    }
  }

  Future<void> load({bool recheckOffline = false}) {
    if (_closed) return Future.value();
    if (!_listening) {
      _listening = true;
      _service.addListener(_checkRevision);
    }
    return _opening ??= _open(recheckOffline: recheckOffline).whenComplete(() => _opening = null);
  }

  Future<void> _open({required bool recheckOffline}) async {
    loading = true;
    failed = false;
    chapterChallenge = null;
    MangaReaderChapterSession? next;
    _changed();
    try {
      if (session == null) {
        final saved = await _workspace.readerPreferences();
        if (_closed) return;
        if (!_currentMode) throw StateError('阅读模式已变更');
        preferences = saved.copyWith(incognito: _initialIncognito);
        _changed();
      }
      final prefetched = recheckOffline ? null : _neighbors.remove(_target);
      await _releaseNeighbors();
      next = await prefetched;
      if (_closed) return;
      final filter = _chapterFilter;
      if (next == null) {
        final cancel = _cancelOpen = Completer<void>();
        next = await _workspace.openChapter(
          _target,
          filter: filter,
          cancel: cancel.future,
          requireDownload: recheckOffline,
          // 复验失败会释放所有预读。连续点选同一邻章仍由工作区按当前索引核对原件。
          verifyIndexedDownload: session?.next?.id == _target || session?.previous?.id == _target,
          incognito: incognito,
        );
      } else if (_checkNeighbors(filter)) {
        // 在预取后读完或标记了上一章，重新核对反向邻章，避免反向跳回已筛掉的章节。
        next = await _workspace.refreshReaderNeighbors(next, filter);
      }
      if (_closed) return;
      if (next.pages.isEmpty) throw const FormatException('本章没有可阅读的图片');
      if (session == null) {
        book = await _workspace.bookReaderSettings(next.chapter.mangaId);
        if (_closed) return;
      }
      await _resetting;
      if (_closed) return;
      await _textures?.close();
      if (_closed) return;
      await _release(session);
      if (_closed) {
        // 交接期间恢复了书库。旧章已经归还，候选章由 finally 归还。
        session = null;
        return;
      }
      _activate(next);
    } catch (error, stack) {
      if (_closed) return;
      // 目录状态与实际开章之间可能缺页或丢失授权。保留原章，只有图源验证仍需展示验证入口。
      final current = session;
      if (error is MangaRemoteException) chapterChallenge = error.challenge;
      if (current != null && chapterChallenge == null) {
        _target = current.chapter.id;
        initialAnchor = _anchor;
        if (_foreground && _anchor != null) _readingTime.start();
        final message = switch (error) {
          MangaException(code: MangaErrorCode.restricted) => '本章尚未下载',
          MangaRemoteException(code: MangaErrorCode.conflict) => '本章文件已变更，请核对离线文件',
          FormatException() => '本章内容不完整或格式异常',
          TimeoutException() => '打开章节超时，请重试',
          _ => mangaRemoteError(error, '无法切换章节，请重试'),
        };
        _error('change_chapter', error, stack, message);
        return;
      }
      failed = true;
      _error('open', error, stack);
      _remoteError(error);
    } finally {
      if (!identical(session, next)) await _release(next);
      _cancelOpen = null;
      loading = false;
      _changed();
    }
  }

  bool _checkNeighbors(MangaChapterFilter filter) =>
      filter.skipRead || filter.unread != MangaFilter.any || filter.bookmarked != MangaFilter.any;

  void _activate(MangaReaderChapterSession next, {MangaReaderWarmPage? warm}) {
    // 重读仅忽略第一章的已存位置，进度序号仍需承接旧锚点。
    final restart = _restart && session == null;
    if (session?.chapter.id != next.chapter.id) _autoScrollUsed = false;
    session = next;
    bookmark = next.chapter.bookmark;
    _textures = _newTextures(next.chapter.id);
    if (warm != null) _textures!.adopt(warm, next.revision);
    _anchor = null;
    _completed = false;
    _progressChanged = false;
    _readingTime.reset();
    initialAnchor = restart ? null : next.anchor;
    focusJumpInSpread = initialAnchor != null;
    _pageCompleted = null;
    _sequence = next.anchor?.sequence ?? 0;
    pageIndex = restart ? 0 : (initialAnchor?.pageIndex ?? next.chapter.data.lastPageRead).clamp(0, pageCount - 1);
    jumpGeneration++;
  }

  Future<void> _release(MangaReaderChapterSession? chapter) async {
    try {
      await chapter?.onClose?.call();
    } catch (error, stack) {
      _error('release_chapter', error, stack, '章节资源清理失败');
    }
  }

  Future<void> _releaseNeighbors({int? keep}) async {
    final pending = [for (final entry in _neighbors.entries) if (entry.key != keep) entry.value];
    _neighbors.clear();
    _nextChapter = null;
    await (_textures?.warming ?? _resetting);
    for (final item in pending) {
      await _release(await item);
    }
  }

  MangaReaderTextures _newTextures(int chapterId) => MangaReaderTextures(
    workspace: _workspace,
    chapterId: chapterId,
    lowMemory: preferences.lowMemory,
    incognito: incognito,
    onChanged: _changed,
    onOpenError: _remoteError,
  );

  // 先让首屏纹理上屏，空闲时再串行读取相邻章节清单，退后台或离章不再续提。
  void _scheduleNeighbors() {
    final current = session;
    if (current == null || _prefetchTimer != null || _prefetching != null || _reloading != null) return;
    final ids = [?current.next?.id, ?current.previous?.id].where((id) => !_neighbors.containsKey(id));
    if (ids.isEmpty) return;
    final id = ids.first;
    _prefetchTimer = Timer(const Duration(milliseconds: 500), () {
      _prefetchTimer = null;
      if (_closed || loading || failed || !_foreground || session != current) return;
      _prefetchId = id;
      final cancel = _cancelNeighbor = Completer<void>();
      final opening = _neighbors[id] = _openNeighbor(id, cancel);
      _prefetching = opening.then((chapter) {
        _prefetchId = null;
        _cancelNeighbor = null;
        _prefetching = null;
        if (cancel.isCompleted && chapter == null && _neighbors[id] == opening) {
          // 挂起取消的清单没有失败记录，恢复前台后可重新预读。
          _neighbors.removeWhere((key, _) => key == id);
        } else if (id == current.next?.id && _neighbors[id] == opening) {
          _nextChapter = chapter;
          if (!cancel.isCompleted) _warmNext();
        }
        if (!_closed && _foreground && !loading && !failed && session == current) _scheduleNeighbors();
      });
    });
  }

  void _warmNext() {
    final next = _nextChapter;
    if (_closed || !_foreground || loading || failed || _reloading != null || pageCount - pageIndex > 3) return;
    if (next == null || next.pages.isEmpty || next.chapter.id != session?.next?.id) return;
    _textures?.prefetchNext(next);
  }

  Future<MangaReaderChapterSession?> _openNeighbor(int id, Completer<void> cancel) async {
    try {
      final result = await _workspace.openChapter(
        id,
        filter: _chapterFilter,
        cancel: cancel.future,
        prefetch: true,
        verifyIndexedDownload: true,
        incognito: incognito,
      );
      if (cancel.isCompleted) {
        await _release(result);
        return null;
      }
      return result;
    } catch (error, stack) {
      // 预读不影响当前章；用户主动换章时才显示该章的错误。
      if (!cancel.isCompleted) _error('prefetch_chapter', error, stack);
      return null;
    }
  }

  void _stopPrefetch({int? keep}) {
    _textures?.cancelNext();
    _prefetchTimer?.cancel();
    _prefetchTimer = null;
    final cancel = _cancelNeighbor;
    if (cancel != null && !cancel.isCompleted && _prefetchId != keep) {
      cancel.complete();
    }
  }

  Future<void> changeChapter(bool forward) async {
    if (_reloading != null) await _reloading;
    final current = session;
    final chapter = forward ? current?.next : current?.previous;
    if (_closed || loading) return;
    if (chapter == null) {
      pauseAutoScroll();
      return;
    }
    await openChapter(chapter.id, recheckOffline: chapter.offline);
  }

  // 阅读路由只涉及同一本书，复用书名查询确定来源。下载限制仍在目录点选时读当前值。
  Future<String> bookTitle(int mangaId) async {
    final record = await _workspace.manga(mangaId);
    if (record == null) return '';
    _remoteBook = record.remoteInstanceId != null || !record.data.source.isLocal;
    return record.title;
  }

  // 邻章查询已按下载限制筛选，目录则保留全部章节。交接前核对，避免挂起当前画布后才发现不可读。
  Future<void> openDirectoryChapter(MangaChapterRecord chapter) async {
    final current = session?.chapter;
    if (_closed || loading || current == null || current.mangaId != chapter.mangaId || current.id == chapter.id) return;
    if (!chapter.offline && _remoteBook != false) {
      try {
        if (_remoteBook == null) await bookTitle(chapter.mangaId);
        if (_remoteBook == null) throw StateError('书目已失效');
        final offlineOnly = _remoteBook! && (await _workspace.preferences()).downloadedOnly;
        if (_closed || !_foreground || loading || session?.chapter.id != current.id) return;
        if (offlineOnly) {
          _onError?.call('本章尚未下载');
          return;
        }
      } catch (error, stack) {
        _error('check_chapter', error, stack, '无法核对章节下载状态');
        return;
      }
    }
    // 外部目录可在预读后失去授权、被替换或缺页。点选已下载章时重新查清单和文件。
    await openChapter(chapter.id, recheckOffline: chapter.offline);
  }

  Future<void> openChapter(int chapterId, {bool recheckOffline = false}) async {
    if (_reloading != null) await _reloading;
    if (_closed || loading || session?.chapter.id == chapterId) return;
    pauseAutoScroll();
    // 邻章游标没有可靠的离线标记。首页底图与清单共用这道核对，不依赖书名查询成功。
    final pending = _neighbors[chapterId];
    if (!recheckOffline && pending != null) {
      final current = session;
      bool stale() => _closed || !_foreground || loading || session != current ||
          _reloading != null || _neighbors[chapterId] != pending;
      final candidate = _nextChapter?.chapter.id == chapterId ? _nextChapter : await pending;
      if (stale()) return;
      if (candidate != null) {
        try {
          final reuse = _workspace.canReuseReaderPrefetch(candidate);
          recheckOffline = !(reuse is bool ? reuse : await reuse);
        } catch (error, stack) {
          if (!stale()) _error('check_neighbor', error, stack, '无法核对章节下载状态');
          return;
        }
        if (stale()) return;
      }
    }
    final next = recheckOffline ? null : _nextChapter;
    final warm = next?.chapter.id == chapterId ? _textures?.takeWarmPage(chapterId) : null;
    _stopPrefetch(keep: recheckOffline ? null : chapterId);
    _readingTime.stop();
    _target = chapterId;
    _flushSettings();
    if (warm != null && next != null) {
      // 旧章进度写盘、页句柄归还和邻章筛选都不挡新章首帧。再次换章和退出仍等待收尾。
      final retiring = _retireChapter(session, _textures!, chapterId);
      _activate(next, warm: warm);
      final pending = _trackReload(_checkNeighbors(_chapterFilter) ? _refreshNeighbors(retiring) : retiring);
      _changed();
      await pending;
      return;
    }
    // 新章清单通过校验后由 _open 关闭旧纹理和租约。提前挂起会清空仍可使用的底图。
    loading = true;
    _changed();
    await flushProgress();
    if (!_closed) await load(recheckOffline: recheckOffline);
  }

  Future<void> _retireChapter(MangaReaderChapterSession? previous, MangaReaderTextures textures, int keep) async {
    await Future.wait([flushProgress(), _releaseNeighbors(keep: keep), textures.close()]);
    await _release(previous);
  }

  void jumpToPage(int index, {bool focusInSpread = false}) {
    if (_closed || loading || index < 0 || index >= pageCount) return;
    pageIndex = index;
    focusJumpInSpread = focusInSpread;
    _pageCompleted = null;
    initialAnchor = null;
    jumpGeneration++;
    _warmNext();
    _changed();
  }

  void step(bool forward) {
    if (_closed || loading || failed || !_foreground) return;
    onStep?.call(forward);
  }

  void toggleOverlay() {
    overlayVisible = !overlayVisible;
    if (overlayVisible) pauseAutoScroll();
    _changed();
  }

  void hideOverlay() {
    if (!overlayVisible) return;
    overlayVisible = false;
    _changed();
  }

  void toggleAutoScroll() {
    if (autoScrolling) return pauseAutoScroll();
    if (!canAutoScroll) return;
    overlayVisible = false;
    _autoScrolling = true;
    _autoScrollUsed = true;
    _scheduleScroll();
    _changed();
  }

  // 连续阅读由视口按帧积分，分页才需要整秒定时器。
  void _scheduleScroll() {
    if (!autoScrolling) return;
    _scrollTimer?.cancel();
    _scrollTimer = continuous ? null : Timer.periodic(Duration(seconds: autoScrollSeconds), (_) => step(true));
  }

  void _stopAutoScroll() {
    _autoScrolling = false;
    _scrollTimer?.cancel();
    _scrollTimer = null;
  }

  void pauseAutoScroll() {
    if (!autoScrolling) return;
    _stopAutoScroll();
    _changed();
  }

  MangaReaderPageProbe? probe(int index) => _textures?.probe(index);
  ui.Rect? crop(int index) => preferences.cropBorders ? _textures?.crop(index) : null;
  bool pageFailed(int index) => _textures?.pageFailed(index) ?? false;
  void retryPage(int index) => _textures?.retryPage(index);
  ui.Image? image(int index, MangaReaderTileSpec spec) => _textures?.image(index, spec);
  ui.Image? baseImage(int index) => _textures?.baseImage(index);
  MangaReaderTileSpec? baseSpec(int index) => _textures?.baseSpec(index);
  List<({MangaReaderTileSpec spec, ui.Image image})> fallbackTiles(int index, MangaReaderTileSpec spec) =>
      _textures?.fallbackTiles(index, spec) ?? const [];
  List<({MangaReaderTileSpec spec, ui.Image image})> paintFallback(int index, MangaReaderTileSpec spec) =>
      _textures?.fallbackTiles(index, spec, painting: true) ?? const [];

  void prefetchPage(int? index) {
    if (_closed) return;
    if (index == null) {
      _textures?.clearPreview();
      return;
    }
    if (!_foreground || loading || failed) return;
    _textures?.prefetchPage(
      index,
      count: pageCount,
      cropBorders: preferences.cropBorders,
      webtoon: mode == MangaReadingMode.webtoon,
    );
  }

  void requestTiles(Map<int, List<MangaReaderTileSpec>> pages, {double velocity = 0}) {
    if (_closed || !_foreground || loading || failed) return;
    _textures?.request(
      pages,
      count: pageCount,
      velocity: velocity,
      cropBorders: preferences.cropBorders,
      webtoon: mode == MangaReadingMode.webtoon,
    );
  }

  // 请求中即可刷新页码。completed 表示自动翻页或滚动已到正文尽头，过渡卡按所在方向判断。
  // 完读提交由 reportAnchor 另行核对实际显示的图片。
  void showPage(int index, {bool? completed}) {
    if (_closed || !_foreground || loading || failed) return;
    if (pageIndex == index) {
      if (completed != null && completed != _pageCompleted) {
        final blocked = _autoBlocked;
        _pageCompleted = completed;
        if (blocked != _autoBlocked) _changed();
      }
      return;
    }
    _pageCompleted = completed;
    pageIndex = index;
    _warmNext();
    _changed();
  }

  // 只在已有图片显示时接收视口锚点，避免单纯打开损坏页或拖动预览就记为已读。
  void reportAnchor(MangaChapterAnchor anchor, {bool completed = false}) {
    if (_closed || !_foreground || loading || failed || session?.revision != anchor.revision) {
      return;
    }
    _scheduleNeighbors();
    showPage(anchor.pageIndex);
    _warmNext();
    if (incognito || !_currentMode) return;
    final previous = _anchor;
    final finished = completed && !_completed && pageIndex == pageCount - 1;
    if (!finished &&
        previous?.pageIndex == pageIndex &&
        previous?.x == anchor.x &&
        previous?.y == anchor.y &&
        previous?.half == anchor.half) {
      return;
    }
    _anchor = anchor;
    _readingTime.start();
    _progressChanged = true;
    _saveTimer?.cancel();
    if (finished) {
      _completed = true;
      unawaited(flushProgress());
    } else {
      _saveTimer = Timer(const Duration(seconds: 2), () => unawaited(flushProgress()));
    }
  }

  Future<void> flushProgress() {
    _saveTimer?.cancel();
    final current = session;
    final anchor = _anchor;
    final duration = _readingTime.elapsedMilliseconds;
    if (incognito || !_currentMode || current == null || anchor == null || (!_progressChanged && duration == 0)) {
      return _writes;
    }
    // 先截取本次时长，等待 SQLite 期间的阅读计入下一笔。结果未知时不重放同一增量。
    _readingTime.reset();
    _progressChanged = false;
    final commit = MangaReaderProgressCommit(
      chapterId: current.chapter.id,
      anchor: MangaChapterAnchor(
        pageIndex: anchor.pageIndex,
        revision: current.revision,
        sequence: ++_sequence,
        x: anchor.x,
        y: anchor.y,
        half: anchor.half,
      ),
      readAt: DateTime.now().toUtc().millisecondsSinceEpoch,
      readDuration: duration,
      completed: _completed,
    );
    return _writes = _writes.then((_) async {
      // 排队期间其他入口可能已切换无痕或恢复书库。只保留本阅读器切换前已截取的锚点。
      if (_readerRevision != _service.readerRevision || _service.privacyRecovery != null ||
          _service.applyingPrivacy && !incognito) {
        return;
      }
      var outcome = MangaWriteOutcome.unknown;
      try {
        outcome = await _workspace.commitReadingProgress(commit);
        if (outcome != MangaWriteOutcome.applied) throw StateError(outcome.name);
      } catch (error, stack) {
        final message = switch (outcome) {
          MangaWriteOutcome.unknown => '阅读进度保存结果未知，请核对',
          MangaWriteOutcome.partial => '阅读进度仅部分保存，请核对',
          _ => '阅读进度保存失败',
        };
        // 退场时防抖写入和已在队列中的提交都可能晚于页面销毁。只保留本次离场的提示。
        if (!_foreground || _closed) _exitProgressError = message;
        _error('progress', error, stack, message);
      }
    });
  }

  Future<void> _save(String action, String message, Future<void> Function() write) {
    return _writes = _writes.then((_) async {
      if (expired) return;
      try {
        await write();
      } catch (error, stack) {
        _error(action, error, stack, message);
      }
    });
  }

  Future<void> toggleBookmark() async {
    final current = session;
    if (current == null || _changingBookmark || loading || _closed) return;
    _changingBookmark = true;
    final value = !bookmark;
    await _save('bookmark', '章节书签保存失败', () async {
      await _workspace.setChapter(current.chapter.id, bookmark: value);
      if (session == current) bookmark = value;
    });
    _changingBookmark = false;
    _changed();
  }

  Future<void> setCover(int index) => _workspace.setCoverFromPage(session!.chapter.mangaId, session!.chapter.id, index);

  Future<Uri?> savePage(int index) => _service.exportReaderPage(session!.chapter.id, index);

  void setIncognito(bool value) => unawaited(updatePreferences(preferences.copyWith(incognito: value)));

  Future<void> updatePreferences(MangaReaderPreferences value) async {
    if (_closed) return;
    final switching = value.incognito != incognito;
    if (switching) {
      // 在切入隐身前截取正常会话末次可见锚点，后续隐身期间不再产生进度。
      if (!incognito) unawaited(flushProgress());
      _textures?.setIncognito(value.incognito);
      _stopPrefetch();
      _anchor = null;
      _completed = false;
      _progressChanged = false;
      _readingTime
        ..stop()
        ..reset();
    }
    final resetTextures = value.lowMemory != preferences.lowMemory;
    final preview = changesTapZone(value);
    // 在分页模式编辑条漫热区（或反过来）时，预览刚选的布局，实际点击仍跟随阅读模式。
    final previewLayout = value.webtoonTapLayout != preferences.webtoonTapLayout
        ? value.webtoonTapLayout ?? value.tapLayout
        : value.tapLayout != preferences.tapLayout ? value.tapLayout : null;
    final reload = value.skipReadChapters != preferences.skipReadChapters ||
        value.skipDuplicateChapters != preferences.skipDuplicateChapters ||
        value.skipFilteredChapters != preferences.skipFilteredChapters;
    final timing = (continuous, autoScrollSeconds);
    preferences = value;
    if (timing != (continuous, autoScrollSeconds)) _scheduleScroll();
    _preferencesChanged = true;
    if (switching) {
      _flushSettings(changeMode: true);
      _readerRevision = _service.readerRevision;
    } else {
      _scheduleSettings();
    }
    if (reload && session != null && !loading) {
      _stopPrefetch();
      unawaited(_trackReload(_refreshNeighbors(_reloading)));
    }
    if (preview) {
      showTapZonePreview(layout: previewLayout);
    } else {
      _changed();
    }
    if (resetTextures) {
      await (_resetting ??= _resetTextures().whenComplete(() => _resetting = null));
    }
    if (reload) await _reloading;
  }

  Future<void> _trackReload(Future<void> task) {
    late final Future<void> pending;
    pending = task.whenComplete(() {
      if (_reloading != pending) return;
      _reloading = null;
      _changed();
    });
    _reloading = pending;
    return pending;
  }

  // 筛选变化时只刷新本机章节游标，不重复访问图源或重置当前视口。
  Future<void> _refreshNeighbors(Future<void>? previous) async {
    await previous;
    try {
      await _releaseNeighbors();
      final current = session;
      if (_closed || current == null) return;
      final refreshed = await _workspace.refreshReaderNeighbors(current, _chapterFilter);
      if (!_closed && session == current) session = refreshed;
    } catch (error, stack) {
      _error('refresh_neighbors', error, stack, '章节筛选刷新失败');
    }
  }

  Future<void> _resetTextures() async {
    final previous = _textures;
    _textures = null;
    await previous?.close();
    if (!_closed && _textures == null && session != null) {
      _textures = _newTextures(session!.chapter.id);
      _changed();
    }
  }

  Future<void> updateBook(MangaBookReaderSettings value) async {
    if (_closed) return;
    final timing = (continuous, autoScrollSeconds);
    book = value;
    if (timing != (continuous, autoScrollSeconds)) _scheduleScroll();
    _bookChanged = true;
    _scheduleSettings();
    _changed();
  }

  void _scheduleSettings() {
    _settingsTimer?.cancel();
    _settingsTimer = Timer(const Duration(milliseconds: 240), _flushSettings);
  }

  void _flushSettings({bool changeMode = false}) {
    _settingsTimer?.cancel();
    if (expired) return;
    final id = session?.chapter.mangaId;
    final revision = _readerRevision;
    if (_preferencesChanged) {
      _preferencesChanged = false;
      final saving = _service.saveReaderSettings(
        preferences,
        changeMode: changeMode,
        expectedReaderRevision: changeMode ? null : revision,
      ).catchError((Object error, StackTrace stack) {
        _error('preferences', error, stack, '阅读偏好保存失败');
      });
      _writes = Future.wait([_writes, saving]).then((_) {});
    }
    if (_bookChanged && id != null) {
      _bookChanged = false;
      final value = book;
      unawaited(_save(
        'book',
        '漫画设置保存失败',
        () => _service.saveBookReaderSettings(id, value, expectedReaderRevision: revision),
      ));
    }
  }

  void setForeground(bool active, {bool keepTextures = false}) {
    if (_closed || _foreground == active) return;
    _foreground = active;
    if (!active) {
      pauseAutoScroll();
      _stopPrefetch(keep: loading ? _target : null);
      _readingTime.stop();
      _flushSettings();
      unawaited(flushProgress());
      if (!keepTextures) _textures?.suspend();
    } else {
      _exitProgressError = null;
      if (!incognito && _anchor != null && !loading && !failed) {
        _readingTime.start();
      }
      _changed();
    }
  }

  // 路由元素被复用时，旧控制器仍须归还资源，但不能再向原工作区提交。
  void detachService() {
    _readerRevision = null;
    _checkRevision();
  }

  // 恢复可能复用全部书号与章号。立即撤下旧画布和弹层，不能把旧会话升级到新代次。
  void _checkRevision() {
    if (!expired || _finished) return;
    notifyListeners();
    unawaited(close());
  }

  Future<void> close() => _closing ??= _finish();

  Future<void> _pruneCaches() async {
    try {
      await _workspace.pruneCaches();
    } catch (error, stack) {
      campusLog('[Manga] action=prune_page_cache errorType=${error.runtimeType}\n$stack');
    }
  }

  Future<void> _finish() async {
    _finished = true;
    if (_listening) _service.removeListener(_checkRevision);
    _tapZoneTimer?.cancel();
    _cancelOpen?.complete();
    _stopPrefetch();
    pauseAutoScroll();
    _readingTime.stop();
    _flushSettings();
    await Future.wait<void>([flushProgress(), ?_opening, ?_textures?.close(), ?_prefetching, ?_resetting, ?_reloading]);
    await _releaseNeighbors();
    await _release(session);
    session = null;
    _textures = null;
    if (!expired) {
      unawaited(_pruneCaches());
      _service.refresh();
    }
    super.dispose();
  }
}
