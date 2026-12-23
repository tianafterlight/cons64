; Running out of memory with three processors busy. The one whose program
; asks for the last cell tells the others to stop, waits until they have,
; weighs every program and ends the heaviest. The two honest programs are
; interrupted in the middle of their work, one of them holding a list, and
; finish it afterwards. They are kept small, so that whenever the heap is
; full the runaway program is the heaviest by a wide margin, whatever the
; timing.
; param: NCPU=3
; param: AW=10
; reserve: 200
; quantum: 150
; expect-value: ((1 killed 2) (2 1999000) (3 (210 20)))
; expect: gc >= 2
;;; program
(let ((l nil)) (while t (setq l (cons l l))))
;;; program
(let ((s 0)) (dotimes (i 2000) (setq s (+ s i))) s)
;;; program
(defun iota (n acc) (if (= n 0) acc (iota (- n 1) (cons n acc))))
(defun sum (l acc) (if (null l) acc (sum (cdr l) (+ acc (car l)))))
(defun len (l acc) (if (null l) acc (len (cdr l) (+ acc 1))))
(let ((l (iota 20 nil)) (s 0))
  (dotimes (i 1500) (setq s (+ s 1)))
  (list (sum l 0) (len l 0)))
