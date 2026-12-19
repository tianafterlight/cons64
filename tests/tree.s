; Nested lists: pointers in the car slot, which only the collector's scan
; phase can find. Build ((1 10) (2 20) ... (5 50)), churn garbage in a heap
; with room for 32 cells, then sum every leaf.
; param: AW=7
; expect: halt
; expect: r1 fixnum 165
; expect: gc >= 10
    li   r2, 5
    li   r3, 0
    li   r9, 10
    mov  r4, nil
build:
    beq  r2, r3, churn
    mul  r5, r2, r9
    cons r5, r5, nil
    cons r5, r2, r5     ; r5 = (i 10i)
    cons r4, r5, r4     ; push it onto the outer list
    addi r2, r2, -1
    jmp  build
churn:
    li   r2, 200
cloop:
    beq  r2, r3, sum
    cons r6, r2, nil
    addi r2, r2, -1
    jmp  cloop
sum:
    li   r1, 0
outer:
    btag r4, nil, done
    car  r5, r4
inner:
    btag r5, nil, next
    car  r7, r5
    add  r1, r1, r7
    cdr  r5, r5
    jmp  inner
next:
    cdr  r4, r4
    jmp  outer
done:
    halt
