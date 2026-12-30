import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:uuid/uuid.dart';

import 'package:superxd/domain/anime_media_resolve.dart' show campusPublicUrl;
import 'package:superxd/domain/anime_models.dart';
import 'package:superxd/domain/anime_sync_models.dart';
import 'package:superxd/domain/campus_log.dart';
import 'package:superxd/domain/share_card.dart';
import 'package:superxd/theme/campus_glass_controls.dart';
import 'package:superxd/theme/campus_icons.dart';
import 'package:superxd/theme/campus_loading.dart';
import 'package:superxd/theme/campus_palette.dart';
import 'package:superxd/theme/campus_theme.dart';
import 'package:superxd/theme/campus_tokens.dart';
import 'package:superxd/theme/campus_transitions.dart';
import 'package:superxd/theme/dot_separated_text.dart';
import 'package:superxd/toolbox/cinema/anime/anime_share_sheet.dart';
import 'package:superxd/toolbox/cinema/anime/player/anime_player_overlays.dart';
import 'package:superxd/toolbox/cinema/cinema_engine.dart';

typedef AnimeRoomIdentity = ({String subjectId, String episodeId, int cutDurationMs});
typedef AnimeRoomChat = ({String username, String message});

/// 宿主把工作区的 openSyncPlay 和已校验的两路事件接到这里。握手、心跳、重连均留给工作区。
typedef AnimeSyncplayOpen = Future<AnimeSyncplayRoom> Function({
  required Uri endpoint,
  required String username,
  required String room,
  required AnimeRoomIdentity identity,
  String? password,
});

enum AnimeRoomSignal { connected, disconnected, reconnecting, mismatch, episode, playback, users, error }

final class AnimeRoomEvent {
  const AnimeRoomEvent(
    this.type, {
    this.username,
    this.identity,
    this.positionMs,
    this.paused,
    this.doSeek = false,
    this.speed = 1,
    this.users = const [],
  });

  final AnimeRoomSignal type;
  final String? username;
  final AnimeRoomIdentity? identity;
  final int? positionMs;
  final bool? paused;
  final bool doSeek;
  final double speed;
  final List<String> users;
}

final class AnimeSyncplayRoom {
  const AnimeSyncplayRoom({
    required this.events,
    required this.chats,
    required this.rttMs,
    required this.connect,
    required this.close,
    required this.sendChat,
    required this.setIdentity,
    required this.updatePlayback,
    required this.takeInvitation,
    this.configureFile,
    this.shareCard,
  });

  final Stream<AnimeRoomEvent> events;
  final Stream<AnimeRoomChat> chats;
  final double? Function() rttMs;
  final Future<void> Function() connect, close;
  final Future<void> Function(String message) sendChat;
  final Future<void> Function(AnimeRoomIdentity identity) setIdentity;
  final void Function(List<String> titles, AnimeEpisode episode)? configureFile;
  final Future<void> Function({
    required int positionMs,
    required bool paused,
    required double rate,
    required bool buffering,
    required bool doSeek,
    required bool fromRemote,
  })
  updatePlayback;

  /// 用网关的 SyncPlayInvitation.take 校验和生成，邀请中没有服务器、凭据或媒体地址。
  final Map<String, String> Function(String title, String episode) takeInvitation;
  final Future<void> Function(BuildContext context, ShareCard card)? shareCard;
}

void _log(String action, Object error, StackTrace stack) {
  campusLog('[AnimeSyncPlay] action=$action errorType=${error.runtimeType}\n$stack');
}

enum _Phase { idle, joining, connected, disconnected, reconnecting }

// 明文链接只能提示用户打开开关，不能替用户决定。链接只预填地址与房间，不能嵌入密码。
({Uri endpoint, String? room})? _roomTarget(String input) {
  final raw = input.trim();
  if (raw.length > 2048 || raw.contains(RegExp(r'[\s\\\x00-\x1f\x7f]'))) return null;
  try {
    final link = Uri.parse(raw.contains('://') ? raw : 'syncplay://$raw');
    if (!const {'syncplay', 'starttls', 'tls', 'https', 'tcp'}.contains(link.scheme) ||
        link.host.isEmpty ||
        link.host.contains('%') ||
        link.authority.contains('@') ||
        link.hasFragment ||
        !{'', '/'}.contains(link.path) ||
        link.hasPort && (link.port < 1 || link.port > 65535)) {
      return null;
    }
    if (campusPublicUrl(Uri(scheme: 'https', host: link.host).toString()) == null) return null;
    if (!link.hasQuery) return (endpoint: link, room: null);
    final fields = link.queryParametersAll;
    final name = fields['room']?.singleOrNull;
    final mode = fields['transport']?.singleOrNull ?? 'starttls';
    if (link.scheme != 'syncplay' ||
        name == null ||
        name.trim() != name ||
        !isPublicAnimeLabel(name, maxLength: 128) ||
        !{'starttls', 'tls', 'tcp'}.contains(mode) ||
        fields.entries.any((e) => !{'room', 'transport'}.contains(e.key) || e.value.length != 1)) {
      return null;
    }
    final server = Uri(scheme: mode, host: link.host, port: link.hasPort ? link.port : 8999);
    return (endpoint: server, room: name);
  } on FormatException {
    return null;
  }
}

// [人工决策-2026-12-24 17:20:00] 默认 TLS，可按会话选公网明文，剧集不符时不执行远端控制。
class AnimeSyncplayController extends ChangeNotifier {
  AnimeSyncplayController({
    required this.open,
    required this.title,
    this.aliases = const [],
    required this.episode,
    required this.state,
    required this.seek,
    required this.setPlaying,
    required this.setRate,
    this.baseRate,
    this.buffering,
  });

  final AnimeSyncplayOpen? open;
  final String title;
  final List<String> aliases;
  AnimeEpisode episode;
  final CinemaEngineState Function() state;
  final Future<void> Function(Duration) seek;
  final Future<void> Function(bool) setPlaying;
  final Future<void> Function(double) setRate;
  final double Function()? baseRate;
  final bool Function()? buffering;
  AnimeSyncplayRoom? _room;
  Uri? _endpoint;
  AnimeRoomIdentity? _announced;
  int _playbackVersion = 0;
  int _mediaVersion = 0;
  int _publication = 0;
  int? _readyVersion;
  bool _switching = false;
  StreamSubscription<AnimeRoomEvent>? _events;
  StreamSubscription<AnimeRoomChat>? _chats;
  AnimeRoomIdentity get _identity =>
      (subjectId: episode.subjectId, episodeId: episode.episodeId, cutDurationMs: state().duration.inMilliseconds);

  var _phase = _Phase.idle;
  var _generation = 0;
  var _disposed = false;
  String _roomName = '', _self = '';
  String? _warning;
  List<String> _users = const [];
  // 只保留本次入房后最近的百条，不落盘，也不转给弹幕引擎。
  final _messages = <AnimeRoomChat>[];
  bool get connected => _phase == _Phase.connected;

  // 房间协议不下发角色。当前界面只有「创建房间」发起者可手动跳转，
  // 通过邀请或填写房间名加入的成员跟随远端时钟。
  bool _createdHere = false;
  bool get canSeek => _phase == _Phase.idle || _createdHere;
  String? get warning => _warning;
  bool get _ready => connected && !_switching && _readyVersion == _mediaVersion && _announced == _identity;

  void suspend() {
    final freeze = _ready;
    _switching = true;
    _interrupt();
    if (freeze) unawaited(_publish(fromRemote: true));
  }

  Future<void> resume(AnimeEpisode next) async {
    if (_disposed) return;
    final version = ++_mediaVersion;
    _playbackVersion++;
    _pending = null;
    episode = next;
    _switching = false;
    // 先排空异步房间流里同一剪辑的旧建议，再撤掉新内核可能继承的临时倍速。
    if (_room != null) await Future<void>.delayed(Duration.zero);
    if (_disposed || version != _mediaVersion) return;
    await _restoreRate();
    if (_disposed || version != _mediaVersion) return;
    if (connected) await _announce();
  }

  void _interrupt() {
    _mediaVersion++;
    _playbackVersion++;
    _pending = null;
    if (!_switching) unawaited(_restoreRate());
  }

  Future<void> _announce() async {
    final client = _room;
    if (_switching || client == null) return;
    final identity = _identity, version = _mediaVersion;
    bool current() => version == _mediaVersion && client == _room && connected && !_switching && identity == _identity;
    try {
      if (_announced != identity) {
        _announced = null;
        client.configureFile?.call([title, ...aliases], episode);
        await client.setIdentity(identity);
      }
      if (!current()) return;
      _announced = identity;
      _readyVersion = version;
      await _publish(fromRemote: true);
    } catch (error, stack) {
      _log('identity', error, stack);
      if (current()) {
        await leave();
        if (!_disposed && _phase == _Phase.idle) {
          _warning = '剧集身份同步失败，已退出房间';
          notifyListeners();
        }
      }
    }
  }

  Future<void> show(BuildContext context, {AnimeSyncPlayShare? invitation}) {
    final valid = AnimePlayerOverlays.capture(context);
    return showAnimePlayerSheet<void>(
      context: context,
      builder: (_) => CampusSheetPanel(child: _RoomSheet(this, invitation, valid)),
    );
  }

  Future<void> join({
    required String address,
    required String username,
    required String room,
    String? password,
    bool createdHere = false,
    bool plainTcp = false,
    bool Function()? isCurrent,
  }) async {
    final factory = open;
    if (_disposed || _phase != _Phase.idle || factory == null || isCurrent?.call() == false) return;
    final target = _roomTarget(address);
    if (target == null || !plainTcp && target.endpoint.scheme == 'tcp') {
      _warning = target == null ? '请填写公网 TLS 服务器地址或房间邀请链接' : '此房间使用明文 TCP，请手动开启或换用 TLS';
      notifyListeners();
      return;
    }
    if (plainTcp &&
        ((password?.isNotEmpty ?? false) ||
            target.room != null && target.endpoint.scheme != 'tcp' ||
            const {'tls', 'https', 'starttls'}.contains(target.endpoint.scheme))) {
      _warning = '明文 TCP 不支持密码，请核对地址或改用 TLS';
      notifyListeners();
      return;
    }
    final endpoint = plainTcp ? target.endpoint.replace(scheme: 'tcp') : target.endpoint;
    if (target.room != null && (createdHere || room.isNotEmpty && room.trim() != target.room)) {
      _warning = '房间名与邀请链接不一致';
      notifyListeners();
      return;
    }
    room = target.room ?? room;
    if (_switching || username.trim().isEmpty || room.trim().isEmpty || _identity.cutDurationMs <= 0) {
      _warning = _switching || _identity.cutDurationMs <= 0 ? '请等待播放器读取片长' : '请填写昵称和房间名';
      notifyListeners();
      return;
    }
    final generation = ++_generation;
    _createdHere = createdHere;
    _roomName = room.trim();
    _self = username.trim();
    _phase = _Phase.joining;
    _warning = null;
    notifyListeners();
    try {
      final identity = _identity;
      final client = await factory(
        endpoint: endpoint,
        username: _self,
        room: _roomName,
        identity: identity,
        password: password == '' ? null : password,
      );
      if (_generation != generation || isCurrent?.call() == false) {
        if (_generation == generation) await leave();
        await client.close();
        return;
      }
      _room = client;
      client.configureFile?.call([title, ...aliases], episode);
      _endpoint = endpoint;
      _announced = identity;
      void failed(Object error, StackTrace stack) {
        _log('stream', error, stack);
        if (_generation == generation) _event(const AnimeRoomEvent(AnimeRoomSignal.error));
      }

      _events = client.events.listen(
        (event) {
          if (_generation == generation) _event(event);
        },
        onError: failed,
        onDone: () {
          if (_generation == generation) _event(const AnimeRoomEvent(AnimeRoomSignal.disconnected));
        },
      );
      _chats = client.chats.listen((chat) {
        if (_generation != generation) return;
        if (_messages.length == 100) _messages.removeAt(0);
        _messages.add(chat);
        notifyListeners();
      }, onError: failed);
      await client.connect();
      if (_generation == generation && isCurrent?.call() == false) await leave();
    } catch (error, stack) {
      if (_generation != generation) return;
      _log('join', error, stack);
      await leave();
      if (_disposed || _phase != _Phase.idle) return;
      _warning = '连接失败，请核对服务器、密码和联网设置';
      notifyListeners();
    }
  }

  void _event(AnimeRoomEvent event) {
    switch (event.type) {
      case AnimeRoomSignal.connected:
        _phase = _Phase.connected;
        _warning = null;
        _self = event.username ?? _self;
        unawaited(_announce());
      case AnimeRoomSignal.disconnected:
      case AnimeRoomSignal.reconnecting:
      case AnimeRoomSignal.error:
        _phase = event.type == AnimeRoomSignal.reconnecting ? _Phase.reconnecting : _Phase.disconnected;
        _users = const [];
        _warning = null;
        _interrupt();
      case AnimeRoomSignal.users:
        _users = event.users;
      case AnimeRoomSignal.mismatch:
      case AnimeRoomSignal.episode:
        _pending = null;
        _playbackVersion++;
        unawaited(_restoreRate());
        _warning = '剧集或剪辑不同，已忽略对方的播放操作';
      case AnimeRoomSignal.playback:
        if (!_ready) return;
        if (event.identity != _identity) {
          _event(const AnimeRoomEvent(AnimeRoomSignal.mismatch));
          return;
        }
        if (event.positionMs == null || event.paused == null) return;
        _pending = event;
        if (!_following) unawaited(_follow());
        return;
    }
    notifyListeners();
  }

  bool _following = false;
  AnimeRoomEvent? _pending;
  double? _userRate, _roomRate;
  final _rates = AnimeSyncLock();

  Future<bool> _clearAdjustment() async {
    final rate = _userRate == null ? null : baseRate?.call() ?? _userRate;
    final restore = rate != null && rate != _roomRate && state().rate == _roomRate;
    if (restore) await setRate(rate);
    _userRate = _roomRate = null;
    return restore;
  }

  // 离开跟播时撤掉临时纠偏，含断线时仍在写入内核的那次。用户手动改过倍速则保留。
  Future<void> _restoreRate() => _rates.synchronized(() async {
    if (_disposed || _switching || _userRate == null) return;
    try {
      if (await _clearAdjustment() && _ready) await _publish(fromRemote: true);
    } catch (error, stack) {
      _log('restore_rate', error, stack);
    }
  });

  // 播放器等待跳转期间只留最新建议。状态回填只校正客户端时钟，不把远端命令再次广播。
  Future<void> _follow() async {
    _following = true;
    final version = _playbackVersion;
    bool current() => _playbackVersion == version && connected;
    try {
      while (current() && _pending != null) {
        final event = _pending!;
        _pending = null;
        if (event.identity != _identity) break;
        if (event.doSeek) await seek(Duration(milliseconds: event.positionMs!));
        if (!current()) break;
        if (state().playing == event.paused) await setPlaying(!event.paused!);
        if (!current()) break;
        await _rates.synchronized(() async {
          if (!current()) return;
          // 无偏差、暂停或跳转时撤销临时纠偏，保留用户选择的基础倍速。
          if (event.speed == 1) {
            await _clearAdjustment();
            return;
          }
          final rate = state().rate;
          if (rate == event.speed) return;
          if (rate != _roomRate) _userRate = baseRate?.call() ?? rate;
          await setRate(event.speed);
          _roomRate = state().rate;
        });
        if (!current()) break;
        if (_warning != null) {
          _warning = null;
          notifyListeners();
        }
        await _publish(fromRemote: true);
      }
    } catch (error, stack) {
      _log('follow', error, stack);
      if (current()) {
        _warning = '跟播失败，请核对播放状态';
        notifyListeners();
      }
    } finally {
      _following = false;
      if (_pending != null && connected) unawaited(_follow());
    }
  }

  Future<void> updatePlayback({bool doSeek = false, bool rateChanged = false}) async {
    if (rateChanged) {
      _userRate = _roomRate = null;
      _pending = null;
      _playbackVersion++;
    }
    if (!_ready || _following && !rateChanged) return;
    await _publish(doSeek: doSeek, fromRemote: false);
  }

  bool _buffering = false;
  void syncBuffering() {
    if (_ready && !_following && _buffering != (buffering?.call() ?? false)) {
      unawaited(_publish(fromRemote: true));
    }
  }

  Future<void> _publish({required bool fromRemote, bool doSeek = false}) async {
    final client = _room;
    if (client == null) return;
    final version = _playbackVersion, publication = ++_publication;
    try {
      final now = state();
      _buffering = _switching || (buffering?.call() ?? false);
      await client.updatePlayback(
        positionMs: now.position.inMilliseconds.clamp(0, now.duration.inMilliseconds),
        paused: !now.playing,
        rate: now.rate,
        buffering: _buffering,
        doSeek: doSeek,
        fromRemote: fromRemote,
      );
    } catch (error, stack) {
      _log('publish', error, stack);
      if (_room == client && version == _playbackVersion && publication == _publication && connected) {
        _warning = '播放状态未同步';
        notifyListeners();
      }
    }
  }

  Future<void> sendChat(String message) async {
    if (!connected) throw StateError('请先加入房间');
    final text = message.trim();
    if (text.isEmpty || text.length > 1000) throw ArgumentError('聊天内容无效');
    await _room!.sendChat(text);
  }

  // [人工决策-2026-12-24 17:20:00] 可复用链接只带公开服务器、连接方式和房号。
  String invitation() {
    if (!connected || _switching || _announced != _identity) throw StateError('请等待剧集身份同步');
    if (!isPublicAnimeLabel(_roomName, maxLength: 128)) throw StateError('房间名包含私密信息');
    final endpoint = _endpoint!;
    return Uri(
      scheme: 'syncplay',
      host: endpoint.host,
      port: endpoint.hasPort || endpoint.scheme == 'https' ? endpoint.port : 8999,
      queryParameters: {
        'room': _roomName,
        if (endpoint.scheme == 'tcp') 'transport': 'tcp',
        if (endpoint.scheme == 'tls' || endpoint.scheme == 'https') 'transport': 'tls',
      },
    ).toString();
  }

  AnimeSyncPlayShare invitationCard() {
    if (!connected || _switching || _announced != _identity) throw StateError('请等待剧集身份同步');
    final endpoint = _endpoint!;
    if (endpoint.scheme == 'tcp') throw StateError('明文房间请使用邀请链接');
    final label = episode.titleCn.trim().isNotEmpty ? episode.titleCn : episode.title;
    final card = _room!.takeInvitation(title, label.trim().isEmpty ? '第 ${episode.episodeNumber} 集' : label);
    return AnimeSyncPlayShare(
      host: endpoint.host,
      port: endpoint.hasPort || endpoint.scheme == 'https' ? endpoint.port : 8999,
      startTls: endpoint.scheme == 'syncplay' || endpoint.scheme == 'starttls',
      room: card['room']!,
      title: card['title']!,
      episodeId: episode.episodeId,
      episodeLabel: card['episode']!,
    );
  }

  Future<void> leave() async {
    _generation++;
    _mediaVersion++;
    _playbackVersion++;
    final client = _room, events = _events, chats = _chats;
    _room = null;
    _endpoint = null;
    _announced = null;
    _events = null;
    _chats = null;
    _phase = _Phase.idle;
    _createdHere = false;
    _warning = null;
    _pending = null;
    _users = const [];
    _messages.clear();
    if (!_disposed) notifyListeners();
    try {
      await Future.wait([?events?.cancel(), ?chats?.cancel(), ?client?.close(), _restoreRate()]);
    } catch (error, stack) {
      _log('leave', error, stack);
    }
  }

  @override
  void dispose() {
    _disposed = true;
    unawaited(leave());
    super.dispose();
  }
}

class _RoomSheet extends StatefulWidget {
  const _RoomSheet(this.controller, this.invitation, this.isCurrent);
  final AnimeSyncplayController controller;
  final bool Function() isCurrent;
  final AnimeSyncPlayShare? invitation;

  @override
  State<_RoomSheet> createState() => _RoomSheetState();
}

class _RoomSheetState extends State<_RoomSheet> {
  AnimeSyncplayController get room => widget.controller;
  late final AnimeRoomIdentity _initialIdentity;
  final _address = TextEditingController();
  final _nickname = TextEditingController();
  final _password = TextEditingController();
  final _name = TextEditingController();
  final _text = TextEditingController();
  bool _sending = false;
  bool _plainTcp = false;
  Timer? _poll;
  int? _rtt;

  @override
  void initState() {
    super.initState();
    if (widget.invitation case final card?) {
      _initialIdentity = room._identity;
      _address.text = card.endpoint.toString();
      _name.text = card.room;
    }
    // 客户端只提供 RTT 的即时读数，面板可见时按心跳频率刷新。
    _poll = Timer.periodic(const Duration(seconds: 2), (_) {
      final value = room._room?.rttMs()?.round();
      if (_rtt != value) setState(() => _rtt = value);
    });
  }

  @override
  void dispose() {
    _poll?.cancel();
    for (final field in [_address, _nickname, _password, _name, _text]) {
      field.dispose();
    }
    super.dispose();
  }

  Future<void> _join({required bool create}) async {
    if (widget.invitation case final card?) {
      if (create ||
          room._switching ||
          card.episodeId != _initialIdentity.episodeId ||
          room._identity != _initialIdentity) {
        showCampusToast(context, '当前剧集已变化，请重新打开邀请');
        return;
      }
      if (_nickname.text.trim().isEmpty) {
        showCampusToast(context, '请填写昵称');
        return;
      }
    }
    // [人工决策-2026-12-24 17:20:00] 预填邀请不主动入房，点加入后直接连接。
    if (create && _name.text.trim().isEmpty) _name.text = 'SXD-${const Uuid().v4()}';
    final joining = room.join(
      isCurrent: widget.isCurrent,
      createdHere: create,
      plainTcp: _plainTcp,
      address: widget.invitation?.endpoint.toString() ?? _address.text,
      username: _nickname.text,
      room: widget.invitation?.room ?? _name.text,
      password: _password.text,
    );
    _password.clear();
    await joining;
  }

  Future<void> _copy() async {
    if (!widget.isCurrent()) return;
    try {
      await Clipboard.setData(ClipboardData(text: room.invitation()));
      if (mounted && widget.isCurrent()) showCampusToast(context, '邀请链接已复制');
    } catch (error, stack) {
      _log('invite', error, stack);
      if (mounted && widget.isCurrent()) showCampusToast(context, '无法复制邀请链接');
    }
  }

  Future<void> _share() async {
    if (!widget.isCurrent()) return;
    try {
      await showAnimeSharePreview(context, room.invitationCard(), room._room?.shareCard);
    } catch (error, stack) {
      _log('share', error, stack);
      if (mounted && widget.isCurrent()) showCampusToast(context, '请核对公开服务器、房间名和剧集信息');
    }
  }

  Future<void> _send() async {
    if (!widget.isCurrent() || _sending || _text.text.trim().isEmpty) return;
    setState(() => _sending = true);
    try {
      await room.sendChat(_text.text);
      if (mounted && widget.isCurrent()) _text.clear();
    } catch (error, stack) {
      _log('chat', error, stack);
      if (mounted && widget.isCurrent()) showCampusToast(context, '发送未确认，请核对聊天记录');
    } finally {
      if (mounted && widget.isCurrent()) setState(() => _sending = false);
    }
  }

  Future<void> _members() => showAnimePlayerSheet<void>(
    context: context,
    builder: (_) => CampusSheetPanel(
      child: ListenableBuilder(
        listenable: room,
        builder: (context, _) {
          final users = [room._self, ...room._users];
          return ListView.builder(
            shrinkWrap: true,
            padding: const EdgeInsets.all(CampusGap.large),
            itemCount: users.length,
            itemBuilder: (_, index) =>
                ListTile(leading: const CampusIcon(CampusIcons.account), title: Text(users[index])),
          );
        },
      ),
    ),
  );

  Widget _field(TextEditingController controller, String label, IconData icon, {bool secret = false, String? hint}) =>
      Padding(
        key: ObjectKey(controller),
        padding: EdgeInsets.only(top: campusFieldGap(context)),
        child: TextField(
          controller: controller,
          readOnly: widget.invitation != null && (controller == _address || controller == _name),
          onChanged: controller == _address && widget.invitation == null
              ? (text) {
                  _password.clear();
                  final target = _roomTarget(text);
                  if (target?.room case final name?) {
                    _name.text = name;
                    _address.text = target!.endpoint.toString();
                  }
                }
              : null,
          obscureText: secret,
          autocorrect: false,
          enableSuggestions: false,
          decoration: InputDecoration(labelText: label, hintText: hint, prefixIcon: CampusIcon(icon)),
        ),
      );

  List<Widget> _entry() => [
    _field(_address, '服务器或邀请链接', CampusIcons.web, hint: 'syncplay://服务器:端口'),
    _field(_nickname, '昵称', CampusIcons.account),
    if (!_plainTcp) _field(_password, '服务器密码（可选）', CampusIcons.lock, secret: true),
    _field(_name, widget.invitation == null ? '房间名（留空建房时自动生成）' : '房间名', CampusIcons.switchAccount),
    if (widget.invitation == null)
      CampusSwitchTile(
        leading: const CampusIcon(CampusIcons.web),
        contentPadding: EdgeInsets.zero,
        title: const Text('使用明文 TCP'),
        subtitle: _plainTcp ? const Text('连接不加密，请勿发送私密信息') : null,
        value: _plainTcp,
        onChanged: (value) => setState(() {
          _password.clear();
          _plainTcp = value;
        }),
      ),
    const SizedBox(height: CampusGap.medium),
    const Text('服务器会收到昵称、片名或编号、集号、片长、进度和聊天。'),
    const SizedBox(height: CampusGap.medium),
    Wrap(
      spacing: CampusGap.small,
      runSpacing: CampusGap.small,
      children: [
        FilledButton.icon(
          onPressed: () => _join(create: false),
          icon: const CampusIcon(CampusIcons.login),
          label: const Text('加入房间'),
        ),
        if (widget.invitation == null)
          FilledButton.tonalIcon(
            onPressed: () => _join(create: true),
            icon: const CampusIcon(CampusIcons.add),
            label: const Text('创建房间'),
          ),
      ],
    ),
  ];

  List<Widget> _session() {
    final phase = room._phase;
    final rtt = room._room?.rttMs()?.round();
    return [
      DotSeparatedText(switch (phase) {
        _Phase.joining => '连接中',
        _Phase.reconnecting => '正在重新连接',
        _Phase.disconnected => '连接已断开',
        _ => '${room._endpoint?.scheme == 'tcp' ? '明文 TCP' : 'TLS'} 已连接 · RTT ${rtt == null ? '测量中' : '$rtt ms'}',
      }),
      const SizedBox(height: CampusGap.small),
      Text('房间「${room._roomName}」'),
      if (room.connected)
        if (room._users.length > 5)
          TextButton.icon(
            onPressed: _members,
            icon: const CampusIcon(CampusIcons.switchAccount),
            label: Text('全部成员（${room._users.length + 1}）'),
          )
        else
          DotSeparatedText('成员 · ${[room._self, ...room._users].join('、')}'),
      Wrap(
        spacing: CampusGap.small,
        runSpacing: CampusGap.small,
        children: [
          if (room.connected) ...[
            FilledButton.tonalIcon(
              onPressed: _copy,
              icon: const CampusIcon(CampusIcons.copy),
              label: const Text('复制邀请链接'),
            ),
            if (room._endpoint?.scheme != 'tcp')
              FilledButton.tonalIcon(
                onPressed: _share,
                icon: const CampusIcon(CampusIcons.share),
                label: const Text('分享一起看邀请'),
              ),
          ],
          TextButton.icon(
            onPressed: () {
              _plainTcp = false;
              _text.clear();
              unawaited(room.leave());
            },
            icon: phase == _Phase.joining ? const CampusLoader(size: 20) : const CampusIcon(CampusIcons.logout),
            label: Text(phase == _Phase.joining ? '取消连接' : '退出房间'),
          ),
        ],
      ),
      if (room.connected)
        Padding(
          padding: EdgeInsets.only(top: campusFieldGap(context)),
          child: TextField(
            enabled: !_sending,
            controller: _text,
            inputFormatters: [LengthLimitingTextInputFormatter(1000)],
            onSubmitted: (_) => _send(),
            decoration: InputDecoration(
              labelText: '房间聊天',
              suffixIcon: IconButton(
                tooltip: '发送到房间',
                onPressed: _sending ? null : _send,
                icon: _sending ? const CampusLoader(size: 20) : const CampusIcon(CampusIcons.send),
              ),
            ),
          ),
        ),
    ];
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: room,
    builder: (context, _) {
      final messages = room._messages.reversed.toList(growable: false);
      final header = [
        Text('一起看', style: Theme.of(context).textTheme.titleLarge),
        if (room.warning case final warning?)
          Text(warning, style: TextStyle(color: CampusPalette.of(context).attentionText)),
        if (room.open == null)
          const Text('当前工作区未启用一起看')
        else if (room._phase == _Phase.idle)
          Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: _entry())
        else
          ..._session(),
      ];
      return ListView.builder(
        shrinkWrap: true,
        padding: const EdgeInsets.all(CampusGap.large),
        itemCount: header.length + messages.length,
        itemBuilder: (context, index) {
          if (index < header.length) return header[index];
          final chat = messages[index - header.length];
          return Padding(
            padding: const EdgeInsets.only(top: CampusGap.small),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(chat.username, style: Theme.of(context).textTheme.titleMedium),
                Text(chat.message),
              ],
            ),
          );
        },
      );
    },
  );
}
