import 'dart:convert';

import 'profile_store.dart';

/// 插件未实现 `auth.cookie.help` 或调用失败时的通用回退文案。
const String kCookieHelpFallbackSummary = '请粘贴完整 Cookie，必须包含登录凭证字段';
const String kCookieHelpFallbackPlaceholder = '粘贴完整 Cookie';
const String kCookieHelpFallbackSteps =
    '浏览器登录后按 F12\n'
    '打开 网络 / Network → 请求标头 / Request Headers\n'
    '找到 Cookie 请求头并复制整行\n'
    '单字段音源可打开 应用 / Application → Cookies\n'
    '复制 / Copy 对应字段';

/// 已登录账号保存下来的 Cookie 快照，按音源分别保存。
class SavedCookie {
  const SavedCookie({
    required this.sourceId,
    required this.accountId,
    required this.nickname,
    required this.cookie,
    required this.savedAt,
  });

  final String sourceId;
  final String accountId;
  final String nickname;
  final String cookie;
  final DateTime savedAt;

  Map<String, Object?> toJson() => {
        'sourceId': sourceId,
        'accountId': accountId,
        'nickname': nickname,
        'cookie': cookie,
        'savedAt': savedAt.toIso8601String(),
      };

  static SavedCookie? fromJson(String sourceId, Object? raw) {
    if (raw is! Map) return null;
    final cookie = (raw['cookie'] ?? '').toString().trim();
    if (cookie.isEmpty) return null;
    final time = DateTime.tryParse((raw['savedAt'] ?? '').toString());
    return SavedCookie(
      sourceId: (raw['sourceId'] ?? sourceId).toString(),
      accountId: (raw['accountId'] ?? '').toString(),
      nickname: (raw['nickname'] ?? '').toString(),
      cookie: cookie,
      savedAt: time ?? DateTime.fromMillisecondsSinceEpoch(0),
    );
  }
}

/// 按音源保存已登录账号 Cookie。
///
/// 只写入 [ProfileStore] 的本地配置；不写日志、不上传。退出登录不调用清除，
/// 账号页提供显式清除入口。
class SavedCookieStore {
  SavedCookieStore._();

  static String keyFor(String sourceId) => 'saved_cookie.$sourceId';

  static SavedCookie? load(String sourceId) {
    if (sourceId.isEmpty) return null;
    try {
      final raw = ProfileStore.instance.getString(keyFor(sourceId));
      if (raw == null || raw.trim().isEmpty) return null;
      return SavedCookie.fromJson(sourceId, jsonDecode(raw));
    } catch (_) {
      return null;
    }
  }

  static Future<void> save(SavedCookie saved) async {
    final trimmedCookie = saved.cookie.trim();
    if (saved.sourceId.isEmpty || trimmedCookie.isEmpty) return;
    final normalized = SavedCookie(
      sourceId: saved.sourceId,
      accountId: saved.accountId,
      nickname: saved.nickname,
      cookie: trimmedCookie,
      savedAt: saved.savedAt,
    );
    await ProfileStore.instance.setString(
      keyFor(saved.sourceId),
      jsonEncode(normalized.toJson()),
    );
    await ProfileStore.instance.flush();
  }

  static Future<void> clear(String sourceId) async {
    if (sourceId.isEmpty) return;
    await ProfileStore.instance.remove(keyFor(sourceId));
    await ProfileStore.instance.flush();
  }
}

/// Cookie 脱敏展示：保留字段名，值最多露出末 4 位；不得用于日志输出。
String maskCookie(String raw) {
  final text = raw.trim();
  if (text.isEmpty) return '';

  String maskValue(String value) {
    if (value.length <= 6) return '••••';
    if (value.length <= 10) return '••••${value.substring(value.length - 2)}';
    return '••••${value.substring(value.length - 4)}';
  }

  final parts = <String>[];
  for (final segment in text.split(';')) {
    final item = segment.trim();
    if (item.isEmpty) continue;
    final eq = item.indexOf('=');
    if (eq <= 0) {
      parts.add(maskValue(item));
    } else {
      final name = item.substring(0, eq).trim();
      final value = item.substring(eq + 1).trim();
      parts.add('$name=${maskValue(value)}');
    }
  }
  if (parts.isEmpty) return maskValue(text);
  // 字段过多时只展示前 4 个字段，避免卡片被撑长。
  if (parts.length > 4) {
    return '${parts.take(4).join('; ')}; …';
  }
  return parts.join('; ');
}

final RegExp _cookiePairRe = RegExp(
  r'((?:^|[;\s])(?:uin|qm_keyst|qqmusic_key|MUSIC_U|SESSDATA|KuGoo|__Secure-3PAPISID)\s*=\s*)([^;\s,]+)',
  caseSensitive: false,
);

/// 对外展示/写入状态的错误文案脱敏：不输出完整 Cookie 或常见凭据字段值。
String redactCookieText(String text, {String? rawCookie}) {
  var out = text;
  final raw = rawCookie?.trim() ?? '';
  if (raw.length >= 4) {
    out = out.replaceAll(raw, '••••');
  }
  out = out.replaceAllMapped(_cookiePairRe, (m) => '${m[1]}••••');
  return out;
}

/// 保存时间展示，固定 `yyyy-MM-dd HH:mm`，不用圆括号。
String formatSavedCookieTime(DateTime time) {
  String two(int n) => n.toString().padLeft(2, '0');
  return '${time.year}-${two(time.month)}-${two(time.day)} '
      '${two(time.hour)}:${two(time.minute)}';
}