import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:go_router/go_router.dart';

import 'package:superxd/theme/campus_glass_button.dart';
import 'package:superxd/domain/campus_clock.dart';
import 'package:superxd/theme/campus_icons.dart';
import 'package:superxd/theme/campus_loading.dart';
import 'package:superxd/theme/campus_palette.dart';
import 'package:superxd/theme/campus_surface.dart';
import 'package:superxd/theme/campus_theme.dart';
import 'package:superxd/theme/scroll_edge_fade.dart';
import 'package:superxd/theme/campus_glass_controls.dart';
import 'package:superxd/theme/campus_glass_menu.dart';
import 'package:superxd/theme/campus_transitions.dart';
import 'package:superxd/toolbox/download/downloads_page.dart';
import 'package:superxd/toolbox/short_video/media_result_page.dart';
import 'package:superxd/toolbox/short_video/parse_coordinator.dart';
import 'package:superxd/toolbox/short_video/parse_history_page.dart';
import 'package:superxd/toolbox/short_video/short_video_controller.dart';
import 'package:superxd/toolbox/short_video/short_video_service.dart';
import 'package:superxd/toolbox/toolbox_runtime.dart';
import 'package:superxd/toolbox/toolbox_models.dart';
import 'package:superxd/toolbox/toolbox_url.dart';
import 'package:superxd/domain/campus_log.dart';
import 'package:superxd/theme/dot_separated_text.dart';

class ShortVideoPage extends StatefulWidget {
  const ShortVideoPage({
    super.key,
    required this.runtime,
    this.initialInput = '',
    this.initialSource,
    this.autoParse = false,
  });
  final ToolboxRuntime runtime;
  final String initialInput;
  final String? initialSource;
  // 打开好友分享的作品时直接开始解析；首次使用来源仍先征得同意，好友的同意不代替本人。
  final bool autoParse;
  @override
  State<ShortVideoPage> createState() => _ShortVideoPageState();
}

class _ShortVideoPageState extends State<ShortVideoPage> {
  late final _input = TextEditingController(text: widget.initialInput);
  ShortVideoController? _controller;
  // 短视频的服务（解析、库与下载入口）由本工具自己打开，框架只给目录与公共能力。
  late ShortVideoService _service;
  late Future<void> _ready;
  bool _prompting = false;
  int _inputVersion = 0;
  String? _message;
  List<Map<String, Object?>> _recent = const [];

  @override
  void initState() {
    super.initState();
    final warmed = widget.runtime.isInitialized
        ? widget.runtime.peekService<ShortVideoService>(ShortVideoService.serviceId)
        : null;
    if (warmed != null) {
      _service = warmed;
      final controller = ShortVideoController(warmed);
      if (widget.initialSource case final source?
          when warmed.coordinator.providers.containsKey(source)) {
        controller.selected = source;
        unawaited(warmed.store.setPreference('parse_source', source).catchError((Object error, StackTrace stack) {
          campusLog('[ShortVideo] action=select errorType=${error.runtimeType}\n$stack');
        }));
      }
      _controller = controller;
      _recent = warmed.store.recentHistory;
      _ready = SynchronousFuture<void>(null);
      if (widget.autoParse && widget.initialInput.isNotEmpty) {
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted) unawaited(_parse());
        });
      }
    } else {
      _ready = _initialize();
    }
  }

  // 失败交给页面上的「重试」，这里先带堆栈记一笔（FutureBuilder 只拿来显示）。
  Future<void> _initialize() async {
    try {
      await widget.runtime.initialize();
      _service = await widget.runtime.service<ShortVideoService>(ShortVideoService.serviceId);
      final controller = ShortVideoController(_service);
      if (widget.initialSource case final source?
          when _service.coordinator.providers.containsKey(source)) {
        await controller.select(source);
      }
      if (!mounted) {
        controller.dispose();
        return;
      }
      _controller = controller;
      _recent = _service.store.recentHistory;
      if (widget.autoParse && widget.initialInput.isNotEmpty) {
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted) _parse();
        });
      }
    } catch (error, stack) {
      campusLog('[ShortVideo] action=initialize errorType=${error.runtimeType}\n$stack');
      rethrow;
    }
  }

  Future<void> _reloadRecent() async {
    try {
      final rows = await _service.store.history(limit: 5);
      if (mounted) setState(() => _recent = rows);
    } catch (error, stack) {
      campusLog(
        '[ShortVideo] action=recent errorType=${error.runtimeType}\n$stack',
      );
    }
  }

  Future<void> _parse({bool refresh = false, String? source}) async {
    final controller = _controller!;
    if (controller.busy || _prompting) return;
    final version = _inputVersion;
    setState(() {
      _prompting = true;
      _message = null;
    });
    try {
      final uri = shortVideoInput(_input.text);
      final candidates = controller.coordinator.candidates(
        source ?? controller.selected,
        controller.enabled,
      );
      final needed = <String>[];
      for (final provider in candidates) {
        if (!await _service.consents.consent(
          provider.source.id,
          provider.source.consentVersion,
        )) {
          needed.add(provider.source.id);
        }
      }
      if (needed.isNotEmpty) {
        if (!mounted) return;
        await waitForCampusRouteSettle(context);
        if (!mounted || version != _inputVersion) return;
        final agreed = await showCampusConfirm(
          context,
          title: '第三方解析',
          message: '作品链接将发送至：\n${needed.map((id) => controller.coordinator.providers[id]!.source.host).join('\n')}\n\n不发送教务信息。仅处理本人或已获授权的作品。',
          action: '同意并解析',
        );
        if (!mounted || !agreed || version != _inputVersion) return;
        for (final id in needed) {
          final source = controller.coordinator.providers[id]!.source;
          await _service.consents.grantConsent(id, source.consentVersion);
        }
      }
      if (!mounted || version != _inputVersion) return;
      setState(() => _prompting = false);
      await controller.parse(uri.toString(), refresh: refresh, source: source);
      if (!mounted || version != _inputVersion || controller.outcome == null) {
        return;
      }
      final again = await Navigator.push<Object?>(
        context,
        CampusPageRoute(
          name: 'MediaResultPage',
          builder: (_) => MediaResultPage(
            runtime: widget.runtime,
            service: _service,
            outcome: controller.outcome!,
          ),
        ),
      );
      await _reloadRecent();
      if (again is ToolboxDownload && mounted) await _reopen(again);
      if (again == true && mounted) await _parse(refresh: true, source: source);
    } catch (error, stack) {
      campusLog(
        '[ShortVideo] action=input errorType=${error.runtimeType}\n$stack',
      );
      if (mounted) setState(() => _message = '请检查链接后重试');
    } finally {
      if (mounted) setState(() => _prompting = false);
    }
  }

  // 历史与下载任务直达结果页：按原来源解析且不改保存的来源选择；2分钟内命中缓存直接打开，否则正常解析可取消，失败原地提示。
  Future<void> _open(String sourceUrl, String? providerId, {bool refresh = false}) async {
    _replace(sourceUrl);
    await _parse(
      refresh: refresh,
      source: _service.coordinator.providers.containsKey(providerId) ? providerId : null,
    );
  }

  // 下载任务按记录里本工具的附加信息（作品链接与来源）重新解析。
  Future<void> _reopen(ToolboxDownload task) async {
    final sourceUrl = task.origin[ShortVideoService.originSourceUrl];
    if (sourceUrl == null) return;
    await _open(sourceUrl, task.origin[ShortVideoService.originProviderId], refresh: true);
  }

  Future<void> _downloads() async {
    final task = await Navigator.push<ToolboxDownload>(
      context,
      CampusPageRoute(name: 'DownloadsPage', builder: (_) => DownloadsPage(runtime: widget.runtime, toolId: ShortVideoService.serviceId, reopenLabel: '重新解析')),
    );
    if (task != null && mounted) await _reopen(task);
  }

  Future<void> _history() async {
    final row = await Navigator.push<Map<String, Object?>>(
      context,
      CampusPageRoute(
        name: 'ParseHistoryPage',
        builder: (_) => ParseHistoryPage(
          store: _service.store,
          providers: _service.coordinator.providers,
        ),
      ),
    );
    await _reloadRecent();
    if (row != null && mounted) {
      await _open(row['source_url'] as String, row['provider_id'] as String);
    }
  }

  void _replace(String value) {
    _inputVersion++;
    _controller?.invalidate();
    _input.text = value;
    if (_message != null) setState(() => _message = null);
  }

  // [人工决策-2026-10-04 16:08:17] 解析设置用底部弹层（取代居中弹窗），“清除解析缓存”为带图标按钮；用户实测确认。
  // 几项开关的设置放底部弹层（同 iOS 设置类弹层、鸿蒙半模态），居中弹窗只留给简短确认：
  // 弹窗太窄，开关旁的标题与说明会把末字挤成单独一行。
  Future<void> _settings() async {
    final controller = _controller!;
    await showCampusSheet<void>(
      context: context,
      builder: (context) => CampusSheetPanel(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(24, 12, 12, 4),
              child: Row(
                children: [
                  Expanded(child: Text('解析设置', style: Theme.of(context).textTheme.titleLarge)),
                  IconButton(
                    tooltip: '关闭',
                    onPressed: () => Navigator.pop(context),
                    icon: const CampusIcon(CampusIcons.close),
                  ),
                ],
              ),
            ),
            Flexible(
              child: ListenableBuilder(
                listenable: controller,
                builder: (context, _) => SingleChildScrollView(
                  padding: const EdgeInsets.fromLTRB(24, 0, 24, 20),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      CampusSwitchTile(
                        contentPadding: EdgeInsets.zero,
                        title: const Text('保存解析历史'),
                        subtitle: const Text('仅本机，最多80条／30天'),
                        value: controller.historyEnabled,
                        onChanged: (value) => controller.setHistory(value).catchError((
                          Object error,
                          StackTrace stack,
                        ) {
                          campusLog(
                            '[ShortVideo] action=settings errorType=${error.runtimeType}\n$stack',
                          );
                        }),
                      ),
                      for (final source in controller.coordinator.providers.values)
                        CampusSwitchTile(
                          contentPadding: EdgeInsets.zero,
                          title: Text('${source.source.name} 参与自动解析'),
                          subtitle: DotSeparatedText(switch (controller.coordinator.statuses[source.source.id]) {
                            null => '本次运行尚未解析',
                            final status => '${status.success ? '最近一次成功' : '最近一次未完成'} · ${formatCampusRelative(status.checkedAt.toUtc().toIso8601String())}',
                          }),
                          value: controller.enabled.contains(source.source.id),
                          onChanged: (value) => controller
                              .enable(source.source.id, value)
                              .catchError((Object error, StackTrace stack) {
                                campusLog(
                                  '[ShortVideo] action=source_toggle errorType=${error.runtimeType}\n$stack',
                                );
                              }),
                        ),
                      const SizedBox(height: 12),
                      Align(
                        alignment: AlignmentDirectional.centerStart,
                        child: FilledButton.icon(
                          onPressed: () {
                            controller.coordinator.clearCache();
                            Navigator.pop(context);
                            showCampusToast(this.context, '已清除解析缓存');
                          },
                          icon: const CampusIcon(CampusIcons.delete),
                          label: const Text('清除解析缓存'),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  @override
  void dispose() {
    _inputVersion++;
    _controller?.dispose();
    _input.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(
      title: const Text('视频解析'),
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
    ),
    // 内容滚到透明顶栏下时自身渐隐，同百宝箱其他页（theme 的 CampusScrollFade）。
    body: CampusScrollFade(child: SafeArea(
      bottom: false,
      child: FutureBuilder<void>(
        future: _ready,
        builder: (context, snapshot) {
          if (snapshot.hasError) {
            return CampusLoadError(
              message: '准备失败',
              onRetry: () => setState(() {
                _ready = _initialize();
              }),
            );
          }
          final controller = _controller;
          if (controller == null) {
            return const Center(child: CampusLoading(label: '正在准备'));
          }
          return ListenableBuilder(
            listenable: controller,
            builder: (context, _) => Center(
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 800),
                child: CustomScrollView(
                  slivers: [
                    SliverPadding(
                      padding: EdgeInsets.fromLTRB(16, 16, 16, _recent.isEmpty ? 16 : 0),
                      sliver: SliverList.list(
                        addAutomaticKeepAlives: false,
                        children: [
                          RepaintBoundary(
                            child: CampusSurface(
                              padding: EdgeInsets.fromLTRB(16, campusFieldGap(context), 16, 16),
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.stretch,
                                children: [
                                  CampusMenuField<String>(
                                    label: '解析来源',
                                    value: controller.selected,
                                    items: [
                                      const CampusMenuItem(
                                        value: ParseCoordinator.automatic,
                                        label: '自动',
                                      ),
                                      for (final provider
                                          in controller.coordinator.providers.values)
                                        CampusMenuItem(
                                          value: provider.source.id,
                                          label: provider.source.name,
                                        ),
                                    ],
                                    onChanged: _prompting
                                        ? null
                                        : (value) {
                                            _inputVersion++;
                                            controller.select(value).catchError((
                                              Object error,
                                              StackTrace stack,
                                            ) {
                                              campusLog(
                                                '[ShortVideo] action=select errorType=${error.runtimeType}\n$stack',
                                              );
                                            });
                                          },
                                  ),
                                  SizedBox(height: campusFieldGap(context)),
                                  TextField(
                                    controller: _input,
                                    enabled: !_prompting,
                                    minLines: 2,
                                    maxLines: 5,
                                    maxLength: 8192,
                                    keyboardType: TextInputType.url,
                                    style: const TextStyle(fontSize: 16),
                                    decoration: const InputDecoration(
                                      labelText: '作品链接',
                                      hintText: '粘贴链接或分享内容',
                                      counterText: '',
                                    ),
                                    onChanged: (_) {
                                      _inputVersion++;
                                      controller.invalidate();
                                      if (_message != null) setState(() => _message = null);
                                    },
                                  ),
                                  const SizedBox(height: 12),
                                  ValueListenableBuilder<TextEditingValue>(
                                    valueListenable: _input,
                                    builder: (context, inputValue, _) => Wrap(
                                      spacing: 8,
                                      runSpacing: 8,
                                      children: [
                                        OutlinedButton.icon(
                                          onPressed: _prompting
                                              ? null
                                              : () async {
                                                  try {
                                                    final value = await Clipboard.getData(
                                                      Clipboard.kTextPlain,
                                                    );
                                                    if (mounted && value?.text != null) {
                                                      _replace(value!.text!);
                                                    }
                                                  } catch (error, stack) {
                                                    campusLog(
                                                      '[ShortVideo] action=paste errorType=${error.runtimeType}\n$stack',
                                                    );
                                                  }
                                                },
                                          icon: const CampusIcon(CampusIcons.paste),
                                          label: const Text('粘贴'),
                                        ),
                                        if (inputValue.text.isNotEmpty)
                                          TextButton.icon(
                                            onPressed: _prompting
                                                ? null
                                                : () => _replace(''),
                                            icon: const CampusIcon(CampusIcons.close),
                                            label: const Text('清空'),
                                          ),
                                        FilledButton(
                                          style: campusProminent,
                                          onPressed:
                                              _prompting ||
                                                  controller.busy ||
                                                  inputValue.text.trim().isEmpty
                                              ? null
                                              : () => _parse(),
                                          child: CampusBusyContent(
                                            busy: controller.busy,
                                            label: '解析',
                                            busyLabel: '解析中',
                                            icon: const CampusIcon(CampusIcons.parse),
                                          ),
                                        ),
                                        if (controller.busy)
                                          TextButton.icon(
                                            onPressed: () {
                                              _inputVersion++;
                                              controller.cancel();
                                            },
                                            icon: const CampusIcon(CampusIcons.close),
                                            label: const Text('取消'),
                                          ),
                                      ],
                                    ),
                                  ),
                                  if (controller.attempting case final id?)
                                    Padding(
                                      padding: const EdgeInsets.only(top: 12),
                                      child: Text(
                                        '正在尝试 ${controller.coordinator.providers[id]!.source.name}',
                                      ),
                                    ),
                                  if (_message != null || controller.error != null)
                                    Padding(
                                      padding: const EdgeInsets.only(top: 12),
                                      child: Text(
                                        _message ?? controller.error!,
                                        style: TextStyle(
                                          color: CampusPalette.of(context).danger,
                                        ),
                                      ),
                                    ),
                                ],
                              ),
                            ),
                          ),
                          const SizedBox(height: 16),
                          Wrap(
                            spacing: 8,
                            runSpacing: 4,
                            children: [
                              ListenableBuilder(
                                listenable: widget.runtime.downloads,
                                builder: (context, _) {
                                  final active = _service.downloadTasks.where((item) => !item.terminal).length;
                                  return TextButton.icon(
                                    onPressed: _downloads,
                                    icon: const CampusIcon(CampusIcons.download),
                                    label: Text(active > 0 ? '下载管理（$active）' : '下载管理'),
                                  );
                                },
                              ),
                              TextButton.icon(
                                onPressed: _settings,
                                icon: const CampusIcon(CampusIcons.settings),
                                label: const Text('设置'),
                              ),
                            ],
                          ),
                          if (_recent.isNotEmpty) ...[
                            const SizedBox(height: 8),
                            Row(
                              children: [
                                Expanded(child: Text('最近解析', style: Theme.of(context).textTheme.titleMedium)),
                                TextButton.icon(
                                  onPressed: _history,
                                  iconAlignment: IconAlignment.end,
                                  icon: const CampusIcon(CampusIcons.next),
                                  label: const Text('全部'),
                                ),
                              ],
                            ),
                          ],
                        ],
                      ),
                    ),
                    if (_recent.isNotEmpty)
                      SliverPadding(
                        padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
                        sliver: CampusSliverCard(
                          inset: 4,
                          sliver: SliverList.builder(
                            addAutomaticKeepAlives: false,
                            addRepaintBoundaries: false,
                            itemCount: _recent.length,
                            itemBuilder: (context, index) {
                              final row = _recent[index];
                              return CampusCardRow(
                                first: index == 0,
                                last: index == _recent.length - 1,
                                inset: 4,
                                child: ParseHistoryTile(
                                  row: row,
                                  providers: controller.coordinator.providers,
                                  onTap: _prompting || controller.busy
                                      ? null
                                      : () => _open(row['source_url'] as String, row['provider_id'] as String),
                                ),
                              );
                            },
                          ),
                        ),
                      ),
                    const CampusScrollTail(),
                  ],
                ),
              ),
            ),
          );
        },
      ),
    )),
  );
}
