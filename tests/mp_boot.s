; Two processors. The first starts at reset. The second waits until the
; first writes an address to BOOT, and starts there. They share the heap and
; the KSTATE register, which is how the second one's answer gets back.
; param: NCPU=2
; expect: halt
; expect: r1 fixnum 3633850   5050 from processor 0, 3628800 from processor 1
; expect: r2 fixnum 12        processor 1 saw CPU = 1 and NCPU = 2
    cons r1, r0, r0            ; a cell for the answer; NIL means not yet
    cons r1, r0, r1            ; and one for what processor 1 saw
    mts  kstate, r1
    lcode r2, worker
    mts  boot, r2
    li   r3, 0                 ; meanwhile: 1 + 2 + ... + 100
    li   r4, 100
    li   r5, 0
sum:
    add  r3, r3, r4
    addi r4, r4, -1
    bne  r4, r5, sum
wait:
    mfs  r1, kstate
    cdr  r7, r1
    car  r6, r7
    btag r6, nil, wait         ; until processor 1 has stored a number
    car  r2, r1
    add  r1, r3, r6
    mfs  r8, cpu               ; this one is processor 0
    bne  r8, r5, bad
    halt
bad:
    li   r1, -1
    halt
worker:
    li   r3, 1                 ; 10!
    li   r4, 10
    li   r5, 0
fact:
    mul  r3, r3, r4
    addi r4, r4, -1
    bne  r4, r5, fact
    mfs  r6, cpu
    li   r7, 10
    mul  r6, r6, r7
    mfs  r7, ncpu
    add  r6, r6, r7            ; CPU * 10 + NCPU
    mfs  r1, kstate
    setcar r1, r6
    cdr  r1, r1
    setcar r1, r3
spin:
    jmp  spin
