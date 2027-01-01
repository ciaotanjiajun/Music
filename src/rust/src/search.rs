//! 本地曲库搜索语法解析与匹配：字段别名、引号转义、排除条件、跨字段匹配。

use serde_json::{json, Value};

fn field_of(raw: &str) -> Option<&'static str> {
    match raw.trim().to_lowercase().as_str() {
        "artist" | "歌手" | "艺人" => Some("artist"),
        "album" | "专辑" => Some("album"),
        "title" | "标题" | "歌名" | "歌曲" => Some("title"),
        "folder" | "目录" | "文件夹" => Some("folder"),
        "genre" | "流派" => Some("genre"),
        "format" | "格式" => Some("format"),
        "year" | "年份" => Some("year"),
        _ => None,
    }
}

fn label_of(field: &str) -> &'static str {
    match field {
        "artist" => "歌手",
        "album" => "专辑",
        "title" => "标题",
        "folder" => "文件夹",
        "genre" => "流派",
        "format" => "格式",
        "year" => "年份",
        _ => "",
    }
}

fn is_space(c: char) -> bool { c.is_whitespace() }
fn is_quote_open(c: char) -> bool { c == '"' || c == '“' }
fn is_quote_close(c: char) -> bool { c == '"' || c == '”' }

fn read_value(chars: &[char], start: usize) -> (String, usize) {
    if start >= chars.len() { return (String::new(), start); }
    let first = chars[start];
    if is_quote_open(first) {
        let mut i = start + 1;
        let mut b = String::new();
        while i < chars.len() {
            let c = chars[i];
            if c == '\\' && i + 1 < chars.len() {
                let n = chars[i + 1];
                if n == '"' || n == '”' || n == '\\' {
                    b.push(n);
                    i += 2;
                    continue;
                }
                b.push(c);
                i += 1;
                continue;
            }
            if is_quote_close(c) { i += 1; break; }
            b.push(c);
            i += 1;
        }
        return (b.trim().to_string(), i);
    }
    let mut i = start;
    while i < chars.len() && !is_space(chars[i]) { i += 1; }
    let s: String = chars[start..i].iter().collect();
    (s.trim().to_string(), i)
}

fn parse_terms(raw: &str) -> Vec<(Option<String>, String, bool)> {
    let chars: Vec<char> = raw.chars().collect();
    let mut terms = Vec::new();
    let mut i = 0;
    while i < chars.len() {
        while i < chars.len() && is_space(chars[i]) { i += 1; }
        if i >= chars.len() { break; }
        let mut exclude = false;
        if chars[i] == '-' {
            if i + 1 >= chars.len() || is_space(chars[i + 1]) { i += 1; continue; }
            exclude = true;
            i += 1;
        }
        let field_start = i;
        let mut j = i;
        while j < chars.len() && !is_space(chars[j]) && chars[j] != ':' && chars[j] != '：' && chars[j] != '"' && chars[j] != '“' {
            j += 1;
        }
        if j < chars.len() && (chars[j] == ':' || chars[j] == '：') {
            let field_text: String = chars[field_start..j].iter().collect();
            if let Some(field) = field_of(&field_text) {
                let (value, next) = read_value(&chars, j + 1);
                i = next;
                if !value.is_empty() {
                    terms.push((Some(field.to_string()), value, exclude));
                }
                continue;
            }
        }
        let (value, next) = read_value(&chars, field_start);
        i = next;
        if !value.is_empty() {
            terms.push((None, value, exclude));
        }
    }
    terms
}

fn contains(haystack: &str, needle_lower: &str) -> bool {
    haystack.to_lowercase().contains(needle_lower)
}

fn normalize_path(s: &str) -> String {
    s.replace('\\', "/").to_lowercase()
}

fn match_field(t: &Value, field: &str, value: &str) -> bool {
    let lower = value.to_lowercase();
    let s = |k: &str| t.get(k).and_then(|v| v.as_str()).unwrap_or("");
    match field {
        "artist" => {
            if !s("albumArtist").is_empty() && contains(s("albumArtist"), &lower) { return true; }
            let artists = t.get("artists").and_then(|v| v.as_array()).cloned().unwrap_or_default();
            artists.iter().any(|a| contains(a.as_str().unwrap_or(""), &lower))
        }
        "album" => contains(s("album"), &lower),
        "title" => contains(s("title"), &lower),
        "folder" => normalize_path(s("folder")).contains(&normalize_path(value)),
        "genre" => contains(s("genre"), &lower),
        "format" => {
            let want = lower.trim().trim_start_matches('.').to_string();
            if want.is_empty() { return false; }
            let ext = s("extension").to_lowercase();
            ext.trim_start_matches('.') == want
        }
        "year" => {
            let want: i64 = match lower.trim().parse() { Ok(v) => v, Err(_) => return false };
            let year = t.get("year").and_then(|v| v.as_i64()).unwrap_or(0);
            year > 0 && year == want
        }
        _ => false,
    }
}

fn match_free_text(t: &Value, lower: &str) -> bool {
    let s = |k: &str| t.get(k).and_then(|v| v.as_str()).unwrap_or("");
    if contains(s("title"), lower) || contains(s("album"), lower) || contains(s("albumArtist"), lower) || contains(s("fileName"), lower) {
        return true;
    }
    let artists = t.get("artists").and_then(|v| v.as_array()).cloned().unwrap_or_default();
    artists.iter().any(|a| contains(a.as_str().unwrap_or(""), lower))
}

fn matches(raw: &str, track: &Value) -> bool {
    for (field, value, exclude) in parse_terms(raw) {
        let hit = match field.as_deref() {
            None => match_free_text(track, &value.to_lowercase()),
            Some(f) => match_field(track, f, &value),
        };
        if if exclude { hit } else { !hit } { return false; }
    }
    true
}

pub fn handle(action: &str, p: &Value) -> Value {
    match action {
        "localSearchFieldOf" => {
            let raw = p.get("raw").and_then(|v| v.as_str()).unwrap_or("");
            json!({"field": field_of(raw)})
        }
        "localSearchFieldLabel" => {
            let f = p.get("field").and_then(|v| v.as_str()).unwrap_or("");
            json!({"label": label_of(f)})
        }
        "localSearchFieldCanonical" => {
            let f = p.get("field").and_then(|v| v.as_str()).unwrap_or("");
            let canonical = if label_of(f).is_empty() { String::new() } else { f.to_string() };
            json!({"canonical": canonical})
        }
        "localSearchParse" => {
            let raw = p.get("raw").and_then(|v| v.as_str()).unwrap_or("");
            let terms: Vec<Value> = parse_terms(raw).into_iter().map(|(f, v, ex)| json!({"field": f, "value": v, "exclude": ex})).collect();
            json!({"terms": terms})
        }
        "localSearchFilterSummary" => {
            let raw = p.get("raw").and_then(|v| v.as_str()).unwrap_or("");
            let parts: Vec<String> = parse_terms(raw).into_iter().filter_map(|(f, v, ex)| {
                f.map(|f| format!("{}{}={}", if ex { "-" } else { "" }, label_of(&f), v))
            }).collect();
            json!({"summary": parts.join(" | ")})
        }
        "localSearchMatch" => {
            let raw = p.get("raw").and_then(|v| v.as_str()).unwrap_or("");
            let track = p.get("track").cloned().unwrap_or(json!({}));
            json!({"match": matches(raw, &track)})
        }
        "localSearchFilterTracks" => {
            let raw = p.get("raw").and_then(|v| v.as_str()).unwrap_or("");
            let list = p.get("tracks").and_then(|v| v.as_array()).cloned().unwrap_or_default();
            let indices: Vec<usize> = list.iter().enumerate().filter(|(_, t)| matches(raw, t)).map(|(i, _)| i).collect();
            json!({"indices": indices})
        }
        _ => json!({"error": format!("unknown_action: {}", action)}),
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn local_search_parse_and_match_fields() {
        let r = handle("localSearchParse", &json!({"raw": "歌手:\"林 火\" -格式:mp3 专辑:\"夜航 精选\" 普通"}));
        let terms = r["terms"].as_array().unwrap();
        assert_eq!(terms.len(), 4);
        assert_eq!(terms[0]["field"], "artist");
        assert_eq!(terms[0]["value"], "林 火");
        assert_eq!(terms[1]["exclude"], true);
        assert_eq!(terms[2]["value"], "夜航 精选");
        assert_eq!(terms[3]["field"], Value::Null);
        let track = json!({"title": "夜航", "album": "夜航 精选", "artists": ["林火"], "genre": "pop", "extension": ".flac", "year": 2026, "fileName": "a.flac", "folder": "D:/Music/夜航"});
        assert_eq!(handle("localSearchMatch", &json!({"raw": "歌手:林火 年份:2026 格式:flac 夜航", "track": track}))["match"], true);
        assert_eq!(handle("localSearchMatch", &json!({"raw": "-格式:mp3 目录:music", "track": track}))["match"], true);
        assert_eq!(handle("localSearchMatch", &json!({"raw": "格式:mp3", "track": track}))["match"], false);
        assert_eq!(handle("localSearchFieldLabel", &json!({"field": "artist"}))["label"], "歌手");
        assert_eq!(handle("localSearchFilterSummary", &json!({"raw": "歌手:林火 -格式:mp3"}))["summary"], "歌手=林火 | -格式=mp3");
    }
}
