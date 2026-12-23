; The cons64 kernel.
;
; This runs in the secure world. Every cell it makes is a secure cell, its
; stack included, so nothing here can be read or changed by a program even
; if the program gets hold of a pointer to it. Programs run in the normal
; world and come back here through SVC, the timer, or a fault.
;
; tools/osbuild.py compiles this with `lispc --kernel` and adds a few
; assembly routines, declared below, that need instructions Lisp does not
; have: saving and restoring a program's registers, and the table of
; programs built into the image.
;
; The machine may have several processors. They all run this kernel, one at
; a time: the entry code takes a lock before anything here runs and gives it
; up on the way out, so nothing below has to think about two processors
; changing the kernel's lists at once. What it does have to think about is
; that a process may be running on another processor right now.

(extern save-context ())        ; -> the running program's registers and where it stopped
(extern restore-context (ctx))  ; put a saved context back, ready to resume
(extern clear-user-regs ())     ; forget the running program's registers
(extern program-table ())       ; -> where each program starts, first to last
(extern quantum ())             ; -> instructions a program runs before the timer stops it
(extern collect ())             ; run the collector now
(extern user-live ())           ; -> cells the program's registers reached at the last collection
(extern cpu ())                 ; -> this processor's number, from 0
(extern current ())             ; -> the process this processor is running, or nil
(extern set-current (p))
(extern ncpu ())                ; -> how many processors there are
(extern start-cpus ())          ; start the other processors; each begins in (dispatch)
(extern kick ())                ; interrupt the other processors
(extern idle ())                ; give up the lock for a moment, then take it again
(extern sleep ())               ; give up the lock until another processor interrupts this one

; ---- kernel state ----
; One secure list, held in the KSTATE register, which the processors share:
; (running ready finished lock stopping).
;   running   one place for each processor: the process it is running, or nil
;   ready     the processes waiting for a processor
;   finished  how each process that is over ended
;   lock      the entry code's; see tools/osbuild.py
;   stopping  t while one processor needs all the others to stop running
;             programs; see "running out of memory"
; A process is the list (id context mailbox).

(defun running () (car (kstate)))
(defun ready () (cadr (kstate)))
(defun finished () (caddr (kstate)))
(defun stopping () (car (cddr (cddr (kstate)))))
(defun set-ready (q) (rplaca (cdr (kstate)) q))
(defun set-finished (f) (rplaca (cddr (kstate)) f))
(defun set-stopping (v) (rplaca (cddr (cddr (kstate))) v))

; Is any processor running a process?
(defun busy (l)
  (cond ((null l) nil)
        ((car l) t)
        (t (busy (cdr l)))))

(defun append1 (l x)
  (if (null l) (list x) (cons (car l) (append1 (cdr l) x))))

(defun reverse-onto (l acc)
  (if (null l) acc (reverse-onto (cdr l) (cons (car l) acc))))

(defun find (id l)
  (cond ((null l) nil)
        ((eq (car (car l)) id) (car l))
        (t (find id (cdr l)))))

(defun without (p l)
  (cond ((null l) nil)
        ((eq (car l) p) (cdr l))
        (t (cons (car l) (without p (cdr l))))))

; Note how a process ended: (id value), or (id killed cause).
(defun record (id value killed)
  (set-finished (cons (if killed (list id 'killed value) (list id value))
                      (finished))))

; ---- scheduling: round robin ----

; Nothing for this processor to run just now. It forgets the registers of
; the program it ran last, so that they keep nothing alive, and sleeps
; outside the kernel until another processor interrupts it. Then it looks
; again. Nothing is lost by sleeping: a process only ever joins the ready
; queue on a processor that takes one from it straight away, except when
; the processors are told to stop, and that ends with an interrupt.
(defun stand-by ()
  (set-current nil)
  (clear-user-regs)
  (sleep)
  (dispatch))

; Run the process at the head of the ready queue. When none is left and no
; processor is running one, the machine stops, and its value is what every
; process ended with, in the order they ended.
(defun dispatch ()
  (let ((q (ready)))
    (cond ((stopping) (stand-by))
          ((null q)
           (set-current nil)
           (if (busy (running))
               (stand-by)
               (halt (reverse-onto (finished) nil))))
          (t (set-current (car q))
             (set-ready (cdr q))
             (restore-context (cadr (car q)))
             (set-timer (quantum))))))

; The running process goes to the back of the queue.
(defun preempt ()
  (let ((p (current)))
    (rplaca (cdr p) (save-context))
    (set-ready (append1 (ready) p))
    (dispatch)))

; The running process is over: it exited with a value, or it was killed for
; a fault. Its registers are dropped before anything is allocated, so that
; when it died for lack of memory, everything it held can be collected.
(defun leave (value killed)
  (let ((id (car (current))))
    (set-current nil)
    (clear-user-regs)
    (record id value killed)
    (dispatch)))

; ---- running out of memory ----
; The heap is shared, so the program that asks for the cell that is not
; there may not be the one that filled it. The hardware collector counts
; the cells it reaches from the normal world's registers, so the kernel can
; weigh any process: put its registers in place, collect, read the count.
; When memory runs out the kernel weighs them all and ends the heaviest.
; If that is not the one that asked, the one that asked goes to the front
; of the queue and asks again.
;
; A process can only be weighed on the processor doing the weighing, so the
; others must first stop running programs. This processor says so
; (`stopping`), interrupts them, and waits. Each of the others arrives in the
; kernel, puts its process back in the queue and stands by. When a second
; processor runs out of memory meanwhile, its process just goes to the front
; of the queue: it will ask again if the first one's remedy was not enough.

(defun weigh (p)
  (restore-context (cadr p))
  (collect)
  (user-live))

(defun heaviest (l best weight)
  (if (null l)
      best
      (let ((w (weigh (car l))))
        (if (< weight w)
            (heaviest (cdr l) (car l) w)
            (heaviest (cdr l) best weight)))))

(defun quiet ()
  (if (busy (running))
      (progn (idle) (quiet))
      nil))

(defun out-of-memory ()
  (let ((me (current)))
    (rplaca (cdr me) (save-context))
    (set-current nil)
    (clear-user-regs)
    (set-ready (cons me (ready)))
    (if (stopping)
        (dispatch)
        (progn
          (set-stopping t)
          (kick)
          (quiet)
          (let* ((q (ready))
                 (victim (heaviest (cdr q) (car q) (weigh (car q)))))
            (clear-user-regs)
            (record (car victim) 2 t)
            (set-ready (without victim (ready)))
            (set-stopping nil)
            (kick)                      ; the others may run programs again
            (dispatch))))))

; ---- messages ----
; A mailbox is a queue of whatever values were sent. The kernel never looks
; inside a message.

(defun find-running (id l)
  (cond ((null l) nil)
        ((and (car l) (eq (car (car l)) id)) (car l))
        (t (find-running id (cdr l)))))

; The process may be waiting, or running on any processor.
(defun deliver (to msg)
  (let ((p (let ((r (find-running to (running))))
             (if r r (find to (ready))))))
    (if (null p)
        nil
        (progn (rplaca (cddr p) (append1 (caddr p) msg)) t))))

(defun receive ()
  (let* ((p (current)) (box (caddr p)))
    (if (null box)
        nil
        (progn (rplaca (cddr p) (cdr box)) (car box)))))

; ---- sealed boxes ----
; (seal v) puts v in a secure cell marked with its owner and gives the
; program the pointer. The hardware lets the program keep that pointer, send
; it to another process and compare it, but not open it. Only the kernel can
; open it, and it does so only for the owner. A program cannot make a secure
; pointer itself, and these boxes are the only ones the kernel hands out, so
; any secure pointer that comes back in a system call is one of them.

(defun unseal (box)
  (if (and (securep box) (eq (car box) (car (current))))
      (cdr box)
      nil))

; ---- system calls ----
; Arguments come from a program and can be anything, so they are only ever
; compared with EQ, which cannot fault.

(defun service (n a b)
  (cond ((eq n 0) (leave a nil))                                  ; exit
        ((eq n 1) (set-user-reg 1 nil) (preempt))                 ; yield
        ((eq n 2) (out a) (set-user-reg 1 a))                     ; write
        ((eq n 3) (set-user-reg 1 (car (current))))               ; getpid
        ((eq n 4) (set-user-reg 1 (deliver a b)))                 ; send
        ((eq n 5) (set-user-reg 1 (receive)))                     ; recv
        ((eq n 6) (set-user-reg 1 (cons (car (current)) a)))      ; seal
        ((eq n 7) (set-user-reg 1 (unseal a)))                    ; unseal
        (t (leave 3 t))))                                         ; no such call

; Every entry from the normal world lands here with the reason:
; 8 a system call, 9 the timer, 2 no memory, anything else a fault.
(defun kernel-entry (cause)
  (cond ((eq cause 8) (service (user-reg 1) (user-reg 2) (user-reg 3)))
        ((eq cause 9) (preempt))
        ((eq cause 2) (out-of-memory))
        (t (leave cause t))))

; ---- start-up ----

(defun make-context (entry)
  (let ((c (list entry)))
    (dotimes (i 15) (setq c (cons nil c)))
    c))

(defun make-processes (entries id)
  (if (null entries)
      nil
      (cons (list id (make-context (car entries)) nil)
            (make-processes (cdr entries) (+ id 1)))))

(defun make-places (n)
  (if (eq n 0) nil (cons nil (make-places (- n 1)))))

; The lock starts out taken: this processor is in the kernel.
(set-kstate (list (make-places (ncpu)) (make-processes (program-table) 1) nil t nil))
(start-cpus)
(dispatch)
