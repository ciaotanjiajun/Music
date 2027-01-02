//! Rust 网络运行时：后台线程执行 HTTP 请求，Dart 通过非阻塞轮询获取结果与进度。
//!
//! 所有请求头、Cookie 透传、代理线路、超时、重定向、响应体编码与错误分类都在
//! 这里完成；Dart 只消费完成后的事件，不在主线程等待网络。

use base64::Engine as _;
use serde_json::{json, Value};
use std::collections::HashMap;
use std::io::Read;
use std::sync::atomic::{AtomicBool, AtomicU64, Ordering};
use std::sync::{Arc, Condvar, Mutex, OnceLock};
use std::time::{Duration, Instant};

const PROGRESS_MIN_INTERVAL: Duration = Duration::from_millis(100);

#[derive(Clone)]
struct Job {
    kind: String,
    done: bool,
    result: Value,
    progress: Value,
    /// 已记录但尚未被事件消费者取走的最新进度；多个写入合并为一条事件。
    progress_dirty: bool,
    /// 上一次对外发出进度事件的时间；同一任务最多每 100ms 上报一次。
    last_progress_at: Option<Instant>,
}

struct Runtime {
    next_id: AtomicU64,
    jobs: Mutex<HashMap<u64, Job>>,
    cancels: Mutex<HashMap<u64, Arc<AtomicBool>>>,
    event_cv: Condvar,
}

fn runtime() -> &'static Runtime {
    static RT: OnceLock<Runtime> = OnceLock::new();
    RT.get_or_init(|| Runtime {
        next_id: AtomicU64::new(1),
        jobs: Mutex::new(HashMap::new()),
        cancels: Mutex::new(HashMap::new()),
        event_cv: Condvar::new(),
    })
}

fn install_crypto_provider() {
    let _ = rustls::crypto::ring::default_provider().install_default();
}

fn timeout_ms(p: &Value, key: &str, default_ms: u64) -> u64 {
    p.get(key)
        .and_then(|v| v.as_u64())
        .filter(|v| *v > 0)
        .unwrap_or(default_ms)
}

pub(crate) fn build_agent(p: &Value, default_timeout_ms: u64) -> Result<ureq::Agent, (String, String)> {
    let total = timeout_ms(p, "timeoutMs", default_timeout_ms);
    let connect = timeout_ms(p, "connectMs", total.min(15_000));
    let read = timeout_ms(p, "readMs", total);
    let follow = p
        .get("followRedirects")
        .and_then(|v| v.as_bool())
        .unwrap_or(true);
    let response_ms = p.get("responseMs").and_then(|v| v.as_u64()).filter(|v| *v > 0);
    let proxy_url = p
        .get("proxy")
        .and_then(|v| v.as_str())
        .map(|s| s.trim())
        .filter(|s| !s.is_empty() && !s.eq_ignore_ascii_case("DIRECT"))
        .map(normalize_proxy_url);
    let key = format!("{}|{}|{}|{}|{}|{}", total, connect, read, follow as u8,
        response_ms.unwrap_or(0), proxy_url.as_deref().unwrap_or(""));
    static AGENTS: OnceLock<Mutex<HashMap<String, ureq::Agent>>> = OnceLock::new();
    let cache = AGENTS.get_or_init(|| Mutex::new(HashMap::new()));
    if let Ok(guard) = cache.lock() {
        if let Some(agent) = guard.get(&key) {
            return Ok(agent.clone());
        }
    }
    install_crypto_provider();
    let tls = ureq::tls::TlsConfig::builder()
        .provider(ureq::tls::TlsProvider::Rustls)
        .root_certs(ureq::tls::RootCerts::WebPki)
        .build();
    let mut builder = ureq::config::Config::builder()
        .tls_config(tls)
        .http_status_as_error(false)
        .max_redirects(if follow { 10 } else { 0 })
        .timeout_global(Some(Duration::from_millis(total)))
        .timeout_connect(Some(Duration::from_millis(connect)))
        .timeout_per_read(Some(Duration::from_millis(read)));
    if let Some(resp_ms) = response_ms {
        builder = builder.timeout_recv_response(Some(Duration::from_millis(resp_ms)));
    }
    if let Some(url) = proxy_url.as_deref() {
        match ureq::Proxy::new(url) {
            Ok(proxy) => builder = builder.proxy(Some(proxy)),
            Err(e) => return Err(("proxy".into(), e.to_string())),
        }
    }
    let agent = ureq::Agent::new_with_config(builder.build());
    if let Ok(mut guard) = cache.lock() {
        if guard.len() >= 32 { guard.clear(); }
        guard.insert(key, agent.clone());
    }
    Ok(agent)
}

fn normalize_proxy_url(raw: &str) -> String {
    let s = raw.trim();
    if let Some(rest) = s.strip_prefix("PROXY ").or_else(|| s.strip_prefix("proxy ")) {
        return format!("http://{}", rest.trim());
    }
    if s.starts_with("http://") || s.starts_with("https://") || s.starts_with("socks") {
        return s.to_string();
    }
    format!("http://{}", s)
}

fn classify_error(err: &ureq::Error) -> (String, bool, String) {
    match err {
        ureq::Error::Timeout(_) => ("timeout".to_string(), true, err.to_string()),
        ureq::Error::HostNotFound => ("connect".to_string(), true, err.to_string()),
        ureq::Error::ConnectionFailed => ("connect".to_string(), true, err.to_string()),
        ureq::Error::Io(io) => {
            let kind = io.kind();
            let is_timeout = matches!(kind, std::io::ErrorKind::TimedOut | std::io::ErrorKind::WouldBlock);
            let retryable = is_timeout
                || matches!(
                    kind,
                    std::io::ErrorKind::ConnectionRefused
                        | std::io::ErrorKind::ConnectionReset
                        | std::io::ErrorKind::ConnectionAborted
                        | std::io::ErrorKind::UnexpectedEof
                        | std::io::ErrorKind::BrokenPipe
                        | std::io::ErrorKind::NotConnected
                );
            (
                if is_timeout { "timeout" } else { "connect" }.to_string(),
                retryable,
                err.to_string(),
            )
        }
        ureq::Error::TooManyRedirects => ("redirect".to_string(), false, err.to_string()),
        ureq::Error::StatusCode(code) => ("http".to_string(), false, format!("HTTP {}", code)),
        _ => {
            let msg = err.to_string();
            let lower = msg.to_lowercase();
            let kind = if lower.contains("tls") || lower.contains("certificate") || lower.contains("handshake") {
                "tls"
            } else if lower.contains("timeout") {
                "timeout"
            } else if lower.contains("bad status") || lower.contains("connection") || lower.contains("resolve") {
                "connect"
            } else {
                "protocol"
            };
            (kind.to_string(), kind == "timeout" || kind == "connect", msg)
        }
    }
}

fn headers_to_object(headers: &ureq::http::HeaderMap) -> Value {
    let mut out = serde_json::Map::new();
    for (name, value) in headers.iter() {
        let key = name.as_str().to_lowercase();
        let text = value.to_str().unwrap_or("").to_string();
        if let Some(existing) = out.get_mut(&key) {
            if let Some(s) = existing.as_str() {
                let joined = format!("{}, {}", s, text);
                *existing = Value::String(joined);
                continue;
            }
        }
        out.insert(key, Value::String(text));
    }
    Value::Object(out)
}

fn run_request(p: &Value) -> Value {
    let url = p.get("url").and_then(|v| v.as_str()).unwrap_or("").trim();
    if url.is_empty() {
        return json!({"ok": false, "errorKind": "invalid", "retryable": false, "message": "空请求地址"});
    }
    let method = p
        .get("method")
        .and_then(|v| v.as_str())
        .unwrap_or("GET")
        .trim()
        .to_uppercase();
    let agent = match build_agent(p, 15_000) {
        Ok(a) => a,
        Err((kind, message)) => {
            return json!({"ok": false, "errorKind": kind, "retryable": false, "message": message});
        }
    };
    let mut builder = ureq::http::Request::builder().method(method.as_str()).uri(url);
    if let Some(headers) = p.get("headers").and_then(|v| v.as_object()) {
        for (k, v) in headers {
            if let Some(s) = v.as_str() {
                if !s.is_empty() {
                    builder = builder.header(k.as_str(), s);
                }
            }
        }
    }
    let body_bytes: Option<Vec<u8>> = if let Some(b64) = p.get("bodyBase64").and_then(|v| v.as_str()) {
        match base64::engine::general_purpose::STANDARD.decode(b64) {
            Ok(b) => Some(b),
            Err(e) => {
                return json!({"ok": false, "errorKind": "invalid", "retryable": false, "message": e.to_string()});
            }
        }
    } else if let Some(text) = p.get("bodyText").and_then(|v| v.as_str()) {
        Some(text.as_bytes().to_vec())
    } else {
        None
    };
    let started = std::time::Instant::now();
    let response = match body_bytes {
        Some(bytes) => match builder.body(bytes) {
            Ok(req) => agent.run(req),
            Err(e) => {
                return json!({"ok": false, "errorKind": "invalid", "retryable": false, "message": e.to_string()});
            }
        },
        None => match builder.body(()) {
            Ok(req) => agent.run(req),
            Err(e) => {
                return json!({"ok": false, "errorKind": "invalid", "retryable": false, "message": e.to_string()});
            }
        },
    };
    match response {
        Ok(mut resp) => {
            let status = resp.status().as_u16();
            let headers = headers_to_object(resp.headers());
            let final_url = ureq::ResponseExt::get_uri(&resp).to_string();
            let mut bytes = Vec::new();
            if method != "HEAD" {
                if let Err(e) = resp.body_mut().as_reader().read_to_end(&mut bytes) {
                    let wrapped = ureq::Error::Io(e);
                    let (kind, retryable, message) = classify_error(&wrapped);
                    return json!({
                        "ok": false,
                        "errorKind": kind,
                        "retryable": retryable,
                        "message": message,
                        "statusCode": status,
                    });
                }
            }
            let encoded = base64::engine::general_purpose::STANDARD.encode(&bytes);
            json!({
                "ok": true,
                "statusCode": status,
                "headers": headers,
                "bodyBase64": encoded,
                "finalUrl": final_url,
                "elapsedMs": started.elapsed().as_millis() as u64,
            })
        }
        Err(e) => {
            let (kind, retryable, message) = classify_error(&e);
            json!({
                "ok": false,
                "errorKind": kind,
                "retryable": retryable,
                "message": message,
            })
        }
    }
}

fn record_progress(job: &mut Job, received: i64, total: i64) -> bool {
    job.progress = json!({"received": received, "total": total});
    if job.progress_dirty {
        // 同一个 100ms 窗口里的后续进度只合并进最新值，不重复发事件。
        return false;
    }
    let now = Instant::now();
    if job
        .last_progress_at
        .map_or(true, |last| now.duration_since(last) >= PROGRESS_MIN_INTERVAL)
    {
        job.last_progress_at = Some(now);
        job.progress_dirty = true;
        return true;
    }
    false
}

fn set_progress(id: u64, received: i64, total: i64) {
    let rt = runtime();
    let mut notify = false;
    {
        let mut jobs = match rt.jobs.lock() {
            Ok(g) => g,
            Err(poisoned) => poisoned.into_inner(),
        };
        if let Some(job) = jobs.get_mut(&id) {
            notify = record_progress(job, received, total);
        }
    }
    if notify {
        rt.event_cv.notify_all();
    }
}

fn timeout_label(ms: u64) -> String {
    if ms < 1000 {
        format!("{} 毫秒", ms)
    } else {
        format!("{} 秒", ms / 1000)
    }
}

fn dl_error(message: String, canceled: bool) -> Value {
    json!({"ok": false, "canceled": canceled, "message": message})
}

fn read_meta_validator(meta_path: &str) -> Option<String> {
    let raw = std::fs::read_to_string(meta_path).ok()?;
    let v: Value = serde_json::from_str(&raw).ok()?;
    let etag = v.get("etag").and_then(|x| x.as_str()).unwrap_or("").trim();
    if !etag.is_empty() {
        return Some(etag.to_string());
    }
    let lm = v.get("lastModified").and_then(|x| x.as_str()).unwrap_or("").trim();
    if lm.is_empty() {
        None
    } else {
        Some(lm.to_string())
    }
}

fn save_meta(meta_path: &str, etag: &str, last_modified: &str, replace: bool) {
    if etag.is_empty() && last_modified.is_empty() {
        if replace {
            let _ = std::fs::remove_file(meta_path);
        }
        return;
    }
    let mut obj = serde_json::Map::new();
    if !etag.is_empty() {
        obj.insert("etag".into(), Value::String(etag.to_string()));
    }
    if !last_modified.is_empty() {
        obj.insert("lastModified".into(), Value::String(last_modified.to_string()));
    }
    if let Ok(raw) = serde_json::to_string(&Value::Object(obj)) {
        let _ = std::fs::write(meta_path, raw);
    }
}

fn delete_quiet(path: &str) {
    let _ = std::fs::remove_file(path);
}

fn parse_range_header(raw: &str) -> Option<(i64, i64, Option<i64>)> {
    let trimmed = raw.trim();
    let rest = crate::storage::strip_bytes_unit(trimmed)?;
    let (span, total_raw) = rest.split_once('/')?;
    let (start_s, end_s) = span.split_once('-')?;
    let start = start_s.trim().parse::<i64>().ok()?;
    let end = end_s.trim().parse::<i64>().ok()?;
    let total = if total_raw.trim() == "*" {
        None
    } else {
        Some(total_raw.trim().parse::<i64>().ok()?)
    };
    Some((start, end, total))
}

fn parse_unsatisfied_header(raw: &str) -> Option<Option<i64>> {
    let trimmed = raw.trim();
    let rest = crate::storage::strip_bytes_unit(trimmed)?;
    let total_raw = rest.strip_prefix("*/")?.trim();
    if total_raw == "*" {
        Some(None)
    } else {
        Some(Some(total_raw.parse::<i64>().ok()?))
    }
}

fn header_value(headers: &ureq::http::HeaderMap, name: &str) -> String {
    headers
        .get(name)
        .and_then(|v| v.to_str().ok())
        .unwrap_or("")
        .trim()
        .to_string()
}

fn header_i64(headers: &ureq::http::HeaderMap, name: &str) -> i64 {
    headers
        .get(name)
        .and_then(|v| v.to_str().ok())
        .and_then(|s| s.trim().parse::<i64>().ok())
        .unwrap_or(-1)
}

fn finalize_download(
    final_path: &str,
    part_path: &str,
    meta_path: &str,
    bytes: i64,
) -> Value {
    if std::path::Path::new(final_path).exists() {
        let _ = std::fs::remove_file(final_path);
    }
    match std::fs::rename(part_path, final_path) {
        Ok(_) => {
            delete_quiet(meta_path);
            json!({
                "ok": true,
                "path": final_path,
                "bytes": bytes,
                "skippedExisting": false,
            })
        }
        Err(e) => dl_error(format!("写入文件失败 | {}", e), false),
    }
}

fn write_body_to_part(
    resp: &mut ureq::http::Response<ureq::Body>,
    part_path: &str,
    append: bool,
    offset: i64,
    total: i64,
    fallback_total: i64,
    cancel: &Arc<AtomicBool>,
    job_id: u64,
) -> Result<i64, (String, bool)> {
    use std::io::Write;
    let mut opts = std::fs::OpenOptions::new();
    opts.create(true).write(true);
    if append {
        opts.append(true);
    } else {
        opts.truncate(true);
    }
    let mut file = opts
        .open(part_path)
        .map_err(|e| (format!("写入文件失败：{}", e), false))?;
    let mut reader = resp.body_mut().as_reader();
    let mut buf = [0u8; 16 * 1024];
    let mut received: i64 = 0;
    loop {
        if cancel.load(Ordering::SeqCst) {
            drop(file);
            return Err((String::new(), true));
        }
        let n = match reader.read(&mut buf) {
            Ok(0) => break,
            Ok(n) => n,
            Err(e) => {
                if cancel.load(Ordering::SeqCst) {
                    return Err((String::new(), true));
                }
                let wrapped = ureq::Error::Io(e);
                let (kind, _retryable, msg) = classify_error(&wrapped);
                if kind == "timeout" {
                    return Err((format!("读取超时 | {}", msg), false));
                }
                return Err((format!("网络错误：{}", msg), false));
            }
        };
        if let Err(e) = file.write_all(&buf[..n]) {
            return Err((format!("写入文件失败：{}", e), false));
        }
        received += n as i64;
        let shown_total = if total > 0 {
            total
        } else if fallback_total > 0 {
            fallback_total
        } else {
            -1
        };
        set_progress(job_id, offset + received, shown_total);
    }
    if let Err(e) = file.flush() {
        return Err((format!("写入文件失败：{}", e), false));
    }
    Ok(received)
}

fn timeout_error_message(err: &ureq::Error, p: &Value) -> Option<String> {
    match err {
        ureq::Error::Timeout(t) => {
            let total = timeout_ms(p, "timeoutMs", 600_000);
            let connect = timeout_ms(p, "connectMs", total.min(15_000));
            let read = timeout_ms(p, "readMs", total);
            let response = timeout_ms(p, "responseMs", total.min(20_000));
            let msg = match t {
                ureq::Timeout::PerRead => format!("读取超时 | {} 无数据", timeout_label(read)),
                ureq::Timeout::Connect | ureq::Timeout::Resolve => {
                    format!("连接超时 | {}", timeout_label(connect))
                }
                ureq::Timeout::Global => format!("下载超时 | {}", timeout_label(total)),
                ureq::Timeout::RecvResponse => format!("等待响应超时 | {}", timeout_label(response)),
                _ => format!("等待响应超时 | {}", timeout_label(response)),
            };
            Some(msg)
        }
        _ => None,
    }
}

fn run_download(p: &Value, cancel: &Arc<AtomicBool>, job_id: u64) -> Value {
    let url = p.get("url").and_then(|v| v.as_str()).unwrap_or("").trim().to_string();
    let directory = p.get("directory").and_then(|v| v.as_str()).unwrap_or("").to_string();
    let stem = p.get("stem").and_then(|v| v.as_str()).unwrap_or("").to_string();
    let user_agent = p.get("userAgent").and_then(|v| v.as_str()).unwrap_or("").to_string();
    let replace_existing = p
        .get("replaceExisting")
        .and_then(|v| v.as_bool())
        .unwrap_or(false);
    let fallback_size = p
        .get("fallbackSize")
        .and_then(|v| v.as_i64())
        .unwrap_or(-1);
    let explicit_final = p
        .get("finalPath")
        .and_then(|v| v.as_str())
        .unwrap_or("")
        .trim()
        .to_string();
    let final_path = if !explicit_final.is_empty() {
        if let Some(parent) = std::path::Path::new(&explicit_final).parent() {
            if !parent.as_os_str().is_empty() {
                if let Err(e) = std::fs::create_dir_all(parent) {
                    return dl_error(format!("无法创建下载目录 | {}", e), false);
                }
            }
        }
        explicit_final
    } else {
        let ext_value = crate::storage::audio_extension_from_url(&url);
        let extension = match ext_value.as_str() {
            Some(s) => s.to_string(),
            None => {
                let list = crate::storage::SUPPORTED_AUDIO_EXTENSIONS.join(" / ");
                return dl_error(format!("下载地址缺少受支持的音频扩展名 | {}", list), false);
            }
        };
        let file_name = format!("{}{}", crate::storage::safe_download_stem(&stem), extension);
        if let Err(e) = std::fs::create_dir_all(&directory) {
            return dl_error(format!("无法创建下载目录 | {}", e), false);
        }
        std::path::Path::new(&directory)
            .join(&file_name)
            .to_string_lossy()
            .to_string()
    };
    if replace_existing {
        delete_quiet(&final_path);
        delete_quiet(&format!("{}.part", final_path));
        delete_quiet(&format!("{}.part.meta", final_path));
    }
    if let Ok(meta) = std::fs::metadata(&final_path) {
        if meta.len() > 0 && !replace_existing {
            return json!({
                "ok": true,
                "path": final_path,
                "bytes": meta.len() as i64,
                "skippedExisting": true,
            });
        }
        let _ = std::fs::remove_file(&final_path);
    }
    let part_path = format!("{}.part", final_path);
    let meta_path = format!("{}.part.meta", final_path);
    let agent = match build_agent(p, 600_000) {
        Ok(a) => a,
        Err((_kind, message)) => return dl_error(format!("下载失败：{}", message), false),
    };
    let mut can_restart_from_zero = true;
    loop {
        if cancel.load(Ordering::SeqCst) {
            delete_quiet(&part_path);
            delete_quiet(&meta_path);
            return dl_error("已取消".into(), true);
        }
        let mut existing: i64 = std::fs::metadata(&part_path)
            .map(|m| m.len() as i64)
            .unwrap_or(0);
        if existing <= 0 {
            existing = 0;
            delete_quiet(&part_path);
            delete_quiet(&meta_path);
        }
        let mut builder = ureq::http::Request::builder().method("GET").uri(&url);
        if let Some(headers) = p.get("headers").and_then(|v| v.as_object()) {
            for (k, v) in headers {
                if let Some(s) = v.as_str() {
                    if !s.is_empty() {
                        builder = builder.header(k.as_str(), s);
                    }
                }
            }
        }
        if !user_agent.is_empty() {
            builder = builder.header("User-Agent", user_agent.as_str());
        }
        builder = builder.header("Accept-Encoding", "identity");
        if existing > 0 {
            builder = builder.header("Range", format!("bytes={}-", existing));
            if let Some(validator) = read_meta_validator(&meta_path) {
                builder = builder.header("If-Range", validator);
            }
        }
        let request = match builder.body(()) {
            Ok(r) => r,
            Err(e) => return dl_error(format!("下载失败：{}", e), false),
        };
        let mut resp = match agent.run(request) {
            Ok(r) => r,
            Err(e) => {
                if cancel.load(Ordering::SeqCst) {
                    delete_quiet(&part_path);
                    delete_quiet(&meta_path);
                    return dl_error("已取消".into(), true);
                }
                if let Some(msg) = timeout_error_message(&e, p) {
                    return dl_error(msg, false);
                }
                let (_kind, _retryable, msg) = classify_error(&e);
                return dl_error(format!("网络错误：{}", msg), false);
            }
        };
        if cancel.load(Ordering::SeqCst) {
            delete_quiet(&part_path);
            delete_quiet(&meta_path);
            return dl_error("已取消".into(), true);
        }
        let status = resp.status().as_u16();
        let resp_headers = resp.headers().clone();
        if status == 206 {
            let cr = parse_range_header(&header_value(&resp_headers, "content-range"));
            let valid_range = existing > 0
                && matches!(
                    cr,
                    Some((start, end, Some(total))) if start == existing && end >= start && end < total
                );
            if !valid_range {
                drop(resp);
                delete_quiet(&part_path);
                delete_quiet(&meta_path);
                if can_restart_from_zero {
                    can_restart_from_zero = false;
                    continue;
                }
                return dl_error("下载分段范围异常，已取消续传".into(), false);
            }
            let total = cr.unwrap().2.unwrap();
            let etag = header_value(&resp_headers, "etag");
            let last_modified = header_value(&resp_headers, "last-modified");
            save_meta(&meta_path, &etag, &last_modified, false);
            let received = match write_body_to_part(
                &mut resp,
                &part_path,
                true,
                existing,
                total,
                fallback_size,
                cancel,
                job_id,
            ) {
                Ok(n) => n,
                Err((msg, canceled)) => {
                    if canceled {
                        delete_quiet(&part_path);
                        delete_quiet(&meta_path);
                        return dl_error("已取消".into(), true);
                    }
                    return dl_error(msg, false);
                }
            };
            let full_bytes = existing + received;
            if let Some(msg) = crate::storage::content_length_error(total, full_bytes).as_str() {
                return dl_error(msg.to_string(), false);
            }
            return finalize_download(&final_path, &part_path, &meta_path, full_bytes);
        }
        if status == 200 {
            delete_quiet(&meta_path);
            let etag = header_value(&resp_headers, "etag");
            let last_modified = header_value(&resp_headers, "last-modified");
            save_meta(&meta_path, &etag, &last_modified, true);
            let expected = header_i64(&resp_headers, "content-length");
            let received = match write_body_to_part(
                &mut resp,
                &part_path,
                false,
                0,
                expected,
                fallback_size,
                cancel,
                job_id,
            ) {
                Ok(n) => n,
                Err((msg, canceled)) => {
                    if canceled {
                        delete_quiet(&part_path);
                        delete_quiet(&meta_path);
                        return dl_error("已取消".into(), true);
                    }
                    return dl_error(msg, false);
                }
            };
            if let Some(msg) = crate::storage::content_length_error(expected, received).as_str() {
                return dl_error(msg.to_string(), false);
            }
            return finalize_download(&final_path, &part_path, &meta_path, received);
        }
        if status == 416 {
            drop(resp);
            let total = parse_unsatisfied_header(&header_value(&resp_headers, "content-range"))
                .flatten();
            if existing > 0 && total == Some(existing) {
                set_progress(job_id, existing, existing);
                return finalize_download(&final_path, &part_path, &meta_path, existing);
            }
            delete_quiet(&part_path);
            delete_quiet(&meta_path);
            if can_restart_from_zero {
                can_restart_from_zero = false;
                continue;
            }
            return dl_error("下载失败 | HTTP 416".into(), false);
        }
        drop(resp);
        return json!({
            "ok": false,
            "canceled": false,
            "statusCode": status,
            "message": format!("下载失败 | HTTP {}", status),
        });
    }
}

fn fnv1a_utf16(raw: &str) -> u32 {
    let mut hash: u32 = 0x811C_9DC5;
    for unit in raw.encode_utf16() {
        hash ^= unit as u32;
        hash = hash.wrapping_mul(0x0100_0193);
    }
    hash & 0x7FFF_FFFF
}

fn cache_ext_from_mime(mime: &str) -> Option<&'static str> {
    let m = mime.to_lowercase();
    if m.contains("flac") {
        Some("flac")
    } else if m.contains("mpeg") || m.contains("mp3") {
        Some("mp3")
    } else if m.contains("mp4") || m.contains("m4a") {
        Some("m4a")
    } else if m.contains("ogg") || m.contains("opus") {
        Some("ogg")
    } else if m.contains("wav") {
        Some("wav")
    } else if m.contains("aac") {
        Some("aac")
    } else {
        None
    }
}

fn cache_ext_from_url(url: &str) -> Option<String> {
    let path = url.split(['?', '#']).next().unwrap_or("");
    let seg = path.rsplit('/').next().unwrap_or("");
    seg.rsplit_once('.').map(|(_, e)| e.to_lowercase()).filter(|e| {
        matches!(
            e.as_str(),
            "mp3" | "flac" | "m4a" | "aac" | "ogg" | "oga" | "opus" | "wav"
        )
    })
}

fn run_audio_cache(p: &Value, cancel: &Arc<AtomicBool>) -> Value {
    use std::io::Write;
    let url = p.get("url").and_then(|v| v.as_str()).unwrap_or("").trim().to_string();
    let cache_dir = p.get("cacheDir").and_then(|v| v.as_str()).unwrap_or("").to_string();
    let key = p.get("key").and_then(|v| v.as_str()).unwrap_or("").to_string();
    let user_agent = p.get("userAgent").and_then(|v| v.as_str()).unwrap_or("").to_string();
    let max_bytes = p
        .get("maxBytes")
        .and_then(|v| v.as_u64())
        .filter(|v| *v > 0)
        .unwrap_or(2 * 1024 * 1024 * 1024);
    let old_file = p.get("oldFile").and_then(|v| v.as_str()).unwrap_or("");
    let cover_url = p.get("coverUrl").and_then(|v| v.as_str()).unwrap_or("");
    if url.is_empty() || cache_dir.is_empty() || key.is_empty() {
        return dl_error("缓存参数无效".into(), false);
    }
    let uri = match url.parse::<ureq::http::Uri>() {
        Ok(u) => u,
        Err(_) => return dl_error("缓存地址无效".into(), false),
    };
    if let Err(e) = std::fs::create_dir_all(&cache_dir) {
        return dl_error(format!("无法创建缓存目录：{}", e), false);
    }
    let hash = format!("{:08x}", fnv1a_utf16(&key));
    let stamp = std::time::SystemTime::now()
        .duration_since(std::time::UNIX_EPOCH)
        .map(|d| d.as_micros())
        .unwrap_or(0);
    let tmp_path = std::path::Path::new(&cache_dir)
        .join(format!("{}.{}.part", hash, stamp))
        .to_string_lossy()
        .to_string();
    let cleanup_tmp = || {
        let _ = std::fs::remove_file(&tmp_path);
    };
    let agent = match build_agent(p, 600_000) {
        Ok(a) => a,
        Err((_k, m)) => return dl_error(format!("下载失败：{}", m), false),
    };
    let mut builder = ureq::http::Request::builder().method("GET").uri(uri);
    if let Some(headers) = p.get("headers").and_then(|v| v.as_object()) {
        for (k, v) in headers {
            if let Some(s) = v.as_str() {
                if !s.is_empty() {
                    builder = builder.header(k.as_str(), s);
                }
            }
        }
    }
    if !user_agent.is_empty() {
        builder = builder.header("User-Agent", user_agent.as_str());
    }
    let request = match builder.body(()) {
        Ok(r) => r,
        Err(e) => return dl_error(format!("缓存地址无效：{}", e), false),
    };
    let mut resp = match agent.run(request) {
        Ok(r) => r,
        Err(e) => {
            if cancel.load(Ordering::SeqCst) {
                return dl_error("已取消".into(), true);
            }
            if let Some(msg) = timeout_error_message(&e, p) {
                return dl_error(msg, false);
            }
            let (_k, _r, msg) = classify_error(&e);
            return dl_error(format!("网络错误：{}", msg), false);
        }
    };
    let status = resp.status().as_u16();
    if !(200..300).contains(&status) {
        return json!({"ok": false, "canceled": false, "statusCode": status, "message": format!("HTTP {}", status)});
    }
    let content_type = header_value(resp.headers(), "content-type");
    let mime = content_type.split(';').next().unwrap_or("").trim().to_lowercase();
    if mime.starts_with("text/") || mime.contains("json") {
        return dl_error("缓存响应不是音频".into(), false);
    }
    let mut file = match std::fs::File::create(&tmp_path) {
        Ok(f) => f,
        Err(e) => return dl_error(format!("写入文件失败：{}", e), false),
    };
    let mut reader = resp.body_mut().as_reader();
    let mut buf = [0u8; 16 * 1024];
    let mut total: u64 = 0;
    let mut head = Vec::new();
    loop {
        if cancel.load(Ordering::SeqCst) {
            drop(file);
            cleanup_tmp();
            return dl_error("已取消".into(), true);
        }
        let n = match reader.read(&mut buf) {
            Ok(0) => break,
            Ok(n) => n,
            Err(e) => {
                drop(file);
                cleanup_tmp();
                if cancel.load(Ordering::SeqCst) {
                    return dl_error("已取消".into(), true);
                }
                let wrapped = ureq::Error::Io(e);
                if let Some(msg) = timeout_error_message(&wrapped, p) {
                    return dl_error(msg, false);
                }
                let (_k, _r, msg) = classify_error(&wrapped);
                return dl_error(format!("网络错误：{}", msg), false);
            }
        };
        total += n as u64;
        if total > max_bytes {
            drop(file);
            cleanup_tmp();
            return dl_error("音频超过缓存容量上限".into(), false);
        }
        if head.len() < 16 {
            let take = (16 - head.len()).min(n);
            head.extend_from_slice(&buf[..take]);
        }
        if let Err(e) = file.write_all(&buf[..n]) {
            drop(file);
            cleanup_tmp();
            return dl_error(format!("写入文件失败：{}", e), false);
        }
    }
    if let Err(e) = file.flush() {
        cleanup_tmp();
        return dl_error(format!("写入文件失败：{}", e), false);
    }
    drop(file);
    if total == 0 {
        cleanup_tmp();
        return dl_error("缓存内容为空".into(), false);
    }
    let fallback = cache_ext_from_mime(&mime)
        .map(|s| s.to_string())
        .or_else(|| cache_ext_from_url(&url))
        .unwrap_or_else(|| {
            if cover_url.to_lowercase().ends_with(".flac") {
                "flac".to_string()
            } else {
                "mp3".to_string()
            }
        });
    let ext = crate::encrypted::sniff_audio_ext(&head, 0, &fallback);
    let ext = if ext.is_empty() { "mp3".to_string() } else { ext };
    let final_name = format!("{}.{}", hash, ext);
    let final_path = std::path::Path::new(&cache_dir)
        .join(&final_name)
        .to_string_lossy()
        .to_string();
    if !old_file.is_empty() && old_file != final_name {
        let _ = std::fs::remove_file(std::path::Path::new(&cache_dir).join(old_file));
    }
    if std::path::Path::new(&final_path).exists() {
        let _ = std::fs::remove_file(&final_path);
    }
    if std::fs::rename(&tmp_path, &final_path).is_err() {
        match std::fs::copy(&tmp_path, &final_path) {
            Ok(_) => {
                let _ = std::fs::remove_file(&tmp_path);
            }
            Err(e) => {
                cleanup_tmp();
                return dl_error(format!("写入文件失败：{}", e), false);
            }
        }
    }
    json!({
        "ok": true,
        "path": final_path,
        "file": final_name,
        "size": total as i64,
    })
}

fn run_image_fetch(p: &Value, cancel: &Arc<AtomicBool>) -> Value {
    use std::io::Write;
    let url = p.get("url").and_then(|v| v.as_str()).unwrap_or("").trim().to_string();
    let prefix = p.get("pathPrefix").and_then(|v| v.as_str()).unwrap_or("").trim().to_string();
    let max_bytes = p
        .get("maxBytes")
        .and_then(|v| v.as_u64())
        .filter(|v| *v > 0)
        .unwrap_or(16 * 1024 * 1024);
    if url.is_empty() || prefix.is_empty() {
        return dl_error("图片下载参数无效".into(), false);
    }
    let tmp_path = format!("{}.cover.part", prefix);
    let cleanup = || {
        let _ = std::fs::remove_file(&tmp_path);
    };
    let agent = match build_agent(p, 15_000) {
        Ok(a) => a,
        Err((_k, m)) => return dl_error(format!("下载失败：{}", m), false),
    };
    let mut builder = ureq::http::Request::builder().method("GET").uri(url.as_str());
    if let Some(headers) = p.get("headers").and_then(|v| v.as_object()) {
        for (k, v) in headers {
            if let Some(s) = v.as_str() {
                if !s.is_empty() {
                    builder = builder.header(k.as_str(), s);
                }
            }
        }
    }
    let request = match builder.body(()) {
        Ok(r) => r,
        Err(e) => return dl_error(format!("图片地址无效：{}", e), false),
    };
    let mut resp = match agent.run(request) {
        Ok(r) => r,
        Err(e) => {
            if cancel.load(Ordering::SeqCst) {
                return dl_error("已取消".into(), true);
            }
            let (_k, _r, msg) = classify_error(&e);
            return dl_error(format!("网络错误：{}", msg), false);
        }
    };
    if resp.status().as_u16() != 200 {
        return json!({
            "ok": false,
            "canceled": false,
            "statusCode": resp.status().as_u16(),
            "message": format!("HTTP {}", resp.status().as_u16()),
        });
    }
    let content_type = header_value(resp.headers(), "content-type");
    let mime = content_type.split(';').next().unwrap_or("").trim().to_lowercase();
    if mime.contains("html") || mime.starts_with("text/") {
        return dl_error("响应不是图片".into(), false);
    }
    let mut file = match std::fs::File::create(&tmp_path) {
        Ok(f) => f,
        Err(e) => return dl_error(format!("写入文件失败：{}", e), false),
    };
    let mut reader = resp.body_mut().as_reader();
    let mut buf = [0u8; 16 * 1024];
    let mut total: u64 = 0;
    let mut head = Vec::new();
    loop {
        if cancel.load(Ordering::SeqCst) {
            drop(file);
            cleanup();
            return dl_error("已取消".into(), true);
        }
        let n = match reader.read(&mut buf) {
            Ok(0) => break,
            Ok(n) => n,
            Err(e) => {
                drop(file);
                cleanup();
                let wrapped = ureq::Error::Io(e);
                let (_k, _r, msg) = classify_error(&wrapped);
                return dl_error(format!("网络错误：{}", msg), false);
            }
        };
        total += n as u64;
        if total > max_bytes {
            drop(file);
            cleanup();
            return dl_error("图片超过大小上限".into(), false);
        }
        if head.len() < 12 {
            let take = (12 - head.len()).min(n);
            head.extend_from_slice(&buf[..take]);
        }
        if let Err(e) = file.write_all(&buf[..n]) {
            drop(file);
            cleanup();
            return dl_error(format!("写入文件失败：{}", e), false);
        }
    }
    let _ = file.flush();
    drop(file);
    if total < 32 {
        cleanup();
        return dl_error("图片内容为空".into(), false);
    }
    let ext = match crate::storage::sniff_image_ext(&head).as_str() {
        Some(s) => s.to_string(),
        None => {
            cleanup();
            return dl_error("无法识别图片格式".into(), false);
        }
    };
    let final_path = format!("{}{}", prefix, ext);
    if std::path::Path::new(&final_path).exists() {
        let _ = std::fs::remove_file(&final_path);
    }
    if std::fs::rename(&tmp_path, &final_path).is_err() {
        cleanup();
        return dl_error("写入文件失败".into(), false);
    }
    json!({"ok": true, "path": final_path, "ext": ext, "size": total as i64})
}

fn submit_job(kind: &str, payload: Value) -> u64 {
    let rt = runtime();
    let id = rt.next_id.fetch_add(1, Ordering::SeqCst);
    let cancel = Arc::new(AtomicBool::new(false));
    rt.jobs.lock().unwrap().insert(
        id,
        Job {
            kind: kind.to_string(),
            done: false,
            result: Value::Null,
            progress: Value::Null,
            progress_dirty: false,
            last_progress_at: None,
        },
    );
    rt.cancels.lock().unwrap().insert(id, cancel.clone());
    let cancel_for_thread = cancel.clone();
    let kind_owned = kind.to_string();
    let _ = std::thread::Builder::new()
        .name(format!("music-http-{}", id))
        .spawn(move || {
            let result = if kind_owned == "request" {
                run_request(&payload)
            } else if kind_owned == "download" {
                run_download(&payload, &cancel_for_thread, id)
            } else if kind_owned == "audio_cache" {
                run_audio_cache(&payload, &cancel_for_thread)
            } else if kind_owned == "image_fetch" {
                run_image_fetch(&payload, &cancel_for_thread)
            } else {
                json!({"ok": false, "errorKind": "unknown", "retryable": false, "message": kind_owned})
            };
            let rt = runtime();
            rt.cancels.lock().unwrap().remove(&id);
            {
                let mut jobs = match rt.jobs.lock() {
                    Ok(g) => g,
                    Err(poisoned) => poisoned.into_inner(),
                };
                if let Some(job) = jobs.get_mut(&id) {
                    job.done = true;
                    job.result = result;
                }
            }
            rt.event_cv.notify_all();
        });
    id
}

fn drain_events(jobs: &mut HashMap<u64, Job>) -> Value {
    let mut completed = Vec::new();
    let mut progress = Vec::new();
    let mut finished_ids = Vec::new();
    for (id, job) in jobs.iter_mut() {
        if job.done {
            completed.push(json!({
                "id": id,
                "kind": job.kind,
                "result": job.result,
                "progress": job.progress,
            }));
            finished_ids.push(*id);
        } else if job.progress_dirty {
            job.progress_dirty = false;
            progress.push(json!({
                "id": id,
                "kind": job.kind,
                "progress": job.progress,
            }));
        }
    }
    for id in finished_ids {
        jobs.remove(&id);
    }
    json!({"completed": completed, "progress": progress})
}

/// 阻塞等待任意 HTTP 任务完成或节流后的进度事件，仅供 Dart 后台 isolate 调用。
///
/// 等待在 Rust `Condvar` 上完成，不持有全局 `MusicCore` 锁，UI isolate 的其他
/// 核心命令不会被阻塞。超时返回空事件列表。
pub fn wait_events_json(timeout_ms: u64) -> String {
    let rt = runtime();
    let timeout = Duration::from_millis(timeout_ms.clamp(1, 60_000));
    let deadline = Instant::now() + timeout;
    let mut jobs = match rt.jobs.lock() {
        Ok(g) => g,
        Err(poisoned) => poisoned.into_inner(),
    };
    loop {
        let events = drain_events(&mut jobs);
        let has_completed = events
            .get("completed")
            .and_then(|v| v.as_array())
            .map_or(false, |a| !a.is_empty());
        let has_progress = events
            .get("progress")
            .and_then(|v| v.as_array())
            .map_or(false, |a| !a.is_empty());
        if has_completed || has_progress {
            return events.to_string();
        }
        let now = Instant::now();
        if now >= deadline {
            return events.to_string();
        }
        let (guard, wait_result) = match rt.event_cv.wait_timeout(jobs, deadline - now) {
            Ok(v) => v,
            Err(poisoned) => poisoned.into_inner(),
        };
        jobs = guard;
        if wait_result.timed_out() {
            return drain_events(&mut jobs).to_string();
        }
    }
}

pub fn handle(action: &str, p: &Value) -> Value {
    match action {
        "requestSync" => run_request(p),
        "submitRequest" => {
            let id = submit_job("request", p.clone());
            json!({"ok": true, "id": id})
        }
        "submitDownload" => {
            let id = submit_job("download", p.clone());
            json!({"ok": true, "id": id})
        }
        "submitAudioCache" => {
            let id = submit_job("audio_cache", p.clone());
            json!({"ok": true, "id": id})
        }
        "submitImageFetch" => {
            let id = submit_job("image_fetch", p.clone());
            json!({"ok": true, "id": id})
        }
        "poll" => {
            let rt = runtime();
            let mut jobs = match rt.jobs.lock() {
                Ok(g) => g,
                Err(poisoned) => poisoned.into_inner(),
            };
            drain_events(&mut jobs)
        }
        "cancel" => {
            let id = p.get("id").and_then(|v| v.as_u64()).unwrap_or(0);
            let rt = runtime();
            let flag = rt.cancels.lock().unwrap().get(&id).cloned();
            if let Some(flag) = flag {
                flag.store(true, Ordering::SeqCst);
                json!({"ok": true, "canceled": true})
            } else {
                json!({"ok": true, "canceled": false})
            }
        }
        "jobCount" => {
            let rt = runtime();
            let n = rt.jobs.lock().unwrap().len();
            json!({"count": n})
        }
        _ => json!({"ok": false, "error": {"code": "unknown_action", "message": action}}),
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::io::Write;
    use std::net::TcpListener;

    static HTTP_TEST_LOCK: Mutex<()> = Mutex::new(());

    #[test]
    fn request_job_round_trip_over_local_http() {
        let _guard = HTTP_TEST_LOCK.lock().unwrap_or_else(|p| p.into_inner());
        let listener = TcpListener::bind("127.0.0.1:0").unwrap();
        let addr = listener.local_addr().unwrap();
        let server = std::thread::spawn(move || {
            let (mut stream, _) = listener.accept().unwrap();
            let mut buf = [0u8; 2048];
            let _ = stream.read(&mut buf);
            let body = b"{\"ok\":true}";
            let head = format!(
                "HTTP/1.1 200 OK\r\nContent-Type: application/json\r\nContent-Length: {}\r\nConnection: close\r\n\r\n",
                body.len()
            );
            stream.write_all(head.as_bytes()).unwrap();
            stream.write_all(body).unwrap();
            stream.flush().unwrap();
        });
        let submit = handle(
            "submitRequest",
            &json!({
                "method": "GET",
                "url": format!("http://{}/ping", addr),
                "timeoutMs": 5000
            }),
        );
        let id = submit["id"].as_u64().unwrap();
        let deadline = std::time::Instant::now() + Duration::from_secs(5);
        let mut result = Value::Null;
        while std::time::Instant::now() < deadline {
            let polled = handle("poll", &json!({}));
            if let Some(arr) = polled["completed"].as_array() {
                for item in arr {
                    if item["id"].as_u64() == Some(id) {
                        result = item["result"].clone();
                    }
                }
            }
            if result.is_object() {
                break;
            }
            std::thread::sleep(Duration::from_millis(10));
        }
        server.join().unwrap();
        assert_eq!(result["ok"], true);
        assert_eq!(result["statusCode"], 200);
        let body = base64::engine::general_purpose::STANDARD
            .decode(result["bodyBase64"].as_str().unwrap())
            .unwrap();
        assert_eq!(String::from_utf8(body).unwrap(), "{\"ok\":true}");
    }
    #[test]
    fn progress_events_are_throttled_and_only_latest_is_kept() {
        let _guard = HTTP_TEST_LOCK.lock().unwrap_or_else(|p| p.into_inner());
        let mut job = Job {
            kind: "download".into(),
            done: false,
            result: Value::Null,
            progress: Value::Null,
            progress_dirty: false,
            last_progress_at: None,
        };
        assert!(record_progress(&mut job, 16, 1000));
        // 100ms 窗口内连续进度只更新最新值，不重复发事件。
        assert!(!record_progress(&mut job, 32, 1000));
        assert!(!record_progress(&mut job, 48, 1000));
        assert_eq!(job.progress["received"], 48);
        let mut jobs = HashMap::new();
        jobs.insert(7u64, job);
        let events = drain_events(&mut jobs);
        let progress = events["progress"].as_array().unwrap();
        assert_eq!(progress.len(), 1);
        assert_eq!(progress[0]["id"], 7);
        assert_eq!(progress[0]["progress"]["received"], 48);
        // 取走事件后同一 100ms 窗口仍不会立刻重发；窗口外才发下一条。
        let job = jobs.get_mut(&7).unwrap();
        assert!(!job.progress_dirty);
        assert!(!record_progress(job, 64, 1000));
        job.last_progress_at = Some(Instant::now() - PROGRESS_MIN_INTERVAL - Duration::from_millis(1));
        assert!(record_progress(job, 80, 1000));
        let events = drain_events(&mut jobs);
        assert_eq!(events["progress"][0]["progress"]["received"], 80);
    }

    #[test]
    fn wait_events_blocks_in_rust_until_job_completes() {
        let _guard = HTTP_TEST_LOCK.lock().unwrap_or_else(|p| p.into_inner());
        let listener = TcpListener::bind("127.0.0.1:0").unwrap();
        let addr = listener.local_addr().unwrap();
        let server = std::thread::spawn(move || {
            let (mut stream, _) = listener.accept().unwrap();
            let mut buf = [0u8; 2048];
            let _ = stream.read(&mut buf);
            std::thread::sleep(Duration::from_millis(60));
            let body = b"wait-ok";
            let head = format!(
                "HTTP/1.1 200 OK\r\nContent-Length: {}\r\nConnection: close\r\n\r\n",
                body.len()
            );
            stream.write_all(head.as_bytes()).unwrap();
            stream.write_all(body).unwrap();
            stream.flush().unwrap();
        });
        let submit = handle(
            "submitRequest",
            &json!({
                "method": "GET",
                "url": format!("http://{}/wait", addr),
                "timeoutMs": 5000
            }),
        );
        let id = submit["id"].as_u64().unwrap();
        let started = Instant::now();
        let mut found = None;
        while started.elapsed() < Duration::from_secs(5) && found.is_none() {
            let events: Value = serde_json::from_str(&wait_events_json(1000)).unwrap();
            if let Some(arr) = events["completed"].as_array() {
                found = arr.iter().find(|item| item["id"].as_u64() == Some(id)).cloned();
            }
        }
        server.join().unwrap();
        let item = found.expect("wait_events must deliver completion");
        assert_eq!(item["result"]["ok"], true);
        assert_eq!(item["result"]["statusCode"], 200);
        assert!(started.elapsed() >= Duration::from_millis(40));
    }

}
