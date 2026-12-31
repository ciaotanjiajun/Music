//! 存储、设置、用户状态、下载队列、音频缓存、ReplayGain 缓存与更新检查。
//! Rust 负责所有文件读写与旧数据兼容迁移；写入采用临时文件 + 原子替换。

use serde::{Deserialize, Serialize};
use serde_json::{json, Value};
use std::collections::BTreeMap;
use std::fs;
use std::path::{Path, PathBuf};

fn default_true() -> bool { true }

#[derive(Debug, Clone, Serialize, Deserialize, Default)]
pub struct DownloadTask {
    pub id: String,
    pub song_id: String,
    pub source_id: String,
    pub url: String,
    pub save_path: String,
    pub part_path: String,
    pub received_bytes: u64,
    pub total_bytes: u64,
    pub status: String,
    pub retries: u32,
    pub max_retries: u32,
    pub error: Option<String>,
    pub quality_br: i64,
    pub created_ms: u64,
    pub updated_ms: u64,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct CacheEntry {
    pub key: String,
    pub path: String,
    pub size_bytes: u64,
    pub last_access_ms: u64,
    pub quality_br: i64,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct PlayCounter {
    pub plays: u64,
    pub last_played_ms: u64,
    pub total_ms_played: u64,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct AppStore {
    pub schema_version: u32,
    pub data_root: String,
    pub settings: BTreeMap<String, Value>,
    pub profile: Value,
    pub cookies: BTreeMap<String, Value>,
    pub library_songs: Vec<Value>,
    pub playlists: Vec<Value>,
    pub liked_ids: Vec<String>,
    pub follows: Vec<String>,
    pub play_stats: BTreeMap<String, PlayCounter>,
    pub checkins: Vec<String>,
    pub downloads: BTreeMap<String, DownloadTask>,
    pub cache_index: BTreeMap<String, CacheEntry>,
    pub cache_limit_mb: u64,
    pub replay_gain: BTreeMap<String, f64>,
    #[serde(default)]
    pub replay_gain_cache: BTreeMap<String, Value>,
    pub update_state: Value,
    pub migration_log: Vec<String>,
}

impl Default for AppStore {
    fn default() -> Self {
        Self {
            schema_version: 2,
            data_root: String::new(),
            settings: BTreeMap::new(),
            profile: json!({}),
            cookies: BTreeMap::new(),
            library_songs: Vec::new(),
            playlists: Vec::new(),
            liked_ids: Vec::new(),
            follows: Vec::new(),
            play_stats: BTreeMap::new(),
            checkins: Vec::new(),
            downloads: BTreeMap::new(),
            cache_index: BTreeMap::new(),
            cache_limit_mb: 2048,
            replay_gain: BTreeMap::new(),
            replay_gain_cache: BTreeMap::new(),
            update_state: json!({}),
            migration_log: Vec::new(),
        }
    }
}

fn now_ms_from(p: &Value) -> u64 {
    p.get("nowMs").and_then(|v| v.as_u64()).unwrap_or(0)
}

fn safe_join(root: &str, rel: &str) -> String {
    let cleaned = rel.replace('\\', "/").replace("..", "_");
    let p = Path::new(root).join(cleaned.trim_start_matches('/'));
    p.to_string_lossy().to_string()
}

fn atomic_write(path: &Path, data: &str) -> Result<(), String> {
    if let Some(parent) = path.parent() {
        fs::create_dir_all(parent).map_err(|e| e.to_string())?;
    }
    let tmp = path.with_extension("tmp");
    fs::write(&tmp, data).map_err(|e| e.to_string())?;
    if path.exists() {
        let _ = fs::remove_file(path);
    }
    fs::rename(&tmp, path).map_err(|e| e.to_string())
}

impl AppStore {
    pub fn load(root: &str) -> Self {
        let mut store = AppStore::default();
        store.data_root = root.to_string();
        let core_path = Path::new(root).join("core_state.json");
        if let Ok(raw) = fs::read_to_string(&core_path) {
            if let Ok(mut loaded) = serde_json::from_str::<AppStore>(&raw) {
                loaded.data_root = root.to_string();
                return loaded;
            }
        }
        // 兼容读取旧版 music.json：保留所有原有键值与下载/缓存/登录数据。
        let legacy_path = Path::new(root).join("music.json");
        if let Ok(raw) = fs::read_to_string(&legacy_path) {
            if let Ok(Value::Object(map)) = serde_json::from_str::<Value>(&raw) {
                for (k, v) in map {
                    if k == "_schema" {
                        continue;
                    }
                    if k == "saved_cookies" {
                        if let Some(obj) = v.as_object() {
                            store.cookies = obj.iter().map(|(a, b)| (a.clone(), b.clone())).collect();
                        }
                        continue;
                    }
                    if let Some(rest) = k.strip_prefix("saved_cookie.") {
                        store.cookies.insert(rest.to_string(), v.clone());
                        continue;
                    }
                    if k.starts_with("download") || k.starts_with("cache") || k.starts_with("playlist") || k.starts_with("liked") {
                        store.settings.insert(k, v);
                        continue;
                    }
                    store.settings.insert(k, v);
                }
                store.migration_log.push(format!("migrated legacy music.json at {}", core_path.display()));
            }
        }
        let _ = store.persist();
        store
    }

    pub fn persist(&self) -> Result<(), String> {
        if self.data_root.is_empty() {
            return Ok(());
        }
        let path = Path::new(&self.data_root).join("core_state.json");
        let raw = serde_json::to_string_pretty(self).map_err(|e| e.to_string())?;
        atomic_write(&path, &raw)
    }

    fn recompute_effective_volume(settings: &mut BTreeMap<String, Value>, key: &str, v: f64) {
        let clamped = v.clamp(0.0, 1.0);
        settings.insert(key.into(), json!(clamped));
    }

    pub fn handle(&mut self, action: &str, p: &Value) -> Value {
        match action {
            "searchHistoryNormalize" => {
                let items = p.get("items").and_then(|v| v.as_array()).cloned().unwrap_or_default();
                json!({ "items": search_history_normalize(&items) })
            }
            "searchHistoryAdd" => {
                let items = p.get("items").and_then(|v| v.as_array()).cloned().unwrap_or_default();
                let query = p.get("query").and_then(|v| v.as_str()).unwrap_or("");
                json!({ "items": search_history_add(&items, query) })
            }
            "searchHistoryRemove" => {
                let items = p.get("items").and_then(|v| v.as_array()).cloned().unwrap_or_default();
                let query = p.get("query").and_then(|v| v.as_str()).unwrap_or("");
                json!({ "items": search_history_remove(&items, query) })
            }
            "searchHistoryDecode" => {
                let raw = p.get("raw").cloned().unwrap_or(Value::Null);
                json!({ "items": search_history_decode(&raw) })
            }
            "searchHistoryEncode" => {
                let items = p.get("items").and_then(|v| v.as_array()).cloned().unwrap_or_default();
                let v = Value::Array(search_history_normalize(&items));
                json!({ "encoded": v.to_string() })
            }
            "init" => {
                let root = p.get("dataRoot").and_then(|v| v.as_str()).unwrap_or("");
                if !root.is_empty() {
                    *self = AppStore::load(root);
                }
                json!({"ok": true, "dataRoot": self.data_root, "schemaVersion": self.schema_version, "migrationLog": self.migration_log})
            }
            "getSetting" => {
                let key = p.get("key").and_then(|v| v.as_str()).unwrap_or("");
                json!({"ok": true, "value": self.settings.get(key).cloned().unwrap_or(Value::Null)})
            }
            "setSetting" => {
                let key = p.get("key").and_then(|v| v.as_str()).unwrap_or("");
                if key.is_empty() {
                    return json!({"ok": false, "error": "empty_key"});
                }
                if let Some(v) = p.get("value") {
                    self.settings.insert(key.into(), v.clone());
                }
                let _ = self.persist();
                json!({"ok": true, "key": key, "value": self.settings.get(key).cloned().unwrap_or(Value::Null)})
            }
            "removeSetting" => {
                let key = p.get("key").and_then(|v| v.as_str()).unwrap_or("");
                self.settings.remove(key);
                let _ = self.persist();
                json!({"ok": true})
            }
            "allSettings" => json!({"ok": true, "settings": self.settings}),
            "getProfile" => json!({"ok": true, "profile": self.profile}),
            "savedCookieSave" => {
                let source = p.get("sourceId").and_then(|v| v.as_str()).unwrap_or("");
                let cookie = p.get("cookie").and_then(|v| v.as_str()).unwrap_or("").trim();
                if source.is_empty() || cookie.is_empty() {
                    return json!({"ok": false, "error": "empty_source_or_cookie"});
                }
                let value = json!({
                    "sourceId": source,
                    "accountId": p.get("accountId").cloned().unwrap_or(json!("")),
                    "nickname": p.get("nickname").cloned().unwrap_or(json!("")),
                    "cookie": cookie,
                    "savedAt": p.get("savedAt").cloned().unwrap_or(Value::Null)
                });
                self.settings.insert(format!("saved_cookie.{}", source), value.clone());
                let _ = self.persist();
                json!({"ok": true, "saved": value})
            }
            "savedCookieLoad" => {
                let source = p.get("sourceId").and_then(|v| v.as_str()).unwrap_or("");
                if source.is_empty() {
                    return json!({"ok": true, "saved": null});
                }
                let key = format!("saved_cookie.{}", source);
                let saved = self.settings.get(&key).cloned().and_then(|v| {
                    let cookie = v.get("cookie").and_then(|c| c.as_str()).unwrap_or("").trim().to_string();
                    if cookie.is_empty() { None } else { Some(v) }
                });
                json!({"ok": true, "saved": saved})
            }
            "savedCookieClear" => {
                let source = p.get("sourceId").and_then(|v| v.as_str()).unwrap_or("");
                self.settings.remove(&format!("saved_cookie.{}", source));
                let _ = self.persist();
                json!({"ok": true})
            }
            "setProfile" => {
                self.profile = p.get("profile").cloned().unwrap_or(json!({}));
                let _ = self.persist();
                json!({"ok": true})
            }
            "setVolumeMemory" => {
                let v = p.get("volume").and_then(|v| v.as_f64()).unwrap_or(1.0);
                let muted = p.get("muted").and_then(|v| v.as_bool()).unwrap_or(false);
                Self::recompute_effective_volume(&mut self.settings, "player_volume", v);
                self.settings.insert("player_muted".into(), json!(muted));
                let _ = self.persist();
                json!({"ok": true, "volume": self.settings.get("player_volume"), "muted": muted})
            }
            "volumeMemory" => json!({
                "ok": true,
                "volume": self.settings.get("player_volume").and_then(|v| v.as_f64()).unwrap_or(1.0),
                "muted": self.settings.get("player_muted").and_then(|v| v.as_bool()).unwrap_or(false)
            }),
            "addLiked" | "removeLiked" => {
                let id = p.get("id").and_then(|v| v.as_str()).unwrap_or("").to_string();
                if action == "addLiked" {
                    if !id.is_empty() && !self.liked_ids.contains(&id) {
                        self.liked_ids.push(id);
                    }
                } else {
                    self.liked_ids.retain(|x| x != &id);
                }
                let _ = self.persist();
                json!({"ok": true, "likedIds": self.liked_ids})
            }
            "likedIds" => json!({"ok": true, "likedIds": self.liked_ids}),
            "follow" | "unfollow" => {
                let id = p.get("id").and_then(|v| v.as_str()).unwrap_or("").to_string();
                if action == "follow" {
                    if !id.is_empty() && !self.follows.contains(&id) {
                        self.follows.push(id);
                    }
                } else {
                    self.follows.retain(|x| x != &id);
                }
                let _ = self.persist();
                json!({"ok": true, "follows": self.follows})
            }
            "markPlayed" => {
                let key = p.get("key").or_else(|| p.get("songId")).and_then(|v| v.as_str()).unwrap_or("").to_string();
                if key.is_empty() {
                    return json!({"ok": false, "error": "empty_key"});
                }
                let now = now_ms_from(p);
                let plays = {
                    let entry = self.play_stats.entry(key).or_insert(PlayCounter { plays: 0, last_played_ms: 0, total_ms_played: 0 });
                    entry.plays += 1;
                    entry.last_played_ms = now;
                    if let Some(ms) = p.get("playedMs").and_then(|v| v.as_u64()) {
                        entry.total_ms_played += ms;
                    }
                    entry.plays
                };
                let date = p.get("date").and_then(|v| v.as_str()).unwrap_or("");
                if !date.is_empty() && !self.checkins.contains(&date.to_string()) {
                    self.checkins.push(date.to_string());
                }
                let _ = self.persist();
                json!({"ok": true, "plays": plays})
            }
            "playStats" => json!({"ok": true, "stats": self.play_stats, "checkins": self.checkins}),
            "setLibrary" => {
                self.library_songs = p.get("songs").and_then(|v| v.as_array()).cloned().unwrap_or_default();
                let _ = self.persist();
                json!({"ok": true, "count": self.library_songs.len()})
            }
            "library" => json!({"ok": true, "songs": self.library_songs}),
            "setPlaylists" => {
                self.playlists = p.get("playlists").and_then(|v| v.as_array()).cloned().unwrap_or_default();
                let _ = self.persist();
                json!({"ok": true, "count": self.playlists.len()})
            }
            "playlists" => json!({"ok": true, "playlists": self.playlists}),
            "playlistCreate" => {
                let mut pl = p.get("playlist").cloned().unwrap_or(json!({}));
                if let Some(obj) = pl.as_object_mut() {
                    obj.entry("id").or_insert(json!(format!("local-{}", now_ms_from(p))));
                    obj.entry("name").or_insert(json!("新建歌单"));
                }
                self.playlists.push(pl.clone());
                let _ = self.persist();
                json!({"ok": true, "playlist": pl})
            }
            "playlistDelete" => {
                let id = p.get("id").and_then(|v| v.as_str()).unwrap_or("");
                self.playlists.retain(|pl| pl.get("id").and_then(|v| v.as_str()).unwrap_or("") != id);
                let _ = self.persist();
                json!({"ok": true})
            }
            "playlistUpdate" => {
                let id = p.get("id").and_then(|v| v.as_str()).unwrap_or("");
                let updated = p.get("playlist").cloned().unwrap_or(json!({}));
                if let Some(slot) = self.playlists.iter_mut().find(|pl| pl.get("id").and_then(|v| v.as_str()).unwrap_or("") == id) {
                    *slot = updated;
                }
                let _ = self.persist();
                json!({"ok": true})
            }
            // ---------------- 下载管理 ----------------
            "downloadEnqueue" => {
                let id = p.get("id").or_else(|| p.get("songId")).and_then(|v| v.as_str()).unwrap_or("").to_string();
                if id.is_empty() {
                    return json!({"ok": false, "error": "empty_id"});
                }
                if let Some(task) = self.downloads.get_mut(&id) {
                    if task.status == "paused" || task.status == "failed" {
                        task.status = "queued".into();
                        task.updated_ms = now_ms_from(p);
                    }
                    let snapshot = task.clone();
                    drop(task);
                    let _ = self.persist();
                    return json!({"ok": true, "task": snapshot});
                }
                let save_path = p.get("savePath").and_then(|v| v.as_str()).unwrap_or("").to_string();
                let part_path = if save_path.is_empty() {
                    String::new()
                } else {
                    format!("{}.part", save_path)
                };
                let task = DownloadTask {
                    id: id.clone(),
                    song_id: p.get("songId").and_then(|v| v.as_str()).unwrap_or(&id).to_string(),
                    source_id: p.get("sourceId").and_then(|v| v.as_str()).unwrap_or("").to_string(),
                    url: p.get("url").and_then(|v| v.as_str()).unwrap_or("").to_string(),
                    save_path,
                    part_path,
                    received_bytes: p.get("receivedBytes").and_then(|v| v.as_u64()).unwrap_or(0),
                    total_bytes: p.get("totalBytes").and_then(|v| v.as_u64()).unwrap_or(0),
                    status: "queued".into(),
                    retries: 0,
                    max_retries: p.get("maxRetries").and_then(|v| v.as_u64()).unwrap_or(3) as u32,
                    error: None,
                    quality_br: p.get("qualityBr").and_then(|v| v.as_i64()).unwrap_or(320000),
                    created_ms: now_ms_from(p),
                    updated_ms: now_ms_from(p),
                };
                self.downloads.insert(id.clone(), task.clone());
                let _ = self.persist();
                json!({"ok": true, "task": task})
            }
            "downloadStart" => {
                let id = p.get("id").and_then(|v| v.as_str()).unwrap_or("");
                let found = if let Some(t) = self.downloads.get_mut(id) {
                    if t.status == "done" {
                        return json!({"ok": false, "error": "already_done"});
                    }
                    t.status = "downloading".into();
                    t.error = None;
                    t.updated_ms = now_ms_from(p);
                    let effect = json!({"type": "download_http", "payload": {
                        "taskId": t.id, "url": t.url, "savePath": t.save_path,
                        "partPath": t.part_path, "resumeFrom": t.received_bytes,
                        "qualityBr": t.quality_br
                    }});
                    Some((t.clone(), effect))
                } else { None };
                match found {
                    Some((snap, effect)) => {
                        let _ = self.persist();
                        json!({"ok": true, "task": snap, "effect": effect})
                    }
                    None => json!({"ok": false, "error": "task_not_found"}),
                }
            }
            "downloadProgress" => {
                let id = p.get("id").and_then(|v| v.as_str()).unwrap_or("");
                let found = if let Some(t) = self.downloads.get_mut(id) {
                    if let Some(r) = p.get("receivedBytes").and_then(|v| v.as_u64()) { t.received_bytes = r; }
                    if let Some(total) = p.get("totalBytes").and_then(|v| v.as_u64()) { t.total_bytes = total; }
                    t.updated_ms = now_ms_from(p);
                    Some(t.clone())
                } else { None };
                if let Some(snap) = found {
                    let _ = self.persist();
                    return json!({"ok": true, "task": snap});
                }
                json!({"ok": false, "error": "task_not_found"})
            }
            "downloadPause" => {
                let id = p.get("id").and_then(|v| v.as_str()).unwrap_or("");
                let found = if let Some(t) = self.downloads.get_mut(id) {
                    t.status = "paused".into();
                    t.updated_ms = now_ms_from(p);
                    Some(t.clone())
                } else { None };
                if let Some(snap) = found {
                    let _ = self.persist();
                    let task_id = snap.id.clone();
                    return json!({"ok": true, "task": snap, "effect": {"type":"download_pause","payload":{"taskId": task_id}}});
                }
                json!({"ok": false, "error": "task_not_found"})
            }
            "downloadComplete" => {
                let id = p.get("id").and_then(|v| v.as_str()).unwrap_or("");
                let found = if let Some(t) = self.downloads.get_mut(id) {
                    t.status = "done".into();
                    if !t.save_path.is_empty() {
                        if t.total_bytes == 0 { t.total_bytes = t.received_bytes; }
                        let _ = fs::rename(&t.part_path, &t.save_path);
                    }
                    t.updated_ms = now_ms_from(p);
                    Some(t.clone())
                } else { None };
                if let Some(snap) = found {
                    let _ = self.persist();
                    return json!({"ok": true, "task": snap});
                }
                json!({"ok": false, "error": "task_not_found"})
            }
            "downloadFail" => {
                let id = p.get("id").and_then(|v| v.as_str()).unwrap_or("");
                let found = if let Some(t) = self.downloads.get_mut(id) {
                    t.error = Some(p.get("message").and_then(|v| v.as_str()).unwrap_or("download failed").to_string());
                    if t.retries < t.max_retries {
                        t.retries += 1;
                        t.status = "queued".into();
                    } else {
                        t.status = "failed".into();
                    }
                    t.updated_ms = now_ms_from(p);
                    Some(t.clone())
                } else { None };
                if let Some(snap) = found {
                    let will_retry = snap.status == "queued";
                    let _ = self.persist();
                    return json!({"ok": true, "task": snap, "willRetry": will_retry});
                }
                json!({"ok": false, "error": "task_not_found"})
            }
            "downloadRetry" => {
                let id = p.get("id").and_then(|v| v.as_str()).unwrap_or("");
                let found = if let Some(t) = self.downloads.get_mut(id) {
                    t.status = "queued".into();
                    t.retries = 0;
                    t.error = None;
                    t.updated_ms = now_ms_from(p);
                    Some(t.clone())
                } else { None };
                if let Some(snap) = found {
                    let _ = self.persist();
                    return json!({"ok": true, "task": snap});
                }
                json!({"ok": false, "error": "task_not_found"})
            }
            "downloadRemove" => {
                let id = p.get("id").and_then(|v| v.as_str()).unwrap_or("");
                self.downloads.remove(id);
                let _ = self.persist();
                json!({"ok": true})
            }
            "downloads" => json!({"ok": true, "tasks": self.downloads}),
            // ---------------- 音频缓存 ----------------
            "cacheLookup" => {
                let key = p.get("key").and_then(|v| v.as_str()).unwrap_or("");
                if let Some(entry) = self.cache_index.get_mut(key) {
                    entry.last_access_ms = now_ms_from(p);
                    json!({"ok": true, "hit": true, "entry": entry.clone()})
                } else {
                    json!({"ok": true, "hit": false})
                }
            }
            "cacheInsert" => {
                let key = p.get("key").and_then(|v| v.as_str()).unwrap_or("").to_string();
                if key.is_empty() {
                    return json!({"ok": false, "error": "empty_key"});
                }
                let entry = CacheEntry {
                    key: key.clone(),
                    path: p.get("path").and_then(|v| v.as_str()).unwrap_or("").to_string(),
                    size_bytes: p.get("sizeBytes").and_then(|v| v.as_u64()).unwrap_or(0),
                    last_access_ms: now_ms_from(p),
                    quality_br: p.get("qualityBr").and_then(|v| v.as_i64()).unwrap_or(320000),
                };
                self.cache_index.insert(key, entry);
                let removed = self.enforce_cache_limit();
                let _ = self.persist();
                json!({"ok": true, "removed": removed})
            }
            "cacheSetLimit" => {
                self.cache_limit_mb = p.get("limitMb").and_then(|v| v.as_u64()).unwrap_or(2048);
                let removed = self.enforce_cache_limit();
                let _ = self.persist();
                json!({"ok": true, "limitMb": self.cache_limit_mb, "removed": removed})
            }
            "cacheRemove" => {
                let key = p.get("key").and_then(|v| v.as_str()).unwrap_or("");
                let removed = self.cache_index.remove(key).map(|e| json!({"type":"cache_delete","payload":{"path":e.path}}));
                let _ = self.persist();
                json!({"ok": true, "effect": removed})
            }
            "cacheClear" => {
                let entries = self.cache_index.values().cloned().collect::<Vec<_>>();
                self.cache_index.clear();
                let _ = self.persist();
                json!({"ok": true, "cleared": entries})
            }
            "cacheStatus" => {
                let total: u64 = self.cache_index.values().map(|e| e.size_bytes).sum();
                json!({"ok": true, "entries": self.cache_index.len(), "totalBytes": total, "limitBytes": self.cache_limit_mb * 1024 * 1024, "index": self.cache_index})
            }
            // ---------------- ReplayGain ----------------
            "setReplayGain" => {
                let key = p.get("key").and_then(|v| v.as_str()).unwrap_or("").to_string();
                let gain = p.get("gainDb").and_then(|v| v.as_f64()).unwrap_or(0.0);
                self.replay_gain.insert(key, gain);
                let _ = self.persist();
                json!({"ok": true, "gainDb": gain})
            }
            "getReplayGain" => {
                let key = p.get("key").and_then(|v| v.as_str()).unwrap_or("");
                json!({"ok": true, "found": self.replay_gain.contains_key(key), "gainDb": self.replay_gain.get(key).cloned()})
            }
            "replayGainCacheGet" => {
                let path = p.get("path").and_then(|v| v.as_str()).unwrap_or("");
                let key = p.get("key").and_then(|v| v.as_str()).unwrap_or("");
                match self.replay_gain_cache.get(path) {
                    Some(e) if e.get("key").and_then(|v| v.as_str()) == Some(key) => {
                        let lufs = e.get("lufs").and_then(|v| v.as_f64()).unwrap_or(-14.0);
                        let peak = e.get("peak").and_then(|v| v.as_f64()).unwrap_or(0.0);
                        let db = replay_gain_db(lufs, peak);
                        json!({"ok": true, "hit": true, "entry": e, "gainDb": db, "gainLinear": db_to_linear(db)})
                    }
                    _ => json!({"ok": true, "hit": false}),
                }
            }
            "replayGainCachePut" => {
                let path = p.get("path").and_then(|v| v.as_str()).unwrap_or("").to_string();
                if path.is_empty() {
                    return json!({"ok": false, "error": "empty_path"});
                }
                let lufs = p.get("lufs").and_then(|v| v.as_f64()).unwrap_or(0.0);
                let peak = p.get("peak").and_then(|v| v.as_f64()).unwrap_or(0.0);
                if !lufs.is_finite() || !peak.is_finite() || peak < 0.0 {
                    return json!({"ok": false, "error": "invalid_measurement"});
                }
                let entry = json!({
                    "key": p.get("key").cloned().unwrap_or(json!("")),
                    "lufs": lufs,
                    "peak": peak,
                    "duration": p.get("duration").cloned().unwrap_or(json!(0.0)),
                    "updatedAt": now_ms_from(p)
                });
                self.replay_gain_cache.insert(path, entry);
                let _ = self.persist();
                let db = replay_gain_db(lufs, peak);
                json!({"ok": true, "gainDb": db, "gainLinear": db_to_linear(db)})
            }
            "replayGainCacheClear" => {
                self.replay_gain_cache.clear();
                let _ = self.persist();
                json!({"ok": true})
            }
            // ---------------- 更新检查 ----------------
            "checkUpdate" => {
                let current = p.get("currentVersion").and_then(|v| v.as_str()).unwrap_or("0.0.0");
                let manifest = p.get("manifest").cloned().unwrap_or(Value::Null);
                json!({"ok": true, "update": compare_update(current, &manifest), "manifest": manifest})
            }
            "saveUpdateState" => {
                self.update_state = p.get("state").cloned().unwrap_or(json!({}));
                let _ = self.persist();
                json!({"ok": true})
            }
            "snapshot" => json!({
                "ok": true,
                "settings": self.settings,
                "profile": self.profile,
                "libraryCount": self.library_songs.len(),
                "playlistCount": self.playlists.len(),
                "likedIds": self.liked_ids,
                "follows": self.follows,
                "downloads": self.downloads,
                "cacheEntries": self.cache_index.len(),
                "cacheLimitMb": self.cache_limit_mb,
                "replayGainEntries": self.replay_gain.len(),
                "updateState": self.update_state,
                "migrationLog": self.migration_log,
            }),
            _ => json!({"ok": false, "error": {"code": "unknown_action", "message": action}}),
        }
    }

    pub fn snapshot_value(&self) -> Value {
        json!({
            "ok": true,
            "settings": self.settings,
            "profile": self.profile,
            "libraryCount": self.library_songs.len(),
            "playlistCount": self.playlists.len(),
            "likedIds": self.liked_ids,
            "follows": self.follows,
            "downloads": self.downloads,
            "cacheEntries": self.cache_index.len(),
            "cacheLimitMb": self.cache_limit_mb,
            "replayGainEntries": self.replay_gain.len(),
            "updateState": self.update_state,
            "migrationLog": self.migration_log,
        })
    }

    fn enforce_cache_limit(&mut self) -> Vec<Value> {
        let limit = self.cache_limit_mb * 1024 * 1024;
        let mut total: u64 = self.cache_index.values().map(|e| e.size_bytes).sum();
        if total <= limit {
            return Vec::new();
        }
        let mut keys: Vec<(String, u64)> = self.cache_index.iter().map(|(k, e)| (k.clone(), e.last_access_ms)).collect();
        keys.sort_by_key(|(_, t)| *t);
        let mut removed = Vec::new();
        for (k, _) in keys {
            if total <= limit { break; }
            if let Some(e) = self.cache_index.remove(&k) {
                total = total.saturating_sub(e.size_bytes);
                removed.push(json!({"type":"cache_delete","payload":{"path":e.path}}));
            }
        }
        removed
    }
}

/// 比较日期版本或语义版本；仅当远端严格大于当前版本时返回可用更新。
pub fn compare_versions(current: &str, latest: &str) -> i32 {
    let parse = |s: &str| -> Vec<u64> {
        s.trim_start_matches('v')
            .split(|c| c == '.' || c == '-' || c == '+')
            .map(|p| p.parse::<u64>().unwrap_or(0))
            .collect()
    };
    let a = parse(current);
    let b = parse(latest);
    let n = a.len().max(b.len());
    for i in 0..n {
        let x = a.get(i).copied().unwrap_or(0);
        let y = b.get(i).copied().unwrap_or(0);
        if y > x { return 1; }
        if y < x { return -1; }
    }
    0
}

pub fn compare_update(current: &str, manifest: &Value) -> Value {
    let latest = manifest
        .get("version")
        .or_else(|| manifest.get("tag_name"))
        .and_then(|v| v.as_str())
        .unwrap_or("");
    let cmp = compare_versions(current, latest);
    let has_manifest = manifest.is_object() && !latest.is_empty();
    let assets = manifest
        .get("assets")
        .and_then(|v| v.as_array())
        .cloned()
        .unwrap_or_default();
    json!({
        "hasUpdate": has_manifest && cmp > 0,
        "latestVersion": latest,
        "currentVersion": current,
        "comparison": cmp,
        "assets": assets,
        "notes": manifest.get("body").or_else(|| manifest.get("notes")).cloned().unwrap_or(Value::Null),
    })
}

/// 封面候选解析与本地封面匹配。
pub fn resolve_cover(candidates: &[Value], local_files: &[String]) -> Value {
    for c in candidates {
        if let Some(u) = c.get("url").or_else(|| c.as_str().map(|_| c)).and_then(|v| v.as_str()) {
            if !u.trim().is_empty() && !u.contains("default") && !u.contains("placeholder") {
                return json!({"url": u, "source": "remote"});
            }
        }
    }
    for f in local_files {
        let lower = f.to_ascii_lowercase();
        if lower.ends_with("cover.jpg") || lower.ends_with("cover.png") || lower.ends_with("folder.jpg") {
            return json!({"url": f, "source": "local"});
        }
    }
    json!({"url": "", "source": "none"})
}

/// MV 可用性判定：有 id 且存在可播地址/清晰度时可用。
pub fn mv_available(detail: &Value) -> bool {
    let id = detail.get("id").or_else(|| detail.get("mvId")).and_then(|v| v.as_i64()).unwrap_or(0);
    let url_ok = detail
        .get("url")
        .and_then(|v| v.as_str())
        .map(|u| !u.trim().is_empty())
        .unwrap_or(false)
        || detail.get("brs").and_then(|v| v.as_object()).map(|m| !m.is_empty()).unwrap_or(false);
    id > 0 && url_ok
}

pub fn db_to_linear(db: f64) -> f64 {
    if !db.is_finite() { return 1.0; }
    10f64.powf(db / 20.0)
}

/// 目标综合响度 -14 LUFS，峰值上限 -1 dBFS，增益范围 ±12 dB。
pub fn replay_gain_db(lufs: f64, peak: f64) -> f64 {
    if !lufs.is_finite() || !peak.is_finite() || peak < 0.0 {
        return 0.0;
    }
    let mut gain = (-14.0 - lufs).clamp(-12.0, 12.0);
    if gain > 0.0 && peak > 0.0 {
        let ceiling = db_to_linear(-1.0);
        let allowed_linear = ceiling / peak;
        if allowed_linear <= 0.0 {
            return 0.0;
        }
        let peak_limited = 20.0 * allowed_linear.log10();
        if gain > peak_limited {
            gain = peak_limited;
        }
    }
    gain.clamp(-12.0, 12.0)
}

const SEARCH_HISTORY_MAX: usize = 12;

fn search_history_normalize(raw: &[Value]) -> Vec<Value> {
    let mut out: Vec<Value> = Vec::new();
    let mut seen: std::collections::HashSet<String> = std::collections::HashSet::new();
    for item in raw {
        let Some(s) = item.as_str().map(|s| s.trim()).filter(|s| !s.is_empty()) else {
            continue;
        };
        if !seen.insert(s.to_lowercase()) {
            continue;
        }
        out.push(Value::String(s.to_string()));
        if out.len() >= SEARCH_HISTORY_MAX {
            break;
        }
    }
    out
}

fn search_history_add(items: &[Value], query: &str) -> Vec<Value> {
    let base = search_history_normalize(items);
    let q = query.trim();
    if q.is_empty() {
        return base;
    }
    let key = q.to_lowercase();
    let mut out = vec![Value::String(q.to_string())];
    for e in base {
        if e.as_str().map(|s| s.to_lowercase()) == Some(key.clone()) {
            continue;
        }
        out.push(e);
        if out.len() >= SEARCH_HISTORY_MAX {
            break;
        }
    }
    out
}

fn search_history_remove(items: &[Value], query: &str) -> Vec<Value> {
    let key = query.trim().to_lowercase();
    let base = search_history_normalize(items);
    if key.is_empty() {
        return base;
    }
    base.into_iter()
        .filter(|e| e.as_str().map(|s| s.to_lowercase()) != Some(key.clone()))
        .collect()
}

fn search_history_decode(raw: &Value) -> Vec<Value> {
    let decoded = match raw {
        Value::String(s) => {
            if s.trim().is_empty() {
                return Vec::new();
            }
            match serde_json::from_str::<Value>(s) {
                Ok(v) => v,
                Err(_) => return Vec::new(),
            }
        }
        other => other.clone(),
    };
    match decoded {
        Value::Array(arr) => search_history_normalize(&arr),
        _ => Vec::new(),
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn temp_root(tag: &str) -> PathBuf {
        let mut p = std::env::temp_dir();
        p.push(format!("music_core_test_{}_{}", tag, std::process::id()));
        let _ = fs::remove_dir_all(&p);
        fs::create_dir_all(&p).unwrap();
        p
    }

    #[test]
    fn legacy_settings_migration_and_roundtrip() {
        let root = temp_root("migration");
        fs::write(root.join("music.json"), r#"{"_schema":1,"app_quality_br":128000,"saved_cookie.ncm":{"sourceId":"ncm","cookie":"MUSIC_U=abc123456"}}"#).unwrap();
        let mut s = AppStore::load(root.to_string_lossy().as_ref());
        assert_eq!(s.settings.get("app_quality_br").unwrap(), &json!(128000));
        assert!(s.cookies.contains_key("ncm"));
        s.handle("setSetting", &json!({"key": "app_show_romaji", "value": true}));
        let reloaded = AppStore::load(root.to_string_lossy().as_ref());
        assert_eq!(reloaded.settings.get("app_show_romaji").unwrap(), &json!(true));
        assert!(root.join("core_state.json").exists());
    }

    #[test]
    fn download_queue_resume_pause_retry_and_complete() {
        let root = temp_root("download");
        let mut s = AppStore::load(root.to_string_lossy().as_ref());
        let save = root.join("song.flac").to_string_lossy().to_string();
        let r = s.handle("downloadEnqueue", &json!({"id":"t1","songId":"s1","url":"https://x/a","savePath":save,"qualityBr":320000,"nowMs":10}));
        assert_eq!(r["task"]["status"], "queued");
        let r = s.handle("downloadStart", &json!({"id":"t1","nowMs":20}));
        assert_eq!(r["task"]["status"], "downloading");
        assert_eq!(r["effect"]["type"], "download_http");
        s.handle("downloadProgress", &json!({"id":"t1","receivedBytes":100,"totalBytes":300,"nowMs":30}));
        s.handle("downloadPause", &json!({"id":"t1","nowMs":40}));
        let r = s.handle("downloadStart", &json!({"id":"t1","nowMs":50}));
        assert_eq!(r["effect"]["payload"]["resumeFrom"], 100);
        s.handle("downloadFail", &json!({"id":"t1","message":"timeout","nowMs":60}));
        assert_eq!(s.downloads["t1"].status, "queued");
        s.handle("downloadComplete", &json!({"id":"t1","nowMs":70}));
        assert_eq!(s.downloads["t1"].status, "done");
    }

    #[test]
    fn cache_lru_cleanup_and_replay_gain() {
        let mut s = AppStore::default();
        s.handle("cacheSetLimit", &json!({"limitMb": 1}));
        s.handle("cacheInsert", &json!({"key":"a","path":"a", "sizeBytes": 700 * 1024, "lastAccessMs": 1}));
        s.handle("cacheInsert", &json!({"key":"b","path":"b", "sizeBytes": 700 * 1024, "lastAccessMs": 2}));
        assert!(!s.cache_index.contains_key("a"));
        assert!(s.cache_index.contains_key("b"));
        let hit = s.handle("cacheLookup", &json!({"key":"b","nowMs":9}));
        assert_eq!(hit["hit"], true);
        s.handle("setReplayGain", &json!({"key":"b","gainDb":-5.5}));
        let rg = s.handle("getReplayGain", &json!({"key":"b"}));
        assert_eq!(rg["gainDb"], -5.5);
    }

    #[test]
    fn replay_gain_cache_hit_key_mismatch_and_peak_limit() {
        let mut s = AppStore::default();
        let put = s.handle("replayGainCachePut", &json!({"path":"a.flac","key":"a.flac|10|2","lufs":-20.0,"peak":0.5,"duration":180.0,"nowMs":100}));
        assert_eq!(put["ok"], true);
        assert!(put["gainDb"].as_f64().unwrap() > 0.0);
        let hit = s.handle("replayGainCacheGet", &json!({"path":"a.flac","key":"a.flac|10|2"}));
        assert_eq!(hit["hit"], true);
        let stale = s.handle("replayGainCacheGet", &json!({"path":"a.flac","key":"a.flac|11|2"}));
        assert_eq!(stale["hit"], false);
        // 高响度峰值会把正增益压到不超过 -1 dBFS 峰值上限。
        let peak = replay_gain_db(-30.0, 1.0);
        assert!(peak <= -1.0 + 1e-9);
    }

    #[test]
    fn update_version_compare_and_assets() {
        let m = json!({"version": "2026.12.31.8", "assets": [{"name":"a.exe"}], "body":"fix"});
        let r = compare_update("2026.12.31.7", &m);
        assert_eq!(r["hasUpdate"], true);
        assert_eq!(compare_update("2026.12.31.8", &m)["hasUpdate"], false);
        assert_eq!(compare_versions("2026.12.31.9", "2026.12.31.10"), 1);
    }

    #[test]
    fn search_history_normalize_add_remove_decode() {
        let mut s = AppStore::default();
        let raw = json!(["  Flac ", "flac", "", "周杰伦", "周杰伦 ", 3]);
        let n = s.handle("searchHistoryNormalize", &json!({"items": raw}));
        assert_eq!(n["items"], json!(["Flac", "周杰伦"]));
        let added = s.handle("searchHistoryAdd", &json!({"items": ["A", "b"], "query": " a "}));
        assert_eq!(added["items"], json!(["a", "b"]));
        let removed = s.handle("searchHistoryRemove", &json!({"items": ["A", "b"], "query": "a"}));
        assert_eq!(removed["items"], json!(["b"]));
        let decoded = s.handle("searchHistoryDecode", &json!({"raw": "[\"x\",\"X\",\"y\"]"}));
        assert_eq!(decoded["items"], json!(["x", "y"]));
        assert_eq!(s.handle("searchHistoryDecode", &json!({"raw": "bad"}))["items"], json!([]));
        // 超过 12 条截断，最新置前。
        let many: Vec<Value> = (0..20).map(|i| json!(format!("q{}", i))).collect();
        let added = s.handle("searchHistoryAdd", &json!({"items": many, "query": "new"}));
        assert_eq!(added["items"].as_array().unwrap().len(), 12);
        assert_eq!(added["items"][0], "new");
    }
}
