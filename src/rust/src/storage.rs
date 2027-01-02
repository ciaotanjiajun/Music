//! 存储、设置、用户状态、下载队列、音频缓存、ReplayGain 缓存与更新检查。
//! Rust 负责所有文件读写与旧数据兼容迁移；写入采用临时文件 + 原子替换。

use base64::Engine as _;
use serde::{Deserialize, Serialize};
use serde_json::{json, Value};
use std::collections::BTreeMap;
use std::fs;
use std::path::{Path, PathBuf};
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::{Condvar, Mutex, OnceLock};

struct PersistState {
    /// 完整状态（曲库/歌单/下载/缓存索引等低频变更）按 data_root 合并待写。
    full: Vec<(u64, AppStore)>,
    /// 设置单独拆文件写，只克隆 settings 小表；同一文件排队合并。
    settings: Vec<(u64, String, BTreeMap<String, Value>)>,
    /// 播放统计单独拆文件写（markPlayed 高频路径不再整份重写 AppStore）。
    play_stats: Vec<(u64, String, BTreeMap<String, PlayCounter>, Vec<String>)>,
    seq: u64,
    done: u64,
}

fn persist_state() -> &'static Mutex<PersistState> {
    static S: OnceLock<Mutex<PersistState>> = OnceLock::new();
    S.get_or_init(|| Mutex::new(PersistState {
        full: Vec::new(),
        settings: Vec::new(),
        play_stats: Vec::new(),
        seq: 0,
        done: 0,
    }))
}
fn persist_take_cv() -> &'static Condvar {
    static C: OnceLock<Condvar> = OnceLock::new();
    C.get_or_init(Condvar::new)
}
fn persist_done_cv() -> &'static Condvar {
    static C: OnceLock<Condvar> = OnceLock::new();
    C.get_or_init(Condvar::new)
}

fn settings_file_path(root: &str) -> PathBuf {
    Path::new(root).join("core_state.settings.json")
}

fn play_stats_file_path(root: &str) -> PathBuf {
    Path::new(root).join("core_state.stats.json")
}

fn ensure_persist_writer() {
    static STARTED: AtomicBool = AtomicBool::new(false);
    if STARTED.swap(true, Ordering::SeqCst) { return; }
    let _ = std::thread::Builder::new()
        .name("music-store-writer".into())
        .spawn(|| loop {
            let (full, settings, stats) = {
                let mut state = match persist_state().lock() { Ok(g) => g, Err(p) => p.into_inner() };
                loop {
                    if !state.full.is_empty() || !state.settings.is_empty() || !state.play_stats.is_empty() {
                        break (std::mem::take(&mut state.full), std::mem::take(&mut state.settings), std::mem::take(&mut state.play_stats));
                    }
                    state = match persist_take_cv().wait(state) { Ok(g) => g, Err(p) => p.into_inner() };
                }
            };
            let mut max_seq = 0u64;
            // 写盘、序列化全部在后台线程完成，不持有 MusicCore 全局锁；全部使用紧凑 JSON。
            for (seq, store) in full {
                max_seq = max_seq.max(seq);
                if !store.data_root.is_empty() {
                    let path = Path::new(&store.data_root).join("core_state.json");
                    if let Ok(raw) = serde_json::to_string(&store) {
                        let _ = atomic_write(&path, &raw);
                    }
                }
            }
            for (seq, root, settings) in settings {
                max_seq = max_seq.max(seq);
                if !root.is_empty() {
                    let payload = json!({ "settings": settings });
                    if let Ok(raw) = serde_json::to_string(&payload) {
                        let _ = atomic_write(&settings_file_path(&root), &raw);
                    }
                }
            }
            for (seq, root, stats, checkins) in stats {
                max_seq = max_seq.max(seq);
                if !root.is_empty() {
                    let payload = json!({ "play_stats": stats, "checkins": checkins });
                    if let Ok(raw) = serde_json::to_string(&payload) {
                        let _ = atomic_write(&play_stats_file_path(&root), &raw);
                    }
                }
            }
            let mut state = match persist_state().lock() { Ok(g) => g, Err(p) => p.into_inner() };
            if max_seq > state.done { state.done = max_seq; }
            persist_done_cv().notify_all();
        });
}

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
                loaded.load_scoped_overlays();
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
        store.load_scoped_overlays();
        let _ = store.persist();
        store
    }

    /// 合并独立拆分的设置与播放统计文件：文件不存在时不影响完整快照。
    fn load_scoped_overlays(&mut self) {
        if self.data_root.is_empty() {
            return;
        }
        if let Ok(raw) = fs::read_to_string(settings_file_path(&self.data_root)) {
            if let Ok(value) = serde_json::from_str::<Value>(&raw) {
                if let Some(map) = value.get("settings").and_then(|v| v.as_object()) {
                    for (k, v) in map {
                        self.settings.insert(k.clone(), v.clone());
                    }
                }
            }
        }
        if let Ok(raw) = fs::read_to_string(play_stats_file_path(&self.data_root)) {
            if let Ok(value) = serde_json::from_str::<Value>(&raw) {
                if let Some(map) = value.get("play_stats") {
                    if let Ok(stats) = serde_json::from_value::<BTreeMap<String, PlayCounter>>(map.clone()) {
                        self.play_stats = stats;
                    }
                }
                if let Some(items) = value.get("checkins").and_then(|v| v.as_array()) {
                    self.checkins = items.iter().filter_map(|x| x.as_str().map(|s| s.to_string())).collect();
                }
            }
        }
    }

    /// 完整状态入队（曲库、歌单、下载、缓存索引等低频变更）。
    pub fn persist(&self) -> Result<(), String> {
        if self.data_root.is_empty() {
            return Ok(());
        }
        ensure_persist_writer();
        let mut state = match persist_state().lock() { Ok(g) => g, Err(p) => p.into_inner() };
        state.seq += 1;
        let seq = state.seq;
        if let Some(existing) = state.full.iter_mut().find(|(_, s)| s.data_root == self.data_root) {
            *existing = (seq, self.clone());
        } else {
            state.full.push((seq, self.clone()));
        }
        persist_take_cv().notify_one();
        Ok(())
    }

    /// 只持久化设置小表到独立文件，不克隆曲库/歌单/统计/下载/缓存索引。
    pub fn persist_settings(&self) -> Result<(), String> {
        if self.data_root.is_empty() {
            return Ok(());
        }
        ensure_persist_writer();
        let mut state = match persist_state().lock() { Ok(g) => g, Err(p) => p.into_inner() };
        state.seq += 1;
        let seq = state.seq;
        if let Some(existing) = state.settings.iter_mut().find(|(_, root, _)| root == &self.data_root) {
            *existing = (seq, self.data_root.clone(), self.settings.clone());
        } else {
            state.settings.push((seq, self.data_root.clone(), self.settings.clone()));
        }
        persist_take_cv().notify_one();
        Ok(())
    }

    /// 只持久化播放统计小表到独立文件。
    pub fn persist_play_stats(&self) -> Result<(), String> {
        if self.data_root.is_empty() {
            return Ok(());
        }
        ensure_persist_writer();
        let mut state = match persist_state().lock() { Ok(g) => g, Err(p) => p.into_inner() };
        state.seq += 1;
        let seq = state.seq;
        if let Some(existing) = state.play_stats.iter_mut().find(|(_, root, _, _)| root == &self.data_root) {
            *existing = (seq, self.data_root.clone(), self.play_stats.clone(), self.checkins.clone());
        } else {
            state.play_stats.push((seq, self.data_root.clone(), self.play_stats.clone(), self.checkins.clone()));
        }
        persist_take_cv().notify_one();
        Ok(())
    }

    /// 等待此前提交的写盘完成（测试或退出前使用）。
    pub fn persist_flush(timeout_ms: u64) -> bool {
        ensure_persist_writer();
        let target = match persist_state().lock() { Ok(g) => g.seq, Err(p) => p.into_inner().seq };
        let deadline = std::time::Instant::now() + std::time::Duration::from_millis(timeout_ms);
        let mut state = match persist_state().lock() { Ok(g) => g, Err(p) => p.into_inner() };
        while state.done < target {
            let now = std::time::Instant::now();
            if now >= deadline { return false; }
            let (guard, res) = match persist_done_cv().wait_timeout(state, deadline - now) {
                Ok(v) => v,
                Err(p) => p.into_inner(),
            };
            state = guard;
            if res.timed_out() && state.done < target { return false; }
        }
        true
    }

    fn recompute_effective_volume(settings: &mut BTreeMap<String, Value>, key: &str, v: f64) {
        let clamped = v.clamp(0.0, 1.0);
        settings.insert(key.into(), json!(clamped));
    }

    fn sha256_file(path: &str) -> Result<(String, u64), String> {
    use sha2::{Digest, Sha256};
    use std::io::Read;
    let mut file = std::fs::File::open(path).map_err(|e| e.to_string())?;
    let mut hasher = Sha256::new();
    let mut buf = [0u8; 64 * 1024];
    let mut size: u64 = 0;
    loop {
        let n = file.read(&mut buf).map_err(|e| e.to_string())?;
        if n == 0 {
            break;
        }
        hasher.update(&buf[..n]);
        size += n as u64;
    }
    let digest = hasher.finalize();
    let mut out = String::with_capacity(64);
    for b in digest {
        out.push_str(&format!("{:02x}", b));
    }
    Ok((out, size))
}

pub fn handle(&mut self, action: &str, p: &Value) -> Value {
        match action {
            "metaStem" => {
                let path = p.get("path").and_then(|v| v.as_str()).unwrap_or("");
                let name = path.rsplit(['\\', '/']).next().unwrap_or(path);
                let stem = match name.rfind('.') {
                    Some(dot) if dot > 0 => Some(&path[..path.len() - (name.len() - dot)]),
                    _ => None,
                };
                json!({ "stem": stem })
            }
            "metaIsHttp" => {
                let url = p.get("url").and_then(|v| v.as_str()).unwrap_or("");
                json!({ "ok": url.starts_with("http://") || url.starts_with("https://") })
            }
            "metaSniffImage" => {
                let b: Vec<u8> = p.get("bytes").and_then(|v| v.as_array()).map(|a| a.iter().filter_map(|x| x.as_u64().map(|n| n as u8)).collect()).unwrap_or_default();
                json!({ "ext": sniff_image_ext(&b) })
            }
            "metaPayload" => {
                let mut obj = serde_json::Map::new();
                obj.insert("title".into(), p.get("title").cloned().unwrap_or(json!("")));
                obj.insert("artists".into(), p.get("artists").cloned().unwrap_or(json!([])));
                obj.insert("album".into(), p.get("album").cloned().unwrap_or(json!("")));
                let artists = p.get("artists").and_then(|v| v.as_array()).cloned().unwrap_or_default();
                obj.insert("albumArtist".into(), artists.first().cloned().unwrap_or(json!("")));
                let sid = p.get("sourceId").and_then(|v| v.as_str()).unwrap_or("").trim();
                if !sid.is_empty() { obj.insert("sourceId".into(), json!(sid)); }
                json!({ "json": Value::Object(obj).to_string() })
            }
            "metaExistingCover" => {
                let stem = p.get("stem").and_then(|v| v.as_str()).unwrap_or("");
                let mut found: Option<String> = None;
                for ext in [".jpg", ".jpeg", ".png", ".webp"] {
                    let path = format!("{}{}", stem, ext);
                    if let Ok(meta) = fs::metadata(&path) {
                        if meta.is_file() && meta.len() > 0 { found = Some(path); break; }
                    }
                }
                json!({ "path": found })
            }
            "metaNonEmpty" => {
                let path = p.get("path").and_then(|v| v.as_str()).unwrap_or("");
                let non_empty = fs::metadata(path).map(|m| m.is_file() && m.len() > 0).unwrap_or(false);
                json!({ "nonEmpty": non_empty })
            }
            "metaWriteAtomic" => {
                let path = p.get("path").and_then(|v| v.as_str()).unwrap_or("");
                let bytes: Vec<u8> = if let Some(text) = p.get("text").and_then(|v| v.as_str()) {
                    text.as_bytes().to_vec()
                } else {
                    base64::engine::general_purpose::STANDARD
                        .decode(p.get("bytesBase64").and_then(|v| v.as_str()).unwrap_or(""))
                        .unwrap_or_default()
                };
                if path.is_empty() || bytes.is_empty() {
                    return json!({ "ok": false });
                }
                let tmp = format!("{}.part", path);
                let write_ok = fs::write(&tmp, &bytes).is_ok();
                let mut ok = false;
                if write_ok {
                    let _ = fs::remove_file(path);
                    ok = fs::rename(&tmp, path).is_ok();
                }
                if !ok {
                    let _ = fs::remove_file(&tmp);
                }
                json!({ "ok": ok })
            }
            "downloadParseRange" => {
                let raw = p.get("raw").and_then(|v| v.as_str()).unwrap_or("").trim();
                let rest = strip_bytes_unit(raw).unwrap_or("");
                let mut parsed = json!({ "valid": false });
                if let Some((span, total_raw)) = rest.split_once('/') {
                    let mut parts = span.splitn(2, '-');
                    let start = parts.next().and_then(|s| s.parse::<i64>().ok());
                    let end = parts.next().and_then(|s| s.parse::<i64>().ok());
                    let total_ok = total_raw == "*" || total_raw.parse::<i64>().is_ok();
                    if let (Some(start), Some(end)) = (start, end) {
                        if total_ok {
                            let total = if total_raw == "*" { None } else { total_raw.parse::<i64>().ok() };
                            parsed = json!({ "valid": true, "start": start, "end": end, "total": total });
                        }
                    }
                }
                parsed
            }
            "downloadParseUnsatisfied" => {
                let raw = p.get("raw").and_then(|v| v.as_str()).unwrap_or("").trim();
                let rest = strip_bytes_unit(raw).unwrap_or("");
                let mut parsed = json!({ "valid": false });
                if let Some(total_raw) = rest.strip_prefix("*/") {
                    let total_ok = total_raw == "*" || total_raw.parse::<i64>().is_ok();
                    if total_ok {
                        let total = if total_raw == "*" { None } else { total_raw.parse::<i64>().ok() };
                        parsed = json!({ "valid": true, "total": total });
                    }
                }
                parsed
            }
            "downloadRangeValid" => {
                let existing = p.get("existing").and_then(|v| v.as_i64()).unwrap_or(0);
                let range = p.get("range");
                let valid = existing > 0 && match range {
                    Some(r) if r.is_object() => {
                        let start = r.get("start").and_then(|v| v.as_i64());
                        let end = r.get("end").and_then(|v| v.as_i64());
                        let total = r.get("total").and_then(|v| v.as_i64());
                        matches!((start, end, total), (Some(s), Some(e), Some(t)) if s == existing && e >= s && e < t)
                    }
                    _ => false,
                };
                json!({ "valid": valid })
            }
            "downloadMetaValidator" => {
                let etag = p.get("etag").and_then(|v| v.as_str()).unwrap_or("").trim();
                if !etag.is_empty() {
                    json!({ "validator": etag })
                } else {
                    let lm = p.get("lastModified").and_then(|v| v.as_str()).unwrap_or("").trim();
                    json!({ "validator": if lm.is_empty() { Value::Null } else { json!(lm) } })
                }
            }
            "downloadTimeoutLabel" => {
                let ms = p.get("ms").and_then(|v| v.as_i64()).unwrap_or(0);
                let text = if ms < 1000 { format!("{} 毫秒", ms) } else { format!("{} 秒", ms / 1000) };
                json!({ "text": text })
            }
            "downloadAudioExtension" => {
                let url = p.get("url").and_then(|v| v.as_str()).unwrap_or("");
                json!({ "extension": audio_extension_from_url(url) })
            }
            "downloadSafeStem" => {
                let raw = p.get("raw").and_then(|v| v.as_str()).unwrap_or("");
                json!({ "stem": safe_download_stem(raw) })
            }
            "downloadFileName" => {
                let stem = p.get("stem").and_then(|v| v.as_str()).unwrap_or("");
                let ext = p.get("extension").and_then(|v| v.as_str()).unwrap_or("");
                if !SUPPORTED_AUDIO_EXTENSIONS.contains(&ext) {
                    json!({ "ok": false, "error": "不受支持的音频扩展名" })
                } else {
                    json!({ "ok": true, "name": format!("{}{}", safe_download_stem(stem), ext) })
                }
            }
            "downloadPartialPath" => {
                let path = p.get("path").and_then(|v| v.as_str()).unwrap_or("");
                json!({ "path": format!("{}.part", path) })
            }
            "downloadMetaPath" => {
                let path = p.get("path").and_then(|v| v.as_str()).unwrap_or("");
                json!({ "path": format!("{}.part.meta", path) })
            }
            "downloadContentLengthError" => {
                let len = p.get("contentLength").and_then(|v| v.as_i64()).unwrap_or(-1);
                let got = p.get("receivedBytes").and_then(|v| v.as_i64()).unwrap_or(0);
                json!({ "message": content_length_error(len, got) })
            }
            "downloadRuleProgress" => {
                let got = p.get("receivedBytes").and_then(|v| v.as_i64()).unwrap_or(0);
                let total = p.get("totalBytes").and_then(|v| v.as_i64()).unwrap_or(0);
                json!({ "progress": if total <= 0 { 0.0 } else if got <= 0 { 0.0 } else { (got as f64 / total as f64).min(1.0) } })
            }
            "audioCacheExtFromContentType" => {
                let m = p.get("mime").and_then(|v| v.as_str()).unwrap_or("").to_lowercase();
                let ext = if m.contains("flac") { Some("flac") }
                    else if m.contains("mpeg") || m.contains("mp3") { Some("mp3") }
                    else if m.contains("mp4") || m.contains("m4a") { Some("m4a") }
                    else if m.contains("ogg") || m.contains("opus") { Some("ogg") }
                    else if m.contains("wav") { Some("wav") }
                    else if m.contains("aac") { Some("aac") } else { None };
                json!({"ext": ext})
            }
            "audioCacheExtFromUrl" => {
                let url = p.get("url").and_then(|v| v.as_str()).unwrap_or("");
                let path = url.split(['?', '#']).next().unwrap_or("");
                let seg = path.rsplit('/').next().unwrap_or("");
                let ext = seg.rsplit_once('.').map(|(_, e)| e.to_lowercase()).filter(|e| matches!(e.as_str(), "mp3" | "flac" | "m4a" | "aac" | "ogg" | "oga" | "opus" | "wav"));
                json!({"ext": ext})
            }
            "audioCacheGuessExt" => {
                let u = p.get("coverUrl").and_then(|v| v.as_str()).unwrap_or("").to_lowercase();
                json!({"ext": if u.ends_with(".flac") { "flac" } else { "mp3" }})
            }
            "audioCacheLoad" => {
                let dir = p.get("cacheDir").and_then(|v| v.as_str()).unwrap_or("");
                let limit = p.get("limitBytes").and_then(|v| v.as_i64()).unwrap_or(0);
                let clean_orphans = p.get("canCleanOrphans").and_then(|v| v.as_bool()).unwrap_or(true);
                let root = PathBuf::from(dir);
                let _ = fs::create_dir_all(&root);
                let index_path = root.join("index.json");
                let mut entries: Vec<Value> = Vec::new();
                if let Some(raw) = fs::read_to_string(&index_path).ok().and_then(|t| serde_json::from_str::<Value>(&t).ok()) {
                    if let Some(list) = raw.get("entries").and_then(|v| v.as_array()) {
                        for e in list {
                            let key = e.get("key").and_then(|v| v.as_str()).unwrap_or("");
                            let file = e.get("file").and_then(|v| v.as_str()).unwrap_or("");
                            if key.is_empty() || file.is_empty() { continue; }
                            let fpath = root.join(file);
                            let Ok(meta) = fs::metadata(&fpath) else { continue; };
                            if !meta.is_file() { continue; }
                            let len = meta.len() as i64;
                            if len <= 0 { continue; }
                            let mut o = e.clone();
                            if let Some(m) = o.as_object_mut() {
                                m.insert("size".into(), json!(len));
                                m.entry("br").or_insert(json!(0));
                                m.entry("savedAt").or_insert(json!(0));
                                m.entry("lastAccess").or_insert(json!(0));
                                m.entry("title").or_insert(json!(""));
                                m.entry("artist").or_insert(json!(""));
                            }
                            entries.push(o);
                        }
                    }
                }
                if clean_orphans {
                    let referenced: std::collections::BTreeSet<String> = entries.iter().filter_map(|e| e.get("file").and_then(|v| v.as_str()).map(|s| s.to_string())).collect();
                    if let Ok(rd) = fs::read_dir(&root) {
                        for item in rd.flatten() {
                            let path = item.path();
                            if !path.is_file() { continue; }
                            let name = item.file_name().to_string_lossy().to_string();
                            if name == "index.json" || name.ends_with(".part") { continue; }
                            if !referenced.contains(&name) { let _ = fs::remove_file(&path); }
                        }
                    }
                }
                let kept = trim_cache_entries(&root, entries, limit);
                let payload = json!({"version": 1, "entries": kept});
                let _ = fs::create_dir_all(&root);
                let _ = atomic_write(&index_path, &payload.to_string());
                json!({"entries": kept})
            }
            "audioCacheTrim" => {
                let dir = p.get("cacheDir").and_then(|v| v.as_str()).unwrap_or("");
                let limit = p.get("limitBytes").and_then(|v| v.as_i64()).unwrap_or(0);
                let entries = p.get("entries").and_then(|v| v.as_array()).cloned().unwrap_or_default();
                json!({"entries": trim_cache_entries(Path::new(dir), entries, limit)})
            }
            "audioCachePersist" => {
                let dir = p.get("cacheDir").and_then(|v| v.as_str()).unwrap_or("");
                let entries = p.get("entries").cloned().unwrap_or(json!([]));
                let root = Path::new(dir);
                let _ = fs::create_dir_all(root);
                let payload = json!({"version": 1, "entries": entries});
                json!({"saved": atomic_write(&root.join("index.json"), &payload.to_string()).is_ok()})
            }
            "audioCacheCheckFile" => {
                let dir = p.get("cacheDir").and_then(|v| v.as_str()).unwrap_or("");
                let file = p.get("file").and_then(|v| v.as_str()).unwrap_or("");
                let path = Path::new(dir).join(file);
                let ok = fs::metadata(&path).map(|m| m.is_file() && m.len() > 0).unwrap_or(false);
                json!({"ok": ok})
            }
            "audioCacheRemoveFile" => {
                let dir = p.get("cacheDir").and_then(|v| v.as_str()).unwrap_or("");
                let file = p.get("file").and_then(|v| v.as_str()).unwrap_or("");
                json!({"removed": fs::remove_file(Path::new(dir).join(file)).is_ok()})
            }
            "clearFilesInDir" => {
                let dir = p.get("dir").and_then(|v| v.as_str()).unwrap_or("");
                let root = Path::new(dir);
                if root.is_dir() {
                    if let Ok(rd) = fs::read_dir(root) {
                        for item in rd.flatten() {
                            if item.path().is_file() { let _ = fs::remove_file(item.path()); }
                        }
                    }
                }
                json!({"cleared": true})
            }
            "downloadTasksEncode" => {
                let tasks = p.get("tasks").and_then(|v| v.as_array()).cloned().unwrap_or_default();
                let list: Vec<Value> = tasks.into_iter().filter(|t| t.get("status").and_then(|v| v.as_str()) != Some("done")).collect();
                let payload = json!({"version": 1, "tasks": list});
                json!({"json": payload.to_string()})
            }
            "downloadTasksDecode" => {
                let raw = p.get("raw").and_then(|v| v.as_str()).unwrap_or("");
                let parsed: Value = serde_json::from_str(raw).unwrap_or(Value::Null);
                let mut out: Vec<Value> = Vec::new();
                let mut seen: std::collections::BTreeSet<String> = std::collections::BTreeSet::new();
                if let Some(list) = parsed.get("tasks").and_then(|v| v.as_array()) {
                    for item in list {
                        let Some(song) = item.get("song").and_then(|v| v.as_object()) else { continue; };
                        if song.contains_key("filePath") && !song.get("filePath").is_none() { continue; }
                        let id = song.get("id").and_then(|v| v.as_i64()).or_else(|| song.get("id").and_then(|v| v.as_str()).and_then(|s| s.parse().ok())).unwrap_or(0);
                        let name = song.get("name").and_then(|v| v.as_str()).unwrap_or("");
                        if id == 0 && name.trim().is_empty() { continue; }
                        let source_id = song.get("sourceId").and_then(|v| v.as_str()).unwrap_or("");
                        let key = format!("{}\u{0000}{}", source_id, id);
                        if !seen.insert(key) { continue; }
                        let status = match item.get("status").and_then(|v| v.as_str()).unwrap_or("") {
                            "waiting" | "downloading" => "waiting",
                            "error" => "error",
                            "canceled" => "canceled",
                            _ => continue,
                        };
                        let progress = match item.get("progress") {
                            Some(Value::Number(n)) => n.as_f64().unwrap_or(0.0).clamp(0.0, 1.0),
                            Some(Value::String(s)) => s.parse::<f64>().unwrap_or(0.0).clamp(0.0, 1.0),
                            _ => 0.0,
                        };
                        let error = item.get("error").and_then(|v| v.as_str()).map(|s| json!(s)).unwrap_or(Value::Null);
                        let path = item.get("path").and_then(|v| v.as_str()).map(|s| json!(s)).unwrap_or(Value::Null);
                        out.push(json!({"song": song, "status": status, "progress": progress, "error": error, "path": path}));
                    }
                }
                json!({"tasks": out})
            }
            "downloadDefaultDir" => {
                let android = p.get("isAndroid").and_then(|v| v.as_bool()).unwrap_or(false);
                if android { return json!({"dir": "/storage/emulated/0/Music"}); }
                json!({"dir": home_dir().join("Music").to_string_lossy()})
            }
            "downloadLegacyDefaultDir" => json!({"dir": home_dir().join("Music").join("音乐下载").to_string_lossy()}),
            "downloadIsLegacyDefaultPath" => {
                let saved = p.get("saved").and_then(|v| v.as_str()).unwrap_or("");
                let android = p.get("isAndroid").and_then(|v| v.as_bool()).unwrap_or(false);
                let legacy = home_dir().join("Music").join("音乐下载");
                let mut yes = Path::new(saved) == legacy;
                if !yes && android {
                    let s = saved.replace('\\', "/").to_lowercase();
                    yes = s.ends_with("/android/data/com.rinagi.music/files/music/音乐下载") || s == "/music/音乐下载";
                }
                json!({"legacy": yes})
            }
            "downloadNeedsAllFiles" => {
                let dir = p.get("dir").and_then(|v| v.as_str()).unwrap_or("");
                let lower = dir.replace('\\', "/").to_lowercase();
                let needs = lower.starts_with("/storage/") && !lower.contains("/android/data/") && !lower.contains("/android/obb/");
                json!({"needs": needs})
            }
            "downloadValidateDir" => {
                let is_windows = p.get("isWindows").and_then(|v| v.as_bool()).unwrap_or(false);
                let sep = if is_windows { '\\' } else { '/' };
                let raw = p.get("path").and_then(|v| v.as_str()).unwrap_or("");
                let mut normalized = String::new();
                let mut last_sep = false;
                for c in raw.trim().chars() {
                    if c == '/' || c == '\\' {
                        if !last_sep { normalized.push(sep); last_sep = true; }
                    } else { normalized.push(c); last_sep = false; }
                }
                if normalized.chars().count() > 1 && normalized.ends_with(sep) { normalized.pop(); }
                if normalized.trim().is_empty() {
                    return json!({"ok": false, "error": "保存位置不能为空"});
                }
                let b = normalized.as_bytes();
                let absolute = if is_windows {
                    (b.len() >= 3 && b[0].is_ascii_alphabetic() && b[1] == b':' && b[2] == b'\\') || normalized.starts_with("\\\\")
                } else { normalized.starts_with('/') };
                if !absolute {
                    return json!({"ok": false, "error": "请输入完整路径 | 例如 D:\\音乐 或 /storage/emulated/0/Music"});
                }
                json!({"ok": true, "path": normalized})
            }
            "downloadProbeDir" => {
                let path = p.get("path").and_then(|v| v.as_str()).unwrap_or("");
                let root = Path::new(path);
                if fs::create_dir_all(root).is_err() || !root.is_dir() {
                    return json!({"ok": false, "error": "无法创建保存目录"});
                }
                let probe = root.join(".doubao_write_probe");
                let ok = fs::write(&probe, b"ok").is_ok() && fs::remove_file(&probe).is_ok();
                if ok { json!({"ok": true}) } else { json!({"ok": false, "error": "目录不可写"}) }
            }
            "downloadCleanupPartial" => {
                let final_path = p.get("path").and_then(|v| v.as_str()).unwrap_or("");
                if !final_path.is_empty() {
                    let _ = fs::remove_file(format!("{}.part", final_path));
                    let _ = fs::remove_file(format!("{}.part.meta", final_path));
                }
                json!({"cleaned": true})
            }
            "playStatsParse" => {
                let raw = p.get("raw").cloned().unwrap_or(Value::Null);
                let body = raw.get("stats").cloned().unwrap_or(Value::Null);
                let mut out = serde_json::Map::new();
                if let Some(map) = body.as_object() {
                    for (k, v) in map {
                        let key = k.trim().to_lowercase();
                        if key.is_empty() { continue; }
                        let Some(obj) = v.as_object() else { continue; };
                        let int_of = |key: &str| -> i64 {
                            match obj.get(key) {
                                Some(Value::Number(n)) => n.as_i64().or_else(|| n.as_f64().map(|f| f.trunc() as i64)).unwrap_or(0).max(0),
                                Some(Value::String(s)) => s.trim().parse::<i64>().unwrap_or(0).max(0),
                                Some(Value::Bool(b)) => if *b { 1 } else { 0 },
                                _ => 0,
                            }
                        };
                        let c = int_of("c");
                        let t = int_of("t");
                        let m = int_of("m");
                        if c == 0 && t == 0 { continue; }
                        let mut x = serde_json::Map::new();
                        x.insert("c".into(), json!(c));
                        x.insert("t".into(), json!(t));
                        if m > 0 { x.insert("m".into(), json!(m)); }
                        out.insert(key, Value::Object(x));
                    }
                }
                json!({ "stats": out })
            }
            "playDaysParse" => {
                let raw = p.get("raw").cloned().unwrap_or(Value::Null);
                let body = raw.get("days").cloned().unwrap_or(Value::Null);
                let mut out = serde_json::Map::new();
                if let Some(map) = body.as_object() {
                    for (k, v) in map {
                        if parse_day_key(k).is_none() { continue; }
                        let Some(obj) = v.as_object() else { continue; };
                        let int_of = |key: &str| -> i64 {
                            match obj.get(key) {
                                Some(Value::Number(n)) => n.as_i64().or_else(|| n.as_f64().map(|f| f.trunc() as i64)).unwrap_or(0).max(0),
                                Some(Value::String(s)) => s.trim().parse::<i64>().unwrap_or(0).max(0),
                                Some(Value::Bool(b)) => if *b { 1 } else { 0 },
                                _ => 0,
                            }
                        };
                        let plays = int_of("p").min(1_i64 << 30);
                        let listened = int_of("m").min(1_i64 << 40);
                        if plays == 0 && listened == 0 { continue; }
                        let mut x = serde_json::Map::new();
                        if plays > 0 { x.insert("p".into(), json!(plays)); }
                        if listened > 0 { x.insert("m".into(), json!(listened)); }
                        out.insert(k.clone(), Value::Object(x));
                    }
                }
                json!({ "days": out })
            }
            "playStatsToJson" => {
                let stats = parse_play_stats(p.get("stats"));
                let mut out = serde_json::Map::new();
                out.insert("schema".into(), json!(2));
                out.insert("stats".into(), encode_play_stats(&stats));
                if let Some(days) = p.get("days").and_then(|v| v.as_object()) {
                    let mut dm = serde_json::Map::new();
                    for (k, v) in days {
                        let plays = v.get("p").and_then(|x| x.as_i64()).unwrap_or(0).max(0).min(1_i64 << 30);
                        let listened = v.get("m").and_then(|x| x.as_i64()).unwrap_or(0).max(0).min(1_i64 << 40);
                        if plays == 0 && listened == 0 { continue; }
                        let mut x = serde_json::Map::new();
                        if plays > 0 { x.insert("p".into(), json!(plays)); }
                        if listened > 0 { x.insert("m".into(), json!(listened)); }
                        dm.insert(k.clone(), Value::Object(x));
                    }
                    if !dm.is_empty() { out.insert("days".into(), Value::Object(dm)); }
                }
                json!({ "json": out })
            }
            "playStatsFileLoad" => {
                let dir = p.get("dir").and_then(|v| v.as_str()).unwrap_or("");
                let path = Path::new(dir).join("play_stats.json");
                let raw: Value = fs::read_to_string(&path).ok().and_then(|t| serde_json::from_str(&t).ok()).unwrap_or(Value::Null);
                let stats = self.handle("playStatsParse", &json!({"raw": raw}));
                let days = self.handle("playDaysParse", &json!({"raw": raw}));
                json!({ "stats": stats["stats"], "days": days["days"] })
            }
            "playStatsFileSave" => {
                let dir = p.get("dir").and_then(|v| v.as_str()).unwrap_or("");
                let payload = self.handle("playStatsToJson", &json!({"stats": p.get("stats"), "days": p.get("days")}));
                let path = Path::new(dir).join("play_stats.json");
                let saved = fs::create_dir_all(dir).is_ok() && atomic_write(&path, &payload["json"].to_string()).is_ok();
                json!({ "saved": saved })
            }
            "playStatBump" => {
                let mut stats = parse_play_stats(p.get("stats"));
                let raw_path = p.get("path").and_then(|v| v.as_str()).unwrap_or("").trim().to_lowercase();
                let now = p.get("nowMs").and_then(|v| v.as_i64()).unwrap_or(0);
                if !raw_path.is_empty() {
                    let cur = stats.get(&raw_path).copied().unwrap_or((0, 0, 0));
                    let last = now.max(cur.1);
                    let count = if cur.0 >= 1_073_741_824 { 1_073_741_824 } else { cur.0 + 1 };
                    stats.insert(raw_path, (count, last, 0));
                }
                json!({ "stats": encode_play_stats(&stats) })
            }
            "playStatAddListened" => {
                let mut stats = parse_play_stats(p.get("stats"));
                let delta = p.get("deltaMs").and_then(|v| v.as_i64()).unwrap_or(0);
                let key = p.get("path").and_then(|v| v.as_str()).unwrap_or("").trim().to_lowercase();
                if delta > 0 && !key.is_empty() {
                    if let Some(cur) = stats.get(&key).copied() {
                        let add = delta.min(2500);
                        let next = (cur.2 + add).min(1_i64 << 40).max(0);
                        stats.insert(key, (cur.0, cur.1, next));
                    }
                }
                json!({ "stats": encode_play_stats(&stats) })
            }
            "playStatListenedOf" => {
                let stats = parse_play_stats(p.get("stats"));
                let key = p.get("path").and_then(|v| v.as_str()).unwrap_or("").trim().to_lowercase();
                json!({ "ms": stats.get(&key).map(|s| s.2).unwrap_or(0) })
            }
            "playStatsTotals" => {
                let stats = parse_play_stats(p.get("stats"));
                let mut listened = 0i64;
                let mut plays = 0i64;
                for (_, (c, _, m)) in &stats { listened += *m; plays += *c; }
                json!({ "listenedMs": listened, "plays": plays })
            }
            "playDayKeyOf" => {
                let ms = p.get("ms").and_then(|v| v.as_i64()).unwrap_or(0);
                let off = p.get("offsetMinutes").and_then(|v| v.as_i64()).unwrap_or(0);
                json!({ "key": day_key_of(ms, off) })
            }
            "playDayKeyValid" => {
                let key = p.get("key").and_then(|v| v.as_str()).unwrap_or("");
                json!({ "valid": parse_day_key(key).is_some() })
            }
            "playDaysPrune" => {
                let empty = serde_json::Map::new();
                let days = p.get("days").and_then(|v| v.as_object()).unwrap_or(&empty);
                let keep = p.get("keepDays").and_then(|v| v.as_i64()).unwrap_or(30);
                if days.is_empty() { return json!({"days": Value::Object(empty), "changed": false}); }
                if keep <= 0 { return json!({"days": {}, "changed": true}); }
                let today = p.get("today").and_then(|v| v.as_str()).unwrap_or("");
                let now = p.get("nowMs").and_then(|v| v.as_i64()).unwrap_or(0);
                let off = p.get("offsetMinutes").and_then(|v| v.as_i64()).unwrap_or(0);
                let anchor = parse_day_key(today).map(|(y, m, d)| days_from_civil(y, m, d))
                    .unwrap_or_else(|| { let (days, _, _, _, _) = local_parts(now, off); days });
                let cutoff = anchor - (keep - 1);
                let mut out = serde_json::Map::new();
                let mut changed = false;
                for (k, v) in days {
                    match parse_day_key(k) {
                        Some((y, m, d)) if days_from_civil(y, m, d) >= cutoff => { out.insert(k.clone(), v.clone()); }
                        _ => { changed = true; }
                    }
                }
                json!({"days": Value::Object(out), "changed": changed})
            }
            "playDaysStreak" => {
                let empty = serde_json::Map::new();
                let days = p.get("days").and_then(|v| v.as_object()).unwrap_or(&empty);
                let today = p.get("today").and_then(|v| v.as_str()).unwrap_or("");
                let now = p.get("nowMs").and_then(|v| v.as_i64()).unwrap_or(0);
                let off = p.get("offsetMinutes").and_then(|v| v.as_i64()).unwrap_or(0);
                let anchor = parse_day_key(today).map(|(y, m, d)| days_from_civil(y, m, d))
                    .unwrap_or_else(|| { let (days, _, _, _, _) = local_parts(now, off); days });
                let punched = |day: i64| days.get(&day_key_from_days(day))
                    .and_then(|v| v.get("p")).and_then(|v| v.as_i64()).unwrap_or(0) > 0;
                let mut cursor = anchor;
                if !punched(cursor) {
                    cursor -= 1;
                    if !punched(cursor) { return json!({"streak": 0}); }
                }
                let mut n = 0;
                while punched(cursor) { n += 1; cursor -= 1; }
                json!({"streak": n})
            }
            "playCheckInLine" => {
                let empty = serde_json::Map::new();
                let days = p.get("days").and_then(|v| v.as_object()).unwrap_or(&empty);
                if days.is_empty() { return json!({"line": ""}); }
                let today = p.get("today").and_then(|v| v.as_str()).unwrap_or("");
                let now = p.get("nowMs").and_then(|v| v.as_i64()).unwrap_or(0);
                let off = p.get("offsetMinutes").and_then(|v| v.as_i64()).unwrap_or(0);
                let key = if parse_day_key(today).is_some() { today.to_string() } else { day_key_of(now, off) };
                let plays = days.get(&key).and_then(|v| v.get("p")).and_then(|v| v.as_i64()).unwrap_or(0);
                let listened = days.get(&key).and_then(|v| v.get("m")).and_then(|v| v.as_i64()).unwrap_or(0);
                let mut parts: Vec<String> = vec!["听歌打卡".into()];
                if plays <= 0 {
                    parts.push("今日还没听".into());
                } else {
                    parts.push(format!("今日已听 {} 首", plays));
                    if listened > 0 {
                        let time = format_listen_time(listened);
                        parts.push(if time.starts_with("不到") { format!("共听{}", time) } else { format!("共听 {}", time) });
                    }
                }
                let anchor = parse_day_key(&key).map(|(y, m, d)| days_from_civil(y, m, d))
                    .unwrap_or_else(|| { let (days, _, _, _, _) = local_parts(now, off); days });
                let punched = |day: i64| days.get(&day_key_from_days(day))
                    .and_then(|v| v.get("p")).and_then(|v| v.as_i64()).unwrap_or(0) > 0;
                let mut cursor = anchor;
                let mut streak = 0i64;
                if !punched(cursor) { cursor -= 1; }
                if punched(cursor) {
                    while punched(cursor) { streak += 1; cursor -= 1; }
                }
                if streak > 0 { parts.push(format!("已连续打卡 {} 天", streak)); }
                json!({"line": parts.join(" | ")})
            }
            "playRelativePlayedAt" => {
                let ms = p.get("ms").and_then(|v| v.as_i64()).unwrap_or(0);
                if ms <= 0 { return json!({"text": ""}); }
                let now = p.get("nowMs").and_then(|v| v.as_i64()).unwrap_or(0);
                let off = p.get("offsetMinutes").and_then(|v| v.as_i64()).unwrap_or(0);
                let now_off = p.get("nowOffsetMinutes").and_then(|v| v.as_i64()).unwrap_or(off);
                let (_, _, _, _, mins) = local_parts(ms, off);
                let hm = format!("{:02}:{:02}", mins / 60, mins % 60);
                let diff = now - ms;
                if diff < 0 { return json!({"text": hm}); }
                if diff < 60_000 { return json!({"text": "刚刚"}); }
                if diff < 3_600_000 { return json!({"text": format!("{} 分钟前", diff / 60_000)}); }
                let (tdays, _, _, _, _) = local_parts(ms, off);
                let (ndays, _, _, _, _) = local_parts(now, now_off);
                let day_diff = ndays - tdays;
                let text = if day_diff <= 0 {
                    format!("今天 {}", hm)
                } else if day_diff == 1 {
                    format!("昨天 {}", hm)
                } else if day_diff < 7 {
                    format!("{} 天前", day_diff)
                } else {
                    let (y, m, d) = civil_from_days(tdays);
                    format!("{:04}-{:02}-{:02}", y, m, d)
                };
                json!({"text": text})
            }
            "playListenFormat" => {
                let ms = p.get("ms").and_then(|v| v.as_i64()).unwrap_or(0);
                let time = format_listen_time(ms);
                let summary = if time.is_empty() { String::new() }
                    else if time.starts_with("不到") { format!("共听{}", time) }
                    else { format!("共听 {}", time) };
                json!({ "time": time, "summary": summary })
            }
            "playStatsRecent" => {
                let stats = parse_play_stats(p.get("stats"));
                let limit = p.get("limit").and_then(|v| v.as_i64()).unwrap_or(200);
                let mut list: Vec<(&String, &(i64, i64, i64))> = stats.iter()
                    .filter(|(_, v)| v.1 > 0 && v.0 > 0).collect();
                list.sort_by(|a, b| b.1.1.cmp(&a.1.1).then_with(|| a.0.cmp(b.0)));
                let take = if limit >= 0 && list.len() > limit as usize { &list[..limit as usize] } else { &list[..] };
                json!({ "paths": take.iter().map(|(k, _)| (*k).clone()).collect::<Vec<_>>() })
            }
            "playStatsRetain" => {
                let stats = parse_play_stats(p.get("stats"));
                let keys: std::collections::HashSet<String> = p.get("keys").and_then(|v| v.as_array())
                    .map(|a| a.iter().filter_map(|x| x.as_str().map(|s| s.to_string())).collect()).unwrap_or_default();
                let out: std::collections::BTreeMap<String, (i64, i64, i64)> = stats.into_iter().filter(|(k, _)| keys.contains(k)).collect();
                json!({ "stats": encode_play_stats(&out) })
            }
            "playStatsTrim" => {
                let stats = parse_play_stats(p.get("stats"));
                let keep = p.get("keep").and_then(|v| v.as_i64()).unwrap_or(5000);
                if keep < 0 || stats.len() <= keep as usize {
                    json!({ "stats": encode_play_stats(&stats) })
                } else {
                    let mut list: Vec<(&String, &(i64, i64, i64))> = stats.iter().filter(|(_, v)| v.1 > 0 && v.0 > 0).collect();
                    list.sort_by(|a, b| b.1.1.cmp(&a.1.1).then_with(|| a.0.cmp(b.0)));
                    let mut out = std::collections::BTreeMap::new();
                    for (k, v) in list.into_iter().take(keep as usize) { out.insert(k.clone(), *v); }
                    json!({ "stats": encode_play_stats(&out) })
                }
            }
            "playStatsRecentWithin" => {
                let stats = parse_play_stats(p.get("stats"));
                let days = p.get("days").and_then(|v| v.as_i64()).unwrap_or(7);
                let now = p.get("nowMs").and_then(|v| v.as_i64()).unwrap_or(0);
                let out: std::collections::BTreeMap<String, (i64, i64, i64)> = if days <= 0 { Default::default() } else {
                    let since = now - days * 86_400_000;
                    stats.into_iter().filter(|(_, v)| v.1 >= since).collect()
                };
                json!({ "stats": encode_play_stats(&out) })
            }
            "playDayBump" => {
                let mut days = parse_play_days(p.get("days"));
                let key = p.get("key").and_then(|v| v.as_str()).unwrap_or("");
                if !key.is_empty() {
                    let cur = days.get(key).copied().unwrap_or((0, 0));
                    let plays = if cur.0 >= 1_073_741_824 { 1_073_741_824 } else { cur.0 + 1 };
                    days.insert(key.to_string(), (plays, cur.1));
                }
                json!({ "days": encode_play_days(&days) })
            }
            "playDayAddListened" => {
                let mut days = parse_play_days(p.get("days"));
                let key = p.get("key").and_then(|v| v.as_str()).unwrap_or("");
                let delta = p.get("deltaMs").and_then(|v| v.as_i64()).unwrap_or(0);
                if delta > 0 && !key.is_empty() {
                    let cur = days.get(key).copied().unwrap_or((0, 0));
                    let next = (cur.1 + delta.min(2500)).min(1_i64 << 40).max(0);
                    days.insert(key.to_string(), (cur.0, next));
                }
                json!({ "days": encode_play_days(&days) })
            }
            "playDaysMerge" => {
                let a = parse_play_days(p.get("a"));
                let b = parse_play_days(p.get("b"));
                if b.is_empty() { return json!({ "days": encode_play_days(&a) }); }
                if a.is_empty() { return json!({ "days": encode_play_days(&b) }); }
                let mut out = a;
                for (k, v) in b {
                    let cur = out.get(&k).copied().unwrap_or((0, 0));
                    out.insert(k, (cur.0.max(v.0), cur.1.max(v.1)));
                }
                json!({ "days": encode_play_days(&out) })
            }
            "playStatsMerge" => {
                let a = parse_play_stats(p.get("a"));
                let b = parse_play_stats(p.get("b"));
                if b.is_empty() { return json!({ "stats": encode_play_stats(&a) }); }
                if a.is_empty() { return json!({ "stats": encode_play_stats(&b) }); }
                let mut out = a;
                for (k, v) in b {
                    let cur = out.get(&k).copied().unwrap_or((0, 0, 0));
                    out.insert(k, (cur.0.max(v.0), cur.1.max(v.1), cur.2.max(v.2)));
                }
                json!({ "stats": encode_play_stats(&out) })
            }
            "playStatsRetainScanned" => {
                let stats = parse_play_stats(p.get("stats"));
                let known: std::collections::HashSet<String> = p.get("knownKeys").and_then(|v| v.as_array())
                    .map(|a| a.iter().filter_map(|x| x.as_str().map(|s| s.to_string())).collect()).unwrap_or_default();
                let roots: Vec<String> = p.get("roots").and_then(|v| v.as_array())
                    .map(|a| a.iter().filter_map(|x| x.as_str().map(|s| s.to_string())).collect()).unwrap_or_default();
                let norm = |s: &str| s.replace('\\', "/").to_lowercase();
                let under = |key: &str| -> bool {
                    let k = norm(key);
                    for r in &roots {
                        let root = norm(r.trim());
                        if root.is_empty() { continue; }
                        let root = root.trim_end_matches('/');
                        if k == root || k.starts_with(&format!("{}/", root)) { return true; }
                    }
                    false
                };
                let out: std::collections::BTreeMap<String, (i64, i64, i64)> = stats.into_iter()
                    .filter(|(k, _)| known.contains(k) || !under(k)).collect();
                json!({ "stats": encode_play_stats(&out) })
            }
            "listenTop" => {
                let field = p.get("field").and_then(|v| v.as_str()).unwrap_or("artist");
                let limit = p.get("limit").and_then(|v| v.as_i64()).unwrap_or(3);
                let min_ms = p.get("minListenedMs").and_then(|v| v.as_i64()).unwrap_or(0);
                let mut agg: std::collections::BTreeMap<String, (i64, i64, i64)> = Default::default();
                if limit > 0 {
                    if let Some(entries) = p.get("entries").and_then(|v| v.as_array()) {
                        for e in entries {
                            let name = e.get(field).and_then(|v| v.as_str()).unwrap_or("").trim().to_string();
                            let ms = e.get("listenedMs").and_then(|v| v.as_i64()).unwrap_or(0);
                            if name.is_empty() || ms <= 0 { continue; }
                            let plays = e.get("plays").and_then(|v| v.as_i64()).unwrap_or(0);
                            let cur = agg.get(&name).copied().unwrap_or((0, 0, 0));
                            agg.insert(name, (cur.0 + ms, cur.1 + plays, cur.2 + 1));
                        }
                    }
                }
                let mut rows: Vec<(&String, &(i64, i64, i64))> = agg.iter().filter(|(_, v)| v.0 >= min_ms).collect();
                rows.sort_by(|a, b| b.1.0.cmp(&a.1.0).then_with(|| b.1.1.cmp(&a.1.1)).then_with(|| a.0.to_lowercase().cmp(&b.0.to_lowercase())));
                let take = if limit <= 0 { 0 } else { rows.len().min(limit as usize) };
                let groups: Vec<Value> = rows.into_iter().take(take).map(|(name, (ms, plays, count))| {
                    json!({"name": name, "listenedMs": ms, "plays": plays, "trackCount": count})
                }).collect();
                json!({ "groups": groups })
            }
            "listenEntriesWithin" => {
                let days = p.get("days").and_then(|v| v.as_i64()).unwrap_or(7);
                let now = p.get("nowMs").and_then(|v| v.as_i64()).unwrap_or(0);
                let indices: Vec<usize> = if days <= 0 { Vec::new() } else {
                    let since = now - days * 86_400_000;
                    p.get("entries").and_then(|v| v.as_array()).map(|entries| entries.iter().enumerate()
                        .filter(|(_, e)| e.get("lastMs").and_then(|v| v.as_i64()).unwrap_or(0) >= since)
                        .map(|(i, _)| i).collect()).unwrap_or_default()
                };
                json!({ "indices": indices })
            }
            "listenSum" => {
                let ms: i64 = p.get("entries").and_then(|v| v.as_array()).map(|entries| entries.iter()
                    .filter_map(|e| e.get("listenedMs").and_then(|v| v.as_i64()))
                    .filter(|m| *m > 0).sum()).unwrap_or(0);
                json!({ "listenedMs": ms })
            }
            "releaseNormalizeTag" => {
                let raw = p.get("tag").and_then(|v| v.as_str()).unwrap_or("");
                json!({ "tag": normalize_app_tag(raw) })
            }
            "releaseIsStableTag" => {
                let raw = p.get("tag").and_then(|v| v.as_str()).unwrap_or("");
                json!({ "ok": is_stable_app_tag(raw) })
            }
            "releaseIsDebugTag" => {
                let raw = p.get("tag").and_then(|v| v.as_str()).unwrap_or("");
                json!({ "ok": is_debug_app_tag(raw) })
            }
            "releaseIsAppTag" => {
                let raw = p.get("tag").and_then(|v| v.as_str()).unwrap_or("");
                json!({ "ok": is_stable_app_tag(raw) || is_debug_app_tag(raw) })
            }
            "releaseCompareVersions" => {
                let a = p.get("remote").and_then(|v| v.as_str()).unwrap_or("");
                let b = p.get("local").and_then(|v| v.as_str()).unwrap_or("");
                json!({ "cmp": compare_app_versions(a, b) })
            }
            "updateAssetSizeText" => {
                let size = p.get("size").and_then(|v| v.as_i64()).unwrap_or(0);
                json!({ "text": update_asset_size_text(size) })
            }
            "updateSelectAsset" => {
                let assets = p.get("assets").and_then(|v| v.as_array()).cloned().unwrap_or_default();
                let platform = p.get("platform").and_then(|v| v.as_str()).unwrap_or("other");
                json!({ "asset": select_update_asset(&assets, platform) })
            }
            "updateAssetKind" => {
                let assets = p.get("assets").and_then(|v| v.as_array()).cloned().unwrap_or_default();
                let kind = p.get("kind").and_then(|v| v.as_str()).unwrap_or("");
                json!({ "asset": select_update_asset_kind(&assets, kind) })
            }
            "releasePickLatest" => {
                let list = p.get("list").and_then(|v| v.as_array()).cloned().unwrap_or_default();
                let include_debug = p.get("includeDebug").and_then(|v| v.as_bool()).unwrap_or(false);
                json!({ "release": pick_latest_app_release(&list, include_debug) })
            }
            "updateReleaseHasPlatform" => {
                let release = p.get("release").cloned().unwrap_or(Value::Null);
                let platform = p.get("platform").and_then(|v| v.as_str()).unwrap_or("other");
                json!({ "has": release_has_platform_asset(&release, platform) })
            }
            "updateParseLatest" => update_parse_latest(p),
            "updatePickForPlatform" => {
                let list = p.get("list").and_then(|v| v.as_array()).cloned().unwrap_or_default();
                let platform = p.get("platform").and_then(|v| v.as_str()).unwrap_or("other");
                let include_debug = p.get("includeDebug").and_then(|v| v.as_bool()).unwrap_or(false);
                let compatible: Vec<Value> = list.into_iter().filter(|r| release_has_platform_asset(r, platform)).collect();
                json!({ "release": pick_latest_app_release(&compatible, include_debug) })
            }
            "updateSha256FromDigest" => {
                let digest = p.get("digest").and_then(|v| v.as_str()).unwrap_or("").trim();
                let sha = digest.strip_prefix("sha256:").filter(|s| s.len() == 64 && s.chars().all(|c| c.is_ascii_hexdigit()));
                json!({ "sha256": sha.map(|s| s.to_lowercase()) })
            }
            "updateParseSumsEntry" => {
                let text = p.get("text").and_then(|v| v.as_str()).unwrap_or("");
                let name = p.get("fileName").and_then(|v| v.as_str()).unwrap_or("").to_lowercase();
                let mut found: Option<String> = None;
                for line in text.lines() {
                    let t = line.trim();
                    if t.is_empty() { continue; }
                    let parts: Vec<&str> = t.split_whitespace().collect();
                    if parts.len() < 2 { continue; }
                    let last = parts.last().unwrap().trim_start_matches('*');
                    if last.to_lowercase() == name {
                        found = Some(parts[0].to_lowercase());
                        break;
                    }
                }
                json!({ "sha256": found })
            }
            "updateWhich" => {
                let name = p.get("name").and_then(|v| v.as_str()).unwrap_or("");
                let path_env = p.get("pathEnv").and_then(|v| v.as_str()).unwrap_or("");
                let list_sep = p.get("separator").and_then(|v| v.as_str()).unwrap_or(":");
                let path_sep = p.get("pathSeparator").and_then(|v| v.as_str()).unwrap_or("/");
                let fallbacks = p.get("fallbacks").and_then(|v| v.as_array()).cloned().unwrap_or_default();
                let join_path = |dir: &str| -> String {
                    if dir.ends_with('/') || dir.ends_with('\\') { format!("{}{}", dir, name) }
                    else { format!("{}{}{}", dir, path_sep, name) }
                };
                let mut found: Option<String> = None;
                if name.is_empty() {
                    found = None;
                } else if name.contains('/') || name.contains('\\') {
                    if Path::new(name).exists() { found = Some(name.to_string()); }
                } else {
                    for part in path_env.split(list_sep) {
                        if part.is_empty() { continue; }
                        let candidate = join_path(part);
                        if Path::new(&candidate).exists() { found = Some(candidate); break; }
                    }
                    if found.is_none() {
                        for fallback in fallbacks {
                            if let Some(dir) = fallback.as_str() {
                                let candidate = join_path(dir);
                                if Path::new(&candidate).exists() { found = Some(candidate); break; }
                            }
                        }
                    }
                }
                json!({ "path": found })
            }
            "fileSha256" => {
                let path = p.get("path").and_then(|v| v.as_str()).unwrap_or("");
                if path.is_empty() {
                    return json!({"ok": false, "error": "empty_path"});
                }
                match Self::sha256_file(path) {
                    Ok((sha, size)) => {
                        let name = Path::new(path)
                            .file_name()
                            .and_then(|s| s.to_str())
                            .unwrap_or("")
                            .to_string();
                        json!({"ok": true, "sha256": sha, "size": size, "name": name})
                    }
                    Err(e) => json!({"ok": false, "error": e}),
                }
            }
            "updatePrepareDownload" => {
                let root = p.get("root").and_then(|v| v.as_str()).unwrap_or("");
                let asset_name = p.get("assetName").and_then(|v| v.as_str()).unwrap_or("");
                let base = if root.is_empty() {
                    std::env::temp_dir().to_string_lossy().to_string()
                } else {
                    root.to_string()
                };
                let dir = Path::new(&base).join("update");
                if let Err(e) = std::fs::create_dir_all(&dir) {
                    return json!({"ok": false, "error": e.to_string()});
                }
                let name = Path::new(asset_name)
                    .file_name()
                    .and_then(|s| s.to_str())
                    .unwrap_or("");
                if name.is_empty() || name != asset_name || asset_name.contains("..") {
                    return json!({"ok": false, "error": "invalid_asset_name"});
                }
                let target = dir.join(name);
                if target.exists() {
                    let _ = std::fs::remove_file(&target);
                }
                json!({"ok": true, "path": target.to_string_lossy().to_string()})
            }
            "appSettingsSnapshot" => {
                let debug = p.get("debug").and_then(|v| v.as_bool()).unwrap_or(false);
                json!({ "settings": app_settings_snapshot(self, debug) })
            }
            "appSettingsPatch" => app_settings_patch(self, p),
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
                let _ = self.persist_settings();
                json!({"ok": true, "key": key, "value": self.settings.get(key).cloned().unwrap_or(Value::Null)})
            }
            "removeSetting" => {
                let key = p.get("key").and_then(|v| v.as_str()).unwrap_or("");
                self.settings.remove(key);
                let _ = self.persist_settings();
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
                let _ = self.persist_settings();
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
                let _ = self.persist_settings();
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
                let _ = self.persist_settings();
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
                let _ = self.persist_play_stats();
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
                let cache_dir = p.get("cacheDir").and_then(|v| v.as_str()).unwrap_or("");
                if !cache_dir.is_empty() && !self.replay_gain_cache.contains_key(path) {
                    let file = std::path::Path::new(cache_dir).join("replay_gain_cache.json");
                    if let Ok(raw) = std::fs::read_to_string(&file) {
                        if let Ok(Value::Object(map)) = serde_json::from_str::<Value>(&raw) {
                            for (k, v) in map {
                                self.replay_gain_cache.entry(k).or_insert(v);
                            }
                        }
                    }
                }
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
                let cache_dir = p.get("cacheDir").and_then(|v| v.as_str()).unwrap_or("");
                if !cache_dir.is_empty() {
                    let dir = std::path::Path::new(cache_dir);
                    let _ = std::fs::create_dir_all(dir);
                    let file = dir.join("replay_gain_cache.json");
                    if let Ok(raw) = serde_json::to_string_pretty(&self.replay_gain_cache) {
                        let _ = atomic_write(&file, &raw);
                    }
                }
                let _ = self.persist();
                let db = replay_gain_db(lufs, peak);
                json!({"ok": true, "gainDb": db, "gainLinear": db_to_linear(db)})
            }
            "replayGainCacheClear" => {
                self.replay_gain_cache.clear();
                let cache_dir = p.get("cacheDir").and_then(|v| v.as_str()).unwrap_or("");
                if !cache_dir.is_empty() {
                    let file = std::path::Path::new(cache_dir).join("replay_gain_cache.json");
                    let _ = std::fs::remove_file(file);
                }
                let _ = self.persist();
                json!({"ok": true})
            }
            "replayGainGainDb" => {
                let lufs = p.get("lufs").and_then(|v| v.as_f64()).unwrap_or(f64::NAN);
                let peak = p.get("peak").and_then(|v| v.as_f64()).unwrap_or(f64::NAN);
                json!({"ok": true, "gainDb": replay_gain_db(lufs, peak)})
            }
            "replayGainTagGainDb" => {
                let gain_val = p.get("gainDb").and_then(|v| v.as_f64());
                let peak_val = p.get("peak").and_then(|v| v.as_f64());
                let out = match gain_val {
                    Some(g) if g.is_finite() && g.abs() <= 100.0 => {
                        let peak_ok = match peak_val {
                            None => true,
                            Some(pk) => pk.is_finite() && (0.0..=100.0).contains(&pk),
                        };
                        if !peak_ok {
                            None
                        } else {
                            let mut gain = g.clamp(-12.0, 12.0);
                            if let Some(pk) = peak_val {
                                if pk > 0.0 && gain > 0.0 {
                                    let allowed = 20.0 * (db_to_linear(-1.0) / pk).log10();
                                    if gain > allowed {
                                        gain = allowed;
                                    }
                                }
                            }
                            Some(gain.clamp(-12.0, 12.0))
                        }
                    }
                    _ => None,
                };
                json!({"ok": true, "gainDb": out})
            }
            "replayGainLinearFromDb" => {
                let db = p.get("db").and_then(|v| v.as_f64()).unwrap_or(f64::NAN);
                json!({"ok": true, "linear": db_to_linear(db)})
            }
            "replayGainLinearToDb" => {
                let linear = p.get("linear").and_then(|v| v.as_f64()).unwrap_or(f64::NAN);
                let db = if !linear.is_finite() || linear <= 0.0 {
                    -12.0
                } else {
                    20.0 * linear.ln() / 10f64.ln()
                };
                json!({"ok": true, "db": db})
            }
            "replayGainGainLinear" => {
                let lufs = p.get("lufs").and_then(|v| v.as_f64()).unwrap_or(f64::NAN);
                let peak = p.get("peak").and_then(|v| v.as_f64()).unwrap_or(f64::NAN);
                json!({"ok": true, "linear": db_to_linear(replay_gain_db(lufs, peak))})
            }
            "replayGainCacheKey" => {
                let path = p.get("path").and_then(|v| v.as_str()).unwrap_or("");
                let size = p.get("size").and_then(|v| v.as_i64()).unwrap_or(0);
                let modified_ms = p.get("modifiedMs").and_then(|v| v.as_i64()).unwrap_or(0);
                json!({"ok": true, "key": format!("{path}|{size}|{modified_ms}")})
            }
            "replayGainStat" => {
                let path = p.get("path").and_then(|v| v.as_str()).unwrap_or("");
                match std::fs::metadata(path) {
                    Ok(m) => {
                        let size = m.len() as i64;
                        let modified_ms = m
                            .modified()
                            .ok()
                            .and_then(|t| t.duration_since(std::time::UNIX_EPOCH).ok())
                            .map(|d| d.as_millis() as i64)
                            .unwrap_or(0);
                        json!({
                            "ok": true,
                            "exists": true,
                            "size": size,
                            "modifiedMs": modified_ms,
                            "key": format!("{path}|{size}|{modified_ms}"),
                        })
                    }
                    Err(_) => json!({"ok": true, "exists": false}),
                }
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

fn home_dir() -> PathBuf {
    std::env::var_os("USERPROFILE")
        .or_else(|| std::env::var_os("HOME"))
        .map(PathBuf::from)
        .unwrap_or_else(|| std::env::current_dir().unwrap_or_else(|_| PathBuf::from(".")))
}

fn trim_cache_entries(root: &Path, entries: Vec<Value>, limit: i64) -> Vec<Value> {
    let mut total: i64 = entries.iter().map(|e| e.get("size").and_then(|v| v.as_i64()).unwrap_or(0)).filter(|n| *n > 0).sum();
    if limit <= 0 || total <= limit { return entries; }
    let mut order: Vec<usize> = (0..entries.len()).collect();
    order.sort_by_key(|&i| entries[i].get("lastAccess").and_then(|v| v.as_i64()).unwrap_or(0));
    let mut removed = vec![false; entries.len()];
    for i in order {
        if total <= limit { break; }
        let size = entries[i].get("size").and_then(|v| v.as_i64()).unwrap_or(0).max(0);
        if let Some(file) = entries[i].get("file").and_then(|v| v.as_str()) {
            let _ = fs::remove_file(root.join(file));
        }
        removed[i] = true;
        total -= size;
    }
    entries.into_iter().enumerate().filter(|(i, _)| !removed[*i]).map(|(_, e)| e).collect()
}

fn parse_play_stats(v: Option<&Value>) -> std::collections::BTreeMap<String, (i64, i64, i64)> {
    let mut out = std::collections::BTreeMap::new();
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

fn encode_play_stats(stats: &std::collections::BTreeMap<String, (i64, i64, i64)>) -> Value {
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

fn parse_play_days(v: Option<&Value>) -> std::collections::BTreeMap<String, (i64, i64)> {
    let mut out = std::collections::BTreeMap::new();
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

fn encode_play_days(days: &std::collections::BTreeMap<String, (i64, i64)>) -> Value {
    let mut out = serde_json::Map::new();
    for (k, (p, m)) in days {
        let mut obj = serde_json::Map::new();
        if *p > 0 { obj.insert("p".into(), json!(p)); }
        if *m > 0 { obj.insert("m".into(), json!(m)); }
        out.insert(k.clone(), Value::Object(obj));
    }
    Value::Object(out)
}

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

fn parse_day_key(key: &str) -> Option<(i64, i64, i64)> {
    let b = key.as_bytes();
    if b.len() != 10 || b[4] != b'-' || b[7] != b'-' { return None; }
    let digits = |s: &str| -> Option<i64> {
        if s.bytes().all(|c| c.is_ascii_digit()) { s.parse().ok() } else { None }
    };
    let y = digits(&key[0..4])?;
    let m = digits(&key[5..7])?;
    let d = digits(&key[8..10])?;
    if !(1..=12).contains(&m) || d < 1 { return None; }
    let leap = (y % 4 == 0 && y % 100 != 0) || y % 400 == 0;
    let mdays = [31, if leap { 29 } else { 28 }, 31, 30, 31, 30, 31, 31, 30, 31, 30, 31];
    if d > mdays[(m - 1) as usize] { return None; }
    Some((y, m, d))
}

fn day_key_from_days(days: i64) -> String {
    let (y, m, d) = civil_from_days(days);
    format!("{:04}-{:02}-{:02}", y, m, d)
}

fn local_parts(ms: i64, offset_min: i64) -> (i64, i64, i64, i64, i64) {
    let local = ms + offset_min * 60_000;
    let total_min = local.div_euclid(60_000);
    let days = total_min.div_euclid(1440);
    let mins = total_min.rem_euclid(1440);
    let (y, m, d) = civil_from_days(days);
    (days, y, m, d, mins)
}

fn day_key_of(ms: i64, offset_min: i64) -> String {
    if ms <= 0 { return String::new(); }
    let (days, _, _, _, _) = local_parts(ms, offset_min);
    day_key_from_days(days)
}

fn format_listen_time(ms: i64) -> String {
    if ms <= 0 { return String::new(); }
    let sec = ms / 1000;
    if sec < 60 { return "不到 1 分钟".into(); }
    let min = sec / 60;
    if min < 60 { return format!("{} 分钟", min); }
    let hour = min / 60;
    let rest_min = min % 60;
    if hour < 24 {
        return if rest_min == 0 { format!("{} 小时", hour) } else { format!("{} 小时 {} 分", hour, rest_min) };
    }
    let day = hour / 24;
    let rest_hour = hour % 24;
    if rest_hour == 0 { format!("{} 天", day) } else { format!("{} 天 {} 小时", day, rest_hour) }
}

pub(crate) fn strip_bytes_unit(raw: &str) -> Option<&str> {
    if raw.len() < 6 || !raw[..5].eq_ignore_ascii_case("bytes") {
        return None;
    }
    let tail = &raw[5..];
    let mut chars = tail.chars();
    let first = chars.next()?;
    if !first.is_whitespace() {
        return None;
    }
    Some(tail.trim_start())
}

pub(crate) fn sniff_image_ext(b: &[u8]) -> Value {
    if b.len() >= 8 && b[..8] == [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A] {
        return json!(".png");
    }
    if b.len() >= 3 && b[0] == 0xFF && b[1] == 0xD8 && b[2] == 0xFF {
        return json!(".jpg");
    }
    if b.len() >= 12
        && &b[..4] == b"RIFF"
        && &b[8..12] == b"WEBP"
    {
        return json!(".webp");
    }
    Value::Null
}

pub(crate) const SUPPORTED_AUDIO_EXTENSIONS: [&str; 7] =
    [".mp3", ".flac", ".m4a", ".aac", ".ogg", ".wav", ".opus"];

pub(crate) fn audio_extension_from_url(url: &str) -> Value {
    let t = url.trim();
    let Some((scheme, rest)) = t.split_once("://") else { return Value::Null };
    if scheme.is_empty() {
        return Value::Null;
    }
    let authority_end = rest.find('/').unwrap_or(rest.len());
    let authority = rest[..authority_end].split(['?', '#']).next().unwrap_or("");
    if authority.is_empty() {
        return Value::Null;
    }
    let tail = &rest[authority_end..];
    let path = tail.split(['?', '#']).next().unwrap_or("").to_lowercase();
    let slash = path.rfind('/').map(|i| i as i64).unwrap_or(-1);
    let Some(dot) = path.rfind('.') else { return Value::Null };
    if (dot as i64) <= slash + 1 || dot + 1 == path.len() {
        return Value::Null;
    }
    let ext = &path[dot..];
    if SUPPORTED_AUDIO_EXTENSIONS.contains(&ext) {
        Value::String(ext.to_string())
    } else {
        Value::Null
    }
}

fn trim_trailing_dots_spaces(mut s: String) -> String {
    while s.ends_with('.') || s.ends_with(' ') {
        s.pop();
    }
    s
}

pub(crate) fn safe_download_stem(raw: &str) -> String {
    let mut cleaned = String::new();
    for c in raw.chars() {
        let illegal = (c as u32) <= 0x1F || "\\/:*?\"<>|".contains(c);
        cleaned.push(if illegal { '_' } else { c });
    }
    let mut s = trim_trailing_dots_spaces(cleaned.trim().to_string());
    if s.chars().count() > 120 {
        s = s.chars().take(120).collect();
        s = trim_trailing_dots_spaces(s);
    }
    if s.is_empty() {
        return "未命名".into();
    }
    let upper = s.to_uppercase();
    let base = upper.split('.').next().unwrap_or(&upper);
    const RESERVED: [&str; 22] = [
        "CON", "PRN", "AUX", "NUL", "COM1", "COM2", "COM3", "COM4", "COM5", "COM6",
        "COM7", "COM8", "COM9", "LPT1", "LPT2", "LPT3", "LPT4", "LPT5", "LPT6", "LPT7",
        "LPT8", "LPT9",
    ];
    if RESERVED.contains(&base) {
        format!("_{}", s)
    } else {
        s
    }
}

pub(crate) fn content_length_error(content_length: i64, received: i64) -> Value {
    let msg = if received <= 0 || content_length == 0 {
        "下载内容为空".to_string()
    } else if content_length > 0 && received < content_length {
        format!("下载不完整 | {}/{} 字节", received, content_length)
    } else if content_length > 0 && received > content_length {
        format!("响应长度异常 | {}/{} 字节", received, content_length)
    } else {
        return Value::Null;
    };
    Value::String(msg)
}

fn update_asset_size_text(size: i64) -> String {
    if size <= 0 {
        return String::new();
    }
    let mb = size as f64 / 1024.0 / 1024.0;
    if mb >= 1.0 {
        format!("{:.1} MB", mb)
    } else {
        format!("{} KB", ((size as f64 / 1024.0).round()) as i64)
    }
}

fn asset_name_lower(a: &Value) -> String {
    a.get("name").and_then(|v| v.as_str()).unwrap_or("").to_lowercase()
}

fn pick_asset_prefix(assets: &[Value], prefix: &str) -> Value {
    let p = prefix.to_lowercase();
    assets
        .iter()
        .find(|a| asset_name_lower(a).starts_with(&p))
        .cloned()
        .unwrap_or(Value::Null)
}

fn pick_asset_kind(assets: &[Value], kind: &str) -> Value {
    match kind {
        "setup" => pick_asset_prefix(assets, "music-setup"),
        "portable" => {
            let a = pick_asset_prefix(assets, "music-portable");
            if a.is_null() { pick_asset_prefix(assets, "music-win64") } else { a }
        }
        "androidApk" => assets
            .iter()
            .find(|a| {
                let n = asset_name_lower(a);
                n.starts_with("music-android") && n.ends_with(".apk")
            })
            .cloned()
            .unwrap_or(Value::Null),
        "linuxDeb" => assets
            .iter()
            .find(|a| {
                let n = asset_name_lower(a);
                n.starts_with("music-linux") && n.ends_with("-amd64.deb")
            })
            .cloned()
            .unwrap_or(Value::Null),
        "sums" => pick_asset_prefix(assets, "sha256sums"),
        _ => Value::Null,
    }
}

fn select_update_asset(assets: &[Value], platform: &str) -> Value {
    match platform {
        "android" => pick_asset_kind(assets, "androidApk"),
        "linux" => pick_asset_kind(assets, "linuxDeb"),
        "windows" => {
            let setup = pick_asset_kind(assets, "setup");
            if setup.is_null() { pick_asset_kind(assets, "portable") } else { setup }
        }
        _ => Value::Null,
    }
}

fn select_update_asset_kind(assets: &[Value], kind: &str) -> Value {
    pick_asset_kind(assets, kind)
}

fn release_has_platform_asset(release: &Value, platform: &str) -> bool {
    let Some(assets) = release.get("assets").and_then(|v| v.as_array()) else { return false; };
    let has = |prefix: &str, suffix: &str| -> bool {
        assets.iter().any(|a| {
            let name = a.get("name").and_then(|v| v.as_str()).unwrap_or("").to_lowercase();
            name.starts_with(prefix) && name.ends_with(suffix)
        })
    };
    match platform {
        "android" => has("music-android", ".apk"),
        "windows" => has("music-setup", ".exe") || has("music-portable", ".zip") || has("music-win64", ".zip"),
        "linux" => has("music-linux", "-amd64.deb"),
        _ => false,
    }
}

fn rfc3339_to_ms(raw: &str) -> Option<i64> {
    let s = raw.trim();
    if s.len() < 20 { return None; }
    let bytes = s.as_bytes();
    if bytes[4] != b'-' || bytes[7] != b'-' || !(bytes[10] == b'T' || bytes[10] == b't' || bytes[10] == b' ') || bytes[13] != b':' || bytes[16] != b':' {
        return None;
    }
    let num = |a: usize, b: usize| s.get(a..b)?.parse::<i64>().ok();
    let y = num(0, 4)?;
    let mo = num(5, 7)?;
    let d = num(8, 10)?;
    let h = num(11, 13)?;
    let mi = num(14, 16)?;
    let sec = num(17, 19)?;
    if !(1..=12).contains(&mo) || !(1..=31).contains(&d) || h > 23 || mi > 59 || sec > 60 { return None; }
    // 公历换算为自 1970-01-01 起的天数（Howard Hinnant 算法）。
    let y_adj = if mo <= 2 { y - 1 } else { y };
    let era = if y_adj >= 0 { y_adj } else { y_adj - 399 } / 400;
    let yoe = y_adj - era * 400;
    let mp = (mo + 9) % 12;
    let doy = (153 * mp + 2) / 5 + d - 1;
    let doe = yoe * 365 + yoe / 4 - yoe / 100 + doy;
    let days = era * 146097 + doe - 719468;
    let mut ms = ((days * 24 + h) * 60 + mi) * 60 * 1000 + sec * 1000;
    let mut rest = &s[19..];
    if rest.starts_with('.') {
        rest = &rest[1..];
        let frac: String = rest.chars().take_while(|c| c.is_ascii_digit()).collect();
        if !frac.is_empty() {
            let digits: String = frac.chars().chain(std::iter::repeat('0')).take(3).collect();
            ms += digits.parse::<i64>().ok()?;
            rest = &rest[frac.len()..];
        }
    }
    if rest.is_empty() || rest == "Z" || rest == "z" { return Some(ms); }
    if rest.starts_with('+') || rest.starts_with('-') {
        let sign = if rest.starts_with('-') { -1 } else { 1 };
        let zone = &rest[1..];
        let (zh, zm) = if zone.len() >= 5 && zone.as_bytes()[2] == b':' {
            (zone[0..2].parse::<i64>().ok()?, zone[3..5].parse::<i64>().ok()?)
        } else if zone.len() >= 4 {
            (zone[0..2].parse::<i64>().ok()?, zone[2..4].parse::<i64>().ok()?)
        } else { return None; };
        ms -= sign * (zh * 60 + zm) * 60 * 1000;
        return Some(ms);
    }
    None
}

fn update_parse_latest(p: &Value) -> Value {
    let body = p.get("body").and_then(|v| v.as_str()).unwrap_or("");
    let platform = p.get("platform").and_then(|v| v.as_str()).unwrap_or("other");
    let include_debug = p.get("includeDebug").and_then(|v| v.as_bool()).unwrap_or(false);
    let default_page = p.get("defaultPageUrl").and_then(|v| v.as_str()).unwrap_or("");
    let parsed: Value = match serde_json::from_str(body) {
        Ok(v) => v,
        Err(_) => return json!({"ok": false, "error": "invalid_json"}),
    };
    let raw_list = parsed.as_array().cloned().unwrap_or_default();
    let compatible: Vec<Value> = raw_list.into_iter().filter(|r| release_has_platform_asset(r, platform)).collect();
    let picked = pick_latest_app_release(&compatible, include_debug);
    if !picked.is_object() {
        return json!({"ok": true, "info": null});
    }
    let raw_tag = picked.get("tag_name").and_then(|v| v.as_str()).unwrap_or("").to_string();
    let mut assets: Vec<Value> = Vec::new();
    if let Some(arr) = picked.get("assets").and_then(|v| v.as_array()) {
        for a in arr {
            assets.push(json!({
                "name": a.get("name").and_then(|v| v.as_str()).unwrap_or(""),
                "url": a.get("browser_download_url").and_then(|v| v.as_str()).unwrap_or(""),
                "size": a.get("size").and_then(|v| v.as_i64()).unwrap_or(0),
                "digest": a.get("digest").and_then(|v| v.as_str()),
            }));
        }
    }
    let name = picked.get("name").and_then(|v| v.as_str()).unwrap_or("").trim();
    let title = if name.is_empty() { raw_tag.clone() } else { name.to_string() };
    let page = picked.get("html_url").and_then(|v| v.as_str()).filter(|s| !s.is_empty()).unwrap_or(default_page);
    let published_ms = picked.get("published_at").and_then(|v| v.as_str()).and_then(rfc3339_to_ms);
    json!({
        "ok": true,
        "info": {
            "tag": raw_tag,
            "version": normalize_app_tag(&raw_tag),
            "title": title,
            "notes": picked.get("body").and_then(|v| v.as_str()).unwrap_or(""),
            "pageUrl": page,
            "publishedAtMs": published_ms,
            "assets": assets,
        }
    })
}

fn normalize_app_tag(raw: &str) -> String {
    let t = raw.trim();
    t.strip_prefix('v').or_else(|| t.strip_prefix('V')).unwrap_or(t).to_string()
}

fn is_stable_app_tag(raw: &str) -> bool {
    let t = normalize_app_tag(raw);
    let parts: Vec<&str> = t.split('.').collect();
    parts.len() == 3
        && parts[0].len() == 4
        && parts[0].chars().all(|c| c.is_ascii_digit())
        && parts[1..].iter().all(|p| !p.is_empty() && p.len() <= 2 && p.chars().all(|c| c.is_ascii_digit()))
}

fn is_debug_app_tag(raw: &str) -> bool {
    let t = normalize_app_tag(raw);
    let parts: Vec<&str> = t.split('.').collect();
    if parts.len() != 4 {
        return false;
    }
    let date_ok = parts[0].len() == 4
        && parts[0].chars().all(|c| c.is_ascii_digit())
        && parts[1..3].iter().all(|p| !p.is_empty() && p.len() <= 2 && p.chars().all(|c| c.is_ascii_digit()));
    if !date_ok {
        return false;
    }
    let n = parts[3];
    !n.is_empty()
        && n.chars().all(|c| c.is_ascii_digit())
        && !n.starts_with('0')
}

fn calver_segments(raw: &str) -> [i64; 4] {
    let norm = normalize_app_tag(raw);
    let mut out = [0i64; 4];
    let mut idx = 0usize;
    for part in norm.split(|c| ".-+_ ".contains(c)) {
        if idx >= 4 {
            break;
        }
        let digits: String = part.chars().take_while(|c| c.is_ascii_digit()).collect();
        if digits.is_empty() {
            break;
        }
        out[idx] = digits.parse::<i64>().unwrap_or(0);
        idx += 1;
    }
    out
}

fn compare_app_versions(remote: &str, local: &str) -> i64 {
    let a = calver_segments(remote);
    let b = calver_segments(local);
    for i in 0..4 {
        if a[i] != b[i] {
            return a[i] - b[i];
        }
    }
    0
}

fn pick_latest_app_release(list: &[Value], include_debug: bool) -> Value {
    let mut best: Option<Value> = None;
    let mut best_version = String::new();
    for e in list {
        let Some(obj) = e.as_object() else { continue };
        if obj.get("draft").and_then(|v| v.as_bool()) == Some(true) {
            continue;
        }
        let raw_tag = obj.get("tag_name").and_then(|v| v.as_str()).unwrap_or("");
        let stable = is_stable_app_tag(raw_tag)
            && obj.get("prerelease").and_then(|v| v.as_bool()) != Some(true);
        let debug = include_debug && is_debug_app_tag(raw_tag);
        if !stable && !debug {
            continue;
        }
        let version = normalize_app_tag(raw_tag);
        if best.is_none() || best_version.is_empty() || compare_app_versions(&version, &best_version) > 0 {
            best = Some(Value::Object(obj.clone()));
            best_version = version;
        }
    }
    best.unwrap_or(Value::Null)
}

fn setting_bool(s: &BTreeMap<String, Value>, k: &str, d: bool) -> bool {
    s.get(k).and_then(|v| v.as_bool()).unwrap_or(d)
}
fn setting_int(s: &BTreeMap<String, Value>, k: &str, d: i64) -> i64 {
    s.get(k)
        .and_then(|v| v.as_i64().or_else(|| v.as_f64().map(|f| f as i64)))
        .unwrap_or(d)
}
fn setting_f64(s: &BTreeMap<String, Value>, k: &str, d: f64) -> f64 {
    s.get(k).and_then(|v| v.as_f64()).unwrap_or(d)
}
fn setting_str(s: &BTreeMap<String, Value>, k: &str, d: &str) -> String {
    s.get(k).and_then(|v| v.as_str()).unwrap_or(d).to_string()
}

/// 应用偏好有效值：兼容旧缓存与互斥规则，全部归一化后返回 UI 快照。
fn app_settings_snapshot(store: &AppStore, debug: bool) -> Value {
    let s = &store.settings;
    let mut smart = setting_bool(s, "app_smart_fade", false);
    let mut fade = setting_bool(s, "app_fade_in_out", false);
    if smart && fade {
        fade = false;
    }
    let mut show_translation = setting_bool(s, "app_show_translation", false);
    let mut show_romaji = setting_bool(s, "app_show_romaji", false);
    if show_translation && show_romaji {
        show_romaji = false;
    }
    let lyric_font = (setting_f64(s, "app_lyric_font_size", 17.0))
        .clamp(14.0, 30.0)
        .round();
    let saved_channel = s.get("app_update_channel").and_then(|v| v.as_str());
    let update_channel = match saved_channel {
        Some("beta") => "beta",
        Some("stable") => "stable",
        None if debug => "beta",
        _ => "stable",
    };
    let history_raw = s.get("app_local_search_history").cloned().unwrap_or(Value::Null);
    let history = search_history_decode(&history_raw);
    json!({
        "qualityBr": setting_int(s, "app_quality_br", 320000),
        "smartFade": smart,
        "fadeInOut": fade,
        "fadeDurationSeconds": setting_int(s, "app_fade_duration", 6).clamp(1, 12),
        "showTranslation": show_translation,
        "showRomaji": show_romaji,
        "lyricFontSize": lyric_font,
        "floatLyric": setting_bool(s, "app_float_lyric", false),
        "floatStyle": setting_int(s, "app_float_style", 1).clamp(0, 2),
        "floatFontSize": setting_f64(s, "app_float_font_size", 22.0).clamp(12.0, 72.0),
        "floatShowSub": setting_bool(s, "app_float_show_sub", false),
        "floatOpacity": setting_f64(s, "app_float_opacity", 1.0).clamp(0.10, 1.0),
        "floatOnTop": setting_bool(s, "app_float_on_top", false),
        "floatWeight": setting_int(s, "app_float_weight", 2).clamp(0, 4),
        "floatLocked": setting_bool(s, "app_float_locked", false),
        "floatPosX": s.get("app_float_x").and_then(|v| v.as_i64()),
        "floatPosY": s.get("app_float_y").and_then(|v| v.as_i64()),
        "monet": setting_bool(s, "app_monet", false),
        "coverStyle": match setting_str(s, "app_cover_style", "square").as_str() { "round" => "round", _ => "square" },
        "coverSpin": setting_bool(s, "app_cover_spin", false),
        "closeToTray": setting_bool(s, "app_close_to_tray", false),
        "localSearchHistory": history,
        "simultaneousPlayback": setting_bool(s, "app_mix_audio", false),
        "updateChannel": update_channel,
        "updateNotifications": setting_bool(s, "app_update_notifications", true),
        "audioCacheEnabled": setting_bool(s, "app_audio_cache_enabled", false),
        "audioCacheLimitMb": setting_int(s, "app_audio_cache_limit_mb", 2048).clamp(128, 16384),
        "autoSourceEnabled": setting_bool(s, "app_auto_source", true),
        "replayGainEnabled": setting_bool(s, "app_replay_gain", false),
    })
}

fn write_setting(store: &mut AppStore, key: &str, value: Value) {
    store.settings.insert(key.to_string(), value);
}

/// 应用一次偏好补丁：在 Rust 内执行夹取、互斥与历史列表规范化并落盘。
fn app_settings_patch(store: &mut AppStore, p: &Value) -> Value {
    let Some(patch) = p.get("patch").and_then(|v| v.as_object()) else {
        return json!({"ok": false, "error": "missing patch"});
    };
    for (field, v) in patch {
        match field.as_str() {
            "smartFade" => {
                let on = v.as_bool().unwrap_or(false);
                write_setting(store, "app_smart_fade", json!(on));
                if on { write_setting(store, "app_fade_in_out", json!(false)); }
            }
            "fadeInOut" => {
                let on = v.as_bool().unwrap_or(false);
                write_setting(store, "app_fade_in_out", json!(on));
                if on { write_setting(store, "app_smart_fade", json!(false)); }
            }
            "showTranslation" => {
                let on = v.as_bool().unwrap_or(false);
                write_setting(store, "app_show_translation", json!(on));
                if on { write_setting(store, "app_show_romaji", json!(false)); }
            }
            "showRomaji" => {
                let on = v.as_bool().unwrap_or(false);
                write_setting(store, "app_show_romaji", json!(on));
                if on { write_setting(store, "app_show_translation", json!(false)); }
            }
            "qualityBr" => write_setting(store, "app_quality_br", json!(v.as_i64().unwrap_or(320000))),
            "fadeDurationSeconds" => write_setting(store, "app_fade_duration", json!(v.as_i64().unwrap_or(6).clamp(1, 12))),
            "lyricFontSize" => write_setting(store, "app_lyric_font_size", json!(v.as_f64().unwrap_or(17.0).clamp(14.0, 30.0).round())),
            "floatLyric" => write_setting(store, "app_float_lyric", json!(v.as_bool().unwrap_or(false))),
            "floatStyle" => write_setting(store, "app_float_style", json!(v.as_i64().unwrap_or(1).clamp(0, 2))),
            "floatFontSize" => write_setting(store, "app_float_font_size", json!(v.as_f64().unwrap_or(22.0).clamp(12.0, 72.0))),
            "floatShowSub" => write_setting(store, "app_float_show_sub", json!(v.as_bool().unwrap_or(false))),
            "floatOpacity" => write_setting(store, "app_float_opacity", json!(v.as_f64().unwrap_or(1.0).clamp(0.10, 1.0))),
            "floatOnTop" => write_setting(store, "app_float_on_top", json!(v.as_bool().unwrap_or(false))),
            "floatWeight" => write_setting(store, "app_float_weight", json!(v.as_i64().unwrap_or(2).clamp(0, 4))),
            "floatLocked" => write_setting(store, "app_float_locked", json!(v.as_bool().unwrap_or(false))),
            "floatPos" => {
                if let Some(x) = v.get("x").and_then(|x| x.as_i64()) { write_setting(store, "app_float_x", json!(x)); }
                if let Some(y) = v.get("y").and_then(|y| y.as_i64()) { write_setting(store, "app_float_y", json!(y)); }
            }
            "monet" => write_setting(store, "app_monet", json!(v.as_bool().unwrap_or(false))),
            "coverStyle" => write_setting(store, "app_cover_style", json!(if v.as_str() == Some("round") { "round" } else { "square" })),
            "coverSpin" => write_setting(store, "app_cover_spin", json!(v.as_bool().unwrap_or(false))),
            "closeToTray" => write_setting(store, "app_close_to_tray", json!(v.as_bool().unwrap_or(false))),
            "simultaneousPlayback" => write_setting(store, "app_mix_audio", json!(v.as_bool().unwrap_or(false))),
            "updateChannel" => write_setting(store, "app_update_channel", json!(if v.as_str() == Some("beta") { "beta" } else { "stable" })),
            "updateNotifications" => write_setting(store, "app_update_notifications", json!(v.as_bool().unwrap_or(true))),
            "audioCacheEnabled" => write_setting(store, "app_audio_cache_enabled", json!(v.as_bool().unwrap_or(false))),
            "audioCacheLimitMb" => write_setting(store, "app_audio_cache_limit_mb", json!(v.as_i64().unwrap_or(2048).clamp(128, 16384))),
            "autoSourceEnabled" => write_setting(store, "app_auto_source", json!(v.as_bool().unwrap_or(true))),
            "replayGainEnabled" => write_setting(store, "app_replay_gain", json!(v.as_bool().unwrap_or(false))),
            "localSearchHistory" => {
                let items = v.as_array().cloned().unwrap_or_default();
                let normalized = Value::Array(search_history_normalize(&items));
                write_setting(store, "app_local_search_history", Value::String(normalized.to_string()));
            }
            "addLocalSearch" => {
                let q = v.as_str().unwrap_or("");
                let cur = store.settings.get("app_local_search_history").cloned().unwrap_or(Value::Null);
                let base = search_history_decode(&cur);
                let next = search_history_add(&base, q);
                write_setting(store, "app_local_search_history", Value::String(Value::Array(next).to_string()));
            }
            "removeLocalSearch" => {
                let q = v.as_str().unwrap_or("");
                let cur = store.settings.get("app_local_search_history").cloned().unwrap_or(Value::Null);
                let base = search_history_decode(&cur);
                let next = search_history_remove(&base, q);
                write_setting(store, "app_local_search_history", Value::String(Value::Array(next).to_string()));
            }
            _ => return json!({"ok": false, "error": format!("unknown setting field: {}", field)}),
        }
    }
    let _ = store.persist_settings();
    let debug = p.get("debug").and_then(|v| v.as_bool()).unwrap_or(false);
    json!({"ok": true, "settings": app_settings_snapshot(store, debug)})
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
        assert!(AppStore::persist_flush(3000), "background persist flush timed out");
        let reloaded = AppStore::load(root.to_string_lossy().as_ref());
        assert_eq!(reloaded.settings.get("app_show_romaji").unwrap(), &json!(true));
        assert!(root.join("core_state.json").exists());
        assert!(root.join("core_state.settings.json").exists());
        let settings_raw = fs::read_to_string(root.join("core_state.settings.json")).unwrap();
        assert!(!settings_raw.contains("\n  "), "settings file must be compact JSON, not pretty");
    }

    #[test]
    fn scoped_settings_and_stats_persist_without_full_store_clone() {
        let root = temp_root("scoped");
        let mut s = AppStore::load(root.to_string_lossy().as_ref());
        s.settings.insert("app_volume".into(), json!(0.6));
        assert!(s.persist_settings().is_ok());
        s.play_stats.insert("c:\\music\\a.mp3".into(), PlayCounter { plays: 2, last_played_ms: 123, total_ms_played: 456 });
        assert!(s.persist_play_stats().is_ok());
        assert!(AppStore::persist_flush(3000));
        let reloaded = AppStore::load(root.to_string_lossy().as_ref());
        assert_eq!(reloaded.settings.get("app_volume").unwrap(), &json!(0.6));
        assert_eq!(reloaded.play_stats.get("c:\\music\\a.mp3").unwrap().plays, 2);
        let stats_raw = fs::read_to_string(root.join("core_state.stats.json")).unwrap();
        assert!(!stats_raw.contains("\n  "));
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
    fn play_stats_bump_listened_merge_trim_and_days_rules() {
        let mut s = AppStore::default();
        let p = json!({"stats":{},"path":"C:\\Music\\A.mp3","nowMs":1000});
        let r = s.handle("playStatBump", &p);
        assert_eq!(r["stats"]["c:\\music\\a.mp3"]["c"], 1);
        let stats = r["stats"].clone();
        let r = s.handle("playStatAddListened", &json!({"stats":stats,"path":"c:\\music\\a.mp3","deltaMs":9000}));
        assert_eq!(r["stats"]["c:\\music\\a.mp3"]["m"], 2500);
        let merged = s.handle("playStatsMerge", &json!({"a":r["stats"],"b":{"c:\\music\\a.mp3":{"c":5,"t":900,"m":100},"x":{"c":1,"t":2000,"m":7}}}));
        assert_eq!(merged["stats"]["c:\\music\\a.mp3"]["c"], 5);
        assert_eq!(merged["stats"]["c:\\music\\a.mp3"]["t"], 1000);
        assert_eq!(merged["stats"]["c:\\music\\a.mp3"]["m"], 2500);
        let recent = s.handle("playStatsRecent", &json!({"stats":merged["stats"],"limit":10}));
        assert_eq!(recent["paths"], json!(["x", "c:\\music\\a.mp3"]));
        let trimmed = s.handle("playStatsTrim", &json!({"stats":merged["stats"],"keep":1}));
        assert_eq!(trimmed["stats"].as_object().unwrap().len(), 1);
        assert_eq!(s.handle("playStatsRecentWithin", &json!({"stats":merged["stats"],"days":1,"nowMs":100_000_000}))["stats"], json!({}));
        assert_eq!(s.handle("playListenFormat", &json!({"ms":0}))["summary"], "");
        assert_eq!(s.handle("playListenFormat", &json!({"ms":125000}))["summary"], "共听 2 分钟");
        let d = s.handle("playDayBump", &json!({"days":{},"key":"2026-01-01"}));
        let d = s.handle("playDayAddListened", &json!({"days":d["days"],"key":"2026-01-01","deltaMs":1200}));
        assert_eq!(d["days"]["2026-01-01"]["p"], 1);
        assert_eq!(d["days"]["2026-01-01"]["m"], 1200);
        let md = s.handle("playDaysMerge", &json!({"a":d["days"],"b":{"2026-01-01":{"p":3,"m":10}}}));
        assert_eq!(md["days"]["2026-01-01"]["p"], 3);
        assert_eq!(md["days"]["2026-01-01"]["m"], 1200);
        let kept = s.handle("playStatsRetainScanned", &json!({"stats":merged["stats"],"knownKeys":[],"roots":["C:\\Music"]}));
        assert_eq!(kept["stats"], json!({"x":{"c":1,"t":2000,"m":7}}));
    }

    #[test]
    fn download_range_meta_and_timeout_rules() {
        let mut s = AppStore::default();
        let r = s.handle("downloadParseRange", &json!({"raw":" Bytes 10-19/100 "}));
        assert_eq!(r["valid"], true);
        assert_eq!(r["start"], 10);
        assert_eq!(r["end"], 19);
        assert_eq!(r["total"], 100);
        let r = s.handle("downloadParseRange", &json!({"raw":"bytes 0-9/*"}));
        assert!(r["valid"].as_bool().unwrap());
        assert!(r["total"].is_null());
        assert_eq!(s.handle("downloadParseRange", &json!({"raw":"items 0-1/2"}))["valid"], false);
        assert_eq!(s.handle("downloadParseRange", &json!({"raw":"bytes 0-1"}))["valid"], false);
        assert_eq!(s.handle("downloadParseUnsatisfied", &json!({"raw":"bytes */99"}))["total"], 99);
        assert_eq!(s.handle("downloadRangeValid", &json!({"existing":10,"range":{"start":10,"end":19,"total":100}}))["valid"], true);
        assert_eq!(s.handle("downloadRangeValid", &json!({"existing":10,"range":{"start":11,"end":19,"total":100}}))["valid"], false);
        assert_eq!(s.handle("downloadRangeValid", &json!({"existing":10,"range":{"start":10,"end":100,"total":100}}))["valid"], false);
        assert_eq!(s.handle("downloadMetaValidator", &json!({"etag":" \"abc\" ","lastModified":"x"}))["validator"], "\"abc\"");
        assert_eq!(s.handle("downloadMetaValidator", &json!({"etag":" ","lastModified":" x "}))["validator"], "x");
        assert!(s.handle("downloadMetaValidator", &json!({}))["validator"].is_null());
        assert_eq!(s.handle("downloadTimeoutLabel", &json!({"ms":500}))["text"], "500 毫秒");
        assert_eq!(s.handle("downloadTimeoutLabel", &json!({"ms":10000}))["text"], "10 秒");
    }

    #[test]
    fn download_metadata_stem_http_sniff_and_payload() {
        let mut s = AppStore::default();
        let r = s.handle("metaStem", &json!({"path":"C:\\Music\\a.b.flac"}));
        assert_eq!(r["stem"], "C:\\Music\\a.b");
        assert!(s.handle("metaStem", &json!({"path":"C:\\Music\\noext"}))["stem"].is_null());
        assert_eq!(s.handle("metaIsHttp", &json!({"url":"https://x"}))["ok"], true);
        assert_eq!(s.handle("metaIsHttp", &json!({"url":"file://x"}))["ok"], false);
        assert_eq!(sniff_image_ext(&[0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]), ".png");
        assert_eq!(sniff_image_ext(&[0xFF, 0xD8, 0xFF, 0]), ".jpg");
        assert_eq!(sniff_image_ext(b"RIFF0000WEBP"), ".webp");
        assert!(sniff_image_ext(b"hello").is_null());
        let p = s.handle("metaPayload", &json!({"title":"歌","artists":["甲","乙"],"album":"专","sourceId":" ncm "}));
        let parsed: Value = serde_json::from_str(p["json"].as_str().unwrap()).unwrap();
        assert_eq!(parsed["title"], "歌");
        assert_eq!(parsed["albumArtist"], "甲");
        assert_eq!(parsed["sourceId"], "ncm");
        let root = temp_root("meta_write");
        let file = root.join("song.lrc");
        let file_s = file.to_string_lossy().to_string();
        assert_eq!(s.handle("metaNonEmpty", &json!({"path": file_s}))["nonEmpty"], false);
        let wrote = s.handle("metaWriteAtomic", &json!({"path": file_s, "text": "[00:01]Hi"}));
        assert_eq!(wrote["ok"], true);
        assert_eq!(s.handle("metaNonEmpty", &json!({"path": file_s}))["nonEmpty"], true);
        assert_eq!(s.handle("metaWriteAtomic", &json!({"path": file_s, "text": ""}))["ok"], false);
        assert_eq!(fs::read_to_string(&file).unwrap(), "[00:01]Hi");
        let cover = root.join("song.png");
        let cover_bytes = base64::engine::general_purpose::STANDARD.encode(b"\x89PNG\r\n\x1a\n12345");
        assert_eq!(s.handle("metaWriteAtomic", &json!({"path": cover.to_string_lossy(), "bytesBase64": cover_bytes}))["ok"], true);
        assert_eq!(s.handle("metaExistingCover", &json!({"stem": root.join("song").to_string_lossy()}))["path"].as_str().unwrap().ends_with("song.png"), true);
        assert!(s.handle("metaExistingCover", &json!({"stem": root.join("none").to_string_lossy()}))["path"].is_null());
        let _ = fs::remove_dir_all(&root);
    }

    #[test]
    fn download_rules_extension_name_and_length() {
        let ext = audio_extension_from_url("https://cdn.example.com/a/song.FLAC?auth=x");
        assert_eq!(ext, ".flac");
        assert!(audio_extension_from_url("https://cdn.example.com/a/song.mp3x").is_null());
        assert!(audio_extension_from_url("not a url").is_null());
        assert!(audio_extension_from_url("https://cdn.example.com/.mp3").is_null());
        assert_eq!(safe_download_stem(" a/b:c*? "), "a_b_c__");
        assert_eq!(safe_download_stem("   "), "未命名");
        assert_eq!(safe_download_stem("CON"), "_CON");
        assert_eq!(safe_download_stem("nul.txt"), "_nul.txt");
        let long: String = std::iter::repeat('音').take(130).collect();
        assert_eq!(safe_download_stem(&long).chars().count(), 120);
        assert_eq!(content_length_error(10, 5), "下载不完整 | 5/10 字节");
        assert_eq!(content_length_error(5, 10), "响应长度异常 | 10/5 字节");
        assert_eq!(content_length_error(10, 0), "下载内容为空");
        assert!(content_length_error(-1, 7).is_null());
        assert_eq!(content_length_error(5, 5), Value::Null);
    }

    #[test]
    fn update_asset_selection_platforms_and_legacy_names() {
        let assets = json!([
            {"name":"Music-Setup-1.exe","url":"exe"},
            {"name":"Music-win64-old.zip","url":"legacy"},
            {"name":"Music-Android-1-arm64.apk","url":"apk"},
            {"name":"Music-Linux-1-amd64.deb","url":"deb"},
            {"name":"Music-Linux-Portable-1-amd64.tar.gz","url":"tar"},
            {"name":"SHA256SUMS.txt","url":"sums"}
        ]);
        let a = assets.as_array().unwrap();
        assert_eq!(select_update_asset(a, "windows")["url"], "exe");
        assert_eq!(select_update_asset(a, "android")["url"], "apk");
        assert_eq!(select_update_asset(a, "linux")["url"], "deb");
        assert!(select_update_asset(a, "other").is_null());
        assert_eq!(pick_asset_kind(a, "portable")["url"], "legacy");
        assert_eq!(pick_asset_kind(a, "sums")["url"], "sums");
        let only_portable = json!([{"name":"music-portable-x.zip","url":"zip"}]);
        let b = only_portable.as_array().unwrap();
        assert_eq!(select_update_asset(b, "windows")["url"], "zip");
        assert!(select_update_asset(b, "linux").is_null());
        assert_eq!(update_asset_size_text(0), "");
        assert_eq!(update_asset_size_text(1536), "2 KB");
        assert_eq!(update_asset_size_text(5 * 1024 * 1024), "5.0 MB");
    }

    #[test]
    fn release_tag_rules_compare_and_pick_latest() {
        assert_eq!(normalize_app_tag(" v2026.12.31.8 "), "2026.12.31.8");
        assert!(is_stable_app_tag("v2026.12.18"));
        assert!(!is_stable_app_tag("v2026.12.18.1"));
        assert!(is_debug_app_tag("V2026.12.19.2"));
        assert!(!is_debug_app_tag("2026.12.19.0"));
        assert!(!is_debug_app_tag("2026.12.19"));
        assert_eq!(compare_app_versions("2026.12.31.10", "2026.12.31.9"), 1);
        assert_eq!(compare_app_versions("2026.12.18", "2026.12.18.1"), -1);
        let list = json!([
            {"tag_name":"demo-v2026.01.01","prerelease":false},
            {"tag_name":"v2026.12.18","prerelease":false},
            {"tag_name":"v2026.12.31.8","prerelease":true},
            {"tag_name":"v2026.12.31.9","prerelease":true},
            {"tag_name":"v2026.12.31.10","draft":true}
        ]);
        let stable = pick_latest_app_release(list.as_array().unwrap(), false);
        assert_eq!(stable["tag_name"], "v2026.12.18");
        let beta = pick_latest_app_release(list.as_array().unwrap(), true);
        assert_eq!(beta["tag_name"], "v2026.12.31.9");
        assert!(pick_latest_app_release(&[], true).is_null());
    }

    #[test]
    fn app_settings_snapshot_and_patch_rules() {
        let mut s = AppStore::default();
        s.settings.insert("app_smart_fade".into(), json!(true));
        s.settings.insert("app_fade_in_out".into(), json!(true));
        s.settings.insert("app_show_translation".into(), json!(true));
        s.settings.insert("app_show_romaji".into(), json!(true));
        let snap = app_settings_snapshot(&s, true);
        assert_eq!(snap["smartFade"], true);
        assert_eq!(snap["fadeInOut"], false);
        assert_eq!(snap["showTranslation"], true);
        assert_eq!(snap["showRomaji"], false);
        assert_eq!(snap["updateChannel"], "beta");
        let r = s.handle("appSettingsPatch", &json!({"debug": true, "patch": {
            "fadeInOut": true, "showRomaji": true, "lyricFontSize": 99.0,
            "audioCacheLimitMb": 1, "addLocalSearch": "  Flac ", "coverStyle": "bad"
        }}));
        assert_eq!(r["settings"]["smartFade"], false);
        assert_eq!(r["settings"]["fadeInOut"], true);
        assert_eq!(r["settings"]["showTranslation"], false);
        assert_eq!(r["settings"]["showRomaji"], true);
        assert_eq!(r["settings"]["lyricFontSize"], 30.0);
        assert_eq!(r["settings"]["audioCacheLimitMb"], 128);
        assert_eq!(r["settings"]["localSearchHistory"], json!(["Flac"]));
        assert_eq!(r["settings"]["coverStyle"], "square");
        let bad = s.handle("appSettingsPatch", &json!({"patch": {"unknown": 1}}));
        assert_eq!(bad["ok"], false);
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

    #[test]
    fn listen_review_groups_ranks_and_filters() {
        let mut s = AppStore::default();
        let entries = json!([
            {"path": "a", "artist": "B", "album": "X", "listenedMs": 1000, "plays": 1, "lastMs": 100},
            {"path": "b", "artist": "a", "album": "X", "listenedMs": 3000, "plays": 1, "lastMs": 50},
            {"path": "c", "artist": "B", "album": "", "listenedMs": 500, "plays": 2, "lastMs": 10},
            {"path": "d", "artist": "A", "album": "Y", "listenedMs": 0, "plays": 1, "lastMs": 500}
        ]);
        let grouped = s.handle("listenTop", &json!({"entries": entries, "field": "artist", "limit": 2}));
        assert_eq!(grouped["groups"][0]["name"], "a");
        assert_eq!(grouped["groups"][0]["listenedMs"], 3000);
        assert_eq!(grouped["groups"][1]["name"], "B");
        assert_eq!(grouped["groups"][1]["listenedMs"], 1500);
        let within = s.handle("listenEntriesWithin", &json!({"entries": entries, "days": 1, "nowMs": 86_400_000 + 55}));
        assert_eq!(within["indices"], json!([0, 3]));
        assert_eq!(s.handle("listenSum", &json!({"entries": entries}))["listenedMs"], 4500);
    }

    #[test]
    fn play_days_date_streak_checkin_and_relative_time() {
        let mut s = AppStore::default();
        assert_eq!(s.handle("playDayKeyOf", &json!({"ms": days_from_civil(2026, 1, 1) * 86_400_000, "offsetMinutes": 0}))["key"], "2026-01-01");
        assert_eq!(s.handle("playDayKeyValid", &json!({"key": "2026-02-30"}))["valid"], false);
        assert_eq!(s.handle("playDayKeyValid", &json!({"key": "2026-02-28"}))["valid"], true);
        let days = json!({"2026-01-01": {"p": 1, "m": 1000}, "2025-12-31": {"p": 2}, "2025-12-30": {"p": 1}, "bad": {"p": 1}});
        let pruned = s.handle("playDaysPrune", &json!({"days": days, "today": "2026-01-01", "keepDays": 1}));
        assert_eq!(pruned["changed"], true);
        assert_eq!(pruned["days"], json!({"2026-01-01": {"p": 1, "m": 1000}}));
        assert_eq!(s.handle("playDaysStreak", &json!({"days": days, "today": "2026-01-01"}))["streak"], 3);
        assert_eq!(s.handle("playCheckInLine", &json!({"days": days, "today": "2026-01-01"}))["line"], "听歌打卡 | 今日已听 1 首 | 共听不到 1 分钟 | 已连续打卡 3 天");
        let now = days_from_civil(2026, 1, 2) * 86_400_000 + 10 * 3600_000;
        let prev = days_from_civil(2026, 1, 1) * 86_400_000 + 21 * 3600_000 + 12 * 60_000;
        assert_eq!(s.handle("playRelativePlayedAt", &json!({"ms": prev, "nowMs": now, "offsetMinutes": 0, "nowOffsetMinutes": 0}))["text"], "昨天 21:12");
    }

    #[test]
    fn audio_cache_load_prunes_orphans_and_evicts_lru() {
        let root = temp_root("audio_cache");
        fs::write(root.join("a.bin"), vec![1u8; 800]).unwrap();
        fs::write(root.join("b.bin"), vec![2u8; 800]).unwrap();
        fs::write(root.join("orphan.bin"), b"x").unwrap();
        fs::write(root.join("keep.part"), b"x").unwrap();
        let index = json!({"version": 1, "entries": [
            {"key": "a", "file": "a.bin", "br": 128, "lastAccess": 1},
            {"key": "missing", "file": "gone.bin"},
            {"key": "b", "file": "b.bin", "br": 320, "lastAccess": 2}
        ]});
        fs::write(root.join("index.json"), index.to_string()).unwrap();
        let mut s = AppStore::default();
        let r = s.handle("audioCacheLoad", &json!({"cacheDir": root.to_string_lossy(), "limitBytes": 1000, "canCleanOrphans": true}));
        let entries = r["entries"].as_array().unwrap();
        assert_eq!(entries.len(), 1);
        assert_eq!(entries[0]["key"], "b");
        assert_eq!(entries[0]["size"], 800);
        assert!(!root.join("a.bin").exists());
        assert!(!root.join("orphan.bin").exists());
        assert!(root.join("b.bin").exists());
        assert!(root.join("keep.part").exists());
        let check = s.handle("audioCacheCheckFile", &json!({"cacheDir": root.to_string_lossy(), "file": "b.bin"}));
        assert_eq!(check["ok"], true);
        let removed = s.handle("audioCacheRemoveFile", &json!({"cacheDir": root.to_string_lossy(), "file": "b.bin"}));
        assert_eq!(removed["removed"], true);
        let cleared = s.handle("clearFilesInDir", &json!({"dir": root.to_string_lossy()}));
        assert_eq!(cleared["cleared"], true);
        assert!(root.read_dir().unwrap().next().is_none());
    }

    #[test]
    fn download_tasks_encode_and_decode_migrates_legacy_tasks() {
        let mut s = AppStore::default();
        let enc = s.handle("downloadTasksEncode", &json!({"tasks": [
            {"song": {"id": 1, "name": "A", "sourceId": "ncm"}, "status": "done"},
            {"song": {"id": 2, "name": "B", "sourceId": "ncm"}, "status": "downloading", "progress": 0.5}
        ]}));
        let parsed: Value = serde_json::from_str(enc["json"].as_str().unwrap()).unwrap();
        assert_eq!(parsed["version"], 1);
        assert_eq!(parsed["tasks"].as_array().unwrap().len(), 1);
        let raw = json!({"version": 1, "tasks": [
            {"song": {"id": 1, "name": "A", "sourceId": "ncm"}, "status": "downloading", "progress": 0.4},
            {"song": {"id": 1, "name": "A dup", "sourceId": "ncm"}, "status": "waiting"},
            {"song": {"id": 2, "name": "B", "sourceId": "ncm"}, "status": "error", "progress": 2.0, "error": "timeout", "path": "x.flac"},
            {"song": {"id": 3, "name": "C", "sourceId": "ncm", "filePath": "local.flac"}, "status": "waiting"},
            {"song": {"id": 0, "name": "  ", "sourceId": "ncm"}, "status": "waiting"},
            {"song": {"id": 4, "name": "D", "sourceId": "ncm"}, "status": "done"},
            {"song": {"id": 5, "name": "E", "sourceId": "ncm"}, "status": "canceled", "progress": -1}
        ]});
        let dec = s.handle("downloadTasksDecode", &json!({"raw": raw.to_string()}));
        let tasks = dec["tasks"].as_array().unwrap();
        assert_eq!(tasks.len(), 3);
        assert_eq!(tasks[0]["status"], "waiting");
        assert_eq!(tasks[0]["progress"], 0.4);
        assert_eq!(tasks[1]["status"], "error");
        assert_eq!(tasks[1]["progress"], 1.0);
        assert_eq!(tasks[2]["status"], "canceled");
        assert_eq!(tasks[2]["progress"], 0.0);
        assert_eq!(s.handle("downloadTasksDecode", &json!({"raw": "bad"}))["tasks"], json!([]));
    }

    #[test]
    fn download_dir_rules_probe_and_partial_cleanup() {
        let mut s = AppStore::default();
        let v = s.handle("downloadValidateDir", &json!({"path": " D:\\音乐\\ ", "isWindows": true}));
        assert_eq!(v["ok"], true);
        assert_eq!(v["path"], "D:\\音乐");
        assert_eq!(s.handle("downloadValidateDir", &json!({"path": "relative", "isWindows": true}))["ok"], false);
        assert_eq!(s.handle("downloadValidateDir", &json!({"path": "", "isWindows": false}))["ok"], false);
        assert_eq!(s.handle("downloadNeedsAllFiles", &json!({"dir": "/storage/emulated/0/Music"}))["needs"], true);
        assert_eq!(s.handle("downloadNeedsAllFiles", &json!({"dir": "/storage/emulated/0/Android/data/x/files"}))["needs"], false);
        assert_eq!(s.handle("downloadDefaultDir", &json!({"isAndroid": true}))["dir"], "/storage/emulated/0/Music");
        let root = temp_root("download_probe");
        let target = root.join("sub");
        let probe = s.handle("downloadProbeDir", &json!({"path": target.to_string_lossy()}));
        assert_eq!(probe["ok"], true);
        assert!(target.is_dir());
        let final_path = target.join("song.flac");
        fs::write(format!("{}.part", final_path.to_string_lossy()), b"p").unwrap();
        fs::write(format!("{}.part.meta", final_path.to_string_lossy()), b"m").unwrap();
        s.handle("downloadCleanupPartial", &json!({"path": final_path.to_string_lossy()}));
        assert!(!Path::new(&format!("{}.part", final_path.to_string_lossy())).exists());
        assert!(!Path::new(&format!("{}.part.meta", final_path.to_string_lossy())).exists());
        let _ = fs::remove_dir_all(&root);
    }

    #[test]
    fn update_release_platform_pick_and_parse_are_in_rust() {
        let list = json!([
            {"tag_name": "plugin-v2027.01.01", "prerelease": false, "published_at": "2027-01-01T00:00:00Z", "assets": []},
            {"tag_name": "v2027.01.01.1", "prerelease": true, "name": "测试版", "published_at": "2027-01-01T10:20:30Z", "html_url": "https://x/r", "assets": [
                {"name": "Music-Setup-2027.01.01.1-x64.exe", "browser_download_url": "https://x/a.exe", "size": 10, "digest": "sha256:ABCDEF"}
            ]},
            {"tag_name": "v2026.12.31.7", "prerelease": true, "published_at": "2026-12-31T23:59:59Z", "assets": [
                {"name": "Music-Android-2026.12.31.7-arm64.apk", "browser_download_url": "https://x/a.apk", "size": 11, "digest": null}
            ]}
        ]);
        assert_eq!(s_handle("updateReleaseHasPlatform", &json!({"release": list[1], "platform": "windows"}))["has"], true);
        assert_eq!(s_handle("updateReleaseHasPlatform", &json!({"release": list[2], "platform": "windows"}))["has"], false);
        assert_eq!(s_handle("updateReleaseHasPlatform", &json!({"release": list[1], "platform": "linux"}))["has"], false);
        let win = s_handle("updateParseLatest", &json!({
            "body": list.to_string(), "platform": "windows", "includeDebug": true, "defaultPageUrl": "https://fallback"
        }));
        assert_eq!(win["ok"], true);
        assert_eq!(win["info"]["tag"], "v2027.01.01.1");
        assert_eq!(win["info"]["version"], "2027.01.01.1");
        assert_eq!(win["info"]["title"], "测试版");
        assert_eq!(win["info"]["publishedAtMs"], 1798798830000i64);
        let stable = s_handle("updateParseLatest", &json!({
            "body": list.to_string(), "platform": "windows", "includeDebug": false, "defaultPageUrl": "https://fallback"
        }));
        assert!(stable["info"].is_null());
        let android = s_handle("updateParseLatest", &json!({
            "body": list.to_string(), "platform": "android", "includeDebug": true, "defaultPageUrl": "https://fallback"
        }));
        assert_eq!(android["info"]["tag"], "v2026.12.31.7");
        assert_eq!(android["info"]["pageUrl"], "https://fallback");
        assert_eq!(android["info"]["publishedAtMs"], 1798761599000i64);
        assert_eq!(s_handle("updateParseLatest", &json!({"body": "not json", "platform": "windows"}))["ok"], false);
        assert_eq!(rfc3339_to_ms("2027-01-01T08:00:00.5+08:00"), Some(1798761600500));
        assert_eq!(s_handle("updateSha256FromDigest", &json!({"digest": format!("sha256:{}", "A".repeat(64))}))["sha256"], "a".repeat(64));
        assert!(s_handle("updateSha256FromDigest", &json!({"digest": "md5:abc"}))["sha256"].is_null());
        let sums = "aaaa  Music-Setup.exe\nBBBB *music-android.apk\n";
        assert_eq!(s_handle("updateParseSumsEntry", &json!({"text": sums, "fileName": "MUSIC-ANDROID.APK"}))["sha256"], "bbbb");
        assert!(s_handle("updateParseSumsEntry", &json!({"text": sums, "fileName": "missing"}))["sha256"].is_null());
        let root = temp_root("update_which");
        fs::create_dir_all(root.join("bin")).unwrap();
        fs::write(root.join("bin").join("demo-tool"), b"x").unwrap();
        let w = s_handle("updateWhich", &json!({
            "name": "demo-tool", "pathEnv": "", "separator": ":", "pathSeparator": "/",
            "fallbacks": [root.join("bin").to_string_lossy()]
        }));
        assert!(w["path"].as_str().unwrap().ends_with("demo-tool"));
        let _ = fs::remove_dir_all(&root);
    }

    fn s_handle(action: &str, payload: &Value) -> Value {
        let mut s = AppStore::default();
        s.handle(action, payload)
    }
}
