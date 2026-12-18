import 'dart:async';
import 'dart:ffi';
import 'dart:isolate';
import 'package:ffi/ffi.dart';

extension ListFirstWhere<T> on Iterable<T> {
  T? firstWhereOrNull(bool Function(T) test) {
    try {
      return firstWhere(test);
    } on StateError {
      return null;
    }
  }
}

abstract class JSRef {
  int _refCount = 0;
  bool _destroyed = false;

  void dup() {
    if (_destroyed) return;
    _refCount++;
  }

  void free() {
    if (_destroyed) return;
    _refCount--;
    if (_refCount < 0) {
      _destroyed = true;
      destroy();
    }
  }

  void destroy();

  static void freeRecursive(dynamic obj) {
    _callRecursive(obj, (ref) => ref.free());
  }

  static void dupRecursive(dynamic obj) {
    _callRecursive(obj, (ref) => ref.dup());
  }

  static void _callRecursive(
    dynamic obj,
    void Function(JSRef) cb, [
    Set? cache,
  ]) {
    if (obj == null) return;
    cache ??= <dynamic>{};
    if (cache.contains(obj)) return;
    if (obj is List) {
      cache.add(obj);
      for (var e in List.from(obj)) {
        _callRecursive(e, cb, cache);
      }
    }
    if (obj is Map) {
      cache.add(obj);
      obj.values.toList().forEach((e) => _callRecursive(e, cb, cache));
    }
    if (obj is JSRef) {
      cb(obj);
    }
  }
}

abstract class JSRefLeakable {}

class JSEvalFlag {
  static const global = 0 << 0;
  static const module = 1 << 0;
}

class JSChannelType {
  static const method = 0;
  static const module = 1;
  static const promiseTrack = 2;
  static const freeObject = 3;
}

class JSProp {
  static const configurable = (1 << 0);
  static const writable = (1 << 1);
  static const enumerable = (1 << 2);
  static const configurableWritableEnumerable =
      (configurable | writable | enumerable);
}

class JSTag {
  static const first = -11; /* first negative tag */
  static const bigDecimal = -11;
  static const bigInt = -10;
  static const bigFloat = -9;
  static const symbol = -8;
  static const string = -7;
  static const module = -3; /* used internally */
  static const functionBytecode = -2; /* used internally */
  static const object = -1;

  static const int = 0;
  static const bool = 1;
  static const nullValue = 2;
  static const undefined = 3;
  static const uninitialized = 4;
  static const catchOffset = 5;
  static const exception = 6;
  static const float64 = 7;
}

abstract base class JSValue extends Opaque {}

abstract base class JSContext extends Opaque {}

abstract base class JSRuntime extends Opaque {}

abstract base class JSPropertyEnum extends Opaque {}

class JSFunctionFinalizerToken {
  Pointer<JSRuntime>? _rt;
  Pointer<JSValue>? _val;
  Object? _owner;
  bool _released = false;

  JSFunctionFinalizerToken(this._rt, this._val);

  void setOwner(Object owner) {
    _owner = WeakReference(owner);
  }

  void detach() {
    if (_released) return;
    _released = true;
    final rt = _rt;
    _rt = null;
    _val = null;
    _owner = null;
    if (rt != null) {
      runtimeOpaques[rt]?.removeFunctionToken(this);
    }
  }

  void release() {
    _release(null);
  }

  void releaseForRuntime(void Function(Object owner)? markOwnerReleased) {
    _release(markOwnerReleased);
  }

  void _release(void Function(Object owner)? markOwnerReleased) {
    if (_released) return;
    _released = true;
    final rt = _rt;
    final val = _val;
    final owner = (_owner as WeakReference?)?.target;
    _rt = null;
    _val = null;
    _owner = null;
    if (owner != null) {
      markOwnerReleased?.call(owner);
    }
    if (rt == null || val == null) return;
    runtimeOpaques[rt]?.removeFunctionToken(this);
    if (!runtimeOpaques.containsKey(rt)) return;
    jsFreeValueRT(rt, val);
  }
}

abstract class JSFunctionOwner {
  void markReleased();
}

const _qjsAssetId = 'package:superxd_qjs/superxd_qjs';

/// DLLEXPORT JSValue *jsThrow(JSContext *ctx, JSValue *obj)
@Native<Pointer<JSValue> Function(Pointer<JSContext>, Pointer<JSValue>)>(
  assetId: _qjsAssetId,
  symbol: 'jsThrow',
)
external Pointer<JSValue> jsThrow(Pointer<JSContext> ctx, Pointer<JSValue> obj);

/// JSValue *jsEXCEPTION()
@Native<Pointer<JSValue> Function()>(
  assetId: _qjsAssetId,
  symbol: 'jsEXCEPTION',
)
external Pointer<JSValue> jsEXCEPTION();

/// JSValue *jsUNDEFINED()
@Native<Pointer<JSValue> Function()>(
  assetId: _qjsAssetId,
  symbol: 'jsUNDEFINED',
)
external Pointer<JSValue> jsUNDEFINED();

typedef JSChannel =
    Pointer<JSValue> Function(
      Pointer<JSContext> ctx,
      int method,
      Pointer<JSValue> argv,
    );
typedef _JSChannelNative =
    Pointer<JSValue> Function(
      Pointer<JSContext> ctx,
      Int method,
      Pointer<JSValue> argv,
    );

@Native<
  Pointer<JSRuntime> Function(Pointer<NativeFunction<_JSChannelNative>>, Int64, Int64)
>(assetId: _qjsAssetId, symbol: 'jsNewRuntimeForSlot')
external Pointer<JSRuntime> _jsNewRuntime(
  Pointer<NativeFunction<_JSChannelNative>> channel,
  int timeout,
  int slotId,
);

class JSRuntimeOpaque {
  final JSChannel _channel;
  final List<JSRef> _ref = [];
  final Set<JSFunctionFinalizerToken> _functionTokens = {};
  final ReceivePort _port;
  int? _dartObjectClassId;
  final List<Completer<dynamic>> pendingPromises = [];
  int pendingHostCalls = 0;
  JSRuntimeOpaque(this._channel, this._port);

  int? get dartObjectClassId => _dartObjectClassId;

  void addRef(JSRef ref) => _ref.add(ref);

  bool removeRef(JSRef ref) => _ref.remove(ref);

  void addFunctionToken(JSFunctionFinalizerToken token) {
    _functionTokens.add(token);
  }

  void removeFunctionToken(JSFunctionFinalizerToken token) {
    _functionTokens.remove(token);
  }

  JSRef? getRef(bool Function(JSRef ref) test) {
    return _ref.firstWhereOrNull(test);
  }
}

final Map<Pointer<JSRuntime>, JSRuntimeOpaque> runtimeOpaques = {};

Pointer<JSValue> channelDispacher(
  Pointer<JSContext> ctx,
  int type,
  Pointer<JSValue> argv,
) {
  final rt = type == JSChannelType.freeObject
      ? ctx.cast<JSRuntime>()
      : jsGetRuntime(ctx);
  if (runtimeOpaques[rt] == null) {
    return Pointer.fromAddress(0);
  }
  return runtimeOpaques[rt]!._channel(ctx, type, argv);
}

Pointer<JSRuntime> jsNewRuntime(
  JSChannel callback,
  int timeout,
  ReceivePort port,
  int slotId,
) {
  final rt = _jsNewRuntime(
    Pointer.fromFunction<_JSChannelNative>(channelDispacher),
    timeout,
    slotId,
  );
  runtimeOpaques[rt] = JSRuntimeOpaque(callback, port);
  return rt;
}

/// DLLEXPORT void jsSetMaxStackSize(JSRuntime *rt, size_t stack_size)
@Native<Void Function(Pointer<JSRuntime>, IntPtr)>(
  assetId: _qjsAssetId,
  symbol: 'jsSetMaxStackSize',
)
external void jsSetMaxStackSize(Pointer<JSRuntime> rt, int stackSize);

/// DLLEXPORT void jsSetMemoryLimit(JSRuntime *rt, size_t limit);
@Native<Void Function(Pointer<JSRuntime>, IntPtr)>(
  assetId: _qjsAssetId,
  symbol: 'jsSetMemoryLimit',
)
external void jsSetMemoryLimit(Pointer<JSRuntime> rt, int limit);

/// void jsFreeRuntime(JSRuntime *rt)
@Native<Void Function(Pointer<JSRuntime>)>(
  assetId: _qjsAssetId,
  symbol: 'jsFreeRuntime',
)
external void _jsFreeRuntime(Pointer<JSRuntime> rt);

void jsFreeRuntime(Pointer<JSRuntime> rt) {
  final referenceleak = <String>[];
  final opaque = runtimeOpaques[rt];
  if (opaque != null) {
    for (final token in opaque._functionTokens.toList(growable: false)) {
      token.releaseForRuntime((owner) {
        if (owner is JSFunctionOwner) owner.markReleased();
      });
    }
    opaque._functionTokens.clear();
    while (true) {
      final ref = opaque._ref.firstWhereOrNull((ref) => ref is JSRefLeakable);
      if (ref == null) break;
      ref.destroy();
      runtimeOpaques[rt]?._ref.remove(ref);
    }
    while (opaque._ref.isNotEmpty) {
      final ref = opaque._ref.first;
      final objStrs = ref.toString().split('\n');
      final objStr = objStrs.isNotEmpty ? "${objStrs[0]} ..." : objStrs[0];
      referenceleak.add(
        "  ${identityHashCode(ref)}\t${ref._refCount + 1}\t${ref.runtimeType.toString()}\t$objStr",
      );
      ref.destroy();
    }
  }
  runtimeOpaques.remove(rt);
  _jsFreeRuntime(rt);
  if (referenceleak.isNotEmpty) {
    throw ('reference leak:\n    ADDR\tREF\tTYPE\tPROP\n${referenceleak.join('\n')}');
  }
}

/// JSValue *jsNewCFunction(JSContext *ctx, JSValue *funcData)
@Native<Pointer<JSValue> Function(Pointer<JSContext>, Pointer<JSValue>)>(
  assetId: _qjsAssetId,
  symbol: 'jsNewCFunction',
)
external Pointer<JSValue> jsNewCFunction(
  Pointer<JSContext> ctx,
  Pointer<JSValue> funcData,
);

/// JSValue *jsGetGlobalObject(JSContext *ctx)
@Native<Pointer<JSValue> Function(Pointer<JSContext>)>(
  assetId: _qjsAssetId,
  symbol: 'jsGetGlobalObject',
)
external Pointer<JSValue> jsGetGlobalObject(Pointer<JSContext> ctx);

/// JSContext *jsNewContext(JSRuntime *rt)
@Native<Pointer<JSContext> Function(Pointer<JSRuntime>)>(
  assetId: _qjsAssetId,
  symbol: 'jsNewContext',
)
external Pointer<JSContext> _jsNewContext(Pointer<JSRuntime> rt);

Pointer<JSContext> jsNewContext(Pointer<JSRuntime> rt) {
  final ctx = _jsNewContext(rt);
  if (ctx.address == 0) throw Exception('Context create failed!');
  final runtimeOpaque = runtimeOpaques[rt];
  if (runtimeOpaque == null) throw Exception('Runtime has been released!');
  runtimeOpaque._dartObjectClassId = jsNewClass(ctx, 'DartObject');
  return ctx;
}

/// void jsFreeContext(JSContext *ctx)
@Native<Void Function(Pointer<JSContext>)>(
  assetId: _qjsAssetId,
  symbol: 'jsFreeContext',
)
external void jsFreeContext(Pointer<JSContext> ctx);

/// JSRuntime *jsGetRuntime(JSContext *ctx)
@Native<Pointer<JSRuntime> Function(Pointer<JSContext>)>(
  assetId: _qjsAssetId,
  symbol: 'jsGetRuntime',
)
external Pointer<JSRuntime> jsGetRuntime(Pointer<JSContext> ctx);

/// JSValue *jsEval(JSContext *ctx, const char *input, size_t input_len, const char *filename, int eval_flags)
@Native<
  Pointer<JSValue> Function(
    Pointer<JSContext>,
    Pointer<Utf8>,
    IntPtr,
    Pointer<Utf8>,
    Int32,
  )
>(assetId: _qjsAssetId, symbol: 'jsEval')
external Pointer<JSValue> _jsEval(
  Pointer<JSContext> ctx,
  Pointer<Utf8> input,
  int inputLen,
  Pointer<Utf8> filename,
  int evalFlags,
);

Pointer<JSValue> jsEval(
  Pointer<JSContext> ctx,
  String input,
  String filename,
  int evalFlags,
) {
  final utf8input = input.toNativeUtf8();
  final utf8filename = filename.toNativeUtf8();
  final val = _jsEval(
    ctx,
    utf8input,
    utf8input.length,
    utf8filename,
    evalFlags,
  );
  malloc.free(utf8input);
  malloc.free(utf8filename);
  runtimeOpaques[jsGetRuntime(ctx)]?._port.sendPort.send(#eval);
  return val;
}

/// DLLEXPORT int32_t jsValueGetTag(JSValue *val)
@Native<Int32 Function(Pointer<JSValue>)>(
  assetId: _qjsAssetId,
  symbol: 'jsValueGetTag',
)
external int jsValueGetTag(Pointer<JSValue> val);

/// void *jsValueGetPtr(JSValue *val)
@Native<IntPtr Function(Pointer<JSValue>)>(
  assetId: _qjsAssetId,
  symbol: 'jsValueGetPtr',
)
external int jsValueGetPtr(Pointer<JSValue> val);

/// DLLEXPORT bool jsTagIsFloat64(int32_t tag)
@Native<Int32 Function(Int32)>(assetId: _qjsAssetId, symbol: 'jsTagIsFloat64')
external int jsTagIsFloat64(int val);

/// JSValue *jsNewBool(JSContext *ctx, int val)
@Native<Pointer<JSValue> Function(Pointer<JSContext>, Int32)>(
  assetId: _qjsAssetId,
  symbol: 'jsNewBool',
)
external Pointer<JSValue> jsNewBool(Pointer<JSContext> ctx, int val);

/// JSValue *jsNewInt64(JSContext *ctx, int64_t val)
@Native<Pointer<JSValue> Function(Pointer<JSContext>, Int64)>(
  assetId: _qjsAssetId,
  symbol: 'jsNewInt64',
)
external Pointer<JSValue> jsNewInt64(Pointer<JSContext> ctx, int val);

/// JSValue *jsNewFloat64(JSContext *ctx, double val)
@Native<Pointer<JSValue> Function(Pointer<JSContext>, Double)>(
  assetId: _qjsAssetId,
  symbol: 'jsNewFloat64',
)
external Pointer<JSValue> jsNewFloat64(Pointer<JSContext> ctx, double val);

/// JSValue *jsNewString(JSContext *ctx, const char *str)
@Native<Pointer<JSValue> Function(Pointer<JSContext>, Pointer<Utf8>)>(
  assetId: _qjsAssetId,
  symbol: 'jsNewString',
)
external Pointer<JSValue> _jsNewString(
  Pointer<JSContext> ctx,
  Pointer<Utf8> str,
);

Pointer<JSValue> jsNewString(Pointer<JSContext> ctx, String str) {
  final utf8str = str.toNativeUtf8();
  final jsStr = _jsNewString(ctx, utf8str);
  malloc.free(utf8str);
  return jsStr;
}

/// JSValue *jsNewArrayBufferCopy(JSContext *ctx, const uint8_t *buf, size_t len)
@Native<Pointer<JSValue> Function(Pointer<JSContext>, Pointer<Uint8>, IntPtr)>(
  assetId: _qjsAssetId,
  symbol: 'jsNewArrayBufferCopy',
)
external Pointer<JSValue> jsNewArrayBufferCopy(
  Pointer<JSContext> ctx,
  Pointer<Uint8> buf,
  int len,
);

/// JSValue *jsNewArray(JSContext *ctx)
@Native<Pointer<JSValue> Function(Pointer<JSContext>)>(
  assetId: _qjsAssetId,
  symbol: 'jsNewArray',
)
external Pointer<JSValue> jsNewArray(Pointer<JSContext> ctx);

/// JSValue *jsNewObject(JSContext *ctx)
@Native<Pointer<JSValue> Function(Pointer<JSContext>)>(
  assetId: _qjsAssetId,
  symbol: 'jsNewObject',
)
external Pointer<JSValue> jsNewObject(Pointer<JSContext> ctx);

/// void jsFreeValue(JSContext *ctx, JSValue *val, int32_t free)
@Native<Void Function(Pointer<JSContext>, Pointer<JSValue>, Int32)>(
  assetId: _qjsAssetId,
  symbol: 'jsFreeValue',
)
external void _jsFreeValue(
  Pointer<JSContext> ctx,
  Pointer<JSValue> val,
  int free,
);

void jsFreeValue(
  Pointer<JSContext> ctx,
  Pointer<JSValue> val, {
  bool free = true,
}) {
  _jsFreeValue(ctx, val, free ? 1 : 0);
}

/// void jsFreeValue(JSRuntime *rt, JSValue *val, int32_t free)
@Native<Void Function(Pointer<JSRuntime>, Pointer<JSValue>, Int32)>(
  assetId: _qjsAssetId,
  symbol: 'jsFreeValueRT',
)
external void _jsFreeValueRT(
  Pointer<JSRuntime> rt,
  Pointer<JSValue> val,
  int free,
);

void jsFreeValueRT(
  Pointer<JSRuntime> rt,
  Pointer<JSValue> val, {
  bool free = true,
}) {
  _jsFreeValueRT(rt, val, free ? 1 : 0);
}

/// JSValue *jsDupValue(JSContext *ctx, JSValueConst *v)
@Native<Pointer<JSValue> Function(Pointer<JSContext>, Pointer<JSValue>)>(
  assetId: _qjsAssetId,
  symbol: 'jsDupValue',
)
external Pointer<JSValue> jsDupValue(
  Pointer<JSContext> ctx,
  Pointer<JSValue> val,
);

/// JSValue *jsDupValueRT(JSRuntime *rt, JSValue *v)
@Native<Pointer<JSValue> Function(Pointer<JSRuntime>, Pointer<JSValue>)>(
  assetId: _qjsAssetId,
  symbol: 'jsDupValueRT',
)
external Pointer<JSValue> jsDupValueRT(
  Pointer<JSRuntime> rt,
  Pointer<JSValue> val,
);

/// int32_t jsToBool(JSContext *ctx, JSValueConst *val)
@Native<Int32 Function(Pointer<JSContext>, Pointer<JSValue>)>(
  assetId: _qjsAssetId,
  symbol: 'jsToBool',
)
external int jsToBool(Pointer<JSContext> ctx, Pointer<JSValue> val);

/// int64_t jsToFloat64(JSContext *ctx, JSValueConst *val)
@Native<Int64 Function(Pointer<JSContext>, Pointer<JSValue>)>(
  assetId: _qjsAssetId,
  symbol: 'jsToInt64',
)
external int jsToInt64(Pointer<JSContext> ctx, Pointer<JSValue> val);

/// double jsToFloat64(JSContext *ctx, JSValueConst *val)
@Native<Double Function(Pointer<JSContext>, Pointer<JSValue>)>(
  assetId: _qjsAssetId,
  symbol: 'jsToFloat64',
)
external double jsToFloat64(Pointer<JSContext> ctx, Pointer<JSValue> val);

/// const char *jsToCString(JSContext *ctx, JSValue *val)
@Native<Pointer<Utf8> Function(Pointer<JSContext>, Pointer<JSValue>)>(
  assetId: _qjsAssetId,
  symbol: 'jsToCString',
)
external Pointer<Utf8> _jsToCString(
  Pointer<JSContext> ctx,
  Pointer<JSValue> val,
);

/// void jsFreeCString(JSContext *ctx, const char *ptr)
@Native<Void Function(Pointer<JSContext>, Pointer<Utf8>)>(
  assetId: _qjsAssetId,
  symbol: 'jsFreeCString',
)
external void jsFreeCString(Pointer<JSContext> ctx, Pointer<Utf8> val);

String jsToCString(Pointer<JSContext> ctx, Pointer<JSValue> val) {
  final ptr = _jsToCString(ctx, val);
  if (ptr.address == 0) throw Exception('JSValue cannot convert to string');
  final str = ptr.toDartString();
  jsFreeCString(ctx, ptr);
  return str;
}

/// DLLEXPORT uint32_t jsNewClass(JSContext *ctx, const char *name)
@Native<Uint32 Function(Pointer<JSContext>, Pointer<Utf8>)>(
  assetId: _qjsAssetId,
  symbol: 'jsNewClass',
)
external int _jsNewClass(Pointer<JSContext> ctx, Pointer<Utf8> name);

int jsNewClass(Pointer<JSContext> ctx, String name) {
  final utf8name = name.toNativeUtf8();
  final val = _jsNewClass(ctx, utf8name);
  malloc.free(utf8name);
  return val;
}

/// DLLEXPORT JSValue *jsNewObjectClass(JSContext *ctx, uint32_t QJSClassId, void *opaque)
@Native<Pointer<JSValue> Function(Pointer<JSContext>, Uint32, IntPtr)>(
  assetId: _qjsAssetId,
  symbol: 'jsNewObjectClass',
)
external Pointer<JSValue> jsNewObjectClass(
  Pointer<JSContext> ctx,
  int classId,
  int opaque,
);

/// DLLEXPORT void *jsGetObjectOpaque(JSValue *obj, uint32_t classid)
@Native<IntPtr Function(Pointer<JSValue>, Uint32)>(
  assetId: _qjsAssetId,
  symbol: 'jsGetObjectOpaque',
)
external int jsGetObjectOpaque(Pointer<JSValue> obj, int classid);

/// uint8_t *jsGetArrayBuffer(JSContext *ctx, size_t *psize, JSValueConst *obj)
@Native<
  Pointer<Uint8> Function(Pointer<JSContext>, Pointer<IntPtr>, Pointer<JSValue>)
>(assetId: _qjsAssetId, symbol: 'jsGetArrayBuffer')
external Pointer<Uint8> jsGetArrayBuffer(
  Pointer<JSContext> ctx,
  Pointer<IntPtr> psize,
  Pointer<JSValue> val,
);

/// int32_t jsIsFunction(JSContext *ctx, JSValueConst *val)
@Native<Int32 Function(Pointer<JSContext>, Pointer<JSValue>)>(
  assetId: _qjsAssetId,
  symbol: 'jsIsFunction',
)
external int jsIsFunction(Pointer<JSContext> ctx, Pointer<JSValue> val);

/// int32_t jsIsPromise(JSContext *ctx, JSValueConst *val)
@Native<Int32 Function(Pointer<JSContext>, Pointer<JSValue>)>(
  assetId: _qjsAssetId,
  symbol: 'jsIsPromise',
)
external int jsIsPromise(Pointer<JSContext> ctx, Pointer<JSValue> val);

/// int32_t jsIsArray(JSContext *ctx, JSValueConst *val)
@Native<Int32 Function(Pointer<JSContext>, Pointer<JSValue>)>(
  assetId: _qjsAssetId,
  symbol: 'jsIsArray',
)
external int jsIsArray(Pointer<JSContext> ctx, Pointer<JSValue> val);

/// int32_t jsIsMap(JSContext *ctx, JSValueConst *val)
@Native<Int32 Function(Pointer<JSContext>, Pointer<JSValue>)>(
  assetId: _qjsAssetId,
  symbol: 'jsIsMap',
)
external int jsIsMap(Pointer<JSContext> ctx, Pointer<JSValue> val);

/// DLLEXPORT int32_t jsIsError(JSContext *ctx, JSValueConst *val);
@Native<Int32 Function(Pointer<JSContext>, Pointer<JSValue>)>(
  assetId: _qjsAssetId,
  symbol: 'jsIsError',
)
external int jsIsError(Pointer<JSContext> ctx, Pointer<JSValue> val);

/// DLLEXPORT JSValue *jsNewError(JSContext *ctx);
@Native<Pointer<JSValue> Function(Pointer<JSContext>)>(
  assetId: _qjsAssetId,
  symbol: 'jsNewError',
)
external Pointer<JSValue> jsNewError(Pointer<JSContext> ctx);

/// JSValue *jsGetProperty(JSContext *ctx, JSValueConst *this_obj,
///                           JSAtom prop)
@Native<
  Pointer<JSValue> Function(Pointer<JSContext>, Pointer<JSValue>, Uint32)
>(assetId: _qjsAssetId, symbol: 'jsGetProperty')
external Pointer<JSValue> jsGetProperty(
  Pointer<JSContext> ctx,
  Pointer<JSValue> thisObj,
  int prop,
);

/// int jsDefinePropertyValue(JSContext *ctx, JSValueConst *this_obj,
///                           JSAtom prop, JSValue *val, int flags)
@Native<
  Int32 Function(
    Pointer<JSContext>,
    Pointer<JSValue>,
    Uint32,
    Pointer<JSValue>,
    Int32,
  )
>(assetId: _qjsAssetId, symbol: 'jsDefinePropertyValue')
external int jsDefinePropertyValue(
  Pointer<JSContext> ctx,
  Pointer<JSValue> thisObj,
  int prop,
  Pointer<JSValue> val,
  int flag,
);

/// void jsFreeAtom(JSContext *ctx, JSAtom v)
@Native<Void Function(Pointer<JSContext>, Uint32)>(
  assetId: _qjsAssetId,
  symbol: 'jsFreeAtom',
)
external void jsFreeAtom(Pointer<JSContext> ctx, int v);

/// JSAtom jsValueToAtom(JSContext *ctx, JSValueConst *val)
@Native<Uint32 Function(Pointer<JSContext>, Pointer<JSValue>)>(
  assetId: _qjsAssetId,
  symbol: 'jsValueToAtom',
)
external int jsValueToAtom(Pointer<JSContext> ctx, Pointer<JSValue> val);

/// JSValue *jsAtomToValue(JSContext *ctx, JSAtom val)
@Native<Pointer<JSValue> Function(Pointer<JSContext>, Uint32)>(
  assetId: _qjsAssetId,
  symbol: 'jsAtomToValue',
)
external Pointer<JSValue> jsAtomToValue(Pointer<JSContext> ctx, int val);

/// int jsGetOwnPropertyNames(JSContext *ctx, JSPropertyEnum **ptab,
///                           uint32_t *plen, JSValueConst *obj, int flags)
@Native<
  Int32 Function(
    Pointer<JSContext>,
    Pointer<Pointer<JSPropertyEnum>>,
    Pointer<Uint32>,
    Pointer<JSValue>,
    Int32,
  )
>(assetId: _qjsAssetId, symbol: 'jsGetOwnPropertyNames')
external int jsGetOwnPropertyNames(
  Pointer<JSContext> ctx,
  Pointer<Pointer<JSPropertyEnum>> ptab,
  Pointer<Uint32> plen,
  Pointer<JSValue> obj,
  int flags,
);

/// JSAtom jsPropertyEnumGetAtom(JSPropertyEnum *ptab, int i)
@Native<Uint32 Function(Pointer<JSPropertyEnum>, Int32)>(
  assetId: _qjsAssetId,
  symbol: 'jsPropertyEnumGetAtom',
)
external int jsPropertyEnumGetAtom(Pointer<JSPropertyEnum> ptab, int i);

/// uint32_t sizeOfJSValue()
@Native<Uint32 Function()>(assetId: _qjsAssetId, symbol: 'sizeOfJSValue')
external int _sizeOfJSValue();

final sizeOfJSValue = _sizeOfJSValue();

/// void setJSValueList(JSValue *list, int i, JSValue *val)
@Native<Void Function(Pointer<JSValue>, Uint32, Pointer<JSValue>)>(
  assetId: _qjsAssetId,
  symbol: 'setJSValueList',
)
external void setJSValueList(
  Pointer<JSValue> list,
  int i,
  Pointer<JSValue> val,
);

/// JSValue *jsCall(JSContext *ctx, JSValueConst *func_obj, JSValueConst *this_obj,
///                 int argc, JSValueConst *argv)
@Native<
  Pointer<JSValue> Function(
    Pointer<JSContext>,
    Pointer<JSValue>,
    Pointer<JSValue>,
    Int32,
    Pointer<JSValue>,
  )
>(assetId: _qjsAssetId, symbol: 'jsCall')
external Pointer<JSValue> _jsCall(
  Pointer<JSContext> ctx,
  Pointer<JSValue> funcObj,
  Pointer<JSValue> thisObj,
  int argc,
  Pointer<JSValue> argv,
);

Pointer<JSValue> jsCall(
  Pointer<JSContext> ctx,
  Pointer<JSValue> funcObj,
  Pointer<JSValue> thisObj,
  List<Pointer<JSValue>> argv,
) {
  final jsArgs = calloc<Uint8>(
    argv.isNotEmpty ? sizeOfJSValue * argv.length : 1,
  ).cast<JSValue>();
  for (int i = 0; i < argv.length; ++i) {
    Pointer<JSValue> jsArg = argv[i];
    setJSValueList(jsArgs, i, jsArg);
  }
  final func1 = jsDupValue(ctx, funcObj);
  final thisObj0 = thisObj;
  final jsRet = _jsCall(ctx, funcObj, thisObj0, argv.length, jsArgs);
  jsFreeValue(ctx, func1);
  malloc.free(jsArgs);
  runtimeOpaques[jsGetRuntime(ctx)]?._port.sendPort.send(#call);
  return jsRet;
}

/// int jsIsException(JSValueConst *val)
@Native<Int32 Function(Pointer<JSValue>)>(
  assetId: _qjsAssetId,
  symbol: 'jsIsException',
)
external int jsIsException(Pointer<JSValue> val);

/// JSValue *jsGetException(JSContext *ctx)
@Native<Pointer<JSValue> Function(Pointer<JSContext>)>(
  assetId: _qjsAssetId,
  symbol: 'jsGetException',
)
external Pointer<JSValue> jsGetException(Pointer<JSContext> ctx);

/// int jsExecutePendingJob(JSRuntime *rt)
@Native<Int32 Function(Pointer<JSRuntime>)>(
  assetId: _qjsAssetId,
  symbol: 'jsExecutePendingJob',
)
external int jsExecutePendingJob(Pointer<JSRuntime> ctx);

/// JSValue *jsNewPromiseCapability(JSContext *ctx, JSValue *resolving_funcs)
@Native<Pointer<JSValue> Function(Pointer<JSContext>, Pointer<JSValue>)>(
  assetId: _qjsAssetId,
  symbol: 'jsNewPromiseCapability',
)
external Pointer<JSValue> jsNewPromiseCapability(
  Pointer<JSContext> ctx,
  Pointer<JSValue> resolvingFuncs,
);

/// void jsFree(JSContext *ctx, void *ptab)
@Native<Void Function(Pointer<JSContext>, Pointer<JSPropertyEnum>)>(
  assetId: _qjsAssetId,
  symbol: 'jsFree',
)
external void jsFree(Pointer<JSContext> ctx, Pointer<JSPropertyEnum> ptab);

@Native<Void Function(Pointer<JSRuntime>, Int64)>(
  assetId: _qjsAssetId,
  symbol: 'jsSetExecutionBudget',
)
external void jsSetExecutionBudget(Pointer<JSRuntime> rt, int milliseconds);
@Native<Int32 Function(Pointer<JSRuntime>)>(
  assetId: _qjsAssetId,
  symbol: 'jsWasInterrupted',
)
external int jsWasInterrupted(Pointer<JSRuntime> rt);

@Native<Void Function(Pointer<JSRuntime>, Int64)>(
  assetId: _qjsAssetId,
  symbol: 'jsBeginCallBudget',
)
external void jsBeginCallBudget(Pointer<JSRuntime> rt, int milliseconds);

@Native<Void Function(Pointer<JSRuntime>)>(
  assetId: _qjsAssetId,
  symbol: 'jsBeginConversion',
)
external void jsBeginConversion(Pointer<JSRuntime> runtime);
@Native<Void Function(Pointer<JSRuntime>)>(
  assetId: _qjsAssetId,
  symbol: 'jsEndConversion',
)
external void jsEndConversion(Pointer<JSRuntime> runtime);

@Native<Int64 Function()>(assetId: _qjsAssetId, symbol: 'jsLiveValueCells')
external int jsLiveValueCells();

@Native<Int32 Function(Pointer<JSRuntime>)>(
  assetId: _qjsAssetId,
  symbol: 'jsHasPendingJob',
)
external int jsHasPendingJob(Pointer<JSRuntime> runtime);
@Native<Int64 Function(Pointer<JSRuntime>)>(
  assetId: _qjsAssetId,
  symbol: 'jsExecutionMicroseconds',
)
external int jsExecutionMicroseconds(Pointer<JSRuntime> runtime);

@Native<Int32 Function()>(
  assetId: _qjsAssetId,
  symbol: 'jsAbandonedHostExecution',
)
external int jsAbandonedHostExecution();

@Native<Pointer<Void> Function(Pointer<Int64>)>(
  assetId: _qjsAssetId,
  symbol: 'jsCreateHostWorker',
)
external Pointer<Void> jsCreateHostWorker(Pointer<Int64> outId);

@Native<Void Function(Int64)>(
  assetId: _qjsAssetId,
  symbol: 'jsMarkHostWorkerExited',
)
external void jsMarkHostWorkerExited(int workerId);

@Native<Void Function(Pointer<Void>)>(
  assetId: _qjsAssetId,
  symbol: 'jsDisposeHostWorker',
)
external void jsDisposeHostWorker(Pointer<Void> token);

@Native<Pointer<NativeFinalizerFunction> Function()>(
  assetId: _qjsAssetId,
  symbol: 'jsDisposeHostWorkerFinalizerPtr',
)
external Pointer<NativeFinalizerFunction> jsDisposeHostWorkerFinalizerPtr();

@Native<Pointer<Void> Function(Pointer<Int64>)>(
  assetId: _qjsAssetId,
  symbol: 'jsAcquireHostSlot',
)
external Pointer<Void> jsAcquireHostSlot(Pointer<Int64> outId);

@Native<Pointer<Void> Function(Int32, Pointer<Int64>)>(
  assetId: _qjsAssetId,
  symbol: 'jsAcquireHostSlotWithPriority',
)
external Pointer<Void> jsAcquireHostSlotWithPriority(int priority, Pointer<Int64> outId);

@Native<Pointer<Void> Function(Int32)>(
  assetId: _qjsAssetId,
  symbol: 'jsBeginPriorityWait',
)
external Pointer<Void> jsBeginPriorityWait(int priority);

@Native<Void Function(Int32)>(
  assetId: _qjsAssetId,
  symbol: 'jsEndPriorityWait',
)
external void jsEndPriorityWait(int priority);

@Native<Pointer<NativeFinalizerFunction> Function()>(
  assetId: _qjsAssetId,
  symbol: 'jsEndPriorityWaitFinalizerPtr',
)
external Pointer<NativeFinalizerFunction> jsEndPriorityWaitFinalizerPtr();

@Native<Void Function(Int64)>(
  assetId: _qjsAssetId,
  symbol: 'jsInterruptHostSlot',
)
external void jsInterruptHostSlot(int slotId);

@Native<Void Function(Int64, Int64)>(
  assetId: _qjsAssetId,
  symbol: 'jsArmHostSlotWorker',
)
external void jsArmHostSlotWorker(int slotId, int workerId);

@Native<Void Function(Int64)>(
  assetId: _qjsAssetId,
  symbol: 'jsFinishHostSlotJob',
)
external void jsFinishHostSlotJob(int slotId);

@Native<Void Function(Int64)>(
  assetId: _qjsAssetId,
  symbol: 'jsAbandonHostSlot',
)
external void jsAbandonHostSlot(int slotId);

@Native<Void Function(Pointer<Void>)>(
  assetId: _qjsAssetId,
  symbol: 'jsReleaseHostSlot',
)
external void jsReleaseHostSlot(Pointer<Void> token);

@Native<Pointer<NativeFinalizerFunction> Function()>(
  assetId: _qjsAssetId,
  symbol: 'jsReleaseHostSlotFinalizerPtr',
)
external Pointer<NativeFinalizerFunction> jsReleaseHostSlotFinalizerPtr();

@Native<Void Function()>(
  assetId: _qjsAssetId,
  symbol: 'jsInterruptHostExecution',
)
external void jsInterruptHostExecution();
