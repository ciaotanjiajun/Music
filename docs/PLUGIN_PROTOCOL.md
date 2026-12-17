# 音乐 · 在线源插件协议 v1

主程序是**本地播放器**；凡"必须联网才能用"的在线能力（搜索、在线歌单、播放流解析、歌词、账号……）全部由**插件**提供。主程序不内置任何具体音乐源的接口、加密、字段映射或界面文案，只认这份与来源无关的通用协议。

新增一个在线源 = 写一个符合本协议的独立进程插件，放进插件目录即可；替换插件文件即可单独升级该源，不需要重新编译「音乐」本体。

## 1. 形态

插件是**一个独立可执行文件**（加同目录的资源文件），由主程序以子进程方式启动，双方通过 **stdin/stdout 上的 JSON-RPC 2.0** 通信，一行一条 JSON（NDJSON，UTF-8）。

主程序 AOT 编译，运行时无法加载新代码；独立进程是唯一能"插件独立更新"的形态，也顺带带来两个好处：插件崩了不会带崩播放器，插件可以用任何语言写。

```
主程序 music.exe
   └─ spawn plugins/<id>/<entry>
         ├─ stdin  ← 请求（主程序 → 插件）
         ├─ stdout → 响应 / 事件（插件 → 主程序）
         └─ stderr → 日志（宿主转发到 <数据根>\logs\plugins.log）
```

宿主启动插件时通过环境变量传入：

- `MUSIC_DATA_DIR`：主程序数据根（如 `%LOCALAPPDATA%\音乐`）。插件私有数据（登录凭据等）应放在该目录下的自有子目录/文件里，不要改写主程序配置文件。

**硬规则**

1. `stdout` 只能输出协议 JSON，任何调试文本都会被视为非协议输出（宿主记日志后丢弃）。
2. 日志请写 `stderr`。
3. 单行长度建议 < 1 MB；超长响应请分页（`limit` / `offset`）。
4. 收到 `shutdown` 应尽快退出；宿主超时后强杀。
5. 宿主启动后会发 `handshake`，超时（默认 20 秒）即判启动失败。

## 2. 安装布局

```
%LOCALAPPDATA%\音乐\plugins\<id>\
    manifest.json
    <entry 可执行文件>
    ...（插件自带资源）
```

把打包好的 `*.plugin.zip` 解压到上述目录即可。zip 内必须**直接**包含 `manifest.json`（不允许再套一层目录）。宿主的"安装包"入口同样要求 zip 顶层就是 `manifest.json`。

插件私有数据（如登录会话）建议布局：

```
%LOCALAPPDATA%\音乐\<id>\
```

## 3. manifest.json

```json
{
  "id": "demo",
  "name": "示例源",
  "version": "2026.01.01",
  "protocol": 1,
  "entry": "demo_plugin.exe",
  "args": [],
  "capabilities": [
    "search", "track", "stream", "lyric", "playlist", "recommend",
    "podcast", "auth", "comment", "artist", "album", "chart", "user"
  ],
  "description": "示例在线源",
  "homepage": "https://github.com/owner/music-plugin-demo",
  "update": {
    "kind": "github-release",
    "repo": "owner/music-plugin-demo",
    "asset": "demo-plugin-{version}.zip"
  },
  "minAppVersion": "2026.12.18"
}
```

| 字段 | 必填 | 说明 |
| --- | --- | --- |
| `id` | ✅ | 小写字母/数字/`.`/`_`/`-`，2–41 字符，安装后即目录名与配置键 |
| `name` | ✅ | 界面展示名（登录页、账号入口动态读取，主程序不硬编码） |
| `version` | ✅ | 日期版本（如 `2026.12.18`），用于比对更新；主程序与插件均采用日期版本号 |
| `entry` | ✅ | 相对插件目录的可执行文件名（Windows 带 `.exe`） |
| `protocol` | ✅ | 协议主版本，当前只接受 `1` |
| `capabilities` | ✅ | 能力声明，界面据此显隐功能入口 |
| `args` | ⭕ | 追加到进程命令行的参数 |
| `update` | ⭕ | 有则支持应用内更新：宿主读该仓库 Release 列表，按 `asset` 匹配资产，`{version}` 会被替换；tag 约定 `<id>-v<version>` |
| `minAppVersion` | ⭕ | 最低主程序版本 |

`capabilities` 常用取值：`search` `track` `stream` `lyric` `playlist` `recommend` `podcast` `auth` `comment` `artist` `album` `chart` `user`。宿主只用它决定入口显隐与 `supports()` 结果；具体调用仍以插件实际实现的方法为准。

## 4. 方法

所有请求形如 `{"jsonrpc":"2.0","id":1,"method":"search.tracks","params":{...}}`，
成功响应 `{"jsonrpc":"2.0","id":1,"result":{...}}`，
失败响应 `{"jsonrpc":"2.0","id":1,"error":{"code":1001,"message":"...","data":{...}}}`。

下文 `Track` / `Playlist` / `Page<T>` / `Account` 等结构见第 5 节。`id` 一律为整数（由源定义、在源内唯一）；分页参数 `limit` / `offset` 默认按各方法标注。

### 4.1 生命周期

| 方法 | 请求 params | 返回 result | 说明 |
| --- | --- | --- | --- |
| `handshake` | `{"protocol":1,"app":"music"}` | `{"protocol":1,"plugin":{"id":"demo","name":"示例源","version":"2026.01.01"},"capabilities":[...]}` | 启动后必须先应答；协议主版本不符可返回错误 |
| `shutdown` | 无 | `{"ok":true}` | 收到后应尽快退出 |

### 4.2 曲目与播放流

| 方法 | 请求 params | 返回 result |
| --- | --- | --- |
| `search.tracks` | `{q, limit?=30, offset?=0}` | `Page<Track>` |
| `track.detail` | `{ids:[int]}` | `[Track]` |
| `stream.resolve` | `{ids:[int], br?=320000}` | `{"<id>":{"url":"https://...","headers":{"User-Agent":"...","...":"..."}}}`；取不到的 id 不出现在结果里 |
| `lyric.get` | `{id:int}` | `{"lrc":"[00:00.00]...","translated":"..."}`（LRC 原文与译文，可为空串） |
| `recommend.daily` | 无 | `[Track]` |
| `recommend.fm` | 无 | `[Track]` |
| `fm.trash` | `{id:int}` | `{"ok":true}` |

宿主拿到 `stream.resolve` 的 `headers` 后会原样带到下载/拉流请求上，不在宿主里硬编码任何源特定的 `Referer` 或 UA。

### 4.3 歌单

| 方法 | 请求 params | 返回 result |
| --- | --- | --- |
| `playlist.user` | `{uid, limit?=100, offset?=0}` | `[Playlist]` |
| `playlist.get` | `{id:int}` | `{"info":Playlist,"tracks":[Track]}` |
| `recommend.playlists` | 无 | `[Playlist]` |
| `playlist.hot` | `{limit?=30, offset?=0}` | `[Playlist]` |
| `search.playlists` | `{q, limit?=30, offset?=0}` | `Page<Playlist>` |
| `playlist.likedIds` | `{uid}` | `[int]` |
| `like.set` | `{id:int, like:bool}` | `{"ok":true}` |
| `playlist.tracks` | `{pid:int, ids:[int], add:bool}` | `{"ok":true}` |
| `playlist.create` | `{name}` | `int`（新歌单 id） |
| `playlist.subscribe` | `{id:int, t:int}` | `{"ok":true}`（`t`: 1 收藏 / 0 取消收藏 / 2 删除） |
| `playlist.update` | `{id:int, name?, description?}` | `{"ok":true}` |
| `playlist.delete` | `{id:int}` | `{"ok":true}` |
| `playlist.reorder` | `{pid:int, ids:[int]}` | `{"ok":true}` |

### 4.4 内容发现

| 方法 | 请求 params | 返回 result |
| --- | --- | --- |
| `charts.list` | 无 | `[{"playlist":Playlist,"updateFrequency":"每周"}]` |
| `artist.detail` | `{id:int}` | `{"artist":Artist,"hotSongs":[Track]}` |
| `artist.songs` | `{id:int, limit?=100, offset?=0}` | `Page<Track>` |
| `album.detail` | `{id:int}` | `{"album":Album,"tracks":[Track]}` |
| `comments.get` | `{id:int, limit?=20, offset?=0}` | `{"hot":[Comment],"items":[Comment],"total":int}` |

### 4.5 播客

| 方法 | 请求 params | 返回 result |
| --- | --- | --- |
| `podcast.recommend` | `{limit?=20}` | `[PodcastEpisode]` |
| `podcast.episodes` | `{showId:int, showName?, limit?=50, offset?=0, asc?=true}` | `[PodcastEpisode]` |
| `search.podcastShows` | `{q, limit?=30, offset?=0}` | `Page<PodcastShow>` |

### 4.6 账号与社交

| 方法 | 请求 params | 返回 result |
| --- | --- | --- |
| `auth.state` | 无 | `{"hasSession":bool,"loggedIn":bool}`（只读插件本地凭据，不联网） |
| `auth.account` | 无 | `Account` |
| `auth.qr.create` | 无 | `{"key":"...","url":"https://..."}`（`url` 是二维码内容） |
| `auth.qr.poll` | `{key}` | `{"status":"waiting|scanned|authorized|expired|failed","message?":"...","account?":Account}`；`authorized` 时建议附 `account` |
| `auth.login.cookie` | `{raw:"..."}` | `{"ok":true}`（凭据格式由源自定义） |
| `auth.login.phone` | `{phone, password}` | `{"ok":true}` |
| `auth.sms.send` | `{phone}` | `{"ok":true}` |
| `auth.login.sms` | `{phone, captcha}` | `{"ok":true}` |
| `auth.logout` | 无 | `{"ok":true}` |
| `user.detail` | `{uid}` | `UserInfo`（可含 `recentSongs:[Track]`） |
| `user.level` | 无 | `{"level":int,"progress":double,"listenSongs":int,"nextPlayCount":int}` |
| `user.follows` | `{uid, limit?=30, offset?=0}` | `[UserInfo]` |
| `user.subscribedArtists` | `{limit?=30, offset?=0}` | `[Artist]` |
| `user.subscribedAlbums` | `{limit?=30, offset?=0}` | `[Album]` |

### 事件（插件 → 宿主）

`{"jsonrpc":"2.0","method":"event","params":{"type":"auth.changed","loggedIn":true}}`

宿主目前只记日志，后续会用于自动刷新界面。

## 5. 数据模型

所有字段与具体音乐源无关；插件负责把上游响应翻译成这些字段。**数值 id 保持整数**（宿主模型使用 `int`）。

### Track

```json
{
  "id": 186016,
  "name": "晴天",
  "artists": [{"id": 6452, "name": "周杰伦"}],
  "albumId": 18905,
  "albumName": "叶惠美",
  "coverUrl": "https://...",
  "durationMs": 269000
}
```

### Playlist

```json
{
  "id": 7051234567,
  "name": "我喜欢的音乐",
  "coverUrl": "https://...",
  "trackCount": 320,
  "creatorName": "漓凪Rinagi",
  "subscribed": false
}
```

### Page&lt;T&gt;

```json
{"items": [], "total": 123, "hasMore": true}
```

### Account

```json
{"loggedIn": true, "userId": 495691767, "nickname": "...", "avatarUrl": "https://...", "vip": true}
```

### UserInfo

```json
{
  "userId": 495691767,
  "nickname": "...",
  "avatarUrl": "https://...",
  "signature": "...",
  "follows": 10,
  "followeds": 20,
  "eventCount": 3,
  "listenSongs": 1234,
  "birthdayMs": 0,
  "province": 440000,
  "city": 442000,
  "recentSongs": [Track]
}
```

### Artist

```json
{"id": 6452, "name": "周杰伦", "avatarUrl": "https://...", "briefDesc": "...", "albumCount": 30, "mvCount": 120}
```

### Album

```json
{"id": 18905, "name": "叶惠美", "coverUrl": "https://...", "artistName": "周杰伦", "publishTimeMs": 1059753600000}
```

### Comment

```json
{"userId": 1, "nickname": "...", "avatarUrl": "https://...", "content": "...", "ipLocation": "广东", "likedCount": 42, "timeMs": 1700000000000}
```

### PodcastEpisode

节目本身可作为可播曲目：

```json
{
  "showId": 123,
  "showName": "某播客",
  "song": {
    "id": 456,
    "name": "第 1 期",
    "artists": [{"id": 123, "name": "某播客"}],
    "albumId": 123,
    "albumName": "某播客",
    "coverUrl": "https://...",
    "durationMs": 1800000
  }
}
```

### PodcastShow

```json
{"id": 123, "name": "某播客", "coverUrl": "https://...", "description": "..."}
```

## 6. 错误码

| 码 | 含义 | 宿主行为 |
| --- | --- | --- |
| `-32601` | 方法未实现 | 记日志，界面提示「该源不支持」 |
| `-32602` | 参数错误 | 记日志 |
| `-32603` | 插件内部异常 | 记日志并提示 |
| `1001` | 未登录 / 会话失效 | 引导登录（登录页/重试） |
| `1002` | 不支持此能力 / 协议版本不匹配 | 隐藏入口或拒绝启动 |
| `1003` | 被限流 | 提示稍后重试 |
| `1004` | 上游接口错误 | 提示并记录原始 message；`data.sourceCode` 可带上游原始码 |
| `1005` | 需要人机验证 | `data.redirectUrl` 为验证页面地址，界面给「去验证」按钮 |

宿主的 `PluginMusicSource` 会把 JSON-RPC 错误统一转换为 `SourceException`，`data` 原样保留（`verificationUrl` 读取 `data['redirectUrl']`）。

## 7. 装配与门闸

- 启动时 `PluginHost.scan()` → `startEnabled()` → 对每个就绪插件创建 `PluginMusicSource`，先调用 `auth.state` 同步本地会话标记，再置为 `ready`。
- 宿主只把当前**第一个就绪插件**作为在线源（`PluginHost.active`），经 `HostMusicSource` 注入界面/播放器。
- **没有就绪插件时在线源就缺席**：`HostMusicSource` 的在线方法直接抛 `SourceException('未安装在线源插件')`，`hasOnlineSource=false`，界面隐藏在线分组（发现 / 歌单 / 播客 / 搜索）与账号入口，只保留本地播放器与设置。主程序不存在任何内置在线实现或降级直连。
- 插件在运行期安装/卸载后，`PluginHost.changes` 会触发 `SourceHub.setOnline(...)`，界面自动收放在线入口，无需重启。

## 8. 最小实现

```dart
// bin/main.dart（Dart 版骨架）
import 'dart:convert';
import 'dart:io';

void main() {
  stdin.transform(utf8.decoder).transform(const LineSplitter()).listen((line) {
    final req = jsonDecode(line) as Map<String, dynamic>;
    final id = req['id'];
    final method = req['method'] as String? ?? '';
    final params = (req['params'] as Map?) ?? const {};
    Object? result;
    switch (method) {
      case 'handshake':
        result = {
          'protocol': 1,
          'plugin': {'id': 'demo', 'name': '示例源', 'version': '2026.01.01'},
          'capabilities': ['search'],
        };
      case 'auth.state':
        result = {'hasSession': false, 'loggedIn': false};
      case 'search.tracks':
        result = {'items': [], 'total': 0, 'hasMore': false};
      case 'shutdown':
        stdout.writeln(jsonEncode({'jsonrpc': '2.0', 'id': id, 'result': {'ok': true}}));
        exit(0);
      default:
        stdout.writeln(jsonEncode({
          'jsonrpc': '2.0', 'id': id,
          'error': {'code': -32601, 'message': 'method not found: $method'},
        }));
        return;
    }
    stdout.writeln(jsonEncode({'jsonrpc': '2.0', 'id': id, 'result': result}));
  });
}
```

编译：`dart compile exe bin/main.dart -o demo_plugin.exe`，把 `demo_plugin.exe` 与 `manifest.json` 放进 `plugins\demo\`。

## 9. 安全

插件以**当前用户权限**运行，可以读写文件、访问网络。宿主不提供沙箱，只做三件事：启动前校验 `manifest`、`protocol` 主版本必须匹配、崩溃后不自动反复重启。**装插件前请自己看源码**，这与 VS Code 扩展的信任模型一致。