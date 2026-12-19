/// 桌面卡只展示最近一次非隐身阅读，未携带图源、账号或封面地址。
final class MangaWidgetSnapshot {
  const MangaWidgetSnapshot({
    required this.hasReading,
    this.title = '',
    this.chapterName = '',
    this.pageLabel = '',
    this.mangaId,
    this.updatedAtMs = 0,
    this.emptyHint = '打开 SuperXD 继续阅读',
  });

  final bool hasReading;
  final String title;
  final String chapterName;
  final String pageLabel;
  final int? mangaId;
  final int updatedAtMs;
  final String emptyHint;

  Map<String, Object?> toJson() => {
    'hasReading': hasReading,
    'title': hasReading ? title : '',
    'chapterName': hasReading ? chapterName : '',
    'pageLabel': hasReading ? pageLabel : '',
    'mangaId': hasReading ? mangaId : null,
    'updatedAtMs': hasReading ? updatedAtMs : 0,
    'emptyHint': emptyHint,
  };
}

abstract interface class MangaWidgetPort {
  Future<void> publish(MangaWidgetSnapshot snapshot);
  Future<bool> openFormManager();
}
