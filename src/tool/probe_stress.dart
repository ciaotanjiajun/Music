// 诊断脚本2：①探测游客歌单接口的真实路径 ②长时间轮询扫码接口观察是否被限流（调试用）
import 'dart:convert';

import 'package:music/src/netease/weapi.dart';
import 'package:http/http.dart' as http;

const host = 'https://music.163.com';
const ua =
    'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/122.0.0.0 Safari/537.36';

final cookies = <String, String>{};

void capture(String? setCookie) {
  if (setCookie == null) return;
  final parts = setCookie.split(RegExp(r',(?=\s*[A-Za-z_][A-Za-z0-9_]*=)'));
  for (final p in parts) {
    final first = p.trim().split(';').first.trim();
    final eq = first.indexOf('=');
    if (eq > 0) cookies[first.substring(0, eq)] = first.substring(eq + 1);
  }
}

Future<String> weapiRaw(String path,
    [Map<String, dynamic> payload = const {}]) async {
  final body = WeapiCrypto.encrypt(payload);
  final resp = await http.post(
    Uri.parse('$host/weapi/$path?csrf_token=${cookies['__csrf'] ?? ''}'),
    headers: {
      'User-Agent': ua,
      'Referer': '$host/',
      'Origin': host,
      'Content-Type': 'application/x-www-form-urlencoded',
      if (cookies.isNotEmpty)
        'Cookie': cookies.entries.map((e) => '${e.key}=${e.value}').join('; '),
    },
    body: {'params': body['params']!, 'encSecKey': body['encSecKey']!},
  );
  capture(resp.headers['set-cookie']);
  final t = utf8.decode(resp.bodyBytes);
  return t.length > 140 ? t.substring(0, 140) : t;
}

Future<void> main() async {
  print('==== ① 游客歌单接口探测 ====');
  final candidates = <String, Map<String, dynamic>>{
    'weapi:playlist/list':
        {'cat': '全部', 'order': 'hot', 'limit': '5', 'offset': '0', 'total': 'true'},
    'weapi:discovery/recommend/playlists': {'limit': '5', 'offset': '0', 'total': 'true'},
    'weapi:personalized': {'limit': '5', 'offset': '0', 'n': '5', 'total': 'true'},
    'weapi:toplist': {'limit': '5', 'offset': '0'},
  };
  for (final e in candidates.entries) {
    final path = e.key.replaceFirst('weapi:', '');
    try {
      print('  [${e.key}] ${await weapiRaw(path, e.value)}');
    } catch (err) {
      print('  [${e.key}] ERROR $err');
    }
  }
  // 旧式明文 api 路径
  try {
    final resp = await http.post(
      Uri.parse('$host/api/top/playlist'),
      headers: {'User-Agent': ua, 'Referer': '$host/'},
      body: {'cat': '全部', 'order': 'hot', 'limit': '5', 'offset': '0', 'total': 'true'},
    );
    final t = utf8.decode(resp.bodyBytes);
    print('  [api:top/playlist] ${t.length > 140 ? t.substring(0, 140) : t}');
  } catch (err) {
    print('  [api:top/playlist] ERROR $err');
  }

  print('==== ② 扫码轮询压力测试（3 秒一次，看何时被限流） ====');
  final keyResp = jsonDecode(await weapiRaw('login/qrcode/unikey', {'type': '1'}))
      as Map<String, dynamic>;
  final key = keyResp['unikey']?.toString() ?? '';
  print('  unikey = $key');
  for (var i = 0; i < 25; i++) {
    await Future<void>.delayed(const Duration(seconds: 3));
    try {
      final t = await weapiRaw('login/qrcode/client/login', {'key': key, 'type': '1'});
      print('  #$i $t');
    } catch (err) {
      print('  #$i ERROR $err');
    }
  }
}
