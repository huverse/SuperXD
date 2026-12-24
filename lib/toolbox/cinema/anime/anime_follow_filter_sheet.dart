import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';

import 'package:superxd/domain/anime_models.dart';
import 'package:superxd/theme/campus_glass_button.dart';
import 'package:superxd/theme/campus_glass_controls.dart';
import 'package:superxd/theme/campus_icons.dart';
import 'package:superxd/theme/campus_loading.dart';
import 'package:superxd/theme/campus_theme.dart';
import 'package:superxd/theme/campus_tokens.dart';
import 'package:superxd/theme/campus_transitions.dart';
import 'package:superxd/theme/campus_typesetting.dart';
import 'package:superxd/toolbox/cinema/anime/anime_follow_group_sheet.dart';
import 'package:superxd/toolbox/cinema/anime/anime_service.dart';

String animeFollowSortLabel(AnimeFollowSort sort) => switch (sort) {
  AnimeFollowSort.recent => '最近更新',
  AnimeFollowSort.title => '片名',
  AnimeFollowSort.rating => '评分',
  AnimeFollowSort.airDate => '首播时间',
};

List<String> animeFollowFilterLabels(AnimeFollowFilter filter) => [
  if (filter.group case final name?) name.isEmpty ? '未分组' : '分组「$name」',
  for (final tag in filter.tags) '标签「$tag」',
  if (filter.unwatchedOnly) '没看完',
  if (filter.offlineOnly) '已下载',
];

class AnimeFollowFilterSheet extends StatefulWidget {
  const AnimeFollowFilterSheet({super.key, required this.service, required this.records});

  final AnimeService service;
  final Iterable<AnimeFollowRecord> records;

  static Future<bool> show(BuildContext context, AnimeService service, {Iterable<AnimeFollowRecord>? records}) async =>
      await service.pushSheet<bool>(
        context,
        (_) => AnimeFollowFilterSheet(service: service, records: records ?? service.follows),
      ) ??
      false;

  @override
  State<AnimeFollowFilterSheet> createState() => _AnimeFollowFilterSheetState();
}

class _AnimeFollowFilterSheetState extends State<AnimeFollowFilterSheet> {
  AnimeService get _service => widget.service;
  late AnimeFollowSort _sort = _service.settings.followSort;
  late String? _group = _service.followFilter.group;
  late bool _unwatched = _service.followFilter.unwatchedOnly;
  late bool _offline = _service.followFilter.offlineOnly;
  late final _tags = {..._service.followFilter.tags};
  final _input = TextEditingController();
  bool _busy = false;
  bool _failed = false;

  // 只取已加载条目作为建议，其他标签可直接输入，无需扫描完整追番库。
  late final _suggestions = {
    ..._tags,
    ...widget.records
        .expand((row) => [...row.tags, ...?row.subject?.tags])
        .where((tag) => tag.isNotEmpty)
        .take(64)
        .toSet()
        .take(8),
  };

  @override
  void dispose() {
    _input.dispose();
    super.dispose();
  }

  void _addTag() {
    final tag = _input.text.trim();
    if (tag.isEmpty) return;
    setState(() {
      _suggestions.add(tag);
      _tags.add(tag);
      _input.clear();
    });
  }

  void _reset() {
    setState(() {
      _group = null;
      _tags.clear();
      _input.clear();
      _unwatched = _offline = false;
    });
  }

  Future<void> _manage() async {
    FocusScope.of(context).unfocus();
    final previous = _service.followFilter.group;
    await AnimeFollowGroupSheet.manage(context, _service);
    if (!mounted) return;
    setState(() {
      if (_group == previous) {
        _group = _service.followFilter.group;
      } else if (_group != '' && !_service.followGroups.any((group) => group.name == _group)) {
        _group = null;
      }
    });
  }

  Future<void> _apply() async {
    if (_busy) return;
    FocusScope.of(context).unfocus();
    _addTag();
    setState(() => _busy = true);
    final saved = _service.followFilter;
    final changed =
        saved.group != _group ||
        !setEquals(saved.tags, _tags) ||
        saved.unwatchedOnly != _unwatched ||
        saved.offlineOnly != _offline;
    if (_sort != _service.settings.followSort && !await _service.sortFollows(_sort)) {
      if (mounted) {
        setState(() => _busy = false);
        showCampusToast(context, '排序失败，核对追番列表后重试');
      }
      return;
    }
    if (!mounted) return;
    if (changed || _failed) {
      final ok = await _service.setFollowFilter((
        group: _group,
        tags: _tags,
        unwatchedOnly: _unwatched,
        offlineOnly: _offline,
      ));
      if (!mounted) return;
      if (!ok) {
        setState(() {
          _busy = false;
          _failed = true;
        });
        showCampusToast(context, '读取追番失败，点击应用重试');
        return;
      }
    }
    if (ModalRoute.isCurrentOf(context) == true) Navigator.pop(context, true);
  }

  Widget _choices<T>(Iterable<T> values, String Function(T) label, bool Function(T) selected, ValueChanged<T> toggle) =>
      Wrap(
        spacing: CampusGap.small,
        runSpacing: CampusGap.tight,
        children: [
          for (final value in values)
            CampusGlassChip(label: label(value), selected: selected(value), onSelected: (_) => toggle(value)),
        ],
      );

  @override
  Widget build(BuildContext context) {
    final text = Theme.of(context).textTheme;
    final groups = <String?>[null, '', ..._service.followGroups.map((group) => group.name)];
    return PopScope(
      canPop: !_busy,
      child: CampusSheetPanel(
        initialMaxFraction: .78,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: CampusGap.large),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              MediaQuery.withClampedTextScaling(
                maxScaleFactor: 1.3,
                child: Row(
                  children: [
                    Expanded(child: BalancedText('排序与分组', style: text.titleLarge)),
                    TextButton.icon(
                      onPressed: _busy ? null : _reset,
                      icon: const CampusIcon(CampusIcons.restore),
                      label: const Text('清除'),
                    ),
                    IconButton(
                      tooltip: '关闭',
                      onPressed: _busy ? null : () => Navigator.maybePop(context),
                      icon: const CampusIcon(CampusIcons.close),
                    ),
                  ],
                ),
              ),
              Flexible(
                child: CampusReloadGuard(
                  loading: _busy,
                  child: SingleChildScrollView(
                    keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      spacing: CampusGap.small,
                      children: [
                        Text('排序', style: text.titleMedium),
                        _choices(
                          AnimeFollowSort.values,
                          animeFollowSortLabel,
                          (sort) => sort == _sort,
                          (sort) => setState(() => _sort = sort),
                        ),
                        Text('分组', style: text.titleMedium),
                        _choices(
                          groups,
                          (name) => name == '' ? '未分组' : name ?? '全部',
                          (name) => name == _group,
                          (name) => setState(() => _group = name),
                        ),
                        Text('标签', style: text.titleMedium),
                        if (_suggestions.isNotEmpty)
                          _choices(
                            _suggestions,
                            (tag) => tag,
                            _tags.contains,
                            (tag) => setState(() {
                              if (!_tags.remove(tag)) _tags.add(tag);
                            }),
                          ),
                        Padding(
                          padding: EdgeInsets.only(top: campusFieldGap(context)),
                          child: TextField(
                            controller: _input,
                            textInputAction: TextInputAction.done,
                            onSubmitted: (_) => _addTag(),
                            decoration: InputDecoration(
                              labelText: '输入标签',
                              suffixIcon: IconButton(
                                tooltip: '添加标签',
                                onPressed: _addTag,
                                icon: const CampusIcon(CampusIcons.add),
                              ),
                            ),
                          ),
                        ),
                        CampusSwitchTile(
                          title: const BalancedText('只看没看完的'),
                          contentPadding: EdgeInsets.zero,
                          value: _unwatched,
                          onChanged: (value) => setState(() => _unwatched = value),
                        ),
                        if (_service.onlyDownloaded)
                          const ListTile(
                            contentPadding: EdgeInsets.zero,
                            title: BalancedText('只看已下载的'),
                            subtitle: BalancedText('已在「更多」中开启'),
                            trailing: CampusIcon(CampusIcons.download),
                          )
                        else
                          CampusSwitchTile(
                            title: const BalancedText('只看已下载的'),
                            contentPadding: EdgeInsets.zero,
                            value: _offline,
                            onChanged: (value) => setState(() => _offline = value),
                          ),
                        ListTile(
                          contentPadding: EdgeInsets.zero,
                          leading: const CampusIcon(CampusIcons.folder),
                          title: const BalancedText('管理分组'),
                          trailing: const CampusIcon(CampusIcons.next),
                          onTap: _manage,
                        ),
                      ],
                    ),
                  ),
                ),
              ),
              Padding(
                padding: const EdgeInsets.only(top: CampusGap.small, bottom: CampusGap.large),
                child: CampusToastAnchor(
                  child: FilledButton(
                    style: campusProminent.copyWith(minimumSize: const WidgetStatePropertyAll(Size(48, 52))),
                    onPressed: _busy ? null : _apply,
                    child: CampusBusyContent(
                      busy: _busy,
                      label: '应用',
                      busyLabel: '正在应用',
                      icon: const CampusIcon(CampusIcons.check),
                    ),
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
