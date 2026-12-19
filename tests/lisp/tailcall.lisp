; A function that calls itself in tail position runs as a loop: 20000
; iterations in a heap with room for 16 cells, and no collection is needed.
; param: AW=6
; expect-value: 40000
; expect: gc == 0
(defun count-up (i acc)
  (if (= i 0)
      acc
      (count-up (- i 1) (+ acc 2))))

(count-up 20000 0)
