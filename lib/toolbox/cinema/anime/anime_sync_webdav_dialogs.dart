import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'package:superxd/domain/anime_sync_models.dart' show AnimeSyncChanges, AnimeSyncMergePreview;
import 'package:superxd/domain/campus_log.dart';
import 'package:superxd/theme/campus_glass_button.dart';
import 'package:superxd/theme/campus_icons.dart';
import 'package:superxd/theme/campus_palette.dart';
import 'package:superxd/theme/campus_smart_reach.dart';
import 'package:superxd/theme/campus_surface.dart';
import 'package:superxd/theme/campus_theme.dart';
import 'package:superxd/theme/campus_tokens.dart';
import 'package:superxd/theme/campus_transitions.dart';
import 'package:superxd/theme/campus_typesetting.dart';
import 'package:superxd/toolbox/cinema/anime/anime_service.dart';
import 'package:superxd/toolbox/cinema/anime/anime_sync_webdav_port.dart';
import 'package:superxd/toolbox/cinema/anime/anime_ui_kit.dart';

Widget animeWebDavCodeField(
  BuildContext context,
  GlobalKey<FormFieldState<String>> field, {
  bool enabled = true,
  VoidCallback? submit,
}) => Padding(
  padding: EdgeInsets.only(top: campusFieldGap(context)),
  child: TextFormField(
    key: field,
    enabled: enabled,
    autofocus: submit != null,
    obscureText: true,
    enableSuggestions: false,
    enableIMEPersonalizedLearning: false,
    autocorrect: false,
    decoration: const InputDecoration(labelText: '恢复码', hintText: 'SXDA-…', errorMaxLines: 3),
    onFieldSubmitted: (_) => submit?.call(),
    validator: (input) {
      final text = input?.trim() ?? '';
      if (text.length != 64 || !text.startsWith('SXDA-')) return '请填写完整的动漫恢复码';
      return null;
    },
  ),
);

// 灰度撤回时同时移除敏感弹窗，不能让一次性恢复码继续留在其他页面上。
Future<T?> _showKeyDialog<T>({
  required BuildContext context,
  required AnimeService service,
  required WidgetBuilder builder,
  bool barrierDismissible = true,
}) {
  final route = CampusDialogRoute<T>(context: context, builder: builder, barrierDismissible: barrierDismissible);
  service.trackRoute(route);
  return Navigator.of(context, rootNavigator: true).push(route);
}

Future<String?> askAnimeWebDavCode(BuildContext context, AnimeService service) {
  final field = GlobalKey<FormFieldState<String>>();
  return _showKeyDialog<String>(
    context: context,
    service: service,
    builder: (dialog) {
      void submit() {
        if (ModalRoute.isCurrentOf(dialog) != true || !field.currentState!.validate()) return;
        Navigator.pop(dialog, field.currentState!.value!.trim());
      }

      return CampusPrivacyGuard(
        child: CampusGlassDialog(
          title: const Text('导入恢复码'),
          scrollable: true,
          content: animeWebDavCodeField(dialog, field, submit: submit),
          actions: [
            _cancel(dialog),
            FilledButton.icon(
              onPressed: submit,
              icon: const CampusIcon(CampusIcons.installFile),
              label: const Text('导入'),
            ),
          ],
        ),
      );
    },
  );
}

Widget _cancel(BuildContext dialog) => TextButton.icon(
  onPressed: () => Navigator.maybePop(dialog),
  icon: const CampusIcon(CampusIcons.close),
  label: const Text('取消'),
);

Future<bool?> showAnimeWebDavCode(BuildContext context, AnimeService service, String code) {
  var confirming = false;
  return _showKeyDialog<bool>(
    context: context,
    service: service,
    barrierDismissible: false,
    builder: (dialog) => PopScope<bool>(
      canPop: false,
      onPopInvokedWithResult: (popped, _) async {
        if (popped || confirming) return;
        confirming = true;
        final discard = await showCampusConfirm(
          dialog,
          title: '放弃保存恢复码？',
          message: '将取消生成新密钥，当前密钥保持不变。',
          action: '放弃保存',
          cancel: '继续查看',
          destructive: true,
        );
        confirming = false;
        if (discard && dialog.mounted && ModalRoute.isCurrentOf(dialog) == true) Navigator.pop(dialog, false);
      },
      child: CampusPrivacyGuard(
        child: CampusGlassDialog(
          scrollable: true,
          title: const BalancedText('保存一次性恢复码'),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            spacing: CampusGap.medium,
            children: [
              const BalancedText('仅显示一次，请离线妥善保管。确认后才会启用。'),
              Text(code, textAlign: TextAlign.center, style: Theme.of(dialog).textTheme.titleMedium),
              OutlinedButton.icon(
                icon: const CampusIcon(CampusIcons.copy),
                label: const Text('复制恢复码'),
                onPressed: () async {
                  try {
                    await Clipboard.setData(ClipboardData(text: code));
                    if (dialog.mounted) showCampusToast(dialog, '已复制，请及时清空剪贴板');
                  } catch (error, stack) {
                    campusLog('[AnimeSync] action=copy_code errorType=${error.runtimeType}\n$stack');
                    if (dialog.mounted) showCampusToast(dialog, '复制失败，请手动记录');
                  }
                },
              ),
            ],
          ),
          actions: [
            _cancel(dialog),
            FilledButton.icon(
              onPressed: () {
                if (!confirming && ModalRoute.isCurrentOf(dialog) == true) Navigator.pop(dialog, true);
              },
              icon: const CampusIcon(CampusIcons.check),
              label: const Text('我已保存'),
            ),
          ],
        ),
      ),
    ),
  );
}

String _conflictReason(AnimeWebDavReason reason) => switch (reason) {
  AnimeWebDavReason.remoteExists => '远端已有动漫快照。',
  AnimeWebDavReason.remoteChanged => '其他设备已更新远端快照。',
  AnimeWebDavReason.remoteDeleted => '远端快照已删除，只能重新上传本机数据。',
  AnimeWebDavReason.diverged => '本机和远端均有修改。',
  AnimeWebDavReason.staleConfirmation => '确认期间数据已变更，请重新选择。',
  AnimeWebDavReason.preconditionFailed => '远端版本已变化，请重新核对。',
};

// 四类变化互斥。一端独有的记录，合并后要么在另一端新增或恢复，要么在这一端移除。
// 同一条进度可能在两端都发生更新，更新数不能相加当作条目数。
int _exclusive(AnimeSyncChanges side, AnimeSyncChanges other) => side.deleted + other.added + other.resurrected;

Future<AnimeWebDavChoice?> resolveAnimeWebDavConflict(
  BuildContext context,
  AnimeService service,
  AnimeWebDavConflict conflict,
) async {
  final choice = await service.pushSheet<AnimeWebDavChoice>(context, (_) => AnimeSyncDiffSheet(conflict: conflict));
  if (!context.mounted || ModalRoute.isCurrentOf(context) != true) return null;
  if (choice == null || choice == AnimeWebDavChoice.merge) return choice;
  final local = choice == AnimeWebDavChoice.useLocal;
  final source = local ? '本机' : '远端';
  final target = local ? '远端' : '本机';
  final preview = conflict.preview;
  final lost = preview == null || conflict.skippedFollows != 0
      ? null
      : local
      ? _exclusive(preview.remote, preview.local)
      : _exclusive(preview.local, preview.remote);
  final consequence = switch (lost) {
    _ when conflict.reason == AnimeWebDavReason.remoteDeleted => '将在远端重新创建快照。',
    null => '仅在$target的记录会丢失。',
    0 => '两边不同的内容将以$source为准。',
    _ => '仅在$target的 $lost 条记录会丢失。',
  };
  final confirmed = await showCampusConfirm(
    context,
    title: '用$source覆盖$target？',
    message: [
      consequence,
      if (conflict.reason != AnimeWebDavReason.remoteDeleted) '$target尚未同步的修改可能丢失。',
      if (conflict.canDownload) '覆盖可能带回$target已删除的内容。',
    ].join('\n'),
    action: '覆盖$target',
    destructive: true,
  );
  return confirmed && context.mounted && ModalRoute.isCurrentOf(context) == true ? choice : null;
}

class AnimeSyncDiffSheet extends StatefulWidget {
  const AnimeSyncDiffSheet({super.key, required this.conflict});

  final AnimeWebDavConflict conflict;

  @override
  State<AnimeSyncDiffSheet> createState() => _AnimeSyncDiffSheetState();
}

class _AnimeSyncDiffSheetState extends State<AnimeSyncDiffSheet> {
  bool _includeMissing = false;

  @override
  Widget build(BuildContext context) {
    final conflict = widget.conflict;
    final preview = conflict.preview;
    final canMerge = conflict.canDownload && !conflict.mergeBlocked;
    // 端口只返回合并统计，不提供快照版本。旧版无删除记录时，已删项可能被列为「新增」。
    // 只要任一端会带回缺少的内容或无法预览，就要求单独授权，重新分叉会打开新弹层。
    final incoming = preview == null ? 0 : preview.local.added + preview.local.resurrected;
    final outgoing = preview == null ? 0 : preview.remote.added + preview.remote.resurrected;
    final needsConsent = preview == null || incoming > 0 || outgoing > 0;
    final text = Theme.of(context).textTheme;
    return CampusSheetPanel(
      initialMaxFraction: .88,
      child: AnimeContent(
        width: AnimeWidth.list,
        child: SingleChildScrollView(
          padding: const EdgeInsets.all(CampusGap.large),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            spacing: CampusGap.medium,
            children: [
              Text('快照冲突', style: text.titleLarge),
              BalancedText(_conflictReason(conflict.reason)),
              if (conflict.skippedFollows > 0) _warning('本机有 ${conflict.skippedFollows} 条追番待修复，将跳过。'),
              if (conflict.mergeBlocked) _warning(conflict.canDownload ? '分集关联冲突或记录过多，无法合并。' : '分集关联与本机冲突，无法合并或恢复。'),
              if (canMerge) ...[
                if (preview != null) _changes(preview, showExclusive: conflict.skippedFollows == 0),
                BalancedText('合并保留较新的修改或删除，时间相同时以删除为准。', style: text.bodyMedium),
                if (needsConsent) ...[
                  _warning('旧版备份没有删除记录，合并可能带回你删过的内容。'),
                  CheckboxListTile(
                    contentPadding: EdgeInsets.zero,
                    controlAffinity: ListTileControlAffinity.leading,
                    value: _includeMissing,
                    title: BalancedText(
                      preview == null
                          ? '无法预览，仍允许带回全部记录'
                          : incoming > 0
                          ? '允许带回本机缺少的 $incoming 条记录'
                          : '允许补回远端缺少的 $outgoing 条记录',
                    ),
                    subtitle: incoming > 0 && outgoing > 0
                        ? BalancedText('同时补回远端缺少的 $outgoing 条记录', style: text.bodyMedium)
                        : null,
                    onChanged: (value) => setState(() => _includeMissing = value == true),
                  ),
                ],
                FilledButton.icon(
                  style: campusProminent,
                  icon: const CampusIcon(CampusIcons.sync),
                  label: const Text('合并两端'),
                  onPressed: needsConsent && !_includeMissing
                      ? null
                      : () => Navigator.pop(context, AnimeWebDavChoice.merge),
                ),
              ],
              Wrap(
                spacing: CampusGap.small,
                runSpacing: CampusGap.small,
                alignment: WrapAlignment.center,
                children: [
                  OutlinedButton.icon(
                    icon: const CampusIcon(CampusIcons.send),
                    label: const Text('只用本机'),
                    onPressed: () => Navigator.pop(context, AnimeWebDavChoice.useLocal),
                  ),
                  if (conflict.canDownload)
                    OutlinedButton.icon(
                      icon: const CampusIcon(CampusIcons.download),
                      label: const Text('只用远端'),
                      onPressed: () => Navigator.pop(context, AnimeWebDavChoice.useRemote),
                    ),
                  _cancel(context),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _warning(String message) {
    final color = CampusPalette.of(context).attentionText;
    return Row(
      spacing: CampusGap.small,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        CampusIcon(CampusIcons.warning, color: color),
        Expanded(
          child: BalancedText(message, style: Theme.of(context).textTheme.bodyMedium?.copyWith(color: color)),
        ),
      ],
    );
  }

  Widget _changes(AnimeSyncMergePreview preview, {required bool showExclusive}) {
    final text = Theme.of(context).textTheme;
    final local = preview.local, remote = preview.remote;
    final digits = text.bodyMedium?.copyWith(fontFeatures: const [FontFeature.tabularFigures()]);
    return CampusSurface(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        spacing: CampusGap.small,
        children: [
          if (showExclusive)
            Wrap(
              spacing: CampusGap.medium,
              runSpacing: CampusGap.tight,
              children: [
                Text('只在本机 ${_exclusive(local, remote)}', style: text.titleMedium),
                Text('只在远端 ${_exclusive(remote, local)}', style: text.titleMedium),
              ],
            ),
          Row(
            children: [
              Expanded(child: Text('合并后', style: text.bodyMedium)),
              Expanded(
                child: Text('本机', style: text.bodyMedium, textAlign: TextAlign.end),
              ),
              Expanded(
                child: Text('远端', style: text.bodyMedium, textAlign: TextAlign.end),
              ),
            ],
          ),
          for (final (label, here, there) in [
            ('新增', local.added, remote.added),
            ('更新', local.updated, remote.updated),
            ('移除', local.deleted, remote.deleted),
            ('恢复', local.resurrected, remote.resurrected),
          ])
            Semantics(
              label: '$label，本机 $here，远端 $there',
              excludeSemantics: true,
              child: Row(
                children: [
                  Expanded(child: Text(label, style: text.bodyMedium)),
                  Expanded(
                    child: Text('$here', style: digits, textAlign: TextAlign.end),
                  ),
                  Expanded(
                    child: Text('$there', style: digits, textAlign: TextAlign.end),
                  ),
                ],
              ),
            ),
        ],
      ),
    );
  }
}
