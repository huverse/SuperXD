import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';

import 'package:superxd/edu/builtin_schools.dart';
import 'package:superxd/local/legal_notice_memory.dart';
import 'package:superxd/page/legal_page.dart';
import 'package:superxd/social/social_spaces.dart';
import 'package:superxd/theme/campus_theme.dart';
import 'package:superxd/theme/campus_transitions.dart';
import 'package:superxd/theme/native_glass.dart';

import 'form_layout_support.dart';
import 'text_fit_support.dart';

void main() {
  test('修订 27 仅推进已读记录，保留首次同意版本', () async {
    expect(legalUpdated, '2026 年 12 月 30 日');
    expect(legalRevision, 27);
    final memory = LegalNoticeMemory.memory(agreedRevision: 26, seenRevision: 26);
    addTearDown(memory.dispose);
    memory.check(legalRevision);
    expect(memory.takePending(), (revision: 27, consent: false));
    await memory.markSeen(legalRevision);
    memory.check(legalRevision);
    expect(memory.takePending(), isNull);
    expect((memory.agreedRevision, memory.seenRevision), (26, 27));
  });

  testWidgets('首次同意页系统返回直接请求退出，系统未退出时未同意仍不能进入应用', (tester) async {
    var exits = 0;
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
      if (call.method == 'SystemNavigator.pop') exits++;
      return null;
    });
    addTearDown(() => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(SystemChannels.platform, null));
    await tester.pumpWidget(MaterialApp(theme: campusTheme(), home: const Scaffold()));
    final accepted = askLegalConsent(tester.element(find.byType(Scaffold)));
    await tester.pumpAndSettle();
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(exits, 1);
    expect(find.text('用户协议与隐私政策'), findsOneWidget);
    expect(find.text('需要你的同意'), findsNothing);
    await tester.tap(find.text('同意'));
    await tester.pumpAndSettle();
    expect(await accepted, isTrue);
    expect(exits, 1);
  });

  testWidgets('窄屏大字号下两份协议的更新日期不留孤字', (tester) async {
    await loadCampusFonts(tester);
    await tester.binding.setSurfaceSize(const Size(360, 800));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    for (final privacy in [false, true]) {
      for (final scale in [1.0, 1.3, 1.35, 1.5, 2.0]) {
        await tester.pumpWidget(MaterialApp(
          theme: campusTheme(),
          builder: (context, child) => MediaQuery(
            data: MediaQuery.of(context).copyWith(textScaler: TextScaler.linear(scale)),
            child: child!,
          ),
          home: LegalPage(privacy: privacy),
        ));
        await tester.pumpAndSettle();
        const expected = '更新日期：$legalUpdated';
        final date = tester.renderObject<RenderParagraph>(find.textContaining('更新日期'));
        expect(date.text.toPlainText().replaceAll('\u00a0', ' '), expected);
        expect(find.bySemanticsLabel(RegExp(RegExp.escape(expected))), findsOneWidget);
        for (final unit in RegExp(r'\d+ [年月日]').allMatches(expected)) {
          final boxes = date.getBoxesForSelection(TextSelection(baseOffset: unit.start, extentOffset: unit.end));
          expect(boxes.map((box) => box.top).toSet(), hasLength(1), reason: '${unit[0]}，字号 $scale');
        }
        expect(scanTexts(tester).where((issue) => issue.text.startsWith('更新日期')), isEmpty, reason: '字号 $scale');
      }
    }
  });

  testWidgets('鸿蒙长文只在进场时拆分绘制，滚动新段沿用整段且不重排首屏', (tester) async {
    debugCampusOhosOverride = true;
    addTearDown(() => debugCampusOhosOverride = null);
    final nav = GlobalKey<NavigatorState>();
    await tester.pumpWidget(MaterialApp(theme: campusTheme(), navigatorKey: nav, home: const SizedBox()));
    unawaited(nav.currentState!.push(CampusPageRoute<void>(builder: (_) => const LegalPage(privacy: false))));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 60));
    final intro = find.textContaining('本协议是你');
    final first = tester.widget<Text>(intro);
    expect((first.textSpan! as TextSpan).children!.length, greaterThan(2));
    await tester.pumpAndSettle();
    expect(tester.widget<Text>(intro), same(first));
    final later = find.textContaining('用完记得关水');
    expect(later, findsNothing);
    await tester.scrollUntilVisible(later, 320, scrollable: find.byType(Scrollable).first);
    await tester.pumpAndSettle();
    final paragraph = tester.widget<Text>(later);
    expect((paragraph.textSpan as TextSpan?)?.children?.length ?? 1, lessThanOrEqualTo(2));
  });

  testWidgets('隐私政策按摘要、正文、三份清单和平台差异依次展示，可滚动核对数据去向、权限与用户权利', (tester) async {
    await tester.pumpWidget(
      MaterialApp(theme: campusTheme(), home: const LegalPage(privacy: true)),
    );
    await tester.pumpAndSettle();
    expect(find.text('隐私政策'), findsOneWidget);
    expect(find.textContaining('更新日期'), findsOneWidget);
    expect(find.text('摘要'), findsOneWidget);
    expect(find.textContaining('开发者收不到'), findsOneWidget);
    expect(find.textContaining('HTTP 明文'), findsWidgets);
    final scrollable = find.byType(Scrollable).first;
    // 按文档顺序往下滚。正文按段落懒加载，同一小节滚到后面时节标题已移出视口，因此每个节标题只定位一次。
    String? lastTitle;
    for (final (title, fragment) in [
      ('一、处理者与服务器', '你同意本政策之前，应用不会自动联网'),
      ('一、处理者与服务器', '服务器能看到你的 IP 地址，只用来限流'),
      ('二、教务账号、课表与成绩', '教务系统是 HTTP 明文连接时'),
      ('二、教务账号、课表与成绩', '打开「教学评价」联网读取轮次与课程、读写评价表'),
      ('二、教务账号、课表与成绩', '评教提交与暂存不会自动重发'),
      ('二、教务账号、课表与成绩', '教学评价的评分、问卷答案与评语只直连所选学校教务系统提交或校端暂存（内置山东现代学院为 HTTP 明文传输），不保存在本机'),
      ('二、教务账号、课表与成绩', '可访问的地址和可读的 Cookie 见插件详情'),
      ('二、教务账号、课表与成绩', '可以从文件安装未经审核的插件'),
      // 11-15 应用账号改为自己的账号体系（人工决策见 domain/app_account.dart）：服务器只存哈希、不提供人工找回，都要写明。
      ('三、应用账号', '服务器只保存它们的不可逆哈希'),
      ('三、应用账号', '开发者不提供人工找回'),
      ('三、应用账号', '查出大致属地（不保存 IP）'),
      // 11-14 私信跟着应用账号（人工决策见 social/social_service.dart）：服务器能看出账号之间的好友关系、换手机时公钥由服务器转交，都要写明。
      ('四、私信', '番单和一起看邀请在手机上加密后经中转服务器转交'),
      ('四、私信', '所以服务器知道哪些应用账号互为好友'),
      ('四、私信', '新手机的好友名单和公钥由服务器给出'),
      ('六、百宝箱：视频解析', '自动模式把作品链接同时发给已启用的来源'),
      ('七、百宝箱：学习通签到', '本机不存签到记录和群消息'),
      ('七、百宝箱：学习通签到', '打开位置签到时申请定位权限（仅使用期间）'),
      ('七、百宝箱：学习通签到', '在本机换算，不发给高德'),
      ('七（续）、百宝箱：学习通请假', '命名空间 superxd_leave'),
      ('七（续）、百宝箱：学习通请假', '仅抓取 8 项学籍与辅导员基础信息'),
      ('七（续）、百宝箱：学习通请假', 'toolbox/leave_state.json'),
      ('八、百宝箱：快递（拼多多）', '会让你其他设备上的拼多多下线'),
      ('八、百宝箱：快递（拼多多）', '身份码是取件凭证，不写入文件，也不进日志'),
      ('八、百宝箱：快递（拼多多）', '直接显示身份码的设置随会话存在系统安全存储'),
      ('九、百宝箱：电影院', '按片源规则把片名或影片编号发给片源站'),
      ('九、百宝箱：电影院', '片名和你的 IP 地址会传到境外'),
      ('九、百宝箱：电影院', '视频本身由播放器直接从第三方服务器取，不经开发者的服务器'),
      ('十、百宝箱：生活', '手机号和密码存在系统安全存储，会话过期时用来自动重新登录'),
      ('十、百宝箱：生活', '余额、券和订单只在页面上显示，不保存'),
      ('十、百宝箱：生活', '开水前可预先连接，20 秒没用就断开'),
      ('十、百宝箱：生活', '付款信息开发者拿不到'),
      ('十、百宝箱：生活', '手机号和短信验证码直接发给胖乖生活（userapi.qiekj.com）'),
      ('十、百宝箱：生活', '找附近门店时把手机位置发给胖乖。打开可用设备时按已有权限预读位置，下单时提交位置'),
      ('十、百宝箱：生活', '扫码打开设备后定位失败，可留空经纬度提交订单'),
      ('十、百宝箱：生活', '水卡的充值档位从胖乖的合作方 apwork.cn 读取'),
      ('十（续）、百宝箱：实验室 › 手写文档', '终态后 30 分钟自动清理'),
      ('十（续）、百宝箱：实验室 › 手写文档', '使用 HTTP 时，文档和访问令牌都会明文传输'),
      ('十（三）、百宝箱：漫画', '核对签名并确认公钥指纹后固定公钥'),
      ('十（三）、百宝箱：漫画', '只把白名单域名会话 Cookie 与 User-Agent 存进系统安全存储'),
      ('十（三）、百宝箱：漫画', '服务器仅见文件大小、时间、摘要、书目和章节数量及密钥指纹'),
      ('十（三）、百宝箱：漫画', '保留外部目录和已导出的文件'),
      ('十（四）、百宝箱：电影院 › 动漫模式', '「推荐」和「时间表」会自动从 Bangumi 加载资料'),
      ('十（四）、百宝箱：电影院 › 动漫模式', '公共目录镜像'),
      ('十（四）、百宝箱：电影院 › 动漫模式', '内置镜像 api.bgmapi.com'),
      ('十（四）、百宝箱：电影院 › 动漫模式', '不带账号授权'),
      ('十（四）、百宝箱：电影院 › 动漫模式', '向允许使用的目录和封面线路请求公开样本'),
      ('十（四）、百宝箱：电影院 › 动漫模式', '测速不带凭据'),
      ('十（四）、百宝箱：电影院 › 动漫模式', '浏览、测速和后台追番检查都不用镜像或中继'),
      ('十（四）、百宝箱：电影院 › 动漫模式', '动漫的「封面大陆中继」默认关闭，与漫画分开确认'),
      ('十（四）、百宝箱：电影院 › 动漫模式', 'wsrv.nl 可收到你的 IP 地址和公开图片路径'),
      ('十（四）、百宝箱：电影院 › 动漫模式', '移除含定位信息的 EXIF 等元数据'),
      ('十（四）、百宝箱：电影院 › 动漫模式', 'JPEG 缩略图发给 trace.moe'),
      ('十（四）、百宝箱：电影院 › 动漫模式', '公网图片链接连同参数一起发给它'),
      ('十（四）、百宝箱：电影院 › 动漫模式', '未签名的 Kazumi JSON 规则'),
      ('十（四）、百宝箱：电影院 › 动漫模式', '签名的 .sxdanime 扩展'),
      ('十（四）、百宝箱：电影院 › 动漫模式', '扩展扩大权限时会再次询问'),
      ('十（四）、百宝箱：电影院 › 动漫模式', '安卓、iOS 和鸿蒙按需在前台用隔离的无痕网页解析媒体'),
      ('十（四）、百宝箱：电影院 › 动漫模式', '播放器经本机受控代理取流'),
      ('十（四）、百宝箱：电影院 › 动漫模式', '弹弹play 的版本可向它发送番名查找分集'),
      ('十（四）、百宝箱：电影院 › 动漫模式', '发送 Bangumi 条目编号匹配分集'),
      ('十（四）、百宝箱：电影院 › 动漫模式', '单集离线 MP4 的只读权限'),
      ('十（四）、百宝箱：电影院 › 动漫模式', '通过 TLS 加密连接你填写的 SyncPlay 服务器'),
      ('十（四）、百宝箱：电影院 › 动漫模式', '服务器和同房成员能看到昵称'),
      ('十（四）、百宝箱：电影院 › 动漫模式', '番单卡片含番名、追番状态、已看和总集数'),
      ('十（四）、百宝箱：电影院 › 动漫模式', '邀请卡片含服务器地址与端口'),
      ('十（四）、百宝箱：电影院 › 动漫模式', '个人访问令牌绑定 Bangumi'),
      ('十（四）、百宝箱：电影院 › 动漫模式', '开启自动回写后，完播会按分集编号标为已看'),
      ('十（四）、百宝箱：电影院 › 动漫模式', '后台追番更新提醒默认关闭'),
      ('十（四）、百宝箱：电影院 › 动漫模式', '向 Bangumi 或镜像查询分集和播出时间'),
      ('十（四）、百宝箱：电影院 › 动漫模式', 'WebDAV 服务器发送登录凭据'),
      ('十（四）、百宝箱：电影院 › 动漫模式', '追番、进度、删除标记'),
      ('十（四）、百宝箱：电影院 › 动漫模式', '在本机加密后上传，不含视频、登录凭据和密钥'),
      ('十（四）、百宝箱：电影院 › 动漫模式', '单独允许局域网 HTTP 时，账号和密码会明文传输'),
      ('十（四）、百宝箱：电影院 › 动漫模式', 'toolbox/anime/anime.db'),
      ('十（四）、百宝箱：电影院 › 动漫模式', '线路选择、镜像地址和封面中继授权只存在本机'),
      ('十（四）、百宝箱：电影院 › 动漫模式', '三组独立的系统安全存储'),
      ('十（四）、百宝箱：电影院 › 动漫模式', '动漫库、离线下载、凭据和密钥均排除出系统备份和换机迁移'),
      ('十（四）、百宝箱：电影院 › 动漫模式', '无痕模式不记新的搜索和观看历史'),
      ('十（四）、百宝箱：电影院 › 动漫模式', '保留普通影院数据、已导出的文件和服务器上的数据'),
      ('十一、更新、开发者的话与匿名回报', '只发构建渠道和处理器架构'),
      ('十一、更新、开发者的话与匿名回报', '不带账号、设备编号和错误内容'),
      ('十二、节日活动与红包', '要登录建立满 7 天的应用账号'),
      ('十二、节日活动与红包', '同一个应用账号同一次活动只抽一次，换手机、重装后重新登录都不能再抽'),
      ('十三、本机存储、日志与诊断包', '本机留一份约 1MB 的错误记录'),
      ('十三、本机存储、日志与诊断包', '只在你点「导出日志」时存到 Download/SuperXD'),
      ('十三、本机存储、日志与诊断包', '只有你点「上传诊断包」并确认后才发送'),
      ('十四、你的选择与权利', '这时应用账号、经服务器的私信、挑战与积分、解锁和节日抽奖都不联网'),
      ('十四、你的选择与权利', '「仅本机」不影响教务插件和第三方工具'),
      ('十四、你的选择与权利', '追踪和 WebDAV 同步仍按各自的设置联网'),
      ('十四、你的选择与权利', '撤回同意'),
      ('十五、未成年人', '未满 14 周岁'),
      ('十六、政策更新与联系方式', '在「关于」查看最新全文和更新日期'),
      ('十六、政策更新与联系方式', '私下联系开发者：QQ 209320162，邮箱 vbhcchhvvvhh@gmail.com'),
      ('附录一 第三方 SDK 与服务', '当前位置由手机系统定位提供、不经高德'),
      ('附录一 第三方 SDK 与服务', 'https://lbs.amap.com/pages/privacy/'),
      ('附录一 第三方 SDK 与服务', 'zxing-cpp（开源，经 flutter_zxing 集成）'),
      ('附录一 第三方 SDK 与服务', '在本机识别、不联网'),
      ('附录一 第三方 SDK 与服务', 'com.hihonor.mcs:ads-identifier'),
      ('附录一 第三方 SDK 与服务', '本应用不申请电话权限，IMEI、IMSI 这类它拿不到'),
      ('附录一 第三方 SDK 与服务', 'https://opendocs.alipay.com/common/02kiq3'),
      ('附录一 第三方 SDK 与服务', '网易易盾行为式验证码（杭州网易智企科技有限公司'),
      ('附录一 第三方 SDK 与服务', '本应用关掉了它的崩溃与日志上报'),
      ('附录一 第三方 SDK 与服务', '拼多多（pinduoduo.com、yangkeduo.com）'),
      ('附录一 第三方 SDK 与服务', '胖乖生活（qiekj.com）和它的饮水机合作方 apwork.cn'),
      ('附录一 第三方 SDK 与服务', '手写文档服务（开发者自建的 Panache 开源服务'),
      ('附录一 第三方 SDK 与服务', '第三方签名扩展仓库及已授权的公网 HTTPS 图源'),
      ('附录一 第三方 SDK 与服务', 'testingcf.jsdelivr.net、cdn.jsdelivr.net'),
      ('附录一 第三方 SDK 与服务', 'Bangumi（bgm.tv、api.bgm.tv、next.bgm.tv）'),
      ('附录一 第三方 SDK 与服务', '官方图床 lain.bgm.tv、公共目录镜像（api.bgmapi.com'),
      ('附录一 第三方 SDK 与服务', '动漫封面中继 wsrv.nl'),
      ('附录一 第三方 SDK 与服务', 'trace.moe（api.trace.moe）、弹弹play（api.dandanplay.net）'),
      ('附录一 第三方 SDK 与服务', 'SyncPlay 和 WebDAV 服务器'),
      ('附录二 系统权限', '相机：扫码（加好友、签到二维码、代签码、住理生活和胖乖生活的设备码）'),
      ('附录二 系统权限', '位置：学习通位置签到、胖乖生活找附近门店、打开设备和下单，仅使用期间按需读取'),
      ('附录二 系统权限', '安卓 11 上扫描蓝牙'),
      ('附录二 系统权限', '追番通知只显示更新数量'),
      ('附录二 系统权限', 'Wi-Fi 状态与厂商标识服务'),
      ('附录二 系统权限', '包括以图搜番的图片'),
      ('附录三 保存期限', '课表：每学期最多 100 个历史版本'),
      ('附录三 保存期限', '教学评价轮次、课程、评分、问卷答案与评语仅保留在当次内存会话，退出页面即释放，不写本机库'),
      ('附录三 保存期限', '最多保留 100 组待处理下载'),
      ('附录三 保存期限', '开发者模式日志 7 天、20MB'),
      ('附录三 保存期限', '读图页缓存（默认上限 128MB、7 天自动清理）'),
      ('附录三 保存期限', '搜索历史保留最近 100 条，观看进度按集更新，离线下载默认上限 8 GiB'),
      ('附录三 保存期限', '追番与历史单删标记共保留最近 10000 条'),
      ('附录三 保存期限', 'SyncPlay 房间聊天只在本次会话内保留最近 100 条'),
      ('附录三 保存期限', '共用图片缓存最多 128 MB、1200 个文件，单张最多 10 MB'),
      ('附录三 保存期限', '注销应用账号不提前删除抽签结果'),
      ('附录三 保存期限', '诊断包 30 天后删除'),
      ('附录三 保存期限', '手写文档服务：任务元数据与渲染成品在结束后 30 分钟自动删除'),
      ('附录四 iOS 版的不同之处', '播放器截图存入系统相册'),
      ('附录四 iOS 版的不同之处', '离线视频、弹幕、字幕和加密备份都导出到上述「文件」目录'),
      ('附录四 iOS 版的不同之处', '不持久保存网站数据的 WKWebView'),
      ('附录四 iOS 版的不同之处', '动漫追踪授权、同步凭据与密钥在钥匙串中分开保存'),
      ('附录五 原生鸿蒙版的不同之处', '卓易通'),
      ('附录五 原生鸿蒙版的不同之处', '系统下载目录'),
      ('附录五 原生鸿蒙版的不同之处', '@yidun/captcha'),
      ('附录五 原生鸿蒙版的不同之处', '关闭原生异常统计和调试日志'),
      ('附录五 原生鸿蒙版的不同之处', 'STORE_PERSISTENT_DATA'),
      ('附录五 原生鸿蒙版的不同之处', '握姿'),
      ('附录五 原生鸿蒙版的不同之处', '漫画续读卡片：开启后在本机桌面展示最近阅读书名、进度与封面'),
      ('附录五 原生鸿蒙版的不同之处', '追番桌面卡片：可在本机桌面展示最近续播的番名、集数、进度和本周播出安排'),
      ('附录五 原生鸿蒙版的不同之处', '网页解析使用无痕 ArkWeb'),
      ('附录五 原生鸿蒙版的不同之处', '应用直接向小艺提供课名、时间和地点'),
      ('附录五 原生鸿蒙版的不同之处', '接收时核对签名和接收人'),
    ]) {
      if (title != lastTitle) {
        await tester.scrollUntilVisible(find.text(title), 300, scrollable: scrollable);
        lastTitle = title;
      }
      try {
        await tester.scrollUntilVisible(find.textContaining(fragment), 300, scrollable: scrollable);
      } on StateError {
        fail('在「$title」未滚动到「$fragment」');
      }
      await tester.pumpAndSettle();
      expect(find.textContaining(fragment), findsOneWidget);
    }
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('用户协议窄屏大字深浅色可读，写明非官方、开源许可、私信规范、百宝箱各工具与应用更新', (tester) async {
    await tester.binding.setSurfaceSize(const Size(320, 640));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    for (final theme in [ThemeData.light(), ThemeData.dark()]) {
      await tester.pumpWidget(
        MaterialApp(
          theme: theme,
          builder: (context, child) => MediaQuery(
            data: MediaQuery.of(context)
                .copyWith(textScaler: const TextScaler.linear(1.4)),
            child: child!,
          ),
          home: const LegalPage(privacy: false),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('用户协议'), findsOneWidget);
      final scrollable = find.byType(Scrollable).first;
      for (final (title, fragments) in [
        ('一、SuperXD 是什么', ['电影院可切换普通模式和动漫模式', '不是学校官方应用']),
        ('二、开源许可', ['GNU GPL v3.0']),
        ('四、私信', ['番单和一起看邀请卡片', '开发者无法查看']),
        ('五、百宝箱', ['开发者不提供、不存放任何影视内容', '只在授权范围内观看、下载、导出或投屏', '遵守拼多多的服务条款', '遵守住理生活的服务条款', 'Panache 开源服务渲染手写页面', '开发者不提供、不托管、不审查任何漫画内容或第三方图源']),
        ('六、应用更新', ['可能要求先更新再继续使用']),
        ('七、节日活动与红包', ['不是商业抽奖', '每个应用账号每次活动只能抽一次']),
      ]) {
        await tester.scrollUntilVisible(find.text(title), 300, scrollable: scrollable);
        for (final fragment in fragments) {
          await tester.scrollUntilVisible(find.textContaining(fragment), 300, scrollable: scrollable);
          expect(find.textContaining(fragment), findsOneWidget);
        }
      }
      expect(find.textContaining('待替换'), findsNothing);
      expect(tester.takeException(), isNull);
      // 换主题前卸载，否则复用的列表停在上一轮的滚动位置。
      await tester.pumpWidget(const SizedBox());
    }
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('未登录路由可以打开两个告知页面并返回', (tester) async {
    final router = GoRouter(
      initialLocation: '/',
      routes: [
        GoRoute(
          path: '/',
          builder: (context, state) => Scaffold(
            body: Column(
              children: [
                TextButton(
                  onPressed: () => context.push('/legal/service'),
                  child: const Text('查看内测说明'),
                ),
                TextButton(
                  onPressed: () => context.push('/legal/privacy'),
                  child: const Text('查看数据说明'),
                ),
              ],
            ),
          ),
        ),
        GoRoute(
          path: '/legal/:kind',
          builder: (_, state) =>
              LegalPage(privacy: state.pathParameters['kind'] == 'privacy'),
        ),
      ],
    );
    await tester.pumpWidget(
      MaterialApp.router(theme: campusTheme(), routerConfig: router),
    );
    await tester.pumpAndSettle();
    for (final label in ['查看内测说明', '查看数据说明']) {
      await tester.tap(find.text(label));
      await tester.pumpAndSettle();
      expect(find.byType(LegalPage), findsOneWidget);
      await tester.tap(find.byTooltip('返回'));
      await tester.pumpAndSettle();
      expect(find.text(label), findsOneWidget);
    }
    await tester.pumpWidget(const SizedBox());
    router.dispose();
  });

  test('协议的同意与已读记录：写进文件、重开还在，alpha.4 只记了已读的仍要同意，坏文件当没同意过', () async {
    final directory = await Directory.systemTemp.createTemp('legal_notice');
    addTearDown(() => directory.delete(recursive: true));
    final file = File('${directory.path}/legal_notice.json');
    final memory = await LegalNoticeMemory.open(file);
    expect(memory.agreedRevision, isNull);
    var agreed = false;
    unawaited(memory.agreed.then((_) => agreed = true));
    await memory.markAgreed(legalRevision);
    await Future<void>.delayed(Duration.zero);
    expect(agreed, isTrue);
    final reopened = await LegalNoticeMemory.open(file);
    expect((reopened.agreedRevision, reopened.seenRevision), (legalRevision, legalRevision));
    expect(File('${file.path}.tmp').existsSync(), isFalse);
    await file.writeAsString('{"seenRevision":$legalRevision}');
    final older = await LegalNoticeMemory.open(file);
    expect((older.agreedRevision, older.seenRevision), (null, legalRevision));
    older.check(legalRevision);
    expect(older.takePending(), (revision: legalRevision, consent: true));
    await file.writeAsString('{坏');
    expect((await LegalNoticeMemory.open(file)).agreedRevision, isNull);
  });

  test('Alpha版本、并装、默认开发与非debug发布配置一致', () {
    final pubspec = File('pubspec.yaml').readAsStringSync();
    final gradle = File('android/app/build.gradle.kts').readAsStringSync();
    expect(pubspec, contains('version: 2.0.0-spring.2+20002'));
    expect(pubspec, contains('default-flavor: production'));
    expect(gradle, contains('applicationIdSuffix = ".alpha"'));
    expect(gradle, contains('Release signing is required'));
    expect(
      gradle,
      isNot(contains('signingConfig = signingConfigs.getByName("debug")')),
    );
    expect(
      File('android/gradle.properties').readAsStringSync(),
      contains('force-version-code-ignoring-abi=true'),
    );
  });

  // 隐私政策写明记住账号的凭据、私信密钥与学习通密码不随系统备份与换机迁移：安全存储的每个命名空间（数据与密钥两份）都要在两份规则里排除。
  test('安全存储的每个命名空间与本机日志都排除出系统备份与换机迁移', () {
    final namespaces = {
      for (final file in Directory('lib').listSync(recursive: true).whereType<File>().where((file) => file.path.endsWith('.dart')))
        for (final match in RegExp(r"storageNamespace: '(\w+)'").allMatches(file.readAsStringSync())) match.group(1)!,
    };
    expect(namespaces, containsAll([
      'superxd_credentials', 'superxd_social', 'superxd_chaoxing', 'superxd_pdd', 'superxd_account',
      'superxd_zhuli', 'superxd_pangguai', 'superxd_panache', 'superxd_manga_remote', 'superxd_manga_source',
      'superxd_manga_tracker', 'superxd_manga_sync', 'superxd_manga_keys',
      'superxd_anime_tracker', 'superxd_anime_sync', 'superxd_anime_keys',
    ]));
    final backup = File('android/app/src/main/res/xml/backup_rules.xml').readAsStringSync();
    final extraction = File('android/app/src/main/res/xml/data_extraction_rules.xml').readAsStringSync();
    final sections = {
      for (final tag in ['cloud-backup', 'device-transfer'])
        tag: RegExp('<$tag\\b[^>]*>(.*?)</$tag>', dotAll: true).firstMatch(extraction)!.group(1)!,
    };
    for (final namespace in namespaces) {
      for (final prefs in ['$namespace.xml', 'FlutterSecureKeyStorage:$namespace.xml']) {
        final rule = '<exclude domain="sharedpref" path="$prefs" />';
        expect(backup, contains(rule), reason: 'backup_rules 漏了 $prefs');
        for (final section in sections.entries) {
          expect(rule.allMatches(section.value).length, 1, reason: '${section.key} 应排除一次 $prefs');
        }
      }
    }
    // 本机诊断日志、开发者设置、教务插件与百宝箱（含漫画与动漫工作区）同样排除出系统备份与换机迁移。
    for (final rule in [
      '<exclude domain="external" path="logs/" />',
      '<exclude domain="file" path="logs/" />',
      '<exclude domain="file" path="developer.json" />',
      '<exclude domain="file" path="edu_plugins/" />',
      '<exclude domain="file" path="toolbox/" />',
      '<exclude domain="root" path="databases/toolbox/anime/" />',
    ]) {
      expect(backup, contains(rule));
      expect(rule.allMatches(extraction).length, 2, reason: 'data_extraction_rules 的云备份与换机迁移都要有 $rule');
    }
  });

  // iOS 没有备份规则文件：钥匙串每个命名空间单独的服务名（deleteAll 只清自己）、仅本机级别；安卓排除的目录在组合根逐个标记排除，日志与开发者设置放进 device_only。
  test('iOS 上同样排除安全存储、百宝箱、下载记录、本机日志与私信库', () {
    final sources = [
      for (final file in Directory('lib').listSync(recursive: true).whereType<File>().where((file) => file.path.endsWith('.dart'))) file.readAsStringSync(),
    ];
    final namespaces = {for (final source in sources) for (final match in RegExp(r"storageNamespace: '(\w+)'").allMatches(source)) match.group(1)!};
    for (final namespace in namespaces) {
      expect(sources.join('\n'), contains("IOSOptions(accountName: '$namespace', accessibility: KeychainAccessibility.first_unlock_this_device)"), reason: '$namespace 在 iOS 上要单独的服务名与仅本机级别');
    }
    final extraction = File('android/app/src/main/res/xml/data_extraction_rules.xml').readAsStringSync();
    final main = File('lib/main.dart').readAsStringSync();
    final excluded = RegExp(r'excludeFromBackup\(([\s\S]*?)\)\);').firstMatch(main)!.group(1)!;
    for (final match in RegExp(r'<exclude domain="file" path="(\w+)/" />').allMatches(extraction)) {
      final folder = match.group(1)!;
      if (folder == 'logs') continue;
      expect(excluded, contains("'$folder'"), reason: 'iOS 漏了排除 $folder');
    }
    expect(excluded, contains('deviceOnly'));
    expect(excluded, contains("Directory(path.join(support.path, 'toolbox', 'anime'))"));
    expect(main, contains("File(path.join(deviceOnly.path, 'developer.json'))"));
    expect(main, contains("Directory(path.join((external ?? deviceOnly).path, 'logs'))"));
    // 私信库：第一个应用账号沿用的 social.db 与其余账号的 social 文件夹（social/social_spaces.dart），安卓两份规则与 iOS 都排除。
    expect(excluded, contains('File(path.join(socialDirectory, SocialSpaces.legacyDatabase))'));
    expect(excluded, contains('Directory(path.join(socialDirectory, SocialSpaces.accountFolder))'));
    expect(SocialSpaces.legacyDatabase, 'social.db');
    expect(SocialSpaces.accountFolder, 'social');
    for (final rules in [File('android/app/src/main/res/xml/backup_rules.xml').readAsStringSync(), extraction]) {
      expect(rules, allOf(contains('<exclude domain="database" path="social.db" />'), contains('<exclude domain="root" path="databases/social/" />')));
      // database 与 sharedpref 域只能写文件名，写子目录 release 包的 lint 直接报致命错误（CI 不打 release 包，11-14 漏进过 main），文件夹按 root 域写。
      expect(RegExp(r'domain="(?:database|sharedpref)" path="[^"]*/').hasMatch(rules), isFalse);
    }
    expect(File('ios/Runner/AppDelegate.swift').readAsStringSync(), contains('DeviceOnlyData.claimKeychain()'));
  });

  // HarmonyOS 应用级沙箱目录（ApplicationContext）：插件与 sqflite/preferences 均落在 /data/storage/el2/base 与 /data/storage/el2/database，
  // 而非模块级 haps/entry；backup_config.json 与 SuperXdBackupExtension 必须覆盖全部应用级敏感路径并消费动态 exclude 列表；
  // 安全存储覆写层与原生 HUKS 插件必须按命名空间隔离凭据与密钥，杜绝跨模块覆盖与 deleteAll 误清。
  test('HarmonyOS 排除应用级敏感路径、消费动态排除列表，并按命名空间隔离安全存储', () {
    final backupConfig = jsonDecode(File('ohos/entry/src/main/resources/base/profile/backup_config.json').readAsStringSync()) as Map<String, Object?>;
    expect(backupConfig['allowToBackupRestore'], isTrue);
    final excludes = (backupConfig['excludes'] as List<Object?>).cast<String>();
    for (final requiredPath in const [
      '/data/storage/el2/base/files/toolbox/',
      '/data/storage/el2/base/files/toolbox/anime/',
      '/data/storage/el2/base/haps/entry/files/toolbox/anime/',
      '/data/storage/el2/base/files/backgroundDownloaderTaskRecords/',
      '/data/storage/el2/base/files/backgroundDownloaderResumeData/',
      '/data/storage/el2/base/files/backgroundDownloaderDatabase/',
      '/data/storage/el2/base/files/font_packs/',
      '/data/storage/el2/base/files/edu_plugins/',
      '/data/storage/el2/base/files/device_only/',
      '/data/storage/el2/base/files/logs/',
      '/data/storage/el2/base/files/developer.json',
      '/data/storage/el2/base/preferences/',
      '/data/storage/el2/base/haps/entry/preferences/',
      '/data/storage/el2/database/rdb/social/',
      '/data/storage/el2/database/rdb/social.db',
      '/data/storage/el2/database/rdb/toolbox/',
      '/data/storage/el2/database/rdb/toolbox/anime/',
    ]) {
      expect(excludes, contains(requiredPath), reason: 'backup_config.json 漏排应用级路径 $requiredPath');
    }

    final android = File('android/app/src/main/res/xml/data_extraction_rules.xml').readAsStringSync();
    for (final match in RegExp(r'<exclude domain="file" path="(\w+/)"').allMatches(android)) {
      expect(excludes, contains('/data/storage/el2/base/files/${match[1]}'), reason: '鸿蒙漏排安卓已排除的目录');
    }
    final testSource = File('ohos/entry/src/ohosTest/ets/test/Ability.test.ets').readAsStringSync();
    final vaultList = RegExp(r'const vaults: string\[\] = \[([\s\S]*?)\];').firstMatch(testSource)!.group(1)!;
    final actual = {
      for (final file in Directory('lib').listSync(recursive: true).whereType<File>().where((file) => file.path.endsWith('.dart')))
        for (final match in RegExp(r"storageNamespace: '(\w+)'").allMatches(file.readAsStringSync())) match.group(1)!,
    };
    expect(RegExp(r"'(superxd_\w+)'").allMatches(vaultList).map((m) => m.group(1)), unorderedEquals(actual));
    for (final namespace in actual.where((name) => name.startsWith('superxd_anime_'))) {
      for (final prefix in ['', 'haps/entry/']) {
        expect(excludes, contains('/data/storage/el2/base/${prefix}preferences/$namespace'));
      }
    }
    final backupExt = File('ohos/entry/src/main/ets/backup/SuperXdBackupExtension.ets').readAsStringSync();
    expect(backupExt, allOf(contains('onBackupEx'), contains('onRestoreEx'), contains('BACKUP_EXCLUSION_PREFS'), contains('BACKUP_EXCLUSION_KEY')));

    final secureOverride = File('ohos/plugin_overrides/flutter_secure_storage/lib/flutter_secure_storage.dart').readAsStringSync();
    expect(secureOverride, allOf(contains('deriveOhosSecureStorageOptions'), contains('storageNamespace'), contains('sharedPreferencesName'), contains('preferencesKeyPrefix'), contains('resetOnError')));

    final securePlugin = File('ohos/entry/src/main/ets/plugins/SuperXdSecureStoragePlugin.ets').readAsStringSync();
    expect(securePlugin, allOf(contains('HUKS_MODE_GCM'), contains('HUKS_TAG_ASSOCIATED_DATA'), contains('k.startsWith(prefixWithSep)')));
    expect(File('ohos/entry/src/main/ets/entryability/EntryAbility.ets').readAsStringSync(), contains('new SuperXdSecureStoragePlugin()'));
    expect(File('ohos/entry/src/main/ets/work/SuperXdSyncWorkAbility.ets').readAsStringSync(), contains('new SuperXdSecureStoragePlugin()'));
  });

  // release 才开 R8，CI 不打 release 包；高德原生 jar 不带混淆规则，删改类名后一开地图就崩（#57）。
  // 11-10 地图改用网页版、原生高德整个删掉（[人工决策] 见 toolbox/chaoxing/chaoxing_web_map.dart）：以后再引回原生 SDK，keep 规则与定位服务声明要一起回来。
  test('原生高德 SDK 与它的混淆规则、清单声明同进同出', () {
    final native = File('pubspec.yaml').readAsStringSync().contains('amap_map:');
    final rules = File('android/app/proguard-rules.pro').readAsStringSync();
    for (final package in ['com.amap.api', 'com.autonavi', 'com.loc']) {
      expect(rules.contains('-keep class $package.** { *; }'), native, reason: package);
    }
    expect(File('android/app/src/main/AndroidManifest.xml').readAsStringSync().contains('com.amap.api.location.APSService'), native);
  });

  test('鸿蒙原生明文只允许内置教务与影院本机代理，不允许组件扩大范围', () {
    final network = File('ohos/entry/src/main/resources/base/profile/network_config.json');
    final origin = Uri.parse(builtinKingoSchool.origin);
    expect(jsonDecode(network.readAsStringSync()), {
      'network-security-config': {
        'base-config': {'cleartextTrafficPermitted': false},
        'domain-config': [
          {
            'domains': [
              if (origin.scheme == 'http') {'name': origin.host, 'include-subdomains': false},
              {'name': '127.0.0.1', 'include-subdomains': false},
            ],
            'cleartextTrafficPermitted': true,
          },
        ],
      },
    });
  });

  // [人工决策-2026-12-24 17:20:00] 允许媒体和自建服务的 HTTP 地址；中转构建参数与签名约束仍生效。
  test('安卓按构建生成网络安全配置，允许 HTTP 并保留正式包的中转地址检查', () {
    final manifest = File('android/app/src/main/AndroidManifest.xml').readAsStringSync();
    expect(manifest, isNot(contains('usesCleartextTraffic')));
    expect(manifest, contains('android:networkSecurityConfig="@xml/network_security_config"'));
    final gradle = File('android/app/build.gradle.kts').readAsStringSync();
    expect(gradle, contains('<base-config cleartextTrafficPermitted="true" />'));
    expect(gradle, contains('xml/network_security_config.xml'));
    expect(gradle, contains('"SUPERXD_RELAY="'));
    expect(gradle, contains('variant.buildType == "release"'));
    expect(gradle, contains('check(superxdRelayHost == null || superxdRelayHost in setOf("127.0.0.1", "localhost", "10.0.2.2"))'));
    expect(Directory('android/app/src/main/res/xml').listSync().map((file) => file.uri.pathSegments.last), isNot(contains('network_security_config.xml')), reason: '只用生成的那份');
  });

  test('iOS 只给本机网络和媒体开 ATS 例外，无全局或网页任意加载', () {
    final plist = File('ios/Runner/Info.plist').readAsStringSync();
    final ats = RegExp(r'<key>NSAppTransportSecurity</key>\s*<dict>(.*?)</dict>', dotAll: true).firstMatch(plist)?.group(1);
    expect(ats, isNotNull);
    expect(ats, matches(RegExp(r'<key>NSAllowsLocalNetworking</key>\s*<true/>')));
    expect(ats, matches(RegExp(r'<key>NSAllowsArbitraryLoadsForMedia</key>\s*<true/>')));
    expect(RegExp('<key>').allMatches(ats!).length, 2, reason: '只此两项例外');
    for (final key in ['NSAllowsArbitraryLoads', 'NSAllowsArbitraryLoadsInWebContent', 'NSExceptionDomains']) {
      expect(plist, isNot(contains('<key>$key</key>')), reason: key);
    }
  });

  // Gradle 依赖校验只核对第三方仓库那几组（[人工决策] 见 android/build.gradle.kts）：信任规则排除的组漏一组就等于没校验，
  // 校验和缺一组构建就失败。
  test('Gradle 依赖校验：信任规则排除的组、记了校验和的组都与限定仓库的组一致', () {
    final gradle = File('android/build.gradle.kts').readAsStringSync();
    final declared = RegExp(r'"(com\.[\w.-]+)"').allMatches(gradle.substring(gradle.indexOf('val thirdPartyRepositoryGroups'), gradle.indexOf('allprojects'))).map((match) => match.group(1)!).toSet();
    expect(declared, isNotEmpty);
    final metadata = File('android/gradle/verification-metadata.xml').readAsStringSync();
    expect(RegExp('<trust ').allMatches(metadata), hasLength(1), reason: '只留一条反向信任规则');
    final trust = RegExp(r'<trust group="\^\(\?!\(([^)]*)\)\$\)\.\*\$" regex="true"/>').firstMatch(metadata);
    expect(trust, isNotNull);
    expect(trust!.group(1)!.split('|').map((group) => group.replaceAll('[.]', '.')).toSet(), declared);
    expect(RegExp(r'<component group="([^"]+)"').allMatches(metadata).map((match) => match.group(1)!).toSet(), declared);
    expect(metadata, contains('<verify-metadata>true</verify-metadata>'));
  });
}
