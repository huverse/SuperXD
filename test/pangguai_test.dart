import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

import 'package:superxd/domain/campus_clock.dart';
import 'package:superxd/domain/campus_log.dart';
import 'package:superxd/domain/feature_flags.dart';
import 'package:superxd/theme/campus_glass_controls.dart';
import 'package:superxd/theme/campus_icons.dart';
import 'package:superxd/theme/campus_refresh.dart';
import 'package:superxd/theme/campus_theme.dart';
import 'package:superxd/theme/campus_transitions.dart';
import 'package:superxd/theme/dot_separated_text.dart';
import 'package:superxd/toolbox/life/life_alipay.dart';
import 'package:superxd/toolbox/life/life_money.dart';
import 'package:superxd/toolbox/life/pangguai/pangguai_captcha.dart';
import 'package:superxd/toolbox/life/pangguai/pangguai_client.dart';
import 'package:superxd/toolbox/life/pangguai/pangguai_device_page.dart';
import 'package:superxd/toolbox/life/pangguai/pangguai_devices.dart';
import 'package:superxd/toolbox/life/pangguai/pangguai_http.dart';
import 'package:superxd/toolbox/life/pangguai/pangguai_location.dart';
import 'package:superxd/toolbox/life/pangguai/pangguai_models.dart';
import 'package:superxd/toolbox/life/pangguai/pangguai_order_page.dart';
import 'package:superxd/toolbox/life/pangguai/pangguai_page.dart';
import 'package:superxd/toolbox/life/pangguai/pangguai_protocol.dart';
import 'package:superxd/toolbox/life/pangguai/pangguai_service.dart';
import 'package:superxd/toolbox/life/pangguai/pangguai_shop_page.dart';
import 'package:superxd/toolbox/life/pangguai/pangguai_vault.dart';
import 'package:superxd/toolbox/life/pangguai/pangguai_water_page.dart';
import 'package:superxd/toolbox/toolbox_catalog.dart';
import 'package:superxd/toolbox/toolbox_page.dart';
import 'package:superxd/toolbox/toolbox_runtime.dart';

import 'button_action_support.dart';
import 'toolbox_test_support.dart';

// 胖乖生活（人工决策见 lib/toolbox/life/pangguai/pangguai_service.dart 文件头）：协议、数据、请求、服务与页面。数据全是合成的，设备号、订单号都是编的。

const _phone = '13800000001', _other = '13800000002', _code = '2468';
const _washer = '9001', _dryer = '9002', _offline = '9003', _afterPay = '9004';
const _nqt = '00000000-0000-4000-8000-000000000001';
const _hash = 'ABCDEF0123456789ABCDEF0123456789';

// 样本未证明支付宝交易号等于付款编号，刻意用不同的值。签名里的小写转义用于检查是否原串交付。
String _payParam(String orderNo, String amount) => _payString(jsonEncode({'out_trade_no': 'ALI-$orderNo', 'total_amount': amount}));

String _payString(String biz) => Uri(queryParameters: {
  'app_id': '1',
  'method': 'alipay.trade.app.pay',
  'biz_content': biz,
  'sign': 'synthetic+/=',
}).query.replaceFirst('%2B', '%2b');

// 一次请求：路径、请求头与表单（multipart 的也解成键值）。
class _Request {
  _Request(this.host, this.path, this.headers, this.fields);
  final String host;
  final String path;
  final Map<String, String> headers;
  final Map<String, String> fields;
}

Map<String, String> _fields(http.Request request) {
  final type = request.headers['content-type'] ?? '';
  if (type.startsWith('multipart/form-data')) {
    return {for (final match in RegExp(r'name="([^"]+)"\r\n\r\n([^\r]*)\r\n').allMatches(request.body)) match[1]!: match[2]!};
  }
  return request.body.isEmpty ? {} : Uri.splitQueryString(request.body);
}

// 内存里的假胖乖：按路径回合成数据，记下每次请求。
class _FakePangguai {
  final requests = <_Request>[];
  final firstPages = <String, List<Map<String, Object?>>>{};
  Completer<void>? holdNextPage;
  var needsCaptcha = false;
  // 下一次试算多加的钱（造「价变了」）。
  var bump = 0;
  // 这些路径回 405（防火墙）。
  final blocked = <String>{};
  // 这些路径不回（网络断开）。
  final dropped = <String>{};
  // 失效的凭据（回业务码 2）。
  final expired = <String>{};
  // 给了就把试算的回复压到它完成（造「试算还在路上」）。
  Completer<void>? holdPreview;
  // 给了且返回真，这一次试算断掉（只断一次）。
  bool Function()? failPreviewOnce;
  // 给了就把设备详情的回复压到它完成。
  Completer<void>? holdDetails;
  // 服务端已经建单，刻意延迟或丢掉回复。
  Completer<void>? holdCreate;
  // 只复用建单回复的 id，原单详情与可用的支付串保持不变。
  String? reusedOrderId;
  var loseCreatedReply = false;
  var malformedCreateCode = false;
  var malformedCancelCode = false;
  Completer<void>? holdCancel;
  // 只替换预支付响应，试算、建单与详情仍按原价。
  String? prepayParam;
  // 付款后的查单可以压住，模拟回到前台比支付宝回调早，或请求超时。
  Completer<void>? holdOrder;
  // 给了就在成功的回复里带上服务器的毫秒时间 t（同真胖乖）。
  int Function()? serverMillis;
  var tokenCounter = 0;
  var orderCounter = 0;
  final orders = <String, Map<String, Object?>>{};
  var waterBalance = 4.65;
  var merchant = 'ABCD', merchantArea = 'DCBA', waterAccount = 'A1';
  var rechargeAmount = 10, giftAmount = 0;
  var waterState = 0;
  var waterAvailable = true, hotAvailable = true;
  var waterWorkStatus = 1;
  final waterStates = <String, int>{};
  String? workingId = 'WORKING1';
  Completer<void>? holdWaterScan, holdWaterStatus;
  // 新订单的创建时刻（胖乖写北京时间）。
  var createdAt = '2026-11-27 21:40:47';

  static Map<String, Object?> sku(String id, String name, String price, String unit, {List<Map<String, Object?>>? tiers}) => {
    'skuId': int.parse(id),
    'name': name,
    'feature': '$name说明',
    'price': price,
    'discountPrice': price,
    'unit': unit,
    'stockState': 1,
    'scanAvailable': true,
    'extAttr': tiers == null ? '{"pulse": 0, "scanAvailable": "true"}' : jsonEncode({'perPrice': tiers, 'scanAvailable': true}),
  };

  final skus = <String, List<Map<String, Object?>>>{
    _washer: [sku('1101', '标准洗', '4.00', '35'), sku('1102', '桶自洁', '1.00', '2')],
    _dryer: [
      sku('2101', '左边1号', '0.22', '1', tiers: [
        {'price': '1', 'time': '5', 'status': true},
        {'price': '0.66', 'time': '3', 'status': true},
        {'price': '1.2', 'time': '7', 'status': false},
      ]),
      sku('2102', '右边2号', '0.2', '1', tiers: [
        {'price': '0.66', 'time': '3', 'status': true},
      ]),
    ],
  };

  Map<String, Object?> device(String goodsId) => {
    'goodsId': int.parse(goodsId),
    'name': switch (goodsId) { _washer => '合成楼-201', _dryer => '合成楼3层吹风', _ => '合成设备' },
    'categoryCode': goodsId == _dryer ? '03' : goodsId == _afterPay ? '04' : '00',
    'orgId': 100000001,
    'orgName': '合成门店',
    'payment': goodsId == _afterPay ? 'after' : 'before',
    'imei': '860000000000001',
    'shopId': '200000000000000000000000000001',
    'deviceErrorCode': goodsId == _offline ? 4204 : null,
    'deviceErrorMsg': null,
  };

  int price(String items) {
    final item = (jsonDecode(items) as List).single as Map;
    final all = skus[item['goodsId']] ?? const [];
    final chosen = all.firstWhere((each) => '${each['skuId']}' == item['skuId']);
    final tiers = jsonDecode(chosen['extAttr']! as String)['perPrice'] as List?;
    final yuan = tiers == null ? chosen['price']! as String : (tiers.firstWhere((tier) => tier['time'] == item['amount']) as Map)['price'] as String;
    return lifeCents(yuan)! + bump;
  }

  late final client = MockClient((request) async {
    final fields = _fields(request);
    requests.add(_Request(request.url.host, request.url.path, request.headers, fields));
    final path = request.url.path;
    if (path == '/trade/preview/v4' && holdPreview != null) await holdPreview!.future;
    if (path == '/goods/normal/details' && holdDetails != null) await holdDetails!.future;
    if (path == '/trade/preview/v4' && (failPreviewOnce?.call() ?? false)) {
      failPreviewOnce = null;
      throw http.ClientException('dropped');
    }
    if (dropped.contains(path)) throw http.ClientException('dropped');
    if (blocked.contains(path)) return http.Response('<html>blocked</html>', 405);
    if (request.url.host == 'apwork.cn') {
      return _json({'success': fields['token'] == 'W-S' ? 'success' : 'token', 'giftAmountList': [
        {'giftAmountSubId': 64950, 'rechargeAmount': rechargeAmount, 'giftAmount': giftAmount},
        {'giftAmountSubId': 64953, 'rechargeAmount': 100, 'giftAmount': 10},
      ]});
    }
    Object? data;
    Map<String, Object?> ok(Object? value) => {'code': 0, 'msg': '成功', 'data': value, 't': ?serverMillis?.call()};
    Map<String, Object?> fail(int code, String message) => {'code': code, 'msg': message, 'data': null};
    final token = fields['token'] ?? '';
    if (!const {'/common/isNeedCaptcha', '/captcha/checkCaptcha', '/common/sms/sendCode', '/user/reg'}.contains(path) && (token.isEmpty || expired.contains(token))) {
      return _json(fail(2, '请先登录'));
    }
    if (firstPages[path] case final rows?) {
      final first = (fields['page'] ?? fields['goodsPage']) == '1';
      if (!first) await holdNextPage?.future;
      return _json(ok({'total': rows.length, 'items': first ? rows : const <Object>[]}));
    }
    switch (path) {
      case '/common/isNeedCaptcha':
        return _json(ok(needsCaptcha));
      case '/captcha/checkCaptcha':
        return _json(fields['validate'] == 'V-OK' ? ok(true) : fail(-1, '安全验证没通过'));
      case '/common/sms/sendCode':
        return _json(ok(true));
      case '/user/reg':
        return _json(fields['verify'] == _code ? ok({'token': 'T${++tokenCounter}', 'forcedBind': false}) : fail(-1, '验证码错误'));
      case '/user/info':
        data = {'id': 'U1', 'userName': '合成用户', 'balance': '0.00'};
      case '/goods/scan/v2':
        data = {'id': int.parse(fields['NQT'] == _nqt ? _washer : _dryer), 'categoryCode': '00'};
      case '/goods/normal/details':
        data = device(fields['goodsId']!);
      case '/goods/normal/skus':
        data = skus[fields['goodsId']] ?? const [];
      case '/trade/preview/v4':
        data = {'realPrice': lifeYuan(price(fields['items']!))};
      case '/trade/create':
        final id = '01202611272140477${(++orderCounter).toString().padLeft(5, '0')}';
        // 建单 id 与付款编号分别生成，防止测试误把两者当成同一个字段。
        orders[id] = {'id': id, 'orderNo': 'PAY$orderCounter', 'orderStatus': 0, 'payPrice': lifeYuan(price(fields['items']!)), 'machineName': '合成楼-201', 'machineFunctionName': '桶自洁', 'shopName': '合成门店', 'shopAutoId': 100000001, 'createTime': createdAt, 'payTime': null, 'completeTime': null};
        await holdCreate?.future;
        if (loseCreatedReply) throw http.ClientException('dropped');
        if (malformedCreateCode) return _json({'code': '0', 'data': {'orderId': id}});
        final replyId = reusedOrderId ?? id;
        data = {'tradeType': 1, 'tradeNo': replyId, 'orderId': replyId};
      case '/order/detail':
        data = orders[fields['orderId']];
        await holdOrder?.future;
      case '/order/list':
        data = {'total': orders.length, 'items': orders.values.toList().reversed.toList()};
      case '/payChannelRoute/againPay':
        data = [
          {'method': 2, 'useStatus': true},
          {'method': 13, 'useStatus': true},
        ];
      case '/pay/unify/prePay':
        final number = fields['orderNo']!;
        final matches = orders.values.where((order) => order['orderNo'] == number).toList();
        if (matches.length != 1) return _json(fail(404, '没有唯一的付款订单'));
        final target = matches.single;
        data = {'exist': false, 'prepayParam': prepayParam ?? _payParam(number, target['payPrice'] as String)};
      // 同真实胖乖：只有待付款（0）的能取消，取消后是 1（已取消），不是 0 的回 3122；隐藏才从列表拿掉。
      case '/order/cancel':
        final order = orders[fields['orderId']];
        if (order == null || order['orderStatus'] != 0) return _json(fail(3122, '只有未支付订单才能取消'));
        if (malformedCancelCode) return _json({'code': '0', 'msg': '成功', 'data': null});
        await holdCancel?.future;
        order['orderStatus'] = 1;
        data = null;
      case '/order/hidden':
        orders.remove(fields['orderId']);
        data = null;
      case '/shop/nearby/list':
        data = {'total': 1, 'items': [{'id': '200000000000000000000000000001', 'orgId': 100000001, 'name': '合成门店', 'address': '合成路 1 号', 'distance': 1260, 'machineCount': 20, 'freeMachine': 19}]};
      case '/appointNew/newNearByList':
        data = [{'machineTypeId': '00', 'machineTypeName': '洗衣', 'parentTypeId': 1}];
      case '/appointNew/near/newMachines':
        data = {'goodsPage': 1, 'items': [
          {'goodsId': int.parse(_washer), 'goodsName': '合成楼-201', 'deviceWorkStatus': 10, 'isReserve': 1, 'endUseTimeValue': ''},
          {'goodsId': 9010, 'goodsName': '合成楼-202', 'deviceWorkStatus': 20, 'isReserve': 1, 'endUseTimeValue': '21分钟'},
        ]};
      case '/distributor/scan':
        data = waterScan();
        await holdWaterScan?.future;
      case '/distributor/unlock':
        data = {'lock': true, 'data': workingId};
      case '/distributor/deviceStatus':
        data = {'deviceWorkStatus': waterStates[fields['reqMap[passagewaySort]']] ?? waterState};
        await holdWaterStatus?.future;
      case '/distributorOrder/list':
        data = {'total': 1, 'items': [{'orderNo': '0410000000000000000001', 'thirdCreateTime': '2026-11-27 22:03:56', 'status': 1000, 'goodsName': '0000001', 'realPrice': '0.05'}]};
      default:
        return _json(fail(404, '没有这个接口'));
    }
    return _json(ok(data));
  });

  Map<String, Object?> waterScan() => {
          'deviceName': '合成直饮水',
          'respCode': '0000',
          'token': 'W-S',
          'deviceWorkStatus': waterWorkStatus,
          'redirectUrl': 'https://apwork.cn/ewash/water-qie/recharge.html?merchantId=$merchant&washerAreaId=$merchantArea',
          'accountInfo': {'accountId': waterAccount, 'areaId': 6519, 'amount': waterBalance, 'giftAmount': 0.0, 'totalBalance': waterBalance, 'isShare': 1},
          'waterInit': {'maxWater': 5.0, 'balanceLimit': 0.3},
          'deviceInfo': {'macAddress': '0QHJM0000001', 'buildName': '合成公寓', 'floors': '2', 'washerId': 'W1', 'deviceStatus': 0, 'areaName': '合成校区'},
          'accountShare': [{'areaId': 6519, 'totalBalance': waterBalance, 'areaName': '合成校区'}],
          'waterPassageways': [
            {'passagewayName': '开水', 'passagewaySettingId': 4063, 'passgetwaySort': 1, 'status': hotAvailable ? 1 : 2, 'waterCharge': 0.3},
            {'passagewayName': '常温水', 'passagewaySettingId': 1556, 'passgetwaySort': 3, 'status': waterAvailable ? 1 : 2, 'waterCharge': 0.2},
            {'passagewayName': '冰水', 'passagewaySettingId': 1557, 'passgetwaySort': 4, 'status': 0, 'waterCharge': 0.2},
          ],
      };

  // 付款成功：订单变成使用中，带付款时刻与预计结束时刻（北京时间）。
  void pay(String orderId) => orders[orderId]!
    ..['orderStatus'] = 2
    ..['payTime'] = '2026-11-27 21:42:40'
    ..['completeTime'] = '2026-11-27 21:44:40';

  List<String> paths() => [for (final request in requests) request.path];
}

http.Response _json(Object body) => http.Response(jsonEncode(body), 200, headers: {'content-type': 'application/json; charset=utf-8'});

class _FakeAlipay implements LifeAlipay {
  final paid = <String>[];
  var status = '9000';
  void Function()? onPay;
  Completer<void>? hold;
  @override
  Future<String> pay(String orderContent) async {
    paid.add(orderContent);
    onPay?.call();
    await hold?.future;
    return status;
  }
}

class _FakeLocator implements PangguaiLocator {
  PangguaiLocationProblem? problem;
  final asked = <bool>[];
  final opened = <PangguaiLocationProblem>[];
  // 给了就等它完成才回（造「定位还在取」）。
  Completer<void>? hold;
  @override
  Future<PangguaiPosition> current({required bool ask}) async {
    asked.add(ask);
    if (hold case final hold?) await hold.future;
    if (problem case final problem?) throw PangguaiLocationException(problem);
    return (latitude: 36.123456, longitude: 117.654321);
  }

  @override
  Future<void> openSettings(PangguaiLocationProblem problem) async => opened.add(problem);
}

class _FakeCaptcha implements PangguaiCaptcha {
  String? answer = 'V-OK';
  var shown = 0;
  @override
  Future<String?> verify({required bool dark}) async {
    shown++;
    return answer;
  }
}

class _Vault extends MemoryPangguaiVault {
  var failDelete = false;

  @override
  Future<void> deleteAll() async {
    if (failDelete) throw StateError('合成的清除失败');
    await super.deleteAll();
  }
}

class _Kit {
  final fake = _FakePangguai();
  final alipay = _FakeAlipay();
  final locator = _FakeLocator();
  final captcha = _FakeCaptcha();
  final vault = _Vault();
  // 手机时钟（默认真实时间）。
  DateTime Function() clock = DateTime.now;
  late final service = PangguaiService(
    vault: vault,
    devices: PangguaiDeviceStore.memory(),
    client: PangguaiClient(http: PangguaiHttp(client: fake.client, clock: () => clock())),
    alipay: alipay,
    locator: locator,
    captcha: captcha,
  );

  Future<void> signIn([String phone = _phone]) => service.signIn(phone, _code, dark: false);

  Future<void> confirmPaid(String id) async {
    fake.pay(id);
    expect((await service.readOrder(_phone, id)).payment, PangguaiPayment.confirmed);
  }
}

class _Gate implements FeatureGate {
  _Gate(this.on);
  final Set<String> on;
  @override
  bool isOn(FeatureFlag flag) => on.contains(flag.id);
  @override
  Stream<void> get changes => const Stream.empty();
}

void main() {
  group('协议与数据', () {
    test('签名与位置签名照官方 App 的写法（期望值用 Python 按同一串独立算出）', () {
      expect(pangguaiSign('/user/info', token: 'T0KEN', timestamp: '1795785208442'), 'f8868422d79a25dffff8b1851a31b62b3730eb7e44cf4d443a8edbbecc5736b6');
      expect(
        pangguaiRiskSign('/trade/create', token: 'T0KEN', timestamp: '1795785208442', category: '03', imei: '860000000000001', latitude: '36.123456', longitude: '117.654321'),
        '18d11e65b7d934e85f0737c7542c809bddc7f22af0c03b52e8d844ddf544ab40',
      );
    });

    test('认码：胖乖链接的 NQT、IMEI、SN，单独的 NQT 与饮水机码；别的不认', () {
      expect(pangguaiParseCode('https://h5.qiekj.com/skip?NQT=$_nqt'), (key: 'NQT', value: _nqt));
      expect(pangguaiParseCode('https://qiekj.com/x?IMEI=860000000000001'), (key: 'IMEI', value: '860000000000001'));
      expect(pangguaiParseCode(' $_nqt '), (key: 'NQT', value: _nqt));
      expect(pangguaiParseCode('https://apwork.cn/scan/qie?$_hash'), (key: 'water', value: _hash));
      expect(pangguaiParseCode(_hash), (key: 'water', value: _hash));
      for (final other in ['https://example.com/skip?NQT=$_nqt', 'https://h5.qiekj.com/skip?x=1', 'alipays://platformapi/startapp', 'https://apwork.cn/scan/qie?123', '随便一段字']) {
        expect(pangguaiParseCode(other), isNull, reason: other);
      }
    });

    test('饮水机码：兼容实物的 35 位标识，保留 32 位；异常链接不混进设备参数', () {
      const extended = '${_hash}ABC';
      for (final raw in [extended, 'http://apwork.cn/scan/qie?$extended', 'https://apwork.cn/scan/qie?$extended']) {
        expect(pangguaiParseCode(raw), (key: 'water', value: extended));
      }
      for (final raw in ['https://apwork.cn.evil.test/scan/qie?$extended', 'https://apwork.cn@evil.test/scan/qie?$extended',
        'https://apwork.cn/scan/qie?$extended&token=x', 'https://apwork.cn/scan/qie?${extended}F', 'https://apwork.cn/scan/qie?${_hash}ZZZ']) {
        expect(pangguaiParseCode(raw), isNull);
      }
    });

    test('档位：洗衣机的程序写约几分钟与标价；吹风机的时长档按分钟排、关着的不能选；items 照契约写', () {
      final fake = _FakePangguai();
      final washer = decodePangguaiSkus(fake.skus[_washer]);
      expect([for (final sku in washer) (sku.id, sku.minutes, sku.price, sku.tiers.length)], [('1101', 35, 400, 0), ('1102', 2, 100, 0)]);
      final dryer = decodePangguaiSkus(fake.skus[_dryer]);
      expect([for (final tier in dryer.first.tiers) (tier.minutes, tier.price, tier.enabled)], [(3, 66, true), (5, 100, true), (7, 120, false)]);
      final washerDevice = decodePangguaiDevice(fake.device(_washer)), dryerDevice = decodePangguaiDevice(fake.device(_dryer));
      expect(jsonDecode(pangguaiItems(washerDevice, washer.last, null)), [{'goodsId': _washer, 'skuId': '1102', 'amount': '1', 'soldType': '1', 'num': '1'}]);
      expect(jsonDecode(pangguaiItems(dryerDevice, dryer.first, 3)), [{'goodsId': _dryer, 'skuId': '2101', 'amount': '3', 'soldType': '1', 'num': '3'}]);
      expect(() => pangguaiItems(dryerDevice, dryer.first, 7), throwsA(isA<PangguaiException>()));
      expect(() => pangguaiItems(dryerDevice, dryer.first, null), throwsA(isA<PangguaiException>()));
    });

    test('设备不能下单的原因：状态码可能是数字、先用后付与别的品类去官方 App', () {
      final fake = _FakePangguai();
      expect(decodePangguaiDevice(fake.device(_washer)).unusable, isNull);
      expect(decodePangguaiDevice(fake.device(_offline)).unusable, contains('4204'));
      expect(decodePangguaiDevice(fake.device(_afterPay)).unusable, contains('先用后付'));
      expect(decodePangguaiDevice({...fake.device(_washer), 'categoryCode': '05'}).unusable, contains('App'));
    });

    test('订单：北京时间换成 UTC；0 待付款，1 已取消（11-28 真机查明，不是待付款），2 使用中，3 已完成；列表没有付款时刻', () {
      final order = decodePangguaiOrder({'id': 'O1', 'orderNo': 'O1', 'orderStatus': 2, 'payPrice': '1.00', 'payTime': '2026-11-27 21:42:40', 'completeTime': '2026-11-27 21:44:40', 'createTime': '2026-11-27 21:40:47', 'shopAutoId': 100000001});
      expect((order.paidAt, order.endsAt, order.running, order.payable, order.price, order.orgId), (DateTime.utc(2026, 11, 27, 13, 42, 40), DateTime.utc(2026, 11, 27, 13, 44, 40), true, false, 100, '100000001'));
      for (final (status, label, payable, payment) in [
        (0, '待付款', true, PangguaiPayment.unknown),
        (1, '已取消', false, PangguaiPayment.failed),
        (2, '使用中', false, PangguaiPayment.confirmed),
        (3, '已完成', false, PangguaiPayment.confirmed),
        (9, '状态 9', false, PangguaiPayment.unknown),
      ]) {
        final order = decodePangguaiOrder({'id': 'O1', 'orderNo': 'O1', 'orderStatus': status, 'payPrice': '1.00'});
        expect((order.statusLabel, order.payable, order.cancelled, order.payment), (label, payable, status == 1, payment));
      }
      final waiting = decodePangguaiOrder({'id': 'O1', 'orderNo': 'O1', 'orderStatus': 0, 'payPrice': '1.00', 'payTime': '2026-11-27 21:42:40'});
      expect((waiting.payable, waiting.payment), (false, PangguaiPayment.unknown), reason: '只有付款时刻还不能确认到账');
      expect(() => decodePangguaiOrder({'id': 'O1', 'orderNo': 'O1', 'orderStatus': '待付', 'payPrice': '1.00'}), throwsA(isA<PangguaiException>()));
      for (final field in ['id', 'orderNo']) {
        final row = <String, Object>{'id': 'O1', 'orderNo': 'PAY1', 'orderStatus': 0, 'payPrice': '1.00'};
        row[field] = '  ';
        expect(() => decodePangguaiOrder(row), throwsA(isA<PangguaiException>()));
      }
    });

    test('试算、查单与支付串只接受精确分，兼容分以下全零', () {
      PangguaiOrder order(Object price) => decodePangguaiOrder({'id': 'A', 'orderNo': 'PAY1', 'orderStatus': 0, 'payPrice': price});
      for (final price in ['20', '20.0', '20.00', '20.0000', '20.000000']) {
        expect(decodePangguaiPrice({'realPrice': price}), 2000);
        expect(order(price).price, 2000);
        final param = _payParam('PAY1', price);
        expect(decodePangguaiPrepay({'prepayParam': param}, expectedCents: 2000), param);
      }
      for (final price in ['19.999', '20.0001', '20.0010', 19.999]) {
        final invalid = throwsA(isA<PangguaiException>().having((error) => error.failure, 'failure', PangguaiFailure.invalidResponse));
        expect(() => decodePangguaiPrice({'realPrice': price}), invalid);
        expect(() => order(price), invalid);
        expect(() => decodePangguaiPrepay({'prepayParam': _payParam('PAY1', '$price')}, expectedCents: 2000), throwsA(isA<PangguaiException>()));
      }
    });

    // 11-28 用户选「秒级倒计时」：胖乖没有剩余时间的接口，按预计结束时刻与服务器时间算。
    test('剩余时间写到秒：向上取整、一小时以上带小时、到点写快好了；预计结束时刻写到秒', () {
      expect(pangguaiLeft(const Duration(seconds: 151)), '还剩 2:31');
      expect(pangguaiLeft(const Duration(milliseconds: 150200)), '还剩 2:31');
      expect(pangguaiLeft(const Duration(milliseconds: 59001)), '还剩 1:00');
      expect(pangguaiLeft(const Duration(seconds: 3900)), '还剩 1:05:00');
      expect(pangguaiLeft(const Duration(milliseconds: 1)), '还剩 0:01');
      expect(pangguaiLeft(Duration.zero), '快好了');
      expect(pangguaiLeft(const Duration(seconds: -5)), '快好了');
      expect(formatCampusClock(DateTime.utc(2026, 11, 28, 15, 29, 3), seconds: true), '23:29:03');
      expect(formatCampusClock(DateTime.utc(2026, 11, 28, 15, 29, 3)), '23:29');
    });

    test('支付宝 APP 支付串按确认分值核对并原样返回，拒绝歧义字段、非法转义与非精确金额', () {
      final param = _payParam('PAY1', '1.00');
      expect(decodePangguaiPrepay({'prepayParam': param}, expectedCents: 100), param);
      for (final invalid in [
        'weixin://pay',
        '$param&method=alipay.trade.app.pay',
        'biz_content=invalid&$param',
        _payString('{"out_trade_no":"A","out_trade_no":"B","total_amount":"1.00"}'),
        _payString(r'{"out_trade_no":"A","total_amount":"2.00","total_\u0061mount":"1.00"}'),
        _payString('{"out_trade_no":"A","total_amount":1.00}'),
        _payParam('PAY1', '1.001'),
        _payParam('PAY1', '1e0'),
        param.replaceFirst('%7B', '%ZZ'),
      ]) {
        expect(() => decodePangguaiPrepay({'prepayParam': invalid}, expectedCents: 100), throwsA(isA<PangguaiException>()));
      }
    });

    test('水卡充值金额和赠额必须精确到分，拒绝空编号和重复编号', () {
      Map<String, Object> row(String id, String amount, String gift) => {'giftAmountSubId': id, 'rechargeAmount': amount, 'giftAmount': gift};
      final good = row('1', '10.000', '0.1200');
      expect(decodePangguaiRechargeTiers({'giftAmountList': [good]}).single, (id: '1', amount: 1000, gift: 12));
      for (final bad in [good, row('', '10', '0'), row('2', '9.999', '0'), row('2', '10', '0.001'), row('2', '0', '0')]) {
        expect(() => decodePangguaiRechargeTiers({'giftAmountList': [good, bad]}), throwsA(isA<PangguaiException>()));
      }
    });

    test('饮水机的两套凭据与充值标识分开；充值链接同官方的两次编码', () {
      final water = decodePangguaiWater(_hash, {
        'respCode': '0000', 'token': 'W-S', 'deviceName': '合成直饮水', 'redirectUrl': 'https://apwork.cn/ewash/water-qie/recharge.html?merchantId=ABCD&washerAreaId=DCBA',
        'accountInfo': {'accountId': 'A1', 'areaId': 6519, 'totalBalance': 5.33, 'isShare': 0},
        'waterInit': {'balanceLimit': 0.3}, 'deviceInfo': {'macAddress': 'M', 'washerId': 'W1', 'deviceStatus': 0, 'buildName': '合成公寓', 'floors': '2', 'areaName': '合成校区'},
        'waterPassageways': [{'passagewayName': '常温水', 'passagewaySettingId': 1556, 'passgetwaySort': 3, 'status': 1, 'waterCharge': 0.2}],
      });
      expect((water.session, water.merchantId, water.merchantAreaId, water.place, water.minimum, water.cards.single.balance, water.cards.single.name), ('W-S', 'ABCD', 'DCBA', '合成公寓 2楼', 30, 533, '合成校区'));
      expect(() => decodePangguaiWater(_hash, {'respCode': '1001'}), throwsA(isA<PangguaiException>()));
      expect(
        pangguaiRechargeUri(session: 'S3SS', merchantId: 'ABCD', merchantAreaId: 'DCBA', tierId: '64950', phone: _phone).toString(),
        'alipays://platformapi/startapp?appId=2021003142624414&page=pages/index/index?token%3DS3SS%26mId%3DABCD%26aId%3DDCBA%26amountSubId%3D64950%26phone%3D13800000001',
      );
    });
  });

  group('请求', () {
    test('每条回复的 t 是胖乖服务器时间：按它校正「现在」，手机时钟走多少跟着走多少；差一天以上的不认', () async {
      var phone = DateTime.utc(2026, 11, 28, 15);
      final kit = _Kit()..clock = () => phone;
      await kit.signIn();
      expect(kit.service.now(), phone, reason: '没收到 t 时就是手机时间');
      kit.fake.serverMillis = () => phone.add(const Duration(seconds: 90)).millisecondsSinceEpoch;
      await kit.service.ongoing(_phone);
      expect(kit.service.now(), phone.add(const Duration(seconds: 90)));
      phone = phone.add(const Duration(seconds: 10));
      expect(kit.service.now(), phone.add(const Duration(seconds: 90)));
      kit.fake.serverMillis = () => phone.add(const Duration(days: 2)).millisecondsSinceEpoch;
      await kit.service.ongoing(_phone);
      expect(kit.service.now(), phone.add(const Duration(seconds: 90)), reason: '差两天的不认，留着上一次的');
    });

    test('凭据在请求头与表单两处都带，签名头按路径算；下单另带设备与位置签名', () async {
      final kit = _Kit();
      await kit.signIn();
      await kit.service.place(_phone, goodsId: _washer, skuId: '1102', expected: 100);
      final info = kit.fake.requests.firstWhere((request) => request.path == '/user/info');
      expect((info.headers['authorization'], info.fields['token'], info.headers['channel'], info.headers['version']), ('T1', 'T1', 'android_app', '1.148.0'));
      expect(info.headers['sign'], pangguaiSign('/user/info', token: 'T1', timestamp: info.headers['timestamp']!));
      final create = kit.fake.requests.firstWhere((request) => request.path == '/trade/create');
      expect((create.headers['imei'], create.headers['categorycode'], create.headers['lat'], create.headers['lng']), ('860000000000001', '00', '36.123456', '117.654321'));
      expect(
        create.headers['orderrisksign'],
        pangguaiRiskSign('/trade/create', token: 'T1', timestamp: create.headers['orderRiskTimestamp']!, category: '00', imei: '860000000000001', latitude: '36.123456', longitude: '117.654321'),
      );
      expect(info.headers.containsKey('imei'), isFalse);
    });

    test('业务码 2 是登录失效；别的照写胖乖的原话', () async {
      final kit = _Kit();
      await kit.signIn();
      kit.fake.expired.add('T1');
      await expectLater(kit.service.ongoing(_phone), throwsA(isA<PangguaiException>().having((error) => error.failure, 'failure', PangguaiFailure.notSignedIn)));
      await expectLater(kit.service.signIn(_phone, '0000', dark: false), throwsA(isA<PangguaiException>().having((error) => error.message, 'message', '验证码错误')));
    });

    test('回 405 就停 30 秒：同一个域名不再自动请求，也不读拦截页', () async {
      final kit = _Kit();
      await kit.signIn();
      kit.fake.blocked.add('/order/list');
      await expectLater(kit.service.ongoing(_phone), throwsA(isA<PangguaiException>()
          .having((error) => error.failure, 'failure', PangguaiFailure.blocked)
          .having((error) => error.message, 'message', allOf(contains('HTTP 405'), contains('手动重试'), isNot(contains('<html>'))))));
      final before = kit.fake.requests.length;
      await expectLater(kit.service.inspect(_phone, _washer), throwsA(isA<PangguaiException>().having((error) => error.failure, 'failure', PangguaiFailure.blocked)));
      expect(kit.fake.requests.length, before);
    });

    test('接口报错保留 HTTP 状态或业务码，不展示令牌和验证码', () async {
      var status = 200;
      final transport = PangguaiHttp(client: MockClient((_) async => http.Response.bytes(
        utf8.encode(jsonEncode({'code': 701, 'msg': 'Bearer synthetic / 验证码 123456'})), status,
      )));
      addTearDown(transport.close);
      Future<Object?> call() => transport.post('/test', const {});
      await expectLater(call(), throwsA(isA<PangguaiException>().having((e) => e.message, 'message', '胖乖生活没有办成（701）')));
      status = 503;
      await expectLater(call(), throwsA(isA<PangguaiException>().having((e) => e.message, 'message', '胖乖生活暂时不可用（HTTP 503）')));
    });

    test('请求策略同住理（人工决策见 life_http_brake.dart）：不排队，一起发的请求同时在路上', () async {
      var inFlight = 0, most = 0;
      final pangguaiHttp = PangguaiHttp(
        client: MockClient((request) async {
          most = ++inFlight > most ? inFlight : most;
          await Future<void>.delayed(const Duration(milliseconds: 50));
          inFlight--;
          return http.Response(jsonEncode({'code': 0, 'data': null}), 200);
        }),
      );
      await Future.wait([for (var index = 0; index < 3; index++) pangguaiHttp.post('/user/info', const {})]);
      expect(most, 3);
    });

    test('饮水机合作方：success 才算成，token 是扫码会话过期', () async {
      final fake = _FakePangguai();
      final client = PangguaiClient(http: PangguaiHttp(client: fake.client));
      final water = await client.water('T1', _hash);
      expect([for (final tier in await client.rechargeTiers(water)) (tier.id, tier.amount, tier.gift)], [('64950', 1000, 0), ('64953', 10000, 1000)]);
      final stale = decodePangguaiWater(_hash, {...fake.waterScan(), 'token': 'OLD'});
      await expectLater(client.rechargeTiers(stale), throwsA(isA<PangguaiException>().having((error) => error.code, 'code', 'token')));
    });
  });

  group('服务', () {
    test('要人机验证时先过易盾再交给胖乖核对，发码与登录前都问；关掉验证不发码；登录成功才记凭据，多账号切换与退出', () async {
      final kit = _Kit();
      kit.fake.needsCaptcha = true;
      await kit.service.sendCode(_phone, dark: false);
      expect(kit.captcha.shown, 1);
      expect(kit.fake.paths(), ['/common/isNeedCaptcha', '/captcha/checkCaptcha', '/common/sms/sendCode']);
      expect(kit.fake.requests[1].fields, {'suitScene': '3', 'userPhone': _phone, 'validate': 'V-OK'});
      kit.captcha.answer = null;
      await expectLater(kit.service.sendCode(_phone, dark: false), throwsA(isA<PangguaiException>().having((error) => error.failure, 'failure', PangguaiFailure.cancelled)));
      expect(kit.fake.paths().where((path) => path == '/common/sms/sendCode'), hasLength(1));
      expect((await kit.service.state()).accounts, isEmpty);
      kit.captcha.answer = 'V-OK';
      await kit.signIn();
      kit.fake.needsCaptcha = false;
      await kit.signIn(_other);
      var state = await kit.service.state();
      expect(state.active, _other);
      expect([for (final account in state.accounts) (account.phone, account.token, account.name)], [(_other, 'T2', '合成用户'), (_phone, 'T1', '合成用户')]);
      await kit.service.switchTo(_phone);
      await kit.service.signOut(_phone);
      state = await kit.service.state();
      expect((state.active, state.accounts.single.phone), (_other, _other));
    });

    test('扫码后预读位置仍在等待，超时后不另等一次定位', () async {
      final kit = _Kit();
      await kit.signIn();
      final locating = kit.locator.hold = Completer<void>();
      kit.locator.problem = PangguaiLocationProblem.unavailable;
      final warming = kit.service.warmLocation();
      final placing = kit.service.place(_phone, goodsId: _washer, skuId: '1102', expected: 100, scanned: true);
      locating.complete();
      await warming;
      expect(await placing, kit.fake.orders.keys.single);
      expect(kit.locator.asked, [false]);
      expect(kit.fake.requests.last.headers['lat'], '');
    });

    test('下单：先取位置，再一起重取详情与档位、之后依次试算与下单；价变了不下单交回新价；非扫码取不到位置一个请求都不发；下单没等到回复报不确定', () async {
      final kit = _Kit();
      await kit.signIn();
      kit.fake.requests.clear();
      final orderId = await kit.service.place(_phone, goodsId: _dryer, skuId: '2101', minutes: 3, expected: 66);
      expect(kit.fake.paths().take(2).toSet(), {'/goods/normal/details', '/goods/normal/skus'});
      expect(kit.fake.paths().skip(2), ['/trade/preview/v4', '/trade/create']);
      expect(kit.fake.requests.last.fields['items'], kit.fake.requests[2].fields['items']);
      expect(kit.fake.requests.last.fields['promotions'], '[]');
      expect(kit.fake.requests[2].fields['isAutoSelectPromotion'], '0');
      expect(kit.fake.orders.keys, [orderId]);
      await kit.confirmPaid(orderId);
      kit.fake.bump = 1;
      await expectLater(kit.service.place(_phone, goodsId: _dryer, skuId: '2101', minutes: 3, expected: 66), throwsA(isA<PangguaiPriceChanged>().having((changed) => changed.price, 'price', 67)));
      expect(kit.fake.orders, hasLength(1));
      kit.fake.bump = 0;
      kit.fake.requests.clear();
      kit.locator.problem = PangguaiLocationProblem.denied;
      await expectLater(kit.service.place(_phone, goodsId: _dryer, skuId: '2101', minutes: 3, expected: 66), throwsA(isA<PangguaiLocationException>()));
      expect(kit.fake.requests, isEmpty);
      expect(kit.locator.asked.last, isTrue);
      kit.locator.problem = null;
      kit.fake.dropped.add('/trade/create');
      await expectLater(kit.service.place(_phone, goodsId: _dryer, skuId: '2101', minutes: 3, expected: 66), throwsA(isA<PangguaiException>().having((error) => error.failure, 'failure', PangguaiFailure.unsure)));
      expect(kit.fake.paths().where((path) => path == '/trade/create'), hasLength(1));
    });

    test('下单带上页面试算过的 items：试算与详情、档位一起发，对得上只试算一次；详情变了（items 不一样）按新的再试算、下单用新的；先发的那次出错但用不上时不逃出来', () async {
      final kit = _Kit();
      await kit.signIn();
      final (:device, :skus) = await kit.service.inspect(_phone, _dryer);
      final sku = skus.firstWhere((each) => each.id == '2101');
      final quoted = pangguaiItems(device, sku, 3);
      kit.fake.requests.clear();
      final first = await kit.service.place(_phone, goodsId: _dryer, skuId: '2101', minutes: 3, expected: 66, quotedItems: quoted);
      expect(kit.fake.paths().take(3).toSet(), {'/goods/normal/details', '/goods/normal/skus', '/trade/preview/v4'});
      expect(kit.fake.paths().skip(3), ['/trade/create']);
      expect(kit.fake.requests.last.fields['items'], quoted);
      await kit.confirmPaid(first);

      // 页面那份和按刚取的详情算出的不一样（这里直接改一个数造出来）：先发的不算数，按新的再试算一次。
      final stale = quoted.replaceFirst('"num":"3"', '"num":"9"');
      expect(stale, isNot(quoted));
      kit.fake.requests.clear();
      final second = await kit.service.place(_phone, goodsId: _dryer, skuId: '2101', minutes: 3, expected: 66, quotedItems: stale);
      final previews = kit.fake.requests.where((request) => request.path == '/trade/preview/v4').toList();
      expect(previews.map((request) => request.fields['items']), [stale, quoted]);
      expect(kit.fake.requests.last.path, '/trade/create');
      expect(kit.fake.requests.last.fields['items'], quoted);
      await kit.confirmPaid(second);

      // 先发的试算断了，但 items 变了用不上它：照常按新的试算、下单，没有没人处理的错误。
      kit.fake.requests.clear();
      var calls = 0;
      kit.fake.failPreviewOnce = () => ++calls == 1;
      await kit.service.place(_phone, goodsId: _dryer, skuId: '2101', minutes: 3, expected: 66, quotedItems: stale);
      expect(kit.fake.requests.last.path, '/trade/create');
    });

    test('下单带上页面试算过的 items 且对得上，但这次试算断了：照常报连不上，不下单', () async {
      final kit = _Kit();
      await kit.signIn();
      final (:device, :skus) = await kit.service.inspect(_phone, _dryer);
      final quoted = pangguaiItems(device, skus.firstWhere((each) => each.id == '2101'), 3);
      kit.fake.requests.clear();
      kit.fake.failPreviewOnce = () => true;
      await expectLater(kit.service.place(_phone, goodsId: _dryer, skuId: '2101', minutes: 3, expected: 66, quotedItems: quoted), throwsA(isA<PangguaiException>()));
      expect(kit.fake.paths(), isNot(contains('/trade/create')));
    });

    test('付款前重查订单与金额、只走支付宝渠道；首页的进行中只列使用中与 10 分钟内没付的', () async {
      final kit = _Kit();
      await kit.signIn();
      final first = await kit.service.place(_phone, goodsId: _washer, skuId: '1102', expected: 100);
      expect(await kit.service.prepay(_phone, first, expected: 100), contains('alipay.trade.app.pay'));
      await expectLater(kit.service.prepay(_phone, first, expected: 200), throwsA(isA<PangguaiPriceChanged>()));
      final second = await kit.service.place(_phone, goodsId: _dryer, skuId: '2101', minutes: 3, expected: 66);
      kit.fake.pay(second);
      await expectLater(kit.service.prepay(_phone, second, expected: 66), throwsA(isA<PangguaiException>()));
      final now = DateTime.utc(2026, 11, 27, 13, 45);
      expect([for (final order in await kit.service.ongoing(_phone, now: now)) order.id], [second, first]);
      expect([for (final order in await kit.service.ongoing(_phone, now: now.add(const Duration(minutes: 10)))) order.id], [second]);
      await kit.service.cancel(_phone, first);
      expect(kit.fake.paths().sublist(kit.fake.paths().length - 2), ['/order/cancel', '/order/hidden']);
      await expectLater(kit.service.cancel(_phone, second), throwsA(isA<PangguaiException>()));
    });

    test('已交给支付宝的订单按账号和订单号拦截重复付款与取消，待付款不能解除拦截', () async {
      final kit = _Kit();
      await kit.signIn();
      final service = kit.service;
      final id = await service.place(_phone, goodsId: _washer, skuId: '1102', expected: 100);
      final order = await service.readOrder(_phone, id);
      expect(service.beginPayment(_phone, order), isTrue);
      expect(service.beginPayment(_phone, order), isFalse);
      expect(service.paymentPending(_other, id), isFalse);
      expect(service.paymentPending(_phone, 'O2'), isFalse);
      await service.readOrder(_phone, id);
      kit.fake.requests.clear();
      final unsure = throwsA(isA<PangguaiException>().having((error) => error.failure, 'failure', PangguaiFailure.unsure));
      await expectLater(service.prepay(_phone, id, expected: 100), unsure);
      await expectLater(service.cancel(_phone, id), unsure);
      expect(kit.fake.requests, isEmpty);
      await kit.confirmPaid(id);
      expect(service.paymentPending(_phone, id), isFalse);
      expect(service.placement(_phone, _washer), isNull);
      expect(service.beginPayment(_phone, order), isFalse, reason: '旧的待付款快照不能覆盖已确认的终态');
    });

    test('同价两台设备建单回复同一 id，原单确认只释放原设备，另一台保持未知', () async {
      final kit = _Kit();
      await kit.signIn();
      final service = kit.service;
      final id = await service.place(_phone, goodsId: _washer, skuId: '1102', expected: 100);
      final washer = service.placement(_phone, _washer)!;
      // 尚未查过原单，唯一的归属依据是洗衣机的占位。
      kit.fake.reusedOrderId = id;
      Future<String> placeDryer() => service.place(_phone, goodsId: _dryer, skuId: '2101', minutes: 5, expected: 100);
      final unsure = throwsA(isA<PangguaiException>().having((error) => error.failure, 'failure', PangguaiFailure.unsure));
      await expectLater(placeDryer(), unsure);
      expect(service.placement(_phone, _washer), same(washer));
      expect(washer.orderId, id);
      final dryer = service.placement(_phone, _dryer)!;
      expect((dryer.placing, dryer.orderId), (false, null));
      expect(kit.fake.paths(), isNot(contains('/order/detail')));
      await kit.confirmPaid(id);
      expect(service.placement(_phone, _washer), isNull);
      expect(service.placement(_phone, _dryer), same(dryer));
      await expectLater(placeDryer(), unsure);
      expect(kit.fake.paths().where((path) => path == '/trade/create'), hasLength(2));
      expect(kit.fake.paths(), isNot(contains('/payChannelRoute/againPay')));
      expect(kit.fake.paths(), isNot(contains('/pay/unify/prePay')));
      expect(kit.alipay.paid, isEmpty);
    });

    for (final (label, status) in [('已查看', 0), ('待核对', 9), ('已完成', 3)]) {
      test('建单复用没有设备占位的$label订单 id 时保留未知结果', () async {
        final kit = _Kit();
        await kit.signIn();
        const id = 'A';
        kit.fake.orders[id] = {'id': id, 'orderNo': 'OLD', 'orderStatus': status, 'payPrice': '1.00'};
        final original = await kit.service.readOrder(_phone, id);
        expect(original.status, status);
        expect(kit.service.paymentPending(_phone, id), status == 9);
        kit.fake.reusedOrderId = id;
        final placing = kit.service.place(_phone, goodsId: _dryer, skuId: '2101', minutes: 5, expected: 100);
        await expectLater(placing, throwsA(isA<PangguaiException>().having((error) => error.failure, 'failure', PangguaiFailure.unsure)));
        final dryer = kit.service.placement(_phone, _dryer)!;
        expect((dryer.placing, dryer.orderId), (false, null));
        expect(kit.service.paymentPending(_phone, id), status == 9);
        expect(kit.fake.paths().last, '/trade/create');
      });
    }

    test('建单收到错误类型的成功码时不能按业务拒绝释放设备', () async {
      final kit = _Kit();
      await kit.signIn();
      kit.fake.malformedCreateCode = true;
      Future<String> place() => kit.service.place(_phone, goodsId: _washer, skuId: '1102', expected: 100);
      final unsure = throwsA(isA<PangguaiException>().having((error) => error.failure, 'failure', PangguaiFailure.unsure));
      await expectLater(place(), unsure);
      await expectLater(place(), unsure);
      expect(kit.fake.orders, hasLength(1));
      expect(kit.fake.paths().where((path) => path == '/trade/create'), hasLength(1));
    });

    test('取消收到错误类型的成功码时保留待核对并禁止重新付款', () async {
      final kit = _Kit();
      await kit.signIn();
      final id = await kit.service.place(_phone, goodsId: _washer, skuId: '1102', expected: 100);
      kit.fake.malformedCancelCode = true;
      await expectLater(kit.service.cancel(_phone, id), throwsA(isA<PangguaiException>().having((error) => error.failure, 'failure', PangguaiFailure.unsure)));
      expect(kit.service.paymentPending(_phone, id), isTrue);
      kit.fake.requests.clear();
      await expectLater(kit.service.prepay(_phone, id, expected: 100), throwsA(isA<PangguaiException>()));
      expect(kit.fake.paths(), isNot(contains('/pay/unify/prePay')));
    });

    test('同号的状态 9 和已有付款时间的状态 0 无论行序都只允许核对', () async {
      for (final firstRow in [true, false]) {
        final kit = _Kit();
        await kit.signIn();
        final first = await kit.service.place(_phone, goodsId: _washer, skuId: '1102', expected: 100);
        final second = await kit.service.place(_phone, goodsId: _dryer, skuId: '2101', minutes: 3, expected: 66);
        kit.fake.orders[first]!['orderNo'] = 'PAY1';
        kit.fake.orders[first]!['orderStatus'] = 9;
        kit.fake.orders[second]!
          ..['orderNo'] = 'PAY1'
          ..['orderStatus'] = 0
          ..['payTime'] = '2026-11-27 21:42:40'
          ..['payPrice'] = '1.00';
        if (firstRow) {
          final firstRowData = kit.fake.orders.remove(first)!;
          kit.fake.orders[first] = firstRowData;
        }
        kit.fake.requests.clear();
        final listed = await kit.service.orderPage(_phone);
        expect(listed.map((order) => order.id), firstRow ? [first, second] : [second, first]);
        expect(kit.service.paymentPending(_phone, first), isTrue);
        expect(kit.service.paymentPending(_phone, second), isTrue);
        await expectLater(kit.service.prepay(_phone, first, expected: 100), throwsA(isA<PangguaiException>()));
        await expectLater(kit.service.prepay(_phone, second, expected: 100), throwsA(isA<PangguaiException>()));
        expect(kit.fake.paths().where((path) => path == '/pay/unify/prePay'), isEmpty);
      }
    });

    test('查单 19.999 不能确认 20 元原单，20.0000 终态才能释放待核', () async {
      final kit = _Kit();
      await kit.signIn();
      final service = kit.service;
      final row = kit.fake.orders['A'] = {'id': 'A', 'orderNo': 'PAY1', 'orderStatus': 0, 'payPrice': '20.00'};
      final original = await service.readOrder(_phone, 'A');
      expect(service.beginPayment(_phone, original), isTrue);
      row
        ..['orderStatus'] = 3
        ..['payPrice'] = '19.999';
      final invalid = throwsA(isA<PangguaiException>().having((error) => error.failure, 'failure', PangguaiFailure.invalidResponse));
      await expectLater(service.readOrder(_phone, 'A'), invalid);
      await expectLater(service.orderPage(_phone), invalid);
      expect(service.pendingOrder(_phone, 'A'), same(original));
      await expectLater(service.prepay(_phone, 'A', expected: 2000), throwsA(isA<PangguaiException>()));
      expect(kit.fake.paths().where((path) => path == '/pay/unify/prePay'), isEmpty);
      row['payPrice'] = '20.0000';
      expect((await service.readOrder(_phone, 'A')).payment, PangguaiPayment.confirmed);
      expect(service.paymentPending(_phone, 'A'), isFalse);
    });

    test('冲突编号超过 128 条仍保护最早的编号，当前账号待核清空才恢复新付款', () async {
      final kit = _Kit();
      await kit.signIn();
      final original = await kit.service.place(_phone, goodsId: _washer, skuId: '1102', expected: 100);
      final originalOrder = await kit.service.readOrder(_phone, original);
      expect(kit.service.beginPayment(_phone, originalOrder), isTrue);
      for (var index = 2; index <= 130; index++) {
        kit.fake.orders[original]!['orderNo'] = 'PAY$index';
        await expectLater(kit.service.readOrder(_phone, original), throwsA(isA<PangguaiException>()));
      }
      final other = await kit.service.place(_phone, goodsId: _dryer, skuId: '2101', minutes: 3, expected: 66);
      kit.fake.orders[other]!
        ..['orderNo'] = 'PAY2'
        ..['payPrice'] = '1.00';
      kit.fake.requests.clear();
      await kit.service.readOrder(_phone, other);
      expect(kit.service.paymentPending(_phone, other), isTrue);
      await expectLater(kit.service.prepay(_phone, other, expected: 100), throwsA(isA<PangguaiException>()));
      // 这个编号从未发生冲突，只有账号级的饱和保护能拦住它。
      kit.fake.orders['C'] = {'id': 'C', 'orderNo': 'CLEAN', 'orderStatus': 0, 'payPrice': '1.00'};
      final clean = await kit.service.readOrder(_phone, 'C');
      final unsure = throwsA(isA<PangguaiException>().having((error) => error.failure, 'failure', PangguaiFailure.unsure));
      await expectLater(kit.service.prepay(_phone, 'C', expected: 100), unsure);
      expect(kit.service.beginPayment(_phone, clean), isFalse);
      kit.fake.orders[original]!['orderNo'] = originalOrder.number;
      await kit.confirmPaid(original);
      expect(kit.service.paymentPending(_phone, other), isTrue);
      await expectLater(kit.service.prepay(_phone, 'C', expected: 100), unsure);
      expect(kit.fake.paths().where((path) => path == '/pay/unify/prePay'), isEmpty);
      await kit.signIn(_other);
      expect(await kit.service.prepay(_other, 'C', expected: 100), _payParam('CLEAN', '1.00'));
      await kit.service.switchTo(_phone);
      await expectLater(kit.service.prepay(_phone, 'C', expected: 100), unsure);
      await kit.confirmPaid(other);
      expect(kit.service.paymentPending(_phone, other), isFalse);
      expect(await kit.service.prepay(_phone, 'C', expected: 100), _payParam('CLEAN', '1.00'));
      expect(kit.fake.paths().where((path) => path == '/pay/unify/prePay'), hasLength(2));
    });

    group('付款编号冲突', () {
      late _Kit kit;
      late PangguaiService service;
      late Map<String, Map<String, Object?>> orders;
      final unsure = throwsA(isA<PangguaiException>().having((error) => error.failure, 'failure', PangguaiFailure.unsure));

      setUp(() async {
        kit = _Kit();
        await kit.signIn();
        service = kit.service;
        orders = kit.fake.orders;
      });

      Map<String, Object?> row(String id, String number, {int status = 0}) =>
          {'id': id, 'orderNo': number, 'orderStatus': status, 'payPrice': '1.00'};

      Future<PangguaiOrder> read(String id, String number, {int status = 0}) {
        orders[id] = row(id, number, status: status);
        return service.readOrder(_phone, id);
      }

      test('A 已交付的支付串被 B 的不同付款编号复用，保留两笔待核且不二次交付', () async {
        final a = await read('A', 'PAY1');
        final param = await service.prepay(_phone, a.id, expected: 100, fresh: a);
        expect(service.beginPayment(_phone, a), isTrue);
        await kit.alipay.pay(param);
        final b = await read('B', 'PAY2');
        kit.fake.prepayParam = param;
        await expectLater(service.prepay(_phone, b.id, expected: 100, fresh: b), unsure);
        expect(service.pendingOrder(_phone, a.id), same(a));
        expect(service.pendingOrder(_phone, b.id), same(b));
        expect(service.beginPayment(_phone, b), isFalse);
        await expectLater(service.prepay(_phone, b.id, expected: 100), unsure);
        final prepayments = kit.fake.requests.where((request) => request.path == '/pay/unify/prePay');
        expect(prepayments.map((request) => request.fields['orderNo']), ['PAY1', 'PAY2']);
        expect(kit.alipay.paid, hasLength(1));
      });

      test('预支付即绑定摘要，同单可重取，跨单拦截，其他账号及退出重登不沿用归属', () async {
        await read('A', 'PAY1');
        final param = await service.prepay(_phone, 'A', expected: 100);
        expect(await service.prepay(_phone, 'A', expected: 100), param);
        await read('A', 'PAY1', status: 3);
        orders['B'] = row('B', 'PAY2');
        kit.fake.prepayParam = param;
        await expectLater(service.prepay(_phone, 'B', expected: 100), unsure);
        expect(service.paymentPending(_phone, 'B'), isTrue);
        await kit.signIn(_other);
        expect(await service.prepay(_other, 'B', expected: 100), param);
        await service.signOut(_phone);
        await kit.signIn();
        expect(await service.prepay(_phone, 'B', expected: 100), param);
        expect(kit.alipay.paid, isEmpty);
      });

      test('支付串摘要绑定完整付款身份，历史淘汰后同 id 换号复用旧串仍拦截', () async {
        await read('A', 'PAY1');
        final param = await service.prepay(_phone, 'A', expected: 100);
        await read('A', 'PAY1', status: 3);
        for (var index = 1; index <= 128; index++) {
          await read('F$index', 'FP$index', status: 3);
        }
        orders['A'] = row('A', 'PAY2');
        kit.fake.prepayParam = param;
        await expectLater(service.prepay(_phone, 'A', expected: 100), unsure);
        expect(service.paymentPending(_phone, 'A'), isTrue);
        expect(kit.alipay.paid, isEmpty);
      });

      test('支付串摘要满额时拒绝新串，保留最早一笔归属', () async {
        for (var index = 1; index <= 128; index++) {
          final id = 'O$index';
          orders[id] = row(id, 'PAY$index');
          await service.prepay(_phone, id, expected: 100);
        }
        orders['B'] = row('B', 'NEW');
        await expectLater(service.prepay(_phone, 'B', expected: 100), unsure);
        expect(service.paymentPending(_phone, 'B'), isTrue);
        expect(await service.prepay(_phone, 'O1', expected: 100), _payParam('PAY1', '1.00'));
        expect(kit.alipay.paid, isEmpty);
      });

      Future<void> dispute(int count) async {
        final a = await read('A', 'PAY1');
        expect(service.beginPayment(_phone, a), isTrue);
        for (var index = 1; index <= count; index++) {
          await expectLater(read('A', 'CONFLICT$index'), unsure);
        }
        expect(service.pendingOrder(_phone, 'A'), same(a));
      }

      Future<PangguaiOrder> changedBatch(String first, String bId, int bStatus) async {
        final ids = first == 'X' ? ['X', bId] : [bId, 'X'];
        // 假服务按插入逆序返回。这里只换上游列表，不清理服务里的原单。
        orders
          ..clear()
          ..addAll({for (final id in ids.reversed) id: row(id, 'NEW', status: id == 'X' ? 9 : bStatus)});
        final listed = await service.orderPage(_phone);
        expect(listed.map((order) => order.id), ids);
        final b = listed.singleWhere((order) => order.id == bId);
        expect((b.number, b.status), ('NEW', bStatus));
        expect(service.pendingOrder(_phone, bId), same(b));
        return b;
      }

      test('第 128 个编号全受待核保护时立即拒绝正常单预支付、交付和取消，待核清空后恢复', () async {
        await dispute(127);
        final clean = await read('C', 'CLEAN');
        expect(await service.prepay(_phone, 'C', expected: 100), _payParam('CLEAN', '1.00'));
        await expectLater(read('A', 'CONFLICT128'), unsure);
        kit.fake.requests.clear();
        await expectLater(service.prepay(_phone, 'C', expected: 100), unsure);
        expect(service.beginPayment(_phone, clean), isFalse);
        await expectLater(service.cancel(_phone, 'C'), unsure);
        expect(kit.fake.paths(), everyElement('/order/detail'));
        expect(service.paymentPending(_phone, 'C'), isFalse);

        orders['A']!['orderNo'] = 'PAY1';
        await kit.confirmPaid('A');
        expect(service.paymentPending(_phone, 'A'), isFalse);
        expect(await service.prepay(_phone, 'C', expected: 100), _payParam('CLEAN', '1.00'));
        expect(service.beginPayment(_phone, clean), isTrue);
        await read('D', 'OTHER');
        await service.cancel(_phone, 'D');
        expect(orders.containsKey('D'), isFalse);
      });

      test('128 个编号中仍有可淘汰终态时可付，最后一项也关联待核后立即保护', () async {
        await dispute(127);
        await read('T', 'OLD', status: 3);
        await expectLater(read('T', 'NEW', status: 3), unsure);
        final clean = await read('C', 'CLEAN');
        expect(await service.prepay(_phone, 'C', expected: 100), _payParam('CLEAN', '1.00'));
        await read('B', 'NEW');
        expect(service.paymentPending(_phone, 'B'), isTrue);
        expect(service.beginPayment(_phone, clean), isFalse);
        await expectLater(service.prepay(_phone, 'C', expected: 100), unsure);
        await expectLater(service.cancel(_phone, 'C'), unsure);
        expect(kit.fake.paths().where((path) => path == '/pay/unify/prePay'), hasLength(1));
        expect(kit.fake.paths(), isNot(contains('/order/cancel')));
      });

      for (final first in ['X', 'B']) {
        for (final viewed in [1, 128]) {
          test('128 个冲突编号均待核且已查看 $viewed 笔，$first 先返回时保留 X 原单，拦截 B 和后续 C', () async {
            await dispute(128);
            final x = await read('X', 'OLD');
            for (var index = 1; index < viewed; index++) {
              await read('V$index', 'VIEW$index');
            }
            expect(service.paymentPending(_phone, 'X'), isFalse);
            final b = await changedBatch(first, 'B', 0);
            expect(service.pendingOrder(_phone, 'X'), same(x));
            // 去掉假服务的重号行。账号饱和本身也能拒付，要独立断言 C 因 OLD 已有归属而待核。
            orders.remove('X');
            final c = await read('C', 'OLD');
            expect(service.pendingOrder(_phone, 'C'), same(c));
            expect(service.pendingOrder(_phone, 'X'), same(x));
            for (final order in [b, c]) {
              expect(order.payable, isTrue);
              await expectLater(service.prepay(_phone, order.id, expected: 100), unsure);
              expect(service.beginPayment(_phone, order), isFalse);
            }
            expect(kit.fake.paths(), isNot(contains('/payChannelRoute/againPay')));
            expect(kit.fake.paths(), isNot(contains('/pay/unify/prePay')));
          });
        }

        for (final status in [2, 3]) {
          test('X 改号与状态 $status 的 B 同号，$first 先返回时两笔均待核且保留 B 的设备占位', () async {
            final x = await read('X', 'OLD');
            final id = await service.place(_phone, goodsId: _washer, skuId: '1102', expected: 100);
            final placement = service.placement(_phone, _washer);
            expect(placement?.orderId, id);
            await changedBatch(first, id, status);
            expect(service.pendingOrder(_phone, 'X'), same(x));
            expect(service.placement(_phone, _washer), same(placement));
            await service.readOrder(_phone, id);
            expect(service.paymentPending(_phone, id), isTrue);
            expect(service.placement(_phone, _washer), same(placement));
            await expectLater(service.place(_phone, goodsId: _washer, skuId: '1102', expected: 100), unsure);
            expect(kit.fake.paths().where((path) => path == '/trade/create'), hasLength(1));
          });
        }
      }

      test('冲突编号满且 B 的终态与 X 的改号相撞，腾出容量后重查 B 也不能丢掉冲突', () async {
        await dispute(128);
        final x = await read('X', 'OLD');
        final id = await service.place(_phone, goodsId: _washer, skuId: '1102', expected: 100);
        final b = await changedBatch('B', id, 3);
        await service.readOrder(_phone, id);
        expect(service.pendingOrder(_phone, id), same(b));
        await read('A', 'PAY1', status: 3);
        expect(service.paymentPending(_phone, 'A'), isFalse);
        for (var attempt = 0; attempt < 2; attempt++) {
          await service.readOrder(_phone, id);
          expect(service.pendingOrder(_phone, id), same(b));
          expect(service.pendingOrder(_phone, 'X'), same(x));
          expect(service.placement(_phone, _washer)?.orderId, id);
        }
      });

      for (final first in ['OLD', 'NEW']) {
        for (final status in [2, 3]) {
          test('冲突编号已满，X 同批改号且 $first 在前，单查状态 $status 的 B/NEW 不能确认或释放设备', () async {
            await dispute(128);
            final id = await service.place(_phone, goodsId: _washer, skuId: '1102', expected: 100);
            final placement = service.placement(_phone, _washer)!;
            expect(placement.orderId, id);
            // B 还没读过详情。列表只返回同一 X 的两种终态记录，假服务按插入逆序返回。
            orders
              ..clear()
              ..['second'] = row('X', first == 'OLD' ? 'NEW' : 'OLD', status: 2)
              ..['first'] = row('X', first, status: 2);
            await service.orderPage(_phone);
            expect(service.pendingOrder(_phone, 'X')?.number, first);
            expect(service.paymentPending(_phone, id), isFalse);
            final b = await read(id, 'NEW', status: status);
            expect(service.pendingOrder(_phone, id), same(b));
            await service.readOrder(_phone, id);
            expect(service.pendingOrder(_phone, id), same(b));
            expect(service.placement(_phone, _washer), same(placement));
            await expectLater(service.place(_phone, goodsId: _washer, skuId: '1102', expected: 100), unsure);
            expect(kit.alipay.paid, isEmpty);
          });
        }
      }

      for (final fromList in [false, true]) {
        test('冲突编号已满，X 单独改号后${fromList ? '列表' : '详情'}首次返回 B/NEW(3)，核实 A 和 X 后须再查 B', () async {
          await dispute(128);
          final x = await read('X', 'OLD');
          final id = await service.place(_phone, goodsId: _washer, skuId: '1102', expected: 100);
          await expectLater(read('X', 'NEW'), unsure);
          expect(service.pendingOrder(_phone, 'X'), same(x));
          orders
            ..clear()
            ..[id] = row(id, 'NEW', status: 3);
          final b = fromList ? (await service.orderPage(_phone)).single : await service.readOrder(_phone, id);
          expect(service.pendingOrder(_phone, id), same(b));
          expect(service.placement(_phone, _washer)?.orderId, id);
          await read('A', 'PAY1', status: 3);
          expect(service.paymentPending(_phone, 'A'), isFalse);
          await service.readOrder(_phone, id);
          expect(service.pendingOrder(_phone, id), same(b));
          await read('X', 'OLD', status: 3);
          expect(service.paymentPending(_phone, 'X'), isFalse);
          await service.orderPage(_phone);
          expect(service.pendingOrder(_phone, id), same(b));
          expect(service.placement(_phone, _washer)?.orderId, id);
          await service.readOrder(_phone, id);
          expect(service.paymentPending(_phone, id), isFalse);
          expect(service.placement(_phone, _washer), isNull);
        });
      }

      test('饱和溢出后先待付款再转终态，原待核核实前不提前确认或释放设备', () async {
        await dispute(128);
        final x = await read('X', 'OLD');
        final idA = await service.place(_phone, goodsId: _washer, skuId: '1102', expected: 100);
        await expectLater(read('X', 'NEW'), unsure);
        expect(service.pendingOrder(_phone, 'X'), same(x));
        final b0 = await read(idA, 'NEW', status: 0);
        expect(service.paymentPending(_phone, idA), isFalse);
        final b3 = await read(idA, 'NEW', status: 3);
        expect(b3, same(b0));
        expect(service.pendingOrder(_phone, idA), same(b0));
        expect(service.placement(_phone, _washer)?.orderId, idA);
        await read('A', 'PAY1', status: 3);
        await read('X', 'OLD', status: 3);
        expect(service.paymentPending(_phone, 'X'), isFalse);
        orders[idA] = row(idA, 'NEW', status: 3);
        await service.readOrder(_phone, idA);
        expect(service.paymentPending(_phone, idA), isFalse);
        expect(service.placement(_phone, _washer), isNull);
      });

      test('饱和溢出后页外原单冲突不误入延后，不提前释放设备且原单可先恢复', () async {
        await dispute(128);
        final x = await read('X', 'OLD');
        final idB = await service.place(_phone, goodsId: _washer, skuId: '1102', expected: 100);
        await expectLater(read('X', 'NEW'), unsure);
        expect(service.pendingOrder(_phone, 'X'), same(x));
        final b0 = await read(idB, 'NEW', status: 0);
        expect(await read(idB, 'NEW', status: 3), same(b0));
        expect(service.pendingOrder(_phone, idB), same(b0));
        // 列表只返回 C/OLD，X 不在本页；X 不能被误标为延后。
        orders
          ..clear()
          ..['C'] = row('C', 'OLD', status: 0);
        await service.orderPage(_phone);
        expect(service.pendingOrder(_phone, 'X'), same(x));
        expect(service.paymentPending(_phone, 'C'), isTrue);
        await read('A', 'PAY1', status: 3);
        expect(service.paymentPending(_phone, 'A'), isFalse);
        orders[idB] = row(idB, 'NEW', status: 3);
        await service.readOrder(_phone, idB);
        expect(service.paymentPending(_phone, idB), isTrue);
        expect(service.placement(_phone, _washer)?.orderId, idB);
        // 原单 X 核实后，延后保护解除，重查 B 才可确认并释放设备。
        await read('X', 'OLD', status: 3);
        expect(service.paymentPending(_phone, 'X'), isFalse);
        await service.readOrder(_phone, idB);
        expect(service.paymentPending(_phone, idB), isFalse);
        expect(service.placement(_phone, _washer), isNull);
      });

      test('饱和溢出后页外原单冲突，确认 A 前也可先核实原单 X', () async {
        await dispute(128);
        final x = await read('X', 'OLD');
        await expectLater(read('X', 'NEW'), unsure);
        expect(service.pendingOrder(_phone, 'X'), same(x));
        orders
          ..clear()
          ..['C'] = row('C', 'OLD', status: 0);
        await service.orderPage(_phone);
        await read('X', 'OLD', status: 3);
        expect(service.paymentPending(_phone, 'X'), isFalse);
      });

      test('饱和溢出后另一单重新登记 NEW，Z 核实但 X 未核实时 B/NEW(3) 仍不释放设备', () async {
        await dispute(128);
        final x = await read('X', 'OLD');
        final z = await read('Z', 'ALT');
        await expectLater(read('X', 'NEW'), unsure);
        expect(service.pendingOrder(_phone, 'X'), same(x));
        await read('A', 'PAY1', status: 3);
        expect(service.paymentPending(_phone, 'A'), isFalse);
        await expectLater(read('Z', 'NEW'), unsure);
        expect(service.pendingOrder(_phone, 'Z'), same(z));
        final idB = await service.place(_phone, goodsId: _dryer, skuId: '2101', minutes: 5, expected: 100);
        final b = await read(idB, 'NEW', status: 3);
        expect(service.pendingOrder(_phone, idB), same(b));
        await read('Z', 'ALT', status: 3);
        expect(service.paymentPending(_phone, 'Z'), isFalse);
        orders[idB] = row(idB, 'NEW', status: 3);
        await service.readOrder(_phone, idB);
        expect(service.paymentPending(_phone, idB), isTrue);
        expect(service.placement(_phone, _dryer)?.orderId, idB);
        await read('X', 'OLD', status: 3);
        expect(service.paymentPending(_phone, 'X'), isFalse);
        await service.readOrder(_phone, idB);
        expect(service.paymentPending(_phone, idB), isFalse);
        expect(service.placement(_phone, _dryer), isNull);
      });

      test('饱和溢出后终态原单改号溢出，A 核实后延后订单仍禁预支付、交付与取消，原单核实后恢复', () async {
        await dispute(128);
        await read('T', 'OLD', status: 3);
        await expectLater(read('T', 'NEW', status: 3), unsure);
        await read('A', 'PAY1', status: 3);
        expect(service.paymentPending(_phone, 'A'), isFalse);
        orders.remove('T');
        final b = await read('B', 'NEW');
        kit.fake.requests.clear();
        await expectLater(service.prepay(_phone, 'B', expected: 100), unsure);
        await expectLater(service.prepay(_phone, 'B', expected: 100, fresh: b), unsure);
        expect(service.beginPayment(_phone, b), isFalse);
        await expectLater(service.cancel(_phone, 'B'), unsure);
        // 未曾预读的新订单直调预支付与取消也同样在取详情后拦截，不发预支付或取消请求。
        orders['B2'] = row('B2', 'NEW2');
        await expectLater(service.prepay(_phone, 'B2', expected: 100), unsure);
        orders['B3'] = row('B3', 'NEW3');
        await expectLater(service.cancel(_phone, 'B3'), unsure);
        expect(kit.fake.paths(), everyElement('/order/detail'));
        expect(kit.alipay.paid, isEmpty);
        // 真实详情核实终态原单 T 后解除延后保护，B 恢复可付。
        await read('T', 'OLD', status: 3);
        expect(await service.prepay(_phone, 'B', expected: 100), _payParam('NEW', '1.00'));
        expect(service.beginPayment(_phone, b), isTrue);
      });

      test('饱和溢出后延后订单再次改号溢出不自锁，核实 A 后可恢复并保护更晚单，最终开放账号付款', () async {
        await dispute(129);
        final idB = await service.place(_phone, goodsId: _washer, skuId: '1102', expected: 100);
        await read(idB, 'NEW', status: 0);
        await expectLater(read(idB, 'ALT', status: 0), unsure);
        expect(service.paymentPending(_phone, idB), isTrue);
        final idC = await service.place(_phone, goodsId: _dryer, skuId: '2101', minutes: 5, expected: 100);
        await read(idC, 'ALT', status: 3);
        expect(service.paymentPending(_phone, idC), isTrue);
        await read('A', 'PAY1', status: 3);
        expect(service.paymentPending(_phone, 'A'), isFalse);
        // C 晚于 B 溢出，B 未核实时 C 不能提前确认。
        orders[idC] = row(idC, 'ALT', status: 3);
        await service.readOrder(_phone, idC);
        expect(service.paymentPending(_phone, idC), isTrue);
        expect(service.placement(_phone, _dryer)?.orderId, idC);
        // B 自身不等待自己，核实 B/NEW(3) 即可恢复并释放洗衣机。
        await read(idB, 'NEW', status: 3);
        expect(service.paymentPending(_phone, idB), isFalse);
        expect(service.placement(_phone, _washer), isNull);
        // B 核实后解除 C 的延后，重查 C 释放吹风机并恢复整个账号付款。
        await service.readOrder(_phone, idC);
        expect(service.paymentPending(_phone, idC), isFalse);
        expect(service.placement(_phone, _dryer), isNull);
        await read('D', 'CLEAN');
        expect(await service.prepay(_phone, 'D', expected: 100), _payParam('CLEAN', '1.00'));
      });

      test('满容量时仅列表状态矛盾且付款身份唯一，核实 A 后可凭真实详情确认并释放设备', () async {
        await dispute(128);
        final idB = await service.place(_phone, goodsId: _dryer, skuId: '2101', minutes: 5, expected: 100);
        orders
          ..clear()
          ..['b_bad'] = row(idB, 'NEW', status: 9)
          ..[idB] = row(idB, 'NEW', status: 3);
        await service.orderPage(_phone);
        expect(service.paymentPending(_phone, idB), isTrue);
        await read('A', 'PAY1', status: 3);
        expect(service.paymentPending(_phone, 'A'), isFalse);
        orders
          ..clear()
          ..[idB] = row(idB, 'NEW', status: 3);
        await service.readOrder(_phone, idB);
        expect(service.paymentPending(_phone, idB), isFalse);
        expect(service.placement(_phone, _dryer), isNull);
        await read('D', 'CLEAN');
        expect(await service.prepay(_phone, 'D', expected: 100), _payParam('CLEAN', '1.00'));
      });

      test('饱和溢出期间读取超 128 笔普通待付款单淘汰旧延后记录，同页淘汰、带旧快照取消与重读均拦截', () async {
        await dispute(128);
        await read('T', 'OLD', status: 3);
        await expectLater(read('T', 'NEW', status: 3), unsure);
        // 核实 A 解除账号饱和，独立验证延后集合本身的有界清理与拦截能力。
        await read('A', 'PAY1', status: 3);
        expect(service.paymentPending(_phone, 'A'), isFalse);
        orders.remove('T');
        final first = await read('V0', 'P0');
        for (var index = 1; index < 128; index++) {
          await read('V$index', 'P$index');
        }
        expect(service.deferredCount(_phone), 128);
        // 列表按 [V128, V0] 顺序返回（假服务按插入逆序输出），V128 先淘汰 V0，V0 仍须重新延后。
        orders
          ..clear()
          ..['V0'] = row('V0', 'P0')
          ..['V128'] = row('V128', 'P128');
        final listed = await service.orderPage(_phone);
        expect(listed.map((order) => order.id), ['V128', 'V0']);
        expect(service.deferredCount(_phone), 128);
        kit.fake.requests.clear();
        expect(service.beginPayment(_phone, first), isFalse);
        await expectLater(service.prepay(_phone, 'V0', expected: 100), unsure);
        await expectLater(service.cancel(_phone, 'V0', displayed: first), unsure);
        expect(kit.fake.paths(), isEmpty);
        // 再读满 128 笔普通待付款单彻底淘汰队尾 V0，验证带旧快照取消确实走详情核对并拦截。
        for (var index = 129; index <= 256; index++) {
          await read('V$index', 'P$index');
        }
        expect(service.deferredCount(_phone), 128);
        orders['V0'] = row('V0', 'P0');
        kit.fake.requests.clear();
        await expectLater(service.cancel(_phone, 'V0', displayed: first), unsure);
        expect(kit.fake.paths(), ['/order/detail']);
        expect(service.beginPayment(_phone, first), isFalse);
        await expectLater(service.prepay(_phone, 'V0', expected: 100, fresh: first), unsure);
        await expectLater(service.prepay(_phone, 'V0', expected: 100), unsure);
        expect(kit.fake.paths(), ['/order/detail']);
        expect(kit.alipay.paid, isEmpty);
        await read('T', 'OLD', status: 3);
        expect(service.deferredCount(_phone), 0);
        expect(await service.prepay(_phone, 'V0', expected: 100), _payParam('P0', '1.00'));
      });

      test('饱和溢出期间连续查询超 128 笔普通终态单保持集合有界，不淘汰设备占位与改号争议原单，核实后恢复', () async {
        await dispute(128);
        await read('T', 'OLD', status: 3);
        await expectLater(read('T', 'NEW', status: 3), unsure);
        await read('A', 'PAY1', status: 3);
        expect(service.paymentPending(_phone, 'A'), isFalse);
        final v0 = await read('V0', 'P0');
        await expectLater(read('V0', 'Q'), unsure);
        expect(service.pendingOrder(_phone, 'V0'), same(v0));
        final idB = await service.place(_phone, goodsId: _washer, skuId: '1102', expected: 100);
        await read(idB, 'NEW', status: 3);
        expect(service.paymentPending(_phone, idB), isTrue);
        for (var index = 0; index < 150; index++) {
          await read('U$index', 'DONE$index', status: 3);
        }
        expect(service.deferredCount(_phone), 128);
        expect(service.pendingCount(_phone), 128);
        expect(service.pendingOrder(_phone, 'V0'), same(v0));
        expect(service.paymentPending(_phone, idB), isTrue);
        expect(service.placement(_phone, _washer)?.orderId, idB);
        // 已淘汰的 U0 再次查询时在溢出结束前仍须保持待核。
        await read('U0', 'DONE0', status: 3);
        expect(service.paymentPending(_phone, 'U0'), isTrue);
        expect(service.deferredCount(_phone), 128);
        // 核实终态原单 T 后清空延后，改号争议 Q 仍保持保护，重查设备单 B 即可确认并释放设备。
        await read('T', 'OLD', status: 3);
        expect(service.deferredCount(_phone), 0);
        expect(service.pendingOrder(_phone, 'V0'), same(v0));
        final c = await read('C', 'Q');
        expect(service.pendingOrder(_phone, 'C'), same(c));
        await expectLater(service.prepay(_phone, 'C', expected: 100), unsure);
        orders[idB] = row(idB, 'NEW', status: 3);
        await service.readOrder(_phone, idB);
        expect(service.paymentPending(_phone, idB), isFalse);
        expect(service.placement(_phone, _washer), isNull);
      });

      test('饱和溢出后首次列表矛盾状态，单查终态仍等剩余原待核核实后再确认', () async {
        await dispute(128);
        final x = await read('X', 'OLD');
        await expectLater(read('X', 'NEW'), unsure);
        expect(service.pendingOrder(_phone, 'X'), same(x));
        await read('A', 'PAY1', status: 3);
        final idB = await service.place(_phone, goodsId: _dryer, skuId: '2101', minutes: 5, expected: 100);
        orders
          ..clear()
          ..['b_bad'] = row(idB, 'NEW', status: 9)
          ..[idB] = row(idB, 'NEW', status: 3);
        await service.orderPage(_phone);
        expect(service.paymentPending(_phone, idB), isTrue);
        orders
          ..clear()
          ..[idB] = row(idB, 'NEW', status: 3);
        await service.readOrder(_phone, idB);
        expect(service.paymentPending(_phone, idB), isTrue);
        expect(service.placement(_phone, _dryer)?.orderId, idB);
        await read('X', 'OLD', status: 3);
        expect(service.paymentPending(_phone, 'X'), isFalse);
        await service.readOrder(_phone, idB);
        expect(service.paymentPending(_phone, idB), isFalse);
        expect(service.placement(_phone, _dryer), isNull);
      });

      for (final field in ['orderNo', 'payPrice']) {
        test('首次列表同一 id 的 $field 互相矛盾，任一行都不能作为确认依据', () async {
          final id = await service.place(_phone, goodsId: _washer, skuId: '1102', expected: 100);
          final first = row(id, 'PAY1', status: 2);
          final second = {...first, field: field == 'orderNo' ? 'NEW' : '2.00'};
          orders[id] = first;
          orders['duplicate'] = second;
          expect((await service.ongoing(_phone)).single.id, id);
          expect(service.paymentPending(_phone, id), isTrue);
          // 先单独重查列表首行，再查另一种回复。两者都不能释放设备。
          orders[id] = second;
          await service.readOrder(_phone, id);
          expect(service.paymentPending(_phone, id), isTrue);
          orders[id] = first;
          await expectLater(service.readOrder(_phone, id), unsure);
          expect(service.paymentPending(_phone, id), isTrue);
          expect(service.placement(_phone, _washer)?.orderId, id);
        });
      }

      test('首次同批出现两笔同号终态，逐笔重查详情仍不能按列表先后确认或释放设备', () async {
        final a = await service.place(_phone, goodsId: _washer, skuId: '1102', expected: 100);
        final b = await service.place(_phone, goodsId: _dryer, skuId: '2101', minutes: 5, expected: 100);
        orders[a] = row(a, 'SHARED', status: 2);
        orders[b] = row(b, 'SHARED', status: 3);
        final listed = await service.orderPage(_phone);
        expect(listed.map((order) => order.id), [b, a]);
        for (final order in listed) {
          expect(service.paymentPending(_phone, order.id), isTrue);
          await service.readOrder(_phone, order.id);
          expect(service.paymentPending(_phone, order.id), isTrue);
        }
        expect(service.placement(_phone, _washer)?.orderId, a);
        expect(service.placement(_phone, _dryer)?.orderId, b);
      });

      for (final status in [0, 9]) {
        test('T/OLD 已完成后改号，列表回退到状态 $status 只展示缓存，B/NEW 仍不能付款', () async {
          final finished = await read('T', 'OLD', status: 3);
          await expectLater(read('T', 'NEW', status: 3), unsure);
          orders['T'] = row('T', 'OLD', status: status);
          expect((await service.orderPage(_phone)).single, same(finished));
          final b = await read('B', 'NEW');
          expect(service.pendingOrder(_phone, 'B'), same(b));
          await expectLater(service.prepay(_phone, 'B', expected: 100), unsure);
          expect(service.beginPayment(_phone, b), isFalse);
          expect(kit.fake.paths(), isNot(contains('/pay/unify/prePay')));
          expect(kit.alipay.paid, isEmpty);
        });
      }

      for (final fromList in [true, false]) {
        test('T 改号后${fromList ? '列表匹配终态不解除' : '详情匹配终态才解除'} NEW 保护', () async {
          await read('T', 'OLD', status: 3);
          await expectLater(read('T', 'NEW'), unsure);
          orders
            ..clear()
            ..['T'] = row('T', 'OLD', status: 3);
          if (fromList) {
            await service.orderPage(_phone);
          } else {
            await service.readOrder(_phone, 'T');
          }
          final b = await read('B', 'NEW');
          expect(service.paymentPending(_phone, 'B'), fromList);
          if (fromList) {
            expect(service.pendingOrder(_phone, 'B'), same(b));
            await expectLater(service.prepay(_phone, 'B', expected: 100), unsure);
          } else {
            expect(await service.prepay(_phone, 'B', expected: 100), _payParam('NEW', '1.00'));
          }
        });
      }

      for (final verified in [false, true]) {
        test('取消在途时列表先回已取消再改号，迟到取消回调${verified ? '后查真实详情才解除' : '不解除'} NEW 保护', () async {
          await read('T', 'OLD');
          final release = kit.fake.holdCancel = Completer<void>();
          final cancelling = service.cancel(_phone, 'T');
          await Future<void>.delayed(Duration.zero);
          expect(kit.fake.paths().last, '/order/cancel');
          orders
            ..clear()
            ..['T'] = row('T', 'OLD', status: 1);
          await service.orderPage(_phone);
          orders['T'] = row('T', 'NEW', status: 1);
          await service.orderPage(_phone);
          release.complete();
          await cancelling;
          if (verified) {
            orders['T'] = row('T', 'OLD', status: 1);
            await service.readOrder(_phone, 'T');
          }
          final b = await read('B', 'NEW');
          expect(service.paymentPending(_phone, 'B'), !verified);
          if (verified) {
            expect(await service.prepay(_phone, 'B', expected: 100), _payParam('NEW', '1.00'));
          } else {
            expect(service.pendingOrder(_phone, 'B'), same(b));
            await expectLater(service.prepay(_phone, 'B', expected: 100), unsure);
          }
        });
      }

      for (final (scenario, fillers, pending) in [
        ('仍有最后一笔终态时保护', 127, false),
        ('只剩待核原单时保护', 128, true),
        ('没有关联时解除保护', 128, false),
      ]) {
        test('多笔终态改到同一编号，淘汰历史后$scenario', () async {
          if (pending) {
            final a = await read('A', 'PAY1');
            expect(service.beginPayment(_phone, a), isTrue);
            await expectLater(read('A', 'NEW'), unsure);
          }
          for (var index = 0; index < 3; index++) {
            final id = 'T$index';
            await read(id, 'OLD$index', status: 3);
            await expectLater(read(id, 'NEW', status: 3), unsure);
          }
          // 只淘汰终态历史，不引入新的冲突编号，避免编号容量裁剪掩盖关联未清理。
          for (var index = 0; index < fillers; index++) {
            await read('F$index', 'DONE$index', status: 3);
          }
          orders.clear();
          final c = await read('C', 'NEW');
          final protected = pending || fillers < 128;
          expect(service.paymentPending(_phone, 'C'), protected);
          if (pending) expect(service.pendingOrder(_phone, 'A')?.number, 'PAY1');
          if (protected) {
            await expectLater(service.prepay(_phone, 'C', expected: 100), unsure);
          } else {
            expect(await service.prepay(_phone, 'C', expected: 100), _payParam('NEW', '1.00'));
          }
          expect(service.beginPayment(_phone, c), !protected);
        });
      }
    });

    for (final (field, value) in [('orderNo', 'PAY2'), ('payPrice', '2.00')]) {
      for (final pending in [false, true]) {
        test('${pending ? '已待核' : '已查看'}原单遇列表状态 0 的 $field 改变，保留原回执并拒付', () async {
          final kit = _Kit();
          await kit.signIn();
          final id = await kit.service.place(_phone, goodsId: _washer, skuId: '1102', expected: 100);
          final original = (await kit.service.orderPage(_phone)).single;
          if (pending) expect(kit.service.beginPayment(_phone, original), isTrue);
          expect(kit.service.paymentPending(_phone, id), pending);
          kit.fake.orders[id]![field] = value;
          final listed = (await kit.service.orderPage(_phone)).single;
          expect(listed, same(original));
          expect(kit.service.pendingOrder(_phone, id), same(original));
          await expectLater(kit.service.prepay(_phone, id, expected: 100), throwsA(isA<PangguaiException>()));
          await expectLater(kit.service.cancel(_phone, id), throwsA(isA<PangguaiException>()));
          expect(kit.fake.paths(), isNot(contains('/pay/unify/prePay')));
          expect(kit.fake.paths(), isNot(contains('/order/cancel')));
        });
      }
    }

    test('列表已取消并隐藏的 id 又出现在迟到的建单回复中，保留未知占位并拒绝重下', () async {
      final kit = _Kit();
      await kit.signIn();
      final response = kit.fake.holdCreate = Completer<void>();
      final placing = kit.service.place(_phone, goodsId: _washer, skuId: '1102', expected: 100);
      await Future<void>.delayed(Duration.zero);
      final id = kit.fake.orders.keys.single;
      await kit.service.orderPage(_phone);
      await kit.service.cancel(_phone, id);
      final unsure = throwsA(isA<PangguaiException>().having((error) => error.failure, 'failure', PangguaiFailure.unsure));
      final rejected = expectLater(placing, unsure);
      response.complete();
      await rejected;
      final placement = kit.service.placement(_phone, _washer)!;
      expect((placement.placing, placement.orderId), (false, null));
      expect(kit.fake.orders.containsKey(id), isFalse);
      await expectLater(kit.service.place(_phone, goodsId: _washer, skuId: '1102', expected: 100), unsure);
      expect(kit.fake.paths().where((path) => path == '/trade/create'), hasLength(1));
    });

    test('列表先缓存完成状态，详情补齐付款时刻时保留终态并补字段', () async {
      final kit = _Kit();
      await kit.signIn();
      final id = await kit.service.place(_phone, goodsId: _washer, skuId: '1102', expected: 100);
      kit.fake.orders[id]!
        ..['orderStatus'] = 3
        ..['payTime'] = null;
      final listed = (await kit.service.orderPage(_phone)).single;
      expect(listed.done, isTrue);
      expect(listed.paidAt, isNull);
      kit.fake.orders[id]!['payTime'] = '2026-11-27 21:42:40';
      final detail = await kit.service.readOrder(_phone, id);
      expect(detail.done, isTrue);
      expect(detail.paidAt, isNotNull);
    });


    test('订单列表能阻止终态回退，不能代替详情解除已付款待核对记录', () async {
      final kit = _Kit();
      await kit.signIn();
      final service = kit.service;
      final first = await service.place(_phone, goodsId: _washer, skuId: '1102', expected: 100);
      kit.fake.orders[first]!['orderStatus'] = 1;
      expect((await service.orderPage(_phone)).single.cancelled, isTrue);
      kit.fake.orders[first]!['orderStatus'] = 0;
      expect((await service.readOrder(_phone, first)).cancelled, isTrue);
      await expectLater(service.prepay(_phone, first, expected: 100), throwsA(isA<PangguaiException>()));
      expect(kit.fake.paths(), isNot(contains('/pay/unify/prePay')));
      final second = await service.place(_phone, goodsId: _washer, skuId: '1102', expected: 100);
      final original = await service.readOrder(_phone, second);
      expect(service.beginPayment(_phone, original), isTrue);
      kit.fake.pay(second);
      await service.orderPage(_phone);
      expect(service.pendingOrder(_phone, second), same(original));
      expect((await service.readOrder(_phone, second)).running, isTrue);
      expect(service.paymentPending(_phone, second), isFalse);
    });

    group('带待核对回执的账号清理', () {
      late _Kit kit;
      late String id;

      Future<String> pending(String phone) async {
        await kit.signIn(phone);
        final id = await kit.service.place(phone, goodsId: _washer, skuId: '1102', expected: 100);
        expect(kit.service.beginPayment(phone, await kit.service.readOrder(phone, id)), isTrue);
        return id;
      }

      void expectReceipt(String phone, String orderId, {required bool kept}) {
        expect(kit.service.paymentPending(phone, orderId), kept);
        if (kept) {
          expect(kit.service.placement(phone, _washer)?.orderId, orderId);
        } else {
          expect(kit.service.placement(phone, _washer), isNull);
        }
      }

      setUp(() async {
        kit = _Kit();
        id = await pending(_phone);
        expectReceipt(_phone, id, kept: true);
      });

      test('切换与重新登录保留回执，退出只清理该账号的付款与设备记录', () async {
        final otherId = await pending(_other);
        await kit.service.switchTo(_phone);
        await kit.signIn();
        expectReceipt(_phone, id, kept: true);
        await kit.service.signOut(_phone);
        expectReceipt(_phone, id, kept: false);
        expectReceipt(_other, otherId, kept: true);
      });

      test('超过账号上限仅清理被挤出的账号', () async {
        final otherId = await pending(_other);
        for (var index = 2; index < pangguaiAccountLimit; index++) {
          await kit.signIn('测试账号$index');
        }
        expectReceipt(_phone, id, kept: true);
        await kit.signIn('新增账号');
        final phones = (await kit.service.state()).accounts.map((account) => account.phone);
        expect(phones, isNot(contains(_phone)));
        expect(phones, contains(_other));
        expectReceipt(_phone, id, kept: false);
        expectReceipt(_other, otherId, kept: true);
      });

      test('同一服务清数据时，凭据删除失败保留拦截，成功后清除全部回执', () async {
        final otherId = await pending(_other);
        kit.vault.failDelete = true;
        await expectLater(kit.service.clearData(), throwsStateError);
        expect((await kit.service.state()).accounts, hasLength(2));
        expectReceipt(_phone, id, kept: true);
        expectReceipt(_other, otherId, kept: true);
        kit.fake.requests.clear();
        await expectLater(kit.service.prepay(_phone, id, expected: 100), throwsA(isA<PangguaiException>()));
        await expectLater(kit.service.cancel(_phone, id), throwsA(isA<PangguaiException>()));
        expect(kit.fake.requests, isEmpty);
        kit.vault.failDelete = false;
        await kit.service.clearData();
        expect((await kit.service.state()).accounts, isEmpty);
        expectReceipt(_phone, id, kept: false);
        expectReceipt(_other, otherId, kept: false);
      });
    });

    test('已取消的单（状态 1，自己取消的或没付被胖乖关掉的）：不进首页、不给付、不再发取消（11-28 真机对它取消回 3122）', () async {
      final kit = _Kit();
      await kit.signIn();
      final orderId = await kit.service.place(_phone, goodsId: _washer, skuId: '1102', expected: 100);
      kit.fake.orders[orderId]!['orderStatus'] = 1;
      expect(await kit.service.ongoing(_phone, now: DateTime.utc(2026, 11, 27, 13, 45)), isEmpty);
      await expectLater(kit.service.prepay(_phone, orderId, expected: 100), throwsA(isA<PangguaiException>().having((error) => error.message, 'message', '这一单已取消，重新下单吧')));
      kit.fake.requests.clear();
      await expectLater(kit.service.cancel(_phone, orderId), throwsA(isA<PangguaiException>().having((error) => error.message, 'message', '这一单已经取消了')));
      expect(kit.fake.paths(), ['/order/detail']);
    });

    test('锁机：先重扫拿新会话，核对水种、水卡与余额门槛，参数照契约展开；锁机没等到回复报不确定', () async {
      final kit = _Kit();
      await kit.signIn();
      kit.fake.requests.clear();
      final run = await kit.service.unlock(_phone, _hash, choiceId: '1556', areaId: '6519');
      expect((run.workingId, run.choice.name), ('WORKING1', '常温水'));
      expect(kit.fake.paths(), ['/distributor/scan', '/distributor/unlock']);
      expect(kit.fake.requests.last.fields, {
        'reqMap[imei]': _hash, 'reqMap[accountId]': 'A1', 'reqMap[token]': 'W-S', 'reqMap[washerId]': 'W1', 'reqMap[passagewaySettingId]': '1556',
        'reqMap[passagewaySort]': '3', 'reqMap[chargeAreaId]': '6519', 'reqMap[useIntegral]': '1', 'distributorType': '2', 'scanType': '4', 'token': 'T1',
      });
      await expectLater(kit.service.unlock(_phone, _hash, choiceId: '1557', areaId: '6519'), throwsA(isA<PangguaiException>()));
      kit.fake.waterBalance = 0.2;
      await expectLater(kit.service.unlock(_phone, _hash, choiceId: '1556', areaId: '6519'), throwsA(isA<PangguaiException>().having((error) => error.code, 'code', 'balance')));
      kit.fake.waterBalance = 4.65;
      kit.fake.dropped.add('/distributor/unlock');
      await expectLater(kit.service.unlock(_phone, _hash, choiceId: '1556', areaId: '6519'), throwsA(isA<PangguaiException>().having((error) => error.failure, 'failure', PangguaiFailure.unsure)));
    });

    test('安全存储按外部输入读：坏的整份当没有、坏的一项跳过；清除数据删凭据与最近使用', () async {
      expect(decodePangguaiVault('{').accounts, isEmpty);
      expect(decodePangguaiVault('{"active":"$_phone","accounts":[{"phone":"$_phone","token":"T1","name":"甲"},{"phone":1}]}').accounts.single.token, 'T1');
      final kit = _Kit();
      await kit.signIn();
      await kit.service.inspect(_phone, _washer);
      expect((await kit.service.devices.load(_phone)).single.name, '合成楼-201');
      await kit.service.clearData();
      expect((await kit.service.state()).accounts, isEmpty);
      expect(await kit.service.devices.load(_phone), isEmpty);
    });
  });

  group('页面', () {
    late ToolboxFixture fixture;
    late _Kit kit;

    ToolboxRuntime runtime({ToolboxQrScan? scan}) => ToolboxRuntime.testing(catalog: toolboxCatalog, store: fixture.store, downloads: fixture.manager, scanQrCode: scan, services: {PangguaiService.serviceId: kit.service});

    Future<void> show(WidgetTester tester, Widget page) async {
      await tester.pumpWidget(MaterialApp(theme: campusTheme(), home: page));
      await _settle(tester);
    }

    setUp(() async {
      fixture = ToolboxFixture();
      await fixture.initialize();
      kit = _Kit();
    });
    tearDown(() => fixture.close());

    testWidgets('附近门店、门店设备和订单读取下一页时只显示一个进度图标', (tester) async {
      await tester.runAsync(kit.signIn);
      await tester.binding.setSurfaceSize(const Size(400, 2400));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      kit.fake.firstPages['/shop/nearby/list'] = [
        for (var i = 0; i < PangguaiClient.shopPage; i++) {'id': 'S$i', 'name': '门店$i'},
      ];
      kit.fake.firstPages['/appointNew/near/newMachines'] = [
        for (var i = 0; i < PangguaiClient.machinePage; i++) {'goodsId': 'G$i', 'goodsName': '设备$i', 'deviceWorkStatus': 10},
      ];
      kit.fake.firstPages['/order/list'] = [
        for (var i = 0; i < PangguaiClient.orderPage; i++) {'id': 'O$i', 'orderNo': 'N$i', 'orderStatus': 9, 'payPrice': '1.00'},
      ];

      Future<void> loadMore() async {
        kit.fake.holdNextPage = Completer<void>();
        await tapBusyButton(tester);
        kit.fake.holdNextPage!.complete();
        await _settle(tester);
        expect(find.text('加载更多'), findsNothing);
      }

      await show(tester, PangguaiNearbyPage(service: kit.service, phone: _phone));
      await loadMore();
      await tester.tap(find.text('门店0'));
      await _settle(tester);
      expect(find.byType(PangguaiShopPage), findsOneWidget);
      await loadMore();
      await tester.pumpWidget(const SizedBox());
      await show(tester, PangguaiOrdersPage(service: kit.service, phone: _phone));
      await loadMore();
    });

    testWidgets('冷却期阻止自动请求，订单手动重试能直接请求，成功后恢复自动请求', (tester) async {
      await tester.runAsync(kit.signIn);
      kit.fake.blocked.add('/order/list');
      await show(tester, PangguaiOrdersPage(service: kit.service, phone: _phone));
      expect(find.textContaining('HTTP 405'), findsOneWidget);
      kit.fake.blocked.clear();
      await tester.pumpWidget(const SizedBox());
      await show(tester, PangguaiOrdersPage(service: kit.service, phone: _phone));
      expect(kit.fake.paths().where((path) => path == '/order/list'), hasLength(1));
      expect(find.textContaining('HTTP 405'), findsOneWidget);
      await tester.tap(find.text('重试'));
      await _settle(tester);
      expect(find.text('还没有订单'), findsOneWidget);
      await tester.pumpWidget(const SizedBox());
      await show(tester, PangguaiOrdersPage(service: kit.service, phone: _phone));
      expect(find.text('还没有订单'), findsOneWidget);
      expect(kit.fake.paths().where((path) => path == '/order/list'), hasLength(3));
      await tester.pumpWidget(const SizedBox());
    });

    testWidgets('发码与登录同帧互斥，倒计时期间旧回调也不能重复发码', (tester) async {
      kit.fake.needsCaptcha = true;
      await show(tester, PangguaiPage(runtime: runtime()));
      await tester.enterText(find.widgetWithText(TextField, '胖乖生活手机号'), _phone);
      await tester.enterText(find.widgetWithText(TextField, '短信验证码'), _code);
      final send = tester.widget<OutlinedButton>(find.widgetWithText(OutlinedButton, '获取验证码')).onPressed!;
      final submit = tester.widget<FilledButton>(find.widgetWithText(FilledButton, '登录')).onPressed!;
      send();
      send();
      submit();
      await _settle(tester);
      expect(kit.captcha.shown, 1);
      send();
      submit();
      submit();
      await _settle(tester);
      expect(kit.captcha.shown, 2);
      expect(kit.fake.paths().where((path) => path == '/common/sms/sendCode'), hasLength(1));
      expect(kit.fake.paths().where((path) => path == '/user/reg'), hasLength(1));
      await tester.pumpWidget(const SizedBox());
    });

    testWidgets('没登录时直接发码，发码和登录保留易盾验证，60 秒后才能再发，登录后是账号卡', (tester) async {
      kit.fake.needsCaptcha = true;
      await show(tester, PangguaiPage(runtime: runtime()));
      await tester.enterText(find.widgetWithText(TextField, '胖乖生活手机号'), _phone);
      await tester.tap(find.text('获取验证码'));
      await _settle(tester);
      expect(find.text('使用胖乖生活'), findsNothing);
      expect(find.text('同意并继续'), findsNothing);
      expect((kit.captcha.shown, kit.fake.paths().last), (1, '/common/sms/sendCode'));
      expect(find.textContaining('秒后重发'), findsOneWidget);
      await tester.enterText(find.widgetWithText(TextField, '短信验证码'), _code);
      await tester.tap(find.text('登录'));
      await _settle(tester);
      expect(find.text('合成用户'), findsOneWidget);
      expect(find.text('138****0001'), findsOneWidget);
      expect(find.text('附近门店'), findsOneWidget);
      expect(kit.captcha.shown, 2);
      expect(kit.fake.paths().where((path) => path == '/captcha/checkCaptcha'), hasLength(2));
      await tester.pumpWidget(const SizedBox());
    });

    testWidgets('洗衣机：选程序马上试算，按钮写服务端的实付；算着时又连点了几下，回来只按最后选的再算一次；下单换成订单页并开始付，付好是使用中、写预计几点结束', (tester) async {
      await tester.runAsync(kit.signIn);
      kit.alipay.onPay = () => kit.fake.pay(kit.fake.orders.keys.single);
      await show(tester, PangguaiDevicePage(service: kit.service, phone: _phone, goodsId: _washer));
      expect(find.text('合成楼-201'), findsOneWidget);
      expect(find.text('选好再下单'), findsOneWidget);
      final before = kit.fake.requests.length;
      final held = kit.fake.holdPreview = Completer<void>();
      await tester.tap(find.text('标准洗'));
      await tester.pump();
      expect(kit.fake.requests.skip(before).map((request) => request.path), ['/trade/preview/v4'], reason: '选了马上算，不等');
      for (final program in ['桶自洁', '标准洗', '桶自洁']) {
        await tester.tap(find.text(program));
        await tester.pump();
      }
      expect(find.text('正在算价'), findsOneWidget);
      expect(kit.fake.requests.skip(before).where((request) => request.path == '/trade/preview/v4'), hasLength(1), reason: '算着时不叠请求');
      kit.fake.holdPreview = null;
      held.complete();
      await _settle(tester);
      final previews = kit.fake.requests.skip(before).where((request) => request.path == '/trade/preview/v4').toList();
      expect(previews, hasLength(2));
      expect(previews.last.fields['items'], contains('1102'), reason: '第二次按最后选的桶自洁算');
      expect(find.text('下单并付款 ¥1.00'), findsOneWidget);
      await tester.tap(find.text('下单并付款 ¥1.00'));
      await _settle(tester);
      await _settle(tester);
      expect(kit.alipay.paid, hasLength(1));
      expect(find.text('使用中'), findsOneWidget);
      expect(find.byWidgetPredicate((widget) => widget is DotSeparatedText && widget.text == '预计 21:44:40 结束 · 快好了'), findsOneWidget, reason: '假胖乖付款后写的结束时刻已经过了');
      await tester.pumpWidget(const SizedBox());
    });

    // 11-28 夜再提速：试算与重取详情、档位一起发（少等一个来回），下单仍等三个都核对过。
    testWidgets('点下单时试算与重取详情、档位同时在路上（详情还没回来试算已经发出）；详情没回来不下单，回来对得上才下单、只试算一次', (tester) async {
      await tester.runAsync(kit.signIn);
      kit.alipay.onPay = () => kit.fake.pay(kit.fake.orders.keys.single);
      await show(tester, PangguaiDevicePage(service: kit.service, phone: _phone, goodsId: _washer));
      await tester.tap(find.text('桶自洁'));
      await _settle(tester);
      final before = kit.fake.requests.length;
      final held = kit.fake.holdDetails = Completer<void>();
      await tester.tap(find.text('下单并付款 ¥1.00'));
      await _settle(tester);
      final inFlight = kit.fake.requests.skip(before).map((request) => request.path).toList();
      expect(inFlight.toSet(), {'/goods/normal/details', '/goods/normal/skus', '/trade/preview/v4'}, reason: '详情还压着时三个都已发出');
      expect(inFlight, isNot(contains('/trade/create')), reason: '详情没回来不下单');
      kit.fake.holdDetails = null;
      held.complete();
      await _settle(tester);
      await _settle(tester);
      final sent = kit.fake.requests.skip(before).map((request) => request.path).toList();
      expect(sent.where((path) => path == '/trade/preview/v4'), hasLength(1));
      expect(sent.indexOf('/trade/create'), greaterThan(sent.indexOf('/trade/preview/v4')));
      expect(find.text('使用中'), findsOneWidget);
      await tester.pumpWidget(const SizedBox());
    });

    // 用户 11-28 晚选定（人工决策见 PangguaiService.warmLocation）：诊断包 NNK5V9VD 里点下单后现取定位用了 1.9 秒。
    testWidgets('打开设备页就以不弹授权的方式先读一次位置；还没回来时点下单，等的是同一次、不另起一次', (tester) async {
      await tester.runAsync(kit.signIn);
      kit.alipay.onPay = () => kit.fake.pay(kit.fake.orders.keys.single);
      final locating = kit.locator.hold = Completer<void>();
      await show(tester, PangguaiDevicePage(service: kit.service, phone: _phone, goodsId: _washer));
      expect(kit.locator.asked, [false]);
      await tester.tap(find.text('桶自洁'));
      await _settle(tester);
      await tester.tap(find.text('下单并付款 ¥1.00'));
      await _settle(tester);
      expect(kit.fake.paths().where((path) => path == '/trade/create'), isEmpty, reason: '位置还没到不下单');
      kit.locator.hold = null;
      locating.complete();
      await _settle(tester);
      await _settle(tester);
      expect(kit.locator.asked, [false], reason: '下单等的是打开页面时那一次');
      expect(kit.fake.paths().where((path) => path == '/trade/create'), hasLength(1));
      expect(find.text('使用中'), findsOneWidget);
      await tester.pumpWidget(const SizedBox());
    });

    testWidgets('从最近使用打开设备、下单付款后返回：首页进行中的那单是使用中；下单到拿支付串只发七个请求、中间首页不刷新（订单页关掉时才刷新）', (tester) async {
      await tester.runAsync(kit.signIn);
      await tester.runAsync(() => kit.service.inspect(_phone, _dryer));
      kit.fake.createdAt = _beijingNow();
      kit.alipay.onPay = () => kit.fake.pay(kit.fake.orders.keys.single);
      await show(tester, PangguaiPage(runtime: runtime()));
      expect(find.byIcon(CampusIcons.dryer), findsOneWidget);
      await tester.tap(find.text('合成楼3层吹风'));
      await _settle(tester);
      await tester.tap(find.text('左边1号'));
      await _settle(tester);
      await tester.tap(find.text('3 分钟 ¥0.66'));
      await _settle(tester);
      final before = kit.fake.requests.length;
      await tester.tap(find.text('下单并付款 ¥0.66'));
      await _settle(tester);
      await _settle(tester);
      expect(find.text('使用中'), findsOneWidget);
      final paths = kit.fake.requests.skip(before).map((request) => request.path).toList();
      expect(paths.take(3).toSet(), {'/goods/normal/details', '/goods/normal/skus', '/trade/preview/v4'}, reason: '详情、档位与试算一起发');
      expect(paths.sublist(3, paths.indexOf('/pay/unify/prePay') + 1), ['/trade/create', '/order/detail', '/payChannelRoute/againPay', '/pay/unify/prePay'], reason: '订单页刚读到的订单直接拿去付，中间不插首页刷新');
      await tester.tap(find.byTooltip('返回').last);
      await _settle(tester);
      expect(kit.fake.requests.last.path, '/order/list', reason: '订单页关掉时刷新首页');
      expect(find.byWidgetPredicate((widget) => widget is DotSeparatedText && widget.text.startsWith('使用中 · ')), findsOneWidget);
      await tester.pumpWidget(const SizedBox());
    });

    // 11-28 用户选「秒级倒计时」、首页也显示（诊断包 FN3P1NWK 的截图：23:27 时写「还剩 3 分钟」，实际剩 2 分多）。
    testWidgets('使用中按胖乖服务器时间倒计时：手机慢一小时也按服务器算，跨过整秒才走一格，到点写快好了并停下；首页进行中的卡片同样写', (tester) async {
      await tester.runAsync(kit.signIn);
      final start = DateTime.utc(2026, 11, 28, 15, 27);
      var phone = start;
      kit.clock = () => phone;
      // 胖乖服务器比手机快一小时；订单 2 分 31 秒后结束（按服务器时间）。
      kit.fake.serverMillis = () => phone.add(const Duration(hours: 1)).millisecondsSinceEpoch;
      final ends = start.add(const Duration(hours: 1, seconds: 151));
      String beijing(DateTime utc) => utc.add(const Duration(hours: 8)).toIso8601String().substring(0, 19).replaceFirst('T', ' ');
      kit.fake.orders['O9'] = {
        'id': 'O9', 'orderNo': 'O9', 'orderStatus': 2, 'payPrice': '0.66', 'machineName': '合成楼吹风', 'machineFunctionName': '左边1号', 'shopName': '合成门店', 'shopAutoId': 100000001,
        'createTime': beijing(ends.subtract(const Duration(minutes: 4))), 'payTime': beijing(ends.subtract(const Duration(minutes: 3))), 'completeTime': beijing(ends),
      };
      final clock = formatCampusClock(ends, seconds: true);
      Finder line(String text) => find.byWidgetPredicate((widget) => widget is DotSeparatedText && widget.text == text);
      await show(tester, PangguaiOrderPage(service: kit.service, phone: _phone, orderId: 'O9'));
      expect(line('预计 $clock 结束 · 还剩 2:31'), findsOneWidget);
      phone = phone.add(const Duration(seconds: 1));
      await tester.pump(const Duration(seconds: 1));
      expect(line('预计 $clock 结束 · 还剩 2:30'), findsOneWidget);
      phone = phone.add(const Duration(milliseconds: 400));
      await tester.pump(const Duration(milliseconds: 400));
      expect(line('预计 $clock 结束 · 还剩 2:30'), findsOneWidget, reason: '没跨过整秒不变');
      phone = start.add(const Duration(seconds: 152));
      await tester.pump(const Duration(seconds: 1));
      expect(line('预计 $clock 结束 · 快好了'), findsOneWidget);
      await tester.pumpWidget(const SizedBox());

      phone = start;
      await show(tester, PangguaiPage(runtime: runtime()));
      expect(line('使用中 · 预计 $clock 结束 · 还剩 2:31'), findsOneWidget);
      phone = phone.add(const Duration(seconds: 1));
      await tester.pump(const Duration(seconds: 1));
      expect(line('使用中 · 预计 $clock 结束 · 还剩 2:30'), findsOneWidget);
      await tester.pumpWidget(const SizedBox());
    });

    testWidgets('下单时断网只留看订单，换程序和从订单列表返回都不能再下单', (tester) async {
      await tester.runAsync(kit.signIn);
      kit.fake.dropped.add('/trade/create');
      await show(tester, PangguaiDevicePage(service: kit.service, phone: _phone, goodsId: _washer));
      await tester.tap(find.text('桶自洁'));
      await _settle(tester);
      await tester.tap(find.text('下单并付款 ¥1.00'));
      await _settle(tester);
      expect(find.textContaining('下单并付款'), findsNothing);
      expect(find.text('看订单'), findsOneWidget);
      kit.fake.dropped.clear();
      final count = kit.fake.requests.length;
      await tester.tap(find.text('标准洗'));
      await tester.pump();
      expect(kit.fake.requests, hasLength(count), reason: '未确认时切档不能触发新试算');
      await tester.tap(find.text('看订单'));
      await _settle(tester);
      expect(kit.fake.paths().last, '/order/list');
      await tester.tap(find.byTooltip('返回').last);
      await _settle(tester);
      expect(find.text('看订单'), findsOneWidget);
      expect(find.textContaining('下单并付款'), findsNothing);
      expect(kit.fake.paths().where((path) => path == '/trade/create'), hasLength(1));
      expect(kit.alipay.paid, isEmpty);
      await tester.pumpWidget(const SizedBox());
    });

    Future<void> placeWasher(WidgetTester tester) async {
      await tester.runAsync(kit.signIn);
      await show(tester, PangguaiDevicePage(service: kit.service, phone: _phone, goodsId: _washer));
      await tester.tap(find.text('桶自洁'));
      await _settle(tester);
      await tester.tap(find.text('下单并付款 ¥1.00'));
      await _settle(tester);
      expect(kit.fake.orders, hasLength(1));
    }

    void expectNoPayment({int creates = 1}) {
      final paths = kit.fake.paths();
      expect(paths.where((path) => path == '/trade/create'), hasLength(creates));
      expect(paths, isNot(contains('/payChannelRoute/againPay')));
      expect(paths, isNot(contains('/pay/unify/prePay')));
      expect(kit.alipay.paid, isEmpty);
    }

    Future<PangguaiDevicePage> placeDryerWithSameId(WidgetTester tester, String id) async {
      kit.fake.holdCreate = null;
      kit.fake.loseCreatedReply = false;
      kit.fake.reusedOrderId = id;
      final page = PangguaiDevicePage(service: kit.service, phone: _phone, goodsId: _dryer);
      await show(tester, page);
      await tester.tap(find.text('左边1号'));
      await _settle(tester);
      await tester.tap(find.text('5 分钟 ¥1.00'));
      await _settle(tester);
      await tester.tap(find.text('下单并付款 ¥1.00'));
      await _settle(tester);
      expect(find.byType(PangguaiOrderPage), findsNothing);
      expect(find.textContaining('下单并付款'), findsNothing);
      expect(find.text('看订单'), findsOneWidget);
      expect(kit.fake.paths(), isNot(contains('/order/detail')));
      expectNoPayment(creates: 2);
      return page;
    }

    for (final lost in [false, true]) {
      testWidgets('洗衣机建单${lost ? '回复丢失' : '挂起且吹风机先返回'}，同号回复不自动付款，两台均保留无号占位', (tester) async {
        final response = lost ? null : Completer<void>();
        kit.fake.holdCreate = response;
        kit.fake.loseCreatedReply = lost;
        await placeWasher(tester);
        final id = kit.fake.orders.keys.single;
        final washer = kit.service.placement(_phone, _washer)!;
        expect((washer.placing, washer.orderId), (!lost, null));
        await tester.pumpWidget(const SizedBox());
        await placeDryerWithSameId(tester, id);
        final dryer = kit.service.placement(_phone, _dryer)!;
        expect((dryer.placing, dryer.orderId), (false, null));
        expect((washer.placing, washer.orderId), (!lost, null));

        if (response != null) {
          kit.fake.reusedOrderId = null;
          response.complete();
          await _settle(tester);
        }
        expect((washer.placing, washer.orderId), (false, null));
        expect(kit.fake.paths(), isNot(contains('/order/detail')));
        kit.fake.pay(id);
        await tester.ensureVisible(find.text('看订单'));
        await tester.tap(find.text('看订单'));
        await _settle(tester);
        expect(find.byType(PangguaiOrdersPage), findsOneWidget);
        expect(kit.fake.paths().last, '/order/list');
        expect(kit.service.placement(_phone, _washer), same(washer));
        expect(kit.service.placement(_phone, _dryer), same(dryer));
        expectNoPayment(creates: 2);
        await tester.pumpWidget(const SizedBox());
      });
    }

    testWidgets('吹风机同价建单复用洗衣机 id 时不打开原单、不付款，原单结束后仍只能看列表', (tester) async {
      final response = kit.fake.holdCreate = Completer<void>();
      await placeWasher(tester);
      final id = kit.fake.orders.keys.single;
      await tester.pumpWidget(const SizedBox());
      response.complete();
      await _settle(tester);
      expect(kit.service.placement(_phone, _washer)?.orderId, id);
      expectNoPayment();

      final page = await placeDryerWithSameId(tester, id);
      expect(kit.service.placement(_phone, _washer)?.orderId, id);
      final dryer = kit.service.placement(_phone, _dryer)!;
      expect((dryer.placing, dryer.orderId), (false, null));

      kit.fake.pay(id);
      await tester.ensureVisible(find.text('看订单'));
      await tester.tap(find.text('看订单'));
      await _settle(tester);
      expect(find.byType(PangguaiOrdersPage), findsOneWidget);
      expect(kit.fake.paths().last, '/order/list');
      expect(kit.service.placement(_phone, _washer), isNull);
      expect(kit.service.placement(_phone, _dryer), same(dryer));
      await tester.pumpWidget(const SizedBox());
      await show(tester, page);
      expect(find.text('看订单'), findsOneWidget);
      expect(find.textContaining('下单并付款'), findsNothing);
      expect(kit.fake.paths(), isNot(contains('/order/detail')));
      expectNoPayment(creates: 2);
      await tester.pumpWidget(const SizedBox());
    });

    testWidgets('服务端已建单但回复丢失，销毁设备页再扫码进入仍只能看订单列表', (tester) async {
      kit.fake.loseCreatedReply = true;
      await placeWasher(tester);
      expect(find.text('看订单'), findsOneWidget);
      await tester.pumpWidget(const SizedBox());
      kit.fake.loseCreatedReply = false;
      await show(tester, PangguaiDevicePage(service: kit.service, phone: _phone, code: (key: 'NQT', value: _nqt)));
      final placement = kit.service.placement(_phone, _washer)!;
      expect((placement.placing, placement.orderId), (false, null));
      expect(kit.service.placement(_other, _washer), isNull);
      expect(kit.service.placement(_phone, _dryer), isNull);
      expect(find.textContaining('下单并付款'), findsNothing);
      await expectLater(kit.service.place(_phone, goodsId: _washer, skuId: '1101', expected: 400), throwsA(isA<PangguaiException>()));
      await tester.tap(find.text('看订单'));
      await _settle(tester);
      expect(kit.fake.paths().last, '/order/list');
      expect(find.byKey(ValueKey(kit.fake.orders.keys.single)), findsOneWidget);
      expectNoPayment();
      await tester.pumpWidget(const SizedBox());
    });

    testWidgets('建单在途时销毁设备页，重进等待迟到的原单，再次重进也只打开原单且不自动付', (tester) async {
      final response = kit.fake.holdCreate = Completer<void>();
      await placeWasher(tester);
      final orderId = kit.fake.orders.keys.single;
      await tester.pumpWidget(const SizedBox());
      final device = PangguaiDevicePage(service: kit.service, phone: _phone, goodsId: _washer);
      await show(tester, device);
      expect(kit.service.placement(_phone, _washer)?.placing, isTrue);
      expect(find.textContaining('下单并付款'), findsNothing);
      final duplicate = expectLater(kit.service.place(_phone, goodsId: _washer, skuId: '1102', expected: 100), throwsA(isA<PangguaiException>()));
      await tester.pump();
      response.complete();
      await _settle(tester);
      await duplicate;
      expect(kit.service.placement(_phone, _washer)?.orderId, orderId);
      expect(find.text('看订单'), findsOneWidget);
      await tester.pumpWidget(const SizedBox());
      await show(tester, device);
      expect(find.textContaining('下单并付款'), findsNothing);
      await tester.tap(find.text('看订单'));
      await _settle(tester);
      final details = kit.fake.requests.where((request) => request.path == '/order/detail');
      expect(details.single.fields['orderId'], orderId);
      expect(find.text('用支付宝付 ¥1.00'), findsOneWidget);
      expectNoPayment();
      await tester.pumpWidget(const SizedBox());
    });

    testWidgets('已确认试算一元，建单后首读详情变为两元，重新确认前不取支付串也不拉起支付宝', (tester) async {
      final response = kit.fake.holdCreate = Completer<void>();
      await placeWasher(tester);
      final orderId = kit.fake.orders.keys.single;
      kit.fake.orders[orderId]!['payPrice'] = '2.00';
      response.complete();
      await _settle(tester);
      expect(find.text('金额变成 ¥2.00 了，确认后再付'), findsOneWidget);
      expect(find.text('用支付宝付 ¥2.00'), findsOneWidget);
      expect(kit.fake.paths().where((path) => path == '/order/detail'), hasLength(1));
      expectNoPayment();
      kit.alipay.onPay = () => kit.fake.pay(orderId);
      await tester.tap(find.text('用支付宝付 ¥2.00'));
      await _settle(tester);
      expect(kit.fake.paths().where((path) => path == '/pay/unify/prePay'), hasLength(1));
      expect(kit.alipay.paid, [_payParam('PAY1', '2.00')]);
      expect(find.text('使用中'), findsOneWidget);
      await tester.pumpWidget(const SizedBox());
    });

    testWidgets('尚未发起付款时可从⋯ 取消订单，先确认再取消', (tester) async {
      await tester.runAsync(kit.signIn);
      kit.fake.createdAt = _beijingNow();
      final orderId = (await tester.runAsync(() => kit.service.place(_phone, goodsId: _washer, skuId: '1102', expected: 100)))!;
      await show(tester, PangguaiPage(runtime: runtime()));
      expect(_dotted('待付款 · ¥1.00'), findsOneWidget);
      await tester.tap(find.text('合成楼-201'));
      await _settle(tester);
      expect(find.text('用支付宝付 ¥1.00'), findsOneWidget);
      await tester.tap(find.byTooltip('更多'));
      await _settle(tester);
      await tester.tap(find.text('取消订单').last);
      await _settle(tester);
      expect(kit.fake.paths(), isNot(contains('/order/cancel')));
      await tester.tap(find.text('取消订单').last);
      await _settle(tester);
      expect(kit.fake.orders.containsKey(orderId), isFalse);
      expect(kit.alipay.paid, isEmpty);
      await tester.pumpWidget(const SizedBox());
    });

    Future<({String id, Completer<void> release})> cancelFromOrderPage(WidgetTester tester) async {
      await tester.runAsync(kit.signIn);
      final id = (await tester.runAsync(() => kit.service.place(_phone, goodsId: _washer, skuId: '1102', expected: 100)))!;
      final release = kit.fake.holdCancel = Completer<void>();
      await show(tester, PangguaiPage(runtime: runtime()));
      await tester.tap(find.text('订单'));
      await _settle(tester);
      await tester.tap(find.byKey(ValueKey(id)));
      await _settle(tester);
      expect(find.text('用支付宝付 ¥1.00'), findsOneWidget);
      await tester.tap(find.byTooltip('更多'));
      await _settle(tester);
      await tester.tap(find.text('取消订单').last);
      await _settle(tester);
      expect(kit.fake.paths(), isNot(contains('/order/cancel')));
      await tester.tap(find.text('取消订单').last);
      await _settle(tester);
      expect(kit.fake.requests.singleWhere((request) => request.path == '/order/cancel').fields['orderId'], id);
      expect(find.text('取消中'), findsOneWidget);
      return (id: id, release: release);
    }

    testWidgets('订单页取消在途时返回再重进，接回同一次取消，拦截预支付和再次取消', (tester) async {
      final (:id, :release) = await cancelFromOrderPage(tester);
      final cancelling = kit.service.cancellation(_phone, id)!;
      final original = tester.state(find.byType(PangguaiOrderPage));
      await tester.tap(find.byTooltip('返回'));
      await _settle(tester);
      expect(original.mounted, isFalse);
      expect(find.byType(PangguaiOrdersPage), findsOneWidget);
      final before = kit.fake.requests.length;
      await tester.tap(find.byKey(ValueKey(id)));
      await _settle(tester);
      expect(find.byType(PangguaiOrderPage), findsOneWidget);
      expect(kit.service.cancellation(_phone, id), same(cancelling));
      expect(find.text('取消中'), findsOneWidget);
      expect(find.textContaining('用支付宝付'), findsNothing);
      expect(find.byTooltip('更多'), findsNothing);
      expect(find.text('取消订单'), findsNothing);
      final unsure = throwsA(isA<PangguaiException>().having((error) => error.failure, 'failure', PangguaiFailure.unsure));
      await expectLater(kit.service.prepay(_phone, id, expected: 100), unsure);
      await expectLater(kit.service.cancel(_phone, id), unsure);
      expect(kit.fake.requests.skip(before), isEmpty, reason: '重进不另查详情，并发请求在本机拦截');
      expect(kit.fake.paths().where((path) => path == '/order/cancel'), hasLength(1));
      expectNoPayment();
      release.complete();
      await _settle(tester);
      expect((await cancelling)?.id, id);
      expect(kit.service.cancellation(_phone, id), isNull);
      expect(kit.fake.paths().skip(before), ['/order/hidden']);
      expect(find.text('已取消'), findsOneWidget);
      expect(find.textContaining('用支付宝付'), findsNothing);
      expect(find.byTooltip('更多'), findsNothing);
      expectNoPayment();
      await tester.pumpWidget(const SizedBox());
    });

    testWidgets('订单页退出动画中取消成功，只退回订单列表', (tester) async {
      final (:id, :release) = await cancelFromOrderPage(tester);
      final original = tester.state(find.byType(PangguaiOrderPage));
      final route = ModalRoute.of(original.context)!;
      await tester.tap(find.byTooltip('返回'));
      await tester.pump();
      expect(route.isCurrent, isFalse);
      expect(kit.service.cancellation(_phone, id), isNotNull);
      release.complete();
      await tester.pump();
      expect(kit.fake.orders.containsKey(id), isFalse);
      expect(kit.service.cancellation(_phone, id), isNull);
      expect(original.mounted, isTrue, reason: '取消和隐藏完成时，旧订单页仍在退出动画中');
      await _settle(tester);
      expect(original.mounted, isFalse);
      expect(find.byType(PangguaiOrdersPage), findsOneWidget);
      expectNoPayment();
      await tester.pumpWidget(const SizedBox());
    });

    group('付款核对', () {
      late String orderId;

      setUp(() async {
        await kit.signIn();
        orderId = await kit.service.place(_phone, goodsId: _washer, skuId: '1102', expected: 100);
      });

      PangguaiOrderPage page({String? id, bool autoPay = true}) => PangguaiOrderPage(service: kit.service, phone: _phone, orderId: id ?? orderId, autoPay: autoPay, expectedCents: autoPay ? 100 : null);

      Future<void> holdOriginal(WidgetTester tester) async {
        final original = (await tester.runAsync(() => kit.service.readOrder(_phone, orderId)))!;
        expect(kit.service.beginPayment(_phone, original), isTrue);
      }

      const otherId = 'B';
      Map<String, Object?> sameNumberOrder() => {...kit.fake.orders[orderId]!, 'id': otherId, 'machineName': '合成设备乙'};

      for (final (label, status, payTime) in [
        ('状态 9', 9, null),
        ('状态 0 有付款时间', 0, '2026-11-27 21:42:40'),
        ('已有待核原单', 0, null),
      ]) {
        final hasReceipt = status == 0 && payTime == null;
        for (final reverse in [false, true]) {
          final scenario = '$label和同号可付款单${reverse ? '逆序' : '正序'}返回';

          Future<void> readConflict(WidgetTester tester) async {
            final other = sameNumberOrder();
            if (hasReceipt) await holdOriginal(tester);
            final original = kit.fake.orders[orderId]!
              ..['orderStatus'] = status
              ..['payTime'] = payTime;
            // 假服务按插入顺序倒序返回，直接断言解码后的两行顺序。
            kit.fake.orders
              ..clear()
              ..addAll(reverse ? {orderId: original, otherId: other} : {otherId: other, orderId: original});
            final listed = (await tester.runAsync(() => kit.service.orderPage(_phone)))!;
            expect(listed.map((order) => order.id), reverse ? [otherId, orderId] : [orderId, otherId]);
            final first = listed.singleWhere((order) => order.id == orderId);
            expect((first.status, first.paidAt != null), (status, payTime != null));
            expect(listed.singleWhere((order) => order.id == otherId).payable, isTrue);
            for (final order in listed) {
              expect(kit.service.pendingOrder(_phone, order.id)?.number, 'PAY1');
            }

            // 只留可付款单，避免假预支付接口因重号而先行拒绝，掩盖客户端漏拦截。
            kit.fake.orders.remove(orderId);
          }

          testWidgets('$scenario，自动付款页零预支付、零 SDK 交付', (tester) async {
            await readConflict(tester);
            await show(tester, page(id: otherId));
            expect(kit.fake.requests.last.path, '/order/detail');
            expect(kit.fake.requests.last.fields['orderId'], otherId);
            expect(find.text('付款待核对'), findsOneWidget);
            expect(find.text('再查一次'), findsOneWidget);
            expect(find.textContaining('用支付宝付'), findsNothing);
            expect(find.byTooltip('更多'), findsNothing);
            await expectLater(kit.service.prepay(_phone, otherId, expected: 100), throwsA(isA<PangguaiException>().having((error) => error.failure, 'failure', PangguaiFailure.unsure)));
            expectNoPayment();
            await tester.pumpWidget(const SizedBox());
          });

          if (!hasReceipt) {
            testWidgets('$scenario，点旧付款按钮只核对不交付支付宝', (tester) async {
              kit.fake.orders[otherId] = sameNumberOrder();
              await show(tester, page(id: otherId, autoPay: false));
              expect(find.text('用支付宝付 ¥1.00'), findsOneWidget);
              await readConflict(tester);
              final before = kit.fake.requests.length;
              await tester.tap(find.text('用支付宝付 ¥1.00'));
              await _settle(tester);
              expect(kit.fake.paths().skip(before), ['/order/detail']);
              expect(kit.fake.requests.last.fields['orderId'], otherId);
              expect(find.text('再查一次'), findsOneWidget);
              expectNoPayment();
              await tester.pumpWidget(const SizedBox());
            });
          }
        }
      }

      for (final (status, label) in [(2, '使用中'), (3, '已完成')]) {
        testWidgets('同号异 id 的$label详情只显示待核对，不自动刷新，手动重查不记确认', (tester) async {
          await holdOriginal(tester);
          kit.fake.orders[otherId] = sameNumberOrder();
          kit.fake.pay(otherId);
          kit.fake.orders[otherId]!['orderStatus'] = status;
          final previousLog = campusLog;
          final logs = <String>[];
          campusLog = logs.add;
          addTearDown(() => campusLog = previousLog);
          await show(tester, page(id: otherId, autoPay: false));
          final pending = kit.service.pendingOrder(_phone, otherId)!;
          expect(pending.payment, PangguaiPayment.confirmed);
          expect(pending.paidAt, isNotNull);
          if (status == 2) expect(pending.endsAt, isNotNull);

          void expectPending() {
            expect(kit.service.paymentPending(_phone, orderId), isTrue);
            expect(kit.service.paymentPending(_phone, otherId), isTrue);
            expect(find.text('付款待核对'), findsOneWidget);
            expect(find.text(label), findsNothing);
            expect(find.byType(PangguaiCountdown), findsNothing);
            expect(find.textContaining(' 付款'), findsNothing);
            expect(find.text('付款结果还在确认，请勿重复付款'), findsNothing);
            expect(find.text('再查一次'), findsOneWidget);
            expect(find.textContaining('用支付宝付'), findsNothing);
            expect(find.byTooltip('更多'), findsNothing);
            expectNoPayment();
          }

          expectPending();
          final before = kit.fake.requests.length;
          await tester.pump(const Duration(seconds: 16));
          tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
          tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
          await tester.pump();
          expect(kit.fake.requests, hasLength(before));
          final release = kit.fake.holdOrder = Completer<void>();
          await tester.tap(find.text('再查一次'));
          await tester.pump();
          expect(find.text('确认中'), findsOneWidget);
          release.complete();
          await _settle(tester);
          await tester.pump(const Duration(seconds: 16));
          expect(kit.fake.paths().skip(before), ['/order/detail']);
          expect(kit.fake.requests.last.fields['orderId'], otherId);
          expect(logs.where((line) => line.contains('action=pay_confirmed')), isEmpty);
          expect(logs.where((line) => line.contains('action=pay_unconfirmed')), hasLength(1));
          expectPending();
          await tester.pumpWidget(const SizedBox());
        });
      }

      testWidgets('首页同号冲突的使用中订单优先显示付款待核对，不显示倒计时', (tester) async {
        await holdOriginal(tester);
        kit.fake.orders[otherId] = sameNumberOrder();
        kit.fake.pay(otherId);
        kit.fake.orders.remove(orderId);
        await show(tester, PangguaiPage(runtime: runtime()));
        final pending = kit.service.pendingOrder(_phone, otherId)!;
        expect(pending.running, isTrue);
        expect(pending.endsAt, isNotNull);
        expect(find.byKey(const ValueKey(otherId)), findsOneWidget);
        expect(_dotted('付款待核对'), findsOneWidget);
        expect(find.byType(PangguaiCountdown), findsNothing);
        expectNoPayment();
        await tester.pumpWidget(const SizedBox());
      });

      Future<void> refresh(WidgetTester tester) async {
        final view = tester.widget<CustomScrollView>(find.byType(CustomScrollView));
        unawaited((view.slivers.first as CampusRefreshControl).onRefresh());
        await _settle(tester);
      }

      void expectSinglePayment() {
        final paths = kit.fake.paths();
        for (final path in ['/trade/create', '/payChannelRoute/againPay', '/pay/unify/prePay']) {
          expect(paths.where((sent) => sent == path), hasLength(1), reason: path);
        }
        for (final path in ['/payChannelRoute/againPay', '/pay/unify/prePay']) {
          final request = kit.fake.requests.singleWhere((sent) => sent.path == path);
          expect(request.fields['orderNo'], 'PAY1', reason: '付款用详情的 orderNo，查单用建单的 orderId');
        }
        expect(kit.alipay.paid, hasLength(1));
        expect(paths, isNot(contains('/order/cancel')));
        expect(find.textContaining('用支付宝付'), findsNothing);
        expect(find.byTooltip('更多'), findsNothing);
      }

      void expectUnknown({required int checks}) {
        expectSinglePayment();
        expect(find.text('付款结果还在确认，请勿重复付款'), findsOneWidget);
        expect(find.text('再查一次'), findsOneWidget);
        expect(find.textContaining('可以再付'), findsNothing);
        expect(find.text('已取消付款'), findsNothing);
        expect(kit.service.paymentPending(_phone, orderId), isTrue);
        final pending = kit.service.pendingOrder(_phone, orderId)!;
        expect((pending.id, pending.number, pending.price), (orderId, 'PAY1', 100));
        expect(kit.service.placement(_phone, _washer)?.orderId, orderId);
        final details = kit.fake.requests.where((request) => request.path == '/order/detail');
        expect(details, hasLength(checks + 1), reason: '打开先读一次，之后只查这一单');
        expect(details.map((request) => request.fields['orderId']), everyElement(orderId));
      }

      final valid = _payParam('PAY1', '1.00');
      testWidgets('不同付款编号自动付款拿到相同支付串，第二笔只给核对且 SDK 只收到一次', (tester) async {
        kit.alipay.status = '6001';
        kit.fake.prepayParam = valid;
        await show(tester, page());
        expectUnknown(checks: 1);
        await tester.pumpWidget(const SizedBox());

        kit.fake.orders[otherId] = sameNumberOrder()..['orderNo'] = 'PAY2';
        await show(tester, page(id: otherId));
        expect(kit.service.pendingOrder(_phone, orderId)?.number, 'PAY1');
        expect(kit.service.pendingOrder(_phone, otherId)?.number, 'PAY2');
        expect(find.text('付款待核对'), findsOneWidget);
        expect(find.textContaining('用支付宝付'), findsNothing);
        expect(find.byTooltip('更多'), findsNothing);
        await tester.tap(find.text('再查一次'));
        await _settle(tester);
        expect(find.text('再查一次'), findsOneWidget);
        final prepayments = kit.fake.requests.where((request) => request.path == '/pay/unify/prePay');
        expect(prepayments.map((request) => request.fields['orderNo']), ['PAY1', 'PAY2']);
        expect(kit.alipay.paid, [valid]);
        await tester.pumpWidget(const SizedBox());
      });

      for (final (reason, param) in [
        ('金额变成两元', _payParam('PAY1', '2.00')),
        ('支付方法不符', valid.replaceFirst('method=', 'method=other.')),
        ('缺少支付方法', valid.replaceFirst('method=', 'note=')),
        ('缺少业务内容', 'method=alipay.trade.app.pay&sign=synthetic'),
        ('业务内容损坏', _payString('{')),
        ('缺少金额', _payString('{"out_trade_no":"ALI-PAY1"}')),
        ('重复金额', _payString('{"out_trade_no":"ALI-PAY1","total_amount":"2.00","total_amount":"1.00"}')),
      ]) {
        testWidgets('试算与详情均为一元，预支付串$reason，不拉起支付宝', (tester) async {
          kit.fake.prepayParam = param;
          await show(tester, page());
          expect(kit.fake.paths().where((path) => path == '/pay/unify/prePay'), hasLength(1));
          expect(kit.alipay.paid, isEmpty);
          expect(find.text('这一单没拿到支付宝付款单，请在胖乖生活 App 里付'), findsOneWidget);
          await tester.pumpWidget(const SizedBox());
        });
      }

      testWidgets('自动付款页首次读取失败，点重试只重读订单', (tester) async {
        kit.fake.requests.clear();
        kit.fake.dropped.add('/order/detail');
        await show(tester, page());
        kit.fake.dropped.clear();
        await tester.tap(find.text('重试'));
        await _settle(tester);
        expect(kit.fake.paths(), ['/order/detail', '/order/detail']);
        expect(kit.alipay.paid, isEmpty);
        expect(find.text('用支付宝付 ¥1.00'), findsOneWidget);
        await tester.pumpWidget(const SizedBox());
      });

      testWidgets('没有试算分值的自动付款入口只能手动确认', (tester) async {
        await show(tester, PangguaiOrderPage(service: kit.service, phone: _phone, orderId: orderId, autoPay: true));
        expect(find.text('用支付宝付 ¥1.00'), findsOneWidget);
        expectNoPayment();
        await tester.pumpWidget(const SizedBox());
      });

      testWidgets('手动付款前核对断网，旧待付款快照不能继续付款，重读时订单已关闭', (tester) async {
        await show(tester, page(autoPay: false));
        kit.fake.requests.clear();
        kit.fake.dropped.add('/order/detail');
        await tester.tap(find.text('用支付宝付 ¥1.00'));
        await _settle(tester);
        expect(find.textContaining('用支付宝付'), findsNothing);
        expect(find.byTooltip('更多'), findsNothing);
        kit.fake.dropped.clear();
        kit.fake.orders[orderId]!['orderStatus'] = 1;
        await tester.tap(find.text('重试'));
        await _settle(tester);
        expect(find.text('已取消'), findsOneWidget);
        expect(kit.fake.paths(), ['/order/detail', '/order/detail']);
        expect(kit.alipay.paid, isEmpty);
        await tester.pumpWidget(const SizedBox());
      });

      testWidgets('支付宝报失败后查单断网，重查仍待付款，直到原单已完成才收起核对', (tester) async {
        kit.alipay.status = '4000';
        kit.alipay.onPay = () => kit.fake.dropped.add('/order/detail');
        await show(tester, page());
        expectUnknown(checks: 1);
        kit.fake.dropped.clear();
        await tester.tap(find.text('再查一次'));
        await _settle(tester);
        expectUnknown(checks: 2);
        kit.fake.orders[orderId]!['orderStatus'] = 3;
        await tester.tap(find.text('再查一次'));
        await _settle(tester);
        expect(find.text('已完成'), findsOneWidget);
        expect(find.text('再查一次'), findsNothing);
        expect(kit.service.paymentPending(_phone, orderId), isFalse);
        expectSinglePayment();
        await tester.pumpWidget(const SizedBox());
      });

      testWidgets('支付宝报取消仍查胖乖，待付款时下拉和重进自动付款页均只能核对', (tester) async {
        kit.alipay.status = '6001';
        await show(tester, page());
        expectUnknown(checks: 1);
        await refresh(tester);
        expectUnknown(checks: 2);
        await tester.pumpWidget(const SizedBox());
        await show(tester, page());
        expectUnknown(checks: 3);
        kit.fake.pay(orderId);
        await refresh(tester);
        expect(find.text('使用中'), findsOneWidget);
        expect(find.text('再查一次'), findsNothing);
        expectSinglePayment();
        await tester.pumpWidget(const SizedBox());
      });

      for (final (field, conflict) in [('orderNo', 'PAY2'), ('payPrice', '2.00')]) {
        testWidgets('手动付款前重读同 id 的 $field 变了，保留原单核对，禁止预支付和取消', (tester) async {
          await show(tester, page(autoPay: false));
          kit.fake.orders[orderId]![field] = conflict;
          await tester.tap(find.text('用支付宝付 ¥1.00'));
          await _settle(tester);
          final pending = kit.service.pendingOrder(_phone, orderId)!;
          expect((pending.id, pending.number, pending.price), (orderId, 'PAY1', 100));
          expect(kit.fake.paths().where((path) => path == '/order/detail'), hasLength(2));
          expect(find.text('再查一次'), findsOneWidget);
          expect(find.textContaining('用支付宝付'), findsNothing);
          expect(find.byTooltip('更多'), findsNothing);
          expectNoPayment();
          await tester.pumpWidget(const SizedBox());
        });

        testWidgets('同 id 异 $field 的取消、使用中和完成不能靠查单、刷新或重进解除核对', (tester) async {
          final order = kit.fake.orders[orderId]!;
          final original = order[field];
          kit.alipay.onPay = () {
            order[field] = conflict;
            order['orderStatus'] = 1;
          };
          await show(tester, page());
          expectUnknown(checks: 1);
          expect(find.text('已取消'), findsNothing);
          order['orderStatus'] = 2;
          await refresh(tester);
          expectUnknown(checks: 2);
          expect(find.text('使用中'), findsNothing);
          await tester.pumpWidget(const SizedBox());
          order['orderStatus'] = 3;
          await show(tester, page());
          expectUnknown(checks: 3);
          expect(find.text('已完成'), findsNothing);
          order[field] = original;
          await tester.tap(find.text('再查一次'));
          await _settle(tester);
          expect(find.text('已完成'), findsOneWidget);
          expect(kit.service.paymentPending(_phone, orderId), isFalse);
          expect(kit.service.placement(_phone, _washer), isNull);
          expectSinglePayment();
          await tester.pumpWidget(const SizedBox());
        });
      }

      for (final (status, label) in [(1, '已取消'), (2, '使用中'), (3, '已完成')]) {
        testWidgets('服务认定$label后重进读到旧状态 0 也不能付款或取消', (tester) async {
          final order = kit.fake.orders[orderId]!;
          kit.alipay.onPay = () => order['orderStatus'] = status;
          await show(tester, page());
          expect(find.text(label), findsOneWidget);
          expect(kit.service.paymentPending(_phone, orderId), isFalse);
          expect(kit.service.placement(_phone, _washer), isNull);
          await tester.pumpWidget(const SizedBox());
          order['orderStatus'] = 0;
          await show(tester, page());
          expect(kit.fake.paths().where((path) => path == '/order/detail'), hasLength(3));
          expect(find.text(label), findsOneWidget);
          expect(find.text('待付款'), findsNothing);
          expectSinglePayment();
          await tester.pumpWidget(const SizedBox());
        });
      }

      testWidgets('支付宝报成功但连续 15 次都待付款，停止自动查单，手动查到关闭才显示已取消', (tester) async {
        await show(tester, page());
        for (var index = 0; index < 15; index++) {
          await tester.pump(const Duration(seconds: 2));
        }
        await tester.pump(const Duration(seconds: 30));
        expectUnknown(checks: 15);
        kit.fake.orders[orderId]!['orderStatus'] = 1;
        await tester.tap(find.text('再查一次'));
        await _settle(tester);
        expect(find.text('已取消'), findsOneWidget);
        expect(find.text('再查一次'), findsNothing);
        expect(kit.service.paymentPending(_phone, orderId), isFalse);
        expectSinglePayment();
        await tester.pumpWidget(const SizedBox());
      });

      testWidgets('回到前台和支付宝回调只触发一次查单，超时后的迟到回复不解除核对', (tester) async {
        final sdk = kit.alipay.hold = Completer<void>();
        kit.alipay.status = '6001';
        await show(tester, page(autoPay: false));
        await tester.tap(find.text('用支付宝付 ¥1.00'));
        await _settle(tester);
        expect(find.text('我已付款，查结果'), findsOneWidget);
        final response = kit.fake.holdOrder = Completer<void>();
        final before = kit.fake.requests.length;
        tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
        tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
        sdk.complete();
        await tester.pump();
        expect(kit.fake.paths().skip(before), ['/order/detail']);
        await tester.pump(const Duration(seconds: 16));
        await tester.pump();
        expectUnknown(checks: 2); // 手动发起付款前多核对一次金额。
        kit.fake.pay(orderId);
        response.complete();
        await tester.pump();
        expectUnknown(checks: 2);
        await tester.tap(find.text('再查一次'));
        await _settle(tester);
        expect(find.text('使用中'), findsOneWidget);
        expectSinglePayment();
        await tester.pumpWidget(const SizedBox());
      });

      testWidgets('查单出现未知状态码或错号终态都保留原单，连点重查只发一个请求', (tester) async {
        final order = kit.fake.orders[orderId]!;
        kit.alipay.onPay = () => order['orderStatus'] = 9;
        await show(tester, page());
        expectUnknown(checks: 1);
        order['id'] = 'O2';
        order['orderStatus'] = 3;
        final response = kit.fake.holdOrder = Completer<void>();
        await tester.tap(find.text('再查一次'));
        await tester.tap(find.text('再查一次'));
        await tester.pump();
        response.complete();
        await _settle(tester);
        expectUnknown(checks: 2);
        expect(find.text('已完成'), findsNothing);
        order['id'] = orderId;
        await tester.tap(find.text('再查一次'));
        await _settle(tester);
        expect(find.text('已完成'), findsOneWidget);
        expectSinglePayment();
        await tester.pumpWidget(const SizedBox());
      });
    });

    testWidgets('订单页：付款时胖乖把单关了（变成已取消）原地写已取消，不当成付好了，不再给付也没有⋯；付款区不是提示条锚点', (tester) async {
      await tester.runAsync(kit.signIn);
      final orderId = (await tester.runAsync(() => kit.service.place(_phone, goodsId: _washer, skuId: '1102', expected: 100)))!;
      kit.alipay.onPay = () => kit.fake.orders[orderId]!['orderStatus'] = 1;
      await show(tester, PangguaiOrderPage(service: kit.service, phone: _phone, orderId: orderId, autoPay: true, expectedCents: 100));
      await _settle(tester);
      expect(kit.alipay.paid, hasLength(1));
      expect(find.text('已取消'), findsOneWidget);
      for (final gone in [find.text('使用中'), find.textContaining('用支付宝付'), find.byTooltip('更多')]) {
        expect(gone, findsNothing);
      }
      expect(find.byType(CampusToastAnchor), findsNothing);
      await tester.pumpWidget(const SizedBox());
    });

    testWidgets('被占用的档位照样列出、标「暂不可用」、点不了：吹风机能选的只剩一个位置时直接选上、位置那行照样显示；洗衣机的程序同样', (tester) async {
      await tester.runAsync(kit.signIn);
      kit.fake.skus[_dryer]![0]['stockState'] = 0;
      await show(tester, PangguaiDevicePage(service: kit.service, phone: _phone, goodsId: _dryer));
      CampusGlassChip chip(String label) => tester.widget<CampusGlassChip>(find.widgetWithText(CampusGlassChip, label));
      expect((chip('左边1号 暂不可用').unavailable, chip('左边1号 暂不可用').selected, chip('右边2号').unavailable, chip('右边2号').selected), (true, false, false, true));
      expect(find.text('下单并付款 ¥0.66'), findsOneWidget);
      await tester.tap(find.text('左边1号 暂不可用'));
      await _settle(tester);
      expect(chip('右边2号').selected, isTrue);
      expect(find.byType(CampusToastAnchor), findsNothing);
      kit.fake.skus[_washer]![0]['stockState'] = 0;
      await show(tester, PangguaiDevicePage(key: const ValueKey('washer'), service: kit.service, phone: _phone, goodsId: _washer));
      expect(_dotted('暂不可用 · 约 35 分钟 · ¥4.00 · 标准洗说明'), findsOneWidget);
      expect(find.text('下单并付款 ¥1.00'), findsOneWidget);
      await tester.tap(find.text('标准洗'));
      await _settle(tester);
      expect(find.text('下单并付款 ¥1.00'), findsOneWidget);
      await tester.pumpWidget(const SizedBox());
    });

    testWidgets('吹风机：先选位置再选时长，关着的时长不列；只有一个时长的位置直接选好', (tester) async {
      await tester.runAsync(kit.signIn);
      await show(tester, PangguaiDevicePage(service: kit.service, phone: _phone, goodsId: _dryer));
      expect(find.text('先选位置'), findsOneWidget);
      await tester.tap(find.text('左边1号'));
      await _settle(tester);
      expect(find.text('7 分钟 ¥1.20'), findsNothing);
      expect(find.text('选好再下单'), findsOneWidget);
      await tester.tap(find.text('3 分钟 ¥0.66'));
      await _settle(tester);
      expect(find.text('下单并付款 ¥0.66'), findsOneWidget);
      await tester.tap(find.text('右边2号'));
      await _settle(tester);
      expect(find.text('下单并付款 ¥0.66'), findsOneWidget);
      await tester.pumpWidget(const SizedBox());
    });

    testWidgets('扫码后定位失败可留空坐标，变价仍须重新确认，按空坐标签名且只建一次单', (tester) async {
      await tester.runAsync(kit.signIn);
      kit.locator.problem = PangguaiLocationProblem.unavailable;
      kit.alipay.onPay = () => kit.fake.pay(kit.fake.orders.keys.single);
      await show(tester, PangguaiDevicePage(service: kit.service, phone: _phone, code: (key: 'NQT', value: _nqt)));
      expect(kit.fake.paths(), contains('/goods/scan/v2'));
      await tester.tap(find.text('桶自洁'));
      await _settle(tester);
      kit.fake.bump = 1;
      await tester.tap(find.text('下单并付款 ¥1.00'));
      await _settle(tester);
      expect(kit.fake.orders, isEmpty);
      expect(kit.alipay.paid, isEmpty);
      expect(find.text('价格变成 ¥1.01 了，确认后再点一次'), findsOneWidget);
      await tester.tap(find.text('下单并付款 ¥1.01'));
      await _settle(tester);
      await _settle(tester);
      final create = kit.fake.requests.singleWhere((request) => request.path == '/trade/create');
      expect((create.headers['lat'], create.headers['lng']), ('', ''));
      expect(
        create.headers['orderrisksign'],
        pangguaiRiskSign('/trade/create', token: 'T1', timestamp: create.headers['orderRiskTimestamp']!, category: '00', imei: '860000000000001', latitude: '', longitude: ''),
      );
      expect(kit.alipay.paid, hasLength(1));
      expect(find.text('使用中'), findsOneWidget);
      await tester.pumpWidget(const SizedBox());
    });

    testWidgets('不能用的设备写原因、不给下单；非扫码下单要位置：没权限原地写明并给「去设置」', (tester) async {
      await tester.runAsync(kit.signIn);
      await show(tester, PangguaiDevicePage(service: kit.service, phone: _phone, goodsId: _offline));
      expect(find.textContaining('4204'), findsOneWidget);
      expect(find.textContaining('下单'), findsNothing);
      kit.locator.problem = PangguaiLocationProblem.denied;
      await show(tester, PangguaiDevicePage(key: const ValueKey('washer'), service: kit.service, phone: _phone, goodsId: _washer));
      await tester.tap(find.text('标准洗'));
      await _settle(tester);
      await tester.tap(find.text('下单并付款 ¥4.00'));
      await _settle(tester);
      expect(find.text('下单要用手机位置：要允许使用位置'), findsOneWidget);
      await tester.tap(find.text('去设置'));
      await _settle(tester);
      expect(kit.locator.opened, [PangguaiLocationProblem.denied]);
      expect(kit.fake.orders, isEmpty);
      await tester.pumpWidget(const SizedBox());
    });

    testWidgets('水卡充值先复核商户、区域、账号、金额和赠额，变化时清空选择，同帧只跳一次支付宝', (tester) async {
      await tester.runAsync(kit.signIn);
      const channel = MethodChannel('plugins.flutter.io/url_launcher');
      final messenger = tester.binding.defaultBinaryMessenger;
      var launches = 0;
      messenger.setMockMethodCallHandler(channel, (call) async {
        if (call.method == 'launch') launches++;
        return true;
      });
      addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
      await tester.binding.setSurfaceSize(const Size(400, 1200));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      await show(tester, PangguaiWaterPage(service: kit.service, phone: _phone, hash: _hash));
      await tester.tap(find.text('充值'));
      await _settleWater(tester);
      Finder pay() => find.widgetWithText(FilledButton, '去支付宝充 ¥${lifeYuan(kit.fake.rechargeAmount * 100)}');
      for (final change in <void Function()>[
        () => kit.fake.merchant = 'CDEF',
        () => kit.fake.merchantArea = 'BAFE',
        () => kit.fake.waterAccount = 'A2',
        () => kit.fake.rechargeAmount = 20,
        () => kit.fake.giftAmount = 1,
      ]) {
        final press = tester.widget<FilledButton>(pay()).onPressed!;
        change();
        await tester.pump(const Duration(seconds: 4));
        await _settleWater(tester);
        press();
        await _settleWater(tester);
        expect(launches, 0);
        expect(find.text('充值信息已变化，请重新选择档位'), findsOneWidget);
        expect(tester.widget<FilledButton>(find.widgetWithText(FilledButton, '去支付宝充值')).onPressed, isNull);
        await tester.tap(find.byKey(const ValueKey('64950')));
        await tester.pump();
      }
      expect(find.text('¥20.00 送 ¥1.00'), findsOneWidget);
      final press = tester.widget<FilledButton>(pay()).onPressed!;
      final before = kit.fake.paths().where((path) => path == '/distributor/scan').length;
      press();
      press();
      await _settleWater(tester);
      expect(kit.fake.paths().where((path) => path == '/distributor/scan'), hasLength(before + 1));
      expect(launches, 1);
      await tester.pumpWidget(const SizedBox());
    });

    testWidgets('饮水机：默认常温水，开启后仍可选择水种和返回；余额不够不给取水；充值档位点了才读', (tester) async {
      await tester.runAsync(kit.signIn);
      await show(tester, PangguaiWaterPage(service: kit.service, phone: _phone, hash: _hash));
      expect(find.text('¥4.65'), findsOneWidget);
      // 出不了的水种是虚线空心的「暂不可用」，不是压淡一点的普通标签；选择卡不是提示条锚点（提示条会压住上面的设备卡）。
      expect(tester.widget<CampusGlassChip>(find.widgetWithText(CampusGlassChip, '冰水 暂不可用')).unavailable, isTrue);
      expect(find.byType(CampusToastAnchor), findsNothing);
      expect(kit.fake.paths().contains('/ewash/api/scanLd/getLdRechargeGift.json'), isFalse);
      await tester.tap(find.text('开始取水'));
      await _settleWater(tester);
      expect(find.text('按机器上闪灯的按钮出水，再按一次停止'), findsOneWidget);
      expect(find.text('好了'), findsNothing);
      kit.fake.waterState = 5;
      await tester.pump(const Duration(seconds: 4));
      await _settleWater(tester);
      expect(find.text('开始取水'), findsOneWidget);
      await tester.tap(find.text('充值'));
      await _settleWater(tester);
      expect(find.text('¥100.00 送 ¥10.00'), findsOneWidget);
      kit.fake.waterBalance = 0.1;
      await tester.pumpWidget(const SizedBox());
      await show(tester, PangguaiWaterPage(key: const ValueKey('short'), service: kit.service, phone: _phone, hash: _hash));
      expect(find.text('不到 ¥0.30，先充值'), findsOneWidget);
      expect(tester.widget<FilledButton>(find.ancestor(of: find.text('开始取水'), matching: find.byType(FilledButton))).onPressed, isNull);
      await tester.pumpWidget(const SizedBox());
      await tester.pump(const Duration(seconds: 10));
    });

    testWidgets('饮水机：水种尚未释放时仍能选其他水，恢复后选项自动可用；不重复锁机', (tester) async {
      await tester.runAsync(kit.signIn);
      await show(tester, PangguaiWaterPage(service: kit.service, phone: _phone, hash: _hash));
      await tester.tap(find.text('开始取水'));
      await _settleWater(tester);
      kit.fake.waterState = 2;
      kit.fake.waterAvailable = false;
      await tester.pump(const Duration(seconds: 4)); await _settleWater(tester);
      expect(find.text('常温水 暂不可用'), findsOneWidget);
      expect(find.text('正在看取水状态'), findsNothing);
      expect(find.text('好了'), findsNothing);
      kit.fake.waterState = 5;
      await tester.pump(const Duration(seconds: 4)); await _settleWater(tester);
      expect(find.text('常温水 暂不可用'), findsOneWidget);
      expect(_waterStart(tester).onPressed, isNull);
      kit.fake.waterAvailable = true;
      kit.fake.waterBalance = 4.4;
      await tester.pump(const Duration(seconds: 4)); await _settleWater(tester);
      expect(find.text('¥4.40'), findsOneWidget);
      expect(find.text('开始取水'), findsOneWidget);
      expect(tester.widget<CampusGlassChip>(find.byKey(const ValueKey('1556'))).selected, isTrue);
      expect(kit.fake.paths().where((p) => p == '/distributor/unlock'), hasLength(1));
      final records = kit.fake.paths().where((p) => p == '/distributorOrder/list').length;
      await tester.pump(const Duration(seconds: 4)); await _settleWater(tester);
      await tester.pump(const Duration(seconds: 4)); await _settleWater(tester);
      expect(kit.fake.paths().where((p) => p == '/distributorOrder/list').length, greaterThan(records));
      await tester.pumpWidget(const SizedBox());
    });

    testWidgets('饮水机：开启成功留在选择区，其他人占用的水种独立刷新，可继续开启另一水种', (tester) async {
      await tester.runAsync(kit.signIn);
      await show(tester, PangguaiWaterPage(service: kit.service, phone: _phone, hash: _hash));
      await tester.tap(find.text('开始取水')); await _settleWater(tester);
      expect(find.text('常温水已开启'), findsOneWidget);
      expect(find.text('返回首页'), findsNothing);
      expect(tester.widget<Semantics>(find.byKey(const ValueKey('water-opened'))).properties.liveRegion, isTrue);
      expect(find.text('正在看取水状态'), findsNothing);
      expect(find.text('常温水 已开启'), findsOneWidget);
      expect(_waterStart(tester).onPressed, isNull, reason: '刚开启的水种不立即重发');
      kit.fake.waterAvailable = false;
      kit.fake.hotAvailable = false;
      kit.fake.waterWorkStatus = 2;
      await tester.pump(const Duration(seconds: 4)); await _settleWater(tester);
      expect(find.text('常温水 暂不可用'), findsOneWidget);
      expect(find.text('开水 暂不可用'), findsOneWidget, reason: '另一个人的水路也实时更新');
      kit.fake.hotAvailable = true;
      await tester.pump(const Duration(seconds: 4)); await _settleWater(tester);
      await tester.tap(find.byKey(const ValueKey('4063'))); await tester.pump();
      expect(_waterStart(tester).onPressed, isNotNull, reason: '常温水没释放也可开其他水');
      await tester.tap(find.text('开始取水')); await _settleWater(tester);
      expect(find.text('开水已开启'), findsOneWidget);
      expect(kit.fake.paths().where((p) => p == '/distributor/unlock'), hasLength(2));
      kit.fake.hotAvailable = false;
      await tester.pump(const Duration(seconds: 4)); await _settleWater(tester);
      kit.fake.waterAvailable = true;
      await tester.pump(const Duration(seconds: 4)); await _settleWater(tester);
      expect(find.text('常温水 ¥0.20/升'), findsOneWidget);
      expect(find.text('开水 暂不可用'), findsOneWidget);
      expect(tester.widget<CampusGlassChip>(find.byKey(const ValueKey('4063'))).selected, isTrue, reason: '另一水种恢复不抢当前选择');
      await tester.tap(find.byKey(const ValueKey('1556'))); await tester.pump();
      expect(_waterStart(tester).onPressed, isNotNull);
      expect(kit.fake.paths().where((p) => p == '/distributor/unlock'), hasLength(2), reason: '可用性变化不自动开启');
      await tester.pumpWidget(const SizedBox());
    });

    testWidgets('饮水机：开启成功可立即返回首页，离开停止刷新，不等待水种恢复', (tester) async {
      await tester.runAsync(kit.signIn);
      final nav = GlobalKey<NavigatorState>();
      await tester.pumpWidget(MaterialApp(theme: campusTheme(), navigatorKey: nav, home: const Scaffold(body: Text('胖乖首页'))));
      unawaited(nav.currentState!.push<void>(CampusPageRoute(builder: (_) => PangguaiWaterPage(service: kit.service, phone: _phone, hash: _hash))));
      await _settle(tester);
      await tester.tap(find.text('开始取水')); await _settleWater(tester);
      expect(find.text('返回首页'), findsNothing);
      await tester.pump(const Duration(seconds: 6)); await _settleWater(tester);
      expect(find.byKey(const ValueKey('water-opened')), findsNothing, reason: '成功提示最多保留四秒');
      await tester.tap(find.byTooltip('返回').last); await _settle(tester);
      expect(find.text('胖乖首页'), findsOneWidget);
      expect(find.byType(PangguaiWaterPage), findsNothing);
      final count = kit.fake.requests.length;
      await tester.pump(const Duration(seconds: 20)); await _settleWater(tester);
      expect(kit.fake.requests, hasLength(count));
      expect(kit.fake.paths().where((p) => p == '/distributor/unlock'), hasLength(1));
      await tester.pumpWidget(const SizedBox());
    });

    testWidgets('饮水机：成功提示四秒消失；提前查到结束或切水种立即收起，新开启重新计时', (tester) async {
      await tester.runAsync(kit.signIn);
      await show(tester, PangguaiWaterPage(service: kit.service, phone: _phone, hash: _hash));
      await tester.tap(find.text('开始取水')); await _settleWater(tester);
      expect(find.text('常温水已开启'), findsOneWidget);
      await tester.pump(const Duration(seconds: 3)); await _settleWater(tester);
      expect(find.text('常温水已开启'), findsOneWidget);
      await tester.pump(const Duration(seconds: 1)); await _settleWater(tester);
      expect(find.byKey(const ValueKey('water-opened')), findsNothing);
      kit.fake.waterState = 5;
      unawaited((tester.widget<CustomScrollView>(find.byType(CustomScrollView)).slivers.first as CampusRefreshControl).onRefresh());
      await _settleWater(tester);
      await tester.tap(find.text('开始取水')); await _settleWater(tester);
      expect(find.text('常温水已开启'), findsOneWidget);
      await tester.pump(const Duration(seconds: 1));
      unawaited((tester.widget<CustomScrollView>(find.byType(CustomScrollView)).slivers.first as CampusRefreshControl).onRefresh());
      await _settleWater(tester);
      expect(find.byKey(const ValueKey('water-opened')), findsNothing, reason: '已确认结束，即使没满四秒也撤掉');
      await tester.tap(find.text('开始取水')); await _settleWater(tester);
      expect(find.text('常温水已开启'), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('4063'))); await tester.pump();
      expect(find.byKey(const ValueKey('water-opened')), findsNothing, reason: '换水种不留旧成功提示');
      await tester.tap(find.text('开始取水')); await _settleWater(tester);
      expect(find.text('开水已开启'), findsOneWidget);
      await tester.pumpWidget(const SizedBox());
      await tester.pump(const Duration(seconds: 5));
      expect(tester.takeException(), isNull, reason: '离开后取消提示计时');
    });

    testWidgets('饮水机：选择区的可用性自动更新，失效选择不变成开水，恢复后可继续取', (tester) async {
      await tester.runAsync(kit.signIn);
      await show(tester, PangguaiWaterPage(service: kit.service, phone: _phone, hash: _hash));
      kit.fake.waterAvailable = false;
      await tester.pump(const Duration(seconds: 4)); await _settleWater(tester);
      expect(find.text('常温水 暂不可用'), findsOneWidget);
      expect(tester.widget<CampusGlassChip>(find.byKey(const ValueKey('1556'))).selected, isTrue);
      FilledButton start() => tester.widget<FilledButton>(find.ancestor(of: find.text('开始取水'), matching: find.byType(FilledButton)));
      expect(start().onPressed, isNull);
      kit.fake.waterAvailable = true;
      await tester.pump(const Duration(seconds: 4)); await _settleWater(tester);
      expect(start().onPressed, isNotNull);
      expect(kit.fake.paths().where((p) => p == '/distributorOrder/list'), hasLength(1), reason: '状态变化后延迟查记录，不每轮重取');
      await tester.pumpWidget(const SizedBox());
    });

    testWidgets('饮水机：查状态失败保留这次取水，不再自动请求；手动刷新后恢复跟踪', (tester) async {
      await tester.runAsync(kit.signIn);
      await show(tester, PangguaiWaterPage(service: kit.service, phone: _phone, hash: _hash));
      await tester.tap(find.text('开始取水')); await _settleWater(tester);
      kit.fake.dropped.add('/distributor/deviceStatus');
      await tester.pump(const Duration(seconds: 4)); await _settleWater(tester);
      expect(find.text('刷新状态'), findsOneWidget);
      expect(_waterStart(tester).onPressed, isNull);
      final count = kit.fake.requests.length;
      await tester.pump(const Duration(seconds: 20)); await _settleWater(tester);
      expect(kit.fake.requests, hasLength(count));
      kit.fake.dropped.clear(); kit.fake.waterState = 5;
      await tester.tap(find.text('刷新状态')); await _settleWater(tester);
      expect(find.text('开始取水'), findsOneWidget);
      expect(kit.fake.paths().where((p) => p == '/distributor/unlock'), hasLength(1));
      await tester.pumpWidget(const SizedBox());
    });

    testWidgets('饮水机：后台不轮询，迟到状态不补发扫码；回前台立即查，不沿用一分钟上限', (tester) async {
      await tester.runAsync(kit.signIn);
      await show(tester, PangguaiWaterPage(service: kit.service, phone: _phone, hash: _hash));
      await tester.tap(find.text('开始取水')); await _settleWater(tester);
      for (var i = 0; i < 16; i++) { await tester.pump(const Duration(seconds: 4)); await _settleWater(tester); }
      expect(kit.fake.paths().where((p) => p == '/distributor/deviceStatus'), hasLength(16));
      kit.fake.waterState = 5;
      final hold = kit.fake.holdWaterStatus = Completer<void>();
      await tester.pump(const Duration(seconds: 4)); await _settleWater(tester);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      final count = kit.fake.requests.length;
      hold.complete(); await _settleWater(tester);
      await tester.pump(const Duration(seconds: 20)); await _settleWater(tester);
      expect(kit.fake.requests, hasLength(count));
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await _settleWater(tester);
      expect(find.text('开始取水'), findsOneWidget);
      await tester.pumpWidget(const SizedBox());
    });

    testWidgets('饮水机：慢刷新不堆请求，点击取水等旧查询结束且旧快照不覆盖新会话', (tester) async {
      await tester.runAsync(kit.signIn);
      await show(tester, PangguaiWaterPage(service: kit.service, phone: _phone, hash: _hash));
      final hold = kit.fake.holdWaterScan = Completer<void>();
      await tester.pump(const Duration(seconds: 4)); await _settleWater(tester);
      final count = kit.fake.requests.length;
      await tester.pump(const Duration(seconds: 8)); await _settleWater(tester);
      expect(kit.fake.requests, hasLength(count));
      await tester.tap(find.text('开始取水')); await _settleWater(tester);
      expect(kit.fake.paths().contains('/distributor/unlock'), isFalse);
      hold.complete(); kit.fake.holdWaterScan = null;
      await _settleWater(tester);
      expect(find.text('按机器上闪灯的按钮出水，再按一次停止'), findsOneWidget);
      expect(kit.fake.paths().where((p) => p == '/distributor/unlock'), hasLength(1));
      await tester.pumpWidget(const SizedBox());
    });

    testWidgets('饮水机：没给取水编号也保留全部选项，下一次扫描按各水种更新，不宣称结算完成', (tester) async {
      await tester.runAsync(kit.signIn); kit.fake.workingId = null;
      await show(tester, PangguaiWaterPage(service: kit.service, phone: _phone, hash: _hash));
      await tester.tap(find.text('开始取水')); await _settleWater(tester);
      expect(_waterStart(tester).onPressed, isNull);
      await tester.pump(const Duration(seconds: 4)); await _settleWater(tester);
      expect(_waterStart(tester).onPressed, isNotNull);
      kit.fake.waterAvailable = false;
      await tester.pump(const Duration(seconds: 4)); await _settleWater(tester);
      kit.fake.waterAvailable = true;
      await tester.pump(const Duration(seconds: 4)); await _settleWater(tester);
      expect(find.text('开始取水'), findsOneWidget);
      expect(kit.fake.paths().contains('/distributor/deviceStatus'), isFalse);
      await tester.pumpWidget(const SizedBox());
    });

    testWidgets('饮水机：页面被盖住不再请求，返回立即更新；离开后迟到结果不发后续请求', (tester) async {
      await tester.runAsync(kit.signIn);
      await show(tester, PangguaiWaterPage(service: kit.service, phone: _phone, hash: _hash));
      final context = tester.element(find.byType(PangguaiWaterPage));
      unawaited(Navigator.of(context).push<void>(CampusPageRoute(builder: (_) => const Scaffold(body: Text('其他页面')))));
      await _settle(tester);
      final count = kit.fake.requests.length;
      kit.fake.waterAvailable = false;
      await tester.pump(const Duration(seconds: 20)); await _settleWater(tester);
      expect(kit.fake.requests, hasLength(count));
      Navigator.of(context).pop(); await _settle(tester);
      expect(find.text('常温水 暂不可用'), findsOneWidget);
      final hold = kit.fake.holdWaterScan = Completer<void>();
      await tester.pump(const Duration(seconds: 4)); await _settleWater(tester);
      await tester.pumpWidget(const SizedBox());
      final afterClose = kit.fake.requests.length;
      hold.complete(); await _settleWater(tester);
      await tester.pump(const Duration(seconds: 20));
      expect(kit.fake.requests, hasLength(afterClose));
    });

    testWidgets('饮水机：自动监测到时暂停并提供刷新，不把使用中当完成；刷新不重复锁机', (tester) async {
      await tester.runAsync(kit.signIn);
      var now = DateTime.utc(2026, 12, 1);
      kit.clock = () => now;
      await show(tester, PangguaiWaterPage(service: kit.service, phone: _phone, hash: _hash));
      await tester.tap(find.text('开始取水')); await _settleWater(tester);
      now = now.add(const Duration(minutes: 11));
      final count = kit.fake.requests.length;
      await tester.pump(const Duration(seconds: 4)); await _settleWater(tester);
      expect(kit.fake.requests, hasLength(count));
      expect(find.text('自动更新已暂停，请刷新状态'), findsOneWidget);
      expect(_waterStart(tester).onPressed, isNull);
      kit.fake.waterState = 5;
      await tester.tap(find.text('刷新状态')); await _settleWater(tester);
      expect(find.text('开始取水'), findsOneWidget);
      expect(kit.fake.paths().where((p) => p == '/distributor/unlock'), hasLength(1));
      await tester.pumpWidget(const SizedBox());
    });

    testWidgets('首页：凭据失效时原地重新登录这个账号，手机号不能改；扫码直接换成设备页', (tester) async {
      await tester.runAsync(kit.signIn);
      Future<String?> scan(BuildContext context, String hint, String? Function(String raw) accept, {Widget Function(String raw)? then}) async {
        expect(accept('https://example.com'), isNotNull);
        const raw = 'https://h5.qiekj.com/skip?NQT=$_nqt';
        expect(accept(raw), isNull);
        await Navigator.of(context).push<void>(CampusPageRoute(builder: (_) => then!(raw)));
        return null;
      }

      await show(tester, PangguaiPage(runtime: runtime(scan: scan)));
      await tester.tap(find.text('扫码'));
      await _settle(tester);
      expect(find.text('合成楼-201'), findsOneWidget);
      expect(kit.fake.requests.any((request) => request.path == '/goods/scan/v2' && request.fields['NQT'] == _nqt), isTrue);
      await tester.tap(find.byTooltip('返回').last);
      await _settle(tester);
      kit.fake.expired.add('T1');
      await tester.pumpWidget(const SizedBox());
      await show(tester, PangguaiPage(key: const ValueKey('again'), runtime: runtime()));
      expect(find.text('登录过期了，请重新登录'), findsOneWidget);
      final phone = tester.widget<TextField>(find.widgetWithText(TextField, '胖乖生活手机号'));
      expect(phone.controller!.text, _phone);
      expect(phone.enabled, isFalse);
      await tester.pumpWidget(const SizedBox());
    });

    testWidgets('35 位饮水机码从首页扫码进入饮水机页，完整原串交给扫码接口', (tester) async {
      await tester.runAsync(kit.signIn);
      const extended = '${_hash}ABC';
      Future<String?> scan(BuildContext context, String hint, String? Function(String raw) accept, {Widget Function(String raw)? then}) async {
        const raw = 'http://apwork.cn/scan/qie?$extended';
        expect(accept(raw), isNull);
        await Navigator.of(context).push<void>(CampusPageRoute(builder: (_) => then!(raw)));
        return null;
      }
      await show(tester, PangguaiPage(runtime: runtime(scan: scan)));
      await tester.tap(find.text('扫码'));
      await _settle(tester);
      expect(find.text('开始取水'), findsOneWidget);
      expect(kit.fake.requests.any((r) => r.path == '/distributor/scan' && r.fields['reqMap[imei]'] == extended), isTrue);
      expect(kit.fake.paths(), isNot(contains('/distributor/unlock')));
      await tester.pumpWidget(const SizedBox());
    });

    testWidgets('附近门店：按位置列门店（距离、空闲几台），点进门店看设备状态，再点进设备页', (tester) async {
      await tester.runAsync(kit.signIn);
      await show(tester, PangguaiPage(runtime: runtime()));
      await tester.tap(find.text('附近门店'));
      await _settle(tester);
      expect(_dotted('1.3 公里 · 空闲 19/20 台'), findsOneWidget);
      expect(find.text('合成门店'), findsOneWidget);
      await tester.tap(find.text('合成门店'));
      await _settle(tester);
      expect(_dotted('空闲'), findsOneWidget);
      expect(_dotted('使用中 · 还剩 21分钟'), findsOneWidget);
      await tester.tap(find.text('合成楼-201'));
      await _settle(tester);
      expect(find.text('标准洗'), findsOneWidget);
      final shops = kit.fake.requests.firstWhere((request) => request.path == '/shop/nearby/list');
      expect((shops.fields['latitude'], shops.fields['longitude'], shops.fields['pageSize']), ('36.123456', '117.654321', '10'));
      await tester.pumpWidget(const SizedBox());
    });

    test('生活登记了胖乖生活：默认开启，开关 toolbox.life.pangguai 远程关闭时不显示、路由回到生活', () {
      final closed = ToolboxRuntime.testing(catalog: toolboxCatalog, store: fixture.store, downloads: fixture.manager, features: _Gate({}));
      final life = closed.modules.singleWhere((module) => module.id == 'life');
      final pangguai = life.children.singleWhere((child) => child.id == PangguaiService.serviceId);
      expect((pangguai.flag?.id, pangguai.flag?.fallback, pangguai.clearedData.isNotEmpty), ('toolbox.life.pangguai', true, true));
      expect(featureFlags, contains(pangguaiFlag));
      expect(toolboxVisible(pangguai), isTrue);
      expect(toolboxRedirect([life], '/toolbox/life/pangguai'), isNull);
      expect(toolboxVisible(pangguai, features: closed.features), isFalse);
      expect(toolboxRedirect([life], '/toolbox/life/pangguai', features: closed.features), '/toolbox/life');
      final open = _Gate({'toolbox.life.pangguai'});
      expect(toolboxVisible(pangguai, features: open), isTrue);
      expect(toolboxRedirect([life], '/toolbox/life/pangguai', features: open), isNull);
    });
  });
}

Finder _dotted(String text) => find.byWidgetPredicate((widget) => widget is DotSeparatedText && widget.text == text);

// 此刻的北京时间写法（假胖乖的订单时刻用，同胖乖协议）。
String _beijingNow() => DateTime.now().toUtc().add(const Duration(hours: 8)).toIso8601String().substring(0, 19).replaceFirst('T', ' ');

// 让假服务端（真实异步）与界面都走完：按真实时间等一小会儿再推一帧，最多约 2 秒。
Future<void> _settle(WidgetTester tester) async {
  for (var index = 0; index < 20; index++) {
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 20)));
    await tester.pump(const Duration(milliseconds: 100));
  }
}

// 轮询测试只排空真实IO，不额外推进两秒，否则会越过下一次查询/把挂起请求推到超时。
Future<void> _settleWater(WidgetTester tester) async {
  for (var i = 0; i < 12; i++) {
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 20)));
    await tester.pump();
  }
}

FilledButton _waterStart(WidgetTester tester) => tester.widget<FilledButton>(find.ancestor(of: find.text('开始取水'), matching: find.byType(FilledButton)));
