import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

import 'package:music/src/services/app_settings.dart';
import 'package:music/src/services/network_router.dart';
import 'package:music/src/services/profile_store.dart';

void main() {
  test('系统代理下 GitHub 走代理，国内插件请求仍为 DIRECT，localhost/局域网永远直连',
      () async {
    final probed = <String>[];
    final router = NetworkRouter(
      environment: const {'HTTPS_PROXY': 'http://127.0.0.1:7890'},
      isWindows: false,
      clock: () => DateTime(2026, 12, 24, 12),
      prober: (uri, proxy, timeout) async {
        probed.add('${uri.host}|${proxy ?? 'DIRECT'}');
        if (proxy != null) return true;
        // GitHub 直连失败，国内直连正常。
        return uri.host.contains('163');
      },
    );
    await router.ensureDetected();
    final prefs = const NetworkPreferences();
    expect(
        router.findProxyFor(NetworkPurpose.github,
            Uri.parse('https://api.github.com/repos/x'),
            preferences: prefs),
        'PROXY 127.0.0.1:7890');
    expect(
        router.findProxyFor(NetworkPurpose.domesticSource,
            Uri.parse('https://music.163.com/api'),
            preferences: prefs),
        'DIRECT');
    expect(
        router.findProxyFor(router.purposeForSource('qqmusic'),
            Uri.parse('https://u.y.qq.com/cgi-bin/musicu'),
            preferences: prefs),
        'DIRECT');
    expect(
        router.findProxyFor(NetworkPurpose.github,
            Uri.parse('http://localhost:8080/api'),
            preferences: prefs),
        'DIRECT');
    expect(
        router.findProxyFor(NetworkPurpose.github,
            Uri.parse('http://127.0.0.1:9000/api'),
            preferences: prefs),
        'DIRECT');
    expect(
        router.findProxyFor(NetworkPurpose.github,
            Uri.parse('http://192.168.1.20/api'),
            preferences: prefs),
        'DIRECT');
    expect(
        router.findProxyFor(NetworkPurpose.github,
            Uri.parse('http://10.0.0.8/api'),
            preferences: prefs),
        'DIRECT');
    expect(
        router.findProxyFor(NetworkPurpose.github,
            Uri.parse('http://172.16.5.1/api'),
            preferences: prefs),
        'DIRECT');
    expect(probed, isNotEmpty);
  });

  test('代理不可达时 GitHub 自动回退直连并缓存结果约 5 分钟', () async {
    var now = DateTime(2026, 12, 24, 12);
    var probeCalls = 0;
    final router = NetworkRouter(
      environment: const {'HTTPS_PROXY': '127.0.0.1:7890'},
      isWindows: false,
      clock: () => now,
      prober: (uri, proxy, timeout) async {
        probeCalls++;
        if (proxy != null) return false;
        return true;
      },
    );
    await router.ensureDetected();
    final firstCalls = probeCalls;
    final route = router.resolveRoute(
      NetworkPurpose.github,
      preferences: const NetworkPreferences(),
    );
    expect(route.findProxy, 'DIRECT');
    expect(router.lastSnapshot!.systemProxy, '127.0.0.1:7890');
    expect(router.lastSnapshot!.githubProxyOk, isFalse);
    expect(router.lastSnapshot!.githubDirectOk, isTrue);

    // 5 分钟内复用缓存，不重复探测。
    now = now.add(const Duration(minutes: 4));
    await router.ensureDetected();
    expect(probeCalls, firstCalls);
    expect(
      router
          .resolveRoute(NetworkPurpose.github,
              preferences: const NetworkPreferences())
          .findProxy,
      'DIRECT',
    );

    // 超过 5 分钟重新探测。
    now = now.add(const Duration(minutes: 2));
    await router.ensureDetected();
    expect(probeCalls, greaterThan(firstCalls));
  });

  test('请求在代理路线遇到网络错误时切换直连重试一次，并缓存代理不可达', () async {
    final decisions = <String>[];
    final router = NetworkRouter(
      environment: const {'HTTPS_PROXY': '127.0.0.1:7890'},
      isWindows: false,
      clock: () => DateTime(2026, 12, 24, 12),
      prober: (uri, proxy, timeout) async => true,
      httpClientFactory: (decision) {
        decisions.add(decision.findProxy);
        return MockClient((request) async {
          if (decision.usesProxy) {
            throw const SocketException('proxy unreachable');
          }
          return http.Response('{"ok":true}', 200);
        });
      },
    );
    final resp = await router.get(
      Uri.parse('https://api.github.com/repos/ciaotanjiajun/Music/releases'),
      purpose: NetworkPurpose.github,
      preferences: const NetworkPreferences(),
    );
    expect(resp.statusCode, 200);
    expect(decisions, ['PROXY 127.0.0.1:7890', 'DIRECT']);
    expect(router.lastSnapshot!.githubProxyOk, isFalse);
    expect(
      router
          .resolveRoute(NetworkPurpose.github,
              preferences: const NetworkPreferences())
          .findProxy,
      'DIRECT',
    );
  });

  test('HTTP 4xx/5xx 不重试', () async {
    final decisions = <String>[];
    final router = NetworkRouter(
      environment: const {'HTTPS_PROXY': '127.0.0.1:7890'},
      isWindows: false,
      prober: (uri, proxy, timeout) async => true,
      httpClientFactory: (decision) {
        decisions.add(decision.findProxy);
        return MockClient((request) async => http.Response('error', 503));
      },
    );
    final resp = await router.get(
      Uri.parse('https://api.github.com/repos/ciaotanjiajun/Music/releases'),
      purpose: NetworkPurpose.github,
      preferences: const NetworkPreferences(),
    );
    expect(resp.statusCode, 503);
    expect(decisions, ['PROXY 127.0.0.1:7890']);
  });

  test('海外音源走代理、国内音源直连互不影响，未声明来源的旧插件按国内直连', () async {
    final router = NetworkRouter(
      environment: const {'HTTPS_PROXY': '127.0.0.1:7890'},
      isWindows: false,
      prober: (uri, proxy, timeout) async => true,
    );
    await router.ensureDetected();
    const prefs = NetworkPreferences(
      updateMode: AppSettings.networkUpdateAuto,
      domesticMode: AppSettings.networkDomesticDirect,
      overseasMode: AppSettings.networkOverseasAuto,
    );
    expect(router.purposeForSource('ytmusic'), NetworkPurpose.overseasSource);
    expect(router.purposeForSource('youtube-music'),
        NetworkPurpose.overseasSource);
    expect(router.purposeForSource('netease'), NetworkPurpose.domesticSource);
    expect(router.purposeForSource('qqmusic'), NetworkPurpose.domesticSource);
    expect(router.purposeForSource('kugou'), NetworkPurpose.domesticSource);
    expect(router.purposeForSource('bilibili'), NetworkPurpose.domesticSource);
    expect(router.purposeForSource('legacy_plugin'),
        NetworkPurpose.domesticSource);
    expect(
        router.purposeForUrl('https://music.youtube.com/youtubei/v1'),
        NetworkPurpose.overseasSource);

    expect(
        router.findProxyFor(NetworkPurpose.overseasSource,
            Uri.parse('https://music.youtube.com/youtubei/v1'),
            preferences: prefs),
        'PROXY 127.0.0.1:7890');
    expect(
        router.findProxyFor(NetworkPurpose.domesticSource,
            Uri.parse('https://music.163.com/api'),
            preferences: prefs),
        'DIRECT');
    expect(
        router.findProxyFor(NetworkPurpose.domesticSource,
            Uri.parse('https://api.bilibili.com/x/web-interface'),
            preferences: prefs),
        'DIRECT');
  });

  test('自定义代理格式校验与手动覆盖设置持久化生效', () async {
    expect(NetworkRouter.normalizeProxy('http://127.0.0.1:7890'),
        '127.0.0.1:7890');
    expect(NetworkRouter.normalizeProxy('127.0.0.1:7890'), '127.0.0.1:7890');
    expect(
        NetworkRouter.normalizeProxy('http=1.2.3.4:8080;https=5.6.7.8:8443'),
        '5.6.7.8:8443');
    expect(NetworkRouter.normalizeProxy('DIRECT'), isNull);
    expect(NetworkRouter.normalizeProxy('host:abc'), isNull);
    expect(NetworkRouter.normalizeProxy('bad host:8080'), isNull);

    final settings = AppSettings.instance;
    final oldUpdate = settings.networkUpdateMode;
    final oldProxy = settings.networkCustomProxy;
    final oldDomestic = settings.networkDomesticMode;
    final oldOverseas = settings.networkOverseasMode;
    addTearDown(() async {
      await settings.setNetworkUpdateMode(oldUpdate);
      await settings.setNetworkCustomProxy(oldProxy);
      await settings.setNetworkDomesticMode(oldDomestic);
      await settings.setNetworkOverseasMode(oldOverseas);
      await ProfileStore.instance.flush();
    });

    await settings.setNetworkUpdateMode(AppSettings.networkUpdateCustom);
    await settings.setNetworkCustomProxy('10.0.0.8:8888');
    await settings.setNetworkDomesticMode(
        AppSettings.networkDomesticFollowSystem);
    await settings.setNetworkOverseasMode(AppSettings.networkOverseasProxy);
    await ProfileStore.instance.flush();

    // 重新读取一次配置，模拟应用重启后从 ProfileStore 恢复。
    await settings.load();
    expect(settings.networkUpdateMode, AppSettings.networkUpdateCustom);
    expect(settings.networkCustomProxy, '10.0.0.8:8888');
    expect(settings.networkDomesticMode,
        AppSettings.networkDomesticFollowSystem);
    expect(settings.networkOverseasMode, AppSettings.networkOverseasProxy);
    final prefs = NetworkPreferences.fromAppSettings(settings);
    expect(prefs.updateMode, AppSettings.networkUpdateCustom);
    expect(prefs.customProxy, '10.0.0.8:8888');
  });

  test('模拟 TUN 或代理不可用时给出可操作提示，状态行区分代理与直连', () async {
    final router = NetworkRouter(
      environment: const {'HTTPS_PROXY': '127.0.0.1:7890'},
      isWindows: false,
      prober: (uri, proxy, timeout) async {
        if (uri.host.contains('163')) return false;
        return proxy == null ? false : true;
      },
    );
    final snap = await router.ensureDetected();
    expect(snap.systemProxy, '127.0.0.1:7890');
    expect(snap.githubProxyOk, isTrue);
    expect(snap.domesticDirectOk, isFalse);
    expect(router.domesticWarning, isNotNull);
    expect(router.domesticWarning!, contains('TUN'));
    expect(router.domesticWarning!, contains('直连'));
    expect(router.describeStatus(snap, const NetworkPreferences()),
        contains('GitHub：经系统代理可达'));
    expect(router.describeStatus(snap, const NetworkPreferences()),
        contains('国内音源：直连异常'));

    // 正常场景：与用户约定的状态行示例一致。
    final ok = NetworkProbeSnapshot(
      detectedAt: DateTime(2026, 12, 24, 12),
      systemProxy: '127.0.0.1:7890',
      githubDirectOk: false,
      githubProxyOk: true,
      domesticDirectOk: true,
    );
    expect(
      router.describeStatus(ok, const NetworkPreferences()),
      'GitHub：经系统代理可达；国内音源：直连正常',
    );
  });

  test('没有代理且 GitHub 直连失败时提示可配置代理', () async {
    final router = NetworkRouter(
      environment: const {},
      isWindows: false,
      prober: (uri, proxy, timeout) async => false,
    );
    final snap = await router.ensureDetected();
    expect(snap.systemProxy, isNull);
    expect(
      router.describeStatus(snap, const NetworkPreferences()),
      contains(NetworkRouter.githubUnavailableMessage),
    );
    expect(NetworkRouter.githubUnavailableMessage, '无法连接 GitHub，可配置代理');
  });
}