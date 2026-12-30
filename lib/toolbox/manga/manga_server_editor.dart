import 'dart:async';

import 'package:flutter/material.dart';
import 'package:uuid/uuid.dart';

import 'package:superxd/domain/campus_log.dart';
import 'package:superxd/domain/manga_challenge.dart';
import 'package:superxd/domain/manga_models.dart';
import 'package:superxd/domain/manga_remote_models.dart';
import 'package:superxd/domain/manga_workspace_port.dart';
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
import 'package:superxd/toolbox/manga/manga_brand_icons.dart';
import 'package:superxd/toolbox/manga/manga_service.dart';
import 'package:superxd/toolbox/manga/manga_ui.dart';
import 'package:superxd/toolbox/toolbox_runtime.dart';

class MangaServerEditor extends StatefulWidget {
  const MangaServerEditor({
    super.key, required this.service, required this.runtime, this.existing, this.onAuthorizationChanged,
  });

  final MangaService service;
  final ToolboxRuntime runtime;
  final MangaRemoteServerConfig? existing;
  final ValueChanged<MangaRemoteServerSummary>? onAuthorizationChanged;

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

enum _Phase { idle, connecting, challenge, saving, completed, unknown }
enum _Field { address, name, username, secret }

class _EditorState extends State<MangaServerEditor> {
  late String _instanceId = widget.existing?.instanceId ?? const Uuid().v4();
  late final _name = TextEditingController(text: widget.existing?.displayName);
  late final _address = TextEditingController(text: widget.existing?.origin.toString());
  late final _username = TextEditingController(text: widget.existing?.username);
  late final _secret = TextEditingController(text: widget.existing?.secret);
  late MangaRemoteKind? _kind = widget.existing?.kind;
  late MangaRemoteAuthKind _auth = widget.existing?.authKind ?? MangaRemoteAuthKind.none;
  late bool _allowPrivate = widget.existing?.allowPrivateNetwork ?? false;
  late bool _rest = widget.existing?.useRest ?? false;
  _Phase _phase = _Phase.idle;
  final _fields = {for (final field in _Field.values) field: GlobalKey()};
  final _errors = <_Field, String>{};
  bool _addressChanged = false;
  bool _privatePeer = false;
  bool _checking = false;
  Completer<void>? _stop;
  Completer<bool>? _challenge;
  MangaRemoteServerConfig? _uncertain;
  MangaChallengeSession? _uncertainSession;
  bool _popDue = false;

  bool get _pending => _phase != _Phase.idle;
  bool get _stoppable => _phase == _Phase.connecting || _phase == _Phase.challenge;
  bool get _blocked => _phase == _Phase.saving || _phase == _Phase.completed && !_popDue;

  @override
  void dispose() {
    _cancel();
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
    return (host: uri.host, private: _privatePeer || isMangaLoopbackHost(uri.host) ||
        widget.existing?.allowPrivateNetwork == true);
  }

  // [人工决策-2026-12-24 17:20:00] 开关仅修改草稿，点击「连接并保存」才发起请求。
  void _setPrivate(bool value) {
    if (_pending) return;
    setState(() {
      _allowPrivate = value;
      _errors.remove(_Field.address);
    });
  }

  void _setAuth(MangaRemoteAuthKind auth) {
    _auth = auth;
    _username.clear();
    _secret.clear();
    _addressChanged = false;
    _errors.remove(_Field.username);
    _errors.remove(_Field.secret);
  }

  void _edit(_Field field) => setState(() {
    _errors.remove(field);
    if (field == _Field.address) {
      _instanceId = const Uuid().v4();
      _privatePeer = false;
      _allowPrivate = false;
      if (_username.text.isNotEmpty || _secret.text.isNotEmpty) {
        _setAuth(_auth);
        _addressChanged = true;
      }
    } else if (field == _Field.secret) {
      _addressChanged = false;
    }
  });

  void _cancel() {
    final stop = _stop;
    if (stop != null && !stop.isCompleted) stop.complete();
    final answer = _challenge;
    if (answer != null && !answer.isCompleted) answer.complete(false);
    _challenge = null;
  }

  void _stopConnecting() {
    if (!_stoppable) return;
    _cancel();
    // 新草稿换编号，迟到的验证回调不能复用原编号。
    if (widget.existing == null) _instanceId = const Uuid().v4();
    setState(() => _phase = _Phase.idle);
  }

  void _reveal(_Field field) {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      final target = _fields[field]?.currentContext;
      if (mounted && target != null) unawaited(Scrollable.ensureVisible(target, alignment: .3));
    });
  }

  MangaRemoteServerConfig? _validate() {
    _errors.clear();
    MangaRemoteServerConfig? config;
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
    } on MangaRemoteException catch (error) {
      _errors[_Field.address] = error.message;
    } on FormatException {
      _errors[_Field.address] = '请检查服务地址与局域网权限';
    }
    if (config != null && (config.displayName.length > 80 || !config.safeLabel(config.displayName))) {
      _errors[_Field.name] = '请检查显示名称';
    }
    final username = _username.text.trim();
    if (_auth == MangaRemoteAuthKind.basic &&
        (username.isEmpty || username.contains(':') || username.length > 256)) {
      _errors[_Field.username] = '请填写有效的用户名';
    }
    if (_auth != MangaRemoteAuthKind.none && _secret.text.isEmpty) {
      _errors[_Field.secret] = _addressChanged ? '地址已更改，请重新填写' : '请填写认证信息';
    }
    if (_errors.isEmpty) {
      try {
        config!.validate();
        return config;
      } on MangaRemoteException catch (error) {
        _errors[_auth == MangaRemoteAuthKind.none ? _Field.name : _Field.secret] = error.message;
      }
    }
    setState(() {});
    _reveal(_errors.keys.first);
    return null;
  }

  Future<void> _submit() async {
    if (_pending || ModalRoute.isCurrentOf(context) != true) return;
    FocusScope.of(context).unfocus();
    final config = _validate();
    if (config == null) return;
    final stop = _stop = Completer<void>();
    final existing = widget.existing;
    final isNew = existing == null;
    final access = MangaInteraction(
      () => widget.service, config.instanceId, newServer: isNew,
      matches: () => !stop.isCompleted && identical(widget.existing, existing),
    );
    if (!access.current(context)) return;
    final workspace = access.service.workspace;
    MangaChallengeSession? session;
    Future<void> probe() => switch (workspace) {
      MangaServerEditorPort editor => editor.testRemoteServer(config, cancel: stop.future, session: session),
      _ => workspace.testRemoteServer(config),
    };
    setState(() => _phase = _Phase.connecting);
    var saving = false;
    var saved = false;
    try {
      try {
        await probe();
      } on MangaRemoteException catch (error) {
        final request = error.challenge;
        if (request == null) rethrow;
        if (!mounted || !access.current(context)) return;
        final answer = _challenge = Completer<bool>();
        setState(() => _phase = _Phase.challenge);
        if (!await answer.future || !mounted || !access.current(context)) return;
        if (!await confirmMangaInteraction(
          context, access, widget.runtime.displayOrientation, request,
          stageSession: (value) => session = value,
        ) || !mounted || !access.current(context)) {
          return;
        }
        await request.retry(probe);
      }
      if (!mounted || !access.current(context)) return;
      saving = true;
      setState(() => _phase = _Phase.saving);
      await workspace.saveRemoteServer(config);
      saved = true;
    } catch (error, stack) {
      if (stop.isCompleted) return;
      campusLog('[Manga] action=connectServer errorType=${error.runtimeType}\n$stack');
      if (!mounted) return;
      final code = error is MangaRemoteException ? error.code : null;
      if (saving && (error is TimeoutException || code == MangaErrorCode.writeUnknown || code == MangaErrorCode.timeout ||
          code == MangaErrorCode.cancelled)) {
        setState(() {
          _uncertain = config;
          _uncertainSession = session;
          _phase = _Phase.unknown;
        });
      } else if (access.current(context)) {
        if (error is MangaServerPrivateAddress) {
          setState(() => _privatePeer = true);
          _reveal(_Field.address);
        } else if (saving) {
          showCampusToast(context, mangaRemoteError(error, '保存失败，请检查配置'));
        } else {
          final field = code == MangaErrorCode.unauthorized && _auth != MangaRemoteAuthKind.none
              ? _Field.secret : _Field.address;
          setState(() => _errors[field] = mangaRemoteError(error, '无法连接，请检查配置'));
          _reveal(field);
        }
      }
      return;
    } finally {
      if (mounted && !saved && identical(_stop, stop) && _phase != _Phase.unknown) {
        setState(() => _phase = _Phase.idle);
      }
    }
    if (mounted && identical(access.service, widget.service)) {
      await _complete(config, access.service, access.current(context) ? session : null);
    }
  }

  Future<void> _checkResult() async {
    final config = _uncertain;
    if (_checking || config == null || _phase != _Phase.unknown) return;
    final service = widget.service;
    final workspace = service.workspace;
    setState(() => _checking = true);
    try {
      final bool saved;
      if (workspace case final MangaServerEditorPort editor) {
        saved = await editor.checkRemoteServer(config);
      } else {
        final credential = await workspace.editRemoteServer(config.instanceId);
        final records = await workspace.remoteServers();
        final record = records.where((record) => record.instanceId == config.instanceId).firstOrNull;
        saved = config.sameConfigurationAs(credential) && config.matchesSummary(record);
        final previous = widget.existing;
        if (!saved && (previous == null ? credential != null || record != null :
            !previous.sameConfigurationAs(credential) || !previous.matchesSummary(record))) {
          throw const MangaRemoteException('配置状态待核对', code: MangaErrorCode.writeUnknown);
        }
      }
      if (!mounted || !identical(widget.service, service)) return;
      if (saved) {
        await _complete(config, service, _uncertainSession);
      } else {
        setState(() {
          _phase = _Phase.idle;
          _uncertain = null;
          _uncertainSession = null;
        });
        showCampusToast(context, '配置未保存，请重新核对');
      }
    } catch (error, stack) {
      campusLog('[Manga] action=checkServer errorType=${error.runtimeType}\n$stack');
      if (mounted) showCampusToast(context, '无法核对，请稍后再试');
    } finally {
      if (mounted) setState(() => _checking = false);
    }
  }

  Future<void> _complete(MangaRemoteServerConfig config, MangaService service, MangaChallengeSession? session) async {
    final existing = widget.existing;
    final changed = existing != null &&
        (!existing.sameCredentialsAs(config) || existing.allowPrivateNetwork != config.allowPrivateNetwork);
    if (changed) service.authorizationChanged(config.instanceId);
    // 在确认配置写入前，验证结果只供本次探测使用。停止或失败不触碰原有会话。
    var needsVerification = false;
    if (session != null) {
      try {
        await service.workspace.saveSourceSession(config.instanceId, session);
      } catch (error, stack) {
        campusLog('[Manga] action=saveServerSession errorType=${error.runtimeType}\n$stack');
        needsVerification = true;
        if (mounted) showCampusToast(context, '配置已保存，需重新验证');
      }
    }
    service.setNeedsVerification(config.instanceId, needsVerification);
    service.refresh();
    if (!mounted) return;
    if (changed) widget.onAuthorizationChanged?.call(config.summary);
    setState(() => _phase = _Phase.completed);
    await Future<void>.delayed(const Duration(milliseconds: 350));
    if (!mounted) return;
    if (ModalRoute.of(context)?.isCurrent == true) {
      Navigator.pop(context, true);
    } else {
      setState(() => _popDue = true);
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
            _instanceId = const Uuid().v4();
            _errors.clear();
            _allowPrivate = false;
            _privatePeer = false;
            _rest = false;
            _setAuth(_authOptions[kind]!.first);
          }),
          child: Row(
            children: [
              MangaServerBrandIcon(kind),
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
    final current = widget.existing;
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
          key: _fields[_Field.address],
          controller: _address,
          enabled: !_pending && widget.existing == null,
          onChanged: (_) => _edit(_Field.address),
          keyboardType: TextInputType.url,
          textInputAction: TextInputAction.next,
          autocorrect: false,
          enableSuggestions: false,
          enableIMEPersonalizedLearning: false,
          decoration: InputDecoration(
            labelText: '服务地址', hintText: 'https:// 或局域网 http://',
            helperText: _privatePeer ? '该地址指向局域网' : null,
            errorText: _errors[_Field.address], errorMaxLines: 3,
          ),
        ),
        if (_address.text.trimLeft().toLowerCase().startsWith('http://'))
          const Text('HTTP 会明文传输请求和凭据，请仅在可信网络使用。'),
        if (preview.private)
          IgnorePointer(
            ignoring: _pending,
            child: CampusSwitchTile(
              contentPadding: EdgeInsets.zero,
              title: const Text('允许局域网访问'),
              value: _allowPrivate,
              onChanged: _setPrivate,
            ),
          ),
        gap,
        TextField(
          key: _fields[_Field.name],
          controller: _name,
          enabled: !_pending,
          enableIMEPersonalizedLearning: false,
          textInputAction: TextInputAction.next,
          onChanged: (_) => _edit(_Field.name),
          decoration: InputDecoration(
            labelText: '显示名称', hintText: preview.host, errorText: _errors[_Field.name], errorMaxLines: 3,
          ),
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
            key: _fields[_Field.username],
            controller: _username,
            enabled: !_pending,
            enableIMEPersonalizedLearning: false,
            onChanged: (_) => _edit(_Field.username),
            autocorrect: false,
            enableSuggestions: false,
            textInputAction: TextInputAction.next,
            decoration: InputDecoration(labelText: '用户名', errorText: _errors[_Field.username], errorMaxLines: 3),
          ),
        ],
        if (_auth != MangaRemoteAuthKind.none) ...[
          gap,
          TextField(
            key: _fields[_Field.secret],
            controller: _secret,
            enabled: !_pending,
            enableIMEPersonalizedLearning: false,
            onChanged: (_) => _edit(_Field.secret),
            obscureText: true,
            autocorrect: false,
            enableSuggestions: false,
            decoration: InputDecoration(
              labelText: secretLabel, errorText: _errors[_Field.secret], errorMaxLines: 3,
              helperText: _addressChanged ? '地址已更改，请重新填写' : null, helperMaxLines: 2,
            ),
          ),
        ],
        if (current != null)
          if (current.authKind != _auth || current.secret != _secret.text || current.username != _username.text.trim())
            const Text('保存新凭据后将取消该图源未完成的下载。')
          else if (current.allowPrivateNetwork != _allowPrivate)
            const Text('更改局域网权限将暂停该图源的下载。'),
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

  Widget _actions() {
    final challenge = _phase == _Phase.challenge;
    final (label, icon, action) = switch (_phase) {
      _Phase.idle => ('连接并保存', CampusIcons.web, _submit),
      _Phase.connecting => ('正在连接', CampusIcons.web, null),
      _Phase.challenge => ('进行验证', CampusIcons.shieldAlert, _verify),
      _Phase.saving => ('正在保存', CampusIcons.saveDraft, null),
      _Phase.completed => ('已连接', CampusIcons.success, null),
      _Phase.unknown => ('核对结果', CampusIcons.sync, _checking ? null : _checkResult),
    };
    final busy = _phase == _Phase.connecting || _phase == _Phase.saving || _checking && _phase == _Phase.unknown;
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (challenge || _phase == _Phase.unknown)
          Padding(
            padding: const EdgeInsets.only(bottom: CampusGap.small),
            child: Text(challenge ? '服务要求网页验证' : '保存结果未知', textAlign: TextAlign.center),
          ),
        Row(
          children: [
            Expanded(
              child: FilledButton(
                style: campusProminent.copyWith(
                  minimumSize: const WidgetStatePropertyAll(Size(0, kMinInteractiveDimension)),
                  padding: const WidgetStatePropertyAll(EdgeInsets.symmetric(horizontal: CampusGap.small)),
                ),
                onPressed: action,
                child: CampusBusyContent(
                  busy: busy,
                  label: label,
                  busyLabel: label,
                  icon: CampusIcon(icon),
                ),
              ),
            ),
            if (_stoppable) ...[
              const SizedBox(width: CampusGap.small),
              SizedBox(
                width: 104,
                child: FilledButton.tonalIcon(
                  style: FilledButton.styleFrom(
                    minimumSize: const Size(0, kMinInteractiveDimension),
                    padding: const EdgeInsets.symmetric(horizontal: CampusGap.tight),
                  ),
                  onPressed: _stopConnecting,
                  icon: CampusIcon(challenge ? CampusIcons.close : CampusIcons.stop, size: 20),
                  label: Text(challenge ? '取消' : '停止'),
                ),
              ),
            ],
          ],
        ),
      ],
    );
  }

  void _verify() {
    final answer = _challenge;
    if (answer == null || answer.isCompleted) return;
    if (widget.service.challengeBridge == null) {
      showCampusToast(context, '当前设备不支持网页验证');
      return;
    }
    _challenge = null;
    setState(() => _phase = _Phase.connecting);
    answer.complete(true);
  }

  @override
  Widget build(BuildContext context) {
    final kind = _kind;
    final choosing = kind != null && widget.existing == null && _phase == _Phase.idle;
    void back() {
      if (_blocked) return;
      if (_stoppable) {
        _stopConnecting();
      } else if (_phase == _Phase.completed) {
        Navigator.pop(context, true);
      } else if (choosing) {
        setState(() => _kind = null);
      } else {
        Navigator.pop(context);
      }
    }
    return PopScope<bool>(
      canPop: !_blocked && !_stoppable && !choosing && !_popDue,
      onPopInvokedWithResult: (popped, _) {
        if (!popped) back();
      },
      child: Scaffold(
        appBar: AppBar(
          title: Text(kind == null ? '添加自托管服务' : widget.existing == null ? kind.label : '编辑图源'),
          leading: IconButton(
            tooltip: '返回',
            onPressed: _blocked ? null : back,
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
                      child: CampusToastAnchor(child: _actions()),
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
