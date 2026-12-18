#include "ffi.h"
#include <functional>
#include <future>
#include <chrono>
#include <atomic>
#include <mutex>
#include <unordered_set>
#include <string.h>

#define JS_BOOL bool

// Counts native wrapper allocations outside the QuickJS heap. The counter is
// process-wide and atomic because multiple Dart workers can own runtimes.
static std::atomic<int64_t> value_cells{0};

struct RuntimeOpaque;

static constexpr int32_t kMangaPriority = 0;
static constexpr int32_t kEduPriority = 1;

struct HostRegistry {
  std::mutex mutex;
  uint64_t next_id{1};
  std::unordered_set<uint64_t> live_workers;
  uint64_t current_slot_id{0};
  int32_t priority{kEduPriority};
  uint64_t edu_waiters{0};
  bool slot_interrupted{false};
  bool supervisor_held{false};
  bool abandoned{false};
  bool job_running{false};
  uint64_t slot_worker_id{0};
  // A slot comparison and the interrupt must be atomic with lease turnover.
  RuntimeOpaque *active_runtime{nullptr};
};

// Heap-allocated so process exit (__cxa_finalize) never destroys mutexes while
// Dart VM background isolates or NativeFinalizers are still shutting down.
static HostRegistry &host_registry() {
  static auto *reg = new HostRegistry();
  return *reg;
}

static bool is_slot_occupied_locked(const HostRegistry &r) {
  if (r.current_slot_id == 0) return false;
  const bool worker_active =
      r.job_running &&
      (r.slot_worker_id == 0 || r.live_workers.count(r.slot_worker_id) != 0);
  return r.supervisor_held || worker_active;
}

static void prune_current_slot_locked(HostRegistry &r) {
  if (r.current_slot_id != 0 && !is_slot_occupied_locked(r)) {
    r.current_slot_id = 0;
    r.abandoned = false;
    r.job_running = false;
    r.slot_worker_id = 0;
  }
}
static JSValue *new_value_cell(JSValue value) {
  auto cell = new JSValue(value);
  ++value_cells;
  return cell;
}
static void delete_value_cell(JSValue *cell) {
  --value_cells;
  delete cell;
}

extern "C"
{

  DLLEXPORT int32_t jsHasPendingJob(JSRuntime *runtime) { return JS_IsJobPending(runtime); }
  DLLEXPORT int64_t jsExecutionMicroseconds(JSRuntime *runtime) ;
  DLLEXPORT int32_t jsAbandonedHostExecution() {
    auto &r = host_registry();
    std::lock_guard<std::mutex> lock(r.mutex);
    prune_current_slot_locked(r);
    return r.current_slot_id != 0 && r.abandoned ? 1 : 0;
  }
  DLLEXPORT void *jsCreateHostWorker(int64_t *outId) {
    auto &r = host_registry();
    std::lock_guard<std::mutex> lock(r.mutex);
    const uint64_t id = r.next_id++;
    r.live_workers.insert(id);
    if (outId != nullptr) *outId = static_cast<int64_t>(id);
    return new uint64_t(id);
  }
  DLLEXPORT void jsMarkHostWorkerExited(int64_t workerId) {
    if (workerId <= 0) return;
    auto &r = host_registry();
    std::lock_guard<std::mutex> lock(r.mutex);
    r.live_workers.erase(static_cast<uint64_t>(workerId));
    prune_current_slot_locked(r);
  }
  DLLEXPORT void jsDisposeHostWorker(void *token) {
    if (token == nullptr) return;
    auto *handle = static_cast<uint64_t *>(token);
    const uint64_t id = *handle;
    delete handle;
    auto &r = host_registry();
    std::lock_guard<std::mutex> lock(r.mutex);
    r.live_workers.erase(id);
    prune_current_slot_locked(r);
  }
  DLLEXPORT void *jsDisposeHostWorkerFinalizerPtr() {
    return reinterpret_cast<void *>(&jsDisposeHostWorker);
  }
  DLLEXPORT void *jsAcquireHostSlot(int64_t *outId) {
    return jsAcquireHostSlotWithPriority(kEduPriority, outId);
  }
  DLLEXPORT void *jsAcquireHostSlotWithPriority(int32_t priority, int64_t *outId) {
    if (priority != kMangaPriority && priority != kEduPriority) return nullptr;
    auto &r = host_registry();
    std::lock_guard<std::mutex> lock(r.mutex);
    prune_current_slot_locked(r);
    if (r.current_slot_id != 0) return nullptr;
    if (priority == kMangaPriority && r.edu_waiters != 0) return nullptr;
    const uint64_t id = r.next_id++;
    r.current_slot_id = id;
    r.priority = priority;
    r.slot_interrupted = false;
    r.supervisor_held = true;
    r.abandoned = false;
    r.job_running = false;
    r.slot_worker_id = 0;
    if (outId != nullptr) *outId = static_cast<int64_t>(id);
    return new uint64_t(id);
  }
  DLLEXPORT void jsArmHostSlotWorker(int64_t slotId, int64_t workerId) {
    if (slotId <= 0) return;
    auto &r = host_registry();
    std::lock_guard<std::mutex> lock(r.mutex);
    if (r.current_slot_id != static_cast<uint64_t>(slotId)) return;
    const uint64_t wid = workerId > 0 ? static_cast<uint64_t>(workerId) : 0;
    r.slot_worker_id = wid;
    if (wid != 0 && r.live_workers.count(wid) != 0) {
      r.job_running = true;
    }
  }
  DLLEXPORT void jsFinishHostSlotJob(int64_t slotId) {
    if (slotId <= 0) return;
    auto &r = host_registry();
    std::lock_guard<std::mutex> lock(r.mutex);
    if (r.current_slot_id == static_cast<uint64_t>(slotId)) {
      r.job_running = false;
      prune_current_slot_locked(r);
    }
  }
  DLLEXPORT void jsAbandonHostSlot(int64_t slotId) {
    if (slotId <= 0) return;
    auto &r = host_registry();
    std::lock_guard<std::mutex> lock(r.mutex);
    if (r.current_slot_id == static_cast<uint64_t>(slotId)) {
      prune_current_slot_locked(r);
      if (r.current_slot_id == static_cast<uint64_t>(slotId)) {
        r.abandoned = true;
      }
    }
  }
  DLLEXPORT void jsReleaseHostSlot(void *token) {
    if (token == nullptr) return;
    auto *handle = static_cast<uint64_t *>(token);
    const uint64_t id = *handle;
    delete handle;
    auto &r = host_registry();
    std::lock_guard<std::mutex> lock(r.mutex);
    if (r.current_slot_id == id) {
      r.supervisor_held = false;
      prune_current_slot_locked(r);
    }
  }
  DLLEXPORT void *jsReleaseHostSlotFinalizerPtr() {
    return reinterpret_cast<void *>(&jsReleaseHostSlot);
  }
  DLLEXPORT int64_t jsLiveValueCells() { return value_cells.load(); }

  DLLEXPORT JSValue *jsThrow(JSContext *ctx, JSValue *obj)
  {
    return new_value_cell(JS_Throw(ctx, JS_DupValue(ctx, *obj)));
  }

  DLLEXPORT JSValue *jsEXCEPTION()
  {
    return new_value_cell(JS_EXCEPTION);
  }

  DLLEXPORT JSValue *jsUNDEFINED()
  {
    return new_value_cell(JS_UNDEFINED);
  }

  DLLEXPORT JSValue *jsNULL()
  {
    return new_value_cell(JS_NULL);
  }

  struct RuntimeOpaque {
      JSChannel * channel;
      int64_t timeout;
      int64_t start;
      int depth;
      std::atomic<bool> interrupted;
      int64_t execution_budget;
      int64_t elapsed;
      uint64_t slot_id;
  };

  static void interrupt_slot_locked(HostRegistry &r) {
    // Also cover preemption before the worker starts or between JS calls.
    r.slot_interrupted = true;
    if (r.active_runtime && r.active_runtime->slot_id == r.current_slot_id)
      r.active_runtime->interrupted.store(true);
  }

  DLLEXPORT void jsInterruptHostSlot(int64_t slotId) {
    if (slotId <= 0) return;
    auto &r = host_registry();
    std::lock_guard<std::mutex> lock(r.mutex);
    if (r.current_slot_id == static_cast<uint64_t>(slotId))
      interrupt_slot_locked(r);
  }

  DLLEXPORT void *jsBeginPriorityWait(int32_t priority) {
    if (priority != kEduPriority) return nullptr;
    auto &r = host_registry();
    std::lock_guard<std::mutex> lock(r.mutex);
    ++r.edu_waiters;
    if (r.current_slot_id && r.priority == kMangaPriority)
      interrupt_slot_locked(r);
    // Stable opaque token for NativeFinalizer if the waiting isolate exits.
    return &r.edu_waiters;
  }

  DLLEXPORT void jsEndPriorityWait(int32_t priority) {
    if (priority != kEduPriority) return;
    auto &r = host_registry();
    std::lock_guard<std::mutex> lock(r.mutex);
    if (r.edu_waiters) --r.edu_waiters;
  }

  static void finish_priority_wait(void *) { jsEndPriorityWait(kEduPriority); }
  DLLEXPORT void *jsEndPriorityWaitFinalizerPtr() {
    return reinterpret_cast<void *>(&finish_priority_wait);
  }

  DLLEXPORT void jsInterruptHostExecution() {
    auto &r = host_registry();
    std::lock_guard<std::mutex> lock(r.mutex);
    // Legacy API for standalone engines only. Leases require their own id.
    if (r.active_runtime && !r.active_runtime->slot_id) {
      r.active_runtime->interrupted.store(true);
    }
  }

  DLLEXPORT int64_t jsExecutionMicroseconds(JSRuntime *runtime) {
    return ((RuntimeOpaque *)JS_GetRuntimeOpaque(runtime))->elapsed;
  }

  JSModuleDef *js_module_loader(
      JSContext *ctx,
      const char *module_name, void *opaque)
  {
    const char *str = (char *)((RuntimeOpaque *)opaque)->channel(ctx, JSChannelType_MODULE, (void *)module_name);
    if (str == 0)
      return NULL;
    JSValue func_val = JS_Eval(ctx, str, strlen(str), module_name, JS_EVAL_TYPE_MODULE | JS_EVAL_FLAG_COMPILE_ONLY);
    if (JS_IsException(func_val))
      return NULL;
    /* the module is already referenced, so we must free it */
    JSModuleDef *m = (JSModuleDef *)JS_VALUE_GET_PTR(func_val);
    JS_FreeValue(ctx, func_val);
    return m;
  }

  JSValue js_channel(JSContext *ctx, JSValueConst this_val, int argc, JSValueConst *argv, int magic, JSValue *func_data)
  {
    JSRuntime *rt = JS_GetRuntime(ctx);
    RuntimeOpaque *opaque = (RuntimeOpaque *)JS_GetRuntimeOpaque(rt);
    void *data[4];
    data[0] = &this_val;
    data[1] = &argc;
    data[2] = argv;
    data[3] = func_data;
    JSValue *cell = (JSValue *)opaque->channel(ctx, JSChannelType_METHON, data);
    JSValue result = *cell;
    delete_value_cell(cell); // QuickJS now owns the value, not its wrapper cell.
    return result;
  }

  void js_promise_rejection_tracker(JSContext *ctx, JSValueConst promise,
                                    JSValueConst reason,
                                    JS_BOOL is_handled, void *opaque)
  {
    if (is_handled)
      return;
    ((RuntimeOpaque *)opaque)->channel(ctx, JSChannelType_PROMISE_TRACK, &reason);
  }

  int64_t monotonic_us() {
    return std::chrono::duration_cast<std::chrono::microseconds>(
      std::chrono::steady_clock::now().time_since_epoch()).count();
  }

  int js_interrupt_handler(JSContext *ctx, void *opaque) {
    RuntimeOpaque *op = (RuntimeOpaque *)opaque;
    const int64_t current = op->depth ? monotonic_us() - op->start : 0;
    if (op->interrupted.load() || (op->timeout > 0 && current >= op->timeout * 1000) ||
        (op->execution_budget > 0 && op->elapsed + current >= op->execution_budget * 1000)) {
      op->interrupted.store(true);
      return 1;
    }
    return 0;
  }

  DLLEXPORT void jsSetExecutionBudget(JSRuntime *rt, int64_t milliseconds) {
    ((RuntimeOpaque *)JS_GetRuntimeOpaque(rt))->execution_budget = milliseconds;
  }

  DLLEXPORT void jsBeginCallBudget(JSRuntime *rt, int64_t milliseconds) {
    RuntimeOpaque *opaque = (RuntimeOpaque *)JS_GetRuntimeOpaque(rt);
    if (opaque->depth != 0) return;
    opaque->execution_budget = milliseconds;
    opaque->elapsed = 0;
    opaque->interrupted.store(false);
  }

  DLLEXPORT int32_t jsWasInterrupted(JSRuntime *rt) {
    return ((RuntimeOpaque *)JS_GetRuntimeOpaque(rt))->interrupted.load();
  }

  DLLEXPORT JSRuntime *jsNewRuntime(JSChannel channel, int64_t timeout)
  {
    return jsNewRuntimeForSlot(channel, timeout, 0);
  }

  DLLEXPORT JSRuntime *jsNewRuntimeForSlot(JSChannel channel, int64_t timeout, int64_t slotId)
  {
    JSRuntime *rt = JS_NewRuntime();
    RuntimeOpaque *opaque = new RuntimeOpaque{
        channel, timeout, 0, 0, {false}, 0, 0, static_cast<uint64_t>(slotId)};
    JS_SetRuntimeOpaque(rt, opaque);
    JS_SetHostPromiseRejectionTracker(rt, js_promise_rejection_tracker, opaque);
    JS_SetModuleLoaderFunc(rt, nullptr, js_module_loader, opaque);
    JS_SetInterruptHandler(rt, js_interrupt_handler, opaque);
    return rt;
  }

  DLLEXPORT uint32_t jsNewClass(JSContext *ctx, const char *name)
  {
    JSClassID QJSClassId = 0;
    JSRuntime *rt = JS_GetRuntime(ctx);
    JS_NewClassID(rt, &QJSClassId);
    if (!JS_IsRegisteredClass(rt, QJSClassId))
    {
      JSClassDef def{
          name,
          // destructor
          [](JSRuntime *rt, JSValue obj) noexcept
          {
            JSClassID classid = JS_GetClassID(obj);
            void *opaque = JS_GetOpaque(obj, classid);
            RuntimeOpaque *runtimeOpaque = (RuntimeOpaque *)JS_GetRuntimeOpaque(rt);
            if (runtimeOpaque == nullptr)
              return;
            runtimeOpaque->channel((JSContext *)rt, JSChannelType_FREE_OBJECT, opaque);
          }};
      int e = JS_NewClass(rt, QJSClassId, &def);
      if (e < 0)
      {
        JS_ThrowInternalError(ctx, "Cant register class %s", name);
        return 0;
      }
    }
    return QJSClassId;
  }

  DLLEXPORT void *jsGetObjectOpaque(JSValue *obj, uint32_t classid)
  {
    return JS_GetOpaque(*obj, classid);
  }

  DLLEXPORT JSValue *jsNewObjectClass(JSContext *ctx, uint32_t QJSClassId, void *opaque)
  {
    auto jsobj = new_value_cell(JS_NewObjectClass(ctx, QJSClassId));
    if (JS_IsException(*jsobj))
      return jsobj;
    JS_SetOpaque(*jsobj, opaque);
    return jsobj;
  }

  DLLEXPORT void jsSetMaxStackSize(JSRuntime *rt, size_t stack_size)
  {
    JS_SetMaxStackSize(rt, stack_size);
  }

  DLLEXPORT void jsSetMemoryLimit(JSRuntime *rt, size_t limit)
  {
    JS_SetMemoryLimit(rt, limit);
  }

  DLLEXPORT void jsFreeRuntime(JSRuntime *rt)
  {
    RuntimeOpaque *opauqe = (RuntimeOpaque *)JS_GetRuntimeOpaque(rt);
    {
      auto &r = host_registry();
      std::lock_guard<std::mutex> lock(r.mutex);
      if (r.active_runtime == opauqe) r.active_runtime = nullptr;
    }
    if (opauqe)
      delete opauqe;
    JS_SetRuntimeOpaque(rt, nullptr);
    JS_FreeRuntime(rt);
  }

  DLLEXPORT JSValue *jsNewCFunction(JSContext *ctx, JSValue *funcData)
  {
    return new_value_cell(JS_NewCFunctionData(ctx, js_channel, 0, 0, 1, funcData));
  }

  DLLEXPORT JSValue *jsGetGlobalObject(JSContext *ctx)
  {
    return new_value_cell(JS_GetGlobalObject(ctx));
  }

  DLLEXPORT JSContext *jsNewContext(JSRuntime *rt)
  {
    JS_UpdateStackTop(rt);
    JSContext *ctx = JS_NewContext(rt);
    return ctx;
  }

  DLLEXPORT void jsFreeContext(JSContext *ctx)
  {
    JS_FreeContext(ctx);
  }

  DLLEXPORT JSRuntime *jsGetRuntime(JSContext *ctx)
  {
    return JS_GetRuntime(ctx);
  }

  void js_begin_call(JSRuntime *rt) {
    JS_UpdateStackTop(rt);
    RuntimeOpaque *opaque = (RuntimeOpaque *)JS_GetRuntimeOpaque(rt);
    if (opaque && opaque->depth++ == 0) {
      opaque->start = monotonic_us();
      auto &r = host_registry();
      std::lock_guard<std::mutex> lock(r.mutex);
      if (r.current_slot_id == opaque->slot_id) {
        r.active_runtime = opaque;
        if (opaque->slot_id && r.slot_interrupted) opaque->interrupted.store(true);
      } else if (opaque->slot_id) {
        opaque->interrupted.store(true);
      }
    }
  }

  void js_end_call(JSRuntime *rt) {
    RuntimeOpaque *opaque = (RuntimeOpaque *)JS_GetRuntimeOpaque(rt);
    if (opaque && --opaque->depth == 0) {
      opaque->elapsed += monotonic_us() - opaque->start;
      auto &r = host_registry();
      std::lock_guard<std::mutex> lock(r.mutex);
      if (r.active_runtime == opaque) r.active_runtime = nullptr;
    }
  }

  // Conversion may execute arbitrary getters and Proxy traps. Keep the whole
  // Dart conversion in one native budget scope, including nested bridge calls.
  DLLEXPORT void jsBeginConversion(JSRuntime *rt) { js_begin_call(rt); }
  DLLEXPORT void jsEndConversion(JSRuntime *rt) { js_end_call(rt); }

  DLLEXPORT JSValue *jsEval(JSContext *ctx, const char *input, size_t input_len, const char *filename, int32_t eval_flags)
  {
    JSRuntime *rt = JS_GetRuntime(ctx);
    js_begin_call(rt);
    JSValue *ret = new_value_cell(JS_Eval(ctx, input, input_len, filename, eval_flags));
    js_end_call(rt);
    return ret;
  }

  DLLEXPORT int32_t jsValueGetTag(JSValue *val)
  {
    return JS_VALUE_GET_TAG(*val);
  }

  DLLEXPORT void *jsValueGetPtr(JSValue *val)
  {
    return JS_VALUE_GET_PTR(*val);
  }

  DLLEXPORT int32_t jsTagIsFloat64(int32_t tag)
  {
    return JS_TAG_IS_FLOAT64(tag);
  }

  DLLEXPORT JSValue *jsNewBool(JSContext *ctx, int32_t val)
  {
    return new_value_cell(JS_NewBool(ctx, val));
  }

  DLLEXPORT JSValue *jsNewInt64(JSContext *ctx, int64_t val)
  {
    return new_value_cell(JS_NewInt64(ctx, val));
  }

  DLLEXPORT JSValue *jsNewFloat64(JSContext *ctx, double val)
  {
    return new_value_cell(JS_NewFloat64(ctx, val));
  }

  DLLEXPORT JSValue *jsNewString(JSContext *ctx, const char *str)
  {
    return new_value_cell(JS_NewString(ctx, str));
  }

  DLLEXPORT JSValue *jsNewArrayBufferCopy(JSContext *ctx, const uint8_t *buf, size_t len)
  {
    return new_value_cell(JS_NewArrayBufferCopy(ctx, buf, len));
  }

  DLLEXPORT JSValue *jsNewArray(JSContext *ctx)
  {
    return new_value_cell(JS_NewArray(ctx));
  }

  DLLEXPORT JSValue *jsNewObject(JSContext *ctx)
  {
    return new_value_cell(JS_NewObject(ctx));
  }

  DLLEXPORT void jsFreeValue(JSContext *ctx, JSValue *v, int32_t free)
  {
    JS_FreeValue(ctx, *v);
    if (free)
      delete_value_cell(v);
  }

  DLLEXPORT void jsFreeValueRT(JSRuntime *rt, JSValue *v, int32_t free)
  {
    JS_FreeValueRT(rt, *v);
    if (free)
      delete_value_cell(v);
  }

  DLLEXPORT JSValue *jsDupValue(JSContext *ctx, JSValueConst *v)
  {
    return new_value_cell(JS_DupValue(ctx, *v));
  }

  DLLEXPORT JSValue *jsDupValueRT(JSRuntime *rt, JSValue *v)
  {
    return new_value_cell(JS_DupValueRT(rt, *v));
  }

  DLLEXPORT int32_t jsToBool(JSContext *ctx, JSValueConst *val)
  {
    return JS_ToBool(ctx, *val);
  }

  DLLEXPORT int64_t jsToInt64(JSContext *ctx, JSValueConst *val)
  {
    int64_t p;
    JS_ToInt64(ctx, &p, *val);
    return p;
  }

  DLLEXPORT double jsToFloat64(JSContext *ctx, JSValueConst *val)
  {
    double p;
    JS_ToFloat64(ctx, &p, *val);
    return p;
  }

  DLLEXPORT const char *jsToCString(JSContext *ctx, JSValueConst *val)
  {
    JSRuntime *rt = JS_GetRuntime(ctx);
    js_begin_call(rt);
    const char *ret = JS_ToCString(ctx, *val);
    js_end_call(rt);
    return ret;
  }

  DLLEXPORT void jsFreeCString(JSContext *ctx, const char *ptr)
  {
    return JS_FreeCString(ctx, ptr);
  }

  DLLEXPORT uint8_t *jsGetArrayBuffer(JSContext *ctx, size_t *psize, JSValueConst *obj)
  {
    return JS_GetArrayBuffer(ctx, psize, *obj);
  }

  DLLEXPORT int32_t jsIsFunction(JSContext *ctx, JSValueConst *val)
  {
    return JS_IsFunction(ctx, *val);
  }

  DLLEXPORT int32_t jsIsPromise(JSContext *ctx, JSValueConst *val)
  {
    return JS_IsPromise(*val);
  }

  DLLEXPORT int32_t jsIsArray(JSContext *ctx, JSValueConst *val)
  {
    return JS_IsArray(*val);
  }

  DLLEXPORT int32_t jsIsMap(JSContext *ctx, JSValueConst *val)
  {
    return JS_IsMap(*val);
  }

  DLLEXPORT int32_t jsIsError(JSContext *ctx, JSValueConst *val)
  {
    return JS_IsError(*val);
  }

  DLLEXPORT JSValue *jsNewError(JSContext *ctx)
  {
    return new_value_cell(JS_NewError(ctx));
  }

  DLLEXPORT JSValue *jsGetProperty(JSContext *ctx, JSValueConst *this_obj,
                                   JSAtom prop)
  {
    return new_value_cell(JS_GetProperty(ctx, *this_obj, prop));
  }

  DLLEXPORT int32_t jsDefinePropertyValue(JSContext *ctx, JSValueConst *this_obj,
                                          JSAtom prop, JSValue *val, int32_t flags)
  {
    int result = JS_DefinePropertyValue(ctx, *this_obj, prop, *val, flags);
    delete_value_cell(val); // JS_DefinePropertyValue consumes val even on failure.
    return result;
  }

  DLLEXPORT void jsFreeAtom(JSContext *ctx, JSAtom v)
  {
    JS_FreeAtom(ctx, v);
  }

  DLLEXPORT JSAtom jsValueToAtom(JSContext *ctx, JSValueConst *val)
  {
    return JS_ValueToAtom(ctx, *val);
  }

  DLLEXPORT JSValue *jsAtomToValue(JSContext *ctx, JSAtom val)
  {
    return new_value_cell(JS_AtomToValue(ctx, val));
  }

  DLLEXPORT int32_t jsGetOwnPropertyNames(JSContext *ctx, JSPropertyEnum **ptab,
                                          uint32_t *plen, JSValueConst *obj, int32_t flags)
  {
    return JS_GetOwnPropertyNames(ctx, ptab, plen, *obj, flags);
  }

  DLLEXPORT JSAtom jsPropertyEnumGetAtom(JSPropertyEnum *ptab, int32_t i)
  {
    return ptab[i].atom;
  }

  DLLEXPORT uint32_t sizeOfJSValue()
  {
    return sizeof(JSValue);
  }

  DLLEXPORT void setJSValueList(JSValue *list, uint32_t i, JSValue *val)
  {
    list[i] = *val;
  }

  DLLEXPORT JSValue *jsCall(JSContext *ctx, JSValueConst *func_obj, JSValueConst *this_obj,
                            int32_t argc, JSValueConst *argv)
  {
    JSRuntime *rt = JS_GetRuntime(ctx);
    js_begin_call(rt);
    JSValue *ret = new_value_cell(JS_Call(ctx, *func_obj, *this_obj, argc, argv));
    js_end_call(rt);
    return ret;
  }

  DLLEXPORT int32_t jsIsException(JSValueConst *val)
  {
    return JS_IsException(*val);
  }

  DLLEXPORT JSValue *jsGetException(JSContext *ctx)
  {
    return new_value_cell(JS_GetException(ctx));
  }

  DLLEXPORT int32_t jsExecutePendingJob(JSRuntime *rt)
  {
    js_begin_call(rt);
    JSContext *ctx;
    int ret = JS_ExecutePendingJob(rt, &ctx);
    js_end_call(rt);
    return ret;
  }

  DLLEXPORT JSValue *jsNewPromiseCapability(JSContext *ctx, JSValue *resolving_funcs)
  {
    return new_value_cell(JS_NewPromiseCapability(ctx, resolving_funcs));
  }

  DLLEXPORT void jsFree(JSContext *ctx, void *ptab)
  {
    js_free(ctx, ptab);
  }
}
