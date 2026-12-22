; The secure world cannot run normal-world code either, so the kernel cannot
; be talked into jumping to a program's code with its own privileges.
; expect: trap prot
    jmp  boot                  ; 0: reset
    jmp  vector                ; 1: the normal world enters the secure world here

boot:
    li   r1, user
    mts  seclimit, r1
    jmp  user                  ; without eret
vector:
    halt
user:
    li   r1, 1
    halt
