; fn-compile.x -- a program's closure compiled where it stands
; lint-known: %isa-bare %isa-keep %isa-catalogue
;
; (compile-fn! NAME F) rewrites the closure F into the function world of
; compile-asm (lib/x/tool/asm-compile.x) and installs the compiled version
; into F itself through (Compiled in-place-on-call ...): every holder of F
; calls it, and the interpreted version stays on the list as the reference.
; After a state image is loaded F compiles again at its first call.  A body
; the rewrite cannot carry is refused with its reason, and F stays
; interpreted.
;
; What the rewrite carries:
;
;   integers   int+ int- int* int/ int% int& int| int^ int<< int>> on raw words,
;              boxed only where a value leaves the arithmetic; int< and int=
;              as a branch in a test, #t or #f as a value; a door that hands
;              an operand to its type's handler on raw words only when its
;              operands are integers, and a call of the door otherwise; + - < > <= >= =
;              of two operands, bound at the root, on raw words when both
;              are integers and the sum or difference fits a word, and a
;              call of the operator otherwise
;   objects    first rest pair eq? null? not obj-ref obj-set!, and pair? and
;              symbol? as a read of the operand's type name
;   control    if when unless match do and or, def of a local, set! of a
;              local or a free name, let as fresh locals, a named let as
;              the fn literal it stands for,
;              guard outlined into closures the engine's guard runs
;   closures   a fn literal outlined, handed the locals it reads as values
;   calls     a call of F itself (a jump in tail position), and a call of
;              any closure or any C primitive the engine's ISA manifest does
;              not label spine, with values, by name or fetched at the
;              call as ((prim-ref (lit GROUP) (lit NAME)) ...); display, error,
;              symbol->str and bytes->str, called the same way, and so are
;              (eval FORM ENV) and (%base); a send (C SEL ...) to a class's
;              public static method, as a call of the method method-of
;              resolves, and to its own public static field, as a call of
;              the class; a send (L SEL ...) to a local, SEL a name bound
;              nowhere, as a call of L's value with the selector, which
;              dispatches as it does interpreted; (L X ...), X a bound
;              name, as a call with X's value when L holds a closure or a
;              primitive, and as a send of the name X when it holds any
;              other value, decided each time the call runs
;              a call whose head is a form, ((H ...) ARG ...), as a call
;              of a fresh local bound to the form's value
;              and, where X is a let local, the name X is the one sent
;   objects    (new C INIT ...), C a name bound to a class, as a call of
;              new-from with the supplied values, split with C's fields
;              when F is compiled and evaluated in their order
;
; A free name is read through its binding cell, found by the engine's lookup
; when F is compiled ((Env cell ...)): a later set! or def of the name is
; seen, as interpreted code sees it.  A head is decided when F is compiled,
; by the value its name is bound to then: an integer door is compiled as the
; operation, a closure as a call, a class send as a call of the method it
; resolves to then.  Rebinding one of those names, or redefining that
; method, afterwards is not seen until F is compiled again.
;
; A call runs code that can collect, so an object the frame holds across a
; call must be in a cell (the function world, asm-compile.x).  The rewrite
; binds to a local every operand that holds a value while a later operand
; makes a call.

(module x/tool/fn-compile)
(import x/type/class)
(import x/type/env)
(import x/type/module)
(import x/sys/gc)
(import x/core/fn)
(import x/tool/compiled)
(import x/tool/asm-cache asm-compile-cached asm-compile-kept asm-fn-values)
(import x/type/base)
(import x/core/doors char->int image-transient! int% int& int* int+ int- int/ int< int<< int= int>> int^ int| io-display-to-str obj->ptr obj-ref obj-same? obj-set! ptr->int ptr-ref-word ptr-set-word! str->sym str-byte-len str-byte-ref str-byte-sub type-of)

; --- What a head means --------------------------------------------------------

; The integer doors that compile to one instruction on raw words.
(def %fc-raw-ops
  (list (pair int+ (lit +)) (pair int- (lit -)) (pair int* (lit *))
        (pair int/ (lit /)) (pair int% (lit %)) (pair int& (lit &))
        (pair int| (lit |)) (pair int^ (lit ^)) (pair int<< (lit <<)) (pair int>> (lit >>))))
(def %fc-cmp-ops
  (list (pair int< (lit <)) (pair int= (lit =))))

; The forms the rewrite knows, by the value their name is bound to.
(def %fc-forms
  (list (pair if (lit if)) (pair when (lit when)) (pair unless (lit unless))
        (pair match (lit match)) (pair do (lit do)) (pair def (lit def))
        (pair set! (lit set!)) (pair lit (lit lit)) (pair and (lit and))
        (pair or (lit or)) (pair not (lit not)) (pair first (lit first))
        (pair rest (lit rest)) (pair pair (lit pair)) (pair eq? (lit eq?))
        (pair null? (lit null?)) (pair obj-ref (lit obj-ref))
        (pair obj-set! (lit obj-set!)) (pair pair? (lit pair?))
        (pair symbol? (lit symbol?))))

; The type-name handle each type test asks for, as type-of answers it for
; a value of the type.
(def %fc-type-names
  (list (pair (lit pair?) (type-of (pair 1 2)))
        (pair (lit symbol?) (type-of (lit a)))
        (pair (lit integer?) (type-of 0))
        (pair (lit closure) (type-of (fn (_) ())))
        (pair (lit primitive) (type-of eq?))))

; The primitives a compiled body may call with values: every one the engine's
; ISA manifest files under a label other than spine.  A spine primitive is
; the evaluator itself (def, fn, guard, lit, match, apply) and is handed its
; operands as forms; every other C primitive evaluates its operands as an
; applicative does.  A manifest name bound to something other than a
; primitive (the library's wrappers of the raw bitwise operators) adds
; nothing, and a primitive the manifest does not list is not called.
(include (Str append %engine-root "/tools/contract/isa.x"))
(def %fc-prim-type (type-of eq?))
(def %fc-isa-value
  (fn (_ v acc) (if (eq? (type-of v) %fc-prim-type) (pair v acc) acc)))
(def %fc-isa-bare
  (fn (self rows acc)
    (match
      ((null? rows) acc)
      ((eq? (first (rest (first rows))) (lit spine)) (self (rest rows) acc))
      (#t (self (rest rows)
            (guard (_ acc) (%fc-isa-value (eval (first (first rows))) acc)))))))
(def %fc-isa-catalogue
  (fn (self rows acc)
    (def row (if (null? rows) () (first rows)))
    (match
      ((null? rows) acc)
      ((eq? (first (rest (rest row))) (lit spine)) (self (rest rows) acc))
      (#t (self (rest rows)
            (guard (_ acc)
              (%fc-isa-value (prim-ref (first row) (first (rest row))) acc)))))))
(def %fc-applicatives
  (%fc-isa-catalogue %isa-catalogue
    (%fc-isa-bare %isa-keep (%fc-isa-bare %isa-bare ()))))
; Four heads the manifest does not offer are called with values too.  A
; call site hands its callee each value as a (lit V) form, so a head that
; evaluates each operand once, in order, in the caller's environment answers
; compiled as it does interpreted.  display is an operative that evaluates
; every operand before it prints the first; error is filed under spine and
; evaluates its one operand; symbol->str and bytes->str are the engine's bare
; names for the primitives the manifest lists as (sym ->str) and
; (bytes ->str).  Each is known by the value
; its name has when this file loads: a name rebound since is refused as
; before.
(def %fc-evaluating (list display error symbol->str bytes->str))
; Two spine primitives are called with values at one operand count, by value
; and count.  eval with an environment evaluates both operands and then the
; first one's value there; without one it reads the frame of its caller,
; which a compiled body does not have.  %base has no operands.
(def %fc-counted (list (pair eval 2) (pair %base 0)))
(def %fc-counted?
  (fn (_ v args)
    (def row (%fc-assq v %fc-counted))
    (and (not (null? row)) (int= (%length args) (rest row)))))
; And every closure compile-fn! has been given, which is a primitive once
; it is compiled.
(def %fc-compiled ())
(def %fc-applicative?
  (fn (_ v)
    (or (eq? (Fn label v) (lit fn))
        (List any? (fn (_ a) (obj-same? a v)) %fc-applicatives)
        (List any? (fn (_ a) (obj-same? a v)) %fc-evaluating)
        (List any? (fn (_ a) (obj-same? a v)) %fc-compiled)
        (List any? (fn (_ a) (obj-same? a v)) %fc-generic-values))))

(def %fc-assq
  (fn (self v l)
    (match
      ((null? l) ())
      ((obj-same? (first (first l)) v) (first l))
      (#t (self v (rest l))))))

(def %fc-memq
  (fn (self x l)
    (match ((null? l) #f) ((eq? (first l) x) #t) (#t (self x (rest l))))))

; --- The rewrite's state, one closure at a time ---------------------------------

(def %fc-target ())
(def %fc-env ())
(def %fc-self ())                ; the self parameter as F wrote it
(def %fc-names ())               ; parameters and locals
(def %fc-fvars ())               ; ((name . value) ...), newest first
(def %fc-cells ())               ; ((free-name . fvar-name) ...)
(def %fc-lits ())                ; the body's literals, in the order %fc-literals walks them
(def %fc-count 0)
(def %fc-taken ())               ; the names F's parameters and body hold

(def %fc-refuse
  (fn (_ . parts)
    (Err raise (lit value) (%fold (fn (_ a s) (Str append a s)) "fn-compile: " parts) ())))

; A name F does not hold.  The count starts again for each closure, and a
; closure outlined from another holds that one's fresh names as parameters.
(def %fc-fresh
  (fn (self stem)
    (set! %fc-count (int+ %fc-count 1))
    ((fn (_ s) (if (%fc-memq s %fc-taken) (self stem) s))
     (str->sym (Str append stem (%number->str %fc-count))))))

; --- What an fvar's name says ---------------------------------------------------
; An fvar's value is this process's: a binding cell, a list a call site
; fills, a method.  Its NAME says how the value is come by from F alone, so
; the compiled code can be kept apart from the process that made it and the
; values found again by name (%fc-fvar-values), with no rewrite of F:
;
;   %self            F
;   %c:NAME          the binding cell of the free name NAME in F's environment
;   %t:N:I           a call site's template for N arguments, the I-th name
;                    the rewrite made, so each site has its own
;   %k:true          #t
;   %l:K             the K-th literal of F's body, as %fc-literals walks it
;   %q:NAME          the symbol NAME
;   %m:HEAD:SEL      the method (method-of C SEL), C the value of HEAD
;   %y:FORM          the type name pair? or symbol? asks for, or
;                    integer? for the generic operators' fast path
;   %x:pair %x:guard the pair primitive and the door a guard runs through
;
; A constant that is none of these has a name that says nothing, %fc-kN: an
; outlined guard's two closures are made by the rewrite and by nothing else.
(def %fc-name (fn (_ . parts) (str->sym (%fold (fn (_ a s) (Str append a s)) "" parts))))
(def %fc-x-pair (%fc-name "%x:pair"))
(def %fc-x-guard (%fc-name "%x:guard"))
(def %fc-x-new-from (%fc-name "%x:new-from"))
(def %fc-k-true (%fc-name "%k:true"))

; The literals of BODY, in order: each (lit X)'s X, whole, and each atom
; that is neither a name nor nil.
(def %fc-literals
  (fn (_ body)
    (def acc (pair () ()))
    ((fn (walk e)
       (match
         ((null? e) ())
         ((symbol? e) ())
         ((not (pair? e)) (%set-first! acc (pair e (first acc))))
         ((and (eq? (first e) (lit lit)) (pair? (rest e)))
           (%set-first! acc (pair (first (rest e)) (first acc))))
         (#t ((fn (each l) (when (pair? l) (do (walk (first l)) (each (rest l))))) e))))
     body)
    (List reverse (first acc))))

; NAME bound to V among the fvars, once.
(def %fc-fvar!
  (fn (_ name v)
    (when (null? (%fc-assq name %fc-fvars))
      (set! %fc-fvars (pair (pair name v) %fc-fvars)))
    name))

; The name of constant V when the rewrite gives none: the literal of the
; body it is, or a name that says nothing.
(def %fc-const-name
  (fn (_ v)
    (def k
      ((fn (self l i) (match ((null? l) ()) ((obj-same? (first l) v) i) (#t (self (rest l) (int+ i 1)))))
       %fc-lits 0))
    (match
      ((symbol? v) (%fc-name "%q:" (symbol->str v)))
      ((null? k) (%fc-fresh "%fc-k"))
      (#t (%fc-name "%l:" (%number->str k))))))

; A constant, as an fvar holding it; NAME when the rewrite knows what it is.
(def %fc-const
  (fn (_ v . name)
    (match
      ((null? v) ())
      ((eq? v #f) (lit %false))
      ((eq? v #t) (%fc-fvar! %fc-k-true v))
      ((null? name) (%fc-fvar! (%fc-const-name v) v))
      (#t (%fc-fvar! (first name) v)))))

; A template's name: its arguments, and a count that makes it the site's own.
(def %fc-template-name
  (fn (_ n)
    (set! %fc-count (int+ %fc-count 1))
    (%fc-name "%t:" (%number->str n) ":" (%number->str %fc-count))))

; A free name's binding cell, as an fvar.
(def %fc-binding
  (fn (_ name)
    (def cell (Env cell %fc-env name))
    (when (null? cell)
      (%fc-refuse "the free name " (symbol->str name) " is unbound"))
    cell))

(def %fc-cell
  (fn (_ name)
    (def known (%fc-assq name %fc-cells))
    (if (null? known)
      ((fn (_ fv)
         (set! %fc-fvars (pair (pair fv (%fc-binding name)) %fc-fvars))
         (set! %fc-cells (pair (pair name fv) %fc-cells))
         fv)
       (%fc-name "%c:" (symbol->str name)))
      (rest known))))

; What NAME means at the head of a call: (self), (local), or (free . value).
(def %fc-meaning
  (fn (_ name)
    (match
      ((eq? name %fc-self) (lit (self)))
      ((%fc-memq name %fc-names) (lit (local)))
      (#t (pair (lit free) (rest (%fc-binding name)))))))

; The defs of a body, by name, in the order they first appear.
(def %fc-defs
  (fn (_ body)
    (def acc (pair () ()))
    ((fn (walk e)
       (when (pair? e)
         (match
           ((eq? (first e) (lit lit)) ())
           (#t
             (do
               (when (and (eq? (first e) (lit def)) (pair? (rest e)) (symbol? (first (rest e)))
                          (not (%fc-memq (first (rest e)) (first acc))))
                 (%set-first! acc (pair (first (rest e)) (first acc))))
               ((fn (each l) (when (pair? l) (do (walk (first l)) (each (rest l))))) e))))))
     body)
    (List reverse (first acc))))

; --- Calls and the operands held across them ------------------------------------

; Does a rewritten expression make a call?
(def %fc-calls?
  (fn (self e)
    (match
      ((not (pair? e)) #f)
      ((eq? (first e) (lit %call-q)) #t)
      ((eq? (first e) (lit %fc-self)) #t)
      (#t ((fn (each l)
             (match ((not (pair? l)) #f) ((self (first l)) #t) (#t (each (rest l)))))
           e)))))

; An operand nothing can change or free while a call runs: a local, a
; constant (the function itself is one), or nil.
(def %fc-stable?
  (fn (_ e)
    (match
      ((null? e) #t)
      ((symbol? e) #t)
      (#t #f))))

; OPS rewritten to values, and the locals they need: each operand up to the
; last that makes a call is bound to a local first unless it is stable.
; Answers (hoists . operands), the hoists as (def NAME EXPR) forms in order.
(def %fc-hold
  (fn (_ ops)
    (def last
      ((fn (self l i at) (match ((null? l) at) ((%fc-calls? (first l)) (self (rest l) (int+ i 1) i)) (#t (self (rest l) (int+ i 1) at))))
       ops 0 -1))
    ((fn (self l i hoists out)
       (match
         ((null? l) (pair (List reverse hoists) (List reverse out)))
         ((or (int< last i) (%fc-stable? (first l)))
           (self (rest l) (int+ i 1) hoists (pair (first l) out)))
         (#t
           ((fn (_ t)
              (set! %fc-names (pair t %fc-names))
              (self (rest l) (int+ i 1)
                    (pair (list (lit def) t (first l)) hoists) (pair t out)))
            (%fc-fresh "%fc-t")))))
     ops 0 () ())))

; (do HOIST ... FORM), or FORM alone.
(def %fc-with
  (fn (_ hoists form)
    (if (null? hoists) form (pair (lit do) (%append hoists (list form))))))

; --- The rewrite ------------------------------------------------------------------

(def %fc-value ())
(def %fc-raw ())
(def %fc-test ())

(def %fc-bool
  (fn (_ test)
    (list (lit if) test (%fc-const #t) (lit %false))))

(def %fc-body
  (fn (_ forms)
    (match
      ((null? forms) ())
      ((null? (rest forms)) (%fc-value (first forms)))
      (#t (pair (lit do) (List map %fc-value forms))))))

; A raw operation over two or more operands, folded left; one operand of -
; is its negation.
(def %fc-raw-op
  (fn (_ op args)
    (match
      ((null? args) (%fc-refuse "an integer operation with no operand"))
      ((null? (rest args))
        (if (eq? op (lit -)) (list (lit -) (%fc-raw (first args))) (%fc-raw (first args))))
      (#t ((fn (self acc l)
             (if (null? l) acc (self (list op acc (%fc-raw (first l))) (rest l))))
           (list op (%fc-raw (first args)) (%fc-raw (first (rest args))))
           (rest (rest args)))))))

; Every template made, so that each can be emptied before a state image is
; written.  A template holds the values of its last call until the call
; returns (asm-compile.x, %asm-emit-quoted-call!), and past that when the
; call was in tail position or raised out of it; a value there can be a
; Ptr to a string's bytes, which no image can name.  The template is
; registered where it is made, so one made for a rewrite and one read back
; by its name (%fc-fvar-values) are both emptied.
(def %fc-templates ())
(def %fc-empty-templates!
  (fn (_)
    (List for-each
      (fn (_ t) (List for-each (fn (_ slot) (%set-first! (rest slot) ())) t))
      %fc-templates)))

; The template a call site fills and evaluates (asm-compile.x, the function
; world): one (lit ()) for the callee and one for each of N arguments, made
; here with list, so the evaluator reads it as a call.  Each head is the
; operative lit itself, not its name: the template is evaluated in the
; caller's environment, and a name would be looked up there on every call,
; through every frame between the caller and the root.
(def %fc-template
  (fn (_ n)
    (def made
      ((fn (self k acc) (if (int< k 0) acc (self (int- k 1) (pair (list lit ()) acc))))
       n ()))
    (set! %fc-templates (pair made %fc-templates))
    made))

; A call with values: HEAD and ARGS rewritten, held, then (%call-q T ...)
; or a self-call (%fc-self T ...), T the site's template.
(def %fc-call
  (fn (_ head args)
    (def t (%fc-const (%fc-template (%length args)) (%fc-template-name (%length args))))
    ((fn (_ held)
       (%fc-with (first held)
         (if (eq? head (lit %fc-self))
           (pair (lit %fc-self) (pair t (rest held)))
           (pair (lit %call-q) (pair t (rest held))))))
     (%fc-hold (if (eq? head (lit %fc-self))
                 (List map %fc-value args)
                 (pair head (List map %fc-value args)))))))

; obj-ref and obj-set!: word i of the object's data, with the operands held
; as values and the index read raw.
(def %fc-obj
  (fn (_ form args)
    (def held (%fc-hold (List map %fc-value args)))
    (def ops (rest held))
    ; An index bound to a local is read from it; one that was not is
    ; rewritten raw, without the box its value form would build.
    (def index
      (list (lit +) %obj-meta-len
        (if (List any? (fn (_ h) (eq? (first (rest h)) (first (rest ops)))) (first held))
          (list (lit %unbox) (first (rest ops)))
          (%fc-raw (first (rest args))))))
    (%fc-with (first held)
      (if (eq? form (lit obj-ref))
        (list (lit %mem-ref-at) (first ops) index)
        (list (lit %mem-set-at!) (first ops) index (first (rest (rest ops))))))))

(def %fc-form
  (fn (_ form args)
    (match
      ((eq? form (lit lit)) (%fc-const (first args)))
      ((eq? form (lit if))
        (list (lit if) (%fc-test (first args)) (%fc-value (first (rest args)))
              (if (null? (rest (rest args))) () (%fc-value (first (rest (rest args)))))))
      ((eq? form (lit when))
        (list (lit if) (%fc-test (first args)) (%fc-body (rest args)) ()))
      ((eq? form (lit unless))
        (list (lit if) (%fc-test (first args)) () (%fc-body (rest args))))
      ; An arm is a test and one expression, as match reads it.
      ((eq? form (lit match))
        (pair (lit match)
          (List map
            (fn (_ arm)
              (list (if (eq? (first arm) #t) #t (%fc-test (first arm)))
                    (if (null? (rest arm)) () (%fc-value (first (rest arm))))))
            args)))
      ((eq? form (lit do)) (%fc-body args))
      ((eq? form (lit def))
        (list (lit def) (first args) (%fc-value (first (rest args)))))
      ((eq? form (lit set!))
        (if (%fc-memq (first args) %fc-names)
          (list (lit def) (first args) (%fc-value (first (rest args))))
          (list (lit %mem-set-at!) (%fc-cell (first args)) (int+ %obj-meta-len 1)
                (%fc-value (first (rest args))))))
      ((eq? form (lit and)) (pair (lit and) (List map %fc-value args)))
      ((eq? form (lit or)) (pair (lit or) (List map %fc-value args)))
      ((eq? form (lit not))
        (list (lit if) (%fc-test (first args)) (lit %false) (%fc-const #t)))
      ((eq? form (lit first)) (list (lit first) (%fc-value (first args))))
      ((eq? form (lit rest)) (list (lit rest) (%fc-value (first args))))
      ; A pair the evaluator and pair? read as one is a list pair, which
      ; the pair primitive makes.
      ((eq? form (lit pair)) (%fc-call (%fc-const pair %fc-x-pair) args))
      ((or (eq? form (lit eq?)) (eq? form (lit null?))
           (eq? form (lit pair?)) (eq? form (lit symbol?)))
        (%fc-bool (%fc-test (pair form args))))
      ((or (eq? form (lit obj-ref)) (eq? form (lit obj-set!))) (%fc-obj form args))
      (#t (%fc-refuse "no rewrite for " (symbol->str form))))))

; (H . ARGS) with H a symbol: what its name means decides the rewrite.
; The free head's value V decides it.  Raw mode answers a raw word: an
; integer door does so itself, and any other form's value is unboxed.
(def %fc-free-call
  (fn (_ h v args mode)
    (def raw (%fc-assq v %fc-raw-ops))
    (def cmp (%fc-assq v %fc-cmp-ops))
    (def form (%fc-assq v %fc-forms))
    (def value
      (fn (_ e) (if (eq? mode (lit raw)) (list (lit %unbox) e) e)))
    (match
      ((obj-same? v %fc-target) (value (%fc-call (lit %fc-self) args)))
      ((and (null? %fc-door-mode) (%fc-dispatches? v args)) (%fc-door-tree (pair h args) mode))
      ((and (eq? %fc-door-mode (lit slow)) (%fc-dispatches? v args))
        (value (%fc-call (list (lit rest) (%fc-cell h)) args)))
      ((not (null? raw))
        (if (eq? mode (lit raw))
          (%fc-raw-op (rest raw) args)
          (list (lit %box) (%fc-raw-op (rest raw) args))))
      ((not (null? cmp))
        ((fn (_ t) (if (eq? mode (lit test)) t (value (%fc-bool t))))
         (list (rest cmp) (%fc-raw (first args)) (%fc-raw (first (rest args))))))
      ((not (null? form)) (value (%fc-form (rest form) args)))
      ((%fc-generic? h v args) (%fc-generic h args mode))
      ((%fc-applicative? v)
        (value (%fc-call (list (lit rest) (%fc-cell h)) args)))
      ((%fc-counted? v args)
        (value (%fc-call (list (lit rest) (%fc-cell h)) args)))
      ((and (class? v) (pair? args)) (value (%fc-send h v args)))
      ((obj-same? v eval)
        (%fc-refuse "an eval without an environment, which reads the function's own frame"))
      (#t (%fc-refuse "the head " (symbol->str h)
            " is bound to neither a closure nor a form the rewrite knows")))))

; The generic operators with an integer fast path, by name.  / is not one:
; under the numeric tower (/ 1 2) is a rational.  * is not yet: its
; overflow test needs a division.
(def %fc-generic-ops (list (lit +) (lit -) (lit <) (lit >) (lit <=) (lit >=) (lit =)))

; The root's bindings of the generic operators when this file loads.  Each
; is a closure, applicative, but one compiled into its own object, as
; x/tool/obj-compiled compiles < and >, is labelled a primitive like any
; compiled closure; the object is the same before and after that compile,
; so it is known here by identity rather than by its label.
(def %fc-generic-values
  (List map (fn (_ h) ((fn (_ cell) (if (null? cell) () (rest cell))) (Env cell (Env root) h)))
            %fc-generic-ops))

; Is (H A B), H bound to V, a generic operator of two operands?  V must be
; the root environment's binding of H when F is compiled, so a name F's own
; environment rebinds is called as written.
(def %fc-generic?
  (fn (_ h v args)
    (and (%fc-memq h %fc-generic-ops)
         (pair? args) (pair? (rest args)) (null? (rest (rest args)))
         (%fc-applicative? v)
         ((fn (_ cell) (if (null? cell) #f (obj-same? (rest cell) v)))
          (Env cell (Env root) h)))))

; (H A B) with H a generic operator: when A and B are both integers the
; operation runs on their raw words, and otherwise H is called with them,
; as the interpreter calls it.  The words' + and - wrap, so the sum or
; difference R fits a word exactly when it lies on the side of A that B's
; sign says: A + B with B < 0 is below A, and with B >= 0 is not; A - B is
; the reverse.  A result that does not fit is H's to make (a bigint, under
; the tower), so that case calls H too.  Both operands are bound to locals,
; in order, and the test's answer to a third: a raw word is never held in a
; local, whose cell the collector reads.
(def %fc-generic
  (fn (_ h args mode)
    (def a (%fc-fresh "%fc-t"))
    (def b (%fc-fresh "%fc-t"))
    (def ok (%fc-fresh "%fc-t"))
    (set! %fc-names (pair a (pair b (pair ok %fc-names))))
    (def int
      (%fc-const (rest (%fc-assq (lit integer?) %fc-type-names)) (%fc-name "%y:integer?")))
    (def yes (%fc-const #t))
    (def ua (list (lit %unbox) a))
    (def ub (list (lit %unbox) b))
    (def r (list h ua ub))
    (def side
      (fn (_ negative-side)
        (list (lit if) (list (lit <) ub 0)
          (list (lit if) negative-side yes (lit %false))
          (list (lit if) negative-side (lit %false) yes))))
    (def fits
      (match
        ((eq? h (lit +)) (side (list (lit <) r ua)))
        ((eq? h (lit -)) (side (list (lit <) ua r)))
        (#t yes)))
    (def form
      (list (lit do)
        (list (lit def) a (%fc-value (first args)))
        (list (lit def) b (%fc-value (first (rest args))))
        (list (lit def) ok
          (list (lit if) (list (lit %type-is?) a int)
            (list (lit if) (list (lit %type-is?) b int) fits (lit %false))
            (lit %false)))
        (list (lit if) ok
          (if (or (eq? h (lit +)) (eq? h (lit -))) (list (lit %box) r) (%fc-bool r))
          (%fc-call (list (lit rest) (%fc-cell h)) (list a b)))))
    (if (eq? mode (lit raw)) (list (lit %unbox) form) form)))

; --- An integer door whose operand is not an integer ----------------------------
;
; Interpreted, int+ int- int* int/ int% int< and int= of two operands hand
; them to the handler an operand's type registers for the operator (the
; engine's x_type_op_try): (int- n 8), n a bigint, answers the bigint's
; difference, which no instruction on n's raw word makes.  The bitwise doors
; and int- of one operand never dispatch, and answer an integer whatever
; they read.
(def %fc-dispatch-doors (list int+ int- int* int/ int% int< int=))

; How the rewrite carries a door that dispatches: () checks its operands
; (%fc-door-tree), trusted carries it on raw words, and slow calls it.
(def %fc-door-mode ())

(def %fc-dispatches?
  (fn (_ v args)
    (and (pair? args) (pair? (rest args))
         (List any? (fn (_ d) (obj-same? d v)) %fc-dispatch-doors))))

; The door E applies, when E is (H ARG ...) with H a free name bound to one
; of %fc-raw-ops, or nil.
(def %fc-door-of
  (fn (_ e)
    (def cell
      (if (and (pair? e) (symbol? (first e)) (not (eq? (first e) %fc-self))
               (not (%fc-memq (first e) %fc-names)))
        (Env cell %fc-env (first e))
        ()))
    (if (or (null? cell) (null? (%fc-assq (rest cell) %fc-raw-ops))) () (rest cell))))

; The operands of the tree of doors under the door E, in the order they are
; evaluated: each (OPERAND . CHECKED), CHECKED when a door that dispatches
; takes it.  Under E an operation of the tree is one of %fc-raw-ops; a
; comparison there is an operand.
(def %fc-door-leaves
  (fn (self ops checked)
    (if (null? ops) ()
      (%append
        ((fn (_ v)
           (if (null? v)
             (list (pair (first ops) checked))
             (self (rest (first ops)) (%fc-dispatches? v (rest (first ops))))))
         (%fc-door-of (first ops)))
        (self (rest ops) checked)))))

; The operands OPS, each operand of the tree replaced, in order, by the
; next of SUBS.
(def %fc-door-subst
  (fn (self ops subs)
    (if (null? ops) ()
      ((fn (_ e)
         (pair e (self (rest ops) subs)))
       (if (null? (%fc-door-of (first ops)))
         ((fn (_ s) (%set-first! subs (rest (first subs))) s) (first (first subs)))
         (pair (first (first ops)) (self (rest (first ops)) subs)))))))

; E, a door that dispatches heading a tree of doors, in MODE.  Each operand
; of the tree is bound to a local, in order, unless it is an integer or a
; local that no later operand can write; then, when every operand a
; dispatching door takes is an integer, the tree runs on raw words as
; before, and otherwise each dispatching door is called with the values,
; as the interpreter calls it.  A tree whose every such operand is an
; integer literal is the raw tree alone.
(def %fc-door-tree
  (fn (_ e mode)
    (def leaves (%fc-door-leaves (rest e) #t))
    (def int-type (type-of 0))
    (def hoists (pair () ()))
    (def checks (pair () ()))
    (def subs
      ((fn (self l)
         (if (null? l) ()
           ((fn (_ leaf checked)
              (def later-atoms (List all? (fn (_ x) (not (pair? (first x)))) (rest l)))
              (def kept
                (match
                  ((eq? (type-of leaf) int-type) leaf)
                  ((and (symbol? leaf) (not (eq? leaf %fc-self)) (%fc-memq leaf %fc-names) later-atoms)
                    leaf)
                  (#t
                    ((fn (_ t)
                       (%set-first! hoists (pair (list (lit def) t (%fc-value leaf)) (first hoists)))
                       (set! %fc-names (pair t %fc-names))
                       t)
                     (%fc-fresh "%fc-t")))))
              (when (and checked (not (eq? (type-of kept) int-type)))
                (%set-first! checks (pair kept (first checks))))
              (pair kept (self (rest l))))
            (first (first l)) (rest (first l)))))
       leaves))
    (def tree (pair (first e) (%fc-door-subst (rest e) (pair subs ()))))
    (def carried
      (fn (_ m how)
        (set! %fc-door-mode how)
        ((fn (_ r) (set! %fc-door-mode ()) r) (%fc-expr tree m))))
    (if (null? (first checks))
      (carried mode (lit trusted))
      ((fn (_ int)
         (def tests (List map (fn (_ c) (list (lit %type-is?) c int)) (List reverse (first checks))))
         (def slow (carried (lit value) (lit slow)))
         (%fc-with (List reverse (first hoists))
           (list (lit if) (if (null? (rest tests)) (first tests) (pair (lit and) tests))
             (carried mode (lit trusted))
             (if (eq? mode (lit raw)) (list (lit %unbox) slow) slow))))
       (%fc-const (rest (%fc-assq (lit integer?) %fc-type-names)) (%fc-name "%y:integer?"))))))

; (C SEL ARG ...) with C a class: the class runs its public static method
; SEL as (M C ARG ...), so the send is that call, M resolved by method-of
; when F is compiled and C read from its binding.  A send to one of C's own
; public static fields, (C SEL) to read it or (C SEL V) to write it, is a
; call of C itself with (lit SEL) and the values: the class's dispatch reads
; or writes the field where it lives, when the code runs.  A guarded member,
; an inherited field or no member of that name is refused.
(def %fc-send
  (fn (_ h c args)
    (def s (%fc-either-name (first args)))
    (def sel (if (and (pair? s) (eq? (first s) (lit lit)) (pair? (rest s))) (first (rest s)) s))
    (unless (symbol? sel)
      (%fc-refuse "a send to " (symbol->str h) " whose selector is not a name"))
    (def m (method-of c sel))
    (match
      ((not (null? m))
        (%fc-call (%fc-const m (%fc-name "%m:" (symbol->str h) ":" (symbol->str sel))) (pair h (rest args))))
      ((%fc-static-field? c sel)
        (%fc-call (list (lit rest) (%fc-cell h)) (pair (list (lit lit) sel) (rest args))))
      (#t (%fc-refuse "the send (" (symbol->str h) " " (symbol->str sel)
            ") is neither a public static method nor a public static field")))))

; SEL is one of C's own static fields, and reading it from the root
; environment does not raise, as a private or protected one does there.
; A read has no effect.
(def %fc-static-field?
  (fn (_ c sel)
    (and (%fc-memq sel (class-static-fields c))
         (guard (_ #f) (do (eval (list c (list (lit lit) sel)) (Env root)) #t)))))

; Is (H . ARGS), H a local, a send: its first operand a name bound nowhere
; when F is compiled, neither a local nor in F's environment?  As a call of
; a closure the form could only raise, the name being unbound; a value that
; dispatches, an object or a class or a string, takes the name as its
; selector.
(def %fc-local-send?
  (fn (_ args)
    (and (pair? args) (symbol? (first args))
         (not (eq? (first args) %fc-self))
         (not (%fc-memq (first args) %fc-names))
         (null? (Env cell %fc-env (first args))))))

; Is (H . ARGS), H a local, a call whose first operand is a bound name: one
; that is a call with the name's value when H holds a closure or a primitive,
; and a send of the name itself when H holds anything else?
(def %fc-local-either?
  (fn (_ args) (and (pair? args) (or (symbol? (first args)) (%fc-either-form? (first args))))))

; H's type name is a closure's or a primitive's: the test %fc-local-either?
; asks for, answering a type-name handle or nil.
(def %fc-called-with-values
  (fn (_ h)
    (def is
      (fn (_ key)
        (list (lit %type-is?) h
              (%fc-const (rest (%fc-assq key %fc-type-names))
                         (%fc-name "%y:" (symbol->str key))))))
    (list (lit if) (is (lit closure)) (is (lit closure)) (is (lit primitive)))))

; (H . ARGS) with H a symbol: what its name means decides the rewrite.  A
; send to a local is a call of its value with the selector as a literal and
; the operands as values: the value's own handler dispatches, as it does
; interpreted, so a field, a private member, an inherited method and one
; defined later are each found as before.  Where the first operand is a
; bound name, what H holds when the call runs decides, as it does
; interpreted: a closure or a primitive is called with the name's value, and
; any other value is sent the name.
(def %fc-named-call
  (fn (_ h args mode)
    (def m (%fc-meaning h))
    (def value
      (fn (_ e) (if (eq? mode (lit raw)) (list (lit %unbox) e) e)))
    (match
      ((eq? (first m) (lit self)) (value (%fc-call (lit %fc-self) args)))
      ((and (eq? (first m) (lit local)) (%fc-local-send? args))
        (value (%fc-call h (pair (list (lit lit) (first args)) (rest args)))))
      ((and (eq? (first m) (lit local)) (%fc-local-either? args))
        (value (list (lit if) (%fc-called-with-values h)
                 (%fc-call h args)
                 (%fc-call h (pair (list (lit lit) (%fc-either-name (first args))) (rest args))))))
      ((eq? (first m) (lit local)) (value (%fc-call h args)))
      (#t (%fc-free-call h (rest m) args mode)))))

; Is H what an outlined fn literal left at the head of a call?
(def %fc-outlined-head?
  (fn (_ h)
    (and (pair? h) (pair? (rest h))
         (or (eq? (first h) (lit %fc-outcall))
             (and (eq? (first h) (lit lit)) (List any? (fn (_ o) (obj-same? (rest o) (first (rest h)))) %fc-outlined))))))

; Is H the form (prim-ref (lit GROUP) (lit NAME)), with prim-ref the engine's
; own: a primitive fetched from the catalogue where it is called?
(def %fc-prim-ref prim-ref)
(def %fc-lit-name?
  (fn (_ e)
    (and (pair? e) (eq? (first e) (lit lit)) (pair? (rest e))
         (symbol? (first (rest e))) (null? (rest (rest e))))))
(def %fc-prim-head?
  (fn (_ h)
    (and (pair? h) (eq? (first h) (lit prim-ref))
         (pair? (rest h)) (%fc-lit-name? (first (rest h)))
         (pair? (rest (rest h))) (%fc-lit-name? (first (rest (rest h))))
         (null? (rest (rest (rest h))))
         ((fn (_ m) (and (eq? (first m) (lit free)) (obj-same? (rest m) %fc-prim-ref)))
          (%fc-meaning (lit prim-ref))))))

; The primitive the head H fetches, held as a constant.  It is fetched once,
; when F is compiled, where the interpreter fetches it at each call; the
; catalogue answers the same primitive each time.  It must be one a compiled
; body may call with values, as a primitive called by name must.
(def %fc-prim-head
  (fn (_ h)
    (def group (first (rest (first (rest h)))))
    (def name (first (rest (first (rest (rest h))))))
    (def v (guard (_ ()) (%fc-prim-ref group name)))
    (if (and (not (null? v)) (%fc-applicative? v))
      (%fc-const v (%fc-name "%p:" (symbol->str group) ":" (symbol->str name)))
      (%fc-refuse "the head " (io-display-to-str h)
        " fetches no primitive the rewrite calls with values"))))

; (H . ARGS) with H a form and not a name: H's value is bound to a fresh
; local, and the call is then a call of that local, so what the value is
; when the call runs decides how the operands are handed to it, as it does
; interpreted (%fc-named-call).
(def %fc-computed-call
  (fn (_ h args mode)
    (def t (%fc-fresh "%fc-h"))
    (def held (%fc-value h))
    (set! %fc-names (pair t %fc-names))
    ((fn (_ c) (if (eq? mode (lit raw)) (list (lit %unbox) c) c))
     (list (lit do) (list (lit def) t held) (%fc-named-call t args (lit value))))))

; E rewritten in MODE: value (an object), raw (a raw word) or test.
(def %fc-expr
  (fn (_ e mode)
    (match
      ((%fc-either-form? e) (%fc-expr (first (rest (rest e))) mode))
      ((and (pair? e) (eq? (first e) (lit %fc-new)))
        ((fn (_ c) (if (eq? mode (lit raw)) (list (lit %unbox) c) c))
         (%fc-call (%fc-const new-from %fc-x-new-from)
           (list (first (rest e)) (%fc-new-store (rest (rest e)))))))
      ((and (pair? e) (eq? (first e) (lit %fc-guarded)))
        ((fn (_ c) (if (eq? mode (lit raw)) (list (lit %unbox) c) c))
         (%fc-call (%fc-const %fc-guard-door %fc-x-guard) (rest e))))
      ; An outlined fn literal: its closure M called with values, or a call
      ; of what M or the literal's one closure answers.
      ((and (pair? e) (eq? (first e) (lit %fc-outcall)))
        ((fn (_ c) (if (eq? mode (lit raw)) (list (lit %unbox) c) c))
         (%fc-call (%fc-value (first (rest e))) (rest (rest e)))))
      ((and (pair? e) (%fc-outlined-head? (first e)))
        ((fn (_ c) (if (eq? mode (lit raw)) (list (lit %unbox) c) c))
         (%fc-call (%fc-value (first e)) (rest e))))
      ((and (pair? e) (%fc-prim-head? (first e)))
        ((fn (_ c) (if (eq? mode (lit raw)) (list (lit %unbox) c) c))
         (%fc-call (%fc-prim-head (first e)) (rest e))))
      ((pair? e)
        (if (symbol? (first e))
          (%fc-named-call (first e) (rest e) mode)
          (%fc-computed-call (first e) (rest e) mode)))
      ((eq? mode (lit raw))
        (if (eq? (type-of e) (type-of 0))
          e
          (list (lit %unbox) (%fc-expr e (lit value)))))
      ((null? e) ())
      ((eq? e #t) (if (eq? mode (lit test)) #t (%fc-const #t)))
      ((symbol? e)
        (match
          ((eq? e %fc-self) (lit %self))
          ((%fc-memq e %fc-names) e)
          (#t (list (lit rest) (%fc-cell e)))))
      (#t (%fc-const e)))))

(set! %fc-value (fn (_ e) (%fc-expr e (lit value))))
; The form a free head names, or nil.
(def %fc-form-of
  (fn (_ e)
    (if (and (pair? e) (symbol? (first e)) (not (%fc-memq (first e) %fc-names))
             (not (eq? (first e) %fc-self)) (not (eq? (first e) (lit %fc-guarded)))
             (not (eq? (first e) (lit %fc-outcall))) (not (eq? (first e) (lit %fc-new)))
             (not (eq? (first e) (lit %fc-either))))
      ((fn (_ hit) (if (null? hit) () (rest hit)))
       (%fc-assq (rest (%fc-binding (first e))) %fc-forms))
      ())))

; eq? compares value words (docs/spec.md, eq?): an integer or a character
; by its value, any other object by its first data word, and nil only to
; nil.  Comparing the two objects' addresses answers #f for two integer
; objects of one value, which the interpreter answers #t.  Both operands
; are bound to locals, in order, and nil is tested before %unbox reads
; either one's first data word.
(def %fc-eq
  (fn (_ ops)
    (def a (%fc-fresh "%fc-t"))
    (def b (%fc-fresh "%fc-t"))
    (set! %fc-names (pair a (pair b %fc-names)))
    (def yes (%fc-const #t))
    (list (lit do)
      (list (lit def) a (first ops))
      (list (lit def) b (first (rest ops)))
      (list (lit if) (list (lit =) a ())
        (list (lit if) (list (lit =) b ()) yes (lit %false))
        (list (lit if) (list (lit =) b ()) (lit %false)
          (list (lit if) (list (lit =) (list (lit %unbox) a) (list (lit %unbox) b))
            yes (lit %false)))))))

; In a test, null? compares words and branches, eq? compares value words
; (%fc-eq), and pair? and symbol? read the operand's type name, with no #t
; or #f built.
(set! %fc-test
  (fn (_ e)
    ((fn (_ form)
       (match
         ((eq? form (lit null?)) (list (lit =) (%fc-value (first (rest e))) ()))
         ((or (eq? form (lit pair?)) (eq? form (lit symbol?)))
           (list (lit %type-is?) (%fc-value (first (rest e)))
                 (%fc-const (rest (%fc-assq form %fc-type-names)) (%fc-name "%y:" (symbol->str form)))))
         ((eq? form (lit eq?)) (%fc-eq (List map %fc-value (rest e))))
         (#t (%fc-expr e (lit test)))))
     (%fc-form-of e))))
(set! %fc-raw (fn (_ e) (%fc-expr e (lit raw))))

; --- let, as locals ----------------------------------------------------------------
;
; (let ((N E) ...) BODY ...) is ((fn (_ N ...) BODY ...) E ...): each E is
; evaluated in the enclosing scope, then BODY runs in a scope of its own.
; Before the rest of the rewrite it becomes (do (def N' E) ... BODY ...),
; with a fresh local N' for each N and for each def of BODY's own scope,
; renamed through BODY.  Each E keeps the enclosing names, so the binding
; stays parallel.  A named let, (let NAME ((N E) ...) BODY ...), is the
; fn literal it stands for, ((fn (NAME N ...) BODY ...) E ...), as
; x/core/control builds it, and is rewritten as that literal called where
; it is written: a closure of its own, compiled in turn, whose calls of
; NAME are jumps.

; Is `let` in the closure being rewritten the let of x/core/control?
(def %fc-let? #f)
(def %fc-either? #f)             ; whether a renamed first operand keeps its name
(def %fc-new? #f)                ; whether new here is the core new

; Is NAME, in the closure being rewritten, the form V: bound to it in F's
; environment, and neither a parameter of F nor a def of BODY?
(def %fc-core-here?
  (fn (_ name v ps body)
    (def cell (Env cell %fc-env name))
    (and (not (null? cell)) (obj-same? (rest cell) v)
         (not (%fc-memq name ps)) (not (%fc-memq name (%fc-defs body))))))

(def %fc-let-form?
  (fn (_ e) (and %fc-let? (pair? e) (eq? (first e) (lit let)))))

; (new C INIT ...), C a free name bound to a class when F is compiled, split
; before the let pass renames anything: a field name in the operands is a
; name and not a local.  The operands are split into positional values and
; the name/value tail with C's fields, as new splits them when it runs, and
; the supplied values are put in the order of C's fields, the order new
; evaluates them in: (%fc-new C (lit NAME) VALUE ...).  A key that names no
; field of C, or more positional values than C has fields, is refused, so
; the error new raises for it is raised interpreted.
(def %fc-new-form?
  (fn (_ e) (and %fc-new? (pair? e) (eq? (first e) (lit new)) (pair? (rest e)))))

(def %fc-unnew
  (fn (_ e m)
    (def c (first (rest e)))
    (def cell
      (if (and (symbol? c) (null? (%fc-assq c m)) (not (%fc-memq c %fc-outer)))
        (Env cell %fc-env c)
        ()))
    (unless (and (not (null? cell)) (class? (rest cell)))
      (%fc-refuse "a new whose class is not a name bound to a class: " (io-display-to-str c)))
    (def class (rest cell))
    (def hot (%class-hot class))
    (def fields (first (rest (rest hot))))
    (def store
      (guard (err (%fc-refuse "a new of " (io-display-to-str class)
                    " with operands it does not take: " (Err text err)))
        (do (def made (%positional->store (rest (rest e)) (first (rest (rest (rest hot)))) fields class))
            (%check-init-keys made fields class)
            made)))
    (pair (lit %fc-new)
      (pair c
        ((fn (self fs)
           (match
             ((null? fs) ())
             (#t ((fn (_ found)
                    (if (null? found) (self (rest fs))
                      (pair (list (lit lit) (first (first fs)))
                        (pair (%fc-unlet (first found) m) (self (rest fs))))))
                  (%opt-cell (first (first fs)) store)))))
         fields)))))

; (%fc-new C (lit NAME) VALUE ...) as a call of new-from with C and the
; store ((NAME . VALUE) ...), which builds the instance as new does:
; defaults, the %init hook.
(def %fc-new-store
  (fn (self l)
    (if (null? l) ()
      (list (lit pair) (list (lit pair) (first l) (first (rest l))) (self (rest (rest l)))))))

; The names a let body binds in its own scope: NAMES, then each def of
; BODY not already among them.  A nested let's body is a scope of its own,
; and its values are evaluated in this one.
(def %fc-scope-names
  (fn (_ names body)
    (def acc (pair (List reverse names) ()))
    ((fn (walk e)
       (when (pair? e)
         (match
           ((eq? (first e) (lit lit)) ())
           ((%fc-let-form? e)
             (when (and (pair? (rest e)) (List list? (first (rest e))))
               (List map (fn (_ b) (when (pair? b) (walk (rest b)))) (first (rest e)))))
           (#t
             (do
               (when (and (eq? (first e) (lit def)) (pair? (rest e)) (symbol? (first (rest e)))
                          (not (%fc-memq (first (rest e)) (first acc))))
                 (%set-first! acc (pair (first (rest e)) (first acc))))
               ((fn (each l) (when (pair? l) (do (walk (first l)) (each (rest l))))) e))))))
     body)
    (List reverse (first acc))))

(def %fc-rename
  (fn (_ s m) ((fn (_ hit) (if (null? hit) s (rest hit))) (%fc-assq s m))))

(def %fc-unlet ())
(def %fc-unlet-list
  (fn (self l m)
    (if (pair? l) (pair (%fc-unlet (first l) m) (self (rest l) m)) (%fc-unlet l m))))

(def %fc-let-binding?
  (fn (_ b)
    (and (pair? b) (symbol? (first b)) (pair? (rest b)) (null? (rest (rest b))))))

; (let NAME ((N E) ...) BODY ...) as ((fn (NAME N ...) BODY ...) E ...),
; rewritten in the scope M.  Its fn is the one x/core/control's let would
; build, so it is refused when fn is not the core fn here.
(def %fc-named-let
  (fn (_ e m)
    (def name (first (rest e)))
    (def bs (if (pair? (rest (rest e))) (first (rest (rest e))) ()))
    (unless (and (pair? (rest (rest e))) (List list? bs) (List all? %fc-let-binding? bs))
      (%fc-refuse "a named let whose bindings are not a list of (name value)"))
    (def body (rest (rest (rest e))))
    (unless (pair? body) (%fc-refuse "a named let with no body"))
    (unless %fc-fn? (%fc-refuse "a named let where fn is not the core fn"))
    (%fc-unlet
      (pair (pair (lit fn) (pair (pair name (List map first bs)) body))
            (List map (fn (_ b) (first (rest b))) bs))
      m)))

(def %fc-unlet-let
  (fn (_ e m)
    (if (and (pair? (rest e)) (symbol? (first (rest e))))
      (%fc-named-let e m)
      (%fc-unlet-plain e m))))

(def %fc-unlet-plain
  (fn (_ e m)
    (def bs (if (pair? (rest e)) (first (rest e)) ()))
    (unless (and (pair? (rest e)) (List list? bs) (List all? %fc-let-binding? bs))
      (%fc-refuse "a let whose bindings are not a list of (name value)"))
    (def body (rest (rest e)))
    (unless (pair? body) (%fc-refuse "a let with no body"))
    (def inits (List map (fn (_ b) (%fc-unlet (first (rest b)) m)) bs))
    (def inner
      (%fold (fn (_ acc n) (pair (pair n (%fc-fresh "%fc-l")) acc)) m
        (%fc-scope-names (List map first bs) body)))
    (def defs
      ((fn (self l vs)
         (if (null? l) ()
           (pair (list (lit def) (%fc-rename (first (first l)) inner) (first vs))
                 (self (rest l) (rest vs)))))
       bs inits))
    (pair (lit do) (%append defs (%fc-unlet-list body inner)))))

; --- guard, outlined ---------------------------------------------------------------
;
; The engine's guard catches a raise by returning to the C stack it saved
; when it was entered, and code compiled here cannot save one.  So
; (guard (V H) B) is outlined: B becomes (fn (_ L ...) B) and H becomes
; (fn (_ V L ...) H), both made in F's environment, where L are the locals
; of F they read.  F calls %fc-guard-door with the two and the values of
; L, and the door runs the engine's guard.  Each outlined closure is given
; to compile-fn! after F.  A B or H that would def or set! a local of F is
; refused: the outlined copy cannot write it back.  A guard inside B or H
; stays a guard there, outlined when that closure is compiled.

(def %fc-guard? #f)
(def %fc-outer ())                ; F's parameters and defs, during the pre-pass
(def %fc-outlined ())             ; ((name . closure) ...), compiled after F

(def %fc-guard-door
  (fn (_ body handler . vals)
    (guard (e (apply handler (pair e vals))) (apply body vals))))

(def %fc-guard-form?
  (fn (_ e) (and %fc-guard? (pair? e) (eq? (first e) (lit guard)))))

; The names E mentions outside lit, each once, in the order they appear.
(def %fc-mentions
  (fn (_ e)
    (def acc (pair () ()))
    ((fn (walk x)
       (match
         ((symbol? x)
           (unless (%fc-memq x (first acc)) (%set-first! acc (pair x (first acc)))))
         ((not (pair? x)) ())
         ((eq? (first x) (lit lit)) ())
         (#t ((fn (each l) (if (pair? l) (do (walk (first l)) (each (rest l))) (walk l))) x))))
     e)
    (List reverse (first acc))))

; The names E defs or set!s, outside lit.
(def %fc-writes
  (fn (_ e)
    (def acc (pair () ()))
    ((fn (walk x)
       (when (and (pair? x) (not (eq? (first x) (lit lit))))
         (do
           (when (and (or (eq? (first x) (lit def)) (eq? (first x) (lit set!)))
                      (pair? (rest x)) (symbol? (first (rest x))))
             (%set-first! acc (pair (first (rest x)) (first acc))))
           ((fn (each l) (when (pair? l) (do (walk (first l)) (each (rest l))))) x))))
     e)
    (first acc)))

(def %fc-unguard
  (fn (_ e m)
    (def spec (if (pair? (rest e)) (first (rest e)) ()))
    (unless (and (pair? spec) (symbol? (first spec)) (pair? (rest spec))
                 (null? (rest (rest spec))) (pair? (rest (rest e)))
                 (null? (rest (rest (rest e)))))
      (%fc-refuse "a guard not of the form (guard (NAME HANDLER) BODY)"))
    (def v (%fc-fresh "%fc-e"))
    ; A fn literal in B or H is outlined when that closure is compiled.
    (def fn? %fc-fn?)
    (set! %fc-guard? #f)
    (set! %fc-fn? #f)
    (def body (%fc-unlet (first (rest (rest e))) m))
    (def handler (%fc-unlet (first (rest spec)) (pair (pair (first spec) v) m)))
    (set! %fc-guard? #t)
    (set! %fc-fn? fn?)
    (def known (%append %fc-outer (List map rest m)))
    (when (List any? (fn (_ s) (%fc-memq s known)) (%fc-writes (list body handler)))
      (%fc-refuse "a guard that defines or sets a local of the function"))
    (def locals
      (List filter (fn (_ s) (and (not (eq? s (lit _))) (%fc-memq s known)))
        (%fc-mentions (list body handler))))
    (def bf (eval (list (lit fn) (pair (lit _) locals) body) %fc-env))
    (def hf (eval (list (lit fn) (pair (lit _) (pair v locals)) handler) %fc-env))
    (set! %fc-outlined
      (pair (pair (lit %fc-guard-body) bf) (pair (pair (lit %fc-guard-handler) hf) %fc-outlined)))
    (pair (lit %fc-guarded) (pair (list (lit lit) bf) (pair (list (lit lit) hf) locals)))))

; --- fn literals, outlined ---------------------------------------------------------
;
; A (fn PARAMS BODY ...) in F makes a closure over F's scope, and F's
; locals live on the machine stack, where no closure keeps them.  So the
; literal is outlined and handed the locals of F it reads, L, as values:
;
;   ((fn (S P ...) B ...) A ...), called where it is written, with S only
;   at the head of a call in B, is (G L ... A ...).  G is
;   (fn (S L ... P ...) B' ...), each (S X ...) of B being (S L ... X ...)
;   in B'; G is made in F's environment and compiled after F.
;
;   Any other literal that reads no L is made once, in F's environment when
;   F is compiled, and compiled after F: each evaluation of the literal
;   answers that one closure.
;
;   Any other is (M L ...).  M answers W, an interpreted closure whose body
;   is one call: of G, the literal's body compiled once, with W and the
;   values (%fc-maker).
;
; The closure holds L's values and not F's bindings, so a literal whose
; body set!s an L is refused, and so is a closure M makes over an L that F
; defines after it, or defines again or sets after it.

(def %fc-fn? #f)
(def %fc-captures ())             ; the (%fc-outcall M L ...) forms, by identity

(def %fc-fn-form?
  (fn (_ e) (and %fc-fn? (pair? e) (eq? (first e) (lit fn)) (pair? (rest e)))))

; The names of a parameter list, a rest parameter last.
(def %fc-flat
  (fn (self l) (match ((null? l) ()) ((pair? l) (pair (first l) (self (rest l)))) (#t (list l)))))

; E with the names of M renamed and nothing else rewritten: a literal's body
; is rewritten when its own closure is compiled.
(def %fc-renamed
  (fn (_ e m)
    (def flags (list %fc-let? %fc-guard? %fc-fn? %fc-new? %fc-either?))
    (set! %fc-let? #f)
    (set! %fc-guard? #f)
    (set! %fc-fn? #f)
    (set! %fc-new? #f)
    (set! %fc-either? #f)
    (def r (%fc-unlet-list e m))
    (set! %fc-let? (first flags))
    (set! %fc-guard? (first (rest flags)))
    (set! %fc-fn? (first (rest (rest flags))))
    (set! %fc-new? (first (rest (rest (rest flags)))))
    (set! %fc-either? (first (rest (rest (rest (rest flags))))))
    r))

; The defs of BODY that bind in its own frame: a fn literal's body and a
; let's body are frames of their own, so their defs are not BODY's.
(def %fc-frame-defs
  (fn (_ body)
    (def acc (pair () ()))
    ((fn (walk e)
       (when (pair? e)
         (match
           ((eq? (first e) (lit lit)) ())
           ((and %fc-fn? (eq? (first e) (lit fn))) ())
           ((and %fc-let? (eq? (first e) (lit let))) ())
           (#t
             (do
               (when (and (eq? (first e) (lit def)) (pair? (rest e)) (symbol? (first (rest e)))
                          (not (%fc-memq (first (rest e)) (first acc))))
                 (%set-first! acc (pair (first (rest e)) (first acc))))
               ((fn (each l) (when (pair? l) (do (walk (first l)) (each (rest l))))) e))))))
     body)
    (first acc)))

; The names E reads that nothing in E binds, in the order they first
; appear.  A fn literal binds its parameters and the defs of its frame in
; its body; a let binds its names and its frame's defs in its body, and
; its values are read outside them.  Any other form binds nothing, so a
; name a form binds that is not one of these is counted as read.
(def %fc-free-names
  (fn (_ e)
    (def acc (pair () ()))
    (def walk ())
    (def each (fn (self l bound) (when (pair? l) (do (walk (first l) bound) (self (rest l) bound)))))
    (def body-of
      (fn (_ body names bound)
        (each body (%append names (%append (%fc-frame-defs body) bound)))))
    (set! walk
      (fn (_ x bound)
        (match
          ((symbol? x)
            (unless (or (%fc-memq x bound) (%fc-memq x (first acc)))
              (%set-first! acc (pair x (first acc)))))
          ((not (pair? x)) ())
          ((eq? (first x) (lit lit)) ())
          ((and %fc-fn? (eq? (first x) (lit fn)) (pair? (rest x)))
            (body-of (rest (rest x)) (%fc-flat (first (rest x))) bound))
          ((and %fc-let? (eq? (first x) (lit let)) (pair? (rest x))
                (List list? (first (rest x))) (List all? %fc-let-binding? (first (rest x))))
            (do
              (List map (fn (_ b) (walk (first (rest b)) bound)) (first (rest x)))
              (body-of (rest (rest x)) (List map first (first (rest x))) bound)))
          ((and %fc-let? (eq? (first x) (lit let)) (pair? (rest x)) (symbol? (first (rest x)))
                (pair? (rest (rest x))) (List list? (first (rest (rest x))))
                (List all? %fc-let-binding? (first (rest (rest x)))))
            (do
              (List map (fn (_ b) (walk (first (rest b)) bound)) (first (rest (rest x))))
              (body-of (rest (rest (rest x)))
                (pair (first (rest x)) (List map first (first (rest (rest x))))) bound)))
          (#t ((fn (self l) (if (pair? l) (do (walk (first l) bound) (self (rest l))) (walk l bound))) x)))))
    (walk e ())
    (List reverse (first acc))))

; The locals of F the literal R reads, in the order they appear: names of F
; that nothing in R binds.
(def %fc-held-locals
  (fn (_ r m)
    (def known (%append %fc-outer (List map rest m)))
    (def held
      (List filter (fn (_ s) (and (not (eq? s (lit _))) (%fc-memq s known)))
        (%fc-free-names r)))
    (when (List any? (fn (_ s) (%fc-memq s held)) (%fc-writes (rest (rest r))))
      (%fc-refuse "a fn literal that sets a local of the function"))
    held))

(def %fc-outline!
  (fn (_ c)
    (set! %fc-outlined (pair (pair (lit %fc-fn) c) %fc-outlined))
    c))

; The names of a parameter list before a rest parameter, and the rest
; parameter or nil.
(def %fc-proper (fn (self l) (if (pair? l) (pair (first l) (self (rest l))) ())))
(def %fc-tail (fn (self l) (if (pair? l) (self (rest l)) l)))

; M for the literal R, (fn (S P ...) B ...), over the locals HELD: called
; with their values, M answers W, (fn (W P ...) (G W L ... P ...)).  G is
; (fn (G' S L ... P ...) B' ...), made in F's environment and compiled
; after F, each (S X ...) of B being (G' S L ... X ...) in B' unless S is
; bound there: a self-call is G's own, and S as a value is W.  A literal
; whose parameters are not a list of names gets an M that answers it
; interpreted.
(def %fc-maker
  (fn (_ r held)
    (def ps (first (rest r)))
    (def s (if (pair? ps) (first ps) ()))
    (if (not (and (symbol? s) (List all? symbol? (%fc-flat ps))))
      (eval (list (lit fn) (pair (lit _) held) r) %fc-env)
      (do
        (def g (%fc-fresh "%fc-g"))
        (def w (%fc-fresh "%fc-w"))
        (def body (rest (rest r)))
        (def calls (if (eq? s (lit _)) #f (%fc-self-calls s g (pair s held) body #t)))
        (def gf
          (%fc-outline!
            (eval (pair (lit fn) (pair (pair g (pair s (%append held (rest ps)))) (if calls calls body))) %fc-env)))
        (def args (pair w (%append held (%fc-proper (rest ps)))))
        (def rest-name (%fc-tail (rest ps)))
        ; Every head is a value, so W reads no name but its own.
        (def call
          (if (null? rest-name)
            (pair (list (lit lit) gf) args)
            (list (list (lit lit) apply) (list (lit lit) gf)
                  (list (list (lit lit) %append) (pair (list (lit lit) list) args) rest-name))))
        (eval (list (lit fn) (pair (lit _) held) (list (lit fn) (pair w (rest ps)) call)) %fc-env)))))

; The literal R, renamed, in value position.
(def %fc-unfn
  (fn (_ r m)
    (def held (%fc-held-locals r m))
    (if (null? held)
      (list (lit lit) (%fc-outline! (eval r %fc-env)))
      ((fn (_ call) (set! %fc-captures (pair call %fc-captures)) call)
       (pair (lit %fc-outcall) (pair (list (lit lit) (%fc-maker r held)) held))))))

; BODY with each (S X ...) as (HEAD PREFIX ... X ...), or #f when S is
; bound in BODY, or, unless VALUE-OK, is anywhere but at the head of a call:
; as a value or a match arm's test.  A fn literal whose parameters bind S
; is left as it is.
(def %fc-self-calls
  (fn (_ s head prefix body value-ok)
    (def ok (pair #t ()))
    (def bad (fn (_ ) (%set-first! ok #f) ()))
    (def as-value (fn (_ e) (if value-ok e (bad))))
    (def walk ())
    (def each
      (fn (self l)
        (match ((pair? l) (pair (walk (first l)) (self (rest l)))) ((eq? l s) (as-value l)) (#t l))))
    (def name-ok (fn (_ n) (if (eq? n s) (bad) n)))
    (set! walk
      (fn (_ e)
        (def h (if (pair? e) (first e) ()))
        (match
          ((eq? e s) (as-value e))
          ((not (pair? e)) e)
          ((eq? h s) (pair head (%append prefix (each (rest e)))))
          ((eq? h (lit lit)) e)
          ((not (pair? (rest e))) (each e))
          ((eq? h (lit fn))
            (if (%fc-memq s (%fc-flat (first (rest e)))) e
              (pair h (pair (first (rest e)) (each (rest (rest e)))))))
          ((or (eq? h (lit def)) (eq? h (lit set!)))
            (pair h (pair (name-ok (first (rest e))) (each (rest (rest e))))))
          ((eq? h (lit let))
            (if (List list? (first (rest e)))
              (pair h (pair (List map (fn (_ b) (if (pair? b) (pair (name-ok (first b)) (each (rest b))) b))
                              (first (rest e)))
                            (each (rest (rest e)))))
              (bad)))
          ((eq? h (lit guard))
            (if (pair? (first (rest e)))
              (pair h (pair (pair (name-ok (first (first (rest e)))) (each (rest (first (rest e)))))
                            (each (rest (rest e)))))
              (bad)))
          ((eq? h (lit match))
            (pair h (List map (fn (_ arm) (if (and (pair? arm) (eq? (first arm) s)) (pair (as-value s) (each (rest arm))) (each arm))) (rest e))))
          (#t (each e)))))
    (def out (each body))
    (if (first ok) out #f)))

; ((fn ...) A ...), the literal called where it is written.
(def %fc-unfn-call
  (fn (_ e m)
    (def r (%fc-renamed (first e) m))
    (def args (%fc-unlet-list (rest e) m))
    (def ps (first (rest r)))
    (def s (if (pair? ps) (first ps) ()))
    (def proper (and (symbol? s) (List all? symbol? (%fc-flat ps))))
    (def held (if proper (%fc-held-locals r m) ()))
    (def body (if proper (%fc-self-calls s s held (rest (rest r)) #f) #f))
    (if body
      (pair (lit %fc-outcall)
        (pair (list (lit lit) (%fc-outline! (eval (pair (lit fn) (pair (pair s (%append held (rest ps))) body)) %fc-env)))
          (%append held args)))
      (pair (%fc-unfn r m) args))))

; Each closure M makes holds the values its locals have when it is made: a
; local F defines after that, or defines again or sets, is refused.  SRC is
; walked as it runs, PS bound from the start.
(def %fc-check-captures
  (fn (_ src ps)
    (def known (pair ps ()))
    (def held (pair () ()))
    (def write!
      (fn (_ n)
        (when (%fc-memq n (first held))
          (%fc-refuse "a fn literal reads the local " (symbol->str n) ", which the function writes after it"))
        (%set-first! known (pair n (first known)))))
    ((fn (walk e)
       (def each (fn (self l) (when (pair? l) (do (walk (first l)) (self (rest l))))))
       (when (pair? e)
         (match
           ((eq? (first e) (lit lit)) ())
           ((List any? (fn (_ c) (obj-same? c e)) %fc-captures)
             (List map
               (fn (_ n)
                 (unless (%fc-memq n (first known))
                   (%fc-refuse "a fn literal reads the local " (symbol->str n) ", which the function defines after it"))
                 (%set-first! held (pair n (first held))))
               (rest (rest e))))
           ((and (or (eq? (first e) (lit def)) (eq? (first e) (lit set!)))
                 (pair? (rest e)) (symbol? (first (rest e))))
             (do (each (rest (rest e))) (write! (first (rest e)))))
           (#t (each e)))))
     src)))

; Is E a call (H X ...) whose first operand X is a let local the pass
; renames, and whose head may be a value that takes X as a name: a local, a
; form computing the head, or a free name bound to a class?  Interpreted,
; such a value is sent the name X and a closure its value, so both are kept:
; (H (%fc-either (lit X) RENAMED) ...), the name quoted so that nothing
; renames it.  A call in a fn literal being renamed is left as it is: the
; literal is outlined and evaluated, and the marker is not a form.
(def %fc-either-call?
  (fn (_ e m)
    (def h (first e))
    (and %fc-either? (pair? (rest e)) (symbol? (first (rest e)))
         (not (null? (%fc-assq (first (rest e)) m)))
         (or (and (pair? h) (not (eq? (first h) (lit lit))))
             (and (symbol? h)
                  (or (not (null? (%fc-assq h m))) (%fc-memq h %fc-outer)
                      ((fn (_ cell) (and (not (null? cell)) (class? (rest cell))))
                       (Env cell %fc-env h))))))))

; The name a call's first operand gives a value that takes it as a name: X
; of (%fc-either (lit X) RENAMED), else the operand itself.
(def %fc-either-name
  (fn (_ x)
    (if (and (pair? x) (eq? (first x) (lit %fc-either))) (first (rest (first (rest x)))) x)))

(def %fc-either-form?
  (fn (_ x) (and (pair? x) (eq? (first x) (lit %fc-either)))))

(set! %fc-unlet
  (fn (_ e m)
    (match
      ((symbol? e) (%fc-rename e m))
      ((not (pair? e)) e)
      ((eq? (first e) (lit lit)) e)
      ((%fc-let-form? e) (%fc-unlet-let e m))
      ((%fc-guard-form? e) (%fc-unguard e m))
      ((%fc-new-form? e) (%fc-unnew e m))
      ((%fc-fn-form? e) (%fc-unfn (%fc-renamed e m) m))
      ((%fc-fn-form? (first e)) (%fc-unfn-call e m))
      ((%fc-either-call? e m)
        (pair (%fc-unlet (first e) m)
              (pair (list (lit %fc-either) (list (lit lit) (first (rest e))) (%fc-rename (first (rest e)) m))
                    (%fc-unlet-list (rest (rest e)) m))))
      (#t (%fc-unlet-list e m)))))

; F as a function world expression and its fvars: (form . fvars).
(def %fc-rewrite
  (fn (_ f)
    ; The parameters as F wrote them, and as a list: a rest parameter, the
    ; name a dotted list ends in, is the last of PS.
    (def given (Fn params f))
    (def ps (%fc-flat given))
    ; A self parameter there must be: (fn args ...) has none to name.
    (unless (and (pair? given) (List all? symbol? ps))
      (%fc-refuse "the parameters are not a list of names"))
    (set! %fc-target f)
    (set! %fc-env (Fn env f))
    (set! %fc-self (first ps))
    (set! %fc-count 0)
    (set! %fc-door-mode ())
    (set! %fc-taken (%append ps (%fc-mentions (Fn body f))))
    (set! %fc-outlined ())
    (set! %fc-outer (%append ps (%fc-defs (Fn body f))))
    (set! %fc-let? (%fc-core-here? (lit let) let ps (Fn body f)))
    (set! %fc-guard? (%fc-core-here? (lit guard) guard ps (Fn body f)))
    (set! %fc-fn? (%fc-core-here? (lit fn) fn ps (Fn body f)))
    (set! %fc-either? #t)
    (set! %fc-new? (%fc-core-here? (lit new) new ps (Fn body f)))
    (set! %fc-captures ())
    (def src (%fc-unlet-list (Fn body f) ()))
    (set! %fc-let? #f)
    (set! %fc-guard? #f)
    (set! %fc-fn? #f)
    (set! %fc-either? #f)
    (set! %fc-new? #f)
    (%fc-check-captures src ps)
    (set! %fc-captures ())
    (set! %fc-names (%append (rest ps) (%fc-defs src)))
    (set! %fc-fvars (list (pair (lit %self) f)))
    (set! %fc-lits (%fc-literals (Fn body f)))
    (set! %fc-cells ())
    (def body (%fc-body src))
    (def made
      (pair (list (lit fn) (pair (lit %fc-self) (rest given)) body) %fc-fvars))
    (set! %fc-target ())
    (set! %fc-env ())
    made))

; --- The fvars' values, from their names ----------------------------------------
; What the names say, read back: the values of NAMES for the closure F, in
; order, or #f when one of them says nothing or what it says is not there
; (a free name no longer bound, a class with no such method).  F is read and
; not rewritten.
(def %fc-digits
  (fn (_ s)
    (def n (str-byte-len s))
    ((fn (self i acc)
       (if (int= i n) acc
         (let ((d (int- (char->int (str-byte-ref s i)) 48)))
           (if (if (int< d 0) #t (int< 9 d)) () (self (int+ i 1) (int+ (int* acc 10) d))))))
     0 0)))

(def %fc-fvar-values
  (fn (_ f names)
    (def env (Fn env f))
    ; the body's literals by name, made at the first %l: asked for
    (def lits (pair () #f))
    (def literal
      (fn (_ name)
        (unless (rest lits)
          (%set-first! lits
            ((fn (self l k acc)
               (if (null? l) acc
                 (self (rest l) (int+ k 1) (pair (pair (%fc-name "%l:" (%number->str k)) (first l)) acc))))
             (%fc-literals (Fn body f)) 0 ()))
          (%set-rest! lits #t))
        (def e (%fc-assq name (first lits)))
        (if (null? e) () (list (rest e)))))
    ; (VALUE), or () when NAME's value is not to be had
    (def one
      (fn (_ name)
        (def s (symbol->str name))
        ; the letter of a %L:REST name, as its code, or 0
        (def letter
          (if (int< (str-byte-len s) 3) 0
            (if (int= (char->int (str-byte-ref s 2)) 58) (char->int (str-byte-ref s 1)) 0)))
        (def tail (fn (_ ) (str-byte-sub s 3 (int- (str-byte-len s) 3))))
        (match
          ((eq? name (lit %self)) (list f))
          ((eq? name %fc-k-true) (list #t))
          ((eq? name %fc-x-pair) (list pair))
          ((eq? name %fc-x-guard) (list %fc-guard-door))
          ((eq? name %fc-x-new-from) (list new-from))
          ((int= letter 99)
            (let ((cell (Env cell env (str->sym (tail)))))
              (if (null? cell) () (list cell))))
          ((int= letter 108) (literal name))
          ((int= letter 113) (list (str->sym (tail))))
          ((int= letter 116)
            (let ((n (%fc-digits (first (Str split ":" (tail))))))
              (if (null? n) () (list (%fc-template n)))))
          ((int= letter 121)
            (let ((e (%fc-assq (str->sym (tail)) %fc-type-names)))
              (if (null? e) () (list (rest e)))))
          ((int= letter 109)
            (let ((parts (Str split ":" (tail))))
              (if (if (null? (rest parts)) #t (not (null? (rest (rest parts))))) ()
                (let ((cell (Env cell env (str->sym (first parts)))))
                  (def m
                    (if (null? cell) ()
                      (if (class? (rest cell)) (method-of (rest cell) (str->sym (first (rest parts)))) ())))
                  (if (null? m) () (list m))))))
          (#t ()))))
    ((fn (self ns acc)
       (if (null? ns) (List reverse acc)
         (let ((v (one (first ns))))
           (if (null? v) #f (self (rest ns) (pair (first v) acc))))))
     names ())))

; --- An apply of a compiled function -------------------------------------------
; A call hands a function its argument expressions and an apply hands it
; values.  A closure is told which by the engine, which binds values as they
; are; a compiled function is a primitive, and the engine calls a primitive
; one way.  So the engine's apply routine is stood in for, in the base's slot
; (Base slot!): the routine below sets the function world's word (asm-fn-values)
; and calls the function when what is applied is one of these, and calls the
; routine it replaced for anything else.
;
; One of these is known by its state word, which holds the address of
; asm-fn-values: no closure's state and no other primitive's is that object.
; The word after the one the function reads holds the address of the routine
; replaced, which is this process's and so is read, not compiled in.
;
; A compiled function that answers nil may have left a tail call in the
; base's tco-expr cell (asm-compile.x, %asm-emit-quoted-call!), as the
; evaluator's own trampoline expects of a primitive; an apply makes it, by
; the engine's trampoline routine, handed a run of one nil.  Its address,
; the cell's and the run's are units 4, 3 and 5 of asm-fn-values.
(def %fc-apply-expr
  (let ((head (list (lit %mem-ref) (lit call) %obj-meta-len))
        (unit (fn (_ i) (list (lit %mem-ref) (lit %values) (int+ %obj-meta-len i)))))
    (list (lit fn) (lit (self call))
      (list (lit if)
        (list (lit and) (lit call) head
          (list (lit =) (list (lit %mem-ref) head (int+ %obj-meta-len 1)) (lit %values)))
        (list (lit do)
          (list (lit %mem-set!) (lit %values) (int+ %obj-meta-len 1) 1)
          (list (lit or)
            (list (lit %call-routine) (list (lit %mem-ref) head %obj-meta-len) (lit call))
            (list (lit if) (list (lit =) (list (lit %mem-ref) (unit 3) %obj-meta-len) 0) 0
              (list (lit %call-routine) (unit 4)
                (list (lit +) (lit %values) (int* %word-size (int+ %obj-meta-len 5)))))))
        (list (lit %call-routine)
          (list (lit %mem-ref) (lit %values) (int+ %obj-meta-len 2))
          (lit (%run-args)))))))

; The routine, once this base's apply slot holds it; nil until then, and on an
; engine where a compiled function has no word to read.
(def %fc-apply ())
; The compile below runs library code, and with entries armed after a state
; image load (Compiled arm!) that code can make an entry's first call, whose
; compile arms the slot before this one has.  So the slot is read after the
; compile: armed in the meantime, it holds the routine already, and this
; call leaves it.
(def %fc-arm-apply!
  (fn (_)
    (when (if (null? %fc-apply) (not (null? asm-fn-values)) #f)
      (def routine
        (asm-compile-cached %fc-apply-expr (list (pair (lit %values) asm-fn-values)) (lit (run integer))))
      (when (null? %fc-apply)
        (ptr-set-word! (obj->ptr asm-fn-values) (%data-word-off 2)
          (Base slot (%base) (lit callable-apply)))
        (ptr-set-word! (obj->ptr asm-fn-values) (%data-word-off 4)
          (Base slot (%base) (lit eval-tco-trampoline)))
        (ptr-set-word! (obj->ptr asm-fn-values) (%data-word-off 3)
          (ptr->int (obj->ptr (Base cell (%base) (lit tco-expr)))))
        (Base slot! (%base) (lit callable-apply) routine)
        (Fn apply-values!
          (fn (_ f)
            (int= (ptr-ref-word (obj->ptr f) (%data-word-off 1)) (ptr->int (obj->ptr asm-fn-values)))))
        (set! %fc-apply routine)))))

; The engine's routine back in the slot.  The writer of a state image runs
; this in the child it images, after which nothing there is marked: every
; entry is interpreted again (x/tool/compiled), and the first compile after
; the image is loaded arms the slot of the base that loaded it.  The image
; carries units 3 and 4 as 0, so a tail call is made where it stands until
; then, and no template holds a value.
(def %fc-disarm-apply!
  (fn (_)
    (unless (null? %fc-apply)
      (Base slot! (%base) (lit callable-apply)
        (ptr-ref-word (obj->ptr asm-fn-values) (%data-word-off 2)))
      (ptr-set-word! (obj->ptr asm-fn-values) (%data-word-off 3) 0)
      (ptr-set-word! (obj->ptr asm-fn-values) (%data-word-off 4) 0)
      (Fn apply-values! ())
      (set! %fc-apply ()))
    (%fc-empty-templates!)))
(image-transient! (fn (_) (%fc-disarm-apply!)))

; V, a compiled function, marked as one the apply routine hands values.
(def %fc-mark!
  (fn (_ v)
    (unless (null? %fc-apply)
      (ptr-set-word! (obj->ptr v) (%data-word-off 1) (ptr->int (obj->ptr asm-fn-values))))
    v))

; F compiled, its entry made by PLACE: Compiled's in-place-on-call, which
; compiles it again at its first call after a state image load, or its
; in-place, which compiles it as the image loads.  The closures outlined
; from F's body are called inside F's calls, and are placed as F is.
(def %fc-compile
  (fn (_ name f place)
    ; Anything but a closure raises before an entry is made: an entry
    ; installs a version into F's own words, which would overwrite a value
    ; that is not a function.
    (unless (eq? (Fn label f) (lit fn))
      (Err raise (lit type) "fn-compile: only a closure made by fn compiles" f))
    ; Rewritten once, now: the closure's parts are read while F is still
    ; the closure.  A refusal is kept as the entry's reason.
    (def made
      (guard (e (pair #f (io-display-to-str e)))
        (pair #t (%fc-rewrite f))))
    ; Taken before the closures guard outlined are compiled: each of those
    ; is a rewrite of its own, and starts the list again.
    (def outlined (if (first made) %fc-outlined ()))
    (set! %fc-outlined ())
    (set! %fc-compiled (pair f %fc-compiled))
    ; What the first compile found, for the compiles after it: after every
    ; state image load an entry compiles again, where PLACE says.
    (def kept (pair () ()))
    (def entry
      (place name f
        (fn (_)
          (if (first made)
            (do (%fc-arm-apply!)
                (%fc-mark! (asm-compile-kept kept (first (rest made)) (rest (rest made)) (lit function))))
            (Err raise (lit value) (rest made) ())))))
    (List map (fn (_ o) (%fc-compile (first o) (rest o) place)) outlined)
    entry))

(def %fc-on-call (fn (_ name f compile) (Compiled in-place-on-call name f compile)))
(def %fc-on-load (fn (_ name f compile) (Compiled in-place name f compile)))

(def compile-fn! (fn (_ name f) (%fc-compile name f %fc-on-call)))

(doc compile-fn!
  (param name SYMBOL "What the list of compiled functions calls it")
  (param f ANY "A closure made by fn")
  (returns Compiled "The entry: (entry state) is compiled, or failed with (entry reason)")
  (sample "((compile-fn! 'fib fib) state)" "compiled, and every holder of fib now calls the compiled version")
  "Compile the closure F where it stands: every holder of F calls the compiled version from here on, and the interpreted version stays on the Compiled list as the reference. Integer doors, obj-ref, obj-set!, first, rest, pair, eq?, null?, pair?, symbol?, not, if, when, unless, match, do, and, or, def, set! and let compile in place, and a named let as the fn literal it stands for, ((fn (name ...) body ...) init ...); a (guard (name handler) body) is outlined into two closures, run by the engine's guard and compiled in turn. A fn literal is outlined and handed the locals of F it reads as values: one called where it is written, ((fn (self ...) ...) arg ...), with self only at the head of a call, becomes a closure taking those locals as parameters, compiled in turn; one that reads no local is made once and compiled in turn; any other answers a closure holding the values whose one call is of its body compiled in turn, so its self-calls stay compiled; one whose locals F writes after it, or whose body sets one, is refused. A call of any other closure, of a C primitive the engine's ISA manifest does not label spine, by name or fetched where it is called as ((prim-ref (lit group) (lit name)) ...), or of display, error, symbol->str or bytes->str passes it values, as does (eval form env), though an eval without an environment is refused, and a send (C sel ...) to a class's public static method calls the method method-of resolves when F is compiled, and one to its own public static field calls the class to read or write it; a send (l sel ...) to a local, sel a name bound nowhere when F is compiled, calls the local's value with the selector, and the value dispatches as it does interpreted; where the first operand of a call of a local is a bound name, (l x ...), what l holds each time the call runs decides, a closure or a primitive being called with x's value and any other value being sent the name x. A call whose head is a form, ((h ...) arg ...), is a call of a local bound to the form's value, decided the same way. Where that first operand is a let local, the name sent is the one the function wrote, and a send to a class whose selector is a let local names its method the same way. A (new C init ...), C a name bound to a class when F is compiled, is split into positional values and the name/value tail with C's fields then, and calls new-from with the values evaluated in the order of C's fields, as new evaluates them; one whose operands C does not take is refused. A rest parameter, (fn (self a . more) ...), is bound to the list of the arguments after a's, and such a function's self-call is a call and not a jump. Applied, by apply or by the engine as a type's handler is, the compiled F takes the values it is handed as a closure does: the first compile puts a routine in this base's callable-apply slot (Base slot!) that tells it so, and a state image is written with the engine's routine back in the slot. A body with a form the rewrite cannot carry leaves F interpreted, with the reason on the entry; anything but a closure raises a type error and makes no entry.")

; The library's own hot loops, compiled wherever the compiler loads: the
; tower dialects import this module at boot, and a program on helium that
; imports it gets them too.  Hash fnv-1a's byte loop (x/type/hash, loaded in
; every context) is the inner loop of every Dict op on a string or symbol
; key.  On an engine with no JIT the entry fails and the loop stays as
; written.
(compile-fn! (lit fnv-1a) (eval (lit %fnv-go) (module x/type/hash)))

; A closure module M defines at its top level has M's frame as its
; environment; a name M imports holds a closure of another module's frame,
; and a closure made inside a call has a frame of that call.  So the frame
; says which closures are M's own.  One compiled already is no closure
; now, and one refused is on %fc-compiled: neither is compiled again.
(def compile-module!
  (fn (_ name)
    (def env (Module env name))
    (if (or (null? env) (obj-same? env (Env root))) ()
      (List fold
        (fn (_ acc sym)
          (def v (eval sym env))
          (if (and (eq? (Fn label v) (lit fn)) (obj-same? (Fn env v) env)
                   (not (List any? (fn (_ c) (obj-same? c v)) %fc-compiled)))
            ; Each compile's rewrite is garbage once it is done: collected
            ; here, it is not held while the next closure compiles.
            (do (def made (compile-fn! sym v))
                (Heap collect)
                (pair made acc))
            acc))
        () (Env names env)))))

(doc compile-module!
  (param name SYMBOL "A loaded module's name, such as 'chess/board")
  (returns LIST "A Compiled entry for each closure compiled or refused")
  (sample "(compile-module! 'chess/board)" "each closure chess/board defines, compiled where it stands")
  "Compile, by compile-fn!, each closure the scoped module NAME defines at its top level: those whose environment is the module's own frame, not those it imports. A module that is not loaded, or was loaded by include into the root, answers ().")

; A library module that is worth compiling wherever it is loaded says so
; with (def image-compiled #t) at its top level: the name in its own frame,
; not one it reaches through the root.
(def %fc-marked?
  (fn (_ name)
    (def env (Module env name))
    (and (not (null? env)) (not (obj-same? env (Env root)))
         (List includes? (lit image-compiled) (Env names env)))))

; The root's hot closures, which no module mark reaches: the boot files
; that define them load into the root.  The compiler calls each of them
; itself, so each compiles as a state image loads and not at its first
; call, which could come from inside a compile: a first call of %tab-find!
; is a lookup whose table the compile's own sends reorder under it, and after
; a first call of %rev-onto through List reverse the next new crashed.
(def %fc-root-hot (list (lit str=?) (lit %rev-onto) (lit %fold-go) (lit %tab-find!)))
(def %fc-compile-root-hot!
  (fn (_)
    (List fold
      (fn (_ acc name)
        (def v (eval name (Env root)))
        (if (and (eq? (Fn label v) (lit fn))
                 (not (List any? (fn (_ c) (obj-same? c v)) %fc-compiled)))
          (pair (%fc-compile name v %fc-on-load) acc)
          acc))
      () %fc-root-hot)))

; x collects only when asked, and a compile leaves hundreds of thousands
; of objects behind it: a module's compiles are collected before the next
; module's begin.
(def compile-root!
  (fn (_ dir)
    (def hot (%fc-compile-root-hot!))
    (List fold
      (fn (_ acc name)
        (if (or (Str8 starts? dir (%module-resolve name)) (%fc-marked? name))
          (do (def made (compile-module! name))
              (Heap collect)
              (%append made acc))
          acc))
      hot (List filter (fn (_ m) (Module loaded? m)) (Module names)))))

(doc compile-root!
  (param dir STRING "An import root, as import-path! was given it")
  (returns LIST "A Compiled entry for each closure compiled or refused")
  (sample "(compile-root! \"bundles/doc/lib\")" "the closures of every module the bundle's root holds, compiled")
  "Compile, by compile-module!, every loaded module whose file the import roots resolve under DIR: a bundle's own modules, when DIR is its root, the lib/ directory under it. Every other loaded module whose top level says (def image-compiled #t) is compiled too: a library the bundle imports and spends its time in, such as x/type/regex. So are the root's hot closures, which the boot files define in the root where no module mark reaches: str=?, %rev-onto, %fold-go and the class table's lookup %tab-find!. The compiler calls these itself, so after a state image loads they compile as it loads, not at their first call. A bundle whose bundle.xon says (image compiled) has this run on its root before its state image is written, so the image carries its closures compiled.")

(doc (provide x/tool/fn-compile compile-fn! compile-module! compile-root!)
  (sample "(import x/tool/fn-compile compile-fn!) (compile-fn! 'fib fib)" "fib compiled where it stands, its interpreted version kept on the Compiled list")
  "A program's closures compiled where they stand, through compile-asm's function world.")
