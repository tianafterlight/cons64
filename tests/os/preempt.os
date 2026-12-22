; Time slicing. Neither program ever gives up the processor; the timer takes
; it away every 60 instructions, so their output is interleaved.
; quantum: 60
; expect-value: ((1 a) (2 b))
; expect: kentries >= 20
;;; program
(defun spin (n) (if (= n 0) nil (spin (- n 1))))
(dotimes (i 4) (spin 40) (write (+ 100 i)))
'a
;;; program
(defun spin (n) (if (= n 0) nil (spin (- n 1))))
(dotimes (i 4) (spin 40) (write (+ 200 i)))
'b
