import 'dart:async';

import 'package:flutter/material.dart';

import 'package:superxd/domain/campus_log.dart';
import 'package:superxd/theme/campus_glass_button.dart';
import 'package:superxd/theme/campus_icons.dart';
import 'package:superxd/theme/campus_loading.dart';
import 'package:superxd/theme/campus_palette.dart';
import 'package:superxd/theme/campus_tokens.dart';
import 'package:superxd/theme/campus_transitions.dart';
import 'package:superxd/toolbox/life/life_http_brake.dart';
import 'package:superxd/toolbox/life/life_money.dart';
import 'package:superxd/toolbox/life/zhuli/zhuli_coupons_page.dart';
import 'package:superxd/toolbox/life/zhuli/zhuli_models.dart';
import 'package:superxd/toolbox/life/zhuli/zhuli_orders_page.dart';
import 'package:superxd/toolbox/life/zhuli/zhuli_service.dart';

// [人工决策-2026-12-22 18:20:19] Q13=A。下单起锁定金额，交给支付宝后只按住理原单的明确结果解锁。
// SDK 取消或失败只缩短首次核对。查单抛错、超时或查不到终态时保留回执，只允许重查。
enum _Step { idle, ordering, paying, checking, confirmed, failed, unknown }

// 充值与买券共用。SDK 回调可能晚于回到前台，也可能不来，三个入口共用一次核对。
class ZhuliCheckout extends StatefulWidget {
  const ZhuliCheckout({
    super.key,
    required this.service,
    required this.phone,
    required this.cents,
    required this.pendingHint,
    this.goodsId,
    this.tryLock,
    this.onUnlock,
    this.onPaid,
    this.enabled = true,
  });
  final ZhuliService service;
  final String phone;
  final int? cents;
  // 为空是充值。买券按商品下单，金额用于核对支付串。
  final String? goodsId;
  final String pendingHint;
  final bool Function(int cents)? tryLock;
  final VoidCallback? onUnlock;
  final VoidCallback? onPaid;
  final bool enabled;
  @override
  State<ZhuliCheckout> createState() => _ZhuliCheckoutState();
}

class _ZhuliCheckoutState extends State<ZhuliCheckout> with WidgetsBindingObserver {
  var _step = _Step.idle;
  ZhuliReceipt? _receipt;
  String? _error;
  var _shortCheck = false;

  bool get _canStart => _step == _Step.idle || _step == _Step.failed;

  @override
  void initState() {
    super.initState();
    _restore();
    WidgetsBinding.instance.addObserver(this);
  }

  void _restore() {
    _receipt = widget.service.pendingPayment(widget.phone, widget.goodsId);
    if (_receipt == null) {
      // 父页面读取回执后、子组件初始化前回执可能已被另一处核对结束。
      // 延后一帧同步金额锁，避免重进页面短暂保留旧锁定状态。
      if (widget.onUnlock != null) {
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (!mounted) return;
          final current = widget.service.pendingPayment(widget.phone, widget.goodsId);
          if (current == null) {
            widget.onUnlock!();
            return;
          }
          // 回调排队期间又登记了新回执时，以服务层最新状态接回核对，而不是解开旧金额锁。
          _receipt = current;
          final placing = current.placing;
          setState(() => _step = placing == null ? _Step.unknown : _Step.ordering);
          if (placing != null) unawaited(_waitForOrder(placing));
        });
      }
      return;
    }
    final placing = _receipt!.placing;
    _step = placing == null ? _Step.unknown : _Step.ordering;
    if (placing != null) unawaited(_waitForOrder(placing));
  }

  Future<void> _waitForOrder(Future<void> placing) async {
    await placing;
    if (!mounted) return;
    if (!identical(_receipt, widget.service.pendingPayment(widget.phone, widget.goodsId))) return _failed('未发起付款');
    setState(() => _step = _Step.unknown);
  }

  @override
  void didUpdateWidget(ZhuliCheckout oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.cents != oldWidget.cents && (_step == _Step.confirmed || _step == _Step.failed)) {
      _step = _Step.idle;
      _error = null;
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed && _step == _Step.paying) unawaited(_check());
  }

  Future<void> _start(int cents) async {
    if (!mounted || !_canStart || !widget.enabled || widget.cents != cents || ModalRoute.of(context)?.isCurrent == false) return;
    if (widget.tryLock?.call(cents) == false) return;
    final service = widget.service, phone = widget.phone, goodsId = widget.goodsId;
    final payment = service.createPayment(phone, goodsId, cents, retry: _step == _Step.failed);
    if (payment == null) return setState(_restore);
    final receipt = payment.receipt;
    _receipt = receipt;
    setState(() {
      _step = _Step.ordering;
      _error = null;
      _shortCheck = false;
    });
    final ZhuliPayOrder order;
    try {
      order = await payment.order;
    } on ZhuliException catch (error) {
      if (!mounted) return;
      if (!identical(service.pendingPayment(phone, goodsId), receipt)) return _failed(error.message);
      campusLog('[Zhuli] action=pay_order_unknown reason=${error.failure.name}');
      setState(() => _step = _Step.unknown);
      return;
    } catch (error, stack) {
      campusLog('[Zhuli] action=pay_order errorType=${error.runtimeType}\n$stack');
      if (!mounted) return;
      if (!identical(service.pendingPayment(phone, goodsId), receipt)) return _failed('未发起付款');
      setState(() => _step = _Step.unknown);
      return;
    }
    if (!mounted) return;
    if (!identical(service.pendingPayment(phone, goodsId), receipt) || ModalRoute.of(context)?.isCurrent == false) {
      setState(() => _step = _Step.unknown);
      return;
    }
    setState(() => _step = _Step.paying);
    campusLog('[Zhuli] action=pay_start');
    try {
      final status = await service.payer.pay(order.orderContent);
      if (!mounted || !identical(_receipt, receipt)) return;
      _shortCheck = status == '6001' || status == '4000';
      campusLog('[Zhuli] action=pay_returned shortCheck=$_shortCheck');
    } catch (error, stack) {
      campusLog('[Zhuli] action=pay errorType=${error.runtimeType}\n$stack');
    }
    if (mounted && identical(_receipt, receipt) && _step == _Step.paying) await _check();
  }

  void _failed(String message) {
    setState(() {
      _step = _Step.failed;
      _error = message;
    });
    widget.onUnlock?.call();
  }

  Future<void> _check({bool manual = false}) async {
    final receipt = _receipt;
    final orderId = receipt?.orderId;
    if (receipt == null || orderId == null || (_step != _Step.paying && _step != _Step.unknown)) return;
    final service = widget.service, phone = widget.phone, goodsId = widget.goodsId;
    if (!identical(service.pendingPayment(phone, goodsId), receipt)) return;
    if (!service.ownsPaymentOrder(phone, receipt)) {
      campusLog('[Zhuli] action=pay_check errorType=duplicate_order_owner');
      setState(() => _step = _Step.unknown);
      return;
    }
    final limit = _step == _Step.unknown ? 1 : 10;
    setState(() => _step = _Step.checking);
    for (var attempt = 1; attempt <= limit; attempt++) {
      final ZhuliPayment result;
      var failure = '已关闭';
      try {
        // [人工决策-2026-12-24 17:20:00] 主动核对只放行第一次查单，轮询、回到前台与 SDK 回调仍遵守冷却。
        Future<T> read<T>(Future<T> Function(ZhuliSession) action) {
          Future<T> run() => service.run(phone, action);
          return manual && attempt == 1 ? LifeHttpBrake.manualRetry(run) : run();
        }

        if (goodsId == null) {
          final order = await read((session) => service.client.rechargeOrder(session, orderId));
          if (order.value != receipt.cents) {
            campusLog('[Zhuli] action=pay_check errorType=amount_mismatch');
            break;
          }
          result = order.payment;
          failure = zhuliRechargeStatus(order.status);
        } else {
          result = await read((session) => service.client.couponPayment(session, orderId));
        }
      } catch (error, stack) {
        campusLog('[Zhuli] action=pay_check attempt=$attempt errorType=${error.runtimeType}\n$stack');
        break;
      }
      if (!mounted) return;
      if (!identical(service.pendingPayment(phone, goodsId), receipt)) break;
      if (result != ZhuliPayment.unknown) {
        campusLog('[Zhuli] action=pay_${result.name} attempt=$attempt');
        service.finishPayment(phone, goodsId, receipt);
        _receipt = null;
        if (result == ZhuliPayment.failed) return _failed(failure);
        setState(() => _step = _Step.confirmed);
        widget.onUnlock?.call();
        widget.onPaid?.call();
        return;
      }
      if (_shortCheck || attempt == limit) break;
      await Future<void>.delayed(const Duration(seconds: 1));
      if (!mounted) return;
      if (_shortCheck || !identical(service.pendingPayment(phone, goodsId), receipt)) break;
    }
    if (!mounted) return;
    campusLog('[Zhuli] action=pay_unconfirmed');
    setState(() => _step = _Step.unknown);
  }

  @override
  Widget build(BuildContext context) {
    final palette = CampusPalette.of(context);
    final secondary = TextStyle(color: palette.onSurfaceVariant);
    final error = _error, cents = widget.cents;
    // 不在这里包提示条锚点：充值页里它跟着内容滚动，包了提示条会停到页面中间；固定在底部的（买券弹层）由调用方包。
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: switch (_step) {
        _Step.idle || _Step.failed when !widget.enabled => [Text(error ?? '本次核对已结束', style: secondary)],
        _Step.ordering when !widget.enabled => [Text('下单中', style: secondary)],
        _Step.idle || _Step.failed || _Step.ordering => [
          FilledButton(
            style: campusProminent,
            onPressed: _canStart && widget.enabled && cents != null ? () => unawaited(_start(cents)) : null,
            child: CampusBusyContent(busy: _step == _Step.ordering, label: cents == null ? '用支付宝付' : '用支付宝付 ¥${lifeYuan(cents)}', busyLabel: '下单中', icon: const CampusIcon(CampusIcons.wallet)),
          ),
          if (error != null) Padding(padding: const EdgeInsets.only(top: CampusGap.medium), child: Text(error, style: TextStyle(color: palette.danger))),
        ],
        _Step.paying => [
          Text('在支付宝里付款，付完回到这里', style: secondary),
          const SizedBox(height: CampusGap.medium),
          FilledButton.icon(onPressed: () => unawaited(_check(manual: true)), icon: const CampusIcon(CampusIcons.check), label: const Text('我已付款，查结果')),
        ],
        _Step.checking => [
          FilledButton(onPressed: null, child: CampusBusyContent(busy: true, label: '确认中', busyLabel: '确认中', icon: const CampusIcon(CampusIcons.check))),
        ],
        _Step.confirmed => [
          Text('付款成功', style: Theme.of(context).textTheme.titleMedium),
        ],
        _Step.unknown when _receipt?.orderId == null => [
          Text('下单结果未确认，请先核对已有订单', style: secondary),
          const SizedBox(height: CampusGap.medium),
          FilledButton.icon(
            onPressed: () => unawaited(Navigator.of(context).push<void>(CampusPageRoute(builder: (_) => widget.goodsId == null
                ? ZhuliOrdersPage(service: widget.service, phone: widget.phone)
                : ZhuliCouponsPage(service: widget.service, phone: widget.phone)))),
            icon: const CampusIcon(CampusIcons.sync),
            label: Text(widget.goodsId == null ? '看订单' : '看优惠券'),
          ),
        ],
        _Step.unknown => [
          Text(widget.pendingHint, style: secondary),
          const SizedBox(height: CampusGap.medium),
          FilledButton.icon(onPressed: () => unawaited(_check(manual: true)), icon: const CampusIcon(CampusIcons.sync), label: const Text('再查一次')),
        ],
      },
    );
  }
}
