; Doubly recursive, so the stack of saved registers is collected many times.
; param: AW=8
; expect-value: 610
; expect: gc >= 10
(defun fib (n)
  (if (< n 2)
      n
      (+ (fib (- n 1)) (fib (- n 2)))))

(fib 15)
