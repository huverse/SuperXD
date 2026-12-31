import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'package:superxd/domain/campus_clock.dart';
import 'package:superxd/domain/campus_log.dart';
import 'package:superxd/domain/manga_maintenance_models.dart';
import 'package:superxd/domain/manga_remote_models.dart';
import 'package:superxd/domain/manga_sync_models.dart';
import 'package:superxd/domain/network_policy.dart';
import 'package:superxd/theme/campus_glass_button.dart';
import 'package:superxd/theme/campus_glass_menu.dart';
import 'package:superxd/theme/campus_icons.dart';
import 'package:superxd/theme/campus_loading.dart';
import 'package:superxd/theme/campus_palette.dart';
import 'package:superxd/theme/campus_setting_row.dart';
import 'package:superxd/theme/campus_smart_reach.dart';
import 'package:superxd/theme/campus_surface.dart';
import 'package:superxd/theme/campus_theme.dart';
import 'package:superxd/theme/campus_tokens.dart';
import 'package:superxd/theme/campus_transitions.dart';
import 'package:superxd/theme/campus_typesetting.dart';
import 'package:superxd/toolbox/endpoint_route_sheet.dart';
import 'package:superxd/toolbox/manga/manga_chapter_download.dart' show mangaCanAct;
import 'package:superxd/toolbox/manga/manga_parts.dart';
import 'package:superxd/toolbox/manga/manga_service.dart';
import 'package:superxd/toolbox/manga/manga_setting_controls.dart';
import 'package:superxd/toolbox/manga/manga_ui.dart';
import 'package:superxd/toolbox/toolbox_runtime.dart';

/// 从更多页经 pushMangaPrivate 进入，凭据与一次性恢复码在退出动画结束前保持保护。
class MangaSyncPage extends StatelessWidget {
  const MangaSyncPage({super.key, required this.runtime, required this.service});

  final ToolboxRuntime runtime;
  final MangaService service;

  @override
  Widget build(BuildContext context) => _SyncEditor(key: ObjectKey(service), runtime: runtime, service: service);
}

// 服务变更后销毁旧控制器和在途操作的上下文，避免跨书库沿用密码草稿。
class _SyncEditor extends StatefulWidget {
  const _SyncEditor({required super.key, required this.runtime, required this.service});

  final ToolboxRuntime runtime;
  final MangaService service;

  @override
  State<_SyncEditor> createState() => _MangaSyncPageState();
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

enum _Refresh { config, key, none }

class _MangaSyncPageState extends State<_SyncEditor> {
  final _url = TextEditingController();
  final _path = TextEditingController();
  final _user = TextEditingController();
  final _password = TextEditingController();
  bool _lan = false;
  bool _auto = false;
  bool _compat = false;
  final _serverPanel = GlobalKey();
  final _keyPanel = GlobalKey();
  final _passwordField = GlobalKey();
  bool _confirming = false;
  bool _passwordVisible = false;
  bool _refreshKey = false;
  MangaWebDavSummary? _saved;
  bool _serverOpen = false;
  bool _keyOpen = false;
  String? _busy;
  Future<MangaWebDavSummary>? _ready;

  bool get _blocked => widget.runtime.network?.allows(NetworkService.mangaSync) == false;
  bool get _idle => _busy == null;
  bool get _pinLocked => !mounted || widget.service.mangaPinEnabled && !widget.service.mangaUnlocked;
  bool get _current => !_pinLocked && ModalRoute.isCurrentOf(context) == true;
  (int, int) get _revision => (widget.service.lockRevision, widget.service.restoreRevision);

  bool get _dirty {
    final saved = _saved;
    return saved != null && (
      _url.text.trim() != _serverUrl(saved) ||
      _path.text.trim() != saved.remotePath ||
      _user.text.trim() != saved.username ||
      _password.text.isNotEmpty ||
      _lan != saved.allowPrivateNetwork ||
      _auto != saved.autoSyncEnabled ||
      _compat != saved.allowWeakEtagCompat
    );
  }

  void _back() {
    if (_idle && _current && !_confirming) Navigator.maybePop(context);
  }

  Future<void> _confirmDiscard() async {
    if (!_dirty || !_idle || !_current || _confirming) return;
    final revision = _revision;
    _confirming = true;
    try {
      final discard = await showCampusConfirm(
        context,
        title: '放弃未保存的配置？',
        message: '本次修改尚未保存，离开后需要重新填写。',
        cancel: '继续编辑',
        action: '放弃',
        destructive: true,
      );
      if (discard && mounted && _current && _idle && _revision == revision) {
        Navigator.pop(context);
      }
    } finally {
      _confirming = false;
    }
  }

  late final AppLifecycleListener _visibility;

  @override
  void initState() {
    super.initState();
    _visibility = AppLifecycleListener(onInactive: () {
      if (_passwordVisible) setState(() => _passwordVisible = false);
    });
  }

  @override
  void dispose() {
    _visibility.dispose();
    for (final controller in [_url, _path, _user, _password]) {
      controller.dispose();
    }
    super.dispose();
  }

  String _serverUrl(MangaWebDavSummary summary) => summary.serverUrl.isEmpty ? summary.serverOrigin : summary.serverUrl;

  Future<MangaWebDavSummary> _load() => readMangaData(() async {
    final service = widget.service;
    final summary = await service.workspace.webDavSummary();
    if (!mounted || service != widget.service) return summary;
    if (_refreshKey) {
      // 换密钥会撤销自动同步。指纹回读失败后的重试也不能用旧服务器覆盖草稿。
      if (summary.keyFingerprint != _saved?.keyFingerprint || !summary.autoSyncEnabled && _saved?.autoSyncEnabled == true) {
        _auto = false;
      }
      _refreshKey = false;
    } else {
      _url.text = _serverUrl(summary);
      _path.text = summary.remotePath;
      _user.text = summary.username;
      _password.clear();
      _passwordVisible = false;
      _lan = summary.allowPrivateNetwork;
      _auto = summary.autoSyncEnabled;
      _compat = summary.allowWeakEtagCompat;
    }
    // 返回拦截位于 FutureBuilder 外，回读后也要同步它的脏态。
    setState(() => _saved = summary);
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

  bool get _validServer {
    try {
      _config();
      return true;
    } on MangaException {
      return false;
    } on ArgumentError {
      // 正在输入的目录可能只包含一半的百分号编码。
      return false;
    }
  }

  void _reload(_Refresh refresh) {
    if (refresh == _Refresh.none) return;
    _refreshKey = refresh == _Refresh.key;
    if (!_refreshKey && mounted) {
      _saved = null;
      _password.clear();
      _passwordVisible = false;
    }
    _ready = null;
  }

  Future<void> _run(String label, Future<String?> Function() action, {_Refresh refresh = _Refresh.config}) async {
    if (!_idle || !_current) return;
    FocusScope.of(context).unfocus();
    setState(() {
      _busy = label;
      _passwordVisible = false;
    });
    try {
      final message = await action();
      if (mounted && message != null) {
        _reload(refresh);
        if (_current) showCampusToast(context, message);
      }
    } on MangaScheduleException catch (error, stack) {
      if (refresh == _Refresh.key) _auto = false;
      _reload(refresh);
      if (mounted && _current) {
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
      if (refresh == _Refresh.key) _reload(refresh);
      if (mounted && _current) {
        final fallback = switch (label) {
          '生成密钥' => '请核对密钥指纹，必要时重新导入恢复码',
          '导入恢复码' => '导入失败，请核对恢复码',
          '测试连接' || '保存配置' => '请检查 WebDAV 地址、目录、凭据和网络权限',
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

  // [人工决策-2026-12-24 17:20:00] 配置开关直接修改草稿，切换目标时重置，覆盖冲突仍需确认。
  void _toggle(bool value, VoidCallback edit) {
    if (!_idle) return;
    if (value && _url.text.trim().isEmpty) {
      showCampusToast(context, '请先填写 WebDAV 地址');
      return;
    }
    setState(edit);
  }

  Future<void> _remove(BuildContext anchor) async {
    final revision = _revision;
    final chosen = await showCampusMenu<bool>(
      anchor,
      items: const [CampusMenuItem(value: true, label: '移除配置', icon: CampusIcons.delete, destructive: true)],
    );
    if (!mounted || chosen != true || _revision != revision) return;
    await _run('移除配置', () async {
      final ok = await showCampusConfirm(
        context,
        title: '移除 WebDAV 配置？',
        message: '删除本机登录凭据并停止自动同步，保留本机密钥和远端文件。',
        action: '移除',
        destructive: true,
      );
      if (!ok || !mounted || !_current || _revision != revision) return null;
      await widget.service.workspace.removeWebDavConfig();
      return '配置已移除';
    });
  }

  Future<String?> _key({required bool generate, required bool replace}) async {
    final revision = _revision;
    final service = widget.service;
    final originalKey = _saved?.keyFingerprint;
    Future<bool> confirmReplacement() => showCampusConfirm(
      context,
      title: '替换当前密钥？',
      // 长文案：密钥更换会影响旧文件恢复和自动同步，必须确认。
      message: '自动同步将关闭。没有原恢复码，将无法再打开以旧密钥加密的备份和远端快照。',
      action: '确认替换',
      destructive: true,
    );
    if (replace && (!await confirmReplacement() || !mounted || !_current || _revision != revision)) return null;
    final workspace = service.workspace;
    if (!generate) {
      int? submitted;
      bool valid(BuildContext route) => mounted && identical(widget.service, service) &&
          mangaCanAct(route, service, revision.$2, lockRevision: submitted);
      final code = await showMangaSecretSheet(
        context, title: '导入恢复码', label: '恢复码',
        canSubmit: (sheet) {
          if (!valid(sheet)) return false;
          submitted = service.lockRevision;
          return true;
        },
      );
      if (code == null || submitted == null || !mounted || !valid(context)) return null;
      final key = (await workspace.webDavSummary()).keyFingerprint;
      if (!mounted || !valid(context)) return null;
      if (key.isNotEmpty && (!replace || submitted != revision.$1 || key != originalKey)) {
        if (!await confirmReplacement() || !mounted || !valid(context)) return null;
        if ((await workspace.webDavSummary()).keyFingerprint != key) return '密钥已变化，请重新导入';
        if (!mounted || !valid(context)) return null;
      }
      await workspace.importSyncKey(code.trim());
      _auto = false;
      return '恢复码已导入';
    }
    // PIN 锁屏返回会用 popUntil 清栈，绕过 PopScope。确认前只保留内存中的候选码，
    // 不调用会立即替换密钥、重置同步状态的 generateSyncKey。
    if (_pinLocked || ModalRoute.isCurrentOf(context) != true) return null;
    final code = MangaSyncKey.generate().recoveryCode;
    final saved = await _showRecoveryCode(code);
    if (saved == null || !mounted || !_current || widget.service.restoreRevision != revision.$2) return null;
    if (!saved) {
      showCampusToast(context, '已取消生成密钥');
      return null;
    }
    await workspace.importSyncKey(code);
    _auto = false;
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
                  constraints: mangaIconTarget,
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

  Future<MangaSyncResolution?> _resolve(MangaSyncConflict conflict, MangaWebDavSummary summary) =>
      showCampusSheet<MangaSyncResolution>(
        context: context,
        builder: (_) => _ConflictSheet(conflict: conflict, summary: summary),
      );

  Future<String?> _sync(MangaWebDavSummary summary, {bool push = false, bool pull = false}) async {
    if (_blocked || _dirty || summary != _saved || !summary.configured || summary.keyFingerprint.isEmpty) return null;
    final service = widget.service;
    final workspace = service.workspace;
    final revision = _revision;
    bool current() => _current && _revision == revision;
    Future<MangaSyncOutcome> sync([MangaSyncResolution? choice, MangaSyncConflict? conflict]) {
      Future<MangaSyncOutcome> run() => workspace.syncWebDav(
        pushOnly: choice == null && push, pullOnly: choice == null && pull, resolution: choice, confirmedConflict: conflict,
      );
      final receiving = choice == null ? pull : choice == MangaSyncResolution.applyRemoteMerge || choice == MangaSyncResolution.useRemote;
      if (!receiving) return run();
      // 合并完成后的临时文件回收也可能报错，只有明确未合并的结果才能跳过核对。
      return service.restorePreferences(run, changed: (outcome) => switch (outcome.status) {
        MangaSyncStatus.downloaded || MangaSyncStatus.failed || MangaSyncStatus.blockedLocalMode => true,
        _ => false,
      });
    }
    var result = await sync();
    while (result.status == MangaSyncStatus.conflict && result.conflict != null) {
      final conflict = result.conflict!;
      final choice = current() ? await _resolve(conflict, summary) : null;
      if (mounted && current() && choice != null && choice != MangaSyncResolution.cancel) {
        if (choice != MangaSyncResolution.applyRemoteMerge) {
          final local = choice == MangaSyncResolution.keepLocalForcePush;
          final ok = await showCampusConfirm(
            context,
            title: local ? '确认覆盖远端？' : '确认使用远端？',
            message: local ? '当前远端快照将被本机数据替换，可能丢失其他设备的记录。' : '同一书章的笔记、收藏、进度和书签将以远端为准，保留本机独有书目。',
            action: '覆盖',
            destructive: true,
          );
          if (!mounted || !current() || !ok) {
            await workspace.syncWebDav(resolution: MangaSyncResolution.cancel, confirmedConflict: conflict);
            return '已取消覆盖';
          }
        }
        result = await sync(choice, conflict);
      } else {
        await workspace.syncWebDav(resolution: MangaSyncResolution.cancel, confirmedConflict: conflict);
        return '已取消同步';
      }
    }
    return result.message.isEmpty ? _status(result.status) : result.message;
  }

  Widget _field(String label, TextEditingController controller, {bool password = false, String? helper}) => Padding(
    key: password ? _passwordField : null,
    padding: EdgeInsets.only(top: campusFieldGap(context)),
    child: TextField(
      controller: controller,
      enabled: _idle,
      keyboardType: controller == _url ? TextInputType.url : null,
      textInputAction: password ? TextInputAction.done : TextInputAction.next,
      obscureText: password && !_passwordVisible,
      enableSuggestions: false,
      enableIMEPersonalizedLearning: false,
      autocorrect: false,
      decoration: InputDecoration(
        labelText: label,
        helperText: helper,
        helperMaxLines: 3,
        suffixIcon: password
            ? SizedBox.square(
                dimension: kMinInteractiveDimension,
                child: IconButton(
                  tooltip: _passwordVisible ? '隐藏密码' : '显示密码',
                  onPressed: _idle ? () => setState(() => _passwordVisible = !_passwordVisible) : null,
                  icon: CampusIcon(_passwordVisible ? CampusIcons.eyeClosed : CampusIcons.eye),
                ),
              )
            : null,
      ),
      onChanged: (_) => setState(() {
        if (controller == _url) _lan = false;
        if (!password) {
          _password.clear();
          _passwordVisible = false;
          _auto = false;
          _compat = false;
        }
      }),
    ),
  );

  Future<void> _syncMenu(BuildContext anchor, MangaWebDavSummary summary) async {
    final revision = _revision;
    final push = await showCampusMenu<bool>(
      anchor,
      items: const [
        CampusMenuItem(value: true, label: '推送', icon: CampusIcons.send),
        CampusMenuItem(value: false, label: '拉取并合并', icon: CampusIcons.download),
      ],
    );
    if (push == null || !mounted || _blocked || _dirty || _revision != revision) return;
    await _run(push ? '推送' : '拉取', () => _sync(summary, push: push, pull: !push));
  }

  void _reveal(GlobalKey<State<StatefulWidget>> target) {
    FocusScope.of(context).unfocus();
    setState(() {
      if (target == _keyPanel) {
        _keyOpen = true;
      } else {
        _serverOpen = true;
      }
    });
    WidgetsBinding.instance.addPostFrameCallback((_) {
      final panel = target.currentContext;
      if (panel != null && _current) Scrollable.ensureVisible(panel);
    });
  }

  Widget _option(String title, IconData icon, bool value, ValueChanged<bool> change, {String? warning}) =>
      mangaSettingToggle(title, icon, value, _idle ? change : null, subtitle: warning, subtitleWarning: warning != null);

  Widget _panel(Key key, String title, IconData icon, bool open, VoidCallback toggle, List<Widget> rows) =>
      Padding(
        key: key,
        padding: const EdgeInsets.only(top: CampusGap.medium),
        child: CampusSettingGroup(rows: [
          Semantics(
            expanded: open,
            child: CampusSettingRow(
              icon: icon,
              title: title,
              trailing: CampusIcon(open ? CampusIcons.collapse : CampusIcons.expand, color: CampusPalette.of(context).onSurfaceVariant),
              onTap: _idle ? toggle : null,
            ),
          ),
          if (open) ...rows,
        ]),
      );

  Widget _statusCard(MangaWebDavSummary summary, {required bool available, required bool valid}) {
    final status = _blocked ? MangaSyncStatus.blockedLocalMode : summary.lastStatus;
    final text = Theme.of(context).textTheme;
    final palette = CampusPalette.of(context);
    final (label, tone, glyph) = switch (status) {
      MangaSyncStatus.failed => ('同步失败', palette.danger, CampusIcons.failed),
      MangaSyncStatus.keyMismatch => ('密钥不匹配', palette.danger, CampusIcons.key),
      MangaSyncStatus.conflict => ('快照冲突', palette.attentionText, CampusIcons.warning),
      MangaSyncStatus.blockedLocalMode => ('联网受限', palette.attentionText, CampusIcons.cloudOff),
      _ => (_status(status), palette.onSurfaceVariant, status == MangaSyncStatus.idle ? CampusIcons.sync : CampusIcons.success),
    };
    final detail = switch (status) {
      MangaSyncStatus.blockedLocalMode => _status(status),
      _ when summary.lastError.isNotEmpty => summary.lastError,
      MangaSyncStatus.failed => '请检查配置与网络',
      MangaSyncStatus.keyMismatch => '请导入对应的恢复码',
      MangaSyncStatus.conflict => '远端已变更，请核对',
      _ => '',
    };
    return CampusSurface(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        spacing: CampusGap.tight,
        children: [
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              Flexible(child: EndpointStatusPill(label, tone: tone, icon: glyph)),
              if (available)
                Builder(
                  builder: (anchor) => IconButton(
                    constraints: mangaIconTarget,
                    tooltip: '同步操作',
                    onPressed: _idle ? () => _syncMenu(anchor, summary) : null,
                    icon: const CampusIcon(CampusIcons.manage),
                  ),
                ),
            ],
          ),
          if (detail.isNotEmpty) BalancedText(detail, style: text.bodyMedium?.copyWith(color: tone)),
          if (summary.lastSyncedAt case final time?)
            Text('上次同步  ${formatCampusRelative(time.toUtc().toIso8601String())}', style: text.bodyMedium)
          else
            LayoutBuilder(builder: (context, box) {
              const content = '含未收藏书目、笔记与历史';
              const metadata = '服务器可见时间、数量与密钥指纹。';
              const note = '$content，$metadata';
              final layout = campusTextPainter(context, note, style: text.bodyMedium, maxWidth: box.maxWidth, maxLines: 4);
              final split = layout.didExceedMaxLines;
              layout.dispose();
              if (!split) return BalancedText(note, style: text.bodyMedium);
              // 特大字号下按披露对象分句平衡换行。
              return Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  BalancedText('$content。', style: text.bodyMedium),
                  BalancedText(metadata, style: text.bodyMedium),
                ],
              );
            }),
          if (summary.remote?.kind == MangaRemoteValidatorKind.weakCompat)
            BalancedText('已核对远端密文，弱校验更新需手动推送。', style: text.bodyMedium),
          if (_dirty && valid && summary.keyFingerprint.isNotEmpty) Text('请先保存配置。', style: text.bodyMedium),
        ],
      ),
    );
  }

  Widget _server(MangaWebDavSummary summary, {required bool keyed, required bool valid, required String? passwordHint}) =>
      _panel(_serverPanel, '服务器配置', CampusIcons.web, _serverOpen, () => setState(() {
        _serverOpen = !_serverOpen;
        _passwordVisible = false;
      }), [
        Padding(
          padding: const EdgeInsets.fromLTRB(CampusGap.large, 0, CampusGap.large, CampusGap.large),
          child: Column(children: [
            _field('WebDAV 地址', _url),
            _field('远端目录', _path),
            _field('用户名', _user),
            _field('密码', _password, password: true, helper: passwordHint),
          ]),
        ),
        _option(
          '允许私有网络', CampusIcons.web, _lan, (v) => _toggle(v, () => _lan = v),
          warning: _url.text.trim().toLowerCase().startsWith('http://') ? '局域网 HTTP 会明文传输账号凭据' : null,
        ),
        _option(
          '兼容弱 ETag 网盘', CampusIcons.shieldAlert, _compat, (v) => _toggle(v, () => _compat = v),
          warning: _compat ? '同时写入可能覆盖其他设备的快照' : null,
        ),
        _option('自动同步', CampusIcons.sync, _auto, (v) {
          if (v && !keyed) {
            showCampusToast(context, '请先生成或导入密钥');
            return;
          }
          if (v && _blocked) {
            showCampusToast(context, _status(MangaSyncStatus.blockedLocalMode));
            return;
          }
          _toggle(v, () => _auto = v);
        }),
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: CampusGap.large, vertical: CampusGap.small),
          child: Row(
            children: [
              Expanded(
                child: mangaAction(
                  '测试连接',
                  CampusIcons.web,
                  _idle && valid && !_blocked ? () => _run('测试连接', () async {
                    await widget.service.workspace.testWebDavConnection(_config());
                    return '连接成功';
                  }, refresh: _Refresh.none) : null,
                  busy: _busy == '测试连接',
                ),
              ),
              if (summary.configured)
                Builder(
                  builder: (anchor) => IconButton(
                    constraints: mangaIconTarget,
                    tooltip: '配置操作',
                    icon: const CampusIcon(CampusIcons.manage),
                    onPressed: _idle ? () => _remove(anchor) : null,
                  ),
                ),
            ],
          ),
        ),
      ]);

  Widget _keys(MangaWebDavSummary summary, {required bool keyed}) {
    Widget button(String label, IconData icon, {required bool generate}) => mangaAction(
      label,
      icon,
      _idle ? () => _run(label, () => _key(generate: generate, replace: keyed), refresh: _Refresh.key) : null,
      busy: _busy == label,
    );
    return _panel(_keyPanel, '密钥管理', CampusIcons.key, _keyOpen, () => setState(() => _keyOpen = !_keyOpen), [
      Padding(
        padding: const EdgeInsets.all(CampusGap.large),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          spacing: CampusGap.medium,
          children: [
            Text(keyed ? '密钥指纹  ${summary.keyFingerprint}' : '尚未设置密钥', style: Theme.of(context).textTheme.bodyMedium),
            Wrap(
              spacing: CampusGap.small,
              runSpacing: CampusGap.small,
              children: [
                button('生成密钥', CampusIcons.key, generate: true),
                button('导入恢复码', CampusIcons.installFile, generate: false),
              ],
            ),
          ],
        ),
      ),
    ]);
  }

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
    final valid = !needsPassword && _validServer;
    final available = summary.configured && !_dirty && keyed && !_blocked;
    final syncing = const ['立即同步', '推送', '拉取'].contains(_busy);
    final (label, icon, action) = switch ((valid, keyed, _dirty || !summary.configured)) {
      (false, _, _) => ('填写服务器', CampusIcons.web, () {
        if (_serverOpen && !needsPassword) showCampusToast(context, '请检查 WebDAV 地址、目录和登录信息');
        _reveal(needsPassword && _validServer ? _passwordField : _serverPanel);
      }),
      (_, false, _) => ('设置加密密钥', CampusIcons.key, () => _reveal(_keyPanel)),
      (_, _, true) => ('保存配置', CampusIcons.saveDraft, () => _run('保存配置', () async {
        await widget.service.workspace.saveWebDavConfig(_config());
        return '配置已保存';
      })),
      _ => ('立即同步', CampusIcons.sync, available ? () => _run('立即同步', () => _sync(summary)) : null),
    };
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Expanded(
          child: SingleChildScrollView(
            padding: const EdgeInsets.all(CampusGap.large),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                _statusCard(summary, available: available, valid: valid),
                _server(summary, keyed: keyed, valid: valid, passwordHint: passwordHint),
                _keys(summary, keyed: keyed),
              ],
            ),
          ),
        ),
        CampusToastAnchor(
          child: SafeArea(
            top: false,
            minimum: const EdgeInsets.fromLTRB(CampusGap.large, CampusGap.small, CampusGap.large, CampusGap.section),
            child: FilledButton(
              style: campusProminent,
              onPressed: _idle ? action : null,
              child: CampusBusyContent(
                busy: syncing || _busy == '保存配置',
                label: label,
                busyLabel: switch (_busy) {
                  '推送' => '推送中',
                  '拉取' => '拉取中',
                  '保存配置' => '保存中',
                  _ => '同步中',
                },
                icon: CampusIcon(icon),
              ),
            ),
          ),
        ),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    final network = widget.runtime.network;
    const title = 'WebDAV 加密同步';
    final media = MediaQuery.of(context);
    final room = media.size.width - media.padding.horizontal - kToolbarHeight - CampusGap.large;
    return PopScope<void>(
      canPop: !_dirty && _idle,
      onPopInvokedWithResult: (popped, _) {
        if (!popped) _confirmDiscard();
      },
      child: MangaEditingSwipe(
        onBack: _dirty && _idle ? _back : null,
        child: MangaToolPage(
          title: campusTextWidth(context, title, style: Theme.of(context).textTheme.titleLarge) <= room ? title : '加密同步',
          onBack: _back,
          saving: !_idle,
          future: _ready ??= _load(),
          retry: () {
            // 错误页没有底部锚点，先收起旧提示，避免回读后挡住保存按钮。
            hideCampusToast();
            setState(() {
              _ready = null;
            });
          },
          content: (summary) => network is Listenable
              ? ListenableBuilder(listenable: network as Listenable, builder: (_, _) => _content(summary))
              : _content(summary),
        ),
      ),
    );
  }
}

class _ConflictSheet extends StatefulWidget {
  const _ConflictSheet({required this.conflict, required this.summary});

  final MangaSyncConflict conflict;
  final MangaWebDavSummary summary;

  @override
  State<_ConflictSheet> createState() => _ConflictSheetState();
}

class _ConflictSheetState extends State<_ConflictSheet> {
  bool _expanded = false;

  void _choose(MangaSyncResolution choice) {
    if (ModalRoute.isCurrentOf(context) == true) Navigator.pop(context, choice);
  }

  Widget _comparison({required bool compact}) {
    final conflict = widget.conflict;
    final known = conflict.remoteCreatedAt != null;
    final text = Theme.of(context).textTheme;
    String time(DateTime? instant) => instant == null ? '未知' : formatCampusRelative(instant.toUtc().toIso8601String());
    String count(int value) => value.toString().replaceAllMapped(RegExp(r'(\d)(?=(\d{3})+$)'), (match) => '${match[1]},');
    final rows = [
      ('漫画', '${count(conflict.localMangaCount)} 本', known ? '${count(conflict.remoteMangaCount)} 本' : '未知'),
      ('章节', count(conflict.localChapterCount), known ? count(conflict.remoteChapterCount) : '未知'),
      ('时间', '上次同步\n${time(widget.summary.lastSyncedAt)}', known ? '创建于\n${time(conflict.remoteCreatedAt)}' : '未知'),
    ];
    Widget cell(String label, {bool header = false}) => Padding(
      padding: EdgeInsets.symmetric(vertical: compact ? 1 : CampusGap.tight),
      child: header
          ? Semantics(header: true, child: Text(label, style: text.titleMedium))
          : BalancedText(label, style: text.bodyMedium),
    );
    return LayoutBuilder(builder: (context, box) {
      final width = campusTextWidth(context, '漫画', style: text.bodyMedium) + CampusGap.medium;
      final stacked = (box.maxWidth - width - CampusGap.small) / 2 < 96;
      Widget table({bool remote = false}) => Table(
        defaultVerticalAlignment: TableCellVerticalAlignment.middle,
        border: TableBorder(horizontalInside: BorderSide(color: CampusPalette.of(context).outlineSubtle)),
        columnWidths: {0: FixedColumnWidth(width)},
        children: [
          TableRow(children: [
            const SizedBox.shrink(),
            if (!remote) cell('本机', header: true),
            if (!stacked || remote) cell('远端', header: true),
          ]),
          for (final (label, localValue, remoteValue) in rows)
            TableRow(children: [
              cell(label),
              if (!remote) cell(localValue),
              if (!stacked || remote) cell(remoteValue),
            ]),
        ],
      );
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        spacing: CampusGap.small,
        children: [
          table(),
          if (stacked) table(remote: true),
          if (!known) Text('远端摘要不可用', style: text.bodyMedium),
        ],
      );
    });
  }

  Widget _details() {
    final conflict = widget.conflict;
    final text = Theme.of(context).textTheme;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      spacing: CampusGap.tight,
      children: [
        Semantics(
          expanded: _expanded,
          child: CampusSettingRow(
            icon: CampusIcons.privacy,
            title: '校验信息',
            trailing: CampusIcon(_expanded ? CampusIcons.collapse : CampusIcons.expand),
            onTap: () => setState(() => _expanded = !_expanded),
          ),
        ),
        if (_expanded) ...[
          Text('本机 ETag  ${conflict.localEtag ?? '无'}', style: text.bodyMedium),
          Text('远端 ETag  ${conflict.remoteEtag.isEmpty ? '无' : conflict.remoteEtag}', style: text.bodyMedium),
          if (conflict.remoteSnapshotSha256 case final digest?)
            Text('远端密文摘要  $digest', style: text.bodyMedium),
          if (widget.summary.keyFingerprint.isNotEmpty)
            Text('本机密钥指纹  ${widget.summary.keyFingerprint}', style: text.bodyMedium),
          if (conflict.remoteKeyFingerprint.isNotEmpty)
            Text('远端密钥指纹  ${conflict.remoteKeyFingerprint}', style: text.bodyMedium),
        ],
      ],
    );
  }

  Widget _choice(MangaSyncResolution choice, String title, String description, IconData icon) {
    final primary = choice == MangaSyncResolution.applyRemoteMerge;
    final replace = choice == MangaSyncResolution.keepLocalForcePush;
    final palette = CampusPalette.of(context);
    final text = Theme.of(context).textTheme;
    final color = primary ? Colors.white : replace ? palette.danger : palette.primary;
    final child = Row(
      children: [
        CampusIcon(icon, color: color),
        const SizedBox(width: CampusGap.medium),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              BalancedText(title, style: text.titleMedium?.copyWith(color: color)),
              BalancedText(description, style: text.bodyMedium?.copyWith(color: primary ? color : palette.onSurfaceVariant)),
            ],
          ),
        ),
      ],
    );
    return primary
        ? FilledButton(style: campusProminent, onPressed: () => _choose(choice), child: child)
        : OutlinedButton(onPressed: () => _choose(choice), child: child);
  }

  @override
  Widget build(BuildContext context) {
    final conflict = widget.conflict;
    final canReceive = conflict.remoteEtag.isNotEmpty || conflict.remoteSnapshotSha256?.isNotEmpty == true;
    final choices = [
      if (canReceive) ...[
        _choice(MangaSyncResolution.applyRemoteMerge, '合并两端', '推荐，合并到本机', CampusIcons.mergeSchedule),
        _choice(MangaSyncResolution.useRemote, '以远端为准', '同一本书的进度和笔记用远端的', CampusIcons.download),
      ],
      _choice(MangaSyncResolution.keepLocalForcePush, '以本机为准', '替换远端快照', CampusIcons.send),
    ];
    return MangaSheet(
      title: '快照冲突',
      initialMaxFraction: .88,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(CampusGap.large, CampusGap.tight, CampusGap.large, CampusGap.large),
        child: LayoutBuilder(builder: (context, box) {
          // 矮屏或大字时允许选项随内容滚动，取消始终留在弹层底部。
          final size = MediaQuery.textScalerOf(context).scale(16);
          final pinChoices = box.maxHeight >= 480 && box.maxWidth >= 240 && size <= 21;
          final compact = pinChoices && box.maxWidth < 300 && size > 19;
          return Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            spacing: CampusGap.small,
            children: [
              Flexible(
                child: SingleChildScrollView(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    spacing: CampusGap.small,
                    children: [_comparison(compact: compact), _details(), if (!pinChoices) ...choices],
                  ),
                ),
              ),
              if (pinChoices) ...choices,
              mangaAction('取消', CampusIcons.close, () => _choose(MangaSyncResolution.cancel)),
            ],
          );
        }),
      ),
    );
  }
}
