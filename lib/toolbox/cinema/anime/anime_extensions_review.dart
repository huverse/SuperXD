import 'dart:convert';
import 'dart:typed_data';

import 'package:file_selector/file_selector.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:path_provider/path_provider.dart';

import 'package:superxd/domain/anime_kazumi_rule.dart';
import 'package:superxd/domain/campus_platform.dart';
import 'package:superxd/domain/ohos_selector_copy.dart';
import 'package:superxd/theme/campus_transitions.dart';
import 'package:superxd/toolbox/cinema/anime/anime_extensions_port.dart';

String _scope(AnimeExtensionScope scope) => [
  (scope.methods.toList()..sort()).join('/'),
  '${scope.origin.origin}${scope.pathPrefix}',
  if (scope.includeSubdomains) '含子域名',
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

String _signed(AnimeExtensionVersion version) => [
  '版本 ${version.version}（${version.mode}）',
  '内容分级 ${version.maxContentRating}',
  '每 ${version.pacing.window.inMilliseconds} 毫秒最多 ${version.pacing.requests} 次请求',
  version.capabilities.map(_capability).join('、'),
  ...version.network.map(_scope),
].join('\n');

String _changes(AnimeExtensionVersion current, AnimeExtensionVersion pending) {
  final additions = pending.capabilities.difference(current.capabilities);
  final previous = current.network.map(_scope).toSet();
  final changed = pending.network.map(_scope).where((rule) => !previous.contains(rule));
  return [
    if (additions.isNotEmpty) '新增能力  ${additions.map(_capability).join('、')}',
    if (current.mode != pending.mode) '运行模式  ${current.mode} → ${pending.mode}',
    if (current.maxContentRating != pending.maxContentRating)
      '内容分级  ${current.maxContentRating} → ${pending.maxContentRating}',
    if (current.pacing != pending.pacing) '请求频率变化',
    if (changed.isNotEmpty) '新增或变更的网络权限\n${changed.join('\n')}',
  ].join('\n');
}

String _kazumi(AnimeKazumiRule rule) {
  String origin(String url) {
    final uri = Uri.tryParse(url);
    if (uri == null || uri.scheme != 'https' || uri.host.isEmpty || uri.userInfo.isNotEmpty) return '地址待核对';
    try {
      return uri.origin;
    } on FormatException {
      return '地址待核对';
    }
  }
  final search = rule.searchApiConfig.request;
  final chapters = rule.chapterApiConfig.request;
  final api = rule.searchMode == 'api';
  final target = api ? search.url : rule.searchUrl;
  final method = api ? search.method : rule.usePost ? 'POST' : 'GET';
  return [
    '未签名的 Kazumi 数据规则',
    '搜索  $method ${origin(Uri.tryParse(target)?.isAbsolute == true ? target : rule.baseUrl)}',
    if (rule.chapterMode == 'api')
      '分集  ${chapters.method} ${origin(chapters.url)}'
    else
      '分集  GET 搜索返回的详情页',
    if (rule.useWebview) '需要时由你手动启动网页解析。',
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

Future<bool> confirmAnimeUpgrade(BuildContext context, AnimeExtensionItem item) {
  final pending = item.pending!;
  return showCampusConfirm(
    context,
    title: '允许扩大权限？',
    message: [
      item.name,
      _changes(item.current!, pending),
      '当前权限\n${_signed(item.current!)}',
      '待审权限\n${_signed(pending)}',
      if (pending.changelog.isNotEmpty) '更新说明\n${pending.changelog}',
      '批准后将替换当前版本。',
    ].join('\n\n'),
    action: '批准更新',
  );
}

Future<String?> pickAnimeRuleFile() async {
  final file = await openFile(acceptedTypeGroups: const [
    XTypeGroup(
      label: 'Kazumi 规则',
      extensions: ['json', 'txt'],
      uniformTypeIdentifiers: ['public.json', 'public.plain-text'],
      mimeTypes: ['application/json', 'text/plain'],
    ),
  ]);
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
    message: [
      names.join('、'),
      if (replacing != 0) '将覆盖 $replacing 条同名规则。',
      '未签名规则默认停用。敏感请求头和验证脚本将移除。',
    ].join('\n\n'),
    action: replacing == 0 ? '确认$action' : '覆盖$action',
    destructive: replacing != 0,
  );
  return confirmed ? expected : null;
}

// 领域层已经移除凭据头和脚本。再查脱敏后的完整副本，未启用的请求和嵌套字段同样会出现在链接里。
final _privateKey = RegExp(
  r'password|passwd|pwd|token|secret|session|credential|cookie|authorization|apikey|accesskey|signature|^auth$',
);

bool _privateField(String key) =>
    _privateKey.hasMatch(key.toLowerCase().replaceAll(RegExp('[^a-z0-9]'), ''));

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
