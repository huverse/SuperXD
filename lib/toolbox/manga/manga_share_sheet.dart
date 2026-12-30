import 'dart:async';
import 'dart:convert';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'package:superxd/domain/campus_platform.dart';
import 'package:superxd/domain/manga_library_models.dart';
import 'package:superxd/domain/share_card.dart';
import 'package:superxd/theme/campus_empty.dart';
import 'package:superxd/theme/campus_icons.dart';
import 'package:superxd/theme/campus_loading.dart';
import 'package:superxd/theme/campus_search_field.dart';
import 'package:superxd/theme/campus_smart_reach.dart';
import 'package:superxd/theme/campus_tokens.dart';
import 'package:superxd/theme/campus_transitions.dart';
import 'package:superxd/theme/campus_typesetting.dart';
import 'package:superxd/theme/scroll_edge_fade.dart';
import 'package:superxd/toolbox/download/channel_file_publisher.dart';
import 'package:superxd/toolbox/manga/manga_paged_list.dart';
import 'package:superxd/toolbox/manga/manga_service.dart';
import 'package:superxd/toolbox/manga/manga_ui.dart';
import 'package:superxd/toolbox/toolbox_runtime.dart';

class MangaShareListSheet extends StatefulWidget {
  const MangaShareListSheet({super.key, required this.service, required this.runtime, this.mangaId});
  final int? mangaId;
  final MangaService service;
  final ToolboxRuntime runtime;

  @override
  State<MangaShareListSheet> createState() => _ShareState();
}

class _ShareState extends State<MangaShareListSheet> {
  final _query = TextEditingController();
  Set<int> _selection = const {};
  ({Set<int> ids, MangaReadingListShare card, String text, int bytes})? _verified;
  int _validationSeq = 0;
  bool _validating = false;
  bool _busy = false;
  late int _restore;
  bool get _staleBook => widget.mangaId != null && _restore != widget.service.restoreRevision;

  @override
  void initState() {
    super.initState();
    _bind();
  }

  @override
  void didUpdateWidget(MangaShareListSheet oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.service == oldWidget.service && widget.mangaId == oldWidget.mangaId) return;
    oldWidget.service.removeListener(_checkRestore);
    _bind();
  }

  void _bind() {
    _restore = widget.service.restoreRevision;
    widget.service.addListener(_checkRestore);
    _reset();
    if (widget.mangaId case final id?) unawaited(_toggle(id));
  }

  void _reset() {
    _validationSeq++;
    _validating = false;
    _busy = false;
    _selection = const {};
    _verified = null;
  }

  void _checkRestore() {
    if (_restore == widget.service.restoreRevision) return;
    // 详情传入的书号只属于打开弹层时的书库。恢复后不能把同号新书当作原书重试。
    if (widget.mangaId == null) _restore = widget.service.restoreRevision;
    setState(_reset);
  }

  @override
  void dispose() {
    widget.service.removeListener(_checkRestore);
    _query.dispose();
    super.dispose();
  }

  // 选择立即显示，所有通道只使用同一次验证完成的快照。取消最后一本也作废在途校验。
  Future<void> _toggle(int id) async {
    if (_busy || _staleBook) return;
    final next = {..._selection};
    if (!next.remove(id)) {
      if (next.length >= MangaReadingListShare.maxItems) {
        showCampusToast(context, '最多选择 20 本漫画');
        return;
      }
      next.add(id);
    }
    if (next.isEmpty) return setState(_reset);
    final sequence = ++_validationSeq;
    setState(() {
      _selection = next;
      _validating = true;
    });
    try {
      final card = await widget.service.workspace.buildPublicReadingList(next);
      if (!mounted || sequence != _validationSeq) return;
      final text = card.toPublicShareText();
      final bytes = utf8.encode(jsonEncode(encodeShareCard(card))).length;
      setState(() {
        _verified = (ids: next, card: card, text: text, bytes: bytes);
        _validating = false;
      });
    } catch (error, stack) {
      if (!mounted || sequence != _validationSeq) return;
      setState(() {
        _selection = _verified?.ids ?? const {};
        _validating = false;
      });
      showMangaError(context, error, stack, message: error is ShareCardException ? error.message : '书单校验失败');
    }
  }

  Widget _preview(String text) => MangaSheet(
    title: '公开内容预览',
    child: SingleChildScrollView(padding: const EdgeInsets.all(CampusGap.large), child: Text(text)),
  );

  Widget _actions() {
    final snapshot = _verified;
    final card = snapshot?.card;
    final text = snapshot?.text ?? '';
    final share = widget.runtime.shareCard;
    final supportsSystem = campusIsOhos || campusIsAndroid || campusIsIos;
    final actions = <(String, IconData, Future<void> Function()?)>[
      ('发给好友', CampusIcons.send, share == null ? null : () => share(context, card!)),
      (campusIsOhos ? '碰一碰' : '系统分享', CampusIcons.share, !supportsSystem ? null : () async {
        final ok = await ChannelFilePublisher.shareText(title: card!.listTitle, text: text);
        if (!ok && mounted && card == _verified?.card) showCampusToast(context, '系统分享未完成');
      }),
      ('复制文字', CampusIcons.copy, () async {
        await Clipboard.setData(ClipboardData(text: text));
        if (mounted && card == _verified?.card) showCampusToast(context, '已复制公开书单');
      }),
      if (widget.mangaId == null)
        ('预览', CampusIcons.open, () => showCampusSheet<void>(context: context, builder: (_) => _preview(text))),
    ];
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: CampusGap.large, vertical: CampusGap.small),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        spacing: CampusGap.tight,
        children: [
          if (widget.mangaId == null) ...[
            Text('已选 ${_selection.length} / ${MangaReadingListShare.maxItems} 本'),
            if (!_validating && snapshot != null && snapshot.bytes * 5 > MangaReadingListShare.maxBytes * 4)
              const Text('内容接近上限'),
          ],
          LayoutBuilder(
            builder: (context, constraints) {
              final button = OutlinedButtonTheme.of(context).style;
              final style = button?.textStyle?.resolve({});
              final iconSize = button?.iconSize?.resolve({}) ?? 18;
              final half = (constraints.maxWidth - CampusGap.small) / 2;
              // 主题内边距、图标和最大图文间隔固定，按最长的实际按钮文字决定是否分列。
              final fits = actions.every((item) => campusTextWidth(context, item.$1, style: style) +
                  2 * CampusGap.medium + iconSize + CampusGap.small <= half);
              return Wrap(
                spacing: CampusGap.small,
                runSpacing: CampusGap.tight,
                children: [
                  for (final (label, icon, run) in actions)
                    SizedBox(
                      width: fits ? half : constraints.maxWidth,
                      child: mangaAction(
                        label, icon, card == null || _busy || _validating || run == null ? null : () => _run(card, run),
                      ),
                    ),
                ],
              );
            },
          ),
        ],
      ),
    );
  }

  Future<void> _run(MangaReadingListShare card, Future<void> Function() action) async {
    if (_busy || _validating || card != _verified?.card) return;
    setState(() => _busy = true);
    try {
      await action();
    } catch (error, stack) {
      if (mounted && card == _verified?.card) {
        showMangaError(context, error, stack, message: error is ShareCardException ? error.message : '书单操作失败');
      }
    } finally {
      if (mounted && card == _verified?.card) setState(() => _busy = false);
    }
  }

  Widget _books() => ValueListenableBuilder(
    valueListenable: _query,
    builder: (context, value, _) => MangaPagedList<MangaLibraryEntry>(
      service: widget.service,
      shrinkWrap: true,
      searching: true,
      showSearchField: false,
      externalQuery: value.text,
      hint: '搜索书架',
      load: (q, offset, limit) => widget.service.workspace.library(query: q, offset: offset, limit: limit),
      emptyBuilder: (context, query) => CampusActivityEmpty(
        icon: CampusIcons.library,
        title: query.isEmpty ? '书架暂无漫画' : '书架里没有找到',
        action: query.isEmpty
            ? mangaAction('返回', CampusIcons.back, () => Navigator.maybePop(context))
            : mangaAction('清空搜索', CampusIcons.close, _query.clear),
      ),
      sliverBuilder: (_, items) => SliverList.builder(
        itemCount: items.length,
        itemBuilder: (context, index) {
          final item = items[index];
          final checked = _selection.contains(item.id);
          return ListTile(
            key: ValueKey(item.id),
            title: BalancedText(item.title),
            trailing: CampusIcon(checked ? CampusIcons.check : CampusIcons.add),
            selected: checked,
            onTap: _busy ? null : () => _toggle(item.id),
          );
        },
      ),
    ),
  );

  @override
  Widget build(BuildContext context) {
    final snapshot = _verified;
    return CampusKnockShareScope(
      enabled: snapshot != null && !_validating && !_busy,
      payloadKey: snapshot?.card,
      onActivate: () => CampusOhosShare.setKnockText(title: snapshot!.card.listTitle, text: snapshot.text),
      child: MangaSheet(
        title: widget.mangaId == null ? '公开书单分享' : '分享本书',
        child: _staleBook ? CampusActivityEmpty(
          icon: CampusIcons.library,
          title: '书库已恢复，请返回重新选择',
          action: mangaAction('返回', CampusIcons.back, () => Navigator.maybePop(context)),
        ) : LayoutBuilder(
          builder: (context, constraints) => Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              if (widget.mangaId case final id?)
                Flexible(
                  child: snapshot == null
                      ? _validating
                          ? const CampusLoading(label: '读取中')
                          : CampusLoadError(message: '无法生成分享内容', onRetry: () => _toggle(id))
                      : SingleChildScrollView(
                          padding: const EdgeInsets.symmetric(horizontal: CampusGap.large),
                          child: Text(snapshot.text),
                        ),
                )
              else ...[
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: CampusGap.large),
                  child: ConstrainedBox(
                    constraints: const BoxConstraints(minHeight: kMinInteractiveDimension),
                    child: CampusSearchField(
                      controller: _query,
                      hint: '搜索书架',
                      enableIMEPersonalizedLearning: !widget.service.confirmedIncognito,
                    ),
                  ),
                ),
                Flexible(child: _books()),
              ],
              ConstrainedBox(
                // 预留搜索和一行书目，窄屏单列操作尽量完整展示，键盘升起时可独立滚动。
                constraints: BoxConstraints(maxHeight: math.max(
                  constraints.maxHeight * .4,
                  constraints.maxHeight - 2 * kMinInteractiveDimension - CampusGap.small,
                )),
                child: CampusScrollFade(child: SingleChildScrollView(child: _actions())),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
