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

课前提醒走系统代理。当前签名未申请课程实况窗权益，设备支持不代表应用已获权益，系统开关也不能替代申请。未获权益时保留普通提醒。用户可以在系统通知设置中管理通知权限。

系统文件选择器会为教务插件、手写文档和自定义字体创建临时副本。只删除本次选中的缓存副本和空目录。导出文件放到系统下载目录，使用「文件管理」查找。

## 构建

在 Linux 上准备与本项目同代的 [鸿蒙 Flutter SDK](https://gitcode.com/CPF-Flutter/flutter_flutter)、[华为命令行工具](https://developer.huawei.com/consumer/cn/download/)、JDK 17、Git、Bash、Python 3 和 flock。默认目录为 `~/development/flutter-ohos` 和 `~/.local/share/harmonyos-clt/command-line-tools`，可用 `FLUTTER_OHOS_DIR`、`OHOS_CLT_DIR` 指定。首次构建会从 GitCode、pub.dev 和鸿蒙包仓库下载依赖。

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
- CI 在仓库变量 OHOS_CLT_SHA256 配置后开启原生构建。公开下载地址使用仓库变量 OHOS_CLT_URL，需保密时使用同名 Secret，不在外部贡献者的 PR 中传递。下载限定 HTTPS 并核对 SHA-256。缺少配置时仍运行隔离检查和工具测试，不视为已编译。
- 在 ohos 目录运行 codelinter -e error -f json -o /tmp/superxd-ohos-lint.json entry/src/main/ets，检查报告中的 error。部分工具版本写出错误仍返回成功，工作流另行检查 JSON。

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

## 人工验证

- 在「服务 › 学业 › 课表」选另一天，点 ⋯ 中的「添加课表桌面卡片」。在系统页查看预览并取消，核对课表日期保持不变。API 18 起提供该入口。
- 「界面」先选与系统相反的深浅色，再切回「跟随系统」。同色切换也要检查。切换系统外观，检查前后台、冷启动、原生菜单和桌面卡片，最后恢复原偏好。
- 课前代理提醒与实况窗分开验证。个人调试签名缺少商用权益时不能据此验证实况窗。没有云端推送时，后台本地启动和第二段倒计时受系统限制。
- 登录、短信、人机验证、付款、设备控制、双机分享和旧加密存储迁移均需单独安排。使用专用测试账号或隔离设备，不清除在用手机的数据。
