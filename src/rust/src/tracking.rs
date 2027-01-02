//! 续播点与播放统计的 Rust 内存态增量模型。
//! 高频调用只传小标量与短字符串，不进出整张 JSON 表；写盘由调用方在后台 isolate 触发。

use serde_json::{json, Value};
use std::collections::BTreeMap;
use std::ffi::{CStr, CString};
use std::fs;
use std::os::raw::c_char;
use std::path::Path;
use std::sync::{Mutex, OnceLock};

#[derive(Clone)]
struct ResumePoint {
    path: String,
    pos_ms: i64,
    dur_ms: i64,
    title: String,
    artist: String,
    saved_at_ms: i64,
    queue_paths: Vec<String>,
    queue_index: i64,
}

#[derive(Default)]
struct ResumeState {
    points: Vec<ResumePoint>,
    dirty: bool,
}

#[derive(Default)]
struct StatsState {
    stats: BTreeMap<String, (i64, i64, i64)>,
    days: BTreeMap<String, (i64, i64)>,
    dirty: bool,
}

fn resume_lock() -> &'static Mutex<ResumeState> {
    static L: OnceLock<Mutex<ResumeState>> = OnceLock::new();
    L.get_or_init(|| Mutex::new(ResumeState::default()))
}
fn stats_lock() -> &'static Mutex<StatsState> {
    static L: OnceLock<Mutex<StatsState>> = OnceLock::new();
    L.get_or_init(|| Mutex::new(StatsState::default()))
}

unsafe fn cstr<'a>(p: *const c_char) -> &'a str {
    if p.is_null() { "" } else { CStr::from_ptr(p).to_str().unwrap_or("") }
}

fn c_string(s: String) -> *mut c_char {
    CString::new(s).unwrap_or_else(|_| CString::new("{}").unwrap()).into_raw()
}

fn atomic_write(path: &Path, data: &str) -> bool {
    if let Some(parent) = path.parent() {
        if fs::create_dir_all(parent).is_err() { return false; }
    }
    let tmp = path.with_extension("tmp");
    if fs::write(&tmp, data).is_err() { return false; }
    if path.exists() {
        let _ = fs::remove_file(path);
    }
    fs::rename(&tmp, path).is_ok()
}

fn clamp_pos(pos: i64, dur: i64) -> i64 {
    if pos < 0 { 0 } else if dur > 0 && pos > dur { dur } else { pos }
}

fn make_point(path: &str, pos_ms: i64, dur_ms: i64, title: &str, artist: &str,
              saved_at_ms: i64, queue_paths: &[String], queue_index: i64) -> Option<ResumePoint> {
    let p = path.trim();
    if p.is_empty() { return None; }
    let queue: Vec<String> = queue_paths.iter().map(|q| q.trim().to_string()).filter(|q| !q.is_empty()).collect();
    let mut use_queue = queue.len() > 1;
    let mut q_index = queue_index;
    if use_queue {
        let want = p.to_lowercase();
        if let Some(at) = queue.iter().position(|q| q.to_lowercase() == want) {
            q_index = at as i64;
        } else {
            use_queue = false;
        }
    } else {
        q_index = 0;
    }
    if !use_queue { q_index = 0; }
    let dur = dur_ms.max(0);
    Some(ResumePoint {
        path: p.to_string(),
        pos_ms: clamp_pos(pos_ms, dur),
        dur_ms: dur,
        title: title.trim().to_string(),
        artist: artist.trim().to_string(),
        saved_at_ms,
        queue_paths: if use_queue { queue } else { Vec::new() },
        queue_index: q_index,
    })
}

fn same_candidate(a: &ResumePoint, b: &ResumePoint) -> bool {
    if a.queue_paths.len() > 1 && b.queue_paths.len() > 1 {
        a.queue_paths.len() == b.queue_paths.len()
            && a.queue_paths.iter().zip(b.queue_paths.iter())
                .all(|(x, y)| x.eq_ignore_ascii_case(y))
    } else {
        a.path.eq_ignore_ascii_case(&b.path)
    }
}

fn point_to_wire(p: &ResumePoint) -> Value {
    let mut o = serde_json::Map::new();
    o.insert("schema".into(), json!(2));
    o.insert("path".into(), json!(p.path));
    o.insert("pos".into(), json!(p.pos_ms));
    o.insert("dur".into(), json!(p.dur_ms));
    o.insert("title".into(), json!(p.title));
    o.insert("artist".into(), json!(p.artist));
    o.insert("at".into(), json!(p.saved_at_ms));
    if !p.queue_paths.is_empty() {
        o.insert("queue".into(), json!({"paths": p.queue_paths, "i": p.queue_index}));
    }
    Value::Object(o)
}

fn point_to_wire_dart(p: &ResumePoint) -> Value {
    json!({
        "path": p.path, "posMs": p.pos_ms, "durMs": p.dur_ms,
        "title": p.title, "artist": p.artist, "savedAtMs": p.saved_at_ms,
        "queuePaths": p.queue_paths, "queueIndex": p.queue_index,
    })
}

fn as_i64(v: Option<&Value>) -> i64 {
    v.and_then(|x| x.as_i64().or_else(|| x.as_f64().map(|f| f as i64))).unwrap_or(0)
}

fn point_from_wire(raw: &Value) -> Option<ResumePoint> {
    let obj = raw.as_object()?;
    if let Some(schema) = obj.get("schema").and_then(|v| v.as_i64()) {
        if schema != 1 && schema != 2 && schema != 3 { return None; }
    }
    let path = obj.get("path")?.as_str()?;
    let pos = as_i64(obj.get("pos"));
    let dur = as_i64(obj.get("dur")).max(0);
    let mut queue_paths = Vec::new();
    let mut queue_index = 0;
    if let Some(q) = obj.get("queue").and_then(|v| v.as_object()) {
        if let Some(paths) = q.get("paths").and_then(|v| v.as_array()) {
            queue_paths = paths.iter().filter_map(|e| e.as_str()).map(|x| x.to_string()).collect();
            queue_index = as_i64(q.get("i"));
        }
    }
    let title = obj.get("title").and_then(|v| v.as_str()).unwrap_or("");
    let artist = obj.get("artist").and_then(|v| v.as_str()).unwrap_or("");
    let at = as_i64(obj.get("at"));
    make_point(path, pos, dur, title, artist, at, &queue_paths, queue_index)
}

fn parse_resume_doc(raw: &Value) -> Vec<ResumePoint> {
    let mut out = Vec::new();
    if let Some(obj) = raw.as_object() {
        if obj.get("schema").and_then(|v| v.as_i64()) == Some(3) {
            if let Some(points) = obj.get("points").and_then(|v| v.as_array()) {
                for e in points {
                    if let Some(p) = point_from_wire(e) { out.push(p); }
                    if out.len() >= 5 { break; }
                }
                return out;
            }
        }
    }
    if let Some(p) = point_from_wire(raw) { out.push(p); }
    out
}

// ------------------------------------------------------------------ 续播

#[no_mangle]
pub extern "C" fn music_tracking_resume_reset() -> i32 {
    if let Ok(mut s) = resume_lock().lock() { s.points.clear(); s.dirty = false; }
    1
}

#[no_mangle]
pub extern "C" fn music_tracking_resume_load(dir: *const c_char) -> i32 {
    let dir = unsafe { cstr(dir) }.trim();
    if dir.is_empty() { return 0; }
    let path = Path::new(dir).join("last_session.json");
    let disk = fs::read_to_string(&path).ok()
        .and_then(|raw| serde_json::from_str::<Value>(&raw).ok())
        .map(|v| parse_resume_doc(&v))
        .unwrap_or_default();
    let mut state = match resume_lock().lock() { Ok(g) => g, Err(p) => p.into_inner() };
    if state.points.is_empty() {
        state.points = disk;
    } else {
        for p in disk.into_iter().rev() {
            if !state.points.iter().any(|e| same_candidate(e, &p)) {
                state.points.push(p);
                if state.points.len() >= 5 { break; }
            }
        }
    }
    state.points.len() as i32
}

/// 更新续播点，返回夹取后的 posMs；out_switched[0] 写入是否切换候选；out_valid[0]=1 表示有效。
#[no_mangle]
pub extern "C" fn music_tracking_resume_note(
    path: *const c_char, pos_ms: i64, dur_ms: i64,
    title: *const c_char, artist: *const c_char, saved_at_ms: i64,
    queue_paths_sep: *const c_char, queue_index: i64,
    out_flags: *mut i64,
) -> i64 {
    let path = unsafe { cstr(path) };
    let title = unsafe { cstr(title) };
    let artist = unsafe { cstr(artist) };
    let queue_raw = unsafe { cstr(queue_paths_sep) };
    let queue: Vec<String> = queue_raw.split('\n').map(|s| s.to_string()).collect();
    let Some(mut next) = make_point(path, pos_ms, dur_ms, title, artist, saved_at_ms, &queue, queue_index) else {
        if !out_flags.is_null() { unsafe { *out_flags = 0; *out_flags.add(1) = 0; } }
        return -1;
    };
    let mut state = match resume_lock().lock() { Ok(g) => g, Err(p) => p.into_inner() };
    let switched = state.points.first().map(|first| !same_candidate(first, &next)).unwrap_or(true);
    if !switched {
        if let Some(first) = state.points.first_mut() {
            first.pos_ms = next.pos_ms;
            first.dur_ms = next.dur_ms;
            first.saved_at_ms = next.saved_at_ms;
            if first.title != title.trim() { first.title = title.trim().to_string(); }
            if first.artist != artist.trim() { first.artist = artist.trim().to_string(); }
            // 队列变更时以新结果为准
            if first.queue_paths.len() != next.queue_paths.len()
                || first.queue_index != next.queue_index {
                first.queue_paths = next.queue_paths.clone();
                first.queue_index = next.queue_index;
            }
        }
        next.pos_ms = state.points.first().map(|p| p.pos_ms).unwrap_or(next.pos_ms);
    } else {
        let mut points = vec![next.clone()];
        for old in state.points.drain(..) {
            if same_candidate(&old, &next) { continue; }
            points.push(old);
            if points.len() >= 5 { break; }
        }
        state.points = points;
    }
    state.dirty = true;
    if !out_flags.is_null() {
        unsafe { *out_flags = switched as i64; *out_flags.add(1) = 1; }
    }
    next.pos_ms
}

#[no_mangle]
pub extern "C" fn music_tracking_resume_points_json() -> *mut c_char {
    let state = match resume_lock().lock() { Ok(g) => g, Err(p) => p.into_inner() };
    let points: Vec<Value> = state.points.iter().map(point_to_wire_dart).collect();
    c_string(json!({"points": points}).to_string())
}

#[no_mangle]
pub extern "C" fn music_tracking_resume_consume(
    path: *const c_char, queue_paths_sep: *const c_char,
) -> i32 {
    let path = unsafe { cstr(path) };
    let queue_raw = unsafe { cstr(queue_paths_sep) };
    let queue: Vec<String> = queue_raw.split('\n').map(|s| s.to_string()).collect();
    let Some(probe) = make_point(path, 0, 0, "", "", 0, &queue, 0) else { return 0; };
    let mut state = match resume_lock().lock() { Ok(g) => g, Err(p) => p.into_inner() };
    let before = state.points.len();
    state.points.retain(|p| !same_candidate(p, &probe));
    if state.points.len() != before { state.dirty = true; 1 } else { 0 }
}

#[no_mangle]
pub extern "C" fn music_tracking_resume_forget(paths_sep: *const c_char) -> i32 {
    let raw = unsafe { cstr(paths_sep) };
    let keys: Vec<String> = raw.split('\n').map(|s| s.trim().to_lowercase()).filter(|s| !s.is_empty()).collect();
    if keys.is_empty() { return 0; }
    let mut state = match resume_lock().lock() { Ok(g) => g, Err(p) => p.into_inner() };
    let before = state.points.len();
    state.points.retain(|p| !keys.iter().any(|k| *k == p.path.trim().to_lowercase()));
    if state.points.len() != before { state.dirty = true; before as i32 - state.points.len() as i32 } else { 0 }
}

#[no_mangle]
pub extern "C" fn music_tracking_resume_clear() -> i32 {
    if let Ok(mut s) = resume_lock().lock() {
        let had = !s.points.is_empty();
        s.points.clear();
        if had { s.dirty = true; }
        return had as i32;
    }
    0
}

#[no_mangle]
pub extern "C" fn music_tracking_resume_flush(dir: *const c_char) -> i32 {
    let dir = unsafe { cstr(dir) }.trim();
    if dir.is_empty() { return 0; }
    let snapshot = {
        let mut state = match resume_lock().lock() { Ok(g) => g, Err(p) => p.into_inner() };
        if !state.dirty { return 1; }
        state.dirty = false;
        state.points.clone()
    };
    let path = Path::new(dir).join("last_session.json");
    if snapshot.is_empty() {
        if path.exists() {
            if fs::remove_file(&path).is_err() {
                if let Ok(mut s) = resume_lock().lock() { s.dirty = true; }
                return 0;
            }
        }
        return 1;
    }
    let doc = json!({
        "schema": 3,
        "points": snapshot.iter().map(point_to_wire).collect::<Vec<_>>(),
    });
    let ok = atomic_write(&path, &doc.to_string());
    if !ok { if let Ok(mut s) = resume_lock().lock() { s.dirty = true; } }
    ok as i32
}

// ------------------------------------------------------------------ 播放统计

fn days_from_civil(y: i64, m: i64, d: i64) -> i64 {
    let y = y - if m <= 2 { 1 } else { 0 };
    let era = (if y >= 0 { y } else { y - 399 }) / 400;
    let yoe = y - era * 400;
    let mp = m + if m > 2 { -3 } else { 9 };
    let doy = (153 * mp + 2) / 5 + d - 1;
    let doe = yoe * 365 + yoe / 4 - yoe / 100 + doy;
    era * 146097 + doe - 719468
}

fn civil_from_days(z: i64) -> (i64, i64, i64) {
    let z = z + 719468;
    let era = (if z >= 0 { z } else { z - 146096 }) / 146097;
    let doe = z - era * 146097;
    let yoe = (doe - doe / 1460 + doe / 36524 - doe / 146096) / 365;
    let y = yoe + era * 400;
    let doy = doe - (365 * yoe + yoe / 4 - yoe / 100);
    let mp = (5 * doy + 2) / 153;
    let d = doy - (153 * mp + 2) / 5 + 1;
    let m = mp + if mp < 10 { 3 } else { -9 };
    (y + if m <= 2 { 1 } else { 0 }, m, d)
}

fn day_key_of(ms: i64, offset_min: i64) -> String {
    if ms <= 0 { return String::new(); }
    let local = ms + offset_min * 60_000;
    let days = local.div_euclid(60_000).div_euclid(1440);
    let (y, m, d) = civil_from_days(days);
    format!("{:04}-{:02}-{:02}", y, m, d)
}

fn write_cstr(out: *mut c_char, cap: usize, text: &str) -> i32 {
    if out.is_null() || cap == 0 { return 0; }
    let bytes = text.as_bytes();
    let n = bytes.len().min(cap - 1);
    unsafe {
        std::ptr::copy_nonoverlapping(bytes.as_ptr(), out as *mut u8, n);
        *out.add(n) = 0;
    }
    n as i32
}

fn parse_stats(v: Option<&Value>) -> BTreeMap<String, (i64, i64, i64)> {
    let mut out = BTreeMap::new();
    if let Some(map) = v.and_then(|x| x.as_object()) {
        for (k, s) in map {
            if k.is_empty() || !s.is_object() { continue; }
            let c = s.get("c").and_then(|x| x.as_i64()).unwrap_or(0).max(0);
            let t = s.get("t").and_then(|x| x.as_i64()).unwrap_or(0).max(0);
            let m = s.get("m").and_then(|x| x.as_i64()).unwrap_or(0).max(0);
            if c == 0 && t == 0 { continue; }
            out.insert(k.clone(), (c, t, m));
        }
    }
    out
}

fn encode_stats(stats: &BTreeMap<String, (i64, i64, i64)>) -> Value {
    let mut out = serde_json::Map::new();
    for (k, (c, t, m)) in stats {
        let mut obj = serde_json::Map::new();
        obj.insert("c".into(), json!(c));
        obj.insert("t".into(), json!(t));
        if *m > 0 { obj.insert("m".into(), json!(m)); }
        out.insert(k.clone(), Value::Object(obj));
    }
    Value::Object(out)
}

fn parse_days(v: Option<&Value>) -> BTreeMap<String, (i64, i64)> {
    let mut out = BTreeMap::new();
    if let Some(map) = v.and_then(|x| x.as_object()) {
        for (k, s) in map {
            if !s.is_object() { continue; }
            let p = s.get("p").and_then(|x| x.as_i64()).unwrap_or(0).max(0).min(1_073_741_824);
            let m = s.get("m").and_then(|x| x.as_i64()).unwrap_or(0).max(0).min(1_i64 << 40);
            if p == 0 && m == 0 { continue; }
            out.insert(k.clone(), (p, m));
        }
    }
    out
}

fn encode_days(days: &BTreeMap<String, (i64, i64)>) -> Value {
    let mut out = serde_json::Map::new();
    for (k, (p, m)) in days {
        let mut obj = serde_json::Map::new();
        if *p > 0 { obj.insert("p".into(), json!(p)); }
        if *m > 0 { obj.insert("m".into(), json!(m)); }
        out.insert(k.clone(), Value::Object(obj));
    }
    Value::Object(out)
}

fn merge_stats(a: BTreeMap<String, (i64, i64, i64)>, b: BTreeMap<String, (i64, i64, i64)>) -> BTreeMap<String, (i64, i64, i64)> {
    let mut out = a;
    for (k, (bc, bt, bm)) in b {
        let e = out.entry(k).or_insert((0, 0, 0));
        e.0 = e.0.max(bc);
        e.1 = e.1.max(bt);
        e.2 = e.2.max(bm);
    }
    out
}

fn merge_days(a: BTreeMap<String, (i64, i64)>, b: BTreeMap<String, (i64, i64)>) -> BTreeMap<String, (i64, i64)> {
    let mut out = a;
    for (k, (bp, bm)) in b {
        let e = out.entry(k).or_insert((0, 0));
        e.0 = e.0.max(bp);
        e.1 = e.1.max(bm);
    }
    out
}

#[no_mangle]
pub extern "C" fn music_tracking_stats_reset() -> i32 {
    if let Ok(mut s) = stats_lock().lock() {
        s.stats.clear(); s.days.clear(); s.dirty = false;
    }
    1
}

#[no_mangle]
pub extern "C" fn music_tracking_stats_load(dir: *const c_char) -> i32 {
    let dir = unsafe { cstr(dir) }.trim();
    if dir.is_empty() { return 0; }
    let path = Path::new(dir).join("play_stats.json");
    let raw = fs::read_to_string(&path).ok()
        .and_then(|r| serde_json::from_str::<Value>(&r).ok());
    let disk_stats = parse_stats(raw.as_ref().and_then(|v| v.get("stats")));
    let disk_days = parse_days(raw.as_ref().and_then(|v| v.get("days")));
    let mut state = match stats_lock().lock() { Ok(g) => g, Err(p) => p.into_inner() };
    state.stats = merge_stats(disk_stats, std::mem::take(&mut state.stats));
    state.days = merge_days(disk_days, std::mem::take(&mut state.days));
    state.stats.len() as i32
}

#[no_mangle]
pub extern "C" fn music_tracking_stats_snapshot_json() -> *mut c_char {
    let state = match stats_lock().lock() { Ok(g) => g, Err(p) => p.into_inner() };
    c_string(json!({
        "stats": encode_stats(&state.stats),
        "days": encode_days(&state.days),
    }).to_string())
}

/// 记录播放。out_nums[0..4] = [plays, lastMs, dayPlays, dayListened]，
/// out_nums[4] = 是否触发剪枝；返回 1 成功 / 0 空路径。
#[no_mangle]
pub extern "C" fn music_tracking_stats_mark_played(
    path: *const c_char, now_ms: i64, offset_min: i64,
    out_nums: *mut i64, out_key: *mut c_char, key_cap: usize,
) -> i32 {
    let key = unsafe { cstr(path) }.trim().to_lowercase();
    if key.is_empty() { return 0; }
    let day_key = day_key_of(now_ms, offset_min);
    let mut state = match stats_lock().lock() { Ok(g) => g, Err(p) => p.into_inner() };
    let cur = state.stats.get(&key).copied().unwrap_or((0, 0, 0));
    let count = if cur.0 >= 1_073_741_824 { 1_073_741_824 } else { cur.0 + 1 };
    let last = now_ms.max(cur.1);
    state.stats.insert(key.clone(), (count, last, 0));
    let day = state.days.entry(day_key.clone()).or_insert((0, 0));
    day.0 = if day.0 >= 1_073_741_824 { 1_073_741_824 } else { day.0 + 1 };
    let day_vals = *day;
    let mut pruned = 0i64;
    if state.stats.len() > 10_000 {
        let mut list: Vec<(String, (i64, i64, i64))> = state.stats.iter().map(|(k, v)| (k.clone(), *v)).collect();
        list.sort_by(|a, b| b.1 .1.cmp(&a.1 .1).then_with(|| a.0.cmp(&b.0)));
        state.stats = list.into_iter().take(5000).map(|(k, v)| (k, v)).collect();
        pruned = 1;
    }
    // 保留 400 天
    if now_ms > 0 {
        let today = days_from_civil(civil_from_days((now_ms + offset_min * 60_000).div_euclid(60_000).div_euclid(1440)).0,
            civil_from_days((now_ms + offset_min * 60_000).div_euclid(60_000).div_euclid(1440)).1,
            civil_from_days((now_ms + offset_min * 60_000).div_euclid(60_000).div_euclid(1440)).2);
        let cutoff = today - 399;
        let before = state.days.len();
        state.days.retain(|k, _| {
            let b = k.as_bytes();
            if b.len() != 10 { return false; }
            let y = k[0..4].parse::<i64>().ok();
            let m = k[5..7].parse::<i64>().ok();
            let d = k[8..10].parse::<i64>().ok();
            match (y, m, d) {
                (Some(y), Some(m), Some(d)) if (1..=12).contains(&m) && d >= 1 => days_from_civil(y, m, d) >= cutoff,
                _ => false,
            }
        });
        if state.days.len() != before { pruned = 1; }
    }
    state.dirty = true;
    if !out_nums.is_null() {
        unsafe {
            *out_nums = count;
            *out_nums.add(1) = last;
            *out_nums.add(2) = day_vals.0;
            *out_nums.add(3) = day_vals.1;
            *out_nums.add(4) = pruned;
        }
    }
    write_cstr(out_key, key_cap, &day_key);
    1
}

/// 仅统计已有播放记录的曲目。返回新的曲目累计听歌毫秒，-1 表示被忽略；
/// out_nums[0] = 当天累计听歌毫秒；out_key 写入当天日期键。
#[no_mangle]
pub extern "C" fn music_tracking_stats_note_listened(
    path: *const c_char, delta_ms: i64, now_ms: i64, offset_min: i64,
    out_nums: *mut i64, out_key: *mut c_char, key_cap: usize,
) -> i64 {
    let key = unsafe { cstr(path) }.trim().to_lowercase();
    if key.is_empty() || delta_ms <= 0 { return -1; }
    let day_key = day_key_of(now_ms, offset_min);
    let mut state = match stats_lock().lock() { Ok(g) => g, Err(p) => p.into_inner() };
    let Some(cur) = state.stats.get(&key).copied() else { return -1; };
    let add = delta_ms.min(2500);
    let next = (cur.2 + add).min(1_i64 << 40).max(0);
    state.stats.insert(key, (cur.0, cur.1, next));
    let day = state.days.entry(day_key.clone()).or_insert((0, 0));
    day.1 = (day.1 + add).min(1_i64 << 40).max(0);
    let day_listened = day.1;
    state.dirty = true;
    if !out_nums.is_null() { unsafe { *out_nums = day_listened; } }
    write_cstr(out_key, key_cap, &day_key);
    next
}

#[no_mangle]
pub extern "C" fn music_tracking_stats_clear() -> i32 {
    if let Ok(mut s) = stats_lock().lock() {
        let had = !s.stats.is_empty() || !s.days.is_empty();
        s.stats.clear(); s.days.clear();
        if had { s.dirty = true; }
        return had as i32;
    }
    0
}

#[no_mangle]
pub extern "C" fn music_tracking_stats_forget(paths_sep: *const c_char) -> i32 {
    let raw = unsafe { cstr(paths_sep) };
    let keys: Vec<String> = raw.split('\n').map(|s| s.trim().to_lowercase()).filter(|s| !s.is_empty()).collect();
    if keys.is_empty() { return 0; }
    let mut state = match stats_lock().lock() { Ok(g) => g, Err(p) => p.into_inner() };
    let before = state.stats.len();
    state.stats.retain(|k, _| !keys.iter().any(|x| x == k));
    let removed = before - state.stats.len();
    if removed > 0 { state.dirty = true; }
    removed as i32
}

#[no_mangle]
pub extern "C" fn music_tracking_stats_prune_scanned(
    known_keys_sep: *const c_char, roots_sep: *const c_char,
) -> i32 {
    let known_raw = unsafe { cstr(known_keys_sep) };
    let roots_raw = unsafe { cstr(roots_sep) };
    let known: Vec<String> = known_raw.split('\n').filter(|s| !s.is_empty()).map(|s| s.to_lowercase()).collect();
    let roots: Vec<String> = roots_raw.split('\n').filter(|s| !s.is_empty()).map(|s| s.trim_end_matches(|c| c == '/' || c == '\\').to_lowercase()).collect();
    if roots.is_empty() { return 0; }
    let mut state = match stats_lock().lock() { Ok(g) => g, Err(p) => p.into_inner() };
    let before = state.stats.len();
    state.stats.retain(|k, _| {
        if known.iter().any(|x| x == k) { return true; }
        !roots.iter().any(|r| k.starts_with(r))
    });
    let removed = before - state.stats.len();
    if removed > 0 { state.dirty = true; }
    removed as i32
}

#[no_mangle]
pub extern "C" fn music_tracking_stats_flush(dir: *const c_char) -> i32 {
    let dir = unsafe { cstr(dir) }.trim();
    if dir.is_empty() { return 0; }
    let snapshot = {
        let mut state = match stats_lock().lock() { Ok(g) => g, Err(p) => p.into_inner() };
        if !state.dirty { return 1; }
        state.dirty = false;
        (state.stats.clone(), state.days.clone())
    };
    let mut doc = serde_json::Map::new();
    doc.insert("schema".into(), json!(2));
    doc.insert("stats".into(), encode_stats(&snapshot.0));
    if !snapshot.1.is_empty() {
        doc.insert("days".into(), encode_days(&snapshot.1));
    }
    let path = Path::new(dir).join("play_stats.json");
    let ok = atomic_write(&path, &Value::Object(doc).to_string());
    if !ok { if let Ok(mut s) = stats_lock().lock() { s.dirty = true; } }
    ok as i32
}

// ------------------------------------------------------------------ 合并热路径入口

/// 一次调用同时更新续播点与播放统计，供播放位置节流上报使用。
/// 返回夹取后的续播 posMs（-1 无效）；out_nums[0..6] =
/// [resumeSwitched, resumeValid, statsAccepted, trackListened, dayListened, pruned]；
/// out_key 写入当天日期键。
#[no_mangle]
pub extern "C" fn music_tracking_position(
    path: *const c_char, pos_ms: i64, dur_ms: i64,
    title: *const c_char, artist: *const c_char, now_ms: i64,
    queue_paths_sep: *const c_char, queue_index: i64,
    listen_delta_ms: i64, offset_min: i64,
    out_nums: *mut i64, out_key: *mut c_char, key_cap: usize,
) -> i64 {
    let mut flags = [0i64; 2];
    let resume_pos = music_tracking_resume_note(
        path, pos_ms, dur_ms, title, artist, now_ms,
        queue_paths_sep, queue_index, flags.as_mut_ptr(),
    );
    let key = unsafe { cstr(path) };
    let day_key = day_key_of(now_ms, offset_min);
    let mut listened_ret = -1i64;
    let mut day_listened = 0i64;
    let mut pruned = 0i64;
    if !key.trim().is_empty() && listen_delta_ms > 0 {
        let mut nums = [0i64; 1];
        let mut key_buf = [0u8; 32];
        let tmp = CString::new(key).unwrap_or_else(|_| CString::new("").unwrap());
        listened_ret = music_tracking_stats_note_listened(
            tmp.as_ptr(), listen_delta_ms, now_ms, offset_min,
            nums.as_mut_ptr(), key_buf.as_mut_ptr() as *mut c_char, key_buf.len(),
        );
        day_listened = nums[0];
        // 若日期键与预计算不同（跨日），以统计函数写出的键为准
        let written = unsafe { CStr::from_ptr(key_buf.as_ptr() as *const c_char) }.to_str().unwrap_or("");
        write_cstr(out_key, key_cap, written);
    } else {
        write_cstr(out_key, key_cap, &day_key);
    }
    let _ = &mut pruned;
    if !out_nums.is_null() {
        unsafe {
            *out_nums = flags[0];
            *out_nums.add(1) = flags[1];
            *out_nums.add(2) = (listened_ret >= 0) as i64;
            *out_nums.add(3) = listened_ret.max(0);
            *out_nums.add(4) = day_listened;
            *out_nums.add(5) = pruned;
        }
    }
    resume_pos
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::time::{Instant, SystemTime, UNIX_EPOCH};

    fn temp_dir(tag: &str) -> std::path::PathBuf {
        let ms = SystemTime::now().duration_since(UNIX_EPOCH).unwrap().as_millis();
        let dir = std::env::temp_dir().join(format!("music_tracking_test_{}_{}_{}", tag, std::process::id(), ms));
        let _ = fs::create_dir_all(&dir);
        dir
    }

    #[test]
    fn resume_memory_incremental_flush_and_reload() {
        music_tracking_resume_reset();
        let path = CString::new("/music/a.flac").unwrap();
        let title = CString::new("A").unwrap();
        let artist = CString::new("B").unwrap();
        let queue = CString::new("/music/a.flac\n/music/b.flac").unwrap();
        let mut flags = [0i64; 2];
        let p1 = music_tracking_resume_note(path.as_ptr(), 1000, 200000, title.as_ptr(), artist.as_ptr(), 10, queue.as_ptr(), 0, flags.as_mut_ptr());
        assert_eq!(p1, 1000);
        assert_eq!(flags[0], 1);
        assert_eq!(flags[1], 1);
        // 同一首持续推进不切换候选，只增量更新位置。
        let p2 = music_tracking_resume_note(path.as_ptr(), 5000, 200000, title.as_ptr(), artist.as_ptr(), 20, queue.as_ptr(), 0, flags.as_mut_ptr());
        assert_eq!(p2, 5000);
        assert_eq!(flags[0], 0);
        let mut flags2 = [0i64; 2];
        let p3 = music_tracking_resume_note(path.as_ptr(), 999999, 200000, title.as_ptr(), artist.as_ptr(), 30, queue.as_ptr(), 0, flags2.as_mut_ptr());
        assert_eq!(p3, 200000, "position clamped to duration");
        let json_ptr = music_tracking_resume_points_json();
        let raw = unsafe { CStr::from_ptr(json_ptr) }.to_str().unwrap().to_string();
        music_core_free_test_string(json_ptr);
        let doc: Value = serde_json::from_str(&raw).unwrap();
        assert_eq!(doc["points"].as_array().unwrap().len(), 1);
        assert_eq!(doc["points"][0]["path"], "/music/a.flac");

        let dir = temp_dir("resume");
        let dir_c = CString::new(dir.to_string_lossy().to_string()).unwrap();
        assert_eq!(music_tracking_resume_flush(dir_c.as_ptr()), 1);
        let file = dir.join("last_session.json");
        assert!(file.exists());
        let saved = fs::read_to_string(&file).unwrap();
        assert!(!saved.contains("\n  "), "flush must use compact JSON");
        // 内存清空后从磁盘重新加载，候选点恢复。
        music_tracking_resume_reset();
        assert_eq!(music_tracking_resume_load(dir_c.as_ptr()), 1);
        let ptr = music_tracking_resume_points_json();
        let raw2 = unsafe { CStr::from_ptr(ptr) }.to_str().unwrap().to_string();
        music_core_free_test_string(ptr);
        assert!(raw2.contains("/music/a.flac"));
        // 无需变更时 flush 直接成功。
        assert_eq!(music_tracking_resume_flush(dir_c.as_ptr()), 1);
        let _ = fs::remove_dir_all(&dir);
    }

    #[test]
    fn stats_incremental_and_position_hot_path() {
        music_tracking_stats_reset();
        music_tracking_resume_reset();
        let path = CString::new("/music/a.flac").unwrap();
        let title = CString::new("A").unwrap();
        let artist = CString::new("B").unwrap();
        let queue = CString::new("/music/a.flac").unwrap();
        let now = 1_767_268_800_000i64; // 2026-01-01 00:00 UTC
        let mut nums = [0i64; 8];
        let mut key = [0u8; 32];
        let ok = music_tracking_stats_mark_played(path.as_ptr(), now, 480, nums.as_mut_ptr(), key.as_mut_ptr() as *mut c_char, key.len());
        assert_eq!(ok, 1);
        assert_eq!(nums[0], 1);
        assert_eq!(nums[2], 1);
        // 未 markPlayed 的曲目不累计听歌时长。
        let other = CString::new("/music/other.flac").unwrap();
        let mut n2 = [0i64; 4];
        let ignored = music_tracking_stats_note_listened(other.as_ptr(), 1000, now, 480, n2.as_mut_ptr(), key.as_mut_ptr() as *mut c_char, key.len());
        assert_eq!(ignored, -1);

        // 合并热路径一次调用更新续播 + 听歌时长，无整表 JSON 进出。
        let start = Instant::now();
        let mut last_day = 0i64;
        for i in 0..10000 {
            let ret = music_tracking_position(
                path.as_ptr(), 1000 + i, 200000, title.as_ptr(), artist.as_ptr(),
                now + i, queue.as_ptr(), 0, 1000, 480,
                nums.as_mut_ptr(), key.as_mut_ptr() as *mut c_char, key.len(),
            );
            assert!(ret >= 1000);
            last_day = nums[4];
        }
        assert!(last_day >= 1000);
        assert!(start.elapsed().as_millis() < 5000, "position hot path too slow");

        let dir = temp_dir("stats");
        let dir_c = CString::new(dir.to_string_lossy().to_string()).unwrap();
        assert_eq!(music_tracking_stats_flush(dir_c.as_ptr()), 1);
        let file = dir.join("play_stats.json");
        assert!(file.exists());
        let saved = fs::read_to_string(&file).unwrap();
        assert!(!saved.contains("\n  "));
        music_tracking_stats_reset();
        assert_eq!(music_tracking_stats_load(dir_c.as_ptr()), 1);
        let snap = music_tracking_stats_snapshot_json();
        let raw = unsafe { CStr::from_ptr(snap) }.to_str().unwrap().to_string();
        music_core_free_test_string(snap);
        let doc: Value = serde_json::from_str(&raw).unwrap();
        assert_eq!(doc["stats"]["/music/a.flac"]["c"], 1);
        assert!(doc["stats"]["/music/a.flac"]["t"].as_i64().unwrap() >= 1000);
        let _ = fs::remove_dir_all(&dir);
    }

    fn music_core_free_test_string(ptr: *mut c_char) {
        if !ptr.is_null() {
            unsafe { drop(CString::from_raw(ptr)); }
        }
    }
}
