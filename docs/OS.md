# The cons64 kernel

A small operating system for cons64, written in the project's own Lisp. It
runs several programs at once, takes the processor away from each in turn,
passes messages between them, and keeps its own data where no program can
reach it. On a machine with several processors it runs the programs side by
side. The source is [os/kernel.lisp](../os/kernel.lisp): about 150 lines of
code, and nearly as many again of comments.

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
| `; param: NCPU=N` | 1 | how many processors the machine has |

The same system runs on any number of processors without being rebuilt: the
kernel asks the hardware how many there are.

```bash
python3 tools/run.py tests/os/preempt.os NCPU=2
```

With two processors each program has one to itself. The output is still
interleaved, now by the two running at once, and the list at the end is in
whatever order they happened to finish.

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
memory. Its state is one list, kept in the `kstate` special register, which
all processors share: the process each processor is running, the queue of
ready ones, the record of finished ones, a lock, and a flag used when
memory runs out. A process is a number, a saved context and a mailbox.

**A context** is a list of the program's fifteen registers and the address
to resume at. Saving one is fifteen `getu` instructions and sixteen cells;
restoring is fifteen `setu`.

**Scheduling** is round robin. On a timer interrupt the kernel saves the
running program's context, puts it at the back of the queue, and restores
the one at the front.

**Several processors.** There is one queue, and every processor takes from
it. A program interrupted on one processor resumes on whichever asks next,
which is usually another: a context is a list in the shared heap and fits
any of them. Only one processor is in the kernel at a time. The entry code
takes a lock before any Lisp runs and the exit code gives it back; the lock
is a cell in the kernel's state and is taken with `xchg`, the hardware's
one atomic instruction. A processor that finds the lock taken stays off
the memory for sixteen instructions before it looks again, because the
processor inside needs the memory to get out. So the kernel is written as
if there were one processor, with two exceptions: a message may be for a
process that is running somewhere else right now, and running out of
memory, below. A processor that finds the queue empty while others are
still busy goes to sleep with `wait` and costs nothing until it is woken.
When the queue is empty and no processor is running anything, the one that
notices stops the machine.

**Running out of memory.** The heap is shared, so the program that asks for
the cell that is not there may not be the one that filled the heap. The
kernel finds out who did. For each process it puts the saved registers in
place, runs the collector, and reads how many cells those registers
reached. It ends the heaviest. If that was not the program that asked, the
one that asked goes to the front of the queue and repeats its `cons`.

With several processors the other programs are running while this
happens, and a program can only be weighed where its registers can be put
in place. So the processor that ran out first says so in the kernel's
state and interrupts the others with `kick`. Each of them comes into the
kernel, puts its program back in the queue and sleeps. When none is running
a program any more, the first one weighs them all, ends the heaviest, and
kicks the others awake. If a second processor runs out of memory in the
meantime, its program simply joins the queue at the front, to ask again
once the first one's remedy has had its chance.

**Untrusted arguments.** System call arguments can be anything. The kernel
only ever compares them with `eq`, which cannot fault, and checks the tag of
anything it is about to open.

## What it costs

Measured in simulation. The switch is measured with three programs that
only compute, the system call with one program and the timer off:

| | Instructions in the kernel | Clock cycles, ideal heap | Clock cycles, caches as shipped |
|---|---|---|---|
| Timer interrupt and switch to the next program | 274 | about 480 | about 1,520 |
| `(getpid)`, over an ordinary function call | 87 | about 130 | about 175 |

These are for one processor. About thirty instructions of the switch and
twenty of the call are what it costs to be ready for more: taking and
giving back the lock, and finding this processor's place in the kernel's
state. Before the kernel knew about several processors the figures were 243
and 66.

The cycle counts include the collections the kernel's own allocation
causes. A switch is expensive because a saved register costs a cell, like
everything else on this machine.

Those collections now run in the background, and the kernel is no more
exempt from waiting for the collector than a program is. In the switch
measurement the longest the processor was held at one time was 77 cycles
with the ideal heap and about 460 behind the caches. With the collector
that stops the processor (`CONCURRENT=0`) it was 804 and 3,473, for much
the same totals: about 490 and 1,390 cycles per switch.

What more processors buy depends on what the programs do, and for programs
that allocate it is little or nothing: see
[the measurements](../README.md#more-processors). One number from there
belongs here. With a time slice of 200 instructions the kernel is about
half of everything the machine executes, and the kernel is the part only
one processor can be in.

## Limits

- One lock around the whole kernel, so one processor in it at a time, and
  the kernel cannot be interrupted. A processor that finds the lock taken
  spins.
- With several processors the order in which programs end, and in which
  their output appears, depends on timing. What each one computes does not.
- A program cannot ask for a processor of its own or to stay on one.
- The console is output only. There is no input, no storage and no other
  device.
- Programs are fixed when the image is built. There is no loader and no way
  to start a program later.
- `recv` does not wait. A program that wants a message loops on `(yield)`.
- Memory is shared and unmetered until it runs out. A message shares the
  cells it points to between sender and receiver.
- The out-of-memory decision costs one full collection per process, and
  each of those stops every processor. So does the decision itself: the
  other processors run nothing until it is made.
- The kernel is checked by tests and by random testing, not proved. See the
  Verification section of [ARCHITECTURE.md](ARCHITECTURE.md#verification).
