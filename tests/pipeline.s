; Exercise adjacent register writes, load-to-branch use, and branch flushing.
; The original serial core takes 33 cycles for this program.
; expect: halt
; expect: r1 fixnum 70
; expect: r2 fixnum 16
; expect: instrs == 14
; expect: cycles <= 20
    li   r1, 2
    addi r1, r1, 3
    add  r2, r1, r1
    addi r2, r2, 6
    add  r1, r2, r1
    sub  r4, r1, r2
    mul  r1, r4, r2
    addi r1, r1, -10
    cons r3, r1, nil
    car  r4, r3
    bne  r4, r1, bad
    addi r2, r2, 1
    bne  r4, r2, good
    li   r2, -1
bad:
    car  r1, r1
good:
    addi r2, r2, -1
    halt
