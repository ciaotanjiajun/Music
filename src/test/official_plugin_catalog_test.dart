import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:music/src/framework/plugin/official_plugin_catalog.dart';

void main() {
  group('parseOfficialPluginCatalog', () {
    test('解析合法目录并保留顺序与字段', () {
      final parsed = parseOfficialPluginCatalog(jsonEncode({
        'schema': 1,
        'plugins': [
          {
            'id': 'netease',
            'name': '网易云音乐',
            'repo': 'ciaotanjiajun/Music-Plugin-Netease',
            'asset': 'netease.js',
          },
          {
            'id': 'bilibili',
            'name': '哔哩哔哩',
            'repo': 'ciaotanjiajun/Music-Plugin-Bilibili',
            'asset': 'bilibili.js',
          },
        ],
      }));
      expect(parsed, isNotNull);
      expect(parsed!.map((p) => p.id).toList(), ['netease', 'bilibili']);
      expect(parsed.first.name, '网易云音乐');
      expect(
        parsed.first.stableUrl,
        'https://github.com/ciaotanjiajun/Music-Plugin-Netease/releases/latest/download/netease.js',
      );
      expect(
        parsed[1].repoUrl,
        'https://github.com/ciaotanjiajun/Music-Plugin-Bilibili',
      );
    });

    test('整体非法时返回 null，交给缓存/内置兜底', () {
      expect(parseOfficialPluginCatalog('not json'), isNull);
      expect(parseOfficialPluginCatalog('[]'), isNull);
      expect(
        parseOfficialPluginCatalog(jsonEncode({'schema': 2, 'plugins': []})),
        isNull,
      );
      expect(
        parseOfficialPluginCatalog(jsonEncode({'schema': 1, 'plugins': []})),
        isNull,
      );
    });

    test('跳过非法条目与重复 id', () {
      final parsed = parseOfficialPluginCatalog(jsonEncode({
        'schema': 1,
        'plugins': [
          {
            'id': 'Bad ID',
            'name': '非法 id',
            'repo': 'a/b',
            'asset': 'a.js',
          },
          {
            'id': 'demo',
            'name': '示例源',
            'repo': 'owner/repo',
            'asset': 'demo.js',
          },
          {
            'id': 'demo',
            'name': '重复示例',
            'repo': 'owner/repo2',
            'asset': 'demo2.js',
          },
          {
            'id': 'nosplit',
            'name': '仓库格式错误',
            'repo': 'nosplit',
            'asset': 'x.js',
          },
          {
            'id': 'badasset',
            'name': '资产格式错误',
            'repo': 'owner/repo',
            'asset': '../x.js',
          },
        ],
      }));
      expect(parsed, isNotNull);
      expect(parsed!.length, 1);
      expect(parsed.single.id, 'demo');
      expect(parsed.single.name, '示例源');
    });
  });

  test('仓库根目录 official_plugins.json 与内置目录保持一致', () {
    final file = File('../official_plugins.json');
    expect(file.existsSync(), isTrue, reason: '仓库根目录必须有官方插件目录');
    final parsed = parseOfficialPluginCatalog(file.readAsStringSync());
    expect(parsed, isNotNull, reason: 'official_plugins.json 必须是合法目录');
    expect(
      parsed!.map((p) => '${p.id}|${p.name}|${p.repo}|${p.asset}').toList(),
      builtinOfficialPlugins
          .map((p) => '${p.id}|${p.name}|${p.repo}|${p.asset}')
          .toList(),
    );
  });
}
