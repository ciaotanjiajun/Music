//! 本地音频标签读取（MP3 / FLAC / M4A / OGG / WAV / AAC）与加密格式桥接。
//!
//! 解析规则、编码判定、封面选取、歌词与 ReplayGain 标签提取全部在 Rust 唯一实现，
//! Dart 只把结果映射为界面模型。

use crate::encrypted;
use base64::Engine as _;
use serde_json::{json, Value};
use std::fs::File;
use std::io::{Read, Seek, SeekFrom};

const HEAD_LIMIT: usize = 4 * 1024 * 1024;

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

fn syncsafe(b: &[u8], o: usize) -> usize {
    (((u8_at(b, o) & 0x7f) as usize) << 21)
        | (((u8_at(b, o + 1) & 0x7f) as usize) << 14)
        | (((u8_at(b, o + 2) & 0x7f) as usize) << 7)
        | ((u8_at(b, o + 3) & 0x7f) as usize)
}

fn ascii(b: &[u8], s: usize, e: usize) -> String {
    let end = e.min(b.len());
    if s >= end {
        return String::new();
    }
    b[s..end].iter().map(|&c| c as char).collect()
}

fn latin1(b: &[u8]) -> String {
    b.iter().map(|&c| c as char).collect()
}

fn utf8_lossy(b: &[u8]) -> String {
    String::from_utf8_lossy(b).to_string()
}

fn utf16(b: &[u8], big_endian: bool, start: usize) -> String {
    let mut units: Vec<u16> = Vec::new();
    let mut i = start;
    while i + 1 < b.len() {
        let u = if big_endian {
            ((b[i] as u16) << 8) | b[i + 1] as u16
        } else {
            (b[i] as u16) | ((b[i + 1] as u16) << 8)
        };
        units.push(u);
        i += 2;
    }
    while units.last() == Some(&0) {
        units.pop();
    }
    String::from_utf16_lossy(&units)
}

fn first_int(s: &str) -> i64 {
    let bytes = s.as_bytes();
    let mut i = 0;
    while i < bytes.len() {
        if bytes[i].is_ascii_digit() {
            let start = i;
            while i < bytes.len() && bytes[i].is_ascii_digit() {
                i += 1;
            }
            return s[start..i].parse::<i64>().unwrap_or(0);
        }
        i += 1;
    }
    0
}

fn first_year(s: &str) -> i64 {
    let bytes = s.as_bytes();
    let mut i = 0;
    while i + 4 <= bytes.len() {
        if bytes[i..i + 4].iter().all(|c| c.is_ascii_digit()) {
            return s[i..i + 4].parse::<i64>().unwrap_or(0);
        }
        i += 1;
    }
    0
}

fn looks_synced(s: &str) -> bool {
    let b = s.as_bytes();
    let mut i = 0;
    while i < b.len() {
        if b[i] == b'[' {
            let mut p = i + 1;
            let ds = p;
            while p < b.len() && p - ds < 3 && b[p].is_ascii_digit() {
                p += 1;
            }
            if p > ds && p < b.len() && b[p] == b':' && p + 2 < b.len() {
                if b[p + 1].is_ascii_digit() && b[p + 2].is_ascii_digit() {
                    return true;
                }
            }
        }
        i += 1;
    }
    false
}

fn guess_image_mime(b: &[u8]) -> &'static str {
    if b.len() >= 3 && b[0] == 0xff && b[1] == 0xd8 {
        return "image/jpeg";
    }
    if b.len() >= 8 && b[0] == 0x89 && b[1] == 0x50 && b[2] == 0x4e && b[3] == 0x47 {
        return "image/png";
    }
    "application/octet-stream"
}

fn find_float(raw: &str, allow_exp: bool) -> Option<f64> {
    let b = raw.as_bytes();
    let mut i = 0;
    while i < b.len() {
        let mut p = i;
        if b[p] == b'+' || b[p] == b'-' {
            p += 1;
        }
        let digits_start = p;
        while p < b.len() && b[p].is_ascii_digit() {
            p += 1;
        }
        let has_int = p > digits_start;
        let mut has_frac = false;
        if p < b.len() && b[p] == b'.' {
            let dot = p;
            p += 1;
            let fs = p;
            while p < b.len() && b[p].is_ascii_digit() {
                p += 1;
            }
            has_frac = p > fs;
            if !has_frac && !has_int {
                // .5 形式
                if p > fs || dot + 1 == p {
                    i += 1;
                    continue;
                }
            }
            if !has_frac && !has_int {
                i += 1;
                continue;
            }
        }
        if !has_int && !has_frac {
            i += 1;
            continue;
        }
        if allow_exp && p < b.len() && (b[p] == b'e' || b[p] == b'E') {
            let mut q = p + 1;
            if q < b.len() && (b[q] == b'+' || b[q] == b'-') {
                q += 1;
            }
            let es = q;
            while q < b.len() && b[q].is_ascii_digit() {
                q += 1;
            }
            if q > es {
                p = q;
            }
        }
        if let Ok(v) = raw[i..p].parse::<f64>() {
            return Some(v);
        }
        i += 1;
    }
    None
}

struct Builder {
    title: String,
    artists: Vec<String>,
    album: String,
    album_artist: String,
    genre: String,
    year: i64,
    track_no: i64,
    disc_no: i64,
    duration_ms: i64,
    bitrate: i64,
    sample_rate: i64,
    channels: i64,
    cover: Option<Vec<u8>>,
    cover_mime: String,
    lyrics: String,
    replay_gain_db: Option<f64>,
    replay_gain_peak: Option<f64>,
}

impl Default for Builder {
    fn default() -> Self {
        Self {
            title: String::new(),
            artists: Vec::new(),
            album: String::new(),
            album_artist: String::new(),
            genre: String::new(),
            year: 0,
            track_no: 0,
            disc_no: 0,
            duration_ms: 0,
            bitrate: 0,
            sample_rate: 0,
            channels: 0,
            cover: None,
            cover_mime: String::new(),
            lyrics: String::new(),
            replay_gain_db: None,
            replay_gain_peak: None,
        }
    }
}

impl Builder {
    fn has_any_text(&self) -> bool {
        !self.title.is_empty()
            || !self.artists.is_empty()
            || !self.album.is_empty()
            || !self.album_artist.is_empty()
            || !self.genre.is_empty()
    }

    fn add_artist(&mut self, v: &str) {
        let s = v.trim();
        if s.is_empty() {
            return;
        }
        if !self.artists.iter().any(|a| a == s) {
            self.artists.push(s.to_string());
        }
    }

    fn set_year(&mut self, v: &str) {
        if self.year != 0 {
            return;
        }
        self.year = first_year(v);
    }

    fn set_track(&mut self, v: &str) {
        if self.track_no != 0 {
            return;
        }
        self.track_no = first_int(v);
    }

    fn set_disc(&mut self, v: &str) {
        if self.disc_no != 0 {
            return;
        }
        self.disc_no = first_int(v);
    }

    fn set_cover(&mut self, bytes: Vec<u8>, mime: &str) {
        if self.cover.is_some() || bytes.is_empty() {
            return;
        }
        let m = if mime.is_empty() {
            guess_image_mime(&bytes).to_string()
        } else {
            mime.to_string()
        };
        self.cover = Some(bytes);
        self.cover_mime = m;
    }

    fn set_lyrics(&mut self, v: &str) {
        let s = v.trim();
        if s.is_empty() {
            return;
        }
        if self.lyrics.is_empty() {
            self.lyrics = s.to_string();
            return;
        }
        if looks_synced(s) && !looks_synced(&self.lyrics) {
            self.lyrics = s.to_string();
        }
    }

    fn set_replay_gain(&mut self, key: &str, raw: &str) {
        let upper = key.trim().to_uppercase();
        if upper == "REPLAYGAIN_TRACK_GAIN" {
            if self.replay_gain_db.is_some() {
                return;
            }
            if let Some(v) = find_float(raw.trim(), false) {
                if v.is_finite() {
                    self.replay_gain_db = Some(v);
                }
            }
        } else if upper == "REPLAYGAIN_TRACK_PEAK" {
            if self.replay_gain_peak.is_some() {
                return;
            }
            if let Some(v) = find_float(raw.trim(), true) {
                if v.is_finite() && v >= 0.0 {
                    self.replay_gain_peak = Some(v);
                }
            }
        }
    }

    fn to_json(&self) -> Value {
        let b64 = base64::engine::general_purpose::STANDARD;
        json!({
            "title": self.title,
            "artists": self.artists,
            "album": self.album,
            "albumArtist": self.album_artist,
            "genre": self.genre,
            "year": self.year,
            "trackNo": self.track_no,
            "discNo": self.disc_no,
            "durationMs": self.duration_ms,
            "bitrate": self.bitrate,
            "sampleRate": self.sample_rate,
            "channels": self.channels,
            "coverBase64": self.cover.as_ref().map(|c| b64.encode(c)),
            "coverMime": self.cover_mime,
            "lyrics": self.lyrics,
            "replayGainTrackDb": self.replay_gain_db,
            "replayGainTrackPeak": self.replay_gain_peak,
        })
    }
}

// ------------------------------------------------------------------ MP3 / ID3

const MP3_BITRATE_V1_L3: [i64; 15] = [
    0, 32, 40, 48, 56, 64, 80, 96, 112, 128, 160, 192, 224, 256, 320,
];
const MP3_BITRATE_V2_L3: [i64; 15] = [
    0, 8, 16, 24, 32, 40, 48, 56, 64, 80, 96, 112, 128, 144, 160,
];
const MP3_SR_V1: [i64; 3] = [44100, 48000, 32000];
const MP3_SR_V2: [i64; 3] = [22050, 24000, 16000];
const MP3_SR_V25: [i64; 3] = [11025, 12000, 8000];

fn parse_mp3(b: &[u8], file_len: usize, t: &mut Builder) {
    let mut tag_bytes = 0usize;
    if b.len() >= 10 && b[0] == 0x49 && b[1] == 0x44 && b[2] == 0x33 {
        let major = b[3];
        let flags = b[5];
        let size = syncsafe(b, 6);
        tag_bytes = 10 + size + if (flags & 0x10) != 0 { 10 } else { 0 };
        let end = (10 + size).min(b.len());
        parse_id3(b, 0, end, major, t);
    }
    let mut p = tag_bytes;
    while p + 4 <= b.len() {
        if b[p] == 0xff && (b[p + 1] & 0xe0) == 0xe0 {
            break;
        }
        p += 1;
    }
    if p + 4 > b.len() {
        return;
    }
    let h = be32(b, p);
    let ver_bits = (h >> 19) & 3;
    let layer_bits = (h >> 17) & 3;
    let br_idx = ((h >> 12) & 0xf) as usize;
    let sr_idx = ((h >> 10) & 3) as usize;
    let mode = (h >> 6) & 3;
    if br_idx == 0 || br_idx == 15 || sr_idx == 3 || layer_bits == 0 {
        return;
    }
    let is_v1 = ver_bits == 3;
    let sample_rate = if is_v1 {
        MP3_SR_V1[sr_idx]
    } else if ver_bits == 2 {
        MP3_SR_V2[sr_idx]
    } else {
        MP3_SR_V25[sr_idx]
    };
    let bitrate_kbps = if is_v1 {
        MP3_BITRATE_V1_L3[br_idx]
    } else {
        MP3_BITRATE_V2_L3[br_idx]
    };
    let channels = if mode == 3 { 1 } else { 2 };
    t.sample_rate = sample_rate;
    t.channels = channels;
    t.bitrate = bitrate_kbps * 1000;
    let samples_per_frame = if layer_bits == 3 {
        384
    } else if layer_bits == 2 {
        1152
    } else if is_v1 {
        1152
    } else {
        576
    };
    let side_info = if is_v1 {
        if channels == 1 { 17 } else { 32 }
    } else if channels == 1 {
        9
    } else {
        17
    };
    let xing_pos = p + 4 + side_info;
    let mut frames = 0u32;
    if xing_pos + 12 <= b.len() {
        let tag = ascii(b, xing_pos, xing_pos + 4);
        if tag == "Xing" || tag == "Info" {
            let flags = be32(b, xing_pos + 4);
            if (flags & 0x1) != 0 {
                frames = be32(b, xing_pos + 8);
            }
        }
    }
    if frames > 0 && sample_rate > 0 {
        t.duration_ms =
            ((frames as f64) * (samples_per_frame as f64) * 1000.0 / sample_rate as f64).round()
                as i64;
        let audio_bytes = file_len as i64 - tag_bytes as i64;
        if t.duration_ms > 0 && audio_bytes > 0 {
            t.bitrate = ((audio_bytes as f64) * 8.0 * 1000.0 / t.duration_ms as f64).round() as i64;
        }
    } else if t.bitrate > 0 {
        let audio_bytes = file_len as i64 - tag_bytes as i64;
        if audio_bytes > 0 {
            t.duration_ms = ((audio_bytes as f64) * 8.0 * 1000.0 / t.bitrate as f64).round() as i64;
        }
    }
}

fn parse_id3v1(tail: &[u8], t: &mut Builder) {
    if tail.len() < 128 {
        return;
    }
    let start = tail.len() - 128;
    if !(tail[start] == 0x54 && tail[start + 1] == 0x41 && tail[start + 2] == 0x47) {
        return;
    }
    let field = |o: usize, len: usize| -> String {
        let mut e = o + len;
        while e > o && (tail[e - 1] == 0 || tail[e - 1] == 0x20) {
            e -= 1;
        }
        latin1(&tail[o..e]).trim().to_string()
    };
    if t.title.is_empty() {
        t.title = field(start + 3, 30);
    }
    if t.artists.is_empty() {
        t.add_artist(&field(start + 33, 30));
    }
    if t.album.is_empty() {
        t.album = field(start + 63, 30);
    }
    t.set_year(&field(start + 93, 4));
    if t.track_no == 0 && tail[start + 125] == 0 && tail[start + 126] != 0 {
        t.track_no = tail[start + 126] as i64;
    }
}

fn is_frame_id(id: &str) -> bool {
    if id.is_empty() {
        return false;
    }
    id.bytes()
        .all(|c| (0x41..=0x5a).contains(&c) || (0x30..=0x39).contains(&c))
}

fn parse_id3(b: &[u8], start: usize, end: usize, major: u8, t: &mut Builder) {
    let _ = end;
    if start + 10 > b.len() {
        return;
    }
    if !(b[start] == 0x49 && b[start + 1] == 0x44 && b[start + 2] == 0x33) {
        return;
    }
    let flags = b[start + 5];
    let size = syncsafe(b, start + 6);
    let mut p = start + 10;
    let mut limit = start + 10 + size;
    if limit > b.len() {
        limit = b.len();
    }
    if (flags & 0x40) != 0 && p + 4 <= limit {
        if major >= 4 {
            let esz = syncsafe(b, p);
            p += if esz >= 6 { esz } else { 6 };
        } else {
            let esz = be32(b, p) as usize;
            p += 4 + if esz > 0 { esz } else { 0 };
        }
    }
    while p < limit {
        if major == 2 {
            if p + 6 > limit {
                break;
            }
            let id = ascii(b, p, p + 3);
            if !is_frame_id(&id) {
                break;
            }
            let fsz = ((u8_at(b, p + 3) as usize) << 16)
                | ((u8_at(b, p + 4) as usize) << 8)
                | u8_at(b, p + 5) as usize;
            if fsz == 0 {
                break;
            }
            let d = p + 6;
            let fe = (d + fsz).min(limit);
            id3_frame(&id, b, d, fe, t, major);
            p = d + fsz;
        } else {
            if p + 10 > limit {
                break;
            }
            let id = ascii(b, p, p + 4);
            if !is_frame_id(&id) {
                break;
            }
            let fsz = if major >= 4 {
                syncsafe(b, p + 4)
            } else {
                be32(b, p + 4) as usize
            };
            if fsz == 0 {
                break;
            }
            let d = p + 10;
            let fe = (d + fsz).min(limit);
            id3_frame(&id, b, d, fe, t, major);
            p = d + fsz;
        }
    }
}

fn id3_text(b: &[u8], d: usize, end: usize) -> String {
    if d >= end {
        return String::new();
    }
    id3_decode(b, d + 1, end, b[d])
}

fn id3_decode(b: &[u8], start: usize, end: usize, enc: u8) -> String {
    if start >= end || start >= b.len() {
        return String::new();
    }
    let end = end.min(b.len());
    let body = &b[start..end];
    match enc {
        0 => latin1(body).replace('\0', "").trim().to_string(),
        1 => {
            if body.len() < 2 {
                return String::new();
            }
            if body[0] == 0xff && body[1] == 0xfe {
                utf16(body, false, 2).trim().to_string()
            } else if body[0] == 0xfe && body[1] == 0xff {
                utf16(body, true, 2).trim().to_string()
            } else {
                utf16(body, false, 0).trim().to_string()
            }
        }
        2 => utf16(body, true, 0).trim().to_string(),
        _ => utf8_lossy(body).replace('\0', "").trim().to_string(),
    }
}

fn skip_terminator(b: &[u8], mut p: usize, end: usize, enc: u8) -> usize {
    if enc == 1 || enc == 2 {
        while p + 1 < end {
            if b[p] == 0 && b[p + 1] == 0 {
                return p + 2;
            }
            p += 2;
        }
        return end;
    }
    while p < end {
        if b[p] == 0 {
            return p + 1;
        }
        p += 1;
    }
    end
}

fn id3_frame(id: &str, b: &[u8], d: usize, end: usize, t: &mut Builder, _major: u8) {
    if d >= end {
        return;
    }
    match id {
        "TIT2" | "TT2" => {
            if t.title.is_empty() {
                t.title = id3_text(b, d, end);
            }
        }
        "TPE1" | "TP1" => {
            let v = id3_text(b, d, end);
            for part in v.split(|c| matches!(c, '/' | ';' | '、')) {
                t.add_artist(part);
            }
        }
        "TPE2" | "TP2" => {
            if t.album_artist.is_empty() {
                t.album_artist = id3_text(b, d, end);
            }
        }
        "TALB" | "TAL" => {
            if t.album.is_empty() {
                t.album = id3_text(b, d, end);
            }
        }
        "TCON" | "TCO" => {
            if t.genre.is_empty() {
                let raw = id3_text(b, d, end);
                let cleaned = raw
                    .trim_start_matches(|c: char| c == '(' || c.is_ascii_digit() || c == ')')
                    .trim();
                let _ = cleaned;
                // 只去掉开头的「(数字)」形式。
                let mut s = raw.as_str();
                if s.starts_with('(') {
                    if let Some(close) = s.find(')') {
                        let inner = &s[1..close];
                        if !inner.is_empty() && inner.chars().all(|c| c.is_ascii_digit()) {
                            s = &s[close + 1..];
                        }
                    }
                }
                let cleaned = s.trim();
                if !cleaned.is_empty() {
                    t.genre = cleaned.to_string();
                }
            }
        }
        "TYER" | "TYE" | "TDRC" => {
            let v = id3_text(b, d, end);
            t.set_year(&v);
        }
        "TRCK" | "TRK" => {
            let v = id3_text(b, d, end);
            t.set_track(&v);
        }
        "TPOS" | "TPA" => {
            let v = id3_text(b, d, end);
            t.set_disc(&v);
        }
        "APIC" => id3_apic(b, d, end, t, false),
        "PIC" => id3_apic(b, d, end, t, true),
        "USLT" | "ULT" => {
            let v = id3_uslt(b, d, end);
            t.set_lyrics(&v);
        }
        "TXXX" | "TXX" => id3_txxx(b, d, end, t),
        _ => {}
    }
}

fn id3_uslt(b: &[u8], d: usize, end: usize) -> String {
    if d + 4 > end {
        return String::new();
    }
    let enc = b[d];
    let p = skip_terminator(b, d + 4, end, enc);
    if p >= end {
        return String::new();
    }
    id3_decode(b, p, end, enc)
}

fn id3_txxx(b: &[u8], d: usize, end: usize, t: &mut Builder) {
    if d >= end {
        return;
    }
    let enc = b[d];
    let desc_end = skip_terminator(b, d + 1, end, enc);
    let desc_raw = id3_decode(b, d + 1, desc_end, enc)
        .replace('\0', "")
        .to_uppercase()
        .trim()
        .to_string();
    if desc_raw == "REPLAYGAIN_TRACK_GAIN" || desc_raw == "REPLAYGAIN_TRACK_PEAK" {
        if desc_end >= end {
            return;
        }
        let val = id3_decode(b, desc_end, end, enc);
        t.set_replay_gain(&desc_raw, &val);
        return;
    }
    if desc_raw != "LYRICS"
        && desc_raw != "UNSYNCEDLYRICS"
        && desc_raw != "UNSYNCED LYRICS"
    {
        return;
    }
    if desc_end >= end {
        return;
    }
    let val = id3_decode(b, desc_end, end, enc);
    t.set_lyrics(&val);
}

fn id3_apic(b: &[u8], d: usize, end: usize, t: &mut Builder, v22: bool) {
    if t.cover.is_some() || d >= end {
        return;
    }
    let enc = b[d];
    let mut p = d + 1;
    let mime: String;
    if v22 {
        let mut m = ascii(b, p, p + 3).trim().to_string();
        p += 3;
        if m == "JPG" {
            m = "image/jpeg".into();
        }
        if m == "PNG" {
            m = "image/png".into();
        }
        mime = m;
    } else {
        let s = p;
        while p < end && b[p] != 0 {
            p += 1;
        }
        mime = latin1(&b[s..p.min(b.len())]).trim().to_string();
        p += 1;
    }
    p += 1;
    p = skip_terminator(b, p, end, enc);
    if p >= end || p >= b.len() {
        return;
    }
    t.set_cover(b[p..end.min(b.len())].to_vec(), &mime);
}

// ------------------------------------------------------------------ FLAC / Vorbis

fn parse_flac(b: &[u8], t: &mut Builder) {
    if b.len() < 8 {
        return;
    }
    if !(b[0] == 0x66 && b[1] == 0x4c && b[2] == 0x61 && b[3] == 0x43) {
        return;
    }
    let mut p = 4usize;
    while p + 4 <= b.len() {
        let is_last = (b[p] & 0x80) != 0;
        let typ = b[p] & 0x7f;
        let len = ((u8_at(b, p + 1) as usize) << 16)
            | ((u8_at(b, p + 2) as usize) << 8)
            | u8_at(b, p + 3) as usize;
        let d = p + 4;
        let end = d + len;
        if end > b.len() {
            break;
        }
        match typ {
            0 => flac_stream_info(b, d, end, t),
            4 => vorbis_comment(b, d, end, t),
            6 => flac_picture_block(b, d, end, t),
            _ => {}
        }
        p = end;
        if is_last {
            break;
        }
    }
}

fn flac_stream_info(b: &[u8], d: usize, end: usize, t: &mut Builder) {
    if d + 18 > end {
        return;
    }
    let mut v: u64 = 0;
    for i in 0..8 {
        v = (v << 8) | u8_at(b, d + 10 + i) as u64;
    }
    let sample_rate = ((v >> 44) & 0xfffff) as i64;
    let channels = (((v >> 41) & 0x7) + 1) as i64;
    let total_samples = (v & 0xfffffffff) as i64;
    t.sample_rate = sample_rate;
    t.channels = channels;
    if sample_rate > 0 && total_samples > 0 {
        t.duration_ms = ((total_samples as f64) * 1000.0 / sample_rate as f64).round() as i64;
    }
}

fn vorbis_comment(b: &[u8], d: usize, end: usize, t: &mut Builder) {
    let mut p = d;
    if p + 4 > end {
        return;
    }
    let vendor_len = le32(b, p) as usize;
    p += 4 + vendor_len;
    if p + 4 > end {
        return;
    }
    let count = le32(b, p) as usize;
    p += 4;
    for _ in 0..count {
        if p + 4 > end {
            break;
        }
        let len = le32(b, p) as usize;
        p += 4;
        if p + len > end {
            break;
        }
        let entry = utf8_lossy(&b[p..p + len]);
        p += len;
        let eq = match entry.find('=') {
            Some(eq) if eq > 0 => eq,
            _ => continue,
        };
        let key = entry[..eq].trim().to_uppercase();
        let value = entry[eq + 1..].trim().to_string();
        if value.is_empty() {
            continue;
        }
        match key.as_str() {
            "TITLE" => {
                if t.title.is_empty() {
                    t.title = value;
                }
            }
            "ARTIST" => t.add_artist(&value),
            "ALBUM" => {
                if t.album.is_empty() {
                    t.album = value;
                }
            }
            "ALBUMARTIST" => {
                if t.album_artist.is_empty() {
                    t.album_artist = value;
                }
            }
            "GENRE" => {
                if t.genre.is_empty() {
                    t.genre = value;
                }
            }
            "DATE" | "YEAR" => t.set_year(&value),
            "TRACKNUMBER" => t.set_track(&value),
            "DISCNUMBER" => t.set_disc(&value),
            "METADATA_BLOCK_PICTURE" => {
                if t.cover.is_none() {
                    if let Ok(bytes) = base64::engine::general_purpose::STANDARD.decode(value.as_bytes())
                    {
                        let n = bytes.len();
                        flac_picture_block(&bytes, 0, n, t);
                    }
                }
            }
            "COVERART" => {
                if t.cover.is_none() {
                    if let Ok(bytes) = base64::engine::general_purpose::STANDARD.decode(value.as_bytes())
                    {
                        t.set_cover(bytes, "");
                    }
                }
            }
            "LYRICS" | "UNSYNCEDLYRICS" | "UNSYNCED LYRICS" => t.set_lyrics(&value),
            "REPLAYGAIN_TRACK_GAIN" | "REPLAYGAIN_TRACK_PEAK" => t.set_replay_gain(&key, &value),
            _ => {}
        }
    }
}

fn flac_picture_block(b: &[u8], d: usize, end: usize, t: &mut Builder) {
    if t.cover.is_some() {
        return;
    }
    let mut p = d;
    if p + 8 > end {
        return;
    }
    p += 4;
    let mime_len = be32(b, p) as usize;
    p += 4;
    if p + mime_len > end {
        return;
    }
    let mime = latin1(&b[p..p + mime_len]);
    p += mime_len;
    if p + 4 > end {
        return;
    }
    let desc_len = be32(b, p) as usize;
    p += 4 + desc_len;
    p += 16;
    if p + 4 > end {
        return;
    }
    let data_len = be32(b, p) as usize;
    p += 4;
    if data_len == 0 || p + data_len > end {
        return;
    }
    t.set_cover(b[p..p + data_len].to_vec(), &mime);
}

// ------------------------------------------------------------------ MP4 / M4A

fn find_atom(b: &[u8], start: usize, end: usize, name: &str) -> Option<(usize, usize)> {
    let mut p = start;
    while p + 8 <= end {
        let mut size = be32(b, p) as usize;
        let typ = ascii(b, p + 4, p + 8);
        let mut header = 8usize;
        if size == 1 {
            if p + 16 > end {
                return None;
            }
            let hi = be32(b, p + 8) as u64;
            let lo = be32(b, p + 12) as u64;
            size = ((hi << 32) | lo) as usize;
            header = 16;
        } else if size == 0 {
            size = end - p;
        }
        if size < header || p + size > end {
            return None;
        }
        if typ == name {
            return Some((p + header, p + size));
        }
        p += size;
    }
    None
}

fn parse_mp4(b: &[u8], t: &mut Builder) {
    let moov = match find_atom(b, 0, b.len(), "moov") {
        Some(x) => x,
        None => return,
    };
    let (ms, me) = moov;
    if let Some((s, e)) = find_atom(b, ms, me, "mvhd") {
        if s + 4 <= e {
            let version = u8_at(b, s);
            if version == 1 && s + 32 <= e {
                let timescale = be32(b, s + 20) as u64;
                let hi = be32(b, s + 24) as u64;
                let lo = be32(b, s + 28) as u64;
                let duration = (hi << 32) | lo;
                if timescale > 0 {
                    t.duration_ms = ((duration as f64) * 1000.0 / timescale as f64).round() as i64;
                }
            } else if s + 20 <= e {
                let timescale = be32(b, s + 12) as u64;
                let duration = be32(b, s + 16) as u64;
                if timescale > 0 {
                    t.duration_ms = ((duration as f64) * 1000.0 / timescale as f64).round() as i64;
                }
            }
        }
    }
    let udta = match find_atom(b, ms, me, "udta") {
        Some(x) => x,
        None => return,
    };
    let meta = match find_atom(b, udta.0, udta.1, "meta") {
        Some(x) => x,
        None => return,
    };
    let ilst = match find_atom(b, meta.0 + 4, meta.1, "ilst") {
        Some(x) => x,
        None => return,
    };
    let mut p = ilst.0;
    let end = ilst.1;
    while p + 8 <= end {
        let mut size = be32(b, p) as usize;
        let typ = ascii(b, p + 4, p + 8);
        let mut header = 8usize;
        if size == 1 {
            if p + 16 > end {
                break;
            }
            let hi = be32(b, p + 8) as u64;
            let lo = be32(b, p + 12) as u64;
            size = ((hi << 32) | lo) as usize;
            header = 16;
        }
        if size < header || p + size > end {
            break;
        }
        let item_start = p + header;
        let item_end = p + size;
        if typ == "----" {
            mp4_freeform(b, item_start, item_end, t);
        } else if let Some((ds, de)) = find_atom(b, item_start, item_end, "data") {
            mp4_item(&typ, b, ds, de, t);
        }
        p += size;
    }
}

fn mp4_freeform(b: &[u8], start: usize, end: usize, t: &mut Builder) {
    let name_atom = find_atom(b, start, end, "name");
    let data_atom = find_atom(b, start, end, "data");
    if let (Some((ns, ne)), Some((ds, de))) = (name_atom, data_atom) {
        if ns >= ne {
            return;
        }
        let name = utf8_lossy(&b[ns..ne])
            .replace('\0', "")
            .trim()
            .to_uppercase();
        if ds + 8 > de {
            return;
        }
        let value = utf8_lossy(&b[ds + 8..de]).trim().to_string();
        if name == "REPLAYGAIN_TRACK_GAIN" || name == "REPLAYGAIN_TRACK_PEAK" {
            t.set_replay_gain(&name, &value);
        }
    }
}

fn mp4_item(typ: &str, b: &[u8], d: usize, end: usize, t: &mut Builder) {
    if d + 8 > end {
        return;
    }
    let data_type = be32(b, d);
    let payload_start = d + 8;
    if payload_start >= end {
        return;
    }
    let text = || utf8_lossy(&b[payload_start..end]).trim().to_string();
    match typ {
        "©nam" => {
            if t.title.is_empty() {
                t.title = text();
            }
        }
        "©ART" => t.add_artist(&text()),
        "aART" => {
            if t.album_artist.is_empty() {
                t.album_artist = text();
            }
        }
        "©alb" => {
            if t.album.is_empty() {
                t.album = text();
            }
        }
        "©gen" => {
            if t.genre.is_empty() {
                t.genre = text();
            }
        }
        "©day" => {
            let v = text();
            t.set_year(&v);
        }
        "trkn" => {
            if t.track_no == 0 && payload_start + 4 <= end {
                t.track_no = be16(b, payload_start + 2) as i64;
            }
        }
        "disk" => {
            if t.disc_no == 0 && payload_start + 4 <= end {
                t.disc_no = be16(b, payload_start + 2) as i64;
            }
        }
        "covr" => {
            if t.cover.is_none() {
                let mime = if data_type == 14 {
                    "image/png"
                } else {
                    "image/jpeg"
                };
                t.set_cover(b[payload_start..end].to_vec(), mime);
            }
        }
        "©lyr" => {
            let v = text();
            t.set_lyrics(&v);
        }
        _ => {}
    }
}

// ------------------------------------------------------------------ OGG

fn ogg_page(b: &[u8], p: usize) -> Option<(usize, usize)> {
    if p + 27 > b.len() {
        return None;
    }
    if !(b[p] == 0x4f && b[p + 1] == 0x67 && b[p + 2] == 0x67 && b[p + 3] == 0x53) {
        return None;
    }
    let nsegs = b[p + 26] as usize;
    if p + 27 + nsegs > b.len() {
        return None;
    }
    let mut size = 0usize;
    for i in 0..nsegs {
        size += b[p + 27 + i] as usize;
    }
    let start = p + 27 + nsegs;
    let end = start + size;
    if end > b.len() {
        return None;
    }
    Some((start, end))
}

fn parse_ogg(b: &[u8], file_len: usize, t: &mut Builder) {
    let mut p = 0usize;
    let mut packets = 0usize;
    while p + 27 <= b.len() && packets < 8 {
        let page = match ogg_page(b, p) {
            Some(x) => x,
            None => break,
        };
        let (s, e) = page;
        let payload = &b[s..e];
        if payload.len() >= 16 {
            if payload[0] == 0x01 && ascii(payload, 1, 7) == "vorbis" {
                t.channels = u8_at(payload, 11) as i64;
                t.sample_rate = le32(payload, 12) as i64;
                let nom_bitrate = le32(payload, 20) as i64;
                if nom_bitrate > 0 {
                    t.bitrate = nom_bitrate;
                }
            } else if ascii(payload, 0, 8) == "OpusHead" {
                t.channels = u8_at(payload, 9) as i64;
                t.sample_rate = le32(payload, 12) as i64;
            } else if payload[0] == 0x03 && ascii(payload, 1, 7) == "vorbis" {
                vorbis_comment(payload, 7, payload.len(), t);
                packets += 1;
            } else if ascii(payload, 0, 8) == "OpusTags" {
                vorbis_comment(payload, 8, payload.len(), t);
                packets += 1;
            }
        }
        let mut next = e;
        while next + 4 <= b.len() {
            if b[next] == 0x4f
                && b[next + 1] == 0x67
                && b[next + 2] == 0x67
                && b[next + 3] == 0x53
            {
                break;
            }
            next += 1;
        }
        if next == p {
            break;
        }
        p = next;
        packets += 1;
    }
    let rate = if t.sample_rate > 0 { t.sample_rate } else { 48000 };
    let mut last: i64 = -1;
    let from = if file_len < 65536 {
        0
    } else {
        b.len().saturating_sub(65536)
    };
    let mut i = from;
    while i + 14 <= b.len() {
        if b[i] == 0x4f && b[i + 1] == 0x67 && b[i + 2] == 0x67 && b[i + 3] == 0x53 {
            last = i as i64;
        }
        i += 1;
    }
    if last >= 0 {
        let last = last as usize;
        if last + 14 <= b.len() {
            let granule = le64(b, last + 6);
            if rate > 0 && granule > 0 {
                t.duration_ms =
                    ((granule as f64) * 1000.0 / rate as f64).round() as i64;
            }
        }
    }
    if t.bitrate == 0 && t.duration_ms > 0 {
        t.bitrate =
            ((file_len as f64) * 8.0 * 1000.0 / t.duration_ms as f64).round() as i64;
    }
}

// ------------------------------------------------------------------ WAV / AAC

fn plausible_chunk_id(b: &[u8], p: usize) -> bool {
    if p + 4 > b.len() {
        return false;
    }
    for i in 0..4 {
        let c = b[p + i];
        if !(0x20..=0x7e).contains(&c) {
            return false;
        }
    }
    true
}

fn wav_info(b: &[u8], d: usize, end: usize, t: &mut Builder) {
    let mut p = d;
    while p + 8 <= end {
        let id = ascii(b, p, p + 4);
        let sz = le32(b, p + 4) as usize;
        let s = p + 8;
        let mut e = s + sz;
        if e > end {
            e = end;
        }
        if s < e {
            let mut trimmed = e;
            while trimmed > s && (b[trimmed - 1] == 0 || b[trimmed - 1] == 0x20) {
                trimmed -= 1;
            }
            let v = utf8_lossy(&b[s..trimmed]).trim().to_string();
            match id.as_str() {
                "INAM" => {
                    if t.title.is_empty() {
                        t.title = v;
                    }
                }
                "IART" => t.add_artist(&v),
                "IPRD" => {
                    if t.album.is_empty() {
                        t.album = v;
                    }
                }
                "IAAR" => {
                    if t.album_artist.is_empty() {
                        t.album_artist = v;
                    }
                }
                "IGNR" => {
                    if t.genre.is_empty() {
                        t.genre = v;
                    }
                }
                "ICRD" => t.set_year(&v),
                "ITRK" => t.set_track(&v),
                _ => {}
            }
        }
        if sz == 0 {
            break;
        }
        p = s + sz + (sz & 1);
    }
}

fn parse_wav(b: &[u8], t: &mut Builder) {
    if b.len() < 12 {
        return;
    }
    if !(ascii(b, 0, 4) == "RIFF" && ascii(b, 8, 12) == "WAVE") {
        return;
    }
    let mut p = 12usize;
    let mut byte_rate = 0u32;
    let mut data_size = 0usize;
    while p + 8 <= b.len() {
        let id = ascii(b, p, p + 4);
        let sz = le32(b, p + 4) as usize;
        let d = p + 8;
        if id == "fmt " && d + 16 <= b.len() {
            t.channels = le16(b, d + 2) as i64;
            t.sample_rate = le32(b, d + 4) as i64;
            byte_rate = le32(b, d + 8);
            if byte_rate > 0 {
                t.bitrate = (byte_rate as i64) * 8;
            }
        } else if id == "data" {
            data_size = sz;
        } else if id == "LIST" && d + 4 <= b.len() && ascii(b, d, d + 4) == "INFO" {
            let end = (d + sz).min(b.len());
            wav_info(b, d + 4, end, t);
        } else if (id == "id3 " || id == "ID3 ") && d < b.len() {
            let major = if d + 3 < b.len() { b[d + 3] } else { 3 };
            let end = (d + sz).min(b.len());
            parse_id3(b, d, end, major, t);
        }
        if sz == 0 {
            break;
        }
        let mut next = d + sz + (sz & 1);
        if (sz & 1) == 1
            && !plausible_chunk_id(b, next)
            && plausible_chunk_id(b, d + sz)
        {
            next = d + sz;
        }
        p = next;
    }
    if byte_rate > 0 && data_size > 0 {
        t.duration_ms =
            ((data_size as f64) * 1000.0 / byte_rate as f64).round() as i64;
    }
}

fn parse_adts(b: &[u8], t: &mut Builder) {
    let mut p = 0usize;
    if b.len() > 10 && ascii(b, 0, 3) == "ID3" {
        let size = syncsafe(b, 6);
        let end = (10 + size).min(b.len());
        parse_id3(b, 0, end, b[3], t);
        p = 10 + size;
    }
    while p + 7 <= b.len() {
        if b[p] == 0xff && (b[p + 1] & 0xf0) == 0xf0 {
            break;
        }
        p += 1;
    }
    if p + 7 > b.len() {
        return;
    }
    let sr_idx = ((b[p + 2] >> 2) & 0xf) as usize;
    const RATES: [i64; 16] = [
        96000, 88200, 64000, 48000, 44100, 32000, 24000, 22050, 16000, 12000, 11025, 8000,
        7350, 0, 0, 0,
    ];
    let sr = RATES[sr_idx];
    let channel_cfg = ((b[p + 2] & 0x1) as i64) << 2 | ((b[p + 3] >> 6) & 0x3) as i64;
    if sr > 0 {
        t.sample_rate = sr;
    }
    if channel_cfg > 0 && channel_cfg < 8 {
        t.channels = channel_cfg;
    }
}

// ------------------------------------------------------------------ read / adapter

fn parse_plain(path: &str, t: &mut Builder) {
    let mut f = match File::open(path) {
        Ok(f) => f,
        Err(_) => return,
    };
    let len = match f.metadata() {
        Ok(m) => m.len() as usize,
        Err(_) => return,
    };
    if len == 0 {
        return;
    }
    let head_len = len.min(HEAD_LIMIT);
    let mut head = vec![0u8; head_len];
    if f.read_exact(&mut head).is_err() {
        return;
    }
    let ext = encrypted::extension_of(path);
    match ext.as_str() {
        ".flac" => parse_flac(&head, t),
        ".m4a" | ".mp4" => parse_mp4(&head, t),
        ".ogg" | ".oga" | ".opus" => parse_ogg(&head, len, t),
        ".wav" => parse_wav(&head, t),
        ".aac" => parse_adts(&head, t),
        _ => parse_mp3(&head, len, t),
    }
    if ext == ".mp3" && !t.has_any_text() && len > 128 {
        let mut tail = [0u8; 128];
        if f.seek(SeekFrom::Start((len - 128) as u64)).is_ok()
            && f.read_exact(&mut tail).is_ok()
        {
            parse_id3v1(&tail, t);
        }
    }
}

fn read_tag(
    path: &str,
    decode_cache_dir: Option<&str>,
    kgm_mask_path: Option<&str>,
    allow_encrypted_decode: bool,
) -> Builder {
    let mut t = Builder::default();
    if encrypted::is_encrypted_path(path) {
        let outer = encrypted::extension_of(path);
        if outer == ".ncm" {
            let meta = encrypted::read_ncm_meta_value(path);
            if meta.is_object() {
                let title = meta.get("title").and_then(|v| v.as_str()).unwrap_or("");
                let artists: Vec<String> = meta
                    .get("artists")
                    .and_then(|v| v.as_array())
                    .map(|a| {
                        a.iter()
                            .filter_map(|v| v.as_str().map(|s| s.to_string()))
                            .collect()
                    })
                    .unwrap_or_default();
                t.title = title.to_string();
                for a in &artists {
                    t.add_artist(a);
                }
                t.album = meta
                    .get("album")
                    .and_then(|v| v.as_str())
                    .unwrap_or("")
                    .to_string();
                t.duration_ms = meta.get("durationMs").and_then(|v| v.as_i64()).unwrap_or(0);
                t.bitrate = meta.get("bitrate").and_then(|v| v.as_i64()).unwrap_or(0);
                if let Some(b64) = meta.get("coverBase64").and_then(|v| v.as_str()) {
                    if let Ok(bytes) = base64::engine::general_purpose::STANDARD.decode(b64) {
                        let mime = guess_image_mime(&bytes).to_string();
                        t.set_cover(bytes, &mime);
                    }
                }
                if !t.title.is_empty() || !t.artists.is_empty() {
                    return t;
                }
                if !allow_encrypted_decode {
                    return t;
                }
            } else if !allow_encrypted_decode {
                return t;
            }
        }
        if !allow_encrypted_decode {
            return t;
        }
        let cache_dir = match decode_cache_dir {
            Some(d) if !d.is_empty() => d,
            _ => return t,
        };
        let decoded = match encrypted::ensure_decoded_for_tag(path, cache_dir, kgm_mask_path) {
            Ok(p) => p,
            Err(_) => return t,
        };
        return read_tag(&decoded, decode_cache_dir, kgm_mask_path, true);
    }
    parse_plain(path, &mut t);
    t
}

pub(crate) fn extensions() -> Vec<String> {
    let mut exts = vec![
        ".mp3", ".flac", ".wav", ".m4a", ".aac", ".ogg", ".oga", ".opus", ".wma",
    ]
    .into_iter()
    .map(|s| s.to_string())
    .collect::<Vec<_>>();
    for e in encrypted::all_extensions() {
        exts.push(e.to_string());
    }
    exts
}

fn path_stem(path: &str) -> Option<String> {
    let name = path.rsplit(|c| c == '\\' || c == '/').next().unwrap_or(path);
    let dot = name.rfind('.')?;
    if dot == 0 {
        return None;
    }
    Some(path[..path.len() - (name.len() - dot)].to_string())
}

fn base_name(path: &str) -> String {
    let name = path.rsplit(|c| c == '\\' || c == '/').next().unwrap_or(path);
    match name.rfind('.') {
        Some(dot) if dot > 0 => name[..dot].to_string(),
        _ => name.to_string(),
    }
}

fn sidecar_cover_path(path: &str) -> Option<String> {
    let stem = path_stem(path)?;
    for ext in [".jpg", ".jpeg", ".png", ".webp"] {
        let p = format!("{}{}", stem, ext);
        if std::path::Path::new(&p).exists() {
            return Some(p);
        }
    }
    None
}

fn has_sidecar_lrc(path: &str) -> bool {
    path_stem(path)
        .map(|stem| std::path::Path::new(&format!("{}.lrc", stem)).exists())
        .unwrap_or(false)
}

fn read_sidecar_meta(path: &str) -> Option<Value> {
    let stem = path_stem(path)?;
    let raw = std::fs::read_to_string(format!("{}.music.json", stem)).ok()?;
    let value: Value = serde_json::from_str(&raw).ok()?;
    if value.is_object() {
        Some(value)
    } else {
        None
    }
}

pub(crate) fn build_local_track(
    path: &str,
    size: i64,
    mtime: i64,
    cover_dir: &str,
    decode_dir: Option<&str>,
    mask_path: Option<&str>,
    decode_encrypted: bool,
) -> Value {
    let tag = read_tag(path, decode_dir, mask_path, decode_encrypted);
    let tag_json = tag.to_json();
    if !cover_dir.is_empty() {
        let _ = std::fs::create_dir_all(cover_dir);
    }
    let encrypted = encrypted::is_encrypted_path(path);
    let title_empty = tag.title.trim().is_empty();
    let tag_pending = encrypted && !decode_encrypted && title_empty && tag.artists.is_empty();
    let mut title = tag.title.trim().to_string();
    let mut artists: Vec<String> = tag
        .artists
        .iter()
        .map(|a| a.trim().to_string())
        .filter(|a| !a.is_empty())
        .collect();
    let mut album = tag.album.trim().to_string();
    let mut album_artist = tag.album_artist.trim().to_string();
    let mut source_id = String::new();
    if let Some(meta) = read_sidecar_meta(path) {
        if let Some(t) = meta.get("title").and_then(|v| v.as_str()).map(|s| s.trim()).filter(|s| !s.is_empty()) {
            title = t.to_string();
        }
        if let Some(arr) = meta.get("artists").and_then(|v| v.as_array()) {
            let parsed: Vec<String> = arr
                .iter()
                .map(|v| v.as_str().unwrap_or("").trim().to_string())
                .filter(|s| !s.is_empty())
                .collect();
            if !parsed.is_empty() {
                artists = parsed;
            }
        }
        if let Some(v) = meta.get("album").and_then(|v| v.as_str()).map(|s| s.trim()).filter(|s| !s.is_empty()) {
            album = v.to_string();
        }
        if let Some(v) = meta.get("albumArtist").and_then(|v| v.as_str()).map(|s| s.trim()).filter(|s| !s.is_empty()) {
            album_artist = v.to_string();
        }
        if let Some(v) = meta.get("sourceId").and_then(|v| v.as_str()).map(|s| s.trim()).filter(|s| !s.is_empty()) {
            source_id = v.to_string();
        }
    }
    if title.is_empty() {
        let base = base_name(path);
        let parts: Vec<&str> = base.split(" - ").collect();
        if parts.len() > 1 {
            if artists.is_empty() {
                let first = parts[0].trim();
                if !first.is_empty() {
                    artists = vec![first.to_string()];
                }
            }
            title = parts[1..].join(" - ").trim().to_string();
        } else {
            title = base.trim().to_string();
        }
    }
    if title.is_empty() {
        title = base_name(path);
    }
    let mut cover_path = String::new();
    let mut cover_cache_name = String::new();
    if let Some(raw) = tag_json.get("coverBase64").and_then(|v| v.as_str()) {
        if let Ok(bytes) = base64::engine::general_purpose::STANDARD.decode(raw) {
            let mime = tag_json.get("coverMime").and_then(|v| v.as_str()).unwrap_or("");
            let ext = if mime.contains("png") { ".png" } else if mime.contains("webp") { ".webp" } else { ".jpg" };
            let name = format!("{:x}{}", crate::library::fnv1a_utf16(&path.to_lowercase()), ext);
            let out = std::path::Path::new(cover_dir).join(&name);
            if std::fs::write(&out, &bytes).is_ok() {
                cover_path = out.to_string_lossy().to_string();
                cover_cache_name = name;
            }
        }
    }
    if cover_path.is_empty() {
        if let Some(side) = sidecar_cover_path(path) {
            cover_path = side;
        }
    }
    let duration_ms = tag.duration_ms;
    let mut bitrate = tag.bitrate;
    if bitrate == 0 && duration_ms > 0 && size > 0 {
        bitrate = ((size as f64) * 8.0 * 1000.0 / duration_ms as f64).round() as i64;
    }
    let has_lyrics = !tag.lyrics.trim().is_empty() || has_sidecar_lrc(path);
    let out = serde_json::Map::new();
    let mut out = out;
    out.insert("ok".into(), json!(true));
    if !cover_cache_name.is_empty() {
        out.insert("coverCacheName".into(), json!(cover_cache_name));
    }
    let mut track = serde_json::Map::new();
    track.insert("path".into(), json!(path));
    track.insert("title".into(), json!(title));
    if !artists.is_empty() {
        track.insert("artists".into(), json!(artists));
    }
    if !album.is_empty() {
        track.insert("album".into(), json!(album));
    }
    if !album_artist.is_empty() {
        track.insert("albumArtist".into(), json!(album_artist));
    }
    let genre = tag.genre.trim();
    if !genre.is_empty() {
        track.insert("genre".into(), json!(genre));
    }
    if tag.track_no != 0 {
        track.insert("trackNo".into(), json!(tag.track_no));
    }
    if tag.disc_no != 0 {
        track.insert("discNo".into(), json!(tag.disc_no));
    }
    if tag.year != 0 {
        track.insert("year".into(), json!(tag.year));
    }
    track.insert("durationMs".into(), json!(duration_ms));
    if bitrate != 0 {
        track.insert("bitrate".into(), json!(bitrate));
    }
    if tag.sample_rate != 0 {
        track.insert("sampleRate".into(), json!(tag.sample_rate));
    }
    if tag.channels != 0 {
        track.insert("channels".into(), json!(tag.channels));
    }
    track.insert("sizeBytes".into(), json!(size));
    track.insert("modifiedMs".into(), json!(mtime));
    if !cover_path.is_empty() {
        track.insert("coverPath".into(), json!(cover_path));
    }
    if has_lyrics {
        track.insert("hasLyrics".into(), json!(true));
    }
    if tag_pending {
        track.insert("tagPending".into(), json!(true));
    }
    if !source_id.is_empty() {
        track.insert("sourceId".into(), json!(source_id));
    }
    out.insert("track".into(), Value::Object(track));
    Value::Object(out)
}

pub(crate) fn reuse_local_track(old: Option<&Value>, key: &str, size: i64, mtime: i64) -> Value {
    let Some(old) = old else {
        return json!({"ok": true, "reused": false});
    };
    if !old.is_object() {
        return json!({"ok": true, "reused": false});
    }
    let s = old.get("sizeBytes").and_then(|v| v.as_i64()).unwrap_or(-1);
    let m = old.get("modifiedMs").and_then(|v| v.as_i64()).unwrap_or(-1);
    if s != size || m != mtime {
        return json!({"ok": true, "reused": false});
    }
    let path = old.get("path").and_then(|v| v.as_str()).unwrap_or(key);
    let cover = old.get("coverPath").and_then(|v| v.as_str()).unwrap_or("");
    let mut cover_cache_name = String::new();
    if !cover.is_empty() {
        if !std::path::Path::new(cover).exists() {
            return json!({"ok": true, "reused": false});
        }
        cover_cache_name = std::path::Path::new(cover)
            .file_name()
            .map(|n| n.to_string_lossy().to_string())
            .unwrap_or_default();
    } else if sidecar_cover_path(path).is_some() {
        return json!({"ok": true, "reused": false});
    }
    if old.get("hasLyrics").and_then(|v| v.as_bool()) != Some(true) && has_sidecar_lrc(path) {
        return json!({"ok": true, "reused": false});
    }
    let album_empty = old
        .get("album")
        .and_then(|v| v.as_str())
        .map(|s| s.trim().is_empty())
        .unwrap_or(true);
    if album_empty && read_sidecar_meta(path).is_some() {
        return json!({"ok": true, "reused": false});
    }
    json!({
        "ok": true,
        "reused": true,
        "track": old,
        "coverCacheName": cover_cache_name,
    })
}

pub fn handle(action: &str, p: &Value) -> Value {
    match action {
        "tagExtensions" => json!({"ok": true, "extensions": extensions()}),
        "reuseLocalTrack" => {
            let key = p.get("key").and_then(|v| v.as_str()).unwrap_or("");
            let size = p.get("sizeBytes").and_then(|v| v.as_i64()).unwrap_or(0);
            let mtime = p.get("modifiedMs").and_then(|v| v.as_i64()).unwrap_or(0);
            reuse_local_track(p.get("old"), key, size, mtime)
        }
        "buildLocalTrack" => {
            let path = p.get("path").and_then(|v| v.as_str()).unwrap_or("");
            if path.is_empty() {
                return json!({"ok": false, "error": "empty_path"});
            }
            let size = p.get("sizeBytes").and_then(|v| v.as_i64()).unwrap_or(0);
            let mtime = p.get("modifiedMs").and_then(|v| v.as_i64()).unwrap_or(0);
            let cover_dir = p.get("coverDir").and_then(|v| v.as_str()).unwrap_or("");
            let decode_dir = p.get("decodeDir").and_then(|v| v.as_str()).filter(|s| !s.is_empty());
            let mask_path = p.get("kgmMaskPath").and_then(|v| v.as_str()).filter(|s| !s.is_empty());
            let decode = p.get("decodeEncrypted").and_then(|v| v.as_bool()).unwrap_or(true);
            build_local_track(path, size, mtime, cover_dir, decode_dir, mask_path, decode)
        }
        "readTag" => {
            let path = p.get("path").and_then(|v| v.as_str()).unwrap_or("");
            let cache_dir = p.get("decodeCacheDir").and_then(|v| v.as_str());
            let mask_path = p.get("kgmMaskPath").and_then(|v| v.as_str());
            let allow = p
                .get("allowEncryptedDecode")
                .and_then(|v| v.as_bool())
                .unwrap_or(true);
            let t = read_tag(path, cache_dir, mask_path, allow);
            json!({"ok": true, "tag": t.to_json()})
        }
        _ => json!({"ok": false, "error": {"code": "unknown_action", "message": action}}),
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn number_and_lyrics_helpers() {
        assert_eq!(first_int("03/12"), 3);
        assert_eq!(first_year("2024-05-01"), 2024);
        assert!(looks_synced("[00:12.34]hi"));
        assert!(!looks_synced("[ar:someone]"));
        assert_eq!(find_float("-6.5 dB", false), Some(-6.5));
        assert_eq!(find_float("0.987e0", true), Some(0.987));
        assert_eq!(guess_image_mime(&[0xff, 0xd8, 0]), "image/jpeg");
    }

    #[test]
    fn wav_and_flac_minimal_tag_parse() {
        let mut wav = Vec::new();
        wav.extend_from_slice(b"RIFF");
        wav.extend_from_slice(&0u32.to_le_bytes());
        wav.extend_from_slice(b"WAVEfmt ");
        wav.extend_from_slice(&16u32.to_le_bytes());
        wav.extend_from_slice(&[1, 0, 2, 0]);
        wav.extend_from_slice(&44100u32.to_le_bytes());
        wav.extend_from_slice(&176400u32.to_le_bytes());
        wav.extend_from_slice(&[4, 0, 16, 0]);
        wav.extend_from_slice(b"LIST");
        let info_len = 4 + 8 + 5;
        wav.extend_from_slice(&(info_len as u32).to_le_bytes());
        wav.extend_from_slice(b"INFOINAM");
        wav.extend_from_slice(&5u32.to_le_bytes());
        wav.extend_from_slice(b"Test\0");
        let mut t = Builder::default();
        parse_wav(&wav, &mut t);
        assert_eq!(t.title, "Test");
        assert_eq!(t.sample_rate, 44100);
        assert_eq!(t.channels, 2);
    }
}
