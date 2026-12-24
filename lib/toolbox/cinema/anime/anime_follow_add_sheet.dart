import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'package:superxd/domain/anime_models.dart';
import 'package:superxd/domain/anime_sync_models.dart';
import 'package:superxd/theme/campus_glass_button.dart';
import 'package:superxd/theme/campus_icons.dart';
import 'package:superxd/theme/campus_loading.dart';
import 'package:superxd/theme/campus_palette.dart';
import 'package:superxd/theme/campus_theme.dart';
import 'package:superxd/theme/campus_tokens.dart';
import 'package:superxd/theme/campus_transitions.dart';
import 'package:superxd/theme/campus_typesetting.dart';
import 'package:superxd/toolbox/cinema/anime/anime_routes.dart';
import 'package:superxd/toolbox/cinema/anime/anime_service.dart';

class AnimeFollowAddSheet extends StatefulWidget {
  const AnimeFollowAddSheet({super.key, required this.service, this.existing});

  final AnimeService service;
  final AnimeFollowRecord? existing;

  static Future<bool> show(BuildContext context, AnimeService service, {AnimeFollowRecord? existing}) async {
    final saved = await service.pushSheet<bool>(
      context,
      (_) => AnimeFollowAddSheet(service: service, existing: existing),
    );
    if (saved == true && context.mounted) {
      showCampusToast(context, existing == null ? '已加入在看' : '已修改番名');
    }
    return saved == true;
  }

  @override
  State<AnimeFollowAddSheet> createState() => _AnimeFollowAddSheetState();
}

class _AnimeFollowAddSheetState extends State<AnimeFollowAddSheet> {
  final _field = GlobalKey<FormFieldState<String>>();
  late final int _generation;
  bool _saving = false;
  bool _failed = false;

  @override
  void initState() {
    super.initState();
    _generation = widget.service.dataGeneration;
  }

  String get _title => _field.currentState!.value?.trim() ?? '';
  bool get _active =>
      !_saving && ModalRoute.isCurrentOf(context) == true && widget.service.dataGeneration == _generation;

  String? _validate(String? input) {
    final name = input?.trim() ?? '';
    if (name.isEmpty) return '输入番剧名称';
    if (name.runes.length > 256) return '番名最多 256 字';
    return AnimeSyncLocalFollow.isPortableTitle(name) ? null : '移除链接、路径、媒体文件名或敏感信息';
  }

  Future<void> _search() async {
    // 只把通过校验的片名交给番剧库，返回时保留输入。
    if (!_active || (_title.isNotEmpty && !_field.currentState!.validate())) return;
    FocusScope.of(context).unfocus();
    await AnimeRoutes.search(context, widget.service, query: _title);
  }

  Future<void> _save() async {
    if (!_active || !_field.currentState!.validate()) return;
    FocusScope.of(context).unfocus();
    setState(() {
      _saving = true;
      _failed = false;
    });
    final existing = widget.existing;
    final success = existing == null
        ? await widget.service.addLocalFollow(_title)
        : await widget.service.renameLocalFollow(existing.subjectId, _title);
    if (!mounted) return;
    if (success && ModalRoute.isCurrentOf(context) == true) {
      Navigator.pop(context, true);
      return;
    }
    setState(() {
      _saving = false;
      _failed = !success;
    });
  }

  @override
  Widget build(BuildContext context) {
    final adding = widget.existing == null;
    final text = Theme.of(context).textTheme;
    final palette = CampusPalette.of(context);
    return PopScope(
      canPop: !_saving,
      child: CampusSheetPanel(
        child: SingleChildScrollView(
          padding: const EdgeInsets.fromLTRB(CampusGap.large, 0, CampusGap.large, CampusGap.large),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                children: [
                  Expanded(child: BalancedText(adding ? '手动添加追番' : '修改番名', style: text.titleLarge)),
                  IconButton(
                    tooltip: '关闭',
                    onPressed: _saving ? null : () => Navigator.maybePop(context),
                    icon: const CampusIcon(CampusIcons.close),
                  ),
                ],
              ),
              if (adding)
                BalancedText('默认加入在看，主动备份或同步时会包含番名', style: text.bodyMedium?.copyWith(color: palette.onSurfaceVariant)),
              Padding(
                padding: EdgeInsets.only(top: campusFieldGap(context)),
                child: TextFormField(
                  key: _field,
                  initialValue: widget.existing?.subject?.displayTitle,
                  autofocus: true,
                  readOnly: _saving,
                  maxLength: 256,
                  maxLengthEnforcement: MaxLengthEnforcement.none,
                  decoration: const InputDecoration(labelText: '番剧名称', errorMaxLines: 4),
                  textInputAction: TextInputAction.done,
                  onFieldSubmitted: (_) => _save(),
                  validator: _validate,
                  autovalidateMode: AutovalidateMode.onUserInteraction,
                ),
              ),
              if (_failed)
                Semantics(
                  liveRegion: true,
                  child: BalancedText('保存结果不确定，先核对追番列表', style: text.bodyMedium?.copyWith(color: palette.danger)),
                ),
              if (adding)
                TextButton.icon(
                  onPressed: _saving ? null : _search,
                  icon: const CampusIcon(CampusIcons.search),
                  label: const BalancedText('先在番剧库找一下'),
                ),
              const SizedBox(height: CampusGap.small),
              FilledButton(
                style: campusProminent.copyWith(minimumSize: const WidgetStatePropertyAll(Size(48, 52))),
                onPressed: _saving ? null : _save,
                child: CampusBusyContent(
                  busy: _saving,
                  label: adding ? '添加' : '保存',
                  busyLabel: adding ? '正在添加' : '正在保存',
                  icon: CampusIcon(adding ? CampusIcons.add : CampusIcons.check),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
