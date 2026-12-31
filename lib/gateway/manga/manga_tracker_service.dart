part of 'package:superxd/gateway/manga/manga_gateway_workspace.dart';

const _authRequired = MangaRemoteException('请重新授权追踪服务', code: MangaErrorCode.unauthorized);
const _badCallback = MangaRemoteException('授权回调无效或已过期', code: MangaErrorCode.unauthorized);
const _badTrackerData = MangaRemoteException('追踪数据无效', code: MangaErrorCode.corrupt);
const _trackerFailure = MangaRemoteException('追踪服务暂不可用');
const _bangumi = MangaTrackerProvider.bangumi;
const _baka = MangaTrackerProvider.mangaBaka;
const _ani = MangaTrackerProvider.aniList;
const _mal = MangaTrackerProvider.myAnimeList;
const _shiki = MangaTrackerProvider.shikimori;
const _updates = MangaTrackerProvider.mangaUpdates;
const _aniStates = ['', 'CURRENT', 'COMPLETED', 'PAUSED', 'DROPPED', 'PLANNING', 'REPEATING'];
const _malStates = ['', 'reading', 'completed', 'on_hold', 'dropped', '', 'plan_to_read', 'reading'];
const _shikiStates = ['', 'watching', 'completed', 'on_hold', 'dropped', 'planned', 'rewatching'];

// 授权端点固定在客户端，账号数据和回调都不能改变交换地址。
const _oauth = {
  _bangumi: ('https://bgm.tv', '/oauth/authorize', '/oauth/access_token'),
  _baka: ('https://$mangaBakaHost/auth', '/oauth2/authorize', '/oauth2/token'),
  _ani: ('https://anilist.co', '/api/v2/oauth/authorize', '/api/v2/oauth/token'),
  _mal: ('https://myanimelist.net', '/v1/oauth2/authorize', '/v1/oauth2/token'),
  _shiki: ('https://shikimori.one', '/oauth/authorize', '/oauth/token'),
};

typedef _Fields = Map<String, Object?>;
_Fields _fields(Object? value) => value is _Fields ? value : throw _badTrackerData;
// AniList 的 GraphQL progress 只接受 Int，小数保留在本机，回读同一整章时不丢失。
bool _wholeChapter(MangaTrackerProvider p) => p == _ani || !p.supportsDecimalChapter;

const _bakaStates = ['', 'reading', 'completed', 'paused', 'dropped', 'plan_to_read', 'rereading', 'considering'];

typedef _Tokens = ({String access, String? refresh, DateTime? expires});
const _oauthValidity = Duration(minutes: 10);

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

  final _oauthExpiry = <MangaTrackerProvider, Timer>{};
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
    if (call.automatic != null ? !_canTrack : !_http.network.allows(NetworkService.mangaBrowse)) throw _restricted;
  }

  Future<void> _stopTrackers() async {
    for (final timer in _oauthExpiry.values) {
      timer.cancel();
    }
    _oauthExpiry.clear();
    for (final call in _calls) {
      call.cancel();
    }
    _trackerHttp.close();
    await Future.wait(_calls.map((call) => call.done.future));
    await Future.wait(_authChanging.values.map((done) => done.future));
  }

  Future<List<MangaTrackerAccountSummary>> trackerAccounts() => _trackerVault.list();

  static String? _clientId(MangaTrackerProvider provider, [String? supplied]) {
    final custom = supplied?.trim();
    final id = custom != null && custom.isNotEmpty
        ? custom
        : switch (provider) {
            _bangumi => const String.fromEnvironment('SUPERXD_BANGUMI_CLIENT_ID'),
            _baka => const String.fromEnvironment('SUPERXD_MANGABAKA_CLIENT_ID'),
            _ani => const String.fromEnvironment('SUPERXD_ANILIST_CLIENT_ID'),
            _mal => const String.fromEnvironment('SUPERXD_MYANIMELIST_CLIENT_ID'),
            _shiki => const String.fromEnvironment('SUPERXD_SHIKIMORI_CLIENT_ID'),
            _ => '',
          };
    if (id.isEmpty || id.length > 512 || RegExp(r'[\x00-\x20\x7f]').hasMatch(id)) return null;
    return id;
  }

  bool hasBuiltInClientId(MangaTrackerProvider provider) => _clientId(provider) != null;

  Future<MangaTrackerOAuthChallenge> beginTrackerOAuth(
    MangaTrackerProvider provider, {
    String? clientId,
    Uri? redirectUri,
  }) => _call(provider, (call) => _startOAuth(call, clientId, redirectUri), write: true);

  Future<MangaTrackerOAuthChallenge> _startOAuth(_TrackerCall call, String? clientId, Uri? redirectUri) async {
    final provider = call.provider;
    if (!provider.supportsOAuthPkce) throw _restricted;
    final (issuer, authorize, _) = _oauth[provider]!;
    final plain = provider == _mal;
    final id = _clientId(provider, clientId);
    if (id == null) {
      throw const MangaRemoteException('请填写应用的 Client ID', code: MangaErrorCode.unauthorized);
    }
    final redirect = provider.oauthRedirect;
    if (redirectUri != null && redirectUri != redirect) throw _badCallback;
    final state = base64UrlNoPad(secureRandomBytes(32));
    final verifier = base64UrlNoPad(secureRandomBytes(32));
    final challenge = MangaTrackerOAuthChallenge(
      provider: provider,
      authorizationUrl: Uri.parse('$issuer$authorize').replace(
        queryParameters: {
          'response_type': 'code',
          'client_id': id,
          'redirect_uri': redirect.toString(),
          'state': state,
          'code_challenge': plain ? verifier : base64UrlNoPad(sha256.convert(ascii.encode(verifier)).bytes),
          'code_challenge_method': plain ? 'plain' : 'S256',
          if (provider == _shiki) 'scope': 'user_rates',
          if (provider == _baka) 'scope': 'openid profile library.read library.write offline_access',
        },
      ),
      redirectUri: redirect,
      state: state,
      expiresAt: _clock().toUtc().add(_oauthValidity),
    );
    // 每个服务只有一份待办。先提交安全存储，再离开应用。换票和重新发起共用写锁。
    await _trackerVault.savePending(provider, (
      stateHash: sha256.convert(ascii.encode(state)).toString(),
      verifier: verifier,
      clientId: id,
      expiresAt: challenge.expiresAt,
    ));
    _oauthExpiry.remove(provider)?.cancel();
    try {
      _checkTracker(call);
      _oauthExpiry[provider] = Timer(_oauthValidity, () => unawaited(_expireOAuth(provider, challenge.expiresAt)));
      final launch = _launchExternal;
      if (launch != null && !await launch(challenge.authorizationUrl).timeout(const Duration(seconds: 10))) {
        throw _trackerFailure;
      }
      _checkTracker(call);
      return challenge;
    } catch (error, stack) {
      _oauthExpiry.remove(provider)?.cancel();
      await _trackerVault.discardPending(provider);
      campusLog('[MangaTracker] action=browser errorType=${error.runtimeType}\n$stack');
      throw const MangaRemoteException('无法打开授权页面');
    }
  }

  Future<void> _expireOAuth(MangaTrackerProvider provider, DateTime expiresAt) async {
    try {
      await _call(provider, (_) async {
        if (_oauthExpiry[provider]?.isActive != false || _clock().isBefore(expiresAt)) return;
        _oauthExpiry.remove(provider);
        await _trackerVault.discardPending(provider);
      }, write: true);
    } catch (error, stack) {
      campusLog('[MangaTracker] action=expire errorType=${error.runtimeType}\n$stack');
    }
  }

  Future<MangaTrackerAccountSummary> completeTrackerOAuth(MangaTrackerProvider provider, Uri callbackUri, {bool fromDeepLink = false}) =>
      _call(provider, (call) async {
        final pending = await _trackerVault.readPending(provider);
        if (pending == null) throw _cancelled;
        final remaining = pending.expiresAt.difference(_clock());
        final expired = remaining <= Duration.zero || remaining > _oauthValidity;
        Map<String, List<String>> fields = const {};
        try {
          fields = callbackUri.hasQuery ? callbackUri.queryParametersAll : Uri(query: callbackUri.fragment).queryParametersAll;
        } on FormatException {
          // 无法解析时没有可匹配的状态，不能误删其它浏览器发起的授权。
        }
        final states = fields['state'];
        final matches = MangaTrackerProvider.callbackProvider(callbackUri) == provider &&
            states != null && states.length == 1 && sha256.convert(utf8.encode(states.single)).toString() == pending.stateHash;
        // 系统入口可能收到过时或伪造的回调。手动提交则沿用原来的一次性约定。
        if (fromDeepLink && !expired && !matches) throw _cancelled;
        _oauthExpiry.remove(provider)?.cancel();
        await _trackerVault.discardPending(provider);
        if (expired || !matches || callbackUri.hasQuery == callbackUri.hasFragment) throw _badCallback;
        final issuer = _oauth[provider]!.$1;
        final code = fields['code']?.first;
        if (fields.values.any((values) => values.length != 1) ||
            fields.containsKey('error') ||
            fields.containsKey('iss') && fields['iss']!.single != issuer ||
            code == null || code.isEmpty || RegExp(r'[^\x21-\x7e]').hasMatch(code)) {
          throw _badCallback;
        }
        final tokens = await _exchange(call, {
          'grant_type': 'authorization_code',
          'client_id': pending.clientId,
          'redirect_uri': provider.oauthRedirect.toString(),
          'code': code,
          'code_verifier': pending.verifier,
        });
        final record = await _verifyToken(
          call,
          tokens,
          clientId: pending.clientId,
          redirectUri: provider.oauthRedirect,
        );
        return _connect(call, record);
      }, write: true);

  Future<MangaTrackerAccountSummary> connectTrackerToken(MangaTrackerProvider provider, String token) =>
      _call(provider, (call) async {
        _oauthExpiry.remove(provider)?.cancel();
        await _trackerVault.discardPending(provider);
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
    _oauthExpiry.remove(provider)?.cancel();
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

  static Object? _decode(http.Response response) {
    try {
      final body = decodeMangaRemoteJson(utf8.decode(response.bodyBytes));
      if (body case {'errors': final Object errors}) {
        if (errors is! List<Object?> || errors.isNotEmpty) throw _badTrackerData;
      }
      return body;
    } on FormatException {
      // 不透传外部 JSON 片段。
    }
    throw _badTrackerData;
  }

  static _Fields _json(http.Response response) => _fields(_decode(response));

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
    MangaTrackerTokenRecord? account,
    String? verifyingToken,
    bool personalToken = false,
    Object? json,
    Map<String, String>? form,
    bool auth = false,
  }) async {
    _checkTracker(call);
    final access = account?.accessToken ?? verifyingToken;
    if (call.provider == _baka) {
      // 历史域名仅用于本机解析作品编号。令牌交换和 API 凭据不能跨主机。
      final (issuer, _, token) = _oauth[_baka]!;
      final allowed = form != null
          ? uri == Uri.parse('$issuer$token')
          : uri.scheme == 'https' && uri.authority == mangaBakaApiHost && uri.path.startsWith('/v1/');
      if (!allowed) throw _restricted;
    }
    // MangaBaka 的个人令牌和 OAuth 令牌对应互斥的两种请求头。
    final apiKey = call.provider == _baka && (personalToken || account?.authMode == MangaTrackerAuthMode.personalToken);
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
          if (access != null)
            if (apiKey) 'x-api-key': access else 'Authorization': 'Bearer $access',
          if (form != null) 'Content-Type': 'application/x-www-form-urlencoded',
          if (json != null) 'Content-Type': 'application/json',
        },
        // MAL 清空日期需要字段存在且值为空，保留尾部等号。
        body: form != null
            ? form.entries.map((e) => '${Uri.encodeQueryComponent(e.key)}=${Uri.encodeQueryComponent(e.value)}').join('&')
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
    final (issuer, _, token) = _oauth[call.provider] ?? (throw _restricted);
    final response = await _request(call, 'POST', Uri.parse('$issuer$token'), auth: true, form: form);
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
    final url = switch (call.provider) {
      _bangumi => 'https://api.bgm.tv/v0/me',
      _baka => 'https://$mangaBakaApiHost/v1/my/profile',
      _ani => 'https://graphql.anilist.co',
      _mal => 'https://api.myanimelist.net/v2/users/@me',
      _shiki => 'https://shikimori.one/api/users/whoami',
      _updates => 'https://api.mangaupdates.com/v1/account/profile',
      _ => throw _restricted,
    };
    final ani = call.provider == _ani;
    final response = await _request(
      call,
      ani ? 'POST' : 'GET',
      Uri.parse(url),
      json: ani ? const {'query': 'query Viewer { Viewer { id name } }'} : null,
      auth: true,
      verifyingToken: tokens.access,
      personalToken: clientId == null,
    );
    _success(response);
    final body = _object(response);
    final data = ani ? _fields(body['Viewer']) : body;
    final id = switch (call.provider) {
      _bangumi => data['username'] ?? data['id'],
      _baka => data['id'] ?? data['user_id'] ?? data['sub'] ?? data['username'],
      _updates => data['user_id'] ?? data['id'],
      _ => data['id'],
    };
    if (call.provider != _bangumi && call.provider != _baka && _integer(id) < 1) throw _badTrackerData;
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

  static String _trackingUrl(MangaTrackerProvider provider, int mediaId) => switch (provider) {
    _bangumi => 'https://bgm.tv/subject/$mediaId',
    _baka => mangaBakaTrackingUrl(mediaId),
    _ani => 'https://anilist.co/manga/$mediaId',
    _mal => 'https://myanimelist.net/manga/$mediaId',
    _shiki => 'https://shikimori.one/mangas/$mediaId',
    _updates => 'https://www.mangaupdates.com/series/${mediaId.toRadixString(36)}',
    _ => throw _restricted,
  };

  static int _integer(Object? value) => int.tryParse('$value') ?? (throw _badTrackerData);

  Future<List<MangaTrackerSearchItem>> searchTracker(MangaTrackerProvider provider, String query) =>
      _call(provider, (call) => _search(call, query.trim()));

  Future<List<MangaTrackerSearchItem>> _search(_TrackerCall call, String text) async {
    final provider = call.provider;
    if (text.isEmpty || text.length > 512) throw _badTrackerData;
    late MangaTrackerTokenRecord credentials;
    final response = await _authenticated(call, (account) {
      credentials = account;
      Future<http.Response> search(Uri url, [_Fields? body]) =>
          _request(call, body == null ? 'GET' : 'POST', url, json: body, account: account);
      return switch (provider) {
        _bangumi => search(Uri.https('api.bgm.tv', '/v0/search/subjects'), {
          'keyword': text,
          'filter': {
            'type': [1],
          },
        }),
        _baka => search(Uri.https(mangaBakaApiHost, '/v1/series/search', {'q': text})),
        _ani => search(Uri.parse('https://graphql.anilist.co'), {
          'query': r'''query Search($search: String!) {
                Page(perPage: 50) { media(type: MANGA, search: $search) {
                  id title { userPreferred romaji english native } chapters status averageScore
                } }
              }''',
          'variables': {'search': text},
        }),
        _mal => search(
          Uri.https('api.myanimelist.net', '/v2/manga', {'q': text, 'fields': 'num_chapters,status,mean'}),
        ),
        _shiki => search(Uri.https('shikimori.one', '/api/mangas', {'search': text, 'limit': '50'})),
        _updates => search(Uri.https('api.mangaupdates.com', '/v1/series/search'), {'search': text, 'perpage': 50}),
        _ => throw _restricted,
      };
    });
    _checkTracker(call);
    _success(response);
    final data = switch (provider) {
      _ani => _fields(_object(response)['Page'])['media'],
      _shiki => _decode(response),
      _updates => _json(response)['results'],
      _ => _json(response)['data'],
    };
    if (data is! List<Object?>) throw _badTrackerData;
    String label(Object? value) {
      if (value == null || value == '') return '';
      if (value is! String ||
          !safeMangaTitle(value) ||
          value.contains(credentials.accessToken) ||
          (credentials.refreshToken != null && value.contains(credentials.refreshToken!))) {
        throw _badTrackerData;
      }
      return value.trim();
    }

    final out = <MangaTrackerSearchItem>[];
    for (final row in data.take(100)) {
      final wrapper = _fields(row);
      final item = switch (provider) {
        _mal => _fields(wrapper['node']),
        _updates => _fields(wrapper['record']),
        _ => wrapper,
      };
      final id = _integer(item['id'] ?? item['series_id']);
      final titles = provider == _ani ? _fields(item['title']) : item;
      final (primary, alt) = switch (provider) {
        _bangumi => (label(item['name_cn']), label(item['name'])),
        _shiki => (label(item['name']), label(item['russian'])),
        _ani => (label(titles['userPreferred'] ?? titles['romaji'] ?? titles['english']), label(titles['native'])),
        _ => (label(item['title']), label(item['native_title'] ?? item['original_title'] ?? item['name'])),
      };
      final chapters = _integer(item['eps'] ?? item['num_chapters'] ?? item['total_chapters'] ?? item['chapters'] ?? 0);
      if (id < 1 || chapters < 0 || primary.isEmpty && alt.isEmpty) throw _badTrackerData;
      final rating = item['rating'] ?? item['averageScore'] ?? item['mean'] ?? item['score'] ?? item['bayesian_rating'];
      final score = rating is _Fields ? rating['score'] : rating;
      out.add(
        MangaTrackerSearchItem(
          provider: provider,
          mediaId: id,
          title: primary.isEmpty ? alt : primary,
          altTitle: primary.isEmpty || alt == primary ? '' : alt,
          totalChapters: chapters,
          trackingUrl: _trackingUrl(provider, id),
          statusText: label(item['status']),
          scoreText: score is num ? score.toString() : '',
        ),
      );
    }
    return out;
  }

  static String? _dateText(DateTime? value) => value == null ? null : formatCampusDate(campusInstant(value));

  static DateTime? _date(MangaTrackerProvider provider, Object? value, {required bool verifying}) {
    if (value == null || provider == _mal && value == '') return null;
    if (provider == _ani) {
      if (value is! _Fields) throw _badTrackerData;
      // GraphQL 空日期仍会返回三个已选字段。缺键或非整数可能是残缺响应，不能据此确认写入。
      if (verifying) {
        for (final key in const ['year', 'month', 'day']) {
          if (!value.containsKey(key) || value[key] != null && value[key] is! int) throw _badTrackerData;
        }
      }
      final year = value['year'], month = value['month'], day = value['day'];
      if (year == null || month == null || day == null) {
        // FuzzyDate 可以只填一部分。只有全部为空时才能确认已清空。
        if (verifying && (year != null || month != null || day != null)) throw _badTrackerData;
        return null;
      }
      value = '$year-${month.toString().padLeft(2, '0')}-${day.toString().padLeft(2, '0')}';
    } else if (provider == _baka && value is String) {
      // MangaBaka 同一个日历日可能返回 UTC 零点的 ISO 字符串。
      value = value.replaceFirst(RegExp(r'T00:00:00(?:\.0+)?Z$'), '');
    } else if (provider == _mal && value is String && !verifying &&
        RegExp(r'^\d{4}(?:-(?:0[1-9]|1[0-2]))?$').hasMatch(value)) {
      // 仅有年或年月时不推断具体日期，普通更新也不携带未修改的日期。
      return null;
    }
    if (value is! String || !RegExp(r'^\d{4}-\d{2}-\d{2}$').hasMatch(value)) throw _badTrackerData;
    final result = campusMoment(value, 0);
    if (_dateText(result) != value) throw _badTrackerData;
    return result;
  }

  static void _validate(MangaTrackerEntryView entry) {
    if (entry.mediaId <= 0 ||
        entry.totalChapters < 0 ||
        entry.libraryId < 0 ||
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

  static bool _matches(MangaTrackerEntryView remote, MangaTrackerVerification expected) {
    final chapter = remote.lastChapterRead;
    return (_wholeChapter(remote.provider) ? chapter.floor() == expected.chapter.floor() : chapter == expected.chapter) &&
        (expected.private == null || remote.private == expected.private) &&
        (expected.status == null || remote.status == expected.status) &&
        (expected.score == null || remote.score == expected.score) &&
        (expected.start == null || (_dateText(remote.startedAt) ?? '') == expected.start) &&
        (expected.finish == null || (_dateText(remote.finishedAt) ?? '') == expected.finish);
  }

  Future<MangaTrackerEntryView?> _fetchTrack(
    _TrackerCall call,
    MangaTrackerEntryView entry, {
    MangaTrackerVerification? verify,
  }) async {
    final provider = call.provider;
    final id = entry.mediaId;
    if (id <= 0) throw _badTrackerData;
    late String owner;
    final response = await _authenticated(call, (account) {
      owner = account.accountId;
      if (provider == _ani) {
        return _request(
          call,
          'POST',
          Uri.parse('https://graphql.anilist.co'),
          account: account,
          json: {
            'query': r'''query Entry($userId: Int!, $mediaId: Int!) {
            MediaList(userId: $userId, mediaId: $mediaId, type: MANGA) {
              id userId mediaId progress status score(format: POINT_100) private
              startedAt { year month day } completedAt { year month day }
            }
          }''',
            'variables': {'userId': _integer(owner), 'mediaId': id},
          },
        );
      }
      final uri = switch (provider) {
        _bangumi => Uri.https('api.bgm.tv', '/v0/users/$owner/collections/$id'),
        _baka => Uri.https(mangaBakaApiHost, '/v1/my/library/$id'),
        _mal => Uri.https('api.myanimelist.net', '/v2/manga/$id', {
          'fields': 'my_list_status{start_date,finish_date},num_chapters',
        }),
        _shiki => Uri.https('shikimori.one', '/api/v2/user_rates', {
          'user_id': owner,
          'target_id': '$id',
          'target_type': 'Manga',
        }),
        _updates => Uri.https('api.mangaupdates.com', '/v1/lists/series/$id'),
        _ => throw _restricted,
      };
      return _request(call, 'GET', uri, account: account);
    });
    _checkTracker(call);
    if (response.statusCode == 404) return null;
    _success(response);
    late final _Fields data;
    Object? mediaId, progress, score, private, state, libraryId, total;
    List<String>? states;
    switch (provider) {
      case _ani:
        final result = _object(response);
        if (result.containsKey('MediaList') && result['MediaList'] == null) return null;
        data = _fields(result['MediaList']);
        if (data['userId'] != null && data['userId'].toString() != owner) throw _badTrackerData;
        mediaId = data['mediaId'];
        libraryId = data['id'];
        state = data['status'];
        states = _aniStates;
        progress = data['progress'];
        score = data['score'];
        private = data['private'];
      case _mal:
        final result = _object(response);
        mediaId = result['id'];
        if (mediaId != null && _integer(mediaId) != id) throw _badTrackerData;
        if (result['my_list_status'] == null && (mediaId != null || result.containsKey('my_list_status'))) return null;
        data = _fields(result['my_list_status']);
        total = result['num_chapters'];
        state = data['is_rereading'] == true ? 7 : data['status'];
        states = _malStates;
        progress = data['num_chapters_read'];
        score = data['score'];
      case _shiki:
        final result = _decode(response);
        if (result is! List<Object?> || result.length > 1) throw _badTrackerData;
        if (result.isEmpty) return null;
        data = _fields(result.single);
        if (data['user_id'] != null && data['user_id'].toString() != owner ||
            data['target_type'] != null && data['target_type'] != 'Manga') {
          throw _badTrackerData;
        }
        mediaId = data['target_id'];
        libraryId = data['id'];
        state = data['status'];
        states = _shikiStates;
        progress = data['chapters'];
        score = data['score'];
      case _updates:
        data = _object(response);
        mediaId = data['series'] == null ? data['series_id'] : _fields(data['series'])['id'];
        state = data['list_id'];
        progress = _fields(data['status'])['chapter'];
        score = data['rating'] ?? entry.score;
        private = entry.private || data['private'] == true;
      case _bangumi:
        data = _object(response);
        mediaId = data['subject_id'];
        libraryId = data['id'];
        state = data['type'];
        progress = data['ep_status'];
        score = data['rate'];
        private = data['private'];
      case _baka:
        data = _object(response);
        mediaId = data['series_id'];
        libraryId = data['id'];
        states = _bakaStates;
        state = data['state'];
        if (!data.containsKey('progress_chapter')) throw _badTrackerData;
        progress = data['progress_chapter'] ?? 0;
        score = data['rating'];
        private = data['is_private'];
      default:
        throw _restricted;
    }
    if (mediaId != null && _integer(mediaId) != id) throw _badTrackerData;
    final status = state is String && states != null && states.contains(state)
        ? states.indexOf(state)
        : _integer(state);
    final chapter = double.tryParse('$progress');
    final rate = double.tryParse('${score ?? 0}');
    if (verify?.private != null && private == null || verify?.score != null && score == null) throw _badTrackerData;
    private ??= false;
    if (private is! bool || chapter == null || rate == null || _wholeChapter(provider) && chapter % 1 != 0) {
      throw _badTrackerData;
    }
    DateTime? date(String key, bool verifying) {
      if (!provider.supportsDates) return null;
      // GraphQL 明确选取了两个日期。其余两家可以直接省略未填写的字段。
      if (verifying && provider == _ani && !data.containsKey(key)) throw _badTrackerData;
      return _date(provider, data[key], verifying: verifying);
    }
    final result = entry.copyWith(
      libraryId: _integer(libraryId ?? 0),
      totalChapters: _integer(total ?? entry.totalChapters),
      status: status,
      lastChapterRead: _wholeChapter(provider) && entry.lastChapterRead.floor() == chapter
          ? entry.lastChapterRead
          : chapter,
      score: rate,
      private: private,
      replaceDates: provider.supportsDates,
      startedAt: date(provider == _ani ? 'startedAt' : 'start_date', verify?.start != null),
      finishedAt: date(provider == _ani ? 'completedAt' : 'finish_date', verify?.finish != null),
      syncState: MangaTrackerSyncState.synced,
    );
    _validate(result);
    return result;
  }

  Future<MangaTrackerEntryView> bindTracker(int mangaId, MangaTrackerSearchItem item) =>
      _call(item.provider, (call) async {
        if (item.mediaId <= 0 || !safeMangaTitle(item.title)) throw _badTrackerData;
        final entry = MangaTrackerEntryView(
          mangaId: mangaId,
          provider: item.provider,
          mediaId: item.mediaId,
          title: item.title,
          trackingUrl: _trackingUrl(item.provider, item.mediaId),
          totalChapters: item.totalChapters,
          status: item.provider == _bangumi ? 3 : item.provider.statuses.keys.first,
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
    final whole = _wholeChapter(provider);
    final automatic = intent != null;
    final (before, local) = await _gate(() async {
      final prior = await _db.trackerIntent(mangaId, trackerId);
      if (automatic && prior != intent) throw _changed;
      return (prior, await _entry(mangaId, provider) ?? (throw _changed));
    });
    final editsDates = draft != null && (draft.editsStart || draft.editsFinish);
    if (editsDates && !provider.supportsDates) throw _restricted;
    final confirmed = draft?.confirmedLegacyMediaId;
    final legacy = before?.legacyManualVerify == true;
    if (confirmed != null && (!legacy || push || confirmed != local.mediaId)) throw _changed;
    final pending = before?.verification;
    final remote = await _fetchTrack(call, local, verify: pending);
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

    Future<MangaTrackerSyncOutcome> save(MangaTrackerEntryView entry, {bool verified = false}) async {
      final stored = await _gate(() async {
        _checkTracker(call);
        if ((await _entry(mangaId, provider))?.mediaId != local.mediaId) throw _changed;
        await _db.upsertTrackerEntry(entry);
        await _db.clearTrackerIntent(mangaId, trackerId, throughChapter: entry.lastChapterRead, verified: verified);
        return _entry(mangaId, provider);
      }, write: true);
      return MangaTrackerSyncOutcome(outcome: MangaWriteOutcome.applied, entry: stored, message: legacy ? '已核对' : '已同步');
    }

    MangaTrackerSyncOutcome unconfirmed(MangaTrackerVerification expected, MangaTrackerEntryView? checked) =>
        MangaTrackerSyncOutcome(
          outcome: MangaWriteOutcome.unknown,
          entry: local.copyWith(syncState: MangaTrackerSyncState.unknown),
          message: expected.private == true && checked?.private == false
              ? '私密设置未生效，请到追踪服务核对'
              : '推送结果待核对，请先拉取',
        );

    // 旧版只留下章号，拉取、维护和普通推送均不能代替用户核对。
    if (legacy) {
      if (confirmed != null && remote != null) return save(remote, verified: true);
      return MangaTrackerSyncOutcome(
        outcome: MangaWriteOutcome.unknown,
        entry: local,
        message: remote == null ? '请先在追踪服务补齐记录' : '请到追踪服务核对旧版推送，再点「已核对」',
      );
    }
    // 普通拉取和后台维护没有编辑草稿。只核对写前持久化的字段，不自动补发。
    if (pending != null) {
      if (remote == null || !_matches(remote, pending)) return unconfirmed(pending, remote);
      return save(remote.copyWith(lastChapterRead: pending.chapter), verified: true);
    }
    // 绑定、阅读和回读都不创建远端收藏。没有对应记录时须由用户手动推送。
    if (remote == null && (!push || automatic)) {
      return failed(before?.targetChapter ?? -1, '远端尚无记录，请手动推送');
    }
    if (!push) {
      if (whole &&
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
    final progress = whole ? target.floor() : target;
    if (automatic && remote!.lastChapterRead >= progress) {
      return save(remote.copyWith(lastChapterRead: max(target, remote.lastChapterRead)));
    }

    final latest = remote ?? local;
    final entry = latest.copyWith(
      lastChapterRead: target,
      score: draft?.score,
      private: draft?.private,
      status: draft?.status,
      replaceDates: true,
      startedAt: draft?.clearStartedAt == true ? null : draft?.startedAt ?? latest.startedAt,
      finishedAt: draft?.clearFinishedAt == true ? null : draft?.finishedAt ?? latest.finishedAt,
      syncState: MangaTrackerSyncState.synced,
    );
    _validate(entry);
    final start = _dateText(entry.startedAt);
    final finish = _dateText(entry.finishedAt);
    if (editsDates && start != null && finish != null && start.compareTo(finish) > 0) {
      return MangaTrackerSyncOutcome(
        outcome: MangaWriteOutcome.rejected,
        entry: local,
        message: '请核对远端记录，完成日期不能早于开始日期',
      );
    }
    final MangaTrackerVerification expected = (
      chapter: target,
      start: draft?.editsStart == true ? start ?? '' : null,
      finish: draft?.editsFinish == true ? finish ?? '' : null,
      status: draft?.status,
      score: draft?.score,
      private: provider.supportsPrivate ? draft?.private : null,
    );
    if (draft?.private == true && !provider.supportsPrivate) throw _restricted;
    if (local.syncState == MangaTrackerSyncState.unknown && remote != null && _matches(remote, expected)) {
      return save(entry);
    }
    if (provider == _updates && entry.private) {
      // MangaUpdates 的可见性属于整个列表，不替用户改变列表权限，无法确认私密时拒绝写入。
      final response = await _authenticated(
        call,
        (account) => _request(
          call,
          'GET',
          Uri.https('api.mangaupdates.com', '/v1/lists/${entry.status}'),
          account: account,
        ),
      );
      _success(response);
      final list = _object(response);
      if (_integer(list['list_id']) != entry.status || _fields(list['options'])['public'] != false) {
        return failed(target, '请先在 MangaUpdates 将该列表设为私密');
      }
    }
    if (provider == _shiki && remote != null && remote.libraryId <= 0) throw _badTrackerData;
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
        verification: editsDates ? expected : null,
      );
    });
    var acknowledged = false;
    try {
      final response = await _authenticated(
        call,
        (account) => _pushTracker(call, account, entry, progress, automatic, remote == null, draft),
      );
      if (response.statusCode >= 400 && response.statusCode < 500 && response.statusCode != 408) {
        return await failed(target, '推送失败，请核对授权与数据');
      }
      _success(response);
      acknowledged = true;
      if (response.bodyBytes.isNotEmpty) {
        final acknowledgement = _json(response);
        final status = acknowledgement['status'];
        if (acknowledgement['error'] != null || status == 'error' || status is int && status >= 400 ||
            provider == _baka && acknowledgement['data'] == false) {
          throw _badTrackerData;
        }
        if (provider == _ani) {
          final saved = _fields(_fields(acknowledgement['data'])['SaveMediaListEntry']);
          if (saved['mediaId'] != null && saved['mediaId'] != entry.mediaId ||
              saved['progress'] != null && saved['progress'] != progress) {
            throw _badTrackerData;
          }
          if (!editsDates) return await save(entry.copyWith(libraryId: _integer(saved['id'])));
        }
        if (provider == _shiki && acknowledgement['id'] != null) {
          return await save(entry.copyWith(libraryId: _integer(acknowledgement['id'])));
        }
      } else if (provider == _ani) {
        throw _badTrackerData;
      }
      if (editsDates) {
        // 更新回执可能不含日期。只补读一次，未能核对时保留待核对意向，不重放写入。
        final checked = await _fetchTrack(call, entry, verify: expected);
        if (checked == null || !_matches(checked, expected)) return unconfirmed(expected, checked);
        return await save(checked, verified: true);
      }
      return await save(entry);
    } catch (error, stack) {
      campusLog('[MangaTracker] action=push errorType=${error.runtimeType}\n$stack');
      if (!acknowledged && error is MangaRemoteException &&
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

  Future<http.Response> _pushTracker(
    _TrackerCall call,
    MangaTrackerTokenRecord account,
    MangaTrackerEntryView entry,
    num progress,
    bool automatic,
    bool create,
    MangaTrackerUpdateDraft? draft,
  ) {
    final id = entry.mediaId;
    final score = entry.score.toInt();
    final sendStart = draft?.editsStart == true || create && entry.startedAt != null;
    final sendFinish = draft?.editsFinish == true || create && entry.finishedAt != null;
    Future<http.Response> send(String url, Object json, {String method = 'POST'}) =>
        _request(call, method, Uri.parse(url), account: account, json: json);
    switch (entry.provider) {
      case _bangumi:
        return send('https://api.bgm.tv/v0/users/-/collections/$id', {
          'ep_status': progress,
          if (!automatic) ...{'type': entry.status, 'rate': score, 'private': entry.private},
        }, method: automatic ? 'PATCH' : 'POST');
      case _baka:
        return send('https://$mangaBakaApiHost/v1/my/library/$id', {
          'progress_chapter': progress,
          if (!automatic) ...{
            'state': _bakaStates[entry.status],
            'rating': score,
            'is_private': entry.private,
            if (sendStart) 'start_date': _dateText(entry.startedAt),
            if (sendFinish) 'finish_date': _dateText(entry.finishedAt),
          },
        }, method: create ? 'POST' : 'PATCH');
      case _ani:
        Map<String, int> fuzzy(DateTime? value) {
          if (value == null) return const {};
          final day = campusInstant(value);
          return {'year': day.year, 'month': day.month, 'day': day.day};
        }
        return send('https://graphql.anilist.co', {
          'query': r'''mutation SaveMediaListEntry($id: Int, $mediaId: Int!, $progress: Int!,
            $status: MediaListStatus, $scoreRaw: Int, $private: Boolean,
            $startedAt: FuzzyDateInput, $completedAt: FuzzyDateInput) {
              SaveMediaListEntry(id: $id, mediaId: $mediaId, progress: $progress,
                status: $status, scoreRaw: $scoreRaw, private: $private,
                startedAt: $startedAt, completedAt: $completedAt) { id mediaId progress }
          }''',
          'variables': {
            if (!create && entry.libraryId > 0) 'id': entry.libraryId,
            'mediaId': id,
            'progress': progress,
            if (!automatic) ...{
              'status': _aniStates[entry.status],
              'scoreRaw': score,
              'private': entry.private,
              if (sendStart) 'startedAt': fuzzy(entry.startedAt),
              if (sendFinish) 'completedAt': fuzzy(entry.finishedAt),
            },
          },
        });
      case _mal:
        return _request(
          call,
          'PUT',
          Uri.https('api.myanimelist.net', '/v2/manga/$id/my_list_status'),
          account: account,
          form: {
            'num_chapters_read': '$progress',
            if (!automatic) ...{
              'status': _malStates[entry.status],
              'is_rereading': '${entry.status == 7}',
              'score': '$score',
              if (sendStart) 'start_date': _dateText(entry.startedAt) ?? '',
              if (sendFinish) 'finish_date': _dateText(entry.finishedAt) ?? '',
            },
          },
        );
      case _shiki:
        final path = create ? '' : '/${entry.libraryId}';
        return send('https://shikimori.one/api/v2/user_rates$path', {
          'user_rate': {
            if (create) ...{'user_id': _integer(account.accountId), 'target_id': id, 'target_type': 'Manga'},
            'chapters': progress,
            if (!automatic) ...{'status': _shikiStates[entry.status], 'score': score},
          },
        }, method: create ? 'POST' : 'PATCH');
      case _updates:
        final path = create ? '' : '/update';
        return send('https://api.mangaupdates.com/v1/lists/series$path', [
          {
            'series': {'id': id},
            if (!automatic) 'list_id': entry.status,
            'status': {'chapter': progress},
          },
        ]);
      default:
        throw _restricted;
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
        if (provider == null || !provider.supportsAuth) continue;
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
          if (result.outcome == MangaWriteOutcome.unknown) deferred.add(intent);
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
