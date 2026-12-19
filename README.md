# 音乐 · Music

**跨平台音乐播放器**：支持插件扩展，**Android 与 Windows 双端同等支持**，内置本地曲库、歌单与完整播放能力。

基于 **Flutter**（Dart 负责界面与业务逻辑）与 **Rust**（加密核心与系统集成）构建，两者以 FFI 直连；音频播放走 **media_kit / libmpv**，插件运行在 **QuickJS** 上；界面采用 **Material 3 Expressive** 设计语言与**莫奈取色**（按封面生成主题色）。宿主本身零内置在线接口，通过可安装的 JavaScript 插件扩展网易云等音乐服务，支持搜索、推荐、歌单、登录、评论、歌词、下载与播放；同时内置本地扫描、标签、封面、均衡器、托盘常驻、系统媒体卡与悬浮歌词。支持 **Android（arm64）** 与 **Windows**，手机与桌面共用同一套业务与插件生态。

> [!IMPORTANT]
> ### 免责与分发来源声明
>
> 1. **零中转服务器**：本应用是**纯客户端工具**，本项目**不设立、不运营、不持有任何用于存储、托管或分发音乐内容、歌词、封面或播放流的服务器**。
> 2. **在线能力与数据来源分离**：宿主本身**不含任何在线源、不内置任何在线接口**。所有在线能力均由用户自行安装的第三方 JavaScript 插件提供；在线内容与数据由对应插件在运行时直接向各在线源请求，**数据来源、账号授权与合规声明由各插件自行负责并向用户说明**。
> 3. **原包与安全**：仓库**不含、也不分发**任何官方私有组件或音乐内容；宿主不对插件返回的内容做二次打包、注入或篡改。
> 4. **版权与合规**：所有音乐、封面、歌词、商标的版权均归各自权利人所有。用户需自行判断使用场景的合法性，并遵守所使用在线源的服务条款与版权规范。

## 目录

- [音乐 · Music](#音乐--music)
  - [目录](#目录)
  - [特性概览](#特性概览)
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

- **插件扩展**：内置 QuickJS 运行时，单文件 JavaScript 脚本即插件，Android 与 Windows 共用同一份脚本；插件页支持从 `.js` 文件或网址安装、禁用 / 启用、卸载（可选清理数据）、热更新与检查更新；每个就绪插件在主导航中独占一个入口。官方网易云插件独立维护在 [`ciaotanjiajun/music-plugin-netease`](https://github.com/ciaotanjiajun/music-plugin-netease)，提供搜索、取流、歌词、歌单、推荐、播客、评论、歌手 / 专辑 / 榜单与账号登录等完整能力（数据来源声明见该仓库 README）。
- **登录与账号**：支持扫码、手机验证码、密码与 Cookie（填写 `MUSIC_U`，也可粘贴整串 Cookie）登录；账号态由插件持久化保存。
- **歌单与收藏**：在线歌单查看 / 订阅 / 新建 / 编辑 / 排序 / 增删曲目，喜欢歌曲、收藏歌单与每日推荐；本地歌单同样支持新建 / 重命名 / 删除 / 排序 / 加入其他歌单 / 移除 / 自定义封面，并支持撤销；「添加到歌单」为单页入口，可直接选已有歌单或右上角新建。
- **播放体验**：播放队列、随机 / 单曲循环 / 列表循环、倍速、A-B 复读、均衡器、音量记忆、智能过渡（预加载下一首无缝切歌）与淡入淡出（两者互斥）、定时关闭（预设 / 自定义分钟 / 播完当前曲 / 智能关闭：Android 按睡眠声音动态调整定时，桌面按无操作时长判定）、听歌打卡、下载管理与下载任务（`.part` 原子落盘）。
- **双端支持**：Android 与 Windows 使用同一套适配手机的 Material 3 Expressive 界面与响应式布局；手机竖屏与桌面宽屏各有自适应的播放页、播放队列、评论面板、发现页歌单网格与底部导航（桌面为侧栏 / 导航 rail）。
- **本地曲库**：递归扫描音乐目录，读取 ID3 / FLAC / Vorbis 标签，提取内嵌封面，读取同目录 `.lrc`；按歌曲 / 专辑 / 艺人聚合浏览，支持缺失曲目检测与重新定位；高级搜索语法（字段限定）与搜索历史，曲库批量多选，可「加入队列」「下一首播放」「加入歌单…」。
- **曲目标签**：以小圆角 badge 展示 `原曲`、`VIP`、`SQ`、`Hi-Res`、`独家`、`付费`、`翻唱`（由插件在曲目元数据中输出），每行最多 3 个；接入播放页（手机 / PC 标题）、播放队列与歌单详情列表。
- **Material 3 Expressive 与莫奈取色**：按封面生成 Material 3 主题色，亮 / 暗双主题；统一的黑胶品牌标识（应用内 BrandMark、应用图标、Android 通知栏小图标三处同构）。
- **Windows 系统集成**：系统媒体卡（SMTC）、全局媒体键、托盘常驻与关闭到托盘、单实例（第二次启动唤起窗口并转交音频文件）、桌面悬浮歌词（置顶、可拖动、悬停显示设置）、音频文件关联与默认播放器（`.mp3 .flac .wav .m4a .aac .ogg .opus .wma`）、键盘快捷键、媒体会话诊断页。
- **Android 系统集成**：媒体会话 / 通知 / 前台服务、SAF 目录授权（`.js` 文件与音乐目录）、系统悬浮歌词（逐行卡拉 OK 高亮、可拖动）、「允许与其他应用同时播放」（音频焦点策略）、睡眠声音监测（智能关闭）。
- **双通道更新（应用与插件共用）**：设置内可切换稳定版 / 测试版渠道；稳定版只接收正式 Release，测试版额外接收 Pre-release 预发布更新，应用与插件更新均遵循当前渠道。应用内「设置 → 关于与更新」经 GitHub Releases API 检查新版本，下载后按 `SHA256SUMS.txt` 校验再静默覆盖安装；启动 10 秒后静默检查一次，同一版本只提示一次。

## 插件系统

### 插件协议

插件是单文件 JavaScript 脚本：

- 头部 JSDoc 声明 `@id` / `@name` / `@version` / `@description` / `@author` / `@capabilities` / `@updateUrl`；
- 导出 `module.exports = { dispatch(method, params) }`，覆盖握手 `handshake`、搜索 `search.tracks`、取流 `stream.resolve`、歌词 `lyric.get`、歌单 / 推荐 / 播客 / 评论 / 榜单 / 账号等协议方法；
- 联网统一经宿主提供的 `musicHost.request`，不依赖 exe 子进程或 zip 包装，也没有原生扩展。

完整协议与宿主 API 见 [`docs/PLUGIN_PROTOCOL.md`](docs/PLUGIN_PROTOCOL.md)。在线源、数据来源与免责声明属于各插件自己的 README（官方插件见 [`ciaotanjiajun/music-plugin-netease`](https://github.com/ciaotanjiajun/music-plugin-netease)），宿主文档不做展开。

### 安装与管理插件

- 应用内插件页右上角「＋」：从 `.js` 文件导入（Android 走 SAF）、从网址安装；官方插件可在「官方插件」卡片一键安装 / 更新（源地址指向 `ciaotanjiajun/music-plugin-netease` 的最新 Release）；
- 插件页支持禁用 / 启用、卸载、热更新与检查更新；插件更新同样遵守「设置 → 更新渠道」：稳定版只认正式 Release，测试版接收 Pre-release 预发布；
- 每个源独占 `<数据根>/plugins/<id>/` 文件夹（`plugin.js` / `manifest.json` / `state.json`），Windows 与 Android 完全同构；
- 更新保留 `state.json`（登录态与插件数据）；卸载默认保留同目录状态，勾选清理数据才删除整个源目录；
- 每个就绪插件在主导航（底部导航栏 / 侧栏 / 导航 rail）中独占一个一级入口，内部按能力生成页签；无插件时只有本地曲库与设置。

### 数据目录

- Windows：`%LOCALAPPDATA%\音乐\`（`music.json` 配置与登录态、`logs\` 日志、`_migrated\` 迁移归档、`update\` 更新缓存）
- Android：`/data/user/0/com.rinagi.music/files/音乐/`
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

- Windows 安装包支持静默安装（`/VERYSILENT /SUPPRESSMSGBOXES /NORESTART`）；应用内自动更新以 `/SILENT /CLOSEAPPLICATIONS` 覆盖安装。
- 便携版与安装版可执行文件相同（`music.exe` + `music_core.dll` + QuickJS 插件 DLL + `data/`）。

### 关于发布者与代码签名

- **Windows**：安装包与 `music.exe` 的版本信息中，发布者（AppPublisher / CompanyName）为 `Rinagi`，版权为 `Copyright (C) 2026 Rinagi`。当前未购买商业 Authenticode 代码签名证书，安装包与 exe 均为未签名（NotSigned）状态——首次运行时 SmartScreen 会提示"Windows 已保护你的电脑"，点「更多信息 → 仍要运行」即可。
- **Android**：release 构建使用正式 release keystore 签名（PKCS12，alias `music`，APK Signature Scheme v2），不使用 debug 签名兜底；`key.properties` 缺失时构建直接失败。证书主体：`CN=Rinagi, OU=Rinagi, O=Rinagi, L=Zhongshan, ST=Guangdong, C=CN`。
- 2026-12-18 之前的历史版本曾使用 debug 签名或旧 `CN=Music` 证书签名，与当前证书不一致：已安装旧版的设备需**先卸载再安装**当前版本，之后即可直接覆盖升级。
- 签名密钥、口令与 `key.properties` 备份在私有仓库 `ciaotanjiajun/music-secrets`，不随公开仓库分发。

## 更新日志与版本通道

各版本的详细更新说明见 GitHub [Releases](https://github.com/ciaotanjiajun/music/releases)，tag 即版本号。发布按稳定版 / 测试版分开：**正式版发普通 Release（Latest），测试版发 Pre-release**。

- **正式版（稳定版渠道）**：版本号只有日期 `YYYY.MM.DD`（tag `vYYYY.MM.DD`），发布为普通 GitHub Release（非 prerelease，附安装包等资产，作为 Latest）；稳定版渠道的应用与插件更新只认正式 Release。
- **测试版（debug）**：版本号在日期后加 `.N`（`YYYY.MM.DD.N`，tag `vYYYY.MM.DD.N`，N = 当天第几版，如 `.1` `.2`），发布为 **Pre-release**（`prerelease=true`，同样附构建资产，Releases 页带 Pre-release 标记，不影响 Latest）；测试版渠道的应用与插件更新会额外接收 Pre-release。
- 关于页副标题直接标明当前通道，例如「版本 2026.12.19（正式版）」；「设置 → 更新渠道」可切换稳定版 / 测试版，应用与插件共用该设置。
- Android versionCode = `YYYYMMDD × 100 + (debug ? N : 0)`：正式版 `2026121900`，同日测试版 `.1` = `2026121901`、`.10` = `2026121910`，两位序号也不与次日版本相撞，保证升级序号单调。
- 更新检查只读取 GitHub Releases：稳定版渠道只认非 prerelease 的正式版；测试版渠道额外接收 Pre-release（含当天叠加的 `.N` 预发布）；正式版渠道忽略带 `.N` 的测试版 tag。
- 升版使用 `_setup\set_version.ps1 -Channel release|debug [-Date yyyy.MM.dd] [-Pre N]`，一条命令同步六处版本源（`pubspec.yaml`、`app_version.dart`、`setup.iss`、`apply_exe_meta.ps1`、`do_aot.bat`、`build-windows.yml`）。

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
dart run tool/verify_plugin_release.dart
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
- [bujuan](https://github.com/2697a/bujuan) - Flutter 音乐播放器（接口 / 架构参考）
- [m3e-canvas](https://github.com/lnkiai/m3e-canvas) - Material 3 Expressive 设计画布参考
- MusicFree / 落雪音乐 - JavaScript 插件协议风格参考

## 免责声明

1. **用途限制**：本项目仅供技术研究学习及交流使用，严禁用于任何商业用途或非法牟利行为。
2. **商标与版权**：文中提及的第三方产品、服务名称及商标，其商标权与著作权均归其合法所有者所有。
3. **第三方插件**：本项目与任何在线音乐服务官方均无隶属关系。在线源插件由各自作者独立维护，其数据来源、接口实现与使用后果由插件及使用者自行承担；宿主只提供插件运行时与通用协议。

## 开源许可

本项目基于 [GPL-3.0](LICENSE) 许可证开源。Copyright (c) 2026 Rinagi.