//! 抑制 Flutter 主窗的 UIA（UI Automation）无障碍提供器，规避引擎 use-after-free 崩溃。
//!
//! 背景：崩溃转储显示故障点在 `flutter_windows.dll+0x104aa`，指令是对一个 COM 对象
//! 做 `lock cmpxchg [rcx+8]`（AddRef），`rcx` 已是被释放的悬垂指针 → 0xC0000005；
//! 调用栈自 `UIAutomationCore.DLL` / `combase.dll` 打回 Flutter 的 UIA 提供器。
//! 这是 Flutter Windows 引擎无障碍桥（UIA provider）的 use-after-free 缺陷，
//! 当系统 UIA 客户端（拖动悬浮窗 / 媒体控件 / 输入法 / 无障碍工具）查询窗口时触发。
//!
//! 规避手法：给主窗挂钩（subclass），吞掉 `WM_GETOBJECT` 并返回 0（= 不提供无障碍对象），
//! Flutter 引擎便**从不创建**其 UIA 提供器，该 use-after-free 路径根本不被触发。
//! 其余消息一律 `CallWindowProcW` 原样交回 Flutter 窗口过程，渲染/输入完全不受影响。
//! 代价：外部屏幕阅读器读不到本窗的 Flutter 语义树（对音乐播放器无影响）。
//!
//! 关键实现点：`SetWindowLongPtr(GWLP_WNDPROC)` 只能在「窗口所在线程」上执行，
//! 而 Dart FFI 跑在另一条线程（实测 win_thread≠cur_thread，跨线程调用返回 0 失败）。
//! 因此这里用 `WH_CALLWNDPROC` 线程钩子把「装 subclass」这步 marshal 到窗口线程去跑。

#![cfg(windows)]

use std::sync::atomic::{AtomicIsize, Ordering};

type HWND = *mut core::ffi::c_void;
type WPARAM = usize;
type LPARAM = isize;
type LRESULT = isize;
type HMODULE = *mut core::ffi::c_void;
type HHOOK = *mut core::ffi::c_void;
type WNDPROC = Option<unsafe extern "system" fn(HWND, u32, WPARAM, LPARAM) -> LRESULT>;
type HOOKPROC = Option<unsafe extern "system" fn(i32, WPARAM, LPARAM) -> LRESULT>;

const GWLP_WNDPROC: i32 = -4;
const WM_GETOBJECT: u32 = 0x003D;
const WM_NULL: u32 = 0x0000;
const WH_CALLWNDPROC: i32 = 4;
const GET_MODULE_HANDLE_EX_FLAG_FROM_ADDRESS: u32 = 0x0000_0004;
const GET_MODULE_HANDLE_EX_FLAG_UNCHANGED_REFCOUNT: u32 = 0x0000_0002;

#[link(name = "user32")]
extern "system" {
    fn FindWindowW(lpClassName: *const u16, lpWindowName: *const u16) -> isize;
    fn SetWindowLongPtrW(hWnd: HWND, nIndex: i32, dwNewLong: isize) -> isize;
    fn CallWindowProcW(
        lpPrevWndFunc: WNDPROC,
        hWnd: HWND,
        Msg: u32,
        wParam: WPARAM,
        lParam: LPARAM,
    ) -> LRESULT;
    fn GetWindowThreadProcessId(hWnd: HWND, lpdwProcessId: *mut u32) -> u32;
    fn SetWindowsHookExW(idHook: i32, lpfn: HOOKPROC, hmod: HMODULE, dwThreadId: u32) -> HHOOK;
    fn UnhookWindowsHookEx(hhk: HHOOK) -> i32;
    fn CallNextHookEx(hhk: HHOOK, nCode: i32, wParam: WPARAM, lParam: LPARAM) -> LRESULT;
    fn SendMessageW(hWnd: HWND, Msg: u32, wParam: WPARAM, lParam: LPARAM) -> LRESULT;
}

#[link(name = "kernel32")]
extern "system" {
    fn GetModuleHandleExW(dwFlags: u32, lpModuleName: *const u16, phModule: *mut HMODULE) -> i32;
}

static ORIG_WNDPROC: AtomicIsize = AtomicIsize::new(0);
static HOOKED_HWND: AtomicIsize = AtomicIsize::new(0);
static TARGET_HWND: AtomicIsize = AtomicIsize::new(0);

unsafe extern "system" fn quiet_wndproc(
    hwnd: HWND,
    msg: u32,
    wparam: WPARAM,
    lparam: LPARAM,
) -> LRESULT {
    if msg == WM_GETOBJECT {
        // 0 = 本窗不提供无障碍对象。Flutter 引擎因此不会构造 UIA 提供器。
        return 0;
    }
    let orig = ORIG_WNDPROC.load(Ordering::SeqCst) as usize;
    if orig != 0 {
        let prev: WNDPROC = std::mem::transmute(orig);
        return CallWindowProcW(prev, hwnd, msg, wparam, lparam);
    }
    0
}

/// WH_CALLWNDPROC 钩子：运行在「窗口所在线程」，在此安装 subclass（合法线程）。
unsafe extern "system" fn callwnd_hook(code: i32, wparam: WPARAM, lparam: LPARAM) -> LRESULT {
    if code >= 0 && HOOKED_HWND.load(Ordering::SeqCst) == 0 {
        let hwnd = TARGET_HWND.load(Ordering::SeqCst) as HWND;
        if !hwnd.is_null() {
            let new_proc: isize = std::mem::transmute::<WNDPROC, isize>(Some(quiet_wndproc));
            let prev = SetWindowLongPtrW(hwnd, GWLP_WNDPROC, new_proc);
            if prev != 0 {
                ORIG_WNDPROC.store(prev, Ordering::SeqCst);
                HOOKED_HWND.store(hwnd as isize, Ordering::SeqCst);
            }
        }
    }
    CallNextHookEx(std::ptr::null_mut(), code, wparam, lparam)
}

/// 给 Flutter 主窗（FLUTTER_RUNNER_WIN32_WINDOW）挂钩，吞掉 WM_GETOBJECT。
///
/// 幂等：已挂钩则直接返回 0。返回 0 成功；-1 未找到窗口；-2 装钩子失败；-3 marshal 未生效。
#[no_mangle]
pub extern "C" fn win_quiet_a11y() -> i32 {
    unsafe {
        if HOOKED_HWND.load(Ordering::SeqCst) != 0 {
            return 0;
        }
        let cls: Vec<u16> = "FLUTTER_RUNNER_WIN32_WINDOW\0"
            .encode_utf16()
            .collect();
        let hwnd = FindWindowW(cls.as_ptr(), std::ptr::null());
        if hwnd == 0 {
            return -1;
        }
        let mut wtid: u32 = 0;
        let wthread = GetWindowThreadProcessId(hwnd as HWND, &mut wtid);

        // 钩子过程位于本 DLL，取其模块句柄。
        let mut hmod: HMODULE = std::ptr::null_mut();
        GetModuleHandleExW(
            GET_MODULE_HANDLE_EX_FLAG_FROM_ADDRESS | GET_MODULE_HANDLE_EX_FLAG_UNCHANGED_REFCOUNT,
            callwnd_hook as *const () as *const u16,
            &mut hmod,
        );

        TARGET_HWND.store(hwnd, Ordering::SeqCst);
        let hook = SetWindowsHookExW(WH_CALLWNDPROC, Some(callwnd_hook), hmod, wthread);
        if hook.is_null() {
            return -2;
        }
        // 发一条消息给窗口：跨线程 SendMessage 会被 marshal 到窗口线程，
        // 从而在该线程触发 callwnd_hook → 装上 subclass。
        SendMessageW(hwnd as HWND, WM_NULL, 0, 0);
        UnhookWindowsHookEx(hook);

        if HOOKED_HWND.load(Ordering::SeqCst) != 0 {
            0
        } else {
            -3
        }
    }
}
