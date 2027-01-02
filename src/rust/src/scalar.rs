//! 高频轻量标量 C ABI：无 JSON、无全局 MusicCore 锁、无快照。
//! 业务规则仍在 Rust 唯一实现，Dart 仅读取计算结果。

use std::ffi::CStr;
use std::os::raw::c_char;
use std::sync::atomic::{AtomicBool, AtomicI64, Ordering};

#[no_mangle]
pub extern "C" fn music_scalar_lyric_can_extrapolate(playing: i32, ready: i32) -> i32 {
    (playing != 0 && ready != 0) as i32
}

#[no_mangle]
pub extern "C" fn music_scalar_lyric_keep_anchor(
    was_playing: i32,
    prev_ready: i32,
    playing: i32,
    ready: i32,
) -> i32 {
    let was_can = was_playing != 0 && prev_ready != 0;
    let now_can = playing != 0 && ready != 0;
    (was_can && now_can) as i32
}

#[no_mangle]
pub extern "C" fn music_scalar_lyric_anchor(pos_ms: i64) -> i64 {
    pos_ms.max(0)
}

/// out[0]=anchorMs, out[1]=hasFreshAnchor, out[2]=canContinue
#[no_mangle]
pub extern "C" fn music_scalar_lyric_on_state(
    was_playing: i32, prev_ready: i32, playing: i32, ready: i32,
    anchor_ms: i64, last_raw_ms: i64, has_fresh: i32, out: *mut i64,
) -> i32 {
    let was_can = was_playing != 0 && prev_ready != 0;
    let now_can = playing != 0 && ready != 0;
    let last_raw = last_raw_ms.max(0);
    let keep = was_can && now_can;
    let anchor = if keep { anchor_ms } else { last_raw };
    let fresh = keep && has_fresh != 0;
    if !out.is_null() {
        unsafe {
            *out = anchor;
            *out.add(1) = fresh as i64;
            *out.add(2) = (keep && has_fresh != 0) as i64;
        }
    }
    (keep && has_fresh != 0) as i32
}

#[no_mangle]
pub extern "C" fn music_scalar_lyric_estimate(
    anchor_ms: i64,
    last_raw_ms: i64,
    has_fresh: i32,
    elapsed_ms: i64,
    rate: f64,
    has_duration: i32,
    duration_ms: i64,
) -> i64 {
    let last_raw = last_raw_ms.max(0);
    if has_fresh == 0 {
        return last_raw;
    }
    let anchor = anchor_ms.max(0);
    let elapsed = elapsed_ms.max(0).min(400);
    let r = if !rate.is_finite() || rate <= 0.0 { 1.0 } else { rate };
    let scaled = (elapsed as f64 * r).round() as i64;
    let mut ms = (anchor + scaled).max(0);
    if has_duration != 0 && duration_ms > 0 && ms > duration_ms {
        ms = duration_ms;
    }
    ms
}

#[no_mangle]
pub extern "C" fn music_scalar_fade_progress(elapsed_ms: i64, duration_ms: i64) -> f64 {
    if duration_ms <= 0 {
        1.0
    } else if elapsed_ms <= 0 {
        0.0
    } else if elapsed_ms >= duration_ms {
        1.0
    } else {
        elapsed_ms as f64 / duration_ms as f64
    }
}

#[no_mangle]
pub extern "C" fn music_scalar_fade_tick_ms(elapsed_ms: i64, duration_ms: i64, frame_ms: i64) -> i64 {
    let frame = frame_ms.max(1);
    if duration_ms <= 0 || elapsed_ms >= duration_ms {
        0
    } else {
        let remain = duration_ms - elapsed_ms.max(0);
        remain.min(frame)
    }
}

fn unit(v: f64, fallback: f64) -> f64 {
    if v.is_nan() { fallback } else { v.clamp(0.0, 1.0) }
}

#[no_mangle]
pub extern "C" fn music_scalar_fade_gain(from: f64, to: f64, progress: f64, curve: i32) -> f64 {
    let f = unit(from, 0.0);
    let t = unit(to, 0.0);
    let pr = unit(progress, 0.0);
    let shaped = if curve == 2 { pr } else { pr * pr * (3.0 - 2.0 * pr) };
    if curve == 0 {
        (f * f * (1.0 - shaped) + t * t * shaped).sqrt()
    } else {
        f + (t - f) * shaped
    }
}

#[no_mangle]
pub extern "C" fn music_scalar_crossfade_outgoing(progress: f64) -> f64 {
    let pr = unit(progress, 0.0);
    if pr <= 0.0 { 1.0 } else if pr >= 1.0 { 0.0 } else { unit((pr * std::f64::consts::PI / 2.0).cos(), 0.0) }
}

#[no_mangle]
pub extern "C" fn music_scalar_crossfade_incoming(progress: f64) -> f64 {
    let pr = unit(progress, 0.0);
    if pr <= 0.0 { 0.0 } else if pr >= 1.0 { 1.0 } else { unit((pr * std::f64::consts::PI / 2.0).sin(), 0.0) }
}

#[no_mangle]
pub extern "C" fn music_scalar_normalize_volume(raw: f64) -> f64 {
    if raw.is_finite() {
        let c = raw.clamp(0.0, 1.0);
        (c * 20.0).round() / 20.0
    } else {
        1.0
    }
}

#[no_mangle]
pub extern "C" fn music_scalar_volume_level(raw: f64, muted: i32) -> i32 {
    let v = music_scalar_normalize_volume(raw);
    if muted != 0 || v <= 0.0 { return 0; }
    let pct = (v * 100.0).round() as i64;
    if pct <= 33 { 1 } else if pct <= 66 { 2 } else { 3 }
}

#[no_mangle]
pub extern "C" fn music_scalar_is_default_volume(raw: f64, muted: i32) -> i32 {
    (muted == 0 && music_scalar_normalize_volume(raw) == 1.0) as i32
}

#[no_mangle]
pub extern "C" fn music_scalar_normalize_speed(raw: f64) -> f64 {
    if raw.is_finite() && raw > 0.0 {
        let c = raw.clamp(0.5, 2.0);
        (c * 100.0).round() / 100.0
    } else {
        1.0
    }
}

#[no_mangle]
pub extern "C" fn music_scalar_is_default_speed(raw: f64) -> i32 {
    (music_scalar_normalize_speed(raw) == 1.0) as i32
}

unsafe fn write_bytes(out: *mut c_char, cap: usize, bytes: &[u8]) -> i32 {
    if out.is_null() || cap == 0 { return -1; }
    let n = bytes.len().min(cap - 1);
    std::ptr::copy_nonoverlapping(bytes.as_ptr(), out as *mut u8, n);
    *out.add(n) = 0;
    n as i32
}

fn push_i64(mut n: i64, buf: &mut [u8], pos: &mut usize) {
    if *pos >= buf.len() { return; }
    let mut tmp = [0u8; 24];
    let mut i = 0usize;
    if n == 0 { tmp[0] = b'0'; i = 1; } else {
        if n < 0 {
            if *pos < buf.len() { buf[*pos] = b'-'; *pos += 1; }
            n = -n;
        }
        while n > 0 && i < tmp.len() { tmp[i] = b'0' + (n % 10) as u8; n /= 10; i += 1; }
    }
    while i > 0 && *pos < buf.len() { i -= 1; buf[*pos] = tmp[i]; *pos += 1; }
}

fn push_two_digits(n: i64, buf: &mut [u8], pos: &mut usize) {
    if *pos + 1 < buf.len() {
        let v = n.rem_euclid(100) as u8;
        buf[*pos] = b'0' + v / 10;
        buf[*pos + 1] = b'0' + v % 10;
        *pos += 2;
    }
}

fn push_str(s: &str, buf: &mut [u8], pos: &mut usize) {
    for &b in s.as_bytes() {
        if *pos >= buf.len() { break; }
        buf[*pos] = b;
        *pos += 1;
    }
}

#[no_mangle]
pub extern "C" fn music_scalar_volume_label(raw: f64, muted: i32, out: *mut c_char, cap: usize) -> i32 {
    if muted == 0 {
        let pct = (music_scalar_normalize_volume(raw) * 100.0).round() as i64;
        let mut buf = [0u8; 16];
        let mut n = 0usize;
        push_i64(pct, &mut buf, &mut n);
        if n < buf.len() { buf[n] = b'%'; n += 1; }
        unsafe { write_bytes(out, cap, &buf[..n]) }
    } else {
        unsafe { write_bytes(out, cap, "已静音".as_bytes()) }
    }
}

#[no_mangle]
pub extern "C" fn music_scalar_speed_label(raw: f64, out: *mut c_char, cap: usize) -> i32 {
    let s = music_scalar_normalize_speed(raw);
    let hundredths = (s * 100.0).round() as i64;
    let int_part = hundredths / 100;
    let frac = hundredths % 100;
    let mut buf = [0u8; 24];
    let mut n = 0usize;
    push_i64(int_part, &mut buf, &mut n);
    if frac != 0 {
        if n < buf.len() { buf[n] = b'.'; n += 1; }
        if frac % 10 == 0 {
            if n < buf.len() { buf[n] = b'0' + (frac / 10) as u8; n += 1; }
        } else {
            push_two_digits(frac, &mut buf, &mut n);
        }
    }
    if n < buf.len() { buf[n] = b'x'; n += 1; }
    unsafe { write_bytes(out, cap, &buf[..n]) }
}

/// 0 accept / 1 loading / 2 handoffBusy / 3 tooEarly / 4 notAtEnd
#[no_mangle]
pub extern "C" fn music_scalar_gate_completed(
    loading: i32, handoff_busy: i32, elapsed_ms: i64, position_ms: i64,
    duration_ms: i64, slack_ms: i64, min_elapsed_ms: i64,
) -> i32 {
    if loading != 0 { 1 }
    else if handoff_busy != 0 { 2 }
    else if elapsed_ms < min_elapsed_ms { 3 }
    else if duration_ms > 0 && position_ms > 0 && position_ms < duration_ms - slack_ms { 4 }
    else { 0 }
}

static FIRST_SOUND_AWAITING: AtomicBool = AtomicBool::new(false);
static FIRST_SOUND_ISSUED_MS: AtomicI64 = AtomicI64::new(-1);

#[no_mangle]
pub extern "C" fn music_scalar_first_sound_reset() -> i32 {
    FIRST_SOUND_AWAITING.store(false, Ordering::SeqCst);
    FIRST_SOUND_ISSUED_MS.store(-1, Ordering::SeqCst);
    0
}

#[no_mangle]
pub extern "C" fn music_scalar_first_sound_mark_issued(at_ms: i64) -> i32 {
    FIRST_SOUND_ISSUED_MS.store(at_ms, Ordering::SeqCst);
    FIRST_SOUND_AWAITING.store(true, Ordering::SeqCst);
    1
}

#[no_mangle]
pub extern "C" fn music_scalar_first_sound_awaiting() -> i32 {
    FIRST_SOUND_AWAITING.load(Ordering::SeqCst) as i32
}

#[no_mangle]
pub extern "C" fn music_scalar_first_sound_on_playing(playing: i32, now_ms: i64) -> i64 {
    if playing != 0 && FIRST_SOUND_AWAITING.swap(false, Ordering::SeqCst) {
        let at = FIRST_SOUND_ISSUED_MS.swap(-1, Ordering::SeqCst);
        if at >= 0 { return (now_ms - at).max(0); }
    }
    -1
}

const AB_MIN_GAP_MS: i64 = 1000;

#[no_mangle]
pub extern "C" fn music_scalar_ab_start_at(pos_ms: i64, duration_ms: i64) -> i64 {
    if duration_ms < AB_MIN_GAP_MS { return -1; }
    let p = pos_ms.clamp(0, duration_ms);
    p.min(duration_ms - AB_MIN_GAP_MS)
}

#[no_mangle]
pub extern "C" fn music_scalar_ab_end_at(a_ms: i64, pos_ms: i64, duration_ms: i64) -> i64 {
    if a_ms < 0 || duration_ms <= 0 { return -1; }
    let p = pos_ms.clamp(0, duration_ms);
    if p - a_ms < AB_MIN_GAP_MS { return -1; }
    p
}

#[no_mangle]
pub extern "C" fn music_scalar_ab_loop_due(
    has_a: i32, has_b: i32, b_ms: i64, pos_ms: i64, now_ms: i64, last_loop_ms: i64, guard_ms: i64,
) -> i32 {
    if has_a == 0 || has_b == 0 { return 0; }
    if pos_ms < b_ms { return 0; }
    (now_ms - last_loop_ms >= guard_ms) as i32
}

#[no_mangle]
pub extern "C" fn music_scalar_ab_should_clear(
    has_a: i32, a_ms: i64, has_b: i32, b_ms: i64, pos_ms: i64,
) -> i32 {
    if has_a == 0 || has_b == 0 { return 0; }
    (pos_ms < a_ms || pos_ms >= b_ms) as i32
}

fn mmss_into(ms: i64, buf: &mut [u8], pos: &mut usize) {
    let total = if ms < 0 { 0 } else { ms / 1000 };
    push_two_digits(total / 60, buf, pos);
    if *pos < buf.len() { buf[*pos] = b':'; *pos += 1; }
    push_two_digits(total % 60, buf, pos);
}

#[no_mangle]
pub extern "C" fn music_scalar_resume_clock(pos_ms: i64, dur_ms: i64, out: *mut c_char, cap: usize) -> i32 {
    let mut buf = [0u8; 64];
    let mut n = 0usize;
    mmss_into(pos_ms, &mut buf, &mut n);
    if dur_ms > 0 {
        push_str(" / ", &mut buf, &mut n);
        mmss_into(dur_ms, &mut buf, &mut n);
    }
    unsafe { write_bytes(out, cap, &buf[..n]) }
}

#[no_mangle]
pub extern "C" fn music_scalar_resume_queue_text(queue_len: i64, queue_index: i64, out: *mut c_char, cap: usize) -> i32 {
    if queue_len <= 1 { return unsafe { write_bytes(out, cap, &[]) }; }
    let mut buf = [0u8; 64];
    let mut n = 0usize;
    push_str(" | 第 ", &mut buf, &mut n);
    push_i64(queue_index.clamp(0, queue_len - 1) + 1, &mut buf, &mut n);
    if n < buf.len() { buf[n] = b'/'; n += 1; }
    push_i64(queue_len, &mut buf, &mut n);
    push_str(" 首", &mut buf, &mut n);
    unsafe { write_bytes(out, cap, &buf[..n]) }
}

#[no_mangle]
pub extern "C" fn music_scalar_resume_label(
    path: *const c_char, title: *const c_char, artist: *const c_char, out: *mut c_char, cap: usize,
) -> i32 {
    let s = |p: *const c_char| -> &str {
        if p.is_null() { "" } else { unsafe { CStr::from_ptr(p) }.to_str().unwrap_or("") }
    };
    let path = s(path).trim();
    let title = s(title).trim();
    let artist = s(artist).trim();
    let mut buf = [0u8; 1024];
    let mut n = 0usize;
    if title.is_empty() {
        let name = path.rsplit(|c| c == '/' || c == '\\').next().unwrap_or(path);
        push_str(name, &mut buf, &mut n);
    } else if artist.is_empty() {
        push_str(title, &mut buf, &mut n);
    } else {
        push_str(title, &mut buf, &mut n);
        push_str(" | ", &mut buf, &mut n);
        push_str(artist, &mut buf, &mut n);
    }
    unsafe { write_bytes(out, cap, &buf[..n]) }
}
