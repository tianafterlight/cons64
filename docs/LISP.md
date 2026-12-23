# The Lisp that cons64 runs

`tools/lispc.py` compiles a small Lisp to cons64 assembly. The dialect follows
Common Lisp where it overlaps, and is much smaller.

```bash
python3 tools/run.py tests/lisp/sort.lisp
```

prints the value of the program's last top-level form, here
`(3 4 5 7 9 9 15 26 31 58)`.

## What is in the language

| Kind | Forms |
|---|---|
| Data | integers (60-bit), symbols, `nil`, `t`, lists |
| Definitions | `(defun name (params...) body...)`, at top level only |
| Conditionals | `if` `cond` `when` `unless` `and` `or` `not` |
| Variables | `let` `let*` `setq` |
| Loops | `while` `dotimes`, and tail calls |
| Lists | `cons` `car` `cdr` `list` `rplaca` `rplacd`, `cadr`-style accessors up to four letters, `first` `rest` `second` `third` |
| Arithmetic | `+` `-` `*` `1+` `1-` |
| Comparison | `<` `>` `<=` `>=` `=` `eq` `zerop` |
| Type tests | `null` `consp` `atom` `numberp` |
| Quoting | `'symbol`, `'(nested (lists))` |
| Functions as values | `#'name` and `(funcall f args...)` |

A program is a sequence of top-level forms. Functions may be used before they
are defined. The program's result is the value of its last form.

## What is not

- **Closures and `lambda`.** `#'name` refers to a named top-level function only.
- **Global variables.** There is no `defvar`; pass state as arguments.
- **Division, remainder, shifts.** The processor has no instructions for them yet.
- **Strings, characters, vectors, floats, bignums.** Integer arithmetic wraps
  at 60 bits.
- **Macros.** `defmacro` is not supported; the special forms above are built in.
- **Dotted pairs in source.** `(cons 1 2)` works, `'(1 . 2)` is not read.

Limits: a function takes at most 6 parameters, and at most 7 variables
(parameters plus `let` variables) can be live at once in one function.
`funcall` passes at most 5 arguments and does not check that the count matches.

A quoted list is built afresh each time the quote is evaluated.

## Three modes

The same compiler serves three purposes.

| Mode | For | What changes |
|---|---|---|
| default | a whole program on the bare machine | nothing; ends with `halt` |
| `--user` | a program under the kernel | adds `(syscall n a b)`, which is one `svc`, and `(securep x)`. The program ends by giving its value to the kernel. [os/user.lisp](../os/user.lisp) wraps the system calls in ordinary functions |
| `--kernel` | the kernel itself | every cell, stack frames included, is made with `scons`, so it lives in secure memory. `consp` and `atom` accept both kinds of cell |

Kernel mode adds a few forms that map onto secure-world instructions:

| Form | Meaning |
|---|---|
| `(user-reg 3)` | the running program's register 3; the number is written in the source |
| `(set-user-reg 3 v)` | set it |
| `(kstate)`, `(set-kstate v)` | the `kstate` special register, the kernel's one global |
| `(set-timer n)` | interrupt the program after `n` instructions |
| `(out v)` | send `v` to the console |
| `(halt v)` | stop the machine with value `v` |
| `(securep x)` | true if `x` points to a secure cell |

In any mode, `(extern name (params))` at top level declares a function that
is written in assembly somewhere else and follows the usual calling
convention. The kernel uses it for the few routines that need instructions
Lisp has no form for. [OS.md](OS.md) describes the kernel.

## What the hardware gives you for free

Type errors are caught by the processor, with no checks in the compiled code:

```lisp
(+ 1 'banana)   ; type trap
(car 5)         ; type trap
```

The call stack is a list on the heap, so recursion that is too deep ends in an
out-of-memory trap, and the collector reclaims stack cells like any others.

## Tail calls

A call in tail position is compiled as a jump. Two consequences:

- A function that calls itself in tail position is a loop. It allocates
  nothing: `tests/lisp/tailcall.lisp` runs 20000 iterations in a heap with room
  for 16 cells and never collects.
- Mutual recursion in tail position runs in constant space
  (`tests/lisp/mutual.lisp`).

## How code is generated

- The value of every expression lands in `r1`.
- Arguments are passed in `r1` to `r6`.
- Parameters and `let` variables live in `r7` to `r13`. A function pushes the
  ones it uses on entry and pops them on exit. Each push is one cons cell.
- While evaluating the operands of a call or primitive, an intermediate value
  waits in a spare register (`r6` downwards) if nothing later can make a call,
  and on the stack otherwise.

The compiler does no optimization beyond that. In particular it does not
inline, fold constants, or eliminate dead code.

## How the compiler is checked

- `tests/lisp/` holds programs with their expected values.
- `tools/lispi.py` is a reference interpreter that shares only the reader and
  the macro expansion with the compiler. `make test` requires it to agree with
  the simulated hardware on every Lisp test.
- `make fuzz` generates random well-typed programs and compares compiled code
  on the simulator against the interpreter, once with the default heap and
  once with a 16-cell heap so collections land in the middle of compiled code.
  Each program is then run again with the collector working differently:
  stopping the processor, or collecting in the background without a break.

Because the interpreter and compiler share the macro expansion, a mistake
there would not show up in the comparison; the hand-written tests cover it.
