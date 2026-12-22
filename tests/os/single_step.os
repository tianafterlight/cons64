; The shortest possible time slice: the timer interrupts after every single
; instruction, so each program is stopped and resumed at every point in its
; code.
; quantum: 1
; expect-value: ((2 (c b a)) (1 21))
;;; program
(defun fib (n) (if (< n 2) n (+ (fib (- n 1)) (fib (- n 2)))))
(fib 8)
;;; program
(defun rev (l acc) (if (null l) acc (rev (cdr l) (cons (car l) acc))))
(rev '(a b c) nil)
