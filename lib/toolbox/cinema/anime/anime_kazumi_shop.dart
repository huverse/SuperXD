import 'dart:async';

import 'package:flutter/material.dart';

import 'package:superxd/domain/anime_catalog.dart';
import 'package:superxd/domain/anime_kazumi_rule.dart';
import 'package:superxd/domain/campus_clock.dart';
import 'package:superxd/domain/campus_log.dart';
import 'package:superxd/theme/campus_glass_button.dart';
import 'package:superxd/theme/campus_glass_controls.dart';
import 'package:superxd/theme/campus_icons.dart';
import 'package:superxd/theme/campus_loading.dart';
import 'package:superxd/theme/campus_palette.dart';
import 'package:superxd/theme/campus_search_field.dart';
import 'package:superxd/theme/campus_theme.dart';
import 'package:superxd/theme/campus_tokens.dart';
import 'package:superxd/theme/campus_transitions.dart';
import 'package:superxd/theme/campus_typesetting.dart';
import 'package:superxd/theme/dot_separated_text.dart';
import 'package:superxd/theme/scroll_edge_fade.dart';
import 'package:superxd/toolbox/cinema/anime/anime_extensions_port.dart';
import 'package:superxd/toolbox/cinema/anime/anime_service.dart';
import 'package:superxd/toolbox/cinema/anime/anime_ui_kit.dart';

export 'package:superxd/domain/anime_kazumi_rule.dart' show AnimeKazumiOffer;

/// 按打开目录时的地址下载，避免其他入口修改偏好时把请求转给另一家仓库。
abstract interface class AnimeKazumiShopPort {
  String get kazumiRepository;
  Future<void> saveKazumiRepository(String raw);
  Future<List<AnimeKazumiOffer>> kazumiIndex(String repository, Future<void> cancel);
  Future<String> kazumiRule(String repository, String name, String version, Future<void> cancel);
}

/// Kazumi 使用任意段数的点分版本。短版本末尾补零，非数字版本按标识是否变化判断。
bool _newer(String current, String offered) {
  if (current == offered) return false;
  final local = current.split('.');
  final remote = offered.split('.');
  for (var i = 0; i < local.length || i < remote.length; i++) {
    final before = i < local.length ? int.tryParse(local[i]) : 0;
    final next = i < remote.length ? int.tryParse(remote[i]) : 0;
    if (before == null || next == null) return true;
    if (next != before) return next > before;
  }
  return false;
}

enum _Filter { all, installed, updates }

class AnimeKazumiShop extends StatefulWidget {
  const AnimeKazumiShop({super.key, required this.service});

  final AnimeService service;

  @override
  State<AnimeKazumiShop> createState() => _AnimeKazumiShopState();
}

class _AnimeKazumiShopState extends State<AnimeKazumiShop> {
  late final _generation = widget.service.dataGeneration;
  late final _extensions = widget.service.ports.extensions!;
  late final _shop = _extensions as AnimeKazumiShopPort;
  final _search = TextEditingController();
  final _pending = <String>{};
  final _failed = <String>{};
  final _updated = <String>{};
  final _incompatible = <String>{};
  Completer<void>? _cancel;
  String _repository = '';
  String? _loadError;
  List<AnimeKazumiOffer> _offers = const [];
  Map<String, AnimeExtensionItem> _local = const {};
  _Filter _filter = _Filter.all;
  bool _sortByName = false;
  int _total = 0, _done = 0;

  bool get _current => mounted && widget.service.dataGeneration == _generation;
  bool get _busy => _cancel != null;
  bool get _active => _current && _cancel?.isCompleted == false;

  AnimeExtensionItem? _installed(AnimeKazumiOffer offer) => _local[offer.name.toLowerCase()];
  bool _updatable(AnimeKazumiOffer offer) {
    final version = _installed(offer)?.rule?.version;
    return version != null && !_incompatible.contains(offer.name) && _newer(version, offer.version);
  }

  @override
  void initState() {
    super.initState();
    _search.addListener(_filterChanged);
    unawaited(_load());
  }

  void _filterChanged() => setState(() {});

  void _stop() {
    if (_cancel case final cancel? when !cancel.isCompleted) cancel.complete();
  }

  @override
  void dispose() {
    _stop();
    _search.dispose();
    super.dispose();
  }

  Future<void> _readInstalled() async {
    final rows = await _extensions.installedSources();
    _local = {
      for (final item in rows)
        if (item.isKazumi) item.name.trim().toLowerCase(): item,
    };
  }

  void _log(String action, Object error, StackTrace stack) =>
      campusLog('[AnimeKazumiShop] action=$action errorType=${error.runtimeType}\n$stack');

  Future<void> _load({bool report = false}) async {
    if (_busy || !_current) return;
    final cancel = Completer<void>();
    setState(() {
      _cancel = cancel;
      _loadError = null;
      _failed.clear();
      _incompatible.clear();
    });
    try {
      final repository = _shop.kazumiRepository;
      if (repository != _repository) {
        _repository = repository;
        _offers = const [];
        _filter = _Filter.all;
        _search.clear();
      }
      final offers = await _shop.kazumiIndex(repository, cancel.future);
      if (!_active) return;
      await _readInstalled();
      if (!_active) return;
      _offers = offers.toList();
      _sort();
      if (mounted && report) {
        final count = _offers.where(_updatable).length;
        showCampusToast(context, count == 0 ? '暂无规则更新' : '$count 条规则可更新');
      }
    } catch (error, stack) {
      if (!_active) return;
      _log('index', error, stack);
      _loadError = switch (error) {
        AnimeCatalogFailure(code: AnimeGatewayError.timeout) => '连接规则仓库超时',
        AnimeCatalogFailure() => error.message,
        _ => '读取规则目录失败',
      };
    } finally {
      if (mounted) {
        setState(() {
          if (cancel.isCompleted) _loadError = '已停止检查';
          _cancel = null;
        });
      }
    }
  }

  void _sort() {
    if (_offers.length < 2) return;
    _offers.sort((a, b) {
      if (!_sortByName) {
        final recent = (b.lastUpdate?.millisecondsSinceEpoch ?? 0).compareTo(a.lastUpdate?.millisecondsSinceEpoch ?? 0);
        if (recent != 0) return recent;
      }
      return a.name.toLowerCase().compareTo(b.name.toLowerCase());
    });
  }

  Future<void> _editRepository() async {
    if (_busy || !_current) return;
    final changed = await widget.service.pushSheet<bool>(context, (_) => _RepositorySheet(port: _shop));
    if (changed == true && _current) await _load();
  }

  // [人工决策-2026-12-24 17:20:00] 点安装或全部更新即导入。只取用户点选的规则，
  // 读失败逐条隔离，写入复用导入端的同名规则校验与原子登记。
  Future<void> _install(List<AnimeKazumiOffer> offers) async {
    if (offers.isEmpty || _busy || !_current) return;
    final cancel = Completer<void>();
    setState(() {
      _cancel = cancel;
      _total = offers.length;
      _done = 0;
      _failed.removeAll(offers.map((offer) => offer.name));
    });
    var failures = 0;
    try {
      // 一批最多 4 个文件，内存不随待更新数量增长。单文件与整批均受规则导入上限约束。
      for (var i = 0; i < offers.length && _active; i += 4) {
        final batch = offers.skip(i).take(4).toList();
        setState(() => _pending.addAll(batch.map((item) => item.name)));
        final files = await Future.wait(
          batch.map((offer) async {
            try {
              final raw = await _shop.kazumiRule(_repository, offer.name, offer.version, cancel.future);
              return (name: offer.name, raw: raw);
            } catch (error, stack) {
              if (_active) {
                if (failures == 0) _log('fetch', error, stack);
                if (error is UnsupportedError) {
                  _incompatible.add(offer.name);
                } else {
                  _failed.add(offer.name);
                }
                failures++;
              }
              return null;
            }
          }),
        );
        if (!_active) break;
        if (_repository != _shop.kazumiRepository) throw const AnimeSourceChanged();
        final ready = files.nonNulls;
        if (ready.isNotEmpty) {
          final names = ready.map((file) => file.name);
          final expected = AnimeSourceExpectation.rules(names, _local.values);
          final input = '[${ready.map((file) => file.raw).join(',')}]';
          await _extensions.importKazumi(input, expected: expected);
          _updated.addAll(names);
        }
        if (!mounted) return;
        setState(() {
          _done += batch.length;
          _pending.clear();
        });
      }
      if (mounted && _current) {
        final message = cancel.isCompleted
            ? '已停止，完成 ${_updated.length} 条'
            : offers.length == 1 && _incompatible.contains(offers.single.name)
            ? '请升级应用后再安装此规则'
            : failures > 0
            ? '完成 ${_updated.length} 条，失败 $failures 条'
            : offers.length > 1
            ? '已更新 ${_updated.length} 条规则'
            : _installed(offers.single) == null
            ? '规则已安装'
            : '规则已更新';
        showCampusToast(context, message);
      }
    } catch (error, stack) {
      _log('import', error, stack);
      if (mounted && _current) {
        showCampusToast(context, error is AnimeSourceChanged ? '规则或仓库已变化，请重新检查' : '规则写入失败，请检查已安装列表');
      }
    } finally {
      try {
        if (_current) await _readInstalled();
      } catch (error, stack) {
        _log('installed', error, stack);
        _offers = const [];
        _loadError = '读取已安装规则失败';
      }
      if (mounted) {
        setState(() {
          _cancel = null;
          _total = 0;
          _pending.clear();
          _updated.clear();
        });
      }
    }
  }

  Widget _header(List<AnimeKazumiOffer> updates) {
    final host = _repository.isEmpty ? 'Predidit/KazumiRules' : Uri.tryParse(_repository)?.host;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      spacing: CampusGap.small,
      children: [
        CampusSettingGroup(
          rows: [
            CampusSettingRow(
              title: host ?? '自定义仓库',
              icon: CampusIcons.web,
              subtitle: _repository.isEmpty ? '自动切换镜像' : '自定义仓库',
              onTap: _busy ? null : _editRepository,
            ),
          ],
        ),
        CampusSearchField(controller: _search, hint: '搜索规则或作者'),
        Wrap(
          spacing: CampusGap.small,
          runSpacing: CampusGap.tight,
          children: [
            for (final value in _Filter.values)
              CampusGlassChip(
                selected: _filter == value,
                onSelected: (_) => setState(() => _filter = value),
                label: switch (value) {
                  _Filter.all => '全部 ${_offers.length}',
                  _Filter.installed => '已安装 ${_offers.where((e) => _installed(e) != null).length}',
                  _Filter.updates => '可更新 ${updates.length}',
                },
              ),
          ],
        ),
        Wrap(
          spacing: CampusGap.small,
          runSpacing: CampusGap.small,
          children: [
            TextButton.icon(
              onPressed: () => setState(() {
                _sortByName = !_sortByName;
                _sort();
              }),
              icon: const CampusIcon(CampusIcons.arrange),
              label: Text(_sortByName ? '名称排序' : '最近更新'),
            ),
            if (_total > 1)
              FilledButton.tonalIcon(
                onPressed: _stop,
                icon: const CampusIcon(CampusIcons.stop),
                label: Text('停止 $_done / $_total'),
              )
            else if (updates.isNotEmpty)
              FilledButton.tonalIcon(
                onPressed: _busy ? null : () => _install(updates),
                icon: const CampusIcon(CampusIcons.download),
                label: const Text('全部更新'),
              ),
          ],
        ),
        if (_loadError case final message? when _offers.isNotEmpty) Text('$message，正在显示上次获取的规则'),
      ],
    );
  }

  Widget _row(AnimeKazumiOffer offer) {
    final local = _installed(offer);
    final update = _updatable(offer);
    final pending = _pending.contains(offer.name);
    final failed = _failed.contains(offer.name);
    final done = _updated.contains(offer.name);
    final details = [
      if (update && !done) 'v${local!.rule!.version} → v${offer.version}' else 'v${offer.version}',
      if (offer.author.isNotEmpty) offer.author,
      if (offer.lastUpdate case final at?) formatCampusDate(campusInstant(at)),
      if (offer.antiCrawlerEnabled) '可能需要验证',
      if (!offer.useNativePlayer) '网页播放器',
    ];
    final incompatible = _incompatible.contains(offer.name);
    final installed = done || local != null && !update;
    final subtitle = details.join(' · ');
    if (installed || incompatible) {
      return CampusSettingRow(
        key: ValueKey(offer.name),
        title: offer.name,
        subtitle: subtitle,
        status: incompatible ? '需要升级应用' : (local?.enabled == false ? '已停用' : '已安装'),
      );
    }
    final text = Theme.of(context).textTheme;
    // 按按钮和文字的实际宽度改排，窄屏时把安装钮移到说明下方。
    return Padding(
      key: ValueKey(offer.name),
      padding: const EdgeInsets.symmetric(horizontal: CampusGap.large, vertical: CampusGap.small),
      child: OverflowBar(
        alignment: MainAxisAlignment.spaceBetween,
        spacing: CampusGap.small,
        overflowAlignment: OverflowBarAlignment.start,
        overflowSpacing: CampusGap.tight,
        children: [
          Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            spacing: CampusGap.hairline,
            children: [
              BalancedText(offer.name, style: text.bodyLarge),
              DotSeparatedText(
                subtitle,
                style: text.bodyMedium?.copyWith(color: CampusPalette.of(context).onSurfaceVariant),
              ),
            ],
          ),
          FilledButton.tonalIcon(
            onPressed: pending && _total == 1
                ? _stop
                : _busy
                ? null
                : () => _install([offer]),
            icon: pending ? const CampusLoader(size: 18) : const CampusIcon(CampusIcons.download),
            label: Text(
              pending
                  ? _total == 1
                        ? '停止'
                        : '更新中'
                  : failed
                  ? '重试'
                  : update
                  ? '更新'
                  : '安装',
            ),
          ),
        ],
      ),
    );
  }

  Widget _empty() {
    if (_busy) return const Center(child: CampusLoader());
    if (_loadError case final message?) return CampusLoadError(message: message, onRetry: _load);
    if (_offers.isEmpty) return const CampusActivityEmpty(icon: CampusIcons.search, title: '仓库暂无规则');
    return CampusActivityEmpty(
      icon: CampusIcons.search,
      title: '没有匹配的规则',
      action: TextButton.icon(
        onPressed: () {
          setState(() => _filter = _Filter.all);
          _search.clear();
        },
        icon: const CampusIcon(CampusIcons.restore),
        label: const Text('清除筛选'),
      ),
    );
  }

  Widget _body() {
    if (!_current) return const CampusActivityEmpty(icon: CampusIcons.puzzle, title: '请重新打开规则目录');
    final query = _search.text.trim().toLowerCase();
    final updates = _offers.where(_updatable).toList();
    final visible = (_filter == _Filter.updates ? updates : _offers)
        .where(
          (item) =>
              (_filter != _Filter.installed || _installed(item) != null) &&
              (query.isEmpty || item.name.toLowerCase().contains(query) || item.author.toLowerCase().contains(query)),
        )
        .toList();
    return CustomScrollView(
      keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
      slivers: [
        SliverPadding(
          padding: campusScrollPadding(context, const EdgeInsets.all(CampusGap.large)),
          sliver: SliverMainAxisGroup(
            slivers: [
              SliverToBoxAdapter(child: _header(updates)),
              const SliverToBoxAdapter(child: SizedBox(height: CampusGap.medium)),
              if (visible.isEmpty)
                SliverToBoxAdapter(child: _empty())
              else
                CampusSettingGroup.sliver(
                  itemCount: visible.length,
                  dividerIndent: CampusGap.large,
                  itemBuilder: (_, index) => _row(visible[index]),
                ),
            ],
          ),
        ),
      ],
    );
  }

  @override
  Widget build(BuildContext context) => PopScope(
    onPopInvokedWithResult: (popped, _) {
      if (popped) _stop();
    },
    child: Scaffold(
      appBar: CampusModuleBar(
        title: const Text('Kazumi 在线规则'),
        actions: [
          if (_busy)
            CampusGlassCircleButton(
              icon: const CampusIcon(CampusIcons.stop),
              label: '停止',
              busy: true,
              size: 44,
              onPressed: _stop,
              progress: _total == 0 ? null : _done / _total,
            )
          else
            CampusRefreshButton(label: '检查全部更新', onPressed: () => _load(report: true)),
        ],
      ),
      body: SafeArea(
        bottom: false,
        child: AnimeContent(
          width: AnimeWidth.list,
          child: CampusScrollFade(child: _body()),
        ),
      ),
    ),
  );
}

class _RepositorySheet extends StatefulWidget {
  const _RepositorySheet({required this.port});

  final AnimeKazumiShopPort port;

  @override
  State<_RepositorySheet> createState() => _RepositorySheetState();
}

class _RepositorySheetState extends State<_RepositorySheet> {
  late final _url = TextEditingController(text: widget.port.kazumiRepository);
  bool _saving = false;

  @override
  void dispose() {
    _url.dispose();
    super.dispose();
  }

  Future<void> _save() async {
    if (_saving) return;
    setState(() => _saving = true);
    try {
      await widget.port.saveKazumiRepository(_url.text);
      if (mounted && ModalRoute.isCurrentOf(context) == true) Navigator.pop(context, true);
    } on FormatException {
      if (mounted) showCampusToast(context, '请填写公网规则目录或 index.json 地址');
    } catch (error, stack) {
      campusLog('[AnimeKazumiShop] action=save errorType=${error.runtimeType}\n$stack');
      if (mounted) showCampusToast(context, '保存仓库地址失败');
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  @override
  Widget build(BuildContext context) => CampusSheetPanel(
    child: AnimeContent(
      width: AnimeWidth.form,
      child: SingleChildScrollView(
        padding: const EdgeInsets.all(CampusGap.large),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text('规则仓库', style: Theme.of(context).textTheme.titleLarge),
            SizedBox(height: campusFieldGap(context)),
            TextField(
              controller: _url,
              enabled: !_saving,
              keyboardType: TextInputType.url,
              textInputAction: TextInputAction.done,
              onSubmitted: (_) => _save(),
              autocorrect: false,
              enableSuggestions: false,
              decoration: const InputDecoration(labelText: '仓库地址', hintText: '留空使用 KazumiRules'),
            ),
            const SizedBox(height: CampusGap.large),
            FilledButton.icon(
              onPressed: _saving ? null : _save,
              icon: _saving ? const CampusLoader(size: 20) : const CampusIcon(CampusIcons.check),
              label: const Text('保存并刷新'),
            ),
            if (widget.port.kazumiRepository.isNotEmpty)
              TextButton.icon(
                onPressed: _saving
                    ? null
                    : () {
                        _url.clear();
                        unawaited(_save());
                      },
                icon: const CampusIcon(CampusIcons.restore),
                label: const Text('恢复 KazumiRules'),
              ),
          ],
        ),
      ),
    ),
  );
}
