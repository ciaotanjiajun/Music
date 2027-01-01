//! 跨音源匹配与本地匹配核心：候选评分、阈值过滤、稳定排序、标签生成与匹配文件名规则。

use serde_json::{json, Value};

fn normalize_text(input: &str) -> String {
    let chars: Vec<char> = input.trim().to_lowercase().chars().collect();
    // 去掉成对括号（含中英文方/圆括号）及其内部内容，等价 Dart 的非贪婪括号清理。
    let mut without_brackets = String::new();
    let mut i = 0usize;
    while i < chars.len() {
        let c = chars[i];
        if matches!(c, '(' | '（' | '[' | '【') {
            if let Some(end) = chars[i + 1..]
                .iter()
                .position(|x| matches!(x, ')' | '）' | ']' | '】'))
            {
                i = i + 1 + end + 1;
                without_brackets.push(' ');
                continue;
            }
        }
        without_brackets.push(c);
        i += 1;
    }
    without_brackets
        .chars()
        .filter(|c| {
            !c.is_whitespace()
                && !matches!(
                    c,
                    '-' | '_' | '/' | '\\' | '.' | ',' | '，' | '。' | '!' | '！' | '?' | '？'
                        | '·' | '~' | '～' | '&' | '+' | '、' | ':' | '：' | ';' | '；'
                )
        })
        .collect()
}

fn dice(a: &str, b: &str) -> f64 {
    if a == b {
        return 1.0;
    }
    let av: Vec<char> = a.chars().collect();
    let bv: Vec<char> = b.chars().collect();
    if av.len() < 2 || bv.len() < 2 {
        return if a.contains(b) || b.contains(a) { 0.8 } else { 0.0 };
    }
    let mut a_grams: Vec<String> = Vec::new();
    for w in av.windows(2) {
        let g: String = w.iter().collect();
        if !a_grams.contains(&g) {
            a_grams.push(g);
        }
    }
    let mut b_grams: Vec<String> = Vec::new();
    for w in bv.windows(2) {
        let g: String = w.iter().collect();
        if !b_grams.contains(&g) {
            b_grams.push(g);
        }
    }
    if a_grams.is_empty() || b_grams.is_empty() {
        return 0.0;
    }
    let mut overlap = 0usize;
    for g in &a_grams {
        if b_grams.contains(g) {
            overlap += 1;
        }
    }
    2.0 * overlap as f64 / (a_grams.len() + b_grams.len()) as f64
}

fn title_similarity(original: &str, candidate: &str) -> f64 {
    let a = normalize_text(original);
    let b = normalize_text(candidate);
    if a.is_empty() || b.is_empty() {
        return 0.0;
    }
    if a == b {
        return 1.0;
    }
    let (shorter, longer) = if a.chars().count() <= b.chars().count() {
        (a.as_str(), b.as_str())
    } else {
        (b.as_str(), a.as_str())
    };
    let sl = shorter.chars().count() as f64;
    let ll = longer.chars().count() as f64;
    if sl >= 2.0 && longer.contains(shorter) {
        return 0.78 + 0.17 * (sl / ll);
    }
    dice(&a, &b)
}

fn artist_similarity(original: &[String], candidate: &[String]) -> f64 {
    if original.is_empty() {
        return if candidate.is_empty() { 0.0 } else { 0.5 };
    }
    if candidate.is_empty() {
        return 0.0;
    }
    let cand_norm: Vec<String> = candidate
        .iter()
        .map(|s| normalize_text(s))
        .filter(|s| !s.is_empty())
        .collect();
    let mut best = 0.0f64;
    for raw in original {
        let a = normalize_text(raw);
        if a.is_empty() {
            continue;
        }
        for b in &cand_norm {
            if &a == b {
                return 1.0;
            }
            let al = a.chars().count();
            if al >= 2 && (a.contains(b.as_str()) || b.contains(a.as_str())) {
                if best < 0.9 {
                    best = 0.9;
                }
                continue;
            }
            let d = dice(&a, b);
            if d > best {
                best = d;
            }
        }
    }
    best
}

fn strings_of(v: Option<&Value>) -> Vec<String> {
    v.and_then(|x| x.as_array())
        .map(|a| {
            a.iter()
                .map(|i| match i {
                    Value::String(s) => s.clone(),
                    Value::Number(n) => n.to_string(),
                    Value::Object(o) => o
                        .get("name")
                        .and_then(|v| v.as_str())
                        .unwrap_or("")
                        .to_string(),
                    _ => String::new(),
                })
                .collect()
        })
        .unwrap_or_default()
}

fn duration_of(v: &Value) -> i64 {
    v.get("durationMs").and_then(|x| x.as_i64()).unwrap_or(0)
}

fn id_of(v: &Value) -> i64 {
    match v.get("id") {
        Some(Value::Number(n)) => n.as_i64().unwrap_or(0),
        Some(Value::String(s)) => s.parse().unwrap_or(0),
        _ => 0,
    }
}

fn tags_for(original: &Value, candidate: &Value) -> Vec<String> {
    let mut tags: Vec<String> = Vec::new();
    let candidate_tags = strings_of(candidate.get("tags"));
    for t in candidate_tags
        .iter()
        .map(|s| s.trim())
        .filter(|s| !s.is_empty())
        .take(2)
    {
        tags.push(t.to_string());
    }
    let name_raw = candidate.get("name").and_then(|v| v.as_str()).unwrap_or("");
    let name = name_raw.to_lowercase();
    if name.contains("live") || name_raw.contains("现场") || name_raw.contains("演唱会") {
        tags.push("现场版".into());
    }
    if name.contains("instrumental") || name_raw.contains("伴奏") {
        tags.push("伴奏".into());
    }
    if name.contains("cover") || name_raw.contains("翻唱") {
        tags.push("翻唱".into());
    }
    let od = duration_of(original);
    let cd = duration_of(candidate);
    if od > 0 && cd > 0 && (od - cd).abs() > 15000 {
        tags.push("时长不同".into());
    }
    let mut out = Vec::new();
    for t in tags {
        if !out.contains(&t) {
            out.push(t);
        }
    }
    out
}

fn build_candidate(source: &Value, raw: &Value, original: &Value) -> Option<Value> {
    if id_of(raw) <= 0 {
        return None;
    }
    let raw_name = raw.get("name").and_then(|v| v.as_str()).unwrap_or("");
    if raw_name.trim().is_empty() {
        return None;
    }
    let orig_name = original.get("name").and_then(|v| v.as_str()).unwrap_or("");
    let title_score = title_similarity(orig_name, raw_name);
    if title_score < 0.56 {
        return None;
    }
    let orig_artists = strings_of(original.get("artists"));
    let raw_artists = strings_of(raw.get("artists"));
    let artist_score = artist_similarity(&orig_artists, &raw_artists);
    if !orig_artists.is_empty() && artist_score < 0.34 {
        return None;
    }
    let od = duration_of(original);
    let cd = duration_of(raw);
    let duration_diff = if od <= 0 || cd <= 0 { 0 } else { (od - cd).abs() };
    if od > 0 && cd > 0 {
        let max_diff = (od as f64 * 0.35).max(60000.0);
        if duration_diff as f64 > max_diff {
            return None;
        }
    }
    let source_id = source.get("id").and_then(|v| v.as_str()).unwrap_or("");
    let mut candidate_song = raw.clone();
    let raw_source = raw.get("sourceId").and_then(|v| v.as_str()).unwrap_or("").trim();
    if raw_source != source_id {
        if let Some(obj) = candidate_song.as_object_mut() {
            obj.insert("sourceId".into(), json!(source_id));
        }
    }
    Some(json!({
        "sourceId": source_id,
        "sourceName": source.get("displayName").or_else(|| source.get("name")).and_then(|v| v.as_str()).unwrap_or(""),
        "song": candidate_song,
        "titleScore": title_score,
        "artistScore": artist_score,
        "durationDiffMs": duration_diff,
        "tags": tags_for(original, raw),
    }))
}

fn compare_candidates(a: &Value, b: &Value) -> std::cmp::Ordering {
    let f = |v: &Value, k: &str| v.get(k).and_then(|x| x.as_f64()).unwrap_or(0.0);
    let s = |v: &Value, k: &str| v.get(k).and_then(|x| x.as_str()).unwrap_or("").to_string();
    let d = |v: &Value, k: &str| v.get(k).and_then(|x| x.as_i64()).unwrap_or(0);
    let mut ord = f(b, "titleScore").partial_cmp(&f(a, "titleScore")).unwrap_or(std::cmp::Ordering::Equal);
    if ord != std::cmp::Ordering::Equal { return ord; }
    ord = f(b, "artistScore").partial_cmp(&f(a, "artistScore")).unwrap_or(std::cmp::Ordering::Equal);
    if ord != std::cmp::Ordering::Equal { return ord; }
    ord = d(a, "durationDiffMs").cmp(&d(b, "durationDiffMs"));
    if ord != std::cmp::Ordering::Equal { return ord; }
    ord = s(a, "sourceName").cmp(&s(b, "sourceName"));
    if ord != std::cmp::Ordering::Equal { return ord; }
    ord = s(a, "sourceId").cmp(&s(b, "sourceId"));
    if ord != std::cmp::Ordering::Equal { return ord; }
    id_of(a.get("song").unwrap_or(&Value::Null)).cmp(&id_of(b.get("song").unwrap_or(&Value::Null)))
}

fn keyword_for(song: &Value) -> String {
    let title = song.get("name").and_then(|v| v.as_str()).unwrap_or("").trim().to_string();
    let artists: Vec<String> = strings_of(song.get("artists"))
        .into_iter()
        .map(|s| s.trim().to_string())
        .filter(|s| !s.is_empty())
        .collect();
    if artists.is_empty() {
        title
    } else {
        format!("{} {}", title, artists.join(" "))
    }
}

fn fnv1a_utf16(s: &str) -> u32 {
    let mut hash: u32 = 0x811C9DC5;
    for unit in s.encode_utf16() {
        hash ^= unit as u32;
        hash = hash.wrapping_mul(0x01000193);
    }
    hash & 0x7FFFFFFF
}

fn save_lyric_file(p: &Value) -> Value {
    let audio = p.get("audioPath").and_then(|v| v.as_str()).unwrap_or("").trim().to_lowercase();
    let text = p.get("text").and_then(|v| v.as_str()).unwrap_or("");
    let dir = p.get("lyricsDir").and_then(|v| v.as_str()).unwrap_or("");
    if dir.trim().is_empty() {
        return json!({"path": ""});
    }
    let name = format!("{:x}.lrc", fnv1a_utf16(&audio));
    let root = std::path::Path::new(dir);
    if std::fs::create_dir_all(root).is_err() {
        return json!({"path": ""});
    }
    let target = root.join(name);
    let stamp = std::time::SystemTime::now()
        .duration_since(std::time::UNIX_EPOCH)
        .map(|d| d.as_nanos())
        .unwrap_or(0);
    let tmp = root.join(format!(".{}_{}.tmp", std::process::id(), stamp));
    let mut ok = std::fs::write(&tmp, text.as_bytes()).is_ok();
    if ok {
        if target.exists() {
            let _ = std::fs::remove_file(&target);
        }
        ok = std::fs::rename(&tmp, &target).is_ok();
    }
    if !ok {
        let _ = std::fs::remove_file(&tmp);
        let _ = std::fs::write(&target, text.as_bytes());
    }
    json!({"path": target.to_string_lossy()})
}

pub fn handle(action: &str, payload: &Value) -> Value {
    match action {
        "crossKeyword" => {
            let song = payload.get("song").cloned().unwrap_or(json!({}));
            json!({"keyword": keyword_for(&song)})
        }
        "rankCandidates" => {
            let original = payload.get("original").cloned().unwrap_or(json!({}));
            let source = payload.get("source").cloned().unwrap_or(json!({}));
            let items = payload.get("items").and_then(|v| v.as_array()).cloned().unwrap_or_default();
            let mut out: Vec<Value> = items
                .iter()
                .filter_map(|raw| build_candidate(&source, raw, &original))
                .collect();
            out.sort_by(compare_candidates);
            json!({"candidates": out})
        }
        "sortCandidates" => {
            let mut items = payload.get("candidates").and_then(|v| v.as_array()).cloned().unwrap_or_default();
            items.sort_by(compare_candidates);
            let limit = payload.get("limit").and_then(|v| v.as_u64()).unwrap_or(0) as usize;
            if limit > 0 && items.len() > limit {
                items.truncate(limit);
            }
            json!({"candidates": items})
        }
        "titleSimilarity" => {
            let a = payload.get("a").and_then(|v| v.as_str()).unwrap_or("");
            let b = payload.get("b").and_then(|v| v.as_str()).unwrap_or("");
            json!({"score": title_similarity(a, b)})
        }
        "saveLyricFile" => save_lyric_file(payload),
        "summaryParts" => {
            // 批量匹配结果摘要文案（纯规则，不依赖 Flutter）。
            let cancelled = payload.get("cancelled").and_then(|v| v.as_bool()).unwrap_or(false);
            let total_ready = payload.get("totalReady").and_then(|v| v.as_i64()).unwrap_or(0);
            let processed = payload.get("processed").and_then(|v| v.as_i64()).unwrap_or(0);
            let success = payload.get("success").and_then(|v| v.as_i64()).unwrap_or(0);
            let skipped = payload.get("skipped").and_then(|v| v.as_i64()).unwrap_or(0);
            let failed = payload.get("failed").and_then(|v| v.as_i64()).unwrap_or(0);
            let head = if cancelled { "批量匹配已取消" } else { "批量匹配完成" };
            json!({
                "summary": format!("{} | 处理 {}/{} 首 | 成功 {} | 跳过 {} | 失败 {}", head, processed, total_ready + skipped, success, skipped, failed)
            })
        }
        _ => json!({"ok": false, "error": {"code": "unknown_action", "message": action}}),
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn song(id: i64, name: &str, artists: &[&str], dur: i64) -> Value {
        json!({"id": id, "name": name, "artists": artists, "durationMs": dur, "sourceId": "old"})
    }

    #[test]
    fn normalize_title_and_similarity_match_dart_rules() {
        assert_eq!(normalize_text("  Hello (Live) - World！ "), "helloworld");
        assert!((title_similarity("夜曲", "夜曲") - 1.0).abs() < 1e-9);
        let partial = title_similarity("夜曲", "夜曲 Live");
        assert!(partial > 0.78 && partial < 0.95);
        assert_eq!(title_similarity("abc", ""), 0.0);
    }

    #[test]
    fn rank_candidates_filters_thresholds_and_sorts_stably() {
        let original = json!({"id": 1, "name": "晴天", "artists": ["周杰伦"], "durationMs": 269000});
        let source = json!({"id": "ncm", "displayName": "网易云"});
        let items = vec![
            song(2, "晴天", &["周杰伦"], 270000),
            song(3, "晴天", &["周杰伦"], 269000),
            song(4, "完全不同的歌", &["周杰伦"], 270000),
            song(5, "晴天", &["周杰伦"], 400000),
            json!({"id": 0, "name": "晴天", "artists": ["周杰伦"]}),
        ];
        let out = handle("rankCandidates", &json!({
            "original": original, "source": source, "items": items
        }))["candidates"].clone();
        let arr = out.as_array().unwrap();
        assert_eq!(arr.len(), 2);
        assert_eq!(arr[0]["song"]["id"], 3);
        assert_eq!(arr[0]["song"]["sourceId"], "ncm");
        assert_eq!(arr[0]["titleScore"], 1.0);
        assert_eq!(arr[0]["artistScore"], 1.0);
        assert_eq!(arr[1]["song"]["id"], 2);
        assert_eq!(arr[1]["durationDiffMs"], 1000);
        // 先按标题/歌手/时长差排序：id3 时长完全相同排第一；再验证时长差标签。
        let tagged = handle("rankCandidates", &json!({
            "original": {"name": "晴天", "artists": ["周杰伦"], "durationMs": 269000},
            "source": {"id": "ncm"},
            "items": [song(6, "晴天", &["周杰伦"], 240000)]
        }))["candidates"].clone();
        assert!(tagged[0]["tags"].as_array().unwrap().iter().any(|t| t == "时长不同"));
    }

    #[test]
    fn keyword_tags_and_summary_rules() {
        let song = json!({"name": " 夜曲 ", "artists": ["周杰伦", " ", "方文山"]});
        assert_eq!(handle("crossKeyword", &json!({"song": song}))["keyword"], "夜曲 周杰伦 方文山");
        let original = json!({"name": "Song", "artists": ["A"], "durationMs": 200000});
        let candidate = json!({"id": 9, "name": "Song (Live 伴奏)", "artists": ["A"], "durationMs": 150000, "tags": ["现场", "", "多余"]});
        let source = json!({"id": "qq", "name": "QQ"});
        let out = handle("rankCandidates", &json!({"original": original, "source": source, "items": [candidate]}))["candidates"].clone();
        let tags = out[0]["tags"].as_array().unwrap();
        assert_eq!(tags[0], "现场");
        assert!(tags.iter().any(|t| t == "现场版"));
        assert!(tags.iter().any(|t| t == "伴奏"));
        assert!(tags.iter().any(|t| t == "时长不同"));
        let summary = handle("summaryParts", &json!({
            "cancelled": false, "totalReady": 3, "processed": 4, "success": 2, "skipped": 1, "failed": 1
        }));
        assert_eq!(summary["summary"], "批量匹配完成 | 处理 4/4 首 | 成功 2 | 跳过 1 | 失败 1");
    }

    #[test]
    fn save_lyric_file_writes_hashed_name_under_directory() {
        let mut dir = std::env::temp_dir();
        dir.push(format!("music_match_test_{}", std::process::id()));
        let _ = std::fs::remove_dir_all(&dir);
        let r = handle("saveLyricFile", &json!({
            "audioPath": " C:\\Music\\Song.flac ",
            "text": "[00:01]Hi",
            "lyricsDir": dir.to_string_lossy()
        }));
        let path = std::path::PathBuf::from(r["path"].as_str().unwrap());
        assert!(path.exists());
        assert_eq!(std::fs::read_to_string(&path).unwrap(), "[00:01]Hi");
        assert_eq!(path.file_name().unwrap().to_string_lossy(), format!("{:x}.lrc", fnv1a_utf16("c:\\music\\song.flac")));
        let _ = std::fs::remove_dir_all(&dir);
    }
}
