# The cons64 kernel

A small operating system for cons64, written in the project's own Lisp. It
runs several programs at once, takes the processor away from each in turn,
passes messages between them, and keeps its own data where no program can
reach it. The source is [os/kernel.lisp](../os/kernel.lisp): 111 lines of code,
and as many again of comments.

It is a single address space system in the style of the Lisp machines'
own: there are no page tables and no per-process memory. What keeps things
apart is the hardware described in
[ARCHITECTURE.md](ARCHITECTURE.md#two-worlds): pointers cannot be forged, and
the kernel lives in a secure world whose registers, memory and code the
programs cannot touch.

## Try it

A system is one file: some settings, then the programs.

```
; quantum: 60
;;; program
(defun spin (n) (if (= n 0) nil (spin (- n 1))))
(dotimes (i 4) (spin 40) (write (+ 100 i)))
'a
;;; program
(defun spin (n) (if (= n 0) nil (spin (- n 1))))
(dotimes (i 4) (spin 40) (write (+ 200 i)))
'b
```

```bash
python3 tools/run.py tests/os/preempt.os
```

Neither program gives up the processor, so the output of the two is
interleaved by the timer. When the last program ends, the machine stops and
prints how each one ended, in the order they ended: `((1 a) (2 b))`.

| Setting | Default | Meaning |
|---|---|---|
| `; quantum: N` | 200 | instructions a program runs before the timer hands the processor to the next |
| `; reserve: N` | 256 | heap words kept back for the kernel |
| `; param: AW=N` | 12 | any hardware parameter, as in other tests |

`;;; program asm` starts a program written in assembly; it begins at the
label `main`.

## What a program can ask for

A program is ordinary Lisp, compiled with `lispc --user`, with these
functions added from [os/user.lisp](../os/user.lisp). Each is one `svc`.

| Call | Result |
|---|---|
| `(exit v)` | ends the program with value `v`. Reaching the end of the program does the same with the value of its last form |
| `(yield)` | lets the other programs run |
| `(write v)` | prints `v` on the console |
| `(getpid)` | this process's number; the first program is 1 |
| `(send to v)` | puts `v` in process `to`'s mailbox; `t`, or `nil` if there is no such process |
| `(recv)` | the next message, or `nil` if there is none |
| `(seal v)` | a sealed box holding `v` |
| `(unseal box)` | what is in the box if this process sealed it, otherwise `nil` |

A program that faults is ended, and the others carry on. The final list
shows it as `(id killed cause)`, with the hardware's cause number: 1 a type
error, 2 out of memory, 3 an illegal instruction or a system call that does
not exist, 4 a bad jump, 5 touching the kernel's memory or code, 6 a
privileged instruction.

## Sealed boxes

`(seal 42)` stores 42 in a secure cell together with the owner's process
number and returns the pointer to that cell. The program really holds the
pointer: it can keep it in a variable, put it in a list, send it to another
process, and test it with `(securep x)`. What it cannot do is open it. `car`
of it is a protection fault, enforced by the processor and again by the
memory.

`(unseal box)` asks the kernel, which checks two things: that the pointer is
a secure one, and that the box belongs to the caller. The first check is
what makes boxes unforgeable. A program can build an ordinary cell that
looks exactly like a box, but no program can make a secure pointer, so the
kernel is never fooled into reading a program's cell as its own.

This is the kernel's secure memory offered as a service: a value a program
can carry around and hand to others without any of them, itself included,
being able to read or change it except through the kernel.

## How it works

**The image.** `tools/osbuild.py` compiles the kernel with `lispc --kernel`,
compiles each program with `lispc --user`, and lays them out in the code
ROM with the kernel first. The kernel's first act is to set `seclimit` to
the address where the programs begin.

**Kernel data.** In kernel mode the compiler emits `scons` for every cell,
including every stack frame, so everything the kernel builds is in secure
memory. Its state is one list, kept in the `kstate` special register:
the running process, the queue of ready ones, and the record of finished
ones. A process is a number, a saved context and a mailbox.

**A context** is a list of the program's fifteen registers and the address
to resume at. Saving one is fifteen `getu` instructions and sixteen cells;
restoring is fifteen `setu`.

**Scheduling** is round robin. On a timer interrupt the kernel saves the
running program's context, puts it at the back of the queue, and restores
the one at the front.

**Running out of memory.** The heap is shared, so the program that asks for
the cell that is not there may not be the one that filled the heap. The
kernel finds out who did. For each process it puts the saved registers in
place, runs the collector, and reads how many cells those registers
reached. It ends the heaviest. If that was not the program that asked, the
one that asked goes to the front of the queue and repeats its `cons`.

**Untrusted arguments.** System call arguments can be anything. The kernel
only ever compares them with `eq`, which cannot fault, and checks the tag of
anything it is about to open.

## What it costs

Measured in simulation. The switch is measured with three programs that
only compute, the system call with one program and the timer off:

| | Instructions in the kernel | Clock cycles, ideal heap | Clock cycles, caches as shipped |
|---|---|---|---|
| Timer interrupt and switch to the next program | 243 | about 420 | about 1,350 |
| `(getpid)`, over an ordinary function call | 66 | about 95 | about 183 |

The cycle counts include the collections the kernel's own allocation
causes. A switch is expensive because a saved register costs a cell, like
everything else on this machine.

Those collections now run in the background, and the kernel is no more
exempt from waiting for the collector than a program is. In the switch
measurement the longest the processor was held at one time was 74 cycles
with the ideal heap and about 350 behind the caches. With the collector
that stops the processor (`CONCURRENT=0`) it was 898 and 3,806, for much
the same totals: about 440 and 1,330 cycles per switch.

## Limits

- One processor, and the kernel cannot be interrupted.
- The console is output only. There is no input, no storage and no other
  device.
- Programs are fixed when the image is built. There is no loader and no way
  to start a program later.
- `recv` does not wait. A program that wants a message loops on `(yield)`.
- Memory is shared and unmetered until it runs out. A message shares the
  cells it points to between sender and receiver.
- The out-of-memory decision costs one full collection per process, and
  each of those stops the processor.
- The kernel is checked by tests and by random testing, not proved. See the
  Verification section of [ARCHITECTURE.md](ARCHITECTURE.md#verification).
