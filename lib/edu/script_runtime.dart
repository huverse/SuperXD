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
  static int get abandonedWorkers => FlutterQjs.abandonedHostExecutions;
  Isolate? _worker;
  SendPort? _workerPort;
  Future<void>? _starting;
  void Function()? _onWorkerExit;
  bool _closed = false;
  void Function()? _cancel;
  Future<void> _ensureWorker() => _starting ??= () async {
    final ready = ReceivePort(), exited = ReceivePort(), errors = ReceivePort();
    _worker = await Isolate.spawn(
      _workerLoop,
      ready.sendPort,
      onExit: exited.sendPort,
      onError: errors.sendPort,
      errorsAreFatal: true,
    );
    // Fatal isolate errors are followed by onExit; only onExit releases the
    // abandoned slot, never the earlier error notification.
    final subscription = errors.listen((_) {});
    exited.listen((_) async {
      _onWorkerExit?.call();
      await subscription.cancel();
      errors.close();
      exited.close();
    });
    _workerPort = await ready.first as SendPort;
    ready.close();
  }();
  void close() {
    _closed = true;
    cancel();
    _workerPort?.send(null);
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
    void Function(String level, String message)? log,
  }) async {
    if (_closed || !FlutterQjs.acquireHostExecution()) scriptResourceLimit();
    final messages = ReceivePort();
    final result = Completer<ScriptRunResult>();
    final watch = Stopwatch()..start();
    SendPort? command;

    var abandoned = false;
    var released = false;
    void releaseOnce() {
      if (!released) {
        released = true;
        FlutterQjs.releaseHostExecution();
      }
    }

    var exited = false;
    var settled = false;
    ScriptRunResult? completed;
    void finishError(Object error, StackTrace stack) {
      if (settled) return;
      settled = true;
      abandoned = !exited;
      if (abandoned) FlutterQjs.abandonHostExecution();
      _workerPort?.send(null);
      _workerPort = null;
      _worker = null;
      _starting = null;
      http.cancel();
      command?.send({'cancel': true});
      result.completeError(error, stack);
    }

    _cancel = () => finishError(
      const EduAdapterException(
        EduFailure.failed,
        '教务插件调用已取消',
        cause: 'CANCELLED',
      ),
      StackTrace.current,
    );
    final timer = Timer(
      wallLimit,
      () => finishError(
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
      executionWatch = Timer(
        const Duration(seconds: 2),
        () => finishError(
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
        armExecutionWatch();
        if (settled) command!.send({'cancel': true});
        return;
      }
      if (settled || message is! Map) return;
      try {
        if (message['type'] == 'heartbeat') {
          armExecutionWatch();
          return;
        }
        if (message['type'] == 'http') {
          if (method == 'check') scriptInvalidCall();
          final reply = await http.request(
            Map<String, Object?>.from(message['options'] as Map),
          );
          if (!settled) {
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
              ...cookies.values(Uri.parse(school.origin).origin).values,
              input['password'] as String? ?? '',
              input['account'] as String? ?? '',
            ]) {
              if (secret.isNotEmpty) text = text.replaceAll(secret, '[已隐藏]');
            }
            campusLog(
              '[EduPlugin] action=script_log level=$level message=$text',
            );
            log?.call(level, text);
          }
        } else if (message['type'] == 'done') {
          if (!settled && completed != null) {
            settled = true;
            result.complete(completed!);
          }
          if (!abandoned) {
            _onWorkerExit = null;
            await cleanMessages();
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
          finishError(
            EduAdapterException(
              EduFailure.failed,
              '教务插件运行失败',
              cause: message['reason'],
            ),
            StackTrace.current,
          );
        }
      } catch (error, stack) {
        finishError(error, stack);
      }
    });
    _onWorkerExit = () {
      exited = true;
      if (abandoned) {
        releaseOnce();
        abandoned = false;
      }
      if (!settled) {
        finishError(
          const EduAdapterException(
            EduFailure.failed,
            '教务插件运行失败',
            cause: 'SCRIPT_ERROR',
          ),
          StackTrace.current,
        );
      }
      unawaited(cleanMessages());
    };
    try {
      await _ensureWorker();
      if (settled) {
        _workerPort?.send(null);
        return await result.future;
      }
      _workerPort!.send({
        'port': messages.sendPort,
        'school': school,
        'manifest': manifest,
        'source': source,
        'method': method,
        'input': input,
        'session': session,
        'cookies': cookies.bridgeSnapshot(Uri.parse(school.origin).origin),
      });
      return await result.future;
    } catch (error, stack) {
      if (_worker == null && !settled) {
        exited = true;
        finishError(error, stack);
        await cleanMessages();
      }
      Error.throwWithStackTrace(error, stack);
    } finally {
      timer.cancel();
      executionWatch?.cancel();
      http.cancel();
      _cancel = null;
      if (!abandoned) releaseOnce();
    }
  }
}

Future<void> _workerLoop(SendPort ready) async {
  final jobs = ReceivePort();
  ready.send(jobs.sendPort);
  await for (final job in jobs) {
    if (job == null) break;
    await _worker(Map<String, Object?>.from(job as Map));
  }
  jobs.close();
}

Future<void> _worker(Map<String, Object?> args) async {
  final cold = Stopwatch()..start();
  final output = args['port'] as SendPort;
  final commands = ReceivePort();
  output.send(commands.sendPort);
  final pending = <int, Completer<String>>{};
  var sequence = 0;
  var stopped = false;
  final session = Map<String, String>.from(args['session'] as Map);
  var cookieValues = Map<String, Object?>.from(args['cookies'] as Map);
  final host = ScriptHost(session);
  final manifest = args['manifest'] as EduPluginManifest,
      school = args['school'] as SchoolProfile;
  String? fatal;
  final engine = FlutterQjs(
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
    for (final record in logs) {
      output.send(record);
    }
    stopped = true;
    heartbeat.cancel();
    engine.close();
    await subscription.cancel();
    commands.close();
    output.send({'type': 'done'});
  }
}
