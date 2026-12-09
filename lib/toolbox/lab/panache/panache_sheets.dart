import 'dart:async';

import 'package:flutter/material.dart';

import 'package:superxd/theme/campus_glass_button.dart';
import 'package:superxd/theme/campus_glass_controls.dart';
import 'package:superxd/theme/campus_icons.dart';
import 'package:superxd/theme/campus_loading.dart';
import 'package:superxd/theme/campus_palette.dart';
import 'package:superxd/theme/campus_segmented.dart';
import 'package:superxd/theme/campus_theme.dart';
import 'package:superxd/theme/campus_tokens.dart';
import 'package:superxd/theme/campus_transitions.dart';
import 'package:superxd/theme/dot_separated_text.dart';
import 'package:superxd/toolbox/lab/panache/panache_models.dart';
import 'package:superxd/toolbox/lab/panache/panache_service.dart';
import 'package:superxd/toolbox/lab/panache/panache_vault.dart';

// 弹层顶部固定标题行，下面滚动区放表单或列表，避免半模态下内容超出视口。
Widget _sheetFrame(
  BuildContext context, {
  required String title,
  required Widget child,
}) => CampusSheetPanel(
  child: Column(
    mainAxisSize: MainAxisSize.min,
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      Padding(
        padding: const EdgeInsets.fromLTRB(CampusGap.large, CampusGap.tight, CampusGap.small, CampusGap.small),
        child: Row(
          children: [
            Expanded(child: Text(title, style: Theme.of(context).textTheme.titleLarge)),
            IconButton(
              tooltip: '关闭',
              onPressed: () => Navigator.pop(context),
              icon: const CampusIcon(CampusIcons.close),
            ),
          ],
        ),
      ),
      Flexible(
        child: SingleChildScrollView(
          padding: const EdgeInsets.fromLTRB(CampusGap.large, 0, CampusGap.large, CampusGap.large),
          child: child,
        ),
      ),
    ],
  ),
);

// 首次使用「手写文档」前的单独授权说明：写明内容去向、服务端临时保留时间与本机可清除范围。
Future<bool> showPanacheConsentSheet(
  BuildContext context, {
  required String serverLabel,
}) async {
  final agreed = await showCampusSheet<bool>(
    context: context,
    builder: (context) => _sheetFrame(
      context,
      title: '使用手写文档',
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          // 长文案：首次使用外部自建手写服务前的知情同意说明，必须交代数据去向与清理方式。
          Text(
            '你输入的正文、导入的文档、纸张照片与自定义字体会发往当前配置的手写服务（$serverLabel）生成手写页。',
            style: const TextStyle(fontSize: CampusFontSize.body),
          ),
          const SizedBox(height: CampusGap.small),
          // 长文案：说明服务端临时产物保留期限与本机数据清理边界。
          Text(
            '服务端仅在渲染与下载期间临时保留结果，30 分钟后自动清理；草稿、预设与自定义令牌只存在本机，随时可在实验室左滑「清除数据」删除并撤回同意。',
            style: TextStyle(
              fontSize: CampusFontSize.secondary,
              color: CampusPalette.of(context).onSurfaceVariant,
            ),
          ),
          const SizedBox(height: CampusGap.large),
          Row(
            children: [
              Expanded(
                child: OutlinedButton(
                  onPressed: () => Navigator.pop(context, false),
                  child: const Text('取消'),
                ),
              ),
              const SizedBox(width: CampusGap.medium),
              Expanded(
                child: FilledButton(
                  style: campusProminent,
                  onPressed: () => Navigator.pop(context, true),
                  child: const Text('同意并继续'),
                ),
              ),
            ],
          ),
        ],
      ),
    ),
  );
  return agreed == true;
}

// 服务设置弹层：查看当前连接来源，覆盖填写自建 Panache 服务地址与访问令牌，验证可用后落盘至系统安全存储。
Future<bool> showPanacheServerSheet(
  BuildContext context, {
  required PanacheService service,
}) async {
  final existing = await service.customConfig();
  if (!context.mounted) return false;
  final changed = await showCampusSheet<bool>(
    context: context,
    builder: (context) => _PanacheServerSheet(service: service, initial: existing),
  );
  return changed == true;
}

class _PanacheServerSheet extends StatefulWidget {
  const _PanacheServerSheet({required this.service, required this.initial});
  final PanacheService service;
  final PanacheCustomConfig? initial;

  @override
  State<_PanacheServerSheet> createState() => _PanacheServerSheetState();
}

class _PanacheServerSheetState extends State<_PanacheServerSheet> {
  late final _url = TextEditingController(text: widget.initial?.url ?? '');
  late final _token = TextEditingController(text: widget.initial?.token ?? '');
  bool _obscure = true;
  bool _busy = false;
  String? _error;
  Completer<void>? _cancel;

  @override
  void dispose() {
    _cancel?.complete();
    _url.dispose();
    _token.dispose();
    super.dispose();
  }

  Future<void> _save() async {
    if (_busy) return;
    final cancel = Completer<void>();
    _cancel = cancel;
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final health = await widget.service.saveCustomServer(_url.text, _token.text, cancel: cancel.future);
      if (!mounted) return;
      final suffix = health.version.isEmpty ? '' : '（v${health.version}）';
      showCampusToast(context, '已连接自定义服务$suffix');
      Navigator.pop(context, true);
    } on PanacheException catch (error) {
      if (mounted) setState(() => _error = error.message);
    } finally {
      if (mounted) setState(() => _busy = false);
      if (identical(_cancel, cancel)) _cancel = null;
    }
  }

  Future<void> _reset() async {
    if (_busy) return;
    await widget.service.resetCustomServer();
    if (!mounted) return;
    showCampusToast(context, widget.service.hasDefaultEndpoint ? '已恢复内置默认服务' : '已清除自定义服务');
    Navigator.pop(context, true);
  }

  @override
  Widget build(BuildContext context) {
    final palette = CampusPalette.of(context);
    final hasCustom = widget.initial != null;
    final statusText = hasCustom
        ? '当前：自定义服务'
        : widget.service.hasDefaultEndpoint
        ? '当前：内置默认服务'
        : '当前：未配置';
    return _sheetFrame(
      context,
      title: '服务设置',
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(
            statusText,
            style: TextStyle(fontSize: CampusFontSize.secondary, color: palette.onSurfaceVariant),
          ),
          SizedBox(height: campusFieldGap(context)),
          TextField(
            controller: _url,
            enabled: !_busy,
            keyboardType: TextInputType.url,
            style: const TextStyle(fontSize: CampusFontSize.body),
            decoration: const InputDecoration(
              labelText: '服务地址',
              hintText: 'https://example.com:8443',
            ),
            onChanged: (_) {
              if (_error != null) setState(() => _error = null);
            },
          ),
          SizedBox(height: campusFieldGap(context)),
          TextField(
            controller: _token,
            enabled: !_busy,
            obscureText: _obscure,
            style: const TextStyle(fontSize: CampusFontSize.body),
            decoration: InputDecoration(
              labelText: '访问令牌',
              hintText: '至少 32 位令牌',
              suffixIcon: IconButton(
                tooltip: _obscure ? '显示令牌' : '隐藏令牌',
                onPressed: () => setState(() => _obscure = !_obscure),
                icon: CampusIcon(_obscure ? CampusIcons.eye : CampusIcons.eyeClosed),
              ),
            ),
            onChanged: (_) {
              if (_error != null) setState(() => _error = null);
            },
          ),
          if (_error != null) ...[
            const SizedBox(height: CampusGap.small),
            Text(_error!, style: TextStyle(fontSize: CampusFontSize.secondary, color: palette.danger)),
          ],
          const SizedBox(height: CampusGap.large),
          Row(
            children: [
              if (hasCustom) ...[
                Expanded(
                  child: OutlinedButton(
                    onPressed: _busy ? null : _reset,
                    child: Text(widget.service.hasDefaultEndpoint ? '恢复默认' : '清除配置'),
                  ),
                ),
                const SizedBox(width: CampusGap.medium),
              ],
              Expanded(
                child: FilledButton(
                  style: campusProminent,
                  onPressed: _busy ? null : _save,
                  child: CampusBusyContent(
                    busy: _busy,
                    label: '验证并保存',
                    busyLabel: '验证中',
                    icon: const CampusIcon(CampusIcons.check),
                  ),
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }
}

// 排版参数与预设弹层：调整字体、纸张尺寸、字号/行距/字距/页边距、墨色透明度、自然扰动与命名预设。
Future<void> showPanacheStyleSheet(
  BuildContext context, {
  required PanacheSettings initial,
  required List<String> fonts,
  required String? customFontName,
  required Future<String?> Function() onPickCustomFont,
  required VoidCallback onClearCustomFont,
  required ValueChanged<PanacheSettings> onChanged,
  required List<PanacheNamedPreset> presets,
  required Future<List<PanacheNamedPreset>> Function(String name, PanacheSettings settings) onSavePreset,
  required Future<List<PanacheNamedPreset>> Function(String id) onDeletePreset,
}) => showCampusSheet<void>(
  context: context,
  builder: (context) => _PanacheStyleSheet(
    initial: initial,
    fonts: fonts,
    customFontName: customFontName,
    onPickCustomFont: onPickCustomFont,
    onClearCustomFont: onClearCustomFont,
    onChanged: onChanged,
    presets: presets,
    onSavePreset: onSavePreset,
    onDeletePreset: onDeletePreset,
  ),
);

class _PanacheStyleSheet extends StatefulWidget {
  const _PanacheStyleSheet({
    required this.initial,
    required this.fonts,
    required this.customFontName,
    required this.onPickCustomFont,
    required this.onClearCustomFont,
    required this.onChanged,
    required this.presets,
    required this.onSavePreset,
    required this.onDeletePreset,
  });

  final PanacheSettings initial;
  final List<String> fonts;
  final String? customFontName;
  final Future<String?> Function() onPickCustomFont;
  final VoidCallback onClearCustomFont;
  final ValueChanged<PanacheSettings> onChanged;
  final List<PanacheNamedPreset> presets;
  final Future<List<PanacheNamedPreset>> Function(String name, PanacheSettings settings) onSavePreset;
  final Future<List<PanacheNamedPreset>> Function(String id) onDeletePreset;

  @override
  State<_PanacheStyleSheet> createState() => _PanacheStyleSheetState();
}

class _PanacheStyleSheetState extends State<_PanacheStyleSheet> {
  late PanacheSettings _settings = widget.initial;
  late List<PanacheNamedPreset> _presets = widget.presets;
  late String? _customFontName = widget.customFontName;

  void _update(PanacheSettings next) {
    setState(() => _settings = next);
    widget.onChanged(next);
  }

  String _fontLabel(String filename) => filename.replaceFirst(RegExp(r'\.(ttf|otf|ttc)$', caseSensitive: false), '');

  Future<void> _promptSavePreset() async {
    if (_presets.length >= panachePresetLimit) {
      showCampusToast(context, '最多保存 $panachePresetLimit 组预设');
      return;
    }
    final name = await showCampusDialog<String>(
      context: context,
      builder: (_) => const _PanachePresetNameDialog(),
    );
    if (name == null || name.isEmpty || !mounted) return;
    final next = await widget.onSavePreset(name, _settings);
    if (mounted) {
      setState(() => _presets = next);
      showCampusToast(context, '已保存预设「$name」');
    }
  }

  Future<void> _confirmDeletePreset(PanacheNamedPreset preset) async {
    final confirmed = await showCampusConfirm(
      context,
      title: '删除预设？',
      message: '将移除预设「${preset.name}」。',
      action: '删除',
      destructive: true,
    );
    if (!confirmed || !mounted) return;
    final next = await widget.onDeletePreset(preset.id);
    if (mounted) setState(() => _presets = next);
  }

  Widget _sliderRow({
    required String title,
    required String valueText,
    required double value,
    required double min,
    required double max,
    required ValueChanged<double> onChanged,
  }) {
    final normalized = ((value - min) / (max - min)).clamp(0.0, 1.0);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          children: [
            Expanded(child: Text(title, style: const TextStyle(fontSize: CampusFontSize.secondary))),
            Text(
              valueText,
              style: TextStyle(
                fontSize: CampusFontSize.secondary,
                color: CampusPalette.of(context).onSurfaceVariant,
              ),
            ),
          ],
        ),
        CampusSlider(
          value: normalized,
          label: '$title $valueText',
          onChanged: (ratio) => onChanged(min + ratio * (max - min)),
        ),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    final palette = CampusPalette.of(context);
    final selectedFont = _settings.fontOption ?? (widget.fonts.isNotEmpty ? widget.fonts.first : null);
    return _sheetFrame(
      context,
      title: '排版参数与预设',
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text('手写字体', style: Theme.of(context).textTheme.titleMedium),
          const SizedBox(height: CampusGap.small),
          if (widget.fonts.isNotEmpty)
            Wrap(
              spacing: CampusGap.small,
              runSpacing: CampusGap.small,
              children: [
                for (final font in widget.fonts)
                  CampusGlassChip(
                    label: _fontLabel(font),
                    selected: _customFontName == null && selectedFont == font,
                    onSelected: (_) {
                      if (_customFontName != null) {
                        widget.onClearCustomFont();
                        setState(() => _customFontName = null);
                      }
                      _update(_settings.copyWith(fontOption: font));
                    },
                  ),
              ],
            ),
          const SizedBox(height: CampusGap.small),
          Wrap(
            spacing: CampusGap.small,
            runSpacing: CampusGap.small,
            children: [
              OutlinedButton.icon(
                onPressed: () async {
                  final picked = await widget.onPickCustomFont();
                  if (picked != null && mounted) setState(() => _customFontName = picked);
                },
                icon: const CampusIcon(CampusIcons.installFile),
                label: Text(_customFontName == null ? '上传字体' : '更换字体'),
              ),
              if (_customFontName != null)
                TextButton.icon(
                  onPressed: () {
                    widget.onClearCustomFont();
                    setState(() => _customFontName = null);
                  },
                  icon: const CampusIcon(CampusIcons.close),
                  label: Text('移除「$_customFontName」'),
                ),
            ],
          ),
          const SizedBox(height: CampusGap.medium),
          Text('英文手写字体', style: Theme.of(context).textTheme.titleMedium),
          const SizedBox(height: CampusGap.small),
          Wrap(
            spacing: CampusGap.small,
            runSpacing: CampusGap.small,
            children: [
              for (final latin in PanacheLatinFont.values)
                CampusGlassChip(
                  label: latin.label,
                  selected: _settings.latinFont == latin,
                  onSelected: (_) => _update(_settings.copyWith(latinFont: latin)),
                ),
            ],
          ),
          if (_settings.latinFont != PanacheLatinFont.none)
            CampusSwitchTile(
              contentPadding: EdgeInsets.zero,
              title: const Text('数字跟随英文字体'),
              value: _settings.latinDigits,
              onChanged: (v) => _update(_settings.copyWith(latinDigits: v)),
            ),
          const SizedBox(height: CampusGap.large),
          if (_settings.paper != PanachePaperPreset.photo) ...[
            Text('纸张尺寸', style: Theme.of(context).textTheme.titleMedium),
            const SizedBox(height: CampusGap.small),
            CampusSegmented<PanacheSizePreset>(
              values: PanacheSizePreset.values,
              label: (item) => item.label,
              selected: _settings.size,
              onSelected: (value) => _update(_settings.copyWith(size: value)),
            ),
            const SizedBox(height: CampusGap.large),
          ],
          Text('字号与间距', style: Theme.of(context).textTheme.titleMedium),
          const SizedBox(height: CampusGap.small),
          _sliderRow(
            title: '字号',
            valueText: '${_settings.fontSize.round()} px',
            value: _settings.fontSize,
            min: 32,
            max: 180,
            onChanged: (v) {
              final nextLine = _settings.lineSpacing < v + 12 ? v + 12 : _settings.lineSpacing;
              _update(_settings.copyWith(fontSize: v, lineSpacing: nextLine));
            },
          ),
          _sliderRow(
            title: '行距',
            valueText: '${_settings.lineSpacing.round()} px',
            value: _settings.lineSpacing,
            min: 48,
            max: 320,
            onChanged: (v) => _update(_settings.copyWith(lineSpacing: v)),
          ),
          _sliderRow(
            title: '字距',
            valueText: '${_settings.wordSpacing.round()} px',
            value: _settings.wordSpacing,
            min: -6,
            max: 24,
            onChanged: (v) => _update(_settings.copyWith(wordSpacing: v)),
          ),
          _sliderRow(
            title: '左右边距',
            valueText: '${_settings.leftMargin.round()} px',
            value: _settings.leftMargin,
            min: 20,
            max: 400,
            onChanged: (v) => _update(_settings.copyWith(leftMargin: v, rightMargin: v)),
          ),
          _sliderRow(
            title: '上下边距',
            valueText: '${_settings.topMargin.round()} px',
            value: _settings.topMargin,
            min: 20,
            max: 500,
            onChanged: (v) => _update(_settings.copyWith(topMargin: v, bottomMargin: v)),
          ),
          const SizedBox(height: CampusGap.medium),
          Text('笔迹与墨水', style: Theme.of(context).textTheme.titleMedium),
          const SizedBox(height: CampusGap.small),
          Wrap(
            spacing: CampusGap.small,
            runSpacing: CampusGap.small,
            children: [
              for (final swatch in panacheInkSwatches)
                CampusGlassChip(
                  label: swatch.label,
                  selected: _settings.inkId == swatch.id,
                  leading: DecoratedBox(
                    decoration: BoxDecoration(
                      color: Color(swatch.argb),
                      shape: BoxShape.circle,
                      border: Border.all(color: palette.surfaceBorder),
                    ),
                    child: const SizedBox.square(dimension: CampusGap.medium),
                  ),
                  onSelected: (_) => _update(_settings.copyWith(inkId: swatch.id)),
                ),
            ],
          ),
          const SizedBox(height: CampusGap.small),
          _sliderRow(
            title: '墨水浓淡',
            valueText: '${_settings.inkOpacity}%',
            value: _settings.inkOpacity.toDouble(),
            min: 40,
            max: 100,
            onChanged: (v) => _update(_settings.copyWith(inkOpacity: v.round())),
          ),
          _sliderRow(
            title: '笔画粗细',
            valueText: _settings.inkThickness == 0
                ? '默认'
                : '${_settings.inkThickness > 0 ? '+' : ''}${_settings.inkThickness.toStringAsFixed(1)}',
            value: _settings.inkThickness,
            min: -2,
            max: 2,
            onChanged: (v) => _update(_settings.copyWith(inkThickness: v)),
          ),
          _sliderRow(
            title: '笔迹柔化',
            valueText: _settings.inkSoftness == 0 ? '关闭' : _settings.inkSoftness.toStringAsFixed(1),
            value: _settings.inkSoftness,
            min: 0,
            max: 2,
            onChanged: (v) => _update(_settings.copyWith(inkSoftness: v)),
          ),
          _sliderRow(
            title: '成品轻柔焦',
            valueText: _settings.exportBlurPx == 0 ? '关闭' : '${_settings.exportBlurPx.toStringAsFixed(1)} px',
            value: _settings.exportBlurPx,
            min: 0,
            max: 2,
            onChanged: (v) => _update(_settings.copyWith(exportBlurPx: v)),
          ),
          _sliderRow(
            title: '手写自然度',
            valueText: '${(_settings.naturalness * 100).round()}%',
            value: _settings.naturalness,
            min: 0,
            max: 1,
            onChanged: (v) => _update(_settings.copyWith(naturalness: v)),
          ),
          const SizedBox(height: CampusGap.small),
          CampusSwitchTile(
            contentPadding: EdgeInsets.zero,
            title: const Text('自动整理 Markdown 与公式'),
            value: _settings.autoFormat,
            onChanged: (v) => _update(_settings.copyWith(autoFormat: v)),
          ),
          CampusSwitchTile(
            contentPadding: EdgeInsets.zero,
            title: const Text('自然涂改痕迹'),
            value: _settings.strikethrough,
            onChanged: (v) => _update(_settings.copyWith(strikethrough: v)),
          ),
          CampusSwitchTile(
            contentPadding: EdgeInsets.zero,
            title: const Text('段落首行缩进'),
            value: _settings.firstLineIndent,
            onChanged: (v) => _update(_settings.copyWith(firstLineIndent: v)),
          ),
          CampusSwitchTile(
            contentPadding: EdgeInsets.zero,
            title: const Text('英文单词自然间距'),
            value: _settings.englishSpacing,
            onChanged: (v) => _update(_settings.copyWith(englishSpacing: v)),
          ),
          CampusSwitchTile(
            contentPadding: EdgeInsets.zero,
            title: const Text('等宽字符排版'),
            value: _settings.monospaced,
            onChanged: (v) => _update(_settings.copyWith(monospaced: v)),
          ),
          if (_settings.paper == PanachePaperPreset.grid)
            CampusSwitchTile(
              contentPadding: EdgeInsets.zero,
              title: const Text('方格逐字对齐'),
              value: _settings.gridLayout,
              onChanged: (v) => _update(_settings.copyWith(gridLayout: v)),
            ),
          CampusSwitchTile(
            contentPadding: EdgeInsets.zero,
            title: const Text('作业排版风格'),
            value: _settings.layoutStyle == PanacheLayoutStyle.homework,
            onChanged: (v) => _update(
              _settings.copyWith(layoutStyle: v ? PanacheLayoutStyle.homework : PanacheLayoutStyle.standard),
            ),
          ),
          CampusSwitchTile(
            contentPadding: EdgeInsets.zero,
            title: const Text('数学公式舒展书写'),
            value: _settings.mathStyle == PanacheMathStyle.loose,
            onChanged: (v) => _update(
              _settings.copyWith(mathStyle: v ? PanacheMathStyle.loose : PanacheMathStyle.neat),
            ),
          ),
          if (_settings.paper == PanachePaperPreset.photo)
            CampusSwitchTile(
              contentPadding: EdgeInsets.zero,
              title: const Text('按照片横线对齐'),
              value: _settings.guidedRows,
              onChanged: (v) => _update(_settings.copyWith(guidedRows: v)),
            ),
          const SizedBox(height: CampusGap.medium),
          Row(
            children: [
              Expanded(child: Text('参数预设', style: Theme.of(context).textTheme.titleMedium)),
              TextButton.icon(
                onPressed: _promptSavePreset,
                icon: const CampusIcon(CampusIcons.add),
                label: const Text('保存当前'),
              ),
            ],
          ),
          if (_presets.isEmpty)
            Text(
              '保存常用字号与纸张组合，方便下次一键套用',
              style: TextStyle(fontSize: CampusFontSize.secondary, color: palette.onSurfaceVariant),
            )
          else
            Column(
              children: [
                for (final preset in _presets)
                  Material(
                    type: MaterialType.transparency,
                    child: ListTile(
                      contentPadding: EdgeInsets.zero,
                      title: Text(preset.name),
                      subtitle: DotSeparatedText(
                        [
                          preset.settings.paper.label,
                          '字号 ${preset.settings.fontSize.round()}',
                          '行距 ${preset.settings.lineSpacing.round()}',
                        ].join(' · '),
                      ),
                      onTap: () {
                        _update(preset.settings);
                        showCampusToast(context, '已套用预设「${preset.name}」');
                      },
                      trailing: IconButton(
                        tooltip: '删除预设',
                        onPressed: () => _confirmDeletePreset(preset),
                        icon: CampusIcon(CampusIcons.delete, color: palette.danger),
                      ),
                    ),
                  ),
              ],
            ),
          const SizedBox(height: CampusGap.medium),
          OutlinedButton.icon(
            onPressed: () => _update(const PanacheSettings()),
            icon: const CampusIcon(CampusIcons.restore),
            label: const Text('恢复默认排版'),
          ),
        ],
      ),
    );
  }
}

// 命名预设输入框独立成 StatefulWidget，控制器随对话框退场动画结束后再释放。
class _PanachePresetNameDialog extends StatefulWidget {
  const _PanachePresetNameDialog();

  @override
  State<_PanachePresetNameDialog> createState() => _PanachePresetNameDialogState();
}

class _PanachePresetNameDialogState extends State<_PanachePresetNameDialog> {
  final _controller = TextEditingController();

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => CampusGlassDialog(
    title: const Text('保存为预设'),
    content: SingleChildScrollView(
      child: TextField(
        controller: _controller,
        maxLength: 24,
        autofocus: true,
        style: const TextStyle(fontSize: CampusFontSize.body),
        decoration: const InputDecoration(
          labelText: '预设名称',
          hintText: '例如：横线作业纸',
        ),
      ),
    ),
    actions: [
      TextButton(onPressed: () => Navigator.pop(context), child: const Text('取消')),
      FilledButton(
        onPressed: () => Navigator.pop(context, _controller.text.trim()),
        child: const Text('保存'),
      ),
    ],
  );
}
