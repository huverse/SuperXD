import 'package:flutter/foundation.dart' show mapEquals;
import 'package:flutter/material.dart';

import 'package:superxd/domain/manga_plugin_models.dart';
import 'package:superxd/theme/campus_glass_controls.dart';
import 'package:superxd/theme/campus_glass_menu.dart';
import 'package:superxd/theme/campus_icons.dart';
import 'package:superxd/theme/campus_loading.dart';
import 'package:superxd/theme/campus_surface.dart';
import 'package:superxd/theme/campus_theme.dart';
import 'package:superxd/theme/campus_tokens.dart';
import 'package:superxd/theme/campus_transitions.dart';
import 'package:superxd/theme/scroll_edge_fade.dart';
import 'package:superxd/toolbox/manga/manga_service.dart';
import 'package:superxd/toolbox/manga/manga_ui.dart';
import 'package:superxd/toolbox/toolbox_runtime.dart';

class MangaExtensionsPage extends StatefulWidget {
  const MangaExtensionsPage({super.key, required this.runtime, required this.service});

  final ToolboxRuntime runtime;
  final MangaService service;

  @override
  State<MangaExtensionsPage> createState() => _MangaExtensionsPageState();
}

typedef _Catalog = ({
  MangaUpdatePreferences settings,
  List<MangaInstalledPluginSummary> plugins,
  List<MangaExtensionRepoSummary> repos,
});

class _MangaExtensionsPageState extends State<MangaExtensionsPage> {
  late Future<_Catalog> _catalog = _load();
  Object? _busy;
  bool get _ready => _busy == null;
  final _address = TextEditingController();
  final _expanded = <String>{};

  @override
  void dispose() {
    _address.dispose();
    super.dispose();
  }

  Future<_Catalog> _load() => readMangaData(() async {
    final workspace = widget.service.workspace;
    return (
      settings: await workspace.updatePreferences(),
      plugins: await workspace.installedPlugins(),
      repos: await workspace.extensionRepos(),
    );
  });

  void _reload() => setState(() {
    _catalog = _load();
  });

  Future<void> _run(Object target, Future<void> Function() action, {String? success}) async {
    if (!_ready) return;
    setState(() => _busy = target);
    try {
      await action();
      if (!mounted) return;
      widget.service.refresh();
      if (success != null) showCampusToast(context, success);
    } catch (error, stack) {
      if (mounted) showMangaError(context, error, stack, message: mangaRemoteError(error, '扩展操作失败'));
    } finally {
      _busy = null;
      if (mounted) _reload();
    }
  }

  Future<void> _refresh([MangaExtensionRepoSummary? repo]) async {
    FocusScope.of(context).unfocus();
    final url = repo?.url ?? Uri.tryParse(_address.text.trim());
    if (url == null ||
        !url.isScheme('https') ||
        url.host.isEmpty ||
        url.userInfo.isNotEmpty ||
        url.hasQuery ||
        url.hasFragment ||
        url.toString().length > 2048) {
      showCampusToast(context, '请填写不含凭据或查询参数的 HTTPS 地址');
      return;
    }
    final ok = await showCampusConfirm(
      context,
      title: repo == null ? '添加签名仓库？' : '刷新签名仓库？',
      // 长文案：确认目标、直连和目录吊销的影响。
      message: '将直接访问 ${url.host} 并校验签名。已吊销的扩展会停用，未完成的下载会取消。',
      action: '同意连接',
    );
    if (!mounted || !ok) return;
    await _run(repo ?? _address, () async {
      final workspace = widget.service.workspace;
      if (repo == null) {
        await workspace.addExtensionRepo(url, consent: true);
        if (mounted) _address.clear();
      } else {
        await workspace.refreshExtensionRepo(repo.id);
      }
    }, success: '仓库已刷新');
  }

  Future<void> _install(MangaExtensionRepoSummary repo, MangaCatalogPlugin plugin, bool installed) async {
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
      () => widget.service.workspace.installPlugin(repo.id, plugin.id, expectedVersion: plugin.version),
      success: '请在已安装扩展中查看',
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
      plugin,
      () => upgrade
          ? workspace.approvePluginUpgrade(plugin.id, expectedVersion: manifest.version)
          : workspace.setPluginEnabled(plugin.id, true, expectedVersion: manifest.version),
    );
  }

  Future<void> _disable(MangaInstalledPluginSummary plugin, {BuildContext? anchor}) async {
    final uninstall = anchor != null;
    if (uninstall) {
      final remove = await showCampusMenu<bool>(
        anchor,
        items: const [CampusMenuItem(value: true, label: '卸载扩展', icon: CampusIcons.delete, destructive: true)],
      );
      if (!mounted || remove != true) return;
    }
    final ok = await showCampusConfirm(
      context,
      title: '${uninstall ? "卸载" : "停用"}「${plugin.corrupted ? plugin.id : plugin.manifest.name}」？',
      message: uninstall ? '清除扩展及其偏好和凭据，取消未完成的下载。书架和离线章节保留。' : '该扩展未完成的下载会取消。',
      action: uninstall ? '卸载' : '停用',
      destructive: true,
    );
    if (!mounted || !ok) return;
    final workspace = widget.service.workspace;
    await _run(
      plugin,
      () => uninstall
          ? workspace.uninstallPlugin(plugin.id)
          : workspace.setPluginEnabled(plugin.id, false, expectedVersion: plugin.manifest.version),
    );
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
      if (current == null || current.corrupted || current.manifest.version != version) {
        if (mounted) {
          showCampusToast(context, '扩展已变化，请重新核对偏好');
          _reload();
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

  Widget _button(String label, IconData icon, Object target, VoidCallback action) => IconButton(
    tooltip: label,
    icon: _busy == target ? const CampusLoader(size: 20) : CampusIcon(icon),
    onPressed: _ready ? action : null,
  );

  Widget _plugin(MangaInstalledPluginSummary plugin) {
    final manifest = plugin.manifest;
    final previous = plugin.previousVersion;
    return CampusSurface(
      key: ValueKey(plugin.id),
      margin: const EdgeInsets.only(top: CampusGap.medium),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Expanded(child: Text(plugin.corrupted ? plugin.id : manifest.name, style: Theme.of(context).textTheme.titleMedium)),
              if (_busy == plugin) const CampusLoader(size: 20),
              if (!plugin.bundled)
                Builder(
                  builder: (anchor) => IconButton(
                    tooltip: '扩展操作',
                    icon: const CampusIcon(CampusIcons.manage),
                    onPressed: _ready ? () => _disable(plugin, anchor: anchor) : null,
                  ),
                ),
            ],
          ),
          if (!plugin.corrupted) Text('${plugin.bundled ? "内置 " : ""}${manifest.version}  ${manifest.license}'),
          if (plugin.corrupted)
            const Text('扩展损坏，请卸载后重装')
          else if (plugin.revoked)
            const Text('已吊销，无法启用')
          else
            IgnorePointer(
              ignoring: !_ready,
              child: CampusSwitchTile(
                contentPadding: EdgeInsets.zero,
                title: const Text('启用扩展'),
                value: plugin.enabled,
                onChanged: (value) => value ? _permission(plugin, upgrade: false) : _disable(plugin),
              ),
            ),
          if (!plugin.revoked)
            for (final source in manifest.sources)
              Row(
                children: [
                  Expanded(child: Text('${source.name}（${mangaRatingLabel(source.rating)}）')),
                  if (source.preferences.isNotEmpty)
                    _button('图源偏好', CampusIcons.settings, source, () => _edit(source, manifest.version)),
                ],
              ),
          if (plugin.pendingUpgrade case final pending?)
            mangaAction(
              '审核 ${pending.version} 新增权限',
              CampusIcons.privacy,
              _ready && plugin.pendingExpandedScope != null ? () => _permission(plugin, upgrade: true) : null,
              primary: true,
            ),
          if (previous != null) ...[
            const Text('回退会取消未完成的下载'),
            mangaAction(
              '回退至 $previous',
              CampusIcons.restore,
              _ready ? () => _run(plugin, () => widget.service.workspace.rollbackPlugin(plugin.id), success: '已回退扩展') : null,
            ),
          ],
        ],
      ),
    );
  }

  Widget _repo(MangaExtensionRepoSummary repo) => CampusSurface(
    key: ValueKey(repo.id),
    margin: const EdgeInsets.only(top: CampusGap.medium),
    child: Row(
      children: [
        Expanded(child: Text('${repo.url.host}\n目录版本 ${repo.version}')),
        _button('刷新仓库', CampusIcons.sync, repo, () => _refresh(repo)),
        if (repo.plugins.isNotEmpty)
          IconButton(
            tooltip: '仓库扩展',
            icon: CampusIcon(_expanded.contains(repo.id) ? CampusIcons.collapse : CampusIcons.expand),
            onPressed: () => setState(() {
              if (!_expanded.remove(repo.id)) _expanded.add(repo.id);
            }),
          ),
      ],
    ),
  );

  Widget _offer(MangaExtensionRepoSummary repo, MangaCatalogPlugin plugin, MangaInstalledPluginSummary? installed) {
    final current = installed != null && plugin.version.compareTo(installed.manifest.version) <= 0;
    final pending = installed?.pendingUpgrade?.version == plugin.version;
    return CampusSurface(
      margin: const EdgeInsets.only(top: CampusGap.small),
      child: Row(
        children: [
          Expanded(child: Text('${plugin.name}\n${plugin.version}')),
          if (installed?.corrupted == true)
            const Text('扩展损坏')
          else if (current || pending)
            Text(pending ? '待审核' : '已安装')
          else
            mangaAction(
              installed == null ? '安装' : '更新',
              CampusIcons.download,
              _ready ? () => _install(repo, plugin, installed != null) : null,
              busy: _busy == plugin,
            ),
        ],
      ),
    );
  }

  Widget _content(_Catalog data) {
    final installed = {for (final p in data.plugins) p.id: p};
    return CustomScrollView(
      slivers: [
        SliverPadding(
          padding: const EdgeInsets.all(CampusGap.large),
          sliver: SliverList.list(
            children: [
              mangaRatingField(
                context,
                data.settings.maxContentRating,
                !_ready
                    ? null
                    : (value) => _run(
                        data.settings,
                        () => widget.service.workspace.saveUpdatePreferences(data.settings.copyWith(maxContentRating: value)),
                      ),
              ),
              if (_busy == data.settings) const CampusLoading(label: '保存中', inline: true),
              const SizedBox(height: CampusGap.large),
              Text('已安装扩展', style: Theme.of(context).textTheme.titleMedium),
              for (final plugin in data.plugins) _plugin(plugin),
              const SizedBox(height: CampusGap.section),
              Text('签名仓库', style: Theme.of(context).textTheme.titleMedium),
              SizedBox(height: campusFieldGap(context)),
              Row(
                children: [
                  Expanded(
                    child: TextField(
                      controller: _address,
                      enabled: _ready,
                      keyboardType: TextInputType.url,
                      autocorrect: false,
                      enableSuggestions: false,
                      decoration: const InputDecoration(labelText: 'HTTPS 目录地址'),
                      onSubmitted: (_) => _refresh(),
                    ),
                  ),
                  _button('添加仓库', CampusIcons.add, _address, _refresh),
                ],
              ),
            ],
          ),
        ),
        for (final repo in data.repos)
          SliverPadding(
            padding: const EdgeInsets.symmetric(horizontal: CampusGap.large),
            sliver: SliverList.builder(
              itemCount: 1 + (_expanded.contains(repo.id) ? repo.plugins.length : 0),
              itemBuilder: (_, index) {
                if (index == 0) return _repo(repo);
                final plugin = repo.plugins[index - 1];
                return _offer(repo, plugin, installed[plugin.id]);
              },
            ),
          ),
        const CampusScrollTail(),
      ],
    );
  }

  @override
  Widget build(BuildContext context) =>
      MangaToolPage(title: '扩展图源', future: _catalog, retry: _reload, saving: !_ready, content: _content);
}
