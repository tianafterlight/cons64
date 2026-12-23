; Four processors add to one counter, 300 times each. Reading the counter,
; adding one and writing it back is three instructions, so without a lock
; additions would be lost. The lock is a cell: XCHG puts a 1 in it and gets
; back what was there, and only one processor at a time can get back NIL.
; param: NCPU=4
; expect: halt
; expect: r1 fixnum 1200      nothing lost
; expect: r2 fixnum 4         all four finished
    li   r1, 0
    cons r2, r1, r0            ; (0): how many processors have finished
    cons r2, r1, r2            ; (0 0): the counter
    cons r2, r0, r2            ; (nil 0 0): the lock, free
    mts  kstate, r2
    lcode r3, work
    mts  boot, r3
work:                          ; every processor runs this
    mfs  r10, kstate           ; the lock's cell
    cdr  r11, r10              ; the counter's
    cdr  r12, r11              ; the finished count's
    li   r4, 300
    li   r5, 0
loop:
take:
    li   r6, 1
    xchg r6, r10
    bntag r6, nil, take        ; another processor has it
    car  r7, r11
    addi r7, r7, 1
    setcar r11, r7
    setcar r10, r0             ; release
    addi r4, r4, -1
    bne  r4, r5, loop
take2:
    li   r6, 1
    xchg r6, r10
    bntag r6, nil, take2
    car  r7, r12
    addi r7, r7, 1
    setcar r12, r7
    setcar r10, r0
    mfs  r8, cpu
    bne  r8, r5, park
    mfs  r9, ncpu
wait:
    car  r2, r12
    bne  r2, r9, wait
    car  r1, r11
    halt
park:
    jmp  park
