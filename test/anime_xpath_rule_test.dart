import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:superxd/domain/anime_kazumi_rule.dart';
import 'package:superxd/domain/anime_xpath.dart';

void main() {
  _ruleTests();

  group('XPath 路径与节点', () {
    late final doc = parseAnimeHtml(
      '<main id="root">'
      '<ol id="first" class="list primary">'
      '<li id="a" class="item"><a href="/play/1" title="首集">甲</a></li>'
      '<li id="b" class="item hot"><a href="/play/2">乙<b>改</b>尾</a></li>'
      '<li id="c" class="item"><a title="">丙</a></li>'
      '</ol>'
      '<ol id="second" class="list">'
      '<li id="d"><a href="/info/1">甲</a></li>'
      '<li id="e"><a href="/play/4">丁</a></li>'
      '</ol>'
      '</main>',
    );
    late final first = queryNodes(doc, '//ol').first;
    late final middle = queryNodes(doc, '//li[@id="b"]').single;

    test('绝对路径逐级匹配，通配符仅匹配元素', () {
      expect(queryStrings(doc, '/html/body/main/*/@id'), ['first', 'second']);
      expect(queryNodes(doc, '/html/main'), isEmpty);
      expect(queryStrings(middle, './a/*'), ['改']);
    });

    test('当前节点、父节点和历史规则的单独双斜杠', () {
      expect(queryNodes(middle, '.').single, same(middle));
      expect(queryNodes(middle, '..').single, same(first));
      expect(queryNodes(middle, '//').single, same(middle));
      expect(queryNodes(doc, '..'), isEmpty);
    });

    test('子查询的 // 与 .// 均限于传入的线路', () {
      for (final path in ['.//a/@href', '//a/@href']) {
        expect(queryStrings(first, path), ['/play/1', '/play/2']);
      }
      expect(queryNodes(first, './a'), isEmpty);
    });

    test('直接子轴和后代轴', () {
      expect(queryNodes(first, 'child::li'), hasLength(3));
      expect(queryNodes(first, 'child::a'), isEmpty);
      expect(queryStrings(first, 'descendant::b'), ['改']);
    });

    test('后代或自身轴包含起点，自身轴过滤标签', () {
      expect(queryStrings(first, 'descendant-or-self::ol/@id'), ['first']);
      expect(queryNodes(first, 'descendant::ol'), isEmpty);
      expect(
        queryNodes(first, '/self::*[@class="list primary"]').single,
        same(first),
      );
      expect(queryNodes(first, 'self::li'), isEmpty);
    });

    test('祖先逆轴先取最近祖先，展示时按文档序', () {
      expect(queryStrings(doc, '//b/ancestor::*[1]/@href'), ['/play/2']);
      expect(queryStrings(doc, '//b/ancestor::*[@id]/@id'), [
        'root',
        'first',
        'b',
      ]);
    });

    test('父轴匹配节点类型并按身份去重', () {
      expect(queryNodes(first, './/a/parent::ol'), isEmpty);
      expect(queryNodes(first, './/li/parent::ol').single, same(first));
    });

    test('正向兄弟轴只取同级后继', () {
      expect(queryStrings(middle, 'following-sibling::li/@id'), ['c']);
    });

    test('反向兄弟轴的位置从最近兄弟起算', () {
      const path = './li[3]/preceding-sibling::li';
      expect(queryStrings(first, '$path[1]/@id'), ['b']);
      expect(queryStrings(first, '$path/@id'), ['a', 'b']);
    });

    test('text() 仅取直接文本，node() 保留混合内容的相对顺序', () {
      expect(queryStrings(middle, './a/text()'), ['乙', '尾']);
      expect(queryStrings(middle, './a/node()'), ['乙', '改', '尾']);
      expect(queryText(middle, './a'), '乙改尾');
    });

    test('取首个节点的文本或属性，无匹配或属性缺省时返回空串', () {
      expect(queryText(doc, '//a'), '甲');
      expect(queryAttr(doc, '//a', 'href'), '/play/1');
      expect(queryText(doc, '//aside'), isEmpty);
      expect(queryAttr(doc, '//aside', 'href'), isEmpty);
      expect(queryAttr(middle, './a', 'title'), isEmpty);
    });

    test('HTML 解码实体，属性节点保留所属元素', () {
      final page = parseAnimeHtml('<p title="A&amp;B">甲 &lt; 乙</p>');
      final attr = queryNodes(page, '//p/@title').single as AnimeXPathAttribute;
      expect(attr.name, 'title');
      expect(attr.text, 'A&B');
      expect(attr.parentNode, same(queryNodes(page, '//p').single));
      expect(queryText(page, '//p'), '甲 < 乙');
    });

    test('历史线路表达式联立正向、反向和父轴，合并后恢复文档序', () {
      const anchor = '//a[text()="丙"]/parent::li';
      final nodes = queryNodes(
        doc,
        '$anchor/a | $anchor/following-sibling::li/a | '
        '$anchor/preceding-sibling::li/a | //li/a',
      );
      expect(nodes, orderedEquals(queryNodes(doc, '//a')));
    });

    test('联合按节点身份去重，保留不同节点的相同值', () {
      expect(queryStrings(doc, '//li[@id="d"]/a | //a[text()="甲"]'), [
        '甲',
        '甲',
      ]);
      expect(queryStrings(doc, '//li[2]/@id | //li[1]/@id | //li[2]/@id'), [
        'a',
        'b',
        'd',
        'e',
      ]);
    });

    test('位置从 1 开始，缩写后代路径在各父节点分别选取', () {
      expect(queryStrings(doc, '//li[1]/@id'), ['a', 'd']);
      expect(queryStrings(doc, '//li[3]/@id'), ['c']);
      expect(queryStrings(doc, '//li[0]/@id'), isEmpty);
      expect(queryStrings(doc, '//ol/descendant::a[2]/@href'), [
        '/play/2',
        '/play/4',
      ]);
    });

    test('末项和倒数第二项按当前节点集计算', () {
      expect(queryStrings(doc, '//li[last()]/@id'), ['c', 'e']);
      expect(queryStrings(doc, '//li[last()-1]/@id'), ['b', 'd']);
    });

    test('连续谓词依次缩小节点集并重新编号', () {
      expect(queryStrings(doc, '//li[position()>=2][1]/@id'), ['b', 'e']);
      expect(queryStrings(doc, '//li[position() > 1][last()]/@id'), ['c', 'e']);
      expect(queryStrings(doc, '//li[@class="item"][2]/@id'), ['c']);
    });

    test('属性存在不要求非空，与缺少属性区分', () {
      expect(queryStrings(doc, '//a[@title]'), ['甲', '丙']);
      expect(queryStrings(doc, '//a[@title!="首集"]'), ['丙']);
      expect(queryStrings(doc, '//a[not(@href)]'), ['丙']);
    });

    test('文本节点比较可命中第二段，点号比较完整字符串值', () {
      expect(queryStrings(doc, '//a[text()="尾"]/@href'), ['/play/2']);
      expect(queryStrings(doc, '//a[.="乙改尾"]/@href'), ['/play/2']);
      expect(queryStrings(doc, '//a[text()="乙改尾"]'), isEmpty);
    });

    test('包含、前缀和历史规则的属性子串运算符', () {
      expect(
        queryStrings(
          doc,
          "//ol[starts-with(@id,'fi')][contains(@class, 'primary')]/@id",
        ),
        ['first'],
      );
      expect(queryStrings(doc, "//ol[@class*='prim']/@id"), ['first']);
      expect(queryStrings(doc, "//a[starts-with(@href,'/play')]"), [
        '甲',
        '乙改尾',
        '丁',
      ]);
    });

    test('normalize-space 合并多段空白，原始文本仍可提取', () {
      final page = parseAnimeHtml('<p> 甲\n<b>  乙</b>\t </p>');
      expect(queryText(page, '//p[normalize-space(.)="甲 乙"]'), ' 甲\n  乙\t ');
    });

    test('逻辑与优先于或，取反可作用于组合谓词', () {
      expect(
        queryStrings(doc, '//li[@id="b" or @class and not(@id="b")]/@id'),
        ['a', 'b', 'c'],
      );
      expect(queryStrings(doc, '//li[not(@class or @id="d")]/@id'), ['e']);
    });

    test('字符串内的斜杠、方括号、轴、逻辑词和管道符均为字面值', () {
      final page = parseAnimeHtml('<a href="/q/[a|b]::x and y or z">命中</a>');
      expect(queryStrings(page, '//a[@href="/q/[a|b]::x and y or z"]'), ['命中']);
    });
  });

  group('XPath 语法与预算', () {
    final overBudget = throwsA(isA<AnimeXPathBudgetException>());
    final syntaxError = throwsA(isA<AnimeXPathSyntaxException>());

    test('未知轴、未知函数和函数参数错误均显式报错', () {
      for (final path in [
        '//a/unknown::b',
        '//a[test(@x)]',
        '//a[contains(@x)]',
      ]) {
        expect(() => validateAnimeXPath(path), syntaxError, reason: path);
      }
    });

    test('不接受截断的谓词、字面值、联合和路径', () {
      for (final path in [
        '//a[1',
        '//a[@x="]',
        '//a |',
        '//a/',
        '//a[]',
        '//a[@x=]',
      ]) {
        expect(() => validateAnimeXPath(path), syntaxError, reason: path);
      }
    });

    test('没有候选节点也不能跳过后续步骤的语法校验', () {
      final page = parseAnimeHtml('<p>无匹配</p>');
      expect(() => queryNodes(page, '//a/b[unknown()]'), syntaxError);
    });

    test('HTML 按 UTF-8 字节限额拒收，非 ASCII 不能绕过', () {
      final input = '集' * (4 * 1024 * 1024 ~/ 3 + 1);
      expect(() => parseAnimeHtml(input), overBudget);
    });

    test('过深的 HTML 在入树时被拒收', () {
      expect(() => parseAnimeHtml('<div>' * 1024), overBudget);
    });

    test('错嵌在表格行中的节点移到表格前也消耗构树预算', () {
      final html = '<table><tbody><tr>${'<br>' * 4000}';
      expect(() => parseAnimeHtml(html), overBudget);
    });

    test('过长的标签名在 tokenizer 拼接前被拦截', () {
      expect(() => parseAnimeHtml('<${'a' * 5000}>'), overBudget);
    });

    test('重复查询含同一大段正文的祖先时限制字符串放大', () {
      final page = parseAnimeHtml('${'<div>' * 20}${'a' * 1000000}');
      expect(() => queryStrings(page, '//div'), overBudget);
    });

    test('512 字符的合法表达式可编译，再多一个拒收', () {
      String expression(int size) => '//a[@x="${'a' * (size - 10)}"]';
      expect(expression(512), hasLength(512));
      validateAnimeXPath(expression(512));
      expect(() => validateAnimeXPath(expression(513)), overBudget);
    });

    test('限制嵌套函数形成的 AST 深度', () {
      final path = '//a[${'not(' * 33}@href${')' * 33}]';
      expect(() => validateAnimeXPath(path), overBudget);
    });

    test('遍历无匹配的宽树同样消耗访问预算', () {
      expect(
        () => queryNodes(parseAnimeHtml('<br>' * 50001), '//a'),
        overBudget,
      );
    });

    test('同一执行器的跨查询累计预算不可通过重复命中缓存规避', () {
      final page = parseAnimeHtml('<br>' * 1000);
      final engine = AnimeXPath();
      expect(() {
        for (var i = 0; i < 51; i++) {
          engine.queryNodes(page, '//a');
        }
      }, overBudget);
      expect(queryNodes(page, '//a'), isEmpty);
    });

    test('允许恰好 10000 项，联合去重后超限不能静默截断', () {
      final page = parseAnimeHtml('${'<br>' * 10000}<hr>');
      expect(queryNodes(page, '//br | //br'), hasLength(10000));
      expect(() => queryNodes(page, '//br | //hr'), overBudget);
    });

    test('编译缓存有界，淘汰后可重编译，查询结果不跨文档复用', () {
      final page = parseAnimeHtml('<a id="0">甲</a>');
      const path = '//a[@id="0"]';
      expect(queryText(page, path), '甲');
      for (var i = 1; i <= 130; i++) {
        validateAnimeXPath('//a[@id="$i"]');
      }
      expect(animeXPathCacheSize, 128);
      expect(queryText(parseAnimeHtml('<a id="0">乙</a>'), path), '乙');
      expect(animeXPathCacheSize, 128);
    });
  });
}

const _base = 'https://anime.example.test';

AnimeKazumiRule _rule([Map<String, Object?> fields = const {}]) =>
    AnimeKazumiRule.fromJson({
      'name': '离线样本',
      'baseURL': _base,
      'searchURL': '$_base/search?q=@keyword',
      'searchList': '//article',
      'searchName': '//a',
      'searchResult': '//a',
      'chapterRoads': '//section',
      'chapterResult': '//a',
      ...fields,
    });

const _apiSearch = {
  'searchMode': 'api',
  'searchApiConfig': {
    'request': {
      'url': '$_base/find',
      'query': {'q': '@keyword'},
    },
  },
};

const _apiChapter = {
  'chapterMode': 'api',
  'chapterApiConfig': {
    'request': {
      'url': '$_base/chapters',
      'query': {'id': '@source'},
    },
  },
};

void _ruleTests() {
  _replayTests();
  _importTests();

  group('Level 10 字段与请求', () {
    test('反序列化与新模板采用各自的兼容等级，保留全部顶层字段', () {
      final rule = AnimeKazumiRule.fromJson({});
      expect(AnimeKazumiRule().api, '10');
      expect(rule.toJson(), {
        'api': '1',
        'type': 'anime',
        'name': '',
        'version': '',
        'muliSources': true,
        'useWebview': true,
        'useNativePlayer': true,
        'usePost': false,
        'useLegacyParser': false,
        'adBlocker': false,
        'userAgent': '',
        'baseURL': '',
        'searchURL': '',
        'searchList': '',
        'searchName': '',
        'searchResult': '',
        'chapterRoads': '',
        'chapterResult': '',
        'referer': '',
        'searchMode': 'xpath',
        'chapterMode': 'xpath',
        'searchApiConfig': isA<Map<String, Object?>>(),
        'chapterApiConfig': isA<Map<String, Object?>>(),
        'antiCrawlerConfig': isA<Map<String, Object?>>(),
      });
      expect(rule.antiCrawlerConfig.enabled, isFalse);
      expect(rule.searchApiConfig.request.method, 'GET');
      expect(rule.chapterApiConfig.format, 'nested');
    });

    test('数值版本转为字符串，超出兼容等级不生成请求', () {
      final rule = _rule({'api': 11, 'version': 1.4});
      expect(rule.version, '1.4');
      expect(rule.api, '11');
      expect(rule.requiresNewerEngine, isTrue);
      expect(() => buildSearchRequest(rule, '星'), throwsFormatException);
    });

    test('XPath GET 的查询词只编码一次，POST 把查询字段转入表单', () {
      const keyword = '天 空 &+?';
      final get = buildSearchRequest(_rule(), keyword);
      expect(get.url.queryParameters['q'], keyword);
      expect(get.method, 'GET');
      final post = buildSearchRequest(_rule({'usePost': true}), keyword);
      expect(post.method, 'POST');
      expect(post.bodyType, 'form');
      expect(post.body, {'q': keyword});
    });

    test('POST JSON 渲染头、路径、嵌套数组并保留字面数字和布尔值', () {
      final rule = _rule({
        'searchMode': 'api',
        'searchApiConfig': {
          'request': {
            'method': 'post',
            'url': '$_base/api/@keyword?old=keep&v=old',
            'headers': {'X-Search': 'tag-@keyword'},
            'query': {'v': '@keyword'},
            'bodyType': 'json',
            'body': [
              {'q': '@keyword', 'limit': 2, 'all': true},
            ],
          },
        },
      });
      const keyword = 'a/b@source';
      final req = buildSearchRequest(rule, keyword);
      expect(req.url.pathSegments.last, keyword);
      expect(req.url.queryParameters, {'v': keyword, 'old': 'keep'});
      expect(req.method, 'POST');
      expect(req.headers['X-Search'], 'tag-$keyword');
      expect(req.body, [
        {'q': keyword, 'limit': 2, 'all': true},
      ]);
    });

    test('表单 POST 配置原样往返，分集来源可经函数参数传给模板', () {
      final rule = _rule({
        'chapterMode': 'api',
        'chapterApiConfig': {
          'request': {
            'method': 'POST',
            'url': '$_base/episodes',
            'bodyType': 'form',
            'body': {'id': '@source'},
          },
          'episodePage': {'url': '$_base/view/@source/@episodeUrl'},
        },
      });
      final roundtrip = AnimeKazumiRule.fromJson(rule.toJson());
      expect(roundtrip.toJson(), rule.toJson());
      final req = buildChaptersRequest(roundtrip, '52');
      expect(req.body, {'id': '52'});
      final result = parseChaptersResponse(
        roundtrip,
        '{"data":{"roads":[{"episodes":[{"url":"07"}]}]}}',
        req.url,
        sourceRef: '52',
      );
      expect(result.roads.single.episodes.single.url, '$_base/view/52/07');
    });

    test('请求阶段拒绝非 HTTP 地址和带换行的请求头', () {
      for (final request in [
        {'url': 'file:///p'},
        {
          'url': '$_base/find',
          'headers': {'X-Test': 'good\r\nBad: yes'},
        },
      ]) {
        expect(
          () => buildSearchRequest(
            _rule({
              'searchMode': 'api',
              'searchApiConfig': {'request': request},
            }),
            '星',
          ),
          throwsFormatException,
        );
      }
    });

    test('sourceTemplate 必须引用来源', () {
      expect(
        () => _rule({
          'searchMode': 'api',
          'searchApiConfig': {'sourceTemplate': '$_base/detail'},
        }),
        throwsFormatException,
      );
    });

    test('XPath 验证回退逐个检查图片、输入框与按钮，指定表达式优先', () {
      AnimeRuleSearchResult detect(String body, {String value = ''}) =>
          parseSearchResponse(
            _rule({
              'antiCrawlerConfig': {
                'enabled': true,
                'captchaImage': '//img[@id="code"]',
                'captchaInput': '//input[@name="code"]',
                'captchaButton': '//button[@id="submit"]',
                'captchaDetectValue': value,
              },
            }),
            body,
            Uri.parse(_base),
          );
      expect(detect('<img id="code">').captchaDetected, isTrue);
      expect(detect('<input name="code">').captchaDetected, isTrue);
      expect(detect('<button id="submit"></button>').captchaDetected, isTrue);
      expect(
        detect('<input name="code">', value: '//main').captchaDetected,
        isFalse,
      );
    });

    test('XPath 与 API 搜索都按大小写无关的文本识别自定义验证页', () {
      for (final api in [false, true]) {
        final rule = _rule({
          if (api) ..._apiSearch,
          'antiCrawlerConfig': {
            'enabled': true,
            'captchaDetectType': 2,
            'captchaDetectValue': 'Check_PATH',
          },
        });
        final result = parseSearchResponse(
          rule,
          '<div id="CHECK_path">校验</div>',
          Uri.parse(_base),
        );
        expect(result.captchaDetected, isTrue);
        expect(result.items, isEmpty);
        expect(result.trace.last.step, 'captcha');
      }
    });

    test('API 收到 HTML 验证页交给手动验证，普通响应照常解析或报格式错误', () {
      final rule = _rule(_apiSearch);
      AnimeRuleSearchResult parse(String body) =>
          parseSearchResponse(rule, body, Uri.parse(_base));
      for (final page in [
        '  <title>搜索验证 - 合成站</title>',
        '<form>搜索验证</form>',
        '<input placeholder="请输入验证码">',
        '<p>输入验证码</p>',
        '<TITLE>Just a moment...</TITLE>',
      ]) {
        expect(parse(page).captchaDetected, isTrue, reason: page);
      }
      expect(
        parse('{"data":[{"name":"搜索验证","url":"/detail"}]}').items.single.name,
        '搜索验证',
      );
      expect(() => parse('<div>系统维护</div>'), throwsFormatException);
      expect(
        parseSearchResponse(
          _rule(),
          '<article><a href="/detail">验证码的秘密</a></article>',
          Uri.parse(_base),
        ).items.single.name,
        '验证码的秘密',
      );
    });

    test('验证码检测支持常用分组和量词，错误和超长表达式仅告警', () {
      AnimeRuleSearchResult detect(String expression) => parseSearchResponse(
        _rule({
          'antiCrawlerConfig': {
            'enabled': true,
            'captchaDetectType': 3,
            'captchaDetectValue': expression,
          },
        }),
        '<div id="verify_2026">请手动验证</div>',
        Uri.parse(_base),
      );
      expect(detect(r'(captcha|verify)_\d{4}').captchaDetected, isTrue);
      expect(detect(r'请\s*(?:手动)?验证').captchaDetected, isTrue);
      expect(detect(r'(?:verify_)+(\d){4}').captchaDetected, isTrue);
      expect(detect(r'(captcha|verify)+_\d+').captchaDetected, isTrue);
      expect(detect(r'(verify|valid)+_2026').captchaDetected, isTrue);
      expect(detect(r'(手动){1,3}验证').captchaDetected, isTrue);
      expect(detect(r'id\s*=\s*"verify_').captchaDetected, isTrue);
      expect(detect(r'code\d+').captchaDetected, isFalse);
      for (final pattern in [
        '(',
        'x' * 513,
        r'(a+)+$',
        r'(?:(?:a*)b){2,}',
        r'(a|aa)+$',
        r'(a)\1',
        r'(a?){100000}',
        r'a+a+b',
        r'a*a*b',
        r'a*[a]*b',
        r'(a|ab)*',
        r'a*(a*)b',
        r'a*?a*b',
        r'a*aa*b',
      ]) {
        final result = detect(pattern);
        expect(result.captchaDetected, isFalse, reason: pattern);
        expect(
          result.trace.any((trace) => trace.step == 'warning'),
          isTrue,
          reason: pattern,
        );
      }
    });

    test('验证页检测仍受 HTML 大小上限约束', () {
      for (final api in [false, true]) {
        expect(
          () => parseSearchResponse(
            _rule({if (api) ..._apiSearch}),
            "  <p>搜索验证</p>${'a' * AnimeXPath.maxHtmlBytes}",
            Uri.parse(_base),
          ),
          throwsA(isA<AnimeXPathBudgetException>()),
        );
      }
    });

    test('禁用或启用验证时第三方脚本均只保留警告和检测状态', () {
      for (final enabled in [false, true]) {
        final rule = _rule({
          'antiCrawlerConfig': {
            'enabled': enabled,
            'captchaType': 3,
            'captchaDetectType': 2,
            'captchaDetectValue': '请验证',
            'captchaScript': 'throw 42',
          },
        });
        expect(rule.warnings, isNotEmpty);
        expect(rule.antiCrawlerConfig.scriptBlocked, isTrue);
        final result = parseSearchResponse(
          rule,
          '<div>请验证</div>',
          Uri.parse(_base),
        );
        expect(result.captchaDetected, enabled);
        expect(result.trace, isNotEmpty);
        expect(
          result.trace.map((e) => e.message).join(),
          isNot(contains('throw 42')),
        );
      }
    });

    test('受限 JSONPath 支持根、属性、索引、通配及带引号的点号键名', () {
      final data = {
        'a.b': [
          {
            'items': [0, 1],
          },
          {
            'items': [2],
          },
        ],
      };
      expect(queryAnimeJsonPath(data, r'$').single, same(data));
      expect(queryAnimeJsonPath(data, r"$['a.b'][*].items[0]"), [0, 2]);
      expect(queryAnimeJsonPath(data, r"$['a.b'][1].items[*]"), [2]);
      expect(queryAnimeJsonPath(data, r'$.missing[0]'), isEmpty);
    });

    test('递归、过滤器、切片、计算表达式和非法下标在导入时拒绝', () {
      for (final path in [
        r'$..id',
        r'$[?(@.id)]',
        r'$[0:1]',
        r'$[-1]',
        r'$[0,1]',
        r'$[abc]',
        r'$.',
        r'$.*',
        'data',
      ]) {
        expect(
          () => _rule({
            'searchApiConfig': {'listPath': path},
          }),
          throwsFormatException,
          reason: path,
        );
      }
    });
  });

  group('长篇分集按线路限制', () {
    final url = Uri.parse('$_base/series');
    test('HTML 多线路逐条定位首集及兄弟节点，保留全部过万分集', () {
      final rule = _rule({
        'chapterResult': "//a[text()='1']/parent::li/a | //a[text()='1']/parent::li/following-sibling::li/a | //li/a",
      });
      final list = List.generate(
        2568,
        (index) => '<li><a href="/p/${index + 1}">${index + 1}</a></li>',
      ).join();
      final result = parseChaptersResponse(
        rule,
        '<section>$list</section>' * 4,
        url,
      );
      expect(result.roads, hasLength(4));
      for (final road in result.roads) {
        expect(road.episodes, hasLength(2568));
        expect(road.episodes.last.number, 2568);
      }
      expect(
        result.trace.firstWhere((trace) => trace.step == 'episodes').count,
        10272,
      );
    });

    test('nested 和 delimited 允许单线一万集，下一条线路单独计数', () {
      for (final format in ['nested', 'delimited']) {
        final nested = format == 'nested';
        final rule = _rule({
          'chapterMode': 'api',
          'chapterApiConfig': {
            'format': format,
            'roadNamesPath': r'$.names',
            'roadEpisodesPath': r'$.list',
          },
        });
        String payload(int count) => jsonEncode(
          nested
              ? {
                  'data': {
                    'roads': [
                      {
                        'episodes': List.filled(count, {
                          'name': '1',
                          'url': '/p',
                        }),
                      },
                      {
                        'episodes': [
                          {'name': '2', 'url': '/q'},
                        ],
                      },
                    ],
                  },
                }
              : {
                  'names': r'A$$$B',
                  'list': List.filled(count, r'1$/p').join('#') + r'$$$2$/q',
                },
        );
        final result = parseChaptersResponse(rule, payload(10000), url);
        expect(result.roads.map((road) => road.episodes.length), [10000, 1]);
        expect(
          () => parseChaptersResponse(rule, payload(10001), url),
          throwsFormatException,
        );
      }
    });
  });

  group('搜索与选集四种组合', () {
    for (final searchApi in [false, true]) {
      for (final chapterApi in [false, true]) {
        test('搜索 API=$searchApi，选集 API=$chapterApi，保留待嗅探入口', () {
          final rule = _rule({
            if (searchApi) ..._apiSearch,
            if (chapterApi) ..._apiChapter,
          });
          final request = buildSearchRequest(rule, '秋');
          final result = parseSearchResponse(
            rule,
            searchApi
                ? '{"data":[{"name":"秋","url":"/detail/1"}]}'
                : '<article><a href="/detail/1">秋</a></article>',
            request.url,
          );
          expect(result.items.single.name, '秋');
          expect(result.trace, isNotEmpty);
          final src = result.items.single.sourceRef;
          final chapter = buildChaptersRequest(rule, src);
          if (chapterApi) {
            expect(chapter.url.queryParameters['id'], src);
          } else {
            expect(chapter.url.toString(), '$_base/detail/1');
          }
          final roads = parseChaptersResponse(
            rule,
            chapterApi
                ? '{"data":{"roads":[{"episodes":[{"name":"第2集","url":"/play/2.html?line=3"}]}]}}'
                : '<section><a href="/play/2.html?line=3">第 2 集</a></section>',
            chapter.url,
          );
          final episode = roads.roads.single.episodes.single;
          expect(episode.url, '$_base/play/2.html?line=3');
          expect(episode.number, 2);
          expect(episode.kind, AnimeEpisodeKind.regular);
          expect(roads.trace, isNotEmpty);
        });
      }
    }
  });

  group('结果规范化和结构化提示', () {
    test('HTML 优先保留站点线路名和标题，未命名时按实际序号补名', () {
      final result = parseChaptersResponse(
        _rule(),
        '<section data-name="  高清 线路  "><a href="/a">第 1 集</a></section>'
        '<section title="备用"><a href="/b">第 1 集</a></section>'
        '<section><h3>双语</h3><a href="/c">第 1 集</a></section>'
        '<section aria-label="  "><a href="/d">第 1 集</a></section>'
        '<section><span class="title">双声道</span><a href="/e">1</a></section>'
        '<section data-road="线路六"><a href="/f">1</a></section>',
        Uri.parse(_base),
      );
      expect(result.roads.map((road) => road.name), [
        '高清 线路',
        '备用',
        '双语',
        '播放线路 4',
        '双声道',
        '线路六',
      ]);
    });

    test('HTML 与 API 分集标题只压缩空白，编号和类型照常识别', () {
      for (final api in [false, true]) {
        const title = '   EP\n  01\t Special  ';
        final result = parseChaptersResponse(
          _rule({if (api) ..._apiChapter}),
          api
              ? '{"data":{"roads":[{"episodes":[{"name":${jsonEncode(title)},"url":"/p"}]}]}}'
              : '<section><a href="/p">$title</a></section>',
          Uri.parse(_base),
        );
        final episode = result.roads.single.episodes.single;
        expect(episode.name, 'EP 01 Special');
        expect(episode.number, 1);
        expect(episode.kind, AnimeEpisodeKind.regular);
      }
    });

    test('模板确实使用原始入口时，缺失字段不得生成伪播放页', () {
      final rule = _rule({
        'chapterMode': 'api',
        'chapterApiConfig': {
          'episodePage': {
            'url': '$_base/play',
            'query': {'u': '@episodeUrl'},
          },
        },
      });
      expect(
        () => parseChaptersResponse(
          rule,
          '{"data":{"roads":[{"episodes":[{"name":"01"}]}]}}',
          Uri.parse(_base),
        ),
        throwsFormatException,
      );
    });

    test('相对当前请求解析，过滤非 HTTP 和空链接，保留异源 HTTPS 及有效参数', () {
      final result = parseChaptersResponse(
        _rule(),
        '<section><a>无地址</a><a href="javascript:void(0)">伪入口</a>'
        '<a href="../play?id=2#"></a><a href="//edge.example.test/e">SP3</a>'
        '<a href="http://anime.example.test/4?">OVA4</a>'
        '<a href="/movie">剧场版</a><a href="/pv">预告</a></section>'
        '<section><a href="">无集</a></section>',
        Uri.parse('$_base/a/b/d'),
      );
      final road = result.roads.single;
      expect(road.name, '播放线路 1');
      expect(road.episodes.map((e) => e.url), [
        '$_base/a/play?id=2',
        'https://edge.example.test/e',
        '$_base/4',
        '$_base/movie',
        '$_base/pv',
      ]);
      expect(road.episodes.first.name, '第1集');
      expect(road.episodes.skip(1).map((e) => e.kind), [
        AnimeEpisodeKind.special,
        AnimeEpisodeKind.ova,
        AnimeEpisodeKind.movie,
        AnimeEpisodeKind.trailer,
      ]);
    });

    test('搜索跳过缺名或缺链接的条目并提供不含原始正文的诊断', () {
      final result = parseSearchResponse(
        _rule(),
        '<article><a href="/d"> </a></article><article><a>私有正文</a></article>'
        '<article><a href="d">  夏  </a></article>',
        Uri.parse('$_base/a/find'),
      );
      expect(result.items.single.name, '夏');
      expect(result.items.single.sourceRef, '$_base/a/d');
      expect(
        result.trace.map((step) => step.message).join(),
        isNot(contains('私有正文')),
      );
      expect(result.trace.last.count, 1);
    });

    test('单线路支持缺省地址，通过 episodePage 生成页面', () {
      final rule = _rule({
        'chapterMode': 'api',
        'chapterApiConfig': {
          'roadsPath': '',
          'episodesPath': r'$.list[*]',
          'episodeUrlPath': '',
          'episodePage': {'url': '$_base/play/@episodeIndex'},
        },
      });
      final result = parseChaptersResponse(
        rule,
        '{"list":[{"name":"12.5"}]}',
        Uri.parse(_base),
      );
      expect(result.roads.single.episodes.single.url, '$_base/play/0');
      expect(result.roads.single.episodes.single.number, 12.5);
    });

    test('嵌套分集模板同时使用原始来源、页值、双序号和自定义变量', () {
      final rule = _rule({
        'chapterMode': 'api',
        'chapterApiConfig': {
          'request': {
            'url': '$_base/episodes',
            'query': {'ref': '@source'},
          },
          'variables': {'season': r'$.season'},
          'episodePage': {
            'url':
                '$_base/@source/@roadIndex/@roadNumber/@episodeIndex/@episodeNumber?q=old&k=z',
            'query': {'q': '@episodeUrl', 's': '@season'},
          },
        },
      });
      final req = buildChaptersRequest(rule, '44');
      final result = parseChaptersResponse(
        rule,
        '{"season":"夏","data":{"roads":[{"episodes":[{"url":"1"}]},'
        '{"name":"B","episodes":[{"url":"2"},{"url":"p/3?u=a&b=2"}]}]}}',
        req.url,
      );
      final link = Uri.parse(result.roads.last.episodes.last.url);
      expect(result.roads.last.name, 'B');
      expect(link.path, '/44/1/2/1/2');
      expect(link.queryParameters, {'q': 'p/3?u=a&b=2', 's': '夏', 'k': 'z'});
    });

    test('自定义分隔符按首个字段分隔符切割，缺字段跳过', () {
      final rule = _rule({
        'chapterMode': 'api',
        'chapterApiConfig': {
          'format': 'delimited',
          'roadNamesPath': r'$.n',
          'roadEpisodesPath': r'$.p',
          'roadSeparator': '||',
          'episodeSeparator': ';',
          'fieldSeparator': '=',
        },
      });
      final result = parseChaptersResponse(
        rule,
        '{"n":"甲||乙","p":"1=/p?x=2;bad;2=/b||3=/c"}',
        Uri.parse(_base),
      );
      expect(result.roads.map((r) => r.name), ['甲', '乙']);
      expect(result.roads.first.episodes.map((e) => e.url), [
        '$_base/p?x=2',
        '$_base/b',
      ]);
      expect(result.roads.last.episodes.single.url, '$_base/c');
    });
  });
}

// 按在架规则的路径结构构造最小 DOM 与 API 载荷，域名、凭据、文案均为合成值。
void _replayTests() {
  const anchor = '<a href="/detail">星</a>';
  const play = '<a href="/play/1">1</a>';
  const suggest = {
    'request': {
      'url': '$_base/search',
      'query': {'mid': '1', 'wd': '@keyword'},
    },
    'listPath': r'$.list[*]',
    'sourcePath': r'$.id',
  };
  const byId = {
    'url': '$_base/detail',
    'query': {'id': '@source'},
  };
  const listBody = '{"list":[{"name":"星","id":8}]}';

  void replay(
    String title,
    Map<String, Object?> fields,
    String search,
    String chapters, {
    String? detail,
    List<String> expected = const ['$_base/play/1'],
  }) {
    test('在架回放 $title', () {
      final rule = _rule(fields);
      final searchReq = buildSearchRequest(rule, '星');
      final items = parseSearchResponse(rule, search, searchReq.url).items;
      expect(items.single.name, '星');
      final request = buildChaptersRequest(rule, items.single.sourceRef);
      if (detail != null) expect(request.url.toString(), '$_base$detail');
      final result = parseChaptersResponse(rule, chapters, request.url);
      expect(
        result.roads.expand((r) => r.episodes).map((e) => e.url),
        expected,
      );
    });
  }

  String surround(String body, List<String> steps) => steps.reversed.fold(
    body,
    (inner, tag) =>
        tag == '2' ? '<div></div><div>$inner</div>' : '<$tag>$inner</$tag>',
  );

  replay(
    '多层第二节点与直接文本',
    {
      'searchList': '//div[2]/div[2]/div[2]/div[2]/div',
      'searchName': '//div[2]/text()',
      'chapterRoads': '//div[2]/div[2]/div[2]/div/div[2]/div[1]//div',
    },
    surround('<div>$anchor</div><div>星</div>', ['2', '2', '2', '2', 'div']),
    surround(play, ['2', '2', '2', 'div', '2', 'div', 'div']),
    detail: '/detail',
  );

  replay(
    '跨 section 定位名称和线路',
    {
      'searchList': '//div[2]/div/section/div/div/div/div',
      'searchName': '//div/div[2]/h5/a',
      'searchResult': '//div/div[2]/h5/a',
      'chapterRoads': '//div[2]/div/section/div/div[2]/div[2]/div[2]/div',
      'chapterResult': '//ul/li/a',
    },
    surround(anchor, [
      '2',
      'div',
      'section',
      'div',
      'div',
      'div',
      'div',
      'div',
      '2',
      'h5',
    ]),
    surround(play, [
      '2',
      'div',
      'section',
      'div',
      '2',
      '2',
      '2',
      'div',
      'ul',
      'li',
    ]),
    detail: '/detail',
  );

  replay(
    '分隔线路转路径序号',
    {
      'searchMode': 'api',
      'searchApiConfig': suggest,
      'chapterMode': 'api',
      'chapterApiConfig': {
        'request': byId,
        'format': 'delimited',
        'roadNamesPath': r'$.data.vod_play_from',
        'roadEpisodesPath': r'$.data.vod_play_url',
        'episodePage': {
          'url': '$_base/watch/@source-@episodeNumber-@roadNumber.html',
        },
      },
    },
    listBody,
    r'{"data":{"vod_play_from":"甲$$$乙","vod_play_url":"1$a#2$b$$$1$c"}}',
    expected: [
      '$_base/watch/8-1-1.html',
      '$_base/watch/8-2-1.html',
      '$_base/watch/8-1-2.html',
    ],
  );

  replay(
    '搜索 ID 转 HTML，双谓词与相对地址过滤',
    {
      'searchMode': 'api',
      'searchApiConfig': {
        ...suggest,
        'sourceTemplate': '$_base/vod/detail/id/@source.html',
      },
      'chapterRoads':
          "//div[starts-with(@id, 'playlist')][contains(@class, 'lists-box')]",
      'chapterResult': ".//a[contains(@href, '/vod/play/')]",
    },
    listBody,
    '<div id="playlist1" class="lists-box">$anchor<a href="/vod/play/1">1</a></div>',
    detail: '/vod/detail/id/8.html',
    expected: ['$_base/vod/play/1'],
  );

  replay(
    '首集前后的兄弟轴和联合去重',
    {
      'searchList': "//ul[@class='v_list']/li",
      'searchName': "//a[@class='title']",
      'searchResult': "//a[@class='title']",
      'chapterRoads': "//div[@id='play_list']/ul",
      'chapterResult': "//a[text()='1']/parent::li/a | //a[text()='1']/parent::li/following-sibling::li/a | //a[text()='1']/parent::li/preceding-sibling::li/a | //li/a",
    },
    '<ul class="v_list"><li><a class="title" href="/detail">星</a></li></ul>',
    '<div id="play_list"><ul><li><a href="/p">序</a></li><li>$play</li><li><a href="/e">尾</a></li></ul></div>',
    expected: ['$_base/p', '$_base/play/1', '$_base/e'],
  );

  replay(
    '双阶段包含类名',
    {
      'searchList': "//div[contains(@class,'poster')]",
      'chapterRoads': "//div[contains(@class,'ep-pane')]",
    },
    '<div class="poster active">$anchor</div>',
    '<div class="ep-pane active">$play</div>',
  );

  replay(
    '嵌套列表和原始入口查询参数',
    {
      'searchMode': 'api',
      'searchApiConfig': {
        'request': {
          'url': '$_base/list',
          'query': {'vod_name': '@keyword', 'offset': '0'},
        },
        'listPath': r'$.info.rows[*]',
        'namePath': r'$.vod_name',
        'sourcePath': r'$.vod_id',
      },
      'chapterMode': 'api',
      'chapterApiConfig': {
        'request': byId,
        'format': 'delimited',
        'roadNamesPath': r'$.info.vod_play_from',
        'roadEpisodesPath': r'$.info.vod_play_url',
        'episodePage': {
          'url': '$_base/watch',
          'query': {'url': '@episodeUrl'},
        },
      },
    },
    '{"info":{"rows":[{"vod_name":"星","vod_id":8}]}}',
    r'{"info":{"vod_play_from":"甲","vod_play_url":"1$abc"}}',
    expected: ['$_base/watch?url=abc'],
  );

  replay(
    'ID 下的标题和滚动内容',
    {
      'searchList': "//div[@id='results']/div",
      'searchName': "//h6[@class='title']/a",
      'searchResult': "//h6[@class='title']/a",
      'chapterRoads': "//div[contains(@class,'module-player-list')]",
      'chapterResult': "//div[@class='scroll-content']/a",
    },
    '<div id="results"><div><h6 class="title">$anchor</h6></div></div>',
    '<div class="module-player-list"><div class="scroll-content">$play</div></div>',
  );

  replay(
    '带引号的关键词和首项下标分隔线路',
    {
      'searchMode': 'api',
      'searchApiConfig': {
        'request': {
          'url': '$_base/list',
          'query': {'wd': '"@keyword"'},
        },
        'listPath': r'$.list[*]',
        'namePath': r'$.vod_name',
        'sourcePath': r'$.vod_id',
      },
      'chapterMode': 'api',
      'chapterApiConfig': {
        'request': byId,
        'format': 'delimited',
        'roadNamesPath': r'$.list[0].vod_play_from',
        'roadEpisodesPath': r'$.list[0].vod_play_url',
      },
    },
    '{"list":[{"vod_name":"星","vod_id":8}]}',
    r'{"list":[{"vod_play_from":"甲","vod_play_url":"1$/play/1"}]}',
  );

  replay(
    '通配元素区分直接子与后代',
    {
      'searchList': "//*[contains(@class,'item-content')]/*[contains(@class,'item-title')]",
      'chapterRoads':
          "//*[contains(@class,'tabs-box')]//*[contains(@class,'list-wrap')]",
      'chapterResult': "//a[contains(@href,'/play/')]",
    },
    '<div class="item-content"><p class="item-title">$anchor</p></div>',
    '<section class="tabs-box"><div><ul class="list-wrap"><li>$anchor$play</li></ul></div></section>',
  );

  replay(
    'API 转页面与列表内相对锚点',
    {
      'searchMode': 'api',
      'searchApiConfig': {
        ...suggest,
        'sourceTemplate': '$_base/anime/@source.html',
      },
      'chapterRoads': "//div[contains(@class, 'play-source')]//ul[contains(@class, 'plays-list')]",
      'chapterResult': ".//a[contains(@href, '/play/')]",
    },
    listBody,
    '<div class="play-source"><ul class="plays-list"><li>$play</li></ul></div>',
    detail: '/anime/8.html',
  );

  replay(
    '当前节点直接取 href',
    {
      'searchList': "//section[contains(@class,'search-results-section')]//a[contains(@class,'video-card')]",
      'searchName': "//span[contains(@class,'video-card-title')]",
      'searchResult': '.',
      'chapterRoads': "//div[contains(@class,'episode-panel')]//div[contains(@class,'episode-list')]",
    },
    '<section class="search-results-section"><a class="video-card" href="/detail"><span class="video-card-title">星</span></a></section>',
    '<div class="episode-panel"><div class="episode-list">$play</div></div>',
    detail: '/detail',
  );

  replay(
    '跨祖先读取文档头的规范链接',
    {
      'searchURL': '$_base/search/@keyword/',
      'searchList': "//div[@class='slide-bottom-small']",
      'searchName': '//h3',
      'chapterRoads': "//div[@class='episode-grid']",
      'chapterResult': "//button/ancestor::html//link[@rel='canonical'] | //a",
    },
    '<div class="slide-bottom-small"><h3>星</h3>$anchor</div>',
    '<head><link rel="canonical" href="/original"></head><div class="episode-grid"><button>首集</button>$play</div>',
    expected: ['$_base/original', '$_base/play/1'],
  );

  replay(
    'POST 搜索与单线路数字分集',
    {
      'searchMode': 'api',
      'searchApiConfig': {
        'request': {
          'url': '$_base/search',
          'method': 'POST',
          'bodyType': 'json',
          'body': {
            'keyword': '@keyword',
            'filter': {
              'type': [2],
            },
          },
        },
        'namePath': r'$.name_cn',
        'sourcePath': r'$.id',
      },
      'chapterMode': 'api',
      'chapterApiConfig': {
        'request': {
          'url': '$_base/episodes',
          'query': {'subject_id': '@source', 'type': 0},
        },
        'roadsPath': '',
        'roadNamePath': '',
        'episodesPath': r'$.data[*]',
        'episodeNamePath': r'$.sort',
        'episodeUrlPath': r'$.sort',
        'episodePage': {
          'url': '$_base/subject/@source',
          'query': {'ep': '@episodeUrl'},
        },
      },
    },
    '{"data":[{"name_cn":"星","id":8}]}',
    '{"data":[{"sort":2}]}',
    expected: ['$_base/subject/8?ep=2'],
  );
}

void _importTests() {
  String encoded(String name) =>
      base64Encode(utf8.encode(jsonEncode({'name': name})));

  group('导入与脱敏分享', () {
    test('方括号或花括号说明可在深链之前，JSON 字段内的深链不单独导入', () {
      final link = 'kazumi://${encoded('分享')}';
      for (final prefix in ['[分享]', '{推荐}']) {
        expect(importKazumiRules('$prefix $link').single.name, '分享');
      }
      final json = jsonEncode({'name': '外层', 'referer': link});
      expect(importKazumiRules(json).single.name, '外层');
    });
    test('单个对象、带 BOM 的数组与不区分大小写的同名覆盖', () {
      expect(importKazumiRules('{"name":"秋"}').single.name, '秋');
      final batch = importKazumiRules(
        '\uFEFF[{"name":"Blue"},{"name":"星"},{"name":"BLUE","api":10}]',
      );
      expect(batch.map((e) => e.name), ['BLUE', '星']);
      expect(batch.first.api, '10');
    });

    test('标准 Base64 加号保留，URL-safe 与省略填充可混在多段说明中', () {
      final normal = encoded('🌠🚀');
      final safe = base64Url
          .encode(utf8.encode('{"name":"⛰️"}'))
          .replaceAll('=', '');
      final rules = importKazumiRules(
        '推荐 kazumi://$normal （第一条）\nKaZuMi://$safe\n结束',
      );
      expect(rules.map((e) => e.name), ['🌠🚀', '⛰️']);
    });

    test('百分号编码整条链接、内嵌换行和大小写兼容', () {
      final payload = encoded('折行测试');
      final link =
          'KAZUMI://${payload.substring(0, 7)}\r\n ${payload.substring(7)}';
      expect(importKazumiRules(Uri.encodeComponent(link)).single.name, '折行测试');
    });

    test('无填充载荷后另起英文说明', () {
      final payload = encoded('无填充').replaceAll('=', '');
      expect(
        importKazumiRules('kazumi://$payload\nThanks!').single.name,
        '无填充',
      );
    });

    test('拒绝非法 UTF-8、非对象、跨协议数据和非规则字段', () {
      for (final value in [
        '',
        '[]',
        '{}',
        '[2]',
        '{"unrelated":true}',
        'kazumi://',
        'kazumi://***',
        'kazumi://%GG',
        'kazumi:///w==',
        'kazumi://W10=',
        'kazumi://${encoded('好')} kazumi://bad',
        '{"name":true}',
        '{"api":1,"searchApiConfig":{"listPath":"..x"}}',
      ]) {
        expect(() => importKazumiRules(value), throwsFormatException);
      }
    });

    test('非法内容的异常消息中没有凭据和原始输入', () {
      expect(
        () => importKazumiRules('{"name":"a","private":"sample-credential",}'),
        throwsA(
          isA<FormatException>().having(
            (e) => e.toString(),
            'message',
            isNot(contains('sample-credential')),
          ),
        ),
      );
    });

    test('单条 128 KiB 以 UTF-8 原文字节计，含无效字段和内部空白', () {
      const envelope = '{"name":"a"}';
      final space = ' ' * (128 * 1024 - envelope.length);
      final exact = envelope.replaceFirst('{', '{$space');
      expect(importKazumiRules(exact).single.name, 'a');
      expect(
        () => importKazumiRules('[${exact.replaceFirst('{', '{ ')}]'),
        throwsFormatException,
      );
      final large = '星' * 44000;
      expect(
        () => importKazumiRules(jsonEncode({'name': large})),
        throwsFormatException,
      );
      expect(
        () => importKazumiRules('kazumi://${encoded(large)}'),
        throwsFormatException,
      );
    });

    test('批量计数先于同名去重，两个入口均拒绝第 501 项', () {
      String batch(int count) => jsonEncode(List.filled(count, {'name': '重复'}));
      expect(importKazumiRules(batch(500)), hasLength(1));
      expect(() => importKazumiRules(batch(501)), throwsFormatException);
      expect(
        () => importKazumiRules('kazumi://${encoded('重复')}\n' * 501),
        throwsFormatException,
      );
    });

    test('批次包含说明的总字节数和规则嵌套层数有上限', () {
      expect(
        () => importKazumiRules('${' ' * (2 * 1024 * 1024)}{"name":"星"}'),
        throwsFormatException,
      );
      expect(
        () => importKazumiRules(
          '{"name":"星","body":${'[' * 1000}0${']' * 1000}}',
        ),
        throwsFormatException,
      );
    });

    test('两阶段公开请求头导入、分享和再次导入不丢失', () {
      const headers = {
        'Referer': '$_base/',
        'Origin': _base,
        'X-Requested-With': 'XMLHttpRequest',
        'X-Bangumi-App': 'client',
        'Connect-Protocol-Version': '1',
        'apikey': 'sb_publishable_abcdefghijklmnopqrst',
        'Authorization': 'Bearer sb_publishable_abcdefghijklmnopqrst',
      };
      final rule = _rule({
        for (final key in ['searchApiConfig', 'chapterApiConfig'])
          key: {
            'request': {'url': '$_base/find', 'headers': headers},
          },
      });
      final imported = importKazumiRules(exportRuleForShare(rule).link).single;
      expect(imported.searchApiConfig.request.headers, headers);
      expect(imported.chapterApiConfig.request.headers, headers);
    });

    test('两阶段凭据大小写和分隔符变体均脱敏，不修改本机配置', () {
      final headers = {
        for (final key in [
          'Authorization',
          'COOKIE',
          'X-Api-Key',
          'Token',
          'Proxy-Authorization',
          'x_access_TOKEN',
          'X-Signature',
          'Set-Cookie',
        ])
          key: 'sample-credential',
        'Accept': 'application/json',
      };
      final rule = _rule({
        for (final key in ['searchApiConfig', 'chapterApiConfig'])
          key: {
            'request': {'url': '$_base/find', 'headers': headers},
          },
        'antiCrawlerConfig': {'captchaScript': 'throw 123'},
      });
      final share = exportRuleForShare(rule);
      expect(share.json, isNot(contains('sample-credential')));
      expect(share.warnings.join(), isNot(contains('sample-credential')));
      expect(share.warnings, hasLength(17));
      expect(rule.searchApiConfig.request.headers, headers);
      expect(rule.antiCrawlerConfig.scriptBlocked, isTrue);
      final clean = importKazumiRules(share.link).single;
      expect(clean.toJson(), jsonDecode(share.json));
      expect(clean.searchApiConfig.request.headers, {
        'Accept': 'application/json',
      });
      expect(clean.chapterApiConfig.request.headers, {
        'Accept': 'application/json',
      });
      expect(clean.antiCrawlerConfig.scriptBlocked, isFalse);
      expect(exportRuleForShare(clean).warnings, isEmpty);
    });
  });
}
