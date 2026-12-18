# 音乐 · Music

**本地优先的跨平台音乐播放器**：本地曲库是主体，在线流媒体是可插拔的扩展，而不是反过来。

基于 **Flutter**（Dart 负责界面与业务逻辑）与 **Rust**（加密核心与系统集成）构建，两者以 FFI 直连；音频播放走 **media_kit / libmpv**，在线插件运行在 **QuickJS** 上；界面采用 **Material 3 Expressive** 设计语言与**莫奈取色**（按封面生成主题色）。目标是把"本地音乐管理"这件事做扎实——扫描、标签、封面、歌词、批量整理、托盘常驻、系统媒体卡——再把在线源当成可替换的能力接进来。支持 **Windows** 与 **Android（arm64）**。

> [!IMPORTANT]
> ### 免责与分发来源声明
>
> 1. **零中转服务器**：本应用是**纯客户端工具**，本项目**不设立、不运营、不持有任何用于存储、托管或分发音乐内容、歌词、封面或播放流的服务器**。
> 2. **数据源直连**：应用内展示的所有在线曲目信息、封面、歌词与音频流，**全部在运行时由用户自有账号直接向对应的在线源（当前为网易云音乐）请求**；登录态只保存在用户本机。
> 3. **原包与安全**：仓库**不含、也不分发**任何官方私有组件或音乐内容；客户端不对在线源返回的内容做二次打包、注入或篡改。
> 4. **版权与合规**：所有音乐、封面、歌词、商标的版权均归各自权利人所有。用户需自行判断使用场景的合法性，并遵守在线源的服务条款与版权规范。本项目与网易云音乐官方无任何隶属关系。

## 目录

- [音乐 · Music](#音乐--music)
  - [目录](#目录)
  - [特性概览](#特性概览)
  - [支持的在线源](#支持的在线源)
  - [插件系统](#插件系统)
    - [插件协议](#插件协议)
    - [安装与管理插件](#安装与管理插件)
    - [数据目录](#数据目录)
  - [下载与安装](#下载与安装)
    - [关于发布者与代码签名](#关于发布者与代码签名)
  - [更新日志与版本通道](#更新日志与版本通道)
  - [编译与开发](#编译与开发)
    - [环境要求](#环境要求)
    - [常用命令](#常用命令)
    - [源码结构](#源码结构)
  - [运行要求](#运行要求)
  - [开源引用](#开源引用)
  - [免责声明](#免责声明)
  - [开源许可](#开源许可)

## 特性概览

- **本地曲库为主体**：递归扫描音乐目录，读取 ID3 / FLAC / Vorbis 标签，提取内嵌封面，优先读取同目录 `.lrc`；按歌曲 / 专辑 / 艺人聚合浏览，支持缺失曲目检测与重新定位。
- **本地搜索与批量操作**：高级搜索语法（字段限定）与搜索历史；曲库批量多选，可「加入队列」「下一首播放」「加入歌单…」。
- **歌单管理**：本地歌单的新建 / 重命名 / 删除 / 排序 / 加入其他歌单 / 移除 / 自定义封面，均支持撤销；「添加到歌单」为单页入口，可直接选已有歌单或右上角新建。
- **在线源完全插件化**：内置 QuickJS 运行时，单文件 JavaScript 脚本即插件，Windows 与 Android 共用同一份脚本；插件页支持从 `.js` 文件或网址安装、禁用 / 启用、卸载（可选清理数据）、热更新与检查更新；每个就绪插件在主导航中独占一个入口。
- **官方网易云音乐插件**：扫码 / 手机号 + 密码 / 短信登录；歌单、每日推荐、私人 FM、排行榜、搜索、播客与听书、关注、专辑与艺人详情、评论查看；逐字歌词 / 翻译 / 罗马音；128K / 192K / 320K / 无损音质切换。
- **播放体验**：播放队列、随机 / 单曲循环 / 列表循环、倍速、A-B 复读、均衡器、音量记忆、智能过渡（预加载下一首无缝切歌）与淡入淡出（两者互斥）、定时关闭（预设 / 自定义分钟 / 播完当前曲）、听歌打卡、下载管理与下载任务（`.part` 原子落盘）。
- **曲目标签**：按网易云式小圆角 badge 展示 `原曲`、`VIP`、`SQ`、`Hi-Res`、`独家`、`付费`、`翻唱`，每行最多 3 个；接入播放页（手机 / PC 标题）、播放队列与歌单详情列表。
- **Material 3 Expressive 与莫奈取色**：按封面生成 Material 3 主题色，亮 / 暗双主题；手机竖屏与桌面宽屏自适应播放页；统一的黑胶品牌标识（应用内 BrandMark、应用图标、Android 通知栏小图标三处同构）。
- **Windows 桌面集成**：系统媒体卡（SMTC）、全局媒体键、托盘常驻与关闭到托盘、单实例（第二次启动唤起窗口并转交音频文件）、桌面悬浮歌词（置顶、可拖动、悬停显示设置）、音频文件关联与默认播放器（`.mp3 .flac .wav .m4a .aac .ogg .opus .wma`）、键盘快捷键、媒体会话诊断页。
- **Android 系统集成**：媒体会话 / 通知 / 前台服务、SAF 目录授权（`.js` 文件与音乐目录）、系统悬浮歌词（逐行卡拉 OK 高亮、可拖动）、「允许与其他应用同时播放」（音频焦点策略）。
- **自动更新**：应用内「设置 → 关于与更新」经 GitHub Releases API 检查新版本，下载后按 `SHA256SUMS.txt` 校验再静默覆盖安装；启动 10 秒后静默检查一次，同一版本只提示一次。

## 支持的在线源

| 在线源 | 标识 | 搜索 / 详情 | 登录 | 歌单 | 每日推荐 / 私人 FM | 排行榜 | 播客 / 听书 | 歌词 | 评论 | 音质 |
|---|---|---|---|---|---|---|---|---|---|---|
| **网易云音乐**（官方插件） | `netease` | ✅ | ✅ 扫码 / 手机号 / 短信 | ✅ | ✅ | ✅ | ✅ | ✅ 逐字 / 翻译 / 罗马音 | ✅（只读） | ✅ 128K / 192K / 320K / 无损 |

说明：

- 在线能力完全由插件提供，宿主不内置任何在线源。官方插件在应用内插件页安装 / 更新，也可在 [Releases](https://github.com/ciaotanjiajun/music-plugins/releases) 下载 `netease.js` 后手动导入。
- 官方插件源码独立存放在 [`ciaotanjiajun/music-plugins`](https://github.com/ciaotanjiajun/music-plugins) 仓库的 `plugins/netease/plugin.js`（当前版本 `2026.12.18.10`）；push 后由 CI 读取 `@version` 自动发布 `netease-v<版本>` Release 与 `netease.js`。
- 插件在头部 `@capabilities` 声明自己的能力：`search, track, stream, lyric, playlist, recommend, podcast, auth, comment, artist, album, chart, user`。
- 评论为只读（查看热门 / 最新评论），暂不支持发布评论。
- 歌曲能否播放取决于账号版权 / 会员状态；无版权或解析不到播放地址的曲目会自动跳过，取流按用户音质设置逐级降级。
- 逐字歌词 / 翻译 / 罗马音与音质档位取决于在线源返回的数据。

## 插件系统

### 插件协议

插件是单文件 JavaScript 脚本：

- 头部 JSDoc 声明 `@id` / `@name` / `@version` / `@description` / `@author` / `@capabilities` / `@updateUrl`；
- 导出 `module.exports = { dispatch(method, params) }`，覆盖握手 `handshake`、搜索 `search.tracks`、取流 `stream.resolve`、歌词 `lyric.get`、歌单 / 推荐 / 播客 / 评论 / 榜单 / 账号等协议方法；
- 联网统一经宿主提供的 `musicHost.request`，不依赖 exe 子进程或 zip 包装，也没有原生扩展。

完整协议与宿主 API 见 [`docs/PLUGIN_PROTOCOL.md`](docs/PLUGIN_PROTOCOL.md)。

### 安装与管理插件

- 应用内插件页右上角「＋」：安装官方网易云插件、从 `.js` 文件导入（Android 走 SAF）、从网址安装；
- 插件页支持禁用 / 启用、卸载、热更新与检查更新；
- 每个源独占 `<数据根>/plugins/<id>/` 文件夹（`plugin.js` / `manifest.json` / `state.json`），Windows 与 Android 完全同构；
- 更新保留 `state.json`（登录态与插件数据）；卸载默认保留同目录状态，勾选清理数据才删除整个源目录；
- 每个就绪插件在主导航（底部导航栏 / 侧栏 / 导航 rail）中独占一个一级入口，内部按能力生成「发现 / 歌单 / 播客 / 搜索」等页签；无插件时只有本地曲库与设置。

### 数据目录

- Windows：`%LOCALAPPDATA%\音乐\`（`music.json` 配置与登录态、`logs\` 日志、`_migrated\` 迁移归档、`update\` 更新缓存）
- Android：`/data/user/0/com.example.cloud_player/files/音乐/`
- 全机唯一数据文件夹，与 exe 元信息（CompanyName / ProductName）、安装位置、安装包版本全部解耦；从旧版本升级会自动归并历史配置
- 插件数据位于 `<数据根>/plugins/<id>/`，在线源的登录态由各自插件保存

## 下载与安装

到 [Releases](https://github.com/ciaotanjiajun/music/releases) 取最新版本：

| 资产 | 说明 |
| --- | --- |
| `music-setup-<version>.exe` | Windows 安装版（推荐）：Inno Setup 安装包，自动创建快捷方式、文件关联与默认播放器 ProgId |
| `music-win64-<version>.zip` | Windows 便携版：解压即用 |
| `music-android-<version>-arm64.apk` | Android arm64-v8a 安装包 |
| `SHA256SUMS.txt` | 各资产 SHA-256 校验和，应用内自动更新用它验证完整性 |
| `CloudPlayer.cer` | 2026-12-13 生成的早期自签证书文件（历史保留，未用于 exe 签名） |

- Windows 安装包支持静默安装（`/VERYSILENT /SUPPRESSMSGBOXES /NORESTART`）；应用内自动更新以 `/SILENT /CLOSEAPPLICATIONS` 覆盖安装。
- 便携版与安装版可执行文件相同（`music.exe` + `music_core.dll` + QuickJS 插件 DLL + `data/`）。

### 关于发布者与代码签名

- **Windows**：安装包与 `music.exe` 的版本信息中，发布者（AppPublisher / CompanyName）为 `Rinagi`，版权为 `Copyright (C) 2026 Rinagi`。当前未购买商业 Authenticode 代码签名证书，安装包与 exe 均为未签名（NotSigned）状态——首次运行时 SmartScreen 会提示"Windows 已保护你的电脑"，点「更多信息 → 仍要运行」即可。
- **Android**：release 构建使用正式 release keystore 签名（PKCS12，alias `music`，APK Signature Scheme v2），不使用 debug 签名兜底；`key.properties` 缺失时构建直接失败。证书主体：`CN=Rinagi, OU=Rinagi, O=Rinagi, L=Zhongshan, ST=Guangdong, C=CN`。
- 2026-12-18 之前的历史版本曾使用 debug 签名或旧 `CN=Music` 证书签名，与当前证书不一致：已安装旧版的设备需**先卸载再安装**当前版本，之后即可直接覆盖升级。
- 签名密钥、口令与 `key.properties` 备份在私有仓库 `ciaotanjiajun/music-secrets`，不随公开仓库分发。

## 更新日志与版本通道

各版本的详细更新说明见 GitHub [Releases](https://github.com/ciaotanjiajun/music/releases)，tag 即版本号。

- **正式版**：版本号只有日期 `YYYY.MM.DD`（Release tag `vYYYY.MM.DD`，非 prerelease）。
- **debug 版**：版本号在日期后加 `.1`（`YYYY.MM.DD.1`，Release tag `vYYYY.MM.DD.1`，prerelease）。
- 关于页副标题直接标明当前通道，例如「版本 2026.12.18（正式版）」。
- Android versionCode = `YYYYMMDD × 10 + (debug ? 1 : 0)`：正式版 `202612180`，同日 debug 版 `202612181`，保证升级序号单调。
- 更新检查按通道筛选：正式版只认 `vYYYY.MM.DD`；debug 版同时认日期 tag 与 `.1` 预发布 tag；旧的四段序号 tag（`vYYYY.MM.DD.N`）不再视为可更新版本。
- 升版使用 `_setup\set_version.ps1 -Channel release|debug [-Date yyyy.MM.dd]`，一条命令同步六处版本源（`pubspec.yaml`、`app_version.dart`、`setup.iss`、`apply_exe_meta.ps1`、`do_aot.bat`、`build-windows.yml`）。

## 编译与开发

### 环境要求

- **Flutter** 3.50+（Dart 3.0+）
- **Rust** 1.80+（`cargo`）
- **Windows**：Visual Studio Build Tools（C++ 工作负载）；无 VS 环境时见 `_setup\` 的 lld-link 绕行链路
- **Android**：Android SDK（compileSdk 36，minSdk 24）+ JDK 17（`JAVA_HOME`），并按 `src\android\key.properties.example` 填好 release keystore 配置

### 常用命令

#### Windows 端

```powershell
# 1. Rust 核心（输出 music_core.dll / libmusic_core.so / libmusic_core.dylib）
cd src\rust
cargo build --release

# 2. 应用
cd ..
flutter pub get
flutter build windows --release   # 产物在 build\windows\x64\runner\Release\
```

把 Rust 动态库 `music_core.dll` 放到 exe 同目录即可。

> 本仓库的 Windows 打包脚本（`_setup\`）针对**无 VS 环境**做了特殊处理：用 lld-link + 合成导入库直接链接 Rust cdylib（`build_rust.ps1` / `do_aot.bat`），再用 rcedit 回写 exe 资源（`apply_exe_meta.ps1`），ISCC 编译安装包（`setup.iss`）。有完整 VS 工具链时不必使用这套绕行方案。

#### Android 端

```powershell
# release APK（arm64-v8a）；需 JAVA_HOME（JDK 17）与 src\android\key.properties 就位
flutter build apk --release --target-platform android-arm64 --no-pub
# 产物：build\app\outputs\flutter-apk\app-release.apk
```

#### 自检

```bash
flutter analyze --no-pub lib test
flutter test --no-pub
dart run tool/verify_update_order.dart
flutter test --no-pub tool/verify_plugin_release.dart
```

- `.github\workflows\build-windows.yml` 提供 `workflow_dispatch` 的 Windows 构建（Rust DLL → Flutter Windows Release → rcedit → 冒烟 → 便携 zip artifact）。

### 源码结构

```
src/lib/            Dart 层：UI、状态、插件宿主 / QuickJS 运行时、Rust FFI 绑定
src/rust/           Rust 核心：weapi 加密、悬浮歌词窗口、托盘 / 单实例、SMTC 媒体卡、系统字体
src/android|windows|linux|macos|ios/    平台壳与原生插件（Kotlin / C++）
src/test/           widget / golden / 协议与工具自检
src/tool/           纯 Dart 自检与端到端脚本
docs/PLUGIN_PROTOCOL.md   插件协议与宿主 API
_setup/             构建、图标、签名、打包脚本
.github/workflows/  Windows CI
```

## 运行要求

| 平台 | 最低要求 | 推荐配置 |
| --- | --- | --- |
| **Windows** | Windows 10 x64 | Windows 10 / 11 x64 |
| **Android** | Android 7.0 (API 24) 以上，arm64-v8a | Android 12+ |
| **Linux** | 🚧 平台骨架就绪，未出包（计划：MPRIS + StatusNotifier） | — |
| **macOS** | 🚧 平台骨架就绪，未出包（计划：MPNowPlayingInfoCenter + NSStatusItem） | — |

Flutter 只解决 UI 与业务逻辑的跨平台；单实例、托盘、媒体键、悬浮歌词这类能力必须逐平台实现，因此上表按「系统集成是否可用」而非「能不能编译」标注。

## 开源引用

- [Flutter](https://flutter.dev) - Google 推出的跨平台 UI 框架
- [Rust](https://www.rust-lang.org) - 系统级语言，负责 weapi 加密与 Windows 系统集成核心
- [media_kit](https://github.com/media-kit/media-kit) / libmpv - 跨平台音视频播放内核
- [just_audio](https://github.com/ryanheise/just_audio) - 移动端音频播放抽象（Windows 经 `just_audio_media_kit` 落到 libmpv）
- [quickjs_engine](https://pub.dev/packages/quickjs_engine) / QuickJS - JavaScript 插件运行时（Windows 与 Android 同构）
- [pointycastle](https://pub.dev/packages/pointycastle) - 纯 Dart 密码学库（weapi 加密）
- [qr_flutter](https://pub.dev/packages/qr_flutter) - 登录二维码渲染
- [provider](https://pub.dev/packages/provider) - 状态管理
- [windows](https://crates.io/crates/windows) crate - WinRT SMTC 媒体卡与 Win32 窗口集成
- [SPlayer-Next](https://github.com/SPlayer-Dev/SPlayer-Next) - 交互与视觉参考
- [bujuan](https://github.com/2697a/bujuan) - Flutter 第三方网易云播放器（登录 / 接口 / 架构参考）
- [m3e-canvas](https://github.com/lnkiai/m3e-canvas) - Material 3 Expressive 设计画布参考
- MusicFree / 落雪音乐 - JavaScript 插件协议风格参考

## 免责声明

1. **用途限制**：本项目仅供技术研究学习及交流使用，严禁用于任何商业用途或非法牟利行为。
2. **商标与版权**：文中提及的 网易云音乐 等商标及产品名称，其商标权与著作权均归其合法所有者所有。
3. **第三方客户端**：本项目与网易云音乐官方无任何隶属关系；在线接口为个人学习实现，歌曲能否播放取决于账号版权 / 会员状态。

## 开源许可

本项目基于 [GPL-3.0](LICENSE) 许可证开源。Copyright (c) 2026 Rinagi.