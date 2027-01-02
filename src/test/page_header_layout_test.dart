import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

import 'font_paths.dart';
import 'package:music/src/ui/page_chrome.dart';

Future<void> _loadFont(String family, String path) async {
  final file = File(path);
  if (!file.existsSync()) throw StateError('字体不存在：$path');
  final bytes = await file.readAsBytes();
  final loader = FontLoader(family)
    ..addFont(Future.value(ByteData.sublistView(bytes)));
  await loader.load();
}

String _robotoFontPath() {
  final materialIcons = File(materialIconsFontPath());
  for (final entity in materialIcons.parent.listSync(followLinks: false)) {
    if (entity is File &&
        entity.uri.pathSegments.last.toLowerCase() == 'roboto-regular.ttf') {
      return entity.path;
    }
  }
  throw StateError('测试用 Roboto 字体不存在：${materialIcons.parent.path}');
}

const _titles = <String>[
  '网易云音乐',
  '酷狗音乐',
  'QQ音乐',
  'YouTube Music',
  '哔哩哔哩',
  '本地曲库',
  '设置',
];

class _HeaderVariant {
  const _HeaderVariant({
    required this.name,
    required this.physicalSize,
    required this.devicePixelRatio,
    required this.platform,
    required this.titleFontSize,
  });

  final String name;
  final Size physicalSize;
  final double devicePixelRatio;
  final TargetPlatform platform;
  final double titleFontSize;
}

const _variants = <_HeaderVariant>[
  _HeaderVariant(
    name: '手机紧凑宽度',
    physicalSize: Size(1080, 2400),
    devicePixelRatio: 3,
    platform: TargetPlatform.android,
    titleFontSize: kPageTitleCompact,
  ),
  _HeaderVariant(
    name: '宽屏移动布局',
    physicalSize: Size(700, 400),
    devicePixelRatio: 1,
    platform: TargetPlatform.android,
    titleFontSize: kPageTitleWide,
  ),
  _HeaderVariant(
    name: '桌面布局',
    physicalSize: Size(1000, 700),
    devicePixelRatio: 1,
    platform: TargetPlatform.windows,
    titleFontSize: 25,
  ),
];

ThemeData _theme(TargetPlatform platform) => ThemeData(
      useMaterial3: true,
      fontFamily: 'TestCN',
      colorSchemeSeed: const Color(0xFF6750A4),
      platform: platform,
    );

/// 用 Roboto 承载拉丁字母、TestCN 承载中文，主动模拟系统字体回退。
/// 标题行盒必须由 strut 固定，不能随中英混排或回退字体变化。
Widget _fallbackDefaultTextStyle({required Widget child}) => Builder(
      builder: (context) {
        final base = DefaultTextStyle.of(context).style;
        return DefaultTextStyle(
          style: base.copyWith(
            fontFamily: 'Roboto',
            fontFamilyFallback: const <String>['TestCN'],
          ),
          child: child,
        );
      },
    );

Widget _pageBody(String title) => Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        PageHeader(title: title),
        Padding(
          padding: const EdgeInsets.fromLTRB(
            kPageGutter,
            2,
            kPageGutter,
            10,
          ),
          child: PageTabs(
            labels: const <String>['推荐', '歌单', '播客'],
            selected: 0,
            onSelected: (_) {},
          ),
        ),
        Expanded(
          key: const ValueKey('plugin-content'),
          child: ListView(
            padding: const EdgeInsets.all(kPageGutter),
            children: [
              Container(
                key: const ValueKey('first-card'),
                height: 140,
                decoration: BoxDecoration(
                  color: const Color(0xFFEADDFF),
                  borderRadius: BorderRadius.circular(20),
                ),
                alignment: Alignment.center,
                child: const Text('每日推荐'),
              ),
            ],
          ),
        ),
      ],
    );

Widget _harness(
  String title, {
  required _HeaderVariant variant,
  required double textScale,
}) {
  return MaterialApp(
    debugShowCheckedModeBanner: false,
    theme: _theme(variant.platform),
    builder: (context, child) {
      final media = MediaQuery.of(context);
      return MediaQuery(
        data: media.copyWith(textScaler: TextScaler.linear(textScale)),
        child: child!,
      );
    },
    home: Scaffold(
      body: _fallbackDefaultTextStyle(child: _pageBody(title)),
    ),
  );
}

void main() {
  setUpAll(() async {
    await _loadFont('TestCN', testChineseFontPath());
    await _loadFont('Roboto', _robotoFontPath());
    await _loadFont('MaterialIcons', materialIconsFontPath());
  });

  for (final variant in _variants) {
    testWidgets('PageHeader ${variant.name} 各标题行盒、页签与首卡坐标一致', (tester) async {
      tester.view.physicalSize = variant.physicalSize;
      tester.view.devicePixelRatio = variant.devicePixelRatio;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      for (final scale in const <double>[1.0, 1.3, 1.5]) {
        Rect? titleBase;
        Rect? tabsBase;
        Rect? contentBase;
        Rect? cardBase;
        final expectedTitleHeight =
            variant.titleFontSize * 1.12 * scale;

        for (final title in _titles) {
          await tester.pumpWidget(
            _harness(title, variant: variant, textScale: scale),
          );
          await tester.pumpAndSettle();
          expect(tester.takeException(), isNull);

          final header = find.byType(PageHeader);
          final titleFinder = find.descendant(
            of: header,
            matching: find.text(title),
          );
          expect(titleFinder, findsOneWidget);
          final textWidget = tester.widget<Text>(titleFinder);
          final style = textWidget.style!;
          final strut = textWidget.strutStyle!;
          expect(style.fontSize, variant.titleFontSize);
          expect(style.height, 1.12);
          expect(style.fontWeight, FontWeight.w800);
          expect(style.letterSpacing, isNotNull);
          expect(strut.fontSize, variant.titleFontSize);
          expect(strut.height, 1.12);
          expect(strut.leading, 0);
          expect(strut.forceStrutHeight, true);
          expect(strut.fontWeight, FontWeight.w800);

          final titleRect = tester.getRect(titleFinder);
          final tabsRect = tester.getRect(find.byType(PageTabs));
          final contentRect =
              tester.getRect(find.byKey(const ValueKey('plugin-content')));
          final cardRect =
              tester.getRect(find.byKey(const ValueKey('first-card')));

          expect(
            titleRect.height,
            closeTo(expectedTitleHeight, 0.5),
            reason: '$title @$scale 标题行盒应只由字号和固定行高决定',
          );
          expect(
            tabsRect.top,
            greaterThanOrEqualTo(titleRect.bottom),
            reason: '$title @$scale 页签栏不得与标题重叠',
          );

          if (titleBase == null) {
            titleBase = titleRect;
            tabsBase = tabsRect;
            contentBase = contentRect;
            cardBase = cardRect;
          } else {
            expect(titleRect.top, titleBase.top, reason: '$title @$scale 标题顶部');
            expect(
              titleRect.height,
              titleBase.height,
              reason: '$title @$scale 标题高度',
            );
            expect(tabsRect.top, tabsBase!.top, reason: '$title @$scale 页签栏顶部');
            expect(
              contentRect.top,
              contentBase!.top,
              reason: '$title @$scale 内容区顶部',
            );
            expect(cardRect.top, cardBase!.top, reason: '$title @$scale 首卡顶部');
          }
        }
      }
    });
  }

  testWidgets('PageHeader 可选 subtitle 与 actions 在最大字号下不重叠且行为保持', (tester) async {
    tester.view.physicalSize = const Size(1080, 2400);
    tester.view.devicePixelRatio = 3;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    for (final title in _titles) {
      await tester.pumpWidget(
        MaterialApp(
          debugShowCheckedModeBanner: false,
          theme: _theme(TargetPlatform.android),
          builder: (context, child) {
            final media = MediaQuery.of(context);
            return MediaQuery(
              data: media.copyWith(
                textScaler: const TextScaler.linear(1.5),
              ),
              child: child!,
            );
          },
          home: Scaffold(
            body: _fallbackDefaultTextStyle(
              child: Column(
                children: [
                  PageHeader(
                    title: title,
                    subtitle: '发现音乐与歌单',
                    actions: [
                      PageTonalAction(
                        icon: Icons.timer_outlined,
                        tooltip: '定时关闭',
                        onPressed: () {},
                      ),
                    ],
                  ),
                  const Expanded(child: SizedBox()),
                ],
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      final titleRect = tester.getRect(
        find.descendant(
          of: find.byType(PageHeader),
          matching: find.text(title),
        ),
      );
      final subtitleRect = tester.getRect(find.text('发现音乐与歌单'));
      final actionRect = tester.getRect(find.byType(PageTonalAction));
      expect(titleRect.height, closeTo(kPageTitleCompact * 1.12 * 1.5, 0.5));
      expect(subtitleRect.top, greaterThanOrEqualTo(titleRect.bottom));
      expect(actionRect.top, greaterThanOrEqualTo(subtitleRect.bottom));
    }
  });

  testWidgets('golden：QQ音乐 与网易云音乐 页面同尺寸对比无整体下移', (tester) async {
    await tester.binding.setSurfaceSize(const Size(720, 560));
    addTearDown(() => tester.binding.setSurfaceSize(null));

    Widget page(String title) => SizedBox(
          width: 360,
          height: 560,
          child: _fallbackDefaultTextStyle(child: _pageBody(title)),
        );

    await tester.pumpWidget(
      MaterialApp(
        debugShowCheckedModeBanner: false,
        theme: _theme(TargetPlatform.android),
        home: Scaffold(
          body: Center(
            child: RepaintBoundary(
              key: const ValueKey('source-compare-golden'),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  page('网易云音乐'),
                  page('QQ音乐'),
                ],
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);

    final neteaseTabs = tester.getRect(find.byType(PageTabs).first);
    final qqTabs = tester.getRect(find.byType(PageTabs).at(1));
    expect(qqTabs.top, neteaseTabs.top);
    final neteaseCard = tester.getRect(find.byKey(const ValueKey('first-card')).first);
    final qqCard = tester.getRect(find.byKey(const ValueKey('first-card')).at(1));
    expect(qqCard.top, neteaseCard.top);
    expect(qqCard.top - neteaseCard.top, 0);

    await expectLater(
      find.byKey(const ValueKey('source-compare-golden')),
      matchesGoldenFile(testGoldenPath('page_header_source_compare.png')),
    );
  });
}

