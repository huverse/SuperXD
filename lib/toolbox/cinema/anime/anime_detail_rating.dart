import 'dart:math' as math;

import 'package:flutter/material.dart';

import 'package:superxd/domain/anime_models.dart';
import 'package:superxd/domain/anime_sync_models.dart';
import 'package:superxd/theme/campus_glass_menu.dart';
import 'package:superxd/theme/campus_icons.dart';
import 'package:superxd/theme/campus_palette.dart';
import 'package:superxd/theme/campus_surface.dart';
import 'package:superxd/theme/campus_theme.dart';
import 'package:superxd/theme/campus_tokens.dart';
import 'package:superxd/theme/campus_transitions.dart';
import 'package:superxd/theme/campus_typesetting.dart';

class AnimeRatingChart extends StatelessWidget {
  const AnimeRatingChart({super.key, required this.subject});

  final AnimeSubject subject;

  @override
  Widget build(BuildContext context) {
    final palette = CampusPalette.of(context);
    final text = Theme.of(context).textTheme;
    final counts = [for (var score = 1; score <= 10; score++) subject.votesCount['$score'] ?? 0];
    final peak = counts.reduce(math.max);
    final total = subject.votes > 0 ? subject.votes : counts.reduce((a, b) => a + b);
    final labelStyle = text.bodyMedium?.copyWith(color: palette.onSurfaceVariant);
    // 给两位数的 10 分留足宽度，只有整排刻度都放不下时才横向滚动。
    final widths = [for (var i = 1; i <= 10; i++) campusTextWidth(context, '$i', style: labelStyle).ceilToDouble()];
    final minimum = widths.take(9).reduce(math.max) + CampusGap.tight;
    return CampusSurface(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        spacing: CampusGap.medium,
        children: [
          Wrap(
            spacing: CampusGap.small,
            runSpacing: CampusGap.tight,
            crossAxisAlignment: WrapCrossAlignment.center,
            alignment: WrapAlignment.spaceBetween,
            children: [
              Text('评分分布', style: text.titleMedium),
              Text('$total 人评分', style: labelStyle),
            ],
          ),
          LayoutBuilder(
            builder: (context, constraints) {
              final last = math.max(widths.last, constraints.maxWidth / 10);
              final slot = math.max(minimum, (constraints.maxWidth - last) / 9);
              return SingleChildScrollView(
                scrollDirection: Axis.horizontal,
                child: Row(
                  children: [
                    for (final (index, count) in counts.indexed)
                      Tooltip(
                        message: '${index + 1} 分，$count 票',
                        child: SizedBox(
                          width: index == 9 ? last : slot,
                          child: Column(
                            spacing: CampusGap.tight,
                            children: [
                              Container(
                                width: math.min(20, slot * .6),
                                height: 72,
                                alignment: Alignment.bottomCenter,
                                decoration: ShapeDecoration(
                                  shape: const StadiumBorder(),
                                  color: palette.outlineSubtle.withValues(alpha: .4),
                                ),
                                child: count <= 0
                                    ? null
                                    : FractionallySizedBox(
                                        heightFactor: count / peak,
                                        widthFactor: 1,
                                        child: DecoratedBox(
                                          decoration: ShapeDecoration(
                                            shape: const StadiumBorder(),
                                            color: count == peak ? palette.attentionText : palette.onSurfaceVariant,
                                          ),
                                        ),
                                      ),
                              ),
                              ExcludeSemantics(child: Text('${index + 1}', style: labelStyle)),
                            ],
                          ),
                        ),
                      ),
                  ],
                ),
              );
            },
          ),
        ],
      ),
    );
  }
}

Future<AnimeFollowRecord?> editAnimeFollow(BuildContext context, AnimeFollowRecord record) =>
    showCampusDialog<AnimeFollowRecord>(
      context: context,
      builder: (_) => _ReviewDialog(record),
    );

class _ReviewDialog extends StatefulWidget {
  const _ReviewDialog(this.record);

  final AnimeFollowRecord record;

  @override
  State<_ReviewDialog> createState() => _ReviewDialogState();
}

class _ReviewDialogState extends State<_ReviewDialog> {
  final _form = GlobalKey<FormState>();
  late int _score = widget.record.score;
  late String _comment;
  late List<String> _tags;

  List<String> _parseTags(String? input) {
    // 只编辑评分或吐槽时，保留同步回来的原标签（标签本身可能含逗号）。
    if (input == widget.record.tags.join('，')) return widget.record.tags;
    return (input ?? '').split(RegExp('[,，、]')).map((tag) => tag.trim()).where((tag) => tag.isNotEmpty).toSet().toList();
  }

  void _submit() {
    if (ModalRoute.of<AnimeFollowRecord>(context)?.isCurrent != true || !_form.currentState!.validate()) return;
    if (_score < 0 || _score > 10) {
      showCampusToast(context, '请重新选择个人评分');
      return;
    }
    _form.currentState!.save();
    Navigator.pop(context, widget.record.copyWith(
      score: _score,
      comment: _comment,
      tags: _tags,
      updatedAt: DateTime.now().toUtc(),
    ));
  }

  @override
  Widget build(BuildContext context) {
    final gap = campusFieldGap(context);
    return CampusGlassDialog(
      title: const Text('我的评价'),
      scrollable: true,
      content: Form(
        key: _form,
        child: Padding(
          padding: EdgeInsets.only(top: gap),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            spacing: gap,
            children: [
              CampusMenuField<int>(
                label: '个人评分',
                value: _score,
                items: [
                  const CampusMenuItem(value: 0, label: '未评分', icon: CampusIcons.unfavorite),
                  for (var i = 10; i >= 1; i--)
                    CampusMenuItem(value: i, label: '$i 分', icon: CampusIcons.favorite),
                ],
                onChanged: (value) => setState(() => _score = value),
              ),
              TextFormField(
                initialValue: widget.record.comment,
                decoration: const InputDecoration(labelText: '吐槽', alignLabelWithHint: true, errorMaxLines: 2),
                minLines: 3,
                maxLines: 5,
                maxLength: 380,
                // 输入框按字素计数，同步协议按 Unicode 码点计数。
                validator: (input) {
                  final comment = input ?? '';
                  if (comment.runes.length > 380) return '吐槽最多 380 字';
                  return AnimeSyncLocalFollow.isPortableComment(comment) ? null : '请移除链接、路径、媒体文件名或敏感信息';
                },
                onSaved: (input) => _comment = input ?? '',
              ),
              TextFormField(
                initialValue: widget.record.tags.join('，'),
                decoration: const InputDecoration(
                  labelText: '我的标签',
                  helperText: '逗号分隔，最多 10 个',
                  helperMaxLines: 2,
                  errorMaxLines: 2,
                ),
                maxLines: 3,
                minLines: 1,
                textInputAction: TextInputAction.done,
                onFieldSubmitted: (_) => _submit(),
                validator: (input) {
                  final tags = _parseTags(input);
                  if (tags.length > 10) return '标签最多 10 个';
                  if (tags.any((tag) => tag.runes.length > 10)) return '每个标签限 10 字';
                  if (!tags.every(AnimeSyncLocalFollow.isPortableTag)) return '请移除链接、路径、媒体文件名或敏感信息';
                  return null;
                },
                onSaved: (input) => _tags = _parseTags(input),
              ),
            ],
          ),
        ),
      ),
      actions: [
        TextButton.icon(
          onPressed: () => Navigator.pop(context),
          icon: const CampusIcon(CampusIcons.close),
          label: const Text('取消'),
        ),
        FilledButton.icon(
          onPressed: _submit,
          icon: const CampusIcon(CampusIcons.success),
          label: const Text('保存'),
        ),
      ],
    );
  }
}
