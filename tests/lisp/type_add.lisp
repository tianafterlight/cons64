; Adding a symbol to a number is caught by the hardware.
; expect: trap type
(defun add1 (x) (+ x 1))
(add1 'banana)
