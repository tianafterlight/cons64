; Five programs, a small heap and a short time slice: every program is
; interrupted hundreds of times, often with a collection in between, and
; each still gets its own right answer.
; param: AW=11
; quantum: 17
; reserve: 128
; expect-value: ((5 120) (3 (1 2 3 4 5 6 7 8)) (2 55) (4 (5 4 3 2 1)) (1 233))
; expect: gc >= 5
;;; program
(defun fib (n) (if (< n 2) n (+ (fib (- n 1)) (fib (- n 2)))))
(fib 13)
;;; program
(defun count (n) (if (= n 0) nil (cons n (count (- n 1)))))
(defun sum (l) (if (null l) 0 (+ (car l) (sum (cdr l)))))
(let ((s 0)) (dotimes (i 8) (setq s (sum (count 10)))) s)
;;; program
(defun insert (x l)
  (cond ((null l) (list x))
        ((< x (car l)) (cons x l))
        (t (cons (car l) (insert x (cdr l))))))
(defun isort (l) (if (null l) nil (insert (car l) (isort (cdr l)))))
(isort '(5 3 8 1 7 2 6 4))
;;; program
(defun rev (l acc) (if (null l) acc (rev (cdr l) (cons (car l) acc))))
(let ((l '(1 2 3 4 5))) (dotimes (i 40) (setq l (rev (rev l nil) nil))) (rev l nil))
;;; program
(defun fact (n) (if (= n 0) 1 (* n (fact (- n 1)))))
(fact 5)
