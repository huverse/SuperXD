import 'dart:async';

import 'package:flutter/material.dart';

import 'package:superxd/domain/campus_clock.dart';
import 'package:superxd/domain/campus_log.dart';
import 'package:superxd/theme/campus_glass_button.dart';
import 'package:superxd/theme/campus_glass_menu.dart';
import 'package:superxd/theme/campus_icons.dart';
import 'package:superxd/theme/campus_loading.dart';
import 'package:superxd/theme/campus_palette.dart';
import 'package:superxd/theme/campus_refresh.dart';
import 'package:superxd/theme/campus_surface.dart';
import 'package:superxd/theme/campus_tokens.dart';
import 'package:superxd/theme/campus_transitions.dart';
import 'package:superxd/theme/dot_separated_text.dart';
import 'package:superxd/theme/scroll_edge_fade.dart';
import 'package:superxd/toolbox/life/life_http_brake.dart';
import 'package:superxd/toolbox/life/life_money.dart';
import 'package:superxd/toolbox/life/pangguai/pangguai_client.dart';
import 'package:superxd/toolbox/life/pangguai/pangguai_models.dart';
import 'package:superxd/toolbox/life/pangguai/pangguai_service.dart';

// [人工决策-2026-12-22 18:32:06] Q13=A。交给支付宝后只认胖乖明确的订单终态。
// 查单异常、仍待付款或未识别的状态均不能重新付款或取消，只能核对原单。
enum _Pay { idle, preparing, paying, checking, unknown, cancelling }

// 订单页：待付款时「用支付宝付」（⋯ 里取消），付款后由 SDK 返回、回到前台或「我已付款」触发核对。
// 付好后胖乖下发开机（客户端没有启动设备的接口）：使用中写预计几点结束与还剩多久（按胖乖给的目标时刻算，不按时长自己倒数；倒计时见 PangguaiCountdown），前台时每 15 秒再查一次，到点照样以状态为准。
class PangguaiOrderPage extends StatefulWidget {
  const PangguaiOrderPage({super.key, required this.service, required this.phone, required this.orderId, this.autoPay = false, this.expectedCents, this.onClose});
  final PangguaiService service;
  final String phone;
  final String orderId;
  // 自动付款只消费本次设备页已确认的试算金额，重进订单不恢复自动付款。
  final bool autoPay;
  final int? expectedCents;
  // 被换页进来的（下单后从设备页换过来）：关掉时让首页刷新。
  final VoidCallback? onClose;
  @override
  State<PangguaiOrderPage> createState() => _PangguaiOrderPageState();
}

class _PangguaiOrderPageState extends State<PangguaiOrderPage> with WidgetsBindingObserver {
  PangguaiOrder? _order;
  String? _error;
  String? _payError;
  var _pay = _Pay.idle;
  var _shortCheck = false;
  var _loading = false;
  Timer? _poll;

  bool get _canPay => !_loading && _pay == _Pay.idle && _order?.payable == true;
  bool get _awaitingCheck => _pay == _Pay.unknown || _pay == _Pay.checking;

  // 同号冲突时原始终态不代表已确认。日志、付款时刻、倒计时和自动刷新都以核对结论为准。
  PangguaiPayment _paymentResult(PangguaiOrder order) => widget.service.paymentPending(widget.phone, order.id) ? PangguaiPayment.unknown : order.payment;

  bool _confirmed(PangguaiOrder order) => !_awaitingCheck && _paymentResult(order) == PangguaiPayment.confirmed;

  bool get _confirmedRunning {
    final order = _order;
    return order != null && order.running && _confirmed(order);
  }

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    final cancellation = widget.service.cancellation(widget.phone, widget.orderId);
    if (cancellation != null) {
      _pay = _Pay.cancelling;
      unawaited(_resumeCancellation(cancellation));
    } else {
      unawaited(_load(autoPay: widget.autoPay));
    }
  }

  Future<void> _resumeCancellation(Future<PangguaiOrder?> cancellation) async {
    try {
      final result = await cancellation;
      if (!mounted) return;
      if (result != null) {
        _showOrder(result);
      } else {
        setState(() => _pay = _Pay.idle);
        await _load();
      }
    } catch (error, stack) {
      campusLog('[Pangguai] action=cancel_resume errorType=${error.runtimeType}\n$stack');
      if (!mounted) return;
      setState(() => _pay = _Pay.idle);
      await _load();
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _poll?.cancel();
    widget.onClose?.call();
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      // 从支付宝回来：付没付都去胖乖查一次（SDK 的回调可能回不来）。
      if (_pay == _Pay.paying) {
        unawaited(_check());
      } else if (_confirmedRunning) {
        unawaited(_load());
      }
    } else if (state == AppLifecycleState.paused) {
      _poll?.cancel();
    }
  }

  Future<PangguaiOrder> _readOrder() => widget.service.readOrder(widget.phone, widget.orderId, displayed: _order);

  // 普通刷新与付款互斥，防止旧的待付款响应盖过查单结果。自动付款只消费首次打开的意图。
  Future<void> _load({bool autoPay = false, bool manual = false}) async {
    if (_pay == _Pay.unknown || _pay == _Pay.paying) return _check(manual: manual);
    if (_loading || _pay != _Pay.idle) return;
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final order = await (manual ? LifeHttpBrake.manualRetry(_readOrder) : _readOrder());
      if (!mounted) return;
      final previous = _order;
      if (previous != null && _paymentResult(previous) != PangguaiPayment.unknown && _paymentResult(order) == PangguaiPayment.unknown) {
        _schedule();
        return;
      }
      _showOrder(order);
    } on PangguaiException catch (error) {
      if (mounted) _readFailed(error.message);
      return;
    } catch (error, stack) {
      campusLog('[Pangguai] action=order_load errorType=${error.runtimeType}\n$stack');
      if (mounted) _readFailed('没读到订单，稍后再试');
      return;
    } finally {
      if (mounted) setState(() => _loading = false);
    }
    if (autoPay && _canPay && widget.expectedCents != null) {
      if (_order!.price != widget.expectedCents) {
        _preparationFailed('金额变成 ¥${lifeYuan(_order!.price)} 了，确认后再付');
        return;
      }
      unawaited(_payNow(fresh: _order));
    }
  }

  // 尚未交给支付宝就读单失败时，不能沿用旧的可付款快照。点重试只重读订单。
  void _readFailed(String message) {
    final pending = widget.service.pendingOrder(widget.phone, widget.orderId);
    if (pending != null) {
      _showOrder(pending);
      return;
    }
    setState(() {
      _error = message;
      if (_order?.payable == true) _order = null;
      _pay = _Pay.idle;
    });
  }

  void _showOrder(PangguaiOrder order) {
    final pending = widget.service.paymentPending(widget.phone, order.id);
    setState(() {
      _order = order;
      _error = null;
      _payError = null;
      _pay = pending ? _Pay.unknown : _Pay.idle;
    });
    _schedule();
  }

  // 使用中：前台时每 15 秒再查一次（预计结束时刻会被设备改写、到点后要等状态变成已完成）；别的状态不查。倒计时自己每秒走。
  void _schedule() {
    _poll?.cancel();
    if (!_confirmedRunning) return;
    if (WidgetsBinding.instance.lifecycleState == null || WidgetsBinding.instance.lifecycleState == AppLifecycleState.resumed) {
      _poll = Timer(const Duration(seconds: 15), () {
        if (_confirmedRunning) unawaited(_load());
      });
    }
  }

  // 手动付款先核对，打开就付时复用刚读到的订单。两条路径都只把这次核对过的订单交给收银台。
  Future<void> _payNow({PangguaiOrder? fresh}) async {
    if (!mounted || !_canPay || ModalRoute.of(context)?.isCurrent == false) return;
    final order = _order!;
    final retry = _payError != null;
    setState(() {
      _pay = _Pay.preparing;
      _payError = null;
      _shortCheck = false;
    });
    final PangguaiOrder latest;
    try {
      latest = fresh ?? await (retry ? LifeHttpBrake.manualRetry(_readOrder) : _readOrder());
    } catch (error, stack) {
      campusLog('[Pangguai] action=prepay_order errorType=${error.runtimeType}\n$stack');
      if (mounted) _readFailed(error is PangguaiException ? error.message : '没读到订单，稍后再试');
      return;
    }
    if (!mounted) return;
    if (!latest.payable || widget.service.paymentPending(widget.phone, latest.id)) {
      _showOrder(latest);
      return;
    }
    final String param;
    try {
      param = await widget.service.prepay(widget.phone, order.id, expected: fresh == null ? order.price : widget.expectedCents!, fresh: latest);
    } on PangguaiPriceChanged catch (changed) {
      if (!mounted) return;
      _order = latest;
      _preparationFailed('金额变成 ¥${lifeYuan(changed.price)} 了，确认后再付');
      return;
    } on PangguaiException catch (error) {
      if (mounted) _preparationFailed(error.message);
      return;
    } catch (error, stack) {
      campusLog('[Pangguai] action=prepay errorType=${error.runtimeType}\n$stack');
      if (mounted) _preparationFailed('没拿到付款单，稍后再试');
      return;
    }
    if (!mounted) return;
    if (ModalRoute.of(context)?.isCurrent == false) return _preparationFailed('未发起付款');
    if (!widget.service.beginPayment(widget.phone, latest)) {
      setState(() => _pay = _Pay.unknown);
      return;
    }
    setState(() => _pay = _Pay.paying);
    campusLog('[Pangguai] action=pay_start');
    try {
      final status = await widget.service.alipay.pay(param);
      if (!mounted) return;
      _shortCheck = status == '6001' || status == '4000';
      campusLog('[Pangguai] action=pay_returned shortCheck=$_shortCheck');
    } catch (error, stack) {
      campusLog('[Pangguai] action=pay errorType=${error.runtimeType}\n$stack');
    }
    if (mounted && _pay == _Pay.paying) await _check();
  }

  // 仅限未交给 SDK 的准备阶段。
  void _preparationFailed(String message) => setState(() {
    _pay = widget.service.paymentPending(widget.phone, widget.orderId) ? _Pay.unknown : _Pay.idle;
    _payError = message;
  });

  Future<void> _check({bool manual = false}) async {
    if (_pay != _Pay.paying && _pay != _Pay.unknown) return;
    final limit = _pay == _Pay.unknown ? 1 : 15;
    setState(() {
      _pay = _Pay.checking;
      _payError = null;
    });
    for (var attempt = 1; attempt <= limit; attempt++) {
      final PangguaiOrder order;
      try {
        order = await (manual && attempt == 1 ? LifeHttpBrake.manualRetry(_readOrder) : _readOrder());
      } catch (error, stack) {
        campusLog('[Pangguai] action=pay_check attempt=$attempt errorType=${error.runtimeType}\n$stack');
        break;
      }
      if (!mounted) return;
      if (!order.payable) {
        final result = _paymentResult(order);
        final outcome = result == PangguaiPayment.unknown ? 'unconfirmed' : result.name;
        campusLog('[Pangguai] action=pay_$outcome attempt=$attempt');
        _showOrder(order);
        return;
      }
      // 只对仍待付款的订单进行有限轮询。SDK 取消或失败时也必须先查一次。
      if (_shortCheck || attempt == limit) break;
      await Future<void>.delayed(const Duration(seconds: 2));
      if (!mounted) return;
      if (_shortCheck) break;
    }
    if (!mounted) return;
    campusLog('[Pangguai] action=pay_unconfirmed');
    setState(() => _pay = _Pay.unknown);
  }

  Future<void> _menu(BuildContext anchor) async {
    if (!_canPay) return;
    final picked = await showCampusMenu<String>(anchor, items: const [CampusMenuItem(value: 'cancel', label: '取消订单', icon: CampusIcons.delete, destructive: true)]);
    if (picked != 'cancel' || !mounted || !_canPay) return;
    final agreed = await showCampusConfirm(context, title: '取消订单', message: '这一单还没付，取消后从订单里拿掉。', action: '取消订单', cancel: '再想想', destructive: true);
    if (!agreed || !mounted || !_canPay) return;
    setState(() => _pay = _Pay.cancelling);
    try {
      await widget.service.cancel(widget.phone, widget.orderId, displayed: _order);
      if (!mounted || ModalRoute.of(context)?.isCurrent != true) return;
      showCampusToast(context, '已取消');
      Navigator.pop(context);
      return;
    } on PangguaiException catch (error) {
      if (mounted) showCampusToast(context, error.message);
    } catch (error, stack) {
      campusLog('[Pangguai] action=cancel errorType=${error.runtimeType}\n$stack');
      if (mounted) showCampusToast(context, '没取消成，稍后再试');
    }
    if (mounted) {
      setState(() => _pay = _Pay.idle);
      await _load();
    }
  }

  @override
  Widget build(BuildContext context) {
    final order = _order;
    return Scaffold(
      appBar: AppBar(
        leading: IconButton(tooltip: '返回', onPressed: () => Navigator.pop(context), icon: const CampusIcon(CampusIcons.back)),
        title: const Text('订单'),
        actions: [
          if (_canPay)
            Padding(
              padding: const EdgeInsets.only(right: 12),
              child: Builder(builder: (anchor) => CampusGlassCircleButton(label: '更多', size: 44, onPressed: () => unawaited(_menu(anchor)), icon: const CampusIcon(CampusIcons.manage))),
            ),
        ],
      ),
      body: CampusScrollFade(
        child: SafeArea(
          bottom: false,
          child: order == null
              ? (_pay == _Pay.cancelling
                  ? const Center(child: CampusLoading(label: '取消中', network: true, remote: '胖乖生活'))
                  : _error == null
                  ? const Center(child: CampusLoading(label: '正在读取订单', network: true, remote: '胖乖生活'))
                  : CampusLoadError(message: _error!, onRetry: () => unawaited(_load(manual: true))))
              : CustomScrollView(
                  physics: const AlwaysScrollableScrollPhysics(),
                  slivers: [
                    CampusRefreshControl(onRefresh: () => _load(manual: true)),
                    SliverPadding(
                      padding: campusScrollPadding(context, const EdgeInsets.all(16)),
                      sliver: SliverList.list(children: [
                        _summary(context, order),
                        if (_awaitingCheck || order.payment == PangguaiPayment.unknown) ...[const SizedBox(height: CampusGap.large), _payment(context, order)],
                      ]),
                    ),
                  ],
                ),
        ),
      ),
    );
  }

  Widget _summary(BuildContext context, PangguaiOrder order) {
    final palette = CampusPalette.of(context);
    final secondary = TextStyle(color: palette.onSurfaceVariant);
    final confirmed = _confirmed(order);
    final endsAt = confirmed && order.running ? order.endsAt : null;
    final paidAt = confirmed ? order.paidAt : null;
    return CampusSurface(
      padding: const EdgeInsets.all(20),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(order.machine.isEmpty ? '设备订单' : order.machine, style: Theme.of(context).textTheme.titleMedium),
          if ([order.program, order.shop].any((part) => part.isNotEmpty)) DotSeparatedText([order.program, order.shop].where((part) => part.isNotEmpty).join(' · '), style: secondary),
          const SizedBox(height: CampusGap.large),
          Row(
            crossAxisAlignment: CrossAxisAlignment.baseline,
            textBaseline: TextBaseline.alphabetic,
            children: [
              Expanded(child: Text(_awaitingCheck ? '付款待核对' : order.statusLabel, style: const TextStyle(fontSize: CampusFontSize.title, fontWeight: FontWeight.w600))),
              Text('¥${lifeYuan(order.price)}', style: const TextStyle(fontSize: CampusFontSize.title, fontWeight: FontWeight.w600)),
            ],
          ),
          if (endsAt != null) ...[
            const SizedBox(height: CampusGap.small),
            PangguaiCountdown(
              endsAt: endsAt,
              now: widget.service.now,
              builder: (context, left) => DotSeparatedText('预计 ${formatCampusClock(endsAt, seconds: true)} 结束 · $left', style: secondary.copyWith(fontFeatures: const [FontFeature.tabularFigures()])),
            ),
          ],
          if (paidAt != null) ...[
            const SizedBox(height: CampusGap.small),
            Text('${formatCampusRelative(paidAt.toIso8601String())} 付款', style: secondary),
          ],
        ],
      ),
    );
  }

  // 付款区：按钮的位置原地显示准备、在支付宝里、确认中。
  Widget _payment(BuildContext context, PangguaiOrder order) {
    final palette = CampusPalette.of(context);
    final error = _payError;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        ...switch (_pay) {
          _Pay.idle || _Pay.preparing => [
            FilledButton(
              style: campusProminent,
              onPressed: _canPay ? () => unawaited(_payNow()) : null,
              child: CampusBusyContent(busy: _pay == _Pay.preparing, label: '用支付宝付 ¥${lifeYuan(order.price)}', busyLabel: '准备付款', icon: const CampusIcon(CampusIcons.wallet)),
            ),
          ],
          _Pay.cancelling => [
            const FilledButton(onPressed: null, child: CampusBusyContent(busy: true, label: '取消订单', busyLabel: '取消中', icon: CampusIcon(CampusIcons.delete))),
          ],
          _Pay.unknown => [
            if (order.payment == PangguaiPayment.unknown) ...[
              Text('付款结果还在确认，请勿重复付款', style: TextStyle(color: palette.onSurfaceVariant)),
              const SizedBox(height: CampusGap.medium),
            ],
            FilledButton.icon(onPressed: () => unawaited(_check(manual: true)), icon: const CampusIcon(CampusIcons.sync), label: const Text('再查一次')),
          ],
          _Pay.paying => [
            Text('在支付宝里付款，付完回到这里', style: TextStyle(color: palette.onSurfaceVariant)),
            const SizedBox(height: CampusGap.medium),
            FilledButton.icon(onPressed: () => unawaited(_check(manual: true)), icon: const CampusIcon(CampusIcons.check), label: const Text('我已付款，查结果')),
          ],
          _Pay.checking => [
            const FilledButton(onPressed: null, child: CampusBusyContent(busy: true, label: '确认中', busyLabel: '确认中', icon: CampusIcon(CampusIcons.check))),
          ],
        },
        if (error != null) ...[const SizedBox(height: CampusGap.medium), Text(error, style: TextStyle(color: palette.danger))],
      ],
    );
  }
}

// 订单列表：新的在前，一页 10 条，点「加载更多」往回翻；点进订单页。
class PangguaiOrdersPage extends StatefulWidget {
  const PangguaiOrdersPage({super.key, required this.service, required this.phone});
  final PangguaiService service;
  final String phone;
  @override
  State<PangguaiOrdersPage> createState() => _PangguaiOrdersPageState();
}

class _PangguaiOrdersPageState extends State<PangguaiOrdersPage> {
  final _orders = <PangguaiOrder>[];
  var _page = 0;
  var _more = true;
  var _loading = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    unawaited(_next());
  }

  Future<void> _reload() async {
    setState(() {
      _orders.clear();
      _page = 0;
      _more = true;
    });
    await _next();
  }

  Future<void> _next() async {
    if (_loading || !_more) return;
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final page = _page + 1;
      final orders = await widget.service.orderPage(widget.phone, page: page);
      if (!mounted) return;
      setState(() {
        _page = page;
        _orders.addAll(orders.where((order) => !_orders.any((known) => known.id == order.id)));
        _more = orders.length >= PangguaiClient.orderPage;
      });
    } on PangguaiException catch (error) {
      if (mounted) setState(() => _error = error.message);
    } catch (error, stack) {
      campusLog('[Pangguai] action=orders errorType=${error.runtimeType}\n$stack');
      if (mounted) setState(() => _error = '没读到订单，稍后再试');
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  Future<void> _open(PangguaiOrder order) async {
    await Navigator.of(context).push<void>(CampusPageRoute(builder: (_) => PangguaiOrderPage(service: widget.service, phone: widget.phone, orderId: order.id)));
    if (mounted) unawaited(_reload());
  }

  @override
  Widget build(BuildContext context) {
    final palette = CampusPalette.of(context);
    final secondary = TextStyle(color: palette.onSurfaceVariant);
    return Scaffold(
      appBar: AppBar(
        leading: IconButton(tooltip: '返回', onPressed: () => Navigator.pop(context), icon: const CampusIcon(CampusIcons.back)),
        title: const Text('订单'),
      ),
      body: CampusScrollFade(
        child: SafeArea(
          bottom: false,
          child: _orders.isEmpty && _error != null
              ? CampusLoadError(message: _error!, onRetry: () => unawaited(LifeHttpBrake.manualRetry(_next)))
              : _orders.isEmpty && _loading
              ? const Center(child: CampusLoading(label: '正在读取订单', network: true, remote: '胖乖生活'))
              : ListView(
                  padding: campusScrollPadding(context, const EdgeInsets.all(16)),
                  children: [
                    if (_orders.isEmpty) Center(child: Text('还没有订单', style: secondary)),
                    if (_orders.isNotEmpty)
                      CampusSurface(
                        padding: EdgeInsets.zero,
                        child: Column(
                          children: [
                            for (final order in _orders)
                              InkWell(
                                key: ValueKey(order.id),
                                onTap: () => unawaited(_open(order)),
                                child: Padding(
                                  padding: const EdgeInsets.symmetric(horizontal: 20, vertical: CampusGap.medium),
                                  child: Row(
                                    children: [
                                      Expanded(
                                        child: Column(
                                          crossAxisAlignment: CrossAxisAlignment.start,
                                          children: [
                                            Text(order.machine.isEmpty ? '设备订单' : order.machine, style: const TextStyle(fontSize: CampusFontSize.body)),
                                            DotSeparatedText(
                                              [
                                                widget.service.paymentPending(widget.phone, order.id) ? '付款待核对' : order.statusLabel,
                                                '¥${lifeYuan(order.price)}',
                                                if (order.createdAt case final at?) formatCampusRelative(at.toIso8601String()),
                                              ].join(' · '),
                                              style: secondary,
                                            ),
                                          ],
                                        ),
                                      ),
                                      const CampusIcon(CampusIcons.next),
                                    ],
                                  ),
                                ),
                              ),
                          ],
                        ),
                      ),
                    if (_error != null && _orders.isNotEmpty) ...[const SizedBox(height: CampusGap.medium), Text(_error!, style: TextStyle(color: palette.danger))],
                    if (_more && _orders.isNotEmpty) ...[
                      const SizedBox(height: CampusGap.medium),
                      Center(
                        child: OutlinedButton.icon(
                          onPressed: _loading ? null : () => unawaited(_error == null ? _next() : LifeHttpBrake.manualRetry(_next)),
                          icon: _loading ? null : const CampusIcon(CampusIcons.expand),
                          label: CampusBusyContent(busy: _loading, label: '加载更多', busyLabel: '读取中'),
                        ),
                      ),
                    ],
                  ],
                ),
        ),
      ),
    );
  }
}

// 使用中的剩余时间（11-28 用户选「秒级倒计时」，订单页与首页的进行中卡片都显示；胖乖没有剩余时间的接口）：按订单的预计结束时刻
// （精确到秒，付款时写成付款时刻加档位时长，运行中设备可能改写成真实结束时刻，页面重读订单时跟着换）与 now（胖乖服务器时间，PangguaiService.now）算，
// 在每个整秒走一次、只重画这一行；到 0 写「快好了」并停下，等订单状态变成已完成。
class PangguaiCountdown extends StatefulWidget {
  const PangguaiCountdown({super.key, required this.endsAt, required this.now, required this.builder});
  final DateTime endsAt;
  final DateTime Function() now;
  // left 是 pangguaiLeft 的写法（「还剩 2:31」或「快好了」）。
  final Widget Function(BuildContext context, String left) builder;
  @override
  State<PangguaiCountdown> createState() => _PangguaiCountdownState();
}

class _PangguaiCountdownState extends State<PangguaiCountdown> {
  Timer? _timer;

  @override
  void initState() {
    super.initState();
    _schedule();
  }

  @override
  void didUpdateWidget(PangguaiCountdown old) {
    super.didUpdateWidget(old);
    if (old.endsAt != widget.endsAt) _schedule();
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  Duration get _left => widget.endsAt.difference(widget.now());

  // 下一次在剩余时间跨过整秒的那一刻重画（显示向上取整到秒，跨过整秒才变）。
  void _schedule() {
    _timer?.cancel();
    final left = _left.inMilliseconds;
    if (left <= 0) return;
    final next = left % 1000;
    _timer = Timer(Duration(milliseconds: next == 0 ? 1000 : next), () {
      if (!mounted) return;
      setState(() {});
      _schedule();
    });
  }

  @override
  Widget build(BuildContext context) => widget.builder(context, pangguaiLeft(_left));
}
