import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';

import 'package:superxd/application/network_preference.dart';
import 'package:superxd/application/rollouts.dart';
import 'package:superxd/device/signed_content.dart';
import 'package:superxd/domain/background_task.dart';
import 'package:superxd/domain/feature_flags.dart';
import 'package:superxd/domain/network_policy.dart';
import 'package:superxd/domain/rollout.dart';
import 'package:superxd/local/network_mode_memory.dart';
import 'package:superxd/local/rollout_memory.dart';

import 'content_signing_support.dart';

void animePlatformTests() {
  test('动漫入口默认开启，远程收回与重新放开均不影响影院解析', () async {
    expect(featureFlags.singleWhere((flag) => flag.id == 'toolbox.cinema.anime'), same(animeFlag));
    final memory = FileRolloutMemory.memory();
    final gate = Rollouts(memory: memory, channel: 'alpha', platform: 'android', versionCode: 1, accountId: () => null);
    addTearDown(gate.dispose);
    expect(gate.isOn(animeFlag), isTrue);
    for (final percent in [0, 100]) {
      final rule = RolloutRule(id: animeFlag.id, percent: percent);
      await memory.save(RolloutConfig({rule.id: rule}), DateTime.utc(2026, 12, 23));
      expect(gate.isOn(animeFlag), percent == 100);
      expect(gate.isOn(cinemaParseFlag), isTrue);
    }
  });

  test('仅本机暂停应用账号，仍允许全部动漫联网用途', () async {
    final policy = NetworkPreference(memory: FileNetworkModeMemory.memory());
    addTearDown(policy.dispose);
    const manual = {NetworkService.animeBrowse, NetworkService.animeDownload, NetworkService.animeDanmaku};
    final services = NetworkService.values.where((service) => service.name.startsWith('anime')).toSet();
    expect(services, {
      ...manual,
      NetworkService.animeAuto, NetworkService.animeExtensions, NetworkService.animeSync,
      NetworkService.animeTracker, NetworkService.animeWebResolve,
    });
    await policy.setMode(NetworkMode.local);
    expect(policy.allows(NetworkService.appAccount), isFalse);
    expect(services.where(policy.allows).toSet(), services);
    await policy.setMode(NetworkMode.online);
    expect(policy.allows(NetworkService.appAccount), isTrue);
    expect(services.every(policy.allows), isTrue);
  });

  test('动漫扩展默认仅信任离线备用钥，签名与其余内容域双向隔离', () async {
    const anime = SignedContent.animePlugin;
    expect(anime.domain, 'SXD1-animeplugin\n');
    expect(trustedSigningKeys.where((key) => key.contents.contains(anime)).single.keyId, startsWith('offline-'));
    final signing = await TestSigning.create();
    const payload = <String, Object?>{'version': 1};
    final signed = await signing.seal(payload, anime, [signing.offline]);
    final unverified = throwsA(isA<SignedEnvelopeException>().having((error) => error.reason, 'reason', 'unverified'));
    expect(await openSignedEnvelope(signed, anime, keys: signing.keys), utf8.encode(jsonEncode(payload)));
    final wrongKey = await signing.seal(payload, anime, [signing.notes]);
    await expectLater(openSignedEnvelope(wrongKey, anime, keys: signing.keys), unverified);
    for (final other in SignedContent.values.where((content) => content != anime)) {
      final foreign = await signing.seal(payload, other, [signing.offline]);
      await expectLater(openSignedEnvelope(foreign, anime, keys: signing.keys), unverified);
      await expectLater(openSignedEnvelope(signed, other, keys: signing.keys), unverified);
    }
  });

  test('未启用的动漫维护不唤醒系统，也不改变教务排程', () {
    const anime = BackgroundDemand(
      consumer: BackgroundConsumerId.animeMaintenance, enabled: false,
      interval: Duration(minutes: 15), delay: Duration.zero, requiresNetwork: false,
    );
    const edu = BackgroundDemand(
      consumer: BackgroundConsumerId.eduAutoSync, enabled: true,
      interval: Duration(hours: 1), delay: Duration(minutes: 20), requiresNetwork: true,
    );
    expect(BackgroundSchedulePlan.merge([anime]), isNull);
    final plan = BackgroundSchedulePlan.merge([anime, edu])!;
    expect((plan.interval, plan.delay, plan.requiresNetwork), (edu.interval, edu.delay, true));
  });
}
