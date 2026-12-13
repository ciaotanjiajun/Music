//! CRT 桩：EXE 入口 mainCRTStartup —— 直接调用 Rust 生成的 main，随后 ExitProcess。
//! 仅用于构建脚本等控制台 EXE 的链接。
use std::arch::global_asm;

global_asm!(
    r#"
    .intel_syntax noprefix
    .text

    .globl mainCRTStartup
mainCRTStartup:
    sub     rsp, 0x28
    xor     ecx, ecx
    xor     edx, edx
    call    main
    mov     ecx, eax
    call    ExitProcess
    int3
"#
);
