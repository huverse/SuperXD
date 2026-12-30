import 'dart:io';

// 安装包体积预算（11-18 性能审查 P2-6：11-11 到 11-15 一周涨了约 2MB 没人看到）：CI 的 Android build 编完开发包后调用，也可手动运行：
//   flutter build apk --profile --flavor production --target-platform android-arm64
//   dart run tool/apk_size_check.dart build/app/outputs/flutter-apk/app-production-profile.apk
// 口径：就是 CI 编的那一份（arm64、profile、开发包、调试签名、不带 dart-define）的文件字节数。发版的 release 分包（去掉调试符号、正式签名）
// 比它小，两者一起涨落，这里只管趋势。预算 apkBudgetBytes = 当时这一份的大小加 apkBudgetSlack 的余量（本机与 CI 的构建差异、依赖补丁版本的正常浮动）。
// 超了就失败：有意变大（新功能、新依赖、新资源）在同一个 PR 里调高 apkBudgetBytes 并在提交信息写明原因；包体变小了顺手调低（只往下拧的棘轮，
// 同 test/code_conventions_test.dart 的字面量个数），比预算小出两倍余量以上时这里提醒一句。
// 11-18 定的初值：本机按上面的命令编出 96,891,642 字节（Flutter 3.47.2，本工作包的包体瘦身之后）加余量。CI 的机器与本机工具链路径不同、
// 未裁剪的原生库里调试信息长短会差一点，余量取 1MB（约 1%）；第一次在 CI 上跑完，以它打印的 bytes 为准校准一次。
// 11-19 电影院接入 media_kit（libmpv）调高：arm64 的 libmpv.so 约 12.4MB；它的原生库按 jar 带全部架构，这份单架构 profile 包里另夹带 armeabi-v7a 与 x86_64 两套约 36.5MB，
// 发版按架构分包时各包只带自己的那套（用户的 arm64 包实际多约 12.5MB）。
// 11-22 住理生活两轮（第一轮的 flutter_svg 与登录、券、订单约 0.92MB，第二轮的洗浴与蓝牙开关水约 0.13MB）调高：基数改成本机编出的 140,679,880 字节。
// 11-28 胖乖生活调高：同机全新编出比 main 多 1,121,969 字节（主要是易盾行为式验证码 SDK 与它要的 AndroidX 版 Glide 4.16 的 dex，加胖乖页面与两条原生通道），
// 基数改成本机编出的 142,632,653 字节。本机在同一个构建目录里反复编时增量打包会留空隙（那次量出 157MB，条目加起来只多 1.1MB），量之前先删掉旧包。
// 11-29 用户选 wxscan 补认后调高：arm64 增加 wxscan 与 TensorFlow Lite 约 5MB，图片格式解码器已关闭，识别模型不打包。
// 本机完整 production profile 包为 147,758,172 字节；补认选择见 page/qr_decode.dart 的人工决策。
// 11-30 用户选择内置远处二维码定位与小码增强模型（约 1.05MiB），基数按清除旧 APK 后的完整 profile 包更新。
// 12-02 教务插件引入自维护 superxd_qjs：同机同口径 main 基线 149,512,009 字节，引擎包 151,020,610 字节，增加 1,508,601 字节；
// 其中 arm64 libsuperxd_qjs.so 为 1,496,680 字节。两次均从清除旧 APK 的构建状态打包；保留原 1MiB 工具链浮动余量。
// 12-03 教务插件的运行时、宿主与参考插件（GPT 实测 151,872,578 字节，比引擎提交多约 0.85MB），加开发者模式插件页与选本机插件包的 file_selector
// （又多 180,828 字节）：同机同口径、清除旧 APK 与增量打包缓存后编出 152,053,406 字节，基数改成这个实测值，余量照旧。
// 12-05 升级 liquid_glass_widgets 1.22.0、引入 cryptography_flutter 原生加速并做全应用流畅度升级（[人工决策-2026-12-05 14:02:06]）：
// 同机同口径清除 build/app 后编出 152,745,522 字节（增加 692,116 字节），更新基数并保留 1MiB 工具链余量。
// 12-05 应用减重计划与流畅度二期（[人工决策-2026-12-05 20:17:06]）：升级 liquid_glass_widgets 1.25.2、按文件头分发学习通照片解码裁掉未引用的全套图像格式编解码器、
// QuickJS CMake 开启 -Os 与隐藏符号及无用段裁剪、排除网页端专属 Flutter 资源，并开启 jniLibs.useLegacyPackaging 压缩原生库：
// 同机同口径清除旧 APK 后编出 95,081,551 字节（减少 57,663,971 字节），更新棘轮基数并保留 1MiB 工具链余量。
// 12-16 SuperXD Spring 2.0.0-spring.1 新增首个 7 天限时动态开屏（视频 1.21MB + 静帧预览 157KB，档期结束后均已移除）：
// CI 同口径实测 97,001,674 字节，按实测值更新基数并保留 1MiB 工具链余量。
// 12-18 漫画原生引擎 superxd_manga_native（[人工决策-2026-12-18 17:20:23] 6C，16 个 GPL-3.0 兼容归档与多格式解码库，-Os 与无用段裁剪）：
// 清除 build/app 同口径实测 98,389,992 字节（较上轮 PR #458 CI 基线 97,023,506 字节增加 1,366,486 字节 / 1.30 MiB；
// 其中 arm64 libsuperxd_manga_native.so 原始 2,549,176 字节、APK 内 Deflate 压缩 1,359,897 字节），更新基数并保留 1MiB 工具链余量。
// 12-19 漫画模块 M1–M4 纯 Dart AOT 累计增长（零新增第三方依赖：本地书架与影子备份 M1 98,783,792 B、跨端瓦片阅读器 M2 98,993,628 B、
// 自托管连接器与独立离线下载 M3 99,236,784 B、受控 QuickJS 源/签名扩展目录/中文检索/迁源/更新日历 M4 CI 同口径实测 99,440,808 B，
// 四阶段合计较 M0-4 CI 基线 98,395,860 B 增加 1,044,948 B / 1.00 MiB，触及原 1MiB 余量 2,240 B）：按实测值更新基数并保留 1MiB 余量。
// 12-20 漫画模块 M5–M11 累计增长（零新增第三方依赖：追踪与热力图/维护 M5、WebDAV 加密同步与侧车/书单/双页 M6、过盾与原生拼图重组及液态玻璃重构 M7、
// 三端流式导入与八分区设置/PIN 锁 M8、全模块交互与视觉精修 M9、ZIP 随机定位与零黑屏多分辨率阅读引擎 M10、原生网点 Box Filter 与单手缩放/原图分享及全模块体验打磨 M11；
// 清除 build/app 同口径实测 100,402,348 B，较 M4 基线增加 961,540 B / 0.92 MiB，仅余 87 KiB 即将触及原上限）：按实测值更新基数并保留 1MiB 余量。
// 12-23 动漫模式 A0–A7 累计增长（零新增第三方依赖：双模式外壳与 anime.db PR #507、纯 Dart XPath/Kazumi Level 10/弹幕字幕/三端原生嗅探桥/双轨扩展/离线队列/SyncPlay/Bangumi 与 WebDAV 同步 PR #509、
// 超级播放器与 10 份 MIT Anime4K GLSL 着色器 809,314 B 原始资产及五栏液态玻璃全链路界面 PR #510；CI 同口径实测 102,829,475 B / 98.07 MiB，较漫画 M11 基线增加 2,427,127 B / 2.31 MiB）：
// 按实测值更新基数并保留 1MiB 工具链余量。
// 12-24 累计功能与圣诞特别资源增长（零新增第三方依赖：罗曼望远镜实时着色器开屏《初光》与原创新形象、动漫模式 Wave 2 重构 #529、漫画放宽与并行下载 #531、
// 本轮全应用减负/Kazumi 生态商店与跨帧嗅探/学习通 Wave A 协议同步/圣诞特别版五密度自适应图标 #535；CI 同口径实测 103,965,569 B / 99.15 MiB，较 12-23 A0–A7 基线增加 1,136,094 B / 1.08 MiB）：
// 按 CI 实测值更新基数并保留 1MiB 工具链余量。
// 12-30 漫画与动漫八区重塑累计纯 Dart AOT 增长（零新增第三方依赖：M1 活动流/五栏/模式条/密码锁 #545、M2-A 统一线路中心与大陆镜像 #546、M2-B 全局搜源/零写入迁移/自托管编辑/扩展治理 #547、
// A1 播放器人体工学重塑与移除智感握姿 #548、M3 书架/详情/分类/导入/书单 DB v15 #549、M4 阅读器重塑与千章双向目录/折痕分屏 #550；
// PR #550 CI 同口径实测 105,029,825 B / 100.16 MiB，较 12-24 基线增加 1,064,256 B / 1.01 MiB，触及原 1MiB 余量 15,680 B）：
// 按 CI 实测值更新基数并保留 1MiB 工具链余量。
const apkBudgetBytes = 105029825 + apkBudgetSlack;
const apkBudgetSlack = 1024 * 1024;

void main(List<String> args) {
  if (args.length != 1) {
    stderr.writeln('[ApkSize] failed reason=usage hint="dart run tool/apk_size_check.dart <apk>"');
    exitCode = 2;
    return;
  }
  final apk = File(args.single);
  if (!apk.existsSync()) {
    stderr.writeln('[ApkSize] failed reason=missing_apk path=${args.single}');
    exitCode = 2;
    return;
  }
  final bytes = apk.lengthSync();
  String mb(int value) => (value / 1024 / 1024).toStringAsFixed(2);
  stdout.writeln('[ApkSize] bytes=$bytes mb=${mb(bytes)} budget=$apkBudgetBytes budgetMb=${mb(apkBudgetBytes)}');
  if (bytes > apkBudgetBytes) {
    stderr.writeln('[ApkSize] failed reason=over_budget over=${bytes - apkBudgetBytes} hint="有意变大就在同一个 PR 里调高 tool/apk_size_check.dart 的 apkBudgetBytes 并写明原因"');
    exitCode = 1;
  } else if (apkBudgetBytes - bytes > 2 * apkBudgetSlack) {
    stdout.writeln('[ApkSize] note=shrunk under=${apkBudgetBytes - bytes} hint="包体变小了，可以把 apkBudgetBytes 调低到 ${bytes + apkBudgetSlack}"');
  }
}
