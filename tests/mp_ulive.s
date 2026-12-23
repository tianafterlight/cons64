; With several processors the collector's count is still about one program:
; the one in the normal-world registers of the processor that asked for the
; collection. Each of two processors holds a list there, 5 cells on
; processor 0 and 9 on processor 1. Processor 1 collects and reads the
; count: 9, not 5 and not 14.
; param: NCPU=2
; expect: halt
; expect: r1 fixnum 9
    li   r2, 5
    li   r3, 0
mine:
    cons r5, r2, r5
    addi r2, r2, -1
    bne  r2, r3, mine
    setu r1, r5                ; processor 0's program holds 5 cells
    mov  r5, r0
    lcode r4, other
    mts  boot, r4
spin:
    jmp  spin
other:
    li   r2, 9
    li   r3, 0
yours:
    cons r5, r2, r5
    addi r2, r2, -1
    bne  r2, r3, yours
    setu r1, r5                ; processor 1's program holds 9
    mov  r5, r0
    gc
    mfs  r1, ulive
    halt
