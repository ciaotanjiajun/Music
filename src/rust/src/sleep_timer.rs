//! 睡眠定时关闭唯一事实源（Rust 核心）。
//!
//! Dart `SleepTimerController` 只通过 C ABI + UTF-8 JSON 转发命令并渲染本模块返回的
//! 快照；所有倒计时截止时间、剩余时间、5 秒淡出曲线、待暂停、智能关闭声音/空闲
//! 算法和安全面板文案都在这里计算。这样三端（Windows / Linux / Android）共用同一套
//! 状态机，Dart 侧不再保留重复状态分支。
//!
//! 对外入口：
//! - `sleep_timer_command(command_json, now_ms)` 返回快照 JSON 字符串（调用方负责释放）
//! - `sleep_timer_free_string(ptr)` 释放上面的返回值
//!
//! 命令 JSON 字段使用 camelCase，快照字段同样使用 camelCase；时间单位均为毫秒。

use std::collections::BTreeMap;
use std::ffi::{CStr, CString};
use std::os::raw::c_char;
use std::sync::{Mutex, OnceLock};

const FADE_MS: i64 = 5_000;
const SMART_INITIAL_MS: i64 = 30 * 60 * 1000;
const SMART_MAX_MS: i64 = 60 * 60 * 1000;
const DEFAULT_IDLE_MS: i64 = 20 * 60 * 1000;

// ---------------------------------------------------------------- 极简 JSON

#[derive(Clone, Debug, PartialEq)]
enum JsonValue {
    Null,
    Bool(bool),
    Number(f64),
    String(String),
    Object(BTreeMap<String, JsonValue>),
    Array(Vec<JsonValue>),
}

impl JsonValue {
    fn object(&self) -> Option<&BTreeMap<String, JsonValue>> {
        if let JsonValue::Object(m) = self {
            Some(m)
        } else {
            None
        }
    }

    fn as_str(&self) -> Option<&str> {
        if let JsonValue::String(s) = self {
            Some(s.as_str())
        } else {
            None
        }
    }

    fn as_bool(&self) -> Option<bool> {
        if let JsonValue::Bool(b) = self {
            Some(*b)
        } else {
            None
        }
    }

    fn as_i64(&self) -> Option<i64> {
        if let JsonValue::Number(n) = self {
            if n.is_finite() {
                Some(*n as i64)
            } else {
                None
            }
        } else {
            None
        }
    }

    fn as_f64(&self) -> Option<f64> {
        if let JsonValue::Number(n) = self {
            if n.is_finite() {
                Some(*n)
            } else {
                None
            }
        } else {
            None
        }
    }

    fn get(&self, key: &str) -> Option<&JsonValue> {
        self.object().and_then(|m| m.get(key))
    }

    fn get_str(&self, key: &str) -> Option<&str> {
        self.get(key).and_then(|v| v.as_str())
    }

    fn get_bool(&self, key: &str) -> Option<bool> {
        self.get(key).and_then(|v| v.as_bool())
    }

    fn get_i64(&self, key: &str) -> Option<i64> {
        self.get(key).and_then(|v| v.as_i64())
    }

    fn get_f64(&self, key: &str) -> Option<f64> {
        self.get(key).and_then(|v| v.as_f64())
    }
}

struct JsonParser<'a> {
    bytes: &'a [u8],
    pos: usize,
}

impl<'a> JsonParser<'a> {
    fn new(input: &'a str) -> Self {
        Self {
            bytes: input.as_bytes(),
            pos: 0,
        }
    }

    fn parse(mut self) -> Result<JsonValue, String> {
        self.skip_ws();
        let v = self.value()?;
        self.skip_ws();
        if self.pos != self.bytes.len() {
            return Err(format!("unexpected trailing input at {}", self.pos));
        }
        Ok(v)
    }

    fn skip_ws(&mut self) {
        while self.pos < self.bytes.len() {
            match self.bytes[self.pos] {
                b' ' | b'\n' | b'\r' | b'\t' => self.pos += 1,
                _ => break,
            }
        }
    }

    fn value(&mut self) -> Result<JsonValue, String> {
        self.skip_ws();
        if self.pos >= self.bytes.len() {
            return Err("unexpected end of json".into());
        }
        match self.bytes[self.pos] {
            b'{' => self.object(),
            b'[' => self.array(),
            b'"' => self.string().map(JsonValue::String),
            b't' => {
                self.expect_literal(b"true")?;
                Ok(JsonValue::Bool(true))
            }
            b'f' => {
                self.expect_literal(b"false")?;
                Ok(JsonValue::Bool(false))
            }
            b'n' => {
                self.expect_literal(b"null")?;
                Ok(JsonValue::Null)
            }
            b'-' | b'0'..=b'9' => self.number(),
            other => Err(format!("unexpected byte {other} at {}", self.pos)),
        }
    }

    fn expect_literal(&mut self, lit: &[u8]) -> Result<(), String> {
        if self.bytes.len() >= self.pos + lit.len()
            && &self.bytes[self.pos..self.pos + lit.len()] == lit
        {
            self.pos += lit.len();
            Ok(())
        } else {
            Err(format!("invalid literal at {}", self.pos))
        }
    }

    fn object(&mut self) -> Result<JsonValue, String> {
        self.pos += 1;
        let mut map = BTreeMap::new();
        self.skip_ws();
        if self.pos < self.bytes.len() && self.bytes[self.pos] == b'}' {
            self.pos += 1;
            return Ok(JsonValue::Object(map));
        }
        loop {
            self.skip_ws();
            if self.pos >= self.bytes.len() || self.bytes[self.pos] != b'"' {
                return Err(format!("expected object key at {}", self.pos));
            }
            let key = self.string()?;
            self.skip_ws();
            if self.pos >= self.bytes.len() || self.bytes[self.pos] != b':' {
                return Err(format!("expected ':' at {}", self.pos));
            }
            self.pos += 1;
            let value = self.value()?;
            map.insert(key, value);
            self.skip_ws();
            if self.pos >= self.bytes.len() {
                return Err("unterminated object".into());
            }
            match self.bytes[self.pos] {
                b',' => {
                    self.pos += 1;
                }
                b'}' => {
                    self.pos += 1;
                    return Ok(JsonValue::Object(map));
                }
                _ => return Err(format!("expected ',' or '}}' at {}", self.pos)),
            }
        }
    }

    fn array(&mut self) -> Result<JsonValue, String> {
        self.pos += 1;
        let mut items = Vec::new();
        self.skip_ws();
        if self.pos < self.bytes.len() && self.bytes[self.pos] == b']' {
            self.pos += 1;
            return Ok(JsonValue::Array(items));
        }
        loop {
            let v = self.value()?;
            items.push(v);
            self.skip_ws();
            if self.pos >= self.bytes.len() {
                return Err("unterminated array".into());
            }
            match self.bytes[self.pos] {
                b',' => self.pos += 1,
                b']' => {
                    self.pos += 1;
                    return Ok(JsonValue::Array(items));
                }
                _ => return Err(format!("expected ',' or ']' at {}", self.pos)),
            }
        }
    }

    fn string(&mut self) -> Result<String, String> {
        self.pos += 1; // opening quote
        let mut out = String::new();
        while self.pos < self.bytes.len() {
            let b = self.bytes[self.pos];
            self.pos += 1;
            match b {
                b'"' => return Ok(out),
                b'\\' => {
                    if self.pos >= self.bytes.len() {
                        return Err("unterminated escape".into());
                    }
                    let esc = self.bytes[self.pos];
                    self.pos += 1;
                    match esc {
                        b'"' => out.push('"'),
                        b'\\' => out.push('\\'),
                        b'/' => out.push('/'),
                        b'b' => out.push('\u{0008}'),
                        b'f' => out.push('\u{000c}'),
                        b'n' => out.push('\n'),
                        b'r' => out.push('\r'),
                        b't' => out.push('\t'),
                        b'u' => {
                            if self.pos + 4 > self.bytes.len() {
                                return Err("short unicode escape".into());
                            }
                            let hex = std::str::from_utf8(&self.bytes[self.pos..self.pos + 4])
                                .map_err(|_| "bad unicode escape".to_string())?;
                            let code = u32::from_str_radix(hex, 16)
                                .map_err(|_| "bad unicode escape".to_string())?;
                            self.pos += 4;
                            if let Some(ch) = char::from_u32(code) {
                                out.push(ch);
                            }
                        }
                        other => return Err(format!("bad escape byte {other}")),
                    }
                }
                _ if b < 0x80 => out.push(b as char),
                _ => {
                    // UTF-8 多字节字符：从当前字符起点解码。
                    let start = self.pos - 1;
                    let s = std::str::from_utf8(&self.bytes[start..])
                        .map_err(|_| "invalid utf8 in string".to_string())?;
                    let ch = s.chars().next().ok_or_else(|| "invalid utf8".to_string())?;
                    out.push(ch);
                    self.pos = start + ch.len_utf8();
                }
            }
        }
        Err("unterminated string".into())
    }

    fn number(&mut self) -> Result<JsonValue, String> {
        let start = self.pos;
        if self.pos < self.bytes.len() && self.bytes[self.pos] == b'-' {
            self.pos += 1;
        }
        while self.pos < self.bytes.len()
            && matches!(self.bytes[self.pos], b'0'..=b'9' | b'.' | b'e' | b'E' | b'+' | b'-')
        {
            self.pos += 1;
        }
        let raw = std::str::from_utf8(&self.bytes[start..self.pos])
            .map_err(|_| "bad number".to_string())?;
        let n = raw
            .parse::<f64>()
            .map_err(|_| format!("bad number '{raw}'"))?;
        Ok(JsonValue::Number(n))
    }
}

fn parse_json(input: &str) -> Result<JsonValue, String> {
    JsonParser::new(input).parse()
}

fn json_escape(s: &str) -> String {
    let mut out = String::with_capacity(s.len() + 2);
    out.push('"');
    for ch in s.chars() {
        match ch {
            '"' => out.push_str("\\\""),
            '\\' => out.push_str("\\\\"),
            '\n' => out.push_str("\\n"),
            '\r' => out.push_str("\\r"),
            '\t' => out.push_str("\\t"),
            c if (c as u32) < 0x20 => out.push_str(&format!("\\u{:04x}", c as u32)),
            c => out.push(c),
        }
    }
    out.push('"');
    out
}

// ---------------------------------------------------------------- 状态机

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
enum FadeKind {
    Countdown,
    Smart,
    Idle,
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
struct FadeState {
    kind: FadeKind,
    started_at_ms: i64,
    duration_ms: i64,
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
struct Countdown {
    total_ms: i64,
    deadline_ms: i64,
}

#[derive(Clone, Debug, PartialEq)]
pub(crate) enum Effect {
    SleepFadeApply { gain: f64, active: bool },
    SleepFadeCancel,
    HardPause,
    SeekZero,
    StopSleepSound,
}

impl Effect {
    fn to_json(&self) -> String {
        match self {
            Effect::SleepFadeApply { gain, active } => format!(
                "{{\"type\":\"sleep_fade_apply\",\"gain\":{:.6},\"active\":{}}}",
                gain.clamp(0.0, 1.0),
                if *active { "true" } else { "false" }
            ),
            Effect::SleepFadeCancel => "{\"type\":\"sleep_fade_cancel\"}".to_string(),
            Effect::HardPause => "{\"type\":\"hard_pause\"}".to_string(),
            Effect::SeekZero => "{\"type\":\"seek_zero\"}".to_string(),
            Effect::StopSleepSound => "{\"type\":\"stop_sleep_sound\"}".to_string(),
        }
    }
}

/// 5 秒淡出曲线（等功率：from=1, to=0，smoothstep 整形）。
fn equal_power_fade_gain(progress: f64) -> f64 {
    let p = progress.clamp(0.0, 1.0);
    let s = p * p * (3.0 - 2.0 * p);
    (1.0 - s).max(0.0).sqrt().clamp(0.0, 1.0)
}

fn fade_gain_at(fade: &FadeState, now_ms: i64) -> f64 {
    if fade.duration_ms <= 0 {
        return 0.0;
    }
    let elapsed = (now_ms - fade.started_at_ms).max(0);
    if elapsed >= fade.duration_ms {
        return 0.0;
    }
    equal_power_fade_gain(elapsed as f64 / fade.duration_ms as f64)
}

#[derive(Debug)]
struct SleepTimer {
    countdown: Option<Countdown>,
    finish_current_track: bool,
    pending_finish_current_track: bool,
    auto_sleep_enabled: bool,
    use_sleep_sound: bool,
    mic_monitor_active: bool,
    idle_threshold_ms: i64,
    smart_remaining_ms: i64,
    smart_calm_seconds: i64,
    noise_baseline: f64,
    idle_triggered: bool,
    playing: bool,
    has_track: bool,
    fade: Option<FadeState>,
    last_action: Option<String>,
    pending_sound_level: Option<f64>,
}

impl Default for SleepTimer {
    fn default() -> Self {
        Self::new()
    }
}

impl SleepTimer {
    fn new() -> Self {
        Self {
            countdown: None,
            finish_current_track: false,
            pending_finish_current_track: false,
            auto_sleep_enabled: false,
            use_sleep_sound: false,
            mic_monitor_active: false,
            idle_threshold_ms: DEFAULT_IDLE_MS,
            smart_remaining_ms: SMART_INITIAL_MS,
            smart_calm_seconds: 0,
            noise_baseline: 0.0,
            idle_triggered: false,
            playing: false,
            has_track: false,
            fade: None,
            last_action: None,
            pending_sound_level: None,
        }
    }

    fn reset(&mut self) {
        *self = Self::new();
    }

    fn remaining_ms(&self, now_ms: i64) -> i64 {
        match self.countdown {
            Some(cd) => (cd.deadline_ms - now_ms).clamp(0, cd.total_ms),
            None => 0,
        }
    }

    fn cancel_fade(&mut self, effects: &mut Vec<Effect>) -> Option<FadeState> {
        let previous = self.fade.take();
        if previous.is_some() {
            effects.push(Effect::SleepFadeCancel);
        }
        previous
    }

    fn start_fade(&mut self, kind: FadeKind, duration_ms: i64, now_ms: i64) {
        self.fade = Some(FadeState {
            kind,
            started_at_ms: now_ms,
            duration_ms: duration_ms.max(0),
        });
    }

    fn process_fade(&mut self, now_ms: i64, effects: &mut Vec<Effect>) {
        let Some(fade) = self.fade else {
            return;
        };
        let elapsed = now_ms - fade.started_at_ms;
        if fade.duration_ms <= 0 || elapsed >= fade.duration_ms {
            self.fade = None;
            effects.push(Effect::SleepFadeApply {
                gain: 0.0,
                active: true,
            });
            effects.push(Effect::HardPause);
        } else {
            let gain = fade_gain_at(&fade, now_ms);
            effects.push(Effect::SleepFadeApply {
                gain,
                active: true,
            });
        }
    }

    fn finish_countdown_expiry(&mut self) {
        self.countdown = None;
        if self.finish_current_track && self.playing && self.has_track {
            self.pending_finish_current_track = true;
            self.last_action = Some("定时关闭：将播完整首歌后暂停".into());
        } else {
            self.pending_finish_current_track = false;
            self.last_action = Some("定时关闭：时间到，已结束定时".into());
        }
    }

    fn tick_countdown(&mut self, now_ms: i64, effects: &mut Vec<Effect>) {
        let Some(cd) = self.countdown else {
            return;
        };
        let remaining = (cd.deadline_ms - now_ms).clamp(0, cd.total_ms);
        if self.finish_current_track {
            if remaining <= 0 {
                self.finish_countdown_expiry();
            }
            return;
        }
        if self.fade.is_none() && remaining <= FADE_MS {
            let duration = remaining.min(FADE_MS).max(0);
            self.start_fade(FadeKind::Countdown, duration, now_ms);
        }
        if remaining <= 0 {
            self.countdown = None;
            self.pending_finish_current_track = false;
            self.last_action = Some("定时关闭：时间到，已暂停播放".into());
        }
        let _ = effects;
    }

    fn tick_smart_sleep(&mut self, now_ms: i64, effects: &mut Vec<Effect>) {
        if !self.auto_sleep_enabled || !self.mic_monitor_active {
            return;
        }
        if !self.playing {
            self.noise_baseline = 0.0;
            return;
        }
        let Some(level) = self.pending_sound_level.take() else {
            return;
        };
        let phase_before = Self::smart_phase(self.smart_calm_seconds);
        if self.noise_baseline <= 0.0 {
            self.noise_baseline = level.max(0.012);
        }
        let spike = level > self.noise_baseline * 2.4 + 0.035;
        self.noise_baseline = self.noise_baseline * 0.985 + level * 0.015;
        if spike {
            self.smart_calm_seconds = 0;
            self.smart_remaining_ms =
                (self.smart_remaining_ms + 60_000).min(SMART_MAX_MS);
        } else {
            self.smart_calm_seconds += 1;
            let mut step = 1;
            if self.smart_calm_seconds >= 180 {
                step += 1;
            }
            if self.smart_calm_seconds >= 480 {
                step += 1;
            }
            self.smart_remaining_ms -= step * 1000;
        }
        if self.smart_remaining_ms <= 0 {
            self.auto_sleep_enabled = false;
            self.mic_monitor_active = false;
            self.smart_remaining_ms = 0;
            self.last_action = Some("智能关闭：检测到已入睡，已暂停播放".into());
            self.start_fade(FadeKind::Smart, FADE_MS, now_ms);
            effects.push(Effect::StopSleepSound);
            return;
        }
        let _ = phase_before;
    }

    fn smart_phase(calm_seconds: i64) -> i32 {
        if calm_seconds >= 480 {
            2
        } else if calm_seconds >= 180 {
            1
        } else {
            0
        }
    }

    fn tick(&mut self, now_ms: i64, effects: &mut Vec<Effect>) {
        if self.countdown.is_some() {
            self.tick_countdown(now_ms, effects);
            self.process_fade(now_ms, effects);
            return;
        }
        if self.pending_finish_current_track {
            return;
        }
        if self.auto_sleep_enabled && self.mic_monitor_active {
            self.tick_smart_sleep(now_ms, effects);
        }
        self.process_fade(now_ms, effects);
    }

    fn dispatch(&mut self, command: &JsonValue, now_ms: i64) -> Vec<Effect> {
        let mut effects = Vec::new();
        let Some(kind) = command.get_str("type") else {
            return effects;
        };
        match kind {
            "reset" => {
                self.reset();
            }
            "tick" => {
                self.tick(now_ms, &mut effects);
            }
            "start_countdown" => {
                let total = command.get_i64("totalMs").unwrap_or(0).max(0);
                self.cancel_fade(&mut effects);
                self.pending_finish_current_track = false;
                self.countdown = Some(Countdown {
                    total_ms: total,
                    deadline_ms: now_ms.saturating_add(total),
                });
                self.last_action = None;
                self.tick_countdown(now_ms, &mut effects);
                self.process_fade(now_ms, &mut effects);
            }
            "cancel" => {
                self.cancel_fade(&mut effects);
                self.countdown = None;
                self.pending_finish_current_track = false;
                self.last_action = if self.auto_sleep_enabled {
                    None
                } else {
                    Some("已取消定时关闭".into())
                };
            }
            "set_finish_current_track" => {
                let value = command.get_bool("value").unwrap_or(false);
                self.set_finish_current_track(value, &mut effects);
            }
            "toggle_finish_current_track" => {
                let next = !self.finish_current_track;
                self.set_finish_current_track(next, &mut effects);
            }
            "set_auto_sleep" => {
                self.set_auto_sleep(command, &mut effects);
            }
            "track_completed" => {
                if self.pending_finish_current_track {
                    self.pending_finish_current_track = false;
                    self.countdown = None;
                    self.fade = None;
                    self.last_action = Some("定时关闭：已播完当前歌曲，暂停播放".into());
                    effects.push(Effect::HardPause);
                    effects.push(Effect::SeekZero);
                }
            }
            "user_transport_action" => {
                self.user_transport_action(&mut effects);
            }
            "playback_state" => {
                if let Some(v) = command.get_bool("playing") {
                    self.playing = v;
                }
                if let Some(v) = command.get_bool("hasTrack") {
                    self.has_track = v;
                }
            }
            "sound_level" => {
                if let Some(level) = command.get_f64("level") {
                    self.pending_sound_level = Some(level.clamp(0.0, 1.0));
                } else if command.get("level").map(|v| v == &JsonValue::Null).unwrap_or(false) {
                    self.pending_sound_level = None;
                }
            }
            "idle_ms" => {
                self.report_idle(command.get_i64("idleMs"), now_ms, &mut effects);
            }
            "fade_interrupted" => {
                self.interrupt_fade(&mut effects);
            }
            "debug_set_smart_remaining" => {
                let remaining = command.get_i64("remainingMs").unwrap_or(0).max(0);
                self.smart_remaining_ms = remaining;
                self.smart_calm_seconds = 0;
                self.noise_baseline = 0.0;
            }
            _ => {}
        }
        effects
    }

    fn set_finish_current_track(&mut self, value: bool, effects: &mut Vec<Effect>) {
        if self.finish_current_track == value {
            return;
        }
        self.finish_current_track = value;
        if value {
            if self
                .fade
                .map(|f| f.kind == FadeKind::Countdown)
                .unwrap_or(false)
            {
                // 倒计时已经进入最后 5 秒淡出时改勾「播完整首歌」：停止淡出并恢复正常音量，
                // 但不取消倒计时本身（倒计时到点后进入待暂停）。
                self.cancel_fade(effects);
            }
        } else if self.pending_finish_current_track {
            self.pending_finish_current_track = false;
            if self.last_action.as_deref() == Some("定时关闭：将播完整首歌后暂停") {
                self.last_action = None;
            }
        }
        // 倒计时仍在进行且刚取消勾选时，到点前若不足 5 秒，让 tick 负责开始淡出；
        // 不在这里自行扣减时间，保持所有时间判断只在 tick / 命令传入的 now_ms。
    }

    fn set_auto_sleep(&mut self, command: &JsonValue, effects: &mut Vec<Effect>) {
        if let Some(ms) = command.get_i64("thresholdMs") {
            self.idle_threshold_ms = ms.max(0);
        }
        let enabled = command.get_bool("enabled").unwrap_or(false);
        let use_sleep_sound = command.get_bool("useSleepSound").unwrap_or(self.use_sleep_sound);
        let mic_ok = command.get_bool("micOk").unwrap_or(false);
        self.use_sleep_sound = use_sleep_sound;
        if !enabled {
            self.cancel_fade(effects);
            let was_mic = self.mic_monitor_active;
            self.auto_sleep_enabled = false;
            self.mic_monitor_active = false;
            self.smart_remaining_ms = 0;
            self.smart_calm_seconds = 0;
            self.noise_baseline = 0.0;
            self.idle_triggered = false;
            self.last_action = Some("智能关闭已关闭".into());
            if use_sleep_sound || was_mic {
                effects.push(Effect::StopSleepSound);
            }
            return;
        }

        // 智能关闭接管面板：取消手动倒计时/淡出，清空待暂停与底部勾选项。
        self.cancel_fade(effects);
        self.countdown = None;
        self.pending_finish_current_track = false;
        self.finish_current_track = false;
        self.idle_triggered = false;
        if use_sleep_sound {
            if !mic_ok {
                self.auto_sleep_enabled = false;
                self.mic_monitor_active = false;
                self.last_action = Some("需要麦克风权限才能使用智能关闭".into());
                return;
            }
            self.auto_sleep_enabled = true;
            self.mic_monitor_active = true;
            self.smart_remaining_ms = SMART_INITIAL_MS;
            self.smart_calm_seconds = 0;
            self.noise_baseline = 0.0;
            self.last_action = Some("智能关闭已开启，请把手机放在枕边".into());
        } else {
            self.auto_sleep_enabled = true;
            self.mic_monitor_active = false;
            self.last_action = Some(format!(
                "智能关闭已开启：{} 分钟无操作将自动暂停",
                self.idle_threshold_ms / 60_000
            ));
        }
    }

    fn user_transport_action(&mut self, effects: &mut Vec<Effect>) {
        if self.pending_finish_current_track {
            self.pending_finish_current_track = false;
            if self.last_action.as_deref() == Some("定时关闭：将播完整首歌后暂停") {
                self.last_action = None;
            }
        }
        self.interrupt_fade(effects);
    }

    fn interrupt_fade(&mut self, effects: &mut Vec<Effect>) {
        let Some(previous) = self.cancel_fade(effects) else {
            return;
        };
        if previous.kind == FadeKind::Countdown && self.countdown.is_some() {
            // 淡出被用户手动播放 / 暂停 / 切歌 / 调音量取消：本轮定时一并结束。
            self.countdown = None;
            self.last_action = if self.auto_sleep_enabled {
                None
            } else {
                Some("已取消定时关闭".into())
            };
        }
    }

    fn report_idle(&mut self, idle_ms: Option<i64>, now_ms: i64, effects: &mut Vec<Effect>) {
        if !self.auto_sleep_enabled || self.use_sleep_sound || !self.playing {
            return;
        }
        let Some(idle) = idle_ms else {
            return;
        };
        if idle >= self.idle_threshold_ms {
            if self.idle_triggered {
                return;
            }
            self.idle_triggered = true;
            self.start_fade(FadeKind::Idle, FADE_MS, now_ms);
            self.last_action = Some(format!(
                "智能关闭：检测到已 {} 分钟无操作，已自动暂停播放",
                idle / 60_000
            ));
            self.process_fade(now_ms, effects);
        } else {
            self.idle_triggered = false;
        }
    }

    fn smart_status_text(&self) -> String {
        if !self.auto_sleep_enabled {
            return String::new();
        }
        if !self.use_sleep_sound {
            return format!(
                "无操作 {} 分钟后自动暂停",
                self.idle_threshold_ms / 60_000
            );
        }
        if !self.mic_monitor_active {
            return "正在准备睡眠监测…".into();
        }
        if !self.playing {
            return "播放时自动检测睡眠状态".into();
        }
        if self.smart_calm_seconds >= 480 {
            return "已进入安稳睡眠，即将暂停播放".into();
        }
        if self.smart_calm_seconds >= 180 {
            return "检测到已入睡，正在动态缩短定时".into();
        }
        "正在监测睡眠声音…".into()
    }

    fn format_remaining(remaining_ms: i64) -> String {
        let total_sec = (remaining_ms.max(0)) / 1000;
        let h = total_sec / 3600;
        let m = (total_sec % 3600) / 60;
        let s = total_sec % 60;
        if h > 0 {
            format!("{h}:{m:02}:{s:02}")
        } else {
            format!("{m:02}:{s:02}")
        }
    }

    fn status_capsule_text(&self, now_ms: i64) -> String {
        if self.auto_sleep_enabled {
            return self.smart_status_text();
        }
        if self.pending_finish_current_track {
            return "播完整首歌后暂停".into();
        }
        if self.countdown.is_some() {
            return format!(
                "{} 后自动暂停",
                Self::format_remaining(self.remaining_ms(now_ms))
            );
        }
        String::new()
    }

    fn snapshot_gain(&self, now_ms: i64, effects: &[Effect]) -> f64 {
        if let Some(fade) = self.fade {
            return fade_gain_at(&fade, now_ms);
        }
        if let Some(Effect::SleepFadeApply { gain, .. }) = effects
            .iter()
            .rev()
            .find(|e| matches!(e, Effect::SleepFadeApply { .. }))
        {
            return gain.clamp(0.0, 1.0);
        }
        1.0
    }

    fn snapshot_json(&self, now_ms: i64, effects: &[Effect]) -> String {
        let remaining = self.remaining_ms(now_ms);
        let mode = if self.countdown.is_some() {
            "countdown"
        } else {
            "off"
        };
        let total = self
            .countdown
            .map(|c| c.total_ms)
            .unwrap_or_else(|| if mode == "off" { 0 } else { remaining });
        let active = self.countdown.is_some()
            || self.pending_finish_current_track
            || self.auto_sleep_enabled;
        let last_action = match &self.last_action {
            Some(s) => json_escape(s),
            None => "null".into(),
        };
        let effects_json = effects
            .iter()
            .map(|e| e.to_json())
            .collect::<Vec<_>>()
            .join(",");
        format!(
            concat!(
                "{{",
                "\"ok\":true,",
                "\"mode\":\"{}\",",
                "\"countdownTotalMs\":{},",
                "\"remainingMs\":{},",
                "\"finishCurrentTrack\":{},",
                "\"pendingFinishCurrentTrack\":{},",
                "\"autoSleepEnabled\":{},",
                "\"micMonitorActive\":{},",
                "\"useSleepSound\":{},",
                "\"idleThresholdMs\":{},",
                "\"idleTriggered\":{},",
                "\"smartRemainingMs\":{},",
                "\"smartCalmSeconds\":{},",
                "\"noiseBaseline\":{:.6},",
                "\"smartStatusText\":{},",
                "\"statusCapsuleText\":{},",
                "\"lastAction\":{},",
                "\"fadeActive\":{},",
                "\"fadeGain\":{:.6},",
                "\"active\":{},",
                "\"effects\":[{}]",
                "}}"
            ),
            mode,
            total,
            remaining,
            self.finish_current_track,
            self.pending_finish_current_track,
            self.auto_sleep_enabled,
            self.mic_monitor_active,
            self.use_sleep_sound,
            self.idle_threshold_ms,
            self.idle_triggered,
            self.smart_remaining_ms,
            self.smart_calm_seconds,
            self.noise_baseline,
            json_escape(&self.smart_status_text()),
            json_escape(&self.status_capsule_text(now_ms)),
            last_action,
            self.fade.is_some(),
            self.snapshot_gain(now_ms, effects),
            active,
            effects_json
        )
    }
}

// ---------------------------------------------------------------- C ABI

static SLEEP_TIMER: OnceLock<Mutex<SleepTimer>> = OnceLock::new();

fn global_state() -> &'static Mutex<SleepTimer> {
    SLEEP_TIMER.get_or_init(|| Mutex::new(SleepTimer::new()))
}

fn process_command_json(command_json: &str, now_ms: i64) -> String {
    let mut state = match global_state().lock() {
        Ok(g) => g,
        Err(poisoned) => poisoned.into_inner(),
    };
    let (effects, snapshot) = match parse_json(command_json) {
        Ok(command) => {
            let effects = state.dispatch(&command, now_ms);
            let snapshot = state.snapshot_json(now_ms, &effects);
            (effects, snapshot)
        }
        Err(err) => {
            let effects: Vec<Effect> = Vec::new();
            let snapshot = state.snapshot_json(now_ms, &effects);
            // 附上解析错误字段，保持原快照主体结构可用。
            let prefix = format!("{{\"ok\":false,\"error\":{}", json_escape(&err));
            let rest = snapshot.trim_start_matches('{');
            return format!("{prefix},{rest}");
        }
    };
    let _ = effects;
    snapshot
}

/// 睡眠定时统一命令入口。
///
/// `command_json` 为 UTF-8、null 结尾的命令 JSON；`now_ms` 为调用方当前毫秒时间。
/// 返回快照 JSON（UTF-8 字符串，必须通过 [`sleep_timer_free_string`] 释放）。
/// 任何异常都会返回带 `ok:false` 的 JSON，绝不跨越 FFI 边界 panic。
#[no_mangle]
pub extern "C" fn sleep_timer_command(
    command_json: *const c_char,
    now_ms: i64,
) -> *mut c_char {
    let result = std::panic::catch_unwind(|| {
        if command_json.is_null() {
            return "{\"ok\":false,\"error\":\"command_json is null\"}".to_string();
        }
        let input = match unsafe { CStr::from_ptr(command_json) }.to_str() {
            Ok(s) => s,
            Err(_) => return "{\"ok\":false,\"error\":\"command_json is not utf-8\"}".to_string(),
        };
        process_command_json(input, now_ms)
    })
    .unwrap_or_else(|_| "{\"ok\":false,\"error\":\"panic in sleep_timer_command\"}".to_string());
    // CString::new 失败时把 NUL 去掉；快照内容不应含 NUL。
    let normalized = result.replace('\0', "");
    CString::new(normalized)
        .map(CString::into_raw)
        .unwrap_or(std::ptr::null_mut())
}

/// 释放 [`sleep_timer_command`] 返回的字符串指针；传 null 安全无操作。
#[no_mangle]
pub extern "C" fn sleep_timer_free_string(ptr: *mut c_char) {
    if ptr.is_null() {
        return;
    }
    let _ = std::panic::catch_unwind(|| unsafe {
        drop(CString::from_raw(ptr));
    });
}

/// 供 React/测试调用：毫秒格式转换公开小工具（纯函数，不依赖状态）。
#[allow(dead_code)]
pub(crate) fn format_duration_ms(ms: i64) -> String {
    SleepTimer::format_remaining(ms)
}

#[cfg(test)]
mod tests {
    use super::*;

    fn cmd(s: &str) -> JsonValue {
        parse_json(s).expect("valid json")
    }

    fn run(state: &mut SleepTimer, json: &str, now: i64) -> Vec<Effect> {
        let c = cmd(json);
        state.dispatch(&c, now)
    }

    fn has_effect(effects: &[Effect], pred: impl Fn(&Effect) -> bool) -> bool {
        effects.iter().any(pred)
    }

    fn hard_pause_count(effects: &[Effect]) -> usize {
        effects
            .iter()
            .filter(|e| matches!(e, Effect::HardPause))
            .count()
    }

    #[test]
    fn countdown_unchecked_fades_last_five_seconds_then_pauses() {
        let mut s = SleepTimer::new();
        s.dispatch(&cmd(r#"{"type":"playback_state","playing":true,"hasTrack":true}"#), 0);
        let e = run(&mut s, r#"{"type":"start_countdown","totalMs":11000}"#, 0);
        assert_eq!(hard_pause_count(&e), 0);
        assert_eq!(s.snapshot_gain(0, &e), 1.0);

        let e = run(&mut s, r#"{"type":"tick"}"#, 5000);
        assert!(s.fade.is_none());
        assert_eq!(hard_pause_count(&e), 0);

        let e = run(&mut s, r#"{"type":"tick"}"#, 6000);
        assert_eq!(s.fade.unwrap().kind, FadeKind::Countdown);
        assert_eq!(s.snapshot_gain(6000, &e), 1.0);
        assert!(has_effect(&e, |x| matches!(x, Effect::SleepFadeApply { .. })));

        let e = run(&mut s, r#"{"type":"tick"}"#, 8500);
        let mid = s.snapshot_gain(8500, &e);
        assert!(mid < 1.0 && mid > 0.0, "mid fade gain={mid}");

        let e = run(&mut s, r#"{"type":"tick"}"#, 11000);
        assert_eq!(hard_pause_count(&e), 1);
        assert!(s.fade.is_none());
        assert!(s.countdown.is_none());
        assert_eq!(s.last_action.as_deref(), Some("定时关闭：时间到，已暂停播放"));
        assert_eq!(s.snapshot_json(11000, &e).contains("\"fadeGain\":0.000000"), true);
        let after = run(&mut s, r#"{"type":"tick"}"#, 12000);
        assert_eq!(hard_pause_count(&after), 0, "same round pauses only once");
    }

    #[test]
    fn countdown_shorter_than_five_seconds_fades_for_remaining_time() {
        let mut s = SleepTimer::new();
        s.dispatch(&cmd(r#"{"type":"playback_state","playing":true,"hasTrack":true}"#), 0);
        let e = run(&mut s, r#"{"type":"start_countdown","totalMs":3000}"#, 0);
        assert_eq!(s.fade.unwrap().duration_ms, 3000);
        assert_eq!(hard_pause_count(&e), 0);
        let e = run(&mut s, r#"{"type":"tick"}"#, 1500);
        let gain = s.snapshot_gain(1500, &e);
        assert!(gain < 1.0 && gain > 0.0);
        let e = run(&mut s, r#"{"type":"tick"}"#, 3000);
        assert_eq!(hard_pause_count(&e), 1);
        assert!(s.countdown.is_none());
    }

    #[test]
    fn countdown_finish_track_enters_pending_and_track_end_pauses_and_seeks_zero() {
        let mut s = SleepTimer::new();
        s.dispatch(&cmd(r#"{"type":"playback_state","playing":true,"hasTrack":true}"#), 0);
        run(&mut s, r#"{"type":"set_finish_current_track","value":true}"#, 0);
        run(&mut s, r#"{"type":"start_countdown","totalMs":5000}"#, 0);

        let e = run(&mut s, r#"{"type":"tick"}"#, 4000);
        assert!(s.fade.is_none());
        assert_eq!(hard_pause_count(&e), 0);
        assert!(s.pending_finish_current_track == false);
        assert_eq!(s.status_capsule_text(4000), "00:01 后自动暂停");

        let e = run(&mut s, r#"{"type":"tick"}"#, 5000);
        assert!(s.fade.is_none());
        assert_eq!(hard_pause_count(&e), 0);
        assert!(s.pending_finish_current_track);
        assert!(s.countdown.is_none());
        assert_eq!(
            s.last_action.as_deref(),
            Some("定时关闭：将播完整首歌后暂停")
        );
        assert_eq!(s.status_capsule_text(5000), "播完整首歌后暂停");

        let e = run(&mut s, r#"{"type":"track_completed"}"#, 5100);
        assert_eq!(hard_pause_count(&e), 1);
        assert!(has_effect(&e, |x| matches!(x, Effect::SeekZero)));
        assert!(!s.pending_finish_current_track);
        assert_eq!(
            s.last_action.as_deref(),
            Some("定时关闭：已播完当前歌曲，暂停播放")
        );
    }

    #[test]
    fn finish_option_without_countdown_never_pauses_at_track_end() {
        let mut s = SleepTimer::new();
        s.dispatch(&cmd(r#"{"type":"playback_state","playing":true,"hasTrack":true}"#), 0);
        run(&mut s, r#"{"type":"toggle_finish_current_track"}"#, 0);
        assert!(s.finish_current_track);
        let e = run(&mut s, r#"{"type":"track_completed"}"#, 1000);
        assert!(e.is_empty());
        assert!(!s.pending_finish_current_track);
        assert_eq!(hard_pause_count(&e), 0);
        assert!(!s.pending_finish_current_track);
    }

    #[test]
    fn finish_option_at_expiry_without_playing_ends_timer_silently() {
        let mut s = SleepTimer::new();
        s.dispatch(&cmd(r#"{"type":"playback_state","playing":false,"hasTrack":true}"#), 0);
        run(&mut s, r#"{"type":"set_finish_current_track","value":true}"#, 0);
        run(&mut s, r#"{"type":"start_countdown","totalMs":5000}"#, 0);
        let e = run(&mut s, r#"{"type":"tick"}"#, 5000);
        assert!(e.is_empty());
        assert!(!s.pending_finish_current_track);
        assert!(s.countdown.is_none());
        assert_eq!(s.last_action.as_deref(), Some("定时关闭：时间到，已结束定时"));
    }

    #[test]
    fn toggle_finish_does_not_cancel_or_replace_countdown() {
        let mut s = SleepTimer::new();
        let e = run(&mut s, r#"{"type":"start_countdown","totalMs":600000}"#, 0);
        assert!(e.is_empty());
        run(&mut s, r#"{"type":"toggle_finish_current_track"}"#, 1000);
        assert_eq!(s.countdown.unwrap().total_ms, 600000);
        assert!(s.finish_current_track);
        let e = run(&mut s, r#"{"type":"tick"}"#, 1000);
        assert!(e.is_empty());
        assert_eq!(s.status_capsule_text(1000), "09:59 后自动暂停");
        run(&mut s, r#"{"type":"toggle_finish_current_track"}"#, 2000);
        assert!(!s.finish_current_track);
        assert_eq!(s.countdown.unwrap().total_ms, 600000);
    }

    #[test]
    fn checking_finish_during_countdown_fade_stops_fade_without_cancelling_countdown() {
        let mut s = SleepTimer::new();
        s.dispatch(&cmd(r#"{"type":"playback_state","playing":true,"hasTrack":true}"#), 0);
        run(&mut s, r#"{"type":"start_countdown","totalMs":5000}"#, 0);
        assert!(s.fade.is_some());
        let e = run(&mut s, r#"{"type":"set_finish_current_track","value":true}"#, 1000);
        assert!(has_effect(&e, |x| matches!(x, Effect::SleepFadeCancel)));
        assert!(s.fade.is_none());
        assert!(s.countdown.is_some());
        let e = run(&mut s, r#"{"type":"tick"}"#, 5000);
        assert!(s.pending_finish_current_track);
        assert_eq!(hard_pause_count(&e), 0);
    }

    #[test]
    fn pending_clears_on_cancel_restart_uncheck_smart_and_all_user_transports() {
        fn pending_state() -> SleepTimer {
            let mut s = SleepTimer::new();
            s.dispatch(
                &cmd(r#"{"type":"playback_state","playing":true,"hasTrack":true}"#),
                0,
            );
            run(&mut s, r#"{"type":"set_finish_current_track","value":true}"#, 0);
            run(&mut s, r#"{"type":"start_countdown","totalMs":5000}"#, 0);
            run(&mut s, r#"{"type":"tick"}"#, 5000);
            assert!(s.pending_finish_current_track);
            s
        }

        let mut s = pending_state();
        run(&mut s, r#"{"type":"cancel"}"#, 5100);
        assert!(!s.pending_finish_current_track);
        assert_eq!(s.last_action.as_deref(), Some("已取消定时关闭"));

        let mut s = pending_state();
        run(&mut s, r#"{"type":"start_countdown","totalMs":600000}"#, 5100);
        assert!(!s.pending_finish_current_track);
        assert_eq!(s.countdown.unwrap().total_ms, 600000);

        let mut s = pending_state();
        let e = run(&mut s, r#"{"type":"set_finish_current_track","value":false}"#, 5100);
        assert!(e.is_empty());
        assert!(!s.pending_finish_current_track);
        assert!(!s.finish_current_track);
        assert!(s.last_action.is_none());

        let mut s = pending_state();
        run(
            &mut s,
            r#"{"type":"set_auto_sleep","enabled":true,"thresholdMs":1200000,"useSleepSound":true,"micOk":true}"#,
            5100,
        );
        assert!(!s.pending_finish_current_track);
        assert!(s.auto_sleep_enabled);
        assert!(!s.finish_current_track);
        assert!(!s.status_capsule_text(5100).contains("播完整首歌"));

        for kind in ["skip", "toggle", "seek", "play", "pause"] {
            let mut s = pending_state();
            let json = format!(r#"{{"type":"user_transport_action","kind":"{kind}"}}"#);
            run(&mut s, &json, 5100);
            assert!(
                !s.pending_finish_current_track,
                "user action {kind} must clear pending"
            );
            assert!(s.last_action.is_none());
            assert_eq!(s.status_capsule_text(5100), "");
        }
    }

    #[test]
    fn user_transport_interrupts_countdown_fade_and_restores_volume() {
        let mut s = SleepTimer::new();
        s.dispatch(&cmd(r#"{"type":"playback_state","playing":true,"hasTrack":true}"#), 0);
        run(&mut s, r#"{"type":"start_countdown","totalMs":5000}"#, 0);
        assert!(s.fade.is_some());
        let e = run(&mut s, r#"{"type":"user_transport_action","kind":"toggle"}"#, 2000);
        assert!(has_effect(&e, |x| matches!(x, Effect::SleepFadeCancel)));
        assert!(s.fade.is_none());
        assert!(s.countdown.is_none());
        assert_eq!(s.last_action.as_deref(), Some("已取消定时关闭"));
        let e = run(&mut s, r#"{"type":"tick"}"#, 6000);
        assert!(e.is_empty());
    }

    #[test]
    fn fade_interrupted_without_timer_just_restores_volume() {
        let mut s = SleepTimer::new();
        s.dispatch(&cmd(r#"{"type":"playback_state","playing":true,"hasTrack":true}"#), 0);
        run(&mut s, r#"{"type":"start_countdown","totalMs":5000}"#, 0);
        let e = run(&mut s, r#"{"type":"fade_interrupted"}"#, 100);
        assert!(has_effect(&e, |x| matches!(x, Effect::SleepFadeCancel)));
        assert!(s.fade.is_none());
        assert!(s.countdown.is_none());
        assert_eq!(s.last_action.as_deref(), Some("已取消定时关闭"));
    }

    #[test]
    fn smart_sleep_takes_over_panel_clears_finish_option_and_uses_own_fade() {
        let mut s = SleepTimer::new();
        s.dispatch(&cmd(r#"{"type":"playback_state","playing":true,"hasTrack":true}"#), 0);
        run(&mut s, r#"{"type":"set_finish_current_track","value":true}"#, 0);
        run(&mut s, r#"{"type":"start_countdown","totalMs":5000}"#, 0);
        run(&mut s, r#"{"type":"tick"}"#, 5000);
        assert!(s.pending_finish_current_track);

        let e = run(
            &mut s,
            r#"{"type":"set_auto_sleep","enabled":true,"thresholdMs":1200000,"useSleepSound":true,"micOk":true}"#,
            5100,
        );
        assert!(!has_effect(&e, |x| matches!(x, Effect::HardPause)));
        assert!(s.auto_sleep_enabled);
        assert!(s.mic_monitor_active);
        assert!(!s.finish_current_track);
        assert!(!s.pending_finish_current_track);
        assert!(s.countdown.is_none());
        assert_eq!(
            s.last_action.as_deref(),
            Some("智能关闭已开启，请把手机放在枕边")
        );
        assert_eq!(s.status_capsule_text(5100), "正在监测睡眠声音…");

        run(
            &mut s,
            r#"{"type":"playback_state","playing":true,"hasTrack":true}"#,
            5100,
        );
        run(&mut s, r#"{"type":"sound_level","level":0.01}"#, 6100);
        run(&mut s, r#"{"type":"debug_set_smart_remaining","remainingMs":1000}"#, 6100);
        let e = run(&mut s, r#"{"type":"tick"}"#, 6200);
        assert!(has_effect(&e, |x| matches!(x, Effect::StopSleepSound)));
        assert!(s.fade.unwrap().kind == FadeKind::Smart);
        assert!(!s.auto_sleep_enabled);
        assert!(!s.mic_monitor_active);
        assert_eq!(
            s.last_action.as_deref(),
            Some("智能关闭：检测到已入睡，已暂停播放")
        );
        assert_eq!(hard_pause_count(&e), 0);
        let e = run(&mut s, r#"{"type":"tick"}"#, 11200);
        assert_eq!(hard_pause_count(&e), 1);
    }

    #[test]
    fn smart_sleep_quiet_phase_shortens_and_spike_resets_and_extends() {
        let mut s = SleepTimer::new();
        s.dispatch(&cmd(r#"{"type":"playback_state","playing":true,"hasTrack":true}"#), 0);
        run(
            &mut s,
            r#"{"type":"set_auto_sleep","enabled":true,"thresholdMs":1200000,"useSleepSound":true,"micOk":true}"#,
            0,
        );
        // 基线第一帧为 0.01；连续安静帧逐步进入安稳加速阶段。
        run(&mut s, r#"{"type":"debug_set_smart_remaining","remainingMs":600000}"#, 0);
        let mut now = 0;
        for _ in 0..180 {
            now += 1000;
            run(&mut s, r#"{"type":"sound_level","level":0.01}"#, now);
            run(&mut s, r#"{"type":"tick"}"#, now);
        }
        assert_eq!(s.smart_calm_seconds, 180);
        assert!(s.smart_remaining_ms < 600000);
        let remaining_before = s.smart_remaining_ms;
        now += 1000;
        run(&mut s, r#"{"type":"sound_level","level":0.01}"#, now);
        run(&mut s, r#"{"type":"tick"}"#, now);
        // calm>=180 时每秒扣 2 秒。
        assert_eq!(s.smart_remaining_ms, remaining_before - 2000);
        assert_eq!(s.smart_status_text(), "检测到已入睡，正在动态缩短定时");

        // 突发噪声重置安稳时长并把剩余时长加回 60 秒（封顶 60 分钟）。
        run(&mut s, r#"{"type":"sound_level","level":0.5}"#, now + 1000);
        run(&mut s, r#"{"type":"tick"}"#, now + 1000);
        assert_eq!(s.smart_calm_seconds, 0);
        assert!(s.smart_remaining_ms > remaining_before);
        assert!(s.smart_remaining_ms <= SMART_MAX_MS);
        assert_eq!(s.smart_status_text(), "正在监测睡眠声音…");

        // 关闭播放时重置噪声基线，不扣时长。
        run(
            &mut s,
            r#"{"type":"playback_state","playing":false,"hasTrack":true}"#,
            now + 2000,
        );
        let remaining_paused = s.smart_remaining_ms;
        run(&mut s, r#"{"type":"sound_level","level":0.01}"#, now + 3000);
        run(&mut s, r#"{"type":"tick"}"#, now + 3000);
        assert_eq!(s.noise_baseline, 0.0);
        assert_eq!(s.smart_remaining_ms, remaining_paused);
        assert_eq!(s.smart_status_text(), "播放时自动检测睡眠状态");
    }

    #[test]
    fn smart_sleep_calm_480_phase_and_30_min_initial_remaining() {
        let mut s = SleepTimer::new();
        s.dispatch(&cmd(r#"{"type":"playback_state","playing":true,"hasTrack":true}"#), 0);
        run(
            &mut s,
            r#"{"type":"set_auto_sleep","enabled":true,"thresholdMs":1200000,"useSleepSound":true,"micOk":true}"#,
            0,
        );
        assert_eq!(s.smart_remaining_ms, SMART_INITIAL_MS);
        s.smart_calm_seconds = 480;
        assert_eq!(s.smart_status_text(), "已进入安稳睡眠，即将暂停播放");
        // 关闭智能关闭后恢复手动卡片由快照标志控制，勾选项回到默认关闭。
        let e = run(
            &mut s,
            r#"{"type":"set_auto_sleep","enabled":false,"useSleepSound":true}"#,
            1000,
        );
        assert!(has_effect(&e, |x| matches!(x, Effect::StopSleepSound)));
        assert!(!s.auto_sleep_enabled);
        assert!(!s.finish_current_track);
        assert_eq!(s.status_capsule_text(1000), "");
        assert_eq!(s.last_action.as_deref(), Some("智能关闭已关闭"));
    }

    #[test]
    fn smart_mic_permission_failure_keeps_disabled_with_action_text() {
        let mut s = SleepTimer::new();
        run(
            &mut s,
            r#"{"type":"set_auto_sleep","enabled":true,"thresholdMs":1200000,"useSleepSound":true,"micOk":false}"#,
            0,
        );
        assert!(!s.auto_sleep_enabled);
        assert!(!s.mic_monitor_active);
        assert_eq!(
            s.last_action.as_deref(),
            Some("需要麦克风权限才能使用智能关闭")
        );
    }

    #[test]
    fn desktop_idle_trigger_fades_and_pauses_once_after_threshold() {
        let mut s = SleepTimer::new();
        s.dispatch(&cmd(r#"{"type":"playback_state","playing":true,"hasTrack":true}"#), 0);
        run(
            &mut s,
            r#"{"type":"set_auto_sleep","enabled":true,"thresholdMs":0,"useSleepSound":false}"#,
            0,
        );
        assert_eq!(s.smart_status_text(), "无操作 0 分钟后自动暂停");
        let e = run(&mut s, r#"{"type":"idle_ms","idleMs":0}"#, 1000);
        assert!(s.fade.is_some());
        assert!(s.idle_triggered);
        assert_eq!(hard_pause_count(&e), 0);
        assert_eq!(
            s.last_action.as_deref(),
            Some("智能关闭：检测到已 0 分钟无操作，已自动暂停播放")
        );
        // 重复上报空闲期间只触发一次，不重置淡出。
        let e = run(&mut s, r#"{"type":"idle_ms","idleMs":60000}"#, 2000);
        assert!(e.is_empty());
        let e = run(&mut s, r#"{"type":"tick"}"#, 6000);
        assert_eq!(hard_pause_count(&e), 1);
        assert!(s.fade.is_none());
        assert!(s.auto_sleep_enabled);
    }

    #[test]
    fn idle_below_threshold_resets_trigger_latch() {
        let mut s = SleepTimer::new();
        s.dispatch(&cmd(r#"{"type":"playback_state","playing":true,"hasTrack":true}"#), 0);
        run(
            &mut s,
            r#"{"type":"set_auto_sleep","enabled":true,"thresholdMs":60000,"useSleepSound":false}"#,
            0,
        );
        run(&mut s, r#"{"type":"idle_ms","idleMs":61000}"#, 1000);
        assert!(s.fade.is_some());
        s.cancel_fade(&mut Vec::new());
        run(&mut s, r#"{"type":"idle_ms","idleMs":1000}"#, 2000);
        assert!(!s.idle_triggered);
        run(&mut s, r#"{"type":"idle_ms","idleMs":61000}"#, 3000);
        assert!(s.fade.is_some());
    }

    #[test]
    fn capsule_text_three_modes_and_forbidden_legacy_copy_absence() {
        let mut s = SleepTimer::new();
        s.dispatch(&cmd(r#"{"type":"playback_state","playing":true,"hasTrack":true}"#), 0);
        run(&mut s, r#"{"type":"start_countdown","totalMs":600000}"#, 0);
        run(&mut s, r#"{"type":"tick"}"#, 6000);
        assert_eq!(s.status_capsule_text(6000), "09:54 后自动暂停");
        run(&mut s, r#"{"type":"set_finish_current_track","value":true}"#, 6000);
        run(&mut s, r#"{"type":"tick"}"#, 600000);
        assert!(s.pending_finish_current_track);
        assert_eq!(s.status_capsule_text(600000), "播完整首歌后暂停");
        let snapshot = s.snapshot_json(600000, &[]);
        assert!(snapshot.contains("\"statusCapsuleText\":\"播完整首歌后暂停\""));

        run(
            &mut s,
            r#"{"type":"set_auto_sleep","enabled":true,"thresholdMs":1200000,"useSleepSound":false}"#,
            600000,
        );
        assert_eq!(s.status_capsule_text(600000), "无操作 20 分钟后自动暂停");
        let snapshot = s.snapshot_json(600000, &[]);
        assert!(!snapshot.contains("播完当前歌曲后自动暂停"));
        assert!(!snapshot.contains("播完整首歌再停止播放"));
    }

    #[test]
    fn remaining_time_formats_hours_and_zero() {
        assert_eq!(SleepTimer::format_remaining(0), "00:00");
        assert_eq!(SleepTimer::format_remaining(594_000), "09:54");
        assert_eq!(SleepTimer::format_remaining(3_600_000), "1:00:00");
        assert_eq!(SleepTimer::format_remaining(3_661_000), "1:01:01");
    }

    #[test]
    fn reset_and_invalid_json_do_not_panic_and_global_ffi_round_trip_works() {
        let mut s = SleepTimer::new();
        run(&mut s, r#"{"type":"start_countdown","totalMs":5000}"#, 0);
        run(&mut s, r#"{"type":"reset"}"#, 1000);
        assert!(s.countdown.is_none());
        assert!(!s.finish_current_track);
        assert!(!s.auto_sleep_enabled);

        let json = CString::new("{\"type\":\"reset\"}").unwrap();
        let ptr = sleep_timer_command(json.as_ptr(), 1234);
        assert!(!ptr.is_null());
        let snap = unsafe { CStr::from_ptr(ptr) }.to_str().unwrap().to_string();
        sleep_timer_free_string(ptr);
        assert!(snap.contains("\"ok\":true"));
        assert!(snap.contains("\"mode\":\"off\""));

        let bad = CString::new("{not-json").unwrap();
        let ptr = sleep_timer_command(bad.as_ptr(), 1234);
        assert!(!ptr.is_null());
        let snap = unsafe { CStr::from_ptr(ptr) }.to_str().unwrap().to_string();
        sleep_timer_free_string(ptr);
        assert!(snap.contains("\"ok\":false"));
        assert!(snap.contains("\"error\":"));
    }

    #[test]
    fn snapshot_contains_required_fields_and_effects_serialization() {
        let mut s = SleepTimer::new();
        let effects = run(&mut s, r#"{"type":"start_countdown","totalMs":5000}"#, 100);
        let snap = s.snapshot_json(100, &effects);
        for key in [
            "\"mode\":\"countdown\"",
            "\"countdownTotalMs\":5000",
            "\"remainingMs\":5000",
            "\"finishCurrentTrack\":false",
            "\"pendingFinishCurrentTrack\":false",
            "\"autoSleepEnabled\":false",
            "\"smartStatusText\":\"\"",
            "\"statusCapsuleText\":\"00:05 后自动暂停\"",
            "\"lastAction\":null",
            "\"fadeGain\":1.000000",
            "\"effects\":[",
            "\"type\":\"sleep_fade_apply\"",
        ] {
            assert!(snap.contains(key), "snapshot missing {key}: {snap}");
        }
    }

    #[test]
    fn elapsed_fade_matches_expected_equal_power_curve() {
        assert_eq!(equal_power_fade_gain(0.0), 1.0);
        assert!((equal_power_fade_gain(0.5) - std::f64::consts::FRAC_1_SQRT_2).abs() < 1e-9);
        assert_eq!(equal_power_fade_gain(1.0), 0.0);
        assert_eq!(equal_power_fade_gain(-1.0), 1.0);
        assert_eq!(equal_power_fade_gain(2.0), 0.0);
    }
}
