//! 本地加密音频格式识别、解码与缓存（NCM / QMC / KWM / KGM / VPR / XM / TM）。
//!
//! 所有算法、缓存键、并发复用与流式解密都由 Rust 唯一实现，Dart 只转发路径与字节。

use aes::cipher::{BlockDecrypt, KeyInit};
use base64::Engine as _;
use serde_json::{json, Value};
use std::fs::{self, File, OpenOptions};
use std::io::{Read, Seek, SeekFrom, Write};
use std::path::PathBuf;
use std::sync::{Mutex, OnceLock};
use std::time::{SystemTime, UNIX_EPOCH};

const EXTENSIONS: [&str; 29] = [
    ".ncm",
    ".qmc0",
    ".qmc2",
    ".qmc3",
    ".qmcflac",
    ".qmcogg",
    ".mflac",
    ".mflac0",
    ".mgg",
    ".mgg0",
    ".mgg1",
    ".mggl",
    ".tkm",
    ".bkcmp3",
    ".bkcflac",
    ".666c6163",
    ".6d7033",
    ".6f6767",
    ".6d3461",
    ".776176",
    ".kwm",
    ".kgm",
    ".kgma",
    ".vpr",
    ".xm",
    ".tm0",
    ".tm2",
    ".tm3",
    ".tm6",
];

fn outer_to_ext(ext: &str) -> Option<&'static str> {
    Some(match ext {
        ".qmc0" | ".qmc3" => "mp3",
        ".qmc2" | ".qmcogg" => "ogg",
        ".qmcflac" | ".mflac" | ".mflac0" | ".bkcflac" | ".666c6163" => "flac",
        ".mgg" | ".mgg0" | ".mgg1" | ".mggl" | ".6f6767" => "ogg",
        ".tkm" | ".tm2" | ".tm6" | ".6d3461" => "m4a",
        ".bkcmp3" | ".6d7033" | ".tm0" | ".tm3" => "mp3",
        ".776176" => "wav",
        _ => return None,
    })
}

fn provider_name(ext: &str) -> &'static str {
    match ext {
        ".ncm" => "网易云音乐 NCM",
        ".qmc0" | ".qmc2" | ".qmc3" | ".qmcflac" | ".qmcogg" => "QQ 音乐 QMC",
        ".mflac" | ".mflac0" => "QQ 音乐 MFLAC",
        ".mgg" | ".mgg0" | ".mgg1" | ".mggl" => "QQ 音乐 MGG",
        ".tkm" => "QQ 音乐 TKM",
        ".bkcmp3" | ".bkcflac" => "Moo 音乐 BKC",
        ".666c6163" | ".6d7033" | ".6f6767" | ".6d3461" | ".776176" => "QQ 微云加密",
        ".kwm" => "酷我音乐 KWM",
        ".kgm" | ".kgma" | ".vpr" => "酷狗音乐 KGM",
        ".xm" => "虾米音乐 XM",
        ".tm0" | ".tm2" | ".tm3" | ".tm6" => "QQ 音乐 TM",
        _ => "",
    }
}

fn ext_of(path: &str) -> String {
    match path.rfind('.') {
        Some(dot) => path[dot..].to_lowercase(),
        None => String::new(),
    }
}

pub(crate) fn extension_of(path: &str) -> String {
    ext_of(path)
}

pub(crate) fn is_encrypted_path(path: &str) -> bool {
    is_encrypted_ext(&ext_of(path))
}

pub(crate) fn all_extensions() -> Vec<&'static str> {
    EXTENSIONS.to_vec()
}

pub(crate) fn read_ncm_meta_value(path: &str) -> Value {
    read_ncm_meta_impl(path)
}

pub(crate) fn ensure_decoded_for_tag(
    path: &str,
    cache_dir: &str,
    kgm_mask_path: Option<&str>,
) -> Result<String, String> {
    ensure_decoded_impl(path, cache_dir, kgm_mask_path)
}

fn is_encrypted_ext(ext: &str) -> bool {
    EXTENSIONS.contains(&ext)
}

fn is_qmc(ext: &str) -> bool {
    outer_to_ext(ext).is_some() && !matches!(ext, ".tm0" | ".tm2" | ".tm3" | ".tm6")
}

fn err(msg: impl Into<String>) -> Value {
    json!({"ok": false, "error": msg.into()})
}

#[derive(Clone)]
struct Decoded {
    bytes: Vec<u8>,
    ext: String,
}

fn hex_bytes(hex: &str) -> Vec<u8> {
    let b = hex.as_bytes();
    (0..b.len() / 2)
        .map(|i| u8::from_str_radix(&hex[i * 2..i * 2 + 2], 16).unwrap_or(0))
        .collect()
}

fn u32le(data: &[u8], off: usize) -> u32 {
    u32::from_le_bytes([data[off], data[off + 1], data[off + 2], data[off + 3]])
}

fn u32be(data: &[u8], off: usize) -> u32 {
    u32::from_be_bytes([data[off], data[off + 1], data[off + 2], data[off + 3]])
}

fn xor_bytes(data: &[u8], v: u8) -> Vec<u8> {
    data.iter().map(|b| b ^ v).collect()
}

fn pkcs7_unpad(mut data: Vec<u8>) -> Vec<u8> {
    if data.is_empty() {
        return data;
    }
    let pad = *data.last().unwrap() as usize;
    if pad < 1 || pad > 16 || pad > data.len() {
        return data;
    }
    if data[data.len() - pad..].iter().any(|&b| b as usize != pad) {
        return data;
    }
    data.truncate(data.len() - pad);
    data
}

fn aes_ecb_decrypt(key: &[u8], cipher_text: &[u8]) -> Result<Vec<u8>, String> {
    if cipher_text.is_empty() || cipher_text.len() % 16 != 0 {
        return Err("AES-ECB 密文长度异常".into());
    }
    let cipher = aes::Aes128::new_from_slice(key).map_err(|_| "AES 密钥长度异常".to_string())?;
    let mut out = cipher_text.to_vec();
    for block in out.chunks_exact_mut(16) {
        let ga = aes::cipher::generic_array::GenericArray::from_mut_slice(block);
        cipher.decrypt_block(ga);
    }
    Ok(pkcs7_unpad(out))
}

fn base64_loose(text: &str) -> Option<Vec<u8>> {
    let mut s: String = text
        .chars()
        .filter(|c| c.is_ascii_alphanumeric() || *c == '+' || *c == '/' || *c == '=')
        .collect();
    let rem = s.len() % 4;
    if rem != 0 {
        for _ in 0..(4 - rem) {
            s.push('=');
        }
    }
    base64::engine::general_purpose::STANDARD.decode(s).ok()
}

fn latin1_decode(raw: &[u8]) -> String {
    raw.iter().map(|&b| b as char).collect()
}

pub(crate) fn sniff_audio_ext(bytes: &[u8], offset: usize, fallback: &str) -> String {
    if bytes.len() <= offset {
        return fallback.into();
    }
    let n = bytes.len() - offset;
    let b = &bytes[offset..];
    if n >= 4 {
        if &b[..4] == b"fLaC" {
            return "flac".into();
        }
        if &b[..4] == b"OggS" {
            return "ogg".into();
        }
        if &b[..4] == b"RIFF" {
            return "wav".into();
        }
        if &b[..3] == b"ID3" {
            return "mp3".into();
        }
    }
    if n >= 8 && &b[4..8] == b"ftyp" {
        return "m4a".into();
    }
    if n >= 2 && b[0] == 0xff && (b[1] & 0xe0) == 0xe0 {
        if (b[1] & 0x06) == 0 {
            return "aac".into();
        }
        return "mp3".into();
    }
    fallback.into()
}

// ------------------------------------------------------------------ NCM

const NCM_CORE_KEY_HEX: &str = "687a4852416d736f356b496e62617857";
const NCM_META_KEY_HEX: &str = "2331346C6A6B5F215C5D2630553C2728";
const NCM_MAGIC: &[u8] = b"CTENFDAM";

fn parse_ncm_meta(cipher: &[u8]) -> Option<Value> {
    let x = xor_bytes(cipher, 0x63);
    if x.len() <= 22 {
        return None;
    }
    let b64_text = String::from_utf8_lossy(&x[22..]).to_string();
    let decoded = base64_loose(&b64_text)?;
    let meta_key = hex_bytes(NCM_META_KEY_HEX);
    let plain = aes_ecb_decrypt(&meta_key, &decoded).ok()?;
    let text = String::from_utf8_lossy(&plain).to_string();
    let json_text: String;
    if let Some(colon) = text.find(':') {
        let label = &text[..colon];
        let body = &text[colon + 1..];
        if label == "dj" {
            let obj: Value = serde_json::from_str(body).ok()?;
            let main = obj.get("mainMusic")?;
            if main.is_object() {
                return Some(main.clone());
            }
            return None;
        }
        json_text = body.to_string();
    } else {
        json_text = text;
    }
    let obj: Value = serde_json::from_str(&json_text).ok()?;
    if obj.is_object() {
        Some(obj)
    } else {
        None
    }
}

fn build_ncm_keybox(key_data: &[u8]) -> Vec<u8> {
    let mut box_: Vec<usize> = (0..256).collect();
    if key_data.is_empty() {
        return vec![0; 256];
    }
    let n = key_data.len();
    let mut j = 0usize;
    for i in 0..256 {
        j = (box_[i] + j + key_data[i % n] as usize) & 0xff;
        box_.swap(i, j);
    }
    let mut mask = vec![0u8; 256];
    for i in 0..256 {
        let jj = (i + 1) & 0xff;
        let si = box_[jj];
        let sj = box_[(jj + si) & 0xff];
        mask[i] = box_[(si + sj) & 0xff] as u8;
    }
    mask
}

fn decode_ncm(bytes: &[u8]) -> Result<Decoded, String> {
    if bytes.len() < 32 || &bytes[..8] != NCM_MAGIC {
        return Err("不是有效的 NCM 文件".into());
    }
    let mut pos = 10usize;
    let key_len = u32le(bytes, pos) as usize;
    pos += 4;
    if key_len == 0 || pos + key_len + 4 > bytes.len() {
        return Err("NCM 密钥段损坏".into());
    }
    let key_cipher = xor_bytes(&bytes[pos..pos + key_len], 0x64);
    pos += key_len;
    let core_key = hex_bytes(NCM_CORE_KEY_HEX);
    let key_plain = aes_ecb_decrypt(&core_key, &key_cipher).map_err(|_| "NCM 密钥解密失败")?;
    if key_plain.len() <= 17 {
        return Err("NCM 密钥解密失败".into());
    }
    let key_box = build_ncm_keybox(&key_plain[17..]);

    if pos + 4 > bytes.len() {
        return Err("NCM 元数据段损坏".into());
    }
    let meta_len = u32le(bytes, pos) as usize;
    pos += 4;
    if meta_len > bytes.len() - pos {
        return Err("NCM 元数据段损坏".into());
    }
    let mut meta = Value::Object(Default::default());
    if meta_len > 0 {
        if let Some(parsed) = parse_ncm_meta(&bytes[pos..pos + meta_len]) {
            meta = parsed;
        }
        pos += meta_len;
    }
    if pos + 13 > bytes.len() {
        return Err("NCM 封面段损坏".into());
    }
    let image_len = u32le(bytes, pos + 9) as usize;
    let audio_start = pos + 13 + image_len;
    if audio_start >= bytes.len() {
        return Err("NCM 音频段偏移越界".into());
    }
    let mut audio = bytes[audio_start..].to_vec();
    for (i, b) in audio.iter_mut().enumerate() {
        *b ^= key_box[i & 0xff];
    }
    let format = meta
        .get("format")
        .and_then(|v| v.as_str())
        .unwrap_or("")
        .to_lowercase();
    let ext = if format == "mp3" || format == "flac" {
        let sniffed = sniff_audio_ext(&audio, 0, &format);
        if sniffed.is_empty() { format } else { sniffed }
    } else {
        sniff_audio_ext(&audio, 0, "mp3")
    };
    Ok(Decoded { bytes: audio, ext })
}

// ------------------------------------------------------------------ QMC

const QMC_STATIC_BOX: [u8; 256] = [
    0x77, 0x48, 0x32, 0x73, 0xDE, 0xF2, 0xC0, 0xC8, 0x95, 0xEC, 0x30, 0xB2, 0x51, 0xC3, 0xE1,
    0xA0, 0x9E, 0xE6, 0x9D, 0xCF, 0xFA, 0x7F, 0x14, 0xD1, 0xCE, 0xB8, 0xDC, 0xC3, 0x4A, 0x67,
    0x93, 0xD6, 0x28, 0xC2, 0x91, 0x70, 0xCA, 0x8D, 0xA2, 0xA4, 0xF0, 0x08, 0x61, 0x90, 0x7E,
    0x6F, 0xA2, 0xE0, 0xEB, 0xAE, 0x3E, 0xB6, 0x67, 0xC7, 0x92, 0xF4, 0x91, 0xB5, 0xF6, 0x6C,
    0x5E, 0x84, 0x40, 0xF7, 0xF3, 0x1B, 0x02, 0x7F, 0xD5, 0xAB, 0x41, 0x89, 0x28, 0xF4, 0x25,
    0xCC, 0x52, 0x11, 0xAD, 0x43, 0x68, 0xA6, 0x41, 0x8B, 0x84, 0xB5, 0xFF, 0x2C, 0x92, 0x4A,
    0x26, 0xD8, 0x47, 0x6A, 0x7C, 0x95, 0x61, 0xCC, 0xE6, 0xCB, 0xBB, 0x3F, 0x47, 0x58, 0x89,
    0x75, 0xC3, 0x75, 0xA1, 0xD9, 0xAF, 0xCC, 0x08, 0x73, 0x17, 0xDC, 0xAA, 0x9A, 0xA2, 0x16,
    0x41, 0xD8, 0xA2, 0x06, 0xC6, 0x8B, 0xFC, 0x66, 0x34, 0x9F, 0xCF, 0x18, 0x23, 0xA0, 0x0A,
    0x74, 0xE7, 0x2B, 0x27, 0x70, 0x92, 0xE9, 0xAF, 0x37, 0xE6, 0x8C, 0xA7, 0xBC, 0x62, 0x65,
    0x9C, 0xC2, 0x08, 0xC9, 0x88, 0xB3, 0xF3, 0x43, 0xAC, 0x74, 0x2C, 0x0F, 0xD4, 0xAF, 0xA1,
    0xC3, 0x01, 0x64, 0x95, 0x4E, 0x48, 0x9F, 0xF4, 0x35, 0x78, 0x95, 0x7A, 0x39, 0xD6, 0x6A,
    0xA0, 0x6D, 0x40, 0xE8, 0x4F, 0xA8, 0xEF, 0x11, 0x1D, 0xF3, 0x1B, 0x3F, 0x3F, 0x07, 0xDD,
    0x6F, 0x5B, 0x19, 0x30, 0x19, 0xFB, 0xEF, 0x0E, 0x37, 0xF0, 0x0E, 0xCD, 0x16, 0x49, 0xFE,
    0x53, 0x47, 0x13, 0x1A, 0xBD, 0xA4, 0xF1, 0x40, 0x19, 0x60, 0x0E, 0xED, 0x68, 0x09, 0x06,
    0x5F, 0x4D, 0xCF, 0x3D, 0x1A, 0xFE, 0x20, 0x77, 0xE4, 0xD9, 0xDA, 0xF9, 0xA4, 0x2B, 0x76,
    0x1C, 0x71, 0xDB, 0x00, 0xBC, 0xFD, 0x0C, 0x6C, 0xA5, 0x47, 0xF7, 0xF6, 0x00, 0x79, 0x4A,
    0x11,
];

enum QmcCipher {
    Static,
    Map(Vec<u8>),
    Rc4 { key: Vec<u8>, s: Vec<u8>, hash: u32 },
}

fn qmc_static_mask(offset: usize) -> u8 {
    let mut off = offset;
    if off > 0x7fff {
        off %= 0x7fff;
    }
    QMC_STATIC_BOX[(off * off + 27) & 0xff]
}

fn qmc_map_mask(key: &[u8], offset: usize) -> u8 {
    let n = key.len();
    let mut off = offset;
    if off > 0x7fff {
        off %= 0x7fff;
    }
    let idx = (off * off + 71214) % n;
    let value = key[idx] as u32;
    let r = (idx & 0x7) + 4;
    let r = r % 8;
    (((value << r) | (value >> r)) & 0xff) as u8
}

fn qmc_rc4_new(key: Vec<u8>) -> Result<QmcCipher, String> {
    let n = key.len();
    if n == 0 {
        return Err("QMC RC4 密钥为空".into());
    }
    let mut s = vec![0u8; n];
    for i in 0..n {
        s[i] = (i & 0xff) as u8;
    }
    let mut j = 0usize;
    for i in 0..n {
        j = (s[i] as usize + j + key[i % n] as usize) % n;
        s.swap(i, j);
    }
    let mut hash: u32 = 1;
    for &value in &key {
        if value == 0 {
            continue;
        }
        let next_hash = hash.wrapping_mul(value as u32);
        if next_hash == 0 || next_hash <= hash {
            break;
        }
        hash = next_hash;
    }
    Ok(QmcCipher::Rc4 { key, s, hash })
}

fn qmc_segment_key(key: &[u8], hash: u32, id: usize) -> usize {
    let n = key.len();
    let seed = key[id % n] as usize;
    if seed == 0 {
        return 0;
    }
    let idx = ((hash as f64 / ((id + 1) as f64 * seed as f64)) * 100.0).floor() as usize;
    idx % n
}

impl QmcCipher {
    fn decrypt(&self, buf: &mut [u8], mut offset: usize) {
        match self {
            QmcCipher::Static => {
                for (i, b) in buf.iter_mut().enumerate() {
                    *b ^= qmc_static_mask(offset + i);
                }
            }
            QmcCipher::Map(key) => {
                for (i, b) in buf.iter_mut().enumerate() {
                    *b ^= qmc_map_mask(key, offset + i);
                }
            }
            QmcCipher::Rc4 { key, s, hash } => {
                let n = key.len();
                let mut to_process = buf.len();
                let mut processed = 0usize;
                if to_process == 0 {
                    return;
                }
                if offset < 0x80 {
                    let len = to_process.min(0x80 - offset);
                    for i in 0..len {
                        let sk = qmc_segment_key(key, *hash, offset + i);
                        buf[processed + i] ^= key[sk];
                    }
                    to_process -= len;
                    processed += len;
                    offset += len;
                    if to_process == 0 {
                        return;
                    }
                }
                if offset % 5120 != 0 {
                    let len = (5120 - (offset % 5120)).min(to_process);
                    enc_a_segment(buf, processed, len, offset, key, *hash, s, n);
                    to_process -= len;
                    processed += len;
                    offset += len;
                    if to_process == 0 {
                        return;
                    }
                }
                while to_process > 5120 {
                    enc_a_segment(buf, processed, 5120, offset, key, *hash, s, n);
                    to_process -= 5120;
                    processed += 5120;
                    offset += 5120;
                }
                if to_process > 0 {
                    enc_a_segment(buf, processed, to_process, offset, key, *hash, s, n);
                }
            }
        }
    }
}

fn enc_a_segment(
    buf: &mut [u8],
    start: usize,
    len: usize,
    offset: usize,
    key: &[u8],
    hash: u32,
    s: &[u8],
    n: usize,
) {
    let mut sb = s.to_vec();
    let skip_len = (offset % 5120) + qmc_segment_key(key, hash, offset / 5120);
    let mut j = 0usize;
    let mut k = 0usize;
    let skip = skip_len as i64;
    let len_i = len as i64;
    for i in -skip..len_i {
        j = (j + 1) % n;
        k = (sb[j] as usize + k) % n;
        sb.swap(j, k);
        if i >= 0 {
            let idx = (sb[j] as usize + sb[k] as usize) % n;
            buf[start + i as usize] ^= sb[idx];
        }
    }
}

fn decrypt_tencent_tea(in_buf: &[u8], key: &[u8]) -> Result<Vec<u8>, String> {
    if in_buf.len() % 8 != 0 {
        return Err("QMC TEA 密文不是 8 字节对齐".into());
    }
    if in_buf.len() < 16 {
        return Err("QMC TEA 密文过短".into());
    }
    let k0 = u32be(key, 0);
    let k1 = u32be(key, 4);
    let k2 = u32be(key, 8);
    let k3 = u32be(key, 12);
    let tea_decrypt_block = |src: &[u8]| -> [u8; 8] {
        let mut v0 = u32be(src, 0);
        let mut v1 = u32be(src, 4);
        let delta: u32 = 0x9e3779b9;
        let mut sum = delta.wrapping_mul(16);
        for _ in 0..16 {
            let t1 = (v0 << 4).wrapping_add(k2);
            let t2 = v0.wrapping_add(sum);
            let t3 = (v0 >> 5).wrapping_add(k3);
            v1 = v1.wrapping_sub(t1 ^ t2 ^ t3);
            let u1 = (v1 << 4).wrapping_add(k0);
            let u2 = v1.wrapping_add(sum);
            let u3 = (v1 >> 5).wrapping_add(k1);
            v0 = v0.wrapping_sub(u1 ^ u2 ^ u3);
            sum = sum.wrapping_sub(delta);
        }
        let mut out = [0u8; 8];
        out[..4].copy_from_slice(&v0.to_be_bytes());
        out[4..].copy_from_slice(&v1.to_be_bytes());
        out
    };
    let mut tmp = tea_decrypt_block(&in_buf[..8]);
    let n_pad_len = (tmp[0] & 0x7) as usize;
    let out_len = in_buf.len() as i64 - 1 - n_pad_len as i64 - 2 - 7;
    if out_len < 0 {
        return Err("QMC TEA 解密长度异常".into());
    }
    let out_len = out_len as usize;
    let mut out = vec![0u8; out_len];
    let mut iv_prev = [0u8; 8];
    let mut iv_cur = [0u8; 8];
    iv_cur.copy_from_slice(&in_buf[..8]);
    let mut in_buf_pos = 8usize;
    let mut tmp_idx = 1 + n_pad_len;
    let mut crypt_block = |tmp: &mut [u8; 8],
                           iv_prev: &mut [u8; 8],
                           iv_cur: &mut [u8; 8],
                           in_buf_pos: &mut usize,
                           tmp_idx: &mut usize| {
        *iv_prev = *iv_cur;
        iv_cur.copy_from_slice(&in_buf[*in_buf_pos..*in_buf_pos + 8]);
        for j in 0..8 {
            tmp[j] ^= iv_cur[j];
        }
        *tmp = tea_decrypt_block(tmp);
        *in_buf_pos += 8;
        *tmp_idx = 0;
    };
    let mut i = 1;
    while i <= 2 {
        if tmp_idx < 8 {
            tmp_idx += 1;
            i += 1;
        } else {
            crypt_block(&mut tmp, &mut iv_prev, &mut iv_cur, &mut in_buf_pos, &mut tmp_idx);
        }
    }
    let mut out_pos = 0usize;
    while out_pos < out_len {
        if tmp_idx < 8 {
            out[out_pos] = tmp[tmp_idx] ^ iv_prev[tmp_idx];
            out_pos += 1;
            tmp_idx += 1;
        } else {
            crypt_block(&mut tmp, &mut iv_prev, &mut iv_cur, &mut in_buf_pos, &mut tmp_idx);
        }
    }
    for _ in 1..=7 {
        if tmp_idx >= 8 {
            return Err("QMC TEA 校验越界".into());
        }
        if tmp[tmp_idx] != iv_prev[tmp_idx] {
            return Err("QMC TEA 零填充校验失败".into());
        }
        tmp_idx += 1;
    }
    Ok(out)
}

fn qmc_derive_key(raw: &[u8]) -> Result<Vec<u8>, String> {
    let text = latin1_decode(raw);
    let decoded = base64_loose(&text).ok_or_else(|| "QMC 密钥格式无效".to_string())?;
    if decoded.len() < 16 {
        return Err("QMC 密钥格式无效".into());
    }
    let mut tea_key = [0u8; 16];
    for i in 0..8 {
        let tmp = (106.0 + i as f64 * 0.1).tan();
        let simple = ((tmp.abs() * 100.0).floor() as i32 & 0xff) as u8;
        tea_key[i * 2] = simple;
        tea_key[i * 2 + 1] = decoded[i];
    }
    let sub = decrypt_tencent_tea(&decoded[8..], &tea_key)?;
    let mut out = Vec::with_capacity(8 + sub.len());
    out.extend_from_slice(&decoded[..8]);
    out.extend_from_slice(&sub);
    Ok(out)
}

fn decode_qmc(bytes: &[u8], outer_ext: &str) -> Result<Decoded, String> {
    let size = bytes.len();
    if size < 8 {
        return Err("QMC 文件过短".into());
    }
    let last4 = &bytes[size - 4..];
    let is_qtag = last4 == b"QTag";
    let audio_size: usize;
    let cipher: QmcCipher;
    if is_qtag {
        let key_size = u32be(bytes, size - 8) as usize;
        if size < 8 + key_size {
            return Err("QMC QTag 密钥段异常".into());
        }
        audio_size = size - key_size - 8;
        if audio_size == 0 || audio_size >= size - 8 {
            return Err("QMC QTag 密钥段异常".into());
        }
        let raw_key = &bytes[audio_size..size - 8];
        let key_end = raw_key
            .iter()
            .position(|&b| b == 0x2c)
            .ok_or_else(|| "QMC 密钥缺少分隔符".to_string())?;
        let key_dec = qmc_derive_key(&raw_key[..key_end])?;
        cipher = if key_dec.len() > 300 {
            qmc_rc4_new(key_dec)?
        } else {
            if key_dec.is_empty() {
                return Err("QMC Map 密钥为空".into());
            }
            QmcCipher::Map(key_dec)
        };
    } else {
        let key_size = u32le(bytes, size - 4) as usize;
        if key_size < 0x300 {
            if size < 4 + key_size {
                return Err("QMC 密钥段长度异常".into());
            }
            audio_size = size - key_size - 4;
            if audio_size == 0 || audio_size >= size - 4 {
                return Err("QMC 密钥段长度异常".into());
            }
            let raw_key = &bytes[audio_size..size - 4];
            let key_dec = qmc_derive_key(raw_key)?;
            cipher = if key_dec.len() > 300 {
                qmc_rc4_new(key_dec)?
            } else {
                if key_dec.is_empty() {
                    return Err("QMC Map 密钥为空".into());
                }
                QmcCipher::Map(key_dec)
            };
        } else {
            audio_size = size;
            cipher = QmcCipher::Static;
        }
    }
    if audio_size == 0 || audio_size > size {
        return Err("QMC 音频长度异常".into());
    }
    let mut audio = bytes[..audio_size].to_vec();
    cipher.decrypt(&mut audio, 0);
    let fallback = outer_to_ext(outer_ext).unwrap_or("");
    let ext = sniff_audio_ext(&audio, 0, fallback);
    Ok(Decoded { bytes: audio, ext })
}

// ------------------------------------------------------------------ KWM

const KWM_MAGIC: &[u8] = b"yeelion-kuwo-tme";
const KWM_PREDEFINED_KEY: &str = "MoOtOiTvINGwd2E6n0E1i7L5t2IoOoNk";

fn decode_kwm(bytes: &[u8]) -> Result<Decoded, String> {
    if bytes.len() <= 0x400 || &bytes[..16] != KWM_MAGIC {
        return Err("不是有效的 KWM 文件".into());
    }
    let key_bytes = &bytes[0x18..0x20];
    let mut key_val: u128 = 0;
    for i in 0..8 {
        key_val |= (key_bytes[i] as u128) << (8 * i);
    }
    let mut key_str = key_val.to_string();
    if key_str.len() > 32 {
        key_str.truncate(32);
    } else if key_str.len() < 32 {
        let original = key_str.clone();
        while key_str.len() < 32 {
            key_str.push_str(&original);
        }
        key_str.truncate(32);
    }
    let mut mask = [0u8; 32];
    for i in 0..32 {
        mask[i] = KWM_PREDEFINED_KEY.as_bytes()[i] ^ key_str.as_bytes()[i];
    }
    let mut audio = bytes[0x400..].to_vec();
    for (i, b) in audio.iter_mut().enumerate() {
        *b ^= mask[i & 0x1f];
    }
    let ext = sniff_audio_ext(&audio, 0, "mp3");
    Ok(Decoded { bytes: audio, ext })
}

// ------------------------------------------------------------------ KGM / VPR

const VPR_HEADER: [u8; 16] = [
    0x05, 0x28, 0xBC, 0x96, 0xE9, 0xE4, 0x5A, 0x43, 0x91, 0xAA, 0xBD, 0xD0, 0x7A, 0xF5, 0x36,
    0x31,
];
const KGM_HEADER: [u8; 16] = [
    0x7C, 0xD5, 0x32, 0xEB, 0x86, 0x02, 0x7F, 0x4B, 0xA8, 0xAF, 0xA6, 0x8E, 0x0F, 0xFF, 0x99,
    0x14,
];
const VPR_MASK_DIFF: [u8; 17] = [
    0x25, 0xDF, 0xE8, 0xA6, 0x75, 0x1E, 0x75, 0x0E, 0x2F, 0x80, 0xF3, 0x2D, 0xB8, 0xB6, 0xE3,
    0x11, 0x00,
];
const KGM_MASK_PRE_DEF: [u8; 272] = [
    0xb8, 0xd5, 0x3d, 0xb2, 0xe9, 0xaf, 0x78, 0x8c, 0x83, 0x33, 0x71, 0x51, 0x76, 0xa0, 0xcd,
    0x37, 0x2f, 0x3e, 0x35, 0x8d, 0xa9, 0xbe, 0x98, 0xb7, 0xe7, 0x8c, 0x22, 0xce, 0x5a, 0x61,
    0xdf, 0x68, 0x69, 0x89, 0xfe, 0xa5, 0xb6, 0xde, 0xa9, 0x77, 0xfc, 0xc8, 0xbd, 0xbd, 0xe5,
    0x6d, 0x3e, 0x5a, 0x36, 0xef, 0x69, 0x4e, 0xbe, 0xe1, 0xe9, 0x66, 0x1c, 0xf3, 0xd9, 0x02,
    0xb6, 0xf2, 0x12, 0x9b, 0x44, 0xd0, 0x6f, 0xb9, 0x35, 0x89, 0xb6, 0x46, 0x6d, 0x73, 0x82,
    0x06, 0x69, 0xc1, 0xed, 0xd7, 0x85, 0xc2, 0x30, 0xdf, 0xa2, 0x62, 0xbe, 0x79, 0x2d, 0x62,
    0x62, 0x3d, 0x0d, 0x7e, 0xbe, 0x48, 0x89, 0x23, 0x02, 0xa0, 0xe4, 0xd5, 0x75, 0x51, 0x32,
    0x02, 0x53, 0xfd, 0x16, 0x3a, 0x21, 0x3b, 0x16, 0x0f, 0xc3, 0xb2, 0xbb, 0xb3, 0xe2, 0xba,
    0x3a, 0x3d, 0x13, 0xec, 0xf6, 0x01, 0x45, 0x84, 0xa5, 0x70, 0x0f, 0x93, 0x49, 0x0c, 0x64,
    0xcd, 0x31, 0xd5, 0xcc, 0x4c, 0x07, 0x01, 0x9e, 0x00, 0x1a, 0x23, 0x90, 0xbf, 0x88, 0x1e,
    0x3b, 0xab, 0xa6, 0x3e, 0xc4, 0x73, 0x47, 0x10, 0x7e, 0x3b, 0x5e, 0xbc, 0xe3, 0x00, 0x84,
    0xff, 0x09, 0xd4, 0xe0, 0x89, 0x0f, 0x5b, 0x58, 0x70, 0x4f, 0xfb, 0x65, 0xd8, 0x5c, 0x53,
    0x1b, 0xd3, 0xc8, 0xc6, 0xbf, 0xef, 0x98, 0xb0, 0x50, 0x4f, 0x0f, 0xea, 0xe5, 0x83, 0x58,
    0x8c, 0x28, 0x2c, 0x84, 0x67, 0xcd, 0xd0, 0x9e, 0x47, 0xdb, 0x27, 0x50, 0xca, 0xf4, 0x63,
    0x63, 0xe8, 0x97, 0x7f, 0x1b, 0x4b, 0x0c, 0xc2, 0xc1, 0x21, 0x4c, 0xcc, 0x58, 0xf5, 0x94,
    0x52, 0xa3, 0xf3, 0xd3, 0xe0, 0x68, 0xf4, 0x00, 0x23, 0xf3, 0x5e, 0x0a, 0x7b, 0x93, 0xdd,
    0xab, 0x12, 0xb2, 0x13, 0xe8, 0x84, 0xd7, 0xa7, 0x9f, 0x0f, 0x32, 0x4c, 0x55, 0x1d, 0x04,
    0x36, 0x52, 0xdc, 0x03, 0xf3, 0xf9, 0x4e, 0x42, 0xe9, 0x3d, 0x61, 0xef, 0x7c, 0xb6, 0xb3,
    0x93, 0x50,
];

fn transform_med8(v: u8) -> u8 {
    (v ^ ((v & 0x0f) << 4)) & 0xff
}

fn decode_kgm(bytes: &[u8], is_vpr: bool, mask_v2: &[u8]) -> Result<Decoded, String> {
    let header: &[u8] = if is_vpr { &VPR_HEADER } else { &KGM_HEADER };
    if bytes.len() < 0x2c || &bytes[..16] != header {
        return Err("不是有效的 KGM/VPR 文件".into());
    }
    let header_len = u32le(bytes, 0x10) as usize;
    if header_len < 0x20 || header_len >= bytes.len() {
        return Err("KGM 文件头长度异常".into());
    }
    let mut audio = bytes[header_len..].to_vec();
    let mut key1 = [0u8; 17];
    key1[..16].copy_from_slice(&bytes[0x1c..0x2c]);
    for (i, b) in audio.iter_mut().enumerate() {
        let med8 = transform_med8(key1[i % 17] ^ *b);
        let mask_idx = i >> 4;
        if mask_idx >= mask_v2.len() {
            return Err("酷狗 mask 数据不完整".into());
        }
        let msk8 = transform_med8(KGM_MASK_PRE_DEF[i % 272] ^ mask_v2[mask_idx]);
        let mut plain = med8 ^ msk8;
        if is_vpr {
            plain ^= VPR_MASK_DIFF[i % 17];
        }
        *b = plain;
    }
    let ext = sniff_audio_ext(&audio, 0, "mp3");
    Ok(Decoded { bytes: audio, ext })
}

fn decode_streaming_kgm_file(
    source_path: &str,
    output_path: &str,
    mask: &[u8],
    chunk_size: usize,
) -> Result<String, String> {
    let outer = ext_of(source_path);
    if !matches!(outer.as_str(), ".kgm" | ".kgma" | ".vpr") {
        return Err(format!("不支持的流式解密格式：{outer}"));
    }
    if mask.is_empty() {
        return Err("缺少酷狗解密资源 kgm.mask".into());
    }
    let is_vpr = outer == ".vpr";
    let mut input = File::open(source_path).map_err(|e| format!("打开加密文件失败：{e}"))?;
    let source_len = input
        .metadata()
        .map_err(|e| format!("读取文件信息失败：{e}"))?
        .len() as usize;
    if source_len < 0x2c {
        return Err("不是有效的 KGM/VPR 文件".into());
    }
    let mut head = [0u8; 0x2c];
    input
        .read_exact(&mut head)
        .map_err(|_| "不是有效的 KGM/VPR 文件".to_string())?;
    let header: &[u8] = if is_vpr { &VPR_HEADER } else { &KGM_HEADER };
    if &head[..16] != header {
        return Err("不是有效的 KGM/VPR 文件".into());
    }
    let header_len = u32le(&head, 0x10) as usize;
    if header_len < 0x20 || header_len >= source_len {
        return Err("KGM 文件头长度异常".into());
    }
    let mut key1 = [0u8; 17];
    key1[..16].copy_from_slice(&head[0x1c..0x2c]);
    let audio_len = source_len - header_len;
    let required_mask = (audio_len + 15) >> 4;
    if mask.len() < required_mask {
        return Err("酷狗 mask 数据不完整".into());
    }
    input
        .seek(SeekFrom::Start(header_len as u64))
        .map_err(|e| format!("定位音频失败：{e}"))?;
    let mut output = OpenOptions::new()
        .write(true)
        .create(true)
        .truncate(true)
        .open(output_path)
        .map_err(|e| format!("创建输出文件失败：{e}"))?;
    let mut output_created = true;
    let result = (|| -> Result<String, String> {
        let step = if chunk_size < 16 { 16 } else { chunk_size };
        let mut global = 0usize;
        let mut remaining = audio_len;
        let mut sniffed: Option<String> = None;
        let mut buf = vec![0u8; step];
        while remaining > 0 {
            let want = remaining.min(step);
            let chunk = &mut buf[..want];
            input
                .read_exact(chunk)
                .map_err(|_| "KGM 文件内容不完整".to_string())?;
            let mut key_idx = global % 17;
            let mut pre_idx = global % 272;
            let mut mask_idx = global >> 4;
            let mut sub = global & 15;
            for b in chunk.iter_mut() {
                let med8 = transform_med8(key1[key_idx] ^ *b);
                let msk8 = transform_med8(KGM_MASK_PRE_DEF[pre_idx] ^ mask[mask_idx]);
                let mut plain = med8 ^ msk8;
                if is_vpr {
                    plain ^= VPR_MASK_DIFF[key_idx];
                }
                *b = plain;
                key_idx += 1;
                if key_idx == 17 {
                    key_idx = 0;
                }
                pre_idx += 1;
                if pre_idx == 272 {
                    pre_idx = 0;
                }
                sub += 1;
                if sub == 16 {
                    sub = 0;
                    mask_idx += 1;
                }
            }
            if sniffed.is_none() {
                sniffed = Some(sniff_audio_ext(chunk, 0, "mp3"));
            }
            output
                .write_all(chunk)
                .map_err(|e| format!("写入解密文件失败：{e}"))?;
            global += chunk.len();
            remaining -= chunk.len();
        }
        output.flush().map_err(|e| format!("刷新解密文件失败：{e}"))?;
        output_created = false;
        Ok(sniffed.unwrap_or_else(|| "mp3".into()))
    })();
    drop(output);
    if result.is_err() && output_created {
        let _ = fs::remove_file(output_path);
    }
    result
}

// ------------------------------------------------------------------ XM / TM

fn decode_xm(bytes: &[u8]) -> Result<Decoded, String> {
    if bytes.len() < 0x20
        || &bytes[..4] != b"ifmt"
        || &bytes[8..12] != [0xfe, 0xfe, 0xfe, 0xfe]
    {
        return Err("不是有效的 XM 文件".into());
    }
    let type_text = latin1_decode(&bytes[4..8]);
    let ext = match type_text.as_str() {
        " WAV" => "wav",
        "FLAC" => "flac",
        " MP3" => "mp3",
        " A4M" => "m4a",
        _ => return Err(format!("未知的 XM 文件类型：{type_text}")),
    };
    let key = bytes[0x0f];
    let data_offset = bytes[0x0c] as usize
        | ((bytes[0x0d] as usize) << 8)
        | ((bytes[0x0e] as usize) << 16);
    let mut audio = bytes[0x10..].to_vec();
    for cur in data_offset..audio.len() {
        audio[cur] = (!audio[cur].wrapping_sub(key)) & 0xff;
    }
    Ok(Decoded {
        bytes: audio,
        ext: ext.into(),
    })
}

fn decode_tm(bytes: &[u8]) -> Result<Decoded, String> {
    if bytes.len() < 8 {
        return Err("TM 文件过短".into());
    }
    let mut out = bytes.to_vec();
    out[..8].copy_from_slice(&[0x00, 0x00, 0x00, 0x20, 0x66, 0x74, 0x79, 0x70]);
    Ok(Decoded {
        bytes: out,
        ext: "m4a".into(),
    })
}

fn decode_bytes(bytes: &[u8], outer_ext: &str, kgm_mask: Option<&[u8]>) -> Result<Decoded, String> {
    let ext = outer_ext.to_lowercase();
    if ext == ".ncm" {
        return decode_ncm(bytes);
    }
    if is_qmc(&ext) {
        return decode_qmc(bytes, &ext);
    }
    if ext == ".kwm" {
        return decode_kwm(bytes);
    }
    if matches!(ext.as_str(), ".kgm" | ".kgma" | ".vpr") {
        let mask = kgm_mask.filter(|m| !m.is_empty()).ok_or_else(|| "缺少酷狗解密资源 kgm.mask".to_string())?;
        return decode_kgm(bytes, ext == ".vpr", mask);
    }
    if ext == ".xm" {
        return decode_xm(bytes);
    }
    if ext == ".tm2" || ext == ".tm6" {
        return decode_tm(bytes);
    }
    if ext == ".tm0" || ext == ".tm3" {
        return Ok(Decoded {
            bytes: bytes.to_vec(),
            ext: sniff_audio_ext(bytes, 0, "mp3"),
        });
    }
    Err(format!("不支持的加密格式：{outer_ext}"))
}

// ------------------------------------------------------------------ file cache / metadata

static PLAYBACK_CONFIG: OnceLock<Mutex<(String, String)>> = OnceLock::new();

fn playback_config() -> &'static Mutex<(String, String)> {
    PLAYBACK_CONFIG.get_or_init(|| Mutex::new((String::new(), String::new())))
}

fn candidate_exts(outer: &str) -> Vec<String> {
    if let Some(known) = outer_to_ext(outer) {
        if !known.is_empty() {
            return vec![known.to_string()];
        }
    }
    vec![
        "mp3".into(),
        "flac".into(),
        "ogg".into(),
        "m4a".into(),
        "wav".into(),
        "aac".into(),
    ]
}

fn cache_key(path: &str, size: u64, mtime_ms: i64) -> String {
    let mut h: u32 = 0x811C9DC5;
    for unit in path.to_lowercase().encode_utf16() {
        h ^= unit as u32;
        h = h.wrapping_mul(0x01000193);
    }
    for unit in format!("{size}:{mtime_ms}").encode_utf16() {
        h ^= unit as u32;
        h = h.wrapping_mul(0x01000193);
    }
    format!("{h:08x}")
}

fn now_micros() -> u128 {
    SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .map(|d| d.as_micros())
        .unwrap_or(0)
}

fn rename_with_existing_fallback(tmp: &PathBuf, target: &PathBuf) -> Result<String, String> {
    match fs::rename(tmp, target) {
        Ok(_) => Ok(target.to_string_lossy().to_string()),
        Err(e) => {
            if let Ok(meta) = fs::metadata(target) {
                if meta.is_file() && meta.len() > 0 {
                    let _ = fs::remove_file(tmp);
                    return Ok(target.to_string_lossy().to_string());
                }
            }
            Err(format!("写入解密缓存失败：{e}"))
        }
    }
}

fn ensure_decoded_impl(path: &str, cache_dir: &str, kgm_mask_path: Option<&str>) -> Result<String, String> {
    let outer = ext_of(path);
    if !is_encrypted_ext(&outer) {
        return Ok(path.to_string());
    }
    let source = PathBuf::from(path);
    if !source.exists() {
        return Err(format!("文件不存在：{path}"));
    }
    let meta = fs::metadata(&source).map_err(|e| format!("读取文件信息失败：{e}"))?;
    let size = meta.len();
    let mtime_ms = meta
        .modified()
        .ok()
        .and_then(|t| t.duration_since(UNIX_EPOCH).ok())
        .map(|d| d.as_millis() as i64)
        .unwrap_or(0);
    let cache_root = PathBuf::from(cache_dir);
    let _ = fs::create_dir_all(&cache_root);
    let hash = cache_key(path, size, mtime_ms);
    for ext in candidate_exts(&outer) {
        let cached = cache_root.join(format!("{hash}.{ext}"));
        if let Ok(m) = fs::metadata(&cached) {
            if m.is_file() && m.len() > 0 {
                return Ok(cached.to_string_lossy().to_string());
            }
        }
    }
    let pid = std::process::id();
    if matches!(outer.as_str(), ".kgm" | ".kgma" | ".vpr") {
        let mask_path = kgm_mask_path.unwrap_or("").trim();
        if mask_path.is_empty() {
            return Err("缺少酷狗解密资源 kgm.mask".into());
        }
        let mask = fs::read(mask_path).map_err(|e| format!("读取酷狗 mask 失败：{e}"))?;
        let tmp = cache_root.join(format!(".{hash}.{pid}.{}.part", now_micros()));
        let tmp_s = tmp.to_string_lossy().to_string();
        let result = decode_streaming_kgm_file(path, &tmp_s, &mask, 1024 * 1024);
        match result {
            Ok(ext) => {
                let target = cache_root.join(format!("{hash}.{}", if ext.is_empty() { "mp3" } else { &ext }));
                let out = rename_with_existing_fallback(&tmp, &target);
                if out.is_err() {
                    let _ = fs::remove_file(&tmp);
                }
                out
            }
            Err(e) => {
                let _ = fs::remove_file(&tmp);
                Err(e)
            }
        }
    } else {
        let raw = fs::read(&source).map_err(|e| format!("读取加密文件失败：{e}"))?;
        let decoded = decode_bytes(&raw, &outer, None)?;
        let ext = if decoded.ext.is_empty() {
            sniff_audio_ext(&decoded.bytes, 0, outer_to_ext(&outer).unwrap_or(""))
        } else {
            decoded.ext
        };
        let target = cache_root.join(format!("{hash}.{ext}"));
        let tmp = cache_root.join(format!(
            "{}.{pid}_{}.part",
            target.file_name().unwrap_or_default().to_string_lossy(),
            now_micros()
        ));
        fs::write(&tmp, &decoded.bytes).map_err(|e| format!("写入解密缓存失败：{e}"))?;
        let out = rename_with_existing_fallback(&tmp, &target);
        if out.is_err() {
            let _ = fs::remove_file(&tmp);
        }
        out
    }
}

fn read_ncm_meta_impl(path: &str) -> Value {
    if ext_of(path) != ".ncm" {
        return Value::Null;
    }
    let result = (|| -> Option<Value> {
        let len = fs::metadata(path).ok()?.len();
        if len < 32 {
            return None;
        }
        let mut f = File::open(path).ok()?;
        let mut magic = [0u8; 8];
        f.read_exact(&mut magic).ok()?;
        if &magic != NCM_MAGIC {
            return None;
        }
        f.seek(SeekFrom::Start(10)).ok()?;
        let mut len_buf = [0u8; 4];
        f.read_exact(&mut len_buf).ok()?;
        let key_len = u32le(&len_buf, 0) as usize;
        if key_len == 0 || key_len > 1024 * 1024 {
            return None;
        }
        let mut key_cipher = vec![0u8; key_len];
        f.read_exact(&mut key_cipher).ok()?;
        let core_key = hex_bytes(NCM_CORE_KEY_HEX);
        let key_plain = aes_ecb_decrypt(&core_key, &xor_bytes(&key_cipher, 0x64)).ok()?;
        if key_plain.len() <= 17 {
            return None;
        }
        f.read_exact(&mut len_buf).ok()?;
        let meta_len = u32le(&len_buf, 0) as usize;
        if meta_len == 0 {
            return None;
        }
        if meta_len > 8 * 1024 * 1024 {
            return None;
        }
        let mut meta_cipher = vec![0u8; meta_len];
        f.read_exact(&mut meta_cipher).ok()?;
        let meta = parse_ncm_meta(&meta_cipher)?;
        let after_meta = 10 + 4 + key_len + 4 + meta_len;
        let mut cover: Option<Vec<u8>> = None;
        if let Ok(pos) = after_meta.checked_add(9).ok_or(()) {
            if f.seek(SeekFrom::Start(pos as u64)).is_ok() {
                let mut img_len_buf = [0u8; 4];
                if f.read_exact(&mut img_len_buf).is_ok() {
                    let img_len = u32le(&img_len_buf, 0) as usize;
                    if img_len > 0
                        && img_len <= 32 * 1024 * 1024
                        && after_meta + 13 + img_len <= len as usize
                    {
                        let mut img = vec![0u8; img_len];
                        if f.read_exact(&mut img).is_ok() {
                            cover = Some(img);
                        }
                    }
                }
            }
        }
        let title = meta
            .get("musicName")
            .map(|v| v.as_str().unwrap_or("").trim().to_string())
            .unwrap_or_default();
        let album = meta
            .get("album")
            .map(|v| v.as_str().unwrap_or("").trim().to_string())
            .unwrap_or_default();
        let mut artists: Vec<String> = Vec::new();
        if let Some(raw_artists) = meta.get("artist") {
            if let Some(arr) = raw_artists.as_array() {
                for a in arr {
                    let s = if let Some(inner) = a.as_array() {
                        inner
                            .first()
                            .map(|v| v.as_str().unwrap_or("").trim().to_string())
                            .unwrap_or_default()
                    } else if let Some(s) = a.as_str() {
                        s.trim().to_string()
                    } else {
                        String::new()
                    };
                    if !s.is_empty() && !artists.contains(&s) {
                        artists.push(s);
                    }
                }
            } else if let Some(s) = raw_artists.as_str() {
                let s = s.trim().to_string();
                if !s.is_empty() {
                    artists.push(s);
                }
            }
        }
        let duration = meta.get("duration").and_then(|v| v.as_f64()).unwrap_or(0.0).round() as i64;
        let bitrate = meta.get("bitrate").and_then(|v| v.as_f64()).unwrap_or(0.0).round() as i64;
        let format = meta
            .get("format")
            .map(|v| v.as_str().unwrap_or("").to_lowercase())
            .unwrap_or_default();
        let b64 = base64::engine::general_purpose::STANDARD;
        Some(json!({
            "title": title,
            "artists": artists,
            "album": album,
            "durationMs": duration,
            "bitrate": bitrate,
            "format": format,
            "coverBase64": cover.map(|c| b64.encode(c)),
        }))
    })();
    result.unwrap_or(Value::Null)
}

pub fn handle(action: &str, p: &Value) -> Value {
    match action {
        "extensions" => json!({"ok": true, "extensions": EXTENSIONS}),
        "isEncrypted" => {
            let path = p.get("path").and_then(|v| v.as_str()).unwrap_or("");
            json!({"ok": true, "encrypted": is_encrypted_ext(&ext_of(path))})
        }
        "providerLabel" => {
            let path = p.get("path").and_then(|v| v.as_str()).unwrap_or("");
            json!({"ok": true, "label": provider_name(&ext_of(path))})
        }
        "sniffExtension" => {
            let b64 = p.get("bytesBase64").and_then(|v| v.as_str()).unwrap_or("");
            let fallback = p.get("fallback").and_then(|v| v.as_str()).unwrap_or("");
            let bytes = match base64::engine::general_purpose::STANDARD.decode(b64) {
                Ok(b) => b,
                Err(e) => return err(format!("base64 解码失败：{e}")),
            };
            json!({"ok": true, "ext": sniff_audio_ext(&bytes, 0, fallback)})
        }
        "decodeBytes" => {
            let b64 = p.get("bytesBase64").and_then(|v| v.as_str()).unwrap_or("");
            let outer = p.get("outerExt").and_then(|v| v.as_str()).unwrap_or("");
            let bytes = match base64::engine::general_purpose::STANDARD.decode(b64) {
                Ok(b) => b,
                Err(e) => return err(format!("base64 解码失败：{e}")),
            };
            let mask = p
                .get("kgmMaskBase64")
                .and_then(|v| v.as_str())
                .and_then(|s| base64::engine::general_purpose::STANDARD.decode(s).ok());
            match decode_bytes(&bytes, outer, mask.as_deref()) {
                Ok(d) => json!({
                    "ok": true,
                    "bytesBase64": base64::engine::general_purpose::STANDARD.encode(&d.bytes),
                    "ext": d.ext,
                }),
                Err(e) => err(e),
            }
        }
        "readNcmMeta" => {
            let path = p.get("path").and_then(|v| v.as_str()).unwrap_or("");
            json!({"ok": true, "meta": read_ncm_meta_impl(path)})
        }
        "setPlaybackConfig" => {
            let cache_dir = p.get("cacheDir").and_then(|v| v.as_str()).unwrap_or("").to_string();
            let mask_path = p.get("kgmMaskPath").and_then(|v| v.as_str()).unwrap_or("").to_string();
            if let Ok(mut cfg) = playback_config().lock() {
                *cfg = (cache_dir, mask_path);
            }
            json!({"ok": true})
        }
        "playbackConfig" => {
            let cfg = playback_config().lock().map(|g| g.clone()).unwrap_or_default();
            json!({"ok": true, "cacheDir": cfg.0, "kgmMaskPath": cfg.1})
        }
        "resolveForPlayback" => {
            let path = p.get("path").and_then(|v| v.as_str()).unwrap_or("");
            let outer = ext_of(path);
            if !is_encrypted_ext(&outer) {
                return json!({"ok": true, "path": path});
            }
            let cfg = playback_config().lock().map(|g| g.clone()).unwrap_or_default();
            if cfg.0.is_empty() {
                return err("解码缓存目录尚未初始化");
            }
            let mask = if cfg.1.trim().is_empty() { None } else { Some(cfg.1.as_str()) };
            match ensure_decoded_impl(path, &cfg.0, mask) {
                Ok(out) => json!({"ok": true, "path": out}),
                Err(e) => err(e),
            }
        }
        "ensureDecoded" => {
            let path = p.get("path").and_then(|v| v.as_str()).unwrap_or("");
            let cache_dir = p.get("cacheDir").and_then(|v| v.as_str()).unwrap_or("");
            let mask = p.get("kgmMaskPath").and_then(|v| v.as_str());
            match ensure_decoded_impl(path, cache_dir, mask) {
                Ok(out) => json!({"ok": true, "path": out}),
                Err(e) => err(e),
            }
        }
        "decodeStreamingToFile" => {
            let source = p.get("sourcePath").and_then(|v| v.as_str()).unwrap_or("");
            let output = p.get("outputPath").and_then(|v| v.as_str()).unwrap_or("");
            let chunk_size = p.get("chunkSize").and_then(|v| v.as_u64()).unwrap_or(1024 * 1024) as usize;
            let mask_b64 = p.get("kgmMaskBase64").and_then(|v| v.as_str());
            let mask_path = p.get("kgmMaskPath").and_then(|v| v.as_str());
            let mask = if let Some(b64) = mask_b64 {
                match base64::engine::general_purpose::STANDARD.decode(b64) {
                    Ok(b) => b,
                    Err(e) => return err(format!("mask base64 解码失败：{e}")),
                }
            } else if let Some(mp) = mask_path {
                if mp.trim().is_empty() {
                    Vec::new()
                } else {
                    match fs::read(mp) {
                        Ok(b) => b,
                        Err(e) => return err(format!("读取酷狗 mask 失败：{e}")),
                    }
                }
            } else {
                Vec::new()
            };
            match decode_streaming_kgm_file(source, output, &mask, chunk_size) {
                Ok(ext) => json!({"ok": true, "ext": ext}),
                Err(e) => err(e),
            }
        }
        _ => json!({"ok": false, "error": {"code": "unknown_action", "message": action}}),
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn sniff_and_extension_rules() {
        assert_eq!(sniff_audio_ext(b"fLaC....", 0, ""), "flac");
        assert_eq!(sniff_audio_ext(b"OggS....", 0, ""), "ogg");
        assert_eq!(sniff_audio_ext(b"RIFF....", 0, ""), "wav");
        assert_eq!(sniff_audio_ext(b"ID3....", 0, ""), "mp3");
        assert_eq!(sniff_audio_ext(b"\0\0\0\x20ftyp", 0, ""), "m4a");
        assert_eq!(sniff_audio_ext(&[0xff, 0xf1], 0, ""), "aac");
        assert_eq!(sniff_audio_ext(&[0xff, 0xfb], 0, ""), "mp3");
        assert_eq!(sniff_audio_ext(b"xx", 0, "bin"), "bin");
        assert!(is_encrypted_ext(".ncm"));
        assert!(!is_encrypted_ext(".flac"));
        assert_eq!(provider_name(".kwm"), "酷我音乐 KWM");
        assert_eq!(provider_name(".kgm"), "酷狗音乐 KGM");
    }

    #[test]
    fn tm_tm_and_xm_and_kwm_decode() {
        let raw: Vec<u8> = (0..96).map(|i| (i * 3) as u8).collect();
        let tm = decode_tm(&raw).unwrap();
        assert_eq!(&tm.bytes[..8], &[0, 0, 0, 0x20, 0x66, 0x74, 0x79, 0x70]);
        assert_eq!(&tm.bytes[8..], &raw[8..]);
        assert_eq!(tm.ext, "m4a");

        let mut plain = b"fLaC".to_vec();
        plain.extend((0..120).map(|i| ((i * 9 + 5) & 0xff) as u8));
        let key = 0x35u8;
        let mut xm = vec![0u8; 0x10 + plain.len()];
        xm[..4].copy_from_slice(b"ifmt");
        xm[4..8].copy_from_slice(b"FLAC");
        xm[8..12].copy_from_slice(&[0xfe, 0xfe, 0xfe, 0xfe]);
        xm[0x0f] = key;
        for (i, &b) in plain.iter().enumerate() {
            xm[0x10 + i] = ((b ^ 0xff).wrapping_add(key)) & 0xff;
        }
        let x = decode_xm(&xm).unwrap();
        assert_eq!(x.bytes, plain);
        assert_eq!(x.ext, "flac");

        let pre = KWM_PREDEFINED_KEY.as_bytes();
        let key_str = "1".repeat(32);
        let mut kwm = vec![0u8; 0x400 + 700];
        kwm[..16].copy_from_slice(KWM_MAGIC);
        kwm[0x18] = 1;
        let p = b"fLaC";
        for i in 0..p.len() {
            kwm[0x400 + i] = p[i] ^ (pre[i] ^ key_str.as_bytes()[i]);
        }
        let d = decode_kwm(&kwm).unwrap();
        assert_eq!(&d.bytes[..4], p);
        assert_eq!(d.ext, "flac");
    }

    #[test]
    fn qmc_static_and_map_masks_are_deterministic() {
        assert_eq!(qmc_static_mask(0), QMC_STATIC_BOX[27]);
        let key = vec![0x12u8, 0x34, 0x56];
        assert_eq!(qmc_map_mask(&key, 0), {
            let idx = 71214 % 3;
            let v = key[idx] as u32;
            let r = (idx & 7) + 4;
            let r = r % 8;
            (((v << r) | (v >> r)) & 0xff) as u8
        });
    }
}
