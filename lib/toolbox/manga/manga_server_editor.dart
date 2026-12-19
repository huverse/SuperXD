import 'package:flutter/material.dart';
import 'package:uuid/uuid.dart';

import 'package:superxd/domain/campus_log.dart';
import 'package:superxd/domain/manga_remote_models.dart';
import 'package:superxd/theme/campus_glass_button.dart';
import 'package:superxd/theme/campus_glass_controls.dart';
import 'package:superxd/theme/campus_glass_menu.dart';
import 'package:superxd/theme/campus_glass_tier.dart';
import 'package:superxd/theme/campus_icons.dart';
import 'package:superxd/theme/campus_loading.dart';
import 'package:superxd/theme/campus_surface.dart';
import 'package:superxd/theme/campus_theme.dart';
import 'package:superxd/theme/campus_tokens.dart';
import 'package:superxd/theme/campus_transitions.dart';
import 'package:superxd/theme/scroll_edge_fade.dart';
import 'package:superxd/toolbox/manga/manga_service.dart';
import 'package:superxd/toolbox/manga/manga_ui.dart';
import 'package:superxd/toolbox/toolbox_runtime.dart';

class MangaServerEditor extends StatefulWidget {
  const MangaServerEditor({super.key, required this.service, required this.runtime, this.existing});

  final MangaService service;
  final ToolboxRuntime runtime;
  final MangaRemoteServerConfig? existing;

  @override
  State<MangaServerEditor> createState() => _EditorState();
}

const _authLabels = {
  MangaRemoteAuthKind.none: '无需认证',
  MangaRemoteAuthKind.basic: 'Basic',
  MangaRemoteAuthKind.bearer: 'Bearer',
  MangaRemoteAuthKind.apiKey: 'API Key',
};

const _authOptions = {
  MangaRemoteKind.suwayomi: [MangaRemoteAuthKind.none, MangaRemoteAuthKind.basic, MangaRemoteAuthKind.bearer],
  MangaRemoteKind.komga: [MangaRemoteAuthKind.none, MangaRemoteAuthKind.basic, MangaRemoteAuthKind.apiKey],
  MangaRemoteKind.kavita: [MangaRemoteAuthKind.apiKey, MangaRemoteAuthKind.bearer],
  MangaRemoteKind.opds: MangaRemoteAuthKind.values,
};

class _EditorState extends State<MangaServerEditor> {
  late final _instanceId = widget.existing?.instanceId ?? const Uuid().v4();
  late final _name = TextEditingController(text: widget.existing?.displayName);
  late final _address = TextEditingController(text: widget.existing?.origin.toString());
  late final _username = TextEditingController(text: widget.existing?.username);
  late final _secret = TextEditingController(text: widget.existing?.secret);
  late MangaRemoteKind? _kind = widget.existing?.kind;
  late MangaRemoteAuthKind _auth = widget.existing?.authKind ?? MangaRemoteAuthKind.none;
  late bool _allowPrivate = widget.existing?.allowPrivateNetwork ?? false;
  late bool _rest = widget.existing?.useRest ?? false;
  bool _pending = false;
  bool _connected = false;

  @override
  void dispose() {
    _name.dispose();
    _address.dispose();
    _username.dispose();
    _secret.dispose();
    super.dispose();
  }

  // 仅做显隐判断。校验和连接仍交给领域解析器和联网策略，输入中不解析 DNS。
  ({String host, bool private}) get _preview {
    final Uri uri;
    try {
      uri = parseMangaRemoteOrigin(_address.text, allowPrivateNetwork: true);
    } on MangaRemoteException {
      return (host: '默认使用主机名', private: false);
    } on FormatException {
      return (host: '默认使用主机名', private: false);
    }
    try {
      parseMangaRemoteOrigin(_address.text, allowPrivateNetwork: false);
    } on MangaRemoteException {
      return (host: uri.host, private: true);
    }
    return (
      host: uri.host,
      private: widget.existing?.allowPrivateNetwork == true || uri.host.endsWith('.lan') || uri.host.endsWith('.home.arpa'),
    );
  }

  Future<void> _setPrivate(bool value) async {
    if (_pending) return;
    if (value) {
      final allowed = await showCampusConfirm(
        context,
        title: '允许访问私有网络？',
        message: '该图源可通过 HTTPS 连接内网设备。请只允许你信任的服务。',
        action: '允许',
      );
      if (!allowed || !mounted) return;
    }
    setState(() => _allowPrivate = value);
  }

  void _setAuth(MangaRemoteAuthKind auth) {
    _auth = auth;
    _username.clear();
    _secret.clear();
  }

  Future<void> _submit() async {
    if (_pending) return;
    FocusScope.of(context).unfocus();
    final MangaRemoteServerConfig config;
    try {
      final origin = parseMangaRemoteOrigin(
        _address.text,
        allowPrivateNetwork: _allowPrivate,
        preserveDirectory: _kind == MangaRemoteKind.opds,
      );
      final label = _name.text.trim();
      config = MangaRemoteServerConfig(
        instanceId: _instanceId,
        kind: _kind!,
        displayName: label.isEmpty ? origin.host : label,
        origin: origin,
        authKind: _auth,
        username: _username.text.trim(),
        secret: _secret.text,
        allowPrivateNetwork: _allowPrivate,
        useRest: _rest,
      );
      config.validate();
    } on MangaRemoteException catch (error) {
      showCampusToast(context, error.message);
      return;
    } on FormatException {
      showCampusToast(context, '请检查 HTTPS 地址与私有网络权限');
      return;
    }
    final old = widget.existing;
    final change = old == null
        ? ''
        : old.authKind != _auth || old.secret != config.secret || old.username != config.username
        ? '\n保存新凭据会取消该图源未完成的下载。'
        : old.allowPrivateNetwork != _allowPrivate
        ? '\n保存私网权限变更会暂停该图源的下载。'
        : '';
    final approved = await showCampusConfirm(
      context,
      title: '连接「${config.displayName}」？',
      // 长文案：首次连接前说明目标、认证及服务端可见数据。
      message: '连接 ${config.origin.origin} 时会发送所填凭据，服务方能看到搜索、阅读和下载请求。完整地址和凭据仅存入本机安全存储。$change',
      action: '同意连接',
    );
    if (!mounted || !approved || _pending || ModalRoute.of(context)?.isCurrent != true) return;
    setState(() => _pending = true);
    final service = widget.service;
    final workspace = service.workspace;
    var stagedSession = false;
    var tested = false;
    try {
      await mangaManualRead(
        context, service.challengeBridge, widget.runtime.displayOrientation,
        () => workspace.testRemoteServer(config),
        saveSession: (id, session) async {
          await workspace.saveSourceSession(id, session);
          stagedSession = old == null;
        },
      );
      if (!mounted || ModalRoute.of(context)?.isCurrent != true) return;
      tested = true;
      await workspace.saveRemoteServer(config);
      stagedSession = false;
      service.setNeedsVerification(_instanceId, false);
      service.refresh();
      if (!mounted) return;
      setState(() => _connected = true);
      await Future<void>.delayed(const Duration(milliseconds: 350));
      if (mounted && ModalRoute.of(context)?.isCurrent == true) Navigator.pop(context, true);
    } catch (error, stack) {
      final fallback = tested ? '保存失败，请检查配置' : '无法连接，请检查配置';
      if (mounted) showMangaError(context, error, stack, message: mangaRemoteError(error, fallback));
    } finally {
      if (stagedSession) {
        // 未保存的新实例不能遗留无入口可清的会话，也不能带到编辑后的另一个站点。
        try {
          await workspace.clearSourceSession(_instanceId);
        } catch (error, stack) {
          campusLog('[Manga] action=discardServerSession errorType=${error.runtimeType}\n$stack');
          if (mounted) showCampusToast(context, '验证会话清理失败');
        }
      }
      if (mounted) setState(() => _pending = false);
    }
  }

  Widget _choose() => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      for (final kind in MangaRemoteKind.values)
        CampusSurface(
          margin: const EdgeInsets.only(bottom: CampusGap.medium),
          onTap: () => setState(() {
            _kind = kind;
            _rest = false;
            _setAuth(_authOptions[kind]!.first);
          }),
          child: Row(
            children: [
              CampusIcon(switch (kind) {
                MangaRemoteKind.suwayomi => CampusIcons.boxes,
                MangaRemoteKind.komga => CampusIcons.library,
                MangaRemoteKind.kavita => CampusIcons.course,
                MangaRemoteKind.opds => CampusIcons.web,
              }),
              const SizedBox(width: CampusGap.medium),
              Expanded(child: Text(kind.label, style: Theme.of(context).textTheme.titleMedium)),
              const CampusIcon(CampusIcons.next),
            ],
          ),
        ),
    ],
  );

  Widget _form(MangaRemoteKind kind) {
    final preview = _preview;
    final gap = SizedBox(height: campusFieldGap(context));
    final secretLabel = switch (_auth) {
      MangaRemoteAuthKind.bearer => 'Bearer Token',
      MangaRemoteAuthKind.apiKey => 'API Key',
      _ => '密码',
    };
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        gap,
        TextField(
          controller: _address,
          enabled: !_pending && widget.existing == null,
          onChanged: (_) => setState(() => _allowPrivate = false),
          keyboardType: TextInputType.url,
          textInputAction: TextInputAction.next,
          autocorrect: false,
          enableSuggestions: false,
          decoration: const InputDecoration(labelText: '服务地址', hintText: 'https://'),
        ),
        if (preview.private)
          CampusSwitchTile(
            contentPadding: EdgeInsets.zero,
            title: const Text('允许局域网/私有网络 HTTPS'),
            value: _allowPrivate,
            onChanged: _setPrivate,
          ),
        gap,
        TextField(
          controller: _name,
          enabled: !_pending,
          textInputAction: TextInputAction.next,
          decoration: InputDecoration(labelText: '显示名称', hintText: preview.host),
        ),
        gap,
        CampusMenuField<MangaRemoteAuthKind>(
          label: '认证方式',
          value: _auth,
          items: [
            for (final auth in _authOptions[kind]!) CampusMenuItem(value: auth, label: _authLabels[auth]!),
          ],
          onChanged: _pending ? null : (auth) => setState(() => _setAuth(auth)),
        ),
        if (_auth == MangaRemoteAuthKind.basic) ...[
          gap,
          TextField(
            controller: _username,
            enabled: !_pending,
            autocorrect: false,
            enableSuggestions: false,
            textInputAction: TextInputAction.next,
            decoration: const InputDecoration(labelText: '用户名'),
          ),
        ],
        if (_auth != MangaRemoteAuthKind.none) ...[
          gap,
          TextField(
            controller: _secret,
            enabled: !_pending,
            obscureText: true,
            autocorrect: false,
            enableSuggestions: false,
            decoration: InputDecoration(labelText: secretLabel),
          ),
        ],
        if (kind == MangaRemoteKind.suwayomi)
          IgnorePointer(
            ignoring: _pending || widget.existing != null,
            child: CampusSwitchTile(
              contentPadding: EdgeInsets.zero,
              title: const Text('兼容 REST v1'),
              value: _rest,
              onChanged: (value) => setState(() => _rest = value),
            ),
          ),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    final kind = _kind;
    final choosing = kind != null && widget.existing == null;
    void back() {
      if (choosing) {
        setState(() => _kind = null);
      } else {
        Navigator.pop(context);
      }
    }
    return PopScope<bool>(
      canPop: !_pending && !choosing,
      onPopInvokedWithResult: (popped, _) {
        if (!popped && !_pending && choosing) back();
      },
      child: Scaffold(
        appBar: AppBar(
          title: Text(kind == null ? '添加自托管服务' : widget.existing == null ? kind.label : '编辑图源'),
          leading: IconButton(
            tooltip: '返回',
            onPressed: _pending ? null : back,
            icon: const CampusIcon(CampusIcons.back),
          ),
        ),
        body: SafeArea(
          bottom: false,
          child: Center(
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 620),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Expanded(
                    child: CampusScrollFade(
                      child: SingleChildScrollView(
                        padding: campusScrollPadding(context, const EdgeInsets.all(CampusGap.large)),
                        child: kind == null
                            ? _choose()
                            : CampusGlassScope(mode: CampusGlassMode.off, capped: false, child: _form(kind)),
                      ),
                    ),
                  ),
                  if (kind != null)
                    Padding(
                      padding: EdgeInsets.fromLTRB(
                        CampusGap.large, CampusGap.small, CampusGap.large,
                        MediaQuery.paddingOf(context).bottom + CampusGap.medium,
                      ),
                      child: CampusToastAnchor(
                        child: FilledButton(
                          style: campusProminent,
                          onPressed: _pending ? null : _submit,
                          child: CampusBusyContent(
                            busy: _pending && !_connected,
                            label: _connected ? '已连接' : '连接并保存',
                            busyLabel: '连接中',
                            icon: CampusIcon(_connected ? CampusIcons.success : CampusIcons.web),
                          ),
                        ),
                      ),
                    ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}
