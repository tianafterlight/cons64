; Running out of room at the very moment a background collection ends.
; Thirteen of the sixteen cells are alive when the collection starts, and
; all of them survive, so the collector needs every cycle the pacing rule
; gives it. The program takes the last three cells while it works. The next
; CONS finds no room and a collector that has finished but not yet gone
; idle: it has to wait for that, then ask for a full collection, and not
; mistake the end of the background collection for the end of its own.
; The CONS instructions follow each other directly so that this lands in
; the one cycle where it matters.
; param: AW=6
; expect: halt
; expect: r1_cells == 13
; expect: gc_bg == 1
; expect: gc == 2
; expect: p_wall >= 1     a CONS waited for the background collection to end
    li   r2, 7
    cons r1, r2, r1
    cons r1, r2, r1
    cons r1, r2, r1
    cons r1, r2, r1
    cons r1, r2, r1
    cons r1, r2, r1
    cons r1, r2, r1
    cons r1, r2, r1
    cons r1, r2, r1
    cons r1, r2, r1
    cons r1, r2, r1
    cons r1, r2, r1
    cons r1, r2, r1
    cons r5, r2, nil
    cons r5, r2, nil
    cons r5, r2, nil
    cons r5, r2, nil
    cons r5, r2, nil
    halt
