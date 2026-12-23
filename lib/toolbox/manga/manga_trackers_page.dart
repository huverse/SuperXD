import 'dart:async';

import 'package:flutter/material.dart';

import 'package:superxd/domain/campus_clock.dart';
import 'package:superxd/domain/campus_log.dart';
import 'package:superxd/domain/manga_library_models.dart';
import 'package:superxd/domain/manga_ports.dart';
import 'package:superxd/domain/manga_tracker_models.dart';
import 'package:superxd/theme/campus_glass_controls.dart';
import 'package:superxd/theme/campus_glass_menu.dart';
import 'package:superxd/theme/campus_icons.dart';
import 'package:superxd/theme/campus_loading.dart';
import 'package:superxd/theme/campus_palette.dart';
import 'package:superxd/theme/campus_search_field.dart';
import 'package:superxd/theme/campus_surface.dart';
import 'package:superxd/theme/campus_theme.dart';
import 'package:superxd/theme/campus_tokens.dart';
import 'package:superxd/theme/campus_transitions.dart';
import 'package:superxd/theme/campus_typesetting.dart';
import 'package:superxd/theme/dot_separated_text.dart';
import 'package:superxd/theme/scroll_edge_fade.dart';
import 'package:superxd/toolbox/manga/manga_brand_icons.dart';
import 'package:superxd/toolbox/manga/manga_service.dart';
import 'package:superxd/toolbox/manga/manga_ui.dart';
import 'package:superxd/toolbox/toolbox_runtime.dart';

class MangaTrackersPage extends StatefulWidget {
  const MangaTrackersPage({super.key, required this.service, required this.runtime});
  final MangaService service;
  final ToolboxRuntime runtime;
  MangaRecord? get book => null;

  @override
  State<MangaTrackersPage> createState() => _TrackersState();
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

class _TrackersState extends State<MangaTrackersPage> {
  Future<_Records>? _data;
  MangaTrackerProvider? _busy;
  late final StreamSubscription<MangaOAuthEvent> _oauth;

  @override
  void initState() {
    super.initState();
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
    if (_busy != null) return;
    setState(() => _busy = provider);
    try {
      final message = await action();
      if (message != null && mounted) {
        _data = null;
        if (widget.book != null) widget.service.refresh();
        showCampusToast(context, message);
      }
    } catch (error, stack) {
      _data = null;
      if (mounted) {
        showMangaError(context, error, stack, message: mangaTrackerError(error, '追踪操作失败，请核对账号和连接'));
      } else {
        campusLog('[Manga] action=tracker errorType=${error.runtimeType}\n$stack');
      }
    } finally {
      if (mounted) setState(() => _busy = null);
    }
  }

  Future<String?> _authorize(MangaTrackerProvider provider) async {
    final host = switch (provider) {
      MangaTrackerProvider.bangumi => 'bgm.tv 和 api.bgm.tv',
      MangaTrackerProvider.mangaBaka => '$mangaBakaHost 和 $mangaBakaApiHost',
      MangaTrackerProvider.aniList => 'anilist.co 和 graphql.anilist.co',
      MangaTrackerProvider.myAnimeList => 'myanimelist.net 和 api.myanimelist.net',
      MangaTrackerProvider.shikimori => 'shikimori.one',
      MangaTrackerProvider.mangaUpdates => 'api.mangaupdates.com',
      _ => throw StateError('此服务不支持直接授权'),
    };
    final agree = await showCampusConfirm(
      context,
      title: '连接 ${provider.displayName}？',
      // 长文案：按服务说明授权、手动联网及写入范围。
      message:
          '通过 HTTPS 直连 $host 验证授权，令牌存入本机安全存储。\n'
          '手动搜索与同步会发送搜索词、书目编号或追踪记录，「仅本机」下也会联网。自动同步需另行开启。',
      action: '同意并继续',
    );
    if (!agree || !mounted) return null;
    final connected = await pushMangaPrivate<bool>(
      context,
      widget.runtime.displayOrientation,
      _Authorization(service: widget.service, provider: provider),
    );
    return connected == true ? '追踪账号已连接' : null;
  }

  Future<void> _remove(BuildContext anchor, MangaTrackerProvider provider) async {
    final unlink = widget.book != null;
    final label = unlink ? '解除绑定' : '断开账号';
    final remove = await showCampusMenu<bool>(
      anchor,
      items: [CampusMenuItem(value: true, label: label, icon: CampusIcons.unbind, destructive: true)],
    );
    if (!mounted || remove != true) return;
    await _run(provider, () async {
      final confirm = await showCampusConfirm(
        context,
        title: '${provider.displayName} $label？',
        message: unlink ? '删除本书的本机追踪记录，远端书单保持不变。' : '删除本机授权，保留追踪记录。如需撤销授权，请前往服务网站。',
        destructive: true,
        action: label,
      );
      if (!mounted || !confirm) return null;
      final workspace = widget.service.workspace;
      if (unlink) {
        await workspace.unlinkTracker(widget.book!.id, provider);
        return '已解除本机绑定';
      }
      await workspace.disconnectTracker(provider);
      return '账号已断开';
    });
  }

  Future<String?> _bind(MangaTrackerProvider provider) async {
    final book = widget.book!;
    final item = await showCampusSheet<MangaTrackerSearchItem>(
      context: context,
      builder: (_) => _Search(service: widget.service, provider: provider, title: book.title),
    );
    if (!mounted || item == null) return null;
    await widget.service.workspace.bindTracker(book.id, item);
    return '已绑定追踪记录';
  }

  Future<String?> _sync(MangaTrackerEntryView entry, {bool push = false}) async {
    MangaTrackerUpdateDraft? draft;
    if (push) {
      draft = await showCampusSheet<MangaTrackerUpdateDraft>(
        context: context,
        builder: (_) => _Edit(entry: entry),
      );
      if (!mounted || draft == null) return null;
      final confirm = await showCampusConfirm(
        context,
        title: '推送至 ${entry.provider.displayName}？',
        message: '将新建或覆盖「${entry.title}」的远端记录，可能回退阅读进度。',
        action: '确认推送',
      );
      if (!mounted || !confirm) return null;
    }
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
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        for (final group in groups.entries)
          if (group.value.isNotEmpty) ...[
            Semantics(header: true, child: Text(group.key, style: Theme.of(context).textTheme.titleMedium)),
            const SizedBox(height: CampusGap.small),
            CampusSurface(
              padding: EdgeInsets.zero,
              margin: const EdgeInsets.only(bottom: CampusGap.large),
              child: Column(
                children: [
                  for (final (index, provider) in group.value.indexed) ...[
                    if (index > 0) Divider(indent: CampusGap.large, height: 1, color: CampusPalette.of(context).outlineSubtle),
                    _accountRow(provider, accounts[provider]),
                  ],
                ],
              ),
            ),
          ],
      ],
    );
  }

  Widget _accountRow(MangaTrackerProvider provider, MangaTrackerAccountSummary? account) {
    final status = switch (account) {
      MangaTrackerAccountSummary(needsReauth: true) => '待重新授权',
      MangaTrackerAccountSummary(authMode: MangaTrackerAuthMode.oauth2) => 'OAuth',
      MangaTrackerAccountSummary() => '个人令牌',
      null => '',
    };
    final description = account != null
        ? '${account.displayName}（$status）'
        : provider.supportsEnhancedRemoteSync
        ? '复用自托管连接，在书目详情手动回写进度。'
        : provider.unavailableReason;
    return Padding(
      key: ValueKey(provider),
      padding: const EdgeInsets.symmetric(horizontal: CampusGap.large, vertical: CampusGap.medium),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        spacing: CampusGap.tight,
        children: [
          Wrap(
            alignment: WrapAlignment.spaceBetween,
            crossAxisAlignment: WrapCrossAlignment.center,
            spacing: CampusGap.small,
            runSpacing: CampusGap.small,
            children: [
              _providerHeading(context, provider),
              if (_busy == provider)
                Semantics(label: '处理中', liveRegion: true, child: const CampusLoader(size: 24))
              else ...[
                if (provider.supportsAuth && account?.needsReauth != false)
                  OutlinedButton.icon(
                    onPressed: _busy == null ? () => _run(provider, () => _authorize(provider)) : null,
                    icon: const CampusIcon(CampusIcons.login),
                    label: Text(account == null ? '连接账号' : '重新授权'),
                  ),
                if (account != null)
                  Builder(
                    builder: (anchor) => IconButton(
                      tooltip: '账号操作',
                      onPressed: _busy == null ? () => _remove(anchor, provider) : null,
                      icon: const CampusIcon(CampusIcons.manage),
                    ),
                  ),
              ],
            ],
          ),
          if (description.isNotEmpty) BalancedText(description, style: Theme.of(context).textTheme.bodyMedium),
        ],
      ),
    );
  }

  Widget _bookCard(MangaTrackerProvider provider, _Records records) {
    final entry = records.entries.where((r) => r.provider == provider).firstOrNull;
    final connected = records.accounts.any((r) => r.provider == provider && !r.needsReauth);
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
                Semantics(liveRegion: true, child: const Text('处理中'))
              else if (entry != null)
                Builder(
                  builder: (anchor) => IconButton(
                    tooltip: '追踪操作',
                    onPressed: _busy == null ? () => _remove(anchor, provider) : null,
                    icon: const CampusIcon(CampusIcons.manage),
                  ),
                ),
            ],
          ),
          if (!connected || entry != null) const SizedBox(height: CampusGap.small),
          if (provider.preservedOnly) BalancedText(provider.unavailableReason, style: TextStyle(color: color)),
          if (provider.supportsEnhancedRemoteSync) Text('复用自托管连接，在书目详情手动回写进度。', style: TextStyle(color: color)),
          if (provider.supportsAuth && !connected)
            Text('请先在「更多」的「追踪服务」中连接账号', style: TextStyle(color: color)),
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
            DecoratedBox(
              decoration: BoxDecoration(
                color: CampusPalette.of(context).outlineSubtle.withValues(alpha: .35),
                borderRadius: BorderRadius.circular(CampusGap.large),
              ),
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: CampusGap.small, vertical: CampusGap.tight),
                child: Text(
                  entry.preservedOnly ? '仅保留迁移记录' : entry.syncState.label,
                  style: Theme.of(context).textTheme.bodyMedium?.copyWith(color: CampusPalette.of(context).onSurface),
                ),
              ),
            ),
          ],
          if (provider.supportsAuth && connected) ...[
            const SizedBox(height: CampusGap.small),
            Wrap(
              spacing: CampusGap.small,
              runSpacing: CampusGap.tight,
              children: [
                if (entry == null)
                  button('搜索并绑定', CampusIcons.search, () => _bind(provider))
                else ...[
                  button('拉取进度', CampusIcons.download, () => _sync(entry)),
                  if (entry.syncState != MangaTrackerSyncState.unknown)
                    button('编辑并推送', CampusIcons.send, () => _sync(entry, push: true)),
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
      padding: campusScrollPadding(context, const EdgeInsets.all(CampusGap.large)),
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
                  CampusSurface(
                    padding: const EdgeInsets.symmetric(horizontal: CampusGap.large, vertical: CampusGap.section),
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      spacing: CampusGap.medium,
                      children: [
                        CampusIcon(CampusIcons.bookmark, size: 36, color: CampusPalette.of(context).onSurfaceVariant),
                        BalancedText(
                          '请先在「更多」的「追踪服务」中连接账号',
                          textAlign: TextAlign.center,
                          style: Theme.of(context).textTheme.bodyMedium?.copyWith(color: CampusPalette.of(context).onSurfaceVariant),
                        ),
                        FilledButton.tonalIcon(
                          onPressed: () async {
                            await Navigator.push(
                              context,
                              CampusPageRoute<void>(
                                builder: (_) => MangaTrackersPage(service: widget.service, runtime: widget.runtime),
                              ),
                            );
                            if (mounted) {
                              setState(() {
                                _data = null;
                              });
                            }
                          },
                          icon: const CampusIcon(CampusIcons.open, size: 18),
                          label: const Text('前往追踪服务'),
                        ),
                      ],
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
  const _Authorization({required this.service, required this.provider});
  final MangaService service;
  final MangaTrackerProvider provider;

  @override
  State<_Authorization> createState() => _AuthorizationState();
}

enum _Step { start, complete, token }

class _AuthorizationState extends State<_Authorization> {
  final _id = TextEditingController();
  final _redirect = TextEditingController();
  final _token = TextEditingController();
  Uri? _callback;
  _Step? _busy;
  late final StreamSubscription<MangaOAuthEvent> _oauth;

  @override
  void initState() {
    super.initState();
    _oauth = widget.service.oauthEvents.listen((event) {
      if (!mounted || event.provider != widget.provider || _callback == null) return;
      if (event.connected == true && ModalRoute.of(context)?.isCurrent == true) {
        // 提示由回调入口展示一次。只收起仍在栈顶的本次授权页。
        Navigator.pop(context);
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

  Future<void> _submit(_Step step) async {
    if (_busy != null) return;
    FocusScope.of(context).unfocus();
    final provider = widget.provider;
    final workspace = widget.service.workspace;
    final token = step == _Step.token ? _token.text.trim() : '';
    final callback = step == _Step.complete ? Uri.tryParse(_redirect.text.trim()) : null;
    if (step == _Step.token && token.isEmpty || step == _Step.complete && (callback == null || !callback.hasScheme)) {
      showCampusToast(context, step == _Step.token ? '请填写个人访问令牌' : '请粘贴完整回调地址');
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
      if (mounted) Navigator.pop(context, true);
    } catch (error, stack) {
      if (step != _Step.token) _callback = null;
      final message = switch (step) {
        _Step.start => '请检查客户端 ID 和系统浏览器',
        _Step.complete => '授权未完成，请重新发起授权',
        _Step.token => '验证失败，请检查个人访问令牌',
      };
      if (mounted) showMangaError(context, error, stack, message: mangaTrackerError(error, message));
    } finally {
      if (mounted) {
        _redirect.clear();
        _token.clear();
        setState(() => _busy = null);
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

  Widget _button(_Step step, String label, IconData icon) => Padding(
    padding: const EdgeInsets.only(top: CampusGap.medium),
    child: FilledButton(
      onPressed: _busy == null ? () => _submit(step) : null,
      child: CampusBusyContent(busy: _busy == step, label: label, busyLabel: '验证中', icon: CampusIcon(icon)),
    ),
  );

  @override
  Widget build(BuildContext context) => PopScope(
    canPop: _busy == null,
    child: Scaffold(
      appBar: AppBar(
        title: const Text('追踪授权'),
        leading: IconButton(
          tooltip: '返回',
          onPressed: _busy == null ? () => Navigator.pop(context) : null,
          icon: const CampusIcon(CampusIcons.back),
        ),
      ),
      body: CampusScrollFade(
        child: SafeArea(
          bottom: false,
          child: Center(
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 620),
              child: ListView(
                padding: campusScrollPadding(context, const EdgeInsets.all(CampusGap.large)),
                children: [
                  _providerHeading(context, widget.provider),
                  const SizedBox(height: CampusGap.medium),
                  CampusSurface(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        Text('个人令牌', style: Theme.of(context).textTheme.titleMedium),
                        _field('个人访问令牌', _token),
                        _button(_Step.token, '验证并连接', CampusIcons.key),
                      ],
                    ),
                  ),
                  if (widget.provider.supportsOAuthPkce) ...[
                    const SizedBox(height: CampusGap.medium),
                    CampusSurface(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          Text('OAuth 2.0', style: Theme.of(context).textTheme.titleMedium),
                          const Text('未内置客户端 ID 时请填写自有 ID。'),
                          _field('客户端 ID', _id, sensitive: false),
                          _button(_Step.start, _callback == null ? '浏览器授权' : '重新授权', CampusIcons.open),
                          if (_callback != null) ...[
                            const SizedBox(height: CampusGap.medium),
                            Text('未自动返回时，请在 10 分钟内粘贴以 $_callback 开头的完整回调地址。'),
                            _field('回调地址', _redirect),
                            _button(_Step.complete, '完成授权', CampusIcons.check),
                          ],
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
    ),
  );
}

class _Search extends StatefulWidget {
  const _Search({required this.service, required this.provider, required this.title});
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
    if (_busy) return;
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
      if (mounted) showMangaError(context, error, stack, message: mangaTrackerError(error, '搜索失败，请检查授权与连接'));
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
  late String _chapter = _number(widget.entry.lastChapterRead);
  late String _score = _number(widget.entry.score);
  late String _start = _date(widget.entry.startedAt);
  late String _finish = _date(widget.entry.finishedAt);

  DateTime? _day(String text) {
    if (!RegExp(r'^\d{4}-\d\d-\d\d$').hasMatch(text)) return null;
    final day = DateTime.tryParse('${text}T00:00:00Z');
    return day != null && formatCampusDate(day) == text ? day : null;
  }

  void _submit() {
    final chapter = double.tryParse(_chapter);
    final score = double.tryParse(_score);
    if (chapter == null || !chapter.isFinite || chapter < 0) {
      showCampusToast(context, '请填写有效章节号');
      return;
    }
    if (_provider != MangaTrackerProvider.mangaUpdates &&
        (score == null || !score.isFinite || score < 0 || score > _provider.maxScore || score % _provider.scoreStep != 0)) {
      showCampusToast(context, '请检查评分范围与精度');
      return;
    }
    final start = _day(_start);
    final finish = _day(_finish);
    if (_provider.supportsDates &&
        ((_start.isNotEmpty && start == null) ||
            (_finish.isNotEmpty && finish == null) ||
            (start != null && finish != null && finish.isBefore(start)))) {
      showCampusToast(context, '请检查日期格式和先后顺序');
      return;
    }
    Navigator.pop(
      context,
      MangaTrackerUpdateDraft(
        status: _status,
        lastChapterRead: chapter,
        score: _provider == MangaTrackerProvider.mangaUpdates ? null : score,
        private: _private,
        startedAt: _provider.supportsDates ? start : null,
        finishedAt: _provider.supportsDates ? finish : null,
      ),
    );
  }

  Widget _input(String label, String initial, ValueChanged<String> change, {bool date = false}) => Padding(
    padding: EdgeInsets.only(top: campusFieldGap(context)),
    child: TextFormField(
      initialValue: initial,
      decoration: InputDecoration(labelText: label),
      keyboardType: date ? TextInputType.datetime : const TextInputType.numberWithOptions(decimal: true),
      onChanged: (v) => change(v.trim()),
    ),
  );

  @override
  Widget build(BuildContext context) => MangaSheet(
    title: '编辑追踪进度',
    leading: MangaTrackerBrandIcon(_provider),
    child: SingleChildScrollView(
      padding: const EdgeInsets.all(CampusGap.large),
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
          _input('已读章节', _chapter, (v) => _chapter = v),
          if (!_provider.supportsDecimalChapter || _provider == MangaTrackerProvider.aniList) const Text('推送时只发送章节号的整数部分。'),
          if (_provider != MangaTrackerProvider.mangaUpdates)
            _input('评分（0–${_provider.maxScore}）', _score, (v) => _score = v),
          if (_provider.supportsDates) ...[
            _input('开始日期', _start, (v) => _start = v, date: true),
            _input('完成日期', _finish, (v) => _finish = v, date: true),
            Padding(
              padding: const EdgeInsets.only(top: CampusGap.small),
              child: BalancedText('日期格式为 YYYY-MM-DD，留空则保持不变。', style: Theme.of(context).textTheme.bodyMedium),
            ),
          ],
          if (_provider == MangaTrackerProvider.mangaUpdates) const Text('勾选私密前，请先在 MangaUpdates 中将目标列表设为非公开。'),
          if (_provider.supportsPrivate)
            CampusSwitchTile(
              contentPadding: EdgeInsets.zero,
              title: const Text('私密'),
              value: _private,
              onChanged: (v) => setState(() => _private = v),
            ),
          const SizedBox(height: CampusGap.medium),
          FilledButton.icon(onPressed: _submit, icon: const CampusIcon(CampusIcons.send), label: const Text('推送')),
        ],
      ),
    ),
  );
}
