import 'package:flutter/material.dart';

import 'package:superxd/domain/anime_kazumi_rule.dart';
import 'package:superxd/domain/campus_log.dart';
import 'package:superxd/theme/campus_glass_button.dart';
import 'package:superxd/theme/campus_glass_controls.dart';
import 'package:superxd/theme/campus_glass_tier.dart';
import 'package:superxd/theme/campus_icons.dart';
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

class AnimeRuleEditorPage extends StatefulWidget {
  const AnimeRuleEditorPage({
    super.key,
    required this.service,
    required this.onSave,
    this.initialRule,
    this.exportOnly = false,
  });

  final AnimeService service;
  final AnimeKazumiRule? initialRule;
  final bool exportOnly;
  final Future<bool> Function(BuildContext context, AnimeKazumiRule rule) onSave;

  @override
  State<AnimeRuleEditorPage> createState() => _AnimeRuleEditorPageState();
}

enum _Section {
  basic('基本'),
  search('搜索'),
  chapters('分集'),
  protection('验证'),
  test('测试');

  const _Section(this.title);
  final String title;
}

class _AnimeRuleEditorPageState extends State<AnimeRuleEditorPage> {
  late final _draft = AnimeRuleDraft(widget.initialRule);
  _Section _section = _Section.basic;
  bool _dirty = false;
  bool _saving = false;
  bool _leaving = false;
  bool _showHeaders = false;

  @override
  void dispose() {
    _draft.dispose();
    super.dispose();
  }

  Future<void> _save() async {
    if (_saving || _leaving) return;
    if (_draft.testing) {
      showCampusToast(context, '请先停止或完成测试');
      return;
    }
    FocusScope.of(context).unfocus();
    final AnimeKazumiRule rule;
    try {
      rule = _draft.build(saving: true, chapters: true);
    } on FormatException catch (error) {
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
      _draft.select(path, value);
    });
  }

  Widget _field(String path, String title, {String? hint, bool json = false, bool sensitive = false}) => Padding(
    padding: EdgeInsets.only(top: campusFieldGap(context)),
    child: TextField(
      key: ValueKey('rule.$path'),
      controller: _draft.input(path, jsonLabel: json ? title : null),
      decoration: InputDecoration(
        labelText: title,
        hintText: hint,
        alignLabelWithHint: true,
        suffixIcon: sensitive
            ? IconButton(
                tooltip: _showHeaders ? '隐藏请求头' : '显示请求头',
                icon: CampusIcon(_showHeaders ? CampusIcons.eyeClosed : CampusIcons.eye),
                onPressed: () => setState(() => _showHeaders = !_showHeaders),
              )
            : null,
      ),
      obscureText: sensitive && !_showHeaders,
      minLines: 1,
      maxLines: sensitive ? 1 : json ? 4 : 2,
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
    _card('兼容字段', CampusIcons.settings, [
      _field('userAgent', 'User-Agent'),
      _field('referer', 'Referer'),
      _flag('muliSources', '多线路', CampusIcons.library),
      _flag('useWebview', '网页解析', CampusIcons.web),
      _flag('useNativePlayer', '原生播放', CampusIcons.video),
      _flag('useLegacyParser', '旧版解析', CampusIcons.restore),
      _flag('adBlocker', '过滤广告', CampusIcons.privacy),
      const Text('仅保留规则声明，实际能力取决于播放器和授权。'),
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
        _field('searchApiConfig.sourceTemplate', '来源模板 sourceTemplate', hint: '/detail/@source'),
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
        _options('chapterApiConfig.format', const {'nested': 'nested', 'delimited': 'delimited'}),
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
      _card('播放页模板', CampusIcons.video, [
        _field('chapterApiConfig.episodePage.url', '播放页 episodePage', hint: '/play/@episodeUrl'),
        _field('chapterApiConfig.episodePage.query', '播放页参数 JSON', json: true),
        _field('chapterApiConfig.variables', '变量路径 JSON', json: true),
      ]),
    ] else
      _card('线路与分集', CampusIcons.episodes, [
        _field('chapterRoads', '线路列表'),
        _field('chapterResult', '分集链接'),
      ]),
  ];

  List<Widget> _protection() => [
    _card('反爬检测', CampusIcons.shieldAlert, [
      _flag('antiCrawlerConfig.enabled', '检测验证码', CampusIcons.scan),
      const Text('captchaScript 已按安全策略禁用'),
      if (_draft.value('antiCrawlerConfig.enabled') == true) ...[
        const SizedBox(height: CampusGap.medium),
        _options('antiCrawlerConfig.captchaDetectType', const {1: 'XPath', 2: '文本', 3: '正则'}),
        _field('antiCrawlerConfig.captchaDetectValue', '检测内容'),
        const SizedBox(height: CampusGap.large),
        const Text('验证码类型'),
        _options('antiCrawlerConfig.captchaType', const {1: '1', 2: '2', 3: '3'}),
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
      appBar: AppBar(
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
        child: Align(
          alignment: Alignment.topCenter,
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 720),
            child: AbsorbPointer(
              absorbing: _saving,
              child: Column(children: [
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: CampusGap.large),
                  child: CampusSegmented<_Section>(
                    values: _Section.values,
                    label: (section) => section.title,
                    selected: _section,
                    onSelected: (section) {
                      FocusScope.of(context).unfocus();
                      setState(() {
                        _showHeaders = false;
                        _section = section;
                      });
                    },
                  ),
                ),
                Expanded(
                  child: CampusScrollFade(
                    key: ValueKey(_section),
                    child: SingleChildScrollView(
                      keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
                      padding: campusScrollPadding(context, const EdgeInsets.all(CampusGap.large)),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        spacing: CampusGap.medium,
                        children: switch (_section) {
                          _Section.basic => _basic(),
                          _Section.search => _search(),
                          _Section.chapters => _chapters(),
                          _Section.protection => _protection(),
                          _Section.test => [AnimeRuleDiagnostics(service: widget.service, draft: _draft)],
                        },
                      ),
                    ),
                  ),
                ),
              ]),
            ),
          ),
        ),
      ),
    ),
  );
}
