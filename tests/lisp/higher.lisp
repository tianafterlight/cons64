; Functions as arguments.
; expect-value: (11 10 42)
(defun compose2 (f g x) (funcall f (funcall g x)))
(defun inc (x) (+ x 1))
(defun dbl (x) (* x 2))
(defun add (a b) (+ a b))
(defun fold (f acc l)
  (if (null l) acc (fold f (funcall f acc (car l)) (cdr l))))

(list (compose2 #'inc #'dbl 5)
      (fold #'add 0 '(1 2 3 4))
      (funcall #'dbl 21))
