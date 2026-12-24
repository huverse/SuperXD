import 'dart:async';
import 'dart:convert';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:http/http.dart' as http;
import 'package:superxd_qjs/superxd_qjs.dart';
import 'package:superxd/domain/anime_kazumi_rule.dart'
    show animeSensitiveHeader;
import 'package:superxd/domain/anime_xpath.dart';
import 'package:superxd/domain/campus_http.dart';
import 'package:superxd/domain/manga_script_crypto.dart';
import 'package:superxd/gateway/anime/anime_gateway_http.dart';
import 'package:superxd/local/anime_plugin_package.dart';

enum AnimeScriptError {
  restricted,
  budgetExceeded,
  timeout,
  cancelled,
  invalid,
  hostExited,
  network,
  rateLimited,
  needVerify,
}

/// 只向调用方暴露分类。脚本抛出的值、HTTP 异常和解析错误都可能包含原文或凭据。
final class AnimeScriptException implements Exception {
  const AnimeScriptException(this.code, {this.retryAfter});
  final AnimeScriptError code;
  final Duration? retryAfter;

  @override
  String toString() => 'AnimeScriptException(${code.name})';
}

const _restricted = AnimeScriptException(AnimeScriptError.restricted);
const _cancelled = AnimeScriptException(AnimeScriptError.cancelled);
const _invalid = AnimeScriptException(AnimeScriptError.invalid);
const _timeout = AnimeScriptException(AnimeScriptError.timeout);
const _exhausted = AnimeScriptException(AnimeScriptError.budgetExceeded);
const _exited = AnimeScriptException(AnimeScriptError.hostExited);

/// 工作区内由脚本和体检共用。跨线路、跨入口和跨版本均占用同一份扩展额度。
final class AnimeRequestWindow {
  AnimeRequestWindow({DateTime Function()? now}) : _now = now ?? DateTime.now;

  final DateTime Function() _now;
  final _windows = <String, List<DateTime>>{};
  final _cooldowns = <String, DateTime>{};
  static const _limit = 128;

  /// 无签名规则没有清单配额，仍与签名扩展共享上游主机的冷却时间。
  void reserve(AnimePluginManifest? manifest, Uri url) {
    final wait = reserveOrWait(manifest, url);
    if (wait != null) {
      throw AnimeGatewayException(
        AnimeGatewayError.rateLimited,
        retryAfter: wait,
      );
    }
  }

  /// 返回 null 表示已预扣。只有本机配额不足可等待，上游 429 立即终止。
  Duration? reserveOrWait(AnimePluginManifest? manifest, Uri url) {
    final now = _now().toUtc();
    final until = _cooldowns[url.host];
    if (until != null && until.isAfter(now)) {
      throw AnimeGatewayException(
        AnimeGatewayError.rateLimited,
        retryAfter: until.difference(now),
      );
    }
    if (manifest == null) return null;
    final pacing = manifest.pacing;
    final window = _windows.remove(manifest.id) ?? [];
    window.removeWhere((time) => !time.add(pacing.window).isAfter(now));
    _windows[manifest.id] = window;
    if (_windows.length > _limit) _windows.remove(_windows.keys.first);
    if (window.length >= pacing.requests) {
      return window.first.add(pacing.window).difference(now);
    }
    window.add(now);
    return null;
  }

  Duration coolDown(Uri url, Duration duration) {
    final now = _now().toUtc();
    final until = now.add(Duration(seconds: duration.inSeconds.clamp(1, 3600)));
    final old = _cooldowns[url.host];
    if (old != null && old.isAfter(until)) return old.difference(now);
    _cooldowns.remove(url.host);
    _cooldowns[url.host] = until;
    if (_cooldowns.length > _limit) _cooldowns.remove(_cooldowns.keys.first);
    return until.difference(now);
  }
}

// 引导闭包持有唯一编译入口。源码作为独立函数体编译，不能闭合外层语句、
// 读到引导作用域或让任意 JS 对象直接穿过 FFI。每一步都从空白运行时开始。
const _bootstrap = r'''
(() => {
  'use strict';
  const bridge = globalThis.__bridge;
  delete globalThis.__bridge;
  const compile = Function, parse = JSON.parse, stringify = JSON.stringify, own = Object.hasOwn;
  const expose = (name, value) => Object.defineProperty(globalThis, name,
    {value, writable:false, configurable:false});
  let source;
  expose('defineAnimeSource', Object.freeze(value => {
    if (source || !value || typeof value !== 'object') throw Error();
    source = Object.freeze(value);
  }));
  for (const name of ['domText','domAttr','domSelect','sha256','hmacSha256','md5',
                      'sha1','hmacSha1','aesDecrypt','base64Encode','base64Decode',
                      'hexEncode','hexDecode','urlResolve','urlEncode','urlDecode']) {
    expose('__'+name, Object.freeze((...args) => {
      if (args.length > 6) throw Error();
      for (let i=0; i<args.length; ++i) if (typeof args[i] !== 'string') throw Error();
      const encoded = stringify(args);
      if (encoded.length > 1048576) throw Error();
      const result = bridge(name, encoded);
      if (result == null) throw Error();
      return parse(result);
    }));
  }
  for (const fn of [function(){}, async function(){}, function*(){}, async function*(){}]) {
    Object.defineProperty(Object.getPrototypeOf(fn), 'constructor',
      {value:undefined, writable:false, configurable:false});
  }
  expose('eval', undefined);
  expose('Function', undefined);
  expose('Promise', undefined);
  expose('AsyncDisposableStack', undefined);
  for (const [object, key] of [[Array, 'fromAsync'], [Error, 'prepareStackTrace']]) {
    Object.defineProperty(object, key, {value:undefined, writable:false, configurable:false});
  }
  expose('Atomics', undefined);
  expose('SharedArrayBuffer', undefined);
  for (const value of [Object.prototype, Array.prototype, Object, JSON, globalThis]) Object.freeze(value);
  return (script, name, input, state) => {
    // [人工决策-2026-12-24 17:20:00] 让引擎区分代码与注释、字符串、模板和正则。
    // 探针仅编译：替换为代码中非法的控制字符，在字面量和注释中不影响词法边界。
    const probe = script.replace(/\b(?:async|import)\b/g, '\x01');
    if (probe !== script) {
      try {
        compile('"use strict";\n' + probe);
      } catch (_) {
        return -1;
      }
    }
    try {
      compile('"use strict";\n' + script)();
      if (!source || !own(source, name)) return null;
      const encoded = stringify(source[name](parse(input), parse(state)));
      if (typeof encoded !== 'string') return null;
      return encoded.length > 2097152 ? 0 : encoded;
    } catch (_) {
      return null;
    }
  };
})()
''';

typedef _Query = (String, String);

// HTML 解析和 XPath 可能长时间停在同步 Dart 代码，原生中断无法抢占。
// 第一次见到查询时交还槽位，在独立 isolate 求值，之后仅重放本步纯计算。
String _evaluateQuery(_Query query) {
  final args = (jsonDecode(query.$2) as List<Object?>).cast<String>();
  final text = args[0];
  // HTML 元素可能按每集多对标签组织。由 parseAnimeHtml 和 XPath 分别限制构树和结果数。
  if (text.length > 512 << 10) throw _exhausted;
  final document = parseAnimeHtml(text);
  final value = switch (query.$1) {
    'domText' => queryText(document, args[1]),
    'domAttr' => queryAttr(document, args[1], args[2]),
    'domSelect' => queryStrings(document, args[1]),
    _ => throw _invalid,
  };
  final result = jsonEncode(value);
  if (result.length > 1 << 20) throw _exhausted;
  return result;
}

void _parseWorker<I, T extends Object>((SendPort, I, T Function(I)) job) {
  final (port, request, parse) = job;
  try {
    port.send(parse(request));
  } on AnimeXPathBudgetException {
    port.send(_exhausted);
  } on AnimeScriptException catch (error) {
    port.send(error);
  } catch (_) {
    port.send(_invalid);
  }
}

/// 声明式响应与脚本的 DOM 查询共用。这里只接收宿主提供的纯 Dart 顶层函数，
/// 不持有 QuickJS 槽位。取消或超时后等到 onExit，确保隔离线程已停止。
Future<T> runAnimeParser<I, T extends Object>(
  I request,
  T Function(I) parse, {
  required Completer<void> cancel,
  required Duration timeout,
}) async {
  if (cancel.isCompleted) throw _cancelled;
  final port = ReceivePort();
  final watch = Stopwatch()..start();
  try {
    final worker = await Isolate.spawn(
      _parseWorker<I, T>,
      (port.sendPort, request, parse),
      onError: port.sendPort,
      onExit: port.sendPort,
    );
    void stop() => worker.kill(priority: Isolate.immediate);
    final timer = Timer(timeout - watch.elapsed, stop);
    final subscription = cancel.future.asStream().listen(
      (_) => stop(),
      onError: (Object _) => stop(),
    );
    try {
      Object? result;
      await for (final message in port) {
        if (message == null) break;
        result = message;
      }
      if (cancel.isCompleted) throw _cancelled;
      if (!timer.isActive || watch.elapsed >= timeout) throw _exhausted;
      if (result is AnimeScriptException) throw result;
      if (result is! T) throw _invalid;
      return result;
    } finally {
      timer.cancel();
      await subscription.cancel();
    }
  } finally {
    port.close();
  }
}

String _hex(List<int> bytes) {
  const digits = '0123456789abcdef';
  final result = Uint8List(bytes.length * 2);
  for (var i = 0; i < bytes.length; i++) {
    result[2 * i] = digits.codeUnitAt(bytes[i] >> 4);
    result[2 * i + 1] = digits.codeUnitAt(bytes[i] & 15);
  }
  return String.fromCharCodes(result);
}

Uint8List _unhex(String value) {
  if (value.length.isOdd || value.contains(RegExp('[^0-9a-fA-F]'))) {
    throw _invalid;
  }
  final result = Uint8List(value.length ~/ 2);
  for (var i = 0; i < result.length; i++) {
    result[i] = int.parse(value.substring(i * 2, i * 2 + 2), radix: 16);
  }
  return result;
}

Uint8List _key(String key) {
  if (key.startsWith('hex:')) return _unhex(key.substring(4));
  if (key.startsWith('base64:')) return base64Decode(key.substring(7));
  return utf8.encode(key);
}

final class _Bridge {
  _Bridge(this.cache);
  final Map<_Query, String> cache;
  _Query? missing;
  int calls = 0;
  int bytes = 0;
  bool exceeded = false;

  String? call(String name, String encoded) {
    if (missing != null || exceeded) return null;
    bytes += encoded.length;
    if (++calls > 1024 || bytes > 4 << 20) {
      exceeded = true;
      return null;
    }
    if (name.startsWith('dom')) {
      final key = (name, encoded);
      final result = cache[key];
      if (result == null) missing = key;
      return result;
    }
    // 保持同步宿主回调短小，避免教务在等待期间被一次大块解码占住槽位。
    if (encoded.length > 64 << 10) {
      exceeded = true;
      return null;
    }
    try {
      final a = (jsonDecode(encoded) as List<Object?>).cast<String>();
      Uint8List data(int index) => utf8.encode(a[index]);
      final result = switch (name) {
        'sha256' => sha256.convert(data(0)).toString(),
        'sha1' => sha1.convert(data(0)).toString(),
        'md5' => md5.convert(data(0)).toString(),
        'hmacSha256' => Hmac(sha256, data(0)).convert(data(1)).toString(),
        'hmacSha1' => Hmac(sha1, data(0)).convert(data(1)).toString(),
        'aesDecrypt' => utf8.decode(
          mangaAesDecrypt(
            base64Decode(a[0]),
            _key(a[1]),
            iv: a.length > 2 && a[2].isNotEmpty ? _key(a[2]) : null,
            mode: a.length > 3 ? a[3] : 'cbc',
            padding: a.length > 4 ? a[4] : 'pkcs7',
          ),
        ),
        'base64Encode' => base64Encode(data(0)),
        'base64Decode' => utf8.decode(base64Decode(a[0])),
        'hexEncode' => _hex(data(0)),
        'hexDecode' => utf8.decode(_unhex(a[0])),
        'urlResolve' => Uri.parse(a[0]).resolve(a[1]).toString(),
        'urlEncode' => Uri.encodeQueryComponent(a[0]),
        'urlDecode' => Uri.decodeQueryComponent(a[0]),
        _ => throw _invalid,
      };
      return jsonEncode(result);
    } catch (_) {
      // 不把异常对象或原始输入交给脚本。
      return null;
    }
  }
}

typedef _Job = ({
  int slot,
  String script,
  String method,
  String input,
  String state,
  Duration budget,
  Map<_Query, String> cache,
});

final class _Outcome {
  const _Outcome(
    this.elapsed, {
    this.json,
    this.query,
    this.error,
    this.preempted = false,
  });
  final Duration elapsed;
  final String? json;
  final _Query? query;
  final AnimeScriptException? error;
  final bool preempted;
}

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
  final bridge = _Bridge(job.cache);
  try {
    engine.setGlobal('__bridge', bridge.call);
    final entry = engine.evaluate<JSInvokable>(_bootstrap);
    try {
      engine.beginCallBudget();
      final value = entry.invoke([
        job.script,
        job.method,
        job.input,
        job.state,
      ]);
      final elapsed = engine.executionTime;
      if (value == -1) return _Outcome(elapsed, error: _restricted);
      if (bridge.exceeded ||
          elapsed >= job.budget ||
          engine.hasPendingTasks ||
          value == 0 ||
          value is String && utf8.encode(value).length > 2 << 20) {
        return _Outcome(elapsed, error: _exhausted);
      }
      if (bridge.missing != null) {
        return _Outcome(elapsed, query: bridge.missing);
      }
      if (value is! String) return _Outcome(elapsed, error: _invalid);
      return _Outcome(elapsed, json: value);
    } finally {
      entry.free();
    }
  } catch (error) {
    final elapsed = engine.executionTime;
    // 只信任引擎的中断位。脚本伪造同名异常不能触发重算。
    if (engine.wasInterrupted &&
        elapsed.inMilliseconds < job.budget.inMilliseconds) {
      return _Outcome(elapsed, preempted: true);
    }
    if (bridge.exceeded ||
        engine.wasInterrupted ||
        elapsed >= job.budget ||
        error is JSError &&
            RegExp('memory|budget|stack overflow').hasMatch(error.message)) {
      return _Outcome(elapsed, error: _exhausted);
    }
    return _Outcome(
      elapsed,
      query: bridge.missing,
      error: bridge.missing == null ? _invalid : null,
    );
  } finally {
    engine.close();
  }
}

Future<void> _loop(SendPort parent) async {
  final worker = FlutterQjs.createHostWorker();
  final inbox = ReceivePort();
  try {
    parent.send((inbox.sendPort, worker.id));
    await for (final message in inbox) {
      if (message == null) return;
      final job = message as _Job;
      late _Outcome result;
      try {
        result = _compute(job);
      } finally {
        FlutterQjs.finishHostSlotJob(job.slot);
      }
      parent.send(result);
    }
  } finally {
    worker.dispose();
    inbox.close();
  }
}

final class _Invocation {
  _Invocation(bool episodes)
    : compute = Duration(seconds: episodes ? 4 : 2),
      calls = episodes ? 20 : 8,
      steps = episodes ? 24 : 10;

  final signal = Completer<void>();
  final done = Completer<void>();
  final wall = Stopwatch()..start();
  HostExecutionLease? lease;
  Duration compute;
  int calls;
  int steps;

  void stop() {
    if (!signal.isCompleted) signal.complete();
    lease?.interrupt();
  }

  static void listen(Future<void> cancel, WeakReference<_Invocation> ref) {
    void stop(Object? _) => ref.target?.stop();
    unawaited(cancel.then<void>(stop, onError: stop));
  }

  Duration get left {
    if (signal.isCompleted) throw _cancelled;
    final remaining = const Duration(seconds: 45) - wall.elapsed;
    if (remaining.inMilliseconds < 1) throw _timeout;
    if (compute.inMilliseconds < 1) throw _exhausted;
    return remaining;
  }

  Duration limit(Duration max) {
    final remaining = left;
    return remaining < max ? remaining : max;
  }
}

/// [人工决策-2026-12-23 19:05:06] 动漫与漫画同优先级，绝不持槽等待网络。
/// 工作区关闭时逐个中断在途请求，只对当前租约发出中断。重复调用 close 等待同一次清理。
final class AnimeScriptArbiter {
  AnimeScriptArbiter({
    required this.onBeforeRequest,
    this.sourceHeaders,
    this.onChallenge,
    http.Client? client,
    AnimeRequestWindow? window,
    DateTime Function()? now,
  }) : window = window ?? AnimeRequestWindow(now: now),
       _http = client == null
           ? CampusHttp.publicOnly('anime')
           : CampusHttp('anime', client: client);

  final AnimeBeforeRequest onBeforeRequest;
  final Map<String, String> Function(String pluginId, Uri url)? sourceHeaders;
  final void Function(String pluginId, Uri url)? onChallenge;
  final AnimeRequestWindow window;
  final CampusHttp _http;
  final _calls = <_Invocation>{};
  final _exitedSignal = Completer<void>();
  late final Future<void> _ready = _start();
  Future<void>? _closing;
  Isolate? _worker;
  SendPort? _inbox;
  int _workerId = 0;
  Completer<_Outcome>? _active;
  bool _failed = false;

  Future<void> _start() async {
    final ready = Completer<void>();
    final port = ReceivePort();
    port.listen((dynamic message) {
      if (message is (SendPort, int)) {
        _inbox = message.$1;
        _workerId = message.$2;
        ready.complete();
      } else if (message is _Outcome) {
        _active?.complete(message);
      } else if (message == null) {
        _failed = true;
        FlutterQjs.markHostWorkerExited(_workerId);
        if (!ready.isCompleted) ready.complete();
        final active = _active;
        if (active != null && !active.isCompleted) {
          active.complete(const _Outcome(Duration.zero, error: _exited));
        }
        _exitedSignal.complete();
        port.close();
      }
    });
    try {
      _worker = await Isolate.spawn(
        _loop,
        port.sendPort,
        onError: port.sendPort,
        onExit: port.sendPort,
      );
      await ready.future;
    } catch (_) {
      _failed = true;
      port.close();
      throw _exited;
    }
  }

  /// 每步只有同步的 Done 或 NeedHttp 两种成功结果。
  /// NeedHttp.plan 含 method、uri、可选 headers 和 body，下一步仍接收原输入，
  /// 新增 response，第二参数为上一步的 continuation。错误和异步结果均不执行后续请求。
  Future<Object?> execute(
    AnimePluginPackage package,
    String entrypoint,
    Map<String, Object?> input, {
    Future<void>? cancel,
  }) async {
    if (_closing != null) throw _cancelled;
    final script = package.script;
    final manifest = package.manifest;
    if (script == null || !manifest.capabilities.contains(entrypoint)) {
      throw _restricted;
    }
    if (_calls.length >= 32) throw _exhausted;
    final task = _Invocation(entrypoint == 'episodes');
    _calls.add(task);
    if (cancel != null) _Invocation.listen(cancel, WeakReference(task));
    try {
      // 只保留一次快照。等待 HTTP 或教务归还租约时外部修改输入不影响本次调用。
      final initial = jsonEncode(input);
      if (utf8.encode(initial).length > 1 << 20) throw _exhausted;
      final args = jsonDecode(initial) as Map<String, Object?>;
      args.remove('response');
      var state = 'null';
      await _ready.timeout(task.left);
      while (task.steps-- > 0) {
        final step = await _step(
          task,
          script,
          entrypoint,
          jsonEncode(args),
          state,
        );
        if (step case {'type': 'Done', 'value': final Object? result}) {
          return result;
        }
        if (step case {
          'type': 'NeedHttp',
          'plan': final Map<String, Object?> plan,
        }) {
          state = jsonEncode(step['continuation']);
          if (utf8.encode(state).length > 65536) throw _exhausted;
          args['response'] = await _send(task, manifest, plan);
        } else {
          throw _invalid;
        }
      }
      throw _exhausted;
    } on AnimeScriptException {
      rethrow;
    } catch (error, stack) {
      final code = switch (error) {
        AnimeGatewayException(code: AnimeGatewayError.cancelled) ||
        http.RequestAbortedException() => AnimeScriptError.cancelled,
        AnimeGatewayException(code: AnimeGatewayError.rateLimited) =>
          AnimeScriptError.rateLimited,
        AnimeGatewayException(code: AnimeGatewayError.timeout) ||
        TimeoutException() => AnimeScriptError.timeout,
        AnimeGatewayException() ||
        CampusHttpPrivateAddress() => AnimeScriptError.restricted,
        CampusHttpTooLarge() ||
        AnimeXPathBudgetException() => AnimeScriptError.budgetExceeded,
        _ => AnimeScriptError.invalid,
      };
      Error.throwWithStackTrace(
        task.signal.isCompleted
            ? _cancelled
            : AnimeScriptException(
                code,
                retryAfter: error is AnimeGatewayException
                    ? error.retryAfter
                    : null,
              ),
        stack,
      );
    } finally {
      _calls.remove(task);
      task.done.complete();
    }
  }

  Future<Object?> _step(
    _Invocation task,
    String script,
    String method,
    String input,
    String state,
  ) async {
    if (utf8.encode(input).length > 5 << 20) throw _exhausted;
    final cache = <_Query, String>{};
    var step = const Duration(milliseconds: 300);
    var retries = 0;
    var cacheSize = 0;
    while (true) {
      final limit = task.limit(task.compute < step ? task.compute : step);
      if (limit.inMilliseconds < 1) throw _exhausted;
      if (_failed || FlutterQjs.abandonedHostExecutions != 0) throw _exited;
      final lease = FlutterQjs.acquireHostLease(priority: HostPriority.manga);
      if (lease == null) {
        await Future<void>.delayed(const Duration(milliseconds: 3));
        continue;
      }
      final reply = _active = Completer<_Outcome>();
      task.lease = lease;
      late final _Outcome outcome;
      try {
        lease.armWorker(_workerId);
        _inbox!.send((
          slot: lease.id,
          script: script,
          method: method,
          input: input,
          state: state,
          budget: limit,
          cache: cache,
        ));
        outcome = await reply.future.timeout(
          limit + const Duration(milliseconds: 120),
          onTimeout: () {
            lease.interrupt();
            lease.abandon();
            _failed = true;
            // 同步 FFI 回调期间不能以 immediate 跨原生栈终止工作线程。
            _worker?.kill(priority: Isolate.beforeNextEvent);
            return const _Outcome(Duration.zero, error: _exited);
          },
        );
      } finally {
        task.lease = null;
        lease.release();
        _active = null;
      }
      task.compute -= outcome.elapsed;
      task.left;
      step -= outcome.elapsed;
      if (outcome.preempted) {
        // 只重放本步，已经完成的 HTTP 请求不重发。被抢占的时间仍计入累计预算。
        if (++retries > 2) throw _timeout;
        continue;
      }
      if (outcome.error case final error?) throw error;
      if (outcome.query case final query?) {
        if (cache.length >= 16 || step.inMilliseconds < 1) throw _exhausted;
        final watch = Stopwatch()..start();
        final answer = await runAnimeParser(
          query,
          _evaluateQuery,
          cancel: task.signal,
          timeout: task.limit(task.compute < step ? task.compute : step),
        );
        final elapsed = watch.elapsed;
        task.compute -= elapsed;
        step -= elapsed;
        cacheSize += query.$2.length + answer.length;
        if (cacheSize > 4 << 20) throw _exhausted;
        cache[query] = answer;
        continue;
      }
      final json = outcome.json!;
      // 限制容器数与嵌套。续跑状态之后还要 JSON 编码，不能让小文本放大为深递归。
      var depth = 0;
      var count = 0;
      var quoted = false;
      for (var i = 0; i < json.length; i++) {
        final c = json.codeUnitAt(i);
        if (c == 34) {
          quoted = !quoted;
        } else if (quoted) {
          if (c == 92) i++;
        } else if (c == 123 || c == 91) {
          if (++depth > 64 || ++count > 131072) throw _exhausted;
        } else if (c == 125 || c == 93) {
          depth--;
        } else if (c == 44 && ++count > 131072) {
          throw _exhausted;
        }
      }
      return jsonDecode(json);
    }
  }

  Future<Map<String, Object?>> _send(
    _Invocation task,
    AnimePluginManifest manifest,
    Map<String, Object?> plan,
  ) async {
    final address = plan['uri'];
    final operation = plan['method'];
    final fields = plan['headers'] ?? const <String, String>{};
    final payload = plan['body'];
    if (address is! String ||
        operation is! String ||
        fields is! Map<String, Object?> ||
        fields.values.any((value) => value is! String) ||
        payload != null &&
            (operation != 'POST' ||
                payload is! String ||
                utf8.encode(payload).length > 64 << 10)) {
      throw _restricted;
    }
    var uri = animePublicUri(address) ?? (throw _restricted);
    var method = operation;
    var headers = fields.cast<String, String>();
    var body = payload as String?;
    for (var hop = 0; hop <= 4; hop++) {
      if (!manifest.allows(uri, method, headers)) throw _restricted;
      if (--task.calls < 0) throw _exhausted;
      await checkAnimeAccess(
        onBeforeRequest,
        task.signal.future,
        task.limit(const Duration(seconds: 10)),
      );
      final timeout = task.limit(const Duration(seconds: 15));
      window.reserve(manifest, uri);
      final bytes = BytesBuilder(copy: false);
      const redirects = {301, 302, 303, 307, 308};
      final CampusHttpStreamResult stream;
      try {
        // 用户手动验证后的会话只由宿主逐跳注入，不写回脚本的请求计划和响应。
        final session = sourceHeaders?.call(manifest.id, uri);
        stream = await _http.sendStream(
          method,
          uri,
          headers: {
            for (final entry in headers.entries)
              entry.key.toLowerCase(): entry.value,
            'cookie': ?session?['cookie'],
            'user-agent': ?session?['user-agent'],
          },
          bodyBytes: body == null ? null : utf8.encode(body),
          followRedirects: false,
          limit: 2 << 20,
          timeout: timeout,
          cancel: task.signal.future,
          logUri: Uri(path: '/anime/script'),
          onHeaders: (head) =>
              head.statusCode == 429 || redirects.contains(head.statusCode)
              ? CampusHttpStreamDecision.reject
              : CampusHttpStreamDecision.accept,
          onChunk: bytes.add,
        );
      } catch (error, stack) {
        final code = switch (error) {
          http.RequestAbortedException() => AnimeScriptError.cancelled,
          CampusHttpPrivateAddress() ||
          ArgumentError() ||
          FormatException() => AnimeScriptError.restricted,
          CampusHttpTooLarge() => AnimeScriptError.budgetExceeded,
          TimeoutException() => AnimeScriptError.timeout,
          _ => AnimeScriptError.network,
        };
        Error.throwWithStackTrace(AnimeScriptException(code), stack);
      }
      task.left;
      final response = stream.head;
      final status = response.statusCode;
      if (status == 429) {
        final delay = animeRetryAfter(
          animeHeader(response.headers, 'retry-after'),
        );
        final wait = window.coolDown(uri, delay ?? const Duration(seconds: 30));
        throw AnimeScriptException(
          AnimeScriptError.rateLimited,
          retryAfter: wait,
        );
      }
      if (!redirects.contains(status)) {
        final text = utf8.decode(bytes.takeBytes(), allowMalformed: true);
        if (animeRequiresVerification(status, response.headers, text)) {
          onChallenge?.call(manifest.id, uri);
          throw const AnimeScriptException(AnimeScriptError.needVerify);
        }
        return {
          'status': status,
          'uri': uri.toString(),
          'body': text,
          'headers': _responseHeaders(response.headers),
        };
      }
      final location = animeHeader(response.headers, 'location');
      if (location == null ||
          location.isEmpty ||
          location.length > 8192 ||
          location.contains(RegExp(r'[\x00-\x20\x7f\\]')) ||
          method == 'POST' && status != 303) {
        throw _restricted;
      }
      final relative = Uri.tryParse(location);
      if (relative == null) throw _restricted;
      final next = relative.hasScheme
          ? animePublicUri(location)
          : relative.hasAuthority
          ? animePublicUri('https:$location')
          : uri.resolveUri(relative);
      if (next == null || !animePublicHttps(next)) throw _restricted;
      if (next.origin != uri.origin || method == 'POST') headers = const {};
      method = 'GET';
      body = null;
      uri = next;
    }
    throw _restricted;
  }

  Map<String, String> _responseHeaders(Map<String, String> headers) {
    final result = <String, String>{};
    for (final entry in headers.entries) {
      final name = entry.key.toLowerCase();
      if (name.length > 128 ||
          entry.value.length > 4096 ||
          animeSensitiveHeader(name) ||
          name.startsWith('proxy-') ||
          name == 'authentication-info' ||
          name == 'location' ||
          name == 'connection' ||
          name == 'transfer-encoding' ||
          RegExp(r'[\x00-\x1f\x7f]').hasMatch(entry.value)) {
        continue;
      }
      result[name] = entry.value;
      if (result.length == 64) break;
    }
    return result;
  }

  Future<void> close() => _closing ??= _shutdown();

  Future<void> _shutdown() async {
    for (final task in _calls) {
      task.stop();
    }
    _http.close();
    await Future.wait(_calls.map((task) => task.done.future));
    if (_worker != null && !_exitedSignal.isCompleted) {
      _inbox?.send(null);
      await _exitedSignal.future.timeout(
        const Duration(seconds: 1),
        onTimeout: () {
          _worker?.kill(priority: Isolate.beforeNextEvent);
        },
      );
    }
  }
}
