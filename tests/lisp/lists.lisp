; List building, recursion over lists, and passing functions with funcall.
; expect-value: (50 5050 (5 4 3 2 1) (a b c) (1 4 9 16 25))
(defun iota-acc (n acc)
  (if (= n 0) acc (iota-acc (- n 1) (cons n acc))))
(defun iota (n) (iota-acc n nil))                 ; (1 2 ... n)

(defun rev (l acc)
  (if (null l) acc (rev (cdr l) (cons (car l) acc))))

(defun app (a b)
  (if (null a) b (cons (car a) (app (cdr a) b))))

(defun len (l)
  (if (null l) 0 (+ 1 (len (cdr l)))))

(defun sum (l acc)
  (if (null l) acc (sum (cdr l) (+ acc (car l)))))

(defun map1 (f l)
  (if (null l) nil (cons (funcall f (car l)) (map1 f (cdr l)))))

(defun square (x) (* x x))

(list (len (iota 50))
      (sum (iota 100) 0)
      (rev (iota 5) nil)
      (app '(a b) '(c))
      (map1 #'square (iota 5)))
