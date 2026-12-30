import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:html/dom.dart';
import 'package:html/parser.dart' as html;
import 'package:http/http.dart' as http;
import 'package:superxd_qjs/superxd_qjs.dart';
import 'package:synchronized/synchronized.dart';

import 'package:superxd/domain/manga_challenge.dart';
import 'package:superxd/domain/manga_chapter_recognition.dart';
import 'package:superxd/domain/manga_models.dart';
import 'package:superxd/domain/manga_plugin_models.dart';
import 'package:superxd/domain/manga_ports.dart';
import 'package:superxd/domain/manga_remote_models.dart';
import 'package:superxd/domain/manga_script_crypto.dart';
import 'package:superxd/domain/network_policy.dart';
import 'package:superxd/gateway/manga/manga_remote_connector.dart';
import 'package:superxd/gateway/manga/manga_remote_http.dart';
import 'package:superxd/local/manga_local_files.dart' show mangaLocalEntries;

// Dart 桥只接收 JSON 字符串，脚本拿不到原始宿主函数或 Dart 对象。
// 入口同步返回 {type, ...}，续跑时第二参数为上一步的 continuation。
const _bootstrap = r'''
(() => {
  'use strict';
  const bridge = globalThis.__bridge;
  delete globalThis.__bridge;
  const parse = JSON.parse, stringify = JSON.stringify, own = Object.hasOwn;
  const expose = (name, value) => Object.defineProperty(globalThis, name,
    {value, writable: false, configurable: false});
  let source;
  expose('defineMangaSource', Object.freeze(value => {
    if (source || !value || typeof value !== 'object') throw Error();
    source = Object.freeze(value);
  }));
  for (const name of ['domParse','domSelect','domSelectOne','domText','domAttr','domInnerHtml','domOuterHtml',
                      'sha256','hmacSha256','md5','sha1','hmacSha1','aesDecrypt','hexEncode','hexDecode',
                      'base64Encode','base64Decode','base64EncodeHex','base64DecodeHex',
                      'urlResolve','urlEncode','urlDecode','inflateRaw','gzipDecompress','extractNextJs']) {
    expose('__' + name, Object.freeze((...args) => {
      const result = bridge(name, stringify(args));
      if (result == null) throw Error('Invalid argument');
      return parse(result);
    }));
  }
  for (const fn of [function(){}, async function(){}, function*(){}, async function*(){}]) {
    Object.defineProperty(Object.getPrototypeOf(fn),'constructor',
      {value:undefined,writable:false,configurable:false});
  }
  expose('eval', undefined);
  expose('Function', undefined);
  for (const value of [Object.prototype, Array.prototype, JSON, globalThis]) Object.freeze(value);
  return (name, input, state) => {
    if (source && name === 'pages' && !own(source, name)) name = 'getPageList';
    if (!source || !own(source,name)) throw Error();
    return stringify(source[name](parse(input), parse(state)));
  };
})();
''';

// 在解压器每次输出时核对字节数，超限立即终止，避免先分配整个解压结果。
final class _InflatedBytes extends ByteConversionSinkBase {
  _InflatedBytes(this.reject);
  final Never Function() reject;
  final bytes = BytesBuilder(copy: false);

  @override
  void add(List<int> chunk) {
    if (bytes.length + chunk.length > 4 << 20) reject();
    bytes.add(chunk);
  }

  @override
  void close() {}
}

final class _Helpers {
  _Helpers(this._deadline);
  final Duration _deadline;
  final _watch = Stopwatch();
  final _nodes = <Element>[];
  int _parses = 0;
  int _bytes = 0;
  int _calls = 0;
  bool exhausted = false;

  Never _limit() {
    exhausted = true;
    throw const FormatException();
  }

  int _handle(Element element) {
    if (_nodes.length >= 8192) _limit();
    _nodes.add(element);
    return _nodes.length - 1;
  }

  String? call(String name, String encoded) {
    try {
      if (exhausted || _watch.elapsed >= _deadline || ++_calls > 4096 || encoded.length > 4 << 20) _limit();
      final args = decodeMangaRemoteJson(encoded) as List<Object?>;
      if (name == 'extractNextJs') return _extractNextJs(args.single as String);
      final value = _invoke(name, args);
      final result = jsonEncode(value);
      if (result.length > 4 << 20) _limit();
      return result;
    } catch (_) {
      return null;
    }
  }

  // 先拼接 Flight 字符串，单条记录可能跨多次 push。只读字面量，不执行页面脚本。
  String _flightChunks(String input) {
    final prefix = RegExp(r'''\bself\.__next_f\.push\s*\(\s*\[\s*\d+\s*,\s*["']''');
    final suffix = RegExp(r'\s*\]\s*\)');
    final escapes = RegExp(r'\\x([\da-fA-F]{2})|\\.|"');
    final chunks = StringBuffer();
    var end = 0;
    for (final match in prefix.allMatches(input).take(4096)) {
      if (_watch.elapsed >= _deadline) _limit();
      if (match.start < end) continue;
      final quote = input.codeUnitAt(match.end - 1);
      end = match.end;
      while (end < input.length && input.codeUnitAt(end) != quote) {
        end += input.codeUnitAt(end) == 92 ? 2 : 1;
      }
      if (end >= input.length) break;
      if (suffix.matchAsPrefix(input, end + 1) == null) continue;
      var body = input.substring(match.end, end);
      if (quote == 39 || body.contains(r'\x') || body.contains(r"\'")) {
        body = body.replaceAllMapped(escapes, (token) {
          if (_watch.elapsed >= _deadline) _limit();
          if (token[1] != null) return '\\u00${token[1]}';
          return switch (token[0]) {
            '"' => r'\"',
            r"\'" => "'",
            _ => token[0]!,
          };
        });
      }
      try {
        chunks.write(jsonDecode('"$body"') as String);
      } on FormatException {
        // 损坏的块不影响后面的独立记录。
      }
    }
    return chunks.toString();
  }

  String _extractNextJs(String input) {
    const limit = 2 << 20;
    final size = utf8.encode(input).length;
    _bytes += size;
    if (size > limit || _bytes > 8 << 20) _limit();
    final result = StringBuffer('[');
    var count = 0;
    var total = 2; // 外层数组括号

    // 单向扫描，跳过引号内的括号。限制深度后才交给 JSON 编解码器。
    void collect(String text, {bool data = false}) {
      final record = RegExp(r'[a-fA-F\d]+:');
      var depth = 0;
      var start = 0;
      var quoted = false;
      var tooDeep = false;
      var attempts = 0;
      for (var index = 0; index < text.length; index++) {
        if (index % 16384 == 0 && _watch.elapsed >= _deadline) _limit();
        final code = text.codeUnitAt(index);
        if (!data && code == 10 && record.matchAsPrefix(text, index + 1) != null) {
          // 上一行被截断时，从下一条 Flight 记录恢复。
          depth = 0;
          quoted = tooDeep = false;
        } else if (quoted && code == 92) {
          index++;
        } else if (code == 34) {
          quoted = !quoted;
        } else if (!quoted && (code == 123 || code == 91)) {
          if (depth++ == 0) start = index;
          if (depth > 64) tooDeep = true;
        } else if (!quoted && depth > 0 && (code == 125 || code == 93)) {
          if (--depth != 0) continue;
          if (data && (start != 0 || index != text.length - 1 || code != 125)) return;
          if (++attempts > 4096) return;
          if (tooDeep) {
            tooDeep = false;
            continue;
          }
          try {
            final value = decodeMangaRemoteJson(text.substring(start, index + 1));
            final encoded = jsonEncode(value);
            total += utf8.encode(encoded).length + (count == 0 ? 0 : 1);
            if (total > limit) return;
            if (count > 0) result.write(',');
            result.write(encoded);
            if (++count == 128) return;
          } on FormatException {
            continue;
          } on JsonUnsupportedObjectError {
            // JSON 数值超出浮点范围时不能再编码。
            continue;
          }
        }
      }
    }

    final id = RegExp(r'''\s[iI][dD]\s*=\s*(?:"__NEXT_DATA__"|'__NEXT_DATA__'|__NEXT_DATA__(?=[\s>]))''');
    for (final tag in RegExp(r'<script\b[^<>]*>', caseSensitive: false).allMatches(input)) {
      if (_watch.elapsed >= _deadline) _limit();
      if (!id.hasMatch(tag[0]!)) continue;
      final end = input.indexOf(RegExp(r'</script\s*>', caseSensitive: false), tag.end);
      if (end >= 0) collect(input.substring(tag.end, end).trim(), data: true);
      break;
    }
    if (total <= limit) collect(_flightChunks(input));
    return (result..write(']')).toString();
  }

  String _hex(Uint8List bytes) {
    if (bytes.length > 2 << 20) _limit();
    const digits = '0123456789abcdef';
    final output = Uint8List(bytes.length * 2);
    for (var i = 0; i < bytes.length; i++) {
      output[2 * i] = digits.codeUnitAt(bytes[i] >> 4);
      output[2 * i + 1] = digits.codeUnitAt(bytes[i] & 15);
    }
    return String.fromCharCodes(output);
  }

  Uint8List _fromHex(String text) {
    if (text.length.isOdd) throw const FormatException();
    int digit(int code) {
      if (code >= 48 && code <= 57) return code - 48;
      code |= 32;
      if (code >= 97 && code <= 102) return code - 87;
      throw const FormatException();
    }
    final bytes = Uint8List(text.length ~/ 2);
    for (var i = 0; i < bytes.length; i++) {
      bytes[i] = digit(text.codeUnitAt(i * 2)) << 4 | digit(text.codeUnitAt(i * 2 + 1));
    }
    return bytes;
  }

  Uint8List _keyBytes(String value) {
    if (value.startsWith('hex:')) return _fromHex(value.substring(4));
    if (value.startsWith('base64:')) return base64Decode(value.substring(7));
    return utf8.encode(value.startsWith('utf8:') ? value.substring(5) : value);
  }

  Object? _invoke(String name, List<Object?> args) {
    String arg(int index) => args[index] as String;
    String? optional(int index) => args.length > index ? args[index] as String? : null;
    Uint8List bytes(int index) => utf8.encode(arg(index));
    switch (name) {
      case 'domParse':
        _bytes += bytes(0).length;
        // 另限标签数量，避免短文本构造巨量节点。
        if (++_parses > 8 || _bytes > 8 << 20 || '<'.allMatches(arg(0)).skip(16384).isNotEmpty) _limit();
        return _handle(html.parse(arg(0)).documentElement!);
      case 'domSelect':
        if (arg(1).length > 256) _limit();
        return _nodes[args[0] as int].querySelectorAll(arg(1)).map(_handle).toList();
      case 'domSelectOne':
        if (arg(1).length > 256) _limit();
        final element = _nodes[args[0] as int].querySelector(arg(1));
        return element == null ? null : _handle(element);
      case 'domInnerHtml':
        return _nodes[args[0] as int].innerHtml;
      case 'domOuterHtml':
        return _nodes[args[0] as int].outerHtml;
      case 'domText':
        return _nodes[args[0] as int].text.trim();
      case 'domAttr':
        return _nodes[args[0] as int].attributes[arg(1)];
      case 'md5':
        return md5.convert(bytes(0)).toString();
      case 'sha1':
        return sha1.convert(bytes(0)).toString();
      case 'hmacSha1':
        return Hmac(sha1, bytes(0)).convert(bytes(1)).toString();
      case 'sha256':
        return sha256.convert(bytes(0)).toString();
      case 'hmacSha256':
        return Hmac(sha256, bytes(0)).convert(bytes(1)).toString();
      case 'aesDecrypt':
        final iv = optional(2);
        final plain = mangaAesDecrypt(
          base64Decode(arg(0)), _keyBytes(arg(1)),
          iv: iv == null || iv.isEmpty ? null : _keyBytes(iv),
          mode: optional(3) ?? 'cbc', padding: optional(4) ?? 'pkcs7',
        );
        return switch (optional(5)) {
          null || 'utf8' => utf8.decode(plain),
          'hex' => _hex(plain),
          'base64' => base64Encode(plain),
          _ => throw const FormatException(),
        };
      case 'hexEncode':
        return _hex(bytes(0));
      case 'hexDecode':
        return utf8.decode(_fromHex(arg(0)));
      case 'base64Encode':
        return base64Encode(bytes(0));
      case 'base64Decode':
        return utf8.decode(base64Decode(arg(0)));
      case 'base64EncodeHex':
        return base64Encode(_fromHex(arg(0)));
      case 'base64DecodeHex':
        return _hex(base64Decode(arg(0)));
      case 'urlResolve':
        return Uri.parse(arg(0)).resolve(arg(1)).toString();
      case 'urlEncode':
        return Uri.encodeQueryComponent(arg(0));
      case 'urlDecode':
        return Uri.decodeQueryComponent(arg(0));
      case 'inflateRaw':
      case 'gzipDecompress':
        final decoder = name == 'inflateRaw' ? ZLibDecoder(raw: true) : gzip.decoder;
        final sink = _InflatedBytes(_limit);
        decoder.startChunkedConversion(sink)
          ..add(base64Decode(arg(0)))
          ..close();
        return utf8.decode(sink.bytes.takeBytes());
      default:
        throw const FormatException();
    }
  }
}

typedef _Job = ({int slot, String script, String method, String input, String? state, Duration budget});
typedef _Outcome = ({String? json, MangaErrorCode? error, Duration elapsed, bool preempted});

_Outcome _compute(_Job job) {
  final engine = FlutterQjs(
    hostSlotId: job.slot,
    memoryLimit: 32 << 20,
    stackSize: 1 << 20,
    timeout: job.budget.inMilliseconds,
    callBudget: job.budget,
    hostPromiseRejectionHandler: (_) {},
    moduleHandler: (_) => '',
  );
  final helpers = _Helpers(job.budget);
  try {
    engine.setGlobal('__bridge', helpers.call);
    final entry = engine.evaluate<JSInvokable>(_bootstrap);
    try {
      // 可信引导完成后再计费。扩展顶层代码和入口共用同一预算，不能借初始化逃逸。
      engine.beginCallBudget();
      helpers._watch.start();
      // 即使源码尾部另有表达式，也不把脚本对象或 Promise 直接跨桥转换。
      engine.evaluate<dynamic>('void function(){"use strict";\n${job.script}\n}();\nvoid 0;');
      final result = entry.invoke([job.method, job.input, job.state ?? 'null']);
      final elapsed = engine.executionTime;
      if (helpers.exhausted || elapsed >= job.budget || engine.hasPendingTasks ||
          result is! String || utf8.encode(result).length > 2 << 20) {
        return (json: null, error: MangaErrorCode.budgetExceeded, elapsed: elapsed, preempted: false);
      }
      return (json: result, error: null, elapsed: elapsed, preempted: false);
    } finally {
      entry.free();
    }
  } catch (error) {
    // 原生时限按整毫秒设置，executionTime 取自同一累加器。时限前的真实中断只可能
    // 来自槽位抢占或主动取消，后者由监督方优先处理。脚本伪造异常文字不能触发重跑。
    final interrupted = engine.wasInterrupted;
    final elapsed = engine.executionTime;
    final limited =
        interrupted || helpers.exhausted ||
        error is JSError && RegExp('budget|interrupted|memory|stack overflow').hasMatch(error.message);
    return (
      json: null,
      error: limited ? MangaErrorCode.budgetExceeded : MangaErrorCode.corrupt,
      elapsed: elapsed,
      preempted: interrupted && !helpers.exhausted && elapsed.inMilliseconds < job.budget.inMilliseconds,
    );
  } finally {
    engine.close();
  }
}

Future<void> _loop(SendPort parent) async {
  final token = FlutterQjs.createHostWorker();
  final inbox = ReceivePort();
  try {
    parent.send((inbox.sendPort, token.id));
    await for (final message in inbox) {
      if (message == null) break;
      final job = message as _Job;
      late _Outcome outcome;
      try {
        outcome = _compute(job);
      } finally {
        FlutterQjs.finishHostSlotJob(job.slot);
      }
      parent.send(outcome);
    }
  } finally {
    token.dispose();
    inbox.close();
  }
}

final class _Ticket {
  HostExecutionLease? lease;
  bool cancelled = false;
  void stop() {
    cancelled = true;
    lease?.interrupt();
  }

  static void listen(Future<void> signal, WeakReference<_Ticket> ref) {
    void stop(Object? _) => ref.target?.stop();
    unawaited(signal.then<void>(stop, onError: stop));
  }
}

// 一份工作区复用一个 worker。启动、排队、状态解析和联网均在槽位之外。
// 监督方只持本次 lease，取消不会误伤后来取得槽位的教务。
final class _Worker {
  final _lock = Lock();
  final _tickets = <_Ticket, String>{};
  final _exited = Completer<void>();
  SendPort? _port;
  Isolate? _worker;
  int _workerId = 0;
  Completer<_Outcome>? _active;
  bool _closed = false;
  bool _failed = false;

  Future<void> _start() async {
    final ready = Completer<void>();
    final messages = ReceivePort();
    messages.listen((dynamic message) {
      if (message == null) {
        _failed = true;
        FlutterQjs.markHostWorkerExited(_workerId);
        if (!ready.isCompleted) ready.complete();
        final active = _active;
        if (active != null && !active.isCompleted) {
          active.complete((json: null, error: MangaErrorCode.hostExited, elapsed: Duration.zero, preempted: false));
        }
        messages.close();
        _exited.complete();
      } else if (message is (SendPort, int)) {
        _port = message.$1;
        _workerId = message.$2;
        ready.complete();
      } else if (message is _Outcome) {
        _active?.complete(message);
      }
    });
    try {
      _worker = await Isolate.spawn(_loop, messages.sendPort, onExit: messages.sendPort, onError: messages.sendPort);
      await ready.future;
    } catch (_) {
      messages.close();
      _failed = true;
    }
  }

  Future<MangaScriptStepResult> run(
    MangaRequest request,
    String script,
    String method,
    String input,
    String? state,
    _Budget budget,
  ) async {
    final ticket = _Ticket();
    _tickets[ticket] = request.requestId;
    _Ticket.listen(request.cancel, WeakReference(ticket));
    try {
      final outcome = await _lock.synchronized(() async {
        _Outcome fail(MangaErrorCode code) => (json: null, error: code, elapsed: Duration.zero, preempted: false);
        var retries = 0;
        while (true) {
          if (_closed || ticket.cancelled) return fail(MangaErrorCode.cancelled);
          if (_failed || FlutterQjs.abandonedHostExecutions != 0) return fail(MangaErrorCode.hostExited);
          final limit = budget.stepLimit;
          if (limit.inMilliseconds < 1) {
            return fail(budget.left.inMilliseconds < 1 ? MangaErrorCode.timeout : MangaErrorCode.budgetExceeded);
          }
          if (_port == null) {
            await _start();
            continue;
          }
          final lease = FlutterQjs.acquireHostLease(priority: HostPriority.manga);
          if (lease == null) {
            await Future<void>.delayed(const Duration(milliseconds: 3));
            continue;
          }
          final response = _active = Completer<_Outcome>();
          ticket.lease = lease;
          try {
            lease.armWorker(_workerId);
            _port!.send((slot: lease.id, script: script, method: method, input: input, state: state, budget: limit));
            final result = await response.future.timeout(
              limit + const Duration(milliseconds: 120),
              onTimeout: () {
                lease.interrupt();
                lease.abandon();
                _failed = true;
                // 禁止在同步 FFI 回调期间使用 Isolate.immediate，否则跨 Pointer.fromFunction 栈展开会触发 VM SIGSEGV。
                _worker?.kill(priority: Isolate.beforeNextEvent);
                return fail(MangaErrorCode.hostExited);
              },
            );
            budget.spent += result.elapsed;
            if (!result.preempted) return result;
            // finally 先交还租约。只重跑本步纯计算，复用原输入和续跑状态，不重发请求。
            if (++retries > 2) return fail(MangaErrorCode.timeout);
          } finally {
            ticket.lease = null;
            lease.release();
            _active = null;
          }
        }
      });
      if (ticket.cancelled || _closed) return const Fail(MangaErrorCode.cancelled);
      if (outcome.error case final error?) return Fail(error);
      if (budget.left <= Duration.zero) return const Fail(MangaErrorCode.timeout);
      if (budget.spent >= budget.computeLimit) return const Fail(MangaErrorCode.budgetExceeded);
      return _parseStep(outcome.json!);
    } on FormatException {
      return const Fail(MangaErrorCode.restricted);
    } catch (_) {
      return const Fail(MangaErrorCode.corrupt);
    } finally {
      _tickets.remove(ticket);
    }
  }

  void cancel(String? requestId) {
    for (final entry in _tickets.entries) {
      if (requestId == null || entry.value == requestId) entry.key.stop();
    }
  }

  Future<void> close() async {
    _closed = true;
    cancel(null);
    await _lock.synchronized(() async {
      if (_worker == null || _exited.isCompleted) return;
      _port?.send(null);
      await _exited.future.timeout(
        const Duration(seconds: 1),
        onTimeout: () {
          // 同步 FFI 回调未退栈时用 beforeNextEvent，避免跨原生回调栈展开触发 VM SIGSEGV。
          _worker?.kill(priority: Isolate.beforeNextEvent);
        },
      );
    });
  }
}

MangaScriptStepResult _parseStep(String raw) {
  final value = decodeMangaRemoteJson(raw) as Map<String, dynamic>;
  switch (value['type']) {
    case 'NeedHttp':
      final plan = value['plan'] as Map<String, dynamic>;
      if (plan['purpose'] != null && plan['purpose'] != 'metadata') throw const FormatException();
      final headers = plan['headers'] ?? const <String, String>{};
      if (headers is! Map<String, Object?> ||
          headers.length > MangaPluginManifest.maxRequestHeaders ||
          headers.values.any((v) => v is! String)) {
        throw const FormatException();
      }
      final encoding = plan['responseEncoding'] ?? 'utf-8';
      if (encoding is! String) throw const FormatException();
      return NeedHttp(
        MangaHttpPlan(
          method: plan['method'] as String,
          uri: Uri.parse(plan['uri'] as String),
          headers: headers.cast<String, String>(),
          body: plan['body'] as String?,
          responseEncoding: encoding,
        ),
        jsonEncode(value['continuation']),
      );
    case 'NeedInteraction':
      return NeedInteraction(value['handle'] as String);
    case 'Done':
      return Done(jsonEncode(value['value']));
    case 'Fail':
      return Fail(
        MangaErrorCode.values.firstWhere((code) => code.name == value['code'], orElse: () => MangaErrorCode.corrupt),
      );
    default:
      return const Fail(MangaErrorCode.corrupt);
  }
}

final class _Budget {
  _Budget(this.request, {bool chapters = false})
    : maxSteps = chapters ? 24 : 10,
      maxCalls = chapters ? 20 : 8,
      computeLimit = Duration(seconds: chapters ? 4 : 2);
  final MangaRequest request;
  final int maxSteps;
  final int maxCalls;
  final Duration computeLimit;
  static const _stepLimit = Duration(milliseconds: 300);
  final _watch = Stopwatch()..start();
  Duration spent = Duration.zero;
  int calls = 0;
  Duration get left {
    final wall = const Duration(seconds: 45) - _watch.elapsed;
    final remaining = request.remaining;
    return remaining < wall ? remaining : wall;
  }

  Duration get stepLimit {
    final compute = computeLimit - spent;
    final wall = left;
    final remaining = compute < wall ? compute : wall;
    return remaining > _stepLimit ? _stepLimit : remaining;
  }
}

final class QuickJsMangaScriptArbiter implements MangaScriptArbiter {
  QuickJsMangaScriptArbiter(this.script) : _worker = _Worker(), _budget = null;
  QuickJsMangaScriptArbiter._(this.script, this._worker, this._budget);
  final String script;
  final _Worker _worker;
  final _Budget? _budget;

  @override
  Future<MangaScriptStepResult> step(
    MangaRequest request,
    MangaSourceKey source,
    String entrypoint, {
    required String inputJson,
    String? continuation,
  }) {
    if (source.runtimeKind != MangaRuntimeKind.javascript ||
        script.length > 1 << 20 ||
        inputJson.length > 5 << 20 ||
        (continuation?.length ?? 0) > 65536) {
      return Future.value(const Fail(MangaErrorCode.restricted));
    }
    return _worker.run(request, script, entrypoint, inputJson, continuation, _budget ?? _Budget(request));
  }

  @override
  Future<void> cancel(String requestId) async => _worker.cancel(requestId);
  Future<void> close() => _worker.close();
}

const _restricted = MangaRemoteException('扩展请求不在允许范围内', code: MangaErrorCode.restricted);
const _cancelled = MangaRemoteException('请求已取消', code: MangaErrorCode.cancelled);
const _limit = MangaRemoteException('扩展超出调用限额', code: MangaErrorCode.budgetExceeded);

final class MangaScriptExecutor {
  MangaScriptExecutor({required NetworkPolicy network, http.Client? client, DateTime Function()? now})
    : _http = MangaRemoteHttp(network: network, client: client, now: now),
      _shared = false;
  MangaScriptExecutor.shared(this._http) : _shared = true;
  final MangaRemoteHttp _http;
  final bool _shared;
  final _worker = _Worker();
  bool _closed = false;

  static Set<String> _challengeHosts(MangaPluginManifest manifest, String host) => {
    if (MangaChallengeSession.isValidHost(host)) host,
    for (final rule in manifest.network)
      if (rule.origin.scheme == 'https' && MangaChallengeSession.isValidHost(rule.origin.host))
        rule.origin.host,
  }.take(MangaChallengeSession.maxHosts).toSet();

  // [人工决策-2026-12-24 17:20:00] 按实际失败页完整地址打开验证窗口，仅在内存中传递。
  // 未发起网络请求的交互沿用清单入口。浏览器只能导航到清单准许 GET 的 HTTPS 地址。
  static Uri? _challengePage(MangaPluginManifest manifest, String purpose, Uri? page) {
    for (final rule in manifest.network) {
      if (!rule.origin.isScheme('https') || rule.purpose != purpose || !rule.methods.contains('GET')) continue;
      if (page == null) return rule.origin.replace(path: rule.pathPrefix);
      if (rule.allows(page, 'GET', purpose)) return page;
    }
    return null;
  }

  Future<Object?> execute(
    MangaRequest request,
    MangaPluginPackage package,
    MangaPluginSourceDef source,
    String entrypoint,
    Map<String, dynamic> input, {
    MangaSnapshotCache? cache,
    void Function(MangaHttpPlan plan, MangaRemoteResponse response, String body)? onResponse,
  }) async {
    final manifest = package.manifest;
    if (!manifest.sources.contains(source) || !source.capabilities.any((item) => item.name == entrypoint)) {
      throw _restricted;
    }
    final key = MangaSourceKey(
      runtimeKind: MangaRuntimeKind.javascript,
      issuerOrInstance: source.instanceId,
      packageId: manifest.id,
      stableKey: source.stableId,
    );
    final budget = _Budget(request, chapters: entrypoint == 'chapters');
    final arbiter = QuickJsMangaScriptArbiter._(package.script, _worker, budget);
    final preferences = input['preferences'];
    final args = <String, dynamic>{
      ...input,
      'source': source.stableId,
      'preferences': {
        for (final pref in source.preferences)
          if (!pref.sensitive)
            pref.id: preferences is Map<String, dynamic>
                ? preferences[pref.id] ?? pref.defaultValue
                : pref.defaultValue,
      },
    };
    String operation() => sha256.convert(utf8.encode(jsonEncode([package.sha256, entrypoint, input]))).toString();
    final manual = request.userInitiated && MangaChallengeRequest.allowsPolicy(_http.network) &&
        (request.purpose == MangaPurpose.browse || request.purpose == MangaPurpose.read);
    if (manual) {
      final interaction = MangaChallengeRequest.takeInteraction(source.instanceId, operation);
      if (interaction != null) args['interaction'] = interaction;
    }
    Uri? lastPage;
    MangaRemoteException interaction([String? handle]) {
      final target = manual ? _challengePage(manifest, 'metadata', lastPage) : null;
      return MangaRemoteException(
        '图源需要手动验证',
        code: MangaErrorCode.challengeRequired,
        challenge: target == null ? null : MangaChallengeRequest(
          sourceId: source.instanceId, sourceName: source.name, targetUrl: target,
          allowedHosts: _challengeHosts(manifest, target.host),
          reason: MangaChallengeReason.interaction, handle: handle, operation: handle == null ? null : operation(),
        ),
      );
    }

    String? continuation;
    for (var index = 0; index < budget.maxSteps; index++) {
      final result = await arbiter.step(
        request,
        key,
        entrypoint,
        inputJson: jsonEncode(args),
        continuation: continuation,
      );
      switch (result) {
        case Fail(:final code):
          if (code == MangaErrorCode.challengeRequired) throw interaction();
          throw MangaRemoteException('扩展执行失败', code: code);
        case NeedInteraction(:final handle):
          // handle 只标识本次操作，不把它当作网址或脚本。入口来自已获授权的 GET 规则。
          if (!RegExp(r'^[a-zA-Z0-9_:.~-]{1,128}$').hasMatch(handle)) {
            throw const MangaRemoteException('图源验证标记无效', code: MangaErrorCode.corrupt);
          }
          throw interaction(handle);
        case Done(:final value):
          return decodeMangaRemoteJson(value);
        case NeedHttp(:final plan):
          continuation = result.continuation;
          final response = await _send(
            budget, manifest, source, plan, 'metadata', cache: cache,
            waitForWindow: const {'details', 'chapters', 'pages', 'resolveImage'}.contains(entrypoint),
          );
          lastPage = response.uri;
          try {
            final body = switch (plan.responseEncoding) {
              'utf-8' => utf8.decode(response.bytes),
              'utf-8-lossy' => utf8.decode(response.bytes, allowMalformed: true),
              'latin1' => latin1.decode(response.bytes),
              'base64' => base64Encode(response.bytes),
              _ => throw const FormatException(),
            };
            onResponse?.call(plan, response, body);
            args['response'] = {
              'status': response.statusCode,
              'uri': response.uri.toString(),
              'body': body,
              'headers': {
                for (final key in const [
                  'content-type', 'date', 'etag', 'last-modified', 'retry-after', 'x-total-count', 'x-page', 'x-pages',
                ])
                  key: ?response.headers[key],
              },
            };
          } on FormatException {
            throw const MangaRemoteException('扩展响应编码无效', code: MangaErrorCode.corrupt);
          }
      }
    }
    throw _limit;
  }

  Future<List<MangaRemotePageItem>> pages(
    MangaRequest request,
    MangaPluginPackage package,
    MangaPluginSourceDef source,
    String mangaKey,
    String chapterKey, {
    Map<String, String> preferences = const {},
  }) async => (await executePages(
    request, package, source, mangaKey, chapterKey, preferences: preferences,
  )).items;

  /// 供开发回放工具复现宿主正文归属核对，生产调用不开启 verifyManhuazhijiaReader。
  Future<({Object? raw, List<MangaRemotePageItem> items})> executePages(
    MangaRequest request,
    MangaPluginPackage package,
    MangaPluginSourceDef source,
    String mangaKey,
    String chapterKey, {
    Map<String, String> preferences = const {},
    bool verifyManhuazhijiaReader = false,
  }) async {
    // 漫画之家返回的是纯地址。独立保留本次章节 GET 的证据，不接受脚本自报的映射。
    final verifyReader = (source.verifiedPluginHub || verifyManhuazhijiaReader) &&
        source.pluginId == 'community.zh.manhuazhijia';
    String? reader;
    void capture(MangaHttpPlan plan, MangaRemoteResponse response, String body) {
      final target = Uri.https('www.manhuazhijia.cc', '/chapter/$chapterKey');
      if (plan.method == 'GET' && plan.uri == target && response.statusCode == 200 &&
          (response.uri == target || response.uri == target.replace(path: '${target.path}/'))) {
        if (reader != null) throw _invalidResult;
        reader = body;
      }
    }
    final raw = await execute(request, package, source, 'pages', {
      'mangaKey': mangaKey, 'chapterKey': chapterKey, 'preferences': preferences,
    }, onResponse: verifyReader ? capture : null);
    final directory = reader == null ? null : await _readerDirectory(reader!, mangaKey, chapterKey);
    if (_closed) throw _cancelled;
    return (
      raw: raw,
      items: _decodePages(package.manifest, raw, source, mangaKey, chapterKey, directory,
          verifyManhuazhijiaReader: verifyManhuazhijiaReader),
    );
  }

  Future<MangaRemotePageItem> resolveImage(
    MangaRequest request,
    MangaPluginPackage package,
    MangaPluginSourceDef source,
    MangaRemotePageItem page, {
    Map<String, String> preferences = const {},
  }) async {
    if (!source.capabilities.contains(MangaPluginCapability.resolveImage)) return page;
    final result = await execute(request, package, source, 'resolveImage', {
      'uri': page.uri.toString(), 'preferences': preferences,
    });
    final manifest = package.manifest;
    final resolved = manifest.decodePage(result, owner: page.owner);
    return MangaRemotePageItem(
      uri: resolved.uri,
      owner: page.owner,
      headers: Map.unmodifiable({...page.headers, ...resolved.headers}),
      decrypt: resolved.decrypt ?? page.decrypt,
      descramble: resolved.descramble ?? page.descramble,
    );
  }

  Future<Uint8List> image(
    MangaRequest request,
    MangaPluginPackage package,
    MangaPluginSourceDef source,
    Uri uri, {
    Map<String, String> headers = const {},
    MangaImageDecryptSpec? decrypt,
    MangaPageOwner? owner,
  }) async {
    const catalog = {
      MangaPluginCapability.popular, MangaPluginCapability.latest,
      MangaPluginCapability.search, MangaPluginCapability.details, MangaPluginCapability.resolveLink,
    };
    final cover = request.purpose == MangaPurpose.browse && source.capabilities.any(catalog.contains);
    if (!package.manifest.sources.contains(source) || !cover && !source.capabilities.contains(MangaPluginCapability.pages)) {
      throw _restricted;
    }
    final plan = MangaHttpPlan(method: 'GET', uri: uri, headers: headers, image: true);
    final result = await _send(_Budget(request), package.manifest, source, plan, 'image', decrypt: decrypt, owner: owner);
    checkMangaImageBytes(result.bytes, uri, finalUri: result.uri,
        verifiedBaoziSource: source.verifiedPluginHub && isBaoziSource(source.pluginId));
    return result.bytes;
  }

  Future<MangaRemoteResponse> _send(
    _Budget budget,
    MangaPluginManifest manifest,
    MangaPluginSourceDef source,
    MangaHttpPlan plan,
    String purpose, {
    MangaSnapshotCache? cache,
    bool waitForWindow = false,
    MangaImageDecryptSpec? decrypt,
    MangaPageOwner? owner,
  }) =>
      _http.script(
        budget.request,
        manifest,
        plan,
        sourceId: source.instanceId,
        cache: cache,
        image: purpose == 'image',
        decrypt: decrypt,
        timeout: budget.left,
        challenge: (uri, _) {
          if (_challengePage(manifest, purpose, uri) == null) return null;
          return MangaChallengeRequest(
            sourceId: source.instanceId, sourceName: source.name,
            targetUrl: uri,
            allowedHosts: _challengeHosts(manifest, uri.host),
            reason: MangaChallengeReason.protectedPage,
          );
        },
        authorize: (uri, method, now) {
          if (_closed) throw _cancelled;
          owner?.check(uri);
          if (budget.calls >= budget.maxCalls) throw _limit;
          // [人工决策-2026-12-24 17:20:00] 封面可用全部窗口。并发读图或下载只在发送前等候，不重试 429。
          final wait = _http.reservePluginRequest(
            manifest,
            now,
            wait: method == 'GET' && (waitForWindow || purpose == 'image'),
          );
          if (wait != null) return wait;
          budget.calls++;
          return null;
        },
      );

  Future<void> close() async {
    _closed = true;
    if (!_shared) _http.close();
    await _worker.close();
  }
}

// 工作区与离线开发工具共用脚本返回值校验。临时地址和请求头只能留在内存中。
const _invalidResult = MangaRemoteException('漫画扩展或图源数据无效', code: MangaErrorCode.corrupt);
final _safeKey = RegExp(r'^[a-zA-Z0-9_:.~-]{1,512}$');

bool validMangaScriptKey(String key) => _safeKey.hasMatch(key);

// 粘贴的是站点页面，路径可以不同于 API。后续 NeedHttp 仍逐跳按完整规则授权。
Uri? parseMangaScriptLink(MangaPluginManifest manifest, String url) {
  if (url.length > 8192 || !validMangaHttpAuthority(url) || url.contains(RegExp(r'[\s\\\x00-\x1f\x7f]'))) {
    return null;
  }
  final uri = Uri.tryParse(url);
  if (uri == null) return null;
  final target = uri.removeFragment();
  return manifest.network.any((rule) => rule.purpose == 'metadata' && rule.allowsOrigin(target)) ? uri : null;
}

({String? mangaKey, MangaRemoteCatalogPage? catalog}) decodeMangaScriptLink(
  MangaPluginManifest manifest,
  Object? value,
) {
  if (value == null) return (mangaKey: null, catalog: const MangaRemoteCatalogPage(items: []));
  if (value is Map<String, Object?> && value.containsKey('items')) {
    if (value.keys.any((key) => key != 'items' && key != 'nextCursor')) throw _invalidResult;
    return (mangaKey: null, catalog: decodeMangaScriptCatalog(manifest, value));
  }
  final key = switch (value) {
    String key => key,
    {'mangaKey': final String key} || {'key': final String key} when value.length == 1 => key,
    _ => throw _invalidResult,
  };
  if (!validMangaScriptKey(key)) throw _invalidResult;
  return (mangaKey: key, catalog: null);
}

bool _validText(String text, {int maxLength = 512}) {
  if (!safeMangaTitle(text, maxLength: maxLength)) return false;
  // 大批简介可能含连续的左尖括号，避免逐个起点重复扫描余下全文。
  final start = text.indexOf('<');
  return start < 0 || text.lastIndexOf('>') <= start + 1;
}

String? _description(Object? value) {
  if (value is! String) return null;
  final text = value.replaceAll('\r', '').trim();
  return _validText(text.replaceAll('\n', ' '), maxLength: 4096) ? text : null;
}

MangaRemoteMangaItem decodeMangaScriptItem(
  MangaPluginManifest manifest,
  Object? raw, {
  bool chapter = false,
  MangaRemoteMangaItem? summary,
}) {
  if (raw case {'key': final String key, 'title': final String title}
      when validMangaScriptKey(key) && _validText(title)) {
    if (chapter) return MangaRemoteMangaItem(id: key, title: title);
    final author = raw['author'];
    final tags = raw['tags'] ?? raw['genre'];
    return MangaRemoteMangaItem(
      id: key,
      title: title,
      chapterCount: switch (raw['chapterCount']) {
        final int count when count >= 0 && count <= mangaLocalEntries => count,
        _ => summary?.chapterCount,
      },
      author: author is String && _validText(author) ? author : null,
      cover: manifest.decodeCover(raw['cover'] ?? raw['coverUrl']) ?? summary?.cover,
      description: _description(raw['description'] ?? raw['synopsis']) ?? summary?.description,
      status: MangaStatus.values.where((s) => s.name == raw['status']).firstOrNull,
      tags: {
        if (tags is List<Object?>)
          for (final tag in tags.take(64).whereType<String>())
            if (_validText(tag)) tag,
      },
    );
  }
  throw _invalidResult;
}

MangaRemoteCatalogPage decodeMangaScriptCatalog(MangaPluginManifest manifest, Object? result) {
  if (result is! Map<String, Object?>) throw _invalidResult;
  final items = result['items'];
  final next = result['nextCursor'];
  if (items is! List<Object?> || items.length > 500 ||
      next != null && (next is! String || !safeMangaRemoteText(next))) {
    throw _invalidResult;
  }
  return MangaRemoteCatalogPage(
    items: [for (final item in items) decodeMangaScriptItem(manifest, item)],
    nextCursor: next as String?,
  );
}

List<MangaRemoteChapterItem> decodeMangaScriptChapters(
  MangaPluginManifest manifest,
  Object? raw, {
  List<int>? dates,
}) {
  if (raw is! List<Object?> || raw.isEmpty || raw.length > mangaLocalEntries) throw _invalidResult;
  final result = <MangaRemoteChapterItem>[];
  for (final row in raw) {
    if (row is! Map<String, Object?>) throw _invalidResult;
    final item = decodeMangaScriptItem(manifest, row, chapter: true);
    final number = double.tryParse('${row['number']}') ?? recognizeChapter(item.title).chapterNumber;
    final date = row['uploadDate'] ?? 0;
    if (!number.isFinite || date is! int || date < 0 || date > 8640000000000000) throw _invalidResult;
    String? scanlator;
    if ((row['scanlator'] ?? row['group']) case final group?) {
      if (group is! String) throw _invalidResult;
      final text = group.trim();
      if (text.isNotEmpty) {
        if (!_validText(text, maxLength: MangaRemoteChapterItem.maxScanlatorLength)) throw _invalidResult;
        scanlator = text;
      }
    }
    dates?.add(date);
    result.add(MangaRemoteChapterItem(id: item.id, name: item.title, number: number, scanlator: scanlator));
  }
  return result;
}

List<MangaRemotePageItem> decodeMangaScriptPages(MangaPluginManifest manifest, Object? raw, {
  required MangaPluginSourceDef source, required String mangaKey, required String chapterKey,
}) => _decodePages(manifest, raw, source, mangaKey, chapterKey, null);

List<MangaRemotePageItem> _decodePages(MangaPluginManifest manifest, Object? raw, MangaPluginSourceDef source,
    String mangaKey, String chapterKey, String? readerDirectory, {bool verifyManhuazhijiaReader = false}) {
  if (!manifest.sources.contains(source) || raw is! List<Object?> || raw.isEmpty ||
      raw.length >= mangaLocalEntries) {
    throw _invalidResult;
  }
  final verifiedId = source.verifiedPluginHub ||
      verifyManhuazhijiaReader && source.pluginId == 'community.zh.manhuazhijia'
      ? source.pluginId
      : null;
  final owner = MangaPageOwner(mangaKey, chapterKey, manifest.network
      .where((rule) => rule.purpose == 'image' && rule.methods.contains('GET')).map((rule) => rule.origin),
      verifiedPluginId: verifiedId, readerDirectory: readerDirectory);
  return raw.map((item) => manifest.decodePage(item, owner: owner)).toList(growable: false);
}

// 伴随图源仓 manhuazhijia/index.js 的 verifiedBooks。仅固定数字回链、书键与完整目录别名的摘要。
const _readerBook = (
  id: 'b4eb2340d5c02e1092176b7bd7654f65c3614c0c33a1e3aaec9ead4f8f2a526b',
  key: '26dc0aaa0460fa846cc599bdb03822e39007be6649afc352e20b685947e3529b',
  slug: '91a207767bd416c55f05baa0c9a66910beaee922e5724431adbb48d1292754e0',
);

// 只在实际取得的阅读页中找同书回链与正文，绝不从推荐封面或脚本返回的第一页推导归属。
Future<String> _readerDirectory(String body, String mangaKey, String chapterKey) => Isolate.run(() {
  final positiveId = RegExp(r'^[1-9]\d{0,18}$');
  if (body.length > MangaRemoteHttp.metadataLimit || '<'.allMatches(body).skip(16384).isNotEmpty ||
      !positiveId.hasMatch(chapterKey)) {
    throw _invalidResult;
  }
  final root = html.parse(body);
  final link = root.querySelector('a[href^="/comic/"]');
  final readers = root.querySelectorAll('#reader-container');
  if (link == null || readers.length != 1) throw _invalidResult;
  final back = RegExp(r'^/comic/([\w-]{1,512})/?$').firstMatch(link.attributes['href']!)?[1];
  if (back == null) throw _invalidResult;
  final reader = readers.single;
  final chapter = reader.attributes['data-chapter-id'];
  if (chapter != null && chapter != chapterKey) throw _invalidResult;
  String digest(String value) => sha256.convert(utf8.encode(value)).toString();
  bool known(String value) {
    final hash = digest(value);
    return hash == _readerBook.id || hash == _readerBook.key || hash == _readerBook.slug;
  }
  final pinned = known(mangaKey);
  if (pinned != known(back)) throw _invalidResult;
  final cover = RegExp(r'^https://static-tw\.baozimh\.com/cover/([\w-]+)\.(?:jpg|jpeg|webp|png)(?:\?[^#]*)?$');
  String? alias;
  if (!pinned) {
    // 数字同键也须核对章号。跨键仅接受非数字书键到规范数字 ID 的回链。
    final digits = RegExp(r'^\d+$');
    if (digits.hasMatch(back) && chapter != chapterKey) throw _invalidResult;
    if (back != mangaKey && (digits.hasMatch(mangaKey) || !positiveId.hasMatch(back))) throw _invalidResult;
    // 跨键和多图仍须逐一排除冒用已绑定作品的封面。只有同键的唯一封面能佐证目录别名。
    final covers = link.querySelectorAll('img');
    final coverQuery = RegExp(r'^w=\d{1,4}&h=\d{1,4}&q=\d{1,3}$');
    for (final image in covers) {
      final url = image.attributes['src'] ?? '';
      final slug = url.length <= 2048 ? cover.firstMatch(url)?.group(1) : null;
      if (slug == null) continue;
      if (known(slug)) throw _invalidResult;
      final query = url.indexOf('?');
      if (back == mangaKey && covers.length == 1 &&
          (query < 0 || coverQuery.hasMatch(url.substring(query + 1)))) {
        alias = slug;
      }
    }
  }
  final cdn = RegExp(r'^https://s[12]\.bzcdn\.net(/.*)$');
  String? directory;
  for (final image in reader.querySelectorAll('img.manga-img')) {
    final address = image.attributes['data-src'] ?? image.attributes['src'] ?? '';
    if (address.length > 4096) throw _invalidResult;
    if (cover.hasMatch(address) || address.startsWith('https://lain.bgm.tv/pic/cover/')) continue;
    final path = cdn.firstMatch(address)?[1];
    final page = path == null ? null : MangaPageOwner.pagePath(path);
    if (page == null || directory != null && directory != page.directory) throw _invalidResult;
    if (directory != null) continue;
    if (pinned) {
      final hash = digest(page.slug);
      if (hash != _readerBook.key && hash != _readerBook.slug) throw _invalidResult;
    } else if (page.slug != mangaKey && page.slug != alias) {
      throw _invalidResult;
    }
    directory = page.directory;
  }
  return directory ?? (throw _invalidResult);
});
