; Two processors keep everything they allocate. When the heap is full of
; live cells, a full collection frees nothing and the machine stops: out of
; memory, as with one processor. Either of them may be the one that finds
; out.
; param: NCPU=2
; param: AW=8
; expect: trap oom
; expect: gc >= 1
    lcode r2, start
    mts  boot, r2
start:
    mov  r2, r0
grow:
    cons r3, r1, r3
    jmp  grow
