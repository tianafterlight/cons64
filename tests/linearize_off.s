; Build two lists with their cells interleaved in memory, then collect.
; Same program with cdr-chasing off (plain Cheney order): the lists stay
; interleaved, so no cell is followed by its successor.
; param: LINEARIZE=0
; expect: halt
; expect: gc == 1
; expect: r1_cells == 20
; expect: r1_adj == 0
; expect: r2_cells == 20
; expect: r2_adj == 0
    li   r3, 20
    li   r4, 0
loop:
    beq  r3, r4, done
    cons r1, r3, r1
    cons r2, r3, r2
    addi r3, r3, -1
    jmp  loop
done:
    gc
    halt
