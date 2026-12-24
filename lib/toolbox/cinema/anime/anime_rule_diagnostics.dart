import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'package:superxd/domain/anime_kazumi_rule.dart';
import 'package:superxd/domain/anime_media_resolve.dart';
import 'package:superxd/domain/anime_rule_origins.dart';
import 'package:superxd/domain/anime_workspace_port.dart';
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
import 'package:superxd/theme/dot_separated_text.dart';
import 'package:superxd/toolbox/cinema/anime/anime_rule_draft.dart';
import 'package:superxd/toolbox/cinema/anime/anime_rule_test_port.dart';
import 'package:superxd/toolbox/cinema/anime/anime_service.dart';

/// 草稿测试不经过已安装源，也不改变启用状态。诊断结果只留在此栏。
class AnimeRuleDiagnostics extends StatefulWidget {
  const AnimeRuleDiagnostics({super.key, required this.service, required this.draft, this.onEdit});

  final AnimeService service;
  final AnimeRuleDraft draft;
  final ValueChanged<String>? onEdit;

  @override
  State<AnimeRuleDiagnostics> createState() => _AnimeRuleDiagnosticsState();
}

typedef _Sample = ({AnimeKazumiRule rule, String text, Uri url, String ref});

AnimeRuleSearchResult _parseSearch(_Sample input) => parseSearchResponse(input.rule, input.text, input.url);

AnimeRuleChaptersResult _parseChapters(_Sample input) =>
    parseChaptersResponse(input.rule, input.text, input.url, sourceRef: input.ref);

enum _Stage {
  search('搜索请求'),
  results('解析结果'),
  episodes('选集请求'),
  roads('解析线路'),
  stream('取流');

  const _Stage(this.title);
  final String title;
}

typedef _Report = ({String detail, String? field, bool failed});

// 片名与线路名只作屏幕选择提示。含请求、凭据或控制符的值整体隐藏，复制摘要只含固定文字和计数。
final _unsafe = RegExp(
  r'[\x00-\x1f\x7f<>?&=:/@%\\]|cookie|bearer|authorization|token|secret|password|session|api.?key|签名|令牌|密码',
  caseSensitive: false,
);

String _label(String raw, String fallback) {
  if (raw.length > 512 || raw.trim().isEmpty || _unsafe.hasMatch(raw)) return fallback;
  final value = raw.trim().characters;
  return value.length > 48 ? '${value.take(48)}…' : raw.trim();
}

// 仅展示解析器明确返回的统计，响应正文、未知诊断文案和地址不进入预览。
String _summary(List<AnimeRuleTrace> trace, {required bool search}) {
  final details = <String>[];
  for (final entry in trace.take(12)) {
    final count = entry.count;
    if (count <= 0) continue;
    switch (entry.step) {
      case 'listPath' || 'searchList':
        details.add('匹配 $count 项');
      case 'skip':
        details.add(search ? '缺名称或来源 $count 项' : '缺播放入口 $count 项');
      case 'empty':
        details.add('跳过空线路 $count 条');
      case 'warning':
        details.add('检查验证配置');
    }
  }
  return details.isEmpty ? '' : ' · ${details.join(' · ')}';
}

class _AnimeRuleDiagnosticsState extends State<AnimeRuleDiagnostics> {
  AnimeRuleDraft get _draft => widget.draft;
  TextEditingController get _keyword => _draft.keyword;
  TextEditingController get _search => _draft.searchSample;
  TextEditingController get _chapters => _draft.chaptersSample;
  AnimeRuleTestPort? get _port => widget.service.ports.ruleTest;
  bool get _online => _port != null && (_draft.online ?? true);
  Completer<void>? _stop;
  Future<void> Function()? _abortResolve;
  _Stage? _active;
  AnimeRuleSearchResult? _matches;
  AnimeRuleChaptersResult? _lines;
  int _selection = 0;
  int _road = 0;
  final _reports = <_Stage, _Report>{};

  @override
  void dispose() {
    _cancel();
    super.dispose();
  }

  void _cancel() {
    _stop?.complete();
    unawaited(_abortResolve?.call());
    _abortResolve = null;
    _stop = null;
    _active = null;
    _draft.testing = false;
  }

  void _finish(Completer<void> stop) {
    if (stop.isCompleted) return;
    setState(() {
      _stop = null;
      _active = null;
      _draft.testing = false;
    });
  }

  void _clear({bool keepMatches = false}) {
    _cancel();
    if (!keepMatches) {
      _matches = null;
      _selection = 0;
    }
    _lines = null;
    _road = 0;
    _reports.removeWhere((stage, _) => !keepMatches || stage.index >= _Stage.episodes.index);
  }

  void _report(_Stage step, String detail, {String? field, bool failed = false}) {
    _reports[step] = (detail: detail, field: field, failed: failed);
  }

  void _halt() => setState(() {
    if (_active case final stage?) _report(stage, '已停止');
    _cancel();
  });

  Future<bool> _allow(AnimeRuleRequest request, String stage) async {
    if (!_online) return true;
    if (request.url.scheme != 'https') throw const FormatException();
    return showCampusConfirm(
      context,
      title: '允许草稿测试$stage？',
      message: '${request.method} ${request.url.origin}\n将向此来源发送$stage参数。先检查请求内容。',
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
      showCampusToast(context, '填写测试关键词');
      return;
    }
    final stop = Completer<void>();
    var stage = item == null ? _Stage.search : _Stage.episodes;
    setState(() {
      _clear(keepMatches: item != null);
      _stop = stop;
      _draft.testing = true;
      _active = stage;
    });
    // 网关合并请求和解析，只报本机实测总耗时。计时排除等待用户确认的时间。
    final watch = Stopwatch();
    try {
      final draft = _draft.build(saving: false, chapters: first || item != null);
      final rule = _online ? importKazumiRules(exportRuleForShare(draft).json).single : draft;
      if (item == null) {
        final request = buildSearchRequest(rule, keyword);
        if (!await _allow(request, '搜索') || stop.isCompleted) return;
        watch.start();
        if (!_online) {
          _report(stage, '本机样本，未联网');
          stage = _Stage.results;
          setState(() => _active = stage);
        }
        final results = _online
            ? await _port!.testSearch(rule, keyword, stop.future)
            : await _parse(_parseSearch, (rule: rule, text: _search.text, url: request.url, ref: ''));
        if (stop.isCompleted) return;
        if (_online) _report(stage, '${request.method} 已返回');
        final empty = results.items.isEmpty || results.captchaDetected;
        final summary = results.captchaDetected ? '需要手动验证' : '${results.items.length} 个有效搜索结果';
        _report(
          _Stage.results,
          '$summary${_summary(results.trace, search: true)} · 共 ${watch.elapsedMilliseconds} ms',
          field: results.captchaDetected
              ? 'antiCrawlerConfig.captchaDetectValue'
              : empty
              ? _draft.searchListPath
              : null,
          failed: empty,
        );
        setState(() => _matches = results);
        if (!first || empty) return;
        watch
          ..stop()
          ..reset();
        item = results.items.first;
        stage = _Stage.episodes;
        setState(() => _active = stage);
      }
      final ref = item.sourceRef;
      final request = buildChaptersRequest(rule, ref);
      if (!await _allow(request, '选集') || stop.isCompleted) return;
      watch
        ..reset()
        ..start();
      if (!_online) {
        _report(stage, '本机样本，未联网');
        stage = _Stage.roads;
        setState(() => _active = stage);
      }
      final results = _online
          ? await _port!.testChapters(rule, ref, stop.future)
          : await _parse(_parseChapters, (rule: rule, text: _chapters.text, url: request.url, ref: ref));
      if (stop.isCompleted) return;
      if (_online) _report(stage, '${request.method} 已返回');
      final count = results.roads.fold(0, (sum, road) => sum + road.episodes.length);
      _report(
        _Stage.roads,
        '${results.roads.length} 条有效线路 · $count 个有效分集'
        '${_summary(results.trace, search: false)} · 共 ${watch.elapsedMilliseconds} ms',
        field: count == 0 ? _draft.chaptersListPath : null,
        failed: count == 0,
      );
      setState(() => _lines = results);
    } on AnimeRuleFieldError catch (error) {
      if (stop.isCompleted) return;
      final path = error.path;
      stage = switch (path) {
        _ when path.startsWith('searchApiConfig.request') || path == 'searchURL' => _Stage.search,
        _ when path.startsWith('search') => _Stage.results,
        _ when path.startsWith('chapterApiConfig.request') => _Stage.episodes,
        _ when path.startsWith('chapter') => _Stage.roads,
        _ => stage,
      };
      _report(stage, error.message, failed: true, field: path);
    } catch (error, stack) {
      if (stop.isCompleted) return;
      campusLog('[Anime] action=test_rule step=${stage.name} errorType=${error.runtimeType}\n$stack');
      final path = switch (stage) {
        _Stage.search => _draft.searchRequestPath,
        _Stage.results => _draft.searchListPath,
        _Stage.episodes => _draft.chaptersRequestPath,
        _Stage.roads => _draft.chaptersListPath,
        _Stage.stream => _draft.playbackPath,
      };
      final problem = _online ? '检查网络及规则字段' : '检查样本及规则字段';
      _report(stage, '$problem · 共 ${watch.elapsedMilliseconds} ms', field: path, failed: true);
    } finally {
      _finish(stop);
    }
  }

  Future<void> _stream(AnimeRuleEpisode episode) async {
    if (_stop != null) return;
    final stop = Completer<void>();
    setState(() {
      _reports.remove(_Stage.stream);
      _active = _Stage.stream;
      _draft.testing = true;
      _stop = stop;
    });
    final watch = Stopwatch()..start();
    void result(String text, {bool failed = false}) {
      if (!stop.isCompleted) {
        _report(
          _Stage.stream,
          '$text · ${watch.elapsedMilliseconds} ms',
          field: failed ? _draft.playbackPath : null,
          failed: failed,
        );
      }
    }

    try {
      final rule = _draft.build(saving: false, chapters: true);
      final origins = animeRuleOrigins(rule);
      final hosts = {for (final origin in origins) Uri.parse(origin).host};
      final page = campusPublicUrl(episode.url, allowedHosts: hosts);
      if (page == null || !origins.contains(page.origin)) {
        result('播放地址不在规则声明的来源内', failed: true);
        return;
      }
      final path = page.path.toLowerCase();
      if (path.endsWith('.m3u8') || path.endsWith('.mp4')) {
        final kind = path.endsWith('.mp4') ? 'MP4' : 'HLS';
        result('识别到 $kind 直链，未试播');
        return;
      }
      if (!_online) {
        result('样本含播放页，未联网取流');
        return;
      }
      final workspace = widget.service.workspace;
      if (!rule.useWebview) {
        _report(_Stage.stream, '规则未开启网页解析', failed: true, field: 'useWebview');
        return;
      }
      if (workspace is! AnimeGatewayPort || !workspace.mediaResolver.isSupported) {
        _report(_Stage.stream, '当前工作区无法解析播放页', failed: true);
        return;
      }
      final resolver = workspace.mediaResolver;
      // 草稿只授权本次确认的播放页主机，不带规则的请求头、脚本或其他域名。
      final input = AnimeMediaResolveRequest(
        episodePageUrl: page,
        allowedHosts: {page.host},
        useLegacyIframeParser: rule.useLegacyParser,
      );
      if (!input.isValid) {
        result('检查播放页地址', failed: true);
        return;
      }
      final confirmed = await showCampusConfirm(
        context,
        title: '允许草稿测试取流？',
        message: '将在隔离窗口访问 ${page.origin}，检查首集媒体地址。',
        action: '允许这次',
      );
      if (!confirmed || stop.isCompleted) return;
      if (WidgetsBinding.instance.lifecycleState != AppLifecycleState.resumed ||
          !mounted ||
          ModalRoute.of(context)?.isCurrent != true) {
        _report(_Stage.stream, '已停止');
        return;
      }
      Future<void> cancel() async {
        try {
          await resolver.cancel(input.sessionId).timeout(input.timeout);
        } catch (error, stack) {
          campusLog('[Anime] action=cancel_rule_resolve errorType=${error.runtimeType}\n$stack');
        }
      }

      void leave() {
        if (!stop.isCompleted) _halt();
      }

      final lifecycle = AppLifecycleListener(onHide: leave, onPause: leave);
      _abortResolve = cancel;
      try {
        watch.reset();
        final outcome = await resolver
            .resolve(input)
            .timeout(
              input.timeout,
              onTimeout: () async {
                await cancel();
                throw TimeoutException('取流超时');
              },
            );
        if (stop.isCompleted) return;
        final found = outcome.candidates
            .where(
              (c) =>
                  c.url.origin == page.origin && (c.format == AnimeMediaFormat.mp4 || c.format == AnimeMediaFormat.hls),
            )
            .length;
        if (outcome.status == AnimeMediaResolveStatus.found && found > 0) {
          result('找到 $found 个媒体地址，未试播');
        } else {
          final message = switch (outcome.status) {
            AnimeMediaResolveStatus.cancelled => '已停止',
            AnimeMediaResolveStatus.timedOut => '取流超时',
            AnimeMediaResolveStatus.blocked => '联网策略未允许网页解析',
            AnimeMediaResolveStatus.unsupported => '当前系统无法解析播放页',
            _ => '未发现可用媒体地址',
          };
          if (outcome.status == AnimeMediaResolveStatus.error || outcome.status == AnimeMediaResolveStatus.found) {
            result(message, failed: true);
          } else {
            _report(_Stage.stream, message, failed: outcome.status != AnimeMediaResolveStatus.cancelled);
          }
        }
      } finally {
        lifecycle.dispose();
        if (!stop.isCompleted) _abortResolve = null;
      }
    } catch (error, stack) {
      if (stop.isCompleted) return;
      campusLog('[Anime] action=test_rule_resolve errorType=${error.runtimeType}\n$stack');
      result(error is TimeoutException ? '取流超时' : '取流失败', failed: true);
    } finally {
      _finish(stop);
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
        if (_port != null)
          CampusSegmented<bool>(
            values: const [true, false],
            selected: _online,
            label: (online) => online ? '联网' : '样本',
            onSelected: _stop != null
                ? null
                : (online) {
                    if (online != _online) {
                      setState(() {
                        _clear();
                        _draft.online = online;
                      });
                    }
                  },
          )
        else
          Text('本机样本', style: Theme.of(context).textTheme.titleMedium),
        _input('keyword', '测试关键词', _keyword),
        if (!_online) ...[
          _input('searchSample', '搜索响应样本', _search, sample: true),
          _input('chaptersSample', '选集响应样本', _chapters, sample: true),
        ],
        const SizedBox(height: CampusGap.medium),
        if (_active != null)
          _stopButton()
        else
          Wrap(
            spacing: CampusGap.small,
            runSpacing: CampusGap.small,
            alignment: WrapAlignment.center,
            children: [
              FilledButton.icon(
                style: campusProminent,
                icon: const CampusIcon(CampusIcons.search),
                label: const Text('测试搜索'),
                onPressed: _test,
              ),
              FilledButton.icon(
                icon: const CampusIcon(CampusIcons.lab),
                label: const Text('联测首条'),
                onPressed: () => _test(first: true),
              ),
            ],
          ),
      ],
    ),
  );

  Widget _stopButton() => FilledButton.icon(
    icon: const CampusProgressRing(size: 28, child: CampusIcon(CampusIcons.stop, size: 16)),
    label: const Text('停止测试'),
    onPressed: _halt,
  );

  Future<void> _copyReport() async {
    // 不拼接网关 trace、响应、番名、用户填写的 URL 或任何请求参数。
    final summary = [
      for (final stage in _Stage.values)
        if (_reports[stage] case final report?) '${stage.title} · ${report.detail}',
    ].join('\n');
    try {
      await Clipboard.setData(ClipboardData(text: summary));
      if (mounted) showCampusToast(context, '已复制脱敏诊断');
    } catch (error, stack) {
      campusLog('[Anime] action=copy_rule_report errorType=${error.runtimeType}\n$stack');
      if (mounted) showCampusToast(context, '复制失败');
    }
  }

  Widget _step(_Stage stage) {
    final palette = CampusPalette.of(context);
    final report = _reports[stage];
    final active = _active == stage;
    final failed = report?.failed ?? false;
    final color = failed ? palette.attentionText : palette.onSurfaceVariant;
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      spacing: CampusGap.medium,
      children: [
        if (active)
          const CampusProgressRing(size: 24, child: SizedBox.shrink())
        else
          CampusIcon(
            failed
                ? CampusIcons.warning
                : report == null
                ? CampusIcons.history
                : report.detail == '已停止'
                ? CampusIcons.stop
                : CampusIcons.success,
            color: color,
            size: 24,
          ),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            spacing: CampusGap.tight,
            children: [
              Text(stage.title, style: Theme.of(context).textTheme.titleMedium),
              DotSeparatedText(
                active ? '正在测试' : report?.detail ?? '等待测试',
                style: Theme.of(context).textTheme.bodyMedium
                    ?.copyWith(color: color, fontFeatures: const [FontFeature.tabularFigures()]),
              ),
              if (report?.field case final path? when widget.onEdit != null)
                FilledButton.icon(
                  onPressed: () => widget.onEdit!(path),
                  icon: const CampusIcon(CampusIcons.edit),
                  label: Text('检查 ${path.split('.').last}'),
                ),
            ],
          ),
        ),
      ],
    );
  }

  Widget _selector({
    required int count,
    required int selected,
    required String title,
    required String itemName,
    required ValueChanged<int> onChanged,
  }) => Column(
    spacing: CampusGap.small,
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      Text(title, textAlign: TextAlign.center, style: Theme.of(context).textTheme.titleMedium),
      if (count > 1)
        Row(
          mainAxisAlignment: MainAxisAlignment.spaceBetween,
          children: [
            IconButton(
              tooltip: '上一个$itemName',
              onPressed: _stop == null && selected > 0 ? () => onChanged(selected - 1) : null,
              icon: const CampusIcon(CampusIcons.previous),
            ),
            Flexible(child: Text('${selected + 1} / $count')),
            IconButton(
              tooltip: '下一个$itemName',
              onPressed: _stop == null && selected + 1 < count ? () => onChanged(selected + 1) : null,
              icon: const CampusIcon(CampusIcons.next),
            ),
          ],
        ),
    ],
  );

  Widget _hits(List<AnimeRuleSearchItem> items) => Column(
    spacing: CampusGap.small,
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      _selector(
        count: items.length,
        selected: _selection,
        itemName: '结果',
        title: _label(items[_selection].name, '结果 ${_selection + 1}'),
        onChanged: (index) => setState(() {
          _clear(keepMatches: true);
          _selection = index;
        }),
      ),
      FilledButton.icon(
        onPressed: _stop == null ? () => _test(item: items[_selection]) : null,
        icon: const CampusIcon(CampusIcons.episodes),
        label: const Text('测试选集'),
      ),
    ],
  );

  Widget _roads(List<AnimeRuleRoad> roads) {
    final episodes = roads[_road].episodes;
    return Column(
      spacing: CampusGap.small,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _selector(
          count: roads.length,
          selected: _road,
          itemName: '线路',
          title: '${_label(roads[_road].name, '线路 ${_road + 1}')}（${episodes.length} 集）',
          onChanged: (value) => setState(() {
            _road = value;
            _reports.remove(_Stage.stream);
          }),
        ),
        if (episodes.isNotEmpty)
          FilledButton.icon(
            onPressed: _stop == null ? () => _stream(episodes.first) : null,
            icon: const CampusIcon(CampusIcons.video),
            label: Text(_online ? '测试首集取流' : '检查首集入口'),
          ),
      ],
    );
  }

  @override
  Widget build(BuildContext context) => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    spacing: CampusGap.medium,
    children: [
      _testCard(),
      CampusSurface(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          spacing: CampusGap.medium,
          children: [
            Row(
              children: [
                Expanded(child: Text('诊断台', style: Theme.of(context).textTheme.titleMedium)),
                if (_reports.isNotEmpty && _stop == null)
                  IconButton(tooltip: '复制脱敏诊断', icon: const CampusIcon(CampusIcons.copy), onPressed: _copyReport),
              ],
            ),
            for (final stage in _Stage.values) ...[
              const Divider(height: CampusGap.tight),
              _step(stage),
              if (_matches case AnimeRuleSearchResult(captchaDetected: false, items: final items)
                  when stage == _Stage.results && items.isNotEmpty)
                _hits(items),
              if (_lines case AnimeRuleChaptersResult(roads: final roads)
                  when stage == _Stage.roads && roads.isNotEmpty)
                _roads(roads),
            ],
          ],
        ),
      ),
    ],
  );
}
