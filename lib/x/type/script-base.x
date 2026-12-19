; type/script-base.x -- ScriptBase: a base for code that is not trusted.
;
; A fresh (Base make) is the engine's words alone, and those check nothing:
; (first 5) reads memory that is not a pair's, and (%base) hands over the
; base itself.  A script base is a fresh base whose every word has been
; written over, in the environment tree itself, by a word made here.  A
; word a script gets checks what it is given, then calls the engine's own;
; a word a script does not get raises.  The engine's words are then
; reachable from no name in the base.
;
; A script gets: pair first rest eq? same? + - * / % & | ^ ~ << >> < =
; apply bytes->str symbol->str error lit def set! fn match guard %seq, and
; eval of one form.  Every other word of the base raises "NAME: not a
; script's word": %base, op, wrap, unwrap, atomic, call/cc, the second
; argument of eval, and the image, signal and allocation words.
;
; A word made here runs on the script's evaluator, in this module's
; environment.  Its message is made when the base is, and it raises with
; the base's own error, so a script's guard catches it and so does the
; caller's.
;
; Steps: every function a script makes counts one step a call, and a
; script has no other way to repeat.  (sb steps! N) allows N; past them a
; call raises "script: out of steps".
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

(module x/type/script-base)
(import x/type/class)
(import x/type/base)
(import x/core/doors int- int* int< int= str-append type-of)

(def %sb-int (type-of 0))
(def %sb-pair (type-of (pair 0 0)))
(def %sb-symbol (type-of (lit a)))
(def %sb-bits (int* 8 %word-size))
; A check here is one match over type-of and eq?, which cost no objects
; in a script's base, where a call of a function does: a word runs at
; every step.  (type-of ()) is nil.
(def %sb-int? (fn (_ v) (eq? (type-of v) %sb-int)))
(def %sb-int2? (fn (_ x y) (match ((eq? (type-of x) %sb-int) (eq? (type-of y) %sb-int)) (#t #f))))
(def %sb-pair? (fn (_ v) (eq? (type-of v) %sb-pair)))
(def %sb-symbol? (fn (_ v) (eq? (type-of v) %sb-symbol)))
(def %sb-proper? (fn (self l) (match ((null? l) #t) ((eq? (type-of l) %sb-pair) (self (rest l))) (#t #f))))
(def %sb-two? (fn (_ a) (match ((eq? (type-of a) %sb-pair) (match ((eq? (type-of (rest a)) %sb-pair) (null? (rest (rest a)))) (#t #f))) (#t #f))))
; L a list of clauses, each a list of two.
(def %sb-clauses?
  (fn (self l)
    (match ((null? l) #t)
           ((eq? (type-of l) %sb-pair)
             (match ((eq? (type-of (first l)) %sb-pair)
                      (match ((eq? (type-of (rest (first l))) %sb-pair)
                               (match ((null? (rest (rest (first l)))) (self (rest l))) (#t #f)))
                             (#t #f)))
                    (#t #f)))
           (#t #f))))
(def %sb-ints? (fn (self l) (match ((null? l) #t) ((eq? (type-of (first l)) %sb-int) (self (rest l))) (#t #f))))
(def %sb-nonzeros? (fn (self l) (match ((null? l) #t) ((eq? (type-of (first l)) %sb-int) (match ((int= (first l) 0) #f) (#t (self (rest l))))) (#t #f))))
(def %sb-bytes?
  (fn (self l)
    (match ((null? l) #t)
           ((eq? (type-of l) %sb-pair)
             (match ((eq? (type-of (first l)) %sb-int) (match ((int< (first l) 0) #f) ((int< (first l) 256) (self (rest l))) (#t #f)))
                    (#t #f)))
           (#t #f))))
(def %sb-in? (fn (self v l) (match ((null? l) #f) ((eq? v (first l)) #t) (#t (self v (rest l))))))
(def %sb-named? (fn (self who l) (match ((null? l) #f) ((str=? who (first l)) #t) (#t (self who (rest l))))))
; P a list of names, or one ending in a name.
(def %sb-params?
  (fn (self p)
    (match ((null? p) #t)
           ((eq? (type-of p) %sb-symbol) #t)
           ((eq? (type-of p) %sb-pair) (match ((eq? (type-of (first p)) %sb-symbol) (self (rest p))) (#t #f)))
           (#t #f))))
(def %sb-fold (fn (self f acc l) (match ((null? l) acc) (#t (self f (f acc (first l)) (rest l))))))

; NAME's checked word over RAW, the base's own, or nil for a name a script
; does not get.  WHO is the name's spelling, RAISE the base's own error,
; TYPES the types a script may apply, TICK the step counter.
(def %sb-word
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
        (def rest? (match ((null? nonzero) %sb-ints?) (#t %sb-nonzeros?)))
        (with what
          (fn (_ no)
            (fn (_ . a)
              (match ((null? a) (no))
                     ((eq? (type-of (first a)) %sb-int)
                       (match ((null? (rest a)) (match ((null? alone) (no)) (#t (alone (first a)))))
                              ((null? (rest (rest a)))
                                (match ((eq? (type-of (first (rest a))) %sb-int)
                                         (match ((null? nonzero) (f (first a) (first (rest a))))
                                                ((int= (first (rest a)) 0) (no))
                                                (#t (f (first a) (first (rest a))))))
                                       (#t (no))))
                              ((rest? (rest a)) (%sb-fold f (first a) (rest a)))
                              (#t (no))))
                     (#t (no))))))))
    ; A form whose arguments OK? passes, handed to RAW as written.
    (def form (fn (_ what ok?) (with what (fn (_ no) (op args e (match ((ok? args) (tail-eval (pair raw args) e)) (#t (no))))))))
    (def one-form? (fn (_ a) (match ((eq? (type-of a) %sb-pair) (null? (rest a))) (#t #f))))
    (match
      ((%sb-named? who (list "pair" "eq?" "same?")) (two "takes two values" (fn (_ x y) #t)))
      ((%sb-named? who (list "first" "rest")) (one "takes a pair" %sb-pair?))
      ((%sb-named? who (list "+" "*" "&" "|" "^")) (ints "takes integers" raw (fn (_ x) x) ()))
      ((str=? who "-") (ints "takes integers" raw (fn (_ x) (int- 0 x)) ()))
      ((str=? who "~") (one "takes an integer" %sb-int?))
      ; The least integer over -1 is past the greatest: -1 is taken by hand.
      ((str=? who "/") (ints "takes integers, and no zero to divide by" (fn (_ x y) (match ((int= y -1) (int- 0 x)) (#t (raw x y)))) () #t))
      ((str=? who "%") (ints "takes integers, and no zero to divide by" (fn (_ x y) (match ((int= y -1) 0) (#t (raw x y)))) () #t))
      ((%sb-named? who (list "<<" ">>"))
        (two "takes an integer and a count of bits within a word"
          (fn (_ x n) (match ((%sb-int2? x n) (match ((int< n 0) #f) (#t (int< n %sb-bits)))) (#t #f)))))
      ((str=? who "<") (two "takes two integers" %sb-int2?))
      ((str=? who "=")
        (with "takes two values"
          (fn (_ no)
            (fn (_ . a)
              (match ((null? a) (no))
                     ((null? (rest a)) (no))
                     ((null? (rest (rest a)))
                       (match ((eq? (type-of (first a)) %sb-int)
                                (match ((eq? (type-of (first (rest a))) %sb-int) (raw (first a) (first (rest a)))) (#t #f)))
                              (#t (eq? (first a) (first (rest a))))))
                     (#t (no)))))))
      ((str=? who "apply")
        (two "takes a callable and a list" (fn (_ f l) (match ((null? f) #f) ((%sb-in? (type-of f) types) (%sb-proper? l)) (#t #f)))))
      ((str=? who "bytes->str") (one "takes a list of bytes" %sb-bytes?))
      ((str=? who "symbol->str") (one "takes a symbol" %sb-symbol?))
      ((str=? who "error") (with "takes one value" (fn (_ no) (fn (_ . a) (match ((null? a) (no)) ((null? (rest a)) (raise (first a))) (#t (no)))))))
      ((str=? who "lit") (with "takes one form" (fn (_ no) (op args e (match ((one-form? args) (first args)) (#t (no)))))))
      ((%sb-named? who (list "def" "set!"))
        (form "takes a name and a value" (fn (_ a) (match ((%sb-two? a) (eq? (type-of (first a)) %sb-symbol)) (#t #f)))))
      ; A function counts a step before its own forms.
      ((str=? who "fn")
        (with "takes a list of names, then forms"
          (fn (_ no)
            (op args e
              (match ((null? args) (no))
                     ((%sb-proper? args) (match ((%sb-params? (first args)) (tail-eval (pair raw (pair (first args) (pair (pair tick ()) (rest args)))) e)) (#t (no))))
                     (#t (no)))))))
      ((str=? who "match") (form "takes clauses, each a test and a form" %sb-clauses?))
      ((str=? who "guard")
        (form "takes (NAME HANDLER) and a form"
          (fn (_ a) (match ((%sb-two? a) (match ((%sb-two? (first a)) (eq? (type-of (first (first a))) %sb-symbol)) (#t #f))) (#t #f)))))
      ((str=? who "%seq") (form "takes forms" %sb-proper?))
      ((str=? who "eval") (with "takes one form" (fn (_ no) (op args e (match ((one-form? args) (tail-eval (eval (first args) e) e)) (#t (no)))))))
      (#t ()))))

; Every entry of the environment tree ENV written over with its word; the
; words made, added to KEPT.
(def %sb-arm!
  (fn (self env raise types tick kept)
    (match
      ((null? env) kept)
      ((match ((null? (first env)) #f) (#t (symbol? (first env))))
        ((fn (_ who)
           (match
             ((%sb-named? who (list "#t" "#f")) kept)
             ; The tree reaches an entry more than once.
             ((%sb-in? (rest env) kept) kept)
             (#t
               ((fn (_ word)
                  ((fn (_ w) (%set-rest! env w) (pair w kept))
                   (match
                     ((null? word) ((fn (_ m) (op args e (raise m))) (str-append who ": not a script's word")))
                     (#t word))))
                (%sb-word who (rest env) raise types tick)))))
         (symbol->str (first env))))
      (#t (self (rest env) raise types tick (self (first env) raise types tick kept))))))

; The step counter over CELL, whose first is the steps left, or nil for
; no limit.
(def %sb-tick
  (fn (_ cell raise)
    (fn (_)
      (match
        ((null? (first cell)) ())
        ((int< (first cell) 1) (raise "script: out of steps"))
        (#t (%set-first! cell (int- (first cell) 1)))))))

(def-class ScriptBase ()
  (doc "A base for code that is not trusted: a fresh base whose every word checks what it is given, or refuses."
    (note "A script gets pair first rest eq? same? + - * / % & | ^ ~ << >> < = apply bytes->str symbol->str error lit def set! fn match guard %seq, and eval of one form.  Every other word of the base raises \"NAME: not a script's word\".")
    (note "A word given something it does not take raises a string, \"NAME: takes ...\", which a script's guard catches and the caller's does.")
    (note "A script reaches the caller only through what (sb bind) gives it.")
    (example "(do (import x/type/script-base) ((ScriptBase make) eval (lit (+ 1 2))))" "3")
    (example "(do (import x/type/script-base) (guard (e e) ((ScriptBase make) eval (lit (first 5)))))" "\"first: takes a pair\""))
  (doc base "The Base the script runs in."
    (example "(do (import x/type/script-base) (Base base? ((ScriptBase make) base)))" "#t"))
  (doc left "A cell whose first is the steps left, or nil for no limit."
    (example "(do (import x/type/script-base) (def sb (ScriptBase make)) (sb steps! 7) (first (sb left)))" "7"))
  (doc kept "A cell whose first is every word and bound value the base holds, kept here so that a collect in the caller keeps them."
    (example "(do (import x/type/script-base) (null? (first ((ScriptBase make) kept))))" "#f"))
  (method eval (self (param form ANY "The form to evaluate (quote it -- it is a value here)"))
    (doc "Evaluate FORM in the script base.  What it raises reaches the caller's guard."
      (returns ANY "The form's value")
      (example "(do (import x/type/script-base) (def sb (ScriptBase make)) (sb eval (lit (def twice (fn (_ n) (* 2 n))))) (sb eval (lit (twice 21))))" "42"))
    ((self base) eval form))
  (method bind (self (param name SYMBOL "The name to define") (param val ANY "The value to bind"))
    (doc "Define NAME as VAL in the script base: how a script is given a word of the caller's.  A function given this way runs with the caller's reach, and checks what a script hands it."
      (returns ANY "val")
      (example "(do (import x/type/script-base) (def sb (ScriptBase make)) (sb bind (lit limit) 10) (sb eval (lit (* limit 2))))" "20"))
    (%set-first! (self kept) (pair val (first (self kept))))
    ((self base) bind name val))
  (method steps! (self (param n ANY "The steps to allow from here, or nil for no limit"))
    (doc "Allow N more steps, a step being one call of a function a script made; past them a call raises \"script: out of steps\".  Nil lifts the limit."
      (returns ANY "n")
      (example "(do (import x/type/script-base) (def sb (ScriptBase make)) (sb steps! 100) (guard (e e) (sb eval (lit ((fn (again) (again)))))))" "\"script: out of steps\""))
    (%set-first! (self left) n)
    n)
  (method steps (self)
    (doc "The steps left, or nil for no limit."
      (returns ANY "The count, or nil")
      (example "(do (import x/type/script-base) (def sb (ScriptBase make)) (sb steps! 5) (sb eval (lit ((fn (_) 1)))) (sb steps))" "4"))
    (first (self left)))
  (static
    (method make (self)
      (doc "A fresh script base, with no limit on steps."
        (returns OBJECT "A ScriptBase instance")
        (example "(do (import x/type/script-base) (guard (e e) ((ScriptBase make) eval (lit (%base)))))" "\"%base: not a script's word\""))
      (def base (Base make))
      (def raise (base eval (lit error)))
      (def types (list (type-of (base eval (lit (fn (s) s)))) (type-of (base eval (lit first))) (type-of (base eval (lit (op a e a))))))
      (def left (pair () ()))
      (def tick (%sb-tick left raise))
      (def kept (pair (%sb-arm! (base cell (lit env)) raise types tick (list tick)) ()))
      (new ScriptBase base base left left kept kept))))

(doc (provide x/type/script-base ScriptBase)
  (note "(ScriptBase make) answers a base whose words check what they are given; (sb eval FORM) runs a form in it, (sb bind NAME VALUE) gives it a word of the caller's, (sb steps! N) limits how long it runs.")
  (example "(do (import x/type/script-base) ((ScriptBase make) eval (lit (+ 1 2))))" "3")
  "ScriptBase: a base for code that is not trusted, every word of it checked or refused.")
