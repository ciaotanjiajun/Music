# 音乐 | Music

**跨平台音乐播放器「Music」**：支持插件扩展 | 仅支持 **Windows、Android 与 Linux 三端**，不提供其他平台版本 | 内置本地曲库、歌单与完整播放能力。

基于 **Flutter**「Dart 负责界面与系统桥接」与 **Rust**「跨平台核心：业务状态、播放状态机、网络与存储效果、歌词解析与睡眠定时唯一事实源、Windows 原生系统集成」构建，两者以 C ABI + UTF-8 JSON FFI 直连；桌面音频播放经 `just_audio_media_kit` 落到 **media_kit | libmpv**，Android 使用 `just_audio` 原生后端；插件运行在 **QuickJS** 上；界面采用 **Material 3 Expressive** 设计语言与**莫奈取色**「按封面生成主题色」。宿主本身零内置在线接口，通过可安装的 JavaScript 插件扩展在线音乐服务，支持搜索、推荐、歌单、登录、评论、歌词、下载与播放；同时内置本地扫描、标签、封面、均衡器、托盘常驻、系统媒体卡与悬浮歌词。支持 **Windows、Android「arm64」与 Linux「amd64」**，手机与桌面共用同一套业务与插件生态。

> [!IMPORTANT]
> ### 免责与分发来源声明
>
> 1. **零中转服务器**：本应用是**纯客户端工具**，本项目**不设立、不运营、不持有任何用于存储、托管或分发音乐内容、歌词、封面或播放流的服务器**。
> 2. **在线能力与数据来源分离**：宿主本身**不含任何在线源、不内置任何在线接口**。所有在线能力均由用户自行安装的第三方 JavaScript 插件提供；在线内容与数据由对应插件在运行时直接向各在线源请求，**数据来源、账号授权与合规声明由各插件自行负责并向用户说明**。
> 3. **原包与安全**：仓库**不含、也不分发**任何官方私有组件或音乐内容；宿主不对插件返回的内容做二次打包、注入或篡改。
> 4. **版权与合规**：所有音乐、封面、歌词、商标的版权均归各自权利人所有。用户需自行判断使用场景的合法性，并遵守所使用在线源的服务条款与版权规范。

## 目录

- [音乐 | Music](#音乐--music)
  - [目录](#目录)
  - [特性概览](#特性概览)
  - [插件系统](#插件系统)
    - [插件协议](#插件协议)
    - [官方插件](#官方插件)
    - [登录与 Cookie](#登录与-cookie)
    - [安装与管理插件](#安装与管理插件)
    - [数据目录](#数据目录)
  - [下载与安装](#下载与安装)
    - [关于发布者与代码签名](#关于发布者与代码签名)
  - [更新](#更新)
  - [编译与开发](#编译与开发)
    - [环境要求](#环境要求)
    - [常用命令](#常用命令)
    - [源码结构](#源码结构)
    - [发版前 README 检查](#发版前-readme-检查)
  - [运行要求](#运行要求)
  - [开源引用](#开源引用)
  - [免责声明](#免责声明)
  - [开源许可](#开源许可)

## 特性概览

- **插件扩展**：内置 QuickJS 运行时，单文件 JavaScript 脚本即插件，Windows、Android 与 Linux 共用同一份脚本；插件页支持从 `.js` 文件或网址安装、禁用 | 启用、卸载「可选清理数据」、热更新与检查更新；每个就绪插件在主导航中独占一个入口。官方插件目录集中维护在根目录 [`official_plugins.json`](official_plugins.json)，当前包含网易云音乐、哔哩哔哩、QQ音乐、酷狗音乐与 YouTube Music 五个官方插件；列表统一按显示名称首字母排序为哔哩哔哩、酷狗音乐、QQ音乐、网易云音乐、YouTube Music；每个官方插件独立仓库维护，详情见[官方插件](#官方插件)。
- **登录与账号**：登录页尊重顶部安全区与底部手势区，Android 15 edge-to-edge 下品牌标识与表单不进入状态栏或挖孔区域，扫码、短信、密码与 Cookie 四种登录方式统一生效；按插件能力提供扫码、短信、密码与 Cookie 登录；扫码登录的提示与通道完全由插件 `auth.qr.create` 返回：优先显示 `hint`，未返回时回退通用文案，返回多项 `channels` 时在二维码上方显示插件提供 `label` 的切换控件，切换后按新 `channel` 重新创建二维码并丢弃旧轮询结果，刷新沿用当前通道，只返回 `key`、`url` 的旧插件保持原界面与行为，宿主不写死任何音源；扫码失败时显示服务端返回的具体原因并停止轮询，提供刷新二维码入口，版本限制或风控提示不会误报为网络异常；宿主通过 `auth.cookie.help` 动态渲染每个音源的 Cookie 字段、说明与获取步骤，登录框支持粘贴整串 Cookie 与多行粘贴且只清理首尾空白；登录成功后经 `auth.cookie.export` 按音源保存 Cookie；已有登录态启动或打开账号页时检测到当前账号缺少有效已保存 Cookie 会自动补保存且不重复覆盖，失败原因与重试入口在账号页可见；账号页可脱敏查看、复制完整 Cookie 与清除，Cookie 登录页可直接使用已保存 Cookie 登录；账号态由插件持久化保存。
- **歌单与收藏**：在线歌单查看 | 订阅 | 新建 | 编辑 | 排序 | 增删曲目，喜欢歌曲、收藏歌单与每日推荐；插件显式声明 `playlist.readOnly` 时按只读音源处理，隐藏新建、编辑、删除、收藏歌单、增删歌曲、排序等歌单写入口，保留歌单浏览、歌单详情和歌曲播放，并在歌单页提示「当前音源仅支持浏览歌单」；喜欢能力独立由可选 `like` 能力判断：声明 `like` 的只读插件仍显示红心并可调用 `like.set`，未声明 `like` 的旧只读插件保持原有隐藏逻辑；未声明 `playlist.readOnly` 的旧插件与 QQ 音乐等可写插件保持原有入口；跨音源换源在在线歌曲取流失败提示附近与歌曲更多菜单提供「在其他音源查找」，并行查询其他已启用且运行正常的音源，用户确认候选后按候选来源播放并可返回原歌曲，不修改当前 active 音源、歌单、喜欢与下载记录；本地歌单同样支持新建 | 重命名 | 删除 | 排序 | 加入其他歌单 | 移除 | 自定义封面，并支持撤销；「添加到歌单」为单页入口，可直接选已有歌单或右上角新建。
- **下拉刷新**：歌单、发现、榜单、账号、搜索、专辑、歌手、歌单详情、插件、插件子页与本地曲库等数据页统一支持下拉刷新；短内容、空态与错误态同样可下拉，连续下拉不会重复发请求，刷新失败保留旧数据并提示错误；设置页、登录页、播放器页与评论弹层不参与下拉刷新。
- **播放体验**：播放队列、随机 | 单曲循环 | 列表循环、倍速、A-B 复读、均衡器、音量记忆、智能过渡「预加载下一首无缝切歌」与淡入淡出「两者互斥」、定时关闭「预设 | 自定义分钟 | 播完整首歌再停止播放 | 智能关闭：Android 按睡眠声音动态调整定时，桌面按无操作时长判定；完整状态机与淡出曲线由 Rust `music_core` 睡眠定时模块唯一驱动」、听歌打卡、下载管理与下载任务「`.part` 原子落盘」。
- **三端支持**：Windows、Android 与 Linux 三端支持同一套 Material 3 Expressive 界面与响应式布局；手机竖屏、桌面宽屏与 Linux 桌面版均有自适应的播放页、播放队列、评论面板、发现页歌单网格与底部导航「桌面为侧栏 | 导航 rail」；紧凑布局仅在插件音源页顶部显示音源切换胶囊，本地页与设置页不显示也不占位。
- **桌面右键菜单与性能**：Windows、Linux 桌面端本地曲库、本地专辑 | 歌手 | 歌单、在线专辑 | 歌手 | 歌单 | 发现 | 排行榜 | 搜索 | 播客、卡片与播放队列统一接入 Material 3 紧凑右键菜单，在鼠标位置弹出并自动贴合窗口边缘，文本输入框保留系统原生剪切 | 复制 | 粘贴 | 全选；Rust 网络请求不再占用业务核心锁，平台事实、主题字体与配置读取均进程内缓存，界面 isolate 不再做高频同步 FFI 轮询。
- **本地曲库**：递归扫描音乐目录，读取 ID3 | FLAC | Vorbis 标签，提取内嵌封面，读取同目录 `.lrc`；支持从在线音源按标题与歌手匹配候选，确认后把歌词保存到应用数据并建立持久绑定、把封面写入宿主封面缓存并建立本地绑定，默认不改原音频文件且已有手动绑定覆盖前会确认；支持编辑标题、歌手、专辑、专辑艺人、年份与曲目号，写入前展示原值与新值，采用临时文件原子替换并保留可恢复备份，失败不损坏原文件；按歌曲 | 专辑 | 艺人聚合浏览，支持缺失曲目检测与重新定位；高级搜索语法「字段限定」与搜索历史，曲库批量多选，可「加入队列」「下一首播放」「加入歌单…」。
- **曲目标签**：以小圆角 badge 展示 `原曲`、`VIP`、`SQ`、`Hi-Res`、`独家`、`付费`、`翻唱`「由插件在曲目元数据中输出」，每行最多 3 个；接入播放页「手机 | PC 标题」、播放队列与歌单详情列表；标签文字在 16dp 高的官方 `Chip` / `ActionChip` 胶囊内垂直居中并与歌名中线对齐。
- **发现页与能力门控**：发现页按插件声明的 `capabilities` 显示每日推荐、私人 FM、FM 推荐与推荐歌单，未声明的入口不渲染也不发无效请求；评论、MV、歌词等歌曲级入口同样遵循插件能力与歌曲来源；喜欢入口统一按 `auth` 与可选 `like` 能力判断，兼容未声明 `like` 的旧插件。
- **歌词与 MV**：主歌词、译文、读音行均按歌曲来源请求，不跨音源；歌词加载与过期响应统一按 `(sourceId, song.id)` 身份隔离，切换音源时清空旧歌词、旧读音探测状态与重试状态，跨音源相同数字 ID 不会复用上一首歌词，日志同时带 `sourceId` 与 `songId`；读音能力不限定语种，只要插件在 `lyric.get withRomaji:true` 返回并解析出非空 `romaji` 或 `yromalrc` 读音行，就显示「音」入口；设置关闭读音时进入全屏歌词页自动探测一次，返回为空则标记当前歌曲已探测。歌词空态显示插件给出的具体原因，仅全屏歌词页保留「重试歌词」。歌曲可携带 MV 标识，插件经 `mv.detail` 提供视频地址与可选 `headers`，Android 使用原生全屏播放，Windows | Linux 桌面交给系统播放器。
- **统一排序**：设置插件列表、顶部音源胶囊菜单、底部音源列表与侧栏导航共用同一比较器；先按运行状态分组「运行中且启用优先」，组内按显示名称首字母升序，中文按拼音首字母、英文 A-Z 忽略大小写，首字母相同按名称长度、名称字典序与插件 id 兜底；插件启动、停止、安装、卸载与更新后实时重排，不改变当前音源与播放。
- **Material 3 Expressive 与莫奈取色**：按封面生成 Material 3 主题色，亮 | 暗双主题；交互控件坚持「官方库优先」：页面级页签与页面内固定二级切换均使用官方 `TabBar` + `TabController`，其中二级页签固定单行等宽铺满、不横向滚动，通过圆角 14 的胶囊 `BoxDecoration` 与 `FittedBox` 适配窄屏，登录方式、评论模式与扫码通道复用固定单行等宽的 `PageSubTabs` 官方 `TabBar` 胶囊；页签使用自定义胶囊指示器时显式 `indicatorWeight: 0`，避免默认 2dp 下划线留白把文字整体上移 1dp；`PageTabs` 与 `PageSubTabs` 的 `TabBarThemeData` 与 `TabBar` 统一设 `overlayColor: const WidgetStatePropertyAll(Colors.transparent)` 与 `splashFactory: NoSplash.splashFactory`，关闭 InkWell 按压高亮、悬停覆盖、聚焦亮块与水波纹，只保留指示块线性滑动与选中态文字颜色字重变化；音源下拉菜单使用 `MenuAnchor` + `MenuItemButton` 并设 `animated: false` 直接弹开，其余 `PopupMenuButton` 统一设 `popUpAnimationStyle: AnimationStyle.noAnimation`，桌面侧栏与导航 rail 使用 `NavigationRail`，设置行 | 卡片 | 图标使用 `ListTile`、`SwitchListTile`、`Card`、`CircleAvatar`，睡眠定时分钟与搜索历史使用 `ChoiceChip` 与 `ActionChip`，曲目标签使用薄 `Chip` / `ActionChip`，本地多选操作条使用 `BottomAppBar`；外观经 `TabBarTheme`、`NavigationRailTheme`、`ListTileTheme`、`CardTheme`、`SwitchTheme` 与 `ChipTheme` 统一定制，不引入第三方 UI 库；仅 BrandMark、播放页封面光晕与睡眠引导插画等无官方等价组件的装饰画布保留 `CustomPainter` 并在代码注释说明原因；统一的黑胶品牌标识「应用内 BrandMark、应用图标、Android 通知栏小图标三处同构」，其中应用内左上角不摆放应用图标或品牌图形，紧凑布局各页顶栏统一固定 36dp、本地页与设置页顶栏不显示文字标题，音源页音源胶囊位于顶栏右侧、账号入口左侧，按屏宽限宽并在长音源名时省略截断，本地页、设置页与音源页左侧均留空，桌面 rail 不设品牌 leading、sidebar 头部只保留「音乐」文字；登录页居中 BrandMark、设置「关于与更新」38dp 圆形 BrandMark、空封面占位 BrandMark、系统应用图标与通知图标继续保留；音乐榜、歌单详情等空封面回退直接渲染动态 BrandMark 并跟随 `primaryContainer` / `onPrimaryContainer`，静态 `assets/app_icon.png` 只保留给启动器与系统图标；Windows ico、Linux 托盘 | 窗口 | deb 图标与 Android 8–11 静态日间图标统一使用浅紫底 `#EADDFF` 与深藕荷音符 `#625B71`，Android 12+ 保留系统动态日间与夜间取色。
- **Windows 系统集成**：系统媒体卡「SMTC」、全局媒体键、托盘常驻与关闭到托盘、单实例「第二次启动唤起窗口并转交音频文件」、桌面悬浮歌词「置顶、可拖动、悬停显示设置」、音频文件关联与默认播放器「`.mp3 .flac .wav .m4a .aac .ogg .opus .wma`」、键盘快捷键、媒体会话诊断页。
- **Android 系统集成**：媒体会话 | 通知 | 前台服务、SAF 目录授权「`.js` 文件与音乐目录」、系统悬浮歌词「逐行卡拉 OK 高亮、可拖动」、「允许与其他应用同时播放」「音频焦点策略」、睡眠声音监测「智能关闭」、MV 原生全屏播放。
- **Linux 系统集成**：托盘常驻、关闭到托盘与托盘菜单、MPRIS 系统媒体控件、桌面悬浮歌词「逐字卡拉 OK、置顶、可拖动、锁定鼠标穿透、右键菜单」、`xdg-open` 打开外部链接与系统播放器播放 MV、桌面菜单项、图标与默认音频播放器注册。
- **应用与插件更新**：应用内「设置 → 关于与更新」经 GitHub Releases API（内置多线路自动回退）检查新版本：Windows 下载 `Music-Setup` 或 `Music-Portable`，Android 只选 APK，Linux 只选 `Music-Linux-...-amd64.deb`，下载阶段按资产 digest 或 `SHA256SUMS.txt` 强制校验后再安装；启动 10 秒后静默检查一次主程序更新，同一版本只提示一次。插件宿主 ready 后立即静默执行一次自动同步，应用从后台回到前台且距上次检查超过 1 小时再检查一次。
- **网络自动分流与免代理线路**：统一网络路由在后台自动工作，设置页不再暴露网络配置或诊断提示。GitHub 更新检查、Release 列表、插件目录与插件/安装包下载统一使用内置多线路自动回退：直连优先，遇到网络错误、超时、403/429/5xx 自动切换多个内置 GitHub 镜像/加速线路，插件目录与 `official_plugins.json` 等静态文件额外使用 jsDelivr 备用节点；短期记住可用线路，404 等明确不存在的结果不循环重试，下载按 GitHub digest、`SHA256SUMS.txt` 或插件 sha256 校验，校验失败自动切换下一线路或明确报错。国内音源固定直连不跟随系统代理，海外音源自动尝试系统代理并在不可达时回退直连；`localhost`、回环与局域网地址始终直连。

## 插件系统

### 插件协议

插件是单文件 JavaScript 脚本：

- 头部 JSDoc 声明 `@id` | `@name` | `@version` | `@description` | `@author` | `@capabilities` | `@updateUrl`；插件同时声明 `playlist` 与 `playlist.readOnly` 时宿主按只读音源处理歌单写入入口；可选 `like` 能力表示已实现 `like.set`，可与 `playlist.readOnly` 同时声明以在只读歌单下开放红心；
- 导出 `module.exports = { dispatch(method, params) }`，覆盖握手 `handshake`、搜索 `search.tracks`、取流 `stream.resolve`、歌词 `lyric.get`、歌单 | 推荐 | 播客 | 评论 | 榜单 | 账号等协议方法；
- 认证方法包含 `auth.state`、`auth.account`、`auth.cookie.help`、`auth.cookie.export` 与可选的扫码、短信、密码、Cookie 登录方法；宿主按插件声明渲染可用登录方式与 Cookie 获取说明；`auth.qr.create` 入参支持可选 `{"channel":"<id>"}`，返回除 `key`、`url` 外支持可选 `hint`、`channel` 与 `channels`「元素为 `{"id","label"}`」，只返回 `key`、`url` 的旧插件保持原有回退文案与界面；所有实现 `auth.cookie` 登录的插件都必须接受完整 Cookie 字符串，`mode` 为 `single` 时单字段值即可登录但也必须接受整串 Cookie，`mode` 为 `multi` 时必须提交包含指定字段的整串 Cookie；
- 歌词方法 `lyric.get` 支持 `withRomaji:true`，返回原文、译文、`romaji` 读音行与 YRC 逐字歌词「含 `ytlrc` / `yromalrc`」；读音行能力只看解析结果是否非空，不限制语种；空歌词通过 `message` 透传具体原因；
- MV 方法 `mv.detail` 返回视频地址与可选 `headers`；歌曲对象可携带 `mvId` 标识可用 MV；
- 曲目来源标识由宿主统一写入：所有返回歌曲的接口包括 `search.tracks`、`track.detail`、`recommend.daily`、`recommend.fm`、`playlist.detail`、`album.detail`、`artist.songs`、`artist.detail` 的 `hotSongs`、`user.detail` 的 `recentSongs` 与 `chart` 等，均写入 `sourceId`；`Song.fromJson` 与 `toSourceJson` 序列化保留 `sourceId`，队列、歌单、最近播放、下载与缓存恢复后不丢来源；
- 取流、歌词、评论、MV、喜欢、歌单增删、歌曲详情、封面与下载等歌曲级操作统一按 `Song.sourceId` 路由到歌曲所属插件；旧数据 `sourceId` 为空或找不到对应插件时回退当前 active 并记录脱敏日志，读音歌词找不到对应来源时直接跳过，不回退 active；`host.active` 只用于账号、登录态、默认首页与搜索等无歌曲上下文的场景；
- 联网统一经宿主提供的 `musicHost.request`，不依赖 exe 子进程或 zip 包装，也没有原生扩展。

完整协议与宿主 API 见 [`docs/PLUGIN_PROTOCOL.md`](docs/PLUGIN_PROTOCOL.md)。在线源、数据来源与免责声明属于各插件自己的 README，宿主文档不做展开。

### 官方插件

当前官方插件以根目录 [`official_plugins.json`](official_plugins.json) 为准，共 5 个，每个插件独立仓库维护：

| 插件 | 仓库 | 当前能力 |
| --- | --- | --- |
| 网易云音乐 | [`Music-Plugin-Netease`](https://github.com/ciaotanjiajun/Music-Plugin-Netease) | 搜索、取流、歌词、歌单、每日推荐、私人 FM、播客、榜单、评论、MV、百科、关注 \| 粉丝 \| 动态与账号登录 |
| 哔哩哔哩 | [`Music-Plugin-Bilibili`](https://github.com/ciaotanjiajun/Music-Plugin-Bilibili) | 视频曲目搜索、取流播放、歌词、公开推荐、榜单、艺人、视频百科、MV、只读收藏夹、账号资料与最近在听、关注 \| 粉丝 \| 动态与扫码、短信、密码或 Cookie 登录 |
| QQ音乐 | [`Music-Plugin-QQMusic`](https://github.com/ciaotanjiajun/Music-Plugin-QQMusic) | 搜索、取流、歌词、歌单、每日推荐、私人 FM、榜单、评论、MV 与微信或 QQ 扫码、Cookie 登录 |
| 酷狗音乐 | [`Music-Plugin-Kugou`](https://github.com/ciaotanjiajun/Music-Plugin-Kugou) | 搜索、取流、歌词、歌单读写、每日推荐、公开 FM 与推荐、榜单、评论只读、账号资料与等级、关注、听书与播客、MV 与扫码或 Cookie 登录 |
| YouTube Music | [`Music-Plugin-YouTubeMusic`](https://github.com/ciaotanjiajun/Music-Plugin-YouTubeMusic) | 搜索、取流、歌词、只读歌单、账号歌单、喜欢歌曲与红心、公开推荐、榜单、只读评论、艺人、专辑、账号资料与最近在听、订阅频道与收藏专辑、Cookie 登录 |

### 登录与 Cookie

- 宿主按插件 `auth.cookie.help` 动态渲染每个音源的 Cookie 字段、说明与获取步骤，登录页摘要与输入框占位文案以插件返回为准，不写死任何音源字段；QQ 音乐 Cookie 必须同时包含 `uin` 与 `qm_keyst` 或 `qqmusic_key`。
- Cookie 登录框保留粘贴整串 Cookie 的能力，不限制分号、等号与多行粘贴，宿主只清理首尾空白；所有实现 `auth.cookie` 登录的插件都必须接受完整 Cookie 字符串，`mode` 为 `single` 时单字段值即可登录但也必须接受整串 Cookie，`mode` 为 `multi` 时必须提交包含指定字段的整串 Cookie，不要求用户拆成单字段，缺字段错误提示同时给出粘贴整串 Cookie 的指引。
- 扫码登录页按插件 `auth.qr.create` 返回的 `hint` 渲染提示；插件未返回 `hint` 时才显示通用兜底文案「请使用 <插件名> App 扫码登录」。插件返回多于一项 `channels` 时，二维码上方显示使用插件 `label` 的扫码方式切换控件；切换通道会重新调用 `auth.qr.create` 传入新 `channel` 并清空旧二维码与旧轮询状态，刷新二维码沿用当前通道。
- 插件登录成功后，宿主调用 `auth.cookie.export` 按音源保存完整 Cookie；启动恢复已有登录态或打开账号页时，如果当前 `sourceId + accountId` 还没有有效已保存 Cookie，会自动补保存一次，已有则跳过不覆盖；自动补保存失败会写入脱敏日志，并在账号页显示可读失败原因与「重试保存」入口。账号页支持脱敏查看保存时间、复制完整 Cookie、手动保存当前账号 Cookie 与清除已保存 Cookie。
- Cookie 登录页支持直接「使用已保存 Cookie 登录」；退出登录不会清除已保存 Cookie，需要时可在账号页手动清除。
- 旧插件未实现 `auth.cookie.help` 或 `auth.cookie.export` 时，宿主使用通用回退文案，导出失败不影响已经完成的登录。
- 日志与错误提示对 Cookie 值脱敏，不记录完整 Cookie。

### 安装与管理插件

- 应用内插件页右上角「＋」：从 `.js` 文件导入或从网址安装；官方插件可在「官方插件」卡片逐个一键安装 | 更新「每个官方插件对应自己的独立仓库，从该仓库最新 Release 自动拉取脚本并安装」；
- 官方插件目录不写死在主程序里：启动时后台刷新、插件页打开 | 手动刷新时强制拉取主仓库根目录的 [`official_plugins.json`](official_plugins.json)「GitHub API 为主、raw 与 jsDelivr 备用」，本地缓存并保留内置目录兜底；后续新增官方源只需更新这份 JSON 与对应插件仓库，具备远程目录能力的旧版主程序不需要再升级即可看到新插件；
- 插件页支持禁用 | 启用、卸载、热更新与检查更新；插件检查更新会从对应官方插件仓库的 GitHub Releases 选择可用版本，并在安装前校验插件 sha256；
- 插件卡把「自动更新」紧凑开关放在版本号同一行右侧，说明文案「启动时自动升级到新版本；关闭后仅手动检查更新」放在悬停提示与插件详情弹窗；打开开关后立即检查并安装该插件更新，提示「已更新到 x」「已是最新版本」或具体失败原因；
- 插件宿主 ready 后立即静默同步已开启自动更新的插件，不固定等待 10 秒；应用从后台回到前台且距上次检查超过 1 小时再检查一次；最近检查时间、最近失败原因与最近结果记录在插件卡提示和详情弹窗；更新成功后立即重启插件并刷新插件卡版本号、主导航标题与已打开的插件页面；
- 更新检查失败时记录具体原因，不静默回退旧地址；插件版本由插件脚本 `@version` 提供，宿主只比较插件自身版本新旧，不按主程序版本日期拦截插件；
- 每个源独占 `<数据根>/plugins/<id>/` 文件夹「`plugin.js` | `manifest.json` | `state.json`」，Windows、Android 与 Linux 完全同构；
- 更新保留 `state.json`「登录态与插件数据」；卸载默认保留同目录状态，勾选清理数据才删除整个源目录；
- 每个就绪插件在主导航「底部导航栏 | 侧栏 | 导航 rail」中独占一个一级入口，内部按能力生成页签；无插件时只有本地曲库与设置。

### 数据目录

- Windows：`%LOCALAPPDATA%\音乐\`「`music.json` 配置与登录态、`logs\` 日志、`_migrated\` 迁移归档、`update\` 更新缓存」
- Android：`/data/user/0/com.rinagi.music/files/音乐/`
- Linux：`${XDG_DATA_HOME:-~/.local/share}/音乐/`
- 全机唯一数据文件夹，与 exe 元信息「CompanyName | ProductName」、安装位置、安装包版本全部解耦；从旧版本升级会自动归并历史配置
- 插件数据位于 `<数据根>/plugins/<id>/`，Windows、Android 与 Linux 同构，在线源的登录态由各自插件保存

## 下载与安装

到 [Releases](https://github.com/ciaotanjiajun/Music/releases) 取最新版本：

| 资产 | 说明 |
| --- | --- |
| `Music-Setup-<version>-x64.exe` | Windows x64 安装版「推荐」：Inno Setup 安装包，自动创建快捷方式、文件关联与默认播放器 ProgId |
| `Music-Portable-<version>-x64.zip` | Windows x64 便携版：解压到任意目录后直接运行 `music.exe` |
| `Music-Android-<version>-arm64.apk` | Android arm64-v8a 安装包 |
| `Music-Linux-<version>-amd64.deb` | Linux amd64 安装包，适用于 glibc 2.35 及以上的 x86_64 桌面发行版，安装后提供 `music` 命令、桌面菜单项与图标 |
| `Music-Linux-Portable-<version>-amd64.tar.gz` | Linux amd64 便携版：完整运行目录打包，保留可执行权限，解压后为单一顶层目录 |
| `SHA256SUMS.txt` | 三平台安装包与两个便携包的 SHA-256 校验和，应用内自动更新用它验证完整性 |

- 全部资产文件名首字母大写为 `Music`，并显式标注实际构建架构：Windows 用 `x64`，Android 用 `arm64`，Linux 用 `amd64`；Android 只发布 APK，不提供便携包；所有发布必须同时上传上述五类安装包与便携包，缺任意一个直接判定发版失败。
- Windows 安装包支持静默安装「`/VERYSILENT /SUPPRESSMSGBOXES /NORESTART`」；应用内自动更新以 `/SILENT /CLOSEAPPLICATIONS` 覆盖安装，便携包作为手动下载项。
- Windows 安装版包含 `music.exe`、`music_core.dll`、QuickJS 与 media_kit 运行库、`data/`；便携版与安装版使用同一份运行目录，无需安装即可运行。
- Linux 使用 `sudo apt install ./Music-Linux-<version>-amd64.deb` 安装；`Depends` 声明的 GTK、libmpv、GLU、ALSA、`xdg-utils` 与托盘依赖会由包管理器自动解析。
- Linux 便携版解压运行：`tar -xzf Music-Linux-Portable-<version>-amd64.tar.gz`，进入解压出的单一顶层目录后执行 `./music`；压缩包保留可执行权限与资源文件，无需安装。
- 应用内 Linux 更新：更新逻辑只选择 `Music-Linux-...-amd64.deb`「不会误选 Windows 安装包，也不会把 Linux 便携 tar.gz 当更新包」；下载并校验 SHA256 后优先调用系统包管理器安装，例如 `pkexec apt install` 或 `dpkg`，没有 `pkexec` 或安装失败时打开 deb 所在目录或调用 `xdg-open` 并提示手动确认安装；Linux 分支不会调用 Windows 安装器参数、`explorer.exe`，也不会下载后直接退出应用。启动静默检查与手动检查共用同一套平台选择逻辑，更新检查同样支持带 Linux deb 的 Release。

### 关于发布者与代码签名

- **Windows**：安装包与 `music.exe` 的版本信息中，发布者「AppPublisher | CompanyName」为 `Rinagi`，版权为 `Copyright (C) 2026 Rinagi`。当前未购买商业 Authenticode 代码签名证书，安装包与 exe 均为未签名「NotSigned」状态 | 首次运行时 SmartScreen 会提示「Windows 已保护你的电脑」，点「更多信息 → 仍要运行」即可。
- **Android**：release 构建使用共享的 Android 通用正式 keystore 签名「PKCS12 | alias `android` | APK Signature Scheme v2」，密钥、口令与模板统一保存在私有仓库 `ciaotanjiajun/Software-Secrets`；不使用 debug 签名兜底，`key.properties` 缺失时构建直接失败。
- 早期版本曾使用不同签名证书，与当前证书不一致：已安装旧版的设备如需升级，建议先卸载再安装当前版本，之后即可直接覆盖升级。

## 更新

各版本以 tag 与 GitHub Pre-release 标记区分，更新内容与下载见上方 [Releases](https://github.com/ciaotanjiajun/Music/releases)。

- **主程序更新**：启动 10 秒后静默检查一次，同一版本只提示一次；设置页「关于与更新」可手动检查并下载安装。Windows 选 `Music-Setup`，缺失时退回 `Music-Portable`；Android 只选 APK；Linux 只选 `Music-Linux-...-amd64.deb`；没有对应平台资产或没有 Linux deb 的 Release 不参与该平台更新选择。
- **Linux 安装分支**：校验 SHA256 后独立处理 deb 安装，不使用 Windows 安装器；自动安装失败时回退为打开安装包位置供手动确认。
- **插件自动更新**：插件卡紧凑开关打开后立即检查并更新；启动同步在插件宿主 ready 后立即静默执行；回到前台距上次检查超过 1 小时再检查一次；最近检查时间、失败原因与结果可在插件卡提示和详情弹窗查看；更新检查失败时会记录具体原因，不会退回旧地址。

## 编译与开发

### 环境要求

- **Flutter** 3.50+「Dart 3.0+」
- **Rust** 1.80+「`cargo`；Windows、Linux amd64 与 Android arm64 三端都需编译 `music_core`」
- **Windows**：Visual Studio Build Tools「C++ 工作负载」；Rust `ureq` / `rustls` / `ring` 在 Windows（MSVC）下需要 NDK 的 `clang-cl.exe`、`llvm-lib.exe` 与 `ring_headers` 头文件目录，构建前设置 `CC`、`CXX`、`AR`、`CFLAGS` 并让 `RUSTFLAGS` 指向 `lld-link.exe` 与 `src\rust\vendor\msvc_stub_libs`
- **Android**：Android SDK「compileSdk 36，minSdk 24」+ JDK 17「`JAVA_HOME`」，并按 `src\android\key.properties.example` 填好 release keystore 配置
- **Linux**：`clang`、`cmake`、`ninja-build`、`pkg-config`、`libgtk-3-dev`；需要 StatusNotifierItem 托盘时可安装 `libayatana-appindicator3-dev`，缺失时回退 `GtkStatusIcon`；运行与打包依赖以 `.deb` 的 `Depends` 为准

### 常用命令

以下命令从仓库根目录开始执行。

#### Windows 端

```powershell
# 1. Rust 核心库（输出 src\rust\target\release\music_core.dll）
#    构建脚本同时执行 DLL 导出符号自检（含 sleep_timer_command / sleep_timer_snapshot / sleep_timer_free_string）
powershell.exe -File _setup\build_rust.ps1 -Deploy

# 2. 应用（CMake 会强制检查并复制 music_core.dll 到 exe 同目录）
cd src
flutter pub get
flutter build windows --release   # 产物在 build\windows\x64\runner\Release\
```

`src\windows\runner\CMakeLists.txt` 在配置阶段检查 `src\rust\target\release\music_core.dll` 是否存在，缺失时直接失败；Windows 安装包、便携包与 `程序\music_core.dll` 使用同一份刚构建的动态库。

#### Android 端

Android arm64 需要交叉编译 Rust 核心库 `libmusic_core.so` 并放入 `src/android/app/src/main/jniLibs/arm64-v8a/`。需要 Rust 的 `aarch64-linux-android` target 与 Android NDK（设置 `ANDROID_NDK_HOME` 指向 NDK 根目录）：

```bash
rustup target add aarch64-linux-android

cd src/rust
# 将 <NDK> 替换为实际 NDK 路径，工具链前缀按主机选择（Linux 用 linux-x86_64，Windows 用 windows-x86_64）
export NDK="<NDK 根目录>"
export TOOLCHAIN="$NDK/toolchains/llvm/prebuilt/<linux-x86_64 或 windows-x86_64>"
export CC_aarch64_linux_android="$TOOLCHAIN/bin/aarch64-linux-android24-clang"
export AR_aarch64_linux_android="$TOOLCHAIN/bin/llvm-ar"
export CARGO_TARGET_AARCH64_LINUX_ANDROID_LINKER="$TOOLCHAIN/bin/aarch64-linux-android24-clang"
cargo build --release --locked --target aarch64-linux-android
nm -D --defined-only target/aarch64-linux-android/release/libmusic_core.so \
  | grep -E ' (music_core_(command|snapshot|free_string)|sleep_timer_(command|snapshot|free_string))$'
mkdir -p ../android/app/src/main/jniLibs/arm64-v8a
cp target/aarch64-linux-android/release/libmusic_core.so \
  ../android/app/src/main/jniLibs/arm64-v8a/
```

Gradle 的 `verifyMusicCore` 任务在 `preBuild` 前检查 `jniLibs/arm64-v8a/libmusic_core.so` 及 `music_core_command`、`music_core_snapshot`、`music_core_free_string`、`sleep_timer_command`、`sleep_timer_snapshot`、`sleep_timer_free_string` 符号，缺失时构建失败，不静默回退 Dart 旧逻辑。

```powershell
# release APK（arm64-v8a）；需 JAVA_HOME（JDK 17）与 src\android\key.properties 就位
cd src
flutter pub get
flutter build apk --release --target-platform android-arm64 --no-pub
# 产物：build\app\outputs\flutter-apk\app-release.apk
```

#### Linux 端

Debian | Ubuntu 系可先安装构建依赖：

```bash
sudo apt install clang cmake ninja-build pkg-config libgtk-3-dev liblzma-dev libayatana-appindicator3-dev
```

```bash
cd src/rust
cargo build --release          # 输出 src/rust/target/release/libmusic_core.so（Linux amd64）
cd ..
flutter pub get
flutter build linux --release  # CMake 检查 libmusic_core.so 与导出符号并安装到 bundle/lib/
# 产物：build/linux/x64/release/bundle/
```

`src/linux/CMakeLists.txt` 强制检查 `src/rust/target/release/libmusic_core.so` 存在且导出 `sleep_timer_command`、`sleep_timer_snapshot`、`sleep_timer_free_string`，随后安装到 bundle 的 `lib/`；`_setup/package_deb.sh` 在打包 `.deb` 与便携 `.tar.gz` 前再次验证 `bundle/lib/libmusic_core.so` 与符号，缺失时直接失败。三端发布包都必须携带带睡眠定时 FFI 符号的 `music_core` 原生库。

Linux 打包输出统一命名为 `Music-Linux-<version>-amd64.deb` 与 `Music-Linux-Portable-<version>-amd64.tar.gz`；便携包把 `build/linux/x64/release/bundle/` 完整打包并保留可执行权限，解压后为单一顶层目录，进入后直接运行 `./music`。Windows 端安装包输出 `Music-Setup-<version>-x64.exe`，便携包输出 `Music-Portable-<version>-x64.zip`；Android 只输出 `Music-Android-<version>-arm64.apk`。发布时五个包与 `SHA256SUMS.txt` 必须齐全，发布脚本在创建 Release 前校验清单与哈希，缺任意一个直接失败。

#### 自检

```bash
# Rust 核心（播放、网络、歌词、下载缓存、存储迁移、睡眠定时与平台规则测试）
cd src/rust
cargo test --locked
cargo build --release

# Flutter / Dart 层（需先存在可供测试加载的 music_core 动态库）
cd ..
flutter analyze --no-pub --no-fatal-infos lib test
flutter test --no-pub
dart run tool/verify_update_order.dart
dart run tool/verify_plugin_release.dart
```

Rust 核心以 `music_core_command`、`music_core_snapshot`、`music_core_free_string` 统一 C ABI 和 UTF-8 JSON 信封对外提供模块化命令与效果队列，模块包含 `playback`、`network`、`lyrics`、`http`、`relay`、`storage`、`library`、`tags`、`search`、`matching`、`platform`、`encrypted`、`sleep_timer` 等；网络运行时、下载断点续传、缓存、文件读写、路径选择和标签解析均在 Rust 后台线程或任务中完成。Flutter 仅保留界面渲染、手势、动画、页面状态与必要系统桥接；插件宿主、QuickJS、JSON-RPC 与插件页面保持原有实现。`src\rust\Cargo.lock` 固定网络与 TLS 依赖版本，三端构建必须使用同一份锁文件。

Windows 端可额外执行 `dart run tool\check_dll_exports.dart <music_core.dll 路径>` 检查完整导出符号面；Linux 端可用 `nm -D --defined-only target/release/libmusic_core.so | grep -E ' sleep_timer_(command|snapshot|free_string)$'` 检查睡眠定时 FFI 符号。应用启动时 `RustCore.ensureSleepTimerAvailable()` 自检失败会写启动日志并终止，不会退回 Dart 状态机。

睡眠定时全部业务逻辑与时间基准位于 `src/rust/src/sleep_timer.rs`：Rust 内部 `sleep-timer-tick` 定时线程驱动倒计时到点、5 秒淡出、待暂停与智能关闭每秒步进；`sleep_timer_command(json)` 接收 UI 命令，`sleep_timer_snapshot()` 返回快照（含面板状态、顶部胶囊文案、淡出增益与待执行效果列表）。Flutter `SleepTimerController` 只是薄桥接层，生产环境由后台观察 isolate 按需等待 Rust 快照并通过 SendPort 通知主 isolate「淡出 50ms、活跃倒计时最多 1 秒、空闲与无淡出完全停止」，主线程只应用结果与刷新界面；不再用 Dart 递减倒计时、自行判断暂停时机或高频 FFI 轮询。Windows 系统空闲时长由 Rust 直接读取 `user32!GetLastInputInfo`；Android / Linux 应用内交互时间仅由 Flutter 以输入事件上报 Rust 的 `user_activity` 命令。HTTP 请求由后台 isolate 提交、取消与执行，一次性请求同样不占用主线程，任务完成与进度通过 `http_wait_events` 阻塞等待事件回传，进度最多每 100ms 合并上报一次；Android 外部打开与媒体键由 Kotlin 原生事件即时通知，桌面端保留桌面低频队列轮询。

### 源码结构

```
src/lib/                  Dart 层：UI、状态、插件宿主 / QuickJS 运行时、Rust FFI 绑定
src/rust/                 Rust 跨平台核心：睡眠定时唯一事实源、音频响度分析与 Windows 原生系统集成
src/android|windows|linux/    平台壳与原生插件（Kotlin / C++ / GTK）
src/test/                 widget / golden / 协议与工具自检
src/tool/                 纯 Dart 自检与端到端脚本
docs/PLUGIN_PROTOCOL.md   插件协议与宿主 API
```

### 发版前 README 检查

每次发版前必须检查 README 中以下内容是否受本次改动影响，受影响必须在同一版本更新，并列为发版硬性验收项：

- 平台范围、运行要求与系统集成描述；
- 下载资产名称、适用平台与 `SHA256SUMS.txt`；
- 官方插件列表与 `official_plugins.json` 是否一致；
- 插件协议、登录与 Cookie 能力、歌词与 MV 说明；
- 数据目录、构建依赖与常用命令；
- 仓库链接、文件路径、资产名与命令是否有效；
- 版本日期必须等于 Asia/Shanghai 当天日期，不得晚于当天；四段版本同一天序号只能递增、不复用；日期版一天最多一版；Release 标题统一为「音乐 <版本号>」，版本类型只通过 tag 与 GitHub Pre-release 标记区分。

未完成上述检查不得创建版本 tag 或上传 Release。

## 运行要求

| 平台 | 最低要求 | 推荐配置 |
| --- | --- | --- |
| **Windows** | Windows 10 x64 | Windows 10 \| 11 x64 |
| **Android** | Android 7.0「API 24」以上，arm64-v8a | Android 12+ |
| **Linux** | Linux x64 \| amd64，glibc 2.35 及以上，支持 `.deb` 的桌面发行版 | Ubuntu 22.04+ \| Debian 12+ \| 同类现代桌面发行版 |

Flutter 只解决 UI 与业务逻辑的跨平台；单实例、托盘、媒体键、系统媒体控件、悬浮歌词这类能力必须逐平台实现，因此上表按「系统集成是否可用」而非「能不能编译」标注。

## 开源引用

- [Flutter](https://flutter.dev) - Google 推出的跨平台 UI 框架
- [Rust](https://www.rust-lang.org) - 系统级语言，负责跨平台睡眠定时核心，以及 Windows 悬浮歌词窗口、托盘 / 单实例、SMTC 媒体卡、系统字体与无障碍集成
- [media_kit](https://github.com/media-kit/media-kit) | libmpv - 桌面音频播放内核「Windows | Linux」
- [just_audio](https://github.com/ryanheise/just_audio) - 跨平台音频播放抽象「Android 使用原生后端，Windows | Linux 经 `just_audio_media_kit` 落到 libmpv」
- [quickjs_engine](https://pub.dev/packages/quickjs_engine) | QuickJS - JavaScript 插件运行时「Windows、Android 与 Linux 三端同构」
- [pointycastle](https://pub.dev/packages/pointycastle) - 纯 Dart 密码学库「本地加密音频格式解码」
- [qr_flutter](https://pub.dev/packages/qr_flutter) - 登录二维码渲染
- [provider](https://pub.dev/packages/provider) - 状态管理
- [windows](https://crates.io/crates/windows) crate - WinRT SMTC 媒体卡与 Win32 窗口集成

## 免责声明

1. **用途限制**：本项目仅供技术研究学习及交流使用，严禁用于任何商业用途或非法牟利行为。
2. **商标与版权**：文中提及的第三方产品、服务名称及商标，其商标权与著作权均归其合法所有者所有。
3. **第三方插件**：本项目与任何在线音乐服务官方均无隶属关系。在线源插件由各自作者独立维护，其数据来源、接口实现与使用后果由插件及使用者自行承担；宿主只提供插件运行时与通用协议。

## 开源许可

本项目基于 [GPL-3.0](LICENSE) 许可证开源。Copyright © 2026 Rinagi.
