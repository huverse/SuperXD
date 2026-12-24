import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:cryptography/cryptography.dart';
import 'package:http/http.dart' as http;
import 'package:superxd/domain/anime_plugin_models.dart' show animeBangumiRedirect, parseAnimeBangumiCallback;
import 'package:superxd/domain/anime_sync_models.dart';
import 'package:superxd/domain/campus_crypto.dart';
import 'package:superxd/domain/campus_http.dart';
import 'package:superxd/domain/campus_log.dart';
import 'package:superxd/domain/manga_remote_models.dart' show safeMangaRemoteText;
import 'package:superxd/domain/week.dart' show parseIsoDate;
import 'package:superxd/gateway/anime/anime_gateway_http.dart';
import 'package:superxd/local/anime_tracker_vault.dart';

export 'package:superxd/domain/anime_sync_models.dart' show AnimeCollectionLayer;

const _invalid = AnimeGatewayException(AnimeGatewayError.invalidInput);
const _badData = AnimeGatewayException(AnimeGatewayError.invalidResponse);
const _cancelled = AnimeGatewayException(AnimeGatewayError.cancelled);
const _auth = AnimeGatewayException(AnimeGatewayError.http, statusCode: 401);
const _validity = Duration(minutes: 10);
const _api = 'api.bgm.tv';

typedef _Data = Map<String, Object?>;
typedef _Owner = ({int generation, String username});
typedef AnimeBangumiAccount = ({
  String username,
  String nickname,
  AnimeTrackerAuthMode authMode,
  DateTime? expiresAt,
  bool linkedFromShared,
});

enum AnimeCollectionStrategy { localFirst, remoteFirst, newestFirst }

enum AnimeCollectionDecision { localOnly, remoteOnly, unchanged, keepLocal, takeRemote }

typedef AnimeCollectionChange = ({
  AnimeSyncCollection? local,
  AnimeSyncCollection? remote,
  AnimeSyncCollection merged,
  AnimeCollectionDecision decision,
});

/// 本轮只处理选定层。未选中的本机字段保持原样，推送时重新读取其远端值。
final class AnimeCollectionMergeReport {
  AnimeCollectionMergeReport._(this.layer, this.changes, [this._session, this._owner, this.titles = const {}]);
  final _Session? _session;
  final _Owner? _owner;
  final AnimeCollectionLayer layer;
  final List<AnimeCollectionChange> changes;
  final Map<int, String> titles;

  List<AnimeSyncCollection> get merged => [for (final change in changes) change.merged];

  late final _pending = {
    for (final change in changes)
      if (change.decision == AnimeCollectionDecision.keepLocal ||
          change.decision == AnimeCollectionDecision.localOnly && layer != AnimeCollectionLayer.review)
        change.merged.subjectId: change,
  };

  List<AnimeSyncCollection> get pendingPush => [for (final change in _pending.values) change.merged];

  Iterable<AnimeCollectionChange> get conflicts => changes.where(
    (change) =>
        change.decision == AnimeCollectionDecision.keepLocal || change.decision == AnimeCollectionDecision.takeRemote,
  );

  static AnimeCollectionMergeReport merge({
    required Iterable<AnimeSyncCollection> local,
    required Iterable<AnimeSyncCollection> remote,
    required AnimeCollectionStrategy strategy,
    AnimeCollectionLayer layer = AnimeCollectionLayer.status,
  }) {
    Map<int, AnimeSyncCollection> unique(Iterable<AnimeSyncCollection> rows) {
      final byId = <int, AnimeSyncCollection>{};
      for (final row in rows) {
        if (byId.containsKey(row.subjectId)) throw _invalid;
        byId[row.subjectId] = row;
      }
      return byId;
    }

    final left = unique(local);
    final right = unique(remote);
    final ordered = {...left.keys, ...right.keys}.toList()..sort();
    final changes = <AnimeCollectionChange>[];
    for (final id in ordered) {
      final a = left[id];
      final b = right[id];
      // 单独同步评价不创建缺失的追番，状态层只引入状态与隐私标志。
      if ((a == null || b == null) && layer == AnimeCollectionLayer.review) continue;
      final decision = switch ((a, b)) {
        (null, _) => AnimeCollectionDecision.remoteOnly,
        (_, null) => AnimeCollectionDecision.localOnly,
        _ when _select(a!, b!, layer).sameContent(a) => AnimeCollectionDecision.unchanged,
        _
            when strategy == AnimeCollectionStrategy.localFirst ||
                strategy == AnimeCollectionStrategy.newestFirst && a.updatedAt.isAfter(b.updatedAt) =>
          AnimeCollectionDecision.keepLocal,
        _ => AnimeCollectionDecision.takeRemote,
      };
      final value = switch (decision) {
        AnimeCollectionDecision.remoteOnly => layer == AnimeCollectionLayer.status ? _statusOnly(b!) : b!,
        AnimeCollectionDecision.takeRemote => _select(a!, b!, layer),
        _ => a!,
      };
      changes.add((local: a, remote: b, merged: value, decision: decision));
    }
    return AnimeCollectionMergeReport._(layer, List.unmodifiable(changes));
  }
}

AnimeSyncCollection _statusOnly(AnimeSyncCollection item) => AnimeSyncCollection(
  subjectId: item.subjectId,
  status: item.status,
  updatedAt: item.updatedAt,
  isPrivate: item.isPrivate,
);

AnimeSyncCollection _select(AnimeSyncCollection base, AnimeSyncCollection update, AnimeCollectionLayer layer) {
  final review = layer == AnimeCollectionLayer.status ? base : update;
  return AnimeSyncCollection(
    subjectId: base.subjectId,
    status: layer == AnimeCollectionLayer.review ? base.status : update.status,
    rate: review.rate,
    comment: review.comment,
    tags: review.tags,
    // 同步不得把原有私密收藏改为公开。远端缺少可见性时，不能推断为公开。
    isPrivate: base.isPrivate == true || update.isPrivate == true ? true : base.isPrivate,
    // 单独合并时不拿另一层的变更时间给本机未选择字段“续期”。
    updatedAt: layer == AnimeCollectionLayer.all ? update.updatedAt : base.updatedAt,
  );
}

enum AnimeBangumiEpisodeStatus {
  unwatched(0),
  wish(1),
  watched(2),
  dropped(3);

  const AnimeBangumiEpisodeStatus(this.bangumiId);
  final int bangumiId;

  static AnimeBangumiEpisodeStatus _parse(Object? raw) {
    if (raw is! int || raw < 0 || raw >= values.length) throw _badData;
    return values[raw];
  }
}

typedef AnimeBangumiEpisode = ({int subjectId, int bangumiEpisodeId, AnimeBangumiEpisodeStatus status});

enum AnimeEpisodeAction { completed, rewatch, manual }

enum AnimeBangumiWriteResult { applied, alreadyApplied, skipped, nothingPending }

/// 供用户核对的待办。不暴露原始存储内容、回调、令牌或网络地址。
final class AnimeBangumiPending {
  AnimeBangumiPending._(this._owner, this._raw, _Intent intent)
    : collection = intent is _CollectionIntent ? intent.desired : null,
      overwritesReview = intent is _CollectionIntent &&
          intent.before != null && intent.desired.overwritesReviewOf(intent.before!),
      subjectId = intent.subjectId,
      episodeStatus = intent is _EpisodeIntent ? intent.status : null,
      episodeIds = intent is _EpisodeIntent ? List.unmodifiable(intent.before.keys) : const [];

  final int subjectId;
  final AnimeSyncCollection? collection;
  final bool overwritesReview;
  final AnimeBangumiEpisodeStatus? episodeStatus;
  final List<int> episodeIds;
  final _Owner _owner;
  final String _raw;
}

/// 有尚未核对的写入，或重新核对后发现远端字段已变。由调用者展示待办供用户处理。
final class AnimeBangumiWriteConflict implements Exception {
  const AnimeBangumiWriteConflict();
}

int _id(Object? value) {
  if (value is! int || value <= 0 || value > 0x7fffffff) throw _badData;
  return value;
}

T _parse<T>(T Function() parse) {
  try {
    return parse();
  } catch (_, stack) {
    Error.throwWithStackTrace(_badData, stack);
  }
}

_Data _object(String raw) => _parse(() {
  final data = decodeAnimeSyncJson(raw);
  if (data['error'] != null ||
      data['errors'] != null ||
      data['status'] == 'error' ||
      data['code'] != null && (int.tryParse(data['code'].toString()) ?? 0) >= 400 ||
      data['status'] is int && (data['status'] as int) >= 400) {
    throw _badData;
  }
  return data;
});

final _timestamp = RegExp(
  r'^\d{4}-\d\d-\d\dT(?:[01]\d|2[0-3]):[0-5]\d:[0-5]\d(?:\.\d{1,9})?(?:Z|[+-](?:[01]\d|2[0-3]):[0-5]\d)$',
);

AnimeSyncCollection _collection(_Data data) => _parse(() {
  final id = _id(data['subject_id']);
  // 缺字段不能当成空评价，否则单独同步追番状态也可能把原短评、评分或标签清空。
  if (!data.containsKey('rate') || !data.containsKey('comment') || !data.containsKey('tags')) throw _badData;
  final subject = data['subject'] as _Data?;
  if (data['subject_type'] != null && data['subject_type'] != 2 ||
      subject?['id'] != null && subject!['id'] != id ||
      subject?['type'] != null && subject!['type'] != 2) {
    throw _badData;
  }
  // DateTime.parse 会把越界日期进位，不能让错误的时间在 newestFirst 下获得优先权。
  final timestamp = data['updated_at'] as String;
  if (!_timestamp.hasMatch(timestamp)) throw _badData;
  parseIsoDate(timestamp.substring(0, 10));
  final updated = DateTime.parse(timestamp);
  return AnimeSyncCollection(
    subjectId: id,
    status: AnimeSyncStatus.fromBangumiId(data['type'] as int),
    updatedAt: updated,
    rate: data['rate'] as int? ?? 0,
    comment: data['comment'] as String? ?? '',
    tags: (data['tags'] as List<Object?>? ?? []).cast<String>(),
    isPrivate: data['private'] as bool?,
  );
});

void _rejectEcho(AnimeSyncCollection value, AnimeTrackerTokenRecord account) {
  final refresh = account.refreshToken;
  bool echoes(String text) => text.contains(account.accessToken) || refresh != null && text.contains(refresh);
  if (echoes(value.comment) || value.tags.any(echoes)) throw _badData;
}

/// 同一安全存储的多个入口共用授权代次，解绑时撤销队列、门禁与已发出的请求。
final class _Session {
  int generation = 0;
  DateTime? cooldown;
  Completer<void>? active;
}

/// [人工决策-2026-12-23 19:05:06] D9 仅使用用户授权的动漫凭据。真实分集按
/// episode.id 更新，收藏写入从不发送 ep_status 或从总集数推算已看分集。
final class AnimeBangumiSync {
  AnimeBangumiSync({
    required this._vault,
    http.Client? client,
    DateTime Function()? now,
    required this._onBeforeRequest,
  }) : _now = now ?? DateTime.now,
       _http = client == null
           ? CampusHttp.publicOnly('AnimeBangumiSync')
           : CampusHttp('AnimeBangumiSync', client: client);

  static final redirectUri = Uri.parse(animeBangumiRedirect);
  final AnimeTrackerVault _vault;
  final DateTime Function() _now;
  final CampusHttp _http;
  final AnimeBeforeRequest _onBeforeRequest;
  static final _secureSession = _Session();
  static final _sessions = Expando<_Session>();
  late final _Session _session = _vault is SecureAnimeTrackerVault
      ? _secureSession
      : (_sessions[_vault] ??= _Session());
  int get _generation => _session.generation;
  bool _closed = false;
  Completer<void>? _active;
  final _guards = <Completer<void>>{};
  static final _wire = AnimeSyncLock();
  static final _authChanges = AnimeSyncLock();
  static final _writes = AnimeSyncLock();
  static final _elapsed = Stopwatch()..start();
  final _refreshing = <_Owner, Future<AnimeTrackerTokenRecord>>{};
  static Duration _next = Duration.zero;

  void _check(int generation, [AnimeOAuthAttempt? attempt]) {
    if (_closed || _generation != generation || attempt?.active == false) throw _cancelled;
  }

  /// 持有预览时另一入口可能换号。仅返回有效性，不将授权内容交给页面。
  bool Function() captureSession() {
    final generation = _generation;
    return () => !_closed && _generation == generation;
  }

  Future<void> setAutoPush(bool enabled, {required String username}) {
    final owner = (generation: _generation, username: username);
    return _authChanges.synchronized(() async {
      final account = await _account(owner);
      if (!await _vault.replaceIfCurrent(account, account.withAutoPush(enabled))) throw _cancelled;
    });
  }

  void _invalidate() {
    _session.generation++;
    final active = _session.active;
    if (active != null && !active.isCompleted) active.complete();
  }

  void close() {
    if (_closed) return;
    _closed = true;
    final active = _active;
    if (active != null && !active.isCompleted) active.complete();
    for (final guard in _guards) {
      guard.complete();
    }
    _http.close();
  }

  Future<void> _checkAccess(int generation) async {
    _check(generation);
    final stop = Completer<void>();
    _guards.add(stop);
    try {
      await checkAnimeAccess(_onBeforeRequest, stop.future, const Duration(seconds: 12));
      _check(generation);
    } finally {
      _guards.remove(stop);
    }
  }

  /// 在用户确认解除授权后调用，当前代次的在途请求不再提交。
  Future<void> disconnect({bool Function()? confirmed}) {
    if (_closed || confirmed?.call() == false) return Future.error(_cancelled);
    // 无界面确认的调用仍立即撤销在途换票。界面确认只针对当次授权，
    // 若锁内已有换号操作，先等它提交，再核对确认时的代次。
    if (confirmed == null) _invalidate();
    return _authChanges.synchronized(() async {
      if (_closed || confirmed?.call() == false) throw _cancelled;
      _invalidate();
      await _vault.remove();
    });
  }

  Future<String> _send(
    int generation,
    String method,
    Uri url, {
    String? token,
    _Owner? owner,
    Map<String, String>? form,
    _Data? body,
    AnimeOAuthAttempt? attempt,
  }) => _wire.synchronized(() async {
    _check(generation, attempt);
    final stop = _session.active = _active = Completer<void>();
    // 捕获本次请求的取消句柄，不撤回同一工作区的后续请求。
    unawaited(attempt?.cancelled.then((_) {
      if (!stop.isCompleted) stop.complete();
    }));
    var started = false;
    try {
      // 等待窗口时也响应关闭与解绑，取消后立即回收限频计时器。
      final delay = _next - _elapsed.elapsed;
      if (delay > Duration.zero) await stop.future.timeout(delay, onTimeout: () {});
      _check(generation, attempt);
      final wait = _session.cooldown?.difference(_now());
      if (wait != null && wait > Duration.zero) {
        throw AnimeGatewayException(AnimeGatewayError.rateLimited, statusCode: 429, retryAfter: wait);
      }
      // 先等凭据库，最后核对网络策略，避免读凭据期间撤回授权后仍出站。
      if (owner != null && (await _account(owner)).accessToken != token) throw _cancelled;
      await checkAnimeAccess(_onBeforeRequest, stop.future, const Duration(seconds: 12));
      _check(generation, attempt);
      // 写请求必须看到具体状态。202 等待执行，206 非完整结果，均不能确认本次提交。
      started = true;
      final bytes = BytesBuilder(copy: false);
      final result = await _http.sendStream(
        method,
        url,
        logUri: Uri(path: form != null ? '/anime/tracker/oauth' : '/anime/tracker/api'),
        followRedirects: false,
        cancel: stop.future,
        onChunk: bytes.add,
        onHeaders: (head) => head.statusCode == 200 || body != null && const {201, 204}.contains(head.statusCode)
            ? CampusHttpStreamDecision.accept
            : CampusHttpStreamDecision.reject,
        limit: form != null || url.path == '/v0/me' ? 64 << 10 : 2 << 20,
        timeout: const Duration(seconds: 12),
        headers: {
          'Accept': 'application/json',
          'User-Agent': 'SuperXD/2.0 (https://github.com/huverse/SuperXD)',
          if (token != null) 'Authorization': 'Bearer $token',
          if (form != null) 'Content-Type': 'application/x-www-form-urlencoded',
          if (body != null) 'Content-Type': 'application/json',
        },
        body: form != null
            ? Uri(queryParameters: form).query
            : body != null
            ? jsonEncode(body)
            : null,
      );
      _check(generation, attempt);
      if (owner != null && (await _account(owner)).accessToken != token) throw _cancelled;
      final status = result.head.statusCode;
      if (status == 429) {
        final retry = animeRetryAfter(animeHeader(result.head.headers, 'retry-after'));
        final delay = Duration(seconds: (retry?.inSeconds ?? 60).clamp(1, 31536000));
        _session.cooldown = _now().add(delay);
        throw AnimeGatewayException(AnimeGatewayError.rateLimited, statusCode: status, retryAfter: delay);
      }
      if (result.decision == CampusHttpStreamDecision.reject) {
        throw AnimeGatewayException(AnimeGatewayError.http, statusCode: status);
      }
      return utf8.decode(bytes.takeBytes());
    } on AnimeGatewayException {
      rethrow;
    } catch (error, stack) {
      _check(generation, attempt);
      final code = switch (error) {
        http.RequestAbortedException() => AnimeGatewayError.cancelled,
        CampusHttpPrivateAddress() => AnimeGatewayError.denied,
        CampusHttpTooLarge() => AnimeGatewayError.tooLarge,
        TimeoutException() => AnimeGatewayError.timeout,
        FormatException() => AnimeGatewayError.invalidResponse,
        _ => AnimeGatewayError.network,
      };
      Error.throwWithStackTrace(AnimeGatewayException(code), stack);
    } finally {
      _session.active = _active = null;
      // 网络策略也可异步等待。以上一响应收尾计时，避免放行后相邻请求撞车。
      if (started) _next = _elapsed.elapsed + const Duration(milliseconds: 225);
    }
  });

  static Future<String> _stateHash(String state) async {
    final hash = await Sha256().hash(utf8.encode(state));
    return hash.bytes.map((n) => n.toRadixString(16).padLeft(2, '0')).join();
  }

  Future<Uri> beginOAuth({required String clientId}) => _authChanges.synchronized(() async {
    if (clientId.isEmpty || clientId.length > 512 || RegExp(r'[^\x21-\x7e]').hasMatch(clientId)) throw _invalid;
    final generation = _generation;
    _check(generation);
    await _checkAccess(generation);
    final state = base64UrlNoPad(secureRandomBytes(32));
    final verifier = base64UrlNoPad(secureRandomBytes(32));
    final hash = await _stateHash(state);
    final challenge = await Sha256().hash(ascii.encode(verifier));
    _check(generation);
    await _vault.savePending((
      clientId: clientId,
      stateHash: hash,
      verifier: verifier,
      expiresAt: _now().toUtc().add(_validity),
    ));
    _check(generation);
    return Uri.https('bgm.tv', '/oauth/authorize', {
      'response_type': 'code',
      'client_id': clientId,
      'redirect_uri': redirectUri.toString(),
      'state': state,
      'code_challenge_method': 'S256',
      'code_challenge': base64UrlNoPad(challenge.bytes),
    });
  });

  Future<AnimeBangumiAccount> completeOAuth(Uri callback) => _authChanges.synchronized(() async {
    final generation = _generation;
    _check(generation);
    // 用户手动提交仍先取走，校验失败也不可重放。
    final pending = await _vault.takePending();
    final uri = parseAnimeBangumiCallback(callback.toString());
    if (pending == null || uri == null || await _stateHash(uri.queryParameters['state']!) != pending.stateHash) {
      throw _invalid;
    }
    return _redeem(generation, pending, uri.queryParameters['code']!);
  });

  Future<bool> completeSystemOAuth(Uri callback, AnimeOAuthAttempt attempt) => _authChanges.synchronized(() async {
    final generation = _generation;
    _check(generation, attempt);
    final uri = parseAnimeBangumiCallback(callback.toString());
    if (uri == null) return false;
    final hash = await _stateHash(uri.queryParameters['state']!);
    _check(generation, attempt);
    // 系统交付的无关、迟到或重复回调不能消耗新发起的授权。
    final pending = await _vault.takePending(matchingStateHash: hash);
    if (pending == null) return false;
    await _redeem(generation, pending, uri.queryParameters['code']!, attempt: attempt);
    return true;
  });

  Future<AnimeBangumiAccount> _redeem(
    int generation,
    AnimeTrackerPendingAuth pending,
    String code, {
    AnimeOAuthAttempt? attempt,
  }) async {
    final remaining = pending.expiresAt.difference(_now());
    if (remaining <= Duration.zero || remaining > _validity) throw _invalid;
    final record = await _exchange(generation, pending.clientId, {
      'grant_type': 'authorization_code',
      'code': code,
      'code_verifier': pending.verifier,
    }, attempt: attempt);
    return _connect(generation, record, attempt: attempt);
  }

  Future<AnimeBangumiAccount> connectPat(String token, {bool linkedFromShared = false, String? expectedUsername}) =>
      _authChanges.synchronized(() async {
        final generation = _generation;
        final record = await _verify(generation, _secret(token.trim()), linkedFromShared: linkedFromShared);
        // 由用户在动漫端独立输入令牌与已确认的同账号名称，不读取漫画凭据。
        if (expectedUsername != null && record.username != expectedUsername.trim()) throw _auth;
        return _connect(generation, record);
      });

  Future<AnimeBangumiAccount> _connect(
    int generation,
    AnimeTrackerTokenRecord record, {
    AnimeOAuthAttempt? attempt,
  }) async {
    _check(generation, attempt);
    if (record.authMode == AnimeTrackerAuthMode.pat) await _vault.discardPending();
    await _vault.save(record, beforeCommit: () => _check(generation, attempt));
    _invalidate();
    return (
      username: record.username,
      nickname: record.nickname,
      authMode: record.authMode,
      expiresAt: record.expiresAt,
      linkedFromShared: record.linkedFromShared,
    );
  }

  static String _secret(Object? value) {
    if (value is! String || value.isEmpty || value.length > 16384 || RegExp(r'[^\x21-\x7e]').hasMatch(value)) {
      throw _auth;
    }
    return value;
  }

  Future<AnimeTrackerTokenRecord> _exchange(
    int generation,
    String clientId,
    Map<String, String> fields, {
    AnimeTrackerTokenRecord? previous,
    void Function()? onExchanged,
    AnimeOAuthAttempt? attempt,
  }) async {
    final data = _object(
      await _send(
        generation,
        'POST',
        Uri.https('bgm.tv', '/oauth/access_token'),
        attempt: attempt,
        form: {...fields, 'client_id': clientId, 'redirect_uri': redirectUri.toString()},
      ),
    );
    onExchanged?.call();
    if (data['token_type'] != null && data['token_type'].toString().toLowerCase() != 'bearer') throw _badData;
    final seconds = int.tryParse('${data['expires_in']}');
    if (data['expires_in'] != null && (seconds == null || seconds < 1 || seconds > 315360000)) throw _badData;
    return _verify(
      generation,
      _secret(data['access_token']),
      attempt: attempt,
      clientId: clientId,
      refresh: data['refresh_token'] == null ? previous?.refreshToken : _secret(data['refresh_token']),
      expires: seconds == null ? null : _now().toUtc().add(Duration(seconds: seconds)),
      linkedFromShared: previous?.linkedFromShared ?? false,
    );
  }

  Future<AnimeTrackerTokenRecord> _verify(
    int generation,
    String token, {
    String? clientId,
    String? refresh,
    DateTime? expires,
    required bool linkedFromShared,
    AnimeOAuthAttempt? attempt,
  }) async {
    final data = _object(await _send(generation, 'GET', Uri.https(_api, '/v0/me'), token: token, attempt: attempt));
    final username = data['username'];
    final nickname = data['nickname'] ?? username;
    bool echoes(String text) => text.contains(token) || refresh != null && text.contains(refresh);
    if (username is! String ||
        username == '-' ||
        !RegExp(r'^[a-zA-Z0-9_-]{1,128}$').hasMatch(username) ||
        nickname is! String ||
        echoes(username) ||
        echoes(nickname)) {
      throw _badData;
    }
    return AnimeTrackerTokenRecord(
      accessToken: token,
      username: username,
      nickname: nickname,
      refreshToken: refresh,
      clientId: clientId,
      expiresAt: expires,
      linkedFromShared: linkedFromShared,
      authMode: clientId == null ? AnimeTrackerAuthMode.pat : AnimeTrackerAuthMode.oauthPkce,
    );
  }

  Future<AnimeTrackerTokenRecord> _account(_Owner owner) async {
    _check(owner.generation);
    final record = await _vault.read();
    _check(owner.generation);
    if (record == null || record.needsReauth || record.username == '-') throw _auth;
    if (owner.username != record.username) throw _cancelled;
    return record;
  }

  Future<_Owner> _owner() async {
    final generation = _generation;
    final username = (await _vault.read())?.username;
    _check(generation);
    if (username == null || username == '-') throw _auth;
    return (generation: generation, username: username);
  }

  Future<AnimeTrackerTokenRecord> _refresh(_Owner owner, AnimeTrackerTokenRecord old) =>
      _refreshing[owner] ??= _authChanges
          .synchronized(() async {
            final current = await _account(owner);
            // 同一批请求可能先后收到旧令牌的 401。
            if (current.accessToken != old.accessToken || current.refreshToken != old.refreshToken) return current;
            if (current.refreshToken == null || current.clientId == null) throw _auth;
            var exchanged = false;
            try {
              final fresh = await _exchange(
                owner.generation,
                current.clientId!,
                {'grant_type': 'refresh_token', 'refresh_token': current.refreshToken!},
                previous: current,
                onExchanged: () => exchanged = true,
              );
              if (fresh.username != owner.username) throw _auth;
              _check(owner.generation);
              final renewed = fresh.withAutoPush(current.autoPush);
              if (!await _vault.replaceIfCurrent(current, renewed)) throw _cancelled;
              return renewed;
            } catch (error, stack) {
              // 只有换票本身明确被拒时才可稍后重试。换票后的 /me 失败不再使用旧刷新令牌。
              if (!exchanged &&
                  error is AnimeGatewayException &&
                  (error.code == AnimeGatewayError.rateLimited || error.code == AnimeGatewayError.denied)) {
                rethrow;
              }
              campusLog('[AnimeBangumiSync] action=refresh errorType=${error.runtimeType}\n$stack');
              await _vault.replaceIfCurrent(
                current,
                AnimeTrackerTokenRecord(
                  accessToken: current.accessToken,
                  username: current.username,
                  nickname: current.nickname,
                  authMode: current.authMode,
                  refreshToken: current.refreshToken,
                  expiresAt: current.expiresAt,
                  clientId: current.clientId,
                  linkedFromShared: current.linkedFromShared,
                  needsReauth: true,
                ),
              );
              rethrow;
            }
          })
          .whenComplete(() {
            _refreshing.remove(owner);
          });

  Future<String> _apiCall(_Owner owner, String method, String path, {Map<String, String>? query, _Data? body}) async {
    Future<String> send(AnimeTrackerTokenRecord account) => _send(
      owner.generation,
      method,
      Uri.https(_api, path, query),
      owner: owner,
      token: account.accessToken,
      body: body,
    );
    final account = await _account(owner);
    if (account.expiresAt?.isAfter(_now()) == false) return send(await _refresh(owner, account));
    try {
      return await send(account);
    } on AnimeGatewayException catch (error) {
      if (error.statusCode != 401 || account.refreshToken == null) rethrow;
      return send(await _refresh(owner, account));
    }
  }

  Future<Map<int, T>> _pages<T>(
    _Owner owner,
    String suffix,
    int limit,
    MapEntry<int, T> Function(_Data, AnimeTrackerTokenRecord?) parseRow,
  ) async {
    final result = <int, T>{};
    int? total;
    // 防止上游重复返回第一页、截断数据或无界翻页。失败不返回半份收藏。
    for (var page = 0; page < 1000; page++) {
      final offset = result.length;
      final raw = await _apiCall(
        owner,
        'GET',
        '/v0/users/${suffix.isEmpty ? owner.username : '-'}/collections$suffix',
        query: {if (suffix.isEmpty) 'subject_type': '2', 'limit': '$limit', 'offset': '$offset'},
      );
      final data = _object(raw);
      final account = suffix.isEmpty ? await _account(owner) : null;
      final count = data['total'];
      final rows = data['data'];
      if (count != null && (count is! int || count < 0 || count > limit * 1000) ||
          total != null && count != total ||
          data['offset'] != null && data['offset'] != offset ||
          rows is! List<Object?> ||
          rows.length > limit) {
        throw _badData;
      }
      total = count as int?;
      for (final row in rows) {
        if (row is! _Data) throw _badData;
        final entry = parseRow(row, account);
        if (entry.value case final AnimeSyncCollection item) _rejectEcho(item, account!);
        if (result.containsKey(entry.key)) throw _badData;
        result[entry.key] = entry.value;
      }
      if (total == null ? rows.length < limit : result.length == total) return result;
      if (rows.isEmpty || total != null && result.length > total) throw _badData;
    }
    throw _badData;
  }

  Future<List<AnimeSyncCollection>> pullCollections() async => _pullCollections(await _owner());

  Future<List<AnimeSyncCollection>> _pullCollections(_Owner owner, {Map<int, String>? titles}) async {
    final rows = await _pages(owner, '', 50, (row, account) {
      final value = _collection(row);
      // 标题随收藏分页返回，预览无需为每个远端条目另取详情。
      final subject = row['subject'];
      if (titles != null && account != null && subject is _Data) {
        for (final field in ['name_cn', 'name']) {
          final name = subject[field];
          if (name is String && safeMangaRemoteText(name) &&
              !name.contains(account.accessToken) &&
              (account.refreshToken == null || !name.contains(account.refreshToken!))) {
            titles[value.subjectId] = name;
            break;
          }
        }
      }
      return MapEntry(value.subjectId, value);
    });
    return List.unmodifiable(rows.values);
  }

  /// 预览与回写绑定同一授权代次。离线 merge 的报告仅用于比较，不能授权推送。
  Future<AnimeCollectionMergeReport> planCollections(
    List<AnimeSyncCollection> local, {
    required AnimeCollectionStrategy strategy,
    AnimeCollectionLayer layer = AnimeCollectionLayer.status,
  }) async {
    final snapshot = local.toList();
    final owner = await _owner();
    final titles = <int, String>{};
    final report = AnimeCollectionMergeReport.merge(
      local: snapshot,
      remote: await _pullCollections(owner, titles: titles),
      strategy: strategy,
      layer: layer,
    );
    _check(owner.generation);
    return AnimeCollectionMergeReport._(layer, report.changes, _session, owner, Map.unmodifiable(titles));
  }

  Future<AnimeSyncCollection?> currentCollection(int id) async => _current(await _owner(), _id(id));

  Future<AnimeSyncCollection?> _current(_Owner owner, int id) async {
    try {
      final row = _collection(_object(await _apiCall(owner, 'GET', '/v0/users/${owner.username}/collections/$id')));
      if (row.subjectId != id) throw _badData;
      _rejectEcho(row, await _account(owner));
      return row;
    } on AnimeGatewayException catch (error) {
      if (error.statusCode == 404) return null;
      rethrow;
    }
  }

  Future<Map<int, AnimeBangumiEpisodeStatus>> _episodes(_Owner owner, int subjectId) =>
      _pages(owner, '/${_id(subjectId)}/episodes', 100, (row, _) {
        final episode = row['episode'];
        if (episode != null && episode is! _Data) throw _badData;
        final nested = episode as _Data?;
        final id = _id(nested?['id'] ?? row['episode_id']);
        if (row['episode_id'] != null && row['episode_id'] != id ||
            row['subject_id'] != null && row['subject_id'] != subjectId ||
            nested?['subject_id'] != null && nested!['subject_id'] != subjectId) {
          throw _badData;
        }
        return MapEntry(id, AnimeBangumiEpisodeStatus._parse(row['type']));
      });

  Future<List<AnimeBangumiEpisode>> pullEpisodes(int subjectId) async {
    final episodes = await _episodes(await _owner(), subjectId);
    return [
      for (final entry in episodes.entries) (subjectId: subjectId, bangumiEpisodeId: entry.key, status: entry.value),
    ];
  }

  Future<AnimeBangumiWriteResult> pushCollection(
    AnimeSyncCollection draft, {
    AnimeCollectionLayer layer = AnimeCollectionLayer.status,
    AnimeSyncCollection? confirmedReview,
  }) => _write((owner) => _pushCollection(owner, draft, layer, confirmedReview: confirmedReview));

  /// 只提交用户选中的待推送项。预览后若远端新增、删除或编辑，须重新合并。
  Future<AnimeBangumiWriteResult> pushPlanned(
    AnimeCollectionMergeReport report,
    int subjectId, {
    AnimeSyncCollection? confirmedReview,
  }) => _write((owner) {
    final change = report._pending[subjectId];
    if (report._session != _session || report._owner != owner || change == null) {
      throw const AnimeBangumiWriteConflict();
    }
    return _pushCollection(owner, change.merged, report.layer, plan: change, confirmedReview: confirmedReview);
  });

  Future<AnimeBangumiWriteResult> _pushCollection(
    _Owner owner,
    AnimeSyncCollection draft,
    AnimeCollectionLayer layer, {
    AnimeCollectionChange? plan,
    AnimeSyncCollection? confirmedReview,
  }) async {
    final before = await _current(owner, draft.subjectId);
    if (plan != null) {
      final expected = plan.remote;
      if (expected == null
          ? before != null
          : before == null || !expected.sameContent(before) || expected.updatedAt != before.updatedAt) {
        throw const AnimeBangumiWriteConflict();
      }
    }
    if (before == null && layer == AnimeCollectionLayer.review) throw const AnimeBangumiWriteConflict();
    final desired = before != null
        ? _select(before, draft, layer)
        : layer == AnimeCollectionLayer.status
        ? _statusOnly(draft)
        : draft;
    if (before != null && desired.sameContent(before)) return AnimeBangumiWriteResult.skipped;
    // 只允许覆盖用户看到的那一版评价。写前核对也保护直接调用和预览后的并发修改。
    if (before != null && desired.overwritesReviewOf(before) &&
        (confirmedReview == null || !confirmedReview.sameContent(before) || confirmedReview.updatedAt != before.updatedAt)) {
      throw const AnimeBangumiWriteConflict();
    }
    // 可见性缺失时按私密发送，先归一化待办，确保回读核对的是实际提交值。
    final target = desired.isPrivate != null
        ? desired
        : AnimeSyncCollection(
            subjectId: desired.subjectId,
            status: desired.status,
            updatedAt: desired.updatedAt,
            rate: desired.rate,
            comment: desired.comment,
            tags: desired.tags,
            isPrivate: true,
          );
    return _commit(owner, _CollectionIntent(before, target));
  }

  /// 自动推进仅接受播完，重看不触碰远端。更改为其它状态需主动选 manual。
  Future<AnimeBangumiWriteResult> pushEpisode(
    int subjectId,
    int bangumiEpisodeId, {
    AnimeBangumiEpisodeStatus status = AnimeBangumiEpisodeStatus.watched,
    AnimeEpisodeAction action = AnimeEpisodeAction.completed,
  }) => _pushEpisodes(subjectId, [bangumiEpisodeId], status, action, single: true);

  Future<AnimeBangumiWriteResult> pushEpisodes(
    int subjectId,
    List<int> bangumiEpisodeIds, {
    AnimeBangumiEpisodeStatus status = AnimeBangumiEpisodeStatus.watched,
    AnimeEpisodeAction action = AnimeEpisodeAction.completed,
  }) => _pushEpisodes(subjectId, bangumiEpisodeIds, status, action, single: false);

  Future<AnimeBangumiWriteResult> _pushEpisodes(
    int subjectId,
    List<int> ids,
    AnimeBangumiEpisodeStatus status,
    AnimeEpisodeAction action, {
    required bool single,
  }) async {
    if (action == AnimeEpisodeAction.rewatch) return AnimeBangumiWriteResult.skipped;
    if (action != AnimeEpisodeAction.manual && status != AnimeBangumiEpisodeStatus.watched ||
        ids.isEmpty ||
        ids.length > 100) {
      throw _invalid;
    }
    final requested = ids.map(_id).toSet();
    return _write((owner) async {
      final remote = await _episodes(owner, subjectId);
      final before = <int, AnimeBangumiEpisodeStatus>{};
      for (final id in requested) {
        final current = remote[id];
        if (current == null) throw _invalid;
        if (current != status &&
            (action == AnimeEpisodeAction.manual || current != AnimeBangumiEpisodeStatus.dropped)) {
          before[id] = current;
        }
      }
      if (before.isEmpty) return AnimeBangumiWriteResult.skipped;
      // 拉取分集期间可能已经撤回自动联网或授权。明确禁止发送时不建立写入待办。
      if (action == AnimeEpisodeAction.completed && single) {
        await _checkAccess(owner.generation);
      }
      return _commit(owner, _EpisodeIntent(subjectId, before, status, single));
    });
  }

  Future<AnimeBangumiWriteResult> _write(Future<AnimeBangumiWriteResult> Function(_Owner) run) async {
    final owner = await _owner();
    return _writes.synchronized(() async {
      _check(owner.generation);
      if (await _vault.readIntent(owner.username) != null) throw const AnimeBangumiWriteConflict();
      return run(owner);
    });
  }

  /// 先将目标和写前状态一起提交。传输超时、回执异常或进程退出时均保留原意向。
  Future<AnimeBangumiWriteResult> _commit(_Owner owner, _Intent intent, {String? previous}) async {
    _check(owner.generation);
    if (intent is _CollectionIntent) _rejectEcho(intent.desired, await _account(owner));
    final raw = jsonEncode({'id': base64UrlNoPad(secureRandomBytes(16)), ...intent.encode()});
    if (!await _vault.compareAndSetIntent(owner.username, previous, raw)) throw const AnimeBangumiWriteConflict();
    final (method, path, body) = intent.request(owner.username);
    if (campusDiagnostics) campusLog('[AnimeBangumiSync] action=push method=$method');
    try {
      final response = await _apiCall(owner, method, path, body: body);
      if (response.isNotEmpty) {
        final ack = _object(response);
        if (ack['success'] == false ||
            ack['type'] != null && ack['type'] != body['type'] ||
            ack['subject_id'] != null && ack['subject_id'] != intent.subjectId ||
            intent is _EpisodeIntent &&
                intent.single &&
                ack['episode_id'] != null &&
                ack['episode_id'] != intent.before.keys.single) {
          throw _badData;
        }
      }
      await _clear(owner, raw);
      if (campusDiagnostics) campusLog('[AnimeBangumiSync] action=confirmed method=$method');
      return AnimeBangumiWriteResult.applied;
    } catch (error, stack) {
      campusLog('[AnimeBangumiSync] action=unconfirmed method=$method errorType=${error.runtimeType}\n$stack');
      rethrow;
    }
  }

  Future<void> _clear(_Owner owner, String raw) async {
    _check(owner.generation);
    if (!await _vault.compareAndSetIntent(owner.username, raw, null)) throw const AnimeBangumiWriteConflict();
  }

  Future<AnimeBangumiPending?> pendingWrite() async {
    final owner = await _owner();
    return _writes.synchronized(() async {
      final raw = await _vault.readIntent(owner.username);
      _check(owner.generation);
      return raw == null ? null : AnimeBangumiPending._(owner, raw, _Intent.decode(raw));
    });
  }

  /// 用户已明确选择保留远端并放弃这次待办。过期弹窗不能清掉后续请求。
  Future<void> discardPending(AnimeBangumiPending confirmed) =>
      _writes.synchronized(() => _clear(confirmed._owner, confirmed._raw));

  /// 只有确认仍为写前状态才允许用户重试。部分成功只补剩余的真实分集。
  Future<AnimeBangumiWriteResult> retryPending({
    AnimeBangumiPending? confirmed,
    bool confirmReviewOverwrite = false,
  }) async {
    final owner = await _owner();
    return _writes.synchronized(() async {
      final raw = await _vault.readIntent(owner.username);
      if (confirmed != null && (owner != confirmed._owner || raw != confirmed._raw)) {
        throw const AnimeBangumiWriteConflict();
      }
      if (raw == null) return AnimeBangumiWriteResult.nothingPending;
      final intent = _Intent.decode(raw);
      switch (intent) {
        case _CollectionIntent(:final before, :final desired):
          final remote = await _current(owner, desired.subjectId);
          if (remote == null || !desired.sameContent(remote)) {
            if (remote == null ? before != null : before == null || !remote.sameContent(before)) {
              throw const AnimeBangumiWriteConflict();
            }
            // 旧版待办可能来自默认全量同步，不能假定用户已经单独同意覆盖评价。
            if (remote != null && desired.overwritesReviewOf(remote) &&
                (confirmed == null || !confirmReviewOverwrite || remote.updatedAt != before!.updatedAt)) {
              throw const AnimeBangumiWriteConflict();
            }
            return _commit(owner, intent, previous: raw);
          }
        case _EpisodeIntent(:final subjectId, :final before, :final status, :final single):
          final remote = await _episodes(owner, subjectId);
          final remaining = <int, AnimeBangumiEpisodeStatus>{};
          for (final entry in before.entries) {
            final current = remote[entry.key];
            if (current == status) continue;
            if (current != entry.value) throw const AnimeBangumiWriteConflict();
            remaining[entry.key] = entry.value;
          }
          if (remaining.isNotEmpty) {
            return _commit(owner, _EpisodeIntent(subjectId, remaining, status, single), previous: raw);
          }
      }
      await _clear(owner, raw);
      return AnimeBangumiWriteResult.alreadyApplied;
    });
  }
}

sealed class _Intent {
  int get subjectId;
  _Data encode();
  (String, String, _Data) request(String username);

  static _Intent decode(String raw) => _parse(() {
    final row = _object(raw);
    final _Intent result;
    if (row['collection'] != null) {
      final before = row['before'];
      final prior = before == null ? null : AnimeSyncCollection.fromJson(before as _Data);
      final desired = AnimeSyncCollection.fromJson(row['collection'] as _Data);
      if (desired.isPrivate == null ||
          prior != null && prior.subjectId != desired.subjectId ||
          prior?.isPrivate == true && desired.isPrivate != true) {
        throw _badData;
      }
      result = _CollectionIntent(prior, desired);
    } else {
      final episodes = row['before'] as _Data;
      final single = row['single'] as bool;
      if (episodes.isEmpty || episodes.length > 100 || single && episodes.length != 1) throw _badData;
      result = _EpisodeIntent(
        _id(row['subjectId']),
        {
          for (final entry in episodes.entries)
            _id(int.parse(entry.key)): AnimeBangumiEpisodeStatus._parse(entry.value),
        },
        AnimeBangumiEpisodeStatus._parse(row['status']),
        single,
      );
    }
    final id = row['id'] as String;
    if (tryDecodeBase64UrlNoPad(id, length: 16) == null || jsonEncode({'id': id, ...result.encode()}) != raw) {
      throw _badData;
    }
    return result;
  });
}

final class _CollectionIntent implements _Intent {
  _CollectionIntent(this.before, this.desired);
  final AnimeSyncCollection? before;
  final AnimeSyncCollection desired;

  @override
  int get subjectId => desired.subjectId;

  @override
  _Data encode() => {'version': 1, 'before': before?.toJson(), 'collection': desired.toJson()};

  @override
  (String, String, _Data) request(String username) => (
    'POST',
    '/v0/users/-/collections/${desired.subjectId}',
    {
      'type': desired.status.bangumiId,
      'rate': desired.rate,
      'comment': desired.comment,
      'tags': desired.tags,
      'private': desired.isPrivate!,
    },
  );
}

final class _EpisodeIntent implements _Intent {
  _EpisodeIntent(this.subjectId, this.before, this.status, this.single);
  @override
  final int subjectId;
  final Map<int, AnimeBangumiEpisodeStatus> before;
  final AnimeBangumiEpisodeStatus status;
  final bool single;

  @override
  _Data encode() => {
    'version': 1,
    'subjectId': subjectId,
    'before': {for (final entry in before.entries) '${entry.key}': entry.value.bangumiId},
    'status': status.bangumiId,
    'single': single,
  };

  @override
  (String, String, _Data) request(String username) => single
      ? ('PUT', '/v0/users/-/collections/-/episodes/${before.keys.single}', {'type': status.bangumiId})
      : (
          'PATCH',
          '/v0/users/-/collections/$subjectId/episodes',
          {'episode_id': before.keys.toList(), 'type': status.bangumiId},
        );
}
