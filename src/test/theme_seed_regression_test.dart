import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:music/src/framework/source/music_source.dart';
import 'package:music/src/services/app_settings.dart';
import 'package:music/src/state/monet_controller.dart';
import 'package:music/src/state/player_controller.dart';
import 'package:music/src/theme/brand_color.dart';
import 'package:music/src/ui/theme.dart';

class _ThemeFakeSource implements MusicSource {
  @override
  String get id => 'theme-test';
  @override
  String get displayName => '主题测试音源';
  @override
  Set<String> get capabilities => const {};
  @override
  bool get hasSession => false;
  @override
  bool supports(String capability) => false;
  @override
  dynamic noSuchMethod(Invocation invocation) => null;
}

ColorScheme _tonalSpot(Color seed, Brightness brightness) =>
    ColorScheme.fromSeed(
      seedColor: seed,
      brightness: brightness,
      dynamicSchemeVariant: DynamicSchemeVariant.tonalSpot,
    );

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('品牌种子常量有单一来源，主题与莫奈回退都指向它', () {
    expect(AppTheme.seed, kBrandSeed);
    expect(MonetController.fallback, kBrandSeed);
  });

  test('AppTheme 亮色与暗色默认 scheme 使用品牌种子和 tonalSpot', () {
    expect(
      AppTheme.light().colorScheme,
      _tonalSpot(kBrandSeed, Brightness.light),
    );
    expect(
      AppTheme.dark().colorScheme,
      _tonalSpot(kBrandSeed, Brightness.dark),
    );
  });

  test('关闭莫奈时 accent 为空并回退到品牌默认 scheme', () async {
    final settings = AppSettings.instance;
    final previous = settings.monet;
    addTearDown(() async => settings.setMonet(previous));
    await settings.setMonet(false);

    final player = PlayerController(_ThemeFakeSource());
    addTearDown(player.dispose);
    final monet = MonetController(player);
    addTearDown(monet.dispose);

    expect(monet.accent, isNull);
    expect(
      AppTheme.light(accent: monet.accent).colorScheme,
      _tonalSpot(kBrandSeed, Brightness.light),
    );
    expect(
      AppTheme.dark(accent: monet.accent).colorScheme,
      _tonalSpot(kBrandSeed, Brightness.dark),
    );
  });

  test('开启莫奈并传入自定义 seed 时使用同一个 tonalSpot 生成函数', () {
    const customSeed = Color(0xFF1565C0);
    expect(
      AppTheme.light(accent: customSeed).colorScheme,
      _tonalSpot(customSeed, Brightness.light),
    );
    expect(
      AppTheme.dark(accent: customSeed).colorScheme,
      _tonalSpot(customSeed, Brightness.dark),
    );
  });
}