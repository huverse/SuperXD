import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as path;

// [人工决策-2026-09-29 21:14:34] 分层只许自上而下：页面/百宝箱 → 应用编排 → 网关 → 教务协议/本地存储 → 领域核心，主题只供界面使用；根目录组合根不限。出现反向依赖先重划职责，不绕过本检查。
const _allowed = {
  'domain': {'domain'},
  'edu': {'domain', 'edu'},
  'local': {'domain', 'local'},
  'gateway': {'domain', 'edu', 'local', 'gateway'},
  'application': {'domain', 'gateway', 'application'},
  // 设备能力适配（系统通知等），只实现 domain 端口，由组合根注入；页面不直接依赖。
  'device': {'domain', 'device'},
  'theme': {'theme', 'domain/campus_log.dart'},
  'toolbox': {'domain', 'theme', 'toolbox'},
  // 游乐场（设备级，同百宝箱）：小游戏的规则与页面，只依赖 domain 与 theme；以后的挑战、积分与账号经组合根注入的接口使用。
  'playground': {'domain', 'theme', 'playground'},
  // [人工决策-2026-11-17 21:24:25] 新增 relay 层（用户选审查 P1-6 的选项 1，蓝牙私信之前做）：自建中转的签名请求（传输、设备身份、校时重发与「账号已注销」核对）、
  // 应用账号与它签名的各个中转客户端（挑战与积分、节日抽签、解锁、灰度点名、诊断包认领），只依赖 domain，实现 domain 的端口、由组合根注入；页面不直接依赖。
  'relay': {'domain', 'relay'},
  // 功能性私信：本机库、私信身份与私信经中转的接口，依赖 domain 与 relay（签名请求、应用账号的设备密钥）；页面经 SocialService 使用，百宝箱经组合根注入的回调使用。
  'social': {'domain', 'relay', 'social'},
  'page': {'domain', 'application', 'gateway', 'local', 'social', 'theme', 'page', 'app_session.dart'},
};

// [人工决策-2026-11-17 21:24:25] 同层子模块互不依赖（用户同意审查建议 P2-1）：各占一个目录的百宝箱工具与游乐场游戏只依赖自己、所在层根目录的文件
// 与这里登记的共用目录，彼此不互引（以前只靠自觉，实际为零）；共用目录（下载、挑战）与层根目录的注册表可以依赖各子模块。
// 键是子模块所在的目录，值是其中的共用目录；新加的工具或游戏目录自动受约束，要新开共用目录先在这里登记。
const _siblingFamilies = {
  'toolbox': {'download'},
  // 生活下面的各个子模块（住理生活……）同样互不依赖（子模块框架见 lib/toolbox/toolbox_module.dart）。
  'toolbox/life': <String>{},
  // 实验室下面的各个测试性子模块（手写文档……）同样互不依赖，避免实验功能之间耦合。
  'toolbox/lab': <String>{},
  'playground/puzzle': <String>{},
};

Iterable<File> _dartFiles(String root) => Directory(root)
    .listSync(recursive: true)
    .whereType<File>()
    .where((file) => file.path.endsWith('.dart'));

// 导入与导出指令（可跨行、可带条件导入）里的全部 URI。
final _directive = RegExp(r'''^\s*(?:import|export)\s[^;]*;''', multiLine: true);
final _uri = RegExp(r'''['"]([^'"]+)['"]''');

Iterable<String> _uris(String source) => [
  for (final directive in _directive.allMatches(source))
    for (final uri in _uri.allMatches(directive[0]!)) uri[1]!,
];

void main() {
  // 以前只认 import 'package:superxd/…'：相对导入与 export 能绕过（审查 P2-1）。现在 export 一样查，lib 里不许相对导入（analysis_options 的 always_use_package_imports 同时挡）。
  test('lib分层依赖只允许自上而下', () {
    final violations = <String>[];
    for (final file in _dartFiles('lib')) {
      final parts = path.split(path.relative(file.path, from: 'lib'));
      final uris = _uris(file.readAsStringSync());
      for (final uri in uris) {
        if (!uri.startsWith('package:') && !uri.startsWith('dart:')) violations.add('${file.path} → $uri：lib 里一律用 package:superxd/ 导入');
      }
      if (parts.length == 1) continue;
      final allowed = _allowed[parts.first];
      if (allowed == null) {
        violations.add('${file.path}：目录${parts.first}未登记分层');
        continue;
      }
      for (final uri in uris) {
        if (!uri.startsWith('package:superxd/')) continue;
        final target = uri.substring('package:superxd/'.length);
        if (!allowed.contains(target.split('/').first) && !allowed.contains(target)) {
          violations.add('${file.path} → $target');
        }
      }
    }
    expect(violations, isEmpty);
  });

  test('同层子模块互不依赖，只依赖本模块、层根目录与登记的共用目录', () {
    final violations = <String>[];
    for (final MapEntry(key: family, value: shared) in _siblingFamilies.entries) {
      final members = {
        for (final entity in Directory(path.join('lib', family)).listSync())
          if (entity is Directory && !shared.contains(path.basename(entity.path))) path.basename(entity.path),
      };
      expect(members, isNotEmpty, reason: '$family 下要有子模块，规则才没失效');
      for (final member in members) {
        for (final file in _dartFiles(path.join('lib', family, member))) {
          for (final uri in _uris(file.readAsStringSync())) {
            if (!uri.startsWith('package:superxd/$family/')) continue;
            final other = uri.substring('package:superxd/$family/'.length).split('/');
            if (other.length > 1 && other.first != member && members.contains(other.first)) violations.add('${file.path} → $uri');
          }
        }
      }
    }
    expect(violations, isEmpty);
  });

  // 日志统一走 campusLog，出口在 domain/campus_log.dart，由入口注入 debugPrint；直写 stderr 在 Android 上看不到。
  test('lib日志只经campusLog出口', () {
    final direct = RegExp(r'(?<![\w.])(debugPrint|print)\(|stderr\.write|developer\.log\(');
    final offenders = <String>[];
    for (final file in _dartFiles('lib').where((file) => !file.path.endsWith('campus_log.dart'))) {
      final lines = file.readAsLinesSync();
      for (var index = 0; index < lines.length; index++) {
        if (direct.hasMatch(lines[index])) offenders.add('${file.path}:${index + 1}');
      }
    }
    expect(offenders, isEmpty);
  });

  // 对外请求都经共用的有界请求内核 domain/campus_http.dart：超时、响应上限、取消与开发者模式的请求记录（campusRequestLog）只在那里实现一遍。
  // 自己构造 package:http 的客户端或请求、调它的顶层请求函数、用 dart:io 的 HttpClient 发请求的，只许是内核和下面列出的还没迁过来的文件，
  // 而且它们都得自己调 campusRequestLog；新模块一律经 CampusHttp 发，不再手写封装。只拿 http 的异常、参数类型或接收注入的 http.Client 转交给内核的不算；
  // 原生下载与 WebView 不经 Dart，不在此列。（以前只要求发请求的文件调 campusRequestLog，现在连自己发都不许，力度只增不减。）
  test('lib发请求的地方都经共用内核并接上开发者模式的请求记录', () {
    // 还没迁到内核的只剩 iOS 下载传输：它要先看响应头（状态、Content-Range、ETag）再决定续写还是重下、边收边写文件、逐跳自己跟跳转，
    // 内核交回的是读完的整份响应，接不上可续传的大文件下载。设备侧的中转清单、开发者的话与诊断包上传已经迁过去（内核加了无进展超时与流式请求体）；
    // 应用账号签名的各个中转客户端与私信都经 relay/relay_client.dart 的 RelayClient 与 HttpRelayTransport，跟着它走内核。
    final unmigrated = {
      for (final name in ['toolbox/download/http_transfer.dart']) path.joinAll(['lib', ...name.split('/')]),
    };
    final kernel = path.join('lib', 'domain', 'campus_http.dart');
    final httpRaw = RegExp(
      r'\bhttp\.(Client|Request|AbortableRequest|StreamedRequest|AbortableStreamedRequest|MultipartRequest|AbortableMultipartRequest)\(|\bhttp\.Client\.new\b|(?<![\w.])http\.(get|post|put|patch|delete|head|read|readBytes)\(',
    );
    final ioRaw = RegExp(r'\b(HttpClient|IOClient)\(');
    // Flutter 自带的网络图片与资源包（Image.network、NetworkImage、NetworkAssetBundle）底下是 dart:io 的 HttpClient：没有超时与上限、不进请求记录。
    // 一律不许（11-17 性能审查 P1-4 抓到学习通头像与课程封面两处）；百宝箱的小网络图用 toolbox/toolbox_image.dart 的 ToolboxRemoteImage。
    final flutterNetwork = RegExp(r'\bImage\.network\(|(?<![\w.])(NetworkImage|NetworkAssetBundle)\(');
    final senders = <String>[], offenders = <String>[];
    for (final file in _dartFiles('lib')) {
      final text = file.readAsStringSync();
      if (flutterNetwork.hasMatch(text)) offenders.add('${file.path}：用了 Flutter 自带的网络图片或资源包，没经 CampusHttp');
      if (!(text.contains('package:http/http.dart') && httpRaw.hasMatch(text)) && !ioRaw.hasMatch(text)) continue;
      senders.add(file.path);
      if (file.path != kernel && !unmigrated.contains(file.path)) {
        offenders.add('${file.path}：自己发请求，没经 CampusHttp');
      } else if (!text.contains('campusRequestLog(')) {
        offenders.add('${file.path}：发了对外请求，却没调 campusRequestLog');
      }
    }
    // 规则本身没失效：内核要能被认出来。
    expect(senders, contains(kernel));
    expect(offenders, isEmpty);
  });

  // 索引只在文件级兜底：新增、删除、搬迁都要同步登记；职责与不变量的变化靠改动前检查清单维护。
  // [人工决策-2026-10-17 13:25:26] 按最近的 CLAUDE.md 登记（从文件所在目录往上找到 lib 为止，都没有就登记在根文件），
  // 子目录可以有自己的索引（如 lib/toolbox/chaoxing），只在改那里时加载；以前只认 lib 下第一层目录。
  test('项目索引登记lib全部文件且无失效条目', () {
    String read(String index) => File(index).existsSync() ? File(index).readAsStringSync() : '';
    String nearestIndex(String file) {
      for (var dir = path.dirname(file); path.isWithin('lib', dir); dir = path.dirname(dir)) {
        final index = path.join(dir, 'CLAUDE.md');
        if (File(index).existsSync()) return index;
      }
      return 'CLAUDE.md';
    }

    final problems = <String>[];
    for (final file in _dartFiles('lib')) {
      final index = nearestIndex(file.path);
      if (!read(index).contains(path.basename(file.path))) problems.add('${file.path}未登记于$index');
    }
    final known = {
      for (final root in ['lib', 'test', 'tool', 'android/app/src'])
        for (final entity in Directory(root).listSync(recursive: true))
          if (entity is File) path.basename(entity.path),
    };
    final indexes = [
      'CLAUDE.md',
      for (final entity in Directory('lib').listSync(recursive: true))
        if (entity is File && path.basename(entity.path) == 'CLAUDE.md') entity.path,
    ];
    for (final index in indexes) {
      for (final match in RegExp(r'[\w.]+\.(?:dart|kt)\b').allMatches(read(index))) {
        if (!known.contains(match[0])) problems.add('$index提到的${match[0]}不存在');
      }
    }
    expect(problems, isEmpty);
  });
}
