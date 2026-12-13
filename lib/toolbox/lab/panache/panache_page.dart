import 'dart:async';
import 'dart:convert';

import 'package:file_selector/file_selector.dart';
import 'package:path_provider/path_provider.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:go_router/go_router.dart';
import 'package:image_picker/image_picker.dart';

import 'package:superxd/domain/campus_log.dart';
import 'package:superxd/domain/campus_platform.dart';
import 'package:superxd/domain/ohos_selector_copy.dart';
import 'package:superxd/theme/campus_glass_button.dart';
import 'package:superxd/theme/campus_glass_controls.dart';
import 'package:superxd/theme/campus_icons.dart';
import 'package:superxd/theme/campus_loading.dart';
import 'package:superxd/theme/campus_palette.dart';
import 'package:superxd/theme/campus_segmented.dart';
import 'package:superxd/theme/campus_surface.dart';
import 'package:superxd/theme/campus_theme.dart';
import 'package:superxd/theme/campus_tokens.dart';
import 'package:superxd/theme/campus_transitions.dart';
import 'package:superxd/theme/dot_separated_text.dart';
import 'package:superxd/theme/scroll_edge_fade.dart';
import 'package:superxd/toolbox/lab/panache/panache_models.dart';
import 'package:superxd/toolbox/lab/panache/panache_preview_page.dart';
import 'package:superxd/toolbox/lab/panache/panache_service.dart';
import 'package:superxd/toolbox/lab/panache/panache_sheets.dart';
import 'package:superxd/toolbox/lab/panache/panache_store.dart';
import 'package:superxd/toolbox/lab/panache/panache_vault.dart';
import 'package:superxd/toolbox/toolbox_runtime.dart';

// 百宝箱「手写文档」（Panache）原生工作台页面：
// 冷热路径首帧均挂载稳定表单骨架，支持文本/公式/文档导入、纸张模板与拍纸横线识别、字体与参数预设、多页预览与原生导出 PNG/PDF/ZIP。
class PanachePage extends StatefulWidget {
  const PanachePage({super.key, required this.runtime});
  final ToolboxRuntime runtime;

  @override
  State<PanachePage> createState() => _PanachePageState();
}

class _PanachePageState extends State<PanachePage> {
  final _text = TextEditingController();
  PanacheService? _service;
  PanacheEndpoint? _endpoint;
  PanacheSettings _settings = const PanacheSettings();
  List<PanacheNamedPreset> _presets = const [];
  List<String> _fonts = const [];
  bool _fullPreview = false;

  Uint8List? _photoBytes;
  String? _photoName;
  Uint8List? _customFontBytes;
  String? _customFontName;

  List<Uint8List> _pages = const [];
  int _pageIndex = 0;

  bool _initializing = true;
  bool _loadingFonts = false;
  bool _importing = false;
  bool _identifyingPaper = false;
  bool _rendering = false;
  bool _exporting = false;
  PanacheTaskState? _taskState;
  String? _error;
  ({Uri uri, String filename, String mimeType})? _lastExport;

  Completer<void>? _activeCancel;
  Timer? _saveTimer;
  bool _initStarted = false;

  bool get _busy => _importing || _identifyingPaper || _rendering || _exporting;

  @override
  void initState() {
    super.initState();
    _service = widget.runtime.peekService<PanacheService>(PanacheService.serviceId);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (!_initStarted) {
      _initStarted = true;
      unawaited(_bootstrap());
    }
  }

  @override
  void dispose() {
    _saveTimer?.cancel();
    _cancelActive();
    _text.dispose();
    super.dispose();
  }

  void _cancelActive() {
    final cancel = _activeCancel;
    _activeCancel = null;
    if (cancel != null && !cancel.isCompleted) cancel.complete();
  }

  Future<void> _bootstrap() async {
    try {
      final service = _service ?? await widget.runtime.service<PanacheService>(PanacheService.serviceId);
      final workspace = await service.loadWorkspace();
      final endpoint = await service.resolveEndpoint();
      if (!mounted) return;
      _service = service;
      _endpoint = endpoint;
      _settings = workspace.settings;
      _presets = workspace.presets;
      if (_text.text.isEmpty && workspace.draft.isNotEmpty) {
        _text.text = workspace.draft;
      }
      setState(() => _initializing = false);
      // 仅在用户已同意授权且服务已配置时，待路由落定后拉取内置字体列表。
      if (endpoint != null && await _hasConsent()) {
        if (!mounted) return;
        await waitForCampusRouteSettle(context);
        if (mounted) unawaited(_loadFonts(silent: true));
      }
    } catch (error, stack) {
      campusLog('[Panache] action=bootstrap errorType=${error.runtimeType}\n$stack');
      if (mounted) {
        setState(() {
          _initializing = false;
          _error = '初始化手写文档失败，请稍后重试';
        });
      }
    }
  }

  Future<bool> _hasConsent() async =>
      widget.runtime.store.consent(PanacheService.serviceId, PanacheService.consentVersion);

  Future<bool> _ensureReadyAndConsented() async {
    final service = _service ?? await widget.runtime.service<PanacheService>(PanacheService.serviceId);
    _service = service;
    final endpoint = await service.resolveEndpoint();
    if (!mounted) return false;
    setState(() => _endpoint = endpoint);
    if (endpoint == null) {
      showCampusToast(context, '请先配置手写服务地址与令牌');
      await _openServerSettings();
      return _endpoint != null && await _ensureConsentedOnly(_endpoint!);
    }
    return _ensureConsentedOnly(endpoint);
  }

  Future<bool> _ensureConsentedOnly(PanacheEndpoint endpoint) async {
    if (await _hasConsent()) return true;
    if (!mounted) return false;
    final label = endpoint.custom ? endpoint.originHeader : '开发者自建 Panache 服务';
    final agreed = await showPanacheConsentSheet(context, serverLabel: label);
    if (!agreed || !mounted) return false;
    await widget.runtime.store.grantConsent(PanacheService.serviceId, PanacheService.consentVersion);
    if (_fonts.isEmpty && mounted) unawaited(_loadFonts(silent: true));
    return true;
  }

  void _scheduleSave() {
    _saveTimer?.cancel();
    _saveTimer = Timer(const Duration(milliseconds: 500), () {
      final service = _service;
      if (service == null) return;
      unawaited(
        service
            .saveWorkspace(PanacheWorkspaceState(draft: _text.text, settings: _settings, presets: _presets))
            .catchError((Object error, StackTrace stack) {
              campusLog('[Panache] action=save_workspace errorType=${error.runtimeType}\n$stack');
            }),
      );
    });
  }

  Future<void> _loadFonts({bool silent = false}) async {
    final service = _service;
    if (service == null || _loadingFonts) return;
    setState(() => _loadingFonts = true);
    try {
      final fonts = await service.fonts();
      if (!mounted) return;
      setState(() {
        _fonts = fonts;
        if (_settings.fontOption == null && fonts.isNotEmpty) {
          _settings = _settings.copyWith(fontOption: fonts.first);
        }
      });
    } on PanacheException catch (error) {
      if (mounted && !silent) setState(() => _error = error.message);
    } finally {
      if (mounted) setState(() => _loadingFonts = false);
    }
  }

  Future<void> _openServerSettings() async {
    final service = _service ?? await widget.runtime.service<PanacheService>(PanacheService.serviceId);
    _service = service;
    if (!mounted) return;
    final changed = await showPanacheServerSheet(context, service: service);
    if (!changed || !mounted) return;
    final endpoint = await service.resolveEndpoint();
    if (!mounted) return;
    setState(() {
      _endpoint = endpoint;
      _error = null;
    });
    if (endpoint != null && await _hasConsent()) {
      await _loadFonts(silent: true);
    }
  }

  Future<void> _openStyleSheet() async {
    if (_fonts.isEmpty && _endpoint != null && await _hasConsent()) {
      unawaited(_loadFonts(silent: true));
    }
    if (!mounted) return;
    await showPanacheStyleSheet(
      context,
      initial: _settings,
      fonts: _fonts,
      customFontName: _customFontName,
      onPickCustomFont: _pickCustomFont,
      onClearCustomFont: () => setState(() {
        _customFontBytes = null;
        _customFontName = null;
      }),
      onChanged: (next) {
        setState(() => _settings = next);
        _scheduleSave();
      },
      presets: _presets,
      onSavePreset: (name, settings) async {
        final next = [
          PanacheNamedPreset(
            id: '${DateTime.now().microsecondsSinceEpoch}',
            name: name,
            settings: settings,
          ),
          ..._presets,
        ].take(panachePresetLimit).toList();
        if (mounted) setState(() => _presets = next);
        await _service?.saveWorkspace(PanacheWorkspaceState(draft: _text.text, settings: _settings, presets: next));
        return next;
      },
      onDeletePreset: (id) async {
        final next = _presets.where((item) => item.id != id).toList();
        if (mounted) setState(() => _presets = next);
        await _service?.saveWorkspace(PanacheWorkspaceState(draft: _text.text, settings: _settings, presets: next));
        return next;
      },
    );
  }

  Future<void> _pasteClipboard() async {
    try {
      final data = await Clipboard.getData(Clipboard.kTextPlain);
      final incoming = data?.text;
      if (!mounted || incoming == null || incoming.isEmpty) {
        if (mounted) showCampusToast(context, '剪贴板里没有文字');
        return;
      }
      _text.text = incoming.length > panacheMaxTextChars ? incoming.substring(0, panacheMaxTextChars) : incoming;
      setState(() => _error = null);
      _scheduleSave();
    } catch (error, stack) {
      campusLog('[Panache] action=paste errorType=${error.runtimeType}\n$stack');
    }
  }

  Future<Uint8List?> _readPickedFile(XFile picked) async {
    try {
      if (!mounted) return null;
      if (await picked.length() <= panacheMaxUploadBytes) {
        final bytes = await picked.readAsBytes();
        if (bytes.length <= panacheMaxUploadBytes) return bytes;
      }
      if (mounted) showCampusToast(context, '文件超过 20MB 上限');
    } catch (error, stack) {
      campusLog('[Panache] action=read_file errorType=${error.runtimeType}\n$stack');
      if (mounted) showCampusToast(context, '读取文件失败，请重试');
    } finally {
      if (campusIsOhos && picked.path.isNotEmpty) await discardOhosSelectorCopy(picked.path, await getTemporaryDirectory());
    }
    return null;
  }

  Future<void> _importDocument() async {
    if (_busy) return;
    const typeGroup = XTypeGroup(
      label: '文档',
      extensions: ['txt', 'md', 'docx', 'pdf', 'rtf'],
    );
    XFile? picked;
    try {
      picked = await openFile(acceptedTypeGroups: const [typeGroup]);
    } catch (error, stack) {
      campusLog('[Panache] action=pick_document errorType=${error.runtimeType}\n$stack');
      if (mounted) showCampusToast(context, '未能打开文件选择器');
      return;
    }
    if (picked == null) return;
    final bytes = await _readPickedFile(picked);
    if (!mounted || bytes == null) return;
    final lowerName = picked.name.toLowerCase();
    // 纯文本（.txt / .md）直接在本机 UTF-8 解码，无需上传，且避免服务端拒收 .md 扩展名。
    if (lowerName.endsWith('.txt') || lowerName.endsWith('.md')) {
      final decoded = utf8
          .decode(bytes, allowMalformed: true)
          .replaceFirst('\u{FEFF}', '')
          .replaceAll('\r\n', '\n')
          .replaceAll('\r', '\n');
      _text.text = decoded.length > panacheMaxTextChars ? decoded.substring(0, panacheMaxTextChars) : decoded;
      setState(() => _error = null);
      _scheduleSave();
      showCampusToast(context, '已导入正文（${_text.text.length} 字）');
      return;
    }
    if (!await _ensureReadyAndConsented()) return;
    if (!mounted) return;
    final cancel = Completer<void>();
    _activeCancel = cancel;
    setState(() {
      _importing = true;
      _error = null;
    });
    try {
      final extracted = await _service!.extractTextFile(
        filename: picked.name,
        bytes: bytes,
        cancel: cancel.future,
      );
      if (!mounted) return;
      _text.text = extracted.length > panacheMaxTextChars ? extracted.substring(0, panacheMaxTextChars) : extracted;
      _scheduleSave();
      showCampusToast(context, '已导入正文（${_text.text.length} 字）');
    } on PanacheException catch (error) {
      if (mounted && error.failure != PanacheFailure.cancelled) {
        setState(() => _error = error.message);
      }
    } finally {
      if (mounted) setState(() => _importing = false);
      if (identical(_activeCancel, cancel)) _activeCancel = null;
    }
  }

  Future<String?> _pickCustomFont() async {
    const typeGroup = XTypeGroup(label: '字体文件', extensions: ['ttf', 'otf', 'ttc']);
    XFile? picked;
    try {
      picked = await openFile(acceptedTypeGroups: const [typeGroup]);
    } catch (error, stack) {
      campusLog('[Panache] action=pick_font errorType=${error.runtimeType}\n$stack');
      if (mounted) showCampusToast(context, '未能打开字体选择器');
      return null;
    }
    if (picked == null) return null;
    final bytes = await _readPickedFile(picked);
    if (!mounted || bytes == null) return null;
    setState(() {
      _customFontBytes = bytes;
      _customFontName = picked!.name;
    });
    return picked.name;
  }

  Future<void> _pickPaperPhoto(ImageSource source) async {
    if (_busy) return;
    final picker = widget.runtime.pickImage;
    if (picker == null) {
      showCampusToast(context, '当前环境不支持选取图片');
      return;
    }
    final picked = await picker(source: source, maxSide: 3200, quality: 92);
    if (picked == null) return;
    try {
      final bytes = await XFile(picked.path).readAsBytes();
      if (!mounted) return;
      if (bytes.length > panacheMaxUploadBytes) {
        showCampusToast(context, '照片超过 20MB 上限');
        return;
      }
      setState(() {
        _photoBytes = bytes;
        _photoName = 'paper.jpg';
        _settings = _settings.copyWith(paper: PanachePaperPreset.photo);
        _error = null;
      });
      _scheduleSave();
    } finally {
      await picked.discard();
    }
  }

  Future<void> _identifyPaperPhoto() async {
    if (_busy || _photoBytes == null) return;
    if (!await _ensureReadyAndConsented()) return;
    if (!mounted) return;
    final cancel = Completer<void>();
    _activeCancel = cancel;
    setState(() {
      _identifyingPaper = true;
      _error = null;
    });
    try {
      final id = await _service!.identifyPaper(
        filename: _photoName ?? 'paper.jpg',
        bytes: _photoBytes!,
        cancel: cancel.future,
      );
      if (!mounted) return;
      final spacing = id.lineSpacing > 0 ? id.lineSpacing.toDouble() : _settings.lineSpacing;
      final fontSize = (spacing * 0.62).clamp(28.0, 180.0);
      setState(() {
        if (id.correctedBackgroundBytes != null) _photoBytes = id.correctedBackgroundBytes;
        _settings = _settings.copyWith(
          paper: PanachePaperPreset.photo,
          leftMargin: id.marginLeft.toDouble(),
          rightMargin: id.marginRight.toDouble(),
          topMargin: (id.layoutTopMargin > 0 ? id.layoutTopMargin : id.marginTop).toDouble(),
          bottomMargin: (id.layoutBottomMargin > 0 ? id.layoutBottomMargin : id.marginBottom).toDouble(),
          lineSpacing: spacing,
          fontSize: fontSize,
          guidedRows: true,
        );
      });
      _scheduleSave();
      showCampusToast(context, '已识别横线（行距 ${spacing.round()} px）');
    } on PanacheException catch (error) {
      if (mounted && error.failure != PanacheFailure.cancelled) {
        setState(() => _error = error.message);
      }
    } finally {
      if (mounted) setState(() => _identifyingPaper = false);
      if (identical(_activeCancel, cancel)) _activeCancel = null;
    }
  }

  Future<void> _renderPreview() async {
    if (_busy) return;
    final content = _text.text.trim();
    if (content.isEmpty) {
      showCampusToast(context, '请先输入或导入正文');
      return;
    }
    if (_settings.paper == PanachePaperPreset.photo && _photoBytes == null) {
      showCampusToast(context, '请先选择一张纸张照片，或改用内置纸样');
      return;
    }
    if (!await _ensureReadyAndConsented()) return;
    if (!mounted) return;
    final cancel = Completer<void>();
    _activeCancel = cancel;
    setState(() {
      _rendering = true;
      _taskState = null;
      _error = null;
    });
    try {
      final pages = await _service!.renderPreview(
        text: _text.text,
        settings: _settings,
        fullPreview: _fullPreview,
        backgroundBytes: _settings.paper == PanachePaperPreset.photo ? _photoBytes : null,
        backgroundFilename: _photoName,
        customFontBytes: _customFontBytes,
        customFontFilename: _customFontName,
        fallbackFont: _fonts.isNotEmpty ? _fonts.first : null,
        cancel: cancel.future,
        onProgress: (state) {
          if (mounted) setState(() => _taskState = state);
        },
      );
      if (!mounted) return;
      setState(() {
        _pages = pages;
        _pageIndex = 0;
      });
      _scheduleSave();
    } on PanacheException catch (error) {
      if (mounted && error.failure != PanacheFailure.cancelled) {
        setState(() => _error = error.message);
      }
    } finally {
      if (mounted) {
        setState(() {
          _rendering = false;
          _taskState = null;
        });
      }
      if (identical(_activeCancel, cancel)) _activeCancel = null;
    }
  }

  Future<void> _export(PanacheExportFormat format, {int? pageIndex}) async {
    if (_busy) return;
    if (_text.text.trim().isEmpty) {
      showCampusToast(context, '请先输入或导入正文');
      return;
    }
    if (_settings.paper == PanachePaperPreset.photo && _photoBytes == null) {
      showCampusToast(context, '请先选择一张纸张照片');
      return;
    }
    if (!await _ensureReadyAndConsented()) return;
    if (!mounted) return;
    final cancel = Completer<void>();
    _activeCancel = cancel;
    setState(() {
      _exporting = true;
      _taskState = null;
      _error = null;
    });
    try {
      final idx = pageIndex ?? _pageIndex;
      final currentPng = format == PanacheExportFormat.png && _pages.isNotEmpty && idx < _pages.length
          ? _pages[idx]
          : null;
      final saved = await _service!.exportDocument(
        format: format,
        text: _text.text,
        settings: _settings,
        currentPngBytes: currentPng,
        backgroundBytes: _settings.paper == PanachePaperPreset.photo ? _photoBytes : null,
        backgroundFilename: _photoName,
        customFontBytes: _customFontBytes,
        customFontFilename: _customFontName,
        fallbackFont: _fonts.isNotEmpty ? _fonts.first : null,
        cancel: cancel.future,
        onProgress: (state) {
          if (mounted) setState(() => _taskState = state);
        },
      );
      if (!mounted) return;
      setState(() => _lastExport = saved);
      showCampusToast(context, '已保存 ${saved.filename}');
    } on PanacheException catch (error) {
      if (mounted && error.failure != PanacheFailure.cancelled) {
        setState(() => _error = error.message);
      }
    } finally {
      if (mounted) {
        setState(() {
          _exporting = false;
          _taskState = null;
        });
      }
      if (identical(_activeCancel, cancel)) _activeCancel = null;
    }
  }

  Future<void> _openFullPreview() async {
    if (_pages.isEmpty) return;
    await Navigator.of(context).push<void>(
      CampusPageRoute(
        builder: (_) => PanachePreviewPage(
          pages: _pages,
          initialIndex: _pageIndex,
          onExport: (format, index) => _export(format, pageIndex: index),
        ),
      ),
    );
  }

  String _activeFontName() {
    if (_customFontName != null) return _customFontName!;
    final selected = _settings.fontOption ?? (_fonts.isNotEmpty ? _fonts.first : null);
    if (selected == null) return '默认字体';
    return selected.replaceFirst(RegExp(r'\.(ttf|otf|ttc)$', caseSensitive: false), '');
  }

  @override
  Widget build(BuildContext context) {
    final palette = CampusPalette.of(context);
    final unconfigured = !_initializing && _endpoint == null;
    final summaryItems = <String>[
      _activeFontName(),
      _settings.paper == PanachePaperPreset.photo ? '纸张照片' : '${_settings.size.label} ${_settings.paper.label}',
      '字号 ${_settings.fontSize.round()}',
      '行距 ${_settings.lineSpacing.round()}',
      '自然度 ${(_settings.naturalness * 100).round()}%',
    ];

    return Scaffold(
      appBar: AppBar(
        title: const Text('手写文档'),
        leading: IconButton(
          tooltip: '返回',
          onPressed: () {
            if (context.canPop()) {
              context.pop();
            } else {
              Navigator.pop(context);
            }
          },
          icon: const CampusIcon(CampusIcons.back),
        ),
        actions: [
          CampusGlassCircleButton(
            label: '排版参数',
            size: 44,
            onPressed: _initializing ? null : _openStyleSheet,
            icon: const CampusIcon(CampusIcons.filter),
          ),
          Padding(
            padding: const EdgeInsets.only(right: CampusGap.small),
            child: CampusGlassCircleButton(
              label: '服务设置',
              size: 44,
              onPressed: _initializing ? null : _openServerSettings,
              icon: const CampusIcon(CampusIcons.settings),
            ),
          ),
        ],
      ),
      body: CampusScrollFade(
        child: SafeArea(
          bottom: false,
          child: Center(
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 800),
              child: ListView(
                padding: campusScrollPadding(
                  context,
                  const EdgeInsets.fromLTRB(
                    CampusGap.large,
                    CampusGap.medium,
                    CampusGap.large,
                    CampusGap.section,
                  ),
                ),
                children: [
            if (unconfigured) ...[
              CampusSurface(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Row(
                      children: [
                        CampusIcon(CampusIcons.warning, color: palette.attention),
                        const SizedBox(width: CampusGap.small),
                        Expanded(
                          child: Text(
                            '尚未配置手写服务',
                            style: Theme.of(context).textTheme.titleMedium,
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: CampusGap.small),
                    Text(
                      '当前构建未内置默认服务，请先填入自建 Panache 地址与令牌。',
                      style: TextStyle(fontSize: CampusFontSize.secondary, color: palette.onSurfaceVariant),
                    ),
                    const SizedBox(height: CampusGap.medium),
                    Align(
                      alignment: AlignmentDirectional.centerStart,
                      child: FilledButton.icon(
                        style: campusProminent,
                        onPressed: _openServerSettings,
                        icon: const CampusIcon(CampusIcons.settings),
                        label: const Text('配置手写服务'),
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(height: CampusGap.medium),
            ],
            // 卡片 1：正文输入与文档导入
            CampusSurface(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Row(
                    children: [
                      Expanded(child: Text('内容', style: Theme.of(context).textTheme.titleMedium)),
                      ValueListenableBuilder<TextEditingValue>(
                        valueListenable: _text,
                        builder: (context, value, _) => Text(
                          '${value.text.length} 字',
                          style: TextStyle(
                            fontSize: CampusFontSize.secondary,
                            color: palette.onSurfaceVariant,
                          ),
                        ),
                      ),
                    ],
                  ),
                  SizedBox(height: campusFieldGap(context)),
                  TextField(
                    controller: _text,
                    enabled: !_busy,
                    minLines: 4,
                    maxLines: 10,
                    maxLength: panacheMaxTextChars,
                    style: const TextStyle(fontSize: CampusFontSize.body),
                    decoration: const InputDecoration(
                      labelText: '正文与公式',
                      hintText: '输入文字、Markdown、\$公式\$ 或导入文档',
                      counterText: '',
                    ),
                    onChanged: (_) {
                      if (_error != null) setState(() => _error = null);
                      _scheduleSave();
                    },
                  ),
                  const SizedBox(height: CampusGap.medium),
                  ValueListenableBuilder<TextEditingValue>(
                    valueListenable: _text,
                    builder: (context, value, _) => Wrap(
                      spacing: CampusGap.small,
                      runSpacing: CampusGap.small,
                      children: [
                        OutlinedButton.icon(
                          onPressed: _busy ? null : _pasteClipboard,
                          icon: const CampusIcon(CampusIcons.paste),
                          label: const Text('粘贴'),
                        ),
                        OutlinedButton(
                          onPressed: _busy ? null : _importDocument,
                          child: CampusBusyContent(
                            busy: _importing,
                            label: '导入文档',
                            busyLabel: '提取中',
                            icon: const CampusIcon(CampusIcons.installFile),
                          ),
                        ),
                        if (value.text.isNotEmpty)
                          TextButton.icon(
                            onPressed: _busy
                                ? null
                                : () {
                                    _text.clear();
                                    setState(() {
                                      _pages = const [];
                                      _error = null;
                                    });
                                    _scheduleSave();
                                  },
                            icon: const CampusIcon(CampusIcons.close),
                            label: const Text('清空'),
                          ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
            const SizedBox(height: CampusGap.medium),
            // 卡片 2：纸张、墨色与快速排版入口
            CampusSurface(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Row(
                    children: [
                      Expanded(child: Text('纸张与样式', style: Theme.of(context).textTheme.titleMedium)),
                      TextButton.icon(
                        onPressed: _initializing ? null : _openStyleSheet,
                        icon: const CampusIcon(CampusIcons.filter),
                        label: const Text('详细参数'),
                      ),
                    ],
                  ),
                  const SizedBox(height: CampusGap.small),
                  Wrap(
                    spacing: CampusGap.small,
                    runSpacing: CampusGap.small,
                    children: [
                      for (final paper in PanachePaperPreset.values)
                        CampusGlassChip(
                          label: paper.label,
                          selected: _settings.paper == paper,
                          onSelected: _busy
                              ? null
                              : (_) {
                                  setState(() => _settings = _settings.copyWith(paper: paper));
                                  _scheduleSave();
                                },
                        ),
                    ],
                  ),
                  if (_settings.paper == PanachePaperPreset.photo) ...[
                    const SizedBox(height: CampusGap.medium),
                    Wrap(
                      spacing: CampusGap.small,
                      runSpacing: CampusGap.small,
                      children: [
                        OutlinedButton.icon(
                          onPressed: _busy ? null : () => _pickPaperPhoto(ImageSource.gallery),
                          icon: const CampusIcon(CampusIcons.images),
                          label: Text(_photoBytes == null ? '相册选纸' : '更换照片'),
                        ),
                        OutlinedButton.icon(
                          onPressed: _busy ? null : () => _pickPaperPhoto(ImageSource.camera),
                          icon: const CampusIcon(CampusIcons.camera),
                          label: const Text('拍一张纸'),
                        ),
                        if (_photoBytes != null) ...[
                          OutlinedButton(
                            onPressed: _busy ? null : _identifyPaperPhoto,
                            child: CampusBusyContent(
                              busy: _identifyingPaper,
                              label: '识别横线',
                              busyLabel: '识别中',
                              icon: const CampusIcon(CampusIcons.parse),
                            ),
                          ),
                          TextButton.icon(
                            onPressed: _busy
                                ? null
                                : () => setState(() {
                                    _photoBytes = null;
                                    _photoName = null;
                                  }),
                            icon: const CampusIcon(CampusIcons.close),
                            label: const Text('移除照片'),
                          ),
                        ],
                      ],
                    ),
                    if (_photoBytes != null) ...[
                      const SizedBox(height: CampusGap.small),
                      ClipRRect(
                        borderRadius: BorderRadius.circular(CampusGap.medium),
                        child: ConstrainedBox(
                          constraints: const BoxConstraints(maxHeight: 160),
                          child: Image.memory(_photoBytes!, fit: BoxFit.cover, width: double.infinity),
                        ),
                      ),
                    ],
                  ],
                  const SizedBox(height: CampusGap.medium),
                  DotSeparatedText(
                    summaryItems.join(' · '),
                    style: TextStyle(fontSize: CampusFontSize.secondary, color: palette.onSurfaceVariant),
                  ),
                ],
              ),
            ),
            const SizedBox(height: CampusGap.medium),
            // 卡片 3：生成与导出控制
            CampusSurface(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  CampusSegmented<bool>(
                    values: const [false, true],
                    label: (all) => all ? '预览全部页' : '仅预览首页',
                    selected: _fullPreview,
                    onSelected: _busy ? null : (value) => setState(() => _fullPreview = value),
                  ),
                  const SizedBox(height: CampusGap.medium),
                  ValueListenableBuilder<TextEditingValue>(
                    valueListenable: _text,
                    builder: (context, value, _) => Wrap(
                      spacing: CampusGap.small,
                      runSpacing: CampusGap.small,
                      children: [
                        FilledButton(
                          style: campusProminent,
                          onPressed: _busy || value.text.trim().isEmpty ? null : _renderPreview,
                          child: CampusBusyContent(
                            busy: _rendering,
                            label: '生成预览',
                            busyLabel: '渲染中',
                            icon: const CampusIcon(CampusIcons.handwriting),
                          ),
                        ),
                        OutlinedButton(
                          onPressed: _busy || value.text.trim().isEmpty
                              ? null
                              : () => _export(PanacheExportFormat.pdf),
                          child: CampusBusyContent(
                            busy: _exporting,
                            label: '导出 PDF',
                            busyLabel: '导出中',
                            icon: const CampusIcon(CampusIcons.terms),
                          ),
                        ),
                        OutlinedButton.icon(
                          onPressed: _busy || value.text.trim().isEmpty
                              ? null
                              : () => _export(PanacheExportFormat.zip),
                          icon: const CampusIcon(CampusIcons.exportLogs),
                          label: const Text('导出 ZIP'),
                        ),
                        if (_busy)
                          TextButton.icon(
                            onPressed: _cancelActive,
                            icon: const CampusIcon(CampusIcons.close),
                            label: const Text('取消'),
                          ),
                      ],
                    ),
                  ),
                  if (_taskState case final state?) ...[
                    const SizedBox(height: CampusGap.medium),
                    LinearProgressIndicator(value: state.progress > 0 ? state.progress / 100 : null),
                    const SizedBox(height: CampusGap.tight),
                    DotSeparatedText(
                      [
                        if (state.message.isNotEmpty) state.message else '处理中',
                        '${state.progress}%',
                        if (state.pagesCompleted > 0) '已完成 ${state.pagesCompleted} 页',
                      ].join(' · '),
                      style: TextStyle(fontSize: CampusFontSize.secondary, color: palette.onSurfaceVariant),
                    ),
                  ],
                  if (_error != null) ...[
                    const SizedBox(height: CampusGap.medium),
                    Text(
                      _error!,
                      style: TextStyle(fontSize: CampusFontSize.secondary, color: palette.danger),
                    ),
                  ],
                  if (_lastExport case final exported?) ...[
                    const SizedBox(height: CampusGap.medium),
                    Row(
                      children: [
                        CampusIcon(CampusIcons.success, color: palette.primary),
                        const SizedBox(width: CampusGap.small),
                        Expanded(
                          child: Text(
                            exported.filename,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(fontSize: CampusFontSize.secondary),
                          ),
                        ),
                        TextButton.icon(
                          onPressed: () async {
                            try {
                              await _service?.openExported(exported.uri, exported.mimeType);
                            } catch (error, stack) {
                              campusLog('[Panache] action=open_export errorType=${error.runtimeType}\n$stack');
                              if (context.mounted) showCampusToast(context, '未能打开文件');
                            }
                          },
                          icon: const CampusIcon(CampusIcons.open),
                          label: const Text('打开'),
                        ),
                      ],
                    ),
                  ],
                ],
              ),
            ),
            if (_pages.isNotEmpty) ...[
              const SizedBox(height: CampusGap.medium),
              // 卡片 4：手写结果预览（支持翻页、点击全屏放大与保存当前页 PNG）
              CampusSurface(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Row(
                      children: [
                        Expanded(
                          child: Text(
                            _pages.length > 1 ? '预览（第 ${_pageIndex + 1} / ${_pages.length} 页）' : '预览结果',
                            style: Theme.of(context).textTheme.titleMedium,
                          ),
                        ),
                        TextButton.icon(
                          onPressed: _openFullPreview,
                          icon: const CampusIcon(CampusIcons.fullscreen),
                          label: const Text('放大查看'),
                        ),
                      ],
                    ),
                    const SizedBox(height: CampusGap.small),
                    Semantics(
                      button: true,
                      label: '点击放大查看手写预览',
                      child: InkWell(
                        onTap: _openFullPreview,
                        borderRadius: BorderRadius.circular(CampusGap.medium),
                        child: ClipRRect(
                          borderRadius: BorderRadius.circular(CampusGap.medium),
                          child: ConstrainedBox(
                            constraints: const BoxConstraints(maxHeight: 460),
                            child: Image.memory(
                              _pages[_pageIndex],
                              fit: BoxFit.contain,
                              width: double.infinity,
                              gaplessPlayback: true,
                            ),
                          ),
                        ),
                      ),
                    ),
                    const SizedBox(height: CampusGap.medium),
                    Wrap(
                      spacing: CampusGap.small,
                      runSpacing: CampusGap.small,
                      crossAxisAlignment: WrapCrossAlignment.center,
                      children: [
                        if (_pages.length > 1) ...[
                          OutlinedButton.icon(
                            onPressed: _pageIndex > 0 ? () => setState(() => _pageIndex--) : null,
                            icon: const CampusIcon(CampusIcons.previous),
                            label: const Text('上一页'),
                          ),
                          OutlinedButton.icon(
                            onPressed: _pageIndex < _pages.length - 1 ? () => setState(() => _pageIndex++) : null,
                            icon: const CampusIcon(CampusIcons.next),
                            label: const Text('下一页'),
                          ),
                        ],
                        FilledButton.icon(
                          onPressed: _busy ? null : () => _export(PanacheExportFormat.png),
                          icon: const CampusIcon(CampusIcons.download),
                          label: const Text('保存 PNG'),
                        ),
                      ],
                    ),
                  ],
                ),
              ),
            ],
          ],
        ),
            ),
          ),
        ),
      ),
    );
  }
}
