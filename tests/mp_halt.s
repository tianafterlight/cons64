; HALT on any processor stops the machine. Processor 0 would loop for ever.
; The machine's result is what the processor that stopped it has in r1.
; param: NCPU=2
; expect: halt
; expect: r1 fixnum 7
    li   r1, 3
    lcode r2, other
    mts  boot, r2
loop:
    jmp  loop
other:
    li   r3, 50
    li   r4, 0
count:
    addi r3, r3, -1
    bne  r3, r4, count
    li   r1, 7
    halt
