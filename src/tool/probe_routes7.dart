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
  for (final path in ['search/get', 'search/complex/web', 'search/pc', 'cloudsearch/all/search', 'search']) {
    try {
      final p = await w(path, {'s': '石头歌', 'type': '1', 'limit': '2', 'offset': '0', 'total': 'true'});
      print('[$path] code=${p['code']} keys=${p.keys.join(',')}${p['result'] is Map ? ' resultKeys=' + (p['result'] as Map).keys.join(',') : ''}');
    } catch (e) { print('[$path] ERR $e'); }
  }
}
