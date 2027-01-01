use serde_json::{json, Map, Value};

fn now_bump(p: &mut Value, now: i64) {
    if now > 0 {
        if let Some(o) = p.as_object_mut() {
            o.insert("updatedAtMs".into(), json!(now));
        }
    }
}

fn tracks(p: &Value) -> Vec<String> {
    p.get("tracks")
        .and_then(|v| v.as_array())
        .map(|a| a.iter().filter_map(|x| x.as_str().map(|s| s.to_string())).filter(|s| !s.is_empty()).collect())
        .unwrap_or_default()
}

fn set_tracks(p: &mut Value, list: Vec<String>) {
    if let Some(o) = p.as_object_mut() {
        o.insert("tracks".into(), json!(list));
    }
}

fn snaps(p: &Value) -> Map<String, Value> {
    p.get("snapshots").and_then(|v| v.as_object()).cloned().unwrap_or_default()
}

fn set_snaps(p: &mut Value, map: Map<String, Value>) {
    if let Some(o) = p.as_object_mut() {
        if map.is_empty() {
            o.remove("snapshots");
        } else {
            o.insert("snapshots".into(), Value::Object(map));
        }
    }
}

fn contains(tracks: &[String], path: &str) -> bool {
    let k = path.to_lowercase();
    tracks.iter().any(|t| t.to_lowercase() == k)
}

fn snap_empty(v: &Value) -> bool {
    let size = v.get("sizeBytes").and_then(|x| x.as_i64()).unwrap_or(0);
    let dur = v.get("durationMs").and_then(|x| x.as_i64()).unwrap_or(0);
    let title = v.get("title").and_then(|x| x.as_str()).unwrap_or("");
    size == 0 && dur == 0 && title.is_empty()
}

fn file_name(path: &str) -> String {
    let s = path.trim();
    if s.is_empty() { return String::new(); }
    match s.rfind(|c| c == '\\' || c == '/') {
        Some(i) if i == s.len() - 1 => s.to_string(),
        Some(i) => s[i + 1..].to_string(),
        None => s.to_string(),
    }
}

fn parent_dir(path: &str) -> String {
    let s = path.trim();
    match s.rfind(|c| c == '\\' || c == '/') {
        None => String::new(),
        Some(0) => s[..1].to_string(),
        Some(i) => s[..i].to_string(),
    }
}

fn base36(mut v: i64) -> String {
    if v <= 0 { return "0".into(); }
    const DIGITS: &[u8] = b"0123456789abcdefghijklmnopqrstuvwxyz";
    let mut out = Vec::new();
    while v > 0 {
        out.push(DIGITS[(v % 36) as usize]);
        v /= 36;
    }
    out.reverse();
    String::from_utf8(out).unwrap_or_default()
}

fn clean_name(raw: &str) -> String {
    let n = raw.trim();
    if n.is_empty() { "新建歌单".into() } else { n.to_string() }
}

fn cover_file_base(id: &str) -> String {
    let raw = id.trim();
    if raw.is_empty() { return "pl_empty".into(); }
    let mut out = String::from("pl_");
    for c in raw.chars() {
        let safe = c.is_ascii_alphanumeric() || c == '-' || c == '_';
        out.push(if safe { c } else { '_' });
    }
    out
}

fn join_path(a: &str, b: &str) -> String {
    let sep = std::path::MAIN_SEPARATOR;
    if a.ends_with(sep) || a.ends_with('/') { format!("{}{}", a, b) } else { format!("{}{}{}", a, sep, b) }
}

fn cover_issue_message(issue: &str) -> &'static str {
    match issue {
        "none" => "已设置歌单封面",
        "emptyPath" => "没有选择图片",
        "unsupportedFormat" => "封面仅支持 PNG、JPG、WebP 图片",
        "missingSource" => "找不到这张图片",
        "emptyFile" => "这张图片是空文件，换一张试试",
        "tooLarge" => "图片超过 20 MB，换一张小一点的吧",
        "copyFailed" => "封面保存失败，请检查磁盘空间后重试",
        "playlistMissing" => "歌单已经不在了",
        _ => "",
    }
}

fn value_to_string(v: &Value) -> String {
    match v {
        Value::String(s) => s.clone(),
        Value::Number(n) => n.to_string(),
        Value::Bool(b) => b.to_string(),
        _ => String::new(),
    }
}

fn normalize_playlist_model(raw: &Value) -> Option<Value> {
    let o = raw.as_object()?;
    let id = o.get("id").map(value_to_string).unwrap_or_default();
    if id.is_empty() { return None; }
    let mut name = o.get("name").map(value_to_string).unwrap_or_default();
    if name.is_empty() { name = "未命名歌单".into(); }
    let tracks: Vec<String> = o.get("tracks").and_then(|v| v.as_array()).map(|a| {
        a.iter().map(|x| if x.is_null() { String::new() } else { value_to_string(x) }).filter(|s| !s.is_empty()).collect()
    }).unwrap_or_default();
    let mut snaps = Map::new();
    if let Some(map) = o.get("snapshots").and_then(|v| v.as_object()) {
        for (key, val) in map {
            let k = key.to_lowercase();
            if k.is_empty() { continue; }
            if let Some(so) = val.as_object() {
                let size = so.get("sizeBytes").and_then(|v| v.as_i64()).unwrap_or(0);
                let dur = so.get("durationMs").and_then(|v| v.as_i64()).unwrap_or(0);
                let title = so.get("title").and_then(|v| v.as_str()).unwrap_or("").to_string();
                if size == 0 && dur == 0 && title.is_empty() { continue; }
                let mut m = Map::new();
                if size != 0 { m.insert("sizeBytes".into(), json!(size)); }
                if dur != 0 { m.insert("durationMs".into(), json!(dur)); }
                if !title.is_empty() { m.insert("title".into(), json!(title)); }
                snaps.insert(k, Value::Object(m));
            }
        }
    }
    let cover = o.get("cover").map(value_to_string).unwrap_or_default().trim().to_string();
    let created = o.get("createdAtMs").and_then(|v| v.as_i64()).unwrap_or(0);
    let updated = o.get("updatedAtMs").and_then(|v| v.as_i64()).unwrap_or(0);
    let mut m = Map::new();
    m.insert("id".into(), json!(id));
    m.insert("name".into(), json!(name));
    m.insert("tracks".into(), json!(tracks));
    if !snaps.is_empty() { m.insert("snapshots".into(), Value::Object(snaps)); }
    if !cover.is_empty() { m.insert("cover".into(), json!(cover)); }
    m.insert("createdAtMs".into(), json!(created));
    m.insert("updatedAtMs".into(), json!(updated));
    Some(Value::Object(m))
}

fn cover_dir(data_dir: &str) -> std::path::PathBuf {
    std::path::Path::new(data_dir).join("playlist_covers")
}

pub fn handle(action: &str, payload: &Value) -> Value {
    match action {
        "loadFile" => {
            let dir = payload.get("dir").and_then(|v| v.as_str()).unwrap_or("");
            let path = std::path::Path::new(dir).join("playlists.json");
            let raw = match std::fs::read_to_string(&path) {
                Ok(s) => s,
                Err(_) => return json!({"playlists": []}),
            };
            let root: Value = match serde_json::from_str(&raw) { Ok(v) => v, Err(_) => return json!({"playlists": []}) };
            let obj = match root.as_object() { Some(o) => o, None => return json!({"playlists": []}) };
            let schema = obj.get("schema").and_then(|v| v.as_i64()).unwrap_or(0);
            if schema != 1 && schema != 2 && schema != 3 {
                return json!({"playlists": []});
            }
            let mut out = Vec::new();
            if let Some(list) = obj.get("playlists").and_then(|v| v.as_array()) {
                for item in list {
                    if let Some(p) = normalize_playlist_model(item) { out.push(p); }
                }
            }
            json!({"playlists": out})
        }
        "saveFile" => {
            let dir = payload.get("dir").and_then(|v| v.as_str()).unwrap_or("");
            let list = payload.get("playlists").cloned().unwrap_or(json!([]));
            let body = json!({"schema": 3, "playlists": list});
            let text = match serde_json::to_string(&body) { Ok(s) => s, Err(_) => return json!({"saved": false, "message": "encode failed"}) };
            let d = std::path::Path::new(dir);
            if let Err(e) = std::fs::create_dir_all(d) {
                return json!({"saved": false, "message": e.to_string()});
            }
            let target = d.join("playlists.json");
            let tmp = d.join("playlists.json.tmp");
            if let Err(e) = std::fs::write(&tmp, text) {
                return json!({"saved": false, "message": e.to_string()});
            }
            if target.exists() {
                let _ = std::fs::remove_file(&target);
            }
            match std::fs::rename(&tmp, &target) {
                Ok(_) => json!({"saved": true}),
                Err(e) => { let _ = std::fs::remove_file(&tmp); json!({"saved": false, "message": e.to_string()}) }
            }
        }
        "installCover" => {
            let src = payload.get("sourcePath").and_then(|v| v.as_str()).unwrap_or("").trim().to_string();
            let data_dir = payload.get("dataDir").and_then(|v| v.as_str()).unwrap_or("");
            let playlist_id = payload.get("playlistId").and_then(|v| v.as_str()).unwrap_or("");
            let lower = src.to_lowercase();
            let ext = lower.rfind('.').map(|d| &lower[d + 1..]).unwrap_or("");
            if src.is_empty() {
                return json!({"issue": "emptyPath", "path": ""});
            }
            if !matches!(ext, "png" | "jpg" | "jpeg" | "webp") {
                return json!({"issue": "unsupportedFormat", "path": ""});
            }
            let meta = match std::fs::metadata(&src) {
                Ok(m) if m.is_file() => m,
                _ => return json!({"issue": "missingSource", "path": ""}),
            };
            let size = meta.len();
            if size == 0 { return json!({"issue": "emptyFile", "path": ""}); }
            if size > 20 * 1024 * 1024 { return json!({"issue": "tooLarge", "path": ""}); }
            let stamp = payload.get("stampMicros").and_then(|v| v.as_i64()).unwrap_or_else(|| {
                std::time::SystemTime::now().duration_since(std::time::UNIX_EPOCH).map(|d| d.as_micros() as i64).unwrap_or(0)
            });
            let dir = cover_dir(data_dir);
            let target = dir.join(format!("{}_{}.img", cover_file_base(playlist_id), stamp));
            let tmp = dir.join(format!("{}_{}.img.tmp", cover_file_base(playlist_id), stamp));
            let failed = |tmp: &std::path::Path| { let _ = std::fs::remove_file(tmp); json!({"issue": "copyFailed", "path": ""}) };
            if std::fs::create_dir_all(&dir).is_err() { return failed(&tmp); }
            let bytes = match std::fs::read(&src) { Ok(b) => b, Err(_) => return failed(&tmp) };
            if std::fs::write(&tmp, bytes).is_err() { return failed(&tmp); }
            if target.exists() { let _ = std::fs::remove_file(&target); }
            if std::fs::rename(&tmp, &target).is_err() { return failed(&tmp); }
            json!({"issue": "none", "path": target.to_string_lossy()})
        }
        "removeCoverFile" => {
            let p = payload.get("path").and_then(|v| v.as_str()).unwrap_or("").trim().to_string();
            if p.is_empty() { return json!({"removed": false}); }
            let data_dir = payload.get("dataDir").and_then(|v| v.as_str()).unwrap_or("");
            let dir = cover_dir(data_dir);
            let parent = std::path::Path::new(&p).parent().map(|x| x.to_string_lossy().to_lowercase()).unwrap_or_default();
            if parent != dir.to_string_lossy().to_lowercase() { return json!({"removed": false}); }
            let path = std::path::Path::new(&p);
            if !path.is_file() { return json!({"removed": false}); }
            match std::fs::remove_file(path) {
                Ok(_) => json!({"removed": true}),
                Err(_) => json!({"removed": false}),
            }
        }
        "pruneCovers" => {
            let data_dir = payload.get("dataDir").and_then(|v| v.as_str()).unwrap_or("");
            let dir = cover_dir(data_dir);
            if !dir.is_dir() { return json!({"deleted": []}); }
            let dir_lower = dir.to_string_lossy().to_lowercase();
            let mut keep = std::collections::BTreeSet::new();
            if let Some(refs) = payload.get("referencedPaths").and_then(|v| v.as_array()) {
                for raw in refs {
                    let p = raw.as_str().unwrap_or("").trim();
                    if p.is_empty() { continue; }
                    let path = std::path::Path::new(p);
                    let parent = path.parent().map(|x| x.to_string_lossy().to_lowercase()).unwrap_or_default();
                    if parent == dir_lower {
                        if let Some(name) = path.file_name() { keep.insert(name.to_string_lossy().to_lowercase()); }
                    }
                }
            }
            let mut deleted = Vec::new();
            if let Ok(rd) = std::fs::read_dir(&dir) {
                for entry in rd.flatten() {
                    let path = entry.path();
                    if !path.is_file() { continue; }
                    let name = entry.file_name().to_string_lossy().to_string();
                    let lower = name.to_lowercase();
                    let is_tmp = lower.ends_with(".tmp");
                    let is_img = lower.ends_with(".img");
                    if !is_tmp && !(is_img && !keep.contains(&lower)) { continue; }
                    if std::fs::remove_file(&path).is_ok() { deleted.push(name); }
                }
            }
            deleted.sort();
            json!({"deleted": deleted})
        }
        "contains" => {
            let path = payload.get("path").and_then(|v| v.as_str()).unwrap_or("");
            json!({"contains": contains(&tracks(payload.get("playlist").unwrap_or(&Value::Null)), path)})
        }
        "addTracks" => {
            let mut p = payload.get("playlist").cloned().unwrap_or(json!({}));
            let now = payload.get("nowMs").and_then(|v| v.as_i64()).unwrap_or(0);
            let mut list = tracks(&p);
            let mut added = Vec::new();
            if let Some(input) = payload.get("paths").and_then(|v| v.as_array()) {
                for raw in input {
                    let path = raw.as_str().unwrap_or("").trim();
                    if path.is_empty() || contains(&list, path) { continue; }
                    list.push(path.to_string());
                    added.push(path.to_string());
                }
            }
            set_tracks(&mut p, list);
            if !added.is_empty() { now_bump(&mut p, now); }
            json!({"playlist": p, "added": added})
        }
        "removeTrackAt" => {
            let mut p = payload.get("playlist").cloned().unwrap_or(json!({}));
            let now = payload.get("nowMs").and_then(|v| v.as_i64()).unwrap_or(0);
            let index = payload.get("index").and_then(|v| v.as_i64()).unwrap_or(-1);
            let mut list = tracks(&p);
            if index < 0 || index as usize >= list.len() {
                json!({"playlist": p, "removed": null})
            } else {
                let gone = list.remove(index as usize);
                let mut sm = snaps(&p);
                let snap = sm.remove(&gone.to_lowercase());
                set_tracks(&mut p, list);
                set_snaps(&mut p, sm);
                now_bump(&mut p, now);
                json!({"playlist": p, "removed": {"index": index, "path": gone, "snapshot": snap}})
            }
        }
        "moveTrack" => {
            let mut p = payload.get("playlist").cloned().unwrap_or(json!({}));
            let now = payload.get("nowMs").and_then(|v| v.as_i64()).unwrap_or(0);
            let from = payload.get("from").and_then(|v| v.as_i64()).unwrap_or(-1);
            let to = payload.get("to").and_then(|v| v.as_i64()).unwrap_or(-1);
            let mut list = tracks(&p);
            let n = list.len() as i64;
            if from < 0 || from >= n || to < 0 || to >= n || from == to {
                return json!({"playlist": p, "moved": false});
            }
            let item = list.remove(from as usize);
            list.insert(to as usize, item);
            set_tracks(&mut p, list);
            now_bump(&mut p, now);
            json!({"playlist": p, "moved": true})
        }
        "removePaths" => {
            let mut p = payload.get("playlist").cloned().unwrap_or(json!({}));
            let now = payload.get("nowMs").and_then(|v| v.as_i64()).unwrap_or(0);
            let mut keys = std::collections::BTreeSet::new();
            if let Some(arr) = payload.get("paths").and_then(|v| v.as_array()) {
                for raw in arr {
                    let k = raw.as_str().unwrap_or("").trim().to_lowercase();
                    if !k.is_empty() { keys.insert(k); }
                }
            }
            let list = tracks(&p);
            let mut sm = snaps(&p);
            let mut keep = Vec::new();
            let mut removed = Vec::new();
            for (i, t) in list.iter().enumerate() {
                let k = t.to_lowercase();
                if keys.contains(&k) {
                    removed.push(json!({"index": i, "path": t, "snapshot": sm.get(&k).cloned()}));
                } else {
                    keep.push(t.clone());
                }
            }
            if removed.is_empty() {
                return json!({"playlist": p, "removed": []});
            }
            set_tracks(&mut p, keep);
            for r in &removed {
                if let Some(path) = r.get("path").and_then(|v| v.as_str()) {
                    sm.remove(&path.to_lowercase());
                }
            }
            set_snaps(&mut p, sm);
            now_bump(&mut p, now);
            json!({"playlist": p, "removed": removed})
        }
        "restoreRemoved" => {
            let mut p = payload.get("playlist").cloned().unwrap_or(json!({}));
            let now = payload.get("nowMs").and_then(|v| v.as_i64()).unwrap_or(0);
            let mut list = tracks(&p);
            let mut sm = snaps(&p);
            let mut removed: Vec<Value> = payload.get("removed").and_then(|v| v.as_array()).cloned().unwrap_or_default();
            removed.sort_by_key(|r| r.get("index").and_then(|v| v.as_i64()).unwrap_or(0));
            let mut restored = Vec::new();
            for r in removed {
                let path = r.get("path").and_then(|v| v.as_str()).unwrap_or("").trim().to_string();
                if path.is_empty() || contains(&list, &path) { continue; }
                let idx = r.get("index").and_then(|v| v.as_i64()).unwrap_or(0);
                let at = idx.clamp(0, list.len() as i64) as usize;
                list.insert(at, path.clone());
                if let Some(snap) = r.get("snapshot") {
                    if !snap.is_null() && !snap_empty(snap) {
                        sm.insert(path.to_lowercase(), snap.clone());
                    }
                }
                restored.push(path);
            }
            set_tracks(&mut p, list);
            set_snaps(&mut p, sm);
            if !restored.is_empty() { now_bump(&mut p, now); }
            json!({"playlist": p, "restored": restored})
        }
        "applyVisibleOrder" => {
            let mut p = payload.get("playlist").cloned().unwrap_or(json!({}));
            let now = payload.get("nowMs").and_then(|v| v.as_i64()).unwrap_or(0);
            let raw_order = payload.get("ordered").and_then(|v| v.as_array()).cloned().unwrap_or_default();
            let mut order = Vec::new();
            for raw in &raw_order {
                let k = raw.as_str().unwrap_or("").trim().to_lowercase();
                if k.is_empty() { return json!({"playlist": p, "applied": false}); }
                if order.contains(&k) { return json!({"playlist": p, "applied": false}); }
                order.push(k);
            }
            if let Some(res) = payload.get("resolvable").and_then(|v| v.as_array()) {
                let mut set = std::collections::BTreeSet::new();
                for raw in res {
                    let k = raw.as_str().unwrap_or("").trim().to_lowercase();
                    if !k.is_empty() { set.insert(k); }
                }
                if set.len() != order.len() || !order.iter().all(|k| set.contains(k)) {
                    return json!({"playlist": p, "applied": false});
                }
            }
            let list = tracks(&p);
            let mut original: std::collections::BTreeMap<String, String> = Default::default();
            for t in &list {
                original.entry(t.to_lowercase()).or_insert_with(|| t.clone());
            }
            let mut next = Vec::new();
            for k in &order {
                match original.get(k) {
                    Some(o) => next.push(o.clone()),
                    None => return json!({"playlist": p, "applied": false}),
                }
            }
            let wanted: std::collections::BTreeSet<String> = order.iter().cloned().collect();
            let slots: Vec<usize> = list.iter().enumerate().filter(|(_, t)| wanted.contains(&t.to_lowercase())).map(|(i, _)| i).collect();
            if slots.len() != next.len() {
                return json!({"playlist": p, "applied": false});
            }
            let mut new_list = list.clone();
            let mut changed = false;
            for (j, i) in slots.iter().enumerate() {
                if new_list[*i] != next[j] { changed = true; }
                new_list[*i] = next[j].clone();
            }
            set_tracks(&mut p, new_list);
            if changed { now_bump(&mut p, now); }
            json!({"playlist": p, "applied": true})
        }
        "restoreTracksOrder" => {
            let mut p = payload.get("playlist").cloned().unwrap_or(json!({}));
            let now = payload.get("nowMs").and_then(|v| v.as_i64()).unwrap_or(0);
            let prev = payload.get("previousOrder").and_then(|v| v.as_array()).cloned().unwrap_or_default();
            let list = tracks(&p);
            if prev.len() != list.len() {
                return json!({"playlist": p, "restored": false});
            }
            let mut current: std::collections::BTreeMap<String, String> = Default::default();
            for t in &list {
                if current.contains_key(&t.to_lowercase()) {
                    return json!({"playlist": p, "restored": false});
                }
                current.insert(t.to_lowercase(), t.clone());
            }
            let mut keys = Vec::new();
            for raw in &prev {
                let k = raw.as_str().unwrap_or("").trim().to_lowercase();
                if k.is_empty() || !current.contains_key(&k) {
                    return json!({"playlist": p, "restored": false});
                }
                if keys.contains(&k) {
                    return json!({"playlist": p, "restored": false});
                }
                keys.push(k);
            }
            let next: Vec<String> = keys.iter().map(|k| current[k].clone()).collect();
            if next != list {
                set_tracks(&mut p, next);
                now_bump(&mut p, now);
            }
            json!({"playlist": p, "restored": true})
        }
        "detach" => {
            let mut items = payload.get("items").and_then(|v| v.as_array()).cloned().unwrap_or_default();
            let id = payload.get("id").and_then(|v| v.as_str()).unwrap_or("");
            let pos = items.iter().position(|p| p.get("id").and_then(|v| v.as_str()) == Some(id));
            match pos {
                Some(i) => {
                    let p = items.remove(i);
                    json!({"items": items, "deleted": {"index": i, "playlist": p}})
                }
                None => json!({"items": items, "deleted": null}),
            }
        }
        "attach" => {
            let mut items = payload.get("items").and_then(|v| v.as_array()).cloned().unwrap_or_default();
            let del = payload.get("deleted").cloned().unwrap_or(Value::Null);
            let pl = del.get("playlist").cloned().unwrap_or(Value::Null);
            let id = pl.get("id").and_then(|v| v.as_str()).unwrap_or("");
            if items.iter().any(|p| p.get("id").and_then(|v| v.as_str()) == Some(id)) {
                return json!({"items": items, "attached": false, "at": -1});
            }
            let idx = del.get("index").and_then(|v| v.as_i64()).unwrap_or(0);
            let at = idx.clamp(0, items.len() as i64) as usize;
            items.insert(at, pl);
            json!({"items": items, "attached": true, "at": at})
        }
        "cleanName" => json!({"name": clean_name(payload.get("raw").and_then(|v| v.as_str()).unwrap_or(""))}),
        "rename" => {
            let mut p = payload.get("playlist").cloned().unwrap_or(json!({}));
            let now = payload.get("nowMs").and_then(|v| v.as_i64()).unwrap_or(0);
            let n = clean_name(payload.get("name").and_then(|v| v.as_str()).unwrap_or(""));
            let old = p.get("name").and_then(|v| v.as_str()).unwrap_or("").to_string();
            if n == old { return json!({"playlist": p, "rename": null}); }
            if let Some(o) = p.as_object_mut() { o.insert("name".into(), json!(n)); }
            now_bump(&mut p, now);
            let id = p.get("id").and_then(|v| v.as_str()).unwrap_or("").to_string();
            json!({"playlist": p, "rename": {"playlistId": id, "oldName": old, "newName": n}})
        }
        "restoreName" => {
            let mut p = payload.get("playlist").cloned().unwrap_or(json!({}));
            let now = payload.get("nowMs").and_then(|v| v.as_i64()).unwrap_or(0);
            let rn = payload.get("rename").cloned().unwrap_or(json!({}));
            let new_name = rn.get("newName").and_then(|v| v.as_str()).unwrap_or("");
            let cur = p.get("name").and_then(|v| v.as_str()).unwrap_or("");
            if cur != new_name { return json!({"playlist": p, "restored": false}); }
            let old = rn.get("oldName").and_then(|v| v.as_str()).unwrap_or("");
            if let Some(o) = p.as_object_mut() { o.insert("name".into(), json!(old)); }
            now_bump(&mut p, now);
            json!({"playlist": p, "restored": true})
        }
        "createdOf" => {
            let p = payload.get("playlist").cloned().unwrap_or(json!({}));
            json!({"created": {
                "playlistId": p.get("id").cloned().unwrap_or(json!("")),
                "name": p.get("name").cloned().unwrap_or(json!("")),
                "count": tracks(&p).len(),
                "updatedAtMs": p.get("updatedAtMs").cloned().unwrap_or(json!(0)),
            }})
        }
        "undoCreated" => {
            let mut items = payload.get("items").and_then(|v| v.as_array()).cloned().unwrap_or_default();
            let created = payload.get("created").cloned().unwrap_or(json!({}));
            let id = created.get("playlistId").and_then(|v| v.as_str()).unwrap_or("");
            let pos = items.iter().position(|p| p.get("id").and_then(|v| v.as_str()) == Some(id));
            match pos {
                None => json!({"items": items, "outcome": "missing"}),
                Some(i) => {
                    let p = &items[i];
                    let name_ok = p.get("name").and_then(|v| v.as_str()) == created.get("name").and_then(|v| v.as_str());
                    let count_ok = tracks(p).len() as i64 == created.get("count").and_then(|v| v.as_i64()).unwrap_or(-1);
                    let time_ok = p.get("updatedAtMs").and_then(|v| v.as_i64()).unwrap_or(0) == created.get("updatedAtMs").and_then(|v| v.as_i64()).unwrap_or(0);
                    if name_ok && count_ok && time_ok {
                        items.remove(i);
                        json!({"items": items, "outcome": "undone"})
                    } else {
                        json!({"items": items, "outcome": "changed"})
                    }
                }
            }
        }
        "nextUndoneCreateId" => {
            let outcome = payload.get("outcome").and_then(|v| v.as_str()).unwrap_or("");
            let id = payload.get("playlistId").and_then(|v| v.as_str()).unwrap_or("");
            json!({"id": if outcome == "undone" { Value::String(id.to_string()) } else { Value::Null }})
        }
        "shouldLeaveMissing" => {
            let undone = payload.get("undoneCreateId").and_then(|v| v.as_str()).unwrap_or("");
            let id = payload.get("playlistId").and_then(|v| v.as_str()).unwrap_or("");
            json!({"leave": !id.is_empty() && undone == id})
        }
        "unresolvedTracks" => {
            let list = payload.get("tracks").and_then(|v| v.as_array()).cloned().unwrap_or_default();
            let flags = payload.get("resolved").and_then(|v| v.as_array()).cloned().unwrap_or_default();
            let mut out = Vec::new();
            for (i, t) in list.iter().enumerate() {
                let ok = flags.get(i).and_then(|v| v.as_bool()).unwrap_or(false);
                if !ok { out.push(t.clone()); }
            }
            json!({"unresolved": out})
        }
        "fileName" => json!({"name": file_name(payload.get("path").and_then(|v| v.as_str()).unwrap_or(""))}),
        "parentDir" => json!({"dir": parent_dir(payload.get("path").and_then(|v| v.as_str()).unwrap_or(""))}),
        "newId" => {
            let now = payload.get("nowMs").and_then(|v| v.as_i64()).unwrap_or(0);
            let seq = payload.get("seq").and_then(|v| v.as_i64()).unwrap_or(0);
            json!({"id": format!("p{}{}", base36(now), base36(seq))})
        }
        "matchRelink" => {
            let missing: Vec<String> = payload.get("missing").and_then(|v| v.as_array()).map(|a| a.iter().map(|x| x.as_str().unwrap_or("").to_string()).collect()).unwrap_or_default();
            let picked: Vec<String> = payload.get("picked").and_then(|v| v.as_array()).map(|a| a.iter().map(|x| x.as_str().unwrap_or("").to_string()).collect()).unwrap_or_default();
            let existing: Vec<String> = payload.get("existing").and_then(|v| v.as_array()).map(|a| a.iter().map(|x| x.as_str().unwrap_or("").to_string()).collect()).unwrap_or_default();
            let name_lc = |p: &str| file_name(p).trim().to_lowercase();
            let ext_lc = |p: &str| {
                let n = file_name(p);
                match n.rfind('.') {
                    Some(dot) if dot > 0 => n[dot..].to_lowercase(),
                    _ => String::new(),
                }
            };
            let mut by_name: std::collections::BTreeMap<String, Vec<String>> = Default::default();
            for raw in &picked {
                let key = name_lc(raw);
                if key.is_empty() { continue; }
                by_name.entry(key).or_default().push(raw.trim().to_string());
            }
            let mut counts: std::collections::BTreeMap<String, i64> = Default::default();
            for raw in &missing {
                let key = name_lc(raw);
                if key.is_empty() { continue; }
                *counts.entry(key).or_default() += 1;
            }
            let mut taken: std::collections::BTreeSet<String> = existing.iter().map(|p| p.trim().to_lowercase()).collect();
            let mut pairs = Vec::new();
            for old in &missing {
                let key = name_lc(old);
                if key.is_empty() || counts.get(&key).copied().unwrap_or(0) != 1 { continue; }
                let candidates = match by_name.get(&key) { Some(c) if c.len() == 1 => c, _ => continue };
                let next = &candidates[0];
                if ext_lc(old) != ext_lc(next) { continue; }
                if taken.contains(&next.to_lowercase()) { continue; }
                pairs.push(json!({"old": old, "new": next}));
                taken.insert(next.to_lowercase());
            }
            json!({"pairs": pairs})
        }
        "replacePath" => {
            let mut p = payload.get("playlist").cloned().unwrap_or(json!({}));
            let now = payload.get("nowMs").and_then(|v| v.as_i64()).unwrap_or(0);
            let old_key = payload.get("oldPath").and_then(|v| v.as_str()).unwrap_or("").trim().to_lowercase();
            let next = payload.get("newPath").and_then(|v| v.as_str()).unwrap_or("").trim().to_string();
            if old_key.is_empty() || next.is_empty() { return json!({"playlist": p, "replaced": false}); }
            let next_key = next.to_lowercase();
            let mut list = tracks(&p);
            let index = match list.iter().position(|t| t.to_lowercase() == old_key) {
                Some(i) => i,
                None => return json!({"playlist": p, "replaced": false}),
            };
            if list.iter().enumerate().any(|(i, t)| i != index && t.to_lowercase() == next_key) {
                return json!({"playlist": p, "replaced": false});
            }
            if list[index] == next { return json!({"playlist": p, "replaced": false}); }
            let mut sm = snaps(&p);
            let moved = sm.remove(&old_key);
            list[index] = next;
            if let Some(m) = moved { sm.insert(next_key, m); }
            set_tracks(&mut p, list);
            set_snaps(&mut p, sm);
            now_bump(&mut p, now);
            json!({"playlist": p, "replaced": true})
        }
        "putSnapshot" => {
            let mut p = payload.get("playlist").cloned().unwrap_or(json!({}));
            let key = payload.get("path").and_then(|v| v.as_str()).unwrap_or("").trim().to_lowercase();
            let snap = payload.get("snapshot").cloned().unwrap_or(Value::Null);
            if !key.is_empty() && !snap.is_null() && !snap_empty(&snap) {
                let mut sm = snaps(&p);
                sm.insert(key, snap);
                set_snaps(&mut p, sm);
            }
            json!({"playlist": p})
        }
        "snapshotOf" => {
            let key = payload.get("path").and_then(|v| v.as_str()).unwrap_or("").trim().to_lowercase();
            let snap = snaps(payload.get("playlist").unwrap_or(&Value::Null)).get(&key).cloned();
            json!({"snapshot": snap})
        }
        "sizeDelta" => {
            let old = payload.get("snapshot").and_then(|s| s.get("sizeBytes")).and_then(|v| v.as_i64()).unwrap_or(0);
            let new_size = payload.get("newSizeBytes").and_then(|v| v.as_i64()).unwrap_or(0);
            let out = if old <= 0 || new_size <= 0 { Value::Null } else {
                let diff = (new_size - old).abs();
                json!(((diff as f64 * 100.0) / old as f64).round() as i64)
            };
            json!({"percent": out})
        }
        "revertRelink" => {
            let mut p = payload.get("playlist").cloned().unwrap_or(json!({}));
            let now = payload.get("nowMs").and_then(|v| v.as_i64()).unwrap_or(0);
            let entries = payload.get("applied").and_then(|v| v.as_array()).cloned().unwrap_or_default();
            let mut restored = Vec::new();
            for e in entries {
                let old = e.get("old").and_then(|v| v.as_str()).unwrap_or("");
                let new = e.get("new").and_then(|v| v.as_str()).unwrap_or("");
                let r = handle("replacePath", &json!({"playlist": p, "oldPath": new, "newPath": old, "nowMs": now}));
                let replaced = r.get("replaced").and_then(|v| v.as_bool()).unwrap_or(false);
                p = r.get("playlist").cloned().unwrap_or(p);
                if replaced { restored.push(old.to_string()); }
            }
            json!({"playlist": p, "restored": restored})
        }
        "backfillSnapshots" => {
            let mut p = payload.get("playlist").cloned().unwrap_or(json!({}));
            let lookups = payload.get("lookups").and_then(|v| v.as_object()).cloned().unwrap_or_default();
            let list = tracks(&p);
            let mut sm = snaps(&p);
            let mut added = 0;
            for raw in list {
                let k = raw.to_lowercase();
                if sm.contains_key(&k) { continue; }
                if let Some(s) = lookups.get(&raw) {
                    if !s.is_null() && !snap_empty(s) {
                        sm.insert(k, s.clone());
                        added += 1;
                    }
                }
            }
            set_snaps(&mut p, sm);
            json!({"playlist": p, "added": added})
        }
        "resolveCover" => {
            let c = payload.get("customCover").and_then(|v| v.as_str()).unwrap_or("").trim();
            let first = payload.get("firstTrackCover").and_then(|v| v.as_str()).unwrap_or("").trim();
            json!({"cover": if c.is_empty() { first } else { c }})
        }
        "setCover" => {
            let mut p = payload.get("playlist").cloned().unwrap_or(json!({}));
            let now = payload.get("nowMs").and_then(|v| v.as_i64()).unwrap_or(0);
            let next = payload.get("path").and_then(|v| v.as_str()).unwrap_or("").trim();
            let cur = p.get("cover").or_else(|| p.get("coverPath")).and_then(|v| v.as_str()).unwrap_or("").trim();
            if cur == next { return json!({"playlist": p, "changed": false}); }
            if let Some(o) = p.as_object_mut() {
                o.remove("coverPath");
                o.insert("cover".into(), json!(next));
            }
            now_bump(&mut p, now);
            json!({"playlist": p, "changed": true})
        }
        "validateCover" => {
            let src = payload.get("sourcePath").and_then(|v| v.as_str()).unwrap_or("").trim().to_lowercase();
            let exists = payload.get("exists").and_then(|v| v.as_bool()).unwrap_or(false);
            let size = payload.get("sizeBytes").and_then(|v| v.as_i64()).unwrap_or(0);
            let issue = if src.is_empty() { "emptyPath" } else {
                let dot = src.rfind('.');
                let ext = dot.map(|d| &src[d + 1..]).unwrap_or("");
                if !matches!(ext, "png" | "jpg" | "jpeg" | "webp") { "unsupportedFormat" }
                else if !exists { "missingSource" }
                else if size <= 0 { "emptyFile" }
                else if size > 20 * 1024 * 1024 { "tooLarge" }
                else { "none" }
            };
            json!({"issue": issue})
        }
        "coverIssueMessage" => {
            let issue = payload.get("issue").and_then(|v| v.as_str()).unwrap_or("");
            json!({"message": cover_issue_message(issue)})
        }
        "coverFileBase" => json!({"base": cover_file_base(payload.get("playlistId").and_then(|v| v.as_str()).unwrap_or(""))}),
        "coverDirPath" => {
            let data = payload.get("dataDir").and_then(|v| v.as_str()).unwrap_or("");
            json!({"dir": join_path(data, "playlist_covers")})
        }
        "coverTargetPath" => {
            let data = payload.get("dataDir").and_then(|v| v.as_str()).unwrap_or("");
            let id = payload.get("playlistId").and_then(|v| v.as_str()).unwrap_or("");
            let stamp = payload.get("stampMicros").and_then(|v| v.as_i64()).unwrap_or(0);
            let dir = join_path(data, "playlist_covers");
            json!({"path": join_path(&dir, &format!("{}_{}.img", cover_file_base(id), stamp))})
        }
        "relinkMessage" => {
            let outcome = payload.get("outcome").and_then(|v| v.as_str()).unwrap_or("");
            let fixed = payload.get("fixedCount").and_then(|v| v.as_i64()).unwrap_or(0);
            let skipped = payload.get("skipped").and_then(|v| v.as_i64()).unwrap_or(0);
            let msg = match outcome {
                "pickedNothing" | "cancelled" => String::new(),
                "noMatch" => "没对上：选中的文件名和失效条目不匹配 | 同名多份或扩展名不同时需逐条指定".into(),
                "unsupported" => "这个平台暂不支持一次选多个文件，请逐条重新定位".into(),
                "applied" => {
                    if fixed == 0 { "没改成：这些条目都会与歌单里已有条目重复".into() }
                    else if skipped == 0 { format!("已重新定位 {} 首", fixed) }
                    else { format!("已重新定位 {} 首，{} 首被跳过 | 会与歌单里已有条目重复", fixed, skipped) }
                }
                _ => String::new(),
            };
            json!({"message": msg})
        }
        "relinkNotice" => {
            let outcome = payload.get("outcome").and_then(|v| v.as_str()).unwrap_or("");
            let fixed = payload.get("fixedCount").and_then(|v| v.as_i64()).unwrap_or(0);
            let skipped = payload.get("skipped").and_then(|v| v.as_i64()).unwrap_or(0);
            let notice = match outcome {
                "pickedNothing" | "cancelled" => Value::Null,
                "noMatch" => json!({"message": "没对上：选中的文件名和失效条目不匹配 | 同名多份或扩展名不同时需逐条指定", "canUndo": false, "seconds": 4}),
                "unsupported" => json!({"message": "这个平台暂不支持一次选多个文件，请逐条重新定位", "canUndo": false, "seconds": 4}),
                "applied" if fixed == 0 => json!({"message": "没改成：这些条目都会与歌单里已有条目重复", "canUndo": false, "seconds": 4}),
                "applied" => {
                    let msg = if skipped == 0 { format!("已重新定位 {} 首", fixed) }
                        else { format!("已重新定位 {} 首，{} 首被跳过 | 会与歌单里已有条目重复", fixed, skipped) };
                    json!({"message": msg, "canUndo": true, "seconds": 0})
                }
                _ => Value::Null,
            };
            json!({"notice": notice})
        }
        "singleRelinkNotice" => {
            let outcome = payload.get("outcome").and_then(|v| v.as_str()).unwrap_or("");
            let notice = match outcome {
                "pickedNothing" => Value::Null,
                "rejected" => json!({"message": "没改动：这个路径已经指向歌单里的另一条", "canUndo": false, "seconds": 4}),
                "applied" => json!({"message": "已重新定位 1 首", "canUndo": true, "seconds": 0}),
                _ => Value::Null,
            };
            json!({"notice": notice})
        }
        "undoRelinkNotice" => {
            let n = payload.get("count").and_then(|v| v.as_i64()).unwrap_or(0);
            let notice = if n <= 0 { json!({"message": "没撤回：这些条目已经不在新位置上了", "canUndo": false, "seconds": 4}) }
                else { json!({"message": format!("已撤销 {} 首，恢复原路径", n), "canUndo": false, "seconds": 4}) };
            json!({"notice": notice})
        }
        "cleanNotice" => {
            let n = payload.get("removed").and_then(|v| v.as_i64()).unwrap_or(0);
            let notice = if n > 0 { json!({"message": format!("已清掉 {} 首", n), "canUndo": true, "seconds": 0}) }
                else { json!({"message": "没有条目被移除", "canUndo": false, "seconds": 4}) };
            json!({"notice": notice})
        }
        "undoCleanNotice" => {
            let n = payload.get("count").and_then(|v| v.as_i64()).unwrap_or(0);
            let notice = if n <= 0 { json!({"message": "没撤回：这些条目已经回到歌单里了", "canUndo": false, "seconds": 4}) }
                else { json!({"message": format!("已撤销清理，恢复 {} 首", n), "canUndo": false, "seconds": 4}) };
            json!({"notice": notice})
        }
        "removeNotice" => {
            let n = payload.get("removed").and_then(|v| v.as_i64()).unwrap_or(0);
            let notice = if n > 0 { json!({"message": format!("已移除 {} 首", n), "canUndo": true, "seconds": 0}) }
                else { json!({"message": "没有条目被移除", "canUndo": false, "seconds": 4}) };
            json!({"notice": notice})
        }
        "undoRemoveNotice" => {
            let n = payload.get("count").and_then(|v| v.as_i64()).unwrap_or(0);
            let notice = if n <= 0 { json!({"message": "没撤回：这些条目已经不在歌单里了", "canUndo": false, "seconds": 4}) }
                else { json!({"message": format!("已撤销移除，恢复 {} 首", n), "canUndo": false, "seconds": 4}) };
            json!({"notice": notice})
        }
        "snackSeconds" => {
            let can_undo = payload.get("canUndo").and_then(|v| v.as_bool()).unwrap_or(false);
            let undo = payload.get("undoSeconds").and_then(|v| v.as_i64()).unwrap_or(8);
            let seconds = payload.get("seconds").and_then(|v| v.as_i64()).unwrap_or(0);
            let passive = payload.get("passiveSeconds").and_then(|v| v.as_i64()).unwrap_or(4);
            let out = if can_undo { undo } else if seconds > 0 { seconds } else { passive };
            json!({"seconds": out})
        }
        "reorderNotice" => json!({"notice": {"message": "已调整顺序", "canUndo": true, "seconds": 0}}),
        "undoReorderNotice" => {
            let restored = payload.get("restored").and_then(|v| v.as_bool()).unwrap_or(false);
            let notice = if restored { json!({"message": "已撤销排序，恢复原来的顺序", "canUndo": false, "seconds": 4}) }
                else { json!({"message": "没撤回：歌单里的歌已经变了", "canUndo": false, "seconds": 4}) };
            json!({"notice": notice})
        }
        "deletePlaylistNotice" => {
            let name = payload.get("name").and_then(|v| v.as_str()).unwrap_or("");
            json!({"notice": {"message": format!("已删除「{}」 | 磁盘文件没动", name), "canUndo": true, "seconds": 0}})
        }
        "undoDeletePlaylistNotice" => {
            let restored = payload.get("restored").and_then(|v| v.as_bool()).unwrap_or(false);
            let name = payload.get("name").and_then(|v| v.as_str()).unwrap_or("");
            let notice = if restored { json!({"message": format!("已恢复歌单「{}」", name), "canUndo": false, "seconds": 4}) }
                else { json!({"message": "没撤回：这张歌单已经在列表里了", "canUndo": false, "seconds": 4}) };
            json!({"notice": notice})
        }
        "renameNotice" => {
            let name = payload.get("name").and_then(|v| v.as_str()).unwrap_or("");
            json!({"notice": {"message": format!("已重命名为「{}」", name), "canUndo": true, "seconds": 0}})
        }
        "undoRenameNotice" => {
            let restored = payload.get("restored").and_then(|v| v.as_bool()).unwrap_or(false);
            let old = payload.get("oldName").and_then(|v| v.as_str()).unwrap_or("");
            let notice = if restored { json!({"message": format!("已恢复原名「{}」", old), "canUndo": false, "seconds": 4}) }
                else { json!({"message": "没撤回：歌单的名字又改过了", "canUndo": false, "seconds": 4}) };
            json!({"notice": notice})
        }
        "addTracksNotice" => {
            let added = payload.get("added").and_then(|v| v.as_i64()).unwrap_or(0);
            let skipped = payload.get("skipped").and_then(|v| v.as_i64()).unwrap_or(0);
            let name = payload.get("name").and_then(|v| v.as_str()).unwrap_or("");
            let notice = if added > 0 {
                let msg = if skipped > 0 { format!("已加入 {} 首到「{}」，{} 首已在里面", added, name, skipped) }
                    else { format!("已加入 {} 首到「{}」", added, name) };
                json!({"message": msg, "canUndo": true, "seconds": 0})
            } else {
                json!({"message": format!("「{}」里已经有这些歌", name), "canUndo": false, "seconds": 4})
            };
            json!({"notice": notice})
        }
        "undoAddTracksNotice" => {
            let n = payload.get("count").and_then(|v| v.as_i64()).unwrap_or(0);
            let notice = if n <= 0 { json!({"message": "没撤回：这些歌已经不在歌单里了", "canUndo": false, "seconds": 4}) }
                else { json!({"message": format!("已撤销添加，移出 {} 首", n), "canUndo": false, "seconds": 4}) };
            json!({"notice": notice})
        }
        "createPlaylistNotice" => {
            let name = payload.get("name").and_then(|v| v.as_str()).unwrap_or("");
            let count = payload.get("count").and_then(|v| v.as_i64()).unwrap_or(0);
            let msg = if count > 0 { format!("已新建「{}」 | {} 首", name, count) } else { format!("已新建「{}」", name) };
            json!({"notice": {"message": msg, "canUndo": true, "seconds": 0}})
        }
        "undoCreatePlaylistNotice" => {
            let outcome = payload.get("outcome").and_then(|v| v.as_str()).unwrap_or("");
            let msg = match outcome {
                "undone" => "已撤销新建，歌单已删掉",
                "changed" => "没撤回：这张歌单后来改过了",
                _ => "没撤回：这张歌单已经不在了",
            };
            json!({"notice": {"message": msg, "canUndo": false, "seconds": 4}})
        }
        "restoreMissingRows" => {
            let to_set = |k: &str| -> std::collections::BTreeSet<String> {
                payload.get(k).and_then(|v| v.as_array()).map(|a| a.iter().filter_map(|x| x.as_str().map(|s| s.to_string())).collect()).unwrap_or_default()
            };
            let orig_list: Vec<String> = payload.get("originalOrder").and_then(|v| v.as_array()).map(|a| a.iter().map(|x| x.as_str().unwrap_or("").to_string()).collect()).unwrap_or_default();
            let current = to_set("current");
            let restored_list: Vec<String> = payload.get("restored").and_then(|v| v.as_array()).map(|a| a.iter().map(|x| x.as_str().unwrap_or("").to_string()).collect()).unwrap_or_default();
            let back: std::collections::BTreeSet<String> = restored_list.iter().cloned().collect();
            let orig: std::collections::BTreeSet<String> = orig_list.iter().cloned().collect();
            let mut out: Vec<String> = orig_list.iter().filter(|p| current.contains(*p) || back.contains(*p)).cloned().collect();
            for p in &restored_list {
                if !orig.contains(p) { out.push(p.clone()); }
            }
            json!({"rows": out})
        }
        "appliedPairsOf" => {
            let fixed: Vec<String> = payload.get("fixed").and_then(|v| v.as_array()).map(|a| a.iter().map(|x| x.as_str().unwrap_or("").to_string()).collect()).unwrap_or_default();
            let pairs = payload.get("pairs").and_then(|v| v.as_array()).cloned().unwrap_or_default();
            let mut out = Vec::new();
            for old in fixed {
                if let Some(p) = pairs.iter().find(|p| p.get("old").and_then(|v| v.as_str()) == Some(old.as_str())) {
                    out.push(json!({"old": old, "new": p.get("new").cloned().unwrap_or(json!(""))}));
                }
            }
            json!({"pairs": out})
        }
        _ => json!({"error": format!("unknown_action: {}", action)}),
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn pl(tracks: &[&str]) -> Value {
        json!({"id": "p1", "name": " 旧名 ", "tracks": tracks, "updatedAtMs": 10})
    }

    #[test]
    fn playlist_tracks_add_remove_move_and_restore() {
        let p = pl(&["A.mp3", "b.flac"]);
        let r = handle("addTracks", &json!({"playlist": p, "paths": [" a.mp3 ", "C.mp3", "C.mp3", " "], "nowMs": 20}));
        assert_eq!(r["added"], json!(["C.mp3"]));
        assert_eq!(r["playlist"]["updatedAtMs"], 20);
        let p = r["playlist"].clone();
        let r = handle("removeTrackAt", &json!({"playlist": p, "index": 0, "nowMs": 30}));
        assert_eq!(r["removed"]["path"], "A.mp3");
        let p = r["playlist"].clone();
        let r = handle("restoreRemoved", &json!({"playlist": p, "removed": [r["removed"]], "nowMs": 40}));
        assert_eq!(r["restored"], json!(["A.mp3"]));
        assert_eq!(r["playlist"]["tracks"], json!(["A.mp3", "b.flac", "C.mp3"]));
        let r = handle("moveTrack", &json!({"playlist": r["playlist"], "from": 2, "to": 0}));
        assert_eq!(r["playlist"]["tracks"], json!(["C.mp3", "A.mp3", "b.flac"]));
    }

    #[test]
    fn playlist_visible_order_freeze_missing_slots() {
        let p = json!({"tracks": ["a4", "missing", "a1", "a3", "a2"], "updatedAtMs": 1});
        let r = handle("applyVisibleOrder", &json!({"playlist": p, "ordered": ["A1", "A2", "A3", "A4"], "resolvable": ["a1", "a2", "a3", "a4"], "nowMs": 5}));
        assert_eq!(r["applied"], true);
        assert_eq!(r["playlist"]["tracks"], json!(["a1", "missing", "a2", "a3", "a4"]));
    }

    #[test]
    fn playlist_cover_and_relink_rules() {
        let p = json!({"id": "p 1/x", "tracks": ["C:\\m\\01.flac"], "snapshots": {"c:\\m\\01.flac": {"sizeBytes": 100}}});
        let r = handle("replacePath", &json!({"playlist": p, "oldPath": "c:\\m\\01.flac", "newPath": "D:\\n\\01.flac"}));
        assert_eq!(r["replaced"], true);
        assert_eq!(r["playlist"]["tracks"], json!(["D:\\n\\01.flac"]));
        assert_eq!(r["playlist"]["snapshots"]["d:\\n\\01.flac"]["sizeBytes"], 100);
        let m = handle("matchRelink", &json!({"missing": ["C:\\m\\01.flac"], "picked": ["D:\\n\\01.flac"]}));
        assert_eq!(m["pairs"][0]["new"], "D:\\n\\01.flac");
        assert_eq!(handle("coverFileBase", &json!({"playlistId": "p 1/x"}))["base"], "pl_p_1_x");
        assert_eq!(handle("validateCover", &json!({"sourcePath": "a.gif", "exists": true, "sizeBytes": 1}))["issue"], "unsupportedFormat");
        assert_eq!(handle("coverIssueMessage", &json!({"issue": "tooLarge"}))["message"], "图片超过 20 MB，换一张小一点的吧");
    }

    #[test]
    fn playlist_file_load_save_and_cover_install_prune() {
        let mut dir = std::env::temp_dir();
        dir.push(format!("music_playlists_test_{}", std::process::id()));
        let _ = std::fs::remove_dir_all(&dir);
        std::fs::create_dir_all(&dir).unwrap();
        let dir_s = dir.to_string_lossy().to_string();
        std::fs::write(dir.join("playlists.json"), r#"{"schema":1,"playlists":[{"id":"p1","name":"","tracks":["A.mp3","", "B.mp3"],"snapshots":{"A.MP3":{"sizeBytes":12}}}]}"#).unwrap();
        let loaded = handle("loadFile", &json!({"dir": dir_s}));
        assert_eq!(loaded["playlists"][0]["name"], "未命名歌单");
        assert_eq!(loaded["playlists"][0]["tracks"], json!(["A.mp3", "B.mp3"]));
        assert_eq!(loaded["playlists"][0]["snapshots"]["a.mp3"]["sizeBytes"], 12);
        let saved = handle("saveFile", &json!({"dir": dir_s, "playlists": loaded["playlists"]}));
        assert_eq!(saved["saved"], true);
        let root: Value = serde_json::from_str(&std::fs::read_to_string(dir.join("playlists.json")).unwrap()).unwrap();
        assert_eq!(root["schema"], 3);
        let src = dir.join("cover.png");
        std::fs::write(&src, b"pngdata").unwrap();
        let r = handle("installCover", &json!({"playlistId": "p 1", "sourcePath": src.to_string_lossy(), "dataDir": dir_s, "stampMicros": 9}));
        assert_eq!(r["issue"], "none");
        let installed = r["path"].as_str().unwrap().to_string();
        assert!(installed.ends_with("pl_p_1_9.img"));
        let pruned = handle("pruneCovers", &json!({"dataDir": dir_s, "referencedPaths": []}));
        assert_eq!(pruned["deleted"], json!(["pl_p_1_9.img"]));
        let _ = std::fs::remove_dir_all(&dir);
    }
}
