// 诊断脚本8：暴力尝试 eapi digest 的多种路径写法（调试用）
import 'dart:convert';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:http/http.dart' as http;
import 'package:pointycastle/export.dart';

const host = 'https://music.163.com';
const ua =
    'Mozilla/5.0 (Linux; Android 10) AppleWebKit/537.36 (KHTML, like Gecko) Version/4.0 Chrome/122.0.0.0 Mobile Safari/537.36';
const eapiKey = 'e82ckenh8dichen8';

final client = http.Client();

String aesEcbHexUpper(String plain) {
  final cipher = PaddedBlockCipher('AES/ECB/PKCS7');
  cipher.init(
      true,
      PaddedBlockCipherParameters(
          KeyParameter(Uint8List.fromList(utf8.encode(eapiKey))), null));
  return cipher
      .process(Uint8List.fromList(utf8.encode(plain)))
      .map((b) => b.toRadixString(16).padLeft(2, '0'))
      .join()
      .toUpperCase();
}

Future<void> tryVariant(String tag, String digestUrl, String postPath,
    Map<String, dynamic> data, bool withHeader) async {
  if (withHeader) {
    data['header'] = {
      'osver': '10',
      'appver': '8.7.01',
      'versioncode': '140',
      'buildver': '1234567890',
      'resolution': '1920x1080',
      'os': 'android',
      'requestId': '1700000000000_0001',
    };
  }
  final bodyJson = jsonEncode(data);
  final digest =
      md5.convert(utf8.encode('nobody$digestUrl' 'md5' '$bodyJson' '1625n4i26k5a1s4d')).toString();
  final params = aesEcbHexUpper('$digestUrl-36cf-$bodyJson-36cf-$digest');
  try {
    final resp = await client.post(Uri.parse('$host$postPath'),
        headers: {
          'User-Agent': ua,
          'Referer': '$host/',
          'Content-Type': 'application/x-www-form-urlencoded',
        },
        body: {'params': params});
    final raw = utf8.decode(resp.bodyBytes);
    print('  [$tag] HTTP ${resp.statusCode} len=${raw.length} '
        'body=${raw.length > 160 ? raw.substring(0, 160) : raw}');
  } catch (e) {
    print('  [$tag] ERROR $e');
  }
}

Future<void> main() async {
  final paths = {
    'api+slash': '/api/register/anonimous',
    'bare': 'register/anonimous',
    'eapi+slash': '/eapi/register/anonimous',
  };
  for (final e in paths.entries) {
    await tryVariant('${e.key} +header', e.value, '/eapi/register/anonimous',
        {}, true);
    await tryVariant('${e.key} -header', e.value, '/eapi/register/anonimous',
        {}, false);
  }
}
