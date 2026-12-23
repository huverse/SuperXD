import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;

import 'package:superxd/theme/campus_loading.dart';

// 只让指定的读取首次断网、第二次挂起。重试的第一帧就应撤下旧错误，
// 加载提示淡入后仍只有一次重试，放行后的内容由各页面分别核对。
class ZhuliReadRetry {
  ZhuliReadRetry(this.path);
  final String path;
  final _response = Completer<void>();
  int _attempts = 0;

  Future<void> respond() async {
    if (++_attempts == 1) throw http.ClientException('模拟首次读取断网');
    await _response.future;
  }

  Future<void> retry(WidgetTester tester) async {
    expect(_attempts, 1);
    final error = tester.widget<CampusLoadError>(find.byType(CampusLoadError)).message;
    expect(find.text(error), findsOneWidget);
    await tester.tap(find.text('重试'));
    await tester.pump();
    expect(find.byType(CampusLoadError), findsNothing);
    expect(find.text(error), findsNothing);
    expect(find.text('重试'), findsNothing);
    expect(find.byType(CampusLoading), findsOneWidget);
    await tester.pump(campusLoadingDelay);
    for (var i = 0; i < 50 && _attempts < 2; i++) {
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 20)));
      await tester.pump();
    }
    expect(_attempts, 2);
    expect(find.text('正在读取'), findsOneWidget);
    expect(find.text('重试'), findsNothing);
    _response.complete();
  }
}
