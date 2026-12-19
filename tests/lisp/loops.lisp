; setq, while and dotimes.
; expect-value: (285 21)
(defun gcd-sub (a b)
  (while (not (= a b))
    (if (> a b)
        (setq a (- a b))
        (setq b (- b a))))
  a)

(let ((total 0))
  (dotimes (i 10)
    (setq total (+ total (* i i))))
  (list total (gcd-sub 1071 462)))
