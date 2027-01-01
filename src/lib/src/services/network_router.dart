import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;
import 'package:http/io_client.dart';

import '../framework/plugin/plugin_manifest.dart';
import 'business_core.dart';
import 'rust_http.dart';

Map<String, dynamic> _netCall(String action, Map<String, dynamic> payload) {
  final env = BusinessCore.instance.command('network', action, payload);
  if (env['ok'] != true) {
    throw StateError('network.$action 失败：${env['error']}');
  }
  return Map<String, dynamic>.from(env['result'] as Map);
}

/// 网络请求用途：国内音源固定直连，海外音源自动判断系统代理，
/// GitHub 请求使用内置多线路自动回退（不依赖用户配置代理）。
enum NetworkPurpose {
  /// 主程序更新、插件目录、插件 Release 检查、插件与安装包下载。
  github,

  /// 国内音源业务接口、封面、歌词、音频流缓存、MV 转发。
  domesticSource,

  /// YouTube Music 等需要代理的海外音源。
  overseasSource,
}

/// 一次系统代理探测的结果，缓存约 5 分钟。
class NetworkProbeSnapshot {
  const NetworkProbeSnapshot({
    required this.detectedAt,
    this.systemProxy,
    this.githubDirectOk = false,
    this.githubProxyOk = false,
    this.domesticDirectOk = false,
  });

  final DateTime detectedAt;
  final String? systemProxy;
  final bool githubDirectOk;
  final bool githubProxyOk;
  final bool domesticDirectOk;

  NetworkProbeSnapshot copyWith({
    DateTime? detectedAt,
    String? systemProxy,
    bool? githubDirectOk,
    bool? githubProxyOk,
    bool? domesticDirectOk,
  }) {
    return NetworkProbeSnapshot(
      detectedAt: detectedAt ?? this.detectedAt,
      systemProxy: systemProxy ?? this.systemProxy,
      githubDirectOk: githubDirectOk ?? this.githubDirectOk,
      githubProxyOk: githubProxyOk ?? this.githubProxyOk,
      domesticDirectOk: domesticDirectOk ?? this.domesticDirectOk,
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

/// 单条 GitHub 候选线路（直连或内置镜像/静态 CDN）。
class GitHubRouteCandidate {
  const GitHubRouteCandidate({
    required this.id,
    required this.uri,
    this.isMirror = false,
  });

  final String id;
  final Uri uri;
  final bool isMirror;

  @override
  String toString() => '$id -> $uri';
}

/// 下载/请求动作在单条线路上失败时抛出，用于区分是否值得切换下一条线路。
class RouteAttemptException implements Exception {
  RouteAttemptException(
    this.message, {
    this.statusCode,
    this.retryable = true,
    this.checksumFailure = false,
  });

  final String message;
  final int? statusCode;
  final bool retryable;
  final bool checksumFailure;

  @override
  String toString() => message;
}

/// 统一网络路由服务与 HttpClient 工厂。
///
/// - GitHub 更新 / 插件目录 / 插件与安装包下载：直连优先，遇到网络错误、
///   超时、403/429/5xx 自动切换内置镜像/加速线路重试，静态 raw 文件额外走
///   jsDelivr 备用；短期记住可用线路，404 等明确结果不重试；
/// - 国内音源：后台固定 DIRECT（不跟随系统代理）；
/// - 海外音源：后台自动，系统代理可用时走代理，否则尝试直连；
/// - localhost、127.0.0.1 与局域网地址永远 DIRECT。
class NetworkRouter extends ChangeNotifier {
  NetworkRouter({
    Map<String, String>? environment,
    bool? isWindows,
    Future<String?> Function()? systemProxyReader,
    ProxyProbe? prober,
    DateTime Function()? clock,
    this.cacheTtl = const Duration(minutes: 5),
    this.githubRouteCacheTtl = const Duration(minutes: 8),
    http.Client Function(NetworkRouteDecision decision)? httpClientFactory,
    Uri? githubProbeUri,
    Uri? domesticProbeUri,
    List<String>? githubProxyPrefixes,
    List<String>? githubStaticCdnHosts,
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
            domesticProbeUri ?? Uri.parse('https://music.163.com/'),
        _githubProxyPrefixes =
            githubProxyPrefixes ?? builtinGithubProxyPrefixes,
        _githubStaticCdnHosts =
            githubStaticCdnHosts ?? builtinGithubStaticCdnHosts;

  static final NetworkRouter instance = NetworkRouter();

  static const Duration directProbeTimeout = Duration(seconds: 2);
  static const Duration proxyProbeTimeout = Duration(seconds: 3);

  /// 失败时只给简洁的网络提示，不再提示用户手动配置代理。
  static const String networkErrorMessage = '网络连接失败，请稍后重试';

  /// 内置 GitHub 镜像/加速线路。直连优先，失败后按顺序自动回退。
  static const List<String> builtinGithubProxyPrefixes = <String>[
    'https://gh-proxy.com/',
    'https://ghfast.top/',
    'https://ghproxy.net/',
    'https://github.moeyy.xyz/',
  ];

  /// 静态 raw 文件额外使用的 jsDelivr 备用节点。
  static const List<String> builtinGithubStaticCdnHosts = <String>[
    'cdn.jsdelivr.net',
    'fastly.jsdelivr.net',
    'gcore.jsdelivr.net',
  ];

  final Map<String, String> _environment;
  final bool _isWindows;
  final Future<String?> Function()? _injectedSystemProxyReader;
  final ProxyProbe _prober;
  final bool _usesDefaultProber;
  final bool _skipWindowsProcess;
  final DateTime Function() _clock;
  final Duration cacheTtl;
  final Duration githubRouteCacheTtl;
  final http.Client Function(NetworkRouteDecision decision)? _httpClientFactory;
  final Uri githubProbeUri;
  final Uri domesticProbeUri;
  final List<String> _githubProxyPrefixes;
  final List<String> _githubStaticCdnHosts;

  NetworkProbeSnapshot? _snapshot;
  Future<NetworkProbeSnapshot>? _detecting;
  String? _quickProxy;
  bool _probing = false;
  final Map<String, _CachedGitHubRoute> _githubRouteCache =
      <String, _CachedGitHubRoute>{};

  NetworkProbeSnapshot? get lastSnapshot => _snapshot;
  bool get isProbing => _probing;
  bool get isDetectionStale {
    final snap = _snapshot;
    if (snap == null) return true;
    final age = _clock().difference(snap.detectedAt);
    return age < Duration.zero || age >= cacheTtl;
  }

  /// 当前短期记住的 GitHub 可用线路（供诊断/测试读取）。
  Map<String, String> get githubRouteCache => <String, String>{
        for (final entry in _githubRouteCache.entries)
          entry.key: entry.value.routeId,
      };

  static bool get _isFlutterTest {
    final env = Platform.environment;
    return env['FLUTTER_TEST'] == 'true' || env.containsKey('FLUTTER_TEST');
  }

  // ------------------------------------------------------------ 代理规范化

  /// 把环境变量 / 系统代理规范成 `host:port`；无效或 DIRECT 返回 null。
  static String? normalizeProxy(String? raw) =>
      _netCall('normalizeProxy', {'raw': raw})['proxy'] as String?;

  /// localhost、127.0.0.1、内网地址与常见局域网段永远 DIRECT。
  static bool isDirectHost(String host) =>
      _netCall('isDirectHost', {'host': host})['direct'] == true;

  static bool isDirectUri(Uri uri) =>
      _netCall('isDirectUri', {'url': uri.toString()})['direct'] == true;

  // ------------------------------------------------------------ 音源归类

  /// 插件业务请求按插件来源归类：YouTube Music 等海外源走海外路由，其余按国内源。
  NetworkPurpose purposeForSource(
    String? sourceId, {
    String? sourceName,
    Uri? url,
  }) {
    final name = _netCall('purposeForSource', {
      'sourceId': sourceId,
      'sourceName': sourceName,
      'url': url?.toString(),
    })['purpose'] as String;
    return name == 'overseasSource'
        ? NetworkPurpose.overseasSource
        : NetworkPurpose.domesticSource;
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
    try {
      await rustHttpRequest(
        url: uri.toString(),
        headers: const {'User-Agent': 'Music-Network-Probe'},
        timeout: timeout,
        connectTimeout: timeout,
        readTimeout: timeout,
        proxy: (proxy == null || isDirectUri(uri)) ? '' : 'http://$proxy',
        followRedirects: true,
      );
      // 收到任何 HTTP 响应都说明路线可达；4xx/5xx 只说明服务端可达。
      return true;
    } catch (_) {
      return false;
    }
  }

  /// 后台自动探测并缓存结果；[force] 为 true 时忽略 5 分钟缓存重新检测。
  Future<NetworkProbeSnapshot> ensureDetected({bool force = false}) {
    final cached = _snapshot;
    if (!force && cached != null) {
      final age = _clock().difference(cached.detectedAt);
      if (age >= Duration.zero && age < cacheTtl) return Future.value(cached);
    }
    final inflight = _detecting;
    if (inflight != null) return inflight;
    final future =
        _runDetection().whenComplete(() => _detecting = null);
    _detecting = future;
    return future;
  }

  Future<NetworkProbeSnapshot> _runDetection() async {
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
      final results = await Future.wait<bool>([
        _prober(githubProbeUri, null, directProbeTimeout),
        _prober(domesticProbeUri, null, directProbeTimeout),
        if (systemProxy != null)
          _prober(githubProbeUri, systemProxy, proxyProbeTimeout)
        else
          Future<bool>.value(false),
      ]);
      final snapshot = NetworkProbeSnapshot(
        detectedAt: _clock(),
        systemProxy: systemProxy,
        githubDirectOk: results[0],
        domesticDirectOk: results[1],
        githubProxyOk: systemProxy != null && results[2],
      );
      _snapshot = snapshot;
      _quickProxy = systemProxy;
      return snapshot;
    } finally {
      _probing = false;
      notifyListeners();
    }
  }

  /// 清除探测与 GitHub 线路缓存（测试或网络环境切换后使用）。
  void invalidateDetection() {
    _snapshot = null;
    _quickProxy = null;
    _githubRouteCache.clear();
    notifyListeners();
  }

  // ------------------------------------------------------------ 后台分流决定

  /// 后台固定策略：
  /// - GitHub 由 [get] / [runWithGitHubRoutes] 走内置多线路回退，这里只返回直连；
  /// - 国内音源固定 DIRECT；
  /// - 海外音源自动：系统代理可用则代理，否则直连（带一次直连回退）。
  NetworkRouteDecision resolveRoute(
    NetworkPurpose purpose, {
    String? sourceId,
  }) {
    final snap = _snapshot;
    final sysProxy = snap != null ? snap.systemProxy : _quickSystemProxySync();
    switch (purpose) {
      case NetworkPurpose.github:
      case NetworkPurpose.domesticSource:
        return NetworkRouteDecision.direct(purpose);
      case NetworkPurpose.overseasSource:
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
    String? sourceId,
  }) {
    final primary = resolveRoute(purpose, sourceId: sourceId);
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
    String? sourceId,
    NetworkRouteDecision? decision,
  }) {
    if (isDirectUri(uri)) return 'DIRECT';
    final chosen = decision ?? resolveRoute(purpose, sourceId: sourceId);
    return chosen.findProxy;
  }

  /// 统一 HttpClient 工厂：用 findProxy 明确指定 DIRECT / PROXY。
  HttpClient createHttpClient(
    NetworkPurpose purpose, {
    String? sourceId,
    NetworkRouteDecision? decision,
  }) {
    final chosen = decision ?? resolveRoute(purpose, sourceId: sourceId);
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
    NetworkRouteDecision? decision,
  }) {
    return _buildHttpClient(
      decision ?? resolveRoute(purpose, sourceId: sourceId),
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
  }) async {
    await ensureDetected();
    return createHttpClient(purpose, sourceId: sourceId);
  }

  static bool isNetworkError(Object error) {
    return error is TimeoutException ||
        error is SocketException ||
        error is HttpException ||
        error is HandshakeException ||
        error is OSError ||
        error is http.ClientException;
  }

  /// 403/408/425/429/5xx 视为可换线路重试；404/410/400/401 等明确结果不重试。
  static bool isRetryableStatus(int statusCode) =>
      _netCall('isRetryableStatus', {'statusCode': statusCode})['retryable'] ==
      true;

  // ------------------------------------------------------------ GitHub 多线路

  static String _cacheKeyFor(Uri uri) => uri.host.toLowerCase();

  /// 为 GitHub 请求生成候选线路：直连优先，其次多个内置镜像；
  /// raw.githubusercontent.com 静态文件再追加 jsDelivr 备用节点。
  List<GitHubRouteCandidate> githubRoutesFor(Uri original) {
    final r = _netCall('githubRoutes', {
      'url': original.toString(),
      'prefixes': _githubProxyPrefixes,
      'staticCdnHosts': _githubStaticCdnHosts,
    });
    return [
      for (final m in (r['routes'] as List).cast<Map>())
        GitHubRouteCandidate(
          id: m['id'].toString(),
          uri: Uri.parse(m['uri'].toString()),
          isMirror: m['isMirror'] == true,
        ),
    ];
  }

  String? _cachedGithubRouteId(Uri uri) {
    final key = _cacheKeyFor(uri);
    final entry = _githubRouteCache[key];
    if (entry == null) return null;
    final age = _clock().difference(entry.savedAt);
    if (age < Duration.zero || age >= githubRouteCacheTtl) {
      _githubRouteCache.remove(key);
      return null;
    }
    return entry.routeId;
  }

  void _rememberGithubRoute(Uri uri, String routeId) {
    final key = _cacheKeyFor(uri);
    if (routeId == 'direct') {
      _githubRouteCache.remove(key);
      return;
    }
    _githubRouteCache[key] = _CachedGitHubRoute(routeId, _clock());
  }

  void _forgetGithubRoute(Uri uri, String routeId) {
    final key = _cacheKeyFor(uri);
    if (_githubRouteCache[key]?.routeId == routeId) {
      _githubRouteCache.remove(key);
    }
  }

  List<GitHubRouteCandidate> _orderedGithubRoutes(Uri uri) {
    final routes = githubRoutesFor(uri);
    final cachedId = _cachedGithubRouteId(uri);
    if (cachedId == null) return routes;
    final index = routes.indexWhere((r) => r.id == cachedId);
    if (index <= 0) return routes;
    final ordered = List<GitHubRouteCandidate>.of(routes);
    final hit = ordered.removeAt(index);
    ordered.insert(0, hit);
    return ordered;
  }

  void _markProxyUnreachable() {
    final snap = _snapshot;
    if (snap == null || !snap.githubProxyOk) return;
    _snapshot = snap.copyWith(githubProxyOk: false, detectedAt: _clock());
    notifyListeners();
  }

  /// 非 GitHub 请求：网络错误 / 超时切换另一条代理/直连路线重试一次；
  /// HTTP 状态码原样返回，不重试。
  Future<T> runWithFallback<T>({
    required NetworkPurpose purpose,
    required Future<T> Function(http.Client client) action,
    String? sourceId,
  }) async {
    await ensureDetected();
    NetworkRouteDecision? decision = resolveRoute(purpose, sourceId: sourceId);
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
        if (decision.usesProxy) _markProxyUnreachable();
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

  /// GitHub 多线路动作入口：直连优先，失败自动切换镜像线路；缓存可用线路，
  /// 404 等不可重试结果立即结束。下载类动作应抛出 [RouteAttemptException]，
  /// 其中 `retryable=false` 表示明确失败（如 HTTP 404），不再尝试后续线路。
  Future<T> runWithGitHubRoutes<T>({
    required Uri uri,
    required Future<T> Function(http.Client client, Uri requestUri) action,
  }) async {
    final routes = _orderedGithubRoutes(uri);
    Object? lastError;
    StackTrace? lastStack;
    RouteAttemptException? firstAttemptError;
    StackTrace? firstAttemptStack;
    for (final route in routes) {
      final client = _buildHttpClient(
          const NetworkRouteDecision.direct(NetworkPurpose.github));
      try {
        final result = await action(client, route.uri);
        _rememberGithubRoute(uri, route.id);
        return result;
      } on RouteAttemptException catch (e, st) {
        _forgetGithubRoute(uri, route.id);
        firstAttemptError ??= e;
        firstAttemptStack ??= st;
        lastError = e;
        lastStack = st;
        if (!e.retryable) {
          Error.throwWithStackTrace(e, st);
        }
      } catch (e, st) {
        _forgetGithubRoute(uri, route.id);
        if (!isNetworkError(e)) rethrow;
        lastError = e;
        lastStack = st;
      } finally {
        try {
          client.close();
        } catch (_) {}
      }
    }
    if (firstAttemptError != null) {
      Error.throwWithStackTrace(
          firstAttemptError, firstAttemptStack ?? StackTrace.current);
    }
    if (lastError != null) {
      Error.throwWithStackTrace(lastError, lastStack ?? StackTrace.current);
    }
    throw http.ClientException(networkErrorMessage, uri);
  }

  /// Rust 后台任务版 GitHub 多线路入口：每条线路交给 [action]，失败按
  /// [RouteAttemptException.retryable] 或网络错误切换下一线路。
  Future<T> runWithRustGithubRoutes<T>({
    required Uri uri,
    required Future<T> Function(Uri requestUri) action,
  }) async {
    final routes = _orderedGithubRoutes(uri);
    Object? lastError;
    StackTrace? lastStack;
    RouteAttemptException? firstAttemptError;
    StackTrace? firstAttemptStack;
    for (final route in routes) {
      try {
        final result = await action(route.uri);
        _rememberGithubRoute(uri, route.id);
        return result;
      } on RouteAttemptException catch (e, st) {
        _forgetGithubRoute(uri, route.id);
        firstAttemptError ??= e;
        firstAttemptStack ??= st;
        lastError = e;
        lastStack = st;
        if (!e.retryable) {
          Error.throwWithStackTrace(e, st);
        }
      } catch (e, st) {
        _forgetGithubRoute(uri, route.id);
        if (!isNetworkError(e)) rethrow;
        lastError = e;
        lastStack = st;
      }
    }
    if (firstAttemptError != null) {
      Error.throwWithStackTrace(
          firstAttemptError, firstAttemptStack ?? StackTrace.current);
    }
    if (lastError != null) {
      Error.throwWithStackTrace(lastError, lastStack ?? StackTrace.current);
    }
    throw http.ClientException(networkErrorMessage, uri);
  }

  /// GitHub GET：直连优先，遇到网络错误/超时/403/429/5xx 自动切换内置镜像
  /// 与静态 CDN 重试；404 等明确结果立即返回，不做无意义循环。
  Future<http.Response> _getGithub(
    Uri original, {
    required Map<String, String> headers,
    required Duration timeout,
  }) {
    if (_httpClientFactory == null) {
      return _getGithubRust(original, headers: headers, timeout: timeout);
    }
    return _getGithubWithClient(original, headers: headers, timeout: timeout);
  }

  Future<http.Response> _rustGet(
    Uri uri, {
    required Map<String, String> headers,
    required Duration timeout,
    String proxy = '',
    String method = 'GET',
    Uint8List? bodyBytes,
    String? bodyText,
    Duration? connectTimeout,
    Duration? readTimeout,
    bool followRedirects = true,
  }) async {
    try {
      final resp = await rustHttpRequest(
        method: method,
        url: uri.toString(),
        headers: headers,
        timeout: timeout,
        connectTimeout: connectTimeout,
        readTimeout: readTimeout,
        proxy: proxy,
        followRedirects: followRedirects,
        bodyBytes: bodyBytes,
        bodyText: bodyText,
      );
      return http.Response.bytes(
        resp.bodyBytes,
        resp.statusCode,
        headers: resp.headers,
        request: http.Request(method, uri),
      );
    } on RustHttpException catch (e) {
      throw http.ClientException(e.message, uri);
    }
  }

  String _proxyForDecision(NetworkRouteDecision decision, Uri uri) {
    if (isDirectUri(uri)) return '';
    return rustProxyUrlFromFindProxy(decision.findProxy, uri);
  }

  Future<http.Response> _getGithubRust(
    Uri original, {
    required Map<String, String> headers,
    required Duration timeout,
  }) async {
    final routes = _orderedGithubRoutes(original);
    http.Response? directResponse;
    http.Response? firstResponse;
    Object? lastError;
    StackTrace? lastStack;
    for (final route in routes) {
      try {
        final resp = await _rustGet(route.uri, headers: headers, timeout: timeout);
        if (resp.statusCode >= 200 && resp.statusCode < 400) {
          _rememberGithubRoute(original, route.id);
          return resp;
        }
        if (!isRetryableStatus(resp.statusCode)) {
          _forgetGithubRoute(original, route.id);
          if (route.id == 'direct' || firstResponse == null) return resp;
          return directResponse ?? firstResponse;
        }
        _forgetGithubRoute(original, route.id);
        if (route.id == 'direct') directResponse ??= resp;
        firstResponse ??= resp;
      } catch (e, st) {
        _forgetGithubRoute(original, route.id);
        if (!isNetworkError(e)) rethrow;
        lastError = e;
        lastStack = st;
      }
    }
    final primary = directResponse ?? firstResponse;
    if (primary != null) return primary;
    if (lastError != null) {
      Error.throwWithStackTrace(lastError, lastStack ?? StackTrace.current);
    }
    throw http.ClientException(networkErrorMessage, original);
  }

  Future<http.Response> _getGithubWithClient(
    Uri original, {
    required Map<String, String> headers,
    required Duration timeout,
  }) async {
    final routes = _orderedGithubRoutes(original);
    http.Response? directResponse;
    http.Response? firstResponse;
    Object? lastError;
    StackTrace? lastStack;
    for (final route in routes) {
      final client =
          _buildHttpClient(const NetworkRouteDecision.direct(NetworkPurpose.github));
      try {
        final resp =
            await client.get(route.uri, headers: headers).timeout(timeout);
        if (resp.statusCode >= 200 && resp.statusCode < 400) {
          _rememberGithubRoute(original, route.id);
          return resp;
        }
        if (!isRetryableStatus(resp.statusCode)) {
          _forgetGithubRoute(original, route.id);
          if (route.id == 'direct' || firstResponse == null) return resp;
          // 直连已经给出明确 HTTP 状态（如 403），镜像的 404 不应覆盖它。
          return directResponse ?? firstResponse;
        }
        _forgetGithubRoute(original, route.id);
        if (route.id == 'direct') directResponse ??= resp;
        firstResponse ??= resp;
      } catch (e, st) {
        _forgetGithubRoute(original, route.id);
        if (!isNetworkError(e)) rethrow;
        lastError = e;
        lastStack = st;
      } finally {
        try {
          client.close();
        } catch (_) {}
      }
    }
    final primary = directResponse ?? firstResponse;
    if (primary != null) return primary;
    if (lastError != null) {
      Error.throwWithStackTrace(lastError, lastStack ?? StackTrace.current);
    }
    throw http.ClientException(networkErrorMessage, original);
  }

  Future<http.Response> _getViaDecisions(
    Uri uri, {
    required NetworkPurpose purpose,
    required Map<String, String> headers,
    required Duration timeout,
    String? sourceId,
  }) {
    if (_httpClientFactory != null) {
      return runWithFallback<http.Response>(
        purpose: purpose,
        sourceId: sourceId,
        action: (client) => client.get(uri, headers: headers).timeout(timeout),
      );
    }
    return _getViaDecisionsRust(
      uri,
      purpose: purpose,
      headers: headers,
      timeout: timeout,
      sourceId: sourceId,
    );
  }

  Future<http.Response> _getViaDecisionsRust(
    Uri uri, {
    required NetworkPurpose purpose,
    required Map<String, String> headers,
    required Duration timeout,
    String? sourceId,
  }) async {
    await ensureDetected();
    NetworkRouteDecision? decision = resolveRoute(purpose, sourceId: sourceId);
    final visited = <String>{};
    Object? lastError;
    StackTrace? lastStack;
    while (decision != null && visited.add(decision.findProxy)) {
      try {
        return await _rustGet(
          uri,
          headers: headers,
          timeout: timeout,
          proxy: _proxyForDecision(decision, uri),
        );
      } catch (e, st) {
        if (!isNetworkError(e) || decision.fallback == null) rethrow;
        lastError = e;
        lastStack = st;
        if (decision.usesProxy) _markProxyUnreachable();
        decision = decision.fallback;
      }
    }
    if (lastError != null) {
      Error.throwWithStackTrace(lastError, lastStack ?? StackTrace.current);
    }
    throw StateError('网络请求没有可用路线');
  }

  /// 统一请求入口：返回 [http.Response]。GitHub 用途自动走内置多线路，
  /// 其它用途按后台分流策略，网络错误自动切换路线。
  Future<http.Response> get(
    Uri uri, {
    required NetworkPurpose purpose,
    Map<String, String> headers = const {},
    Duration timeout = const Duration(seconds: 15),
    String? sourceId,
  }) {
    if (purpose == NetworkPurpose.github && !isDirectUri(uri)) {
      return _getGithub(uri, headers: headers, timeout: timeout);
    }
    return _getViaDecisions(
      uri,
      purpose: purpose,
      headers: headers,
      timeout: timeout,
      sourceId: sourceId,
    );
  }
}

class _CachedGitHubRoute {
  const _CachedGitHubRoute(this.routeId, this.savedAt);

  final String routeId;
  final DateTime savedAt;
}