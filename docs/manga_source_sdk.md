# 漫画图源 SDK

- 自托管 Suwayomi、Komga、Kavita 或 OPDS 可直接[连接书库](toolbox.md#连接自托管书库)。本指南介绍经签名目录分发的 JavaScript 图源。只适配有权访问和分发的内容。
- 以下样例只用合成数据。先在仓库外建一个 `demo/` 目录，准备下列文件。命令从 SuperXD 根目录执行，用 `DEMO` 指向该目录。离线回放使用与应用相同的 QuickJS 执行器，不访问示例地址。

## 最小可运行扩展

`demo/manifest.json`

```json
{
  "id": "com.example.catalog",
  "name": "示例书库",
  "version": "1.0.0",
  "apiVersion": 1,
  "minAppBuild": 0,
  "license": "MIT",
  "network": [
    {"origin":"https://api.example.com","pathPrefix":"/books","methods":["GET"],"purpose":"metadata","allowedHeaders":["platform"]},
    {"origin":"https://cdn.example.com","pathPrefix":"/images/","methods":["GET"],"purpose":"image","includeSubdomains":true,"allowedHeaders":["webp"]}
  ],
  "pacing": {"requests":4,"windowMs":1000},
  "sources": [{
    "stableId":"main","name":"示例书库","language":"zh","rating":"everyone",
    "capabilities":["popular","chapters","pages","resolveLink"],
    "filters":[{
      "id":"status","label":"状态","type":"select","options":["on","end"],
      "optionLabels":{"on":"连载中","end":"已完结"},"hint":"按连载状态筛选"
    }]
  }]
}
```

`demo/index.js`

```js
const done = value => ({type: 'Done', value})
const popular = (input, state) => {
  if (state === null) {
    const status = input.filters.status
    const uri = 'https://api.example.com/books?cursor=' + __urlEncode(input.cursor ?? '') +
      (status ? '&status=' + __urlEncode(status) : '')
    return {
      type: 'NeedHttp',
      plan: {method: 'GET', uri, headers: {Accept: 'application/json', platform: 'app'}, responseEncoding: 'utf-8'},
      continuation: {step: 'books'}
    }
  }
  const result = JSON.parse(input.response.body)
  if (!Array.isArray(result.items)) return {type: 'Fail', code: 'corrupt'}
  return done({items: result.items, nextCursor: result.nextCursor ?? null})
}
defineMangaSource({
  popular,
  resolveLink: input => done(input.url === 'https://api.example.com/comic/42' ? {mangaKey: 'b1'} : null),
  chapters: () => done([{key: 'c1', title: '第 1 话', number: 1, scanlator: '单行本'}]),
  pages: () => done([{
    url: 'https://cdn.example.com/images/1.png',
    headers: {Referer: 'https://api.example.com/books', webp: '1'}
  }])
})
```

`demo/LICENSE` 放入与清单一致的完整许可文本。`demo/samples/suite.json` 用于回放，下面的样本同时核对请求、下一页游标和页面请求头。

```json
{
  "format": 1,
  "scenarios": [{
    "source": "main",
    "requests": [{
      "method": "GET",
      "url": "https://api.example.com/books?cursor=",
      "headers": {"accept":"application/json","platform":"app"},
      "response": {"status":200,"body":"{\"items\":[{\"key\":\"b1\",\"title\":\"星空\"}],\"nextCursor\":\"p2\"}"}
    }],
    "calls": [
      {"method":"popular","expect":{"items":[{"key":"b1","title":"星空"}],"nextCursor":"p2"}},
      {"method":"resolveLink","input":{"url":"https://api.example.com/comic/42"},"expect":{"mangaKey":"b1"}},
      {"method":"chapters","input":{"mangaKey":"b1"},"expect":[{"key":"c1","title":"第 1 话","number":1,"scanlator":"单行本"}]},
      {"method":"pages","input":{"mangaKey":"b1","chapterKey":"c1"},"expect":[
        {"url":"https://cdn.example.com/images/1.png","headers":{"Referer":"https://api.example.com/books","webp":"1"}}
      ]}
    ]
  }]
}
```

```sh
export PUB_HOSTED_URL=https://pub.dev
export DEMO=/path/to/demo
dart run tool/manga_runner.dart "$DEMO"
```

## 扩展包和清单

- `.sxdmanga` 是 ZIP，打包时依次写入根目录的 `manifest.json`、`index.js` 和 `LICENSE` 三个非空 UTF-8 文件，最后写入可选图标。源码目录还可有 `samples/` 和 `changelog.md`，两者都不进 ZIP。包不超过 1 MiB，解压合计不超过 2 MiB，清单不超过 64 KiB，脚本不超过 1 MiB。将输出放在源码目录外。
- 图标放在清单旁，文件名为 `icon.png` 或 `icon.webp`，最多一张。请使用有权分发的静态 PNG 或 WebP，最大 128 KiB，宽高各不超过 1024 像素。打包检查文件头与完整性，应用安装前还会探测格式和尺寸。新增或更换包内图标须提升扩展版本。
- `id` 用至少两段点分的小写标识符，每段以字母开头，可含数字、下划线和连字符，最长 80 字符。`superxd.builtin.` 保留给内置源。`version` 用语义化版本，`apiVersion` 固定为 1，`minAppBuild` 是最低构建号。`license` 填 `mangaPluginLicenses` 白名单中的 SPDX 标识。
- `sources` 包含 1 至 20 个图源，`stableId` 在包内唯一，最长 48 字符，格式为 `[a-z][a-z0-9_-]*`。发布后固定 `id` 和 `stableId`，两者共同决定书架绑定。`name`、`language` 和 `rating` 必填，分级选 `everyone`、`teen`、`mature` 或 `adults`。`updateStrategy` 默认 `alwaysUpdate`，仅取一次用 `onlyFetchOnce`。
- `capabilities` 只填实现的入口名，至少一个。常用入口见下文的输入与返回值表。不要把 CLI 的 `image` 写进清单。
- `filters` 和 `preferences` 分别最多 16 项，每项含组内唯一的 `id`、`label` 和 `type`。筛选支持 `select`、`sort`、`toggle`、`text`，偏好支持 `choice`、`toggle`、`text`。选项型字段用 `options` 给出 1 至 40 个不同字符串。值均为字符串，开关用 `"true"` 或 `"false"`。偏好可填 `defaultValue`，标记 `sensitive: true` 的偏好不传给脚本。
- 筛选和偏好都可加 `optionLabels` 和 `hint`。显示名的键必须在 `options` 中，每个显示名为 1 至 64 个字符。没有映射的选项显示原值。`hint` 在控件下方显示，最多 160 个字符。两者都用单行纯文本，禁止控制字符与 HTML。提交、保存和校验始终使用原值，例如用户看到“连载中”，脚本收到 `input.filters.status === 'on'`。
- `network` 最多 32 条，每条由公网 HTTPS 源、路径前缀、方法列表和用途组成。`pathPrefix` 按完整路径段匹配，`/books` 可访问 `/books/1`，不能访问 `/bookstore`。`metadata` 可用 GET 或 POST，`image` 要允许 GET。
- `includeSubdomains` 默认为 `false`。开启后同时授权原主机与其子域名，端口必须相同。不要在 `origin` 写星号。IP、单标签主机不能开启。对于 `manga_plugin_models.dart` 中列出的公共或共享后缀，后缀前至少再限定两级域名。每次重定向仍须命中规则，升级时扩大授权需用户确认。
- `pacing` 是整个扩展共享的滑动窗口。`requests` 取 1 至 100，`windowMs` 取 100 至 600000，默认每 1000 毫秒 4 次。图片、封面和重定向都计入。普通请求达到上限返回 `rateLimited`。同次 `chapters` 调用的后续 GET 可在剩余时限内排队等窗口开放。自动封面请求会提前排队，为手动浏览留出额度。HTTP 429 不自动重试。

### 请求头授权

- 每条 `network` 规则可用 `allowedHeaders` 声明最多 16 个互不重复的小写名称，格式为 `^[a-z0-9][a-z0-9-]{0,47}$`，省略时为空。安装时会列出所申请的请求头，升级新增权限需重新确认。
- 按 HTTPS 源、路径段、方法和用途合并所有匹配规则的声明。`NeedHttp` 使用 `metadata`，页面和封面使用 `GET` 的 `image` 规则。`authorization`、`platform`、`version`、`webp`、`sec-fetch-dest` 等都要逐个声明。请只为需要它们的路径授权。声明只允许脚本提供值，宿主不会把账号凭据、验证 Cookie 或敏感偏好交给脚本。
- 脚本每次最多提供 20 个请求头，名称忽略大小写且不能重复。值必须是字符串，最长 1024 字符，不能含控制字符。内置允许 `accept`、`accept-language`、`content-type`、`user-agent`、`x-requested-with`。
- 禁止声明或由脚本设置 `host`、`cookie`、`set-cookie`、`connection`、`keep-alive`、`te`、`trailer`、`transfer-encoding`、`upgrade`、`content-length`、`expect`、`forwarded`、`via`、`accept-encoding`，以及以 `proxy-` 或 `x-forwarded-` 开头的名称。
- `referer`、`origin` 也禁止写入 `allowedHeaders`。脚本可按专门的来源规则设置它们，值必须是清单已授权主机和端口的 HTTPS 地址，不得带用户信息或片段。
- 每次重定向都按新地址和实际方法重新检查，包括同站点跳转。默认只保留 `accept`、`accept-language`、`user-agent` 与宿主设置的 `accept-encoding`。其余请求头仅在目标规则明确声明时才可保留。已移除的值不会在后续跳转中恢复。

### 线路与测速

在 `sources[]` 的图源对象中可选填 `routes`。下例复用上文的 `cdn.example.com` 子域与 `/images/` 授权。脚本应按 `input.preferences.imageHost` 选取实际图床。

```json
{
  "preferences": [{
    "id":"imageHost","label":"图床线路","type":"choice",
    "options":["a.cdn.example.com","b.cdn.example.com"],
    "optionLabels":{"a.cdn.example.com":"线路一","b.cdn.example.com":"线路二"}
  }],
  "routes": [{
    "prefId":"imageHost","label":"图床线路","kind":"image",
    "options":[
      {"value":"a.cdn.example.com","probeUri":"https://a.cdn.example.com/images/sample.png","method":"HEAD","purpose":"image"},
      {"value":"b.cdn.example.com","probeUri":"https://b.cdn.example.com/images/","purpose":"image","expectedStatuses":[200,301,302,404]}
    ]
  }]
}
```

- 每组 `prefId` 唯一，指向本图源的非敏感 `choice` 偏好。每个 `value` 必须是该偏好的选项，组内不能重复。显示名沿用偏好的 `optionLabels`。组名填 `label`，`kind` 可选 `api`、`site`、`reader`、`image` 或 `other`。
- 每项的 `probeUri` 选稳定、公开、无副作用的 HTTPS 地址。方法 `method` 默认 `GET`，也可填 `HEAD`。两者都按 `GET` 校验已有 `network` 规则，主机、端口、路径与 `purpose`（`metadata` 或 `image`）均须匹配。可选 `headers` 遵循上述请求头授权。地址和请求头均不得携带凭据。
- 默认将 2xx 和 3xx 视为可用。显式填写 `expectedStatuses` 时只接受列出的状态码。优先用小型样图。若图床没有固定公开样图，可在图片授权路径（不带查询参数）上加入 404，表示能连到图床节点。实际图片是否存在仍需读图时确认。
- 只有在 `metadata` 的 `GET` 目标上声明 `"responseFormat":"jsonItems"`，才会校验目录响应并参与推荐。要求 HTTP 200、完整且小于 32 KiB 的 UTF-8 JSON 对象，`items` 为数组，每项须有非空字符串 `key` 和 `title`。顶层另可含 `"code":0` 和 `"success":true`，例如 `{"items":[],"code":0}`。其他格式、登录页和业务错误均不参与推荐。
- 省略 `routes` 时，宿主从普通选择偏好和已有授权推导线路。未声明响应格式的探测只检查连通性，无法匹配探测地址的线路只供手动切换。测速仅由前台操作触发，自动切换默认关闭。换线后的目录自动重读只允许 GET，脚本需要 POST 时由用户手动刷新。

## QuickJS 调用约定

- 脚本调用一次 `defineMangaSource({…})`。每个方法同步接收 `(input, state)`，`input.source` 为 `stableId`，`input.preferences` 为普通偏好。每步重建引擎，不能跨步保存全局状态或 DOM 句柄。禁用 `eval` 与 `Function`，不返回 Promise。
- `chapters` 每次调用最多 24 步、20 次 HTTP 请求，其他入口最多 10 步、8 次请求。重定向逐跳计数，仍受 `pacing` 限制。单步计算最多 300 毫秒，累计计算预算为普通入口 2 秒、`chapters` 4 秒，含等待总时限 45 秒。教务抢占后宿主最多重算当前步骤两次，已用计算时间仍计入总预算，沿用原输入与续跑状态，不重发 HTTP。堆 32 MiB，栈 1 MiB。每步返回以下四类 JSON 对象之一。

1. `{type:"NeedHttp",plan:{method,uri,headers,body,responseEncoding},continuation}` 发起元数据请求。`uri` 是绝对地址。`headers`、`body`、`responseEncoding` 可省略，仅 POST 可带字符串正文，最多 64 KiB。`continuation` 是可 JSON 序列化的状态，编码为 UTF-8 JSON 后最多 64 KiB。长篇分页时只保存必要的章节字段和游标。首次 `state` 为 `null`，响应后宿主再次调用同一方法并传入这份状态。
2. `{type:"Done",value}` 返回入口结果。整步输出的 UTF-8 JSON 最多 2 MiB。
3. `{type:"Fail",code:"corrupt"}` 结束本次调用。`code` 使用 `MangaErrorCode` 枚举名，例如 `unauthorized`、`restricted`、`rateLimited`、`corrupt`。
4. `{type:"NeedInteraction",handle:"verify_1"}` 要求用户手动验证。`handle` 匹配 `[a-zA-Z0-9_:.~-]{1,128}`。验证入口取自获授权的 GET 元数据规则。符合联网策略的前台操作完成验证后可重跑一次，同一操作通过 `input.interaction` 收到标记。脚本读不到会话 Cookie。

- `input.response` 给出 `status`、最终 `uri`、字符串 `body` 和 `headers`。元数据响应体上限 4 MiB。完整输入 JSON 经转义后最多 5 × 1024² 个 UTF-16 码元，使用 Base64 时应计入编码膨胀。`responseEncoding` 默认 `utf-8` 严格解码，`utf-8-lossy` 替换非法序列，`latin1` 按单字节解码，`base64` 保留二进制信息。响应头只透出 `content-type`、`date`、`etag`、`last-modified`、`retry-after`、`x-total-count`、`x-page`、`x-pages` 中存在的项。HTTP 429 仍由宿主处理冷却并返回 `rateLimited`。
- 应用同步一本书时，`details` 和 `chapters` 共用本轮成功的元数据 GET。完整 URI、规范化后的请求头（头名忽略大小写，值区分大小写）和 `responseEncoding` 都相同时才复用。命中仍检查权限，不重复请求或扣限频额度。只收未跳转、完整且通过验证页检查的 2xx，单个响应体最多 4 MiB，合计最多 16 MiB。POST、限流和失败响应不复用。同步结束即释放，下一次重新获取。独立的 CLI 调用各自发请求。

## 入口输入与 Done.value

| 入口 | input 的额外字段 | 返回值 |
| --- | --- | --- |
| `popular`、`latest`、`search` | `query`、`cursor`、`filters` | `{items:[书目],nextCursor:"p2"}`，每页最多 500 本。首请求游标为空，末页省略 `nextCursor` 或给 `null` |
| `filters` | 无 | 至多 16 项筛选定义，格式同清单，动态项可省略 `label` |
| `resolveLink` | `url`，翻页时另有 `cursor` | `null`、书键字符串、`{mangaKey:"b1"}`（兼容 `{key:"b1"}`）或 `{items:[书目],nextCursor?}` |
| `details` | `mangaKey` | 单个书目，`key` 与请求一致 |
| `chapters` | `mangaKey` | 1 至 10000 个 `{key,title,number?,uploadDate?,scanlator?}`。章号为有限数，上传时间为 Unix 毫秒整数 |
| `pages` | `mangaKey`、`chapterKey` | 按阅读顺序返回 1 至 9999 个图片地址或页面对象。兼容旧方法名 `getPageList` |
| `resolveImage` | `uri` | 一个图片地址或页面对象。原地址和解析结果都要符合 `image` 规则 |

- 书目必填 `key`、`title`。书章键均使用稳定字符串 `[a-zA-Z0-9_:.~-]{1,512}`。标题等展示字段用纯文本，避免 HTML、地址和凭据。书目还可填 `author`、`status`（如 `ongoing`）、`tags`（字符串数组，兼容 `genre`）、`description`（兼容 `synopsis`，最多 4096 字符，可换行）、`cover`（兼容 `coverUrl`）。
- `chapters[].scanlator` 是汉化组或分组名，例如“默认”“单行本”“番外”。缺失或为 `null` 时兼容 `group`。使用最长 120 字符的纯文本，去除首尾空白后为空则视为未分组。同步时按章节键更新分组，详情页可按组筛选。
- 封面与页面均可返回绝对 HTTPS 地址字符串或 `{url,headers?,decrypt?}`。`uri` 可代替 `url`，二者只填一个。单张封面最多 8 MiB，直接给出最终地址，封面不调用 `resolveImage`。页面还可加 `descramble`，由宿主根据图像尺寸核验并重组。`resolveImage` 返回的同名请求头和分块声明覆盖页面原有值。发送前按最终地址校验合并后的请求头，越权时拒绝取图。
- 仅封面对象支持可选的 `alternates`，按顺序提供最多两个 HTTPS 地址字符串。每个地址均须满足清单的 `image` GET 和请求头权限。正文页不解释这个字段。手选图床后，原图仍参加原生回退。中继资格由宿主根据仓库、签名和安装包核验，扩展无法自行声明。

### 加密图片

- `pages` 的每页对象与书目的 `cover`（兼容 `coverUrl`）对象均可附带 `decrypt: {algorithm: 'aes-cbc', key: 'demo', ivPrefixBytes: 16}`。`resolveImage` 也可返回该字段，提供时整体覆盖原声明，省略时沿用原声明。
- `key` 和 `keyBase64` 只填一个。`key` 为非空字符串，按 UTF-8 编码后取前 32 字节，不足时在末尾补零。`keyBase64` 使用规范标准 Base64，解码后必须为 16、24 或 32 字节。
- 页面响应体最多 32 MiB，封面最多 8 MiB，前 16 字节是 IV，后接 AES-CBC 密文，填充为 PKCS#7。宿主识别到明文图片头时跳过解密。封面在解密后生成缩略图并仅缓存明文，在线阅读和下载在解密后验图并按可选的 `descramble` 重组；缓存、书库封面和离线 CBZ 均不保存密钥。

### 粘贴链接

- 目录和全局搜源会识别去掉首尾空白后的 HTTP 或 HTTPS 链接。只有无用户信息的 HTTPS 链接才可能进入 `resolveLink(input, state)`，且必须声明该能力并命中一条 `metadata` 的主机与端口。子域按 `includeSubdomains` 授权。页面路径可以与 API 不同，实际请求仍检查路径、方法与用途。未命中返回空页，不把链接交给关键词搜索或自托管书库。
- 脚本收到 `input.url` 与普通偏好。请只粘贴公开地址，避免在查询参数或片段里携带敏感信息。未识别返回 `done(null)`。返回书键后，应用调用已声明的 `details` 并核对书键，未声明时以书键作为标题。作者页或分类页可直接返回目录，下一页仍调用 `resolveLink`。CLI 和离线套件只校验本次入口的返回值，不自动追加详情调用。

### 动态筛选

- 在 `capabilities` 中声明 `filters`，并为 `defineMangaSource` 增加同名方法。可直接 `Done`，也可先 `NeedHttp` 读取最新选项。省略的 `label` 沿用同一 `id` 的清单标签，清单没有该项时使用 `id`。下例中选项值为 `sf` 和 `life`。

```js
const filters = () => done([{
  id: 'genre', type: 'select', label: '题材', options: ['sf', 'life'],
  optionLabels: {sf: '科幻', life: '日常'}, hint: '选择题材'
}])
```

- 仅在目录或单选图源的全局搜源中打开筛选面板时加载。普通搜索不会预取。按图源实例和普通偏好指纹在工作区内存中最多保留 32 项，成功后 6 小时内复用。偏好变更后重新加载。失败时保留上次结果，无缓存则回退到清单，30 秒后或按限流给出的重试时间再试。提交值必须符合清单或当前缓存的定义。返回空数组表示没有动态选项。

## 分块图片

```json
[
  {"url":"https://cdn.example.com/images/1.png","descramble":{"mode":"grid","rows":2,"cols":2,"order":[2,0,3,1]}},
  {"uri":"https://cdn.example.com/images/2.png","descramble":{"mode":"stripHorizontal","slices":4,"seedShuffle":{"algorithm":"xorshift32","seed":17}}}
]
```

- `grid` 需要 `rows` 和 `cols`，`stripHorizontal` 或 `stripVertical` 需要 `slices`，`fixedTile` 需要像素尺寸 `tileWidth` 和 `tileHeight`。最多 4096 块。
- `order` 与 `seedShuffle` 二选一。`order` 是从 0 开始、无重复、无遗漏的完整置换。`mapping` 默认 `destToSrc`，即 `order[目标块]` 给出源块编号，也可用 `srcToDest`。`seedShuffle.algorithm` 支持 `lcg32`、`xorshift32`、`mulberry32`、`md5Strip`，`seed` 用 JS 安全整数或不超过 256 字符的非空字符串。
- `remainder` 默认 `keepTrailing` 保留尾边，`includeInLast` 将余量并入末块。`transform` 取 `none`、`flipH`、`flipV`、`rot90`、`rot180` 或 `rot270`，也可按目标块逐个给出等长数组。

## 宿主助手

- 每步最多调用 4096 次。助手参数和结果各自编码为 JSON 后不得超过 4,194,304 个字符。DOM 每步最多解析 8 次、累计 8 MiB、8192 个句柄，CSS 最长 256 字符。

| 方法 | 输入与输出 |
| --- | --- |
| `__extractNextJs(html)` | 从页面提取已解码的 JSON 对象或数组，未提取到时返回空数组 |
| `__domParse(html)` | 返回文档根元素句柄，可能为 0 |
| `__domSelect(node, css)`、`__domSelectOne(node, css)` | 全部匹配句柄数组，或首个匹配句柄，单选未命中返回 `null` |
| `__domText(node)`、`__domAttr(node, name)` | 去首尾空白的文本，或属性值，缺少属性返回 `null` |
| `__domInnerHtml(node)`、`__domOuterHtml(node)` | 内部 HTML，或含节点自身的 HTML |
| `__sha256(text)`、`__sha1(text)`、`__md5(text)` | UTF-8 文本摘要，返回小写十六进制 |
| `__hmacSha256(key, data)`、`__hmacSha1(key, data)` | 两个参数均按 UTF-8 处理，返回小写十六进制 |
| `__aesDecrypt(cipherBase64, key, iv, mode, padding, output)` | AES 解密。参数和默认值见下文 |
| `__base64Encode(text)`、`__base64Decode(b64)` | UTF-8 文本与 Base64 互转 |
| `__hexEncode(text)`、`__hexDecode(hex)` | UTF-8 文本与十六进制互转 |
| `__base64EncodeHex(hex)`、`__base64DecodeHex(b64)` | 原始字节的十六进制与 Base64 互转 |
| `__urlResolve(base, relative)` | 解析相对地址 |
| `__urlEncode(text)`、`__urlDecode(text)` | 按查询参数编解码，空格与 `+` 互转 |
| `__inflateRaw(b64)`、`__gzipDecompress(b64)` | 对 Base64 字节做原始 DEFLATE 或 gzip 解压，返回 UTF-8 文本，解压最多 4 MiB |

- `const chunks = __extractNextJs(html)` 先提取 `<script id="__NEXT_DATA__">` 中的 JSON 对象，再将 `self.__next_f.push([1, "..."])` 的字符串按顺序反转义并拼接，读取 `id:{...}`、`id:[...]` 或裸 JSON。跳过损坏记录，不执行网页脚本。单次输入最多 2 MiB，与 DOM 共用每步 8 MiB 输入预算。最多读取 4096 个推送块和 4096 个候选，嵌套深度最多 64，返回最多 128 项，整个数组编码后不超过 2 MiB。仍受单步计算与脚本输出预算约束。
- AES 密文解码后最多 2 MiB，长度为 16 字节的整数倍。密钥取 16、24 或 32 字节。密钥和 IV 默认按 UTF-8 处理，也可加 `utf8:`、`hex:` 或 `base64:` 前缀。`mode` 默认 `cbc`，需要 16 字节 IV，`ecb` 传 `null` 作为 IV。`padding` 默认 `pkcs7`，还支持 `zero`、`none`。`output` 默认 `utf8`，还支持 `hex`、`base64`。

## 回放、单步调试与打包

- 只传 `--suite 目录/samples/suite.json` 时从上一级插件目录加载源码，其他位置的套件需另给 `--dir` 或 `--pkg`。套件中每个 `scenario` 独立运行，`source` 省略时选清单第一个图源。`calls` 和 `requests` 分别按顺序执行和消费。回放固定 `Date.now()` 和 `Math.random()`，同一场景内的请求共享限频窗口。
- 请求匹配 `method`、完整 `url`、`body`（默认空串）和给定的请求头。`response` 必填 `status`，可附 `headers`，正文选 UTF-8 的 `body` 或二进制的 `bodyBase64`。缺少或多余的请求都会报错。
- 调用用 `expect` 精确比较结果，或用 `failure` 断言错误码。`"failure":"NeedInteraction"` 匹配带验证标记的交互请求。`image` 输入页面对象并按需执行 `resolveImage`，期望值包含解密后、分块重组前的 `bytes` 字节数和 `sha256` 小写十六进制摘要。
- 单步调试时，`--fixture` 可直接使用上例 `scenarios[0]` 的对象，仅需保留 `requests` 数组。只有显式使用 `--live` 才发真实 HTTPS 请求，不能与 `--fixture` 并用。未指定二者时只运行无需请求的操作。实测仅连接已获授权的服务，分享结果前移除临时链接、`authorization`、签名头等敏感数据。

```sh
export WORK="$(mktemp -d)"
mkdir "$WORK/packages"
dart run tool/manga_runner.dart --dir "$DEMO" --source main --op pages --manga-key b1 --chapter-key c1
dart run tool/manga_runner.dart --dir "$DEMO" --op resolveLink --url https://api.example.com/comic/42
dart run tool/manga_plugin_pack.dart "$DEMO" "$WORK/packages/demo.sxdmanga"
dart run tool/manga_runner.dart --pkg "$WORK/packages/demo.sxdmanga" --suite "$DEMO/samples/suite.json"
```

- `--op` 支持 `popular`、`latest`、`search`、`filters`、`resolveLink`、`details`、`chapters`、`pages` 和 `image`。搜索词、游标、图片地址分别用 `--query`、`--cursor`、`--image-url`。可重复使用 `--pref key=value` 和 `--filter key=value` 传清单已声明的普通偏好和筛选值。结果 JSON 包括耗时，`pages` 还报告页数与重组页数。单步输出的页面和封面 `decrypt` 只保留算法与 IV 前缀长度，省略密钥。

## 签发与验签

SuperXD 不预装第三方仓库。维护者自行保管 Ed25519 私钥，用户首次添加时确认公钥指纹。第三方目录无需修改客户端的官方公钥表。

### 准备目录

沿用上面的 `$WORK/packages`，在 `$WORK/config.json` 写入配置。每次签发按实际 UTC 时间更新 `publishedAt`。`name` 为最多 80 个字符的纯文本，`website` 为公网 HTTPS 地址，两者和 `expiresAt` 均可省略。`--base-url` 可覆盖 `baseUrl`。

```json
{
  "version": 1,
  "name": "示例扩展仓库",
  "website": "https://example.com",
  "publishedAt": "2026-12-20T00:00:00Z",
  "baseUrl": "https://repo.example.com",
  "pluginMetadata": {
    "com.example.catalog": {"summary":"合成书目示例","changelog":"支持按状态筛选\n可粘贴书目链接"}
  }
}
```

签发工具从每个扩展包的 `sources[].language` 收集语言，转成小写、去重、排序后写入签名目录的 `plugins[].languages`，例如 `["en","zh"]`。每个扩展最多列出 16 个语言标签，每个最长 24 个字符。续签时会保留撤回条目的语言。此字段可选，旧目录缺少它时仍可安装，安装后按清单中的图源语言筛选。

### 目录图标

- 签发工具提取包内图标，以原始文件的 SHA-256 命名，在签名条目中写入 `iconUrl` 和 64 位小写十六进制 `iconSha256`。图标地址必须与包下载地址同源，使用公网 HTTPS，禁止用户信息、查询参数和片段。无图标的旧包和目录仍可使用。
- 对不能更改的旧包，可在 `--packages` 的 `demo.sxdmanga` 旁另放 `demo.icon.png` 或 `demo.icon.webp` 供目录展示，沿用包内图标的格式和大小限制。两种来源不能同时提供。仅本机模式下不会联网取图标。

### 扩展简介和更新说明

- `summary` 为最多 160 字的单行纯文本，显示在可安装列表。`changelog` 为最多 1200 字的纯文本，保留换行，更新前可在详情里展开。两项都可省略，非空时写入签名载荷的对应 `plugins[]` 条目。留空时沿用原目录格式和字节，撤回记录保留原说明。
- 可在 `--packages` 的 `demo.sxdmanga` 旁放 `demo.meta.json`，内容如 `{"summary":"合成书目示例","changelog":"新增筛选"}`。也可按上例在 `--input` 的 `pluginMetadata` 中按扩展 ID 填写。两处同时提供时按字段合并，配置优先，显式空字符串清除对应字段。
- 在 `manifest.json` 旁放纯文本 `changelog.md` 后，打包工具会生成同名包旁说明，保留已有简介，并用 `sha256` 绑定包内容。与手写更新说明冲突时停止打包，包与自动说明的摘要不一致时拒绝签发。移除源码更新说明后重新打包会清除自动生成的更新说明。两个说明文件均须为不超过 16 KiB 的 UTF-8 普通文件。

### 首次签发第三方仓库

1. 在代码仓库和发布目录之外生成一把专用的 Ed25519 私钥。下例新建私有目录存放未加密的 PKCS#8 PEM。妥善保管并离线备份，续签时沿用原文件。
2. 选择稳定的 `--key-id`，用 1 到 32 个小写字母、数字、点、下划线或短横线，首字符为字母或数字。
3. 签发后复验目录。两条命令应输出相同的 `keyId` 和 `fingerprint`。使用 `--third-party` 检查时，`mode` 区分实际验过的官方或第三方签名。验签通过不能证明第三方已获官方审核。

```sh
export MANGA_SIGNING_KEY="$(mktemp -d "$HOME/manga-key.XXXXXXXX")/repo.pem"
(umask 077 && openssl genpkey -algorithm ED25519 -out "$MANGA_SIGNING_KEY")
dart run tool/manga_catalog.dart --third-party --key-id example-repo \
  --input "$WORK/config.json" --packages "$WORK/packages" \
  --output "$WORK/out" --signing-key "$MANGA_SIGNING_KEY" --first
dart run tool/content_signing.dart check-manga "$WORK/out/catalog.json" --third-party
```

- 工具对 `SXD1-mangaplugin\n` 前缀和原始 UTF-8 载荷字节签名。第三方目录信封在 `signed` 和 `signatures` 之外附带顶层 `signers` 数组，每项包含 `keyId` 和无填充 base64url 编码的 `publicKey`。首次检查必须用声明的公钥实际验过签名。
- 只发布 `$WORK/out` 的内容。先上传 `plugins/<sha256>.sxdmanga` 和生成的 `icons/<sha256>.png` 或 `icons/<sha256>.webp`，再发布 `catalog.json`。所有文件都要能通过公网 HTTPS 直连获取，不能依赖重定向、查询参数或登录凭据。
- 对外提供目录地址 `https://repo.example.com/catalog.json`。通过另一个用户已信任的渠道公布完整指纹。指纹取 32 字节原始公钥的 SHA-256，显示为 8 组大写十六进制，每组 8 位。不要把私钥或种子放进发布目录。

### 分享添加仓库链接

Android、iOS 和鸿蒙均可打开 `superxd-manga://add-repo?url=<HTTPS_CATALOG_URL>[&fingerprint=<64_HEX>]`。请把公网 HTTPS 目录地址作为单个查询参数编码。可选的 `fingerprint`（也可写作 `fp`）用 64 位十六进制表示 Ed25519 公钥的 SHA-256 指纹。链接最长 4096 个字符，不附加其他参数或片段。

```text
superxd-manga://add-repo?url=https%3A%2F%2Frepo.example.com%2Fcatalog.json
```

漫画入口开放、用户已同意应用协议且应用在前台时，打开链接可直接检查仓库。若已设漫画密码锁，须先解锁。检查会访问目录地址，取消添加不会保存仓库。即使链接里的指纹与签名公钥匹配，也请通过独立渠道核对指纹。

### 在应用内核对

1. 首次使用时，在「浏览 › 扩展」点「安装签名扩展」，或在「更多 › 扩展仓库」点「添加签名仓库」。粘贴目录地址和可选的预期指纹，点「检查仓库」。指纹忽略大小写、空白、冒号和短横线。格式错误或不匹配时无法继续。
2. 打开链接和手动检查共用确认窗口。核对签名类型、地址、名称、目录版本、扩展数量和完整指纹。第三方仓库点「信任并添加」，官方仓库点「同意并添加」。
3. 应用重新获取目录并验证签名，按地址在本机固定第三方的公钥和密钥 ID。此后刷新、读取缓存、安装或批准升级均只认已固定的密钥。安装与启用权限见[扩展图源](toolbox.md#扩展图源)。
4. 点仓库行可复制指纹、刷新或移除。换钥或更改密钥 ID 时，先通过可信渠道核对新指纹，再移除原仓库并重新添加。移除会清理目录缓存和公钥绑定，已安装的扩展可继续使用或手动卸载。备份恢复不会替用户授信。

### 续签、撤回与官方模式

- 递增目录版本，将 `--first` 换成 `--previous "$WORK/out/catalog.json"`，保留其他参数。第三方续签用当前私钥对应的公钥验证上一版。应用拒绝回退、同版本内容变更和有效期外的目录。
- 每个扩展只允许一个在架版本。续签时保留原包或提升语义版本，单改 `+build` 标签不算升级。撤回时在新配置里加 `"withdrawn":[{"id":"com.example.catalog","version":"1.0.0"}]`，目标须在上一份目录中。后续目录沿用撤回记录，包目录只需放本期所有在架包。
- 官方签发沿用原命令，省略 `--third-party` 和 `--key-id`，并将 `MANGA_SIGNING_KEY` 指向已有漫画签名授权的私钥。官方检查只接受客户端内置、获漫画签名授权的密钥及其登记的 ID。

```sh
dart run tool/manga_catalog.dart --input "$WORK/config.json" --packages "$WORK/packages" \
  --output "$WORK/out" --signing-key "$MANGA_SIGNING_KEY" --first
dart run tool/content_signing.dart check-manga "$WORK/out/catalog.json"
```
