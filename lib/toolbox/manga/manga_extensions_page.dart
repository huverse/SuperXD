import 'package:flutter/foundation.dart' show mapEquals;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'package:superxd/domain/manga_plugin_models.dart';
import 'package:superxd/domain/manga_remote_models.dart';
import 'package:superxd/theme/campus_glass_controls.dart';
import 'package:superxd/theme/campus_icons.dart';
import 'package:superxd/theme/campus_loading.dart';
import 'package:superxd/theme/campus_palette.dart';
import 'package:superxd/theme/campus_theme.dart';
import 'package:superxd/theme/campus_tokens.dart';
import 'package:superxd/theme/campus_transitions.dart';
import 'package:superxd/theme/campus_typesetting.dart';
import 'package:superxd/theme/scroll_edge_fade.dart';
import 'package:superxd/toolbox/manga/manga_catalog.dart';
import 'package:superxd/toolbox/manga/manga_parts.dart';
import 'package:superxd/toolbox/manga/manga_service.dart';
import 'package:superxd/toolbox/manga/manga_ui.dart';
import 'package:superxd/toolbox/toolbox_runtime.dart';

class MangaExtensionsPage extends StatefulWidget {
  const MangaExtensionsPage({
    super.key,
    required this.runtime,
    required this.service,
    required this.controller,
    this.active = true,
    this.incognito = false,
    required this.onSources,
  });

  const MangaExtensionsPage.repositories({
    super.key,
    required this.runtime,
    required this.service,
    required this.controller,
  }) : active = true, incognito = false, onSources = null;

  final ToolboxRuntime runtime;
  final MangaService service;
  final ScrollController controller;
  final bool active;
  final bool incognito;
  final VoidCallback? onSources;

  @override
  State<MangaExtensionsPage> createState() => _MangaExtensionsPageState();
}

typedef _Offer = ({String repoId, MangaCatalogPlugin plugin});
typedef _Catalog = ({
  List<MangaInstalledPluginSummary> installed,
  List<MangaInstalledPluginSummary> pending,
  Map<String, _Offer> upgrades,
  List<_Offer> available,
  List<MangaExtensionRepoSummary> repos,
});

class _MangaExtensionsPageState extends State<MangaExtensionsPage> {
  late Future<_Catalog> _catalog = _load();
  MangaExtensionRepoSummary? _changing;

  @override
  void didUpdateWidget(MangaExtensionsPage oldWidget) {
    super.didUpdateWidget(oldWidget);
    // 离开扩展栏期间，用户可能从更多页添加或移除了仓库。
    if (widget.active && !oldWidget.active && _changing == null) _catalog = _load();
  }

  Future<_Catalog> _load() => readMangaData(() async {
    final workspace = widget.service.workspace;
    final plugins = widget.onSources == null ? const <MangaInstalledPluginSummary>[] : await workspace.installedPlugins();
    final repos = await workspace.extensionRepos();
    final byId = {for (final p in plugins) p.id: p};
    final upgrades = <String, _Offer>{};
    final available = <_Offer>[];
    for (final repo in widget.onSources == null ? const <MangaExtensionRepoSummary>[] : repos) {
      for (final item in repo.plugins) {
        if (item.withdrawn) continue;
        final plugin = byId[item.id];
        final offer = (repoId: repo.id, plugin: item);
        if (plugin == null) {
          available.add(offer);
        } else if (plugin.repoId == repo.id && !plugin.corrupted &&
            item.version.compareTo(plugin.pendingUpgrade?.version ?? plugin.manifest.version) > 0) {
          upgrades[item.id] = offer;
        }
      }
    }
    return (
      installed: plugins.where((p) => p.pendingUpgrade == null).toList(),
      pending: plugins.where((p) => p.pendingUpgrade != null).toList(),
      upgrades: upgrades,
      available: available,
      repos: repos,
    );
  });

  void _reload() => setState(() {
    _catalog = _load();
  });

  Future<void> _repoDetails(MangaExtensionRepoSummary repo) async {
    final action = await showCampusSheet<_RepoAction>(
      context: context,
      builder: (_) => _RepoDetailSheet(repo),
    );
    if (mounted && action != null) await _changeRepo(repo, action);
  }

  Future<void> _refresh(MangaExtensionRepoSummary repo) async {
    if (_changing != null || !await _confirmRepo(context, repo.url) || !mounted) return;
    await _changeRepo(repo, _RepoAction.refresh);
  }

  Future<void> _changeRepo(MangaExtensionRepoSummary repo, _RepoAction action) async {
    if (_changing != null) return;
    final service = widget.service;
    final remove = action == _RepoAction.remove;
    setState(() => _changing = repo);
    try {
      if (remove) {
        await service.workspace.removeExtensionRepo(repo.id);
      } else {
        await service.workspace.refreshExtensionRepo(repo.id);
      }
      service.refresh();
      if (mounted && widget.active) showCampusToast(context, remove ? '已移除仓库' : '仓库已刷新');
    } catch (error, stack) {
      if (mounted) showMangaError(context, error, stack, message: _repoError(error, remove ? '移除仓库失败' : '刷新仓库失败'));
    } finally {
      _changing = null;
      if (mounted) _reload();
    }
  }

  Future<void> _details({MangaInstalledPluginSummary? installed, _Offer? offer}) async {
    final service = widget.service;
    final runtime = widget.runtime;
    final result = await showCampusSheet<MangaPluginSourceDef>(
      context: context,
      builder: (_) => _ExtensionSheet(
        service: service,
        runtime: runtime,
        installed: installed,
        offer: offer,
        onChanged: () {
          if (mounted) _reload();
        },
      ),
    );
    if (!mounted || result == null) return;
    await openMangaCatalog(
      context, service, runtime, result.instanceId, result.name,
      source: result,
      remember: !widget.incognito,
      verify: service.needsVerification(result.instanceId),
    );
    if (mounted) setState(() {});
  }

  Widget _plugin(MangaInstalledPluginSummary plugin, _Offer? offer) {
    final pending = plugin.pendingUpgrade;
    final verification = plugin.enabled && plugin.manifest.sources.any((s) => widget.service.needsVerification(s.instanceId));
    final state = switch (plugin) {
      MangaInstalledPluginSummary(pendingUpgrade: != null) => '新增权限',
      MangaInstalledPluginSummary(corrupted: true) => '扩展损坏',
      MangaInstalledPluginSummary(revoked: true) => '已吊销',
      _ when verification => '需要网页验证',
      _ when offer != null => '可更新',
      _ => plugin.enabled ? '已启用' : '已停用',
    };
    return _row(
      plugin.corrupted ? plugin.id : plugin.manifest.name,
      plugin.corrupted ? '' : '${plugin.bundled ? "内置 " : ""}${pending?.version ?? plugin.manifest.version}',
      state,
      () => _details(installed: plugin, offer: offer),
      attention: pending != null || plugin.revoked || verification,
    );
  }

  Widget _row(String title, String version, String state, VoidCallback action, {bool attention = false}) {
    final palette = CampusPalette.of(context);
    return InkWell(
      onTap: action,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: CampusGap.large, vertical: CampusGap.medium),
        child: Row(
          children: [
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(title, style: Theme.of(context).textTheme.titleMedium, maxLines: 2, overflow: TextOverflow.ellipsis),
                  if (version.isNotEmpty)
                    Text(version, maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(color: palette.onSurfaceVariant)),
                ],
              ),
            ),
            const SizedBox(width: CampusGap.small),
            ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 132),
              child: BalancedText(state, style: TextStyle(color: attention ? palette.attentionText : palette.onSurfaceVariant)),
            ),
            const SizedBox(width: CampusGap.tight),
            CampusIcon(CampusIcons.next, size: 20, color: palette.onSurfaceVariant),
          ],
        ),
      ),
    );
  }

  Widget _content(_Catalog data) {
    final empty = widget.onSources != null && data.installed.isEmpty && data.pending.isEmpty && data.repos.isEmpty;
    return CustomScrollView(
      key: const PageStorageKey('manga-extensions'),
      controller: widget.controller,
      slivers: [
        if (empty)
          MangaBrowseSection<String>(
            items: const ['安装签名扩展', '添加自托管服务'],
            keyOf: ValueKey.new,
            row: (label) => MangaSettingRow(
              label: label,
              icon: label == '安装签名扩展' ? CampusIcons.download : CampusIcons.web,
              onTap: label == '安装签名扩展' ? _details : widget.onSources,
            ),
          )
        else ...[
          for (final (title, plugins) in [('待审更新', data.pending), ('已安装', data.installed)])
            MangaBrowseSection<MangaInstalledPluginSummary>(
              key: ValueKey(title),
              title: title,
              items: plugins,
              indent: CampusGap.large,
              keyOf: (plugin) => ValueKey(plugin.id),
              row: (plugin) => _plugin(plugin, data.upgrades[plugin.id]),
            ),
          MangaBrowseSection<_Offer>(
            title: '可安装',
            items: data.available,
            indent: CampusGap.large,
            keyOf: (offer) => ValueKey((offer.repoId, offer.plugin.id)),
            row: (offer) => _row(
              offer.plugin.name, offer.plugin.version.toString(), '可安装', () => _details(offer: offer),
            ),
          ),
          MangaBrowseSection<MangaExtensionRepoSummary?>(
            title: '签名仓库',
            items: [...data.repos, null],
            keyOf: (repo) => ValueKey(repo?.id),
            row: (repo) => repo == null
                ? MangaSettingRow(label: '添加签名仓库', icon: CampusIcons.add, onTap: _details)
                : MangaSettingRow(
                    label: repo.name ?? repo.url.host,
                    icon: repo.official ? CampusIcons.privacy : CampusIcons.lock,
                    subtitle: [
                      repo.official ? '官方' : '第三方',
                      'v${repo.version}',
                      if (repo.signingKey?.fingerprint case final fp?) '指纹 ${fp.substring(0, 4)}…${fp.substring(60)}',
                    ].join(' · '),
                    onTap: () => _repoDetails(repo),
                    trailing: IconButton(
                      tooltip: '刷新仓库',
                      onPressed: () => _refresh(repo),
                      icon: _changing == repo ? const CampusLoader(size: 20) : const CampusIcon(CampusIcons.sync),
                    ),
                  ),
          ),
        ],
        const CampusScrollTail(),
      ],
    );
  }

  @override
  Widget build(BuildContext context) => FutureBuilder<_Catalog>(
    future: _catalog,
    builder: (context, snapshot) {
      if (snapshot.hasError) return CampusLoadError(message: '读取扩展失败', onRetry: _reload);
      final data = snapshot.data;
      if (data == null) return const CampusLoading(label: '读取中');
      // 重读权限期间保留位置，旧快照中的审批入口不可用。
      return IgnorePointer(
        ignoring: _changing != null || snapshot.connectionState != ConnectionState.done,
        child: _content(data),
      );
    },
  );
}

String _repoError(Object error, String fallback) {
  if (error is MangaRemoteException && MangaRepoErrors.all.contains(error)) return error.message;
  return mangaRemoteError(error, fallback);
}

Future<bool> _confirmRepo(BuildContext context, Uri url) => showCampusConfirm(
  context,
  title: '刷新签名仓库？',
  // 长文案：确认目标、直连和目录吊销的影响。
  message: '将直接访问 ${url.host} 并校验签名。已吊销的扩展会停用，未完成的下载会取消。',
  action: '同意连接',
);

Future<bool> _confirmRepoTrust(BuildContext context, MangaExtensionRepoPreview preview) async =>
    await showCampusDialog<bool>(
      context: context,
      builder: (dialog) => CampusGlassDialog(
        title: Text(preview.official ? '添加官方扩展仓库？' : '信任第三方扩展仓库？'),
        scrollable: true,
        content: _RepoIdentity(
          name: preview.name,
          url: preview.url,
          version: preview.version,
          pluginCount: preview.pluginCount,
          signer: preview.signingKey,
          official: preview.official,
          preview: true,
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(dialog, false), child: const Text('取消')),
          FilledButton(
            onPressed: () => Navigator.pop(dialog, true),
            child: Text(preview.official ? '同意并添加' : '信任并添加'),
          ),
        ],
      ),
    ) == true;

class _RepoIdentity extends StatelessWidget {
  const _RepoIdentity({
    required this.name,
    required this.url,
    required this.version,
    required this.pluginCount,
    required this.signer,
    required this.official,
    required this.preview,
  });

  final String? name;
  final Uri url;
  final int version;
  final int? pluginCount;
  final MangaRepoSigningKey? signer;
  final bool official;
  final bool preview;

  @override
  Widget build(BuildContext context) {
    final palette = CampusPalette.of(context);
    final text = Theme.of(context).textTheme;
    final status = official ? palette.onSurfaceVariant : palette.attentionText;
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.start,
      spacing: CampusGap.small,
      children: [
        Wrap(
          crossAxisAlignment: WrapCrossAlignment.center,
          spacing: CampusGap.small,
          runSpacing: CampusGap.tight,
          children: [
            DecoratedBox(
              decoration: ShapeDecoration(color: status.withValues(alpha: .08), shape: const StadiumBorder()),
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: CampusGap.small, vertical: CampusGap.tight),
                child: Text(official ? '官方签名' : preview ? '第三方仓库' : '第三方已固定公钥', style: TextStyle(color: status)),
              ),
            ),
            if (!official && preview) Text('非官方审核', style: TextStyle(color: status)),
          ],
        ),
        Text(name ?? url.host, style: text.titleMedium),
        SelectableText(url.toString(), textDirection: TextDirection.ltr, style: text.bodyMedium),
        Wrap(
          spacing: CampusGap.medium,
          runSpacing: CampusGap.tight,
          children: [
            Text('目录版本 v$version'),
            Text(pluginCount == null ? '扩展数量未知' : '包含 $pluginCount 个扩展'),
          ],
        ),
        if (signer case final key?) ...[
          Text('密钥 ID  ${key.keyId}'),
          const Divider(height: CampusGap.medium),
          Text('Ed25519 公钥指纹（SHA-256）', style: text.titleSmall),
          SelectableText(
            key.formattedFingerprint,
            textDirection: TextDirection.ltr,
            style: const TextStyle(fontFamily: 'monospace', fontSize: CampusFontSize.body),
          ),
          if (preview && !official) const BalancedText('请通过其他渠道向维护者核对指纹。添加后将固定此公钥。'),
        ] else
          const Text('刷新仓库后可查看签名公钥'),
        if (preview) const BalancedText('已吊销的扩展会停用，未完成的下载会取消。'),
      ],
    );
  }
}

enum _RepoAction { refresh, remove }

class _RepoDetailSheet extends StatelessWidget {
  const _RepoDetailSheet(this.repo);

  final MangaExtensionRepoSummary repo;

  Future<void> _copy(BuildContext context, MangaRepoSigningKey key) async {
    try {
      await Clipboard.setData(ClipboardData(text: key.formattedFingerprint));
      if (context.mounted) showCampusToast(context, '已复制公钥指纹');
    } catch (error, stack) {
      if (context.mounted) showMangaError(context, error, stack, message: '复制公钥指纹失败');
    }
  }

  Future<void> _confirm(BuildContext context, _RepoAction action) async {
    final ok = action == _RepoAction.refresh
        ? await _confirmRepo(context, repo.url)
        : await showCampusConfirm(
            context,
            title: '移除仓库？',
            message: '${repo.url.host}\n移除后不再接收此仓库更新，已安装扩展仍保留并可随时卸载。',
            action: '移除',
            destructive: true,
          );
    if (ok && context.mounted && ModalRoute.isCurrentOf(context) == true) Navigator.pop(context, action);
  }

  @override
  Widget build(BuildContext context) {
    final key = repo.signingKey ?? repo.verifiedSigner;
    final danger = CampusPalette.of(context).danger;
    return MangaSheet(
      title: '仓库详情',
      child: SingleChildScrollView(
        padding: const EdgeInsets.fromLTRB(CampusGap.large, 0, CampusGap.large, CampusGap.large),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          spacing: CampusGap.small,
          children: [
            _RepoIdentity(
              name: repo.name,
              url: repo.url,
              version: repo.version,
              pluginCount: repo.verifiedSigner == null ? null : repo.plugins.length,
              signer: key,
              official: repo.official,
              preview: false,
            ),
            if (key != null) mangaAction('复制指纹', CampusIcons.copy, () => _copy(context, key)),
            mangaAction('刷新仓库', CampusIcons.sync, () => _confirm(context, _RepoAction.refresh)),
            TextButton.icon(
              style: TextButton.styleFrom(foregroundColor: danger, iconColor: danger),
              onPressed: () => _confirm(context, _RepoAction.remove),
              icon: const CampusIcon(CampusIcons.delete),
              label: const Text('移除仓库'),
            ),
          ],
        ),
      ),
    );
  }
}

class _ExtensionSheet extends StatefulWidget {
  const _ExtensionSheet({
    required this.service,
    required this.runtime,
    required this.onChanged,
    this.installed,
    this.offer,
  });

  final VoidCallback onChanged;

  final MangaService service;
  final ToolboxRuntime runtime;
  final MangaInstalledPluginSummary? installed;
  final _Offer? offer;

  @override
  State<_ExtensionSheet> createState() => _ExtensionSheetState();
}

class _ExtensionSheetState extends State<_ExtensionSheet> {
  Object? _busy;
  bool get _ready => _busy == null;
  String _address = '';
  String _fingerprint = '';
  final _sessions = <String, Future<bool>>{};

  Future<void> _run(Object target, Future<void> Function() action, {String? success}) async {
    if (!_ready) return;
    final service = widget.service;
    final changed = widget.onChanged;
    setState(() => _busy = target);
    try {
      await action();
      service.refresh();
      changed();
      if (!mounted || ModalRoute.isCurrentOf(context) != true) return;
      Navigator.pop(context);
      if (success != null) showCampusToast(context, success);
    } catch (error, stack) {
      if (mounted) showMangaError(context, error, stack, message: _repoError(error, '扩展操作失败'));
    } finally {
      if (mounted) setState(() => _busy = null);
    }
  }

  Future<void> _addRepo() async {
    if (!_ready) return;
    FocusScope.of(context).unfocus();
    final address = _address.trim();
    try {
      mangaHttpsOrigin(address);
    } on MangaRemoteException {
      showCampusToast(context, '请填写不含凭据或查询参数的公网 HTTPS 地址');
      return;
    }
    // 仓库按完整地址绑定，不能用图源地址去掉尾斜杠后的路径。
    final url = Uri.parse(address);
    final workspace = widget.service.workspace;
    final expected = _fingerprint.trim();
    final MangaExtensionRepoPreview preview;
    setState(() => _busy = 'inspect');
    try {
      preview = await workspace.inspectExtensionRepo(url, expectedFingerprint: expected.isEmpty ? null : expected);
    } catch (error, stack) {
      if (mounted) showMangaError(context, error, stack, message: _repoError(error, '检查仓库失败'));
      return;
    } finally {
      if (mounted) setState(() => _busy = null);
    }
    if (!mounted || ModalRoute.isCurrentOf(context) != true) return;
    if (!await _confirmRepoTrust(context, preview) || !mounted || ModalRoute.isCurrentOf(context) != true) return;
    await _run(
      'add',
      () => workspace.addExtensionRepo(url, consent: true, pinnedKey: preview.official ? null : preview.signingKey),
      success: '已添加仓库',
    );
  }

  Future<void> _install(_Offer offer, bool installed) async {
    final plugin = offer.plugin;
    final ok = await showCampusConfirm(
      context,
      title: '${installed ? "更新" : "安装"}「${plugin.name}」？',
      message: [
        '从 ${plugin.url.host} 下载 ${plugin.version} 版并验证。',
        if (installed) '切换版本会取消未完成的下载。新增权限需另行确认。' else '安装后需手动启用。',
      ].join('\n'),
      action: installed ? '更新扩展' : '安装扩展',
    );
    if (!mounted || !ok) return;
    await _run(
      plugin,
      () => widget.service.workspace.installPlugin(offer.repoId, plugin.id, expectedVersion: plugin.version),
      success: installed ? '已下载更新' : '已安装扩展',
    );
  }

  Future<void> _permission(MangaInstalledPluginSummary plugin, {required bool upgrade}) async {
    final manifest = upgrade ? plugin.pendingUpgrade! : plugin.manifest;
    final scope = upgrade ? plugin.pendingExpandedScope! : manifest.scope;
    final ok = await showCampusConfirm(
      context,
      title: upgrade ? '批准新增权限？' : '启用扩展？',
      message: [
        '${manifest.name} ${manifest.version}',
        '图源可收到搜索词和阅读、下载请求。',
        if (upgrade) '切换版本会取消未完成的下载。',
        ...scope.entries,
      ].join('\n'),
      action: upgrade ? '批准升级' : '同意启用',
    );
    if (!mounted || !ok) return;
    final workspace = widget.service.workspace;
    await _run(
      manifest,
      () => upgrade
          ? workspace.approvePluginUpgrade(plugin.id, expectedVersion: manifest.version)
          : workspace.setPluginEnabled(plugin.id, true, expectedVersion: manifest.version),
    );
  }

  Future<void> _disable(MangaInstalledPluginSummary plugin, {bool uninstall = false}) async {
    final ok = await showCampusConfirm(
      context,
      title: '${uninstall ? "卸载" : "停用"}「${plugin.corrupted ? plugin.id : plugin.manifest.name}」？',
      message: uninstall ? '清除扩展及其偏好和凭据，取消未完成的下载。书架和离线章节保留。' : '该扩展未完成的下载会取消。',
      action: uninstall ? '卸载' : '停用',
      destructive: true,
    );
    if (!mounted || !ok) return;
    final service = widget.service;
    final workspace = service.workspace;
    await _run(uninstall ? 'uninstall' : plugin.manifest, () async {
      if (uninstall) {
        await workspace.uninstallPlugin(plugin.id);
      } else {
        await workspace.setPluginEnabled(plugin.id, false, expectedVersion: plugin.manifest.version);
      }
      for (final source in plugin.manifest.sources) {
        service.setNeedsVerification(source.instanceId, false);
      }
    });
  }

  Future<void> _edit(MangaPluginSourceDef source, MangaPluginVersion version) async {
    if (!_ready) return;
    final workspace = widget.service.workspace;
    final display = widget.runtime.displayOrientation;
    final owner = Object();
    setState(() => _busy = source);
    try {
      final prefs = await workspace.sourcePreferences(source.instanceId);
      final current = (await workspace.installedPlugins()).where((p) => p.id == source.pluginId).firstOrNull;
      if (current == null || current.revoked || current.corrupted || current.manifest.version != version) {
        if (mounted && ModalRoute.isCurrentOf(context) == true) {
          showCampusToast(context, '扩展已变化，请重新核对偏好');
          widget.onChanged();
          Navigator.pop(context);
        }
        return;
      }
      if (!mounted || ModalRoute.of(context)?.isCurrent != true) return;
      await display?.setPrivacyCaptureSuppressed(owner, true);
      try {
        if (!mounted || ModalRoute.of(context)?.isCurrent != true) return;
        final result = await showMangaSourceForm(context, source.name, source.preferences, prefs);
        if (result == null || !mounted || ModalRoute.of(context)?.isCurrent != true) return;
        if (mapEquals(prefs, result)) return;
        await workspace.saveSourcePreferences(source.instanceId, result, expectedVersion: version);
        if (mounted) showCampusToast(context, '图源偏好已保存');
      } finally {
        await display?.setPrivacyCaptureSuppressed(owner, false);
      }
    } catch (error, stack) {
      if (mounted) showMangaError(context, error, stack, message: mangaRemoteError(error, '图源偏好不可用'));
    } finally {
      if (mounted) setState(() => _busy = null);
    }
  }

  Future<void> _rollback(MangaInstalledPluginSummary plugin) async {
    final ok = await showCampusConfirm(
      context,
      title: '回退至 ${plugin.previousVersion}？',
      message: '回退会取消未完成的下载。',
      action: '回退',
      destructive: true,
    );
    if (!ok || !mounted) return;
    await _run('rollback', () => widget.service.workspace.rollbackPlugin(plugin.id), success: '已回退扩展');
  }

  Future<void> _clear(String id) async {
    if (!_ready) return;
    setState(() => _busy = id);
    try {
      await clearMangaSession(context, widget.service, id);
    } finally {
      if (mounted) {
        setState(() {
          _sessions.remove(id);
          _busy = null;
        });
      }
    }
  }

  Widget _source(MangaPluginSourceDef source, MangaInstalledPluginSummary plugin) {
    final id = source.instanceId;
    final service = widget.service;
    final verify = plugin.enabled && service.challengeBridge != null && service.needsVerification(id);
    final palette = CampusPalette.of(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Divider(height: CampusGap.medium, color: palette.outlineSubtle),
        Row(
          children: [
            Expanded(child: Text('${source.name}（${mangaRatingLabel(source.rating)}）')),
            if (source.preferences.isNotEmpty)
              IconButton(
                tooltip: '图源偏好',
                onPressed: () => _edit(source, plugin.manifest.version),
                icon: _busy == source ? const CampusLoader(size: 20) : const CampusIcon(CampusIcons.settings),
              ),
          ],
        ),
        if (verify)
          mangaAction('进行验证', CampusIcons.shieldAlert, () => Navigator.pop(context, source)),
        FutureBuilder<bool>(
          future: _sessions.putIfAbsent(id, () => readMangaData(() => service.workspace.hasSourceSession(id))),
          builder: (context, snapshot) {
            if (snapshot.hasError) {
              return CampusLoadError(
                message: '读取验证会话失败',
                onRetry: () => setState(() {
                  _sessions.remove(id);
                }),
              );
            }
            if (snapshot.data != true) return const SizedBox.shrink();
            return Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Text('已保存验证会话', style: TextStyle(color: palette.onSurfaceVariant)),
                mangaAction('清除验证会话', CampusIcons.erase, () => _clear(id), busy: _busy == id),
              ],
            );
          },
        ),
      ],
    );
  }

  List<Widget> _plugin(MangaInstalledPluginSummary plugin) {
    final manifest = plugin.manifest;
    return [
      if (plugin.corrupted)
        const Text('扩展损坏，请卸载后重装')
      else ...[
        Text('${plugin.bundled ? "内置 " : ""}${manifest.version}  ${manifest.license}'),
        if (plugin.revoked)
          const Text('已吊销，无法启用')
        else ...[
          CampusSwitchTile(
            contentPadding: EdgeInsets.zero,
            title: const Text('启用扩展'),
            leading: _busy == manifest ? const CampusLoader(size: 20) : null,
            value: plugin.enabled,
            onChanged: (value) => value ? _permission(plugin, upgrade: false) : _disable(plugin),
          ),
          for (final source in manifest.sources) _source(source, plugin),
        ],
        if (plugin.pendingUpgrade case final pending?)
          mangaAction(
            '审核 ${pending.version} 新增权限',
            CampusIcons.privacy,
            plugin.pendingExpandedScope != null ? () => _permission(plugin, upgrade: true) : null,
            primary: true,
            busy: _busy == pending,
          ),
        if (plugin.previousVersion case final previous?)
          mangaAction('回退至 $previous', CampusIcons.restore, () => _rollback(plugin), busy: _busy == 'rollback'),
      ],
      if (!plugin.bundled)
        TextButton.icon(
          style: TextButton.styleFrom(
            foregroundColor: CampusPalette.of(context).danger,
            iconColor: CampusPalette.of(context).danger,
          ),
          onPressed: () => _disable(plugin, uninstall: true),
          icon: _busy == 'uninstall' ? const CampusLoader(size: 20) : const CampusIcon(CampusIcons.delete),
          label: const Text('卸载扩展'),
        ),
    ];
  }

  @override
  Widget build(BuildContext context) {
    final plugin = widget.installed;
    final offer = widget.offer;
    final title = plugin?.corrupted == true
        ? plugin!.id
        : plugin?.manifest.name ?? offer?.plugin.name ?? '添加签名仓库';
    return PopScope<MangaPluginSourceDef>(
      canPop: _ready,
      child: MangaSheet(
        title: title,
        child: SingleChildScrollView(
          padding: const EdgeInsets.fromLTRB(CampusGap.large, 0, CampusGap.large, CampusGap.large),
          child: IgnorePointer(
            ignoring: !_ready,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                if (plugin == null && offer == null) ...[
                  SizedBox(height: campusFieldGap(context)),
                  TextField(
                    keyboardType: TextInputType.url,
                    autocorrect: false,
                    enableSuggestions: false,
                    textInputAction: TextInputAction.next,
                    decoration: const InputDecoration(labelText: '仓库地址', hintText: 'https://example.com/catalog.json'),
                    onChanged: (value) => _address = value,
                  ),
                  SizedBox(height: campusFieldGap(context)),
                  TextField(
                    autocorrect: false,
                    enableSuggestions: false,
                    decoration: const InputDecoration(labelText: '公钥指纹（可选）', hintText: '64 位 SHA-256 十六进制'),
                    onChanged: (value) => _fingerprint = value,
                    onSubmitted: (_) => _addRepo(),
                  ),
                  const SizedBox(height: CampusGap.medium),
                  const Text('检查时会直接访问仓库地址并验证签名。'),
                  const SizedBox(height: CampusGap.small),
                  mangaAction(
                    _busy == 'add' ? '添加仓库' : '检查仓库',
                    CampusIcons.privacy,
                    _addRepo,
                    primary: true,
                    busy: !_ready,
                  ),
                ],
                if (offer != null) ...[
                  Text('${offer.plugin.version}  ${offer.plugin.url.host}'),
                  mangaAction(
                    plugin == null ? '安装' : '更新',
                    CampusIcons.download,
                    () => _install(offer, plugin != null),
                    primary: plugin?.pendingUpgrade == null,
                    busy: _busy == offer.plugin,
                  ),
                ],
                if (plugin != null) ..._plugin(plugin),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
