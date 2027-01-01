//! Windows SMTC（System Media Transport Controls）媒体会话注册。
//! 让系统 / 第三方美化工具把本播放器识别为"正在播放的媒体应用"，
//! 显示歌名、歌手、封面与播放状态，并响应媒体键。
//!
//! 诊断日志：%LOCALAPPDATA%\音乐\logs\smtc.log（绝对路径 + 时间戳 + HRESULT）。
//! 以前写相对路径 smtc_diag.log 会随 CWD 漂移、无时间戳，跨会话取证丢线。

#![cfg(windows)]

use std::ffi::CStr;
use std::os::raw::c_char;
use std::path::PathBuf;
use std::sync::atomic::{AtomicBool, AtomicI32, AtomicIsize, Ordering};
use std::sync::Once;

use windows::core::{factory, Interface, HSTRING};
use windows::Foundation::{TimeSpan, Uri};
use windows::Media::{
    MediaPlaybackStatus, MediaPlaybackType, SystemMediaTransportControls,
    SystemMediaTransportControlsButton, SystemMediaTransportControlsButtonPressedEventArgs,
    SystemMediaTransportControlsTimelineProperties,
};
use windows::Storage::Streams::{
    DataWriter, InMemoryRandomAccessStream, IOutputStream, IRandomAccessStream,
    RandomAccessStreamReference,
};
use windows::Win32::Foundation::HWND;
use windows::Win32::System::WinRT::ISystemMediaTransportControlsInterop;

static HWND_WIN: AtomicIsize = AtomicIsize::new(0);
static COM_INIT: Once = Once::new();
/// 会话是否已成功启用过（幂等标记）。
/// 历史缺陷：main.dart 在窗口就绪前会以 300ms 间隔重试 smtc_init 6 次，
/// 而原实现每次都对会话 SetPlaybackStatus(Stopped)，若重试跨过起播时刻，
/// 就会把 smtc_update 设好的 Playing 反复打回 Stopped → 媒体卡显示"未播放"。
static SMTC_READY: std::sync::atomic::AtomicBool = std::sync::atomic::AtomicBool::new(false);

/// 系统媒体键 / 媒体浮层按钮 → Dart 的动作队列（单槽，取走即清）。
/// 动作编码：1 切换播放暂停 2 播放 3 暂停 4 下一首 5 上一首 6 停止
/// 7 快进 8 快退。0 表示无待处理动作。
/// 用轮询而不是原生回调 Dart：避免在 COM 回调线程里碰 Dart isolate。
static PENDING: AtomicI32 = AtomicI32::new(0);
/// ButtonPressed 是否已挂接（幂等，重复 smtc_init 不得重复注册）。
static EVT_HOOKED: AtomicBool = AtomicBool::new(false);
/// 最近一次上报的 HRESULT（0 表示成功），供诊断页显示。
static LAST_HR: AtomicI32 = AtomicI32::new(0);
static OK_COUNT: AtomicI32 = AtomicI32::new(0);
static FAIL_COUNT: AtomicI32 = AtomicI32::new(0);
/// 媒体键事件计数（证明系统真的把按键送到了本会话）。
static BTN_COUNT: AtomicI32 = AtomicI32::new(0);

pub(crate) fn push_action(a: i32) {
    if a != 0 {
        PENDING.store(a, Ordering::SeqCst);
        crate::shell::notify_shell_event();
    }
}

/// 仅查看待处理动作，不清除；供事件等待线程判断唤醒原因。
pub(crate) fn pending_action() -> i32 {
    PENDING.load(Ordering::SeqCst)
}

fn note_hr(ok: bool, code: i32) {
    LAST_HR.store(code, Ordering::SeqCst);
    if ok {
        OK_COUNT.fetch_add(1, Ordering::SeqCst);
    } else {
        FAIL_COUNT.fetch_add(1, Ordering::SeqCst);
    }
}

const COINIT_MULTITHREADED: u32 = 0x0;
const WND_CLASS: &str = "FLUTTER_RUNNER_WIN32_WINDOW";

// ---------- 原生 API（user32 / kernel32 / ole32） ----------
#[link(name = "user32")]
extern "system" {
    fn EnumWindows(
        lpEnumFunc: extern "system" fn(isize, isize) -> i32,
        lParam: isize,
    ) -> i32;
    fn GetWindowThreadProcessId(hWnd: isize, lpdwProcessId: *mut u32) -> u32;
    fn GetClassNameW(hWnd: isize, lpClassName: *mut u16, nMaxCount: i32) -> i32;
    fn IsWindow(hWnd: isize) -> i32;
}

#[link(name = "kernel32")]
extern "system" {
    fn GetLocalTime(lpSystemTime: *mut SystemTime);
}

#[link(name = "ole32")]
extern "system" {
    fn CoInitializeEx(pvReserved: *mut core::ffi::c_void, dwCoInit: u32) -> i32;
}

#[repr(C)]
#[derive(Default)]
struct SystemTime {
    year: u16,
    month: u16,
    day_of_week: u16,
    day: u16,
    hour: u16,
    minute: u16,
    second: u16,
    milliseconds: u16,
}

/// 确保当前线程 COM/WinRT 已初始化（WinRT 激活依赖它）。
/// 已初始化（S_FALSE）或模式不同（RPC_E_CHANGED_MODE）都无妨，忽略返回值。
fn ensure_com() {
    COM_INIT.call_once(|| unsafe {
        CoInitializeEx(std::ptr::null_mut(), COINIT_MULTITHREADED);
    });
}

// ---------- 诊断日志（绝对路径 + 时间戳） ----------
fn log_path() -> PathBuf {
    if let Ok(base) = std::env::var("LOCALAPPDATA") {
        let dir = PathBuf::from(base).join("音乐").join("logs");
        let _ = std::fs::create_dir_all(&dir);
        return dir.join("smtc.log");
    }
    PathBuf::from("smtc_diag.log") // 兜底：极少数拿不到 LOCALAPPDATA
}

fn dump_log(msg: &str) {
    use std::io::Write;
    let mut st = SystemTime::default();
    unsafe { GetLocalTime(&mut st) };
    let line = format!(
        "[{:04}-{:02}-{:02} {:02}:{:02}:{:02}.{:03}] {}\n",
        st.year, st.month, st.day, st.hour, st.minute, st.second, st.milliseconds, msg
    );
    if let Ok(mut f) = std::fs::OpenOptions::new()
        .create(true)
        .append(true)
        .open(log_path())
    {
        let _ = f.write_all(line.as_bytes());
    }
}

fn hr(e: &windows::core::Error) -> String {
    format!("hr=0x{:08X}", e.code().0 as u32)
}

/// 供其它模块（shell）复用同一份诊断日志：%LOCALAPPDATA%\音乐\logs\smtc.log。
pub(crate) fn diag_log(msg: &str) {
    dump_log(msg);
}

// ---------- 主窗口查找（按 PID 过滤，根治 E_ACCESSDENIED） ----------
struct FindCtx {
    pid: u32,
    hwnd: isize,
}

extern "system" fn enum_proc(hwnd: isize, lparam: isize) -> i32 {
    let ctx = unsafe { &mut *(lparam as *mut FindCtx) };
    let mut pid: u32 = 0;
    unsafe { GetWindowThreadProcessId(hwnd, &mut pid) };
    if pid != ctx.pid {
        return 1; // 不是本进程的窗口：跳过（FindWindowW 会误命中其他 Flutter 程序）
    }
    let mut buf = [0u16; 64];
    let n = unsafe { GetClassNameW(hwnd, buf.as_mut_ptr(), buf.len() as i32) };
    if n > 0 {
        let name = String::from_utf16_lossy(&buf[..n as usize]);
        if name == WND_CLASS {
            ctx.hwnd = hwnd;
            return 0; // 找到，停止枚举
        }
    }
    1
}

/// 找到**本进程**的 Flutter 主窗。
/// 历史根因：原实现用 FindWindowW 按类名全系统查找，会命中其他 Flutter
/// 程序的同名类窗口，GetForWindow 对他进程窗口返回 E_ACCESSDENIED(0x80070005)，
/// 且错误句柄被永久缓存，后续所有元数据上报被静默丢弃 → 系统媒体卡只剩占位符。
fn find_main_hwnd() -> HWND {
    let cached = HWND_WIN.load(Ordering::SeqCst);
    if cached != 0 {
        // 缓存句柄必须仍属于本进程且窗口还活着（窗口重建后句柄失效）。
        let mut pid: u32 = 0;
        unsafe { GetWindowThreadProcessId(cached, &mut pid) };
        if pid == std::process::id() && unsafe { IsWindow(cached) } != 0 {
            return HWND(cached as *mut _);
        }
        HWND_WIN.store(0, Ordering::SeqCst);
        dump_log("find_main_hwnd: 缓存句柄失效（非本进程或窗口已销毁），重新查找");
    }
    let mut ctx = FindCtx {
        pid: std::process::id(),
        hwnd: 0,
    };
    unsafe { EnumWindows(enum_proc, &mut ctx as *mut FindCtx as isize) };
    if ctx.hwnd != 0 {
        HWND_WIN.store(ctx.hwnd, Ordering::SeqCst);
    }
    HWND(ctx.hwnd as *mut _)
}

fn try_get_smtc() -> windows::core::Result<SystemMediaTransportControls> {
    ensure_com();
    let hwnd = find_main_hwnd();
    if hwnd.0.is_null() {
        return Err(windows::core::Error::new(
            windows::core::HRESULT(0x80070057u32 as i32),
            "smtc: no window handle",
        ));
    }
    let interop: ISystemMediaTransportControlsInterop =
        factory::<SystemMediaTransportControls, ISystemMediaTransportControlsInterop>()?;
    let smtc: SystemMediaTransportControls = unsafe { interop.GetForWindow(hwnd)? };
    // 每次获取都确保会话被启用：smtc_init 在主窗创建前调用会失败，
    // 若只在那里启用，会话永远处于禁用态，系统媒体控件不显示本应用。
    let _ = smtc.SetIsEnabled(true);
    Ok(smtc)
}

fn get_smtc() -> windows::core::Result<SystemMediaTransportControls> {
    match try_get_smtc() {
        Ok(s) => Ok(s),
        Err(_) => {
            // 句柄缓存可能已坏：清掉重找一次（窗口重建 / 上次缓存到错误窗口）。
            HWND_WIN.store(0, Ordering::SeqCst);
            try_get_smtc()
        }
    }
}

fn cstr<'a>(p: *const c_char) -> &'a str {
    if p.is_null() {
        return "";
    }
    unsafe { CStr::from_ptr(p) }.to_str().unwrap_or("")
}

fn ts(ms: i64) -> TimeSpan {
    TimeSpan {
        Duration: ms.max(0) * 10000, // 100ns 单位
    }
}

/// 挂接「系统媒体键 / 媒体浮层按钮」事件。
/// Windows 会把硬件媒体键（键盘上的播放/暂停、上一首、下一首）投递给当前
/// 活跃的 SMTC 会话 —— 这是全局媒体键唯一正确、且与系统浮层一致的路径；
/// 用 RegisterHotKey 抢 VK_MEDIA_* 会被系统拒绝或与 SMTC 双触发，故不采用。
fn hook_buttons(smtc: &SystemMediaTransportControls) {
    if EVT_HOOKED.swap(true, Ordering::SeqCst) {
        return;
    }
    use windows::Foundation::TypedEventHandler;
    let handler = TypedEventHandler::<
        SystemMediaTransportControls,
        SystemMediaTransportControlsButtonPressedEventArgs,
    >::new(
        |_sender: &Option<SystemMediaTransportControls>,
         args: &Option<SystemMediaTransportControlsButtonPressedEventArgs>| {
            if let Some(a) = args.as_ref() {
                if let Ok(b) = a.Button() {
                    let act = match b {
                        SystemMediaTransportControlsButton::Play => 2,
                        SystemMediaTransportControlsButton::Pause => 3,
                        SystemMediaTransportControlsButton::Stop => 6,
                        SystemMediaTransportControlsButton::Next => 4,
                        SystemMediaTransportControlsButton::Previous => 5,
                        SystemMediaTransportControlsButton::FastForward => 7,
                        SystemMediaTransportControlsButton::Rewind => 8,
                        _ => 0,
                    };
                    BTN_COUNT.fetch_add(1, Ordering::SeqCst);
                    dump_log(&format!("smtc: ButtonPressed {:?} -> action={}", b, act));
                    push_action(act);
                }
            }
            Ok(())
        },
    );
    match smtc.ButtonPressed(&handler) {
        Ok(tok) => dump_log(&format!(
            "smtc: ButtonPressed hooked (token={})",
            tok.Value
        )),
        Err(e) => {
            // 挂接失败必须放开标记，下一次 smtc_init 才有机会重试。
            EVT_HOOKED.store(false, Ordering::SeqCst);
            dump_log(&format!("smtc: ButtonPressed hook FAILED {}", hr(&e)));
        }
    }
}

/// 取走一个待处理的媒体键动作（0 = 无）。由 Dart 侧定时轮询。
#[no_mangle]
pub extern "C" fn smtc_take_action() -> i32 {
    PENDING.swap(0, Ordering::SeqCst)
}

/// 诊断快照：写入 5 个 i32 —— [会话就绪, 最近 HRESULT, 成功次数, 失败次数, 媒体键次数]。
#[no_mangle]
pub extern "C" fn smtc_diag(out: *mut i32) -> i32 {
    if out.is_null() {
        return -1;
    }
    let vals = [
        if SMTC_READY.load(Ordering::SeqCst) { 1 } else { 0 },
        LAST_HR.load(Ordering::SeqCst),
        OK_COUNT.load(Ordering::SeqCst),
        FAIL_COUNT.load(Ordering::SeqCst),
        BTN_COUNT.load(Ordering::SeqCst),
    ];
    for (i, v) in vals.iter().enumerate() {
        unsafe { *out.add(i) = *v };
    }
    0
}

/// 当前会话绑定的主窗口句柄（0 = 尚未绑定），供诊断页显示。
#[no_mangle]
pub extern "C" fn smtc_diag_hwnd() -> isize {
    HWND_WIN.load(Ordering::SeqCst)
}

/// 诊断日志文件的绝对路径（写入 Dart 分配的 UTF-8 缓冲），返回写入字节数。
#[no_mangle]
pub extern "C" fn smtc_log_path(buf: *mut u8, cap: usize) -> i32 {
    if buf.is_null() || cap == 0 {
        return -1;
    }
    let p = log_path();
    let s = p.to_string_lossy().to_string();
    let b = s.as_bytes();
    let n = b.len().min(cap - 1);
    unsafe {
        std::ptr::copy_nonoverlapping(b.as_ptr(), buf, n);
        *buf.add(n) = 0;
    }
    n as i32
}

/// 记录主窗口句柄（SMTC 与之关联）并启用媒体会话。返回 0 成功，-1 未就绪。
/// 传入 hwnd 时校验必须属于本进程（他进程句柄会导致 GetForWindow 拒绝）。
#[no_mangle]
pub extern "C" fn smtc_init(hwnd: isize) -> i32 {
    if hwnd != 0 {
        let mut pid: u32 = 0;
        unsafe { GetWindowThreadProcessId(hwnd, &mut pid) };
        if pid == std::process::id() {
            HWND_WIN.store(hwnd, Ordering::SeqCst);
        } else {
            dump_log(&format!(
                "smtc_init: 传入 hwnd 非本进程窗口（pid={pid}），改用进程内查找"
            ));
        }
    }
    match get_smtc() {
        Ok(smtc) => {
            let _ = smtc.SetIsEnabled(true);
            let _ = smtc.SetIsPlayEnabled(true);
            let _ = smtc.SetIsPauseEnabled(true);
            let _ = smtc.SetIsNextEnabled(true);
            let _ = smtc.SetIsPreviousEnabled(true);
            // 挂接媒体键 / 媒体浮层按钮（幂等，只挂一次）。
            hook_buttons(&smtc);
            // 只有首次启用才把状态置 Stopped；重复调用必须保持既有播放状态，
            // 否则启动重试会覆盖已上报的 Playing/Paused。
            let first = !SMTC_READY.swap(true, Ordering::SeqCst);
            if first {
                let _ = smtc.SetPlaybackStatus(MediaPlaybackStatus::Stopped);
            }
            dump_log(if first {
                "smtc_init: OK (first enable)"
            } else {
                "smtc_init: OK (already enabled, state kept)"
            });
            0
        }
        Err(e) => {
            dump_log(&format!("smtc_init: FAILED {} '{}'", hr(&e), e.message()));
            -1
        }
    }
}

/// 上报曲目元数据（歌名 / 歌手 / 专辑 / 时长毫秒 / 封面 URL）。
#[no_mangle]
pub extern "C" fn smtc_update(
    title: *const c_char,
    artist: *const c_char,
    album: *const c_char,
    duration_ms: i64,
    cover_url: *const c_char,
) -> i32 {
    let smtc = match get_smtc() {
        Ok(s) => s,
        Err(e) => {
            dump_log(&format!("smtc_update: get_smtc FAILED {}", hr(&e)));
            return -1;
        }
    };
    if let Ok(updater) = smtc.DisplayUpdater() {
        let _ = updater.SetType(MediaPlaybackType::Music);
        if let Ok(music) = updater.MusicProperties() {
            let _ = music.SetTitle(&HSTRING::from(cstr(title)));
            let _ = music.SetArtist(&HSTRING::from(cstr(artist)));
            let _ = music.SetAlbumTitle(&HSTRING::from(cstr(album)));
        }
        // 封面缩略图：让系统媒体卡显示专辑封面（否则只显示通用音符）。
        // 注意：CreateFromUri 不带 Referer，网易云 CDN 会拒绝 → 缩略图拉不到，
        // 故封面改由 smtc_set_thumb 用「字节流」设置（Dart 取好字节传进来）。
        let cover = cstr(cover_url);
        if !cover.is_empty() {
            if let Ok(uri) = Uri::CreateUri(&HSTRING::from(cover)) {
                if let Ok(thumb) = RandomAccessStreamReference::CreateFromUri(&uri) {
                    let _ = updater.SetThumbnail(&thumb);
                }
            }
        }
        let up = updater.Update();
        dump_log(&format!(
            "smtc_update: title='{}' artist='{}' update_ok={}",
            cstr(title),
            cstr(artist),
            up.is_ok()
        ));
        if let Err(e) = up {
            dump_log(&format!("smtc_update: Update() FAILED {}", hr(&e)));
            note_hr(false, e.code().0);
            return -1;
        }
        note_hr(true, 0);
    }
    // 元数据就绪后把状态置为播放，强制系统媒体卡刷新并显示歌名/封面。
    let _ = smtc.SetPlaybackStatus(MediaPlaybackStatus::Playing);
    if duration_ms > 0 {
        if let Ok(tl) = SystemMediaTransportControlsTimelineProperties::new() {
            let _ = tl.SetStartTime(ts(0));
            let _ = tl.SetEndTime(ts(duration_ms));
            let _ = tl.SetPosition(ts(0));
            let _ = smtc.UpdateTimelineProperties(&tl);
        }
    }
    0
}

/// 用「字节流」设置封面缩略图（绕过网易云 CDN Referer 防盗链，CreateFromUri 拉不到）。
/// `data`/`len` 为封面图片字节（Dart 侧带 Referer 取好传入）。返回 0 成功。
#[no_mangle]
pub extern "C" fn smtc_set_thumb(data: *const u8, len: usize) -> i32 {
    if data.is_null() || len == 0 {
        return -1;
    }
    let smtc = match get_smtc() {
        Ok(s) => s,
        Err(e) => {
            dump_log(&format!("smtc_set_thumb: get_smtc FAILED {}", hr(&e)));
            return -1;
        }
    };
    let Ok(updater) = smtc.DisplayUpdater() else {
        dump_log("smtc_set_thumb: DisplayUpdater FAILED");
        return -1;
    };
    let slice = unsafe { std::slice::from_raw_parts(data, len) };
    match build_thumb(slice) {
        Ok((stream, thumb)) => {
            let set_ok = updater.SetThumbnail(&thumb).is_ok();
            let up = updater.Update();
            // 回读 DisplayUpdater.Thumbnail：确认系统媒体会话里真的挂上了缩略图
            // （仅日志能证明调用成功，不代表外壳一定展示；供验收覆盖封面链路）。
            let has_thumb = updater.Thumbnail().is_ok();
            dump_log(&format!(
                "smtc_set_thumb: bytes={} set_ok={} has_thumb={} update_ok={}",
                len,
                set_ok,
                has_thumb,
                up.is_ok()
            ));
            drop(stream); // 保持流活到 SetThumbnail 之后
            if up.is_ok() {
                0
            } else {
                -1
            }
        }
        Err(e) => {
            dump_log(&format!("smtc_set_thumb: build FAILED {}", hr(&e)));
            -1
        }
    }
}

fn build_thumb(
    slice: &[u8],
) -> windows::core::Result<(InMemoryRandomAccessStream, RandomAccessStreamReference)> {
    let stream = InMemoryRandomAccessStream::new()?;
    let ostream: IOutputStream = stream.cast()?;
    let writer = DataWriter::CreateDataWriter(&ostream)?;
    writer.WriteBytes(slice)?;
    writer.StoreAsync()?.get()?; // 阻塞写入（MTA 线程，安全）
    writer.DetachStream()?;
    let rstream: IRandomAccessStream = stream.cast()?;
    rstream.Seek(0)?; // 读指针归零，确保缩略图从头读
    let thumb = RandomAccessStreamReference::CreateFromStream(&rstream)?;
    Ok((stream, thumb))
}

/// 上报播放状态：1=播放，0=暂停，其它=停止。
#[no_mangle]
pub extern "C" fn smtc_status(state: i32) -> i32 {
    let smtc = match get_smtc() {
        Ok(s) => s,
        Err(e) => {
            dump_log(&format!("smtc_status: get_smtc FAILED {}", hr(&e)));
            return -1;
        }
    };
    let st = match state {
        1 => MediaPlaybackStatus::Playing,
        0 => MediaPlaybackStatus::Paused,
        _ => MediaPlaybackStatus::Stopped,
    };
    let _ = smtc.SetPlaybackStatus(st);
    0
}

/// 上报播放进度（当前位置 / 总时长，均为毫秒）。
#[no_mangle]
pub extern "C" fn smtc_position(pos_ms: i64, duration_ms: i64) -> i32 {
    let Ok(smtc) = get_smtc() else {
        return -1;
    };
    if let Ok(tl) = SystemMediaTransportControlsTimelineProperties::new() {
        let _ = tl.SetStartTime(ts(0));
        let _ = tl.SetEndTime(ts(duration_ms));
        let _ = tl.SetPosition(ts(pos_ms));
        let _ = smtc.UpdateTimelineProperties(&tl);
    }
    0
}

/// 停止媒体会话（退出时调用）。
#[no_mangle]
pub extern "C" fn smtc_shutdown() -> i32 {
    if let Ok(smtc) = get_smtc() {
        let _ = smtc.SetPlaybackStatus(MediaPlaybackStatus::Stopped);
        let _ = smtc.SetIsEnabled(false);
    }
    HWND_WIN.store(0, Ordering::SeqCst);
    SMTC_READY.store(false, Ordering::SeqCst);
    dump_log("smtc_shutdown: session closed");
    0
}

