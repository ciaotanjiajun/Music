//! 平台事实规则：环境变量读取、数据根目录、默认音乐扫描目录、路径规范化、系统命令构造。

use serde_json::{json, Value};
use std::collections::HashMap;

fn str_of<'a>(p: &'a Value, key: &str) -> &'a str {
    p.get(key).and_then(|v| v.as_str()).unwrap_or("")
}

fn bool_of(p: &Value, key: &str) -> bool {
    p.get(key).and_then(|v| v.as_bool()).unwrap_or(false)
}

fn env_map(p: &Value) -> HashMap<String, String> {
    let mut out = HashMap::new();
    if let Some(obj) = p.get("env").and_then(|v| v.as_object()) {
        for (k, v) in obj {
            if let Some(s) = v.as_str() {
                out.insert(k.clone(), s.to_string());
            }
        }
    }
    out
}

fn env_value(env: &HashMap<String, String>, is_windows: bool, key: &str) -> Option<String> {
    if let Some(v) = env.get(key) {
        if !v.is_empty() {
            return Some(v.clone());
        }
    }
    if !is_windows {
        return None;
    }
    if let Some(v) = env.get(&key.to_uppercase()) {
        if !v.is_empty() {
            return Some(v.clone());
        }
    }
    let lower = key.to_lowercase();
    for (k, v) in env {
        if k.to_lowercase() == lower && !v.is_empty() {
            return Some(v.clone());
        }
    }
    None
}

fn home_dir(env: &HashMap<String, String>, is_windows: bool) -> String {
    if is_windows {
        if let Some(profile) = env_value(env, true, "USERPROFILE") {
            return profile;
        }
        let drive = env_value(env, true, "HOMEDRIVE").unwrap_or_default();
        let path = env_value(env, true, "HOMEPATH").unwrap_or_default();
        return format!("{}{}", drive, path);
    }
    env_value(env, false, "HOME")
        .or_else(|| env_value(env, false, "USERPROFILE"))
        .unwrap_or_default()
}

fn join(a: &str, b: &str, sep: &str) -> String {
    if a.is_empty() {
        return b.to_string();
    }
    if a.ends_with(sep) {
        format!("{}{}", a, b)
    } else {
        format!("{}{}{}", a, sep, b)
    }
}

fn canonical_android(raw: &str) -> String {
    let mut p = raw.trim().replace('\\', "/");
    if p.is_empty() {
        return p;
    }
    let mut collapsed = String::with_capacity(p.len());
    let mut prev_slash = false;
    for c in p.chars() {
        if c == '/' {
            if !prev_slash {
                collapsed.push(c);
            }
            prev_slash = true;
        } else {
            collapsed.push(c);
            prev_slash = false;
        }
    }
    p = collapsed;
    if p.len() > 1 && p.ends_with('/') {
        p.pop();
    }
    const CANONICAL: &str = "/storage/emulated/0";
    for alias in ["/sdcard", "/mnt/sdcard", "/storage/self/primary"] {
        if p == alias {
            return CANONICAL.to_string();
        }
        if p.starts_with(&format!("{}/", alias)) {
            return format!("{}{}", CANONICAL, &p[alias.len()..]);
        }
    }
    p
}

pub(crate) fn canonical_storage_path(is_android: bool, path: &str) -> String {
    if is_android {
        canonical_android(path)
    } else {
        path.to_string()
    }
}

fn storage_key(os: &str, path: &str) -> String {
    if os == "android" {
        return canonical_android(path).to_lowercase();
    }
    if os == "windows" {
        return path.replace('/', "\\").to_lowercase();
    }
    path.to_string()
}

fn compute_home(p: &Value) -> String {
    let env = env_map(p);
    home_dir(&env, str_of(p, "os") == "windows")
}

fn native_lib_name(os: &str) -> &'static str {
    match os {
        "windows" => "music_core.dll",
        "linux" | "android" => "libmusic_core.so",
        _ => "",
    }
}

fn data_root(p: &Value) -> String {
    let os = str_of(p, "os");
    let sep = str_of(p, "pathSeparator");
    let folder = str_of(p, "folder");
    if folder.is_empty() {
        return String::new();
    }
    let env = env_map(p);
    let is_windows = os == "windows";
    if is_windows {
        if let Some(base) = env_value(&env, true, "LOCALAPPDATA") {
            return join(&base, folder, sep);
        }
        if let Some(profile) = env_value(&env, true, "USERPROFILE") {
            return join(&join(&join(&profile, "AppData", sep), "Local", sep), folder, sep);
        }
        return String::new();
    }
    if os == "linux" {
        if let Some(xdg) = env_value(&env, false, "XDG_DATA_HOME") {
            return join(&xdg, folder, sep);
        }
        let home = home_dir(&env, false);
        if home.is_empty() {
            return String::new();
        }
        return join(&join(&join(&home, ".local", sep), "share", sep), folder, sep);
    }
    String::new()
}

fn default_music_roots(p: &Value, probe: bool) -> Vec<String> {
    let os = str_of(p, "os");
    let sep = str_of(p, "pathSeparator");
    let env = env_map(p);
    let is_windows = os == "windows";
    let is_android = os == "android";
    let is_linux = os == "linux";
    let home = home_dir(&env, is_windows);
    let mut out: Vec<String> = Vec::new();
    let mut seen: Vec<String> = Vec::new();
    let mut add = |raw: &str| {
        if raw.is_empty() {
            return;
        }
        let canonical = canonical_storage_path(is_android, raw);
        let key = if is_android || is_windows {
            canonical.to_lowercase()
        } else {
            canonical.clone()
        };
        if seen.contains(&key) {
            return;
        }
        seen.push(key);
        if probe && !std::path::Path::new(&canonical).exists() {
            return;
        }
        out.push(canonical);
    };

    if is_android {
        if let Some(external) = env_value(&env, false, "EXTERNAL_STORAGE") {
            add(&join(&external, "Music", sep));
            add(&join(&external, "音乐", sep));
        }
        add("/storage/emulated/0/Music");
        add("/storage/emulated/0/音乐");
        if !home.is_empty() {
            add(&join(&home, "Music", sep));
            add(&join(&home, "音乐", sep));
        }
        return out;
    }
    if is_linux {
        if let Some(xdg_music) = env_value(&env, false, "XDG_MUSIC_DIR") {
            add(&xdg_music);
        }
    }
    if !home.is_empty() {
        add(&join(&home, "Music", sep));
        add(&join(&home, "音乐", sep));
    }
    if is_windows {
        for drive in ['C', 'D', 'E', 'F', 'G', 'H'] {
            for name in ["Music", "音乐", "歌曲"] {
                add(&format!("{}:{}{}", drive, sep, name));
            }
        }
    }
    out
}

fn open_dir_command(p: &Value) -> Vec<String> {
    let path = str_of(p, "path");
    match str_of(p, "os") {
        "windows" => vec!["explorer.exe".into(), path.into()],
        "linux" => vec!["xdg-open".into(), path.into()],
        _ => Vec::new(),
    }
}

fn kill_by_name_command(p: &Value) -> Option<Vec<String>> {
    let name = str_of(p, "name");
    if name.is_empty() {
        return None;
    }
    match str_of(p, "os") {
        "windows" => Some(vec![
            "taskkill".into(),
            "/F".into(),
            "/T".into(),
            "/IM".into(),
            name.into(),
        ]),
        "linux" => Some(vec!["pkill".into(), "-f".into(), name.into()]),
        _ => None,
    }
}

fn strip_trailing_seps(s: &str) -> String {
    let mut out = s.to_string();
    while out.ends_with('\\') || out.ends_with('/') {
        out.pop();
    }
    out
}

fn unzip_command(p: &Value) -> Option<Vec<String>> {
    let zip = str_of(p, "zipPath");
    let dest = str_of(p, "destPath");
    if zip.is_empty() || dest.is_empty() || zip.contains('"') || dest.contains('"') {
        return None;
    }
    let os = str_of(p, "os");
    if os == "windows" {
        let env = env_map(p);
        let root = env_value(&env, true, "SystemRoot")
            .or_else(|| env_value(&env, true, "WINDIR"))
            .unwrap_or_else(|| "C:\\Windows".to_string());
        let root = strip_trailing_seps(&root);
        let ps = format!("{}\\System32\\WindowsPowerShell\\v1.0\\powershell.exe", root);
        return Some(vec![
            ps,
            "-NoProfile".into(),
            "-NonInteractive".into(),
            "-Command".into(),
            format!(
                "Expand-Archive -LiteralPath \"{}\" -DestinationPath \"{}\" -Force",
                zip, dest
            ),
        ]);
    }
    if os == "linux" {
        return Some(vec![
            "unzip".into(),
            "-oq".into(),
            zip.into(),
            "-d".into(),
            dest.into(),
        ]);
    }
    None
}

fn diag_two(n: i64) -> String {
    format!("{:02}", n)
}

fn diag_parts(d: &Value) -> (i64, i64, i64, i64, i64, i64) {
    let g = |k: &str| d.get(k).and_then(|v| v.as_i64()).unwrap_or(0);
    (g("year"), g("month"), g("day"), g("hour"), g("minute"), g("second"))
}

fn diag_timestamp(d: &Value) -> String {
    let (y, mo, da, h, mi, s) = diag_parts(d);
    format!("{}-{}-{} {}:{}:{}", y, diag_two(mo), diag_two(da), diag_two(h), diag_two(mi), diag_two(s))
}

fn diag_file_name(d: &Value) -> String {
    let (y, mo, da, h, mi, s) = diag_parts(d);
    format!("music-media-diag-{}{}{}-{}{}{}.txt", y, diag_two(mo), diag_two(da), diag_two(h), diag_two(mi), diag_two(s))
}

fn diag_tail(lines: &[String], max: i64) -> Vec<String> {
    if max <= 0 {
        return Vec::new();
    }
    let m = max as usize;
    if lines.len() <= m {
        lines.to_vec()
    } else {
        lines[lines.len() - m..].to_vec()
    }
}

fn diag_yes_no(b: bool) -> &'static str {
    if b { "是" } else { "否" }
}

fn build_diag_report(p: &Value) -> String {
    let now = p.get("now").cloned().unwrap_or(json!({}));
    let s = |k: &str| p.get(k).and_then(|v| v.as_str()).unwrap_or("").to_string();
    let b = |k: &str| p.get(k).and_then(|v| v.as_bool()).unwrap_or(false);
    let diag = p.get("diag").cloned().unwrap_or(json!({}));
    let dint = |k: &str| diag.get(k).and_then(|v| v.as_i64()).unwrap_or(0);
    let ready = dint("ready") == 1;
    let last_hr = dint("lastHr");
    let ok = dint("ok");
    let fail = dint("fail");
    let buttons = dint("buttons");
    let hwnd = p.get("hwnd").and_then(|v| v.as_i64()).unwrap_or(0);
    let max = p.get("maxLogLines").and_then(|v| v.as_i64()).unwrap_or(40);
    let log_lines: Vec<String> = p
        .get("logLines")
        .and_then(|v| v.as_array())
        .map(|a| a.iter().map(|x| x.as_str().unwrap_or("").to_string()).collect())
        .unwrap_or_default();
    let tail = diag_tail(&log_lines, max);
    let mut out = String::new();
    out.push_str("音乐 媒体会话诊断报告\n");
    out.push_str(&format!("生成时间: {}\n", diag_timestamp(&now)));
    out.push_str(&format!("应用版本: {}\n", s("appVersion")));
    out.push_str(&format!("平台壳: {}\n", s("shellId")));
    out.push_str(&format!("原生核: {}\n", diag_yes_no(b("hasNativeCore"))));
    out.push_str(&format!("媒体会话能力: {}\n", diag_yes_no(b("hasMediaSession"))));
    out.push_str(&format!("托盘能力: {}\n", diag_yes_no(b("hasTray"))));
    out.push_str(&format!("悬浮歌词能力: {}\n", diag_yes_no(b("hasFloatLyric"))));
    out.push_str(&format!("系统空闲能力: {}\n", diag_yes_no(b("hasSystemIdle"))));
    out.push('\n');
    out.push_str("[会话状态]\n");
    out.push_str(&format!("会话就绪: {} | ready={}\n", diag_yes_no(ready), if ready { 1 } else { 0 }));
    out.push_str(&format!("主窗句柄: 0x{:08X}\n", hwnd as u32));
    out.push_str(&format!("最近 HRESULT: 0x{:08X}\n", last_hr as u32));
    out.push_str(&format!("上报成功/失败: {} / {}\n", ok, fail));
    out.push_str(&format!("媒体键事件: {}\n", buttons));
    out.push_str(&format!("托盘存活: {}\n", diag_yes_no(b("trayAlive"))));
    out.push_str(&format!("主窗可见: {}\n", diag_yes_no(b("mainVisible"))));
    out.push('\n');
    out.push_str("[当前曲目]\n");
    let opt_song = |k: &str| {
        let v = s(k);
        if v.is_empty() { "无".to_string() } else { v }
    };
    out.push_str(&format!("歌名: {}\n", opt_song("songName")));
    out.push_str(&format!("歌手: {}\n", opt_song("songArtist")));
    out.push_str(&format!("专辑: {}\n", opt_song("songAlbum")));
    let dur_text = match p.get("durationMs").and_then(|v| v.as_f64()) {
        Some(ms) => format!("{} s", (ms / 1000.0).round() as i64),
        None => "无".to_string(),
    };
    out.push_str(&format!("时长: {}\n", dur_text));
    out.push_str(&format!("封面地址: {}\n", opt_song("coverUrl")));
    out.push('\n');
    out.push_str(&format!("[smtc.log 尾部 {} 行]\n", tail.len()));
    if tail.is_empty() {
        out.push_str("无日志\n");
    } else {
        for line in tail {
            out.push_str(&line);
            out.push('\n');
        }
    }
    out
}

pub fn handle(action: &str, p: &Value) -> Value {
    let os = str_of(p, "os");
    let sep = str_of(p, "pathSeparator");
    // 只支持 Windows / Linux / Android；未知平台明确返回不支持，不再静默按其它平台规则处理。
    if !os.is_empty() && !matches!(os, "windows" | "linux" | "android") {
        return json!({
            "ok": false,
            "error": {
                "code": "unsupported_platform",
                "message": format!("unsupported platform: {}", os),
            }
        });
    }
    match action {
        "info" => {
            let home = compute_home(p);
            json!({
                "isWindows": os == "windows",
                "isLinux": os == "linux",
                "isAndroid": os == "android",
                "isMobile": os == "android",
                "isDesktop": os == "windows" || os == "linux",
                "exeSuffix": if os == "windows" { ".exe" } else { "" },
                "nativeLibFileName": native_lib_name(os),
                "homeDir": home,
            })
        }
        "dataRoot" => json!({"path": data_root(p)}),
        "envValue" => {
            let env = env_map(p);
            json!({"value": env_value(&env, os == "windows", str_of(p, "key"))})
        }
        "defaultMusicRoots" => {
            let probe = bool_of(p, "probe");
            json!({"roots": default_music_roots(p, probe)})
        }
        "canonicalPath" => {
            let raw = str_of(p, "path");
            let canonical = if os == "android" { canonical_android(raw) } else { raw.to_string() };
            json!({"path": canonical})
        }
        "storageKey" => json!({"key": storage_key(os, str_of(p, "path"))}),
        "openDirCommand" => json!({"command": open_dir_command(p)}),
        "killByNameCommand" => json!({"command": kill_by_name_command(p)}),
        "unzipCommand" => json!({"command": unzip_command(p)}),
        "dirExists" => {
            let path = str_of(p, "path");
            json!({"exists": !path.is_empty() && std::path::Path::new(path).exists()})
        }
        "join" => json!({"path": join(str_of(p, "a"), str_of(p, "b"), sep)}),
        "diagTimestamp" => {
            let d = p.get("date").cloned().unwrap_or(json!({}));
            json!({"text": diag_timestamp(&d)})
        }
        "diagFileName" => {
            let d = p.get("date").cloned().unwrap_or(json!({}));
            json!({"name": diag_file_name(&d)})
        }
        "diagTail" => {
            let lines: Vec<String> = p
                .get("lines")
                .and_then(|v| v.as_array())
                .map(|a| a.iter().map(|x| x.as_str().unwrap_or("").to_string()).collect())
                .unwrap_or_default();
            let max = p.get("max").and_then(|v| v.as_i64()).unwrap_or(40);
            json!({"lines": diag_tail(&lines, max)})
        }
        "diagHex" => {
            let v = p.get("value").and_then(|v| v.as_i64()).unwrap_or(0);
            json!({"text": format!("0x{:08X}", (v as u32))})
        }
        "diagReport" => json!({"report": build_diag_report(p)}),
        "appendLogLine" => {
            let path = str_of(p, "path");
            let message = str_of(p, "message");
            let date = p.get("date").cloned().unwrap_or(json!({}));
            let ms = date.get("millisecond").and_then(|v| v.as_i64()).unwrap_or(0);
            let stamp = diag_timestamp(&date);
            let full = if ms > 0 {
                format!("{}.{:03}  {}\n", stamp, ms, message)
            } else {
                format!("{}  {}\n", stamp, message)
            };
            match std::fs::OpenOptions::new().create(true).append(true).open(&path) {
                Ok(mut f) => {
                    use std::io::Write;
                    match f.write_all(full.as_bytes()) {
                        Ok(_) => json!({"ok": true, "length": full.len()}),
                        Err(e) => json!({"ok": false, "error": e.to_string()}),
                    }
                }
                Err(e) => json!({"ok": false, "error": e.to_string()}),
            }
        }
        "readFileBase64" => {
            let path = str_of(p, "path");
            match std::fs::read(&path) {
                Ok(bytes) => {
                    use base64::Engine as _;
                    let encoded = base64::engine::general_purpose::STANDARD.encode(&bytes);
                    json!({"ok": true, "base64": encoded, "size": bytes.len()})
                }
                Err(e) => json!({"ok": false, "error": e.to_string()}),
            }
        }
        "normalizeCoverUrl" => {
            let raw = str_of(p, "url");
            let u = raw.trim();
            let out = if u.is_empty() {
                String::new()
            } else if let Some(rest) = u.strip_prefix("//") {
                format!("https://{}", rest)
            } else if let Some(rest) = u.strip_prefix("http://") {
                format!("https://{}", rest)
            } else {
                u.to_string()
            };
            json!({"url": out})
        }
        "fileRemove" => {
            let path = str_of(p, "path");
            if path.is_empty() {
                json!({"removed": false})
            } else {
                json!({"removed": std::fs::remove_file(path).is_ok()})
            }
        }
        _ => json!({"ok": false, "error": {"code": "unknown_action", "message": action}}),
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn win_env() -> Value {
        json!({"USERPROFILE": "C:\\Users\\A", "LOCALAPPDATA": "C:\\Users\\A\\AppData\\Local", "SystemRoot": "C:\\Windows"})
    }

    #[test]
    fn info_data_root_and_commands_on_windows() {
        let base = json!({"os": "windows", "env": win_env(), "pathSeparator": "\\"});
        let info = handle("info", &base);
        assert_eq!(info["homeDir"], "C:\\Users\\A");
        assert_eq!(info["exeSuffix"], ".exe");
        assert_eq!(info["nativeLibFileName"], "music_core.dll");
        let d = handle("dataRoot", &json!({"os": "windows", "env": win_env(), "pathSeparator": "\\", "folder": "Music"}));
        assert_eq!(d["path"], "C:\\Users\\A\\AppData\\Local\\Music");
        let o = handle("openDirCommand", &json!({"os": "windows", "path": "D:\\M"}));
        assert_eq!(o["command"], json!(["explorer.exe", "D:\\M"]));
        let k = handle("killByNameCommand", &json!({"os": "windows", "name": "Music.exe"}));
        assert_eq!(k["command"], json!(["taskkill", "/F", "/T", "/IM", "Music.exe"]));
        assert!(handle("killByNameCommand", &json!({"os": "android", "name": "x"}))["command"].is_null());
        let u = handle("unzipCommand", &json!({
            "os": "windows", "env": win_env(), "zipPath": "D:\\a.zip", "destPath": "D:\\out"
        }));
        assert_eq!(u["command"][0], "C:\\Windows\\System32\\WindowsPowerShell\\v1.0\\powershell.exe");
        assert_eq!(u["command"][4], "Expand-Archive -LiteralPath \"D:\\a.zip\" -DestinationPath \"D:\\out\" -Force");
        assert!(handle("unzipCommand", &json!({"os": "windows", "zipPath": "a\"", "destPath": "b"}))["command"].is_null());
    }

    #[test]
    fn android_canonical_storage_and_default_roots() {
        assert_eq!(canonical_android("/sdcard//Music/"), "/storage/emulated/0/Music");
        assert_eq!(canonical_android("/storage/self/primary/A"), "/storage/emulated/0/A");
        let c = handle("canonicalPath", &json!({"os": "android", "path": "/mnt/sdcard/音乐"}));
        assert_eq!(c["path"], "/storage/emulated/0/音乐");
        let k = handle("storageKey", &json!({"os": "windows", "path": "C:/Music/A"}));
        assert_eq!(k["key"], "c:\\music\\a");
        let roots = handle("defaultMusicRoots", &json!({
            "os": "android", "env": {"HOME": "/data/user/0/app"}, "pathSeparator": "/", "probe": false
        }));
        let arr = roots["roots"].as_array().unwrap();
        assert_eq!(arr[0], "/storage/emulated/0/Music");
        assert!(arr.contains(&json!("/storage/emulated/0/音乐")));
        assert!(arr.contains(&json!("/data/user/0/app/Music")));
        // 模拟别名与尾斜杠归一后去重。
        let dedupe = handle("defaultMusicRoots", &json!({
            "os": "android", "env": {"EXTERNAL_STORAGE": "/storage/self/primary/"}, "pathSeparator": "/", "probe": false
        }));
        let arr2 = dedupe["roots"].as_array().unwrap();
        assert_eq!(arr2.iter().filter(|x| *x == "/storage/emulated/0/Music").count(), 1);
    }

    #[test]
    fn linux_defaults_join_and_env_case_insensitive() {
        let home_case = handle("info", &json!({"os": "windows", "env": {"UserProfile": "C:\\P"}, "pathSeparator": "\\"}));
        assert_eq!(home_case["homeDir"], "C:\\P");
        let linux = handle("dataRoot", &json!({"os": "linux", "env": {"HOME": "/home/a"}, "pathSeparator": "/", "folder": "Music"}));
        assert_eq!(linux["path"], "/home/a/.local/share/Music");
        let roots = handle("defaultMusicRoots", &json!({
            "os": "linux", "env": {"HOME": "/home/a", "XDG_MUSIC_DIR": "/data/music"}, "pathSeparator": "/", "probe": false
        }));
        assert_eq!(roots["roots"][0], "/data/music");
        let w = handle("defaultMusicRoots", &json!({
            "os": "windows", "env": {"USERPROFILE": "C:\\Users\\A"}, "pathSeparator": "\\", "probe": false
        }));
        assert!(w["roots"].as_array().unwrap().contains(&json!("D:\\Music")));
        assert!(w["roots"].as_array().unwrap().contains(&json!("C:\\Users\\A\\音乐")));
        assert_eq!(handle("join", &json!({"a": "C:\\", "b": "x", "pathSeparator": "\\"}))["path"], "C:\\x");
    }
    #[test]
    fn unknown_platform_returns_unsupported_error() {
        let info = handle("info", &json!({"os": "plan9", "env": {}, "pathSeparator": "/"}));
        assert_eq!(info["ok"], false);
        assert_eq!(info["error"]["code"], "unsupported_platform");
        let lib = handle("info", &json!({"os": "plan9", "env": {}, "pathSeparator": "/"}));
        assert!(lib["nativeLibFileName"].is_null());
        assert!(handle("openDirCommand", &json!({"os": "plan9", "path": "/x"}))["error"]["code"] == "unsupported_platform");
        // Android 仅保留读取/存储规则，不返回桌面打开命令或进程命令。
        assert_eq!(handle("openDirCommand", &json!({"os": "android", "path": "/x"}))["command"], json!([]));
        assert!(handle("killByNameCommand", &json!({"os": "android", "name": "x"}))["command"].is_null());
        assert!(handle("unzipCommand", &json!({"os": "android", "zipPath": "a", "destPath": "b"}))["command"].is_null());
    }

}
