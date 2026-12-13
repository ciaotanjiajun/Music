// 诊断脚本12：验证 eapi PC 扫码登录（type=3）的各种加密组合（调试用）
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:http/http.dart' as http;
import 'package:pointycastle/export.dart';

const eapiKey = 'e82ckenh8dichen8';
const ua =
    'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/124.0.0.0 Safari/537.36 Edg/124.0.0.0';

String aesEcbHex(String plain) {
  final cipher = PaddedBlockCipher('AES/ECB/PKCS7');
  cipher.init(
    true,
    PaddedBlockCipherParameters(
      KeyParameter(Uint8List.fromList(utf8.encode(eapiKey))),
      null,
    ),
  );
  final out = cipher.process(Uint8List.fromList(utf8.encode(plain)));
  return out.map((b) => b.toRadixString(16).padLeft(2, '0')).join().toUpperCase();
}

String eapiParams(String url, String text, {required bool legacy}) {
  final msg = legacy
      ? 'nobody${url}use${text}requestify'
      : 'nobody${url}use${text}md5forencrypt';
  final digest = md5.convert(utf8.encode(msg)).toString();
  final sep = legacy ? '-36cf-' : '-36cd479b6b5-';
  return aesEcbHex('$url$sep$text$sep$digest');
}

Future<void> main() async {
  for (final reqPath in ['/eapi/login/qrcode/unikey', '/api/login/qrcode/unikey']) {
    for (final legacy in [false, true]) {
      final text = jsonEncode({'type': 3});
      final params = eapiParams(reqPath, text, legacy: legacy);
      try {
        final resp = await http.post(
          Uri.parse('https://music.163.com$reqPath'),
          headers: {
            'User-Agent': ua,
            'Referer': 'https://music.163.com/',
            'Content-Type': 'application/x-www-form-urlencoded',
            'Cookie': 'os=pcver; appver=3.0.10;',
          },
          body: {'params': params},
        ).timeout(const Duration(seconds: 8));
        final body = utf8.decode(resp.bodyBytes);
        final short = body.length > 120 ? body.substring(0, 120) : body;
        print('${legacy ? "旧版requestify" : "新版md5forencrypt"} $reqPath -> HTTP=${resp.statusCode} $short');
      } catch (e) {
        print('${legacy ? "旧版requestify" : "新版md5forencrypt"} $reqPath -> 异常 $e');
      }
    }
  }
}
