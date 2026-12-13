// 诊断脚本9：登录态下取播放地址并直接拉流，定位播放失败在哪一层（调试用）
import 'dart:convert';
import 'dart:io';

import 'package:music/src/netease/weapi.dart';
import 'package:http/http.dart' as http;

const host = 'https://music.163.com';
const ua =
    'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/122.0.0.0 Safari/537.36';

Future<void> main() async {
  // 1. 读取 App 保存的登录 cookie
  final prefsFile = File(
      '${Platform.environment['APPDATA']}\\com.example\\cloud_player\\shared_preferences.json');
  final prefs = jsonDecode(prefsFile.readAsStringSync()) as Map<String, dynamic>;
  final cookies = Map<String, String>.from(
      jsonDecode(prefs['flutter.ncm_cookies'] as String) as Map);
  print('cookies = ${cookies.keys.toList()}');

  // 2. 取播放地址
  final body = WeapiCrypto.encrypt(
      {'ids': jsonEncode([29307041]), 'br': '320000'});
  final resp = await http.post(
    Uri.parse('$host/weapi/song/enhance/player/url?csrf_token=${cookies['__csrf'] ?? ''}'),
    headers: {
      'User-Agent': ua,
      'Referer': '$host/',
      'Origin': host,
      'Content-Type': 'application/x-www-form-urlencoded',
      'Cookie': cookies.entries.map((e) => '${e.key}=${e.value}').join('; '),
    },
    body: {'params': body['params']!, 'encSecKey': body['encSecKey']!},
  );
  final json = jsonDecode(utf8.decode(resp.bodyBytes)) as Map<String, dynamic>;
  final data = json['data'];
  String? url;
  if (data is List && data.isNotEmpty) {
    url = (data.first as Map)['url'] as String?;
  }
  print('url = $url');
  if (url == null) return;

  // 3. 直接拉流：不同 UA / 有无 Referer 分别试
  Future<void> probeHttp(String tag, Map<String, String> headers) async {
    try {
      final r = await http.get(Uri.parse(url!),
          headers: {'Range': 'bytes=0-1023', ...headers});
      print('  [$tag] HTTP ${r.statusCode} bytes=${r.bodyBytes.length}');
    } catch (e) {
      print('  [$tag] ERROR $e');
    }
  }

  await probeHttp('默认UA 无Referer', {});
  await probeHttp('浏览器UA 无Referer', {'User-Agent': ua});
  await probeHttp('浏览器UA+Referer', {'User-Agent': ua, 'Referer': '$host/'});
  await probeHttp('just_audio UA', {'User-Agent': 'just_audio'});
}
