//! 云音播放器 Rust 核心：网易云 weapi 加密。
//!
//! 流程与 Web 端一致：
//! 1. AES-128-CBC + PKCS7 用固定 nonce 加密 JSON；
//! 2. 再用 16 位随机密钥二次 AES-128-CBC，得到 `params`（Base64）；
//! 3. 随机密钥反转后做 RSA 公钥加密（无填充），得到 `encSecKey`（256 位 hex）。
//!
//! 对外暴露 C ABI，供 Flutter 端 dart:ffi 调用。

use aes::cipher::{block_padding::Pkcs7, BlockEncryptMut, KeyIvInit};
use base64::Engine as _;
use num_bigint::BigUint;
use rand::Rng;
use std::ffi::{CStr, CString};
use std::os::raw::c_char;

mod audio_loudness;
mod core;
mod encrypted;
mod equalizer;
mod http;
mod relay;
mod lyrics;
mod matching;
mod network;
mod playback;
mod scalar;
mod tracking;
mod playlists;
mod platform;
mod search;
mod library;
mod sleep_timer;
mod storage;
mod tag_write;
mod tags;
#[cfg(windows)]
mod msvc_math;

#[cfg(windows)]
mod float_lyric;
#[cfg(windows)]
mod shell;
#[cfg(windows)]
mod smtc;
#[cfg(windows)]
mod win_a11y;

type Aes128CbcEnc = cbc::Encryptor<aes::Aes128>;

const NONCE: &[u8; 16] = b"0CoJUm6Qyw8W8jud";
const IV: &[u8; 16] = b"0102030405060708";
const PUBLIC_KEY: &str = "010001";
const MODULUS: &str = "00e0b509f6259df8642dbc35662901477df22677ec152b5ff68ace615bb7b725\
152b3ab17a876aea8a5aa76d2e417629ec4ee341f56135fccf695280104e0312e\
cbda92557c93870114af6c9d05c4f7f0c3685b7a46bee255932575cce10b424d8\
13cfe4875d3e82047b97ddef52741d546b8e289dc6935b3ece0462db0a22b8e7";
const KEY_CHARS: &[u8] =
    b"abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789";

fn aes_encrypt_b64(data: &[u8], key: &[u8; 16]) -> String {
    let ct = Aes128CbcEnc::new(key.into(), IV.into())
        .encrypt_padded_vec_mut::<Pkcs7>(data);
    base64::engine::general_purpose::STANDARD.encode(ct)
}

fn random_key() -> [u8; 16] {
    let mut rng = rand::thread_rng();
    let mut key = [0u8; 16];
    for slot in key.iter_mut() {
        *slot = KEY_CHARS[rng.gen_range(0..KEY_CHARS.len())];
    }
    key
}

fn rsa_encrypt_hex(secret: &[u8; 16]) -> String {
    // 与官方一致：密钥反转后做 RSA 公钥加密（无填充）。
    let rev: Vec<u8> = secret.iter().rev().cloned().collect();
    let m = BigUint::from_bytes_be(&rev);
    let e = BigUint::parse_bytes(PUBLIC_KEY.as_bytes(), 16).unwrap();
    let n = BigUint::parse_bytes(MODULUS.as_bytes(), 16).unwrap();
    let c = m.modpow(&e, &n);
    format!("{:0>256}", c.to_str_radix(16))
}

/// 供 Rust 网络模块直接调用的 weapi 加密，返回 `(params, encSecKey)`。
pub fn weapi_encrypt_json(json: &str) -> (String, String) {
    let key2 = random_key();
    let enc1 = aes_encrypt_b64(json.as_bytes(), NONCE);
    let params = aes_encrypt_b64(enc1.as_bytes(), &key2);
    let sec = rsa_encrypt_hex(&key2);
    (params, sec)
}

/// weapi 加密入口。
///
/// * `json`      —— 入参 JSON 字符串（UTF-8，null 结尾）
/// * `params_out`/`params_cap` —— 输出 params（Base64，null 结尾），建议 cap ≥ 65536
/// * `sec_out`/`sec_cap`       —— 输出 encSecKey（hex，null 结尾），需 cap ≥ 257
///
/// 返回 0 成功；-1 参数错误；-2 缓冲区太小。
#[no_mangle]
pub extern "C" fn weapi_encrypt(
    json: *const c_char,
    params_out: *mut c_char,
    params_cap: usize,
    sec_out: *mut c_char,
    sec_cap: usize,
) -> i32 {
    if json.is_null() || params_out.is_null() || sec_out.is_null() {
        return -1;
    }
    let input = unsafe { CStr::from_ptr(json) };
    let data = input.to_bytes();

    let key2 = random_key();
    let enc1 = aes_encrypt_b64(data, NONCE);
    let params = aes_encrypt_b64(enc1.as_bytes(), &key2);
    let sec = rsa_encrypt_hex(&key2);

    let params_bytes = params.as_bytes();
    if params_bytes.len() + 1 > params_cap || sec.len() + 1 > sec_cap {
        return -2;
    }
    unsafe {
        std::ptr::copy_nonoverlapping(
            params_bytes.as_ptr(),
            params_out as *mut u8,
            params_bytes.len(),
        );
        *params_out.add(params_bytes.len()) = 0;
        std::ptr::copy_nonoverlapping(sec.as_ptr(), sec_out as *mut u8, sec.len());
        *sec_out.add(sec.len()) = 0;
    }
    0
}

/// 阻塞等待 HTTP 运行时事件（完成或节流后的进度），仅供 Dart 后台 isolate 调用。
///
/// 不经过全局 `MusicCore` 锁；返回的 JSON 字符串必须通过
/// `music_core_free_string` 释放。超时返回空事件列表，不跨越 FFI 边界 panic。
#[no_mangle]
pub extern "C" fn http_wait_events(timeout_ms: u32) -> *mut c_char {
    let result = std::panic::catch_unwind(|| crate::http::wait_events_json(timeout_ms as u64))
        .unwrap_or_else(|_| "{\"completed\":[],\"progress\":[],\"ok\":false}".to_string());
    let normalized = result.replace('\0', "");
    CString::new(normalized)
        .map(CString::into_raw)
        .unwrap_or(std::ptr::null_mut())
}

/// 桌面壳层事件等待在非 Windows 平台不启用：保留符号让三端共享同一套
/// FFI 自检清单，调用方按平台能力决定是否启动后台事件 isolate。
#[cfg(not(windows))]
#[no_mangle]
pub extern "C" fn shell_wait_events(_timeout_ms: u32) -> i32 {
    0
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn encrypt_smoke() {
        let json = br#"{"type":"1"}"#;
        let mut params = vec![0u8; 65536];
        let mut sec = vec![0u8; 512];
        let rc = weapi_encrypt(
            json.as_ptr() as *const c_char,
            params.as_mut_ptr() as *mut c_char,
            params.len(),
            sec.as_mut_ptr() as *mut c_char,
            sec.len(),
        );
        assert_eq!(rc, 0);
        let params_s = unsafe { CStr::from_ptr(params.as_ptr() as *const c_char) };
        let sec_s = unsafe { CStr::from_ptr(sec.as_ptr() as *const c_char) };
        assert!(params_s.to_str().unwrap().len() > 20);
        assert_eq!(sec_s.to_str().unwrap().len(), 256);
    }
}
