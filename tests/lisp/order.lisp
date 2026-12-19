; Operands are evaluated left to right, so a variable read before a setq in
; a later operand must see the old value.
; expect-value: (1 2 2 3 10 (7 . 8))
(defun order (x)
  (list x
        (setq x (+ x 1))
        x
        (+ x (progn (setq x 10) 1))
        x
        (pair x (setq x 8))))

(defun pair (a b) (cons (- a 3) b))

(order 1)
