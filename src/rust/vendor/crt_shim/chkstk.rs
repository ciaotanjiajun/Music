//! CRT 桩：__chkstk 栈探测（Win64 调用约定：入口 rax=待分配字节数；本函数不修改 rsp/rax，
//! 仅自顶向下逐页触碰 [rsp-rax, rsp) 区域触发栈扩展；调用者自行 `sub rsp, rax`）。
//! 参考 Wine ntdll 的 __chkstk 语义（其为合法空实现），此处补全逐页探测以防跳过 guard page。
use std::arch::global_asm;

global_asm!(
    r#"
    .intel_syntax noprefix
    .text

    .globl __chkstk
__chkstk:
    test    rax, rax
    je      2f
    mov     r11, rsp
    sub     r11, rax
    lea     r10, [rsp - 8]
1:
    test    dword ptr [r10], 0
    cmp     r10, r11
    jbe     3f
    sub     r10, 0x1000
    cmp     r10, r11
    ja      1b
3:
    test    dword ptr [r11], 0
2:
    ret
"#
);
