; Two programs that grow without end, on three processors, next to one
; that only counts. Both run out of memory, possibly at the same moment on
; different processors; both are ended, one after the other, and the third
; finishes.
; param: NCPU=3
; param: AW=10
; reserve: 200
; quantum: 120
; expect-value: ((1 killed 2) (2 killed 2) (3 3123750))
; expect: gc >= 4
;;; program
(let ((l nil)) (while t (setq l (cons l l))))
;;; program
(let ((l nil)) (while t (setq l (cons 1 l))))
;;; program
(let ((s 0)) (dotimes (i 2500) (setq s (+ s i))) s)
