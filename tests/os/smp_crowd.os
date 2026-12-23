; Six programs on three processors, with a time slice of seven instructions
; and a small heap. Every program is interrupted hundreds of times and
; carries on wherever a processor is free, usually not the one it was on,
; with collections in between. Each still gets its own right answer.
; param: NCPU=3
; param: AW=11
; quantum: 7
; reserve: 128
; expect-value: ((1 89) (2 55) (3 (1 2 3 4 5 6 7 8)) (4 (5 4 3 2 1)) (5 120) (6 (c b a)))
; expect: gc >= 5
; expect: kentries >= 300
;;; program
(defun fib (n) (if (< n 2) n (+ (fib (- n 1)) (fib (- n 2)))))
(fib 11)
;;; program
(defun fib (n) (if (< n 2) n (+ (fib (- n 1)) (fib (- n 2)))))
(fib 10)
;;; program
(defun iota (n acc) (if (= n 0) acc (iota (- n 1) (cons n acc))))
(iota 8 nil)
;;; program
(defun rev (l acc) (if (null l) acc (rev (cdr l) (cons (car l) acc))))
(rev '(1 2 3 4 5) nil)
;;; program
(defun fact (n) (if (= n 0) 1 (* n (fact (- n 1)))))
(fact 5)
;;; program
(defun rev (l acc) (if (null l) acc (rev (cdr l) (cons (car l) acc))))
(defun spin (n) (if (= n 0) nil (spin (- n 1))))
(let ((l (rev '(a b c) nil))) (spin 300) l)
