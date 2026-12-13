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
  print('[search type1 retry] code=${s1['code']} songs=${s1['result'] is Map && (s1['result'] as Map)['songs'] is List ? ((s1['result'] as Map)['songs'] as List).length : 'null'}');
  for (final cat in ['有声书', '听书']) {
    final pl = await w('playlist/list', {'cat': cat, 'order': 'hot', 'limit': '5', 'offset': '0', 'total': 'true'});
    final list = pl['playlists'];
    print('[playlist/list cat=$cat] code=${pl['code']} n=${list is List ? list.length : 'null'}');
    if (list is List && list.isNotEmpty) {
      print('  ${jsonEncode(list.first).substring(0, 160)}');
    }
  }
}
