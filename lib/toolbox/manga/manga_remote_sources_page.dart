import 'package:flutter/material.dart';
import 'package:uuid/uuid.dart';

import 'package:superxd/domain/campus_log.dart';
import 'package:superxd/domain/manga_library_models.dart';
import 'package:superxd/domain/manga_remote_models.dart';
import 'package:superxd/theme/campus_glass_button.dart';
import 'package:superxd/theme/campus_glass_controls.dart';
import 'package:superxd/theme/campus_glass_menu.dart';
import 'package:superxd/theme/campus_icons.dart';
import 'package:superxd/theme/campus_loading.dart';
import 'package:superxd/theme/campus_palette.dart';
import 'package:superxd/theme/campus_search_field.dart';
import 'package:superxd/theme/campus_smart_reach.dart';
import 'package:superxd/theme/campus_surface.dart';
import 'package:superxd/theme/campus_theme.dart';
import 'package:superxd/theme/campus_tokens.dart';
import 'package:superxd/theme/campus_transitions.dart';
import 'package:superxd/theme/scroll_edge_fade.dart';
import 'package:superxd/toolbox/manga/manga_detail_page.dart';
import 'package:superxd/toolbox/manga/manga_service.dart';
import 'package:superxd/toolbox/manga/manga_ui.dart';
import 'package:superxd/toolbox/manga/reader/manga_reader_page.dart';
import 'package:superxd/toolbox/toolbox_runtime.dart';

class MangaRemoteSourcesPage extends StatefulWidget {
  const MangaRemoteSourcesPage({super.key, required this.service, required this.runtime});

  final MangaService service;
  final ToolboxRuntime runtime;

  @override
  State<MangaRemoteSourcesPage> createState() => _MangaRemoteSourcesPageState();
}

enum _Action { edit, remove }

class _MangaRemoteSourcesPageState extends State<MangaRemoteSourcesPage> {
  Future<List<MangaRemoteServerSummary>>? _servers;
  String? _busy;

  Future<List<MangaRemoteServerSummary>> _read() async {
    try {
      return await widget.service.workspace.remoteServers();
    } catch (error, stack) {
      campusLog('[Manga] action=remote_servers errorType=${error.runtimeType}\n$stack');
      rethrow;
    }
  }

  Future<void> _edit([MangaRemoteServerSummary? row]) async {
    if (_busy != null) return;
    final display = widget.runtime.displayOrientation;
    final owner = Object();
    setState(() => _busy = row?.instanceId ?? '');
    try {
      final existing = row == null ? null : await widget.service.workspace.editRemoteServer(row.instanceId);
      if (!mounted || ModalRoute.of(context)?.isCurrent != true) return;
      if (row != null && existing == null) {
        showCampusToast(context, '图源配置不可用');
        return;
      }
      // 表单会显示私服地址和用户名。进场首帧前停用恢复快照，退场完成后才解除。
      await display?.setPrivacyCaptureSuppressed(owner, true);
      try {
        if (!mounted || ModalRoute.of(context)?.isCurrent != true) return;
        final route = CampusPageRoute<bool>(
          builder: (_) => _Editor(service: widget.service, existing: existing),
        );
        final changed = await Navigator.push(context, route);
        if (changed == true && mounted) {
          setState(() {
            _servers = null;
          });
          showCampusToast(context, '图源已保存');
        }
        await route.completed;
      } finally {
        await display?.setPrivacyCaptureSuppressed(owner, false);
      }
    } catch (error, stack) {
      if (mounted) showMangaError(context, error, stack, message: '无法读取图源配置');
    } finally {
      if (mounted) setState(() => _busy = null);
    }
  }

  Future<void> _menu(BuildContext anchor, MangaRemoteServerSummary row) async {
    final action = await showCampusMenu<_Action>(
      anchor,
      items: const [
        CampusMenuItem(value: _Action.edit, label: '编辑图源', icon: CampusIcons.edit),
        CampusMenuItem(value: _Action.remove, label: '删除图源', icon: CampusIcons.delete, destructive: true),
      ],
    );
    if (!mounted || action == null) return;
    if (action == _Action.edit) {
      await _edit(row);
      return;
    }
    final agreed = await showCampusConfirm(
      context,
      title: '删除图源？',
      message: '将删除「${row.displayName}」的配置和凭据，取消未完成的下载。书架和离线章节保留。',
      action: '删除',
      destructive: true,
    );
    if (!mounted || !agreed) return;
    setState(() => _busy = row.instanceId);
    try {
      await widget.service.workspace.removeRemoteServer(row.instanceId);
      widget.service.refresh();
      _servers = null;
      if (mounted) showCampusToast(context, '图源已删除');
    } catch (error, stack) {
      if (mounted) showMangaError(context, error, stack, message: '图源删除失败，请重试');
    } finally {
      if (mounted) setState(() => _busy = null);
    }
  }

  Widget _tile(MangaRemoteServerSummary row) => CampusSurface(
    key: ValueKey(row.instanceId),
    margin: const EdgeInsets.only(bottom: CampusGap.small),
    padding: const EdgeInsets.fromLTRB(CampusGap.large, CampusGap.small, CampusGap.tight, CampusGap.small),
    onTap: _busy != null
        ? null
        : row.consentVersion != mangaRemoteConsentVersion
        ? () => _edit(row)
        : () => Navigator.push(
            context,
            CampusPageRoute<void>(
              builder: (_) => _Catalog(
                service: widget.service,
                runtime: widget.runtime,
                instanceId: row.instanceId,
                title: row.displayName,
              ),
            ),
          ),
    child: Row(
      children: [
        const CampusIcon(CampusIcons.web),
        const SizedBox(width: CampusGap.medium),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                row.displayName,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: Theme.of(context).textTheme.titleMedium,
              ),
              Text(row.kind.label, style: TextStyle(color: CampusPalette.of(context).onSurfaceVariant)),
            ],
          ),
        ),
        Builder(
          builder: (anchor) => IconButton(
            tooltip: '图源操作',
            onPressed: _busy != null ? null : () => _menu(anchor, row),
            icon: _busy == row.instanceId ? const CampusLoader(size: 24) : const CampusIcon(CampusIcons.manage),
          ),
        ),
      ],
    ),
  );

  @override
  Widget build(BuildContext context) => FutureBuilder<List<MangaRemoteServerSummary>>(
    future: _servers ??= _read(),
    builder: (context, snapshot) {
      final rows = snapshot.data;
      return Scaffold(
        appBar: AppBar(
          title: const Text('远端图源'),
          leading: IconButton(
            tooltip: '返回',
            onPressed: () => Navigator.pop(context),
            icon: const CampusIcon(CampusIcons.back),
          ),
          actions: [
            Padding(
              padding: const EdgeInsets.only(right: CampusGap.medium),
              child: CampusGlassCircleButton(
                label: '添加图源',
                size: 44,
                onPressed: rows != null && _busy == null ? _edit : null,
                icon: const CampusIcon(CampusIcons.add),
              ),
            ),
          ],
        ),
        body: CampusScrollFade(
          child: SafeArea(
            bottom: false,
            child: snapshot.hasError
                ? CampusLoadError(
                    message: '无法读取图源',
                    onRetry: () {
                      setState(() {
                        _servers = null;
                      });
                    },
                  )
                : rows == null
                ? const CampusLoading(label: '读取图源')
                : rows.isEmpty
                ? const Center(child: Text('暂无远端图源'))
                : ListView.builder(
                    padding: campusScrollPadding(context, const EdgeInsets.all(CampusGap.large)),
                    itemCount: rows.length,
                    itemBuilder: (context, index) => _tile(rows[index]),
                  ),
          ),
        ),
      );
    },
  );
}

class _Editor extends StatefulWidget {
  const _Editor({required this.service, this.existing});

  final MangaService service;
  final MangaRemoteServerConfig? existing;

  @override
  State<_Editor> createState() => _EditorState();
}

enum _Submit { test, save }

const _authLabels = {
  MangaRemoteAuthKind.none: '无需认证',
  MangaRemoteAuthKind.basic: 'Basic',
  MangaRemoteAuthKind.bearer: 'Bearer',
  MangaRemoteAuthKind.apiKey: 'API Key',
};

const _authOptions = {
  MangaRemoteKind.suwayomi: [MangaRemoteAuthKind.none, MangaRemoteAuthKind.basic, MangaRemoteAuthKind.bearer],
  MangaRemoteKind.komga: [MangaRemoteAuthKind.none, MangaRemoteAuthKind.basic, MangaRemoteAuthKind.apiKey],
  MangaRemoteKind.kavita: [MangaRemoteAuthKind.apiKey, MangaRemoteAuthKind.bearer],
  MangaRemoteKind.opds: MangaRemoteAuthKind.values,
};

class _EditorState extends State<_Editor> {
  late final _instanceId = widget.existing?.instanceId ?? const Uuid().v4();
  late final _name = TextEditingController(text: widget.existing?.displayName);
  late final _address = TextEditingController(text: widget.existing?.origin.toString());
  late final _username = TextEditingController(text: widget.existing?.username);
  late final _secret = TextEditingController(text: widget.existing?.secret);
  late MangaRemoteKind _kind = widget.existing?.kind ?? MangaRemoteKind.suwayomi;
  late MangaRemoteAuthKind _auth = widget.existing?.authKind ?? MangaRemoteAuthKind.none;
  late bool _allowPrivate = widget.existing?.allowPrivateNetwork ?? false;
  late bool _rest = widget.existing?.useRest ?? false;
  _Submit? _pending;
  bool _tested = false;
  (Uri, MangaRemoteKind, MangaRemoteAuthKind, bool, bool)? _consent;

  @override
  void dispose() {
    _name.dispose();
    _address.dispose();
    _username.dispose();
    _secret.dispose();
    super.dispose();
  }

  Future<void> _setPrivate(bool value) async {
    if (_pending != null) return;
    if (value) {
      final allowed = await showCampusConfirm(
        context,
        title: '允许访问私有网络？',
        message: '该图源可通过 HTTPS 连接内网设备。请只允许你信任的服务。',
        action: '允许',
      );
      if (!allowed || !mounted) return;
    }
    setState(() {
      _allowPrivate = value;
      _tested = false;
    });
  }

  void _setAuth(MangaRemoteAuthKind auth) {
    _auth = auth;
    _tested = false;
    _username.clear();
    _secret.clear();
  }

  void _credentialsChanged(String value) {
    _consent = null;
    if (_tested) setState(() => _tested = false);
  }

  Future<void> _submit(_Submit action) async {
    if (_pending != null) return;
    FocusScope.of(context).unfocus();
    final MangaRemoteServerConfig config;
    try {
      config = MangaRemoteServerConfig(
        instanceId: _instanceId,
        kind: _kind,
        displayName: _name.text.trim(),
        origin: parseMangaRemoteOrigin(
          _address.text,
          allowPrivateNetwork: _allowPrivate,
          preserveDirectory: _kind == MangaRemoteKind.opds,
        ),
        authKind: _auth,
        username: _username.text.trim(),
        secret: _secret.text,
        allowPrivateNetwork: _allowPrivate,
        useRest: _rest,
      );
      config.validate();
    } on MangaRemoteException catch (error) {
      // 这里只显示本地领域校验给出的固定提示，不透出传输异常原文。
      showCampusToast(context, error.message);
      return;
    } on FormatException {
      showCampusToast(context, '请检查 HTTPS 地址与私有网络权限');
      return;
    }
    setState(() {
      _pending = action;
      if (action == _Submit.test) _tested = false;
    });
    try {
      // 同一配置在测试后保存无需再次询问，换地址、协议或认证范围时重新确认。
      final scope = (config.origin, _kind, _auth, _allowPrivate, _rest);
      if (_consent != scope) {
        final old = widget.existing;
        final change = old == null
            ? ''
            : old.authKind != _auth || old.secret != config.secret || old.username != config.username
            ? '\n保存新凭据会取消该图源未完成的下载。'
            : old.allowPrivateNetwork != _allowPrivate
            ? '\n保存私网权限变更会暂停该图源的下载。'
            : '';
        final approved = await showCampusConfirm(
          context,
          title: '连接「${config.displayName}」？',
          // 长文案：首次连接前说明目标、认证及服务端可见数据。
          message: '连接 ${config.origin.origin} 时会发送所填凭据，服务方能看到搜索、阅读和下载请求。保存后，地址和凭据仅存入本机安全存储。$change',
          action: '同意连接',
        );
        if (!approved || !mounted || ModalRoute.of(context)?.isCurrent != true) return;
        _consent = scope;
      }
      final workspace = widget.service.workspace;
      if (action == _Submit.test) {
        await workspace.testRemoteServer(config);
        _tested = true;
      } else {
        await workspace.saveRemoteServer(config);
        widget.service.refresh();
        if (mounted && ModalRoute.of(context)?.isCurrent == true) Navigator.pop(context, true);
      }
    } catch (error, stack) {
      final fallback = action == _Submit.test ? '无法连接，请检查配置' : '保存失败，请检查配置';
      if (mounted) showMangaError(context, error, stack, message: mangaRemoteError(error, fallback));
    } finally {
      if (mounted) setState(() => _pending = null);
    }
  }

  @override
  Widget build(BuildContext context) {
    final adding = widget.existing == null;
    final enabled = _pending == null;
    final gap = SizedBox(height: campusFieldGap(context));
    final secretLabel = switch (_auth) {
      MangaRemoteAuthKind.bearer => 'Bearer Token',
      MangaRemoteAuthKind.apiKey => 'API Key',
      _ => '密码',
    };
    return PopScope<bool>(
      canPop: _pending != _Submit.save,
      child: CampusPrivacyGuard(
        child: Scaffold(
          appBar: AppBar(
            title: Text(adding ? '添加图源' : '编辑图源'),
            leading: IconButton(
              tooltip: '返回',
              onPressed: _pending == _Submit.save ? null : () => Navigator.pop(context),
              icon: const CampusIcon(CampusIcons.back),
            ),
          ),
          body: CampusScrollFade(
            child: SafeArea(
              bottom: false,
              child: SingleChildScrollView(
                padding: campusScrollPadding(context, const EdgeInsets.all(CampusGap.large)),
                child: Center(
                  child: ConstrainedBox(
                    constraints: const BoxConstraints(maxWidth: 620),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        gap,
                        CampusMenuField<MangaRemoteKind>(
                          label: '图源类型',
                          value: _kind,
                          items: [
                            for (final kind in MangaRemoteKind.values) CampusMenuItem(value: kind, label: kind.label),
                          ],
                          onChanged: !enabled || !adding
                              ? null
                              : (kind) => setState(() {
                                  _kind = kind;
                                  _rest = false;
                                  _setAuth(_authOptions[kind]!.first);
                                }),
                        ),
                        gap,
                        TextField(
                          controller: _name,
                          enabled: enabled,
                          textInputAction: TextInputAction.next,
                          decoration: const InputDecoration(labelText: '显示名称'),
                        ),
                        gap,
                        TextField(
                          controller: _address,
                          onChanged: _credentialsChanged,
                          enabled: enabled && adding,
                          keyboardType: TextInputType.url,
                          textInputAction: TextInputAction.done,
                          autocorrect: false,
                          enableSuggestions: false,
                          decoration: const InputDecoration(labelText: '服务地址', hintText: 'https://'),
                        ),
                        gap,
                        CampusMenuField<MangaRemoteAuthKind>(
                          label: '认证方式',
                          value: _auth,
                          items: [
                            for (final auth in _authOptions[_kind]!)
                              CampusMenuItem(value: auth, label: _authLabels[auth]!),
                          ],
                          onChanged: !enabled ? null : (auth) => setState(() => _setAuth(auth)),
                        ),
                        if (_auth == MangaRemoteAuthKind.basic) ...[
                          gap,
                          TextField(
                            controller: _username,
                            onChanged: _credentialsChanged,
                            enabled: enabled,
                            autocorrect: false,
                            enableSuggestions: false,
                            textInputAction: TextInputAction.next,
                            decoration: const InputDecoration(labelText: '用户名'),
                          ),
                        ],
                        if (_auth != MangaRemoteAuthKind.none) ...[
                          gap,
                          TextField(
                            controller: _secret,
                            onChanged: _credentialsChanged,
                            enabled: enabled,
                            obscureText: true,
                            autocorrect: false,
                            enableSuggestions: false,
                            decoration: InputDecoration(labelText: secretLabel),
                          ),
                        ],
                        const SizedBox(height: CampusGap.small),
                        if (_kind == MangaRemoteKind.suwayomi)
                          IgnorePointer(
                            ignoring: !adding || !enabled,
                            child: CampusSwitchTile(
                              contentPadding: EdgeInsets.zero,
                              title: const Text('兼容 REST v1'),
                              value: _rest,
                              onChanged: (value) => setState(() {
                                _rest = value;
                                _tested = false;
                              }),
                            ),
                          ),
                        CampusSwitchTile(
                          contentPadding: EdgeInsets.zero,
                          title: const Text('允许局域网/私有网络 HTTPS'),
                          value: _allowPrivate,
                          onChanged: _setPrivate,
                        ),
                        const SizedBox(height: CampusGap.medium),
                        Wrap(
                          alignment: WrapAlignment.end,
                          spacing: CampusGap.small,
                          runSpacing: CampusGap.small,
                          children: [
                            OutlinedButton.icon(
                              onPressed: enabled ? () => _submit(_Submit.test) : null,
                              icon: _pending == _Submit.test
                                  ? const CampusLoader(size: 20)
                                  : CampusIcon(_tested ? CampusIcons.success : CampusIcons.web),
                              label: Text(_tested ? '连接成功' : '测试连接'),
                            ),
                            FilledButton.icon(
                              onPressed: enabled ? () => _submit(_Submit.save) : null,
                              icon: _pending == _Submit.save
                                  ? const CampusLoader(size: 20)
                                  : const CampusIcon(CampusIcons.check),
                              label: const Text('保存'),
                            ),
                          ],
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// HTTPS 目录和全局搜索共享目录下钻、入架、详情与在线阅读。
abstract class MangaCatalogView extends StatefulWidget {
  const MangaCatalogView({super.key, required this.service, required this.runtime, this.depth = 0});

  final MangaService service;
  final ToolboxRuntime runtime;
  final int depth;
}

enum _Open { details, read, add }

abstract class MangaCatalogState<T extends MangaCatalogView> extends State<T> {
  (MangaRemoteMangaItem, _Open)? _syncing;
  bool get syncing => _syncing != null;

  Future<void> _sync(String instanceId, MangaRemoteMangaItem item, _Open action) async {
    if (_syncing != null) return;
    FocusScope.of(context).unfocus();
    setState(() => _syncing = (item, action));
    try {
      final id = await mangaManualRead(
        context, widget.service.challengeBridge, widget.runtime.displayOrientation,
        () => widget.service.syncSourceManga(instanceId, item, favorite: action == _Open.add),
        saveSession: widget.service.workspace.saveSourceSession,
      );
      if (!mounted || ModalRoute.of(context)?.isCurrent != true) return;
      if (action == _Open.add && widget is! _Catalog) {
        showCampusToast(context, '已加入书架');
        return;
      }
      if (action != _Open.read) {
        await Navigator.push(
          context,
          CampusPageRoute<void>(
            builder: (_) => MangaDetailPage(service: widget.service, runtime: widget.runtime, mangaId: id),
          ),
        );
        return;
      }
      final workspace = widget.service.workspace;
      final recent = (await workspace.manga(id))?.recentChapterId;
      final chapter =
          recent ??
          (await workspace.chapters(
            id,
            filter: const MangaChapterFilter(sort: MangaChapterSort.number),
            limit: 1,
          )).firstOrNull?.id;
      if (!mounted || ModalRoute.of(context)?.isCurrent != true) return;
      if (chapter == null) {
        showCampusToast(context, '暂无可读章节');
        return;
      }
      await Navigator.push(
        context,
        CampusPageRoute<void>(
          builder: (_) => MangaReaderPage(service: widget.service, runtime: widget.runtime, chapterId: chapter),
        ),
      );
    } catch (error, stack) {
      if (mounted) showMangaError(context, error, stack, message: mangaRemoteError(error, '无法同步章节'));
    } finally {
      if (mounted) setState(() => _syncing = null);
    }
  }

  Future<void> _openDirectory(String instanceId, MangaRemoteMangaItem item) async {
    if (widget.depth >= 16) {
      showCampusToast(context, '目录层级过深');
      return;
    }
    await Navigator.push(
      context,
      CampusPageRoute<void>(
        builder: (_) => _Catalog(
          service: widget.service,
          runtime: widget.runtime,
          instanceId: instanceId,
          title: item.title,
          directory: item,
          depth: widget.depth + 1,
        ),
      ),
    );
  }

  Widget catalogTile(String instanceId, MangaRemoteMangaItem item) {
    final directory = item.navigationCursor != null;
    return CampusSurface(
      key: ObjectKey(item),
      margin: const EdgeInsets.only(bottom: CampusGap.small),
      onTap: syncing ? null : directory ? () => _openDirectory(instanceId, item) : () => _sync(instanceId, item, _Open.details),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              CampusIcon(directory ? CampusIcons.services : CampusIcons.manga),
              const SizedBox(width: CampusGap.medium),
              Expanded(
                child: Text(
                  item.title,
                  style: Theme.of(context).textTheme.titleMedium,
                  maxLines: 3,
                  overflow: TextOverflow.ellipsis,
                ),
              ),
              if (_syncing == (item, _Open.details)) const CampusLoader(size: 20) else const CampusIcon(CampusIcons.next),
            ],
          ),
          if (!directory) ...[
            const SizedBox(height: CampusGap.small),
            Wrap(
              alignment: WrapAlignment.end,
              spacing: CampusGap.small,
              runSpacing: CampusGap.small,
              children: [
                TextButton.icon(
                  onPressed: _syncing != null ? null : () => _sync(instanceId, item, _Open.read),
                  icon: _syncing == (item, _Open.read) ? const CampusLoader(size: 20) : const CampusIcon(CampusIcons.course),
                  label: Text(instanceId == 'local' ? '阅读' : '在线阅读'),
                ),
                OutlinedButton.icon(
                  onPressed: _syncing != null ? null : () => _sync(instanceId, item, _Open.add),
                  icon: _syncing == (item, _Open.add) ? const CampusLoader(size: 20) : const CampusIcon(CampusIcons.add),
                  label: const Text('加入书架'),
                ),
              ],
            ),
          ],
        ],
      ),
    );
  }
}

class _Catalog extends MangaCatalogView {
  const _Catalog({
    required super.service,
    required super.runtime,
    required this.instanceId,
    required this.title,
    this.directory,
    super.depth,
  });

  final String instanceId;
  final String title;
  final MangaRemoteMangaItem? directory;

  @override
  State<_Catalog> createState() => _CatalogState();
}

class _CatalogState extends MangaCatalogState<_Catalog> {
  final _search = TextEditingController();
  final _back = <String?>[];
  String _query = '';
  late String? _cursor = widget.directory?.navigationCursor;
  late Future<MangaRemoteCatalogPage> _page = _load();

  @override
  void dispose() {
    _search.dispose();
    super.dispose();
  }

  Future<MangaRemoteCatalogPage> _load() async {
    try {
      return await widget.service.workspace.browseRemote(widget.instanceId, query: _query, cursor: _cursor);
    } catch (error, stack) {
      campusLog('[Manga] action=browse errorType=${error.runtimeType}\n$stack');
      rethrow;
    }
  }

  void _browse({String? next, bool previous = false}) {
    FocusScope.of(context).unfocus();
    setState(() {
      if (previous) {
        _cursor = _back.removeLast();
      } else if (next != null) {
        // 仅留少量回退游标，当前页之外不保留目录条目和远端链接。
        if (_back.length >= 64) _back.removeAt(1);
        _back.add(_cursor);
        _cursor = next;
      } else {
        _back.clear();
        _cursor = widget.directory?.navigationCursor;
        _query = _search.text.trim();
      }
      _search.text = _query;
      _page = _load();
    });
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(
      title: Text(widget.title, maxLines: 1, overflow: TextOverflow.ellipsis),
      leading: IconButton(
        tooltip: '返回',
        onPressed: () => Navigator.pop(context),
        icon: const CampusIcon(CampusIcons.back),
      ),
    ),
    body: CampusScrollFade(
      child: SafeArea(
        bottom: false,
        child: FutureBuilder<MangaRemoteCatalogPage>(
          future: _page,
          builder: (context, snapshot) {
            final busy = snapshot.connectionState != ConnectionState.done;
            final enabled = !busy && _syncing == null;
            final page = busy ? null : snapshot.data;
            final count = page?.items.length ?? 0;
            return ListView.builder(
              key: ObjectKey(_page),
              padding: campusScrollPadding(context, const EdgeInsets.all(CampusGap.large)),
              itemCount: count + 2,
              itemBuilder: (context, index) {
                if (index == 0) {
                  return Padding(
                    padding: const EdgeInsets.only(bottom: CampusGap.medium),
                    child: Row(
                      children: [
                        Expanded(
                          child: CampusSearchField(
                            controller: _search,
                            hint: '搜索漫画',
                            enabled: enabled,
                            onSubmitted: (_) => _browse(),
                          ),
                        ),
                        IconButton(
                          tooltip: '搜索',
                          onPressed: enabled ? _browse : null,
                          icon: const CampusIcon(CampusIcons.search),
                        ),
                      ],
                    ),
                  );
                }
                if (index <= count) return catalogTile(widget.instanceId, page!.items[index - 1]);
                if (busy) return const CampusLoading(label: '正在读取目录', network: true, remote: '图源');
                return Column(
                  children: [
                    if (snapshot.error case MangaRemoteException(challenge: final request?) when widget.service.challengeBridge != null)
                      OutlinedButton.icon(
                        onPressed: !enabled ? null : () async {
                          final current = _page;
                          final done = await confirmMangaInteraction(
                            context, widget.service.challengeBridge, widget.runtime.displayOrientation, request,
                            saveSession: widget.service.workspace.saveSourceSession,
                          );
                          if (done && mounted && current == _page) {
                            setState(() {
                              _page = request.retry(_load);
                            });
                          }
                        },
                        icon: const CampusIcon(CampusIcons.web),
                        label: const Text('进行验证'),
                      ),
                    if (snapshot.hasError)
                      CampusLoadError(
                        message: mangaRemoteError(snapshot.error, '无法读取目录'),
                        onRetry: () => setState(() {
                          _page = _load();
                        }),
                      )
                    else if (count == 0)
                      const Text('暂无漫画'),
                    Wrap(
                      alignment: WrapAlignment.center,
                      spacing: CampusGap.small,
                      runSpacing: CampusGap.small,
                      children: [
                        if (_back.isNotEmpty)
                          OutlinedButton.icon(
                            onPressed: enabled ? () => _browse(previous: true) : null,
                            icon: const CampusIcon(CampusIcons.previous),
                            label: const Text('上一页'),
                          ),
                        if (page?.nextCursor case final next? when next != _cursor)
                          OutlinedButton.icon(
                            onPressed: enabled ? () => _browse(next: next) : null,
                            icon: const CampusIcon(CampusIcons.next),
                            label: const Text('下一页'),
                          ),
                      ],
                    ),
                  ],
                );
              },
            );
          },
        ),
      ),
    ),
  );
}
