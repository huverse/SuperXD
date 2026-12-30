import 'dart:async';
import 'dart:collection';
import 'dart:io';
import 'dart:typed_data';

import 'package:http/http.dart' as http;
import 'package:http/io_client.dart';

import 'package:superxd/domain/campus_log.dart';

// CampusHttp.traced 的请求超时（timeout 或 idleTimeout 到点）；别的内核照旧抛 TimeoutException（各模块日志里的 errorType 不变）。
// stage 写卡在哪一步：body 是响应头到了、正文没读完；没收到响应头时分 reused（这个主机没开新连接，请求发在连接池里的旧连接上）、
// connect（为它开的新连接还没连上，含域名解析与 TLS）与 response（新连接连上了、对方没回）。同一主机同时有几个请求时按主机计数，只是大致的判断。
class CampusHttpTimeout extends TimeoutException {
  CampusHttpTimeout(Duration timeout, this.stage) : super('请求超时', timeout);
  final String stage;
}

// 按主机记开过几条新连接、结束（连上或失败）了几条；主机最多记 64 个，多了丢最早的（电影院的接口主机只有十几个）。
class _ConnectTrace {
  final _counts = <String, ({int started, int finished})>{};

  ({int started, int finished}) of(String host) => _counts[host] ?? (started: 0, finished: 0);

  void start(String host) => _put(host, (started: of(host).started + 1, finished: of(host).finished));

  void finish(String host) => _put(host, (started: of(host).started, finished: of(host).finished + 1));

  void _put(String host, ({int started, int finished}) value) {
    _counts.remove(host);
    _counts[host] = value;
    if (_counts.length > 64) _counts.remove(_counts.keys.first);
  }
}

// 响应体读到上限还没读完（或声明的长度就超了）：已停止读取并中断连接，不把它整个读进内存。
class CampusHttpTooLarge implements Exception {
  const CampusHttpTooLarge(this.limit);
  final int limit;
  @override
  String toString() => 'CampusHttpTooLarge($limit)';
}

final class CampusHttpStreamHead {
  CampusHttpStreamHead._(http.StreamedResponse response)
      : statusCode = response.statusCode,
        headers = UnmodifiableMapView(response.headers),
        contentLength = response.contentLength;
  final int statusCode;
  final Map<String, String> headers;
  final int? contentLength;
}

enum CampusHttpStreamDecision { accept, reject, prefix }

final class CampusHttpStreamResult {
  const CampusHttpStreamResult._(this.head, this.decision, this.receivedBytes);
  final CampusHttpStreamHead head;
  final CampusHttpStreamDecision decision;
  // prefix 决定时为实际收到的块字节数，onChunk 只收到前缀。
  final int receivedBytes;
}

// IOClient 收到 abortTrigger 后才开始监听会直接报取消，拿不到原始连接的订阅。
// 验头期间被中止或主动拒收时，须先订阅并取消，再发 abortTrigger。所有出口等同一次清理。
final class _StreamBody {
  _StreamBody(this._stream);
  final Stream<List<int>> _stream;
  StreamIterator<List<int>>? _iterator;
  StreamIterator<List<int>> start() => _iterator = StreamIterator(_stream);
  late final Future<void> stopped = _stop();

  Future<void> _stop() async {
    if (_iterator case final reader?) {
      await reader.cancel();
    } else {
      await _stream.listen(null).cancel();
    }
  }
}

// [人工决策-2026-11-10 13:08:45] 对外请求共用这一个有界内核（用户确认 W7 工作包方向）：超时、响应上限、取消与请求记录只在这里实现一遍，
// 各模块的封装（教务、私信中转、视频解析、学习通、代签中转、快递）只管自己的请求头、会话、错误码映射与日志文案。没选「各封装各自补齐」：
// 原来约十套手写封装超时、上限、请求记录各写一遍且不一致（私信与教务页面没有响应上限，有的超时后不中断连接），同一能力全项目只认一个实现。
// 只管机制，不认识任何模块的接口：
// - timeout 管整个请求（连接、发送、读完响应体）：到点中断底层连接，抛 TimeoutException。
// - idleTimeout（可选）管「多久没有进展」：请求体每发出一块、收到响应头、响应体每到一块都重新计时，到点同样中断并抛 TimeoutException；
//   给大文件上传这类整次耗时说不准的请求用，整次仍受 timeout 封顶。
// - cancel 完成即中断底层连接，抛 http.RequestAbortedException（与超时分得开）。
// - 响应体边读边数：声明的长度或读到的字节超过 limit 就停止读取、中断连接，抛 CampusHttpTooLarge。
// - 传输不理会中断信号时也按时返回。sendStream 收到响应头后会等待已开始的回调与清理结束，调用方可安全收回文件。
// - 断网、TLS、http.ClientException、读响应体时的错误原样抛出（带原堆栈），由调用方映射。
// - 每个请求按 campusRequestLog 记一条（开发者模式才记，只记路径）：读完的记状态与字节数，
//   没读完的记 error=timeout、cancelled、too_large 或异常类型（收到响应头的照样带状态码）。
// 一份 CampusHttp 对应一个模块（请求记录里的 module），底层 http.Client 可注入（测试用 MockClient），close 时关掉。
// publicOnly 限定公网目标。直连用 campusPublicPeer 核对真实对端，域名解析成内网也断开。
// 显式代理可以在本机或局域网，发起连接前检查目标主机，远端的 DNS 解析由代理负责。
// traced 另按主机记新连接（11-24 电影院取证，用户选「先取证」）：超时时写清卡在哪一步（见 CampusHttpTimeout），
// 分得出是复用了连接池里已经断掉的旧连接、新连接没建起来（含域名解析与 TLS），还是连上了对方不回。
// keepIdle：连接池里的空闲连接留多久（不给用 dart:io 默认的 15 秒），只在没注入 client 时用；一串请求之间要停顿一会儿的模块（生活：挑档位再下单）给长一些，免得停顿后第一个请求又要重新握手。
class CampusHttp {
  CampusHttp(this.module, {http.Client? client, Duration? keepIdle})
      : _client = client ?? (keepIdle == null ? http.Client() : IOClient(HttpClient()..idleTimeout = keepIdle)),
        _trace = null, _publicOnly = false;
  CampusHttp.publicOnly(this.module)
      : _client = IOClient(HttpClient()..connectionFactory = ((url, proxyHost, proxyPort) => _connect(url, proxyHost, proxyPort, publicOnly: true))),
        _trace = null, _publicOnly = true;
  CampusHttp._traced(this.module, _ConnectTrace trace)
      : _client = IOClient(HttpClient()..connectionFactory = ((url, proxyHost, proxyPort) => _connect(url, proxyHost, proxyPort, trace: trace))),
        _trace = trace, _publicOnly = false;
  factory CampusHttp.traced(String module) => CampusHttp._traced(module, _ConnectTrace());

  static Future<ConnectionTask<Socket>> _connect(Uri url, String? proxyHost, int? proxyPort, {bool publicOnly = false, _ConnectTrace? trace}) async {
    final host = proxyHost ?? url.host, port = proxyPort ?? (url.hasPort ? url.port : (url.isScheme('https') ? 443 : 80));
    trace?.start(url.host);
    final ConnectionTask<Socket> task;
    try {
      task = url.isScheme('https') && proxyHost == null ? await SecureSocket.startConnect(host, port) : await Socket.startConnect(host, port);
    } catch (_) {
      trace?.finish(url.host);
      rethrow;
    }
    return ConnectionTask.fromSocket(
      task.socket.then((socket) {
        trace?.finish(url.host);
        // _sendPublic 已检查本跳目标。使用显式代理时，这里的对端只是代理。
        if (!publicOnly || proxyHost != null || campusPublicPeer(socket.remoteAddress)) return socket;
        socket.destroy();
        throw CampusHttpPrivateAddress(url.host);
      }, onError: (Object error, StackTrace stack) {
        trace?.finish(url.host);
        Error.throwWithStackTrace(error, stack);
      }),
      task.cancel,
    );
  }

  final String module;
  final http.Client _client;
  final _ConnectTrace? _trace;
  final bool _publicOnly;

  // 同一代理的连接可跨目标复用，后续请求和自动跳转都可能不进 _connect。
  // 逐跳核对目标，沿用同一个超时与取消信号，不向其他来源转发凭据。
  Future<http.StreamedResponse> _sendPublic(http.BaseRequest request, Completer<void> trigger) async {
    final follow = request.followRedirects;
    final limit = request.maxRedirects;
    for (var hop = 0; ; hop++) {
      final uri = request.url;
      if (trigger.isCompleted) throw http.RequestAbortedException(uri);
      if (!_publicTarget(uri.host)) throw CampusHttpPrivateAddress(uri.host);
      request.followRedirects = false;
      final response = await _client.send(request);
      final location = response.headers['location'];
      // IOClient 依请求方法判定 isRedirect，POST 只有 303 会进入下一跳。
      if (!follow || !response.isRedirect || location == null) return response;
      await response.stream.listen(null).cancel();
      if (hop >= limit) throw http.ClientException('跳转次数过多', uri);
      final next = uri.resolve(location);
      if (next.userInfo.isNotEmpty || !const {'http', 'https'}.contains(next.scheme)) {
        throw http.ClientException('跳转地址无效', uri);
      }
      final method = request.method == 'HEAD' ? 'HEAD' : 'GET';
      final crossOrigin = uri.origin != next.origin;
      final headers = Map.of(request.headers)..removeWhere((key, _) {
        final name = key.toLowerCase();
        return name == 'host' || name.startsWith('content-') ||
            crossOrigin && !const {'user-agent', 'accept', 'accept-language', 'range'}.contains(name);
      });
      request = http.AbortableRequest(method, next, abortTrigger: trigger.future)..headers.addAll(headers);
    }
  }

  // 超时时卡在哪一步（见 CampusHttpTimeout）：before 是请求开始时这个主机的连接计数，status 是收到的响应状态码（没收到为空）。
  String _stage(_ConnectTrace trace, String host, ({int started, int finished}) before, int? status) {
    if (status != null) return 'body';
    final now = trace.of(host);
    if (now.started == before.started) return 'reused';
    return now.finished < now.started ? 'connect' : 'response';
  }

  // headers 先写，再写请求体：body 按 http.Request.body 的规则写（UTF-8，Content-Type 缺 charset 时补上），bodyBytes 原样写、不动请求头；
  // multipart 是表单文件上传；bodyStream 是边读边发的请求体（如文件流），声明 length、不分块，不整个读进内存。
  // logUri 是请求记录里写的地址（比如只写路由模板、不写一次性凭据），为空用 uri。
  // collect 让调用方自己累加响应体（读到 limit 以上要自己停）：教务成绩那条「性能观察项」用它保持原来的读法（见 lib/edu/CLAUDE.md），字体包下载用它边收边报进度。
  Future<http.Response> send(
    String method,
    Uri uri, {
    required Duration timeout,
    required int limit,
    Map<String, String> headers = const {},
    String? body,
    List<int>? bodyBytes,
    ({Map<String, String> fields, List<http.MultipartFile> files})? multipart,
    ({Stream<List<int>> stream, int length})? bodyStream,
    Duration? idleTimeout,
    bool followRedirects = true,
    Future<void>? cancel,
    Uri? logUri,
    Future<List<int>> Function(Stream<List<int>> stream, int limit)? collect,
  }) => _send(
    method, uri, timeout: timeout, headers: headers, body: body, bodyBytes: bodyBytes, multipart: multipart, bodyStream: bodyStream,
    idleTimeout: idleTimeout, followRedirects: followRedirects, cancel: cancel, logUri: logUri,
    receive: (response, count, _, _, _) async {
      if ((response.contentLength ?? 0) > limit) {
        await response.stream.listen(null).cancel();
        throw CampusHttpTooLarge(limit);
      }
      final bytes = await (collect ?? _collect)(response.stream.map((chunk) {
        count(chunk.length);
        return chunk;
      }), limit);
      return http.Response.bytes(
        bytes,
        response.statusCode,
        request: response.request,
        headers: response.headers,
        isRedirect: response.isRedirect,
        persistentConnection: response.persistentConnection,
        reasonPhrase: response.reasonPhrase,
      );
    },
  );

  // 由调用方按状态、范围、强验证器和类型选择目标或拒收。拒收返回头部与零字节，不访问正文。
  // 选择 prefix 时仅交付前 prefixLimit 字节并取消余流，不要求完整正文满足 limit。
  // 回调须等待写盘，文件由调用方在 finally 关闭。取消会立即中断传输，已进入的回调结束前不返回。
  Future<CampusHttpStreamResult> sendStream(
    String method,
    Uri uri, {
    required Duration timeout,
    required int limit,
    int prefixLimit = 0,
    required FutureOr<CampusHttpStreamDecision> Function(CampusHttpStreamHead head) onHeaders,
    required FutureOr<void> Function(List<int> chunk) onChunk,
    Map<String, String> headers = const {},
    String? body,
    List<int>? bodyBytes,
    Duration? idleTimeout,
    bool followRedirects = false,
    Future<void>? cancel,
    Uri? logUri,
  }) => _send(
    method, uri, timeout: timeout, headers: headers, body: body, bodyBytes: bodyBytes,
    idleTimeout: idleTimeout, followRedirects: followRedirects, cancel: cancel, logUri: logUri,
    streaming: true,
    receive: (response, count, trigger, checkTime, stream) async {
      final head = CampusHttpStreamHead._(response);
      try {
        if (trigger.isCompleted) throw http.RequestAbortedException(uri);
        final decision = await onHeaders(head);
        checkTime();
        if (decision == CampusHttpStreamDecision.reject || trigger.isCompleted) {
          return CampusHttpStreamResult._(head, decision, 0);
        }
        final prefix = decision == CampusHttpStreamDecision.prefix;
        if (prefix && prefixLimit <= 0) throw ArgumentError.value(prefixLimit, 'prefixLimit');
        if (!prefix && (head.contentLength ?? 0) > limit) throw CampusHttpTooLarge(limit);
        final it = stream!.start();
        var received = 0;
        while (!trigger.isCompleted && await it.moveNext()) {
          if (trigger.isCompleted) break;
          final chunk = it.current;
          final take = prefix ? chunk.length.clamp(0, prefixLimit - received) : chunk.length;
          received += chunk.length;
          count(chunk.length);
          if (!prefix && received > limit) throw CampusHttpTooLarge(limit);
          if (!trigger.isCompleted) {
            await onChunk(take == chunk.length ? chunk : chunk.sublist(0, take));
            checkTime();
          }
          if (prefix && received >= prefixLimit) break;
        }
        checkTime();
        return CampusHttpStreamResult._(head, decision, received);
      } finally {
        final cleanup = stream!.stopped;
        if (!trigger.isCompleted) trigger.complete();
        await cleanup;
      }
    },
  );

  Future<T> _send<T>(
    String method,
    Uri uri, {
    required Duration timeout,
    required Map<String, String> headers,
    required bool followRedirects,
    required Future<T> Function(http.StreamedResponse, void Function(int), Completer<void>, void Function(), _StreamBody?) receive,
    bool streaming = false,
    String? body,
    List<int>? bodyBytes,
    ({Map<String, String> fields, List<http.MultipartFile> files})? multipart,
    ({Stream<List<int>> stream, int length})? bodyStream,
    Duration? idleTimeout,
    Future<void>? cancel,
    Uri? logUri,
  }) async {
    final trigger = Completer<void>();
    _StreamBody? stream;
    String? aborted;
    void abort(String reason) {
      if (trigger.isCompleted) return;
      aborted = reason;
      // 唤醒挂起的 moveNext，异步清理错误在 receive 的 finally 等待并传递。
      stream?.stopped.ignore();
      trigger.complete();
    }

    Timer? idle;
    final watch = Stopwatch();
    var lastActive = Duration.zero;
    // 连续微任务和同步回调可能推迟计时器执行。不能把这种延时算成有效进展。
    void checkTime() {
      final now = watch.elapsed;
      if (now >= timeout || (idleTimeout != null && now - lastActive >= idleTimeout)) abort(_timeout);
    }
    void active() {
      if (trigger.isCompleted) return;
      if (streaming) checkTime();
      if (idleTimeout == null) return;
      lastActive = watch.elapsed;
      idle?.cancel();
      idle = Timer(idleTimeout, () => abort(_timeout));
    }

    final http.BaseRequest request;
    if (bodyStream != null) {
      request = _AbortableStreamRequest(method, uri, bodyStream.stream.map((chunk) {
        active();
        return chunk;
      }), bodyStream.length, trigger.future)..headers.addAll(headers);
    } else if (multipart != null) {
      request = http.AbortableMultipartRequest(method, uri, abortTrigger: trigger.future)
        ..headers.addAll(headers)
        ..fields.addAll(multipart.fields)
        ..files.addAll(multipart.files);
    } else {
      final plain = http.AbortableRequest(method, uri, abortTrigger: trigger.future)..headers.addAll(headers);
      if (body != null) plain.body = body;
      if (bodyBytes != null) plain.bodyBytes = bodyBytes;
      request = plain;
    }
    request.followRedirects = followRedirects;
    watch.start();
    final timer = Timer(timeout, () => abort(_timeout));
    active();
    if (cancel != null) unawaited(cancel.then((_) => abort(_cancelled), onError: (Object _) => abort(_cancelled)));
    final before = _trace?.of(uri.host);
    int? status;
    var bytes = 0;
    Future<T> exchange() async {
      final response = _publicOnly ? await _sendPublic(request, trigger) : await _client.send(request);
      if (trigger.isCompleted) {
        await response.stream.listen(null).cancel();
        throw http.RequestAbortedException(uri);
      }
      status = response.statusCode;
      if (streaming) stream = _StreamBody(response.stream);
      active();
      return receive(response, (length) {
        bytes += length;
        active();
      }, trigger, checkTime, stream);
    }

    try {
      final pending = exchange();
      final response = await Future.any<T>([
        pending,
        trigger.future.then<T>((_) {
          // 收到流式响应头之后，所有出口都要等同一条消费链。头部没到时仍可中止失联请求。
          if (streaming && status != null) return pending;
          throw http.RequestAbortedException(uri);
        }),
      ]);
      if (streaming && aborted != null) throw http.RequestAbortedException(uri);
      campusRequestLog(module, method, logUri ?? uri, status: status, elapsed: watch.elapsed, bytes: bytes);
      return response;
    } catch (error, stack) {
      final reason = aborted;
      campusRequestLog(module, method, logUri ?? uri, status: status, elapsed: watch.elapsed, bytes: streaming ? bytes : null,
          error: reason ?? (error is CampusHttpTooLarge ? 'too_large' : '${error.runtimeType}'));
      // 在这里抛（不沿用计时器里的堆栈），堆栈才带得上调用方的那一串 await。
      if (reason == _timeout) {
        final trace = _trace;
        throw trace == null || before == null ? TimeoutException('请求超时', timeout) : CampusHttpTimeout(timeout, _stage(trace, uri.host, before, status));
      }
      if (reason == _cancelled) throw http.RequestAbortedException(uri);
      // 竞速断开了 await 链：原堆栈只到出错的地方，接上这里的调用方那一串，日志里才看得出是哪个模块的哪次请求。
      Error.throwWithStackTrace(error, StackTrace.fromString('$stack<asynchronous suspension>\n${StackTrace.current}'));
    } finally {
      timer.cancel();
      idle?.cancel();
      // 不论成败都发一次中断：没读完的连接立即关掉，读完的什么也不发生。
      if (!trigger.isCompleted) trigger.complete();
    }
  }

  static Future<List<int>> _collect(Stream<List<int>> stream, int limit) async {
    final builder = BytesBuilder(copy: false);
    await for (final chunk in stream) {
      builder.add(chunk);
      if (builder.length > limit) throw CampusHttpTooLarge(limit);
    }
    return builder.takeBytes();
  }

  void close() => _client.close();
}

// 边读边发的请求体：声明长度、不分块，可中断（IOClient 收到 abortTrigger 即断开）。
final class _AbortableStreamRequest extends http.BaseRequest with http.Abortable {
  _AbortableStreamRequest(super.method, super.url, this._body, int length, this.abortTrigger) {
    contentLength = length;
  }
  final Stream<List<int>> _body;
  @override
  final Future<void>? abortTrigger;

  @override
  http.ByteStream finalize() {
    super.finalize();
    return http.ByteStream(_body);
  }
}

const _timeout = 'timeout';
const _cancelled = 'cancelled';

// 只连公网的 CampusHttp 拒绝了目标或直连对端（见 CampusHttp.publicOnly），没发出请求。
class CampusHttpPrivateAddress implements Exception {
  const CampusHttpPrivateAddress(this.host);
  final String host;
  @override
  String toString() => 'CampusHttpPrivateAddress($host)';
}

// 公网地址：IPv4 去掉本机、内网、链路本地、运营商级 NAT、基准测试段、组播与保留段；IPv6 认全球单播，映射 IPv4（::ffff:a.b.c.d）与
// NAT64 合成的（64:ff9b::a.b.c.d，只有 IPv6 的移动网络连 IPv4 站点时连上的就是它）按里面的 IPv4 认，其余（链路本地、组播、未指定）都不算。
bool campusPublicAddress(InternetAddress address) => _publicBytes(address.rawAddress);

final _dnsLabel = RegExp(r'^[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?$');
final _dnsSuffix = RegExp(r'^[a-z]');

bool _publicTarget(String host) {
  if (host.endsWith('.')) host = host.substring(0, host.length - 1);
  if (host.isEmpty || host.length > 253 || host.contains('%')) return false;
  final address = InternetAddress.tryParse(host);
  if (address != null) return (host.contains(':') || host == address.address) && campusPublicAddress(address);
  // 排除无点主机、保留后缀和可被代理按数字地址解析的简写或混合进制。
  final labels = host.split('.');
  return labels.length > 1 && labels.every(_dnsLabel.hasMatch) && _dnsSuffix.hasMatch(labels.last) &&
      !const {'localhost', 'local', 'internal', 'lan', 'localdomain', 'home', 'arpa', 'onion'}.contains(labels.last);
}

// 连接时认的对方地址（CampusHttp.publicOnly）：公网，或代理软件的 fake-ip 段。Clash、sing-box、Surge 的 TUN 模式默认把所有域名解析到
// 198.18.0.0/15（IPv6 到 fc00::/8 里的一段），连上的是手机上的代理、再由它连出去；不放行的话开着这类代理的手机什么都取不到
// （11-22 本机实测：开着 fake-ip 时 www.baidu.com 解析成 198.18.0.5）。这时真正连到哪由代理决定、这里核对不到，是已知边界；
// 网址里直接写这两段的地址照旧不认（campusPublicAddress）。fc00::/8 从没分配使用过（真实的本地 IPv6 用 fd00::/8），放行不碰内网。
bool campusPublicPeer(InternetAddress address) {
  final bytes = address.rawAddress;
  final fake = bytes.length == 4 ? bytes[0] == 198 && (bytes[1] == 18 || bytes[1] == 19) : bytes.length == 16 && bytes[0] == 0xfc;
  return fake || _publicBytes(bytes);
}

bool _publicBytes(List<int> bytes) {
  if (bytes.length == 4) {
    return !(bytes[0] == 0 ||
        bytes[0] == 10 ||
        bytes[0] == 127 ||
        bytes[0] >= 224 ||
        (bytes[0] == 169 && bytes[1] == 254) ||
        (bytes[0] == 172 && bytes[1] >= 16 && bytes[1] <= 31) ||
        (bytes[0] == 192 && bytes[1] == 168) ||
        (bytes[0] == 100 && bytes[1] >= 64 && bytes[1] <= 127) ||
        (bytes[0] == 198 && (bytes[1] == 18 || bytes[1] == 19)));
  }
  if (bytes.length != 16) return false;
  final head = bytes.sublist(0, 12).join(',');
  if (head == '0,0,0,0,0,0,0,0,0,0,255,255' || head == '0,100,255,155,0,0,0,0,0,0,0,0') return _publicBytes(bytes.sublist(12));
  return bytes[0] & 0xe0 == 0x20;
}
