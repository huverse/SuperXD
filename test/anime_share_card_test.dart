import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';

import 'package:superxd/domain/anime_models.dart';
import 'package:superxd/domain/anime_sync_models.dart';
import 'package:superxd/domain/share_card.dart';

void main() {
  final invalid = throwsA(isA<ShareCardException>());
  AnimeWatchListShare list(List<AnimeWatchListItem> items) => AnimeWatchListShare(items: items);
  AnimeSyncPlayShare invite({
    String host = 'sync.example.com',
    int port = 8999,
    String room = '测试房间',
    String id = 'ep:main:4',
    String label = '第 4 集',
  }) => AnimeSyncPlayShare(
    host: host,
    port: port,
    room: room,
    title: '星海',
    episodeId: id,
    episodeLabel: label,
    startTls: true,
  );

  test('公开番单往返、数量和完整 UTF-8 负载限制', () {
    final card = list(const [
      AnimeWatchListItem(
        title: '星海',
        bangumiId: 123,
        watchedEpisodes: 3,
        totalEpisodes: 12,
        referenceUrl: 'https://bgm.tv/subject/123',
      ),
      AnimeWatchListItem(title: '远方', status: AnimeFollowStatus.wish),
    ]);
    final decoded = decodeShareCard(jsonDecode(jsonEncode(encodeShareCard(card)))) as AnimeWatchListShare;
    expect(decoded.items, hasLength(2));
    expect(decoded.items.first.bangumiId, 123);
    expect(shareCardSummary(decoded), '[番单] 星海 · 2 部');
    expect(card.toPublicShareText(), contains('星海'));
    expect(() => list([]), invalid);
    expect(() => list(List.filled(21, const AnimeWatchListItem(title: '番剧'))), invalid);
    expect(() => list([AnimeWatchListItem(title: 'a' * 257)]), invalid);
    expect(() => list(List.filled(20, AnimeWatchListItem(title: '番' * 256))), invalid);
    expect(() => list([const AnimeWatchListItem(title: '星海', watchedEpisodes: 5, totalEpisodes: 4)]), invalid);
    expect(() => list([const AnimeWatchListItem(title: '星海', bangumiId: 0)]), invalid);
    expect(() => list([const AnimeWatchListItem(title: '星海', status: AnimeFollowStatus.none)]), invalid);
    expect(() => decoded.items.clear(), throwsUnsupportedError);
    expect(decodeShareCard({...encodeShareCard(card), 'version': 2}), isA<UnknownShare>());
  });

  test('有无编号的番单都在发送和接收时拒绝同步不接受的盘符路径', () {
    for (final title in ['C:/作品', '片名=d:/作品']) {
      expect(AnimeSyncLocalFollow.isPortableTitle(title), isFalse);
      for (final id in [null, 42]) {
        final item = AnimeWatchListItem(title: title, bangumiId: id);
        expect(() => list([item]), invalid);
        expect(
          () => decodeShareCard({
            'type': AnimeWatchListShare.typeName,
            'version': 1,
            'body': {
              'items': [item.toJson()],
            },
          }),
          invalid,
        );
      }
    }
  });

  test('番单拒绝私密链接、隐藏路径和敏感展示字段', () {
    for (final url in [
      'http://bgm.tv/subject/123',
      'https://127.0.0.1/video',
      'https://bgm.tv/subject/123?token=sample',
      'https://bgm.tv/Cookie=sample/../subject/123',
      'https://bgm.tv/subject/%2e%2e/private',
      'https://bgm.tv/subject/123?redirect=https://secret.example',
      'https://bgm.tv/subject/123?=Cookie=sample',
      'https://bgm.tv/subject/123.m3u8',
    ]) {
      expect(
        () => list([AnimeWatchListItem(title: '星海', referenceUrl: url)]),
        invalid,
        reason: url,
      );
    }
    for (final text in [
      'https://private.example/stream.m3u8',
      'Bearer sample',
      'Cookie: sample',
      'SESSDATA=sample',
      'pwd=sample',
      'sign=sample',
      'session_id=sample',
      'csrf=sample',
      'token=sample',
      '-----BEGIN PRIVATE KEY-----',
      'a\r\nb',
      '/data/user/movie',
    ]) {
      expect(() => list([AnimeWatchListItem(title: text)]), invalid, reason: text);
      expect(() => invite(room: text), invalid);
    }
  });

  test('一起看邀请只允许公网 TLS 主机和统一分集标识，双方拒绝夹带额外字段', () {
    final card = invite();
    final decoded = decodeShareCard(jsonDecode(jsonEncode(encodeShareCard(card)))) as AnimeSyncPlayShare;
    expect(decoded.endpoint.scheme, 'starttls');
    expect(decoded.endpoint.port, 8999);
    expect(shareCardSummary(decoded), '[一起看] 星海');
    expect(decoded.toPublicShareText(), contains('ep:main:4'));
    for (final host in [
      '127.0.0.1',
      '127.1',
      '0x7f.0x1',
      '::1',
      'localhost',
      'server.local',
      'server.home',
      'a.example:80',
      'u:p@sync.example.com',
      'https://a.example',
    ]) {
      expect(() => invite(host: host), invalid, reason: host);
    }
    expect(() => invite(port: 0), invalid);
    expect(() => invite(port: 65536), invalid);
    expect(() => invite(room: 'r' * 65), invalid);
    expect(() => invite(id: 'https://a.example'), invalid);
    expect(() => invite(label: 'token=sample'), invalid);
    expect(
      () => decodeShareCard({
        ...encodeShareCard(card),
        'body': {...card.toBody(), 'password': 'sample'},
      }),
      invalid,
    );
    expect(
      () => decodeShareCard({
        ...encodeShareCard(card),
        'body': {...card.toBody(), 'startTls': 0},
      }),
      invalid,
    );
    expect(() => decodeShareCard({...encodeShareCard(card), 'raw': 'a' * 4096}), invalid);
  });
}
