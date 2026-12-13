# 音乐（cloud_player）

基于 **Flutter** 的网易云音乐第三方播放器（第一期：网易云模块）。
界面采用 **Material 3 Expressive**（MD3）风格（参考 m3e-canvas），功能与架构参考 **SPlayer-Next** 和 **bujuan**。

## 文件夹结构

```
C:\Users\Admin\Downloads\
├── cloud_player\            # 本项目（一个项目一个文件夹）
│   ├── 程序\                # 已编译的 Windows 版，双击 cloud_player.exe 运行
│   ├── 源码\                # Flutter 工程（多平台出包都从这里出）
│   ├── 音乐-win64.zip       # 程序打包版（分发用）
│   ├── 源码-完整工程.zip     # 源码打包版
│   └── README.md
└── 开发工具\flutter_sdk\     # Flutter SDK + MinGit + VS Build Tools 安装器
```

## 功能

| 模块 | 说明 |
| --- | --- |
| 账号登录 | 扫码登录（推荐，过期自动换码）、手机号 + 密码登录；登录态本地持久化，重启免登录 |
| 歌单 | 我的歌单（含"我喜欢的音乐"与收藏歌单）、歌单详情、推荐歌单 |
| 每日推荐 | 每日推荐歌曲 + 一键"播放全部"，支持下拉刷新 |
| 搜索 | 按歌名 / 歌手搜索，点击直接播放 |
| 播放 | 在线播放、上下曲、拖动进度、顺序 / 单曲循环 / 随机、无版权曲目自动跳过 |
| 歌词 | LRC 歌词逐行显示 |
| 定时暂停 | 参考网易云"定时关闭"：15/30/45/60/90 分钟、自定义 5–180 分钟、播完当前歌曲后停止 |
| 睡眠自动暂停 | 检测鼠标 / 键盘无输入时长（Windows 系统级），超过阈值（10–60 分钟可调）自动暂停 |
| 界面 | Material 3 Expressive：色彩角色、大圆角 / 胶囊造型、强调动效曲线、渐变主视觉 |

## 源码结构（`cloud_player\src`）

```
lib/
├── main.dart                     # 入口、路由（登录态）
└── src/
    ├── netease/
    │   ├── weapi.dart            # weapi 加密（AES-CBC ×2 + RSA）
    │   └── ncm_api.dart          # 接口封装：登录/歌单/每日推荐/播放地址/歌词/搜索
    ├── models/models.dart        # Song / Playlist / UserProfile
    ├── state/                    # 登录 / 播放 / 定时睡眠 控制器
    ├── services/idle_detector.dart  # 空闲检测（Windows FFI）
    ├── utils/lrc_parser.dart     # LRC 歌词解析
    └── ui/                       # 页面（theme.dart 为 MD3 主题）
```

## 构建与运行

> 工具链已装在 `C:\Users\Admin\Downloads\开发工具\flutter_sdk`（Flutter 3.50.2 + MinGit）。

```powershell
$env:PATH = "C:\Users\Admin\Downloads\开发工具\flutter_sdk\mingit\cmd;C:\Users\Admin\Downloads\开发工具\flutter_sdk\flutter\bin;$env:PATH"
$env:PUB_HOSTED_URL = "https://pub.flutter-io.cn"                  # 国内镜像
$env:FLUTTER_STORAGE_BASE_URL = "https://storage.flutter-io.cn"

cd C:\Users\Admin\Downloads\cloud_player\src
flutter pub get
flutter run -d windows          # 运行
```

注意：Windows 构建需要**管理员权限**运行终端（插件符号链接），或在系统设置里开启"开发者模式"。

## 多平台出包

工程已生成 windows / android / ios / macos / linux 全部平台脚手架，出包命令：

| 平台 | 命令 | 额外环境要求 |
| --- | --- | --- |
| Windows | `flutter build windows --release` | VS Build Tools（已装）+ 管理员终端 |
| Android | `flutter build apk --release` | Android SDK + JDK（未装，需另装） |
| macOS | `flutter build macos --release` | 需在 macOS 电脑上执行 + Xcode |
| iOS | `flutter build ios --release` | 需在 macOS 电脑上执行 + Xcode |
| Linux | `flutter build linux --release` | Linux 桌面环境 + GTK 开发库 |

产物路径：`build\<平台>\`（Windows 在 `build\windows\x64\runner\Release\`）。

## 使用说明

1. 启动后用网易云音乐 **App 扫码登录**（推荐；二维码过期会自动刷新），
   或手机号 + 密码登录（受风控时改用扫码）。
2. 主页三个标签：**发现**（每日推荐 / 推荐歌单）、**歌单**、**搜索**。
3. 点歌即播；底部迷你播放条 → 点击进全屏播放页。
4. **定时暂停**：播放页右侧定时按钮（顶栏也有入口）→ 倒计时 / 自定义 /
   播完当前歌曲 / **睡眠自动暂停**（无操作 N 分钟自动暂停，N 可调）。

## 说明与限制

- 网易云接口为 Web（weapi）接口的个人学习实现，仅供学习研究；
  歌曲能否播放取决于账号版权 / 会员状态，无版权曲目自动跳过。
- 每日推荐需登录后使用；播放地址每次播放实时获取。
- 睡眠自动暂停在 Windows 基于真实系统输入空闲时间；其他平台退化为应用内无操作计时。

## 参考项目

- [SPlayer-Next](https://github.com/SPlayer-Dev/SPlayer-Next) — 跨平台桌面音乐播放器（功能设计参照）
- [bujuan](https://github.com/2697a/bujuan) — Flutter 三方网易云播放器（登录 / 接口 / 架构参照）
- [m3e-canvas](https://github.com/lnkiai/m3e-canvas) — Material 3 Expressive 设计画布（界面风格参照）
