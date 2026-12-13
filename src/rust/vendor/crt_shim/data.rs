//! CRT 桩：数据符号与 atexit 桩。
//! - `_fltused`：MSVC 浮点标记，LLVM 引用的空数据符号。
//! - `_tls_index`：TLS 目录索引槽，由加载器写入；链接器按符号名挂 TLS 目录。
//! - `??_7type_info@@6B@`：MSVC type_info 虚表，std panic_unwind RTTI 仅取其地址。
//! - `atexit`：返回 0 的空注册（Rust 运行时清理不受影响；stdout 为行缓冲）。
//! - `_tls_used/_tls_start/_tls_end`：MSVC CRT 约定的 TLS 目录模板；缺失时 PE 无 TLS 目录，
//!   加载器不分配线程本地存储，std 的 #[thread_local]（panic 计数等）读到野值。
//!   三者必须与 `_tls_index` 同处一个 obj（归档成员按需拉取，独立成员不会被带入链接）。
use std::arch::global_asm;

global_asm!(
    r#"
    .intel_syntax noprefix

    .section .tls, "w"
    .globl _tls_start
_tls_start:
    .byte   0

    .section .tls$ZZZ, "w"
    .globl _tls_end
_tls_end:
    .byte   0

    .section .rdata$T, "dr"
    .globl _tls_used
_tls_used:
    .quad   _tls_start
    .quad   _tls_end
    .quad   _tls_index
    .quad   0
    .long   0
    .long   0
"#
);

#[export_name = "_fltused"]
pub static FLTUSED: i32 = 0;

// 必须可写：加载器会把 TLS 槽位号写入这里（不可变 static 会被放进只读 .rdata，加载时 AV）。
#[export_name = "_tls_index"]
pub static mut TLS_INDEX: u32 = 0;

#[export_name = "??_7type_info@@6B@"]
pub static TYPE_INFO_VTABLE: [usize; 4] = [0, 0, 0, 0];

#[export_name = "atexit"]
pub extern "C" fn atexit_stub(_func: usize) -> i32 {
    0
}
