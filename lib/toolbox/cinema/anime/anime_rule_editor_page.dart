import 'dart:async';

import 'package:flutter/material.dart';

import 'package:superxd/domain/anime_kazumi_rule.dart';
import 'package:superxd/domain/campus_log.dart';
import 'package:superxd/theme/campus_glass_button.dart';
import 'package:superxd/theme/campus_glass_controls.dart';
import 'package:superxd/theme/campus_glass_tier.dart';
import 'package:superxd/theme/campus_icons.dart';
import 'package:superxd/theme/campus_motion.dart';
import 'package:superxd/theme/campus_palette.dart';
import 'package:superxd/theme/campus_segmented.dart';
import 'package:superxd/theme/campus_surface.dart';
import 'package:superxd/theme/campus_theme.dart';
import 'package:superxd/theme/campus_tokens.dart';
import 'package:superxd/theme/campus_transitions.dart';
import 'package:superxd/theme/scroll_edge_fade.dart';
import 'package:superxd/toolbox/cinema/anime/anime_rule_diagnostics.dart';
import 'package:superxd/toolbox/cinema/anime/anime_rule_draft.dart';
import 'package:superxd/toolbox/cinema/anime/anime_service.dart';
import 'package:superxd/toolbox/cinema/anime/anime_ui_kit.dart';

class AnimeRuleEditorPage extends StatefulWidget {
  const AnimeRuleEditorPage({
    super.key,
    required this.service,
    required this.onSave,
    this.initialRule,
    this.exportOnly = false,
    this.initialDiagnostics = false,
  });

  final AnimeService service;
  final AnimeKazumiRule? initialRule;
  final bool exportOnly;
  final bool initialDiagnostics;
  final Future<bool> Function(BuildContext context, AnimeKazumiRule rule) onSave;

  @override
  State<AnimeRuleEditorPage> createState() => _AnimeRuleEditorPageState();
}

enum _Section {
  basic('基本'),
  search('搜索'),
  chapters('选集'),
  playback('播放'),
  advanced('高级'),
  test('测试');

  const _Section(this.title);
  final String title;
}

class _AnimeRuleEditorPageState extends State<AnimeRuleEditorPage> {
  late final _draft = AnimeRuleDraft(widget.initialRule);
  late _Section _section = widget.initialDiagnostics ? _Section.test : _Section.basic;
  late final _pages = PageController(initialPage: _section.index);
  final _fields = <String, ({String label, FocusNode node})>{};
  String? _correction;
  final _webFlag = GlobalKey();
  bool _dirty = false;
  bool _saving = false;
  bool _leaving = false;
  String? _showHeaders;

  @override
  void dispose() {
    for (final field in _fields.values) {
      field.node.dispose();
    }
    _pages.dispose();
    _draft.dispose();
    super.dispose();
  }

  void _switch(_Section next) {
    if (_section == next) return;
    FocusScope.of(context).unfocus();
    setState(() {
      _showHeaders = null;
      _correction = null;
      _section = next;
    });
  }

  void _select(_Section next) {
    if (_section == next) return;
    if (CampusMotion.allowed(context)) {
      final delta = (next.index - _section.index).abs();
      unawaited(
        _pages.animateToPage(
          next.index,
          duration: Duration(milliseconds: delta > 1 ? 260 : 200),
          curve: Curves.easeOutCubic,
        ),
      );
    } else {
      _pages.jumpToPage(next.index);
    }
  }

  void _locate(String path) {
    final section = switch (path) {
      'name' || 'api' || 'baseURL' => _Section.basic,
      _ when path.startsWith('search') => _Section.search,
      'useWebview' => _Section.playback,
      _ when path.startsWith('chapterApiConfig.episodePage') || path == 'chapterApiConfig.variables' =>
        _Section.playback,
      _ when path.startsWith('chapter') => _Section.chapters,
      _ => _Section.advanced,
    };
    _pages.jumpToPage(section.index);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || _section != section) return;
      if (path == 'useWebview') {
        final field = _webFlag.currentContext;
        if (field != null) unawaited(Scrollable.ensureVisible(field, alignment: .5));
        return;
      }
      final node = _fields[path]?.node;
      if (node == null) return;
      final field = node.context;
      if (field != null && field.mounted) {
        unawaited(Scrollable.ensureVisible(field, alignment: .5));
        node.requestFocus();
      } else if (_correction != path) {
        // 两套配置随规则一起保存。单独露出隐藏的错误字段，避免擅自改回 API、POST 或分集格式。
        setState(() => _correction = path);
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted && _correction == path) node.requestFocus();
        });
      }
    });
  }

  Future<void> _save() async {
    if (_saving || _leaving) return;
    if (_draft.testing) {
      showCampusToast(context, '先停止或完成测试');
      return;
    }
    FocusScope.of(context).unfocus();
    final AnimeKazumiRule rule;
    try {
      rule = _draft.build(saving: true, chapters: true);
    } on FormatException catch (error) {
      if (error is AnimeRuleFieldError) _locate(error.path);
      showCampusToast(context, error.message);
      return;
    }
    setState(() => _saving = true);
    try {
      if (await widget.onSave(context, rule) && mounted) {
        showCampusToast(context, widget.exportOnly ? '已复制脱敏的 kazumi:// 链接' : '规则已保存');
        Navigator.pop(context, true);
      }
    } catch (error, stack) {
      campusLog('[Anime] action=save_rule errorType=${error.runtimeType}\n$stack');
      if (mounted) showCampusToast(context, widget.exportOnly ? '复制失败' : '规则保存失败');
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  Future<void> _back(bool popped, bool? result) async {
    if (popped || _saving || _leaving) return;
    _leaving = true;
    final discard = await showCampusConfirm(
      context,
      title: '放弃未保存的修改？',
      message: '离开后不会保留这份草稿。',
      action: '放弃修改',
      destructive: true,
    );
    if (!mounted) return;
    if (discard) Navigator.pop(context);
    _leaving = false;
  }

  void _set(String path, Object value) {
    if (value == _draft.value(path)) return;
    setState(() {
      _dirty = true;
      _correction = null;
      _draft.select(path, value);
    });
  }

  Widget _field(String path, String title, {String? hint, bool json = false, bool sensitive = false}) => Padding(
    padding: EdgeInsets.only(top: campusFieldGap(context)),
    child: TextField(
      key: ValueKey('rule.$path'),
      focusNode: _fields.putIfAbsent(path, () => (label: title, node: FocusNode())).node,
      controller: _draft.input(path, jsonLabel: json ? title : null),
      decoration: InputDecoration(
        labelText: title,
        hintText: hint,
        alignLabelWithHint: true,
        suffixIcon: sensitive
            ? IconButton(
                tooltip: _showHeaders == path ? '隐藏请求头' : '显示请求头',
                icon: CampusIcon(_showHeaders == path ? CampusIcons.eyeClosed : CampusIcons.eye),
                onPressed: () => setState(() => _showHeaders = _showHeaders == path ? null : path),
              )
            : null,
      ),
      obscureText: sensitive && _showHeaders != path,
      minLines: 1,
      maxLines: sensitive
          ? 1
          : json
          ? 4
          : 2,
      autocorrect: false,
      enableSuggestions: false,
      smartDashesType: SmartDashesType.disabled,
      smartQuotesType: SmartQuotesType.disabled,
      onChanged: (_) {
        if (!_dirty) setState(() => _dirty = true);
      },
    ),
  );

  Widget _flag(String path, String title, IconData icon) => CampusGlassScope(
    mode: CampusGlassMode.off,
    capped: false,
    child: CampusSwitchTile(
      contentPadding: EdgeInsets.zero,
      leading: CampusIcon(icon, color: CampusPalette.of(context).primary),
      title: Text(title),
      value: _draft.value(path)! as bool,
      onChanged: (value) => _set(path, value),
    ),
  );

  Widget _options<T extends Object>(String path, Map<T, String> options) {
    final selected = _draft.value(path);
    return CampusSegmented<T>(
      key: ValueKey(path),
      values: options.keys.toList(),
      selected: selected is T && options.containsKey(selected) ? selected : options.keys.first,
      label: (key) => options[key]!,
      onSelected: (key) => _set(path, key),
    );
  }

  Widget _card(String title, IconData icon, List<Widget> children) => CampusSurface(
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          spacing: CampusGap.small,
          children: [
            CampusIcon(icon, color: CampusPalette.of(context).primary, size: 22),
            Expanded(child: Text(title, style: Theme.of(context).textTheme.titleMedium)),
          ],
        ),
        const SizedBox(height: CampusGap.small),
        ...children,
      ],
    ),
  );

  List<Widget> _basic() => [
    _card('Kazumi 规则', CampusIcons.puzzle, [
      _field('name', '规则名称'),
      _field('baseURL', '站点地址', hint: 'https://'),
      _field('version', '版本'),
      _field('api', '兼容等级', hint: '1–10'),
      _field('type', '类型'),
    ]),
  ];

  Widget _request(String path, String variable) => _card('接口请求', CampusIcons.web, [
    _options('$path.method', const {'GET': 'GET', 'POST': 'POST'}),
    _field('$path.url', '接口地址', hint: 'https://…/$variable'),
    _field('$path.query', '查询参数 JSON', json: true),
    _field('$path.headers', '请求头 JSON', json: true, sensitive: true),
    if (_draft.value('$path.method') == 'POST') ...[
      const SizedBox(height: CampusGap.medium),
      _options('$path.bodyType', const {'none': '无', 'json': 'JSON', 'form': '表单'}),
      if (_draft.value('$path.bodyType') != 'none') _field('$path.body', '请求体 JSON', json: true),
    ],
  ]);

  static const _modes = {'xpath': 'XPath', 'api': 'API'};

  List<Widget> _search() => [
    _options('searchMode', _modes),
    if (_draft.value('searchMode') == 'api') ...[
      _request('searchApiConfig.request', '@keyword'),
      _card('搜索结果', CampusIcons.search, [
        _field('searchApiConfig.listPath', '搜索列表路径'),
        _field('searchApiConfig.namePath', '片名路径'),
        _field('searchApiConfig.sourcePath', '来源路径'),
        _field('searchApiConfig.sourceTemplate', '来源模板', hint: '/detail/@source'),
      ]),
    ] else
      _card('搜索请求与提取', CampusIcons.search, [
        _field('searchURL', '搜索地址', hint: '/search?q=@keyword'),
        _flag('usePost', '使用 POST', CampusIcons.send),
        _field('searchList', '搜索列表'),
        _field('searchName', '片名'),
        _field('searchResult', '来源链接'),
      ]),
  ];

  List<Widget> _chapters() => [
    _options('chapterMode', _modes),
    if (_draft.value('chapterMode') == 'api') ...[
      _request('chapterApiConfig.request', '@source'),
      _card('分集格式', CampusIcons.episodes, [
        _options('chapterApiConfig.format', const {'nested': '嵌套', 'delimited': '分隔'}),
        if (_draft.value('chapterApiConfig.format') == 'delimited') ...[
          _field('chapterApiConfig.roadNamesPath', '线路名称路径'),
          _field('chapterApiConfig.roadEpisodesPath', '线路分集路径'),
          _field('chapterApiConfig.roadSeparator', '线路分隔符'),
          _field('chapterApiConfig.episodeSeparator', '分集分隔符'),
          _field('chapterApiConfig.fieldSeparator', '字段分隔符'),
        ] else ...[
          _field('chapterApiConfig.roadsPath', '线路列表路径'),
          _field('chapterApiConfig.roadNamePath', '线路名称路径'),
          _field('chapterApiConfig.episodesPath', '分集列表路径'),
          _field('chapterApiConfig.episodeNamePath', '集名路径'),
          _field('chapterApiConfig.episodeUrlPath', '分集地址路径'),
        ],
      ]),
    ] else
      _card('线路与分集', CampusIcons.episodes, [_field('chapterRoads', '线路列表'), _field('chapterResult', '分集链接')]),
  ];

  List<Widget> _playback() => [
    if (_draft.value('chapterMode') == 'api')
      _card('播放页模板', CampusIcons.video, [
        _field('chapterApiConfig.episodePage.url', '播放页地址', hint: '/play/@episodeUrl'),
        _field('chapterApiConfig.episodePage.query', '播放页参数 JSON', json: true),
        _field('chapterApiConfig.variables', '变量路径 JSON', json: true),
      ]),
    _card('取流设置', CampusIcons.route, [
      KeyedSubtree(key: _webFlag, child: _flag('useWebview', '网页解析', CampusIcons.web)),
      if (_draft.value('useWebview') == true) _flag('useLegacyParser', '旧版解析', CampusIcons.restore),
      _flag('useNativePlayer', '使用原生播放器', CampusIcons.video),
      _flag('muliSources', '多线路', CampusIcons.episodes),
      _flag('adBlocker', '广告拦截', CampusIcons.filter),
      _field('userAgent', 'User-Agent'),
      _field('referer', 'Referer'),
    ]),
  ];

  List<Widget> _advanced() => [
    _card('验证方式', CampusIcons.shieldAlert, [
      _flag('antiCrawlerConfig.enabled', '检测验证码', CampusIcons.scan),
      const Text('captchaScript 已按安全策略禁用'),
      if (_draft.value('antiCrawlerConfig.enabled') == true) ...[
        const SizedBox(height: CampusGap.medium),
        _options('antiCrawlerConfig.captchaDetectType', const {1: 'XPath', 2: '文本', 3: '正则'}),
        _field('antiCrawlerConfig.captchaDetectValue', '检测内容'),
        const SizedBox(height: CampusGap.large),
        const Text('验证码类型'),
        _options('antiCrawlerConfig.captchaType', const {1: '图形验证码', 2: '点击验证', 3: '交互验证'}),
        _field('antiCrawlerConfig.captchaImage', '验证码图片'),
        _field('antiCrawlerConfig.captchaInput', '输入框'),
        _field('antiCrawlerConfig.captchaButton', '确认按钮'),
      ],
    ]),
  ];

  @override
  Widget build(BuildContext context) => PopScope<bool>(
    canPop: !_dirty && !_saving,
    onPopInvokedWithResult: _back,
    child: Scaffold(
      appBar: CampusModuleBar(
        title: Text(widget.initialRule == null ? '新建规则' : '编辑规则'),
        actions: [
          CampusGlassCircleButton(
            label: widget.exportOnly ? '复制规则' : '保存规则',
            size: 44,
            busy: _saving,
            onPressed: _saving ? null : _save,
            icon: CampusIcon(widget.exportOnly ? CampusIcons.copy : CampusIcons.check),
          ),
        ],
      ),
      body: SafeArea(
        bottom: false,
        child: AnimeContent(
          width: AnimeWidth.form,
          child: AbsorbPointer(
            absorbing: _saving,
            child: Column(
              children: [
                CampusTabs<_Section>(
                  values: _Section.values,
                  label: (section) => section.title,
                  selected: _section,
                  controller: _pages,
                  onSelected: _select,
                ),
                Expanded(
                  child: CampusSlideScope(
                    listenable: _pages,
                    child: PageView.builder(
                      controller: _pages,
                      onPageChanged: (index) => _switch(_Section.values[index]),
                      itemCount: _Section.values.length,
                      itemBuilder: (context, index) {
                      final section = _Section.values[index];
                      return CampusScrollFade(
                        child: SingleChildScrollView(
                          key: PageStorageKey(section),
                          keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
                          padding: campusScrollPadding(context, const EdgeInsets.all(CampusGap.large)),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.stretch,
                            spacing: CampusGap.medium,
                            children: [
                              if (_correction case final path? when _section == section)
                                _card('修正未启用的字段', CampusIcons.warning, [
                                  _field(path, _fields[path]!.label, json: true, sensitive: path.endsWith('.headers')),
                                ]),
                              ...switch (section) {
                                _Section.basic => _basic(),
                                _Section.search => _search(),
                                _Section.chapters => _chapters(),
                                _Section.playback => _playback(),
                                _Section.advanced => _advanced(),
                                _Section.test => [
                                  if (_section == _Section.test)
                                    AnimeRuleDiagnostics(service: widget.service, draft: _draft, onEdit: _locate),
                                ],
                              },
                            ],
                          ),
                        ),
                      );
                    },
                  ),
                ),
                ),
              ],
            ),
          ),
        ),
      ),
    ),
  );
}
