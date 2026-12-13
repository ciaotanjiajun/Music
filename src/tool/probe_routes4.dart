import 'dart:convert';
import 'dart:io';
import 'package:music/src/netease/weapi.dart';
import 'package:http/http.dart' as http;
Future<void> main() async {
  final prefsFile = File(r'C:\Users\Admin\AppData\Roaming\com.example\cloud_player\shared_preferences.json');
  final prefs = jsonDecode(prefsFile.readAsStringSync()) as Map<String, dynamic>;
  final cookies = Map<String, String>.from(jsonDecode(prefs['flutter.ncm_cookies'] as String) as Map);
  Future<void> t(String tag, String path, Map<String, dynamic> payload, String? listKey) async {
    final body = WeapiCrypto.encrypt(payload);
    final resp = await http.post(Uri.parse('https://music.163.com/weapi/$path?csrf_token=${cookies['__csrf'] ?? ''}'),
      headers: {'User-Agent': 'Mozilla/5.0', 'Referer': 'https://music.163.com/', 'Content-Type': 'application/x-www-form-urlencoded', 'Cookie': cookies.entries.map((e) => '${e.key}=${e.value}').join('; ')},
      body: {'params': body['params']!, 'encSecKey': body['encSecKey']!});
    final raw = utf8.decode(resp.bodyBytes);
    final json = raw.isEmpty ? <String, dynamic>{} : jsonDecode(raw) as Map<String, dynamic>;
    print('[$tag] code=${json['code']} msg=${json['message'] ?? json['msg'] ?? ''}');
    if (listKey != null) {
      final list = json[listKey];
      if (list is List && list.isNotEmpty && list.first is Map) {
        print('  ${listKey}[0]: ${jsonEncode(list.first).substring(0, 180)}');
      } else { print('  $listKey 空'); }
    }
  }
  await t('search1000 有声书', 'cloudsearch/pc/search', {'s': '有声书', 'type': '1000', 'limit': '3', 'offset': '0', 'total': 'true'}, 'result');
  await t('search10 专辑', 'cloudsearch/pc/search', {'s': '周杰伦', 'type': '10', 'limit': '3', 'offset': '0', 'total': 'true'}, 'result');
}
