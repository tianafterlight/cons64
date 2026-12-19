; Constants wider than an instruction's 18-bit immediate field.
; expect-value: (124456789007 -5000000000 2000000 9999800001)
(list 124456789007
      -5000000000
      (+ 1000000 1000000)
      (* 99999 99999))
