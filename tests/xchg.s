; XCHG swaps a register with the car of a cell: the register gets what the
; cell held, and the cell gets what the register held. Pointers travel both
; ways like any other word.
; expect: halt
; expect: r1 fixnum 5         what the cell held
; expect: r2 fixnum 915       then 9, then the list (1 5), read back through the cell
    li   r1, 5
    li   r2, 6
    cons r3, r1, r2            ; (5 . 6)
    li   r4, 9
    xchg r4, r3                ; r4 = 5, the cell is (9 . 6)
    car  r5, r3                ; 9
    cdr  r6, r3                ; 6: the cdr is untouched
    li   r7, 1
    cons r8, r4, r0
    cons r8, r7, r8            ; (1 5)
    xchg r8, r3                ; r8 = 9, the cell holds the list
    car  r9, r3
    car  r10, r9               ; 1
    cdr  r9, r9
    car  r11, r9               ; 5
    li   r12, 100
    mul  r2, r8, r12           ; 900
    add  r2, r2, r10
    add  r2, r2, r10
    add  r2, r2, r10
    add  r2, r2, r10
    add  r2, r2, r10           ; + 5 * 1
    add  r2, r2, r11           ; + 5
    add  r2, r2, r11           ; + 5  -> 915
    mov  r1, r4
    bne  r5, r8, bad           ; both are 9
    li   r12, 6
    bne  r6, r12, bad
    halt
bad:
    li   r1, -1
    halt
