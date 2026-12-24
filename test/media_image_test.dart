import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

import 'package:superxd/theme/campus_icons.dart';
import 'package:superxd/theme/campus_tokens.dart';
import 'package:superxd/toolbox/short_video/media_image.dart';

void main() {
  final png = base64Decode(
    'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8/x8AAwMCAO+/lN0AAAAASUVORK5CYII=',
  );
  testWidgets('图集按压层贴合圆角，失败时重试不触发预览也不自动循环请求', (tester) async {
    var calls = 0;
    var previews = 0;
    http.Client client() => MockClient((_) async {
      calls++;
      return calls == 1
          ? http.Response('unavailable', 503)
          : http.Response.bytes(png, 200);
    });
    await tester.pumpWidget(
      MaterialApp(
        home: Material(child: MediaImage(
          url: Uri.parse('https://cdn.example.com/image.png'),
          createClient: client,
          onTap: () => previews++,
        )),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('重试图片'), findsOneWidget);
    // 可点的操作都带图标。
    final retry = find.ancestor(of: find.text('重试图片'), matching: find.byWidgetPredicate((widget) => widget is ButtonStyleButton));
    expect(find.descendant(of: retry, matching: find.byType(CampusIcon)), findsOneWidget);
    expect(calls, 1);
    await tester.tap(find.text('重试图片'));
    await tester.pumpAndSettle();
    expect(calls, 2);
    expect(previews, 0);
    expect(find.byType(Image), findsOneWidget);
    final ink = find.descendant(of: find.byType(MediaImage), matching: find.byType(InkWell));
    final clip = find.ancestor(of: ink, matching: find.byType(ClipRRect));
    expect(tester.widget<ClipRRect>(clip).borderRadius, BorderRadius.circular(CampusGap.medium));
    expect(tester.getRect(ink), tester.getRect(find.byType(Image)));
    await tester.tap(ink);
    expect(previews, 1);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('图集支持公网 HTTP 非标准端口，跳转到内网时停止请求', (tester) async {
    for (final external in [true, false]) {
      final initial = Uri.parse('http://cdn.example.com:8080/image.png');
      final next = Uri.parse(external
          ? 'http://assets.example.com:8081/image.png'
          : 'http://192.168.1.2:8081/image.png');
      final requests = <Uri>[];
      await tester.pumpWidget(
        MaterialApp(
          home: Material(
            child: MediaImage(
              url: initial,
              createClient: () => MockClient((request) async {
                requests.add(request.url);
                if (request.url == initial) {
                  return http.Response('', 302, headers: {'location': next.toString()}, isRedirect: true);
                }
                return http.Response.bytes(png, 200);
              }),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(requests, [initial, if (external) next]);
      expect(find.byType(Image), external ? findsOneWidget : findsNothing);
      expect(find.text('重试图片'), external ? findsNothing : findsOneWidget);
      await tester.pumpWidget(const SizedBox());
    }
  });

  testWidgets('同一组件换图片时取消旧请求并忽略迟到响应', (tester) async {
    final oldResponse = Completer<http.Response>();
    final key = GlobalKey();
    http.Client client() => MockClient(
      (request) => request.url.path == '/old.png'
          ? oldResponse.future
          : Future.value(http.Response.bytes(png, 200)),
    );
    await tester.pumpWidget(
      MaterialApp(
        home: MediaImage(
          key: key,
          url: Uri.parse('https://cdn.example.com/old.png'),
          createClient: client,
        ),
      ),
    );
    await tester.pump();
    await tester.pumpWidget(
      MaterialApp(
        home: MediaImage(
          key: key,
          url: Uri.parse('https://cdn.example.com/new.png'),
          createClient: client,
        ),
      ),
    );
    await tester.pumpAndSettle();
    oldResponse.complete(http.Response('failure', 500));
    await tester.pumpAndSettle();
    expect(find.text('重试图片'), findsNothing);
    expect(find.byType(Image), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
  });
}
