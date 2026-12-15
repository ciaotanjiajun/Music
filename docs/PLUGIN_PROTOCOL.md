# 音乐 · 在线源插件协议 v1

主程序不内置任何"必须联网才能用"的能力。在线音乐源以**插件**形式接入，插件可以独立于主程序升级——替换插件文件即可，不需要重新编译或更新「音乐」本体。

## 1. 形态

插件是**一个独立可执行文件**（加同目录的资源文件），由主程序以子进程方式启动，双方通过 **stdin/stdout 上的 JSON-RPC 2.0** 通信，一行一条 JSON（NDJSON，UTF-8）。

不采用动态库或 Dart 代码热加载的原因：主程序是 AOT 编译的，运行时无法加载新代码。独立进程是唯一能做到"插件独立更新"的形态，也顺带带来两个好处——插件崩了不会带崩播放器，且插件可以用任何语言写。

```
主程序 music.exe
   └─ spawn plugins/netease/netease_plugin.exe
         ├─ stdin  ← 请求（主程序 → 插件）
         └─ stdout → 响应 / 事件（插件 → 主程序）
         └─ stderr → 日志（宿主转发到 <数据根>\logs\plugins.log）
```

**硬规则**

1. `stdout` 只能输出协议 JSON，任何调试文本都会被视为非协议输出（宿主记日志后丢弃）。
2. 日志请写 `stderr`。
3. 单行长度建议 < 1 MB；超长响应请分页（`limit` / `offset`）。
4. 收到 `shutdown` 应尽快退出；宿主 2 秒后强杀。

## 2. 安装布局

```
%LOCALAPPDATA%\音乐\plugins\<id>\
    manifest.json
    <entry 可执行文件>
    ...（插件自带资源）
```

把打包好的 `xxx.plugin.zip` 解压到上述目录即可。zip 内必须**直接**包含 `manifest.json`（不允许再套一层目录）。

## 3. manifest.json

```json
{
  "id": "netease",
  "name": "网易云音乐",
  "version": "1.4.0",
  "protocol": 1,
  "entry": "netease_plugin.exe",
  "args": [],
  "capabilities": ["search", "track", "stream", "lyric", "playlist", "recommend.daily", "recommend.fm", "login.qr"],
  "description": "网易云音乐在线源",
  "homepage": "https://github.com/ciaotanjiajun/music-plugin-netease",
  "update": {
    "kind": "github-release",
    "repo": "ciaotanjiajun/music-plugin-netease",
    "asset": "netease-plugin-{version}.zip"
  },
  "minAppVersion": "2026.12.13"
}
```

| 字段 | 必填 | 说明 |
| --- | --- | --- |
| `id` | ✅ | 小写字母/数字/`.`/`_`/`-`，2–41 字符，安装后即目录名与配置键 |
| `name` | ✅ | 界面展示名 |
| `version` | ✅ | 四段或三段数字版本，用于比对更新 |
| `entry` | ✅ | 相对插件目录的可执行文件名（Windows 带 `.exe`） |
| `protocol` | ✅ | 协议版本，当前只接受 `1` |
| `capabilities` | ✅ | 能力声明，界面据此显隐功能入口 |
| `update` | ⭕ | 有则支持应用内更新（宿主读 `releases/latest`，按 `asset` 匹配资产，`{version}` 会被替换） |

`capabilities` 取值：`search` `track` `stream` `lyric` `playlist` `recommend.daily` `recommend.fm` `login.qr` `login.cookie` `download` `podcast`。

## 4. 方法

所有请求形如 `{"jsonrpc":"2.0","id":1,"method":"search","params":{...}}`，
成功响应 `{"jsonrpc":"2.0","id":1,"result":{...}}`，
失败响应 `{"jsonrpc":"2.0","id":1,"error":{"code":1001,"message":"..."}}`。

### `handshake`（必须实现）

请求：`{"protocol":1,"app":"music"}`
返回：`{"protocol":1,"plugin":{"id":"netease","name":"网易云音乐","version":"1.4.0"},"capabilities":["search"]}`

宿主在启动后 20 秒内必须收到，否则判定启动失败。

### `search`

`{"q":"周杰伦","type":"track|album|playlist|artist","limit":30,"offset":0}`
返回 `{"items":[Track...],"total":123,"hasMore":true}`

### `track.get`

`{"id":"1234567"}` → `Track`

### `stream.resolve`

`{"id":"1234567","quality":"standard|higher|exhigh|lossless"}`
返回 `{"url":"https://...","headers":{"Referer":"..."},"format":"mp3","bitrate":320000,"expiresAt":"2026-12-13T20:00:00Z"}`

`expiresAt` 为空表示长期有效；过期后宿主会重新解析。

### `lyric.get`

`{"id":"1234567"}` → `{"lines":[{"timeMs":1230,"text":"...","translation":"...","romaji":"..."}]}`

### `playlist.list`

无参数 → `{"items":[Playlist...]}`

### `playlist.get`

`{"id":"7051234567","limit":200,"offset":0}` → `{"items":[Track...],"total":66,"hasMore":false}`

### `recommend.daily`

无参数 → `{"items":[Track...]}`

### `recommend.fm`

无参数 → `{"items":[Track...]}`（一次给一首或多首都可）

### `auth.state`

无参数 → `{"loggedIn":true,"userId":"495691767","nickname":"...","avatarUrl":"...","vip":true}`

### `auth.qr.create` / `auth.qr.poll`

`create` → `{"key":"abc","qrContent":"https://...","expiresInMs":180000}`
`poll {"key":"abc"}` → `{"status":"waiting|scanned|authorized|expired","account":{...}}`

### `auth.logout` / `shutdown`

无参数，返回 `{}` 即可。

### 事件（插件 → 宿主）

`{"jsonrpc":"2.0","method":"event","params":{"type":"auth.changed","loggedIn":true}}`

宿主目前只记日志，后续会用于自动刷新界面。

## 5. 数据模型

### Track

```json
{
  "id": "1234567",
  "title": "晴天",
  "artists": [{"name": "周杰伦"}],
  "album": "叶惠美",
  "albumId": "18875",
  "durationMs": 269000,
  "coverUrl": "https://...",
  "fee": 0,
  "available": true,
  "extra": {}
}
```

`id` 只需在**本插件内**唯一，宿主会自动加前缀（`netease:1234567`）。`extra` 原样透传，用来放插件私有字段。

### Playlist

```json
{"id":"7051234567","name":"我喜欢的音乐","coverUrl":"https://...","trackCount":320,"creator":"漓凪Rinagi","special":true}
```

`special: true` 表示系统歌单，界面不提供改名/删除。

## 6. 错误码

| 码 | 含义 | 宿主行为 |
| --- | --- | --- |
| `-32601` | 方法未实现 | 记日志，界面提示"该源不支持" |
| `-32602` | 参数错误 | 记日志 |
| `1001` | 未登录 | 引导登录 |
| `1002` | 不支持此能力 | 隐藏入口 |
| `1003` | 被限流 | 提示稍后重试 |
| `1004` | 上游接口错误 | 提示并记录原始 message |

## 7. 最小实现

```dart
// bin/main.dart（Dart 版骨架）
import 'dart:convert';
import 'dart:io';

void main() {
  stdin.transform(utf8.decoder).transform(const LineSplitter()).listen((line) {
    final req = jsonDecode(line) as Map<String, dynamic>;
    final id = req['id'];
    final method = req['method'] as String? ?? '';
    Object? result;
    switch (method) {
      case 'handshake':
        result = {
          'protocol': 1,
          'plugin': {'id': 'demo', 'name': '示例源', 'version': '0.1.0'},
          'capabilities': ['search'],
        };
      case 'search':
        result = {'items': [], 'total': 0, 'hasMore': false};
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

编译：`dart compile exe bin/main.dart -o demo.exe`，把 `demo.exe` 与 `manifest.json` 放进 `plugins\demo\`。

## 8. 安全

插件以**当前用户权限**运行，可以读写文件、访问网络。宿主不提供沙箱，只做三件事：启动前校验 `manifest`、`protocol` 主版本必须匹配、崩溃后不自动反复重启（连续 3 次失败即标记为 `failed`）。**装插件前请自己看源码**，这与 VS Code 扩展的信任模型一致。
