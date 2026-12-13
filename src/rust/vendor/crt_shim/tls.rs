//! CRT 桩：TLS 目录模板 `_tls_used`（MSVC CRT 约定）。
//! 缺失它时链接器不会输出 PE TLS 目录，加载器不分配线程本地存储、不写 `_tls_index`，
//! std 的 #[thread_local]（panic 计数等）读到野值 → “thread panicked while processing panic”。
//! 布局 = IMAGE_TLS_DIRECTORY64：Start, End, Index*, Callbacks*, SizeOfZeroFill, Characteristics。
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
