library;

enum AliPayEvn { online, sandbox }

class Tobias {
  Future<void> registerApp(String appId, {String? universalLink}) async {}

  Future<Map<String, Object?>> pay(
    String order, {
    AliPayEvn evn = AliPayEvn.online,
    bool showPayLoading = true,
    String? universalLink,
  }) async => const {'resultStatus': '6001', 'memo': 'HarmonyOS 支付宝支付将在阶段 3 接入'};

  Future<Map<String, Object?>> payOhosAutoSub(String order) async =>
      const {'resultStatus': '6001'};

  Future<Map<String, Object?>> auth(String auth) async => const {};
  Future<String> get aliPayVersion async => '';
  Future<bool> get isAliPayInstalled async => false;
  Future<bool> get isAliPayHKInstalled async => false;
}
