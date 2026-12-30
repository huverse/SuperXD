import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:superxd/domain/anime_models.dart';

import 'anime_platform_cases.dart';
import 'anime_service_cases.dart';
import 'anime_shortcut_cases.dart';
import 'anime_storage_cases.dart';
import 'anime_widget_cases.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(() {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
  });
  test('旧偏好默认自动且中继关闭，错误分组及失效手选回落自动', () {
    expect(AnimeBangumiHostMode.values.map((m) => m.name), ['auto', 'official', 'apiFirst', 'mainlandFirst']);
    final previous = AnimeSettings.fromJson({'incognito': true});
    expect(previous.bangumiHostMode, AnimeBangumiHostMode.auto);
    expect((previous.coverRelayEnabled, previous.coverRelayConsentGiven), (false, false));
    for (final (api, cover) in [
      ('unknown', 'https://wsrv.nl/'), ('custom', 'api'), ('wsrv', 'next'), (1, true),
    ]) {
      final settings = AnimeSettings.fromJson({
        ...previous.toJson(),
        'bangumiPinnedApiCandidate': api,
        'bangumiPinnedCoverCandidate': cover,
        'coverRelayEnabled': true,
        'coverRelayConsentGiven': 'true',
      });
      expect((settings.bangumiPinnedApiCandidate, settings.bangumiPinnedCoverCandidate), ('', ''));
      expect(settings.incognito, isTrue);
      expect(settings.coverRelayEnabled, isFalse);
      expect(settings.allowCoverRelay, isFalse);
    }
  });

  test('中继需双开关且仅官方不生效，切模式不清除授权和手选', () {
    const pinned = AnimeSettings(
      bangumiPinnedApiCandidate: BangumiCandidate.api,
      bangumiPinnedCoverCandidate: BangumiCandidate.wsrv,
    );
    for (final mode in AnimeBangumiHostMode.values) {
      for (final enabled in [false, true]) {
        for (final consent in [false, true]) {
          final settings = pinned.copyWith(
            bangumiHostMode: mode, coverRelayEnabled: enabled, coverRelayConsentGiven: consent,
          );
          final decoded = AnimeSettings.fromJson(settings.toJson());
          expect(decoded.toJson(), settings.toJson());
          expect(decoded.coverRelayEnabled, enabled && consent);
          expect(decoded.allowCoverRelay, mode != AnimeBangumiHostMode.official && enabled && consent);
        }
      }
    }
  });

  group('动漫平台契约', animePlatformTests);
  group('动漫本机工作区', animeStorageTests);
  group('动漫状态管理', animeServiceTests);
  group('动漫快捷入口', animeShortcutTests);
  group('电影院双模式', animeWidgetTests);
}
