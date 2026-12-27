# 开发流程

- main 保持可构建，开发使用 `feat/`、`fix/`、`chore/` 短生命周期分支。每轮一条 PR，按主题分提交，只用 squash 合并，不 force push main。
- 改动前按根目录 `CLAUDE.md` 检查清单读取项目索引与涉及模块的 `CLAUDE.md`，核对 `[人工决策]`、分层约束、数据去向和验收范围。
- 按完整用户场景纵向拆分改动，明确基线、文件归属、共享契约与验收证据；并行修改使用独立工作树，共享入口与集成接线由唯一负责人收敛。
- 涉及文件、职责、流程、库表或限额变化时，在同一提交更新对应 `CLAUDE.md`；每轮统一在 `CHANGELOG.md` 的 `Unreleased` 下记录一次。
- 提交使用 `feat:`、`fix:`、`test:`、`docs:`、`chore:` 等清晰前缀，一次提交聚焦一个变化。
- Flutter 命令统一加 `PUB_HOSTED_URL=https://pub.dev` 前缀（防本机镜像改写 `pubspec.lock`），按锁定依赖执行 `flutter pub get --enforce-lockfile`；只在明确更新依赖时提交必要的锁文件变化。
- 改动数据处理方式（新增收集、发送对象或保留期限）时，同步更新应用内隐私政策（`lib/page/legal_page.dart`）及附录一至三，按需递增 `legalRevision`（现行实现静默推进已同意用户的已读修订，不再弹出小版本更新强提示）；新增系统安全存储命名空间时按根目录 `CLAUDE.md` 同步三端云备份排除规则。

# 本机验证

- 开发中在本机跑全项目 `flutter analyze`、受影响模块测试、`test/project_structure_test.dart` 与 `test/code_conventions_test.dart`；推送前在集成分支本机跑一次全量 `flutter test -j 8`，纯文档改动除外；CI 照常全量复核。
- 缺陷修复保留回归依据；关键测试应在旧行为下可复现失败、修复后通过。
- UI 变更须验证几何约束、真实字体、深浅色、必要字号与宽度边界，并实际运行相关交互；动效与滑页检查中间帧和反向过程，模拟器证据不代表真机性能。
- 基准图（`test/golden_test.dart`）出现差异时先审阅差异图确认原因，仅在确认有意变化后由集成负责人更新基准并重跑。
- 原生改动按目标平台编译与验证（Android 实编及合并清单、iOS 交 CI Release 编译与模拟器冒烟、鸿蒙按 `docs/ohos.md` 运行脚本测试与原生检查），静态检查、编译、模拟器与真机证据分别说明。
- 外部接口、代理与规则来源变更在授权范围内验证真实链路，缺少真实样本时明确标注证据边界。
- 服务端测试只使用允许清空的隔离测试库与临时目录，涉及 SQL 变更按 `server/README.md` 运行结构漂移与升级验证。
- 夹具、截图和 PR 附件一律使用合成数据，不提交真实课表、成绩、账号标识、鉴权数据、日志或本机数据库。`tool/verify_edu.dart` 和 `verify_grades.dart` 仅在明确授权的本地环境手动运行，禁止加入 CI；README 截图用 `tool/readme_demo.dart` 合成样本拍摄。

# 分级审查与收敛

- 按风险决定审查范围：纯文档及 100 行以内的低风险改动可采用轻量审查，其余低风险改动执行独立只读代码核查。整条 PR 超过约 3000 行时，各切片先由非编码者审过再集成，最终审查只看集成接线、共享契约和高风险部分。
- 涉及界面外观、布局、交互或动效时叠加视觉验收；涉及跨层契约、支付、安全存储、签名、网络策略、并发、原生桥接或数据迁移时叠加独立高风险审查，不论行数多少。视觉与高风险同时命中时两项均须通过，编码者不得独自批准自己的高风险实现。
- 高风险审查先核需求与不变量再查实现，覆盖根因、分层、彻底性、复杂度、测试独立性及安全/异常/兼容维度；阻断项须给出定位、触发路径、实际危害、修法与验收标准。上下文或必要证据缺失时保留已知问题并禁止合入，补齐后原位继续核查。
- 自动审查最多一轮初审加一轮增量复审；复审继承既有问题与验收标准，只查修复闭环、补丁回归与本轮显性漏检。复审后仍有阻断，且有失败测试或明确复现步骤证明、不涉及业务取舍、人工决策或架构重做的，可定向修复一次，由提出者只复核这些问题。复核未过、出现新阻断、连修受阻或存在争议时停止自动循环，交维护者裁决。

# PR 与合并

- 集成分支通过本机验证后即可开 PR，让 CI 与初审并行；审查要求的修复推上去后以新提交的 CI 结果为准，审查和 CI 都通过才合并。
- PR 正文说明改动范围、验证结果、未验证项与必要的兼容性或回退说明。
- 合并前确认目标提交与最新分支 head SHA 一致，核对全部必需检查、适用平台作业及自动发布副作用（`pubspec.yaml`、`notes/`、`challenge/config.json`、`server/`）。检查失败、异常缺失或状态未知时不得合并；影响发布决策的关键验收须在合入带版本号提交前完成。
- 合并后基于实际合并提交核对交付产物并按本轮范围安全清理；已合并版本在黑盒体验中发现新缺陷时，记录提交号、产物哈希与复现现场，开启新一轮修复流程。

# 百宝箱媒体验证

当前短视频解析接入来源以 `ShortVideoService.providers` 与 `lib/toolbox/CLAUDE.md` 登记为准（现行为 BugPK 新版 `svparse`，构建期按需传 `--dart-define=SUPERXD_SVPARSE_KEY`，未传时不登记；统一 JSON 归一化见 `lib/toolbox/short_video/media_json.dart`）。新增来源实现 `lib/toolbox/short_video/parse_source.dart` 端口，不复用教务 Cookie。只在明确授权后用真实作品联调，离线测试使用合成数据。

`tool/verify_toolbox.dart` 为手动 Android 原生下载验证入口，不进入正式 `main` 或 CI。视频播放若使本机 Android Emulator 在 `libcuda.so` 崩溃，可只对模拟器进程设置 `ANDROID_EMU_MEDIA_DECODER_CUDA=0`；这一环境规避不代表真机性能验收。

# 版本与发布

- pubspec.yaml的version是唯一版本号来源，格式为语义版本+递增构建号，所有架构共用同一构建号。变更先写入CHANGELOG.md的Unreleased。
- 发版由流水线 `.github/workflows/release.yml` 全自动完成：推送到 `main` 且触及 `pubspec.yaml` 时即进入发版判定（结合标签是否存在与构建号是否递增决定是否构建发布），不再要网页批准；发版的关口是合并带新版本号的 PR 本身（[人工决策]在工作流文件头）：
  1. 升版本：维护者说发版时，在这一轮那条 PR 的最后一个提交里升版本（11-19 起不再单开一条升版本 PR，省一整轮 CI；没说发版就只写 Unreleased）：修改 `pubspec.yaml` 的 `version`（新版本名 + 构建号加一），同步 `test/legal_page_test.dart` 中的版本断言；把 `CHANGELOG.md` 的 `Unreleased` 改成「`## <版本名> - <日期>`」，最前面加「`### 更新说明`」（每条一行，合计不超过 4000 字），`test/release_changelog_test.dart` 检查最新版本节可提取更新说明。
  2. 合并到 `main` 后，流水线核对：还没有 `v<版本名>` 标签、构建号比上一版大、`CHANGELOG` 有版本节和更新说明，都满足才构建发布。注意若此前删过旧标签或处于替换发版窗口，仅改 `pubspec.yaml` 也可能命中发布条件，合并前须核对标签与版本号。
  3. 流水线构建三个架构的安卓发行包（`--flavor alpha`），逐个核对唯一签名证书（`RELEASE_CERT_SHA256`）、包名、版本号、不可调试与架构。macOS 构建 iOS 未签名包，核对包名、构建号与小组件扩展。配置 `OHOS_CLT_SHA256` 后，[鸿蒙作业](docs/ohos.md#依赖与原生检查)另构建并核对未签名 Release HAP。流水线按渠道签发 `alpha.json` 与可选的 `ohos.json`，用内置公钥复验，生成 Release 正文（`tool/release_body.md` 套 `CHANGELOG` 版本节）。所有安装包列入 `SHA256SUMS`，随 GitHub Release 发布并下载回验。中转确认能透传签名后，先传安卓包、再传清单并清理旧包，公网核对签名信封与安卓断点下载。iOS 和鸿蒙安装包不传中转。
  4. 某步失败先核实对应标签、已发布附件、三端符号及中转已上传状态，确认一致后再在 Actions 重跑失败作业（若已有半成品 Release 或与预期提交不符，须先修正再重跑）。
- 替换已发的版本（发出后才发现问题）：版本名不变、构建号加一，合并带新版本号的PR之前先删掉这个版本的Release与标签（gh release delete v<版本名> --cleanup-tag），流水线按新提交重发、覆盖中转上同名安装包；装着旧构建号的在应用内会收到更新。
- 试跑：在Actions里手动运行Release（默认勾选dry_run），只构建、核对、生成清单并试连中转，不发Release、不改中转。改了发版流程、签名或构建配置后先试跑。
- 机密在仓库Settings › Environments：release环境（只限受保护分支，不设审批人）放SIGNING_KEYSTORE与SIGNING_PROPERTIES（仓库外alpha.jks与signing.properties的base64）、AMAP_WEB_KEY与AMAP_WEB_SECRET（高德Web端JS API的key与安全密钥，安卓、iOS与鸿蒙发版构建都带）、SVPARSE_KEY（视频解析BugPK新版来源的密钥）、RELAY_URL（https://<公网IP>:8443）、MANIFEST_SIGNING_KEY（更新清单签名私钥）；relay环境（只限受保护分支）放RELAY_URL、RELAY_SSH_TARGET、RELAY_SSH_KEY、RELAY_KNOWN_HOSTS（受限账号见server/README.md部署第6步）、NOTES_SIGNING_KEY（开发者的话与灰度配置的签名私钥）、CHALLENGE_BANK_SEED（挑战题库的保密种子，challenge.yml用）。
- 更新清单与开发者的话的签名（[人工决策]见lib/device/signed_content.dart）：当初中转是明文HTTP，两者由流水线用Ed25519签名，客户端只认验签通过的内容（明文字段留给1.0.0-alpha.15及以前的旧客户端）；11-18起中转走HTTPS，签名照旧保留。三把私钥都是openssl生成的PKCS#8 PEM，放在仓库外：发版钥与开发者的话钥各在上面的机密里，离线备用钥（两类都能签）只留维护者本机；公钥与各自能签的内容内置在lib/device/signed_content.dart的trustedSigningKeys，流水线签完用这张表再验一遍，私钥与源码对不上就停。签名挡不住冻结与回滚：路上的人冻结由HTTPS挡（8080明文入口上的旧客户端仍挡不住），中转自己回放旧清单签名挡不住；不加过期时间。
  - 上线顺序：先部署中转服务（能透传签名信封的版本，见server/README.md），再发带验签的客户端；发版与Notes流水线上传前会先确认中转返回里有envelope字段，没有就停。旧客户端照常更新，不受影响。
  - 换钥（线上钥丢失或泄露）：openssl genpkey -algorithm ed25519生成新钥，dart run tool/content_signing.dart public-key 新钥.pem取公钥，在trustedSigningKeys里加新编号（泄露的那把同时删掉），用新钥更新机密；换钥这一版发布后，在本机用离线备用钥加新钥（--signing-key可给多把）重签清单或开发者的话，由维护者自己传到中转的releases目录覆盖，让手上旧版客户端也验得过。跳过了换钥版本的旧客户端要到发布页手动下载一次。
- 发行版（原 Alpha 渠道，保留包名 com.superxd.superxd.alpha 与更新渠道 alpha 供老用户无损升级）显示名为 SuperXD Spring，与开发包并装、数据不共享；2.0.0-spring.xx 起构建号从 20001 起递增，GitHub Release 以正式发行版发布（仅 -alpha/-beta/-rc 标 --prerelease）。默认 flutter run/build 是 production flavor（开发包名）；只有显式 --flavor alpha 才构建发行包。不要向同一设备安装 debug 签名的 alphaDebug。

本机构建（排查问题或流水线不可用时；参数与混淆/配置项以 `.github/workflows/release.yml` 为准，客户端配置建议经 `--dart-define-from-file` 传入，避免真实值落入命令行历史，符号离线保存）：

```sh
ORG_GRADLE_PROJECT_superxdSigningProperties=/仓库外的绝对路径/signing.properties \
  PUB_HOSTED_URL=https://pub.dev flutter build apk --release --flavor alpha \
  --split-per-abi --obfuscate --split-debug-info=build/release_symbols \
  --dart-define-from-file=/仓库外的绝对路径/release_defines.json
```

- 签名配置只从上述外部 properties 读取，包含 `storeFile`、`keyAlias`、`storePassword`、`keyPassword`；`storeFile` 可相对配置文件。密钥文件和密码在仓库外限制访问并离线备份（流水线用的是 release 环境里的副本），禁止写进命令行、日志、Git 或 Issue。release 缺少有效配置直接失败，不回退 debug 签名。丢失密钥就无法覆盖升级，只能换签名并让用户卸载重装（1.0.0-alpha.2 即因此更换）；换签名时同步改工作流的 `RELEASE_CERT_SHA256` 与 release 环境的机密。
- 符号文件（Android `build/release_symbols`、iOS `dSYM`、鸿蒙符号包）用于还原崩溃堆栈，不打进安装包、不上传 Release；流水线存为 Actions 产物（保留 90 天），发版后下载到仓库外离线保存。`--analyze-size` 与 `--split-debug-info` 不能同次使用。
- 本机发版时照流水线核对逐项执行：`apksigner verify --print-certs` 验签，核对包名、版本号、ABI 与 `debuggable=false`；生成 `SHA256SUMS`，发布后下载附件回验；用 `tool/release_changelog.dart`（传完整 `--commit`）与 `tool/release_manifest.dart`（显式传入现行最低支持构建号及仓库外清单签名私钥，完整参数见各脚本头部）生成清单并用 `tool/content_signing.dart check-release` 核对；先传安装包、再传清单、再清旧包，最后公网核对清单 `envelope` 与断点下载。
- 应用内更新（从 1.0.0-alpha.4 起）：客户端只认与已装应用同签名、同包名、版本号一致的安装包，换签名的版本无法应用内更新。
- 强制更新：只有旧版已无法正常使用（服务端接口不兼容、严重问题）或维护者明确要求时，才在升版本的那个提交里调高工作流的 `RELEASE_MIN_SUPPORTED`（最低可用构建号），已装版本低于它的用户会看到关不掉的更新弹窗。这个值只升不降、平时不动，不低于它的版本之间的更新都可选。
- 分批更新（人工决策见 `lib/domain/rollout.dart`）：发版默认全量。要分批就在升版本的那个提交里把工作流的 `RELEASE_ROLLOUT` 写成从发布时刻起每天一档的放量百分比，默认三天是 20,50,100（只增、最后一档 100）；清单签名载荷带上放量表，新客户端按本机算的桶号决定自动检查时提不提示，手动检查与必须更新不受限，1.0.0-alpha.16 及以前的客户端照常全量。发版后要暂停、直接全量或整版关停，在仓库外维护的灰度配置文件中加同名开关 `app_update.<渠道>.<构建号>`（暂停写当前百分比，直接全量写 100，关停写 0），再跑 `tool/rollout_publish.sh` 签名上传，客户端一小时内生效。
- 灰度开关（人工决策见 `lib/domain/rollout.dart` 文件头 11-16 那两条）：新功能、逻辑或界面要先开给一部分人时，在 `lib/domain/feature_flags.dart` 登记开关，代码里用 `Rollouts.isOn(开关)` 与 `Rollouts.param(开关, 键)` 判断；比例、时间窗、平台、渠道、版本号区间、最低等级与参数写在仓库外灰度配置文件里（格式见 `tool/rollout_config.dart` 文件头），跑 `tool/rollout_publish.sh` 签名上传；点名单个应用账号用中转的 `flag_admin`（见 `server/README.md`「灰度点名」）。
- 开发者的话不走发版：在notes目录加一个.txt（格式见notes/README.md），PR的CI由test/developer_notes_test.dart校验格式，合并到main后流水线.github/workflows/notes.yml用tool/developer_notes.dart生成并签名developer_notes.json（签名钥在relay环境的NOTES_SIGNING_KEY），验过后经relay环境的受限账号传到中转并在公网核对；也可在Actions里手动运行Notes重传当前main的内容。
- 节日（人工决策见lib/domain/festival.dart）：不预制，维护者点名哪个节日就为那一次单独做动画——在lib/page/festival下写场景、在festival_catalog.dart登记一项（编号如spring-2027，发出后不改），先在开发者选项的「节日预览」里逐帧看，再在模拟器上改系统日期走一遍真实触发（打扰时机的安静期、只播一次）；动画要随某个版本发出去，所以要赶在节日前发版。要发红包时，在服务器上用维护命令建同编号的活动、导入奖品（见server/README.md部署第6步），编号写进这一项的campaign。
- 性能比较使用同设备、同构建模式、同数据与显示设置；真机profile才能作为性能验收。字体保持实际字重、不用假粗体；裁字只按 tool/font_subset.py 的固定字符集做（《通用规范汉字表》加界面符号，用户 2026-11-10 选定），改字符集或换字体后重跑脚本、换掉 assets/fonts 与 font_packs 的文件并同步 lib/domain/font_pack.dart 的登记。

# 教务插件目录的签名与发布

- 日常发布由 huverse/superxd-edu-plugins 的 publish 环境流水线执行，维护者合并投稿后自动签名、同步中转和 GitHub Pages。机密与受限 SSH 配置步骤见适配仓库 docs/setup.md。以下本机 edu_publish.sh 路径保留作流水线不可用时的应急方式。

- 教务目录使用独立 Ed25519 私钥，保存在仓库外受保护目录（权限 `700`/`600`）。创建时用 `umask 077` 和 `openssl genpkey -algorithm ed25519`，已有文件时保留原钥。运行 `dart run tool/content_signing.dart public-key <私钥路径>` 导出公钥。受信表另含离线备用钥。
- 工具输入为配置 JSON 和本期在架的插件包目录，格式见 tool/edu_catalog.dart 文件头。publishedAt 由发布者给定，配置学校的首字母可手填，其余用本机 ICU 的 uconv 生成。复现时使用相同版本 ICU。
- 用 --previous 提供上一份签名目录，首次使用 --first。工具核对版本、包哈希、学校来源与编号、学校保留，生成 catalog.json 与内容寻址的 plugins 目录。--snapshot 可额外导出客户端 assets/edu/catalog.json；首次加入快照时同步登记 Flutter 资源。
- 发布前运行 dart run tool/content_signing.dart check-edu <目录文件>。经当次授权后，按 tool/edu_publish.sh 文件头设置 RELAY_URL 与 RELAY_TARGET，从公网取上一份、先传包再传目录并核对。这一步会改动中转发布目录。

# 供应链

- 仓库开着密钥扫描与推送保护、Dependabot 告警与安全更新、私密漏洞报告。推送被推送保护拦下时先看是不是真密钥：真的就先在服务方作废、换新，再把它从提交里去掉；确认是误报才在网页上放行。
- `main` 合并的必需检查为 `Flutter analyze and test`、`Relay server test`、`Android build` 与 `iOS build`，且分支须先与 `main` 同步。其中 PR 上 `iOS build` 的触发路径与扫描规则以 `.github/workflows/ci.yml` 的 `changes` 作业为准（[人工决策]在 `ci.yml`），仅在路径判定成功且明确无需构建时接受跳过；推 `main` 照常全跑。涉及鸿蒙或中转镜像的改动须同时核对对应工作流及健康试运行结果；CI 失败先区分代码、依赖锁与基础设施偶发，保留实际失败依据后再决定修复或有限重跑。
- 依赖自动更新：`.github/dependabot.yml` 让 Dependabot 每月 1 日检查 GitHub Actions、`server` 的 npm、根目录的 pub 与 `android` 的 Gradle（[人工决策]在文件头；QuickJS-NG 文档目录的例外见其中配置）。补丁与次版本每处合成一条 PR，主版本各自一条，新版本发布满 7 天才提；安全更新不等。这些 PR 照常等 CI、squash 合并，不自动合并。
- Dependabot 在 GitHub 上直接从 pub.dev 取包，它改出来的 pubspec.lock 本来就是 pub.dev 的来源，与「本机镜像会改写 pubspec.lock」那条规矩不冲突。在本机接着改这类 PR 时，命令照旧加 PUB_HOSTED_URL=https://pub.dev，提交前确认锁文件里只有这次升级带来的变化。
- 安卓原生：CI 的 Android build（开发包 arm64 profile 包）编安卓原生，11-19 起是必需检查（[人工决策]在 ci.yml）；它没过时在本机复现（PUB_HOSTED_URL=https://pub.dev flutter build apk --debug --flavor production --target-platform android-arm64）。插件升级与 Gradle 的 PR 启动有没有崩，在本机真显卡模拟器上跑 tool/android_smoke.sh；iOS 由 CI 的 iOS build 编。R8 只在 release 下跑，由发版流水线编，改了混淆规则先试跑发版。
- packages/superxd_qjs 与 packages/superxd_manga_native 内的改动也触发 iOS 构建与模拟器冒烟，鸿蒙工作流同样按包路径触发。Flutter analyze 单独分析两个包，核对 QuickJS 源码哈希及漫画的两份上游清单。
- 漫画原生库从固定源码包构建。包内 README.md 说明 SUPERXD_MANGA_NATIVE_CACHE_DIR、离线预填与升级步骤。更新时核对版权声明、许可正文、架构和包体差分，仓库只收清单与本项目代码，源码包留在构建缓存。
- 界面库升级前要走查：liquid_glass_widgets 不进合并的那条、单独一条 PR，它和 morphnext、flutter_slidable、lucide_icons_flutter 这类改外观的库升级后，先看基准图测试（test/golden_test.dart）过没过、差异图是否在意料之中，再在模拟器上看受影响的页面、深浅色、字号与转场，看过再合并。
- 不让 Dependabot 提的升级写进 dependabot.yml 的 ignore 并注明原因（如 permission_handler 13 要 compileSdk 37），条件满足后删掉那条。
- iOS 依赖锁定：CocoaPods 的 `ios/Podfile.lock` 与 Swift Package 的 `Package.resolved` 都提交进仓库，CI 与发版的 iOS 作业构建后核对它们没被改写，被改写或新生成就失败（[人工决策]在 `ci.yml`）。没有可用 macOS 构建环境时，改了 iOS 依赖（升降插件、改 `ios/Podfile`）后这样取新锁文件：
  1. 推送分支，等 CI 的 iOS release build 在「Check iOS lockfiles」失败（汇总项 iOS build 随之失败）。
  2. 下载这次运行的产物：gh run download <运行号> -n ios-lockfiles -D <临时目录>，里面的路径相对 ios 目录。
  3. 用 git diff --no-index 对照仓库里的旧锁文件，确认变化只来自这次改动的依赖，放回 ios 下同样的位置提交，再推一次，直到 iOS build 通过。
- 安卓第三方仓库：android/build.gradle.kts 把 JitPack 与华为、荣耀仓库限定为各自该给的组。11-19 起 Gradle 依赖校验只核对这几组（[人工决策]在 android/build.gradle.kts）：android/gradle/verification-metadata.xml 用一条反向信任规则信任其余一切，只给这几组记 SHA-256，test/legal_page_test.dart 核对两边的组一致。
  - 对不上时 Android build 失败（报告里写哪个包、哪个仓库）。OAID 或 image_cropper 升级、这几个仓库加减组时，先确认新版本来源可信，再在 android 目录重新生成：PUB_HOSTED_URL=https://pub.dev ORG_GRADLE_PROJECT_superxdSigningProperties=<仓库外的 signing.properties> ./gradlew --write-verification-metadata sha256 :app:assembleAlphaRelease -Ptarget-platform=android-arm64，看 diff 只多了这次升级的包再提交；加减组时先改信任规则那一行。Dependabot 不改这个文件，它的这类 PR 要在本机补一个提交。
- 没选全量校验（2026-11 试过）：全量生成有一千三百多个组件、六百多 KB（含 Flutter 引擎各构建模式的包与插件测试用的库），Dependabot 不改这个文件，pub 的插件升级、Gradle 的升级与每次升 Flutter（引擎包的版本跟着变）都要重新生成。Google、Maven Central 与 Flutter 的包所在仓库本身签名、不可改，按组信任；JitPack 按 GitHub 标签现编、标签能被改指，厂商仓库审核少，所以只钉这几组。
- 发布来源证明：发版流水线发 Release 之前，给各架构安卓包、iOS 未签名包和本次构建的鸿蒙未签名 `.hap` 生成 SLSA 构建来源证明（[人工决策]在 release.yml 的 github 作业）。核对：gh attestation verify SuperXD-<版本名>-arm64-v8a.apk -R huverse/SuperXD，要更严再加 --signer-workflow huverse/SuperXD/.github/workflows/release.yml --source-ref refs/heads/main；iOS 与鸿蒙包要在重新签名之前核对。它证明文件由本仓库这条流水线在哪个提交上构建，不代替安装时的签名证书核对。
- 覆盖率门槛：CI 把测试按文件分 4 片带覆盖率跑，汇总作业 Flutter analyze and test 合并四份后由 tool/coverage_check.dart 算 lib 的合计行覆盖率，低于工具里的门槛就失败。新代码带测试；门槛只在覆盖率确实涨上去后调高，不为过线调低。

# 许可与第三方

- 本项目以GPL-3.0分发。贡献的代码同样以GPL-3.0授权。
- lib/theme/curve_geometry.dart不随项目以GPL再授权（见README许可一节），不要把其他代码并入该文件。
- 新增依赖、字体或改编代码时，确认许可与GPL-3.0兼容，并更新assets/third_party_notices.txt；pub依赖的许可由构建自动收集。

# 仓库检查

`main` 受保护，必需检查与同步策略见上文「供应链」。需要新增协作者时由维护者在 GitHub 明确授权，不共享个人 token。安全问题走 GitHub 私密漏洞报告，不公开提交 Issue。
