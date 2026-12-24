import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart' show visibleForTesting;

import 'package:superxd/domain/campus_log.dart';
import 'package:superxd/toolbox/life/life_alipay.dart';
import 'package:superxd/toolbox/life/pangguai/pangguai_captcha.dart';
import 'package:superxd/toolbox/life/pangguai/pangguai_client.dart';
import 'package:superxd/toolbox/life/pangguai/pangguai_devices.dart';
import 'package:superxd/toolbox/life/pangguai/pangguai_location.dart';
import 'package:superxd/toolbox/life/pangguai/pangguai_models.dart';
import 'package:superxd/toolbox/life/pangguai/pangguai_vault.dart';
import 'package:superxd/toolbox/toolbox_models.dart';
import 'package:superxd/toolbox/toolbox_module.dart';

// [人工决策-2026-11-27 23:34:29] 生活的第二个子模块胖乖生活（com.qiekj.user 1.148.0；资料是用户 11-27 转交的另一个 AI 的移交包 v2.3，仓库外，
// ~/Projects/SelfProjects/API/shenghuo/pangguai）：登录 → 扫码或按附近门店查看设备 → 打开设备 → 有档位的选档、没有的直接下一步 → 下单 → 支付宝付款 → 使用，
// 品类是洗衣机（含洗鞋、烘干）、吹风机与饮水机；饮水机是用户说的「现有的」（扫 apwork.cn 码的那种），原生的先用后付（饮水机、淋浴）以后再说。
// 用户 11-27 晚四项选择：按 v2.3 从头写（没选「以已关闭的 #370 为底改」）；饮水机走原生接口（选水种与水卡、锁机后在机器上按键出水、查状态与用水记录、
// 余额不够时跳支付宝小程序充值，没选「打开胖乖自己的网页」）；登录要人机验证时接易盾原生 SDK（没选「内嵌网页跑易盾」「先不做」）；
// 定位自己写系统定位（安卓 LocationManager、iOS CoreLocation，没选 geolocator 插件（安卓带谷歌闭源库）与「不定位」）。
// 其余照上一轮：多账号切换、第一版不用券与积分（试算不带优惠、饮水不用积分抵扣）、付款只接支付宝；碰真钱，照 domain/feature_flags.dart 的规矩登记开关 toolbox.life.pangguai、默认关，先点名给开发者测。
// 沿用快递、住理的立场接受公开仓库接胖乖私有接口的风险；v2.3 没实测过的接口（退款、绑卡、免密、蓝牙、原生先用后付）不接。
//
// 服务：持有账号的安全存储、本机的最近使用、客户端、支付宝、定位与人机验证，没有业务库（订单、余额与用水记录即查即用，不落盘）。
class PangguaiService implements ToolboxService {
  PangguaiService({required this.vault, required this.devices, PangguaiClient? client, LifeAlipay? alipay, PangguaiLocator? locator, PangguaiCaptcha? captcha})
    : client = client ?? PangguaiClient(),
      alipay = alipay ?? TobiasLifeAlipay(),
      locator = locator ?? ChannelPangguaiLocator(),
      captcha = captcha ?? ChannelPangguaiCaptcha();
  final PangguaiVault vault;
  final PangguaiDeviceStore devices;
  final PangguaiClient client;
  final LifeAlipay alipay;
  final PangguaiLocator locator;
  final PangguaiCaptcha captcha;

  final _payments = <String, _Payments>{};
  static const _unconfirmed = PangguaiException(PangguaiFailure.unsure, '请先核对付款结果');

  _Payments _account(String phone) => _payments.putIfAbsent(phone, _Payments.new);

  PangguaiPlacement? placement(String phone, String goodsId) => _payments[phone]?.devices[goodsId];

  PangguaiOrder? pendingOrder(String phone, String orderId) => _payments[phone]?.pending[orderId];

  bool paymentPending(String phone, String orderId) => pendingOrder(phone, orderId) != null;

  @visibleForTesting
  int deferredCount(String phone) => _payments[phone]?._deferred.length ?? 0;

  @visibleForTesting
  int pendingCount(String phone) => _payments[phone]?.pending.length ?? 0;

  // 发起页可能已经销毁。重进时接回同一次取消，隐藏后也能显示已确认的结果。
  Future<PangguaiOrder?>? cancellation(String phone, String orderId) => _payments[phone]?.cancelling[orderId]?.future;

  bool beginPayment(String phone, PangguaiOrder order) {
    final account = _payments[phone];
    if (account == null || account.busy(order.id) || !account.canPay(order)) return false;
    account.hold(order.id);
    return true;
  }

  Future<PangguaiOrder> readOrder(String phone, String orderId, {PangguaiOrder? displayed}) =>
      run(phone, (token) => _readOrder(phone, token, orderId, displayed: displayed));

  Future<PangguaiOrder> _readOrder(String phone, String token, String id, {PangguaiOrder? displayed}) async {
    final account = _account(phone);
    if (displayed != null && displayed.id != id) throw _unconfirmed;
    final PangguaiOrder order;
    try {
      order = await client.order(token, id);
    } on PangguaiException catch (error) {
      if (error.failure == PangguaiFailure.invalidResponse) account.hold(id, displayed: displayed);
      rethrow;
    }
    if (_payments[phone] != account) throw _unconfirmed;
    // 同一页面还在显示的原单，不能因为服务最近查看的记录被淘汰就丢掉核对依据。
    final checked = account.reconcile(order, displayed: displayed);
    if (!checked.samePayment(order)) throw _unconfirmed;
    return checked;
  }

  void _requirePayable(String phone, PangguaiOrder order, {bool cancelling = false}) {
    if (paymentPending(phone, order.id) || (!order.payable && order.payment == PangguaiPayment.unknown)) {
      throw _unconfirmed;
    }
    if (order.cancelled) throw PangguaiException(PangguaiFailure.rejected, cancelling ? '这一单已经取消了' : '这一单已取消，重新下单吧');
    if (!order.payable) throw PangguaiException(PangguaiFailure.rejected, cancelling ? '付过的单不能在这里取消' : '这一单已经付过了');
  }

  // 按胖乖服务器时间算的「现在」（UTC，偏差取自最近一条回复）：使用中的倒计时用它。
  DateTime now() => client.now();

  // 子模块 id：路由（/toolbox/life/pangguai）、服务与开关共用，发出后不改。
  static const serviceId = 'life.pangguai';

  static Future<PangguaiService> open(ToolboxServiceContext context) async =>
      PangguaiService(vault: SecurePangguaiVault(), devices: PangguaiDeviceStore.file(File('${context.base.path}/pangguai_devices.json')));

  Future<PangguaiVaultState> state() => vault.load();

  // 胖乖要人机验证时先过易盾（用户关掉了抛 cancelled），过了把结果交给胖乖核对。发验证码与登录前都问一次（同官方 App）。
  Future<void> _human(String phone, {required bool dark}) async {
    if (!await client.needsCaptcha(phone)) return;
    final validate = await captcha.verify(dark: dark);
    if (validate == null) throw const PangguaiException(PangguaiFailure.cancelled, '没有完成人机验证');
    await client.checkCaptcha(phone, validate);
  }

  Future<void> sendCode(String phone, {required bool dark}) async {
    await _human(phone, dark: dark);
    await client.sendCode(phone);
  }

  // 登录（也用来加账号、重新登录）：成功后才记下凭据并设为当前账号，同一手机号只记一份，最多 pangguaiAccountLimit 个。
  Future<PangguaiAccount> signIn(String phone, String code, {required bool dark}) async {
    await _human(phone, dark: dark);
    final token = await client.login(phone, code);
    final account = await client.account(token);
    final state = await vault.load();
    final accounts = [PangguaiCredential(phone: phone, token: token, name: account.name), ...state.accounts.where((known) => known.phone != phone)].take(pangguaiAccountLimit).toList();
    await vault.save(PangguaiVaultState(accounts: accounts, active: phone));
    _payments.removeWhere((phone, _) => !accounts.any((account) => account.phone == phone));
    return account;
  }

  Future<void> switchTo(String phone) async {
    final state = await vault.load();
    if (state.accounts.any((account) => account.phone == phone)) await vault.save(PangguaiVaultState(accounts: state.accounts, active: phone));
  }

  // 退出这个账号：本机删掉它的凭据（胖乖那边的账号与订单不动），当前账号换成剩下的第一个。
  Future<void> signOut(String phone) async {
    final state = await vault.load();
    final accounts = [for (final account in state.accounts) if (account.phone != phone) account];
    await vault.save(PangguaiVaultState(accounts: accounts, active: state.active == phone ? accounts.firstOrNull?.phone : state.active));
    _payments.remove(phone);
  }

  // 带着这个账号的凭据做一次请求。凭据失效（业务码 2）原样抛 notSignedIn：胖乖登录要短信验证码，没法在后台重登，页面请用户重新登录。
  Future<T> run<T>(String phone, Future<T> Function(String token) action) async {
    final credential = (await vault.load()).accounts.where((account) => account.phone == phone).firstOrNull;
    if (credential == null) throw const PangguaiException(PangguaiFailure.notSignedIn, '请先登录');
    return action(credential.token);
  }

  // 进行中的订单（首页用）：订单第一页里使用中的，加上 payWindow 内新建、还没付的（胖乖不给没付的单关单时刻，太久的不再提）。
  static const payWindow = Duration(minutes: 10);

  Future<List<PangguaiOrder>> orderPage(String phone, {int page = 1}) => run(phone, (token) async {
    final account = _account(phone);
    final result = await client.orders(token, page: page);
    if (_payments[phone] != account) throw _unconfirmed;
    return account.reconcileBatch(result.orders);
  });

  Future<List<PangguaiOrder>> ongoing(String phone, {DateTime? now}) async {
    final orders = await orderPage(phone);
    // 下单时刻是胖乖服务器的时间，按校正过的「现在」比（这一条回复刚校正过）。
    final moment = (now ?? client.now()).toUtc();
    final seen = <String>{};
    return [
      for (final order in orders)
        if (seen.add(order.id) && (order.running || (order.payable && order.createdAt != null && moment.difference(order.createdAt!) < payWindow))) order,
    ];
  }

  // 打开一台先付后用的设备：详情与档位（暂不可用的档位也带上，页面标出来，不藏），记进最近使用。
  Future<({PangguaiDevice device, List<PangguaiSku> skus})> inspect(String phone, String goodsId) => run(phone, (token) async {
    final result = await _deviceAndSkus(token, goodsId);
    await _remember(phone, PangguaiDeviceEntry(water: false, id: goodsId, name: result.device.name, place: result.device.orgName, category: result.device.category));
    return result;
  });

  // 详情与档位一起取（请求策略见 life_http_brake.dart）：设备不能用时不要档位，它的结果与错误都不管，原因照详情写。
  Future<({PangguaiDevice device, List<PangguaiSku> skus})> _deviceAndSkus(String token, String goodsId) async {
    // 档位的错误一发出就接住：详情先失败、或设备不能用而用不上它时，它的错误不成为没人处理的异步错误。
    final pending = client.skus(token, goodsId).then<Object>((skus) => skus, onError: (Object error, StackTrace stack) => AsyncError(error, stack));
    final device = await client.device(token, goodsId);
    if (device.unusable != null) return (device: device, skus: const <PangguaiSku>[]);
    final skus = await pending;
    if (skus is AsyncError) Error.throwWithStackTrace(skus.error, skus.stackTrace);
    return (device: device, skus: skus as List<PangguaiSku>);
  }

  // 选好档位后试算实付（页面上显示的价）。
  Future<int> quote(String phone, PangguaiDevice device, PangguaiSku sku, int? minutes) => run(phone, (token) => client.preview(token, pangguaiItems(device, sku, minutes)));

  // [人工决策-2026-11-28 21:26:48] 打开设备页就先读一次位置（用户看了诊断包 NNK5V9VD 后选「打开设备页就先读」，没选「选好档位时才读」与「保持下单时才读」）：
  // 点「下单」后最慢的是现取定位（那份包里 1.9 秒，室内可能更久）。只在已经允许过位置时读、不弹授权；读到的照旧在定位端口里留 5 分钟，下单时才发给胖乖。
  // 隐私政策修订 17 起写明打开设备时读一次。
  Future<PangguaiPosition>? _warming;

  Future<void> warmLocation() async {
    final warming = _warming = locator.current(ask: false);
    try {
      await warming;
    } on PangguaiLocationException catch (error) {
      // 没给过权限、定位关着或这一会儿取不到：下单时照常再问。
      campusLog('[Pangguai] action=warm_location problem=${error.problem.name}');
    } finally {
      if (identical(_warming, warming)) _warming = null;
    }
  }

  // [人工决策-2026-12-24 17:20:00] 仅本次扫码进入的设备取不到位置时可留空坐标，由胖乖决定是否受理。
  // 先取位置（打开设备时的预读还没回来就等它），从门店或最近使用进入仍需定位成功。
  // 再一起重取详情与档位（同一个凭据，不沿用打开页面时取的），都到了再依次试算、下单（同移交包实测成功的顺序：试算在详情与档位之后、下单紧跟试算）；
  // 试算的实付和页面上的价（expected）不一样时不下单、抛 PangguaiPriceChanged；零元的单不在这里下（可能直接启动）。回订单号。
  // quotedItems 是页面按刚才的详情与档位算出的 items（试算过的那份）：试算与重取详情、档位一起发（11-28 夜用户要再快一些，少等一个来回）；
  // 详情回来后按新的算出的 items 和它不一样（档位或时长变了），就按新的再试算一次，下单用的永远是按刚取的详情算的那份。下单请求照旧等这三个都核对过才发。
  Future<String> place(String phone, {required String goodsId, required String skuId, int? minutes, required int expected, String? quotedItems, bool scanned = false}) async {
    final account = _account(phone);
    if (account.devices.containsKey(goodsId)) throw const PangguaiException(PangguaiFailure.unsure, '这台设备已有下单记录，请先看订单');
    final placement = account.devices[goodsId] = PangguaiPlacement();
    var submitted = false;
    try {
      final position = await _position(scanned: scanned);
      return await run(phone, (token) async {
        final (:device, :items) = await _prepare(token, goodsId, skuId, minutes, expected, quotedItems);
        if (_payments[phone] != account) throw const PangguaiException(PangguaiFailure.notSignedIn, '请先登录');
        submitted = true;
        final orderId = await client.create(token, items, (
          category: device.category,
          imei: device.imei,
          latitude: position?.latitude.toStringAsFixed(6) ?? '',
          longitude: position?.longitude.toStringAsFixed(6) ?? '',
        ));
        // [人工决策-2026-12-22 21:29:02] 已知订单即使先在列表取消或完成，也不能据迟到的建单回复认领。
        // 保留无号占位，只让用户看订单列表，不能跳去自动付款。
        if (_payments[phone] != account || !account.bindPlacement(goodsId, orderId)) throw _unconfirmed;
        campusLog('[Pangguai] action=order_created category=${device.category}');
        return orderId;
      });
    } on PangguaiException catch (error) {
      if (error.failure == PangguaiFailure.rejected || error.failure == PangguaiFailure.blocked || error.failure == PangguaiFailure.notSignedIn) submitted = false;
      rethrow;
    } finally {
      // 未提交或明确拒绝才开放重试。其余失败可能已经建单，设备页销毁也要保留。
      if (!submitted) account.devices.remove(goodsId);
      placement._settled.complete();
    }
  }

  Future<PangguaiPosition?> _position({required bool scanned}) async {
    if (_warming case final warming?) {
      try {
        return await warming;
      } on PangguaiLocationException catch (error) {
        // 扫码后已在等定位，超时或系统未开启时不再等第二次。尚未授权则照常询问。
        if (scanned && error.problem != PangguaiLocationProblem.denied) return null;
      }
    }
    try {
      return await locator.current(ask: true);
    } on PangguaiLocationException catch (error) {
      if (!scanned) rethrow;
      campusLog('[Pangguai] action=order_without_location problem=${error.problem.name}');
      return null;
    }
  }

  Future<({PangguaiDevice device, String items})> _prepare(String token, String goodsId, String skuId, int? minutes, int expected, String? quotedItems) async {
    // 先发的试算一发出就接住错误（详情先失败、或 items 变了用不上它时，不成为没人处理的异步错误）。
    final early = quotedItems == null ? null : client.preview(token, quotedItems).then<Object>((price) => price, onError: (Object error, StackTrace stack) => AsyncError(error, stack));
    final (:device, :skus) = await _deviceAndSkus(token, goodsId);
    if (device.unusable case final reason?) throw PangguaiException(PangguaiFailure.rejected, reason);
    final sku = skus.where((each) => each.id == skuId && each.available).firstOrNull;
    if (sku == null) throw const PangguaiException(PangguaiFailure.rejected, '这个档位现在选不了，换一个');
    final items = pangguaiItems(device, sku, minutes);
    final quoted = early != null && items == quotedItems ? await early : null;
    if (quoted is AsyncError) Error.throwWithStackTrace(quoted.error, quoted.stackTrace);
    final price = quoted as int? ?? await client.preview(token, items);
    if (price != expected) throw PangguaiPriceChanged(price);
    if (price <= 0) throw const PangguaiException(PangguaiFailure.rejected, '这一单请在胖乖生活 App 里下');
    return (device: device, items: items);
  }

  // 付款前：核对订单（还没付、金额和页面上的一样），收银台有能用的支付宝渠道，再拿支付串。
  // fresh 是订单页刚读到的那份，未传时由服务自己重查。
  Future<String> prepay(String phone, String orderId, {required int expected, PangguaiOrder? fresh}) async {
    final account = _account(phone);
    if (account.busy(orderId)) throw _unconfirmed;
    account.preparing.add(orderId);
    try {
      return await run(phone, (token) async {
        if (_payments[phone] != account) throw _unconfirmed;
        if (fresh != null && fresh.id != orderId) {
          account.hold(orderId);
          throw _unconfirmed;
        }
        final order = fresh ?? await _readOrder(phone, token, orderId);
        _requirePayable(phone, order);
        if (!account.canPay(order)) throw _unconfirmed;
        if (order.price != expected) throw PangguaiPriceChanged(order.price);
        if (!await client.alipayUsable(token, order)) throw const PangguaiException(PangguaiFailure.rejected, '这一单不能用支付宝付，请在胖乖生活 App 里付');
        if (_payments[phone] != account || !account.canPay(order)) throw _unconfirmed;
        final param = await client.prepay(token, order.number, expectedCents: expected);
        if (_payments[phone] != account || !account.canPay(order)) throw _unconfirmed;
        if (!account.bindPaymentParam(order, param)) {
          account.hold(orderId);
          throw _unconfirmed;
        }
        return param;
      });
    } finally {
      account.preparing.remove(orderId);
    }
  }

  // 在第一次等待前与预支付互斥。只有仍属本次取消的原单才可标为已取消并请求隐藏。
  Future<void> cancel(String phone, String orderId, {PangguaiOrder? displayed}) async {
    final account = _account(phone);
    if (account.busy(orderId)) throw _unconfirmed;
    final attempt = account.cancelling[orderId] = Completer<PangguaiOrder?>();
    try {
      await run(phone, (token) async {
        if (_payments[phone] != account) throw _unconfirmed;
        final order = await _readOrder(phone, token, orderId, displayed: displayed);
        _requirePayable(phone, order, cancelling: true);
        if (_payments[phone] != account || !account.canPay(order)) throw _unconfirmed;
        try {
          await client.cancel(token, orderId, onCancelled: () {
            if (_payments[phone] != account || account.cancelling[orderId] != attempt || account.pending.containsKey(orderId)) throw _unconfirmed;
            final result = account.reconcile(order.asCancelled(), clearDisputes: false);
            if (!result.cancelled || !result.samePayment(order)) throw _unconfirmed;
          });
        } on PangguaiException catch (error) {
          // 取消已提交但结果不明时，不能立即拿旧的待付款快照再付。
          if (error.failure == PangguaiFailure.network || error.failure == PangguaiFailure.timeout || error.failure == PangguaiFailure.invalidResponse || error.failure == PangguaiFailure.unsure) {
            account.hold(orderId, displayed: order);
          }
          rethrow;
        }
      });
    } finally {
      account.cancelling.remove(orderId);
      attempt.complete(_payments[phone] == account ? account._finished[orderId] : null);
    }
  }

  // 打开一台饮水机（扫码给的合作方会话就在回复里），记进最近使用。
  Future<PangguaiWater> water(String phone, String hash) => run(phone, (token) async {
    final water = await client.water(token, hash);
    await _remember(phone, PangguaiDeviceEntry(water: true, id: hash, name: water.name, place: water.place));
    return water;
  });

  // 锁机：重新扫一次拿新的会话，核对设备在线、水种能出、所选水卡够余额门槛（胖乖照样会核对，这里只是先拦明显不行的），再锁。
  // 回这次取水（查状态要用的会话、水种与取水编号）。
  Future<({PangguaiWater water, PangguaiWaterChoice choice, String? workingId})> unlock(String phone, String hash, {required String choiceId, required String areaId}) => run(phone, (token) async {
    final water = await client.water(token, hash);
    if (water.unusable case final reason?) throw PangguaiException(PangguaiFailure.rejected, reason);
    final choice = water.choices.where((each) => each.id == choiceId && each.available).firstOrNull;
    if (choice == null) throw const PangguaiException(PangguaiFailure.rejected, '这种水现在出不了，换一种');
    final card = water.cards.where((each) => each.areaId == areaId).firstOrNull;
    if (card == null) throw const PangguaiException(PangguaiFailure.rejected, '水卡变了，重新选一张');
    if (card.balance < water.minimum) throw const PangguaiException(PangguaiFailure.rejected, '水卡余额不够，先充值', code: 'balance');
    final workingId = await client.unlock(token, water, choice, card);
    campusLog('[Pangguai] action=water_locked working=${workingId != null}');
    return (water: water, choice: choice, workingId: workingId);
  });

  Future<void> _remember(String phone, PangguaiDeviceEntry entry) async {
    try {
      await devices.used(phone, entry);
    } catch (error, stack) {
      campusLog('[Pangguai] action=devices_write errorType=${error.runtimeType}\n$stack');
    }
  }

  @override
  Future<void> close() async {
    _payments.clear();
    client.close();
  }

  // 清除数据：删掉安全存储里本工具的全部账号与凭据、本机的最近使用（胖乖那边的账号、订单与水卡都不动）。
  @override
  Future<void> clearData() async {
    await vault.deleteAll();
    _payments.clear();
    await devices.deleteAll();
  }
}

// 设备页可以先于下单回复销毁。重进时等原请求收尾，未取得订单号就只能去看订单列表。
class PangguaiPlacement {
  final _settled = Completer<void>();
  String? _orderId;

  bool get placing => !_settled.isCompleted;
  Future<void> get settled => _settled.future;
  String? get orderId => _orderId;
}

// 付款编号的原单与使用该编号的记录分开。首次同批冲突没有优先归属，不能按行序选中第一笔。
class _PaymentNumber {
  String? owner;
  final ids = <String>{};
  // 归属证据不全时，重复返回其中一行仍不能确认。
  bool ambiguous = false;

  bool conflicts(String id, Set<String>? disputed) {
    if (owner != null) return owner != id;
    return ambiguous || ids.singleOrNull != id || (disputed != null && disputed.singleOrNull != id);
  }
}

// 每个账号一份。待核对的原单不随最近查看的记录一起淘汰，也不让迟到的待付款覆盖已知终态。
class _Payments {
  static const historyLimit = 128;
  final devices = <String, PangguaiPlacement>{};
  final _deviceByOrder = <String, String>{};
  final _paramOwners = <String, (String, String, int)>{};
  final preparing = <String>{};
  final cancelling = <String, Completer<PangguaiOrder?>>{};
  final pending = <String, PangguaiOrder>{};
  final _viewed = <String, PangguaiOrder>{};
  final _finished = <String, PangguaiOrder>{};
  final _byNumber = <String, _PaymentNumber>{};
  // 同 id 改号时，保留原始回执，同时防止改出的编号换一个 id 又被拿来付款。
  final _disputedOwners = <String, Set<String>>{};
  Iterable<String> get _disputed => _disputedOwners.keys;
  bool _disputedSaturated = false;
  int _overflowSeq = 0;
  final _overflowed = <String, int>{};
  final _deferred = <String, int>{};

  PangguaiOrder? _original(String id) => _finished[id] ?? pending[id] ?? _viewed[id];

  bool bindPlacement(String goodsId, String id) {
    if (_deviceByOrder.containsKey(id) || _original(id) != null) return false;
    // 另一台设备的建单可能已生效。回复先到不能证明这个编号属于当前设备。
    final placement = devices[goodsId]!;
    if (devices.values.any((other) => other != placement && other.orderId == null)) return false;
    _deviceByOrder[id] = goodsId;
    placement._orderId = id;
    return true;
  }

  // 返回原串前同步占住摘要。已交付的串即使原单已结束或被历史淘汰也不能给另一笔付款，满额时不挤掉旧归属。
  bool bindPaymentParam(PangguaiOrder order, String param) {
    final digest = sha256.convert(utf8.encode(param)).toString();
    final identity = (order.id, order.number, order.price);
    final owner = _paramOwners[digest];
    if (owner != null) return owner == identity;
    if (_paramOwners.length >= historyLimit) return false;
    _paramOwners[digest] = identity;
    return true;
  }

  bool _protected(String number) => _disputedOwners[number]!.any(pending.containsKey);

  void _markDisputed(String number, Set<String> owners) {
    if (!_disputed.contains(number) && _disputed.length >= historyLimit) {
      final removable = _disputed.where((key) => !_protected(key)).firstOrNull;
      if (removable == null) {
        _disputedSaturated = true;
        final claims = _byNumber[number];
        var lost = false;
        for (final id in owners) {
          if (!(claims?.ids.contains(id) ?? false)) {
            if (!lost) ++_overflowSeq;
            _overflowed.putIfAbsent(id, () => _overflowSeq);
            lost = true;
          }
        }
        // 仅当有归属未能落进编号表时才标为歧义；单纯状态矛盾且付款身份唯一时保留详情核实路径。
        if (lost && claims != null && claims.owner == null) claims.ambiguous = true;
        return;
      }
      _disputedOwners.remove(removable);
    }
    (_disputedOwners[number] ??= <String>{}).addAll(owners);
    // 最后一个空位也被待核回执占用时立即保护，直到既有待核原单全部核实。
    if (_disputed.length >= historyLimit && _disputed.every(_protected)) _disputedSaturated = true;
  }

  void _forgetDisputes(String id) {
    if (pending.containsKey(id)) return;
    _disputedOwners.removeWhere((_, owners) => owners.remove(id) && owners.isEmpty);
    if (_overflowed.remove(id) != null) {
      if (_overflowed.isEmpty) {
        _deferred.clear();
      } else {
        final earliest = _overflowed.values.reduce((a, b) => a < b ? a : b);
        _deferred.removeWhere((_, seq) => seq < earliest);
      }
    }
  }

  bool busy(String id) => _disputedSaturated || _deferred.containsKey(id) || preparing.contains(id) || cancelling.containsKey(id) || pending.containsKey(id);

  void _index(PangguaiOrder order, {bool disputed = false}) {
    final claims = _byNumber[order.number] ??= _PaymentNumber();
    if (!disputed) claims.owner ??= order.id;
    claims.ids.add(order.id);
  }

  void _unindex(PangguaiOrder order) {
    final claims = _byNumber[order.number];
    if (claims == null) return;
    claims.ids.remove(order.id);
    if (claims.ids.isEmpty) {
      _byNumber.remove(order.number);
    } else if (claims.owner == order.id) {
      claims.owner = null;
      claims.ambiguous = true;
    }
  }

  bool _canEvictDeferred(String id) {
    if (_deviceByOrder.containsKey(id) || _overflowed.containsKey(id) || preparing.contains(id) || cancelling.containsKey(id)) return false;
    if (_disputedOwners.values.any((owners) => owners.contains(id))) return false;
    final order = pending[id] ?? _viewed[id];
    if (order == null) return true;
    if (_disputedOwners.containsKey(order.number)) return false;
    final claims = _byNumber[order.number];
    return claims == null || (claims.ids.length <= 1 && !claims.ambiguous);
  }

  void _defer(String id) {
    if (_deferred.containsKey(id)) return;
    if (_deferred.length >= historyLimit) {
      final removable = _deferred.keys.where(_canEvictDeferred).firstOrNull;
      if (removable != null) {
        _deferred.remove(removable);
        final dropped = pending.remove(removable) ?? _viewed.remove(removable);
        if (dropped != null) _unindex(dropped);
      }
    }
    _deferred[id] = _overflowSeq;
  }

  void _remember(Map<String, PangguaiOrder> history, PangguaiOrder order) {
    _index(order);
    history.remove(order.id);
    history[order.id] = order;
    if (history.length <= historyLimit) return;
    final oldest = history.remove(history.keys.first)!;
    _unindex(oldest);
    if (identical(history, _finished)) {
      _forgetDisputes(oldest.id);
    } else if (identical(history, _viewed) && !pending.containsKey(oldest.id)) {
      _deferred.remove(oldest.id);
    }
  }

  void hold(String id, {PangguaiOrder? displayed, bool disputed = false}) {
    if (_finished.containsKey(id) || pending.containsKey(id)) return;
    final original = _viewed.remove(id) ?? displayed;
    if (original == null) return;
    pending[id] = original;
    _index(original, disputed: disputed);
  }

  // 只有原单仍在待付款列表中才能继续。查到终态、转入待核对或账号已清理时拒绝迟到的支付串。
  bool canPay(PangguaiOrder order) {
    if (_disputedSaturated || _deferred.containsKey(order.id)) return false;
    final original = _viewed[order.id];
    if (original == null) return false;
    if (order.payable && original.samePayment(order) && _byNumber[order.number]?.ids.singleOrNull == order.id && !_disputed.contains(order.number)) return true;
    hold(order.id);
    return false;
  }

  // 列表不能解除待核。先按整页到达前的归属判定冲突，避免前一行淘汰后一行的原单或提前释放设备。
  List<PangguaiOrder> reconcileBatch(List<PangguaiOrder> orders) {
    final originals = {for (final order in orders) order.id: _original(order.id)};
    final rows = <String, PangguaiOrder>{};
    final byNumber = <String, Set<String>>{};
    final disputed = <String>{};
    final ambiguous = <String>{};
    for (final order in orders) {
      final id = order.id, number = order.number;
      final original = originals[id];
      final first = rows.putIfAbsent(id, () => order);
      if (!first.samePayment(order) || first.payment != order.payment || first.payable != order.payable) {
        disputed.addAll([first.number, number]);
        if (original == null && !first.samePayment(order)) ambiguous.add(id);
      } else if (order.done && first.running) {
        rows[id] = order;
      }
      final ids = byNumber[number] ??= <String>{};
      ids.add(id);
      final known = _byNumber[number];
      if ((original != null && !original.samePayment(order)) || ids.length > 1 || (known != null && known.ids.singleOrNull != id) || _disputed.contains(number)) {
        disputed.add(number);
      }
    }

    // 同批改号的原单仍按旧号保存，冲突的新号同时关联本批各行和已经登记的归属。
    final blocked = <String>{};
    for (final number in disputed) {
      final ids = byNumber[number]!;
      final known = _byNumber[number];
      if (known != null) ids.addAll(known.ids);
      blocked.addAll(ids);
    }
    for (final id in blocked) {
      hold(id, displayed: originals[id] ?? rows[id], disputed: true);
    }
    for (final id in ambiguous) {
      _byNumber[rows[id]!.number]!.ambiguous = true;
    }
    // 先给既有编号补齐本批待核关联，新增编号裁剪历史时才不会淘汰它们。
    final existing = disputed.where(_disputed.contains).toList();
    disputed.removeAll(existing);
    final added = disputed.toList()..sort();
    for (final number in existing.followedBy(added)) {
      _markDisputed(number, byNumber[number]!);
    }
    if (_overflowed.isNotEmpty) {
      for (final id in blocked) {
        if (rows.containsKey(id) && originals[id] == null && !_overflowed.containsKey(id)) {
          _defer(id);
        }
      }
    }

    // 只有通过整批核对的行才能提交终态或进入已查看历史。按原列表顺序返回。
    final checked = <String, PangguaiOrder>{};
    for (final order in rows.values) {
      final id = order.id;
      checked[id] = blocked.contains(id) || pending.containsKey(id)
          ? originals[id] ?? order
          : _commit(order, originals[id], clearDisputes: false);
    }
    return [for (final order in orders) checked[order.id]!];
  }

  // id 只用来查详情。付款渠道认 orderNo，不能用 id 代替，也不能让后续响应改写原编号或分值。
  PangguaiOrder reconcile(PangguaiOrder order, {PangguaiOrder? displayed, bool clearDisputes = true}) {
    final id = order.id;
    final known = _original(id);
    final original = known ?? (displayed?.payable == true ? displayed : null);
    final changed = original != null && !original.samePayment(order);
    final displayedChanged = displayed?.payable == true && !displayed!.samePayment(order);
    final claims = _byNumber[order.number];
    final disputed = _disputedOwners[order.number];
    final conflict = claims?.conflicts(id, disputed) ?? (disputed != null);
    if (conflict || changed || displayedChanged) {
      final owner = claims?.owner;
      if (owner != null) hold(owner);
      hold(id, displayed: original ?? order, disputed: conflict);
      if (conflict || (changed && original.number != order.number)) {
        _markDisputed(order.number, {id, ?owner});
      }
      if (_overflowed.isNotEmpty && known == null && !_overflowed.containsKey(id)) {
        _defer(id);
      }
      return original ?? order;
    }
    return _commit(order, original, clearDisputes: clearDisputes);
  }

  PangguaiOrder _commit(PangguaiOrder order, PangguaiOrder? original, {bool clearDisputes = true}) {
    final id = order.id;
    // 饱和溢出导致冲突编号丢失后，当前内存中无原归属的记录须延后核实，防止淘汰快照或先待付款再转终态绕过保护。
    if (_overflowed.isNotEmpty && _original(id) == null) {
      _defer(id);
      if (!order.payable) hold(id, displayed: order, disputed: true);
    }
    if (_deferred.containsKey(id)) {
      if (order.payable && !pending.containsKey(id)) {
        _remember(_viewed, order);
        return order;
      }
      hold(id, displayed: original ?? order, disputed: true);
      return original ?? order;
    }
    if (original != null && !pending.containsKey(id) && original.payment != PangguaiPayment.unknown) {
      // 回退时仅展示缓存终态，不能拿它当作本次核实的结果清除冲突编号。
      if (order.payment != original.payment || (original.done && !order.done)) return original;
      order = order.withDetailsFrom(original);
    }
    if (order.payment != PangguaiPayment.unknown) {
      pending.remove(id);
      _deferred.remove(id);
      _viewed.remove(id);
      _remember(_finished, order);
      final goodsId = _deviceByOrder.remove(id);
      if (goodsId != null) devices.remove(goodsId);
      if (clearDisputes) _forgetDisputes(id);
      // 既有待核原单全部核实后解除饱和。延后核实的单仍待核，须再查详情。
      if (_disputedSaturated && pending.isEmpty) _disputedSaturated = false;
    } else if (!order.payable) {
      // 未知状态和「状态 0 但已有付款时刻」同样要登记待核回执。
      hold(id, displayed: original ?? order);
    } else if (!pending.containsKey(id)) {
      _remember(_viewed, order);
    }
    return order;
  }
}
