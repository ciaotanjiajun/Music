//! Windows GNU-free MSVC 桩链接环境下补齐单精度数学函数。
//!
//! 本仓库的 Rust 构建用 `vendor/msvc_stub_libs` 替代完整 MSVC CRT，桩库只
//! 导出双精度数学函数；Symphonia 的 float 解码路径会引用 `sinf` / `cosf`
//! 等单精度符号。这里用双精度实现转发，既保持离线可构建，也不改变结果。

#[cfg(windows)]
mod imp {
    #[no_mangle]
    pub static mut __security_cookie: usize = 0x2B99_2DDF_A232;

    #[no_mangle]
    pub extern "C" fn __security_check_cookie(_cookie: usize) {}

    #[no_mangle]
    pub extern "C" fn sinf(x: f32) -> f32 {
        (x as f64).sin() as f32
    }

    #[no_mangle]
    pub extern "C" fn cosf(x: f32) -> f32 {
        (x as f64).cos() as f32
    }

    #[no_mangle]
    pub extern "C" fn expf(x: f32) -> f32 {
        (x as f64).exp() as f32
    }

    #[no_mangle]
    pub extern "C" fn exp2(x: f64) -> f64 {
        (x * std::f64::consts::LN_2).exp()
    }

    #[no_mangle]
    pub extern "C" fn exp2f(x: f32) -> f32 {
        ((x as f64) * std::f64::consts::LN_2).exp() as f32
    }

    #[no_mangle]
    pub extern "C" fn powf(x: f32, y: f32) -> f32 {
        (x as f64).powf(y as f64) as f32
    }

    #[no_mangle]
    pub extern "C" fn floorf(x: f32) -> f32 {
        (x as f64).floor() as f32
    }

    #[no_mangle]
    pub extern "C" fn truncf(x: f32) -> f32 {
        (x as f64).trunc() as f32
    }
}
