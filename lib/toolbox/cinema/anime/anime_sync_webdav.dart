import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:path/path.dart' as path;
import 'package:path_provider/path_provider.dart';
import 'package:uuid/uuid.dart';

import 'package:superxd/domain/campus_log.dart';
import 'package:superxd/theme/campus_glass_button.dart';
import 'package:superxd/theme/campus_glass_controls.dart';
import 'package:superxd/theme/campus_glass_menu.dart';
import 'package:superxd/theme/campus_glass_tier.dart';
import 'package:superxd/theme/campus_icons.dart';
import 'package:superxd/theme/campus_loading.dart';
import 'package:superxd/theme/campus_palette.dart';
import 'package:superxd/theme/campus_progress_ring.dart';
import 'package:superxd/theme/campus_surface.dart';
import 'package:superxd/theme/campus_theme.dart';
import 'package:superxd/theme/campus_tokens.dart';
import 'package:superxd/theme/campus_transitions.dart';
import 'package:superxd/theme/campus_typesetting.dart';
import 'package:superxd/theme/scroll_edge_fade.dart';
import 'package:superxd/toolbox/cinema/anime/anime_service.dart';
import 'package:superxd/toolbox/cinema/anime/anime_sync_webdav_dialogs.dart';
import 'package:superxd/toolbox/cinema/anime/anime_sync_webdav_port.dart';
import 'package:superxd/toolbox/cinema/anime/player/anime_player_args.dart' show pickAnimeSidecar;
import 'package:superxd/toolbox/download/channel_file_publisher.dart';

class AnimeWebDavPanel extends StatefulWidget {
  const AnimeWebDavPanel({super.key, required this.service, required this.onBusy});

  final AnimeService service;
  final ValueChanged<bool> onBusy;

  @override
  State<AnimeWebDavPanel> createState() => _AnimeWebDavPanelState();
}

enum _Task { save, remove, generate, import, sync, probe, backup, restore }

class _AnimeWebDavPanelState extends State<AnimeWebDavPanel> {
  final _url = TextEditingController();
  final _username = TextEditingController();
  final _password = TextEditingController();
  AnimeWebDavProfile? _profile;
  bool _loading = true;
  bool _dirty = false;
  bool _open = false;
  bool _weakEtag = false;
  String? _lanOrigin;
  String? _status;
  _Task? _task;
  bool _prompting = false;

  AnimeWebDavPort? get _port => widget.service.ports.webDav;

  bool get _idle => _task == null;

  @override
  void initState() {
    super.initState();
    if (_port != null) unawaited(_load());
  }

  @override
  void dispose() {
    _url.dispose();
    _username.dispose();
    _password.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    try {
      final profile = await _port!.readWebDavProfile();
      if (!mounted) return;
      _profile = profile;
      _dirty = false;
      _open = profile.endpointUrl.isEmpty;
      _url.text = profile.endpointUrl;
      _username.text = profile.username;
      _password.clear();
      _weakEtag = profile.allowWeakEtag;
      _lanOrigin = profile.lanConsentOrigin;
    } catch (error, stack) {
      campusLog('[AnimeSync] action=profile errorType=${error.runtimeType}\n$stack');
      _profile = null;
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  Future<void> _run(_Task task, Future<String?> Function() apply) async {
    if (!_idle) return;
    FocusScope.of(context).unfocus();
    widget.onBusy(true);
    setState(() {
      _task = task;
      if (task == _Task.sync) _status = null;
    });
    try {
      final message = await apply();
      if (mounted && message != null) {
        _status = null;
        await _load();
        if (mounted) showCampusToast(context, message);
      }
    } catch (error, stack) {
      campusLog('[AnimeSync] action=webdav_${task.name} errorType=${error.runtimeType}\n$stack');
      if (!mounted) return;
      if (task != _Task.sync && error is! FormatException) await _load();
      if (!mounted) return;
      if (task == _Task.sync) {
        _status = '同步未完成，请核对网络和服务器配置';
      } else {
        showCampusToast(context, switch (task) {
          _Task.save => '请核对地址、局域网授权和登录信息',
          _Task.remove => '未确认移除，请核对服务器配置',
          _Task.import => '请检查恢复码和当前密钥指纹',
          _Task.probe => '连接失败，请检查联网设置、地址和凭据',
          _Task.backup => '导出未完成，请检查密钥和存储空间',
          _Task.restore => '恢复未完成，请检查备份和密钥指纹',
          _ => '生成未完成，请核对密钥指纹',
        });
      }
    } finally {
      if (mounted) {
        setState(() {
          _task = null;
          _prompting = false;
        });
        widget.onBusy(false);
      }
    }
  }

  bool get _reuse => _username.text.trim().isNotEmpty &&
      _profile!.username == _username.text.trim() &&
      _profile!.endpointUrl == _url.text.trim();

  Uri? get _endpoint {
    final raw = _url.text.trim();
    final uri = raw.length <= 2048 ? Uri.tryParse(raw) : null;
    if (uri == null || !const {'http', 'https'}.contains(uri.scheme) || uri.host.isEmpty ||
        uri.userInfo.isNotEmpty || uri.hasQuery || uri.hasFragment) {
      return null;
    }
    return uri;
  }

  Future<void> _toggle(bool value, {required bool lan}) async {
    if (!_idle) return;
    final origin = _endpoint?.origin;
    if (value) {
      if (origin == null) {
        showCampusToast(context, '请先填写完整的 WebDAV 地址');
        return;
      }
      final ok = await showCampusConfirm(
        context,
        title: lan ? '允许访问局域网？' : '兼容弱 ETag？',
        // 长文案：局域网授权绑定地址，需明确告知明文风险。
        message: lan
            ? '仅授权 $origin。若使用 HTTP，账号和密码会明文传输，请只连接可信服务器。'
            : '将额外核对密文，但同时写入仍可能覆盖其他设备的快照。',
        action: lan ? '允许' : '开启兼容',
      );
      if (!mounted || !ok || origin != _endpoint?.origin) return;
    }
    setState(() {
      if (lan) {
        _lanOrigin = value ? origin : null;
      } else {
        _weakEtag = value;
      }
      _dirty = true;
    });
  }

  Future<String?> _save() async {
    final endpoint = _endpoint;
    if (endpoint == null || endpoint.scheme != 'https' && _lanOrigin != endpoint.origin) {
      showCampusToast(context, '请填写 HTTPS 地址或确认局域网授权');
      return null;
    }
    if (!_reuse && _username.text.trim().isNotEmpty && _password.text.isEmpty) {
      showCampusToast(context, '请重新填写密码');
      return null;
    }
    if (_username.text.trim().isEmpty && _password.text.isNotEmpty) {
      showCampusToast(context, '请填写用户名');
      return null;
    }
    await _port!.saveWebDavConfig(
      endpointUrl: _url.text.trim(),
      username: _username.text.trim(),
      password: _reuse && _password.text.isEmpty ? null : _password.text,
      allowWeakEtag: _weakEtag,
      lanConsentOrigin: _lanOrigin,
    );
    return '已保存服务器配置';
  }

  Future<void> _remove(BuildContext anchor) async {
    final remove = await showCampusMenu<bool>(
      anchor,
      items: const [CampusMenuItem(value: true, label: '移除配置', icon: CampusIcons.delete, destructive: true)],
    );
    if (!mounted || remove != true) return;
    final confirmed = await showCampusConfirm(
      context,
      title: '移除 WebDAV 配置？',
      message: '仅删除本机服务器凭据，密钥与远端文件保留。',
      action: '移除',
      destructive: true,
    );
    if (mounted && confirmed) {
      await _run(_Task.remove, () async {
        await _port!.forgetWebDavConfig();
        return '已移除服务器配置';
      });
    }
  }

  Future<String?> _setKey({required bool generate}) async {
    final fingerprint = _profile!.keyFingerprint;
    if (!generate) setState(() => _prompting = true);
    final code = generate ? await _port!.generateWebDavCode() : await askAnimeWebDavCode(context);
    if (!mounted || code == null || ModalRoute.isCurrentOf(context) != true) return null;
    if (generate) setState(() => _prompting = true);
    if (fingerprint.isNotEmpty) {
      final replace = await showCampusConfirm(
        context,
        title: '替换当前密钥？',
        message: '没有原恢复码，将无法再打开旧密钥加密的快照。',
        action: '确认替换',
        destructive: true,
      );
      if (!mounted || !replace) return null;
    }
    if (generate && await showAnimeWebDavCode(context, code) != true) return null;
    if (!mounted || ModalRoute.isCurrentOf(context) != true) return null;
    setState(() => _prompting = false);
    await _port!.importWebDavCode(code, expectedFingerprint: fingerprint);
    return generate ? '已启用新密钥' : '已导入恢复码';
  }

  Future<String?> _sync() async {
    final service = widget.service;
    var result = await _port!.syncWebDav();
    while (result is AnimeWebDavConflict) {
      if (!mounted || ModalRoute.isCurrentOf(context) != true) return null;
      setState(() => _prompting = true);
      final choice = await resolveAnimeWebDavConflict(context, result);
      if (choice == null || !mounted || ModalRoute.isCurrentOf(context) != true) return null;
      setState(() => _prompting = false);
      result = await result.resolve(choice);
    }
    final report = result as AnimeWebDavReport;
    _status = switch (report.status) {
      AnimeWebDavStatus.upToDate => '已是最新',
      AnimeWebDavStatus.uploaded => '已上传加密快照',
      AnimeWebDavStatus.downloaded => '已恢复远端快照',
      AnimeWebDavStatus.merged => '已合并两端快照',
      AnimeWebDavStatus.wrongKey => '密钥不匹配，请导入对应的恢复码',
      AnimeWebDavStatus.strongEtagRequired => '服务器不支持强 ETag，请检查兼容设置',
      AnimeWebDavStatus.writeUnknown => '写入结果未知，请先核对远端',
      AnimeWebDavStatus.denied => '当前联网设置不允许同步',
    };
    if (report.manifestWarning) _status = '$_status，预览清单未更新';
    if ((report.status == AnimeWebDavStatus.downloaded || report.status == AnimeWebDavStatus.merged) &&
        !await service.load()) {
      _status = '$_status，本机列表刷新失败';
    }
    return null;
  }

  Future<String?> _backup(AnimeBackupPort port) async {
    final bytes = await port.exportBackup(_profile!.keyFingerprint);
    if (!mounted) return null;
    final directory = await (await getTemporaryDirectory()).createTemp('anime_export_');
    try {
      final filename = 'SuperXD_anime_${const Uuid().v4()}.zip';
      final file = await File(path.join(directory.path, filename)).writeAsBytes(bytes, flush: true);
      if (!mounted || ModalRoute.isCurrentOf(context) != true) return null;
      final uri = await ChannelFilePublisher().publishExternal(
        source: file.path,
        filename: filename,
        mimeType: 'application/zip',
      );
      return uri == null ? '已取消导出' : '已导出加密备份';
    } finally {
      try {
        await directory.delete(recursive: true);
      } catch (error, stack) {
        campusLog('[AnimeSync] action=discard_backup errorType=${error.runtimeType}\n$stack');
      }
    }
  }

  Future<String?> _restore(AnimeBackupPort port) async {
    final service = widget.service;
    final bytes = await pickAnimeSidecar(port.maxBackupBytes);
    if (bytes == null || !mounted) return null;
    final restore = await port.previewBackup(bytes, _profile!.keyFingerprint);
    if (!mounted || ModalRoute.isCurrentOf(context) != true) return null;
    setState(() => _prompting = true);
    final confirmed = await showCampusConfirm(
      context,
      title: '恢复动漫备份？',
      message: '本机追番、进度和同步偏好会被备份覆盖。账号和离线文件保留。',
      action: '覆盖本机',
      destructive: true,
    );
    if (!confirmed || !mounted || ModalRoute.isCurrentOf(context) != true) return null;
    setState(() => _prompting = false);
    await restore();
    return await service.load() ? '已恢复动漫备份' : '已恢复备份，本机列表刷新失败';
  }

  Widget _button(_Task task, String label, IconData icon, Future<String?> Function() apply, {bool enabled = true}) {
    final busy = _task == task && !_prompting;
    final prominent = _dirty ? task == _Task.save : task == _Task.sync;
    return FilledButton.icon(
      style: prominent ? campusProminent : null,
      onPressed: enabled && _idle ? () => _run(task, apply) : null,
      icon: busy ? CampusProgressRing(size: 24, child: CampusIcon(icon, size: 16)) : CampusIcon(icon, size: 20),
      label: Text(busy ? task == _Task.sync ? '正在同步' : '处理中' : label),
    );
  }

  Widget _field(TextEditingController controller, String label) {
    final password = controller == _password;
    return Padding(
      padding: EdgeInsets.only(top: campusFieldGap(context), bottom: CampusGap.small),
      child: TextField(
        controller: controller,
        enabled: _idle,
        keyboardType: controller == _url ? TextInputType.url : null,
        textInputAction: password ? TextInputAction.done : TextInputAction.next,
        obscureText: password,
        enableSuggestions: false,
        enableIMEPersonalizedLearning: false,
        autocorrect: false,
        decoration: InputDecoration(labelText: label, helperText: password && _reuse ? '留空沿用原密码' : null),
        onChanged: (_) => setState(() {
          _dirty = true;
          if (!password) {
            _password.clear();
            _weakEtag = false;
          }
          if (controller == _url) _lanOrigin = null;
        }),
      ),
    );
  }

  Widget _server() => CampusSurface(
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          children: [
            Expanded(
              child: TextButton.icon(
                onPressed: _idle ? () => setState(() => _open = !_open) : null,
                icon: CampusIcon(_open ? CampusIcons.collapse : CampusIcons.expand),
                label: const Text('服务器配置'),
              ),
            ),
            if (_profile!.endpointUrl.isNotEmpty)
              Builder(builder: (anchor) => IconButton(
                tooltip: '配置操作',
                onPressed: _idle ? () => _remove(anchor) : null,
                icon: _task == _Task.remove
                    ? const CampusProgressRing(size: 26, child: CampusIcon(CampusIcons.manage))
                    : const CampusIcon(CampusIcons.manage),
              )),
          ],
        ),
        if (_open) ...[
          _field(_url, 'WebDAV 地址'),
          _field(_username, '用户名'),
          _field(_password, '密码'),
          CampusGlassScope(
            mode: CampusGlassMode.off,
            capped: false,
            child: IgnorePointer(
              ignoring: !_idle,
              child: Column(
                children: [
                  CampusSwitchTile(
                    contentPadding: EdgeInsets.zero,
                    leading: const CampusIcon(CampusIcons.web),
                    title: const BalancedText('允许局域网'),
                    value: _lanOrigin != null,
                    onChanged: (value) => _toggle(value, lan: true),
                  ),
                  CampusSwitchTile(
                    contentPadding: EdgeInsets.zero,
                    leading: const CampusIcon(CampusIcons.shieldAlert),
                    title: const BalancedText('兼容弱 ETag'),
                    value: _weakEtag,
                    onChanged: (value) => _toggle(value, lan: false),
                  ),
                ],
              ),
            ),
          ),
          _button(_Task.save, '保存配置', CampusIcons.check, _save, enabled: _dirty),
        ],
      ],
    ),
  );

  Widget _content(AnimeWebDavProfile profile) {
    final keyed = profile.keyFingerprint.isNotEmpty;
    final ready = keyed && !_dirty && profile.endpointUrl.isNotEmpty && profile.syncAllowed;
    final text = Theme.of(context).textTheme;
    return CampusScrollFade(
      child: SingleChildScrollView(
        padding: campusScrollPadding(context, const EdgeInsets.all(CampusGap.large)),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          spacing: CampusGap.medium,
          children: [
            CampusSurface(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                spacing: CampusGap.small,
                children: [
                  Row(
                    spacing: CampusGap.small,
                    children: [
                      CampusIcon(CampusIcons.privacy, color: CampusPalette.of(context).primary),
                      Expanded(child: BalancedText('SXDW1 加密同步', style: text.titleMedium)),
                    ],
                  ),
                  BalancedText('追番、进度与偏好加密后同步到 SuperXD/anime/。', style: text.bodyMedium),
                  if (profile.endpointUrl.isNotEmpty && !_dirty)
                    Text(Uri.parse(profile.endpointUrl).origin, style: text.bodyMedium),
                  if (!profile.syncAllowed)
                    const BalancedText('当前联网设置不允许同步')
                  else if (_dirty)
                    const BalancedText('请先保存配置')
                  else if (_status case final status?)
                    Text(status),
                  _button(_Task.sync, '立即同步', CampusIcons.sync, _sync, enabled: ready),
                  if (_port case final AnimeBackupPort backup)
                    _button(_Task.probe, '测试连接', CampusIcons.web, () async {
                      await backup.testWebDavConnection();
                      return '已连接 WebDAV 目录';
                    }, enabled: !_dirty && profile.endpointUrl.isNotEmpty && profile.syncAllowed),
                ],
              ),
            ),
            _server(),
            CampusSurface(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                spacing: CampusGap.medium,
                children: [
                  Text('加密密钥', style: text.titleMedium),
                  Text(keyed ? '密钥指纹  ${profile.keyFingerprint}' : '尚未设置密钥'),
                  Wrap(
                    spacing: CampusGap.small,
                    runSpacing: CampusGap.small,
                    children: [
                      _button(_Task.generate, '生成恢复码', CampusIcons.key, () => _setKey(generate: true), enabled: !_dirty),
                      _button(_Task.import, '导入恢复码', CampusIcons.installFile, () => _setKey(generate: false), enabled: !_dirty),
                      if (_port case final AnimeBackupPort backup) ...[
                        _button(_Task.backup, '导出加密备份', CampusIcons.exportLogs, () => _backup(backup), enabled: keyed && !_dirty),
                        _button(_Task.restore, '恢复备份', CampusIcons.download, () => _restore(backup), enabled: keyed && !_dirty),
                      ],
                    ],
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    if (_port == null) return const Center(child: Text('当前工作区未接入 WebDAV'));
    if (_loading) return const Center(child: CampusLoading(label: '正在读取同步设置'));
    final profile = _profile;
    if (profile != null) return _content(profile);
    return CampusLoadError(
      message: '无法读取同步设置',
      onRetry: () {
        setState(() => _loading = true);
        unawaited(_load());
      },
    );
  }
}
