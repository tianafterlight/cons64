; The kernel keeps part of the heap back from the normal world. A program
; that fills the heap gets an out-of-memory fault while that part is still
; free, so the kernel has room to deal with it.
; param: AW=7
; expect: halt
; expect: r1 fixnum 2         the program's fault: out of memory
; expect: r2 fixnum 4         the kernel then allocated four cells of its own
    jmp  boot                  ; 0: reset
    jmp  vector                ; 1: the normal world enters the secure world here

boot:
    li   r1, user
    mts  seclimit, r1
    lcode r1, user
    mts  epc, r1
    li   r1, 16
    mts  reserve, r1           ; 16 of the 64 words in a space
    eret
vector:
    mfs  r5, cause
    scons r6, r5, r0
    scons r6, r5, r6
    scons r6, r5, r6
    scons r6, r5, r6
    li   r2, 0
count:
    btag r6, nil, done
    addi r2, r2, 1
    cdr  r6, r6
    jmp  count
done:
    mov  r1, r5
    halt
user:
grow:
    cons r1, r1, r1            ; a list that only grows
    jmp  grow
