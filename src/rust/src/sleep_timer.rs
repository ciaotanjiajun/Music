//! 睡眠定时关闭唯一事实源（Rust 核心）。
//!
//! Dart `SleepTimerController` 只通过 C ABI + UTF-8 JSON 转发命令并渲染本模块返回的
//! 快照；所有倒计时截止时间、剩余时间、5 秒淡出曲线、待暂停、智能关闭声音/空闲
//! 算法和安全面板文案都在这里计算。这样三端（Windows / Linux / Android）共用同一套
//! 状态机，Dart 侧不再保留重复状态分支。
//!
//! 对外入口：
//! - `sleep_timer_command(command_json)` 发送命令并返回快照 JSON 字符串（调用方负责释放）
//! - `sleep_timer_snapshot()` 读取最新快照并取走待执行效果（调用方负责释放）
//! - `sleep_timer_free_string(ptr)` 释放上面的返回值
//!
//! 内部独占一个 `sleep-timer-tick` 定时线程驱动所有时间推进（倒计时到点、
//! 5 秒淡出、智能关闭每秒采样与空闲判定）；Flutter 只轮询快照并转发命令，
//! 不再由 Dart 递减时间或传入毫秒时间。
//! Windows 的系统空闲时长由本模块直接读取 `user32!GetLastInputInfo`；
//! Android / Linux 的应用内交互由 Flutter 上报 `user_activity` 输入事件。
//!
//! 命令 JSON 字段使用 camelCase，快照字段同样使用 camelCase；时间单位均为毫秒。

use std::collections::BTreeMap;
use std::ffi::{CStr, CString};
use std::os::raw::c_char;
use std::sync::{Mutex, MutexGuard, OnceLock};
use std::time::{Duration, SystemTime, UNIX_EPOCH};

const FADE_MS: i64 = 5_000;
const SMART_INITIAL_MS: i64 = 30 * 60 * 1000;
const SMART_MAX_MS: i64 = 60 * 60 * 1000;
const DEFAULT_IDLE_MS: i64 = 20 * 60 * 1000;
const THREAD_TICK_MS: u64 = 16;
const SMART_STEP_MS: i64 = 1_000;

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
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
enum PendingSource {
    Manual,
    SmartSound,
    SmartIdle,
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
    pending_finish_source: Option<PendingSource>,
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
    /// 智能关闭每秒逻辑步进基准（内部定时线程 / 测试 tick 共用）。
    last_smart_step_ms: Option<i64>,
    /// Android / Linux 由 Flutter 上报的最近一次应用内输入时刻。
    last_user_activity_ms: Option<i64>,
    /// 已产生但尚未随快照交付给 Flutter 的效果队列。
    pending_effects: Vec<Effect>,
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
            pending_finish_source: None,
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
            last_smart_step_ms: None,
            last_user_activity_ms: None,
            pending_effects: Vec::new(),
        }
    }

    fn reset(&mut self) {
        *self = Self::new();
    }

    fn drain_effects(&mut self) -> Vec<Effect> {
        std::mem::take(&mut self.pending_effects)
    }

    /// 把新效果并入待交付队列；淡出增益只保留最新一帧，避免 Flutter 卡顿时堆积过期帧。
    fn enqueue_effects(&mut self, effects: Vec<Effect>) {
        for effect in effects {
            match &effect {
                Effect::SleepFadeApply { .. } => {
                    self.pending_effects
                        .retain(|e| !matches!(e, Effect::SleepFadeApply { .. }));
                    self.pending_effects.push(effect);
                }
                Effect::SleepFadeCancel => {
                    self.pending_effects
                        .retain(|e| !matches!(e, Effect::SleepFadeApply { .. }));
                    self.pending_effects.push(effect);
                }
                _ => self.pending_effects.push(effect),
            }
        }
    }

    fn app_idle_ms(&self, now_ms: i64) -> Option<i64> {
        self.last_user_activity_ms
            .map(|last| (now_ms - last).max(0))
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

    fn enter_pending_finish(&mut self, source: PendingSource) {
        self.pending_finish_current_track = true;
        self.pending_finish_source = Some(source);
    }

    fn clear_pending_finish(&mut self) {
        self.pending_finish_current_track = false;
        self.pending_finish_source = None;
    }

    fn smart_pending(&self) -> bool {
        matches!(
            self.pending_finish_source,
            Some(PendingSource::SmartSound) | Some(PendingSource::SmartIdle)
        )
    }

    fn clear_smart_runtime(&mut self) {
        self.auto_sleep_enabled = false;
        self.mic_monitor_active = false;
        self.smart_remaining_ms = 0;
        self.smart_calm_seconds = 0;
        self.noise_baseline = 0.0;
        self.idle_triggered = false;
        self.last_smart_step_ms = None;
        self.last_user_activity_ms = None;
        self.pending_sound_level = None;
    }

    /// 智能关闭命中：不淡出、不立刻暂停；有正在播放的曲目就进入待暂停，
    /// 否则直接结束智能关闭并清理监听。
    fn trigger_smart_pending(&mut self, source: PendingSource, effects: &mut Vec<Effect>) {
        let had_mic = self.mic_monitor_active;
        self.mic_monitor_active = false;
        self.pending_sound_level = None;
        self.cancel_fade(effects);
        if had_mic {
            effects.push(Effect::StopSleepSound);
        }
        if self.playing && self.has_track {
            self.enter_pending_finish(source);
            self.last_action = Some("智能关闭：将播完整首歌后暂停".into());
        } else {
            self.clear_pending_finish();
            self.clear_smart_runtime();
            self.last_action = Some("智能关闭：已结束".into());
        }
    }

    fn finish_countdown_expiry(&mut self) {
        self.countdown = None;
        if self.finish_current_track && self.playing && self.has_track {
            self.enter_pending_finish(PendingSource::Manual);
            self.last_action = Some("定时关闭：将播完整首歌后暂停".into());
        } else {
            self.clear_pending_finish();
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
            self.clear_pending_finish();
            self.last_action = Some("定时关闭：时间到，已暂停播放".into());
        }
        let _ = effects;
    }

    fn tick_smart_sleep(&mut self, _now_ms: i64, effects: &mut Vec<Effect>) {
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
            self.smart_remaining_ms = 0;
            self.trigger_smart_pending(PendingSource::SmartSound, effects);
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

    /// 智能关闭每秒步进一次：内部线程每 16ms 醒来，但声音/空闲算法仍按 1 秒节奏推进。
    fn smart_step_due(&mut self, now_ms: i64) -> bool {
        match self.last_smart_step_ms {
            None => {
                self.last_smart_step_ms = Some(now_ms);
                false
            }
            Some(last) if now_ms - last >= SMART_STEP_MS => {
                self.last_smart_step_ms = Some(now_ms);
                true
            }
            Some(last) if now_ms < last => {
                self.last_smart_step_ms = Some(now_ms);
                false
            }
            _ => false,
        }
    }

    fn tick_with_idle(
        &mut self,
        now_ms: i64,
        idle_ms: Option<i64>,
        effects: &mut Vec<Effect>,
    ) {
        if self.countdown.is_some() {
            self.tick_countdown(now_ms, effects);
            self.process_fade(now_ms, effects);
            return;
        }
        if self.pending_finish_current_track {
            self.process_fade(now_ms, effects);
            return;
        }
        if self.auto_sleep_enabled {
            if self.use_sleep_sound {
                if self.mic_monitor_active && self.smart_step_due(now_ms) {
                    self.tick_smart_sleep(now_ms, effects);
                }
            } else if let Some(idle) = idle_ms {
                if self.smart_step_due(now_ms) {
                    self.report_idle(Some(idle), now_ms, effects);
                }
            }
        }
        self.process_fade(now_ms, effects);
    }

    fn tick(&mut self, now_ms: i64, effects: &mut Vec<Effect>) {
        self.tick_with_idle(now_ms, None, effects);
    }

    /// 内部定时线程每 16ms 调用一次：自行采样平台空闲时长并推进状态机。
    fn thread_tick(&mut self, now_ms: i64, effects: &mut Vec<Effect>) {
        let idle = if self.auto_sleep_enabled
            && !self.use_sleep_sound
            && self.playing
            && self.countdown.is_none()
            && !self.pending_finish_current_track
        {
            match system_idle_ms() {
                Some(system_idle) => Some(system_idle),
                None => self.app_idle_ms(now_ms),
            }
        } else {
            None
        };
        self.tick_with_idle(now_ms, idle, effects);
    }

    fn dispatch(&mut self, command: &JsonValue, now_ms: i64) -> Vec<Effect> {
        let mut effects = Vec::new();
        let Some(kind) = command.get_str("type") else {
            return effects;
        };
        match kind {
            "reset" => {
                let had_fade = self.fade.is_some();
                let had_mic = self.mic_monitor_active;
                self.reset();
                if had_fade {
                    effects.push(Effect::SleepFadeCancel);
                }
                if had_mic {
                    effects.push(Effect::StopSleepSound);
                }
            }
            "tick" => {
                self.tick(now_ms, &mut effects);
            }
            "start_countdown" => {
                let total = command.get_i64("totalMs").unwrap_or(0).max(0);
                self.cancel_fade(&mut effects);
                self.clear_pending_finish();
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
                self.clear_pending_finish();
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
                self.set_auto_sleep(command, now_ms, &mut effects);
            }
            "track_completed" => {
                if self.pending_finish_current_track {
                    let source = self.pending_finish_source.unwrap_or(PendingSource::Manual);
                    self.clear_pending_finish();
                    self.countdown = None;
                    self.fade = None;
                    self.pending_sound_level = None;
                    if matches!(source, PendingSource::SmartSound | PendingSource::SmartIdle) {
                        self.clear_smart_runtime();
                        self.last_action = Some("智能关闭：已播完当前歌曲，暂停播放".into());
                    } else {
                        self.last_action = Some("定时关闭：已播完当前歌曲，暂停播放".into());
                    }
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
            "user_activity" => {
                self.last_user_activity_ms = Some(now_ms);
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
        // 智能关闭固定遵循「播完整首歌再暂停」，底部勾选项锁定且不可改写手动偏好。
        if self.auto_sleep_enabled {
            return;
        }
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
        } else if self.pending_finish_current_track
            && self.pending_finish_source == Some(PendingSource::Manual)
        {
            self.clear_pending_finish();
            if self.last_action.as_deref() == Some("定时关闭：将播完整首歌后暂停") {
                self.last_action = None;
            }
        }
        // 倒计时仍在进行且刚取消勾选时，到点前若不足 5 秒，让 tick 负责开始淡出；
        // 不在这里自行扣减时间，保持所有时间判断只在 tick / 命令传入的 now_ms。
    }

    fn set_auto_sleep(
        &mut self,
        command: &JsonValue,
        now_ms: i64,
        effects: &mut Vec<Effect>,
    ) {
        if let Some(ms) = command.get_i64("thresholdMs") {
            self.idle_threshold_ms = ms.max(0);
        }
        let enabled = command.get_bool("enabled").unwrap_or(false);
        let use_sleep_sound = command.get_bool("useSleepSound").unwrap_or(self.use_sleep_sound);
        let mic_ok = command.get_bool("micOk").unwrap_or(false);
        let was_mic = self.mic_monitor_active;
        self.use_sleep_sound = use_sleep_sound;
        if !enabled {
            let had_smart_pending = self.smart_pending();
            self.auto_sleep_enabled = false;
            self.mic_monitor_active = false;
            self.smart_remaining_ms = 0;
            self.smart_calm_seconds = 0;
            self.noise_baseline = 0.0;
            self.idle_triggered = false;
            self.last_smart_step_ms = None;
            self.last_user_activity_ms = None;
            self.pending_sound_level = None;
            // 只取消智能来源的待暂停；手动倒计时产生的待暂停与手动勾选偏好保持不变。
            if had_smart_pending {
                self.clear_pending_finish();
            }
            self.last_action = Some("智能关闭已关闭".into());
            if was_mic {
                effects.push(Effect::StopSleepSound);
            }
            return;
        }

        // 智能关闭接管面板：取消手动倒计时与淡出；不改写手动勾选偏好与手动待暂停。
        self.cancel_fade(effects);
        self.countdown = None;
        if self.smart_pending() {
            self.clear_pending_finish();
        }
        self.idle_triggered = false;
        self.smart_remaining_ms = SMART_INITIAL_MS;
        self.smart_calm_seconds = 0;
        self.noise_baseline = 0.0;
        self.pending_sound_level = None;
        self.last_smart_step_ms = Some(now_ms);
        self.last_user_activity_ms = Some(now_ms);
        if use_sleep_sound {
            if !mic_ok {
                self.auto_sleep_enabled = false;
                self.mic_monitor_active = false;
                self.last_action = Some("需要麦克风权限才能使用智能关闭".into());
                if was_mic {
                    effects.push(Effect::StopSleepSound);
                }
                return;
            }
            self.auto_sleep_enabled = true;
            self.mic_monitor_active = true;
            self.last_action = Some("智能关闭已开启，请把手机放在枕边".into());
        } else {
            self.auto_sleep_enabled = true;
            self.mic_monitor_active = false;
            if was_mic {
                effects.push(Effect::StopSleepSound);
            }
            self.last_action = Some(format!(
                "智能关闭已开启：{} 分钟无操作将自动暂停",
                self.idle_threshold_ms / 60_000
            ));
        }
    }

    fn user_transport_action(&mut self, effects: &mut Vec<Effect>) {
        if self.pending_finish_current_track {
            let source = self.pending_finish_source.unwrap_or(PendingSource::Manual);
            self.clear_pending_finish();
            if matches!(
                self.last_action.as_deref(),
                Some("定时关闭：将播完整首歌后暂停") | Some("智能关闭：将播完整首歌后暂停")
            ) {
                self.last_action = None;
            }
            if matches!(source, PendingSource::SmartSound | PendingSource::SmartIdle) {
                // 用户主动暂停/切歌/拖动进度取消智能来源的待暂停后，
                // 本轮智能关闭一并结束，避免残留半开启状态。
                let had_mic = self.mic_monitor_active;
                self.clear_smart_runtime();
                if had_mic {
                    effects.push(Effect::StopSleepSound);
                }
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

    fn report_idle(&mut self, idle_ms: Option<i64>, _now_ms: i64, effects: &mut Vec<Effect>) {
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
            self.trigger_smart_pending(PendingSource::SmartIdle, effects);
        } else {
            self.idle_triggered = false;
        }
    }

    fn smart_status_text(&self) -> String {
        if !self.auto_sleep_enabled {
            return String::new();
        }
        if self.smart_pending() {
            return "播完整首歌后暂停".into();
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
        if self.pending_finish_current_track {
            return "播完整首歌后暂停".into();
        }
        if self.auto_sleep_enabled {
            return self.smart_status_text();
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
        if let Some(effect) = effects
            .iter()
            .rev()
            .find(|e| matches!(e, Effect::SleepFadeApply { .. }))
        {
            if let Effect::SleepFadeApply { gain, .. } = effect {
                return gain.clamp(0.0, 1.0);
            }
        }
        1.0
    }

    /// 取走待交付效果并生成快照；淡出进行中时保证本帧带最新增益效果。
    fn take_snapshot_json(&mut self, now_ms: i64) -> String {
        let mut effects = self.drain_effects();
        if let Some(fade) = self.fade {
            let has_apply = effects
                .iter()
                .any(|e| matches!(e, Effect::SleepFadeApply { .. }));
            if !has_apply {
                effects.push(Effect::SleepFadeApply {
                    gain: fade_gain_at(&fade, now_ms),
                    active: true,
                });
            }
        }
        self.snapshot_json(now_ms, &effects)
    }

    fn panel_hint_text(&self, now_ms: i64) -> String {
        if self.pending_finish_current_track {
            return "播完整首歌后暂停".into();
        }
        if self.auto_sleep_enabled {
            return String::new();
        }
        if self.countdown.is_some() {
            return format!(
                "剩余 {} 后自动暂停播放",
                Self::format_remaining(self.remaining_ms(now_ms))
            );
        }
        "选择时长立即开始计时，到点自动暂停".into()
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
        let smart = self.auto_sleep_enabled;
        let panel_mode = if smart { "smart" } else { "manual" };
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
                "\"panelMode\":\"{}\",",
                "\"showTimeCard\":{},",
                "\"showSmartGuide\":{},",
                "\"showFinishOption\":{},",
                "\"panelHintText\":{},",
                "\"countdownTotalMs\":{},",
                "\"remainingMs\":{},",
                "\"finishCurrentTrack\":{},",
                "\"finishCurrentTrackLocked\":{},",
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
            panel_mode,
            !smart,
            smart,
            true,
            json_escape(&self.panel_hint_text(now_ms)),
            total,
            remaining,
            self.finish_current_track || smart,
            smart,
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

// ---------------------------------------------------------------- 时间与平台空闲

fn now_unix_ms() -> i64 {
    SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .map(|d| d.as_millis() as i64)
        .unwrap_or(0)
}

/// Windows 系统级空闲时长：直接读取 `user32!GetLastInputInfo`，Dart 不再 FFI 调 user32。
#[cfg(windows)]
fn system_idle_ms() -> Option<i64> {
    #[repr(C)]
    struct LastInputInfo {
        cb_size: u32,
        dw_time: u32,
    }
    #[allow(non_snake_case)]
    #[link(name = "user32")]
    extern "system" {
        fn GetLastInputInfo(info: *mut LastInputInfo) -> i32;
    }
    #[allow(non_snake_case)]
    #[link(name = "kernel32")]
    extern "system" {
        fn GetTickCount() -> u32;
    }
    let mut info = LastInputInfo {
        cb_size: std::mem::size_of::<LastInputInfo>() as u32,
        dw_time: 0,
    };
    let ok = unsafe { GetLastInputInfo(&mut info) };
    if ok == 0 {
        return None;
    }
    let tick = unsafe { GetTickCount() };
    Some(tick.wrapping_sub(info.dw_time) as i64)
}

#[cfg(not(windows))]
fn system_idle_ms() -> Option<i64> {
    None
}

// ---------------------------------------------------------------- C ABI

static SLEEP_TIMER: OnceLock<Mutex<SleepTimer>> = OnceLock::new();
static TIMER_THREAD: OnceLock<()> = OnceLock::new();

fn lock_state() -> MutexGuard<'static, SleepTimer> {
    match SLEEP_TIMER
        .get_or_init(|| Mutex::new(SleepTimer::new()))
        .lock()
    {
        Ok(g) => g,
        Err(poisoned) => poisoned.into_inner(),
    }
}

fn ensure_timer_thread() {
    TIMER_THREAD.get_or_init(|| {
        let _ = std::thread::Builder::new()
            .name("sleep-timer-tick".into())
            .spawn(|| loop {
                std::thread::sleep(Duration::from_millis(THREAD_TICK_MS));
                let now = now_unix_ms();
                let mut state = lock_state();
                let mut effects = Vec::new();
                state.thread_tick(now, &mut effects);
                state.enqueue_effects(effects);
            });
    });
}

fn global_state() -> &'static Mutex<SleepTimer> {
    ensure_timer_thread();
    SLEEP_TIMER.get_or_init(|| Mutex::new(SleepTimer::new()))
}

fn process_command_json(command_json: &str) -> String {
    let now_ms = now_unix_ms();
    let mut state = match global_state().lock() {
        Ok(g) => g,
        Err(poisoned) => poisoned.into_inner(),
    };
    match parse_json(command_json) {
        Ok(command) => {
            let effects = state.dispatch(&command, now_ms);
            state.enqueue_effects(effects);
            state.take_snapshot_json(now_ms)
        }
        Err(err) => {
            let snapshot = state.take_snapshot_json(now_ms);
            // 附上解析错误字段，保持原快照主体结构可用。
            let prefix = format!("{{\"ok\":false,\"error\":{}", json_escape(&err));
            let rest = snapshot.trim_start_matches('{');
            format!("{prefix},{rest}")
        }
    }
}

fn process_snapshot_json() -> String {
    let now_ms = now_unix_ms();
    let mut state = match global_state().lock() {
        Ok(g) => g,
        Err(poisoned) => poisoned.into_inner(),
    };
    state.take_snapshot_json(now_ms)
}

fn to_c_string(result: String) -> *mut c_char {
    // CString::new 失败时把 NUL 去掉；快照内容不应含 NUL。
    let normalized = result.replace('\0', "");
    CString::new(normalized)
        .map(CString::into_raw)
        .unwrap_or(std::ptr::null_mut())
}

/// 睡眠定时统一命令入口。
///
/// `command_json` 为 UTF-8、null 结尾的命令 JSON；所有时间基准由 Rust 内部
/// 定时线程与系统时钟提供。返回快照 JSON（UTF-8 字符串，必须通过
/// [`sleep_timer_free_string`] 释放），其中 `effects` 为本轮新增待执行效果。
/// 任何异常都会返回带 `ok:false` 的 JSON，绝不跨越 FFI 边界 panic。
#[no_mangle]
pub extern "C" fn sleep_timer_command(command_json: *const c_char) -> *mut c_char {
    let result = std::panic::catch_unwind(|| {
        if command_json.is_null() {
            return "{\"ok\":false,\"error\":\"command_json is null\"}".to_string();
        }
        let input = match unsafe { CStr::from_ptr(command_json) }.to_str() {
            Ok(s) => s,
            Err(_) => return "{\"ok\":false,\"error\":\"command_json is not utf-8\"}".to_string(),
        };
        process_command_json(input)
    })
    .unwrap_or_else(|_| "{\"ok\":false,\"error\":\"panic in sleep_timer_command\"}".to_string());
    to_c_string(result)
}

/// 读取当前睡眠定时快照并取走 Rust 产生的待执行效果列表。
///
/// 返回 UTF-8 JSON 字符串，必须通过 [`sleep_timer_free_string`] 释放。
#[no_mangle]
pub extern "C" fn sleep_timer_snapshot() -> *mut c_char {
    let result = std::panic::catch_unwind(process_snapshot_json)
        .unwrap_or_else(|_| "{\"ok\":false,\"error\":\"panic in sleep_timer_snapshot\"}".to_string());
    to_c_string(result)
}

/// 释放 [`sleep_timer_command`] / [`sleep_timer_snapshot`] 返回的字符串指针；
/// 传 null 安全无操作。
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
        let effects = state.dispatch(&c, now);
        state.enqueue_effects(effects);
        state.drain_effects()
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

    static FFI_TEST_LOCK: Mutex<()> = Mutex::new(());

    fn ffi_command(json: &str) -> String {
        let input = CString::new(json).unwrap();
        let ptr = sleep_timer_command(input.as_ptr());
        assert!(!ptr.is_null());
        let out = unsafe { CStr::from_ptr(ptr) }.to_str().unwrap().to_string();
        sleep_timer_free_string(ptr);
        out
    }

    fn ffi_snapshot() -> String {
        let ptr = sleep_timer_snapshot();
        assert!(!ptr.is_null());
        let out = unsafe { CStr::from_ptr(ptr) }.to_str().unwrap().to_string();
        sleep_timer_free_string(ptr);
        out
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
        assert!(s.pending_finish_current_track);
        assert_eq!(s.pending_finish_source, Some(PendingSource::Manual));
        assert!(s.auto_sleep_enabled);
        assert!(s.finish_current_track);
        assert_eq!(s.status_capsule_text(5100), "播完整首歌后暂停");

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
    fn smart_sleep_sound_trigger_enters_pending_pauses_once_at_track_end_without_fade() {
        let mut s = SleepTimer::new();
        s.dispatch(&cmd(r#"{"type":"playback_state","playing":true,"hasTrack":true}"#), 0);
        run(&mut s, r#"{"type":"set_finish_current_track","value":true}"#, 0);
        let e = run(
            &mut s,
            r#"{"type":"set_auto_sleep","enabled":true,"thresholdMs":1200000,"useSleepSound":true,"micOk":true}"#,
            0,
        );
        assert!(!has_effect(&e, |x| matches!(x, Effect::HardPause)));
        assert!(s.auto_sleep_enabled);
        assert!(s.mic_monitor_active);
        // 手动勾选偏好不被智能关闭改写；快照中显示为固定选中且锁定。
        assert!(s.finish_current_track);
        let snap = s.snapshot_json(0, &[]);
        assert!(snap.contains("\"showFinishOption\":true"), "{snap}");
        assert!(snap.contains("\"finishCurrentTrack\":true"), "{snap}");
        assert!(snap.contains("\"finishCurrentTrackLocked\":true"), "{snap}");
        assert_eq!(s.status_capsule_text(0), "正在监测睡眠声音…");

        run(&mut s, r#"{"type":"debug_set_smart_remaining","remainingMs":1000}"#, 0);
        run(&mut s, r#"{"type":"sound_level","level":0.01}"#, 1000);
        let e = run(&mut s, r#"{"type":"tick"}"#, 1000);
        assert!(has_effect(&e, |x| matches!(x, Effect::StopSleepSound)));
        assert!(!has_effect(&e, |x| matches!(x, Effect::SleepFadeApply { .. })));
        assert!(s.fade.is_none());
        assert_eq!(hard_pause_count(&e), 0);
        assert!(s.pending_finish_current_track);
        assert_eq!(s.pending_finish_source, Some(PendingSource::SmartSound));
        assert!(s.auto_sleep_enabled);
        assert!(!s.mic_monitor_active);
        assert_eq!(
            s.last_action.as_deref(),
            Some("智能关闭：将播完整首歌后暂停")
        );
        assert_eq!(s.status_capsule_text(1000), "播完整首歌后暂停");

        // 待暂停期间重复 tick 不得重复发 StopSleepSound，也不得淡出或立刻暂停。
        let e = run(&mut s, r#"{"type":"tick"}"#, 6000);
        assert!(!has_effect(&e, |x| matches!(x, Effect::StopSleepSound)));
        assert!(!has_effect(&e, |x| matches!(x, Effect::HardPause)));
        assert!(s.fade.is_none());

        let e = run(&mut s, r#"{"type":"track_completed"}"#, 6100);
        assert_eq!(hard_pause_count(&e), 1);
        assert!(has_effect(&e, |x| matches!(x, Effect::SeekZero)));
        assert!(!s.pending_finish_current_track);
        assert!(!s.auto_sleep_enabled);
        assert!(!s.mic_monitor_active);
        assert_eq!(s.smart_remaining_ms, 0);
        assert_eq!(s.smart_calm_seconds, 0);
        assert!(!s.idle_triggered);
        assert!(s.finish_current_track);
        assert_eq!(
            s.last_action.as_deref(),
            Some("智能关闭：已播完当前歌曲，暂停播放")
        );
        assert_eq!(s.status_capsule_text(6100), "");
        let after = s.snapshot_json(6100, &[]);
        assert!(after.contains("\"showFinishOption\":true"), "{after}");
        assert!(after.contains("\"finishCurrentTrack\":true"), "{after}");
        assert!(after.contains("\"finishCurrentTrackLocked\":false"), "{after}");
        let e = run(&mut s, r#"{"type":"tick"}"#, 12000);
        assert_eq!(hard_pause_count(&e), 0);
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
    fn desktop_idle_trigger_enters_pending_and_pauses_once_at_track_end() {
        let mut s = SleepTimer::new();
        s.dispatch(&cmd(r#"{"type":"playback_state","playing":true,"hasTrack":true}"#), 0);
        run(
            &mut s,
            r#"{"type":"set_auto_sleep","enabled":true,"thresholdMs":0,"useSleepSound":false}"#,
            0,
        );
        assert_eq!(s.smart_status_text(), "无操作 0 分钟后自动暂停");
        let e = run(&mut s, r#"{"type":"idle_ms","idleMs":0}"#, 1000);
        assert!(s.fade.is_none());
        assert!(s.pending_finish_current_track);
        assert_eq!(s.pending_finish_source, Some(PendingSource::SmartIdle));
        assert!(s.idle_triggered);
        assert!(!has_effect(&e, |x| matches!(x, Effect::HardPause)));
        assert!(!has_effect(&e, |x| matches!(x, Effect::SleepFadeApply { .. })));
        assert_eq!(hard_pause_count(&e), 0);
        assert_eq!(
            s.last_action.as_deref(),
            Some("智能关闭：将播完整首歌后暂停")
        );
        assert_eq!(s.status_capsule_text(1000), "播完整首歌后暂停");
        // 重复上报空闲期间只触发一次，不淡出也不立刻暂停。
        let e = run(&mut s, r#"{"type":"idle_ms","idleMs":60000}"#, 2000);
        assert!(e.is_empty());
        let e = run(&mut s, r#"{"type":"tick"}"#, 6000);
        assert!(e.is_empty());
        assert_eq!(hard_pause_count(&e), 0);
        let e = run(&mut s, r#"{"type":"track_completed"}"#, 6100);
        assert_eq!(hard_pause_count(&e), 1);
        assert!(has_effect(&e, |x| matches!(x, Effect::SeekZero)));
        assert!(s.fade.is_none());
        assert!(!s.pending_finish_current_track);
        assert!(!s.auto_sleep_enabled);
        assert!(!s.mic_monitor_active);
        assert!(!s.idle_triggered);
        assert_eq!(s.smart_remaining_ms, 0);
        assert_eq!(s.smart_calm_seconds, 0);
        assert_eq!(
            s.last_action.as_deref(),
            Some("智能关闭：已播完当前歌曲，暂停播放")
        );
        let after = run(&mut s, r#"{"type":"idle_ms","idleMs":60000}"#, 7000);
        assert!(after.is_empty());
    }

    #[test]
    fn idle_below_threshold_does_not_trigger_and_repeated_idle_does_not_duplicate() {
        let mut s = SleepTimer::new();
        s.dispatch(&cmd(r#"{"type":"playback_state","playing":true,"hasTrack":true}"#), 0);
        run(
            &mut s,
            r#"{"type":"set_auto_sleep","enabled":true,"thresholdMs":60000,"useSleepSound":false}"#,
            0,
        );
        let e = run(&mut s, r#"{"type":"idle_ms","idleMs":30000}"#, 1000);
        assert!(e.is_empty());
        assert!(!s.pending_finish_current_track);
        assert!(!s.idle_triggered);
        assert!(s.auto_sleep_enabled);
        let e = run(&mut s, r#"{"type":"idle_ms","idleMs":61000}"#, 2000);
        assert!(s.pending_finish_current_track);
        assert_eq!(s.pending_finish_source, Some(PendingSource::SmartIdle));
        assert!(s.fade.is_none());
        assert_eq!(hard_pause_count(&e), 0);
        let e = run(&mut s, r#"{"type":"idle_ms","idleMs":61000}"#, 3000);
        assert!(e.is_empty());
        assert_eq!(hard_pause_count(&e), 0);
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

        // 先取消手动待暂停，再验证智能关闭文案与布局字段。
        run(&mut s, r#"{"type":"cancel"}"#, 600000);
        run(
            &mut s,
            r#"{"type":"set_auto_sleep","enabled":true,"thresholdMs":1200000,"useSleepSound":false}"#,
            600000,
        );
        assert_eq!(s.status_capsule_text(600000), "无操作 20 分钟后自动暂停");
        let snapshot = s.snapshot_json(600000, &[]);
        assert!(!snapshot.contains("播完当前歌曲后自动暂停"));
        assert!(!snapshot.contains("播完整首歌再停止播放"));
        assert!(snapshot.contains("\"showFinishOption\":true"), "{snapshot}");
        assert!(snapshot.contains("\"finishCurrentTrackLocked\":true"), "{snapshot}");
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
        let _ffi_guard = FFI_TEST_LOCK.lock().unwrap_or_else(|e| e.into_inner());
        let mut s = SleepTimer::new();
        run(&mut s, r#"{"type":"start_countdown","totalMs":5000}"#, 0);
        let e = run(&mut s, r#"{"type":"reset"}"#, 1000);
        assert!(has_effect(&e, |x| matches!(x, Effect::SleepFadeCancel)));
        assert!(s.countdown.is_none());
        assert!(!s.finish_current_track);
        assert!(!s.auto_sleep_enabled);

        let snap = ffi_command(r#"{"type":"reset"}"#);
        assert!(snap.contains("\"ok\":true"));
        assert!(snap.contains("\"mode\":\"off\""));
        assert!(snap.contains("\"panelMode\":\"manual\""));

        let bad = ffi_command("{not-json");
        assert!(bad.contains("\"ok\":false"));
        assert!(bad.contains("\"error\":"));
    }

    #[test]
    fn global_ffi_snapshot_and_internal_timer_thread_drive_countdown_and_fade() {
        let _ffi_guard = FFI_TEST_LOCK.lock().unwrap_or_else(|e| e.into_inner());
        let started = ffi_command(r#"{"type":"start_countdown","totalMs":600000}"#);
        assert!(started.contains("\"mode\":\"countdown\""), "{started}");
        assert!(started.contains("\"remainingMs\":600000"), "{started}");
        assert!(started.contains("\"statusCapsuleText\":\"10:00 后自动暂停\""), "{started}");

        std::thread::sleep(Duration::from_millis(140));
        let polled = ffi_snapshot();
        assert!(polled.contains("\"mode\":\"countdown\""), "{polled}");
        assert!(!polled.contains("\"remainingMs\":600000"), "{polled}");

        // 不调用任何 tick 命令：内部定时线程必须自行推进 5 秒内淡出并在到点后 hard_pause。
        let short = ffi_command(r#"{"type":"start_countdown","totalMs":350}"#);
        assert!(short.contains("\"fadeActive\":true"), "{short}");
        std::thread::sleep(Duration::from_millis(520));
        let done = ffi_snapshot();
        assert!(done.contains("\"mode\":\"off\""), "{done}");
        assert!(done.contains("\"fadeActive\":false"), "{done}");
        assert!(done.contains("\"type\":\"hard_pause\""), "{done}");
        assert!(done.contains("\"fadeGain\":0.000000"), "{done}");
        assert!(!done.contains("播完当前歌曲后自动暂停"), "{done}");

        let reset = ffi_command(r#"{"type":"reset"}"#);
        assert!(reset.contains("\"mode\":\"off\""), "{reset}");
    }

    #[test]
    fn user_activity_updates_app_idle_and_internal_idle_step_triggers_smart_sleep() {
        let mut s = SleepTimer::new();
        s.dispatch(
            &cmd(r#"{"type":"playback_state","playing":true,"hasTrack":true}"#),
            0,
        );
        run(
            &mut s,
            r#"{"type":"set_auto_sleep","enabled":true,"thresholdMs":10000,"useSleepSound":false}"#,
            0,
        );
        assert_eq!(s.app_idle_ms(3000), Some(3000));
        run(&mut s, r#"{"type":"user_activity"}"#, 3000);
        assert_eq!(s.last_user_activity_ms, Some(3000));
        assert_eq!(s.app_idle_ms(7000), Some(4000));

        let idle = s.app_idle_ms(7000);
        let mut fx = Vec::new();
        s.tick_with_idle(7000, idle, &mut fx);
        assert!(s.fade.is_none());
        assert!(!s.idle_triggered);

        let idle = s.app_idle_ms(14000);
        let mut fx = Vec::new();
        s.tick_with_idle(14000, idle, &mut fx);
        assert!(s.fade.is_none());
        assert!(s.pending_finish_current_track);
        assert_eq!(s.pending_finish_source, Some(PendingSource::SmartIdle));
        assert!(s.idle_triggered);
        assert!(!has_effect(&fx, |x| matches!(
            x,
            Effect::SleepFadeApply { .. }
        )));
        assert!(!has_effect(&fx, |x| matches!(x, Effect::HardPause)));
        assert!(s.auto_sleep_enabled);
        assert!(!s.mic_monitor_active);
        assert_eq!(s.status_capsule_text(14000), "播完整首歌后暂停");
    }

    #[test]
    fn snapshot_contains_required_fields_and_effects_serialization() {
        let mut s = SleepTimer::new();
        let effects = run(&mut s, r#"{"type":"start_countdown","totalMs":5000}"#, 100);
        let snap = s.snapshot_json(100, &effects);
        for key in [
            "\"mode\":\"countdown\"",
            "\"panelMode\":\"manual\"",
            "\"showTimeCard\":true",
            "\"showSmartGuide\":false",
            "\"showFinishOption\":true",
            "\"panelHintText\":\"剩余 00:05 后自动暂停播放\"",
            "\"countdownTotalMs\":5000",
            "\"remainingMs\":5000",
            "\"finishCurrentTrack\":false",
            "\"finishCurrentTrackLocked\":false",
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
    fn disabling_smart_cancels_only_smart_pending_and_restores_manual_preference() {
        fn manual_pending_state() -> SleepTimer {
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

        // 关闭智能关闭（未开启）不得误取消手动倒计时产生的待暂停与手动勾选。
        let mut s = manual_pending_state();
        let e = run(&mut s, r#"{"type":"set_auto_sleep","enabled":false}"#, 5100);
        assert!(e.is_empty());
        assert!(s.pending_finish_current_track);
        assert_eq!(s.pending_finish_source, Some(PendingSource::Manual));
        assert!(s.finish_current_track);
        assert_eq!(s.status_capsule_text(5100), "播完整首歌后暂停");
        let snap = s.snapshot_json(5100, &[]);
        assert!(snap.contains("\"showFinishOption\":true"), "{snap}");
        assert!(snap.contains("\"finishCurrentTrack\":true"), "{snap}");
        assert!(snap.contains("\"finishCurrentTrackLocked\":false"), "{snap}");
        let e = run(&mut s, r#"{"type":"track_completed"}"#, 5200);
        assert_eq!(hard_pause_count(&e), 1);
        assert!(has_effect(&e, |x| matches!(x, Effect::SeekZero)));
        assert_eq!(
            s.last_action.as_deref(),
            Some("定时关闭：已播完当前歌曲，暂停播放")
        );

        // 关闭智能关闭必须取消智能来源的待暂停。
        let mut s = SleepTimer::new();
        s.dispatch(
            &cmd(r#"{"type":"playback_state","playing":true,"hasTrack":true}"#),
            0,
        );
        run(
            &mut s,
            r#"{"type":"set_auto_sleep","enabled":true,"thresholdMs":0,"useSleepSound":false}"#,
            0,
        );
        run(&mut s, r#"{"type":"idle_ms","idleMs":0}"#, 1000);
        assert!(s.pending_finish_current_track);
        assert_eq!(s.pending_finish_source, Some(PendingSource::SmartIdle));
        let e = run(&mut s, r#"{"type":"set_auto_sleep","enabled":false}"#, 1100);
        assert!(!s.pending_finish_current_track);
        assert!(!s.auto_sleep_enabled);
        assert!(!s.mic_monitor_active);
        assert!(!s.idle_triggered);
        assert_eq!(s.last_action.as_deref(), Some("智能关闭已关闭"));
        assert_eq!(s.status_capsule_text(1100), "");
        let e2 = run(&mut s, r#"{"type":"track_completed"}"#, 1200);
        assert!(!has_effect(&e, |x| matches!(x, Effect::HardPause)));
        assert!(e2.is_empty());

        // 智能关闭锁定底部选项，但不改写用户原先的手动勾选状态。
        let mut s = SleepTimer::new();
        s.dispatch(
            &cmd(r#"{"type":"playback_state","playing":true,"hasTrack":true}"#),
            0,
        );
        assert!(!s.finish_current_track);
        run(
            &mut s,
            r#"{"type":"set_auto_sleep","enabled":true,"thresholdMs":1200000,"useSleepSound":false}"#,
            0,
        );
        let snap = s.snapshot_json(0, &[]);
        assert!(snap.contains("\"showFinishOption\":true"), "{snap}");
        assert!(snap.contains("\"finishCurrentTrack\":true"), "{snap}");
        assert!(snap.contains("\"finishCurrentTrackLocked\":true"), "{snap}");
        run(&mut s, r#"{"type":"toggle_finish_current_track"}"#, 1000);
        run(&mut s, r#"{"type":"set_finish_current_track","value":false}"#, 1000);
        assert!(!s.finish_current_track);
        assert!(s.snapshot_json(1000, &[]).contains("\"finishCurrentTrack\":true"));
        run(&mut s, r#"{"type":"set_auto_sleep","enabled":false}"#, 2000);
        assert!(!s.auto_sleep_enabled);
        assert!(!s.finish_current_track);
        let snap = s.snapshot_json(2000, &[]);
        assert!(snap.contains("\"showFinishOption\":true"), "{snap}");
        assert!(snap.contains("\"finishCurrentTrack\":false"), "{snap}");
        assert!(snap.contains("\"finishCurrentTrackLocked\":false"), "{snap}");
    }

    #[test]
    fn smart_trigger_without_track_ends_silently_and_clears_monitoring() {
        let mut s = SleepTimer::new();
        s.dispatch(&cmd(r#"{"type":"playback_state","playing":true,"hasTrack":false}"#), 0);
        run(
            &mut s,
            r#"{"type":"set_auto_sleep","enabled":true,"thresholdMs":1200000,"useSleepSound":true,"micOk":true}"#,
            0,
        );
        run(&mut s, r#"{"type":"debug_set_smart_remaining","remainingMs":1000}"#, 0);
        run(&mut s, r#"{"type":"sound_level","level":0.01}"#, 1000);
        let e = run(&mut s, r#"{"type":"tick"}"#, 1000);
        assert!(has_effect(&e, |x| matches!(x, Effect::StopSleepSound)));
        assert!(!has_effect(&e, |x| matches!(x, Effect::HardPause)));
        assert!(!s.pending_finish_current_track);
        assert!(!s.auto_sleep_enabled);
        assert!(!s.mic_monitor_active);
        assert_eq!(s.smart_remaining_ms, 0);
        assert_eq!(s.smart_calm_seconds, 0);
        assert!(!s.idle_triggered);
        assert!(s.fade.is_none());
        assert_eq!(s.last_action.as_deref(), Some("智能关闭：已结束"));

        let mut s = SleepTimer::new();
        s.dispatch(&cmd(r#"{"type":"playback_state","playing":true,"hasTrack":false}"#), 0);
        run(
            &mut s,
            r#"{"type":"set_auto_sleep","enabled":true,"thresholdMs":0,"useSleepSound":false}"#,
            0,
        );
        let e = run(&mut s, r#"{"type":"idle_ms","idleMs":0}"#, 1000);
        assert!(e.is_empty());
        assert!(!s.pending_finish_current_track);
        assert!(!s.auto_sleep_enabled);
        assert!(!s.idle_triggered);
        assert_eq!(s.last_action.as_deref(), Some("智能关闭：已结束"));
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
