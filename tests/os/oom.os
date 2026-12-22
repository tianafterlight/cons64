; One program grows a list without end. When no memory is left the kernel
; weighs every process with the collector and ends the heaviest. Here the
; program that asks for the last cell is the hog itself: the other one only
; does arithmetic. It finishes.
; param: AW=11
; reserve: 160
; quantum: 100
; expect-value: ((1 killed 2) (2 499500))
; expect: gc >= 2
;;; program
(let ((l nil)) (while t (setq l (cons l l))))
;;; program
(let ((s 0)) (dotimes (i 1000) (setq s (+ s i))) s)
