import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import 'package:superxd/domain/anime_models.dart';
import 'package:superxd/domain/campus_crypto.dart';
import 'package:superxd/domain/share_card.dart';
import 'package:superxd/social/friend_messaging.dart';
import 'package:superxd/social/social_crypto.dart';
import 'package:superxd/social/social_service.dart';
import 'package:superxd/social/social_store.dart';

import 'fake_nearby_radio.dart';
import 'fake_relay.dart';
import 'social_service_test.dart' as online;

final _cards = <ShareCard>[
  AnimeWatchListShare(
    items: const [
      AnimeWatchListItem(
        title: '星海',
        bangumiId: 123,
        watchedEpisodes: 3,
        totalEpisodes: 12,
        referenceUrl: 'https://bgm.tv/subject/123',
      ),
      AnimeWatchListItem(title: '远方', status: AnimeFollowStatus.wish),
    ],
  ),
  AnimeSyncPlayShare(
    host: 'sync.example.com',
    port: 8999,
    room: '一起看',
    title: '星海',
    episodeId: 'ep:main:4',
    episodeLabel: '第 4 集',
    startTls: true,
  ),
];

Future<void> _checkReceived(FriendMessaging receiver) async {
  final friend = receiver.friends.single;
  final messages = await receiver.conversation(friend.deviceId);
  final received = messages.where((message) => message.card != null);
  expect(received.every((message) => !message.outgoing && message.state == MessageState.received), isTrue);
  expect(received.map((message) => encodeShareCard(message.card!)), unorderedEquals(_cards.map(encodeShareCard)));
  expect(friend.unread, _cards.length);
  expect(friend.lastPreview, shareCardSummary(_cards.last));
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(() {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
  });
  setUp(() => online.temporary = Directory.systemTemp.createTempSync('anime_social'));
  tearDown(() => online.temporary.deleteSync(recursive: true));

  test('番单和一起看邀请经好友私信投递，确认入库后清空中转信箱', () async {
    final relay = FakeRelay();
    final (receiver, sender) = await online.friendsPair(relay);
    addTearDown(online.phoneOf(receiver).stop);
    addTearDown(online.phoneOf(sender).stop);
    for (final card in _cards) {
      final sent = await sender.send(receiver.deviceId!, card);
      expect(sent.state, MessageState.sent);
      expect(relay.mailbox.single.clientId, sent.id);
      await receiver.refresh();
      expect(relay.mailbox, isEmpty);
    }
    await _checkReceived(receiver);
  });

  test('指定好友系统分享拒绝错误签名，确认才收取番单和邀请，重放不再弹窗', () async {
    final relay = FakeRelay();
    final (receiver, sender) = await online.friendsPair(relay);
    addTearDown(online.phoneOf(receiver).stop);
    addTearDown(online.phoneOf(sender).stop);
    final identity = (await online.phoneOf(receiver).identity())!;
    const prefix = SocialService.systemCardPrefix;
    for (final (index, card) in _cards.indexed) {
      final text = await sender.exportSystemCard(receiver.deviceId!, card);
      expect(text, startsWith(prefix));
      final opened = await openEnvelope(
        recipient: identity,
        envelope: tryDecodeBase64UrlNoPad(text.substring(prefix.length))!,
      );
      // 保留原文和收件人，仅更换签名身份，确保验签先于用户确认。
      final wrongSigner = await sealEnvelope(
        sender: identity,
        recipient: PeerKeys(identity.signPublicKey, identity.boxPublicKey),
        message: opened.message,
      );
      Future<bool> unexpected(String _, String _) async => fail('无效卡片或重复收件不应请求确认');
      expect(await receiver.receiveSystemCard(prefix + base64UrlNoPad(wrongSigner), unexpected), isFalse);
      expect(await receiver.receiveSystemCard(text, (_, _) async => false), isFalse);
      expect(receiver.unread, index);
      final accepted = await receiver.receiveSystemCard(text, (name, summary) async {
        expect(name, sender.profile!.nickname);
        expect(summary, shareCardSummary(card));
        return true;
      });
      expect(accepted, isTrue);
      expect(await receiver.receiveSystemCard(text, unexpected), isFalse);
    }
    expect(relay.mailbox, isEmpty);
    await _checkReceived(receiver);
  });

  test('面对面蓝牙传输番单和一起看邀请，相同消息号重发只收一次', () async {
    final hub = FakeNearbyHub();
    final receiver = NearbyPhone(hub, 'receiver', online.temporary);
    final sender = NearbyPhone(hub, 'sender', online.temporary);
    for (final phone in [receiver, sender]) {
      final service = await phone.ready();
      addTearDown(() async {
        service.release();
        service.dispose();
        await (await service.openStore()).close();
      });
    }
    await befriend(receiver, sender);
    for (final card in _cards) {
      final sent = await sender.service.send(sender.service.friends.single.deviceId, card);
      expect(sent.state, MessageState.sent);
      await sender.radio.send(receiver.radio.id, sender.radio.sent.last);
    }
    await _checkReceived(receiver.service);
  });
}
