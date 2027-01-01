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

pub fn handle(action: &str, payload: &Value) -> Value {
    let raw = payload.get("raw").and_then(|v| v.as_str()).unwrap_or("");
    match action {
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
}
