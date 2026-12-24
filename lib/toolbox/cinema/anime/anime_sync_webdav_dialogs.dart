import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'package:superxd/domain/anime_sync_models.dart' show AnimeSyncChanges;
import 'package:superxd/domain/campus_log.dart';
import 'package:superxd/theme/campus_icons.dart';
import 'package:superxd/theme/campus_smart_reach.dart';
import 'package:superxd/theme/campus_theme.dart';
import 'package:superxd/theme/campus_tokens.dart';
import 'package:superxd/theme/campus_transitions.dart';
import 'package:superxd/theme/campus_typesetting.dart';
import 'package:superxd/toolbox/cinema/anime/anime_sync_webdav_port.dart';

Future<String?> askAnimeWebDavCode(BuildContext context) {
  final field = GlobalKey<FormFieldState<String>>();
  return showCampusDialog<String>(
    context: context,
    builder: (dialog) {
      void submit() {
        if (ModalRoute.isCurrentOf(dialog) != true || !field.currentState!.validate()) return;
        Navigator.pop(dialog, field.currentState!.value!.trim());
      }

      return CampusPrivacyGuard(
        child: CampusGlassDialog(
          title: const Text('导入恢复码'),
          scrollable: true,
          content: Padding(
            padding: EdgeInsets.only(top: campusFieldGap(dialog)),
            child: TextFormField(
              key: field,
              autofocus: true,
              obscureText: true,
              enableSuggestions: false,
              enableIMEPersonalizedLearning: false,
              autocorrect: false,
              decoration: const InputDecoration(labelText: '恢复码', hintText: 'SXDA-…', errorMaxLines: 3),
              onFieldSubmitted: (_) => submit(),
              validator: (input) {
                final text = input?.trim() ?? '';
                if (text.length != 64 || !text.startsWith('SXDA-')) return '请填写完整的动漫恢复码';
                return null;
              },
            ),
          ),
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

Future<bool?> showAnimeWebDavCode(BuildContext context, String code) {
  var confirming = false;
  return showCampusDialog<bool>(
    context: context,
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

String _changes(String side, AnimeSyncChanges counts) =>
    '$side新增 ${counts.added}，更新 ${counts.updated}，移除 ${counts.deleted}，恢复 ${counts.resurrected}';

Future<AnimeWebDavChoice?> resolveAnimeWebDavConflict(BuildContext context, AnimeWebDavConflict conflict) async {
  final choice = await showCampusDialog<AnimeWebDavChoice>(
    context: context,
    builder: (dialog) => CampusGlassDialog(
      title: const Text('快照冲突'),
      scrollable: true,
      content: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        spacing: CampusGap.small,
        children: [
          BalancedText(_conflictReason(conflict.reason)),
          if (conflict.skippedFollows > 0) BalancedText('本机有 ${conflict.skippedFollows} 条追番待修复，将跳过。'),
          if (conflict.mergeBlocked && !conflict.canDownload)
            const BalancedText('分集关联与本机冲突，无法合并或恢复。'),
          if (conflict.canDownload) ...[
            if (conflict.mergeBlocked)
              const BalancedText('分集关联冲突或记录过多，无法合并。')
            else ...[
              const BalancedText('合并保留较新的修改或删除，同一时刻以删除为准。'),
              if (conflict.preview case final preview?) ...[
                BalancedText(_changes('本机', preview.local)),
                BalancedText(_changes('远端', preview.remote)),
              ],
              FilledButton.icon(
                icon: const CampusIcon(CampusIcons.sync),
                label: const Text('合并两端'),
                onPressed: () => Navigator.pop(dialog, AnimeWebDavChoice.merge),
              ),
            ],
            OutlinedButton.icon(
              icon: const CampusIcon(CampusIcons.download),
              label: const Text('使用远端'),
              onPressed: () => Navigator.pop(dialog, AnimeWebDavChoice.useRemote),
            ),
          ],
          OutlinedButton.icon(
            icon: const CampusIcon(CampusIcons.send),
            label: const Text('使用本机'),
            onPressed: () => Navigator.pop(dialog, AnimeWebDavChoice.useLocal),
          ),
        ],
      ),
      actions: [_cancel(dialog)],
    ),
  );
  if (!context.mounted || choice == null || choice == AnimeWebDavChoice.merge) return choice;
  final local = choice == AnimeWebDavChoice.useLocal;
  final confirmed = await showCampusConfirm(
    context,
    title: local ? '用本机覆盖远端？' : '用远端覆盖本机？',
    message: local ? '将用本机数据替换远端快照，可能丢失其他设备的记录。' : '将恢复远端快照，本机尚未同步的修改可能丢失。',
    action: local ? '覆盖远端' : '覆盖本机',
    destructive: true,
  );
  return confirmed ? choice : null;
}
