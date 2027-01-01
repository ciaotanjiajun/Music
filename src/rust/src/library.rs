//! 本地曲库通用业务：M3U 互转、曲库索引读写、断点续播规则与文件、曲目详情文案、音质档位。

use base64::Engine as _;
use serde_json::{json, Value};
use std::collections::BTreeMap;
use std::fs;
use std::path::Path;

fn as_int(v: Option<&Value>) -> Option<i64> {
    match v {
        Some(Value::Number(n)) => n.as_i64().or_else(|| n.as_f64().filter(|f| f.is_finite()).map(|f| f.round() as i64)),
        Some(Value::String(s)) => {
            let t = s.trim();
            t.parse::<i64>().ok().or_else(|| t.parse::<f64>().ok().filter(|f| f.is_finite()).map(|f| f.round() as i64))
        }
        _ => None,
    }
}

fn s<'a>(v: &'a Value, k: &str) -> &'a str { v.get(k).and_then(|x| x.as_str()).unwrap_or("") }

fn is_abs(p: &str) -> bool {
    if p.starts_with('/') { return true; }
    let b = p.as_bytes();
    if b.len() >= 3 && b[0].is_ascii_alphabetic() && b[1] == b':' && (b[2] == b'\\' || b[2] == b'/') { return true; }
    p.starts_with("\\\\")
}

fn normalize_sep(p: &str, sep: char) -> String {
    let mut out = String::new();
    let mut last_sep = false;
    for c in p.chars() {
        if c == '/' || c == '\\' {
            if !last_sep { out.push(sep); last_sep = true; }
        } else { out.push(c); last_sep = false; }
    }
    let pair = format!("{}.{}", sep, sep);
    let mut s = out.replace(&pair, &sep.to_string());
    if s.chars().count() > 3 && s.ends_with(sep) { s.pop(); }
    s
}

fn file_url_to_path(raw: &str, is_windows: bool) -> String {
    // 支持 file:///C:/a 与 file://localhost/a 与百分号编码
    let rest = &raw[7..];
    let rest = if let Some(r) = rest.strip_prefix("//localhost") { r } else if let Some(r) = rest.strip_prefix("//") { r } else { rest };
    let decoded = percent_decode(rest);
    if is_windows {
        let b = decoded.as_bytes();
        if b.len() >= 3 && b[0] == b'/' && b[1].is_ascii_alphabetic() && b[2] == b':' {
            return decoded[1..].to_string();
        }
    }
    decoded
}

fn percent_decode(s: &str) -> String {
    let b = s.as_bytes();
    let mut out = Vec::with_capacity(b.len());
    let mut i = 0;
    while i < b.len() {
        if b[i] == b'%' && i + 2 < b.len() {
            if let (Some(h), Some(l)) = (hex(b[i + 1]), hex(b[i + 2])) {
                out.push(h * 16 + l);
                i += 3;
                continue;
            }
        }
        out.push(b[i]);
        i += 1;
    }
    String::from_utf8_lossy(&out).to_string()
}

fn hex(c: u8) -> Option<u8> {
    match c {
        b'0'..=b'9' => Some(c - b'0'),
        b'a'..=b'f' => Some(c - b'a' + 10),
        b'A'..=b'F' => Some(c - b'A' + 10),
        _ => None,
    }
}

fn ext_of(p: &str) -> String {
    match p.rfind('.') { Some(i) => p[i..].to_lowercase(), None => String::new() }
}

const AUDIO_EXTS: &[&str] = &[".mp3", ".flac", ".wav", ".m4a", ".aac", ".ogg", ".opus", ".wma", ".ape", ".wv", ".alac", ".aiff", ".aif", ".dsf", ".dff", ".mka", ".mp4", ".kgm", ".ncm", ".qmc0", ".qmc2", ".qmc3", ".qmcflac", ".qmcogg", ".mgg", ".mflac", ".mflac0", ".mgg1", ".mgg0"];

fn resolve_m3u_path(raw: &str, base_dir: &str, is_windows: bool) -> String {
    let sep = if is_windows { '\\' } else { '/' };
    let mut p = raw.trim().to_string();
    if p.is_empty() { return String::new(); }
    if p.to_lowercase().starts_with("file://") {
        p = file_url_to_path(&p, is_windows);
    }
    if p.contains("://") { return String::new(); }
    if !is_abs(&p) {
        let base = if base_dir.ends_with(sep) || base_dir.ends_with('/') { base_dir.to_string() } else { format!("{}{}", base_dir, sep) };
        p = format!("{}{}", base, p);
    }
    normalize_sep(&p, sep)
}

fn parse_m3u(text: &str, base_dir: &str, is_windows: bool) -> Vec<Value> {
    let src = text.strip_prefix('\u{feff}').unwrap_or(text);
    let mut out = Vec::new();
    let mut pending_ms: i64 = 0;
    let mut pending_title = String::new();
    let mut pending_artist = String::new();
    for raw_line in src.lines() {
        let line = raw_line.trim();
        if line.is_empty() { continue; }
        if line.starts_with('#') {
            let lower = line.to_lowercase();
            if lower.starts_with("#extinf:") {
                let body = &line[8..];
                let body = body.trim_start();
                let mut idx = 0;
                let bytes = body.as_bytes();
                if idx < bytes.len() && bytes[idx] == b'-' { idx += 1; }
                let start_num = idx;
                while idx < bytes.len() && bytes[idx].is_ascii_digit() { idx += 1; }
                let sec: i64 = if idx > start_num { body[start_num..idx].parse().unwrap_or(0) } else { 0 };
                let rest = body[idx..].trim_start();
                if let Some(rest) = rest.strip_prefix(',') {
                    let label = rest.trim();
                    pending_ms = if sec > 0 { sec.saturating_mul(1000) } else { 0 };
                    if let Some(dash) = label.find(" - ") {
                        if dash > 0 {
                            pending_artist = label[..dash].trim().to_string();
                            pending_title = label[dash + 3..].trim().to_string();
                        } else {
                            pending_artist.clear();
                            pending_title = label.to_string();
                        }
                    } else {
                        pending_artist.clear();
                        pending_title = label.to_string();
                    }
                }
            }
            continue;
        }
        let path = resolve_m3u_path(line, base_dir, is_windows);
        if path.is_empty() { continue; }
        let ext = ext_of(&path);
        if !AUDIO_EXTS.contains(&ext.as_str()) { continue; }
        out.push(json!({"path": path, "durationMs": pending_ms, "title": pending_title, "artist": pending_artist}));
        pending_ms = 0;
        pending_title.clear();
        pending_artist.clear();
    }
    out
}

fn build_m3u(tracks: &[Value]) -> String {
    let mut out = String::from("#EXTM3U\n");
    for t in tracks {
        let dur = as_int(t.get("durationMs")).unwrap_or_else(|| as_int(t.get("duration_ms")).unwrap_or(0));
        let sec = if dur <= 0 { 0 } else { (dur as f64 / 1000.0).round() as i64 };
        let artists: Vec<String> = t.get("artists").and_then(|v| v.as_array()).cloned().unwrap_or_default()
            .into_iter().filter_map(|a| a.as_str().map(|x| x.trim().to_string())).filter(|x| !x.is_empty()).collect();
        let who = artists.join(" / ");
        let title = s(t, "title");
        out.push_str(&format!("#EXTINF:{},{}{}\n", sec, if who.is_empty() { String::new() } else { format!("{} - ", who) }, title));
        out.push_str(s(t, "path"));
        out.push('\n');
    }
    out
}

fn m3u_file_name(name: &str) -> String {
    let mut n = name.trim().to_string();
    if n.is_empty() { n = "歌单".into(); }
    n = n.chars().map(|c| if matches!(c, '\\' | '/' | ':' | '*' | '?' | '"' | '<' | '>' | '|') { '_' } else { c }).collect();
    if n.chars().count() > 60 { n = n.chars().take(60).collect(); }
    format!("{}.m3u8", n)
}

// ---------------------------------------------------------------- resume

fn clamp_pos(pos: i64, dur: i64) -> i64 {
    if pos < 0 { 0 } else if dur > 0 && pos > dur { dur } else { pos }
}

fn make_resume_point(path: &str, pos_ms: i64, dur_ms: i64, title: &str, artist: &str, saved_at: i64, queue_paths: Vec<String>, queue_index: i64) -> Option<Value> {
    let p = path.trim();
    if p.is_empty() { return None; }
    let queue: Vec<String> = queue_paths.into_iter().map(|q| q.trim().to_string()).filter(|q| !q.is_empty()).collect();
    let mut use_queue = queue.len() > 1;
    let mut q_index = queue_index;
    if use_queue {
        let want = p.to_lowercase();
        match queue.iter().position(|q| q.to_lowercase() == want) {
            Some(at) => q_index = at as i64,
            None => use_queue = false,
        }
    } else { q_index = 0; }
    if !use_queue { q_index = 0; }
    let dur = if dur_ms < 0 { 0 } else { dur_ms };
    Some(json!({
        "path": p,
        "posMs": clamp_pos(pos_ms, dur),
        "durMs": dur,
        "title": title.trim(),
        "artist": artist.trim(),
        "savedAtMs": saved_at,
        "queuePaths": if use_queue { queue } else { Vec::<String>::new() },
        "queueIndex": q_index,
    }))
}

fn point_from_json(raw: &Value) -> Option<Value> {
    let raw = raw.as_object()?;
    if let Some(schema) = as_int(raw.get("schema")) {
        if schema != 1 && schema != 2 && schema != 3 { return None; }
    }
    let path = raw.get("path")?.as_str()?;
    if path.trim().is_empty() { return None; }
    let pos = as_int(raw.get("pos")).unwrap_or(0);
    let dur = as_int(raw.get("dur")).unwrap_or(0);
    let mut queue_paths = Vec::new();
    let mut queue_index = 0;
    if let Some(q) = raw.get("queue").and_then(|v| v.as_object()) {
        if let Some(paths) = q.get("paths").and_then(|v| v.as_array()) {
            queue_paths = paths.iter().filter_map(|e| e.as_str()).map(|x| x.trim().to_string()).filter(|x| !x.is_empty()).collect();
            queue_index = as_int(q.get("i")).unwrap_or(0);
        }
    }
    let title = raw.get("title").and_then(|v| v.as_str()).unwrap_or("");
    let artist = raw.get("artist").and_then(|v| v.as_str()).unwrap_or("");
    let at = as_int(raw.get("at")).unwrap_or(0);
    make_resume_point(path, pos, if dur < 0 { 0 } else { dur }, title, artist, at, queue_paths, queue_index)
}

fn point_to_json(p: &Value) -> Value {
    let mut o = serde_json::Map::new();
    o.insert("schema".into(), json!(2));
    o.insert("path".into(), json!(s(p, "path")));
    o.insert("pos".into(), json!(as_int(p.get("posMs")).unwrap_or(0)));
    o.insert("dur".into(), json!(as_int(p.get("durMs")).unwrap_or(0)));
    o.insert("title".into(), json!(s(p, "title")));
    o.insert("artist".into(), json!(s(p, "artist")));
    o.insert("at".into(), json!(as_int(p.get("savedAtMs")).unwrap_or(0)));
    let q: Vec<String> = p.get("queuePaths").and_then(|v| v.as_array()).cloned().unwrap_or_default().into_iter().filter_map(|e| e.as_str().map(|x| x.to_string())).collect();
    if !q.is_empty() {
        o.insert("queue".into(), json!({"paths": q, "i": as_int(p.get("queueIndex")).unwrap_or(0)}));
    }
    Value::Object(o)
}

fn candidate_key(p: &Value) -> String {
    let q: Vec<String> = p.get("queuePaths").and_then(|v| v.as_array()).cloned().unwrap_or_default().into_iter().filter_map(|e| e.as_str().map(|x| x.to_string())).collect();
    if q.len() > 1 {
        format!("q:{}", q.join("\u{0000}").to_lowercase())
    } else {
        format!("p:{}", s(p, "path").to_lowercase())
    }
}

fn worth_resuming(p: &Value, min_pos: i64, tail_ms: i64) -> bool {
    if s(p, "path").trim().is_empty() { return false; }
    let pos = as_int(p.get("posMs")).unwrap_or(0);
    if pos < min_pos { return false; }
    let dur = as_int(p.get("durMs")).unwrap_or(0);
    if dur <= 0 { return true; }
    let tenth = dur / 10;
    let tail = tenth.min(tail_ms);
    pos < dur - tail
}

fn make_wrapper(args: &Value, path: &str, pos: i64, dur: i64, title: &str, artist: &str, saved_at: i64, queue: Vec<String>, idx: i64) -> Value {
    let _ = args;
    invalid_safe(make_resume_point(path, pos, dur, title, artist, saved_at, queue, idx))
}
fn invalid_safe(v: Option<Value>) -> Value { v.unwrap_or(Value::Null) }

fn queue_of(p: &Value) -> Vec<String> {
    p.get("queuePaths").and_then(|v| v.as_array()).cloned().unwrap_or_default().into_iter().filter_map(|e| e.as_str().map(|x| x.to_string())).collect()
}

fn read_text_lossy(path: &str) -> Option<String> {
    let bytes = fs::read(path).ok()?;
    Some(String::from_utf8_lossy(&bytes).to_string())
}

fn write_atomic(path: &str, content: &str) -> bool {
    let p = Path::new(path);
    if let Some(parent) = p.parent() {
        if !parent.as_os_str().is_empty() && fs::create_dir_all(parent).is_err() { return false; }
    }
    let tmp = format!("{}.tmp", path);
    if fs::write(&tmp, content.as_bytes()).is_err() { return false; }
    if p.exists() { let _ = fs::remove_file(p); }
    fs::rename(&tmp, p).is_ok()
}

fn mmss(ms: i64) -> String {
    let total = (if ms < 0 { 0 } else { ms }) / 1000;
    format!("{:02}:{:02}", total / 60, total % 60)
}

fn fmt_info(v: &str) -> String { let t = v.trim(); if t.is_empty() { "—".into() } else { t.into() } }

fn fmt_duration(ms: i64) -> String {
    if ms <= 0 { return "—".into(); }
    let t = ms / 1000;
    let h = t / 3600; let m = (t % 3600) / 60; let s = t % 60;
    if h > 0 { format!("{}:{:02}:{:02}", h, m, s) } else { format!("{:02}:{:02}", m, s) }
}

fn fmt_size(bytes: i64) -> String {
    if bytes <= 0 { return "—".into(); }
    if bytes < 1024 { return format!("{} B", bytes); }
    let units = ["KB", "MB", "GB", "TB"];
    let mut value = bytes as f64 / 1024.0;
    let mut unit = 0usize;
    while value >= 1024.0 && unit < units.len() - 1 { value /= 1024.0; unit += 1; }
    let fixed = if value >= 100.0 { format!("{:.0}", value) } else { format!("{:.1}", value) };
    let text = fixed.strip_suffix(".0").unwrap_or(&fixed);
    format!("{} {}", text, units[unit])
}

fn fmt_bitrate(bps: i64) -> String {
    if bps <= 0 { return "—".into(); }
    if bps < 1000 { return format!("{} bps", bps); }
    let k = bps as f64 / 1000.0;
    if (k - k.round()).abs() < 1e-9 { format!("{:.0} kbps", k) } else { format!("{:.1} kbps", k) }
}

fn fmt_sample_rate(hz: i64) -> String {
    if hz <= 0 { return "—".into(); }
    let mut text = format!("{:.3}", hz as f64 / 1000.0);
    if text.contains('.') {
        while text.ends_with('0') { text.pop(); }
        if text.ends_with('.') { text.pop(); }
    }
    format!("{} kHz", text)
}

fn fmt_channels(c: i64) -> String {
    if c <= 0 { "—".into() } else if c == 1 { "单声道".into() } else if c == 2 { "立体声 | 2 声道".into() } else { format!("{} 声道", c) }
}

fn fmt_ext(e: &str) -> String {
    let x = e.trim().trim_start_matches('.').to_uppercase();
    if x.is_empty() { "—".into() } else { x }
}

fn fmt_track_no(n: i64) -> String {
    if n <= 0 { "—".into() } else if n < 10 { format!("0{}", n) } else { format!("{}", n) }
}

fn fmt_datetime_offset(ms: i64, offset_min: i64) -> String {
    if ms <= 0 { return "—".into(); }
    let local = ms + offset_min * 60_000;
    let secs = local.div_euclid(1000);
    let days = secs.div_euclid(86400);
    let rem = secs.rem_euclid(86400);
    let (h, mi) = (rem / 3600, (rem % 3600) / 60);
    let (y, mo, d) = civil_from_days(days);
    format!("{:04}-{:02}-{:02} {:02}:{:02}", y, mo, d, h, mi)
}

fn civil_from_days(z: i64) -> (i64, i64, i64) {
    let z = z + 719468;
    let era = if z >= 0 { z } else { z - 146096 } / 146097;
    let doe = z - era * 146097;
    let yoe = (doe - doe / 1460 + doe / 36524 - doe / 146096) / 365;
    let y = yoe + era * 400;
    let doy = doe - (365 * yoe + yoe / 4 - yoe / 100);
    let mp = (5 * doy + 2) / 153;
    let d = doy - (153 * mp + 2) / 5 + 1;
    let m = if mp < 10 { mp + 3 } else { mp - 9 };
    (if m <= 2 { y + 1 } else { y }, m, d)
}

fn main_basic_info(t: &Value) -> Vec<Value> {
    let artists: Vec<String> = t.get("artists").and_then(|v| v.as_array()).cloned().unwrap_or_default().into_iter().filter_map(|a| a.as_str().map(|x| x.to_string())).collect();
    let artist = if artists.is_empty() { "未知歌手".to_string() } else { artists.join(" / ") };
    let year = as_int(t.get("year")).unwrap_or(0);
    let rows: Vec<(&str, String)> = vec![
        ("歌曲名", fmt_info(s(t, "title"))),
        ("歌手", artist),
        ("专辑", fmt_info(s(t, "album"))),
        ("专辑歌手", fmt_info(s(t, "albumArtist"))),
        ("流派", fmt_info(s(t, "genre"))),
        ("年份", if year > 0 { year.to_string() } else { "—".into() }),
        ("音轨", fmt_track_no(as_int(t.get("trackNo")).unwrap_or(0))),
        ("碟号", fmt_track_no(as_int(t.get("discNo")).unwrap_or(0))),
        ("时长", fmt_duration(as_int(t.get("durationMs")).unwrap_or(0))),
        ("歌词", if t.get("hasLyrics").and_then(|v| v.as_bool()).unwrap_or(false) { "有可用歌词" } else { "未找到歌词" }.into()),
    ];
    rows.into_iter().map(|(l, v)| json!({"label": l, "value": v})).collect()
}

fn main_file_info(t: &Value, offset_min: i64) -> Vec<Value> {
    let rows: Vec<(&str, String)> = vec![
        ("格式", fmt_ext(s(t, "extension"))),
        ("码率", fmt_bitrate(as_int(t.get("bitrate")).unwrap_or(0))),
        ("采样率", fmt_sample_rate(as_int(t.get("sampleRate")).unwrap_or(0))),
        ("声道", fmt_channels(as_int(t.get("channels")).unwrap_or(0))),
        ("文件大小", fmt_size(as_int(t.get("sizeBytes")).unwrap_or(0))),
        ("修改时间", fmt_datetime_offset(as_int(t.get("modifiedMs")).unwrap_or(0), offset_min)),
        ("文件名", fmt_info(s(t, "fileName"))),
        ("所在目录", fmt_info(s(t, "folder"))),
    ];
    rows.into_iter().map(|(l, v)| json!({"label": l, "value": v})).collect()
}

fn quality_label(br: i64) -> &'static str {
    match br { 128000 => "标准 128K", 192000 => "较高 192K", 320000 => "极高 320K", 999000 => "无损 FLAC", _ => {
        let mut best = 128000;
        for v in [128000, 192000, 320000, 999000] { if v <= br && v > best { best = v; } }
        match best { 192000 => "较高 192K", 320000 => "极高 320K", 999000 => "无损 FLAC", _ => "标准 128K" }
    }}
}

fn collect_audio_files(dir: &std::path::Path, exts: &[String], out: &mut Vec<(String, i64, i64)>) {
    let Ok(read) = std::fs::read_dir(dir) else { return; };
    for entry in read.filter_map(|e| e.ok()) {
        let path = entry.path();
        let Ok(ft) = entry.file_type() else { continue; };
        if ft.is_symlink() {
            continue;
        }
        if ft.is_dir() {
            let name = entry.file_name().to_string_lossy().to_string();
            let lower = name.to_lowercase();
            if name.starts_with('.')
                || matches!(lower.as_str(), "target" | "node_modules" | "build" | "dist" | "__pycache__")
            {
                continue;
            }
            collect_audio_files(&path, exts, out);
            continue;
        }
        if !ft.is_file() {
            continue;
        }
        let text = path.to_string_lossy().to_string();
        let lower = text.to_lowercase();
        let ext = match lower.rfind('.') {
            Some(dot) => lower[dot..].to_string(),
            None => String::new(),
        };
        if !exts.iter().any(|e| *e == ext) {
            continue;
        }
        let Ok(meta) = entry.metadata() else { continue; };
        let size = meta.len() as i64;
        let modified = meta
            .modified()
            .ok()
            .and_then(|t| t.duration_since(std::time::UNIX_EPOCH).ok())
            .map(|d| d.as_millis() as i64)
            .unwrap_or(0);
        out.push((text, size, modified));
    }
}

fn list_audio_files(roots: &[String], is_android: bool) -> Value {
    let exts = crate::tags::extensions();
    let mut files: Vec<(String, String, i64, i64)> = Vec::new();
    let mut seen = std::collections::HashSet::new();
    for root in roots {
        let mut found = Vec::new();
        collect_audio_files(std::path::Path::new(root), &exts, &mut found);
        for (path, size, modified) in found {
            let canonical = crate::platform::canonical_storage_path(is_android, &path);
            let key = canonical.to_lowercase();
            if !seen.insert(key.clone()) {
                continue;
            }
            files.push((key, path, size, modified));
        }
    }
    json!({
        "ok": true,
        "files": files.iter().map(|(key, _path, size, modified)| json!({
            "key": key,
            "sizeBytes": size,
            "modifiedMs": modified,
        })).collect::<Vec<_>>()
    })
}

fn cleanup_unused_covers(cover_dir: &str, used: &std::collections::HashSet<String>) -> Value {
    let Ok(read) = std::fs::read_dir(cover_dir) else {
        return json!({"ok": true, "deleted": 0});
    };
    let mut deleted = 0usize;
    for entry in read.filter_map(|e| e.ok()) {
        let Ok(ft) = entry.file_type() else { continue; };
        if !ft.is_file() {
            continue;
        }
        let name = entry.file_name().to_string_lossy().to_string();
        if !used.contains(&name) && std::fs::remove_file(entry.path()).is_ok() {
            deleted += 1;
        }
    }
    json!({"ok": true, "deleted": deleted})
}

fn file_stem_path(path: &str) -> Option<String> {
    let name = path.rsplit(|c| c == '\\' || c == '/').next().unwrap_or(path);
    let dot = name.rfind('.')?;
    if dot == 0 {
        return None;
    }
    Some(path[..path.len() - (name.len() - dot)].to_string())
}

fn delete_local_track(p: &Value) -> Value {
    let path = s(p, "path");
    if path.is_empty() {
        return json!({"ok": false, "message": "empty_path"});
    }
    if std::fs::remove_file(path).is_err() && std::path::Path::new(path).exists() {
        return json!({"ok": false, "message": "delete_failed"});
    }
    let mut sidecar_removed = 0usize;
    if let Some(stem) = file_stem_path(path) {
        let keep: std::collections::HashSet<String> = p
            .get("keepPaths")
            .and_then(|v| v.as_array())
            .map(|a| {
                a.iter()
                    .filter_map(|x| x.as_str())
                    .filter_map(file_stem_path)
                    .map(|s| s.to_lowercase())
                    .collect()
            })
            .unwrap_or_default();
        if !keep.contains(&stem.to_lowercase()) {
            for suffix in [".lrc", ".t.lrc", ".r.lrc", ".jpg", ".jpeg", ".png", ".webp", ".music.json"] {
                let side = format!("{}{}", stem, suffix);
                if std::fs::remove_file(&side).is_ok() {
                    sidecar_removed += 1;
                }
            }
        }
    }
    let cover = s(p, "coverPath").trim();
    if !cover.is_empty() {
        let cover_dir = s(p, "coverDir").to_lowercase();
        let dir_norm = cover_dir.trim_end_matches(|c| c == '/' || c == '\\');
        if let Some(parent) = std::path::Path::new(cover).parent() {
            let parent_norm = parent.to_string_lossy().to_lowercase();
            let parent_norm = parent_norm.trim_end_matches(|c| c == '/' || c == '\\');
            if !dir_norm.is_empty() && parent_norm == dir_norm {
                let _ = std::fs::remove_file(cover);
            }
        }
    }
    json!({"ok": true, "deleted": path, "sidecarRemoved": sidecar_removed})
}

fn local_file_stat(p: &Value) -> Value {
    let path = s(p, "path");
    let meta = std::fs::metadata(path);
    match meta {
        Ok(m) => {
            let modified = m
                .modified()
                .ok()
                .and_then(|t| t.duration_since(std::time::UNIX_EPOCH).ok())
                .map(|d| d.as_millis() as i64)
                .unwrap_or(0);
            json!({"exists": true, "sizeBytes": m.len() as i64, "modifiedMs": modified})
        }
        Err(_) => json!({"exists": false, "sizeBytes": 0, "modifiedMs": 0}),
    }
}

pub fn handle(action: &str, p: &Value) -> Value {
    match action {
        "deleteLocalTrack" => delete_local_track(p),
        "localFileStat" => local_file_stat(p),
        "scanListFiles" => {
            let roots = p
                .get("roots")
                .and_then(|v| v.as_array())
                .map(|a| a.iter().filter_map(|x| x.as_str().map(|s| s.to_string())).collect::<Vec<_>>())
                .unwrap_or_default();
            let is_android = p.get("isAndroid").and_then(|v| v.as_bool()).unwrap_or(false);
            list_audio_files(&roots, is_android)
        }
        "cleanupUnusedCovers" => {
            let dir = p.get("coverDir").and_then(|v| v.as_str()).unwrap_or("");
            let used: std::collections::HashSet<String> = p
                .get("usedCovers")
                .and_then(|v| v.as_array())
                .map(|a| a.iter().filter_map(|x| x.as_str().map(|s| s.to_string())).collect())
                .unwrap_or_default();
            cleanup_unused_covers(dir, &used)
        }
        "m3uBuild" => json!({"text": build_m3u(p.get("tracks").and_then(|v| v.as_array()).map(|v| v.as_slice()).unwrap_or(&[]))}),
        "m3uParse" => {
            let text = s(p, "text");
            let base = s(p, "baseDir");
            let win = p.get("isWindows").and_then(|v| v.as_bool()).unwrap_or(false);
            json!({"entries": parse_m3u(text, base, win)})
        }
        "m3uFileNameFor" => json!({"name": m3u_file_name(s(p, "name"))}),
        "m3uResolvePath" => json!({"path": resolve_m3u_path(s(p, "raw"), s(p, "baseDir"), p.get("isWindows").and_then(|v| v.as_bool()).unwrap_or(false))}),
        "m3uWriteFile" => json!({"saved": write_atomic(s(p, "path"), s(p, "text"))}),
        "m3uReadText" => match read_text_lossy(s(p, "path")) { Some(t) => json!({"text": t}), None => json!({"ok": false, "message": "read_failed"}) },
        "m3uReadFile" => {
            let path = s(p, "path");
            let win = p.get("isWindows").and_then(|v| v.as_bool()).unwrap_or(false);
            match read_text_lossy(path) {
                Some(text) => {
                    let base = Path::new(path).parent().map(|x| x.to_string_lossy().to_string()).unwrap_or_default();
                    json!({"text": text, "baseDir": base, "entries": parse_m3u(&text, &base, win)})
                }
                None => json!({"ok": false, "message": "read_failed"}),
            }
        }
        "libraryIndexLoad" => {
            let dir = s(p, "dir");
            let path = Path::new(dir).join("index.json");
            let parsed: Option<Value> = fs::read_to_string(&path).ok().and_then(|t| serde_json::from_str(&t).ok());
            let out = match parsed {
                Some(Value::Object(map)) if as_int(map.get("schema")) == Some(1) => {
                    let roots: Vec<String> = map.get("roots").and_then(|v| v.as_array()).cloned().unwrap_or_default().into_iter().map(|e| e.as_str().unwrap_or("").to_string()).filter(|x| !x.is_empty()).collect();
                    let tracks = map.get("tracks").and_then(|v| v.as_array()).cloned().unwrap_or_default();
                    Some(json!({"roots": roots, "tracks": tracks, "lastScanMs": as_int(map.get("lastScanMs")).unwrap_or(0)}))
                }
                _ => None,
            };
            json!({"data": out})
        }
        "libraryIndexSave" => {
            let dir = s(p, "dir");
            let path = Path::new(dir).join("index.json");
            let payload = json!({
                "schema": 1,
                "roots": p.get("roots").cloned().unwrap_or(json!([])),
                "lastScanMs": as_int(p.get("lastScanMs")).unwrap_or(0),
                "tracks": p.get("tracks").cloned().unwrap_or(json!([])),
            });
            json!({"saved": write_atomic(&path.to_string_lossy(), &payload.to_string())})
        }
        "resumeMake" => {
            let queue: Vec<String> = p.get("queuePaths").and_then(|v| v.as_array()).cloned().unwrap_or_default().into_iter().filter_map(|e| e.as_str().map(|x| x.to_string())).collect();
            let point = make_wrapper(p, s(p, "path"), as_int(p.get("posMs")).unwrap_or(0), as_int(p.get("durMs")).unwrap_or(0), s(p, "title"), s(p, "artist"), as_int(p.get("savedAtMs")).unwrap_or(0), queue, as_int(p.get("queueIndex")).unwrap_or(0));
            json!({"point": point})
        }
        "resumeClamp" => json!({"pos": clamp_pos(as_int(p.get("posMs")).unwrap_or(0), as_int(p.get("durMs")).unwrap_or(0))}),
        "resumeWorth" => {
            let min_pos = as_int(p.get("minPosMs")).unwrap_or(2000);
            let tail = as_int(p.get("tailMs")).unwrap_or(3000);
            json!({"worth": worth_resuming(p.get("point").unwrap_or(&Value::Null), min_pos, tail)})
        }
        "resumeToJson" => json!({"json": point_to_json(p.get("point").unwrap_or(&Value::Null))}),
        "resumeFromJson" => json!({"point": point_from_json(p.get("raw").unwrap_or(&Value::Null))}),
        "resumeListToJson" => {
            let list = p.get("points").and_then(|v| v.as_array()).cloned().unwrap_or_default();
            json!({"json": {"schema": 3, "points": list.iter().map(point_to_json).collect::<Vec<_>>()}})
        }
        "resumeListFromJson" => {
            let raw = p.get("raw").unwrap_or(&Value::Null);
            let mut out = Vec::new();
            if let Some(obj) = raw.as_object() {
                if as_int(obj.get("schema")) == Some(3) {
                    if let Some(points) = obj.get("points").and_then(|v| v.as_array()) {
                        for e in points { if let Some(pt) = point_from_json(e) { out.push(pt); if out.len() >= 5 { break; } } }
                        return json!({"points": out});
                    }
                }
            }
            if let Some(pt) = point_from_json(raw) { out.push(pt); }
            json!({"points": out})
        }
        "resumeCandidateKey" => json!({"key": candidate_key(p.get("point").unwrap_or(&Value::Null))}),
        "resumeUpsert" => {
            let list = p.get("list").and_then(|v| v.as_array()).cloned().unwrap_or_default();
            let point = p.get("point").cloned().unwrap_or(Value::Null);
            let max = as_int(p.get("max")).unwrap_or(5);
            let key = candidate_key(&point);
            let mut out = vec![point];
            for e in list {
                if candidate_key(&e) == key { continue; }
                out.push(e);
                if max > 0 && out.len() as i64 >= max { break; }
            }
            json!({"list": out})
        }
        "resumeRemove" => {
            let list = p.get("list").and_then(|v| v.as_array()).cloned().unwrap_or_default();
            let key = candidate_key(p.get("point").unwrap_or(&Value::Null));
            let out: Vec<Value> = list.into_iter().filter(|e| candidate_key(e) != key).collect();
            json!({"list": out})
        }
        "resumeSavedLabel" => {
            let at = as_int(p.get("savedAtMs")).unwrap_or(0);
            json!({"empty": at <= 0})
        }
        "resumeQueueText" => {
            let pt = p.get("point").unwrap_or(&Value::Null);
            let q = queue_of(pt);
            json!({"text": if q.len() <= 1 { String::new() } else { format!(" | 第 {}/{} 首", as_int(pt.get("queueIndex")).unwrap_or(0) + 1, q.len()) }})
        }
        "resumeClock" => {
            let pt = p.get("point").unwrap_or(&Value::Null);
            let pos = mmss(as_int(pt.get("posMs")).unwrap_or(0));
            let dur = as_int(pt.get("durMs")).unwrap_or(0);
            json!({"text": if dur <= 0 { pos } else { format!("{} / {}", pos, mmss(dur)) }})
        }
        "resumeLabel" => {
            let pt = p.get("point").unwrap_or(&Value::Null);
            let t = s(pt, "title").trim();
            let a = s(pt, "artist").trim();
            let text = if t.is_empty() {
                s(pt, "path").rsplit(|c| c == '/' || c == '\\').next().unwrap_or("").to_string()
            } else if a.is_empty() { t.to_string() } else { format!("{} | {}", t, a) };
            json!({"text": text})
        }
        "resumeQueueShape" => {
            let pt = p.get("point").unwrap_or(&Value::Null);
            let mut queue = queue_of(pt);
            if queue.is_empty() { queue.push(s(pt, "path").to_string()); }
            let index = if queue_of(pt).is_empty() { 0 } else { as_int(pt.get("queueIndex")).unwrap_or(0).clamp(0, queue.len() as i64 - 1) };
            json!({"queue": {"paths": queue, "index": index}})
        }
        "resumableQueue" => {
            let pt = p.get("point").unwrap_or(&Value::Null);
            let mut queue = queue_of(pt);
            if queue.is_empty() { queue.push(s(pt, "path").to_string()); }
            if queue.iter().any(|q| !Path::new(q).exists()) { return json!({"queue": null}); }
            let index = if queue_of(pt).is_empty() { 0 } else { as_int(pt.get("queueIndex")).unwrap_or(0).clamp(0, queue.len() as i64 - 1) };
            json!({"queue": {"paths": queue, "index": index}})
        }
        "resumableCandidates" => {
            let list = p.get("list").and_then(|v| v.as_array()).cloned().unwrap_or_default();
            let min_pos = as_int(p.get("minPosMs")).unwrap_or(2000);
            let tail = as_int(p.get("tailMs")).unwrap_or(3000);
            let skip_exists = p.get("skipExists").and_then(|v| v.as_bool()).unwrap_or(false);
            let mut kept: Vec<(usize, Value)> = Vec::new();
            for (i, pt) in list.into_iter().enumerate() {
                if !worth_resuming(&pt, min_pos, tail) { continue; }
                if !skip_exists && !Path::new(s(&pt, "path")).exists() { continue; }
                kept.push((i, pt));
            }
            if kept.len() >= 2 {
                kept.sort_by(|(ia, a), (ib, b)| {
                    let (ta, tb) = (as_int(a.get("savedAtMs")).unwrap_or(0), as_int(b.get("savedAtMs")).unwrap_or(0));
                    let (ha, hb) = (ta > 0, tb > 0);
                    if ha != hb { return if ha { std::cmp::Ordering::Less } else { std::cmp::Ordering::Greater }; }
                    if ha && ta != tb { return tb.cmp(&ta); }
                    ia.cmp(ib)
                });
            }
            json!({"points": kept.into_iter().map(|(_, p)| p).collect::<Vec<_>>()})
        }
        "resumeLoadFile" => {
            let dir = s(p, "dir");
            let path = Path::new(dir).join("last_session.json");
            let points: Vec<Value> = fs::read_to_string(&path).ok().and_then(|t| serde_json::from_str::<Value>(&t).ok())
                .map(|raw| {
                    let r = handle("resumeListFromJson", &json!({"raw": raw}));
                    r.get("points").and_then(|v| v.as_array()).cloned().unwrap_or_default()
                }).unwrap_or_default();
            json!({"points": points})
        }
        "resumeSaveFile" => {
            let dir = s(p, "dir");
            let points = p.get("points").and_then(|v| v.as_array()).cloned().unwrap_or_default();
            if points.is_empty() {
                let _ = fs::remove_file(Path::new(dir).join("last_session.json"));
                return json!({"saved": true});
            }
            let payload = handle("resumeListToJson", &json!({"points": points}));
            let text = payload["json"].to_string();
            json!({"saved": write_atomic(&Path::new(dir).join("last_session.json").to_string_lossy(), &text)})
        }
        "releaseExpectedPackages" => {
            let v = s(p, "version");
            json!({"names": [format!("Music-Setup-{}-x64.exe", v), format!("Music-Portable-{}-x64.zip", v), format!("Music-Android-{}-arm64.apk", v), format!("Music-Linux-{}-amd64.deb", v), format!("Music-Linux-Portable-{}-amd64.tar.gz", v)]})
        }
        "releaseValidateAssetNames" => {
            let v = s(p, "version");
            let expected = [format!("Music-Setup-{}-x64.exe", v), format!("Music-Portable-{}-x64.zip", v), format!("Music-Android-{}-arm64.apk", v), format!("Music-Linux-{}-amd64.deb", v), format!("Music-Linux-Portable-{}-amd64.tar.gz", v), "SHA256SUMS.txt".to_string()];
            let actual: std::collections::BTreeSet<String> = p.get("actualNames").and_then(|v| v.as_array()).map(|a| a.iter().map(|x| x.as_str().unwrap_or("").to_string()).collect()).unwrap_or_default();
            let missing: Vec<String> = expected.into_iter().filter(|n| !actual.contains(n)).collect();
            json!({"missing": missing})
        }
        "releaseParseSums" => {
            let text = s(p, "text");
            let mut map = serde_json::Map::new();
            let mut ordered: Vec<Value> = Vec::new();
            for raw in text.lines() {
                let line = raw.trim();
                if line.is_empty() { continue; }
                let bytes = line.as_bytes();
                if bytes.len() < 66 || !bytes[..64].iter().all(|c| c.is_ascii_hexdigit()) { continue; }
                let rest = line[64..].trim_start();
                let name = rest.strip_prefix('*').unwrap_or(rest).trim();
                if name.is_empty() { continue; }
                let hash = line[..64].to_lowercase();
                map.insert(name.to_string(), Value::String(hash.clone()));
                ordered.push(json!({"name": name, "hash": hash}));
            }
            json!({"sums": map, "ordered": ordered})
        }
        "releaseValidateSums" => {
            let v = s(p, "version");
            let sums_val = handle("releaseParseSums", &json!({"text": s(p, "text")}));
            let sums = sums_val["sums"].as_object().cloned().unwrap_or_default();
            let hashes = p.get("actualHashes").and_then(|v| v.as_object()).cloned().unwrap_or_default();
            let packages = [format!("Music-Setup-{}-x64.exe", v), format!("Music-Portable-{}-x64.zip", v), format!("Music-Android-{}-arm64.apk", v), format!("Music-Linux-{}-amd64.deb", v), format!("Music-Linux-Portable-{}-amd64.tar.gz", v)];
            let mut problems = Vec::new();
            for name in packages {
                let Some(expected) = sums.get(&name).and_then(|v| v.as_str()) else {
                    problems.push(format!("SHA256SUMS.txt 未包含 {} 的 SHA256", name));
                    continue;
                };
                let Some(actual) = hashes.get(&name).and_then(|v| v.as_str()) else {
                    problems.push(format!("缺少实际文件哈希：{}", name));
                    continue;
                };
                if actual.to_lowercase() != expected { problems.push(format!("SHA256SUMS.txt 中 {} 哈希与文件不一致", name)); }
            }
            json!({"problems": problems})
        }
        "coverBindingsEncode" => {
            let mut normalized: BTreeMap<String, String> = BTreeMap::new();
            if let Some(obj) = p.get("bindings").and_then(|v| v.as_object()) {
                for (k, v) in obj {
                    let key = k.trim().to_lowercase();
                    let val = v.as_str().unwrap_or("").trim().to_string();
                    if !key.is_empty() && !val.is_empty() {
                        normalized.insert(key, val);
                    }
                }
            }
            json!({"raw": serde_json::to_string(&normalized).unwrap_or_else(|_| "{}".into())})
        }
        "coverBindingsDecode" => {
            let mut out = serde_json::Map::new();
            let raw = s(p, "raw").trim();
            if !raw.is_empty() {
                if let Ok(Value::Object(obj)) = serde_json::from_str::<Value>(raw) {
                    for (k, v) in obj {
                        if let Value::String(val) = v {
                            let key = k.trim().to_lowercase();
                            let val = val.trim().to_string();
                            if !key.is_empty() && !val.is_empty() {
                                out.insert(key, json!(val));
                            }
                        }
                    }
                }
            }
            json!({"bindings": out})
        }
        "coverWriteMatched" => {
            let audio_path = s(p, "audioPath").trim().to_lowercase();
            let mime_or_path = s(p, "mimeOrPath").to_lowercase();
            let cover_dir = s(p, "coverDir");
            let old = s(p, "oldPath");
            if audio_path.is_empty() || cover_dir.trim().is_empty() {
                return json!({"path": ""});
            }
            let bytes = base64::engine::general_purpose::STANDARD
                .decode(s(p, "bytesBase64"))
                .unwrap_or_default();
            if bytes.is_empty() {
                return json!({"path": ""});
            }
            let ext = if mime_or_path.contains("png") {
                ".png"
            } else if mime_or_path.contains("webp") {
                ".webp"
            } else {
                ".jpg"
            };
            let dir = Path::new(cover_dir);
            if fs::create_dir_all(dir).is_err() {
                return json!({"path": ""});
            }
            let name = format!("{:x}{}", fnv1a_utf16(&audio_path), ext);
            let target = dir.join(name);
            if fs::write(&target, &bytes).is_err() {
                return json!({"path": ""});
            }
            let mut deleted_old = false;
            if !old.trim().is_empty() && old != target.to_string_lossy() {
                let old_path = Path::new(old);
                let same_parent = old_path
                    .parent()
                    .map(|par| par.to_string_lossy().to_lowercase() == dir.to_string_lossy().to_lowercase())
                    .unwrap_or(false);
                if same_parent && old_path.is_file() && fs::remove_file(old_path).is_ok() {
                    deleted_old = true;
                }
            }
            json!({"path": target.to_string_lossy(), "deletedOld": deleted_old})
        }
        "fileExists" => {
            let path = s(p, "path").trim();
            json!({"exists": !path.is_empty() && Path::new(path).exists()})
        }
        "mergeRefreshedTrack" => {
            let previous = p.get("previous").cloned().unwrap_or(json!({}));
            let mut refreshed = p.get("refreshed").cloned().unwrap_or(json!({}));
            let bound = s(p, "coverBinding").trim();
            let bound_exists = !bound.is_empty() && Path::new(bound).exists();
            if let Some(obj) = refreshed.as_object_mut() {
                obj.insert("sourceId".into(), previous.get("sourceId").cloned().unwrap_or(json!("")));
                if bound_exists {
                    obj.insert("coverPath".into(), json!(bound));
                }
            }
            json!({"track": refreshed})
        }
        "qualityTiers" => json!({"tiers": [[128000, "标准 128K", "最省流量"], [192000, "较高 192K", "日常够用"], [320000, "极高 320K", "推荐之选"], [999000, "无损 FLAC", "需要会员账号"]]}),
        "qualityLabel" => json!({"label": quality_label(as_int(p.get("br")).unwrap_or(320000))}),
        "qualityShortLabel" => {
            let full = quality_label(as_int(p.get("br")).unwrap_or(320000));
            json!({"label": full.split(' ').next().unwrap_or(full)})
        }
        "qualityFallbackOrder" => {
            let br = as_int(p.get("br")).unwrap_or(320000);
            let tiers = [999000i64, 320000, 192000, 128000];
            let mut out: Vec<i64> = tiers.iter().copied().filter(|t| *t <= br).collect();
            if out.is_empty() { out.push(128000); }
            json!({"order": out})
        }
        "trackBasicInfo" => json!({"entries": main_basic_info(p.get("track").unwrap_or(&Value::Null))}),
        "trackFileInfo" => json!({"entries": main_file_info(p.get("track").unwrap_or(&Value::Null), as_int(p.get("offsetMin")).unwrap_or(0))}),
        "formatDuration" => json!({"text": fmt_duration(as_int(p.get("ms")).unwrap_or(0))}),
        "formatFileSize" => json!({"text": fmt_size(as_int(p.get("bytes")).unwrap_or(0))}),
        "formatBitrate" => json!({"text": fmt_bitrate(as_int(p.get("bps")).unwrap_or(0))}),
        "formatSampleRate" => json!({"text": fmt_sample_rate(as_int(p.get("hz")).unwrap_or(0))}),
        "formatChannels" => json!({"text": fmt_channels(as_int(p.get("channels")).unwrap_or(0))}),
        "formatExtension" => json!({"text": fmt_ext(s(p, "extension"))}),
        "formatYear" => { let y = as_int(p.get("year")).unwrap_or(0); json!({"text": if y > 0 { y.to_string() } else { "—".into() }}) }
        "formatTrackNumber" => json!({"text": fmt_track_no(as_int(p.get("number")).unwrap_or(0))}),
        "formatDateTime" => json!({"text": fmt_datetime_offset(as_int(p.get("ms")).unwrap_or(0), as_int(p.get("offsetMin")).unwrap_or(0))}),
        "formatInfoText" => json!({"text": fmt_info(s(p, "value"))}),
        "formatLyrics" => json!({"text": if p.get("hasLyrics").and_then(|v| v.as_bool()).unwrap_or(false) { "有可用歌词" } else { "未找到歌词" }}),
        _ => json!({"error": format!("unknown_action: {}", action)}),
    }
}

pub(crate) fn fnv1a_utf16(s: &str) -> u32 {
    let mut hash: u32 = 0x811C9DC5;
    for unit in s.encode_utf16() {
        hash ^= unit as u32;
        hash = hash.wrapping_mul(0x01000193);
    }
    hash & 0x7FFFFFFF
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn m3u_build_parse_and_name() {
        let text = handle("m3uBuild", &json!({"tracks": [{"path": r"D:\M\a.flac", "durationMs": 123400, "artists": ["林火", " ", "阿青"], "title": "夜航"}]}))["text"].as_str().unwrap().to_string();
        assert!(text.starts_with("#EXTM3U\n#EXTINF:123,林火 / 阿青 - 夜航\n"));
        let parsed = handle("m3uParse", &json!({"text": "\u{feff}#EXTINF:65,林火 - 夜航\r\n./a.flac\n# comment\nhttp://x/a.mp3\nb.txt\n", "baseDir": r"D:\M", "isWindows": true}));
        let e = parsed["entries"].as_array().unwrap();
        assert_eq!(e.len(), 1);
        assert_eq!(e[0]["path"], r"D:\M\a.flac");
        assert_eq!(e[0]["durationMs"], 65000);
        assert_eq!(e[0]["artist"], "林火");
        assert_eq!(handle("m3uFileNameFor", &json!({"name": "a/b:c*?\"<>|"}))["name"], "a_b_c______.m3u8");
        let uri = handle("m3uParse", &json!({"text": "file:///home/u/a%20b.flac\n", "baseDir": "/x", "isWindows": false}));
        assert_eq!(uri["entries"][0]["path"], "/home/u/a b.flac");
    }

    #[test]
    fn resume_roundtrip_and_rules() {
        let pt = handle("resumeMake", &json!({"path": "D:/M/a.flac", "posMs": 5000, "durMs": 100000, "title": "夜航", "artist": "林火", "savedAtMs": 100, "queuePaths": ["D:/M/a.flac", "D:/M/b.flac"], "queueIndex": 9}))["point"].clone();
        assert_eq!(pt["queueIndex"], 0);
        assert_eq!(handle("resumeWorth", &json!({"point": pt}))["worth"], true);
        let j = handle("resumeToJson", &json!({"point": pt}))["json"].clone();
        assert_eq!(j["schema"], 2);
        assert_eq!(handle("resumeFromJson", &json!({"raw": j}))["point"]["path"], "D:/M/a.flac");
        let wrapped = handle("resumeListToJson", &json!({"points": [pt.clone()]}));
        assert_eq!(&wrapped["json"]["schema"], 3);
        assert_eq!(handle("resumeListFromJson", &json!({"raw": wrapped["json"]}))["points"].as_array().unwrap().len(), 1);
        assert_eq!(handle("resumeFromJson", &json!({"raw": {"schema": 1, "path": " /a ", "pos": "3000"}}))["point"]["posMs"], 3000);
        let list = handle("resumeUpsert", &json!({"list": [], "point": pt}))["list"].clone();
        assert_eq!(handle("resumeUpsert", &json!({"list": list, "point": pt}))["list"].as_array().unwrap().len(), 1);
        assert_eq!(handle("resumeRemove", &json!({"list": list, "point": pt}))["list"].as_array().unwrap().len(), 0);
    }

    #[test]
    fn details_and_quality() {
        let t = json!({"title": "夜航", "artists": ["林火"], "album": "", "year": 2026, "trackNo": 1, "durationMs": 3723000, "hasLyrics": true, "extension": ".flac", "bitrate": 1411200, "sampleRate": 44100, "channels": 2, "sizeBytes": 4823040, "modifiedMs": 0, "fileName": "a.flac", "folder": "D:/M"});
        let b = handle("trackBasicInfo", &json!({"track": t}))["entries"].as_array().unwrap().clone();
        assert_eq!(b.len(), 10);
        assert_eq!(b[5]["value"], "2026");
        assert_eq!(b[8]["value"], "1:02:03");
        assert_eq!(b[2]["value"], "—");
        let f = handle("trackFileInfo", &json!({"track": t, "offsetMin": 480}))["entries"].as_array().unwrap().clone();
        assert_eq!(f[0]["value"], "FLAC");
        assert_eq!(f[2]["value"], "44.1 kHz");
        assert_eq!(f[3]["value"], "立体声 | 2 声道");
        assert_eq!(f[4]["value"], "4.6 MB");
        assert_eq!(handle("qualityLabel", &json!({"br": 999000}))["label"], "无损 FLAC");
        assert_eq!(handle("qualityLabel", &json!({"br": 100000}))["label"], "标准 128K");
        assert_eq!(handle("qualityShortLabel", &json!({"br": 192000}))["label"], "较高");
    }

    #[test]
    fn cover_bindings_write_and_merge_rules() {
        let encoded = handle("coverBindingsEncode", &json!({"bindings": {
            " B ": " /c/2.jpg ", "a": "/c/1.jpg", "empty": " ", "n": 1
        }}));
        let raw = encoded["raw"].as_str().unwrap();
        assert_eq!(raw, r#"{"a":"/c/1.jpg","b":"/c/2.jpg"}"#);
        let decoded = handle("coverBindingsDecode", &json!({"raw": raw}));
        assert_eq!(decoded["bindings"]["a"], "/c/1.jpg");
        assert!(handle("coverBindingsDecode", &json!({"raw": "bad"}))["bindings"].as_object().unwrap().is_empty());
        let root = std::env::temp_dir().join(format!("music_cover_test_{}", std::process::id()));
        let _ = fs::remove_dir_all(&root);
        let cover_dir = root.join("covers");
        let first = handle("coverWriteMatched", &json!({
            "audioPath": " A.flac ", "bytesBase64": "aGVsbG8=", "mimeOrPath": "image/PNG",
            "coverDir": cover_dir.to_string_lossy()
        }));
        let first_path = first["path"].as_str().unwrap().to_string();
        assert!(first_path.ends_with(".png"));
        assert_eq!(fs::read(&first_path).unwrap(), b"hello");
        let second = handle("coverWriteMatched", &json!({
            "audioPath": "A.flac", "bytesBase64": "d29ybGQ=", "mimeOrPath": "cover.webp",
            "coverDir": cover_dir.to_string_lossy(), "oldPath": first_path
        }));
        let second_path = second["path"].as_str().unwrap().to_string();
        assert!(second_path.ends_with(".webp"));
        assert_eq!(second["deletedOld"], true);
        assert!(!Path::new(&first_path).exists());
        assert_eq!(handle("fileExists", &json!({"path": second_path}))["exists"], true);
        assert_eq!(handle("coverWriteMatched", &json!({"audioPath": "", "bytesBase64": "x"}))["path"], "");
        let previous = json!({"sourceId": "local", "coverPath": "/old.jpg"});
        let refreshed = json!({"sourceId": "", "coverPath": "/scan.jpg", "name": "A"});
        let merged = handle("mergeRefreshedTrack", &json!({
            "previous": previous, "refreshed": refreshed, "coverBinding": second_path
        }));
        assert_eq!(merged["track"]["sourceId"], "local");
        assert_eq!(merged["track"]["coverPath"], second_path);
        let merged2 = handle("mergeRefreshedTrack", &json!({
            "previous": previous, "refreshed": refreshed, "coverBinding": "/missing/x.jpg"
        }));
        assert_eq!(merged2["track"]["coverPath"], "/scan.jpg");
        let _ = fs::remove_dir_all(&root);
    }

    #[test]
    fn local_scan_delete_cleanup_and_stat() {
        let root = std::env::temp_dir().join(format!("music_library_io_test_{}", std::process::id()));
        let _ = fs::remove_dir_all(&root);
        let music = root.join("Music");
        let covers = root.join("covers");
        let target = music.join("target");
        fs::create_dir_all(&target).unwrap();
        fs::create_dir_all(&covers).unwrap();
        let a = music.join("A - Song.flac");
        let b = music.join("B.mp3");
        fs::write(&a, b"flac").unwrap();
        fs::write(&b, b"mp3").unwrap();
        fs::write(music.join("A - Song.lrc"), b"[00:00.00]x").unwrap();
        fs::write(music.join("A - Song.jpg"), b"jpg").unwrap();
        fs::write(music.join("A - Song.music.json"), b"{}").unwrap();
        fs::write(target.join("ignored.flac"), b"x").unwrap();
        let listed = handle("scanListFiles", &json!({"roots": [music.to_string_lossy()], "isAndroid": false}));
        let files = listed["files"].as_array().unwrap();
        assert_eq!(files.len(), 2);
        assert!(files.iter().all(|f| !f["key"].as_str().unwrap().contains("ignored")));
        let stat = handle("localFileStat", &json!({"path": a.to_string_lossy()}));
        assert_eq!(stat["exists"], true);
        assert_eq!(stat["sizeBytes"], 4);
        let kept = handle("deleteLocalTrack", &json!({
            "path": a.to_string_lossy(), "keepPaths": [], "coverDir": covers.to_string_lossy(), "coverPath": ""
        }));
        assert_eq!(kept["deleted"].as_str().unwrap(), a.to_string_lossy());
        assert_eq!(kept["sidecarRemoved"], 3);
        assert!(!a.exists());
        assert!(!music.join("A - Song.lrc").exists());
        assert!(!music.join("A - Song.jpg").exists());
        assert!(!music.join("A - Song.music.json").exists());
        let c1 = covers.join("one.jpg");
        let c2 = covers.join("two.jpg");
        fs::write(&c1, b"1").unwrap();
        fs::write(&c2, b"2").unwrap();
        let cleaned = handle("cleanupUnusedCovers", &json!({"coverDir": covers.to_string_lossy(), "usedCovers": ["one.jpg"]}));
        assert!(cleaned["ok"].as_bool().unwrap_or(true));
        assert!(c1.exists());
        assert!(!c2.exists());
        let _ = fs::remove_dir_all(&root);
    }
}
