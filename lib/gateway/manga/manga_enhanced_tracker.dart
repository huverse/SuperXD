part of 'package:superxd/gateway/manga/manga_gateway_workspace.dart';

mixin _EnhancedTracker on _TrackerService {
  // 与阅读进度提交分开。网络或凭据失败仅影响本次回写，书库始终保留已经提交的阅读进度。
  Future<void> syncEnhancedRemoteProgress(int mangaId, {bool automatic = false}) async {
    if (_closed) throw _cancelled;
    if (!_http.network.allows(NetworkService.mangaRemote) || automatic && !_canTrack) throw _restricted;
    final book = await _gate(() => _db.remoteManga(mangaId));
    final binding = await _binding(book.instanceId);
    final provider = switch (binding.config?.kind) {
      MangaRemoteKind.komga => MangaTrackerProvider.komga,
      MangaRemoteKind.kavita => MangaTrackerProvider.kavita,
      MangaRemoteKind.suwayomi => MangaTrackerProvider.suwayomi,
      _ => throw _restricted,
    };
    await (_trackerWrites[provider] ??= Lock()).synchronized(
      () => binding.use((stop) async {
        final progress = await _gate(() async {
          if (automatic && !(await _db.maintenancePreferences()).autoTrack) throw _restricted;
          return _db.enhancedProgress(mangaId);
        });
        if (progress == null) {
          throw const MangaRemoteException('没有可回写的阅读进度', code: MangaErrorCode.sourceMissing);
        }
        if (progress.instanceId != book.instanceId || progress.mangaKey != book.manga.id) throw _changed;
        binding.check();
        await binding.connector.writeProgress(
          mangaKey: progress.mangaKey,
          chapterKey: progress.chapterKey,
          pageIndex: progress.page,
          read: progress.read,
          purpose: automatic ? MangaPurpose.track : MangaPurpose.browse,
          cancel: stop,
        );
        await _gate(() async {
          binding.check();
          if (progress != await _db.enhancedProgress(mangaId)) throw _changed;
          final prior = await _entry(mangaId, provider);
          final entry =
              prior ??
              MangaTrackerEntryView(
                mangaId: mangaId,
                provider: provider,
                // Komga 可用不透明的文本 ID，实际回写只取 remote_binding 的书和章节。
                mediaId: int.tryParse(progress.mangaKey) ?? mangaId,
                title: progress.title,
              );
          await _db.upsertTrackerEntry(
            entry.copyWith(
              lastChapterRead: max(entry.lastChapterRead, progress.read ? progress.number : 0),
              totalChapters: progress.total,
              status: progress.complete ? 3 : 2,
            ),
          );
        }, write: true);
      }),
    );
  }
}
