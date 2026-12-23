; Messages between two programs that are running at the same time on two
; processors. They pass a number back and forth, adding one each time. The
; receiver is usually running, not waiting, when its message arrives.
; param: NCPU=2
; quantum: 40
; expect-value: ((1 39) (2 39))
;;; program
(defun next () (let ((m (recv))) (if (null m) (progn (yield) (next)) m)))
(let ((n 0))
  (dotimes (i 20) (send 2 (+ n 1)) (setq n (next)))
  (- n 1))
;;; program
(defun next () (let ((m (recv))) (if (null m) (progn (yield) (next)) m)))
(let ((n 0))
  (dotimes (i 20) (setq n (next)) (send 1 (+ n 1)))
  n)
