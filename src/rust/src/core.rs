//! 统一音乐核心入口：模块路由、快照、可确认效果队列与 C ABI。
//!
//! 命令格式：`{"module":"playback|network|storage|lyrics|media|effects|core","action":"...","payload":{...}}`
//! 返回：`{"ok":bool,"module":"...","action":"...","result":...}`；普通命令不附带
//! 完整 snapshot 与 effects，需要完整状态时显式调用 `core.snapshot`，常规刷新用 `core.summary`。

use crate::lyrics::LyricDoc;
use crate::network::NetworkState;
use crate::playback::{Effect, PlaybackState};
use crate::storage::{mv_available, resolve_cover, AppStore};
use serde_json::{json, Value};
use std::collections::HashMap;
use std::ffi::{CStr, CString};
use std::os::raw::c_char;
use std::sync::{Mutex, OnceLock};

pub struct MusicCore {
    pub playback: PlaybackState,
    pub network: NetworkState,
    pub storage: AppStore,
    pub lyrics_docs: HashMap<String, LyricDoc>,
    pub last_lyric_id: String,
    pub mv_entries: HashMap<String, Value>,
    pub cover_entries: HashMap<String, Value>,
    pub effects: Vec<Effect>,
    pub next_effect_id: u64,
    pub command_count: u64,
}

impl Default for MusicCore {
    fn default() -> Self {
        Self {
            playback: PlaybackState::default(),
            network: NetworkState::default(),
            storage: AppStore::default(),
            lyrics_docs: HashMap::new(),
            last_lyric_id: String::new(),
            mv_entries: HashMap::new(),
            cover_entries: HashMap::new(),
            effects: Vec::new(),
            next_effect_id: 1,
            command_count: 0,
        }
    }
}

impl MusicCore {
    fn push_effect(&mut self, kind: String, payload: Value) {
        let id = self.next_effect_id;
        self.next_effect_id += 1;
        self.effects.push(Effect {
            id,
            kind,
            payload,
            acknowledged: false,
        });
        // 有界效果队列：生产路径应定期消费并清理；极端情况下丢弃最旧的一半，
        // 避免网络请求持续增加导致每次响应/快照无限膨胀。
        const MAX_EFFECTS: usize = 256;
        if self.effects.len() > MAX_EFFECTS {
            let drop_count = self.effects.len() - MAX_EFFECTS / 2;
            self.effects.drain(0..drop_count);
        }
    }

    pub fn snapshot(&self) -> Value {
        let lyric = self
            .lyrics_docs
            .get(&self.last_lyric_id)
            .map(|d| {
                json!({
                    "id": self.last_lyric_id,
                    "lineCount": d.lines.len(),
                    "hasWordTiming": d.has_word_timing,
                    "offsetMs": d.offset_ms,
                })
            })
            .unwrap_or(Value::Null);
        json!({
            "playback": self.playback.snapshot(),
            "network": self.network.snapshot(),
            "storage": self.storage.snapshot_value(),
            "lyrics": lyric,
            "effects": self.effects,
            "commandCount": self.command_count,
            "schemaVersion": 2,
        })
    }

    /// 轻量摘要：只包含常规界面刷新需要的状态计数与标量，不含队列、历史、
    /// 设置全表、喜欢列表、下载列表等大字段。
    pub fn summary(&self) -> Value {
        let playback = &self.playback;
        let current = playback.current();
        json!({
            "playback": {
                "index": playback.index,
                "status": playback.status,
                "mode": playback.mode,
                "speed": playback.speed,
                "volume": playback.volume,
                "muted": playback.muted,
                "queueLength": playback.queue.len(),
                "currentId": current.and_then(|c| c.get("id")).cloned().unwrap_or(Value::Null),
                "currentName": current.and_then(|c| c.get("name")).cloned().unwrap_or(Value::Null),
                "playedCount": playback.played_count,
                "crossfadeEnabled": playback.crossfade_enabled,
            },
            "storage": {
                "settingsCount": self.storage.settings.len(),
                "likedCount": self.storage.liked_ids.len(),
                "downloadsCount": self.storage.downloads.len(),
                "cacheEntries": self.storage.cache_index.len(),
            },
            "network": {
                "activeSource": self.network.active_source,
                "hasCookies": !self.network.cookies.is_empty(),
                "lastRoute": self.network.last_route,
            },
            "lyricsLineCount": self.lyrics_docs.get(&self.last_lyric_id).map(|d| d.lines.len()).unwrap_or(0),
            "pendingEffects": self.effects.len(),
            "commandCount": self.command_count,
            "schemaVersion": 2,
        })
    }

    pub fn command(&mut self, cmd: &Value) -> Value {
        self.command_count += 1;
        let module = cmd.get("module").and_then(|v| v.as_str()).unwrap_or("");
        let action = cmd.get("action").and_then(|v| v.as_str()).unwrap_or("");
        let payload = cmd.get("payload").cloned().unwrap_or(json!({}));
        let result = match module {
            "playback" => {
                let mut fx = Vec::new();
                let r = self.playback.apply_command_public(action, &payload, &mut fx);
                for e in fx {
                    self.push_effect(e.kind, e.payload);
                }
                r
            }
            "network" => {
                let r = self.network.handle(action, &payload);
                if let Some(e) = r.get("effect") {
                    if let Some(kind) = e.get("type").and_then(|v| v.as_str()) {
                        self.push_effect(kind.to_string(), e.get("payload").cloned().unwrap_or(json!({})));
                    }
                }
                r
            }
            "http" => crate::http::handle(action, &payload),
            "relay" => crate::relay::handle(action, &payload),
            "storage" => {
                let r = self.storage.handle(action, &payload);
                if let Some(e) = r.get("effect") {
                    if let Some(kind) = e.get("type").and_then(|v| v.as_str()) {
                        self.push_effect(kind.to_string(), e.get("payload").cloned().unwrap_or(json!({})));
                    }
                }
                if let Some(arr) = r.get("removed").and_then(|v| v.as_array()) {
                    for e in arr {
                        if let Some(kind) = e.get("type").and_then(|v| v.as_str()) {
                            self.push_effect(kind.to_string(), e.get("payload").cloned().unwrap_or(json!({})));
                        }
                    }
                }
                r
            }
            "lyrics" => self.handle_lyrics(action, &payload),
            "equalizer" => crate::equalizer::handle(action, &payload),
            "playlists" => crate::playlists::handle(action, &payload),
            "search" => crate::search::handle(action, &payload),
            "library" => crate::library::handle(action, &payload),
            "matching" => crate::matching::handle(action, &payload),
            "platform" => crate::platform::handle(action, &payload),
            "encrypted" => crate::encrypted::handle(action, &payload),
            "tags" => crate::tags::handle(action, &payload),
            "tag_write" => crate::tag_write::handle(action, &payload),
            "media" => match action {
                "resolveCover" => {
                    let cands = payload.get("candidates").and_then(|v| v.as_array()).cloned().unwrap_or_default();
                    let locals = payload
                        .get("localFiles")
                        .and_then(|v| v.as_array())
                        .map(|a| a.iter().filter_map(|x| x.as_str().map(|s| s.to_string())).collect::<Vec<_>>())
                        .unwrap_or_default();
                    resolve_cover(&cands, &locals)
                }
                "mvAvailable" => json!({"available": mv_available(payload.get("detail").unwrap_or(&payload))}),
                "mvQuery" => {
                    let source = payload.get("sourceId").and_then(|v| v.as_str()).unwrap_or("");
                    let mv_id = payload.get("mvId").and_then(|v| v.as_i64()).unwrap_or(0);
                    let now = payload.get("nowMs").and_then(|v| v.as_i64()).unwrap_or(0);
                    let key = format!("{}#{}", source, mv_id);
                    if source.is_empty() || mv_id <= 0 {
                        return json!({"playable": false, "detail": null, "known": false});
                    }
                    if let Some(e) = self.mv_entries.get(&key) {
                        let playable = e.get("playable").and_then(|v| v.as_bool()).unwrap_or(false);
                        let checked = e.get("checkedAtMs").and_then(|v| v.as_i64()).unwrap_or(0);
                        let ttl = if playable { 6 * 60 * 60 * 1000 } else { 2 * 60 * 1000 };
                        let fresh = now > 0 && checked > 0 && now - checked <= ttl;
                        let usable = playable && fresh;
                        json!({
                            "playable": usable,
                            "detail": if usable { e.get("detail").cloned().unwrap_or(Value::Null) } else { Value::Null },
                            "known": fresh
                        })
                    } else {
                        json!({"playable": false, "detail": null, "known": false})
                    }
                }
                "mvRecord" => {
                    let source = payload.get("sourceId").and_then(|v| v.as_str()).unwrap_or("");
                    let mv_id = payload.get("mvId").and_then(|v| v.as_i64()).unwrap_or(0);
                    if source.is_empty() || mv_id <= 0 {
                        return json!({"ok": false, "error": "invalid_mv_key"});
                    }
                    let key = format!("{}#{}", source, mv_id);
                    self.mv_entries.insert(key, json!({
                        "playable": payload.get("playable").and_then(|v| v.as_bool()).unwrap_or(false),
                        "detail": payload.get("detail").cloned().unwrap_or(Value::Null),
                        "checkedAtMs": payload.get("nowMs").and_then(|v| v.as_i64()).unwrap_or(0),
                    }));
                    json!({"ok": true})
                }
                "mvInvalidate" => {
                    let source = payload.get("sourceId").and_then(|v| v.as_str()).unwrap_or("");
                    let mv_id = payload.get("mvId").and_then(|v| v.as_i64()).unwrap_or(0);
                    self.mv_entries.remove(&format!("{}#{}", source, mv_id));
                    json!({"ok": true})
                }
                "mvClear" => {
                    self.mv_entries.clear();
                    json!({"ok": true})
                }
                "coverStatus" => {
                    let key = format!("{}#{}",
                        payload.get("sourceId").and_then(|v| v.as_str()).unwrap_or("").trim(),
                        payload.get("id").and_then(|v| v.as_i64()).unwrap_or(0));
                    let now = payload.get("nowMs").and_then(|v| v.as_i64()).unwrap_or(0);
                    if let Some(e) = self.cover_entries.get(&key) {
                        let url = e.get("coverUrl").and_then(|v| v.as_str()).unwrap_or("");
                        let tried = e.get("tried").and_then(|v| v.as_bool()).unwrap_or(false);
                        let failed_at = e.get("failedAtMs").and_then(|v| v.as_i64()).unwrap_or(0);
                        let blocked = failed_at > 0 && now > 0 && now - failed_at < 5 * 60 * 1000;
                        json!({"cached": !url.is_empty(), "url": url, "tried": tried, "blocked": blocked})
                    } else {
                        json!({"cached": false, "url": "", "tried": false, "blocked": false})
                    }
                }
                "coverTried" => {
                    let key = format!("{}#{}",
                        payload.get("sourceId").and_then(|v| v.as_str()).unwrap_or("").trim(),
                        payload.get("id").and_then(|v| v.as_i64()).unwrap_or(0));
                    let entry = self.cover_entries.entry(key).or_insert_with(|| json!({"coverUrl":"","failedAtMs":0}));
                    if let Some(obj) = entry.as_object_mut() {
                        obj.insert("tried".into(), json!(payload.get("tried").and_then(|v| v.as_bool()).unwrap_or(false)));
                    }
                    json!({"ok": true})
                }
                "coverRecord" => {
                    let key = format!("{}#{}",
                        payload.get("sourceId").and_then(|v| v.as_str()).unwrap_or("").trim(),
                        payload.get("id").and_then(|v| v.as_i64()).unwrap_or(0));
                    let url = payload.get("url").and_then(|v| v.as_str()).unwrap_or("");
                    if !url.is_empty() {
                        self.cover_entries.insert(key, json!({"coverUrl": url, "failedAtMs": 0, "tried": false}));
                    }
                    json!({"ok": true})
                }
                "coverFail" => {
                    let key = format!("{}#{}",
                        payload.get("sourceId").and_then(|v| v.as_str()).unwrap_or("").trim(),
                        payload.get("id").and_then(|v| v.as_i64()).unwrap_or(0));
                    let entry = self.cover_entries.entry(key).or_insert_with(|| json!({"coverUrl":"","tried":false}));
                    if let Some(obj) = entry.as_object_mut() {
                        obj.insert("failedAtMs".into(), json!(payload.get("nowMs").and_then(|v| v.as_i64()).unwrap_or(0)));
                        obj.insert("tried".into(), json!(false));
                    }
                    json!({"ok": true})
                }
                "coverClear" => {
                    self.cover_entries.clear();
                    json!({"ok": true})
                }
                _ => json!({"ok": false, "error": {"code": "unknown_action", "message": action}}),
            },
            "effects" => match action {
                "ack" => {
                    let id = payload.get("id").and_then(|v| v.as_u64()).unwrap_or(0);
                    let before = self.effects.len();
                    self.effects.retain(|e| e.id != id);
                    json!({"ok": self.effects.len() < before})
                }
                "ackAll" => {
                    let ids: std::collections::HashSet<u64> = payload
                        .get("ids")
                        .and_then(|v| v.as_array())
                        .map(|a| a.iter().filter_map(|x| x.as_u64()).collect())
                        .unwrap_or_default();
                    if ids.is_empty() {
                        self.effects.clear();
                    } else {
                        self.effects.retain(|e| !ids.contains(&e.id));
                    }
                    json!({"ok": true})
                }
                "clear" => {
                    self.effects.clear();
                    json!({"ok": true})
                }
                "drain" | "take" => {
                    let batch: Vec<Effect> = self.effects.drain(..).collect();
                    json!({"ok": true, "effects": batch})
                }
                "pending" => json!({"effects": self.effects.iter().filter(|e| !e.acknowledged).cloned().collect::<Vec<_>>()}),
                _ => json!({"ok": false, "error": {"code": "unknown_action", "message": action}}),
            },
            "core" => match action {
                "snapshot" => json!({"ok": true, "snapshot": self.snapshot()}),
                "summary" => json!({"ok": true, "summary": self.summary()}),
                "reset" => {
                    *self = MusicCore::default();
                    json!({"ok": true})
                }
                "version" => json!({"ok": true, "api": 2, "features": [
                    "playback", "network", "lyrics", "storage", "downloads", "cache",
                    "replay_gain", "update", "effects", "media", "encrypted", "tags", "tag_write",
                    "core.snapshot", "core.summary", "effects.drain"
                ]}),
                _ => json!({"ok": false, "error": {"code": "unknown_action", "message": action}}),
            },
            _ => json!({"ok": false, "error": {"code": "unknown_module", "message": module}}),
        };
        let ok = result.get("ok").and_then(|v| v.as_bool()).unwrap_or_else(|| {
            !result.get("error").is_some() && result.get("error").and_then(|v| v.as_str()).map(|s| s.is_empty()).unwrap_or(true)
        });
        // 普通命令只返回本次操作结果：不附带完整 snapshot 与 effects 列表。
        // 需要完整状态时显式调用 core.snapshot；常规刷新使用 core.summary。
        json!({
            "ok": ok,
            "module": module,
            "action": action,
            "result": result,
        })
    }

    fn handle_lyrics(&mut self, action: &str, p: &Value) -> Value {
        let id = p.get("id").and_then(|v| v.as_str()).unwrap_or("default");
        match action {
            "parse" | "load" => {
                let raw = p.get("raw").and_then(|v| v.as_str()).unwrap_or("");
                let mut doc = crate::lyrics::parse(raw);
                if let Some(t) = p.get("translation").and_then(|v| v.as_str()) {
                    crate::lyrics::merge_translation(&mut doc, t);
                }
                if let Some(r) = p.get("romaji").and_then(|v| v.as_str()) {
                    crate::lyrics::merge_romaji(&mut doc, r);
                }
                if let Some(off) = p.get("offsetMs").and_then(|v| v.as_i64()) {
                    doc.offset_ms = off;
                }
                let snap = crate::lyrics::snapshot(&doc, p.get("positionMs").and_then(|v| v.as_i64()).unwrap_or(0));
                self.lyrics_docs.insert(id.to_string(), doc);
                self.last_lyric_id = id.to_string();
                snap
            }
            "setOffset" => {
                let off = p.get("offsetMs").and_then(|v| v.as_i64()).unwrap_or(0);
                if let Some(doc) = self.lyrics_docs.get_mut(id) {
                    doc.offset_ms = off;
                } else if let Some(raw) = p.get("raw").and_then(|v| v.as_str()) {
                    let mut doc = crate::lyrics::parse(raw);
                    doc.offset_ms = off;
                    self.lyrics_docs.insert(id.to_string(), doc);
                }
                if let Some(doc) = self.lyrics_docs.get(id) {
                    crate::lyrics::snapshot(doc, p.get("positionMs").and_then(|v| v.as_i64()).unwrap_or(0))
                } else {
                    json!({"lines": []})
                }
            }
            "query" | "active" => {
                let pos = p.get("positionMs").and_then(|v| v.as_i64()).unwrap_or(0);
                if let Some(doc) = self.lyrics_docs.get(id) {
                    crate::lyrics::snapshot(doc, pos)
                } else {
                    json!({"lines": [], "activeLine": -1, "activeWord": -1})
                }
            }
            "clear" => {
                self.lyrics_docs.remove(id);
                json!({"ok": true})
            }
            _ => crate::lyrics::handle(action, p),
        }
    }
}

static CORE: OnceLock<Mutex<MusicCore>> = OnceLock::new();

fn core() -> &'static Mutex<MusicCore> {
    CORE.get_or_init(|| Mutex::new(MusicCore::default()))
}

fn string_to_c(s: String) -> *mut c_char {
    match CString::new(s) {
        Ok(c) => c.into_raw(),
        Err(_) => CString::new("{\"ok\":false,\"error\":\"interior nul byte\"}")
            .unwrap()
            .into_raw(),
    }
}

#[no_mangle]
pub extern "C" fn music_core_command(command_json: *const c_char) -> *mut c_char {
    let result = std::panic::catch_unwind(|| {
        if command_json.is_null() {
            return string_to_c(
                json!({"ok": false, "error": {"code": "null_command", "message": "command_json is null"}})
                    .to_string(),
            );
        }
        let raw = unsafe { CStr::from_ptr(command_json) }
            .to_string_lossy()
            .to_string();
        let parsed: Value = match serde_json::from_str(&raw) {
            Ok(v) => v,
            Err(e) => {
                return string_to_c(
                    json!({"ok": false, "error": {"code": "invalid_json", "message": e.to_string()}})
                        .to_string(),
                );
            }
        };
        let module = parsed.get("module").and_then(|v| v.as_str()).unwrap_or("");
        let action = parsed.get("action").and_then(|v| v.as_str()).unwrap_or("");
        let payload = parsed.get("payload").cloned().unwrap_or(json!({}));
        // http / relay 拥有各自独立的运行时与锁，且可能阻塞在网络 I/O 或取消等待上，
        // 绝不能放进统一业务核心的全局互斥锁里执行；否则任一后台网络请求都会把
        // UI isolate 的同步 FFI 调用卡到请求超时。
        if module == "http" || module == "relay" {
            let result = if module == "http" {
                crate::http::handle(action, &payload)
            } else {
                crate::relay::handle(action, &payload)
            };
            let ok = result.get("ok").and_then(|v| v.as_bool()).unwrap_or_else(|| {
                result.get("error").is_none()
                    || result
                        .get("error")
                        .and_then(|v| v.as_str())
                        .map(|s| s.is_empty())
                        .unwrap_or(true)
            });
            let out = json!({
                "ok": ok,
                "module": module,
                "action": action,
                "result": result,
            });
            return string_to_c(out.to_string());
        }
        // 无共享状态的模块全部绕过全局 MusicCore 锁：文件扫描、标签解析、哈希、
        // 加解密与写盘等重活不再阻塞播放控制等核心命令。
        let lock_free_result = match module {
            "library" => Some(crate::library::handle(action, &payload)),
            "tags" => Some(crate::tags::handle(action, &payload)),
            "tag_write" => Some(crate::tag_write::handle(action, &payload)),
            "platform" => Some(crate::platform::handle(action, &payload)),
            "encrypted" => Some(crate::encrypted::handle(action, &payload)),
            "search" => Some(crate::search::handle(action, &payload)),
            "playlists" => Some(crate::playlists::handle(action, &payload)),
            "matching" => Some(crate::matching::handle(action, &payload)),
            "equalizer" => Some(crate::equalizer::handle(action, &payload)),
            _ => None,
        };
        if let Some(result) = lock_free_result {
            let ok = result.get("ok").and_then(|v| v.as_bool()).unwrap_or_else(|| {
                result.get("error").is_none()
                    || result
                        .get("error")
                        .and_then(|v| v.as_str())
                        .map(|s| s.is_empty())
                        .unwrap_or(true)
            });
            let out = json!({
                "ok": ok,
                "module": module,
                "action": action,
                "result": result,
            });
            return string_to_c(out.to_string());
        }
        let out = match core().lock() {
            Ok(mut c) => c.command(&parsed),
            Err(_) => json!({"ok": false, "error": {"code": "lock_poisoned"}}),
        };
        string_to_c(out.to_string())
    });
    result.unwrap_or_else(|_| string_to_c(json!({"ok": false, "error": {"code": "panic"}}).to_string()))
}

#[no_mangle]
pub extern "C" fn music_core_snapshot() -> *mut c_char {
    let result = std::panic::catch_unwind(|| match core().lock() {
        Ok(c) => string_to_c(c.snapshot().to_string()),
        Err(_) => string_to_c(json!({"ok": false, "error": {"code": "lock_poisoned"}}).to_string()),
    });
    result.unwrap_or_else(|_| string_to_c(json!({"ok": false, "error": {"code": "panic"}}).to_string()))
}

#[no_mangle]
pub extern "C" fn music_core_free_string(ptr: *mut c_char) {
    if !ptr.is_null() {
        unsafe {
            let _ = CString::from_raw(ptr);
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn unified_command_snapshot_and_effects_queue() {
        let mut c = MusicCore::default();
        let r = c.command(&json!({"module":"playback","action":"setQueue","payload":{"songs":[{"id":"1","sourceId":"ncm"},{"id":"2","sourceId":"ncm"}],"start":0}}));
        assert_eq!(r["ok"], true);
        // 普通命令响应只含本次结果信封，不再附带完整 snapshot / effects。
        assert!(r.get("snapshot").is_none());
        assert!(r.get("effects").is_none());
        assert!(!c.effects.is_empty());
        let ids: Vec<u64> = c.effects.iter().map(|e| e.id).collect();
        let pending = c.command(&json!({"module":"effects","action":"pending"}));
        assert_eq!(pending["result"]["effects"].as_array().unwrap().len(), ids.len());
        let a = c.command(&json!({"module":"effects","action":"ack","payload":{"id":ids[0]}}));
        assert_eq!(a["result"]["ok"], true);
        assert_eq!(c.effects.len(), ids.len() - 1);
        let drained = c.command(&json!({"module":"effects","action":"drain"}));
        assert_eq!(drained["result"]["effects"].as_array().unwrap().len(), ids.len() - 1);
        assert!(c.effects.is_empty());
        let snap = c.command(&json!({"module":"core","action":"snapshot"}));
        assert_eq!(snap["result"]["snapshot"]["playback"]["index"], 0);
        assert_eq!(snap["result"]["snapshot"]["playback"]["queue"].as_array().unwrap().len(), 2);
        let summary = c.command(&json!({"module":"core","action":"summary"}));
        assert_eq!(summary["result"]["summary"]["playback"]["queueLength"], 2);
        assert!(summary["result"]["summary"]["playback"].get("queue").is_none());
        assert!(c.command(&json!({"module":"nope","action":"x"})).get("error").is_some() || c.command(&json!({"module":"nope","action":"x"}))["ok"] == false);
    }

    #[test]
    fn mv_availability_ttl_record_invalidate_and_clear() {
        let mut c = MusicCore::default();
        let r = c.command(&json!({"module":"media","action":"mvRecord","payload":{"sourceId":"ncm","mvId":9,"playable":true,"detail":{"url":"https://v"},"nowMs":1000}}));
        assert_eq!(r["ok"], true);
        let q = c.command(&json!({"module":"media","action":"mvQuery","payload":{"sourceId":"ncm","mvId":9,"nowMs":2000}}));
        assert_eq!(q["result"]["playable"], true);
        assert_eq!(q["result"]["detail"]["url"], "https://v");
        let expired = c.command(&json!({"module":"media","action":"mvQuery","payload":{"sourceId":"ncm","mvId":9,"nowMs":99999999}}));
        assert_eq!(expired["result"]["playable"], false);
        c.command(&json!({"module":"media","action":"mvInvalidate","payload":{"sourceId":"ncm","mvId":9}}));
        let gone = c.command(&json!({"module":"media","action":"mvQuery","payload":{"sourceId":"ncm","mvId":9,"nowMs":2000}}));
        assert_eq!(gone["result"]["known"], false);
    }

    #[test]
    fn cover_cache_tried_and_failure_cooldown() {
        let mut c = MusicCore::default();
        let q = c.command(&json!({"module":"media","action":"coverRecord","payload":{"sourceId":"ncm","id":7,"url":"https://img/7.jpg"}}));
        assert_eq!(q["ok"], true);
        let st = c.command(&json!({"module":"media","action":"coverStatus","payload":{"sourceId":"ncm","id":7,"nowMs":1000}}));
        assert_eq!(st["result"]["cached"], true);
        assert_eq!(st["result"]["url"], "https://img/7.jpg");
        c.command(&json!({"module":"media","action":"coverFail","payload":{"sourceId":"ncm","id":8,"nowMs":1000}}));
        let blocked = c.command(&json!({"module":"media","action":"coverStatus","payload":{"sourceId":"ncm","id":8,"nowMs":2000}}));
        assert_eq!(blocked["result"]["blocked"], true);
        let expired = c.command(&json!({"module":"media","action":"coverStatus","payload":{"sourceId":"ncm","id":8,"nowMs":301000}}));
        assert_eq!(expired["result"]["blocked"], false);
    }

    #[test]
    fn unified_lyrics_and_storage_and_network_routing() {
        let mut c = MusicCore::default();
        let l = c.command(&json!({"module":"lyrics","action":"parse","payload":{"id":"s1","raw":"[00:01.00]hello","positionMs":1000}}));
        assert_eq!(l["result"]["activeLine"], 0);
        let s = c.command(&json!({"module":"storage","action":"setSetting","payload":{"key":"k","value":7}}));
        assert!(s.get("snapshot").is_none());
        assert_eq!(s["ok"], true);
        let snap = c.command(&json!({"module":"core","action":"snapshot"}));
        assert_eq!(snap["result"]["snapshot"]["storage"]["settings"]["k"], 7);
        let n = c.command(&json!({"module":"network","action":"request","payload":{"endpoint":"song.urls","url":"https://music.163.com/api","requestId":"r1"}}));
        assert_eq!(n["ok"], true);
        assert!(n.get("effects").is_none());
        let drained = c.command(&json!({"module":"effects","action":"drain"}));
        let fx = drained["result"]["effects"].as_array().unwrap();
        assert!(fx.iter().any(|e| e["type"] == "http_request"));
        assert!(c.effects.is_empty());
    }

    #[test]
    fn large_state_command_response_has_no_snapshot_or_effects() {
        let mut c = MusicCore::default();
        let songs: Vec<Value> = (0..1000)
            .map(|i| json!({"id": format!("s{i}"), "sourceId": "ncm", "name": format!("Song {i}"), "artist": "A"}))
            .collect();
        let r = c.command(&json!({"module":"playback","action":"setQueue","payload":{"songs":songs,"start":0}}));
        assert_eq!(r["ok"], true);
        for i in 0..500 {
            let _ = c.command(&json!({"module":"storage","action":"addLiked","payload":{"id": format!("l{i}"), "sourceId":"ncm"}}));
        }
        for i in 0..1000 {
            c.storage.settings.insert(format!("key_{i}"), json!(i));
        }
        for i in 0..200 {
            c.push_effect("http_request".into(), json!({"i": i}));
        }
        // effects 队列有界：超过上限时丢弃最旧一半，不会无界增长。
        assert!(c.effects.len() <= 256);
        let r = c.command(&json!({"module":"playback","action":"setVolume","payload":{"volume":0.5}}));
        let raw = r.to_string();
        assert!(r.get("snapshot").is_none());
        assert!(r.get("effects").is_none());
        assert!(raw.len() < 2048, "ordinary command response too large: {}", raw.len());
        let snap = c.command(&json!({"module":"core","action":"snapshot"}));
        assert_eq!(snap["result"]["snapshot"]["playback"]["queue"].as_array().unwrap().len(), 1000);
        assert_eq!(snap["result"]["snapshot"]["storage"]["settings"].as_object().unwrap().len() >= 1000, true);
        let summary = c.command(&json!({"module":"core","action":"summary"}));
        assert!(summary.to_string().len() < 2048);
        assert_eq!(summary["result"]["summary"]["playback"]["queueLength"], 1000);
        let clear = c.command(&json!({"module":"effects","action":"clear"}));
        assert_eq!(clear["ok"], true);
        assert!(c.effects.is_empty());
    }

    #[test]
    fn scalar_ffi_10000_calls_do_not_touch_core_lock_or_json() {
        // 标量 ABI 不获取全局 CORE 锁：即使别处持有 CORE 锁也能立刻返回。
        let held = core().lock().unwrap();
        let start = std::time::Instant::now();
        let mut acc = 0i64;
        for i in 0..10000 {
            let pos = 1000 + i as i64;
            acc += crate::scalar::music_scalar_lyric_estimate(pos, 0, 1, 16, 1.0, 1, 200000);
            acc += crate::scalar::music_scalar_volume_level(0.5, 0) as i64;
            acc += crate::scalar::music_scalar_normalize_speed(1.25) as i64;
            assert!(crate::scalar::music_scalar_fade_progress(100, 500) > 0.0);
            assert_ne!(crate::scalar::music_scalar_fade_gain(0.0, 1.0, 0.5, 0), 0.0);
        }
        drop(held);
        assert!(acc != 0);
        assert!(start.elapsed().as_millis() < 3000, "scalar calls too slow");
    }

    #[test]
    fn http_ffi_bypasses_core_lock() {
        let held = core().lock().unwrap();
        let (tx, rx) = std::sync::mpsc::channel();
        let h = std::thread::spawn(move || {
            let cmd = CString::new(
                r#"{"module":"http","action":"cancel","payload":{"id":999999}}"#,
            )
            .unwrap();
            let ptr = music_core_command(cmd.as_ptr());
            let raw = unsafe { CStr::from_ptr(ptr) }
                .to_string_lossy()
                .to_string();
            music_core_free_string(ptr);
            let _ = tx.send(raw);
        });
        let out = rx
            .recv_timeout(std::time::Duration::from_secs(2))
            .expect("http 模块不应等待业务核心全局锁");
        drop(held);
        h.join().unwrap();
        assert!(out.contains("\"result\""), "unexpected envelope: {out}");
    }
}
