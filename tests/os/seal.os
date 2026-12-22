; Sealed boxes: the kernel's secure memory as a service. Process 1 seals a
; secret and sends the box to process 2. Process 2 holds a real pointer to
; the cell the secret is in, and the kernel will not open it for anyone but
; the owner. Process 1 opens its own box.
; expect-value: ((1 (opened 42)) (2 (t nil)))
;;; program
(let ((box (seal 42)))
  (send 2 box)
  (list 'opened (unseal box)))
;;; program
(defun next () (let ((m (recv))) (if (null m) (progn (yield) (next)) m)))
(let ((box (next)))
  (list (securep box) (unseal box)))
