import 'dart:async';

import 'package:flutter/material.dart';
import 'package:url_launcher/url_launcher.dart';

import 'package:superxd/domain/campus_clock.dart';
import 'package:superxd/domain/campus_log.dart';
import 'package:superxd/domain/manga_library_models.dart';
import 'package:superxd/domain/manga_ports.dart';
import 'package:superxd/domain/manga_tracker_models.dart';
import 'package:superxd/theme/campus_glass_button.dart';
import 'package:superxd/theme/campus_glass_menu.dart';
import 'package:superxd/theme/campus_icons.dart';
import 'package:superxd/theme/campus_loading.dart';
import 'package:superxd/theme/campus_palette.dart';
import 'package:superxd/theme/campus_search_field.dart';
import 'package:superxd/theme/campus_setting_row.dart';
import 'package:superxd/theme/campus_surface.dart';
import 'package:superxd/theme/campus_theme.dart';
import 'package:superxd/theme/campus_tokens.dart';
import 'package:superxd/theme/campus_transitions.dart';
import 'package:superxd/theme/campus_typesetting.dart';
import 'package:superxd/theme/dot_separated_text.dart';
import 'package:superxd/theme/native_glass.dart';
import 'package:superxd/theme/scroll_edge_fade.dart';
import 'package:superxd/toolbox/endpoint_route_sheet.dart';
import 'package:superxd/toolbox/manga/manga_brand_icons.dart';
import 'package:superxd/toolbox/manga/manga_chapter_download.dart' show mangaCanAct;
import 'package:superxd/toolbox/manga/manga_parts.dart';
import 'package:superxd/toolbox/manga/manga_service.dart';
import 'package:superxd/toolbox/manga/manga_setting_controls.dart';
import 'package:superxd/toolbox/manga/manga_ui.dart';
import 'package:superxd/toolbox/toolbox_runtime.dart';

class MangaTrackersPage extends StatelessWidget {
  const MangaTrackersPage({super.key, required this.service, required this.runtime});
  final MangaService service;
  final ToolboxRuntime runtime;
  MangaRecord? get book => null;

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: service,
    builder: (context, _) => _TrackerList(
      key: ValueKey((service, book?.id, service.restoreRevision)),
      service: service,
      runtime: runtime,
      book: book,
    ),
  );
}

class MangaBookTrackPage extends MangaTrackersPage {
  const MangaBookTrackPage({super.key, required super.service, required super.runtime, required this.book});
  @override
  final MangaRecord book;
}

typedef _Records = ({List<MangaTrackerAccountSummary> accounts, List<MangaTrackerEntryView> entries});

String _number(double n) => n.toString().replaceFirst(RegExp(r'\.0$'), '');
String _date(DateTime? d) => d == null ? '' : formatCampusDate(campusInstant(d));

Widget _providerHeading(BuildContext context, MangaTrackerProvider provider) => Row(
  mainAxisSize: MainAxisSize.min,
  children: [
    MangaTrackerBrandIcon(provider),
    const SizedBox(width: CampusGap.medium),
    Flexible(child: Text(provider.displayName, style: Theme.of(context).textTheme.titleMedium)),
  ],
);

class _TrackerList extends StatefulWidget {
  const _TrackerList({required super.key, required this.service, required this.runtime, required this.book});

  final MangaService service;
  final ToolboxRuntime runtime;
  final MangaRecord? book;

  @override
  State<_TrackerList> createState() => _TrackersState();
}

class _TrackersState extends State<_TrackerList> {
  Future<_Records>? _data;
  late final int _revision;

  // 弹层、浏览器回调和原生确认可能跨过恢复或锁屏。恢复和切换书目会销毁本 State。
  bool _owner() => mounted && widget.service.restoreRevision == _revision;

  bool Function() _guard() {
    final lock = widget.service.lockRevision;
    return () => mounted && mangaCanAct(context, widget.service, _revision, lockRevision: lock);
  }

  // 按钮背后的账号和绑定可能已被另一入口替换。只读当前账号和单书记录，复核后再提交。
  Future<bool> _sameTarget(
    MangaTrackerProvider provider,
    MangaTrackerAccountSummary? account,
    MangaTrackerEntryView? entry,
  ) async {
    final workspace = widget.service.workspace;
    if (widget.book case final book?) {
      final latest = (await workspace.trackerEntries(book.id)).where((r) => r.provider == provider).firstOrNull;
      if (latest?.mediaId != entry?.mediaId || latest?.libraryId != entry?.libraryId ||
          latest?.syncState != entry?.syncState || latest?.legacyManualVerify != entry?.legacyManualVerify) {
        return false;
      }
    }
    if (!provider.supportsAuth) return true;
    final latest = (await workspace.trackerAccounts()).where((r) => r.provider == provider).firstOrNull;
    return latest?.accountId == account?.accountId && latest?.connectedAt == account?.connectedAt &&
        latest?.needsReauth == account?.needsReauth;
  }

  static const _changed = '追踪记录已变化，请核对后重试';

  MangaTrackerProvider? _busy;
  late final StreamSubscription<MangaOAuthEvent> _oauth;

  @override
  void initState() {
    super.initState();
    _revision = widget.service.restoreRevision;
    _oauth = widget.service.oauthEvents.listen((event) {
      if (mounted && event.connected == true) setState(() { _data = null; });
    });
  }

  @override
  void dispose() {
    unawaited(_oauth.cancel());
    super.dispose();
  }

  Future<_Records> _read() => readMangaData(() async {
    final workspace = widget.service.workspace;
    final book = widget.book;
    return (
      accounts: await workspace.trackerAccounts(),
      entries: book == null ? <MangaTrackerEntryView>[] : await workspace.trackerEntries(book.id),
    );
  });

  Future<void> _run(MangaTrackerProvider provider, Future<String?> Function() action) async {
    final current = _guard();
    if (_busy != null || !current()) return;
    setState(() => _busy = provider);
    try {
      final message = await action();
      if (message != null && mounted) {
        _data = null;
        if (widget.book != null) widget.service.refresh();
        if (current()) showCampusToast(context, message);
      }
    } catch (error, stack) {
      _data = null;
      if (mounted && current()) {
        showMangaError(context, error, stack, message: mangaTrackerError(error, '追踪操作失败，请核对账号和连接'));
      } else {
        campusLog('[Manga] action=tracker errorType=${error.runtimeType}\n$stack');
      }
    } finally {
      if (mounted) setState(() => _busy = null);
    }
  }

  // [人工决策-2026-12-24 17:20:00] 直达授权页，编辑提交即推送，解绑和断开账号仍需确认。
  Future<String?> _authorize(MangaTrackerProvider provider) async {
    final connected = await pushMangaPrivate<bool>(
      context,
      widget.runtime.displayOrientation,
      _Authorization(
        service: widget.service, provider: provider, owner: _owner,
        onConnected: () {
          if (_owner()) _data = null;
        },
      ),
    );
    return connected == true ? '追踪账号已连接' : null;
  }

  Future<void> _remove(BuildContext anchor, MangaTrackerProvider provider, MangaTrackerAccountSummary? account,
      [MangaTrackerEntryView? entry]) async {
    final current = _guard();
    final unlink = widget.book != null;
    final label = unlink ? '解除绑定' : '断开账号';
    final remove = await showCampusMenu<bool>(
      anchor,
      items: [CampusMenuItem(value: true, label: label, icon: CampusIcons.unbind, destructive: true)],
    );
    if (!mounted || !current() || remove != true) return;
    await _run(provider, () async {
      final confirm = await showCampusConfirm(
        context,
        title: '${provider.displayName} $label？',
        message: unlink ? '删除本书的本机追踪记录，远端书单保持不变。' : '删除本机授权，保留追踪记录。如需撤销授权，请前往服务网站。',
        destructive: true,
        action: label,
      );
      if (!confirm || !current()) return null;
      if (!await _sameTarget(provider, account, entry)) return _changed;
      if (!current()) return null;
      final workspace = widget.service.workspace;
      if (unlink) {
        await workspace.unlinkTracker(widget.book!.id, provider);
        return '已解除本机绑定';
      }
      await workspace.disconnectTracker(provider);
      return '账号已断开';
    });
  }

  Future<String?> _bind(MangaTrackerProvider provider, MangaTrackerAccountSummary? account) async {
    final current = _guard();
    final service = widget.service;
    final lock = service.lockRevision;
    bool owner() => _owner() && service.lockRevision == lock && (!service.mangaPinEnabled || service.mangaUnlocked);
    final book = widget.book!;
    final item = await showCampusSheet<MangaTrackerSearchItem>(
      context: context,
      builder: (_) => _Search(service: service, provider: provider, title: book.title, owner: owner),
    );
    if (!current() || item == null) return null;
    if (!await _sameTarget(provider, account, null)) return _changed;
    if (!current()) return null;
    await widget.service.workspace.bindTracker(book.id, item);
    return '已绑定追踪记录';
  }

  Future<String?> _sync(MangaTrackerEntryView entry, MangaTrackerAccountSummary? account,
      {bool push = false, bool confirmLegacy = false}) async {
    final current = _guard();
    MangaTrackerUpdateDraft? draft;
    if (confirmLegacy) {
      final confirmed = await showCampusConfirm(
        context,
        title: '已在 ${entry.provider.displayName} 核对旧版推送？',
        message: '请核对日期、私密等设置。确认后采用远端记录，保留更高的待同步进度。',
        action: '确认已核对',
      );
      if (!current() || !confirmed) return null;
      draft = MangaTrackerUpdateDraft(confirmedLegacyMediaId: entry.mediaId);
    } else if (push) {
      draft = await showCampusSheet<MangaTrackerUpdateDraft>(
        context: context,
        builder: (_) => _Edit(entry: entry),
      );
      if (!current() || draft == null) return null;
    }
    if (!await _sameTarget(entry.provider, account, entry)) return _changed;
    if (!current()) return null;
    final result = await widget.service.workspace.syncTrackerEntry(entry.mangaId, entry.provider, draft: draft, push: push);
    if (result.message.isNotEmpty) return result.message;
    return switch (result.outcome) {
      MangaWriteOutcome.applied => push ? '已推送' : '已拉取',
      MangaWriteOutcome.unknown => '结果未知，请先拉取核对',
      MangaWriteOutcome.partial => '部分生效，请先拉取核对',
      MangaWriteOutcome.rejected => '同步未生效',
    };
  }

  Widget _accounts(_Records records) {
    final accounts = {for (final value in records.accounts) value.provider: value};
    final direct = [
      MangaTrackerProvider.bangumi,
      MangaTrackerProvider.mangaBaka,
      ...MangaTrackerProvider.values.where(
        (p) => p.supportsAuth && p != MangaTrackerProvider.bangumi && p != MangaTrackerProvider.mangaBaka,
      ),
    ];
    final groups = {
      '已连接': direct.where((p) => accounts[p]?.needsReauth == false),
      '直连追踪服务': direct.where((p) => accounts[p]?.needsReauth != false),
      '自托管增强同步': MangaTrackerProvider.values.where((p) => p.supportsEnhancedRemoteSync),
      '迁移记录保留': MangaTrackerProvider.values.where((p) => p.preservedOnly),
    };
    const notes = {
      '自托管增强同步': '复用自托管连接，在书目详情手动回写进度。',
      '迁移记录保留': '只保留备份中的追踪记录，不参与同步。',
    };
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        for (final group in groups.entries)
          if (group.value.isNotEmpty) ...[
            MangaDateHeader(group.key),
            if (notes[group.key] case final note?)
              Padding(
                padding: const EdgeInsets.only(bottom: CampusGap.small),
                child: BalancedText(note, style: Theme.of(context).textTheme.bodyMedium),
              ),
            CampusSettingGroup(rows: [
              for (final provider in group.value) _accountRow(provider, accounts[provider]),
            ]),
          ],
      ],
    );
  }

  Widget _working() => Semantics(label: '处理中', liveRegion: true, child: const CampusLoader(size: 24));

  Widget _accountRow(MangaTrackerProvider provider, MangaTrackerAccountSummary? account) {
    final reauth = account?.needsReauth == true;
    final connect = provider.supportsAuth && (account == null || reauth);
    final palette = CampusPalette.of(context);
    final text = Theme.of(context).textTheme;
    final secondary = text.bodyMedium?.copyWith(color: palette.onSurfaceVariant);
    final description = switch (account) {
      MangaTrackerAccountSummary(needsReauth: true) => account.displayName,
      MangaTrackerAccountSummary(authMode: MangaTrackerAuthMode.oauth2) => '${account.displayName}（OAuth）',
      MangaTrackerAccountSummary() => '${account.displayName}（个人令牌）',
      null => provider.authorizationLimit,
    };
    final working = _busy == provider;
    final action = connect && !working;
    final row = Container(
      constraints: const BoxConstraints(minHeight: 60),
      padding: EdgeInsets.fromLTRB(CampusGap.large, CampusGap.small,
          account == null ? CampusGap.large : CampusGap.tight, CampusGap.small),
      child: Row(
        children: [
          MangaTrackerBrandIcon(provider, size: 24),
          const SizedBox(width: CampusGap.medium),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Wrap(
                  spacing: CampusGap.small,
                  runSpacing: CampusGap.tight,
                  alignment: WrapAlignment.spaceBetween,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    Text(provider.displayName, style: text.bodyLarge),
                    if (action && reauth)
                      EndpointStatusPill('待重新授权', tone: palette.attentionText, icon: CampusIcons.key)
                    else if (action)
                      Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Text('连接', style: text.bodyMedium?.copyWith(color: palette.primary)),
                          CampusIcon(CampusIcons.next, size: 20, color: palette.primary),
                        ],
                      ),
                  ],
                ),
                if (description.isNotEmpty) BalancedText(description, style: secondary),
              ],
            ),
          ),
          if (working) _working(),
        ],
      ),
    );
    return Row(
      key: ValueKey(provider),
      children: [
        Expanded(
          child: connect
              ? Semantics(
                  button: true,
                  enabled: _busy == null,
                  child: InkWell(
                    onTap: _busy == null ? () => _run(provider, () => _authorize(provider)) : null,
                    child: row,
                  ),
                )
              : row,
        ),
        if (account != null && !working)
          Padding(
            padding: const EdgeInsets.only(right: CampusGap.large),
            child: Builder(
              builder: (anchor) => IconButton(
                constraints: mangaIconTarget,
                tooltip: '账号操作',
                onPressed: _busy == null ? () => _remove(anchor, provider, account) : null,
                icon: const CampusIcon(CampusIcons.manage),
              ),
            ),
          ),
      ],
    );
  }

  Widget _bookCard(MangaTrackerProvider provider, _Records records) {
    final entry = records.entries.where((r) => r.provider == provider).firstOrNull;
    final account = records.accounts.where((r) => r.provider == provider).firstOrNull;
    final connected = account?.needsReauth == false;
    final color = CampusPalette.of(context).onSurfaceVariant;
    Widget button(String label, IconData icon, Future<String?> Function() apply) => OutlinedButton.icon(
      onPressed: _busy != null ? null : () => _run(provider, apply),
      icon: CampusIcon(icon),
      label: Text(label),
    );
    return CampusSurface(
      key: ValueKey(provider),
      margin: const EdgeInsets.only(bottom: CampusGap.medium),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Expanded(child: _providerHeading(context, provider)),
              if (_busy == provider)
                _working()
              else if (entry != null)
                Builder(
                  builder: (anchor) => IconButton(
                    constraints: mangaIconTarget,
                    tooltip: '追踪操作',
                    onPressed: _busy == null ? () => _remove(anchor, provider, account, entry) : null,
                    icon: const CampusIcon(CampusIcons.manage),
                  ),
                ),
            ],
          ),
          if (!connected || entry != null) const SizedBox(height: CampusGap.small),
          if (provider.preservedOnly) BalancedText(provider.unavailableReason, style: TextStyle(color: color)),
          if (provider.supportsEnhancedRemoteSync) Text('复用自托管连接，在书目详情手动回写进度。', style: TextStyle(color: color)),
          if (provider.supportsAuth && !connected)
            button('连接服务', CampusIcons.login, () => _authorize(provider)),
          if (entry != null) ...[
            if (!connected) const SizedBox(height: CampusGap.small),
            Text(entry.title, style: Theme.of(context).textTheme.bodyLarge),
            const SizedBox(height: CampusGap.tight),
            DotSeparatedText(
              [
                '#${entry.mediaId}',
                '${provider.statusLabel(entry.status)}，第 ${_number(entry.lastChapterRead)} 章',
                if (entry.totalChapters > 0) '共 ${entry.totalChapters} 章',
                if (provider.maxScore > 0 || entry.score > 0) '${_number(entry.score)} 分',
                if (entry.private) '私密',
                if (entry.startedAt != null) '开始 ${_date(entry.startedAt)}',
                if (entry.finishedAt != null) '完成 ${_date(entry.finishedAt)}',
              ].join(' · '),
              style: Theme.of(context).textTheme.bodyMedium,
            ),
            const SizedBox(height: CampusGap.small),
            EndpointStatusPill(
              entry.preservedOnly ? '仅保留迁移记录' : entry.syncState.label,
              tone: entry.preservedOnly ? color : switch (entry.syncState) {
                MangaTrackerSyncState.failed => CampusPalette.of(context).danger,
                MangaTrackerSyncState.unknown => CampusPalette.of(context).attentionText,
                _ => color,
              },
              icon: entry.preservedOnly ? CampusIcons.history : switch (entry.syncState) {
                MangaTrackerSyncState.synced => CampusIcons.check,
                MangaTrackerSyncState.pending => CampusIcons.sync,
                _ => CampusIcons.warning,
              },
            ),
          ],
          if (provider.supportsAuth && connected) ...[
            const SizedBox(height: CampusGap.small),
            Wrap(
              spacing: CampusGap.small,
              runSpacing: CampusGap.tight,
              children: [
                if (entry == null)
                  button('搜索并绑定', CampusIcons.search, () => _bind(provider, account))
                else ...[
                  button('拉取进度', CampusIcons.download, () => _sync(entry, account)),
                  if (entry.legacyManualVerify)
                    button('已核对', CampusIcons.check, () => _sync(entry, account, confirmLegacy: true))
                  else if (entry.syncState != MangaTrackerSyncState.unknown)
                    button('编辑并推送', CampusIcons.send, () => _sync(entry, account, push: true)),
                ],
              ],
            ),
          ],
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) => MangaToolPage(
    title: widget.book == null ? '追踪服务' : '追踪进度',
    future: _data ??= _read(),
    retry: () => setState(() {
      _data = null;
    }),
    saving: _busy != null,
    content: (records) => SingleChildScrollView(
      key: const PageStorageKey('manga-tracker-list'),
      padding: campusScrollPadding(context, EdgeInsets.fromLTRB(
        CampusGap.large, widget.book == null ? 0 : CampusGap.large, CampusGap.large, CampusGap.large,
      )),
      child: widget.book == null
          ? _accounts(records)
          : Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Padding(
                  padding: const EdgeInsets.only(bottom: CampusGap.medium),
                  child: Semantics(
                    header: true,
                    child: BalancedText(widget.book!.title, style: Theme.of(context).textTheme.titleLarge),
                  ),
                ),
                if (records.accounts.every((a) => a.needsReauth) && records.entries.isEmpty)
                  mangaActivityEmpty(
                    context,
                    CampusIcons.bookmark,
                    '还没有连接追踪服务',
                    action: FilledButton.tonalIcon(
                      onPressed: () async {
                        await Navigator.push(
                          context,
                          CampusPageRoute<void>(
                            builder: (_) => MangaTrackersPage(service: widget.service, runtime: widget.runtime),
                          ),
                        );
                        if (mounted) setState(() { _data = null; });
                      },
                      icon: const CampusIcon(CampusIcons.login, size: 18),
                      label: const Text('连接服务'),
                    ),
                  ),
                for (final provider in MangaTrackerProvider.values)
                  if (records.accounts.any((a) => a.provider == provider && !a.needsReauth) ||
                      records.entries.any((entry) => entry.provider == provider))
                    _bookCard(provider, records),
              ],
            ),
    ),
  );
}

class _Authorization extends StatefulWidget {
  const _Authorization({required this.service, required this.provider, required this.owner, required this.onConnected});
  final VoidCallback onConnected;
  final bool Function() owner;
  final MangaService service;
  final MangaTrackerProvider provider;

  @override
  State<_Authorization> createState() => _AuthorizationState();
}

enum _Step { start, complete, token }

class _AuthorizationState extends State<_Authorization> {
  String get _host => switch (widget.provider) {
    MangaTrackerProvider.bangumi => 'bgm.tv 和 api.bgm.tv',
    MangaTrackerProvider.mangaBaka => '$mangaBakaHost 和 $mangaBakaApiHost',
    MangaTrackerProvider.aniList => 'anilist.co 和 graphql.anilist.co',
    MangaTrackerProvider.myAnimeList => 'myanimelist.net 和 api.myanimelist.net',
    MangaTrackerProvider.shikimori => 'shikimori.one',
    MangaTrackerProvider.mangaUpdates => 'api.mangaupdates.com',
    _ => throw StateError('此服务不支持直接授权'),
  };

  // [人工决策-2026-12-31 22:14:51] D5 内置有效客户端时优先浏览器授权，其余先提供令牌。
  late final _builtIn = widget.provider.supportsOAuthPkce &&
      widget.service.workspace.hasBuiltInClientId(widget.provider);
  final _id = TextEditingController();
  final _redirect = TextEditingController();
  final _token = TextEditingController();
  Uri? _callback;
  _Step? _busy;
  bool _connected = false;
  late final StreamSubscription<MangaOAuthEvent> _oauth;

  @override
  void initState() {
    super.initState();
    _oauth = widget.service.oauthEvents.listen((event) {
      if (!mounted || !widget.owner() || event.provider != widget.provider || _callback == null) return;
      if (event.connected == true) {
        // 深链的提示和账号刷新由回调入口处理。
        unawaited(_finishConnection(fromCallback: true));
        return;
      }
      setState(() {
        _busy = event.busy ? _Step.complete : null;
        if (event.connected != null) _callback = null;
      });
    });
  }

  @override
  void dispose() {
    unawaited(_oauth.cancel());
    _id.dispose();
    _redirect.dispose();
    _token.dispose();
    super.dispose();
  }

  // 浏览器往返可能触发 PIN。解锁后允许发起新动作，单次提交的迟到结果不操作其他路由。
  bool _canSubmit(int lock) => mounted && widget.owner() &&
      mangaCanAct(context, widget.service, widget.service.restoreRevision, lockRevision: lock);

  Future<void> _finishConnection({bool fromCallback = false}) async {
    if (!mounted || _connected) return;
    setState(() => _connected = true);
    _redirect.clear();
    _token.clear();
    if (!widget.owner()) return;
    final service = widget.service;
    if (!_canSubmit(service.lockRevision) && !await waitMangaForeground(context, service)) return;
    if (mounted && _canSubmit(service.lockRevision)) Navigator.pop(context, fromCallback ? null : true);
  }

  Future<void> _submit(_Step step) async {
    final lock = widget.service.lockRevision;
    if (_busy != null || _connected || !_canSubmit(lock)) return;
    FocusScope.of(context).unfocus();
    final provider = widget.provider;
    final workspace = widget.service.workspace;
    final connected = widget.onConnected;
    final token = step == _Step.token ? _token.text.trim() : '';
    final callback = step == _Step.complete ? Uri.tryParse(_redirect.text.trim()) : null;
    if (step == _Step.token && token.isEmpty || step == _Step.complete && (callback == null || !callback.hasScheme)) {
      showCampusToast(context, step == _Step.token ? '请填写个人访问令牌' : '请粘贴完整回调地址');
      return;
    }
    if (step == _Step.start && !_builtIn && _id.text.trim().isEmpty) {
      showCampusToast(context, '请填写客户端 ID');
      return;
    }
    setState(() => _busy = step);
    try {
      switch (step) {
        case _Step.start:
          _redirect.clear();
          _token.clear();
          final id = _id.text.trim();
          final challenge = await workspace.beginTrackerOAuth(provider, clientId: id.isEmpty ? null : id);
          _callback = challenge.redirectUri;
          return;
        case _Step.complete:
          await workspace.completeTrackerOAuth(provider, callback!);
        case _Step.token:
          await workspace.connectTrackerToken(provider, token);
      }
      // 凭据已提交，即使通知栏遮住授权页，也立即作废上一页缓存，禁止重复提交。
      connected();
      await _finishConnection();
    } catch (error, stack) {
      if (step != _Step.token) _callback = null;
      final message = switch (step) {
        _Step.start => _builtIn ? '请检查网络和系统浏览器' : '请检查客户端 ID 和系统浏览器',
        _Step.complete => '授权未完成，请重新发起授权',
        _Step.token => '验证失败，请检查个人访问令牌',
      };
      if (mounted && _canSubmit(lock)) {
        showMangaError(context, error, stack, message: mangaTrackerError(error, message));
      } else {
        campusLog('[Manga] action=tracker_auth errorType=${error.runtimeType}\n$stack');
      }
    } finally {
      if (mounted) {
        _redirect.clear();
        _token.clear();
        if (!_connected) setState(() => _busy = null);
      }
    }
  }

  Widget _field(String label, TextEditingController controller, {bool sensitive = true}) => Padding(
    padding: EdgeInsets.only(top: campusFieldGap(context)),
    child: TextField(
      controller: controller,
      enabled: _busy == null,
      enableSuggestions: false,
      enableIMEPersonalizedLearning: false,
      autocorrect: false,
      obscureText: sensitive,
      decoration: InputDecoration(labelText: label),
    ),
  );

  _Step get _primary => _callback != null ? _Step.complete : _builtIn ? _Step.start : _Step.token;

  Widget _button(_Step step, String label, IconData icon) => Padding(
    padding: EdgeInsets.only(top: _builtIn && step == _Step.start ? 0 : CampusGap.medium),
    child: FilledButton(
      style: step == _primary ? campusProminent : null,
      onPressed: _busy == null ? () => _submit(step) : null,
      child: CampusBusyContent(
        busy: _busy == step && !_connected,
        label: _busy == step && _connected ? '已连接' : label,
        busyLabel: '验证中',
        icon: CampusIcon(icon),
      ),
    ),
  );

  Widget _oauthCard() => CampusSurface(
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (!_builtIn) ...[
          Text('OAuth 2.0', style: Theme.of(context).textTheme.titleMedium),
          _field('客户端 ID', _id, sensitive: false),
        ],
        _button(_Step.start, _callback == null ? '浏览器授权' : '重新授权', CampusIcons.open),
        if (_callback != null) ...[
          const SizedBox(height: CampusGap.medium),
          BalancedText('未自动返回时，请在 10 分钟内粘贴以 $_callback 开头的完整回调地址。'),
          _field('回调地址', _redirect),
          _button(_Step.complete, '完成授权', CampusIcons.check),
        ],
      ],
    ),
  );

  // 仅前两家提供个人令牌页面。其他服务打开各自的授权文档，不向浏览器附带输入内容。
  String get _tokenPage => switch (widget.provider) {
    MangaTrackerProvider.bangumi => 'https://next.bgm.tv/demo/access-token',
    MangaTrackerProvider.mangaBaka => 'https://$mangaBakaHost/my/settings/developer',
    MangaTrackerProvider.aniList => 'https://docs.anilist.co/guide/auth/',
    MangaTrackerProvider.myAnimeList => 'https://myanimelist.net/apiconfig/references/authorization',
    MangaTrackerProvider.shikimori => 'https://shikimori.io/oauth',
    MangaTrackerProvider.mangaUpdates => 'https://api.mangaupdates.com/',
    _ => throw StateError('此服务不支持个人令牌'),
  };

  Future<void> _getToken() async {
    final lock = widget.service.lockRevision;
    if (!_canSubmit(lock)) return;
    FocusScope.of(context).unfocus();
    try {
      if (await launchUrl(Uri.parse(_tokenPage), mode: LaunchMode.externalApplication)) return;
    } catch (error, stack) {
      campusLog('[Manga] action=tracker_token_page errorType=${error.runtimeType}\n$stack');
    }
    if (mounted && _canSubmit(lock)) showCampusToast(context, '无法打开浏览器');
  }

  Widget _tokenCard() => CampusSurface(
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Wrap(
          alignment: WrapAlignment.spaceBetween,
          crossAxisAlignment: WrapCrossAlignment.center,
          spacing: CampusGap.small,
          runSpacing: CampusGap.tight,
          children: [
            Text('个人令牌', style: Theme.of(context).textTheme.titleMedium),
            OutlinedButton.icon(
              onPressed: _busy == null ? _getToken : null,
              label: const Text('获取令牌'),
              icon: const CampusIcon(CampusIcons.open),
            ),
          ],
        ),
        if (widget.provider == MangaTrackerProvider.mangaUpdates)
          BalancedText('打开官方 API 文档，按登录说明获取会话令牌。', style: Theme.of(context).textTheme.bodyMedium)
        else if (widget.provider != MangaTrackerProvider.bangumi && widget.provider != MangaTrackerProvider.mangaBaka)
          BalancedText('打开官方 OAuth 指南，按授权流程获取访问令牌。', style: Theme.of(context).textTheme.bodyMedium),
        _field('个人访问令牌', _token),
        _button(_Step.token, '验证并连接', CampusIcons.key),
      ],
    ),
  );

  @override
  Widget build(BuildContext context) => PopScope(
    canPop: _busy == null || _connected,
    child: Scaffold(
      appBar: AppBar(
        title: const Text('追踪授权'),
        leading: IconButton(
          constraints: mangaIconTarget,
          tooltip: '返回',
          onPressed: _busy == null || _connected ? () => Navigator.pop(context) : null,
          icon: const CampusIcon(CampusIcons.back),
        ),
      ),
      body: CampusScrollFade(
        child: SafeArea(
          bottom: false,
          child: Center(
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 720),
              child: ListView(
                padding: campusScrollPadding(context, const EdgeInsets.all(CampusGap.large)),
                children: [
                  _providerHeading(context, widget.provider),
                  const SizedBox(height: CampusGap.small),
                  BalancedText('直连 $_host，令牌仅存本机安全存储。', style: Theme.of(context).textTheme.bodyMedium),
                  BalancedText('手动搜索与同步会发送搜索词、书目编号或追踪记录。', style: Theme.of(context).textTheme.bodyMedium),
                  const SizedBox(height: CampusGap.medium),
                  if (_builtIn) ...[
                    _oauthCard(),
                    const SizedBox(height: CampusGap.medium),
                  ],
                  _tokenCard(),
                  if (widget.provider.supportsOAuthPkce && !_builtIn) ...[
                    const SizedBox(height: CampusGap.medium),
                    _oauthCard(),
                  ],
                ],
              ),
            ),
          ),
        ),
      ),
    ),
  );
}

class _Search extends StatefulWidget {
  const _Search({required this.service, required this.provider, required this.title, required this.owner});
  final bool Function() owner;
  final MangaService service;
  final MangaTrackerProvider provider;
  final String title;
  @override
  State<_Search> createState() => _SearchState();
}

class _SearchState extends State<_Search> {
  late final _query = TextEditingController(text: widget.title);
  bool _busy = false;
  List<MangaTrackerSearchItem>? _items;

  @override
  void dispose() {
    _query.dispose();
    super.dispose();
  }

  Future<void> _search() async {
    if (_busy || !widget.owner() || ModalRoute.isCurrentOf(context) != true) return;
    FocusScope.of(context).unfocus();
    final query = _query.text.trim();
    if (query.isEmpty) {
      showCampusToast(context, '请填写搜索词');
      return;
    }
    setState(() {
      _busy = true;
      _items = null;
    });
    try {
      _items = await widget.service.workspace.searchTracker(widget.provider, query);
    } catch (error, stack) {
      if (mounted && widget.owner() && ModalRoute.isCurrentOf(context) == true) {
        showMangaError(context, error, stack, message: mangaTrackerError(error, '搜索失败，请检查授权与连接'));
      } else {
        campusLog('[Manga] action=tracker_search errorType=${error.runtimeType}\n$stack');
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) => MangaSheet(
    title: '搜索漫画',
    child: ListView(
      shrinkWrap: true,
      padding: const EdgeInsets.all(CampusGap.large),
      children: [
        _providerHeading(context, widget.provider),
        const SizedBox(height: CampusGap.medium),
        CampusSearchField(controller: _query, hint: '搜索书名', enabled: !_busy, onSubmitted: (_) => _search()),
        const SizedBox(height: CampusGap.small),
        FilledButton(
          onPressed: _busy ? null : _search,
          child: CampusBusyContent(busy: _busy, label: '搜索', busyLabel: '搜索中', icon: const CampusIcon(CampusIcons.search)),
        ),
        if (_items?.isEmpty == true)
          Padding(
            padding: const EdgeInsets.symmetric(vertical: CampusGap.section),
            child: Semantics(
              liveRegion: true,
              child: Column(
                spacing: CampusGap.small,
                children: [
                  CampusIcon(CampusIcons.search, size: 32, color: CampusPalette.of(context).onSurfaceVariant),
                  Text('未找到漫画', style: Theme.of(context).textTheme.titleMedium),
                  BalancedText(
                    '试试更短的书名或别名',
                    textAlign: TextAlign.center,
                    style: Theme.of(context).textTheme.bodyMedium,
                  ),
                ],
              ),
            ),
          ),
        for (final item in _items ?? const <MangaTrackerSearchItem>[])
          ListTile(
            contentPadding: EdgeInsets.zero,
            title: BalancedText(item.title),
            subtitle: DotSeparatedText(
              [
                '#${item.mediaId}',
                if (item.altTitle.isNotEmpty) item.altTitle,
                if (item.totalChapters > 0) '共 ${item.totalChapters} 章',
                if (item.statusText.isNotEmpty) item.statusText,
                if (item.scoreText.isNotEmpty) item.scoreText,
              ].join(' · '),
              style: Theme.of(context).textTheme.bodyMedium,
            ),
            trailing: IconButton(
              constraints: mangaIconTarget,
              tooltip: '绑定',
              onPressed: () => Navigator.pop(context, item),
              icon: const CampusIcon(CampusIcons.add),
            ),
          ),
      ],
    ),
  );
}

class _Edit extends StatefulWidget {
  const _Edit({required this.entry});
  final MangaTrackerEntryView entry;
  @override
  State<_Edit> createState() => _EditState();
}

class _EditState extends State<_Edit> {
  late final MangaTrackerProvider _provider = widget.entry.provider;
  late int _status = _provider.statuses.containsKey(widget.entry.status)
      ? widget.entry.status
      : _provider == MangaTrackerProvider.bangumi
      ? 3
      : 1;
  late bool _private = widget.entry.private;
  late final _chapter = TextEditingController(text: _number(widget.entry.lastChapterRead));
  late String _score = _number(widget.entry.score);
  late DateTime? _start = widget.entry.startedAt;
  late DateTime? _finish = widget.entry.finishedAt;
  bool _startEdited = false;
  bool _finishEdited = false;

  @override
  void dispose() {
    _chapter.dispose();
    super.dispose();
  }

  void _stepChapter(int delta) {
    final chapter = double.tryParse(_chapter.text.trim());
    if (chapter == null || !chapter.isFinite || chapter < 0 || chapter > 2147483647) {
      showCampusToast(context, '请填写有效章节号');
      return;
    }
    final value = _number((chapter + delta).clamp(0, 2147483647).toDouble());
    _chapter.value = TextEditingValue(text: value, selection: TextSelection.collapsed(offset: value.length));
  }

  void _changeDate(bool start, DateTime? day) {
    setState(() {
      if (start) {
        _start = day;
        _startEdited = true;
      } else {
        _finish = day;
        _finishEdited = true;
      }
    });
  }

  Future<void> _pickDate(String label, bool start, DateTime? value) async {
    FocusScope.of(context).unfocus();
    final today = campusNow();
    // 迁移记录的非正时间戳表示未填，首个可保存的日界要晚于 UTC 纪元。
    final epoch = campusInstant(DateTime.fromMillisecondsSinceEpoch(0, isUtc: true));
    final first = DateTime(epoch.year, epoch.month, epoch.day + 1);
    final last = DateTime(2100, 12, 31);
    final current = campusInstant(value);
    final day = DateTime(current.year, current.month, current.day);
    final initial = day.isBefore(first) || day.isAfter(last) ? today : day;
    final picked = campusNativeDatePicker
        ? await showNativeDatePicker(
            title: label, confirm: '确定', initial: initial, first: first, last: last, timeZone: campusTimeZone,
          )
        : await showDatePicker(
            context: context,
            helpText: label,
            initialDate: initial,
            currentDate: today,
            firstDate: first,
            lastDate: last,
            cancelText: '取消',
            confirmText: '确定',
            switchToInputEntryModeIcon: const Icon(CampusIcons.edit),
            switchToCalendarEntryModeIcon: const Icon(CampusIcons.todaySelected),
          );
    if (!mounted || picked == null) return;
    _changeDate(start, campusMoment(formatCampusDate(picked), 0));
  }

  Widget _dateRow(String label, {required bool start}) {
    final value = start ? _start : _finish;
    final edited = start ? _startEdited : _finishEdited;
    return CampusSettingRow(
      title: label,
      icon: CampusIcons.today,
      status: value == null ? (edited ? '将清空' : '未设置') : _date(value),
      onTap: () => _pickDate(label, start, value),
      trailing: value == null
          ? null
          : IconButton(
              constraints: mangaIconTarget,
              tooltip: '清空$label',
              onPressed: () => _changeDate(start, null),
              icon: const CampusIcon(CampusIcons.close),
            ),
    );
  }

  void _submit() {
    final chapter = double.tryParse(_chapter.text.trim());
    final score = double.tryParse(_score);
    if (chapter == null || !chapter.isFinite || chapter < 0 || chapter > 2147483647) {
      showCampusToast(context, '请填写有效章节号');
      return;
    }
    if (_provider != MangaTrackerProvider.mangaUpdates &&
        (score == null || !score.isFinite || score < 0 || score > _provider.maxScore || score % _provider.scoreStep != 0)) {
      showCampusToast(context, '请检查评分范围与精度');
      return;
    }
    if (_provider.supportsDates && _start != null && _finish != null && _date(_finish).compareTo(_date(_start)) < 0) {
      showCampusToast(context, '请检查日期的先后顺序');
      return;
    }
    Navigator.pop(
      context,
      MangaTrackerUpdateDraft(
        status: _status,
        lastChapterRead: chapter,
        score: _provider == MangaTrackerProvider.mangaUpdates ? null : score,
        private: _private,
        startedAt: _startEdited ? _start : null,
        finishedAt: _finishEdited ? _finish : null,
        clearStartedAt: _startEdited && _start == null,
        clearFinishedAt: _finishEdited && _finish == null,
      ),
    );
  }

  Widget _chapterInput() => Padding(
    padding: EdgeInsets.only(top: campusFieldGap(context)),
    child: Row(
      children: [
        IconButton(
          constraints: mangaIconTarget,
          tooltip: '减一章',
          onPressed: () => _stepChapter(-1),
          icon: const CampusIcon(CampusIcons.operatorSubtract),
        ),
        Expanded(
          child: TextFormField(
            controller: _chapter,
            decoration: const InputDecoration(labelText: '已读章节'),
            textAlign: TextAlign.center,
            keyboardType: const TextInputType.numberWithOptions(decimal: true),
          ),
        ),
        IconButton(
          constraints: mangaIconTarget,
          tooltip: '加一章',
          onPressed: () => _stepChapter(1),
          icon: const CampusIcon(CampusIcons.operatorAdd),
        ),
      ],
    ),
  );

  @override
  Widget build(BuildContext context) => MangaSheet(
    title: '编辑追踪进度',
    initialMaxFraction: .84,
    leading: MangaTrackerBrandIcon(_provider),
    child: SingleChildScrollView(
      padding: const EdgeInsets.fromLTRB(CampusGap.large, 0, CampusGap.large, CampusGap.small),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            padding: EdgeInsets.only(top: campusFieldGap(context)),
            child: CampusMenuField<int>(
              value: _status,
              label: '阅读状态',
              items: [for (final s in _provider.statuses.entries) CampusMenuItem(value: s.key, label: s.value)],
              onChanged: (v) => setState(() => _status = v),
            ),
          ),
          _chapterInput(),
          if (!_provider.supportsDecimalChapter || _provider == MangaTrackerProvider.aniList)
            BalancedText('推送时只发送章节号的整数部分。', style: Theme.of(context).textTheme.bodyMedium),
          if (_provider != MangaTrackerProvider.mangaUpdates)
            Padding(
              padding: EdgeInsets.only(top: campusFieldGap(context)),
              child: TextFormField(
                initialValue: _score,
                decoration: InputDecoration(labelText: '评分（0–${_provider.maxScore}）'),
                keyboardType: const TextInputType.numberWithOptions(decimal: true),
                onChanged: (value) => _score = value.trim(),
              ),
            ),
          if (_provider.supportsDates || _provider.supportsPrivate) ...[
            const SizedBox(height: CampusGap.medium),
            CampusSettingGroup(rows: [
              if (_provider.supportsDates) ...[
                _dateRow('开始日期', start: true),
                _dateRow('完成日期', start: false),
              ],
              if (_provider.supportsPrivate)
                mangaSettingToggle(
                  '私密',
                  CampusIcons.lock,
                  _private,
                  (v) => setState(() => _private = v),
                  subtitle: _provider == MangaTrackerProvider.mangaUpdates
                      ? '勾选私密前，请先在 MangaUpdates 中将目标列表设为非公开。'
                      : null,
                ),
            ]),
          ],
          const SizedBox(height: CampusGap.small),
          BalancedText('推送将写入 ${_provider.displayName}，可能覆盖原有进度。', style: Theme.of(context).textTheme.bodyMedium),
          const SizedBox(height: CampusGap.tight),
          FilledButton.icon(onPressed: _submit, icon: const CampusIcon(CampusIcons.send), label: const Text('推送')),
        ],
      ),
    ),
  );
}
