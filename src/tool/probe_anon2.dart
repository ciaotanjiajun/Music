// 诊断脚本6：验证游客 MUSIC_A 静态 token 与 /api/register/anonimous（调试用）
import 'dart:convert';

import 'package:music/src/netease/weapi.dart';
import 'package:http/http.dart' as http;

const host = 'https://music.163.com';
const ua =
    'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/122.0.0.0 Safari/537.36';

// NeteaseCloudMusicApi 的 config.anonymous_token（文档示例中抓到的 MUSIC_A 值）
const anonToken =
    'bf8bfeabb1aa84f9c8c3906c04a04fb864322804c83f5d607e91a04eae463c9436bd1a17ec353cf7ae828e194cadae835b08cd50c26c5c2b993166e004087dd32a6e15f85ca34515067c97fb050751446fc7c3df09ff8c448b114540caa07eb4807e650dd04abd3fb8130b7ae43fcc5b';

final client = http.Client();

Future<Map<String, dynamic>> weapi(String path, Map<String, dynamic> payload,
    Map<String, String> cookies) async {
  final body = WeapiCrypto.encrypt(payload);
  final resp = await client.post(
    Uri.parse('$host/weapi/$path?csrf_token=${cookies['__csrf'] ?? ''}'),
    headers: {
      'User-Agent': ua,
      'Referer': '$host/',
      'Origin': host,
      'Content-Type': 'application/x-www-form-urlencoded',
      'Cookie': cookies.entries.map((e) => '${e.key}=${e.value}').join('; '),
    },
    body: {'params': body['params']!, 'encSecKey': body['encSecKey']!},
  );
  return jsonDecode(utf8.decode(resp.bodyBytes)) as Map<String, dynamic>;
}

Future<void> main() async {
  final ids = [33911781, 29307041, 718765];

  print('== A. 带 MUSIC_A 静态 token 取播放地址 ==');
  final cookies = {'MUSIC_A': anonToken};
  final r1 = await weapi(
      'song/enhance/player/url', {'ids': jsonEncode(ids), 'br': '320000'}, cookies);
  final d1 = r1['data'];
  if (d1 is List) {
    for (final d in d1) {
      print('  id=${d['id']} code=${d['code']} url=${d['url']}');
    }
  } else {
    print('  raw=${jsonEncode(r1)}');
  }

  print('== B. 明文 api/register/anonimous ==');
  for (final method in ['POST', 'GET']) {
    try {
      final resp = method == 'POST'
          ? await client.post(Uri.parse('$host/api/register/anonimous'),
              headers: {'User-Agent': ua, 'Referer': '$host/'}, body: {})
          : await client.get(Uri.parse('$host/api/register/anonimous'),
              headers: {'User-Agent': ua, 'Referer': '$host/'});
      final t = utf8.decode(resp.bodyBytes);
      print('  [$method] ${resp.statusCode} ${t.length > 200 ? t.substring(0, 200) : t}');
    } catch (e) {
      print('  [$method] ERROR $e');
    }
  }

  print('== C. 带 MUSIC_A 看歌单详情能否出曲目（对照） ==');
  final r3 = await weapi('v6/playlist/detail', {'id': '18428485896', 'n': '3', 's': '0'}, cookies);
  print('  code=${r3['code']}');
}
