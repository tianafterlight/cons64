; Recursion that is not in tail position needs stack, and the stack is heap.
; Running out is an out-of-memory trap, not silent corruption.
; param: AW=8
; expect: trap oom
(defun sum-to (n)
  (if (= n 0) 0 (+ n (sum-to (- n 1)))))

(sum-to 1000)
