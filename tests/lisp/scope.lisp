; let binds in parallel, let* in sequence, and inner names shadow outer ones.
; expect-value: (2 1 12 24)
(let ((x 1) (y 2))
  (let ((x y) (y x))
    (let* ((a (+ x 10))
           (b (* a 2)))
      (list x y a b))))
