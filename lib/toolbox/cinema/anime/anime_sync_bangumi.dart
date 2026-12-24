import 'dart:async';

import 'package:flutter/foundation.dart' show listEquals;
import 'package:flutter/material.dart';

import 'package:superxd/domain/anime_models.dart';
import 'package:superxd/domain/anime_sync_models.dart';
import 'package:superxd/domain/campus_log.dart';
import 'package:superxd/theme/campus_glass_button.dart';
import 'package:superxd/theme/campus_glass_controls.dart';
import 'package:superxd/theme/campus_glass_menu.dart';
import 'package:superxd/theme/campus_glass_tier.dart';
import 'package:superxd/theme/campus_icons.dart';
import 'package:superxd/theme/campus_loading.dart';
import 'package:superxd/theme/campus_palette.dart';
import 'package:superxd/theme/campus_progress_ring.dart';
import 'package:superxd/theme/campus_surface.dart';
import 'package:superxd/theme/campus_tokens.dart';
import 'package:superxd/theme/campus_transitions.dart';
import 'package:superxd/theme/campus_typesetting.dart';
import 'package:superxd/theme/dot_separated_text.dart';
import 'package:superxd/theme/scroll_edge_fade.dart';
import 'package:superxd/toolbox/cinema/anime/anime_link_inbox.dart';
import 'package:superxd/toolbox/cinema/anime/anime_service.dart';
import 'package:superxd/toolbox/cinema/anime/anime_sync_bangumi_auth.dart';
import 'package:superxd/toolbox/cinema/anime/anime_sync_bangumi_port.dart';
import 'package:superxd/toolbox/cinema/anime/anime_ui_kit.dart';

class AnimeBangumiPanel extends StatefulWidget {
  const AnimeBangumiPanel({super.key, required this.service, required this.onBusy, required this.onRead});

  final AnimeService service;
  final ValueChanged<bool> onBusy;
  final ValueChanged<bool> onRead;

  @override
  State<AnimeBangumiPanel> createState() => _AnimeBangumiPanelState();
}

enum _Task { disconnect, retry, discard, preview, apply, episodes, syncEpisodes, autoPush }

enum _Group {
  overwrite('会清空或覆盖远端评价'),
  upload('上传到 Bangumi'),
  download('更新到本机'),
  unchanged('无变化'),
  episodes('逐部核对已看分集');

  const _Group(this.label);
  final String label;
}

const _strategies = [
  CampusMenuItem(value: AnimeTrackingStrategy.newestFirst, label: '较新优先', icon: CampusIcons.history),
  CampusMenuItem(value: AnimeTrackingStrategy.localFirst, label: '本机优先', icon: CampusIcons.phone),
  CampusMenuItem(value: AnimeTrackingStrategy.remoteFirst, label: '远端优先', icon: CampusIcons.web),
];

final _prominent = campusProminent.copyWith(minimumSize: const WidgetStatePropertyAll(Size(48, 52)));

class _AnimeBangumiPanelState extends State<AnimeBangumiPanel> {
  AnimeTrackingPort? get _tracker => widget.service.ports.tracking;

  AnimeTrackingAccount? _account;
  AnimeTrackingStrategy _strategy = AnimeTrackingStrategy.newestFirst;
  bool _status = true;
  bool _review = false;
  bool _watched = true;
  bool get _showEpisodes => _watched && !widget.service.settings.incognito;
  bool get _collections => _status || _review;

  // 仅看分集时，状态预览只提供已授权的远端条目和分集回调，不提交收藏。
  AnimeCollectionLayer get _layer => !_review
      ? AnimeCollectionLayer.status
      : _status
      ? AnimeCollectionLayer.all
      : AnimeCollectionLayer.review;

  AnimeTrackingPreview? _plan;
  final _groups = <_Group, List<AnimeTrackingChange>>{};
  AnimeTrackingEpisodes? _episodes;
  int? _episodeSubject;
  int? _readingSubject;
  _Task? _task;
  bool _loading = true;
  bool _failed = false;
  bool _stop = false;
  bool _authorizing = false;
  int _accountRevision = 0;
  int _done = 0;
  final _selected = <int>{};
  final _previewButton = GlobalKey();

  @override
  void initState() {
    super.initState();
    AnimeLinkInbox.authorizationChanges.addListener(_reloadAuthorization);
    unawaited(_load());
  }

  @override
  void dispose() {
    AnimeLinkInbox.authorizationChanges.removeListener(_reloadAuthorization);
    super.dispose();
  }

  void _reloadAuthorization() {
    if (!mounted) return;
    setState(() {
      _loading = true;
      _reset();
    });
    _authBusy(false);
    unawaited(_load());
  }

  void _reset() {
    _plan = null;
    _episodes = null;
    _episodeSubject = null;
    _selected.clear();
    _groups.clear();
  }

  Future<void> _load({bool keepPreview = false}) async {
    final revision = ++_accountRevision;
    try {
      final account = await _tracker?.trackingAccount();
      if (mounted && revision == _accountRevision) {
        setState(() {
          final changed =
              account == null ||
              account.needsReauth ||
              account.username != _account?.username ||
              account.pkce != _account?.pkce ||
              account.linkedFromShared != _account?.linkedFromShared;
          if (changed) {
            _status = _watched = true;
            _review = false;
            _strategy = AnimeTrackingStrategy.newestFirst;
          }
          _account = account;
          _loading = _failed = false;
          if (!keepPreview || changed || account.pending != null) _reset();
        });
      }
    } catch (error, stack) {
      campusLog('[AnimeTracker] action=account errorType=${error.runtimeType}\n$stack');
      if (mounted && revision == _accountRevision) {
        setState(() {
          _loading = false;
          _failed = true;
          _reset();
        });
      }
    }
  }

  void _authBusy(bool value) {
    if (!mounted || _authorizing == value) return;
    setState(() => _authorizing = value);
    if (_task == null) widget.onBusy(value);
  }

  Future<void> _authorize(Future<void> Function() bind) async {
    if (_task != null) return;
    await bind();
    if (mounted) await _load();
    _authBusy(false);
  }

  // 凭据与写入意向都以网关为准。网络异常也必须回读，不能把结果未知当成未发送。
  Future<void> _run(_Task task, Future<void> Function() action, {String? success}) async {
    if (_task != null || _authorizing) return;
    final service = widget.service;
    final writes = task == _Task.apply || task == _Task.syncEpisodes;
    final reading = task == _Task.preview || task == _Task.episodes;
    final revision = _accountRevision;
    final username = _account?.username;
    final busy = reading ? widget.onRead : widget.onBusy;
    busy(true);
    setState(() {
      _task = task;
      _stop = false;
      _done = 0;
    });
    String? notice;
    try {
      await action();
      notice = _stop ? '已停止，已处理 $_done 部' : success;
    } catch (error, stack) {
      campusLog('[AnimeTracker] action=${task.name} errorType=${error.runtimeType}\n$stack');
      // 预览失败可能已使授权失效。只回读本机授权与待办，正常账号保留上次的勾选和分集预览。
      if (reading && mounted && revision == _accountRevision) await _load(keepPreview: true);
      notice = switch (task) {
        _Task.preview ||
        _Task.episodes when _failed || _account?.needsReauth != false || _account?.pending != null => null,
        _Task.preview || _Task.episodes when _account?.username != username => '账号已切换，请重新预览',
        _Task.preview || _Task.episodes when _plan != null => '读取失败，保留上次预览',
        _Task.preview || _Task.episodes => '读取失败，请检查联网权限和授权',
        _Task.disconnect => '解绑未确认，请核对授权',
        _Task.autoPush => '设置未保存，请核对账号',
        _Task.discard => '待办未清除，请重新核对',
        _ => '同步未确认，请核对待办并重新预览',
      };
    } finally {
      if (writes && !await service.load()) notice = '本机列表刷新失败，请重新打开动漫模式';
      if (mounted && !reading) await _load();
      if (mounted) {
        setState(() {
          _task = null;
          _readingSubject = null;
        });
        busy(false);
        if (notice != null) showCampusToast(context, notice);
      }
    }
  }

  Future<void> _disconnect(BuildContext anchor) async {
    if (_task != null || _authorizing || _loading) return;
    // 浏览器回调可能在菜单或解绑确认期间换号，旧确认不能用于刚绑定的账号。
    final revision = _accountRevision;
    final chosen = await showCampusMenu<bool>(
      anchor,
      items: const [CampusMenuItem(value: true, label: '解除绑定', icon: CampusIcons.unbind, destructive: true)],
    );
    if (chosen != true || !mounted || _authorizing || revision != _accountRevision) return;
    final confirmed = await showCampusConfirm(
      context,
      title: '解除 Bangumi 绑定？',
      message: '移除本机动漫授权和待核对写入。保留收藏、历史与漫画授权。',
      action: '解除绑定',
      destructive: true,
    );
    if (confirmed && mounted && revision == _accountRevision) {
      await _run(_Task.disconnect, _tracker!.disconnectTracker, success: '已解除绑定');
    }
  }

  Future<void> _retry(AnimeTrackingPending pending) => _run(_Task.retry, () async {
    if (pending.collection == null && (await widget.service.workspace.loadSettings()).incognito) {
      if (mounted) showCampusToast(context, '无痕模式下暂停分集同步');
      return;
    }
    if (!mounted || _account?.pending != pending) return;
    if (pending.overwritesReview) {
      final confirmed = await showCampusConfirm(
        context,
        title: '重试并覆盖远端评价？',
        message: '核对后如需重试，原有评分、吐槽或标签可能被改写或清空。',
        action: '确认覆盖',
        destructive: true,
      );
      if (!confirmed || !mounted || _account?.pending != pending) return;
    }
    await pending.retry(confirmReviewOverwrite: pending.overwritesReview);
    if (mounted) showCampusToast(context, '待办已核对');
  });

  Future<void> _discard(AnimeTrackingPending pending) async {
    final confirmed = await showCampusConfirm(
      context,
      title: '放弃待办？',
      message: '保留远端现状，放弃这次写入。已生效的更改无法撤回。',
      action: '确认放弃',
      destructive: true,
    );
    if (confirmed && mounted && _account?.pending == pending) {
      await _run(_Task.discard, pending.discard, success: '已放弃待办');
    }
  }

  Future<void> _chooseStrategy(BuildContext anchor) async {
    final choice = await showCampusMenu(anchor, items: _strategies, selected: _strategy);
    if (choice == null || !mounted || _task != null || choice == _strategy) return;
    setState(() {
      _strategy = choice;
      _reset();
    });
  }

  // 需要覆盖远端评价的条目只允许逐个选择，批量操作也不能代用户同意。
  void _selectSafeChanges() {
    _selected.clear();
    for (final group in [_Group.upload, _Group.download]) {
      for (final row in _groups[group] ?? const <AnimeTrackingChange>[]) {
        _selected.add(row.merged.subjectId);
      }
    }
  }

  Future<void> _preview() => _run(_Task.preview, () async {
    final revision = _accountRevision;
    final plan = await _tracker!.previewTracking(_strategy, layer: _layer);
    if (!mounted || revision != _accountRevision) return;
    setState(() {
      _reset();
      _plan = plan;
      for (final row in plan.changes) {
        if (!_collections && row.remote == null) continue;
        final group = !_collections
            ? _Group.episodes
            : switch (row.direction) {
                AnimeTrackingDirection.push when plan.reviewOverwrites.contains(row.merged.subjectId) =>
                  _Group.overwrite,
                AnimeTrackingDirection.push => _Group.upload,
                AnimeTrackingDirection.pull => _Group.download,
                AnimeTrackingDirection.unchanged => _Group.unchanged,
              };
        (_groups[group] ??= []).add(row);
      }
      _selectSafeChanges();
    });
    // 让首项变更和合并操作同时可见，避免用户只看到页面底部的提交按钮。
    WidgetsBinding.instance.addPostFrameCallback((_) {
      final button = _previewButton.currentContext;
      if (!mounted || _plan != plan || button == null) return;
      unawaited(
        Scrollable.of(button).position.ensureVisible(
          button.findRenderObject()!,
          alignment: .06,
          duration: MediaQuery.disableAnimationsOf(context) ? Duration.zero : const Duration(milliseconds: 200),
          curve: Curves.easeOutCubic,
        ),
      );
    });
  });

  Future<void> _selectMany(BuildContext anchor, AnimeTrackingPreview preview) async {
    final select = await showCampusMenu<bool>(
      anchor,
      items: [
        if (_groups.containsKey(_Group.upload) || _groups.containsKey(_Group.download))
          const CampusMenuItem(value: true, label: '选择不覆盖评价的条目', icon: CampusIcons.selectMultiple),
        if (_selected.isNotEmpty) const CampusMenuItem(value: false, label: '取消全部选择', icon: CampusIcons.close),
      ],
    );
    if (select == null || !mounted || _task != null || _plan != preview) return;
    setState(select ? _selectSafeChanges : _selected.clear);
  }

  Future<void> _merge(AnimeTrackingPreview preview) async {
    final selected = Set<int>.unmodifiable(_selected);
    final upload = preview.changes
        .where((row) => selected.contains(row.merged.subjectId) && row.direction == AnimeTrackingDirection.push)
        .length;
    final download = selected.length - upload;
    final overwrites = preview.reviewOverwrites.intersection(selected);
    final scope = switch (_layer) {
      AnimeCollectionLayer.status => '只同步追番状态，保留两端评价。',
      AnimeCollectionLayer.review => '只同步评分、吐槽和标签，公开收藏可能被他人看到。',
      AnimeCollectionLayer.all => '同步状态及评价，公开收藏可能被他人看到。',
    };
    final confirmed = await showCampusConfirm(
      context,
      title: '合并 ${selected.length} 部收藏？',
      message: '上传 $upload 部，更新到本机 $download 部。$scope',
      action: '确认合并',
    );
    if (!confirmed || !mounted || _plan != preview) return;
    if (overwrites.isNotEmpty) {
      final accepted = await showCampusConfirm(
        context,
        title: '清空或覆盖远端评价？',
        message: '${overwrites.length} 部收藏的评分、吐槽或标签会被改写或清空。',
        action: '确认覆盖',
        destructive: true,
      );
      if (!accepted || !mounted || _plan != preview) return;
    }
    await _run(_Task.apply, () async {
      await preview.apply(
        selected,
        (done) {
          if (mounted) setState(() => _done = done);
        },
        () => _stop || !mounted || _plan != preview,
        confirmedReviewOverwrites: overwrites,
      );
      if (mounted && _plan != preview) throw StateError('授权已变化');
    }, success: '收藏已合并');
  }

  Future<void> _readEpisodes(int id) => _run(_Task.episodes, () async {
    setState(() => _readingSubject = id);
    final plan = _plan!;
    final episodes = await plan.episodes(id);
    if (!mounted || _plan != plan) return;
    setState(() {
      _episodeSubject = id;
      _episodes = episodes;
    });
  });

  Future<void> _syncEpisodes(AnimeTrackingEpisodes episodes) async {
    final confirmed = await showCampusConfirm(
      context,
      title: '同步分集进度？',
      // 长文案：说明两端写入范围与历史变更。
      message: '将 ${episodes.push.length} 集标为 Bangumi 已看，${episodes.pull.length} 集标为本机已看。保留其他集的进度。',
      action: '确认同步',
    );
    if (confirmed && mounted && _episodes == episodes) {
      await _run(_Task.syncEpisodes, episodes.apply, success: '分集进度已同步');
    }
  }

  Widget _icon(_Task task, IconData icon, {double? progress}) => _task == task
      ? CampusProgressRing(size: 24, progress: progress, child: CampusIcon(icon, size: 16))
      : CampusIcon(icon, size: 20);

  Widget _identity(AnimeTrackingAccount account) => CampusSurface(
    child: Row(
      spacing: CampusGap.medium,
      children: [
        CircleAvatar(
          backgroundColor: CampusPalette.of(context).selectedFill,
          child: CampusIcon(CampusIcons.mainAccount, color: CampusPalette.of(context).primary),
        ),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            spacing: CampusGap.tight,
            children: [
              BalancedText(account.nickname, style: Theme.of(context).textTheme.titleMedium),
              DotSeparatedText(
                '@${account.username} · ${account.pkce ? "系统登录" : "个人令牌"}',
                style: Theme.of(context).textTheme.bodyMedium,
              ),
              if (account.linkedFromShared) const BalancedText('漫画同账号联合追踪'),
              if (account.needsReauth) BalancedText('授权已失效，请重新绑定', style: _warningStyle),
            ],
          ),
        ),
        Builder(
          builder: (anchor) => IconButton(
            tooltip: '授权管理',
            icon: _icon(_Task.disconnect, CampusIcons.manage),
            onPressed: _task == null && !_authorizing ? () => _disconnect(anchor) : null,
          ),
        ),
      ],
    ),
  );

  Widget _pending(AnimeTrackingPending pending) => CampusSurface(
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      spacing: CampusGap.small,
      children: [
        Row(
          spacing: CampusGap.small,
          children: [
            CampusIcon(CampusIcons.pendingSync, color: CampusPalette.of(context).attentionText),
            Expanded(child: BalancedText('1 项同步待核对', style: Theme.of(context).textTheme.titleMedium)),
          ],
        ),
        BalancedText('番剧 #${pending.subjectId}，尚未确认是否写入。重试时会先核对。', style: _warningStyle),
        if (pending.collection case final value?) ...[
          DotSeparatedText('${_statusLabel(value)} · ${_scoreLabel(value)}'),
          if (value.comment.isNotEmpty) Text(value.comment),
          if (value.tags.isNotEmpty) Text(value.tags.join('、')),
          if (pending.overwritesReview) BalancedText('会清空或覆盖远端评价', style: _warningStyle),
        ] else
          _episodeSummary('分集', pending.episodeIds),
        Wrap(
          spacing: CampusGap.small,
          runSpacing: CampusGap.small,
          children: [
            if (pending.collection == null && widget.service.settings.incognito)
              const Text('无痕模式下暂停分集同步')
            else
              FilledButton.icon(
                onPressed: _task == null ? () => _retry(pending) : null,
                style: _prominent,
                icon: _icon(_Task.retry, CampusIcons.sync),
                label: const Text('重试'),
              ),
            OutlinedButton.icon(
              onPressed: _task == null ? () => _discard(pending) : null,
              icon: _icon(_Task.discard, CampusIcons.delete),
              label: const Text('放弃'),
            ),
          ],
        ),
      ],
    ),
  );

  TextStyle? get _warningStyle =>
      Theme.of(context).textTheme.bodyMedium?.copyWith(color: CampusPalette.of(context).attentionText);

  Widget _toggle(IconData icon, String label, bool value, ValueChanged<bool> change, {String? subtitle}) =>
      CampusSwitchTile(
        contentPadding: const EdgeInsets.symmetric(horizontal: CampusGap.large),
        leading: CampusIcon(icon, color: CampusPalette.of(context).primary),
        title: BalancedText(label),
        subtitle: subtitle == null ? null : BalancedText(subtitle, style: Theme.of(context).textTheme.bodyMedium),
        value: value,
        onChanged: (next) {
          if (_task != null) return;
          setState(() {
            change(next);
            _reset();
          });
        },
      );

  Widget _strategyCard() {
    final incognito = widget.service.settings.incognito;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        const CampusSectionHeader(title: '同步哪些内容'),
        CampusGlassScope(
          mode: CampusGlassMode.off,
          capped: false,
          child: CampusReloadGuard(
            loading: _task != null,
            child: CampusSettingGroup(
              rows: [
                _toggle(CampusIcons.bookmark, '追番状态', _status, (value) => _status = value),
                _toggle(CampusIcons.favorite, '我的评价', _review, (value) => _review = value, subtitle: '评分、吐槽和标签'),
                if (incognito)
                  const CampusSettingRow(title: '无痕模式下暂停分集同步', icon: CampusIcons.hatGlasses)
                else
                  _toggle(CampusIcons.episodes, '已看分集', _watched, (value) => _watched = value, subtitle: '逐部核对后同步'),
                if (_collections)
                  Builder(
                    builder: (anchor) => CampusSettingRow(
                      icon: CampusIcons.arrange,
                      title: '不一致时',
                      status: _strategies.firstWhere((item) => item.value == _strategy).label,
                      trailing: const CampusIcon(CampusIcons.expand),
                      onTap: () => _chooseStrategy(anchor),
                    ),
                  ),
                if (_tracker case final AnimeAutoTrackingPort tracker when !incognito)
                  CampusSwitchTile(
                    contentPadding: const EdgeInsets.symmetric(horizontal: CampusGap.large),
                    leading: _icon(_Task.autoPush, CampusIcons.sync),
                    title: const BalancedText('看完自动同步'),
                    value: tracker.autoPushEnabled,
                    onChanged: (value) =>
                        _run(_Task.autoPush, () => tracker.setAutoPush(value, username: _account!.username)),
                  ),
              ],
            ),
          ),
        ),
        const SizedBox(height: CampusGap.large),
        FilledButton.icon(
          key: _previewButton,
          onPressed: _task == null && (_collections || _showEpisodes) ? _preview : null,
          style: _selected.isEmpty ? _prominent : null,
          icon: _icon(_Task.preview, CampusIcons.eye),
          label: Text(_task == _Task.preview ? '正在预览' : '预览变更'),
        ),
        if (!_collections && !_showEpisodes)
          const Center(child: Text('至少选一项同步内容'))
        else if (_plan case final plan?) ...[
          const SizedBox(height: CampusGap.medium),
          if (_groups.isEmpty)
            Center(child: BalancedText(_collections ? '没有可同步的追番' : '远端没有可核对的番剧'))
          else if (_collections)
            Row(
              children: [
                Expanded(
                  child: DotSeparatedText(
                    '共 ${plan.changes.length} 部 · 已选 ${_selected.length} 部',
                    style: Theme.of(context).textTheme.bodyMedium,
                  ),
                ),
                if (_selected.isNotEmpty || _groups.containsKey(_Group.upload) || _groups.containsKey(_Group.download))
                  Builder(
                    builder: (anchor) => IconButton(
                      tooltip: '批量选择收藏',
                      onPressed: _task == null ? () => _selectMany(anchor, plan) : null,
                      icon: const CampusIcon(CampusIcons.manage),
                    ),
                  ),
              ],
            ),
        ],
      ],
    );
  }

  Widget _applyBar(AnimeTrackingPreview plan) {
    final applying = _task == _Task.apply;
    final total = _selected.length;
    return CampusToastAnchor(
      child: Padding(
        padding: campusScrollPadding(
          context,
          const EdgeInsets.symmetric(horizontal: CampusGap.large, vertical: CampusGap.small),
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            FilledButton.icon(
              onPressed: _task == null ? () => _merge(plan) : null,
              style: _prominent,
              icon: _icon(_Task.apply, CampusIcons.mergeSchedule, progress: _done / total),
              label: Text(
                applying ? '已处理 $_done / $total' : '合并收藏（$total）',
                style: const TextStyle(fontFeatures: [FontFeature.tabularFigures()]),
              ),
            ),
            if (applying)
              TextButton.icon(
                icon: const CampusIcon(CampusIcons.stop),
                label: Text(_stop ? '正在收尾' : '停止'),
                onPressed: _stop ? null : () => setState(() => _stop = true),
              ),
          ],
        ),
      ),
    );
  }

  Widget _episodeSummary(String label, List<int> ids) {
    if (ids.length <= 8) return Text('$label ${ids.map((id) => '#$id').join('、')}');
    return OutlinedButton.icon(
      icon: const CampusIcon(CampusIcons.episodes),
      label: Text('$label ${ids.length} 集'),
      onPressed: _task == null
          ? () => widget.service.pushSheet<void>(
              context,
              (context) => CampusSheetPanel(
                child: ListView.builder(
                  padding: const EdgeInsets.all(CampusGap.large),
                  itemCount: ids.length + 1,
                  itemBuilder: (context, index) => index == 0
                      ? Text(label, style: Theme.of(context).textTheme.titleMedium)
                      : Padding(
                          padding: const EdgeInsets.symmetric(vertical: CampusGap.small),
                          child: Text('#${ids[index - 1]}'),
                        ),
                ),
              ),
            )
          : null,
    );
  }

  String _statusLabel(AnimeSyncCollection? row) =>
      row == null ? '未追番' : AnimeFollowStatus.fromBangumiId(row.status.bangumiId).label;

  String _scoreLabel(AnimeSyncCollection? row) => row == null || row.rate == 0 ? '未评分' : '${row.rate} 分';

  String _overwriteWarning(AnimeTrackingChange item) {
    final before = item.remote!;
    final after = item.merged;
    final cleared = [
      if (before.rate != 0 && after.rate == 0) '评分',
      if (before.comment.isNotEmpty && after.comment.isEmpty) '吐槽',
      if (before.tags.isNotEmpty && after.tags.isEmpty) '标签',
    ];
    return cleared.isEmpty ? '会覆盖远端评价' : '会清空远端${cleared.join('、')}';
  }

  // 推送时 merged 是意向，未选层由网关保留，不能把本机未选字段也列为变更。
  Iterable<Widget> _changes(AnimeTrackingChange item) sync* {
    final before = item.direction == AnimeTrackingDirection.push ? item.remote : item.local;
    final after = item.merged;
    Widget line(String field, String old, String next) => Text(
      '$field  ${old.isEmpty ? "无" : old} → ${next.isEmpty ? "无" : next}',
      style: Theme.of(context).textTheme.bodyMedium,
    );
    if (_status && before?.status != after.status) {
      yield line('追番状态', _statusLabel(before), _statusLabel(after));
    }
    if (!_review) return;
    if ((before?.rate ?? 0) != after.rate) {
      yield line('评分', _scoreLabel(before), _scoreLabel(after));
    }
    if ((before?.comment ?? '') != after.comment) {
      yield line('吐槽', before?.comment ?? '', after.comment);
    }
    final oldTags = before?.tags ?? const <String>[];
    if (!listEquals(oldTags, after.tags)) {
      yield line('标签', oldTags.join('、'), after.tags.join('、'));
    }
  }

  Widget _episodeActions(int id) {
    final diff = _episodeSubject == id ? _episodes : null;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      spacing: CampusGap.small,
      children: [
        OutlinedButton.icon(
          onPressed: _task == null ? () => _readEpisodes(id) : null,
          icon: _readingSubject == id
              ? _icon(_Task.episodes, CampusIcons.episodes)
              : const CampusIcon(CampusIcons.episodes),
          label: const Text('分集进度'),
        ),
        if (diff != null) ...[
          if (diff.push.isNotEmpty) _episodeSummary('推送已看', diff.push),
          if (diff.pull.isNotEmpty) _episodeSummary('拉取已看', diff.pull),
          if (diff.push.isEmpty && diff.pull.isEmpty)
            const Text('已看分集一致')
          else
            FilledButton.icon(
              onPressed: _task == null ? () => _syncEpisodes(diff) : null,
              icon: _icon(_Task.syncEpisodes, CampusIcons.sync),
              label: const Text('同步分集'),
            ),
        ],
      ],
    );
  }

  Widget _change(AnimeTrackingChange item) {
    final id = item.merged.subjectId;
    final changed = _collections && item.direction != AnimeTrackingDirection.unchanged;
    final selected = _selected.contains(id);
    final overwrite = _plan!.reviewOverwrites.contains(id);
    final palette = CampusPalette.of(context);
    return CampusSurface(
      key: ValueKey(id),
      selected: selected,
      child: Column(
        spacing: CampusGap.small,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            spacing: CampusGap.small,
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    BalancedText(item.title, style: Theme.of(context).textTheme.titleMedium),
                    if (item.title != 'Bangumi #$id') Text('#$id', style: Theme.of(context).textTheme.bodyMedium),
                  ],
                ),
              ),
              if (changed)
                Checkbox(
                  key: ValueKey('tracker-select-$id'),
                  semanticLabel: '合并${item.title}',
                  value: selected,
                  onChanged: _task != null
                      ? null
                      : (value) => setState(() {
                          if (value == true) {
                            _selected.add(id);
                          } else {
                            _selected.remove(id);
                          }
                        }),
                ),
            ],
          ),
          if (changed) ...[
            if (overwrite)
              Row(
                spacing: CampusGap.small,
                children: [
                  CampusIcon(CampusIcons.warning, color: palette.attentionText, size: 20),
                  Expanded(child: BalancedText(_overwriteWarning(item), style: _warningStyle)),
                ],
              ),
            ..._changes(item),
          ],
          if (_showEpisodes && item.remote != null) _episodeActions(id),
        ],
      ),
    );
  }

  Widget _content(AnimeTrackingPort tracker) {
    if (_failed) {
      return CampusLoadError(
        message: '读取授权失败',
        onRetry: () {
          setState(() => _loading = true);
          unawaited(_load());
        },
      );
    }
    final account = _account;
    final header = [
      if (account != null) _identity(account),
      if (account == null || account.needsReauth)
        AnimeBangumiAuth(
          enabled: _task == null,
          onConnect: (token) => _authorize(() => tracker.connectPat(token)),
          onConnectShared: (token, username) =>
              _authorize(() => tracker.connectPat(token, linkedFromShared: true, expectedUsername: username)),
          onBegin: (id) async {
            if (_task != null) throw StateError('正在更新授权');
            return tracker.beginOAuth(id);
          },
          onComplete: (uri) => _authorize(() => tracker.completeOAuth(uri)),
          onBusy: _authBusy,
        )
      else if (account.pending case final pending?)
        _pending(pending)
      else
        _strategyCard(),
    ];
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Expanded(
          child: CampusScrollFade(
            child: CustomScrollView(
              keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
              slivers: [
                SliverPadding(
                  padding: campusScrollPadding(context, const EdgeInsets.all(CampusGap.large)),
                  sliver: SliverMainAxisGroup(
                    slivers: [
                      SliverToBoxAdapter(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          spacing: account?.needsReauth == true || account?.pending != null ? CampusGap.medium : 0,
                          children: header,
                        ),
                      ),
                      for (final group in _Group.values)
                        if (_groups[group] case final rows?) ...[
                          SliverToBoxAdapter(
                            child: CampusSectionHeader(title: group.label, count: rows.length),
                          ),
                          SliverList.separated(
                            itemCount: rows.length,
                            itemBuilder: (_, index) => _change(rows[index]),
                            separatorBuilder: (_, _) => const SizedBox(height: CampusGap.medium),
                          ),
                        ],
                    ],
                  ),
                ),
              ],
            ),
          ),
        ),
        if (_plan case final plan? when _selected.isNotEmpty) _applyBar(plan),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    final tracker = _tracker;
    if (tracker == null) return const Center(child: Text('当前工作区未接入 Bangumi 追踪'));
    return AnimeSkeleton.rows(
      count: 4,
      loading: _loading,
      child: _loading ? const SizedBox.shrink() : _content(tracker),
    );
  }
}
