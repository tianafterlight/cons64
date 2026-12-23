; A GC instruction while a background collection is running. It waits for
; that one to end and then does a full collection of its own, which stops
; the processor and lays the list out in order: 100 cells, each followed in
; memory by the next.
; param: AW=10
; expect: halt
; expect: gc_bg >= 1
; expect: gc >= 2
; expect: p_wall >= 1     it did wait for the background collection
; expect: r1_cells == 100
; expect: r1_adj == 99
    li   r3, 0
    li   r2, 100
build:
    beq  r2, r3, churn
    cons r1, r2, r1
    cons r6, r2, nil        ; garbage between the cells of the list
    addi r2, r2, -1
    jmp  build
churn:
    li   r2, 100
cloop:
    beq  r2, r3, collect
    cons r6, r2, nil
    addi r2, r2, -1
    jmp  cloop
collect:
    gc
    halt
