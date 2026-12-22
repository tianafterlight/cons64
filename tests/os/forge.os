; A program cannot make a box. It builds an ordinary cell that looks like
; one, claiming to belong to process 1, and asks the kernel to open it. The
; kernel can tell the difference, because only it can make a secure cell.
; Nonsense arguments to other calls get nil, and a call that does not exist
; ends the program.
; expect-value: ((1 (nil nil nil nil nil)) (2 killed 3))
;;; program
(list (unseal (cons 1 'forged))
      (unseal 7)
      (unseal nil)
      (send 99 'hello)
      (send '(1) 'hello))
;;; program
(syscall 'no-such-call 1 2)
