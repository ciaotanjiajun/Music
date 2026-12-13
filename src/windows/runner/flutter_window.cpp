#include "flutter_window.h"

#include <optional>

#include "flutter/generated_plugin_registrant.h"

// === 抑制 Flutter UIA(use-after-free)崩溃 ===
// 崩溃根因：flutter_windows.dll 的无障碍(UIA)提供器 use-after-free（COM AddRef 悬垂指针）。
// WM_GETOBJECT 若进入引擎的 HandleTopLevelWindowProc，Flutter 会构造 UIA 提供器 → 触发崩溃。
// 这里在「窗口过程」这一层直接吞掉 WM_GETOBJECT 返回 0（= 不提供无障碍对象），
// 引擎从不构造 UIA 提供器，崩溃路径彻底不存在。其余消息原样交回引擎，渲染/输入不受影响。
// 注意：真正被 UIA 查询的是「子视图窗口」(view()->GetNativeWindow())，其窗口过程在 flutter_windows.dll 内，
// 因此必须同时对子窗口 subclass，仅改顶层窗口无效（这正是此前崩溃依旧的原因）。
static WNDPROC g_flutter_child_orig_proc = nullptr;

static LRESULT CALLBACK FlutterChildQuietProc(HWND hwnd, UINT msg, WPARAM wparam,
                                              LPARAM lparam) {
  if (msg == WM_GETOBJECT) {
    return 0;  // 不提供无障碍对象，引擎不创建 UIA 提供器
  }
  return CallWindowProcW(g_flutter_child_orig_proc, hwnd, msg, wparam, lparam);
}

FlutterWindow::FlutterWindow(const flutter::DartProject& project)
    : project_(project) {}

FlutterWindow::~FlutterWindow() {}

bool FlutterWindow::OnCreate() {
  if (!Win32Window::OnCreate()) {
    return false;
  }

  RECT frame = GetClientArea();

  // The size here must match the window dimensions to avoid unnecessary surface
  // creation / destruction in the startup path.
  flutter_controller_ = std::make_unique<flutter::FlutterViewController>(
      frame.right - frame.left, frame.bottom - frame.top, project_);
  // Ensure that basic setup of the controller was successful.
  if (!flutter_controller_->engine() || !flutter_controller_->view()) {
    return false;
  }
  RegisterPlugins(flutter_controller_->engine());
  SetChildContent(flutter_controller_->view()->GetNativeWindow());

  // 吞掉子视图窗口的 WM_GETOBJECT，阻止引擎构造 UIA 提供器（见文件头注释）。
  HWND flutter_child = flutter_controller_->view()->GetNativeWindow();
  if (flutter_child) {
    g_flutter_child_orig_proc = reinterpret_cast<WNDPROC>(SetWindowLongPtrW(
        flutter_child, GWLP_WNDPROC,
        reinterpret_cast<LONG_PTR>(FlutterChildQuietProc)));
  }

  flutter_controller_->engine()->SetNextFrameCallback([&]() {
    this->Show();
  });

  // Flutter can complete the first frame before the "show window" callback is
  // registered. The following call ensures a frame is pending to ensure the
  // window is shown. It is a no-op if the first frame hasn't completed yet.
  flutter_controller_->ForceRedraw();

  return true;
}

void FlutterWindow::OnDestroy() {
  if (flutter_controller_) {
    flutter_controller_ = nullptr;
  }

  Win32Window::OnDestroy();
}

LRESULT
FlutterWindow::MessageHandler(HWND hwnd, UINT const message,
                              WPARAM const wparam,
                              LPARAM const lparam) noexcept {
  // 顶层窗口同样吞掉 WM_GETOBJECT，避免引擎在顶层过程里构造 UIA 提供器。
  if (message == WM_GETOBJECT) {
    return 0;
  }
  // Give Flutter, including plugins, an opportunity to handle window messages.
  if (flutter_controller_) {
    std::optional<LRESULT> result =
        flutter_controller_->HandleTopLevelWindowProc(hwnd, message, wparam,
                                                      lparam);
    if (result) {
      return *result;
    }
  }

  switch (message) {
    case WM_FONTCHANGE:
      flutter_controller_->engine()->ReloadSystemFonts();
      break;
  }

  return Win32Window::MessageHandler(hwnd, message, wparam, lparam);
}
