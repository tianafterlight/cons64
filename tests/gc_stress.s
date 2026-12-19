; Keep a 10-element list alive while allocating 1000 garbage cells with
; room for only 16 cells. The list must survive every collection intact.
; param: AW=6
; expect: halt
; expect: r1 fixnum 55
; expect: gc >= 30
    li   r2, 10
    li   r3, 0
    mov  r4, nil
build:
    beq  r2, r3, churn
    cons r4, r2, r4
    addi r2, r2, -1
    jmp  build
churn:
    li   r2, 1000
cloop:
    beq  r2, r3, sum
    cons r6, r2, nil    ; each new cell makes the previous one garbage
    addi r2, r2, -1
    jmp  cloop
sum:
    li   r1, 0
sloop:
    btag r4, nil, done
    car  r5, r4
    add  r1, r1, r5
    cdr  r4, r4
    jmp  sloop
done:
    halt
