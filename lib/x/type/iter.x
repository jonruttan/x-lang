; iter.x -- Iterator protocol, as the Iter class.
;
; One of the three iteration profiles -- Seq defines encodings, Iter drives
; sequences, Gen composes lazy pipelines; the full statement lives in
; x/protocol/seq.x's header (#365).
;
; Build:   (Iter new seq)  or  (Iter make step state)
; Drive:   (Iter next it)      (Iter empty? it)      (Iter step it)
; Consume: (Iter ->list it)    (Iter for-each f it)    (Iter fold f acc it)
;
; An iterator is a boxed GENERATOR: [step . state].  Steps are PURE -- an
; x-lang step is (step state) -> (value . next-state), or () when exhausted;
; the C driver behind (Iter next) owns the box write-back.  A nil state marks
; exhaustion.  (Iter step it) is the functional door: (value . next-iterator)
; with the source untouched -- the generator view Gen pipelines drive.
(module x/type/iter)

(import x/core/list)
; Fetch the type-system helpers from the catalogue (registered by sys/type.x).
(import x/core/doors int+ int< obj-ref type-by-atom type-of type-push-call type-push-write type?)
(def %type-push-iter (prim-ref (lit type) (lit push-iter)))

(import x/type/class)
(import x/type/vector)

; The C iter prims, captured from the catalogue (the `iter` namespace is
; de-registered, so they have no bare names).  Applicative -- the methods call
; them with their param symbols, a single eval.
(def %i-make   (prim-ref (lit iter) (lit make)))
(def %i-next   (prim-ref (lit iter) (lit next)))
(def %i-step   (prim-ref (lit iter) (lit step)))
(def %i-empty? (prim-ref (lit iter) (lit empty?)))
(def %i-new    (prim-ref (lit iter) (lit new)))
; The integer doors and the raw slot read, for the index iterator.
; Fetch the type prims from the catalogue (ns `type` is de-registered, R5).
; The ITER type handle, for iter?: type-of a degenerate iterator.
(def %iter (type-of (%i-make () ())))

; The opaque form: ITER registers LAZILY (that %i-make above is the first
; iterator ever made), so boot/printer.x's "#<iter>" push no-oped -- the
; type didn't exist yet.  The module that registers the type owns its
; rendering (char-io's pattern); without this push instances render as the
; bounded #<obj:ITER> fallback.
(type-push-write (type-by-atom %iter) (fn (_ o) (display "#<iter>")))


; List step (PURE): the state is the remaining list; yields (head . rest).
; Steps never mutate -- the C driver owns the box write-back.
(def %list-iter-step
  (fn (self st)
    (if (eq? st ()) () (pair (first st) (rest st)))))

(def-class Iter ()
  (static
    ; The driver prims dispatch on their argument's type handle.  A nil is
    ; typeless and gives them none to read, which ends the process; a typed
    ; non-iterator is safe and reads as exhausted.  So every public door
    ; checks its argument once on the way in and raises instead, the
    ; discipline list.x's improper-list guard follows.  The drain loops carry
    ; `it` through unchanged, so their per-element prim calls need no check.
    ;
    ; Homed on the class rather than a top-level %-def, under the
    ; classes-are-namespaces rule in tools/check/percent-globals.sh; sibling
    ; calls go through (Iter %check ...).  `Err` resolves at call time, as at
    ; core/list.x's %map1-go.
    (method %check (self it what)
      (if (type? it %iter) it (Err raise (lit type) what ())))
    (method make (self (param step CALLABLE "Pure step:
                                             `(step state) -> (value . next-state)`;
                                             a NIL next-state ends the
                                             iteration after that value, and a
                                             nil state must answer `()`")
                       (param state ANY "Initial state; nil marks an
                                         already-exhausted iterator"))
      (doc "Build an iterator from a pure step function and its starting state --
            the from-scratch constructor; `(Iter new)` is the from-a-sequence
            door.

            Exhaustion rides the STATE: the step signals the last element by
            returning a nil next-state (the list step below is the model)."
        (returns ITER "A fresh iterator")
        (example "(Iter ->list (Iter make (fn (_ st) (if (null? st) () (pair (first st) (rest st)))) (list 1 2 3)))" "(1 2 3)"))
      (%i-make step state))
    (method next (self (param it ITER "Iterator to advance"))
      (doc "The next element, ADVANCING the iterator in place (the C driver
            writes the successor state back into the box); `()` once exhausted.
            `(Iter step)` is the functional sibling that leaves it untouched."
        (returns ANY "The next element, or nil when exhausted")
        (example "(let ((it (Iter new (list 1 2 3)))) (Iter next it) (Iter next it))" "2"))
      (%i-next (Iter %check it "Iter next: not an iterator")))
    (method step   (self it)
      (doc "Step ITERATOR functionally: `(value . next-iterator)` leaving it
            untouched, or `()` when exhausted -- the generator view of an
            iterator."
        (param it ITER "Iterator")
        (returns ANY "Pair of value and successor iterator, or nil")
        (example "(first (Iter step (Iter new (list 1 2))))" "1")
        (example "(let ((it (Iter new (list 1 2)))) (Iter step it) (Iter next it))" "1")
        (example "(null? (Iter step (Iter new ())))" "#t"))
      (%i-step (Iter %check it "Iter step: not an iterator")))
    (method empty? (self (param it ITER "Iterator to test"))
      (doc "Is the iterator exhausted? True once `next` would return nil; the
            source is not advanced."
        (returns BOOL "True when nothing remains")
        (example "(Iter empty? (Iter new ()))" "#t")
        (example "(Iter empty? (Iter new (list 1)))" "#f"))
      (%i-empty? (Iter %check it "Iter empty?: not an iterator")))
    (method iter? (self (param x ANY "Value to test"))
      (doc "Test whether a value is an iterator."
        (returns BOOL "True if x is an iterator")
        (example "(Iter iter? (Iter new (list 1)))" "#t")
        (example "(Iter iter? (list 1))" "#f"))
      (type? x %iter))
    ; nil has no type for the prim to dispatch on, so shadow it to an empty
    ; iterator; everything else uses the prim's per-type slot dispatch.
    ; That dispatch answers nil for a type carrying no iter slot: an INT, a
    ; fn, or a C-built spine such as the reader's type alist.  Such a nil is
    ; what (Iter %check) refuses.  (List from-seq) and (Gen from-seq) reach
    ; the prim through this door, so refusing here is what gives them an
    ; error rather than a crash.
    (method new (self (param x ANY "A sequence: list, vector, string, or
                                    def-class instance; nil gives an empty
                                    iterator"))
      (doc "An iterator over a sequence, via the type's iter slot.

            Instances yield their fields as `(name . value)` pairs; also
            available bare as `iter`. Raises `type` on a value whose type
            carries no iter slot -- an INT, a fn, or one of the engine's
            C-built spines such as the reader's type alist, which are walked
            with the bare `first`/`rest` accessors instead."
        (returns ITER "An iterator positioned at the first element")
        (example "(Iter ->list (Iter new (list 1 2)))" "(1 2)"))
      (if (null? x) (%i-make %list-iter-step ())
        (Iter %check (%i-new x) "Iter new: not iterable")))
    (method ->list (self (param it ITER "Iterator to drain"))
      (doc "Drain the iterator into a list, in order; the iterator ends exhausted."
        (returns LIST "Every remaining element")
        (example "(Iter ->list (Iter new \"ab\"))" "(#\\a #\\b)"))
      ; Tail accumulate + %rev-onto (boot's, list.x): (pair h (drain it))
      ; recursed in argument position -- one C eval frame group per
      ; element, a segfault at ~16K.  it rides through unchanged like the
      ; fold/for-each loops below (the C driver advances it in place).
      (let drain ((it (Iter %check it "Iter ->list: not an iterator")) (acc ()))
        (if (%i-empty? it) (%rev-onto acc ())
          (drain it (pair (%i-next it) acc)))))
    (method for-each (self (param f CALLABLE "One-argument fn, called per
                                              element for effect")
                           (param it ITER "Iterator to drain"))
      (doc "Drain the iterator applying f to each element for effect; returns nil."
        (returns ANY "nil")
        (example "(Iter for-each display (Iter new (list 1 2 3)))" "123"))
      (let loop ((it (Iter %check it "Iter for-each: not an iterator")))
        (if (%i-empty? it) () (do (f (%i-next it)) (loop it)))))
    (method fold (self (param f CALLABLE "Two-argument fn: (f acc element) -> next acc")
                       (param acc ANY "Initial accumulator")
                       (param it ITER "Iterator to drain"))
      (doc "Drain the iterator folding f over the elements, left to right."
        (returns ANY "The final accumulator")
        (example "(Iter fold + 0 (Iter new (list 1 2 3)))" "6"))
      (let loop ((acc acc) (it (Iter %check it "Iter fold: not an iterator")))
        (if (%i-empty? it) acc (loop (f acc (%i-next it)) it))))))

; iter: the foundational iterator constructor. A TYPE constructor, so a bare
; global like `list` -- (Iter new x) is the same thing homed on the class, and
; the sequence classes carry an `iter` method that delegates here too.
(def iter (fn (_ x) (Iter new x)))

; Make iterators value-callable, so they read fluently as objects:
;   (it next)   ((grid each-cell) for-each f)   (it ->list)   (it fold f acc)
; Subject-last dispatch (as for Str8/Vector/Num) puts the iterator in the
; trailing `it` parameter -- exactly the calling convention every Iter consumer already has,
; so (it for-each f) routes to (Iter for-each f it).
(type-push-call (type-by-atom %iter) (class-call-handler Iter))

; --- Per-type iterator constructors (the values pushed onto the iter slot) ---

(def %list-iter (fn (_ lst) (Iter make %list-iter-step lst)))

; Index-based (vectors etc.): state is (seq . index); the PURE step yields
; (element . next-state), with a nil successor once index reaches len so
; (Iter empty?) turns true.
; The index is INT and below len by construction, so the step counts on the
; integer doors.
(def %index-iter
  (fn (_ seq len ref)
    (Iter make
      (fn (self st)
        (if (eq? st ()) ()
          (do
            (def next (int+ (rest st) 1))
            (pair (ref (first st) (rest st))
              (if (int< next len) (pair (first st) next) ())))))
      (if (eq? len 0) () (pair seq 0)))))

; A vector's element i is its data slot i + 1, read with the raw slot door:
; the index is in range by construction, where (Vector ref ...) was a class
; send and a bounds check per element.
(def %vector-iter
  (fn (_ v) (%index-iter v (Vector length v) (fn (_ vv ii) (obj-ref vv (int+ ii 1))))))
; A string iterates its code points: (str ->list), which x/type/str-utf8
; publishes, decodes them.
(def %str-iter
  (let ((str->list (prim-ref (lit str) (lit ->list))))
    (fn (_ s) (%list-iter (str->list s)))))

; --- Wire the iter slot on each sequence type ------------------------------

(%type-push-iter (type-by-atom (type-of (list 1))) %list-iter)
(%type-push-iter (type-by-atom (type-of (Vector of 1))) %vector-iter)
(%type-push-iter (type-by-atom (type-of "x")) %str-iter)
; def-class instances (all share the %object type): iterate the field alist as
; (name . value) pairs.  %object / %obj-fields are object.x internals.
(def %object-iter (fn (_ inst) (%list-iter (%obj-fields inst))))
(%type-push-iter (type-by-atom %object) %object-iter)


; --- Block forms ------------------------------------------------------------
; ((v iter) for-each (i x) ...) alongside (Iter for-each f it); x/type/block.x.
(import x/type/block)
(Block method! Iter (lit for-each))
(Block method! Iter (lit fold) (lit fold) 2)
; make: (step state) -- the step is (st) -> (value . next-state); state trails.
(Block method! Iter (lit make) (lit element) 1)

(doc (provide x/type/iter Iter (global iter))
  (note "(Iter new seq) iterates lists, vectors, strings, and def-class instances")
  (note "(instances yield (name . value) pairs); empty sequences give an empty iterator.")
  (example "(Iter ->list (Iter new (Vector of 1 2 3)))" "(1 2 3)")
  "Iterator protocol as the Iter class: `build`/`new`/`make`, drive
   `next`/`empty?`, consume `->list`/`for-each`/`fold`.")
