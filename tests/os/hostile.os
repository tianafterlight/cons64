; Four hostile programs in assembly and one honest one. Each hostile program
; is ended at its first forbidden instruction; the honest one finishes its
; work.
; quantum: 30
; expect-value: ((1 killed 6) (2 killed 5) (3 killed 5) (4 killed 1) (5 610))
; expect-no-out
;;; program asm
main:
    halt                       ; stop the machine
;;; program asm
main:
    jmp  k_f_dispatch          ; run kernel code directly
;;; program asm
main:
    lcode r1, kernel_exit      ; ... or through a code pointer
    jr   r1
;;; program asm
main:
    li   r1, 1
    add  r1, r1, r0            ; an ordinary type error
;;; program
(defun fib (n) (if (< n 2) n (+ (fib (- n 1)) (fib (- n 2)))))
(fib 15)
