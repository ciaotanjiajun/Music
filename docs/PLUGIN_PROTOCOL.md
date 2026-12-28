# 音乐 · JS 在线源插件协议 v1

主程序是本地播放器；在线音乐能力全部由可安装、可开关的 **JavaScript 插件** 提供。主程序内置 QuickJS（`quickjs_engine`）运行时，同一份 `.js` 脚本在 Windows / Android / Linux 三平台上直接运行，不依赖 exe、zip 或平台专属二进制。

## 1. 插件形态

- 单个 UTF-8 `.js` 文件即可分发（如 `netease.js`），类似 MusicFree / 落雪音乐插件。
- 文件头部用 JSDoc 注释声明元数据（宿主解析后生成 `manifest.json`）：

```js
/**
 * @id netease
 * @name 网易云音乐
 * @version 2026.12.18.11
 * @author ...
 * @description ...
 * @capabilities search,playlist,stream,lyric,podcast,auth
 * @updateUrl https://github.com/ciaotanjiajun/Music-Plugin-Netease/releases/latest/download/netease.js
 */
module.exports = {
  async dispatch(method, params) { /* 返回可 JSON 序列化的结果 */ }
};
```

- `@id` 只能用字母、数字、下划线、连字符；`@name` / `@version` 必填。
- 入口固定导出 `module.exports.dispatch(method, params)`，异步结果直接 return / await。
- 插件间互相隔离：每个已启用插件拥有独立 QuickJS 实例与 64 MB 内存上限。

## 2. 安装与数据布局（一个源一个文件夹，三平台同构）

```text
仓库源码：独立插件仓库（Music-Plugin-Netease）内 plugins/netease/plugin.js   每个在线源单独一个仓库（与主程序仓库分离）
<数据根>/plugins/<id>/plugin.js           由宿主自动写入
<数据根>/plugins/<id>/manifest.json       由脚本头部元数据生成
<数据根>/plugins/<id>/state.json          插件私有状态（登录态 / cookie 等）
<数据根>/logs/plugins.log                 插件日志
```

- 所有按源隔离的内容（脚本、清单、登录态）都在同一个 `<数据根>/plugins/<id>/` 文件夹里；两端目录结构一致。
- 旧布局的 `<数据根>/<id>/state.json` 会在扫描/安装时自动迁移进插件文件夹；卸载默认保留 `state.json`，勾选清理数据才连文件夹一起删。
- 安装入口：插件页右上角「+」→ 从文件导入（`.js`）或从地址导入（http/https），单文件脚本导入后仍会自动落到自己的 `plugins/<id>/` 文件夹。
- 禁用：写入 `plugin.<id>.enabled=false` 并停止运行时；重新启用立即启动。
- 卸载：删除插件目录内的脚本与清单；可选同时清理 `state.json` 会话数据。
- `@updateUrl`：宿主拉取该 URL 的脚本文本，比较 `@version` 后热替换，无需发版主程序。

## 3. 宿主 API（QuickJS 内可用）

```js
musicHost.platform       // 'windows' | 'android' | ...
musicHost.appVersion     // 主程序完整版本，如 '2026.12.18.5'
musicHost.state          // 启动时从 state.json 载入的对象
musicHost.saveState(obj) // 写回 state.json
musicHost.log(message)   // 写插件日志
await musicHost.request({ url, method, headers, body })
// 由 Dart 侧代发 HTTP，返回 { status, headers, body }
```

网络请求统一经宿主 `musicHost.request`，脚本本身不接触系统套接字，跨平台行为一致。

## 4. RPC 方法（网易云插件实现集合）

- 握手：`handshake` → `{ protocol: 1, plugin, version }`
- 账号：`auth.state` / `auth.account` / `auth.qr.create` / `auth.qr.poll` / `auth.login.cookie` / `auth.cookie.help` / `auth.cookie.export` / `auth.login.phone` / `auth.sms.send` / `auth.login.sms` / `auth.logout` / `user.detail` / `user.level` / `user.follows` / `user.followers` / `user.events` / `user.subscribedArtists` / `user.subscribedAlbums`
  - `auth.login.cookie`：入参 `{ cookie }`，值为完整 Cookie 字符串或单字段值。所有实现 `auth.cookie` 登录的插件都必须接受完整 Cookie 字符串，不得要求用户自行拆成单字段再提交。`auth.cookie.help` 的 `mode` 为 `single` 时表示单字段值即可登录，但也必须继续接受整串 Cookie；`mode` 为 `multi` 时表示必须包含 `fields` 指定字段的整串 Cookie，不得要求用户拆成单字段提交。错误提示缺少字段时，必须同时给出粘贴整串 Cookie 的指引。
  - `auth.cookie.help`：无入参，返回 `{ mode: "single" | "multi", fields: [...], summary, steps, placeholder }`。`mode` 为 `single` 表示单字段值即可登录，但也必须继续接受整串 Cookie；`mode` 为 `multi` 表示必须包含 `fields` 指定字段的整串 Cookie，不得要求用户自行拆成单字段提交；`fields` 为必须包含的字段名列表；`summary` 显示在 Cookie 页签顶部提示；`steps` 为获取方法，字符串或字符串数组均可；`placeholder` 为输入框占位文案。旧插件未实现或调用失败时，宿主回退为「请粘贴完整 Cookie，必须包含登录凭证字段」。
  - Cookie 获取说明中的浏览器开发者工具界面名称必须中英文同时标注，格式为「中文 / English」，不使用圆括号，至少覆盖：网络 / Network、文档 / Doc、标头 / Headers、请求标头 / Request Headers、应用 / Application、复制 / Copy。说明文案不得写死其它音源的字段名；各音源按自身登录凭据返回字段与步骤。
  - `auth.cookie.export`：无入参；已登录返回 `{ "cookie": "完整 Cookie 字符串" }`，未登录抛出可读错误「当前未登录，无法导出 Cookie」。宿主在登录成功后、启动恢复已有登录态以及打开账号页时按 `sourceId + accountId` 检查并自动调用保存到本地，已有有效 Cookie 不重复覆盖，缺失或账号变化才补保存；补保存失败记录脱敏日志并在账号页显示可读原因与重试入口。账号页提供脱敏展示、复制完整 Cookie 与清除入口；退出登录不清除已保存 Cookie。插件与宿主均禁止把完整 Cookie 写入日志或上传到任何远端，错误提示也不得回显完整 Cookie。
  - `auth.qr.create`：入参可省略，也可传可选 `{ "channel": "<id>" }`；不传 `channel` 时宿主按原调用方式调用，由插件选择默认通道。旧插件无需识别 `channel` 参数，仍可只返回 `{ "key": "...", "url": "..." }`。新插件可在原有 `key`、`url` 之外返回可选字段：`hint` 为展示给用户的扫码提示，例如「请使用微信扫码登录」；`channel` 为当前通道 id；`channels` 为通道列表，元素为 `{ "id": "...", "label": "..." }`，例如 `[{"id":"wechat","label":"微信扫码"},{"id":"qq","label":"QQ 扫码"}]`。宿主优先显示插件返回的 `hint`，没有 `hint` 时回退为「请使用<插件显示名> App 扫码登录」；`channels` 多于一项时在二维码上方显示扫码方式切换控件并使用插件返回的 `label`，切换通道或刷新二维码时按当前通道重新调用 `auth.qr.create` 并传入 `channel`，同时清空旧二维码与旧轮询状态；`channels` 为空或只有一项时不显示切换控件。旧插件只返回 `key`、`url` 时界面与行为保持不变，宿主不得写死任何音源 id 或提示文案。
  - Cookie 输入框必须支持粘贴整串 Cookie，不限制分号、等号和多行粘贴；宿主只清理首尾空白，不拆字段、不截断内部内容。登录页顶部摘要与输入框占位文案以插件 `auth.cookie.help` 返回为准，不写死任何音源字段。
  - 关注 / 粉丝 / 动态：`user.follows`、`user.followers`、`user.events` 入参均为 `{uid, limit, offset}`。`user.follows` / `user.followers` 返回用户数组，元素字段与 `SourceUserInfo` 一致，至少包含 `uid`、`nickname`、`avatarUrl`、`signature`、`follows`、`followers`；`user.events` 返回动态数组，元素字段与 `SourceEvent` 一致：`id`、`type`、`text`、`timeMs`、`imageUrls`，图片 URL 必须真实可访问，空图片返回空数组。
  - 插件必须在 `@capabilities` 精确声明 `user.follows` / `user.followers` / `user.events`；宿主只在声明对应能力时显示账号页统计入口并传入 `expectedCount`。未声明时按未支持处理并显示明确提示，不得用占位 0 或空数组伪装成功；接口返回空数组但账号资料计数大于 0 时按拉取失败提示并可重试。
- 曲目：`search.tracks` / `search.artists` / `search.users` / `track.detail` / `stream.resolve` / `lyric.get` / `mv.detail`
  - Track 可携带 `mvId`（0 表示无 MV）；`mv.detail` 入参 `{id}`，返回 `{id,name,artistName,artistId,coverUrl,durationMs,playCount,publishTime,url,urls,headers}`，其中 `url` 为可直接播放的 mp4 直链。
  - `mv.detail` 的 `headers`（可选，`{ "<name>": "<value>" }`）：拉取视频流需要附带的 HTTP 请求头，如 B 站 CDN 需要的 `Referer`（视频页地址）与 `User-Agent`。宿主打开 MV 时原样带给视频请求：Android 由原生全屏播放器（MediaPlayer）携带，桌面端由宿主本机回环转发代理补上后再交给系统播放器；没有特殊要求时可省略或返回 `{}`。
  - `lyric.get` 入参 `{id, withRomaji}`，返回 `{lrc, translated, romaji, yrc, ytlrc, yromalrc, message}`。`lrc` / `translated` / `romaji` 与旧版一致：行级原文（`[mm:ss.xx]`）、行级译文、行级罗马音，`withRomaji` 仅控制 `romaji`（传 `false` 时为空串，用于避开罗马音较慢的首包）。`yrc` / `ytlrc` / `yromalrc` 为逐字歌词（网易云 YRC）原文、逐字译文、逐字罗马音，直接透传在线源字符串：在线源没有逐字歌词（或没有对应译文 / 罗马音）时明确返回空字符串 `''`，宿主据此回退按行时长线性进度。`yrc` 每行格式为 `[行开始毫秒,行时长毫秒](字开始毫秒,字时长毫秒,0)字…`，字时间戳为绝对毫秒（与行开始同一基准，最后一个字的结束时间等于行开始+行时长），可直接用于卡拉OK按字/词高亮；词曲编等署名信息行的行时长与字时长为 0 且不逐字切分。`ytlrc` / `yromalrc` 为与 `yrc` 歌词行时间对齐的行级文本（`[mm:ss.xxx]`），不随 `withRomaji` 变化。`message`（可选）是歌词为空时给用户看的可读原因，例如「字幕需要登录后查看」「该视频没有字幕」；`lrc` 为空时宿主在播放页歌词区显示该 `message`（缺省时回退通用空态文案），有歌词时忽略。
  - 宿主歌词加载：`lyric.get` 为空时宿主优先显示插件返回的 `message`，空才回退通用文案；仅全屏歌词页的空态与失败态提供「重试歌词」按钮并复用当前歌曲的歌词加载流程，重试期间禁用按钮避免重复请求；主播放页不显示重试按钮。
  - 插件 `@capabilities` 需包含 `mv`。
- 歌单：`playlist.user` / `playlist.get` / `playlist.hot` / `playlist.tracks` / `playlist.create` / `playlist.subscribe` / `playlist.update` / `playlist.delete` / `playlist.reorder` / `playlist.likedIds` / `recommend.playlists`
  - 歌单 DTO 在旧字段 `{id, name, coverUrl, trackCount, creatorName, subscribed}` 基础上增加可选 `kind`：`liked`（平台「我喜欢的」）/ `created`（用户自建）/ `collected`（收藏或订阅的他人歌单）/ `systemDefault`（平台系统默认歌单，如酷狗「默认收藏」）/ `other`。新插件在 `playlist.user` 与 `playlist.get` 返回的歌单对象中必须填写准确 `kind`，宿主不再按歌单名或 `subscribed` 猜测归属；`subscribed` 仍保留用于兼容旧宿主。
  - `playlist.sections`：新插件在 `@capabilities` 同时声明 `playlist.sections` 后启用显式分区，再用 `playlist.liked` / `playlist.created` / `playlist.collected` 分别声明「我喜欢的 / 创建的歌单 / 收藏的歌单」，用 `user.subscribedArtists` / `user.subscribedAlbums` 声明「收藏的歌手/专辑」。宿主只按声明的分区生成页签；显式声明后没有任何分区时，账号歌单页不展示，避免进入后全部页签报错。`kind=systemDefault` 归入「创建的歌单」只读展示（可管理曲目但不显示重命名/删除/取消收藏），不得混入「收藏的歌单」。未声明 `playlist.sections` 的旧插件继续走四页签兼容逻辑。
  - `playlist.readOnly`：插件在 `@capabilities` 同时声明 `playlist` 与 `playlist.readOnly` 时，宿主按只读音源处理：隐藏新建、编辑、删除、收藏歌单、添加移除歌曲、排序等写入入口，保留歌单浏览、歌单详情和歌曲播放，并在歌单页显示「当前音源仅支持浏览歌单」。默认同时隐藏喜欢入口；如果插件实现 `like.set`，应额外声明可选能力 `like`，即可与 `playlist.readOnly` 同时声明，宿主会保留红心与喜欢按钮但继续隐藏歌单写入口。未声明 `playlist.readOnly` 的旧插件以及 QQ 音乐等可写插件保持原有写入入口，不受影响。
  - `like`：可选能力，声明后表示插件实现 `like.set`，宿主统一按「支持账号且声明 `like`」允许喜欢歌曲；未声明 `like` 的旧插件继续沿用「支持账号且歌单可写」的原有判断。`like` 可与 `playlist.readOnly` 同时声明，只影响喜欢能力，不放宽歌单新建、编辑、删除、收藏、增删歌曲和排序权限。
- 推荐：`recommend.daily` / `recommend.fm` / `fm.trash` / `charts.list`。
  - `recommend.daily`：只有 `@capabilities` 声明 `recommend.daily` 时宿主才请求并显示每日推荐卡；未声明时不请求、不渲染卡片、不显示每日推荐错误。
  - `recommend.fm`：声明 `fm` 时宿主显示「私人FM」快捷入口；声明 `fm.public` 时显示「FM推荐」快捷入口；两者都未声明时不显示对应入口，也不占位。不伪造该能力的源不要声明 `fm` 或 `fm.public`。
  - `recommend.public`：声明后，即使插件同时带 `auth` 能力，宿主也允许未登录直接加载 `recommend.daily`（如哔哩哔哩公开首页推荐）；未声明时带 `auth` 的源默认在登录后才加载每日推荐。
- 账号能力细项：`auth` 表示账号入口与账号体系；可选再声明 `auth.qr` / `auth.sms` / `auth.password` / `auth.cookie` 精确控制登录页展示的登录方式（例如哔哩哔哩只声明 `auth.qr,auth.cookie`，登录页只显示「扫码 / Cookie」）。只声明 `auth` 的旧插件仍按「扫码 / 验证码 / Cookie」三页签展示；`auth.password` 对应账号密码表单并调用 `auth.login.phone`。
- 多插件账号隔离：每个就绪插件各自持有一个独立 `AuthController`，顶部账号头像、侧栏账号卡、登录页、账号页与发现页都绑定当前插件的控制器；不得把全局第一个就绪插件（通常网易云）的登录态套用到其它插件页面。
- 艺人 / 专辑 / 评论：`artist.detail` / `artist.songs` / `album.detail` / `comments.get` / `comments.add`
- 播客：`podcast.recommend` / `podcast.episodes` / `search.podcastShows` / `podcast.detail`

请求参数与返回值遵循 `PluginMusicSource` 的 DTO；`search.tracks` 返回 `{ items, total, limit, offset }`，`stream.resolve` 返回 `{ "<id>": { url, headers } }`，`comments.add` 接收 `{ id, content }`（需已登录，失败时抛出带可读文案的错误）。

宿主对播放地址做探测时使用歌曲流返回的完整 `headers`，包含 `Referer`、`User-Agent`、`Cookie` 等；只有没有任何请求头时才使用默认 UA，探测保留 1500ms 超时并区分 HTTP 状态码、超时与网络错误。

### 4.1 歌曲来源标识与通用路由

- 所有返回歌曲的插件接口都由宿主统一写入 `sourceId`，值为所属插件的 manifest `@id`：`search.tracks`、`track.detail`、`recommend.daily`、`recommend.fm`、`playlist.tracks`、`album.detail`、`artist.detail` 的 `hotSongs`、`user.detail` 的 `recentSongs`、`artist.songs`、`chart` 等全部经过同一首歌映射 helper，不走任何绕过路径。插件脚本无需自行填写 `sourceId`；若脚本返回了同名值也会被宿主按当前插件 `@id` 覆盖，避免串源。
- `Song` 序列化保留来源：`Song.toSourceJson` 在 `sourceId` 非空时写出该字段，`Song.fromJson` 读取它；队列、歌单、最近播放、下载元数据与缓存恢复后仍能按原来源路由。本地曲目与下载后的 `.music.json` 同样保留 `sourceId`。
- 歌曲级操作统一按 `Song.sourceId` 路由到对应插件：取流与播放、歌词主请求与罗马音补拉、评论读写、MV 详情、喜欢与取消喜欢、歌单添加 / 移除、歌曲详情与百科、封面解析、下载取流与封面等。宿主禁止把具体歌曲请求直接发给当前 `active` 或固定的首个就绪插件。
- 找不到 `sourceId` 对应插件或旧数据 `sourceId` 为空时，回退当前 `active` 插件并记录日志，日志包含动作、`songId`、`sourceId` 与路由结果，不记录 Cookie 等敏感信息；不得静默发给不相关插件。
- `host.active` 只用于账号、登录态、默认首页和搜索等没有歌曲上下文的场景，不用于任何具体歌曲请求。
- 新增插件无需修改主程序：只要按协议返回歌曲 DTO，宿主统一补写 `sourceId` 并按该值完成所有歌曲级路由。

## 5. 运行与验证

- 正式测试：`src/test/js_plugin_runtime_test.dart` 的内联夹具测试 QuickJS 协议装载（需设置 `LIBQUICKJSC_TEST_PATH` 指向 `quickjs_c_bridge_plugin.dll`，未设置时跳过）；真实网易云脚本的联网集成测试在检出独立插件仓库后运行（可用 `MUSIC_NETEASE_PLUGIN_PATH` 指定脚本）。
- 官方插件目录：主仓库根目录 [`official_plugins.json`](../official_plugins.json)（`schema: 1` + `plugins` 数组，每项 `id / name / repo / asset`）；主程序启动后台刷新、插件页打开 / 刷新时强制拉取并缓存，内置五个官方插件目录仅在离线冷启动兜底。新增官方源只需在 JSON 增加一项并在独立仓库发布 `<id>.js` 资产，无需更新主程序版本。
- 官方插件仓库：[`ciaotanjiajun/Music-Plugin-Netease`](https://github.com/ciaotanjiajun/Music-Plugin-Netease)、[`ciaotanjiajun/Music-Plugin-Bilibili`](https://github.com/ciaotanjiajun/Music-Plugin-Bilibili)、[`ciaotanjiajun/Music-Plugin-QQMusic`](https://github.com/ciaotanjiajun/Music-Plugin-QQMusic)、[`ciaotanjiajun/Music-Plugin-Kugou`](https://github.com/ciaotanjiajun/Music-Plugin-Kugou)、[`ciaotanjiajun/Music-Plugin-YouTubeMusic`](https://github.com/ciaotanjiajun/Music-Plugin-YouTubeMusic)；推送 `main` 后自动发布对应 Release 资产 `<id>.js`，主程序宿主按目录中的仓库与资产名安装 / 更新。
- Android 播放地址优先使用 HTTPS（网易云 CDN 支持），并保留 `android:usesCleartextTraffic="true"` 兼容其它源的 HTTP 流。