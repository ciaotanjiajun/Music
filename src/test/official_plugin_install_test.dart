// 官方插件测试版渠道一键安装回归：
// - 仅有 Pre-release 时能选中预发布资产，不再静默走 releases/latest 报 404；
// - api.github.com 403 / 超时时降级 releases.atom 取最新 tag；
// - 两条路径都失败时抛出可读错误（不把 API 失败掩盖成 404）；
// - 稳定版渠道仍然只走正式版 latest；
// - UTF-8 BOM 响应可正常解析；
// - 选中发布后资产 404 的文案与「发布列表获取失败」明确区分。
import 'dart:async';
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:music/src/framework/plugin/plugin_host.dart';
import 'package:music/src/framework/plugin/plugin_release.dart';
import 'package:music/src/services/app_settings.dart';

const _yt = OfficialPluginInfo(
  id: 'ytmusic',
  name: 'YouTube Music',
  repo: 'ciaotanjiajun/Music-Plugin-YouTubeMusic',
  asset: 'ytmusic.js',
);

const _preTag = 'ytmusic-v2026.12.24.1';
const _preAssetUrl =
    'https://github.com/ciaotanjiajun/Music-Plugin-YouTubeMusic/releases/download/ytmusic-v2026.12.24.1/ytmusic.js';
const _stableUrl =
    'https://github.com/ciaotanjiajun/Music-Plugin-YouTubeMusic/releases/latest/download/ytmusic.js';

const _preOnlyJson = [
  {
    'tag_name': _preTag,
    'draft': false,
    'prerelease': true,
    'assets': [
      {'name': 'ytmusic.js', 'browser_download_url': _preAssetUrl},
    ],
  },
];

const _atomXml = '''<?xml version="1.0" encoding="UTF-8"?>
<feed xmlns="http://www.w3.org/2005/Atom">
  <id>tag:github.com,2008:https://github.com/ciaotanjiajun/Music-Plugin-YouTubeMusic/releases</id>
  <entry>
    <id>tag:github.com,2008:Repository/1/ytmusic-v2026.12.24.1</id>
    <link rel="alternate" type="text/html" href="https://github.com/ciaotanjiajun/Music-Plugin-YouTubeMusic/releases/tag/ytmusic-v2026.12.24.1"/>
    <title>YouTube Music 插件 2026.12.24.1</title>
  </entry>
  <entry>
    <id>tag:github.com,2008:Repository/1/ytmusic-v2026.12.23.9</id>
    <link rel="alternate" type="text/html" href="https://github.com/ciaotanjiajun/Music-Plugin-YouTubeMusic/releases/tag/ytmusic-v2026.12.23.9"/>
    <title>YouTube Music 插件 2026.12.23.9</title>
  </entry>
</feed>
''';

http.Response _jsonResponse(Object body, {bool bom = false, int status = 200}) {
  final encoded = utf8.encode(jsonEncode(body));
  return http.Response.bytes(
    bom ? [0xEF, 0xBB, 0xBF, ...encoded] : encoded,
    status,
    headers: {'content-type': 'application/json; charset=utf-8'},
  );
}

http.Response _textResponse(String body,
    {int status = 200, bool bom = false}) {
  final encoded = utf8.encode(body);
  return http.Response.bytes(
    bom ? [0xEF, 0xBB, 0xBF, ...encoded] : encoded,
    status,
    headers: {'content-type': 'application/atom+xml; charset=utf-8'},
  );
}

Future<T> _withMock<T>(MockClient client, Future<T> Function() body) =>
    http.runWithClient(body, () => client);

void main() {
  setUp(() async {
    await AppSettings.instance
        .setUpdateChannel(AppSettings.updateChannelStable);
    PluginHost.debugSetOfficialPluginsForTest(const [_yt]);
  });

  tearDown(() async {
    PluginHost.debugSetOfficialPluginsForTest(null);
    await AppSettings.instance
        .setUpdateChannel(AppSettings.updateChannelStable);
  });

  test('测试版渠道：仅有 Pre-release 时选中预发布资产', () async {
    await AppSettings.instance.setUpdateChannel(AppSettings.updateChannelBeta);
    String? requested;
    final client = MockClient((req) async {
      requested = req.url.toString();
      return _jsonResponse(_preOnlyJson);
    });
    final url = await _withMock(
      client,
      () => PluginHost.instance.debugResolveOfficialInstallUrl('ytmusic'),
    );
    expect(requested, contains('/repos/ciaotanjiajun/Music-Plugin-YouTubeMusic/releases?per_page=50'));
    expect(url, _preAssetUrl);
    expect(url, isNot(_stableUrl));
  });

  test('测试版渠道：API 403 时降级 releases.atom 取最新 Pre-release', () async {
    await AppSettings.instance.setUpdateChannel(AppSettings.updateChannelBeta);
    var apiCalled = false;
    var atomCalled = false;
    final client = MockClient((req) async {
      if (req.url.host == 'api.github.com') {
        apiCalled = true;
        return _jsonResponse({'message': 'API rate limit exceeded'}, status: 403);
      }
      if (req.url.host == 'github.com' &&
          req.url.path ==
              '/ciaotanjiajun/Music-Plugin-YouTubeMusic/releases.atom') {
        atomCalled = true;
        return _textResponse(_atomXml);
      }
      return _textResponse('unexpected', status: 500);
    });
    final url = await _withMock(
      client,
      () => PluginHost.instance.debugResolveOfficialInstallUrl('ytmusic'),
    );
    expect(apiCalled, isTrue);
    expect(atomCalled, isTrue);
    expect(url, _preAssetUrl);
  });

  test('测试版渠道：API 超时时降级 releases.atom 取最新 Pre-release', () async {
    await AppSettings.instance.setUpdateChannel(AppSettings.updateChannelBeta);
    var atomCalled = false;
    final client = MockClient((req) async {
      if (req.url.host == 'api.github.com') {
        throw TimeoutException('mock api timeout');
      }
      atomCalled = true;
      return _textResponse(_atomXml);
    });
    final url = await _withMock(
      client,
      () => PluginHost.instance.debugResolveOfficialInstallUrl('ytmusic'),
    );
    expect(atomCalled, isTrue);
    expect(url, _preAssetUrl);
  });

  test('测试版渠道：API 与 releases.atom 都失败时抛出可读错误，不静默回退 404', () async {
    await AppSettings.instance.setUpdateChannel(AppSettings.updateChannelBeta);
    final client = MockClient((req) async {
      if (req.url.host == 'api.github.com') {
        return _jsonResponse({'message': 'API rate limit exceeded'}, status: 403);
      }
      return _textResponse('bad gateway', status: 503);
    });
    try {
      await _withMock(
        client,
        () => PluginHost.instance.installOfficialPlugin('ytmusic'),
      );
      fail('应该抛出可读错误而不是回退 stableUrl 下载');
    } on StateError catch (e) {
      expect(e.message, contains('获取YouTube Music测试版发布列表失败'));
      expect(e.message, contains('GitHub API HTTP 403'));
      expect(e.message, contains('releases.atom HTTP 503'));
      expect(e.message, contains('请稍后重试或手动导入 .js'));
      expect(e.message, isNot(contains('HTTP 404')));
      expect(e.message, isNot(equals('下载失败：HTTP 404')));
    }
  });

  test('测试版渠道：API 超时且 atom 也超时，错误原因明确', () async {
    await AppSettings.instance.setUpdateChannel(AppSettings.updateChannelBeta);
    final client = MockClient((req) async {
      throw TimeoutException('mock timeout');
    });
    try {
      await _withMock(
        client,
        () => PluginHost.instance.installOfficialPlugin('ytmusic'),
      );
      fail('应该抛出超时错误');
    } on StateError catch (e) {
      expect(e.message, contains('GitHub API 超时'));
      expect(e.message, contains('releases.atom 超时'));
      expect(e.message, contains('请稍后重试或手动导入 .js'));
      expect(e.message, isNot(contains('HTTP 404')));
    }
  });

  test('稳定版渠道：只走正式版 latest，不请求发布列表 API / atom', () async {
    var networkCalls = 0;
    final client = MockClient((req) async {
      networkCalls++;
      return _textResponse('should not request', status: 500);
    });
    final url = await _withMock(
      client,
      () => PluginHost.instance.debugResolveOfficialInstallUrl('ytmusic'),
    );
    expect(url, _stableUrl);
    expect(networkCalls, 0);
  });

  test('测试版渠道：仓库没有匹配发布时回退正式版 stableUrl', () async {
    await AppSettings.instance.setUpdateChannel(AppSettings.updateChannelBeta);
    var atomCalled = false;
    final client = MockClient((req) async {
      if (req.url.host == 'api.github.com') return _jsonResponse(const []);
      atomCalled = true;
      return _textResponse(_atomXml);
    });
    final url = await _withMock(
      client,
      () => PluginHost.instance.debugResolveOfficialInstallUrl('ytmusic'),
    );
    expect(url, _stableUrl);
    expect(atomCalled, isFalse);
  });

  test('UTF-8 BOM：发布列表 JSON 与 releases.atom 都能正常解析', () async {
    await AppSettings.instance.setUpdateChannel(AppSettings.updateChannelBeta);
    final apiBomClient = MockClient((req) async =>
        _jsonResponse(_preOnlyJson, bom: true));
    expect(
      await _withMock(
        apiBomClient,
        () => PluginHost.instance.debugResolveOfficialInstallUrl('ytmusic'),
      ),
      _preAssetUrl,
    );

    final atomBomClient = MockClient((req) async {
      if (req.url.host == 'api.github.com') {
        return _jsonResponse({'message': 'rate limit'}, status: 403);
      }
      return _textResponse(_atomXml, bom: true);
    });
    expect(
      await _withMock(
        atomBomClient,
        () => PluginHost.instance.debugResolveOfficialInstallUrl('ytmusic'),
      ),
      _preAssetUrl,
    );
  });

  test('测试版资产 404：文案与「发布列表获取失败」区分', () async {
    await AppSettings.instance.setUpdateChannel(AppSettings.updateChannelBeta);
    final client = MockClient((req) async {
      if (req.url.host == 'api.github.com') return _jsonResponse(_preOnlyJson);
      if (req.url.toString() == _preAssetUrl) {
        return http.Response('Not Found', 404);
      }
      return http.Response('unexpected', 500);
    });
    try {
      await _withMock(
        client,
        () => PluginHost.instance.installOfficialPlugin('ytmusic'),
      );
      fail('资产 404 应该抛错');
    } on StateError catch (e) {
      expect(e.message, contains('下载官方插件资产失败'));
      expect(e.message, contains('HTTP 404'));
      expect(e.message, contains('ytmusic-v2026.12.24.1/ytmusic.js'));
      expect(e.message, isNot(contains('获取YouTube Music测试版发布列表失败')));
      expect(e.message, isNot(equals('下载失败：HTTP 404')));
    }
  });

  test('releases.atom 解析：忽略非本插件条目并取最高版本', () {
    final rels = pluginReleasesFromAtom(
      'ytmusic',
      'ytmusic.js',
      'ciaotanjiajun/Music-Plugin-YouTubeMusic',
      '$_atomXml${_atomXml.replaceAll('ytmusic', 'other')}',
    );
    expect(rels.map((r) => r.version).toList(), ['2026.12.24.1', '2026.12.23.9']);
    final latest = latestPluginReleaseFromAtom(
      'ytmusic',
      'ytmusic.js',
      'ciaotanjiajun/Music-Plugin-YouTubeMusic',
      _atomXml,
    );
    expect(latest?.version, '2026.12.24.1');
    expect(latest?.assetUrl, _preAssetUrl);
  });
}