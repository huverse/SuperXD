import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

import 'package:superxd/theme/campus_field_table.dart';
import 'package:superxd/theme/campus_glass_controls.dart';
import 'package:superxd/theme/campus_theme.dart';
import 'package:superxd/theme/campus_transitions.dart';
import 'package:superxd/theme/dot_separated_text.dart';
import 'package:superxd/toolbox/life/life_alipay.dart';
import 'package:superxd/toolbox/life/life_money.dart';
import 'package:superxd/toolbox/life/zhuli/zhuli_client.dart';
import 'package:superxd/toolbox/life/zhuli/zhuli_devices.dart';
import 'package:superxd/toolbox/life/zhuli/zhuli_http.dart';
import 'package:superxd/toolbox/life/zhuli/zhuli_models.dart';
import 'package:superxd/toolbox/life/zhuli/zhuli_orders_page.dart';
import 'package:superxd/toolbox/life/zhuli/zhuli_page.dart';
import 'package:superxd/toolbox/life/zhuli/zhuli_protocol.dart';
import 'package:superxd/toolbox/life/zhuli/zhuli_recharge_page.dart';
import 'package:superxd/toolbox/life/zhuli/zhuli_service.dart';
import 'package:superxd/toolbox/life/zhuli/zhuli_vault.dart';
import 'package:superxd/toolbox/toolbox_catalog.dart';
import 'package:superxd/toolbox/toolbox_runtime.dart';

import 'toolbox_test_support.dart';
import 'zhuli_test_support.dart';

// 住理生活第三轮：充值与买券（用支付宝付，人工决策见 lib/toolbox/life/zhuli/zhuli_service.dart 文件头）。订单与支付串都是合成的。

const _phone = '13800000001', _password = '123456';
const _createPath = '/webapi/v1/recharge/createorder';
const _checkPath = '/webapi/v1/recharge/get_order_by_out_trade_no';
const _buyPath = '/webapi/v1/cash_coupon/buy_cash_coupon';
const _couponCheckPath = '/webapi/v1/cash_coupon/list_staff_cash_coupon_app';

// 特意保留签名里的小写转义，付款前解析不能改写交给 SDK 的内容。
String _payString(String biz) => 'app_id=2021000000000000&method=alipay.trade.app.pay&biz_content=${Uri.encodeQueryComponent(biz)}&sign=SYNTHETIC%2b%3d';
String _alipay(String id, String amount) => _payString(jsonEncode({'out_trade_no': id, 'total_amount': amount}));

// 假住理：登录、账户、配置、额度、券商品、下单与到账查询；记下每次请求。paidAfter 是第几次查到账时才算到账（为空就一直没到账）。
class _FakePay {
  final requests = <Uri>[];
  ZhuliReadRetry? retryRead;
  final valid = <String>{};
  var counter = 0;
  Map<String, Object?> config = {'recharge_enable': 1, 'recharge_display_enable': 1, 'recharge_unenable_desc': '关闭充值', 'alipay_enable': 1, 'bath_enable': 0};
  int? paidAfter = 1;
  var checks = 0;
  String? orderContent;
  List<Map<String, Object?>>? couponRows;
  String? tradeStatus;
  Future<void>? waitLogin;
  Future<void>? waitOrder;
  Future<void>? waitGoods;
  Future<void>? waitCheck;
  var offline = false;
  String? blockOnce;
  var loseCreatedReply = false;
  Map<String, Object?>? orderError;
  Map<String, Object?>? historyOrder;
  var emptyShop = false;
  var samePriceCoupons = false;
  int? rechargeStatus;
  String? rechargeOrderId;
  String? returnedOrderId;
  String? returnedAmount;

  int count(String path) => requests.where((uri) => uri.path == path).length;
  Map<String, String> lastQuery(String path) => requests.lastWhere((uri) => uri.path == path).queryParameters;

  bool _paid() => paidAfter != null && ++checks >= paidAfter!;

  Map<String, Object?> _rechargeOrder(Map<String, String> query) {
    final id = rechargeOrderId ?? 'AL${count(_createPath)}_9';
    final cents = lifeCents(_rechargeRecord(query)['recharge_value'])!;
    return {'order_id': id, 'recharge_id': 'R1', 'order_content': orderContent ?? _alipay(id, lifeYuan(cents)), 'create_at': '2026-11-22 22:00:00', 'out_trade_no': null};
  }

  late final client = MockClient((request) async {
    requests.add(request.url);
    if (request.url.path == blockOnce) {
      blockOnce = null;
      return http.Response('<html>blocked</html>', 429);
    }
    if (retryRead?.path == request.url.path) await retryRead!.respond();
    final query = request.url.queryParameters;
    Map<String, Object?> ok(Object? data) => {'result': true, 'data': zhuliBase64(data is String ? data : jsonEncode(data))};
    Map<String, Object?> fail(String? code, [String? message]) => {'result': false, 'err_msg': code, 'msg': message, 'data': null};
    final Map<String, Object?> reply;
    if (request.url.host == 'pm.whxinna.com') {
      await waitLogin;
      final identity = 'ID${++counter}';
      valid.add(identity);
      reply = ok({
        'user_info': {'id': 'U1', 'identity_code': identity},
        'server_info': {'server_addr': 'https://zhuli999.whxinna.com', 'server_appid': 1, 'server_id': 2, 'session_secret': 'S$counter', 'projectname': '合成学院'},
      });
    } else if (!valid.contains(query['identitycode'])) {
      reply = fail('login_timeout');
    } else {
      if (request.url.path == _createPath || request.url.path == _buyPath) {
        await waitOrder;
        if (loseCreatedReply) throw http.ClientException('模拟建单回复丢失');
      }
      if (request.url.path == '/webapi/v1/cash_coupon/get_cash_coupon_app') await waitGoods;
      if (request.url.path == _checkPath) {
        await waitCheck;
        if (offline) throw http.ClientException('模拟断网');
      }
      reply = switch (request.url.path) {
        '/webapi/v1/staff/get_user_detail_by_id' => ok({'balance': checks > 0 && paidAfter != null && checks >= paidAfter! ? '37.4900' : '17.4900', 'frozen_balance': 0.0, 'cash_coupon_count': 1}),
        '/webapi/v1/app_setting/get_config' => ok(config),
        '/webapi/v1/consume/get_staff_last_record' => ok(null),
        '/webapi/v1/consume/list_record_by_staffid' => ok(<Object>[]),
        '/webapi/v1/recharge/list_order_app' => ok({'rows': [if (historyOrder != null) historyOrder]}),
        '/webapi/v1/recharge/list_recharge_quota' => ok([
          for (final value in [20.0, 50.0]) {'quota': value, 'gift_value': 0.0, 'id': '00000000-0000-0000-0000-000000000000', 'cash_coupon_money': 0.0, 'cash_coupon_count': 0, 'uselimit': null},
          {'quota': 100.0, 'gift_value': 0.0, 'id': 'G1', 'cash_coupon_money': 10.0, 'cash_coupon_count': 2, 'uselimit': 'bath'},
        ]),
        _createPath when orderError != null => orderError!,
        _createPath => ok(_rechargeOrder(query)),
        _checkPath when historyOrder != null => ok(historyOrder),
        _checkPath => ok({
          'out_trade_no': returnedOrderId ?? query['out_trade_no'],
          'recharge_value': returnedAmount ?? _rechargeRecord(lastQuery(_createPath))['recharge_value'],
          'status': rechargeStatus ?? (_paid() ? 0 : 7),
          'trade_status': tradeStatus,
          'create_at': '2026-11-22 22:00:00',
        }),
        '/webapi/v1/cash_coupon/get_cash_coupon_app' when emptyShop => ok(<Object>[]),
        '/webapi/v1/cash_coupon/get_cash_coupon_app' => ok([
          {'id': 'C1', 'name': '合成券', 'price': 100.0, 'money': 130.0, 'use_limit': 'bath', 'use_order': 0, 'total_count': 495, 'limit_count': 1, 'gained_count': 0, 'start_at': '2026-09-03 17:52:35', 'expire_at': '2028-09-30 23:59:59', 'validated_days': 0},
          if (samePriceCoupons)
            {'id': 'C2', 'name': '同价券', 'price': 100.0, 'money': 140.0, 'total_count': 3}
          else
            {'id': 'C2', 'name': '限购券', 'price': 50.0, 'money': 60.0, 'use_limit': 'bath', 'use_order': 1, 'total_count': 3, 'limit_count': 1, 'gained_count': 1, 'expire_at': '2099-12-31 23:59:59', 'validated_days': 30},
          {'id': 'C3', 'name': '售罄券', 'price': 10.0, 'money': 12.0, 'use_limit': '', 'use_order': 0, 'total_count': 0, 'limit_count': 0, 'gained_count': 0, 'expire_at': '', 'validated_days': 0},
        ]),
        _buyPath => ok({'order_id': '261122_9', 'order_content': orderContent ?? _alipay('261122_9', '100.00')}),
        _couponCheckPath when query.containsKey('id') => ok({
          'rows': couponRows ?? [if (_paid()) {'id': 'Q9', 'out_trade_no': '261122_9', 'trade_status': 'TRADE_SUCCESS', 'balance': 130.0}],
          'total_count': 0,
        }),
        _couponCheckPath => ok({'rows': <Object>[], 'total_count': 0}),
        _ => fail('not_found'),
      };
    }
    return http.Response(jsonEncode(reply), 200, headers: {'content-type': 'application/json; charset=utf-8'});
  });
}

// 假支付宝：记下交给它的支付串，回 status；为空时等测试手动回调。
class _FakePayer implements LifeAlipay {
  _FakePayer(this.status);
  String? status;
  final orders = <String>[];
  // 没给 status 时这一单的回调，测试里手动完成（模拟回到前台比结果码先到）。
  var pending = Completer<String>();

  @override
  Future<String> pay(String orderContent) {
    orders.add(orderContent);
    final status = this.status;
    if (status != null) return Future.value(status);
    pending = Completer<String>();
    return pending.future;
  }
}

class _FailingVault extends MemoryZhuliVault {
  var failDelete = true;

  @override
  Future<void> deleteAll() async {
    if (failDelete) throw StateError('模拟凭据删除失败');
    await super.deleteAll();
  }
}

ZhuliService _service(_FakePay fake, _FakePayer payer, {ZhuliVault? vault}) =>
    ZhuliService(vault: vault ?? MemoryZhuliVault(), devices: ZhuliDeviceStore.memory(), client: ZhuliClient(http: ZhuliHttp(client: fake.client)), payer: payer);

Future<void> _settle(WidgetTester tester, {int rounds = 20}) async {
  for (var index = 0; index < rounds; index++) {
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 20)));
    await tester.pump(const Duration(milliseconds: 100));
  }
}

Future<void> _waitText(WidgetTester tester, String text) async {
  for (var i = 0; i < 30; i++) {
    await _settle(tester, rounds: 1);
    if (find.text(text).evaluate().isNotEmpty) return;
  }
  fail('没等到「$text」');
}

void _expectLocked(WidgetTester tester) {
  final chips = tester.widgetList<CampusGlassChip>(find.byType(CampusGlassChip));
  expect(chips, isNotEmpty);
  expect(chips.map((chip) => chip.onSelected), everyElement(isNull));
  expect(find.textContaining('用支付宝付'), findsNothing);
}

void _expectUnknown(WidgetTester tester) {
  _expectLocked(tester);
  expect(find.text('再查一次'), findsOneWidget);
  expect(find.text('付款成功'), findsNothing);
  expect(find.text('已取消付款'), findsNothing);
  expect(find.textContaining('再付一次'), findsNothing);
}

Map<String, Object?> _rechargeRecord(Map<String, String> query) => jsonDecode(utf8.decode(base64.decode(query['base64_rechargerecord']!.replaceAll('-', '+').replaceAll('_', '/')))) as Map<String, Object?>;

void main() {
  group('数据与请求', () {
    test('额度、券商品与付款单按外部输入解；只认支付宝 APP 支付串；配置里关了充值写原因', () {
      final quotas = decodeZhuliQuotas([{'quota': 20.0, 'cash_coupon_count': 0, 'cash_coupon_money': 0.0}, {'quota': '0.01', 'cash_coupon_count': 2, 'cash_coupon_money': 10.0}]);
      expect([for (final quota in quotas) (quota.value, quota.giftCount, quota.giftMoney)], [(2000, 0, 0), (1, 2, 1000)]);
      final goods = decodeZhuliGoods([{'id': 'C', 'price': 100.0, 'money': 130.0, 'total_count': 0, 'limit_count': 1, 'gained_count': 1, 'use_order': 1}]).single;
      expect((goods.price, goods.money, goods.couponFirst, goods.unavailable), (10000, 13000, false, '限购 1 张，已买满'));
      final content = _alipay('O', '3.50');
      final order = decodeZhuliPayOrder({'order_id': 'O', 'order_content': content});
      expect((order.orderId, order.cents, order.orderContent), ('O', 350, content));
      expect(() => decodeZhuliPayOrder({'order_id': 'O', 'order_content': '{"appid":"wx","package":"Sign=WXPay"}'}), throwsA(isA<ZhuliException>().having((error) => error.failure, 'failure', ZhuliFailure.rejected)), reason: '微信付款串不接');
      expect(() => decodeZhuliPayOrder({'order_id': ' ', 'order_content': content}), throwsA(isA<ZhuliException>().having((error) => error.failure, 'failure', ZhuliFailure.invalidResponse)));
      final closed = decodeZhuliConfig({'recharge_enable': 0, 'recharge_unenable_desc': '关闭充值', 'recharge_display_enable': 1, 'alipay_enable': 1});
      expect((closed.rechargeClosed, closed.rechargeShown, closed.alipay), ('关闭充值', true, true));
      expect(decodeZhuliConfig({}).alipay, isFalse, reason: '没说开就当没开支付宝');
    });

    test('支付串不接受重复的关键字段、无效转义或会被四舍五入的金额', () {
      final valid = _alipay('A', '20.00');
      for (final content in [
        '$valid&method=alipay.trade.app.pay',
        'biz_content=invalid&$valid',
        _payString('{"out_trade_no":"B","out_trade_no":"A","total_amount":"20.00"}'),
        _payString('{"out_trade_no":"A","total_amount":"30.00","total_amount":"20.00"}'),
        _alipay('A', '20.001'),
        valid.replaceFirst('%7B', '%ZZ'),
      ]) {
        expect(() => decodeZhuliPayOrder({'order_id': 'A', 'order_content': content}), throwsA(isA<ZhuliException>()));
      }
    });

    test('充值档位、券售价、支付串与查单只接受精确分和尾零', () {
      Map<String, Object?> row(Object amount) => {'out_trade_no': 'A', 'recharge_value': amount, 'status': 0, 'create_at': '2026-11-22 22:00:00'};
      final readers = <int Function(Object)>[
        (amount) => decodeZhuliQuotas([{'quota': amount}]).single.value,
        (amount) => decodeZhuliGoods([{'id': 'C1', 'price': amount}]).single.price,
        (amount) => decodeZhuliRechargeOrders({'rows': [row(amount)]}).single.value,
        (amount) => decodeZhuliRechargeOrder(row(amount)).value,
        (amount) => decodeZhuliPayOrder({'order_id': 'A', 'order_content': _alipay('A', '$amount')}).cents,
      ];
      for (final read in readers) {
        for (final exact in ['20', '20.0', '20.00', '20.0000', 20.0]) {
          expect(read(exact), 2000);
        }
        expect(read('20.01000'), 2001);
        for (final invalid in ['19.999', 19.999, '20.0001']) {
          expect(() => read(invalid), throwsA(isA<ZhuliException>().having((error) => error.failure, 'failure', ZhuliFailure.invalidResponse)));
        }
      }
    });

    test('充值和买券只认明确终态，排队、等待支付、未知码和空券列表都要继续核对', () {
      ZhuliPayment recharge(int status) => decodeZhuliRechargeOrder({'out_trade_no': 'A', 'recharge_value': 20, 'status': status}).payment;
      expect(recharge(0), ZhuliPayment.confirmed);
      expect([recharge(12), recharge(100)], everyElement(ZhuliPayment.failed));
      expect([recharge(1), recharge(7), recharge(999)], everyElement(ZhuliPayment.unknown));

      ZhuliPayment coupon(List<String> states) => decodeZhuliCouponPayment({'rows': [for (final state in states) {'id': 'Q9', 'order_id': 'A', 'trade_status': state}]}, 'A');
      expect(coupon([]), ZhuliPayment.unknown);
      expect(coupon(['TRADE_CLOSED', 'WAIT_BUYER_PAY']), ZhuliPayment.unknown);
      expect(coupon(['TRADE_SUCCESS', 'TRADE_CLOSED']), ZhuliPayment.unknown);
      expect(coupon(['TRADE_CLOSED', 'TRADE_SUCCESS']), ZhuliPayment.unknown);
      expect(coupon(['TRADE_CLOSED']), ZhuliPayment.failed);
      expect(coupon(['TRADE_SUCCESS']), ZhuliPayment.confirmed);
    });

    test('买券须逐行核对付款订单，券实例编号相同也不能证明归属', () {
      const matched = {'id': 'Q9', 'out_trade_no': 'A', 'trade_status': 'TRADE_SUCCESS'};
      ZhuliPayment coupon(List<Map<String, String>> rows) => decodeZhuliCouponPayment({'rows': rows}, 'A');
      expect(coupon([matched]), ZhuliPayment.confirmed);
      expect(coupon([{...matched, 'order_id': 'A'}]), ZhuliPayment.confirmed);
      expect(decodeZhuliCouponPayment({'order_id': 'B', 'rows': [matched]}, 'A'), ZhuliPayment.unknown);
      for (final state in ['TRADE_SUCCESS', 'TRADE_CLOSED']) {
        for (final row in [
          {'id': 'A', 'trade_status': state},
          {'order_id': 'B', 'trade_status': state},
          {'out_trade_no': 'B', 'trade_status': state},
          {'out_trade_no': 'B', 'order_id': 'A', 'trade_status': state},
          {'out_trade_no': 'A', 'order_id': 'B', 'trade_status': state},
        ]) {
          expect(coupon([row]), ZhuliPayment.unknown);
          expect(coupon([matched, row]), ZhuliPayment.unknown);
        }
      }
    });

    test('充值交易成功与支付超时、已关闭同时出现，保留交易状态且不能认定终态', () {
      const base = {'out_trade_no': 'A', 'recharge_value': 20};
      expect(decodeZhuliRechargeOrder({...base, 'status': 0, 'trade_status': 'TRADE_CLOSED'}).payment, ZhuliPayment.unknown);
      expect(decodeZhuliRechargeOrder({...base, 'status': 7, 'trade_status': 'TRADE_SUCCESS'}).payment, ZhuliPayment.confirmed);
      for (final status in [12, 100]) {
        final order = decodeZhuliRechargeOrder({...base, 'status': status, 'trade_status': 'TRADE_SUCCESS'});
        expect(order.tradeStatus, 'TRADE_SUCCESS');
        expect(order.payment, ZhuliPayment.unknown);
      }
    });

    test('充值状态 12 和 100 只认精确的未付时间占位，其他 2011 日期和畸形时间仍待核', () {
      for (final status in [12, 100]) {
        for (final trade in ['', 'TRADE_CLOSED']) {
          for (final (time, result) in [
            ('2026-11-22 22:01:00', ZhuliPayment.unknown),
            ('2011-06-01 12:00:00', ZhuliPayment.unknown),
            ('2011-01-01 00:00:00Z', ZhuliPayment.unknown),
            ('2011-01-01 00:00:00', ZhuliPayment.failed),
            ('2011-01-01T00:00:00', ZhuliPayment.failed),
          ]) {
            final row = {
              'out_trade_no': 'A', 'recharge_value': '20.00', 'status': status, 'trade_status': trade,
              'create_at': '2026-11-22 22:00:00', 'pay_time': time,
            };
            expect(decodeZhuliRechargeOrder(row).payment, result);
            expect(decodeZhuliRechargeOrders({'rows': [row]}).single.payment, result);
          }
        }
      }
    });

    test('充值只接受明确的状态组合，未知的非空交易状态不得解锁', () {
      ZhuliPayment payment(int status, String trade) => decodeZhuliRechargeOrder({
        'out_trade_no': 'A', 'recharge_value': 20, 'status': status, 'trade_status': trade,
      }).payment;
      for (final status in [0, 1, 7, 12, 100]) {
        for (final trade in ['WAIT_BUYER_PAY', 'TRADE_NEW', ' ']) {
          expect(payment(status, trade), ZhuliPayment.unknown);
        }
        final closed = status == 12 || status == 100;
        expect(payment(status, 'TRADE_CLOSED'), closed ? ZhuliPayment.failed : ZhuliPayment.unknown);
        expect(payment(status, 'TRADE_SUCCESS'), closed ? ZhuliPayment.unknown : ZhuliPayment.confirmed);
      }
    });

    test('自定义充值只收 0.01–500 元、最多两位小数（住理只拒负数，客户端限住）', () {
      expect([for (final text in ['0.01', '20', '19.99', '500', ' 3.5 ']) zhuliRechargeCents(text)], [1, 2000, 1999, 50000, 350]);
      expect([for (final text in ['0', '0.001', '500.01', '1000', '-1', '1.2.3', '', 'abc']) zhuliRechargeCents(text)], everyElement(isNull));
    });

    test('充值下单：base64 的 rechargerecord 里写金额、只走支付宝、充给自己；买券不带金额', () async {
      final fake = _FakePay();
      final service = _service(fake, _FakePayer('9000'));
      await service.signIn(_phone, _password);
      final order = await service.run(_phone, (session) => service.client.recharge(session, 1));
      expect((order.orderId, order.orderContent), ('AL1_9', _alipay('AL1_9', '0.01')));
      final record = _rechargeRecord(fake.lastQuery(_createPath));
      expect(record, {'user_id': 'U1', 'recharge_value': 0.01, 'staff_id': '', 'isminiprogram': 'False', 'trade_type': 'APP', 'recharge_method': 'alipay', 'use_platform': 'Android'});
      await service.run(_phone, (session) => service.client.buyCoupon(session, 'C1'));
      final buy = fake.lastQuery(_buyPath);
      expect((buy['cash_coupon_id'], buy['pay_type'], buy['staff_id'], buy['user_id']), ('C1', 'alipay', '', 'U1'), reason: 'staff_id 空串是买给自己');
      expect(buy.keys.any((key) => key.contains('money') || key.contains('price') || key.contains('value')), isFalse);
    });
  });

  group('待核对回执与账号', () {
    for (final evicted in [false, true]) {
      test('${evicted ? '超过账号上限挤出' : '退出'}时只清该账号的充值和买券回执', () async {
        final service = _service(_FakePay(), _FakePayer('9000'));
        addTearDown(service.close);
        await service.signIn(_phone, _password);
        final recharge = service.rememberPayment(_phone, null, ZhuliReceipt('R1', 2000));
        final coupon = service.rememberPayment(_phone, 'C1', ZhuliReceipt('Q1', 10000));
        const other = '13800000002';
        await service.signIn(other, _password);
        final kept = service.rememberPayment(other, 'C1', ZhuliReceipt('Q2', 10000));
        expect(service.pendingPayment(_phone, null), same(recharge));
        expect(service.pendingPayment(_phone, 'C1'), same(coupon));
        if (evicted) {
          for (var index = 3; index <= zhuliAccountLimit + 1; index++) {
            await service.signIn('138${index.toString().padLeft(8, '0')}', _password);
          }
        } else {
          await service.signOut(_phone);
        }
        expect((await service.state()).accounts.map((entry) => entry.phone), isNot(contains(_phone)));
        expect(service.pendingPayment(_phone, null), isNull);
        expect(service.pendingPayment(_phone, 'C1'), isNull);
        expect(service.pendingPayment(other, 'C1'), same(kept));
        await service.signIn(_phone, _password);
        final next = service.rememberPayment(_phone, 'C2', ZhuliReceipt('Q1', 10000));
        expect(service.ownsPaymentOrder(_phone, next), isTrue, reason: '账号移除后清理旧订单号归属');
      });
    }

    test('同一服务清数据时凭据删除失败保留待核对回执，删除成功才清除', () async {
      final vault = _FailingVault();
      final service = _service(_FakePay(), _FakePayer('9000'), vault: vault);
      addTearDown(service.close);
      await service.signIn(_phone, _password);
      final recharge = service.rememberPayment(_phone, null, ZhuliReceipt('R1', 2000));
      final coupon = service.rememberPayment(_phone, 'C1', ZhuliReceipt('Q1', 10000));
      await expectLater(service.clearData(), throwsStateError);
      expect((await service.state()).current?.phone, _phone);
      expect(service.pendingPayment(_phone, null), same(recharge));
      expect(service.pendingPayment(_phone, 'C1'), same(coupon));
      expect(service.ownsPaymentOrder(_phone, coupon), isTrue);
      vault.failDelete = false;
      await service.clearData();
      expect((await service.state()).accounts, isEmpty);
      expect(service.pendingPayment(_phone, null), isNull);
      expect(service.pendingPayment(_phone, 'C1'), isNull);
      await service.signIn(_phone, _password);
      final next = service.rememberPayment(_phone, 'C2', ZhuliReceipt('Q1', 10000));
      expect(service.ownsPaymentOrder(_phone, next), isTrue);
    });

    test('充值核对结束后同账号切回仍拒绝同号买券，其他账号互不影响', () async {
      final fake = _FakePay();
      final service = _service(fake, _FakePayer('9000'));
      addTearDown(service.close);
      await service.signIn(_phone, _password);
      final first = service.rememberPayment(_phone, null, ZhuliReceipt('261122_9', 10000));
      expect(service.ownsPaymentOrder(_phone, first), isTrue);
      expect(service.bindPaymentOrder(_phone, null, first, '261122_9'), isTrue);
      expect(service.ownsPaymentOrder(_phone, first), isTrue);
      service.finishPayment(_phone, null, first);
      expect(service.pendingPayment(_phone, null), isNull);
      expect(service.ownsPaymentOrder(_phone, first), isTrue);
      expect(service.ownsPaymentOrder(_phone, ZhuliReceipt('261122_9', 10000)), isFalse);
      const other = '13800000002';
      await service.signIn(other, _password);
      final valid = service.createPayment(other, 'C1', 10000)!;
      expect((await valid.order).orderId, '261122_9');
      expect(service.ownsPaymentOrder(other, valid.receipt), isTrue);
      await service.switchTo(_phone);
      final conflict = service.createPayment(_phone, 'C1', 10000)!;
      await expectLater(conflict.order, throwsA(isA<ZhuliException>().having((error) => error.failure, 'failure', ZhuliFailure.invalidResponse)));
      expect(conflict.receipt.orderId, isNull);
      expect(service.pendingPayment(_phone, 'C1'), same(conflict.receipt));
      final restored = service.rememberPayment(_phone, 'C2', ZhuliReceipt('261122_9', 10000));
      expect(service.ownsPaymentOrder(_phone, restored), isFalse);
      service.finishPayment(_phone, 'C2', restored);
      expect(service.pendingPayment(_phone, 'C2'), same(restored));
      expect(fake.count(_buyPath), 2);
    });

    test('同账号不同券商品复用待核订单号时只允许首笔交付 SDK', () async {
      final fake = _FakePay();
      final payer = _FakePayer('9000');
      final service = _service(fake, payer);
      addTearDown(service.close);
      await service.signIn(_phone, _password);

      final first = service.createPayment(_phone, 'C1', 10000)!;
      final firstOrder = await first.order;
      await payer.pay(firstOrder.orderContent);
      expect(first.receipt.orderId, '261122_9');

      // 合成上游把 C1 的待核订单号错误复用给另一种券。第二笔保留无号回执，
      // 由页面引导核对已有订单，不能再把同一笔支付串交给支付宝。
      final second = service.createPayment(_phone, 'C2', 10000)!;
      await expectLater(second.order, throwsA(isA<ZhuliException>()));
      expect(service.pendingPayment(_phone, 'C1'), same(first.receipt));
      expect(service.pendingPayment(_phone, 'C1')!.orderId, '261122_9');
      expect(service.pendingPayment(_phone, 'C2'), same(second.receipt));
      expect(second.receipt.orderId, isNull);
      expect(payer.orders, [_alipay('261122_9', '100.00')]);
      expect(fake.count(_buyPath), 2);
    });
  });

  group('页面与结账', () {
    late _FakePay fake;

    Future<ZhuliService> signIn(WidgetTester tester, _FakePayer payer) async {
      final service = _service(fake, payer);
      await tester.runAsync(() => service.signIn(_phone, _password));
      return service;
    }

    Future<void> openRecharge(WidgetTester tester, ZhuliService service) async {
      await tester.pumpWidget(MaterialApp(theme: campusTheme(), home: ZhuliRechargePage(service: service, phone: _phone)));
      await _waitText(tester, '充多少');
    }

    Future<void> buyHundredYuanCoupon(WidgetTester tester, String goodsId) async {
      final purchase = find.descendant(of: find.byKey(ValueKey(goodsId)), matching: find.text('购买'));
      await tester.ensureVisible(purchase);
      await tester.tap(purchase);
      await _settle(tester);
      await tester.tap(find.text('用支付宝付 ¥100.00'));
    }

    setUp(() => fake = _FakePay());

    for (final shop in [false, true]) {
      testWidgets('${shop ? '买券' : '充值'}首读失败后重试只显示加载态，不触发付款', (tester) async {
        final payer = _FakePayer('9000');
        final service = await signIn(tester, payer);
        final read = ZhuliReadRetry(shop ? '/webapi/v1/cash_coupon/get_cash_coupon_app' : '/webapi/v1/recharge/list_recharge_quota');
        fake.retryRead = read;
        await tester.pumpWidget(MaterialApp(
          theme: campusTheme(),
          home: shop ? ZhuliShopPage(service: service, phone: _phone) : ZhuliRechargePage(service: service, phone: _phone),
        ));
        await _waitText(tester, '重试');
        await read.retry(tester);
        await _waitText(tester, shop ? '购买' : '用支付宝付 ¥20.00');
        expect(fake.count(read.path), 2);
        expect(fake.count(_createPath), 0);
        expect(fake.count(_buyPath), 0);
        expect(payer.orders, isEmpty);
        await tester.pumpWidget(const SizedBox());
      });
    }

    testWidgets('充值建单遭限流后只响应手动重试，查单遇限流仍锁定原金额并只查原单', (tester) async {
      final payer = _FakePayer('9000');
      final service = await signIn(tester, payer);
      await openRecharge(tester, service);
      fake.blockOnce = _createPath;
      await tester.tap(find.text('用支付宝付 ¥20.00'));
      await _settle(tester);
      expect(find.textContaining('HTTP 429'), findsOneWidget);
      expect(fake.count(_createPath), 1);
      expect(payer.orders, isEmpty);
      fake.blockOnce = _checkPath;
      await tester.tap(find.text('用支付宝付 ¥20.00'));
      await _waitText(tester, '再查一次');
      _expectUnknown(tester);
      expect(service.pendingPayment(_phone, null)?.orderId, 'AL2_9');
      expect(fake.count(_checkPath), 1);
      await tester.tap(find.text('再查一次'));
      await _waitText(tester, '付款成功');
      expect(fake.count(_checkPath), 2);
      expect(fake.lastQuery(_checkPath)['out_trade_no'], 'AL2_9');
      expect(fake.count(_createPath), 2);
      expect(payer.orders, [_alipay('AL2_9', '20.00')]);
      await tester.pumpWidget(const SizedBox());
    });

    testWidgets('充值关闭与付款时间冲突或金额不是整分时只查原单，尾零金额到账才解锁', (tester) async {
      final payer = _FakePayer('6001');
      final service = await signIn(tester, payer);
      await openRecharge(tester, service);
      const order = {'out_trade_no': 'AL1_9', 'recharge_value': '20.00', 'trade_status': '', 'pay_time': '2026-11-22 22:01:00'};
      fake.historyOrder = {...order, 'status': 12};
      await tester.tap(find.text('用支付宝付 ¥20.00'));
      await _waitText(tester, '再查一次');
      _expectUnknown(tester);
      final receipt = service.pendingPayment(_phone, null)!;
      expect(receipt.orderId, 'AL1_9');
      for (final row in [
        {...order, 'status': 100},
        {...order, 'status': 0, 'recharge_value': '19.999'},
      ]) {
        fake.historyOrder = row;
        await tester.tap(find.text('再查一次'));
        await _waitText(tester, '再查一次');
        _expectUnknown(tester);
        expect(service.pendingPayment(_phone, null), same(receipt));
      }
      fake.historyOrder = {...order, 'status': 0, 'recharge_value': '20.0000'};
      await tester.tap(find.text('再查一次'));
      await _waitText(tester, '付款成功');
      expect(service.pendingPayment(_phone, null), isNull);
      expect(fake.count(_createPath), 1);
      expect(fake.count(_checkPath), 4);
      expect(payer.orders, [_alipay('AL1_9', '20.00')]);
      await tester.pumpWidget(const SizedBox());
    });

    for (final replay in [false, true]) {
      testWidgets(replay ? '重登成功后重放建单超时，保留无号回执' : '明确拒绝建单后重登超时，未重放就不锁单', (tester) async {
        final payer = _FakePayer('9000');
        final service = await signIn(tester, payer);
        await openRecharge(tester, service);
        fake.valid.clear(); // 首次建单明确返回 result=false 和 login_timeout。
        final response = Completer<void>();
        if (replay) {
          fake.waitOrder = response.future;
        } else {
          fake.waitLogin = response.future;
        }
        await tester.tap(find.text('用支付宝付 ¥20.00'));
        await _waitText(tester, '下单中');
        final receipt = service.pendingPayment(_phone, null)!;
        expect(service.createPayment(_phone, null, 2000), isNull);
        expect(fake.count('/webapi/users/login'), 2);
        expect(fake.count(_createPath), replay ? 2 : 1);
        await tester.pump(const Duration(seconds: 16));
        await _waitText(tester, replay ? '下单结果未确认，请先核对已有订单' : '住理生活没有回应，稍后再试');
        response.complete();
        await _settle(tester, rounds: 3);
        if (replay) {
          expect(service.pendingPayment(_phone, null), same(receipt));
          expect(receipt.orderId, isNull);
          expect(service.createPayment(_phone, null, 2000), isNull);
          _expectLocked(tester);
        } else {
          expect(service.pendingPayment(_phone, null), isNull);
          expect(find.text('用支付宝付 ¥20.00'), findsOneWidget);
          expect(find.text('看订单'), findsNothing);
        }
        expect(fake.count(_createPath), replay ? 2 : 1);
        expect(fake.count(_checkPath), 0);
        expect(payer.orders, isEmpty);
        await tester.pumpWidget(const SizedBox());
      });
    }

    for (final (status, trade, cents, label) in [
      (7, 'TRADE_SUCCESS', 2000, '已到账'),
      (0, 'TRADE_CLOSED', 2000, '待核对'),
      (12, 'TRADE_NEW', 2000, '待核对'),
      (100, 'TRADE_SUCCESS', 2000, '待核对'),
      (7, '', 2000, '待核对'),
      (0, 'TRADE_SUCCESS', 1999, '待核对'),
    ]) {
      testWidgets('充值订单列表和详情按状态 $status、交易 $trade 和回执 $cents 分显示$label', (tester) async {
        final service = await signIn(tester, _FakePayer('9000'));
        service.rememberPayment(_phone, null, ZhuliReceipt('R1', cents));
        fake.historyOrder = {
          'out_trade_no': 'R1', 'recharge_value': '20.00', 'status': status, 'trade_status': trade,
          'create_at': '2026-11-22 22:00:00', 'pay_time': '2026-11-22 22:01:00', 'balance': '37.49',
        };
        await tester.pumpWidget(MaterialApp(theme: campusTheme(), home: ZhuliOrdersPage(service: service, phone: _phone)));
        await _waitText(tester, '没有消费订单');
        await tester.tap(find.text('充值'));
        await _waitText(tester, label);
        expect(find.text('等待支付'), findsNothing);
        await tester.tap(find.byKey(const ValueKey('R1')));
        await _settle(tester);
        final rows = tester.widget<CampusFieldTable>(find.byType(CampusFieldTable)).rows;
        expect(rows, contains(('状态', label)));
        for (final field in ['到账', '到账后余额']) {
          expect(rows.any((row) => row.$1 == field), label == '已到账');
        }
        expect(fake.count(_checkPath), 1);
        expect(fake.count(_createPath), 0);
        await tester.pumpWidget(const SizedBox());
      });
    }

    testWidgets('住理明确拒绝才重新开放充值，建单回复丢失后重进只能看已有订单', (tester) async {
      final payer = _FakePayer('9000');
      final service = await signIn(tester, payer);
      fake.orderError = {'result': false, 'msg': '充值已停用'};
      await openRecharge(tester, service);
      await tester.tap(find.text('用支付宝付 ¥20.00'));
      await _waitText(tester, '充值已停用');
      expect(service.pendingPayment(_phone, null), isNull);
      fake.orderError = null;
      fake.loseCreatedReply = true;
      await tester.tap(find.text('用支付宝付 ¥20.00'));
      await _waitText(tester, '下单结果未确认，请先核对已有订单');
      _expectLocked(tester);
      expect(find.text('看订单'), findsOneWidget);
      await tester.pumpWidget(const SizedBox());
      fake.loseCreatedReply = false;
      await openRecharge(tester, service);
      _expectLocked(tester);
      expect(find.text('看订单'), findsOneWidget);
      expect(service.pendingPayment(_phone, null)!.orderId, isNull);
      expect(fake.count(_createPath), 2);
      expect(fake.count(_checkPath), 0);
      expect(payer.orders, isEmpty);
      await tester.pumpWidget(const SizedBox());
    });

    testWidgets('建单回复缺 result 即使带登录超时码也不能重放', (tester) async {
      final payer = _FakePayer('9000');
      final service = await signIn(tester, payer);
      fake.orderError = {'err_msg': 'login_timeout'};
      await openRecharge(tester, service);
      await tester.tap(find.text('用支付宝付 ¥20.00'));
      await _waitText(tester, '下单结果未确认，请先核对已有订单');
      _expectLocked(tester);
      expect(fake.count(_createPath), 1);
      expect(payer.orders, isEmpty);
      await tester.pumpWidget(const SizedBox());
    });

    testWidgets('充值建单超时后不自动重试，迟到的成功回复也不能拉起支付宝', (tester) async {
      final payer = _FakePayer('9000');
      final service = await signIn(tester, payer);
      final response = Completer<void>();
      fake.waitOrder = response.future;
      await openRecharge(tester, service);
      await tester.tap(find.text('用支付宝付 ¥20.00'));
      await _waitText(tester, '下单中');
      expect(fake.count(_createPath), 1);
      expect(service.createPayment(_phone, null, 2000), isNull);
      await tester.pumpWidget(const SizedBox());
      await openRecharge(tester, service);
      expect(find.text('下单中'), findsOneWidget);
      await tester.pump(const Duration(seconds: 16));
      await _waitText(tester, '下单结果未确认，请先核对已有订单');
      response.complete();
      await _settle(tester, rounds: 3);
      _expectLocked(tester);
      expect(find.text('看订单'), findsOneWidget);
      expect(fake.count(_createPath), 1);
      expect(fake.count(_checkPath), 0);
      expect(payer.orders, isEmpty);
      await tester.pumpWidget(const SizedBox());
    });

    for (final (reason, content) in [
      ('支付单号不符', _alipay('OTHER', '20.00')),
      ('金额多一分', _alipay('AL1_9', '20.01')),
      ('缺订单号', _payString('{"total_amount":"20.00"}')),
      ('缺金额', _payString('{"out_trade_no":"AL1_9"}')),
      ('支付方法不符', _alipay('AL1_9', '20.00').replaceFirst('method=', 'method=other.')),
      ('缺支付方法', _alipay('AL1_9', '20.00').replaceFirst('method=', 'note=')),
      ('缺业务内容', 'method=alipay.trade.app.pay&sign=SYNTHETIC'),
      ('业务内容解析失败', _payString('{')),
    ]) {
      testWidgets('充值支付串$reason，不调用支付宝也不重新建单', (tester) async {
        final payer = _FakePayer('9000');
        final service = await signIn(tester, payer);
        fake.orderContent = content;
        await openRecharge(tester, service);
        await tester.tap(find.text('用支付宝付 ¥20.00'));
        await _waitText(tester, '下单结果未确认，请先核对已有订单');
        expect(payer.orders, isEmpty);
        expect(fake.count(_createPath), 1);
        expect(fake.count(_checkPath), 0);
        expect(find.textContaining('用支付宝付'), findsNothing);
        await tester.pumpWidget(const SizedBox());
      });
    }

    testWidgets('买券支付串按售价核对，误收面额时不调用支付宝', (tester) async {
      final payer = _FakePayer('9000');
      final service = await signIn(tester, payer);
      fake.orderContent = _alipay('261122_9', '130.00');
      await tester.pumpWidget(MaterialApp(theme: campusTheme(), home: ZhuliShopPage(service: service, phone: _phone)));
      await _waitText(tester, '购买');
      await tester.tap(find.text('购买'));
      await _settle(tester);
      await tester.tap(find.text('用支付宝付 ¥100.00'));
      await _waitText(tester, '下单结果未确认，请先核对已有订单');
      expect(payer.orders, isEmpty);
      expect(fake.count(_buyPath), 1);
      expect(fake.count(_couponCheckPath), 0);
      await tester.pumpWidget(const SizedBox());
    });

    testWidgets('充值成功信号与支付超时或关闭冲突，原回执保持到查到一致的终态', (tester) async {
      final payer = _FakePayer('6001');
      final service = await signIn(tester, payer);
      fake.tradeStatus = 'TRADE_SUCCESS';
      fake.rechargeStatus = 12;
      await openRecharge(tester, service);
      await tester.tap(find.text('用支付宝付 ¥20.00'));
      await _waitText(tester, '再查一次');
      _expectUnknown(tester);
      final receipt = service.pendingPayment(_phone, null)!;
      fake.rechargeStatus = 100;
      await tester.tap(find.text('再查一次'));
      await _waitText(tester, '再查一次');
      _expectUnknown(tester);
      expect(service.pendingPayment(_phone, null), same(receipt));
      fake.rechargeStatus = 0;
      await tester.tap(find.text('再查一次'));
      await _waitText(tester, '付款成功');
      expect(service.pendingPayment(_phone, null), isNull);
      expect(fake.count(_checkPath), 3);
      expect(fake.count(_createPath), 1);
      expect(payer.orders, [_alipay('AL1_9', '20.00')]);
      await tester.pumpWidget(const SizedBox());
    });

    testWidgets('充值：点额度或输其他金额，用支付宝付；付完去住理查到账、刷新余额；付款区跟着内容滚动、不是提示条锚点', (tester) async {
      final payer = _FakePayer('9000');
      final service = await signIn(tester, payer);
      fake.paidAfter = 2;
      await tester.pumpWidget(MaterialApp(theme: campusTheme(), home: ZhuliRechargePage(service: service, phone: _phone)));
      await _settle(tester);
      expect(find.byType(CampusToastAnchor), findsNothing);
      expect(find.text('¥17.49'), findsOneWidget);
      expect(find.text('¥20'), findsOneWidget);
      expect(find.text('用支付宝付 ¥20.00'), findsOneWidget, reason: '默认选第一档');
      await tester.tap(find.text('¥100'));
      await _settle(tester);
      expect(find.text('送 2 张 ¥10.00 的券'), findsOneWidget);
      await tester.tap(find.text('其他金额'));
      await _settle(tester);
      await tester.enterText(find.byType(TextField), '600');
      await tester.pump();
      expect(find.text('0.01 到 500.00 元，最多两位小数'), findsOneWidget);
      await tester.enterText(find.byType(TextField), '0.01');
      await tester.pump();
      await tester.tap(find.text('用支付宝付 ¥0.01'));
      await _settle(tester, rounds: 40);
      expect(payer.orders, [_alipay('AL1_9', '0.01')]);
      expect(_rechargeRecord(fake.lastQuery(_createPath))['recharge_value'], 0.01);
      expect(find.text('付款成功'), findsOneWidget);
      expect(fake.count(_checkPath), 2, reason: '第二次查到才到账');
      expect(find.text('¥37.49'), findsOneWidget, reason: '到账后刷新余额');
      await tester.pumpWidget(const SizedBox());
    });

    testWidgets('切档后同帧的旧按钮不能下单，查单金额不符时也不能解锁', (tester) async {
      final payer = _FakePayer('9000');
      final service = await signIn(tester, payer);
      await openRecharge(tester, service);
      final pay = tester.widget<FilledButton>(find.ancestor(of: find.text('用支付宝付 ¥20.00'), matching: find.byType(FilledButton))).onPressed!;
      await tester.tap(find.text('¥50'));
      pay();
      await tester.pump();
      expect(fake.count(_createPath), 0);
      fake.returnedAmount = '20.00';
      fake.rechargeStatus = 100;
      await tester.tap(find.text('用支付宝付 ¥50.00'));
      await _waitText(tester, '再查一次');
      _expectUnknown(tester);
      fake.returnedAmount = null;
      fake.rechargeStatus = 0;
      await tester.tap(find.text('再查一次'));
      await _waitText(tester, '付款成功');
      expect(fake.count(_createPath), 1);
      expect(fake.count(_checkPath), 2);
      expect(payer.orders, [_alipay('AL1_9', '50.00')]);
      await tester.pumpWidget(const SizedBox());
    });

    testWidgets('查满十次仍在等待支付，只能核对原单，重查到账不再拉起支付宝', (tester) async {
      final payer = _FakePayer('9000');
      final service = await signIn(tester, payer);
      await openRecharge(tester, service);
      fake.paidAfter = null;
      await tester.tap(find.text('用支付宝付 ¥20.00'));
      await _settle(tester, rounds: 120);
      expect(fake.count(_checkPath), 10, reason: '1 秒一次、最多 10 次');
      _expectUnknown(tester);
      expect(find.text('付款结果还在确认，稍后在订单的「充值」里看'), findsOneWidget);
      fake.paidAfter = fake.checks + 1;
      await tester.tap(find.text('再查一次'));
      await _waitText(tester, '付款成功');
      expect(fake.count(_checkPath), 11);
      expect(fake.lastQuery(_checkPath)['out_trade_no'], 'AL1_9');
      expect(fake.count(_createPath), 1);
      expect(payer.orders, [_alipay('AL1_9', '20.00')]);
      await tester.pumpWidget(const SizedBox());
    });

    testWidgets('自定义金额从下单起锁定，前台核对遇迟到的失败码和请求超时，重进仍只查原单', (tester) async {
      final payer = _FakePayer(null);
      final service = await signIn(tester, payer);
      final order = Completer<void>(), check = Completer<void>();
      fake.waitOrder = order.future;
      fake.waitCheck = check.future;
      await openRecharge(tester, service);
      await tester.tap(find.text('其他金额'));
      await tester.pump();
      await tester.enterText(find.byType(TextField), '3.50');
      await tester.pump();
      final changeQuota = tester.widget<CampusGlassChip>(find.byKey(const ValueKey(5000))).onSelected!;
      final pay = tester.widget<FilledButton>(find.ancestor(of: find.text('用支付宝付 ¥3.50'), matching: find.byType(FilledButton))).onPressed!;

      void expectCustomLocked() {
        _expectLocked(tester);
        final input = tester.widget<TextField>(find.byType(TextField));
        expect(input.enabled, isFalse);
        expect(input.controller!.text, '3.50');
      }

      // 同一帧的旧回调仍可被触发，不能再下单或重建结账组件。
      pay();
      pay();
      changeQuota(true);
      await _waitText(tester, '下单中');
      expectCustomLocked();
      expect(fake.count(_createPath), 1);
      expect(payer.orders, isEmpty);
      order.complete();
      await _waitText(tester, '我已付款，查结果');
      expectCustomLocked();
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await _waitText(tester, '确认中');
      expect(fake.count(_checkPath), 1);
      payer.pending.complete('4000');
      changeQuota(true);
      await tester.pump();
      expectCustomLocked();
      await tester.pump(const Duration(seconds: 16));
      await _waitText(tester, '再查一次');
      fake.waitCheck = null;
      check.complete();
      await _settle(tester, rounds: 3);
      _expectUnknown(tester);
      expectCustomLocked();
      expect(fake.count(_checkPath), 1);

      await tester.pumpWidget(const SizedBox());
      await openRecharge(tester, service);
      _expectUnknown(tester);
      expectCustomLocked();
      await tester.tap(find.text('再查一次'));
      await _waitText(tester, '付款成功');
      expect(fake.count(_checkPath), 2);
      expect(fake.lastQuery(_checkPath)['out_trade_no'], 'AL1_9');
      expect(fake.count(_createPath), 1);
      expect(payer.orders, [_alipay('AL1_9', '3.50')]);
      await tester.pumpWidget(const SizedBox());
    });

    for (final (status, closed, message) in [('6001', 100, '已关闭'), ('4000', 12, '支付超时')]) {
      testWidgets('回到前台正在查单时支付宝报 $status，住理仍在等待支付，结束轮询但不放开付款', (tester) async {
        final payer = _FakePayer(null);
        final service = await signIn(tester, payer);
        final check = Completer<void>();
        fake.waitCheck = check.future;
        fake.paidAfter = null;
        await openRecharge(tester, service);
        await tester.tap(find.text('用支付宝付 ¥20.00'));
        await _waitText(tester, '我已付款，查结果');
        tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
        tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
        await _waitText(tester, '确认中');
        expect(fake.count(_checkPath), 1);
        payer.pending.complete(status);
        await tester.pump();
        check.complete();
        await _waitText(tester, '再查一次');
        await tester.pump(const Duration(seconds: 2));
        _expectUnknown(tester);
        expect(fake.count(_checkPath), 1);
        expect(payer.orders, [_alipay('AL1_9', '20.00')]);
        await tester.pumpWidget(const SizedBox());
      });

      testWidgets('支付宝回 $status，断网、仍待支付或订单号不符都不能再付，原单「$message」才解锁', (tester) async {
        final payer = _FakePayer(status);
        final service = await signIn(tester, payer);
        fake.offline = true;
        await openRecharge(tester, service);
        await tester.tap(find.text('用支付宝付 ¥20.00'));
        await _waitText(tester, '再查一次');
        _expectUnknown(tester);
        expect(fake.count(_checkPath), 1);

        fake.offline = false;
        fake.rechargeStatus = 7;
        await tester.tap(find.text('再查一次'));
        await _waitText(tester, '再查一次');
        _expectUnknown(tester);
        fake.rechargeStatus = closed;
        fake.returnedOrderId = 'OTHER';
        await tester.tap(find.text('再查一次'));
        await _waitText(tester, '再查一次');
        _expectUnknown(tester);
        expect(fake.count(_checkPath), 3);
        expect(payer.orders, [_alipay('AL1_9', '20.00')]);

        fake.returnedOrderId = null;
        await tester.tap(find.text('再查一次'));
        await _waitText(tester, message);
        expect(fake.lastQuery(_checkPath)['out_trade_no'], 'AL1_9');
        expect(find.text('用支付宝付 ¥20.00'), findsOneWidget);
        await tester.tap(find.text('¥50'));
        await tester.pump();
        fake.rechargeStatus = 0;
        await tester.tap(find.text('用支付宝付 ¥50.00'));
        await _waitText(tester, '付款成功');
        expect(fake.lastQuery(_checkPath)['out_trade_no'], 'AL2_9', reason: '支付宝的失败提示不能盖过住理的到账结果');
        expect(fake.count(_createPath), 2);
        expect(payer.orders, [_alipay('AL1_9', '20.00'), _alipay('AL2_9', '50.00')]);
        await tester.pumpWidget(const SizedBox());
      });
    }

    testWidgets('回到前台先查到已关闭，旧单迟到的取消回调不能缩短新单的核对', (tester) async {
      final payer = _FakePayer(null);
      final service = await signIn(tester, payer);
      await openRecharge(tester, service);
      await tester.tap(find.text('用支付宝付 ¥20.00'));
      await _waitText(tester, '我已付款，查结果');
      final first = payer.pending;
      fake.rechargeStatus = 100;
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await _waitText(tester, '已关闭');
      fake.rechargeStatus = null;
      fake.paidAfter = 2;
      await tester.tap(find.text('用支付宝付 ¥20.00'));
      await _waitText(tester, '我已付款，查结果');
      first.complete('6001');
      await tester.pump();
      expect(find.text('我已付款，查结果'), findsOneWidget);
      await tester.tap(find.text('我已付款，查结果'));
      await _waitText(tester, '付款成功');
      expect(fake.count(_checkPath), 3);
      expect(fake.lastQuery(_checkPath)['out_trade_no'], 'AL2_9');
      expect(payer.orders, [_alipay('AL1_9', '20.00'), _alipay('AL2_9', '20.00')]);
      await tester.pumpWidget(const SizedBox());
    });

    testWidgets('支付宝 SDK 一直不回调（iOS 场景模式）：回到前台或点「我已付款」就去住理查', (tester) async {
      final payer = _FakePayer(null);
      final service = await signIn(tester, payer);
      await tester.pumpWidget(MaterialApp(theme: campusTheme(), home: ZhuliRechargePage(service: service, phone: _phone)));
      await _settle(tester);
      await tester.tap(find.text('用支付宝付 ¥20.00'));
      await _settle(tester);
      expect(find.text('在支付宝里付款，付完回到这里'), findsOneWidget);
      expect(fake.count(_checkPath), 0);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await _settle(tester);
      expect(find.text('付款成功'), findsOneWidget);
      await tester.pumpWidget(const SizedBox());
    });

    testWidgets('买券关闭弹层回读时保留商品和滚动位置，禁止按旧价再次购买', (tester) async {
      final payer = _FakePayer('9000');
      final service = await signIn(tester, payer);
      await tester.binding.setSurfaceSize(const Size(360, 480));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      await tester.pumpWidget(MaterialApp(theme: campusTheme(), home: ZhuliShopPage(service: service, phone: _phone)));
      await _waitText(tester, '购买');
      final buy = find.text('购买');
      final scroll = Scrollable.of(tester.element(buy));
      scroll.position.jumpTo(40);
      await tester.pumpAndSettle();
      expect(scroll.position.pixels, 40);
      await tester.tap(buy);
      await _waitText(tester, '用支付宝付 ¥100.00');
      await tester.pumpAndSettle();
      final hold = Completer<void>();
      fake.waitGoods = hold.future;
      await tester.binding.handlePopRoute();
      await _settle(tester, rounds: 8);
      expect(fake.count('/webapi/v1/cash_coupon/get_cash_coupon_app'), 2);
      expect(find.text('合成券'), findsOneWidget);
      expect(scroll.position.pixels, 40);
      expect(buy.hitTestable(), findsNothing);
      expect(tester.getSemantics(buy), isSemantics(hasTapAction: false));
      await tester.tapAt(tester.getCenter(buy));
      await tester.pump();
      expect(find.text('用支付宝付 ¥100.00'), findsNothing);
      hold.complete();
      await _settle(tester);
      expect(Scrollable.of(tester.element(buy)), same(scroll));
      expect(scroll.position.pixels, 40);
      expect(buy.hitTestable(), findsOneWidget);
      expect(fake.count(_buyPath), 0);
      expect(payer.orders, isEmpty);
    });

    testWidgets('买券：只写售价、面额、先用谁与限购，限购买满与售罄不给买；弹层里同样三项、没有使用规则，付款区固定在弹层底部、是提示条锚点，付款后按订单号查券到账', (tester) async {
      final payer = _FakePayer('9000');
      final service = await signIn(tester, payer);
      await tester.pumpWidget(MaterialApp(theme: campusTheme(), home: ZhuliShopPage(service: service, phone: _phone)));
      await _settle(tester);
      expect(find.text('¥100.00'), findsOneWidget);
      expect(find.byWidgetPredicate((widget) => widget is DotSeparatedText && widget.text == '面额 ¥130.00 · 优先用券 · 限购 1 张'), findsOneWidget);
      expect(find.byWidgetPredicate((widget) => widget is DotSeparatedText && widget.text == '面额 ¥60.00 · 优先用余额 · 限购 1 张'), findsOneWidget);
      expect(find.byWidgetPredicate((widget) => widget is DotSeparatedText && widget.text == '面额 ¥12.00 · 优先用券'), findsOneWidget, reason: '不限购不写');
      expect(tester.widget<FilledButton>(find.ancestor(of: find.text('限购 1 张，已买满'), matching: find.byWidgetPredicate((widget) => widget is FilledButton))).onPressed, isNull);
      expect(tester.widget<FilledButton>(find.ancestor(of: find.text('已售罄'), matching: find.byWidgetPredicate((widget) => widget is FilledButton))).onPressed, isNull);
      expect(find.byType(CampusToastAnchor), findsNothing);
      await tester.tap(find.text('购买'));
      await _settle(tester);
      expect(find.text('使用规则'), findsNothing);
      expect(find.ancestor(of: find.text('用支付宝付 ¥100.00'), matching: find.byType(CampusToastAnchor)), findsOneWidget);
      await tester.tap(find.text('用支付宝付 ¥100.00'));
      await _settle(tester, rounds: 30);
      expect(fake.lastQuery(_buyPath)['cash_coupon_id'], 'C1');
      expect(fake.lastQuery(_couponCheckPath)['id'], '261122_9');
      expect(find.text('付款成功'), findsOneWidget);
      await tester.pumpWidget(const SizedBox());
    });

    testWidgets('C1 确认成功后重购 C1，复用旧订单号不得二次交付或误确认', (tester) async {
      final payer = _FakePayer('9000');
      final service = await signIn(tester, payer);
      await tester.pumpWidget(MaterialApp(theme: campusTheme(), home: ZhuliShopPage(service: service, phone: _phone)));
      await _waitText(tester, '购买');

      Future<void> buyAgain() async {
        await tester.tap(find.descendant(of: find.byKey(const ValueKey('C1')), matching: find.text('购买')));
        await _settle(tester);
        await tester.tap(find.text('用支付宝付 ¥100.00'));
      }

      await buyAgain();
      await _waitText(tester, '付款成功');
      expect(service.pendingPayment(_phone, 'C1'), isNull);
      expect(fake.lastQuery(_couponCheckPath)['id'], '261122_9');
      Navigator.pop(tester.element(find.text('付款成功')));
      await _settle(tester);

      await buyAgain();
      await _waitText(tester, '下单结果未确认，请先核对已有订单');
      final second = service.pendingPayment(_phone, 'C1')!;
      expect(second.orderId, isNull);
      expect(service.ownsPaymentOrder(_phone, second), isFalse);
      expect(find.text('看优惠券'), findsOneWidget);
      expect(find.text('付款成功'), findsNothing);
      expect(find.text('再查一次'), findsNothing);
      expect(fake.count(_buyPath), 2);
      expect(fake.count(_couponCheckPath), 1);
      expect(payer.orders, [_alipay('261122_9', '100.00')]);
      await tester.pumpWidget(const SizedBox());
    });

    testWidgets('同额重复充值复用已到账订单号，不得二次交付或误确认', (tester) async {
      final payer = _FakePayer('9000');
      final service = await signIn(tester, payer);
      await openRecharge(tester, service);
      await tester.tap(find.text('用支付宝付 ¥20.00'));
      await _waitText(tester, '付款成功');
      expect(service.pendingPayment(_phone, null), isNull);
      expect(fake.lastQuery(_checkPath)['out_trade_no'], 'AL1_9');
      await tester.pumpWidget(const SizedBox());

      fake.rechargeOrderId = 'AL1_9';
      await openRecharge(tester, service);
      await tester.tap(find.text('用支付宝付 ¥20.00'));
      await _waitText(tester, '下单结果未确认，请先核对已有订单');
      final second = service.pendingPayment(_phone, null)!;
      expect(second.orderId, isNull);
      expect(service.ownsPaymentOrder(_phone, second), isFalse);
      _expectLocked(tester);
      expect(find.text('看订单'), findsOneWidget);
      expect(find.text('付款成功'), findsNothing);
      expect(find.text('再查一次'), findsNothing);
      expect(fake.count(_createPath), 2);
      expect(fake.count(_checkPath), 1);
      expect(payer.orders, [_alipay('AL1_9', '20.00')]);
      await tester.pumpWidget(const SizedBox());
    });

    testWidgets('同价 C1 建单挂起，C2 先返回同号，逆序回复均保留无号回执且不交付支付宝', (tester) async {
      final payer = _FakePayer('9000');
      final service = await signIn(tester, payer);
      fake.samePriceCoupons = true;
      await tester.pumpWidget(MaterialApp(theme: campusTheme(), home: ZhuliShopPage(service: service, phone: _phone)));
      await _waitText(tester, '同价券');

      final response = Completer<void>();
      fake.waitOrder = response.future;
      await buyHundredYuanCoupon(tester, 'C1');
      await _waitText(tester, '下单中');
      final first = service.pendingPayment(_phone, 'C1')!;
      expect(fake.lastQuery(_buyPath)['cash_coupon_id'], 'C1');
      Navigator.pop(tester.element(find.text('下单中')));
      await _settle(tester);

      fake.waitOrder = null;
      await buyHundredYuanCoupon(tester, 'C2');
      await _waitText(tester, '下单结果未确认，请先核对已有订单');
      final second = service.pendingPayment(_phone, 'C2')!;
      expect(fake.lastQuery(_buyPath)['cash_coupon_id'], 'C2');
      expect(first.placing, isNotNull);
      expect(second.placing, isNull);
      expect(second.orderId, isNull);
      expect(payer.orders, isEmpty);

      response.complete();
      await _settle(tester, rounds: 3);
      expect(service.pendingPayment(_phone, 'C1'), same(first));
      expect(service.pendingPayment(_phone, 'C2'), same(second));
      for (final receipt in [first, second]) {
        expect(receipt.placing, isNull);
        expect(receipt.orderId, isNull);
        expect(service.ownsPaymentOrder(_phone, receipt), isFalse);
      }
      expect(fake.count(_buyPath), 2);
      expect(fake.count(_couponCheckPath), 0);
      expect(find.text('付款成功'), findsNothing);
      expect(payer.orders, isEmpty);
      await tester.pumpWidget(const SizedBox());
    });

    testWidgets('充值 ¥20 收到 ¥100 的同号支付串，买券复用该号仍隔离且不交付支付宝', (tester) async {
      final payer = _FakePayer('9000');
      final service = await signIn(tester, payer);
      fake.rechargeOrderId = '261122_9';
      fake.orderContent = _alipay('261122_9', '100.00');
      await openRecharge(tester, service);
      await tester.tap(find.text('用支付宝付 ¥20.00'));
      await _waitText(tester, '下单结果未确认，请先核对已有订单');
      final recharge = service.pendingPayment(_phone, null)!;
      expect(recharge.cents, 2000);
      expect(recharge.orderId, isNull);
      expect(payer.orders, isEmpty);
      await tester.pumpWidget(const SizedBox());

      await tester.pumpWidget(MaterialApp(theme: campusTheme(), home: ZhuliShopPage(service: service, phone: _phone)));
      await _waitText(tester, '购买');
      await buyHundredYuanCoupon(tester, 'C1');
      await _waitText(tester, '下单结果未确认，请先核对已有订单');
      final coupon = service.pendingPayment(_phone, 'C1')!;
      expect(coupon.cents, 10000);
      expect(coupon.orderId, isNull);
      expect(service.pendingPayment(_phone, null), same(recharge));
      expect(recharge.orderId, isNull);
      expect(fake.count(_createPath), 1);
      expect(fake.count(_buyPath), 1);
      expect(fake.count(_checkPath), 0);
      expect(fake.count(_couponCheckPath), 0);
      expect(find.text('付款成功'), findsNothing);
      expect(payer.orders, isEmpty);
      await tester.pumpWidget(const SizedBox());

      // 恢复已有编号的回执不经过交叠建单检查，独立验证错额编号已被隔离。
      final restored = service.rememberPayment(_phone, 'C2', ZhuliReceipt('261122_9', 10000));
      expect(service.ownsPaymentOrder(_phone, restored), isFalse);
    });

    testWidgets('同价 C2 建单挂起时关弹层并确认 C1，迟到的同号回复不得绑定、误确认或二次交付', (tester) async {
      final payer = _FakePayer('6001');
      final service = await signIn(tester, payer);
      fake.samePriceCoupons = true;
      fake.paidAfter = null;
      await tester.pumpWidget(MaterialApp(theme: campusTheme(), home: ZhuliShopPage(service: service, phone: _phone)));
      await _waitText(tester, '同价券');

      await buyHundredYuanCoupon(tester, 'C1');
      await _waitText(tester, '再查一次');
      final first = service.pendingPayment(_phone, 'C1')!;
      expect(first.orderId, '261122_9');
      expect(fake.lastQuery(_buyPath)['cash_coupon_id'], 'C1');
      expect(fake.count(_couponCheckPath), 1);
      expect(payer.orders, [_alipay('261122_9', '100.00')]);
      Navigator.pop(tester.element(find.text('再查一次')));
      await _settle(tester);

      final response = Completer<void>();
      fake.waitOrder = response.future;
      await buyHundredYuanCoupon(tester, 'C2');
      await _waitText(tester, '下单中');
      final second = service.pendingPayment(_phone, 'C2')!;
      expect(second.cents, first.cents);
      expect(second.placing, isNotNull);
      expect(fake.lastQuery(_buyPath)['cash_coupon_id'], 'C2');
      Navigator.pop(tester.element(find.text('下单中')));
      await _settle(tester);
      await tester.tap(find.text('核对付款结果'));
      await _settle(tester);
      expect(find.text('订单号 261122_9'), findsOneWidget);
      expect(find.text('下单中'), findsOneWidget);
      fake.paidAfter = 1;
      await tester.tap(find.text('再查一次'));
      await _waitText(tester, '付款成功');
      expect(service.pendingPayment(_phone, 'C1'), isNull);
      expect(service.pendingPayment(_phone, 'C2'), same(second));
      expect(second.placing, isNotNull);
      expect(fake.count(_couponCheckPath), 2);
      expect(fake.lastQuery(_couponCheckPath)['id'], '261122_9');

      response.complete();
      await _waitText(tester, '下单结果未确认，请先核对已有订单');
      expect(second.placing, isNull);
      expect(second.orderId, isNull);
      expect(service.ownsPaymentOrder(_phone, second), isFalse);
      expect(service.pendingPayment(_phone, 'C2'), same(second));
      expect(find.text('付款成功'), findsOneWidget, reason: '只有 C1 能确认成功');
      expect(find.text('再查一次'), findsNothing);
      Navigator.pop(tester.element(find.text('看优惠券')));
      await _settle(tester);
      await tester.tap(find.text('核对付款结果'));
      await _settle(tester);
      expect(find.text('看优惠券'), findsOneWidget);
      expect(find.text('付款成功'), findsNothing);
      expect(find.text('再查一次'), findsNothing);
      expect(fake.count(_couponCheckPath), 2);
      expect(fake.count(_buyPath), 2);
      expect(payer.orders, [_alipay('261122_9', '100.00')]);
      await tester.pumpWidget(const SizedBox());
    });

    testWidgets('买券错单、缺归属或混合终态不释放回执，只能继续核对原单', (tester) async {
      const paid = {'id': 'Q9', 'order_id': '261122_9', 'trade_status': 'TRADE_SUCCESS'};
      const closed = {'id': 'Q8', 'out_trade_no': '261122_9', 'trade_status': 'TRADE_CLOSED'};
      final payer = _FakePayer('4000');
      final service = await signIn(tester, payer);
      fake.couponRows = [{...paid, 'order_id': 'OTHER'}];
      await tester.pumpWidget(MaterialApp(theme: campusTheme(), home: ZhuliShopPage(service: service, phone: _phone)));
      await _waitText(tester, '购买');
      await tester.tap(find.text('购买'));
      await _settle(tester);
      await tester.tap(find.text('用支付宝付 ¥100.00'));
      await _waitText(tester, '再查一次');
      final receipt = service.pendingPayment(_phone, 'C1')!;
      for (final rows in [
        [{...closed, 'out_trade_no': 'OTHER'}],
        [{'id': '261122_9', 'trade_status': 'TRADE_SUCCESS'}],
        [paid, closed],
      ]) {
        fake.couponRows = rows;
        await tester.tap(find.text('再查一次'));
        await _waitText(tester, '再查一次');
        expect(service.pendingPayment(_phone, 'C1'), same(receipt));
        expect(find.textContaining('用支付宝付'), findsNothing);
        expect(find.text('付款成功'), findsNothing);
      }
      fake.couponRows = [paid];
      await tester.tap(find.text('再查一次'));
      await _waitText(tester, '付款成功');
      expect(service.pendingPayment(_phone, 'C1'), isNull);
      expect(fake.count(_couponCheckPath), 5);
      expect(fake.lastQuery(_couponCheckPath)['id'], '261122_9');
      expect(fake.count(_buyPath), 1);
      expect(payer.orders, [_alipay('261122_9', '100.00')]);
      await tester.pumpWidget(const SizedBox());
    });

    testWidgets('买券时支付宝报取消，住理尚无记录只查一次，关掉弹层重开仍只核对原单', (tester) async {
      final payer = _FakePayer('6001');
      final service = await signIn(tester, payer);
      fake.paidAfter = null;
      await tester.pumpWidget(MaterialApp(theme: campusTheme(), home: ZhuliShopPage(service: service, phone: _phone)));
      await _waitText(tester, '购买');
      await tester.tap(find.text('购买'));
      await _settle(tester);
      await tester.tap(find.text('用支付宝付 ¥100.00'));
      await _waitText(tester, '再查一次');
      expect(fake.count(_couponCheckPath), 1);
      expect(find.textContaining('用支付宝付'), findsNothing);
      Navigator.pop(tester.element(find.text('再查一次')));
      await _settle(tester);
      await tester.tap(find.text('核对付款结果'));
      await _settle(tester);
      expect(find.textContaining('用支付宝付'), findsNothing);
      fake.paidAfter = 1;
      await tester.tap(find.text('再查一次'));
      await _waitText(tester, '付款成功');
      expect(fake.count(_couponCheckPath), 2);
      expect(fake.lastQuery(_couponCheckPath)['id'], '261122_9');
      expect(fake.count(_buyPath), 1);
      expect(payer.orders, [_alipay('261122_9', '100.00')]);
      await tester.pumpWidget(const SizedBox());
    });

    for (final empty in [false, true]) {
      testWidgets('买券${empty ? '目录为空' : '原商品已下架'}仍能核对旧回执，关闭后只读弹层不能购买', (tester) async {
        final payer = _FakePayer('9000');
        final service = await signIn(tester, payer);
        fake.emptyShop = empty;
        fake.couponRows = [{'order_id': 'GONE', 'id': 'Q9', 'trade_status': 'TRADE_CLOSED'}];
        service.rememberPayment(_phone, 'C4', ZhuliReceipt('GONE', 350));
        await tester.pumpWidget(MaterialApp(theme: campusTheme(), home: ZhuliShopPage(service: service, phone: _phone)));
        await _waitText(tester, empty ? '现在没有在卖的券' : '购买');
        await tester.tap(find.text('核对付款结果'));
        await _settle(tester);
        expect(find.text('买券 ¥3.50'), findsOneWidget);
        await tester.tap(find.text('再查一次'));
        await _waitText(tester, '已关闭');
        expect(find.textContaining('用支付宝付'), findsNothing);
        expect(service.pendingPayment(_phone, 'C4'), isNull);
        expect(fake.lastQuery(_couponCheckPath)['id'], 'GONE');
        expect(fake.count(_buyPath), 0);
        expect(payer.orders, isEmpty);
        await tester.pumpWidget(const SizedBox());
      });
    }

    testWidgets('首页：学校开着充值入口时余额卡下有「充值」「买券」；关着入口时没有；关了充值时充值页写原因', (tester) async {
      final fixture = ToolboxFixture();
      await tester.runAsync(fixture.initialize);
      addTearDown(fixture.close);
      final payer = _FakePayer('9000');
      final service = await signIn(tester, payer);
      final runtime = ToolboxRuntime.testing(catalog: toolboxCatalog, store: fixture.store, downloads: fixture.manager, services: {ZhuliService.serviceId: service});
      await tester.pumpWidget(MaterialApp(theme: campusTheme(), home: ZhuliPage(runtime: runtime)));
      await _settle(tester);
      expect(find.text('充值'), findsOneWidget);
      expect(find.text('买券'), findsOneWidget);
      fake.config = {...fake.config, 'recharge_enable': 0};
      await tester.tap(find.text('充值'));
      await _settle(tester);
      expect(find.text('关闭充值'), findsOneWidget);
      expect(find.text('用支付宝付 ¥20.00'), findsNothing);
      await tester.tap(find.byTooltip('返回'));
      await _settle(tester);
      service.rememberPayment(_phone, null, ZhuliReceipt('EXISTING', 2000));
      fake.returnedAmount = '20.00';
      fake.config = {...fake.config, 'recharge_display_enable': 0, 'alipay_enable': 0};
      await tester.pumpWidget(const SizedBox());
      await tester.pumpWidget(MaterialApp(theme: campusTheme(), home: ZhuliPage(runtime: runtime)));
      await _settle(tester);
      expect(find.text('充值'), findsNothing);
      expect(find.text('买券'), findsNothing);
      await tester.tap(find.text('核对付款结果'));
      await _settle(tester);
      expect(find.text('充值 ¥20.00'), findsOneWidget);
      await tester.tap(find.text('再查一次'));
      await _waitText(tester, '付款成功');
      expect(fake.lastQuery(_checkPath)['out_trade_no'], 'EXISTING');
      expect(service.pendingPayment(_phone, null), isNull);
      expect(fake.count(_createPath), 0);
      expect(payer.orders, isEmpty);
      await tester.pumpWidget(const SizedBox());
    });
  });
}
