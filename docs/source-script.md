# JavaScript 数据源脚本格式与站点分析

应用不再内置任何歌曲、封面、歌词下载地址，也不再用 JSON 规则描述站点。所有在线能力都由用户在「我的 → 数据源配置」中提供的 **JavaScript 脚本**实现，脚本在应用内置的 Web JS 引擎中执行；网络请求通过桥接回调原生 HTTP 完成（自动处理 Cookie 与 403 重试）。

未配置数据源时首页、搜索、下载显示“未配置”，只有本地音乐功能可用。

应用不再内置数据源脚本。配置示例已移动到项目同级目录 `../jingweiMusicConfigs/`（文件扩展名为 `.js`），请在「我的 → 数据源配置」中通过“导入文件”选择配置或直接粘贴脚本内容后点击“应用配置”。

## 脚本格式

每个脚本必须调用一次全局 `defineSource({...})`，声明元信息与站点能力函数：

```js
defineSource({
  id: 'source-id',
  name: '站点名称',

  // 可选：返回首页 HTML 字符串；没有实现 home 时应用不显示首页 Tab
  async home(ctx) {
    return '<div class="card">...</div>'; // 可用 ctx.util.htmlPage(title, body) 包装
  },

  // 可选：搜索，返回 [{ id, title, singer, playUrl, coverUrl }]
  async search(ctx, { keyword, page }) {
    const resp = await ctx.http({ url: '...', method: 'GET', headers: {} });
    return [];
  },

  // 可选：封面 URL 字符串
  async cover(ctx, { song }) { return ''; },

  // 可选：LRC 歌词字符串
  async lyric(ctx, { song }) { return ''; },

  // 可选：歌曲详情/试听，返回 { id,title,singer,playUrl,coverUrl,previewUrl,lrc,previewHeaders }
  async detail(ctx, { song, quarkCookie, fileType }) {
    return { id: song.id, title: song.title, singer: song.singer, playUrl: song.playUrl,
      coverUrl: '', previewUrl: '', lrc: '', previewHeaders: {} };
  },

  // 可选：下载解析，返回 { url }（直链）或 { shareUrl }（夸克分享链接，由应用继续解析）
  async download(ctx, { song, quarkCookie, fileType }) {
    return { url: '' };
  }
});
```

### `ctx` 能力

- `ctx.http({ url, method, headers, body })`：执行 HTTP 请求，返回 `Promise<{ status, text }>`；同域名 Cookie 与 403 重试由原生桥自动处理
- `ctx.log(...args)`：打印日志到「我的 → 数据源配置 → 数据源执行日志」（跨 `await` 也能准确归属到当前调用）
- `ctx.sleep(ms)`：延时
- `ctx.util.decodeHtml(text)` / `ctx.util.stripTags(text)` / `ctx.util.jsonUnescape(text)`
- `ctx.util.base64(text)`：Base64 解码（同时按歌曲海页面规则把 `#`→`H`、`%`→`S`）
- `ctx.util.abs(base, url)`：补全相对地址
- `ctx.util.first(text, regex, group)` / `ctx.util.all(text, regex, group)`：正则取单个/全部捕获
- `ctx.util.esc(text)` / `ctx.util.htmlPage(title, body)`：生成安全的首页 HTML
- `ctx.util.md5(text)`：MD5（用于需要签名的接口）

### 能力与界面

- 只有脚本实现了 `home(ctx)` 时才显示“首页”Tab，并渲染脚本返回的 HTML 页面；没有首页能力的脚本不显示首页 Tab
- 搜索流程由 JS 引擎执行 `search` 并返回结构化歌曲列表
- 试听/详情/封面/歌词/下载分别按脚本是否存在对应函数调用；缺少某能力时界面给出明确提示
- 脚本校验失败会直接提示错误，不保存配置

## 数据源执行日志

在「我的 → 数据源配置 → 数据源执行日志」点击即可打开脚本执行日志页面（独立页面，支持系统返回手势）。

记录内容包括：

- **脚本加载记录**：应用配置/启动加载脚本的时间、返回时间与加载结果（`meta` 或报错原因），以及加载阶段打印的日志
- **每次能力调用**：`home` / `search` / `detail` / `cover` / `lyric` / `download` 的调用时间、入参 JSON、返回时间、返回数据（字符串直接显示原文，对象美化 JSON；异常时显示错误信息）与耗时
- **脚本内打印日志**：脚本中的 `console.log` / `info` / `warn` / `error` / `debug` 会自动捕获并显示在对应调用记录下（脚本顶层打印归属到加载记录）。`await` 之后的异步 `console.log` 在同时只有一次调用执行时自动归属；并发场景如需精确归属，请使用 `ctx.log(...)`
- **HTTP 请求摘要**：脚本调用 `ctx.http` 时的请求方法/URL/请求体摘要与返回状态码、耗时、长度和内容预览，按发生顺序与脚本日志排在同一时间线

其它说明：

- 入参/返回中的 `quarkCookie`、`cookie` 字段会自动脱敏（仅显示是否已提供及长度）
- 日志页面支持按操作类型/失败筛选、展开/收起、一键复制、导出 `.log` 文本文件与清空
- 页面打开期间有新日志会自动实时刷新；日志保留最近 200 次调用并持久化到沙箱文件 `filesDir/source_script_logs.json`，重启应用后仍可查看
- 并发执行时未绑定 `callId` 的 `console.log` 若无法唯一归属，会显示在日志页顶部「脚本全局输出」中，不会丢失

## 配置示例文件（`../jingweiMusicConfigs/`）

| 文件 | 站点 | 首页 | 实测状态 |
| --- | --- | --- | --- |
| `gequhai.js` | 歌曲海 | 有 | 完整实现搜索/详情/封面/歌词/下载/首页 |
| `tonzhon.js` | 铜钟音乐 | 无 | 已实测：`api.php` POST 搜索、封面、夸克分享 |
| `myfreemp3.js` | MyFreeMP3 | 有 | 已实测：`action=songs` 搜索/推荐、`action=share` 夸克分享 |
| `uzz.js` | UZZ 音乐 | 无 | 已实测：`api.php` 搜索/播放/封面/歌词接口 |
| `gequbao.js` | 歌曲宝 | 有 | 已实测：`/s/{keyword}` 搜索、详情页 appData、`/member/common-play-url`（可能受验证码/配额限制） |
| `qqmp3.js` | QQMP3 | 有 | 已解析前端接口：`/api/songs.php` 搜索/下载、`/api/kw.php` 播放与歌词 |
| `myringtone.js` | MyRingtone | 无 | 已实测：搜索接口 MD5 签名 + 直接音频 URL |
| `5song.js` | 5Song | 有 | 已实测：`/search.html?keyword=` 搜索、详情页播放/歌词接口 |
| `liumingye.js` | 刘明野工具箱音乐分类 | 有 | 导航页，仅解析分类页工具名称，不支持搜索/下载 |
| `33ve.js` | 33ve | 无 | 站点当前人机验证限流，仅保留错误提示占位 |
| `qeecc.js` | 无忧音乐网 | 无 | 原域名跳转 `ttpan.cc` 并出现人机验证，仅保留占位 |
| `fangpi.js` | 放屁网 | 无 | 当前域名连接超时，仅保留占位 |
| `flmp3.js` | FLMP3 | 无 | 当前域名读取超时，仅保留占位 |
| `coco.js` | CocoDownloader | 无 | 线上演示已关闭，仅保留记录与开源项目说明 |

## 知乎文章 14 个站点分析摘要

原文：<https://zhuanlan.zhihu.com/p/2047725493483581914>（14 个在线音乐播放/下载网站盘点）。

- 铜钟音乐 / MyFreeMP3：均使用夸克曲库搜索接口，下载为夸克分享链接，需要应用端继续解析网盘直链
- UZZ 音乐 / 铜钟音乐旧版：MKOnlinePlayer 风格 `api.php`，GET/POST 分别提供搜索、播放地址、封面、歌词
- 歌曲宝 / 歌曲海 / 5Song / QQMP3：服务端 HTML 搜索列表 + 详情页提取播放/歌词，播放/下载通过表单接口获取直链或网盘链接
- MyRingtone：`/api/searchOnline` 需要对参数按名排序后拼接 `Simple_Key_2024` 做 MD5 签名，搜索结果直接含音频 URL
- 33ve / 无忧音乐网 / 放屁网 / FLMP3：探测时受站点人机验证、域名变更或网络超时影响，脚本暂以占位/提示为主
- CocoDownloader：线上演示关闭
- 刘明野工具箱音乐分类：工具导航页而非歌曲源
