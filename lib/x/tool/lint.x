; lint.x -- AST linter via the type-system write stacks (def/use analysis)
;
; Drives the interpreter's own traversal: analysis handlers are pushed onto the
; LIST and SYMBOL write stacks and the tree is walked with write-to-str -- type
; dispatch visits every node and nothing is executed.
;
; All symbol comparison is by NAME (string), captured fresh during the walk.
; Symbols read in one reader session can't be eq?-compared with symbols from
; another (different interns; GC relocates/frees heap objects across reader
; calls -- eq? would dereference a stale pointer and crash).  So every symbol is
; converted to its name string at the moment it is encountered, and only those
; strings are compared/stored.  lint-forms returns (defs uses issues) as NAME
; STRINGS; lint-has? tests membership.
(import x/core/list)
; Fetch the string prims from the catalogue (ns `str` is de-registered, R5).
(import x/core/doors buf-tok int% int* int+ io-write-to-str obj-ref obj-set! str->sym str-byte-len str-byte-ref type-push-write)

; Fetch the type-system helpers from the catalogue (registered by sys/type.x).
(def %type-pop-write (prim-ref 'type 'pop-write))

; Every conversion in this file asks for a name's string, and nearly every
; value converted is a symbol.  The conversion dispatcher (registered by
; sys/convert.x) looks up the value's type and applies its entry on every
; call; a symbol goes straight to the catalogue's symbol door instead, and
; any other value still goes through the dispatcher.
(def %cvt
  (let ((to (prim-ref 'convert 'to)) (sym->str (prim-ref 'sym '->str)))
    (fn (_ v type) (if (symbol? v) (sym->str v) (to v type)))))


(import x/core/alist)
(import x/type/str)
; Fetch the io plumbing prims from the catalogue (ns `io` partly de-registered, R5).
; The walk writes the form it is analysing, and the handlers attached to the
; list and symbol types (%lint-push) collect defs and uses as the write
; dispatches to them.  The door comes from the catalogue rather than the global
; `write`, which a lang may rebind: x-r5rs binds it to a Scheme writer that
; renders symbols bare and recurses by hand, so it never reaches the type
; dispatch and the walk collects nothing.  `(io write)` is the door the global
; is built on -- boot/printer.x registers %print-write1 there, beside the
; write-to-str above -- so the walk is unchanged apart from who can replace it.
(def %lint-write (prim-ref 'io 'write))

(import x/type/struct)
(import x/type/vector)
; The annotation check asks a callee for its parameters as written
; (Fn params), for the annotations its doc form states (Doc entry), and
; whether a literal argument satisfies one (Annotation ?).
(import x/core/fn)
(import x/doc/registry)
(import x/type/annotation)

; Type structs we attach handlers to (LIST = forms, SYMBOL = references).
(def %lint-list-type   ((prim-ref 'type 'by-atom) ((prim-ref 'type 'of) (list 1))))
(def %lint-symbol-type ((prim-ref 'type 'by-atom) ((prim-ref 'type 'of) 'a)))
; The string type's handle: every conversion in this file asks for a name's
; string.  The two type prims are fetched from the catalogue (ns `type` is
; de-registered, R5) for these three lines, which run once at load.
(def %lint-string-type ((prim-ref 'type 'of) ""))

; A name is "known" if it resolves to an existing binding -- a C primitive or
; a library def.  We test by evaluating the interned symbol under a guard:
; bound -> its value (known), unbound -> the lookup errors -> #f.  (Evaluating
; a bare symbol is a pure lookup, no side effects.)  This replaces a former
; base-layout-dependent env-alist dig that broke when the base layout drifted
; and produced false "undefined" reports for every primitive.
; Embedder-contract names: documented as supplied by the embedder BEFORE the
; library loads (boot/module.x -- "%install-root"), deliberately unbound in a
; repo-mode session, and every use is guarded.  Known by contract, not env.


; --- Analysis state (boxes; the values are NAME STRINGS, but for the rest of %lint-scope) ---
; first: names in lexical scope.  rest: the environment the file's heads
; resolve in -- its module's when the file is headed (module NAME), else
; the root (lint-forms sets it; see Lint %lint-module-of).
(def %lint-scope  (pair () (Env root)))
(def %lint-uses   (list ()))    ; names referenced (unique, in first-seen order)

; --- Name sets ---
; A set of name strings: a vector of %name-slots lists, a name kept in the
; list its first byte, last byte and length choose.  A vector's object slot 0
; is its length, so the lists are slots 1 to %name-slots.  The walk asks whether a
; name is among a class's methods or among the names already referenced for
; every symbol and every form's head, and each of those is a few hundred
; names in a large class: asked of one list it is a comparison a name, asked
; here a comparison for each name sharing the slot.
(def %name-slots 64)
(def %name-slot (fn (_ nm)
  (let ((n (str-byte-len nm)))
    (if (< n 1) 1
      (int+ 1 (int% (int+ (int+ (int* 7 (%char->integer (str-byte-ref nm 0)))
                                (int* 31 (%char->integer (str-byte-ref nm (- n 1)))))
                          n)
                    %name-slots))))))
(def %name-set-add! (fn (_ set nm)
  (let ((k (%name-slot nm)))
    (obj-set! set k (pair nm (obj-ref set k))))))
(def %name-set-has? (fn (_ set nm)
  (if (null? set) #f (%member-str? nm (obj-ref set (%name-slot nm))))))
; The names of %lint-uses, as a set.
(def %lint-uses-set (list ()))
; The sibling method names of the method being walked, as a set; () outside
; a method.  A method's body resolves them after its own bindings.
(def %lint-sibling-set (list ()))
; ADJUDICATED BY BENCHMARK (#344): membership stays %member-str? and
; the tables stay alists.  A Dict variant was built and measured SLOWER
; (5.6s vs 4.0s on class.x): every (d get k) rides the class value-call
; dispatch, which loses to a few hundred C-speed str=? probes -- and
; the x/type/dict import cost ~0.1s per lint boot besides.  Re-visit
; only with a dispatch-free table or the #323 batch harness landed.
; The current list node's head, converted ONCE per node by the list
; handler (#344): arity/malformed/dispatch each re-ran the conversion
; catalogue on the same head -- 5-6 full %convert-to dispatches per node.
; Valid only within the handler's dynamic extent; nil for non-symbol
; heads.
(def %lint-head-cell (list ()))
(def %lint-issues (list ()))    ; op names where first/rest hit a literal non-list
(def %lint-leaks  (list ()))    ; def names that bind in tail position (leak to global)

; --- Pedantic findings (label . name) pairs; one bag for all the extra checks ---
; x-lang does not enforce arity (missing args -> nil, extra -> ignored) and
; silently overwrites redefinitions, so these mistakes never error at runtime;
; the linter is the only thing that catches them.
(def %lint-warn (list ()))
(def %warn! (fn (_ label name)
  (%set-first! %lint-warn (pair (pair label name) (first %lint-warn)))))

; Swappable hooks -- tools/dev/lint.x overrides these for data-driven, construct-
; table dispatch.  Forward-declared; defaults set below once the helpers exist.
(def %lint-binds? ())      ; form -> truthy if it binds a name in a sequence
(def %lint-bound-name ())  ; form -> the bound name (a STRING)
(def %lint-dispatch ())    ; form -> () : scope-aware analysis of one list form


; Unwrap (doc DEFN meta...) -> DEFN so def-name and arity collection see the
; real (def ...) / (set! ...) underneath.  Most lib functions are doc-wrapped;
; without this the linter is blind to their definitions -- arity can't check
; them and in-file self-references look "undefined".
(def %lint-unwrap-doc (fn (_ form)
  (if (if (pair? form) (symbol? (first form)) #f)
    (if (str=? (%cvt (first form) %lint-string-type) "doc") (first (rest form)) form)
    form)))

; --- Scope helpers (scope holds name strings) ---

; The NAME of one parameter slot.  A slot is normally a bare symbol, but the
; doc DSL lets a fn inline its param docs: (fn (self (param p TYPE "d") ...) ..)
; -- there the real name is the 2nd element of the (param ...) form.  Without
; this, the whole (param ...) form gets stringified and the actual parameter
; is never added to scope (so its uses look "undefined").
(def %param-name (fn (_ p)
  (if (pair? p)
    (if (if (symbol? (first p)) (str=? (%cvt (first p) %lint-string-type) "param") #f)
      (%cvt (first (rest p)) %lint-string-type)   ; (param NAME TYPE "desc") -> NAME
      (%cvt (first p) %lint-string-type))          ; other pair -> its head
    (%cvt p %lint-string-type))))                  ; bare symbol

; Does scope (a list of (name . used-box) entries) already bind this name?
; Entries are always pairs, so the canonical entry lookup is safe here.
(def %scope-has-name? (fn (_ pn scope)
  (if (null? (%assoc-str pn scope)) (%name-set-has? (first %lint-sibling-set) pn) #t)))

; Warn "shadow" when nm shadows an ENCLOSING LOCAL already present in `scope`
; (an outer param/let-var, or an earlier param of the same list -- a duplicate).
; We deliberately do NOT warn for shadowing a global: param names like
; `rest`/`name`/`op` routinely and harmlessly shadow library functions, and
; flagging every one drowned the signal.  Lexical shadows -- an inner binding
; hiding an outer one of the same name -- are the actual footgun.  `_` and
; `self` are conventional self-slot names that nested scopes reuse on purpose,
; so they are never flagged.
(def %shadow-check! (fn (_ nm scope)
  (when (if (if (str=? nm "_") #t (str=? nm "self")) #f
          (let ((e (%assoc-str nm scope)))
            (if (null? e) #f
              (if (pair? (rest (rest e))) #f                   ; an implicit binding is no shadow
                ; a helper's parameter its call fills with the outer name
                (not (%member-str? nm (first (Lint %lint-no-shadow))))))))
    (%warn! "shadow" nm))))

; Add one parameter to scope as a (name . used-box) entry, checking for shadows
; against the params/enclosing bindings accumulated so far.
(def %add-param-name (fn (_ pn scope)
  (%shadow-check! pn scope)
  (pair (pair pn (list #f)) scope)))

; A REST param (`. rest` / variadic) collects "any extra args"; uniform
; signatures routinely accept one and ignore it, so an unused rest param is not
; a finding.  We still shadow-check it, but pre-mark its used-box #t so it is
; never reported unused (and, being the last/trailing slot, it does not mask a
; genuine trailing-unused fixed param -- there is none after a rest).
(def %add-rest-name (fn (_ pn scope)
  (%shadow-check! pn scope)
  (pair (pair pn (list #t)) scope)))

(def %add-params (fn (self params scope)
  (match
    ((null? params) scope)
    ((symbol? params) (%add-rest-name (%cvt params %lint-string-type) scope))   ; improper tail = rest
    ((pair? params)
      ; A bare `param` symbol is the flattened remnant of an inline-doc rest
      ; param `. (param NAME TYPE "desc")` (the reader flattens `. (list)`):
      ; the NEXT element is the real rest-param name; add it and stop, since
      ; everything after is doc metadata (TYPE, description), not params.
      (if (if (symbol? (first params)) (str=? (%cvt (first params) %lint-string-type) "param") #f)
        (if (pair? (rest params))
          (%add-rest-name (%param-name (first (rest params))) scope)
          scope)
        (self (rest params) (%add-param-name (%param-name (first params)) scope))))
    (#t scope))))

(def %scope-add! (fn (_ name)
  (%set-first! %lint-scope (pair (pair name (list #f)) (first %lint-scope)))))

; A reference resolved to a local: find it in scope, flip its used-box to #t,
; and return #t.  Return () when name is not a local (a free/global reference).
; This is how we learn which locals are actually used.  Walks from the head, so
; the INNERMOST binding of a shadowed name is the one marked (lexically correct).
(def %scope-mark-used! (fn (self name scope)
  (if (null? scope) (%name-set-has? (first %lint-sibling-set) name)
    (if (str=? name (first (first scope)))
      (do (%set-first! (rest (first scope)) #t) #t)
      (self name (rest scope))))))

; When a scope frame closes, the entries added since `saved` are this frame's
; own locals (the prefix of the scope list before `saved`).  Warn "unused" for
; any whose used-box is still #f.  We find the prefix by LENGTH difference, not
; by eq? on the `saved` tail: GC can relocate heap pairs between write-stack
; callbacks, so pointer identity is unsafe.  `_` is exempt.
(def %check-unused! (fn (self entries n)
  (when (if (> n 0) (pair? entries) #f)
    (do (when (if (str=? (first (first entries)) "_") #f
              (not (first (rest (first entries)))))
          (%warn! "unused" (first (first entries))))
        (self (rest entries) (- n 1))))))

(def %frame-unused! (fn (_ saved)
  (%check-unused! (first %lint-scope)
    (- (%length (first %lint-scope)) (%length saved)))))

; Parameters are POSITIONAL: a middle unused param cannot be dropped without
; shifting the ones after it, and fixed-signature callbacks (e.g. a reader's
; (_ buffer score chr)) must declare slots they don't all use.  So we flag only
; TRAILING unused params -- walking from the last param backward (entries are in
; reverse source order) and stopping at the first one that IS used.  `_` is
; never flagged but does not stop the scan (an ignored trailing slot is fine).
(def %check-trailing-unused! (fn (self entries n)
  (when (if (> n 0) (pair? entries) #f)
    (unless (first (rest (first entries)))
      (do (unless (str=? (first (first entries)) "_")
            (%warn! "unused" (first (first entries))))
          (self (rest entries) (- n 1)))))))

; Does `form` reference a symbol named `name` (recursively, skipping '...
; data)?  Used to recognise the rebind idiom (let ((x (f x))) ...): a let-var
; whose init mentions the name it shadows is a deliberate refinement, not an
; accidental hide, so it should not be flagged as a shadow.
(def %form-mentions? (fn (self name form)
  (if (pair? form)
    (if (if (symbol? (first form)) (str=? (%cvt (first form) %lint-string-type) "lit") #f)
      #f
      (if (self name (first form)) #t (self name (rest form))))
    (if (symbol? form) (str=? (%cvt form %lint-string-type) name) #f))))

; --- Traversal core ---

; Walk one form: write dispatches a list to the list handler, a symbol to the
; symbol handler, anything else to its own (harmless) writer.  nil is skipped.
(def %lint-form (fn (_ form) (unless (null? form) (do (%lint-write form) ()))))

; Walk a body/clause sequence; a leading binding form adds its name for the rest.
(def %lint-seq (fn (self forms)
  (unless (null? forms)
    (if (pair? forms)
      ; Adjacent output calls in a SEQUENCE are one variadic call (#291);
      ; warn (advisory) so the swept unary chains do not grow back.
      ; Branch arms are not sequences and never reach here adjacently.
      (do (when (if (Lint %lint-out-verb? (first forms))
                  (if (pair? (rest forms)) (Lint %lint-out-verb? (first (rest forms))) #f)
                  #f)
            (%warn! "display-chain" (%cvt (first (first forms)) %lint-string-type)))
          (Lint %lint-note-helper! (first forms) (rest forms))
          (%lint-form (first forms))
          (when (%lint-binds? (first forms))
            (let ((bn (%lint-bound-name (first forms))))
              ; %lint-def already added this name to the persistent scope (its
              ; else-branch does no save/restore).  Re-adding would create a
              ; second box that nothing marks -> a phantom "unused".  Only add
              ; when it is not already in scope.
              (unless (%scope-has-name? bn (first %lint-scope)) (%scope-add! bn))))
          (self (rest forms)))
      (%lint-form forms)))))

; --- first/rest argument check ---

; True when arg is a quoted non-list literal: 'X with X neither pair nor
; nil -- exactly (first 'sym) / (rest 'sym), the static form of the crash.
; Compared by name (the head symbol is fresh -- it is part of the walked form).
(def %lint-literal-non-list? (fn (_ arg)
  (if (pair? arg)
    (if (if (symbol? (first arg)) (str=? (%cvt (first arg) %lint-string-type) "lit") #f)
      (let ((x (first (rest arg))))
        (if (null? x) #f (if (pair? x) #f #t)))
      #f)
    #f)))

(def %lint-first-rest (fn (_ form)
  (when (%lint-literal-non-list? (first (rest form)))
    (%set-first! %lint-issues
      (pair (%cvt (first form) %lint-string-type) (first %lint-issues))))
  (%lint-seq form)))            ; record use of first/rest + recurse into the arg

; --- def-in-tail-position leak check ---
;
; A `def` in a fn/op body's TAIL position binds GLOBALLY, not locally: TCO pops
; the closure frame before the tail runs, so `def` sees an empty save-stack and
; writes to the global BST -- silently clobbering any caller variable of the
; same name.  The fix is always `let`.  From each fn/op body's last form we
; descend the "leak zone" -- through `do` (every form), `if`/`when`/`unless`
; (branches) and `match` (clause results) -- recording each `def` found.  We
; STOP at `let`/`fn`/`op`/`guard`/calls: those push a fresh frame, ending the
; zone (their inner defs are local again).

; Last element of a list (the tail/return form of a body).
(def %last (fn (self xs)
  (if (pair? xs) (if (pair? (rest xs)) (self (rest xs)) (first xs)) xs)))

(def %lint-leak! (fn (_ form)
  (%set-first! %lint-leaks (pair (%lint-bound-name form) (first %lint-leaks)))))

(def %lint-leak-scan (fn (_ form)
  (when (and (pair? form) (symbol? (first form)))
    (let ((h (%cvt (first form) %lint-string-type)))
      (match
        ((str=? h "def")    (%lint-leak! form))
        ((str=? h "do")     (%lint-leak-list (rest form)))
        ((str=? h "if")     (%lint-leak-list (rest (rest form))))      ; then/else
        ((str=? h "when")   (%lint-leak-list (rest (rest form))))
        ((str=? h "unless") (%lint-leak-list (rest (rest form))))
        ((str=? h "match")  (%lint-leak-clauses (rest form)))
        (#t ())))))) ; non-list / non-symbol head: nothing to flag

(def %lint-leak-list (fn (self forms)
  (when (pair? forms) (do (%lint-leak-scan (first forms)) (self (rest forms))))))

; match clause = (test result); the result form is in tail position.
(def %lint-leak-clauses (fn (self clauses)
  (when (pair? clauses)
    (do (when (pair? (first clauses)) (%lint-leak-scan (first (rest (first clauses)))))
        (self (rest clauses))))))

; --- Per-form handlers (scope-aware; scope holds name strings) ---

(def %lint-fn (fn (_ form)
  (def saved (first %lint-scope))
  (def self-name (first (Lint %lint-self-name)))
  (%set-first! (Lint %lint-self-name) ())
  (%set-first! (Lint %lint-no-shadow) (first (Lint %lint-carried)))
  (%set-first! (Lint %lint-carried) ())
  (%set-first! %lint-scope
    (let ((ps (first (rest form))))
      ; (def go (fn (go i) ...)): the self slot named for the definition is
      ; the same function as the name it would hide, so it is no shadow.
      (if (if (null? self-name) #f
            (if (pair? ps) (if (symbol? (first ps)) (str=? (%cvt (first ps) %lint-string-type) self-name) #f) #f))
        (%add-params (rest ps) (pair (pair self-name (list #f)) saved))
        (%add-params ps saved))))
  (%set-first! (Lint %lint-no-shadow) ())
  (def params (first %lint-scope))               ; param entries (boxes shared with scope)
  (def nparams (- (%length params) (%length saved)))
  (%lint-seq (rest (rest form)))
  (%lint-leak-scan (%last (rest (rest form))))   ; flag def in the body's tail
  (%check-unused! (first %lint-scope)            ; body-level defs above params: any unused is dead
    (- (%length (first %lint-scope)) (%length params)))
  (%check-trailing-unused! params nparams)       ; params: only trailing unused (positional)
  (%set-first! %lint-scope saved)))

(def %lint-op (fn (_ form)
  (def saved (first %lint-scope))
  ; The env slot may be () -- "ignore the caller env", legal at runtime
  ; (x-logo's logo-repl) -- so only a SYMBOL adds a scope entry.  %cvt
  ; on the nil slot answered nil (catalogue misses are silent), and that nil
  ; NAME later reached str=? -- an unchecked C prim -- and crashed.
  (%set-first! %lint-scope
    (let ((envp (first (rest (rest form)))))
      (if (symbol? envp)
        (pair (pair (%cvt envp %lint-string-type) (list #f))                     ; env var entry
              (%add-params (first (rest form)) saved))
        (%add-params (first (rest form)) saved))))
  (def params (first %lint-scope))                      ; params + env var (boxes shared)
  (def nparams (- (%length params) (%length saved)))
  (%lint-seq (rest (rest (rest form))))
  (%lint-leak-scan (%last (rest (rest (rest form)))))   ; flag def in the body's tail
  (%check-unused! (first %lint-scope)
    (- (%length (first %lint-scope)) (%length params)))
  (%check-trailing-unused! params nparams)
  (%set-first! %lint-scope saved)))

(def %lint-let-bindings (fn (self bindings)
  (unless (null? bindings)
    (do (%lint-form (first (rest (first bindings))))   ; init in current scope
        (let ((vn (%cvt (first (first bindings)) %lint-string-type)))
          ; skip the rebind idiom (let ((x (f x))) ..): init mentions x -> a
          ; deliberate refinement, not an accidental hide
          (unless (%form-mentions? vn (first (rest (first bindings))))
            (%shadow-check! vn (first %lint-scope)))   ; let-var hiding an enclosing local
          (%scope-add! vn))
        (self (rest bindings))))))

; A letrec (the rest argument, from a construct declared (scope . letrec):
; Kernel's $letrec, Scheme's letrec; no platform form) puts every binding's
; name in scope before any init is read, so a helper may call itself or a
; sibling.
(def %lint-let (fn (_ form . rec)
  (def saved (first %lint-scope))
  (def a (first (rest form)))
  (if (symbol? a)
    (do (%scope-add! (%cvt a %lint-string-type))              ; named let
        (%lint-let-bindings (first (rest (rest form))))
        (%lint-seq (rest (rest (rest form))))
        (%lint-leak-scan (%last (rest (rest (rest form))))))  ; let body has its own tail
    (do (if (null? rec)
          (%lint-let-bindings a)                       ; regular let
          (do ((fn (self bs)                           ; letrec: the names first
                 (unless (null? bs)
                   (do (let ((vn (%cvt (first (first bs)) %lint-string-type)))
                         (%shadow-check! vn (first %lint-scope))
                         (%scope-add! vn))
                       (self (rest bs)))))
               a)
              ((fn (self bs)                           ; then every init
                 (unless (null? bs)
                   (do (%lint-form (first (rest (first bs))))
                       (self (rest bs)))))
               a)))
        (%lint-seq (rest (rest form)))
        (%lint-leak-scan (%last (rest (rest form))))))
  (%frame-unused! saved)                               ; flag let-bindings never referenced
  (%set-first! %lint-scope saved)))

(def %lint-def (fn (_ form)
  (def name-part (first (rest form)))
  (def def-name (%cvt (if (pair? name-part) (first name-part) name-part) %lint-string-type))
  (Lint %inlined-scan def-name (rest (rest form)))
  ; a definition inside one marked hot is hot too
  (def hot-was (Lint %hot-enter! def-name))
  (if (pair? name-part)
    (let ((saved (first %lint-scope)))                 ; (def (name params) body)
        (%scope-add! (%cvt (first name-part) %lint-string-type))
        (%set-first! %lint-scope (%add-params (rest name-part) (first %lint-scope)))
        (%lint-ladder-scan (%cvt (first name-part) %lint-string-type) (rest (rest form)))
        (%lint-depth-scan  (%cvt (first name-part) %lint-string-type) (rest (rest form)))
        (%lint-seq (rest (rest form)))
        (%lint-leak-scan (%last (rest (rest form))))   ; def-form body has its own tail
        (%set-first! %lint-scope saved))
    (do (%scope-add! (%cvt name-part %lint-string-type))      ; (def name val): self-ref ok
        (%lint-ladder-scan (%cvt name-part %lint-string-type) (%ladder-at form 2))
        (%lint-depth-scan  (%cvt name-part %lint-string-type) (%ladder-at form 2))
        ; a (fn ...) value learns the name it is bound to (%lint-fn)
        (let ((v (first (rest (rest form)))))
          (when (if (pair? v) (if (symbol? (first v)) (str=? (%cvt (first v) %lint-string-type) "fn") #f) #f)
            (%set-first! (Lint %lint-self-name) (%cvt name-part %lint-string-type))))
        (%lint-form (first (rest (rest form))))))
  (%set-first! (Lint %lint-in-hot) hot-was)))

; (set! NAME (fn ...)) is the second half of a self-referential definition:
; a forward (def NAME ()) declares the name so the body can call itself, and
; the body arrives here.  It is a definition body, so it gets the scans a
; (def NAME ...) body gets -- %arity-collect already reads the two spellings
; together.  Without this the numeric tower's analyser states, which are all
; written this way, are invisible to both rules.
(def %lint-set (fn (_ form)
  (let ((target (first (rest form))))
    (when (symbol? target)
      (%lint-ladder-scan (%cvt target %lint-string-type) (%ladder-at form 2))
      (%lint-depth-scan  (%cvt target %lint-string-type) (%ladder-at form 2))))
  (%lint-form (first (rest form)))
  (%lint-form (first (rest (rest form))))))

(def %lint-guard (fn (_ form)
  (def clause (first (rest form)))
  (def saved (first %lint-scope))
  (%scope-add! (%cvt (first clause) %lint-string-type))  ; error var for the handler
  (def evar (first (first %lint-scope)))               ; its (name . used-box) entry
  (%lint-seq (rest clause))                            ; walk ALL handler forms
  ; Check only the error var.  A handler may `def` names that leak to the
  ; enclosing scope and are used by the body or elsewhere (e.g. fallback
  ; stubs); those are not locals, so reporting them unused would be wrong --
  ; only the error var's scope is truly the handler.
  (unless (str=? (first evar) "_")
    (unless (first (rest evar)) (%warn! "unused" (first evar))))
  (%set-first! %lint-scope saved)
  (%lint-seq (rest (rest form)))))                     ; body in outer scope

; A match clause evaluates ONE body expression -- anything after it is dead
; code, and the miss is silent: nothing errors, a side effect just never
; happens (#163: the Logo arity-0 branch ran its handler and never recursed).
; There is no legitimate multi-expression clause body, so no allowlist: every
; hit wants a do-wrap.  The warning name is the clause test's head symbol --
; NOT the test rendered: the walk runs with analysis handlers pushed on the
; LIST/SYMBOL write stacks, so io-write-to-str on a non-atom here would run the
; analyser, not the printer.
(def %lint-match (fn (_ form)
  (def %clause-extra? (fn (_ clause)
    (match
      ((not (pair? clause)) #f)
      ((not (pair? (rest clause))) #f)
      (#t (not (null? (rest (rest clause))))))))
  (def %clause-name (fn (_ test)
    (match
      ((pair? test) (if (symbol? (first test)) (%cvt (first test) %lint-string-type) "?"))
      ((symbol? test) (%cvt test %lint-string-type))
      (#t (guard (_ "?") (io-write-to-str test))))))
  ; A clause is a test and a body, not a call: walked as one, (#t cube)
  ; read as a send of the message cube to the value of #t, and cube was
  ; never counted as a use.  So each clause's forms are walked in turn.
  (def %scan (fn (self clauses)
    (unless (null? clauses)
      (do
        (when (%clause-extra? (first clauses))
          (%warn! "match-multi" (%clause-name (first (first clauses)))))
        (if (pair? (first clauses)) (%lint-seq (first clauses)) (%lint-form (first clauses)))
        (self (rest clauses))))))
  (%scan (rest form))))

; --- Multi-way ladder check (docs/code-quality.md 1.1 / 1.2) ---
;
; A nested `if` chain is a multi-way conditional written as a tower.  The
; tests do not have to compare one variable: three ifs nested through their
; else branches are four arms of one decision however they are spelled.
; `match` is an engine primitive -- `if` itself is derived from it -- and
; costs less than the chain it replaces as well as being flat, so there is no
; hot-path exemption: hot code converts first, not last.
;
; The key type changes the advice, so it rides the warning.  A chain whose
; arms compare one STRING against one name after another is not a
; conditional but a dispatch, and the class system is the dispatcher: the
; names become static methods of a class and the call is the lookup.  So
; "ladder" means rewrite as match, "dispatch" means home the names on a
; class.  Neither has a size: a dispatch is a dispatch at three names.

(def %ladder-min 3)        ; nested ifs before a chain is worth reporting

; (first ()) is UNDEFINED behaviour -- docs/spec.md: "Calling (first ()) is
; undefined" -- and in practice it segfaults.  This walk meets arbitrary
; source text, including one-element forms such as a bare (if) sitting in
; quoted data, so every step down a form goes through %ladder-at, which
; confirms the pair before taking its first.
(def %ladder-at (fn (self xs n)
  (if (not (pair? xs)) ()
    (if (= n 0) (first xs) (self (rest xs) (- n 1))))))

; The literal side of a comparison: a chain arm needs one.
(def %ladder-lit-label (fn (_ x)
  (match
    ((str? x) "str")
    ((number? x) "int")
    ((char? x) "int")
    (#t ()))))

; The equality spellings a ladder branches on.  `string=?` is here
; because the LANG BUNDLES use it -- 476 times across eight of them,
; and not once in this tree, which is why its absence went unseen:
; x-coreutils carried twenty-one unreported ladders written after this
; rule shipped.  A rule the linter cannot spell is advice nobody hears.
(def %ladder-cmp? (fn (_ h)
  (match
    ((str=? h "=") #t) ((str=? h "eq?") #t) ((str=? h "equal?") #t)
    ((str=? h "str=?") #t) ((str=? h "char=?") #t) ((str=? h "=?") #t)
    ((str=? h "string=?") #t)
    (#t #f))))

; One comparison's operands -> (varname . label), or nil when this is not a
; variable-against-literal test.  Either operand may be the literal.
(def %ladder-pair (fn (_ a b)
  (let ((ka (%ladder-lit-label b)))
    (if (if (symbol? a) (not (null? ka)) #f)
      (pair (%cvt a %lint-string-type) ka)
      (let ((kb (%ladder-lit-label a)))
        (if (if (symbol? b) (not (null? kb)) #f)
          (pair (%cvt b %lint-string-type) kb)
          ()))))))

; One comparison, in either spelling: the bare call (= c 40) or the
; subject-last method form (Str8 =? nm "upper"), whose head is the CLASS and
; whose selector sits second.
(def %ladder-cmp-test (fn (_ test)
  (match
    ((not (pair? test)) ())
    ((not (symbol? (first test))) ())
    ((%ladder-cmp? (%cvt (first test) %lint-string-type))
      (%ladder-pair (%ladder-at test 1) (%ladder-at test 2)))
    (#t
      (let ((sel (%ladder-at test 1)))
        (if (if (symbol? sel) (%ladder-cmp? (%cvt sel %lint-string-type)) #f)
          (%ladder-pair (%ladder-at test 2) (%ladder-at test 3))
          ()))))))

; A chain arm's test: one comparison, or an inlined `or` over the SAME
; variable -- (if T1 #t T2), the criterion 3.1 spelling -- which still selects
; one arm of the same dispatch.  %py-str-attr is why this matters: its
; 25-arm string dispatch reads as a 10-arm run without it, and lands in
; the wrong bucket.  Every leaf must agree on the variable; a compound
; over two DIFFERENT variables is a genuine decision and ends the chain.
(def %ladder-test (fn (self test)
  (let ((plain (%ladder-cmp-test test)))
    (match
      ((not (null? plain)) plain)
      ((not (pair? test)) ())
      ((not (symbol? (first test))) ())
      ((not (str=? (%cvt (first test) %lint-string-type) "if")) ())
      ((not (eq? (%ladder-at test 2) #t)) ())
      (#t
        (let ((a (self (%ladder-at test 1))))
          (if (null? a) ()
            (let ((b (self (%ladder-at test 3))))
              (if (null? b) ()
                (if (str=? (first a) (first b)) a ()))))))))))

; Arms of the chain rooted at this `if`, all testing `var`.  A chain runs
; down the ELSE branch: (if T1 A (if T2 B (if T3 C D))).
; How many `if`s the chain rooted here runs through its ELSE branches. A
; two-armed `if` has no else to continue into and ends the chain.
; A two-armed `if` has no else to continue into: %ladder-at answers nil
; there and the next step ends the chain, so it needs no special case.
(def %ladder-run (fn (self form)
  (match
    ((not (pair? form)) 0)
    ((not (symbol? (first form))) 0)
    ((not (str=? (%cvt (first form) %lint-string-type) "if")) 0)
    (#t (+ 1 (self (%ladder-at form 3)))))))

; Longest chain found in the def under analysis, as (count . label).
(def %ladder-best (list ()))

(def %ladder-note! (fn (_ n label)
  (let ((b (first %ladder-best)))
    (when (if (null? b) #t (> n (first b)))
      (%set-first! %ladder-best (pair n label))))))

; Heads whose subtree this walk does not enter.
;   lit  -- quoted DATA, not code: a ladder cannot live there, and the rest
;           of the linter skips it too (%lint-dispatch, %form-mentions?).
;   def  -- %lint-def reaches nested defs separately; the finding belongs
;           to the definition that actually holds the tower.
(def %ladder-skip? (fn (_ form)
  (if (symbol? (first form))
    (let ((h (%cvt (first form) %lint-string-type)))
      (if (str=? h "lit") #t (str=? h "def")))
    #f)))

; Walk the body for chain roots, keeping the longest.  Inner chains are
; visited too and simply lose the max, so no root bookkeeping is needed.
(def %ladder-walk (fn (self form)
  (when (pair? form)
    (unless (%ladder-skip? form)
      (do
        (when (if (symbol? (first form))
                (str=? (%cvt (first form) %lint-string-type) "if") #f)
          (let ((n (%ladder-run form)))
            ; A chain is a chain whatever its tests compare; the key label
            ; rides along only when the whole of it is keyed on one
            ; variable, because only then can a table replace it.
            (let ((vk (%ladder-test (%ladder-at form 1))))
              (%ladder-note! n
                (if (null? vk) ""
                  (if (= (Lint %ladder-keyed form (first vk)) n) (rest vk) ""))))))
        (%ladder-walk (first form))
        (self (rest form)))))))

; --- Depth check: depth x size (docs/code-quality.md 1.3) ---
;
; Neither number is a finding on its own, and the corpus says why.  Long and
; FLAT is a data table (syscalls-*.x, %arm64-table, %isa-catalogue) that only
; gets worse when split.  Deep and SMALL is a tight recursive walker, which
; is the idiom.  The defect is the pair: a definition deep enough to have to
; be held in the head AND large enough that it cannot be.
;
; Size is counted in NODES, not lines: the linter reads forms as data and
; has no line numbers, and a node count does not move when the formatter
; does.  Quoted data scores 1 -- a big literal table is not something the
; reader holds -- but an inner `def` is counted IN FULL, unlike the ladder
; walk which skips it.  Bodies here are written as runs of inner-`def`
; bindings (%cc-lower-loop has eighty), and skipping their subtrees scored
; a 377-line function at almost nothing.  %lint-def still scans each one
; on its own; the outer count is the one that says "this is too much".

; CALIBRATED against the corpus, not guessed.  At 250 nodes the rule found
; 83 definitions -- a smooth decay with no natural gap, median 349 -- and
; the low end is not defective: %sh-expand-dollar (x-ash, 15d/266) uses
; cond, keeps its two helpers local in a let, and says why in a comment.
; Depth does not separate that from %cc-lower-loop, which is the same 15
; deep and seven times the size; SIZE is the discriminator.  At 500 the
; finding set is 16, and every one of them is a definition nobody claims
; is fine.  A report that flags good code is a report people learn to skip.
(def %depth-min 12)
(def %nodes-min 500)

; (depth . nodes) for one form.
(def %depth-nodes-of (fn (_ form)
  (if (not (pair? form)) (pair 0 1)
    (if (if (symbol? (first form)) (str=? (%cvt (first form) %lint-string-type) "lit") #f)
      (pair 1 1)
      (let ((s (%depth-nodes-elems form 0 0)))
        (pair (+ 1 (first s)) (+ 1 (rest s))))))))

; Fold %depth-nodes-of over a form's elements, keeping the deepest and the
; total.
(def %depth-nodes-elems (fn (self xs d n)
  (if (not (pair? xs)) (pair d n)
    (let ((s (%depth-nodes-of (first xs))))
      (self (rest xs)
            (if (> (first s) d) (first s) d)
            (+ n (rest s)))))))

(def %lint-depth-scan (fn (_ name body)
  (let ((s (%depth-nodes-of body)))
    (when (if (>= (first s) %depth-min) (>= (rest s) %nodes-min) #f)
      (%warn! "depth"
        (Str8 append (Str8 append (Str8 append (Str8 append name "/")
          (%cvt (first s) %lint-string-type)) "d/") (%cvt (rest s) %lint-string-type)))))))

; Report at most one finding per definition, named NAME/ARMS so the count
; survives into the wrapper's flat label listing.
(def %lint-ladder-scan (fn (_ name body)
  (%set-first! %ladder-best ())
  (%ladder-walk body)
  (let ((b (first %ladder-best)))
    (unless (null? b)
      (when (>= (first b) %ladder-min)
        (%warn!
          (if (str=? (rest b) "str") "dispatch" "ladder")
          (Str8 append (Str8 append name "/") (%cvt (first b) %lint-string-type))))))))

(def %lint-quasi (fn (self form)
  (unless (null? form)
    (when (pair? form)
      (if (if (symbol? (first form)) (str=? (%cvt (first form) %lint-string-type) "unquote") #f)
          (%lint-form (first (rest form)))
        (if (if (symbol? (first form)) (str=? (%cvt (first form) %lint-string-type) "unquote-splicing") #f)
            (%lint-form (first (rest form)))
          (do (self (first form)) (self (rest form)))))))))

; --- Value-call dispatch ---
; (Subject selector args...) -- when the head resolves to a NON-callable
; value (a class or instance), the call routes through class-call-handler
; and the second element is a MESSAGE NAME: data, never a variable
; reference.  Recording it as a use made every method spelling (`append`,
; `close`, ...) read "Undefined" in class-call-heavy code (the apps).
; Heads that are locals or unbound keep plain call analysis -- their values
; are unknown statically, so nothing can be assumed about element 2.  A
; head resolves in the file's module environment when the file is a scoped
; module (the rest of %lint-scope), so a module-private value is a subject
; too.
; --- def-class ---
; Class names def-class'd in the FILE: a value call through one
; dispatches its selector as a message name (x/type/class.x), so the
; subject test below must say yes even though the name is in scope.
; (doc TARGET meta...): a pair target is a real definition to walk; a
; bare-symbol target documents a REGISTRY name (doc-prims.x, str.x) --
; not a value reference, so it must not count as a use.

(def %lint-class-names (list ()))

; Sibling method names of the class currently being walked: instance
; methods call each other bare, and the calling convention also binds
; recur (self-reference) and the field/set-field! accessors.

; (method NAME (self params...) body...) -- a named fn, shifted one.
; The method NAME is a member, not a global: never recorded, so it can
; neither collide nor count as unused; selectors that call it ride the
; class-call skip.

         ; (name value "doc"): the value is code

; Collect a class body's method NAMES (through static and doc wrappers):
; they are bound as siblings inside every method of that class.


; Order independence: file-bottom loader code may call (Class ...) before
; the reversed-or-not walk reaches the def-class, so class NAMES register
; in a pre-pass (like %arity-collect).

(def %lint-value-subject? (fn (_ head)
  (match
    ((not (symbol? head)) #f)
    ; A class defined in this file IS in scope -- but a call through it
    ; dispatches the selector as a message, so it is a subject.
    ((%member-str? (%cvt head %lint-string-type) (first %lint-class-names)) #t)
    ((%scope-has-name? (%cvt head %lint-string-type) (first %lint-scope)) #f)
    (#t (guard (_ #f)
      (let ((v (eval (str->sym (%cvt head %lint-string-type)) (rest %lint-scope))))
        (match
          ((null? v) #f)
          ((procedure? v) #f)
          ((operative? v) #f)
          (#t #t))))))))

; (subject X ...) where the subject is a bound local (self, an instance,
; a named-let var) and X resolves nowhere: under value-call dispatch X
; is a message name, not a variable.  Narrow on purpose: a BOUND first
; argument (plain fn self-recursion passing a local) still records
; normally; only a name that would have been a guaranteed false
; 'undefined' is treated as a message.  The cost: a genuine typo in
; that exact position is not flagged -- statically undecidable under
; value-call dispatch, adjudicated toward zero false positives.
(def %lint-member-send? (fn (_ form)
  (match
    ((not (symbol? (first form))) #f)
    ((not (%scope-has-name? (%cvt (first form) %lint-string-type) (first %lint-scope))) #f)
    ((not (pair? (rest form))) #f)
    ((not (symbol? (first (rest form)))) #f)
    ((%scope-has-name? (%cvt (first (rest form)) %lint-string-type) (first %lint-scope)) #f)
    (#t (guard (_ #t)
      (do (eval! (str->sym (%cvt (first (rest form)) %lint-string-type))) #f))))))

; Computed subject: ((self %d) keys ...) -- a pair-headed call whose
; second element is an unresolvable symbol is a value-call send; the
; head expression lints on its own, the message name is skipped.
; Dispatched from the non-symbol-head path of %lint-dispatch.

; Block-form sends -- (subject sel (names ...) body ...) -- bind the names for
; everything after them (x/type/block.x).  The recogniser and its selector
; table are homed on Lint (below), so this file's top level does not grow.
(def %lint-call (fn (_ form)
  (match
    ((Lint %lint-block-form? form) (Lint %lint-block-form! form))
    ((if (%lint-value-subject? (first form))
       (symbol? (first (rest form))) #f)
      (do (%lint-form (first form))          ; the subject is a real use
          ; An operative static takes its arguments unevaluated -- (Type named
          ; STRING) -- so they are not references; the class says whether
          ; the selector names an operative.  Anything unresolvable walks the arguments.
          ; A block-form selector is stored as an operative too (x/type/block),
          ; but a send not in block form, (List all? (fn ...) xs), evaluates
          ; every argument, so its arguments are references.
          (if (guard (_ #f)
                (let ((subject (eval (str->sym (%cvt (first form) %lint-string-type)) (rest %lint-scope)))
                      (sel (%cvt (first (rest form)) %lint-string-type)))
                  (match
                    ((not (class? subject)) #f)
                    ((%member-str? sel (Lint %lint-block-selectors)) #f)
                    (#t (operative? (class-static-ref subject (str->sym sel)))))))
            ()
            (%lint-seq (rest (rest form))))))   ; selector skipped, args walked
    ((%lint-member-send? form)
      (do (%lint-form (first form))          ; self is a real use (the param)
          (%lint-seq (rest (rest form)))))   ; member name skipped, args walked
    (#t (%lint-seq form)))))

; (method-ref Target sel) -- Target is evaluated, sel is a MESSAGE NAME
; (x/type/class.x): walk the subject, skip the selector.
(def %lint-method-ref (fn (_ form)
  (%lint-form (first (rest form)))
  (%lint-seq (rest (rest (rest form))))))

; --- Default hook implementations (tools/dev/lint.x overrides these) ---

(set! %lint-binds? (fn (_ form)
  (when (and (pair? form) (symbol? (first form)))
    (str=? (%cvt (first form) %lint-string-type) "def"))))

(set! %lint-bound-name (fn (_ form)
  (let ((np (first (rest form))))
    (%cvt (if (pair? np) (first np) np) %lint-string-type))))

; Hardcoded special forms (by name); everything else is a function call.
; A head that names a local in scope -- a parameter called op, a let
; variable called first -- is the local, and the form is a call: the
; construct reader would take its arguments for a parameter list.
(set! %lint-dispatch (fn (_ form)
  (def head (first form))
  (if (not (symbol? head))
    (if (Lint %lint-block-form? form) (Lint %lint-block-form! form) (%lint-seq form))
    (let ((h (%cvt head %lint-string-type)))
      (match
        ((%scope-has-name? h (first %lint-scope)) (%lint-call form))
        ((str=? h "fn")    (%lint-fn form))
        ((str=? h "op")    (%lint-op form))
        ((str=? h "let")   (%lint-let form))
        ((str=? h "def")   (%lint-def form))
        ((str=? h "set!")  (%lint-set form))
        ((str=? h "guard") (%lint-guard form))
        ((str=? h "quasi") (%lint-quasi (rest form)))
        ((str=? h "lit")   ())
        ((str=? h "if")    (%lint-seq (rest form)))
        ((str=? h "do")    (%lint-seq (rest form)))
        ((str=? h "match") (%lint-match form))
        ((str=? h "first") (%lint-first-rest form))
        ((str=? h "rest")  (%lint-first-rest form))
        ((str=? h "method-ref") (%lint-method-ref form))
        (#t                (%lint-call form)))))))

; --- Arity + non-callable checks ---
;
; x-lang fn calls are lenient: missing args bind to nil, extra are ignored, so
; a wrong-arity call never errors -- only the linter catches it.  We collect
; arities of file-local named fns in a pre-pass and flag mismatching calls.  A
; fn's first param is the implicit self, so callable arity = (proper params) -
; 1; an improper tail (. rest) means variadic (a minimum only).

(def %lint-arity (list ()))   ; alist: (name . (min . variadic?))


(def %params-arity (fn (self params n)   ; -> (proper-count . variadic?)
  (if (null? params) (pair n #f)
    (if (pair? params)
      ; A bare `param` symbol element is the flattened remnant of an inline-doc
      ; rest param `. (param NAME ...)` (the reader flattens `. (list)`), so the
      ; rest is variadic.  (A param literally named `param` is vanishingly rare.)
      (if (if (symbol? (first params)) (str=? (%cvt (first params) %lint-string-type) "param") #f)
        (pair n #t)
        (self (rest params) (+ n 1)))
      (pair n #t))))) ; bare symbol tail -> rest param

(def %fn-arity (fn (_ fn-form)           ; (fn PARAMS body) -> (callable-min . variadic?)
  ; A fn's first param is the implicit self, so callable = params - 1 -- except
  ; (fn () ...) has NO self slot, so floor at 0 (0 params -> 0 callable, not -1).
  (let ((pa (%params-arity (first (rest fn-form)) 0)))
    (pair (if (< (first pa) 1) 0 (- (first pa) 1)) (rest pa)))))

(def %arity-record (fn (_ name val)
  (when (if (pair? val) (symbol? (first val)) #f)
    (when (if (str=? (%cvt (first val) %lint-string-type) "fn") (symbol? name) #f)
      (%set-first! %lint-arity
        (pair (pair (%cvt name %lint-string-type) (%fn-arity val)) (first %lint-arity)))))))

; Pre-pass over top-level (def NAME (fn ..)) / (set! NAME (fn ..)).
(def %arity-collect (fn (self forms)
  (when (pair? forms)
    (do (let ((f (%lint-unwrap-doc (first forms))))
          (when (if (pair? f) (symbol? (first f)) #f)
            (when (if (str=? (%cvt (first f) %lint-string-type) "def") #t
                  (str=? (%cvt (first f) %lint-string-type) "set!"))
              (%arity-record (first (rest f)) (first (rest (rest f)))))))
        (self (rest forms))))))

(def %lint-check-arity (fn (_ form)
  (let ((h (first %lint-head-cell)))
    (unless (null? h)
      (let ((entry (%assoc-str h (first %lint-arity))))
        (unless (null? entry)
          (let ((nargs (- (%length form) 1))
                (mn (first (rest entry)))
                (vararg (rest (rest entry))))
            (when (if vararg (< nargs mn) (not (= nargs mn)))
              (%warn! "arity" h)))))))))

; A code form whose head is a '... form calls a non-function (it
; evaluates to a symbol/value, not a procedure) -- a clear bug.  We do NOT
; flag a bare-literal head (number/string/char): such a list is usually DATA
; passed unevaluated to an operative (e.g. ("0" 0) as a pad spec), which the
; linter cannot distinguish from a call.
(def %lint-noncallable? (fn (_ head)
  (if (pair? head)
    (if (symbol? (first head)) (str=? (%cvt (first head) %lint-string-type) "lit") #f)
    #f)))

; --- Malformed core form check ---
; Minimum total length for forms whose structure is required.  x-lang is
; lenient at runtime (a missing piece just becomes nil), so a structurally
; short core form is a silent mistake.
(def %lint-min-len (fn (_ h)
  (match
    ((str=? h "if") 3)              ; (if cond then [else])
    ((str=? h "def") 3)             ; (def name value)
    ((str=? h "set!") 3)            ; (set! name value)
    ((str=? h "fn") 2)              ; (fn params [body...])
    ((str=? h "op") 3)              ; (op params env [body...])
    ((str=? h "let") 2)             ; (let bindings [body...])
    (#t 0))))                       ; 0 = no minimum

(def %lint-check-malformed (fn (_ form)
  (let ((h (first %lint-head-cell)))
    ; a local named after a construct is the local, called: no shape to hold
    (unless (if (null? h) #t (%scope-has-name? h (first %lint-scope)))
      (let ((mn (%lint-min-len h)))
        (when (if (= mn 0) #f (< (%length form) mn))
          (%warn! "malformed" h)))))))

; --- The write handlers ---

; SYMBOL: record its NAME unless bound or already seen.
(def %lint-symbol-handler (fn (_ sym)
  (let ((name (%cvt sym %lint-string-type)))
    ; A #/.../ spelling is a reader-macro literal (regex), not a variable
    ; reference -- the linter reads the file as data, so the macro never
    ; ran.  Two byte compares (#344): the (Str8 starts? ...) spelling
    ; cost ~6 dispatches and a substring per symbol occurrence.
    (unless (if (< (str-byte-len name) 2) #f
              (if (eq? 35 (%char->integer (str-byte-ref name 0)))
                  (eq? 47 (%char->integer (str-byte-ref name 1))) #f))
      (unless (%scope-mark-used! name (first %lint-scope))   ; local ref -> mark its box used
        (unless (%name-set-has? (first %lint-uses-set) name)
          (%name-set-add! (first %lint-uses-set) name)
          (%set-first! %lint-uses (pair name (first %lint-uses)))))))
  ()))

; LIST: run the head/arity checks, then delegate to the (swappable) dispatch.
; Doing the checks here (not in %lint-dispatch) means both the lib's default
; dispatch and tools/dev/lint.x's construct-table override get them for free.
(def %lint-list-handler (fn (_ form)
  ; The head converts ONCE here (#344); every consumer below (and the
  ; driver's dispatch override) reads %lint-head-cell instead of
  ; re-running the conversion catalogue.
  (%set-first! %lint-head-cell
    (if (symbol? (first form)) (guard (_ ()) (%cvt (first form) %lint-string-type)) ()))
  (when (%lint-noncallable? (first form))
    (%warn! "call-nonfn" (guard (_ "?") (%cvt (first form) %lint-string-type))))
  (%lint-check-arity form)
  (%lint-check-malformed form)
  ; A literal argument against the callee's annotation (see Lint
  ; %lint-annot-call!).  The arguments are looked over here and the class is
  ; asked only when one of them is a literal: a send per node is what the
  ; walk avoids.
  (unless (null? (first %lint-head-cell))
    (when ((fn (go xs)
             (match
               ((not (pair? xs)) #f)
               ((null? (first xs)) #t)
               ((symbol? (first xs))
                 (if (eq? (first xs) (lit #t)) #t
                   (if (eq? (first xs) (lit #f)) #t (go (rest xs)))))
               ((pair? (first xs))
                 (if (eq? (first (first xs)) (lit lit)) #t (go (rest xs))))
               (#t #t)))
           (rest form))
      (Lint %lint-annot-call! (first %lint-head-cell) form)))
  ; A bit operation given a wide decimal literal (see Lint
  ; %lint-wide-token).  The heads are compared here and the class is asked
  ; only on a match: a send per node is what the walk avoids.
  (let ((h (first %lint-head-cell)))
    (unless (null? h)
      (when (< (str-byte-len h) 6)
        (when (match
                ((str=? h "&") #t) ((str=? h "|") #t)
                ((str=? h "^") #t) ((str=? h "~") #t) ((str=? h "<<") #t)
                ((str=? h ">>") #t) ((str=? h "int&") #t) ((str=? h "int|") #t)
                ((str=? h "int<<") #t) ((str=? h "int>>") #t) (#t #f))
          (Lint %lint-wide-args! (rest form))))))
  ; ((fn (self i) ...) i): the call is right here
  (when (Lint %lint-fn-form? (first form))
    (%set-first! (Lint %lint-carried)
      (Lint %lint-carried-of (Lint %lint-after-self (first form)) (list (rest form)))))
  ; provide is handled here, ahead of either dispatch, so the construct
  ; table (which declares it skip) and the default agree on it
  (if (if (null? (first %lint-head-cell)) #f
        (if (str=? (first %lint-head-cell) "provide")
          (not (%scope-has-name? "provide" (first %lint-scope))) #f))
    (Lint %lint-provide form)
    (%lint-dispatch form))
  ()))

(def %lint-push (fn (_)
  (type-push-write %lint-list-type %lint-list-handler)
  (type-push-write %lint-symbol-type %lint-symbol-handler)))

(def %lint-pop (fn (_)
  (%type-pop-write %lint-list-type)
  (%type-pop-write %lint-symbol-type)))

; --- Analysis entry points ---

; --- The Lint class: the cold analysis surface (#percent-globals) ---
; The pin.x treatment, applied to the class/doc/prepass analysers added
; with the lib-wide sweep: homed as %-statics so the file stays inside
; its shrinking %-globals budget.  The per-form walk core (scope ops,
; handlers, send rules) stays as %-defs on MEASURED hot-path grounds:
; it runs per node of every form of every swept file.
(def-class Lint ()
  (static
    (%lint-sweep-at 20000000 "Heap objects, live and garbage, past which the walk sweeps before the next top-level form")
    ; x has no automatic GC, and the walk makes garbage at every node: every
    ; call in the analysers allocates its frame.  Linting x-coreutils's
    ; cu/text.x (1,697 lines) made 130M objects, all of it garbage by the end
    ; of the form that made it, and none of it freed until the file ended --
    ; an 8.0 GB footprint for the lint step, where the linter's own boot
    ; floor is 1.75 GB.  A sweep between top-level forms once the count
    ; passes the threshold keeps the heap near the threshold instead.  The
    ; sweeping is the same work in total -- the same garbage, swept sooner --
    ; plus a mark of the live set, a few hundred thousand objects, per sweep.
    ;
    ; The count is the base's alloc-count cell, which the engine keeps as it
    ; allocates and frees.  (Heap count) answers the same number by walking
    ; the heap, one step an object, and asked once a form it doubled the
    ; lint step's CPU.
    (%lint-alloc-cell (%reflect-base-cell (lit alloc-count)) "The base's count of allocated objects, live and garbage")
    (method %lint-sweep! (self)
      (if (> (%cell-int (first (Lint %lint-alloc-cell))) (Lint %lint-sweep-at))
        ((prim-ref (lit heap) (lit collect)))
        ()))
    (%lint-class-siblings (list ()) "Sibling method names of the class being walked")
    (%lint-class-sibling-set (list ()) "The same names as a name set, () for a class with no methods")
    ; A name set of NAMES, made once a file and once a class, so it is the
    ; one set operation homed here rather than beside the other three.
    (method %name-set-of (self names)
      (let ((set (Vector make %name-slots ())))
        (%for-each (fn (_ nm) (%name-set-add! set nm)) names)
        set))
    (%lint-self-name (list ()) "The name a (def NAME (fn ...)) binds, for that fn's self slot")
    ; A loop helper's parameter that its call fills with the outer variable
    ; of the same name carries that variable on, as (let ((x (f x)))) refines
    ; it, and is no shadow:
    ;   (method unfold (self pred f g seed)
    ;     (def go (fn (self seed acc) ...)) (go seed ()))
    ; Only the exact idiom: every call of the helper in the rest of the
    ; sequence -- or the one call of a fn applied where it stands -- passes
    ; the parameter's own name in the parameter's own position.  A helper fed
    ; anything else, ((fn (self k i) ...) 0 i), still shadows.
    (%lint-carried (list ()) "Parameter names the next fn walked carries from its call")
    (%lint-no-shadow (list ()) "Parameter names of the fn being entered that are no shadow")
    ; --- Wide decimal literals ---
    ; A decimal integer literal that does not fit a 4-byte word reads there
    ; as a Bigint once x/num/bigint is loaded, and the bit operators and the
    ; integer doors take a word: (& b 2147483648) raised on linux/arm/v7, and
    ; (int& x 4294967295) masked with the object's word and answered wrongly.
    ; A hex literal reads the word's bits on either word, so a bit pattern is
    ; written in hex.
    ;
    ; The walk sees read forms, where 4294967295 and 0xFFFFFFFF are one
    ; value, so the spelling is kept at the read: while the reader is armed
    ; (%lint-arm-source!), such a token reads as
    ;   (lit (%wide-decimal "4294967295"))
    ; which the walk skips as it skips any literal, and the list handler
    ; reports where it is an argument of a bit operation.
    ;
    ; Only there.  A wide decimal anywhere else is a number: an epoch offset
    ; of 2208988800 or a modulus of 4294967296 is meant to read as a Bigint
    ; on a 4-byte word, and in hex it would read as the word's bits, a
    ; different number.  A def does not say which its value is, so a mask
    ; bound by a def and used later is not reported.
    (%lint-word-max "2147483647" "The largest integer a 4-byte word holds, as its digits")
    (%lint-word-min "2147483648" "The digits of the smallest integer a 4-byte word holds")
    (%lint-int-type ((prim-ref (lit type) (lit by-atom)) ((prim-ref (lit type) (lit of)) 0)) "The integer type, whose read stack the arming pushes on")
    (%lint-read-saved (list ()) "The integer type's read stack as it was before arming")
    ; Whether the digits of TOK from byte I on, N of them, are past LIMIT,
    ; a string of ten digits: more digits are, fewer are not, and ten compare
    ; byte by byte.
    (method %lint-digits-past? (self tok i n limit)
      (match
        ((< 10 n) #t)
        ((< n 10) #f)
        (#t ((fn (go k)
               (if (= k 10) #f
                 (let ((a (%char->integer (str-byte-ref tok (+ i k))))
                       (b (%char->integer (str-byte-ref limit k))))
                   (match ((< b a) #t) ((< a b) #f) (#t (go (+ k 1)))))))
             0))))
    ; The marker for the integer token TOK when it is a decimal that does not
    ; fit a 4-byte word; nil for any other token, a hex one among them.
    (method %lint-wide-token (self tok)
      (let ((len (str-byte-len tok)))
        (def neg (if (< 0 len) (eq? 45 (%char->integer (str-byte-ref tok 0))) #f))
        (def start (if (< 0 len)
                     (if (if neg #t (eq? 43 (%char->integer (str-byte-ref tok 0)))) 1 0)
                     0))
        ; past the leading zeros; a byte that is no digit ends the scan with
        ; nil, which is how 0x10 leaves
        (def digits? (fn (digits? i)
          (if (= i len) #t
            (let ((c (%char->integer (str-byte-ref tok i))))
              (if (if (< c 48) #t (< 57 c)) #f (digits? (+ i 1)))))))
        (def skip (fn (skip i)
          (if (if (< i len) (eq? 48 (%char->integer (str-byte-ref tok i))) #f) (skip (+ i 1)) i)))
        (if (if (< start len) (digits? start) #f)
          (let ((i (skip start)))
            (if (self %lint-digits-past? tok i (- len i)
                  (if neg (Lint %lint-word-min) (Lint %lint-word-max)))
              (list (lit lit) (list (lit %wide-decimal) tok))
              ()))
          ())))
    ; The token of ARG when it is the marker, else nil.
    (method %lint-wide-of (self arg)
      (if (if (pair? arg) (pair? (rest arg)) #f)
        (let ((m (first (rest arg))))
          (if (if (pair? m) (if (symbol? (first m)) (pair? (rest m)) #f) #f)
            (if (str=? (%cvt (first m) %lint-string-type) "%wide-decimal") (first (rest m)) ())
            ()))
        ()))
    (method %lint-wide-args! (self args)
      (when (pair? args)
        (let ((tok (self %lint-wide-of (first args))))
          (unless (null? tok) (%warn! "wide-decimal" tok)))
        (self %lint-wide-args! (rest args))))
    ; Arm the reader: from here an integer token that %lint-wide-token marks
    ; reads as its marker.  The handler goes ahead of the type's own readers
    ; and answers nil for every other token, which passes it to them.
    (method %lint-arm-source! (self)
      (let ((cell ((prim-ref (lit type) (lit read-cell)) (Lint %lint-int-type))))
        (when (null? (first (Lint %lint-read-saved)))
          (%set-first! (Lint %lint-read-saved) (first cell))
          ((prim-ref (lit type) (lit push-read)) (Lint %lint-int-type)
            (pair (fn (_ buffer . rest) (Lint %lint-wide-token (buf-tok buffer)))
                  (first cell))))))
    ; Put the integer type's read stack back as arming found it.
    (method %lint-disarm-source! (self)
      (unless (null? (first (Lint %lint-read-saved)))
        (%set-first! ((prim-ref (lit type) (lit read-cell)) (Lint %lint-int-type))
                     (first (Lint %lint-read-saved)))
        (%set-first! (Lint %lint-read-saved) ())))
    (method %lint-fn-form? (self x)
      (if (pair? x)
        (if (symbol? (first x))
          (if (str=? (%cvt (first x) %lint-string-type) "fn") (pair? (rest x)) #f) #f) #f))
    ; A (fn PARAMS ...) form's parameters after the self slot.
    (method %lint-after-self (self fn-form)
      (let ((ps (first (rest fn-form))))
        (if (pair? ps) (rest ps) ())))
    ; (def NAME (fn ...)) followed by REST in a sequence: note what it carries.
    ; The scan runs over the rest of the sequence for every such helper, so it
    ; compares symbols with eq? and recurses through closures, not statics:
    ; a conversion or a class dispatch per node made markdown.x's deep
    ; helpers cost gigabytes.
    (method %lint-note-helper! (self form rest-forms)
      (when (if (pair? form) (eq? (first form) 'def) #f)
        (when (if (pair? (rest form)) (if (symbol? (first (rest form))) (pair? (rest (rest form))) #f) #f)
          (let ((v (first (rest (rest form)))))
            (when (self %lint-fn-form? v)
              (%set-first! (Lint %lint-carried)
                (self %lint-carried-of (self %lint-after-self v)
                  (self %lint-calls-in (first (rest form)) rest-forms))))))))
    ; Argument lists of every (NAME ...) call in the forms XS, data skipped.
    ; One walk over the cons tree: X is a form when FORM? is true, else the
    ; tail of a list whose elements are forms.
    (method %lint-calls-in (self name xs)
      (def scan (fn (scan x form? acc)
        (match
          ((not (pair? x)) acc)
          ((not form?) (scan (rest x) #f (scan (first x) #t acc)))
          ((eq? (first x) 'lit) acc)
          (#t (scan (rest x) #f
                (scan (first x) #t (if (eq? (first x) name) (pair (rest x) acc) acc)))))))
      (scan xs #f ()))
    ; The PARAMS (after the self slot) that every call in CALLS fills with
    ; the parameter's own name in its position, as name strings; no call,
    ; nothing carried.  A slot that is not a plain symbol carries nothing.
    (method %lint-carried-of (self params calls)
      (def at (fn (at args i)
        (if (pair? args) (if (> i 0) (at (rest args) (- i 1)) (first args)) ())))
      (def all-pass? (fn (all-pass? cs i p)
        (if (null? cs) #t
          (if (eq? (at (first cs) i) p) (all-pass? (rest cs) i p) #f))))
      (def walk (fn (walk ps i acc)
        (if (pair? ps)
          (walk (rest ps) (+ i 1)
            (if (if (symbol? (first ps)) (all-pass? calls i (first ps)) #f)
              (pair (%cvt (first ps) %lint-string-type) acc)
              acc))
          acc)))
      (if (null? calls) () (walk params 0 ())))
    ; The environment a file's heads resolve in.  A file headed (module
    ; NAME) is evaluated in NAME's environment, where its private names
    ; bind and the root does not see them; resolving there reads a send on
    ; a module-private value, (%lexer read-str s), as the send it is.  The
    ; module is loaded ahead of the walk (the driver's preload imports it);
    ; any other first form, or a header naming a module that is not
    ; loaded, answers the root.
    (method %lint-module-of (self forms)
      (let ((h (if (pair? forms) (first forms) ())))
        (match
          ((not (pair? h)) (Env root))
          ((not (symbol? (first h))) (Env root))
          ((not (str=? (%cvt (first h) %lint-string-type) "module")) (Env root))
          ((not (pair? (rest h))) (Env root))
          ((not (symbol? (first (rest h)))) (Env root))
          (#t (guard (_ (Env root)) (eval (list 'module (first (rest h)))))))))
    (%lint-embedder-known (list "%install-root" "%pin-file") "Embedder-contract names, announced before any file runs")
    (%lint-block-selectors
      (list "map" "filter" "for-each" "find" "flat-map" "sort-by" "take-while"
            "any?" "all?" "none?" "group-by" "partition" "count-if" "reject"
            "find-index" "uniq-by" "drop-while" "fold" "fold-right" "scan"
            "sort" "reduce" "zip-with" "iterate" "times" "adjust" "make" "build"
            "get-or-else" "opt-get-or-else")
      "Selectors carrying a block form (x/type/block); one entry per shipped wrap")
    (method %lint-all-syms? (self xs)
      (if (null? xs) #t
        (if (pair? xs)
          (if (symbol? (first xs)) (recur self (rest xs)) #f)
          #f)))
    ; Keyed by SELECTOR, not by structure alone: only a wrapped selector may read a
    ; list of symbols as a binding list, so an ordinary call that happens to
    ; pass (f x) still lints as a call.
    ; The binding list may sit at position 0 or 1 -- (List times 3 (i) ...)
    ; puts the count first -- and `()` is a binding list too (a thunk).
    (method %lint-names-at? (self args)
      (match
        ((not (pair? args)) #f)
        ((not (pair? (rest args))) #f)             ; names alone is not a block
        ((null? (first args)) #t)                  ; () -- a thunk
        ((not (pair? (first args))) #f)
        ((not (self %lint-all-syms? (first args))) #f)
        (#t (self %lint-new-names? (first args)))))
    ; A list of symbols in which EVERY name already resolves -- in scope or
    ; bound globally -- is an expression, (- k len), not a binding list: a
    ; block's names are new names.  So (self make (- k len) ch) stays a call
    ; while (v map (x) ...) and (xs fold (acc x) ...) are blocks; a block
    ; whose every name shadows a binding reads as a call, and its body still
    ; resolves through the bindings it shadowed.
    (method %lint-new-names? (self xs)
      (if (null? xs) #f
        (if (self %lint-resolves? (first xs)) (recur self (rest xs)) #t)))
    (method %lint-resolves? (self sym)
      (let ((nm (%cvt sym %lint-string-type)))
        (if (%scope-has-name? nm (first %lint-scope)) #t (self %env-known? nm))))
    (method %lint-block-send? (self sel args)
      (match
        ((not (%member-str? sel (Lint %lint-block-selectors))) #f)
        ((self %lint-names-at? args) #t)
        ((not (pair? args)) #f)
        (#t (self %lint-names-at? (rest args)))))
    ; A block send at ANY head, not only a class's: the value form --
    ; (v map (x) ...), (s for-each (c) ...), ((List of 1 2) map (i x) ...)
    ; -- reaches the same wrapped method through the value's call slot
    ; (x/type/list.x, vector.x, str-utf8.x), so its names bind the same way.
    ; The selector table keys it as before, and %lint-new-names? (above)
    ; keeps a list of already-bound symbols an expression; what remains is
    ; a call passing a same-named global and a list of NEW symbols, which
    ; reads as a block and costs at most a missed 'undefined' inside that
    ; call -- the side this linter is adjudicated toward.
    (method %lint-block-form? (self form)
      (match
        ((not (pair? form)) #f)
        ((not (pair? (rest form))) #f)
        ((not (symbol? (first (rest form)))) #f)
        (#t (self %lint-block-send? (%cvt (first (rest form)) %lint-string-type) (rest (rest form))))))
    (method %lint-block-form! (self form)
      (%lint-form (first form))                  ; the subject is a real use
      (self %lint-block-body (rest (rest form))))  ; names bound over the rest
    ; The names cover the body AND the trailing arguments (the subject, fold's
    ; init).  Over-scoping by those few forms is deliberate: the linter does not
    ; know each selector's trailing count, and guessing would produce false
    ; 'undefined' reports, which this linter is adjudicated against.
    (method %lint-block-body (self args)
      ; A leading form ahead of the names (position 1) lints in the OUTER
      ; scope: it is an ordinary evaluated argument, not part of the block.
      (def tail (if (self %lint-names-at? args) args (rest args)))
      (unless (eq? tail args) (%lint-form (first args)))
      (def saved (first %lint-scope))
      (%set-first! %lint-scope (%add-params (first tail) saved))
      (%lint-seq (rest tail))
      (%set-first! %lint-scope saved))
    (method %lint-out-verb? (self form)
      (match
        ((not (pair? form)) #f)
        ((not (symbol? (first form))) #f)
        (#t (let ((h (%cvt (first form) %lint-string-type)))
              (match
                ((str=? h "display") #t)
                ((str=? h "newline") #t)
                ((str=? h "%stderr") #t)
                (#t #f))))))
    ; --- Inlined or and and (docs/code-quality.md 3.1) ---
    ; (if A #t B) is (or A B) spelled out, and (if A B #f) is (and A B).  In
    ; a definition that runs once a byte or once a token the inlined form is
    ; the right one, and its author says so with a hot mark.  Anywhere else
    ; it is a finding, reported once a definition as NAME/COUNT under the
    ; label "inlined".  A definition inside another is counted on its own,
    ; as the ladder walk counts it, and quoted data is not counted.
    ;
    ; The mark is a comment, `; lint: hot -- REASON`, on the line above a
    ; definition, a class or a method, or in a file's header comment.  The
    ; reader drops comments, so tools/dev/lint.sh writes each mark that
    ; carries a reason as a form in its place: (%lint-hot) above a form,
    ; (%lint-hot-file) in the header.  %hot-strip takes the forms out again
    ; before any walk sees them, and records what they mark.  A mark is kept
    ; by name, so in one file it covers every definition and method of that
    ; name.
    (%lint-hot (list ()) "Names of the definitions, classes and methods marked hot in the file being linted, or #t for the whole file")
    (%lint-in-hot (list #f) "True while the walk is inside a definition, class or method marked hot")
    (method %hot-marker (self form)
      ; 'form for (%lint-hot), 'file for (%lint-hot-file), nil for any other
      (match
        ((not (pair? form)) ())
        ((not (symbol? (first form))) ())
        ((str=? (%cvt (first form) %lint-string-type) "%lint-hot") 'form)
        ((str=? (%cvt (first form) %lint-string-type) "%lint-hot-file") 'file)
        (#t ())))
    (method %hot-name (self form)
      ; the name FORM defines: its second element, or that element's first
      (let ((part (%ladder-at (%lint-unwrap-doc form) 1)))
        (match
          ((symbol? part) (%cvt part %lint-string-type))
          ((not (pair? part)) ())
          ((symbol? (first part)) (%cvt (first part) %lint-string-type))
          (#t ()))))
    (method %hot-add! (self name)
      (let ((hot (first (Lint %lint-hot))))
        (match
          ((null? name) ())
          ((eq? hot #t) ())
          (#t (%set-first! (Lint %lint-hot) (pair name hot))))))
    (method %hot-inside (self form)
      ; FORM with the markers taken out of a class's or a record's body and
      ; of a static clause
      (match
        ((not (pair? form)) form)
        ((not (symbol? (first form))) form)
        ((not (pair? (rest form))) form)
        (#t
          (let ((h (%cvt (first form) %lint-string-type)))
            (match
              ((str=? h "static") (pair (first form) (Lint %hot-strip (rest form))))
              ((str=? h "doc")
                (pair (first form)
                  (pair (Lint %hot-inside (first (rest form))) (rest (rest form)))))
              ; a record's fields and methods follow its name, a class's
              ; follow its parents
              ((str=? h "def-record")
                (pair (first form)
                  (pair (first (rest form)) (Lint %hot-strip (rest (rest form))))))
              ((not (str=? h "def-class")) form)
              ((not (pair? (rest (rest form)))) form)
              (#t
                (pair (first form)
                  (pair (first (rest form))
                    (pair (first (rest (rest form)))
                      (Lint %hot-strip (rest (rest (rest form)))))))))))))
    (method %hot-strip (self forms)
      ; FORMS, a run of sibling forms, without its markers; the form after
      ; a (%lint-hot) is recorded by name
      ((fn (self forms marked acc)
         (match
           ((not (pair? forms)) (List reverse acc))
           (#t
             (let ((kind (Lint %hot-marker (first forms))))
               (match
                 ((eq? kind 'file)
                   (do (%set-first! (Lint %lint-hot) #t)
                       (self (rest forms) #f acc)))
                 ((eq? kind 'form) (self (rest forms) #t acc))
                 (#t
                   (do (when marked (Lint %hot-add! (Lint %hot-name (first forms))))
                       (self (rest forms) #f
                             (pair (Lint %hot-inside (first forms)) acc)))))))))
       forms #f ()))
    (method %hot? (self name)
      (let ((hot (first (Lint %lint-hot))))
        (match
          ((first (Lint %lint-in-hot)) #t)
          ((eq? hot #t) #t)
          (#t (%member-str? name hot)))))
    (method %hot-enter! (self name)
      ; marks the walk as inside a hot form when NAME is one; answers the
      ; mark as it was, for the caller to put back
      (let ((was (first (Lint %lint-in-hot))))
        (when (Lint %hot? name) (%set-first! (Lint %lint-in-hot) #t))
        was))
    (method %inlined? (self form)
      ; FORM is an `if`.  Three operands, and a literal #t as its then or a
      ; literal #f as its else; (if A #t #f) is neither operative.
      (let ((tail (rest form)))
        (match
          ((not (pair? tail)) #f)
          ((not (pair? (rest tail))) #f)
          ((not (pair? (rest (rest tail)))) #f)
          ((eq? (first (rest tail)) #t) (not (eq? (first (rest (rest tail))) #f)))
          (#t (eq? (first (rest (rest tail))) #f)))))
    (method %inlined-count (self body)
      ((fn (self form)
         (match
           ((not (pair? form)) 0)
           ((%ladder-skip? form) 0)
           (#t
             (+ (match
                  ((not (symbol? (first form))) 0)
                  ((not (str=? (%cvt (first form) %lint-string-type) "if")) 0)
                  ((Lint %inlined? form) 1)
                  (#t 0))
                (+ (self (first form)) (self (rest form)))))))
       body))
    (method %inlined-scan (self name body)
      (unless (Lint %hot? name)
        (let ((n (Lint %inlined-count body)))
          (when (> n 0)
            (%warn! "inlined"
              (Str8 append (Str8 append name "/") (%cvt n %lint-string-type)))))))

    ; The chain counted only while every test compares ONE variable against
    ; a literal. That is what decides the Dict advice: a table can only
    ; replace arms that are keys.
    (method %ladder-keyed (self form var)
      (match
        ((not (pair? form)) 0)
        ((not (symbol? (first form))) 0)
        ((not (str=? (%cvt (first form) %lint-string-type) "if")) 0)
        (#t
          (let ((vk (%ladder-test (%ladder-at form 1))))
            (match
              ((null? vk) 0)
              ((not (str=? (first vk) var)) 0)
              (#t (+ 1 (Lint %ladder-keyed (%ladder-at form 3) var))))))))

    (method %env-known? (self name)
  (match
    ((%member-str? name (Lint %lint-embedder-known)) #t)
    (#t (guard (_ #f) (do (eval! (str->sym name)) #t)))))
    (method %lint-doc (self form)
  (match
    ((null? (rest form)) ())
    ((symbol? (first (rest form))) (%lint-seq (rest (rest form))))
    (#t (%lint-seq (rest form)))))
    (method %lint-class-methods (self clauses acc)
  (match
    ((null? clauses) acc)
    (#t (let ((c (first clauses)))
          (recur self (rest clauses)
            (match
              ((not (pair? c)) acc)
              ((eq? (first c) 'method) (pair (%cvt (first (rest c)) %lint-string-type) acc))
              ((eq? (first c) 'static) (recur self (rest c) acc))
              ((if (eq? (first c) 'doc) (if (pair? (first (rest c))) (eq? (first (first (rest c))) 'method) #f) #f)
                (pair (%cvt (first (rest (first (rest c)))) %lint-string-type) acc))
              (#t acc)))))))
    (method %lint-class-clause (self c)
  (match
    ((not (pair? c)) ())                          ; bare symbol field: a declaration
    ((eq? (first c) 'method) (Lint %lint-method c))
    ((eq? (first c) 'static) (%for-each (fn (_ k) (recur self k)) (rest c)))
    ((eq? (first c) 'interface) ())               ; declared NAMES, not references
    ((eq? (first c) 'doc) ())                     ; class-level doc: prose + DSL
    (#t (%lint-form (first (rest c))))))
    (method %lint-method (self form)
  (def saved (first %lint-scope))
  (def method-name (%cvt (first (rest form)) %lint-string-type))
  (Lint %inlined-scan method-name (rest (rest (rest form))))
  (def hot-was (Lint %hot-enter! method-name))
  ; The calling convention binds recur (the method's own self-reference),
  ; the field/set-field! instance accessors, and the class's sibling
  ; method names (instance methods call each other bare).
  ; These are implicit, so a parameter or local named like one of them --
  ; (method add (self tabs window)) beside a method window -- hides nothing
  ; the author wrote, and is no shadow: the entry's box carries a second
  ; element that %shadow-check! reads as "implicit".
  (def implicit! (fn (_ n)
    (%set-first! %lint-scope (pair (pair n (list #f #t)) (first %lint-scope)))))
  (implicit! "recur")
  (implicit! "field")
  (implicit! "set-field!")
  ; the siblings are a set of their own, asked after the scope: in the
  ; scope they were a comparison each for every name the body looked up
  (def saved-siblings (first %lint-sibling-set))
  (%set-first! %lint-sibling-set (first (Lint %lint-class-sibling-set)))
  (%set-first! %lint-scope (%add-params (first (rest (rest form))) (first %lint-scope)))
  (%lint-seq (rest (rest (rest form))))
  (%lint-leak-scan (%last (rest (rest (rest form)))))
  (%set-first! %lint-scope saved)
  (%set-first! %lint-sibling-set saved-siblings)
  (%set-first! (Lint %lint-in-hot) hot-was)
  ; a class is ONE top-level form -- a lib file is one def-class -- so its
  ; methods are where the walk can sweep
  (Lint %lint-sweep!))
    (method %lint-class (self form)
  (def name-str (%cvt (first (rest form)) %lint-string-type))
  (%scope-add! name-str)
  (%set-first! %lint-class-names (pair name-str (first %lint-class-names)))
  ; def-record has NO parents slot -- (def-record NAME field...) -- so its
  ; whole tail is field declarations; def-class's third element is the
  ; parents form, (Parent ...) or (extends Proto ...): the extends KEYWORD
  ; is not a reference, everything else is.
  (def body
    (if (eq? (first form) 'def-record)
      (rest (rest form))
      (do
        (let ((parents (first (rest (rest form)))))
          (match
            ((if (pair? parents) (eq? (first parents) 'extends) #f) (%lint-seq (rest parents)))
            (#t (%for-each (fn (_ p) (%lint-form p)) parents))))
        (rest (rest (rest form))))))
  (let ((saved-sibs (first (Lint %lint-class-siblings)))
        (saved-set (first (Lint %lint-class-sibling-set)))
        (hot-was (Lint %hot-enter! name-str)))
    (%set-first! (Lint %lint-class-siblings)
      (Lint %lint-class-methods body ()))
    (%set-first! (Lint %lint-class-sibling-set)
      (if (null? (first (Lint %lint-class-siblings))) () (Lint %name-set-of (first (Lint %lint-class-siblings)))))
    (%for-each (fn (_ c) (Lint %lint-class-clause c)) body)
    (%set-first! (Lint %lint-class-siblings) saved-sibs)
    (%set-first! (Lint %lint-class-sibling-set) saved-set)
    (%set-first! (Lint %lint-in-hot) hot-was)))
    (method %lint-class-prepass (self forms)
  (unless (null? forms)
    (do (let ((f (%lint-unwrap-doc (first forms))))
          (when (if (pair? f)
                  (if (eq? (first f) 'def-class) #t (eq? (first f) 'def-record))
                  #f)
            (%set-first! %lint-class-names
              (pair (%cvt (first (rest f)) %lint-string-type) (first %lint-class-names)))))
        (recur self (rest forms)))))
    ; (provide PATH NAME... (global NAME)...) -- the module path is not a
    ; reference, but every name it exports is: an importer uses it, so a
    ; class or function defined only to be provided is not unused.
    (method %lint-provide (self form)
      (%for-each
        (fn (_ x)
          (match
            ((symbol? x) (%lint-form x))
            ((if (pair? x) (pair? (rest x)) #f) (%lint-form (first (rest x))))
            (#t ())))
        (if (pair? (rest form)) (rest (rest form)) ())))
    ; --- Literal arguments against annotations ---
    ; A call does not check its arguments, so a string passed where the
    ; callee's doc form says INTEGER is found only when the callee trips on
    ; it.  Where an argument is a literal the walk knows its value, and asks
    ; (Annotation ?) whether it satisfies the parameter's annotation.
    ;
    ; The registry records only the parameters a doc form annotates, so a
    ; position in its list is not a position in the call.  The callee's own
    ; parameter list, as written, gives the positions, and each parameter
    ; finds its annotation by name.
    ;
    ; Only a callee that evaluates its arguments is judged: a closure bound
    ; to the head, or a class's static method that is one.  An operative
    ; takes the forms themselves, and a block-form selector is stored as an
    ; operative, so neither is looked at.  A send to a value, ("a,b" split
    ; ","), is not judged either: the walk does not know the value's class.
    (%lint-annot-kept (list ()) "The annotations of each callee asked about in this file, as (key . row); a row is (proper . rest), the registry's entry or () for each parameter in order and for the rest parameter, and () for a callee that is not judged")
    ; The literal ARG stands for, as a list of one value, or () when ARG is
    ; not a literal.  #t and #f read as symbols; a wide decimal's marker (see
    ; %lint-wide-token) is a number the walk has not read.
    (method %lint-literal (self arg)
      (match
        ((null? arg) (list ()))
        ((symbol? arg)
          (match
            ((eq? arg (lit #t)) (list #t))
            ((eq? arg (lit #f)) (list #f))
            (#t ())))
        ((not (pair? arg)) (list arg))
        ((not (eq? (first arg) (lit lit))) ())
        ((not (pair? (rest arg))) ())
        (#t (let ((v (first (rest arg))))
              (if (if (pair? v) (eq? (first v) (lit %wide-decimal)) #f) ()
                (list v))))))
    ; The registry's entry for the parameter NAME, a string, or ().
    (method %lint-annot-of (self name triples)
      (match
        ((null? triples) ())
        ((str=? name (%cvt (first (first triples)) %lint-string-type)) (first triples))
        (#t (self %lint-annot-of name (rest triples)))))
    ; The row for the parameter list PS, read against the registry's TRIPLES.
    (method %lint-annot-row (self ps triples)
      (match
        ((null? ps) (pair () ()))
        ((symbol? ps) (pair () (self %lint-annot-of (%cvt ps %lint-string-type) triples)))
        ((not (pair? ps)) (pair () ()))
        (#t (let ((more (self %lint-annot-row (rest ps) triples)))
              (pair (pair (if (symbol? (first ps))
                            (self %lint-annot-of (%cvt (first ps) %lint-string-type) triples)
                            ())
                          (first more))
                    (rest more))))))
    ; The row of the closure F documented under KEY, its first DROP
    ; parameters being the slots a call does not fill; () when F is not a
    ; closure or nothing is documented under KEY.
    (method %lint-annot-row-of (self f key drop)
      (match
        ((not (eq? (Fn label f) (lit fn))) ())
        (#t (let ((e (Doc entry key)))
              (if (null? e) ()
                (self %lint-annot-row
                  ((fn (go ps n) (if (= n 0) ps (if (pair? ps) (go (rest ps) (- n 1)) ())))
                   (Fn params f) drop)
                  (e params)))))))
    ; The row kept under KEY, made by MAKE the first time KEY is asked for.
    (method %lint-annot-kept-row (self key make)
      (let ((kept (%assoc-str key (first (Lint %lint-annot-kept)))))
        (if (null? kept)
          (let ((row (guard (_ ()) (make))))
            (%set-first! (Lint %lint-annot-kept)
              (pair (pair key row) (first (Lint %lint-annot-kept))))
            row)
          (rest kept))))
    (method %lint-annot-arg! (self key arg triple)
      (unless (null? triple)
        (let ((t (first (rest triple))) (v (self %lint-literal arg)))
          (unless (if (null? t) #t (null? v))
            (unless (Annotation ? (first v) t)
              (%warn! "annotation"
                (Str8 append (Str8 append key "/")
                  (%cvt (first triple) %lint-string-type))))))))
    (method %lint-annot-args! (self key args proper more)
      (match
        ((not (pair? args)) ())
        ((pair? proper)
          (do (self %lint-annot-arg! key (first args) (first proper))
              (self %lint-annot-args! key (rest args) (rest proper) more)))
        ((null? more) ())
        (#t (do (self %lint-annot-arg! key (first args) more)
                (self %lint-annot-args! key (rest args) () more)))))
    ; FORM is a call whose head, the string H, is a symbol and one of whose
    ; arguments is a literal.
    (method %lint-annot-call! (self h form)
      (unless (%scope-has-name? h (first %lint-scope))
        (let ((v (guard (_ ()) (eval (str->sym h) (rest %lint-scope)))))
          (match
            ((null? v) ())
            ((class? v)
              ; (Class sel arg ...): a static method's closure opens with its
              ; recur and self slots
              (when (if (pair? (rest form)) (symbol? (first (rest form))) #f)
                (let ((sel (%cvt (first (rest form)) %lint-string-type)))
                  (unless (%scope-has-name? sel (first %lint-scope))
                    (let ((key (Str8 append (Str8 append h "/") sel)))
                      (let ((row (self %lint-annot-kept-row key
                                   (fn (_) (self %lint-annot-row-of
                                             (class-static-ref v (str->sym sel)) key 2)))))
                        (unless (null? row)
                          (self %lint-annot-args! key (rest (rest form)) (first row) (rest row)))))))))
            (#t
              (let ((row (self %lint-annot-kept-row h
                           (fn (_) (self %lint-annot-row-of v h 1)))))
                (unless (null? row)
                  (self %lint-annot-args! h (rest form) (first row) (rest row)))))))))
    (method %lint-computed-call (self form)
  (match
    ((self %lint-block-form? form) (self %lint-block-form! form))
    ((if (pair? (rest form))
       (if (symbol? (first (rest form)))
         (if (%scope-has-name? (%cvt (first (rest form)) %lint-string-type) (first %lint-scope)) #f
           (guard (_ #t)
             (do (eval! (str->sym (%cvt (first (rest form)) %lint-string-type))) #f)))
         #f) #f)
      (do (%lint-form (first form))
          (%lint-seq (rest (rest form)))))
    (#t (%lint-seq form))))))

(def %lint-top (fn (self forms defs)
  (if (null? forms) defs
    ; `let`, not `def`: this is %lint-top's tail, so a `def` here would itself
    ; leak (the very bug we detect).  We dogfood the fix.
    (let ((form (first forms)))
      (let ((eff (%lint-unwrap-doc form)))             ; see through (doc (def ..) ..)
        (let ((nm (when (%lint-binds? eff) (%lint-bound-name eff))))
          (when (if (null? nm) #f (%member-str? nm defs))
            (%warn! "dup-def" nm))                  ; same top-level name defined twice
          (%set-first! %lint-scope ())
          (io-write-to-str form)                         ; drive the walk (string discarded)
          (Lint %lint-sweep!)                          ; the form's garbage, past the threshold
          (self (rest forms) (if (null? nm) defs (pair nm defs)))))))))

(doc (def lint-forms (fn (_ forms defs uses)
  (%set-first! %lint-uses uses)
  (%set-first! %lint-uses-set (Lint %name-set-of uses))
  (%set-first! %lint-sibling-set ())
  (%set-first! %lint-issues ())
  (%set-first! %lint-leaks ())
  (%set-first! %lint-warn ())
  (%set-first! %lint-arity ())
  (%set-first! %lint-scope ())
  (%set-first! %lint-class-names ())
  (%set-first! (Lint %lint-class-siblings) ())
  (%set-first! (Lint %lint-class-sibling-set) ())
  (%set-first! (Lint %lint-self-name) ())
  (%set-first! (Lint %lint-carried) ())
  (%set-first! (Lint %lint-no-shadow) ())
  (%set-first! (Lint %lint-annot-kept) ())
  (%set-first! (Lint %lint-hot) ())
  (%set-first! (Lint %lint-in-hot) #f)
  (set! forms (Lint %hot-strip forms))               ; the hot marks, out of the forms
  (%set-rest! %lint-scope (Lint %lint-module-of forms))   ; where the file's heads resolve
  (%arity-collect forms)                             ; pre-pass: file-local fn arities
  (Lint %lint-class-prepass forms)                        ; pre-pass: class names (order independence)
  (%lint-push)
  (def result-defs (%lint-top forms defs))
  (%lint-pop)
  (list result-defs (first %lint-uses) (first %lint-issues)
        (first %lint-leaks) (first %lint-warn))))
  (param forms LIST "List of top-level forms to analyze")
  (param defs LIST "Accumulator for defined symbol NAMES")
  (param uses LIST "Accumulator for used symbol NAMES")
  (returns LIST "(defs uses issues leaks warnings) -- defs/uses/issues/leaks are NAME STRINGS; warnings are (label . name) pairs for annotation / arity / call-nonfn / display-chain / dup-def / inlined / ladder / dispatch / malformed / match-multi / shadow / unused; ladder names carry the arm count as NAME/ARMS, inlined names the count of inlined or and and forms as NAME/COUNT, annotation names the parameter as CALLEE/PARAMETER")
  (example "(import x/tool/lint lint-forms) (lint-forms '((def a 1) (def b (+ a c))) () ())" "((\"b\" \"a\") (\"c\" \"a\" \"+\") () () ())")
  "Walk top-level forms via the write stacks, collecting def/use names, first/rest issues, tail-position def leaks, and pedantic warnings (arity, literal arguments against annotations, non-callable calls, duplicate defs, malformed forms, lexical shadows, and unused locals).  A first form (module NAME) names a loaded module whose environment resolves the file's heads.")

(doc (def lint-undefined (fn (_ defs uses)
  (%filter (fn (_ name)
    (unless (%member-str? name defs)
      (unless (Lint %env-known? name) #t)))
    uses)))
  (param defs LIST "Defined names from lint-forms")
  (param uses LIST "Used names from lint-forms")
  (returns LIST "Names used but not defined")
  (example "(import x/tool/lint lint-undefined) (lint-undefined (list \"a\") (list \"a\" \"first\" \"zz-nope\"))" "(\"zz-nope\")")
  "Compute undefined names: used but not in env or file defs.")

(doc (def lint-unused (fn (_ defs uses lib-mode)
  (unless lib-mode
    (%filter (fn (_ name)
      (unless (Str starts? "%" name)
        (unless (%member-str? name uses) #t)))
      defs))))
  (param defs LIST "Defined names from lint-forms")
  (param uses LIST "Used names from lint-forms")
  (param lib-mode BOOL "If true, skip unused check")
  (returns LIST "Names defined but never used")
  (example "(import x/tool/lint lint-unused) (lint-unused (list \"a\" \"b\" \"%c\") (list \"a\") #f)" "(\"b\")")
  (example "(import x/tool/lint lint-unused) (null? (lint-unused (list \"a\" \"b\") (list \"a\") #t))" "#t")
  "Compute unused names: defined but not referenced. Skips %-prefixed internals.")

(doc (def lint-first-rest (fn (_ result) (first (rest (rest result)))))
  (param result LIST "Result of lint-forms")
  (returns LIST "Op names (first/rest) applied to a literal non-list")
  (example "(import x/tool/lint lint-forms lint-first-rest) (lint-first-rest (lint-forms '((first 'a)) () ()))" "(\"first\")")
  "Extract the first/rest-on-non-list findings from a lint-forms result.")

(doc (def lint-leaks (fn (_ result) (first (rest (rest (rest result))))))
  (param result LIST "Result of lint-forms")
  (returns LIST "Def names that bind in tail position (leak to global; use let)")
  (example "(import x/tool/lint lint-forms lint-leaks) (lint-leaks (lint-forms '((def f (fn (_) (def y 1)))) () ()))" "(\"y\")")
  "Extract the tail-position-def leak findings from a lint-forms result.")

(doc (def lint-warnings (fn (_ result) (first (rest (rest (rest (rest result)))))))
  (param result LIST "Result of lint-forms")
  (returns LIST "Pedantic findings as (label . name) pairs")
  (example "(import x/tool/lint lint-forms lint-warnings) (lint-warnings (lint-forms '((def a 1) (def a 2)) () ()))" "((\"dup-def\" . \"a\"))")
  "Extract all pedantic warnings (arity, call-nonfn, dup-def, ...) from a result.")

(doc (def lint-warnings-of (fn (_ label result)
  (%map (fn (_ w) (rest w))
    (%filter (fn (_ w) (str=? (first w) label)) (lint-warnings result)))))
  (param label STRING "Warning label: annotation | arity | call-nonfn | dup-def | malformed | match-multi | shadow | unused | wide-decimal")
  (param result LIST "Result of lint-forms")
  (returns LIST "The names for warnings of that label")
  (example "(import x/tool/lint lint-forms lint-warnings-of) (lint-warnings-of \"dup-def\" (lint-forms '((def a 1) (def a 2)) () ()))" "(\"a\")")
  "Filter pedantic warnings to one label, returning their names.")

(doc (def lint-has? (fn (_ name names) (%member-str? name names)))
  (param name STRING "A symbol name")
  (param names LIST "A list of names (e.g. from lint-undefined)")
  (returns BOOL "#t if name is in names")
  (example "(import x/tool/lint lint-has?) (lint-has? \"a\" (list \"b\" \"a\"))" "#t")
  "Test whether a name string is in a names list (string equality).")

(doc (provide x/tool/lint
  lint-forms lint-undefined lint-unused lint-first-rest lint-leaks
  lint-warnings lint-warnings-of lint-has?)
  (example "(import x/tool/lint lint-forms lint-undefined) (let ((r (lint-forms '((def b (+ a 1))) () ()))) (lint-undefined (first r) (first (rest r))))" "(\"a\")")
  "AST linter via the type-system write stacks: name-based def/use analysis + first/rest + tail-def-leak + pedantic (arity / non-callable / duplicate-def) checks.")
