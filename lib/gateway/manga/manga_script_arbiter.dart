import 'dart:async';
import 'dart:convert';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:html/dom.dart';
import 'package:html/parser.dart' as html;
import 'package:http/http.dart' as http;
import 'package:superxd_qjs/superxd_qjs.dart';
import 'package:synchronized/synchronized.dart';

import 'package:superxd/domain/manga_challenge.dart';
import 'package:superxd/domain/manga_models.dart';
import 'package:superxd/domain/manga_plugin_models.dart';
import 'package:superxd/domain/manga_ports.dart';
import 'package:superxd/domain/manga_remote_models.dart';
import 'package:superxd/domain/network_policy.dart';
import 'package:superxd/gateway/manga/manga_bundled_plugins.dart';
import 'package:superxd/gateway/manga/manga_remote_connector.dart';
import 'package:superxd/gateway/manga/manga_remote_http.dart';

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
  for (const name of ['domParse','domSelect','domText','domAttr','sha256','hmacSha256',
                      'base64Encode','base64Decode','urlResolve']) {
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

final class _Helpers {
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
      if (++_calls > 4096 || encoded.length > 4 << 20) _limit();
      final args = decodeMangaRemoteJson(encoded) as List<Object?>;
      final value = _invoke(name, args);
      final result = jsonEncode(value);
      if (result.length > 4 << 20) _limit();
      return result;
    } catch (_) {
      return null;
    }
  }

  Object? _invoke(String name, List<Object?> args) {
    String arg(int index) => args[index] as String;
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
      case 'domText':
        return _nodes[args[0] as int].text.trim();
      case 'domAttr':
        return _nodes[args[0] as int].attributes[arg(1)];
      case 'sha256':
        return sha256.convert(bytes(0)).toString();
      case 'hmacSha256':
        return Hmac(sha256, bytes(0)).convert(bytes(1)).toString();
      case 'base64Encode':
        return base64Encode(bytes(0));
      case 'base64Decode':
        return utf8.decode(base64Decode(arg(0)));
      case 'urlResolve':
        return Uri.parse(arg(0)).resolve(arg(1)).toString();
      default:
        throw const FormatException();
    }
  }
}

typedef _Job = ({int slot, String script, String method, String input, String? state, Duration budget});
typedef _Outcome = ({String? json, MangaErrorCode? error, Duration elapsed});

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
  final helpers = _Helpers();
  try {
    engine.beginCallBudget();
    engine.setGlobal('__bridge', helpers.call);
    final entry = engine.evaluate<JSInvokable>(_bootstrap);
    try {
      // 即使源码尾部另有表达式，也不把脚本对象或 Promise 直接跨桥转换。
      engine.evaluate<dynamic>('void function(){"use strict";\n${job.script}\n}();\nvoid 0;');
      final result = entry.invoke([job.method, job.input, job.state ?? 'null']);
      if (helpers.exhausted || engine.hasPendingTasks || result is! String || utf8.encode(result).length > 2 << 20) {
        return (json: null, error: MangaErrorCode.budgetExceeded, elapsed: engine.executionTime);
      }
      return (json: result, error: null, elapsed: engine.executionTime);
    } finally {
      entry.free();
    }
  } catch (error) {
    final limited =
        helpers.exhausted ||
        error is JSError && RegExp('budget|interrupted|memory|stack overflow').hasMatch(error.message);
    return (
      json: null,
      error: limited ? MangaErrorCode.budgetExceeded : MangaErrorCode.corrupt,
      elapsed: engine.executionTime,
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
          active.complete((json: null, error: MangaErrorCode.hostExited, elapsed: Duration.zero));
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
        _Outcome fail(MangaErrorCode code) => (json: null, error: code, elapsed: Duration.zero);
        while (true) {
          if (_closed || ticket.cancelled) return fail(MangaErrorCode.cancelled);
          if (_failed || FlutterQjs.abandonedHostExecutions != 0) return fail(MangaErrorCode.hostExited);
          final limit = budget.stepLimit;
          if (limit.inMilliseconds < 1) return fail(MangaErrorCode.timeout);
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
            return await response.future.timeout(
              limit + const Duration(milliseconds: 80),
              onTimeout: () {
                lease.interrupt();
                lease.abandon();
                _failed = true;
                _worker?.kill(priority: Isolate.immediate);
                return fail(MangaErrorCode.hostExited);
              },
            );
          } finally {
            ticket.lease = null;
            lease.release();
            _active = null;
          }
        }
      });
      budget.spent += outcome.elapsed;
      if (ticket.cancelled || _closed) return const Fail(MangaErrorCode.cancelled);
      if (outcome.error case final error?) return Fail(error);
      if (budget.left <= Duration.zero) return const Fail(MangaErrorCode.timeout);
      if (budget.spent >= const Duration(seconds: 1)) return const Fail(MangaErrorCode.budgetExceeded);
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
          _worker?.kill(priority: Isolate.immediate);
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
      return NeedHttp(
        MangaHttpPlan(
          method: plan['method'] as String,
          uri: Uri.parse(plan['uri'] as String),
          headers: (plan['headers'] as Map<String, dynamic>?)?.cast<String, String>() ?? const {},
          body: plan['body'] as String?,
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
  _Budget(this.request);
  final MangaRequest request;
  final _watch = Stopwatch()..start();
  Duration spent = Duration.zero;
  int calls = 0;
  Duration get left {
    final wall = const Duration(seconds: 45) - _watch.elapsed;
    final remaining = request.remaining;
    return remaining < wall ? remaining : wall;
  }

  Duration get stepLimit {
    final compute = const Duration(seconds: 1) - spent;
    final wall = left;
    final remaining = compute < wall ? compute : wall;
    // 教务到达时由原生中断立即抢占；限制每个步骤的原生预算，给引擎回收留出时间。
    return remaining.inMilliseconds > 90 ? const Duration(milliseconds: 90) : remaining;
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
  final _windows = <String, List<DateTime>>{};
  bool _closed = false;

  Future<Object?> execute(
    MangaRequest request,
    MangaPluginPackage package,
    MangaPluginSourceDef source,
    String entrypoint,
    Map<String, dynamic> input,
  ) async {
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
    final budget = _Budget(request);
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
    final manual = request.userInitiated && _http.network.allows(NetworkService.mangaAuto) &&
        (request.purpose == MangaPurpose.browse || request.purpose == MangaPurpose.read);
    if (manual) {
      final interaction = MangaChallengeRequest.takeInteraction(source.instanceId, operation);
      if (interaction != null) args['interaction'] = interaction;
    }
    Set<String> allowedHosts() => {
      for (final rule in manifest.network)
        if (rule.origin.scheme == 'https' && MangaChallengeSession.isValidHost(rule.origin.host.toLowerCase()))
          rule.origin.host.toLowerCase(),
    }.take(MangaChallengeSession.maxHosts).toSet();

    MangaRemoteException interaction([String? handle]) {
      final rule = manifest.network.where((r) => r.purpose == 'metadata' && r.methods.contains('GET')).firstOrNull;
      final hosts = allowedHosts();
      return MangaRemoteException(
        '图源需要手动验证',
        code: MangaErrorCode.challengeRequired,
        challenge: !manual || rule == null ? null : MangaChallengeRequest(
          sourceId: source.instanceId, sourceName: source.name, targetUrl: rule.origin.replace(path: rule.pathPrefix),
          allowedHosts: hosts.isEmpty ? null : hosts,
          reason: MangaChallengeReason.interaction, handle: handle, operation: handle == null ? null : operation(),
        ),
      );
    }

    String? continuation;
    for (var index = 0; index < 8; index++) {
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
          final data = decodeMangaRemoteJson(value);
          return identical(package, bundledMangaPlugin) && entrypoint == 'search'
              ? searchBundledFeed(data, input['query'] as String? ?? '')
              : data;
        case NeedHttp(:final plan):
          continuation = result.continuation;
          final response = await _send(budget, manifest, source, plan, 'metadata');
          try {
            args['response'] = {'status': response.statusCode, 'body': utf8.decode(response.bytes)};
          } on FormatException {
            throw const MangaRemoteException('扩展响应编码无效', code: MangaErrorCode.corrupt);
          }
      }
    }
    throw _limit;
  }

  Future<Uint8List> image(
    MangaRequest request,
    MangaPluginPackage package,
    MangaPluginSourceDef source,
    Uri uri,
  ) async {
    if (!package.manifest.sources.contains(source) || !source.capabilities.contains(MangaPluginCapability.pages)) {
      throw _restricted;
    }
    final plan = MangaHttpPlan(method: 'GET', uri: uri);
    final result = await _send(_Budget(request), package.manifest, source, plan, 'image');
    return result.bytes;
  }

  Future<MangaRemoteResponse> _send(_Budget budget, MangaPluginManifest manifest, MangaPluginSourceDef source, MangaHttpPlan plan, String purpose) =>
      _http.script(
        budget.request,
        manifest.id,
        plan,
        sourceId: source.instanceId,
        image: purpose == 'image',
        timeout: budget.left,
        challenge: (uri, method) {
          final rule = manifest.network.where((r) => r.allows(uri, method, purpose) && r.methods.contains('GET')).firstOrNull;
          if (rule == null) return null;
          final hosts = {
            for (final item in manifest.network)
              if (item.origin.scheme == 'https' && MangaChallengeSession.isValidHost(item.origin.host.toLowerCase()))
                item.origin.host.toLowerCase(),
          }.take(MangaChallengeSession.maxHosts).toSet();
          return MangaChallengeRequest(
            sourceId: source.instanceId, sourceName: source.name, targetUrl: rule.origin.replace(path: rule.pathPrefix),
            allowedHosts: hosts.isEmpty ? null : hosts,
            reason: MangaChallengeReason.protectedPage,
          );
        },
        authorize: (uri, method, now) {
          if (_closed) throw _cancelled;
          if (uri.toString().length > 8192 || !manifest.network.any((rule) => rule.allows(uri, method, purpose))) {
            throw _restricted;
          }
          if (++budget.calls > 6) throw _limit;
          final pacing = manifest.pacing;
          final window = _windows.putIfAbsent(manifest.id, () => []);
          if (_windows.length > 64) _windows.remove(_windows.keys.first);
          window.removeWhere((time) => !time.add(pacing.window).isAfter(now));
          if (window.length >= pacing.requests) {
            final until = window.first.add(pacing.window);
            throw MangaRemoteException(mangaRetryMessage(until), code: MangaErrorCode.rateLimited, retryAt: until);
          }
          window.add(now);
        },
      );

  Future<void> close() async {
    _closed = true;
    if (!_shared) _http.close();
    await _worker.close();
  }
}
