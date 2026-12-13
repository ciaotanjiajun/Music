import 'dart:convert';
import 'dart:math';
import 'dart:typed_data';

import 'package:pointycastle/export.dart';

import '../services/rust_core.dart';

/// 网易云音乐 weapi 接口加密。
///
/// 加密流程与官方 Web 端一致：
/// 1. 用固定 nonce 对 JSON 参数做 AES-128-CBC；
/// 2. 再用 16 位随机密钥二次 AES-128-CBC，得到 `params`；
/// 3. 随机密钥反转后做 RSA 公钥加密（无填充），得到 `encSecKey`。
class WeapiCrypto {
  static const _nonce = '0CoJUm6Qyw8W8jud';
  static const _iv = '0102030405060708';
  static const _publicKey = '010001';
  static const _modulus =
      '00e0b509f6259df8642dbc35662901477df22677ec152b5ff68ace615bb7b725'
      '152b3ab17a876aea8a5aa76d2e417629ec4ee341f56135fccf695280104e0312e'
      'cbda92557c93870114af6c9d05c4f7f0c3685b7a46bee255932575cce10b424d8'
      '13cfe4875d3e82047b97ddef52741d546b8e289dc6935b3ece0462db0a22b8e7';

  static const _chars =
      'abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789';

  static final Random _rnd = Random.secure();

  static String _randomKey(int length) =>
      List.generate(length, (_) => _chars[_rnd.nextInt(_chars.length)]).join();

  /// 返回表单字段 `params` 与 `encSecKey`。
  ///
  /// 优先走 Rust 核心（music_core.dll，flutter+rust），
  /// 加载失败时自动回退到下面的纯 Dart 实现。
  static Map<String, String> encrypt(Map<String, dynamic> payload) {
    final rust = RustCore.weapiEncrypt(payload);
    if (rust != null) return rust;
    final text = jsonEncode(payload);
    final secret = _randomKey(16);
    final params = _aes(_aes(text, _nonce), secret);
    return {'params': params, 'encSecKey': _rsa(secret)};
  }

  static String _aes(String plain, String key) {
    final cipher = PaddedBlockCipher('AES/CBC/PKCS7');
    cipher.init(
      true,
      PaddedBlockCipherParameters(
        ParametersWithIV<KeyParameter>(
          KeyParameter(Uint8List.fromList(utf8.encode(key))),
          Uint8List.fromList(utf8.encode(_iv)),
        ),
        null,
      ),
    );
    final out = cipher.process(Uint8List.fromList(utf8.encode(plain)));
    return base64.encode(out);
  }

  static String _rsa(String secret) {
    final bytes = utf8.encode(secret).reversed.toList();
    final hex = bytes.map((b) => b.toRadixString(16).padLeft(2, '0')).join();
    final m = BigInt.parse(hex, radix: 16);
    final e = BigInt.parse(_publicKey, radix: 16);
    final n = BigInt.parse(_modulus, radix: 16);
    return m.modPow(e, n).toRadixString(16).padLeft(256, '0');
  }
}
