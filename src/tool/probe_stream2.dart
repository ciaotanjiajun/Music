// 诊断脚本10：多次取播放地址，测试不同 CDN 域名的可用性（调试用）
import 'dart:convert';
import 'dart:io';

import 'package:music/src/netease/weapi.dart';
import 'package:http/http.dart' as http;

const host = 'https://music.163.com';
const ua =
    'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/122.0.0.0 Safari/537.36';

Future<void> main() async {
  final prefsFile = File(
      '${Platform.environment['APPDATA']}\\com.example\\cloud_player\\shared_preferences.json');
  final prefs = jsonDecode(prefsFile.readAsStringSync()) as Map<String, dynamic>;
  final cookies = Map<String, String>.from(
      jsonDecode(prefs['flutter.ncm_cookies'] as String) as Map);

  Future<String?> fetchUrl(int id) async {
    final body =
        WeapiCrypto.encrypt({'ids': jsonEncode([id]), 'br': '320000'});
    final resp = await http.post(
      Uri.parse(
          '$host/weapi/song/enhance/player/url?csrf_token=${cookies['__csrf'] ?? ''}'),
      headers: {
        'User-Agent': ua,
        'Referer': '$host/',
        'Content-Type': 'application/x-www-form-urlencoded',
        'Cookie': cookies.entries.map((e) => '${e.key}=${e.value}').join('; '),
      },
      body: {'params': body['params']!, 'encSecKey': body['encSecKey']!},
    );
    final json = jsonDecode(utf8.decode(resp.bodyBytes)) as Map<String, dynamic>;
    final data = json['data'];
    if (data is List && data.isNotEmpty) {
      return (data.first as Map)['url'] as String?;
    }
    return null;
  }

  Future<bool> tryStream(String url) async {
    try {
      final r = await http
          .get(Uri.parse(url), headers: {'Range': 'bytes=0-2047'})
          .timeout(const Duration(seconds: 5));
      return r.statusCode == 200 || r.statusCode == 206;
    } catch (_) {
      return false;
    }
  }

  for (final id in [29307041, 1356248072, 718765]) {
    for (var i = 0; i < 3; i++) {
      final url = await fetchUrl(id);
      if (url == null) {
        print('id=$id #$i url=null');
        continue;
      }
      final uri = Uri.parse(url);
      final ok = await tryStream(url);
      print('id=$id #$i host=${uri.host} ok=$ok');
    }
  }
}
