//! 网络、账号与音源路由核心：Cookie 存储与校验、请求头合并、音源优先级、
//! 路由计划、错误分类、登录态、未登录处理。实际 socket 传输作为可确认效果交给
//! Flutter 系统桥接执行，业务判断全部留在 Rust。

use serde::{Deserialize, Serialize};
use serde_json::{json, Value};
use std::collections::BTreeMap;

#[derive(Debug, Clone, Serialize, Deserialize, Default)]
pub struct NetworkState {
    pub cookies: BTreeMap<String, String>,
    pub accounts: BTreeMap<String, Value>,
    pub active_source: String,
    pub source_priority: Vec<String>,
    pub saved_cookies: BTreeMap<String, Value>,
    pub last_route: Option<Value>,
    pub requests_sent: u64,
    #[serde(default)]
    pub relay_targets: BTreeMap<String, Value>,
    #[serde(default)]
    pub relay_order: Vec<String>,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct ParsedCookie {
    pub name: String,
    pub value: String,
}

pub fn parse_cookie(raw: &str) -> Vec<ParsedCookie> {
    raw.split(';')
        .filter_map(|part| {
            let item = part.trim();
            if item.is_empty() {
                return None;
            }
            let eq = item.find('=')?;
            let name = item[..eq].trim();
            if name.is_empty() {
                return None;
            }
            Some(ParsedCookie {
                name: name.to_string(),
                value: item[eq + 1..].trim().to_string(),
            })
        })
        .collect()
}

pub fn normalize_cookie(raw: &str) -> BTreeMap<String, String> {
    let mut out = BTreeMap::new();
    for pair in parse_cookie(raw) {
        if !pair.value.is_empty() {
            out.insert(pair.name, pair.value);
        }
    }
    out
}

pub fn cookie_header(map: &BTreeMap<String, String>) -> String {
    map.iter()
        .map(|(k, v)| format!("{}={}", k, v))
        .collect::<Vec<_>>()
        .join("; ")
}

pub fn cookie_has_login(cookie: &str, source: &str) -> bool {
    let map = normalize_cookie(cookie);
    let keys: &[&str] = match source {
        "ncm" | "netease" => &["MUSIC_U", "__csrf", "NMTID"],
        "qq" => &["qm_keyst", "qqmusic_key", "uin"],
        "kugou" => &["KuGoo", "t"],
        "bilibili" => &["SESSDATA", "bili_jct"],
        _ => &["MUSIC_U", "SESSDATA", "qm_keyst", "KuGoo"],
    };
    keys.iter().any(|k| map.get(*k).map(|v| !v.is_empty()).unwrap_or(false))
}

pub fn mask_cookie(raw: &str) -> String {
    let pairs = parse_cookie(raw);
    if pairs.is_empty() {
        return String::new();
    }
    let masked = pairs
        .iter()
        .take(4)
        .map(|p| {
            let v = if p.value.chars().count() <= 6 {
                "••••".to_string()
            } else {
                let tail: String = p
                    .value
                    .chars()
                    .rev()
                    .take(4)
                    .collect::<String>()
                    .chars()
                    .rev()
                    .collect();
                format!("••••{}", tail)
            };
            format!("{}={}", p.name, v)
        })
        .collect::<Vec<_>>();
    let mut out = masked.join("; ");
    if pairs.len() > 4 {
        out.push_str("; …");
    }
    out
}

pub fn build_headers(
    source: &str,
    base: &BTreeMap<String, String>,
    cookie: &str,
) -> BTreeMap<String, String> {
    let mut h = base.clone();
    h.entry("User-Agent".into()).or_insert_with(|| {
        "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/124.0 Safari/537.36".into()
    });
    if cookie.trim().is_empty() {
        return h;
    }
    let jar = normalize_cookie(cookie);
    let mut merged = normalize_cookie(h.get("Cookie").map(|s| s.as_str()).unwrap_or(""));
    for (k, v) in jar {
        merged.insert(k, v);
    }
    if source == "ncm" || source == "netease" {
        if let Some(csrf) = merged.get("__csrf").cloned() {
            h.insert("X-CSRF-Token".into(), csrf);
        }
        h.entry("Referer".into()).or_insert_with(|| "https://music.163.com".into());
        h.entry("Origin".into()).or_insert_with(|| "https://music.163.com".into());
    }
    h.insert("Cookie".into(), cookie_header(&merged));
    h
}

fn redact_field(text: &str, name: &str) -> String {
    let lower = text.to_ascii_lowercase();
    let needle = format!("{}=", name.to_ascii_lowercase());
    let mut out = String::new();
    let mut rest = text;
    let mut lowered = lower;
    while let Some(pos) = lowered.find(&needle) {
        let value_start = pos + needle.len();
        let value_end = rest[value_start..]
            .find(|c: char| c == ';' || c == ',' || c.is_whitespace())
            .map(|i| value_start + i)
            .unwrap_or(rest.len());
        out.push_str(&rest[..value_start]);
        out.push_str("••••");
        rest = &rest[value_end..];
        lowered = rest.to_ascii_lowercase();
    }
    out.push_str(rest);
    out
}

pub fn classify_error(status: i64, message: &str) -> &'static str {
    let m = message.to_lowercase();
    if status == 401 || status == 403 || m.contains("未登录") || m.contains("login") {
        return "auth";
    }
    if status == 429 || m.contains("rate limit") || m.contains("限流") {
        return "rate_limit";
    }
    if status == 404 {
        return "not_found";
    }
    if status >= 500 {
        return "server";
    }
    if m.contains("timeout") || m.contains("超时") || m.contains("timed out") {
        return "timeout";
    }
    if m.contains("dns")
        || m.contains("socket")
        || m.contains("network")
        || m.contains("连接")
        || m.contains("断网")
    {
        return "network";
    }
    if m.contains("版权") || m.contains("会员") || m.contains("vip") || m.contains("不可播放") {
        return "business";
    }
    "unknown"
}

pub fn is_business_rejection(message: &str) -> bool {
    classify_error(0, message) == "business"
}

pub fn route_plan(host: &str, has_proxy: bool) -> Value {
    let domestic = host.contains("music.163.com")
        || host.contains("qq.com")
        || host.contains("kugou.com")
        || host.contains("bilibili.com")
        || host.contains("126.net")
        || host.contains("github.com");
    if domestic {
        json!({"mode": if has_proxy { "direct_preferred" } else { "direct" }, "candidates": ["direct", "proxy"]})
    } else {
        json!({"mode": if has_proxy { "proxy_preferred" } else { "direct" }, "candidates": ["proxy", "direct"]})
    }
}

pub fn weapi_params(payload: &Value) -> Result<Value, String> {
    let json = serde_json::to_string(payload).map_err(|e| e.to_string())?;
    let (params, sec) = crate::weapi_encrypt_json(&json);
    Ok(json!({"params": params, "encSecKey": sec}))
}

fn host_port(host: &str, port: i64) -> String {
    if host.contains(':') { format!("[{}]:{}", host, port) } else { format!("{}:{}", host, port) }
}

fn normalize_proxy(raw: Option<&str>) -> Option<String> {
    let raw = raw?;
    let mut text = raw.trim().to_string();
    if text.is_empty() { return None; }
    let lower = text.to_lowercase();
    if matches!(lower.as_str(), "direct" | "none" | "off" | "direct://" | "proxy" | "false") {
        return None;
    }
    for prefix in ["proxy ", "direct "] {
        if lower.starts_with(prefix) {
            text = text[prefix.len()..].trim().to_string();
            break;
        }
    }
    if text.contains('=') && !text.contains("://") {
        let mut https: Option<String> = None;
        let mut http: Option<String> = None;
        for part in text.split(|c| c == ';' || c == ',') {
            let p = part.trim();
            if p.is_empty() { continue; }
            if let Some(i) = p.find('=') {
                if i == 0 { continue; }
                let key = p[..i].trim().to_lowercase();
                let value = p[i + 1..].trim().to_string();
                if matches!(key.as_str(), "https" | "socks" | "socks5") {
                    if https.is_none() { https = Some(value); }
                } else if key == "http" && http.is_none() {
                    http = Some(value);
                }
            }
        }
        text = https.or(http).unwrap_or_default();
        if text.is_empty() { return None; }
    }
    if text.starts_with("//") { text = format!("http:{}", text); }
    if text.contains("://") {
        let (host, port) = split_url_with_port(&text)?;
        let lower_scheme = text[..text.find("://").unwrap_or(0)].to_lowercase();
        let port = port.unwrap_or(if lower_scheme == "https" { 443 } else { 80 });
        if host.is_empty() || port <= 0 || port > 65535 { return None; }
        return Some(host_port(&host.to_lowercase(), port));
    }
    let first = text.split('/').next().unwrap_or("").trim().to_string();
    if first.is_empty() || first.contains(' ') { return None; }
    if first.starts_with('[') {
        let end = first.find(']')?;
        if end <= 1 { return None; }
        let host = &first[1..end];
        let rest = &first[end + 1..];
        let port_text = if let Some(r) = rest.strip_prefix(':') { r } else { "80" };
        let port: i64 = port_text.parse().ok()?;
        if port <= 0 || port > 65535 { return None; }
        return Some(format!("[{}]:{}", host, port));
    }
    match first.rfind(':') {
        Some(colon) if colon > 0 => {
            let host = first[..colon].trim();
            let port: i64 = first[colon + 1..].trim().parse().ok()?;
            if host.is_empty() || port <= 0 || port > 65535 { return None; }
            Some(host_port(host, port))
        }
        _ => Some(host_port(&first, 80)),
    }
}

fn reg_value(output: &str, name: &str) -> Option<String> {
    for line in output.lines() {
        let trimmed = line.trim();
        let mut parts = trimmed.split_whitespace();
        let key = parts.next().unwrap_or("");
        if !key.eq_ignore_ascii_case(name) {
            continue;
        }
        let kind = parts.next().unwrap_or("");
        if !kind.to_uppercase().starts_with("REG_") {
            continue;
        }
        let value = parts.collect::<Vec<_>>().join(" ");
        if value.is_empty() {
            return None;
        }
        return Some(value);
    }
    None
}

fn netsh_proxy_value(text: &str) -> Option<String> {
    for line in text.lines() {
        let lower = line.to_lowercase();
        if lower.contains("proxy server") || line.contains("代理服务器") {
            let idx = line.char_indices().find(|(_, c)| *c == ':' || *c == '：').map(|(i, c)| i + c.len_utf8())?;
            let rest = line[idx..].trim();
            if let Some(token) = rest.split_whitespace().next() {
                if let Some(proxy) = normalize_proxy(Some(token)) {
                    return Some(proxy);
                }
            }
        }
    }
    None
}

#[cfg(windows)]
fn hidden_command(program: &str, args: &[&str]) -> Option<std::process::Output> {
    use std::os::windows::process::CommandExt;
    const CREATE_NO_WINDOW: u32 = 0x0800_0000;
    std::process::Command::new(program)
        .args(args)
        .creation_flags(CREATE_NO_WINDOW)
        .output()
        .ok()
}

#[cfg(not(windows))]
fn hidden_command(_program: &str, _args: &[&str]) -> Option<std::process::Output> {
    None
}

fn read_system_proxy(env: &Value, is_windows: bool, skip_windows_process: bool) -> Option<String> {
    if let Some(map) = env.as_object() {
        let mut lower = BTreeMap::new();
        for (k, v) in map {
            if let Some(s) = v.as_str() {
                lower.insert(k.to_lowercase(), s.to_string());
            }
        }
        for key in ["https_proxy", "http_proxy", "all_proxy"] {
            if let Some(proxy) = normalize_proxy(lower.get(key).map(|s| s.as_str())) {
                return Some(proxy);
            }
        }
    }
    if !is_windows || skip_windows_process {
        return None;
    }
    if let Some(out) = hidden_command(
        "reg",
        &[
            "query",
            r"HKCU\Software\Microsoft\Windows\CurrentVersion\Internet Settings",
            "/v",
            "ProxyEnable",
        ],
    ) {
        if out.status.success() {
            let text = String::from_utf8_lossy(&out.stdout);
            if let Some(enabled) = reg_value(&text, "ProxyEnable") {
                if enabled.trim().eq_ignore_ascii_case("0x0") {
                    return None;
                }
            }
        }
    }
    if let Some(out) = hidden_command(
        "reg",
        &[
            "query",
            r"HKCU\Software\Microsoft\Windows\CurrentVersion\Internet Settings",
            "/v",
            "ProxyServer",
        ],
    ) {
        if out.status.success() {
            let text = String::from_utf8_lossy(&out.stdout);
            if let Some(proxy) = normalize_proxy(reg_value(&text, "ProxyServer").as_deref()) {
                return Some(proxy);
            }
        }
    }
    if let Some(out) = hidden_command("netsh", &["winhttp", "show", "proxy"]) {
        if out.status.success() {
            let text = String::from_utf8_lossy(&out.stdout);
            if let Some(proxy) = netsh_proxy_value(&text) {
                return Some(proxy);
            }
        }
    }
    None
}

fn split_url(url: &str) -> Option<(String, String)> {
    let (_, rest) = url.split_once("://")?;
    let end = rest.find(|c| c == '/' || c == '?' || c == '#').unwrap_or(rest.len());
    let authority = &rest[..end];
    let authority = authority.rsplit('@').next().unwrap_or(authority);
    let host = if authority.starts_with('[') {
        authority.find(']').map(|i| authority[..=i].to_string()).unwrap_or_default()
    } else {
        authority.split(':').next().unwrap_or("").to_string()
    };
    let path = rest[end..].split(|c| c == '?' || c == '#').next().unwrap_or("").to_string();
    Some((host.to_lowercase(), path))
}

fn split_url_with_port(url: &str) -> Option<(String, Option<i64>)> {
    let (_, rest) = url.split_once("://")?;
    let end = rest.find(|c| c == '/' || c == '?' || c == '#').unwrap_or(rest.len());
    let authority = &rest[..end];
    let authority = authority.rsplit('@').next().unwrap_or(authority);
    if authority.starts_with('[') {
        let i = authority.find(']')?;
        let host = authority[1..i].to_string();
        let port = authority[i + 1..].strip_prefix(':').and_then(|s| s.parse::<i64>().ok());
        return Some((host, port));
    }
    match authority.rsplit_once(':') {
        Some((h, p)) => Some((h.to_string(), Some(p.parse::<i64>().ok()?))),
        None => Some((authority.to_string(), None)),
    }
}

fn normalize_host(host: &str) -> String {
    let mut h = host.trim().to_lowercase();
    if h.starts_with('[') && h.ends_with(']') && h.len() > 2 {
        h = h[1..h.len() - 1].to_string();
    }
    h
}

fn is_direct_host(host: &str) -> bool {
    let h = normalize_host(host);
    if h.is_empty() { return true; }
    if h == "localhost" || h.ends_with(".localhost") || h.ends_with(".local")
        || h == "::1" || h == "0:0:0:0:0:0:0:1" {
        return true;
    }
    if h.contains(':') {
        return h.starts_with("fe80:") || h.starts_with("fc") || h.starts_with("fd") || h.starts_with("::ffff:127.");
    }
    let parts: Vec<&str> = h.split('.').collect();
    if parts.len() != 4 {
        return !h.contains('.');
    }
    let mut nums = Vec::new();
    for p in parts {
        match p.parse::<i64>() {
            Ok(n) if (0..=255).contains(&n) => nums.push(n),
            _ => return false,
        }
    }
    let (a, b) = (nums[0], nums[1]);
    a == 127 || a == 10 || a == 0
        || (a == 172 && (16..=31).contains(&b))
        || (a == 192 && b == 168)
        || (a == 169 && b == 254)
        || (a == 100 && (64..=127).contains(&b))
}

fn looks_overseas(text: &str) -> bool {
    let s = text.to_lowercase();
    ["ytmusic", "yt-music", "youtube", "youtubemusic"].iter().any(|m| s.contains(m))
}

fn looks_overseas_host(host: &str) -> bool {
    let h = normalize_host(host);
    if h.is_empty() { return false; }
    const MARKERS: &[&str] = &["youtube.com", "youtu.be", "googlevideo.com", "googleapis.com", "gstatic.com", "ytimg.com", "ggpht.com", "google.com"];
    MARKERS.iter().any(|m| h == *m || h.ends_with(&format!(".{}", m)))
}

fn github_routes(url: &str, prefixes: &[String], cdns: &[String]) -> Vec<Value> {
    let mut routes = vec![json!({"id": "direct", "uri": url, "isMirror": false})];
    let parsed = split_url(url);
    let host = parsed.as_ref().map(|(h, _)| h.clone()).unwrap_or_default();
    let can_mirror = matches!(host.as_str(), "api.github.com" | "github.com" | "raw.githubusercontent.com" | "objects.githubusercontent.com" | "codeload.github.com");
    if can_mirror {
        let mut seen = std::collections::BTreeSet::new();
        seen.insert("direct".to_string());
        for raw_prefix in prefixes {
            let prefix = if raw_prefix.ends_with('/') { raw_prefix.clone() } else { format!("{}/", raw_prefix) };
            let mirror = format!("{}{}", prefix, url);
            let mhost = match split_url(&mirror) { Some((h, _)) if !h.is_empty() => h, _ => continue };
            let id = format!("mirror:{}", mhost.to_lowercase());
            if !seen.insert(id.clone()) { continue; }
            routes.push(json!({"id": id, "uri": mirror, "isMirror": true}));
        }
    }
    if host == "raw.githubusercontent.com" {
        if let Some((_, path)) = parsed {
            let trimmed = path.trim_start_matches('/');
            let segs: Vec<&str> = trimmed.split('/').collect();
            if trimmed.len() > 0 && segs.len() >= 4 {
                let owner = segs[0];
                let repo = segs[1];
                let r = segs[2];
                let rest = segs[3..].join("/");
                for cdn_host in cdns {
                    let cdn = format!("https://{}/gh/{}/{}@{}/{}", cdn_host, owner, repo, r, rest);
                    routes.push(json!({"id": format!("static:{}", cdn_host), "uri": cdn, "isMirror": true}));
                }
            }
        }
    }
    routes
}

impl NetworkState {
pub fn handle(&mut self, action: &str, p: &Value) -> Value {
        match action {
            "setCookie" => {
                let source = p.get("sourceId").and_then(|v| v.as_str()).unwrap_or("ncm");
                let raw = p.get("cookie").and_then(|v| v.as_str()).unwrap_or("");
                let map = normalize_cookie(raw);
                let logged = cookie_has_login(raw, source);
                if logged {
                    for (k, v) in map {
                        self.cookies.insert(k, v);
                    }
                    self.accounts.insert(
                        source.into(),
                        json!({"loggedIn": true, "cookieMasked": mask_cookie(raw), "updatedAt": p.get("nowMs").cloned().unwrap_or(Value::Null)}),
                    );
                    if let Some(slot) = p.get("sourceId") {
                        self.saved_cookies.insert(
                            slot.as_str().unwrap_or(source).into(),
                            json!({"sourceId": &source, "cookie": raw.trim(), "savedAt": p.get("nowMs").cloned().unwrap_or(Value::Null)}),
                        );
                    }
                }
                json!({"ok": true, "loggedIn": logged})
            }
            "clearCookie" => {
                let source = p.get("sourceId").and_then(|v| v.as_str()).unwrap_or("ncm");
                self.cookies.clear();
                self.accounts.remove(source);
                self.saved_cookies.remove(source);
                json!({"ok": true})
            }
            "cookieStatus" => {
                let source = p.get("sourceId").and_then(|v| v.as_str()).unwrap_or("ncm");
                let header = self
                    .saved_cookies
                    .get(source)
                    .and_then(|v| v.get("cookie"))
                    .and_then(|v| v.as_str())
                    .map(|s| cookie_header(&normalize_cookie(s)))
                    .unwrap_or_else(|| cookie_header(&self.cookies));
                json!({"loggedIn": !header.is_empty(), "hasCookie": !header.is_empty(), "sourceId": source})
            }
            "setSources" => {
                let list = p
                    .get("sources")
                    .and_then(|v| v.as_array())
                    .cloned()
                    .unwrap_or_default();
                self.source_priority = list
                    .iter()
                    .filter_map(|v| {
                        if let Some(s) = v.as_str() {
                            Some(s.to_string())
                        } else {
                            v.get("id").and_then(|x| x.as_str()).map(|s| s.to_string())
                        }
                    })
                    .collect();
                if !self.source_priority.is_empty()
                    && !self.source_priority.contains(&self.active_source)
                {
                    self.active_source = self.source_priority[0].clone();
                }
                json!({"ok": true, "priority": self.source_priority, "active": self.active_source})
            }
            "setActiveSource" => {
                let id = p.get("sourceId").and_then(|v| v.as_str()).unwrap_or("");
                if !id.is_empty() && (self.source_priority.is_empty() || self.source_priority.iter().any(|s| s == id)) {
                    self.active_source = id.to_string();
                }
                json!({"ok": true, "active": self.active_source})
            }
            "headers" => {
                let source = p.get("sourceId").and_then(|v| v.as_str()).unwrap_or("ncm");
                let mut base = BTreeMap::new();
                if let Some(obj) = p.get("headers").and_then(|v| v.as_object()) {
                    for (k, v) in obj {
                        if let Some(s) = v.as_str() {
                            base.insert(k.clone(), s.to_string());
                        }
                    }
                }
                let stored = self
                    .saved_cookies
                    .get(source)
                    .and_then(|v| v.get("cookie"))
                    .and_then(|v| v.as_str())
                    .map(|s| s.to_string())
                    .unwrap_or_else(|| cookie_header(&self.cookies));
                let cookie = p
                    .get("cookie")
                    .and_then(|v| v.as_str())
                    .unwrap_or(&stored);
                json!({"headers": build_headers(source, &base, cookie)})
            }
            "request" => {
                const ALLOWED: &[&str] = &[
                    "search.tracks", "search.artists", "search.users", "search.playlists",
                    "playlist.detail", "playlist.tracks", "playlist.create", "playlist.subscribe",
                    "playlist.update", "playlist.delete", "playlist.reorder", "album.detail",
                    "artist.detail", "artist.songs", "daily.songs", "personal.fm", "charts",
                    "song.urls", "song.wiki", "lyrics", "cover", "mv.detail", "mv.availability",
                    "account", "qr.create", "qr.check", "login.cookie", "login.phone",
                    "comment.list", "comment.post", "liked.ids", "like.song", "follows",
                    "followers", "events", "podcasts",
                ];
                let endpoint = p.get("endpoint").and_then(|v| v.as_str()).unwrap_or("");
                if !ALLOWED.contains(&endpoint) {
                    return json!({"ok": false, "error": {"code": "unsupported_endpoint", "message": endpoint}});
                }
                let source = p
                    .get("sourceId")
                    .and_then(|v| v.as_str())
                    .unwrap_or(&self.active_source)
                    .to_string();
                let url = p.get("url").and_then(|v| v.as_str()).unwrap_or("");
                let host = url
                    .split("://")
                    .nth(1)
                    .unwrap_or("")
                    .split('/')
                    .next()
                    .unwrap_or("");
                let route = route_plan(host, p.get("hasProxy").and_then(|v| v.as_bool()).unwrap_or(false));
                let headers = self.handle("headers", &json!({"sourceId": &source, "headers": p.get("headers").cloned().unwrap_or(json!({}))}));
                self.requests_sent += 1;
                self.last_route = Some(route.clone());
                let endpoint = endpoint.to_string();
                json!({
                    "ok": true,
                    "effect": {
                        "type": "http_request",
                        "payload": {
                            "requestId": p.get("requestId").cloned().unwrap_or(Value::Null),
                            "sourceId": &source,
                            "endpoint": endpoint,
                            "method": p.get("method").and_then(|v| v.as_str()).unwrap_or("GET"),
                            "url": url,
                            "headers": headers["headers"],
                            "body": p.get("body").cloned().unwrap_or(Value::Null),
                            "route": route
                        }
                    }
                })
            }
            "relayRegister" => {
                let url = p.get("url").and_then(|v| v.as_str()).unwrap_or("").trim().to_string();
                let token = p.get("token").and_then(|v| v.as_str()).unwrap_or("").to_string();
                if url.is_empty() || token.is_empty() {
                    return json!({"ok": false, "error": "empty_url_or_token"});
                }
                let headers = p.get("headers").cloned().unwrap_or(json!({}));
                while self.relay_order.len() >= 64 {
                    let oldest = self.relay_order.remove(0);
                    self.relay_targets.remove(&oldest);
                }
                self.relay_order.retain(|t| t != &token);
                self.relay_order.push(token.clone());
                self.relay_targets.insert(token.clone(), json!({"url": url, "headers": headers}));
                json!({"ok": true, "token": token})
            }
            "relayLookup" => {
                let token = p.get("token").and_then(|v| v.as_str()).unwrap_or("");
                json!({"ok": true, "target": self.relay_targets.get(token).cloned().unwrap_or(Value::Null)})
            }
            "relayClear" => {
                self.relay_targets.clear();
                self.relay_order.clear();
                json!({"ok": true})
            }
            "maskCookie" => {
                let raw = p.get("cookie").and_then(|v| v.as_str()).unwrap_or("");
                json!({"ok": true, "masked": mask_cookie(raw)})
            }
            "validateCookie" => {
                let source = p.get("sourceId").and_then(|v| v.as_str()).unwrap_or("ncm");
                let raw = p.get("cookie").and_then(|v| v.as_str()).unwrap_or("");
                json!({"ok": true, "loggedIn": cookie_has_login(raw, source), "masked": mask_cookie(raw)})
            }
            "redact" => {
                let text = p.get("text").and_then(|v| v.as_str()).unwrap_or("");
                let raw_cookie = p.get("rawCookie").and_then(|v| v.as_str()).unwrap_or("").trim();
                let mut out = text.to_string();
                if raw_cookie.chars().count() >= 4 {
                    out = out.replace(raw_cookie, "••••");
                }
                for name in ["uin", "qm_keyst", "qqmusic_key", "MUSIC_U", "SESSDATA", "KuGoo", "__Secure-3PAPISID"] {
                    out = redact_field(&out, name);
                }
                json!({"ok": true, "text": out})
            }
            "classifyError" => {
                let status = p.get("status").and_then(|v| v.as_i64()).unwrap_or(0);
                let msg = p.get("message").and_then(|v| v.as_str()).unwrap_or("");
                let kind = classify_error(status, msg);
                json!({"ok": true, "kind": kind, "reloginRequired": kind == "auth"})
            }
            "response" => {
                let status = p.get("status").and_then(|v| v.as_i64()).unwrap_or(0);
                let body = p.get("body").cloned().unwrap_or(Value::Null);
                let err = p.get("message").and_then(|v| v.as_str()).unwrap_or("");
                if status >= 400 || !err.is_empty() {
                    json!({"ok": false, "error": {"code": classify_error(status, err), "status": status, "message": err}})
                } else {
                    json!({"ok": true, "body": body})
                }
            }
            "normalizeProxy" => {
                let raw = p.get("raw").and_then(|v| v.as_str());
                json!({"proxy": normalize_proxy(raw)})
            }
            "readSystemProxy" => {
                let env = p.get("env").cloned().unwrap_or(json!({}));
                let is_windows = p.get("isWindows").and_then(|v| v.as_bool()).unwrap_or(false);
                let skip = p.get("skipWindowsProcess").and_then(|v| v.as_bool()).unwrap_or(false);
                json!({"ok": true, "proxy": read_system_proxy(&env, is_windows, skip)})
            }
            "isDirectHost" => {
                let host = p.get("host").and_then(|v| v.as_str()).unwrap_or("");
                json!({"direct": is_direct_host(host)})
            }
            "isDirectUri" => {
                let url = p.get("url").and_then(|v| v.as_str()).unwrap_or("");
                let host = split_url(url).map(|(h, _)| h).unwrap_or_default();
                json!({"direct": host.is_empty() || is_direct_host(&host)})
            }
            "purposeForSource" => {
                let sid = p.get("sourceId").and_then(|v| v.as_str()).unwrap_or("");
                let sname = p.get("sourceName").and_then(|v| v.as_str()).unwrap_or("");
                let url = p.get("url").and_then(|v| v.as_str());
                let label = format!("{} {}", sid, sname);
                let mut overseas = looks_overseas(&label);
                if !overseas {
                    if let Some(u) = url {
                        if let Some((host, _)) = split_url(u) {
                            overseas = looks_overseas_host(&host);
                        }
                    }
                }
                json!({"purpose": if overseas { "overseasSource" } else { "domesticSource" }})
            }
            "isRetryableStatus" => {
                let code = p.get("statusCode").and_then(|v| v.as_i64()).unwrap_or(0);
                json!({"retryable": matches!(code, 403 | 408 | 425 | 429) || code >= 500})
            }
            "githubRoutes" => {
                let url = p.get("url").and_then(|v| v.as_str()).unwrap_or("");
                let prefixes: Vec<String> = p.get("prefixes").and_then(|v| v.as_array())
                    .map(|a| a.iter().filter_map(|x| x.as_str().map(|s| s.to_string())).collect()).unwrap_or_default();
                let cdns: Vec<String> = p.get("staticCdnHosts").and_then(|v| v.as_array())
                    .map(|a| a.iter().filter_map(|x| x.as_str().map(|s| s.to_string())).collect()).unwrap_or_default();
                json!({"routes": github_routes(url, &prefixes, &cdns)})
            }
            "snapshot" => self.snapshot(),
            _ => json!({"ok": false, "error": {"code": "unknown_action", "message": action}}),
        }
    }

    pub fn snapshot(&self) -> Value {
        json!({
            "activeSource": self.active_source,
            "sourcePriority": self.source_priority,
            "accounts": self.accounts,
            "savedCookies": self.saved_cookies.keys().collect::<Vec<_>>(),
            "hasCookies": !self.cookies.is_empty(),
            "lastRoute": self.last_route,
            "requestsSent": self.requests_sent,
        })
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn cookie_parse_mask_and_login_validation() {
        let raw = "MUSIC_U=abc123456789; __csrf=csrf-token; NMTID=xyz";
        let map = normalize_cookie(raw);
        assert_eq!(map.get("MUSIC_U").unwrap(), "abc123456789");
        assert!(cookie_has_login(raw, "ncm"));
        assert!(!cookie_has_login("foo=bar", "ncm"));
        let masked = mask_cookie(raw);
        assert!(masked.contains("MUSIC_U=••••6789"));
        assert!(!masked.contains("abc123456789"));
    }

    #[test]
    fn headers_merge_cookie_and_csrf() {
        let mut base = BTreeMap::new();
        base.insert("Accept".into(), "application/json".into());
        let h = build_headers("ncm", &base, "MUSIC_U=u; __csrf=c");
        assert_eq!(h.get("X-CSRF-Token").unwrap(), "c");
        assert!(h.get("Cookie").unwrap().contains("MUSIC_U=u"));
        assert_eq!(h.get("Accept").unwrap(), "application/json");
    }

    #[test]
    fn error_classification_and_route_priority() {
        assert_eq!(classify_error(401, ""), "auth");
        assert_eq!(classify_error(0, "需要会员"), "business");
        assert_eq!(classify_error(0, "request timeout"), "timeout");
        assert_eq!(route_plan("music.163.com", false)["mode"], "direct");
        assert_eq!(route_plan("api.example.com", true)["mode"], "proxy_preferred");
    }

    #[test]
    fn network_state_cookie_account_and_request_effect() {
        let mut s = NetworkState::default();
        let r = s.handle("setCookie", &json!({"sourceId": "ncm", "cookie": "MUSIC_U=abc123456; __csrf=x", "nowMs": 1}));
        assert_eq!(r["loggedIn"], true);
        let req = s.handle("request", &json!({"endpoint": "search.tracks", "url": "https://music.163.com/weapi/search", "sourceId": "ncm", "requestId": 9}));
        assert_eq!(req["ok"], true);
        assert_eq!(req["effect"]["type"], "http_request");
        assert!(req["effect"]["payload"]["headers"]["Cookie"].as_str().unwrap().contains("MUSIC_U"));
        let bad = s.handle("request", &json!({"endpoint": "aggregate.search", "url": "https://x"}));
        assert_eq!(bad["ok"], false);
    }

    #[test]
    fn proxy_direct_host_purpose_and_github_routes() {
        let mut s = NetworkState::default();
        assert_eq!(s.handle("normalizeProxy", &json!({"raw": " http=1.2.3.4:7890;https=5.6.7.8:8443 "}))["proxy"], "5.6.7.8:8443");
        assert_eq!(s.handle("normalizeProxy", &json!({"raw": "DIRECT"}))["proxy"], Value::Null);
        assert_eq!(s.handle("normalizeProxy", &json!({"raw": "[::1]:8080"}))["proxy"], "[::1]:8080");
        assert_eq!(s.handle("isDirectHost", &json!({"host": "192.168.1.2"}))["direct"], true);
        assert_eq!(s.handle("isDirectHost", &json!({"host": "8.8.8.8"}))["direct"], false);
        assert_eq!(s.handle("purposeForSource", &json!({"sourceId": "ytmusic"}))["purpose"], "overseasSource");
        assert_eq!(s.handle("purposeForSource", &json!({"sourceId": "netease"}))["purpose"], "domesticSource");
        let routes = s.handle("githubRoutes", &json!({
            "url": "https://raw.githubusercontent.com/o/r/main/a.json",
            "prefixes": ["https://gh-proxy.com/"],
            "staticCdnHosts": ["cdn.jsdelivr.net"]
        }))["routes"].clone();
        assert_eq!(routes[0]["id"], "direct");
        assert_eq!(routes[1]["uri"], "https://gh-proxy.com/https://raw.githubusercontent.com/o/r/main/a.json");
        assert_eq!(routes[2]["uri"], "https://cdn.jsdelivr.net/gh/o/r@main/a.json");
    }

    #[test]
    fn system_proxy_env_precedence_and_windows_output_parsers() {
        let mut s = NetworkState::default();
        let env = json!({"HTTPS_PROXY": "http=1.2.3.4:7890;https=5.6.7.8:8443", "HTTP_PROXY": "9.9.9.9:80"});
        let r = s.handle("readSystemProxy", &json!({"env": env, "isWindows": false, "skipWindowsProcess": true}));
        assert_eq!(r["proxy"], "5.6.7.8:8443");
        let direct = s.handle("readSystemProxy", &json!({"env": {"all_proxy": "socks5://[::1]:1080"}, "isWindows": false, "skipWindowsProcess": true}));
        assert_eq!(direct["proxy"], "[::1]:1080");
        let skip = s.handle("readSystemProxy", &json!({"env": {}, "isWindows": true, "skipWindowsProcess": true}));
        assert_eq!(skip["proxy"], Value::Null);
        let reg = "    ProxyEnable    REG_DWORD    0x1\r\n    ProxyServer    REG_SZ    127.0.0.1:7890\r\n";
        assert_eq!(reg_value(reg, "ProxyEnable").as_deref(), Some("0x1"));
        assert_eq!(reg_value(reg, "ProxyServer").as_deref(), Some("127.0.0.1:7890"));
        assert!(reg_value(reg, "Missing").is_none());
        let netsh_en = "Current WinHTTP proxy settings:\n\n    Proxy Server(s) :  http=127.0.0.1:7890\n";
        assert_eq!(netsh_proxy_value(netsh_en).as_deref(), Some("127.0.0.1:7890"));
        let netsh_zh = "当前的 WinHTTP 代理服务器设置:\n\n    代理服务器: 10.0.0.2:3128\n";
        assert_eq!(netsh_proxy_value(netsh_zh).as_deref(), Some("10.0.0.2:3128"));
    }
}
