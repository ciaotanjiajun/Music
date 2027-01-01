import 'package:flutter_test/flutter_test.dart';
import 'package:music/src/framework/platform/platform_facts.dart';
import 'package:music/src/services/rust_core.dart';

void main() {
  setUpAll(RustCore.ensureCoreAvailable);
  group('Android 公共存储路径归一', () {
    test('别名前缀统一为 /storage/emulated/0', () {
      expect(
        canonicalAndroidStoragePath('/sdcard/music/随意是一种天赋.flac'),
        '/storage/emulated/0/music/随意是一种天赋.flac',
      );
      expect(
        canonicalAndroidStoragePath('/storage/self/primary/Music//a.mp3'),
        '/storage/emulated/0/Music/a.mp3',
      );
      expect(canonicalAndroidStoragePath('/mnt/sdcard'), '/storage/emulated/0');
      expect(canonicalAndroidStoragePath('/sdcard/'), '/storage/emulated/0');
      expect(
        canonicalAndroidStoragePath('/storage/emulated/0/Music/a.mp3'),
        '/storage/emulated/0/Music/a.mp3',
      );
    });

    test('非公共存储路径保持原样', () {
      expect(
        canonicalAndroidStoragePath('/data/user/0/com.rinagi.music/files/a.mp3'),
        '/data/user/0/com.rinagi.music/files/a.mp3',
      );
    });

    test('EXTERNAL_STORAGE=/sdcard 时默认根不再重复扫同一目录', () {
      final facts = PlatformFacts(
        os: 'android',
        env: const {'EXTERNAL_STORAGE': '/sdcard'},
        pathSeparator: '/',
        directoryExists: (p) => p.toLowerCase() == '/storage/emulated/0/music',
      );
      expect(facts.defaultMusicRoots(), ['/storage/emulated/0/Music']);
      expect(
        facts.storageKey('/sdcard/music/a.mp3'),
        facts.storageKey('/storage/emulated/0/Music/a.mp3'),
      );
    });

    test('Android 存储 key 大小写不敏感，Linux 保留大小写', () {
      const android = PlatformFacts(
        os: 'android',
        env: {},
        pathSeparator: '/',
      );
      expect(android.storageKey('/storage/emulated/0/Music/A.mp3'),
          android.storageKey('/sdcard/music/a.mp3'));
      const linux = PlatformFacts(
        os: 'linux',
        env: {},
        pathSeparator: '/',
      );
      expect(linux.storageKey('/home/a/Music/A.mp3'),
          isNot(linux.storageKey('/home/a/Music/a.mp3')));
    });
  });
}