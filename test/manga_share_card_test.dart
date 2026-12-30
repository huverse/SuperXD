import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';

import 'package:superxd/domain/share_card.dart';

void main() {
  final created = DateTime.utc(2026, 4, 5);
  const url = 'https://reader.example.org/title/1?lang=zh';
  const book = MangaReadingListItem(title: '漫画甲', author: '作者甲', status: 2, chapterCount: 30, referenceUrl: url);
  MangaReadingListShare card(List<MangaReadingListItem> items) =>
      MangaReadingListShare(listTitle: '测试书单', items: items, createdAt: created);
  Map<String, Object?> raw(List<MangaReadingListItem> items) => {
    'type': MangaReadingListShare.typeName,
    'version': 1,
    'body': {
      'listTitle': '测试书单',
      'createdAt': created.toIso8601String(),
      'items': items.map((item) => item.toJson()).toList(),
    },
  };
  final invalid = throwsA(isA<ShareCardException>());

  test('公开书单往返，输出仅含允许展示的字段', () {
    final list = [book, const MangaReadingListItem(title: '漫画乙')];
    final source = card(list);
    list.clear();
    final json = encodeShareCard(source);
    expect(json, raw(source.items));
    final decoded = decodeShareCard(jsonDecode(jsonEncode(json))) as MangaReadingListShare;
    expect(decoded.createdAt, created);
    expect(decoded.items.first.status, 2);
    expect(shareCardSummary(decoded), '[书单] 测试书单');
    expect(decoded.toPublicShareText(), '测试书单\n1. 漫画甲 · 作者甲 · 30 章\n$url\n2. 漫画乙');
    expect(() => decoded.items.clear(), throwsUnsupportedError);
    expect(decodeShareCard({...json, 'version': 2}), isA<UnknownShare>());
    expect(card(List.filled(20, book)).items, hasLength(20));
  });

  test('发送与接收按完整 UTF-8 卡片限制到 16 KiB、20 本', () {
    for (final items in [
      <MangaReadingListItem>[],
      List.filled(21, book),
      List.filled(20, MangaReadingListItem(title: '画' * 300)),
    ]) {
      expect(() => card(items), invalid);
      expect(() => decodeShareCard(raw(items)), invalid);
    }
    expect(
      () => decodeShareCard({
        ...raw([book]),
        'junk': 'a' * 16384,
      }),
      invalid,
    );
    final allowed = card(List.filled(20, MangaReadingListItem(title: '画' * 210)));
    expect(utf8.encode(allowed.toPublicShareText()).length, lessThanOrEqualTo(16 << 10));
  });

  test('公网 HTTPS 链接拒绝回环、私网、含凭据的地址和查询参数', () {
    for (final value in [
      'http://reader.example.org/',
      'https://user:pass@reader.example.org/',
      'https://@reader.example.org/',
      for (final host in [
        'localhost',
        'localhost.',
        '127.0.0.1',
        '127.8.7.6',
        '127.1',
        '0177.0.0.1',
        '2130706433',
        '10.0.0.1',
        '172.16.1.1',
        '172.31.0.1',
        '192.168.1.1',
        '169.254.20.1',
        '100.64.0.1',
        '[::1]',
        '[::ffff:127.0.0.1]',
        '[fe80::1]',
        '[fd01::1]',
        '[fc01::1]',
        'router.LAN.',
        'server.local',
        'test.internal',
        'home',
      ])
        'https://$host/a',
      for (final key in ['token', 'apiKey', 'key', 'auth', 'password', 'SeCreT', 'access_token', '%74oken'])
        'https://reader.example.org/?$key=sample',
      'https://reader.example.org/#token=sample',
      'https://reader.example.org/\nhttp://localhost',
    ]) {
      final items = [MangaReadingListItem(title: '测试', referenceUrl: value)];
      expect(() => card(items), invalid, reason: value);
      expect(() => decodeShareCard(raw(items)), invalid, reason: value);
    }
    expect(isPublicMangaUrl(url), isTrue);
    expect(isPublicMangaUrl('https://172.32.0.1/'), isTrue);
    expect(isPublicMangaUrl('https://reader.example.org/%E6%BC%AB%E7%94%BB/1'), isTrue);
    expect(isPublicMangaUrl('/series/星海'), isFalse);
    expect(isPublicMangaUrl('https://example.org/漫画/1'), isFalse);
    expect(isPublicMangaUrl('https://example.org/%FF/1'), isFalse);
    expect(isPublicMangaUrl('https://reader.example.org/%E6%BC%AB%E7%94%BB/1?%74oken=sample'), isFalse);
    expect(() => card([const MangaReadingListItem(title: '测试\nhttp://localhost')]), invalid);
    expect(() => card([const MangaReadingListItem(title: '测试', author: 'token=sample')]), invalid);
  });
}
