import 'dart:convert';
import 'dart:io';
import 'package:music/src/netease/weapi.dart';
import 'package:http/http.dart' as http;

Future<void> main() async {
  final prefsFile = File(r'C:\Users\Admin\AppData\Roaming\com.example\cloud_player\shared_preferences.json');
  final prefs = jsonDecode(prefsFile.readAsStringSync()) as Map<String, dynamic>;
  final cookies = Map<String, String>.from(jsonDecode(prefs['flutter.ncm_cookies'] as String) as Map);
  Future<Map<String, dynamic>> w(String path, Map<String, dynamic> payload) async {
    final body = WeapiCrypto.encrypt(payload);
    final resp = await http.post(Uri.parse('https://music.163.com/weapi/$path?csrf_token=${cookies['__csrf'] ?? ''}'),
      headers: {'User-Agent': 'Mozilla/5.0', 'Referer': 'https://music.163.com/', 'Content-Type': 'application/x-www-form-urlencoded', 'Cookie': cookies.entries.map((e) => '${e.key}=${e.value}').join('; ')},
      body: {'params': body['params']!, 'encSecKey': body['encSecKey']!});
    final raw = utf8.decode(resp.bodyBytes);
    return raw.isEmpty ? <String, dynamic>{} : jsonDecode(raw) as Map<String, dynamic>;
  }

  const uid = 495691767;
  final d = await w('user/detail/$uid', {});
  print('== user/detail == code=${d['code']} keys=${d.keys.join(',')}');
  print('level=${d['level']} (${d['level']?.runtimeType})  listenSongs=${d['listenSongs']} (${d['listenSongs']?.runtimeType})  listenedSongs=${d['listenedSongs']} (${d['listenedSongs']?.runtimeType})');
  final p = d['profile'];
  print('profile runtimeType=${p.runtimeType}');
  if (p is Map) {
    for (final k in ['nickname', 'birthday', 'province', 'city', 'follows', 'followeds', 'eventCount', 'signature']) {
      print('  profile[$k] = ${p[k]} (${p[k]?.runtimeType})');
    }
  }

  // 粉丝/关注列表路由探测
  final tries = <(String, Map<String, dynamic>)>[
    ('user/getfollows/$uid', {'limit': '5', 'offset': '0'}),
    ('user/followeds/$uid', {'limit': '5', 'offset': '0'}),
    ('user/followeds', {'userId': '$uid', 'limit': '5', 'offset': '0'}),
  ];
  for (final (path, payload) in tries) {
    try {
      final f = await w(path, payload);
      final keys = f.keys.join(',');
      print('[$path] code=${f['code']} keys=$keys');
      if (f['follow'] is List && (f['follow'] as List).isNotEmpty) {
        final first = (f['follow'] as List).first;
        if (first is Map) print('  follow[0] keys=${first.keys.join(',')} nickname=${first['nickname']}');
      }
      if (f['followeds'] is List && (f['followeds'] as List).isNotEmpty) {
        final first = (f['followeds'] as List).first;
        if (first is Map) print('  followeds[0] keys=${first.keys.join(',')} nickname=${first['nickname']}');
      }
    } catch (e) {
      print('[$path] ERR $e');
    }
  }
}
