; A circular list and a shared cell must keep their shape across a collection.
; expect: halt
; expect: gc == 1
; expect: r1 fixnum 12
; expect: r2 fixnum 1
    li   r3, 3
    cons r1, r3, nil
    mov  r5, r1         ; remember the last cell
    li   r3, 2
    cons r1, r3, r1
    li   r3, 1
    cons r1, r3, r1     ; r1 = (1 2 3)
    setcdr r5, r1       ; close the loop: 1 2 3 1 2 3 ...
    mov  r8, r1         ; second reference to the same cell
    gc
    li   r2, 0
    bne  r8, r1, walk   ; both references must still be EQ
    li   r2, 1
walk:
    li   r9, 6          ; sum six elements: (1+2+3)*2 = 12
    li   r4, 0
    mov  r6, r1
    li   r1, 0
wloop:
    beq  r9, r4, done
    car  r7, r6
    add  r1, r1, r7
    cdr  r6, r6
    addi r9, r9, -1
    jmp  wloop
done:
    halt
