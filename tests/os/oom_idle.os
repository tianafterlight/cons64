; The harder case. Program 1 takes most of the heap and then just sits on
; it, so it never asks for memory again. Program 2 is small but allocates
; all the time, so it is always the one that finds the heap full. The kernel
; still ends program 1: it measures them both, and program 1 is the heavy
; one. Program 2 carries on from the very cons that failed.
; param: AW=11
; reserve: 160
; quantum: 150
; expect-value: ((1 killed 2) (2 820))
; expect: gc >= 3
;;; program
(defun count (n acc) (if (= n 0) acc (count (- n 1) (cons n acc))))
(let ((l (count 330 nil))) (while t (car l)))
;;; program
(defun count (n) (if (= n 0) nil (cons n (count (- n 1)))))
(defun sum (l) (if (null l) 0 (+ (car l) (sum (cdr l)))))
(let ((s 0)) (dotimes (i 60) (setq s (sum (count 40)))) s)
