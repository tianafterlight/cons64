; Sum the integers 1..10 with a loop.
; expect: halt
; expect: r1 fixnum 55
    li   r1, 0          ; accumulator
    li   r2, 10         ; counter
    li   r3, 0
loop:
    beq  r2, r3, done
    add  r1, r1, r2
    addi r2, r2, -1
    jmp  loop
done:
    halt
