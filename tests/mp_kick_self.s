; KICK is for the others. The processor that kicks is not interrupted
; itself: its program runs on and comes back by its own SVC, not by an
; interrupt before its first instruction.
; param: NCPU=2
; expect: halt
; expect: r1 fixnum 8         the cause is SVC
; expect: r2 fixnum 7         and the program ran first
; expect: kentries == 1
    jmp  boot                  ; 0: reset
    jmp  vector                ; 1: the normal world enters the secure world here
boot:
    li   r1, user
    mts  seclimit, r1
    lcode r1, user
    mts  epc, r1
    mts  kick, r0
    eret
vector:
    mfs  r1, cause
    getu r2, r2
    halt
user:
    li   r2, 7
    svc
