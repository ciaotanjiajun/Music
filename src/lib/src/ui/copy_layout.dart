/// 说明性文案的排版工具。
///
/// 这里只处理整句说明：按语义拆行、去掉竖线、清理空段，并保证结果末尾不
/// 带换行或空格。短元数据里的竖线分隔（如「3 首 | 作者」）不经过这里。
library;

/// 把「|」分隔的说明拆成语义行，去掉竖线和空段；段间只留一个换行符。
///
/// 结果会逐段 trim，末尾不留换行、空行或空格。两段以上时第一段放第一行，
/// 其余段用分号并到第二行，保证最多两行语义。
String pipeDescriptionLines(String raw) {
  final parts = raw
      .split('|')
      .map((e) => e.trim())
      .where((e) => e.isNotEmpty)
      .toList();
  if (parts.isEmpty) return '';
  if (parts.length == 1) return parts[0];
  if (parts.length == 2) return '${parts[0]}\n${parts[1]}';
  return '${parts[0]}\n${parts.sublist(1).join('；')}';
}

/// Cookie 摘要：按竖线拆成精确两行，不显示竖线，末尾不留换行或空格。
String cookieSummaryText(String raw) => pipeDescriptionLines(raw);

/// Cookie 获取步骤：先按已有换行拆，再按箭头「→」拆，逐项 trim 并去掉空项。
///
/// 数组形式的 steps 在解析模型里已经用换行连接，因此每个数组项会自然保持
/// 为独立步骤；含箭头的步骤继续拆开，避免整段说明塞进一个 Text 自动折行。
List<String> cookieStepLines(String raw) {
  final result = <String>[];
  for (final line in raw.split(RegExp(r'\r\n|\r|\n'))) {
    for (final part in line.split('→')) {
      final text = part.trim();
      if (text.isNotEmpty) result.add(text);
    }
  }
  return result;
}

/// 把若干句语义完整的分句拼成多行说明：逐行 trim、去掉空行，末尾不留换行。
String semanticLines(Iterable<String> lines) =>
    lines.map((e) => e.trim()).where((e) => e.isNotEmpty).join('\n');