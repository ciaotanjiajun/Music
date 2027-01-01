//! 歌词核心：LRC / QRC / YRC 解析、翻译与罗马音合并、逐词时间与整句高亮判定、偏移。

use serde::{Deserialize, Serialize};
use serde_json::{json, Value};
use std::collections::HashMap;
use std::fs;
use std::path::Path;

fn decode_lyric_bytes(bytes: &[u8]) -> String {
    if bytes.is_empty() { return String::new(); }
    if bytes.len() >= 2 && bytes[0] == 0xFF && bytes[1] == 0xFE {
        return utf16_units(&bytes[2..], true);
    }
    if bytes.len() >= 2 && bytes[0] == 0xFE && bytes[1] == 0xFF {
        return utf16_units(&bytes[2..], false);
    }
    if bytes.len() >= 3 && bytes[0] == 0xEF && bytes[1] == 0xBB && bytes[2] == 0xBF {
        return String::from_utf8_lossy(&bytes[3..]).to_string();
    }
    String::from_utf8_lossy(bytes).to_string()
}

fn utf16_units(bytes: &[u8], little: bool) -> String {
    let mut units = Vec::with_capacity(bytes.len() / 2);
    let mut i = 0;
    while i + 1 < bytes.len() {
        let (a, b) = (bytes[i] as u16, bytes[i + 1] as u16);
        units.push(if little { a | (b << 8) } else { (a << 8) | b });
        i += 2;
    }
    String::from_utf16_lossy(&units)
}

fn read_lyric_file_result(path: &str) -> Value {
    let p = path.trim();
    if p.is_empty() { return json!({"issue": "emptyPath", "text": "", "sizeBytes": 0}); }
    if !is_supported_lyric_path(p) { return json!({"issue": "unsupportedFormat", "text": "", "sizeBytes": 0}); }
    let meta = match fs::metadata(p) {
        Ok(m) => m,
        Err(_) => {
            let issue = if Path::new(p).exists() { "unreadable" } else { "missingFile" };
            return json!({"issue": issue, "text": "", "sizeBytes": 0});
        }
    };
    if meta.is_dir() { return json!({"issue": "isDirectory", "text": "", "sizeBytes": 0}); }
    let size = meta.len() as i64;
    if size == 0 { return json!({"issue": "emptyFile", "text": "", "sizeBytes": 0}); }
    if size > 2 * 1024 * 1024 { return json!({"issue": "tooLarge", "text": "", "sizeBytes": size}); }
    let bytes = match fs::read(p) { Ok(b) => b, Err(_) => return json!({"issue": "unreadable", "text": "", "sizeBytes": 0}) };
    if bytes.len() as i64 > 2 * 1024 * 1024 { return json!({"issue": "tooLarge", "text": "", "sizeBytes": bytes.len()}); }
    let text = decode_lyric_bytes(&bytes);
    if text.trim().is_empty() { return json!({"issue": "blankText", "text": "", "sizeBytes": bytes.len()}); }
    json!({"issue": "none", "text": text, "sizeBytes": bytes.len()})
}

fn read_lossy_text(path: &str) -> String {
    fs::read(path).map(|b| String::from_utf8_lossy(&b).to_string()).unwrap_or_default()
}

fn aux_lyric_text(audio_path: &str, kind: &str) -> String {
    let path = audio_path.trim();
    if path.is_empty() { return String::new(); }
    let idx = path.rfind(|c| c == '/' || c == '\\').map(|i| i + 1).unwrap_or(0);
    let name = &path[idx..];
    let dot = match name.rfind('.') { Some(d) if d > 0 => d, _ => return String::new() };
    let stem = &path[..path.len() - (name.len() - dot)];
    read_lossy_text(&format!("{}.{}.lrc", stem, kind))
}

#[derive(Debug, Clone, Serialize, Deserialize, PartialEq)]
pub struct LyricWord {
    pub start_ms: i64,
    pub end_ms: i64,
    pub text: String,
}

#[derive(Debug, Clone, Serialize, Deserialize, PartialEq)]
pub struct LyricLine {
    pub time_ms: i64,
    pub duration_ms: i64,
    pub text: String,
    pub translation: Option<String>,
    pub romaji: Option<String>,
    pub words: Vec<LyricWord>,
}

#[derive(Debug, Clone, Serialize, Deserialize, Default)]
pub struct LyricDoc {
    pub lines: Vec<LyricLine>,
    pub offset_ms: i64,
    pub has_word_timing: bool,
}

fn parse_ts(tag: &str) -> Option<i64> {
    // mm:ss.xxx / mm:ss:xxx / mm:ss
    let mut parts = tag.trim().split(':');
    let m: i64 = parts.next()?.trim().parse().ok()?;
    let rest = parts.next()?;
    let (s, frac) = if let Some(i) = rest.find('.').or_else(|| rest.find(':')) {
        (&rest[..i], &rest[i + 1..])
    } else {
        (rest, "")
    };
    let sec: i64 = s.trim().parse().ok()?;
    let mut ms = 0i64;
    if !frac.is_empty() {
        let digits: String = frac.chars().filter(|c| c.is_ascii_digit()).take(3).collect();
        let val: i64 = digits.parse().unwrap_or(0);
        ms = match digits.len() {
            1 => val * 100,
            2 => val * 10,
            _ => val,
        };
    }
    Some(m * 60_000 + sec * 1000 + ms)
}

fn parse_lrc_lines(raw: &str) -> (Vec<(i64, String)>, i64) {
    let mut out = Vec::new();
    let mut offset = 0i64;
    for line in raw.lines() {
        let line = line.trim();
        if line.is_empty() {
            continue;
        }
        if let Some(v) = line.strip_prefix("[offset:") {
            if let Some(num) = v.split(']').next() {
                offset = num.trim().parse().unwrap_or(0);
            }
            continue;
        }
        let mut rest = line;
        let mut tags = Vec::new();
        while rest.starts_with('[') {
            if let Some(end) = rest.find(']') {
                let tag = &rest[1..end];
                if let Some(ms) = parse_ts(tag) {
                    tags.push(ms);
                    rest = &rest[end + 1..];
                } else {
                    break;
                }
            } else {
                break;
            }
        }
        for t in tags {
            out.push((t, rest.trim().to_string()));
        }
    }
    out.sort_by_key(|(t, _)| *t);
    (out, offset)
}

fn parse_word_line_safe(text: &str) -> Vec<LyricWord> {
    let mut words = Vec::new();
    let mut pos = 0usize;
    while let Some(rel) = text[pos..].find('(') {
        let start_idx = pos + rel;
        let Some(close_rel) = text[start_idx + 1..].find(')') else {
            break;
        };
        let end_idx = start_idx + 1 + close_rel;
        let body = &text[start_idx + 1..end_idx];
        let mut it = body.splitn(3, ',');
        let st: Option<i64> = it.next().and_then(|v| v.trim().parse().ok());
        let du: Option<i64> = it.next().and_then(|v| v.trim().parse().ok());
        let word = it.next().unwrap_or("").to_string();
        if let (Some(st), Some(du)) = (st, du) {
            words.push(LyricWord {
                start_ms: st,
                end_ms: st + du.max(0),
                text: word,
            });
        }
        pos = end_idx + 1;
    }
    words
}

fn parse_timed_doc(raw: &str) -> Option<LyricDoc> {
    let mut lines = Vec::new();
    for raw_line in raw.lines() {
        let line = raw_line.trim();
        if !line.starts_with('[') {
            continue;
        }
        let close = line.find(']')?;
        let head = &line[1..close];
        let mut hp = head.split(',');
        let start: i64 = hp.next()?.trim().parse().ok()?;
        let dur: i64 = hp.next().and_then(|v| v.trim().parse().ok()).unwrap_or(0);
        let body = &line[close + 1..];
        let words = parse_word_line_safe(body);
        if words.is_empty() {
            continue;
        }
        let plain: String = words.iter().map(|w| w.text.as_str()).collect();
        lines.push(LyricLine {
            time_ms: start,
            duration_ms: dur,
            text: plain,
            translation: None,
            romaji: None,
            words,
        });
    }
    if lines.is_empty() {
        return None;
    }
    lines.sort_by_key(|l| l.time_ms);
    Some(LyricDoc {
        lines,
        offset_ms: 0,
        has_word_timing: true,
    })
}

pub fn parse(raw: &str) -> LyricDoc {
    if let Some(doc) = parse_timed_doc(raw) {
        return doc;
    }
    let (pairs, offset) = parse_lrc_lines(raw);
    let mut lines: Vec<LyricLine> = pairs
        .into_iter()
        .map(|(t, text)| LyricLine {
            time_ms: t,
            duration_ms: 0,
            text,
            translation: None,
            romaji: None,
            words: Vec::new(),
        })
        .collect();
    for i in 0..lines.len() {
        if i + 1 < lines.len() && lines[i].duration_ms == 0 {
            lines[i].duration_ms = (lines[i + 1].time_ms - lines[i].time_ms).max(0);
        }
    }
    LyricDoc {
        lines,
        offset_ms: offset,
        has_word_timing: false,
    }
}

fn merge_by_time(doc: &mut LyricDoc, raw: &str, romaji: bool) {
    let (pairs, _) = parse_lrc_lines(raw);
    let mut map: HashMap<i64, String> = HashMap::new();
    for (t, text) in pairs {
        if !text.is_empty() {
            map.insert(t, text);
        }
    }
    for l in &mut doc.lines {
        if let Some(v) = map.get(&l.time_ms) {
            if romaji {
                l.romaji = Some(v.clone());
            } else {
                l.translation = Some(v.clone());
            }
        }
    }
}

pub fn merge_translation(doc: &mut LyricDoc, raw: &str) {
    merge_by_time(doc, raw, false)
}

pub fn merge_romaji(doc: &mut LyricDoc, raw: &str) {
    merge_by_time(doc, raw, true)
}

pub fn active_line(doc: &LyricDoc, position_ms: i64) -> i64 {
    let pos = position_ms - doc.offset_ms;
    let mut active = -1i64;
    for (i, l) in doc.lines.iter().enumerate() {
        if l.time_ms <= pos {
            active = i as i64;
        } else {
            break;
        }
    }
    active
}

pub fn active_word(doc: &LyricDoc, line_index: i64, position_ms: i64) -> i64 {
    if line_index < 0 {
        return -1;
    }
    let pos = position_ms - doc.offset_ms;
    let Some(line) = doc.lines.get(line_index as usize) else {
        return -1;
    };
    if line.words.is_empty() {
        return -1;
    }
    let mut active = -1i64;
    for (i, w) in line.words.iter().enumerate() {
        if w.start_ms <= pos {
            active = i as i64;
        } else {
            break;
        }
    }
    active
}

pub fn snapshot(doc: &LyricDoc, position_ms: i64) -> Value {
    let line_idx = active_line(doc, position_ms);
    let word_idx = active_word(doc, line_idx, position_ms);
    json!({
        "lines": doc.lines,
        "offsetMs": doc.offset_ms,
        "hasWordTiming": doc.has_word_timing,
        "positionMs": position_ms,
        "activeLine": line_idx,
        "activeWord": word_idx,
        "activeText": if line_idx >= 0 { doc.lines[line_idx as usize].text.clone() } else { String::new() },
        "activeTranslation": if line_idx >= 0 { doc.lines[line_idx as usize].translation.clone() } else { None },
        "activeRomaji": if line_idx >= 0 { doc.lines[line_idx as usize].romaji.clone() } else { None },
    })
}

pub fn normalize_font(raw: f64) -> f64 {
    if !raw.is_finite() {
        return 17.0;
    }
    raw.clamp(14.0, 30.0).round()
}

pub fn normalize_offset(raw: Option<i64>) -> i64 {
    raw.unwrap_or(0).clamp(-10000, 10000)
}

fn offset_seconds(ms: i64) -> String {
    format!("{:.1}", (ms.abs() as f64) / 1000.0)
}

pub fn offset_label(ms: i64) -> String {
    if ms == 0 {
        return "0.0s".into();
    }
    let sec = offset_seconds(ms);
    if ms > 0 {
        format!("+{}s", sec)
    } else {
        format!("-{}s", sec)
    }
}

pub fn offset_description(ms: i64) -> String {
    if ms == 0 {
        return "按原时间轴".into();
    }
    let sec = offset_seconds(ms);
    if ms > 0 {
        format!("歌词延后 {} 秒", sec)
    } else {
        format!("歌词提前 {} 秒", sec)
    }
}

fn parse_offset_ms_full(lrc: &str) -> i64 {
    for raw in lrc.split('\n') {
        let lower = raw.to_ascii_lowercase();
        let Some(start) = lower.find("[offset") else { continue; };
        let Some(colon_rel) = lower[start..].find(':') else { continue; };
        let colon = start + colon_rel;
        let Some(close_rel) = lower[colon..].find(']') else { continue; };
        let close = colon + close_rel;
        let inner = raw[colon + 1..close].trim();
        if let Ok(v) = inner.parse::<i64>() {
            return v;
        }
        return 0;
    }
    0
}

fn shift_lrc_time_ms(time_ms: i64, offset_ms: i64) -> i64 {
    if offset_ms == 0 {
        return time_ms;
    }
    (time_ms - offset_ms).max(0)
}

/// 扫描一行里的 `[mm:ss(.|:)frac]` 时间标签，返回 (起始字节, 结束字节, 毫秒)。
fn scan_lrc_tags(raw: &str) -> Vec<(usize, usize, i64)> {
    let bytes = raw.as_bytes();
    let mut out = Vec::new();
    let mut i = 0usize;
    while i < bytes.len() {
        if bytes[i] != b'[' {
            i += 1;
            continue;
        }
        let mut p = i + 1;
        let Some((min, np)) = read_digits(bytes, p, 1, 2) else { i += 1; continue; };
        p = np;
        if p >= bytes.len() || bytes[p] != b':' {
            i += 1;
            continue;
        }
        p += 1;
        let Some((sec, np2)) = read_digits(bytes, p, 2, 2) else { i += 1; continue; };
        p = np2;
        let mut frac = 0i64;
        if p < bytes.len() && (bytes[p] == b'.' || bytes[p] == b':') {
            p += 1;
            let Some((f, np3)) = read_digits(bytes, p, 1, 3) else { i += 1; continue; };
            let len = np3 - p;
            frac = match len {
                1 => f * 100,
                2 => f * 10,
                _ => f,
            };
            p = np3;
        }
        if p >= bytes.len() || bytes[p] != b']' {
            i += 1;
            continue;
        }
        out.push((i, p + 1, min * 60_000 + sec * 1000 + frac));
        i = p + 1;
    }
    out
}

fn read_digits(bytes: &[u8], start: usize, min: usize, max: usize) -> Option<(i64, usize)> {
    let mut p = start;
    let mut value = 0i64;
    while p < bytes.len() && p - start < max && bytes[p].is_ascii_digit() {
        value = value * 10 + (bytes[p] - b'0') as i64;
        p += 1;
    }
    let count = p - start;
    if count < min || count > max {
        return None;
    }
    Some((value, p))
}

fn by_time_full(raw: &str) -> Vec<(i64, String)> {
    let mut out: Vec<(i64, String)> = Vec::new();
    if raw.trim().is_empty() {
        return out;
    }
    for line in parse_lrc_full(raw, &[], &[], 0) {
        let at = line.0;
        let text = line.1;
        if let Some(existing) = out.iter_mut().find(|(t, _)| *t == at) {
            existing.1 = text;
        } else {
            out.push((at, text));
        }
    }
    out
}

fn near_text(pairs: &[(i64, String)], ms: i64, tolerance: i64) -> String {
    let mut best_diff = tolerance + 1;
    let mut best = String::new();
    for (t, text) in pairs {
        let diff = (*t - ms).abs();
        if diff <= tolerance && diff < best_diff {
            best_diff = diff;
            best = text.clone();
        }
    }
    best
}

fn parse_lrc_full(
    lrc: &str,
    trans: &[(i64, String)],
    romaji: &[(i64, String)],
    offset_ms: i64,
) -> Vec<(i64, String, String, String)> {
    let mut lines: Vec<(i64, String, String, String)> = Vec::new();
    for raw in lrc.split('\n') {
        let tags = scan_lrc_tags(raw);
        if tags.is_empty() {
            continue;
        }
        let last_end = tags.last().map(|t| t.1).unwrap_or(0);
        let text = raw.get(last_end..).unwrap_or("").trim().to_string();
        if text.is_empty() {
            continue;
        }
        for (_, _, at) in &tags {
            let tr = trans
                .iter()
                .find(|(t, _)| t == at)
                .map(|(_, v)| v.clone())
                .unwrap_or_else(|| near_text(trans, *at, 80));
            let ro = romaji
                .iter()
                .find(|(t, _)| t == at)
                .map(|(_, v)| v.clone())
                .unwrap_or_else(|| near_text(romaji, *at, 80));
            lines.push((shift_lrc_time_ms(*at, offset_ms), text.clone(), tr, ro));
        }
    }
    lines.sort_by_key(|l| l.0);
    lines
}

struct FullWord {
    start_ms: i64,
    duration_ms: i64,
    text: String,
}

struct FullYrcLine {
    time_ms: i64,
    source_start_ms: i64,
    duration_ms: i64,
    text: String,
    words: Vec<FullWord>,
}

struct RawWordToken {
    start: usize,
    end: usize,
    content_end: usize,
    start_ms: i64,
    duration_ms: i64,
}

fn scan_yrc_words(rest: &str) -> Vec<RawWordToken> {
    let bytes = rest.as_bytes();
    let mut out = Vec::new();
    let mut i = 0usize;
    while i < bytes.len() {
        if bytes[i] != b'(' {
            i += 1;
            continue;
        }
        let mut p = i + 1;
        let Some((start_ms, np)) = read_digits(bytes, p, 1, 18) else { i += 1; continue; };
        p = np;
        if p >= bytes.len() || bytes[p] != b',' {
            i += 1;
            continue;
        }
        p += 1;
        let Some((dur_ms, np2)) = read_digits(bytes, p, 1, 18) else { i += 1; continue; };
        p = np2;
        if p < bytes.len() && bytes[p] == b',' {
            p += 1;
            while p < bytes.len() && bytes[p] != b')' {
                p += 1;
            }
        }
        if p >= bytes.len() || bytes[p] != b')' {
            i += 1;
            continue;
        }
        out.push(RawWordToken {
            start: i,
            end: p + 1,
            content_end: p + 1,
            start_ms,
            duration_ms: dur_ms,
        });
        i = p + 1;
    }
    out
}

fn parse_yrc_full(raw: &str) -> Vec<FullYrcLine> {
    if raw.trim().is_empty() {
        return Vec::new();
    }
    let mut out = Vec::new();
    for raw_line in raw.split('\n') {
        let line = raw_line.replace('\r', "").trim().to_string();
        if line.is_empty() {
            continue;
        }
        let bytes = line.as_bytes();
        if bytes.first() != Some(&b'[') {
            continue;
        }
        let Some((line_start, p1)) = read_digits(bytes, 1, 1, 18) else { continue; };
        if p1 >= bytes.len() || bytes[p1] != b',' {
            continue;
        }
        let Some((line_dur, p2)) = read_digits(bytes, p1 + 1, 1, 18) else { continue; };
        if p2 >= bytes.len() || bytes[p2] != b']' {
            continue;
        }
        let rest = &line[p2 + 1..];
        let matches = scan_yrc_words(rest);
        if matches.is_empty() {
            let text = rest.trim().to_string();
            if text.is_empty() {
                continue;
            }
            out.push(FullYrcLine {
                time_ms: line_start,
                source_start_ms: line_start,
                duration_ms: line_dur,
                text: text.clone(),
                words: vec![FullWord { start_ms: line_start, duration_ms: line_dur, text }],
            });
            continue;
        }
        let mut raw_words: Vec<FullWord> = Vec::new();
        let first = &matches[0];
        if first.start > 0 {
            let leading = &rest[..first.start];
            if !leading.trim().is_empty() {
                raw_words.push(FullWord {
                    start_ms: line_start,
                    duration_ms: line_dur,
                    text: leading.to_string(),
                });
            }
        }
        for (i, m) in matches.iter().enumerate() {
            let text_end = if i + 1 < matches.len() { matches[i + 1].start } else { rest.len() };
            if m.end > text_end || m.end > rest.len() {
                continue;
            }
            raw_words.push(FullWord {
                start_ms: m.start_ms,
                duration_ms: m.duration_ms,
                text: rest[m.end..text_end].to_string(),
            });
        }
        if raw_words.is_empty() {
            continue;
        }
        let full_text: String = raw_words.iter().map(|w| w.text.as_str()).collect();
        let trimmed = full_text.trim();
        if trimmed.is_empty() {
            continue;
        }
        let leading_chars = full_text[..full_text.len() - full_text.trim_start().len()].chars().count();
        let trimmed_chars = trimmed.chars().count();
        let trail_end = leading_chars + trimmed_chars;
        let mut words: Vec<FullWord> = Vec::new();
        let mut cursor = 0usize;
        for w in &raw_words {
            let weight = w.text.chars().count();
            let token_start = cursor;
            let token_end = cursor + weight;
            cursor = token_end;
            let a = token_start.max(leading_chars);
            let b = token_end.min(trail_end);
            if b <= a {
                continue;
            }
            let chars: Vec<char> = w.text.chars().collect();
            let text: String = chars[a - token_start..b - token_start].iter().collect();
            if text.is_empty() {
                continue;
            }
            words.push(FullWord { start_ms: w.start_ms, duration_ms: w.duration_ms, text });
        }
        if words.is_empty() {
            continue;
        }
        let activation = words[0].start_ms;
        let line_end = line_start + line_dur;
        let active_duration = (line_end - activation).max(0);
        out.push(FullYrcLine {
            time_ms: activation,
            source_start_ms: line_start,
            duration_ms: active_duration,
            text: trimmed.to_string(),
            words,
        });
    }
    out.sort_by_key(|l| l.time_ms);
    out
}

fn pick_line_text_full(preferred: &[(i64, String)], fallback: &[(i64, String)], at_ms: i64) -> String {
    if !preferred.is_empty() {
        if let Some((_, v)) = preferred.iter().find(|(t, _)| *t == at_ms) {
            if !v.is_empty() {
                return v.clone();
            }
        }
        let near = near_text(preferred, at_ms, 150);
        if !near.is_empty() {
            return near;
        }
    }
    if fallback.is_empty() {
        return String::new();
    }
    near_text(fallback, at_ms, 400)
}

fn yrc_line_to_value(y: &FullYrcLine, translation: String, romaji: String, offset_ms: i64) -> Value {
    let words: Vec<Value> = y
        .words
        .iter()
        .map(|w| {
            json!({
                "startMs": shift_lrc_time_ms(w.start_ms, offset_ms),
                "durationMs": w.duration_ms,
                "text": w.text,
            })
        })
        .collect();
    json!({
        "timeMs": shift_lrc_time_ms(y.time_ms, offset_ms),
        "durationMs": y.duration_ms,
        "text": y.text,
        "translation": translation,
        "romaji": romaji,
        "words": words,
    })
}

fn parse_lyrics_full(
    lrc: &str,
    translated: &str,
    romaji: &str,
    yrc: &str,
    ytlrc: &str,
    yromalrc: &str,
) -> Vec<Value> {
    let offset_ms = parse_offset_ms_full(lrc);
    let base_trans = by_time_full(translated);
    let base_roma = by_time_full(romaji);
    let base = parse_lrc_full(lrc, &base_trans, &base_roma, offset_ms);
    let yrc_lines = parse_yrc_full(yrc);
    if yrc_lines.is_empty() {
        return base
            .into_iter()
            .map(|(time_ms, text, translation, romaji)| {
                json!({
                    "timeMs": time_ms,
                    "text": text,
                    "translation": translation,
                    "romaji": romaji,
                    "words": [],
                })
            })
            .collect();
    }
    let yt = by_time_full(ytlrc);
    let yr = by_time_full(yromalrc);
    let mut out: Vec<Value> = Vec::new();
    for y in &yrc_lines {
        let at = y.source_start_ms;
        let translation = pick_line_text_full(&yt, &base_trans, at);
        let romaji = pick_line_text_full(&yr, &base_roma, at);
        out.push(yrc_line_to_value(y, translation, romaji, offset_ms));
    }
    const COVER_WINDOW_MS: i64 = 400;
    const SAME_TEXT_WINDOW_MS: i64 = 2500;
    let norm = |s: &str| -> String { s.chars().filter(|c| !c.is_whitespace()).collect() };
    for (b_time, b_text, b_tr, b_ro) in base {
        let b_norm = norm(&b_text);
        let covered = yrc_lines.iter().any(|y| {
            let y_source_at = shift_lrc_time_ms(y.source_start_ms, offset_ms);
            let diff = (y_source_at - b_time).abs();
            if diff <= COVER_WINDOW_MS {
                return true;
            }
            diff <= SAME_TEXT_WINDOW_MS && norm(&y.text) == b_norm
        });
        if !covered {
            out.push(json!({
                "timeMs": b_time,
                "text": b_text,
                "translation": b_tr,
                "romaji": b_ro,
                "words": [],
            }));
        }
    }
    out.sort_by_key(|l| l.get("timeMs").and_then(|v| v.as_i64()).unwrap_or(0));
    out
}

fn parse_yrc_only(yrc: &str, translated: &str, romaji: &str, offset_ms: i64) -> Vec<Value> {
    let parsed = parse_yrc_full(yrc);
    if parsed.is_empty() {
        return Vec::new();
    }
    let yt = by_time_full(translated);
    let yr = by_time_full(romaji);
    parsed
        .iter()
        .map(|y| {
            let tr = yt
                .iter()
                .find(|(t, _)| *t == y.source_start_ms)
                .map(|(_, v)| v.clone())
                .unwrap_or_else(|| near_text(&yt, y.source_start_ms, 400));
            let ro = yr
                .iter()
                .find(|(t, _)| *t == y.source_start_ms)
                .map(|(_, v)| v.clone())
                .unwrap_or_else(|| near_text(&yr, y.source_start_ms, 400));
            yrc_line_to_value(y, tr, ro, offset_ms)
        })
        .collect()
}

fn line_progress_value(payload: &Value) -> f64 {
    let position_us = payload
        .get("positionUs")
        .and_then(|v| v.as_i64())
        .or_else(|| payload.get("positionMs").and_then(|v| v.as_i64()).map(|v| v * 1000))
        .unwrap_or(0);
    let words = payload.get("words").and_then(|v| v.as_array()).cloned().unwrap_or_default();
    let weights: Vec<i64> = words
        .iter()
        .map(|w| w.get("text").and_then(|v| v.as_str()).unwrap_or("").chars().count() as i64)
        .collect();
    let total: i64 = weights.iter().sum();
    if total <= 0 {
        return 0.0;
    }
    let mut before = 0i64;
    for (i, word) in words.iter().enumerate() {
        let weight = weights[i];
        if weight <= 0 {
            continue;
        }
        let start_ms = word.get("startMs").and_then(|v| v.as_i64()).unwrap_or(0);
        let dur_ms = word.get("durationMs").and_then(|v| v.as_i64()).unwrap_or(0);
        let start_us = start_ms * 1000;
        let dur_us = dur_ms * 1000;
        let end_us = start_us + dur_us;
        if position_us >= end_us {
            before += weight;
            continue;
        }
        if position_us <= start_us {
            return (before as f64 / total as f64).clamp(0.0, 1.0);
        }
        let fraction = if dur_us <= 0 {
            1.0
        } else {
            ((position_us - start_us) as f64 / dur_us as f64).clamp(0.0, 1.0)
        };
        return ((before as f64 + weight as f64 * fraction) / total as f64).clamp(0.0, 1.0);
    }
    1.0
}

pub fn handle(action: &str, payload: &Value) -> Value {
    let raw = payload.get("raw").and_then(|v| v.as_str()).unwrap_or("");
    match action {
        "parseLyrics" => {
            let lrc = payload.get("lrc").and_then(|v| v.as_str()).unwrap_or("");
            let translated = payload.get("translated").and_then(|v| v.as_str()).unwrap_or("");
            let romaji = payload.get("romaji").and_then(|v| v.as_str()).unwrap_or("");
            let yrc = payload.get("yrc").and_then(|v| v.as_str()).unwrap_or("");
            let ytlrc = payload.get("ytlrc").and_then(|v| v.as_str()).unwrap_or("");
            let yromalrc = payload.get("yromalrc").and_then(|v| v.as_str()).unwrap_or("");
            json!({"lines": parse_lyrics_full(lrc, translated, romaji, yrc, ytlrc, yromalrc)})
        }
        "parseYrc" => {
            let yrc = payload.get("yrc").and_then(|v| v.as_str()).unwrap_or("");
            let translated = payload.get("translated").and_then(|v| v.as_str()).unwrap_or("");
            let romaji = payload.get("romaji").and_then(|v| v.as_str()).unwrap_or("");
            let offset_ms = payload.get("offsetMs").and_then(|v| v.as_i64()).unwrap_or(0);
            json!({"lines": parse_yrc_only(yrc, translated, romaji, offset_ms)})
        }
        "parseOffsetMs" => json!({"offsetMs": parse_offset_ms_full(raw)}),
        "lineProgress" => json!({"progress": line_progress_value(payload)}),
        "parse" => {
            let mut doc = parse(raw);
            if let Some(t) = payload.get("translation").and_then(|v| v.as_str()) {
                merge_translation(&mut doc, t);
            }
            if let Some(r) = payload.get("romaji").and_then(|v| v.as_str()) {
                merge_romaji(&mut doc, r);
            }
            if let Some(off) = payload.get("offsetMs").and_then(|v| v.as_i64()) {
                doc.offset_ms = off;
            }
            snapshot(&doc, payload.get("positionMs").and_then(|v| v.as_i64()).unwrap_or(0))
        }
        "setOffset" => {
            let mut doc = parse(raw);
            doc.offset_ms = payload.get("offsetMs").and_then(|v| v.as_i64()).unwrap_or(0);
            snapshot(&doc, 0)
        }
        "fontMetrics" => {
            let base = payload.get("base").and_then(|v| v.as_f64()).unwrap_or(17.0);
            let n = normalize_font(base);
            let active = n * 20.0 / 17.0;
            json!({
                "base": n,
                "active": active,
                "translationActive": n * 13.0 / 17.0,
                "translationIdle": n * 11.5 / 17.0,
                "lineExtent": (active * 2.375).round().max(76.0),
                "pageBase": n * 0.88,
                "pageActive": active * 0.88,
                "pageTranslationActive": n * 13.0 / 17.0 * 0.88,
                "pageTranslationIdle": n * 11.5 / 17.0 * 0.88,
                "pageLineExtent": (active * 0.88 * 2.375).round().max(68.0),
                "label": format!("{} px", n.round() as i64),
                "isDefault": n == 17.0
            })
        }
        "normalizeOffset" => {
            let raw = payload.get("offsetMs").and_then(|v| v.as_i64());
            json!({"offsetMs": normalize_offset(raw)})
        }
        "adjustOffset" => {
            let cur = payload.get("current").and_then(|v| v.as_i64()).unwrap_or(0);
            let delta = payload.get("deltaMs").and_then(|v| v.as_i64()).unwrap_or(0);
            json!({"offsetMs": normalize_offset(Some(normalize_offset(Some(cur)) + delta))})
        }
        "offsetLabel" => {
            let ms = normalize_offset(payload.get("offsetMs").and_then(|v| v.as_i64()));
            json!({"text": offset_label(ms)})
        }
        "offsetDescription" => {
            let ms = normalize_offset(payload.get("offsetMs").and_then(|v| v.as_i64()));
            json!({"text": offset_description(ms)})
        }
        "lyricOffsetKey" => {
            let path = payload.get("filePath").and_then(|v| v.as_str()).unwrap_or("");
            let id = payload.get("id").and_then(|v| v.as_i64()).unwrap_or(0);
            json!({"key": if !path.is_empty() { format!("file:{}", path) } else { format!("id:{}", id) }})
        }
        "lyricOffsetsDecode" => {
            let mut offsets = serde_json::Map::new();
            if let Ok(Value::Object(obj)) = serde_json::from_str::<Value>(raw) {
                for (k, v) in obj {
                    let num = match v {
                        Value::Number(n) => n.as_i64().or_else(|| n.as_f64().map(|f| f.round() as i64)),
                        _ => None,
                    };
                    if let Some(n) = num {
                        offsets.insert(k, json!(normalize_offset(Some(n))));
                    }
                }
            }
            json!({"offsets": offsets})
        }
        "lyricOffsetsEncode" => {
            let mut offsets = serde_json::Map::new();
            if let Some(obj) = payload.get("offsets").and_then(|v| v.as_object()) {
                for (k, v) in obj {
                    let n = match v {
                        Value::Number(n) => n.as_i64().or_else(|| n.as_f64().map(|f| f.round() as i64)),
                        _ => None,
                    };
                    if let Some(n) = n {
                        let normalized = normalize_offset(Some(n));
                        if normalized != 0 {
                            offsets.insert(k.clone(), json!(normalized));
                        }
                    }
                }
            }
            json!({"raw": Value::Object(offsets).to_string()})
        }
        "shiftedPosition" => {
            let pos = payload.get("playbackMs").and_then(|v| v.as_i64()).unwrap_or(0);
            let off = normalize_offset(payload.get("offsetMs").and_then(|v| v.as_i64()));
            json!({"positionMs": pos - off})
        }
        "fileIssueMessage" => {
            let issue = payload.get("issue").and_then(|v| v.as_str()).unwrap_or("");
            let msg = match issue {
                "none" => "已设置歌词文件",
                "emptyAudio" => "这首歌没有本地文件，无法关联歌词",
                "emptyPath" => "请选择歌词文件 | .lrc 或 .txt",
                "unsupportedFormat" => "只支持 .lrc 或 .txt 歌词文件",
                "missingFile" => "找不到这个歌词文件",
                "isDirectory" => "选中的是文件夹，不是歌词文件",
                "emptyFile" => "这个歌词文件是空的",
                "tooLarge" => "歌词文件太大 | 不能超过 2 MB",
                "unreadable" => "读不到这个歌词文件 | 请检查权限",
                "blankText" => "这个歌词文件里没有可显示的歌词",
                _ => "",
            };
            json!({ "text": msg })
        }
        "originLabel" => {
            let origin = payload.get("origin").and_then(|v| v.as_str()).unwrap_or("");
            let text = match origin {
                "custom" => "自定义歌词文件",
                "sidecar" => "同名 .lrc",
                "embedded" => "内嵌歌词",
                "none" => "暂无歌词",
                _ => "",
            };
            json!({ "text": text })
        }
        "fileExtension" => json!({ "ext": lyric_file_extension(payload.get("path").and_then(|v| v.as_str()).unwrap_or("")) }),
        "fileName" => json!({ "name": lyric_file_name(payload.get("path").and_then(|v| v.as_str()).unwrap_or("")) }),
        "parentDir" => json!({ "dir": lyric_parent_dir(payload.get("path").and_then(|v| v.as_str()).unwrap_or("")) }),
        "supportedPath" => json!({ "supported": is_supported_lyric_path(payload.get("path").and_then(|v| v.as_str()).unwrap_or("")) }),
        "sidecarPath" => json!({ "path": sidecar_lyric_path(payload.get("path").and_then(|v| v.as_str()).unwrap_or("")) }),
        "readLyricFile" => read_lyric_file_result(payload.get("path").and_then(|v| v.as_str()).unwrap_or("")),
        "readLossyText" => json!({ "text": read_lossy_text(payload.get("path").and_then(|v| v.as_str()).unwrap_or("")) }),
        "decodeLyricBytes" => {
            let bytes: Vec<u8> = payload.get("bytes").and_then(|v| v.as_array()).map(|a| a.iter().filter_map(|x| x.as_u64().map(|n| n as u8)).collect()).unwrap_or_default();
            json!({ "text": decode_lyric_bytes(&bytes) })
        }
        "auxLyricText" => json!({ "text": aux_lyric_text(payload.get("audioPath").and_then(|v| v.as_str()).unwrap_or(""), payload.get("kind").and_then(|v| v.as_str()).unwrap_or("")) }),
        "bindingKey" => json!({ "key": payload.get("path").and_then(|v| v.as_str()).unwrap_or("").trim() }),
        "decodeBindings" => {
            let raw = payload.get("raw").and_then(|v| v.as_str());
            let mut out = serde_json::Map::new();
            if let Some(raw) = raw {
                if !raw.trim().is_empty() {
                    if let Ok(serde_json::Value::Object(map)) = serde_json::from_str::<Value>(raw) {
                        for (k, v) in map {
                            let Some(lyric_raw) = v.as_str() else { continue };
                            let audio_raw = k.as_str();
                            let audio = audio_raw.trim();
                            let lyric = lyric_raw.trim();
                            if audio.is_empty() || lyric.is_empty() || !is_supported_lyric_path(lyric) { continue; }
                            out.insert(audio.to_string(), json!(lyric));
                        }
                    }
                }
            }
            json!({ "bindings": Value::Object(out) })
        }
        "encodeBindings" => {
            let mut out = serde_json::Map::new();
            if let Some(map) = payload.get("bindings").and_then(|v| v.as_object()) {
                let mut keys: Vec<&String> = map.keys().collect();
                keys.sort();
                for k in keys {
                    let audio = k.trim();
                    let lyric = map[k].as_str().unwrap_or("").trim();
                    if audio.is_empty() || lyric.is_empty() || !is_supported_lyric_path(lyric) { continue; }
                    out.insert(audio.to_string(), json!(lyric));
                }
            }
            json!({ "json": Value::Object(out).to_string() })
        }
        "pathForBinding" => {
            let map = payload.get("bindings").and_then(|v| v.as_object());
            let key = payload.get("path").and_then(|v| v.as_str()).unwrap_or("").trim();
            let path = if key.is_empty() { "" } else {
                map.and_then(|m| m.get(key)).and_then(|v| v.as_str()).unwrap_or("")
            };
            json!({ "path": path })
        }
        "withBinding" => {
            let mut out = payload.get("bindings").and_then(|v| v.as_object()).cloned().unwrap_or_default();
            let key = payload.get("audioPath").and_then(|v| v.as_str()).unwrap_or("").trim();
            let lyric = payload.get("lyricPath").and_then(|v| v.as_str()).unwrap_or("").trim();
            if !key.is_empty() && !lyric.is_empty() && is_supported_lyric_path(lyric) {
                out.insert(key.to_string(), json!(lyric));
            }
            json!({ "bindings": Value::Object(out) })
        }
        "withoutBinding" => {
            let mut out = payload.get("bindings").and_then(|v| v.as_object()).cloned().unwrap_or_default();
            let key = payload.get("audioPath").and_then(|v| v.as_str()).unwrap_or("").trim();
            if !key.is_empty() { out.remove(key); }
            json!({ "bindings": Value::Object(out) })
        }
        _ => json!({"error": "unknown lyrics action"}),
    }
}

fn lyric_file_name(path: &str) -> String {
    let p = path.trim();
    if p.is_empty() { return String::new(); }
    let cut = p.rfind(['/', '\\']).map(|i| i as i64).unwrap_or(-1);
    if cut < 0 { p.to_string() } else { p[(cut + 1) as usize..].to_string() }
}

fn lyric_file_extension(path: &str) -> String {
    let name = lyric_file_name(path);
    match name.rfind('.') {
        Some(dot) if dot > 0 && dot + 1 < name.len() => name[dot..].to_lowercase(),
        _ => String::new(),
    }
}

fn is_supported_lyric_path(path: &str) -> bool {
    matches!(lyric_file_extension(path).as_str(), ".lrc" | ".txt")
}

fn lyric_parent_dir(path: &str) -> String {
    let p = path.trim();
    let cut = p.rfind(['/', '\\']).map(|i| i as i64).unwrap_or(-1);
    if cut < 0 { String::new() }
    else if cut == 0 { p[..1].to_string() }
    else { p[..cut as usize].to_string() }
}

fn sidecar_lyric_path(audio_path: &str) -> String {
    let p = audio_path.trim();
    if p.is_empty() { return String::new(); }
    let cut = p.rfind(['/', '\\']).map(|i| i as i64).unwrap_or(-1);
    let name = if cut < 0 { p } else { &p[(cut + 1) as usize..] };
    match name.rfind('.') {
        Some(dot) if dot > 0 => {
            let base = p[..p.len() - name.len() + dot].to_string();
            format!("{}.lrc", base)
        }
        _ => String::new(),
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn lrc_parse_translation_romaji_and_active_line() {
        let raw = "[offset:100]\n[00:01.00]Hello\n[00:03.50]World\n";
        let mut doc = parse(raw);
        assert_eq!(doc.lines.len(), 2);
        assert_eq!(doc.lines[0].time_ms, 1000);
        assert_eq!(doc.lines[1].time_ms, 3500);
        assert_eq!(doc.lines[0].duration_ms, 2500);
        merge_translation(&mut doc, "[00:01.00]你好\n[00:03.50]世界\n");
        merge_romaji(&mut doc, "[00:01.00]haro\n");
        assert_eq!(doc.lines[0].translation.as_deref(), Some("你好"));
        assert_eq!(doc.lines[0].romaji.as_deref(), Some("haro"));
        // offset 100：位置 1100 -> 实际 1000 命中第一句
        assert_eq!(active_line(&doc, 1100), 0);
        assert_eq!(active_line(&doc, 3599), 0);
        assert_eq!(active_line(&doc, 3600), 1);
    }

    #[test]
    fn qrc_yrc_word_timing_and_active_word() {
        let raw = "[1000,2000](0,500,你)(500,700,好)\n[3000,1500](0,300,世)(300,500,界)\n";
        let doc = parse(raw);
        assert!(doc.has_word_timing);
        assert_eq!(doc.lines.len(), 2);
        assert_eq!(doc.lines[0].words.len(), 2);
        assert_eq!(doc.lines[0].text, "你好");
        assert_eq!(active_word(&doc, 0, 1600), 1);
        assert_eq!(active_line(&doc, 3200), 1);
        let snap = snapshot(&doc, 3300);
        assert_eq!(snap["activeLine"], 1);
        assert_eq!(snap["activeWord"], 1);
    }

    #[test]
    fn lyric_file_paths_messages_and_bindings() {
        assert_eq!(lyric_file_extension("C:\\A\\Song.LRC"), ".lrc");
        assert_eq!(lyric_file_name("C:\\A\\Song.LRC"), "Song.LRC");
        assert_eq!(lyric_parent_dir("C:\\A\\Song.LRC"), "C:\\A");
        assert_eq!(lyric_parent_dir("/a.lrc"), "/");
        assert!(is_supported_lyric_path("x.TXT"));
        assert!(!is_supported_lyric_path("x.mp3"));
        assert_eq!(sidecar_lyric_path("C:\\A\\Song.flac"), "C:\\A\\Song.lrc");
        assert_eq!(handle("fileIssueMessage", &json!({"issue":"tooLarge"}))["text"], "歌词文件太大 | 不能超过 2 MB");
        assert_eq!(handle("originLabel", &json!({"origin":"embedded"}))["text"], "内嵌歌词");
        let decoded = handle("decodeBindings", &json!({"raw":"{\" a \":\" b.LRC \",\"\":\"x.lrc\",\"c\":\"d.mp3\"}"}));
        assert_eq!(decoded["bindings"], json!({"a":"b.LRC"}));
        let encoded = handle("encodeBindings", &json!({"bindings":{"b":"2.lrc","a":" 1.lrc ","c":"x.mp3"}}));
        assert_eq!(encoded["json"], "{\"a\":\"1.lrc\",\"b\":\"2.lrc\"}");
        let with = handle("withBinding", &json!({"bindings":{},"audioPath":" a ","lyricPath":" b.lrc "}));
        assert_eq!(with["bindings"], json!({"a":"b.lrc"}));
        let without = handle("withoutBinding", &json!({"bindings":{"a":"b.lrc"},"audioPath":" a "}));
        assert_eq!(without["bindings"], json!({}));
        assert_eq!(handle("pathForBinding", &json!({"bindings":{"a":"b.lrc"},"path":" a "}))["path"], "b.lrc");
    }

    #[test]
    fn lyric_font_metrics_and_clamp() {
        assert_eq!(normalize_font(f64::NAN), 17.0);
        assert_eq!(normalize_font(99.0), 30.0);
        assert_eq!(normalize_font(16.6), 17.0);
        let r = handle("fontMetrics", &json!({"base": 17.0}));
        assert_eq!(r["base"], 17.0);
        assert_eq!(r["active"], 20.0);
        assert_eq!(r["lineExtent"], 76.0);
        assert_eq!(r["pageBase"], 14.96);
        assert_eq!(r["pageLineExtent"], 68.0);
        assert_eq!(r["label"], "17 px");
        assert_eq!(r["isDefault"], true);
        let r = handle("fontMetrics", &json!({"base": 30.0}));
        assert_eq!(r["lineExtent"], 84.0);
        assert_eq!(r["isDefault"], false);
    }

    #[test]
    fn lyric_offset_normalize_label_description_and_shift() {
        assert_eq!(normalize_offset(None), 0);
        assert_eq!(normalize_offset(Some(99999)), 10000);
        assert_eq!(normalize_offset(Some(-99999)), -10000);
        let adjusted = handle("adjustOffset", &json!({"current": 9500, "deltaMs": 1000}));
        assert_eq!(adjusted["offsetMs"], 10000);
        assert_eq!(offset_label(0), "0.0s");
        assert_eq!(offset_label(500), "+0.5s");
        assert_eq!(offset_label(-1000), "-1.0s");
        assert_eq!(offset_description(0), "按原时间轴");
        assert_eq!(offset_description(1500), "歌词延后 1.5 秒");
        assert_eq!(offset_description(-1500), "歌词提前 1.5 秒");
        let shifted = handle("shiftedPosition", &json!({"playbackMs": 5000, "offsetMs": 1200}));
        assert_eq!(shifted["positionMs"], 3800);
        let shifted = handle("shiftedPosition", &json!({"playbackMs": 5000, "offsetMs": -1200}));
        assert_eq!(shifted["positionMs"], 6200);
    }

    #[test]
    fn full_lrc_multiple_tags_translation_near_match_and_offset() {
        let lrc = "[offset:+500]\n[00:01.00][00:03.5]Hello\n[00:05.123]World\n[ar:歌手]\n";
        assert_eq!(handle("parseOffsetMs", &json!({"raw": lrc}))["offsetMs"], 500);
        let lines = handle("parseLyrics", &json!({
            "lrc": lrc,
            "translated": "[00:01.00]你好\n[00:03.53]你好二\n[00:05.10]世界\n",
            "romaji": "[00:01.02]haro\n"
        }))["lines"].clone();
        let arr = lines.as_array().unwrap();
        assert_eq!(arr.len(), 3);
        // 正 offset 让整行提前：1000-500=500；3500-500=3000；5123-500=4623。
        assert_eq!(arr[0]["timeMs"], 500);
        assert_eq!(arr[1]["timeMs"], 3000);
        assert_eq!(arr[2]["timeMs"], 4623);
        assert_eq!(arr[0]["text"], "Hello");
        assert_eq!(arr[1]["text"], "Hello");
        assert_eq!(arr[1]["translation"], "你好二");
        assert_eq!(arr[0]["romaji"], "haro");
        assert_eq!(arr[2]["translation"], "世界");
    }

    #[test]
    fn full_yrc_words_activation_trim_merge_and_fallback_lines() {
        let lrc = "[00:00.00]前奏\n[00:02.00]你好世界\n[00:05.00]普通行\n[00:08.00]未覆盖\n";
        let yrc = "[1500,2000](1500,500,0)你(2000,700,0)好(2700,800,0)世(3500,500,0)界\n\
                   [4000,2500](4000,400,0)普(4400,500,0)通(4900,600,0)行\n";
        let lines = handle("parseLyrics", &json!({
            "lrc": lrc,
            "translated": "[00:02.00]你好世界译\n[00:05.00]普通译\n",
            "ytlrc": "[00:01.50]YRC译文\n",
            "yrc": yrc
        }))["lines"].clone();
        let arr = lines.as_array().unwrap();
        assert_eq!(arr.len(), 4);
        // 按时间排序后：LRC 前奏 0、YRC 1500、YRC 4000、未覆盖 LRC 8000。
        assert_eq!(arr[0]["timeMs"], 0);
        assert_eq!(arr[0]["text"], "前奏");
        // 首词 1500 激活，行起点 1500，行时长 1500+2000-1500=2000。
        assert_eq!(arr[1]["timeMs"], 1500);
        assert_eq!(arr[1]["text"], "你好世界");
        assert_eq!(arr[1]["durationMs"], 2000);
        assert_eq!(arr[1]["translation"], "YRC译文");
        let words = arr[1]["words"].as_array().unwrap();
        assert_eq!(words.len(), 4);
        assert_eq!(words[0]["startMs"], 1500);
        assert_eq!(words[1]["startMs"], 2000);
        assert_eq!(words[1]["durationMs"], 700);
        // LRC 2000 与 LRC 5000 都因文本相同在 2500ms 窗口内被对应 YRC 去重。
        assert_eq!(arr[2]["timeMs"], 4000);
        assert_eq!(arr[2]["text"], "普通行");
        assert_eq!(arr[2]["translation"], "");
        assert_eq!(arr[3]["timeMs"], 8000);
        assert_eq!(arr[3]["text"], "未覆盖");
    }

    #[test]
    fn full_yrc_ignores_leading_spaces_and_computes_word_progress() {
        let lines = handle("parseYrc", &json!({
            "yrc": "[1000,2000]  (1000,500,0)你(1500,500,0)好  \n",
            "translated": "[1000]译",
            "offsetMs": 0
        }))["lines"].clone();
        let arr = lines.as_array().unwrap();
        assert_eq!(arr.len(), 1);
        assert_eq!(arr[0]["text"], "你好");
        let words = arr[0]["words"].as_array().unwrap();
        assert_eq!(words[0]["text"], "你");
        assert_eq!(words[1]["text"], "好");
        let r = handle("lineProgress", &json!({
            "positionUs": 1_750_000,
            "words": [
                {"startMs": 1000, "durationMs": 1000, "text": "ab"},
                {"startMs": 2000, "durationMs": 1000, "text": "cd"}
            ]
        }));
        assert!((r["progress"].as_f64().unwrap() - 0.375).abs() < 1e-9);
        let full = handle("lineProgress", &json!({"positionUs": 1000, "words": []}));
        assert_eq!(full["progress"], 0.0);
        let done = handle("lineProgress", &json!({
            "positionUs": 9_000_000,
            "words": [{"startMs": 0, "durationMs": 1000, "text": "ab"}]
        }));
        assert_eq!(done["progress"], 1.0);
    }

    #[test]
    fn lyric_offset_persistence_key_and_codec_rules() {
        assert_eq!(handle("lyricOffsetKey", &json!({"filePath": "D:/a.flac", "id": 1}))["key"], "file:D:/a.flac");
        assert_eq!(handle("lyricOffsetKey", &json!({"filePath": "", "id": 7}))["key"], "id:7");
        let encoded = handle("lyricOffsetsEncode", &json!({"offsets": {
            "file:a": 150.4, "id:1": 99999, "id:2": 0, "bad": "x"
        }}));
        assert_eq!(encoded["raw"], "{\"file:a\":150,\"id:1\":10000}");
        let decoded = handle("lyricOffsetsDecode", &json!({"raw": "{\"file:a\":150,\"id:1\":99999,\"bad\":\"x\"}"}));
        assert_eq!(decoded["offsets"]["file:a"], 150);
        assert_eq!(decoded["offsets"]["id:1"], 10000);
        assert!(decoded["offsets"].get("bad").is_none());
        assert!(handle("lyricOffsetsDecode", &json!({"raw": "bad"}))["offsets"].as_object().unwrap().is_empty());
    }
}
