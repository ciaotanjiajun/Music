#include <flutter/dart_project.h>
#include <flutter/flutter_view_controller.h>
#include <windows.h>

#include <iostream>

#include "flutter_window.h"
#include "utils.h"

int APIENTRY wWinMain(_In_ HINSTANCE instance, _In_opt_ HINSTANCE prev,
                      _In_ wchar_t *command_line, _In_ int show_command) {
  // Attach to console when present (e.g., 'flutter run') or create a
  // new console when running with a debugger.
  if (!::AttachConsole(ATTACH_PARENT_PROCESS) && ::IsDebuggerPresent()) {
    CreateAndAttachConsole();
  }

  // Initialize COM, so that it is available for use in the library and/or
  // plugins.
  ::CoInitializeEx(nullptr, COINIT_APARTMENTTHREADED);

  flutter::DartProject project(L"data");

  std::vector<std::string> command_line_arguments =
      GetCommandLineArguments();

  project.set_dart_entrypoint_arguments(std::move(command_line_arguments));

  FlutterWindow window(project);
  Win32Window::Point origin(10, 10);
  Win32Window::Size size(1280, 720);
  // 用 Unicode 转义而不是直接写中文：旧版 runner 在本机用 CP1252 代码页编译，
  // 直接写 "音乐" 会变成 UTF-8 字节按 CP1252 解码的乱码标题（éŸ³ä¹）。
  // 转义只含 ASCII，任何编译器/代码页下都能得到正确的窗口标题。
  if (!window.Create(L"\u97F3\u4E50", origin, size)) {
    return EXIT_FAILURE;
  }
  // Quit the app when the main window closes. The desktop lyric is drawn by the
  // Rust core in its own native window/thread and never owns a Flutter engine,
  // so there is no second engine here to conflict with audio playback.
  window.SetQuitOnClose(true);

  ::MSG msg;
  while (::GetMessage(&msg, nullptr, 0, 0)) {
    ::TranslateMessage(&msg);
    ::DispatchMessage(&msg);
  }

  ::CoUninitialize();
  return EXIT_SUCCESS;
}
