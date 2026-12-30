import 'dart:convert';

import 'package:superxd/domain/anime_media_resolve.dart';
import 'package:superxd/domain/anime_models.dart';
import 'package:superxd/domain/anime_sync_models.dart';
import 'package:superxd/domain/campus_clock.dart';
import 'package:superxd/domain/campus_gateway.dart';
import 'package:superxd/domain/manga_remote_models.dart';
import 'package:superxd/domain/schedule_edit.dart';
import 'package:superxd/domain/schedule_store.dart';
import 'package:superxd/domain/week.dart';

// 功能性私信的分享卡片：每种卡片有类型名与版本号，收到不认识的类型或更高版本时显示“请更新应用”，不崩溃。
// 卡片来自好友设备，属于外部输入：解码一律走 decodeShareCard 做边界校验，失败抛 ShareCardException。
// 新增卡片类型：在这里加子类与编解码，再在页面 share_card_view.dart 加渲染；旧客户端会落到 UnknownShare。

class ShareCardException implements Exception {
  const ShareCardException(this.message);
  final String message;
  @override
  String toString() => message;
}

sealed class ShareCard {
  const ShareCard();
  String get type;
  int get version;
  Map<String, Object?> toBody();
}

// [人工决策-2026-10-04 16:44:36] 课表分享为一次性快照（之后改了要再发一次），不做持续共享；首批卡片为课表、界面配置、短视频。
// 课表快照：发送时的某学期课表、开学日与作息。接收方可查看、与自己的课表对比共同空闲，也可导入自己的课表
// （整份替换或挑几门加进来，10-19 用户选定，人工决策见 page/schedule_import.dart）。
class ScheduleShare extends ShareCard {
  const ScheduleShare({required this.term, required this.courses, required this.bells, this.termStartDate});
  static const typeName = 'schedule';
  final TermRef term;
  final String? termStartDate;
  final List<CourseRecord> courses;
  final List<BellPeriod> bells;
  @override
  String get type => typeName;
  @override
  int get version => 1;

  @override
  Map<String, Object?> toBody() => {
    'term': term.toJson(),
    'termStartDate': termStartDate,
    // localId 是随机 uuid，不含个人信息；自建课程靠它区分同名课，须一并发出，否则接收方校验报“课程标识重复”。
    'courses': [for (final course in courses) course.toJson()],
    'bells': [for (final bell in bells) {'period': bell.period, 'dayPart': bell.dayPart, 'dayPartCode': bell.dayPartCode, 'start': bell.start, 'end': bell.end}],
  };
}

// 短视频：只分享作品原链接与标题作者，不分享会过期的媒体直链与封面（封面在对方设备上自动加载会把对方 IP 暴露给第三方图床）；
// 接收方打开时经自己同意的解析来源重新解析。
class VideoShare extends ShareCard {
  const VideoShare({required this.sourceUrl, required this.title, required this.author, required this.platform, required this.kind});
  static const typeName = 'video';
  final String sourceUrl;
  final String title;
  final String author;
  final String platform;
  // video 或 gallery。
  final String kind;
  @override
  String get type => typeName;
  @override
  int get version => 1;

  @override
  Map<String, Object?> toBody() => {'sourceUrl': sourceUrl, 'title': title, 'author': author, 'platform': platform, 'kind': kind};
}

final _privateParameter = RegExp(
  r'token|key|auth|pass(?:word|wd)?|secret|signature|session|cookie|credential|^sig$',
  caseSensitive: false,
);

/// 只有已确认的公开 HTTPS 页面可随书单发送。客户端不解析 DNS，不主动访问。
bool isPublicMangaUrl(String raw) {
  if (raw.length > 4096 || RegExp(r'[\s\\\x00-\x1f\x7f]|%(?![a-f\d]{2})', caseSensitive: false).hasMatch(raw)) {
    return false;
  }
  try {
    final uri = Uri.parse(raw);
    if (uri.hasFragment ||
        uri.userInfo.isNotEmpty ||
        uri.queryParametersAll.keys.any(_privateParameter.hasMatch) ||
        RegExp(
          r'(?:token|key|auth|password|secret|credential)=',
          caseSensitive: false,
        ).hasMatch(Uri.decodeComponent(raw))) {
      return false;
    }
    mangaHttpsOrigin(raw.split('?').first);
    return true;
  } on MangaRemoteException {
    return false;
  } on FormatException {
    return false;
  } on ArgumentError {
    return false;
  }
}

final class MangaReadingListItem {
  const MangaReadingListItem({
    required this.title,
    this.author = '',
    this.status = 0,
    this.chapterCount = 0,
    this.referenceUrl,
  });

  final String title;
  final String author;
  final int status;
  final int chapterCount;
  final String? referenceUrl;

  Map<String, Object?> toJson() => {
    'title': title,
    'author': author,
    'status': status,
    'chapterCount': chapterCount,
    if (referenceUrl?.isNotEmpty == true) 'referenceUrl': referenceUrl,
  };
}

final class MangaReadingListShare extends ShareCard {
  MangaReadingListShare({required this.listTitle, required List<MangaReadingListItem> items, required this.createdAt})
    : items = List.unmodifiable(items) {
    if (items.isEmpty || items.length > maxItems) throw const ShareCardException('书单需包含 1 到 20 本漫画');
    void label(String text) {
      if (!safeMangaRemoteText(text) || _privateLabel.hasMatch(text)) throw const ShareCardException('请检查书单标题和作者');
    }

    label(listTitle);
    for (final item in this.items) {
      label(item.title);
      if (item.author.isNotEmpty) label(item.author);
      if (item.chapterCount < 0 || item.referenceUrl?.isNotEmpty == true && !isPublicMangaUrl(item.referenceUrl!)) {
        throw const ShareCardException('书单章节数或公开链接无效');
      }
    }
    encodeShareCard(this);
  }

  static const typeName = 'manga_reading_list';
  static const maxItems = 20;
  static const maxBytes = 16 * 1024;
  static final _privateLabel = RegExp(r'[\u2028\u2029]|(?:secret|key|auth)\s*[=:]', caseSensitive: false);

  final String listTitle;
  final List<MangaReadingListItem> items;
  final DateTime createdAt;
  @override
  String get type => typeName;
  @override
  int get version => 1;
  @override
  Map<String, Object?> toBody() => {
    'listTitle': listTitle,
    'items': [for (final item in items) item.toJson()],
    'createdAt': createdAt.toUtc().toIso8601String(),
  };

  String toPublicShareText() {
    final text = StringBuffer(listTitle);
    for (final (index, book) in items.indexed) {
      text.write('\n${index + 1}. ${book.title}');
      if (book.author.isNotEmpty) text.write(' · ${book.author}');
      if (book.chapterCount > 0) text.write(' · ${book.chapterCount} 章');
      if (book.referenceUrl?.isNotEmpty == true) text.write('\n${book.referenceUrl}');
    }
    final result = text.toString();
    if (utf8.encode(result).length > maxBytes) throw const ShareCardException('书单超过 16 KiB');
    return result;
  }
}

void _checkReadingListBytes(Map<String, Object?> json) {
  try {
    if (utf8.encode(jsonEncode(json)).length <= MangaReadingListShare.maxBytes) return;
  } on JsonUnsupportedObjectError {
    throw const ShareCardException('书单格式不正确');
  }
  throw const ShareCardException('书单超过 16 KiB');
}

MangaReadingListShare _readingList(Map<String, Object?> json, Map<String, Object?> body) {
  _checkReadingListBytes(json);
  final date = DateTime.tryParse(_text(body['createdAt'], '分享时间', max: 48));
  if (date == null || !date.isUtc) throw const ShareCardException('分享时间无效');
  final items = <MangaReadingListItem>[];
  for (final raw in _list(body['items'], '书目', max: MangaReadingListShare.maxItems)) {
    final item = _map(raw, '书目');
    items.add(
      MangaReadingListItem(
        title: _text(item['title'], '书名', max: 512),
        author: _text(item['author'] ?? '', '作者', max: 512, allowEmpty: true),
        status: _integer(item['status'] ?? 0, '状态', min: -0x8000000000000000, max: 0x7fffffffffffffff),
        chapterCount: _integer(item['chapterCount'] ?? 0, '章节总数', min: 0, max: 0x7fffffffffffffff),
        referenceUrl: item['referenceUrl'] == null
            ? null
            : _text(item['referenceUrl'], '参考链接', max: 4096, allowEmpty: true),
      ),
    );
  }
  return MangaReadingListShare(listTitle: _text(body['listTitle'], '书单名称', max: 512), items: items, createdAt: date);
}

final _privateAnimeText = RegExp(
  r'[\x7f-\x9f\u200b-\u200f\u2028-\u202e\u2066-\u2069\ufeff\\]|%[\da-f]{2}|//|www\.|'
  r'(?:^|[\s=])/[^\s/]+/|\beyJ[\w-]+\.[\w-]+\.[\w-]+|\bSXDA-|'
  r'(?:https?|file|data|fd|content|blob|javascript):|-----BEGIN|'
  r'(?:cookie|token|password|passwd|passphrase|authorization|credential|sessionid|secret|private[ _-]?key|api[ _-]?key)\b|'
  r'(?:key|auth|pass|pwd|sig|sign|signature|session|session[_-]?id|sid|sessdata|csrf|密码|口令|密钥)\s*[:=：]|'
  r'\.(?:m3u8?|mp4|mkv|ts|mpd|webm|mov|flv|m4[vs]|avi)\b',
  caseSensitive: false,
);

/// 标题、房间名等同样来自第三方，不能借展示字段带出地址或认证信息。
bool isPublicAnimeLabel(String text, {int maxLength = 512}) =>
    safeMangaRemoteText(text, maxLength: maxLength) && !_privateAnimeText.hasMatch(text);

bool _publicAnimeHost(String value) {
  final host = value.toLowerCase();
  return validMangaDnsHost(host) && campusPublicUrl('https://$host', allowedHosts: {host}) != null;
}

// 参考页只保留公开标识和语言。拒绝任意跳转参数、签名路径与二次编码，不访问链接。
bool _publicAnimePage(String raw) {
  if (!isPublicMangaUrl(raw)) return false;
  final uri = Uri.parse(raw);
  if (!_publicAnimeHost(uri.host)) return false;
  // 先核对原文，防止 Uri 折叠点段或忽略空参数名时隐藏敏感字段。
  if (RegExp(r'/(?:\.|%2e){1,2}(?:/|\?|$)|[?&]=', caseSensitive: false).hasMatch(raw)) return false;
  for (final segment in uri.pathSegments) {
    if (segment.isEmpty) continue;
    if (!isPublicAnimeLabel(segment, maxLength: 128) ||
        _privateParameter.hasMatch(segment) ||
        RegExp(r'[?&;=:#@/]').hasMatch(segment)) {
      return false;
    }
  }
  return uri.queryParametersAll.entries.every((entry) {
    if (entry.value.length != 1) return false;
    return switch (entry.key) {
      'id' || 'page' || 'subject_id' => RegExp(r'^\d{1,10}$').hasMatch(entry.value.single),
      'lang' => RegExp(r'^[a-zA-Z]{2,3}(?:-[a-zA-Z]{2,4})?$').hasMatch(entry.value.single),
      _ => false,
    };
  });
}

// 未知版本仍按 UnknownShare 处理，已知版本拒绝夹带额外字段。
void _animeFields(Map<String, Object?> map, Set<String> names) {
  if (map.length > names.length || !names.containsAll(map.keys)) {
    throw const ShareCardException('动漫卡片字段不正确');
  }
}

void _animeBytes(Map<String, Object?> json, int limit) {
  if (utf8.encode(jsonEncode(json)).length > limit) throw const ShareCardException('动漫卡片过大');
}

final class AnimeWatchListItem {
  const AnimeWatchListItem({
    required this.title,
    this.bangumiId,
    this.status = AnimeFollowStatus.watching,
    this.watchedEpisodes = 0,
    this.totalEpisodes = 0,
    this.referenceUrl,
  });

  final String title;
  final int? bangumiId;
  final AnimeFollowStatus status;
  final int watchedEpisodes;
  final int totalEpisodes;
  final String? referenceUrl;

  Map<String, Object?> toJson() => {
    'title': title,
    'bangumiId': ?bangumiId,
    'status': status.name,
    'watchedEpisodes': watchedEpisodes,
    'totalEpisodes': totalEpisodes,
    'referenceUrl': ?referenceUrl,
  };

  factory AnimeWatchListItem._read(Map<String, Object?> row) {
    _animeFields(row, const {'title', 'bangumiId', 'status', 'watchedEpisodes', 'totalEpisodes', 'referenceUrl'});
    final status = AnimeFollowStatus.values.where((item) => item.name == row['status']).firstOrNull;
    if (status == null) throw const ShareCardException('追番状态无效');
    return AnimeWatchListItem(
      title: _text(row['title'], '番剧名', max: 256),
      bangumiId: row['bangumiId'] == null ? null : _integer(row['bangumiId'], '条目编号', min: 1, max: 0x7fffffff),
      status: status,
      watchedEpisodes: _integer(row['watchedEpisodes'], '已看集数', min: 0, max: 0x7fffffff),
      totalEpisodes: _integer(row['totalEpisodes'], '总集数', min: 0, max: 0x7fffffff),
      referenceUrl: row['referenceUrl'] == null ? null : _text(row['referenceUrl'], '参考页', max: 2048),
    );
  }
}

final class AnimeWatchListShare extends ShareCard {
  AnimeWatchListShare({required List<AnimeWatchListItem> items}) : items = List.unmodifiable(items.take(maxItems + 1)) {
    if (this.items.isEmpty || this.items.length > maxItems) throw const ShareCardException('番单需包含 1 到 20 部番剧');
    for (final item in this.items) {
      final id = item.bangumiId;
      final url = item.referenceUrl;
      if (!isPublicAnimeLabel(item.title, maxLength: 256) ||
          !AnimeSyncLocalFollow.isPortableTitle(item.title) ||
          item.status == AnimeFollowStatus.none ||
          id != null && (id < 1 || id > 0x7fffffff) ||
          item.watchedEpisodes < 0 || item.watchedEpisodes > 0x7fffffff ||
          item.totalEpisodes < 0 || item.totalEpisodes > 0x7fffffff ||
          item.totalEpisodes > 0 && item.watchedEpisodes > item.totalEpisodes ||
          url != null && (url.length > 2048 || !_publicAnimePage(url))) {
        throw const ShareCardException('请检查番剧名称、状态、集数和公开参考页');
      }
    }
    encodeShareCard(this);
  }

  static const typeName = 'anime_watch_list';
  static const maxItems = 20;
  static const maxBytes = 16 * 1024;
  final List<AnimeWatchListItem> items;
  @override
  String get type => typeName;
  @override
  int get version => 1;
  @override
  Map<String, Object?> toBody() => {'items': [for (final item in items) item.toJson()]};

  String toPublicShareText() {
    final text = StringBuffer('我的番单');
    for (final (index, item) in items.indexed) {
      text.write('\n${index + 1}. ${item.title} · ${item.status.label} · ${item.watchedEpisodes}');
      if (item.totalEpisodes > 0) text.write('/${item.totalEpisodes}');
      text.write(' 集');
      if (item.referenceUrl != null) text.write('\n${item.referenceUrl}');
    }
    return text.toString();
  }
}

final class AnimeSyncPlayShare extends ShareCard {
  AnimeSyncPlayShare({
    required this.host,
    required this.port,
    required this.room,
    required this.title,
    required this.episodeId,
    required this.episodeLabel,
    this.startTls = false,
  }) {
    if (host.length > 253 || !_publicAnimeHost(host) ||
        port < 1 || port > 65535 ||
        !isPublicAnimeLabel(room, maxLength: 64) || room != room.trim() ||
        !isPublicAnimeLabel(title) || !isPublicAnimeLabel(episodeLabel, maxLength: 64) ||
        !RegExp(r'^[A-Za-z0-9._:-]{1,64}$').hasMatch(episodeId) || !isPublicAnimeLabel(episodeId)) {
      throw const ShareCardException('一起看邀请信息无效');
    }
    encodeShareCard(this);
  }

  static const typeName = 'anime_syncplay_invite';
  static const maxBytes = 4 * 1024;
  final String host, room, title, episodeId, episodeLabel;
  final int port;
  final bool startTls;
  Uri get endpoint => Uri(scheme: startTls ? 'starttls' : 'tls', host: host, port: port);

  // v1 卡片没有番剧编号和剪辑片长。片名和集号只用于选择预填目标，
  // 房间控制仍以播放器实际的番剧、分集和片长三项身份为准。
  bool matchesSubject(AnimeSubject subject) =>
      [subject.title, subject.titleCn, ...subject.aliases].any((name) => name.trim() == title.trim());

  bool matchesEpisode(AnimeSubject subject, AnimeEpisode episode) =>
      episode.subjectId == subject.subjectId && episode.episodeId == episodeId && matchesSubject(subject);

  @override
  String get type => typeName;
  @override
  int get version => 1;
  @override
  Map<String, Object?> toBody() => {
    'host': host, 'port': port, 'startTls': startTls, 'room': room,
    'title': title, 'episodeId': episodeId, 'episodeLabel': episodeLabel,
  };

  String toPublicShareText() => '一起看 · $title · $episodeLabel\n$endpoint\n房间名 $room\n分集 $episodeId';
}

ShareCard _animeCard(Map<String, Object?> json, Map<String, Object?> body) {
  _animeFields(json, const {'type', 'version', 'body'});
  if (json['type'] == AnimeWatchListShare.typeName) {
    _animeFields(body, const {'items'});
    final rows = _list(body['items'], '番单', max: AnimeWatchListShare.maxItems);
    final card = AnimeWatchListShare(items: [for (final row in rows) AnimeWatchListItem._read(_map(row, '番剧'))]);
    _animeBytes(json, AnimeWatchListShare.maxBytes);
    return card;
  }
  _animeFields(body, const {'host', 'port', 'startTls', 'room', 'title', 'episodeId', 'episodeLabel'});
  final startTls = body['startTls'];
  if (startTls is! bool) throw const ShareCardException('一起看连接方式无效');
  return AnimeSyncPlayShare(
    host: _text(body['host'], '主机名', max: 253),
    port: _integer(body['port'], '端口', min: 1, max: 65535),
    room: _text(body['room'], '房间名', max: 64),
    title: _text(body['title'], '番剧名', max: 512),
    episodeId: _text(body['episodeId'], '分集编号', max: 64),
    episodeLabel: _text(body['episodeLabel'], '分集名', max: 64),
    startTls: startTls,
  );
}

// 本版本不认识的卡片：原样保留类型与版本，界面提示更新应用。
// 已删掉的卡片类型（[人工决策-2026-11-16 17:05:21] 用户选定删掉私信里的「界面配置」卡片，取代上面 10-04 那条首批卡片里的界面配置）：
// 收到旧版本发来的照样解开、显示「已不再支持」，不提示更新应用、也不能再发。
class RetiredShare extends ShareCard {
  const RetiredShare({required this.type, required this.version});
  @override
  final String type;
  @override
  final int version;
  @override
  Map<String, Object?> toBody() => const {};
}

// 删掉的类型名：发出后不复用。
const retiredShareTypes = {'appearance'};

class UnknownShare extends ShareCard {
  const UnknownShare({required this.type, required this.version});
  @override
  final String type;
  @override
  final int version;
  @override
  Map<String, Object?> toBody() => const {};
}

Map<String, Object?> encodeShareCard(ShareCard card) {
  if (card is UnknownShare || card is RetiredShare) throw const ShareCardException('不能发送未知卡片');
  final json = {'type': card.type, 'version': card.version, 'body': card.toBody()};
  if (card is MangaReadingListShare) _checkReadingListBytes(json);
  if (card is AnimeWatchListShare) _animeBytes(json, AnimeWatchListShare.maxBytes);
  if (card is AnimeSyncPlayShare) _animeBytes(json, AnimeSyncPlayShare.maxBytes);
  return json;
}

ShareCard decodeShareCard(Object? json) {
  final map = _map(json, '卡片');
  final type = _text(map['type'], '卡片类型', max: 40);
  final version = _integer(map['version'], '卡片版本', min: 1, max: 1 << 30);
  final body = _map(map['body'], '卡片内容');
  return switch (type) {
    AnimeWatchListShare.typeName || AnimeSyncPlayShare.typeName when version == 1 => _animeCard(map, body),
    MangaReadingListShare.typeName when version == 1 => _readingList(map, body),
    ScheduleShare.typeName when version == 1 => _schedule(body),
    final retired when retiredShareTypes.contains(retired) => RetiredShare(type: type, version: version),
    VideoShare.typeName when version == 1 => _video(body),
    _ => UnknownShare(type: type, version: version),
  };
}

// 消息列表里的一行预览。
String shareCardSummary(ShareCard card) => switch (card) {
  AnimeWatchListShare(:final items) => '[番单] ${items.first.title} · ${items.length} 部',
  AnimeSyncPlayShare(:final title) => '[一起看] $title',
  MangaReadingListShare(:final listTitle) => '[书单] $listTitle',
  ScheduleShare(:final term) => '[课表] ${term.label.isEmpty ? term.key : term.label}',
  RetiredShare() => '[已不再支持的卡片]',
  VideoShare(:final title) => '[视频] ${title.isEmpty ? '作品分享' : title}',
  UnknownShare() => '[新版本消息] 请更新应用后查看',
};

ScheduleShare _schedule(Map<String, Object?> body) {
  final termJson = _map(body['term'], '学期');
  final term = TermRef(xn: _text(termJson['xn'], '学年', max: 40), xq: _text(termJson['xq'], '学期', max: 40), label: _text(termJson['label'], '学期名称', max: 100, allowEmpty: true));
  final start = body['termStartDate'];
  String? termStartDate;
  if (start != null) {
    termStartDate = _text(start, '开学日', max: 10);
    try {
      parseIsoDate(termStartDate);
    } on FormatException {
      throw const ShareCardException('开学日格式不正确');
    }
  }
  final courseList = _list(body['courses'], '课程', max: maxScheduleCourses);
  final List<CourseRecord> courses;
  try {
    courses = [
      for (final item in courseList) _course(_map(item, '课程')),
    ];
    validateSchedule(courses);
  } on ScheduleValidation catch (error) {
    throw ShareCardException(error.message);
  }
  final bellList = _list(body['bells'], '作息', max: maxSchedulePeriods);
  final bells = <BellPeriod>[];
  final periods = <int>{};
  for (final item in bellList) {
    final bell = _map(item, '作息');
    final period = _integer(bell['period'], '节次', min: 1, max: maxSchedulePeriods);
    final startText = _text(bell['start'], '开始时刻', max: 5), endText = _text(bell['end'], '结束时刻', max: 5);
    if (!periods.add(period) || clockMinutes(startText) == null || clockMinutes(endText) == null) throw const ShareCardException('作息格式不正确');
    bells.add(BellPeriod(period: period, dayPart: _text(bell['dayPart'], '时段', max: 20, allowEmpty: true), dayPartCode: _text(bell['dayPartCode'], '时段代码', max: 20, allowEmpty: true), start: startText, end: endText));
  }
  bells.sort((first, second) => first.period.compareTo(second.period));
  return ScheduleShare(term: term, termStartDate: termStartDate, courses: courses, bells: bells);
}

CourseRecord _course(Map<String, Object?> json) {
  final credit = json['credit'];
  if (credit != null && credit is! num) throw const ShareCardException('学分格式不正确');
  return CourseRecord(
    courseCode: _text(json['courseCode'], '课程代码', max: 100, allowEmpty: true),
    courseName: _text(json['courseName'], '课程名称', max: 200),
    sectionId: _text(json['sectionId'], '课程标识', max: 200, allowEmpty: true),
    credit: credit as num?,
    teacherName: _text(json['teacherName'], '教师', max: 200, allowEmpty: true),
    localId: json['localId'] == null ? null : _text(json['localId'], '课程标识', max: 64),
    meetings: [
      for (final item in _list(json['meetings'], '上课时段', max: maxCourseMeetings))
        _meeting(_map(item, '上课时段')),
    ],
  );
}

CourseMeeting _meeting(Map<String, Object?> json) => CourseMeeting(
  weekday: _integer(json['weekday'], '星期', min: 1, max: 7),
  periodStart: _integer(json['periodStart'], '开始节次', min: 1, max: maxSchedulePeriods),
  periodEnd: _integer(json['periodEnd'], '结束节次', min: 1, max: maxSchedulePeriods),
  place: _text(json['place'], '地点', max: 200, allowEmpty: true),
  weeks: [for (final week in _list(json['weeks'], '周次', max: maxScheduleWeeks)) _integer(week, '周次', min: 1, max: maxScheduleWeeks)],
  parity: 'all',
);

VideoShare _video(Map<String, Object?> body) {
  final sourceUrl = _text(body['sourceUrl'], '作品链接', max: 8192);
  final uri = Uri.tryParse(sourceUrl);
  if (uri == null || !uri.isScheme('https') && !uri.isScheme('http') || uri.host.isEmpty) throw const ShareCardException('作品链接不正确');
  final kind = _text(body['kind'], '作品类型', max: 20);
  if (kind != 'video' && kind != 'gallery') throw const ShareCardException('作品类型不正确');
  return VideoShare(
    sourceUrl: sourceUrl,
    title: _text(body['title'], '标题', max: 500, allowEmpty: true),
    author: _text(body['author'], '作者', max: 200, allowEmpty: true),
    platform: _text(body['platform'], '平台', max: 50, allowEmpty: true),
    kind: kind,
  );
}

Map<String, Object?> _map(Object? value, String name) {
  if (value is! Map) throw ShareCardException('$name格式不正确');
  return value.cast<String, Object?>();
}

List<Object?> _list(Object? value, String name, {required int max}) {
  if (value is! List) throw ShareCardException('$name格式不正确');
  if (value.length > max) throw ShareCardException('$name数量超过上限');
  return value;
}

String _text(Object? value, String name, {required int max, bool allowEmpty = false}) {
  if (value is! String || value.length > max || !allowEmpty && value.trim().isEmpty) throw ShareCardException('$name格式不正确');
  return value;
}

int _integer(Object? value, String name, {required int min, required int max}) {
  if (value is! int || value < min || value > max) throw ShareCardException('$name格式不正确');
  return value;
}
