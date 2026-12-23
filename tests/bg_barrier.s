; The read barrier. Two 80-cell lists are alive when a background collection
; starts. The collector goes after the list in the highest register first,
; so the program, which walks the other list straight away, keeps loading
; pointers to cells that have not been moved yet. Each of those has to come
; back redirected. r1 is the sum of both lists.
; param: AW=10
; expect: halt
; expect: r1 fixnum 6480
; expect: gc_bg >= 1
; expect: barriers >= 5
; expect: p_full == 0     the processor was never stopped for a whole collection
    li   r3, 0
    li   r2, 80
    mov  r4, nil
    mov  r14, nil
build:
    beq  r2, r3, churn
    cons r4, r2, r4
    cons r14, r2, r14
    addi r2, r2, -1
    jmp  build
churn:                      ; 160 cells are in use; 40 more start a collection
    li   r2, 40
cloop:
    beq  r2, r3, walk
    cons r6, r2, nil
    addi r2, r2, -1
    jmp  cloop
walk:
    li   r1, 0
    mov  r7, r4
w1:
    btag r7, nil, w1done
    car  r8, r7
    add  r1, r1, r8
    cdr  r7, r7
    jmp  w1
w1done:
    mov  r7, r14
w2:
    btag r7, nil, done
    car  r8, r7
    add  r1, r1, r8
    cdr  r7, r7
    jmp  w2
done:
    halt
