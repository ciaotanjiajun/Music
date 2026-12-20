/// 平台事实层（S2.3）：把「这台机器是什么系统、目录怎么摆、库文件叫什么」
/// 收敛成**一个可注入的纯对象**，业务代码不再直接写 `Platform.isWindows`。
///
/// 为什么值得单独一层：
/// 1. 判断「Windows 与否」的地方原本散在 8 个文件里，每个都要自己处理
///    `USERPROFILE` / `HOME` / 盘符 / `.exe`，改一处漏三处；
/// 2. 更关键的是**没法验**——非 Windows 分支在这台机器上永远跑不到。
///    把规则提成纯函数后，`tool/verify_shell.dart` 可以拿假的 OS + 假的环境变量
///    把 macOS / Linux / Android 的分支全跑一遍，不需要那台机器。
///
/// 口径：**这里只放「事实」，不放能力**。托盘、媒体会话这些「有没有」属于
/// [PlatformShell]；本类只回答「路径长什么样、库文件叫什么」。
library;

import 'dart:io';

/// 目录存在性探测：默认真的查磁盘，自检时可以注入假实现。
typedef DirExists = bool Function(String path);

/// 把 Android 公共存储的多个路径别名归一到 `/storage/emulated/0`。
///
/// `/sdcard`、`/mnt/sdcard`、`/storage/self/primary` 最终都指向同一个
/// `/storage/emulated/0` 物理目录。曲库扫描如果不先归一，会把这几个别名
/// 当成不同根目录各扫一遍，同一首歌因此出现两条记录。
String canonicalAndroidStoragePath(String raw) {
  var p = raw.trim().replaceAll('\\', '/');
  if (p.isEmpty) return p;
  p = p.replaceAll(RegExp(r'/+'), '/');
  if (p.length > 1 && p.endsWith('/')) p = p.substring(0, p.length - 1);
  const canonical = '/storage/emulated/0';
  for (final alias in const ['/sdcard', '/mnt/sdcard', '/storage/self/primary']) {
    if (p == alias) return canonical;
    if (p.startsWith('$alias/')) return '$canonical${p.substring(alias.length)}';
  }
  return p;
}

class PlatformFacts {
  const PlatformFacts({
    required this.os,
    required this.env,
    required this.pathSeparator,
    this.directoryExists,
  });

  /// 当前机器的真实事实。
  factory PlatformFacts.current() => PlatformFacts(
        os: Platform.operatingSystem,
        env: Platform.environment,
        pathSeparator: Platform.pathSeparator,
        directoryExists: (p) {
          try {
            return Directory(p).existsSync();
          } catch (_) {
            return false;
          }
        },
      );

  /// `Platform.operatingSystem` 的原值：windows / macos / linux / android / ios / fuchsia。
  final String os;

  /// 环境变量表（Windows 上大小写不敏感，见 [envValue]）。
  final Map<String, String> env;

  final String pathSeparator;

  /// 为 null 表示不探测存在性（自检用，返回全部候选）。
  final DirExists? directoryExists;

  bool get isWindows => os == 'windows';
  bool get isMacOS => os == 'macos';
  bool get isLinux => os == 'linux';
  bool get isAndroid => os == 'android';
  bool get isIOS => os == 'ios';
  bool get isMobile => isAndroid || isIOS;
  bool get isDesktop => isWindows || isMacOS || isLinux;

  /// 可执行文件后缀。拼插件入口、判断「是不是 exe」都用它，不要写字面量 `.exe`。
  String get exeSuffix => isWindows ? '.exe' : '';

  /// 原生核的库文件名。
  ///
  /// 与 `rust_core._open()` 的历史取值保持一致：Windows `music_core.dll`、
  /// Linux/Android `libmusic_core.so`、macOS/iOS `libmusic_core.dylib`。
  String get nativeLibFileName {
    if (isWindows) return 'music_core.dll';
    if (isMacOS || isIOS) return 'libmusic_core.dylib';
    return 'libmusic_core.so';
  }

  /// 读环境变量：Windows 上大小写不敏感（`LOCALAPPDATA` / `LocalAppData` 都认）。
  String? envValue(String key) {
    final direct = env[key];
    if (direct != null && direct.isNotEmpty) return direct;
    if (!isWindows) return null;
    final upper = env[key.toUpperCase()];
    if (upper != null && upper.isNotEmpty) return upper;
    final lower = key.toLowerCase();
    for (final e in env.entries) {
      if (e.key.toLowerCase() == lower && e.value.isNotEmpty) return e.value;
    }
    return null;
  }

  /// 用户主目录。Windows 上 `USERPROFILE` 缺失时退回 `HOMEDRIVE + HOMEPATH`。
  String get homeDir {
    if (isWindows) {
      final profile = envValue('USERPROFILE');
      if (profile != null) return profile;
      final drive = envValue('HOMEDRIVE') ?? '';
      final path = envValue('HOMEPATH') ?? '';
      final joined = '$drive$path';
      return joined.isEmpty ? '' : joined;
    }
    return envValue('HOME') ?? envValue('USERPROFILE') ?? '';
  }

  /// 配置/数据根目录（不含结尾分隔符）。拿不到时返回空串，由调用方兜底。
  ///
  /// - Windows：`%LOCALAPPDATA%\<folder>`，没有 LOCALAPPDATA 就 `%USERPROFILE%\AppData\Local\<folder>`
  /// - macOS：`~/Library/Application Support/<folder>`
  /// - Linux：`$XDG_DATA_HOME/<folder>`，否则 `~/.local/share/<folder>`
  /// - 移动端：空串（沙箱目录要靠 path_provider，不能猜）
  String dataRoot(String folder) {
    if (folder.isEmpty) return '';
    if (isWindows) {
      final base = envValue('LOCALAPPDATA');
      if (base != null) return _join(base, folder);
      final profile = envValue('USERPROFILE');
      if (profile != null) {
        return _join(_join(_join(profile, 'AppData'), 'Local'), folder);
      }
      return '';
    }
    if (isMacOS) {
      final home = homeDir;
      if (home.isEmpty) return '';
      return _join(_join(_join(home, 'Library'), 'Application Support'), folder);
    }
    if (isLinux) {
      final xdg = envValue('XDG_DATA_HOME');
      if (xdg != null) return _join(xdg, folder);
      final home = homeDir;
      if (home.isEmpty) return '';
      return _join(_join(_join(home, '.local'), 'share'), folder);
    }
    return '';
  }

  /// 默认扫描根：「音乐」语义的目录。
  ///
  /// 口径见 `library_service.defaultRoots` 的注释——**只收音乐目录**，
  /// 不把下载/桌面/文档拉进来替用户做决定。这里只是把规则按平台写清楚：
  /// - Windows：主目录的 `Music` / `音乐`，再试 C..H 各盘的 `Music` / `音乐` / `歌曲`
  /// - macOS：`~/Music` / `~/音乐`
  /// - Linux：`$XDG_MUSIC_DIR`（若有）、`~/Music` / `~/音乐`
  /// - Android：`$EXTERNAL_STORAGE/Music`（若有）、`/storage/emulated/0/Music`（及 `音乐`），
  ///   再补 `$HOME/Music`；没有 SAF / path_provider 依赖时也能找到用户放进
  ///   「音乐」文件夹的本地曲目。**不扫 Download**（保持「只收音乐语义目录」口径）。
  /// - iOS：沙箱 `$HOME/Documents/Music`（及 `音乐`）与 iCloud Drive 的 `Music`。
  ///   沙箱外目录系统不允许直接读，用户可通过「指定文件夹」补充。
  List<String> defaultMusicRoots() {
    final home = homeDir;
    final out = <String>[];
    final seen = <String>{};

    void add(String p) {
      if (p.isEmpty) return;
      final canonical = canonicalStoragePath(p);
      final key = isAndroid
          ? canonical.toLowerCase()
          : isWindows
              ? canonical.toLowerCase()
              : canonical;
      if (!seen.add(key)) return;
      if (directoryExists != null && !directoryExists!(canonical)) return;
      out.add(canonical);
    }

    // S1.5 移动端：平台没有 path_provider 时按系统公开约定找「音乐」目录。
    // 不访问 Download / DCIM / 根目录——保持与桌面一致的「只扫音乐语义目录」。
    if (isAndroid) {
      final external = envValue('EXTERNAL_STORAGE');
      if (external != null) {
        add(_join(external, 'Music'));
        add(_join(external, '音乐'));
      }
      add('/storage/emulated/0/Music');
      add('/storage/emulated/0/音乐');
      if (home.isNotEmpty) {
        add(_join(home, 'Music'));
        add(_join(home, '音乐'));
      }
      return out;
    }
    if (isIOS) {
      if (home.isNotEmpty) {
        add(_join(_join(home, 'Documents'), 'Music'));
        add(_join(_join(home, 'Documents'), '音乐'));
        add(_join(
            _join(
                _join(_join(home, 'Library'), 'Mobile Documents'),
                'com~apple~CloudDocs'),
            'Music'));
      }
      return out;
    }

    // Linux 的 XDG 用户目录是「用户自己声明的音乐目录」，优先于约定路径。
    if (isLinux) {
      final xdgMusic = envValue('XDG_MUSIC_DIR');
      if (xdgMusic != null) add(xdgMusic);
    }
    if (home.isNotEmpty) {
      add(_join(home, 'Music'));
      add(_join(home, '音乐'));
    }
    if (isWindows) {
      for (final drive in 'CDEFGH'.split('')) {
        for (final name in const ['Music', '音乐', '歌曲']) {
          add('$drive:$pathSeparator$name');
        }
      }
    }
    return out;
  }

  /// 目录是否存在。没注入探测器时（自检里要列全部候选）按「存在」处理。
  bool dirExists(String path) => directoryExists?.call(path) ?? true;

  /// 路径的规范形态：Android 把 `/sdcard` 等公共存储别名归一到
  /// `/storage/emulated/0`，其它平台原样返回。
  String canonicalStoragePath(String path) =>
      isAndroid ? canonicalAndroidStoragePath(path) : path;

  /// 用于去重的存储路径 key：Android 共享存储大小写不敏感且存在多别名，
  /// Windows 路径大小写不敏感；Linux / macOS 保留大小写。
  String storageKey(String path) {
    if (isAndroid) return canonicalAndroidStoragePath(path).toLowerCase();
    if (isWindows) return path.replaceAll('/', r'\').toLowerCase();
    return path;
  }

  /// 在系统文件管理器里打开一个目录的命令（可执行 + 参数）。  ///
  /// Windows 是 `explorer.exe`，macOS 是 `open`，其它按 freedesktop 约定 `xdg-open`。
  /// 调用方负责 try/catch——没有桌面环境的机器上这条命令会失败，但不该崩。
  List<String> openDirCommand(String path) {
    if (isWindows) return ['explorer.exe', path];
    if (isMacOS) return ['open', path];
    return ['xdg-open', path];
  }

  /// 按可执行文件名强杀残留进程的命令（`[可执行, 参数...]`）。
  ///
  /// Windows 是 `taskkill /F /T /IM <name>`，类 Unix 是 `pkill -f <name>`。
  /// 返回 null 表示该平台没有这个能力（移动端）；**调用方应静默跳过**——
  /// 杀残留只是兜底，不该让卸载/覆盖安装失败。
  List<String>? killByNameCommand(String name) {
    if (name.isEmpty) return null;
    if (isWindows) return ['taskkill', '/F', '/T', '/IM', name];
    if (isMacOS || isLinux) return ['pkill', '-f', name];
    return null;
  }

  /// 解压 zip 包的命令（`[可执行, 参数...]`）。
  ///
  /// - Windows：`%SystemRoot%\System32\WindowsPowerShell\v1.0\powershell.exe … Expand-Archive`
  ///   （系统自带，不引第三方依赖）。**必须用绝对路径**：裸 `powershell.exe` 依赖
  ///   PATH 里带 `WindowsPowerShell\v1.0`，PATH 被裁剪的进程（自检/精简启动器）
  ///   会直接 ProcessException「系统找不到指定的文件」。
  /// - macOS / Linux：`unzip -oq`
  /// - 移动端 / 路径里含引号：null（没有可信的 unzip；也不把引号拼进 `-Command`）
  List<String>? unzipCommand(String zipPath, String destPath) {
    if (zipPath.isEmpty || destPath.isEmpty) return null;
    if (zipPath.contains('"') || destPath.contains('"')) return null;
    if (isWindows) {
      final root = (envValue('SystemRoot') ?? envValue('WINDIR') ?? r'C:\Windows')
          .replaceFirst(RegExp(r'[\\/]+$'), '');
      final ps = '$root\\System32\\WindowsPowerShell\\v1.0\\powershell.exe';
      return [
        ps,
        '-NoProfile',
        '-NonInteractive',
        '-Command',
        'Expand-Archive -LiteralPath "$zipPath" -DestinationPath "$destPath" -Force',
      ];
    }
    if (isMacOS || isLinux) return ['unzip', '-oq', zipPath, '-d', destPath];
    return null;
  }

  String _join(String a, String b) {
    if (a.isEmpty) return b;
    if (a.endsWith(pathSeparator)) return '$a$b';
    return '$a$pathSeparator$b';
  }
}
