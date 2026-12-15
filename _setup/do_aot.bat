@echo off
REM AOT compile for Dart changes (no MSVC / CMake on this box, cannot use flutter build windows).
REM Output: build\windows\app.so -- sync to 4 deploy points manually, see handover doc 4.5.
set PATH=C:\Windows\System32;C:\Windows;C:\Users\Admin\Downloads\dev_tools\git\cmd;C:\Users\Admin\Downloads\dev_tools\flutter\bin;%PATH%
set FLUTTER_ROOT=C:\Users\Admin\Downloads\dev_tools\flutter
set PROJECT_DIR=C:\Users\Admin\Downloads\music\src
set FLUTTER_EPHEMERAL_DIR=C:\Users\Admin\Downloads\music\src\windows\flutter\ephemeral
set FLUTTER_TARGET=lib\main.dart
set DART_OBFUSCATION=false
set TRACK_WIDGET_CREATION=true
set TREE_SHAKE_ICONS=true
set PACKAGE_CONFIG=C:\Users\Admin\Downloads\music\src\.dart_tool\package_config.json
set HTTP_PROXY=
set HTTPS_PROXY=
set ALL_PROXY=
cd /d %PROJECT_DIR%
call "%FLUTTER_ROOT%\bin\flutter.bat" assemble --no-version-check --output=build -dTargetPlatform=windows-x64 -dTrackWidgetCreation=true -dBuildMode=release "-dTargetFile=lib/main.dart" -dTreeShakeIcons=true -dDartObfuscation=false "--DartDefines=RkxVVFRFUl9CVUlMRF9OQU1FPTIwMjYuMTIuMTQ=,RkxVVFRFUl9CVUlMRF9OVU1CRVI9MjAyNjEyMTQyNw==,RkxVVFRFUl9WRVJTSU9OPTMuNTAuMg==,RkxVVFRFUl9DSEFOTkVMPXN0YWJsZQ==,RkxVVFRFUl9HSVRfVVJMPWh0dHBzOi8vZ2l0aHViLmNvbS9mbHV0dGVyL2ZsdXR0ZXIuZ2l0,RkxVVFRFUl9GUkFNRVdPUktfUkVWSVNJT049N2JhMDVkZGY5Yg==,RkxVVFRFUl9FTkdJTkVfUkVWSVNJT049MjQzZmQ4OTM2Nw==,RkxVVFRFUl9EQVJUX1ZFUlNJT049My4xNC4y" aot_elf_release
echo AOT_EXIT=%errorlevel%
