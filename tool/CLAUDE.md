# 动漫工具和鸿蒙回归

- 通用工具与平台命令见仓库根 CLAUDE.md。anime_runner.dart 回放规则样本，anime_plugin_pack.dart 打包，anime_catalog.dart 生成签名目录。回归见 anime_source_toolchain_test.dart。
- 首签和续签按输出目录独占常驻 .catalog.lock，在锁内复核旧信封并原子替换 catalog.json。
- 在仓库根目录对 tool/ohos/test_*.mjs 逐份运行 node --test。使用本机 SDK 核对版本和类型，模拟测试不能替代真机编译和系统交互。
- test_anime_media.mjs 检查纹理、首帧、超分告警与终止错误的配对、重建期间的播放意图、降级和释放。test_anime_cast.mjs 检查投屏会话隔离、重选时切集解除静音、离线成品替换和故障租约回收。
- test_anime_widget.mjs 与 test_schedule.mjs 检查卡片登记、点名到期后的原生快照、尺寸和排程。深链与离线导出见 test_manga_oauth.mjs、test_toolbox_files.mjs。
