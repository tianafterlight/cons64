; Negative fixnums: sign extension, subtraction, signed compare.
; expect: halt
; expect: r1 fixnum -2
; expect: r2 fixnum 1
    li   r3, 3
    li   r4, 5
    sub  r1, r3, r4     ; 3 - 5 = -2
    li   r5, -5
    li   r2, 0
    blt  r5, r3, yes    ; -5 < 3
    halt
yes:
    blt  r3, r5, no     ; 3 < -5 must not branch
    li   r2, 1
no:
    halt
