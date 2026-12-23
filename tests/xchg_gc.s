; XCHG while the collector is at work. One cell holds a list. The loop swaps
; a new list into it sixty times and adds up the one that comes out, in a
; heap of 64 cells, so collections run throughout. What XCHG loads is a
; pointer like any other: if it still points into the old half of the heap
; it has to go through the read barrier before it reaches a register.
; param: AW=8
; expect: halt
; expect: r1 fixnum 5310      3 + 6 + ... + 177: every list but the last
; expect: gc >= 3
    cons r10, r0, r0           ; the cell
    li   r5, 0
    li   r6, 60
    li   r9, 0
loop:
    addi r2, r5, 2
    cons r1, r2, r0
    addi r2, r5, 1
    cons r1, r2, r1
    cons r1, r5, r1            ; (i i+1 i+2)
    xchg r1, r10               ; in it goes, out comes the one before
    btag r1, nil, next
    car  r2, r1
    cdr  r1, r1
    car  r3, r1
    cdr  r1, r1
    car  r4, r1
    add  r9, r9, r2
    add  r9, r9, r3
    add  r9, r9, r4
next:
    addi r5, r5, 1
    bne  r5, r6, loop
    mov  r1, r9
    halt
