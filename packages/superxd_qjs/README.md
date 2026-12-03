# superxd_qjs

SuperXD 自维护的纯 Dart QuickJS-NG 桥，应用通过 path 依赖使用，不发布到 pub.dev。业务层通过受限宿主运行脚本；本包不是完整沙箱。

来源：[`dart_qjs` 1.0.6](https://pub.dev/packages/dart_qjs/versions/1.0.6)，上游仓库 [ynyxx/dart_qjs](https://github.com/ynyxx/dart_qjs)。导入基线为 P0.5 修补仓库提交 `91b274c`；原样发布归档的首提交为 `5288bf3`。引擎固定 QuickJS-NG **v0.18.0**，提交 `d7215b0ad3fc2c562e8317fd9bca058fd4863804`，见 `QUICKJS_UPSTREAM.json`。`src/quickjs` 是上游原样源码树，包含文档和测试；`QUICKJS_SHA256SUMS` 逐文件记录 SHA-256。

## 修补及导入调整

P0.5 已包含：

- hooks / code_assets 升至 2.x，配套 native_toolchain_cmake，兼容应用的 forge2d 依赖。
- QuickJS-NG 从 0.15 升到 0.18；源码放进包，构建不再 git clone，不修改共享 pub cache，源码目录登记为构建依赖。
- 原生执行时间改成 `std::chrono::steady_clock` 微秒累计；单段预算和一次方法累计预算分开，中断状态不会被每个 job 重置。
- `beginCallBudget` 由宿主在一次操作开头调用，有待决的返回 Promise 时不允许重置；修正字符串转换遗漏结束预算的问题。
- pending job 出错时拒绝 Dart Future；关闭时拒绝待决操作且不继续执行 JS，迟到的宿主 Future 不访问已关闭运行时。
- 事件驱动队列每批最多 100 个 job 或 25ms，有剩余任务再投递事件，不定时轮询。
- 默认不装 fetch、console、定时器、URL、TextEncoder 等 Web 接口。

本次导入调整：

- Dart 包、入口文件、原生资产及动态库改为 `superxd_qjs`，避免与 pub 包混淆；保留原运行时类名 `FlutterQjs`，它不依赖 Flutter。
- 删除已停用的 Web 扩展源码、私有 HTTP/定时器辅助代码及不可达 console 桥，不带上游 Web 示例工程、过时 Web 测试和 P0.5 探针程序。原试验源码仍在固定来源提交中。
- 清理类型注解、集合写法和命名等分析问题，未关闭 lint；求值标记名改为 `JSEvalFlag.global` / `module`。首次导入时 vendor C 源码和 C 桥逻辑均保持来源版本；后续 P3 修改仅在自维护 C 桥，vendor 仍逐字节原样。

## 最小用法与验证

```dart
import 'package:superxd_qjs/superxd_qjs.dart';

final engine = FlutterQjs();
try {
  final result = engine.evaluate<int>('1 + 1');
  assert(result == 2);
} finally {
  engine.close();
}
```

包目录：`PUB_HOSTED_URL=https://pub.dev dart pub get`、`dart analyze`、`sha256sum -c QUICKJS_SHA256SUMS`。应用根目录：`PUB_HOSTED_URL=https://pub.dev flutter test test/edu_engine_smoke_test.dart`。单次方法累计预算默认 5 秒，事件批预算不等于 JS 总预算；实际应用必须由可信宿主设置参数及 reset，不交给脚本。

## P3 桥接修补

- getter/Proxy 转换整个范围计入预算，异常不转为 null 成功结果，异常路径释放枚举和返回单元。
- 宿主返回与属性赋值转移所有权时释放临时 C 单元；用进程级原子计数验证重复调用归零，转换缓存独立保留引用。
- 原生 job 与未返回给 Dart 的宿主 Future 都阻止预算重置，关闭时不执行残余任务。
- 原生原子状态保护跨 Flutter 引擎的单活动脚本和最多一个弃置 worker；预算超限后仅实际退出才能释放弃置名额。
- 普通宿主函数按需处理 this，保留声明 thisVal 的兼容接口；构建钩子逐源码文件登记内容依赖。

## 运行边界

getter/Proxy 的转换预算窗口及异常清理已补齐，见 edu_engine_budget_test.dart；构建钩子改为登记具体源码文件，避免只改 C 文件仍用旧库。C 桥宿主回调与属性写入消费的临时 JSValue 单元已补释放，转换缓存改为独立持有引用，见 edu_engine_memory_test.dart；预算重置现在同时核对原生 job 与未返回给 Dart 的宿主 Future；close 销毁排队任务并忽略迟到回复，见 edu_engine_lifecycle_test.dart。应用宿主仍须每方法销毁运行时并取消在途 I/O。不能把这些回归外推为完整引擎安全审计。后续每项修复都要有回归测试和内存证据。

BigInt 仍可绕过引擎中断，必须由监督 isolate 按墙钟放弃 worker，且同时最多一个未退出的弃置 worker。isolate 不能即时终止卡住的 C 运算，也不提供操作系统级隔离。原 `IsolateQjs` 不实现这个监督策略。iOS 接入需 CI 构建核实；本机 Linux 构建结果不能代替 iOS 结果。

## 升级步骤

1. 选择上游正式 tag，记录 tag、完整提交号和来源；阅读公开 issue 与发版说明。上游当前 SECURITY.md 不接受私下报告、不发 CVE，不能只靠漏洞公告订阅。
2. 原样替换 `src/quickjs`，不要覆盖 `src/ffi.cpp` / `ffi.h`；更新 `QUICKJS_UPSTREAM.json`。
3. 在包根目录重生成哈希清单：`LC_ALL=C find src/quickjs -type f -print0 | LC_ALL=C sort -z | xargs -0 sha256sum > QUICKJS_SHA256SUMS`，然后 `sha256sum -c QUICKJS_SHA256SUMS`。核对上游 LICENSE、Unicode 及各文件版权声明，更新应用第三方声明。
4. 核对 C ABI（包括 JSInterruptHandler）与 native assets 接口；保持源码目录参与构建依赖，不复用旧 .so 当新版本。
5. 跑包分析、最小冒烟、预算/中断/迟到回调回归及 P0 全套探针；P3 后续回归随实现增加。检查三种 Android ABI、后台无界面引擎、完整应用包体，并跑 iOS CI。

## 许可

`LICENSE` 是原样 dart_qjs MIT，保留 flutter_qjs 来源声明；`src/quickjs/LICENSE` 是引擎 MIT；`src/quickjs/libunicode-table.h` 文件头含完整 **UNICODE LICENSE V3**。各 vendor 文件自带的其他版权声明一并保留。应用的 `assets/third_party_notices.txt` 收录这三份正文，关于页可以直接查看；Flutter 自动收集包根 LICENSE 不足以代替传递依赖的许可。
