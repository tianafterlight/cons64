; The same, but process 2 does not ask: it tries to open the box itself.
; The hardware stops it, the kernel ends it, and process 1 is unaffected.
; expect-value: ((1 (opened 42)) (2 killed 5))
;;; program
(let ((box (seal 42)))
  (send 2 box)
  (list 'opened (unseal box)))
;;; program
(defun next () (let ((m (recv))) (if (null m) (progn (yield) (next)) m)))
(car (next))
