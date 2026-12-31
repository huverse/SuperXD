import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import 'package:superxd/domain/campus_clock.dart';
import 'package:superxd/domain/manga_maintenance_models.dart';
import 'package:superxd/domain/manga_backup.dart';
import 'package:superxd/domain/manga_library_models.dart';
import 'package:superxd/domain/manga_models.dart';
import 'package:superxd/domain/manga_ports.dart';
import 'package:superxd/domain/manga_reader_models.dart';
import 'package:superxd/domain/manga_remote_models.dart';
import 'package:superxd/domain/manga_tracker_models.dart';
import 'package:superxd/domain/manga_workspace_port.dart';
import 'package:superxd/domain/network_policy.dart';
import 'package:superxd/gateway/manga/manga_gateway_workspace.dart';
import 'package:superxd/local/manga_remote_vault.dart';
import 'package:superxd/local/manga_tachibk_codec.dart';
import 'package:superxd/local/manga_tracker_vault.dart';

class _Network implements NetworkPolicy {
  NetworkMode mode = NetworkMode.online;
  NetworkService? denied;
  @override
  bool allows(NetworkService service) => service != denied && networkModeAllows(mode, service);
}

http.Response _json(Object value) => http.Response.bytes(utf8.encode(jsonEncode(value)), 200);
const _ani = MangaTrackerProvider.aniList;
const _mal = MangaTrackerProvider.myAnimeList;
const _shiki = MangaTrackerProvider.shikimori;
const _updates = MangaTrackerProvider.mangaUpdates;
const _token = 'synthetic-personal';
const _reader = {'id': 33, 'name': '样例'};

void main() {
  setUpAll(() {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
  });

  late MangaWorkspacePort workspace;
  late Directory base;
  late _Network policy;
  late List<http.Request> requests;
  late http.Response Function(http.Request) handle;
  late MemoryMangaTrackerVault trackerVault;

  Future<void> openWorkspace() async {
    workspace = await openMangaGatewayWorkspace(
      base,
      network: policy,
      vault: MemoryMangaRemoteVault(),
      trackerVault: trackerVault,
      client: MockClient((request) async {
        requests.add(request);
        return handle(request);
      }),
    );
    addTearDown(workspace.close);
  }

  setUp(() async {
    base = await Directory.systemTemp.createTemp('manga-m6-track-');
    addTearDown(() async {
      if (await base.exists()) await base.delete(recursive: true);
    });
    policy = _Network();
    requests = [];
    handle = (_) => http.Response('', 500);
    trackerVault = MemoryMangaTrackerVault();
    await openWorkspace();
  });

  http.Response direct(http.Request req, {int? progress, Map<String, Object?>? dates}) {
    switch (req.url.path) {
      case '/v1/oauth2/token':
      case '/api/v2/oauth/token':
      case '/oauth/token':
        return _json({'access_token': _token, 'expires_in': 3600});
      case '/v2/users/@me':
      case '/api/users/whoami':
        return _json(_reader);
      case '/v1/account/profile':
        return _json({'user_id': 33, 'username': '样例'});
      case '/v2/manga':
        return _json({
          'data': [
            {
              'node': {'id': 7, 'title': '书目'},
            },
          ],
        });
      case '/api/mangas':
        return _json([
          {'id': 7, 'name': '书目'},
        ]);
      case '/v1/series/search':
        return _json({
          'results': [
            {
              'record': {'series_id': 7, 'title': '书目'},
            },
          ],
        });
      case '/v2/manga/7':
        return _json({
          'id': 7,
          'my_list_status': progress == null
              ? null
              : {'status': 'reading', 'num_chapters_read': progress, ...?dates, if (dates == null) 'start_date': '2026-01-02'},
        });
      case '/api/v2/user_rates':
        if (req.method != 'GET') return _json({'id': 8});
        return _json([
          if (progress != null)
            {
              'id': 8,
              'user_id': 33,
              'target_id': 7,
              'target_type': 'Manga',
              'status': 'watching',
              'chapters': progress,
            },
        ]);
      case '/v1/lists/series/7':
        if (progress == null) return http.Response('', 404);
        return _json({
          'series': {'id': 7},
          'status': {'chapter': progress},
          'list_id': 0,
        });
      case '/v1/lists/series':
      case '/v1/lists/series/update':
      case '/v2/manga/7/my_list_status':
      case '/api/v2/user_rates/8':
        return http.Response('', 204);
    }
    if (req.url.host == 'graphql.anilist.co') {
      final body = jsonDecode(req.body) as Map<String, Object?>;
      final query = body['query'] as String;
      if (query.contains('Viewer')) {
        return _json({
          'data': {'Viewer': _reader},
        });
      }
      if (query.contains('Page')) {
        return _json({
          'data': {
            'Page': {
              'media': [
                {
                  'id': 7,
                  'title': {'romaji': '书目'},
                },
              ],
            },
          },
        });
      }
      if (query.contains('SaveMediaListEntry')) {
        return _json({
          'data': {
            'SaveMediaListEntry': {'id': 8},
          },
        });
      }
      if (query.contains('MediaList')) {
        return _json({
          'data': {
            'MediaList': progress == null
                ? null
                : {
                    'id': 8,
                    'userId': 33,
                    'mediaId': 7,
                    'progress': progress,
                    'status': 'CURRENT',
                    ...?dates,
                    if (dates == null) 'startedAt': {'year': 2026, 'month': 1, 'day': 2},
                  },
          },
        });
      }
    }
    return http.Response('', 500);
  }

  test('MangaBaka 仅按两代作品域名识别旧地址，恢复展示用新域名，重新导出保留原始字段', () async {
    const old = 'https://mangabaka.dev/manhwa/42/Example';
    expect(mangaBakaMediaId('https://mangabaka.org/42'), 42);
    expect(mangaBakaMediaId('https://mangabaka.dev/42/'), 42);
    for (final link in ['http://mangabaka.dev/42', 'https://a@mangabaka.dev/42', 'https://mangabaka.dev.invalid/42',
      'https://api.mangabaka.org/42', 'https://mangabaka.org/0', 'https://mangabaka.org/other/abc']) {
      expect(mangaBakaMediaId(link), isNull);
    }
    const codec = MangaTachibkCodec();
    final file = File('${base.path}/sample.tachibk');
    await codec.encode(Backup(backupManga: [
      BackupManga(source: const MihonSourceId(72), url: '/sample', title: '样例', tracking: const [
        BackupTracking(syncId: 11, libraryId: 76, trackingUrl: old, title: '作品甲', status: 1),
      ]),
    ])).pipe(file.openWrite());
    final plan = await workspace.inspectBackup(file);
    await workspace.restoreBackup(plan);
    await workspace.discardBackup(plan);
    final entry = (await workspace.trackerEntries((await workspace.library()).single.id)).single;
    expect(entry.mediaId, 42);
    expect(entry.trackingUrl, 'https://mangabaka.org/42');
    expect(requests, isEmpty);
    final exported = await workspace.exportBackup(const MangaExportOptions());
    final books = <BackupManga>[];
    await codec.decode(exported.openRead(), onManga: books.add);
    final track = books.single.tracking.single;
    expect(track.trackingUrl, old);
    expect(track.effectiveMediaId, 0);
    expect(track.libraryId, 76);
  });

  for (final provider in [_ani, _mal]) {
    test('${provider.displayName} 进度单独推送、起止日期各自修改、清空后核对，丢失回执不重写', () async {
      final ani = provider == _ani;
      final start = ani ? 'startedAt' : 'start_date';
      final finish = ani ? 'completedAt' : 'finish_date';
      Object day(int n) => ani ? {'year': 2026, 'month': 1, 'day': n} : '2026-01-0$n';
      final empty = ani ? const <String, int>{} : '';
      final dates = <String, Object?>{start: day(1), finish: day(8)};
      final writes = <Map<String, Object?>>[];
      var reads = 0;
      var skipDateWrite = false;
      handle = (req) {
        if (ani ? req.body.contains('mutation SaveMediaListEntry') : req.method == 'PUT') {
          final fields = ani ? jsonDecode(req.body)['variables'] as Map<String, Object?> : req.bodyFields;
          writes.add(fields);
          if (!skipDateWrite) {
            for (final key in [start, finish]) {
              if (!fields.containsKey(key)) continue;
              final value = fields[key];
              if (value is Map<String, Object?> && value.isEmpty) {
                dates[key] = const <String, int?>{'year': null, 'month': null, 'day': null};
              } else if (value == '') {
                expect(req.body, contains('$key='));
                dates.remove(key);
              } else {
                dates[key] = value;
              }
            }
          }
        }
        if (ani ? req.body.contains('query Entry') : req.url.path == '/v2/manga/7') {
          reads++;
          if (!ani) expect(req.url.queryParameters['fields'], contains('my_list_status{start_date,finish_date}'));
        }
        return direct(req, progress: 3, dates: dates);
      };
      final dir = await Directory('${base.path}/local/书名/第3话').create(recursive: true);
      await File('test/fixtures/manga_native/page.png').copy('${dir.path}/1.png');
      await workspace.scanLocal();
      final book = (await workspace.library()).single.id;
      await workspace.connectTrackerToken(provider, _token);
      await workspace.bindTracker(book, (await workspace.searchTracker(provider, '书目')).single);
      Future<MangaTrackerSyncOutcome> push(MangaTrackerUpdateDraft draft) {
        reads = 0;
        return workspace.syncTrackerEntry(book, provider, draft: draft, push: true);
      }
      if (!ani) dates[start] = '2026-01';
      final keep = await push(const MangaTrackerUpdateDraft(lastChapterRead: 3));
      expect(keep.outcome, MangaWriteOutcome.applied);
      if (!ani) expect(keep.entry!.startedAt, isNull);
      expect(writes.single.keys, isNot(contains(start)));
      expect(writes.single.keys, isNot(contains(finish)));
      expect(reads, 1);
      dates[finish] = day(9);
      final first = await push(const MangaTrackerUpdateDraft(clearStartedAt: true));
      expect(first.outcome, MangaWriteOutcome.applied);
      expect(first.entry!.startedAt, isNull);
      expect(first.entry!.finishedAt, campusMoment('2026-01-09', 0));
      expect(reads, 2);
      expect(writes.last[start], empty);
      expect(writes.last.keys, isNot(contains(finish)));
      final second = await push(MangaTrackerUpdateDraft(
        lastChapterRead: 3.5,
        startedAt: campusMoment('2026-01-04', 0),
        clearFinishedAt: true,
      ));
      expect(second.outcome, MangaWriteOutcome.applied);
      expect(second.entry!.lastChapterRead, 3.5);
      expect(writes.last[ani ? 'progress' : 'num_chapters_read'], ani ? 3 : '3');
      expect(second.entry!.startedAt, campusMoment('2026-01-04', 0));
      expect(second.entry!.finishedAt, isNull);
      expect(writes.last[start], day(4));
      expect(writes.last[finish], empty);
      skipDateWrite = true;
      const clear = MangaTrackerUpdateDraft(clearStartedAt: true);
      expect((await push(clear)).outcome, MangaWriteOutcome.unknown);
      expect(writes, hasLength(4));
      expect((await workspace.trackerEntries(book)).single.syncState, MangaTrackerSyncState.unknown);
      await workspace.saveMaintenancePreferences(const MangaMaintenancePreferences(autoTrack: true, wifiOnly: false));
      Future<MangaTrackerSyncOutcome> pull() => workspace.syncTrackerEntry(book, provider);
      // 完整但与期望不符也不能被普通拉取或后台进度覆盖。
      expect((await pull()).outcome, MangaWriteOutcome.unknown);
      for (final partial in ani ? <Object>[{'year': 2026, 'month': null, 'day': null}, {'year': null}]
          : <Object>['2026', '2026-01']) {
        dates[start] = partial;
        await expectLater(pull(), throwsA(isA<MangaRemoteException>()));
        final priorReads = reads;
        expect(await workspace.flushTrackerIntents(), 0);
        expect(reads, priorReads + 1);
        expect((await workspace.trackerEntries(book)).single.syncState, MangaTrackerSyncState.unknown);
        expect(writes, hasLength(4));
      }
      if (ani) {
        for (final invalid in [
          {'year': 2026, 'month': null, 'day': null},
          {'year': null},
          {'unexpected': 1},
          {'year': '2026', 'month': 1, 'day': 4},
        ]) {
          dates[start] = invalid;
          await expectLater(push(clear), throwsA(isA<MangaRemoteException>()));
          expect((await workspace.trackerEntries(book)).single.syncState, MangaTrackerSyncState.unknown);
          expect(writes, hasLength(4));
        }
        dates[start] = null;
      } else {
        dates.remove(start);
      }
      expect((await push(clear)).outcome, MangaWriteOutcome.applied);
      expect(reads, 1);
      expect(writes, hasLength(4));
      expect((await workspace.trackerEntries(book)).single.startedAt, isNull);
    });
  }

  test('AniList v15 未知推送不能凭章号清除或重发，人工核对后仅推进新增进度', () async {
    var progress = 3;
    handle = (req) => direct(req, progress: progress, dates: {
      'startedAt': {'year': 2026, 'month': 1, 'day': null}, 'private': false,
    });
    final dir = await Directory('${base.path}/local/书名/第6话').create(recursive: true);
    await File('test/fixtures/manga_native/page.png').copy('${dir.path}/1.png');
    await workspace.scanLocal();
    final book = (await workspace.library()).single.id;
    await workspace.connectTrackerToken(_ani, _token);
    await workspace.bindTracker(book, (await workspace.searchTracker(_ani, '书目')).single);
    await workspace.saveMaintenancePreferences(const MangaMaintenancePreferences(autoTrack: true, wifiOnly: false));
    await workspace.close();
    final db = await openDatabase('${base.path}/manga.db');
    try {
      await db.execute('ALTER TABLE manga_track_intent DROP COLUMN verification');
      await db.insert('manga_track_intent', {
        'manga_id': book, 'tracker_id': _ani.syncId, 'target_chapter': 3, 'state': 'unknown', 'updated_at': 1,
      });
      await db.setVersion(15);
    } finally {
      await db.close();
    }
    await openWorkspace();
    requests.clear();
    Future<void> checkUnknown() async {
      final entry = (await workspace.trackerEntries(book)).single;
      expect(entry.syncState, MangaTrackerSyncState.unknown);
      expect(entry.legacyManualVerify, isTrue);
      expect(requests.where((r) => r.body.contains('SaveMediaListEntry')), isEmpty);
    }
    await checkUnknown();
    expect((await workspace.syncTrackerEntry(book, _ani)).outcome, MangaWriteOutcome.unknown);
    await checkUnknown();
    expect(await workspace.flushTrackerIntents(), 0);
    await checkUnknown();
    await expectLater(
      workspace.syncTrackerEntry(book, _ani, draft: const MangaTrackerUpdateDraft(confirmedLegacyMediaId: 8)),
      throwsA(isA<MangaRemoteException>().having((e) => e.code, 'code', MangaErrorCode.conflict)),
    );
    await checkUnknown();
    progress = 4;
    expect((await workspace.syncTrackerEntry(book, _ani)).outcome, MangaWriteOutcome.unknown);
    await checkUnknown();

    final chapter = (await workspace.chapters(book)).single.id;
    final session = await workspace.openChapter(chapter);
    addTearDown(() async => session.onClose?.call());
    await workspace.commitReadingProgress(MangaReaderProgressCommit(
      chapterId: chapter,
      anchor: MangaChapterAnchor(pageIndex: 0, revision: session.revision, sequence: 1),
      readAt: DateTime.utc(2026, 1, 7).millisecondsSinceEpoch,
      readDuration: 1000,
      completed: true,
    ));
    expect(await workspace.flushTrackerIntents(), 0);
    await checkUnknown();
    final result = await workspace.syncTrackerEntry(book, _ani, draft: const MangaTrackerUpdateDraft(
      confirmedLegacyMediaId: 7,
    ));
    expect(result.outcome, MangaWriteOutcome.applied);
    expect(result.message, '已核对');
    expect(result.entry!.legacyManualVerify, isFalse);
    expect(result.entry!.syncState, MangaTrackerSyncState.pending);
    expect(result.entry!.lastChapterRead, 4);
    expect(requests.where((r) => r.body.contains('SaveMediaListEntry')), isEmpty);
    expect(await workspace.flushTrackerIntents(), 1);
    final write = requests.singleWhere((r) => r.body.contains('SaveMediaListEntry'));
    expect(jsonDecode(write.body)['variables'], {'id': 8, 'mediaId': 7, 'progress': 6});
    expect((await workspace.trackerEntries(book)).single.syncState, MangaTrackerSyncState.synced);
  });

  test('AniList 日期生效而私密未生效，普通拉取和维护均只核对，不重发', () async {
    final values = <String, Object?>{'startedAt': null, 'private': false, 'score': 80};
    var writes = 0;
    var missing = false;
    handle = (req) {
      if (req.body.contains('mutation SaveMediaListEntry')) {
        writes++;
        final fields = jsonDecode(req.body)['variables'] as Map<String, Object?>;
        expect(fields['private'], isTrue);
        values['startedAt'] = fields['startedAt'];
      }
      return direct(req, progress: missing ? null : 3, dates: values);
    };
    final dir = await Directory('${base.path}/local/书名/第3话').create(recursive: true);
    await File('test/fixtures/manga_native/page.png').copy('${dir.path}/1.png');
    await workspace.scanLocal();
    final book = (await workspace.library()).single.id;
    await workspace.connectTrackerToken(_ani, _token);
    await workspace.bindTracker(book, (await workspace.searchTracker(_ani, '书目')).single);
    await workspace.saveMaintenancePreferences(const MangaMaintenancePreferences(autoTrack: true, wifiOnly: false));
    final result = await workspace.syncTrackerEntry(book, _ani, push: true, draft: MangaTrackerUpdateDraft(
      startedAt: campusMoment('2026-01-04', 0), private: true, score: 80,
    ));
    expect(result.outcome, MangaWriteOutcome.unknown);
    expect(result.message, contains('私密'));
    expect((await workspace.syncTrackerEntry(book, _ani)).outcome, MangaWriteOutcome.unknown);
    expect(await workspace.flushTrackerIntents(), 0);
    expect((await workspace.trackerEntries(book)).single.syncState, MangaTrackerSyncState.unknown);
    missing = true;
    expect((await workspace.syncTrackerEntry(book, _ani)).outcome, MangaWriteOutcome.unknown);
    expect((await workspace.trackerEntries(book)).single.syncState, MangaTrackerSyncState.unknown);
    missing = false;
    values['private'] = true;
    expect(await workspace.flushTrackerIntents(), 1);
    expect((await workspace.trackerEntries(book)).single.private, isTrue);
    expect(writes, 1);
  });

  for (final (provider, host, auth) in [
    (_ani, 'graphql.anilist.co', 'https://anilist.co/api/v2/oauth/authorize'),
    (_mal, 'api.myanimelist.net', 'https://myanimelist.net/v1/oauth2/authorize'),
    (_shiki, 'shikimori.one', 'https://shikimori.one/oauth/authorize'),
    (_updates, 'api.mangaupdates.com', ''),
  ]) {
    test('${provider.displayName} 自动上报只发送进度与必要标识，不改写状态和日期', () async {
      handle = (req) => direct(req, progress: 2);
      final dir = await Directory('${base.path}/local/书名/第6话').create(recursive: true);
      await File('test/fixtures/manga_native/page.png').copy('${dir.path}/1.png');
      await workspace.scanLocal();
      final book = (await workspace.library()).single.id;
      await workspace.connectTrackerToken(provider, _token);
      await workspace.bindTracker(book, (await workspace.searchTracker(provider, '书目')).single);
      await workspace.saveMaintenancePreferences(const MangaMaintenancePreferences(autoTrack: true, wifiOnly: false));
      final chapter = (await workspace.chapters(book)).single.id;
      final session = await workspace.openChapter(chapter);
      addTearDown(() async => session.onClose?.call());
      await workspace.commitReadingProgress(
        MangaReaderProgressCommit(
          chapterId: chapter,
          anchor: MangaChapterAnchor(pageIndex: 0, revision: session.revision, sequence: 1),
          readAt: DateTime.utc(2026, 1, 7).millisecondsSinceEpoch,
          readDuration: 1000,
          completed: true,
        ),
      );
      requests.clear();
      expect(await workspace.flushTrackerIntents(), 1);
      expect(requests, hasLength(2));
      final write = requests.last;
      switch (provider) {
        case _ani:
          expect(jsonDecode(write.body)['variables'], {'id': 8, 'mediaId': 7, 'progress': 6});
        case _mal:
          expect(write.bodyFields, {'num_chapters_read': '6'});
        case _shiki:
          expect(jsonDecode(write.body), {'user_rate': {'chapters': 6}});
        case _updates:
          expect(jsonDecode(write.body), [
            {'series': {'id': 7}, 'status': {'chapter': 6}},
          ]);
        default:
          fail('测试服务无效');
      }
    });

    test('${provider.displayName} 授权挑战单用、验证后持久化、无密钥交换', () async {
      handle = direct;
      Future<MangaTrackerOAuthChallenge> begin() => workspace.beginTrackerOAuth(provider, clientId: 'client-id');
      if (provider == _updates) {
        await expectLater(begin(), throwsA(isA<MangaRemoteException>()));
        expect(requests, isEmpty);
        return;
      }
      final challenge = await begin();
      expect(challenge.authorizationUrl.toString().split('?').first, auth);
      final query = challenge.authorizationUrl.queryParameters;
      final plain = provider == _mal;
      expect(query['code_challenge_method'], plain ? 'plain' : 'S256');
      final uri = challenge.redirectUri.replace(queryParameters: {'state': challenge.state, 'code': 'sample-code'});
      expect((await workspace.completeTrackerOAuth(provider, uri)).accountId, '33');
      final fields = requests.first.bodyFields;
      final verifier = fields['code_verifier']!;
      expect(verifier.length, inInclusiveRange(43, 128));
      expect(fields.containsKey('client_secret'), isFalse);
      expect(
        query['code_challenge'],
        plain ? verifier : base64UrlEncode(sha256.convert(ascii.encode(verifier)).bytes).replaceAll('=', ''),
      );
      expect((await workspace.trackerAccounts()).single.provider, provider);
      await expectLater(workspace.completeTrackerOAuth(provider, uri), throwsA(isA<MangaRemoteException>()));
      expect(requests, hasLength(2));
    });

    test('${provider.displayName} 个人令牌、搜索、绑定、读写、自动不回退、失败待核对', () async {
      await expectLater(workspace.connectTrackerToken(provider, _token), throwsA(isA<MangaRemoteException>()));
      expect(await workspace.trackerAccounts(), isEmpty);
      handle = (_) => _json({
        'content': [
          {'id': '6', 'name': '第6话', 'number': 6},
        ],
        'last': true,
      });
      await workspace.saveRemoteServer(
        MangaRemoteServerConfig(
          instanceId: 'books',
          kind: MangaRemoteKind.komga,
          displayName: '书库',
          origin: Uri.https('books.example.org'),
        ),
      );
      final id = await workspace.syncRemoteManga('books', const MangaRemoteMangaItem(id: '1', title: '书目'));
      requests.clear();
      handle = direct;
      expect((await workspace.connectTrackerToken(provider, _token)).accountId, '33');
      final item = (await workspace.searchTracker(provider, '书目')).single;
      expect(item.title, '书目');
      expect(item.mediaId, 7);
      await workspace.bindTracker(id, item);
      Future<MangaTrackerSyncOutcome> push() => workspace.syncTrackerEntry(
        id,
        provider,
        push: true,
        draft: const MangaTrackerUpdateDraft(lastChapterRead: 3.5),
      );
      expect((await push()).outcome, MangaWriteOutcome.applied);
      final create = requests.last;
      expect(requests.every((r) => r.url.host == host && r.url.scheme == 'https' && !r.followRedirects), isTrue);
      expect(requests.every((r) => r.headers['authorization'] == 'Bearer $_token'), isTrue);
      handle = (req) => direct(req, progress: 2);
      final pulled = await workspace.syncTrackerEntry(id, provider);
      expect(pulled.entry!.lastChapterRead, 2);
      expect(pulled.entry!.startedAt != null, provider.supportsDates);
      expect((await push()).outcome, MangaWriteOutcome.applied);
      final update = requests.last;
      switch (provider) {
        case _ani:
          expect(jsonDecode(update.body)['variables'], containsPair('id', 8));
          expect(jsonDecode(create.body)['variables'], containsPair('progress', 3));
        case _mal:
          expect(create.method, 'PUT');
          expect(update.bodyFields['num_chapters_read'], '3');
        case _shiki:
          expect(create.method, 'POST');
          expect(update.method, 'PATCH');
          expect(update.url.path, '/api/v2/user_rates/8');
          expect(jsonDecode(create.body)['user_rate']['target_id'], 7);
        case _updates:
          expect(create.url.path, '/v1/lists/series');
          expect(update.url.path, '/v1/lists/series/update');
          expect(jsonDecode(update.body)[0]['status']['chapter'], 3.5);
        default:
          fail('测试服务无效');
      }
      if (provider == _updates) {
        requests.clear();
        handle = (req) => req.url.path == '/v1/lists/0'
            ? _json({
                'list_id': 0,
                'options': {'public': true},
              })
            : direct(req, progress: 2);
        final blocked = await workspace.syncTrackerEntry(
          id,
          provider,
          push: true,
          draft: const MangaTrackerUpdateDraft(private: true, lastChapterRead: 4),
        );
        expect(blocked.outcome, MangaWriteOutcome.rejected);
        expect(requests.map((r) => r.method), ['GET', 'GET']);
      }
      if (provider == _ani) {
        for (final malformed in [
          {
            'data': {'MediaList': null},
            'errors': [
              {'message': 'partial'},
            ],
          },
          {
            'data': {
              'MediaList': {'id': 8, 'userId': 42, 'mediaId': 7, 'status': 'CURRENT', 'progress': 8},
            },
          },
        ]) {
          requests.clear();
          handle = (_) => _json(malformed);
          await expectLater(push(), throwsA(isA<MangaRemoteException>()));
          expect(requests, hasLength(1));
        }
      }
      await workspace.saveMaintenancePreferences(const MangaMaintenancePreferences(autoTrack: true, wifiOnly: false));
      final chapter = (await workspace.chapters(id)).single.id;
      handle = (_) => _json([
        {'number': 1},
      ]);
      final session = await workspace.openChapter(chapter);
      addTearDown(() async => session.onClose?.call());
      await workspace.commitReadingProgress(
        MangaReaderProgressCommit(
          chapterId: chapter,
          anchor: MangaChapterAnchor(pageIndex: 0, revision: session.revision, sequence: 1),
          readAt: DateTime.utc(2026, 1, 7).millisecondsSinceEpoch,
          readDuration: 1000,
          completed: true,
        ),
      );
      requests.clear();
      policy.denied = NetworkService.mangaTracker;
      await workspace.flushTrackerIntents();
      expect(requests, isEmpty);
      policy
        ..denied = null
        ..mode = NetworkMode.local;
      handle = (req) => direct(req, progress: 9);
      expect(await workspace.flushTrackerIntents(), 1);
      expect((await workspace.trackerEntries(id)).single.lastChapterRead, 9);
      expect(requests, hasLength(1));
      requests.clear();
      handle = (req) => requests.length == 1 ? direct(req, progress: 9) : http.Response('', 503);
      expect((await push()).outcome, MangaWriteOutcome.unknown);
      expect((await workspace.trackerEntries(id)).single.syncState, MangaTrackerSyncState.unknown);
      requests.clear();
      await workspace.unlinkTracker(id, provider);
      expect(requests, isEmpty);
    });
  }

  for (final (kind, provider, path) in [
    (MangaRemoteKind.komga, MangaTrackerProvider.komga, '/api/v1/books/9/read-progress'),
    (MangaRemoteKind.kavita, MangaTrackerProvider.kavita, '/api/Reader/progress'),
    (MangaRemoteKind.suwayomi, MangaTrackerProvider.suwayomi, '/api/graphql'),
  ]) {
    test('${kind.label} 回写复用实例凭据、门禁、失败保留本机进度', () async {
      var offline = true;
      final kavita = kind == MangaRemoteKind.kavita;
      await workspace.saveRemoteServer(
        MangaRemoteServerConfig(
          instanceId: 'books',
          kind: kind,
          displayName: '书库',
          origin: Uri.https('books.example.org'),
          authKind: kavita ? MangaRemoteAuthKind.apiKey : MangaRemoteAuthKind.bearer,
          secret: _token,
        ),
      );
      handle = (req) {
        switch (req.url.path) {
          case '/api/Plugin/authenticate':
            return _json({'token': 'synthetic-jwt'});
          case '/api/v1/series/1/books':
            return _json({
              'content': [
                {'id': '9', 'name': '第2话', 'number': 2},
              ],
              'last': true,
            });
          case '/api/Series/volumes':
            return _json([
              {
                'chapters': [
                  {'id': 9, 'title': '第2话', 'number': 2},
                ],
              },
            ]);
          case '/api/graphql':
            if (req.body.contains('query Chapters')) {
              return _json({
                'data': {
                  'chapters': {
                    'nodes': [
                      {'id': 9, 'name': '第2话', 'chapterNumber': 2},
                    ],
                  },
                },
              });
            }
            if (!offline) {
              return _json({
                'data': {
                  'updateChapter': {
                    'chapter': {'id': 9},
                  },
                },
              });
            }
        }
        return http.Response('', offline ? 503 : 204);
      };
      final id = await workspace.syncRemoteManga('books', const MangaRemoteMangaItem(id: '1', title: '书目'));
      final chapter = (await workspace.chapters(id)).single;
      await workspace.setChapter(chapter.id, read: true);
      requests.clear();
      policy.denied = NetworkService.mangaAuto;
      await expectLater(
        workspace.syncEnhancedRemoteProgress(id, automatic: true),
        throwsA(isA<MangaRemoteException>()),
      );
      expect(requests, isEmpty);
      await expectLater(workspace.syncEnhancedRemoteProgress(id), throwsA(isA<MangaRemoteException>()));
      expect((await workspace.chapters(id)).single.data.read, isTrue);
      expect(await workspace.trackerEntries(id), isEmpty);
      final before = handle;
      requests.clear();
      handle = (_) => http.Response('', 307, headers: {'location': '/other'});
      await expectLater(workspace.syncEnhancedRemoteProgress(id), throwsA(isA<MangaRemoteException>()));
      expect(requests, hasLength(1));
      expect(await workspace.trackerEntries(id), isEmpty);
      handle = before;
      offline = false;
      await workspace.syncEnhancedRemoteProgress(id);
      final write = requests.last;
      expect(write.url.path, path);
      expect(write.headers['authorization'], kavita ? 'Bearer synthetic-jwt' : 'Bearer $_token');
      expect(write.method, kind == MangaRemoteKind.komga ? 'PATCH' : 'POST');
      final body = jsonDecode(write.body) as Map<String, Object?>;
      switch (kind) {
        case MangaRemoteKind.komga:
          expect(body, {'page': 1, 'completed': true});
        case MangaRemoteKind.kavita:
          expect(body, {'seriesId': 1, 'chapterId': 9, 'pageNum': 0});
        case MangaRemoteKind.suwayomi:
          expect(body['query'], contains('mutation UpdateChapter'));
          expect(body['variables'], {'id': 9, 'page': 0, 'read': true});
        default:
          fail('测试图源无效');
      }
      final saved = (await workspace.trackerEntries(id)).single;
      expect(saved.provider, provider);
      expect(saved.lastChapterRead, 2);
      expect(saved.status, 3);
    });
  }

  test('仅保留迁移记录的服务不会发送授权或口令', () async {
    final preserved = MangaTrackerProvider.values.where((p) => p.preservedOnly);
    expect(preserved.map((p) => p.syncId), [3, 10, 12]);
    for (final provider in preserved) {
      expect(provider.unavailableReason, isNotEmpty);
      await expectLater(workspace.connectTrackerToken(provider, _token), throwsA(isA<MangaRemoteException>()));
      await expectLater(
        workspace.beginTrackerOAuth(provider, clientId: 'client-id'),
        throwsA(isA<MangaRemoteException>()),
      );
    }
    expect(requests, isEmpty);
  });
}
