part of '../superxd_qjs.dart';

/// Handler function to manage js module.
typedef JsModuleHandler = String Function(String name);

/// Handler to manage unhandled promise rejection.
typedef JsHostPromiseRejectionHandler = void Function(dynamic reason);

final NativeFinalizer _hostSlotFinalizer = NativeFinalizer(
  jsReleaseHostSlotFinalizerPtr(),
);
final NativeFinalizer _hostWorkerFinalizer = NativeFinalizer(
  jsDisposeHostWorkerFinalizerPtr(),
);
final NativeFinalizer _waitFinalizer = NativeFinalizer(
  jsEndPriorityWaitFinalizerPtr(),
);

// [人工决策-2026-12-18 17:20:23] 2A+C 漫画与教务共用进程单槽，教务等候时优先中断漫画计算。
enum HostPriority {
  manga(0),
  edu(1);

  const HostPriority(this.value);
  final int value;
}

/// Released in a finally block, or by the VM if the waiting isolate is killed.
final class HostPriorityWait implements Finalizable {
  HostPriorityWait._(this._priority) {
    final token = jsBeginPriorityWait(_priority.value);
    if (token != nullptr) _waitFinalizer.attach(this, token, detach: this);
  }
  final HostPriority _priority;
  bool _ended = false;

  void end() {
    if (_ended) return;
    _ended = true;
    _waitFinalizer.detach(this);
    jsEndPriorityWait(_priority.value);
  }
}

final class HostWorkerToken implements Finalizable {
  HostWorkerToken._(this._ptr, this.id) {
    _hostWorkerFinalizer.attach(this, _ptr, detach: this);
  }
  Pointer<Void> _ptr;
  final int id;
  bool _disposed = false;

  void dispose() {
    if (_disposed) return;
    _disposed = true;
    _hostWorkerFinalizer.detach(this);
    jsDisposeHostWorker(_ptr);
    _ptr = nullptr;
  }
}

final class HostExecutionLease implements Finalizable {
  HostExecutionLease._(this._ptr, this.id) {
    _hostSlotFinalizer.attach(this, _ptr, detach: this);
  }
  Pointer<Void> _ptr;
  final int id;
  bool _released = false;

  void interrupt() {
    jsInterruptHostSlot(id);
  }

  void armWorker(int workerId) {
    if (_released || workerId <= 0) return;
    jsArmHostSlotWorker(id, workerId);
  }

  void abandon() {
    if (_released) return;
    jsAbandonHostSlot(id);
  }

  void release() {
    if (_released) return;
    _released = true;
    _hostSlotFinalizer.detach(this);
    jsReleaseHostSlot(_ptr);
    _ptr = nullptr;
  }
}

/// Quickjs engine for flutter.
class FlutterQjs {
  static int get abandonedHostExecutions => jsAbandonedHostExecution();
  static HostPriorityWait beginPriorityWait(HostPriority priority) =>
      HostPriorityWait._(priority);

  static HostExecutionLease? acquireHostLease({
    HostPriority priority = HostPriority.edu,
  }) {
    final out = calloc<Int64>();
    try {
      final ptr = jsAcquireHostSlotWithPriority(priority.value, out);
      return ptr == nullptr ? null : HostExecutionLease._(ptr, out.value);
    } finally {
      calloc.free(out);
    }
  }

  static HostWorkerToken createHostWorker() {
    final out = calloc<Int64>();
    try {
      final ptr = jsCreateHostWorker(out);
      return HostWorkerToken._(ptr, out.value);
    } finally {
      calloc.free(out);
    }
  }

  static void markHostWorkerExited(int workerId) {
    if (workerId > 0) jsMarkHostWorkerExited(workerId);
  }

  static void finishHostSlotJob(int slotId) {
    if (slotId > 0) jsFinishHostSlotJob(slotId);
  }

  static void interruptHostExecution() => jsInterruptHostExecution();

  /// Live C bridge JSValue cells, including all runtimes in this process.
  /// Used for native leak regression checks; not a JavaScript capability.
  static int get liveNativeValueCells => jsLiveValueCells();
  Pointer<JSRuntime>? _rt;
  Pointer<JSContext>? _ctx;
  bool _closed = false;

  /// Max stack size for quickjs.
  final int? stackSize;

  /// Max stack size for quickjs.
  final int? timeout;

  /// Max memory for quickjs.
  final int? memoryLimit;

  /// Message Port for event loop.
  ///
  /// Calling [close] closes this port automatically and stops [dispatch].
  ReceivePort port = ReceivePort();

  /// Handler function to manage js module.
  final JsModuleHandler? moduleHandler;

  /// Handler function to manage js module.
  final JsHostPromiseRejectionHandler? hostPromiseRejectionHandler;

  final int maxJobsPerBatch;
  final Duration executionBudget;
  final Duration callBudget;
  /// Pass the supervisor lease id to workers. Standalone engines have no slot.
  final int? hostSlotId;
  int _generation = 0;
  bool _batchScheduled = false;

  FlutterQjs({
    this.hostSlotId,
    this.moduleHandler,
    this.stackSize,
    this.timeout,
    this.memoryLimit,
    this.hostPromiseRejectionHandler,
    this.maxJobsPerBatch = 100,
    this.executionBudget = const Duration(milliseconds: 25),
    this.callBudget = const Duration(seconds: 5),
  });

  void _ensureEngine() {
    if (_rt != null) return;
    if (_closed) {
      port = ReceivePort();
      _closed = false;
    }
    final rt = jsNewRuntime(
      (ctx, type, ptr) {
        try {
          switch (type) {
            case JSChannelType.method:
              final pdata = ptr.cast<Pointer<JSValue>>();
              final argc = (pdata + 1).value.cast<Int32>().value;
              final pargs = [];
              for (var i = 0; i < argc; ++i) {
                pargs.add(
                  _jsToDart(
                    ctx,
                    Pointer.fromAddress(
                      (pdata + 2).value.address + sizeOfJSValue * i,
                    ),
                  ),
                );
              }
              final JSInvokable func = _jsToDart(ctx, (pdata + 3).value);
              return _dartToJs(
                ctx,
                func.invoke(
                  pargs,
                  func is _DartFunction && !func.passThis
                      ? null
                      : _jsToDart(ctx, pdata.value),
                ),
              );
            case JSChannelType.module:
              if (moduleHandler == null) throw JSError('No ModuleHandler');
              final ret = moduleHandler!(
                ptr.cast<Utf8>().toDartString(),
              ).toNativeUtf8();
              Future.microtask(() {
                malloc.free(ret);
              });
              return ret.cast();
            case JSChannelType.promiseTrack:
              final err = _parseJSException(ctx, ptr);
              if (hostPromiseRejectionHandler != null) {
                hostPromiseRejectionHandler!(err);
              } else {
                print('unhandled promise rejection: $err');
              }
              return nullptr;
            case JSChannelType.freeObject:
              final rt = ctx.cast<JSRuntime>();
              _DartObject.fromAddress(rt, ptr.address)?.free();
              return nullptr;
          }
          throw JSError('call channel with wrong type');
        } catch (e) {
          if (type == JSChannelType.freeObject) {
            print('DartObject release error: $e');
            return nullptr;
          }
          if (type == JSChannelType.module) {
            print('host Promise Rejection Handler error: $e');
            return nullptr;
          }
          try {
            final throwObj = _dartToJs(ctx, e);
            final err = jsThrow(ctx, throwObj);
            jsFreeValue(ctx, throwObj);
            if (type == JSChannelType.module) {
              jsFreeValue(ctx, err);
              return nullptr;
            }
            return err;
          } catch (_) {
            return type == JSChannelType.module ? nullptr : jsEXCEPTION();
          }
        }
      },
      timeout ?? 0,
      port,
      hostSlotId ?? 0,
    );
    final stackSize = this.stackSize ?? 0;
    if (stackSize > 0) jsSetMaxStackSize(rt, stackSize);
    final memoryLimit = this.memoryLimit ?? 0;
    if (memoryLimit > 0) jsSetMemoryLimit(rt, memoryLimit);
    jsSetExecutionBudget(rt, callBudget.inMilliseconds);
    _rt = rt;
    _ctx = jsNewContext(rt);
  }

  /// Free Runtime and Context which can be recreate when evaluate again.
  void close() {
    port.close();
    _closed = true;
    final rt = _rt;
    final ctx = _ctx;
    _generation++;
    _batchScheduled = false;
    if (rt != null) _rejectPending(rt, JSError('Runtime closed'));
    _rt = null;
    _ctx = null;
    if (ctx != null) jsFreeContext(ctx);
    if (rt == null) return;
    try {
      jsFreeRuntime(rt);
    } on String catch (e) {
      throw JSError(e);
    }
  }

  void _executePendingJob() {
    final rt = _rt;
    final ctx = _ctx;
    if (rt == null || ctx == null) return;
    final watch = Stopwatch()..start();
    var jobs = 0;
    while (jobs < maxJobsPerBatch && watch.elapsed < executionBudget) {
      final err = jsExecutePendingJob(rt);
      if (err <= 0) {
        if (err < 0) {
          final error = _parseJSException(ctx);
          _rejectPending(rt, error);
        }
        return;
      }
      jobs++;
    }
    if (!_batchScheduled) {
      _batchScheduled = true;
      final generation = _generation;
      Timer.run(() {
        if (_closed || generation != _generation) return;
        _batchScheduled = false;
        _executePendingJob();
      });
    }
  }

  /// Dispatch JavaScript jobs from the native channel. Each event handles a
  /// bounded batch so a self-rescheduling Promise cannot monopolize the Dart
  /// event loop; the next batch is queued as a separate event.
  Future<void> dispatch() async {
    await for (final _ in port) {
      _executePendingJob();
    }
  }

  void _rejectPending(Pointer<JSRuntime> rt, Object error) {
    final runtime = runtimeOpaques[rt];
    final pending = [...?runtime?.pendingPromises];
    runtime?.pendingPromises.clear();
    for (final completer in pending) {
      if (!completer.isCompleted) completer.completeError(error);
    }
  }

  /// Starts one host operation's cumulative native execution budget.
  /// Call once before evaluating its entry expression, never from a JS callback
  /// or while the previous operation still has a pending returned Promise.
  void beginCallBudget({Duration? budget}) {
    _ensureEngine();
    if (hasPendingTasks) {
      throw StateError('Previous JavaScript operation is still pending');
    }
    jsBeginCallBudget(_rt!, (budget ?? callBudget).inMilliseconds);
  }

  /// Includes jobs and host Futures even when JS discarded the return value.
  bool get hasPendingTasks {
    final runtime = _rt;
    if (runtime == null) return false;
    final opaque = runtimeOpaques[runtime];
    return jsHasPendingJob(runtime) != 0 ||
        (opaque?.pendingHostCalls ?? 0) != 0 ||
        (opaque?.pendingPromises.isNotEmpty ?? false);
  }

  Duration get executionTime =>
      Duration(microseconds: _rt == null ? 0 : jsExecutionMicroseconds(_rt!));

  /// Set by either the native deadline or a host interrupt, never by JS errors.
  bool get wasInterrupted => _rt != null && jsWasInterrupted(_rt!) != 0;

  /// Evaluate js script.
  T evaluate<T>(String command, {String? name, int? evalFlags}) {
    _ensureEngine();
    final ctx = _ctx!;
    final jsval = jsEval(
      ctx,
      command,
      name ?? '<eval>',
      evalFlags ?? JSEvalFlag.global,
    );
    if (jsIsException(jsval) != 0) {
      jsFreeValue(ctx, jsval);
      throw _parseJSException(ctx);
    }
    try {
      return _jsToDart(ctx, jsval) as T;
    } finally {
      jsFreeValue(ctx, jsval);
    }
  }

  /// Set a property on `globalThis`.
  void setGlobal(String symbolName, dynamic value) {
    _ensureEngine();
    final ctx = _ctx!;
    final global = jsGetGlobalObject(ctx);
    try {
      _definePropertyValue(ctx, global, symbolName, value);
    } finally {
      jsFreeValue(ctx, global);
    }
  }
}
