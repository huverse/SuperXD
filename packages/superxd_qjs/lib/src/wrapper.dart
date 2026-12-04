part of '../superxd_qjs.dart';

dynamic _parseJSException(Pointer<JSContext> ctx, [Pointer<JSValue>? perr]) {
  final e = perr ?? jsGetException(ctx);
  dynamic err;
  try {
    err = _jsToDart(ctx, e);
  } catch (exception) {
    err = exception;
  }
  if (perr == null) jsFreeValue(ctx, e);
  return err;
}

void _definePropertyValue(
  Pointer<JSContext> ctx,
  Pointer<JSValue> obj,
  dynamic key,
  dynamic val, {
  Map<dynamic, Pointer<JSValue>>? cache,
}) {
  final jsAtomVal = _dartToJs(ctx, key, cache: cache);
  final jsAtom = jsValueToAtom(ctx, jsAtomVal);
  try {
    final result = jsDefinePropertyValue(
      ctx,
      obj,
      jsAtom,
      _dartToJs(ctx, val, cache: cache),
      JSProp.configurableWritableEnumerable,
    );
    if (result < 0) {
      throw _parseJSException(ctx) ??
          JSError('JavaScript property allocation failed');
    }
  } finally {
    jsFreeAtom(ctx, jsAtom);
    jsFreeValue(ctx, jsAtomVal);
  }
}

Pointer<JSValue> _jsGetPropertyValue(
  Pointer<JSContext> ctx,
  Pointer<JSValue> obj,
  dynamic key, {
  Map<dynamic, Pointer<JSValue>>? cache,
}) {
  final jsAtomVal = _dartToJs(ctx, key, cache: cache);
  final jsAtom = jsValueToAtom(ctx, jsAtomVal);
  final jsProp = jsGetProperty(ctx, obj, jsAtom);
  jsFreeAtom(ctx, jsAtom);
  jsFreeValue(ctx, jsAtomVal);
  return jsProp;
}

Pointer<JSValue> _dartToJs(
  Pointer<JSContext> ctx,
  dynamic value, {
  Map<dynamic, Pointer<JSValue>>? cache,
}) {
  if (cache != null) return _convertDartToJs(ctx, value, cache: cache);
  final owned = Map<dynamic, Pointer<JSValue>>.identity();
  try {
    return _convertDartToJs(ctx, value, cache: owned);
  } finally {
    for (final cell in owned.values) {
      jsFreeValue(ctx, cell);
    }
  }
}

Pointer<JSValue> _convertDartToJs(
  Pointer<JSContext> ctx,
  dynamic val, {
  Map<dynamic, Pointer<JSValue>>? cache,
}) {
  if (val == null) return jsUNDEFINED();
  if (val is Error) return _dartToJs(ctx, JSError(val, val.stackTrace));
  if (val is Exception) return _dartToJs(ctx, JSError(val));
  if (val is JSError) {
    final ret = jsNewError(ctx);
    if (jsIsException(ret) != 0) {
      jsFreeValue(ctx, ret);
      throw _parseJSException(ctx) ??
          JSError('JavaScript error allocation failed');
    }
    try {
      _definePropertyValue(ctx, ret, "name", "");
      _definePropertyValue(ctx, ret, "message", val.message);
      _definePropertyValue(ctx, ret, "stack", val.stack);
      return ret;
    } catch (_) {
      jsFreeValue(ctx, ret);
      rethrow;
    }
  }
  if (val is _JSObject) return jsDupValue(ctx, val._val!);
  if (val is Future) {
    final resolvingFunc = calloc<Uint8>(sizeOfJSValue * 2).cast<JSValue>();
    final resolvingFunc2 = Pointer<JSValue>.fromAddress(
      resolvingFunc.address + sizeOfJSValue,
    );
    final ret = jsNewPromiseCapability(ctx, resolvingFunc);
    if (jsIsException(ret) != 0) {
      calloc.free(resolvingFunc);
      jsFreeValue(ctx, ret);
      throw _parseJSException(ctx) ??
          JSError('JavaScript promise allocation failed');
    }
    _JSFunction? res;
    _JSFunction? rej;
    try {
      res = _jsToDart(ctx, resolvingFunc);
      rej = _jsToDart(ctx, resolvingFunc2);
    } catch (_) {
      res?.free();
      rej?.free();
      jsFreeValue(ctx, ret);
      rethrow;
    } finally {
      jsFreeValue(ctx, resolvingFunc, free: false);
      jsFreeValue(ctx, resolvingFunc2, free: false);
      calloc.free(resolvingFunc);
    }
    final resolveFn = res!;
    final rejectFn = rej!;
    final refRes = _DartObject(ctx, resolveFn);
    final refRej = _DartObject(ctx, rejectFn);
    resolveFn.free();
    rejectFn.free();
    final rt = jsGetRuntime(ctx);
    final runtime = runtimeOpaques[rt];
    if (runtime != null) runtime.pendingHostCalls++;
    void settle(dynamic value, bool failed) {
      if (!identical(runtimeOpaques[rt], runtime)) return;
      try {
        (failed ? rejectFn : resolveFn).invoke([value]);
      } catch (error) {
        final pending = [...?runtime?.pendingPromises];
        runtime?.pendingPromises.clear();
        for (final completer in pending) {
          if (!completer.isCompleted) completer.completeError(error);
        }
      } finally {
        if (runtime != null) runtime.pendingHostCalls--;
        refRes.free();
        refRej.free();
      }
    }

    val.then<void>(
      (value) => settle(value, false),
      onError: (Object error, StackTrace stack) => settle(error, true),
    );
    return ret;
  }
  cache ??= <dynamic, Pointer<JSValue>>{};
  if (val is bool) return jsNewBool(ctx, val ? 1 : 0);
  if (val is int) return jsNewInt64(ctx, val);
  if (val is double) return jsNewFloat64(ctx, val);
  if (val is String) return jsNewString(ctx, val);
  if (val is Uint8List) {
    final ptr = malloc<Uint8>(val.length);
    final byteList = ptr.asTypedList(val.length);
    byteList.setAll(0, val);
    final ret = jsNewArrayBufferCopy(ctx, ptr, val.length);
    malloc.free(ptr);
    return ret;
  }
  if (cache.containsKey(val)) {
    return jsDupValue(ctx, cache[val]!);
  }
  if (val is List) {
    final ret = jsNewArray(ctx);
    cache[val] = jsDupValue(ctx, ret);
    try {
      for (int i = 0; i < val.length; ++i) {
        _definePropertyValue(ctx, ret, i, val[i], cache: cache);
      }
      return ret;
    } catch (_) {
      jsFreeValue(ctx, ret);
      rethrow;
    }
  }
  if (val is Map) {
    final ret = jsNewObject(ctx);
    cache[val] = jsDupValue(ctx, ret);
    try {
      for (MapEntry<dynamic, dynamic> entry in val.entries) {
        _definePropertyValue(ctx, ret, entry.key, entry.value, cache: cache);
      }
      return ret;
    } catch (_) {
      jsFreeValue(ctx, ret);
      rethrow;
    }
  }
  // wrap Function to JSInvokable
  final valWrap = JSInvokable._wrap(val);
  final dartObjectClassId =
      runtimeOpaques[jsGetRuntime(ctx)]?.dartObjectClassId ?? 0;
  if (dartObjectClassId == 0) return jsUNDEFINED();
  final dartObject = jsNewObjectClass(
    ctx,
    dartObjectClassId,
    identityHashCode(_DartObject(ctx, valWrap)),
  );
  if (valWrap is JSInvokable) {
    final ret = jsNewCFunction(ctx, dartObject);
    jsFreeValue(ctx, dartObject);
    return ret;
  }
  return dartObject;
}

dynamic _jsToDart(
  Pointer<JSContext> ctx,
  Pointer<JSValue> value, {
  Map<int, dynamic>? cache,
}) {
  final runtime = jsGetRuntime(ctx);
  jsBeginConversion(runtime);
  try {
    if (jsWasInterrupted(runtime) != 0) {
      throw JSError('JavaScript execution budget exceeded');
    }
    if (jsIsException(value) != 0) {
      throw _parseJSException(ctx) ?? JSError('JavaScript conversion failed');
    }
    final result = _convertJsToDart(ctx, value, cache: cache);
    if (jsWasInterrupted(runtime) != 0) {
      throw JSError('JavaScript execution budget exceeded');
    }
    return result;
  } finally {
    jsEndConversion(runtime);
  }
}

dynamic _convertJsToDart(
  Pointer<JSContext> ctx,
  Pointer<JSValue> val, {
  Map<int, dynamic>? cache,
}) {
  cache ??= {};
  final tag = jsValueGetTag(val);
  if (jsTagIsFloat64(tag) != 0) {
    var res = jsToFloat64(ctx, val);
    if (res.isNaN || res.isInfinite) return res;
    if (res.ceil() == res) return res.toInt();
    return res;
  }
  switch (tag) {
    case JSTag.bool:
      return jsToBool(ctx, val) != 0;
    case JSTag.int:
      return jsToInt64(ctx, val);
    case JSTag.string:
      return jsToCString(ctx, val);
    case JSTag.object:
      final rt = jsGetRuntime(ctx);
      final dartObjectClassId = runtimeOpaques[rt]?.dartObjectClassId;
      if (dartObjectClassId != null) {
        final dartObject = _DartObject.fromAddress(
          rt,
          jsGetObjectOpaque(val, dartObjectClassId),
        );
        if (dartObject != null) return dartObject._obj;
      }
      final psize = malloc<IntPtr>();
      final buf = jsGetArrayBuffer(ctx, psize, val);
      final size = psize.value;
      malloc.free(psize);
      if (buf.address != 0) {
        return Uint8List.fromList(buf.asTypedList(size));
      }
      final valptr = jsValueGetPtr(val);
      if (cache.containsKey(valptr)) {
        return cache[valptr];
      }
      if (jsIsFunction(ctx, val) != 0) {
        return _JSFunction(ctx, val);
      } else if (jsIsError(ctx, val) != 0) {
        final err = jsToCString(ctx, val);
        final pstack = _jsGetPropertyValue(ctx, val, 'stack');
        try {
          final stack =
              jsIsException(pstack) == 0 && jsToBool(ctx, pstack) > 0
              ? jsToCString(ctx, pstack)
              : null;
          return JSError(err, stack);
        } finally {
          jsFreeValue(ctx, pstack);
        }
      } else if (jsIsPromise(ctx, val) != 0) {
        final jsPromiseThen = _jsGetPropertyValue(ctx, val, 'then');
        final _JSFunction promiseThen;
        try {
          promiseThen = _jsToDart(
            ctx,
            jsPromiseThen,
            cache: cache,
          );
        } finally {
          jsFreeValue(ctx, jsPromiseThen);
        }
        final completer = Completer<dynamic>();
        completer.future.catchError((e) {});
        final runtime = runtimeOpaques[jsGetRuntime(ctx)];
        runtime?.pendingPromises.add(completer);
        final jsPromise = _JSObject(ctx, val);
        final jsRet = promiseThen._invoke([
          (v) {
            JSRef.dupRecursive(v);
            if (!completer.isCompleted) completer.complete(v);
            runtime?.pendingPromises.remove(completer);
          },
          (e) {
            JSRef.dupRecursive(e);
            // `throw null` is allowed in js
            if (!completer.isCompleted) completer.completeError(e ?? "null");
            runtime?.pendingPromises.remove(completer);
          },
        ], jsPromise);
        jsPromise.free();
        promiseThen.free();
        final isException = jsIsException(jsRet) != 0;
        jsFreeValue(ctx, jsRet);
        if (isException) throw _parseJSException(ctx);
        return completer.future;
      } else if (jsIsArray(ctx, val) != 0) {
        final jslength = _jsGetPropertyValue(ctx, val, 'length');
        final int length;
        try {
          length = jsToInt64(ctx, jslength);
        } finally {
          jsFreeValue(ctx, jslength);
        }
        final ret = [];
        cache[valptr] = ret;
        for (var i = 0; i < length; ++i) {
          final jsProp = _jsGetPropertyValue(ctx, val, i);
          try {
            ret.add(_jsToDart(ctx, jsProp, cache: cache));
          } finally {
            jsFreeValue(ctx, jsProp);
          }
        }
        return ret;
      } else if (jsIsMap(ctx, val) != 0) {
        final map = {};
        final jsMap = _JSObject(ctx, val);
        void callback(key, value) {
          map[key] = value;
        }

        var jsFunc = jsEval(
          ctx,
          "(m, callback) => { m.forEach((value, key, _) => { callback(key, value) }) }",
          "eval",
          JSEvalFlag.global,
        );
        var func = _jsToDart(ctx, jsFunc) as JSInvokable;
        jsFreeValue(ctx, jsFunc);
        func.invoke([jsMap, callback]);
        jsMap.destroy();
        func.destroy();
        return map;
      } else {
        final ptab = malloc<Pointer<JSPropertyEnum>>();
        final plen = malloc<Uint32>();
        if (jsGetOwnPropertyNames(ctx, ptab, plen, val, -1) != 0) {
          malloc.free(plen);
          malloc.free(ptab);
          throw _parseJSException(ctx) ??
              JSError('JavaScript property enumeration failed');
        }
        final len = plen.value;
        malloc.free(plen);
        final ret = <String, dynamic>{};
        cache[valptr] = ret;
        try {
          for (var i = 0; i < len; ++i) {
            final jsAtom = jsPropertyEnumGetAtom(ptab.value, i);
            final jsAtomValue = jsAtomToValue(ctx, jsAtom);
            final jsProp = jsGetProperty(ctx, val, jsAtom);
            try {
              ret[_jsToDart(ctx, jsAtomValue, cache: cache).toString()] =
                  _jsToDart(ctx, jsProp, cache: cache);
            } finally {
              jsFreeValue(ctx, jsAtomValue);
              jsFreeValue(ctx, jsProp);
            }
          }
        } finally {
          for (var i = 0; i < len; ++i) {
            jsFreeAtom(ctx, jsPropertyEnumGetAtom(ptab.value, i));
          }
          jsFree(ctx, ptab.value);
          malloc.free(ptab);
        }
        return ret;
      }
    default:
  }
  return null;
}
