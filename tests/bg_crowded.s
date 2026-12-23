; A heap too full for background collection. 200 of the 256 cells stay
; alive, so a collection that ran alongside the program would have almost
; no room to work in, and the cells created meanwhile would survive it.
; After the first collection finds the heap that crowded, the collector
; stops starting background collections: the program runs until the space
; is full and gets a full collection each time.
; param: AW=10
; expect: halt
; expect: r1 fixnum 20100
; expect: gc >= 30
; expect: gc_bg <= 2
; expect: p_full >= 3000
    li   r3, 0
    li   r2, 200
    mov  r14, nil
build:
    beq  r2, r3, churn
    cons r14, r2, r14
    addi r2, r2, -1
    jmp  build
churn:
    li   r2, 2000
cloop:
    beq  r2, r3, sum
    cons r6, r2, nil
    addi r2, r2, -1
    jmp  cloop
sum:
    li   r1, 0
    mov  r7, r14
sloop:
    btag r7, nil, done
    car  r8, r7
    add  r1, r1, r8
    cdr  r7, r7
    jmp  sloop
done:
    halt
