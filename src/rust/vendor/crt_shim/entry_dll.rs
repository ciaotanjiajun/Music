//! CRT 桩：DLL 入口桩。Rust cdylib 的初始化由 Dart 侧 FFI 显式调用，不需要进程附加逻辑。
use std::arch::global_asm;

global_asm!(
    r#"
    .intel_syntax noprefix
    .text

    .globl DllMainCRTStartup
    .globl _DllMainCRTStartup
DllMainCRTStartup:
_DllMainCRTStartup:
    mov     eax, 1
    ret

    .globl DllMain
DllMain:
    mov     eax, 1
    ret
"#
);
