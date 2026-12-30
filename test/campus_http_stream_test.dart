import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:superxd/domain/campus_http.dart';
import 'package:superxd/domain/campus_log.dart';

const _accept = CampusHttpStreamDecision.accept;
const _reject = CampusHttpStreamDecision.reject;
const _timeout = Duration(seconds: 5);
final _uri = Uri.https('synthetic.example', '/private-page');

CampusHttp _kernel(Stream<List<int>> stream, {int status = 200, int? length, Map<String, String> headers = const {}}) =>
    CampusHttp(
      'sample',
      client: MockClient.streaming((request, _) async {
        expect(request.followRedirects, isFalse);
        return http.StreamedResponse(stream, status, contentLength: length, headers: headers);
      }),
    );

final class _Transport extends http.BaseClient {
  _Transport(this.source);
  final StreamController<List<int>> source;
  final aborted = Completer<void>();
  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) async {
    unawaited((request as http.Abortable).abortTrigger!.then((_) => aborted.complete()));
    return http.StreamedResponse(source.stream, 200);
  }
}

void main() {
  late List<String> logs;
  setUp(() {
    logs = [];
    final previous = campusLog;
    final diagnostics = campusDiagnostics;
    campusLog = logs.add;
    campusDiagnostics = true;
    addTearDown(() {
      campusLog = previous;
      campusDiagnostics = diagnostics;
    });
  });

  test('先看状态与头再订阅，校验 206 后串行追加，日志记真实字节与路由模板', () async {
    final events = <String>[];
    final source = StreamController<List<int>>(onListen: () => events.add('listen'));
    final kernel = _kernel(
      source.stream,
      status: 206,
      length: 3,
      headers: {'etag': '"strong"', 'content-range': 'bytes 3-5/6', 'content-type': 'image/jpeg'},
    );
    final writing = Completer<void>();
    final ready = Completer<void>();
    final pending = kernel.sendStream(
      'GET',
      _uri,
      timeout: _timeout,
      limit: 3,
      logUri: Uri(path: '/page'),
      onHeaders: (head) async {
        expect(events, isEmpty);
        expect((head.statusCode, head.contentLength), (206, 3));
        expect(head.headers['content-range'], 'bytes 3-5/6');
        expect(head.headers['etag'], '"strong"');
        expect(() => head.headers.clear(), throwsUnsupportedError);
        await Future<void>.delayed(Duration.zero);
        events.add('headers');
        return _accept;
      },
      onChunk: (chunk) async {
        events.add('start ${chunk.length}');
        if (!ready.isCompleted) ready.complete();
        await writing.future;
        events.add('done');
      },
    );
    source.add([1, 2]);
    source.add([3]);
    unawaited(source.close());
    await ready.future;
    await Future<void>.delayed(Duration.zero);
    expect(events, ['headers', 'listen', 'start 2']);
    writing.complete();
    final result = await pending;
    expect(events, ['headers', 'listen', 'start 2', 'done', 'start 1', 'done']);
    expect((result.head.statusCode, result.decision, result.receivedBytes), (206, _accept, 3));
    expect(logs.single, allOf(contains('path=/page status=206'), endsWith('bytes=3')));
  });

  test('416 或非预期类型按响应头拒收，不把错误页写入文件，返回前取消订阅', () async {
    for (final status in [416, 200]) {
      var cancelled = false;
      final source = StreamController<List<int>>(onCancel: () => cancelled = true)..add([9]);
      final kernel = _kernel(source.stream, status: status, length: 100, headers: {'content-type': 'text/html'});
      final result = await kernel.sendStream(
        'GET',
        _uri,
        timeout: _timeout,
        limit: 1,
        onHeaders: (head) => head.statusCode == 416 || head.headers['content-type'] != 'image/jpeg' ? _reject : _accept,
        onChunk: (_) => fail('不应写盘'),
      );
      expect((result.decision, result.receivedBytes, cancelled), (_reject, 0, true));
      await source.close();
    }
  });

  test('有界前缀跨块截断后立即取消，完整长度与成功响应上限不影响前缀', () async {
    var cancelled = false;
    final source = StreamController<List<int>>(onCancel: () => cancelled = true)
      ..add([1, 2])
      ..add([3, 4, 5])
      ..add([6]);
    final kernel = _kernel(source.stream, status: 503, length: 1 << 20);
    final written = <int>[];
    final result = await kernel.sendStream(
      'GET', _uri, timeout: _timeout, limit: 1, prefixLimit: 3,
      onHeaders: (_) => CampusHttpStreamDecision.prefix,
      onChunk: written.addAll,
    );
    expect(written, [1, 2, 3]);
    expect((result.head.statusCode, result.receivedBytes, cancelled), (503, 5, true));
    expect(logs.single, endsWith('bytes=5'));
    await source.close();
  });

  test('声明或累计超过上限，在触发超限的块写入前拒收，超限实收也计入日志', () async {
    for (final declared in [true, false]) {
      final kernel = _kernel(
        Stream.fromIterable([
          [1, 2],
          [3, 4],
        ]),
        length: declared ? 4 : null,
      );
      final written = <int>[];
      await expectLater(
        kernel.sendStream('GET', _uri, timeout: _timeout, limit: 3, onHeaders: (_) => _accept, onChunk: written.addAll),
        throwsA(isA<CampusHttpTooLarge>()),
      );
      expect(written, declared ? isEmpty : [1, 2]);
      expect(logs.last, endsWith('bytes=${declared ? 0 : 4} error=too_large'));
    }
  });

  for (final cause in ['cancel', 'timeout', 'idleTimeout']) {
    test('$cause 中断连接，等待正在进行的写盘与异步清理，后续块绝不写入', () async {
      final cancel = Completer<void>();
      final writing = Completer<void>();
      final ready = Completer<void>();
      final cancelled = Completer<void>();
      final cleaned = Completer<void>();
      final source = StreamController<List<int>>(
        onCancel: () async {
          cancelled.complete();
          await cleaned.future;
        },
      );
      final transport = _Transport(source);
      final kernel = CampusHttp('sample', client: transport);
      final written = <int>[];
      var returned = false;
      const short = Duration(milliseconds: 80);
      final pending = kernel
          .sendStream(
            'GET',
            _uri,
            limit: 8,
            timeout: cause == 'timeout' ? short : _timeout,
            idleTimeout: cause == 'idleTimeout' ? short : null,
            cancel: cancel.future,
            onHeaders: (_) => _accept,
            onChunk: (chunk) async {
              if (!ready.isCompleted) ready.complete();
              await writing.future;
              written.addAll(chunk);
            },
          )
          .whenComplete(() => returned = true);
      final check = expectLater(
        pending,
        throwsA(cause == 'cancel' ? isA<http.RequestAbortedException>() : isA<TimeoutException>()),
      );
      source.add([1, 2]);
      source.add([3]);
      await ready.future;
      if (cause == 'cancel') cancel.complete();
      await transport.aborted.future.timeout(_timeout);
      await cancelled.future.timeout(_timeout);
      expect(returned, isFalse);
      expect(written, isEmpty);
      writing.complete();
      await Future<void>.delayed(Duration.zero);
      expect(returned, isFalse);
      cleaned.complete();
      await check;
      await source.close();
      expect(written, [1, 2]);
      expect(logs.single, endsWith('bytes=2 error=${cause == 'cancel' ? 'cancelled' : 'timeout'}'));
    });
  }

  test('超时前还未收到响应头，迟到的响应只能取消订阅', () async {
    final response = Completer<http.StreamedResponse>();
    final kernel = CampusHttp('sample', client: MockClient.streaming((_, _) => response.future));
    var callbacks = 0;
    await expectLater(
      kernel.sendStream(
        'GET',
        _uri,
        limit: 4,
        timeout: const Duration(milliseconds: 40),
        onHeaders: (_) {
          callbacks++;
          return _accept;
        },
        onChunk: (_) => callbacks++,
      ),
      throwsA(isA<TimeoutException>()),
    );
    final cancelled = Completer<void>();
    final source = StreamController<List<int>>(onCancel: cancelled.complete);
    response.complete(http.StreamedResponse(source.stream, 200));
    await cancelled.future.timeout(_timeout);
    expect(callbacks, 0);
    await source.close();
  });

  test('异步验头期间取消仍等验头收尾，不再开始写入', () async {
    final ready = Completer<void>(), resume = Completer<void>(), cancel = Completer<void>();
    late final _Transport transport;
    var cancelledBeforeAbort = false;
    final source = StreamController<List<int>>(onCancel: () {
      cancelledBeforeAbort = !transport.aborted.isCompleted;
    })..add([1]);
    transport = _Transport(source);
    var returned = false;
    final pending = CampusHttp('sample', client: transport)
        .sendStream(
          'GET',
          _uri,
          timeout: _timeout,
          limit: 1,
          cancel: cancel.future,
          onHeaders: (_) async {
            ready.complete();
            await resume.future;
            return _accept;
          },
          onChunk: (_) => fail('不应写盘'),
        )
        .whenComplete(() => returned = true);
    final check = expectLater(pending, throwsA(isA<http.RequestAbortedException>()));
    await ready.future;
    cancel.complete();
    await transport.aborted.future;
    expect(returned, isFalse);
    expect(cancelledBeforeAbort, isTrue, reason: 'IOClient 必须在 abortTrigger 生效前取消原始连接的订阅');
    resume.complete();
    await check;
    await source.close();
  });

  test('订阅后一直无正文，忽略 abort 的底层也会被取消', () async {
    final cancelled = Completer<void>();
    final source = StreamController<List<int>>(onCancel: cancelled.complete);
    final kernel = _kernel(source.stream);
    await expectLater(
      kernel.sendStream(
        'GET',
        _uri,
        timeout: _timeout,
        limit: 4,
        idleTimeout: const Duration(milliseconds: 50),
        onHeaders: (_) => _accept,
        onChunk: (_) => fail('无正文'),
      ),
      throwsA(isA<TimeoutException>()),
    );
    expect(cancelled.isCompleted, isTrue);
    await source.close();
  });

  test('响应头拒绝异常、写盘失败与订阅清理失败均传给调用方', () async {
    for (final stage in ['headers', 'write', 'cleanup']) {
      final source = StreamController<List<int>>(
        onCancel: () async {
          if (stage == 'cleanup') throw StateError(stage);
        },
      )..add([1]);
      final kernel = _kernel(source.stream);
      await expectLater(
        kernel.sendStream(
          'GET',
          _uri,
          timeout: _timeout,
          limit: 4,
          onHeaders: (_) => switch (stage) {
            'headers' => throw StateError(stage),
            'cleanup' => _reject,
            _ => _accept,
          },
          onChunk: (_) async => throw StateError(stage),
        ),
        throwsStateError,
      );
      await source.close();
    }
  });

  test('旧 collect 返回空数组仍记录实收数据', () async {
    final kernel = CampusHttp('sample', client: MockClient((_) async => http.Response('abc', 200)));
    final response = await kernel.send(
      'GET',
      _uri,
      timeout: _timeout,
      limit: 3,
      collect: (stream, limit) async {
        await stream.drain<void>();
        return [];
      },
    );
    expect(response.bodyBytes, isEmpty);
    expect(logs.single, endsWith('bytes=3'));
  });

  test('同步验头和最后一块阻塞导致计时器延后，也不能绕过总时限或空闲时限', () async {
    const budget = Duration(milliseconds: 20);
    void block() {
      final watch = Stopwatch()..start();
      while (watch.elapsed < budget) {}
    }

    for (final head in [false, true]) {
      var writes = 0;
      final kernel = _kernel(Stream.value([1]));
      await expectLater(
        kernel.sendStream(
          'GET',
          _uri,
          timeout: head ? budget : _timeout,
          idleTimeout: head ? null : budget,
          limit: 4,
          onHeaders: (_) {
            if (head) block();
            return _accept;
          },
          onChunk: (_) {
            writes++;
            if (!head) block();
          },
        ),
        throwsA(isA<TimeoutException>()),
      );
      expect(writes, head ? 0 : 1);
    }
  });
}
