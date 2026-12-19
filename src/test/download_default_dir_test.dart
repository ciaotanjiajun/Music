import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:music/src/services/download_manager.dart';

void main() {
  test('默认下载目录是系统用户的 Music 文件夹', () {
    final dir = DownloadManager.defaultDir();
    if (Platform.isAndroid) {
      expect(dir, '/storage/emulated/0/Music');
    } else {
      final env = Platform.environment;
      final home = env['USERPROFILE'] ?? env['HOME'] ?? Directory.current.path;
      expect(dir, [home, 'Music'].join(Platform.pathSeparator));
    }
    expect(dir.endsWith('音乐下载'), isFalse);
  });

  test('旧默认目录识别为待迁移，新默认目录保持不动', () {
    expect(
      DownloadManager.isLegacyDefaultPath(DownloadManager.legacyDefaultDir()),
      isTrue,
    );
    expect(
      DownloadManager.isLegacyDefaultPath(DownloadManager.defaultDir()),
      isFalse,
    );
  });
}