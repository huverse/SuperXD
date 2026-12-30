import 'dart:async';

import 'package:flutter/material.dart';

import 'package:superxd/domain/anime_models.dart';
import 'package:superxd/domain/anime_sync_models.dart';
import 'package:superxd/domain/campus_log.dart';
import 'package:superxd/theme/campus_glass_button.dart';
import 'package:superxd/theme/campus_glass_controls.dart';
import 'package:superxd/theme/campus_glass_menu.dart';
import 'package:superxd/theme/campus_icons.dart';
import 'package:superxd/theme/campus_loading.dart';
import 'package:superxd/theme/campus_palette.dart';
import 'package:superxd/theme/campus_progress_ring.dart';
import 'package:superxd/theme/campus_theme.dart';
import 'package:superxd/theme/campus_tokens.dart';
import 'package:superxd/theme/campus_transitions.dart';
import 'package:superxd/toolbox/cinema/anime/anime_service.dart';
import 'package:superxd/toolbox/cinema/anime/anime_sync_bangumi_port.dart';
import 'package:superxd/toolbox/cinema/anime/anime_ui_kit.dart';
import 'package:superxd/toolbox/cinema/anime/player/anime_player_overlays.dart';

/// 详情、播放面板共用。读失败时不允许将已有评价覆盖为「想看」。
class AnimeFollowPill extends StatefulWidget {
  const AnimeFollowPill({
    super.key,
    required this.service,
    required this.subject,
    this.onChanged,
    this.iconOnly = false,
    this.hideScore = false,
  });

  final AnimeService service;
  final AnimeSubject subject;
  final ValueChanged<AnimeFollowRecord?>? onChanged;

  /// 播放舞台顶栏使用，固定 48dp 触区并复用同一追番状态。
  final bool iconOnly;
  final bool hideScore;

  static String label(AnimeFollowRecord? record, {bool hideScore = false}) {
    if (record == null) return '加入追番';
    if (hideScore || record.score == 0) return record.status.label;
    return '${record.status.label} · ${record.score} 分';
  }

  @override
  State<AnimeFollowPill> createState() => _AnimeFollowPillState();
}

class _AnimeFollowPillState extends State<AnimeFollowPill> {
  AnimeFollowRecord? _record;
  bool _reading = false, _saving = false, _failed = false;
  int _revision = -1, _request = 0;

  @override
  void initState() {
    super.initState();
    widget.service.addListener(_refresh);
    unawaited(_read());
  }

  @override
  void didUpdateWidget(AnimeFollowPill oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.service != widget.service) {
      oldWidget.service.removeListener(_refresh);
      widget.service.addListener(_refresh);
    } else if (oldWidget.subject.subjectId == widget.subject.subjectId) {
      return;
    }
    _record = null;
    _saving = false;
    unawaited(_read());
  }

  @override
  void dispose() {
    widget.service.removeListener(_refresh);
    super.dispose();
  }

  void _refresh() {
    if (!_saving && _revision != widget.service.followRevision) unawaited(_read());
  }

  Future<void> _read() async {
    final request = ++_request;
    final service = widget.service;
    _revision = service.followRevision;
    setState(() {
      _reading = true;
      _failed = false;
    });
    try {
      final record = await service.workspace.loadFollow(widget.subject.subjectId);
      if (!mounted || request != _request) return;
      setState(() => _record = record);
      widget.onChanged?.call(record);
    } catch (error, stack) {
      campusLog('[Anime] action=subject_follow errorType=${error.runtimeType}\n$stack');
      if (mounted && request == _request) setState(() => _failed = true);
    } finally {
      if (mounted && request == _request) setState(() => _reading = false);
    }
  }

  Future<void> _edit() async {
    if (!mounted || _reading || _saving || _failed) return;
    // 播放器控件会自动隐藏，提示操作与异步同步跟随页面，不依赖按钮的存活时间。
    final owner = ModalRoute.of(context)?.subtreeContext ?? context;
    if (_record != null) {
      await showAnimeFollowSheet(owner, widget.service, widget.subject);
      return;
    }
    final request = _request;
    final service = widget.service;
    final generation = service.dataGeneration;
    final record = AnimeFollowRecord(
      subject: widget.subject,
      subjectId: widget.subject.subjectId,
      status: AnimeFollowStatus.wish,
      updatedAt: DateTime.now().toUtc(),
    );
    setState(() => _saving = true);
    final saved = await service.saveFollow(record);
    if (!mounted || request != _request) return;
    setState(() => _saving = false);
    if (!saved || generation != service.dataGeneration) {
      showCampusToast(context, '追番可能未更新，核对后再试');
      await _read();
      return;
    }
    _revision = service.followRevision;
    setState(() => _record = record);
    widget.onChanged?.call(record);
    if (owner.mounted) {
      showCampusToast(
        owner,
        '已加入想看',
        action: '改状态',
        onAction: () {
          if (owner.mounted && generation == service.dataGeneration) {
            unawaited(showAnimeFollowSheet(owner, service, record.subject!));
          }
        },
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    final record = _record;
    final palette = CampusPalette.of(context);
    final label = AnimeFollowPill.label(record, hideScore: widget.hideScore);
    final busy = _saving || _reading;
    if (widget.iconOnly) {
      return IconButton(
        tooltip: _failed
            ? '重试追番'
            : record == null
            ? label
            : '追番状态 · $label',
        isSelected: record != null && !_failed,
        onPressed: busy
            ? null
            : _failed
            ? _read
            : _edit,
        style: ButtonStyle(
          minimumSize: const WidgetStatePropertyAll(Size.square(48)),
          backgroundColor: record != null && !_failed ? WidgetStatePropertyAll(palette.accent) : null,
        ),
        icon: busy
            ? const CampusLoader(size: 20, color: Colors.white)
            : CampusIcon(_failed ? CampusIcons.sync : CampusIcons.follow, color: Colors.white),
      );
    }
    if (_failed) return CampusLoadError(message: '读取追番失败', onRetry: _read);
    return FilledButton(
      style: FilledButton.styleFrom(
        foregroundColor: palette.primary,
        padding: const EdgeInsets.symmetric(horizontal: CampusGap.small, vertical: CampusGap.tight),
        backgroundBuilder: (context, states, child) =>
            CampusGlassButtonSurface(states: {...states, if (record != null) WidgetState.selected}, child: child!),
      ),
      onPressed: busy ? null : _edit,
      child: Row(
        spacing: CampusGap.tight,
        mainAxisSize: MainAxisSize.min,
        children: [
          if (busy)
            const CampusProgressRing(size: 20, child: CampusIcon(CampusIcons.follow, size: 12))
          else
            const CampusIcon(CampusIcons.follow, size: 20),
          Flexible(
            child: Text(
              label,
              semanticsLabel: widget.hideScore ? AnimeFollowPill.label(record) : null,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
            ),
          ),
          if (record != null) const CampusIcon(CampusIcons.expand, size: 18),
        ],
      ),
    );
  }
}

typedef _FollowResult = ({AnimeFollowRecord record, bool removed, String? username});

Future<bool> showAnimeFollowSheet(BuildContext context, AnimeService service, AnimeSubject subject) async {
  final generation = service.dataGeneration;
  final result = await showAnimePlayerSheet<_FollowResult>(
    context: context,
    service: service,
    builder: (_) => AnimeFollowSheet(service: service, subject: subject),
  );
  if (result == null) return false;
  if (!context.mounted || generation != service.dataGeneration) return true;
  if (result.removed) {
    showCampusToast(
      context,
      '已移出追番',
      action: '撤销',
      onAction: () async {
        if (!context.mounted || generation != service.dataGeneration) return;
        final restored = await service.restoreFollow(result.record);
        if (context.mounted) showCampusToast(context, restored ? '已恢复追番' : '未能恢复，核对追番列表');
      },
    );
  } else if (result.username case final username?) {
    showCampusToast(context, '已存在本机，正在同步');
    await _sync(context, service, result.record, username, generation);
  } else {
    showCampusToast(context, '已保存追番');
  }
  return true;
}

// 沿用同步页的授权、冲突检查和待办。只提交本条，决不把预览中的其他收藏一起推送。
Future<void> _sync(
  BuildContext context,
  AnimeService service,
  AnimeFollowRecord record,
  String username,
  int generation,
) async {
  final tracker = service.ports.tracking;
  final id = record.subject?.bangumiId;
  if (tracker == null || id == null) {
    showCampusToast(context, '已存在本机，同步失败');
    return;
  }
  bool stopped() => !context.mounted || generation != service.dataGeneration;
  Future<void> checkAccount() async {
    final account = await tracker.trackingAccount();
    if (stopped() ||
        account == null ||
        account.needsReauth ||
        account.pending != null ||
        account.username != username) {
      throw StateError('追踪授权已变化');
    }
  }

  try {
    await checkAccount();
    final preview = await tracker.previewTracking(AnimeTrackingStrategy.localFirst, layer: AnimeCollectionLayer.all);
    if (stopped()) return;
    final row = preview.changes.singleWhere((item) => item.merged.subjectId == id);
    if (row.direction == AnimeTrackingDirection.pull ||
        !record.sameRevision(await service.workspace.loadFollow(record.subjectId))) {
      throw StateError('追番版本已变化');
    }
    final overwrite = preview.reviewOverwrites.contains(id);
    if (!context.mounted || stopped()) return;
    if (overwrite &&
        !await showAnimePlayerConfirm(
          context,
          title: '覆盖远端已有评价？',
          message: '远端的评分、吐槽或标签会被改写或清空。',
          action: '确认覆盖',
          destructive: true,
        )) {
      if (context.mounted) showCampusToast(context, '已保存到本机，未覆盖远端评价');
      return;
    }
    if (stopped()) return;
    await checkAccount();
    if (row.direction == AnimeTrackingDirection.push) {
      await preview.apply({id}, (_) {}, stopped, confirmedReviewOverwrites: {if (overwrite) id});
    }
    if (context.mounted && !stopped()) showCampusToast(context, '已同步到 Bangumi');
  } catch (error, stack) {
    campusLog('[Anime] action=sync_follow errorType=${error.runtimeType}\n$stack');
    if (context.mounted && !stopped()) showCampusToast(context, '已存在本机，同步失败');
  }
}

// 按工作区和清库代次隔离，最多保留最近 16 部未保存的草稿。远端同步选择不跨弹层恢复。
typedef _Draft = ({AnimeFollowRecord edit, String input});
final _drafts = Expando<Map<(int, String), _Draft>>();

class AnimeFollowSheet extends StatefulWidget {
  const AnimeFollowSheet({super.key, required this.service, required this.subject});
  final AnimeService service;
  final AnimeSubject subject;

  @override
  State<AnimeFollowSheet> createState() => _AnimeFollowSheetState();
}

class _AnimeFollowSheetState extends State<AnimeFollowSheet> {
  final _form = GlobalKey<FormState>();
  final _tagInput = TextEditingController();
  late final int _generation;
  late final _key = (_generation, widget.subject.subjectId);
  late final _cache = _drafts[widget.service] ??= {};
  AnimeFollowRecord? _original;
  late AnimeFollowRecord _edit;
  String? _username, _error;
  bool _syncEnabled = false, _loading = true, _failed = false, _busy = false, _confirming = false;
  double _dragDistance = 0;

  bool get _current => mounted && _generation == widget.service.dataGeneration;
  bool get _dirty => _cache.containsKey(_key) || _syncEnabled;

  @override
  void initState() {
    super.initState();
    _generation = widget.service.dataGeneration;
    unawaited(_load());
    if ((widget.subject.bangumiId ?? 0) > 0 && widget.service.ports.tracking != null) {
      unawaited(_account());
    }
  }

  @override
  void dispose() {
    _tagInput.dispose();
    super.dispose();
  }

  Future<void> _account() async {
    try {
      final account = await widget.service.ports.tracking!.trackingAccount();
      if (_current && account != null && !account.needsReauth && account.pending == null) {
        setState(() => _username = account.username);
      }
    } catch (error, stack) {
      campusLog('[Anime] action=follow_account errorType=${error.runtimeType}\n$stack');
    }
  }

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _failed = false;
    });
    try {
      final record = await widget.service.workspace.loadFollow(widget.subject.subjectId);
      if (!_current) return;
      if (record != null && record.subjectId != widget.subject.subjectId) throw const FormatException('追番编号不符');
      _original = record;
      _cache.removeWhere((key, _) => key.$1 != _generation);
      final draft = _cache[_key];
      _edit =
          draft?.edit ??
          record ??
          AnimeFollowRecord(
            subjectId: widget.subject.subjectId,
            subject: widget.subject,
            status: AnimeFollowStatus.wish,
            updatedAt: DateTime.now().toUtc(),
          );
      _tagInput.text = draft?.input ?? '';
    } catch (error, stack) {
      campusLog('[Anime] action=subject_follow errorType=${error.runtimeType}\n$stack');
      if (mounted) _failed = true;
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  void _change(AnimeFollowRecord next) {
    if (!_current || _busy) return;
    setState(() {
      _error = null;
      _edit = next;
      _cache.remove(_key);
      if (!_edit.sameRevision(_original) || _tagInput.text.isNotEmpty) {
        if (_cache.length >= 16) _cache.remove(_cache.keys.first);
        _cache[_key] = (edit: _edit, input: _tagInput.text);
      }
    });
  }

  Future<void> _close() async {
    if (_busy || _confirming || ModalRoute.isCurrentOf(context) != true) return;
    if (_dirty && _current) {
      _confirming = true;
      final close = await showAnimePlayerConfirm(
        context,
        title: '放弃修改？',
        message: '本次不保存，重新打开仍可继续编辑草稿。',
        action: '放弃修改',
        cancel: '继续编辑',
        destructive: true,
      );
      _confirming = false;
      if (!mounted || !close || ModalRoute.isCurrentOf(context) != true) return;
    }
    Navigator.pop(context);
  }

  Future<void> _remove(BuildContext anchor) async {
    final remove = await showAnimePlayerMenu<bool>(
      anchor,
      items: const [CampusMenuItem(value: true, label: '移除追番', icon: CampusIcons.delete, destructive: true)],
    );
    if (!mounted || remove != true || _busy) return;
    final confirmed = await showAnimePlayerConfirm(
      context,
      title: '移除追番？',
      message: '个人评价和标签也会移除，观看记录保留。',
      action: '移除追番',
      destructive: true,
    );
    if (!confirmed || !_current || _busy) return;
    setState(() => _busy = true);
    final ok = await widget.service.deleteFollow(widget.subject.subjectId);
    if (!mounted || ModalRoute.isCurrentOf(context) != true) return;
    if (!ok) {
      setState(() {
        _busy = false;
        _error = '未能确认移除，核对后再试';
      });
      return;
    }
    _cache.remove(_key);
    Navigator.pop(context, (record: _original!, removed: true, username: null));
  }

  // 既有标签逐项保留，即使标签内本身含逗号也不重新拆分。
  List<String> get _tags => {
    ..._edit.tags,
    ..._tagInput.text.split(RegExp('[,，、]')).map((value) => value.trim()).where((value) => value.isNotEmpty),
  }.toList();

  String? _validateTags(String? _) {
    final tags = _tags;
    if (tags.length > 10) return '标签最多 10 个';
    if (tags.any((tag) => tag.runes.length > 10)) return '每个标签限 10 字';
    if (!tags.every(AnimeSyncLocalFollow.isPortableTag)) return '请移除链接、路径、媒体文件名或敏感信息';
    return null;
  }

  void _addTags() {
    if (_tagInput.text.isEmpty || !_form.currentState!.validate()) return;
    final tags = _tags;
    _tagInput.clear();
    _change(_edit.copyWith(tags: tags));
  }

  Future<void> _createGroup() async {
    final field = GlobalKey<FormFieldState<String>>();
    final group = await showAnimePlayerDialog<String>(
      context: context,
      builder: (dialog) {
        void submit() {
          if (ModalRoute.isCurrentOf(dialog) != true || !field.currentState!.validate()) return;
          Navigator.pop(dialog, field.currentState!.value!.trim());
        }

        return CampusGlassDialog(
          title: const Text('新建分组'),
          scrollable: true,
          content: Padding(
            padding: EdgeInsets.only(top: campusFieldGap(dialog)),
            child: TextFormField(
              key: field,
              autofocus: true,
              maxLength: 32,
              decoration: const InputDecoration(labelText: '分组名称'),
              validator: (name) => (name ?? '').trim().isEmpty ? '输入分组名称' : null,
              onFieldSubmitted: (_) => submit(),
            ),
          ),
          actions: [
            TextButton.icon(
              onPressed: () => Navigator.pop(dialog),
              icon: const CampusIcon(CampusIcons.close),
              label: const Text('取消'),
            ),
            FilledButton.icon(onPressed: submit, icon: const CampusIcon(CampusIcons.add), label: const Text('添加')),
          ],
        );
      },
    );
    if (group != null && _current) _change(_edit.copyWith(customGroup: group));
  }

  Future<void> _save() async {
    if (!_current || _busy || !_form.currentState!.validate()) return;
    if (_edit.score < 0 || _edit.score > 10) {
      setState(() => _error = '重新选择个人评分');
      return;
    }
    FocusScope.of(context).unfocus();
    setState(() {
      _busy = true;
      _error = null;
    });
    final service = widget.service;
    final before = _original;
    final next = _edit.copyWith(subject: widget.subject, tags: _tags);
    final groupOnly = next.copyWith(customGroup: before?.customGroup).sameRevision(before);
    final now = DateTime.now().toUtc();
    final record = groupOnly
        ? next
        : next.copyWith(
            updatedAt: before != null && !now.isAfter(before.updatedAt)
                ? before.updatedAt.add(const Duration(microseconds: 1))
                : now,
          );
    final saved = groupOnly
        ? next.customGroup == before!.customGroup ||
              await service.setFollowCustomGroup(next.subjectId, next.customGroup)
        : await service.saveFollow(record);
    if (!mounted || ModalRoute.isCurrentOf(context) != true) return;
    if (!saved) {
      setState(() {
        _busy = false;
        _error = '保存失败，核对后再试';
      });
      return;
    }
    _cache.remove(_key);
    Navigator.pop(context, (record: record, removed: false, username: _syncEnabled ? _username : null));
  }

  Widget _body(BuildContext context) {
    final text = Theme.of(context).textTheme;
    final palette = CampusPalette.of(context);
    final gap = campusFieldGap(context);
    final groups = {'', for (final group in widget.service.followGroups) group.name, _edit.customGroup};
    return Form(
      key: _form,
      child: SingleChildScrollView(
        padding: const EdgeInsets.fromLTRB(CampusGap.large, CampusGap.small, CampusGap.large, CampusGap.medium),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(widget.subject.displayTitle, maxLines: 2, overflow: TextOverflow.ellipsis, style: text.bodyMedium),
            const SizedBox(height: CampusGap.medium),
            Wrap(
              spacing: CampusGap.small,
              runSpacing: CampusGap.small,
              children: [
                for (final status in AnimeFollowStatus.values.skip(1))
                  CampusGlassChip(
                    label: status.label,
                    leading: CampusIcon(status.icon, size: 18),
                    selected: _edit.status == status,
                    onSelected: (selected) {
                      if (selected) _change(_edit.copyWith(status: status));
                    },
                  ),
              ],
            ),
            const SizedBox(height: CampusGap.medium),
            _ScoreBar(
              value: _edit.score,
              onChanged: (score) {
                if (_edit.score != score) _change(_edit.copyWith(score: score));
              },
            ),
            SizedBox(height: gap),
            TextFormField(
              initialValue: _edit.comment,
              decoration: const InputDecoration(labelText: '吐槽', alignLabelWithHint: true, errorMaxLines: 3),
              minLines: 2,
              maxLines: 5,
              maxLength: 380,
              onChanged: (value) => _change(_edit.copyWith(comment: value)),
              validator: (input) {
                final comment = input ?? '';
                if (comment.runes.length > 380) return '吐槽最多 380 字';
                return AnimeSyncLocalFollow.isPortableComment(comment) ? null : '请移除链接、路径、媒体文件名或敏感信息';
              },
            ),
            if (_edit.tags.isNotEmpty)
              Wrap(
                spacing: CampusGap.small,
                runSpacing: CampusGap.small,
                children: [
                  for (final tag in _edit.tags)
                    FilledButton.icon(
                      iconAlignment: IconAlignment.end,
                      icon: CampusIcon(CampusIcons.close, size: 16, semanticLabel: '移除标签'),
                      label: Text(tag),
                      onPressed: () => _change(_edit.copyWith(tags: [..._edit.tags]..remove(tag))),
                    ),
                ],
              ),
            SizedBox(height: gap),
            TextFormField(
              controller: _tagInput,
              maxLength: 512,
              textInputAction: TextInputAction.done,
              decoration: InputDecoration(
                labelText: '我的标签',
                counterText: '',
                helperText: '逗号分隔，最多 10 个',
                helperMaxLines: 2,
                errorMaxLines: 3,
                suffixIcon: IconButton(tooltip: '添加标签', onPressed: _addTags, icon: const CampusIcon(CampusIcons.add)),
              ),
              onChanged: (_) => _change(_edit),
              onFieldSubmitted: (_) => _addTags(),
              validator: _validateTags,
            ),
            SizedBox(height: gap),
            Row(
              spacing: CampusGap.small,
              children: [
                Expanded(
                  child: CampusMenuField<String>(
                    label: '分组',
                    value: _edit.customGroup,
                    items: [
                      for (final name in groups)
                        CampusMenuItem(value: name, label: name.isEmpty ? '未分组' : name, icon: CampusIcons.folder),
                    ],
                    onChanged: (name) => _change(_edit.copyWith(customGroup: name)),
                  ),
                ),
                IconButton(tooltip: '新建分组', onPressed: _createGroup, icon: const CampusIcon(CampusIcons.add)),
              ],
            ),
            if (_username != null)
              CampusSwitchTile(
                contentPadding: EdgeInsets.zero,
                title: const Text('同步到 Bangumi'),
                subtitle: Text(
                  '同步状态及评价，公开收藏可能被他人看到。',
                  style: text.bodyMedium?.copyWith(color: palette.onSurfaceVariant),
                ),
                value: _syncEnabled,
                onChanged: (value) => setState(() => _syncEnabled = value),
              ),
          ],
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final palette = CampusPalette.of(context);
    return PopScope<_FollowResult>(
      canPop: !_busy && !_dirty,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) unawaited(_close());
      },
      // 系统 BottomSheet 的下滑直接 pop，先在内容内接管拖动，统一经过草稿确认。
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onVerticalDragStart: (_) => _dragDistance = 0,
        onVerticalDragUpdate: (event) => _dragDistance += event.primaryDelta ?? 0,
        onVerticalDragEnd: (event) {
          if (_dragDistance > 56 || (event.primaryVelocity ?? 0) > 900) unawaited(_close());
        },
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: AnimeWidth.form),
          child: CampusSheetPanel(
            initialMaxFraction: .88,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: CampusGap.large),
                  child: Row(
                    children: [
                      Expanded(child: Text('我的追番', style: Theme.of(context).textTheme.titleLarge)),
                      if (_original != null) CampusMenuButton(label: '追番操作', onOpen: _busy ? null : _remove),
                      IconButton(
                        tooltip: '关闭',
                        onPressed: _busy ? null : _close,
                        icon: const CampusIcon(CampusIcons.close),
                      ),
                    ],
                  ),
                ),
                Flexible(
                  child: _loading
                      ? const CampusLoading(label: '读取追番')
                      : _failed || !_current
                      ? CampusLoadError(message: '读取追番失败', onRetry: _load)
                      : CampusReloadGuard(loading: _busy, child: _body(context)),
                ),
                if (_error case final message?)
                  Text(
                    message,
                    textAlign: TextAlign.center,
                    style: TextStyle(color: palette.danger),
                  ),
                if (!_loading && !_failed && _current)
                  CampusToastAnchor(
                    child: Padding(
                      padding: const EdgeInsets.symmetric(horizontal: CampusGap.large, vertical: CampusGap.small),
                      child: FilledButton(
                        style: campusProminent,
                        onPressed: _busy ? null : _save,
                        child: CampusBusyContent(
                          busy: _busy,
                          label: '保存',
                          busyLabel: '正在保存',
                          icon: const CampusIcon(CampusIcons.check),
                        ),
                      ),
                    ),
                  ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _ScoreBar extends StatelessWidget {
  const _ScoreBar({required this.value, required this.onChanged});
  final int value;
  final ValueChanged<int> onChanged;

  static const _labels = ['未评分', '不忍直视', '很差', '差', '较差', '不过不失', '还行', '推荐', '力荐', '神作', '超神作'];

  static String _label(int score) => score >= 0 && score < _labels.length ? _labels[score] : '重新评分';

  @override
  Widget build(BuildContext context) {
    final palette = CampusPalette.of(context);
    final text = Theme.of(context).textTheme;
    final style = text.bodyMedium?.copyWith(fontFeatures: const [FontFeature.tabularFigures()]);
    final selected = value.clamp(0, 10);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Wrap(
          alignment: WrapAlignment.spaceBetween,
          spacing: CampusGap.small,
          runSpacing: CampusGap.tight,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            Text('评分', style: text.titleMedium),
            Text(_label(value), style: text.bodyMedium),
          ],
        ),
        Semantics(
          container: true,
          excludeSemantics: true,
          slider: true,
          label: '个人评分',
          value: value == 0 ? '未评分' : '$value 分，${_label(value)}',
          increasedValue: selected < 10 ? '${selected + 1} 分' : null,
          decreasedValue: selected > 1
              ? '${selected - 1} 分'
              : selected == 1
              ? '未评分'
              : null,
          onIncrease: selected < 10 ? () => onChanged(selected + 1) : null,
          onDecrease: selected > 0 ? () => onChanged(selected - 1) : null,
          child: LayoutBuilder(
            builder: (context, constraints) {
              int score(Offset point) => ((point.dx / constraints.maxWidth * 10).floor() + 1).clamp(1, 10);
              void drag(Offset point) => onChanged(score(point));

              return GestureDetector(
                behavior: HitTestBehavior.opaque,
                onTapUp: (event) {
                  final next = score(event.localPosition);
                  onChanged(next == value ? 0 : next);
                },
                onHorizontalDragStart: (event) => drag(event.localPosition),
                onHorizontalDragUpdate: (event) => drag(event.localPosition),
                child: ConstrainedBox(
                  constraints: const BoxConstraints(minHeight: 48),
                  child: Row(
                    children: [
                      for (int i = 1; i <= 10; i++)
                        Expanded(
                          child: DecoratedBox(
                            decoration: ShapeDecoration(
                              shape: const StadiumBorder(),
                              color: i == value ? palette.accent : palette.outlineSubtle.withValues(alpha: .25),
                            ),
                            child: Padding(
                              padding: const EdgeInsets.symmetric(vertical: CampusGap.tight),
                              child: FittedBox(
                                fit: BoxFit.scaleDown,
                                child: Text(
                                  '$i',
                                  style: style?.copyWith(color: i == value ? Colors.white : palette.onSurface),
                                ),
                              ),
                            ),
                          ),
                        ),
                    ],
                  ),
                ),
              );
            },
          ),
        ),
      ],
    );
  }
}
