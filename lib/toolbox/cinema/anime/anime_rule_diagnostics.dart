import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';

import 'package:superxd/domain/anime_kazumi_rule.dart';
import 'package:superxd/domain/campus_log.dart';
import 'package:superxd/theme/campus_glass_button.dart';
import 'package:superxd/theme/campus_icons.dart';
import 'package:superxd/theme/campus_palette.dart';
import 'package:superxd/theme/campus_progress_ring.dart';
import 'package:superxd/theme/campus_segmented.dart';
import 'package:superxd/theme/campus_surface.dart';
import 'package:superxd/theme/campus_theme.dart';
import 'package:superxd/theme/campus_tokens.dart';
import 'package:superxd/theme/campus_transitions.dart';
import 'package:superxd/toolbox/cinema/anime/anime_rule_draft.dart';
import 'package:superxd/toolbox/cinema/anime/anime_rule_test_port.dart';
import 'package:superxd/toolbox/cinema/anime/anime_service.dart';

/// 草稿测试不经过已安装源，也不改变启用状态。诊断结果只留在此栏。
class AnimeRuleDiagnostics extends StatefulWidget {
  const AnimeRuleDiagnostics({super.key, required this.service, required this.draft});

  final AnimeService service;
  final AnimeRuleDraft draft;

  @override
  State<AnimeRuleDiagnostics> createState() => _AnimeRuleDiagnosticsState();
}

typedef _Sample = ({AnimeKazumiRule rule, String text, Uri url, String ref});

AnimeRuleSearchResult _parseSearch(_Sample input) => parseSearchResponse(input.rule, input.text, input.url);

AnimeRuleChaptersResult _parseChapters(_Sample input) =>
    parseChaptersResponse(input.rule, input.text, input.url, sourceRef: input.ref);

class _AnimeRuleDiagnosticsState extends State<AnimeRuleDiagnostics> {
  TextEditingController get _keyword => widget.draft.keyword;
  TextEditingController get _search => widget.draft.searchSample;
  TextEditingController get _chapters => widget.draft.chaptersSample;
  AnimeRuleTestPort? get _port => widget.service.ports.ruleTest;
  bool get _online => widget.draft.online ?? _port != null;
  Completer<void>? _stop;
  AnimeRuleSearchResult? _matches;
  AnimeRuleChaptersResult? _lines;
  int _selection = 0;
  String? _status;
  String? _failure;

  @override
  void dispose() {
    _stop?.complete();
    widget.draft.testing = false;
    super.dispose();
  }

  void _clear({bool keepMatches = false}) {
    _stop?.complete();
    _stop = null;
    widget.draft.testing = false;
    if (!keepMatches) {
      _matches = null;
      _selection = 0;
    }
    _lines = null;
    _status = null;
    _failure = null;
  }

  Future<bool> _allow(AnimeRuleRequest request, String stage) async {
    if (!_online) return true;
    if (request.url.scheme != 'https') throw const FormatException();
    return showCampusConfirm(
      context,
      title: '允许草稿测试$stage？',
      message: '${request.method} ${request.url.origin}\n将向此来源发送$stage参数。请先检查请求内容。',
      action: '允许这次',
    );
  }

  Future<T> _parse<T>(T Function(_Sample) parser, _Sample sample) async {
    if (sample.text.isEmpty || sample.text.length > 128 * 1024) {
      throw const FormatException();
    }
    return sample.text.length > 4096 ? await compute(parser, sample) : parser(sample);
  }

  Future<void> _test({bool first = false, AnimeRuleSearchItem? item}) async {
    if (_stop != null) return;
    FocusScope.of(context).unfocus();
    final keyword = _keyword.text.trim();
    if (keyword.isEmpty) {
      showCampusToast(context, '请填写测试关键词');
      return;
    }
    final AnimeKazumiRule rule;
    try {
      final draft = widget.draft.build(saving: false, chapters: first || item != null);
      // 与实际安装保持一致，敏感请求头和第三方脚本不能进入测试端口。
      rule = _online ? importKazumiRules(exportRuleForShare(draft).json).single : draft;
    } on FormatException catch (error) {
      showCampusToast(context, error.message);
      return;
    }
    final stop = Completer<void>();
    var stage = item == null ? '搜索' : '分集';
    setState(() {
      _clear(keepMatches: item != null);
      _stop = stop;
      widget.draft.testing = true;
      _status = '正在测试$stage';
    });
    try {
      if (item == null) {
        final request = buildSearchRequest(rule, keyword);
        if (!await _allow(request, stage) || stop.isCompleted) return;
        final results = _online
            ? await _port!.testSearch(rule, keyword, stop.future)
            : await _parse(_parseSearch, (rule: rule, text: _search.text, url: request.url, ref: ''));
        if (stop.isCompleted) return;
        setState(() => _matches = results);
        if (!first || results.captchaDetected || results.items.isEmpty) return;
        item = results.items.first;
        stage = '分集';
        setState(() => _status = '正在测试分集');
      }
      final ref = item.sourceRef;
      final request = buildChaptersRequest(rule, ref);
      if (!await _allow(request, stage) || stop.isCompleted) return;
      final results = _online
          ? await _port!.testChapters(rule, ref, stop.future)
          : await _parse(_parseChapters, (rule: rule, text: _chapters.text, url: request.url, ref: ref));
      if (!stop.isCompleted) setState(() => _lines = results);
    } catch (error, stack) {
      if (stop.isCompleted) return;
      campusLog('[Anime] action=test_rule errorType=${error.runtimeType}\n$stack');
      setState(() => _failure = _online ? '$stage失败，请检查规则、网络和权限' : '$stage失败，请检查样本和解析路径');
    } finally {
      if (!stop.isCompleted) {
        setState(() {
          _stop = null;
          widget.draft.testing = false;
          _status = null;
        });
      }
    }
  }

  Widget _input(String key, String title, TextEditingController controller, {bool sample = false}) => Padding(
    padding: EdgeInsets.only(top: campusFieldGap(context)),
    child: TextField(
      key: ValueKey('rule.$key'),
      controller: controller,
      enabled: _stop == null,
      maxLines: sample ? 4 : 1,
      maxLength: sample ? 128 * 1024 : 512,
      autocorrect: false,
      enableSuggestions: false,
      smartDashesType: SmartDashesType.disabled,
      smartQuotesType: SmartQuotesType.disabled,
      decoration: InputDecoration(labelText: title, counterText: '', alignLabelWithHint: true),
      onChanged: (_) => setState(() => _clear(keepMatches: controller == _chapters)),
    ),
  );

  Widget _testCard() => CampusSurface(
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        CampusSegmented<bool>(
          values: const [true, false],
          selected: _online,
          label: (online) => online ? '联网' : '样本',
          onSelected: _stop != null ? null : (online) {
            if (online && _port == null) {
              showCampusToast(context, '当前工作区仅支持样本测试');
              return;
            }
            if (online != _online) {
              setState(() {
                _clear();
                widget.draft.online = online;
              });
            }
          },
        ),
        _input('keyword', '测试关键词', _keyword),
        if (!_online) ...[
          _input('searchSample', '搜索响应样本', _search, sample: true),
          _input('chaptersSample', '分集响应样本', _chapters, sample: true),
        ],
        const SizedBox(height: CampusGap.medium),
        if (_status case final status?) ...[
          Text(status, textAlign: TextAlign.center),
          FilledButton.icon(
            icon: const CampusProgressRing(size: 28, child: CampusIcon(CampusIcons.stop, size: 16)),
            label: const Text('停止测试'),
            onPressed: () => setState(() => _clear(keepMatches: true)),
          ),
        ] else
          Wrap(
            spacing: CampusGap.small,
            runSpacing: CampusGap.small,
            alignment: WrapAlignment.center,
            children: [
              FilledButton.icon(
                icon: const CampusIcon(CampusIcons.search),
                label: const Text('测试搜索'),
                onPressed: _test,
              ),
              FilledButton.icon(
                style: campusProminent,
                icon: const CampusIcon(CampusIcons.lab),
                label: const Text('联测首条'),
                onPressed: () => _test(first: true),
              ),
            ],
          ),
        if (_failure case final failure?)
          Padding(
            padding: const EdgeInsets.only(top: CampusGap.medium),
            child: Text(failure, style: TextStyle(color: CampusPalette.of(context).attentionText)),
          ),
      ],
    ),
  );

  Widget _log(String stage, List<AnimeRuleTrace> trace) => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    spacing: CampusGap.small,
    children: [
      Text(stage, style: Theme.of(context).textTheme.titleMedium),
      for (final entry in trace)
        Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          spacing: CampusGap.small,
          children: [
            CampusIcon(entry.step == 'warning' || entry.step == 'captcha' ? CampusIcons.warning : CampusIcons.logs, size: 18),
            Expanded(child: Text('${entry.step}  ${entry.message}')),
            Text('${entry.count}'),
          ],
        ),
    ],
  );

  Widget _hits(AnimeRuleSearchResult result) {
    final items = result.items;
    return CampusSurface(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        spacing: CampusGap.medium,
        children: [
          _log('搜索诊断', result.trace),
          if (!result.captchaDetected && items.isNotEmpty) ...[
            const Divider(height: CampusGap.tight),
            Text(items[_selection].name, maxLines: 2, overflow: TextOverflow.ellipsis),
            if (items.length > 1)
              Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  IconButton(
                    tooltip: '上一个结果',
                    onPressed: _stop == null && _selection > 0 ? () => _select(_selection - 1) : null,
                    icon: const CampusIcon(CampusIcons.previous),
                  ),
                  Flexible(child: Text('${_selection + 1} / ${items.length}')),
                  IconButton(
                    tooltip: '下一个结果',
                    onPressed: _stop == null && _selection + 1 < items.length ? () => _select(_selection + 1) : null,
                    icon: const CampusIcon(CampusIcons.next),
                  ),
                ],
              ),
            FilledButton.icon(
              onPressed: _stop == null ? () => _test(item: items[_selection]) : null,
              icon: const CampusIcon(CampusIcons.episodes),
              label: const Text('测试分集'),
            ),
          ],
        ],
      ),
    );
  }

  void _select(int index) => setState(() {
    _clear(keepMatches: true);
    _selection = index;
  });

  @override
  Widget build(BuildContext context) => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    spacing: CampusGap.medium,
    children: [
      _testCard(),
      if (_matches case final matches?) _hits(matches),
      if (_lines case final result?)
        CampusSurface(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            spacing: CampusGap.medium,
            children: [
              _log('分集诊断', result.trace),
              for (final road in result.roads.take(5))
                Text('${road.name}（${road.episodes.length} 集）', maxLines: 2, overflow: TextOverflow.ellipsis),
              if (result.roads.length > 5) Text('另有 ${result.roads.length - 5} 条线路'),
            ],
          ),
        ),
    ],
  );
}
