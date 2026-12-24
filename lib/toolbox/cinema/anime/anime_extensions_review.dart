import 'dart:convert';
import 'dart:typed_data';

import 'package:file_selector/file_selector.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:path_provider/path_provider.dart';

import 'package:superxd/domain/anime_kazumi_rule.dart';
import 'package:superxd/domain/anime_rule_origins.dart';
import 'package:superxd/domain/anime_sync_models.dart' show AnimePendingRule;
import 'package:superxd/domain/campus_platform.dart';
import 'package:superxd/domain/ohos_selector_copy.dart';
import 'package:superxd/theme/campus_glass_button.dart';
import 'package:superxd/theme/campus_icons.dart';
import 'package:superxd/theme/campus_palette.dart';
import 'package:superxd/theme/campus_tokens.dart';
import 'package:superxd/theme/campus_transitions.dart';
import 'package:superxd/theme/dot_separated_text.dart';
import 'package:superxd/toolbox/cinema/anime/anime_extensions_port.dart';
import 'package:superxd/toolbox/cinema/anime/anime_restore_guide.dart';
import 'package:superxd/toolbox/cinema/anime/anime_service.dart';
import 'package:superxd/toolbox/cinema/anime/anime_ui_kit.dart';

String _scope(AnimeExtensionScope scope) => [
  '访问 ${scope.origin.origin}${scope.pathPrefix}',
  if (scope.includeSubdomains) '含子域名',
  if (scope.methods.contains('POST')) '可以提交表单',
  (scope.methods.toList()..sort()).join('/'),
  if (scope.allowedHeaders.isNotEmpty) '请求头 ${(scope.allowedHeaders.toList()..sort()).join('、')}',
].join('  ');

String _capability(String raw) => switch (raw) {
  'search' => '搜索',
  'detail' => '详情',
  'episodes' => '分集',
  'resolve' => '解析',
  'danmaku' => '弹幕',
  'routes' => '测速',
  _ => raw,
};

String _rating(String raw) => switch (raw) {
  'everyone' => '全年龄',
  'teen' => '青少年',
  'mature' => '成熟观众',
  'adults' => '仅限成人',
  _ => '未标注',
};

String _mode(String raw) => switch (raw) {
  'declarative' => '声明式规则',
  'script' => '沙箱脚本',
  _ => raw,
};

String _pacing(AnimeExtensionVersion version) =>
    '每 ${version.pacing.window.inMilliseconds} 毫秒最多 ${version.pacing.requests} 次请求';

String _signed(AnimeExtensionVersion version) => [
  '版本 ${version.version}（${_mode(version.mode)}）',
  '内容分级 ${_rating(version.maxContentRating)}',
  _pacing(version),
  version.capabilities.map(_capability).join('、'),
  ...version.network.map(_scope),
].join('\n');

// 这里只整理要强调的差异，是否需要审阅由验签引擎决定。
String _changes(AnimeExtensionVersion current, AnimeExtensionVersion pending) {
  final additions = pending.capabilities.difference(current.capabilities);
  final previous = current.network.map(_scope).toSet();
  final changed = pending.network.map(_scope).where((rule) => !previous.contains(rule));
  return [
    if (additions.isNotEmpty) '新增能力  ${additions.map(_capability).join('、')}',
    if (changed.isNotEmpty) '新增或变更的网络权限\n${changed.join('\n')}',
    if (current.mode != pending.mode) '运行模式  ${_mode(current.mode)} → ${_mode(pending.mode)}',
    if (current.maxContentRating != pending.maxContentRating)
      '内容分级  ${_rating(current.maxContentRating)} → ${_rating(pending.maxContentRating)}',
    if (current.pacing != pending.pacing) '请求频率  ${_pacing(current)} → ${_pacing(pending)}',
  ].join('\n\n');
}

String _kazumi(AnimeKazumiRule rule) {
  final search = rule.searchApiConfig.request;
  final chapters = rule.chapterApiConfig.request;
  final api = rule.searchMode == 'api';
  final origins = animeRuleOrigins(rule);
  final method = api
      ? search.method
      : rule.usePost
      ? 'POST'
      : 'GET';
  return [
    '未签名的 Kazumi 数据规则',
    if (method == 'POST' || rule.chapterMode == 'api' && chapters.method == 'POST') '可以提交表单',
    '搜索  $method ${animeRuleSearchOrigin(rule) ?? '地址待核对'}',
    if (rule.chapterMode == 'api')
      '分集  ${chapters.method} ${animeRuleChapterApiOrigin(rule) ?? '地址待核对'}'
    else
      '分集  GET 仅限下列来源的详情页',
    if (origins.isNotEmpty) '允许访问\n${origins.join('\n')}',
    if (rule.useWebview) '需要手动启动网页验证窗口。',
    ...rule.warnings,
  ].join('\n');
}

String animeExtensionPermissions(AnimeExtensionItem item) {
  final rule = item.rule;
  final version = item.current;
  if (item.isKazumi && rule != null) return _kazumi(rule);
  if (version == null) return '扩展信息不可用';
  return [
    '签名仓库 ${item.repoId}',
    _signed(version),
    if (version.changelog.isNotEmpty) '更新说明\n${version.changelog}',
  ].join('\n');
}

String animeExtensionName(AnimeExtensionItem item) => item.name.trim().isEmpty ? item.id : item.name;

/// 当前版详情和待审版共用权限文案。审阅期间不发起下载，确认后由端口再次核对版本。
class AnimeExtensionDetailSheet extends StatelessWidget {
  const AnimeExtensionDetailSheet({super.key, required this.item, this.review = false});

  final AnimeExtensionItem item;
  final bool review;

  @override
  Widget build(BuildContext context) {
    final text = Theme.of(context).textTheme;
    final colors = CampusPalette.of(context);
    final current = item.current;
    final pending = item.pending;
    final reviewing = review && pending != null && current != null;
    return CampusSheetPanel(
      initialMaxFraction: .8,
      child: AnimeContent(
        width: AnimeWidth.list,
        child: SingleChildScrollView(
          padding: const EdgeInsets.all(CampusGap.large),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            spacing: CampusGap.medium,
            children: [
              Row(
                spacing: CampusGap.small,
                children: [
                  CampusIcon(
                    reviewing ? CampusIcons.shieldAlert : CampusIcons.privacy,
                    color: reviewing ? colors.attentionText : colors.primary,
                  ),
                  Expanded(child: Text(animeExtensionName(item), style: text.titleLarge)),
                  IconButton(
                    tooltip: '关闭',
                    onPressed: () => Navigator.maybePop(context),
                    icon: const CampusIcon(CampusIcons.close),
                  ),
                ],
              ),
              if (reviewing) ...[
                Text('v${current.version} → v${pending.version}'),
                Text('新增', style: text.titleMedium?.copyWith(color: colors.attentionText)),
                Text(_changes(current, pending)),
                if (pending.changelog.isNotEmpty) Text('更新说明\n${pending.changelog}'),
                ExpansionTile(
                  tilePadding: EdgeInsets.zero,
                  expandedAlignment: Alignment.centerLeft,
                  title: const Text('完整权限对照'),
                  children: [Text('当前权限\n${_signed(current)}\n\n更新后\n${_signed(pending)}')],
                ),
                const Text('允许后会替换当前版本。'),
                FilledButton.icon(
                  style: campusProminent,
                  onPressed: () => Navigator.pop(context, true),
                  icon: const CampusIcon(CampusIcons.download),
                  label: const Text('允许并更新'),
                ),
                TextButton.icon(
                  onPressed: () => Navigator.pop(context, false),
                  icon: const CampusIcon(CampusIcons.close),
                  label: const Text('暂不更新'),
                ),
              ] else ...[
                Text('番源权限', style: text.titleMedium),
                Text(animeExtensionPermissions(item)),
                FilledButton.icon(
                  onPressed: () => Navigator.maybePop(context),
                  icon: const CampusIcon(CampusIcons.check),
                  label: const Text('知道了'),
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }
}

Future<String?> reviewAnimeRestoredRules(BuildContext context, AnimeService service) async {
  final port = service.ports.webDav;
  if (port == null) return null;
  final generation = service.dataGeneration;
  const size = 50;
  for (var offset = 0; context.mounted; offset += size) {
    final records = await port.listPendingRestoredRules(offset: offset, limit: size + 1);
    if (!context.mounted || service.dataGeneration != generation) return null;
    if (records.isEmpty) return '暂无待审规则';
    final choice = await service.pushSheet<Object>(
      context,
      (sheet) => CampusSheetPanel(
        child: AnimeContent(
          width: AnimeWidth.list,
          child: ListView(
            shrinkWrap: true,
            padding: const EdgeInsets.all(CampusGap.large),
            children: [
              const Text('恢复的规则仅保留摘要，需在扩展页重新安装。'),
              for (final item in records.take(size))
                ListTile(
                  contentPadding: EdgeInsets.zero,
                  title: Text(item.name),
                  subtitle: DotSeparatedText(
                    '${item.kind == 'kazumiJson' ? 'Kazumi' : '签名扩展'} · ${item.ruleId} ${item.version}',
                  ),
                  trailing: IconButton(
                    tooltip: '忽略规则',
                    onPressed: () => Navigator.pop(sheet, item),
                    icon: const CampusIcon(CampusIcons.close),
                  ),
                ),
              if (records.length > size)
                OutlinedButton.icon(
                  onPressed: () => Navigator.pop(sheet, true),
                  icon: const CampusIcon(CampusIcons.expand),
                  label: const Text('下一页'),
                ),
            ],
          ),
        ),
      ),
    );
    if (!context.mounted || generation != service.dataGeneration) return null;
    if (choice == true) continue;
    if (choice is! AnimePendingRule) return null;
    final confirmed = await showCampusConfirm(
      context,
      title: '忽略「${choice.name}」？',
      message: '仅移除本机待审摘要，已安装番源保持不变。',
      action: '确认忽略',
    );
    if (!context.mounted || !confirmed || generation != service.dataGeneration) return null;
    await port.dismissPendingRestoredRule(choice);
    AnimeRestoreGuide.refresh(service);
    return '已忽略规则';
  }
  return null;
}

Future<String?> pickAnimeRuleFile() async {
  final file = await openFile(
    acceptedTypeGroups: const [
      XTypeGroup(
        label: 'Kazumi 规则',
        extensions: ['json', 'txt'],
        uniformTypeIdentifiers: ['public.json', 'public.plain-text'],
        mimeTypes: ['application/json', 'text/plain'],
      ),
    ],
  );
  if (file == null) return null;
  try {
    // 与 importKazumiRules 的批量上限保持一致，同时限制读入字节数。
    const limit = 2 << 20;
    final bytes = BytesBuilder(copy: false);
    if (await file.length() > limit) throw const FormatException();
    await for (final chunk in file.openRead()) {
      if (bytes.length + chunk.length > limit) throw const FormatException();
      bytes.add(chunk);
    }
    return utf8.decode(bytes.takeBytes());
  } finally {
    if (campusIsOhos && file.path.isNotEmpty) {
      await discardOhosSelectorCopy(file.path, await getTemporaryDirectory());
    }
  }
}

List<AnimeKazumiRule> _parse(String input) {
  final rules = importKazumiRules(input);
  for (final rule in rules) {
    final name = rule.name.trim();
    if (name.isEmpty || name.length > 128 || RegExp(r'[\x00-\x1f\x7f\u202a-\u202e\u2066-\u2069]').hasMatch(name)) {
      throw const FormatException('无效的规则名称');
    }
  }
  return rules;
}

Future<List<AnimeKazumiRule>> _parseInput(String input) async =>
    input.length > 16384 ? await compute(_parse, input) : _parse(input);

Future<AnimeKazumiRule?> animeRuleDraft(String input) async {
  final rules = await _parseInput(input);
  if (rules.length != 1) return null;
  return importKazumiRules(exportRuleForShare(rules.single).json).single;
}

Future<AnimeSourceExpectation?> confirmAnimeImport(
  BuildContext context,
  String input,
  Iterable<AnimeExtensionItem> installed, {
  required bool editing,
}) async {
  final names = (await _parseInput(input)).map((r) => r.name.trim()).toList();
  if (!context.mounted) return null;
  final expected = AnimeSourceExpectation.rules(names, installed);
  final replacing = expected.replacing;
  final action = editing ? '保存' : '导入';
  final confirmed = await showCampusConfirm(
    context,
    title: '$action ${names.length} 条规则？',
    message: [names.join('、'), if (replacing != 0) '将覆盖 $replacing 条同名规则。', '未签名规则默认停用。敏感请求头和验证脚本将移除。'].join('\n\n'),
    action: replacing == 0 ? '确认$action' : '覆盖$action',
    destructive: replacing != 0,
  );
  return confirmed ? expected : null;
}

// 领域层已经移除凭据头和脚本。再查脱敏后的完整副本，未启用的请求和嵌套字段同样会出现在链接里。
final _privateKey = RegExp(
  r'password|passwd|pwd|token|secret|session|credential|cookie|authorization|apikey|appkey|accesskey|signature|csrf|xsrf|^auth$',
);

bool _privateField(String key) => _privateKey.hasMatch(key.toLowerCase().replaceAll(RegExp('[^a-z0-9]'), ''));

bool _hasCredential(Object? value) {
  if (value is Map<String, Object?>) {
    return value.entries.any((entry) => _privateField(entry.key) || _hasCredential(entry.value));
  }
  if (value is List<Object?>) return value.any(_hasCredential);
  if (value is! String) return false;
  if (value.contains('//')) {
    final uri = Uri.tryParse(value.trim());
    if (uri != null && uri.userInfo.isNotEmpty) return true;
  }
  // 查询名可带转义，处理相对模板以及 URL 形式的 JSON 字符串。
  if (!value.contains('=') && !value.contains(':')) return false;
  for (final match in RegExp(r'''(?:^|[?&#;{"'])\s*([^=&?;#:"'{}\s]+)["']?\s*[:=]''').allMatches(value)) {
    try {
      if (_privateField(Uri.decodeQueryComponent(match[1]!))) return true;
    } on FormatException {
      return true;
    } on ArgumentError {
      return true;
    }
  }
  return false;
}

Future<bool> copyAnimeRule(BuildContext context, AnimeKazumiRule rule) async {
  final share = exportRuleForShare(rule);
  if (_hasCredential(jsonDecode(share.json))) {
    showCampusToast(context, '规则含凭据，请移除后再分享');
    return false;
  }
  final approved = await showCampusConfirm(
    context,
    title: '分享规则？',
    message: '「${rule.name}」链接会移除敏感请求头和验证脚本。请确认网址和请求参数中没有私人信息。',
    action: '复制链接',
  );
  if (!approved || !context.mounted) return false;
  await Clipboard.setData(ClipboardData(text: share.link));
  return true;
}
