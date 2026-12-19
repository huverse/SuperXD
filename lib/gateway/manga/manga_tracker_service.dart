part of 'package:superxd/gateway/manga/manga_gateway_workspace.dart';

const _authRequired = MangaRemoteException('请重新授权追踪服务', code: MangaErrorCode.unauthorized);
const _badCallback = MangaRemoteException('授权回调无效或已过期', code: MangaErrorCode.unauthorized);
const _badTrackerData = MangaRemoteException('追踪数据无效', code: MangaErrorCode.corrupt);
const _trackerFailure = MangaRemoteException('追踪服务暂不可用');
const _bangumi = MangaTrackerProvider.bangumi;
const _bakaStates = ['', 'reading', 'completed', 'paused', 'dropped', 'plan_to_read', 'rereading', 'considering'];

typedef _Tokens = ({String access, String? refresh, DateTime? expires});
typedef _PendingAuth = ({MangaTrackerOAuthChallenge challenge, String verifier, String clientId, Timer expiry});

/// 单个授权代次中的一次操作。关闭工作区或解绑账号时可取消并等待最后一次存储写回。
final class _TrackerCall {
  _TrackerCall(this.provider, this.automatic);
  final MangaTrackerProvider provider;
  final bool Function()? automatic;
  final stop = Completer<void>();
  final done = Completer<void>();
  void cancel() {
    if (!stop.isCompleted) stop.complete();
  }
}

mixin _TrackerService on _ExtensionService {
  MangaTrackerVault get _trackerVault;
  CampusHttp get _trackerHttp;
  DateTime Function() get _clock;
  Future<bool> Function(Uri)? get _launchExternal;

  final _auth = <MangaTrackerProvider, _PendingAuth>{};
  final _cooldown = <MangaTrackerProvider, DateTime>{};
  final _calls = <_TrackerCall>{};
  final _refreshing = <MangaTrackerProvider, Future<MangaTrackerTokenRecord>>{};
  final _trackerWrites = <MangaTrackerProvider, Lock>{};
  final _authLock = Lock();
  final _authChanging = <MangaTrackerProvider, Completer<void>>{};

  bool get _canTrack =>
      _http.network.allows(NetworkService.mangaTracker) && _http.network.allows(NetworkService.mangaAuto);

  Future<T> _call<T>(
    MangaTrackerProvider provider,
    Future<T> Function(_TrackerCall call) action, {
    bool Function()? automatic,
    bool write = false,
  }) async {
    if (_closed || _authChanging.containsKey(provider)) throw _cancelled;
    if (!provider.supportsAuth) throw _restricted;
    final call = _TrackerCall(provider, automatic);
    _calls.add(call);
    Future<T> run() {
      _checkTracker(call);
      return action(call);
    }

    try {
      if (!write) return await run();
      return await (_trackerWrites[provider] ??= Lock()).synchronized(run);
    } finally {
      _calls.remove(call);
      call.done.complete();
    }
  }

  void _checkTracker(_TrackerCall call) {
    if (_closed || call.stop.isCompleted || call.automatic?.call() == false) throw _cancelled;
    if (call.automatic != null && !_canTrack) throw _restricted;
  }

  Future<void> _stopTrackers() async {
    for (final pending in _auth.values) {
      pending.expiry.cancel();
    }
    _auth.clear();
    for (final call in _calls) {
      call.cancel();
    }
    _trackerHttp.close();
    await Future.wait(_calls.map((call) => call.done.future));
    await Future.wait(_authChanging.values.map((done) => done.future));
  }

  Future<List<MangaTrackerAccountSummary>> trackerAccounts() => _trackerVault.list();

  Future<MangaTrackerOAuthChallenge> beginTrackerOAuth(
    MangaTrackerProvider provider, {
    String? clientId,
    Uri? redirectUri,
  }) async {
    if (_closed || _authChanging.containsKey(provider)) throw _cancelled;
    if (!provider.supportsAuth) throw _restricted;
    final bgm = provider == _bangumi;
    final id =
        (clientId?.trim().isNotEmpty == true
                ? clientId!
                : bgm
                ? const String.fromEnvironment('SUPERXD_BANGUMI_CLIENT_ID')
                : const String.fromEnvironment('SUPERXD_MANGABAKA_CLIENT_ID'))
            .trim();
    if (id.isEmpty || id.length > 512 || RegExp(r'[\x00-\x20\x7f]').hasMatch(id)) {
      throw const MangaRemoteException('请填写应用的 Client ID', code: MangaErrorCode.unauthorized);
    }
    final redirect = Uri.parse('superxd-manga://oauth/${bgm ? 'bangumi' : 'mangabaka'}');
    if (redirectUri != null && redirectUri != redirect) throw _badCallback;
    final state = base64UrlNoPad(secureRandomBytes(32));
    final verifier = base64UrlNoPad(secureRandomBytes(32));
    const validity = Duration(minutes: 10);
    final challenge = MangaTrackerOAuthChallenge(
      provider: provider,
      authorizationUrl: Uri.https(
        bgm ? 'bgm.tv' : 'mangabaka.dev',
        bgm ? '/oauth/authorize' : '/auth/oauth2/authorize',
        {
          'response_type': 'code',
          'client_id': id,
          'redirect_uri': redirect.toString(),
          'state': state,
          'code_challenge': base64UrlNoPad(sha256.convert(ascii.encode(verifier)).bytes),
          'code_challenge_method': 'S256',
          if (!bgm) 'scope': 'openid profile library.read library.write offline_access',
        },
      ),
      redirectUri: redirect,
      state: state,
      expiresAt: _clock().toUtc().add(validity),
    );
    _auth.remove(provider)?.expiry.cancel();
    final expiry = Timer(validity, () => _auth.remove(provider));
    _auth[provider] = (challenge: challenge, verifier: verifier, clientId: id, expiry: expiry);
    try {
      final launch = _launchExternal;
      if (launch != null && !await launch(challenge.authorizationUrl).timeout(const Duration(seconds: 10))) {
        throw _trackerFailure;
      }
      return challenge;
    } catch (error, stack) {
      if (_auth[provider]?.challenge == challenge) _auth.remove(provider)?.expiry.cancel();
      campusLog('[MangaTracker] action=browser errorType=${error.runtimeType}\n$stack');
      throw const MangaRemoteException('无法打开授权页面');
    }
  }

  Future<MangaTrackerAccountSummary> completeTrackerOAuth(MangaTrackerProvider provider, Uri callbackUri) =>
      _call(provider, (call) async {
        // 校验前就消费，失败、并发提交或交换超时都不能重用。
        final pending = _auth.remove(provider);
        pending?.expiry.cancel();
        if (pending == null ||
            callbackUri.toString().length > 8192 ||
            callbackUri.hasFragment ||
            callbackUri.toString().split('?').first != pending.challenge.redirectUri.toString() ||
            !_clock().isBefore(pending.challenge.expiresAt)) {
          throw _badCallback;
        }
        late final Map<String, List<String>> fields;
        try {
          fields = callbackUri.queryParametersAll;
        } on FormatException {
          throw _badCallback;
        }
        final issuer = provider == _bangumi ? 'https://bgm.tv' : 'https://mangabaka.dev/auth';
        if (fields.values.any((values) => values.length != 1) ||
            fields.containsKey('error') ||
            fields.containsKey('iss') && fields['iss']!.single != issuer ||
            fields['state']?.single != pending.challenge.state ||
            fields['code']?.single.trim().isNotEmpty != true) {
          throw _badCallback;
        }
        final tokens = await _exchange(call, {
          'grant_type': 'authorization_code',
          'client_id': pending.clientId,
          'redirect_uri': pending.challenge.redirectUri.toString(),
          'code': fields['code']!.single,
          'code_verifier': pending.verifier,
        });
        final record = await _verifyToken(
          call,
          tokens,
          clientId: pending.clientId,
          redirectUri: pending.challenge.redirectUri,
        );
        return _connect(call, record);
      }, write: true);

  Future<MangaTrackerAccountSummary> connectTrackerToken(MangaTrackerProvider provider, String token) =>
      _call(provider, (call) async {
        _auth.remove(provider)?.expiry.cancel();
        final record = await _verifyToken(call, (access: _secret(token.trim()), refresh: null, expires: null));
        return _connect(call, record);
      }, write: true);

  Future<MangaTrackerAccountSummary> _connect(_TrackerCall call, MangaTrackerTokenRecord record) =>
      _authLock.synchronized(() async {
        _checkTracker(call);
        final provider = call.provider;
        final old = await _trackerVault.read(provider);
        if (old?.accountId != record.accountId) {
          await _gate(() => _db.clearProviderTrackerIntents(provider.syncId));
        }
        _checkTracker(call);
        for (final other in _calls) {
          if (other != call && other.provider == provider) other.cancel();
        }
        await _trackerVault.save(record);
        return record.summary;
      });

  Future<void> disconnectTracker(MangaTrackerProvider provider) async {
    if (_closed || _authChanging.containsKey(provider)) throw _cancelled;
    _authChanging[provider] = Completer<void>();
    _auth.remove(provider)?.expiry.cancel();
    try {
      final calls = _calls.where((c) => c.provider == provider).toList();
      for (final call in calls) {
        call.cancel();
      }
      await Future.wait(calls.map((c) => c.done.future));
      await _authLock.synchronized(() async {
        await _trackerVault.remove(provider);
        await _gate(() => _db.clearProviderTrackerIntents(provider.syncId));
      });
    } finally {
      _authChanging.remove(provider)!.complete();
    }
  }

  static String _secret(Object? value) {
    if (value is! String || value.isEmpty || value.length > 16384 || RegExp(r'[^\x21-\x7e]').hasMatch(value)) {
      throw _authRequired;
    }
    return value;
  }

  static Map<String, Object?> _json(http.Response response) {
    try {
      final body = decodeMangaRemoteJson(utf8.decode(response.bodyBytes));
      if (body is Map<String, Object?>) return body;
    } on FormatException {
      // 不透传外部 JSON 片段。
    }
    throw _badTrackerData;
  }

  static Map<String, Object?> _object(http.Response response) {
    final body = _json(response);
    final value = body.containsKey('data') ? body['data'] : body;
    if (value is! Map<String, Object?>) throw _badTrackerData;
    return value;
  }

  static void _success(http.Response response) {
    final status = response.statusCode;
    if (status == 401 || status == 403) throw _authRequired;
    if (status < 200 || status >= 300) throw _trackerFailure;
  }

  Future<http.Response> _request(
    _TrackerCall call,
    String method,
    Uri uri, {
    String? bearer,
    Map<String, Object?>? json,
    Map<String, String>? form,
    bool auth = false,
  }) async {
    _checkTracker(call);
    final until = _cooldown[call.provider];
    if (until != null && _clock().isBefore(until)) throw _limited(until);
    try {
      final response = await _trackerHttp.send(
        method,
        uri,
        followRedirects: false,
        headers: {
          'Accept': 'application/json',
          'User-Agent': 'SuperXD/2.0 (https://github.com/huverse/SuperXD)',
          if (bearer != null) 'Authorization': 'Bearer $bearer',
          if (form != null) 'Content-Type': 'application/x-www-form-urlencoded',
          if (json != null) 'Content-Type': 'application/json',
        },
        body: form != null
            ? Uri(queryParameters: form).query
            : json == null
            ? null
            : jsonEncode(json),
        logUri: Uri(path: auth ? '/manga/tracker/auth' : '/manga/tracker/api'),
        limit: auth ? 64 << 10 : 2 << 20,
        timeout: const Duration(seconds: 12),
        cancel: call.stop.future,
      );
      if (response.statusCode == 429) {
        final now = _clock().toUtc();
        final raw = response.headers['retry-after'] ?? response.headers['Retry-After'] ?? '';
        var seconds = int.tryParse(raw) ?? 60;
        if (raw.contains(',')) {
          try {
            seconds = HttpDate.parse(raw).difference(now).inSeconds + 1;
          } on HttpException {
            // 无效日期按默认冷却处理。
          }
        }
        final retry = now.add(Duration(seconds: seconds.clamp(1, 31536000)));
        final previous = _cooldown[call.provider];
        final next = previous != null && previous.isAfter(retry) ? previous : retry;
        _cooldown[call.provider] = next;
        throw _limited(next);
      }
      return response;
    } on MangaRemoteException {
      rethrow;
    } catch (error, stack) {
      campusLog('[MangaTracker] action=request errorType=${error.runtimeType}\n$stack');
      if (error is TimeoutException) throw const MangaRemoteException('追踪服务超时', code: MangaErrorCode.timeout);
      if (error is http.RequestAbortedException) throw _cancelled;
      throw _trackerFailure;
    }
  }

  static MangaRemoteException _limited(DateTime until) =>
      MangaRemoteException('追踪服务限流，请稍后再试', code: MangaErrorCode.rateLimited, retryAt: until);

  Future<_Tokens> _exchange(_TrackerCall call, Map<String, String> form) async {
    final bgm = call.provider == _bangumi;
    final response = await _request(
      call,
      'POST',
      Uri.https(bgm ? 'bgm.tv' : 'mangabaka.dev', bgm ? '/oauth/access_token' : '/auth/oauth2/token'),
      auth: true,
      form: form,
    );
    if (response.statusCode == 400) throw _authRequired;
    _success(response);
    final data = _json(response);
    if (data['token_type'] != null && data['token_type'].toString().toLowerCase() != 'bearer') throw _authRequired;
    final seconds = data['expires_in'];
    final ttl = seconds == null ? null : int.tryParse('$seconds');
    if (seconds != null && (ttl == null || ttl < 1 || ttl > 315360000)) throw _badTrackerData;
    return (
      access: _secret(data['access_token']),
      refresh: data['refresh_token'] == null ? null : _secret(data['refresh_token']),
      expires: ttl == null ? null : _clock().toUtc().add(Duration(seconds: ttl)),
    );
  }

  Future<MangaTrackerTokenRecord> _verifyToken(
    _TrackerCall call,
    _Tokens tokens, {
    String? clientId,
    Uri? redirectUri,
    DateTime? connectedAt,
  }) async {
    final bgm = call.provider == _bangumi;
    final response = await _request(
      call,
      'GET',
      Uri.https(bgm ? 'api.bgm.tv' : 'api.mangabaka.dev', bgm ? '/v0/me' : '/v1/me'),
      auth: true,
      bearer: tokens.access,
    );
    _success(response);
    final data = _object(response);
    final id = (bgm ? data['username'] : data['id']) ?? data['id'] ?? data['username'];
    bool echoesToken(String text) =>
        text.contains(tokens.access) || tokens.refresh != null && text.contains(tokens.refresh!);
    if (id is! String && id is! int || !RegExp(r'^[a-zA-Z0-9_-]{1,128}$').hasMatch('$id') || echoesToken('$id')) {
      throw _badTrackerData;
    }
    final label = data['nickname'] ?? data['display_name'] ?? data['username'] ?? data['name'] ?? '$id';
    if (label is! String || !safeMangaRemoteText(label) || echoesToken(label)) throw _badTrackerData;
    return MangaTrackerTokenRecord(
      provider: call.provider,
      accountId: '$id',
      displayName: label,
      authMode: clientId == null ? MangaTrackerAuthMode.personalToken : MangaTrackerAuthMode.oauth2,
      accessToken: tokens.access,
      refreshToken: tokens.refresh,
      expiresAt: tokens.expires,
      clientId: clientId,
      redirectUri: redirectUri,
      connectedAt: connectedAt ?? _clock().toUtc(),
    );
  }

  Future<MangaTrackerTokenRecord> _account(_TrackerCall call) async {
    _checkTracker(call);
    final account = await _trackerVault.read(call.provider);
    if (account == null || account.needsReauth || !RegExp(r'^[a-zA-Z0-9_-]{1,128}$').hasMatch(account.accountId)) {
      throw _authRequired;
    }
    return account;
  }

  Future<void> _reauth(_TrackerCall call, MangaTrackerTokenRecord old) => _authLock.synchronized(() async {
    _checkTracker(call);
    if ((await _trackerVault.read(call.provider))?.accessToken != old.accessToken) return;
    await _trackerVault.save(
      MangaTrackerTokenRecord(
        provider: old.provider,
        accountId: old.accountId,
        displayName: old.displayName,
        authMode: old.authMode,
        accessToken: old.accessToken,
        connectedAt: old.connectedAt,
        refreshToken: old.refreshToken,
        expiresAt: old.expiresAt,
        clientId: old.clientId,
        redirectUri: old.redirectUri,
        needsReauth: true,
      ),
    );
  });

  Future<MangaTrackerTokenRecord> _refreshToken(_TrackerCall call, MangaTrackerTokenRecord old) =>
      _refreshing[call.provider] ??= _rotate(call, old).whenComplete(() {
        _refreshing.remove(call.provider);
      });

  Future<MangaTrackerTokenRecord> _rotate(_TrackerCall call, MangaTrackerTokenRecord old) async {
    // 晚到的另一条 401 若仍携带旧令牌，直接使用已经验证并持久化的结果。
    final current = await _account(call);
    if (current.accessToken != old.accessToken || current.refreshToken != old.refreshToken) return current;
    try {
      if (current.refreshToken == null || current.clientId == null) throw _authRequired;
      final tokens = await _exchange(call, {
        'grant_type': 'refresh_token',
        'client_id': current.clientId!,
        'refresh_token': current.refreshToken!,
        'redirect_uri': current.redirectUri!.toString(),
      });
      final updated = await _verifyToken(
        call,
        (access: tokens.access, refresh: tokens.refresh ?? current.refreshToken, expires: tokens.expires),
        clientId: current.clientId,
        redirectUri: current.redirectUri,
        connectedAt: current.connectedAt,
      );
      if (current.accountId != updated.accountId) throw _authRequired;
      await _authLock.synchronized(() async {
        _checkTracker(call);
        await _trackerVault.save(updated);
      });
      return updated;
    } on MangaRemoteException catch (error) {
      // 刷新可能已令原令牌失效。响应丢失时不自动重复交换，明确限流按冷却期处理。
      if (error.code != MangaErrorCode.rateLimited && !call.stop.isCompleted) await _reauth(call, current);
      rethrow;
    }
  }

  Future<http.Response> _authenticated(
    _TrackerCall call,
    Future<http.Response> Function(MangaTrackerTokenRecord) request,
  ) async {
    var account = await _account(call);
    final expired = account.expiresAt?.isAfter(_clock()) == false;
    if (expired) account = await _refreshToken(call, account);
    var response = await request(account);
    // 仅明确未通过认证的请求可在恢复会话后重放一次。
    if (response.statusCode == 401 && !expired) {
      account = await _refreshToken(call, account);
      response = await request(account);
    }
    if (response.statusCode == 401) {
      await _reauth(call, account);
      throw _authRequired;
    }
    return response;
  }

  static String _trackingUrl(MangaTrackerProvider provider, int mediaId) =>
      provider == _bangumi ? 'https://bgm.tv/subject/$mediaId' : 'https://mangabaka.dev/$mediaId';

  static int _integer(Object? value) => int.tryParse('$value') ?? (throw _badTrackerData);

  Future<List<MangaTrackerSearchItem>> searchTracker(MangaTrackerProvider provider, String query) =>
      _call(provider, (call) async {
        final text = query.trim();
        if (text.isEmpty || text.length > 512) throw _badTrackerData;
        final bgm = provider == _bangumi;
        late MangaTrackerTokenRecord credentials;
        final response = await _authenticated(call, (account) {
          credentials = account;
          return bgm
              ? _request(
                  call,
                  'POST',
                  Uri.https('api.bgm.tv', '/v0/search/subjects'),
                  bearer: account.accessToken,
                  json: {
                    'keyword': text,
                    'filter': {
                      'type': [1],
                    },
                  },
                )
              : _request(
                  call,
                  'GET',
                  Uri.https('api.mangabaka.dev', '/v1/series/search', {'q': text}),
                  bearer: account.accessToken,
                );
        });
        _checkTracker(call);
        _success(response);
        final data = _json(response)['data'];
        if (data is! List<Object?>) throw _badTrackerData;
        String label(Object? value) {
          if (value == null || value == '') return '';
          if (value is! String ||
              !safeMangaRemoteText(value) ||
              value.contains(credentials.accessToken) ||
              (credentials.refreshToken != null && value.contains(credentials.refreshToken!))) {
            throw _badTrackerData;
          }
          return value.trim();
        }

        final out = <MangaTrackerSearchItem>[];
        for (final row in data.take(100)) {
          if (row is! Map<String, Object?>) throw _badTrackerData;
          final id = _integer(row['id']);
          final primary = label(row[bgm ? 'name_cn' : 'title']);
          final alt = label(bgm ? row['name'] : row['native_title'] ?? row['original_title'] ?? row['name']);
          final chapters = _integer((bgm ? row['eps'] : row['total_chapters'] ?? row['chapters']) ?? 0);
          if (id < 1 || chapters < 0 || primary.isEmpty && alt.isEmpty) throw _badTrackerData;
          final rating = row['rating'];
          final score = rating is Map<String, Object?> ? rating['score'] : rating;
          out.add(
            MangaTrackerSearchItem(
              provider: provider,
              mediaId: id,
              title: primary.isEmpty ? alt : primary,
              altTitle: primary.isEmpty || alt == primary ? '' : alt,
              totalChapters: chapters,
              trackingUrl: _trackingUrl(provider, id),
              statusText: label(row['status']),
              scoreText: score is num ? score.toString() : '',
            ),
          );
        }
        return out;
      });

  static DateTime? _date(Object? value) {
    if (value == null) return null;
    if (value is! String || !RegExp(r'^\d{4}-\d{2}-\d{2}$').hasMatch(value)) throw _badTrackerData;
    final result = campusMoment(value, 0);
    if (formatCampusDate(campusInstant(result)) != value) throw _badTrackerData;
    return result;
  }

  static void _validate(MangaTrackerEntryView entry) {
    if (entry.mediaId <= 0 ||
        !entry.provider.statuses.containsKey(entry.status) ||
        !entry.lastChapterRead.isFinite ||
        entry.lastChapterRead < 0 ||
        entry.lastChapterRead > 2147483647 ||
        !entry.score.isFinite ||
        entry.score < 0 ||
        entry.score > entry.provider.maxScore ||
        entry.score % entry.provider.scoreStep != 0) {
      throw _badTrackerData;
    }
  }

  Future<MangaTrackerEntryView?> _fetchTrack(_TrackerCall call, MangaTrackerEntryView entry) async {
    final bgm = call.provider == _bangumi;
    final id = entry.mediaId;
    if (id <= 0) throw _badTrackerData;
    final response = await _authenticated(
      call,
      (account) => _request(
        call,
        'GET',
        bgm
            ? Uri.https('api.bgm.tv', '/v0/users/${account.accountId}/collections/$id')
            : Uri.https('api.mangabaka.dev', '/v1/my/library/$id'),
        bearer: account.accessToken,
      ),
    );
    _checkTracker(call);
    if (response.statusCode == 404) return null;
    _success(response);
    final data = _object(response);
    final mediaId = data[bgm ? 'subject_id' : 'series_id'];
    if (mediaId != null && _integer(mediaId) != id) throw _badTrackerData;
    final state = data[bgm ? 'type' : 'state'];
    final status = state is String && _bakaStates.contains(state) ? _bakaStates.indexOf(state) : _integer(state);
    final progressField = bgm ? 'ep_status' : 'progress_chapter';
    if (!data.containsKey(progressField)) throw _badTrackerData;
    final rawProgress = data[progressField];
    final rawScore = data[bgm ? 'rate' : 'rating'];
    final progress = double.tryParse('${rawProgress ?? 0}');
    final score = double.tryParse('${rawScore ?? 0}');
    final private = data[bgm ? 'private' : 'is_private'] ?? false;
    if (private is! bool || progress == null || score == null || bgm && progress % 1 != 0) throw _badTrackerData;
    final result = entry.copyWith(
      libraryId: _integer(data['id'] ?? entry.libraryId),
      status: status,
      lastChapterRead: bgm && entry.lastChapterRead.floor() == progress ? entry.lastChapterRead : progress,
      score: score,
      private: private,
      replaceDates: !bgm,
      startedAt: bgm ? null : _date(data['start_date']),
      finishedAt: bgm ? null : _date(data['finish_date']),
      syncState: MangaTrackerSyncState.synced,
    );
    _validate(result);
    return result;
  }

  Future<MangaTrackerEntryView> bindTracker(int mangaId, MangaTrackerSearchItem item) =>
      _call(item.provider, (call) async {
        if (item.mediaId <= 0 || !safeMangaRemoteText(item.title)) throw _badTrackerData;
        final entry = MangaTrackerEntryView(
          mangaId: mangaId,
          provider: item.provider,
          mediaId: item.mediaId,
          title: item.title,
          trackingUrl: _trackingUrl(item.provider, item.mediaId),
          totalChapters: item.totalChapters,
          status: item.provider == _bangumi ? 3 : 1,
        );
        final bound = await _fetchTrack(call, entry) ?? entry;
        await _gate(() async {
          _checkTracker(call);
          await _db.upsertTrackerEntry(bound);
          await _db.clearTrackerIntent(mangaId, item.provider.syncId);
        }, write: true);
        return bound;
      }, write: true);

  Future<void> unlinkTracker(int mangaId, MangaTrackerProvider provider) =>
      (_trackerWrites[provider] ??= Lock()).synchronized(() {
        if (_closed) throw _cancelled;
        return _gate(() => _db.deleteTrackerEntry(mangaId, provider.syncId), write: true);
      });

  Future<MangaTrackerEntryView?> _entry(int mangaId, MangaTrackerProvider provider) async =>
      (await _db.trackerEntries(mangaId)).where((e) => e.provider == provider).firstOrNull;

  Future<MangaTrackerSyncOutcome> syncTrackerEntry(
    int mangaId,
    MangaTrackerProvider provider, {
    MangaTrackerUpdateDraft? draft,
    bool push = false,
  }) => _call(provider, (call) => _syncEntry(call, mangaId, draft: draft, push: push), write: true);

  Future<MangaTrackerSyncOutcome> _syncEntry(
    _TrackerCall call,
    int mangaId, {
    MangaTrackerUpdateDraft? draft,
    bool push = false,
    MangaTrackerIntent? intent,
  }) async {
    final provider = call.provider;
    final trackerId = provider.syncId;
    final bgm = provider == _bangumi;
    final automatic = intent != null;
    final (before, local) = await _gate(() async {
      final prior = await _db.trackerIntent(mangaId, trackerId);
      if (automatic && prior != intent) throw _changed;
      return (prior, await _entry(mangaId, provider) ?? (throw _changed));
    });
    final remote = await _fetchTrack(call, local);
    final target =
        intent?.targetChapter ??
        draft?.lastChapterRead ??
        (draft == null ? null : remote?.lastChapterRead) ??
        local.lastChapterRead;

    Future<MangaTrackerSyncOutcome> failed(double through, String message) async {
      final stored = await _gate(() async {
        _checkTracker(call);
        final current = await _db.trackerIntent(mangaId, trackerId);
        if ((await _entry(mangaId, provider))?.mediaId != local.mediaId) throw _changed;
        if (current != null && current.targetChapter <= through) {
          await _db.upsertTrackerIntent(mangaId, trackerId, current.targetChapter, state: MangaTrackerSyncState.failed);
        }
        return _entry(mangaId, provider);
      });
      return MangaTrackerSyncOutcome(outcome: MangaWriteOutcome.rejected, entry: stored, message: message);
    }

    // 绑定、阅读和回读都不创建远端收藏。没有对应记录时须由用户手动推送。
    if (remote == null && (!push || automatic)) {
      return failed(before?.targetChapter ?? -1, '远端尚无记录，请手动推送');
    }
    Future<MangaTrackerSyncOutcome> save(MangaTrackerEntryView entry) async {
      final stored = await _gate(() async {
        _checkTracker(call);
        if ((await _entry(mangaId, provider))?.mediaId != local.mediaId) throw _changed;
        await _db.upsertTrackerEntry(entry);
        await _db.clearTrackerIntent(mangaId, trackerId, throughChapter: entry.lastChapterRead);
        return _entry(mangaId, provider);
      }, write: true);
      return MangaTrackerSyncOutcome(outcome: MangaWriteOutcome.applied, entry: stored, message: '已同步');
    }

    if (!push) {
      if (bgm &&
          before?.state == MangaTrackerSyncState.unknown &&
          before!.targetChapter.floor() == remote!.lastChapterRead.floor()) {
        return save(remote.copyWith(lastChapterRead: max(remote.lastChapterRead, before.targetChapter)));
      }
      if (before?.state == MangaTrackerSyncState.unknown && before!.targetChapter > remote!.lastChapterRead) {
        return failed(before.targetChapter, '远端进度未更新，请核对后重新推送');
      }
      return save(remote!);
    }
    if (!target.isFinite || target < 0 || target > 2147483647) throw _badTrackerData;
    final progress = bgm ? target.floor() : target;
    if (automatic && remote!.lastChapterRead >= progress) {
      return save(remote.copyWith(lastChapterRead: max(target, remote.lastChapterRead)));
    }

    final entry = (remote ?? local).copyWith(
      lastChapterRead: target,
      score: draft?.score,
      private: draft?.private,
      status: draft?.status,
      startedAt: draft?.startedAt,
      finishedAt: draft?.finishedAt,
      syncState: MangaTrackerSyncState.synced,
    );
    _validate(entry);
    String? date(DateTime? value) => value == null ? null : formatCampusDate(campusInstant(value));
    if (local.syncState == MangaTrackerSyncState.unknown &&
        remote != null &&
        (bgm ? remote.lastChapterRead.floor() : remote.lastChapterRead) == progress &&
        remote.status == entry.status &&
        remote.score == entry.score &&
        remote.private == entry.private &&
        (bgm || date(remote.startedAt) == date(entry.startedAt) && date(remote.finishedAt) == date(entry.finishedAt))) {
      return save(entry);
    }
    final body = <String, Object?>{
      if (bgm || !automatic) (bgm ? 'type' : 'state'): bgm ? entry.status : _bakaStates[entry.status],
      (bgm ? 'ep_status' : 'progress_chapter'): progress,
      if (bgm || !automatic) ...{
        (bgm ? 'rate' : 'rating'): entry.score.toInt(),
        (bgm ? 'private' : 'is_private'): entry.private,
        if (!bgm && entry.startedAt != null) 'start_date': date(entry.startedAt),
        if (!bgm && entry.finishedAt != null) 'finish_date': date(entry.finishedAt),
      },
    };
    // 先记待核对，进程在写入后被杀也必须先回读。条件清除保留期间读完的更高章号。
    await _gate(() async {
      _checkTracker(call);
      if ((await _entry(mangaId, provider))?.mediaId != local.mediaId ||
          automatic && !(await _db.maintenancePreferences()).autoTrack) {
        throw _changed;
      }
      final replace = !automatic && before == await _db.trackerIntent(mangaId, trackerId);
      await _db.upsertTrackerIntent(
        mangaId,
        trackerId,
        target,
        state: MangaTrackerSyncState.unknown,
        replaceTarget: replace,
      );
    });
    try {
      final id = entry.mediaId;
      final response = await _authenticated(
        call,
        (account) => _request(
          call,
          bgm || remote == null ? 'POST' : 'PATCH',
          bgm
              ? Uri.https('api.bgm.tv', '/v0/users/-/collections/$id')
              : Uri.https('api.mangabaka.dev', '/v1/my/library/$id'),
          json: body,
          bearer: account.accessToken,
        ),
      );
      if (response.statusCode >= 400 && response.statusCode < 500 && response.statusCode != 408) {
        return await failed(target, '推送失败，请核对授权与数据');
      }
      _success(response);
      if (response.bodyBytes.isNotEmpty) {
        final acknowledgement = _json(response);
        final status = acknowledgement['status'];
        if (acknowledgement['error'] != null || status is int && status >= 400) throw _badTrackerData;
      }
      return await save(entry);
    } catch (error, stack) {
      campusLog('[MangaTracker] action=push errorType=${error.runtimeType}\n$stack');
      if (error is MangaRemoteException &&
          (error.code == MangaErrorCode.unauthorized || error.code == MangaErrorCode.rateLimited)) {
        return await failed(target, '推送失败，请核对授权与数据');
      }
      return MangaTrackerSyncOutcome(
        outcome: MangaWriteOutcome.unknown,
        entry: local.copyWith(syncState: MangaTrackerSyncState.unknown),
        message: '推送结果待核对，请先拉取',
      );
    }
  }

  bool _flushing = false;

  Future<int> flushTrackerIntents() => _flush(() => !_closed);

  Future<int> _flush(bool Function() proceed) async {
    if (_flushing || !proceed() || !_canTrack || !(await _gate(_db.maintenancePreferences)).autoTrack) return 0;
    if (_flushing) return 0;
    _flushing = true;
    var synced = 0;
    try {
      final intents = await _gate(_db.pendingTrackerIntents);
      final deferred = <MangaTrackerIntent>[];
      final unavailable = <MangaTrackerProvider>{};
      for (final intent in intents) {
        if (!proceed() || !_canTrack || !(await _gate(_db.maintenancePreferences)).autoTrack) break;
        final provider = MangaTrackerProvider.fromSyncId(intent.trackerId);
        if (provider == null || !provider.supportsSync) continue;
        if (unavailable.contains(provider)) {
          deferred.add(intent);
          continue;
        }
        try {
          final result = await _call(
            provider,
            (call) => _syncEntry(call, intent.mangaId, push: true, intent: intent),
            automatic: proceed,
            write: true,
          );
          if (result.outcome == MangaWriteOutcome.applied) synced++;
        } catch (error, stack) {
          if (!proceed() || !_canTrack) break;
          deferred.add(intent);
          if (error is MangaRemoteException &&
              (error.code == MangaErrorCode.unauthorized || error.code == MangaErrorCode.rateLimited)) {
            unavailable.add(provider);
          }
          campusLog('[MangaTracker] action=flush errorType=${error.runtimeType}\n$stack');
        }
      }
      if (deferred.isNotEmpty && proceed()) {
        await _gate(() => _db.deferTrackerIntents(deferred));
      }
      return synced;
    } finally {
      _flushing = false;
    }
  }
}
