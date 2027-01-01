//! 播放核心：队列、播放模式、随机历史、倍速、A-B 复读、音量、
//! 预加载/曲末交叠状态、失败换源与音质降级。所有状态转换以 Rust 为唯一事实源，
//! 通过效果列表把音频引擎动作交给 Flutter 薄桥接执行。

use serde::{Deserialize, Serialize};
use serde_json::{json, Value};

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct Effect {
    pub id: u64,
    #[serde(rename = "type")]
    pub kind: String,
    pub payload: Value,
    #[serde(default)]
    pub acknowledged: bool,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct PlaybackState {
    pub queue: Vec<Value>,
    pub index: i64,
    pub mode: String,
    pub shuffle_history: Vec<i64>,
    pub shuffle_cursor: i64,
    pub forced_next_key: Option<String>,
    pub speed: f64,
    pub ab_start_ms: Option<i64>,
    pub ab_end_ms: Option<i64>,
    pub volume: f64,
    pub muted: bool,
    pub status: String,
    pub error: Option<String>,
    pub quality_br: i64,
    pub auto_source_attempted: bool,
    pub cross_source_active: bool,
    pub preload_index: Option<i64>,
    pub crossfade_enabled: bool,
    pub fade_gain: f64,
    pub fade_in_out: bool,
    pub smart_fade: bool,
    pub played_count: u64,
    pub history: Vec<String>,
    pub current_source_id: Option<String>,
    #[serde(default)]
    pub first_sound_awaiting: bool,
    #[serde(default)]
    pub first_sound_issued_ms: Option<i64>,
}

impl Default for PlaybackState {
    fn default() -> Self {
        Self {
            queue: Vec::new(),
            index: -1,
            mode: "sequence".into(),
            shuffle_history: Vec::new(),
            shuffle_cursor: -1,
            forced_next_key: None,
            speed: 1.0,
            ab_start_ms: None,
            ab_end_ms: None,
            volume: 1.0,
            muted: false,
            status: "idle".into(),
            error: None,
            quality_br: 320000,
            auto_source_attempted: false,
            cross_source_active: false,
            preload_index: None,
            crossfade_enabled: true,
            fade_gain: 1.0,
            fade_in_out: false,
            smart_fade: false,
            played_count: 0,
            history: Vec::new(),
            current_source_id: None,
            first_sound_awaiting: false,
            first_sound_issued_ms: None,
        }
    }
}

fn song_key(song: &Value) -> String {
    let id = song.get("id").map(|v| v.to_string()).unwrap_or_default();
    let fp = song
        .get("filePath")
        .and_then(|v| v.as_str())
        .unwrap_or("")
        .to_string();
    format!("{}|{}", id.trim_matches('"'), fp)
}

fn song_source_id(song: &Value) -> String {
    song.get("sourceId")
        .and_then(|v| v.as_str())
        .unwrap_or("")
        .to_string()
}

impl PlaybackState {
    fn emit(out: &mut Vec<Effect>, kind: &str, payload: Value) {
        let id = 0;
        out.push(Effect {
            id,
            kind: kind.into(),
            payload,
            acknowledged: false,
        });
    }

    pub fn current(&self) -> Option<&Value> {
        if self.index < 0 || self.index as usize >= self.queue.len() {
            None
        } else {
            self.queue.get(self.index as usize)
        }
    }

    fn record_shuffle(&mut self, from: usize, to: usize) {
        self.shuffle_history.truncate((self.shuffle_cursor + 1).max(0) as usize);
        self.shuffle_history.push(from as i64);
        self.shuffle_history.push(to as i64);
        self.shuffle_cursor = self.shuffle_history.len() as i64 - 1;
    }

    fn next_index(&self, auto: bool, consume_history: bool) -> usize {
        if self.queue.is_empty() {
            return self.index.max(0) as usize;
        }
        let cur = self.index.max(0) as usize;
        if let Some(key) = &self.forced_next_key {
            if self.mode != "loopOne" {
                if let Some((i, _)) = self
                    .queue
                    .iter()
                    .enumerate()
                    .find(|(i, s)| *i != cur && &song_key(s) == key)
                {
                    return i;
                }
            }
        }
        match self.mode.as_str() {
            "loopOne" => cur,
            "shuffle" => {
                if consume_history {
                    // 历史游标的前进由 next 命令本身处理，这里返回当前游标后一项。
                    let next_cursor = self.shuffle_cursor + 1;
                    if next_cursor >= 0 && (next_cursor as usize) < self.shuffle_history.len() {
                        return self.shuffle_history[next_cursor as usize] as usize;
                    }
                }
                // 确定性伪随机：保证不重复当前曲且可复现。
                let len = self.queue.len();
                if len <= 1 {
                    return cur;
                }
                let seed = (self.played_count as usize)
                    .wrapping_mul(6364136223846793005usize)
                    .wrapping_add(1442695040888963407usize);
                let mut r = seed % (len - 1);
                if r >= cur {
                    r += 1;
                }
                r
            }
            _ => {
                if cur + 1 < self.queue.len() {
                    cur + 1
                } else if auto {
                    cur
                } else {
                    0
                }
            }
        }
    }

    pub fn snapshot(&self) -> Value {
        json!({
            "queue": self.queue,
            "index": self.index,
            "current": self.current(),
            "mode": self.mode,
            "speed": self.speed,
            "abStartMs": self.ab_start_ms,
            "abEndMs": self.ab_end_ms,
            "abRepeatActive": self.ab_start_ms.is_some() && self.ab_end_ms.is_some(),
            "volume": self.volume,
            "muted": self.muted,
            "status": self.status,
            "error": self.error,
            "qualityBr": self.quality_br,
            "autoSourceAttempted": self.auto_source_attempted,
            "crossSourceActive": self.cross_source_active,
            "preloadIndex": self.preload_index,
            "crossfadeEnabled": self.crossfade_enabled,
            "fadeGain": self.fade_gain,
            "fadeInOut": self.fade_in_out,
            "smartFade": self.smart_fade,
            "playedCount": self.played_count,
            "history": self.history,
            "currentSourceId": self.current_source_id,
            "shuffleDepth": self.shuffle_history.len(),
        })
    }

    pub fn apply_command_public(&mut self, action: &str, p: &Value, effects: &mut Vec<Effect>) -> Value {
        self.apply_command(action, p, effects)
    }

    fn apply_command(&mut self, action: &str, p: &Value, effects: &mut Vec<Effect>) -> Value {
        match action {
            "setQueue" | "playQueue" => {
                let songs = p
                    .get("songs")
                    .or_else(|| p.get("queue"))
                    .and_then(|v| v.as_array())
                    .cloned()
                    .unwrap_or_default();
                if songs.is_empty() {
                    return json!({"ok": false, "error": "empty_queue"});
                }
                let start = p.get("start").and_then(|v| v.as_i64()).unwrap_or(0);
                self.queue = songs;
                self.index = start.clamp(0, self.queue.len() as i64 - 1);
                self.error = None;
                self.status = "loading".into();
                self.preload_index = None;
                self.auto_source_attempted = false;
                self.cross_source_active = false;
                self.forced_next_key = None;
                self.shuffle_history.clear();
                self.shuffle_cursor = -1;
                self.ab_start_ms = None;
                self.ab_end_ms = None;
                let cur = self.current().cloned().unwrap_or(Value::Null);
                Self::emit(effects, "stop_audio", json!({}));
                Self::emit(
                    effects,
                    "load_track",
                    json!({"song": cur, "qualityBr": self.quality_br, "speed": self.speed}),
                );
                json!({"ok": true, "index": self.index})
            }
            "playAt" => {
                let idx = p.get("index").and_then(|v| v.as_i64()).unwrap_or(-1);
                if idx < 0 || idx as usize >= self.queue.len() {
                    return json!({"ok": false, "error": "index_out_of_range"});
                }
                if self.index != idx {
                    if self.mode == "shuffle" {
                        self.record_shuffle(self.index.max(0) as usize, idx as usize);
                    }
                    self.index = idx;
                }
                self.forced_next_key = None;
                self.error = None;
                self.status = "loading".into();
                self.preload_index = None;
                self.ab_start_ms = None;
                self.ab_end_ms = None;
                let cur = self.current().cloned().unwrap_or(Value::Null);
                Self::emit(effects, "stop_audio", json!({}));
                Self::emit(
                    effects,
                    "load_track",
                    json!({"song": cur, "qualityBr": self.quality_br, "speed": self.speed}),
                );
                json!({"ok": true, "index": self.index})
            }
            "next" => {
                if self.queue.is_empty() {
                    return json!({"ok": false, "error": "empty_queue"});
                }
                let auto = p.get("auto").and_then(|v| v.as_bool()).unwrap_or(false);
                let consume = p.get("consumeHistory").and_then(|v| v.as_bool()).unwrap_or(true);
                let from = self.index.max(0) as usize;
                if self.mode == "shuffle" && consume {
                    let nc = self.shuffle_cursor + 1;
                    if nc >= 0 && (nc as usize) < self.shuffle_history.len() {
                        self.shuffle_cursor = nc;
                        let to = self.shuffle_history[nc as usize] as usize;
                        if to < self.queue.len() {
                            self.index = to as i64;
                        }
                    } else {
                        let to = self.next_index(auto, false);
                        self.record_shuffle(from, to);
                        self.index = to as i64;
                    }
                } else {
                    let to = self.next_index(auto, consume);
                    if self.mode == "shuffle" {
                        self.record_shuffle(from, to);
                    }
                    self.index = to as i64;
                }
                self.forced_next_key = None;
                self.status = "loading".into();
                self.error = None;
                let cur = self.current().cloned().unwrap_or(Value::Null);
                Self::emit(effects, "stop_audio", json!({}));
                Self::emit(
                    effects,
                    "load_track",
                    json!({"song": cur, "qualityBr": self.quality_br, "speed": self.speed}),
                );
                json!({"ok": true, "index": self.index})
            }
            "previous" => {
                if self.queue.is_empty() {
                    return json!({"ok": false, "error": "empty_queue"});
                }
                let mut target = if self.mode == "shuffle" && self.shuffle_cursor >= 2 {
                    self.shuffle_cursor -= 2;
                    self.shuffle_history[self.shuffle_cursor as usize] as i64
                } else {
                    (self.index - 1 + self.queue.len() as i64) % self.queue.len() as i64
                };
                if target < 0 || target as usize >= self.queue.len() {
                    target = 0;
                }
                self.index = target;
                self.status = "loading".into();
                self.error = None;
                let cur = self.current().cloned().unwrap_or(Value::Null);
                Self::emit(effects, "stop_audio", json!({}));
                Self::emit(
                    effects,
                    "load_track",
                    json!({"song": cur, "qualityBr": self.quality_br, "speed": self.speed}),
                );
                json!({"ok": true, "index": self.index})
            }
            "setMode" => {
                let mode = p.get("mode").and_then(|v| v.as_str()).unwrap_or("sequence");
                if !matches!(mode, "sequence" | "shuffle" | "loopOne" | "loopAll") {
                    return json!({"ok": false, "error": "invalid_mode"});
                }
                self.mode = if mode == "loopAll" { "sequence" } else { mode }.into();
                Self::emit(effects, "update_mode", json!({"mode": self.mode}));
                json!({"ok": true, "mode": self.mode})
            }
            "cycleMode" => {
                let next = match self.mode.as_str() {
                    "sequence" => "loopOne",
                    "loopOne" => "shuffle",
                    _ => "sequence",
                };
                self.mode = next.into();
                Self::emit(effects, "update_mode", json!({"mode": self.mode}));
                json!({"ok": true, "mode": self.mode})
            }
            "normalizeSpeed" => {
                let raw = p.get("speed").and_then(|v| v.as_f64());
                json!({ "speed": normalize_speed(raw) })
            }
            "speedLabel" => {
                let raw = p.get("speed").and_then(|v| v.as_f64());
                json!({ "label": speed_label(raw) })
            }
            "isDefaultSpeed" => {
                let raw = p.get("speed").and_then(|v| v.as_f64());
                json!({ "isDefault": normalize_speed(raw) == 1.0 })
            }
            "trimPlayed" => {
                let current = p.get("index").and_then(|v| v.as_i64()).unwrap_or(0) as usize;
                let total = p.get("length").and_then(|v| v.as_i64()).unwrap_or(0).max(0) as usize;
                if total == 0 || current == 0 || current >= total {
                    json!({ "changed": false, "index": current as i64, "removed": 0 })
                } else {
                    json!({ "changed": true, "index": 0, "removed": current as i64 })
                }
            }
            "firstSoundMark" => {
                self.first_sound_awaiting = true;
                self.first_sound_issued_ms = p.get("atMs").and_then(|v| v.as_i64());
                json!({ "awaiting": true })
            }
            "firstSoundOnPlaying" => {
                let playing = p.get("playing").and_then(|v| v.as_bool()).unwrap_or(false);
                let now = p.get("nowMs").and_then(|v| v.as_i64()).unwrap_or(0);
                let mut delta: Option<i64> = None;
                if playing && self.first_sound_awaiting {
                    self.first_sound_awaiting = false;
                    if let Some(at) = self.first_sound_issued_ms {
                        delta = Some((now - at).max(0));
                    }
                }
                json!({ "deltaMs": delta, "awaiting": self.first_sound_awaiting })
            }
            "firstSoundReset" => {
                self.first_sound_awaiting = false;
                self.first_sound_issued_ms = None;
                json!({ "awaiting": false })
            }
            "firstSoundStatus" => {
                json!({ "awaiting": self.first_sound_awaiting })
            }
            "queueIndexAfterMove" => {
                let c = p.get("current").and_then(|v| v.as_i64()).unwrap_or(-1);
                let from = p.get("from").and_then(|v| v.as_i64()).unwrap_or(-1);
                let to = p.get("to").and_then(|v| v.as_i64()).unwrap_or(-1);
                json!({ "index": index_after_move(c, from, to) })
            }
            "queueIndexAfterRemove" => {
                let c = p.get("current").and_then(|v| v.as_i64()).unwrap_or(-1);
                let at = p.get("at").and_then(|v| v.as_i64()).unwrap_or(-1);
                let len = p.get("lengthBefore").and_then(|v| v.as_i64()).unwrap_or(0);
                json!({ "index": index_after_remove(c, at, len) })
            }
            "captureClear" => {
                let len = p.get("length").and_then(|v| v.as_i64()).unwrap_or(0);
                let index = p.get("index").and_then(|v| v.as_i64()).unwrap_or(0);
                if len <= 0 {
                    json!({ "valid": false })
                } else {
                    let safe = index.max(0).min(len - 1);
                    json!({ "valid": true, "index": safe, "length": len })
                }
            }
            "restoreClear" => {
                let snap_len = p.get("snapshotLength").and_then(|v| v.as_i64()).unwrap_or(0).max(0);
                let snap_index = p.get("snapshotIndex").and_then(|v| v.as_i64()).unwrap_or(0);
                let cur_len = p.get("currentLength").and_then(|v| v.as_i64()).unwrap_or(0);
                if snap_len == 0 {
                    json!({ "restored": false, "index": p.get("currentIndex").and_then(|v| v.as_i64()).unwrap_or(0), "message": "没有可恢复的播放队列" })
                } else if cur_len > 0 {
                    json!({ "restored": false, "index": p.get("currentIndex").and_then(|v| v.as_i64()).unwrap_or(0), "message": "队列已有内容，未撤销清空" })
                } else {
                    let safe = snap_index.max(0).min(snap_len - 1);
                    json!({ "restored": true, "index": safe, "message": format!("已恢复播放队列 | {} 首", snap_len) })
                }
            }
            "queueClearedNotice" => {
                let n = p.get("count").and_then(|v| v.as_i64()).unwrap_or(0).max(0);
                json!({ "text": format!("已清空播放队列 | {} 首", n) })
            }
            "queueRestoredNotice" => {
                let n = p.get("count").and_then(|v| v.as_i64()).unwrap_or(0).max(0);
                json!({ "text": format!("已恢复播放队列 | {} 首", n) })
            }
            "previewNext" => {
                let index = p.get("index").and_then(|v| v.as_i64()).unwrap_or(-1);
                let len = p.get("queueLength").and_then(|v| v.as_i64()).unwrap_or(0);
                let mode = p.get("mode").and_then(|v| v.as_i64()).unwrap_or(0);
                let redo = p.get("redoIndex").and_then(|v| v.as_i64());
                let auto = p.get("auto").and_then(|v| v.as_bool()).unwrap_or(true);
                preview_next(index, len, mode, redo, auto)
            }
            "trimNotice" => {
                let removed = p.get("removed").and_then(|v| v.as_i64()).unwrap_or(0).max(0);
                json!({ "text": format!("已清除 {} 首已播曲目", removed) })
            }
            "abStartAt" => {
                let pos = p.get("posMs").and_then(|v| v.as_i64()).unwrap_or(0);
                let dur = p.get("durationMs").and_then(|v| v.as_i64()).unwrap_or(0);
                json!({ "ms": ab_start_at(pos, dur) })
            }
            "abEndAt" => {
                let a = p.get("aMs").and_then(|v| v.as_i64()).unwrap_or(-1);
                let pos = p.get("posMs").and_then(|v| v.as_i64()).unwrap_or(0);
                let dur = p.get("durationMs").and_then(|v| v.as_i64()).unwrap_or(0);
                json!({ "ms": ab_end_at(a, pos, dur) })
            }
            "abLoopDue" => {
                let a = p.get("aMs").and_then(|v| v.as_i64());
                let b = p.get("bMs").and_then(|v| v.as_i64());
                let pos = p.get("posMs").and_then(|v| v.as_i64()).unwrap_or(0);
                let now = p.get("nowMs").and_then(|v| v.as_i64()).unwrap_or(0);
                let last = p.get("lastLoopMs").and_then(|v| v.as_i64()).unwrap_or(0);
                let guard = p.get("guardMs").and_then(|v| v.as_i64()).unwrap_or(350);
                json!({ "due": ab_loop_due(a, b, pos, now, last, guard) })
            }
            "abShouldClearOnSeek" => {
                let a = p.get("aMs").and_then(|v| v.as_i64());
                let b = p.get("bMs").and_then(|v| v.as_i64());
                let pos = p.get("posMs").and_then(|v| v.as_i64()).unwrap_or(0);
                json!({ "clear": ab_should_clear_on_seek(a, b, pos) })
            }
            "formatTime" => {
                let ms = p.get("ms").and_then(|v| v.as_i64()).unwrap_or(0);
                json!({ "text": format_ab_time(ms) })
            }
            "abSummary" => {
                let a = p.get("aMs").and_then(|v| v.as_i64());
                let b = p.get("bMs").and_then(|v| v.as_i64());
                json!({ "text": ab_summary(a, b) })
            }
            "normalizeVolume" => {
                let raw = p.get("volume").and_then(|v| v.as_f64());
                json!({ "volume": normalize_volume(raw) })
            }
            "volumeLabel" => {
                let raw = p.get("volume").and_then(|v| v.as_f64()).unwrap_or(1.0);
                let muted = p.get("muted").and_then(|v| v.as_bool()).unwrap_or(false);
                json!({ "text": volume_label(raw, muted) })
            }
            "volumeLevel" => {
                let raw = p.get("volume").and_then(|v| v.as_f64()).unwrap_or(1.0);
                let muted = p.get("muted").and_then(|v| v.as_bool()).unwrap_or(false);
                json!({ "level": volume_level(raw, muted) })
            }
            "isDefaultVolume" => {
                let raw = p.get("volume").and_then(|v| v.as_f64()).unwrap_or(1.0);
                let muted = p.get("muted").and_then(|v| v.as_bool()).unwrap_or(false);
                json!({ "isDefault": !muted && normalize_volume(Some(raw)) == 1.0 })
            }
            "setSpeed" => {
                let speed = p.get("speed").and_then(|v| v.as_f64()).unwrap_or(1.0);
                self.speed = speed.clamp(0.5, 3.0);
                Self::emit(effects, "set_speed", json!({"speed": self.speed}));
                json!({"ok": true, "speed": self.speed})
            }
            "abSetStart" => {
                let ms = p.get("ms").and_then(|v| v.as_i64()).unwrap_or(0).max(0);
                self.ab_start_ms = Some(ms);
                if let Some(end) = self.ab_end_ms {
                    if end <= ms {
                        self.ab_end_ms = None;
                    }
                }
                json!({"ok": true, "abStartMs": self.ab_start_ms, "abEndMs": self.ab_end_ms})
            }
            "abSetEnd" => {
                let ms = p.get("ms").and_then(|v| v.as_i64()).unwrap_or(0).max(0);
                if self.ab_start_ms.is_none() {
                    return json!({"ok": false, "error": "ab_start_missing"});
                }
                if ms <= self.ab_start_ms.unwrap() {
                    return json!({"ok": false, "error": "ab_end_not_after_start"});
                }
                self.ab_end_ms = Some(ms);
                json!({"ok": true, "abStartMs": self.ab_start_ms, "abEndMs": self.ab_end_ms})
            }
            "abClear" => {
                self.ab_start_ms = None;
                self.ab_end_ms = None;
                json!({"ok": true})
            }
            "abTick" => {
                let pos = p.get("positionMs").and_then(|v| v.as_i64()).unwrap_or(0);
                if let (Some(a), Some(b)) = (self.ab_start_ms, self.ab_end_ms) {
                    if pos >= b {
                        Self::emit(effects, "seek", json!({"positionMs": a}));
                        Self::emit(effects, "play", json!({}));
                        return json!({"ok": true, "looped": true, "seekToMs": a});
                    }
                }
                json!({"ok": true, "looped": false})
            }
            "seek" => {
                let ms = p.get("positionMs").and_then(|v| v.as_i64()).unwrap_or(0).max(0);
                if let (Some(a), Some(b)) = (self.ab_start_ms, self.ab_end_ms) {
                    if ms < a || ms >= b {
                        self.ab_start_ms = None;
                        self.ab_end_ms = None;
                    }
                }
                self.auto_source_attempted = false;
                Self::emit(effects, "seek", json!({"positionMs": ms}));
                json!({"ok": true, "positionMs": ms})
            }
            "setVolume" => {
                let v = p.get("volume").and_then(|v| v.as_f64()).unwrap_or(1.0);
                self.volume = v.clamp(0.0, 1.0);
                self.muted = false;
                Self::emit(effects, "set_volume", json!({"volume": self.volume, "muted": self.muted}));
                json!({"ok": true, "volume": self.volume, "muted": self.muted})
            }
            "setMuted" | "toggleMuted" => {
                let next = if action == "toggleMuted" {
                    !self.muted
                } else {
                    p.get("muted").and_then(|v| v.as_bool()).unwrap_or(false)
                };
                self.muted = next;
                Self::emit(effects, "set_volume", json!({"volume": self.volume, "muted": self.muted}));
                json!({"ok": true, "muted": self.muted})
            }
            "play" | "resume" => {
                if self.current().is_none() {
                    return json!({"ok": false, "error": "empty_queue"});
                }
                self.status = "playing".into();
                self.error = None;
                Self::emit(effects, "play", json!({}));
                json!({"ok": true, "status": self.status})
            }
            "pause" => {
                self.status = "paused".into();
                Self::emit(effects, "pause", json!({}));
                json!({"ok": true, "status": self.status})
            }
            "toggle" => {
                if self.current().is_none() {
                    return json!({"ok": false, "error": "empty_queue"});
                }
                if self.status == "playing" {
                    self.status = "paused".into();
                    Self::emit(effects, "pause", json!({}));
                } else {
                    self.status = "playing".into();
                    Self::emit(effects, "play", json!({}));
                }
                json!({"ok": true, "status": self.status})
            }
            "hardPause" => {
                self.status = "paused".into();
                Self::emit(effects, "hard_pause", json!({}));
                json!({"ok": true, "status": self.status})
            }
            "loadSucceeded" => {
                let br = p.get("qualityBr").and_then(|v| v.as_i64());
                if let Some(br) = br {
                    self.quality_br = br;
                }
                self.status = "playing".into();
                self.error = None;
                self.played_count += 1;
                let cur_info = self.current().map(|cur| {
                    let id = cur
                        .get("id")
                        .map(|v| v.to_string().trim_matches('"').to_string())
                        .unwrap_or_default();
                    format!("{}|{}", song_source_id(cur), id)
                });
                let cur_source = self.current().map(song_source_id);
                if let Some(key) = cur_info {
                    if self.history.last() != Some(&key) {
                        self.history.insert(0, key);
                        self.history.truncate(200);
                    }
                }
                if let Some(src) = cur_source {
                    self.current_source_id = Some(src);
                }
                // 预加载下一首，供 Dart 音频桥接提前装载。
                if !self.queue.is_empty() {
                    let next = self.next_index(false, false);
                    if next != self.index as usize {
                        self.preload_index = Some(next as i64);
                        let song = self.queue.get(next).cloned().unwrap_or(Value::Null);
                        Self::emit(
                            effects,
                            "preload_track",
                            json!({"index": next, "song": song, "crossfade": self.crossfade_enabled}),
                        );
                    } else {
                        self.preload_index = None;
                    }
                }
                Self::emit(effects, "start_fade_in", json!({"gain": self.fade_gain}));
                json!({"ok": true, "preloadIndex": self.preload_index})
            }
            "trackCompleted" => {
                if p.get("intercepted").and_then(|v| v.as_bool()).unwrap_or(false) {
                    return json!({"ok": true, "intercepted": true});
                }
                if let (Some(a), Some(b)) = (self.ab_start_ms, self.ab_end_ms) {
                    if b > a {
                        Self::emit(effects, "seek", json!({"positionMs": a}));
                        Self::emit(effects, "play", json!({}));
                        return json!({"ok": true, "abLoop": true, "seekToMs": a});
                    }
                }
                if self.mode == "loopOne" {
                    Self::emit(effects, "seek", json!({"positionMs": 0}));
                    Self::emit(effects, "play", json!({}));
                    return json!({"ok": true, "loopOne": true});
                }
                let auto = p.get("auto").and_then(|v| v.as_bool()).unwrap_or(true);
                let from = self.index.max(0) as usize;
                let next = self.next_index(auto, true);
                if next == from && auto {
                    self.status = "paused".into();
                    Self::emit(effects, "pause", json!({"endOfQueue": true}));
                    return json!({"ok": true, "endOfQueue": true});
                }
                if next != from {
                    self.index = next as i64;
                    if self.mode == "shuffle" {
                        self.record_shuffle(from, next);
                    }
                    self.status = "loading".into();
                    let cur = self.current().cloned().unwrap_or(Value::Null);
                    Self::emit(effects, "stop_audio", json!({}));
                    Self::emit(
                        effects,
                        "load_track",
                        json!({"song": cur, "qualityBr": self.quality_br, "speed": self.speed}),
                    );
                }
                json!({"ok": true, "index": self.index})
            }
            "playbackError" => {
                let kind = p.get("kind").and_then(|v| v.as_str()).unwrap_or("unknown");
                let message = p.get("message").and_then(|v| v.as_str()).unwrap_or("");
                let auto_source = p.get("autoSourceEnabled").and_then(|v| v.as_bool()).unwrap_or(true);
                match kind {
                    "business_rejected" | "no_playable_url" if auto_source && !self.auto_source_attempted => {
                        self.auto_source_attempted = true;
                        self.cross_source_active = true;
                        self.status = "loading".into();
                        let song = self.current().cloned().unwrap_or(Value::Null);
                        Self::emit(effects, "auto_switch_source", json!({"song": song, "reason": kind}));
                        json!({"ok": true, "action": "auto_switch_source"})
                    }
                    "load_failed" => {
                        // 音质逐档静默降级：320 -> 192 -> 128 -> 96。
                        let order = [320000i64, 192000, 128000, 96000];
                        let pos = order.iter().position(|x| *x == self.quality_br).unwrap_or(0);
                        if pos + 1 < order.len() {
                            self.quality_br = order[pos + 1];
                            self.status = "loading".into();
                            let song = self.current().cloned().unwrap_or(Value::Null);
                            Self::emit(
                                effects,
                                "load_track",
                                json!({"song": song, "qualityBr": self.quality_br, "speed": self.speed}),
                            );
                            json!({"ok": true, "action": "downgrade_quality", "qualityBr": self.quality_br})
                        } else {
                            self.status = "error".into();
                            self.error = Some(format!("播放失败：{}", message));
                            json!({"ok": true, "action": "error"})
                        }
                    }
                    _ => {
                        self.status = "error".into();
                        self.error = Some(if message.is_empty() {
                            "播放失败".into()
                        } else {
                            format!("播放失败：{}", message)
                        });
                        json!({"ok": true, "action": "error"})
                    }
                }
            }
            "clearQueue" => {
                self.queue.clear();
                self.index = -1;
                self.status = "idle".into();
                self.error = None;
                self.preload_index = None;
                self.history.clear();
                self.ab_start_ms = None;
                self.ab_end_ms = None;
                self.forced_next_key = None;
                Self::emit(effects, "stop_audio", json!({}));
                json!({"ok": true})
            }
            "removeFromQueue" => {
                let idx = p.get("index").and_then(|v| v.as_i64()).unwrap_or(-1);
                if idx < 0 || idx as usize >= self.queue.len() {
                    return json!({"ok": false, "error": "index_out_of_range"});
                }
                let removing_current = idx == self.index;
                self.queue.remove(idx as usize);
                self.preload_index = None;
                if self.queue.is_empty() {
                    self.index = -1;
                    self.status = "idle".into();
                    Self::emit(effects, "stop_audio", json!({}));
                } else if removing_current {
                    let next = (idx as usize).min(self.queue.len() - 1);
                    self.index = next as i64;
                    self.status = "loading".into();
                    let cur = self.current().cloned().unwrap_or(Value::Null);
                    Self::emit(effects, "stop_audio", json!({}));
                    Self::emit(
                        effects,
                        "load_track",
                        json!({"song": cur, "qualityBr": self.quality_br, "speed": self.speed}),
                    );
                } else if idx < self.index {
                    self.index -= 1;
                }
                json!({"ok": true, "index": self.index})
            }
            "addToQueue" => {
                let songs = p.get("songs").and_then(|v| v.as_array()).cloned().unwrap_or_default();
                let mut added = 0usize;
                let was_empty = self.queue.is_empty();
                for s in songs {
                    let k = song_key(&s);
                    if !self.queue.iter().any(|q| song_key(q) == k) {
                        self.queue.push(s);
                        added += 1;
                    }
                }
                if was_empty && !self.queue.is_empty() {
                    self.index = 0;
                    self.status = "loading".into();
                    let cur = self.current().cloned().unwrap_or(Value::Null);
                    Self::emit(
                        effects,
                        "load_track",
                        json!({"song": cur, "qualityBr": self.quality_br, "speed": self.speed}),
                    );
                }
                json!({"ok": true, "added": added})
            }
            "playNext" => {
                let songs = p.get("songs").and_then(|v| v.as_array()).cloned().unwrap_or_default();
                if songs.is_empty() {
                    return json!({"ok": false});
                }
                let cur_key = self.current().map(song_key);
                if cur_key.is_some() && songs.iter().all(|s| Some(song_key(s)) == cur_key) {
                    return json!({"ok": false, "reason": "only_current"});
                }
                let first = songs[0].clone();
                let key = song_key(&first);
                self.queue.retain(|s| song_key(s) != key);
                let pos = (self.index.max(-1) + 1) as usize;
                let pos = pos.min(self.queue.len());
                self.queue.insert(pos, first);
                self.forced_next_key = Some(key);
                if self.index >= pos as i64 {
                    self.index += 1;
                }
                self.preload_index = None;
                json!({"ok": true, "forcedNextIndex": pos})
            }
            "setCrossfade" => {
                self.crossfade_enabled = p.get("enabled").and_then(|v| v.as_bool()).unwrap_or(true);
                json!({"ok": true, "crossfadeEnabled": self.crossfade_enabled})
            }
            "setFadeSettings" => {
                if let Some(v) = p.get("fadeInOut").and_then(|v| v.as_bool()) {
                    self.fade_in_out = v;
                }
                if let Some(v) = p.get("smartFade").and_then(|v| v.as_bool()) {
                    self.smart_fade = v;
                }
                json!({"ok": true, "fadeInOut": self.fade_in_out, "smartFade": self.smart_fade})
            }
            "setQualitySetting" => {
                let br = p.get("qualityBr").and_then(|v| v.as_i64()).unwrap_or(320000);
                self.quality_br = br;
                json!({"ok": true, "qualityBr": self.quality_br})
            }
            "returnFromCrossSource" => {
                self.cross_source_active = false;
                self.auto_source_attempted = true;
                json!({"ok": true})
            }
            "fadeProgress" => {
                let elapsed = p.get("elapsedMs").and_then(|v| v.as_i64()).unwrap_or(0);
                let duration = p.get("durationMs").and_then(|v| v.as_i64()).unwrap_or(0);
                let value = if duration <= 0 { 1.0 } else if elapsed <= 0 { 0.0 } else if elapsed >= duration { 1.0 } else { elapsed as f64 / duration as f64 };
                json!({ "progress": value })
            }
            "fadeTickMs" => {
                let elapsed = p.get("elapsedMs").and_then(|v| v.as_i64()).unwrap_or(0);
                let duration = p.get("durationMs").and_then(|v| v.as_i64()).unwrap_or(0);
                let frame = p.get("frameMs").and_then(|v| v.as_i64()).unwrap_or(16).max(1);
                let tick = if duration <= 0 || elapsed >= duration { 0 } else {
                    let remain = duration - elapsed.max(0);
                    remain.min(frame)
                };
                json!({ "tickMs": tick })
            }
            "fadeGain" => {
                let unit = |v: f64, fallback: f64| if v.is_nan() { fallback } else { v.clamp(0.0, 1.0) };
                let f = unit(p.get("from").and_then(|v| v.as_f64()).unwrap_or(0.0), 0.0);
                let t = unit(p.get("to").and_then(|v| v.as_f64()).unwrap_or(0.0), 0.0);
                let pr = unit(p.get("progress").and_then(|v| v.as_f64()).unwrap_or(0.0), 0.0);
                let curve = p.get("curve").and_then(|v| v.as_str()).unwrap_or("equalPower");
                let shaped = if curve == "linear" { pr } else { pr * pr * (3.0 - 2.0 * pr) };
                let gain = if curve == "equalPower" {
                    (f * f * (1.0 - shaped) + t * t * shaped).sqrt()
                } else {
                    f + (t - f) * shaped
                };
                json!({ "gain": gain })
            }
            "crossfadeGains" => {
                let unit = |v: f64| if v.is_nan() { 0.0 } else { v.clamp(0.0, 1.0) };
                let pr = unit(p.get("progress").and_then(|v| v.as_f64()).unwrap_or(0.0));
                let (outgoing, incoming) = if pr <= 0.0 { (1.0, 0.0) } else if pr >= 1.0 { (0.0, 1.0) } else {
                    let angle = pr * std::f64::consts::PI / 2.0;
                    (unit(angle.cos()), unit(angle.sin()))
                };
                json!({ "outgoing": outgoing, "incoming": incoming })
            }
            "gateCompleted" => {
                let loading = p.get("loading").and_then(|v| v.as_bool()).unwrap_or(false);
                let handoff = p.get("handoffBusy").and_then(|v| v.as_bool()).unwrap_or(false);
                let elapsed = p.get("elapsedMs").and_then(|v| v.as_i64()).unwrap_or(0);
                let pos = p.get("positionMs").and_then(|v| v.as_i64()).unwrap_or(0);
                let dur = p.get("durationMs").and_then(|v| v.as_i64()).unwrap_or(0);
                let slack = p.get("slackMs").and_then(|v| v.as_i64()).unwrap_or(600);
                let min_elapsed = p.get("minElapsedMs").and_then(|v| v.as_i64()).unwrap_or(400);
                let verdict = if loading { "loading" }
                    else if handoff { "handoffBusy" }
                    else if elapsed < min_elapsed { "tooEarly" }
                    else if dur > 0 && pos > 0 && pos < dur - slack { "notAtEnd" }
                    else { "accept" };
                json!({ "verdict": verdict })
            }
            "queueAppendNotice" => {
                let added = p.get("added").and_then(|v| v.as_i64()).unwrap_or(0);
                let skipped = p.get("skipped").and_then(|v| v.as_i64()).unwrap_or(0);
                let started = p.get("started").and_then(|v| v.as_bool()).unwrap_or(false);
                let text = if added <= 0 {
                    "已在播放队列中".to_string()
                } else {
                    let count = if added == 1 { String::new() } else { format!(" | {} 首", added) };
                    let skip = if skipped > 0 { format!("，{} 首已在队列中", skipped) } else { String::new() };
                    if started { format!("已加入播放队列并开始播放{}{}", count, skip) }
                    else { format!("已添加到播放队列{}{}", count, skip) }
                };
                json!({ "text": text })
            }
            "shuffleRecord" => {
                let max_depth = p.get("maxDepth").and_then(|v| v.as_i64()).unwrap_or(64).max(2) as usize;
                let mut entries: Vec<i64> = p.get("entries").and_then(|v| v.as_array()).map(|a| a.iter().filter_map(|x| x.as_i64()).collect()).unwrap_or_default();
                let mut cursor = p.get("cursor").and_then(|v| v.as_i64()).unwrap_or(-1);
                let index = p.get("index").and_then(|v| v.as_i64()).unwrap_or(-1);
                if index >= 0 {
                    let at = if cursor >= 0 && (cursor as usize) < entries.len() { Some(entries[cursor as usize]) } else { None };
                    if at != Some(index) {
                        if cursor >= 0 && cursor < entries.len() as i64 - 1 {
                            entries.truncate((cursor + 1) as usize);
                        }
                        entries.push(index);
                        while entries.len() > max_depth { entries.remove(0); }
                        cursor = entries.len() as i64 - 1;
                    }
                }
                json!({ "entries": entries, "cursor": cursor })
            }
            "shuffleBack" => {
                let entries: Vec<i64> = p.get("entries").and_then(|v| v.as_array()).map(|a| a.iter().filter_map(|x| x.as_i64()).collect()).unwrap_or_default();
                let cursor = p.get("cursor").and_then(|v| v.as_i64()).unwrap_or(-1);
                if cursor > 0 && cursor <= entries.len() as i64 {
                    let c = cursor - 1;
                    json!({ "entries": entries, "cursor": c, "value": entries.get(c as usize) })
                } else {
                    json!({ "entries": entries, "cursor": cursor, "value": Value::Null })
                }
            }
            "shuffleForward" => {
                let entries: Vec<i64> = p.get("entries").and_then(|v| v.as_array()).map(|a| a.iter().filter_map(|x| x.as_i64()).collect()).unwrap_or_default();
                let cursor = p.get("cursor").and_then(|v| v.as_i64()).unwrap_or(-1);
                if cursor >= 0 && cursor < entries.len() as i64 - 1 {
                    let c = cursor + 1;
                    json!({ "entries": entries, "cursor": c, "value": entries.get(c as usize) })
                } else {
                    json!({ "entries": entries, "cursor": cursor, "value": Value::Null })
                }
            }
            "shuffleReset" => {
                let seed = p.get("seed").and_then(|v| v.as_i64());
                match seed {
                    Some(s) if s >= 0 => json!({ "entries": [s], "cursor": 0 }),
                    _ => json!({ "entries": [], "cursor": -1 }),
                }
            }
            "lyricPosRaw" | "lyricPosSeek" => {
                let pos = p.get("positionMs").and_then(|v| v.as_i64()).unwrap_or(0).max(0);
                let fresh = action == "lyricPosRaw";
                json!({ "anchorMs": pos, "lastRawMs": pos, "hasFreshAnchor": fresh })
            }
            "lyricPosCanExtrapolate" => {
                let playing = p.get("playing").and_then(|v| v.as_bool()).unwrap_or(false);
                let ready = p.get("state").and_then(|v| v.as_str()) == Some("ready");
                json!({ "ok": true, "canExtrapolate": playing && ready })
            }
            "lyricPosOnState" => {
                let was_can = p.get("wasPlaying").and_then(|v| v.as_bool()).unwrap_or(false)
                    && p.get("previousState").and_then(|v| v.as_str()) == Some("ready");
                let now_can = p.get("playing").and_then(|v| v.as_bool()).unwrap_or(false)
                    && p.get("state").and_then(|v| v.as_str()) == Some("ready");
                let last_raw = p.get("lastRawMs").and_then(|v| v.as_i64()).unwrap_or(0).max(0);
                let has = p.get("hasFreshAnchor").and_then(|v| v.as_bool()).unwrap_or(false);
                if !now_can || !was_can {
                    json!({ "anchorMs": last_raw, "hasFreshAnchor": false, "canContinue": false })
                } else {
                    json!({ "anchorMs": p.get("anchorMs").and_then(|v| v.as_i64()).unwrap_or(last_raw), "hasFreshAnchor": has, "canContinue": has })
                }
            }
            "lyricPosEstimate" => {
                let last_raw = p.get("lastRawMs").and_then(|v| v.as_i64()).unwrap_or(0).max(0);
                let has = p.get("hasFreshAnchor").and_then(|v| v.as_bool()).unwrap_or(false);
                let mut ms = last_raw;
                if has {
                    let anchor = p.get("anchorMs").and_then(|v| v.as_i64()).unwrap_or(0).max(0);
                    let mut elapsed = p.get("elapsedMs").and_then(|v| v.as_i64()).unwrap_or(0).max(0).min(400);
                    let rate_raw = p.get("rate").and_then(|v| v.as_f64()).unwrap_or(1.0);
                    let rate = if !rate_raw.is_finite() || rate_raw <= 0.0 { 1.0 } else { rate_raw };
                    elapsed = (elapsed as f64 * rate).round() as i64;
                    ms = (anchor + elapsed).max(0);
                    if let Some(dur) = p.get("durationMs").and_then(|v| v.as_i64()) {
                        if dur > 0 && ms > dur { ms = dur; }
                    }
                }
                json!({ "positionMs": ms })
            }
            _ => json!({"ok": false, "error": format!("unknown playback action: {}", action)}),
        }
    }
}

/// 倍速归一化：非法值回到 1.0，范围 0.5..=2.0，保留两位小数。
pub fn normalize_speed(raw: Option<f64>) -> f64 {
    match raw {
        Some(v) if v.is_finite() && v > 0.0 => {
            let c = v.clamp(0.5, 2.0);
            (c * 100.0).round() / 100.0
        }
        _ => 1.0,
    }
}

/// 倍速徽标：至少一位小数，第二位为 0 时去掉。
pub fn speed_label(raw: Option<f64>) -> String {
    let s = normalize_speed(raw);
    let mut t = format!("{:.2}", s);
    if t.ends_with('0') {
        t.pop();
    }
    format!("{}x", t)
}

const AB_MIN_GAP_MS: i64 = 1000;

pub fn ab_start_at(pos_ms: i64, duration_ms: i64) -> Option<i64> {
    if duration_ms < AB_MIN_GAP_MS {
        return None;
    }
    let p = pos_ms.clamp(0, duration_ms);
    Some(p.min(duration_ms - AB_MIN_GAP_MS))
}

pub fn ab_end_at(a_ms: i64, pos_ms: i64, duration_ms: i64) -> Option<i64> {
    if a_ms < 0 || duration_ms <= 0 {
        return None;
    }
    let p = pos_ms.clamp(0, duration_ms);
    if p - a_ms < AB_MIN_GAP_MS {
        return None;
    }
    Some(p)
}

pub fn ab_loop_due(
    a_ms: Option<i64>,
    b_ms: Option<i64>,
    pos_ms: i64,
    now_ms: i64,
    last_loop_ms: i64,
    guard_ms: i64,
) -> bool {
    let (Some(_), Some(b)) = (a_ms, b_ms) else {
        return false;
    };
    if pos_ms < b {
        return false;
    }
    now_ms - last_loop_ms >= guard_ms
}

pub fn ab_should_clear_on_seek(a_ms: Option<i64>, b_ms: Option<i64>, pos_ms: i64) -> bool {
    let (Some(a), Some(b)) = (a_ms, b_ms) else {
        return false;
    };
    pos_ms < a || pos_ms >= b
}

pub fn format_ab_time(ms: i64) -> String {
    let total = if ms < 0 { 0 } else { ms / 1000 };
    let h = total / 3600;
    let m = (total % 3600) / 60;
    let s = total % 60;
    if h > 0 {
        format!("{}:{:02}:{:02}", h, m, s)
    } else {
        format!("{}:{:02}", m, s)
    }
}

pub fn ab_summary(a_ms: Option<i64>, b_ms: Option<i64>) -> String {
    let Some(a) = a_ms else {
        return "未设置片段".into();
    };
    let Some(b) = b_ms else {
        return format!("A {} | 等待设置 B 点", format_ab_time(a));
    };
    let sec = (b - a) as f64 / 1000.0;
    format!(
        "A {} → B {} | {:.1} 秒",
        format_ab_time(a),
        format_ab_time(b),
        sec
    )
}

pub fn normalize_volume(raw: Option<f64>) -> f64 {
    match raw {
        Some(v) if v.is_finite() => {
            let c = v.clamp(0.0, 1.0);
            (c * 20.0).round() / 20.0
        }
        _ => 1.0,
    }
}

pub fn volume_level(raw: f64, muted: bool) -> &'static str {
    let v = normalize_volume(Some(raw));
    if muted || v <= 0.0 {
        return "muted";
    }
    let pct = (v * 100.0).round() as i64;
    if pct <= 33 {
        "low"
    } else if pct <= 66 {
        "medium"
    } else {
        "high"
    }
}

pub fn volume_label(raw: f64, muted: bool) -> String {
    if muted {
        "已静音".into()
    } else {
        format!("{}%", (normalize_volume(Some(raw)) * 100.0).round() as i64)
    }
}

/// 下一首预告：mode 0 顺序 / 1 单曲循环 / 2 随机；redo 为随机模式上一首撤销分支。
pub fn preview_next(index: i64, len: i64, mode: i64, redo: Option<i64>, auto: bool) -> Value {
    let none = json!({"kind": "none", "index": -1});
    if len <= 0 || index < 0 || index >= len {
        return none;
    }
    if len == 1 {
        return if mode == 1 {
            json!({"kind": "repeatCurrent", "index": index})
        } else {
            none
        };
    }
    match mode {
        1 => json!({"kind": "repeatCurrent", "index": index}),
        2 => match redo {
            Some(r) if r >= 0 && r < len && r != index => {
                json!({"kind": "track", "index": r})
            }
            _ => json!({"kind": "unknown", "index": -1}),
        },
        _ => {
            let next = index + 1;
            if next < len {
                json!({"kind": "track", "index": next})
            } else if auto {
                json!({"kind": "endOfQueue", "index": -1})
            } else {
                json!({"kind": "track", "index": 0})
            }
        }
    }
}

/// 队列重排后当前曲新下标（to 为已移除后的插入位）。
pub fn index_after_move(current: i64, from: i64, to: i64) -> i64 {
    if current < 0 || from < 0 || to < 0 || from == to {
        return current;
    }
    if current == from {
        return to;
    }
    let mut c = if current > from { current - 1 } else { current };
    if c >= to {
        c += 1;
    }
    c
}

/// 队列移除后当前曲新下标；删空返回 -1。
pub fn index_after_remove(current: i64, at: i64, length_before: i64) -> i64 {
    if length_before <= 0 {
        return -1;
    }
    if at < 0 || at >= length_before {
        return current;
    }
    let after = length_before - 1;
    if after <= 0 {
        return -1;
    }
    if current < 0 {
        return 0;
    }
    let mut c = if at < current { current - 1 } else { current };
    if c > after - 1 {
        c = after - 1;
    }
    if c < 0 {
        c = 0;
    }
    c
}

#[cfg(test)]
mod tests {
    use super::*;

    fn song(id: &str) -> Value {
        json!({"id": id, "name": format!("Song {}", id), "sourceId": "ncm"})
    }

    fn cmd(state: &mut PlaybackState, action: &str, p: Value) -> (Value, Vec<Effect>) {
        let mut fx = Vec::new();
        let v = state.apply_command(action, &p, &mut fx);
        (v, fx)
    }

    #[test]
    fn queue_modes_and_shuffle_history_are_rust_owned() {
        let mut s = PlaybackState::default();
        cmd(&mut s, "setQueue", json!({"songs": [song("1"), song("2"), song("3")], "start": 0}));
        assert_eq!(s.index, 0);
        cmd(&mut s, "setMode", json!({"mode": "loopOne"}));
        cmd(&mut s, "next", json!({}));
        assert_eq!(s.index, 0);
        cmd(&mut s, "setMode", json!({"mode": "sequence"}));
        cmd(&mut s, "next", json!({}));
        assert_eq!(s.index, 1);
        cmd(&mut s, "setMode", json!({"mode": "shuffle"}));
        cmd(&mut s, "next", json!({"consumeHistory": false}));
        assert_ne!(s.index, 1);
        let picked = s.index;
        cmd(&mut s, "previous", json!({}));
        assert_eq!(s.index, 1);
        cmd(&mut s, "next", json!({"consumeHistory": true}));
        assert_eq!(s.index, picked);
    }

    #[test]
    fn first_sound_probe_once_and_clock_rollback() {
        let mut s = PlaybackState::default();
        let (m, _) = cmd(&mut s, "firstSoundMark", json!({"atMs": 1000}));
        assert_eq!(m["awaiting"], true);
        let (p, _) = cmd(&mut s, "firstSoundOnPlaying", json!({"playing": false, "nowMs": 1200}));
        assert_eq!(p["deltaMs"], Value::Null);
        assert_eq!(p["awaiting"], true);
        let (p, _) = cmd(&mut s, "firstSoundOnPlaying", json!({"playing": true, "nowMs": 900}));
        assert_eq!(p["deltaMs"], 0);
        assert_eq!(p["awaiting"], false);
        let (p, _) = cmd(&mut s, "firstSoundOnPlaying", json!({"playing": true, "nowMs": 2000}));
        assert_eq!(p["deltaMs"], Value::Null);
        cmd(&mut s, "firstSoundMark", json!({"atMs": 3000}));
        cmd(&mut s, "firstSoundReset", json!({}));
        let (p, _) = cmd(&mut s, "firstSoundOnPlaying", json!({"playing": true, "nowMs": 3500}));
        assert_eq!(p["deltaMs"], Value::Null);
        let (st, _) = cmd(&mut s, "firstSoundOnPlaying", json!({"playing": true, "nowMs": 3600}));
        assert_eq!(st["awaiting"], false);
    }

    #[test]
    fn queue_index_after_move_and_remove() {
        assert_eq!(index_after_move(2, 0, 3), 1);
        assert_eq!(index_after_move(0, 2, 0), 1);
        assert_eq!(index_after_move(1, 1, 3), 3);
        assert_eq!(index_after_move(1, 1, 1), 1);
        assert_eq!(index_after_move(1, 0, 3), 0);
        assert_eq!(index_after_move(1, 2, 0), 2);
        assert_eq!(index_after_remove(2, 0, 4), 1);
        assert_eq!(index_after_remove(2, 2, 4), 2);
        assert_eq!(index_after_remove(3, 3, 4), 2);
        assert_eq!(index_after_remove(0, 0, 1), -1);
        assert_eq!(index_after_remove(-1, 1, 2), 0);
        assert_eq!(index_after_remove(2, 9, 4), 2);
    }

    #[test]
    fn queue_clear_capture_restore_and_notices() {
        let mut s = PlaybackState::default();
        let (capture, _) = cmd(&mut s, "captureClear", json!({"length": 3, "index": 9}));
        assert_eq!(capture["valid"], true);
        assert_eq!(capture["index"], 2);
        let (empty, _) = cmd(&mut s, "captureClear", json!({"length": 0, "index": 0}));
        assert_eq!(empty["valid"], false);
        let (blocked, _) = cmd(&mut s, "restoreClear", json!({"snapshotLength": 3, "snapshotIndex": 5, "currentLength": 1, "currentIndex": 0}));
        assert_eq!(blocked["restored"], false);
        assert_eq!(blocked["message"], "队列已有内容，未撤销清空");
        let (restored, _) = cmd(&mut s, "restoreClear", json!({"snapshotLength": 3, "snapshotIndex": 5, "currentLength": 0, "currentIndex": -1}));
        assert_eq!(restored["restored"], true);
        assert_eq!(restored["index"], 2);
        assert_eq!(restored["message"], "已恢复播放队列 | 3 首");
        let (none, _) = cmd(&mut s, "restoreClear", json!({"snapshotLength": 0, "currentLength": 0}));
        assert_eq!(none["message"], "没有可恢复的播放队列");
        let (cleared, _) = cmd(&mut s, "queueClearedNotice", json!({"count": -1}));
        assert_eq!(cleared["text"], "已清空播放队列 | 0 首");
        let (restored_n, _) = cmd(&mut s, "queueRestoredNotice", json!({"count": 2}));
        assert_eq!(restored_n["text"], "已恢复播放队列 | 2 首");
    }

    #[test]
    fn shuffle_history_and_lyric_position_and_queue_notice() {
        let mut s = PlaybackState::default();
        let mut fx = Vec::new();
        let r = s.apply_command("shuffleRecord", &json!({"entries": [], "cursor": -1, "maxDepth": 64, "index": 2}), &mut fx);
        assert_eq!(r["entries"], json!([2]));
        let r = s.apply_command("shuffleRecord", &json!({"entries": [2], "cursor": 0, "maxDepth": 2, "index": 5}), &mut fx);
        assert_eq!(r["entries"], json!([2, 5]));
        let r = s.apply_command("shuffleRecord", &json!({"entries": [2, 5], "cursor": 1, "maxDepth": 2, "index": 7}), &mut fx);
        assert_eq!(r["entries"], json!([5, 7]));
        let r = s.apply_command("shuffleBack", &json!({"entries": [2, 5], "cursor": 1}), &mut fx);
        assert_eq!(r["value"], 2);
        let r = s.apply_command("shuffleForward", &json!({"entries": [2, 5], "cursor": 0}), &mut fx);
        assert_eq!(r["value"], 5);
        assert!(s.apply_command("shuffleForward", &json!({"entries": [2, 5], "cursor": 1}), &mut fx)["value"].is_null());
        let r = s.apply_command("lyricPosRaw", &json!({"positionMs": 1000}), &mut fx);
        assert_eq!(r["anchorMs"], 1000);
        let r = s.apply_command("lyricPosEstimate", &json!({"anchorMs": 1000, "lastRawMs": 1000, "hasFreshAnchor": true, "elapsedMs": 900, "rate": 1.0, "durationMs": 5000}), &mut fx);
        assert_eq!(r["positionMs"], 1400);
        let r = s.apply_command("lyricPosOnState", &json!({"wasPlaying": true, "previousState": "ready", "playing": true, "state": "buffering", "anchorMs": 1000, "lastRawMs": 1000, "hasFreshAnchor": true}), &mut fx);
        assert_eq!(r["hasFreshAnchor"], false);
        assert_eq!(r["canContinue"], false);
        assert_eq!(s.apply_command("queueAppendNotice", &json!({"added": 0}), &mut fx)["text"], "已在播放队列中");
        assert_eq!(s.apply_command("queueAppendNotice", &json!({"added": 2, "skipped": 1, "started": true}), &mut fx)["text"], "已加入播放队列并开始播放 | 2 首，1 首已在队列中");
    }

    #[test]
    fn next_preview_modes_and_boundaries() {
        assert_eq!(preview_next(0, 0, 0, None, true)["kind"], "none");
        assert_eq!(preview_next(0, 1, 1, None, true)["kind"], "repeatCurrent");
        assert_eq!(preview_next(0, 1, 0, None, true)["kind"], "none");
        let seq = preview_next(1, 3, 0, None, true);
        assert_eq!(seq["kind"], "track");
        assert_eq!(seq["index"], 2);
        assert_eq!(preview_next(2, 3, 0, None, true)["kind"], "endOfQueue");
        let manual = preview_next(2, 3, 0, None, false);
        assert_eq!(manual["kind"], "track");
        assert_eq!(manual["index"], 0);
        assert_eq!(preview_next(1, 3, 2, None, true)["kind"], "unknown");
        let redo = preview_next(1, 3, 2, Some(0), true);
        assert_eq!(redo["kind"], "track");
        assert_eq!(redo["index"], 0);
        assert_eq!(preview_next(1, 3, 2, Some(1), true)["kind"], "unknown");
        assert_eq!(preview_next(2, 3, 1, None, true)["kind"], "repeatCurrent");
    }

    #[test]
    fn ab_repeat_volume_rules() {
        assert_eq!(ab_start_at(500, 800), None);
        assert_eq!(ab_start_at(5000, 10000), Some(5000));
        assert_eq!(ab_start_at(9900, 10000), Some(9000));
        assert_eq!(ab_end_at(1000, 1500, 10000), None);
        assert_eq!(ab_end_at(1000, 2000, 10000), Some(2000));
        assert!(!ab_loop_due(None, Some(2), 3, 500, 0, 350));
        assert!(!ab_loop_due(Some(1), Some(2), 1, 500, 0, 350));
        assert!(ab_loop_due(Some(1), Some(2), 2, 500, 0, 350));
        assert!(!ab_loop_due(Some(1), Some(2), 2, 100, 0, 350));
        assert!(!ab_should_clear_on_seek(None, Some(2), 9));
        assert!(ab_should_clear_on_seek(Some(1), Some(2), 2));
        assert!(!ab_should_clear_on_seek(Some(1), Some(2), 1));
        assert_eq!(format_ab_time(-5), "0:00");
        assert_eq!(format_ab_time(3723000), "1:02:03");
        assert_eq!(ab_summary(None, None), "未设置片段");
        assert_eq!(ab_summary(Some(12000), None), "A 0:12 | 等待设置 B 点");
        assert_eq!(ab_summary(Some(12000), Some(25000)), "A 0:12 → B 0:25 | 13.0 秒");
        assert_eq!(normalize_volume(None), 1.0);
        assert_eq!(normalize_volume(Some(0.33)), 0.35);
        assert_eq!(normalize_volume(Some(9.0)), 1.0);
        assert_eq!(volume_level(0.0, false), "muted");
        assert_eq!(volume_level(0.3, false), "low");
        assert_eq!(volume_level(0.5, false), "medium");
        assert_eq!(volume_level(0.9, false), "high");
        assert_eq!(volume_label(0.5, true), "已静音");
        assert_eq!(volume_label(0.5, false), "50%");
    }

    #[test]
    fn speed_normalization_label_and_trim_rules() {
        assert_eq!(normalize_speed(None), 1.0);
        assert_eq!(normalize_speed(Some(f64::NAN)), 1.0);
        assert_eq!(normalize_speed(Some(-1.0)), 1.0);
        assert_eq!(normalize_speed(Some(9.0)), 2.0);
        assert_eq!(normalize_speed(Some(1.234)), 1.23);
        assert_eq!(normalize_speed(Some(0.333)), 0.5);
        assert_eq!(speed_label(Some(0.5)), "0.5x");
        assert_eq!(speed_label(Some(1.0)), "1.0x");
        assert_eq!(speed_label(Some(1.25)), "1.25x");
        assert_eq!(speed_label(Some(2.0)), "2.0x");
        let mut s = PlaybackState::default();
        let (v, _) = cmd(&mut s, "trimPlayed", json!({"index": 2, "length": 5}));
        assert_eq!(v["changed"], true);
        assert_eq!(v["removed"], 2);
        assert_eq!(v["index"], 0);
        let (v, _) = cmd(&mut s, "trimPlayed", json!({"index": 0, "length": 5}));
        assert_eq!(v["changed"], false);
        let (n, _) = cmd(&mut s, "trimNotice", json!({"removed": -2}));
        assert_eq!(n["text"], "已清除 0 首已播曲目");
    }

    #[test]
    fn speed_volume_ab_repeat_and_seek_clear() {
        let mut s = PlaybackState::default();
        cmd(&mut s, "setQueue", json!({"songs": [song("1")], "start": 0}));
        cmd(&mut s, "setSpeed", json!({"speed": 9.0}));
        assert_eq!(s.speed, 3.0);
        cmd(&mut s, "abSetStart", json!({"ms": 1000}));
        let (v, _) = cmd(&mut s, "abSetEnd", json!({"ms": 5000}));
        assert_eq!(v["ok"], true);
        let (v, fx) = cmd(&mut s, "abTick", json!({"positionMs": 5001}));
        assert_eq!(v["looped"], true);
        assert_eq!(fx[0].kind, "seek");
        cmd(&mut s, "seek", json!({"positionMs": 6000}));
        assert!(s.ab_start_ms.is_none());
        cmd(&mut s, "toggleMuted", json!({}));
        assert!(s.muted);
    }

    #[test]
    fn track_completed_preloads_and_loops_one() {
        let mut s = PlaybackState::default();
        cmd(&mut s, "setQueue", json!({"songs": [song("1"), song("2")], "start": 0}));
        let (_, fx) = cmd(&mut s, "loadSucceeded", json!({"qualityBr": 320000}));
        assert_eq!(s.preload_index, Some(1));
        assert!(fx.iter().any(|e| e.kind == "preload_track"));
        cmd(&mut s, "trackCompleted", json!({"auto": true}));
        assert_eq!(s.index, 1);
        let (_, fx) = cmd(&mut s, "loadSucceeded", json!({}));
        assert_eq!(s.preload_index, Some(0));
        assert!(fx.iter().any(|e| e.kind == "preload_track"));
        cmd(&mut s, "setMode", json!({"mode": "loopOne"}));
        let (v, fx) = cmd(&mut s, "trackCompleted", json!({}));
        assert_eq!(v["loopOne"], true);
        assert!(fx.iter().any(|e| e.kind == "seek"));
    }

    #[test]
    fn playback_failure_switches_source_then_downgrades_quality() {
        let mut s = PlaybackState::default();
        cmd(&mut s, "setQueue", json!({"songs": [song("1")], "start": 0}));
        let (v, fx) = cmd(&mut s, "playbackError", json!({"kind": "no_playable_url"}));
        assert_eq!(v["action"], "auto_switch_source");
        assert!(fx.iter().any(|e| e.kind == "auto_switch_source"));
        let (v, _) = cmd(&mut s, "playbackError", json!({"kind": "no_playable_url"}));
        assert_eq!(v["action"], "error");
        let (v, fx) = cmd(&mut s, "playbackError", json!({"kind": "load_failed", "message": "timeout"}));
        assert_eq!(v["action"], "downgrade_quality");
        assert_eq!(s.quality_br, 192000);
        assert!(fx.iter().any(|e| e.kind == "load_track"));
    }

    #[test]
    fn fade_envelope_and_crossfade_match_curves() {
        assert_eq!(cmd(&mut PlaybackState::default(), "fadeProgress", json!({"elapsedMs": 0, "durationMs": 0})).0["progress"], 1.0);
        assert_eq!(cmd(&mut PlaybackState::default(), "fadeTickMs", json!({"elapsedMs": 90, "durationMs": 100, "frameMs": 16})).0["tickMs"], 10);
        let mid = cmd(&mut PlaybackState::default(), "fadeGain", json!({"from": 0.0, "to": 1.0, "progress": 0.5, "curve": "equalPower"})).0["gain"].as_f64().unwrap();
        assert!((mid - std::f64::consts::FRAC_1_SQRT_2).abs() < 1e-6);
        let x = cmd(&mut PlaybackState::default(), "crossfadeGains", json!({"progress": 0.5})).0;
        let out = x["outgoing"].as_f64().unwrap();
        let inc = x["incoming"].as_f64().unwrap();
        assert!((out * out + inc * inc - 1.0).abs() < 1e-6);
    }

    #[test]
    fn completed_gate_rejects_stale_events_and_accepts_eof_zero() {
        let gate = |p: Value| cmd(&mut PlaybackState::default(), "gateCompleted", p).0["verdict"].clone();
        assert_eq!(gate(json!({"loading": true})), "loading");
        assert_eq!(gate(json!({"handoffBusy": true})), "handoffBusy");
        assert_eq!(gate(json!({"elapsedMs": 100})), "tooEarly");
        assert_eq!(gate(json!({"elapsedMs": 1000, "positionMs": 5000, "durationMs": 30000})), "notAtEnd");
        assert_eq!(gate(json!({"elapsedMs": 1000, "positionMs": 0, "durationMs": 30000})), "accept");
        assert_eq!(gate(json!({"elapsedMs": 1000, "positionMs": 29900, "durationMs": 30000})), "accept");
    }
}
