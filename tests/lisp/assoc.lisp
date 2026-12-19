; Symbols, quoted nested lists, eq.
; expect-value: (7 nil (plum 11))
(defun assq (key alist)
  (cond ((null alist) nil)
        ((eq key (caar alist)) (car alist))
        (t (assq key (cdr alist)))))

(let ((table '((apple 3) (pear 7) (plum 11))))
  (list (cadr (assq 'pear table))
        (assq 'kiwi table)
        (assq 'plum table)))
