; A list that is reversed in place and has every element changed 41 times,
; in a heap of 128 cells, so collections run throughout and the list is
; being moved while RPLACA and RPLACD work on it.
; param: AW=9
; expect-value: (71 1695)
; expect: gc >= 5
(defun range (n acc) (if (= n 0) acc (range (- n 1) (cons n acc))))
(defun nrev (l acc)
  (if (null l) acc
      (let ((next (cdr l))) (rplacd l acc) (nrev next l))))
(defun bump (l)
  (if (null l) nil (progn (rplaca l (+ 1 (car l))) (bump (cdr l)))))
(defun sum (l acc) (if (null l) acc (sum (cdr l) (+ acc (car l)))))
(defun spin (n l)
  (if (= n 0) l
      (progn (bump l) (range 5 nil) (spin (- n 1) (nrev l nil)))))
(let ((l (spin 41 (range 30 nil))))
  (list (car l) (sum l 0)))
