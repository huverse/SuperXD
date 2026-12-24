import 'dart:async';

import 'package:flutter/material.dart';

import 'package:superxd/domain/anime_sync_models.dart' show AnimeSyncTitleException;
import 'package:superxd/domain/campus_clock.dart';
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
import 'package:superxd/toolbox/cinema/anime/anime_extensions_review.dart' show reviewAnimeRestoredRules;
import 'package:superxd/toolbox/cinema/anime/anime_restore_guide.dart';
import 'package:superxd/toolbox/cinema/anime/anime_service.dart';
import 'package:superxd/toolbox/cinema/anime/anime_sync_webdav_dialogs.dart';
import 'package:superxd/toolbox/cinema/anime/anime_sync_webdav_port.dart';
import 'package:superxd/toolbox/cinema/anime/anime_ui_kit.dart';
import 'package:superxd/toolbox/cinema/anime/player/anime_player_args.dart' show pickAnimeSidecar;

class AnimeWebDavPanel extends StatefulWidget {
  const AnimeWebDavPanel({super.key, required this.service, required this.onBusy});

  final AnimeService service;
  final ValueChanged<bool> onBusy;

  @override
  State<AnimeWebDavPanel> createState() => _AnimeWebDavPanelState();
}

enum _Task { save, remove, generate, import, sync, probe, backup, restore, hydrate, rules }

class _AnimeWebDavPanelState extends State<AnimeWebDavPanel> {
  final _url = TextEditingController();
  final _username = TextEditingController();
  final _password = TextEditingController();
  final _recovery = GlobalKey<FormFieldState<String>>();
  AnimeWebDavProfile? _profile;
  bool _loading = true;
  bool _dirty = false;
  bool _open = false;
  bool _weakEtag = false;
  String? _lanOrigin;
  String? _status;
  String? _syncedAt;
  bool _writeUnknown = false;
  _Task? _task;
  Completer<void>? _hydrating;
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
    _cancelHydration();
    _url.dispose();
    _username.dispose();
    _password.dispose();
    super.dispose();
  }

  void _resetForm(AnimeWebDavProfile profile) {
    _dirty = false;
    _open = profile.endpointUrl.isEmpty;
    _url.text = profile.endpointUrl;
    _username.text = profile.username;
    _password.clear();
    _weakEtag = profile.allowWeakEtag;
    _lanOrigin = profile.lanConsentOrigin;
  }

  // 返回两次读取间服务器或账号是否改变。只有原目标未变，保存失败后才能沿用草稿。
  Future<bool> _load({bool keepDraft = false}) async {
    try {
      final profile = await _port!.readWebDavProfile();
      if (!mounted) return false;
      final before = _profile;
      final changed =
          before != null && (before.endpointUrl != profile.endpointUrl || before.username != profile.username);
      if (changed || before?.keyFingerprint != profile.keyFingerprint) {
        _status = null;
        _syncedAt = null;
        _writeUnknown = false;
      }
      _profile = profile;
      if (!keepDraft || changed) _resetForm(profile);
      if (keepDraft && changed) {
        _recovery.currentState?.reset();
        _open = true;
      }
      return changed;
    } catch (error, stack) {
      campusLog('[AnimeSync] action=profile errorType=${error.runtimeType}\n$stack');
      if (mounted) {
        _password.clear();
        _profile = null;
      }
      return false;
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  Future<void> _run(_Task task, Future<String?> Function() apply) async {
    if (!_idle) return;
    final changesProfile = const {_Task.save, _Task.remove, _Task.generate, _Task.import}.contains(task);
    FocusScope.of(context).unfocus();
    widget.onBusy(true);
    setState(() {
      _task = task;
      if (task == _Task.sync) _status = null;
    });
    try {
      final message = await apply();
      if (mounted && message != null) {
        if (changesProfile) await _load();
        if (mounted) showCampusToast(context, message);
      }
    } catch (error, stack) {
      campusLog('[AnimeSync] action=webdav_${task.name} errorType=${error.runtimeType}\n$stack');
      if (!mounted) return;
      final changed =
          changesProfile &&
          (task == _Task.save || error is! FormatException) &&
          await _load(keepDraft: task == _Task.save);
      if (!mounted) return;
      if (changed && task == _Task.save) {
        showCampusToast(context, '服务器配置已变化，重新确认');
      } else if (error is AnimeSyncTitleException) {
        final key = error.searchKey;
        final hint = key == null ? '有番名无法同步，请检查本机追番' : '番名无法同步，请在追番中搜索「$key」并修改番名';
        if (task == _Task.sync) {
          _status = hint;
        } else {
          showCampusToast(context, hint);
        }
      } else if (task == _Task.sync) {
        _status = '同步未完成，请核对网络和服务器配置';
      } else {
        showCampusToast(context, switch (task) {
          _Task.save => '未确认保存，请核对地址、局域网授权和登录信息',
          _Task.remove => '未确认移除，请核对服务器配置',
          _Task.import => '请检查恢复码和当前密钥指纹',
          _Task.probe => '连接失败，请检查联网设置、地址和凭据',
          _Task.backup => '导出未完成，请检查密钥和存储空间',
          _Task.restore => '恢复未完成，请检查备份和密钥指纹',
          _Task.hydrate => '补齐未完成，请检查联网后重试',
          _Task.rules => '待审规则已变化，请重新读取',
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

  bool get _reuse =>
      _username.text.trim().isNotEmpty &&
      _profile!.username == _username.text.trim() &&
      _profile!.endpointUrl == _url.text.trim();

  Uri? get _endpoint {
    final raw = _url.text.trim();
    final uri = raw.length <= 2048 ? Uri.tryParse(raw) : null;
    if (uri == null ||
        !const {'http', 'https'}.contains(uri.scheme) ||
        uri.host.isEmpty ||
        uri.userInfo.isNotEmpty ||
        uri.hasQuery ||
        uri.hasFragment) {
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
        message: lan ? '仅授权 $origin。若使用 HTTP，账号和密码会明文传输，请只连接可信服务器。' : '将额外核对密文，但同时写入仍可能覆盖其他设备的快照。',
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

  Future<void> _configuration(BuildContext anchor) async {
    final remove = await showCampusMenu<bool>(
      anchor,
      items: const [
        CampusMenuItem(value: false, label: '修改配置', icon: CampusIcons.edit),
        CampusMenuItem(value: true, label: '忘记配置', icon: CampusIcons.delete, destructive: true),
      ],
    );
    if (!mounted || remove == null || !_idle) return;
    if (!remove) {
      setState(() => _open = true);
      return;
    }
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
    final String? code;
    if (generate) {
      code = await _port!.generateWebDavCode();
    } else if (fingerprint.isEmpty) {
      final field = _recovery.currentState;
      if (field == null || !field.validate()) return null;
      code = field.value?.trim();
    } else {
      setState(() => _prompting = true);
      code = await askAnimeWebDavCode(context, widget.service);
    }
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
    if (generate && await showAnimeWebDavCode(context, widget.service, code) != true) return null;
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
      final choice = await resolveAnimeWebDavConflict(context, service, result);
      if (choice == null || !mounted || ModalRoute.isCurrentOf(context) != true) return null;
      setState(() => _prompting = false);
      result = await result.resolve(choice);
    }
    if (!mounted) return null;
    final report = result as AnimeWebDavReport;
    _writeUnknown = report.status == AnimeWebDavStatus.writeUnknown;
    if (const {
      AnimeWebDavStatus.upToDate,
      AnimeWebDavStatus.uploaded,
      AnimeWebDavStatus.downloaded,
      AnimeWebDavStatus.merged,
    }.contains(report.status)) {
      // 配置摘要不含历史时刻，只显示本页亲自确认的成功时间。
      _syncedAt = DateTime.now().toUtc().toIso8601String();
    }
    _status = switch (report.status) {
      AnimeWebDavStatus.upToDate => '已是最新',
      AnimeWebDavStatus.uploaded => '已上传加密快照',
      AnimeWebDavStatus.downloaded => '已恢复远端快照',
      AnimeWebDavStatus.merged => '已合并两端快照',
      AnimeWebDavStatus.wrongKey => '密钥不匹配，请导入对应的恢复码',
      AnimeWebDavStatus.strongEtagRequired => '服务器不支持强 ETag，请检查兼容设置',
      AnimeWebDavStatus.writeUnknown => '没能确认是否写入',
      AnimeWebDavStatus.denied => '当前联网设置不允许同步',
    };
    if (report.manifestWarning) _status = '$_status，预览清单未更新';
    if (report.skippedFollows > 0) _status = '$_status，跳过 ${report.skippedFollows} 条待修复追番';
    if (report.status == AnimeWebDavStatus.downloaded || report.status == AnimeWebDavStatus.merged) {
      if (!await _refreshAfterRestore(service)) _status = '$_status，本机列表刷新失败';
    }
    return null;
  }

  Future<String?> _checkRemote() async {
    // PROPFIND 只能核对目录是否可达，绝不能借 syncWebDav 探测，它可能发出 PUT。
    final port = _port;
    if (port case final AnimeBackupPort backup) await backup.testWebDavConnection();
    if (!mounted || ModalRoute.isCurrentOf(context) != true) return null;
    setState(() => _prompting = true);
    final checked = await showCampusConfirm(
      context,
      title: '检查远端',
      // 长文案：只读目录探测不能核实快照写入，列出人工核对的文件。
      message:
          '${port is AnimeBackupPort ? '远端目录可访问，' : ''}没能确认是否写入。'
          '请在服务器核对 SuperXD/anime/snapshot.sxdw 的修改时间和大小。',
      action: '已核对',
      cancel: '稍后检查',
    );
    if (mounted && checked) {
      _writeUnknown = false;
      _status = '上次写入结果未知';
    }
    return null;
  }

  Future<String?> _backup(AnimeBackupPort port) async {
    var skipped = 0;
    final saved = await port.exportBackupToFile(
      _profile!.keyFingerprint,
      current: () => mounted && ModalRoute.isCurrentOf(context) == true,
      onSkipped: (ids) => skipped = ids.length,
    );
    if (!saved) return '已取消导出';
    return skipped == 0 ? '已导出加密备份' : '已导出加密备份，跳过 $skipped 条待修复追番';
  }

  Future<String?> _restore(AnimeBackupPort port) async {
    final service = widget.service;
    final bytes = await pickAnimeSidecar(port.maxBackupBytes);
    if (bytes == null || !mounted) return null;
    var skipped = 0;
    final restore = await port.previewBackup(bytes, _profile!.keyFingerprint, onSkipped: (ids) => skipped = ids.length);
    if (!mounted || ModalRoute.isCurrentOf(context) != true) return null;
    setState(() => _prompting = true);
    final confirmed = await showCampusConfirm(
      context,
      title: '恢复动漫备份？',
      message:
          '本机追番、进度和同步偏好会被备份覆盖。账号和离线文件保留。'
          '${skipped == 0 ? '' : '本机 $skipped 条待修复追番会保留。'}',
      action: '覆盖本机',
      destructive: true,
    );
    if (!confirmed || !mounted || ModalRoute.isCurrentOf(context) != true) return null;
    setState(() => _prompting = false);
    await restore();
    return await _refreshAfterRestore(service) ? '已恢复动漫备份' : '已恢复备份，本机列表刷新失败';
  }

  Future<bool> _refreshAfterRestore(AnimeService service) async {
    final generation = service.dataGeneration;
    final loaded = await service.load();
    if (generation == service.dataGeneration) AnimeRestoreGuide.restored(service);
    return loaded;
  }

  void _cancelHydration() {
    final pending = _hydrating;
    if (pending != null && !pending.isCompleted) pending.complete();
  }

  Future<String?> _hydrate() async {
    final service = widget.service;
    final generation = service.dataGeneration;
    final cancel = _hydrating = Completer<void>();
    try {
      final result = await service.hydrateMissingSubjects(
        after: AnimeRestoreGuide.cursorOf(service) ?? '',
        cancel: cancel.future,
      );
      if (!mounted || widget.service != service || generation != service.dataGeneration) return null;
      if (cancel.isCompleted) return '已停止补齐';
      AnimeRestoreGuide.hydrated(service, result.nextCursor);
      return '已补齐 ${result.updated} 部，失败 ${result.failed.length} 部';
    } catch (_) {
      if (cancel.isCompleted) return '已停止补齐';
      rethrow;
    } finally {
      _hydrating = null;
    }
  }

  Widget _button(_Task task, String label, IconData icon, Future<String?> Function() apply, {bool enabled = true}) {
    final busy = _task == task && !_prompting;
    final primary = _open
        ? _Task.save
        : _writeUnknown
        ? _Task.probe
        : _Task.sync;
    final busyLabel = task == _Task.sync ? '正在同步' : '处理中';
    return FilledButton.icon(
      style: task == primary ? campusProminent.copyWith(minimumSize: const WidgetStatePropertyAll(Size(48, 52))) : null,
      onPressed: enabled && _idle ? () => _run(task, apply) : null,
      icon: SizedBox.square(
        dimension: 24,
        child: busy ? CampusProgressRing(size: 24, child: CampusIcon(icon, size: 16)) : CampusIcon(icon, size: 20),
      ),
      label: Text(busy ? busyLabel : label),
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

  Widget _server(AnimeWebDavProfile profile) => CampusSurface(
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          children: [
            Expanded(child: Text('服务器配置', style: Theme.of(context).textTheme.titleMedium)),
            if (profile.endpointUrl.isNotEmpty)
              IconButton(
                tooltip: '取消修改',
                onPressed: _idle ? () => setState(() => _resetForm(profile)) : null,
                icon: const CampusIcon(CampusIcons.close),
              ),
          ],
        ),
        _field(_url, 'WebDAV 地址'),
        _field(_username, '用户名'),
        _field(_password, '密码'),
        CampusGlassScope(
          mode: CampusGlassMode.off,
          capped: false,
          child: CampusReloadGuard(
            loading: !_idle,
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
    ),
  );

  String _fingerprint(String value) => '密钥指纹  …${value.length <= 8 ? value : value.substring(value.length - 8)}';

  Widget _connection(AnimeWebDavProfile profile) {
    final text = Theme.of(context).textTheme;
    final palette = CampusPalette.of(context);
    final secondary = text.bodyMedium?.copyWith(
      color: palette.onSurfaceVariant,
      fontFeatures: const [FontFeature.tabularFigures()],
    );
    final ready = profile.syncAllowed && profile.keyFingerprint.isNotEmpty;
    return CampusSurface(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        spacing: CampusGap.small,
        children: [
          Row(
            spacing: CampusGap.small,
            children: [
              CampusIcon(CampusIcons.privacy, color: palette.primary),
              Expanded(child: Text(Uri.parse(profile.endpointUrl).host, style: text.titleMedium)),
              Builder(
                builder: (anchor) => IconButton(
                  tooltip: '配置操作',
                  onPressed: _idle ? () => _configuration(anchor) : null,
                  icon: _task == _Task.remove
                      ? const CampusProgressRing(size: 26, child: CampusIcon(CampusIcons.manage))
                      : const CampusIcon(CampusIcons.manage),
                ),
              ),
            ],
          ),
          if (profile.keyFingerprint.isNotEmpty)
            Text(_fingerprint(profile.keyFingerprint), style: secondary)
          else
            const BalancedText('先生成或导入恢复码'),
          if (_syncedAt case final last?) Text('上次同步  ${formatCampusRelative(last)}', style: secondary),
          if (!profile.syncAllowed) const BalancedText('当前联网设置不允许同步'),
          if (_status case final status?)
            Semantics(
              liveRegion: true,
              child: BalancedText(
                status,
                style: _writeUnknown ? text.titleMedium?.copyWith(color: palette.attentionText) : null,
              ),
            ),
          if (_writeUnknown)
            _button(_Task.probe, '检查远端', CampusIcons.search, _checkRemote, enabled: profile.syncAllowed)
          else ...[
            _button(_Task.sync, '立即同步', CampusIcons.sync, _sync, enabled: ready),
            if (_port case final AnimeBackupPort backup)
              _button(_Task.probe, '测试连接', CampusIcons.web, () async {
                await backup.testWebDavConnection();
                return '已连接 WebDAV 目录';
              }, enabled: profile.syncAllowed),
          ],
        ],
      ),
    );
  }

  Widget _setupSteps(AnimeWebDavProfile profile) {
    final text = Theme.of(context).textTheme;
    final palette = CampusPalette.of(context);
    return Wrap(
      spacing: CampusGap.large,
      runSpacing: CampusGap.small,
      children: [
        for (final (index, step) in ['服务器', '恢复码', '同步'].indexed)
          Row(
            mainAxisSize: MainAxisSize.min,
            spacing: CampusGap.tight,
            children: [
              if (index == 0 && profile.endpointUrl.isNotEmpty || index == 1 && profile.keyFingerprint.isNotEmpty)
                CampusIcon(CampusIcons.success, size: 20, color: palette.onSurfaceVariant)
              else
                Text('${index + 1}', style: text.titleMedium),
              Flexible(child: Text(step, style: text.bodyMedium)),
            ],
          ),
      ],
    );
  }

  Widget _key(AnimeWebDavProfile profile) => CampusSurface(
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      spacing: CampusGap.small,
      children: [
        Text('加密恢复码', style: Theme.of(context).textTheme.titleMedium),
        if (_open && profile.keyFingerprint.isNotEmpty) Text(_fingerprint(profile.keyFingerprint)),
        if (profile.keyFingerprint.isEmpty) ...[
          const BalancedText('换设备时请导入原恢复码。新密钥无法打开旧备份。'),
          animeWebDavCodeField(context, _recovery, enabled: _idle),
        ],
        Wrap(
          spacing: CampusGap.small,
          runSpacing: CampusGap.small,
          children: [
            _button(_Task.import, '导入恢复码', CampusIcons.installFile, () => _setKey(generate: false), enabled: !_dirty),
            _button(_Task.generate, '生成恢复码', CampusIcons.key, () => _setKey(generate: true), enabled: !_dirty),
          ],
        ),
      ],
    ),
  );

  Widget _action(_Task task, String title, IconData icon, Future<String?> Function() apply) => CampusSettingRow(
    title: title,
    icon: icon,
    busy: _task == task && !_prompting,
    onTap: _idle && !_dirty ? () => _run(task, apply) : null,
  );

  Widget _content(AnimeWebDavProfile profile) {
    final keyed = profile.keyFingerprint.isNotEmpty;
    return CampusScrollFade(
      child: SingleChildScrollView(
        padding: campusScrollPadding(context, const EdgeInsets.all(CampusGap.large)),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          spacing: CampusGap.medium,
          children: [
            if (profile.endpointUrl.isEmpty || !keyed) _setupSteps(profile),
            if (_open) _server(profile) else _connection(profile),
            if (_port case final AnimeBackupPort backup when keyed)
              CampusSettingGroup(
                rows: [
                  _action(_Task.backup, '导出加密备份', CampusIcons.exportLogs, () => _backup(backup)),
                  _action(_Task.restore, '恢复备份', CampusIcons.restore, () => _restore(backup)),
                ],
              ),
            _key(profile),
            CampusSettingGroup(
              rows: [
                if (widget.service.ports.detail != null)
                  _action(
                    _Task.hydrate,
                    AnimeRestoreGuide.cursorOf(widget.service) == null ? '补齐番剧资料' : '继续补齐',
                    CampusIcons.web,
                    _hydrate,
                  ),
                if (_task == _Task.hydrate)
                  CampusSettingRow(title: '停止补齐', icon: CampusIcons.stop, onTap: _cancelHydration),
                _action(
                  _Task.rules,
                  '待审规则',
                  CampusIcons.sourceCode,
                  () => reviewAnimeRestoredRules(context, widget.service),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    if (_port == null) return const Center(child: Text('当前工作区未接入 WebDAV'));
    final profile = _profile;
    return AnimeSkeleton.rows(
      count: 4,
      loading: _loading,
      child: profile == null
          ? CampusLoadError(
              message: '无法读取同步设置',
              onRetry: () {
                setState(() => _loading = true);
                unawaited(_load());
              },
            )
          : _content(profile),
    );
  }
}
