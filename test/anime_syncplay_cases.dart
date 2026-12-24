part of 'anime_download_syncplay_test.dart';

const _syncWait = Duration(seconds: 5);
const _roomName = '试映厅';
const _localName = '甲';
const _peerName = '乙';
final _syncFilm = SyncPlayIdentity(
  subjectId: 'anime-1',
  episodeId: 'ep-1',
  cutDurationMs: 900000,
);

List<int> _syncFrame(Map<String, Object?> packet) =>
    utf8.encode('${jsonEncode(packet)}\r\n');

/// 每次只读一帧，请求 STARTTLS 后保持订阅暂停，交给 secureServer 接管。
class _SyncSocket {
  _SyncSocket(this.socket) : _input = StreamIterator(socket);

  Socket socket;
  StreamIterator<Uint8List> _input;
  final _pending = <int>[];

  Future<Map<String, dynamic>?> read() async {
    while (true) {
      final end = _pending.indexOf(10);
      if (end >= 0) {
        expect(_pending[end - 1], 13);
        final line = utf8.decode(_pending.sublist(0, end - 1));
        _pending.removeRange(0, end + 1);
        return jsonDecode(line) as Map<String, dynamic>;
      }
      if (!await _input.moveNext().timeout(_syncWait)) {
        expect(_pending, isEmpty);
        return null;
      }
      _pending.addAll(_input.current);
    }
  }

  Future<dynamic> receive(String command) async {
    final packet = await read();
    expect(packet, contains(command));
    return packet![command];
  }

  Future<void> send(Map<String, Object?> packet) =>
      sendBytes(_syncFrame(packet));

  Future<void> sendBytes(List<int> bytes) async {
    socket.add(bytes);
    await socket.flush();
  }

  Future<void> upgrade(SecurityContext context) async {
    expect(_pending, isEmpty);
    socket = await SecureSocket.secureServer(
      socket,
      context,
    ).timeout(_syncWait);
    _input = StreamIterator(socket);
  }

  Future<void> welcome() async {
    final hello = await receive('Hello') as Map<String, dynamic>;
    expect(hello['username'], _localName);
    expect(hello['room'], {'name': _roomName});
    expect(hello['version'], '1.7.0');
    expect(hello['realversion'], '1.7.0');
    await send({
      'Hello': {
        'username': _localName,
        'room': {'name': _roomName},
        'version': '1.7.0',
        'realversion': '1.7.0',
      },
    });
  }

  Future<void> announce(SyncPlayIdentity identity) => send({
    'Set': {
      'user': {
        _peerName: {
          'file': identity.file,
          'room': {'name': _roomName},
        },
      },
    },
  });

  Future<void> play(num seconds, {bool paused = false, bool seek = false}) =>
      send({
        'State': {
          'playstate': {
            'position': seconds,
            'paused': paused,
            'doSeek': seek,
            'setBy': _peerName,
          },
        },
      });
}

class _PlaybackClock extends Fake implements Stopwatch {
  @override
  int elapsedMicroseconds = 0;
  bool running = false;
  @override
  void start() => running = true;
  @override
  void stop() => running = false;
  @override
  void reset() => elapsedMicroseconds = 0;
  void advance(Duration elapsed) {
    if (running) elapsedMicroseconds += elapsed.inMicroseconds;
  }
}

class _SyncServer {
  _SyncServer(this._server) : _connections = StreamIterator(_server);

  final ServerSocket _server;
  final StreamIterator<Socket> _connections;

  static Future<_SyncServer> bind() async {
    final loop = _SyncServer(
      await ServerSocket.bind(InternetAddress.loopbackIPv4, 0),
    );
    addTearDown(() async {
      await loop._connections.cancel();
      await loop._server.close();
    });
    return loop;
  }

  Future<_SyncSocket> accept() async {
    expect(await _connections.moveNext().timeout(_syncWait), isTrue);
    final peer = _SyncSocket(_connections.current);
    addTearDown(() => peer.socket.destroy());
    return peer;
  }

  AnimeSyncPlayClient client({
    String scheme = 'tcp',
    bool reconnect = false,
    DateTime Function()? now,
    Stopwatch? playbackClock,
    FutureOr<bool> Function()? beforeConnect,
    SecurityContext? context,
    Duration heartbeat = const Duration(seconds: 20),
    Duration timeout = _syncWait,
    Duration retry = const Duration(milliseconds: 40),
  }) {
    final client = AnimeSyncPlayClient(
      endpoint: Uri.parse('$scheme://127.0.0.1:${_server.port}'),
      username: _localName,
      room: _roomName,
      identity: _syncFilm,
      onBeforeConnect: beforeConnect,
      allowInsecureLan: true,
      securityContext: context,
      autoReconnect: reconnect,
      heartbeat: heartbeat,
      timeout: timeout,
      retryBase: retry,
      now: now,
      playbackClock: playbackClock,
    );
    addTearDown(client.close);
    return client;
  }
}

Future<({SecurityContext server, SecurityContext client})> _syncTls() async {
  final base = await Directory('build/tmp').create(recursive: true);
  final dir = await base.createTemp('syncplay-');
  try {
    final process = await Process.run('openssl', [
      'req',
      '-x509',
      '-newkey',
      'rsa:2048',
      '-nodes',
      '-days',
      '1',
      '-subj',
      '/CN=127.0.0.1',
      '-addext',
      'subjectAltName=IP:127.0.0.1',
      '-keyout',
      'server.key',
      '-out',
      'server.crt',
    ], workingDirectory: dir.path).timeout(_syncWait);
    expect(process.exitCode, 0);
    final cert = await File('${dir.path}/server.crt').readAsBytes();
    final server = SecurityContext()
      ..useCertificateChainBytes(cert)
      ..usePrivateKeyBytes(await File('${dir.path}/server.key').readAsBytes());
    return (
      server: server,
      client: SecurityContext()..setTrustedCertificatesBytes(cert),
    );
  } finally {
    await dir.delete(recursive: true);
  }
}

Future<_SyncSocket> _syncLogin(
  _SyncServer server,
  AnimeSyncPlayClient client, {
  SecurityContext? tls,
  bool startTls = false,
  bool reconnect = false,
}) async {
  late _SyncSocket peer;
  Future<void> handshake() async {
    peer = await server.accept();
    if (startTls) {
      expect(await peer.read(), {
        'TLS': {'startTLS': 'send'},
      });
      await peer.send({
        'TLS': {'startTLS': 'true'},
      });
    }
    if (tls != null) await peer.upgrade(tls);
    await peer.welcome();
    expect(await peer.receive('Set'), containsPair('file', _syncFilm.file));
    expect(await peer.read(), {'List': null});
  }

  await Future.wait<void>([
    if (!reconnect) client.connect(),
    handshake(),
  ], eagerError: true);
  expect(client.connected, isTrue);
  return peer;
}

Future<(AnimeSyncPlayClient, _SyncSocket)> _syncJoin({
  DateTime Function()? now,
}) async {
  final server = await _SyncServer.bind();
  final client = server.client(now: now);
  return (client, await _syncLogin(server, client));
}

Future<SyncPlayEvent> _syncEvent(
  AnimeSyncPlayClient client,
  SyncPlayEventType type,
) => client.events.firstWhere((event) => event.type == type).timeout(_syncWait);

Map<String, Object> _syncChat(String message) => {
  'Chat': {'username': _peerName, 'message': message},
};

void animeSyncplayTests() {
  group('一起看传输', () {
    late ({SecurityContext server, SecurityContext client}) tls;

    setUpAll(() async => tls = await _syncTls());

    test('联网门禁拒绝时不向回环服务建立连接', () async {
      final server = await _SyncServer.bind();
      var checks = 0;
      final client = server.client(
        beforeConnect: () async {
          checks++;
          return false;
        },
      );
      await expectLater(
        client.connect(),
        throwsA(
          isA<SyncPlayException>().having(
            (e) => e.failure,
            'failure',
            SyncPlayFailure.rejected,
          ),
        ),
      );
      expect(checks, 1);
      expect(
        await server._connections.moveNext().timeout(
          const Duration(milliseconds: 100),
          onTimeout: () => false,
        ),
        isFalse,
      );
    });

    for (final scheme in ['starttls', 'tls', 'https']) {
      test('$scheme 验证测试证书后登录并登记文件', () async {
        final server = await _SyncServer.bind();
        final client = server.client(scheme: scheme, context: tls.client);
        final peer = await _syncLogin(
          server,
          client,
          tls: tls.server,
          startTls: scheme == 'starttls',
        );
        expect(peer.socket, isA<SecureSocket>());
        await client.sendChat('你好');
        expect(await peer.receive('Chat'), '你好');
      });
    }

    test('拒绝 STARTTLS 时关闭连接，无明文 Hello', () async {
      final server = await _SyncServer.bind();
      final client = server.client(scheme: 'starttls');
      final denied = expectLater(
        client.connect(),
        throwsA(isA<SyncPlayException>()),
      );
      final peer = await server.accept();
      expect(await peer.read(), {
        'TLS': {'startTLS': 'send'},
      });
      await peer.send({
        'TLS': {'startTLS': 'false'},
      });
      await denied;
      expect(await peer.read(), isNull);
      expect(client.connected, isFalse);
    });

    test('公网明文需显式开启，局域网测试开关不能开启公网明文', () {
      for (final (authority, optIn) in [
        ('127.0.0.1', false),
        ('room.example', true),
        ('203.0.113.10', true),
      ]) {
        expect(
          () => AnimeSyncPlayClient(
            endpoint: Uri.parse('tcp://$authority:8999'),
            username: _localName,
            room: _roomName,
            identity: _syncFilm,
            allowInsecureLan: optIn,
          ),
          throwsArgumentError,
        );
      }
    });

    test('显式开启明文后可选公网 IP 或域名，拒绝密码摘要、回环与内网', () async {
      AnimeSyncPlayClient create(String host, {String? password}) =>
          AnimeSyncPlayClient(
            endpoint: Uri.parse('tcp://$host:8999'),
            username: _localName,
            room: _roomName,
            identity: _syncFilm,
            allowPlainTcp: true,
            password: password,
            onBeforeConnect: () => false,
          );
      for (final host in ['sync.example.org', '8.8.8.8']) {
        final client = create(host);
        await expectLater(
          client.connect(),
          throwsA(
            isA<SyncPlayException>().having(
              (e) => e.failure,
              'failure',
              SyncPlayFailure.rejected,
            ),
          ),
        );
        await client.close();
        expect(
          () => create(host, password: 'fixture-only'),
          throwsArgumentError,
        );
      }
      for (final host in [
        'localhost',
        '127.0.0.1',
        '[::1]',
        '10.1.2.3',
        '192.168.2.4',
      ]) {
        expect(() => create(host), throwsArgumentError);
      }
    });

    test('客户端证书库不信任时握手失败', () async {
      final server = await _SyncServer.bind();
      final client = server.client(scheme: 'tls', context: SecurityContext());
      final failure = expectLater(
        client.connect(),
        throwsA(isA<SyncPlayException>()),
      );
      final peer = await server.accept();
      try {
        await peer.upgrade(tls.server);
        expect(await peer.read(), isNull);
      } on IOException {
        // 握手可能在服务端先被终止。
      }
      await failure;
      expect(client.connected, isFalse);
    });

    test('等待 Hello 时关闭会立刻取消连接并结束订阅', () async {
      final server = await _SyncServer.bind();
      final client = server.client();
      final failed = expectLater(
        client.connect(),
        throwsA(isA<SyncPlayException>()),
      );
      final ended = expectLater(client.chats, emitsDone);
      final peer = await server.accept();
      await peer.receive('Hello');
      await client.close();
      await failed;
      await ended;
      expect(await peer.read(), isNull);
    });

    test('收到 STARTTLS 确认但对端不进入 TLS 时 close 会取消握手', () async {
      final server = await _SyncServer.bind();
      final client = server.client(
        scheme: 'starttls',
        timeout: const Duration(seconds: 10),
      );
      final failure = expectLater(
        client.connect(),
        throwsA(isA<SyncPlayException>()),
      );
      final peer = await server.accept();
      expect(await peer.read(), {
        'TLS': {'startTLS': 'send'},
      });
      await peer.send({
        'TLS': {'startTLS': 'true'},
      });
      expect(await peer._input.moveNext().timeout(_syncWait), isTrue);
      expect(peer._input.current.first, 0x16); // ClientHello
      await client.close().timeout(_syncWait);
      await failure.timeout(_syncWait);
      expect(client.connected, isFalse);
    });
  });

  group('一起看分帧与房间', () {
    test('中文、表情符号、转义和帧尾均可被拆开，多帧粘连仍逐条回调', () async {
      final (client, peer) = await _syncJoin();
      const first = '测📚}{"标题"}\r\n结束';
      final payload = _syncFrame(_syncChat(first));
      final index = payload.indexOf(0xf0);
      expect(index, greaterThan(0));
      final chats = client.chats.take(2).toList().timeout(_syncWait);
      // 等上一帧应答，再续发同一字符的后半段，避免系统将测试数据合并成一次发送。
      await peer.sendBytes([
        ..._syncFrame({
          'State': {
            'ping': {'latencyCalculation': 1},
          },
        }),
        ...payload.sublist(0, index + 1),
      ]);
      await peer.receive('State');
      await peer.sendBytes(payload.sublist(index + 1, payload.length - 1));
      await peer.sendBytes([10, ..._syncFrame(_syncChat('收到'))]);
      final result = await chats;
      expect(result.map((event) => event.message), [first, '收到']);
      expect(result.map((event) => event.username), [_peerName, _peerName]);
    });

    for (final (label, payload) in [
      ('超过长度上限且没有结束符', List<int>.filled(65540, 65)),
      ('UTF-8 截断', [0xf0, 0xa0, 13, 10]),
    ]) {
      test('拒绝$label 的帧并断开连接', () async {
        final (client, peer) = await _syncJoin();
        final ended = _syncEvent(client, SyncPlayEventType.disconnected);
        await peer.sendBytes(payload);
        expect((await ended).failure, SyncPlayFailure.protocol);
        expect(client.connected, isFalse);
      });
    }

    test('聊天只进房间流，消息正文不会变成播放指令', () async {
      final (client, peer) = await _syncJoin();
      final events = <SyncPlayEvent>[];
      final sub = client.events.listen(events.add);
      addTearDown(sub.cancel);
      const text = '{"State":{"playstate":{"position":30}}}';
      final chat = client.chats.first;
      await peer.send(_syncChat(text));
      expect((await chat).message, text);
      expect(events, isEmpty);
      await client.sendChat('a\r\nb');
      expect(await peer.receive('Chat'), 'a\r\nb');
    });

    test('List 只登记当前房间成员与身份', () async {
      final (client, peer) = await _syncJoin();
      await client.requestList();
      expect(await peer.read(), {'List': null});
      final users = _syncEvent(client, SyncPlayEventType.users);
      await peer.send({
        'List': {
          _roomName: {
            _peerName: {'file': _syncFilm.file},
          },
          '其他': {
            '丙': {'file': _syncFilm.file},
          },
        },
      });
      expect((await users).users, [_peerName]);
      final playback = _syncEvent(client, SyncPlayEventType.playback);
      await peer.play(10);
      expect((await playback).positionMs, 10000);
    });

    test('标准文件名兼容正片、别名与季集编号，错集、错季、错剪辑和路径不跟播', () async {
      final (client, peer) = await _syncJoin();
      final episode = SyncPlayIdentity(
        subjectId: 'bgm:321',
        episodeId: 'ep:main:1',
        cutDurationMs: 900000,
      );
      client.configureFile(
        ['合成番剧', 'Sample Show'],
        const AnimeEpisode(
          subjectId: 'bgm:321',
          seasonId: 's1',
          episodeId: 'ep:main:1',
          episodeNumber: 1,
        ),
      );
      await client.setIdentity(episode);
      final announcement = await peer.receive('Set') as Map<String, dynamic>;
      expect(announcement['file'], containsPair('name', '合成番剧 - EP01'));

      Future<void> announce(String name, num duration) async {
        await peer.send({
          'Set': {
            'user': {
              _peerName: {
                'file': {'name': name, 'duration': duration},
                'room': {'name': _roomName},
              },
            },
          },
        });
        await peer.play(17);
      }

      for (final (name, duration) in [
        ('合成番剧 - 第 ０１ 话.mp4', 900),
        ('[Group] Sample.Show.S01E01.1080p.mkv', 899.5),
        ('SAMPLE_SHOW [01][1080p][HEVC].mp4', 0),
        ('Sample Show [EP01][x264].mkv', 900),
        ('321[1]', 10800),
        (episode.file['name']! as String, 900),
      ]) {
        final accepted = _syncEvent(client, SyncPlayEventType.playback);
        await announce(name, duration);
        expect(
          (await peer.receive('State'))['playstate']['position'],
          17,
          reason: name,
        );
        expect((await accepted).identity, episode);
      }
      for (final (name, duration) in [
        ('合成番剧 - SP01.mp4', 900),
        ('合成番剧 - 第 10 话.mp4', 900),
        ('合成番剧 - 第 1 话.mp4', 100),
        ('[Group] Sample.Show.S02E01.1080p.mkv', 900),
        ('321[2]', 10800),
        ('323[1]', 10800),
        ('../合成番剧 - 第1集.mp4', 900),
        ('合成番剧 EP1.mkv?token=fixture', 900),
        ('其他番剧 EP1.mkv', 900),
      ]) {
        final rejected = _syncEvent(client, SyncPlayEventType.mismatch);
        await announce(name, duration);
        expect(
          await peer.receive('State'),
          isNot(contains('playstate')),
          reason: name,
        );
        expect((await rejected).username, _peerName);
      }
    });

    test('普通房间尾段沿用片长容差，进度与回执不超过本机片尾', () async {
      final (client, peer) = await _syncJoin();
      client.configureFile(
        ['合成番剧'],
        const AnimeEpisode(
          subjectId: 'anime-1',
          seasonId: 's1',
          episodeId: 'ep-1',
          episodeNumber: 1,
        ),
      );
      await peer.send({
        'List': {
          _roomName: {
            _peerName: {
              'file': {'name': '合成番剧 EP01.mkv', 'duration': 902},
            },
          },
        },
      });
      for (final seconds in [900.5, 902]) {
        final playback = _syncEvent(client, SyncPlayEventType.playback);
        await peer.play(seconds, seek: true);
        expect((await playback).positionMs, 900000);
        expect((await peer.receive('State'))['playstate']['position'], 900);
        expect(client.connected, isTrue);
      }
      final denied = _syncEvent(client, SyncPlayEventType.disconnected);
      await peer.play(902.01);
      expect((await denied).failure, SyncPlayFailure.protocol);
    });

    test('SuperXD 身份的片尾继续严格校验', () async {
      final (client, peer) = await _syncJoin();
      await peer.announce(_syncFilm);
      final denied = _syncEvent(client, SyncPlayEventType.disconnected);
      await peer.play(900.5);
      expect((await denied).failure, SyncPlayFailure.protocol);
    });

    test('切集后复核房间文件，不把小数或范围合并成集号，旧进度不再生效', () async {
      final (client, peer) = await _syncJoin();
      Future<void> change(int number) async {
        final episode = AnimeEpisode(
          subjectId: 'sample',
          seasonId: 's2',
          episodeId: 'ep:main:$number',
          episodeNumber: number.toDouble(),
        );
        client.configureFile(['合成番剧'], episode);
        await client.setIdentity(SyncPlayIdentity(
          subjectId: episode.subjectId,
          episodeId: episode.episodeId,
          cutDurationMs: 900000,
        ));
        final announcement = await peer.receive('Set');
        expect(announcement['file']['name'], '合成番剧 - S02EP$number');
      }

      await change(15);
      for (final label in ['EP1.5', '1-5', 'S02EP15']) {
        await peer.send({
          'List': {
            _roomName: {
              _peerName: {'file': {'name': '合成番剧 - $label.mkv'}},
            },
          },
        });
        await peer.play(17);
        final state = await peer.receive('State');
        expect(
          state,
          label == 'S02EP15' ? contains('playstate') : isNot(contains('playstate')),
          reason: label,
        );
      }
      await change(16);
      await peer.play(17);
      expect(await peer.receive('State'), isNot(contains('playstate')));
    });

    test('未登记身份的状态不可直接调整本地进度', () async {
      final (client, peer) = await _syncJoin();
      final mismatch = _syncEvent(client, SyncPlayEventType.mismatch);
      await peer.play(20, seek: true);
      expect((await mismatch).username, _peerName);
    });

    test('成员退出后立即撤销旧的剧集身份', () async {
      final (client, peer) = await _syncJoin();
      final joined = _syncEvent(client, SyncPlayEventType.users);
      await peer.announce(_syncFilm);
      expect((await joined).users, contains(_peerName));
      final left = _syncEvent(client, SyncPlayEventType.users);
      await peer.send({
        'Set': {
          'user': {
            _peerName: {
              'event': {'left': true},
            },
          },
        },
      });
      expect((await left).users, isEmpty);
      final mismatch = _syncEvent(client, SyncPlayEventType.mismatch);
      await peer.play(20, seek: true);
      expect((await mismatch).username, _peerName);
    });

    test('状态附带的文件身份必须与已登记身份相符', () async {
      final (client, peer) = await _syncJoin();
      await peer.announce(_syncFilm);
      final mismatch = _syncEvent(client, SyncPlayEventType.mismatch);
      await peer.send({
        'State': {
          'playstate': {
            'position': 2,
            'paused': false,
            'doSeek': true,
            'setBy': _peerName,
            'file': {..._syncFilm.file, 'duration': 1},
          },
        },
      });
      expect((await mismatch).username, _peerName);
      expect(await peer.receive('State'), isNot(contains('playstate')));
      final missing = _syncEvent(client, SyncPlayEventType.mismatch);
      await peer.play(3, seek: true);
      expect((await missing).identity, isNull);
      await peer.announce(_syncFilm);
      final playback = _syncEvent(client, SyncPlayEventType.playback);
      await peer.play(3, seek: true);
      expect((await playback).positionMs, 3000);
    });

    test('进度和时长在换算毫秒前限制范围，防止大整数回绕', () async {
      final (client, peer) = await _syncJoin();
      const overflow = 1 << 61;
      expect(
        SyncPlayIdentity.fromFile({
          ..._syncFilm.file,
          'duration': overflow + 900,
        }),
        isNull,
      );
      await peer.announce(_syncFilm);
      final denied = _syncEvent(client, SyncPlayEventType.disconnected);
      await peer.play(overflow + 5, seek: true);
      expect((await denied).failure, SyncPlayFailure.protocol);
    });

    test('服务端强制换房时停止发送并清除旧身份', () async {
      final (client, peer) = await _syncJoin();
      await peer.announce(_syncFilm);
      final denied = _syncEvent(client, SyncPlayEventType.disconnected);
      await peer.send({
        'Set': {
          'room': {'name': '其他'},
        },
      });
      expect((await denied).failure, SyncPlayFailure.rejected);
      await expectLater(
        client.sendChat('不能发送'),
        throwsA(isA<SyncPlayException>()),
      );
      expect(await peer.read(), isNull);
    });

    for (final (subject, duration, label) in [
      ('anime-2', 900000, '作品'),
      ('anime-1', 500000, '剪辑'),
    ]) {
      test('同一集号但$label不同，Set 警告且 State 不触发播放', () async {
        final (client, peer) = await _syncJoin();
        final events = <SyncPlayEvent>[];
        final sub = client.events.listen(events.add);
        addTearDown(sub.cancel);
        final mismatch = _syncEvent(client, SyncPlayEventType.mismatch);
        await peer.announce(
          SyncPlayIdentity(
            subjectId: subject,
            episodeId: 'ep-1',
            cutDurationMs: duration,
          ),
        );
        expect((await mismatch).username, _peerName);
        final chat = client.chats.first;
        await peer.play(20, seek: true);
        await peer.send(_syncChat('已发送'));
        await chat;
        expect(
          events.any((e) => e.type == SyncPlayEventType.playback),
          isFalse,
        );
      });
    }

    test('同番换集只发建议，确认后重新发布文件并接收进度', () async {
      final (client, peer) = await _syncJoin();
      final next = SyncPlayIdentity(
        subjectId: 'anime-1',
        episodeId: 'ep-2',
        cutDurationMs: 910000,
      );
      final episode = _syncEvent(client, SyncPlayEventType.episode);
      await peer.announce(next);
      expect((await episode).identity?.episodeId, 'ep-2');
      await client.setIdentity(next);
      expect(await peer.receive('Set'), containsPair('file', next.file));
      final change = _syncEvent(client, SyncPlayEventType.playback);
      await peer.play(6);
      expect((await change).positionMs, 6000);
    });

    test('未携带发起者的跨番切集重新索取名单，旧进度不生效', () async {
      final (client, peer) = await _syncJoin();
      await peer.announce(_syncFilm);
      await peer.send({
        'Set': {
          'playlistChange': {
            'files': ['未知文件.mp4'],
          },
          'playlistIndex': {'index': 0},
        },
      });
      expect(await peer.read(), {'List': null});
      final denied = _syncEvent(client, SyncPlayEventType.mismatch);
      await peer.play(20);
      expect((await denied).username, _peerName);
    });

    for (final (subject, type) in [
      ('anime-1', SyncPlayEventType.episode),
      ('anime-2', SyncPlayEventType.mismatch),
      (null, SyncPlayEventType.mismatch),
    ]) {
      test('共享列表选择 ${subject ?? "未知作品"} 时核对身份且不擅自切片', () async {
        final (client, peer) = await _syncJoin();
        await peer.announce(_syncFilm);
        final target = subject == null
            ? '外部文件.mp4'
            : SyncPlayIdentity(
                subjectId: subject,
                episodeId: 'ep-2',
                cutDurationMs: 10000,
              ).file['name'];
        final selection = _syncEvent(client, type);
        await peer.send({
          'Set': {
            'playlistChange': {
              'files': [target],
              'user': _peerName,
            },
            'playlistIndex': {'index': 0, 'user': _peerName},
          },
        });
        final event = await selection;
        expect(event.username, _peerName);
        expect(event.identity?.subjectId, subject);
        expect(client.identity, _syncFilm);
        final mismatch = _syncEvent(client, SyncPlayEventType.mismatch);
        await peer.play(2, seek: true);
        expect((await mismatch).username, _peerName);
      });
    }
  });

  group('一起看时钟', () {
    test('首次断线后重连，若 Hello 前再次断开，退避时间加倍', () async {
      final server = await _SyncServer.bind();
      const retryBase = Duration(milliseconds: 40);
      final client = server.client(reconnect: true, retry: retryBase);
      final first = await _syncLogin(server, client);
      final firstRetry = _syncEvent(client, SyncPlayEventType.reconnecting);
      first.socket.destroy();
      expect((await firstRetry).retryAfter, retryBase);

      final second = await server.accept();
      expect(await second.receive('Hello'), isNotNull);
      final secondRetry = _syncEvent(client, SyncPlayEventType.reconnecting);
      second.socket.destroy();
      expect((await secondRetry).retryAfter, retryBase * 2);
    });

    test('本地跳转后等待客户端序号确认，期间不接受回放进度', () async {
      final (client, peer) = await _syncJoin();
      await peer.announce(_syncFilm);
      await client.updatePlayback(positionMs: 1000, paused: true, doSeek: true);
      final sent = await peer.receive('State') as Map<String, dynamic>;
      expect(sent['ignoringOnTheFly'], containsPair('client', 1));
      final events = <SyncPlayEvent>[];
      final subscription = client.events.listen(events.add);
      addTearDown(subscription.cancel);

      await peer.play(2, seek: true);
      await peer.receive('State');
      final chat = client.chats.first;
      await peer.send(_syncChat('完成'));
      await chat;
      expect(
        events.where((event) => event.type == SyncPlayEventType.playback),
        isEmpty,
      );

      await peer.send({
        'State': {
          'ignoringOnTheFly': {'client': 1},
        },
      });
      await peer.receive('State');
      final playback = _syncEvent(client, SyncPlayEventType.playback);
      await peer.play(2, seek: true);
      expect((await playback).positionMs, 2000);
    });

    test('心跳长期无响应按超时断开', () async {
      final server = await _SyncServer.bind();
      final client = server.client(
        heartbeat: const Duration(milliseconds: 60),
        timeout: const Duration(milliseconds: 600),
      );
      await _syncLogin(server, client);
      final event = await _syncEvent(client, SyncPlayEventType.disconnected);
      expect(event.failure, SyncPlayFailure.timeout);
      expect(client.connected, isFalse);
    });

    for (final (offset, speed, seek) in [
      (299, 1.0, false),
      (300, 1.05, false),
      (-600, 0.95, false),
      (1000, 1.05, false),
      (1001, 1.0, true),
    ]) {
      test('偏差 $offset ms 对应倍速 $speed 与跳转 $seek', () async {
        final (client, peer) = await _syncJoin();
        await peer.announce(_syncFilm);
        await client.updatePlayback(
          positionMs: 2000,
          paused: true,
          fromRemote: true,
        );
        final playback = _syncEvent(client, SyncPlayEventType.playback);
        await peer.play((2000 + offset) / 1000);
        final event = await playback;
        expect(event.positionMs, 2000 + offset);
        expect(event.paused, isFalse);
        expect(event.speed, speed);
        expect(event.doSeek, seek);
        expect(event.fromRemote, isTrue);
      });
    }

    test('显式 doSeek 优先，应用远端状态不额外发 State', () async {
      final (client, peer) = await _syncJoin();
      await peer.announce(_syncFilm);
      final playback = _syncEvent(client, SyncPlayEventType.playback);
      await peer.play(0.2, paused: true, seek: true);
      final event = await playback;
      expect(event.doSeek, isTrue);
      await peer.receive('State');
      await client.updatePlayback(
        positionMs: event.positionMs!,
        paused: event.paused!,
        doSeek: event.doSeek,
        fromRemote: event.fromRemote,
      );
      await client.sendChat('已应用');
      expect(await peer.read(), {'Chat': '已应用'});
    });

    test('真实本地播放动作发出 State，进度用秒', () async {
      final (client, peer) = await _syncJoin();
      await client.updatePlayback(positionMs: 5432, paused: true, doSeek: true);
      final state = await peer.receive('State') as Map<String, dynamic>;
      expect(state['playstate'], containsPair('position', 5.432));
      expect(state['playstate'], containsPair('doSeek', true));
      expect(state['playstate'], containsPair('paused', true));
    });

    test('两倍速外推十秒、半速重新锚定，暂停和缓冲冻结且不超过片长', () async {
      final server = await _SyncServer.bind();
      final clock = _PlaybackClock();
      final client = server.client(playbackClock: clock);
      final peer = await _syncLogin(server, client);
      Future<num> position() async {
        clock.advance(const Duration(seconds: 10));
        await peer.send({'State': <String, Object?>{}});
        final state = await peer.receive('State') as Map<String, dynamic>;
        return state['playstate']['position'] as num;
      }

      await client.updatePlayback(positionMs: 1500, paused: false, rate: 2);
      await peer.receive('State');
      expect(await position(), 21.5);
      await client.updatePlayback(positionMs: 21500, paused: false, rate: .5);
      await peer.receive('State');
      expect(await position(), 26.5);
      await client.updatePlayback(positionMs: 26500, paused: false, rate: .5, buffering: true, fromRemote: true);
      expect(await position(), 26.5);
      await client.updatePlayback(positionMs: 28000, paused: true, rate: 2, fromRemote: true);
      expect(await position(), 28);
      await client.updatePlayback(positionMs: 28000, paused: false, fromRemote: true);
      expect(await position(), 48);
      await client.updatePlayback(positionMs: 899500, paused: false, rate: 2, fromRemote: true);
      expect(await position(), 900);
      for (final invalid in [0.0, -1.0, double.nan, double.infinity]) {
        await expectLater(client.updatePlayback(positionMs: 0, paused: false, rate: invalid), throwsArgumentError);
      }
      expect(await position(), 900);
    });

    test('RTT 先首样本再 0.85 平滑，播放补半程，暂停不追赶', () async {
      var now = DateTime.utc(2026, 1, 1);
      final (client, peer) = await _syncJoin(now: () => now);
      await peer.announce(_syncFilm);
      Future<num> ping([num? echo]) async {
        await peer.send({
          'State': {
            'ping': {
              'latencyCalculation': 12.34,
              'clientLatencyCalculation': ?echo,
            },
          },
        });
        final state = await peer.receive('State') as Map<String, dynamic>;
        return state['ping']['clientLatencyCalculation'] as num;
      }

      final first = await ping();
      now = now.add(const Duration(milliseconds: 200));
      final second = await ping(first);
      expect(client.rttMs, closeTo(200, 0.01));
      now = now.add(const Duration(milliseconds: 600));
      await ping(second);
      expect(client.rttMs, closeTo(260, 0.01));
      final playing = _syncEvent(client, SyncPlayEventType.playback);
      await peer.play(5);
      expect((await playing).positionMs, 5130);
      final paused = _syncEvent(client, SyncPlayEventType.playback);
      await peer.play(5, paused: true);
      final event = await paused;
      expect(event.paused, isTrue);
      expect(event.positionMs, 5000);
      expect(event.speed, 1.0);
    });

    test('接受服务端扣除排队时长和毫秒截断，丢弃重复及未来回声', () async {
      var now = DateTime.utc(2026, 1, 1, 0, 0, 0, 0, 400);
      final (client, peer) = await _syncJoin(now: () => now);
      Future<num> ping([num? echo]) async {
        await peer.send({
          'State': {
            'ping': {'clientLatencyCalculation': ?echo},
          },
        });
        final state = await peer.receive('State') as Map<String, dynamic>;
        return state['ping']['clientLatencyCalculation'] as num;
      }

      final first = await ping();
      now = now.add(const Duration(milliseconds: 300));
      final second = await ping(first + 0.1);
      expect(client.rttMs, closeTo(200, 0.01));
      now = now.add(const Duration(milliseconds: 400));
      await ping(first + 0.1);
      await ping(second + 10);
      expect(client.rttMs, closeTo(200, 0.01));
      await ping((second * 1000).floor() / 1000);
      expect(client.rttMs, closeTo(230, 0.01));
    });

    test('无聊天和播放操作时仍发送 State 心跳', () async {
      final server = await _SyncServer.bind();
      final client = server.client(heartbeat: const Duration(milliseconds: 60));
      final peer = await _syncLogin(server, client);
      expect(await peer.receive('State'), contains('ping'));
    });

    test('断线退避后重发 Hello 和当前文件，重新核对对端身份', () async {
      final server = await _SyncServer.bind();
      final client = server.client(reconnect: true);
      final old = await _syncLogin(server, client);
      await old.announce(_syncFilm);
      final playback = _syncEvent(client, SyncPlayEventType.playback);
      await old.play(5);
      await playback;
      final retry = _syncEvent(client, SyncPlayEventType.reconnecting);
      old.socket.destroy();
      await retry;
      final next = await _syncLogin(server, client, reconnect: true);
      final mismatch = _syncEvent(client, SyncPlayEventType.mismatch);
      await next.play(7, seek: true);
      expect((await mismatch).username, _peerName);
    });

    test('可在重连倒计时关闭，不再打开套接字', () async {
      final server = await _SyncServer.bind();
      final client = server.client(
        reconnect: true,
        retry: const Duration(milliseconds: 100),
      );
      final peer = await _syncLogin(server, client);
      final retry = _syncEvent(client, SyncPlayEventType.reconnecting);
      peer.socket.destroy();
      await retry;
      await client.close();
      final reopened = await server._connections.moveNext().timeout(
        const Duration(milliseconds: 300),
        onTimeout: () => false,
      );
      expect(reopened, isFalse);
      expect(client.connected, isFalse);
    });
  });

  group('一起看邀请', () {
    test('房间邀请可重复分享，载荷仅带房号、标题和集号', () {
      final invite = SyncPlayInvitation(
        room: _roomName,
        title: '测试片',
        episode: 'SP1',
      );
      expect(invite.take(), {
        'room': _roomName,
        'title': '测试片',
        'episode': 'SP1',
      });
      expect(invite.take(), invite.take());
    });

    test('拒绝通过标题夹带播放直链', () {
      expect(
        () => SyncPlayInvitation(
          room: _roomName,
          title: 'https://video.example/hidden.mp4',
          episode: 'SP1',
        ).take(),
        throwsArgumentError,
      );
    });

    test('邀请的任意字段都不携带凭据或编码的直链', () {
      for (final value in [
        'password=example',
        'Bearer example',
        'cookie:example',
        'https%3A%2F%2Fmedia.test',
      ]) {
        for (final fields in [
          (value, '合成', '1'),
          ('厅', value, '1'),
          ('厅', '合成', value),
        ]) {
          expect(
            () => SyncPlayInvitation(
              room: fields.$1,
              title: fields.$2,
              episode: fields.$3,
            ),
            throwsArgumentError,
          );
        }
      }
    });
  });
}
