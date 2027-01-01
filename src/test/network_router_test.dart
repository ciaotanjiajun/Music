import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

import 'package:music/src/services/network_router.dart';
import 'package:music/src/services/rust_core.dart';

void main() {
  setUpAll(RustCore.ensureCoreAvailable);
  test('GitHub 线路包含直连与多个内置镜像，raw 静态文件追加 jsDelivr', () {
    final router = NetworkRouter(environment: const {}, isWindows: false);
    final apiRoutes = router.githubRoutesFor(
        Uri.parse('https://api.github.com/repos/o/r/releases?per_page=50'));
    expect(apiRoutes.first.id, 'direct');
    final mirrors =
        apiRoutes.where((r) => r.isMirror).map((r) => r.id).toList();
    expect(mirrors.length, greaterThanOrEqualTo(3));
    expect(mirrors, contains('mirror:gh-proxy.com'));
    expect(apiRoutes.any((r) => r.id.startsWith('static:')), isFalse);

    final rawRoutes = router.githubRoutesFor(Uri.parse(
        'https://raw.githubusercontent.com/ciaotanjiajun/Music/main/official_plugins.json'));
    expect(rawRoutes.first.id, 'direct');
    expect(
      rawRoutes.any((r) =>
          r.uri.toString() ==
          'https://cdn.jsdelivr.net/gh/ciaotanjiajun/Music@main/official_plugins.json'),
      isTrue,
    );
    expect(
      rawRoutes.any((r) =>
          r.uri.host == 'fastly.jsdelivr.net' &&
          r.uri.path == '/gh/ciaotanjiajun/Music@main/official_plugins.json'),
      isTrue,
    );
  });

  test('GitHub 直连优先：直连成功时不访问任何镜像', () async {
    final hosts = <String>[];
    final router = NetworkRouter(
      environment: const {},
      isWindows: false,
      httpClientFactory: (_) => MockClient((req) async {
        hosts.add(req.url.host);
        return http.Response('{"ok":true}', 200);
      }),
    );
    final resp = await router.get(
      Uri.parse('https://api.github.com/repos/ciaotanjiajun/Music/releases'),
      purpose: NetworkPurpose.github,
    );
    expect(resp.statusCode, 200);
    expect(hosts, ['api.github.com']);
  });

  test('直连失败自动切换镜像并短期缓存，后续请求优先复用可用线路', () async {
    var now = DateTime(2026, 12, 24, 12);
    final hosts = <String>[];
    final router = NetworkRouter(
      environment: const {},
      isWindows: false,
      clock: () => now,
      githubRouteCacheTtl: const Duration(minutes: 8),
      httpClientFactory: (_) => MockClient((req) async {
        hosts.add(req.url.host);
        if (req.url.host == 'api.github.com') {
          throw const SocketException('direct blocked');
        }
        if (req.url.host == 'gh-proxy.com') {
          return http.Response('{"ok":true}', 200);
        }
        return http.Response('bad gateway', 503);
      }),
    );
    final uri =
        Uri.parse('https://api.github.com/repos/ciaotanjiajun/Music/releases');
    final resp = await router.get(uri, purpose: NetworkPurpose.github);
    expect(resp.statusCode, 200);
    expect(hosts.take(2), ['api.github.com', 'gh-proxy.com']);
    expect(router.githubRouteCache['api.github.com'], 'mirror:gh-proxy.com');

    hosts.clear();
    final second = await router.get(uri, purpose: NetworkPurpose.github);
    expect(second.statusCode, 200);
    expect(hosts.first, 'gh-proxy.com',
        reason: '短期缓存命中后不再先等直连超时');

    // 超过缓存时间重新按直连优先尝试。
    now = now.add(const Duration(minutes: 9));
    hosts.clear();
    await router.get(uri, purpose: NetworkPurpose.github);
    expect(hosts.first, 'api.github.com');
  });

  test('直连 404 明确不存在时立即返回，不循环重试镜像', () async {
    final hosts = <String>[];
    final router = NetworkRouter(
      environment: const {},
      isWindows: false,
      httpClientFactory: (_) => MockClient((req) async {
        hosts.add(req.url.host);
        return http.Response('Not Found', 404);
      }),
    );
    final resp = await router.get(
      Uri.parse('https://github.com/o/r/releases/download/v1/missing.bin'),
      purpose: NetworkPurpose.github,
    );
    expect(resp.statusCode, 404);
    expect(hosts, ['github.com']);
  });

  test('直连 403 限流时切换镜像，403 不属于明确不存在', () async {
    final hosts = <String>[];
    final router = NetworkRouter(
      environment: const {},
      isWindows: false,
      httpClientFactory: (_) => MockClient((req) async {
        hosts.add(req.url.host);
        if (req.url.host == 'api.github.com') {
          return http.Response('{"message":"rate limit"}', 403);
        }
        if (req.url.host == 'gh-proxy.com') {
          return http.Response('{"ok":true}', 200);
        }
        return http.Response('rate limit', 429);
      }),
    );
    final resp = await router.get(
      Uri.parse('https://api.github.com/repos/ciaotanjiajun/Music/releases'),
      purpose: NetworkPurpose.github,
    );
    expect(resp.statusCode, 200);
    expect(hosts, ['api.github.com', 'gh-proxy.com']);
  });

  test('直连超时自动切换镜像；全部超时则抛出超时异常', () async {
    final hosts = <String>[];
    final router = NetworkRouter(
      environment: const {},
      isWindows: false,
      httpClientFactory: (_) => MockClient((req) async {
        hosts.add(req.url.host);
        if (req.url.host == 'api.github.com') {
          throw TimeoutException('direct timeout');
        }
        if (req.url.host == 'ghfast.top') {
          return http.Response('ok', 200);
        }
        return http.Response('server error', 503);
      }),
    );
    final resp = await router.get(
      Uri.parse('https://api.github.com/repos/ciaotanjiajun/Music/releases'),
      purpose: NetworkPurpose.github,
      timeout: const Duration(milliseconds: 50),
    );
    expect(resp.statusCode, 200);
    expect(hosts.take(2), ['api.github.com', 'gh-proxy.com']);
    expect(hosts, contains('ghfast.top'));

    final allTimeout = NetworkRouter(
      environment: const {},
      isWindows: false,
      httpClientFactory: (_) => MockClient((req) async {
        throw TimeoutException('all timeout');
      }),
    );
    await expectLater(
      allTimeout.get(
        Uri.parse('https://api.github.com/repos/ciaotanjiajun/Music/releases'),
        purpose: NetworkPurpose.github,
      ),
      throwsA(isA<TimeoutException>()),
    );
  });

  test('raw 静态文件镜像全部失败时回退 jsDelivr', () async {
    final urls = <String>[];
    final router = NetworkRouter(
      environment: const {},
      isWindows: false,
      httpClientFactory: (_) => MockClient((req) async {
        urls.add(req.url.toString());
        if (req.url.host.endsWith('jsdelivr.net')) {
          return http.Response('[{"id":"netease"}]', 200);
        }
        throw const SocketException('blocked');
      }),
    );
    final resp = await router.get(
      Uri.parse(
          'https://raw.githubusercontent.com/ciaotanjiajun/Music/main/official_plugins.json'),
      purpose: NetworkPurpose.github,
    );
    expect(resp.statusCode, 200);
    expect(urls.first, contains('raw.githubusercontent.com'));
    expect(urls.last, contains('cdn.jsdelivr.net/gh/ciaotanjiajun/Music@main/official_plugins.json'));
  });

  test('多线路下载动作遇到校验失败会切换下一线路并记住结果', () async {
    final hosts = <String>[];
    final router = NetworkRouter(
      environment: const {},
      isWindows: false,
      httpClientFactory: (_) => MockClient((req) async {
        hosts.add(req.url.host);
        return http.Response('payload', 200);
      }),
    );
    final uri = Uri.parse(
        'https://github.com/ciaotanjiajun/Music/releases/download/v2026.12.24.9/Music-Setup.exe');
    final payload = await router.runWithGitHubRoutes<String>(
      uri: uri,
      action: (client, routeUri) async {
        final resp = await client.get(routeUri);
        if (routeUri.host == 'github.com') {
          throw RouteAttemptException('安装包校验失败',
              checksumFailure: true);
        }
        return resp.body;
      },
    );
    expect(payload, 'payload');
    expect(hosts, ['github.com', 'gh-proxy.com']);
    expect(router.githubRouteCache['github.com'], 'mirror:gh-proxy.com');

    hosts.clear();
    await router.runWithGitHubRoutes<String>(
      uri: uri,
      action: (client, routeUri) async {
        return (await client.get(routeUri)).body;
      },
    );
    expect(hosts, ['gh-proxy.com']);
  });

  test('海外音源自动使用系统代理并可回退直连，国内音源固定直连，局域网永远直连',
      () async {
    final decisions = <String>[];
    final router = NetworkRouter(
      environment: const {'HTTPS_PROXY': 'http://127.0.0.1:7890'},
      isWindows: false,
      prober: (uri, proxy, timeout) async => true,
      httpClientFactory: (decision) {
        decisions.add(decision.findProxy);
        return MockClient((req) async {
          if (decision.usesProxy) {
            throw const SocketException('proxy unreachable');
          }
          return http.Response('{"ok":true}', 200);
        });
      },
    );
    await router.ensureDetected();
    expect(router.purposeForSource('ytmusic'), NetworkPurpose.overseasSource);
    expect(router.purposeForSource('youtube-music'),
        NetworkPurpose.overseasSource);
    expect(router.purposeForSource('netease'), NetworkPurpose.domesticSource);
    expect(router.purposeForSource('qqmusic'), NetworkPurpose.domesticSource);
    expect(router.purposeForSource('legacy_plugin'),
        NetworkPurpose.domesticSource);
    expect(
        router.findProxyFor(NetworkPurpose.overseasSource,
            Uri.parse('https://music.youtube.com/youtubei/v1')),
        'PROXY 127.0.0.1:7890');
    expect(
        router.findProxyFor(NetworkPurpose.domesticSource,
            Uri.parse('https://music.163.com/api')),
        'DIRECT');
    expect(
        router.findProxyFor(NetworkPurpose.domesticSource,
            Uri.parse('https://api.bilibili.com/x/web-interface')),
        'DIRECT');
    expect(
        router.findProxyFor(NetworkPurpose.overseasSource,
            Uri.parse('http://localhost:8080/api')),
        'DIRECT');
    expect(
        router.findProxyFor(NetworkPurpose.overseasSource,
            Uri.parse('http://192.168.1.20/api')),
        'DIRECT');
    expect(
        router.findProxyFor(NetworkPurpose.overseasSource,
            Uri.parse('http://10.0.0.8/api')),
        'DIRECT');

    // 海外代理不可达时自动回退直连并缓存代理不可达。
    final resp = await router.get(
      Uri.parse('https://music.youtube.com/youtubei/v1/player'),
      purpose: NetworkPurpose.overseasSource,
    );
    expect(resp.statusCode, 200);
    expect(decisions, ['PROXY 127.0.0.1:7890', 'DIRECT']);
    expect(router.lastSnapshot!.githubProxyOk, isFalse);
    expect(
        router
            .routePlan(NetworkPurpose.overseasSource)
            .map((d) => d.findProxy)
            .toList(),
        ['DIRECT']);
  });

  test('不再提供可配置代理提示，失败只给简洁网络错误文案', () {
    expect(NetworkRouter.networkErrorMessage, '网络连接失败，请稍后重试');
    expect(NetworkRouter.networkErrorMessage, isNot(contains('代理')));
  });
}