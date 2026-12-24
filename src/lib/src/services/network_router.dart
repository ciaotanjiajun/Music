import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;
import 'package:http/io_client.dart';

import '../framework/plugin/plugin_manifest.dart';
import 'app_settings.dart';

/// 网络请求用途：按用途决定代理 / 直连，不把同一套规则套在所有请求上。
enum NetworkPurpose {
  /// 主程序更新、插件目录、插件 Release 检查、插件更新下载。
  github,

  /// 国内音源业务接口、封面、歌词、音频流缓存、MV 转发。
  domesticSource,

  /// YouTube Music 等需要代理的海外音源。
  overseasSource,
}

/// 网络设置快照（便于设置页与测试独立构造，不依赖全局 AppSettings）。
class NetworkPreferences {
  const NetworkPreferences({
    this.updateMode = AppSettings.networkUpdateAuto,
    this.customProxy = '',
    this.domesticMode = AppSettings.networkDomesticDirect,
    this.overseasMode = AppSettings.networkOverseasAuto,
  });

  final String updateMode;
  final String customProxy;
  final String domesticMode;
  final String overseasMode;

  factory NetworkPreferences.fromAppSettings([AppSettings? settings]) {
    final a = settings ?? AppSettings.instance;
    return NetworkPreferences(
      updateMode: a.networkUpdateMode,
      customProxy: a.networkCustomProxy,
      domesticMode: a.networkDomesticMode,
      overseasMode: a.networkOverseasMode,
    );
  }
}

/// 一次自动探测的结果，缓存约 5 分钟。
class NetworkProbeSnapshot {
  const NetworkProbeSnapshot({
    required this.detectedAt,
    this.systemProxy,
    this.githubDirectOk = false,
    this.githubProxyOk = false,
    this.domesticDirectOk = false,
    this.customProxy,
    this.githubCustomProxyOk = false,
    this.tunInterfaceDetected = false,
  });

  final DateTime detectedAt;
  final String? systemProxy;
  final bool githubDirectOk;
  final bool githubProxyOk;
  final bool domesticDirectOk;
  final String? customProxy;
  final bool githubCustomProxyOk;
  final bool tunInterfaceDetected;

  NetworkProbeSnapshot copyWith({
    DateTime? detectedAt,
    String? systemProxy,
    bool? githubDirectOk,
    bool? githubProxyOk,
    bool? domesticDirectOk,
    String? customProxy,
    bool? githubCustomProxyOk,
    bool? tunInterfaceDetected,
  }) {
    return NetworkProbeSnapshot(
      detectedAt: detectedAt ?? this.detectedAt,
      systemProxy: systemProxy ?? this.systemProxy,
      githubDirectOk: githubDirectOk ?? this.githubDirectOk,
      githubProxyOk: githubProxyOk ?? this.githubProxyOk,
      domesticDirectOk: domesticDirectOk ?? this.domesticDirectOk,
      customProxy: customProxy ?? this.customProxy,
      githubCustomProxyOk: githubCustomProxyOk ?? this.githubCustomProxyOk,
      tunInterfaceDetected: tunInterfaceDetected ?? this.tunInterfaceDetected,
    );
  }
}

/// 单条路由决定：使用 DIRECT 或 PROXY host:port，并可选带一次备用路线。
class NetworkRouteDecision {
  const NetworkRouteDecision({
    required this.purpose,
    this.proxy,
    this.fallback,
  });

  const NetworkRouteDecision.direct(this.purpose, {this.fallback})
      : proxy = null;

  final NetworkPurpose purpose;
  final String? proxy;
  final NetworkRouteDecision? fallback;

  bool get usesProxy => proxy != null;

  String get findProxy => proxy == null ? 'DIRECT' : 'PROXY $proxy';

  @override
  String toString() => 'NetworkRouteDecision($purpose, $findProxy)';
}

typedef ProxyProbe = Future<bool> Function(
  Uri uri,
  String? proxy,
  Duration timeout,
);

/// 统一网络路由服务与 HttpClient 工厂。
///
/// - GitHub 更新 / 插件下载：优先系统代理，没有代理或代理不可达时走直连；
/// - 国内音源：默认强制 DIRECT，即使系统代理开启也不跟随；
/// - 海外音源：系统代理可用时走代理，否则尝试直连；
/// - localhost、127.0.0.1 与局域网地址永远 DIRECT；
/// - 探测结果缓存约 5 分钟，设置页可手动重新检测。
class NetworkRouter extends ChangeNotifier {
  NetworkRouter({
    Map<String, String>? environment,
    bool? isWindows,
    Future<String?> Function()? systemProxyReader,
    ProxyProbe? prober,
    DateTime Function()? clock,
    this.cacheTtl = const Duration(minutes: 5),
    http.Client Function(NetworkRouteDecision decision)? httpClientFactory,
    Uri? githubProbeUri,
    Uri? domesticProbeUri,
  })  : _environment = environment ?? Platform.environment,
        _isWindows = isWindows ?? Platform.isWindows,
        _injectedSystemProxyReader = systemProxyReader,
        _prober = prober ?? _defaultProbe,
        _usesDefaultProber = prober == null,
        _skipWindowsProcess = environment != null || systemProxyReader != null,
        _clock = clock ?? DateTime.now,
        _httpClientFactory = httpClientFactory,
        githubProbeUri = githubProbeUri ?? Uri.parse('https://api.github.com/'),
        domesticProbeUri =
            domesticProbeUri ?? Uri.parse('https://music.163.com/');

  static final NetworkRouter instance = NetworkRouter();

  static const Duration directProbeTimeout = Duration(seconds: 2);
  static const Duration proxyProbeTimeout = Duration(seconds: 3);

  static const String githubUnavailableMessage = '无法连接 GitHub，可配置代理';

  static const String tunWarning =
      '国内音源直连异常\n若已开启加速器 TUN 或全局模式，应用无法绕过系统 VPN\n请在加速器内把国内音源域名设为直连';

  final Map<String, String> _environment;
  final bool _isWindows;
  final Future<String?> Function()? _injectedSystemProxyReader;
  final ProxyProbe _prober;
  final bool _usesDefaultProber;
  final bool _skipWindowsProcess;
  final DateTime Function() _clock;
  final Duration cacheTtl;
  final http.Client Function(NetworkRouteDecision decision)? _httpClientFactory;
  final Uri githubProbeUri;
  final Uri domesticProbeUri;

  NetworkProbeSnapshot? _snapshot;
  Future<NetworkProbeSnapshot>? _detecting;
  String? _quickProxy;
  bool _probing = false;

  NetworkProbeSnapshot? get lastSnapshot => _snapshot;
  bool get isProbing => _probing;
  bool get isDetectionStale {
    final snap = _snapshot;
    if (snap == null) return true;
    final age = _clock().difference(snap.detectedAt);
    return age < Duration.zero || age >= cacheTtl;
  }

  static bool get _isFlutterTest {
    final env = Platform.environment;
    return env['FLUTTER_TEST'] == 'true' || env.containsKey('FLUTTER_TEST');
  }

  NetworkPreferences get currentPreferences =>
      NetworkPreferences.fromAppSettings();

  // ------------------------------------------------------------ 代理规范化

  /// 把环境变量 / 系统代理 / 用户输入规范成 `host:port`；无效或 DIRECT 返回 null。
  static String? normalizeProxy(String? raw) {
    if (raw == null) return null;
    var text = raw.trim();
    if (text.isEmpty) return null;
    final lower = text.toLowerCase();
    if (lower == 'direct' ||
        lower == 'none' ||
        lower == 'off' ||
        lower == 'direct://' ||
        lower == 'proxy' ||
        lower == 'false') {
      return null;
    }
    // 去掉可能的前缀 `PROXY `。
    text = text.replaceFirst(
        RegExp(r'^(?:proxy|direct)\s+', caseSensitive: false), '');
    // IE 的 `http=host:port;https=host:port`：优先 https，其次 http。
    if (text.contains('=') && !text.contains('://')) {
      final parts = text
          .split(RegExp(r'[;,]+'))
          .map((e) => e.trim())
          .where((e) => e.isNotEmpty)
          .toList();
      String? https;
      String? http;
      for (final p in parts) {
        final i = p.indexOf('=');
        if (i <= 0) continue;
        final key = p.substring(0, i).trim().toLowerCase();
        final value = p.substring(i + 1).trim();
        if (key == 'https' || key == 'socks' || key == 'socks5') {
          https ??= value;
        } else if (key == 'http') {
          http ??= value;
        }
      }
      text = https ?? http ?? '';
      if (text.isEmpty) return null;
    }
    if (text.startsWith('//')) text = 'http:$text';
    if (text.contains('://')) {
      final uri = Uri.tryParse(text);
      if (uri == null || uri.host.isEmpty) return null;
      final port = uri.hasPort
          ? uri.port
          : (uri.scheme.toLowerCase() == 'https' ? 443 : 80);
      if (port <= 0 || port > 65535) return null;
      return _hostPort(uri.host, port);
    }
    text = text.split('/').first.trim();
    if (text.isEmpty || text.contains(' ')) return null;
    if (text.startsWith('[')) {
      final end = text.indexOf(']');
      if (end <= 1) return null;
      final host = text.substring(1, end);
      final rest = text.substring(end + 1);
      final portText = rest.startsWith(':') ? rest.substring(1) : '80';
      final port = int.tryParse(portText);
      if (port == null || port <= 0 || port > 65535) return null;
      return '[$host]:$port';
    }
    final colon = text.lastIndexOf(':');
    if (colon <= 0) return _hostPort(text, 80);
    final host = text.substring(0, colon).trim();
    final port = int.tryParse(text.substring(colon + 1).trim());
    if (host.isEmpty || port == null || port <= 0 || port > 65535) {
      return null;
    }
    return _hostPort(host, port);
  }

  static String _hostPort(String host, int port) =>
      host.contains(':') ? '[$host]:$port' : '$host:$port';

  static String _normalizeHost(String? host) {
    var h = (host ?? '').trim().toLowerCase();
    if (h.startsWith('[') && h.endsWith(']')) {
      h = h.substring(1, h.length - 1);
    }
    return h;
  }

  /// localhost、127.0.0.1、内网地址与常见局域网段永远 DIRECT。
  static bool isDirectHost(String host) {
    final h = _normalizeHost(host);
    if (h.isEmpty) return true;
    if (h == 'localhost' ||
        h.endsWith('.localhost') ||
        h.endsWith('.local') ||
        h == '::1' ||
        h == '0:0:0:0:0:0:0:1') {
      return true;
    }
    // IPv6 ULA / link-local。
    if (h.contains(':')) {
      if (h.startsWith('fe80:') ||
          h.startsWith('fc') ||
          h.startsWith('fd') ||
          h.startsWith('::ffff:127.')) {
        return true;
      }
      return false;
    }
    final parts = h.split('.');
    if (parts.length != 4) {
      // 没有点的主机名属于局域网短主机名。
      return !h.contains('.');
    }
    final nums = <int>[];
    for (final p in parts) {
      final n = int.tryParse(p);
      if (n == null || n < 0 || n > 255) return false;
      nums.add(n);
    }
    final a = nums[0];
    final b = nums[1];
    if (a == 127 || a == 10 || a == 0) return true;
    if (a == 172 && b >= 16 && b <= 31) return true;
    if (a == 192 && b == 168) return true;
    if (a == 169 && b == 254) return true;
    if (a == 100 && b >= 64 && b <= 127) return true;
    return false;
  }

  static bool isDirectUri(Uri uri) =>
      uri.host.isEmpty || isDirectHost(uri.host);

  // ------------------------------------------------------------ 音源归类

  static const List<String> _overseasSourceMarkers = [
    'ytmusic',
    'yt-music',
    'youtube',
    'youtubemusic',
  ];

  static const List<String> _overseasHostMarkers = [
    'youtube.com',
    'youtu.be',
    'googlevideo.com',
    'googleapis.com',
    'gstatic.com',
    'ytimg.com',
    'ggpht.com',
    'google.com',
  ];

  static bool _looksOverseas(String text) {
    final s = text.toLowerCase();
    return _overseasSourceMarkers.any(s.contains);
  }

  static bool _looksOverseasHost(String host) {
    final h = _normalizeHost(host);
    if (h.isEmpty) return false;
    return _overseasHostMarkers.any((m) => h == m || h.endsWith('.$m'));
  }

  /// 插件业务请求按插件来源归类：YouTube Music 等海外源走海外路由，其余按国内源。
  NetworkPurpose purposeForSource(
    String? sourceId, {
    String? sourceName,
    Uri? url,
  }) {
    final label = '${sourceId ?? ''} ${sourceName ?? ''}'.trim();
    if (_looksOverseas(label)) return NetworkPurpose.overseasSource;
    if (url != null && _looksOverseasHost(url.host)) {
      return NetworkPurpose.overseasSource;
    }
    return NetworkPurpose.domesticSource;
  }

  NetworkPurpose purposeForPlugin(PluginManifest manifest, Uri url) =>
      purposeForSource(manifest.id, sourceName: manifest.name, url: url);

  NetworkPurpose purposeForUrl(String url, {String? sourceId}) {
    Uri? uri;
    try {
      uri = Uri.tryParse(url);
    } catch (_) {}
    return purposeForSource(sourceId, url: uri);
  }

  // ------------------------------------------------------------ 系统代理读取

  String? _readEnvProxy() {
    // 大小写不敏感匹配，优先 HTTPS_PROXY。
    final lower = <String, String>{};
    _environment.forEach((k, v) {
      lower[k.toLowerCase()] = v;
    });
    for (final key in const [
      'https_proxy',
      'http_proxy',
      'all_proxy',
    ]) {
      final normalized = normalizeProxy(lower[key]);
      if (normalized != null) return normalized;
    }
    return null;
  }

  /// 读取系统代理：显式注入读取器 > 环境变量 > Windows IE/WinHTTP 设置。
  Future<String?> readSystemProxy() async {
    final reader = _injectedSystemProxyReader;
    if (reader != null) {
      try {
        final raw = await reader().timeout(const Duration(seconds: 2));
        final injected = normalizeProxy(raw);
        if (injected != null) return injected;
      } catch (_) {}
    }
    final env = _readEnvProxy();
    if (env != null) return env;
    if (!_isWindows || _skipWindowsProcess) return null;
    final reg = await _readWindowsRegistryProxy();
    if (reg != null) return reg;
    return _readNetshWinHttpProxy();
  }

  String? _quickSystemProxySync() {
    if (_snapshot != null) return _snapshot!.systemProxy;
    if (_quickProxy != null) return _quickProxy;
    if (_injectedSystemProxyReader != null) return null;
    final env = _readEnvProxy();
    if (env != null) return _quickProxy = env;
    if (_isWindows) {
      try {
        final result = Process.runSync(
          'reg',
          [
            'query',
            r'HKCU\Software\Microsoft\Windows\CurrentVersion\Internet Settings',
            '/v',
            'ProxyServer',
          ],
          runInShell: false,
        );
        if (result.exitCode == 0) {
          final p = normalizeProxy(
              _regValue(result.stdout.toString(), 'ProxyServer'));
          if (p != null) return _quickProxy = p;
        }
      } catch (_) {}
    }
    return null;
  }

  Future<String?> _readWindowsRegistryProxy() async {
    try {
      final enable = await Process.run(
        'reg',
        [
          'query',
          r'HKCU\Software\Microsoft\Windows\CurrentVersion\Internet Settings',
          '/v',
          'ProxyEnable',
        ],
        runInShell: false,
      ).timeout(const Duration(seconds: 2));
      final enableText = enable.stdout.toString();
      if (enable.exitCode == 0) {
        final enabled = _regValue(enableText, 'ProxyEnable');
        if (enabled != null && enabled.trim() == '0x0') return null;
      }
      final server = await Process.run(
        'reg',
        [
          'query',
          r'HKCU\Software\Microsoft\Windows\CurrentVersion\Internet Settings',
          '/v',
          'ProxyServer',
        ],
        runInShell: false,
      ).timeout(const Duration(seconds: 2));
      if (server.exitCode != 0) return null;
      return normalizeProxy(_regValue(server.stdout.toString(), 'ProxyServer'));
    } catch (_) {
      return null;
    }
  }

  static String? _regValue(String output, String name) {
    final re = RegExp('$name\\s+REG_\\w+\\s+(.+)', caseSensitive: false);
    final m = re.firstMatch(output);
    return m?.group(1)?.trim();
  }

  Future<String?> _readNetshWinHttpProxy() async {
    try {
      final result = await Process.run(
        'netsh',
        ['winhttp', 'show', 'proxy'],
        runInShell: false,
      ).timeout(const Duration(seconds: 2));
      if (result.exitCode != 0) return null;
      final text = result.stdout.toString();
      final m = RegExp(r'Proxy Server[^:：]*[:：]\s*(\S+)', caseSensitive: false)
              .firstMatch(text) ??
          RegExp(r'\u4ee3\u7406\u670d\u52a1\u5668[^:：]*[:：]\s*(\S+)')
              .firstMatch(text);
      if (m != null) return normalizeProxy(m.group(1));
    } catch (_) {}
    return null;
  }

  // ------------------------------------------------------------ 自动探测

  static Future<bool> _defaultProbe(
      Uri uri, String? proxy, Duration timeout) async {
    final client = HttpClient()..connectionTimeout = timeout;
    client.findProxy = (url) {
      if (isDirectUri(url)) return 'DIRECT';
      return proxy == null ? 'DIRECT' : 'PROXY $proxy';
    };
    try {
      final req = await client.getUrl(uri).timeout(timeout);
      req.headers.set(HttpHeaders.userAgentHeader, 'Music-Network-Probe');
      final resp = await req.close().timeout(timeout);
      await resp.drain<void>().catchError((_) {});
      // 收到任何 HTTP 响应都说明路线可达；4xx/5xx 只说明服务端可达。
      return true;
    } catch (_) {
      return false;
    } finally {
      client.close(force: true);
    }
  }

  Future<bool> _detectTunInterface() async {
    try {
      final interfaces = await NetworkInterface.list(
        includeLoopback: false,
        type: InternetAddressType.IPv4,
      ).timeout(const Duration(seconds: 1));
      for (final i in interfaces) {
        final n = i.name.toLowerCase();
        if (n.contains('tun') ||
            n.contains('wintun') ||
            n.contains('wireguard') ||
            n.contains('vpn') ||
            n.contains('tap')) {
          return true;
        }
      }
    } catch (_) {}
    return false;
  }

  /// 自动探测并缓存结果；[force] 为 true 时忽略 5 分钟缓存重新检测。
  Future<NetworkProbeSnapshot> ensureDetected({
    bool force = false,
    NetworkPreferences? preferences,
  }) {
    final cached = _snapshot;
    if (!force && cached != null) {
      final age = _clock().difference(cached.detectedAt);
      if (age >= Duration.zero && age < cacheTtl) return Future.value(cached);
    }
    final inflight = _detecting;
    if (inflight != null) return inflight;
    final future = _runDetection(preferences ?? currentPreferences)
        .whenComplete(() => _detecting = null);
    _detecting = future;
    return future;
  }

  Future<NetworkProbeSnapshot> _runDetection(
      NetworkPreferences preferences) async {
    _probing = true;
    notifyListeners();
    try {
      // Flutter widget/unit 测试默认环境：不发起真实网络探测与系统进程查询，
      // 避免测试结束时遗留超时计时器；测试可显式注入 prober / 环境来验证路由。
      if (_usesDefaultProber && _isFlutterTest) {
        final snapshot = NetworkProbeSnapshot(
          detectedAt: _clock(),
          githubDirectOk: true,
          githubProxyOk: true,
          domesticDirectOk: true,
        );
        _snapshot = snapshot;
        _quickProxy = null;
        return snapshot;
      }
      final systemProxy = await readSystemProxy();
      final custom = normalizeProxy(preferences.customProxy);
      var githubDirectOk = false;
      var githubProxyOk = false;
      var domesticDirectOk = false;
      var customOk = false;
      var tunDetected = false;

      final tasks = <Future<void>>[
        () async {
          githubDirectOk = await _prober(
            githubProbeUri,
            null,
            directProbeTimeout,
          );
        }(),
        () async {
          domesticDirectOk = await _prober(
            domesticProbeUri,
            null,
            directProbeTimeout,
          );
        }(),
        () async {
          tunDetected = await _detectTunInterface();
        }(),
      ];
      if (systemProxy != null) {
        tasks.add(() async {
          githubProxyOk = await _prober(
            githubProbeUri,
            systemProxy,
            proxyProbeTimeout,
          );
        }());
      }
      if (custom != null && custom != systemProxy) {
        tasks.add(() async {
          customOk = await _prober(
            githubProbeUri,
            custom,
            proxyProbeTimeout,
          );
        }());
      }
      await Future.wait(tasks);

      final snapshot = NetworkProbeSnapshot(
        detectedAt: _clock(),
        systemProxy: systemProxy,
        githubDirectOk: githubDirectOk,
        githubProxyOk: githubProxyOk,
        domesticDirectOk: domesticDirectOk,
        customProxy: custom,
        githubCustomProxyOk: customOk,
        tunInterfaceDetected: tunDetected,
      );
      _snapshot = snapshot;
      _quickProxy = systemProxy;
      return snapshot;
    } finally {
      _probing = false;
      notifyListeners();
    }
  }

  /// 清除探测缓存（测试或网络环境切换后使用）。
  void invalidateDetection() {
    _snapshot = null;
    _quickProxy = null;
    notifyListeners();
  }

  // ------------------------------------------------------------ 路由决定

  NetworkRouteDecision resolveRoute(
    NetworkPurpose purpose, {
    NetworkPreferences? preferences,
    String? sourceId,
  }) {
    final prefs = preferences ?? currentPreferences;
    final snap = _snapshot;
    final sysProxy = snap != null ? snap.systemProxy : _quickSystemProxySync();

    switch (purpose) {
      case NetworkPurpose.github:
        switch (prefs.updateMode) {
          case AppSettings.networkUpdateDirect:
            return NetworkRouteDecision.direct(purpose);
          case AppSettings.networkUpdateCustom:
            final custom = normalizeProxy(prefs.customProxy);
            if (custom == null) return NetworkRouteDecision.direct(purpose);
            return NetworkRouteDecision(
              purpose: purpose,
              proxy: custom,
              fallback: NetworkRouteDecision.direct(purpose),
            );
          case AppSettings.networkUpdateSystem:
            if (sysProxy == null) return NetworkRouteDecision.direct(purpose);
            if (snap != null && !snap.githubProxyOk) {
              return NetworkRouteDecision.direct(purpose);
            }
            return NetworkRouteDecision(
              purpose: purpose,
              proxy: sysProxy,
              fallback: NetworkRouteDecision.direct(purpose),
            );
          case AppSettings.networkUpdateAuto:
          default:
            if (sysProxy == null) return NetworkRouteDecision.direct(purpose);
            if (snap != null && !snap.githubProxyOk) {
              return NetworkRouteDecision.direct(purpose);
            }
            return NetworkRouteDecision(
              purpose: purpose,
              proxy: sysProxy,
              fallback: NetworkRouteDecision.direct(purpose),
            );
        }
      case NetworkPurpose.domesticSource:
        if (prefs.domesticMode == AppSettings.networkDomesticFollowSystem &&
            sysProxy != null) {
          return NetworkRouteDecision(
            purpose: purpose,
            proxy: sysProxy,
            fallback: NetworkRouteDecision.direct(purpose),
          );
        }
        // 默认强制 DIRECT，绝不跟随系统代理。
        return NetworkRouteDecision.direct(purpose);
      case NetworkPurpose.overseasSource:
        if (prefs.overseasMode == AppSettings.networkOverseasDirect) {
          return NetworkRouteDecision.direct(purpose);
        }
        if (sysProxy == null) return NetworkRouteDecision.direct(purpose);
        if (snap != null && !snap.githubProxyOk) {
          return NetworkRouteDecision.direct(purpose);
        }
        return NetworkRouteDecision(
          purpose: purpose,
          proxy: sysProxy,
          fallback: NetworkRouteDecision.direct(purpose),
        );
    }
  }

  /// 给 JS 插件等流式场景使用的路线方案：首选路线 + 最多一条备用路线。
  List<NetworkRouteDecision> routePlan(
    NetworkPurpose purpose, {
    NetworkPreferences? preferences,
    String? sourceId,
  }) {
    final primary = resolveRoute(
      purpose,
      preferences: preferences,
      sourceId: sourceId,
    );
    final fallback = primary.fallback;
    return <NetworkRouteDecision>[
      primary,
      if (fallback != null) fallback,
    ];
  }

  /// 返回某个 URL 实际会使用的 findProxy 结果（localhost / 局域网永远 DIRECT）。
  String findProxyFor(
    NetworkPurpose purpose,
    Uri uri, {
    NetworkPreferences? preferences,
    String? sourceId,
    NetworkRouteDecision? decision,
  }) {
    if (isDirectUri(uri)) return 'DIRECT';
    final chosen = decision ??
        resolveRoute(purpose, preferences: preferences, sourceId: sourceId);
    return chosen.findProxy;
  }

  /// 统一 HttpClient 工厂：用 findProxy 明确指定 DIRECT / PROXY。
  HttpClient createHttpClient(
    NetworkPurpose purpose, {
    String? sourceId,
    NetworkPreferences? preferences,
    NetworkRouteDecision? decision,
  }) {
    final chosen = decision ??
        resolveRoute(purpose, preferences: preferences, sourceId: sourceId);
    final client = HttpClient()
      ..connectionTimeout = const Duration(seconds: 15);
    client.findProxy = (Uri uri) {
      if (isDirectUri(uri)) return 'DIRECT';
      return chosen.findProxy;
    };
    return client;
  }

  /// 兼容 `package:http` 的统一客户端。
  http.Client createHttpClientAdapter(
    NetworkPurpose purpose, {
    String? sourceId,
    NetworkPreferences? preferences,
    NetworkRouteDecision? decision,
  }) {
    return _buildHttpClient(
      decision ??
          resolveRoute(purpose, preferences: preferences, sourceId: sourceId),
    );
  }

  http.Client _buildHttpClient(NetworkRouteDecision decision) {
    final factory = _httpClientFactory;
    if (factory != null) return factory(decision);
    // 兼容 `http.runWithClient` 注入的测试 / 自定义客户端：此时 http.Client()
    // 返回的不是 IOClient，直接沿用注入的客户端；生产环境返回 IOClient，
    // 关闭后换成按路由配置 findProxy 的客户端。
    final zoneClient = http.Client();
    if (zoneClient is! IOClient) return zoneClient;
    zoneClient.close();
    return IOClient(
      createHttpClient(decision.purpose, decision: decision),
    );
  }

  /// 探测 + 创建客户端的异步入口（确保首次请求前已完成自动检测）。
  Future<HttpClient> httpClient(
    NetworkPurpose purpose, {
    String? sourceId,
    NetworkPreferences? preferences,
  }) async {
    final prefs = preferences ?? currentPreferences;
    await ensureDetected(preferences: prefs);
    return createHttpClient(purpose, sourceId: sourceId, preferences: prefs);
  }

  static bool isNetworkError(Object error) {
    return error is TimeoutException ||
        error is SocketException ||
        error is HttpException ||
        error is HandshakeException ||
        error is OSError ||
        error is http.ClientException;
  }

  void _markGithubProxyUnreachable(NetworkPurpose purpose) {
    if (purpose != NetworkPurpose.github) return;
    final snap = _snapshot;
    if (snap == null || !snap.githubProxyOk) return;
    _snapshot = snap.copyWith(githubProxyOk: false, detectedAt: _clock());
    notifyListeners();
  }

  /// 统一请求入口：网络错误 / 超时切换另一条路线重试一次；HTTP 4xx/5xx 不重试。
  Future<T> runWithFallback<T>({
    required NetworkPurpose purpose,
    required Future<T> Function(http.Client client) action,
    String? sourceId,
    NetworkPreferences? preferences,
  }) async {
    final prefs = preferences ?? currentPreferences;
    await ensureDetected(preferences: prefs);
    NetworkRouteDecision? decision = resolveRoute(
      purpose,
      preferences: prefs,
      sourceId: sourceId,
    );
    final visited = <String>{};
    Object? lastError;
    StackTrace? lastStack;
    while (decision != null && visited.add(decision.findProxy)) {
      final client = _buildHttpClient(decision);
      try {
        return await action(client);
      } catch (e, st) {
        if (!isNetworkError(e) || decision.fallback == null) rethrow;
        lastError = e;
        lastStack = st;
        if (purpose == NetworkPurpose.github && decision.usesProxy) {
          _markGithubProxyUnreachable(purpose);
        }
        decision = decision.fallback;
      } finally {
        try {
          client.close();
        } catch (_) {}
      }
    }
    if (lastError != null) {
      Error.throwWithStackTrace(lastError, lastStack ?? StackTrace.current);
    }
    throw StateError('网络请求没有可用路线');
  }

  /// 便于各请求点统一使用：返回 [http.Response]，网络错误自动换路线重试一次。
  Future<http.Response> get(
    Uri uri, {
    required NetworkPurpose purpose,
    Map<String, String> headers = const {},
    Duration timeout = const Duration(seconds: 15),
    String? sourceId,
    NetworkPreferences? preferences,
  }) {
    return runWithFallback<http.Response>(
      purpose: purpose,
      sourceId: sourceId,
      preferences: preferences,
      action: (client) => client.get(uri, headers: headers).timeout(timeout),
    );
  }

  // ------------------------------------------------------------ 状态与提示

  String describeStatus(
    NetworkProbeSnapshot? snapshot, [
    NetworkPreferences? preferences,
  ]) {
    final prefs = preferences ?? currentPreferences;
    if (snapshot == null) return '正在检测网络';
    String github;
    switch (prefs.updateMode) {
      case AppSettings.networkUpdateDirect:
        github = snapshot.githubDirectOk
            ? 'GitHub：直连可达'
            : 'GitHub：无法连接 GitHub，可配置代理';
        break;
      case AppSettings.networkUpdateCustom:
        final custom = normalizeProxy(prefs.customProxy);
        if (custom == null) {
          github = 'GitHub：自定义代理格式无效';
        } else if (snapshot.customProxy == custom) {
          github = snapshot.githubCustomProxyOk
              ? 'GitHub：经自定义代理可达'
              : 'GitHub：自定义代理不可达';
        } else {
          github = 'GitHub：经自定义代理 $custom';
        }
        break;
      case AppSettings.networkUpdateSystem:
      case AppSettings.networkUpdateAuto:
      default:
        final sys = snapshot.systemProxy;
        if (sys != null) {
          if (snapshot.githubProxyOk) {
            github = 'GitHub：经系统代理可达';
          } else if (snapshot.githubDirectOk) {
            github = 'GitHub：系统代理不可达，直连可达';
          } else {
            github = 'GitHub：代理与直连均不可达';
          }
        } else {
          github = snapshot.githubDirectOk
              ? 'GitHub：直连可达'
              : 'GitHub：无法连接 GitHub，可配置代理';
        }
    }
    String domestic;
    if (prefs.domesticMode == AppSettings.networkDomesticFollowSystem &&
        snapshot.systemProxy != null) {
      domestic = '国内音源：跟随系统代理';
    } else {
      domestic = snapshot.domesticDirectOk ? '国内音源：直连正常' : '国内音源：直连异常';
    }
    return '$github；$domestic';
  }

  String get statusText => describeStatus(_snapshot, currentPreferences);

  /// 国内音源直连异常时给出可操作提示，不静默失败。
  String? get domesticWarning {
    final snap = _snapshot;
    if (snap == null) return null;
    if (snap.domesticDirectOk &&
        !(snap.tunInterfaceDetected &&
            currentPreferences.domesticMode ==
                AppSettings.networkDomesticFollowSystem)) {
      return null;
    }
    return tunWarning;
  }

  /// 供测试或 UI 直接判断当前 GitHub 路线是否可用。
  bool githubReachableWithCurrentSettings([NetworkProbeSnapshot? snapshot]) {
    final snap = snapshot ?? _snapshot;
    if (snap == null) return true;
    final prefs = currentPreferences;
    switch (prefs.updateMode) {
      case AppSettings.networkUpdateDirect:
        return snap.githubDirectOk;
      case AppSettings.networkUpdateCustom:
        return snap.githubCustomProxyOk;
      case AppSettings.networkUpdateSystem:
      case AppSettings.networkUpdateAuto:
      default:
        if (snap.systemProxy != null) {
          return snap.githubProxyOk || snap.githubDirectOk;
        }
        return snap.githubDirectOk;
    }
  }
}
