# Flutter 插件注册与原生插件保留规则：FlutterActivity 通过反射查找
# GeneratedPluginRegistrant，release 构建即使重新开启 R8 代码裁剪也不能删除。
-keep class io.flutter.** { *; }
-keep class io.flutter.plugins.** { *; }
-keep class io.flutter.embedding.engine.plugins.** { *; }
-keep class * implements io.flutter.embedding.engine.plugins.FlutterPlugin { *; }
-keep class * implements io.flutter.embedding.engine.plugins.activity.ActivityAware { *; }
-keep class * implements io.flutter.embedding.engine.plugins.service.ServiceAware { *; }
-keep class com.ryanheise.** { *; }
-keep class com.alexmercerind.** { *; }
-keep class io.quickjs_engine.** { *; }
-keep class com.github.dart_lang.** { *; }
-dontwarn io.flutter.**