//! 本地音频响度分析（EBU R128 / BS.1770）：
//! - 使用 Symphonia 解码 MP3、FLAC、WAV、OGG Vorbis、M4A（AAC/ALAC）；
//! - 按 EBU R128 做 K 加权、400ms 分块 75% 重叠、-70 LUFS 绝对门限与
//!   -10 LU 相对门限计算综合响度；
//! - 以 C ABI JSON 暴露给 Flutter：输入 UTF-8 路径，输出
//!   `{"ok":true,"lufs":...,"peak":...,"duration":...}` 或
//!   `{"ok":false,"error":"unsupported"|...}`。

use std::collections::VecDeque;
use std::ffi::{CStr, CString};
use std::fs::File;
use std::os::raw::c_char;
use std::path::Path;

use symphonia::core::audio::SampleBuffer;
use symphonia::core::codecs::{DecoderOptions, CODEC_TYPE_NULL};
use symphonia::core::errors::Error as SymError;
use symphonia::core::formats::FormatOptions;
use symphonia::core::io::MediaSourceStream;
use symphonia::core::meta::MetadataOptions;
use symphonia::core::probe::Hint;

const SUPPORTED_EXTS: &[&str] = &["mp3", "flac", "wav", "ogg", "oga", "m4a"];

#[derive(Clone, Copy)]
struct Biquad {
    b0: f64,
    b1: f64,
    b2: f64,
    a1: f64,
    a2: f64,
}

#[derive(Clone, Copy, Default)]
struct BiquadState {
    z1: f64,
    z2: f64,
}

impl Biquad {
    fn process(&self, s: &mut BiquadState, x: f64) -> f64 {
        let y = self.b0 * x + s.z1;
        s.z1 = self.b1 * x - self.a1 * y + s.z2;
        s.z2 = self.b2 * x - self.a2 * y;
        y
    }
}

/// BS.1770 K 加权：高架滤波 + 高通，系数按采样率实时推导（48k 时与标准系数一致）。
fn k_weight_filters(fs: f64) -> (Biquad, Biquad) {
    let fs = if fs > 0.0 { fs } else { 48000.0 };
    // Stage 1: high shelf
    let f0 = 1681.974450955533_f64;
    let q = 0.7071752369554196_f64;
    let g = 3.999843853973347_f64;
    let k = (std::f64::consts::PI * f0 / fs).tan();
    let vh = 10_f64.powf(g / 20.0);
    let vb = vh.powf(0.4996667741545416);
    let a0 = 1.0 + k / q + k * k;
    let shelf = Biquad {
        b0: (vh + vb * k / q + k * k) / a0,
        b1: 2.0 * (k * k - vh) / a0,
        b2: (vh - vb * k / q + k * k) / a0,
        a1: 2.0 * (k * k - 1.0) / a0,
        a2: (1.0 - k / q + k * k) / a0,
    };
    // Stage 2: high pass
    let hp_f0 = 38.13547087602444_f64;
    let hp_q = 0.5003270373238773_f64;
    let kh = (std::f64::consts::PI * hp_f0 / fs).tan();
    let ah0 = 1.0 + kh / hp_q + kh * kh;
    let highpass = Biquad {
        b0: 1.0 / ah0,
        b1: -2.0 / ah0,
        b2: 1.0 / ah0,
        a1: 2.0 * (kh * kh - 1.0) / ah0,
        a2: (1.0 - kh / hp_q + kh * kh) / ah0,
    };
    (shelf, highpass)
}

#[derive(Debug, Clone)]
struct LoudnessReport {
    lufs: f64,
    peak: f64,
    duration: f64,
}

fn analyze_file(path: &str) -> Result<LoudnessReport, String> {
    let p = Path::new(path);
    let ext = p
        .extension()
        .and_then(|e| e.to_str())
        .map(|s| s.to_ascii_lowercase())
        .unwrap_or_default();
    if !SUPPORTED_EXTS.contains(&ext.as_str()) {
        return Err("unsupported".into());
    }
    let file = match File::open(p) {
        Ok(f) => f,
        Err(e) => return Err(format!("io_error: {e}")),
    };
    let mss = MediaSourceStream::new(Box::new(file), Default::default());
    let mut hint = Hint::new();
    if !ext.is_empty() {
        hint.with_extension(&ext);
    }
    let probed = match symphonia::default::get_probe().format(
        &hint,
        mss,
        &FormatOptions::default(),
        &MetadataOptions::default(),
    ) {
        Ok(p) => p,
        Err(SymError::Unsupported(_)) => return Err("unsupported".into()),
        Err(e) => return Err(format!("unsupported: {e}")),
    };
    let mut format = probed.format;
    let track = match format
        .tracks()
        .iter()
        .find(|t| t.codec_params.codec != CODEC_TYPE_NULL)
    {
        Some(t) => t,
        None => return Err("unsupported: no audio track".into()),
    };
    let track_id = track.id;
    let mut sample_rate = track.codec_params.sample_rate.unwrap_or(0);
    let mut decoder = match symphonia::default::get_codecs()
        .make(&track.codec_params, &DecoderOptions::default())
    {
        Ok(d) => d,
        Err(SymError::Unsupported(_)) => return Err("unsupported".into()),
        Err(e) => return Err(format!("decode_error: {e}")),
    };
    if sample_rate == 0 {
        sample_rate = 44100;
    }

    let mut filters: Vec<(Biquad, Biquad, BiquadState, BiquadState)> = Vec::new();
    let mut hop_frames: usize = 0;
    let mut frames_in_hop: usize = 0;
    let mut hop_sums: Vec<f64> = Vec::new();
    let mut recent_hops: VecDeque<Vec<f64>> = VecDeque::new();
    let mut block_energies: Vec<f64> = Vec::new();
    let mut total_sums: Vec<f64> = Vec::new();
    let mut total_frames: u64 = 0;
    let mut peak = 0.0_f64;

    loop {
        let packet = match format.next_packet() {
            Ok(p) => p,
            Err(SymError::IoError(e))
                if e.kind() == std::io::ErrorKind::UnexpectedEof =>
            {
                break
            }
            Err(SymError::ResetRequired) => break,
            Err(e) => return Err(format!("decode_error: {e}")),
        };
        if packet.track_id() != track_id {
            continue;
        }
        let decoded = match decoder.decode(&packet) {
            Ok(d) => d,
            Err(SymError::IoError(e))
                if e.kind() == std::io::ErrorKind::UnexpectedEof =>
            {
                break
            }
            Err(SymError::DecodeError(_)) => continue,
            Err(e) => return Err(format!("decode_error: {e}")),
        };
        let spec = *decoded.spec();
        let rate = spec.rate as usize;
        let channels = spec.channels.count();
        if rate == 0 || channels == 0 {
            return Err("decode_error: invalid audio spec".into());
        }
        if channels != filters.len() {
            let fs = rate as f64;
            let (shelf, hp) = k_weight_filters(fs);
            filters = vec![(shelf, hp, BiquadState::default(), BiquadState::default()); channels];
            hop_frames = ((fs * 0.1).round() as usize).max(1);
            hop_sums = vec![0.0; channels];
            total_sums = vec![0.0; channels];
            recent_hops.clear();
            block_energies.clear();
            frames_in_hop = 0;
            total_frames = 0;
            peak = 0.0;
        }
        let mut buf = SampleBuffer::<f32>::new(decoded.capacity() as u64, spec);
        buf.copy_interleaved_ref(decoded);
        let samples = buf.samples();
        let mut frame = 0usize;
        for chunk in samples.chunks(channels) {
            for ch in 0..channels {
                let x = chunk.get(ch).copied().unwrap_or(0.0) as f64;
                let ax = x.abs();
                if ax > peak {
                    peak = ax;
                }
                let (shelf, hp, s1, s2) = &mut filters[ch];
                let y = hp.process(s2, shelf.process(s1, x));
                let sq = y * y;
                hop_sums[ch] += sq;
                total_sums[ch] += sq;
            }
            total_frames += 1;
            frame += 1;
            frames_in_hop += 1;
            if frames_in_hop >= hop_frames {
                recent_hops.push_back(std::mem::take(&mut hop_sums));
                hop_sums = vec![0.0; channels];
                frames_in_hop = 0;
                if recent_hops.len() > 4 {
                    recent_hops.pop_front();
                }
                if recent_hops.len() == 4 {
                    let mut energy = 0.0;
                    for ch in 0..channels {
                        let sum: f64 = recent_hops.iter().map(|h| h[ch]).sum();
                        energy += sum / (4.0 * hop_frames as f64);
                    }
                    if energy > 0.0 && energy.is_finite() {
                        block_energies.push(energy);
                    }
                }
            }
            let _ = frame;
        }
    }

    if total_frames == 0 {
        return Err("decode_error: empty audio".into());
    }
    let fs = sample_rate.max(1) as f64;
    let duration = total_frames as f64 / fs;
    let mut energies = block_energies;
    if energies.is_empty() {
        let mut energy = 0.0;
        for ch in 0..total_sums.len() {
            energy += total_sums[ch] / total_frames as f64;
        }
        energies.push(energy.max(0.0));
    }

    let abs_threshold = 10_f64.powf((-70.0 + 0.691) / 10.0);
    let abs_pass: Vec<f64> = energies
        .iter()
        .copied()
        .filter(|e| *e > abs_threshold && e.is_finite())
        .collect();
    if abs_pass.is_empty() || peak <= 0.0 {
        return Err("no_audible_audio".into());
    }
    let ungated_mean = abs_pass.iter().sum::<f64>() / abs_pass.len() as f64;
    let relative_threshold = ungated_mean * 10_f64.powf(-10.0 / 10.0);
    let gated: Vec<f64> = abs_pass
        .iter()
        .copied()
        .filter(|e| *e > relative_threshold)
        .collect();
    let mean = if gated.is_empty() {
        ungated_mean
    } else {
        gated.iter().sum::<f64>() / gated.len() as f64
    };
    let lufs = -0.691 + 10.0 * mean.log10();
    Ok(LoudnessReport {
        lufs,
        peak,
        duration,
    })
}

fn json_escape(s: &str) -> String {
    let mut out = String::new();
    for c in s.chars() {
        match c {
            '"' => out.push_str("\\\""),
            '\\' => out.push_str("\\\\"),
            '\n' => out.push_str("\\n"),
            '\r' => out.push_str("\\r"),
            '\t' => out.push_str("\\t"),
            c if (c as u32) < 0x20 => out.push_str(&format!("\\u{:04x}", c as u32)),
            c => out.push(c),
        }
    }
    out
}

fn report_json(result: Result<LoudnessReport, String>) -> String {
    match result {
        Ok(r) => format!(
            "{{\"ok\":true,\"lufs\":{:.4},\"peak\":{:.6},\"duration\":{:.3}}}",
            r.lufs, r.peak, r.duration
        ),
        Err(e) => format!(
            "{{\"ok\":false,\"lufs\":null,\"peak\":0,\"duration\":0,\"error\":\"{}\"}}",
            json_escape(&e)
        ),
    }
}

/// C ABI：分析本地音频响度，结果以 UTF-8 JSON 写入 `out`（容量 `out_cap`）。
/// 返回 0 成功写入 JSON（含 ok=false 的分析失败），-1 参数错误，-2 缓冲区不足。
#[no_mangle]
pub extern "C" fn audio_analyze_loudness(
    path: *const c_char,
    out: *mut c_char,
    out_cap: usize,
) -> i32 {
    if path.is_null() || out.is_null() || out_cap == 0 {
        return -1;
    }
    let path_str = match unsafe { CStr::from_ptr(path) }.to_str() {
        Ok(s) => s,
        Err(_) => return -1,
    };
    let json = report_json(analyze_file(path_str));
    let bytes = json.as_bytes();
    if bytes.len() + 1 > out_cap {
        return -2;
    }
    unsafe {
        std::ptr::copy_nonoverlapping(bytes.as_ptr(), out as *mut u8, bytes.len());
        *out.add(bytes.len()) = 0;
    }
    0
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::io::Write;

    fn write_wav_sine(path: &Path, sample_rate: u32, seconds: f64, amp: f64) {
        let frames = (sample_rate as f64 * seconds) as u32;
        let data_len = frames * 2;
        let mut f = File::create(path).unwrap();
        f.write_all(b"RIFF").unwrap();
        f.write_all(&(36 + data_len).to_le_bytes()).unwrap();
        f.write_all(b"WAVEfmt ").unwrap();
        f.write_all(&16u32.to_le_bytes()).unwrap();
        f.write_all(&1u16.to_le_bytes()).unwrap(); // PCM
        f.write_all(&1u16.to_le_bytes()).unwrap(); // mono
        f.write_all(&sample_rate.to_le_bytes()).unwrap();
        f.write_all(&(sample_rate * 2).to_le_bytes()).unwrap();
        f.write_all(&2u16.to_le_bytes()).unwrap();
        f.write_all(&16u16.to_le_bytes()).unwrap();
        f.write_all(b"data").unwrap();
        f.write_all(&data_len.to_le_bytes()).unwrap();
        let freq = 997.0_f64;
        for i in 0..frames {
            let t = i as f64 / sample_rate as f64;
            let v = (2.0 * std::f64::consts::PI * freq * t).sin() * amp;
            let pcm = (v.clamp(-1.0, 1.0) * 32767.0).round() as i16;
            f.write_all(&pcm.to_le_bytes()).unwrap();
        }
    }

    #[test]
    fn sine_loudness_and_peak_are_reasonable() {
        let dir = std::env::temp_dir();
        let path = dir.join(format!(
            "music_rg_test_{}_{}.wav",
            std::process::id(),
            std::time::SystemTime::now()
                .duration_since(std::time::UNIX_EPOCH)
                .unwrap()
                .as_nanos()
        ));
        write_wav_sine(&path, 48000, 2.0, 0.5);
        let r = analyze_file(path.to_str().unwrap()).expect("analyze");
        // 0.5 振幅 997Hz 单声道正弦：RMS -9.03 dBFS，K 加权后约 -9 LUFS。
        assert!((r.peak - 0.5).abs() < 0.005, "peak={}", r.peak);
        assert!((r.lufs + 9.0).abs() < 0.8, "lufs={}", r.lufs);
        assert!((r.duration - 2.0).abs() < 0.02, "duration={}", r.duration);
        let json = report_json(analyze_file(path.to_str().unwrap()));
        assert!(json.contains("\"ok\":true"));
        assert!(json.contains("\"lufs\""));
        let _ = std::fs::remove_file(path);
    }

    #[test]
    fn unsupported_returns_explicit_error_without_panic() {
        let dir = std::env::temp_dir();
        let path = dir.join(format!(
            "music_rg_test_unsupported_{}_{}.txt",
            std::process::id(),
            std::time::SystemTime::now()
                .duration_since(std::time::UNIX_EPOCH)
                .unwrap()
                .as_nanos()
        ));
        std::fs::write(&path, b"not audio").unwrap();
        let e = analyze_file(path.to_str().unwrap()).unwrap_err();
        assert!(e.starts_with("unsupported"), "err={e}");
        let _ = std::fs::remove_file(path);
    }

    #[test]
    fn ffi_json_roundtrip_and_small_buffer() {
        let dir = std::env::temp_dir();
        let path = dir.join(format!(
            "music_rg_test_ffi_{}_{}.wav",
            std::process::id(),
            std::time::SystemTime::now()
                .duration_since(std::time::UNIX_EPOCH)
                .unwrap()
                .as_nanos()
        ));
        write_wav_sine(&path, 48000, 0.6, 0.25);
        let cp = CString::new(path.to_str().unwrap()).unwrap();
        let mut out = vec![0u8; 512];
        let rc = audio_analyze_loudness(
            cp.as_ptr(),
            out.as_mut_ptr() as *mut c_char,
            out.len(),
        );
        assert_eq!(rc, 0);
        let s = unsafe { CStr::from_ptr(out.as_ptr() as *const c_char) }
            .to_str()
            .unwrap()
            .to_string();
        assert!(s.contains("\"ok\":true"), "{s}");
        let mut tiny = vec![0u8; 4];
        let rc2 = audio_analyze_loudness(
            cp.as_ptr(),
            tiny.as_mut_ptr() as *mut c_char,
            tiny.len(),
        );
        assert_eq!(rc2, -2);
        let _ = std::fs::remove_file(path);
    }
}
