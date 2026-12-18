# 音乐 · music

**本地优先的桌面音乐管理器**：本地曲库是主体，在线流媒体是可插拔的扩展，而不是反过来。

Flutter 做界面，Rust 做音频与系统集成，两者用 FFI 直连。目标是把"本地音乐管理"这件事做扎实——扫描、标签、封面、歌词、批量整理、托盘常驻、系统媒体卡——再把在线源当成可替换的能力接进来。

> 第三方客户端，与网易云音乐官方无任何隶属关系。仓库不含、也不分发任何官方私有组件或音乐内容；在线内容仅由用户自有账号在运行时获取。

## 平台

| 平台 | 状态 | 系统集成 |
| --- | --- | --- |
| Windows 10/11 x64 | ✅ 已发布 | 单实例、托盘、SMTC 媒体卡与硬件媒体键、悬浮歌词、音频文件关联 |
| Linux x64 | 🚧 代码骨架就绪，未出包 | 计划：MPRIS + StatusNotifier |
| macOS | 🚧 代码骨架就绪，未出包 | 计划：MPNowPlayingInfoCenter + NSStatusItem |
| Android arm64 | ✅ 已发布 | 媒体会话 / 通知 / 前台服务、SAF 目录授权、悬浮歌词

Flutter 只解决 UI 与业务逻辑的跨平台；单实例、托盘、媒体键、悬浮歌词这类能力必须逐平台实现，因此上表按"系统集成是否可用"而非"能不能编译"标注。

## 功能

**本地**
- 递归扫描音乐目录，读 ID3/FLAC/Vorbis 标签，提取内嵌封面，优先读同目录 `.lrc`
- 播放列表、队列、随机/单曲循环/列表循环、倍速、音量记忆
- 单曲下载落盘、下载管理

**流媒体（可安装 JavaScript 插件，内置 QuickJS 跨平台运行时）**
- 插件页「+」从 `.js` 文件或网址安装，可禁用、卸载、热更新；Windows 与 Android 共用同一份脚本
- 官方网易云插件 `netease.js`：扫码登录 / Cookie 会话持久化、歌单、每日推荐、私人 FM、排行榜、搜索、播客与听书
- 逐字歌词、翻译、罗马音
- 无损/320K/192K/128K 音质切换

**桌面**
- 全局媒体键、Windows SMTC 媒体卡（系统音量面板里显示曲目与封面）
- 托盘常驻 + 关闭到托盘、单实例（第二次启动只是把窗口提到前面，并把音频文件转给首实例播放）
- 桌面悬浮歌词（SPlayer 风格、置顶、可拖动、悬停显示设置）
- 音频文件关联：`.mp3 .flac .wav .m4a .aac .ogg .opus .wma`
- 莫奈取色（按封面生成 Material 3 主题）、亮/暗双主题

## 下载

到 [Releases](https://github.com/ciaotanjiajun/music/releases) 取：

- `music-setup-<version>.exe` — Windows 安装版（推荐），自动创建快捷方式与文件关联
- `music-win64-<version>.zip` — Windows 便携版，解压即用
- `music-android-<version>-arm64.apk` — Android arm64 安装包
- `netease.js` — 网易云音乐 JS 插件（跨平台，可在应用内插件页导入）
- `SHA256SUMS.txt` — 校验和，应用内自动更新用它验证完整性

### 关于"未知发布者"

本项目使用**自签名证书**（无商业代码签名证书），因此：

- 首次运行时 SmartScreen 会提示"Windows 已保护你的电脑"，点「更多信息 → 仍要运行」即可
- 想彻底消除该提示，可把 `CloudPlayer.cer` 导入「受信任的根证书颁发机构」与「受信任的发布者」
- 签名只用于证明"这个 exe 确实由本仓库构建、且构建后未被改动"，不代表任何商业信任背书

## 自动更新

应用内「设置 → 关于 → 检查更新」通过 GitHub Releases API 判断新版本（CalVer 四段比较），下载后校验 `SHA256SUMS.txt`，再调用安装包的 `/SILENT /CLOSEAPPLICATIONS` 覆盖安装。启动 10 秒后会静默检查一次，同一版本只提示一次。

## 从源码构建

需要 Flutter 3.50+、Rust 1.80+。Windows 上还要求 Visual Studio Build Tools（C++ 工作负载）。

```bash
# 1. Rust 核心（输出 music_core.dll / libmusic_core.so / libmusic_core.dylib）
cd src/rust && cargo build --release

# 2. 应用
cd ../
flutter pub get
flutter build windows   # 或 linux / macos / apk
```

产物在 `build/windows/x64/runner/Release/`，把 Rust 动态库放到 exe 同目录即可。

> 本仓库的 Windows 打包脚本（`_setup/`）针对**无 VS 环境**做了特殊处理：用 lld-link + 合成导入库直接链接 Rust cdylib，再用 rcedit 回写 exe 资源。有完整 VS 工具链时不必使用这套绕行方案。

## 目录结构

```
src/lib/            Dart 层：UI、状态、插件宿主 / QuickJS 运行时、Rust FFI 绑定
plugins/            独立分发的 JavaScript 插件（一个源一个文件夹：plugins/<id>/plugin.js）
src/rust/           Rust 核心：音频解码、悬浮歌词、托盘、SMTC、全局快捷键
src/windows/        Flutter Windows runner（C++）
src/linux|macos|ios|android/   平台骨架
_setup/             构建、图标、签名、打包脚本
```

## 扩展流媒体源

插件是单文件 JavaScript 脚本：头部 JSDoc 声明 `@id` / `@name` / `@version` / `@capabilities`，导出 `module.exports = { dispatch(method, params) }`，通过宿主提供的 `musicHost.request` 联网。宿主用 QuickJS 在 Windows / Android 上运行同一份脚本，不依赖 exe 子进程或 zip 包装。协议与宿主 API 见 [`docs/PLUGIN_PROTOCOL.md`](docs/PLUGIN_PROTOCOL.md)，官方插件源码独立存放在 [`ciaotanjiajun/music-plugins`](https://github.com/ciaotanjiajun/music-plugins) 仓库的 `plugins/netease/plugin.js`。安装后每个源独占 `plugins/<id>/` 文件夹（`plugin.js` / `manifest.json` / `state.json`），Windows 与 Android 完全同构。

## 数据目录

- Windows：`%LOCALAPPDATA%\音乐\`（`music.json` 配置与登录态、`logs\` 日志、`_migrated\` 迁移归档、`update\` 更新缓存）
- 全机唯一数据文件夹，与 exe 元信息解耦；从旧版本升级会自动归并历史配置

## 许可证

GPL-3.0，见 [LICENSE](LICENSE)。

## 致谢

- [Flutter](https://flutter.dev) / [Rust](https://www.rust-lang.org)
- [media_kit](https://github.com/media-kit/media-kit)（libmpv 绑定）
- SPlayer 的交互与视觉参考
