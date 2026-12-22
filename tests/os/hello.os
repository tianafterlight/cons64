; Two programs under the kernel. Each prints one thing and ends with a
; value. The first needs more than one time slice, so the timer interrupts
; it and the second finishes first.
; expect-value: ((2 (3 2 1)) (1 55))
; expect-out: (3 2 1)
; expect-out: 55
;;; program
(defun fib (n) (if (< n 2) n (+ (fib (- n 1)) (fib (- n 2)))))
(write (fib 10))
;;; program
(defun rev (l acc) (if (null l) acc (rev (cdr l) (cons (car l) acc))))
(write (rev '(1 2 3) nil))
