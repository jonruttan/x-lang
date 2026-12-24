; asm-compile.x -- JIT compiler: x-lang expressions to native machine code
; Produces proper x-lang prims that work with map, fold, closures, etc.
(module x/tool/asm-compile)

(import x/core/list)
; The compile state lives in tool/compile/emit.x; a JIT compile sets the
; free-variable alist around itself and looks names up in it through the
; two accessors emit exports.
(import x/tool/compile/emit compile-fvars-set! compile-fvar-lookup)
; Fetch the raw-object prims from the catalogue (ns `obj` is de-registered, R5).
(import x/core/doors ffi-dlopen ffi-dlsym int+ int% io-write-to-str obj->ptr ptr->int ptr-call ptr-set-word! str->sym type-of image-recache-hook! image-transient!)
(def %make-callable (prim-ref 'obj 'make-callable))

; Fetch the string prims from the catalogue (ns `str` is de-registered, R5).

; What a PRIMITIVE's type atom is, taken from a prim this file already holds
; rather than spelled as a name: the type name is the type system's business,
; and comparing atoms is what every other type test in the tree does.  Used to
; decide, AT GENERATION, whether a name bound to an fvar names something that
; can actually be called (#603).
(def %asm-prim-type (type-of str->sym))

(import x/tool/asm)
; Collection is explicit-trigger-only, and a GENERATED build is the
; hottest allocator in the system: each emitted instruction costs
; interpreted-call scaffolding, and a 3500-node engine build peaked at
; ~700MB of uncollected garbage natively -- roughly double under ASan
; redzones, which is more than a CI runner has.  The compiler collects
; every %asm-gc-window nodes, so a build's peak is the WINDOW's garbage,
; not the whole build's; small compiles (under a window) never collect.
(import x/sys/gc)
; Fetch the ptr/ffi prims from the catalogue (ns `ptr`/`ffi` are de-registered, R5).
; Fetch the io plumbing prims from the catalogue (ns `io` partly de-registered, R5).



; --- Resolve JIT runtime helpers (non-variadic wrappers in jit.c) ---
;
; EVERY helper must resolve, and an unresolved one must REFUSE, not
; coast: dlsym answers nil, ptr->int turns that into 0, and the
; compiler then happily emits `blr` to address 0 -- machine code that
; segfaults on its first call, arbitrarily far from the cause.  That is
; exactly what a bare-`strip`ped install did (it drops the exported
; symbol table that `strip -x` keeps, so an INSTALLED engine had no
; jit_* symbols at all while the repo build was fine): the JIT compiled
; happily and died inside jit_atomint (x-lang#201).
;
; The refusal is RECORDED here and raised by compile-asm, not raised
; here: this runs inside `import`, and unwinding a raise out of a nested
; module load leaves the loader mid-file (observed: correct answers
; followed by a stray error and exit 1).  Loading always succeeds;
; the entry point checks before it emits anything, so the raise happens
; in an ordinary call that Sha256's adoption guard turns into "stay
; pure-x" -- correct, merely slower.
(def %jit-lib (ffi-dlopen () 1))
; libm, for the functions a form calls in it.  glibc keeps a library opened
; this way out of the process's own scope, so a name the process does not
; resolve is asked of this handle next.  Where there is no such file, as
; on macOS, whose process scope has libm's names, this is nil and is never
; asked.
(def %jit-libm (ffi-dlopen "libm.so.6" 1))
; %jit-missing itself is defined in asm.x -- see the note there; this file
; fills it in.
(def %jit-sym
  (fn (_ name)
    (def p (ffi-dlsym %jit-lib name))
    (when (null? p) (set! %jit-missing (pair name %jit-missing)))
    p))
; OPTIONAL (a true second argument) resolves WITHOUT %jit-sym's missing-symbol
; tracking: a helper newer than the core trampolines -- jit_buffer_last_char,
; jit_call_value -- is absent from an older JIT engine, and a miss recorded
; here would trip compile-asm's "JIT runtime unavailable" refusal for EVERY
; compile.  A 0 instead means only a compile that actually needs it raises
; and falls back, which is what the delimiter's %tower-asm ladder wants.
(def %jit-addr
  (fn (_ name . optional)
    (def p (if (null? optional) (%jit-sym name) (ffi-dlsym %jit-lib name)))
    (def q (if (null? p) (if (null? %jit-libm) () (ffi-dlsym %jit-libm name)) p))
    (if (null? q) 0 (ptr->int q))))
; --- These addresses are THIS PROCESS'S ALONE ---------------------------------
; Each is an INTEGER holding a dlsym result, and an integer names nothing: a
; state image carries it as it is, and a process that loads the image then
; emits calls to wherever the WRITER's process had jit_mkint.  A warm byte
; cache never reaches them -- a pour re-resolves every trampoline by name --
; which is how x-base loaded fine until its first cold compile after a load,
; which died with SIGBUS inside the analyser it had just emitted.  So each
; binding records its row as it is made, and one thunk among the transients
; (the transient rule, boot/reflect.x) clears the handle and every row's
; binding before the writer's walk, so the writer images them as nil; the
; recache hook remakes them from the rows, the handle with them, and the
; name table is read off the rows.
(def %jit-rows ())                 ; ((global name optional?) ...), newest first
(def %jit-bind!
  (fn (_ global name optional?)
    (do (set! %jit-rows (pair (list global name optional?) %jit-rows))
        (%jit-addr name optional?))))
;  A THUNK, NOT SYMBOLS: the writer clears a symbol in the child's root, and
; the handle and the rows' names live in this module's frame.  Each row's
; binding is cleared by a set! evaluated here, in the module's frame; the
; rows are read at run time, so every row made below is covered.
(image-transient!
  (fn (_)
    (do (set! %jit-lib ())
        (set! %jit-libm ())
        ((fn (self l)
           (if (null? l) ()
             (do (self (rest l))
                 (eval (list (lit set!) (first (first l)) ())))))
         %jit-rows))))
(def %jit-mkint    (%jit-bind! (lit %jit-mkint) "jit_mkint" #f))
(def %jit-mkpair   (%jit-bind! (lit %jit-mkpair) "jit_mkpair" #f))
(def %jit-firstobj (%jit-bind! (lit %jit-firstobj) "jit_firstobj" #f))
(def %jit-restobj  (%jit-bind! (lit %jit-restobj) "jit_restobj" #f))
(def %jit-atomint  (%jit-bind! (lit %jit-atomint) "jit_atomint" #f))
(def %jit-eval-arg (%jit-bind! (lit %jit-eval-arg) "jit_eval_arg" #f))
(def %jit-score-set (%jit-bind! (lit %jit-score-set) "jit_score_set" #f))
(def %jit-buffer-unread (%jit-bind! (lit %jit-buffer-unread) "jit_buffer_unread" #f))
(def %jit-buffer-len (%jit-bind! (lit %jit-buffer-len) "jit_buffer_len" #f))
; jit_buffer_last_char postdates the core trampolines, so an older JIT engine
; has the JIT but not this one symbol.  Resolve it WITHOUT %jit-sym's
; missing-symbol tracking: a miss recorded here would trip compile-asm's "JIT
; runtime unavailable" refusal (below) for EVERY compile, dropping even the
; numeric analysers to interpreted on an engine that is otherwise fully
; JIT-capable.  A 0 instead means only a compile that actually needs it raises
; -- at %emit-call! -- and falls back, which is what the delimiter's %tower-asm
; ladder wants.
(def %jit-buffer-last-char (%jit-bind! (lit %jit-buffer-last-char) "jit_buffer_last_char" #t))
; jit_score_label is newer still, and OPTIONAL for the same reason: only a
; state that declares a label needs it, and an engine without it must keep
; compiling every state that does not.
(def %jit-score-label (%jit-bind! (lit %jit-score-label) "jit_score_label" #t))
; jit_call_value is newer still, and OPTIONAL for the same reason: an
; engine with the JIT but not this symbol must keep compiling every form
; that does not need it.  A call through a computed head is the only form
; that does, and %asm-compile-callable-call refuses by name when the
; address is 0 -- an unresolved trampoline emitted as `blr 0` is the
; segfault-far-from-the-cause this file exists to refuse.
(def %jit-call-value (%jit-bind! (lit %jit-call-value) "jit_call_value" #t))
; The engine's pair type, the type word of every cell the function world
; registers on the root chain: the collector's mark descends only pairs of
; this type.  Data, not code, and OPTIONAL for the same reason as the two
; above; only the function world needs it.
(def %jit-pair-type (%jit-bind! (lit %jit-pair-type) "x_type_pair_obj" #t))
; libm's exp, tanh and erf, which (f-exp A), (f-tanh A) and (f-erf A) call,
; found in the process's scope or through %jit-libm.  OPTIONAL for
; the same reason: an engine whose process has no such symbol in reach
; keeps compiling every form that uses none of them.
(def %jit-libm-exp (%jit-bind! (lit %jit-libm-exp) "exp" #t))
(def %jit-libm-tanh (%jit-bind! (lit %jit-libm-tanh) "tanh" #t))
(def %jit-libm-erf (%jit-bind! (lit %jit-libm-erf) "erf" #t))

; The name each trampoline address came from.  A relocation record has to
; name the SYMBOL, not the address: the address is the very thing that is
; wrong in another process.  Built by reversing the lookups above rather
; than by threading a name through every %emit-call! call site -- the table
; is nine entries and consulted once per emitted call.  An unresolved
; optional trampoline is 0 and is left out, so 0 never matches a name.
; The name each trampoline address came from -- read off the rows, so the
; table never goes stale under a rebind.  A relocation record has to name the
; SYMBOL, not the address: the address is the very thing that is wrong in
; another process.  Eleven rows, consulted once per emitted call.  An
; unresolved optional trampoline is 0 and never matches a name.
(def %jit-name-of
  (fn (self addr)
    ((fn (walk rs)
       (if (null? rs) ()
         (if (if (= addr 0) #f (= (eval (first (first rs))) addr))
           (first (rest (first rs)))
           (walk (rest rs)))))
      %jit-rows)))
; After a load: the handle, then every address in the order it was made
; (rows are newest first), then the name table over the new addresses.
(image-recache-hook!
  (fn (_)
    (do (set! %jit-lib (ffi-dlopen () 1))
        (set! %jit-libm (ffi-dlopen "libm.so.6" 1))
        (set! %jit-missing ())
        ((fn (self l)
           (if (null? l) ()
             (do (self (rest l))
                 (eval (list (lit set!) (first (first l))
                         (list %jit-addr (first (rest (first l)))
                               (first (rest (rest (first l))))))))))
         %jit-rows))))

; Stack push/pop ride the per-arch asm-push!/asm-pop! FUNCTIONS: each
; backend owns its 16-byte discipline (arm64 pre/post-indexed str/ldr;
; x86-64 keeps rsp 16-aligned for SysV calls at any push depth), and the
; function form costs one call -- these bracket every binop, and routing
; them through the mnemonic dispatch tripled a big build's allocation.

; --- Emit helpers: call JIT runtime functions ---
; All use BLR x8. Preserves x19 (p_base), x20 (p_args).

(def %emit-call!
  (fn (_ asm addr)
    ; An unresolved OPTIONAL trampoline is address 0 (%jit-addr), and `blr 0`
    ; is a SIGSEGV arbitrarily far from the cause: x-python's compiled number
    ; states declared a label through jit_score_label on an engine that
    ; had no such symbol, and the first number token after the swap died.
    ; Refuse here, once, for every caller -- the compile raises, the caller's
    ; guard falls back, and the interpreted twin runs.
    (if (= addr 0)
      (Err raise 'state
        "asm-compile: this engine lacks a JIT symbol the form needs, so it cannot be compiled" ()))
    ; The immediate about to be emitted is a dlsym address -- per-process, so
    ; a relocation site.  Record where it lands before emitting it.
    (asm-reloc! asm (asm-pos asm) (lit trampoline) (%jit-name-of addr))
    (asm-load-imm64! asm x8 addr)
    (asm-emit! asm 'blr x8)))

; jit_firstobj(p): x0 = firstobj(x0)
(def %emit-firstobj!
  (fn (_ asm)
    (%emit-call! asm %jit-firstobj)))

; jit_restobj(p): x0 = restobj(x0)
(def %emit-restobj!
  (fn (_ asm)
    (%emit-call! asm %jit-restobj)))

; jit_atomint(p): x0 = atomint(x0) (raw integer)
(def %emit-atomint!
  (fn (_ asm)
    (%emit-call! asm %jit-atomint)))

; jit_mkint(base, value): x0 = boxed atom. Expects x1 = raw value.
(def %emit-mkint!
  (fn (_ asm)
    (asm-emit! asm 'mov x1 x0)     ; x1 = raw value
    (asm-emit! asm 'mov x0 x19)    ; x0 = p_base
    (%emit-call! asm %jit-mkint)))


; jit_eval_arg(base, expr): x0 = eval'd. Expects x0 = base, x1 = expr.
(def %emit-eval-arg!
  (fn (_ asm)
    (%emit-call! asm %jit-eval-arg)))

; --- Forward declarations ---
(def %asm-compile-expr ())
(def %asm-compile-param ())
(def %asm-compile-call ())
(def %asm-compile-binop ())
(def %asm-compile-mod ())
(def %asm-compile-match ())
(def %asm-compile-funcall ())
(def %asm-compile-callable-call ())
(def %asm-self-cell ())
; The name bound to the function being compiled (its self parameter).
; Only a call to THAT name is self-recursion; anything else is an
; unsupported form and must say so -- see %asm-compile-funcall.
(def %asm-self-name ())
; Analyser mode is declared, never inferred.
;
; Two calling worlds share this emitter: an integer function called from x
; (params arrive as unevaluated expressions and the result is boxed), and an
; analyse callback invoked from C's scoring loop (params arrive as live
; objects and the result is one).  Whether fvars are present does not tell
; them apart: a callee named at compile time is an fvar too (#603), so an
; integer function that calls another compiled function would read as an
; analyser -- its params would stop evaluating and its result would come back
; unboxed, silently wrong answers, which is the failure mode this file
; refuses everywhere else.
;
; asm-compile-cached (asm-cache.x, behind the compile-asm door) settles the
; mode at the door and hands it down: a
; compile that carries fvars declares it or refuses, and one with neither is
; an integer function.
(def %asm-analyser? #f)
; The third world: an OBJECT function called from x.  Its params evaluate
; as an integer function's do and then stay the x_obj_t* they evaluated to,
; and its result is returned as the object it is -- the shape of a guarded
; first: a pointer tested against nil and read through a trampoline, never
; a number.  Arithmetic and the ordered comparisons on a param refuse as
; they do in analyser mode; `=` against 0 is the nil test.  A value tested
; for truth is false when it is nil or the #f object, as it is in x: the
; door (asm-cache.x) hands this world the fvar %false, holding #f, and a
; test compares against it after the nil test.
;
; The arguments are evaluated in turn, and evaluating one runs x code that can
; collect, so the values evaluated before it must be where the collector sees
; them.  A function of two or more parameters keeps them in the function
; world's cells (below), linked onto the root chain: in (obj set! v (int+ i 1)
; (f i)) the index is a fresh integer, and f may collect.  A function of one
; parameter has no earlier value to keep and holds it in a raw slot.
(def %asm-object? #f)
; The object world's operative: a function called from x whose one
; parameter is its argument list as the call wrote it, unevaluated, as an
; (op args e ...) receives it.  (%eval x) evaluates one of those
; expressions in the caller's environment, which is the environment
; current when the call runs.  So a body chooses which arguments are
; evaluated, and when, and how many times.  Declared with the symbol
; operative, and %asm-object? holds as well: the parameter is an object
; and the result is returned as one.
(def %asm-operative? #f)
; The function world: a closure of the program compiled where it stands
; (x/tool/fn-compile rewrites its body into this world's forms).  Every
; value is an object, as in the object world, and %asm-object? holds.  Its
; parameters and its locals -- a (def NAME EXPR) anywhere in the body --
; each live in a CELL: a pair object built on the machine stack and linked
; into the base's root chain, the way the engine's own C frames register
; what they hold (x_heap_root_push), so a collect run by a function it calls
; keeps everything the frame holds.  A parameter list that ends in a name,
; (fn (self a . more) ...), makes that name the rest parameter: its cell
; holds the list of every argument after a's.  An argument the call does not pass
; leaves its parameter nil.
;
;   (%unbox X)            the raw word of integer object X
;   (%box W)              raw word W as an integer object
;   (%call-q T F A ...)   F applied to the values A ...: T is an fvar holding
;                         the call's template, ((lit ()) (lit ()) ...), one
;                         (lit x) for F and one for each A, which the code
;                         fills with the values and evaluates
;   (NAME T A ...)        a call of the function itself, NAME its self
;                         parameter: in tail position a jump, and otherwise
;                         a call through T of the fvar %self, the function
;                         object
;   (%type-is? X H)       H when X's type is named H, else nil: the test
;                         type? makes, H an fvar holding a type-name handle
;   %op-first %op-rest %op-unbox
;                         fvars: the expression evaluated in place of first,
;                         rest or %unbox when the operand is nil
;   %values               an fvar: the code object whose word says, for one
;                         entry, that the arguments are values (an apply)
;                         and not expressions (a call); see asm-fn-values
;
; A call reaches code that can collect, so every object live across one
; must be in a cell: the rewriter binds an operand to a local before a later
; operand makes a call, and the operands of a call make none.
(def %asm-function? #f)
(def %asm-cell-bytes 48)        ; a pair's five words, padded to 16
(def %asm-frame-bytes 16)       ; the saved chain head and its field cell
(def %asm-cell-offset
  (fn (_ k) (+ %asm-frame-bytes (* %asm-cell-bytes k))))
; Where cell k's first word, its value, sits.
(def %asm-cell-value-offset
  (fn (_ k) (+ (%asm-cell-offset k) (* %word-size %obj-meta-len))))
; The parameters of a rooted frame, which a tail self-call stores over; the
; cells hold these and then the locals (%asm-slots).  Set in the function
; world and for an object function whose parameters are in cells; () in a
; frame of raw slots.
(def %asm-fn-params ())
; The function world's rest parameter, the last of its parameters, or ():
; (fn (self a . r) ...) binds r to the list of every argument after a's.
(def %asm-fn-rest ())
; Where the base's slot vector keeps the routine NAME
; (engine/tools/contract/base-slots.x).
(def %asm-slot-position
  (fn (_ name)
    ((fn (self rows)
       (if (null? rows)
         (Err raise 'value (Str append "asm-compile: the base has no slot " (symbol->str name)) ())
         (if (eq? (first (rest (first rows))) name) (first (first rows)) (self (rest rows)))))
     %base-slots)))
; The fourth world: a ROUTINE the engine calls through a slot of the base's
; slot vector (engine/tools/contract/base-slots.x), declared (run TYPE ...),
; and held here as that declaration, () in every other world.  It has the
; engine's one signature, (base args), but args is not the prim ABI's list:
; it is a run of words, one a parameter, in order, with no self in front.  So
; parameter k is the word at args + 8k, loaded as it is: nothing evaluates it
; and nothing unboxes it, because the caller wrote the value itself -- an
; object pointer, a raw integer or a string pointer, as its TYPE says.  The
; rest is the object world: the result is returned as it is, a param typed
; object refuses arithmetic, and (first p) reads through the trampoline.  A
; self-call that returns would build the prim ABI's list, so it refuses; a
; tail self-call is a jump and compiles.
(def %asm-run ())
; In analyser mode the tokenizer protocol fixes the leading params: (self
; buffer score chr) -- buffer and score are x_obj_t*, chr is a raw character.
; A bare object param must load its POINTER, never unbox it: atomint on a
; buffer reads its first word as an integer, and the trampolines then
; dereference that.  These two names are the object params; in an object
; function every param is.
(def %asm-object-params ())
; The %asm-last-* facts this fills in live in asm.x -- see the note there.
(def %asm-memq
  (fn (self x xs)
    (if (null? xs) #f (if (eq? x (first xs)) #t (self x (rest xs))))))
(def %asm-label-counter 0)

; --- Parameter slots and the tail self-call ---
;
; An integer function evaluates each parameter ONCE, on entry, and pushes
; the raw word into a stack slot; x22 marks the slots' base.  A parameter
; read is then one load, where it was a walk of the argument list, an
; evaluation and an unbox at every use.  And a self-call in TAIL position
; is a jump: the new arguments are evaluated, stored over the slots, and
; control goes back to the top of the body -- no argument list, no boxed
; integers, no C frame.  A compiled loop is a loop: it runs as long as it
; needs, in constant stack and with no allocation.  A self-call that is not
; in tail position is a call, as before, and its callee gets slots of its
; own.
;
; Slot k of N sits at x22 + 16*(N-1-k): the slots are pushed in order, so
; the first is highest.  Temporaries pushed by the body sit below x22 and
; are balanced at every point a jump or a return happens.
;
; Analyser mode keeps the argument list: its parameters are objects the
; tokenizer protocol hands over as they are.  So does a function that
; CALLS one of its parameters ((%call p ...)): a callee must stay the
; object it arrived as, and a slot holds a raw word.

; Is the expression about to be compiled in tail position?  Read and
; cleared by %asm-compile-expr; set by the forms that pass tail position on.
(def %asm-tail #f)
; Tail position of the CALL form being compiled, for the handlers that
; %asm-compile-call dispatches to: do, match (and if) and the self-call.
(def %asm-in-tail #f)
; The parameters held in slots, in slot order, or () when the function
; reads them from its argument list.
(def %asm-slots ())
; The label at the top of the body, where a tail self-call jumps.
(def %asm-loop-label ())

; The byte offset of a slotted parameter from x22, or () if name is none.
(def %asm-slot-offset
  (fn (_ name)
    (def n (%length %asm-slots))
    ((fn (self ps k)
       (if (null? ps) ()
         (if (eq? name (first ps))
           ; In a rooted frame (the function world, or an object function
           ; whose parameters are in cells: %asm-fn-params is set) slot k is
           ; cell k, and its value is the cell's first word.
           (if (or %asm-function? (pair? %asm-fn-params))
             (%asm-cell-value-offset k)
             (* 16 (- (- n 1) k)))
           (self (rest ps) (+ k 1)))))
     %asm-slots 0)))

; Does expr call one of params through (%call p ...)?
(def %asm-calls-param?
  (fn (self e params)
    (if (not (pair? e)) #f
      (if (if (eq? (first e) '%call) (if (pair? (rest e)) (%asm-memq (first (rest e)) params) #f) #f)
        #t
        ((fn (any es)
           (if (pair? es) (if (self (first es) params) #t (any (rest es))) #f))
         e)))))

; Generate unique label names (for nested if/else)
(def %asm-genlabel
  (fn (_ prefix)
    (set! %asm-label-counter (+ %asm-label-counter 1))
    (str->sym (Str append prefix (%number->str %asm-label-counter)))))

; --- Code generation ---
; Convention: result always in x0 as a RAW INTEGER.
; x19 = p_base (callee-saved), x20 = p_args (callee-saved).
; All intermediate values are raw integers; boxing happens at the end.

(def %asm-gc-window 128)
(def %asm-gc-tick (pair 0 ()))
; Cached int prim (#335): the tick check runs per compiled expression.

; Emit code for an expression
(set! %asm-compile-expr
  (fn (_ asm expr params)
    (%set-first! %asm-gc-tick (+ (first %asm-gc-tick) 1))
    ; NOT WHILE A FILE IS LOADING.  A compile that runs during an include --
    ; the tower's own boot is one -- would collect with the include wrapper's
    ; frame and restore compound parked in the loader's C locals, where the
    ; collector cannot see them (x_eval_load; x-engine-c fix/load-roots).
    ; The wrapper then resumes into freed memory.  %include-dir-cell is the
    ; wrapper's own record of what is loading: nil means nothing is, and the
    ; window collect is safe; otherwise the entry's boot collect reclaims the
    ; burst once the include has returned (lib/xe.x).
    (when (and (= 0 (int% (first %asm-gc-tick) %asm-gc-window))
               (eq? (first %include-dir-cell) ()))
      (Heap collect))
    ; Tail position is this expression's alone: nothing it compiles inside
    ; itself inherits it unless a form passes it on.
    (def tail %asm-tail)
    (set! %asm-tail #f)
    (match
      ((null? expr) (asm-emit! asm 'mov x0 (imm 0)))   ; nil = NULL = 0
      ((number? expr)
        ; `mov Xd, #imm` is MOVZ: 16 bits, and the encoder MASKS the rest
        ; away (& val 65535) -- so a literal above 65535 silently compiled
        ; to a wrong constant ((+ x 100000) computed x + 34464, no error).
        ; Anything that does not fit takes the MOVZ+MOVK sequence instead;
        ; negatives too, whose two's complement needs all four halfwords.
        (if (and (>= expr 0) (<= expr 65535))
          (asm-emit! asm 'mov x0 (imm expr))
          (asm-load-imm64! asm x0 expr)))
      ((symbol? expr) (%asm-compile-param asm expr params))
      ((pair? expr) (do (set! %asm-in-tail tail) (%asm-compile-call asm expr params)))
      (#t (Err raise 'value (Str append "asm-compile: unsupported: " (io-write-to-str expr)) ())))))

; Compile parameter access from x-lang args list
; p_args = (self arg0 arg1 ...) — walk rest N+1 times, first, eval, atomint.
; If symbol is a free variable (fvar), load its pointer as a 64-bit immediate.
;
; TWO MODES, because a parameter is one of two things.  An arithmetic operand wants
; the raw machine word, so the default unboxes with atomint.  An OBJECT operand
; -- the score and buffer an analyse callback receives -- must stay a pointer:
; atomint on a buffer reads its first word as an integer, and jit_score_set
; then dereferences that garbage.  That is exactly what killed every compiled
; analyser while plain integer functions worked, and the %score-set emitter's
; own comment ("score and buffer are x_obj_t*") had promised the object case
; all along without the loader implementing it.
(set! %asm-compile-param
  (fn (_ asm name params . %mode)
    (def unbox
      (if (null? %mode) (not (%asm-memq name %asm-object-params)) (first %mode)))
    (def %find
      (fn (self ps idx)
        (if (null? ps)
          (Err raise 'value (Str append "asm-compile: unbound: " (symbol->str name)) ())
          (if (eq? name (first ps)) idx (self (rest ps) (int+ idx 1))))))
    ; THE SELF PARAM IS ARG SLOT 0.  A looping analyser state must RETURN
    ; ITSELF -- the tokenizer's replace-analyser protocol loops by handing the
    ; same handler back -- and an fvar cannot self-reference (the pointer does
    ; not exist until the compile finishes).  But in the prim ABI the callee
    ; sits in its own argument list: p_args is (fn arg0 ...), so the fn's own
    ; self-name resolves as firstobj of the args, no eval, no unbox -- exactly
    ; the object the protocol wants back.  Analyser mode only: an integer
    ; function returning its own prim would be unboxed into nonsense, and no
    ; integer function has a reason to name its self param.
    (if (if %asm-analyser?
          (if (not (null? %asm-self-name)) (eq? name %asm-self-name) #f)
          #f)
      (do
        (asm-emit! asm 'mov x0 x20)
        (%emit-firstobj! asm))
    (do
    ; Check fvars first (before params, since fvar symbols may shadow)
    (def fv-entry (compile-fvar-lookup name))
    (def slot (if (null? fv-entry) (%asm-slot-offset name) ()))
    (if (not (null? slot))
      ; A slotted parameter: its raw word, loaded.  Never an object in an
      ; analyser: a function whose parameter must stay one is not slotted.
      ; An object function's slots hold the pointers its params evaluated
      ; to, and a read is the same load.
      (if (or unbox %asm-object?)
        (asm-emit! asm (lit ldr) x0 (mem x22 slot))
        (Err raise 'state (Str append "asm-compile: slotted parameter used as an object: " (symbol->str name)) ()))
    (if (not (null? fv-entry))
      ; Load fvar pointer as raw 64-bit immediate
      (let ((val (rest fv-entry)))
        (if (null? val)
          (asm-emit! asm 'mov x0 (imm 0))
          (do
            ; An fvar is baked as its object's ADDRESS: per-process, and the
            ; name is what identifies it again elsewhere.
            (asm-reloc! asm (asm-pos asm) (lit fvar) name)
            (asm-load-imm64! asm x0 (ptr->int (obj->ptr val))))))
      ; Not a fvar: load from params
      (let ((idx (%find params 0)))
      ; A routine's parameter is word idx of its argument run, as it is.
      (if (not (null? %asm-run))
        (asm-emit! asm (lit ldr) x0 (mem x20 (* %word-size idx)))
      ; An operative's one parameter is its argument list: the call list
      ; after the callee, nothing evaluated.
      (if %asm-operative?
        (do (asm-emit! asm 'mov x0 x20)
            (%emit-restobj! asm))
      (do
        (asm-emit! asm 'mov x0 x20)
        (def %skip
          (fn (self n)
            (unless (< n 0)
              (do (%emit-restobj! asm) (self (- n 1))))))
        (%skip idx)
        (%emit-firstobj! asm)
        ; THE CALLING WORLDS, discriminated by the mode the compile declares
        ; (%asm-analyser? and %asm-object?, above) rather than by whether
        ; fvars happen to be present.
        ;
        ; An integer function is called from x, and the prim ABI hands the
        ; callee UNEVALUATED argument expressions -- so its params must
        ; eval-arg, then unbox.  An object function evaluates the same way
        ; and keeps the pointer.  An analyse callback is invoked from C's
        ; scoring loop with LIVE VALUES built on the C stack: typeless satoms
        ; and spair chains the evaluator was never meant to see.  Evaluating
        ; one is undefined -- measured as an allocation spin that ends at the
        ; ceiling -- and unnecessary, because they are already values.  So in
        ; analyser mode nothing evals: an unboxed param (chr) reads its raw
        ; word straight off the atom, and an object param (score, buffer)
        ; stays the pointer it arrived as.
        (if %asm-analyser?
          (when unbox (%emit-atomint! asm))
          (do
            (asm-emit! asm 'mov x1 x0)
            (asm-emit! asm 'mov x0 x19)
            (%emit-eval-arg! asm)
            (when unbox (%emit-atomint! asm))))))))))))))

; --- Truth -------------------------------------------------------------------
; A test is false on 0, which is nil and an integer function's zero.  In the
; object world it is also false on the #f object, whose address the door
; hands over as the fvar %false; a world without that fvar tests 0 alone.
; x1 is the scratch the comparison takes: the value under test stays in x0.
(def %asm-false-entry
  (fn (_)
    (if %asm-object? (compile-fvar-lookup (lit %false)) ())))

(def %asm-load-false!
  (fn (_ asm entry)
    (asm-reloc! asm (asm-pos asm) (lit fvar) (lit %false))
    (asm-load-imm64! asm x1 (ptr->int (obj->ptr (rest entry))))))

; Branch to LBL when x0 is false.
(def %asm-branch-false!
  (fn (_ asm lbl)
    (def entry (%asm-false-entry))
    (asm-emit! asm 'cbz x0 (label lbl))
    (unless (null? entry)
      (do (%asm-load-false! asm entry)
          (asm-emit! asm 'cmp x0 x1)
          (asm-emit! asm 'b/eq (label lbl))))))

; Branch to LBL when x0 is true.
(def %asm-branch-true!
  (fn (_ asm lbl)
    (def entry (%asm-false-entry))
    (if (null? entry)
      (asm-emit! asm 'cbnz x0 (label lbl))
      (let ((lbl-false (%asm-genlabel "%false")))
        (asm-emit! asm 'cbz x0 (label lbl-false))
        (%asm-load-false! asm entry)
        (asm-emit! asm 'cmp x0 x1)
        (asm-emit! asm 'b/ne (label lbl))
        (asm-label! asm lbl-false)))))

; Compile (or a b ...): short-circuit, returns the first true value, or the
; last value when none is.  The last operand is in the tail position the or
; is in.
(def %asm-compile-or
  (fn (_ asm args params)
    (def tail %asm-in-tail)
    (def lbl-end (%asm-genlabel "%or_end"))
    (if (null? (rest args)) (set! %asm-tail tail) ())
    (%asm-compile-expr asm (first args) params)
    (def %or-rest
      (fn (self as)
        (unless (null? as)
          (do
            (%asm-branch-true! asm lbl-end)
            (if (null? (rest as)) (set! %asm-tail tail) ())
            (%asm-compile-expr asm (first as) params)
            (self (rest as))))))
    (%or-rest (rest args))
    (asm-label! asm lbl-end)))

; Compile (and a b ...): short-circuit, returns the first false value, or the
; last value when none is.  The last operand is in the tail position the and
; is in.
(def %asm-compile-and
  (fn (_ asm args params)
    (def tail %asm-in-tail)
    (def lbl-end (%asm-genlabel "%and_end"))
    (if (null? (rest args)) (set! %asm-tail tail) ())
    (%asm-compile-expr asm (first args) params)
    (def %and-rest
      (fn (self as)
        (unless (null? as)
          (do
            (%asm-branch-false! asm lbl-end)
            (if (null? (rest as)) (set! %asm-tail tail) ())
            (%asm-compile-expr asm (first as) params)
            (self (rest as))))))
    (%and-rest (rest args))
    (asm-label! asm lbl-end)))

; Compile (not x): 0 -> 1, nonzero -> 0
(def %asm-compile-not
  (fn (_ asm args params)
    (def lbl-zero (%asm-genlabel "%not_z"))
    (def lbl-end  (%asm-genlabel "%not_e"))
    (%asm-compile-expr asm (first args) params)
    (asm-emit! asm 'cbz x0 (label lbl-zero))
    (asm-emit! asm 'mov x0 (imm 0))
    (asm-emit! asm 'b (label lbl-end))
    (asm-label! asm lbl-zero)
    (asm-emit! asm 'mov x0 (imm 1))
    (asm-label! asm lbl-end)))


; --- Leaves straight into a register ----------------------------------
; A form of two operands holds the first on the stack while the second is
; compiled into x0.  A second operand that is a LEAF -- a literal, or a
; parameter in a slot -- touches no register but the one it is loaded into,
; so it goes straight there and the push and pop are not emitted.  A loop's
; steps are mostly such forms, (+ i 8), (< i n), (%mem-ref-at a 0).

; Can expr be loaded into a register other than x0 by %asm-leaf-to!?
(def %asm-leaf?
  (fn (_ expr)
    (match
      ((number? expr) #t)
      ((symbol? expr)
        (if %asm-analyser? #f
          (if (not (null? (compile-fvar-lookup expr))) #f
            (if (null? (%asm-slot-offset expr)) #f
              (or %asm-object? (not (%asm-memq expr %asm-object-params)))))))
      (#t #f))))

; Load leaf expr into register reg, as %asm-compile-expr would into x0.
(def %asm-leaf-to!
  (fn (_ asm expr reg)
    (set! %asm-tail #f)
    (if (number? expr)
      (if (and (>= expr 0) (<= expr 65535))
        (asm-emit! asm 'mov reg (imm expr))
        (asm-load-imm64! asm reg expr))
      (asm-emit! asm (lit ldr) reg (mem x22 (%asm-slot-offset expr))))))

; With the first operand's value in x0: the second's into x1, x0 kept.
(def %asm-second-to-x1!
  (fn (_ asm expr params)
    (if (%asm-leaf? expr)
      (%asm-leaf-to! asm expr x1)
      (do (asm-push! asm x0)
          (%asm-compile-expr asm expr params)
          (asm-emit! asm 'mov x1 x0)
          (asm-pop! asm x0)))))

; --- Scratch memory: the JIT's state mechanism -------------------------
; The compiler keeps every value in x0 as a raw integer, so an
; expression cannot hold state across steps.  These two forms give it
; state WITHOUT a register allocator: the caller passes a raw address
; (an integer -- obtained x-lang-side from a string's data pointer), and
; slots are addressed by a CONSTANT word index, so each access is one
; instruction against the already-encoded scaled-offset ldr/str.
;
;   (%mem-ref  ADDR-EXPR INDEX)        -> word at ADDR[INDEX]
;   (%mem-set! ADDR-EXPR INDEX VALUE)  -> stores, yields VALUE
;
; INDEX is a literal, 0..4095 words, scaled by the word.  No bounds
; check exists and none is possible -- this is the raw-pointer layer,
; the same trust model as (obj ref); the caller owns the buffer.
(def %asm-mem-offset
  (fn (_ idx)
    (if (not (number? idx))
      (Err raise 'value "asm-compile: %mem index must be a literal" ()))
    (if (or (< idx 0) (> idx 4095))
      (Err raise 'value "asm-compile: %mem index out of range (0..4095)" ()))
    (* idx %word-size)))

(def %asm-compile-mem-ref
  (fn (_ asm args params)
    (%asm-compile-expr asm (first args) params)      ; x0 = base address
    (asm-emit! asm (lit ldr) x0 (mem 0 (%asm-mem-offset (first (rest args)))))))

(def %asm-compile-mem-set
  (fn (_ asm args params)
    (def %off (%asm-mem-offset (first (rest args))))
    (%asm-compile-expr asm (first args) params)      ; base
    (%asm-second-to-x1! asm (first (rest (rest args))) params) ; value
    (asm-emit! asm (lit str) x1 (mem 0 %off))
    (asm-emit! asm 'mov x0 x1)))                     ; yield the value

; --- Variable-index scratch access ------------------------------------
; The constant-index forms above cover fixed slots; these take the index
; as an EXPRESSION, which is what a loop needs (K[t], W[t & 15]) -- and
; a loop is what keeps a generated body small enough to compile.  No new
; encoding: scale the index by the word with lslv, add it to the base, then the
; same ldr/str at offset 0.
;
;   (%mem-ref-at  ADDR IDX)        -> word at ADDR[IDX]
;   (%mem-set-at! ADDR IDX VALUE)  -> stores, yields VALUE
;
; Unchecked, like the constant-index pair: the caller owns the buffer.
(def %asm-emit-scale-index!
  (fn (_ asm)
    ; x0 = index -> x1 = index * the word
    (asm-emit! asm 'mov x2 (imm (if (= %word-size 8) 3 2)))
    (asm-emit! asm 'lslv x0 x0 x2)
    (asm-emit! asm 'mov x1 x0)))

; An index that is a literal is folded into the load's or store's offset
; while that offset is within the 4095 bytes every backend encodes.
(def %asm-literal-index?
  (fn (_ idx) (if (number? idx) (and (>= idx 0) (<= (* idx %word-size) 4095)) #f)))

; x0 = the base, then the address of word IDX past it in x0 and the
; offset left to the load or store: IDX's when it is a literal, else 0.
(def %asm-emit-index-address!
  (fn (_ asm base idx params)
    (%asm-compile-expr asm base params)                  ; base
    (match
      ((%asm-literal-index? idx) (* idx %word-size))
      ((%asm-leaf? idx)
        (do (%asm-leaf-to! asm idx x1)
            (asm-emit! asm 'mov x2 (imm (if (= %word-size 8) 3 2)))
            (asm-emit! asm 'lslv x1 x1 x2)
            (asm-emit! asm 'add x0 x0 x1)
            0))
      (#t
        (do (asm-push! asm x0)
            (%asm-compile-expr asm idx params)           ; index
            (%asm-emit-scale-index! asm)                 ; x1 = index*word
            (asm-pop! asm x0)                            ; x0 = base
            (asm-emit! asm 'add x0 x0 x1)
            0)))))

(def %asm-compile-mem-ref-at
  (fn (_ asm args params)
    (def off (%asm-emit-index-address! asm (first args) (first (rest args)) params))
    (asm-emit! asm (lit ldr) x0 (mem 0 off))))

(def %asm-compile-mem-set-at
  (fn (_ asm args params)
    (def off (%asm-emit-index-address! asm (first args) (first (rest args)) params))
    (%asm-second-to-x1! asm (first (rest (rest args))) params) ; value
    (asm-emit! asm (lit str) x1 (mem 0 off))
    (asm-emit! asm 'mov x0 x1)))                         ; yield the value

; --- Byte-width scratch access -----------------------------------------
; The word-scratch functions above address the JIT's own scratch state; these
; read and write BYTES, which is what a compiled function needs
; to consume input that arrives as a string's data pointer (a digest's
; message, a codec's buffer).  Same trust model, same arrangement, two
; differences: the index counts bytes (imm12 unscaled, 0..4095; no *8),
; and the width is one byte -- LDRB zero-extends into the value, STRB
; stores the value's LOW byte and ignores the rest, so a store yields
; the full value it was given, not the truncated byte.
;
;   (%mem-byte-ref     ADDR INDEX)        (%mem-byte-ref-at  ADDR IDX-EXPR)
;   (%mem-byte-set!    ADDR INDEX VALUE)  (%mem-byte-set-at! ADDR IDX-EXPR VALUE)
(def %asm-mem-byte-offset
  (fn (_ idx)
    (if (not (number? idx))
      (Err raise 'value "asm-compile: %mem-byte index must be a literal" ()))
    (if (or (< idx 0) (> idx 4095))
      (Err raise 'value "asm-compile: %mem-byte index out of range (0..4095)" ()))
    idx))

(def %asm-compile-mem-byte-ref
  (fn (_ asm args params)
    (%asm-compile-expr asm (first args) params)      ; x0 = base address
    (asm-emit! asm (lit ldrb) x0 (mem 0 (%asm-mem-byte-offset (first (rest args)))))))

(def %asm-compile-mem-byte-set
  (fn (_ asm args params)
    (def %off (%asm-mem-byte-offset (first (rest args))))
    (%asm-compile-expr asm (first args) params)      ; base
    (%asm-second-to-x1! asm (first (rest (rest args))) params) ; value
    (asm-emit! asm (lit strb) x1 (mem 0 %off))
    (asm-emit! asm 'mov x0 x1)))                     ; yield the value

(def %asm-compile-mem-byte-ref-at
  (fn (_ asm args params)
    (%asm-compile-expr asm (first args) params)          ; base
    (%asm-second-to-x1! asm (first (rest args)) params)  ; index (bytes), no scaling
    (asm-emit! asm 'add x0 x0 x1)
    (asm-emit! asm (lit ldrb) x0 (mem 0 0))))

(def %asm-compile-mem-byte-set-at
  (fn (_ asm args params)
    (%asm-compile-expr asm (first args) params)          ; base
    (%asm-second-to-x1! asm (first (rest args)) params)  ; index (bytes), no scaling
    (asm-emit! asm 'add x0 x0 x1)                        ; x0 = address
    (%asm-second-to-x1! asm (first (rest (rest args))) params) ; x1 = value
    (asm-emit! asm (lit strb) x1 (mem 0 0))
    (asm-emit! asm 'mov x0 x1)))                         ; yield the value

; Compile (do a b ...) and (%seq a b ...), which are one form: evaluate each
; in order, result is the last.  Any number of forms; none yields nil.
(def %asm-compile-do
  (fn (_ asm args params)
    ; The last form is in the tail position the do is in.
    (def tail %asm-in-tail)
    (if (null? args)
      (asm-emit! asm 'mov x0 (imm 0))
      (let ()
        (def %go
          (fn (self as)
            (do
              (if (null? (rest as)) (set! %asm-tail tail) ())
              (%asm-compile-expr asm (first as) params)
              (unless (null? (rest as)) (self (rest as))))))
        (%go args)))))

; Compile (%score-set score sign buffer): jit_score_set(score, sign, buffer)
; score and buffer are x_obj_t* (fvars or params), sign is raw int
(def %asm-compile-score-set
  (fn (_ asm args params)
    ; Eval score -> push (OBJECT: jit_score_set writes through it; a symbol
    ; loads via the no-unbox param mode, anything else the generic path)
    (if (symbol? (first args))
      (%asm-compile-param asm (first args) params #f)
      (%asm-compile-expr asm (first args) params))
    (asm-push! asm x0)
    ; Eval buffer -> push (OBJECT: jit_score_set reads its length)
    (if (symbol? (first (rest (rest args))))
      (%asm-compile-param asm (first (rest (rest args))) params #f)
      (%asm-compile-expr asm (first (rest (rest args))) params))
    (asm-push! asm x0)
    ; sign is a literal number
    (def sign-val (first (rest args)))
    ; Call jit_score_set(score, sign, buffer)
    (asm-pop! asm x0)                   ; x0 = buffer
    (asm-emit! asm 'mov x2 x0)           ; x2 = buffer
    (asm-pop! asm x0)                   ; x0 = score
    ; SIGN -1 IS THE COMMON CASE and mov-immediate cannot hold it: MOVZ
    ; zero-extends 16 bits, so (imm -1) reached the register as 65535 and
    ; every negative (discard) score-set scored POSITIVE 65535*len -- one
    ; giant accepted token swallowing the tail (lldb: x1 = 0xffff at
    ; jit_score_set, one call for a whole multi-token input).  The general
    ; constant emitter already routes negatives through the 64-bit load;
    ; the sign must too.
    (if (and (>= sign-val 0) (<= sign-val 65535))
      (asm-emit! asm 'mov x1 (imm sign-val))
      (asm-load-imm64! asm x1 sign-val))  ; x1 = sign
    (%emit-call! asm %jit-score-set)))

; Compile (%score-label! score label): jit_score_label(score, label).  The
; score is an OBJECT, loaded the way %score-set loads it; the label is a
; literal integer, like the sign, and lands in x1 the same way.
(def %asm-compile-score-label
  (fn (_ asm args params)
    ; Refuse BY NAME when this engine has no jit_score_label (the bind is
    ; optional, so the address is 0), the way %asm-compile-callable-call does
    ; for jit_call_value: a bundle probes the lane by compiling exactly this
    ; form, and must hear no rather than get a state that calls address 0.
    (if (= %jit-score-label 0)
      (Err raise 'state
        (Str append "asm-compile: this engine has no jit_score_label, so "
          "a state that declares a label cannot be compiled") ()))
    (if (symbol? (first args))
      (%asm-compile-param asm (first args) params #f)
      (%asm-compile-expr asm (first args) params))
    (def label-val (first (rest args)))
    (if (and (>= label-val 0) (<= label-val 65535))
      (asm-emit! asm 'mov x1 (imm label-val))
      (asm-load-imm64! asm x1 label-val))   ; x1 = label
    (%emit-call! asm %jit-score-label)))

; Compile a unary buffer call -- (%buffer-unread b), (%buffer-len b),
; (%buffer-last-char b): eval the single buffer argument into x0, then call
; the given jit_buffer_* trampoline.  One pattern, three (and counting)
; call sites that differ only in which trampoline they end on.
(def %asm-compile-buffer-op
  (fn (_ asm args params jit-fn)
    (if (symbol? (first args))
      (%asm-compile-param asm (first args) params #f)
      (%asm-compile-expr asm (first args) params))
    (%emit-call! asm jit-fn)))

; Compile standalone comparison: (= a b) -> 1 or 0
(def %asm-compile-cmp
  (fn (_ asm cond-insn args params)
    (def lbl-true (%asm-genlabel "%cmp_t"))
    (def lbl-end  (%asm-genlabel "%cmp_e"))
    (%asm-compile-expr asm (first args) params)
    (%asm-second-to-x1! asm (first (rest args)) params)
    (asm-emit! asm 'cmp x0 x1)
    (asm-emit! asm cond-insn (label lbl-true))
    (asm-emit! asm 'mov x0 (imm 0))
    (asm-emit! asm 'b (label lbl-end))
    (asm-label! asm lbl-true)
    (asm-emit! asm 'mov x0 (imm 1))
    (asm-label! asm lbl-end)))

; The bitwise/shift operators: op -> the ARM64 instruction its two operands
; feed.  A TABLE, not more if-nesting -- the chain below is already
; twenty deep, and these all share the binop arrangement (both operands to
; registers, one instruction).  Shifts take a register amount (LSLV/
; ASRV), so a shift by an expression works like any other operand.
;
; `>>` is ASRV, not LSRV: the interpreter's `>>` is C's on a signed
; word, so it sign-extends -- (>> -16 2) is -4.  A logical shift here
; would answer 4611686018427387900 and disagree with the interpreted
; definition of the same function, which is the one contract the JIT
; has.  On the masked non-negative values a digest loop shifts, the
; two are identical anyway.
(def %asm-bitwise-ops
  (list (pair '&  'and)
        (pair '|  'orr)
        (pair '^  'eor)
        (pair '<< 'lslv)
        (pair '>> 'asrv)))

; An object param is not a number.
;
; In analyser mode the leading one or two params are x_obj_t* (%asm-object-
; params, above): the tokenizer builds them on the C stack and they reach the
; trampolines as the pointers they are.  An integer function's params are
; numbers.  The mode the compile declares tells the two apart.
;
; Arithmetic, a shift or an ordered comparison on an object param is not
; something an analyser means: every state in the tower and in the bundles uses
; its object params as trampoline arguments and nothing else.  In an integer
; function declared as an analyser it is often the first thing the body does, and
; the result is a wrong answer rather than an error -- the param is ordered as a
; pointer, the branch is taken on that, and an unboxed result hands the caller
; one of its own arguments.  So it refuses at generation, names the parameter,
; and names the declaration that makes the compile an integer function.
;
; The ops checked are the ones whose operands are raw integers and nothing else:
; arithmetic, the bitwise operators and the ordered comparisons each put two
; operands in registers for one instruction that reads them as numbers.  `=`,
; `not`, `and` and `or` are absent deliberately -- they test a word for equality
; or for truth, and on a pointer both are meaningful, as (= buffer ()) is.  The
; set is a literal: the reader builds it once, and a name for it is another
; top-level %-global.
(def %asm-check-int-operands
  (fn (_ op args)
    (when (%asm-memq op '(+ - * / % & | ^ << >> ~ < > <= >= f+ f- f* f/ f< f= f-sqrt f-exp f-tanh f-erf i->f f->i))
      ((fn (self as)
         (unless (null? as)
           (do
             (when (%asm-memq (first as) %asm-object-params)
               (Err raise 'value
                 (Str append "asm-compile: " (symbol->str op)
                   " cannot take the object parameter " (symbol->str (first as))
                   " as an operand: this compile is in "
                   (match ((not (null? %asm-run)) "run") (%asm-object? "object") (#t "analyser"))
                   " mode, where that parameter is an x_obj_t* and not a "
                   "number.  Pass #f as compile-asm's third argument for an "
                   "ordinary integer function.") ()))
             (self (rest as)))))
       args))))

; A state reaches another through a cell.
;
; An fvar is baked as its object's address, so a state is given the states it
; hands to when it is made, and two states that hand to each other cannot both
; be: whichever compiles first has nothing to name.  (first CELL) and
; (rest CELL) break the circle.  CELL is an fvar holding a pair, the code
; reads the pair when it RUNS, and what the pair holds is set once every state
; exists:
;
;   (def cell (pair () ()))
;   (def a (compile-asm '(fn (me buffer score chr) ... (first to-b) ...)
;                       (list (pair 'to-b cell)) #t))
;   (def b (compile-asm '(fn (me buffer score chr) ... a ...)
;                       (list (pair 'a a)) #t))
;   (%set-first! cell b)
;
; The cell is an object of the heap, so the collector reaches the state it
; holds through it, where it cannot see an address baked into code: a caller
; that roots the cell has rooted the state.
;
; The operand is an object and nothing else: an fvar, an object parameter, or
; another (first ...) or (rest ...).  A number there would be dereferenced, and
; so would nil, so each refuses at generation.  Analyser and object mode, where a
; result is an object: an integer function would box the pointer as a number.
(def %asm-object-operand?
  (fn (_ e)
    (match
      ; Every value of the function world is an object.
      (%asm-function? (not (number? e)))
      ((pair? e) (if (eq? (first e) 'first) #t (eq? (first e) 'rest)))
      ((not (symbol? e)) #f)
      ((%asm-memq e %asm-object-params) #t)
      (#t (not (null? (compile-fvar-lookup e)))))))

(def %asm-nil-fvar?
  (fn (_ e)
    (match
      ((not (symbol? e)) #f)
      ((null? (compile-fvar-lookup e)) #f)
      (#t (null? (rest (compile-fvar-lookup e)))))))

(def %asm-compile-object-field
  (fn (_ asm op args params field)
    (def operand (first args))
    (match
      ((not (or %asm-analyser? %asm-object?))
        (Err raise 'value
          (Str append "asm-compile: " (symbol->str op)
            " reads an object, and this compile is an integer function, whose "
            "result is a number.  Pass #t as compile-asm's third argument for "
            "an analyser, or the symbol object for an object function.") ()))
      ((not (%asm-object-operand? operand))
        (Err raise 'value
          (Str append "asm-compile: " (symbol->str op) " cannot take "
            (if (symbol? operand) (symbol->str operand) (io-write-to-str operand))
            " as its operand: it reads an object, which "
            "is an fvar, an object parameter, or another first or rest.") ()))
      ((%asm-nil-fvar? operand)
        (Err raise 'value
          (Str append "asm-compile: " (symbol->str op) " cannot take the fvar "
            (symbol->str operand) ", which holds nil: bind it to the pair the "
            "code is to read.") ()))
      (#t
        (do
          ; A form operand goes through %asm-compile-expr, which clears tail
          ; position: the field is read from its value, so a call the operand
          ; ends with is no tail call.
          (if (pair? operand)
            (%asm-compile-expr asm operand params)
            (%asm-compile-param asm operand params #f))
          (if %asm-function?
            (%asm-emit-nil-guard! asm
              (if (eq? op (lit first)) (lit %op-first) (lit %op-rest))
              (fn (_) (%emit-call! asm field)))
            (%emit-call! asm field)))))))

; --- The function world's forms ----------------------------------------------

; Load the object fvar NAME holds into REG.
(def %asm-load-fvar!
  (fn (_ asm reg name)
    (def entry (compile-fvar-lookup name))
    (if (null? entry)
      (Err raise 'value (Str append "asm-compile: the function world needs the fvar " (symbol->str name)) ()))
    (if (null? (rest entry))
      (asm-emit! asm 'mov reg (imm 0))
      (do (asm-reloc! asm (asm-pos asm) (lit fvar) name)
          (asm-load-imm64! asm reg (ptr->int (obj->ptr (rest entry))))))))

; Does E make a call: a %call-q, or a call of the function itself?  Either
; runs code that can collect.
(def %asm-fn-calls?
  (fn (self e)
    (match
      ((not (pair? e)) #f)
      ((eq? (first e) (lit %call-q)) #t)
      ((eq? (first e) %asm-self-name) #t)
      (#t ((fn (each l)
             (match
               ((not (pair? l)) #f)
               ((self (first l)) #t)
               (#t (each (rest l)))))
           e)))))

; The operands of a form that holds values in registers and on the machine
; stack while it evaluates the next make no call: a collect there would free
; a value held nowhere the collector looks.  The rewriter binds each such
; operand to a local, whose cell roots it.
(def %asm-fn-check-operands!
  (fn (_ op args)
    (%for-each
      (fn (_ a)
        ; A number here is a raw word, and a value is an object.
        (when (number? a)
          (Err raise 'value
            (Str append "asm-compile: an operand of " (%asm-form-name op)
              " is a raw number, where a value is an object: "
              (io-write-to-str a)) ()))
        (when (%asm-fn-calls? a)
          (Err raise 'value
            (Str append "asm-compile: an operand of " (%asm-form-name op)
              " makes a call, which can collect; bind it to a local first: "
              (io-write-to-str a)) ())))
      args)))

; The locals of a function world body: the NAME of each (def NAME EXPR) in
; it, in the order they first appear, less the parameters.
(def %asm-fn-locals
  (fn (_ body params)
    (def acc (pair () ()))
    ((fn (walk e)
       (when (pair? e)
         (do
           (when (and (eq? (first e) (lit def)) (pair? (rest e))
                      (symbol? (first (rest e)))
                      (not (%asm-memq (first (rest e)) params))
                      (not (%asm-memq (first (rest e)) (first acc))))
             (%set-first! acc (pair (first (rest e)) (first acc))))
           ((fn (each l)
              (when (pair? l) (do (walk (first l)) (each (rest l)))))
            e))))
     body)
    ((fn (rev l out) (if (null? l) out (rev (rest l) (pair (first l) out))))
     (first acc) ())))

; x0 = the value of a call through the template TEMPLATE, an fvar holding a
; list ((lit ()) (lit ()) ...) with one (lit x) for the callee and one for
; each argument.  Each emitter leaves one value in x0, and the value is
; stored as the x of its (lit x), in order: a callee evaluates the operands
; it is given, so each is handed over quoted, the callee as well, since a
; closure is a pair and evaluated it would be a call.  Then the template is
; evaluated.  A list the evaluator reads as a call is a list pair, which
; carries meta words the JIT's pair helper does not make, so the list is
; made once, where the call site is written, and filled where it runs.  An
; applicative has evaluated every operand before its body runs, so a call
; made from the body that fills the same template again finds it free.
; After the call each x is nil again: a template holds no value past its
; call, so it keeps no object alive and a state image of the code carries
; none, a raw pointer among them.
;
; In tail position (TAIL) the call is the evaluator's to make, as an
; interpreted tail call is: the filled template is left in the base's
; tco-expr cell, whose address unit 3 of %values holds, and the function
; answers nil; whoever called it makes the call in its place (the evaluator's
; trampoline, or the apply routine, x/tool/fn-compile), so a chain of tail
; calls runs in constant stack.  The template keeps its values until its
; site is filled again: x/tool/fn-compile empties every template before an
; image is written.  Unit 3 is 0 until this process has armed it, and then
; the call is made here.
(def %asm-emit-quoted-call!
  (fn (_ asm template emitters tail)
    (def lit-x (* %word-size %obj-meta-len))
    (def next (* %word-size (+ %obj-meta-len 1)))
    ((fn (self es i)
       (unless (null? es)
         (do ((first es))
             (%asm-load-fvar! asm x1 template)
             ((fn (skip n) (when (> n 0) (do (asm-emit! asm (lit ldr) x1 (mem x1 next)) (skip (- n 1)))))
              i)
             (asm-emit! asm (lit ldr) x1 (mem x1 lit-x))   ; (lit x)
             (asm-emit! asm (lit ldr) x1 (mem x1 next))    ; (x)
             (asm-emit! asm (lit str) x0 (mem x1 lit-x))
             (self (rest es) (+ i 1)))))
     emitters 0)
    (def lbl-end (%asm-genlabel "%qce"))
    (when (and tail (not (null? (compile-fvar-lookup (lit %values)))))
      (def lbl-call (%asm-genlabel "%qcc"))
      (%asm-load-fvar! asm x1 (lit %values))
      (asm-emit! asm (lit ldr) x2 (mem x1 (* %word-size (+ %obj-meta-len 3))))
      (asm-emit! asm 'cbz x2 (label lbl-call))
      (%asm-load-fvar! asm x1 template)
      (asm-emit! asm (lit str) x1 (mem x2 lit-x))
      (asm-emit! asm 'mov x0 (imm 0))
      (asm-emit! asm 'b (label lbl-end))
      (asm-label! asm lbl-call))
    (%asm-load-fvar! asm x1 template)
    (asm-emit! asm 'mov x0 x19)
    (%emit-eval-arg! asm)
    ; x0, the value, is kept; x1 walks the template, x2 each (x), and x8
    ; holds the nil stored -- xzr is no register on x86_64 or arm32.
    (%asm-load-fvar! asm x1 template)
    (asm-emit! asm 'mov x8 (imm 0))
    ((fn (self n)
       (when (> n 0)
         (do (asm-emit! asm (lit ldr) x2 (mem x1 lit-x))
             (asm-emit! asm (lit ldr) x2 (mem x2 next))
             (asm-emit! asm (lit str) x8 (mem x2 lit-x))
             (unless (= n 1) (asm-emit! asm (lit ldr) x1 (mem x1 next)))
             (self (- n 1)))))
     (%length emitters))
    (asm-label! asm lbl-end)))

; x0 is the operand of a read the code makes unchecked: nil there is a
; segfault.  On nil the fvar FAULT, an expression, is evaluated instead: it
; raises what the guarded first or rest raises, or the integer fault
; (asm-cache.x, %asm-fn-fvars).  Otherwise EMIT-FAST emits the read.
(def %asm-emit-nil-guard!
  (fn (_ asm fault emit-fast)
    (def lbl-ok (%asm-genlabel "%nn"))
    (def lbl-end (%asm-genlabel "%nne"))
    (asm-emit! asm 'cbnz x0 (label lbl-ok))
    (%asm-load-fvar! asm x1 fault)
    (asm-emit! asm 'mov x0 x19)
    (%emit-eval-arg! asm)
    (asm-emit! asm 'b (label lbl-end))
    (asm-label! asm lbl-ok)
    (emit-fast)
    (asm-label! asm lbl-end)))

; x0 = H when X's type is named H, else nil: the test the type? primitive
; makes, read in place.  H is an fvar holding a type-name handle, as
; type-of answers one.  X's type is its type word; a type that is no pair
; tree of the engine's pair type has no name and answers nil, as type?
; answers #f; otherwise its name is the contract path type-name from it,
; and the name is compared by identity, so a type of another base with the
; same name answers H too.
(def %asm-emit-type-is!
  (fn (_ asm x h params)
    (def lbl-no (%asm-genlabel "%tno"))
    (def lbl-end (%asm-genlabel "%tend"))
    (%asm-compile-expr asm x params)
    (asm-emit! asm 'cbz x0 (label lbl-no))
    (asm-emit! asm (lit ldr) x1 (mem x0 %word-size))
    (asm-emit! asm 'cbz x1 (label lbl-no))
    (asm-emit! asm (lit ldr) x2 (mem x1 %word-size))
    (asm-reloc! asm (asm-pos asm) (lit trampoline) (%jit-name-of %jit-pair-type))
    (asm-load-imm64! asm x8 %jit-pair-type)
    (asm-emit! asm 'cmp x2 x8)
    (asm-emit! asm 'b/ne (label lbl-no))
    (%for-each
      (fn (_ step)
        (asm-emit! asm (lit ldr) x1
          (mem x1 (* %word-size (if (eq? step (lit f)) %obj-meta-len (+ %obj-meta-len 1))))))
      (%reflect-path (lit type-name) %base-paths))
    (%asm-load-fvar! asm x0 h)
    (asm-emit! asm 'cmp x1 x0)
    (asm-emit! asm 'b/eq (label lbl-end))
    (asm-label! asm lbl-no)
    (asm-emit! asm 'mov x0 (imm 0))
    (asm-label! asm lbl-end)))

(def %asm-fn-forms '(def %unbox %box %call-q %type-is?))

(def %asm-compile-fn-form
  (fn (_ asm op args params)
    (match
      ((eq? op (lit def))
        (do (%asm-compile-expr asm (first (rest args)) params)
            (asm-emit! asm (lit str) x0 (mem x22 (%asm-slot-offset (first args))))))
      ((eq? op (lit %unbox))
        (do (%asm-compile-expr asm (first args) params)
            (%asm-emit-nil-guard! asm (lit %op-unbox) (fn (_) (%emit-atomint! asm)))))
      ((eq? op (lit %box))
        (do (%asm-compile-expr asm (first args) params)
            (%emit-mkint! asm)))
      ((eq? op (lit %type-is?))
        (%asm-emit-type-is! asm (first args) (first (rest args)) params))
      ; Tail position is read before any operand is compiled: compiling one
      ; sets it for that operand's own forms.
      (#t
        (do (def tail %asm-in-tail)
            (%asm-fn-check-operands! op (rest args))
            (%asm-emit-quoted-call! asm (first args)
              ((fn (self as)
                 (if (null? as) ()
                   (pair (fn (_) (%asm-compile-expr asm (first as) params))
                         (self (rest as)))))
               (rest args))
              tail))))))

; Compile a call expression
(set! %asm-compile-call
  (fn (_ asm expr params)
    (def op (first expr))
    (def args (rest expr))
    (%asm-check-int-operands op args)
    (def %bitwise (Assoc entry op %asm-bitwise-ops))
    (match
      ((and %asm-function? (%asm-memq op %asm-fn-forms))
        (%asm-compile-fn-form asm op args params))
      ((not (null? %bitwise))
        (%asm-compile-binop asm (rest %bitwise) args params))
      ((eq? op '~)
        ; MVN Xd, Xm is ORN Xd, XZR, Xm
        (do (%asm-compile-expr asm (first args) params)
            (asm-emit! asm 'orn x0 xzr x0)))
      ((eq? op '%mem-ref-at) (%asm-compile-mem-ref-at asm args params))
      ((eq? op '%mem-set-at!) (%asm-compile-mem-set-at asm args params))
      ((eq? op '%mem-ref) (%asm-compile-mem-ref asm args params))
      ((eq? op '%mem-set!) (%asm-compile-mem-set asm args params))
      ((eq? op '%mem-byte-ref-at)
        (%asm-compile-mem-byte-ref-at asm args params))
      ((eq? op '%mem-byte-set-at!)
        (%asm-compile-mem-byte-set-at asm args params))
      ((eq? op '%mem-byte-ref) (%asm-compile-mem-byte-ref asm args params))
      ((eq? op '%mem-byte-set!) (%asm-compile-mem-byte-set asm args params))
      ((eq? op 'do) (%asm-compile-do asm args params))
      ((eq? op '+) (%asm-compile-binop asm 'add args params))
      ((eq? op '-)
        (if (null? (rest args))
          (do (%asm-compile-expr asm (first args) params)
              (asm-emit! asm 'sub x0 xzr x0))
          (%asm-compile-binop asm 'sub args params)))
      ((eq? op '*) (%asm-compile-binop asm 'mul args params))
      ((eq? op '/) (%asm-compile-binop asm 'sdiv args params))
      ((eq? op '%) (%asm-compile-mod asm args params))
      ((eq? op 'f+) (%asm-compile-fbinop asm 'fadd args params))
      ((eq? op 'f-) (%asm-compile-fbinop asm 'fsub args params))
      ((eq? op 'f*) (%asm-compile-fbinop asm 'fmul args params))
      ((eq? op 'f/) (%asm-compile-fbinop asm 'fdiv args params))
      ((eq? op 'f<) (%asm-compile-fbinop asm 'flt args params))
      ((eq? op 'f=) (%asm-compile-fbinop asm 'feq args params))
      ((eq? op 'f-sqrt) (%asm-compile-funop asm 'fsqrt args params))
      ((eq? op 'f-exp) (%asm-compile-libm asm %jit-libm-exp args params))
      ((eq? op 'f-tanh) (%asm-compile-libm asm %jit-libm-tanh args params))
      ((eq? op 'f-erf) (%asm-compile-libm asm %jit-libm-erf args params))
      ((eq? op 'i->f) (%asm-compile-funop asm 'scvtf args params))
      ((eq? op 'f->i) (%asm-compile-funop asm 'fcvtzs args params))
      ((eq? op 'f32-ref) (%asm-compile-f32-ref asm args params))
      ((eq? op 'f32-set!) (%asm-compile-f32-set asm args params))
      ; `if` is a match of one or two arms, the way lib/x/core/control.x
      ; derives it: the else, when there is one, is the `#t` arm.
      ((eq? op 'if)
        (let ((arm (list (first args) (first (rest args))))
              (alt (rest (rest args))))
          (%asm-compile-match asm
            (if (null? alt) (list arm) (list arm (list #t (first alt))))
            params)))
      ((eq? op 'match) (%asm-compile-match asm args params))
      ((eq? op 'or) (%asm-compile-or asm args params))
      ((eq? op 'and) (%asm-compile-and asm args params))
      ((eq? op 'not) (%asm-compile-not asm args params))
      ; (%eval x): an operative evaluates one of its argument expressions,
      ; in the environment the call runs in.
      ((eq? op '%eval)
        (if %asm-operative?
          (do (%asm-compile-expr asm (first args) params)
              (asm-emit! asm 'mov x1 x0)
              (asm-emit! asm 'mov x0 x19)
              (%emit-eval-arg! asm))
          (Err raise 'value
            "asm-compile: %eval evaluates an operative's argument, and this compile is not an operative.  Pass the symbol operative as compile-asm's third argument." ())))
      ((eq? op '%call)
        ; The one form whose HEAD is an operand: (%call HEAD
        ; arg ...).  Spelled explicitly rather than by
        ; letting a pair head fall through, so a head the
        ; emitter does not recognise still refuses loudly
        ; instead of becoming a computed call by accident.
        (%asm-compile-callable-call asm (first args) (rest args) params))
      ; (%run-args): a routine's own argument run, the word it was called
      ; with, to hand on to the routine it stands in for.
      ((eq? op '%run-args)
        (if (null? %asm-run)
          (Err raise 'value "asm-compile: %run-args is a routine's argument run, and this compile is not a routine.  Pass (run TYPE ...) as compile-asm's third argument." ())
          (asm-emit! asm 'mov x0 x20)))
      ; (%call-routine ADDR ARGS): the routine at address ADDR called with
      ; this base and the word ARGS, an argument run or a call list as that
      ; routine takes it.  Both are raw words, and so is what it answers.
      ((eq? op '%call-routine)
        (do (%asm-compile-expr asm (first args) params)
            (asm-push! asm x0)
            (%asm-compile-expr asm (first (rest args)) params)
            (asm-emit! asm 'mov x1 x0)
            (asm-pop! asm x0)
            (asm-emit! asm 'mov x8 x0)
            (asm-emit! asm 'mov x0 x19)
            (asm-emit! asm 'blr x8)))
      ((eq? op '%seq) (%asm-compile-do asm args params))
      ((eq? op 'first)
        (%asm-compile-object-field asm op args params %jit-firstobj))
      ((eq? op 'rest)
        (%asm-compile-object-field asm op args params %jit-restobj))
      ((if (eq? op '%score-set) #t (eq? op '%score-label!))
        (if (eq? op '%score-set)
          (%asm-compile-score-set asm args params)
          (%asm-compile-score-label asm args params)))
      ((eq? op '%buffer-unread)
        (%asm-compile-buffer-op asm args params %jit-buffer-unread))
      ((eq? op '%buffer-last-char)
        (%asm-compile-buffer-op asm args params %jit-buffer-last-char))
      ((eq? op '%buffer-len)
        (%asm-compile-buffer-op asm args params %jit-buffer-len))
      ((eq? op '=) (%asm-compile-cmp asm 'b/eq args params))
      ((eq? op '<) (%asm-compile-cmp asm 'b/lt args params))
      ((eq? op '>) (%asm-compile-cmp asm 'b/gt args params))
      ((eq? op '<=) (%asm-compile-cmp asm 'b/le args params))
      ((eq? op '>=) (%asm-compile-cmp asm 'b/ge args params))
      (#t (%asm-compile-funcall asm op args params)))))

; Binary operation: push left, eval right, pop left, combine
(set! %asm-compile-binop
  (fn (_ asm insn args params)
    (%asm-compile-expr asm (first args) params)
    (%asm-second-to-x1! asm (first (rest args)) params)
    (asm-emit! asm insn x0 x0 x1)))

; Double arithmetic: (f+ A B), f-, f*, f/.  Each operand is a word
; holding a double's IEEE bits, as Float's payload and a double in memory
; are, and so is the answer: the bits move to d0 and d1 unchanged, the FP
; unit operates, and the bits come back, as x/num/float's "d+d" stubs do.
; (f< A B) and (f= A B) are the comparisons: their answer is 1 or 0 in x0,
; as < and = answer, and 0 when either operand is a NaN.
; A double fills an 8-byte word only, so a 4-byte word refuses at
; generation and the caller's pure twin carries on.
(def %asm-require-wide-word
  (fn (_)
    (if (= %word-size 8) ()
      (Err raise 'value "asm-compile: double operations need an 8-byte word" ()))))

(def %asm-compile-fbinop
  (fn (_ asm insn args params)
    (%asm-require-wide-word)
    (%asm-compile-expr asm (first args) params)
    (%asm-second-to-x1! asm (first (rest args)) params)
    (asm-emit! asm 'fmov/d d0 x0)
    (asm-emit! asm 'fmov/d d1 x1)
    (if (or (eq? insn 'flt) (eq? insn 'feq))
      (asm-emit! asm insn x0 d0 d1)
      (do (asm-emit! asm insn d0 d0 d1)
          (asm-emit! asm 'fmov/x x0 d0)))))

; One operand: (f-sqrt A) is the double's square root, (i->f N) the
; integer N as a double, and (f->i A) the double truncated toward zero to an
; integer.  FSQRT rounds once, as libm's sqrt does, so the pure twin answers
; the same bits.
(def %asm-compile-funop
  (fn (_ asm insn args params)
    (%asm-require-wide-word)
    (%asm-compile-expr asm (first args) params)
    (match
      ((eq? insn 'scvtf)
        (do (asm-emit! asm 'scvtf d0 x0)
            (asm-emit! asm 'fmov/x x0 d0)))
      ((eq? insn 'fcvtzs)
        (do (asm-emit! asm 'fmov/d d0 x0)
            (asm-emit! asm 'fcvtzs x0 d0)))
      (#t
        (do (asm-emit! asm 'fmov/d d0 x0)
            (asm-emit! asm insn d0 d0)
            (asm-emit! asm 'fmov/x x0 d0))))))

; (f-exp A), (f-tanh A) and (f-erf A): the double goes to libm's function at ADDR in
; d0 and comes back there, as a C function of one double takes and answers
; it.  The pure twin calls the same function, so the two answer the same
; bits.  %emit-call! refuses an address of 0, a symbol this process lacks.
(def %asm-compile-libm
  (fn (_ asm addr args params)
    (%asm-require-wide-word)
    (%asm-compile-expr asm (first args) params)
    (asm-emit! asm 'fmov/d d0 x0)
    (%emit-call! asm addr)
    (asm-emit! asm 'fmov/x x0 d0)))

; A single in memory.  (f32-ref A I) is the single at A + 4I bytes widened
; to a double, which is exact.  (f32-set! A I V) rounds the double V to a
; single, stores it there and answers V.  A loop over singles so does its
; arithmetic in doubles; for + - * and / the double result rounded to a
; single is the one single arithmetic answers.
(def %asm-compile-f32-address
  (fn (_ asm args params)
    (%asm-require-wide-word)
    (%asm-compile-expr asm (first args) params)          ; base
    (asm-push! asm x0)
    (%asm-compile-expr asm (first (rest args)) params)   ; index
    (asm-emit! asm 'mov x2 (imm 2))                      ; a single is 4 bytes
    (asm-emit! asm 'lslv x0 x0 x2)
    (asm-emit! asm 'mov x1 x0)
    (asm-pop! asm x0)                                    ; x0 = base
    (asm-emit! asm 'add x0 x0 x1)))                      ; x0 = address

(def %asm-compile-f32-ref
  (fn (_ asm args params)
    (%asm-compile-f32-address asm args params)
    (asm-emit! asm (lit ldrw) x0 (mem 0 0))
    (asm-emit! asm 'fmov/d d0 x0)
    (asm-emit! asm 'fcvt/d d0 d0)
    (asm-emit! asm 'fmov/x x0 d0)))

(def %asm-compile-f32-set
  (fn (_ asm args params)
    (%asm-compile-f32-address asm args params)
    (%asm-second-to-x1! asm (first (rest (rest args))) params) ; x1 = the double
    (asm-emit! asm 'fmov/d d0 x1)
    (asm-emit! asm 'fcvt/s d0 d0)
    (asm-emit! asm 'fmov/x x2 d0)                        ; x2 = the single's bits
    (asm-emit! asm (lit strw) x2 (mem 0 0))
    (asm-emit! asm 'mov x0 x1)))                         ; yield the value

; Modulo: SDIV + MSUB
(set! %asm-compile-mod
  (fn (_ asm args params)
    (%asm-compile-expr asm (first args) params)
    (%asm-second-to-x1! asm (first (rest args)) params)
    (asm-emit! asm 'sdiv x2 x0 x1)
    (asm-emit! asm 'msub x0 x2 x1 x0)))

; Match: (match (test expr) ...).  The arms are tried in order and the first
; whose test is truthy supplies the value; with no arm taken the value is nil.
; A comparison as a test folds into cmp and one conditional branch; any other
; test is evaluated and tested for truth (%asm-branch-false!, under "Truth"
; above).  A literal #t test takes its arm
; unconditionally -- the `(#t expr)` default is the fallthrough, and nothing
; after it is emitted.
(set! %asm-compile-match
  (fn (_ asm arms params)
    ; Each arm's value is in the tail position the match is in; a test is
    ; never.
    (def tail %asm-in-tail)
    (def lbl-end (%asm-genlabel "%mend"))

    (def %cmp-branch
      (fn (_ op)
        (match
          ((eq? op '=)  'b/ne)
          ((eq? op '<)  'b/ge)
          ((eq? op '>)  'b/le)
          ((eq? op '<=) 'b/gt)
          ((eq? op '>=) 'b/lt)
          (#t ()))))

    ; Emit TEST, then a branch to LBL taken when it is falsy.
    (def %branch-unless
      (fn (_ test lbl)
        (if (and (pair? test) (not (null? (%cmp-branch (first test)))))
          (let ((cmp-op (first test))
                (cmp-args (rest test)))
            ; A comparison in a test is folded into the branch and does not
            ; reach %asm-compile-call, so the operand check runs here as well.
            ; `=` is folded too and is deliberately unchecked, for the reason
            ; %asm-check-int-operands gives.
            (%asm-check-int-operands cmp-op cmp-args)
            (%asm-compile-expr asm (first cmp-args) params)
            (%asm-second-to-x1! asm (first (rest cmp-args)) params)
            (asm-emit! asm 'cmp x0 x1)
            (asm-emit! asm (%cmp-branch cmp-op) (label lbl)))
          (do
            (%asm-compile-expr asm test params)
            (%asm-branch-false! asm lbl)))))

    (def %arms
      (fn (self as)
        (match
          ((null? as) (asm-emit! asm 'mov x0 (imm 0)))   ; no arm taken: nil
          ((eq? (first (first as)) #t)
            (do (set! %asm-tail tail)
                (%asm-compile-expr asm (first (rest (first as))) params)))
          (#t
            (let ((lbl-next (%asm-genlabel "%arm")))
              (%branch-unless (first (first as)) lbl-next)
              (set! %asm-tail tail)
              (%asm-compile-expr asm (first (rest (first as))) params)
              (asm-emit! asm 'b (label lbl-end))
              (asm-label! asm lbl-next)
              (self (rest as)))))))

    (%arms arms)
    (asm-label! asm lbl-end)))

; Does NAME resolve, at generation, to an fvar holding a callable prim?
; compile-fvar-lookup answers () for an unbound name, and (rest ()) is not
; a question this engine survives being asked -- hence the explicit guard.
(def %asm-fvar-callable?
  (fn (_ name)
    (if (not (symbol? name)) #f
      (let ((entry (compile-fvar-lookup name)))
        (if (null? entry) #f
          (if (null? (rest entry)) #f
            (eq? (type-of (rest entry)) %asm-prim-type)))))))

; --- Calls ---------------------------------------------------------------
;
; Three heads reach a call, and they differ only in HOW the callee's address
; is found:
;
;   the function's own name  -- a trampoline cell patched after finalize,
;                               because the prim does not exist yet while
;                               its own body is being compiled;
;   a name bound to an fvar  -- the callee prim's address baked as an
;       holding a prim          immediate, resolved at generation (#603);
;   (%call HEAD arg ...)     -- HEAD is an OPERAND, computed at run time,
;                               so nothing is known until the call runs
;                               and the check has to run there too (#604).
;
; The last two share one emitter: both put an x_obj_t* for the callee in x0
; and hand the whole thing to jit_call_value.  Only the first needs the cell.

; Is ARG index I an an OBJECT position?  The analyser protocol's buffer
; and score are pushed as pointers and must NOT be re-boxed; every other
; position is a raw integer that must be.  Read off the CALLER's params,
; which under that protocol are arranged the same way as the callee's.
(def %asm-arg-is-object?
  (fn (self i ps n)
    (if (null? ps) #f
      (if (= i n) (%asm-memq (first ps) %asm-object-params)
        (self (+ i 1) (rest ps) n)))))

; Evaluate each arg onto the stack, then fold them into an x-lang list.
; Leaves x0 = (a0 a1 ... aN) and the stack as it found it.
(def %asm-emit-arg-list!
  (fn (_ asm args params)
    (%for-each
      (fn (_ arg)
        (%asm-compile-expr asm arg params)
        (asm-push! asm x0))
      args)
    ; Build right-to-left: start with nil, prepend each arg.
    (asm-emit! asm 'mov x0 (imm 0))       ; x0 = nil (accumulator)
    (asm-push! asm x0)                    ; save nil on stack
    (def %build-arg
      (fn (self i)
        (unless (< i 0)
          (do
            ; Stack: [accum] [argN-1] ... [arg0] -- pop the accumulator,
            ; then the argument sitting under it.
            (asm-pop! asm x0)            ; pop accum -> x0
            ; x21, not x3: the accumulator has to survive the jit_mkint
            ; call below, and x3 is CALLER-saved (AAPCS64) -- the C
            ; function was free to clobber it, so the pair got built on
            ; garbage and the call segfaulted.  x21 is callee-saved and
            ; this compiler's prologue already spills it.
            (asm-emit! asm 'mov x21 x0)   ; x21 = accum (save)
            (asm-pop! asm x0)            ; pop raw arg -> x0
            ; Box ONLY a raw integer position.  Boxing an object position
            ; would hand the callee an integer atom whose value happens to
            ; be a pointer -- which is what made a self-recursive analyser
            ; (read-ahead) segfault on its first buffer argument.
            (unless (or %asm-object? (%asm-arg-is-object? 0 params i))
              (%emit-mkint! asm))                ; x0 = atom(raw) via jit_mkint
            (asm-emit! asm 'mov x1 x0)    ; x1 = a (atom)
            (asm-emit! asm 'mov x2 x21)   ; x2 = d (accum)
            (asm-emit! asm 'mov x0 x19)   ; x0 = p_base
            (%emit-call! asm %jit-mkpair)      ; x0 = (atom . accum)
            (asm-push! asm x0)           ; push new accum
            (self (- i 1))))))
    (%build-arg (- (%length args) 1))
    (asm-pop! asm x0)))                  ; x0 = (a0 a1 ... aN)

; x0 = the callee's result.  Unbox it ONLY for an integer function.  An
; analyser's callee returns an OBJECT -- a state, the score, or nil -- and
; atomint would read that object's first word as an integer and hand the
; tokenizer a garbage pointer to dereference; an object function's callee
; answers an object too.  This mirrors the epilogue, which boxes the final
; result under the same condition.
(def %asm-emit-call-result!
  (fn (_ asm)
    (unless (or %asm-analyser? %asm-object?) (%emit-atomint! asm))))

; Self-recursive call via trampoline
; The trampoline cell holds the prim's address. Save/restore x19/x20
; across the call since the callee uses them too.
(def %asm-compile-self-call
  (fn (_ asm args params)
    (match
      ; The function world's first operand is the call's template, which a
      ; jump has no use for.
      ; A function with a rest parameter takes as many arguments as it is
      ; given, so its self-call is a call, never the jump.
      ((if %asm-in-tail (if (null? %asm-fn-rest) (not (null? %asm-slots)) #f) #f)
        (%asm-compile-tail-jump asm (if %asm-function? (rest args) args) params))
      ; Otherwise it calls itself the way it calls anything else.
      (%asm-function?
        (%asm-compile-fn-form asm (lit %call-q)
          (pair (first args) (pair (lit %self) (rest args))) params))
      (#t (%asm-compile-self-frame asm args params)))))

; A self-call in tail position: every new argument evaluated first and
; held on the stack, since each may read the parameters it replaces; then
; stored over the slots, last first; then back to the top of the body.  An
; argument that is its own parameter's name, as a loop passes what does
; not change, is the value already in the slot: it is neither evaluated
; nor stored.
(def %asm-compile-tail-jump
  (fn (_ asm args params)
    (def stored (if %asm-function? %asm-fn-params %asm-slots))
    (if (not (= (%length args) (%length stored)))
      (Err raise 'value "asm-compile: a self-call passes as many arguments as the function takes" ()))
    ; The new values wait on the machine stack, where a collect cannot see
    ; them.
    (when %asm-function? (%asm-fn-check-operands! %asm-self-name args))
    ; (ARG . PARAM) for each argument that changes its parameter.
    (def moved
      ((fn (self as ps)
         (match ((null? as) ())
                ((eq? (first as) (first ps)) (self (rest as) (rest ps)))
                (#t (pair (pair (first as) (first ps)) (self (rest as) (rest ps))))))
       args stored))
    ((fn (self ms)
       (if (null? ms) ()
         (do (%asm-compile-expr asm (first (first ms)) params)
             (asm-push! asm x0)
             (self (rest ms)))))
     moved)
    ; The last parameter's value is on top: the walk emits on its way back.
    ((fn (self ms)
       (if (null? ms) ()
         (do (self (rest ms))
             (asm-pop! asm x0)
             (asm-emit! asm (lit str) x0 (mem x22 (%asm-slot-offset (rest (first ms))))))))
     moved)
    (asm-emit! asm 'b (label %asm-loop-label))))

; A self-call that returns here: a call through the trampoline cell.
(def %asm-compile-self-frame
  (fn (_ asm args params)
    (unless (null? %asm-run)
      (Err raise 'value
        (Str append "asm-compile: a routine compiled in run mode takes its "
          "arguments as a run of words, and a self-call that returns would "
          "pass them as a list; only a self-call in tail position compiles "
          "here.") ()))
    (if (> (%length args) 4)
      (Err raise 'value "asm-compile: max 4 args for recursive calls" ()))
    (%asm-emit-arg-list! asm args params)
    ; Prepend nil as self
    (asm-emit! asm 'mov x2 x0)            ; x2 = d (args list)
    (asm-emit! asm 'mov x1 (imm 0))       ; x1 = a (nil = self)
    (asm-emit! asm 'mov x0 x19)           ; x0 = p_base
    (%emit-call! asm %jit-mkpair)              ; x0 = (nil a0 a1 ...)

    ; Call self: x0=p_base, x1=p_args
    (asm-emit! asm 'mov x1 x0)           ; p_args
    (asm-emit! asm 'mov x0 x19)          ; p_base
    ; The self-call trampoline cell is malloc'd per compile -- one per
    ; compiled function, so the record carries no name.
    (asm-reloc! asm (asm-pos asm) (lit self-cell) ())
    (asm-load-imm64! asm x8 (ptr->int %asm-self-cell))
    ; (mem BASE off) takes the base as a raw register NUMBER, not a
    ; (reg n) operand -- passing x8 handed the encoder a list to shift,
    ; so every self-recursive call died at GENERATION with ">>: operands
    ; must be integers".  Recursion had simply never run.
    (asm-emit! asm 'ldr x8 (mem x8 0))
    (asm-emit! asm 'blr x8)
    (%asm-emit-call-result! asm)))

; Call a callee the code computes: (%call HEAD arg ...), or a name bound to
; an fvar that holds a prim.
;
; The callee goes on the stack FIRST and comes back LAST.  Every register
; that survives a trampoline call is already spoken for -- x19 is p_base,
; x20 is p_args, x21 is the list accumulator -- and the argument list built
; between the two leaves the stack exactly as it found it.
;
; It comes back into the SELF SLOT of the args list, which is the prim ABI
; to the letter: p_args is (callee . args), so jit_call_value reads the
; callee straight back out of the list and needs no second register, and a
; compiled callee that names its own self param finds itself there.
(set! %asm-compile-callable-call
  (fn (_ asm head args params)
    ; An unresolved trampoline is address 0, and `blr 0` is a SIGSEGV
    ; arbitrarily far from the cause.  Refuse by name instead: an engine
    ; with the JIT but without this symbol compiles every other form.
    (if (= %jit-call-value 0)
      (Err raise 'state
        (Str append "asm-compile: this engine has no jit_call_value, so a call "
          "through a value cannot be compiled") ()))
    (if (> (%length args) 4)
      (Err raise 'value "asm-compile: max 4 args for a call through a value" ()))
    ; THE HEAD LANDS IN x0 AS THE CALLEE'S x_obj_t*.  A symbol compiles with
    ; UNBOXING OFF: an fvar already loads its object's address, and a
    ; parameter holding a prim must keep the object jit_eval_arg answered --
    ; atomint on a prim reads its first word, the x_fn_t itself, and would
    ; hand jit_call_value an integer where an object belongs.  Any other
    ; expression is an ordinary raw word, and for a head that word IS the
    ; address: a pointer read out of a dispatch table with %mem-ref-at, say.
    (if (symbol? head)
      (%asm-compile-param asm head params #f)
      (%asm-compile-expr asm head params))
    (asm-push! asm x0)                   ; the callee, under everything
    (%asm-emit-arg-list! asm args params)
    (asm-emit! asm 'mov x2 x0)           ; x2 = d (args list)
    (asm-pop! asm x1)                    ; x1 = a (the callee = self slot)
    (asm-emit! asm 'mov x0 x19)          ; x0 = p_base
    (%emit-call! asm %jit-mkpair)             ; x0 = (callee a0 a1 ...)

    ; jit_call_value(p_base, p_args): checks that the head really is a
    ; callable prim and branches to its x_fn_t.  The check is the point --
    ; on anything else that first word is a length or a character, and
    ; branching to it is a crash with no relation to this call site.
    (asm-emit! asm 'mov x1 x0)           ; p_args
    (asm-emit! asm 'mov x0 x19)          ; p_base
    (%emit-call! asm %jit-call-value)
    (%asm-emit-call-result! asm)))

; How a rejected head is spelled back to the caller.  A head that is not a
; symbol reaches here too -- ((f) x) is a pair -- and symbol->str on one of
; those raises something about the wrong thing.
(def %asm-form-name
  (fn (_ head)
    (if (symbol? head) (symbol->str head) (io-write-to-str head))))

; The dispatch: which of the three ways this head's call compiles.
(set! %asm-compile-funcall
  (fn (_ asm fn-name args params)
    (if (null? %asm-self-cell)
      (Err raise 'value (Str append "asm-compile: unknown function: " (%asm-form-name fn-name)) ()))
    (if (if (null? %asm-self-name) #f (eq? fn-name %asm-self-name))
      (%asm-compile-self-call asm args params)
      ; NOT the function's own name.  A name bound to an fvar that holds a
      ; callable prim is a call to THAT prim, resolved here at generation
      ; (#603).  Anything else is an operator the JIT does not implement --
      ; a bitwise op on a build without them, a typo, a library call.  That
      ; used to compile AS A SELF-CALL: the code ran, recursed on itself
      ; forever, and died with a segfault far from the cause.  Silently
      ; wrong is the worst failure mode a compiler has; refuse at
      ; generation instead.  An fvar bound to something that is not a prim
      ; refuses the same way -- it is known now, so it is caught now.
      (match
        ; The function world passes values, and calls only through a
        ; template, which a call by name does not give.
        (%asm-function?
          (Err raise 'value
            (Str append "asm-compile: the function world calls through "
              "(%call-q TEMPLATE F A ...), and " (%asm-form-name fn-name)
              " is called by name") ()))
        ((%asm-fvar-callable? fn-name)
          (%asm-compile-callable-call asm fn-name args params))
        (#t
        (Err raise 'value
          (Str append "asm-compile: unsupported form: " (%asm-form-name fn-name)) ()))))))

; The rest parameter's argument, into cell K: x0 is the list of the
; arguments left, and a list of none leaves the cell nil.  Values are the
; list as it is; expressions go through the engine's eval-list, in the
; base's slot, which is handed the cell's own word and answers the list of
; their values.
(def %asm-emit-rest-arg!
  (fn (_ asm k eval? lbl-none)
    (asm-emit! asm 'cbz x0 (label lbl-none))
    (asm-emit! asm (lit str) x0 (mem x22 (%asm-cell-value-offset k)))
    (when eval?
      (asm-emit! asm 'mov x8 (imm (%asm-cell-value-offset k)))
      (asm-emit! asm 'mov x1 x22)
      (asm-emit! asm 'add x1 x1 x8)
      (asm-emit! asm 'mov x0 x19)
      (asm-emit! asm (lit ldr) x0 (mem 0 (* %word-size (+ %obj-meta-len 1))))
      (asm-emit! asm (lit ldr) x0
        (mem 0 (* %word-size (+ %obj-meta-len (+ (%asm-slot-position (lit eval-list)) 1)))))
      (asm-emit! asm 'mov x8 x0)
      (asm-emit! asm 'mov x0 x19)
      (asm-emit! asm 'blr x8)
      (asm-emit! asm (lit str) x0 (mem x22 (%asm-cell-value-offset k))))))

; The function world's parameters, each argument into its cell, x21 walking
; the argument list.  A parameter with no argument keeps nil.  A call
; passes expressions, and each is evaluated; an apply passes values, and
; says so in the word of the fvar %values, which is read once and cleared
; before anything else can run.
(def %asm-emit-fn-args!
  (fn (_ asm params)
  (def args-into-cells!
    (fn (_ eval?)
      (asm-emit! asm 'mov x21 x20)
      ((fn (self ps k)
         (unless (null? ps)
           (let ((lbl-none (%asm-genlabel "%noarg")))
             (asm-emit! asm 'mov x0 x21)
             (asm-emit! asm 'cbz x0 (label lbl-none))
             (%emit-restobj! asm)
             (if (if (null? %asm-fn-rest) #f (null? (rest ps)))
               (%asm-emit-rest-arg! asm k eval? lbl-none)
               (do
                 (asm-emit! asm 'mov x21 x0)
                 (asm-emit! asm 'cbz x0 (label lbl-none))
                 (%emit-firstobj! asm)
                 (when eval?
                   (asm-emit! asm 'mov x1 x0)
                   (asm-emit! asm 'mov x0 x19)
                   (%emit-eval-arg! asm))
                 (asm-emit! asm (lit str) x0 (mem x22 (%asm-cell-value-offset k)))))
             (asm-label! asm lbl-none)
             (self (rest ps) (+ k 1)))))
       params 0)))
  (def values (compile-fvar-lookup (lit %values)))
  (if (null? values) (args-into-cells! #t)
    (let ((lbl-eval (%asm-genlabel "%evalargs"))
          (lbl-bound (%asm-genlabel "%bound"))
          (word (* %word-size (+ %obj-meta-len 1)))
          (load! (fn (_)
                   (asm-reloc! asm (asm-pos asm) (lit fvar) (lit %values))
                   (asm-load-imm64! asm x0 (ptr->int (obj->ptr (rest values)))))))
      (load!)
      (asm-emit! asm (lit ldr) x0 (mem 0 word))
      (asm-emit! asm 'cbz x0 (label lbl-eval))
      (load!)
      (asm-emit! asm 'mov x1 (imm 0))
      (asm-emit! asm (lit str) x1 (mem 0 word))
      (args-into-cells! #f)
      (asm-emit! asm 'b (label lbl-bound))
      (asm-label! asm lbl-eval)
      (args-into-cells! #t)
      (asm-label! asm lbl-bound)))))

; --- Public API ---

(def asm-compile-fresh
  (fn (_ expr fvars mode)
    ; A platform with no assembler backend has no lane at all: say so here,
    ; where the tower's probe catches it, not as an unbound asm-prologue!
    ; a thousand lines in.
    (if (not (asm-backend?))
      (Err raise 'state "asm-compile: no assembler backend for this platform" ()))
    ; Refuse before emitting anything when the JIT runtime is not
    ; reachable.  An unresolved helper is address 0, and a compiled call
    ; to 0 is a SIGSEGV arbitrarily far from the cause -- which is what a
    ; bare-`strip`ped install produced (x-lang#201).
    (unless (null? %jit-missing)
      (Err raise 'state
        (Str append "asm-compile: JIT runtime unavailable (unresolved symbol "
          (Str append (first %jit-missing)
            "); engine built without its exported symbols?")) ()))
    (if (not (eq? (first expr) 'fn))
      (Err raise 'type "compile-asm: expression must be (fn (_ params...) body)" ()))
    (compile-fvars-set! fvars)
    ; MODE arrives already decided: #t an analyser, #f an integer function,
    ; the symbol object an object function, the symbol operative an object
    ; function given its argument list unevaluated, (run TYPE ...) a slot routine.
    ; The door (compile-asm, in
    ; asm-cache.x) applies the default, because the CACHE KEY has to name
    ; the same answer this compile does -- two modes over one source text
    ; are two different bodies, and a key that could not tell them apart
    ; would hand back the wrong one.
    (set! %asm-run (if (pair? mode) mode ()))
    (set! %asm-operative? (eq? mode (lit operative)))
    (set! %asm-function? (eq? mode (lit function)))
    (set! %asm-object?
      (match ((pair? mode) #t) (%asm-operative? #t) (%asm-function? #t)
             (#t (eq? mode (lit object)))))
    (when (and %asm-function? (= %jit-pair-type 0))
      (set! %asm-function? #f)
      (set! %asm-object? #f)
      (Err raise 'state
        "asm-compile: this engine exports no x_type_pair_obj, so the function world cannot root its cells" ()))
    (set! %asm-analyser? (if %asm-object? #f (if mode #t #f)))
    (def fn-params (first (rest expr)))
    (def fn-body (first (rest (rest expr))))
    ; The parameters after self, and the rest parameter when the list ends in
    ; a name and not in nil: PARAMS is a list either way, the rest parameter
    ; its last.
    (def rest-name
      ((fn (self l) (match ((null? l) ()) ((pair? l) (self (rest l))) (#t l))) (rest fn-params)))
    (def params
      ((fn (self l) (match ((null? l) ()) ((pair? l) (pair (first l) (self (rest l)))) (#t (list l))))
       (rest fn-params)))
    (unless (or (null? rest-name) %asm-function?)
      (set! %asm-operative? #f)
      (set! %asm-object? #f)
      (set! %asm-run ())
      (Err raise 'value
        "asm-compile: a rest parameter compiles in the function world, the third argument function, and in no other" ()))
    (set! %asm-fn-rest rest-name)
    (unless (or (not %asm-operative?) (= (%length params) 1))
      (set! %asm-operative? #f)
      (set! %asm-object? #f)
      (Err raise 'value
        (Str append "asm-compile: an operative takes one parameter, its argument "
          "list, and this function takes " (%number->str (%length params)) ".") ()))
    (unless (or (null? %asm-run) (= (%length params) (%length (rest %asm-run))))
      (set! %asm-run ())
      (set! %asm-object? #f)
      (Err raise 'value
        (Str append "asm-compile: run mode declares one TYPE a parameter, and "
          "this function takes " (%number->str (%length params))
          " parameters where the declaration gives "
          (%number->str (%length (rest mode))) " types.") ()))

    ; Allocate trampoline cell for self-recursion
    (def c-malloc (ffi-dlsym (ffi-dlopen () 1) "malloc"))
    (def self-cell (ptr-call c-malloc 8))
    (ptr-set-word! self-cell 0 0)
    (set! %asm-self-cell self-cell)
    (set! %asm-self-name (first fn-params))
    (set! %asm-object-params
      (match
        ; A routine's object params are the ones its declaration types so.
        ((not (null? %asm-run))
          ((fn (self ps ts)
             (match
               ((null? ps) ())
               ((eq? (first ts) (lit object)) (pair (first ps) (self (rest ps) (rest ts))))
               (#t (self (rest ps) (rest ts)))))
           params (rest %asm-run)))
        ; Every function world value is an object, and arithmetic takes
        ; the raw words %unbox reads: no parameter is checked as one.
        (%asm-function? ())
        (%asm-object? params)
        ((not %asm-analyser?) ())
        ((null? params) ())
        ((null? (rest params)) (list (first params)))
        (#t (list (first params) (first (rest params))))))

    ; Size the code buffer to the expression: asm-new's 4096-byte
    ; default is 1024 instructions, and a GENERATED body (an unrolled
    ; loop, a table of cases) blows past it -- which used to mean a
    ; segfault, not an error.  Each node costs at most a few
    ; instructions, so 128 bytes/node is generous; mmap is cheap, and
    ; the emitters' capacity guard catches any underestimate loudly.
    (def %node-count
      (fn (self e)
        (if (pair? e) (+ (self (first e)) (self (rest e))) 1)))
    (def asm (asm-new (+ 4096 (* 128 (%node-count expr)))))

    ; Prologue: save callee-saved registers
    (asm-prologue! asm)
    ; Save p_base and p_args
    (asm-emit! asm 'mov x19 x0)    ; p_base
    (asm-emit! asm 'mov x20 x1)    ; p_args

    ; The parameter slots: each parameter read once from the argument list
    ; and pushed, x22 at their base, the body's top labelled for the tail
    ; self-call.  See "Parameter slots" above for who is not slotted.
    (set! %asm-slots ())
    (set! %asm-fn-params ())
    (set! %asm-tail #f)
    (def slotted
      (if %asm-analyser? #f
        (if (null? params) #f (not (%asm-calls-param? fn-body params)))))
    ; A rooted frame: zeroed cells on the machine stack, x22 at their base,
    ; each linked onto the base's root chain (see the function world, above),
    ; then each parameter evaluated into its cell.  The function world's
    ; frame, and an object function's of two or more parameters (see the
    ; object world, above).  A routine's words are written by its caller and
    ; an operative's one parameter is the call's own list: neither evaluates.
    (def rooted
      (or %asm-function?
          (and slotted %asm-object? (not %asm-operative?) (null? %asm-run)
               (pair? (rest params)))))
    (when (and rooted (= %jit-pair-type 0))
      (Err raise 'state
        "asm-compile: this engine exports no x_type_pair_obj, so an object function of two or more parameters cannot root them" ()))
    (def cells
      (match
        (%asm-function? (%append params (%asm-fn-locals fn-body params)))
        (rooted params)
        (#t ())))
    (def frame-pushes (if rooted (+ 1 (* 3 (%length cells))) 0))
    (when rooted
      (asm-emit! asm 'mov x0 (imm 0))
      ((fn (self n) (when (> n 0) (do (asm-push! asm x0) (self (- n 1)))))
       frame-pushes)
      (asm-frame-base! asm)
      ; x0 = the root chain's field cell, walked from the base.
      (asm-emit! asm 'mov x0 x19)
      (%for-each
        (fn (_ step)
          (asm-emit! asm (lit ldr) x0
            (mem x0 (* %word-size (if (eq? step (lit f)) %obj-meta-len (+ %obj-meta-len 1))))))
        (%reflect-path (lit heap-root-chain) %base-paths))
      (asm-emit! asm (lit str) x0 (mem x22 8))
      (asm-emit! asm (lit ldr) x1 (mem x0 (* %word-size %obj-meta-len)))
      (asm-emit! asm (lit str) x1 (mem x22 0))
      (asm-reloc! asm (asm-pos asm) (lit trampoline) (%jit-name-of %jit-pair-type))
      (asm-load-imm64! asm x2 %jit-pair-type)
      ; Cell k links to the head before it, and becomes the head.  A push
      ; writes one word of its 16 bytes, and which one is the backend's, so
      ; the flags, value and rest words are cleared here: a parameter with
      ; no argument reads nil, and a mark never follows stale stack.
      ((fn (self k)
         (when (< k (%length cells))
           (do (asm-emit! asm (lit str) x2 (mem x22 (+ (%asm-cell-offset k) %word-size)))
               (asm-emit! asm (lit str) x1 (mem x22 (%asm-cell-offset k)))
               (asm-emit! asm 'mov x8 (imm 0))
               (asm-emit! asm (lit str) x8 (mem x22 (+ (%asm-cell-offset k) (* 2 %word-size))))
               (asm-emit! asm (lit str) x8 (mem x22 (%asm-cell-value-offset k)))
               (asm-emit! asm (lit str) x8 (mem x22 (+ (%asm-cell-value-offset k) %word-size)))
               (asm-emit! asm 'mov x8 (imm (%asm-cell-offset k)))
               (asm-emit! asm 'mov x1 x22)
               (asm-emit! asm 'add x1 x1 x8)
               (self (+ k 1)))))
       0)
      (asm-emit! asm (lit str) x1 (mem x0 (* %word-size %obj-meta-len)))
      (%asm-emit-fn-args! asm params)
      (set! %asm-fn-params params)
      (set! %asm-slots cells)
      (set! %asm-loop-label (%asm-genlabel "%top"))
      (asm-label! asm %asm-loop-label)
      (set! %asm-tail #t))
    (if (and slotted (not rooted))
      (do ((fn (self ps)
             (if (null? ps) ()
               (do (%asm-compile-param asm (first ps) params)
                   (asm-push! asm x0)
                   (self (rest ps)))))
           params)
          (asm-frame-base! asm)
          (set! %asm-slots params)
          (set! %asm-loop-label (%asm-genlabel "%top"))
          (asm-label! asm %asm-loop-label)
          (set! %asm-tail #t))
      ())

    ; Compile body
    (%asm-compile-expr asm fn-body params)

    ; Box the result only for an integer function.  An analyser returns an
    ; x_obj_t* directly -- boxing one would hand the tokenizer an integer
    ; atom whose value happens to be a pointer -- and so does an object
    ; function.
    (unless (or %asm-analyser? %asm-object?)
      (%emit-mkint! asm))

    ; The slots popped, so the epilogue finds the stack as the prologue
    ; left it.
    ; A rooted frame off the root chain, its old head restored.
    (if rooted
      (do (asm-emit! asm (lit ldr) x1 (mem x22 8))
          (asm-emit! asm (lit ldr) x2 (mem x22 0))
          (asm-emit! asm (lit str) x2 (mem x1 (* %word-size %obj-meta-len)))
          ((fn (self n) (when (> n 0) (do (asm-pop! asm x2) (self (- n 1)))))
           frame-pushes))
      ((fn (self ps) (if (null? ps) () (do (asm-pop! asm x2) (self (rest ps))))) %asm-slots))
    (set! %asm-slots ())
    (set! %asm-fn-params ())
    (set! %asm-loop-label ())

    ; Epilogue
    (asm-epilogue! asm)

    (set! %asm-last-relocs (asm-relocs asm))
    (set! %asm-last-size (asm-pos asm))
    ; After finalize!, not before: finalize resolves the label patches INTO
    ; the code, and those bytes are part of what gets stored.  The page is
    ; R+X by then, which reading it does not mind.
    (def raw-fn (asm-finalize! asm))
    (set! %asm-last-buf raw-fn)

    ; Patch trampoline with actual address
    (ptr-set-word! self-cell 0 (ptr->int raw-fn))
    (set! %asm-self-cell ())
    (set! %asm-self-name ())
    (set! %asm-object-params ())
    (set! %asm-analyser? #f)
    (set! %asm-object? #f)
    (set! %asm-operative? #f)
    (set! %asm-function? #f)
    (set! %asm-run ())
    (compile-fvars-set! ())

    ; Create proper x-lang prim from the raw function pointer
    (%make-callable raw-fn)))

; Fill in asm.x's compiler slot: this file is imported lazily, by the cache
; door, on the one path that needs a compiler.
(set! %asm-compiler asm-compile-fresh)

(doc asm-compile-fresh
  (returns CALLABLE "X-lang callable prim")
  "Emit native code for an x-lang (fn ...) expression, with no cache in the
   way.  asm-compile-cached -- the cache behind the compile-asm door, in
   asm-cache.x -- calls this only
   when the byte cache misses, which is why this module is imported lazily
   from there: loading it costs 2.5M evals, and a warm cache never needs it.
   Takes the fvar alist and the MODE already decided by that door: #f an
   integer function, #t an analyse callback, the symbol object an object
   function called from x, whose params stay the objects they evaluate to and
   whose result is returned as one, the symbol operative an object function
   whose one param is its argument list unevaluated, each argument evaluated
   where the body says (%eval x), or (run TYPE ...) a routine for a slot
   of the base's slot vector, whose params are the words of its argument
   run.
   An fvar holding a prim may be CALLED by name; (%call HEAD arg ...) calls
   a prim the code computes, and refuses at run time if the head is not
   one."
  (sample "((asm-compile-fresh '(fn (_ x) (+ x 1)) () #f) 41)" "42, from native code emitted for this platform's assembler backend"))

(doc (provide x/tool/asm-compile asm-compile-fresh)
  (sample "(import x/tool/asm-compile asm-compile-fresh)" "the compiler compile-asm falls back to on a byte-cache miss; loading it costs about 2.5M evals")
  "JIT compiler: x-lang to native code via assembler.")
