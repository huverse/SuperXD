import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';
import 'package:image_picker/image_picker.dart' show ImageSource;
import 'package:path/path.dart' as p;

import 'package:superxd/domain/campus_log.dart';
import 'package:superxd/theme/campus_glass_button.dart';
import 'package:superxd/theme/campus_glass_controls.dart';
import 'package:superxd/theme/campus_glass_menu.dart';
import 'package:superxd/theme/campus_icons.dart';
import 'package:superxd/theme/campus_loading.dart';
import 'package:superxd/theme/campus_palette.dart';
import 'package:superxd/theme/campus_segmented.dart';
import 'package:superxd/theme/campus_surface.dart';
import 'package:superxd/theme/campus_tokens.dart';
import 'package:superxd/theme/campus_transitions.dart';
import 'package:superxd/theme/dot_separated_text.dart';
import 'package:superxd/theme/scroll_edge_fade.dart';
import 'package:superxd/toolbox/leave/leave_client.dart';
import 'package:superxd/toolbox/leave/leave_models.dart';
import 'package:superxd/toolbox/leave/leave_service.dart';
import 'package:superxd/toolbox/leave/leave_simulation_page.dart';
import 'package:superxd/toolbox/leave/leave_web_login_page.dart';
import 'package:superxd/toolbox/toolbox_runtime.dart';

enum _LeaveTab { leave, cancel }

enum _AuthTab { password, cookie, web }

enum _MoreAction { toggleSecrets, history, clearAuth }

class LeavePage extends StatefulWidget {
  const LeavePage({super.key, required this.runtime, this.readChaoxingSession});
  final ToolboxRuntime runtime;
  final Future<LeaveLocalChaoxingSession?> Function()? readChaoxingSession;

  @override
  State<LeavePage> createState() => _LeavePageState();
}

class _LeavePageState extends State<LeavePage> {
  LeaveService? _service;
  LeaveSettings _settings = const LeaveSettings();
  List<LeaveHistoryRecord> _history = const [];
  String _cookies = '';
  LeaveAccountInfo? _account;
  LeaveLocalChaoxingSession? _localChaoxingSession;
  LeaveAccountInfo? _chaoxingOaAccount;
  LeaveSimulationProfile _cachedProfile = const LeaveSimulationProfile();

  bool get _hasDetectedChaoxingAccount => _cookies.isNotEmpty || _localChaoxingSession != null;

  String? get _detectedAccountLabel {
    final accountName = _account?.uname.trim() ?? '';
    if (accountName.isNotEmpty) return accountName;
    final oaName = _chaoxingOaAccount?.uname.trim() ?? '';
    if (oaName.isNotEmpty) return oaName;
    final localName = _localChaoxingSession?.name.trim() ?? '';
    if (localName.isNotEmpty) return localName;
    return _cookies.isNotEmpty ? '超星 OA' : null;
  }

  _LeaveTab _tab = _LeaveTab.leave;
  _AuthTab _authTab = _AuthTab.password;
  bool _editingAuth = false;

  bool _initializing = true;
  bool _authBusy = false;
  bool _uploadingPhoto = false;
  bool _submitting = false;
  String? _progressStep;
  String? _error;
  LeaveSubmitResult? _lastResult;
  Completer<void>? _activeCancel;

  // 凭据输入
  final _phoneCtrl = TextEditingController();
  final _passwordCtrl = TextEditingController();
  final _cookieCtrl = TextEditingController();
  final _manualUidCtrl = TextEditingController();
  final _manualNameCtrl = TextEditingController();

  // 请假输入
  final _startCtrl = TextEditingController();
  final _endCtrl = TextEditingController();
  final _applyDateCtrl = TextEditingController();
  final _durationCtrl = TextEditingController();
  final _contactCtrl = TextEditingController();
  final _photoIdCtrl = TextEditingController();
  final _photoNameCtrl = TextEditingController();
  String _leaveType = '事假';
  bool _outOfCampus = true;
  bool _outOfCity = true;
  bool _outOfProvince = false;

  // 销假输入
  final _cancelTimeCtrl = TextEditingController();
  final _latCtrl = TextEditingController();
  final _lngCtrl = TextEditingController();
  final _addrCtrl = TextEditingController();

  @override
  void initState() {
    super.initState();
    _applyDefaultSchedule(save: false);
    _cancelTimeCtrl.text = currentBeijingDateTime();
    _startCtrl.addListener(_recomputeDuration);
    _endCtrl.addListener(_recomputeDuration);
    unawaited(_bootstrap());
  }

  @override
  void dispose() {
    _cancelActive();
    _startCtrl.removeListener(_recomputeDuration);
    _endCtrl.removeListener(_recomputeDuration);
    for (final ctrl in [
      _phoneCtrl,
      _passwordCtrl,
      _cookieCtrl,
      _manualUidCtrl,
      _manualNameCtrl,
      _startCtrl,
      _endCtrl,
      _applyDateCtrl,
      _durationCtrl,
      _contactCtrl,
      _photoIdCtrl,
      _photoNameCtrl,
      _cancelTimeCtrl,
      _latCtrl,
      _lngCtrl,
      _addrCtrl,
    ]) {
      ctrl.dispose();
    }
    super.dispose();
  }

  void _cancelActive() {
    final cancel = _activeCancel;
    _activeCancel = null;
    if (cancel != null && !cancel.isCompleted) cancel.complete();
  }

  Future<void> _bootstrap() async {
    try {
      final service = await widget.runtime.service<LeaveService>(LeaveService.serviceId);
      final state = await service.loadState();
      final savedCookies = (await service.vault.readCookies()) ?? '';
      final savedPhone = (await service.vault.readPhone()) ?? '';
      if (!mounted) return;
      _service = service;
      _settings = state.settings;
      _history = state.history;
      _cachedProfile = state.cachedProfile;
      _cookies = savedCookies;
      _phoneCtrl.text = savedPhone;
      _manualUidCtrl.text = _settings.manualUid;
      _manualNameCtrl.text = _settings.manualName;
      _leaveType = _settings.leaveType;
      _outOfCampus = _settings.outOfCampus;
      _outOfCity = _settings.outOfCity;
      _outOfProvince = _settings.outOfProvince;
      _contactCtrl.text = _settings.contact;
      _photoIdCtrl.text = _settings.photoObjectId;
      _photoNameCtrl.text = _settings.photoFileName;
      _latCtrl.text = _settings.cancelLat;
      _lngCtrl.text = _settings.cancelLng;
      _addrCtrl.text = _settings.cancelAddress;
      await _refreshLocalChaoxingSession();
      if (!mounted) return;
      setState(() => _initializing = false);
      if (_cookies.isNotEmpty) {
        unawaited(_verifyCookies(_cookies, silent: true));
      }
    } catch (error, stack) {
      campusLog('[Leave] action=bootstrap errorType=${error.runtimeType}\n$stack');
      if (mounted) {
        setState(() {
          _initializing = false;
          _error = '初始化失败，请重试';
        });
      }
    }
  }

  void _applyDefaultSchedule({bool save = true}) {
    final schedule = defaultLeaveSchedule();
    _startCtrl.text = schedule.startTime;
    _endCtrl.text = schedule.endTime;
    _applyDateCtrl.text = schedule.applyDate;
    _durationCtrl.text = schedule.duration;
    if (save && mounted) {
      showCampusToast(context, '已设为本周五 12:00 至周日 18:00');
    }
  }

  void _recomputeDuration() {
    final start = parseLeaveDateTime(_startCtrl.text);
    final end = parseLeaveDateTime(_endCtrl.text);
    if (start != null && end != null && end.isAfter(start)) {
      final value = formatLeaveDuration(start, end);
      if (_durationCtrl.text != value) {
        _durationCtrl.text = value;
      }
    }
  }

  Future<void> _persistSettings() async {
    final service = _service;
    if (service == null) return;
    _settings = _settings.copyWith(
      photoObjectId: _photoIdCtrl.text.trim(),
      photoFileName: _photoNameCtrl.text.trim().isEmpty ? leaveDefaultPhotoName : _photoNameCtrl.text.trim(),
      leaveType: _leaveType,
      outOfCampus: _outOfCampus,
      outOfCity: _outOfCity,
      outOfProvince: _outOfProvince,
      contact: _contactCtrl.text.trim().isEmpty ? leaveDefaultContact : _contactCtrl.text.trim(),
      cancelLat: _latCtrl.text.trim(),
      cancelLng: _lngCtrl.text.trim(),
      cancelAddress: _addrCtrl.text.trim(),
      manualUid: _manualUidCtrl.text.trim(),
      manualName: _manualNameCtrl.text.trim(),
    );
    await service.saveSettings(_settings);
  }

  Future<void> _loginWithPassword() async {
    final service = _service;
    if (service == null || _authBusy) return;
    final phone = _phoneCtrl.text.trim();
    final password = _passwordCtrl.text;
    if (phone.isEmpty || password.isEmpty) {
      setState(() => _error = '请输入手机号和密码');
      return;
    }
    _cancelActive();
    final cancel = _activeCancel = Completer<void>();
    setState(() {
      _authBusy = true;
      _error = null;
    });
    try {
      final cookies = await service.client.loginWithPassword(phone, password, cancel: cancel.future);
      await service.vault.writePhone(phone);
      await service.vault.writeCookies(cookies);
      if (!mounted) return;
      _cookies = cookies;
      _passwordCtrl.clear();
      _editingAuth = false;
      await _verifyCookies(cookies, silent: false);
    } on LeaveException catch (e) {
      if (mounted) setState(() => _error = e.message);
    } finally {
      if (mounted) setState(() => _authBusy = false);
    }
  }

  Future<void> _savePastedCookie() async {
    final service = _service;
    if (service == null || _authBusy) return;
    final cleaned = leaveNormalizeCookieInput(_cookieCtrl.text);
    if (cleaned.isEmpty) {
      setState(() => _error = '请先粘贴 OA Cookie');
      return;
    }
    await _persistSettings();
    setState(() {
      _authBusy = true;
      _error = null;
    });
    try {
      await service.vault.writeCookies(cleaned);
      _cookies = cleaned;
      _editingAuth = false;
      await _verifyCookies(cleaned, silent: false);
    } finally {
      if (mounted) setState(() => _authBusy = false);
    }
  }

  Future<void> _openWebLogin() async {
    final captured = await Navigator.of(context).push<String>(
      CampusPageRoute<String>(
        name: 'LeaveWebLoginPage',
        builder: (_) => const LeaveWebLoginPage(),
      ),
    );
    if (!mounted || captured == null || captured.isEmpty) return;
    final service = _service;
    if (service == null) return;
    await service.vault.writeCookies(captured);
    _cookies = captured;
    _cookieCtrl.text = captured;
    _editingAuth = false;
    await _verifyCookies(captured, silent: false);
  }

  Future<void> _verifyCookies(String cookies, {required bool silent}) async {
    final service = _service;
    if (service == null) return;
    if (!silent) {
      setState(() {
        _authBusy = true;
        _error = null;
      });
    }
    try {
      final info = await service.client.fetchUserInfo(
        cookies,
        manualUid: _manualUidCtrl.text.trim(),
        manualName: _manualNameCtrl.text.trim(),
      );
      if (!mounted) return;
      final profile = LeaveSimulationProfile.fromAccount(info);
      if (profile.hasAcademicFields) {
        unawaited(_saveCachedProfile(profile));
      }
      setState(() {
        _account = info;
        _error = null;
      });
      if (!silent) showCampusToast(context, '已验证超星 OA 登录状态');
    } on LeaveException catch (e) {
      if (!mounted) return;
      if (!silent) {
        setState(() => _error = e.message);
      } else if (e.code == LeaveFailureCode.authExpired) {
        setState(() => _account = null);
      }
    } finally {
      if (!silent && mounted) setState(() => _authBusy = false);
    }
  }

  Future<void> _uploadPhoto() async {
    final service = _service;
    if (service == null || _uploadingPhoto) return;
    if (_cookies.isEmpty) {
      showCampusToast(context, '请先登录或填入 Cookie');
      return;
    }
    final pickImage = widget.runtime.pickImage;
    if (pickImage == null) {
      showCampusToast(context, '当前环境不支持选图，请直接填写 objectId');
      return;
    }
    final uid = _account?.uid ?? int.tryParse(_manualUidCtrl.text.trim());
    if (uid == null || uid <= 0) {
      showCampusToast(context, '请先校验登录状态获取用户 UID');
      return;
    }
    final picked = await pickImage(source: ImageSource.gallery, maxSide: 1280, quality: 90);
    if (picked == null || !mounted) return;
    setState(() {
      _uploadingPhoto = true;
      _error = null;
    });
    try {
      final bytes = await File(picked.path).readAsBytes();
      final name = p.basename(picked.path);
      final objectId = await service.client.uploadPhoto(
        _cookies,
        uid: uid,
        bytes: bytes,
        filename: name.isEmpty ? leaveDefaultPhotoName : name,
      );
      if (!mounted) return;
      _photoIdCtrl.text = objectId;
      _photoNameCtrl.text = name.isEmpty ? leaveDefaultPhotoName : name;
      await _persistSettings();
      if (mounted) showCampusToast(context, '照片已上传，objectId 已自动填入');
    } on LeaveException catch (e) {
      if (mounted) setState(() => _error = e.message);
    } catch (error, stack) {
      campusLog('[Leave] action=upload_photo errorType=${error.runtimeType}\n$stack');
      if (mounted) setState(() => _error = '读取或上传照片失败');
    } finally {
      await picked.discard();
      if (mounted) setState(() => _uploadingPhoto = false);
    }
  }

  Future<void> _submitLeave() async {
    final service = _service;
    if (service == null || _submitting) return;
    if (_cookies.isEmpty) {
      setState(() => _error = '请先登录或填入 OA Cookie');
      return;
    }
    final start = parseLeaveDateTime(_startCtrl.text);
    final end = parseLeaveDateTime(_endCtrl.text);
    if (start == null || end == null || !end.isAfter(start)) {
      setState(() => _error = '起止时间格式须为 YYYY-MM-DD HH:mm 且结束晚于开始');
      return;
    }
    if (!isValidLeaveDate(_applyDateCtrl.text)) {
      setState(() => _error = '申请日期格式须为 YYYY-MM-DD');
      return;
    }
    final objectId = _photoIdCtrl.text.trim().toLowerCase();
    if (!leaveObjectIdPattern.hasMatch(objectId)) {
      setState(() => _error = '请上传照片或填写 32 位 objectId');
      return;
    }
    final duration = formatLeaveDuration(start, end);
    _durationCtrl.text = duration;
    final confirmed = await showCampusConfirm(
      context,
      title: '确认提交请假申请？',
      message: '类型：$_leaveType\n时间：${_startCtrl.text.trim()} 至 ${_endCtrl.text.trim()}\n时长：$duration 天',
      action: '提交请假',
    );
    if (!confirmed || !mounted) return;
    await _persistSettings();

    _cancelActive();
    final cancel = _activeCancel = Completer<void>();
    setState(() {
      _submitting = true;
      _progressStep = '准备提交…';
      _error = null;
      _lastResult = null;
    });
    try {
      final result = await service.client.submitLeave(
        rawCookies: _cookies,
        draft: LeaveDraft(
          startTime: _startCtrl.text.trim(),
          endTime: _endCtrl.text.trim(),
          applyDate: _applyDateCtrl.text.trim(),
          duration: duration,
          leaveType: _leaveType,
          outOfCampus: _outOfCampus,
          outOfCity: _outOfCity,
          outOfProvince: _outOfProvince,
          contact: _contactCtrl.text.trim(),
          photoObjectId: objectId,
          photoFileName: _photoNameCtrl.text.trim(),
        ),
        manualUid: _manualUidCtrl.text.trim(),
        manualName: _manualNameCtrl.text.trim(),
        secretsMode: _settings.secretsMode,
        onProgress: (step) {
          if (mounted) setState(() => _progressStep = step);
        },
        cancel: cancel.future,
      );
      final updated = await service.appendHistory(
        LeaveHistoryRecord(
          kind: LeaveRecordKind.leave,
          timestamp: currentBeijingDateTime(),
          summary: '$_leaveType ${_startCtrl.text.trim()} → ${_endCtrl.text.trim()}',
          success: result.success,
          aprvId: result.aprvId,
        ),
      );
      if (!mounted) return;
      setState(() {
        _lastResult = result;
        _history = updated;
      });
      showCampusToast(context, result.message);
    } on LeaveException catch (e) {
      if (mounted) setState(() => _error = e.message);
    } finally {
      if (mounted) {
        setState(() {
          _submitting = false;
          _progressStep = null;
        });
      }
    }
  }

  Future<void> _submitCancel() async {
    final service = _service;
    if (service == null || _submitting) return;
    if (_cookies.isEmpty) {
      setState(() => _error = '请先登录或填入 OA Cookie');
      return;
    }
    if (parseLeaveDateTime(_cancelTimeCtrl.text) == null) {
      setState(() => _error = '销假时间格式须为 YYYY-MM-DD HH:mm');
      return;
    }
    if (_latCtrl.text.trim().isEmpty || _lngCtrl.text.trim().isEmpty || _addrCtrl.text.trim().isEmpty) {
      setState(() => _error = '请完整填写销假纬度、经度与地址');
      return;
    }
    final confirmed = await showCampusConfirm(
      context,
      title: '确认提交销假申请？',
      message: '时间：${_cancelTimeCtrl.text.trim()}\n地址：${_addrCtrl.text.trim()}',
      action: '提交销假',
    );
    if (!confirmed || !mounted) return;
    await _persistSettings();

    _cancelActive();
    final cancel = _activeCancel = Completer<void>();
    setState(() {
      _submitting = true;
      _progressStep = '准备提交…';
      _error = null;
      _lastResult = null;
    });
    try {
      final result = await service.client.submitCancel(
        rawCookies: _cookies,
        draft: LeaveCancelDraft(
          cancelTime: _cancelTimeCtrl.text.trim(),
          lat: _latCtrl.text.trim(),
          lng: _lngCtrl.text.trim(),
          address: _addrCtrl.text.trim(),
        ),
        manualUid: _manualUidCtrl.text.trim(),
        secretsMode: _settings.secretsMode,
        onProgress: (step) {
          if (mounted) setState(() => _progressStep = step);
        },
        cancel: cancel.future,
      );
      final updated = await service.appendHistory(
        LeaveHistoryRecord(
          kind: LeaveRecordKind.cancel,
          timestamp: currentBeijingDateTime(),
          summary: '销假 ${_addrCtrl.text.trim()}',
          success: result.success,
          aprvId: result.aprvId,
        ),
      );
      if (!mounted) return;
      setState(() {
        _lastResult = result;
        _history = updated;
      });
      showCampusToast(context, result.message);
    } on LeaveException catch (e) {
      if (mounted) setState(() => _error = e.message);
    } finally {
      if (mounted) {
        setState(() {
          _submitting = false;
          _progressStep = null;
        });
      }
    }
  }

  Future<void> _saveCachedProfile(LeaveSimulationProfile profile) async {
    _cachedProfile = profile;
    try {
      await _service?.saveCachedProfile(profile);
    } catch (error, stack) {
      campusLog('[Leave] action=save_cached_profile errorType=${error.runtimeType}\n$stack');
    }
  }

  Future<void> _refreshLocalChaoxingSession() async {
    final reader = widget.readChaoxingSession;
    if (reader == null) return;
    final next = await reader();
    final prev = _localChaoxingSession;
    if (prev?.uid != next?.uid ||
        prev?.cookies != next?.cookies ||
        prev?.phoneNumber != next?.phoneNumber) {
      _chaoxingOaAccount = null;
    }
    _localChaoxingSession = next;
  }

  Future<LeaveSimulationProfile?> _tryFetchOaProfile({
    required String action,
    required Future<LeaveAccountInfo> Function(LeaveClient client) fetch,
    required void Function(LeaveAccountInfo info) onLoaded,
  }) async {
    final service = _service;
    if (service == null) return null;
    try {
      final info = await fetch(service.client);
      if (mounted) {
        setState(() => onLoaded(info));
      } else {
        onLoaded(info);
      }
      final profile = LeaveSimulationProfile.fromAccount(info);
      if (profile.hasAcademicFields) {
        unawaited(_saveCachedProfile(profile));
        return profile;
      }
    } catch (error, stack) {
      campusLog('[Leave] action=$action errorType=${error.runtimeType}\n$stack');
    }
    return null;
  }

  Future<LeaveAutoFillResult> _resolveSimulationAutoFill() async {
    if (_localChaoxingSession == null) {
      await _refreshLocalChaoxingSession();
    }
    // 第三级：未登录任何超星学习通账号，不隐藏按钮，弹出登录提示。
    if (_cookies.isEmpty && _localChaoxingSession == null) {
      return const LeaveAutoFillResult(status: LeaveAutoFillStatus.loginRequired);
    }

    // 第一级（来源 A）：请假模块自身已配置的 OA Cookie。
    final existingAccount = _account;
    if (existingAccount != null) {
      final profile = LeaveSimulationProfile.fromAccount(existingAccount);
      if (profile.hasAcademicFields) {
        unawaited(_saveCachedProfile(profile));
        return LeaveAutoFillResult(status: LeaveAutoFillStatus.full, profile: profile);
      }
    }
    if (_cookies.isNotEmpty) {
      final profile = await _tryFetchOaProfile(
        action: 'resolve_sim_profile_oa',
        fetch: (client) => client.fetchUserInfo(
          _cookies,
          manualUid: _manualUidCtrl.text.trim(),
          manualName: _manualNameCtrl.text.trim(),
          warmup: true,
        ),
        onLoaded: (info) => _account = info,
      );
      if (profile != null) {
        return LeaveAutoFillResult(status: LeaveAutoFillStatus.full, profile: profile);
      }
    }

    // 第一级（来源 B）：复用「学习通签到」已登录账号会话（多跳预热，失败则用密文密码换取 OA Cookie）。
    final existingChaoxingOa = _chaoxingOaAccount;
    if (existingChaoxingOa != null) {
      final profile = LeaveSimulationProfile.fromAccount(existingChaoxingOa);
      if (profile.hasAcademicFields) {
        unawaited(_saveCachedProfile(profile));
        return LeaveAutoFillResult(status: LeaveAutoFillStatus.full, profile: profile);
      }
    }
    final local = _localChaoxingSession;
    if (local != null) {
      if (local.cookies.isNotEmpty) {
        final profile = await _tryFetchOaProfile(
          action: 'resolve_sim_profile_chaoxing',
          fetch: (client) => client.fetchUserInfo(
            local.cookies,
            manualUid: local.uid,
            manualName: local.name,
            warmup: true,
          ),
          onLoaded: (info) => _chaoxingOaAccount = info,
        );
        if (profile != null) {
          return LeaveAutoFillResult(status: LeaveAutoFillStatus.full, profile: profile);
        }
      }
      if (local.phoneNumber.isNotEmpty && local.encryptedPassword.isNotEmpty) {
        final profile = await _tryFetchOaProfile(
          action: 'resolve_sim_profile_relogin',
          fetch: (client) async {
            final oaCookies = await client.loginWithEncryptedPassword(
              local.phoneNumber,
              local.encryptedPassword,
            );
            return client.fetchUserInfo(
              oaCookies,
              manualUid: local.uid,
              manualName: local.name,
              warmup: true,
            );
          },
          onLoaded: (info) => _chaoxingOaAccount = info,
        );
        if (profile != null) {
          return LeaveAutoFillResult(status: LeaveAutoFillStatus.full, profile: profile);
        }
      }
    }

    // 第二级（部分降级）：OA 拉取失败时，合并已知姓名与上次缓存的学籍字段并明确提示。
    final knownName = [
      _account?.uname.trim() ?? '',
      _chaoxingOaAccount?.uname.trim() ?? '',
      _localChaoxingSession?.name.trim() ?? '',
    ].firstWhere((value) => value.isNotEmpty, orElse: () => '');
    final merged = LeaveSimulationProfile(name: knownName).mergeFallback(_cachedProfile);
    final notice = _cachedProfile.hasAcademicFields
        ? 'OA 暂不可用，已用上次缓存填充 ${merged.filledCount} 项'
        : merged.hasAnyField
            ? 'OA 学籍拉取失败，仅填充 ${merged.filledCount} 项，请重新登录 OA 或手填'
            : 'OA 学籍拉取失败，请在请假页重新登录 OA 或手动填写';
    return LeaveAutoFillResult(
      status: LeaveAutoFillStatus.degraded,
      profile: merged,
      notice: notice,
    );
  }

  Future<void> _handleLoginTarget(LeaveSimulationLoginTarget target) async {
    if (!mounted) return;
    switch (target) {
      case LeaveSimulationLoginTarget.leave:
        setState(() => _editingAuth = true);
        showCampusToast(context, '请在下方登录超星学习通账号');
      case LeaveSimulationLoginTarget.chaoxing:
        await context.push('/toolbox/chaoxing');
        if (!mounted) return;
        await _refreshLocalChaoxingSession();
        if (mounted) setState(() {});
    }
  }

  Future<void> _openSimulation({bool autoFillOnLoad = false}) async {
    if (!_hasDetectedChaoxingAccount) {
      await _refreshLocalChaoxingSession();
      if (!mounted) return;
      setState(() {});
    }
    if (autoFillOnLoad && !_hasDetectedChaoxingAccount) {
      final target = await showLeaveLoginRequiredDialog(context);
      if (target != null) {
        await _handleLoginTarget(target);
      }
      return;
    }
    final target = await Navigator.of(context, rootNavigator: true).push<LeaveSimulationLoginTarget>(
      CampusPageRoute<LeaveSimulationLoginTarget>(
        name: 'LeaveSimulationPage',
        builder: (_) => LeaveSimulationPage(
          runtime: widget.runtime,
          loadProfile: _resolveSimulationAutoFill,
          autoFillOnLoad: autoFillOnLoad,
        ),
      ),
    );
    if (target != null) {
      await _handleLoginTarget(target);
    }
  }

  Future<void> _openMenu(BuildContext anchor) async {
    final action = await showCampusMenu<_MoreAction>(
      anchor,
      items: [
        CampusMenuItem(
          value: _MoreAction.toggleSecrets,
          label: _settings.secretsMode ? '关闭日志脱敏' : '开启日志脱敏',
          icon: _settings.secretsMode ? CampusIcons.eye : CampusIcons.eyeClosed,
        ),
        const CampusMenuItem(
          value: _MoreAction.history,
          label: '提交记录',
          icon: CampusIcons.history,
        ),
        const CampusMenuItem(
          value: _MoreAction.clearAuth,
          label: '清除凭据',
          icon: CampusIcons.delete,
          destructive: true,
        ),
      ],
    );
    if (!mounted || action == null) return;
    switch (action) {
      case _MoreAction.toggleSecrets:
        _settings = _settings.copyWith(secretsMode: !_settings.secretsMode);
        await _service?.saveSettings(_settings);
        if (mounted) {
          setState(() {});
          showCampusToast(context, _settings.secretsMode ? '已开启日志脱敏' : '已关闭日志脱敏');
        }
      case _MoreAction.history:
        await _showHistorySheet();
      case _MoreAction.clearAuth:
        final ok = await showCampusConfirm(
          context,
          title: '清除 OA 凭据？',
          message: '会删除本机保存的超星 OA Cookie 与账号信息。',
          action: '清除',
          destructive: true,
        );
        if (!ok || !mounted) return;
        await _service?.vault.deleteAll();
        if (!mounted) return;
        setState(() {
          _cookies = '';
          _account = null;
          _cookieCtrl.clear();
          _editingAuth = false;
        });
        showCampusToast(context, '已清除 OA 凭据');
    }
  }

  Future<void> _showHistorySheet() async {
    await showModalBottomSheet<void>(
      context: context,
      showDragHandle: true,
      builder: (context) {
        final palette = CampusPalette.of(context);
        return SafeArea(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxHeight: 420),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Padding(
                  padding: const EdgeInsets.fromLTRB(20, 4, 12, 8),
                  child: Row(
                    children: [
                      const Expanded(
                        child: Text(
                          '提交记录',
                          style: TextStyle(fontSize: CampusFontSize.title, fontWeight: FontWeight.w600),
                        ),
                      ),
                      if (_history.isNotEmpty)
                        TextButton(
                          onPressed: () async {
                            await _service?.clearHistory();
                            if (mounted) setState(() => _history = const []);
                            if (context.mounted) Navigator.of(context).pop();
                          },
                          child: const Text('清空'),
                        ),
                    ],
                  ),
                ),
                Expanded(
                  child: _history.isEmpty
                      ? Center(
                          child: Text(
                            '暂无提交记录',
                            style: TextStyle(color: palette.onSurfaceVariant),
                          ),
                        )
                      : ListView.separated(
                          padding: const EdgeInsets.fromLTRB(16, 4, 16, 20),
                          itemCount: _history.length,
                          separatorBuilder: (_, _) => const SizedBox(height: CampusGap.small),
                          itemBuilder: (context, index) {
                            final item = _history[index];
                            return CampusSurface(
                              padding: const EdgeInsets.all(14),
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Row(
                                    children: [
                                      CampusIcon(
                                        item.success ? CampusIcons.success : CampusIcons.warning,
                                        size: 18,
                                        color: item.success ? palette.primary : palette.dangerFill,
                                      ),
                                      const SizedBox(width: CampusGap.small),
                                      Expanded(
                                        child: Text(
                                          item.kind == LeaveRecordKind.leave ? '请假提交' : '销假提交',
                                          style: const TextStyle(fontSize: CampusFontSize.body, fontWeight: FontWeight.w600),
                                        ),
                                      ),
                                      Text(
                                        item.timestamp,
                                        style: TextStyle(fontSize: CampusFontSize.secondary, color: palette.onSurfaceVariant),
                                      ),
                                    ],
                                  ),
                                  const SizedBox(height: CampusGap.tight),
                                  Text(item.summary, style: const TextStyle(fontSize: CampusFontSize.secondary)),
                                  if (item.aprvId != null)
                                    Text(
                                      '审批 ID：${item.aprvId}',
                                      style: TextStyle(fontSize: CampusFontSize.secondary, color: palette.onSurfaceVariant),
                                    ),
                                ],
                              ),
                            );
                          },
                        ),
                ),
              ],
            ),
          ),
        );
      },
    );
  }

  @override
  Widget build(BuildContext context) {
    final palette = CampusPalette.of(context);
    return Scaffold(
      appBar: AppBar(
        leading: IconButton(
          tooltip: '返回',
          icon: const CampusIcon(CampusIcons.back),
          onPressed: () => context.pop(),
        ),
        title: const Text('学习通请假'),
        actions: [
          CampusGlassCircleButton(
            size: 44,
            label: '模拟请假页面',
            icon: const CampusIcon(CampusIcons.terms),
            onPressed: _openSimulation,
          ),
          const SizedBox(width: CampusGap.small),
          Padding(
            padding: const EdgeInsets.only(right: 8),
            child: CampusMenuButton(
              label: '更多操作',
              onOpen: _openMenu,
            ),
          ),
        ],
      ),
      body: _initializing
          ? const Center(child: CampusLoading(label: '正在加载请假模块'))
          : CampusToastAnchor(
              child: CampusScrollFade(
                child: SafeArea(
                  bottom: false,
                  child: ListView(
                    padding: campusScrollPadding(context, const EdgeInsets.fromLTRB(16, 12, 16, 24)),
                    children: [
                      _buildSimulationCard(palette),
                      const SizedBox(height: CampusGap.large),
                      _buildAuthCard(palette),
                      const SizedBox(height: CampusGap.large),
                      CampusSegmented<_LeaveTab>(
                        values: _LeaveTab.values,
                        label: (value) => value == _LeaveTab.leave ? '请假' : '销假',
                        selected: _tab,
                        onSelected: _submitting ? null : (value) => setState(() => _tab = value),
                      ),
                      const SizedBox(height: CampusGap.large),
                      if (_tab == _LeaveTab.leave) _buildLeaveCard(palette) else _buildCancelCard(palette),
                      if (_error != null) ...[
                        const SizedBox(height: CampusGap.medium),
                        CampusSurface(
                          padding: const EdgeInsets.all(14),
                          child: Row(
                            children: [
                              CampusIcon(CampusIcons.warning, color: palette.dangerFill, size: 20),
                              const SizedBox(width: CampusGap.small),
                              Expanded(child: Text(_error!, style: TextStyle(fontSize: CampusFontSize.secondary, color: palette.dangerFill))),
                            ],
                          ),
                        ),
                      ],
                      if (_lastResult != null) ...[
                        const SizedBox(height: CampusGap.medium),
                        _buildResultCard(_lastResult!, palette),
                      ],
                    ],
                  ),
                ),
              ),
            ),
    );
  }

  Widget _buildSimulationCard(CampusPalette palette) {
    final detectedName = _detectedAccountLabel;
    return CampusSurface(
      selected: true,
      onTap: _openSimulation,
      padding: const EdgeInsets.all(16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              CampusIcon(CampusIcons.terms, color: palette.primary),
              const SizedBox(width: CampusGap.medium),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    const Text('模拟请假页面', style: TextStyle(fontSize: CampusFontSize.cardTitle, fontWeight: FontWeight.w600)),
                    const SizedBox(height: CampusGap.hairline),
                    Text(
                      detectedName != null
                          ? '已检测到学习通账号（$detectedName），支持一键填充 8 项学籍基础信息'
                          : '全屏本地预览，一键填充学籍信息需先登录学习通账号',
                      style: TextStyle(fontSize: CampusFontSize.secondary, color: palette.onSurfaceVariant),
                    ),
                  ],
                ),
              ),
            ],
          ),
          const SizedBox(height: CampusGap.medium),
          Row(
            children: [
              Expanded(
                child: FilledButton.icon(
                  onPressed: _openSimulation,
                  icon: const CampusIcon(CampusIcons.next, size: 18),
                  label: const Text('打开模拟页'),
                ),
              ),
              const SizedBox(width: CampusGap.small),
              Expanded(
                child: OutlinedButton.icon(
                  onPressed: () => _openSimulation(autoFillOnLoad: true),
                  icon: const CampusIcon(CampusIcons.check, size: 18),
                  label: const Text('一键填充进入'),
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _buildAuthCard(CampusPalette palette) {
    final hasCookie = _cookies.isNotEmpty && !_editingAuth;
    if (hasCookie) {
      final info = _account;
      final parts = [
        if (info != null && info.studentNo.isNotEmpty) info.studentNo,
        if (info != null && info.department.isNotEmpty) info.department,
        if (info != null && info.className.isNotEmpty) info.className,
      ];
      return CampusSurface(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              children: [
                CampusIcon(CampusIcons.account, color: palette.primary),
                const SizedBox(width: CampusGap.small),
                Expanded(
                  child: Text(
                    info != null ? '${info.uname}（UID ${info.uid}）' : '已配置超星 OA Cookie',
                    style: const TextStyle(fontSize: CampusFontSize.cardTitle, fontWeight: FontWeight.w600),
                  ),
                ),
                TextButton(
                  onPressed: _authBusy ? null : () => setState(() => _editingAuth = true),
                  child: const Text('更换'),
                ),
              ],
            ),
            if (parts.isNotEmpty) ...[
              const SizedBox(height: CampusGap.tight),
              DotSeparatedText(
                parts.join(' · '),
                style: TextStyle(fontSize: CampusFontSize.secondary, color: palette.onSurfaceVariant),
              ),
            ],
            if (info != null && info.counselorName.isNotEmpty) ...[
              const SizedBox(height: CampusGap.hairline),
              Text(
                '辅导员：${info.counselorName}',
                style: TextStyle(fontSize: CampusFontSize.secondary, color: palette.onSurfaceVariant),
              ),
            ],
            const SizedBox(height: CampusGap.small),
            Align(
              alignment: Alignment.centerLeft,
              child: FilledButton.tonalIcon(
                onPressed: _authBusy ? null : () => _verifyCookies(_cookies, silent: false),
                icon: const CampusIcon(CampusIcons.sync, size: 18),
                label: Text(_authBusy ? '校验中…' : '刷新校验登录状态'),
              ),
            ),
          ],
        ),
      );
    }

    return CampusSurface(
      padding: const EdgeInsets.all(16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              const Expanded(
                child: Text('超星 OA 登录凭据', style: TextStyle(fontSize: CampusFontSize.cardTitle, fontWeight: FontWeight.w600)),
              ),
              if (_cookies.isNotEmpty)
                TextButton(
                  onPressed: () => setState(() => _editingAuth = false),
                  child: const Text('取消'),
                ),
            ],
          ),
          const SizedBox(height: CampusGap.medium),
          CampusSegmented<_AuthTab>(
            values: _AuthTab.values,
            label: (tab) => switch (tab) {
              _AuthTab.password => '账号登录',
              _AuthTab.cookie => '粘贴 Cookie',
              _AuthTab.web => '网页登录',
            },
            selected: _authTab,
            onSelected: _authBusy ? null : (tab) => setState(() => _authTab = tab),
          ),
          const SizedBox(height: CampusGap.medium),
          switch (_authTab) {
            _AuthTab.password => Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                TextField(
                  controller: _phoneCtrl,
                  keyboardType: TextInputType.phone,
                  decoration: const InputDecoration(labelText: '学习通手机号'),
                ),
                const SizedBox(height: CampusGap.medium),
                TextField(
                  controller: _passwordCtrl,
                  obscureText: true,
                  decoration: const InputDecoration(labelText: '密码（不落库，仅换取 Cookie）'),
                ),
                const SizedBox(height: CampusGap.medium),
                FilledButton.icon(
                  onPressed: _authBusy ? null : _loginWithPassword,
                  icon: const CampusIcon(CampusIcons.login, size: 18),
                  label: Text(_authBusy ? '登录中…' : '登录并校验 OA'),
                ),
              ],
            ),
            _AuthTab.cookie => Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                TextField(
                  controller: _cookieCtrl,
                  minLines: 2,
                  maxLines: 4,
                  decoration: const InputDecoration(labelText: 'CHAOXING_COOKIES（不含 Cookie: 前缀）'),
                ),
                const SizedBox(height: CampusGap.medium),
                Row(
                  children: [
                    Expanded(
                      child: TextField(
                        controller: _manualUidCtrl,
                        decoration: const InputDecoration(labelText: '兜底 UID（可选）'),
                      ),
                    ),
                    const SizedBox(width: CampusGap.medium),
                    Expanded(
                      child: TextField(
                        controller: _manualNameCtrl,
                        decoration: const InputDecoration(labelText: '兜底姓名（可选）'),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: CampusGap.medium),
                FilledButton.icon(
                  onPressed: _authBusy ? null : _savePastedCookie,
                  icon: const CampusIcon(CampusIcons.check, size: 18),
                  label: Text(_authBusy ? '校验中…' : '保存并校验 Cookie'),
                ),
              ],
            ),
            _AuthTab.web => Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Text(
                  '打开超星 OA 网页登录后点右上角获取',
                  style: TextStyle(fontSize: CampusFontSize.secondary, color: palette.onSurfaceVariant),
                ),
                const SizedBox(height: CampusGap.medium),
                FilledButton.icon(
                  onPressed: _authBusy ? null : _openWebLogin,
                  icon: const CampusIcon(CampusIcons.web, size: 18),
                  label: const Text('打开网页登录'),
                ),
              ],
            ),
          },
        ],
      ),
    );
  }

  Widget _buildLeaveCard(CampusPalette palette) => CampusSurface(
    padding: const EdgeInsets.all(16),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          children: [
            const Expanded(
              child: Text('请假参数', style: TextStyle(fontSize: CampusFontSize.cardTitle, fontWeight: FontWeight.w600)),
            ),
            TextButton.icon(
              onPressed: _submitting ? null : () => _applyDefaultSchedule(save: true),
              icon: const CampusIcon(CampusIcons.restore, size: 18),
              label: const Text('默认周五至周日'),
            ),
          ],
        ),
        const SizedBox(height: CampusGap.small),
        TextField(
          controller: _startCtrl,
          decoration: const InputDecoration(labelText: '开始时间（YYYY-MM-DD HH:mm）'),
        ),
        const SizedBox(height: CampusGap.medium),
        TextField(
          controller: _endCtrl,
          decoration: const InputDecoration(labelText: '结束时间（YYYY-MM-DD HH:mm）'),
        ),
        const SizedBox(height: CampusGap.medium),
        Row(
          children: [
            Expanded(
              child: TextField(
                controller: _applyDateCtrl,
                decoration: const InputDecoration(labelText: '申请日期（YYYY-MM-DD）'),
              ),
            ),
            const SizedBox(width: CampusGap.medium),
            Expanded(
              child: TextField(
                controller: _durationCtrl,
                readOnly: true,
                decoration: const InputDecoration(labelText: '请假时长（天）'),
              ),
            ),
          ],
        ),
        const SizedBox(height: CampusGap.large),
        Text('请假类型', style: TextStyle(fontSize: CampusFontSize.secondary, color: palette.onSurfaceVariant)),
        const SizedBox(height: CampusGap.small),
        Wrap(
          spacing: CampusGap.small,
          runSpacing: CampusGap.small,
          children: [
            for (final type in leaveTypeOptions)
              CampusGlassChip(
                label: type,
                selected: _leaveType == type,
                onSelected: _submitting ? null : (_) => setState(() => _leaveType = type),
              ),
          ],
        ),
        const SizedBox(height: CampusGap.medium),
        SwitchListTile(
          contentPadding: EdgeInsets.zero,
          title: const Text('是否出校'),
          value: _outOfCampus,
          onChanged: _submitting ? null : (v) => setState(() => _outOfCampus = v),
        ),
        SwitchListTile(
          contentPadding: EdgeInsets.zero,
          title: const Text('是否出市'),
          value: _outOfCity,
          onChanged: _submitting ? null : (v) => setState(() => _outOfCity = v),
        ),
        SwitchListTile(
          contentPadding: EdgeInsets.zero,
          title: const Text('是否省外'),
          value: _outOfProvince,
          onChanged: _submitting ? null : (v) => setState(() => _outOfProvince = v),
        ),
        const SizedBox(height: CampusGap.small),
        TextField(
          controller: _contactCtrl,
          decoration: const InputDecoration(labelText: '宿舍 / 联系方式（默认 1012）'),
        ),
        const SizedBox(height: CampusGap.large),
        Row(
          children: [
            const Expanded(
              child: Text('面部照片（objectId）', style: TextStyle(fontSize: CampusFontSize.secondary)),
            ),
            FilledButton.tonalIcon(
              onPressed: _uploadingPhoto || _submitting ? null : _uploadPhoto,
              icon: const CampusIcon(CampusIcons.images, size: 18),
              label: Text(_uploadingPhoto ? '上传中…' : '选图上传'),
            ),
          ],
        ),
        const SizedBox(height: CampusGap.small),
        TextField(
          controller: _photoIdCtrl,
          decoration: const InputDecoration(labelText: 'PHOTO_OBJECT_ID（32 位十六进制）'),
        ),
        const SizedBox(height: CampusGap.medium),
        TextField(
          controller: _photoNameCtrl,
          decoration: const InputDecoration(labelText: 'PHOTO_FILE_NAME（默认 photo.jpg）'),
        ),
        const SizedBox(height: CampusGap.large),
        FilledButton.icon(
          style: campusProminent,
          onPressed: _submitting ? null : _submitLeave,
          icon: const CampusIcon(CampusIcons.send, size: 18),
          label: Text(_submitting ? (_progressStep ?? '提交中…') : '提交请假申请'),
        ),
      ],
    ),
  );

  Widget _buildCancelCard(CampusPalette palette) => CampusSurface(
    padding: const EdgeInsets.all(16),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          children: [
            const Expanded(
              child: Text('销假参数', style: TextStyle(fontSize: CampusFontSize.cardTitle, fontWeight: FontWeight.w600)),
            ),
            TextButton.icon(
              onPressed: _submitting ? null : () => setState(() => _cancelTimeCtrl.text = currentBeijingDateTime()),
              icon: const CampusIcon(CampusIcons.restore, size: 18),
              label: const Text('刷新当前时间'),
            ),
          ],
        ),
        const SizedBox(height: CampusGap.small),
        TextField(
          controller: _cancelTimeCtrl,
          decoration: const InputDecoration(labelText: '销假时间（YYYY-MM-DD HH:mm）'),
        ),
        const SizedBox(height: CampusGap.medium),
        Row(
          children: [
            Expanded(
              child: TextField(
                controller: _latCtrl,
                decoration: const InputDecoration(labelText: '纬度（CANCEL_LAT）'),
              ),
            ),
            const SizedBox(width: CampusGap.medium),
            Expanded(
              child: TextField(
                controller: _lngCtrl,
                decoration: const InputDecoration(labelText: '经度（CANCEL_LNG）'),
              ),
            ),
          ],
        ),
        const SizedBox(height: CampusGap.medium),
        TextField(
          controller: _addrCtrl,
          decoration: const InputDecoration(labelText: '定位地址（CANCEL_ADDRESS）'),
        ),
        const SizedBox(height: CampusGap.large),
        FilledButton.icon(
          style: campusProminent,
          onPressed: _submitting ? null : _submitCancel,
          icon: const CampusIcon(CampusIcons.send, size: 18),
          label: Text(_submitting ? (_progressStep ?? '提交中…') : '提交销假申请'),
        ),
      ],
    ),
  );

  Widget _buildResultCard(LeaveSubmitResult result, CampusPalette palette) => CampusSurface(
    padding: const EdgeInsets.all(16),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          children: [
            CampusIcon(
              result.success ? CampusIcons.success : CampusIcons.warning,
              color: result.success ? palette.primary : palette.dangerFill,
            ),
            const SizedBox(width: CampusGap.small),
            Expanded(
              child: Text(
                result.message,
                style: const TextStyle(fontSize: CampusFontSize.cardTitle, fontWeight: FontWeight.w600),
              ),
            ),
          ],
        ),
        if (result.aprvId != null && !_settings.secretsMode) ...[
          const SizedBox(height: CampusGap.tight),
          Text('审批 ID：${result.aprvId}', style: TextStyle(fontSize: CampusFontSize.secondary, color: palette.onSurfaceVariant)),
        ],
        if (result.logs.isNotEmpty) ...[
          const SizedBox(height: CampusGap.small),
          SelectableText(
            result.logs.join('\n'),
            style: TextStyle(fontSize: CampusFontSize.secondary, fontFamily: 'monospace', color: palette.onSurfaceVariant),
          ),
        ],
      ],
    ),
  );
}
