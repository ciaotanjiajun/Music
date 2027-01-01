//! 本机回环 MV 请求头转发：给无法自定义请求头的系统播放器补上插件返回的请求头。
//!
//! 监听只绑定 `127.0.0.1`，监听端口由 Rust 选择并暴露给 Flutter；登记表有上限，
//! 上游请求的代理、TLS、重定向与读超时全部走 `http` 模块同一套运行时规则。
//! Flutter 只负责拿到本地地址并交给系统播放器。

use serde_json::{json, Value};
use std::collections::HashMap;
use std::io::{Read, Write};
use std::net::{TcpListener, TcpStream};
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::{Arc, Mutex, OnceLock};
use std::thread;
use std::time::Duration;

struct Running {
    port: u16,
    stop: Arc<AtomicBool>,
    handle: Option<thread::JoinHandle<()>>,
}

struct RelayState {
    targets: HashMap<String, Value>,
    order: Vec<String>,
    running: Option<Running>,
}

static STATE: OnceLock<Mutex<RelayState>> = OnceLock::new();

fn state() -> &'static Mutex<RelayState> {
    STATE.get_or_init(|| {
        Mutex::new(RelayState {
            targets: HashMap::new(),
            order: Vec::new(),
            running: None,
        })
    })
}

fn handle_client(mut stream: TcpStream) {
    let _ = stream.set_read_timeout(Some(Duration::from_secs(5)));
    let _ = stream.set_write_timeout(Some(Duration::from_secs(30)));
    let mut raw = Vec::new();
    let mut buf = [0u8; 2048];
    loop {
        match stream.read(&mut buf) {
            Ok(0) => break,
            Ok(n) => {
                raw.extend_from_slice(&buf[..n]);
                if raw.windows(4).any(|w| w == b"\r\n\r\n") || raw.len() > 16384 {
                    break;
                }
            }
            Err(_) => return,
        }
    }
    let text = String::from_utf8_lossy(&raw);
    let first = text.lines().next().unwrap_or("");
    let mut parts = first.split_whitespace();
    let method = parts.next().unwrap_or("").to_uppercase();
    let raw_path = parts.next().unwrap_or("");
    let path = raw_path.split('?').next().unwrap_or("");
    let mut headers: HashMap<String, String> = HashMap::new();
    for line in text.lines().skip(1) {
        if let Some((k, v)) = line.split_once(':') {
            headers.insert(k.trim().to_lowercase(), v.trim().to_string());
        }
    }
    let token = {
        let segs: Vec<&str> = path.split('/').filter(|s| !s.is_empty()).collect();
        if segs.len() == 2 && segs[0] == "mv" {
            segs[1].strip_suffix(".mp4").unwrap_or(segs[1]).to_string()
        } else {
            String::new()
        }
    };
    if method != "GET" && method != "HEAD" {
        let _ = stream.write_all(b"HTTP/1.1 405 Method Not Allowed\r\nContent-Length: 0\r\nConnection: close\r\n\r\n");
        return;
    }
    let target = {
        let st = state().lock().unwrap();
        st.targets.get(&token).cloned()
    };
    let Some(target) = target else {
        let _ = stream.write_all(b"HTTP/1.1 404 Not Found\r\nContent-Length: 0\r\nConnection: close\r\n\r\n");
        return;
    };
    let url = target.get("url").and_then(|v| v.as_str()).unwrap_or("").trim().to_string();
    if url.is_empty() {
        let _ = stream.write_all(b"HTTP/1.1 404 Not Found\r\nContent-Length: 0\r\nConnection: close\r\n\r\n");
        return;
    }
    let direct = url.starts_with("http://127.")
        || url.starts_with("http://localhost")
        || url.starts_with("http://[::1]")
        || url.starts_with("https://127.")
        || url.starts_with("https://localhost");
    let agent_cfg = json!({
        "timeoutMs": 30000,
        "connectMs": 15000,
        "responseMs": 15000,
        "proxy": if direct { "" } else { target.get("proxy").and_then(|v| v.as_str()).unwrap_or("") },
        "followRedirects": true,
    });
    let agent = match crate::http::build_agent(&agent_cfg, 30_000) {
        Ok(a) => a,
        Err(_) => {
            let _ = stream.write_all(b"HTTP/1.1 502 Bad Gateway\r\nContent-Length: 0\r\nConnection: close\r\n\r\n");
            return;
        }
    };
    let mut builder = ureq::http::Request::builder().method(method.as_str()).uri(url.as_str());
    if let Some(h) = target.get("headers").and_then(|v| v.as_object()) {
        for (k, v) in h {
            let value = v.as_str().unwrap_or("");
            if !k.trim().is_empty() && !value.is_empty() {
                builder = builder.header(k.trim(), value);
            }
        }
    }
    builder = builder.header("accept-encoding", "identity");
    if let Some(range) = headers.get("range").filter(|s| !s.is_empty()) {
        builder = builder.header("range", range.as_str());
    }
    let req = match builder.body(()) {
        Ok(r) => r,
        Err(_) => {
            let _ = stream.write_all(b"HTTP/1.1 502 Bad Gateway\r\nContent-Length: 0\r\nConnection: close\r\n\r\n");
            return;
        }
    };
    let mut resp = match agent.run(req) {
        Ok(r) => r,
        Err(_) => {
            let _ = stream.write_all(b"HTTP/1.1 502 Bad Gateway\r\nContent-Length: 0\r\nConnection: close\r\n\r\n");
            return;
        }
    };
    let status = resp.status();
    let mut out_headers: Vec<(String, String)> = Vec::new();
    for wanted in [
        "content-type",
        "content-length",
        "content-range",
        "accept-ranges",
        "last-modified",
        "etag",
    ] {
        if let Some(v) = resp.headers().get(wanted).and_then(|x| x.to_str().ok()) {
            if !v.is_empty() {
                out_headers.push((wanted.to_string(), v.to_string()));
            }
        }
    }
    let mut head = format!(
        "HTTP/1.1 {} {}\r\n",
        status.as_u16(),
        status.canonical_reason().unwrap_or("OK")
    );
    for (k, v) in out_headers {
        head.push_str(&format!("{}: {}\r\n", k, v));
    }
    head.push_str("Connection: close\r\n\r\n");
    if stream.write_all(head.as_bytes()).is_err() {
        return;
    }
    if method != "HEAD" {
        let mut reader = resp.body_mut().as_reader();
        let mut chunk = [0u8; 16384];
        loop {
            match reader.read(&mut chunk) {
                Ok(0) => break,
                Ok(n) => {
                    if stream.write_all(&chunk[..n]).is_err() {
                        break;
                    }
                }
                Err(_) => break,
            }
        }
    }
    let _ = stream.flush();
}

fn start_server() -> Option<u16> {
    let mut st = state().lock().unwrap();
    if let Some(run) = &st.running {
        return Some(run.port);
    }
    let listener = TcpListener::bind("127.0.0.1:0").ok()?;
    let port = listener.local_addr().ok()?.port();
    let _ = listener.set_nonblocking(true);
    let stop = Arc::new(AtomicBool::new(false));
    let stop_thread = stop.clone();
    let handle = thread::spawn(move || {
        while !stop_thread.load(Ordering::SeqCst) {
            match listener.accept() {
                Ok((stream, _)) => {
                    let _ = stream.set_nonblocking(false);
                    thread::spawn(move || handle_client(stream));
                }
                Err(e) if e.kind() == std::io::ErrorKind::WouldBlock => {
                    thread::sleep(Duration::from_millis(8));
                }
                Err(_) => thread::sleep(Duration::from_millis(16)),
            }
        }
    });
    st.running = Some(Running {
        port,
        stop,
        handle: Some(handle),
    });
    Some(port)
}

fn stop_server(st: &mut RelayState) {
    if let Some(mut run) = st.running.take() {
        run.stop.store(true, Ordering::SeqCst);
        if let Some(h) = run.handle.take() {
            let _ = h.join();
        }
    }
}

pub fn handle(action: &str, p: &Value) -> Value {
    match action {
        "start" => match start_server() {
            Some(port) => json!({"ok": true, "port": port}),
            None => json!({"ok": false, "error": "relay_bind_failed"}),
        },
        "port" => {
            let st = state().lock().unwrap();
            json!({"ok": true, "port": st.running.as_ref().map(|r| r.port)})
        }
        "register" => {
            let token = p.get("token").and_then(|v| v.as_str()).unwrap_or("").trim();
            let url = p.get("url").and_then(|v| v.as_str()).unwrap_or("").trim();
            if token.is_empty() || url.is_empty() {
                return json!({"ok": false, "error": "invalid_relay_target"});
            }
            let headers = p.get("headers").cloned().unwrap_or(json!({}));
            let proxy = p.get("proxy").and_then(|v| v.as_str()).unwrap_or("");
            let mut st = state().lock().unwrap();
            while st.order.len() >= 64 {
                let oldest = st.order.remove(0);
                st.targets.remove(&oldest);
            }
            st.order.retain(|t| t != token);
            st.order.push(token.to_string());
            st.targets.insert(
                token.to_string(),
                json!({"url": url, "headers": headers, "proxy": proxy}),
            );
            json!({"ok": true, "registered": st.targets.len()})
        }
        "lookup" => {
            let token = p.get("token").and_then(|v| v.as_str()).unwrap_or("");
            let st = state().lock().unwrap();
            json!({"ok": true, "target": st.targets.get(token).cloned().unwrap_or(Value::Null)})
        }
        "clear" => {
            let mut st = state().lock().unwrap();
            st.targets.clear();
            st.order.clear();
            json!({"ok": true})
        }
        "close" => {
            let mut st = state().lock().unwrap();
            stop_server(&mut st);
            st.targets.clear();
            st.order.clear();
            json!({"ok": true})
        }
        _ => json!({"ok": false, "error": {"code": "unknown_action", "message": action}}),
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn relay_forwards_headers_and_range_over_loopback() {
        let upstream = TcpListener::bind("127.0.0.1:0").unwrap();
        let up_port = upstream.local_addr().unwrap().port();
        thread::spawn(move || {
            for incoming in upstream.incoming().take(2) {
                let mut s = incoming.unwrap();
                let mut raw = Vec::new();
                let mut b = [0u8; 1024];
                let n = s.read(&mut b).unwrap_or(0);
                raw.extend_from_slice(&b[..n]);
                let text = String::from_utf8_lossy(&raw).to_string();
                let range = text.to_lowercase().contains("range: bytes=100-199");
                let has_auth = text.to_lowercase().contains("referer: https://example.test/v");
                if !has_auth {
                    let _ = s.write_all(b"HTTP/1.1 403 Forbidden\r\nContent-Length: 0\r\nConnection: close\r\n\r\n");
                    continue;
                }
                if range {
                    let body = b"0123456789";
                    let head = format!("HTTP/1.1 206 Partial Content\r\nContent-Type: video/mp4\r\nContent-Range: bytes 100-109/200\r\nContent-Length: {}\r\nConnection: close\r\n\r\n", body.len());
                    let _ = s.write_all(head.as_bytes());
                    let _ = s.write_all(body);
                } else {
                    let body = b"full-body";
                    let head = format!("HTTP/1.1 200 OK\r\nContent-Type: video/mp4\r\nContent-Length: {}\r\nConnection: close\r\n\r\n", body.len());
                    let _ = s.write_all(head.as_bytes());
                    let _ = s.write_all(body);
                }
            }
        });
        let started = handle("start", &json!({}));
        assert_eq!(started["ok"], true);
        let port = started["port"].as_u64().unwrap() as u16;
        let reg = handle(
            "register",
            &json!({
                "token": "tok123",
                "url": format!("http://127.0.0.1:{}/v.mp4", up_port),
                "headers": {"Referer": "https://example.test/v"}
            }),
        );
        assert_eq!(reg["ok"], true);
        let mut c = TcpStream::connect(("127.0.0.1", port)).unwrap();
        c.write_all(b"GET /mv/tok123.mp4 HTTP/1.1\r\nHost: localhost\r\nRange: bytes=100-199\r\n\r\n").unwrap();
        let mut out = String::new();
        c.read_to_string(&mut out).unwrap();
        assert!(out.starts_with("HTTP/1.1 206"));
        assert!(out.contains("content-range: bytes 100-109/200") || out.contains("Content-Range: bytes 100-109/200"));
        assert!(out.ends_with("0123456789"));
        let mut bad = TcpStream::connect(("127.0.0.1", port)).unwrap();
        bad.write_all(b"GET /mv/nope.mp4 HTTP/1.1\r\nHost: localhost\r\n\r\n").unwrap();
        let mut bad_out = String::new();
        bad.read_to_string(&mut bad_out).unwrap();
        assert!(bad_out.starts_with("HTTP/1.1 404"));
        assert_eq!(handle("close", &json!({}))["ok"], true);
        assert_eq!(handle("lookup", &json!({"token":"tok123"}))["target"], Value::Null);
    }
}
