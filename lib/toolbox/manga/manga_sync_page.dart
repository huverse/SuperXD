import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'package:superxd/domain/campus_clock.dart';
import 'package:superxd/domain/campus_log.dart';
import 'package:superxd/domain/manga_maintenance_models.dart';
import 'package:superxd/domain/manga_sync_models.dart';
import 'package:superxd/domain/network_policy.dart';
import 'package:superxd/theme/campus_glass_button.dart';
import 'package:superxd/theme/campus_glass_controls.dart';
import 'package:superxd/theme/campus_glass_menu.dart';
import 'package:superxd/theme/campus_icons.dart';
import 'package:superxd/theme/campus_loading.dart';
import 'package:superxd/theme/campus_palette.dart';
import 'package:superxd/theme/campus_smart_reach.dart';
import 'package:superxd/theme/campus_surface.dart';
import 'package:superxd/theme/campus_theme.dart';
import 'package:superxd/theme/campus_tokens.dart';
import 'package:superxd/theme/campus_transitions.dart';
import 'package:superxd/theme/campus_typesetting.dart';
import 'package:superxd/theme/scroll_edge_fade.dart';
import 'package:superxd/toolbox/manga/manga_parts.dart';
import 'package:superxd/toolbox/manga/manga_service.dart';
import 'package:superxd/toolbox/manga/manga_ui.dart';
import 'package:superxd/toolbox/toolbox_runtime.dart';

/// 从更多页经 pushMangaPrivate 进入，凭据与一次性恢复码在退出动画结束前保持保护。
class MangaSyncPage extends StatefulWidget {
  const MangaSyncPage({super.key, required this.runtime, required this.service});

  final ToolboxRuntime runtime;
  final MangaService service;

  @override
  State<MangaSyncPage> createState() => _MangaSyncPageState();
}

String _status(MangaSyncStatus status) => switch (status) {
  MangaSyncStatus.idle => '尚未同步',
  MangaSyncStatus.uploaded => '已推送',
  MangaSyncStatus.downloaded => '已合并远端快照',
  MangaSyncStatus.upToDate => '已是最新',
  MangaSyncStatus.conflict => '远端已变更，请核对',
  MangaSyncStatus.blockedLocalMode => '仅本机模式已阻止 WebDAV 联网',
  MangaSyncStatus.keyMismatch => '密钥不匹配，请导入对应的恢复码',
  MangaSyncStatus.failed => '同步失败，请检查配置与网络',
};

class _MangaSyncPageState extends State<MangaSyncPage> {
  final _url = TextEditingController();
  final _path = TextEditingController();
  final _user = TextEditingController();
  final _password = TextEditingController();
  bool _lan = false;
  bool _auto = false;
  bool _compat = false;
  bool _dirty = false;
  bool _serverOpen = false;
  bool _keyOpen = false;
  String? _busy;
  Future<MangaWebDavSummary>? _ready;

  bool get _blocked => widget.runtime.network?.allows(NetworkService.mangaSync) == false;
  bool get _idle => _busy == null;
  bool get _pinLocked => !mounted || widget.service.mangaPinEnabled && !widget.service.mangaUnlocked;

  @override
  void dispose() {
    for (final controller in [_url, _path, _user, _password]) {
      controller.dispose();
    }
    super.dispose();
  }

  String _serverUrl(MangaWebDavSummary summary) => summary.serverUrl.isEmpty ? summary.serverOrigin : summary.serverUrl;

  Future<MangaWebDavSummary> _load() => readMangaData(() async {
    final summary = await widget.service.workspace.webDavSummary();
    if (mounted) {
      _url.text = _serverUrl(summary);
      _path.text = summary.remotePath;
      _user.text = summary.username;
      _password.clear();
      _lan = summary.allowPrivateNetwork;
      _auto = summary.autoSyncEnabled;
      _compat = summary.allowWeakEtagCompat;
      _dirty = false;
    }
    return summary;
  });

  MangaWebDavConfig _config() => MangaWebDavConfig(
    serverUrl: _url.text.trim(),
    remotePath: _path.text.trim(),
    username: _user.text.trim(),
    password: _password.text,
    allowPrivateNetwork: _lan,
    autoSyncEnabled: _auto,
    allowWeakEtagCompat: _compat,
  )..validate();

  Future<void> _run(String label, Future<String?> Function() action, {bool reload = true}) async {
    if (!_idle) return;
    FocusScope.of(context).unfocus();
    setState(() => _busy = label);
    try {
      final message = await action();
      if (mounted && message != null) {
        if (reload) _ready = null;
        showCampusToast(context, message);
      }
    } on MangaScheduleException catch (error, stack) {
      _ready = null;
      if (mounted) {
        final message = switch (label) {
          '保存配置' => '配置已保存，排程更新失败',
          '移除配置' => '配置已移除，排程更新失败',
          _ => '已停止自动同步，排程更新失败，密钥未更换',
        };
        showMangaError(context, error.cause, stack, message: message);
      } else {
        campusLog('[Manga] action=webdav_schedule errorType=${error.cause.runtimeType}\n$stack');
      }
    } catch (error, stack) {
      if (mounted) {
        if (label == '生成密钥' || label == '导入恢复码') _ready = null;
        final fallback = switch (label) {
          '生成密钥' => '请核对密钥指纹，必要时重新导入恢复码',
          '导入恢复码' => '导入失败，请核对恢复码',
          '测试连接' || '保存配置' => '请检查 HTTPS 地址、目录、凭据和网络权限',
          _ => '操作失败，请检查配置与网络',
        };
        showMangaError(context, error, stack, message: fallback);
      } else {
        campusLog('[Manga] action=webdav errorType=${error.runtimeType}\n$stack');
      }
    } finally {
      if (mounted) setState(() => _busy = null);
    }
  }

  Future<void> _toggle(bool value, {bool auto = false}) async {
    if (!_idle) return;
    if (value) {
      if (auto && _blocked) {
        showCampusToast(context, _status(MangaSyncStatus.blockedLocalMode));
        return;
      }
      if (_url.text.trim().isEmpty) {
        showCampusToast(context, '请先填写 WebDAV 地址');
        return;
      }
      final ok = await showCampusConfirm(
        context,
        title: auto ? '允许后台自动同步？' : '允许访问私有网络？',
        message: auto ? '后台维护可将加密快照上传到此书库。发生冲突时暂停，等待手动处理。' : '允许通过 HTTPS 访问此地址所在的私有网络。请仅连接你信任的服务器。',
        action: '允许',
      );
      if (!mounted || !ok) return;
    }
    setState(() {
      if (auto) {
        _auto = value;
      } else {
        _lan = value;
      }
      _dirty = true;
    });
  }

  Future<void> _toggleCompat(bool value) async {
    if (!_idle) return;
    if (value) {
      if (_url.text.trim().isEmpty) {
        showCampusToast(context, '请先填写 WebDAV 地址');
        return;
      }
      final ok = await showCampusConfirm(
        context,
        title: '兼容弱 ETag 网盘？',
        // 长文案：必须说明条件写入被拒后回退的并发风险。
        message: '手动推送前后会核对密文。条件写入被拒时可改用普通上传。弱校验下同时写入仍可能覆盖其他设备的快照。',
        action: '开启兼容',
      );
      if (!mounted || !ok) return;
    }
    setState(() {
      _compat = value;
      _dirty = true;
    });
  }

  Future<void> _remove(BuildContext anchor) async {
    final chosen = await showCampusMenu<bool>(
      anchor,
      items: const [CampusMenuItem(value: true, label: '移除配置', icon: CampusIcons.delete, destructive: true)],
    );
    if (!mounted || chosen != true) return;
    await _run('移除配置', () async {
      final ok = await showCampusConfirm(
        context,
        title: '移除 WebDAV 配置？',
        message: '删除本机登录凭据并停止自动同步，保留本机密钥和远端文件。',
        action: '移除',
        destructive: true,
      );
      if (!ok || !mounted) return null;
      await widget.service.workspace.removeWebDavConfig();
      return '配置已移除';
    });
  }

  Future<String?> _key({required bool generate, required bool replace}) async {
    if (replace) {
      final ok = await showCampusConfirm(
        context,
        title: '替换当前密钥？',
        // 长文案：密钥更换会影响旧文件恢复和自动同步，必须确认。
        message: '自动同步将关闭。没有原恢复码，将无法再打开以旧密钥加密的备份和远端快照。',
        action: '确认替换',
        destructive: true,
      );
      if (!ok || !mounted) return null;
    }
    final workspace = widget.service.workspace;
    if (!generate) {
      final code = await showMangaSecretSheet(context, title: '导入恢复码', label: '恢复码');
      if (code == null || !mounted) return null;
      await workspace.importSyncKey(code.trim());
      return '恢复码已导入';
    }
    // PIN 锁屏返回会用 popUntil 清栈，绕过 PopScope。确认前只保留内存中的候选码，
    // 不调用会立即替换密钥、重置同步状态的 generateSyncKey。
    if (_pinLocked || ModalRoute.isCurrentOf(context) != true) return null;
    final code = MangaSyncKey.generate().recoveryCode;
    final saved = await _showRecoveryCode(code);
    if (saved == null || !mounted || ModalRoute.isCurrentOf(context) != true) return null;
    if (!saved) return '已取消生成密钥';
    await workspace.importSyncKey(code);
    return '已生成加密密钥';
  }

  Future<bool?> _showRecoveryCode(String code) {
    var confirming = false;
    return showCampusDialog<bool>(
      context: context,
      barrierDismissible: false,
      builder: (dialog) => PopScope<bool>(
        canPop: false,
        onPopInvokedWithResult: (popped, _) async {
          if (popped || confirming || _pinLocked) return;
          confirming = true;
          final discard = await showCampusConfirm(
            dialog,
            title: '放弃保存恢复码？',
            message: '将取消生成新密钥，当前密钥和同步设置保持不变。',
            cancel: '继续查看',
            action: '放弃保存',
            destructive: true,
          );
          confirming = false;
          if (discard && !_pinLocked && dialog.mounted && ModalRoute.of(dialog)?.isCurrent == true) Navigator.pop(dialog, false);
        },
        child: CampusPrivacyGuard(
          child: CampusGlassDialog(
            scrollable: true,
            title: Row(
              children: [
                const Expanded(child: BalancedText('保存一次性恢复码')),
                IconButton(
                  tooltip: '关闭',
                  onPressed: () => Navigator.maybePop(dialog),
                  icon: const CampusIcon(CampusIcons.close),
                ),
              ],
            ),
            content: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              spacing: CampusGap.medium,
              children: [
                const BalancedText('仅显示一次。请离线妥善保存，确认后才启用新密钥。'),
                Text(code, textAlign: TextAlign.center, style: Theme.of(dialog).textTheme.titleMedium),
                mangaAction('复制恢复码', CampusIcons.copy, () async {
                  if (_pinLocked || ModalRoute.of(dialog)?.isCurrent != true) return;
                  try {
                    await Clipboard.setData(ClipboardData(text: code));
                    if (dialog.mounted) showCampusToast(dialog, '已复制，请妥善保管并及时清空剪贴板');
                  } catch (error, stack) {
                    if (dialog.mounted) showMangaError(dialog, error, stack, message: '复制失败，请手动记录');
                  }
                }),
              ],
            ),
            actions: [
              mangaAction('我已保存', CampusIcons.check, () {
                if (!confirming && !_pinLocked && ModalRoute.of(dialog)?.isCurrent == true) Navigator.pop(dialog, true);
              }, primary: true),
            ],
          ),
        ),
      ),
    );
  }

  Future<MangaSyncResolution?> _resolve(MangaSyncConflict conflict, MangaWebDavSummary summary) {
    String time(DateTime? instant) => instant == null ? '未知' : formatCampusRelative(instant.toUtc().toIso8601String());
    return showCampusSheet<MangaSyncResolution>(
      context: context,
      builder: (sheet) {
        void choose(MangaSyncResolution resolution) => Navigator.pop(sheet, resolution);
        final text = Theme.of(sheet).textTheme;
        return MangaSheet(
          title: '快照冲突',
          child: SingleChildScrollView(
            padding: const EdgeInsets.fromLTRB(CampusGap.large, CampusGap.tight, CampusGap.large, CampusGap.large),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              spacing: CampusGap.tight,
              children: [
                Text('本机  ${conflict.localMangaCount} 本，${conflict.localChapterCount} 章', style: text.titleMedium),
                Text('上次同步  ${time(summary.lastSyncedAt)}\nETag  ${conflict.localEtag ?? '无'}', style: text.bodyMedium),
                const SizedBox(height: CampusGap.small),
                Text(
                  conflict.remoteCreatedAt == null
                      ? '远端摘要不可用'
                      : '远端  ${conflict.remoteMangaCount} 本，${conflict.remoteChapterCount} 章',
                  style: text.titleMedium,
                ),
                Text(
                  '创建时间  ${time(conflict.remoteCreatedAt)}\nETag  ${conflict.remoteEtag.isEmpty ? '无' : conflict.remoteEtag}',
                  style: text.bodyMedium,
                ),
                if (conflict.remoteSnapshotSha256 case final digest?) Text('远端密文摘要  ${digest.substring(0, 12)}', style: text.bodyMedium),
                if (conflict.remoteKeyFingerprint.isNotEmpty) Text('远端密钥指纹  ${conflict.remoteKeyFingerprint}', style: text.bodyMedium),
                const SizedBox(height: CampusGap.small),
                if (conflict.remoteEtag.isNotEmpty || conflict.remoteSnapshotSha256 != null) ...[
                  mangaAction('以远端合并', CampusIcons.download, () => choose(MangaSyncResolution.applyRemoteMerge), primary: true),
                  mangaAction('使用远端', CampusIcons.sync, () => choose(MangaSyncResolution.useRemote)),
                ],
                mangaAction('用本机覆盖远端', CampusIcons.send, () => choose(MangaSyncResolution.keepLocalForcePush)),
                mangaAction('取消', CampusIcons.close, () => choose(MangaSyncResolution.cancel)),
              ],
            ),
          ),
        );
      },
    );
  }

  Future<String?> _sync(MangaWebDavSummary summary, {bool push = false, bool pull = false}) async {
    final workspace = widget.service.workspace;
    if (pull) {
      final ok = await showCampusConfirm(context, title: '拉取并合并远端快照？', message: '会更新本机书库、阅读偏好和进度，不会自动启用仓库或后台开关。', action: '确认合并');
      if (!mounted || !ok) return null;
    }
    var result = await workspace.syncWebDav(pushOnly: push, pullOnly: pull);
    while (mounted && result.status == MangaSyncStatus.conflict && result.conflict != null) {
      final conflict = result.conflict!;
      final choice = await _resolve(conflict, summary);
      if (choice != null && choice != MangaSyncResolution.cancel) {
        if (!mounted) return null;
        if (choice != MangaSyncResolution.applyRemoteMerge) {
          final local = choice == MangaSyncResolution.keepLocalForcePush;
          final ok = await showCampusConfirm(
            context,
            title: local ? '确认覆盖远端？' : '确认使用远端？',
            message: local ? '当前远端快照将被本机数据替换，可能丢失其他设备的记录。' : '同一书章的笔记、收藏、进度和书签将以远端为准，保留本机独有书目。',
            action: '覆盖',
            destructive: true,
          );
          if (!mounted || !ok) {
            await workspace.syncWebDav(resolution: MangaSyncResolution.cancel, confirmedConflict: conflict);
            return '已取消覆盖';
          }
        }
        result = await workspace.syncWebDav(resolution: choice, confirmedConflict: conflict);
      } else {
        await workspace.syncWebDav(resolution: MangaSyncResolution.cancel, confirmedConflict: conflict);
        return '已取消同步';
      }
    }
    if (mounted && result.status == MangaSyncStatus.downloaded) widget.service.refresh(restored: true);
    return result.message.isEmpty ? _status(result.status) : result.message;
  }

  Widget _field(String label, TextEditingController controller, {bool password = false, String? helper}) => Padding(
    padding: EdgeInsets.only(top: campusFieldGap(context)),
    child: TextField(
      controller: controller,
      enabled: _idle,
      keyboardType: controller == _url ? TextInputType.url : null,
      textInputAction: password ? TextInputAction.done : TextInputAction.next,
      obscureText: password,
      enableSuggestions: false,
      enableIMEPersonalizedLearning: false,
      autocorrect: false,
      decoration: InputDecoration(labelText: label, helperText: helper, helperMaxLines: 2),
      onChanged: (_) => setState(() {
        _dirty = true;
        if (controller == _url) _lan = false;
        if (!password) {
          _password.clear();
          _auto = false;
          _compat = false;
        }
      }),
    ),
  );

  Widget _button(
    String label,
    IconData icon,
    Future<String?> Function() action, {
    bool enabled = true,
    bool primary = false,
    bool reload = true,
  }) => mangaAction(
    label,
    icon,
    enabled && _idle ? () => _run(label, action, reload: reload) : null,
    primary: primary,
    busy: _busy == label,
  );

  Future<void> _syncMenu(BuildContext anchor, MangaWebDavSummary summary) async {
    final push = await showCampusMenu<bool>(
      anchor,
      items: const [
        CampusMenuItem(value: true, label: '推送', icon: CampusIcons.send),
        CampusMenuItem(value: false, label: '拉取', icon: CampusIcons.download),
      ],
    );
    if (push == null || !mounted || _blocked || _dirty) return;
    await _run(push ? '推送' : '拉取', () => _sync(summary, push: push, pull: !push));
  }

  Widget _panel(String title, IconData icon, bool open, VoidCallback toggle, List<Widget> children, {Widget? trailing}) =>
      CampusSurface(
        margin: const EdgeInsets.only(top: CampusGap.medium),
        padding: EdgeInsets.zero,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Semantics(
              expanded: open,
              child: MangaSettingRow(
                icon: icon,
                label: title,
                trailing: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    if (open) ?trailing,
                    CampusIcon(open ? CampusIcons.collapse : CampusIcons.expand, color: CampusPalette.of(context).onSurfaceVariant),
                  ],
                ),
                onTap: _idle ? toggle : null,
              ),
            ),
            if (open)
              Padding(
                padding: const EdgeInsets.fromLTRB(CampusGap.large, 0, CampusGap.large, CampusGap.large),
                child: ListTileTheme(
                  data: Theme.of(context).listTileTheme,
                  child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: children),
                ),
              ),
          ],
        ),
      );

  Widget _content(MangaWebDavSummary summary) {
    final keyed = summary.keyFingerprint.isNotEmpty;
    // 与网关 _withCredentials 一致。开关变化不影响凭据，改回原目标仍可留空沿用。
    final username = _user.text.trim();
    final reusePassword = username.isNotEmpty &&
        summary.configured &&
        username == summary.username &&
        _path.text.trim() == summary.remotePath &&
        _url.text.trim() == _serverUrl(summary);
    final needsPassword = !reusePassword && username.isNotEmpty && _password.text.isEmpty;
    final passwordHint = switch ((reusePassword, needsPassword, summary.configured)) {
      (true, _, _) => '留空沿用原密码',
      (_, true, true) => '请重新填写密码',
      (_, true, false) => '请填写密码',
      _ => null,
    };
    final available = summary.configured && !_dirty && keyed && !_blocked && _idle;
    final syncing = const ['立即同步', '推送', '拉取'].contains(_busy);
    final status = _blocked ? MangaSyncStatus.blockedLocalMode : summary.lastStatus;
    final text = Theme.of(context).textTheme;
    final attention = text.bodyMedium?.copyWith(color: CampusPalette.of(context).attentionText);
    return SingleChildScrollView(
      padding: campusScrollPadding(context, const EdgeInsets.all(CampusGap.large)),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          CampusSurface(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Row(
                  children: [
                    Expanded(child: BalancedText(_status(status), style: text.titleMedium)),
                    Builder(
                      builder: (anchor) => IconButton(
                        tooltip: '同步操作',
                        onPressed: available ? () => _syncMenu(anchor, summary) : null,
                        icon: const CampusIcon(CampusIcons.manage),
                      ),
                    ),
                  ],
                ),
                Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  spacing: CampusGap.tight,
                  children: [
                    if (summary.lastSyncedAt case final time?)
                      Text('上次同步  ${formatCampusRelative(time.toUtc().toIso8601String())}', style: text.bodyMedium)
                    else
                      BalancedText('含未收藏书目、笔记与历史，服务器可见时间、数量与密钥指纹。', style: text.bodyMedium),
                    if (summary.remote?.kind == MangaRemoteValidatorKind.weakCompat)
                      BalancedText('已核对远端密文，弱校验更新需手动推送。', style: text.bodyMedium),
                    if (summary.lastError.isNotEmpty) Text(summary.lastError, style: attention),
                    if (_dirty) Text('请先保存配置。', style: text.bodyMedium),
                  ],
                ),
                const SizedBox(height: CampusGap.medium),
                FilledButton(
                  style: campusProminent,
                  onPressed: available ? () => _run('立即同步', () => _sync(summary)) : null,
                  child: CampusBusyContent(
                    busy: syncing,
                    label: '立即同步',
                    busyLabel: switch (_busy) { '推送' => '推送中', '拉取' => '拉取中', _ => '同步中' },
                    icon: const CampusIcon(CampusIcons.sync),
                  ),
                ),
              ],
            ),
          ),
          _panel(
            '服务器配置',
            CampusIcons.web,
            _serverOpen,
            () => setState(() => _serverOpen = !_serverOpen),
            [
              _field('HTTPS 地址', _url),
              _field('远端目录', _path),
              _field('用户名', _user),
              _field('密码', _password, password: true, helper: passwordHint),
              const SizedBox(height: CampusGap.small),
              IgnorePointer(
                ignoring: !_idle,
                child: Column(
                  children: [
                    CampusSwitchTile(title: const Text('允许私有网络'), contentPadding: EdgeInsets.zero, value: _lan, onChanged: _toggle),
                    CampusSwitchTile(
                      title: const Text('兼容弱 ETag 网盘'),
                      contentPadding: EdgeInsets.zero,
                      value: _compat,
                      onChanged: _toggleCompat,
                    ),
                    CampusSwitchTile(
                      title: const Text('自动同步'),
                      contentPadding: EdgeInsets.zero,
                      value: _auto,
                      onChanged: (v) {
                        if (v && !keyed) {
                          showCampusToast(context, _dirty ? '请先保存配置并设置密钥' : '请先生成或导入密钥');
                          return;
                        }
                        _toggle(v, auto: true);
                      },
                    ),
                  ],
                ),
              ),
              const SizedBox(height: CampusGap.small),
              Wrap(
                spacing: CampusGap.small,
                runSpacing: CampusGap.small,
                children: [
                  _button(
                    '测试连接',
                    CampusIcons.web,
                    () async {
                      await widget.service.workspace.testWebDavConnection(_config());
                      return '连接成功';
                    },
                    enabled: !_blocked && !needsPassword,
                    reload: false,
                  ),
                  _button('保存配置', CampusIcons.check, () async {
                    await widget.service.workspace.saveWebDavConfig(_config());
                    return '配置已保存';
                  }, enabled: !needsPassword, primary: _dirty),
                ],
              ),
            ],
            trailing: summary.configured
                ? Builder(
                    builder: (anchor) => IconButton(
                      tooltip: '配置操作',
                      icon: const CampusIcon(CampusIcons.manage),
                      onPressed: _idle ? () => _remove(anchor) : null,
                    ),
                  )
                : null,
          ),
          _panel('密钥管理', CampusIcons.key, _keyOpen, () => setState(() => _keyOpen = !_keyOpen), [
            const SizedBox(height: CampusGap.tight),
            Text(keyed ? '密钥指纹  ${summary.keyFingerprint}' : '尚未设置密钥', style: text.bodyMedium),
            const SizedBox(height: CampusGap.medium),
            Wrap(
              spacing: CampusGap.small,
              runSpacing: CampusGap.small,
              children: [
                _button('生成密钥', CampusIcons.key, () => _key(generate: true, replace: keyed), enabled: !_dirty),
                _button('导入恢复码', CampusIcons.installFile, () => _key(generate: false, replace: keyed), enabled: !_dirty),
              ],
            ),
          ]),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final network = widget.runtime.network;
    const title = 'WebDAV 加密同步';
    final media = MediaQuery.of(context);
    final room = media.size.width - media.padding.horizontal - kToolbarHeight - CampusGap.large;
    return MangaToolPage(
      title: campusTextWidth(context, title, style: Theme.of(context).textTheme.titleLarge) <= room ? title : '加密同步',
      maxWidth: 620,
      saving: !_idle,
      future: _ready ??= _load(),
      retry: () => setState(() {
        _ready = null;
      }),
      content: (summary) => network is Listenable
          ? ListenableBuilder(listenable: network as Listenable, builder: (_, _) => _content(summary))
          : _content(summary),
    );
  }
}
