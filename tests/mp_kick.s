; KICK interrupts the other processors. Processor 1 runs a program in the
; normal world that never asks for anything and has no timer set, so nothing
; else would ever bring it back into the secure world. Processor 0 kicks it;
; it arrives at the vector with the timer's cause, like any interrupt.
; SECLIMIT is shared: processor 0 sets it, and it applies to processor 1.
; param: NCPU=2
; expect: halt
; expect: r1 fixnum 9         the cause processor 1 came in with
; expect: r2 fixnum 1         and which processor it was
; expect: kentries == 1
    jmp  boot                  ; 0: reset
    jmp  vector                ; 1: the normal world enters the secure world here
boot:
    li   r1, user
    mts  seclimit, r1
    cons r1, r0, r0            ; where processor 1 reports
    cons r1, r0, r1            ; and where it says it is running
    mts  kstate, r1
    lcode r2, second
    mts  boot, r2
running:
    car  r3, r1
    btag r3, nil, running      ; wait until processor 1 is in its program
    li   r4, 200
    li   r5, 0
delay:
    addi r4, r4, -1
    bne  r4, r5, delay
    mts  kick, r0
wait:
    mfs  r1, kstate
    cdr  r1, r1
    car  r2, r1
    btag r2, nil, wait
    car  r1, r2
    cdr  r2, r2
    halt
second:
    lcode r1, user
    mts  epc, r1
    mfs  r1, kstate
    li   r2, 1
    setcar r1, r2
    eret
vector:
    mfs  r1, cause
    mfs  r2, cpu
    cons r3, r1, r2
    mfs  r4, kstate
    cdr  r4, r4
    setcar r4, r3
stay:
    jmp  stay
user:
    jmp  user
