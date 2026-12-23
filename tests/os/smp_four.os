; Four processors, four programs: each program gets a processor to itself
; and they run side by side. On one processor this takes about 700,000
; cycles; the limit below can only be met by running them at the same time.
; param: NCPU=4
; quantum: 2000
; expect-value: ((1 72006000) (2 50005000) (3 32004000) (4 18003000))
; expect: cycles <= 300000
;;; program
(defun count (n acc) (if (eq n 0) acc (count (- n 1) (+ acc n))))
(count 12000 0)
;;; program
(defun count (n acc) (if (eq n 0) acc (count (- n 1) (+ acc n))))
(count 10000 0)
;;; program
(defun count (n acc) (if (eq n 0) acc (count (- n 1) (+ acc n))))
(count 8000 0)
;;; program
(defun count (n acc) (if (eq n 0) acc (count (- n 1) (+ acc n))))
(count 6000 0)
