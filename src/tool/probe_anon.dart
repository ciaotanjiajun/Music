// 诊断脚本5：验证匿名会话（register/anonimous）能否解锁歌曲播放地址（调试用）
import 'dart:convert';

import 'package:music/src/netease/weapi.dart';
import 'package:http/http.dart' as http;

const host = 'https://music.163.com';
const ua =
    'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/122.0.0.0 Safari/537.36';

final client = http.Client();
final cookies = <String, String>{};

void mergeCookie(String raw) {
  // 与 App 的 _captureCookies 一致：只按顶层逗号切分，丢弃 Max-Age/Path 等属性
  for (final part in raw.split(RegExp(r',(?=\s*[A-Za-z_][A-Za-z0-9_]*=)'))) {
    final first = part.trim().split(';').first.trim();
    final eq = first.indexOf('=');
    if (eq > 0) {
      final n = first.substring(0, eq);
      final v = first.substring(eq + 1);
      if (RegExp(r'^[A-Za-z_][A-Za-z0-9_]*$').hasMatch(n) &&
          v.isNotEmpty &&
          v != 'deleted') {
        cookies[n] = v;
      }
    }
  }
}

Future<Map<String, dynamic>> weapi(String path,
    [Map<String, dynamic>? payload]) async {
  final body = WeapiCrypto.encrypt(payload ?? const {});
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
  final sc = resp.headers['set-cookie'];
  if (sc != null) mergeCookie(sc);
  final json = jsonDecode(utf8.decode(resp.bodyBytes)) as Map<String, dynamic>;
  if (json['cookie'] is String) mergeCookie(json['cookie'] as String);
  return json;
}

Future<void> main() async {
  print('== 1. 匿名注册 register/anonimous ==');
  final reg = await weapi('register/anonimous', {});
  print('  code=${reg['code']} userId=${reg['userId']} keys=${reg.keys.toList()}');
  print('  cookies now = ${cookies.keys.toList()}');

  print('== 2. 匿名会话取播放地址（此前全部 404） ==');
  final ids = [33911781, 29307041, 718765];
  final url = await weapi(
      'song/enhance/player/url', {'ids': jsonEncode(ids), 'br': '320000'});
  final data = url['data'];
  if (data is List) {
    for (final d in data) {
      print('  id=${d['id']} code=${d['code']} url=${d['url']}');
    }
  }
  print('== 3. 对照：song/url/v1 ==');
  final v1 = await weapi(
      'song/url/v1', {'ids': jsonEncode(ids), 'level': 'exhigh', 'encodeType': 'flac'});
  print('  raw = ${jsonEncode(v1)}');
}
