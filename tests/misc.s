; CAR of NIL is NIL; symbols with the same id are EQ; type-test branches.
; expect: halt
; expect: r1 fixnum 3
    li   r1, 0
    car  r3, nil
    bntag r3, nil, end
    addi r1, r1, 1
    lsym r4, 7
    lsym r5, 7
    bne  r4, r5, end
    addi r1, r1, 1
    cons r6, r4, nil
    bntag r6, cons, end
    addi r1, r1, 1
end:
    halt
