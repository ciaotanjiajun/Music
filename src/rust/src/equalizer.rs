//! 均衡器纯规则：10 段 ISO 频率、增益夹取、预设匹配、持久化编解码与
//! mpv `lavfi` 滤镜串生成。业务规则唯一实现，Flutter 仅做展示与桥接。

use serde_json::{json, Value};

pub const FREQUENCIES: [i64; 10] = [31, 62, 125, 250, 500, 1000, 2000, 4000, 8000, 16000];
pub const PRESETS: [(&str, &str, [i64; 10]); 9] = [
    ("default", "默认", [0, 0, 0, 0, 0, 0, 0, 0, 0, 0]),
    ("pop", "流行", [-1, 0, 2, 4, 5, 4, 3, 1, 0, -1]),
    ("rock", "摇滚", [5, 4, 2, 0, -1, -1, 0, 2, 4, 5]),
    ("jazz", "爵士", [3, 2, 1, 2, 3, 4, 3, 2, 1, 2]),
    ("classical", "古典", [4, 3, 2, 0, -1, -1, 0, 2, 3, 4]),
    ("vocal", "人声", [-3, -2, -1, 1, 4, 5, 4, 3, 1, 0]),
    ("bass", "低音增强", [8, 7, 5, 3, 1, 0, 0, 0, 0, 0]),
    ("treble", "高音增强", [0, 0, 0, 0, 0, 1, 3, 5, 7, 8]),
    ("electronic", "电子", [5, 4, 1, 0, -2, 2, 1, 3, 5, 6]),
];

/// 单段增益夹取：非数字、NaN、无穷回落到 0，并四舍五入截断到 ±12。
pub fn clamp_gain(raw: Option<&Value>) -> i64 {
    let Some(v) = raw else { return 0 };
    let Some(n) = v.as_f64() else { return 0 };
    if !n.is_finite() {
        return 0;
    }
    (n.round() as i64).clamp(-12, 12)
}

/// 归一化成固定 10 段整数增益，缺段补 0。
pub fn normalize_gains(raw: Option<&Value>) -> [i64; 10] {
    let mut out = [0i64; 10];
    if let Some(arr) = raw.and_then(|v| v.as_array()) {
        for (i, item) in arr.iter().take(10).enumerate() {
            out[i] = clamp_gain(Some(item));
        }
    }
    out
}

pub fn label(frequency: i64) -> String {
    if frequency >= 1000 && frequency % 1000 == 0 {
        format!("{}k", frequency / 1000)
    } else {
        format!("{}", frequency)
    }
}

pub fn preset_by_id(id: &str) -> (&'static str, &'static str, [i64; 10]) {
    PRESETS
        .iter()
        .find(|p| p.0 == id)
        .copied()
        .unwrap_or(PRESETS[0])
}

pub fn match_preset(gains: &[i64; 10]) -> &'static str {
    PRESETS
        .iter()
        .find(|p| &p.2 == gains)
        .map(|p| p.0)
        .unwrap_or("custom")
}

pub fn signed(gain: i64) -> String {
    let g = clamp_gain(Some(&json!(gain)));
    if g > 0 {
        format!("+{}", g)
    } else {
        format!("{}", g)
    }
}

pub fn mpv_filter(enabled: bool, gains: &[i64; 10]) -> String {
    if !enabled {
        return String::new();
    }
    let parts: Vec<String> = FREQUENCIES
        .iter()
        .zip(gains.iter())
        .filter(|(_, g)| **g != 0)
        .map(|(f, g)| format!("equalizer=f={}:t=o:w=2:g={}", f, g))
        .collect();
    if parts.is_empty() {
        String::new()
    } else {
        format!("lavfi=[{}]", parts.join(","))
    }
}

pub fn summary(enabled: bool, gains: &[i64; 10]) -> String {
    if !enabled {
        return "已关闭".into();
    }
    if gains.iter().all(|g| *g == 0) {
        return "默认".into();
    }
    let id = match_preset(gains);
    if id != "custom" {
        return preset_by_id(id).1.into();
    }
    let mut best = 0usize;
    for i in 1..10 {
        if gains[i].abs() > gains[best].abs() {
            best = i;
        }
    }
    format!("自定义 | {} {} dB", label(FREQUENCIES[best]), signed(gains[best]))
}

/// 解码持久化值（JSON 字符串或对象）：坏数据回落到关闭 + 全 0。
pub fn decode_state(raw: &Value) -> (bool, [i64; 10]) {
    let data = match raw {
        Value::String(s) => {
            if s.trim().is_empty() {
                return (false, [0; 10]);
            }
            match serde_json::from_str::<Value>(s) {
                Ok(v) => v,
                Err(_) => return (false, [0; 10]),
            }
        }
        other => other.clone(),
    };
    let Some(obj) = data.as_object() else {
        return (false, [0; 10]);
    };
    let enabled = obj.get("enabled").and_then(|v| v.as_bool()).unwrap_or(false);
    (enabled, normalize_gains(obj.get("gains")))
}

pub fn handle(action: &str, p: &Value) -> Value {
    match action {
        "normalize" => json!({ "gains": normalize_gains(p.get("gains")) }),
        "clamp" => json!({ "gain": clamp_gain(p.get("gain")) }),
        "filter" => {
            let enabled = p.get("enabled").and_then(|v| v.as_bool()).unwrap_or(false);
            let gains = normalize_gains(p.get("gains"));
            json!({ "filter": mpv_filter(enabled, &gains) })
        }
        "summary" => {
            let enabled = p.get("enabled").and_then(|v| v.as_bool()).unwrap_or(false);
            let gains = normalize_gains(p.get("gains"));
            json!({ "text": summary(enabled, &gains) })
        }
        "decodeState" => {
            let enabled = p.get("enabled").and_then(|v| v.as_bool()).unwrap_or(false);
            let gains = normalize_gains(p.get("gains"));
            json!({ "enabled": enabled, "gains": gains })
        }
        "decodeRaw" => {
            let raw = p.get("raw").cloned().unwrap_or(Value::Null);
            let (enabled, gains) = decode_state(&raw);
            json!({ "enabled": enabled, "gains": gains })
        }
        "encodeState" => {
            let enabled = p.get("enabled").and_then(|v| v.as_bool()).unwrap_or(false);
            let gains = normalize_gains(p.get("gains"));
            let encoded = json!({ "enabled": enabled, "gains": gains }).to_string();
            json!({ "encoded": encoded })
        }
        "presets" => json!({
            "presets": PRESETS.iter().map(|p| json!({"id": p.0, "name": p.1, "gains": p.2})).collect::<Vec<_>>()
        }),
        "presetById" => {
            let id = p.get("id").and_then(|v| v.as_str()).unwrap_or("default");
            let pr = preset_by_id(id);
            json!({ "id": pr.0, "name": pr.1, "gains": pr.2 })
        }
        "matchPreset" => json!({ "id": match_preset(&normalize_gains(p.get("gains"))) }),
        "label" => json!({ "label": label(p.get("frequency").and_then(|v| v.as_i64()).unwrap_or(0)) }),
        "signed" => json!({ "text": signed(p.get("gain").and_then(|v| v.as_i64()).unwrap_or(0)) }),
        other => json!({ "error": format!("unknown equalizer action: {}", other) }),
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn gains_clamp_presets_and_filter() {
        assert_eq!(clamp_gain(Some(&json!(99))), 12);
        assert_eq!(clamp_gain(Some(&json!(-3.6))), -4);
        assert_eq!(clamp_gain(Some(&json!("x"))), 0);
        let g = normalize_gains(Some(&json!([5, 999])));
        assert_eq!(g, [5, 12, 0, 0, 0, 0, 0, 0, 0, 0]);
        assert_eq!(mpv_filter(true, &g), "lavfi=[equalizer=f=31:t=o:w=2:g=5,equalizer=f=62:t=o:w=2:g=12]");
        assert_eq!(mpv_filter(false, &g), "");
        assert_eq!(match_preset(&[0; 10]), "default");
        assert_eq!(match_preset(&g), "custom");
        assert_eq!(summary(false, &g), "已关闭");
        assert_eq!(summary(true, &g), "自定义 | 62 +12 dB");
        assert_eq!(preset_by_id("unknown").0, "default");
    }

    #[test]
    fn state_round_trip_and_bad_input() {
        let encoded = handle("encodeState", &json!({"enabled": true, "gains": [1,2,3]})).to_string();
        let raw = handle("encodeState", &json!({"enabled": true, "gains": [1,2,3]}))["encoded"].clone();
        let (enabled, gains) = decode_state(&raw);
        assert!(enabled);
        assert_eq!(gains[..3], [1, 2, 3]);
        assert_eq!(decode_state(&json!("not json")), (false, [0; 10]));
        assert_eq!(decode_state(&json!("{\"enabled\":true}")).0, true);
        assert!(encoded.contains("encoded"));
    }
}
