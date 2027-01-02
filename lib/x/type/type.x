; type/type.x -- Type: the type-system reflection API.
;
; The mechanism lives in lib/x/type/struct.x (pre-object, %-private) and is
; filed in the catalogue under ns `type`, beside the C entries (make,
; make-instance, ?, of, name). This class presents it: reflection and
; wiring are cold operations, so every method fetches inline with
; (prim-ref ...) per the caching rule. Modules that wire types at load
; fetch-and-cache the helpers they use instead of calling the class:
;   (def %type-push-op (prim-ref (lit type) (lit push-op)))
(module x/type/type)

(import x/type/class)

(def-class Type ()
  (doc "Type-system reflection: construction, lookup, struct navigation, and
        handler-stack wiring.

        `(Type wrap t)` clothes a handle or struct as an interactive instance:
        `(t name)`, `(t cell 'type-write-stack)`, `(t push-write f)`."
    (example "((Type wrap (Type of 0)) name)" "\"INTEGER\""))
  (doc handle "The type's handle atom -- the name atom `(Type of)` answers and
               the type-alist keys."
    (example "(Type name ((Type wrap (Type of 0)) handle))" "\"INTEGER\""))
  (doc raw "The raw type -- what the cell walkers and push-* wiring consume."
    (example "(same? ((Type wrap (Type of 0)) raw) (Type by-atom (Type of 0)))" "#t"))
  (method name (self)
    (doc "This type's registered name."
      (returns STRING "The name")
      (example "((Type wrap (Type of 0)) name)" "\"INTEGER\""))
    ((prim-ref (lit type) (lit name)) (self handle)))
  (method cell (self (param fname SYMBOL "A type field name -- see (Type fields)"))
    (doc "The object the layout contract's path addresses for fname, walked
          from this type's struct. A handler-stack cell's first slot is the
          handler list."
      (returns ANY "The addressed cell/object")
      (example "(null? ((Type wrap (Type of 0)) cell 'type-write-stack))" "#f"))
    (Type %layout-cell (self raw) fname (lit type)))
  (method fields (self)
    (doc "Every type field name from the layout contract."
      (returns LIST "Field name symbols, contract order")
      (example "(same? (first ((Type wrap (Type of 0)) fields)) (first (Type fields)))" "#t"))
    (Type %layout-fields (lit type)))
  (method push-write (self (param f CALLABLE "Write handler (fn (_ obj) ...)"))
    (doc "Push a write handler onto this type's write stack (shadows the
          current one)."
      (returns ANY "nil")
      (sample "((Type wrap (Type of p)) push-write (fn (_ o) (display \"#<point>\")))" "every value of p's type now writes as #<point>"))
    ((prim-ref (lit type) (lit push-write)) (self raw) f))
  (method push-display (self (param f CALLABLE "Display handler"))
    (doc "Push a display handler onto this type's display stack." (returns ANY "nil")
      (sample "((Type wrap (Type of p)) push-display (fn (_ o) (display \"point\")))" "every value of p's type now displays as point"))
    ((prim-ref (lit type) (lit push-display)) (self raw) f))
  (method push-call (self (param f CALLABLE "Call handler (fn (_ obj . args) ...)"))
    (doc "Push a call handler onto this type's call stack (overrides how
          `(obj ...)` dispatches)."
      (returns ANY "nil")
      (sample "((Type wrap (Type of p)) push-call (class-call-handler Point))" "(p sel args...) now reaches Point's static methods"))
    ((prim-ref (lit type) (lit push-call)) (self raw) f))
  (method push-op (self (param op ATOM "Operator symbol, e.g. '+")
                        (param f CALLABLE "Binary handler (fn (_ a b) ...)"))
    (doc "Register a binary generic-operator handler on this type." (returns ANY "nil")
      (sample "((Type wrap (Type of p)) push-op '+ (fn (_ a b) (point-add a b)))" "(+ p q) now calls point-add"))
    ((prim-ref (lit type) (lit push-op)) (self raw) op f))
  (method %repr (self)
    (doc "Inspection form: #<type:NAME>." (returns STRING "The repr string")
      (example "((Type wrap (Type of 0)) %repr)" "\"#<type:INTEGER>\""))
    (Str8 append "#<type:"
      (Str8 append ((prim-ref (lit type) (lit name)) (self handle)) ">")))
  (static
    ; --- layout-contract walkers (shared: type/base.x calls these; homed
    ; here as %-statics per the percent-globals budget -- classes ARE
    ; namespaces).  Contract rows (engine/tools/contract/base-paths.x) are
    ; (name root step...).  Cell resolution REFUSES a name whose root
    ; walks a different pattern: a type-rooted name stepped from a base (or
    ; vice versa) addresses arbitrary spine words, and a consumer
    ; mutating "its cell" would overwrite live interpreter state.
    (method %layout-entry (self fname paths)
      (doc "The contract row for fname, or nil."
        (returns ANY "The `(name root step...)` row")
        (example "(first (rest (Type %layout-entry 'type-write-stack %base-paths)))" "'type")
        (example "(null? (Type %layout-entry 'no-such-field %base-paths))" "#t"))
      (match
        ((null? paths) ())
        ((eq? (first (first paths)) fname) (first paths))
        (#t (recur self fname (rest paths)))))
    (method %layout-cell (self o fname root)
      (doc "The object addressed by fname's contract path, walked from o;
            errors unless the row's root is `root`."
        (returns ANY "The addressed cell/object")
        (example "(let ((ts (Type by-atom (Type of 0)))) (same? (Type %layout-cell ts 'type-write-stack 'type) (first (Type write-cell ts))))" "#t"))
      (let ((e (Type %layout-entry fname %base-paths)))
        (match
          ((null? e) (error (pair (lit layout-cell-unknown-field) fname)))
          ((not (eq? (first (rest e)) root))
            (error (pair (lit layout-cell-wrong-root) fname)))
          (#t (%reflect-step o (rest (rest e)))))))
    (method %layout-fields (self root)
      (doc "Every contract field name whose row has root `root`, contract order."
        (returns LIST "Name symbols")
        (example "(first (Type %layout-fields 'type))" "'type-name-stack"))
      (def %go
        (fn (loop paths)
          (match
            ((null? paths) ())
            ((eq? (first (rest (first paths))) root)
              (pair (first (first paths)) (loop (rest paths))))
            (#t (loop (rest paths))))))
      (%go %base-paths))
    (method wrap (self (param t ANY "A type handle (from `Type of`) or the type
                                     itself (from `Type by-atom`)"))
      (doc "Clothe a type as a Type instance for interactive use."
        (returns OBJECT "The Type instance; handle/raw fields hold both forms")
        (example "((Type wrap (Type of 0)) name)" "\"INTEGER\""))
      (match
        ((null? t) (error (lit type-wrap-nil)))
        ((eq? (%reflect-type-word t) %reflect-spair-tw)
          (let ((handle (%reflect-type-name-atom t)) (raw t))
            (new Type handle handle raw raw)))
        (#t
          (let ((handle t) (raw ((prim-ref (lit type) (lit by-atom)) t)))
            (new Type handle handle raw raw)))))
    (method %unit-label (self (param k SYMBOL "A unit label"))
      (doc "The engine's numeric code for a unit label." (returns INTEGER "0..3")
        (example "(Type %unit-label 'ref)" "0")
        (example "(Type %unit-label 'word)" "1"))
      ((fn (loop rows)
         (if (null? rows) (error (pair (lit type-unit-labels-unknown-label) k))
           (if (eq? (first (first rows)) k) (rest (first rows)) (loop (rest rows)))))
       %type-unit-labels))
    (method %unit-label-mask (self (param labels LIST "Unit labels, unit 0 first"))
      (doc "Pack labels into the engine's two-bits-per-unit mask."
        (returns INTEGER "The mask")
        (example "(Type %unit-label-mask '(word ref))" "1"))
      (let ((%go
              (fn (loop ks acc scale)
                (if (null? ks)
                    acc
                    (loop (rest ks)
                          (+ acc (* scale (Type %unit-label (first ks))))
                          (* scale 4))))))
        (%go labels 0 1)))
    (method set-unit-labels! (self (param ts ANY "Type struct (from Type by-atom)")
                             (param n INTEGER "Unit count -- fixed, or -k for
                                               the slot-0-counted convention")
                             (param labels LIST "One label per unit (ref word
                                                 bytes foreign); the last repeats"))
      (doc "Declare what each of a type's units IS, not just how many there
            are.

            The collector traces `ref` units and leaves the rest alone -- which
            is what makes a unit holding bytes or a foreign address declarable
            at all, since the marker writes through any pointer it is handed."
        (note "A fixed count describes its own units; a count of `-k` describes
               k leading units plus the label of the slot-0-counted payload
               that follows, so `(Type set-unit-labels! ts -1 '(word ref))` is
               the vector.")
        (returns ANY "The type struct")
        (example "(let ((st (Type by-atom (Type of \"s\")))) (same? (Type set-unit-labels! st 1 '(bytes)) st))" "#t"))
      ((prim-ref (lit type) (lit set-unit-labels!)) ts n (Type %unit-label-mask labels)))
    (method fields (self)
      (doc "Every type field name in the layout contract (type-rooted rows of
            engine/tools/contract/base-paths.x)."
        (returns LIST "Field name symbols, contract order")
        (example "(first (Type fields))" "'type-name-stack"))
      (Type %layout-fields (lit type)))
    (method cell (self (param ts ANY "Type struct (from Type by-atom)")
                       (param fname SYMBOL "A field name -- see (Type fields)"))
      (doc "The layout-contract cell for name, walked from struct ts. Refuses
            non-type-rooted names."
        (returns ANY "The addressed cell/object")
        (example "(let ((ts (Type by-atom (Type of 0)))) (same? (Type cell ts 'type-io) (Type io ts)))" "#t"))
      (Type %layout-cell ts fname (lit type)))
    (method make (self (param name STRING "Type name (e.g. \"POINT\")")
                       (param slots LIST "Handler alist: (call write display
                                          analyse read delimit iter ops from to
                                          ...)"))
      (doc "Create a new custom type with the given handler slots; the reader
            checks it before the built-ins."
        (returns ANY "The new type's handle atom")
        (sample "(def point (Type make \"POINT\" ()))" "registers a POINT type with no handlers; its values come from Type make-instance"))
      ((prim-ref (lit type) (lit make)) name slots))
    (method make-instance (self (param ts ANY "Type handle (from Type make)")
                                (param value ANY "Instance payload"))
      (doc "Create an instance of a custom type wrapping VALUE."
        (returns ANY "The new instance (self-evaluating)")
        (sample "(Type make-instance point (pair 1 2))" "a POINT value carrying (1 . 2); (Type ? it point) answers #t"))
      ((prim-ref (lit type) (lit make-instance)) ts value))
    (method ? (self (param v ANY "Value to test") (param ts ANY "Type handle"))
      (doc "Test whether V is an instance of the type named by TS."
        (returns BOOL "#t if V's type is TS")
        (example "(Type ? 7 (Type of 0))" "#t")
        (example "(Type ? \"7\" (Type of 0))" "#f"))
      ((prim-ref (lit type) (lit ?)) v ts))
    (method of (self (param v ANY "Value"))
      (doc "Return the type handle of a value (nil for nil)."
        (returns ATOM|NIL "The type's handle atom")
        (example "(same? (Type of 1) (Type of 2))" "#t")
        (example "(null? (Type of ()))" "#t"))
      ((prim-ref (lit type) (lit of)) v))
    (method name (self (param handle ATOM "Type handle (from Type of)"))
      (doc "Return the name string of a type handle."
        (returns STRING "The type's registered name")
        (example "(Type name (Type of \"s\"))" "\"STRING\"")
        (example "(Type name (Type of (list 1)))" "\"LIST\""))
      ((prim-ref (lit type) (lit name)) handle))
    (method alist (self)
      (doc "Return the interpreter's type alist from the base object."
        (returns LIST "The ((handle . struct) ...) registry, reader-priority order")
        (example "(let ((row (first (Type alist)))) (same? (rest row) (Type by-atom (first row))))" "#t"))
      ((prim-ref (lit type) (lit alist))))
    (method by-atom (self (param handle ATOM "Type handle (from Type of)"))
      (doc "Look up a type by its handle atom."
        (returns ANY "The type, or nil if unregistered")
        (example "((Type wrap (Type by-atom (Type of 0))) name)" "\"INTEGER\"")
        (example "(null? (Type by-atom 'no-such-type))" "#t"))
      ((prim-ref (lit type) (lit by-atom)) handle))
    (method io (self (param ts ANY "Type struct (from Type by-atom)"))
      (doc "Navigate to a type's IO group:
            `(analyse (delimit (read (write (display)))))`."
        (returns ANY "The IO group")
        (example "(let ((ts (Type by-atom (Type of 0)))) (same? (Type io ts) (Type cell ts 'type-io)))" "#t"))
      ((prim-ref (lit type) (lit io)) ts))
    (method cvt (self (param ts ANY "Type struct"))
      (doc "Navigate to a type's conversion group: (from (to))."
        (returns ANY "The CVT group")
        (example "(let ((ts (Type by-atom (Type of 0)))) (same? (Type cvt ts) (Type cell ts 'type-cvt)))" "#t"))
      ((prim-ref (lit type) (lit cvt)) ts))
    (method proc (self (param ts ANY "Type struct"))
      (doc "Navigate to a type's PROC group: (call-stack eval-stack)."
        (returns ANY "The PROC group")
        (example "(let ((ts (Type by-atom (Type of 0)))) (same? (Type proc ts) (Type cell ts 'type-proc)))" "#t"))
      ((prim-ref (lit type) (lit proc)) ts))
    (method write-cell (self (param ts ANY "Type struct"))
      (doc "The write-handler stack cell of a type."
        (returns ANY "The cell (`%set-first!` to mutate)")
        (example "(let ((ts (Type by-atom (Type of 0)))) (same? (first (Type write-cell ts)) (Type cell ts 'type-write-stack)))" "#t"))
      ((prim-ref (lit type) (lit write-cell)) ts))
    (method display-cell (self (param ts ANY "Type struct"))
      (doc "The display-handler stack cell of a type." (returns ANY "The cell")
        (example "(let ((ts (Type by-atom (Type of 0)))) (same? (first (Type display-cell ts)) (Type cell ts 'type-display-stack)))" "#t"))
      ((prim-ref (lit type) (lit display-cell)) ts))
    (method analyse-cell (self (param ts ANY "Type struct"))
      (doc "The analyse-handler (tokenizer scoring) stack cell of a type."
        (returns ANY "The cell")
        (example "(let ((ts (Type by-atom (Type of 0)))) (same? (first (Type analyse-cell ts)) (Type cell ts 'type-analyse-stack)))" "#t"))
      ((prim-ref (lit type) (lit analyse-cell)) ts))
    (method from-cell (self (param ts ANY "Type struct"))
      (doc "The from-conversion alist cell of a type (see the Convert class)."
        (returns ANY "The cell")
        (example "(let ((ts (Type by-atom (Type of 0)))) (same? (Type from-cell ts) (Type cell ts 'type-from-stack)))" "#t"))
      ((prim-ref (lit type) (lit from-cell)) ts))
    (method to-cell (self (param ts ANY "Type struct"))
      (doc "The to-conversion alist cell of a type (see the Convert class)."
        (returns ANY "The cell")
        (example "(let ((ts (Type by-atom (Type of 0)))) (same? (Type to-cell ts) (Type cell ts 'type-to-stack)))" "#t"))
      ((prim-ref (lit type) (lit to-cell)) ts))
    (method call-cell (self (param ts ANY "Type struct"))
      (doc "The call-handler stack cell of a type (how `(obj ...)` dispatches)."
        (returns ANY "The cell")
        (example "(let ((ts (Type by-atom (Type of 0)))) (same? (first (Type call-cell ts)) (Type cell ts 'type-call-stack)))" "#t"))
      ((prim-ref (lit type) (lit call-cell)) ts))
    (method call-top (self (param ts ANY "Type struct"))
      (doc "The current (top) call handler -- capture before pushing to delegate to it."
        (returns CALLABLE "The handler")
        (example "(let ((ts (Type by-atom (Type of 0)))) (same? (Type call-top ts) (first (first (Type call-cell ts)))))" "#t"))
      ((prim-ref (lit type) (lit call-top)) ts))
    (method delimit-cell (self (param ts ANY "Type struct"))
      (doc "The delimit-handler stack cell of a type." (returns ANY "The cell")
        (example "(let ((ts (Type by-atom (Type of 0)))) (same? (first (Type delimit-cell ts)) (Type cell ts 'type-delimit-stack)))" "#t"))
      ((prim-ref (lit type) (lit delimit-cell)) ts))
    (method read-cell (self (param ts ANY "Type struct"))
      (doc "The read-handler stack cell of a type." (returns ANY "The cell")
        (example "(let ((ts (Type by-atom (Type of 0)))) (same? (first (Type read-cell ts)) (Type cell ts 'type-read-stack)))" "#t"))
      ((prim-ref (lit type) (lit read-cell)) ts))
    (method iter-cell (self (param ts ANY "Type struct"))
      (doc "The iter-handler stack cell of a type (how `(iter obj)` builds an
            iterator)."
        (returns ANY "The cell")
        (example "(let ((ts (Type by-atom (Type of 0)))) (same? (first (Type iter-cell ts)) (Type cell ts 'type-iter-stack)))" "#t"))
      ((prim-ref (lit type) (lit iter-cell)) ts))
    (method ops-cell (self (param ts ANY "Type struct"))
      (doc "The generic-operator alist stack cell of a type:
            `((op-sym . handler) ...)`."
        (returns ANY "The cell")
        (example "(let ((ts (Type by-atom (Type of 0)))) (same? (Type ops-cell ts) (Type cell ts 'type-ops-stack)))" "#t"))
      ((prim-ref (lit type) (lit ops-cell)) ts))
    (method push-write (self (param ts ANY "Type struct")
                             (param f CALLABLE "Write handler `(fn (_ obj) ...)`"))
      (doc "Push a write handler onto a type's write stack (shadows the current
            one)."
        (returns ANY "nil")
        (sample "(Type push-write (Type by-atom point) (fn (_ o) (display \"#<point>\")))" "every POINT value now writes as #<point>"))
      ((prim-ref (lit type) (lit push-write)) ts f))
    (method pop-write (self (param ts ANY "Type struct"))
      (doc "Pop the top write handler from a type's write stack." (returns ANY "nil")
        (sample "(Type pop-write (Type by-atom point))" "POINT values write with the handler that was current before the last push-write"))
      ((prim-ref (lit type) (lit pop-write)) ts))
    (method push-display (self (param ts ANY "Type struct")
                               (param f CALLABLE "Display handler"))
      (doc "Push a display handler onto a type's display stack." (returns ANY "nil")
        (sample "(Type push-display (Type by-atom point) (fn (_ o) (display \"point\")))" "every POINT value now displays as point"))
      ((prim-ref (lit type) (lit push-display)) ts f))
    (method push-call (self (param ts ANY "Type struct")
                            (param f CALLABLE "Call handler
                                               `(fn (_ obj . args) ...)`"))
      (doc "Push a call handler onto a type's call stack (overrides how
            `(obj ...)` dispatches)."
        (returns ANY "nil")
        (sample "(Type push-call (Type by-atom point) (class-call-handler Point))" "(p sel args...) on a POINT value now reaches Point's static methods"))
      ((prim-ref (lit type) (lit push-call)) ts f))
    (method push-analyse (self (param ts ANY "Type struct")
                               (param f CALLABLE "Analyse handler
                                                  `(fn (_ buffer score chr) ...)`"))
      (doc "Push an analyse (tokenizer scoring) handler onto a type's analyse
            stack."
        (returns ANY "nil")
        (sample "(Type push-analyse (Type by-atom point) point-score)" "the reader now asks point-score whether each token is a POINT"))
      ((prim-ref (lit type) (lit push-analyse)) ts f))
    (method push-delimit (self (param ts ANY "Type struct")
                               (param f CALLABLE "Delimit handler"))
      (doc "Push a delimit handler onto a type's delimit stack." (returns ANY "nil")
        (sample "(Type push-delimit (Type by-atom point) point-delimit)" "the reader now asks point-delimit where a POINT token ends"))
      ((prim-ref (lit type) (lit push-delimit)) ts f))
    (method push-read (self (param ts ANY "Type struct")
                            (param f CALLABLE "Read handler
                                               `(fn (_ buffer) ...)`"))
      (doc "Push a read handler onto a type's read stack." (returns ANY "nil")
        (sample "(Type push-read (Type by-atom point) point-read)" "the reader now builds a POINT token's value with point-read"))
      ((prim-ref (lit type) (lit push-read)) ts f))
    (method push-iter (self (param ts ANY "Type struct")
                            (param f CALLABLE "Iter handler
                                               `(fn (_ obj) -> iterator)`"))
      (doc "Push an iter handler onto a type's iter stack -- sets how
            `(iter obj)` builds an iterator."
        (returns ANY "nil")
        (sample "(Type push-iter (Type by-atom point) (fn (_ p) (iter (point->list p))))" "(iter p) on a POINT value now walks its coordinates"))
      ((prim-ref (lit type) (lit push-iter)) ts f))
    (method push-op (self (param ts ANY "Type struct")
                          (param op ATOM "Operator symbol, e.g. `'+`")
                          (param f CALLABLE "Binary handler `(fn (_ a b) ...)`;
                                             owns coercing a plain operand"))
      (doc "Register a binary generic-operator handler on a type; the C
            operators (`+ - * / % = <`) dispatch here. A re-registration
            shadows the older handler."
        (returns ANY "nil")
        (sample "(Type push-op (Type by-atom point) '+ (fn (_ a b) (point-add a b)))" "(+ p q) on POINT values now calls point-add"))
      ((prim-ref (lit type) (lit push-op)) ts op f))
    ; The arithmetic refusal of #52, for any non-numeric type: x/core/op-guard
    ; installs it on string, list, pair and vector, and x/type/bool on BOOL.
    ; One raising handler per operator, so the message names both.  `=` is
    ; left out on purpose: it is a value-word compare in the fallthrough,
    ; which interned symbols answer correctly by pointer.  It runs at every
    ; boot, five types by six operators, so it calls the push-op prim itself
    ; in a plain loop: through (Type push-op) and (List for-each) it cost 0.7%
    ; of an x-core boot's evaluations.
    (method refuse-arithmetic! (self (param ts ANY "Type struct (from Type by-atom)")
                                     (param tname STRING "The type's name, as the error
                                                          message spells it"))
      (doc "Make a type refuse the arithmetic operators (`+ - * / % <`) with an
            `err:type` naming the operator and TNAME, where the C prims would
            otherwise fall through to integer arithmetic on the object's
            pointer."
        (returns ANY "nil")
        (sample "(Type refuse-arithmetic! (Type by-atom point) \"point\")" "(+ p 1) on a POINT value now raises err:type \"no + for point\""))
      (let ((push-op (prim-ref (lit type) (lit push-op))))
        (let loop ((ops (list (lit +) (lit -) (lit *) (lit /) (lit %) (lit <))))
          (if (null? ops) ()
            (let ((op (first ops)))
              (do
                (push-op ts op
                  (fn (_ a b)
                    (Err raise (lit type)
                      (%str-append "no " (%str-append (symbol->str op) (%str-append " for " tname)))
                      ())))
                (loop (rest ops))))))))
    (method cast! (self (param obj ANY "Object to relabel")
                        (param src ANY "Object whose type label to copy"))
      (doc "LOW-LEVEL: overwrite OBJ's type label with SRC's (raw pointer write)."
        (returns ANY "OBJ, relabelled")
        (sample "(Type cast! payload (Type make-instance point ()))" "payload now answers POINT to (Type of payload); nothing checks that its layout fits"))
      ((prim-ref (lit type) (lit cast!)) obj src))))

; (Type named NAME): the type registered under NAME, nil when none is.  The
; set of types is open -- the tower, a lang and a program register and retire
; types -- so this is a lookup of the registry as it stands, not a list of
; statics.  NAME is written bare or quoted, (Type named INTEGER) or
; (Type named "INTEGER"); any other form is evaluated and must answer a symbol
; or a string.  A (method ...) form would evaluate its argument, so the static
; is an operative, added through the class's open door.
(def %type-named
  (fn (self name l)
    (if (null? l) ()
      (if (str=? ((prim-ref (lit type) (lit name)) (first (first l))) name)
        (first (first l))
        (self name (rest l))))))
(Type def-static! (lit named)
  (op (self form) e
    (let ((name (if (if (symbol? form) #t (str? form)) form (eval form e))))
      (%type-named (if (symbol? name) (symbol->str name) name)
                   ((prim-ref (lit type) (lit alist)))))))
(doc Type/named "Look up a type handle by its registered name: nil when no
                 registered type has that name. NAME is a bare symbol or a
                 string as written; any other form is evaluated and must answer
                 one."
  (param name ANY "The registered name: a symbol or a string as written, or a
                   form that answers one")
  (returns ATOM "The type's handle atom, or nil")
  (example "(Type name (Type named INTEGER))" "\"INTEGER\""))

; --- Unit labels for the engine's own atom types ----------------------------
;
; Each of these carries ONE data unit that is not a reference: an integer or
; character holds the value itself, a string or symbol holds a pointer to
; bytes, a primitive or pointer holds an address C owns.  None of them
; declared anything before, which left the unit count -- the thing an image
; writer or any reflective walker needs to know where an object ends --
; recorded nowhere but the C constructors.
;
; The count could not simply be declared: the collector's fallback traverses
; every declared unit with x_heap_tree_mark, which sets the mark bit THROUGH
; the pointer before it can establish the pointer is on the heap, so a traced
; `bytes` unit writes into the bytes it names.  Declaring each unit's LABEL
; is what makes the count safe to state -- and safe by construction here,
; because a type with no units was never traversed at all and a type whose
; units are all non-`ref` is not traversed either.  Same behaviour, more
; information.
; The coordinate is an engine capability: an engine that predates it answers
; nil for (type set-unit-labels!), and the types simply stay undeclared -- the state
; every engine was in before this.  Guarded rather than required so the
; platform still boots on the pinned engine while the unit-labels release lands.
; UNIT LABELS ARE PER-BASE, and that is the reason this is data rather than a run of
; calls.  A fresh (Base make) carries none of them, and a type with no mask
; means "every unit is a reference" -- so anything reading units generically
; then dereferences a PROCEDURE's call pointer.  Declaring them on another base
; is walking its own type alist, which needs the rows, not the samples -- and
; the rows live in their own file because the image loader (lib/img.x) needs
; them on a base with no class system at all.
(import x/type/unit-label-rows)

(def %type-unit-labels-find
  (fn (self rows nm)
    (if (null? rows) ()
      (if (str=? (first (first rows)) nm) (first rows) (self (rest rows) nm)))))
(def %type-unit-labels-row!
  (fn (_ ts)
    ((fn (_ row)
       (if (null? row) ()
         (Type set-unit-labels! ts (first (rest row)) (first (rest (rest row))))))
     (%type-unit-labels-find %type-unit-label-rows ((Type wrap ts) name)))))
(def %type-declare-unit-labels!
  (fn (self alist)
    (if (null? alist) ()
      (do (%type-unit-labels-row! (rest (first alist))) (self (rest alist))))))

(if (null? (prim-ref (lit type) (lit set-unit-labels!)))
  ()
  (%type-declare-unit-labels! (first %reflect-type-alist-cell)))

(doc (provide x/type/type Type)
  (note "Mechanism in lib/x/type/struct.x, filed under catalogue ns `type`;
         load-time wiring fetch-and-caches the helpers instead of calling the
         class.")
  (note "`(Type wrap t)` makes a type interactive: `(t name)`,
         `(t cell 'type-write-stack)`, `(t fields)`, `(t push-write f)`. Field
         names come from the layout contract
         (engine/tools/contract/base-paths.x); `(Type fields)` lists them.")
  (example "(Type name (Type of 0))" "\"INTEGER\"")
  "Type-system reflection: construction, lookup, struct navigation, and
   handler-stack wiring on the Type class.")
