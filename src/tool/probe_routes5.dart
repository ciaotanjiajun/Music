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
  final s1 = await w('cloudsearch/pc/search', {'s': '石头歌', 'type': '1', 'limit': '2', 'offset': '0', 'total': 'true'});
  print('[search type1] code=${s1['code']} resultKeys=${s1['result'] is Map ? (s1['result'] as Map).keys.join(',') : 'null'}');
  final dj = await w('personalized/djprogram', {'limit': '5'});
  final res = dj['result'] as List;
  final prog = (res.first as Map)['program'] as Map;
  final radio = prog['radio'] as Map?;
  print('radio keys: ${radio?.keys.join(',')}');
  print('radio id=${radio?['id']} name=${radio?['name']}');
  final rid = radio?['id'];
  if (rid != null) {
    for (final payload in [
      {'limit': '5', 'offset': '0', 'asc': 'false'},
      {'limit': '5', 'offset': '0', 'asc': 'true'},
    ]) {
      final p = await w('dj/program/$rid', payload);
      print('[dj/program/$rid] payload=$payload code=${p['code']} keys=${p.keys.join(',')}');
      final keys = p.keys.where((k) => p[k] is List).join(',');
      print('  list keys: $keys');
      for (final k in p.keys) {
        if (p[k] is List && (p[k] as List).isNotEmpty) {
          print('  $k[0]: ${jsonEncode((p[k] as List).first).substring(0, 160)}');
        }
      }
    }
  }
}
