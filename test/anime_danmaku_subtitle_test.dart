import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart' show RenderRepaintBoundary;
import 'package:flutter_test/flutter_test.dart';
import 'package:superxd/domain/anime_danmaku_models.dart';
import 'package:superxd/domain/anime_subtitle_parser.dart';
import 'package:superxd/toolbox/cinema/anime/danmaku/anime_danmaku_engine.dart';

void main() {
  _subtitleTests();
  _danmakuTests();
  _overlayTests();
}

void _subtitleTests() {
  const sample = '1\n00:00:01,000 --> 00:00:02,000\n开场\n\n';

  group('字幕格式', () {
    test('SRT 识别 BOM、CRLF 与最后一条无空行的字幕', () {
      final track = AnimeSubtitleParser.parse(
        '\uFEFF1\r\n01:02:03,004 --> 01:02:04,005\r\n上行\r\n下行',
      );
      expect(track.format, AnimeSubtitleFormat.srt);
      final cue = track.cues.single;
      expect(cue.startMs, 3723004);
      expect(cue.end, const Duration(milliseconds: 3724005));
      expect(cue.text, '上行\n下行');
    });

    test('SRT 时间倒置、空正文、损坏的时间行不会吞掉后续字幕', () {
      final track = AnimeSubtitleParser.parse(
        '1\n00:00:03,000 --> 00:00:02,000\n倒序\n\n'
        '2\n00:00:02,000 --> 00:00:03,000\n\n'
        '3\n不是时间 --> 00:00:03,000\n无效\n\n$sample',
      );
      expect(track.cues.single.text, '开场');
    });

    test('WebVTT 保留 cue settings，清除语音、样式和基本 HTML 标记', () {
      final track = AnimeSubtitleParser.parse('''
WEBVTT 合成字幕

cue-1
00:01.200 --> 00:04.250 line:80% position:50% align:center
<v 旁白><c.blue>你好</c></v>
<b>A &amp; B</b> &lt;3
''');
      expect(track.format, AnimeSubtitleFormat.webVtt);
      final cue = track.cues.single;
      expect(cue.start, const Duration(milliseconds: 1200));
      expect(cue.endMs, 4250);
      expect(cue.settings, {
        'line': '80%',
        'position': '50%',
        'align': 'center',
      });
      expect(cue.text, '你好\nA & B <3');
    });

    test('WebVTT 跳过 NOTE 中的伪时间行及 STYLE、REGION 块', () {
      final track = AnimeSubtitleParser.parse('''
WEBVTT

NOTE 注释
00:00.001 --> 00:00.002
忽略

STYLE
::cue { color: lime }

REGION
id:bottom

01:00:01.001 --> 01:00:02.002 region:bottom
正文
''');
      expect(track.cues.single.startMs, 3601001);
      expect(track.cues.single.settings['region'], 'bottom');
      expect(track.cues.single.text, '正文');
    });

    test('ASS 只解析 Events 的 Dialogue，保留逗号并分离标签、换行', () {
      final track = AnimeSubtitleParser.parse(r'''
[Script Info]
ScriptType: v4.00+
Dialogue: 0,0:00:00.00,0:00:01.00,忽略
[Events]
Format: Layer, Start, End, Text
Comment: 0,0:00:01.20,0:00:04.34,忽略
Dialogue: 0,0:00:01.20,0:00:04.34,{\i1}A,B{\i0}\N下一行
''');
      expect(track.format, AnimeSubtitleFormat.ass);
      final cue = track.cues.single;
      expect([cue.startMs, cue.endMs], [1200, 4340]);
      expect(cue.text, 'A,B\n下一行');
      expect(cue.tags, [r'\i1', r'\i0']);
    });

    test('SSA 依照重排的 Format 映射时间和文本列', () {
      final track = AnimeSubtitleParser.parse(
        '[Events]\nFormat: Marked, End, Start, Style, Text\n'
        'Dialogue: Marked=0,1:00:09.10,1:00:02.07,Default,第一句,第二句',
        format: AnimeSubtitleFormat.ssa,
      );
      expect(track.format, AnimeSubtitleFormat.ssa);
      final cue = track.cues.single;
      expect([cue.startMs, cue.endMs], [3602070, 3609100]);
      expect(cue.text, '第一句,第二句');
    });
  });

  group('字幕查询和预算', () {
    test('时间范围左闭右开，换句瞬间只出现下一句', () {
      final track = AnimeSubtitleParser.parse(
        '${sample}2\n00:00:02,000 --> 00:00:03,000\n结尾',
      );
      expect(track.activeAtMs(999), isEmpty);
      expect(track.activeAt(const Duration(seconds: 1)).single.text, '开场');
      expect(track.activeAtMs(2000).single.text, '结尾');
      expect(track.activeAtMs(3000), isEmpty);
    });

    test('字幕按起点排序，跨越大量短句的长字幕在前后 seek 时均能命中', () {
      final track = AnimeSubtitleParser.parse(
        '${sample * 64}2\n00:00:00,000 --> 00:00:20,000\n长句',
      );
      expect(track.cues.first.text, '长句');
      expect(track.activeAtMs(19000).single.text, '长句');
      final overlapping = track.activeAtMs(1500);
      expect(overlapping, hasLength(65));
      expect(overlapping.first.text, '长句');
      expect(track.activeAtMs(20000), isEmpty);
    });

    test('交错长短字幕二分查询逐点对照全量筛选', () {
      String time(int ms) => '00:00:00,${ms.toString().padLeft(3, '0')}';
      final data = StringBuffer();
      for (var i = 99; i >= 0; i--) {
        final start = i * 7;
        final end = start + 1 + (i * 41) % 257;
        data.writeln('$i\n${time(start)} --> ${time(end)}\n句$i\n');
      }
      final track = AnimeSubtitleParser.parse(data.toString());
      expect(track.cues, hasLength(100));
      for (var t = 0; t < 1000; t += 11) {
        final matches = track.cues.where((c) => c.startMs <= t && t < c.endMs);
        expect(
          track.activeAtMs(t).map((c) => c.text),
          orderedEquals(matches.map((c) => c.text)),
          reason: '查询时间 $t ms',
        );
      }
    });

    test('正偏移延后，调至负偏移时立即生效且不改动原始时轴', () {
      final track = AnimeSubtitleParser.parse(sample, offsetMs: 321);
      expect(track.activeAtMs(1320), isEmpty);
      expect(track.activeAtMs(1321).single.text, '开场');
      track.offsetMs = -210;
      expect(track.activeAtMs(790).single.text, '开场');
      expect(track.activeAtMs(1790), isEmpty);
      expect(track.cues.single.startMs, 1000);
    });

    test('偏移修改会使缓存失效，即使新时间仍处在旧查询窗口', () {
      final track = AnimeSubtitleParser.parse(sample, offsetMs: 100);
      expect(track.activeAtMs(900), isEmpty);
      track.offsetMs = -100;
      expect(track.activeAtMs(900).single.text, '开场');
    });

    test('初始化和调整偏移均限制在正负 30 秒', () {
      final track = AnimeSubtitleParser.parse(sample, offsetMs: 30001);
      expect(track.offsetMs, 30000);
      track.offsetMs = -99999;
      expect(track.offsetMs, -30000);
    });

    test('以 UTF-8 字节数执行 4 MiB 预算', () {
      final input = '$sample${'界' * (4 * 1024 * 1024 ~/ 3)}';
      expect(() => AnimeSubtitleParser.parse(input), throwsFormatException);
    });

    test('第 50001 条字幕越界，拒收整条轨道', () {
      expect(
        () => AnimeSubtitleParser.parse(sample * 50001),
        throwsFormatException,
      );
    });
  });
}

void _danmakuTests() {
  group('弹幕导入', () {
    test('DanDanPlay v2 还原毫秒、模式、RGB 颜色与三种来源', () {
      final items = AnimeDanmakuParser.parseDanDanPlay('''
{"comments":[
  {"p":"2.000,5,255,[Gamer]","m":"顶"},
  {"p":"1.250,1,16777215,[BiliBili]","m":"滚"},
  {"p":"1.500,4,16711680,[]","m":"底"}
]}''');
      expect(items.map((i) => i.timeSec), [1.25, 1.5, 2]);
      expect(items.map((i) => i.text), ['滚', '底', '顶']);
      expect(items.map((i) => i.mode), [
        AnimeDanmakuMode.scroll,
        AnimeDanmakuMode.bottom,
        AnimeDanmakuMode.top,
      ]);
      expect(items.map((i) => i.source), [
        AnimeDanmakuSource.bilibili,
        AnimeDanmakuSource.danDan,
        AnimeDanmakuSource.gamer,
      ]);
      expect(items.map((i) => i.colorArgb), [
        0xffffffff,
        0xffff0000,
        0xff0000ff,
      ]);
    });

    test('剔除畸形条目、非有限时刻与负时刻，保留同秒原始顺序', () {
      final items = AnimeDanmakuParser.parseDanDanPlay('''
{"comments":[
  null, {}, {"p":"NaN,1,0,[]","m":"一"},
  {"p":"Infinity,1,0,[]","m":"二"},
  {"p":"-1,1,0,[]","m":"三"},
  {"p":"0,1,0,[]","m":"甲"},
  {"p":"0,1,0,[]","m":"乙"}
]}''');
      expect(items.map((i) => i.text), ['甲', '乙']);
      expect(items.first.colorArgb, 0xff000000);
    });

    test('XML 第四列为颜色，解码实体并支持单双引号', () {
      final items = AnimeDanmakuParser.parseBilibiliXml('''
<?xml version="1.0"?>
<i>
  <d p="2,4,25,65280,0,0,ab,1">A &amp; B &#x2605;</d>
  <d p='1.2,5,18,255,0,0,cd,2'>&lt;字&gt;</d>
</i>''');
      expect(items.map((i) => i.text), ['<字>', 'A & B ★']);
      expect(items.map((i) => i.timeSec), [1.2, 2]);
      expect(items.map((i) => i.mode), [
        AnimeDanmakuMode.top,
        AnimeDanmakuMode.bottom,
      ]);
      expect(items.map((i) => i.colorArgb), [0xff0000ff, 0xff00ff00]);
      expect(
        items.map((i) => i.source),
        everyElement(AnimeDanmakuSource.bilibili),
      );
    });

    test('XML 的 CDATA 保留字面内容，跳过字段缺失的弹幕', () {
      final items = AnimeDanmakuParser.parseBilibiliXml(
        '<i><d p="错误">跳过</d>'
        '<d p="3,1,18,1,0,0,a,1"><![CDATA[<A>&amp;]]></d></i>',
      );
      expect(items.single.text, '<A>&amp;');
      expect(items.single.mode, AnimeDanmakuMode.scroll);
    });

    test('离线缓存兼容 danmakus 包裹与旧版评论数组', () {
      const list = '[{"m":"本地回放","p":"9.75,4,255,[Gamer]"}]';
      for (final data in [list, '{"danDanBangumiID":42,"danmakus":$list}']) {
        final item = AnimeDanmakuParser.parseCache(data).single;
        expect(item.timeSec, 9.75);
        expect(item.source, AnimeDanmakuSource.gamer);
        expect(item.mode, AnimeDanmakuMode.bottom);
        expect(item.text, '本地回放');
      }
    });

    test('本机和房间弹幕缓存往返保留颜色、模式及自发标记', () {
      const items = [
        AnimeDanmakuItem(timeSec: 0, text: '本机', selfSend: true),
        AnimeDanmakuItem(
          timeSec: 1.5,
          text: '房间',
          colorArgb: 0xff102030,
          mode: AnimeDanmakuMode.top,
          source: AnimeDanmakuSource.room,
        ),
      ];
      final json = jsonEncode(items);
      final result = AnimeDanmakuParser.parseCache(json);
      expect(result.first.selfSend, isTrue);
      expect(result.first.source, AnimeDanmakuSource.local);
      expect(result.last.source, AnimeDanmakuSource.room);
      expect(result.last.mode, AnimeDanmakuMode.top);
      expect(result.last.colorArgb, 0xff102030);
      expect(result.last.timeSec, 1.5);
      expect(result.last.text, '房间');
    });

    test('截断的 JSON 不当作空列表', () {
      expect(
        () => AnimeDanmakuParser.parseDanDanPlay('{"comments":['),
        throwsFormatException,
      );
      expect(() => AnimeDanmakuParser.parseCache('['), throwsFormatException);
    });

    test('超过 16 MiB 的合法 XML、JSON 直接拒收', () {
      final padding = ' ' * (16 * 1024 * 1024);
      expect(
        () => AnimeDanmakuParser.parseBilibiliXml('<i>$padding</i>'),
        throwsFormatException,
      );
      expect(
        () => AnimeDanmakuParser.parseCache('[$padding]'),
        throwsFormatException,
      );
    });

    test('100001 条缓存越界，即使正文和时间完全相同也不能跳过预算', () {
      const row = '{"p":"1,1,1,[]","m":"同"}';
      final data = '[${'$row,' * 100000}$row]';
      expect(() => AnimeDanmakuParser.parseCache(data), throwsFormatException);
    });
  });

  group('弹幕屏蔽', () {
    test('弹幕 JSON 格式错误不向日志传递原文', () {
      expect(
        () => AnimeDanmakuParser.parseDanDanPlay('{"private":"内容",}'),
        throwsA(
          isA<FormatException>().having((e) => e.source, 'source', isNull),
        ),
      );
    });

    test('孤立反斜线与重复分组不会进入匹配热路径', () {
      final shield = AnimeDanmakuShield([r'/abc\/', '/(a+)+b/', '正常过滤']);
      expect(shield.errors, hasLength(2));
      expect(shield.blocks('a' * 1000), isFalse);
      expect(shield.blocks('正常过滤'), isTrue);
    });

    test('XML 不展开文档声明并忽略注释中的伪弹幕', () {
      const row = '<d p="1,1,25,123">弹幕</d>';
      expect(
        () => AnimeDanmakuParser.parseBilibiliXml('<!DOCTYPE i><i>$row</i>'),
        throwsFormatException,
      );
      final items = AnimeDanmakuParser.parseBilibiliXml(
        '<i><!-- $row -->$row</i>',
      );
      expect(items.single.text, '弹幕');
    });

    test('普通关键词统一全半角、大小写、标点和空白', () {
      final shield = AnimeDanmakuShield([' AbＣ ']);
      expect(shield.errors, isEmpty);
      expect(shield.blocks('前面Ａ b，C后面'), isTrue);
      expect(shield.blocks('前面AB后面'), isFalse);
    });

    test('正则按原文匹配，重复使用同一组规则', () {
      final shield = AnimeDanmakuShield([r'/^第\d+集$/']);
      expect(shield.errors, isEmpty);
      for (var i = 1; i <= 50; i++) {
        expect(shield.blocks('第$i集'), isTrue);
      }
      expect(shield.blocks('下一集'), isFalse);
      expect(shield.blocks('接着第1集'), isFalse);
    });

    test('非法语法和高风险嵌套量词在构造时报告，合法规则仍然生效', () {
      final shield = AnimeDanmakuShield(['/([/', '/(a+)+/', '保密']);
      expect(shield.errors, hasLength(2));
      expect(shield.blocks('保密内容'), isTrue);
      expect(shield.blocks('普通内容'), isFalse);
      expect(shield.errors, hasLength(2));
    });

    test('超过 64 字符的表达式不参与匹配', () {
      final body = 'a' * 65;
      final shield = AnimeDanmakuShield(['/$body/']);
      expect(shield.errors, hasLength(1));
      expect(shield.blocks(body), isFalse);
    });

    test('超过 200 条的规则不进入热路径', () {
      final shield = AnimeDanmakuShield([
        for (var i = 0; i < 200; i++) '第$i条',
        '越界',
      ]);
      expect(shield.errors, isNotEmpty);
      expect(shield.blocks('第199条'), isTrue);
      expect(shield.blocks('越界'), isFalse);
    });
  });

  group('弹幕去重', () {
    test('同模式跨来源合并，保留首条颜色、时间、滚动轨道和全部来源', () {
      final item = AnimeDanmakuDedup.merge(const [
        AnimeDanmakuItem(
          timeSec: 6,
          text: 'ａ　Ｂ，Ｃ',
          source: AnimeDanmakuSource.gamer,
          selfSend: true,
        ),
        AnimeDanmakuItem(
          timeSec: 1,
          text: 'ABC',
          source: AnimeDanmakuSource.danDan,
          colorArgb: 0xffcc3300,
        ),
      ]).single;
      expect(item.text, 'ABC ×2');
      expect(item.timeSec, 1);
      expect(item.colorArgb, 0xffcc3300);
      expect(item.source, AnimeDanmakuSource.danDan);
      expect(item.mode, AnimeDanmakuMode.scroll);
      expect(item.selfSend, isTrue);
      final cached = AnimeDanmakuParser.parseCache(jsonEncode([item])).single;
      expect(cached.sources, item.sources);
      expect(item.sources, {
        AnimeDanmakuSource.danDan,
        AnimeDanmakuSource.gamer,
      });
    });

    test('同文案跨轨道独立合并，关闭顶部仍能保留底部和滚动弹幕', () {
      final items = AnimeDanmakuDedup.merge([
        for (final mode in AnimeDanmakuMode.values)
          for (var i = 0; i < 2; i++)
            AnimeDanmakuItem(timeSec: i.toDouble(), text: '精彩', mode: mode),
      ]);
      expect(
        items.map((i) => i.mode),
        unorderedEquals(AnimeDanmakuMode.values),
      );
      expect(items.map((i) => i.text), everyElement('精彩 ×2'));
    });

    test('相邻五秒连续合并，多一毫秒另开一组', () {
      final items = AnimeDanmakuDedup.merge([
        for (final t in [0.0, 5.0, 10.0, 15.001])
          AnimeDanmakuItem(timeSec: t, text: '继续'),
      ]);
      expect(items.map((i) => i.timeSec), [0, 15.001]);
      expect(items.map((i) => i.text), ['继续 ×3', '继续']);
    });

    test('压缩重复字符用于匹配，显示仍采用首条原文', () {
      final items = AnimeDanmakuDedup.merge(const [
        AnimeDanmakuItem(timeSec: 0, text: '哈哈哈哈哈'),
        AnimeDanmakuItem(timeSec: 1, text: '哈哈哈'),
      ]);
      expect(items.single.text, '哈哈哈哈哈 ×2');
    });
  });

  group('DanDanPlay 请求签名', () {
    // 合成向量由 Python hashlib 独立生成，固定 Unix 秒和 UTF-8 字节顺序。
    const signer = AnimeDanDanSigner(appId: 'test-app', appSecret: 'test-only');
    const timestamp = 1700000000;

    test('固定路径生成四项请求头', () {
      expect(signer.enabled, isTrue);
      expect(signer.headers('/api/v2/comment/123', timestamp: timestamp), {
        'X-Auth': '1',
        'X-AppId': 'test-app',
        'X-Timestamp': '1700000000',
        'X-Signature': 'EyzTjJhfob/+roN3fWpaK+Gsxep6RAqEi9alaNiPj2U=',
      });
    });

    test('域名、查询参数和片段均不参与签名', () {
      final headers = signer.headers(
        'https://anime.example.test/api/v2/search/episodes?anime=A#fragment',
        timestamp: timestamp,
      );
      expect(
        headers['X-Signature'],
        '6SksQRyZkiLfGuVux5DlxYG2VzIig8hfPgKAKguZ+P8=',
      );
    });

    test('任一凭据缺失或只有空白时不发鉴权头', () {
      for (final disabled in const [
        AnimeDanDanSigner(),
        AnimeDanDanSigner(appId: 'test-app'),
        AnimeDanDanSigner(appSecret: 'test-only'),
        AnimeDanDanSigner(appId: ' ', appSecret: 'test-only'),
      ]) {
        expect(disabled.enabled, isFalse);
        expect(
          disabled.headers('/api/v2/comment/123', timestamp: timestamp),
          isEmpty,
        );
      }
    });
  });
}

Widget _danmakuView(AnimeDanmakuController controller, {bool enabled = true}) =>
    Directionality(
      textDirection: TextDirection.ltr,
      child: Center(
        child: SizedBox(
          width: 640,
          height: 360,
          child: TickerMode(
            enabled: enabled,
            child: AnimeDanmakuOverlay(controller: controller),
          ),
        ),
      ),
    );

Future<AnimeDanmakuController> _playDanmaku(
  WidgetTester tester,
  List<AnimeDanmakuItem> items, {
  AnimeDanmakuConfig? config,
  AnimeDanmakuShield? shield,
  double rate = 1,
}) async {
  final start = tester.binding.clock.now();
  final clock = AnimeMediaClock(
    now: () => tester.binding.clock.now().difference(start),
  )..update(playing: true, playbackRate: rate);
  addTearDown(clock.dispose);
  final controller = AnimeDanmakuController(
    clock: clock,
    items: items,
    config: config,
    shield: shield,
  );
  addTearDown(controller.dispose);
  await tester.pumpWidget(_danmakuView(controller));
  await tester.pump();
  return controller;
}

void _expectNoTicker(WidgetTester tester, AnimeDanmakuController controller) {
  expect(controller.isTickerActive, isFalse);
  expect(tester.binding.transientCallbackCount, 0);
}

void _overlayTests() {
  group('媒体时钟', () {
    var now = Duration.zero;
    late AnimeMediaClock clock;
    setUp(() {
      now = Duration.zero;
      clock = AnimeMediaClock(now: () => now);
      addTearDown(clock.dispose);
    });

    test('播放器还没到下一次 250ms 轮询，120Hz 各帧已按微秒推进', () {
      clock.update(position: const Duration(seconds: 2), playing: true);
      for (var i = 1; i <= 30; i++) {
        now = Duration(microseconds: (i * 1000000 / 120).round());
        expect(clock.position, const Duration(seconds: 2) + now);
      }
    });

    test('暂停时冻结插值位置，恢复不计等待时间', () {
      clock.update(playing: true);
      now = const Duration(milliseconds: 333);
      clock.update(playing: false);
      now += const Duration(seconds: 8);
      expect(clock.position, const Duration(milliseconds: 333));
      clock.update(playing: true);
      now += const Duration(milliseconds: 67);
      expect(clock.position, const Duration(milliseconds: 400));
    });

    test('缓冲时接受新锚点，暂停后缓冲结束仍保持冻结', () {
      clock.update(playing: true, buffering: true);
      now += const Duration(seconds: 3);
      expect(clock.advancing, isFalse);
      expect(clock.position, Duration.zero);
      clock.update(position: const Duration(milliseconds: 80), playing: false);
      clock.update(buffering: false);
      now += const Duration(seconds: 3);
      expect(clock.position, const Duration(milliseconds: 80));
    });

    test('倍速变化仅作用于新锚点之后的时间', () {
      clock.update(playing: true, playbackRate: 1.5);
      now += const Duration(milliseconds: 200);
      clock.update(playbackRate: .5);
      now += const Duration(milliseconds: 200);
      expect(clock.position, const Duration(milliseconds: 400));
    });

    test('2 倍速恰差 3 秒不清屏，正反向多 1 微秒都触发跳转', () {
      clock.update(playing: true, playbackRate: 2);
      now = const Duration(milliseconds: 500);
      expect(clock.update(position: const Duration(seconds: 4)), isFalse);
      expect(
        clock.update(position: const Duration(microseconds: 7000001)),
        isTrue,
      );
      expect(clock.update(position: const Duration(seconds: 4)), isTrue);
    });

    test('显式微跳转或切源即使间隔很短也要通知清屏', () {
      clock.update(playing: true);
      expect(
        clock.update(position: const Duration(milliseconds: 1), seek: true),
        isTrue,
      );
      expect(
        clock.update(position: Duration.zero, sourceChanged: true),
        isTrue,
      );
      expect(clock.position, Duration.zero);
    });
  });

  group('弹幕配置', () {
    test('输入越界时限制字号、透明度、区域、时长与偏移', () {
      final low = AnimeDanmakuConfig(
        fontSize: 1,
        opacity: 0,
        area: 0,
        durationSec: 1,
        offsetSec: -200,
      );
      final high = AnimeDanmakuConfig(
        fontSize: 60,
        opacity: 2,
        area: 2,
        durationSec: 20,
        offsetSec: 200,
      );
      expect(
        [low.fontSize, low.opacity, low.area, low.durationSec, low.offsetSec],
        [10, .1, .125, 2, -180],
      );
      expect(
        [
          high.fontSize,
          high.opacity,
          high.area,
          high.durationSec,
          high.offsetSec,
        ],
        [48, 1, 1, 16, 180],
      );
    });
  });

  const top = AnimeDanmakuMode.top;
  const bottom = AnimeDanmakuMode.bottom;
  AnimeDanmakuItem line(
    String text, [
    double time = 0,
    AnimeDanmakuMode mode = AnimeDanmakuMode.scroll,
  ]) => AnimeDanmakuItem(text: text, timeSec: time, mode: mode);

  group('弹幕调度', () {
    testWidgets('暂停调字号保留滚动行程且不启动帧回调', (tester) async {
      final c = await _playDanmaku(tester, [line('正在滚动')]);
      await tester.pump(const Duration(seconds: 1));
      c.clock.update(playing: false);
      final before = c.snapshot.single.bounds;
      c.config = AnimeDanmakuConfig(fontSize: 30);
      await tester.pump();
      expect(c.activeCount, 1);
      final after = c.snapshot.single.bounds;
      expect(after.width, greaterThan(before.width));
      expect(after.left, lessThan(640));
      _expectNoTicker(tester, c);
    });

    testWidgets('没有数据不排帧，加载后恢复，清空后立即停帧', (tester) async {
      final c = await _playDanmaku(tester, []);
      _expectNoTicker(tester, c);
      c.setItems([line('第一条')]);
      await tester.pump();
      expect(c.activeCount, 1);
      expect(tester.binding.transientCallbackCount, 1);
      c.setItems([]);
      _expectNoTicker(tester, c);
      expect(c.activeCount, 0);
    });

    testWidgets('只有未来弹幕时不空转，定时唤醒后最后一条到期即停帧', (tester) async {
      final c = await _playDanmaku(tester, [
        line('稍后', 3),
      ], config: AnimeDanmakuConfig(durationSec: 2));
      _expectNoTicker(tester, c);
      await tester.pump(const Duration(milliseconds: 2999));
      _expectNoTicker(tester, c);
      await tester.pump(const Duration(milliseconds: 1));
      expect(c.activeCount, 1);
      expect(c.isTickerActive, isTrue);
      await tester.pump(const Duration(milliseconds: 2001));
      expect(c.activeCount, 0);
      _expectNoTicker(tester, c);
    });

    testWidgets('暂停和缓冲时冻结位置并立即停帧，恢复沿原轨道继续', (tester) async {
      final c = await _playDanmaku(tester, [line('滚动')]);
      await tester.pump(const Duration(milliseconds: 400));
      final before = c.snapshot.single.bounds;
      c.clock.update(playing: false);
      _expectNoTicker(tester, c);
      await tester.pump(const Duration(seconds: 4));
      expect(c.snapshot.single.bounds, before);
      c.clock.update(playing: true, buffering: true);
      _expectNoTicker(tester, c);
      await tester.pump(const Duration(seconds: 4));
      expect(c.snapshot.single.bounds, before);
      c.clock.update(buffering: false);
      await tester.pump(const Duration(milliseconds: 200));
      expect(c.snapshot.single.bounds.left, lessThan(before.left));
    });

    testWidgets('隐藏和卸载均取消帧回调，卸载后不再被时钟唤醒', (tester) async {
      final c = await _playDanmaku(tester, [line('首条')]);
      expect(c.isTickerActive, isTrue);
      c.visible = false;
      _expectNoTicker(tester, c);
      c.visible = true;
      c.setItems([line('下一条')]);
      await tester.pump();
      expect(c.isTickerActive, isTrue);
      await tester.pumpWidget(const SizedBox.shrink());
      c.clock.update(position: Duration.zero, seek: true);
      _expectNoTicker(tester, c);
    });

    testWidgets('TickerMode 关闭时实际帧回调归零', (tester) async {
      final c = await _playDanmaku(tester, [line('滚动')]);
      expect(tester.binding.transientCallbackCount, 1);
      await tester.pumpWidget(_danmakuView(c, enabled: false));
      expect(tester.binding.transientCallbackCount, 0);
    });

    testWidgets('控制器销毁释放缓存并停止活跃帧', (tester) async {
      final clock = AnimeMediaClock(now: () => Duration.zero)
        ..update(playing: true);
      addTearDown(clock.dispose);
      final c = AnimeDanmakuController(clock: clock, items: [line('活跃')]);
      await tester.pumpWidget(_danmakuView(c));
      await tester.pump();
      expect(c.isTickerActive, isTrue);
      expect(c.cachedTextCount, greaterThan(0));
      c.dispose();
      expect(c.cachedTextCount, 0);
      _expectNoTicker(tester, c);
      await tester.pumpWidget(const SizedBox.shrink());
      expect(tester.takeException(), isNull);
    });

    testWidgets('自动前跳和显式回退只发落点弹幕，不补发途经区间', (tester) async {
      final c = await _playDanmaku(tester, [
        line('终点', 6),
        line('起点'),
        line('经过', 1),
        line('回退', 5.5),
      ]);
      expect(c.snapshot.single.item.text, '起点');
      c.clock.update(position: const Duration(seconds: 6));
      await tester.pump();
      expect(c.snapshot.single.item.text, '终点');
      c.clock.update(position: const Duration(milliseconds: 5500), seek: true);
      await tester.pump();
      expect(c.snapshot.single.item.text, '回退');
    });

    testWidgets('切源撤销旧列表与定时唤醒，不在新视频发旧弹幕', (tester) async {
      final c = await _playDanmaku(tester, [line('旧'), line('旧下一条', 2)]);
      expect(c.activeCount, 1);
      c.clock.update(position: Duration.zero, sourceChanged: true);
      _expectNoTicker(tester, c);
      await tester.pump(const Duration(seconds: 2));
      expect(c.activeCount, 0);
      c.setItems([line('新', 2)]);
      await tester.pump();
      expect(c.snapshot.single.item.text, '新');
    });

    testWidgets('正偏移推迟发射，等待期间跟随倍速调整唤醒时间', (tester) async {
      final c = await _playDanmaku(tester, [
        line('晚一秒'),
      ], config: AnimeDanmakuConfig(offsetSec: 1));
      _expectNoTicker(tester, c);
      await tester.pump(const Duration(milliseconds: 200));
      expect(c.activeCount, 0);
      c.clock.update(playbackRate: 2);
      await tester.pump(const Duration(milliseconds: 399));
      expect(c.activeCount, 0);
      await tester.pump(const Duration(milliseconds: 1));
      expect(c.activeCount, 1);
    });

    testWidgets('负偏移提前发射，轮询微调位置时不会重发', (tester) async {
      final c = await _playDanmaku(tester, [
        line('提前', 2),
      ], config: AnimeDanmakuConfig(offsetSec: -1, massive: true));
      await tester.pump(const Duration(seconds: 1));
      expect(c.activeCount, 1);
      c.clock.update(position: const Duration(milliseconds: 995));
      await tester.pump(const Duration(milliseconds: 15));
      expect(c.activeCount, 1);
    });

    for (final follow in [true, false]) {
      testWidgets('双倍速下显示时长按${follow ? "媒体" : "实际"}时间结算', (tester) async {
        final c = await _playDanmaku(
          tester,
          [line('随速')],
          rate: 2,
          config: AnimeDanmakuConfig(followSpeed: follow, durationSec: 4),
        );
        await tester.pump(const Duration(milliseconds: 2100));
        expect(c.activeCount, follow ? 0 : 1);
        await tester.pump(const Duration(seconds: 2));
        expect(c.activeCount, 0);
        _expectNoTicker(tester, c);
      });
    }
  });

  group('弹幕分轨与密度', () {
    testWidgets('播放中关闭顶部，滚动合并项保持行程和密度窗口', (tester) async {
      final c = await _playDanmaku(tester, [
        line('重复'),
        line('顶部', 0, top),
        line('太早', .5),
        line('下一条', 1),
        line('重复', 3),
      ], config: AnimeDanmakuConfig(deduplication: true, maxPerSecond: 2));
      await tester.pump(const Duration(milliseconds: 250));
      final before = c.snapshot.first.bounds.left;
      c.config = AnimeDanmakuConfig(
        top: false,
        deduplication: true,
        maxPerSecond: 2,
      );
      expect(c.snapshot.single.item.text, '重复 ×2');
      expect(c.snapshot.single.bounds.left, before);
      await tester.pump(const Duration(milliseconds: 250));
      expect(c.snapshot.single.item.text, '重复 ×2');
      await tester.pump(const Duration(milliseconds: 500));
      expect(c.snapshot.map((e) => e.item.text), ['重复 ×2', '下一条']);
    });

    testWidgets('并发滚动、置顶和置底独占各自槽位，固定项居中不移动', (tester) async {
      final c = await _playDanmaku(tester, [
        line('上', 0, top),
        line('下', 0, bottom),
        line('滚一'),
        line('滚二'),
        line('顶二', 0, top),
        line('底二', 0, bottom),
      ], config: AnimeDanmakuConfig(bottom: true));
      final initial = c.snapshot;
      expect(initial.map((e) => e.lane).toSet(), hasLength(6));
      await tester.pump(const Duration(seconds: 1));
      expect(c.activeCount, 6);
      for (final e in c.snapshot) {
        final before = initial.singleWhere((f) => f.item == e.item).bounds;
        if (e.item.mode == AnimeDanmakuMode.scroll) {
          expect(e.bounds.left, lessThan(before.left));
        } else {
          expect(e.bounds, before);
          expect(e.bounds.center.dx, closeTo(320, 1));
          expect(
            e.bounds.center.dy,
            e.item.mode == top ? lessThan(180) : greaterThan(180),
          );
        }
      }
    });

    testWidgets('短弹幕尾部已完全入屏，后发的宽弹幕仍可能追尾', (tester) async {
      final c = await _playDanmaku(tester, [line('短'), line('长' * 30, .7)]);
      await tester.pump(const Duration(milliseconds: 600));
      expect(c.snapshot.single.bounds.right, lessThan(640));
      await tester.pump(const Duration(milliseconds: 100));
      expect(c.activeCount, 2);
      expect(c.snapshot.first.lane, isNot(c.snapshot.last.lane));
      await tester.pump(const Duration(seconds: 3));
      expect(c.snapshot.first.bounds.overlaps(c.snapshot.last.bounds), isFalse);
    });

    testWidgets('最小显示区域仍保留一轨，避让字幕只能压缩行距', (tester) async {
      final c = await _playDanmaku(
        tester,
        [line('甲', 0, top), line('乙', 0, top)],
        config: AnimeDanmakuConfig(area: .125, fontSize: 48),
      );
      expect(c.snapshot.single.lane, 0);
      expect(c.snapshot.single.bounds.bottom, lessThanOrEqualTo(48 * 1.6));
      c.config = AnimeDanmakuConfig(area: .125, fontSize: 48, avoidBottomFraction: .84);
      final remaining = c.snapshot.single.bounds;
      expect(remaining.top, isNonNegative);
      expect(remaining.bottom, lessThanOrEqualTo(360 * .16));
      for (final avoid in [.9, 1.0]) {
        c.config = AnimeDanmakuConfig(area: .125, fontSize: 48, avoidBottomFraction: avoid);
        expect(c.noSpace, isTrue);
        expect(c.snapshot, isEmpty);
        _expectNoTicker(tester, c);
      }
      c.config = AnimeDanmakuConfig(area: .125, fontSize: 48);
      expect(c.noSpace, isFalse);
      expect(c.snapshot.single.lane, 0);
    });

    testWidgets('只有一轨时，同速且留足距离的两条滚动能安全复用', (tester) async {
      final c = await _playDanmaku(tester, [
        line('甲'),
        line('乙', 1),
      ], config: AnimeDanmakuConfig(area: .125, fontSize: 20));
      await tester.pump(const Duration(seconds: 1));
      expect(c.activeCount, 2);
      expect(c.snapshot.first.lane, c.snapshot.last.lane);
      expect(
        c.snapshot.first.bounds.right,
        lessThan(c.snapshot.last.bounds.left),
      );
    });

    testWidgets('单槽位固定项到期前阻断后来者，过期后释放槽位', (tester) async {
      final c = await _playDanmaku(
        tester,
        [line('首', 0, top), line('挤入', 1, bottom), line('新', 2, bottom)],
        config: AnimeDanmakuConfig(
          bottom: true,
          area: .125,
          fontSize: 20,
          durationSec: 2,
        ),
      );
      await tester.pump(const Duration(seconds: 1));
      expect(c.snapshot.single.item.text, '首');
      await tester.pump(const Duration(seconds: 1));
      expect(c.snapshot.single.item.text, '新');
    });

    testWidgets('字幕占据底部四分之一，密集置底也不能侵入', (tester) async {
      final c = await _playDanmaku(tester, [
        for (var i = 0; i < 18; i++) line('底部$i', 0, bottom),
      ], config: AnimeDanmakuConfig(bottom: true, avoidBottomFraction: .25));
      expect(c.activeCount, greaterThan(1));
      for (final e in c.snapshot) {
        expect(e.bounds.top, greaterThanOrEqualTo(0));
        expect(e.bounds.bottom, lessThanOrEqualTo(270));
      }
    });

    testWidgets('海量模式允许重叠，仍严格限制同屏总数', (tester) async {
      final c = await _playDanmaku(tester, [
        for (var i = 0; i < 60; i++) line('密集$i'),
      ], config: AnimeDanmakuConfig(massive: true, area: .125, maxOnScreen: 4));
      expect(c.activeCount, 4);
      expect(c.snapshot.map((e) => e.lane).toSet().length, lessThan(4));
    });

    testWidgets('滑动一秒限额不跨整秒重置，到期满一秒才补回', (tester) async {
      final c = await _playDanmaku(tester, [
        line('甲', .99),
        line('乙', 1.01),
        line('丙', 1.99),
      ], config: AnimeDanmakuConfig(massive: true, maxPerSecond: 1));
      await tester.pump(const Duration(milliseconds: 990));
      expect(c.snapshot.single.item.text, '甲');
      await tester.pump(const Duration(milliseconds: 20));
      expect(c.snapshot.single.item.text, '甲');
      await tester.pump(const Duration(milliseconds: 980));
      expect(c.snapshot.map((e) => e.item.text), ['甲', '丙']);
    });

    testWidgets('模式、来源和关键词过滤都不消耗限额', (tester) async {
      final c = await _playDanmaku(
        tester,
        [
          line('滚动'),
          line('顶部', 0, top),
          line('屏蔽词', 0, bottom),
          const AnimeDanmakuItem(
            text: '其他',
            mode: bottom,
            source: AnimeDanmakuSource.gamer,
            timeSec: 0,
          ),
          line('通过', 0, bottom),
        ],
        config: AnimeDanmakuConfig(
          top: false,
          scroll: false,
          bottom: true,
          sources: {AnimeDanmakuSource.local},
          maxPerSecond: 1,
        ),
        shield: AnimeDanmakuShield(['屏蔽']),
      );
      expect(c.snapshot.single.item.text, '通过');
    });

    testWidgets('合并滚动弹幕后即使顶部关闭仍能看到计数', (tester) async {
      final c = await _playDanmaku(tester, [
        line('重复'),
        line('重 复', 3),
      ], config: AnimeDanmakuConfig(top: false, deduplication: true));
      expect(c.snapshot.single.item.text, '重复 ×2');
      expect(c.snapshot.single.item.mode, AnimeDanmakuMode.scroll);
    });
  });

  group('弹幕绘制与缓存', () {
    final layer = find.byType(AnimeDanmakuOverlay);
    final boundary = find.descendant(
      of: layer,
      matching: find.byType(RepaintBoundary),
    );

    testWidgets('绘制层隔离重绘且不拦触摸，120Hz 帧只改变画面位置', (tester) async {
      final c = await _playDanmaku(tester, [line('滚动')]);
      final ignore = find.descendant(
        of: layer,
        matching: find.byType(IgnorePointer),
      );
      expect(tester.widget<IgnorePointer>(ignore).ignoring, isTrue);
      final paint = find.descendant(
        of: boundary,
        matching: find.byType(CustomPaint),
      );
      final widget = tester.widget<CustomPaint>(paint);
      final x = c.snapshot.single.bounds.left;
      await tester.pump(const Duration(microseconds: 8333));
      expect(c.snapshot.single.bounds.left, lessThan(x));
      expect(tester.widget<CustomPaint>(paint), same(widget));
    });

    testWidgets('彩色切换纯白与透明度实际作用到绘制像素', (tester) async {
      final c = await _playDanmaku(tester, [
        const AnimeDanmakuItem(
          timeSec: 0,
          text: 'M',
          mode: top,
          colorArgb: 0xffff0000,
        ),
      ], config: AnimeDanmakuConfig(strokeWidth: 0));
      Future<int?> strongestPixel() async {
        final box = tester.renderObject<RenderRepaintBoundary>(boundary);
        return tester.runAsync(() async {
          final image = await box.toImage();
          try {
            final data = (await image.toByteData())!;
            var rgba = 0;
            for (var i = 0; i < data.lengthInBytes; i += 4) {
              if (data.getUint8(i + 3) > (rgba & 255)) rgba = data.getUint32(i);
            }
            return rgba;
          } finally {
            image.dispose();
          }
        });
      }

      expect(await strongestPixel(), 0xff0000ff);
      c.config = AnimeDanmakuConfig(color: false, opacity: .5, strokeWidth: 0);
      await tester.pump();
      final white = (await strongestPixel())!;
      expect(white & 255, inInclusiveRange(127, 128));
      expect(white, (white & 255) * 0x01010101);
    });

    testWidgets('文本 LRU 淘汰旧条目，字体与描边更新后重新量宽', (tester) async {
      const limit = AnimeDanmakuController.textCacheCapacity;
      final c = await _playDanmaku(tester, [
        for (var i = 0; i < limit + 10; i++) line('不同$i', (i ~/ 20) * 3.0, top),
      ], config: AnimeDanmakuConfig(massive: true, durationSec: 2));
      for (var i = 0; i < (limit + 9) ~/ 20; i++) {
        await tester.pump(const Duration(seconds: 2));
        await tester.pump(const Duration(seconds: 1));
      }
      expect(c.cachedTextCount, limit);
      final oldWidth = c.snapshot.first.bounds.width;
      c.config = AnimeDanmakuConfig(
        massive: true,
        fontSize: 32,
        fontWeight: FontWeight.w800,
        strokeWidth: 2,
      );
      await tester.pump();
      expect(c.cachedTextCount, lessThan(limit));
      expect(c.snapshot.first.bounds.width, greaterThan(oldWidth));
    });
  });
}
