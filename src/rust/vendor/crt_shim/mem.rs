//! CRT 桩：memcpy 族函数（纯汇编实现，避免 LLVM 把 Rust 实现自识别成 memcpy 调用而递归）。
//! 调用约定均为 Win64：rcx=arg1 rdx=arg2 r8=arg3，返回值 rax。
use std::arch::global_asm;

global_asm!(
    r#"
    .intel_syntax noprefix
    .text

    .globl memcpy
memcpy:
    mov     rax, rcx
    push    rsi
    push    rdi
    mov     rdi, rcx
    mov     rsi, rdx
    mov     rcx, r8
    rep     movsb
    pop     rdi
    pop     rsi
    ret

    .globl memmove
memmove:
    mov     rax, rcx
    push    rsi
    push    rdi
    mov     rdi, rcx
    mov     rsi, rdx
    mov     rcx, r8
    cmp     rsi, rdi
    jae     1f
    lea     rsi, [rsi + rcx - 1]
    lea     rdi, [rdi + rcx - 1]
    std
    rep     movsb
    cld
    jmp     2f
1:
    rep     movsb
2:
    pop     rdi
    pop     rsi
    ret

    .globl memset
memset:
    mov     r9, rcx
    push    rdi
    mov     rdi, rcx
    movzx   eax, dl
    mov     rcx, r8
    rep     stosb
    pop     rdi
    mov     rax, r9
    ret

    .globl memcmp
memcmp:
    xor     eax, eax
    test    r8, r8
    je      2f
1:
    movzx   r10d, byte ptr [rcx]
    movzx   r11d, byte ptr [rdx]
    sub     r10d, r11d
    jne     3f
    inc     rcx
    inc     rdx
    dec     r8
    jne     1b
2:
    ret
3:
    mov     eax, r10d
    ret

    .globl strlen
strlen:
    xor     eax, eax
1:
    cmp     byte ptr [rcx + rax], 0
    je      2f
    inc     rax
    jmp     1b
2:
    ret

    .globl wcslen
wcslen:
    xor     eax, eax
1:
    cmp     word ptr [rcx + rax * 2], 0
    je      2f
    inc     rax
    jmp     1b
2:
    ret
"#
);
