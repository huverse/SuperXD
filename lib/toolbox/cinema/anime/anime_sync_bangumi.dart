import 'dart:async';

import 'package:flutter/material.dart';

import 'package:superxd/domain/anime_models.dart';
import 'package:superxd/domain/anime_sync_models.dart';
import 'package:superxd/domain/campus_log.dart';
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
import 'package:superxd/theme/dot_separated_text.dart';
import 'package:superxd/theme/scroll_edge_fade.dart';
import 'package:superxd/toolbox/cinema/anime/anime_link_inbox.dart';
import 'package:superxd/toolbox/cinema/anime/anime_service.dart';
import 'package:superxd/toolbox/cinema/anime/anime_sync_bangumi_auth.dart';
import 'package:superxd/toolbox/cinema/anime/anime_sync_bangumi_port.dart';

class AnimeBangumiPanel extends StatefulWidget {
  const AnimeBangumiPanel({super.key, required this.service, required this.onBusy, required this.onRead});

  final AnimeService service;
  final ValueChanged<bool> onBusy;
  final ValueChanged<bool> onRead;

  @override
  State<AnimeBangumiPanel> createState() => _AnimeBangumiPanelState();
}

enum _Task { disconnect, retry, discard, preview, apply, episodes, syncEpisodes, autoPush }

class _AnimeBangumiPanelState extends State<AnimeBangumiPanel> {
  AnimeTrackingPort? get _tracker => widget.service.ports.tracking;

  AnimeTrackingAccount? _account;
  AnimeTrackingStrategy _strategy = AnimeTrackingStrategy.newestFirst;
  AnimeCollectionLayer _layer = AnimeCollectionLayer.status;
  AnimeTrackingPreview? _plan;
  AnimeTrackingEpisodes? _episodes;
  int? _episodeSubject;
  _Task? _task;
  bool _loading = true;
  bool _failed = false;
  bool _stop = false;
  bool _authorizing = false;
  int _accountRevision = 0;
  int _done = 0;
  final _selected = <int>{};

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
    setState(() => _loading = true);
    _authBusy(false);
    unawaited(_load());
  }

  void _reset() {
    _plan = null;
    _episodes = null;
    _episodeSubject = null;
    _selected.clear();
  }

  Future<void> _load() async {
    final revision = ++_accountRevision;
    try {
      final account = await _tracker?.trackingAccount();
      if (mounted && revision == _accountRevision) {
        setState(() {
          _account = account;
          _layer = AnimeCollectionLayer.status;
          _loading = _failed = false;
          _reset();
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
    final busy = task == _Task.preview || task == _Task.episodes ? widget.onRead : widget.onBusy;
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
      notice = switch (task) {
        _Task.preview || _Task.episodes => '读取失败，请检查联网权限和授权',
        _Task.disconnect => '解绑未确认，请核对授权',
        _Task.autoPush => '设置未保存，请核对账号',
        _Task.discard => '待办未清除，请重新核对',
        _ => '同步未确认，请核对待办并重新预览',
      };
    } finally {
      if (writes && !await service.load()) notice = '本机列表刷新失败，请重新打开动漫模式';
      if (mounted && task != _Task.episodes && task != _Task.preview) await _load();
      if (mounted) {
        setState(() => _task = null);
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
      items: const [
        CampusMenuItem(value: true, label: '解除绑定', icon: CampusIcons.unbind, destructive: true),
      ],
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
    if (!mounted) return;
    if (pending.overwritesReview) {
      final confirmed = await showCampusConfirm(
        context,
        title: '重试并覆盖远端评价？',
        message: '核对后如需重试，原有评分、吐槽或标签可能被改写或清空。',
        action: '确认覆盖',
        destructive: true,
      );
      if (!confirmed || !mounted) return;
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
    if (confirmed && mounted) await _run(_Task.discard, pending.discard, success: '已放弃待办');
  }

  Future<void> _preview() => _run(_Task.preview, () async {
    setState(_reset);
    final revision = _accountRevision;
    final plan = await _tracker!.previewTracking(_strategy, layer: _layer);
    if (!mounted || revision != _accountRevision) return;
    setState(() {
      _plan = plan;
      for (final row in plan.changes) {
        if (row.direction != AnimeTrackingDirection.unchanged) _selected.add(row.merged.subjectId);
      }
    });
  });

  Future<void> _selectMany(BuildContext anchor, AnimeTrackingPreview preview) async {
    final select = await showCampusMenu<bool>(
      anchor,
      items: const [
        CampusMenuItem(value: true, label: '选择全部差异', icon: CampusIcons.selectMultiple),
        CampusMenuItem(value: false, label: '取消全部选择', icon: CampusIcons.close),
      ],
    );
    if (select == null || !mounted || _task != null || _plan != preview) return;
    setState(() {
      _selected.clear();
      if (select) {
        for (final row in preview.changes) {
          if (row.direction != AnimeTrackingDirection.unchanged) _selected.add(row.merged.subjectId);
        }
      }
    });
  }

  Future<void> _merge(AnimeTrackingPreview preview) async {
    final selected = Set<int>.unmodifiable(_selected);
    final upload = preview.changes.where(
      (row) => selected.contains(row.merged.subjectId) && row.direction == AnimeTrackingDirection.push,
    ).length;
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
      message: '推送 $upload 部，拉取 $download 部。$scope',
      action: '确认合并',
    );
    if (!confirmed || !mounted || _plan != preview) return;
    if (overwrites.isNotEmpty) {
      final accepted = await showCampusConfirm(
        context,
        title: '覆盖远端已有评价？',
        message: '${overwrites.length} 部收藏的评分、吐槽或标签会被改写或清空。',
        action: '确认覆盖',
        destructive: true,
      );
      if (!accepted || !mounted || _plan != preview) return;
    }
    await _run(_Task.apply, () => preview.apply(
      selected,
      (done) {
        if (mounted) setState(() => _done = done);
      },
      () => _stop || !mounted,
      confirmedReviewOverwrites: overwrites,
    ), success: '收藏已合并');
  }

  Future<void> _readEpisodes(int id) => _run(_Task.episodes, () async {
    setState(() {
      _episodes = null;
      _episodeSubject = id;
    });
    final episodes = await _plan!.episodes(id);
    if (mounted) setState(() => _episodes = episodes);
  });

  Future<void> _syncEpisodes(AnimeTrackingEpisodes episodes) async {
    final confirmed = await showCampusConfirm(
      context,
      title: '同步分集进度？',
      // 长文案：说明两端写入范围与历史变更。
      message: '将 ${episodes.push.length} 集标为 Bangumi 已看，${episodes.pull.length} 集标为本机已看。保留其他集的进度。',
      action: '确认同步',
    );
    if (confirmed && mounted) await _run(_Task.syncEpisodes, episodes.apply, success: '分集进度已同步');
  }

  Widget _icon(_Task task, IconData icon, {double? progress}) => _task == task
      ? CampusProgressRing(size: 24, progress: progress, child: CampusIcon(icon, size: 16))
      : CampusIcon(icon, size: 20);

  Widget _identity(AnimeTrackingAccount account) => CampusSurface(
    child: Row(
      spacing: CampusGap.medium,
      children: [
        CampusIcon(CampusIcons.mainAccount, color: CampusPalette.of(context).primary),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            spacing: CampusGap.tight,
            children: [
              Text(account.nickname, style: Theme.of(context).textTheme.titleMedium, maxLines: 2, overflow: TextOverflow.ellipsis),
              DotSeparatedText('@${account.username} · ${account.pkce ? "PKCE" : "PAT"}'),
              if (account.linkedFromShared) const Text('漫画同账号联合追踪'),
              if (account.needsReauth) const Text('授权已失效，请重新绑定'),
            ],
          ),
        ),
        Builder(builder: (anchor) => IconButton(
          tooltip: '授权管理',
          icon: _icon(_Task.disconnect, CampusIcons.manage),
          onPressed: _task == null && !_authorizing ? () => _disconnect(anchor) : null,
        )),
      ],
    ),
  );

  Widget _pending(AnimeTrackingPending pending) => CampusSurface(
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      spacing: CampusGap.small,
      children: [
        Text('待核对写入 #${pending.subjectId}', style: Theme.of(context).textTheme.titleMedium),
        if (pending.collection case final value?)
          _review('待推送', value)
        else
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
                icon: _icon(_Task.retry, CampusIcons.sync),
                label: const Text('核对并重试'),
              ),
            OutlinedButton.icon(
              onPressed: _task == null ? () => _discard(pending) : null,
              icon: _icon(_Task.discard, CampusIcons.delete),
              label: const Text('放弃待办'),
            ),
          ],
        ),
      ],
    ),
  );

  Widget _strategyCard() => CampusSurface(
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      spacing: CampusGap.medium,
      children: [
        Text('收藏与分集', style: Theme.of(context).textTheme.titleMedium),
        CampusGlassScope(
          mode: CampusGlassMode.off,
          capped: false,
          child: Wrap(
            spacing: CampusGap.small,
            runSpacing: CampusGap.small,
            children: [
              for (final (layer, icon, label) in const [
                (AnimeCollectionLayer.status, CampusIcons.bookmark, '仅状态'),
                (AnimeCollectionLayer.review, CampusIcons.favorite, '仅评价'),
                (AnimeCollectionLayer.all, CampusIcons.sync, '状态和评价'),
              ])
                CampusGlassChip(
                  selected: _layer == layer,
                  leading: CampusIcon(icon, size: 18),
                  label: label,
                  onSelected: _task != null ? null : (selected) {
                    if (!selected) return;
                    setState(() {
                      _layer = layer;
                      _reset();
                    });
                  },
                ),
            ],
          ),
        ),
        if (_tracker case final AnimeAutoTrackingPort tracker)
          CampusGlassScope(
            mode: CampusGlassMode.off,
            capped: false,
            child: IgnorePointer(
              ignoring: _task != null,
              child: CampusSwitchTile(
                contentPadding: EdgeInsets.zero,
                leading: _icon(_Task.autoPush, CampusIcons.sync),
                title: const Text('完播后自动标为 Bangumi 已看'),
                value: tracker.autoPushEnabled,
                onChanged: (value) => _run(_Task.autoPush, () => tracker.setAutoPush(value, username: _account!.username)),
              ),
            ),
          ),
        CampusGlassScope(
          mode: CampusGlassMode.off,
          capped: false,
          child: Wrap(
            spacing: CampusGap.small,
            runSpacing: CampusGap.small,
            children: [
              for (final (strategy, icon, label) in const [
                (AnimeTrackingStrategy.newestFirst, CampusIcons.history, '较新优先'),
                (AnimeTrackingStrategy.localFirst, CampusIcons.phone, '本机优先'),
                (AnimeTrackingStrategy.remoteFirst, CampusIcons.web, '远端优先'),
              ])
                CampusGlassChip(
                  selected: _strategy == strategy,
                  leading: CampusIcon(icon, size: 18),
                  label: label,
                  onSelected: _task != null ? null : (selected) {
                    if (!selected) return;
                    setState(() {
                      _strategy = strategy;
                      _reset();
                    });
                  },
                ),
            ],
          ),
        ),
        OutlinedButton.icon(
          onPressed: _task == null ? _preview : null,
          icon: _icon(_Task.preview, CampusIcons.eye),
          label: const Text('预览合并'),
        ),
        if (_plan case final plan?) ...[
          Row(
            children: [
              Expanded(child: Text('共 ${plan.changes.length} 部，选中 ${_selected.length} 部')),
              if (plan.changes.isNotEmpty)
                Builder(builder: (anchor) => IconButton(
                  tooltip: '批量选择收藏',
                  onPressed: _task == null ? () => _selectMany(anchor, plan) : null,
                  icon: const CampusIcon(CampusIcons.manage),
                )),
            ],
          ),
          if (_selected.isNotEmpty)
            FilledButton.icon(
              onPressed: _task == null ? () => _merge(plan) : null,
              icon: _icon(_Task.apply, CampusIcons.mergeSchedule, progress: _done / _selected.length),
              label: Text(_task == _Task.apply ? '已处理 $_done / ${_selected.length}' : '合并收藏'),
            ),
          if (_task == _Task.apply)
            TextButton.icon(
              icon: const CampusIcon(CampusIcons.stop),
              label: Text(_stop ? '正在收尾' : '处理完当前条目后停止'),
              onPressed: _stop ? null : () => setState(() => _stop = true),
            ),
          if (widget.service.settings.incognito) const Text('无痕模式下暂停分集同步'),
        ],
      ],
    ),
  );

  Widget _episodeSummary(String label, List<int> ids) {
    if (ids.length <= 8) return Text('$label ${ids.map((id) => '#$id').join('、')}');
    return OutlinedButton.icon(
      icon: const CampusIcon(CampusIcons.episodes),
      label: Text('$label ${ids.length} 集'),
      onPressed: _task == null ? () => showCampusSheet<void>(
        context: context,
        builder: (context) => CampusSheetPanel(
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
      ) : null,
    );
  }

  Widget _review(String origin, AnimeSyncCollection item) {
    final label = AnimeFollowStatus.fromBangumiId(item.status.bangumiId).label;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      spacing: CampusGap.tight,
      children: [
        DotSeparatedText('$origin · $label · ${item.rate == 0 ? "未评分" : "${item.rate} 分"}'),
        if (item.comment.isNotEmpty) Text(item.comment),
        if (item.tags.isNotEmpty) Text(item.tags.join('、')),
      ],
    );
  }

  Widget _episodeActions(int id) {
    final active = _episodeSubject == id;
    final diff = active ? _episodes : null;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      spacing: CampusGap.small,
      children: [
        OutlinedButton.icon(
          onPressed: _task == null ? () => _readEpisodes(id) : null,
          icon: active ? _icon(_Task.episodes, CampusIcons.episodes) : const CampusIcon(CampusIcons.episodes),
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
    final changed = item.direction != AnimeTrackingDirection.unchanged;
    return CampusSurface(
      key: ValueKey(id),
      selected: _selected.contains(id),
      child: Column(
        spacing: CampusGap.small,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(item.title, style: Theme.of(context).textTheme.titleMedium),
          DotSeparatedText('#$id · ${switch (item.direction) {
            AnimeTrackingDirection.push => '推送至 Bangumi',
            AnimeTrackingDirection.pull => '拉取到本机',
            AnimeTrackingDirection.unchanged => '收藏一致',
          }}'),
          if (changed) ...[
            if (item.local case final value?) _review('本机', value),
            if (item.remote case final value?) _review('远端', value),
            if (_plan!.reviewOverwrites.contains(id)) const Text('会覆盖远端已有评价'),
            OutlinedButton.icon(
              key: ValueKey('tracker-select-$id'),
              icon: CampusIcon(_selected.contains(id) ? CampusIcons.check : CampusIcons.add),
              onPressed: _task != null ? null : () => setState(() {
                if (!_selected.remove(id)) _selected.add(id);
              }),
              label: Text(_selected.contains(id) ? '取消选择' : '选择合并'),
            ),
          ],
          if (!widget.service.settings.incognito && item.remote != null) _episodeActions(id),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final tracker = _tracker;
    if (tracker == null) return const Center(child: Text('当前工作区未接入 Bangumi 追踪'));
    if (_loading) return const Center(child: CampusLoading(label: '正在读取动漫授权'));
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
          onConnectShared: (token, username) => _authorize(
            () => tracker.connectPat(token, linkedFromShared: true, expectedUsername: username),
          ),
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
    final rows = _plan?.changes ?? const <AnimeTrackingChange>[];
    return CampusScrollFade(
      child: ListView.separated(
        padding: campusScrollPadding(context, const EdgeInsets.all(CampusGap.large)),
        itemCount: header.length + rows.length,
        itemBuilder: (_, index) => index < header.length ? header[index] : _change(rows[index - header.length]),
        separatorBuilder: (_, _) => const SizedBox(height: CampusGap.medium),
      ),
    );
  }
}
