; Three processors read one list while the collector moves it. Processor 0
; builds a list of 40 numbers and shares it. Then all three add it up 30
; times each, making garbage in between so that collections keep starting.
; Two processors often load the same pointer to a cell that has not been
; moved yet; the read barrier has to give both the same new cell. Every sum
; must come out 820.
; param: NCPU=3
; param: AW=9
; expect: halt
; expect: r1 fixnum 90        sums that came out right
; expect: r2 fixnum 0         sums that did not
; expect: gc >= 4
    li   r1, 40
    li   r5, 0
    mov  r3, r0
build:
    cons r3, r1, r3
    addi r1, r1, -1
    bne  r1, r5, build         ; (1 2 ... 40)
    li   r1, 0
    cons r2, r3, r0            ; the list
    cons r2, r1, r2            ; wrong sums
    cons r2, r1, r2            ; right sums
    cons r2, r1, r2            ; finished
    cons r2, r0, r2            ; lock
    mov  r3, r0
    mts  kstate, r2
    lcode r4, work
    mts  boot, r4
work:
    li   r5, 0
    li   r9, 820
    li   r2, 30                ; rounds
round:
    mfs  r10, kstate
    cdr  r11, r10              ; finished
    cdr  r12, r11              ; right
    cdr  r13, r12              ; wrong
    cdr  r7, r13
    car  r7, r7                ; the list
    li   r6, 0
add:
    btag r7, nil, added
    car  r8, r7
    add  r6, r6, r8
    cons r4, r8, r7            ; garbage
    cdr  r7, r7
    jmp  add
added:
    beq  r6, r9, good
    mov  r12, r13              ; count it as wrong instead
good:
take:
    li   r4, 1
    xchg r4, r10
    bntag r4, nil, take
    car  r7, r12
    addi r7, r7, 1
    setcar r12, r7
    setcar r10, r0
    addi r2, r2, -1
    bne  r2, r5, round
    mfs  r10, kstate
    cdr  r11, r10
take2:
    li   r4, 1
    xchg r4, r10
    bntag r4, nil, take2
    car  r7, r11
    addi r7, r7, 1
    setcar r11, r7
    setcar r10, r0
    mfs  r8, cpu
    bne  r8, r5, park
    mfs  r9, ncpu
wait:
    car  r2, r11
    bne  r2, r9, wait
    cdr  r12, r11
    car  r1, r12
    cdr  r13, r12
    car  r2, r13
    halt
park:
    jmp  park
