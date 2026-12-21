# superxd_qjs 自维护引擎

- 纯 Dart 与 FFI 包，不依赖 Flutter 和 SuperXD 业务层；包内保留上游的 part 组织方式。
- lib/superxd_qjs.dart：公开入口，导出运行时、JS 包装值及求值标记。
- lib/src/engine.dart：运行时创建、求值、事件队列、预算及关闭，HostPriorityWait 和 HostExecutionLease 管理优先等待与定向中断，不安装 Web 扩展。
- lib/src/ffi.dart：原生桥声明及运行时引用；lib/src/wrapper.dart：Dart 与 JS 值和 Promise 转换，Promise 能力使用清零内存并先核异常，getter/Proxy 的转换范围计入同一预算，异常时释放返回值、JSError 与属性枚举。
- lib/src/object.dart：JS 函数与错误包装；lib/src/isolate.dart：上游的 isolate 接口，不等于应用的监督与预算实现。
- hook/build.dart 与 src/CMakeLists.txt：从包内源码构建动态原生资产，不联网获取引擎；src/ffi.cpp 与 src/ffi.h 是自维护的 C 桥。
- src/quickjs：固定上游 vendor，逐文件哈希见 QUICKJS_SHA256SUMS、版本见 QUICKJS_UPSTREAM.json；保持源码和许可原样，升级按 README.md 操作。
- LICENSE 保留 dart_qjs 与 flutter_qjs 来源；上游 MIT 和 Unicode 正文也必须随应用分发。

# 测试

- manga_qjs_arbiter_test.dart 验证进程单槽教务优先、等待者计数、抢占和迟到的定向取消。

- 包目录运行 PUB_HOSTED_URL=https://pub.dev dart pub get 与 dart analyze；sha256sum -c QUICKJS_SHA256SUMS 核对 vendor。
- 应用根目录运行 PUB_HOSTED_URL=https://pub.dev flutter test test/edu_engine_smoke_test.dart，另跑两个全局规范测试；CI 分析作业单独分析包并核对哈希，包内改动必须触发 iOS 构建。

- edu_engine_budget_test.dart：getter 与 Proxy 转换超时、getter 异常不降为 null；构建钩子按具体源码文件失效缓存。

- edu_engine_memory_test.dart：重复宿主调用的原生临时单元计数、RSS 记录及共享对象引用；计数是诊断 API，不暴露给脚本。

- edu_engine_lifecycle_test.dart：丢弃 Promise/job 与宿主 Future 时禁止预算重置，close 后不执行晚到任务；executionTime 提供累计原生执行耗时，wasInterrupted 读取原生中断标志。

- 进程共享的脚本执行互斥、跨引擎中断与弃置计数通过不析构宿主注册表及 NativeFinalizer 令牌约束多 Flutter 引擎（持有 isolate 销毁后自动回收名额）；普通宿主函数不转换未使用的 this，带 thisVal 的原接口仍保留。
