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
  for (final t in ['1000', '1009', '10']) {
    final p = await w('search/get', {'s': '有声书', 'type': t, 'limit': '3', 'offset': '0', 'total': 'true'});
    final r = p['result'] as Map?;
    print('[search/get type=$t] code=${p['code']} resultKeys=${r?.keys.join(',')}');
    if (r != null) {
      for (final k in r.keys) {
        if (r[k] is List && (r[k] as List).isNotEmpty) {
          print('  $k[0]: ${jsonEncode((r[k] as List).first).substring(0, 150)}');
        }
      }
    }
  }
}
