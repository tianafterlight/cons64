; Insertion sort.
; expect-value: (3 4 5 7 9 9 15 26 31 58)
(defun insert (x l)
  (cond ((null l) (list x))
        ((<= x (car l)) (cons x l))
        (t (cons (car l) (insert x (cdr l))))))

(defun isort (l acc)
  (if (null l) acc (isort (cdr l) (insert (car l) acc))))

(isort '(31 4 15 9 26 5 3 58 9 7) nil)
