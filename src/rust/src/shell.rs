//! Windows 桌面壳层集成：单实例、托盘图标、关闭到托盘、托盘菜单动作。
//!
//! 为什么全在 Rust 侧做：本机没有 MSVC / CMake，Flutter 插件（tray_manager /
//! window_manager / hotkey）都要编进 runner 才能用，编译不出来。Rust 侧已经
//! 有 user32 / shell32 的完整导入库，直接调 Win32 反而更可控：
//!
//! * 单实例 —— 命名互斥体 + 枚举同 exe 的 Flutter 主窗，第二个实例负责把
//!   命令行里的音频文件用 WM_COPYDATA 转发给第一个实例，然后自己退出；
//! * 托盘 —— 隐藏窗口 + Shell_NotifyIconW，左键/双击恢复主窗，右键弹
//!   打开 / 播放暂停 / 上一首 / 下一首 / 退出；
//! * 关闭到托盘 —— 子类化主窗 WndProc 拦 WM_CLOSE，改隐藏而非销毁（音频
//!   继续播，SMTC 会话不消失）；
//! * 动作队列 —— 托盘菜单与系统媒体键统一写入 `smtc::push_action`，由 Dart
//!   定时轮询取走，避免在 Win32/COM 线程里回调 Dart isolate。

#![cfg(windows)]

use std::ffi::c_void;
use std::sync::atomic::{AtomicBool, AtomicI32, AtomicIsize, Ordering};
use std::sync::{Condvar, Mutex, Once};
use std::time::{Duration, Instant};

// ---------------------------------------------------------------- 常量

const WM_NULL: u32 = 0x0000;
const WM_DESTROY: u32 = 0x0002;
const WM_CLOSE: u32 = 0x0010;
const WM_COPYDATA: u32 = 0x004A;
const WM_APP: u32 = 0x8000;
const WM_TRAY: u32 = WM_APP + 1;
const WM_LBUTTONUP: u32 = 0x0202;
const WM_LBUTTONDBLCLK: u32 = 0x0203;
const WM_RBUTTONUP: u32 = 0x0205;
const NIN_BALLOONUSERCLICK: u32 = 0x0405;

const GWLP_WNDPROC: i32 = -4;
const SW_HIDE: i32 = 0;
const SW_SHOW: i32 = 5;
const SW_RESTORE: i32 = 9;
const ERROR_ALREADY_EXISTS: u32 = 183;

const NIM_ADD: u32 = 0;
const NIM_MODIFY: u32 = 1;
const NIM_DELETE: u32 = 2;
const NIF_MESSAGE: u32 = 0x1;
const NIF_ICON: u32 = 0x2;
const NIF_TIP: u32 = 0x4;
const NIF_INFO: u32 = 0x10;
const NIIF_INFO: u32 = 0x1;
const IMAGE_ICON: u32 = 1;
const LR_DEFAULTSIZE: u32 = 0x40;
const IDI_APPLICATION: usize = 32512;
const SMTO_ABORTIFHUNG: u32 = 0x0002;
const TPM_LEFTALIGN: u32 = 0x0000;
const TPM_RETURNCMD: u32 = 0x0100;
const PROCESS_QUERY_LIMITED_INFORMATION: u32 = 0x1000;
const MF_STRING: u32 = 0x0000;
const MF_SEPARATOR: u32 = 0x0800;

const WND_CLASS_FLUTTER: &str = "FLUTTER_RUNNER_WIN32_WINDOW";

// ---------------------------------------------------------------- Win32 结构

#[repr(C)]
struct WNDCLASSW {
    style: u32,
    lpfn_wnd_proc: isize,
    cb_cls_extra: i32,
    cb_wnd_extra: i32,
    h_instance: isize,
    h_icon: isize,
    h_cursor: isize,
    hbr_background: isize,
    lpsz_menu_name: *const u16,
    lpsz_class_name: *const u16,
}

#[repr(C)]
#[derive(Default, Clone, Copy)]
struct POINT {
    x: i32,
    y: i32,
}

#[repr(C)]
#[derive(Default, Clone, Copy)]
struct RECT {
    left: i32,
    top: i32,
    right: i32,
    bottom: i32,
}

#[repr(C)]
#[derive(Default, Clone, Copy)]
struct MSG {
    hwnd: isize,
    message: u32,
    w_param: usize,
    l_param: isize,
    time: u32,
    pt: POINT,
}

#[repr(C)]
struct NOTIFYICONDATAW {
    cb_size: u32,
    hwnd: isize,
    u_id: u32,
    u_flags: u32,
    u_callback_message: u32,
    h_icon: isize,
    sz_tip: [u16; 128],
    dw_state: u32,
    dw_state_mask: u32,
    sz_info: [u16; 256],
    u_version: u32,
    sz_info_title: [u16; 64],
    dw_info_flags: u32,
    guid_item: [u8; 16],
    h_balloon_icon: isize,
}

#[repr(C)]
struct COPYDATASTRUCT {
    dw_data: usize,
    cb_data: u32,
    lp_data: *const c_void,
}

// ---------------------------------------------------------------- 原生 API

#[link(name = "user32")]
extern "system" {
    fn RegisterClassW(lp_wnd_class: *const WNDCLASSW) -> u16;
    fn CreateWindowExW(
        ex_style: u32,
        class_name: *const u16,
        window_name: *const u16,
        style: u32,
        x: i32,
        y: i32,
        w: i32,
        h: i32,
        parent: isize,
        menu: isize,
        instance: isize,
        param: *mut c_void,
    ) -> isize;
    fn DefWindowProcW(hwnd: isize, msg: u32, wparam: usize, lparam: isize) -> isize;
    fn CallWindowProcW(
        prev: isize,
        hwnd: isize,
        msg: u32,
        wparam: usize,
        lparam: isize,
    ) -> isize;
    fn SetWindowLongPtrW(hwnd: isize, index: i32, value: isize) -> isize;
    fn GetMessageW(msg: *mut MSG, hwnd: isize, min: u32, max: u32) -> i32;
    fn TranslateMessage(msg: *const MSG) -> i32;
    fn DispatchMessageW(msg: *const MSG) -> isize;
    fn PostQuitMessage(code: i32);
    fn PostMessageW(hwnd: isize, msg: u32, wparam: usize, lparam: isize) -> i32;
    fn SendMessageTimeoutW(
        hwnd: isize,
        msg: u32,
        wparam: usize,
        lparam: isize,
        flags: u32,
        timeout: u32,
        result: *mut usize,
    ) -> isize;
    fn CreatePopupMenu() -> isize;
    fn AppendMenuW(menu: isize, flags: u32, id: usize, item: *const u16) -> i32;
    fn TrackPopupMenu(
        menu: isize,
        flags: u32,
        x: i32,
        y: i32,
        reserved: i32,
        hwnd: isize,
        rect: *const RECT,
    ) -> i32;
    fn DestroyMenu(menu: isize) -> i32;
    fn GetCursorPos(pt: *mut POINT) -> i32;
    fn SetForegroundWindow(hwnd: isize) -> i32;
    fn ShowWindow(hwnd: isize, cmd: i32) -> i32;
    fn IsWindow(hwnd: isize) -> i32;
    fn IsWindowVisible(hwnd: isize) -> i32;
    fn LoadImageW(
        instance: isize,
        name: *const u16,
        kind: u32,
        cx: i32,
        cy: i32,
        load: u32,
    ) -> isize;
    fn LoadIconW(instance: isize, name: *const u16) -> isize;
    fn EnumWindows(cb: extern "system" fn(isize, isize) -> i32, lparam: isize) -> i32;
    fn GetWindowThreadProcessId(hwnd: isize, pid: *mut u32) -> u32;
    fn GetClassNameW(hwnd: isize, buf: *mut u16, max: i32) -> i32;
}

#[link(name = "shell32")]
extern "system" {
    fn Shell_NotifyIconW(op: u32, data: *const NOTIFYICONDATAW) -> i32;
}

#[link(name = "kernel32")]
extern "system" {
    fn CreateMutexW(attrs: *mut c_void, initial: i32, name: *const u16) -> isize;
    fn GetLastError() -> u32;
    fn OpenProcess(access: u32, inherit: i32, pid: u32) -> isize;
    fn QueryFullProcessImageNameW(
        process: isize,
        flags: u32,
        buf: *mut u16,
        size: *mut u32,
    ) -> i32;
    fn CloseHandle(handle: isize) -> i32;
    fn GetCurrentProcessId() -> u32;
    fn GetModuleHandleW(name: *const u16) -> isize;
}

// ---------------------------------------------------------------- 状态

static MUTEX: AtomicIsize = AtomicIsize::new(0);
static TRAY_HWND: AtomicIsize = AtomicIsize::new(0);
static MAIN_HWND: AtomicIsize = AtomicIsize::new(0);
static OLD_PROC: AtomicIsize = AtomicIsize::new(0);
static CLOSE_TO_TRAY: AtomicI32 = AtomicI32::new(1);
static ALLOW_CLOSE: AtomicBool = AtomicBool::new(false);
static TRAY_READY: AtomicBool = AtomicBool::new(false);
static BALLOON_SHOWN: AtomicBool = AtomicBool::new(false);
static STARTED: Once = Once::new();
static OPEN_BUF: Mutex<Option<String>> = Mutex::new(None);
static SHELL_EVENT_LOCK: Mutex<()> = Mutex::new(());
static SHELL_EVENT_CONDVAR: Condvar = Condvar::new();

/// 唤醒在后台 isolate 中阻塞等待媒体键 / 待打开文件的后台线程。
pub(crate) fn notify_shell_event() {
    let _guard = SHELL_EVENT_LOCK.lock();
    SHELL_EVENT_CONDVAR.notify_all();
}

fn wide(s: &str) -> Vec<u16> {
    s.encode_utf16().chain(std::iter::once(0)).collect()
}

fn copy_wide(dst: &mut [u16], src: &str) {
    let mut i = 0;
    for c in src.encode_utf16() {
        if i + 1 >= dst.len() {
            break;
        }
        dst[i] = c;
        i += 1;
    }
    dst[i] = 0;
}

fn log(m: &str) {
    crate::smtc::diag_log(m);
}

// ---------------------------------------------------------------- 单实例

/// 命名互斥体保活：句柄不关闭即持有到进程结束。
#[no_mangle]
pub extern "C" fn shell_single_instance() -> i32 {
    let name = wide("Local\\Music.SingleInstance.v1");
    let h = unsafe { CreateMutexW(std::ptr::null_mut(), 0, name.as_ptr()) };
    let err = unsafe { GetLastError() };
    if h == 0 {
        log("shell: CreateMutex 失败，按唯一实例继续");
        return 1;
    }
    if err == ERROR_ALREADY_EXISTS {
        unsafe { CloseHandle(h) };
        let hit = activate_existing();
        log(&format!("shell: 已有实例在运行，激活结果={hit}"));
        return 0;
    }
    MUTEX.store(h, Ordering::SeqCst);
    1
}

struct FindCtx {
    found: isize,
}

extern "system" fn find_peer_cb(hwnd: isize, lparam: isize) -> i32 {
    let ctx = unsafe { &mut *(lparam as *mut FindCtx) };
    let mut pid: u32 = 0;
    unsafe { GetWindowThreadProcessId(hwnd, &mut pid) };
    if pid == 0 || pid == unsafe { GetCurrentProcessId() } {
        return 1;
    }
    let mut buf = [0u16; 128];
    let n = unsafe { GetClassNameW(hwnd, buf.as_mut_ptr(), buf.len() as i32) };
    if n <= 0 {
        return 1;
    }
    if String::from_utf16_lossy(&buf[..n as usize]) != WND_CLASS_FLUTTER {
        return 1;
    }
    // 同名 Flutter 类窗口可能是别的程序：必须校验目标进程的可执行文件名。
    let ph = unsafe { OpenProcess(PROCESS_QUERY_LIMITED_INFORMATION, 0, pid) };
    if ph == 0 {
        return 1;
    }
    let mut pbuf = [0u16; 1024];
    let mut len: u32 = 1024;
    let ok = unsafe { QueryFullProcessImageNameW(ph, 0, pbuf.as_mut_ptr(), &mut len) };
    unsafe { CloseHandle(ph) };
    if ok == 0 {
        return 1;
    }
    let path = String::from_utf16_lossy(&pbuf[..len as usize]).to_lowercase();
    if !path.ends_with("music.exe") {
        return 1;
    }
    unsafe {
        ShowWindow(hwnd, SW_SHOW);
        ShowWindow(hwnd, SW_RESTORE);
        SetForegroundWindow(hwnd);
    }
    ctx.found = hwnd;
    0
}

/// 找到已在运行的「音乐」主窗并置前；把本次命令行里的音频文件转发过去。
fn activate_existing() -> i32 {
    let mut ctx = FindCtx { found: 0 };
    unsafe { EnumWindows(find_peer_cb, &mut ctx as *mut FindCtx as isize) };
    if ctx.found != 0 {
        forward_open_args(ctx.found);
        1
    } else {
        0
    }
}

fn forward_open_args(hwnd: isize) {
    const EXTS: [&str; 8] = [
        ".mp3", ".flac", ".wav", ".m4a", ".aac", ".ogg", ".opus", ".wma",
    ];
    for a in std::env::args().skip(1) {
        let p = a.trim().trim_matches('"').to_string();
        let low = p.to_lowercase();
        if !EXTS.iter().any(|e| low.ends_with(e)) {
            continue;
        }
        if !std::path::Path::new(&p).exists() {
            continue;
        }
        let w: Vec<u16> = p.encode_utf16().chain(std::iter::once(0)).collect();
        let cds = COPYDATASTRUCT {
            dw_data: 1,
            cb_data: (w.len() * 2) as u32,
            lp_data: w.as_ptr() as *const c_void,
        };
        let mut res: usize = 0;
        unsafe {
            SendMessageTimeoutW(
                hwnd,
                WM_COPYDATA,
                0,
                &cds as *const COPYDATASTRUCT as isize,
                SMTO_ABORTIFHUNG,
                1500,
                &mut res,
            );
        }
        log(&format!("shell: 已把打开请求转发给运行中的实例: {p}"));
    }
}

// ---------------------------------------------------------------- 主窗子类化

/// 拦 WM_CLOSE 改成隐藏；拦 WM_COPYDATA 收下第二实例转来的文件。
extern "system" fn main_subclass(hwnd: isize, msg: u32, wparam: usize, lparam: isize) -> isize {
    if msg == WM_CLOSE {
        if CLOSE_TO_TRAY.load(Ordering::SeqCst) != 0 && !ALLOW_CLOSE.load(Ordering::SeqCst) {
            unsafe { ShowWindow(hwnd, SW_HIDE) };
            balloon_once();
            log("shell: WM_CLOSE -> 隐藏到托盘（音频继续）");
            return 0;
        }
    } else if msg == WM_COPYDATA {
        if lparam != 0 {
            let cds = unsafe { &*(lparam as *const COPYDATASTRUCT) };
            if !cds.lp_data.is_null() && cds.cb_data > 1 {
                let n = cds.cb_data as usize / 2;
                let s = unsafe { std::slice::from_raw_parts(cds.lp_data as *const u16, n) };
                let txt = String::from_utf16_lossy(s)
                    .trim_end_matches('\0')
                    .to_string();
                if !txt.is_empty() {
                    if let Ok(mut g) = OPEN_BUF.lock() {
                        *g = Some(txt.clone());
                    }
                    notify_shell_event();
                    show_main();
                    log(&format!("shell: 收到打开请求 {txt}"));
                }
            }
        }
        return 1;
    }
    let old = OLD_PROC.load(Ordering::SeqCst);
    if old != 0 {
        unsafe { CallWindowProcW(old, hwnd, msg, wparam, lparam) }
    } else {
        unsafe { DefWindowProcW(hwnd, msg, wparam, lparam) }
    }
}

fn balloon_once() {
    if BALLOON_SHOWN.swap(true, Ordering::SeqCst) {
        return;
    }
    let tray = TRAY_HWND.load(Ordering::SeqCst);
    if tray == 0 {
        return;
    }
    let mut d: NOTIFYICONDATAW = unsafe { std::mem::zeroed() };
    d.cb_size = std::mem::size_of::<NOTIFYICONDATAW>() as u32;
    d.hwnd = tray;
    d.u_id = 1;
    d.u_flags = NIF_INFO;
    d.dw_info_flags = NIIF_INFO;
    copy_wide(&mut d.sz_info_title, "音乐");
    copy_wide(&mut d.sz_info, "已最小化到托盘，音乐继续播放。双击图标可恢复窗口。");
    unsafe { Shell_NotifyIconW(NIM_MODIFY, &d) };
}

// ---------------------------------------------------------------- 托盘

extern "system" fn tray_proc(hwnd: isize, msg: u32, wparam: usize, lparam: isize) -> isize {
    if msg == WM_TRAY {
        let ev = (lparam as u32) & 0xFFFF;
        match ev {
            WM_LBUTTONUP | WM_LBUTTONDBLCLK | NIN_BALLOONUSERCLICK => show_main(),
            WM_RBUTTONUP => unsafe { tray_menu(hwnd) },
            _ => {}
        }
        return 0;
    }
    if msg == WM_DESTROY {
        unsafe { PostQuitMessage(0) };
        return 0;
    }
    unsafe { DefWindowProcW(hwnd, msg, wparam, lparam) }
}

unsafe fn tray_menu(hwnd: isize) {
    let m = CreatePopupMenu();
    if m == 0 {
        return;
    }
    let a = wide("打开音乐");
    AppendMenuW(m, MF_STRING, 1, a.as_ptr());
    AppendMenuW(m, MF_SEPARATOR, 0, std::ptr::null());
    let b = wide("播放 / 暂停");
    AppendMenuW(m, MF_STRING, 2, b.as_ptr());
    let c = wide("上一首");
    AppendMenuW(m, MF_STRING, 3, c.as_ptr());
    let d = wide("下一首");
    AppendMenuW(m, MF_STRING, 4, d.as_ptr());
    AppendMenuW(m, MF_SEPARATOR, 0, std::ptr::null());
    let e = wide("退出音乐");
    AppendMenuW(m, MF_STRING, 5, e.as_ptr());

    let mut pt = POINT::default();
    GetCursorPos(&mut pt);
    // 不抢前台会导致菜单点了不消失（Win32 托盘菜单的经典坑）。
    SetForegroundWindow(hwnd);
    let cmd = TrackPopupMenu(
        m,
        TPM_RETURNCMD | TPM_LEFTALIGN,
        pt.x,
        pt.y,
        0,
        hwnd,
        std::ptr::null(),
    );
    PostMessageW(hwnd, WM_NULL, 0, 0);
    DestroyMenu(m);

    match cmd {
        1 => show_main(),
        2 => crate::smtc::push_action(1),
        3 => crate::smtc::push_action(5),
        4 => crate::smtc::push_action(4),
        5 => quit(),
        _ => {}
    }
}

fn show_main() {
    let h = MAIN_HWND.load(Ordering::SeqCst);
    if h == 0 {
        return;
    }
    unsafe {
        ShowWindow(h, SW_SHOW);
        ShowWindow(h, SW_RESTORE);
        SetForegroundWindow(h);
    }
}

fn quit() {
    log("shell: 托盘菜单退出");
    ALLOW_CLOSE.store(true, Ordering::SeqCst);
    let h = MAIN_HWND.load(Ordering::SeqCst);
    if h != 0 {
        unsafe { PostMessageW(h, WM_CLOSE, 0, 0) };
    }
}

fn find_main() -> isize {
    let cached = MAIN_HWND.load(Ordering::SeqCst);
    if cached != 0 && unsafe { IsWindow(cached) } != 0 {
        return cached;
    }
    struct C2 {
        pid: u32,
        hwnd: isize,
    }
    extern "system" fn cb(hwnd: isize, lp: isize) -> i32 {
        let c = unsafe { &mut *(lp as *mut C2) };
        let mut pid: u32 = 0;
        unsafe { GetWindowThreadProcessId(hwnd, &mut pid) };
        if pid != c.pid {
            return 1;
        }
        let mut buf = [0u16; 128];
        let n = unsafe { GetClassNameW(hwnd, buf.as_mut_ptr(), buf.len() as i32) };
        if n > 0 && String::from_utf16_lossy(&buf[..n as usize]) == WND_CLASS_FLUTTER {
            c.hwnd = hwnd;
            return 0;
        }
        1
    }
    let mut c = C2 {
        pid: unsafe { GetCurrentProcessId() },
        hwnd: 0,
    };
    unsafe { EnumWindows(cb, &mut c as *mut C2 as isize) };
    if c.hwnd != 0 {
        MAIN_HWND.store(c.hwnd, Ordering::SeqCst);
    }
    c.hwnd
}

fn run() {
    // 等主窗出现（Flutter 起窗有 1~3 秒延迟）。
    let mut main_hwnd: isize = 0;
    for _ in 0..400 {
        main_hwnd = find_main();
        if main_hwnd != 0 {
            break;
        }
        std::thread::sleep(std::time::Duration::from_millis(50));
    }
    if main_hwnd == 0 {
        log("shell: 20s 内未找到主窗，托盘放弃初始化");
        return;
    }
    let old = unsafe {
        SetWindowLongPtrW(
            main_hwnd,
            GWLP_WNDPROC,
            main_subclass as *const () as isize,
        )
    };
    if old == 0 {
        log("shell: 子类化主窗失败（SetWindowLongPtrW=0）");
    } else {
        OLD_PROC.store(old, Ordering::SeqCst);
        log("shell: 主窗已子类化（WM_CLOSE -> 托盘）");
    }

    let instance = unsafe { GetModuleHandleW(std::ptr::null()) };
    let cls_name = wide("MusicTrayWnd");
    let wc = WNDCLASSW {
        style: 0,
        lpfn_wnd_proc: tray_proc as *const () as isize,
        cb_cls_extra: 0,
        cb_wnd_extra: 0,
        h_instance: instance,
        h_icon: 0,
        h_cursor: 0,
        hbr_background: 0,
        lpsz_menu_name: std::ptr::null(),
        lpsz_class_name: cls_name.as_ptr(),
    };
    unsafe { RegisterClassW(&wc) };
    let title = wide("MusicTray");
    let hwnd = unsafe {
        CreateWindowExW(
            0,
            cls_name.as_ptr(),
            title.as_ptr(),
            0,
            0,
            0,
            0,
            0,
            0,
            0,
            instance,
            std::ptr::null_mut(),
        )
    };
    if hwnd == 0 {
        log("shell: 创建托盘窗口失败");
        return;
    }
    TRAY_HWND.store(hwnd, Ordering::SeqCst);

    // 托盘图标直接取 exe 资源里的图标组（与窗口/任务栏同一个，保证一致）。
    // apply_exe_meta.ps1 用 rcedit 写入的 RT_GROUP_ICON 资源 ID 是 101（不是 1）；
    // 之前只按 ID 1 取会失败并退回系统默认图标 IDI_APPLICATION，托盘里就看不到应用图标。
    // 先取 101，再兼容 ID 1，最后才回退系统默认图标。
    let mut hicon = unsafe {
        LoadImageW(
            instance,
        101 as *const u16,
            IMAGE_ICON,
            0,
            0,
            LR_DEFAULTSIZE,
        )
    };
    if hicon == 0 {
        hicon = unsafe {
            LoadImageW(
                instance,
                1 as *const u16,
                IMAGE_ICON,
                0,
                0,
                LR_DEFAULTSIZE,
            )
        };
    }
    if hicon == 0 {
        hicon = unsafe { LoadIconW(0, IDI_APPLICATION as *const u16) };
    }
    let mut d: NOTIFYICONDATAW = unsafe { std::mem::zeroed() };
    d.cb_size = std::mem::size_of::<NOTIFYICONDATAW>() as u32;
    d.hwnd = hwnd;
    d.u_id = 1;
    d.u_flags = NIF_MESSAGE | NIF_ICON | NIF_TIP;
    d.u_callback_message = WM_TRAY;
    d.h_icon = hicon;
    copy_wide(&mut d.sz_tip, "音乐");
    let ok = unsafe { Shell_NotifyIconW(NIM_ADD, &d) };
    TRAY_READY.store(ok != 0, Ordering::SeqCst);
    log(&format!(
        "shell: 托盘图标已添加 ok={} hicon=0x{:X}",
        ok, hicon
    ));

    let mut msg: MSG = unsafe { std::mem::zeroed() };
    while unsafe { GetMessageW(&mut msg, 0, 0, 0) } > 0 {
        unsafe {
            TranslateMessage(&msg);
            DispatchMessageW(&msg);
        }
    }
    unsafe { Shell_NotifyIconW(NIM_DELETE, &d) };
    TRAY_READY.store(false, Ordering::SeqCst);
}

/// 启动托盘与单实例监听（幂等；close_to_tray: 1 关闭窗口时隐藏到托盘）。
#[no_mangle]
pub extern "C" fn shell_start(close_to_tray: i32) -> i32 {
    CLOSE_TO_TRAY.store(if close_to_tray != 0 { 1 } else { 0 }, Ordering::SeqCst);
    STARTED.call_once(|| {
        std::thread::spawn(run);
    });
    0
}

#[no_mangle]
pub extern "C" fn shell_set_close_to_tray(v: i32) -> i32 {
    CLOSE_TO_TRAY.store(if v != 0 { 1 } else { 0 }, Ordering::SeqCst);
    CLOSE_TO_TRAY.load(Ordering::SeqCst)
}

#[no_mangle]
pub extern "C" fn shell_tray_alive() -> i32 {
    if TRAY_READY.load(Ordering::SeqCst) {
        1
    } else {
        0
    }
}

/// 主窗是否可见（诊断页显示用）。
#[no_mangle]
pub extern "C" fn shell_main_visible() -> i32 {
    let h = MAIN_HWND.load(Ordering::SeqCst);
    if h != 0 && unsafe { IsWindowVisible(h) } != 0 {
        1
    } else {
        0
    }
}

/// 主动显示主窗（Dart 侧「从托盘恢复」等场景）。
#[no_mangle]
pub extern "C" fn shell_show_main() -> i32 {
    show_main();
    0
}

/// 更新托盘悬浮提示（换歌时由 Dart 写入「歌名 - 歌手」）。
#[no_mangle]
pub extern "C" fn shell_set_tip(text: *const u8, len: usize) -> i32 {
    let tray = TRAY_HWND.load(Ordering::SeqCst);
    if tray == 0 || text.is_null() || len == 0 {
        return -1;
    }
    let bytes = unsafe { std::slice::from_raw_parts(text, len) };
    let s = String::from_utf8_lossy(bytes);
    let mut d: NOTIFYICONDATAW = unsafe { std::mem::zeroed() };
    d.cb_size = std::mem::size_of::<NOTIFYICONDATAW>() as u32;
    d.hwnd = tray;
    d.u_id = 1;
    d.u_flags = NIF_TIP;
    copy_wide(&mut d.sz_tip, &s);
    let ok = unsafe { Shell_NotifyIconW(NIM_MODIFY, &d) };
    if ok != 0 {
        0
    } else {
        -1
    }
}

/// 取走第二实例转来的待打开文件（UTF-8 写入 Dart 缓冲），返回字节数，0 = 无。
#[no_mangle]
pub extern "C" fn shell_take_open_path(buf: *mut u8, cap: usize) -> i32 {
    if buf.is_null() || cap == 0 {
        return 0;
    }
    let taken = match OPEN_BUF.lock() {
        Ok(mut g) => g.take(),
        Err(_) => None,
    };
    let Some(path) = taken else {
        return 0;
    };
    let b = path.as_bytes();
    let n = b.len().min(cap - 1);
    unsafe {
        std::ptr::copy_nonoverlapping(b.as_ptr(), buf, n);
        *buf.add(n) = 0;
    }
    n as i32
}

/// 阻塞等待桌面壳层事件（媒体键动作或第二实例转来的待打开文件）。
/// 仅供 Dart 后台 isolate 调用：返回 0 超时、100 有打开文件待取走、
/// 1..9 为媒体键动作码（动作不在这里取走，由主 isolate 调用
/// `smtc_take_action` 消费）；条件变量唤醒，空闲时不占 CPU、不唤醒 UI isolate。
#[no_mangle]
pub extern "C" fn shell_wait_events(timeout_ms: u32) -> i32 {
    let timeout = Duration::from_millis(timeout_ms.clamp(1, 60000) as u64);
    let deadline = Instant::now() + timeout;
    loop {
        let action = crate::smtc::pending_action();
        if action != 0 {
            return action;
        }
        let has_open = OPEN_BUF
            .lock()
            .map(|g| g.is_some())
            .unwrap_or(false);
        if has_open {
            return 100;
        }
        let guard = match SHELL_EVENT_LOCK.lock() {
            Ok(g) => g,
            Err(_) => return 0,
        };
        // 加锁后再检查一次，避免检查与 wait 之间丢失唤醒。
        let action2 = crate::smtc::pending_action();
        if action2 != 0 {
            drop(guard);
            return action2;
        }
        let has_open2 = OPEN_BUF
            .lock()
            .map(|g| g.is_some())
            .unwrap_or(false);
        if has_open2 {
            drop(guard);
            return 100;
        }
        let remaining = deadline.saturating_duration_since(Instant::now());
        if remaining.is_zero() {
            return 0;
        }
        let (g, _) = match SHELL_EVENT_CONDVAR.wait_timeout(guard, remaining) {
            Ok(v) => v,
            Err(_) => return 0,
        };
        drop(g);
    }
}
