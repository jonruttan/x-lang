# @lib x-base.x
# @weight 3

The tower's compiled analysers (`lib/x/boot/tower-compiled.x`). One probe,
`%tower-jit?`, decides whether the burst compiles at all, and each state then
compiles through an entry on Compiled's list (`lib/x/tool/compiled.x`) that
keeps its interpreted twin when the lane refuses it. A twin answers what its compiled state answers, so
the other tower specs pass either way; this file tells the two apart.

Whether the lane compiles an analyser state is asked here directly, with the
mode declared and nothing taken from the tower. Where it does, the probe must
be open and every state must hold compiled code, the delimiter hook wherever the
engine exports its trampoline; where it does not, the probe must be closed. A
state image asks the probe again and compiles every entry again, so this holds
for both boots.

## the burst compiles wherever the lane compiles an analyser

### the probe agrees with the lane

```x
(do
  (def %lane
    (guard (_ #f)
      (do (compile-asm (lit (fn (me buffer score chr) (if (= chr 32) me ()))) () #t)
          #t)))
  (write (eq? %tower-jit? %lane)))
```
---
    #t

### every state holds compiled code

Every entry of the tower's is compiled. The delimiter hook's two are the next
case's, since it compiles only where the engine exports its trampoline. The
answer is the row of each entry that is not compiled: its name, its state,
and the reason when its compile failed.

```x
(do
  (def %delimiter?
    (fn (_ name)
      (if (eq? name (lit macro-delimit)) #t (eq? name (lit %c-macro-delimit)))))
  (def %not-compiled
    (fn (self rows acc)
      (if (null? rows) acc
        (self (rest rows)
          (if (if (%delimiter? (first (first rows))) #t
                (eq? (first (rest (first rows))) (lit compiled)))
            acc
            (pair (first rows) acc))))))
  (write (if %tower-jit?
           (if (null? (Compiled list)) (lit no-entries) (%not-compiled (Compiled list) ()))
           ())))
```
---
    ()

### the delimiter hook compiles wherever the engine exports its trampoline

The engine is asked the way the tower asks it, with `dlsym` on the process.
Where it exports `jit_buffer_last_char` and the probe is open,
`%c-macro-delimit` is compiled code; otherwise it is the interpreted
`macro-delimit` of `x/reader/lit-reader`. That holds whether or not a cache miss has loaded the
compiler.

```x
(do
  (def %exported
    (not (null? ((prim-ref 'ffi 'dlsym) ((prim-ref 'ffi 'dlopen) () 1) "jit_buffer_last_char"))))
  (write (eq? (not (%tower-same? %c-macro-delimit (eval (lit macro-delimit) (module x/reader/lit-reader))))
              (if %tower-jit? %exported #f))))
```
---
    #t

## a state image

### an image written after floats were read from text writes

`float-of` reads text on a tokenizer base made at the first conversion, with
handler lists made from the entry tests as they are bound then: the
compiled ones, under the tower. The library
(tests/x/fixtures/floattext/image.x) reads two floats from text and is
written as an image, which must name every word, so the image's transient
drops the lists with the base. The writer runs in a child, with an asm
cache of its own, and the child prints its answer as one line.

```x
(do
  (import x/sys/posix)
  (def %ft-child (Sys fork))
  (when (= %ft-child 0)
    (Sys exec "/bin/sh"
      (list "-c"
        (Str append
          "d=$(mktemp -d) && X_ASM_CACHE_DIR=$d/cache sh tools/dev/image-build.sh"
          " tests/x/fixtures/floattext/image.x $d/out > /dev/null 2>&1;"
          " l=$d/out/image.x.log; echo $(grep \"^('floats\" $l) $(grep -o 'unnameable: [0-9]*' $l)"
          " $(test -s $d/out/image.x.ximg && echo written); rm -rf \"$d\""))))
  (Sys wait %ft-child)
  ())
```
---
    ('floats 12.375 -2.5) unnameable: 0 written
