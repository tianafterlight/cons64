; expect-value: 3628800
(defun fact (n)
  (if (< n 1)
      1
      (* n (fact (- n 1)))))

(fact 10)
