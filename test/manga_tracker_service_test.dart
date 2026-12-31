import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import 'package:superxd/domain/campus_clock.dart';
import 'package:superxd/domain/campus_log.dart';
import 'package:superxd/domain/manga_maintenance_models.dart';
import 'package:superxd/domain/manga_models.dart';
import 'package:superxd/domain/manga_ports.dart';
import 'package:superxd/domain/manga_reader_models.dart';
import 'package:superxd/domain/manga_remote_models.dart';
import 'package:superxd/domain/manga_tracker_models.dart';
import 'package:superxd/domain/manga_workspace_port.dart';
import 'package:superxd/domain/network_policy.dart';
import 'package:superxd/gateway/manga/manga_gateway_workspace.dart';
import 'package:superxd/local/manga_remote_vault.dart';
import 'package:superxd/local/manga_tracker_vault.dart';

const _bgm = MangaTrackerProvider.bangumi;
const _baka = MangaTrackerProvider.mangaBaka;
const _access = 'synthetic-personal-token';
const _code = 'synthetic-auth-code';

class _Policy implements NetworkPolicy {
  NetworkMode mode = NetworkMode.online;
  NetworkService? denied;
  @override
  bool allows(NetworkService service) => service != denied && networkModeAllows(mode, service);
}

http.Response _json(Object value) => http.Response.bytes(utf8.encode(jsonEncode(value)), 200);

void main() {
  setUpAll(() {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
  });

  late Directory base;
  late Map<String, String> values;
  late MemoryMangaTrackerVault vault;
  late MangaWorkspacePort workspace;
  late _Policy policy;
  late DateTime now;
  late List<Uri> launches;
  late List<http.Request> requests;
  late List<String> logs;
  late FutureOr<http.Response?> Function(http.Request) intercept;
  late int mangaId;
  late int chapterId;

  Future<http.Response> respond(http.Request req) async {
    requests.add(req);
    final response = await intercept(req);
    if (response != null) return response;
    return switch (req.url.path) {
      '/oauth/access_token' || '/auth/oauth2/token' => _json({
        'access_token': 'synthetic-oauth',
        'refresh_token': 'synthetic-refresh',
        'expires_in': 3600,
      }),
      '/v0/me' => _json({'username': 'reader', 'nickname': '书友'}),
      '/v1/my/profile' => _json({
        'data': {'id': 321, 'username': 'reader'},
      }),
      '/v0/search/subjects' => _json({
        'data': [
          {'id': 5, 'name_cn': '书名', 'name': '原名', 'eps': 20},
        ],
      }),
      '/v1/series/search' => _json({
        'data': [
          {'id': 11, 'title': '书名', 'total_chapters': 20},
        ],
      }),
      '/v0/users/reader/collections/5' => http.Response('', 404),
      '/v0/users/-/collections/5' => http.Response('', 202),
      '/v1/my/library/11' => http.Response('', req.method == 'GET' ? 404 : 204),
      _ => http.Response('', 500),
    };
  }

  setUp(() async {
    base = await Directory.systemTemp.createTemp('manga-tracker-');
    addTearDown(() async {
      if (await base.exists()) await base.delete(recursive: true);
    });
    final previous = campusLog;
    final diagnostics = campusDiagnostics;
    logs = [];
    campusDiagnostics = true;
    campusLog = logs.add;
    addTearDown(() {
      campusDiagnostics = diagnostics;
      campusLog = previous;
    });
    policy = _Policy();
    now = DateTime.utc(2026, 12, 18);
    values = {};
    vault = MemoryMangaTrackerVault(values: values);
    requests = [];
    launches = [];
    intercept = (_) => null;
    workspace = await openMangaGatewayWorkspace(
      base,
      network: policy,
      trackerVault: vault,
      vault: MemoryMangaRemoteVault(),
      client: MockClient(respond),
      now: () => now,
      wifiConnected: () async => true,
      launchExternal: (uri) async {
        launches.add(uri);
        return true;
      },
    );
    addTearDown(workspace.close);
  });

  Future<void> bind(MangaTrackerProvider provider) async {
    final dir = await Directory('${base.path}/local/书名/第12.5话').create(recursive: true);
    await File('test/fixtures/manga_native/page.png').copy('${dir.path}/1.png');
    await workspace.scanLocal();
    mangaId = (await workspace.library()).single.id;
    chapterId = (await workspace.chapters(mangaId)).single.id;
    await workspace.connectTrackerToken(provider, _access);
    final result = (await workspace.searchTracker(provider, '书名')).single;
    expect(result.title, '书名');
    expect(result.mediaId, provider.syncId);
    final search = requests.last;
    if (provider == _bgm) {
      expect(search.method, 'POST');
      expect(jsonDecode(search.body)['filter']['type'], [1]);
    } else {
      expect(search.method, 'GET');
      expect(search.url.host, 'api.mangabaka.org');
      expect(result.trackingUrl, 'https://mangabaka.org/11');
      expect(search.url.queryParameters['q'], '书名');
    }
    await workspace.bindTracker(mangaId, result);
  }

  Future<void> finishChapter() async {
    await workspace.saveMaintenancePreferences(const MangaMaintenancePreferences(autoTrack: true, wifiOnly: false));
    final session = await workspace.openChapter(chapterId);
    addTearDown(() async => session.onClose?.call());
    expect(session.chapter.data.chapterNumber, 12.5);
    expect(
      await workspace.commitReadingProgress(
        MangaReaderProgressCommit(
          chapterId: chapterId,
          anchor: MangaChapterAnchor(pageIndex: 0, revision: session.revision, sequence: 1),
          readAt: now.millisecondsSinceEpoch,
          readDuration: 2000,
          completed: true,
        ),
      ),
      MangaWriteOutcome.applied,
    );
    expect((await workspace.trackerEntries(mangaId)).single.syncState, MangaTrackerSyncState.pending);
  }

  Uri callback(MangaTrackerOAuthChallenge challenge) =>
      challenge.redirectUri.replace(queryParameters: {'state': challenge.state, 'code': _code});

  test('内置 ID 的可用性与实际授权相符，非 OAuth 服务始终关闭', () async {
    const configured = {
      _bgm: String.fromEnvironment('SUPERXD_BANGUMI_CLIENT_ID'),
      _baka: String.fromEnvironment('SUPERXD_MANGABAKA_CLIENT_ID'),
      MangaTrackerProvider.aniList: String.fromEnvironment('SUPERXD_ANILIST_CLIENT_ID'),
      MangaTrackerProvider.myAnimeList: String.fromEnvironment('SUPERXD_MYANIMELIST_CLIENT_ID'),
      MangaTrackerProvider.shikimori: String.fromEnvironment('SUPERXD_SHIKIMORI_CLIENT_ID'),
    };
    for (final provider in MangaTrackerProvider.values) {
      final id = configured[provider] ?? '';
      final valid = id.isNotEmpty && id.length <= 512 && id.codeUnits.every((c) => c > 32 && c != 127);
      expect(workspace.hasBuiltInClientId(provider), valid, reason: provider.name);
      if (!valid) {
        await expectLater(workspace.beginTrackerOAuth(provider), throwsA(isA<MangaRemoteException>()));
      } else {
        final challenge = await workspace.beginTrackerOAuth(provider);
        expect(challenge.authorizationUrl.queryParameters['client_id'] == id, isTrue);
      }
    }
    for (final invalid in ['a b', 'a\u007fb', 'a\u0000b', 'a' * 513]) {
      await expectLater(workspace.beginTrackerOAuth(_bgm, clientId: invalid), throwsA(isA<MangaRemoteException>()));
    }
    final custom = await workspace.beginTrackerOAuth(_bgm, clientId: 'c' * 512);
    expect(custom.authorizationUrl.queryParameters['client_id'], 'c' * 512);
    expect(requests, isEmpty);
  });

  test('MangaBaka 日期按最新值合成，逐项清空发 null，修改后回读，自动仅推送进度', () async {
    await bind(_baka);
    final data = <String, Object?>{
      'id': 19, 'series_id': 11, 'progress_chapter': 3, 'state': 'reading',
      'start_date': '2026-01-03T00:00:00.000Z', 'finish_date': '2026-01-12T00:00:00.000Z',
    };
    intercept = (r) {
      if (r.method == 'GET') return _json({'data': data});
      data.addAll(jsonDecode(r.body) as Map<String, Object?>);
      return _json({'status': 200, 'data': true});
    };
    Future<MangaTrackerSyncOutcome> push(MangaTrackerUpdateDraft draft) {
      requests.clear();
      return workspace.syncTrackerEntry(mangaId, _baka, draft: draft, push: true);
    }
    final kept = await push(const MangaTrackerUpdateDraft(score: 80));
    expect(kept.entry!.startedAt, campusMoment('2026-01-03', 0));
    expect(requests.map((r) => r.method), ['GET', 'PATCH']);
    final body = jsonDecode(requests.last.body) as Map<String, Object?>;
    expect(body.keys, isNot(contains('start_date')));
    expect(body.keys, isNot(contains('finish_date')));
    data['finish_date'] = '2026-01-10';
    final invalid = await push(MangaTrackerUpdateDraft(startedAt: DateTime.utc(2026, 1, 11)));
    expect(invalid.outcome, MangaWriteOutcome.rejected);
    expect(requests.map((r) => r.method), ['GET']);
    final cleared = await push(const MangaTrackerUpdateDraft(clearStartedAt: true));
    expect(cleared.outcome, MangaWriteOutcome.applied);
    expect(cleared.entry!.startedAt, isNull);
    expect(cleared.entry!.finishedAt, campusMoment('2026-01-10', 0));
    expect(requests.map((r) => r.method), ['GET', 'PATCH', 'GET']);
    final first = jsonDecode(requests[1].body) as Map<String, Object?>;
    expect(first, containsPair('start_date', null));
    expect(first.keys, isNot(contains('finish_date')));
    final second = await push(MangaTrackerUpdateDraft(
      startedAt: DateTime.utc(2026, 1, 4, 18),
      clearFinishedAt: true,
    ));
    expect(second.entry!.startedAt, campusMoment('2026-01-05', 0));
    expect(second.entry!.finishedAt, isNull);
    expect(jsonDecode(requests[1].body), containsPair('finish_date', null));
    expect(jsonDecode(requests[1].body)['start_date'], '2026-01-05');
    await finishChapter();
    requests.clear();
    expect(await workspace.flushTrackerIntents(), 1);
    expect(requests.map((r) => r.method), ['GET', 'PATCH']);
    expect(jsonDecode(requests.last.body), {'progress_chapter': 12.5});
  });

  test('MangaBaka 回读逐项核对私密、评分与状态，不能仅凭日期和章号报成功', () async {
    await bind(_baka);
    final data = <String, Object?>{
      'id': 19, 'series_id': 11, 'progress_chapter': 3, 'state': 'reading', 'is_private': false, 'rating': 70,
    };
    requests.clear();
    intercept = (req) {
      if (req.method == 'GET') return _json({'data': data});
      final sent = jsonDecode(req.body) as Map<String, Object?>;
      expect(sent['is_private'], isTrue);
      data['start_date'] = sent['start_date'];
      return http.Response('', 204);
    };
    final result = await workspace.syncTrackerEntry(mangaId, _baka, push: true, draft: MangaTrackerUpdateDraft(
      startedAt: campusMoment('2026-01-02', 0), private: true, status: 1, score: 80,
    ));
    expect(result.message, contains('私密'));
    expect(result.outcome, MangaWriteOutcome.unknown);
    // 旧版确认不能绕过新版写前保存的字段核对。
    expect((await workspace.trackerEntries(mangaId)).single.legacyManualVerify, isFalse);
    await expectLater(
      workspace.syncTrackerEntry(mangaId, _baka, draft: const MangaTrackerUpdateDraft(confirmedLegacyMediaId: 11)),
      throwsA(isA<MangaRemoteException>().having((e) => e.code, 'code', MangaErrorCode.conflict)),
    );
    expect((await workspace.trackerEntries(mangaId)).single.syncState, MangaTrackerSyncState.unknown);
    Future<MangaWriteOutcome> pull() async => (await workspace.syncTrackerEntry(mangaId, _baka)).outcome;
    data['is_private'] = true;
    expect(await pull(), MangaWriteOutcome.unknown);
    data['rating'] = 80;
    data['state'] = 'completed';
    expect(await pull(), MangaWriteOutcome.unknown);
    data['state'] = 'reading';
    expect(await pull(), MangaWriteOutcome.applied);
    expect(requests.where((r) => r.method == 'PATCH'), hasLength(1));
  });

  test('MangaBaka 清空后先核对远端，回读限流时不报告失败也不重放', () async {
    await bind(_baka);
    var written = false;
    intercept = (r) {
      if (r.method == 'PATCH') {
        written = true;
        return http.Response('', 204);
      }
      if (written && requests.length == 3) return http.Response('', 429);
      return _json({'data': {
        'id': 19, 'series_id': 11, 'progress_chapter': 3, 'state': 'reading',
        'start_date': written ? null : '2026-01-03',
      }});
    };
    requests.clear();
    Future<MangaTrackerSyncOutcome> clear() => workspace.syncTrackerEntry(
      mangaId,
      _baka,
      draft: const MangaTrackerUpdateDraft(clearStartedAt: true),
      push: true,
    );
    expect((await clear()).outcome, MangaWriteOutcome.unknown);
    expect((await workspace.trackerEntries(mangaId)).single.syncState, MangaTrackerSyncState.unknown);
    now = now.add(const Duration(minutes: 2));
    expect((await clear()).outcome, MangaWriteOutcome.applied);
    expect(requests.map((r) => r.method), ['GET', 'PATCH', 'GET', 'GET']);
  });

  test('MangaBaka 个人令牌验证只发给新域名，按稳定编号识别账号', () async {
    for (final key in ['id', 'user_id', 'sub', 'username']) {
      intercept = (_) => _json({'data': {key: 'sample-id', 'display_name': '账号乙'}});
      final account = await workspace.connectTrackerToken(_baka, _access);
      expect(account.accountId, 'sample-id');
      expect(account.displayName, '账号乙');
      expect(requests.last.url.toString(), 'https://api.mangabaka.org/v1/my/profile');
      expect(requests.last.headers['x-api-key'], _access);
      expect(requests.last.headers['authorization'], isNull);
    }
    intercept = (_) => _json({'data': {'picture': 'sample'}});
    await expectLater(workspace.connectTrackerToken(_baka, _access), throwsA(isA<MangaRemoteException>()));
    expect((await workspace.trackerAccounts()).single.accountId, 'sample-id');
  });

  for (final provider in [_bgm, _baka]) {
    final bgm = provider == _bgm;
    final me = bgm ? 'https://api.bgm.tv/v0/me' : 'https://api.mangabaka.org/v1/my/profile';
    final auth = bgm ? 'https://bgm.tv/oauth/authorize' : 'https://mangabaka.org/auth/oauth2/authorize';
    final token = bgm ? 'https://bgm.tv/oauth/access_token' : 'https://mangabaka.org/auth/oauth2/token';
    final redirect = 'superxd-manga://oauth/${bgm ? 'bangumi' : 'mangabaka'}';
    Future<MangaTrackerOAuthChallenge> begin() => workspace.beginTrackerOAuth(provider, clientId: 'superxd-test');
    group(provider.displayName, () {
      test('拒绝错主机、缺失或重复参数、状态不符、过期与重放', () async {
        await expectLater(
          workspace.beginTrackerOAuth(
            provider,
            clientId: 'test',
            redirectUri: Uri.parse('https://example.invalid/callback'),
          ),
          throwsA(isA<MangaRemoteException>()),
        );
        for (final bad in <Uri Function(Uri)>[
          (u) => u.replace(host: 'other'),
          (u) => u.replace(path: '/other'),
          (u) => u.replace(query: 'code=test'),
          (u) => u.replace(query: 'code=test&state=wrong'),
          (u) => u.replace(query: '${u.query}&state=${u.queryParameters['state']}'),
          (u) => u.replace(query: '${u.query}&code=extra'),
          (u) => u.replace(fragment: 'token'),
        ]) {
          final uri = callback(await begin());
          await expectLater(workspace.completeTrackerOAuth(provider, bad(uri)), throwsA(isA<MangaRemoteException>()));
          await expectLater(workspace.completeTrackerOAuth(provider, uri), throwsA(isA<MangaRemoteException>()));
        }
        final challenge = await begin();
        now = challenge.expiresAt;
        await expectLater(
          workspace.completeTrackerOAuth(provider, callback(challenge)),
          throwsA(isA<MangaRemoteException>()),
        );
        expect(requests, isEmpty);
        expect(values, isEmpty);
      });

      test('浏览器授权 S256，单次交换后验证身份，再存令牌，日志只记固定路径', () async {
        final challenge = await begin();
        expect(launches.single, challenge.authorizationUrl);
        expect(launches.single.toString().split('?').first, auth);
        expect(challenge.redirectUri.toString(), redirect);
        final query = launches.single.queryParameters;
        expect(query['response_type'], 'code');
        expect(query['code_challenge_method'], 'S256');
        expect(query['state'], challenge.state);
        expect(base64Url.decode(base64Url.normalize(challenge.state)), hasLength(32));
        expect(await vault.list(), isEmpty);
        expect(values.keys.single, 'oauth.${provider.syncId}');
        expect(values.values.single, isNot(contains(challenge.state)));
        final uri = callback(challenge);
        final summary = await workspace.completeTrackerOAuth(provider, uri);
        expect(summary.authMode, MangaTrackerAuthMode.oauth2);
        expect(summary.expiresAt, now.add(const Duration(hours: 1)));
        expect(requests.map((r) => r.url.toString()), [token, me]);
        final fields = requests.first.bodyFields;
        expect(fields['client_secret'], isNull);
        expect(fields['redirect_uri'], redirect);
        expect(fields['code'], _code);
        final verifier = fields['code_verifier']!;
        expect(verifier, isNot(challenge.state));
        expect(
          base64UrlEncode(sha256.convert(ascii.encode(verifier)).bytes).replaceAll('=', ''),
          query['code_challenge'],
        );
        await expectLater(workspace.completeTrackerOAuth(provider, uri), throwsA(isA<MangaRemoteException>()));
        expect(requests, hasLength(2));
        expect((await vault.read(provider))!.refreshToken, 'synthetic-refresh');
        for (final secret in [challenge.state, verifier, _code, 'code_verifier']) {
          expect(values.values.single, isNot(contains(secret)));
          expect(logs.join(), isNot(contains(secret)));
        }
        expect(logs.join(), contains('/manga/tracker/auth'));
        expect(logs.join(), isNot(contains('synthetic-oauth')));
      });

      test('拒绝重定向和包含令牌的账号元数据，验证失败不写入凭据', () async {
        intercept = (r) => http.Response('', 302, headers: {'location': 'https://example.invalid/me'});
        await expectLater(workspace.connectTrackerToken(provider, _access), throwsA(isA<MangaRemoteException>()));
        expect(requests, hasLength(1));
        expect(requests.single.followRedirects, isFalse);
        intercept = (r) =>
            r.url.toString() == me ? _json({'id': 321, 'username': 'reader', 'nickname': 'synthetic-refresh'}) : null;
        final challenge = await begin();
        await expectLater(
          workspace.completeTrackerOAuth(provider, callback(challenge)),
          throwsA(isA<MangaRemoteException>()),
        );
        expect(values, isEmpty);
        expect(logs.join(), isNot(contains('synthetic-refresh')));
      });

      test('并发 401 只轮换一次，用新令牌重新验证账号', () async {
        final challenge = await begin();
        await workspace.completeTrackerOAuth(provider, callback(challenge));
        var rotations = 0;
        intercept = (r) async {
          if (r.url.toString() == token) {
            rotations++;
            await Future<void>.delayed(const Duration(milliseconds: 10));
            return _json({'access_token': 'renewed', 'refresh_token': 'next-refresh', 'expires_in': 3600});
          }
          if (r.headers['authorization'] == 'Bearer synthetic-oauth') return http.Response('', 401);
          return null;
        };
        await Future.wait([for (var i = 0; i < 6; i++) workspace.searchTracker(provider, '书名')]);
        expect(rotations, 1);
        expect(requests.last.headers['authorization'], 'Bearer renewed');
        expect((await vault.read(provider))!.refreshToken, 'next-refresh');
      });

      test('仅本机允许主动验证个人令牌，失败不写入，429 冷却期间不再访问', () async {
        policy.mode = NetworkMode.local;
        intercept = (_) => http.Response('', 401);
        await expectLater(workspace.connectTrackerToken(provider, _access), throwsA(isA<MangaRemoteException>()));
        expect(values, isEmpty);
        intercept = (_) => null;
        final summary = await workspace.connectTrackerToken(provider, _access);
        expect(summary.authMode, MangaTrackerAuthMode.personalToken);
        expect(requests.last.url.toString(), me);
        expect(requests.last.headers['authorization'], bgm ? 'Bearer $_access' : isNull);
        expect(requests.last.headers['x-api-key'], bgm ? isNull : _access);
        expect(requests.last.headers['user-agent'], 'SuperXD/2.0 (https://github.com/huverse/SuperXD)');
        intercept = (_) => http.Response('', 429, headers: {bgm ? 'Retry-After' : 'retry-after': '20'});
        for (var i = 0; i < 2; i++) {
          await expectLater(
            workspace.searchTracker(provider, '书名'),
            throwsA(isA<MangaRemoteException>().having((e) => e.code, 'code', MangaErrorCode.rateLimited)),
          );
        }
        expect(requests, hasLength(3));
        now = now.add(const Duration(seconds: 21));
        intercept = (_) => http.Response('', 401);
        await expectLater(workspace.searchTracker(provider, '书名'), throwsA(isA<MangaRemoteException>()));
        expect((await workspace.trackerAccounts()).single.needsReauth, isTrue);
      });

      test('手动搜索和绑定不建远端记录，明确推送保留本地小数，解绑不访问网络', () async {
        policy.mode = NetworkMode.local;
        await bind(provider);
        requests.clear();
        await workspace.syncTrackerEntry(mangaId, provider);
        expect(requests.map((r) => r.method), ['GET']);
        if (!bgm) {
          Map<String, Object?>? saved;
          intercept = (req) {
            if (req.method == 'POST') saved = jsonDecode(req.body) as Map<String, Object?>;
            if (req.method == 'GET' && saved != null) return _json({'data': saved});
            return null;
          };
        }
        final result = await workspace.syncTrackerEntry(
          mangaId,
          provider,
          push: true,
          draft: MangaTrackerUpdateDraft(
            status: bgm ? 3 : 1,
            lastChapterRead: 12.5,
            score: bgm ? 8 : 80,
            private: true,
            startedAt: bgm ? null : DateTime.utc(2026, 1, 2),
            finishedAt: bgm ? null : DateTime.utc(2026, 1, 4),
          ),
        );
        expect(result.outcome, MangaWriteOutcome.applied);
        expect(result.entry!.lastChapterRead, 12.5);
        final req = requests.singleWhere((r) => r.method == 'POST');
        expect(req.method, 'POST');
        final body = jsonDecode(req.body) as Map<String, Object?>;
        if (bgm) {
          expect(body, containsPair('ep_status', 12));
          expect(body['rate'], 8);
          expect(body['private'], isTrue);
          expect(body['type'], 3);
        } else {
          for (final request in requests) {
            expect(request.url.host, 'api.mangabaka.org');
            expect(request.headers['x-api-key'], _access);
            expect(request.headers['authorization'], isNull);
          }
          expect(body['progress_chapter'], 12.5);
          expect(body['rating'], 80);
          expect(body['is_private'], isTrue);
          expect(body['start_date'], '2026-01-02');
          expect(body['finish_date'], '2026-01-04');
        }
        expect((await workspace.trackerEntries(mangaId)).single.lastChapterRead, 12.5);
        expect(logs.join(), isNot(contains(_access)));
        expect(logs.join(), contains('/manga/tracker/api'));
        requests.clear();
        await workspace.unlinkTracker(mangaId, provider);
        expect(await workspace.trackerEntries(mangaId), isEmpty);
        expect(requests, isEmpty);
      });

      test('追踪被禁时不自动推送，仅本机仍核对远端，无记录等手动推送', () async {
        await bind(provider);
        await finishChapter();
        requests.clear();
        policy.denied = NetworkService.mangaTracker;
        await workspace.flushTrackerIntents();
        expect(requests, isEmpty);
        policy
          ..denied = null
          ..mode = NetworkMode.local;
        await workspace.flushTrackerIntents();
        expect(requests.map((r) => r.method), ['GET']);
        expect((await workspace.trackerEntries(mangaId)).single.syncState, MangaTrackerSyncState.failed);
        await workspace.flushTrackerIntents();
        expect(requests, hasLength(1));
      });

      test('自动上报先核对，远端领先时不回退', () async {
        await bind(provider);
        await finishChapter();
        requests.clear();
        intercept = (r) => _json(
          bgm
              ? {'type': 3, 'ep_status': 18}
              : {
                  'data': {'id': 19, 'series_id': 11, 'progress_chapter': 18, 'state': 'reading'},
                },
        );
        await workspace.flushTrackerIntents();
        expect(requests.map((r) => r.method), ['GET']);
        expect((await workspace.trackerEntries(mangaId)).single.lastChapterRead, 18);
      });

      test('手动推送不确定，回读确认未建立后允许重新编辑，不再自动写入', () async {
        await bind(provider);
        requests.clear();
        intercept = (r) => r.method == 'GET' ? http.Response('', 404) : http.Response('', 503);
        final outcome = await workspace.syncTrackerEntry(
          mangaId,
          provider,
          push: true,
          draft: const MangaTrackerUpdateDraft(lastChapterRead: 10),
        );
        expect(outcome.outcome, MangaWriteOutcome.unknown);
        expect((await workspace.trackerEntries(mangaId)).single.syncState, MangaTrackerSyncState.unknown);
        expect((await workspace.syncTrackerEntry(mangaId, provider)).outcome, MangaWriteOutcome.rejected);
        expect((await workspace.trackerEntries(mangaId)).single.syncState, MangaTrackerSyncState.failed);
        expect(requests.map((r) => r.method), ['GET', 'POST', 'GET']);
      });

      test('明确调低手动进度会替换旧自动意向，刷新不会恢复旧目标', () async {
        await bind(provider);
        await finishChapter();
        requests.clear();
        final outcome = await workspace.syncTrackerEntry(
          mangaId,
          provider,
          push: true,
          draft: const MangaTrackerUpdateDraft(lastChapterRead: 2),
        );
        expect(outcome.outcome, MangaWriteOutcome.applied);
        expect(outcome.entry!.syncState, MangaTrackerSyncState.synced);
        expect(outcome.entry!.lastChapterRead, 2);
        await workspace.flushTrackerIntents();
        expect(requests.map((r) => r.method), ['GET', 'POST']);
      });

      test('切断授权中止未完成请求，迟到的响应不能写回令牌', () async {
        final delayed = Completer<http.Response>();
        final sent = Completer<void>();
        intercept = (_) {
          sent.complete();
          return delayed.future;
        };
        final call = expectLater(
          workspace.connectTrackerToken(provider, _access),
          throwsA(isA<MangaRemoteException>()),
        );
        await sent.future;
        await workspace.disconnectTracker(provider).timeout(const Duration(seconds: 2));
        await call;
        delayed.complete(_json({'id': 5, 'username': 'reader'}));
        await pumpEventQueue();
        expect(await workspace.trackerAccounts(), isEmpty);
      });

      test('写入超时后先读远端核实，不重放已生效写入', () async {
        await bind(provider);
        await finishChapter();
        requests.clear();
        num remote = 3;
        intercept = (r) {
          if (r.method == 'GET') {
            return _json(
              bgm
                  ? {'type': 3, 'ep_status': remote}
                  : {
                      'data': {'id': 19, 'series_id': 11, 'progress_chapter': remote, 'state': 'reading'},
                    },
            );
          }
          remote = bgm ? 12 : 12.5;
          throw TimeoutException('synthetic');
        };
        await workspace.flushTrackerIntents();
        expect(requests.map((r) => r.method), ['GET', 'PATCH']);
        expect(jsonDecode(requests.last.body), bgm ? {'ep_status': 12} : {'progress_chapter': 12.5});
        expect((await workspace.trackerEntries(mangaId)).single.syncState, MangaTrackerSyncState.unknown);
        await workspace.flushTrackerIntents();
        expect(requests.last.method, 'GET');
        expect(requests, hasLength(3));
        final entry = (await workspace.trackerEntries(mangaId)).single;
        expect(entry.syncState, MangaTrackerSyncState.synced);
        expect(entry.lastChapterRead, 12.5);
      });
    });
  }

  test('命名空间按服务隔离，损坏拒读且原值保留，清除回收授权、快照和私有文件', () async {
    await workspace.connectTrackerToken(_bgm, _access);
    await workspace.connectTrackerToken(_baka, 'synthetic-baka-token');
    expect(values, hasLength(2));
    await workspace.disconnectTracker(_baka);
    expect(await vault.read(_baka), isNull);
    await workspace.saveMaintenancePreferences(const MangaMaintenancePreferences(autoBackup: true));
    final backup = await workspace.createAutoBackupNow();
    final raw = await File('${base.path}/autobackup/${backup.fileName}').readAsBytes();
    expect(latin1.decode(gzip.decode(raw)), isNot(contains(_access)));
    final key = values.keys.single;
    values[key] = '{damaged';
    await expectLater(
      vault.read(_bgm),
      throwsA(isA<MangaRemoteException>().having((e) => e.code, 'code', MangaErrorCode.corrupt)),
    );
    expect(values[key], '{damaged');
    await workspace.clearData();
    expect(values, isEmpty);
    expect(await File('${base.path}/maintenance_schedule.json').exists(), isFalse);
    expect(await Directory('${base.path}/autobackup').exists(), isFalse);
    expect(await File('${base.path}/manga.db').exists(), isFalse);
  });
}
