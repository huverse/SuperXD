import 'dart:async';

import 'package:flutter/material.dart';
import 'package:url_launcher/url_launcher.dart';

import 'package:superxd/domain/campus_clock.dart';
import 'package:superxd/domain/campus_log.dart';
import 'package:superxd/theme/campus_glass_button.dart';
import 'package:superxd/theme/campus_glass_controls.dart';
import 'package:superxd/theme/campus_icons.dart';
import 'package:superxd/theme/campus_loading.dart';
import 'package:superxd/theme/campus_palette.dart';
import 'package:superxd/theme/campus_refresh.dart';
import 'package:superxd/theme/campus_surface.dart';
import 'package:superxd/theme/campus_tokens.dart';
import 'package:superxd/theme/dot_separated_text.dart';
import 'package:superxd/theme/scroll_edge_fade.dart';
import 'package:superxd/toolbox/life/life_http_brake.dart';
import 'package:superxd/toolbox/life/life_money.dart';
import 'package:superxd/toolbox/life/pangguai/pangguai_models.dart';
import 'package:superxd/toolbox/life/pangguai/pangguai_service.dart';

// 饮水机页（apwork.cn 码，扣水卡的钱，不走支付宝下单）：设备名与位置、选水种（每升多少钱，出不了的写「暂不可用」、虚线空心）、共享水卡时选哪张、所选水卡的余额；
// 「开始取水」锁机后人在机器上按闪着灯的按钮出水、再按停止（App 没有远程停止）。
// [人工决策-2026-12-01 13:12:02] 用户反馈提前点「好了」会丢掉取水状态、可用性不自动恢复，要求去掉手动结束、自动查询。
// 页面可见时单链路每 4 秒查状态/水种；每次打开、回前台、手动刷新或锁机最多查 10 分钟/150 轮，失败停止并给刷新。
// [人工决策-2026-12-01 13:38:31] 用户纠正多人共用场景：开启成功只提示，保留选择区、可返回；每轮更新所有水种，不让一条水路挡住其他水种。
// [人工决策-2026-12-01 13:53:57] 用户实测确认多人方案，要求去掉「返回首页」按钮、成功提示更醒目；改为操作处结果块，顶栏照常返回。
// [人工决策-2026-12-01 14:10:42] 用户纠正常驻提示：只短暂反馈，不能用完仍写已开启；最多4秒，结束/可用/换水种/再次操作即提前收起。
// 只暂存刚开启但尚未在扫描快照里体现的水种，下一次查到占用便交回扫描状态；编号可用时核对旧空闲快照，缺编号以最新扫描可用性为准。
// 结束不等于扣了费，过一会儿重读余额与用水记录（订单与余额都会晚一点才出来，一次查不到别急着再锁）。
// 余额不够时「充值」：选档后跳支付宝小程序（同官方网页），回来重读余额；余额涨了也不当成这一笔到账的凭据。
class PangguaiWaterPage extends StatefulWidget {
  const PangguaiWaterPage({super.key, required this.service, required this.phone, required this.hash, this.onClose});
  final PangguaiService service;
  final String phone;
  final String hash;
  final VoidCallback? onClose;
  @override
  State<PangguaiWaterPage> createState() => _PangguaiWaterPageState();
}

class _PangguaiWaterPageState extends State<PangguaiWaterPage> with WidgetsBindingObserver {
  PangguaiWater? _water;
  String? _error;
  String? _choiceId;
  String? _areaId;
  var _locking = false;
  String? _actionError;
  var _unsure = false;
  // 只在本页保存，最多每种水一条；首次新扫描确认后删除，不用于宣称停止或扣费。
  final _opening = <String, ({PangguaiWater water, PangguaiWaterChoice choice, String? workingId})>{};
  String? _openedName;
  String? _openedChoiceId;
  Timer? _openedHint;
  var _polls = 0;
  Timer? _poll;
  Future<void>? _refreshing;
  var _manualRefresh = false;
  var _foreground = true, _visible = true, _watching = true;
  DateTime? _watchUntil;
  var _recordReads = 0, _recordsIn = 0;
  List<PangguaiWaterRecord>? _records;
  // 充值：点了「充值」才读档位。
  var _rechargeOpen = false;
  List<PangguaiRechargeTier>? _tiers;
  PangguaiRechargeTarget? _target;
  PangguaiRechargeTier? _tier;
  var _recharging = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    unawaited(_load());
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _poll?.cancel();
    _openedHint?.cancel();
    widget.onClose?.call();
    super.dispose();
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final visible = ModalRoute.isCurrentOf(context) ?? true;
    if (_visible == visible) return;
    _visible = visible;
    if (!visible) {
      _poll?.cancel();
      _clearOpenedHint();
    } else if (_foreground) {
      WidgetsBinding.instance.addPostFrameCallback((_) { if (mounted && _active) unawaited(_load()); });
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    _foreground = state == AppLifecycleState.resumed;
    if (!_foreground) {
      _poll?.cancel();
      setState(_clearOpenedHint);
    } else if (_visible) {
      unawaited(_load());
    }
  }

  bool get _active => mounted && _foreground && _visible;

  void _beginWatch() {
    _watching = true;
    _polls = 0;
    _watchUntil = widget.service.now().add(const Duration(minutes: 10));
  }

  Future<void> _load() async {
    _beginWatch();
    setState(() => _manualRefresh = true);
    try {
      await _refresh(records: true);
    } finally {
      if (mounted) setState(() => _manualRefresh = false);
    }
  }

  // 手动刷新、定时查询与回前台共用一条在途请求，锁机期间不插入扫描或改写会话。
  Future<void> _refresh({bool records = false}) {
    if (_refreshing case final pending?) return pending;
    if (!_active || _locking || _recharging) return Future.value();
    _poll?.cancel();
    final pending = _refreshCycle(records: records);
    _refreshing = pending;
    return pending.whenComplete(() {
      if (identical(_refreshing, pending)) _refreshing = null;
      if (_active) _schedule();
    });
  }

  void _applyWater(PangguaiWater water) {
    _water = water;
    // 已选水种暂不可用时保留选择，不悄悄改成开水；按钮按最新可用性禁用。
    if (!water.choices.any((choice) => choice.id == _choiceId)) {
      final available = water.choices.where((choice) => choice.available);
      _choiceId = (available.where((choice) => choice.name.contains('常温')).firstOrNull ?? available.firstOrNull)?.id;
    }
    if (!water.cards.any((card) => card.areaId == _areaId)) _areaId = water.cards.firstOrNull?.areaId;
  }

  void _clearOpenedHint() {
    _openedHint?.cancel();
    _openedName = null;
    _openedChoiceId = null;
  }

  Future<void> _refreshCycle({required bool records}) async {
    try {
      if (!_active) return;
      // 只有首次打开登记最近使用；轮询不反复写本机文件，也不重排最近使用列表。
      final water = _water == null
          ? await widget.service.water(widget.phone, widget.hash)
          : await widget.service.run(widget.phone, (token) => widget.service.client.water(token, widget.hash));
      if (!_active) return;
      if (_water?.choices.any((old) => !old.available && water.choices.any((fresh) => fresh.id == old.id && fresh.available)) ?? false) {
        _recordReads = 3;
        _recordsIn = 3;
      }
      setState(() {
        if (_openedChoiceId case final id?) {
          final wasBusy = _water?.choices.any((choice) => choice.id == id && !choice.available) ?? false;
          final ready = water.choices.any((choice) => choice.id == id && choice.available);
          if (wasBusy && ready) _clearOpenedHint();
        }
        _applyWater(water);
        _error = null;
      });
      // 总是先把所有水种的新状态画出来。只为尚未体现的刚开启水种核对一次编号，其他水路不等它。
      for (final id in _opening.keys.toList()) {
        final run = _opening[id]!;
        final choice = water.choices.where((choice) => choice.id == id).firstOrNull;
        if (choice == null || !choice.available || run.workingId == null) {
          setState(() {
            _opening.remove(id);
            if (_openedChoiceId == id && (choice == null || (choice.available && run.workingId == null))) _clearOpenedHint();
          });
          continue;
        }
        final state = await widget.service.run(widget.phone, (token) => widget.service.client.waterStatus(token, run.water, run.choice, run.workingId!));
        if (!_active) return;
        if (state == 3 || state == 5) {
          setState(() {
            _opening.remove(id);
            if (_openedChoiceId == id) _clearOpenedHint();
          });
        }
      }
      if (_recordReads > 0) _recordsIn--;
      if (records || (_recordReads > 0 && _recordsIn <= 0)) {
        await _loadRecords();
        if (_recordReads > 0) { _recordReads--; _recordsIn = 2; }
      }
    } on PangguaiException catch (error) {
      if (_active) setState(() { _error = error.message; _watching = false; });
    } catch (error, stack) {
      campusLog('[Pangguai] action=water_status errorType=${error.runtimeType}\n$stack');
      if (_active) setState(() { _error = '没更新到饮水机状态，请刷新'; _watching = false; });
    }
  }

  Future<void> _loadRecords() async {
    try {
      final records = await widget.service.run(widget.phone, (token) => widget.service.client.waterRecords(token));
      if (mounted) setState(() => _records = records);
    } catch (error, stack) {
      campusLog('[Pangguai] action=water_records errorType=${error.runtimeType}\n$stack');
    }
  }

  Future<void> _unlock() async {
    final choiceId = _choiceId, areaId = _areaId;
    if (choiceId == null || areaId == null || _locking || _recharging || _opening.containsKey(choiceId)) return;
    _poll?.cancel();
    setState(() {
      _locking = true;
      _clearOpenedHint();
      _actionError = null;
      _unsure = false;
    });
    try {
      await _refreshing;
      if (!_active) return;
      final run = await widget.service.unlock(widget.phone, widget.hash, choiceId: choiceId, areaId: areaId);
      if (!mounted) return;
      setState(() {
        _opening[run.choice.id] = run;
        _openedName = run.choice.name;
        _openedChoiceId = run.choice.id;
        _water = run.water;
        _error = null;
        _recordReads = 3;
        _recordsIn = 2;
        _beginWatch();
      });
      _openedHint = Timer(const Duration(seconds: 4), () {
        if (mounted) setState(_clearOpenedHint);
      });

    } on PangguaiException catch (error) {
      if (mounted) {
        setState(() {
          _actionError = error.message;
          _unsure = error.failure == PangguaiFailure.unsure;
        });
      }
    } catch (error, stack) {
      campusLog('[Pangguai] action=unlock errorType=${error.runtimeType}\n$stack');
      if (mounted) setState(() => _actionError = '没锁上饮水机，稍后再试');
    } finally {
      if (mounted) {
        setState(() => _locking = false);
        _schedule();
      }
    }
  }

  void _schedule() {
    _poll?.cancel();
    if (!_active || !_watching || _locking || _recharging) return;
    if (_polls >= 150 || (_watchUntil != null && !widget.service.now().isBefore(_watchUntil!))) {
      setState(() { _watching = false; _error = '自动更新已暂停，请刷新状态'; });
      return;
    }
    _poll = Timer(const Duration(seconds: 4), () {
      if (_watchUntil != null && !widget.service.now().isBefore(_watchUntil!)) { _schedule(); return; }
      _polls++;
      unawaited(_refresh());
    });
  }

  Future<void> _openRecharge() async {
    final water = _water;
    if (water == null || _rechargeOpen || _locking || _recharging) return;
    setState(() {
      _rechargeOpen = true;
      _tiers = null;
      _actionError = null;
    });
    try {
      final tiers = await widget.service.client.rechargeTiers(water);
      if (mounted) {
        setState(() {
          _target = water.rechargeTarget;
          _tiers = tiers;
          _tier = tiers.firstOrNull;
        });
      }
    } on PangguaiException catch (error) {
      if (mounted) {
        setState(() {
          _rechargeOpen = false;
          _actionError = error.message;
        });
      }
    } catch (error, stack) {
      campusLog('[Pangguai] action=recharge_tiers errorType=${error.runtimeType}\n$stack');
      if (mounted) {
        setState(() {
          _rechargeOpen = false;
          _actionError = '没读到充值档位，稍后再试';
        });
      }
    }
  }

  // 轮询可替换 _water。以用户选档时的商户、区域和账号为准，同一档位编号也可能变价或变更赠额。
  Future<void> _recharge(PangguaiRechargeTier selected) async {
    if (!_active || !_rechargeOpen || _locking || _recharging || _tier != selected) return;
    _poll?.cancel();
    setState(() {
      _recharging = true;
      _actionError = null;
    });
    try {
      await _refreshing;
      if (!_active) return;
      final water = await widget.service.water(widget.phone, widget.hash);
      if (!_active) return;
      final target = water.rechargeTarget;
      final tiers = await widget.service.client.rechargeTiers(water);
      if (!_active) return;
      if (target == null || target != _target || !tiers.contains(selected)) {
        setState(() {
          _applyWater(water);
          _target = target;
          _rechargeOpen = target != null;
          _tiers = tiers;
          _tier = null;
          _actionError = target == null || tiers.isEmpty ? '当前水卡暂时不能充值' : '充值信息已变化，请重新选择档位';
        });
        return;
      }
      final uri = pangguaiRechargeUri(session: water.session, merchantId: target.merchant, merchantAreaId: target.area, tierId: selected.id, phone: widget.phone);
      final opened = await launchUrl(uri, mode: LaunchMode.externalApplication);
      campusLog('[Pangguai] action=recharge_open opened=$opened');
      if (!opened) {
        throw const PangguaiException(PangguaiFailure.rejected, '没打开支付宝，装好支付宝再试');
      }
      if (mounted) setState(() => _rechargeOpen = false);
    } on PangguaiException catch (error) {
      if (mounted) setState(() => _actionError = error.message);
    } catch (error, stack) {
      campusLog('[Pangguai] action=recharge errorType=${error.runtimeType}\n$stack');
      if (mounted) setState(() => _actionError = '没打开支付宝，稍后再试');
    } finally {
      if (mounted) { setState(() => _recharging = false); _schedule(); }
    }
  }

  @override
  Widget build(BuildContext context) {
    final water = _water;
    return Scaffold(
      appBar: AppBar(
        leading: IconButton(tooltip: '返回', onPressed: () => Navigator.pop(context), icon: const CampusIcon(CampusIcons.back)),
        title: const Text('饮水机'),
      ),
      body: CampusScrollFade(
        child: SafeArea(
          bottom: false,
          child: water == null
              ? (_error == null ? const Center(child: CampusLoading(label: '正在读取饮水机', network: true, remote: '胖乖生活')) : CampusLoadError(message: _error!, onRetry: () => unawaited(LifeHttpBrake.manualRetry(_load))))
              : CustomScrollView(
                  physics: const AlwaysScrollableScrollPhysics(),
                  slivers: [
                    CampusRefreshControl(onRefresh: () => LifeHttpBrake.manualRetry(_load)),
                    SliverPadding(
                      padding: campusScrollPadding(context, const EdgeInsets.all(16)),
                      sliver: SliverList.list(
                        children: [
                          _header(context, water),
                          if (_error != null) ...[
                            const SizedBox(height: CampusGap.medium),
                            Text(_error!, style: TextStyle(color: CampusPalette.of(context).onSurfaceVariant)),
                            OutlinedButton(
                              onPressed: _manualRefresh ? null : () => unawaited(LifeHttpBrake.manualRetry(_load)),
                              child: CampusBusyContent(busy: _manualRefresh, label: '刷新状态', busyLabel: '正在更新', icon: const CampusIcon(CampusIcons.sync)),
                            ),
                          ],
                          const SizedBox(height: CampusGap.large),
                          _choices(context, water),
                          if (_records case final records? when records.isNotEmpty) ...[const SizedBox(height: CampusGap.large), _recordList(context, records)],
                        ],
                      ),
                    ),
                  ],
                ),
        ),
      ),
    );
  }

  Widget _header(BuildContext context, PangguaiWater water) {
    final palette = CampusPalette.of(context);
    return CampusSurface(
      padding: const EdgeInsets.all(20),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              CampusIcon(CampusIcons.water, size: 28, color: palette.primary),
              const SizedBox(width: CampusGap.large),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(water.name.isEmpty ? '饮水机' : water.name, style: Theme.of(context).textTheme.titleMedium),
                    if (water.place.isNotEmpty) Text(water.place, style: TextStyle(color: palette.onSurfaceVariant)),
                  ],
                ),
              ),
            ],
          ),
          if (water.unusable case final reason?) ...[const SizedBox(height: CampusGap.large), Text(reason, style: TextStyle(color: palette.danger))],
        ],
      ),
    );
  }

  bool _available(PangguaiWaterChoice choice) => choice.available && !_opening.containsKey(choice.id);

  Widget _choices(BuildContext context, PangguaiWater water) {
    final palette = CampusPalette.of(context);
    final secondary = TextStyle(color: palette.onSurfaceVariant);
    final card = water.cards.where((each) => each.areaId == _areaId).firstOrNull;
    final short = card != null && card.balance < water.minimum;
    final selectedAvailable = water.choices.any((choice) => choice.id == _choiceId && _available(choice));
    final error = _actionError;
    return CampusSurface(
      padding: const EdgeInsets.all(20),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text('水', style: secondary),
          const SizedBox(height: CampusGap.small),
          Wrap(
            spacing: CampusGap.small,
            runSpacing: CampusGap.small,
            children: [
              for (final choice in water.choices)
                CampusGlassChip(
                  key: ValueKey(choice.id),
                  label: _opening.containsKey(choice.id) ? '${choice.name} 已开启' : choice.available ? '${choice.name} ¥${lifeYuan(choice.rate)}/升' : '${choice.name} 暂不可用',
                  selected: choice.id == _choiceId,
                  unavailable: !_available(choice),
                  onSelected: _locking ? null : (_) => setState(() { _choiceId = choice.id; _clearOpenedHint(); }),
                ),
            ],
          ),
          if (water.cards.length > 1) ...[
            const SizedBox(height: CampusGap.large),
            Text('水卡', style: secondary),
            const SizedBox(height: CampusGap.small),
            Wrap(
              spacing: CampusGap.small,
              runSpacing: CampusGap.small,
              children: [
                for (final each in water.cards)
                  CampusGlassChip(key: ValueKey(each.areaId), label: each.name.isEmpty ? '水卡' : each.name, selected: each.areaId == _areaId, onSelected: _locking ? null : (_) => setState(() => _areaId = each.areaId)),
              ],
            ),
          ],
          if (card != null) ...[
            const SizedBox(height: CampusGap.large),
            Text('水卡余额', style: secondary),
            Text('¥${lifeYuan(card.balance)}', style: const TextStyle(fontSize: CampusFontSize.headline, fontWeight: FontWeight.w600)),
            if (short) Text('不到 ¥${lifeYuan(water.minimum)}，先充值', style: secondary),
          ],
          if (_openedName case final name?) ...[
            const SizedBox(height: CampusGap.medium),
            Semantics(
              key: const ValueKey('water-opened'),
              liveRegion: true,
              child: Container(
                padding: const EdgeInsets.all(CampusGap.medium),
                decoration: BoxDecoration(
                  color: palette.onSurface.withValues(alpha: .06),
                  border: Border.all(color: palette.onSurface.withValues(alpha: .2)),
                  borderRadius: BorderRadius.circular(16),
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(children: [
                      CampusIcon(CampusIcons.check, color: palette.onSurface),
                      const SizedBox(width: CampusGap.small),
                      Expanded(child: Text('$name已开启', style: Theme.of(context).textTheme.titleMedium?.copyWith(fontWeight: FontWeight.w600))),
                    ]),
                    const SizedBox(height: CampusGap.small),
                    Text('按机器上闪灯的按钮出水，再按一次停止', style: secondary),
                  ],
                ),
              ),
            ),
          ],
          const SizedBox(height: CampusGap.large),
          FilledButton(
            style: campusProminent,
            onPressed: water.unusable == null && !short && selectedAvailable && card != null && !_locking && !_recharging ? () => unawaited(_actionError != null && !_unsure ? LifeHttpBrake.manualRetry(_unlock) : _unlock()) : null,
            child: CampusBusyContent(busy: _locking, label: '开始取水', busyLabel: '正在锁机', icon: const CampusIcon(CampusIcons.water)),
          ),
          if (error != null) ...[const SizedBox(height: CampusGap.medium), Text(error, style: TextStyle(color: palette.danger))],
          if (_unsure) ...[
            const SizedBox(height: CampusGap.small),
            Align(child: OutlinedButton.icon(onPressed: () => unawaited(LifeHttpBrake.manualRetry(_loadRecords)), icon: const CampusIcon(CampusIcons.orders), label: const Text('看用水记录'))),
          ],
          if (water.rechargeTarget != null) ...[
            const SizedBox(height: CampusGap.small),
            if (!_rechargeOpen)
              OutlinedButton.icon(onPressed: _locking ? null : () => unawaited(_actionError == null ? _openRecharge() : LifeHttpBrake.manualRetry(_openRecharge)), icon: const CampusIcon(CampusIcons.wallet), label: const Text('充值'))
            else
              _rechargePanel(context),
          ],
        ],
      ),
    );
  }

  Widget _rechargePanel(BuildContext context) {
    final tiers = _tiers;
    if (tiers == null) return const CampusLoading(label: '正在读取充值档位', inline: true, network: true, remote: 'apwork');
    final secondary = TextStyle(color: CampusPalette.of(context).onSurfaceVariant);
    if (tiers.isEmpty) return Text('这台饮水机不能在这里充值，请在胖乖生活 App 里充', style: secondary);
    final tier = _tier;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        const SizedBox(height: CampusGap.small),
        Text('充值', style: secondary),
        const SizedBox(height: CampusGap.small),
        Wrap(
          spacing: CampusGap.small,
          runSpacing: CampusGap.small,
          children: [
            for (final each in tiers)
              CampusGlassChip(
                key: ValueKey(each.id),
                label: each.gift > 0 ? '¥${lifeYuan(each.amount)} 送 ¥${lifeYuan(each.gift)}' : '¥${lifeYuan(each.amount)}',
                selected: each == tier,
                onSelected: _recharging ? null : (_) {
                  if (_recharging || _tiers != tiers) return;
                  setState(() {
                    _tier = each;
                    if (tier == null) _actionError = null;
                  });
                },
              ),
          ],
        ),
        const SizedBox(height: CampusGap.medium),
        FilledButton(
          onPressed: tier == null || _locking || _recharging
              ? null
              : () => unawaited(_actionError == null ? _recharge(tier) : LifeHttpBrake.manualRetry(() => _recharge(tier))),
          child: CampusBusyContent(busy: _recharging, label: tier == null ? '去支付宝充值' : '去支付宝充 ¥${lifeYuan(tier.amount)}', busyLabel: '正在打开支付宝', icon: const CampusIcon(CampusIcons.wallet)),
        ),
      ],
    );
  }

  Widget _recordList(BuildContext context, List<PangguaiWaterRecord> records) {
    final secondary = TextStyle(color: CampusPalette.of(context).onSurfaceVariant);
    return CampusSurface(
      padding: const EdgeInsets.all(20),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text('用水记录', style: secondary),
          for (final record in records.take(5))
            Padding(
              key: ValueKey(record.number),
              padding: const EdgeInsets.only(top: CampusGap.small),
              child: Row(
                children: [
                  Expanded(child: DotSeparatedText([if (record.at case final at?) formatCampusRelative(at.toIso8601String()), if (record.device.isNotEmpty) '设备 ${record.device}'].join(' · '))),
                  Text('¥${lifeYuan(record.price)}'),
                ],
              ),
            ),
        ],
      ),
    );
  }
}
