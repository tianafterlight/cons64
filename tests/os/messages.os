; Messages. Process 1 sends the numbers 1 to 5 and then 'done to process 2,
; which adds up what it receives. A message can be any value; here one of
; them is a list, and the receiver gets the same cells, not a copy.
; quantum: 50
; expect-value: ((1 t) (2 (15 (7 8 9))))
;;; program
(dotimes (i 5) (send 2 (+ i 1)))
(send 2 '(7 8 9))
(send 2 'done)
;;; program
(defun next () (let ((m (recv))) (if (null m) (progn (yield) (next)) m)))
(let ((sum 0) (kept nil) (m nil))
  (while (not (eq (setq m (next)) 'done))
    (if (numberp m) (setq sum (+ sum m)) (setq kept m)))
  (list sum kept))
