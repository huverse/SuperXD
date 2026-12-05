import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:superxd/domain/compact_storage.dart';
import 'package:superxd/domain/schedule_store.dart';
import 'package:superxd/local/app_database.dart';
import 'package:superxd/local/edu_distribution_storage.dart';
import 'package:superxd/toolbox/chaoxing/chaoxing_http.dart';
import 'package:superxd/toolbox/cinema/cinema_http.dart';
import 'package:superxd/toolbox/cinema/cinema_rule.dart';
import 'package:superxd/toolbox/cinema/cinema_service.dart';
import 'package:superxd/toolbox/cinema/cinema_store.dart';
import 'package:superxd/toolbox/life/zhuli/zhuli_client.dart';
import 'package:superxd/toolbox/life/zhuli/zhuli_devices.dart';
import 'package:superxd/toolbox/life/zhuli/zhuli_http.dart';
import 'package:superxd/toolbox/life/zhuli/zhuli_models.dart';
import 'package:superxd/toolbox/life/zhuli/zhuli_protocol.dart';
import 'package:superxd/toolbox/life/zhuli/zhuli_service.dart';
import 'package:superxd/toolbox/life/zhuli/zhuli_vault.dart';
import 'package:superxd/toolbox/short_video/media_json.dart';
import 'package:superxd/toolbox/short_video/media_resource.dart';
import 'package:superxd/toolbox/short_video/parse_coordinator.dart';
import 'package:superxd/toolbox/short_video/parse_result.dart';
import 'package:superxd/toolbox/short_video/parse_source.dart';
import 'package:superxd/toolbox/toolbox_models.dart';
import 'package:superxd/toolbox/toolbox_module.dart';

import 'toolbox_test_support.dart';

void main() {
  setUpAll(() {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
  });

  group('运行期本机数据透明压缩与空间回收', () {
    test('短文本保持原串，长重复JSON压缩为二进制并防膨胀炸弹', () {
      const tiny = '{"a":1}';
      expect(encodeCompactText(tiny), same(tiny));
      expect(decodeCompactText(tiny), tiny);

      final repeated = jsonEncode([
        for (var i = 0; i < 30; i++)
          {
            'courseCode': 'CS10$i',
            'courseName': '高等数学与线性代数专题课$i',
            'sectionId': 'SEC-$i',
            'teacherName': '张教授',
            'meetings': [
              {
                'weekday': (i % 5) + 1,
                'periodStart': 1,
                'periodEnd': 2,
                'place': '南校区教学楼 B-30$i',
                'weeks': [for (var w = 1; w <= 16; w++) w],
                'parity': 'all',
              },
            ],
          },
      ]);
      final rawBytes = utf8.encode(repeated).length;
      final packed = encodeCompactText(repeated);
      expect(packed, isA<List<int>>());
      expect((packed as List<int>).length, lessThan(rawBytes ~/ 4));
      expect(decodeCompactText(packed), repeated);
      expect(
        () => decodeCompactText(packed, maxExpandedBytes: 512),
        throwsFormatException,
      );
    });

    test('v9账号库升级至v10原地压缩历史课表与成绩并实际缩减磁盘占用', () async {
      final dir = await Directory.systemTemp.createTemp('compact-v9-v10-');
      addTearDown(() => dir.delete(recursive: true));
      final dbPath = '${dir.path}/account.db';
      final termCourses = [
        for (var c = 0; c < 24; c++)
          CourseRecord(
            courseCode: 'CODE$c',
            sectionId: 'SEC$c',
            courseName: '计算机系统工程实践$c',
            teacherName: '李老师$c',
            credit: 3.5,
            meetings: [
              CourseMeeting(
                weekday: (c % 5) + 1,
                periodStart: (c % 4) * 2 + 1,
                periodEnd: (c % 4) * 2 + 2,
                place: '信远楼 II 区 ${200 + c}',
                weeks: [for (var w = 1; w <= 18; w++) w],
              ),
            ],
          ),
      ];
      final rawCoursesJson = jsonEncode([
        for (final course in termCourses) course.toJson(),
      ]);
      final rawGradesJson = jsonEncode({
        'effective': {
          'empty': false,
          'header': {'loginId': '202601', 'termId': '2026-0'},
          'courses': [
            for (var i = 0; i < 60; i++)
              {'code': 'G$i', 'name': '专业核心课程$i', 'credit': '3.0', 'score': '92'},
          ],
        },
      });

      final legacy = await openDatabase(
        dbPath,
        version: 9,
        onCreate: (db, _) async {
          await db.execute(
            'CREATE TABLE term (xn TEXT NOT NULL, xq TEXT NOT NULL, label TEXT NOT NULL, is_current INTEGER NOT NULL DEFAULT 0, start_date TEXT, PRIMARY KEY (xn, xq))',
          );
          await db.execute(
            "CREATE TABLE schedule_revision (id TEXT PRIMARY KEY, xn TEXT NOT NULL, xq TEXT NOT NULL, source TEXT NOT NULL, parent_id TEXT, created_at TEXT NOT NULL, summary TEXT NOT NULL, sequence INTEGER NOT NULL, operation TEXT NOT NULL DEFAULT 'edit', restored_from_id TEXT, courses_json TEXT NOT NULL)",
          );
          await db.execute(
            'CREATE TABLE schedule_head (xn TEXT NOT NULL, xq TEXT NOT NULL, revision_id TEXT NOT NULL, PRIMARY KEY (xn, xq))',
          );
          await db.execute(
            'CREATE TABLE grades_cache (xn TEXT NOT NULL, xq TEXT NOT NULL, fetched_at TEXT NOT NULL, payload_json TEXT NOT NULL, summary_json TEXT, PRIMARY KEY (xn, xq))',
          );
          await db.execute(
            "CREATE TABLE bells_cache (xn TEXT NOT NULL, xq TEXT NOT NULL, fetched_at TEXT NOT NULL, empty INTEGER NOT NULL, message TEXT NOT NULL DEFAULT '', periods_json TEXT NOT NULL, PRIMARY KEY (xn, xq))",
          );
        },
      );
      await legacy.insert('term', {
        'xn': '2026',
        'xq': '0',
        'label': '2026秋',
        'is_current': 1,
        'start_date': '2026-09-01',
      });
      final batch = legacy.batch();
      for (var i = 0; i < 80; i++) {
        batch.insert('schedule_revision', {
          'id': 'rev-$i',
          'xn': '2026',
          'xq': '0',
          'source': i == 0 ? 'edu' : 'user',
          'parent_id': i == 0 ? null : 'rev-${i - 1}',
          'created_at': '2026-09-01T00:00:00Z',
          'summary': '修改$i',
          'sequence': i + 1,
          'operation': i == 0 ? 'sync' : 'edit',
          'courses_json': rawCoursesJson,
        });
      }
      batch.insert('schedule_head', {
        'xn': '2026',
        'xq': '0',
        'revision_id': 'rev-79',
      });
      batch.insert('grades_cache', {
        'xn': '2026',
        'xq': '0',
        'fetched_at': '2026-09-02T00:00:00Z',
        'payload_json': rawGradesJson,
      });
      await batch.commit(noResult: true);
      await legacy.close();

      int diskBytes() => [
        File(dbPath),
        File('$dbPath-wal'),
      ].where((f) => f.existsSync()).fold(0, (s, f) => s + f.lengthSync());

      final beforeBytes = diskBytes();
      expect(beforeBytes, greaterThan(500 * 1024));

      final upgraded = await AppDatabase.open(databasePath: dbPath);
      const term = TermRef(xn: '2026', xq: '0', label: '2026秋');
      final store = await upgraded.loadTermStore(term);
      expect(store.head(term)!.courses, hasLength(24));
      expect(await upgraded.gradesPayload('2026', '0'), rawGradesJson);
      await upgraded.close();

      final afterBytes = diskBytes();
      expect(afterBytes, lessThan(beforeBytes ~/ 3));
    });

    test('插件分发存储文件支持旧版明文JSON直读与新版gzip落盘', () async {
      final dir = await Directory.systemTemp.createTemp('edu-dist-gz-');
      addTearDown(() => dir.delete(recursive: true));
      final legacyPayload = utf8.encode('{"hello":"world"}' * 80);
      File('${dir.path}/catalog.json').writeAsStringSync(
        jsonEncode({
          'bytes': base64Encode(legacyPayload),
          'etag': '"v1"',
          'checkedAt': '2026-12-05T00:00:00Z',
        }),
      );
      final store = FileEduDistribution(dir);
      final loadedLegacy = await store.catalog();
      expect(loadedLegacy.bytes, legacyPayload);
      expect(loadedLegacy.etag, '"v1"');

      await store.saveCatalog(loadedLegacy);
      final rawOnDisk = File('${dir.path}/catalog.json').readAsBytesSync();
      expect(rawOnDisk.take(2), [0x1F, 0x8B]);
      expect(rawOnDisk.length, lessThan(legacyPayload.length ~/ 2));
      expect((await store.catalog()).bytes, legacyPayload);
    });
  });

  group('排毒清单回归守护', () {
    test('学习通Cookie罐超64项不误踢核心登录键且识别Max-Age<=0删除', () {
      final jar = ChaoxingCookieJar();
      final loginUrl = Uri.parse('https://passport2.chaoxing.com/fanyalogin');
      jar.save(loginUrl, {
        'UID': '10001',
        '_uid': '10001',
        '_d': '1700000000',
        'vc3': 'secret-vc3',
        'uf': 'secret-uf',
        'fid': '1234',
      });
      final otherUrl = Uri.parse('https://passport2.chaoxing.com/apis/login/userLogin4Uname.do');
      for (var i = 0; i < 80; i++) {
        jar.save(otherUrl, {'extra_$i': 'v$i'});
      }
      final loaded = jar.load(Uri.parse('https://mobilelearn.chaoxing.com/v2/apis'));
      expect(loaded['UID'], '10001');
      expect(loaded['vc3'], 'secret-vc3');
      expect(loaded['fid'], '1234');
      expect(jar.session.length, lessThanOrEqualTo(64));

      final parsed = ChaoxingCookieJar.parseSetCookie([
        'temp=gone; Max-Age=0; Path=/',
        'expired=old; Expires=Thu, 01 Jan 1970 00:00:00 GMT',
        'kept=ok; Path=/',
      ]);
      expect(parsed, {'temp': null, 'expired': null, 'kept': 'ok'});
    });

    test('短视频自动模式跳过未授权旁路源、不锁死前3个源，且不劈裂Emoji代理对', () async {
      final p1 = _StubProvider('p1', supportsUrl: false);
      final p2 = _StubProvider('p2', supportsUrl: false);
      final p3 = _StubProvider('p3', supportsUrl: false);
      final p4 = _StubProvider('p4', supportsUrl: true);
      final unconsented = _StubProvider('unconsented', supportsUrl: true);
      final coordinator = ParseCoordinator([unconsented, p1, p2, p3, p4]);
      final url = Uri.parse('https://v.douyin.com/abc/');
      final outcome = await coordinator.parse(
        url,
        selected: ParseCoordinator.automatic,
        enabled: {'unconsented', 'p1', 'p2', 'p3', 'p4'},
        consented: {'p1', 'p2', 'p3', 'p4'},
        cancellation: ToolboxCancellation(),
      );
      expect(outcome.result.providerId, 'p4');

      final media = normalizeMediaJson({
        'type': 'video',
        'title': '${'甲' * 499}🎬后缀',
        'author': '${'乙' * 99}😊名字',
        'url': 'https://cdn.example.com/main.mp4',
        'video_backup': [
          for (var i = 0; i < 12; i++) 'https://cdn.example.com/b$i.mp4',
        ],
      }, url, 'p4');
      expect(media.title, '${'甲' * 499}🎬');
      expect(media.author, '${'乙' * 99}😊');
      expect(
        media.resources.where((r) => r.kind == MediaKind.video),
        hasLength(13),
      );
    });

    test('电影院单源超过20条搜索结果全数保留', () async {
      final dir = await Directory.systemTemp.createTemp('cinema-detox-');
      addTearDown(() => dir.delete(recursive: true));
      final pkgBytes = utf8.encode(
        jsonEncode({
          'format': 1,
          'version': 1,
          'minClient': 1,
          'rules': [
            {
              'id': 'cms1',
              'name': '源一',
              'version': 1,
              'searchMode': 'api',
              'chapterMode': 'api',
              'searchApiConfig': {
                'request': {
                  'method': 'GET',
                  'url': 'https://cms.example.com/api?wd=@keyword',
                },
                'listPath': r'$.list[*]',
                'namePath': r'$.vod_name',
                'sourcePath': r'$.vod_id',
              },
              'chapterApiConfig': {
                'request': {
                  'method': 'GET',
                  'url': 'https://cms.example.com/detail?id=@source',
                },
                'format': 'delimited',
                'roadNamesPath': r'$.vod_play_from',
                'roadEpisodesPath': r'$.vod_play_url',
                'roadSeparator': r'$$$',
                'episodeSeparator': '#',
                'fieldSeparator': r'$',
              },
            },
          ],
          'parsers': <Object?>[],
        }),
      );
      final client = MockClient((req) async {
        return http.Response.bytes(
          utf8.encode(
            jsonEncode({
              'list': [
                for (var i = 1; i <= 28; i++)
                  {'vod_id': '$i', 'vod_name': '剧场版第$i部'},
              ],
            }),
          ),
          200,
        );
      });
      final fixture = ToolboxFixture();
      await fixture.initialize();
      addTearDown(fixture.close);
      await Directory('${fixture.directory.path}/cinema').create(recursive: true);
      final store = await CinemaStore.open('${fixture.directory.path}/cinema/cinema.db');
      await store.grant({'rule:cms1': 'cms.example.com'});
      await store.close();
      final service = await CinemaService.open(
        ToolboxServiceContext(
          base: fixture.directory,
          store: fixture.store,
          downloads: fixture.manager,
        ),
        feed: CinemaRulesFeed(
          fetch: () async => pkgBytes,
          versionCode: () async => 51,
        ),
        http: CinemaHttp(client: client),
      );
      addTearDown(service.close);
      await service.rules();
      final last = await service.search('剧场版').last;
      expect(last.titles, hasLength(28));
      expect(decodeCinemaPackage(pkgBytes).rules, hasLength(1));
    });

    test('住理券余额翻过5页以上不截断真实总额与张数', () async {
      final dir = await Directory.systemTemp.createTemp('zhuli-detox-');
      addTearDown(() => dir.delete(recursive: true));
      final client = ZhuliClient(
        http: ZhuliHttp(
          client: MockClient((req) async {
            final page = int.parse(req.url.queryParameters['page_index'] ?? '0');
            final items = page < 6 ? 20 : 10;
            final data = zhuliBase64(
              jsonEncode({
                'total_count': 130,
                'rows': [
                  for (var i = 0; i < items; i++)
                    {
                      'id': '${page * 20 + i + 1}',
                      'cash_coupon_name': '洗浴券',
                      'balance': '1.00',
                      'total_money': '1.00',
                      'use_order': 1,
                      'expire_at': '2027-01-01 00:00:00',
                    },
                ],
              }),
            );
            return http.Response.bytes(
              utf8.encode(jsonEncode({'result': true, 'data': data})),
              200,
            );
          }),
        ),
      );
      final service = ZhuliService(
        vault: _MemZhuliVault(),
        devices: ZhuliDeviceStore.file(File('${dir.path}/devices.json')),
        client: client,
      );
      addTearDown(service.close);
      final session = decodeZhuliLogin({
        'user_info': {'id': 'U1', 'identity_code': 'ID1'},
        'server_info': {
          'server_addr': 'https://zhuli999.whxinna.com/',
          'server_appid': 1,
          'server_id': 2,
          'appsecret': '0123456789abcdef',
          'session_secret': '0123456789abcdef',
          'projectname': '合成学院',
        },
      });
      expect(await service.couponBalance(session), (balance: 13000, count: 130));
    });
  });
}

class _StubProvider implements ParseProvider {
  _StubProvider(String id, {required this.supportsUrl})
    : source = ParseSource(
        id: id,
        name: id,
        host: '$id.example.com',
        version: '1',
        consentVersion: '1',
      );
  @override
  final ParseSource source;
  final bool supportsUrl;

  @override
  bool supports(Uri uri) => supportsUrl;

  @override
  Future<ParseResult> resolve(Uri uri, ToolboxCancellation cancellation) async =>
      ParseResult(
        sourceUrl: uri,
        providerId: source.id,
        title: 'ok',
        author: 'ok',
        resources: [
          MediaResource(
            id: 'v',
            kind: MediaKind.video,
            url: Uri.parse('https://cdn.example.com/v.mp4'),
            label: '视频',
          ),
        ],
      );

  @override
  void close() {}
}

class _MemZhuliVault implements ZhuliVault {
  ZhuliVaultState _state = const ZhuliVaultState(
    accounts: [],
    active: null,
    device: 'dev-token',
  );
  @override
  Future<ZhuliVaultState> load() async => _state;
  @override
  Future<void> save(ZhuliVaultState state) async => _state = state;
  @override
  Future<void> deleteAll() async => _state = const ZhuliVaultState(
    accounts: [],
    active: null,
    device: 'dev-token',
  );
}
