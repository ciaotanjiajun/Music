import 'rust_core.dart';

/// 插件未实现 `auth.cookie.help` 或调用失败时的通用回退文案。
const String kCookieHelpFallbackSummary = '请粘贴完整 Cookie，必须包含登录凭证字段';
const String kCookieHelpFallbackPlaceholder = '粘贴完整 Cookie';
const String kCookieHelpFallbackSteps =
    '浏览器登录后按 F12\n'
    '打开 网络 / Network → 请求标头 / Request Headers\n'
    '找到 Cookie 请求头并复制整行\n'
    '单字段音源可打开 应用 / Application → Cookies\n'
    '复制 / Copy 对应字段';

/// 已登录账号保存下来的 Cookie 快照，仅作为 Rust 存储快照的只读 DTO。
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

/// 按音源保存 Cookie。解析、校验、持久化与脱敏全部由 Rust music_core 负责，
/// Dart 只转发命令并渲染返回的 Rust 快照。
class SavedCookieStore {
  SavedCookieStore._();

  static String keyFor(String sourceId) => 'saved_cookie.$sourceId';

  static SavedCookie? load(String sourceId) {
    if (sourceId.isEmpty) return null;
    final out = RustCore.coreCommand(
        'storage', 'savedCookieLoad', {'sourceId': sourceId});
    final result = out['result'];
    final saved = result is Map ? result['saved'] : null;
    return SavedCookie.fromJson(sourceId, saved);
  }

  static Future<void> save(SavedCookie saved) async {
    final trimmedCookie = saved.cookie.trim();
    if (saved.sourceId.isEmpty || trimmedCookie.isEmpty) return;
    RustCore.coreCommand('storage', 'savedCookieSave', {
      'sourceId': saved.sourceId,
      'accountId': saved.accountId,
      'nickname': saved.nickname,
      'cookie': trimmedCookie,
      'savedAt': saved.savedAt.toIso8601String(),
    });
  }

  static Future<void> clear(String sourceId) async {
    if (sourceId.isEmpty) return;
    RustCore.coreCommand('storage', 'savedCookieClear', {'sourceId': sourceId});
  }
}

/// Cookie 脱敏展示：由 Rust 解析并掩码，Dart 不保留正则解析逻辑。
String maskCookie(String raw) {
  final text = raw.trim();
  if (text.isEmpty) return '';
  final out = RustCore.coreCommand('network', 'maskCookie', {'cookie': text});
  final result = out['result'];
  return result is Map ? (result['masked'] ?? '').toString() : '';
}

/// 错误文案脱敏：由 Rust 统一替换完整 Cookie 与常见凭据字段值。
String redactCookieText(String text, {String? rawCookie}) {
  final out = RustCore.coreCommand('network', 'redact', {
    'text': text,
    'rawCookie': rawCookie ?? '',
  });
  final result = out['result'];
  return result is Map ? (result['text'] ?? text).toString() : text;
}

/// 保存时间展示，固定 `yyyy-MM-dd HH:mm`，不用圆括号。
String formatSavedCookieTime(DateTime time) {
  String two(int n) => n.toString().padLeft(2, '0');
  return '${time.year}-${two(time.month)}-${two(time.day)} '
      '${two(time.hour)}:${two(time.minute)}';
}
