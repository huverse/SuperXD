import 'dart:convert';

import 'package:flutter/widgets.dart';

import 'package:superxd/domain/anime_kazumi_rule.dart';
import 'package:superxd/domain/anime_xpath.dart';

typedef _Map = Map<String, Object?>;

/// 编辑期间保留两套请求和两种分集格式。输入尚不完整时切栏也不需要强行解析。
final class AnimeRuleDraft {
  AnimeRuleDraft(AnimeKazumiRule? initial) : _data = (initial ?? _empty).toJson() {
    final chapter = _data['chapterApiConfig']! as _Map;
    chapter['episodePage'] ??= const AnimeEpisodePageConfig().toJson();
  }

  static const _empty = AnimeKazumiRule(
    version: '1',
    searchUrl: '/search?q=@keyword',
    searchList: '//a',
    searchName: '.',
    searchResult: '.',
    chapterRoads: '//section',
    chapterResult: '//a',
  );

  final _Map _data;

  // 切换到编辑栏时放弃旧诊断结果，但保留样本供修改路径后重复验证。
  final keyword = TextEditingController();
  final searchSample = TextEditingController();
  final chaptersSample = TextEditingController();
  bool? online;
  bool testing = false;
  final _inputs = <String, TextEditingController>{};
  final _jsonFields = <String, String>{};

  void dispose() {
    keyword.dispose();
    searchSample.dispose();
    chaptersSample.dispose();
    for (final input in _inputs.values) {
      input.dispose();
    }
  }

  static _Map _parent(_Map data, String path) {
    final keys = path.split('.');
    for (final key in keys.take(keys.length - 1)) {
      data = data[key]! as _Map;
    }
    return data;
  }

  Object? value(String path) => _parent(_data, path)[path.split('.').last];

  void select(String path, Object selected) {
    _parent(_data, path)[path.split('.').last] = selected;
  }

  TextEditingController input(String path, {String? jsonLabel}) => _inputs.putIfAbsent(path, () {
    final current = value(path);
    if (jsonLabel != null) {
      _jsonFields[path] = jsonLabel;
      return TextEditingController(text: current == null ? '' : jsonEncode(current));
    }
    return TextEditingController(text: current as String?);
  });

  void _checkDepth(Object? value, int depth) {
    if (depth > 64 || value is num && !value.isFinite) throw const FormatException();
    final children = switch (value) {
      _Map map => map.values,
      List<Object?> list => list,
      _ => null,
    };
    if (children == null) return;
    for (final item in children) {
      _checkDepth(item, depth + 1);
    }
  }

  _Map _read() {
    // 控制器只记录访问过的栏。复制后再改字段，保证运行中的测试使用不可变快照。
    final data = jsonDecode(jsonEncode(_data)) as _Map;
    var remaining = 128 * 1024;
    for (final entry in _inputs.entries) {
      final path = entry.key;
      final raw = entry.value.text;
      remaining -= raw.length;
      if (remaining < 0) throw const FormatException('草稿过大，请精简后重试');
      final field = path.split('.').last;
      final target = _parent(data, path);
      final label = _jsonFields[path];
      if (label == null) {
        target[field] = field.endsWith('Separator') ? raw : raw.trim();
        continue;
      }
      try {
        final value = raw.trim().isEmpty ? (field == 'body' ? null : <String, Object?>{}) : jsonDecode(raw);
        if (field != 'body' && value is! _Map) throw const FormatException();
        // 下次序列化会递归访问手填 JSON，不能等到整条规则导入时才检查嵌套深度。
        _checkDepth(value, 0);
        target[field] = value;
      } on FormatException {
        throw FormatException('请检查「$label」的 JSON');
      }
    }
    final chapter = data['chapterApiConfig']! as _Map;
    final page = chapter['episodePage']! as _Map;
    if (page['url'] == '' && (page['query']! as _Map).isEmpty) {
      chapter['episodePage'] = null;
    }
    return data;
  }

  AnimeKazumiRule build({required bool saving, required bool chapters}) {
    final data = _read();
    if (saving && (data['name']! as String).trim().isEmpty) {
      throw const FormatException('请填写规则名称');
    }
    final AnimeKazumiRule rule;
    try {
      // 复用导入时的大小、嵌套深度和 Level 10 字段校验；格式异常不携带原文。
      rule = importKazumiRules(jsonEncode(data)).single;
    } on FormatException {
      if (data['searchApiConfig'] case {'sourceTemplate': String template}
          when template.isNotEmpty && !template.contains('@source')) {
        throw const FormatException('来源模板缺少 @source');
      }
      throw const FormatException('请检查路径、模板、分隔符或规则大小');
    }
    if (rule.requiresNewerEngine) throw const FormatException('仅支持兼容等级 1 至 10');
    final doc = parseAnimeHtml('');
    final xpath = AnimeXPath();
    void check(String expr, String label) {
      try {
        xpath.queryNodes(doc, expr);
      } on FormatException {
        throw FormatException('请检查「$label」的 XPath');
      } on AnimeXPathBudgetException {
        throw FormatException('「$label」的 XPath 过于复杂');
      }
    }

    try {
      buildSearchRequest(rule, 'test');
    } on FormatException {
      throw const FormatException('请检查搜索请求');
    }
    if (rule.searchMode != 'api') {
      check(rule.searchList, '搜索列表');
      if (rule.searchName.isNotEmpty) check(rule.searchName, '片名');
      if (rule.searchResult.isNotEmpty) check(rule.searchResult, '来源链接');
      final config = rule.antiCrawlerConfig;
      if (config.enabled && config.captchaDetectType == 1 && config.captchaDetectValue.isNotEmpty) {
        check(config.captchaDetectValue, '检测内容');
      }
    }
    if (saving || chapters) {
      if (rule.chapterMode == 'api') {
        final config = rule.chapterApiConfig;
        if (config.format == 'delimited' && config.roadEpisodesPath.isEmpty) {
          throw const FormatException('请填写线路分集路径');
        }
        if (config.format == 'nested' && config.episodesPath.isEmpty) {
          throw const FormatException('请填写分集列表路径');
        }
        try {
          buildChaptersRequest(rule, 'test');
        } on FormatException {
          throw const FormatException('请检查分集请求');
        }
      } else {
        check(rule.chapterRoads, '线路列表');
        check(rule.chapterResult, '分集链接');
      }
    }
    return rule;
  }
}
