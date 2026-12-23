# SuperXD 动漫扩展 SDK

先按数据来源选一条开发路径。只使用有权访问和分发的内容。下面的地址都用于离线演练，样本、日志和提交中不要保留账号、凭据、真实播放链接或个人信息。

| 路径 | 适用场景 | 交付物与信任来源 |
| --- | --- | --- |
| Track 1 · Kazumi JSON Level 10 | 用 XPath 或 JSON API 就能描述搜索、线路和分集 | 用户自行导入的 JSON 或 `kazumi://` 分享内容，独立确认启用 |
| Track 2 · QuickJS 签名扩展 | 需要多步请求、解析逻辑、版本管理或权限变更审核 | `.sxdanime` 归档及绑定包摘要的签名目录，官方用内置公钥，第三方由用户固定仓库公钥 |

从 SuperXD 根目录执行命令。准备与项目锁文件匹配的 Flutter、Dart 和原生构建工具。下例还用到 Python 3 和 OpenSSL，在同一个终端中使用仓库外的临时工作目录。

```sh
PUB_HOSTED_URL=https://pub.dev flutter pub get --enforce-lockfile
WORK="$(mktemp -d /tmp/superxd-anime.XXXXXXXX)"
DEMO="$WORK/demo"
mkdir -p "$DEMO/samples" "$WORK/packages"
printf '%s\n' '本机离线练习，请勿分发。' > "$DEMO/LICENSE"
```

## Track 1 · 检查 Kazumi 规则

把这份 UTF-8 JSON 保存为 `$WORK/rule.json`。搜索从每个 `article` 里的链接读取名称和地址，选集从每个 `section` 里的链接取集名和播放入口。

```json
{
  "api": "10",
  "type": "anime",
  "name": "星港规则",
  "version": "1",
  "baseURL": "https://anime.example.invalid",
  "searchMode": "xpath",
  "searchURL": "https://anime.example.invalid/search?q=@keyword",
  "searchList": "//article",
  "searchName": ".//a",
  "searchResult": ".//a",
  "chapterMode": "xpath",
  "chapterRoads": "//section",
  "chapterResult": ".//a"
}
```

```sh
PUB_HOSTED_URL=https://pub.dev dart run tool/anime_runner.dart --kazumi-rule "$WORK/rule.json"
```

- 规则使用 `baseURL` 和 `searchURL`，保留大写 `URL`。新规则明确写 `api: "10"`。读取旧规则时缺省等级为 1，高于 10 需要更新引擎。导入按名称去首尾空白并忽略大小写，同名以后者为准，重新导入后须重新启用。每条最多 128 KiB，每批最多 100 条且总计不超过 2 MiB。
- `searchMode` 和 `chapterMode` 各自选 `xpath` 或 `api`，可以混用。XPath 支持 `.`、`.//`、部分轴、谓词及 `|`，可用表达式见 [anime_xpath.dart](../lib/domain/anime_xpath.dart)。`searchURL` 里用 `@keyword`，开启 `usePost` 会将查询字段转成表单。
- API 模式在 `searchApiConfig.request` 或 `chapterApiConfig.request` 中声明绝对 HTTPS `url`、`method`、`query` 及必要的 `headers`。POST 可用 `bodyType` 选择 `none`、`form`、`json` 并给出对应 `body`。搜索用 `@keyword`，选集用 `@source`，主机名和端口保持固定。
- 搜索的 `listPath`、`namePath`、`sourcePath` 默认分别为 `$.data[*]`、`$.name`、`$.url`。受限 JSONPath 只支持根、属性、带引号的键、非负数组下标和数组通配。可用含 `@source` 的 `sourceTemplate` 将标识转成详情地址。
- 选集的 `chapterApiConfig.format` 默认 `nested`，从 `roadsPath` 下的各条线路读取 `episodesPath`。用 `delimited` 时指定 `roadNamesPath` 和 `roadEpisodesPath`，默认依次用 `$$$`、`#`、`$` 分隔线路、分集和字段。`episodePage.url` 可用 `@source`、`@episodeUrl`、`@roadNumber`、`@episodeNumber` 生成播放页，序号从 1 开始。
- 命令只做离线结构检查，校验已填写的模板和 XPath，返回规则数 `rules` 与脱敏警告数 `warnings`。模板可以留空，通过后仍须验证真实响应的字段、选集顺序和播放入口。规则中的 `antiCrawlerConfig.captchaScript` 只产生警告，宿主禁止执行。遇到登录或人工验证应停止自动流程。导入和分享会清理敏感请求头与验证脚本，提交前仍要人工核对 URL、查询参数和正文。

## Track 2 · 从最小搜索扩展起步

在 `$DEMO` 下按以下路径保存文件。需要验证搜索到解析的完整过程时，可直接回放插件中心仓库 `huverse/superxd-plugins-hub` 的 `anime/examples/synth-anime-demo`。该示例还覆盖空结果、异常响应、越权重定向和限流。

```text
demo/
  manifest.json
  LICENSE
  index.js
  icon.png            可选，可换成 icon.webp
  changelog.md        源码说明，放在包外
  samples/suite.json  离线回放，放在包外
```

### manifest.json

```json
{
  "id": "invalid.example.anime.search",
  "name": "星港搜索",
  "version": 1,
  "minAppBuild": 0,
  "lang": "zh-CN",
  "mode": "script",
  "maxContentRating": "everyone",
  "network": [
    {
      "origin": "https://anime.example.invalid",
      "pathPrefix": "/api/search",
      "methods": ["GET"]
    }
  ],
  "capabilities": ["search"],
  "pacing": {"requests": 4, "windowMs": 1000}
}
```

- 上例中除 `pacing` 外的字段均必填。另可填 `routes` 和 `changelog`。清单严格检查字段，漫画的 `sources`、`apiVersion`、`license` 和权限里的 `purpose` 都会被拒绝。正式分发前将示例 `LICENSE` 换成有权使用的完整许可文本。
- `id` 最长 96 个字符，每段由英文字母、数字、下划线和短横线组成，段间用点分隔，发布后保持稳定。`name` 最长 80 个字符。`lang` 最长 32 个字符，首段 2 到 8 个英文字母，后续可用短横线连接 1 到 8 位字母数字子标签。
- **包版本 `version` 是正整数**，上限 2147483647。`minAppBuild` 为最低应用构建号，取 0 到 2147483647。语义版本单独写在目录配置中。
- 本打包器收录 `mode: "script"` 的 `index.js`。客户端底层也能识别 `declarative` 和 `rule.json`，两种入口互斥。单独检查 Kazumi 规则用上文的 `--kazumi-rule`。
- `maxContentRating` 选择 `everyone`、`teen`、`mature`、`adults` 之一。`capabilities` 至少一项，按实际能力填写且不重复。可选清单内的 `changelog` 最长 4096 个 UTF-16 码元，可换行，修改它会改变包摘要。

### index.js

```js
const search = (input, state) => {
  const uri = 'https://anime.example.invalid/api/search?q=' + __urlEncode(input.keyword)
  if (state === null) {
    return {type: 'NeedHttp', plan: {method: 'GET', uri}, continuation: {step: 'parse'}}
  }
  if (state.step !== 'parse' || input.response.status !== 200 || input.response.uri !== uri) throw Error()
  const rows = JSON.parse(input.response.body)
  if (!Array.isArray(rows) || rows.length > 2000) throw Error()
  const value = rows.map(row => {
    if (typeof row.title !== 'string' || !row.title.trim() || row.title.length > 512 ||
        /[\x00-\x1f\x7f]/.test(row.title) ||
        typeof row.id !== 'string' || !/^[a-z0-9_-]{1,64}$/.test(row.id)) throw Error()
    return {name: row.title.trim(), sourceRef: row.id}
  })
  return {type: 'Done', value}
}
defineAnimeSource({search})
```

### samples/suite.json

```json
{
  "format": 1,
  "scenarios": [{
    "requests": [{
      "method": "GET",
      "url": "https://anime.example.invalid/api/search?q=harbor",
      "response": {"status": 200, "body": "[{\"id\":\"harbor\",\"title\":\"星港来信\"}]"}
    }],
    "calls": [{
      "method": "search",
      "input": {"keyword": "harbor"},
      "expect": [{"name": "星港来信", "sourceRef": "harbor"}]
    }]
  }]
}
```

### changelog.md 与图标

```text
> Info
离线演示搜索与作品标识的传递。

> Update
首次提供搜索入口和合成样本。
```

- 打包器允许省略 `changelog.md`，向插件中心提交时请保留。文件为不超过 16 KiB 的 UTF-8 普通文件。按上例顺序各写一次独立标题，两个正文必填，使用纯文本。`> Info` 为单行简介，最多 160 个 UTF-16 码元。`> Update` 可换行，最多 1200 个码元。打包时提取为 `summary` 和 `changelog`，去掉标题，不修改清单。
- 可选一张有分发权的静态 `icon.png` 或 `icon.webp`，不超过 128 KiB，宽高各为 1 到 1024 像素。文件名须与容器匹配。新增或替换图标都要升包版本。

## 脚本和宿主如何配合

每步只注册一次 `defineAnimeSource({search, episodes, resolve})`，按实际方法取舍。所有方法同步接收 `(input, state)`。宿主只会调用清单声明且脚本已提供的入口。客户端的 [AnimeExtensionSearch](../lib/gateway/anime/anime_extension_search.dart) 已定义搜索的输入和结果校验。其他脚本入口通过 [AnimeScriptArbiter.execute](../lib/gateway/anime/anime_script_arbiter.dart) 传递 JSON，下面两项选集和解析格式是插件中心示例的约定。

| 能力 | 输入 | `Done.value` 或用途 |
| --- | --- | --- |
| `search` | `{"keyword":"星港"}` | `[{"name":"星港来信","sourceRef":"harbor"}]`，最多 2000 项，名称和来源标识非空且最长分别为 512 和 8192 个码元 |
| `episodes` | `{"sourceRef":"harbor"}` | 按集序返回如 `[{"name":"第 1 集","episodeId":"ep1"}]` |
| `resolve` | `{"sourceRef":"harbor","episodeId":"ep1"}` | 示例返回 `{"url":"https://anime.example.invalid/media/harbor/ep1.m3u8","isHls":true}`，仅核对数据，回放不会取流 |
| `detail`、`danmaku` | 按扩展约定 | 在样本里固定详情或弹幕的输入和预期 JSON |
| `routes` | 清单 `routes` 数组 | 宿主按清单体检线路。每项含唯一 `id`、`name` 和已获 GET 授权的 `url`，最多 16 条 |

1. 首次 `state` 为 `null`。宿主移除输入里预置的 `response`。回放搜索时只传 `input.keyword`，为最多 16384 个码元的非空字符串。只在上游明确返回空集合时返回空列表，不要用空列表掩盖格式错误。
2. 需要网络时返回 `{type:"NeedHttp",plan:{method,uri,headers,body},continuation}`。`uri` 为绝对 HTTPS 地址，`headers` 可省略，只有 POST 可以带字符串 `body`，最多 64 KiB。`continuation` 为下次调用的 `state`，编码成 UTF-8 JSON 后最多 64 KiB。
3. 宿主再次调用同一方法，保留原输入并添加 `input.response`，含 `status`、最终 `uri`、严格 UTF-8 解码的 `body` 和 `headers`。只透出存在的 `content-type`、`date`、`etag`、`last-modified`、`retry-after`。普通 HTTP 错误状态也要检查。
4. 成功返回 `{type:"Done",value}`。宿主只处理 `Done` 和 `NeedHttp` 两种步骤。抛错、返回无效结构或沿用漫画的 `Fail`、`NeedInteraction` 会导致调用失败。每步重建 QuickJS，跨步只靠 JSON。禁止动态执行代码和 Promise，脚本里独立出现 `async` 或 `import` 会被拒绝，注释和字符串同样受限。

### 网络权限和预算

- `network` 填 1 到 32 条规则。每条用 HTTPS `origin`、`pathPrefix` 和非空 `methods` 数组声明最小范围。只允许 GET 和 POST。`/api/search` 覆盖自身及下级路径，不能匹配 `/api/searchAll`。禁止路径穿越、方法覆盖和含用户信息或片段的地址。
- `includeSubdomains` 默认关闭。开启时也匹配同端口的子域，禁止以公共或共享托管后缀任意扩权。实网通过 `CampusHttp.publicOnly` 检查连接对端。搜索结果的 `sourceRef`、返回的媒体 URL 都不授予额外网络权限。
- 脚本主动设置的每个请求头都要在匹配规则的 `allowedHeaders` 里声明，包括 `accept` 和 `content-type`。每条最多 16 个互不重复的小写名称。单个请求合并命中规则，最多 20 个头，忽略大小写查重，值最长 1024 个码元。拒绝凭据、Cookie、Host、Origin、Referer、代理头和方法覆盖等，完整限制见 [anime_plugin_package.dart](../lib/local/anime_plugin_package.dart)。
- 逐跳复核权限和额度，最多跟随 4 次重定向。POST 只跟随 303 并改用 GET。跨源跳转或 POST 跳转会清空脚本请求头。每次传输最多 15 秒，响应体最多 2 MiB。HTTP 429 触发主机冷却并返回 `rateLimited`，不自动重试。
- `pacing.requests` 可取 1 到 20，`windowMs` 可取 1000 到 60000，默认为每秒 4 次。应用内同一扩展的入口、线路和版本共用滑动窗口。扩大授权、增加能力、提高内容分级或放宽限频等升级需要另行确认。
- 每次调用总时限 45 秒，含排队和传输。普通入口最多 10 步、8 次 HTTP、累计计算 2 秒，`episodes` 为 24 步、20 次、4 秒。每步计算最多 300 毫秒，堆 32 MiB，栈 1 MiB。初始输入最多 1 MiB，含响应的输入最多 5 MiB，每步输出最多 2 MiB，按 UTF-8 JSON 计。
- 宿主助手接收字符串参数。`__domText(html,xpath)`、`__domAttr(html,xpath,name)` 读取首个结果的文本或属性，缺失时返回空串。`__domSelect(html,xpath)` 返回字符串数组。单步最多 16 种 DOM 查询，宿主可能重算当前步骤，避免依赖时钟、随机数或全局副作用。其他常用助手有 `__urlResolve`、`__urlEncode`、`__urlDecode`、`__base64Encode`、`__base64Decode`、`__hexEncode`、`__hexDecode` 和 `__sha256`。

## 离线回放、单步调试和打包

以下命令使用上面的最小示例。先整套回放，再从首个场景取出搜索请求，分别对源码和实际归档单步执行。

```sh
PUB_HOSTED_URL=https://pub.dev dart run tool/anime_runner.dart "$DEMO"
python3 - "$DEMO/samples/suite.json" > "$WORK/search.json" <<'PY'
import json, sys
with open(sys.argv[1], encoding="utf-8") as source:
    first = json.load(source)["scenarios"][0]["requests"][0]
print(json.dumps({"requests": [first]}))
PY
PUB_HOSTED_URL=https://pub.dev dart run tool/anime_runner.dart \
  --dir "$DEMO" --op search --query harbor --fixture "$WORK/search.json"
PUB_HOSTED_URL=https://pub.dev dart run tool/anime_plugin_pack.dart "$DEMO" "$WORK/packages/demo.sxdanime"
PUB_HOSTED_URL=https://pub.dev dart run tool/anime_runner.dart \
  --pkg "$WORK/packages/demo.sxdanime" --suite "$DEMO/samples/suite.json"
PUB_HOSTED_URL=https://pub.dev dart run tool/anime_runner.dart \
  --pkg "$WORK/packages/demo.sxdanime" --op search --input '{"keyword":"harbor"}' --fixture "$WORK/search.json"
```

- 默认回放 `samples/suite.json`，也可以用 `--suite 文件` 指定套件。套件或单步样本最多 16 MiB。每个套件含 1 到 100 个独立场景，每个场景含 1 到 100 个 `calls` 和最多 4096 个 `requests`。场景内按顺序执行调用、消费请求。只为实际发出的请求提供响应，重定向逐跳计数。
- 请求逐项匹配方法、完整 URL、请求头和正文。头名忽略大小写，省略头和正文分别表示空对象、空串。响应须填 `status`，可附 `headers`，正文用 `body` 或 `bodyBase64` 二选一。缺少、多余或不匹配的请求都使回放失败。
- 每个调用在 `expect` 和 `failure` 中选一个。前者比对完整返回值，后者匹配 `restricted`、`budgetExceeded`、`timeout`、`cancelled`、`invalid`、`hostExited`、`network`、`rateLimited` 之一。场景内共享限频窗口，拆开互相独立的失败用例。
- 单步 `--op` 用 `--input` 传内联 JSON 对象。搜索也可改用 `--query`。单步终端输出省略敏感结果，需要逐字段核对请使用套件。未指定 `--fixture` 时默认没有可消费的请求。只有明确获授权后，才可对自己的服务将单步命令的 `--fixture 文件` 换成 `--live`，两者互斥。不要对保留域名示例做实网测试。
- 打包前先建好源码外的输出目录。拒绝多余文件、符号链接和重复图标。包不超过 1 MiB，清单不超过 64 KiB。ZIP 按清单、许可、脚本、可选图标的顺序不压缩存储，清单对象键递归排序，DOS 时间固定为 1980-01-01 00:00。生成后通过客户端 `parseAnimePluginPackage` 复验。
- 包旁的 `demo.meta.json` 原子替换，含包的 `sha256` 及提取的简介和更新说明。两份文件若因中断不一致，请重新打包。签发时会核对摘要。只改包外说明无须提升包版本，仍要递增目录版本。

## 签发和复验

把下面的配置保存为 `$WORK/config.json`。实际签发时换成自己的仓库标识、发布地址和 UTC 发布时间。保持包目录只含本轮拟发布的包和对应旁文件。

```json
{
  "repoId": "invalid.example.anime",
  "name": "星港演练仓库",
  "baseUrl": "https://anime.example.invalid/anime",
  "version": 1,
  "publishedAt": "2026-01-01T00:00:00Z",
  "pluginMetadata": {
    "invalid.example.anime.search": {
      "semver": "1.0.0",
      "summary": "用于离线演示的搜索扩展"
    }
  }
}
```

- `repoId` 与包标识采用相同字符和长度限制，在后续版本保持不变。`baseUrl` 是 HTTPS 发布目录，可用 `--base-url` 覆盖。`name`、`website`、`expiresAt` 可省略。`name` 最多 80 个字符，`baseUrl` 和 `website` 使用不带查询参数或片段的公网 HTTPS 地址。时间用以 `Z` 结尾的 UTC 格式，发布时间不能比当前超前 5 分钟以上，失效时间须晚于发布时间和当前时间。
- `pluginMetadata` 按扩展 ID 配置。`summary` 和 `changelog` 分别覆盖包旁说明，省略字段沿用原值，空串清除对应字段。`semver` 缺省取包版本加 `.0.0`。同一 ID 和包版本必须保留原摘要与语义版本。升级时整数版本和 SemVer 优先级都要严格提高，单改 `+build` 后缀无效。
- 顶层 `version` 是正整数目录版本。首次用 `--first`，输出位置不能已有 `catalog.json`。后续用 `--previous 上次目录文件` 并递增目录版本，两者互斥。若输出位置已有目录，传入的上一版须与它逐字节一致。过期的上一版仅可作为续签依据，仍须通过签名和版本校验。每个 ID 只允许一个在架包。目录含撤回记录最多 200 条，配置文件和签名载荷各最多 1 MiB，信封最多 2 MiB。
- 首签和续签共用输出目录下的 `.catalog.lock`，请保留该文件且不要发布。遇到并发签发冲突，等另一进程结束，核对最新 `catalog.json` 的版本和撤回记录后再续签。
- 本轮省略某个包时，签发器在载荷的 `history` 数组记录最高整数版本、语义版本和包摘要，防止后续重新收录时降级。累计不同 ID 最多 1024 个。省略包不会吊销已安装版本，明确撤回请用 `withdrawn`。

### 第三方本机演练

以下子 shell 在仓库外临时生成一把 Ed25519 测试私钥，退出时清理。两次签发共用同一把钥，第二次撤回示例的包版本 1。示例产物只供本机验证，不要上传。

```sh
(
  set -e
  umask 077
  keys="$(mktemp -d /tmp/superxd-anime-key.XXXXXXXX)"
  trap 'rm -rf -- "$keys"' EXIT
  openssl genpkey -algorithm ED25519 -out "$keys/signing"
  PUB_HOSTED_URL=https://pub.dev dart run tool/anime_catalog.dart \
    --third-party --key-id example-anime --first \
    --input "$WORK/config.json" --packages "$WORK/packages" \
    --output "$WORK/first" --signing-key "$keys/signing"
  PUB_HOSTED_URL=https://pub.dev dart run tool/content_signing.dart check-anime "$WORK/first/catalog.json" --third-party

  python3 - "$WORK/config.json" > "$WORK/next.json" <<'PY'
import json, sys
with open(sys.argv[1], encoding="utf-8") as source:
    config = json.load(source)
config.update(version=2, publishedAt="2026-01-02T00:00:00Z")
del config["pluginMetadata"]
config["withdrawn"] = [{"id": "invalid.example.anime.search", "version": 1}]
print(json.dumps(config))
PY
  mkdir "$WORK/empty"
  PUB_HOSTED_URL=https://pub.dev dart run tool/anime_catalog.dart \
    --third-party --key-id example-anime --previous "$WORK/first/catalog.json" \
    --input "$WORK/next.json" --packages "$WORK/empty" \
    --output "$WORK/next" --signing-key "$keys/signing"
  PUB_HOSTED_URL=https://pub.dev dart run tool/content_signing.dart check-anime "$WORK/next/catalog.json" --third-party
)
```

- 正式维护使用仓库外专用的 Ed25519 PKCS#8 PEM，长期安全保管，续签沿用同一公钥和 `keyId`。标识取 1 到 32 位小写字母、数字、点、下划线或短横线，以字母或数字开头。续签先用本次签名身份验证上次目录。下架通过 `withdrawn` 指向上一版的 ID 和整数版本，后续保留撤回记录。已撤回版本不可重新上架。
- `SignedContent.animePlugin` 对 `SXD1-animeplugin\n` 前缀和原始 UTF-8 载荷字节签名，末尾的 `\n` 是单个换行。漫画签名域不能复用。信封含 `signed` 和 `signatures`，第三方另附单项 `signers`，声明 `keyId` 和无填充 base64url 编码的 32 字节公钥。
- 载荷的 `format` 为 1。每个在架的 `plugins[]` 条目含 ID、名称、整数版本、语义版本、语言、分级、最低构建号以及包的 `url`、`sha256` 和字节数 `size`。有图标时另含 `iconUrl` 和 `iconSha256`。包与图标的摘要分别使用 64 位小写十六进制。
- `check-anime` 加 `--third-party` 会先尝试官方钥，再检查自荐公钥。根据 `mode` 确认实际签名类型，第三方还须通过独立可信渠道核对完整公钥 SHA-256 指纹和 `keyId`。自荐公钥本身不赋予信任。客户端首次绑定后只认已固定的仓库身份。安装时核对包大小、摘要、ID、版本和最低构建号。新安装默认停用，启用与扩权单独确认。用户可手动回滚到仍可用的本机上一版，已核对的最高版本记录继续保留。
- 本机演练结束后，确认不再需要样本及两次签发结果，再清理本次创建的 `$WORK` 临时目录。

### 官方模式与发布顺序

官方维护者用 `ANIME_SIGNING_KEY` 指向已获动漫签名授权的仓库外私钥文件。以下为首次签发的命令形式，`RELEASE_CONFIG`、`RELEASE_PACKAGES` 和 `RELEASE_DIR` 分别指向正式配置、待签包目录和发布暂存目录。官方签发和检查均省略第三方参数，临时测试钥无法通过内置公钥校验。

```sh
PUB_HOSTED_URL=https://pub.dev dart run tool/anime_catalog.dart \
  --input "${RELEASE_CONFIG:?}" --packages "${RELEASE_PACKAGES:?}" \
  --output "${RELEASE_DIR:?}" --signing-key "${ANIME_SIGNING_KEY:?}" --first
PUB_HOSTED_URL=https://pub.dev dart run tool/content_signing.dart check-anime "${RELEASE_DIR:?}/catalog.json"
```

获准发布后，先提供 `plugins/<sha256>.sxdanime` 和去重的 `icons/<sha256>.png` 或 `.webp`，最后替换 `catalog.json`。包与图标分别按各自原始字节计算摘要。只公开这些发布文件。插件中心为动漫单独使用 `dist/anime/`，漫画沿用原目录。门户可提示 `superxd-plugins://add-repo?module=anime&…`，实际接收能力以所用客户端为准，添加前仍须核对仓库地址和指纹。

## 常见失败的定位顺序

- `requests[0].url` 不匹配时，先检查 `plan.uri` 与样本的 `url`。注意查询参数顺序、空格编码、重定向及前缀路径。请求不匹配会单独报错，即使场景预期失败也不能跳过。
- `restricted` 时，对照当前跳的地址、方法和请求头查清单。脚本没有发出请求就失败时，再检查是否引用禁用语法和未声明的入口。
- `rateLimited` 时，检查同一场景累计请求数和 429。离线回放固定限频时钟，不通过睡眠等待窗口恢复。
- `invalid` 时，先核对响应状态、JSON 结构和 `Done.value`。单步终端只显示类型及数量或长度，详细内容在本机合成样本中比对。
- 复验不通过时，依次核对签名域、是否为第三方、固定的公钥与标识、UTC 时间和保留的上一版。不要改用 `--first` 绕过旧目录检查。
