; reflect.x -- reflective object accessors over the layout contract (bootstrap)
;
; The interpreter is fully reflective: %obj->ptr + the ptr word ops reach
; every word of every object, and engine/tools/contract/obj-layout.x (included by x-core.x
; before data.x) commits the offsets.  These accessors REPLACE the C prims
; of the same catalogue names -- the C table rows are deleted and the ISA
; keeps only the load/store instructions -- filed with prim-reg! so every
; later consumer's (prim-ref (lit obj) ...) fetch is unchanged.
;
; GC-safety: raw pointers held as ints across these bodies are safe because
; collection is EXPLICIT-only -- allocation (the arg lists here) never
; triggers a collect, so an object cannot move between the %obj->ptr and
; the word op that consumes it.
;
; Boot constraints: loads right after data.x (needs its %-instruments and
; %word-size/%data-offset); `if` is not defined until core/control.x, so
; bodies use `match` (a C spine form).
;
; C semantics preserved exactly:
;   (obj ref o i)         the OBJECT stored in data word i
;   (obj set! o i v)      data word i := v (as object ref); returns v
;   (obj meta-ref o i)    0 unless o carries %obj-flag-meta; else meta word i
;   (obj meta-set! o i v) no-op unless flagged; meta word i := v (int); returns v
; Extended meta unit I is PREPENDED, at word -(I+1) (see the descriptor).

; The materialization instruction: read a word back AS an object (see the
; (ptr ->obj) manifest entry).  With it, accessors can RETURN objects.
; The engine's apply, kept under a fixed name: the iter handler a type cell
; holds is one of the engine's C handler atoms for the engine's own types,
; which the library's apply (lib/x/core/fn.x) does not take.
(def %apply apply)

(def %ptr->obj (prim-ref (lit ptr) (lit ->obj)))

; --- the scope ---
; The rest of the file is one form, evaluated in an environment of its own:
; a child of the root, made with pair, which the engine keeps as a tree as
; it does the root's.  A def here binds in that environment, so the helpers
; below are reachable from each other and from nothing else.  The names
; other files read are bound in the root at the end.  A name that is
; assigned after it is bound is bound in the root where it stands, and in
; no other place, so that an assignment and every reader meet one binding.
(eval (lit (do

(def %reflect-root (rest ((op () e e))))
(def %reflect-publish!
  (fn (_ name value)
    (eval (pair (lit def) (pair name (pair (pair (lit lit) (pair value ())) ()))) %reflect-root)))

; Header-word byte offsets, computed ONCE: these accessors run multiple
; times per printed cell, and the multiply is a boot constant.
(def %reflect-flags-off (* %obj-slot-flags %word-size))
(def %reflect-type-off  (* %obj-slot-type %word-size))

; The flags header word of an object.
(def %reflect-flags
  (fn (_ o) (%ptr-ref-word (%obj->ptr o) %reflect-flags-off)))

; Data-slot read: the object whose pointer sits in data word i, read as the
; first data word of the word's view -- the object's address plus i words,
; spelled as data.x's write half (%obj-set!) spells it.  first reads a
; data word unchecked, as (ptr ->obj) materializes one.
(def %reflect-obj-ref
  (fn (_ o i)
    (first (%ptr->obj (%data-int+ (%obj->ptr o) (%data-int* i %word-size))))))

(def %reflect-meta-ref
  (fn (_ o i)
    (match
      ((eq? o ()) 0)
      ((eq? (& (%reflect-flags o) %obj-flag-meta) 0) 0)
      (#t (%ptr-ref-word (%obj->ptr o) (- 0 (* (+ i 1) %word-size)))))))

(def %reflect-meta-set!
  (fn (_ o i v)
    (match
      ((eq? o ()) v)
      ((eq? (& (%reflect-flags o) %obj-flag-meta) 0) v)
      (#t (do (%ptr-set-word! (%obj->ptr o) (- 0 (* (+ i 1) %word-size)) v)
              v)))))

; --- base-cell reflection ---
; The walker (%reflect-step / %reflect-path / %reflect-base-cell) lives in
; boot/registry.x, which loads first.  Cells resolved once at boot: they
; are spine-stable (their CONTENTS mutate; the cells are never replaced).
(def %reflect-meta-extra-cell    (%reflect-base-cell (lit obj-meta-extra)))

; (obj meta-count) / (obj meta-count!) -- the allocation policy cell: how
; many extra meta units subsequent allocations prepend.  The cell holds an
; int ATOM; its value is the atom's data word (first-int/set-first-int!).
; meta-count! returns the PREVIOUS count (C contract).
;
; BOOT-TIME POLICY, NOT A RUNTIME KNOB (the x-engine-c#21 ruling).  The
; engine core is deliberately not privy to the metadata: its free path
; steps back over an object's prefix using the CURRENT cell value, so an
; object born at one width and collected under another is freed at the
; wrong address -- the allocator aborts the process on the first one.
; Writing a DIFFERENT width while allocated objects are live is therefore
; undefined.  Writing the value the cell already holds is safe and still
; exercises the previous-count return contract; that is what the specs do.
(def %reflect-meta-count
  (fn (_) (%cell-int (first %reflect-meta-extra-cell))))
(def %reflect-meta-count!
  (fn (_ n)
    (do
      (def %reflect-prev-extra (%cell-int (first %reflect-meta-extra-cell)))
      (%set-cell-int! (first %reflect-meta-extra-cell) n)
      %reflect-prev-extra)))

; (io error-line) / (io error-file) -- the source location FROZEN at the last
; error's raise site.  The C raise path snapshots the live line/file counters
; into the base cells err-line/err-file BEFORE the caught guard pops its handler
; (control.c pops it before its body runs, so the REPL -- which reads these from
; inside the handler body -- can no longer reach the handler object).  Reading
; the snapshot cells, not the handler, is what makes the reported line survive.
; err-line is a line int; err-file is a file id indexing the (id . path) alist
; that `include` grows in file-registry (id 0 / stdin -> no file, "").
(def %reflect-err-line-cell      (%reflect-base-cell (lit err-line)))
(def %reflect-err-file-cell      (%reflect-base-cell (lit err-file)))
(def %reflect-file-registry-cell (%reflect-base-cell (lit file-registry)))
(def %reflect-error-line
  (fn (_) (%cell-int (first %reflect-err-line-cell))))
; Walk the (id . path) alist for `id`, returning its path string; "" when the
; id is absent (0, or never registered).  Int equality via (- a b) then the
; proven (eq? <int> 0) zero-test -- eq? on two int atoms is not relied upon.
(def %reflect-registry-lookup
  (fn (self id reg)
    (match
      ((eq? reg ()) "")
      ((eq? (- (%cell-int (first (first reg))) id) 0) (rest (first reg)))
      (#t (self id (rest reg))))))
(def %reflect-error-file
  (fn (_)
    (%reflect-registry-lookup
      (%cell-int (first %reflect-err-file-cell))
      (first %reflect-file-registry-cell))))

; --- type reflection ---
; The type slot (header word 1) as an integer label.
(def %reflect-type-word
  (fn (_ o) (%ptr-ref-word (%obj->ptr o) %reflect-type-off)))

; Discriminator labels, resolved once at boot (static objects, stable).
; The static-ATOM sentinel label marks type HANDLES (the name atoms `type of`
; returns) and other raw atoms.  It is NOT what #t/#f carry (nil-typed,
; label 0) and NOT what interned symbols carry (the interning tree) -- so
; probe it from a real handle.  The structural-PAIR label is every registered
; TYPE's own label, probed from the first type-alist entry; C files the
; alist during init, before any lib loads.
(def %reflect-type-alist-cell (%reflect-base-cell (lit type-alist)))
(%reflect-publish! (lit %reflect-satom-tw)
  (%reflect-type-word ((prim-ref (lit type) (lit of)) 0)))
(%reflect-publish! (lit %reflect-spair-tw)
  (%reflect-type-word (rest (first (first %reflect-type-alist-cell)))))

;  THOSE TWO ARE ADDRESSES, AND ADDRESSES DO NOT SURVIVE A STATE IMAGE
; (docs/state-image-format.md 5.5): the loader rebuilds every object at a
; new address, and the engine's statics sit wherever that process put
; them.  A module that caches an address adds a thunk that recomputes it;
; the loader calls (%image-recache!) once its install is done, and nothing
; else does.
(%reflect-publish! (lit %image-recache-hooks) ())
;  A value that is this process's alone and NOT recomputable from the image
; -- float.x's dlopen handle -- is a TRANSIENT: the module names the global
; here, the writer images it as nil, and the module's own thunk above
; re-derives it.  Symbols, so the writer can clear them inside the child.
;  A value that is this process's alone and IS recomputable -- a compiled
; analyser, native code in a page this process mapped -- is the other half
; of the same rule: the module adds a THUNK here instead of a symbol, the
; writer runs it inside the child before its walk, and the thunk puts the
; carryable form back (tower-compiled.x restores its interpreted analysers);
; the module's recache thunk above remakes the rest after the load.
(%reflect-publish! (lit %image-transients) ())
;  In the order the modules added them: bool.x's relabel resolves its handle
; through the labels this module recomputes, so this module's thunk runs first.
; The walk RECURSES FIRST and calls on the way out, which is what puts the
; oldest hook first over a newest-first list -- asm-compile.x's walk over
; %jit-rows has the same pattern for the same reason, and it needs no reversal
; to get there.
;  IT IS ALSO THE ONLY SPELLING A DIALECT CANNOT MISREAD.  A `do` whose FIRST
; OPERAND IS A LIST OF PAIRS is indistinguishable from R5RS iteration, and
; `(do ((first l)) (self (rest l)))` -- the spelling that stood here -- is
; exactly that: one binding list `(first l)`, then a (test . results) pair.
; A dialect that shadows `do` to serve both meanings has to dispatch on
; structure, reads this as a loop, and calls NO HOOK AT ALL.  x-r5rs does exactly
; that (scm/derived.scm dispatches on structure and says so, believing no such
; form existed here), and the silence is total: no raise, no hook, every
; transient left nil, and the first thing to fail is a float parsed through a
; dlsym handle the load never remade -- thousands of forms from the cause.
; Sequencing here keeps a NON-PAIR head, which is what routes it correctly.
(def %image-recache!
  (fn (_)
    ((fn (self l) (if (null? l) () (do (self (rest l)) ((first l)))))
     %image-recache-hooks)))
(set! %image-recache-hooks
  (pair (fn (_)
          (do (set! %reflect-satom-tw
                (%reflect-type-word ((prim-ref (lit type) (lit of)) 0)))
              (set! %reflect-spair-tw
                (%reflect-type-word (rest (first (first %reflect-type-alist-cell)))))))
        %image-recache-hooks))

; THE TYPE-LABEL TRAP predicate: does this type word mark a type HANDLE
; rather than an instance?  Both sentinel labels qualify -- the static-atom
; label (bare handle atoms) and the structural-pair label (registered
; types) -- and neither carries a navigable type pointer, so every
; consumer must branch on BOTH before dereferencing the word.
(def %reflect-handle-tw?
  (fn (_ tw)
    (match
      ((eq? tw %reflect-satom-tw) #t)
      (#t (eq? tw %reflect-spair-tw)))))

; (obj relabel!) -- write an object's type header slot to the type resolved
; from a registry handle: the door for x-defined types over C-created
; values (#101 -- BOOL claims the #t/#f statics at boot; C prims return
; them by IDENTITY, so only the object itself changing type touches them).
; Born as a C instruction on the #101 branch, retired here by ruling: the
; store is the same layout-contract write %type-cast! (struct.x) performs,
; so it is pure reflection like every accessor above.  RAW like the mem
; ops: relabelling an object whose payload does not match the new type's
; declared layout (its units walk -- see bool.x's units 0) is UB, and the
; caller owns it; any new consumer on the collect path gets ASan-verified
; before it lands (the #101 lesson).  Unknown handles refuse -- policy in
; x.  Returns nil (the C side-effect-primitive contract, kept).
(def %reflect-relabel!
  (fn (_ o h)
    (do
      (def %reflect-rtt (%registry-assoc-rest h (first %reflect-type-alist-cell)))
      (match
        ((eq? %reflect-rtt ()) (error "relabel!: unknown type handle"))
        (#t (do
              (%ptr-set-word! (%obj->ptr o) %reflect-type-off
                (%ptr->int (%obj->ptr %reflect-rtt)))
              ()))))))

; Copying string maker (C used x_mkstr on the name atom's bytes).
(def %reflect-sym->str (prim-ref (lit sym) (lit ->str)))

; The name atom of a type: the contract path (type-name type f f).
(def %reflect-type-name-atom
  (fn (_ t) (%reflect-step t (%reflect-path (lit type-name) %base-paths))))

; (type name o) -- the type's name as a FRESH string, or nil.  Mirrors the
; C branches exactly: a bare atom / structural pair is a type HANDLE,
; resolved against the type-alist (its own type field holds a sentinel, so
; navigating it would misread the label payload); nil-typed objects have no
; name; a NON-navigable type label -- an ATOM sentinel like the base label
; x_eval_obj ("BASE"), never a registered type -- answers its own
; bytes (C returned the raw label; x_type_prim_type_name's "must not be
; navigated" rule): stepping the name path through an atom with the
; UNCHECKED first/rest is a segfault, which is exactly how printing a
; (base make) child died; anything else reads its type's name field.
(def %reflect-name-str
  (fn (_ n)
    (match
      ((eq? n ()) ())
      (#t (%reflect-sym->str n)))))
(def %reflect-handle-name
  (fn (_ h)
    (do
      (def %reflect-tt (%registry-assoc-rest h (first %reflect-type-alist-cell)))
      (match
        ((eq? %reflect-tt ()) ())
        (#t (%reflect-name-str (%reflect-type-name-atom %reflect-tt)))))))
(def %reflect-type-name
  (fn (_ o)
    (match
      ((eq? o ()) ())
      (#t
        (do
          (def %reflect-twd (%reflect-type-word o))
          (match
            ((%reflect-handle-tw? %reflect-twd) (%reflect-handle-name o))
            ((eq? %reflect-twd 0) ())
            (#t
              (do
                (def %reflect-tt (%ptr->obj (%int->ptr %reflect-twd)))
                (match
                  ((eq? (%reflect-type-word %reflect-tt) %reflect-spair-tw)
                    (%reflect-name-str (%reflect-type-name-atom %reflect-tt)))
                  (#t (%reflect-name-str %reflect-tt)))))))))))

; (iter new o) -- fetch the iter handler from o's type (contract
; path type-iter) and apply it to o; nil for nil-typed/sentinel-typed
; objects, unregistered types, or types without an iter handler.
; C semantics (x_prim_iter) preserved: the handler is APPLIED (args as
; values, not re-evaluated).
; The type-iter step list, resolved ONCE at load: %base-paths is a boot-time
; literal (no writers), and the path is rooted at the type ARGUMENT,
; not the base -- so caching holds no base reference and survives re-basing.
; (iter new) is per-iteration hot; a per-call path scan is ~100
; interpreted steps of pure waste.
(def %reflect-iter-path (%reflect-path (lit type-iter) %base-paths))
(def %reflect-iter-new
  (fn (_ o)
    (match
      ((eq? o ()) ())
      (#t
        (do
          (def %reflect-twd (%reflect-type-word o))
          (match
            ((eq? %reflect-twd 0) ())
            ((%reflect-handle-tw? %reflect-twd) ())
            (#t
              (do
                (def %reflect-tt (%ptr->obj (%int->ptr %reflect-twd)))
                (match
                  ((eq? (%reflect-type-word %reflect-tt) %reflect-spair-tw)
                    (do
                      (def %reflect-ih (%reflect-step %reflect-tt %reflect-iter-path))
                      (match
                        ((eq? %reflect-ih ()) ())
                        (#t (%apply %reflect-ih (pair o ()))))))
                  (#t ()))))))))))

; (prim-reg! ns method value) -- the catalogue protocol's producer half:
; file an entry under ns/method.  Prepend semantics (a re-registration
; shadows on lookup); returns nil (C contract).  Needs set-first!/set-rest!
; (data.x), which is why it lives here and not in boot/registry.x with the
; read half.  No manual rooting: the args live in env frames, and the
; explicit-only GC never collects mid-body.
(def prim-reg!
  (fn (_ ns method value)
    (do
      (def %reflect-dom (%registry-domain-pair ns (first %registry-prims-cell)))
      (match
        ((eq? %reflect-dom ())
          (%set-first! %registry-prims-cell
            (pair (pair ns (pair (pair method value) ()))
                  (first %registry-prims-cell))))
        (#t (%set-rest! %reflect-dom (pair (pair method value) (rest %reflect-dom)))))
      ())))

; File into the catalogue under the retired C prims' names; %obj-set! is
; data.x's (already the pure-reflection implementation).
(prim-reg! (lit obj) (lit ref)         %reflect-obj-ref)
(prim-reg! (lit obj) (lit set!)        %obj-set!)
(prim-reg! (lit obj) (lit meta-ref)    %reflect-meta-ref)
(prim-reg! (lit obj) (lit meta-set!)   %reflect-meta-set!)
(prim-reg! (lit obj) (lit meta-count)  %reflect-meta-count)
(prim-reg! (lit obj) (lit meta-count!) %reflect-meta-count!)
(prim-reg! (lit obj) (lit relabel!)    %reflect-relabel!)
(prim-reg! (lit io)  (lit error-line)  %reflect-error-line)
(prim-reg! (lit io)  (lit error-file)  %reflect-error-file)
(prim-reg! (lit type) (lit name)       %reflect-type-name)
(prim-reg! (lit iter) (lit new)        %reflect-iter-new)

; The doors to the two image lists above, for a module that adds to one and
; reads neither: (image transient!) takes a symbol or a thunk, and (image
; recache-hook!) a thunk.  Each entry is the newest of its list.
(prim-reg! (lit image) (lit transient!)
  (fn (_ entry)
    (set! %image-transients (pair entry %image-transients))
    ()))
(prim-reg! (lit image) (lit recache-hook!)
  (fn (_ hook)
    (set! %image-recache-hooks (pair hook %image-recache-hooks))
    ()))

; --- the names bound in the root ---
; prim-reg! is the catalogue's producer half.  The rest are read by the boot
; files after this one, the image tools, lib/x/type and the specs.
(%reflect-publish! (lit prim-reg!) prim-reg!)
(%reflect-publish! (lit %reflect-flags) %reflect-flags)
(%reflect-publish! (lit %reflect-type-off) %reflect-type-off)
(%reflect-publish! (lit %reflect-obj-ref) %reflect-obj-ref)
(%reflect-publish! (lit %reflect-meta-set!) %reflect-meta-set!)
(%reflect-publish! (lit %reflect-meta-extra-cell) %reflect-meta-extra-cell)
(%reflect-publish! (lit %reflect-type-word) %reflect-type-word)
(%reflect-publish! (lit %reflect-type-alist-cell) %reflect-type-alist-cell)
(%reflect-publish! (lit %image-recache!) %image-recache!)
(%reflect-publish! (lit %reflect-sym->str) %reflect-sym->str)
(%reflect-publish! (lit %reflect-type-name-atom) %reflect-type-name-atom)
(%reflect-publish! (lit %reflect-type-name) %reflect-type-name)
()))
  (pair () ((op () e e))))
