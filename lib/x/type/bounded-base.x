; type/bounded-base.x -- BoundedBase: a base for code that is not trusted.
;
; A fresh (Base make) is the engine's words alone, and those check nothing:
; (first 5) reads memory that is not a pair's, and (%base) hands over the
; base itself.  A bounded base is a fresh base whose every word has been
; written over, in the environment tree itself, by a word made here.  A
; word a script gets checks what it is given, then calls the engine's own;
; a word a script does not get raises.  The engine's words are then
; reachable from no name in the base.
;
; A script gets: pair first rest eq? same? + - * / % & | ^ ~ << >> < =
; apply bytes->str symbol->str error lit def set! fn match guard %seq, and
; eval of one form.  Every other word of the base raises "NAME: not a
; bounded base's word": %base, op, wrap, unwrap, atomic, call/cc, the second
; argument of eval, and the image, signal and allocation words.
;
; A word made here runs on the script's evaluator, in this module's
; environment.  Its message is made when the base is, and it raises with
; the base's own error, so a script's guard catches it and so does the
; caller's.
;
; Calls: every value can be called, and the call runs a method of its
; class.  A method call a script makes raises "bounded base: only a
; function can be called" (see "a call of a value that is not a function"
; below); one a word of the caller's makes goes on.  So a bounded base needs
; the assembler lane.
;
; Compiled words: a word of the caller's may be compiled, or call what is, and
; needs the caller's apply routine, so each eval lends the base that too.
;
; Types: a word of the caller's that makes a value looks its type up in the
; base's list of types, so each eval lends the base the caller's.
;
; Steps: every function a script makes counts one step a call, and a
; script has no other way to repeat.  (bb steps! N) allows N; past them a
; call raises "bounded base: out of steps".
;
; Left to the caller: what a script allocates is freed by the caller's
; (Heap collect); and a script that calls itself some thousands deep
; without a tail call ends the process, as any x program does, so the
; steps allowed are also how deep a script can go.
;
; The environment tree is the engine's own structure: a node is
; (ENTRY LEFT . RIGHT), an entry (NAME . VALUE), and its nodes answer #f to
; pair?, so it is walked with first, rest and null?.  A base's names are
; its own atoms, compared here by spelling.

(module x/type/bounded-base)
(import x/type/class)
(import x/type/base)
(import x/core/doors int+ int- int* int< int= int->ptr obj->ptr ptr->int ptr-ref-word str-append type-of)

(def %bb-int (type-of 0))
(def %bb-pair (type-of (pair 0 0)))
(def %bb-symbol (type-of (lit a)))
(def %bb-bits (int* 8 %word-size))
; A check here is one match over type-of and eq?, which cost no objects
; in a bounded base, where a call of a function does: a word runs at
; every step.  (type-of ()) is nil.
(def %bb-int? (fn (_ v) (eq? (type-of v) %bb-int)))
(def %bb-int2? (fn (_ x y) (match ((eq? (type-of x) %bb-int) (eq? (type-of y) %bb-int)) (#t #f))))
(def %bb-pair? (fn (_ v) (eq? (type-of v) %bb-pair)))
(def %bb-symbol? (fn (_ v) (eq? (type-of v) %bb-symbol)))
(def %bb-proper? (fn (self l) (match ((null? l) #t) ((eq? (type-of l) %bb-pair) (self (rest l))) (#t #f))))
(def %bb-two? (fn (_ a) (match ((eq? (type-of a) %bb-pair) (match ((eq? (type-of (rest a)) %bb-pair) (null? (rest (rest a)))) (#t #f))) (#t #f))))
; L a list of clauses, each a list of two.
(def %bb-clauses?
  (fn (self l)
    (match ((null? l) #t)
           ((eq? (type-of l) %bb-pair)
             (match ((eq? (type-of (first l)) %bb-pair)
                      (match ((eq? (type-of (rest (first l))) %bb-pair)
                               (match ((null? (rest (rest (first l)))) (self (rest l))) (#t #f)))
                             (#t #f)))
                    (#t #f)))
           (#t #f))))
(def %bb-ints? (fn (self l) (match ((null? l) #t) ((eq? (type-of (first l)) %bb-int) (self (rest l))) (#t #f))))
(def %bb-nonzeros? (fn (self l) (match ((null? l) #t) ((eq? (type-of (first l)) %bb-int) (match ((int= (first l) 0) #f) (#t (self (rest l))))) (#t #f))))
(def %bb-bytes?
  (fn (self l)
    (match ((null? l) #t)
           ((eq? (type-of l) %bb-pair)
             (match ((eq? (type-of (first l)) %bb-int) (match ((int< (first l) 0) #f) ((int< (first l) 256) (self (rest l))) (#t #f)))
                    (#t #f)))
           (#t #f))))
(def %bb-in? (fn (self v l) (match ((null? l) #f) ((eq? v (first l)) #t) (#t (self v (rest l))))))
(def %bb-named? (fn (self who l) (match ((null? l) #f) ((str=? who (first l)) #t) (#t (self who (rest l))))))
; P a list of names, or one ending in a name.
(def %bb-params?
  (fn (self p)
    (match ((null? p) #t)
           ((eq? (type-of p) %bb-symbol) #t)
           ((eq? (type-of p) %bb-pair) (match ((eq? (type-of (first p)) %bb-symbol) (self (rest p))) (#t #f)))
           (#t #f))))
(def %bb-fold (fn (self f acc l) (match ((null? l) acc) (#t (self f (f acc (first l)) (rest l))))))

; NAME's checked word over RAW, the base's own, or nil for a name a script
; does not get.  WHO is the name's spelling, RAISE the base's own error,
; TYPES the types a script may apply, TICK the step counter.
(def %bb-word
  (fn (_ who raw raise types tick)
    (def with (fn (_ what make) ((fn (_ m) (make (fn (_) (raise m)))) (str-append who (str-append ": " what)))))
    ; A word of one argument, or of two, which OK? passes.
    (def one
      (fn (_ what ok?)
        (with what
          (fn (_ no)
            (fn (_ . a)
              (match ((null? a) (no))
                     ((null? (rest a)) (match ((ok? (first a)) (raw (first a))) (#t (no))))
                     (#t (no))))))))
    (def two
      (fn (_ what ok?)
        (with what
          (fn (_ no)
            (fn (_ . a)
              (match ((null? a) (no))
                     ((null? (rest a)) (no))
                     ((null? (rest (rest a))) (match ((ok? (first a) (first (rest a))) (raw (first a) (first (rest a)))) (#t (no))))
                     (#t (no))))))))
    ; A word of integers: two go to F, more fold from the left through F,
    ; one goes to ALONE, or is refused when ALONE is nil.  NONZERO, when
    ; not nil, refuses a zero after the first.
    (def ints
      (fn (_ what f alone nonzero)
        (def rest? (match ((null? nonzero) %bb-ints?) (#t %bb-nonzeros?)))
        (with what
          (fn (_ no)
            (fn (_ . a)
              (match ((null? a) (no))
                     ((eq? (type-of (first a)) %bb-int)
                       (match ((null? (rest a)) (match ((null? alone) (no)) (#t (alone (first a)))))
                              ((null? (rest (rest a)))
                                (match ((eq? (type-of (first (rest a))) %bb-int)
                                         (match ((null? nonzero) (f (first a) (first (rest a))))
                                                ((int= (first (rest a)) 0) (no))
                                                (#t (f (first a) (first (rest a))))))
                                       (#t (no))))
                              ((rest? (rest a)) (%bb-fold f (first a) (rest a)))
                              (#t (no))))
                     (#t (no))))))))
    ; A form whose arguments OK? passes, handed to RAW as written.
    (def form (fn (_ what ok?) (with what (fn (_ no) (op args e (match ((ok? args) (tail-eval (pair raw args) e)) (#t (no))))))))
    (def one-form? (fn (_ a) (match ((eq? (type-of a) %bb-pair) (null? (rest a))) (#t #f))))
    (match
      ((%bb-named? who (list "pair" "eq?" "same?")) (two "takes two values" (fn (_ x y) #t)))
      ((%bb-named? who (list "first" "rest")) (one "takes a pair" %bb-pair?))
      ((%bb-named? who (list "+" "*" "&" "|" "^")) (ints "takes integers" raw (fn (_ x) x) ()))
      ((str=? who "-") (ints "takes integers" raw (fn (_ x) (int- 0 x)) ()))
      ((str=? who "~") (one "takes an integer" %bb-int?))
      ; The least integer over -1 is past the greatest: -1 is taken by hand.
      ((str=? who "/") (ints "takes integers, and no zero to divide by" (fn (_ x y) (match ((int= y -1) (int- 0 x)) (#t (raw x y)))) () #t))
      ((str=? who "%") (ints "takes integers, and no zero to divide by" (fn (_ x y) (match ((int= y -1) 0) (#t (raw x y)))) () #t))
      ((%bb-named? who (list "<<" ">>"))
        (two "takes an integer and a count of bits within a word"
          (fn (_ x n) (match ((%bb-int2? x n) (match ((int< n 0) #f) (#t (int< n %bb-bits)))) (#t #f)))))
      ((str=? who "<") (two "takes two integers" %bb-int2?))
      ((str=? who "=")
        (with "takes two values"
          (fn (_ no)
            (fn (_ . a)
              (match ((null? a) (no))
                     ((null? (rest a)) (no))
                     ((null? (rest (rest a)))
                       (match ((eq? (type-of (first a)) %bb-int)
                                (match ((eq? (type-of (first (rest a))) %bb-int) (raw (first a) (first (rest a)))) (#t #f)))
                              (#t (eq? (first a) (first (rest a))))))
                     (#t (no)))))))
      ((str=? who "apply")
        (two "takes a callable and a list" (fn (_ f l) (match ((null? f) #f) ((%bb-in? (type-of f) types) (%bb-proper? l)) (#t #f)))))
      ((str=? who "bytes->str") (one "takes a list of bytes" %bb-bytes?))
      ((str=? who "symbol->str") (one "takes a symbol" %bb-symbol?))
      ((str=? who "error") (with "takes one value" (fn (_ no) (fn (_ . a) (match ((null? a) (no)) ((null? (rest a)) (raise (first a))) (#t (no)))))))
      ((str=? who "lit") (with "takes one form" (fn (_ no) (op args e (match ((one-form? args) (first args)) (#t (no)))))))
      ((%bb-named? who (list "def" "set!"))
        (form "takes a name and a value" (fn (_ a) (match ((%bb-two? a) (eq? (type-of (first a)) %bb-symbol)) (#t #f)))))
      ; A function counts a step before its own forms.
      ((str=? who "fn")
        (with "takes a list of names, then forms"
          (fn (_ no)
            (op args e
              (match ((null? args) (no))
                     ((%bb-proper? args) (match ((%bb-params? (first args)) (tail-eval (pair raw (pair (first args) (pair (pair tick ()) (rest args)))) e)) (#t (no))))
                     (#t (no)))))))
      ((str=? who "match") (form "takes clauses, each a test and a form" %bb-clauses?))
      ((str=? who "guard")
        (form "takes (NAME HANDLER) and a form"
          (fn (_ a) (match ((%bb-two? a) (match ((%bb-two? (first a)) (eq? (type-of (first (first a))) %bb-symbol)) (#t #f))) (#t #f)))))
      ((str=? who "%seq") (form "takes forms" %bb-proper?))
      ((str=? who "eval") (with "takes one form" (fn (_ no) (op args e (match ((one-form? args) (tail-eval (eval (first args) e) e)) (#t (no)))))))
      (#t ()))))

; Every entry of the environment tree ENV written over with its word; the
; words made, added to KEPT.
(def %bb-arm!
  (fn (self env raise types tick kept)
    (match
      ((null? env) kept)
      ((match ((null? (first env)) #f) (#t (symbol? (first env))))
        ((fn (_ who)
           (match
             ((%bb-named? who (list "#t" "#f")) kept)
             ; The tree reaches an entry more than once.
             ((%bb-in? (rest env) kept) kept)
             (#t
               ((fn (_ word)
                  ((fn (_ w) (%set-rest! env w) (pair w kept))
                   (match
                     ((null? word) ((fn (_ m) (op args e (raise m))) (str-append who ": not a bounded base's word")))
                     (#t word))))
                (%bb-word who (rest env) raise types tick)))))
         (symbol->str (first env))))
      (#t (self (rest env) raise types tick (self (first env) raise types tick kept))))))

; The step counter over CELL, whose first is the steps left, or nil for
; no limit.
(def %bb-tick
  (fn (_ cell raise)
    (fn (_)
      (match
        ((null? (first cell)) ())
        ((int< (first cell) 1) (raise "bounded base: out of steps"))
        (#t (%set-first! cell (int- (first cell) 1)))))))

; --- a call of a value that is not a function ---------------------------------
;
; Every value can be called: the evaluator hands ("abc" length) to the call
; handler of the string's type, which the class system made, and that runs
; the class's method with the caller's reach; and a string the engine made
; has the engine's own handler, which reads the character at any index it
; is given.  So the base's callable-call slot, through which the evaluator
; makes every call, holds a routine made here, compiled for the assembler
; lane.  It does what the engine's routine does, but for a call of a value
; that is not a function, made in an environment of the script's: that it
; hands the engine as a call of a function that raises "bounded base: only a
; function can be called".  A word given with (bb bind) runs in the
; caller's environments, so its own method calls go on.
;
; The routine reads the engine's structures as engine/tools/contract lays
; them out: an object's type at word %obj-slot-type, a pair's first and
; rest at the words from %obj-meta-len, a type's call and eval handlers at
; the first of (first (first (rest (rest (rest TYPE))))) and of its rest,
; an environment as (BINDINGS . PARENT), and the base's environment and its
; root as the first and rest of (first (first (first BASE))) (base-paths.x).
;
; Its call list is (HEAD . REST), and it decides by HEAD.  The engine's own
; handlers are atoms of its static atom type: a function's, an operative's
; and a primitive's call handlers, and each type's eval handler, go on, and
; any other is a value's call.  A HEAD that is an object is called as it is,
; but REST may be the stack pair, of no type, that the evaluator makes for a
; value's call handler, (VALUE . ARGS); when the call handler of VALUE's
; type is HEAD, that too is a value's call.  A value's call walks the
; current environment to its root, and the base's own root makes it the
; script's.
;
; Both walks, over the handlers that go on and up the environments, are
; tail self-calls over an address, its low bits telling them from a call
; list's: 1 an environment, 2 a node of the list of handlers.  A call list
; is a word, and its own low bits are 0.
;
; The values the routine reads are its free variables, so the code is the
; same for every bounded base and compile-asm's byte cache holds it once.
(def %bb-call-form
  (fn (_)
    (def m %obj-meta-len)
    (def m1 (int+ %obj-meta-len 1))
    (def t %obj-slot-type)
    (def at (fn (_ x i) (list (lit %mem-ref) x i)))
    (def is (fn (_ a b) (list (lit =) a b)))
    (def again (fn (_ address tag) (list (lit self) (list (lit +) address tag))))
    (def go (list (lit %call-routine) (at (lit %bb-engine) m) (lit (%run-args))))
    (def no (list (lit %call-routine) (at (lit %bb-engine) m) (at (lit %bb-refusal) m)))
    (def head (at (lit p) m))
    (def tail (at (lit p) m1))
    (def handlers-of (fn (_ type) (at (at (at (at type m1) m1) m1) m)))
    (def value-type (at (at tail m) t))
    (def here (at (at (at (lit %bb-base) m) m) m))
    (def scripts (again (at here m) 1))
    (def env (list (lit -) (lit p) 1))
    (def node (list (lit -) (lit p) 2))
    (list (lit fn) (lit (self p))
      (list (lit match)
        (list (is (list (lit %) (lit p) 2) 1)
          (list (lit match)
            (list (is (at env m1) 0) (list (lit match) (list (is env (at here m1)) no) (list #t go)))
            (list #t (again (at env m1) 1))))
        (list (is (list (lit %) (lit p) 4) 2)
          (list (lit match)
            (list (is node 0) scripts)
            (list (is (at (at node m) m) (at (at (lit (%run-args)) 0) m)) go)
            (list #t (again (at node m1) 2))))
        (list (is head 0) go)
        (list (is (at head t) (at (lit %bb-atom) m)) (again (lit %bb-handlers) 2))
        (list (is tail 0) go)
        (list (is (at tail t) 0)
          (list (lit match)
            (list (is (at tail m) 0) go)
            (list (is value-type 0) go)
            (list (is (at value-type t) (at (lit %bb-pair) m))
              (list (lit match)
                (list (is (handlers-of value-type) 0) go)
                (list (is (at (handlers-of value-type) m) 0) go)
                (list (is (at (at (handlers-of value-type) m) m) head) scripts)
                (list #t go)))
            (list #t go)))
        (list #t go)))))

; BASE's callable-call slot given the routine, which raises with RAISE.
; FNS are a function, a primitive and an operative of the base's own.
; Answers what the routine reads, for the caller to keep.
(def %bb-guard-calls!
  (fn (_ base raise fns)
    (import x/tool/compile compile-asm)
    (def m1 (int+ %obj-meta-len 1))
    (def word (fn (_ a i) (match ((int= a 0) 0) (#t (ptr-ref-word (int->ptr a) (int* %word-size i))))))
    (def type-word (fn (_ a) (word a %obj-slot-type)))
    (def address (fn (_ o) (ptr->int (obj->ptr o))))
    (def handlers-of (fn (_ type) (word (word (word (word type m1) m1) m1) %obj-meta-len)))
    (def call-of (fn (_ type) (word (word (handlers-of type) %obj-meta-len) %obj-meta-len)))
    (def eval-of (fn (_ type) (word (word (word (handlers-of type) m1) %obj-meta-len) %obj-meta-len)))
    ; A type is a pair of the engine's static pair type; a function's type
    ; has the engine's own call handler, an atom of its static atom type.
    (def pair-type (type-word (type-word (address (pair 0 0)))))
    (def atom-type (type-word (call-of (type-word (address (fn (_) ()))))))
    ; The handlers that go on: the call handlers of the base's function
    ; types and of the caller's, and every eval handler of the engine's in
    ; either base's types.
    (def evals
      (fn (self l acc)
        (match ((null? l) acc)
               (#t ((fn (_ e)
                      (self (rest l) (match ((int= e 0) acc) ((int= (type-word e) atom-type) (pair e acc)) (#t acc))))
                    (eval-of (address (rest (first l)))))))))
    (def handlers
      (evals (first (base cell (lit type-alist)))
        (evals (first ((Base wrap (%base)) cell (lit type-alist)))
          (List map (fn (_ f) (call-of (type-word (address f))))
            (pair (fn (_) ()) (pair first (pair (op a e a) fns)))))))
    (def refusal (list (fn (_) (raise "bounded base: only a function can be called"))))
    ; The run the engine's routine is handed for a refusal: one word, the
    ; refusal's call list, which is the first of HOLDER.
    (def holder (pair refusal ()))
    (def values
      (list (pair (lit %bb-engine) (Base slot base (lit callable-call)))
            (pair (lit %bb-refusal) (int+ (address holder) (int* %obj-meta-len %word-size)))
            (pair (lit %bb-atom) atom-type)
            (pair (lit %bb-pair) pair-type)
            (pair (lit %bb-handlers) handlers)
            (pair (lit %bb-base) (Base raw-of base))))
    (def routine (compile-asm (%bb-call-form) values (lit (run integer))))
    (Base slot! base (lit callable-call) routine)
    (list routine holder values)))

; The caller's types, known in BASE: the rest of TAIL, the last of BASE's
; own type entries, is the caller's list as it is now.  A word making a
; value of a type the caller defined runs on the script's evaluator, which
; looks the type up in BASE's list.
(def %bb-lend-types!
  (fn (_ tail)
    (%set-rest! tail (first ((Base wrap (%base)) cell (lit type-alist))))))

; The last node of a list the engine made.
(def %bb-last (fn (self l) (match ((null? (rest l)) l) (#t (self (rest l))))))

(def-class BoundedBase ()
  (doc "A base for code that is not trusted: a fresh base whose every word
        checks what it is given, or refuses."
    (note "A script gets `pair first rest eq? same?`
           `+ - * / % & | ^ ~ << >> < =`
           `apply bytes->str symbol->str error lit`
           `def set! fn match guard %seq`, and `eval` of one form. Every other
           word of the base raises \"NAME: not a bounded base's word\".")
    (note "A word given something it does not take raises a string, \"NAME:
           takes ...\", which a script's guard catches and the caller's does.")
    (note "A script reaches the caller only through what `(bb bind)` gives it.
           A value it is given or makes is not a function, and calling one, as
           `(\"abc\" length)` calls the string's method, raises \"bounded base:
           only a function can be called\".")
    (note "The base's callable-call slot holds a routine compiled for the
           assembler lane, so a bounded base needs one: native/jit in
           tools/contract/features.x.")
    (example "(do (import x/type/bounded-base) ((BoundedBase make) eval (lit (+ 1 2))))" "3")
    (example "(do (import x/type/bounded-base) (guard (e e) ((BoundedBase make) eval (lit (\"abc\" length)))))" "\"bounded base: only a function can be called\"")
    (example "(do (import x/type/bounded-base) (guard (e e) ((BoundedBase make) eval (lit (first 5)))))" "\"first: takes a pair\""))
  (doc base "The Base the script runs in."
    (example "(do (import x/type/bounded-base) (Base base? ((BoundedBase make) base)))" "#t"))
  (doc left "A cell whose first is the steps left, or nil for no limit."
    (example "(do (import x/type/bounded-base) (def bb (BoundedBase make)) (bb steps! 7) (first (bb left)))" "7"))
  (doc kept "A cell whose first is every word and bound value the base holds,
             kept here so that a collect in the caller keeps them."
    (example "(do (import x/type/bounded-base) (null? (first ((BoundedBase make) kept))))" "#f"))
  (doc types "The last of the base's own type entries; each eval points its
              rest at the caller's, so a word of the caller's can make a value
              of a type the caller defined."
    (example "(do (import x/type/bounded-base) (null? ((BoundedBase make) types)))" "#f"))
  (method eval (self (param form ANY "The form to evaluate (quote it -- it is a
                                      value here)"))
    (doc "Evaluate FORM in the bounded base. What it raises reaches the
          caller's guard."
      (returns ANY "The form's value")
      (example "(do (import x/type/bounded-base) (def bb (BoundedBase make)) (bb eval (lit (def twice (fn (_ n) (* 2 n))))) (bb eval (lit (twice 21))))" "42")
      (example "(do (import x/type/bounded-base) (def bb (BoundedBase make)) (bb bind (lit make) (fn (_) (Vector make 2 0))) (bb eval (lit (make))))" "#(0 0)"))
    (%bb-lend-types! (self types))
    (Base lend-apply! (self base))
    ((self base) eval form))
  (method bind (self (param name SYMBOL "The name to define")
                     (param val ANY "The value to bind"))
    (doc "Define NAME as VAL in the bounded base: how a script is given a word
          of the caller's. A function given this way runs with the caller's
          reach, and checks what a script hands it."
      (returns ANY "val")
      (example "(do (import x/type/bounded-base) (def bb (BoundedBase make)) (bb bind (lit limit) 10) (bb eval (lit (* limit 2))))" "20"))
    (%set-first! (self kept) (pair val (first (self kept))))
    ((self base) bind name val))
  (method steps! (self (param n ANY "The steps to allow from here, or nil for
                                     no limit"))
    (doc "Allow N more steps, a step being one call of a function a script
          made; past them a call raises \"bounded base: out of steps\". Nil
          lifts the limit."
      (returns ANY "n")
      (example "(do (import x/type/bounded-base) (def bb (BoundedBase make)) (bb steps! 100) (guard (e e) (bb eval (lit ((fn (again) (again)))))))" "\"bounded base: out of steps\""))
    (%set-first! (self left) n)
    n)
  (method steps (self)
    (doc "The steps left, or nil for no limit."
      (returns ANY "The count, or nil")
      (example "(do (import x/type/bounded-base) (def bb (BoundedBase make)) (bb steps! 5) (bb eval (lit ((fn (_) 1)))) (bb steps))" "4"))
    (first (self left)))
  (static
    (method make (self)
      (doc "A fresh bounded base, with no limit on steps."
        (returns OBJECT "A BoundedBase instance")
        (example "(do (import x/type/bounded-base) (guard (e e) ((BoundedBase make) eval (lit (%base)))))" "\"%base: not a bounded base's word\""))
      (def base (Base make))
      (def raise (base eval (lit error)))
      (def fns (list (base eval (lit (fn (s) s))) (base eval (lit first)) (base eval (lit (op a e a)))))
      (def types (List map type-of fns))
      (def left (pair () ()))
      (def tick (%bb-tick left raise))
      (def kept (pair (%bb-arm! (base cell (lit env)) raise types tick (list tick)) ()))
      (%set-first! kept (pair (%bb-guard-calls! base raise fns) (first kept)))
      (new BoundedBase base base left left kept kept types (%bb-last (first (base cell (lit type-alist))))))))

(doc (provide x/type/bounded-base BoundedBase)
  (note "`(BoundedBase make)` answers a base whose words check what they are
         given; `(bb eval FORM)` runs a form in it, `(bb bind NAME VALUE)`
         gives it a word of the caller's, `(bb steps! N)` limits how long it
         runs.")
  (example "(do (import x/type/bounded-base) ((BoundedBase make) eval (lit (+ 1 2))))" "3")
  "BoundedBase: a base for code that is not trusted, every word of it checked
   or refused.")
