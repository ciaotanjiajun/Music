//! 本地音频标签写入：MP3(ID3v2.3) / FLAC / M4A / OGG(Opus) / WAV。
//! 容器重写、备份、原子替换与可写性检查全部在 Rust 唯一实现。

use serde_json::{json, Value};
use std::fs::{self, File};
use std::io::Write;
use std::path::{Path, PathBuf};
use std::sync::OnceLock;
use std::time::{SystemTime, UNIX_EPOCH};

const SUPPORTED: [&str; 7] = [".mp3", ".flac", ".m4a", ".ogg", ".oga", ".opus", ".wav"];
const UNSUPPORTED_MSG: &str = "当前格式暂不支持编辑标签 | 支持 MP3、FLAC、M4A、OGG、Opus 与 WAV";

fn ext_of(path: &str) -> String {
    match path.rfind('.') {
        Some(d) => path[d..].to_lowercase(),
        None => String::new(),
    }
}

fn u8_at(b: &[u8], o: usize) -> u8 {
    b.get(o).copied().unwrap_or(0)
}
fn be16(b: &[u8], o: usize) -> u32 {
    ((u8_at(b, o) as u32) << 8) | u8_at(b, o + 1) as u32
}
fn be32(b: &[u8], o: usize) -> u32 {
    ((u8_at(b, o) as u32) << 24)
        | ((u8_at(b, o + 1) as u32) << 16)
        | ((u8_at(b, o + 2) as u32) << 8)
        | u8_at(b, o + 3) as u32
}
fn le16(b: &[u8], o: usize) -> u32 {
    (u8_at(b, o) as u32) | ((u8_at(b, o + 1) as u32) << 8)
}
fn le32(b: &[u8], o: usize) -> u32 {
    (u8_at(b, o) as u32)
        | ((u8_at(b, o + 1) as u32) << 8)
        | ((u8_at(b, o + 2) as u32) << 16)
        | ((u8_at(b, o + 3) as u32) << 24)
}
fn le64(b: &[u8], o: usize) -> u64 {
    let mut v = 0u64;
    for i in (0..8).rev() {
        v = (v << 8) | u8_at(b, o + i) as u64;
    }
    v
}
fn be64(b: &[u8], o: usize) -> u64 {
    ((be32(b, o) as u64) << 32) | be32(b, o + 4) as u64
}
fn put_be32(out: &mut [u8], o: usize, n: u32) {
    out[o] = (n >> 24) as u8;
    out[o + 1] = (n >> 16) as u8;
    out[o + 2] = (n >> 8) as u8;
    out[o + 3] = n as u8;
}
fn put_be64(out: &mut [u8], o: usize, n: u64) {
    put_be32(out, o, (n >> 32) as u32);
    put_be32(out, o + 4, n as u32);
}
fn put_le32(out: &mut Vec<u8>, n: u32) {
    out.extend_from_slice(&n.to_le_bytes());
}
fn put_le32_at(out: &mut [u8], o: usize, n: u32) {
    out[o..o + 4].copy_from_slice(&n.to_le_bytes());
}
fn syncsafe_read(b: &[u8], o: usize) -> usize {
    (((u8_at(b, o) & 0x7f) as usize) << 21)
        | (((u8_at(b, o + 1) & 0x7f) as usize) << 14)
        | (((u8_at(b, o + 2) & 0x7f) as usize) << 7)
        | ((u8_at(b, o + 3) & 0x7f) as usize)
}
fn write_syncsafe(b: &mut [u8], o: usize, n: usize) {
    b[o] = ((n >> 21) & 0x7f) as u8;
    b[o + 1] = ((n >> 14) & 0x7f) as u8;
    b[o + 2] = ((n >> 7) & 0x7f) as u8;
    b[o + 3] = (n & 0x7f) as u8;
}
fn latin1(b: &[u8]) -> String {
    b.iter().map(|&c| c as char).collect()
}
fn latin1_bytes(s: &str) -> Vec<u8> {
    s.chars().map(|c| c as u8).collect()
}

#[derive(Clone)]
struct Edit {
    title: String,
    artists: Vec<String>,
    album: String,
    album_artist: String,
    year: i64,
    track_no: i64,
}

impl Edit {
    fn from_value(v: &Value) -> Self {
        let mut e = Edit {
            title: v.get("title").and_then(|x| x.as_str()).unwrap_or("").trim().to_string(),
            artists: v
                .get("artists")
                .and_then(|x| x.as_array())
                .map(|a| {
                    a.iter()
                        .filter_map(|x| x.as_str())
                        .map(|s| s.trim().to_string())
                        .filter(|s| !s.is_empty())
                        .collect()
                })
                .unwrap_or_default(),
            album: v.get("album").and_then(|x| x.as_str()).unwrap_or("").trim().to_string(),
            album_artist: v
                .get("albumArtist")
                .and_then(|x| x.as_str())
                .unwrap_or("")
                .trim()
                .to_string(),
            year: v.get("year").and_then(|x| x.as_i64()).unwrap_or(0).max(0),
            track_no: v.get("trackNo").and_then(|x| x.as_i64()).unwrap_or(0).max(0),
        };
        e.year = e.year.max(0);
        e.track_no = e.track_no.max(0);
        e
    }
}

fn err_msg(e: &str) -> Value {
    json!({"ok": true, "success": false, "failure": failure_of(e), "message": e})
}
fn failure_of(msg: &str) -> &'static str {
    if msg == "没有本地文件路径" || msg == UNSUPPORTED_MSG {
        "unsupportedFormat"
    } else if msg.starts_with("不是有效") || msg.contains("无法解析") || msg.contains("不完整") || msg.contains("越界") || msg.contains("缺少 moov") || msg.contains("暂不支持重写") || msg.contains("不含可编辑") {
        "invalidFile"
    } else if msg == "文件不存在或已被移动" {
        "fileMissing"
    } else if msg.contains("不可写") {
        "notWritable"
    } else {
        "io"
    }
}

fn now_ms() -> i64 {
    SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .map(|d| d.as_millis() as i64)
        .unwrap_or(0)
}
fn now_micros() -> u128 {
    SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .map(|d| d.as_micros())
        .unwrap_or(0)
}

fn check_writable(path: &str) -> Option<String> {
    let p = path.trim();
    if p.is_empty() {
        return Some("没有本地文件路径".into());
    }
    let ext = ext_of(p);
    if !SUPPORTED.contains(&ext.as_str()) {
        return Some(UNSUPPORTED_MSG.into());
    }
    let file = Path::new(p);
    if !file.exists() {
        return Some("文件不存在或已被移动".into());
    }
    if fs::OpenOptions::new().append(true).open(file).is_err() {
        return Some("文件不可写 | 请检查只读属性或文件权限".into());
    }
    let parent = file.parent().unwrap_or_else(|| Path::new("."));
    let probe = parent.join(format!(".music-write-probe-{}", now_micros()));
    let ok = (|| -> std::io::Result<()> {
        let mut f = File::create(&probe)?;
        f.write_all(&[0])?;
        f.sync_all()?;
        Ok(())
    })()
    .is_ok();
    if !ok {
        let _ = fs::remove_file(&probe);
        return Some("所在文件夹不可写 | 请检查目录权限".into());
    }
    let _ = fs::remove_file(&probe);
    None
}

// ============================================================ MP3

const ID3_EDITABLE: [&str; 7] = ["TIT2", "TPE1", "TALB", "TPE2", "TYER", "TDRC", "TRCK"];

fn id3_text_frame(id: &str, value: &str) -> Vec<u8> {
    let mut text = vec![1u8, 0xff, 0xfe];
    for unit in value.encode_utf16() {
        text.push((unit & 0xff) as u8);
        text.push((unit >> 8) as u8);
    }
    let mut frame = vec![0u8; 10 + text.len()];
    frame[..4].copy_from_slice(id.as_bytes());
    put_be32(&mut frame, 4, text.len() as u32);
    frame[10..].copy_from_slice(&text);
    frame
}

fn rewrite_mp3(bytes: &[u8], edit: &Edit) -> Result<Vec<u8>, String> {
    let mut audio_start = 0usize;
    let mut preserved: Vec<&[u8]> = Vec::new();
    if bytes.len() >= 10 && bytes[0] == 0x49 && bytes[1] == 0x44 && bytes[2] == 0x33 {
        let major = bytes[3];
        let flags = bytes[5];
        let tag_size = syncsafe_read(bytes, 6);
        let mut total = 10 + tag_size;
        if flags & 0x10 != 0 {
            total += 10;
        }
        audio_start = if total <= bytes.len() { total } else { bytes.len() };
        if major == 3 || major == 4 {
            let mut p = 10usize;
            let end = (10 + tag_size).min(bytes.len());
            while p + 10 <= end {
                let id = latin1(&bytes[p..p + 4]);
                if id.trim().is_empty() {
                    break;
                }
                let size = if major == 4 {
                    syncsafe_read(bytes, p + 4)
                } else {
                    be32(bytes, p + 4) as usize
                };
                let frame_end = p + 10 + size;
                if size == 0 || frame_end > end {
                    break;
                }
                if !ID3_EDITABLE.contains(&id.as_str()) {
                    preserved.push(&bytes[p..frame_end]);
                }
                p = frame_end;
            }
        }
    }
    let mut frames: Vec<Vec<u8>> = Vec::new();
    let add = |id: &str, v: &str, frames: &mut Vec<Vec<u8>>| {
        let t = v.trim();
        if !t.is_empty() {
            frames.push(id3_text_frame(id, t));
        }
    };
    add("TIT2", &edit.title, &mut frames);
    add("TPE1", &edit.artists.join(" / "), &mut frames);
    add("TALB", &edit.album, &mut frames);
    add("TPE2", &edit.album_artist, &mut frames);
    if edit.year > 0 {
        add("TYER", &edit.year.to_string(), &mut frames);
    }
    if edit.track_no > 0 {
        add("TRCK", &edit.track_no.to_string(), &mut frames);
    }
    let mut body = Vec::new();
    for f in frames {
        body.extend_from_slice(&f);
    }
    for p in preserved {
        body.extend_from_slice(p);
    }
    let mut out = vec![0u8; 10 + body.len() + (bytes.len() - audio_start)];
    out[0] = 0x49;
    out[1] = 0x44;
    out[2] = 0x33;
    out[3] = 3;
    write_syncsafe(&mut out, 6, body.len());
    out[10..10 + body.len()].copy_from_slice(&body);
    out[10 + body.len()..].copy_from_slice(&bytes[audio_start..]);
    Ok(out)
}

// ============================================================ FLAC

fn parse_vorbis_map(data: &[u8]) -> Vec<(String, Vec<String>)> {
    let mut out: Vec<(String, Vec<String>)> = Vec::new();
    let mut p = 0usize;
    if p + 4 > data.len() {
        return out;
    }
    let vendor_len = le32(data, p) as usize;
    p += 4 + vendor_len;
    if p + 4 > data.len() {
        return out;
    }
    let count = le32(data, p) as usize;
    p += 4;
    let mut i = 0;
    while i < count && p + 4 <= data.len() {
        let len = le32(data, p) as usize;
        p += 4;
        if p + len > data.len() {
            break;
        }
        let entry = String::from_utf8_lossy(&data[p..p + len]).to_string();
        p += len;
        i += 1;
        if let Some(eq) = entry.find('=') {
            if eq > 0 {
                let key = entry[..eq].trim().to_uppercase();
                let val = entry[eq + 1..].to_string();
                if let Some(pair) = out.iter_mut().find(|(k, _)| *k == key) {
                    pair.1.push(val);
                } else {
                    out.push((key, vec![val]));
                }
            }
        }
    }
    out
}

fn build_vorbis_comment(comments: &[String]) -> Vec<u8> {
    let mut out = Vec::new();
    let vendor = b"Music";
    put_le32(&mut out, vendor.len() as u32);
    out.extend_from_slice(vendor);
    put_le32(&mut out, comments.len() as u32);
    for c in comments {
        let b = c.as_bytes();
        put_le32(&mut out, b.len() as u32);
        out.extend_from_slice(b);
    }
    out
}

fn rewrite_flac(bytes: &[u8], edit: &Edit) -> Result<Vec<u8>, String> {
    if bytes.len() < 8 || &bytes[..4] != b"fLaC" {
        return Err("不是有效的 FLAC 文件，已取消写入".into());
    }
    let mut blocks: Vec<(u8, Vec<u8>)> = Vec::new();
    let mut p = 4usize;
    let mut has_streaminfo = false;
    let mut existing_comments: Vec<(String, Vec<String>)> = Vec::new();
    let mut found_comment = false;
    while p + 4 <= bytes.len() {
        let is_last = bytes[p] & 0x80 != 0;
        let typ = bytes[p] & 0x7f;
        let len = ((bytes[p + 1] as usize) << 16)
            | ((bytes[p + 2] as usize) << 8)
            | bytes[p + 3] as usize;
        let d = p + 4;
        let end = d + len;
        if end > bytes.len() {
            return Err("FLAC 元数据块不完整，已取消写入".into());
        }
        let data = bytes[d..end].to_vec();
        if typ == 0 {
            has_streaminfo = true;
        }
        if typ == 4 {
            existing_comments = parse_vorbis_map(&data);
            found_comment = true;
        } else {
            blocks.push((typ, data));
        }
        p = end;
        if is_last {
            break;
        }
    }
    if !has_streaminfo {
        return Err("FLAC 缺少 STREAMINFO，已取消写入".into());
    }
    let audio = &bytes[p..];
    let replaced = [
        "TITLE", "ARTIST", "ALBUM", "ALBUMARTIST", "YEAR", "DATE", "TRACKNUMBER",
    ];
    let mut comments: Vec<String> = Vec::new();
    if !edit.title.is_empty() {
        comments.push(format!("TITLE={}", edit.title));
    }
    for a in &edit.artists {
        if !a.is_empty() {
            comments.push(format!("ARTIST={a}"));
        }
    }
    if !edit.album.is_empty() {
        comments.push(format!("ALBUM={}", edit.album));
    }
    if !edit.album_artist.is_empty() {
        comments.push(format!("ALBUMARTIST={}", edit.album_artist));
    }
    if edit.year > 0 {
        comments.push(format!("YEAR={}", edit.year));
    }
    if edit.track_no > 0 {
        comments.push(format!("TRACKNUMBER={}", edit.track_no));
    }
    for (key, values) in &existing_comments {
        if replaced.contains(&key.as_str()) {
            continue;
        }
        for v in values {
            if v.trim().is_empty() {
                continue;
            }
            comments.push(format!("{key}={v}"));
        }
    }
    let comment_block = build_vorbis_comment(&comments);
    let mut out_blocks: Vec<(u8, Vec<u8>)> = Vec::new();
    let mut inserted = false;
    for (i, b) in blocks.iter().enumerate() {
        out_blocks.push(b.clone());
        if !found_comment && i == 0 {
            out_blocks.push((4, comment_block.clone()));
            inserted = true;
        }
    }
    if found_comment {
        let idx = if out_blocks.is_empty() { 0 } else { 1 };
        out_blocks.insert(idx, (4, comment_block.clone()));
        inserted = true;
    }
    if !inserted {
        out_blocks.push((4, comment_block));
    }
    let mut out = Vec::with_capacity(bytes.len() + 64);
    out.extend_from_slice(b"fLaC");
    for (i, (typ, data)) in out_blocks.iter().enumerate() {
        let is_last = i == out_blocks.len() - 1;
        out.push((if is_last { 0x80 } else { 0 }) | (typ & 0x7f));
        out.push(((data.len() >> 16) & 0xff) as u8);
        out.push(((data.len() >> 8) & 0xff) as u8);
        out.push((data.len() & 0xff) as u8);
        out.extend_from_slice(data);
    }
    out.extend_from_slice(audio);
    Ok(out)
}

// ============================================================ M4A

#[derive(Clone, Copy)]
struct Mp4Box {
    typ: [u8; 4],
    start: usize,
    header: usize,
    end: usize,
}
impl Mp4Box {
    fn payload_start(&self) -> usize {
        self.start + self.header
    }
    fn typ(&self) -> String {
        latin1(&self.typ)
    }
}

fn parse_mp4_boxes(b: &[u8], start: usize, end: usize) -> Result<Vec<Mp4Box>, String> {
    let mut out = Vec::new();
    let mut p = start;
    while p < end {
        if p + 8 > end {
            return Err("M4A atom 结构不完整，已取消写入".into());
        }
        let mut size = be32(b, p) as u64;
        let typ = [b[p + 4], b[p + 5], b[p + 6], b[p + 7]];
        let mut header = 8usize;
        if size == 1 {
            if p + 16 > end {
                return Err("M4A atom 结构不完整，已取消写入".into());
            }
            size = be64(b, p + 8);
            header = 16;
        } else if size == 0 {
            size = (end - p) as u64;
        }
        if size < header as u64 || p as u64 + size > end as u64 {
            return Err("M4A atom 长度越界，已取消写入".into());
        }
        let end_box = p + size as usize;
        out.push(Mp4Box { typ, start: p, header, end: end_box });
        p = end_box;
    }
    Ok(out)
}

fn mp4_box(typ: &str, payload: &[u8]) -> Vec<u8> {
    let tb = latin1_bytes(typ);
    let mut out = vec![0u8; 8 + payload.len()];
    put_be32(&mut out, 0, (8 + payload.len()) as u32);
    out[4..8].copy_from_slice(&tb[..4]);
    out[8..].copy_from_slice(payload);
    out
}

fn mp4_text_item(typ: &str, value: &str) -> Vec<u8> {
    let mut data_payload = vec![0u8, 0, 0, 1, 0, 0, 0, 0];
    data_payload.extend_from_slice(value.as_bytes());
    mp4_box(typ, &mp4_box("data", &data_payload))
}

const M4A_EDITABLE: [&str; 6] = ["©nam", "©ART", "aART", "©alb", "©day", "trkn"];

fn build_m4a_ilst(preserved: &[Vec<u8>], edit: &Edit) -> Vec<u8> {
    let mut out = Vec::new();
    let title = edit.title.trim();
    if !title.is_empty() {
        out.extend(mp4_text_item("©nam", title));
    }
    for a in &edit.artists {
        let a = a.trim();
        if !a.is_empty() {
            out.extend(mp4_text_item("©ART", a));
        }
    }
    let album = edit.album.trim();
    if !album.is_empty() {
        out.extend(mp4_text_item("©alb", album));
    }
    let aa = edit.album_artist.trim();
    if !aa.is_empty() {
        out.extend(mp4_text_item("aART", aa));
    }
    if edit.year > 0 {
        out.extend(mp4_text_item("©day", &edit.year.to_string()));
    }
    if edit.track_no > 0 {
        let t = (edit.track_no as u32) & 0xffff;
        let mut data = vec![0u8; 16];
        data[10] = ((t >> 8) & 0xff) as u8;
        data[11] = (t & 0xff) as u8;
        out.extend(mp4_box("trkn", &mp4_box("data", &data)));
    }
    for p in preserved {
        out.extend_from_slice(p);
    }
    mp4_box("ilst", &out)
}

fn rebuild_m4a_ilst(bytes: &[u8], ilst: Mp4Box, edit: &Edit) -> Result<Vec<u8>, String> {
    let mut preserved = Vec::new();
    for item in parse_mp4_boxes(bytes, ilst.payload_start(), ilst.end)? {
        if M4A_EDITABLE.contains(&item.typ().as_str()) {
            continue;
        }
        preserved.push(bytes[item.start..item.end].to_vec());
    }
    Ok(build_m4a_ilst(&preserved, edit))
}

fn rebuild_m4a_meta(bytes: &[u8], meta: Mp4Box, edit: &Edit) -> Result<Vec<u8>, String> {
    let ps = meta.payload_start();
    if ps + 4 > meta.end {
        return Err("M4A meta atom 不完整，已取消写入".into());
    }
    let mut out = Vec::new();
    out.extend_from_slice(&bytes[ps..ps + 4]);
    let mut has_ilst = false;
    for child in parse_mp4_boxes(bytes, ps + 4, meta.end)? {
        if child.typ() == "ilst" {
            has_ilst = true;
            out.extend(rebuild_m4a_ilst(bytes, child, edit)?);
        } else {
            out.extend_from_slice(&bytes[child.start..child.end]);
        }
    }
    if !has_ilst {
        out.extend(build_m4a_ilst(&[], edit));
    }
    Ok(mp4_box("meta", &out))
}

fn rebuild_m4a_udta(bytes: &[u8], udta: Option<Mp4Box>, edit: &Edit) -> Result<Vec<u8>, String> {
    let mut out = Vec::new();
    let mut has_meta = false;
    if let Some(u) = udta {
        for child in parse_mp4_boxes(bytes, u.payload_start(), u.end)? {
            if child.typ() == "meta" {
                has_meta = true;
                out.extend(rebuild_m4a_meta(bytes, child, edit)?);
            } else {
                out.extend_from_slice(&bytes[child.start..child.end]);
            }
        }
    }
    if !has_meta {
        let mut hdlr_payload = vec![0u8; 8];
        hdlr_payload.extend_from_slice(b"mdir");
        hdlr_payload.extend_from_slice(&[0u8; 12]);
        hdlr_payload.extend_from_slice(b"appl");
        let mut meta_payload = vec![0u8; 4];
        meta_payload.extend(mp4_box("hdlr", &hdlr_payload));
        meta_payload.extend(build_m4a_ilst(&[], edit));
        out.extend(mp4_box("meta", &meta_payload));
    }
    Ok(mp4_box("udta", &out))
}

fn rebuild_m4a_moov(bytes: &[u8], moov: Mp4Box, edit: &Edit) -> Result<Vec<u8>, String> {
    let mut has_udta = false;
    let mut out = Vec::new();
    for child in parse_mp4_boxes(bytes, moov.payload_start(), moov.end)? {
        if child.typ() == "udta" {
            has_udta = true;
            out.extend(rebuild_m4a_udta(bytes, Some(child), edit)?);
        } else {
            out.extend_from_slice(&bytes[child.start..child.end]);
        }
    }
    if !has_udta {
        out.extend(rebuild_m4a_udta(bytes, None, edit)?);
    }
    Ok(mp4_box("moov", &out))
}

const MP4_CONTAINERS: [&str; 5] = ["moov", "trak", "mdia", "minf", "stbl"];

fn patch_m4a_box(box_: Mp4Box, bytes: &mut [u8], delta: i64, old_moov_end: u64) -> Result<(), String> {
    let typ = box_.typ();
    if MP4_CONTAINERS.contains(&typ.as_str()) {
        for child in parse_mp4_boxes(bytes, box_.payload_start(), box_.end)? {
            patch_m4a_box(child, bytes, delta, old_moov_end)?;
        }
        return Ok(());
    }
    if typ != "stco" && typ != "co64" {
        return Ok(());
    }
    let p = box_.payload_start();
    if p + 8 > box_.end {
        return Ok(());
    }
    let count = be32(bytes, p + 4) as usize;
    if typ == "stco" {
        for i in 0..count {
            let o = p + 8 + i * 4;
            if o + 4 > box_.end {
                break;
            }
            let old = be32(bytes, o) as u64;
            if old >= old_moov_end {
                let nv = ((old as i64 + delta) & 0xffff_ffff) as u32;
                put_be32(bytes, o, nv);
            }
        }
    } else {
        for i in 0..count {
            let o = p + 8 + i * 8;
            if o + 8 > box_.end {
                break;
            }
            let old = be64(bytes, o);
            if old >= old_moov_end {
                let nv = (old as i64 + delta) as u64;
                put_be64(bytes, o, nv);
            }
        }
    }
    Ok(())
}

fn patch_m4a_chunk_offsets(moov: &mut [u8], delta: i64, old_moov_end: u64) -> Result<(), String> {
    for b in parse_mp4_boxes(moov, 0, moov.len())? {
        patch_m4a_box(b, moov, delta, old_moov_end)?;
    }
    Ok(())
}

fn rewrite_m4a(bytes: &[u8], edit: &Edit) -> Result<Vec<u8>, String> {
    let top = parse_mp4_boxes(bytes, 0, bytes.len())?;
    let moov = top.iter().find(|b| b.typ() == "moov").copied();
    let moov = match moov {
        Some(m) => m,
        None => return Err("M4A 缺少 moov atom，已取消写入".into()),
    };
    let old_moov_end = moov.end as u64;
    let mut new_moov = rebuild_m4a_moov(bytes, moov, edit)?;
    let delta = new_moov.len() as i64 - (moov.end - moov.start) as i64;
    if delta != 0 {
        patch_m4a_chunk_offsets(&mut new_moov, delta, old_moov_end)?;
    }
    let mut out = Vec::with_capacity(bytes.len() + new_moov.len());
    for b in top {
        if b.start == moov.start && b.end == moov.end {
            out.extend_from_slice(&new_moov);
        } else {
            out.extend_from_slice(&bytes[b.start..b.end]);
        }
    }
    Ok(out)
}

// ============================================================ OGG / Opus

struct OggPage {
    start: usize,
    payload_start: usize,
    end: usize,
    granule: i64,
    serial: u32,
    sequence: u32,
    lacing: Vec<u8>,
}

fn parse_ogg_pages(bytes: &[u8]) -> Result<Vec<OggPage>, String> {
    let mut pages = Vec::new();
    let mut p = 0usize;
    while p < bytes.len() {
        if p + 27 > bytes.len() || &bytes[p..p + 4] != b"OggS" {
            return Err("OGG 页结构不完整，已取消写入".into());
        }
        let nsegs = bytes[p + 26] as usize;
        if p + 27 + nsegs > bytes.len() {
            return Err("OGG 分段表不完整，已取消写入".into());
        }
        let lacing = bytes[p + 27..p + 27 + nsegs].to_vec();
        let payload_len: usize = lacing.iter().map(|&v| v as usize).sum();
        let payload_start = p + 27 + nsegs;
        let end = payload_start + payload_len;
        if end > bytes.len() {
            return Err("OGG 页负载不完整，已取消写入".into());
        }
        pages.push(OggPage {
            start: p,
            payload_start,
            end,
            granule: le64(bytes, p + 6) as i64,
            serial: le32(bytes, p + 14),
            sequence: le32(bytes, p + 18),
            lacing,
        });
        p = end;
    }
    Ok(pages)
}

struct OggPacket {
    bytes: Vec<u8>,
    end_page: usize,
    granule: i64,
}

fn extract_ogg_packets(bytes: &[u8], pages: &[OggPage]) -> Result<Vec<OggPacket>, String> {
    let mut out = Vec::new();
    let mut current = Vec::new();
    let mut has_data = false;
    for (pi, page) in pages.iter().enumerate() {
        let mut p = page.payload_start;
        for &lace in &page.lacing {
            if lace > 0 {
                current.extend_from_slice(&bytes[p..p + lace as usize]);
                has_data = true;
            }
            p += lace as usize;
            if lace < 255 {
                out.push(OggPacket {
                    bytes: std::mem::take(&mut current),
                    end_page: pi,
                    granule: page.granule,
                });
                has_data = false;
            }
        }
    }
    if has_data {
        return Err("OGG 音频包不完整，已取消写入".into());
    }
    Ok(out)
}

struct VorbisRaw {
    vendor: Vec<u8>,
    comments: Vec<(String, Vec<u8>)>,
    suffix: Vec<u8>,
}

fn parse_vorbis_raw(data: &[u8]) -> Result<VorbisRaw, String> {
    let mut p = 0usize;
    if p + 4 > data.len() {
        return Err("Vorbis Comment 不完整，已取消写入".into());
    }
    let vendor_len = le32(data, p) as usize;
    p += 4;
    if p + vendor_len + 4 > data.len() {
        return Err("Vorbis Comment 不完整，已取消写入".into());
    }
    let vendor = data[p..p + vendor_len].to_vec();
    p += vendor_len;
    let count = le32(data, p) as usize;
    p += 4;
    let mut comments = Vec::new();
    for _ in 0..count {
        if p + 4 > data.len() {
            return Err("Vorbis Comment 不完整，已取消写入".into());
        }
        let len = le32(data, p) as usize;
        p += 4;
        if p + len > data.len() {
            return Err("Vorbis Comment 不完整，已取消写入".into());
        }
        let entry = data[p..p + len].to_vec();
        p += len;
        let text = String::from_utf8_lossy(&entry).to_string();
        if let Some(eq) = text.find('=') {
            if eq > 0 {
                let key = text[..eq].trim().to_uppercase();
                comments.push((key, entry));
            }
        }
    }
    Ok(VorbisRaw {
        vendor,
        comments,
        suffix: data[p..].to_vec(),
    })
}

fn build_vorbis_raw(vendor: &[u8], entries: &[Vec<u8>], suffix: &[u8]) -> Vec<u8> {
    let mut out = Vec::new();
    put_le32(&mut out, vendor.len() as u32);
    out.extend_from_slice(vendor);
    put_le32(&mut out, entries.len() as u32);
    for e in entries {
        put_le32(&mut out, e.len() as u32);
        out.extend_from_slice(e);
    }
    out.extend_from_slice(suffix);
    out
}

const OGG_EDITABLE: [&str; 7] = [
    "TITLE", "ARTIST", "ALBUM", "ALBUMARTIST", "DATE", "YEAR", "TRACKNUMBER",
];

fn rebuild_ogg_headers(packets: &[OggPacket], edit: &Edit) -> Result<Vec<OggPacket>, String> {
    if packets.is_empty() {
        return Err("OGG 文件不含可编辑的 Vorbis/Opus 标签".into());
    }
    let first = &packets[0].bytes;
    let is_opus = first.len() >= 8 && &first[..8] == b"OpusHead";
    let is_vorbis = first.len() >= 7 && first[0] == 0x01 && &first[1..7] == b"vorbis";
    if !is_opus && !is_vorbis {
        return Err("OGG 文件不含可编辑的 Vorbis/Opus 标签".into());
    }
    let header_count = if is_opus { 2 } else { 3 };
    if packets.len() < header_count {
        return Err("OGG 头部包不完整，已取消写入".into());
    }
    let comment_packet = &packets[1].bytes;
    let prefix_len = if is_opus { 8 } else { 7 };
    if comment_packet.len() < prefix_len {
        return Err("OGG 注释头不完整，已取消写入".into());
    }
    let prefix = &comment_packet[..prefix_len];
    let raw = parse_vorbis_raw(&comment_packet[prefix_len..])?;
    let mut entries: Vec<Vec<u8>> = Vec::new();
    let mut add = |key: &str, value: &str, entries: &mut Vec<Vec<u8>>| {
        let v = value.trim();
        if !v.is_empty() {
            entries.push(format!("{key}={v}").into_bytes());
        }
    };
    add("TITLE", &edit.title, &mut entries);
    for a in &edit.artists {
        add("ARTIST", a, &mut entries);
    }
    add("ALBUM", &edit.album, &mut entries);
    add("ALBUMARTIST", &edit.album_artist, &mut entries);
    if edit.year > 0 {
        add("DATE", &edit.year.to_string(), &mut entries);
    }
    if edit.track_no > 0 {
        add("TRACKNUMBER", &edit.track_no.to_string(), &mut entries);
    }
    for (key, bytes) in &raw.comments {
        if OGG_EDITABLE.contains(&key.as_str()) {
            continue;
        }
        entries.push(bytes.clone());
    }
    let mut new_comment = prefix.to_vec();
    new_comment.extend(build_vorbis_raw(&raw.vendor, &entries, &raw.suffix));
    let mut out = vec![
        OggPacket {
            bytes: packets[0].bytes.clone(),
            end_page: packets[0].end_page,
            granule: packets[0].granule,
        },
        OggPacket {
            bytes: new_comment,
            end_page: 0,
            granule: 0,
        },
    ];
    if !is_opus {
        out.push(OggPacket {
            bytes: packets[2].bytes.clone(),
            end_page: packets[2].end_page,
            granule: packets[2].granule,
        });
    }
    Ok(out)
}

fn ogg_crc_table() -> &'static [u32; 256] {
    static TABLE: OnceLock<[u32; 256]> = OnceLock::new();
    TABLE.get_or_init(|| {
        let mut table = [0u32; 256];
        for i in 0..256u32 {
            let mut r = i << 24;
            for _ in 0..8 {
                if r & 0x8000_0000 != 0 {
                    r = (r << 1) ^ 0x04c1_1db7;
                } else {
                    r <<= 1;
                }
            }
            table[i as usize] = r;
        }
        table
    })
}

fn ogg_crc(page: &[u8]) -> u32 {
    let table = ogg_crc_table();
    let mut crc = 0u32;
    for &b in page {
        crc = (crc << 8) ^ table[(((crc >> 24) & 0xff) as u8 ^ b) as usize];
    }
    crc
}

fn build_ogg_page(
    serial: u32,
    sequence: u32,
    header_type: u8,
    granule: i64,
    segments: &[u8],
    payload: &[u8],
) -> Vec<u8> {
    if segments.len() > 255 {
        return Vec::new();
    }
    let mut page = vec![0u8; 27 + segments.len() + payload.len()];
    page[..4].copy_from_slice(b"OggS");
    page[5] = header_type;
    if granule < 0 {
        for i in 0..8 {
            page[6 + i] = 0xff;
        }
    } else {
        put_le32_at(&mut page, 6, granule as u32);
        put_le32_at(&mut page, 10, (granule as u64 >> 32) as u32);
    }
    put_le32_at(&mut page, 14, serial);
    put_le32_at(&mut page, 18, sequence);
    page[26] = segments.len() as u8;
    page[27..27 + segments.len()].copy_from_slice(segments);
    page[27 + segments.len()..].copy_from_slice(payload);
    let crc = ogg_crc(&page);
    put_le32_at(&mut page, 22, crc);
    page
}

fn ogg_lacing_for_packet(len: usize) -> Vec<u8> {
    let mut out = Vec::new();
    let mut remain = len;
    while remain >= 255 {
        out.push(255);
        remain -= 255;
    }
    out.push(remain as u8);
    out
}

fn paginate_ogg_headers(packets: &[OggPacket], serial: u32, bos: bool) -> Vec<Vec<u8>> {
    let mut seg_laces: Vec<u8> = Vec::new();
    let mut seg_payloads: Vec<Vec<u8>> = Vec::new();
    let mut seg_ends: Vec<bool> = Vec::new();
    let mut seg_granules: Vec<i64> = Vec::new();
    let mut first_packet_end_seg: Option<usize> = None;
    for (pi, packet) in packets.iter().enumerate() {
        let lacing = ogg_lacing_for_packet(packet.bytes.len());
        let mut offset = 0usize;
        for (i, &lace) in lacing.iter().enumerate() {
            seg_laces.push(lace);
            if lace > 0 {
                seg_payloads.push(packet.bytes[offset..offset + lace as usize].to_vec());
                offset += lace as usize;
            } else {
                seg_payloads.push(Vec::new());
            }
            let is_end = i == lacing.len() - 1;
            seg_ends.push(is_end);
            seg_granules.push(packet.granule);
            if pi == 0 && is_end {
                first_packet_end_seg = Some(seg_laces.len());
            }
        }
    }
    let split = first_packet_end_seg.unwrap_or(0);
    let mut pages = Vec::new();
    let mut seq = 0u32;
    let mut index = 0usize;
    let mut prev_ended = true;
    while index < seg_laces.len() {
        let group_end = if index < split { split } else { seg_laces.len() };
        let count = (group_end - index).min(255);
        let segments = &seg_laces[index..index + count];
        let mut payload = Vec::new();
        let mut granule = -1i64;
        for i in 0..count {
            payload.extend_from_slice(&seg_payloads[index + i]);
            if seg_ends[index + i] {
                granule = seg_granules[index + i];
            }
        }
        let continued = index > 0 && !prev_ended;
        let header_type = (if seq == 0 && bos { 0x02 } else { 0 }) | (if continued { 0x01 } else { 0 });
        pages.push(build_ogg_page(serial, seq, header_type, granule, segments, &payload));
        seq += 1;
        prev_ended = seg_ends[index + count - 1];
        index += count;
    }
    pages
}

fn rewrite_ogg(bytes: &[u8], edit: &Edit) -> Result<Vec<u8>, String> {
    let pages = parse_ogg_pages(bytes)?;
    if pages.is_empty() {
        return Err("OGG 文件为空，已取消写入".into());
    }
    let packets = extract_ogg_packets(bytes, &pages)?;
    let new_headers = rebuild_ogg_headers(&packets, edit)?;
    let header_count = new_headers.len();
    let last_header_packet = &packets[header_count - 1];
    let last_header_page_index = last_header_packet.end_page;
    let last_header_page = &pages[last_header_page_index];
    let mut packet_end_offset: Option<usize> = None;
    let mut completed = 0usize;
    'outer: for pi in 0..=last_header_page_index {
        let pg = &pages[pi];
        let mut p = pg.payload_start;
        for &lace in &pg.lacing {
            p += lace as usize;
            if lace < 255 {
                completed += 1;
                if completed == header_count {
                    packet_end_offset = Some(p);
                    break 'outer;
                }
            }
        }
    }
    if packet_end_offset != Some(last_header_page.end) {
        return Err("OGG 头部与音频共享页面，暂不支持重写".into());
    }
    let cut_page = last_header_page_index + 1;
    let serial = pages[0].serial;
    let new_header_pages = paginate_ogg_headers(&new_headers, serial, true);
    let delta = new_header_pages.len() as i64 - cut_page as i64;
    let mut out = Vec::new();
    for p in &new_header_pages {
        out.extend_from_slice(p);
    }
    for pg in pages.iter().skip(cut_page) {
        let mut raw = bytes[pg.start..pg.end].to_vec();
        let seq = (pg.sequence as i64 + delta) as u32;
        put_le32_at(&mut raw, 18, seq);
        put_le32_at(&mut raw, 22, 0);
        let crc = ogg_crc(&raw);
        put_le32_at(&mut raw, 22, crc);
        out.extend_from_slice(&raw);
    }
    Ok(out)
}

// ============================================================ WAV

struct WavChunk {
    id: [u8; 4],
    data: Vec<u8>,
}
impl WavChunk {
    fn id_str(&self) -> String {
        latin1(&self.id)
    }
}

fn parse_wav_chunks(bytes: &[u8]) -> Result<Vec<WavChunk>, String> {
    if bytes.len() < 12 || &bytes[..4] != b"RIFF" || &bytes[8..12] != b"WAVE" {
        return Err("不是有效的 WAV 文件，已取消写入".into());
    }
    let mut chunks = Vec::new();
    let mut p = 12usize;
    while p < bytes.len() {
        if p + 8 > bytes.len() {
            break;
        }
        let id = [bytes[p], bytes[p + 1], bytes[p + 2], bytes[p + 3]];
        let size = le32(bytes, p + 4) as usize;
        let d = p + 8;
        if d + size > bytes.len() {
            return Err("WAV 块结构不完整，已取消写入".into());
        }
        chunks.push(WavChunk { id, data: bytes[d..d + size].to_vec() });
        p = d + size;
        if size & 1 == 1 && p < bytes.len() {
            p += 1;
        }
    }
    Ok(chunks)
}

fn build_wav_chunk(id: &str, data: &[u8]) -> Vec<u8> {
    let mut out = vec![0u8; 8 + data.len() + (data.len() & 1)];
    out[..4].copy_from_slice(id.as_bytes());
    put_le32_at(&mut out, 4, data.len() as u32);
    out[8..8 + data.len()].copy_from_slice(data);
    out
}

fn parse_wav_info(info: &[u8]) -> Vec<WavChunk> {
    if info.len() < 4 || &info[..4] != b"INFO" {
        return Vec::new();
    }
    let mut out = Vec::new();
    let mut p = 4usize;
    while p + 8 <= info.len() {
        let id = [info[p], info[p + 1], info[p + 2], info[p + 3]];
        let size = le32(info, p + 4) as usize;
        if p + 8 + size > info.len() {
            break;
        }
        out.push(WavChunk { id, data: info[p + 8..p + 8 + size].to_vec() });
        p += 8 + size + (size & 1);
    }
    out
}

const WAV_EDITABLE: [&str; 6] = ["INAM", "IART", "IPRD", "ICRD", "ITRK", "IAAR"];

fn wav_info_value(value: &str) -> Vec<u8> {
    let mut b = value.trim().as_bytes().to_vec();
    b.push(0);
    b
}

fn build_wav_info(existing: &[WavChunk], edit: &Edit) -> Vec<u8> {
    let mut preserved: Vec<&WavChunk> = existing
        .iter()
        .filter(|c| !WAV_EDITABLE.contains(&c.id_str().as_str()))
        .collect();
    let mut out = b"INFO".to_vec();
    let mut add = |id: &str, value: &str, out: &mut Vec<u8>| {
        let v = value.trim();
        if !v.is_empty() {
            out.extend(build_wav_chunk(id, &wav_info_value(v)));
        }
    };
    add("INAM", &edit.title, &mut out);
    for a in &edit.artists {
        add("IART", a, &mut out);
    }
    add("IPRD", &edit.album, &mut out);
    add("IAAR", &edit.album_artist, &mut out);
    if edit.year > 0 {
        add("ICRD", &edit.year.to_string(), &mut out);
    }
    if edit.track_no > 0 {
        add("ITRK", &edit.track_no.to_string(), &mut out);
    }
    for c in preserved.drain(..) {
        out.extend(build_wav_chunk(&c.id_str(), &c.data));
    }
    out
}

fn is_info_chunk(c: &WavChunk) -> bool {
    c.id_str() == "LIST" && c.data.len() >= 4 && &c.data[..4] == b"INFO"
}

fn rewrite_wav(bytes: &[u8], edit: &Edit) -> Result<Vec<u8>, String> {
    let chunks = parse_wav_chunks(bytes)?;
    let existing_info_count = chunks.iter().filter(|c| is_info_chunk(c)).count();
    let existing_info: Option<Vec<u8>> = chunks
        .iter()
        .find(|c| is_info_chunk(c))
        .map(|c| c.data.clone());
    let mut replaced_info = false;
    let mut out_chunks: Vec<WavChunk> = Vec::new();
    let mut inserted = existing_info_count > 0;
    for c in chunks {
        let is_info = is_info_chunk(&c);
        if is_info {
            if !replaced_info {
                let info = build_wav_info(&parse_wav_info(&c.data), edit);
                out_chunks.push(WavChunk { id: *b"LIST", data: info });
                replaced_info = true;
                inserted = true;
            }
            continue;
        }
        if c.id_str() == "data" && !inserted {
            let existing = existing_info
                .as_ref()
                .map(|d| parse_wav_info(d))
                .unwrap_or_default();
            let info = build_wav_info(&existing, edit);
            out_chunks.push(WavChunk { id: *b"LIST", data: info });
            inserted = true;
        }
        out_chunks.push(c);
    }
    if !inserted {
        let info = build_wav_info(&[], edit);
        out_chunks.push(WavChunk { id: *b"LIST", data: info });
    }
    let mut body = Vec::new();
    for c in &out_chunks {
        body.extend(build_wav_chunk(&c.id_str(), &c.data));
    }
    let mut out = vec![0u8; 12 + body.len()];
    out[..4].copy_from_slice(b"RIFF");
    put_le32_at(&mut out, 4, (4 + body.len()) as u32);
    out[8..12].copy_from_slice(b"WAVE");
    out[12..].copy_from_slice(&body);
    Ok(out)
}

fn rewrite(ext: &str, bytes: &[u8], edit: &Edit) -> Result<Vec<u8>, String> {
    match ext {
        ".mp3" => rewrite_mp3(bytes, edit),
        ".flac" => rewrite_flac(bytes, edit),
        ".m4a" => rewrite_m4a(bytes, edit),
        ".ogg" | ".oga" | ".opus" => rewrite_ogg(bytes, edit),
        ".wav" => rewrite_wav(bytes, edit),
        _ => Err(UNSUPPORTED_MSG.into()),
    }
}

fn fnv1a_lower(s: &str) -> u32 {
    let mut h: u32 = 0x811c9dc5;
    for u in s.to_lowercase().encode_utf16() {
        h ^= u as u32;
        h = h.wrapping_mul(0x01000193);
    }
    h
}

fn base_name(path: &str) -> String {
    match path.rfind(|c| c == '\\' || c == '/') {
        Some(i) => path[i + 1..].to_string(),
        None => path.to_string(),
    }
}

fn parent_dir(path: &str) -> String {
    let p = Path::new(path);
    p.parent()
        .map(|x| x.to_string_lossy().to_string())
        .unwrap_or_default()
}

fn atomic_replace(temp: &Path, target: &Path, now: u128) -> Result<(), String> {
    if fs::rename(temp, target).is_ok() {
        return Ok(());
    }
    let target_s = target.to_string_lossy().to_string();
    let old_path = PathBuf::from(parent_dir(&target_s)).join(format!(
        ".{}.music-old-{now}",
        base_name(&target_s)
    ));
    fs::rename(target, &old_path).map_err(|e| e.to_string())?;
    match fs::rename(temp, target) {
        Ok(_) => {
            let _ = fs::remove_file(&old_path);
            Ok(())
        }
        Err(e) => {
            let _ = fs::rename(&old_path, target);
            Err(e.to_string())
        }
    }
}

fn handle_write(p: &Value) -> Value {
    let path = p.get("path").and_then(|v| v.as_str()).unwrap_or("");
    let backup_dir = p.get("backupDir").and_then(|v| v.as_str()).unwrap_or("");
    if let Some(reason) = check_writable(path) {
        return err_msg(&reason);
    }
    let ext = ext_of(path.trim());
    let original = match fs::read(path) {
        Ok(b) => b,
        Err(_) => return err_msg("读取原文件失败，未做任何修改"),
    };
    let edit = Edit::from_value(p.get("edit").unwrap_or(&Value::Null));
    let output = match rewrite(&ext, &original, &edit) {
        Ok(o) => o,
        Err(e) => return err_msg(&e),
    };
    let backup_root = PathBuf::from(backup_dir);
    if fs::create_dir_all(&backup_root).is_err() {
        return err_msg("无法创建备份文件，原文件未修改");
    }
    let backup_path = backup_root.join(format!(
        "{:x}-{}.bak",
        fnv1a_lower(path),
        now_ms()
    ));
    let backup_ok = (|| -> std::io::Result<()> {
        let mut f = File::create(&backup_path)?;
        f.write_all(&original)?;
        f.sync_all()?;
        Ok(())
    })()
    .is_ok();
    if !backup_ok {
        let _ = fs::remove_file(&backup_path);
        return err_msg("无法创建备份文件，原文件未修改");
    }
    let now = now_micros();
    let parent = parent_dir(path);
    let temp_path = PathBuf::from(&parent).join(format!(
        ".{}.music-tmp-{now}",
        base_name(path)
    ));
    let write_result = (|| -> Result<(), String> {
        let mut f = File::create(&temp_path).map_err(|e| e.to_string())?;
        f.write_all(&output).map_err(|e| e.to_string())?;
        f.sync_all().map_err(|e| e.to_string())?;
        drop(f);
        atomic_replace(&temp_path, Path::new(path), now)
    })();
    if write_result.is_err() {
        let _ = fs::remove_file(&temp_path);
        return err_msg("写入失败 | 原文件未改动");
    }
    match fs::metadata(path) {
        Ok(m) => {
            let modified_ms = m
                .modified()
                .ok()
                .and_then(|t| t.duration_since(UNIX_EPOCH).ok())
                .map(|d| d.as_millis() as i64)
                .unwrap_or(0);
            json!({
                "ok": true,
                "success": true,
                "path": path,
                "backupPath": backup_path.to_string_lossy(),
                "sizeBytes": m.len(),
                "modifiedMs": modified_ms,
            })
        }
        Err(_) => err_msg("写入失败 | 原文件未改动"),
    }
}

pub fn handle(action: &str, p: &Value) -> Value {
    match action {
        "tagWriteSupported" => json!({
            "ok": true,
            "extensions": SUPPORTED,
            "unsupportedMessage": UNSUPPORTED_MSG,
        }),
        "tagCheckWritable" => {
            let path = p.get("path").and_then(|v| v.as_str()).unwrap_or("");
            match check_writable(path) {
                None => json!({"ok": true, "writable": true}),
                Some(reason) => {
                    let ext = ext_of(path.trim());
                    let exists = Path::new(path.trim()).exists();
                    let failure = if !SUPPORTED.contains(&ext.as_str()) {
                        "unsupportedFormat"
                    } else if !exists {
                        "fileMissing"
                    } else {
                        "notWritable"
                    };
                    json!({
                        "ok": true,
                        "writable": false,
                        "reason": reason,
                        "failure": failure,
                    })
                }
            }
        }
        "tagWrite" => handle_write(p),
        "tagEditNormalized" => {
            let edit = Edit::from_value(p.get("edit").unwrap_or(&Value::Null));
            json!({
                "ok": true,
                "edit": {
                    "title": edit.title,
                    "artists": edit.artists,
                    "album": edit.album,
                    "albumArtist": edit.album_artist,
                    "year": edit.year,
                    "trackNo": edit.track_no,
                }
            })
        }
        _ => json!({"ok": false, "error": {"code": "unknown_action", "message": action}}),
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn mp3_rewrite_preserves_audio_and_unknown_frames() {
        let mut src = vec![0u8; 10 + 20];
        src[..3].copy_from_slice(b"ID3");
        src[3] = 3;
        write_syncsafe(&mut src, 6, 20);
        let mut frame = vec![0u8; 10 + 2];
        frame[..4].copy_from_slice(b"APIC");
        put_be32(&mut frame, 4, 2);
        src[10..22].copy_from_slice(&frame);
        let audio = b"\xff\xfb\x90\x00audio";
        src.extend_from_slice(audio);
        let edit = Edit {
            title: "测试标题".into(),
            artists: vec!["A".into(), "B".into()],
            album: "专辑".into(),
            album_artist: "AA".into(),
            year: 2024,
            track_no: 3,
        };
        let out = rewrite_mp3(&src, &edit).unwrap();
        assert_eq!(&out[out.len() - audio.len()..], audio);
        assert!(out.windows(4).any(|w| w == b"APIC"));
    }
}
