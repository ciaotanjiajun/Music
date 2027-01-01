import 'dart:io' as io;

import 'package:flutter/material.dart';

import '../framework/platform/font_stack.dart';
import '../framework/platform/platform_shell.dart';
import '../theme/brand_color.dart';
import 'motion.dart';

export 'motion.dart';

/// 引擎字体族名：main() 启动时把「系统当前字体」文件装进该族，
/// 全部文字（含歌词）因此走系统当前字体——换过系统字体也走对。
const kWinSysFontFamily = 'WinSysFont';

/// 底部面板统一顶部圆角（与主题一致）。
const double kBottomSheetTopRadius = 28;

/// Material 3 主题（Expressive 视觉语言）。
///
/// 色彩一律取自 [ColorScheme] 语义角色，组件内禁止硬编码颜色。
/// 动态取色优先：外部传入的 [ColorScheme]（封面取色 / 系统莫奈），
/// 不支持时以 [accent]（或默认种子色）走 [ColorScheme.fromSeed] 降级。
/// 完整支持 Light / Dark 双模式。
class AppTheme {
  /// 默认种子色（靛紫）。
  static const seed = kBrandSeed;

  /// 系统字体（主）：跟随「系统当前字体」。
  /// Windows = [kWinSysFontFamily]（启动时装入的系统字体文件）；
  /// 装入失败时靠回退链按族名找系统字体。
  static String get _systemFont =>
      systemFontFamilyFor(io.Platform.operatingSystem,
          windowsFamily: kWinSysFontFamily);

  /// 系统字体（回退）：补齐 CJK / 缺字，仍是系统自带字体。
  /// 字体链的规则在 `framework/platform/font_stack.dart`（纯函数，可自检）；
  /// 系统当前字体名只有 Windows 壳层能报，其它平台返回 null 会被规则层忽略。
  /// 字体探测在进程内只做一次并缓存，主题重建不再触发 FFI。
  static final Expando<_FontProbe> _fontProbes = Expando('systemFontProbe');

  static _FontProbe _fontProbe() {
    final shell = PlatformShell.instance;
    final cached = _fontProbes[shell];
    if (cached != null) return cached;
    final face = shell.systemFontFace();
    final probe = _FontProbe(
      face: face,
      fallback: systemFontFallbackFor(
        io.Platform.operatingSystem,
        face: face,
      ),
    );
    _fontProbes[shell] = probe;
    return probe;
  }

  static List<String> get _systemFontFallback => _fontProbe().fallback;

  static final Map<String, ThemeData> _themeCache = <String, ThemeData>{};

  /// 生成 [ColorScheme]。
  ///
  /// 优先使用外部动态 scheme（须与目标 [brightness] 一致），
  /// 否则以 [accent] / 默认种子色做 fromSeed 降级。
  static ColorScheme _scheme(
    Brightness brightness, {
    ColorScheme? dynamicScheme,
    Color? accent,
  }) {
    if (dynamicScheme != null && dynamicScheme.brightness == brightness) {
      return dynamicScheme;
    }
    return ColorScheme.fromSeed(
      seedColor: accent ?? seed,
      brightness: brightness,
      dynamicSchemeVariant: DynamicSchemeVariant.tonalSpot,
    );
  }

  /// 亮色主题。
  static ThemeData light({ColorScheme? dynamicScheme, Color? accent}) =>
      _build(Brightness.light, dynamicScheme: dynamicScheme, accent: accent);

  /// 暗色主题。
  static ThemeData dark({ColorScheme? dynamicScheme, Color? accent}) =>
      _build(Brightness.dark, dynamicScheme: dynamicScheme, accent: accent);

  static ThemeData _build(
    Brightness brightness, {
    ColorScheme? dynamicScheme,
    Color? accent,
  }) {
    final probe = _fontProbe();
    final cacheKey = <Object?>[
      brightness,
      dynamicScheme,
      accent,
      _systemFont,
      probe.fallback.join('\u0001'),
    ].join('\u0002');
    final cached = _themeCache[cacheKey];
    if (cached != null) return cached;
    final s = _scheme(brightness, dynamicScheme: dynamicScheme, accent: accent);

    // MD3 表面层级（surface container）。
    final surfaceLow = s.surfaceContainerLow;
    final surfaceContainer = s.surfaceContainer;
    final surfaceHigh = s.surfaceContainerHigh;

    final theme = ThemeData(
      useMaterial3: true,
      brightness: brightness,
      colorScheme: s,
      // 对齐官方：直接用「系统字体」，不写死某一个字体名 —— 每个系统自动取
      // 本机 UI 字体（Windows=Segoe UI + 微软雅黑，Linux/Android=Noto），
      // 观感与系统原生一致，跨系统统一。
      fontFamily: _systemFont,
      fontFamilyFallback: _systemFontFallback,
      scaffoldBackgroundColor: s.surface,
      textTheme: _textTheme(s, brightness),

      // 统一页面转场：Android / Windows / Linux 共用同一套淡入 + 轻微上移。
      pageTransitionsTheme: const PageTransitionsTheme(
        builders: {
          TargetPlatform.android: AppPageTransitionsBuilder(),
          TargetPlatform.windows: AppPageTransitionsBuilder(),
          TargetPlatform.linux: AppPageTransitionsBuilder(),
          TargetPlatform.fuchsia: AppPageTransitionsBuilder(),
        },
      ),

      appBarTheme: AppBarTheme(
        backgroundColor: Colors.transparent,
        elevation: 0,
        scrolledUnderElevation: 0,
        centerTitle: false,
        foregroundColor: s.onSurface,
        iconTheme: IconThemeData(color: s.onSurface),
        titleTextStyle: _textTheme(s, brightness).titleLarge,
      ),

      // —— 导航：三档（底栏 / 侧栏条 / 抽屉）统一语义色 ——
      navigationBarTheme: NavigationBarThemeData(
        height: 68,
        backgroundColor: surfaceContainer,
        indicatorColor: s.secondaryContainer,
        indicatorShape: const StadiumBorder(),
        labelBehavior: NavigationDestinationLabelBehavior.alwaysShow,
        iconTheme: WidgetStateProperty.resolveWith(
          (states) => IconThemeData(
            color: states.contains(WidgetState.selected)
                ? s.onSecondaryContainer
                : s.onSurfaceVariant,
          ),
        ),
        labelTextStyle: WidgetStateProperty.resolveWith(
          (states) => TextStyle(
            fontSize: 12,
            fontWeight: FontWeight.w600,
            color: states.contains(WidgetState.selected)
                ? s.onSurface
                : s.onSurfaceVariant,
          ),
        ),
      ),
      navigationRailTheme: NavigationRailThemeData(
        backgroundColor: surfaceLow,
        indicatorColor: s.secondaryContainer,
        selectedIconTheme: IconThemeData(color: s.onSecondaryContainer),
        unselectedIconTheme: IconThemeData(color: s.onSurfaceVariant),
        selectedLabelTextStyle: TextStyle(
            color: s.onSurface, fontWeight: FontWeight.w600, fontSize: 13),
        unselectedLabelTextStyle:
            TextStyle(color: s.onSurfaceVariant, fontSize: 13),
        labelType: NavigationRailLabelType.all,
      ),
      navigationDrawerTheme: NavigationDrawerThemeData(
        backgroundColor: surfaceLow,
        indicatorColor: s.secondaryContainer,
        tileHeight: 52,
      ),

      floatingActionButtonTheme: FloatingActionButtonThemeData(
        backgroundColor: s.primaryContainer,
        foregroundColor: s.onPrimaryContainer,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
      ),

      // —— 按钮：统一胶囊造型 + ≥48dp 热区 ——
      filledButtonTheme: FilledButtonThemeData(
        style: FilledButton.styleFrom(
          minimumSize: const Size(64, 52),
          shape: const StadiumBorder(),
          textStyle: const TextStyle(fontSize: 16, fontWeight: FontWeight.w600),
        ),
      ),
      elevatedButtonTheme: ElevatedButtonThemeData(
        style: ElevatedButton.styleFrom(
          minimumSize: const Size(64, 52),
          shape: const StadiumBorder(),
          elevation: 0,
        ),
      ),
      outlinedButtonTheme: OutlinedButtonThemeData(
        style: OutlinedButton.styleFrom(
          minimumSize: const Size(64, 52),
          shape: const StadiumBorder(),
          side: BorderSide(color: s.outline),
        ),
      ),
      textButtonTheme: TextButtonThemeData(
        style: TextButton.styleFrom(
          shape: const StadiumBorder(),
          minimumSize: const Size(48, 48),
        ),
      ),
      iconButtonTheme: IconButtonThemeData(
        style: IconButton.styleFrom(minimumSize: const Size(48, 48)),
      ),

      cardTheme: CardThemeData(
        color: surfaceLow,
        elevation: 0,
        surfaceTintColor: Colors.transparent,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(24)),
        margin: EdgeInsets.zero,
      ),

      listTileTheme: ListTileThemeData(
        minTileHeight: 56,
        contentPadding: const EdgeInsets.symmetric(horizontal: 8),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
        iconColor: s.onSurfaceVariant,
        textColor: s.onSurface,
      ),

      inputDecorationTheme: InputDecorationTheme(
        filled: true,
        fillColor: surfaceHigh,
        hintStyle: TextStyle(color: s.onSurfaceVariant),
        labelStyle: TextStyle(color: s.onSurfaceVariant),
        prefixIconColor: s.onSurfaceVariant,
        border: OutlineInputBorder(
          borderRadius: BorderRadius.circular(22),
          borderSide: BorderSide.none,
        ),
      ),

      sliderTheme: SliderThemeData(
        trackHeight: 6,
        activeTrackColor: s.primary,
        inactiveTrackColor: s.surfaceContainerHighest,
        thumbColor: s.primary,
        thumbShape: const RoundSliderThumbShape(enabledThumbRadius: 9),
        overlayShape: const RoundSliderOverlayShape(overlayRadius: 20),
      ),

      // 以留白为主，分割线仅在必要处使用，并压低对比避免把版面切开。
      dividerTheme: DividerThemeData(
          color: s.outlineVariant.withValues(alpha: 0.45),
          space: 1,
          thickness: 1),

      bottomSheetTheme: BottomSheetThemeData(
        backgroundColor: surfaceHigh,
        surfaceTintColor: Colors.transparent,
        // M3：模态遮罩使用 scrim 色值 32% 不透明度；默认 black54 不是 M3 token。
        modalBarrierColor: s.scrim.withValues(alpha: 0.32),
        showDragHandle: true,
        shape: const RoundedRectangleBorder(
          borderRadius:
              BorderRadius.vertical(top: Radius.circular(kBottomSheetTopRadius)),
        ),
      ),

      dialogTheme: DialogThemeData(
        backgroundColor: surfaceHigh,
        surfaceTintColor: Colors.transparent,
        barrierColor: s.scrim.withValues(alpha: 0.32),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(28)),
      ),

      popupMenuTheme: PopupMenuThemeData(
        color: surfaceHigh,
        surfaceTintColor: Colors.transparent,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
      ),

      snackBarTheme: SnackBarThemeData(
        behavior: SnackBarBehavior.floating,
        backgroundColor: s.inverseSurface,
        contentTextStyle: TextStyle(color: s.onInverseSurface),
      ),

      progressIndicatorTheme: ProgressIndicatorThemeData(color: s.primary),
      switchTheme: SwitchThemeData(
        thumbColor: WidgetStateProperty.resolveWith(
          (states) =>
              states.contains(WidgetState.selected) ? s.onPrimary : s.outline,
        ),
        trackColor: WidgetStateProperty.resolveWith(
          (states) => states.contains(WidgetState.selected)
              ? s.primary
              : s.surfaceContainerHighest,
        ),
      ),
      checkboxTheme: CheckboxThemeData(
        fillColor: WidgetStateProperty.resolveWith(
          (states) => states.contains(WidgetState.selected)
              ? s.primary
              : Colors.transparent,
        ),
        checkColor: WidgetStatePropertyAll(s.onPrimary),
        side: BorderSide(color: s.outline),
      ),
      tooltipTheme: TooltipThemeData(
        decoration: BoxDecoration(
          color: s.inverseSurface,
          borderRadius: BorderRadius.circular(8),
        ),
        textStyle: TextStyle(color: s.onInverseSurface),
      ),
    );
    if (_themeCache.length >= 48) _themeCache.clear();
    _themeCache[cacheKey] = theme;
    return theme;
  }

  /// MD3 Typography：默认 M3 字阶，正文行高 1.45，
  /// 主/次文字用 onSurface / onSurfaceVariant 区分层级。
  static TextTheme _textTheme(ColorScheme s, Brightness brightness) {
    final t = brightness == Brightness.dark
        ? Typography.material2021().white
        : Typography.material2021().black;
    return t.copyWith(
      displayLarge: t.displayLarge?.copyWith(color: s.onSurface),
      displayMedium: t.displayMedium?.copyWith(color: s.onSurface),
      displaySmall: t.displaySmall?.copyWith(color: s.onSurface),
      headlineLarge: t.headlineLarge?.copyWith(color: s.onSurface),
      headlineMedium: t.headlineMedium?.copyWith(color: s.onSurface),
      headlineSmall: t.headlineSmall?.copyWith(color: s.onSurface),
      titleLarge: t.titleLarge
          ?.copyWith(color: s.onSurface, fontWeight: FontWeight.w700),
      titleMedium: t.titleMedium?.copyWith(color: s.onSurface),
      titleSmall: t.titleSmall
          ?.copyWith(color: s.onSurface, fontWeight: FontWeight.w600),
      bodyLarge: t.bodyLarge?.copyWith(color: s.onSurface, height: 1.45),
      bodyMedium: t.bodyMedium?.copyWith(color: s.onSurface, height: 1.45),
      bodySmall: t.bodySmall?.copyWith(color: s.onSurfaceVariant, height: 1.4),
      labelLarge: t.labelLarge
          ?.copyWith(color: s.onSurface, fontWeight: FontWeight.w600),
      labelMedium: t.labelMedium?.copyWith(color: s.onSurfaceVariant),
      labelSmall: t.labelSmall?.copyWith(color: s.onSurfaceVariant),
    );
  }
}

class _FontProbe {
  const _FontProbe({required this.face, required this.fallback});
  final String? face;
  final List<String> fallback;
}
