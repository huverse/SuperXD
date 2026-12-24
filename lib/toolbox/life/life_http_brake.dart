import 'dart:async';

// [人工决策-2026-11-28 20:03:28] 生活下面各子模块的请求策略统一（用户 11-28 看了住理与胖乖的对比后选「都照住理：不限并发」，
// 没选「同域名同时最多 4 个」与「都照胖乖：一次一个、开始之间隔 200 毫秒」）：
// - 不排队、不限并发、不固定间隔：页面要几个请求就一起发几个（同住理一直以来的做法）；整次超时与响应上限由各子模块的封装给（都是 15 秒、1MB），都不自动重试。
// - 刹车（本类）：回 403、405、429（防火墙拦截、限流）就停这个域名 blockedFor，这期间这个域名的自动请求在本机直接拒掉，拦截页不读。
//   校园网出口是共用 IP，撞了防火墙连同学的官方 App 一起受影响；住理原来没有这一道，胖乖原来自己有一份，现在两边都用这一份。
// [人工决策-2026-11-28 20:14:33] 刹车停多久改成 30 秒（用户看完统一后的策略说「改为30s」，原来是 15 分钟）：撞上一次只歇半分钟，提示写还要等几秒。
// 子模块同层互不依赖，共用的放在生活根目录。
// 连接空闲保持 lifeKeepIdle（11-28 夜胖乖再提速；诊断包 NNK5V9VD 里第一单去掉定位比第二单慢约 0.17 秒，和重新握手相符、但不能据此断定）：打开设备页、挑档位、再点下单，
// 中间常超过 dart:io 默认的 15 秒，点下单时第一个请求就要重新建 TCP 与 TLS。留到 50 秒：常见网关保持 60 到 75 秒，略短于它，免得用上对方正要关的连接。
const lifeKeepIdle = Duration(seconds: 50);

// 业务错误只展示短中文提示，避免把请求字段、长数字或凭据回显到页面。
final _lifeNotice = RegExp(r'^[\u3400-\u9fff，。！？、：；（）「」 .,!?:0-9]+$');
final _lifePrivateDigits = RegExp(r'\d{4}');

String? lifeErrorNotice(Object? raw) {
  if (raw is! String || raw.length > 120) return null;
  final text = raw.trim();
  return _lifeNotice.hasMatch(text) && !_lifePrivateDigits.hasMatch(text) ? text : null;
}

class LifeHttpBrake {
  static const blockedFor = Duration(seconds: 30);
  static const statuses = {403, 405, 429};

  final _blocks = <String, ({DateTime until, int status, int generation})>{};
  static final _retryKey = Object();
  static int _generation = 0;

  // [人工决策-2026-12-24 17:20:00] 手动重试可跳过点击前的冷却。
  // 操作结束后，即使定时器继承了 Zone 也不能继续跳过。
  static Future<T> manualRetry<T>(Future<T> Function() action) async {
    final retry = _ManualRetry(_generation);
    try {
      return await runZoned(action, zoneValues: {_retryKey: retry});
    } finally {
      retry.active = false;
    }
  }

  static bool _canRetry(int generation) {
    final retry = Zone.current[_retryKey];
    return retry is _ManualRetry && retry.active && generation <= retry.generation;
  }

  // 这个域名还停着时回解禁的时刻，没停为空。
  DateTime? blockedUntil(String host) {
    final block = _blocks[host];
    if (block == null || !DateTime.now().isBefore(block.until)) return null;
    return _canRetry(block.generation) ? null : block.until;
  }

  int? blockedStatus(String host) => blockedUntil(host) == null ? null : _blocks[host]?.status;

  // 收到回复后看状态码：是拦截就把这个域名停 blockedFor，回解禁的时刻；不是为空。
  DateTime? observe(String host, int status) {
    // 手动重试已通，放行后续查单等请求。并发的新拦截不能被旧回复解除。
    if (_blocks[host] case final block? when status == 200 && _canRetry(block.generation)) {
      _blocks.remove(host);
    }
    if (!statuses.contains(status)) return null;
    final until = DateTime.now().add(blockedFor);
    _blocks[host] = (until: until, status: status, generation: ++_generation);
    return until;
  }

  // 离解禁还有几秒（向上取整、至少 1），给提示写「N 秒后再试」。
  static int secondsLeft(DateTime until) => (until.difference(DateTime.now()).inMilliseconds / 1000).ceil().clamp(1, blockedFor.inSeconds);
}

class _ManualRetry {
  _ManualRetry(this.generation);

  final int generation;
  bool active = true;
}
