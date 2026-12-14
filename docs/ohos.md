# SuperXD 原生鸿蒙开发与验收

鸿蒙版本沿用 Flutter 主工程和独立的 ArkTS 宿主。目前通过开发者签名在真机上验证，尚无公开分发的 HAP。现有 Android 和 iOS 的构建方式不变。

## 从卓易通迁移

原生鸿蒙版与卓易通里的安卓版各有一份应用数据。使用原生版前先保留旧版，确认新版本中的内容齐全后再决定是否删除旧版。

1. 在旧版保存重要文件，记录自定义课表、作息和需要保留的设置。应用内的日历导出可供查阅，不能用来还原全部编辑历史。
2. 在原生版重新选择学校、安装所需插件并登录教务。同步可以取回学校当前提供的课表和成绩，本机修改、历史版本与同步记录不会自动转入。
3. 需要私信时先保管好应用账号和恢复码。用同一个应用账号登录并确认接管，核对好友名单。旧设备上的本机私信记录和面对面身份不会随账号迁移。避免在两个版本间反复接管。
4. 百宝箱的第三方账号需要分别登录。下载任务、收藏、手写草稿、本机游戏记录和显示设置不会自动转入。重新检查课前提醒、桌面卡片和自动同步，避免两边重复提醒。

## 测试渠道与系统限制

测试包沿用原生鸿蒙包名，准备按指定设备方式分发。当前没有面向公众的安装包。客户端仅检查独立的 ohos 渠道。没有该渠道的签名清单时不提示更新，不使用安卓清单。版本以构建产物的 module.json 和系统返回的构建号为准。

课表菜单中的「课前提醒」走系统代理。通知开关、代理提醒使用权限和实况窗权益需分开核对。当前签名未申请课程实况窗权益。普通课前提醒仍需要系统提供代理提醒额度。测试设备已开启通知，首条合成提醒返回 [1700002](https://developer.huawei.com/consumer/cn/doc/HarmonyOS-references/errorcode-reminderagentmanager/)，没有送达。系统总量、单应用额度或代理提醒权限均可能导致该错误。没有使用权限时额度为零，反复切换通知开关无法解决。应用只显示系统实际接受的数量，支持保留设置或关闭提醒。

系统文件选择器会为教务插件、手写文档和自定义字体创建临时副本。只删除本次选中的缓存副本和空目录。导出文件放到系统下载目录，使用「文件管理」查找。

### 写入系统日历

在课表页选好学期，点「更多操作」里的「写入系统日历」。开学日、作息和课程时段通过检查后，才会申请 READ_CALENDAR 和 WRITE_CALENDAR。拒绝授权或写入失败时，可以改选「导出 .ics 文件」。原有的「导出到日历」和「分享日历文件」均不申请日历权限。

应用通过 CalendarKit 只访问本机「SuperXD 课表」账户（superxd_schedule），不读取或修改其他私人日历，不上传服务器。每次上课写一条日程，包含课名、地点、教师、周次、节次和上课时间。默认由系统日历提前 15 分钟提醒，实际送达取决于系统日历的通知设置。与代理提醒同时开启可能收到两次通知。

调课后再点一次「写入系统日历」。应用按学期标识查找并删除上次写入的日程，再分批写入本次课表。其他学期和没有标识的日程会保留。切换教务账号不会清空日历，写入相同学期会替换该学期原有的课程。若中途失败，日程可能不完整，可再次写入。原生 clearTerm 只在已有权限时清理指定学期，未创建账户时不做改动。

### 分发准备

按华为的[测试方式对照](https://developer.huawei.com/consumer/cn/doc/app/agc-help-invite-test-overview-0000002287701773?docScope=all)和[指定设备发布说明](https://developer.huawei.com/consumer/cn/doc/App/agc-help-internal-test-overview-0000002253054942/)，三种方案都使用在开发者中心登记的应用标识与匹配的发布证书。以下上限适用于中国大陆，提交前以控制台为准。

| 方式 | 参与范围 | 签名和审核 |
|---|---|---|
| 指定设备发布（当前准备） | 已登记的设备，最多 100 台 | 使用指定设备发布 Profile，绑定选定设备，无需商店测试审核 |
| 邀请测试 | AppGallery 上限 1 万人。AppTest 内部上限 100 人、外部上限 1 万人 | 使用发布 Profile。AppGallery 需审核，AppTest 内部可快速审核，外部首次全面审核，后续构建可快速审核 |
| 公开测试 | 面向公众，下载安装人数上限 1000 万 | 使用发布 Profile，提交公开测试审核 |

1. 维护者在开发者中心为 com.superxd.superxd 确认发布证书，[登记获准参与的设备](https://developer.huawei.com/consumer/cn/doc/app/agc-help-add-device-0000002283189937/)，再[申请指定设备发布 Profile](https://developer.huawei.com/consumer/cn/doc/app/agc-help-internaltest-profile-0000002283260129)。设备标识、证书和描述文件均放在仓库外。
2. 构建 Release，复核包名、构建号、设备范围、申请的权限和签名身份。下文的本机 sign 命令使用调试描述文件，不能用于指定设备发布。先在独立测试设备核对覆盖升级，签名不兼容时保留原安装与数据。
3. 鸿蒙更新页仅供获准测试者使用。未准备好专用页面与签名清单时不发布更新，避免引导用户下载其他平台安装包。日常测试包与独立存储测试包分开管理。

构建号采用 pubspec.yaml 的加号后整数。当前 Flutter 鸿蒙工具会将版本名转成数字段，实际名称从 Release HAP 的 module.json 读取。准备独立更新清单时，先人工确认指定设备签名和专用测试页可用，随后在本机执行以下命令。清单会公开测试页地址，页面不得包含凭据或设备标识。命令只在本机生成和核验清单，不上传、不发布。

```bash
dart run tool/release_manifest.dart --channel ohos --hap "$OHOS_HAP" --test-page "$OHOS_TEST_PAGE" --notes "$NOTES" --out dist --signing-key "$SIGNING_KEY"
dart run tool/content_signing.dart check-release dist/ohos.json --channel ohos
```

## 构建

在 Linux 上准备与本项目同代的 [鸿蒙 Flutter SDK](https://gitcode.com/CPF-Flutter/flutter_flutter)、[华为命令行工具](https://developer.huawei.com/consumer/cn/download/)、[JDK 21](https://developer.huawei.com/consumer/en/doc/harmonyos-guides/ide-command-line-building-app/)、Git、Bash、Python 3 和 flock。默认目录为 `~/development/flutter-ohos` 和 `~/.local/share/harmonyos-clt/command-line-tools`，可用 `FLUTTER_OHOS_DIR`、`OHOS_CLT_DIR` 指定。首次构建会从 GitCode、pub.dev 和鸿蒙包仓库下载依赖。

```bash
PUB_HOSTED_URL=https://pub.dev flutter pub get
PUB_HOSTED_URL=https://pub.dev ./tool/ohos/flutter_ohos.sh build hap --profile --no-codesign
```

产物在 `build/ohos/hap/entry-default-unsigned.hap`。构建用 `tool/ohos/pubspec_overrides.ohos.yaml` 选择鸿蒙插件，结束时恢复原先的覆写、锁文件和 Flutter 依赖配置。一次只用一套 SDK 操作同一工作目录。若进程被强杀，请先检查本地覆写和锁文件，再用官方 Flutter 重新取依赖。

测试应用账号等联网功能时，将自己的配置放在仓库外的 JSON 文件中，构建时追加 `--dart-define-from-file=文件路径`。变量名见 [从源码构建](../README.md)。未配置中转时，应用账号、联网挑战和片源规则等功能不可用。请勿上传含配置的构建日志、调试包或签名文件。

安装前用自己的调试证书和包含测试设备的描述文件签名。已有本机签名目录的维护者可用 `./tool/ohos/flutter_ohos.sh sign`。同签名可用 `hdc install -r` 覆盖安装。遇到签名不匹配时先核对应用来源，卸载会删除用户数据。

### 依赖与原生检查

本机构建与鸿蒙工作流使用 tool/ohos/revisions.env 中的 Flutter 和界面库提交。SDK 如已安装，先核对 git rev-parse HEAD。升级时在独立工作目录核对提交，更新两个引用与对应锁文件，保留主仓的 pubspec.yaml 和 pubspec.lock。

- ohos/pubspec.lock 固定 Dart 包。三份 Git 依赖使用完整提交号。构建若重新解析出其他版本会失败。
- ohos/locks/oh-package-lock.json5 只保存由 OHPM 下载的包，包含来源和完整性值。SDK 引擎与本地插件使用相对路径，随构建模式和工作目录变化，不写入此清单。构建时挂到 entry 模块，完成后核对，退出时还原本机原件。
- 需要升级时在独立副本中用鸿蒙 SDK 重新解析。确认依赖变更和许可后，把新的 Dart 锁文件写到 ohos/pubspec.lock，在有完整 entry 锁文件的副本中执行 python3 -B tool/ohos/check_lock.py --update。切勿在普通工作区用鸿蒙锁文件覆盖主仓锁文件。
- CI 在仓库变量 OHOS_CLT_SHA256 配置后开启原生构建。公开下载地址使用仓库变量 OHOS_CLT_URL，需保密时使用同名 Secret，不在外部贡献者的 PR 中传递。下载限定 HTTPS 并核对 SHA-256，解压后再核对 version.txt 中的工具版本，当前与本机验证的 Linux x64 26.0.1.450 一致。缺少配置时仍运行隔离检查和工具测试，不视为已编译。
- 在 ohos 目录运行 codelinter -e error -f json -o /tmp/superxd-ohos-lint.json entry/src/main/ets，检查报告中的 error。部分工具版本写出错误仍返回成功，工作流另行检查 JSON。

### 包体与密钥

鸿蒙版从系统 Scan Kit 取扫码结果。entry 的 resOptions 过滤两个未用的识别模型，保留许可文件。构建结束、签名前，check_hap.py 检查 Release 安装包是否超过 RELEASE_LIMIT，并检查明文 HTTP 地址。正式包使用 Linux 内存文件把口令交给 Java 签名工具，文件描述符只传给这一次子进程。

### 存储测试

先在仓库根目录执行 `node --test tool/ohos/test_*.mjs`。用模拟系统接口执行 ArkTS 的旧版迁移、删除后重启、查询失败和不同引擎并发初始化。模拟测试不使用真实密钥。

真机测试只针对独立包 com.superxd.superxd.sandbox。测试会删除一个合成测试密钥，不能在日常应用内运行。使用独立包名的调试描述文件 sandbox.p7b，和调试证书放在同一个签名目录。

1. 在已安装工具链的 Linux 主机运行 `PUB_HOSTED_URL=https://pub.dev ./tool/ohos/flutter_ohos.sh storage-test`。脚本将受 Git 跟踪的源码复制到临时目录，只在副本加入随 SDK 提供的 Hypium。独立入口模块和测试模块分别构建。测试不使用线上配置。
2. 运行 `PUB_HOSTED_URL=https://pub.dev ./tool/ohos/flutter_ohos.sh sign-sandbox`。包名、模块或调试标记不符会拒绝签名。首次联测先按下文「独立应用覆盖升级」从低版本开始，再装这一组。
3. 在已交还的测试设备上停在桌面或 SuperXD 首页，执行 `python3 -B tool/ohos/run_sandbox.py suite`。工具通过 [bm install](https://developer.huawei.com/consumer/cn/doc/harmonyOS-guides/bm-tool/) 一次安装两个签名模块，再核对安装时间、模块版本和 Hypium 用例结果。逐个更新可能只留下入口模块。测试不依赖日常账号。
4. 独立包会读写合成凭据，测试密钥丢失与重置，直接调用[备份和恢复回调](https://developer.huawei.com/consumer/cn/doc/harmonyos-references/js-apis-application-backupextensionability/)清理合成数据。设备级目录同时覆盖应用和入口模块。恢复时只按静态清单和敏感偏好前缀清理，历史动态登记只用于核查。直接调用回调无法证明系统已经触发云备份或换机恢复。
5. [HUKS](https://developer.huawei.com/consumer/cn/doc/harmonyos-references/js-apis-huks/) 的 isKeyItemExist 对缺失的别名抛出 12000011。这里用 hasKeyItem 区分缺失与暂时不可查。目标空间落盘失败时原密文留存，受影响的读取报错，下次访问重试迁移。

## 真机走查

用普通 Profile 包，连接一台已解锁、已登录教务的测试手机，启动到「今天」。先让系统弹窗和通知收起。测试时保持亮屏，暂停手动操作。开始前确认没有正在编辑、播放、下载或付款的内容。服务地址与 VM 连接信息只留在本机。

```bash
python3 -B -m unittest discover -s tool/ohos
python3 -B tool/ohos/device_walk.py tabs academic settings tools games --output /tmp/superxd-walk.jsonl
python3 -B tool/ohos/walk_report.py /tmp/superxd-walk.jsonl > /tmp/superxd-walk.csv
```

Release 包追加 `--smoke` 仅验证到达和返回，免连 VM 服务，帧耗时列留空。请分开汇总两种构建模式。

可以只传一个组，或用 `--rounds 3` 重复。输出文件必须是新文件。走查器会用官方 Flutter 执行 `ohos_walk_catalog_test.dart` 获取本次注册表，检查前台进程和目标窗口，使用应用的读屏节点定位。采样前请关闭其他时间线录制工具。如果启动日志已经轮转，重新启动测试包后再测。遇到非目标窗口或意外页面时停止操作，已写入的记录可单独汇总。

- `tabs` 循环四个主分支。学业、工具和游戏组分别从「服务」进入，设置组从「我的」进入。
- `academic` 打开学业、课表、管理课程、成绩和同步记录。不会点同步、编辑或恢复。
- `settings` 检查应用账号入口、界面、关于、用户协议、隐私政策和开源许可。不会修改账号或显示设置。
- `tools` 打开当前可见工具和子模块。页面正常初始化可能联网刷新已登录的账户信息。不会填写表单、同意新授权、扫码、签到、生成取件码、开阀或下单。
- `games` 进入自由模式，检查标题和玩法按钮，再用系统返回。会更新本机「最近玩过」，不提交解答或消费积分。
- `terms` 只走「我的 → 关于 → 用户协议」和返回。`cipher` 只走「服务 → 游乐场 → 密码破译」和返回，沿用自由模式的检查。
- 正常访问会更新侧栏最近使用、开发者日志和应用缓存。工具不导出账号名、业务值、截图、页面结构原文、日志或 VM 服务地址。

比较长文首次进入和再次打开时，冷启动到「今天」，先执行下面的命令。第一轮和第二轮分别保存在同一个 JSONL 的前后两段，CSV 会把同一路径的多次访问合并。下一次冷启动换新文件，保持显示模式、字体、字号、启动后等待时间和路径顺序一致。也可以单独测一组，避免先前页面的字体缓存影响结果。

```bash
python3 -B tool/ohos/device_walk.py terms cipher --rounds 2 --output /tmp/superxd-focus.jsonl
```

## 判读结果

`visited` 表示目标控件可见。内容栏的 `title`、`controls`、`login`、`retry_visible`、`unverified` 分别表示标题校验、功能控件校验、登录提示、重试提示和内容未确认。未运行、当前看不到或意外中断的路径保留在报告中。法务路由展开为协议和隐私两项，内嵌分段和桌面快捷入口需另行核对。测试覆盖登录门禁不代表真机完成了对应流程。

在鸿蒙 Profile 包中，应用为交互起止写入不含页面内容的 Timeline 标记。工具用同一设备的单调时钟，汇总 Flutter UI、光栅和 RenderService 图层上屏时间。命令前后的整段采样包含按压、过渡和落定。动画窗口内保留每个上屏间隔，含跨过结束标记的最后一个间隔。缺起止标记、窗口内不到两帧、找不到结束后的上屏，或窗口内没有相交的 UI 帧或光栅帧时，保留原始数据但不计入完整测量。

- [RenderService 的图层记录](https://github.com/openharmony/graphic_graphic_2d/blob/ecb0a15ee4bc5696e83ddff2259a5929ef96c23e/rosen/modules/render_service_base/src/gfx/fps_info/rs_surface_fps.cpp#L21-L41)按提交、上屏的顺序给出两个时间。JSONL 的 `flushed_us` 和 `presented_us` 按位置配对，单位为相对本次采样开始的微秒。提交时间缺失、倒序或冲突时记为空，保留上屏。动画的 `first_flush_ms` 以转场开始标记为零，负值表示第一帧在标记前已提交。
- CSV 的 `first_gap_max_ms` 与 `later_gap_max_ms` 分列首间隔和后续间隔的最大值，完整统计仍包含两者。`first_flush_known` 是首帧提交时间可核对的次数，其中 `flushed_before_start` 次在转场开始前已提交。旧 JSONL 缺少提交时间。先前排队的帧和开始滑动前的等待需要结合实际位移判断，不能从首间隔直接推断页面卡住的时长。
- JSONL 的 `starts_us` 与 `durations_us` 按阶段和下标配对。构建、布局、绘制和卸载可能嵌套在 UI 帧里，字形图集更新可能嵌套在光栅帧里，不可相加。可对照 `paint`、`atlas`、`atlas_bulk` 和垃圾回收时间。`glyph_batches` 只记引擎增量上传的相对时间和字形数，不含整张图集的上传。`parallel_batches` 是引擎使用并行路径的批次数。鸿蒙前台引擎经 EntryAbility 的 `getFlutterShellArgs` 启用并行字形光栅化，具体批次由引擎调度。升级 SDK 时用 Profile 包复测。

超过 12.5 ms 或 25 ms 的计数只是调查线索。保持同一手机、构建模式与数据，分开冷启动、首次进入、热开、前后台恢复和录屏样本。结合实际刷新率和触摸时机复测异常路径，另做视觉取样。参照华为的[性能测试指标](https://developer.huawei.com/consumer/cn/doc/HarmonyOS-Guides/performance-testing/)、[Flutter 丢帧分析案例](https://developer.huawei.com/consumer/cn/blog/topic/03210263098561250)、[应用深浅色适配](https://developer.huawei.com/consumer/cn/doc/HarmonyOS-Guides/ui-dark-light-color-adaptation/)、[卡片交互](https://developer.huawei.com/consumer/cn/doc/harmonyos-Guides/arkts-ui-widget-interaction-overview/)和[单页优化实践](https://developer.huawei.com/consumer/cn/blog/topic/03205500797417122)。

## 后台同步验证

- 教务自动同步由用户单独开启。「仅本机」沿用这项选择。首次同意协议和隐私政策以前，前台只登记端口，不接手后台请求。已过时限或与进行中的鸿蒙任务重叠的转交会跳过。
- 在仓库根目录执行 `node --test tool/ohos/test_work.mjs`（Node 24），用模拟的 Flutter 回包和定时器运行实际的 onWorkStop 逻辑。另用 `PUB_HOSTED_URL=https://pub.dev flutter test test/app_background_sync_test.dart` 验证前台接管、合成账号的取消与归属。两种测试都无法证明系统实际唤醒过应用。
- 真机用隔离测试应用和合成教务。分别记录前台已启动时收到任务、无界面任务打开库后启动前台、系统中途叫停，再进入下一次任务。按任务编号核对开始、转交、取消和结束的先后。检查没有重复写入、卡住、误关下一轮连接或覆盖自定义课表。记录时只保留时间、步骤和结果。
- 当前 sqflite_ohos 的 SqflitePlugin 每次挂接会创建自己的 ThreadWorker。DatabaseHelper 按库名在工作线程内查找连接。单个线程中的复用无法保证不同引擎不会同时开库，因此仍需前台与无界面任务显式交接。

### 交接和取消

- 仓库固定的 CPF-Flutter 源码中，`engine/src/flutter/runtime/dart_vm_lifecycle.cc` 的 DartVMRef::Create 复用进程内存活的 VM，创建 VM 时建立 IsolateNameServer。两个引擎共用同一 VM 才能依靠这一登记。华为[延迟任务指南](https://developer.huawei.com/consumer/cn/doc/harmonyos-guides/work-scheduler/)还说明了独立扩展进程的情况。不同进程不能共享端口或 ArkTS 静态变量。
- 前台开库前并行请求端口交接和 `claimHeadless`。同进程的后台引擎收到停止请求，若还没装好 Dart 处理器，原生在 `ready` 时拒绝本轮。已开库时中断请求，等待关库。Dart 给检查点 3 秒，原生停止宽限 3.5 秒。停止投递错误仍等完成或宽限到期。已允许开库却等不到关库确认时，强制销毁后仍持锁 6.5 秒，覆盖当前 sqflite_ohos 的 6 秒工作线程终止定时器。此时前台交接失败，可重试。工作线程实际释放 RdbStore 的时序要单独核实。
- 跨进程使用应用 filesDir 内两个固定空文件。前台申请期间持有意图锁，后台每 200 毫秒探测一次。账号库独占锁贯穿后台引擎或前台插件的使用期。实机核实 CoreFileKit `File.tryLock(true)` 遇到锁冲突时抛出 `13900010`（EAGAIN），代码同时兼容文档所列 `13900034`（EWOULDBLOCK）。扩展发现前台已持锁会跳过本轮。原生未确认取得锁或通道等待超过 5 秒，前台保留启动重试入口，不打开账号库。
- 独立包的 Hypium `suite` 增加 `backgroundHandoff`，依次验证双文件描述符 `auto_sync_foreground.lock` / `auto_sync_owner.lock` 竞争（实机 `13900010` 冲突识别）、同进程交接与解绑释放，以及直接调用 `SuperXdSyncWorkAbility` 启动真实无界面 `FlutterEngine` 执行 `ohosAutoSyncEntrypoint` 的正常结束、`onWorkStop` 取消和前台 `claimHeadless` 抢占放锁，不调度系统任务。重建两个测试模块后再跑。旧版写入与覆盖升级阶段不执行此例。

### Mate 80 Pro Max 实测与待验

在 HarmonyOS 6 API 26 零售系统上使用独立包 `com.superxd.superxd.sandbox` 与本机合成青果教务核实了以下行为：

1. 系统将 `SuperXdSyncWorkAbility` 托管于独立扩展进程 `com.superxd.superxd.sandbox:workScheduler`（`bm dump` 与 `ps -ef` 同框核实与主进程分离）。首次 `workScheduler.startWork` 后系统在约 200 ms 内唤醒 `:workScheduler` 执行 `onWorkStart(workId=610100)`；主进程持锁期间跨进程 `file.tryLock(true)` 实机返回 `13900010`（已修并补双错误码回归）。
2. 零售系统上 `hidumper -s 1904` 及 `hidumper -s 1904 -a '-t com.superxd.superxd.sandbox SuperXdSyncWorkAbility'` 仅输出服务头、不提供强制触发或强制停止；活跃分组下同一周期任务受系统 2 小时最小间隔限制，重复 `stopWork` / `startWork` 不会立即二次唤醒。
3. 独立包 `run_sandbox.py suite` 6/6 全过，实机 `hilog` 证实无界面 `SuperXdSyncWorkAbility` 启动 `FlutterEngine`、注册插件并执行 `ohosAutoSyncEntrypoint` 完成合成教务同步（`items=2 unfinished=0`）后销毁引擎放锁，以及 `onWorkStop` 取消与前台 `claimHeadless` 接管后释放锁。
4. 仍待后续自然条件验证的边界：零售省电策略下满 2 小时及熄屏休眠后的自然系统唤醒、系统在独立 `:workScheduler` 进程请求中途下发 `onWorkStop`、跨进程开库中途启动前台及启动页重试、以及 `onWorkStop` 跨轮对象复用顺序。全程不记录账号、路径或课程内容。

## 人工验证

- 在「服务 › 学业 › 课表」选另一天，点 ⋯ 中的「添加课表桌面卡片」。在系统页查看预览并取消，核对课表日期保持不变。API 18 起提供该入口。预览、成功添加和按时刷新分别记录。系统查询报错时保留错误码，不能据此判断卡片数量。若部分卡片更新失败，下一次课表对账重新发布。
- 「界面」先选与系统相反的深浅色，再切回「跟随系统」。同色切换也要检查。切换系统外观，检查前后台、冷启动、锚定菜单、玻璃弹窗、开学日系统滚轮的选中色与按钮、桌面卡片，最后恢复原偏好。
- 课前代理提醒与实况窗分开验证。个人调试签名缺少商用权益时不能据此验证实况窗。没有云端推送时，后台本地启动和第二段倒计时受系统限制。
- 登录、短信、人机验证、付款、设备控制、双机分享和旧加密存储迁移均需单独安排。使用专用测试账号或隔离设备，不清除在用手机的数据。

## 面对面私信

鸿蒙端通过 Connectivity Kit 使用独立的扫描器、GATT 服务和连接。面对面只在双方打开页面并处于前台时工作。蓝牙权限与住理共用，操作各自的连接和扫描器。广播只带服务号，读到的出现标记交给既有私信逻辑识别。没有经过中转的替代路径。末帧等收件方完成处理才回应，系统报告的连接中断或无明确原因的写失败按未送达处理，不自动重发。

- 模拟回归用 `node --test tool/ohos/test_nearby.mjs` 和 `PUB_HOSTED_URL=https://pub.dev flutter test test/ohos_nearby_test.dart test/nearby_test.dart`。
- 双机分别用鸿蒙、安卓、iPhone 与鸿蒙配对，记录平台组合、权限、方向和是否送达。测试双方只用合成昵称和卡片，不记录地址、二维码、出现标记和卡片内容。
- 分别检查蓝牙关闭、拒绝授权、再授权、扫码互加、双向分享、走开后从附近消失、重发及去重。退后台、离页和中途断连要停止收发，回来后确认重新发现。鸿蒙与 iPhone 已完成互加和卡片双向传输。鸿蒙发送使用临时测试副本生成合成卡片，复用实际蓝牙通道。安卓与鸿蒙、两台鸿蒙组合仍待验证。

## 明文网络边界

按华为[HTTP 数据请求说明](https://developer.huawei.com/consumer/cn/doc/HarmonyOS-Guides/http-request/)，从 API 18 起可以在 network_config.json 设置应用和域名级明文策略。当前清单默认关闭明文，只放行内置教务主机及影院本机代理 127.0.0.1，均不含子域。正式包中转使用 HTTPS。没有为整个组件放宽权限。API 17 和不同组件的支持范围有差异，Dart 自建套接字也不依赖这份配置。

检查 Release 包里的实际配置后，仍需用真机确认原生播放器能通过本机代理播放、拖动、恢复，外部明文请求被拒。不能据此推断所有组件都执行同一策略。

## 本机诊断

开发者模式开启时，系统上报的主线程与滚动卡顿按批次计数，沿用本机诊断日志的保留策略。卡顿不进入异常退出与健康回报统计。系统冻结仍沿用既有 ANR 分类。退出记录最多十条，原始异常、线程和系统描述不写入新记录，历史记录读出时也过滤这些字段。系统事件的实际到达时间和频率需在对应机型验证。

## 单手操作与系统分享

识别到左手或右手时，今天页的课表罗盘向该侧微移，开始拨动后圆心固定。课表页偏离今天时出现的「回到今天」和影院全屏锁键也会跟手切边。双手或无法识别时恢复默认位置。

碰一碰与隔空传送只使用当前可见页面的内容。教务插件页分享公开适配教程，短视频解析结果页分享能识别的公开作品链接，去掉参数和片段。手写文档全屏预览分享当前页 PNG，换页或离开时清理临时副本。课表页在「更多操作」里选「分享日历文件」才会注册 .ics，包含课程、教师和上课地点。关闭分享弹层即撤销，普通「导出到日历」不注册。

出示有效好友码时分别注册碰一碰与隔空分享。刷新、过期或离开页面时撤掉旧码。退后台注销两个监听，回到前台只恢复未过期的内容，原生触发时再次核对。发送端模拟见 test_share.mjs。接收端通过 SuperXdRequestsPlugin.ets 只接收一份 SuperXD 专用类型，五分钟内交由本机验签和确认。双向收发效果需要双机验证。

## 系统调用与授权边界

- 「快捷工具」桌面卡可打开取件码、扫码洗浴、视频解析或完整课表。课表卡点「明日」查看下一校园日全部课程，点「今日」恢复默认视图。每张卡单独选择，跨日后的首次刷新自动恢复。
- 小艺可直接打开完整课表、成绩单、短视频解析和学习通签到。这些指令只打开对应页面，沿用应用内的登录和授权检查，不向小艺返回业务数据。
- 带侧栏的窗口宽度达到 840dp 时，左侧固定显示常用入口，右侧底栏只占内容区。缩窄后可从今天页打开侧栏。
- 从中转站或其他应用拖入内容时，应用只在本机处理一条记录。同意协议后会显示提示，文字与链接点「复制」才写入剪贴板。单个文件最多 20 MiB，保存在应用私有缓存，下次拖入时清理。拖入不会自动打开工具或上传内容。
- 小艺查询仅在前台执行。进入应用后先核对协议状态和教务登录，逐次征得用户确认，再读取本机未来七天的课表，选择尚未开始的第一节课。取消、超时、退后台、切换账号或无可用本机课表时不返回课程数据。只返回课名、时间与非空地点。查询不触发同步。API 23 起使用[延迟返回](https://developer.huawei.com/consumer/cn/doc/HarmonyOS-references/js-apis-app-ability-insightintentprovider/)，允许应用先进入前台，旧版本等待前台超时则不给出课程。入口见[华为意图配置](https://developer.huawei.com/consumer/cn/doc/harmonyos-Guides/insight-intent-config-development/)。平台端还需完成测试组配置和语音调用验证。
- 通过[自定义数据类型](https://developer.huawei.com/consumer/en/doc/harmonyos-guides/uniform-data-type-descriptors/)限制接收范围。系统只处理一条 SuperXD 邀请或加密卡片。每次只等一个请求，最长三十秒。好友邀请沿用扫码的有效期与证明，面对面邀请仍需双方在附近并使用蓝牙。卡片只加密给选定的一个私信好友，验签后由接收方确认，成功才进入本机会话。编码后上限 90 KiB，超过上限使用原私信方式。系统开始分享不代表送达，跨机测试须核对接收端。
- 百宝箱视频下载属于 videoParse。仅在用户主动下载时交给[系统传输服务](https://developer.huawei.com/consumer/cn/doc/harmonyos-references/js-apis-request/)，关闭自动重试和自动跳转。通过应用校验 HTTPS 跳转，最多四次。应用不在时若需新跳转可能失败，需要用户重新解析。系统只写沙箱中的临时文件，导出仍由应用核验和执行。恢复时仅对已登记但尚未启动的原任务补启动一次。暂时查不到系统状态时保留文件，回前台再查，已暂停或取消的任务不会因此重新启动。系统限制可能推迟通知或传输。实机验证包括断网、不支持续传、退出后重接、取消不复活及前台导出。
- 课前提醒按[代理提醒接口](https://developer.huawei.com/consumer/cn/doc/harmonyos-references/js-apis-reminderagentmanager/)核对本应用的有效编号。每轮只安排最近 28 条，每条使用独立的通知编号。升级后首次对账替换旧计划，之后按有效编号补排。若发布途中进程退出，下次核对系统中本应用专用编号区间的日历提醒，避免漏撤。自动同步每次排程前先查本应用的任务，保留相同的周期，变更失败向上层报告。系统根据网络和资源决定实际执行时间。
- 本机运行 node --test tool/ohos/test_*.mjs，覆盖系统调用的正常、迟到和失败路径。只有实体设备能验证系统的实际唤醒、分享投递与后台传输。

### 独立应用覆盖升级

在尚未安装过独立包的测试设备，依次构建两组调试模块。版本号只在临时副本中使用，日常应用的包名、版本和签名材料保持不变。两组均禁止注册正式的 SuperXD 分享类型，通知和快捷方式只指向独立包。

```bash
PUB_HOSTED_URL=https://pub.dev ./tool/ohos/flutter_ohos.sh storage-test legacy
PUB_HOSTED_URL=https://pub.dev ./tool/ohos/flutter_ohos.sh storage-test upgrade
PUB_HOSTED_URL=https://pub.dev ./tool/ohos/flutter_ohos.sh sign-sandbox legacy
PUB_HOSTED_URL=https://pub.dev ./tool/ohos/flutter_ohos.sh sign-sandbox upgrade
```

1. 设备尚未安装独立包时运行 `python3 -B tool/ohos/run_sandbox.py legacy`。确认 seedUpstream 用上游插件写入并读回合成值，测试进程已结束。
2. 不卸载、不清数据，运行 `python3 -B tool/ohos/run_sandbox.py upgrade`。migrateAfterInstall 必须先查到待恢复，再核对合成凭据、冲突键的归属、迁移后状态和删除。
3. 独立包验证存储实现的跨安装迁移。历史发行包、系统备份和跨设备恢复各自另测。工具不会自动卸载或清空已有安装。

## 胖乖生活人机验证

- 使用[网易易盾鸿蒙 SDK](https://support.dun.163.com/documents/15588062143475712?docId=976931619432841216)。依赖版本与完整性值见 ohos/locks/oh-package-lock.json5，来源为[华为云 OHPM 镜像](https://repo.huaweicloud.com/ohpm/@yidun%2fcaptcha)。仅胖乖要求人机验证时初始化。关闭原生异常统计和调试日志，按[易盾隐私合规指引](https://support.dun.163.com/documents/15588062143475712?docId=852266392155979776)说明必要的网络信息。
- 验证窗口载入上限 15 秒，显示后等待操作最多 120 秒。主动关闭、退后台或解绑取消当前请求。成功结果只交给本次登录流程，异常与超时只回传错误码。未获取通过结果时不继续本次短信或登录。
- 运行 `node --test tool/ohos/test_captcha.mjs` 模拟回调顺序。真机核对免验证、需验证、用户取消、超时与失败，需用户本人在手机上输入，期间停止采集和操作。实际业务 ID 和 2in1 的支持范围尚待现场核实。
