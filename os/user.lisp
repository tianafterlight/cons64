; What every program under the kernel can call. tools/osbuild.py puts this
; in front of each program.

(defun exit (v) (syscall 0 v nil))       ; end now with value v
(defun yield () (syscall 1 nil nil))     ; let the other processes run
(defun write (v) (syscall 2 v nil))      ; print v on the console
(defun getpid () (syscall 3 nil nil))    ; this process's number
(defun send (to v) (syscall 4 to v))     ; t if process `to` exists
(defun recv () (syscall 5 nil nil))      ; the next message, or nil
(defun seal (v) (syscall 6 v nil))       ; a box only this process can open
(defun unseal (box) (syscall 7 box nil)) ; what is in it, or nil if not yours
