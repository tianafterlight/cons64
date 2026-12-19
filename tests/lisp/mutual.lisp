; Tail calls between two functions: the stack does not grow, so 500 levels of
; mutual recursion fit in a heap with room for 16 cells.
; param: AW=6
; expect-value: (t nil nil)
; expect: gc >= 10
(defun my-even (n) (if (= n 0) t (my-odd (- n 1))))
(defun my-odd (n) (if (= n 0) nil (my-even (- n 1))))

(list (my-even 500) (my-odd 500) (my-even 7))
