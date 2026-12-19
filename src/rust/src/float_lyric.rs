//! Desktop floating lyric window (Windows topmost GDI window).
//!
//! Called from Flutter over FFI:
//! * `float_lyric_start`    create the topmost window (own thread + message loop)
//! * `float_lyric_update`   set two text lines (main / translation)
//! * `float_lyric_update_ex` set text lines plus a 0..1 progress (karaoke fill)
//! * `float_lyric_set_config` font size / opacity / show-sub / always-on-top / style
//! * `float_lyric_set_pos`  move the window
//! * `float_lyric_stop`     close the window
//! * `float_lyric_alive`    whether the window is open
//!
//! Rendering is fully isolated from the Flutter / audio engines: the window runs
//! on its own thread with its own message loop, so opening it can never take the
//! audio (libmpv) down. Transparency is per-pixel (UpdateLayeredWindow with 32-bit
//! premultiplied alpha + grayscale anti-aliased text): smooth glyph edges with no
//! jaggies and no colour fringes; karaoke progress fill on the main line.

#![allow(non_snake_case)]

use std::os::raw::{c_char, c_int, c_void};
use std::sync::atomic::{AtomicIsize, AtomicU32, Ordering};
use std::sync::Mutex;

type HWND = *mut c_void;
type HINSTANCE = *mut c_void;
type HDC = *mut c_void;
type HBRUSH = *mut c_void;
type HFONT = *mut c_void;
type HGDIOBJ = *mut c_void;
type HICON = *mut c_void;
type HCURSOR = *mut c_void;
type HMENU = *mut c_void;
type HBITMAP = *mut c_void;
type LRESULT = isize;
type WPARAM = usize;
type LPARAM = isize;
type ATOM = u16;

#[repr(C)]
#[derive(Clone, Copy)]
struct RECT {
    left: c_int,
    top: c_int,
    right: c_int,
    bottom: c_int,
}

#[repr(C)]
#[derive(Clone, Copy)]
struct WINDOWPOS {
    hwnd: HWND,
    hwnd_insert_after: HWND,
    x: c_int,
    y: c_int,
    cx: c_int,
    cy: c_int,
    flags: u32,
}

#[repr(C)]
struct MONITORINFO {
    cb_size: u32,
    rc_monitor: RECT,
    rc_work: RECT,
    dw_flags: u32,
}

#[repr(C)]
#[derive(Clone, Copy)]
struct SIZE {
    cx: c_int,
    cy: c_int,
}

#[repr(C)]
struct BITMAPINFOHEADER {
    bi_size: u32,
    bi_width: c_int,
    bi_height: c_int,
    bi_planes: u16,
    bi_bit_count: u16,
    bi_compression: u32,
    bi_size_image: u32,
    bi_x_pels_per_meter: c_int,
    bi_y_pels_per_meter: c_int,
    bi_clr_used: u32,
    bi_clr_important: u32,
}

#[repr(C)]
struct BITMAPINFO {
    bmi_header: BITMAPINFOHEADER,
    bmi_colors: [u32; 1],
}

#[repr(C)]
#[derive(Clone, Copy)]
struct BLENDFUNCTION {
    blend_op: u8,
    blend_flags: u8,
    source_constant_alpha: u8,
    alpha_format: u8,
}

#[repr(C)]
struct PAINTSTRUCT {
    hdc: HDC,
    f_erase: c_int,
    rc_paint: RECT,
    f_restore: c_int,
    f_inc_update: c_int,
    rgb_reserved: [u8; 32],
}

#[repr(C)]
#[derive(Clone, Copy)]
struct POINT {
    x: c_int,
    y: c_int,
}

#[repr(C)]
struct TRACKMOUSEEVENT {
    cb_size: u32,
    flags: u32,
    hwnd_track: HWND,
    hover_time: u32,
}

#[repr(C)]
struct MSG {
    hwnd: HWND,
    message: u32,
    wParam: WPARAM,
    lParam: LPARAM,
    time: u32,
    pt: POINT,
    lPrivate: u32,
}

type WNDPROC = Option<unsafe extern "system" fn(HWND, u32, WPARAM, LPARAM) -> LRESULT>;

#[repr(C)]
struct WNDCLASSEXW {
    cbSize: u32,
    style: u32,
    lpfnWndProc: WNDPROC,
    cbClsExtra: c_int,
    cbWndExtra: c_int,
    hInstance: HINSTANCE,
    hIcon: HICON,
    hCursor: HCURSOR,
    hbrBackground: HBRUSH,
    lpszMenuName: *const u16,
    lpszClassName: *const u16,
    hIconSm: HICON,
}

#[link(name = "user32")]
extern "system" {
    fn RegisterClassExW(cls: *const WNDCLASSEXW) -> ATOM;
    fn CreateWindowExW(
        ex: u32,
        cls: *const u16,
        name: *const u16,
        style: u32,
        x: c_int,
        y: c_int,
        w: c_int,
        h: c_int,
        parent: HWND,
        menu: HMENU,
        inst: HINSTANCE,
        param: *mut c_void,
    ) -> HWND;
    fn DefWindowProcW(hwnd: HWND, msg: u32, wParam: WPARAM, lParam: LPARAM) -> LRESULT;
    fn ShowWindow(hwnd: HWND, cmd: c_int) -> c_int;
    fn SetTimer(hWnd: HWND, nIDEvent: usize, uElapse: u32, lpTimerFunc: *mut c_void) -> usize;
    fn KillTimer(hWnd: HWND, uIDEvent: usize) -> c_int;
    fn UpdateWindow(hwnd: HWND) -> c_int;
    fn GetMessageW(msg: *mut MSG, hwnd: HWND, min: u32, max: u32) -> c_int;
    fn TranslateMessage(msg: *const MSG) -> c_int;
    fn DispatchMessageW(msg: *const MSG) -> LRESULT;
    fn PostMessageW(hwnd: HWND, msg: u32, wParam: WPARAM, lParam: LPARAM) -> c_int;
    fn PostQuitMessage(code: c_int);
    fn SetWindowPos(
        hwnd: HWND,
        after: HWND,
        x: c_int,
        y: c_int,
        cx: c_int,
        cy: c_int,
        flags: u32,
    ) -> c_int;
    fn GetDC(hwnd: HWND) -> HDC;
    fn ReleaseDC(hwnd: HWND, hdc: HDC) -> c_int;
    fn UpdateLayeredWindow(
        hwnd: HWND,
        hdc_dst: HDC,
        ppt_dst: *const POINT,
        psize: *const SIZE,
        hdc_src: HDC,
        ppt_src: *const POINT,
        key: u32,
        pblend: *const BLENDFUNCTION,
        flags: u32,
    ) -> c_int;
    fn BeginPaint(hwnd: HWND, ps: *mut PAINTSTRUCT) -> HDC;
    fn EndPaint(hwnd: HWND, ps: *const PAINTSTRUCT) -> c_int;
    fn GetClientRect(hwnd: HWND, rc: *mut RECT) -> c_int;
    fn ScreenToClient(hwnd: HWND, pt: *mut POINT) -> c_int;
    fn TrackMouseEvent(tme: *mut TRACKMOUSEEVENT) -> c_int;
    fn InvalidateRect(hwnd: HWND, rc: *const RECT, erase: c_int) -> c_int;
    fn LoadCursorW(inst: HINSTANCE, name: *const u16) -> HCURSOR;
    fn GetSystemMetrics(index: c_int) -> c_int;
    fn MonitorFromWindow(hwnd: HWND, flags: u32) -> *mut c_void;
    fn GetMonitorInfoW(hmon: *mut c_void, lpmi: *mut MONITORINFO) -> c_int;
    fn GetCursorPos(pt: *mut POINT) -> c_int;
    fn GetWindowRect(hwnd: HWND, rc: *mut RECT) -> c_int;
    fn SendMessageW(hWnd: HWND, Msg: u32, wParam: WPARAM, lParam: LPARAM) -> LRESULT;
    fn ReleaseCapture() -> c_int;
    fn SetCapture(hWnd: HWND) -> HWND;
    fn SystemParametersInfoW(action: u32, param: u32, out: *mut c_void, winini: u32) -> c_int;
}

#[link(name = "advapi32")]
extern "system" {
    fn RegGetValueW(
        hkey: isize,
        subkey: *const u16,
        value: *const u16,
        flags: u32,
        ty: *mut u32,
        data: *mut c_void,
        cb: *mut u32,
    ) -> i32;
    fn RegOpenKeyExW(hkey: isize, sub: *const u16, opts: u32, sam: u32, out: *mut isize) -> i32;
    fn RegEnumValueW(
        hkey: isize,
        index: u32,
        name: *mut u16,
        name_len: *mut u32,
        reserved: *mut u32,
        ty: *mut u32,
        data: *mut u8,
        data_len: *mut u32,
    ) -> i32;
    fn RegCloseKey(hkey: isize) -> i32;
}

#[link(name = "kernel32")]
extern "system" {
    fn ExpandEnvironmentStringsW(src: *const u16, dst: *mut u16, size: u32) -> u32;
}

#[link(name = "gdi32")]
extern "system" {
    fn CreateSolidBrush(color: u32) -> HBRUSH;
    fn CreatePen(style: c_int, width: c_int, color: u32) -> HGDIOBJ;
    fn SelectObject(hdc: HDC, obj: HGDIOBJ) -> HGDIOBJ;
    fn DeleteObject(obj: HGDIOBJ) -> c_int;
    fn FillRect(hdc: HDC, rc: *const RECT, brush: HBRUSH) -> c_int;
    fn RoundRect(
        hdc: HDC,
        left: c_int,
        top: c_int,
        right: c_int,
        bottom: c_int,
        ellipse_w: c_int,
        ellipse_h: c_int,
    ) -> c_int;
    fn SetBkMode(hdc: HDC, mode: c_int) -> c_int;
    fn SetTextColor(hdc: HDC, color: u32) -> u32;
    fn CreateFontW(
        h: c_int,
        w: c_int,
        esc: c_int,
        ori: c_int,
        weight: c_int,
        italic: u32,
        underline: u32,
        strike: u32,
        charset: u32,
        out_prec: u32,
        clip_prec: u32,
        quality: u32,
        pitch: u32,
        face: *const u16,
    ) -> HFONT;
    fn DrawTextW(hdc: HDC, text: *mut u16, count: c_int, rc: *mut RECT, format: u32) -> c_int;
    fn GetTextExtentPoint32W(hdc: HDC, s: *const u16, count: c_int, psiz: *mut SIZE) -> c_int;
    fn IntersectClipRect(hdc: HDC, l: c_int, t: c_int, r: c_int, b: c_int) -> c_int;
    fn SaveDC(hdc: HDC) -> c_int;
    fn RestoreDC(hdc: HDC, saved: c_int) -> c_int;
    fn CreateCompatibleDC(hdc: HDC) -> HDC;
    fn CreateCompatibleBitmap(hdc: HDC, w: c_int, h: c_int) -> HGDIOBJ;
    fn CreateDIBSection(
        hdc: HDC,
        pbmi: *const BITMAPINFO,
        usage: u32,
        ppv_bits: *mut *mut c_void,
        section: *mut c_void,
        offset: u32,
    ) -> HBITMAP;
    fn BitBlt(
        dst: HDC,
        x: c_int,
        y: c_int,
        w: c_int,
        h: c_int,
        src: HDC,
        sx: c_int,
        sy: c_int,
        rop: u32,
    ) -> c_int;
    fn DeleteDC(hdc: HDC) -> c_int;
}

#[link(name = "kernel32")]
extern "system" {
    fn GetModuleHandleW(name: *const u16) -> HINSTANCE;
}

// ---------------------------------------------------------------- constants

const WS_POPUP: u32 = 0x8000_0000;
const WS_EX_TOPMOST: u32 = 0x0000_0008;
const WS_EX_TOOLWINDOW: u32 = 0x0000_0080;
const WS_EX_LAYERED: u32 = 0x0008_0000;
const WS_EX_TRANSPARENT: u32 = 0x0000_0020;
const SW_SHOW: c_int = 5;
const SWP_NOSIZE: u32 = 0x0001;
const SWP_NOMOVE: u32 = 0x0002;
const SWP_NOZORDER: u32 = 0x0004;
const SWP_NOACTIVATE: u32 = 0x0010;
const HWND_TOPMOST: isize = -1;
const HWND_NOTOPMOST: isize = -2;

const WM_PAINT: u32 = 0x000F;
const WM_CLOSE: u32 = 0x0010;
const WM_ERASEBKGND: u32 = 0x0014;
const WM_NCHITTEST: u32 = 0x0084;
const WM_DESTROY: u32 = 0x0002;
const HTCAPTION: LRESULT = 2;
const WM_NCLBUTTONDOWN: u32 = 0x00A1;
const WM_APP_REPAINT: u32 = 0x8001;
const WM_APP_STYLE: u32 = 0x8002;

const WM_MOUSEMOVE: u32 = 0x0200;
const WM_LBUTTONDOWN: u32 = 0x0201;
const WM_LBUTTONUP: u32 = 0x0202;
const WM_MOUSELEAVE: u32 = 0x02A3;
const WM_TIMER: u32 = 0x0113;
const TIMER_HOVER: usize = 100;
const HTCLIENT: LRESULT = 1;
const HTTRANSPARENT: LRESULT = -1;
const TME_LEAVE: u32 = 0x00000002;
const TME_NONCLIENT: u32 = 0x00000010;
// 整窗是 HTCAPTION（可拖动）→ 鼠标在歌词上时系统发的是非客户区消息
// （WM_NCMOUSEMOVE），而不是 WM_MOUSEMOVE。悬停工具条必须靠它们触发。
const WM_NCMOUSEMOVE: u32 = 0x00A0;
const WM_NCMOUSELEAVE: u32 = 0x02A2;

const WM_WINDOWPOSCHANGING: u32 = 0x0046;
const MONITOR_DEFAULTTONEAREST: u32 = 2;
const SNAP_PX: c_int = 5;
// 居中吸附（PPT 对齐参考线式）：拖到屏幕水平/垂直中线附近时自动吸到正中。
const CENTER_SNAP_PX: c_int = 14;

const DT_CENTER: u32 = 0x0001;
const DT_SINGLELINE: u32 = 0x0020;
const DT_VCENTER: u32 = 0x0004;
const DT_END_ELLIPSIS: u32 = 0x8000;

const TRANSPARENT: c_int = 1;
const FW_SEMIBOLD: c_int = 600;
const FW_BOLD: c_int = 700;
const ANTIALIASED_QUALITY: u32 = 4;
const DEFAULT_CHARSET: u32 = 1;

// 逐像素透明（UpdateLayeredWindow + 32 位预乘 alpha）：真色 + 纯白蒙版各画一遍，
// 蒙版亮度即 alpha、黑底上的真色即预乘色。文字用灰度抗锯齿（4），边缘平滑无锯齿；
// 没有品红抠像，也绝无抠像时代的彩边/描边。勿用 ClearType（5）：
// 彩色次像素会在透明边缘留下彩边。
const AC_SRC_OVER: u8 = 0;
const AC_SRC_ALPHA: u8 = 1;
const ULW_ALPHA: u32 = 0x0000_0002;
const BOX_COLOR: u32 = rgb(26, 22, 34);
const TEXT_DIM: u32 = rgb(150, 145, 165);
const TEXT_SUB: u32 = rgb(178, 172, 195);
const ACCENT: u32 = rgb(255, 105, 180); // karaoke highlight (hot pink)
const TEXT_OUTLINE: u32 = rgb(12, 10, 18); // 文字描边（无底框时保证可读）

const fn rgb(r: u32, g: u32, b: u32) -> u32 {
    r | (g << 8) | (b << 16)
}

// ---------------------------------------------------------------- state

#[derive(Clone)]
struct Texts {
    main: String,
    sub: String,
}

#[derive(Clone, Copy)]
struct Config {
    font_size: c_int, // main font px (scaled by style)
    opacity: c_int,   // 0..100
    show_sub: c_int,  // 0/1
    on_top: c_int,    // 0/1
    style: c_int,     // 0 single / 1 double / 2 big
    weight: c_int,    // 粗细档位 0..4（手工加粗像素，越大越粗）
    base_color: u32,  // 未唱文字色（同步播放页歌词底色）
    hi_color: u32,    // 已唱/卡拉OK 高亮色（同步播放页歌词进度色）
    sub_color: u32,   // 译文色
    locked: c_int,    // 锁定歌词：0/1（锁定后歌词主体鼠标穿透，仅工具条可点）
}

static TEXTS: Mutex<Texts> = Mutex::new(Texts {
    main: String::new(),
    sub: String::new(),
});
static CONFIG: Mutex<Config> = Mutex::new(Config {
    font_size: 22,
    opacity: 100,
    show_sub: 1,
    on_top: 1,
    style: 1,
    weight: 2,
    base_color: rgb(85, 85, 95),     // 未唱：干净深灰（浅底可读；深色主题由 set_colors 覆盖为白）
    hi_color: rgb(245, 243, 250),    // 已唱：白（莫奈色由 set_colors 动态覆盖）
    sub_color: rgb(142, 142, 152),   // 译文：中灰
    locked: 0,
});
static PROGRESS: AtomicU32 = AtomicU32::new(0); // f32 bits, 0..1
static HWND_CELL: AtomicIsize = AtomicIsize::new(0);
static HOVERED: AtomicU32 = AtomicU32::new(0); // 0/1 mouse over the bar
// 手动拖动状态（整窗是客户区，非按钮区按下即拖）。
static DRAGGING: AtomicU32 = AtomicU32::new(0);
static DRAG_CX: AtomicIsize = AtomicIsize::new(0);
static DRAG_CY: AtomicIsize = AtomicIsize::new(0);
static DRAG_WX: AtomicIsize = AtomicIsize::new(0);
static DRAG_WY: AtomicIsize = AtomicIsize::new(0);

// Hover toolbar (SPlayer-style settings): quick page + 完整「设置」页，
// 点 [设置] 齿轮展开，所有改动即时生效。
const TB_BTN_W: c_int = 56;
const TB_BTN_H: c_int = 26;
const TB_GAP: c_int = 8;
// 工具条独立于歌词卡片：卡片只占窗口下部，顶部留出一条透明区放工具条（在框外）。
const TB_STRIP_H: c_int = 34;

// toolbar action ids
const ACT_FONT_MINUS: u32 = 0;
const ACT_STYLE: u32 = 1;
const ACT_FONT_PLUS: u32 = 2;
const ACT_SETTINGS: u32 = 3;
const ACT_TRANS: u32 = 4;
const ACT_OP_MINUS: u32 = 5;
const ACT_OP_PLUS: u32 = 6;
const ACT_ONTOP: u32 = 7;
const ACT_BACK: u32 = 8;
const ACT_W_MINUS: u32 = 9;
const ACT_W_PLUS: u32 = 10;
const ACT_LOCK: u32 = 11;

static SETTINGS_PAGE: AtomicU32 = AtomicU32::new(0); // 0 quick / 1 settings

fn toolbar_buttons(page: u32, locked: bool) -> Vec<(u32, &'static str)> {
    let lock_label = if locked { "解锁" } else { "锁定" };
    if page == 0 {
        vec![
            (ACT_FONT_MINUS, "A-"),
            (ACT_FONT_PLUS, "A+"),
            (ACT_W_MINUS, "粗-"),
            (ACT_W_PLUS, "粗+"),
            (ACT_STYLE, "样式"),
            (ACT_SETTINGS, "设置"),
            (ACT_LOCK, lock_label),
        ]
    } else {
        vec![
            (ACT_FONT_MINUS, "字号-"),
            (ACT_FONT_PLUS, "字号+"),
            (ACT_W_MINUS, "粗细-"),
            (ACT_W_PLUS, "粗细+"),
            (ACT_STYLE, "样式"),
            (ACT_TRANS, "译文"),
            (ACT_OP_MINUS, "透明-"),
            (ACT_OP_PLUS, "透明+"),
            (ACT_ONTOP, "置顶"),
            (ACT_LOCK, lock_label),
            (ACT_BACK, "返回"),
        ]
    }
}

fn toolbar_rects(width: c_int, locked: bool) -> Vec<(RECT, u32, &'static str)> {
    let btns = toolbar_buttons(SETTINGS_PAGE.load(Ordering::SeqCst), locked);
    let n = btns.len() as i32;
    let total = n * TB_BTN_W + (n - 1) * TB_GAP;
    let x0 = ((width - total) / 2).max(4);
    let y = (TB_STRIP_H - TB_BTN_H) / 2; // 垂直居中于顶部工具条透明区（框外）
    btns
        .iter()
        .enumerate()
        .map(|(i, (action, label))| {
            let x = x0 + i as i32 * (TB_BTN_W + TB_GAP);
            (
                RECT {
                    left: x,
                    top: y,
                    right: x + TB_BTN_W,
                    bottom: y + TB_BTN_H,
                },
                *action,
                *label,
            )
        })
        .collect()
}

fn wide(s: &str) -> Vec<u16> {
    s.encode_utf16().chain(std::iter::once(0)).collect()
}

/// 悬浮窗诊断日志：`%TEMP%\音乐_float.log`。
/// 只在关键事件（建窗 / 开始拖动 / 结束拖动 / 收到关闭 / 吞掉 panic）写，
/// 不做逐消息落盘——拖动时每秒几十条消息，写盘会拖慢消息循环。
fn log_line(s: &str) {
    use std::io::Write;
    let ms = std::time::SystemTime::now()
        .duration_since(std::time::UNIX_EPOCH)
        .map(|d| d.as_millis())
        .unwrap_or(0);
    let path = std::env::temp_dir().join("音乐_float.log");
    if let Ok(mut f) = std::fs::OpenOptions::new()
        .create(true)
        .append(true)
        .open(path)
    {
        let _ = writeln!(f, "{}\t{}", ms, s);
    }
}

/// 按字重档位生成“手工加粗”偏移点阵：档位 w 在 x/y 各方向加粗约 w 像素。
/// 同色多点重绘、硬边纯色叠加——无描边、无彩边（每个像素仍是实色或抠像底）。
fn bold_offsets(weight: c_int) -> Vec<(c_int, c_int)> {
    let w = weight.clamp(0, 4);
    let half = w / 2;
    let mut v = Vec::with_capacity(((w + 1) * (w + 1)) as usize);
    for dy in 0..=w {
        for dx in 0..=w {
            v.push((dx - half, dy - half));
        }
    }
    v
}

/// 没描边：纯色文字（SPlayer 式），不做任何描边/投影。
unsafe fn draw_text_outline(
    hdc: HDC,
    text: *mut u16,
    n: c_int,
    rc: &mut RECT,
    fmt: u32,
    fill: u32,
    _outline: u32,
) {
    SetTextColor(hdc, fill);
    DrawTextW(hdc, text, n, rc, fmt);
}

// ---------------------------------------------------------------- layered render

/// 创建 32 位顶向下 DIB（BGRA、每像素 4 字节）。返回 (内存DC, 位图, 原选入对象, 像素指针)。
unsafe fn create_dib32(hdc: HDC, w: c_int, h: c_int) -> (HDC, HBITMAP, HGDIOBJ, *mut u8) {
    let mem = CreateCompatibleDC(hdc);
    let bi = BITMAPINFO {
        bmi_header: BITMAPINFOHEADER {
            bi_size: std::mem::size_of::<BITMAPINFOHEADER>() as u32,
            bi_width: w,
            bi_height: -h, // top-down：行序与像素遍历一致
            bi_planes: 1,
            bi_bit_count: 32,
            bi_compression: 0,
            bi_size_image: (w as u32) * (h as u32) * 4,
            bi_x_pels_per_meter: 0,
            bi_y_pels_per_meter: 0,
            bi_clr_used: 0,
            bi_clr_important: 0,
        },
        bmi_colors: [0u32; 1],
    };
    let mut bits: *mut c_void = std::ptr::null_mut();
    let bmp = CreateDIBSection(mem, &bi, 0, &mut bits, std::ptr::null_mut(), 0);
    let old = SelectObject(mem, bmp);
    (mem, bmp, old, bits as *mut u8)
}

/// 把整窗内容画到 hdc（无背景，基底为透明黑）。white=true 时所有元素纯白绘制，
/// 作 alpha 蒙版用（亮度=覆盖度）；false 时按真色绘制（黑底上即「颜色×覆盖度」=预乘色）。
/// 两遍的布局、字体、裁剪、粗细偏移完全一致，保证颜色与 alpha 逐像素对齐。
unsafe fn draw_scene(hdc: HDC, rc: &RECT, white: bool, cfg: &Config, texts: &Texts, prog: f32) {
    let col = |c: u32| if white { rgb(255, 255, 255) } else { c };
    // 歌词卡片只占窗口下部；顶部 TB_STRIP_H 留白给工具条（框外）。
    let card_top = TB_STRIP_H;
    // 悬浮歌词不要背景（用户要求删掉底）：纯透明 + 无描边文字 + 逐字卡拉OK上色。
    SetBkMode(hdc, TRANSPARENT);

    let face = wide(system_font_face());

    // style: 0 single line, 1 double line, 2 big / bold
    let show_sub = cfg.show_sub != 0 && cfg.style != 0;
    let base = cfg.font_size.max(12);
    let main_px = if cfg.style == 2 {
        base * 130 / 100
    } else {
        base * 115 / 100
    };
    let sub_px = (base * 62 / 100).max(11);

    // 灰度抗锯齿（4）让字边平滑（逐像素透明下没有品红彩边问题）。
    // 字重仍由「粗细」档位的 faux-bold 多点偏移控制：weight 固定 400，
    // 保证粗细手感只跟档位走、不与合成加粗叠加。
    let font_main = CreateFontW(
        -main_px,
        0,
        0,
        0,
        400,
        0,
        0,
        0,
        DEFAULT_CHARSET,
        0,
        0,
        ANTIALIASED_QUALITY,
        0,
        face.as_ptr(),
    );
    let font_sub = CreateFontW(
        -sub_px,
        0,
        0,
        0,
        400,
        0,
        0,
        0,
        DEFAULT_CHARSET,
        0,
        0,
        ANTIALIASED_QUALITY,
        0,
        face.as_ptr(),
    );

    let fmt = DT_CENTER | DT_SINGLELINE | DT_VCENTER | DT_END_ELLIPSIS;

    let mut main_text: Vec<u16> = wide(&texts.main);
    let mut sub_text: Vec<u16> = wide(&texts.sub);

    // main line occupies the upper 62% when a sub line shows, else centred.
    let card_bot = rc.bottom;
    let (main_top, main_bot, sub_top, sub_bot) = if show_sub {
        (
            card_top + 6,
            card_top + (card_bot - card_top) * 60 / 100,
            card_top + (card_bot - card_top) * 56 / 100,
            card_bot - 6,
        )
    } else {
        (card_top + 4, card_bot - 4, 0, 0)
    };

    let rc_main = RECT {
        left: rc.left + 18,
        top: main_top,
        right: rc.right - 18,
        bottom: main_bot,
    };

    let old_font = SelectObject(hdc, font_main);

    // measure main text width for the karaoke clip
    let mut sz = SIZE { cx: 0, cy: 0 };
    let n = main_text.len() as c_int - 1;
    GetTextExtentPoint32W(hdc, main_text.as_ptr(), n, &mut sz);
    let text_x = rc_main.left + ((rc_main.right - rc_main.left) - sz.cx) / 2;

    // 拖拽热区：本窗是逐像素透明窗，系统的鼠标命中测试按 alpha 判定——
    // 只有 alpha>0 的像素才收得到消息。此前只有字形笔画本身可点，
    // 字缝一笔点空就漏到下层窗口（实测 704×86 的卡片里只有约 40×52 的字形区可点），
    // 而没有歌词时整窗完全不可抓。这里在蒙版里给「歌词文字 + 少量留白」涂一层
    // alpha≈4 的近黑（肉眼不可见），整行歌词都能抓；无歌词时给一个居中抓手。
    if white {
        let pad_x = 6;
        let pad_y = 4;
        let (zl, zr) = if sz.cx > 0 {
            (
                (text_x - pad_x).max(rc.left + 4),
                (text_x + sz.cx + pad_x).min(rc.right - 4),
            )
        } else {
            let cx = (rc.left + rc.right) / 2;
            (
                (cx - 120).max(rc.left + 4),
                (cx + 120).min(rc.right - 4),
            )
        };
        let (zt, zb) = if sz.cx > 0 {
            (
                (main_top - pad_y).max(card_top),
                (if show_sub { sub_bot + pad_y } else { main_bot + pad_y }).min(card_bot),
            )
        } else {
            let cy = (card_top + card_bot) / 2;
            (
                (cy - 22).max(card_top),
                (cy + 22).min(card_bot),
            )
        };
        if zr > zl && zb > zt {
            let zone = RECT {
                left: zl,
                top: zt,
                right: zr,
                bottom: zb,
            };
            let ghost = CreateSolidBrush(rgb(4, 4, 4));
            FillRect(hdc, &zone, ghost);
            DeleteObject(ghost);
        }
    }

    // SPlayer 式纯色卡拉OK：已唱/未唱分区绘制、互不叠加，纯填充、无描边、无投影。
    let base_fill = cfg.base_color;
    let sung = if prog > 0.0 && sz.cx > 0 {
        (sz.cx as f32 * prog) as c_int
    } else {
        0
    };
    // faux-bold：按「粗细」档位同色多点偏移重绘加粗；两遍布局完全一致。
    let bold_main = bold_offsets(cfg.weight);
    let bold_sub = bold_offsets((cfg.weight - 1).max(0));
    for &(dx, dy) in bold_main.iter() {
        let mut r = rc_main;
        r.left += dx; r.right += dx; r.top += dy; r.bottom += dy;
        // 唱到的部分（已唱）：莫奈取色高亮
        if sung > 0 {
            let saved = SaveDC(hdc);
            IntersectClipRect(hdc, text_x, main_top, text_x + sung, main_bot);
            SetTextColor(hdc, col(cfg.hi_color));
            DrawTextW(hdc, main_text.as_mut_ptr(), n, &mut r, fmt);
            RestoreDC(hdc, saved);
        }
        // 未唱部分：干净纯色
        if sung < sz.cx {
            let saved = SaveDC(hdc);
            IntersectClipRect(hdc, text_x + sung, main_top, text_x + sz.cx, main_bot);
            SetTextColor(hdc, col(base_fill));
            DrawTextW(hdc, main_text.as_mut_ptr(), n, &mut r, fmt);
            RestoreDC(hdc, saved);
        }
    }

    if show_sub {
        let rc_sub = RECT {
            left: rc.left + 18,
            top: sub_top,
            right: rc.right - 18,
            bottom: sub_bot,
        };
        SelectObject(hdc, font_sub);
        SetBkMode(hdc, TRANSPARENT);
        SetTextColor(hdc, col(cfg.sub_color));
        for &(dx, dy) in bold_sub.iter() {
            let mut r = rc_sub;
            r.left += dx; r.right += dx; r.top += dy; r.bottom += dy;
            DrawTextW(hdc, sub_text.as_mut_ptr(), sub_text.len() as c_int - 1, &mut r, fmt);
        }
    }

    // Hover toolbar (SPlayer-style settings) drawn on top while hovered.
    if HOVERED.load(Ordering::SeqCst) != 0 {
        let tb_face = wide(system_font_face());
        let font_tb = CreateFontW(
            -15,
            0,
            0,
            0,
            FW_SEMIBOLD,
            0,
            0,
            0,
            DEFAULT_CHARSET,
            0,
            0,
            ANTIALIASED_QUALITY,
            0,
            tb_face.as_ptr(),
        );
        let old_tb = SelectObject(hdc, font_tb);
        for (r, action, label) in toolbar_rects(rc.right - rc.left, cfg.locked != 0) {
            let active_lock = action == ACT_LOCK && cfg.locked != 0;
            let bg = CreateSolidBrush(col(if active_lock {
                rgb(90, 72, 132)
            } else {
                rgb(42, 38, 54)
            }));
            let pen = CreatePen(0, 1, col(if active_lock {
                rgb(178, 154, 232)
            } else {
                rgb(92, 86, 112)
            }));
            let op = SelectObject(hdc, pen);
            let ob = SelectObject(hdc, bg);
            RoundRect(hdc, r.left, r.top, r.right, r.bottom, 8, 8);
            SelectObject(hdc, ob);
            SelectObject(hdc, op);
            DeleteObject(pen);
            DeleteObject(bg);
            let mut w = wide(label);
            let mut tr = RECT {
                left: r.left,
                top: r.top,
                right: r.right,
                bottom: r.bottom,
            };
            SetBkMode(hdc, TRANSPARENT);
            SetTextColor(hdc, col(rgb(226, 222, 236)));
            DrawTextW(
                hdc,
                w.as_mut_ptr(),
                w.len() as c_int - 1,
                &mut tr,
                DT_CENTER | DT_SINGLELINE | DT_VCENTER,
            );
        }
        SelectObject(hdc, old_tb);
        DeleteObject(font_tb);
    }

    SelectObject(hdc, old_font);
    DeleteObject(font_main);
    DeleteObject(font_sub);
}

/// 逐像素透明合成并上屏（UpdateLayeredWindow）：真色 + 白蒙版各画一遍，
/// alpha=蒙版亮度、RGB=黑底真色（已预乘），全局透明度走 SourceConstantAlpha。
/// 边缘灰度抗锯齿 → 平滑无锯齿；无抠像 → 绝无彩边。
unsafe fn render_layered(hwnd: HWND) {
    let cfg = CONFIG.lock().map(|c| *c).unwrap_or(Config {
        font_size: 22,
        opacity: 100,
        show_sub: 1,
        on_top: 1,
        style: 1,
        weight: 2,
        base_color: rgb(85, 85, 95),
        hi_color: rgb(245, 243, 250),
        sub_color: rgb(142, 142, 152),
        locked: 0,
    });
    let texts = TEXTS.lock().map(|t| (*t).clone()).unwrap_or(Texts {
        main: String::new(),
        sub: String::new(),
    });
    let prog = f32::from_bits(PROGRESS.load(Ordering::SeqCst)).clamp(0.0, 1.0);

    let mut wr = RECT {
        left: 0,
        top: 0,
        right: 0,
        bottom: 0,
    };
    if GetWindowRect(hwnd, &mut wr) == 0 {
        return;
    }
    let w = wr.right - wr.left;
    let h = wr.bottom - wr.top;
    if w <= 0 || h <= 0 {
        return;
    }
    let screen_dc = GetDC(hwnd);
    if screen_dc.is_null() {
        return;
    }
    let (color_dc, color_bmp, color_old, color_bits) = create_dib32(screen_dc, w, h);
    let (mask_dc, mask_bmp, mask_old, mask_bits) = create_dib32(screen_dc, w, h);
    if color_bits.is_null() || mask_bits.is_null() {
        if !color_bits.is_null() {
            SelectObject(color_dc, color_old);
            DeleteObject(color_bmp);
            DeleteDC(color_dc);
        }
        if !mask_bits.is_null() {
            SelectObject(mask_dc, mask_old);
            DeleteObject(mask_bmp);
            DeleteDC(mask_dc);
        }
        ReleaseDC(hwnd, screen_dc);
        return;
    }
    let nbytes = (w as usize) * (h as usize) * 4;
    std::ptr::write_bytes(color_bits, 0, nbytes);
    std::ptr::write_bytes(mask_bits, 0, nbytes);

    let rc = RECT {
        left: 0,
        top: 0,
        right: w,
        bottom: h,
    };
    draw_scene(color_dc, &rc, false, &cfg, &texts, prog);
    draw_scene(mask_dc, &rc, true, &cfg, &texts, prog);

    // alpha = 白蒙版亮度（覆盖度）× 全局透明度百分比；真色在黑底上已等于「颜色×覆盖度」= 预乘色。
    // 透明度在这里并入逐像素 alpha（而不是走 SourceConstantAlpha）：
    // 否则拖拽热区那层 alpha≈4 的「幽灵像素」在低透明度下会被再次乘积压成 0，
    // 热区随透明度一起消失，窗口又变得抓不住。任何画过的像素至少保留 alpha=1。
    // op 是百分比（10..100），不是 0..255：100% 时必须逐像素等于蒙版值。
    let op = cfg.opacity.clamp(10, 100) as u32;
    let px = (w as usize) * (h as usize);
    for i in 0..px {
        let o = i * 4;
        let b = *mask_bits.add(o);
        let g = *mask_bits.add(o + 1);
        let r = *mask_bits.add(o + 2);
        let m = b.max(g).max(r) as u32;
        let mut a = (m * op + 50) / 100;
        if m > 0 && a == 0 {
            a = 1;
        }
        *color_bits.add(o + 3) = a as u8;
    }

    let dst = POINT { x: wr.left, y: wr.top };
    let sz = SIZE { cx: w, cy: h };
    let src = POINT { x: 0, y: 0 };
    let bf = BLENDFUNCTION {
        blend_op: AC_SRC_OVER,
        blend_flags: 0,
        source_constant_alpha: 255,
        alpha_format: AC_SRC_ALPHA,
    };
    UpdateLayeredWindow(
        hwnd,
        screen_dc,
        &dst,
        &sz,
        color_dc,
        &src,
        0,
        &bf,
        ULW_ALPHA,
    );

    SelectObject(color_dc, color_old);
    DeleteObject(color_bmp);
    DeleteDC(color_dc);
    SelectObject(mask_dc, mask_old);
    DeleteObject(mask_bmp);
    DeleteDC(mask_dc);
    ReleaseDC(hwnd, screen_dc);
}

// ---------------------------------------------------------------- window proc

/// Keep the window fully inside the monitor work area and snap it to the edges.
unsafe fn clamp_to_work_area(hwnd: HWND, wp: &mut WINDOWPOS) {
    let mon = MonitorFromWindow(hwnd, MONITOR_DEFAULTTONEAREST);
    let mut mi = MONITORINFO {
        cb_size: std::mem::size_of::<MONITORINFO>() as u32,
        rc_monitor: RECT {
            left: 0,
            top: 0,
            right: 0,
            bottom: 0,
        },
        rc_work: RECT {
            left: 0,
            top: 0,
            right: 0,
            bottom: 0,
        },
        dw_flags: 0,
    };
    let ok = GetMonitorInfoW(mon, &mut mi);
    let work = if ok != 0 {
        mi.rc_work
    } else {
        RECT {
            left: 0,
            top: 0,
            right: GetSystemMetrics(0),
            bottom: GetSystemMetrics(1),
        }
    };

    // SWP_NOSIZE（手动拖动传 0,0）时 wp.cx/cy 可能是 0，须用真实窗口尺寸兜底，
    // 否则 w/h=0 会让贴边/居中吸附与边框限制全部失效（窗口能拖出屏幕）。
    let (w, h) = if wp.cx > 0 && wp.cy > 0 {
        (wp.cx, wp.cy)
    } else {
        let mut wr = RECT { left: 0, top: 0, right: 0, bottom: 0 };
        GetWindowRect(hwnd, &mut wr);
        ((wr.right - wr.left).max(1), (wr.bottom - wr.top).max(1))
    };
    let mut x = wp.x;
    let mut y = wp.y;

    // Snap to the nearest edge when close.
    if (x - work.left).abs() <= SNAP_PX {
        x = work.left;
    }
    if ((work.right - w) - x).abs() <= SNAP_PX {
        x = work.right - w;
    }
    if (y - work.top).abs() <= SNAP_PX {
        y = work.top;
    }
    if ((work.bottom - h) - y).abs() <= SNAP_PX {
        y = work.bottom - h;
    }

    // PPT 对齐参考线式居中吸附：靠近屏幕水平/垂直中线即吸到正中。
    let work_cx = (work.left + work.right) / 2;
    if ((x + w / 2) - work_cx).abs() <= CENTER_SNAP_PX {
        x = work_cx - w / 2;
    }
    let work_cy = (work.top + work.bottom) / 2;
    if ((y + h / 2) - work_cy).abs() <= CENTER_SNAP_PX {
        y = work_cy - h / 2;
    }

    // Clamp so the whole bar stays visible within the work area.
    if x < work.left {
        x = work.left;
    }
    if y < work.top {
        y = work.top;
    }
    if x > work.right - w {
        x = (work.right - w).max(work.left);
    }
    if y > work.bottom - h {
        y = (work.bottom - h).max(work.top);
    }

    wp.x = x;
    wp.y = y;
}

unsafe extern "system" fn wnd_proc(hwnd: HWND, msg: u32, wParam: WPARAM, lParam: LPARAM) -> LRESULT {
    // Rust 的 panic 穿过 extern "system" 边界会直接 abort 整个进程（在用户眼里
    // 就是「拖一下歌词，播放器没了」）。这里兜住：panic 只丢这一条消息并记日志，
    // 进程与音频线程继续活着。
    match std::panic::catch_unwind(std::panic::AssertUnwindSafe(|| {
        unsafe { wnd_dispatch(hwnd, msg, wParam, lParam) }
    })) {
        Ok(v) => v,
        Err(_) => {
            log_line(&format!("PANIC suppressed msg=0x{:04X}", msg));
            0
        }
    }
}

unsafe fn wnd_dispatch(hwnd: HWND, msg: u32, wParam: WPARAM, lParam: LPARAM) -> LRESULT {
    match msg {
        WM_ERASEBKGND => 1,
        // Whole window is draggable (caption) except the hover-toolbar buttons.
        WM_NCHITTEST => {
            // 整窗按「客户区」处理（HTCLIENT）：悬停统一走普通 WM_MOUSEMOVE、干净追踪；
            // 拖动改为在 WM_LBUTTONDOWN 非按钮区手动发起（见下）。
            // 锁定歌词后：歌词主体返回 HTTRANSPARENT 让鼠标穿透到下方窗口，
            // 仅悬停工具条按钮区域保持 HTCLIENT，这样锁定时仍能从工具条点「解锁」。
            let locked = CONFIG.lock().map(|c| c.locked != 0).unwrap_or(false);
            if locked && HOVERED.load(Ordering::SeqCst) != 0 {
                let sx = (lParam & 0xFFFF) as i16 as c_int;
                let sy = ((lParam >> 16) & 0xFFFF) as i16 as c_int;
                let mut wr = RECT { left: 0, top: 0, right: 0, bottom: 0 };
                GetWindowRect(hwnd, &mut wr);
                let cx = sx - wr.left;
                let cy = sy - wr.top;
                for (r, _, _) in toolbar_rects(wr.right - wr.left, true) {
                    if cx >= r.left && cx <= r.right && cy >= r.top && cy <= r.bottom {
                        return HTCLIENT;
                    }
                }
            }
            if locked {
                return HTTRANSPARENT;
            }
            HTCLIENT
        }
        // 悬停进入：客户区（工具条按钮）与非客户区（歌词主体 = HTCAPTION）都要点亮工具条。
        WM_MOUSEMOVE | WM_NCMOUSEMOVE => {
            // 拖动中：按「总位移」绝对定位；吸附在 WM_WINDOWPOSCHANGING 处理且能随时脱开。
            if DRAGGING.load(Ordering::SeqCst) != 0 {
                let mut cpt = POINT { x: 0, y: 0 };
                GetCursorPos(&mut cpt);
                let nx = DRAG_WX.load(Ordering::SeqCst)
                    + (cpt.x as isize - DRAG_CX.load(Ordering::SeqCst));
                let ny = DRAG_WY.load(Ordering::SeqCst)
                    + (cpt.y as isize - DRAG_CY.load(Ordering::SeqCst));
                SetWindowPos(
                    hwnd,
                    HWND_TOPMOST as HWND,
                    nx as c_int,
                    ny as c_int,
                    0,
                    0,
                    SWP_NOSIZE | SWP_NOZORDER | SWP_NOACTIVATE,
                );
            }
            let was = HOVERED.swap(1, Ordering::SeqCst);
            if was == 0 {
                InvalidateRect(hwnd, std::ptr::null(), 0);
            }
            // 每次移动都重新武装 leave 追踪（one-shot），确保真正离开窗口时能收到 leave。
            let mut tme = TRACKMOUSEEVENT {
                cb_size: std::mem::size_of::<TRACKMOUSEEVENT>() as u32,
                flags: TME_LEAVE,
                hwnd_track: hwnd,
                hover_time: 0,
            };
            TrackMouseEvent(&mut tme);
            0
        }
        WM_LBUTTONUP => {
            if DRAGGING.swap(0, Ordering::SeqCst) != 0 {
                ReleaseCapture();
                log_line("drag end");
            }
            0
        }
        // 悬停显隐交给 WM_TIMER 轮询统一裁决（避免虚假 leave 导致闪烁/误藏），
        // 这里不再改动 HOVERED。
        WM_MOUSELEAVE | WM_NCMOUSELEAVE => 0,
        // 悬停轮询：按光标是否真在窗口内（含顶部工具条透明区）稳定控制显隐，
        // 彻底解决「鼠标一到设置选项就消失 / 设置一直显示」的触发范围问题。
        WM_TIMER => {
            if wParam == TIMER_HOVER as WPARAM {
                let mut cpt = POINT { x: 0, y: 0 };
                GetCursorPos(&mut cpt);
                let mut wr = RECT { left: 0, top: 0, right: 0, bottom: 0 };
                GetWindowRect(hwnd, &mut wr);
                let inside = cpt.x >= wr.left
                    && cpt.x < wr.right
                    && cpt.y >= wr.top
                    && cpt.y < wr.bottom;
                let want: u32 = if inside { 1 } else { 0 };
                let was = HOVERED.swap(want, Ordering::SeqCst);
                if was != want {
                    InvalidateRect(hwnd, std::ptr::null(), 0);
                }
            }
            0
        }
        WM_LBUTTONDOWN => {
            let x = (lParam & 0xFFFF) as i16 as c_int;
            let y = ((lParam >> 16) & 0xFFFF) as i16 as c_int;
            let mut rc = RECT { left: 0, top: 0, right: 0, bottom: 0 };
            GetClientRect(hwnd, &mut rc);
            let mut hit_btn = false;
            let locked_now = CONFIG.lock().map(|c| c.locked != 0).unwrap_or(false);
            if HOVERED.load(Ordering::SeqCst) != 0 {
                for (r, action, _) in toolbar_rects(rc.right - rc.left, locked_now) {
                    if x >= r.left && x <= r.right && y >= r.top && y <= r.bottom {
                        let mut apply = true;
                        if let Ok(mut c) = CONFIG.lock() {
                            match action {
                                ACT_FONT_MINUS => c.font_size = (c.font_size - 2).clamp(12, 72),
                                ACT_FONT_PLUS => c.font_size = (c.font_size + 2).clamp(12, 72),
                                ACT_STYLE => c.style = (c.style + 1) % 3,
                                ACT_TRANS => c.show_sub = if c.show_sub != 0 { 0 } else { 1 },
                                ACT_OP_MINUS => c.opacity = (c.opacity - 10).clamp(10, 100),
                                ACT_OP_PLUS => c.opacity = (c.opacity + 10).clamp(10, 100),
                                ACT_ONTOP => c.on_top = if c.on_top != 0 { 0 } else { 1 },
                                ACT_W_MINUS => c.weight = (c.weight - 1).clamp(0, 4),
                                ACT_W_PLUS => c.weight = (c.weight + 1).clamp(0, 4),
                                ACT_LOCK => {
                                    c.locked = if c.locked != 0 { 0 } else { 1 };
                                    if c.locked != 0 {
                                        DRAGGING.store(0, Ordering::SeqCst);
                                    }
                                    log_line(&format!("lock={}", c.locked));
                                }
                                ACT_SETTINGS => {
                                    SETTINGS_PAGE.store(1, Ordering::SeqCst);
                                    apply = false;
                                }
                                ACT_BACK => {
                                    SETTINGS_PAGE.store(0, Ordering::SeqCst);
                                    apply = false;
                                }
                                _ => {}
                            }
                        }
                        if apply {
                            // re-apply opacity + topmost + repaint
                            PostMessageW(hwnd, WM_APP_STYLE, 0, 0);
                        } else {
                            InvalidateRect(hwnd, std::ptr::null(), 0);
                        }
                        hit_btn = true;
                        break;
                    }
                }
            }
            if !hit_btn && !locked_now {
                // 非按钮区：开始手动拖动。按「鼠标总位移」绝对定位（而非增量），
                // 这样吸附只在靠近中线时吸一下、一拖开就脱开，绝不会卡死在中心。
                let mut cpt = POINT { x: 0, y: 0 };
                GetCursorPos(&mut cpt);
                let mut wr = RECT { left: 0, top: 0, right: 0, bottom: 0 };
                GetWindowRect(hwnd, &mut wr);
                DRAG_CX.store(cpt.x as isize, Ordering::SeqCst);
                DRAG_CY.store(cpt.y as isize, Ordering::SeqCst);
                DRAG_WX.store(wr.left as isize, Ordering::SeqCst);
                DRAG_WY.store(wr.top as isize, Ordering::SeqCst);
                DRAGGING.store(1, Ordering::SeqCst);
                SetCapture(hwnd);
                log_line(&format!("drag start at {},{}", wr.left, wr.top));
            }
            0
        }
        // Region limit (SPlayer-style): keep the bar inside the work area and
        // snap it to the screen edges as it is dragged.
        WM_WINDOWPOSCHANGING => {
            let wp = lParam as *mut WINDOWPOS;
            if !wp.is_null() {
                if ((*wp).flags & SWP_NOMOVE) != 0 {
                    // 位置应保持不变的 SetWindowPos（如改样式 WM_APP_STYLE）：
                    // 强制回真实坐标，否则传入的 (0,0) 会被吸附逻辑甩到左上角（老 bug 复发）。
                    let mut wr = RECT { left: 0, top: 0, right: 0, bottom: 0 };
                    GetWindowRect(hwnd, &mut wr);
                    (*wp).x = wr.left;
                    (*wp).y = wr.top;
                    if (*wp).cx <= 0 {
                        (*wp).cx = wr.right - wr.left;
                    }
                    if (*wp).cy <= 0 {
                        (*wp).cy = wr.bottom - wr.top;
                    }
                } else {
                    clamp_to_work_area(hwnd, &mut *wp);
                }
            }
            DefWindowProcW(hwnd, msg, wParam, lParam)
        }
        WM_APP_REPAINT => {
            InvalidateRect(hwnd, std::ptr::null(), 0);
            0
        }
        WM_APP_STYLE => {
            // 透明度在 render_layered 里经 SourceConstantAlpha 应用；
            // 这里只维持置顶层级 + 触发重绘。
            let cfg = CONFIG.lock().map(|c| *c).ok();
            if let Some(c) = cfg {
                let after = if c.on_top != 0 {
                    HWND_TOPMOST as HWND
                } else {
                    HWND_NOTOPMOST as HWND
                };
                SetWindowPos(hwnd, after, 0, 0, 0, 0, SWP_NOSIZE | SWP_NOMOVE | SWP_NOACTIVATE);
            }
            InvalidateRect(hwnd, std::ptr::null(), 0);
            0
        }
        WM_PAINT => {
            // 层窗内容完全由 UpdateLayeredWindow 呈现（render_layered 双通道合成）；
            // WM_PAINT 只作为统一「重绘」入口。
            let mut ps: PAINTSTRUCT = std::mem::zeroed();
            BeginPaint(hwnd, &mut ps);
            render_layered(hwnd);
            EndPaint(hwnd, &ps);
            0
        }
        WM_DESTROY => {
            // 拖动到一半被关闭时，全局拖动状态与鼠标捕获必须一起清掉：
            // 否则下次开窗会带着「已按下」的状态，鼠标一动新窗口就跟着跳。
            if DRAGGING.swap(0, Ordering::SeqCst) != 0 {
                ReleaseCapture();
            }
            HOVERED.store(0, Ordering::SeqCst);
            SETTINGS_PAGE.store(0, Ordering::SeqCst);
            HWND_CELL.store(0, Ordering::SeqCst);
            log_line("window destroyed");
            PostQuitMessage(0);
            0
        }
        _ => DefWindowProcW(hwnd, msg, wParam, lParam),
    }
}

// ---------------------------------------------------------------- thread entry

unsafe fn run_window(x: c_int, y: c_int, w: c_int, h: c_int) {
    let inst = GetModuleHandleW(std::ptr::null());
    let class_name = wide("MusicFloatLyric");
    let wc = WNDCLASSEXW {
        cbSize: std::mem::size_of::<WNDCLASSEXW>() as u32,
        style: 0,
        lpfnWndProc: Some(wnd_proc),
        cbClsExtra: 0,
        cbWndExtra: 0,
        hInstance: inst,
        hIcon: std::ptr::null_mut(),
        hCursor: LoadCursorW(std::ptr::null_mut(), 32512 as *const u16),
        hbrBackground: std::ptr::null_mut(),
        lpszMenuName: std::ptr::null(),
        lpszClassName: class_name.as_ptr(),
        hIconSm: std::ptr::null_mut(),
    };
    RegisterClassExW(&wc);

    // 新窗口从干净状态开始：上一次关闭若发生在拖动中途，全局拖动位会残留，
    // 新窗一收到鼠标移动就会「自己跟着跑」。
    DRAGGING.store(0, Ordering::SeqCst);
    HOVERED.store(0, Ordering::SeqCst);

    let title = wide("音乐 歌词");
    let mut px = x;
    let mut py = y;
    if px < 0 {
        let sw = GetSystemMetrics(0);
        px = (sw - w) / 2;
    }
    if py < 0 {
        py = 48;
    }
    // 顶部预留工具条透明区（框外），窗口比歌词卡高 TB_STRIP_H；卡片对齐到 py。
    let win_y = py - TB_STRIP_H;

    let ex = if CONFIG.lock().map(|c| c.on_top != 0).unwrap_or(true) {
        WS_EX_TOPMOST | WS_EX_TOOLWINDOW | WS_EX_LAYERED
    } else {
        WS_EX_TOOLWINDOW | WS_EX_LAYERED
    };

    let hwnd = CreateWindowExW(
        ex,
        class_name.as_ptr(),
        title.as_ptr(),
        WS_POPUP,
        px,
        win_y,
        w,
        h + TB_STRIP_H,
        std::ptr::null_mut(),
        std::ptr::null_mut(),
        inst,
        std::ptr::null_mut(),
    );
    if hwnd.is_null() {
        return;
    }
    // 走一次带坐标的 SetWindowPos：让 WM_WINDOWPOSCHANGING 的贴边/工作区夹取
    // 对初始位置同样生效（恢复的旧位置可能已越出当前屏幕），并置顶。
    SetWindowPos(
        hwnd,
        HWND_TOPMOST as HWND,
        px,
        win_y,
        0,
        0,
        SWP_NOSIZE | SWP_NOACTIVATE,
    );
    ShowWindow(hwnd, SW_SHOW);
    UpdateWindow(hwnd);
    // 悬停轮询定时器：每 120ms 核实光标是否真在窗口内，稳定控制工具条显隐，
    // 不再依赖易失真的 WM_MOUSELEAVE（解决「一到设置就消失 / 一直显示」）。
    SetTimer(hwnd, TIMER_HOVER, 120, std::ptr::null_mut());
    HWND_CELL.store(hwnd as isize, Ordering::SeqCst);
    log_line(&format!(
        "window created hwnd={} {}x{} at {},{}",
        hwnd as isize,
        w,
        h + TB_STRIP_H,
        px,
        win_y
    ));

    let mut msg: MSG = std::mem::zeroed();
    while GetMessageW(&mut msg, std::ptr::null_mut(), 0, 0) > 0 {
        TranslateMessage(&msg);
        DispatchMessageW(&msg);
    }
}

// ---------------------------------------------------------------- FFI exports

/// Create the floating lyric window. Negative x/y = centered horizontally, near top.
/// Returns 0 ok; -2 create timeout.
#[no_mangle]
pub extern "C" fn float_lyric_start(x: c_int, y: c_int, w: c_int, h: c_int) -> c_int {
    if HWND_CELL.load(Ordering::SeqCst) != 0 {
        return 0;
    }
    std::thread::spawn(move || unsafe {
        run_window(x, y, w, h);
    });
    for _ in 0..100 {
        if HWND_CELL.load(Ordering::SeqCst) != 0 {
            return 0;
        }
        std::thread::sleep(std::time::Duration::from_millis(10));
    }
    -2
}

/// Update lyric text (UTF-8, NUL-terminated). main=current line, sub=translation.
#[no_mangle]
pub extern "C" fn float_lyric_update(main: *const c_char, sub: *const c_char) -> c_int {
    float_lyric_update_ex(main, sub, 0.0)
}

/// Update lyric text plus a karaoke progress in 0..1 for the main line.
#[no_mangle]
pub extern "C" fn float_lyric_update_ex(
    main: *const c_char,
    sub: *const c_char,
    progress: f32,
) -> c_int {
    unsafe {
        let m = if main.is_null() {
            String::new()
        } else {
            std::ffi::CStr::from_ptr(main)
                .to_string_lossy()
                .into_owned()
        };
        let s = if sub.is_null() {
            String::new()
        } else {
            std::ffi::CStr::from_ptr(sub)
                .to_string_lossy()
                .into_owned()
        };
        if let Ok(mut t) = TEXTS.lock() {
            t.main = m;
            t.sub = s;
        }
    }
    PROGRESS.store(progress.clamp(0.0, 1.0).to_bits(), Ordering::SeqCst);
    let hwnd = HWND_CELL.load(Ordering::SeqCst);
    if hwnd != 0 {
        unsafe {
            PostMessageW(hwnd as HWND, WM_APP_REPAINT, 0, 0);
        }
    }
    0
}

// —— 系统当前字体解析：悬浮歌词与 Flutter App 歌词共用同一个「系统字体」 ——
// 优先级：FontSubstitutes（一键换系统字体工具的常见写法）→ 系统 UI 度量里的
// 界面字体（NONCLIENTMETRICS）→ 兜底微软雅黑 UI。并给出对应字体文件路径，
// 供 Flutter 端直接装进引擎字体族（规避 DirectWrite 按族名找不到替换字体的问题）。

#[repr(C)]
struct LOGFONTW {
    lf_height: i32,
    lf_width: i32,
    lf_escapement: i32,
    lf_orientation: i32,
    lf_weight: i32,
    lf_italic: u8,
    lf_underline: u8,
    lf_strike_out: u8,
    lf_char_set: u8,
    lf_out_precision: u8,
    lf_clip_precision: u8,
    lf_quality: u8,
    lf_pitch_and_family: u8,
    lf_face_name: [u16; 32],
}

#[repr(C)]
struct NONCLIENTMETRICS {
    cb_size: u32,
    border: i32,
    scroll_w: i32,
    scroll_h: i32,
    caption_w: i32,
    caption_h: i32,
    caption_font: LOGFONTW,
    sm_caption_font: LOGFONTW,
    menu_font: LOGFONTW,
    status_font: LOGFONTW,
    message_font: LOGFONTW,
    padded_border: i32,
}

const HKEY_CURRENT_USER: isize = 0x8000_0001u32 as isize;
const HKEY_LOCAL_MACHINE: isize = 0x8000_0002u32 as isize;
const RRF_RT_REG_SZ_EXPAND: u32 = 0x2 | 0x4; // REG_SZ | REG_EXPAND_SZ
const SPI_GETNONCLIENTMETRICS: u32 = 0x0029;

fn read_reg_sz(hkey: isize, sub: &str, val: &str) -> Option<String> {
    unsafe {
        let mut buf = [0u16; 512];
        let mut cb = (buf.len() * 2) as u32;
        let mut ty: u32 = 0;
        let s = wide(sub);
        let v = wide(val);
        let rc = RegGetValueW(
            hkey,
            s.as_ptr(),
            v.as_ptr(),
            RRF_RT_REG_SZ_EXPAND,
            &mut ty,
            buf.as_mut_ptr() as *mut c_void,
            &mut cb,
        );
        if rc != 0 {
            return None;
        }
        let end = buf.iter().position(|&c| c == 0).unwrap_or(buf.len());
        let out = String::from_utf16_lossy(&buf[..end]).trim().to_string();
        if out.is_empty() {
            None
        } else {
            Some(out)
        }
    }
}

/// 解析（字体族名, 字体文件完整路径）。
fn resolve_system_font() -> (String, Option<String>) {
    let sub_key = r"SOFTWARE\Microsoft\Windows NT\CurrentVersion\FontSubstitutes";
    for name in ["Microsoft YaHei UI", "Microsoft YaHei", "Segoe UI"] {
        for hive in [HKEY_CURRENT_USER, HKEY_LOCAL_MACHINE] {
            if let Some(v) = read_reg_sz(hive, sub_key, name) {
                if !v.eq_ignore_ascii_case(name) {
                    let file = resolve_font_file(&v);
                    return (v, file);
                }
            }
        }
    }
    unsafe {
        let mut ncm: NONCLIENTMETRICS = std::mem::zeroed();
        ncm.cb_size = std::mem::size_of::<NONCLIENTMETRICS>() as u32;
        if SystemParametersInfoW(
            SPI_GETNONCLIENTMETRICS,
            ncm.cb_size,
            &mut ncm as *mut _ as *mut c_void,
            0,
        ) != 0
        {
            let fnm = &ncm.message_font.lf_face_name;
            let end = fnm.iter().position(|&c| c == 0).unwrap_or(32);
            let f = String::from_utf16_lossy(&fnm[..end]).trim().to_string();
            if !f.is_empty() {
                let file = resolve_font_file(&f);
                return (f, file);
            }
        }
    }
    let f = "Microsoft YaHei UI".to_string();
    let file = resolve_font_file(&f);
    (f, file)
}

/// 字体族名 → 系统字体目录里的字体文件（HKLM/HKCU 的 Fonts 注册表值）。
/// 通用匹配：枚举 Fonts 键全部值名，按 " & " 拆分逐一比对——覆盖
/// "Microsoft YaHei & Microsoft YaHei UI (TrueType)" 这类合并命名。
fn resolve_font_file(face: &str) -> Option<String> {
    let key = r"SOFTWARE\Microsoft\Windows NT\CurrentVersion\Fonts";
    for hive in [HKEY_LOCAL_MACHINE, HKEY_CURRENT_USER] {
        if let Some(f) = enum_font_file(hive, key, face) {
            let p = std::path::Path::new(&f);
            let full = if p.is_absolute() {
                f.clone()
            } else {
                match std::env::var("windir") {
                    Ok(w) => format!(r"{}\Fonts\{}", w, f),
                    Err(_) => continue,
                }
            };
            if std::path::Path::new(&full).exists() {
                return Some(full);
            }
        }
    }
    None
}

fn enum_font_file(hkey: isize, sub: &str, face: &str) -> Option<String> {
    unsafe {
        let sk = wide(sub);
        let mut hk: isize = 0;
        if RegOpenKeyExW(hkey, sk.as_ptr(), 0, 0x20019 /* KEY_READ */, &mut hk) != 0 {
            return None;
        }
        let mut found = None;
        let mut i: u32 = 0;
        loop {
            let mut name = [0u16; 256];
            let mut name_len = name.len() as u32;
            let mut data = [0u16; 512];
            let mut data_len = (data.len() * 2) as u32;
            let mut ty: u32 = 0;
            let rc = RegEnumValueW(
                hk,
                i,
                name.as_mut_ptr(),
                &mut name_len,
                std::ptr::null_mut(),
                &mut ty,
                data.as_mut_ptr() as *mut u8,
                &mut data_len,
            );
            if rc != 0 {
                break;
            }
            i += 1;
            if ty != 1 && ty != 2 {
                continue; // 仅 REG_SZ / REG_EXPAND_SZ
            }
            let vname = String::from_utf16_lossy(&name[..name_len as usize]);
            let base = vname.split(" (").next().unwrap_or("");
            if base.split(" & ").any(|p| p.trim().eq_ignore_ascii_case(face)) {
                let n = (data_len as usize / 2).min(data.len());
                let raw = String::from_utf16_lossy(&data[..n]);
                let val = raw.trim_matches('\0').trim().to_string();
                if !val.is_empty() {
                    found = Some(expand_env(&val));
                    break;
                }
            }
        }
        RegCloseKey(hk);
        found
    }
}

fn expand_env(s: &str) -> String {
    unsafe {
        let src = wide(s);
        let mut dst = [0u16; 512];
        let n = ExpandEnvironmentStringsW(src.as_ptr(), dst.as_mut_ptr(), dst.len() as u32);
        if n == 0 || n as usize > dst.len() {
            return s.to_string();
        }
        String::from_utf16_lossy(&dst[..(n as usize - 1)])
    }
}

fn system_font() -> &'static (String, Option<String>) {
    static F: std::sync::OnceLock<(String, Option<String>)> = std::sync::OnceLock::new();
    F.get_or_init(resolve_system_font)
}

fn system_font_face() -> &'static str {
    &system_font().0
}

fn copy_utf8(s: &str, buf: *mut u8, cap: usize) -> usize {
    if buf.is_null() || cap == 0 {
        return 0;
    }
    let bytes = s.as_bytes();
    let n = bytes.len().min(cap - 1);
    unsafe {
        std::ptr::copy_nonoverlapping(bytes.as_ptr(), buf, n);
        *buf.add(n) = 0;
    }
    n
}

/// 系统当前字体族名（UTF-8 写入 buf，返回字节数；0=失败）。App 端与悬浮窗同源。
#[no_mangle]
pub extern "C" fn win_system_font_face(buf: *mut u8, cap: usize) -> usize {
    copy_utf8(system_font_face(), buf, cap)
}

/// 系统当前字体文件完整路径（UTF-8 写入 buf，返回字节数；0=未知）。
#[no_mangle]
pub extern "C" fn win_system_font_file(buf: *mut u8, cap: usize) -> usize {
    match &system_font().1 {
        Some(p) => copy_utf8(p, buf, cap),
        None => 0,
    }
}

/// Configure the window. style: 0 single, 1 double (main+translation), 2 big.
/// opacity is 0..100; show_sub / on_top / locked are 0/1; weight is 0..4 (faux-bold 档位).
#[no_mangle]
pub extern "C" fn float_lyric_set_config(
    font_size: c_int,
    opacity: c_int,
    show_sub: c_int,
    on_top: c_int,
    style: c_int,
    weight: c_int,
    locked: c_int,
) -> c_int {
    if let Ok(mut c) = CONFIG.lock() {
        c.font_size = font_size.clamp(10, 120);
        c.opacity = opacity.clamp(10, 100);
        c.show_sub = if show_sub != 0 { 1 } else { 0 };
        c.on_top = if on_top != 0 { 1 } else { 0 };
        c.style = style.clamp(0, 2);
        c.weight = weight.clamp(0, 4);
        c.locked = if locked != 0 { 1 } else { 0 };
        if c.locked != 0 {
            DRAGGING.store(0, Ordering::SeqCst);
        }
    }
    let hwnd = HWND_CELL.load(Ordering::SeqCst);
    if hwnd != 0 {
        unsafe {
            PostMessageW(hwnd as HWND, WM_APP_STYLE, 0, 0);
        }
    }
    0
}

/// 同步歌词配色（与播放页歌词一致）：base=未唱、hi=已唱高亮、sub=译文。COLORREF 0x00BBGGRR。
#[no_mangle]
pub extern "C" fn float_lyric_set_colors(base: u32, hi: u32, sub: u32) -> c_int {
    if let Ok(mut c) = CONFIG.lock() {
        c.base_color = base;
        c.hi_color = hi;
        c.sub_color = sub;
    }
    let hwnd = HWND_CELL.load(Ordering::SeqCst);
    if hwnd != 0 {
        unsafe {
            PostMessageW(hwnd as HWND, WM_APP_REPAINT, 0, 0);
        }
    }
    0
}

/// Read back the current config (供 Flutter 轮询持久化，含工具条在原生侧改掉的值)。
/// 各 out 指针可为 null；x/y 为歌词卡片左上角屏幕坐标（与 float_lyric_set_pos 语义一致）。
/// 返回 1 = 窗口存活（x/y 有效），0 = 窗口未开（仅配置有效）。
#[no_mangle]
pub extern "C" fn float_lyric_get_config(
    font_size: *mut c_int,
    opacity: *mut c_int,
    show_sub: *mut c_int,
    on_top: *mut c_int,
    style: *mut c_int,
    weight: *mut c_int,
    locked: *mut c_int,
    x: *mut c_int,
    y: *mut c_int,
) -> c_int {
    unsafe {
        if let Ok(c) = CONFIG.lock() {
            if !font_size.is_null() { *font_size = c.font_size; }
            if !opacity.is_null() { *opacity = c.opacity; }
            if !show_sub.is_null() { *show_sub = c.show_sub; }
            if !on_top.is_null() { *on_top = c.on_top; }
            if !style.is_null() { *style = c.style; }
            if !weight.is_null() { *weight = c.weight; }
            if !locked.is_null() { *locked = c.locked; }
        }
        let hwnd = HWND_CELL.load(Ordering::SeqCst) as HWND;
        if hwnd.is_null() { return 0; }
        let mut wr = RECT { left: 0, top: 0, right: 0, bottom: 0 };
        if GetWindowRect(hwnd, &mut wr) != 0 {
            if !x.is_null() { *x = wr.left; }
            if !y.is_null() { *y = wr.top + TB_STRIP_H; }
        }
    }
    1
}

/// Move the window.
#[no_mangle]
pub extern "C" fn float_lyric_set_pos(x: c_int, y: c_int) -> c_int {
    let hwnd = HWND_CELL.load(Ordering::SeqCst);
    if hwnd == 0 {
        return -1;
    }
    unsafe {
        SetWindowPos(
            hwnd as HWND,
            HWND_TOPMOST as HWND,
            x,
            y - TB_STRIP_H,
            0,
            0,
            SWP_NOSIZE | SWP_NOACTIVATE,
        );
    }
    0
}

/// Close the floating lyric window.
#[no_mangle]
pub extern "C" fn float_lyric_stop() -> c_int {
    let hwnd = HWND_CELL.load(Ordering::SeqCst);
    if hwnd == 0 {
        return 0;
    }
    log_line("stop requested");
    unsafe {
        PostMessageW(hwnd as HWND, WM_CLOSE, 0, 0);
    }
    0
}

/// Whether the window is open.
#[no_mangle]
pub extern "C" fn float_lyric_alive() -> c_int {
    if HWND_CELL.load(Ordering::SeqCst) != 0 {
        1
    } else {
        0
    }
}
