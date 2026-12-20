import 'dart:async';
import 'dart:convert';
import 'dart:isolate';

import 'package:superxd_qjs/superxd_qjs.dart';

import 'package:superxd/domain/campus_log.dart';
import 'package:superxd/domain/edu_adapter.dart';
import 'package:superxd/domain/edu_plugin.dart';
import 'package:superxd/domain/school_profile.dart';
import 'package:superxd/edu/script_bootstrap.dart';
import 'package:superxd/edu/script_host.dart';
import 'package:superxd/edu/script_http.dart';

class ScriptRunResult {
  const ScriptRunResult(
    this.output,
    this.session,
    this.cold,
    this.execution,
    this.total,
  );
  final Map<String, Object?> output;
  final Map<String, String> session;
  final Duration cold;
  final Duration execution;
  final Duration total;
}

class ScriptRuntime {
  // 前后台的账号库由 HeadlessClaim 排他；同一持有适配的 isolate 串行执行。
  static const _acquireWait = Duration(milliseconds: 120);
  static const _cancelGrace = Duration(milliseconds: 80);
  static int get abandonedWorkers => FlutterQjs.abandonedHostExecutions;
  Isolate? _worker;
  SendPort? _workerPort;
  int _workerId = 0;
  Future<void>? _starting;
  void Function()? _onWorkerExit;
  bool _closed = false;
  void Function()? _cancel;

  Future<HostExecutionLease> _acquireLease() async {
    if (_closed) scriptResourceLimit();
    final clock = Stopwatch()..start();
    final wait = FlutterQjs.beginPriorityWait(HostPriority.edu);
    try {
      while (!_closed && clock.elapsed < _acquireWait) {
        final lease = FlutterQjs.acquireHostLease(priority: HostPriority.edu);
        if (lease != null) return lease;
        await Future<void>.delayed(const Duration(milliseconds: 5));
      }
      scriptResourceLimit();
    } finally {
      wait.end();
    }
  }

  Future<void> _ensureWorker() => _starting ??= () async {
    final ready = ReceivePort(), exited = ReceivePort(), errors = ReceivePort();
    final spawned = await Isolate.spawn(
      _workerLoop,
      ready.sendPort,
      onExit: exited.sendPort,
      onError: errors.sendPort,
      errorsAreFatal: true,
    );
    final handshake = await ready.first as List<Object?>;
    ready.close();
    final port = handshake[0]! as SendPort;
    final workerId = handshake[1]! as int;
    _worker = spawned;
    _workerPort = port;
    _workerId = workerId;
    // Fatal isolate errors are followed by onExit; only onExit / NativeFinalizer
    // marks the worker exited to release any abandoned slot.
    final subscription = errors.listen((_) {});
    exited.listen((_) async {
      FlutterQjs.markHostWorkerExited(workerId);
      if (identical(_worker, spawned)) {
        _worker = null;
        _workerPort = null;
        _workerId = 0;
        _starting = null;
      }
      _onWorkerExit?.call();
      await subscription.cancel();
      errors.close();
      exited.close();
    });
  }();

  void close() {
    _closed = true;
    final port = _workerPort;
    _workerPort = null;
    _worker = null;
    _workerId = 0;
    _starting = null;
    cancel();
    port?.send(null);
  }

  void cancel() => _cancel?.call();
  Future<ScriptRunResult> run({
    required EduPluginManifest manifest,
    required SchoolProfile school,
    required String source,
    required String method,
    required Map<String, Object?> input,
    required Map<String, String> session,
    required ScriptHttp http,
    required ScriptCookies cookies,
    Duration wallLimit = const Duration(seconds: 60),
    bool deterministicSamples = false,
    void Function(String level, String message)? log,
  }) async {
    final lease = await _acquireLease();
    final messages = ReceivePort();
    final result = Completer<ScriptRunResult>();
    final watch = Stopwatch()..start();
    SendPort? command;
    Isolate? workerRef;
    SendPort? workerPortRef;

    var exited = false;
    var stopping = false;
    var settled = false;
    (Object, StackTrace)? pendingError;
    Timer? graceTimer;
    ScriptRunResult? completed;
    final sessionSecrets = <String>{
      for (final value in session.values)
        if (value.runes.length >= 8) value,
    };

    void settleError(Object error, StackTrace stack, {required bool abandon}) {
      if (settled) return;
      settled = true;
      graceTimer?.cancel();
      if (abandon && !exited) {
        lease.abandon();
        workerPortRef?.send(null);
        // 避免在同步 QuickJS FFI 回调内用 Isolate.immediate 强杀导致 Dart VM 栈展开段错误。
        workerRef?.kill(priority: Isolate.beforeNextEvent);
        if (identical(_worker, workerRef)) {
          _worker = null;
          _workerPort = null;
          _workerId = 0;
          _starting = null;
        }
      }
      http.cancel();
      result.completeError(error, stack);
    }

    void requestStop(Object error, StackTrace stack) {
      if (settled) return;
      pendingError ??= (error, stack);
      http.cancel();
      lease.interrupt();
      command?.send({'cancel': true});
      if (stopping) return;
      stopping = true;
      if (exited || (workerRef == null && _starting == null)) {
        settleError(pendingError!.$1, pendingError!.$2, abandon: false);
        return;
      }
      graceTimer = Timer(_cancelGrace, () {
        final err = pendingError!;
        settleError(err.$1, err.$2, abandon: !exited);
      });
    }

    _cancel = () => requestStop(
      const EduAdapterException(
        EduFailure.failed,
        '教务插件调用已取消',
        cause: 'CANCELLED',
      ),
      StackTrace.current,
    );
    final timer = Timer(
      wallLimit,
      () => requestStop(
        const EduAdapterException(
          EduFailure.failed,
          '教务插件超出运行限制',
          cause: 'RESOURCE_LIMIT',
        ),
        StackTrace.current,
      ),
    );
    late StreamSubscription<dynamic> subscription;
    Future<void> cleanMessages() async {
      await subscription.cancel();
      messages.close();
    }

    Timer? executionWatch;
    void armExecutionWatch() {
      executionWatch?.cancel();
      if (stopping || settled) return;
      executionWatch = Timer(
        const Duration(seconds: 2),
        () => requestStop(
          const EduAdapterException(
            EduFailure.failed,
            '教务插件超出运行限制',
            cause: 'RESOURCE_LIMIT',
          ),
          StackTrace.current,
        ),
      );
    }

    http.beginMethod();
    subscription = messages.listen((dynamic message) async {
      if (message is SendPort) {
        command = message;
        if (stopping || settled) {
          command!.send({'cancel': true});
        } else {
          armExecutionWatch();
        }
        return;
      }
      if (settled || message is! Map) return;
      if (message['type'] == 'done') {
        graceTimer?.cancel();
        settled = true;
        if (pendingError case (final err, final stack)) {
          result.completeError(err, stack);
        } else if (completed != null) {
          result.complete(completed!);
        } else {
          result.completeError(
            const EduAdapterException(
              EduFailure.failed,
              '教务插件运行失败',
              cause: 'SCRIPT_ERROR',
            ),
            StackTrace.current,
          );
        }
        return;
      }
      if (stopping) return;
      try {
        if (message['type'] == 'heartbeat') {
          armExecutionWatch();
          return;
        }
        if (message['type'] == 'sessionSecrets') {
          for (final item in message['values'] as List) {
            sessionSecrets.add(item as String);
          }
          return;
        }
        if (message['type'] == 'http') {
          if (method == 'check') scriptInvalidCall();
          final reply = await http.request(
            Map<String, Object?>.from(message['options'] as Map),
          );
          if (!stopping && !settled) {
            command!.send({
              'id': message['id'],
              'value': jsonEncode(reply),
              'cookies': cookies.bridgeSnapshot(
                Uri.parse(school.origin).origin,
              ),
            });
          }
        } else if (message['type'] == 'log') {
          final level = message['level'] as String,
              raw = message['message'] as String;
          if (campusDiagnostics) {
            // 任意插件文本不作为 campusLog 原文输出，掩码在拥有日志出口的一侧完成。
            var text = raw.contains(RegExp(r'<[A-Za-z!/]'))
                ? '[页面内容已隐藏]'
                : raw.replaceAll(
                    RegExp(
                      r'https?://\S+|<[^>]*>|[\r\n]|1[3-9]\d{9}|\b\d{8,}\b',
                    ),
                    '[已隐藏]',
                  );
            for (final secret in [
              ...cookies.allValues,
              ...sessionSecrets,
              input['password'] as String? ?? '',
              input['account'] as String? ?? '',
            ]) {
              if (secret.isNotEmpty) text = text.replaceAll(secret, '[已隐藏]');
            }
            // 诊断出口会写盘。脚本正文只交给开发者页的内存日志。
            campusLog('[EduPlugin] action=script_log level=$level');
            log?.call(level, text);
          }
        } else if (message['type'] == 'result') {
          completed = ScriptRunResult(
            Map<String, Object?>.from(
              jsonDecode(message['output'] as String) as Map,
            ),
            Map<String, String>.from(message['session'] as Map),
            Duration(microseconds: message['cold'] as int),
            Duration(microseconds: message['execution'] as int),
            watch.elapsed,
          );
        } else if (message['type'] == 'error') {
          requestStop(
            EduAdapterException(
              EduFailure.failed,
              '教务插件运行失败',
              cause: message['reason'],
            ),
            StackTrace.current,
          );
        }
      } catch (error, stack) {
        requestStop(error, stack);
      }
    });
    _onWorkerExit = () {
      exited = true;
      if (!settled) {
        final err = pendingError;
        settleError(
          err?.$1 ??
              const EduAdapterException(
                EduFailure.failed,
                '教务插件运行失败',
                cause: 'SCRIPT_ERROR',
              ),
          err?.$2 ?? StackTrace.current,
          abandon: false,
        );
      }
    };
    try {
      await _ensureWorker();
      workerRef = _worker;
      workerPortRef = _workerPort;
      if (stopping || settled || workerPortRef == null) {
        if (!settled) {
          final err = pendingError!;
          settleError(err.$1, err.$2, abandon: false);
        }
        return await result.future;
      }
      lease.armWorker(_workerId);
      workerPortRef.send({
        'slot': lease.id,
        'port': messages.sendPort,
        'school': school,
        'manifest': manifest,
        'source': source,
        'method': method,
        'input': input,
        'session': session,
        'deterministicSamples': deterministicSamples,
        'cookies': cookies.bridgeSnapshot(Uri.parse(school.origin).origin),
      });
      return await result.future;
    } catch (error, stack) {
      if (!settled) {
        exited = workerRef == null;
        settleError(error, stack, abandon: false);
      }
      Error.throwWithStackTrace(error, stack);
    } finally {
      timer.cancel();
      executionWatch?.cancel();
      graceTimer?.cancel();
      http.cancel();
      _cancel = null;
      _onWorkerExit = null;
      await cleanMessages();
      lease.release();
    }
  }
}

Future<void> _workerLoop(SendPort ready) async {
  final workerToken = FlutterQjs.createHostWorker();
  final jobs = ReceivePort();
  ready.send([jobs.sendPort, workerToken.id]);
  try {
    await for (final job in jobs) {
      if (job == null) break;
      await _worker(Map<String, Object?>.from(job as Map));
    }
  } finally {
    jobs.close();
    workerToken.dispose();
  }
}

Future<void> _worker(Map<String, Object?> args) async {
  final cold = Stopwatch()..start();
  final slotId = args['slot'] as int? ?? 0;
  final output = args['port'] as SendPort;
  final commands = ReceivePort();
  output.send(commands.sendPort);
  final pending = <int, Completer<String>>{};
  var sequence = 0;
  var stopped = false;
  final session = Map<String, String>.from(args['session'] as Map);
  var cookieValues = Map<String, Object?>.from(args['cookies'] as Map);
  final host = ScriptHost(
    session,
    deterministicRsa: args['deterministicSamples'] == true,
  );
  final manifest = args['manifest'] as EduPluginManifest,
      school = args['school'] as SchoolProfile;
  String? fatal;
  final engine = FlutterQjs(
    hostSlotId: slotId,
    timeout: 2000,
    memoryLimit: 64 * 1024 * 1024,
    stackSize: 1024 * 1024,
    hostPromiseRejectionHandler: (_) {
      fatal = 'SCRIPT_ERROR';
    },
    callBudget: const Duration(seconds: 5),
  );
  unawaited(engine.dispatch());
  final heartbeat = Timer.periodic(const Duration(milliseconds: 50), (_) {
    if (!stopped) output.send({'type': 'heartbeat'});
  });
  final subscription = commands.listen((dynamic message) {
    if (message is! Map) return;
    if (message['cancel'] == true) {
      stopped = true;
      engine.close();
      for (final future in pending.values) {
        if (!future.isCompleted) future.completeError(StateError('cancelled'));
      }
      pending.clear();
      return;
    }
    cookieValues = Map<String, Object?>.from(message['cookies'] as Map);
    pending.remove(message['id'])?.complete(message['value'] as String);
  });
  String callSync(String method, String encoded) {
    try {
      return jsonEncode(
        host.call(method, List<Object?>.from(jsonDecode(encoded) as List)),
      );
    } catch (error) {
      fatal = error is EduAdapterException
          ? error.cause?.toString() ?? 'SCRIPT_ERROR'
          : 'SCRIPT_ERROR';
      rethrow;
    }
  }

  engine.setGlobal('__sync', callSync);
  engine.setGlobal('__cookie', (dynamic name) {
    if (name is! String || !manifest.readCookies.contains(name)) {
      fatal = 'SCRIPT_ERROR';
      scriptInvalidCall();
    }
    final cookie = cookieValues[name] as Map?;
    final expires = cookie?['expires'] as int?;
    return jsonEncode(
      cookie == null ||
              (expires != null &&
                  expires <= DateTime.now().millisecondsSinceEpoch)
          ? null
          : cookie['value'],
    );
  });
  final logs = <Map<String, String>>[];
  engine.setGlobal('__log', (dynamic level, dynamic message) {
    if (level is! String ||
        message is! String ||
        !{'debug', 'info', 'warn'}.contains(level) ||
        message.runes.length > 500) {
      fatal = 'SCRIPT_ERROR';
      scriptInvalidCall();
    }
    logs.add({'type': 'log', 'level': level, 'message': message});
    if (logs.length > 200) logs.removeAt(0);
  });
  engine.setGlobal('__http', (String options) {
    if (utf8.encode(options).length > scriptBridgeLimit) {
      fatal = 'RESOURCE_LIMIT';
      scriptResourceLimit();
    }
    if (sequence >= 32) {
      fatal = 'RESOURCE_LIMIT';
      scriptResourceLimit();
    }
    final id = sequence++;
    final future = Completer<String>();
    pending[id] = future;
    output.send({'type': 'http', 'id': id, 'options': jsonDecode(options)});
    return future.future;
  });
  engine.setGlobal(
    '__school',
    jsonEncode({
      'id': school.id,
      'name': school.name,
      'origin': school.origin,
      'options': school.options,
    }),
  );
  engine.setGlobal(
    '__capabilities',
    jsonEncode(manifest.capabilities.map((cap) => cap.name).toList()),
  );
  try {
    engine.beginCallBudget();
    final entry = engine.evaluate<JSInvokable>(scriptBootstrap);
    engine.evaluate<dynamic>('void function(){\n${args['source']}\n}();');
    cold.stop();
    final result = await entry.invoke([
      args['method'],
      jsonEncode(args['input']),
    ]);
    entry.free();
    if (result is! String || utf8.encode(result).length > scriptBridgeLimit) {
      scriptResourceLimit();
    }
    if (fatal != null) {
      throw EduAdapterException(EduFailure.failed, '教务插件运行失败', cause: fatal);
    }
    if (!stopped) {
      output.send({
        'type': 'result',
        'output': result,
        'session': session,
        'cold': cold.elapsedMicroseconds,
        'execution': engine.executionTime.inMicroseconds,
      });
    }
  } catch (error) {
    if (!stopped) {
      output.send({
        'type': 'error',
        'reason': error is EduAdapterException
            ? error.cause ?? 'SCRIPT_ERROR'
            : error.toString().contains('budget') ||
                  error.toString().contains('interrupted') ||
                  error.toString().contains('memory')
            ? 'RESOURCE_LIMIT'
            : 'SCRIPT_ERROR',
      });
    }
  } finally {
    if (logs.isNotEmpty) {
      output.send({
        'type': 'sessionSecrets',
        'values': [
          for (final value in session.values)
            if (value.runes.length >= 8) value,
        ],
      });
    }
    for (final record in logs) {
      output.send(record);
    }
    stopped = true;
    heartbeat.cancel();
    engine.close();
    FlutterQjs.finishHostSlotJob(slotId);
    await subscription.cancel();
    commands.close();
    output.send({'type': 'done'});
  }
}
