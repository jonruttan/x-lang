# @lib ../tests/x/lib/compile.x
# @requires native/jit
# @weight 15
# @timeout-scale 4

`(compile-fn! NAME F)` (lib/x/tool/fn-compile.x) compiles a program's
closure F where it stands: F becomes the compiled version, every holder of
F calls it, and the interpreted version stays on Compiled's list.  A body
the rewrite cannot carry leaves F interpreted, with the reason on the entry.

## compiled where it stands

### the closure answers as before, compiled

```x
(import x/tool/fn-compile compile-fn!)
(import x/core/doors int+ int- int* int< int= int& obj-ref obj-set!)
(def %fc-tri (fn (self n acc) (if (int< n 1) acc (self (int- n 1) (int+ acc n)))))
(def %fc-tri-before (%fc-tri 1000 0))
(def %fc-e (compile-fn! (lit %fc-tri) %fc-tri))
(write (list (%fc-e state) (Fn label %fc-tri) %fc-tri-before (%fc-tri 1000 0) (%fc-tri 65535 0)))
```
---
    ('compiled 'prim 500500 500500 2147450880)

### recursion by the function's own name is a call of itself

```x
(def %fc-fib (fn (_ n) (if (int< n 2) n (int+ (%fc-fib (int- n 1)) (%fc-fib (int- n 2))))))
(def %fc-e (compile-fn! (lit %fc-fib) %fc-fib))
(write (list (%fc-e state) (%fc-fib 20) ((%fc-e interpreted) 20)))
```
---
    ('compiled 6765 6765)

### a holder bound before the compile calls the compiled version

```x
(def %fc-sq (fn (_ n) (int* n n)))
(def %fc-held (list %fc-sq))
(compile-fn! (lit %fc-sq) %fc-sq)
(write (list (Fn label (first %fc-held)) ((first %fc-held) 12)))
```
---
    ('prim 144)

## values

### a symbol and a list pass through calls as themselves

```x
(def %fc-id (fn (_ x) x))
(def %fc-two (fn (_ a b) (pair (%fc-id a) (%fc-id b))))
(compile-fn! (lit %fc-two) %fc-two)
(write (%fc-two (lit pid) (list (lit use) 1)))
```
---
    ('pid 'use 1)

### pair, first, rest, eq?, null? and not answer as the interpreter does

```x
(def %fc-objs
  (fn (_ x y)
    (list (pair x y) (first (pair x y)) (rest (pair x y))
          (eq? x x) (eq? x y) (null? y) (null? ()) (not x) (not #f)
          (pair? (pair x y)))))
(def %fc-objs-before (%fc-objs 1 ()))
(compile-fn! (lit %fc-objs) %fc-objs)
(write (list (equal? %fc-objs-before (%fc-objs 1 ())) (%fc-objs 1 ())))
```
---
    (#t ((1) 1 () #t #f #t #t #f #t #t))

### obj-ref and obj-set! read and write an object's words

```x
(def %fc-swap!
  (fn (_ o i j)
    (def a (obj-ref o i))
    (obj-set! o i (obj-ref o j))
    (obj-set! o j a)
    o))
(def %fc-o1 (%fc-swap! (pair 10 (lit x)) 0 1))
(compile-fn! (lit %fc-swap!) %fc-swap!)
(def %fc-o2 (%fc-swap! (pair 10 (lit x)) 0 1))
(Heap collect)
(write (list %fc-o1 %fc-o2))
```
---
    (('x . 10) ('x . 10))

### integers, comparisons and match

```x
(def %fc-ints
  (fn (_ a b)
    (match
      ((int< a b) (list (lit lt) (int- b a) (int& a 7) (int< b a) (int= a a)))
      ((int= a b) (lit same))
      (#t (list (lit gt) (int* a b))))))
(def %fc-ints-before (list (%fc-ints 3 10) (%fc-ints 4 4) (%fc-ints 9 2)))
(compile-fn! (lit %fc-ints) %fc-ints)
(write (list (equal? %fc-ints-before (list (%fc-ints 3 10) (%fc-ints 4 4) (%fc-ints 9 2)))
             (%fc-ints 3 10)))
```
---
    (#t ('lt 7 3 #f #t))

### an integer door hands an operand that is not an integer to its type, as the interpreter does

int+ int- int* int/ int% int< and int= of two operands call the handler an
operand's type registers, so a bigint operand answers a bigint.  bigint.x's
own mixed paths end that way, (int- acc x) with acc a bigint.

```x
(import x/num/bigint)
(import x/core/doors int/ int<<)
(def %fc-big-env (Module env (lit x/num/bigint)))
; The largest integer a word holds, and one past it, a bigint, on any word.
(def %fc-int-max (int- (int<< 1 (int- (int* 8 %word-size) 1)) 1))
(def %fc-big (+ %fc-int-max 1))
(def %fc-big-before (list (- %fc-big 8) (+ %fc-big 8) (* %fc-big 3)))
(compile-fn! (lit %big-sub2) (eval (lit %big-sub2) %fc-big-env))
(compile-fn! (lit %big-add2) (eval (lit %big-add2) %fc-big-env))
(compile-fn! (lit %big-mul2) (eval (lit %big-mul2) %fc-big-env))
(def %fc-doors
  (fn (_ a b)
    (list (int+ (int* a 2) (int- b 1)) (int< a b) (int= a a) (if (int< b a) (lit yes) (lit no)))))
(def %fc-doors-all (fn (_) (list (%fc-doors 3 10) (%fc-doors %fc-big 5) (%fc-doors 7 %fc-big))))
(def %fc-doors-before (%fc-doors-all))
(def %fc-e (compile-fn! (lit %fc-doors) %fc-doors))
(write (list (%fc-e state)
             (equal? %fc-big-before (list (- %fc-big 8) (+ %fc-big 8) (* %fc-big 3)))
             (= (- %fc-big 8) (int- %fc-int-max 7))
             (= (/ (- %fc-big 8) 10) (int/ (int- %fc-int-max 7) 10))
             (equal? %fc-doors-before (%fc-doors-all))
             (= (first (%fc-doors %fc-big 5)) (+ (+ %fc-big %fc-big) 4))
             (rest (%fc-doors %fc-big 5))))
```
---
    ('compiled #t #t #t #t #t (#f #t 'yes))

### + - < > <= >= = on two integers answer as the interpreter does

Bound at the root, each of these runs on the operands' raw words when both
are integers and the result fits a word, and calls the operator otherwise.

```x
(def %fc-gen (fn (_ a b) (list (< a b) (> a b) (<= a b) (>= a b) (= a b) (+ a b) (- a b))))
(def %fc-gen-in (list (list 1 2) (list 2 1) (list 2 2) (list -3 4) (list 0 -7)))
(def %fc-gen-all (fn (_) (List map (fn (_ p) (%fc-gen (first p) (first (rest p)))) %fc-gen-in)))
(def %fc-gen-before (%fc-gen-all))
(def %fc-e (compile-fn! (lit %fc-gen) %fc-gen))
(write (list (%fc-e state) (equal? %fc-gen-before (%fc-gen-all)) (%fc-gen -3 4)))
```
---
    ('compiled #t (#t #f #t #f #f 1 -7))

### a loop on the generic operators allocates what one on the integer doors does

```x
(def %fc-gl (fn (self n acc) (if (< n 1) acc (self (- n 1) (+ acc n)))))
(def %fc-rl (fn (self n acc) (if (int< n 1) acc (self (int- n 1) (int+ acc n)))))
(compile-fn! (lit %fc-gl) %fc-gl)
(compile-fn! (lit %fc-rl) %fc-rl)
(def %fc-c0 (Heap count))
(def %fc-gl-n (%fc-gl 1000 0))
(def %fc-c1 (Heap count))
(def %fc-rl-n (%fc-rl 1000 0))
(def %fc-c2 (Heap count))
(write (list %fc-gl-n %fc-rl-n (int< (- (- %fc-c1 %fc-c0) (- %fc-c2 %fc-c1)) 100)))
```
---
    (500500 500500 #t)

### eq? compares value words as the interpreter does

```x
(def %fc-eqs
  (fn (_ n c)
    (list (eq? 0 (int- n n)) (eq? 1000000 (int* n 1000000)) (eq? 97 c)
          (eq? (lit x) (lit x)) (eq? "a" "a") (eq? (pair (lit x) 1) (pair (lit x) 9))
          (eq? () ()) (eq? () 0) (eq? 0 ()) (eq? () #f))))
(def %fc-eqs-before (%fc-eqs 1 #\a))
(def %fc-e (compile-fn! (lit %fc-eqs) %fc-eqs))
(def %fc-streq (fn (_ a b) (str=? a b)))
(def %fc-mem-cmp (prim-ref (lit mem) (lit cmp)))
(def %fc-str->ptr (prim-ref (lit str) (lit ->ptr)))
(def %fc-str=
  (fn (_ a b)
    (if (int= (str-byte-len a) (str-byte-len b))
      (eq? 0 (%fc-mem-cmp (%fc-str->ptr a) (%fc-str->ptr b) (str-byte-len a)))
      #f)))
(def %fc-s (compile-fn! (lit %fc-str=) %fc-str=))
(write (list (%fc-e state) (equal? %fc-eqs-before (%fc-eqs 1 #\a)) (%fc-eqs 1 #\a)
             (%fc-s state) (%fc-str= "abc" "abc") (%fc-str= "abc" "abd")))
```
---
    ('compiled #t (#t #t #t #t #f #t #t #f #f #f) 'compiled #t #f)

### pair? and symbol? answer as the interpreter does

```x
(def %fc-kind
  (fn (_ x)
    (match
      ((pair? x) (lit pair))
      ((symbol? x) (lit symbol))
      (#t (list (pair? x) (symbol? x))))))
(def %fc-kinds (fn (_ l) (List map %fc-kind l)))
(def %fc-vals (list (pair 1 2) (lit (1 2)) (lit a) () 7 "s" #f (Type alist)))
(def %fc-kind-before (%fc-kinds %fc-vals))
(def %fc-e (compile-fn! (lit %fc-kind) %fc-kind))
(write (list (%fc-e state) (equal? %fc-kind-before (%fc-kinds %fc-vals)) (%fc-kinds %fc-vals)))
```
---
    ('compiled #t ('pair 'pair 'symbol (#f #f) (#f #f) (#f #f) (#f #f) (#f #f)))

### a tree walk that tests pair? and symbol? on every node

```x
(def %fc-syms
  (fn (self t n)
    (match
      ((pair? t) (self (rest t) (self (first t) n)))
      ((symbol? t) (int+ n 1))
      (#t n))))
(def %fc-tree (lit (a (b c) (1 (d "e" (f))) g)))
(def %fc-syms-before (%fc-syms %fc-tree 0))
(def %fc-e (compile-fn! (lit %fc-syms) %fc-syms))
(write (list (%fc-e state) %fc-syms-before (%fc-syms %fc-tree 0)))
```
---
    ('compiled 6 6)

### a C primitive head is called with values

```x
(def %fc-sym-of (prim-ref (lit str) (lit ->sym)))
(def %fc-name-of (prim-ref (lit sym) (lit ->str)))
(def %fc-cat (prim-ref (lit str) (lit append)))
(def %fc-tag
  (fn (_ s) (%fc-sym-of (%fc-cat "tag-" (%fc-name-of s)))))
(def %fc-tag-before (%fc-tag (lit a)))
(def %fc-e (compile-fn! (lit %fc-tag) %fc-tag))
(write (list (%fc-e state) %fc-tag-before (%fc-tag (lit b))))
```
---
    ('compiled 'tag-a 'tag-b)

### error and symbol->str are called with values

```x
(def %fc-ev
  (fn (_ s n)
    (if (int< n 0) (error (list (lit negative) n)) (pair (symbol->str s) n))))
(def %fc-ev-all (fn (_) (list (%fc-ev (lit tag) 7) (guard (e e) (%fc-ev (lit tag) -1)))))
(def %fc-ev-before (%fc-ev-all))
(def %fc-e (compile-fn! (lit %fc-ev) %fc-ev))
(write (list (%fc-e state) (equal? %fc-ev-before (%fc-ev-all)) (%fc-ev-all)))
```
---
    ('compiled #t (("tag" . 7) ('negative -1)))

### display prints the values it is handed, in order

```x
(def %fc-show (fn (_ s n) (display (symbol->str s) " " (int+ n 1) " " (lit (a b)))))
(def %fc-e (compile-fn! (lit %fc-show) %fc-show))
(write (%fc-e state))
(newline)
(%fc-show (lit tag) 7)
```
---
    tag 8 (a b)

### a primitive fetched at the head of a call is called with values

```x
(def %fc-ph
  (fn (_ s n)
    (list ((prim-ref (lit sym) (lit ->str)) s)
          (eq? ((prim-ref (lit type) (lit of)) (int+ n 1)) ((prim-ref (lit type) (lit of)) 0)))))
(def %fc-ph-before (%fc-ph (lit tag) 7))
(def %fc-e (compile-fn! (lit %fc-ph) %fc-ph))
(write (list (%fc-e state) (equal? %fc-ph-before (%fc-ph (lit tag) 7)) (%fc-ph (lit tag) 7)))
```
---
    ('compiled #t ("tag" #t))

### a fetched head the ISA labels spine, or one that fetches nothing, is refused

A parameter named prim-ref is a local as any other: its call is the head of
a call, and compiles as one.

```x
(def %fc-ph-spine (fn (_ x) ((prim-ref (lit base) (lit eval)) x)))
(def %fc-ph-local (fn (_ prim-ref x) ((prim-ref (lit type) (lit of)) x)))
(def %fc-ph-none (fn (_ x) ((prim-ref (lit type) (lit %fc-no-such)) x)))
(write (List map (fn (_ f) ((compile-fn! (lit f) f) state))
         (list %fc-ph-spine %fc-ph-local %fc-ph-none)))
(write (%fc-ph-local (fn (_ group name) first) (list 4 5)))
```
---
    ('failed 'compiled 'failed)4

### a call with values is made the same from a caller that binds lit

The call's values are handed over quoted by the operative lit itself, not
by its name, so a caller whose frame binds lit, or any frame between it and
the root, changes nothing.

```x
(def %fc-cat2 (prim-ref (lit str) (lit append)))
(def %fc-greet (fn (_ s) (%fc-cat2 "hi " s)))
(def %fc-e (compile-fn! (lit %fc-greet) %fc-greet))
(def %fc-shadow (fn (_ lit s) (%fc-greet s)))
(write (list (%fc-e state) (%fc-greet "a") (%fc-shadow 0 "b")))
```
---
    ('compiled "hi a" "hi b")

### let binds in parallel, in a scope of its own

```x
(def %fc-lets
  (fn (_ a b)
    (def r (let ((a b) (b a)) (list a b)))
    (def s (let ((a 10)) (let ((a (int+ a 1)) (q a)) (list a q))))
    (let ((c (int+ a 1)))
      (def d (int* c 2))
      (set! c (int+ c d))
      (list r s c d a b))))
(def %fc-lets-before (%fc-lets 1 2))
(def %fc-e (compile-fn! (lit %fc-lets) %fc-lets))
(write (list (%fc-e state) (equal? %fc-lets-before (%fc-lets 1 2)) (%fc-lets 1 2)))
```
---
    ('compiled #t ((2 1) (11 10) 6 4 1 2))

### a let across a call keeps its values

```x
(def %fc-lnext (fn (_ x) (int+ x 1)))
(def %fc-lcall
  (fn (self n acc)
    (if (int= n 0) acc
      (let ((m (int- n 1)) (cell (pair n acc)))
        (self m (pair (%fc-lnext (first cell)) (rest cell)))))))
(def %fc-e (compile-fn! (lit %fc-lcall) %fc-lcall))
(write (list (%fc-e state) (%fc-lcall 3 ())))
```
---
    ('compiled (2 3 4))

### a send to a class's static method is a call of the method

```x
(def-class FcSends ()
  (static
    (limit 7 "A static field")
    (method twice (self n) (int* n 2))
    (method both (self a b) (pair a b))))
(def %fc-sends (fn (_ x) (FcSends both (FcSends twice x) (FcSends (lit twice) (int+ x 1)))))
(def %fc-sends-before (%fc-sends 3))
(def %fc-e (compile-fn! (lit %fc-sends) %fc-sends))
(write (list (%fc-e state) %fc-sends-before (%fc-sends 3)))
```
---
    ('compiled (6 . 8) (6 . 8))

### a send to a class's public static field reads and writes it where it lives

```x
(def-class FcFields ()
  (static
    (limit 7 "A static field")
    (private (held 3))))
(def %fc-field (fn (_ d) (int+ (FcFields limit) d)))
(def %fc-f (compile-fn! (lit %fc-field) %fc-field))
(def %fc-setf (fn (_ v) (FcFields limit v)))
(def %fc-s (compile-fn! (lit %fc-setf) %fc-setf))
(def %fc-before (%fc-field 1))
(%fc-setf 40)
(def %fc-held (fn (_) (FcFields held)))
(def %fc-h (compile-fn! (lit %fc-held) %fc-held))
(write (list (%fc-f state) (%fc-s state) %fc-before (%fc-field 2) (FcFields limit) (%fc-h state)))
```
---
    ('compiled 'compiled 8 42 40 'failed)


### a send to a local dispatches as it does interpreted

A field read and write, a method, and a subclass's override of it, each
through the same compiled closure.

```x
(def-class FcBox ()
  (fc-side 2)
  (method fc-area (self) (int* (self fc-side) (self fc-side)))
  (method fc-scaled (self k) (int* k (self fc-area))))
(def-class FcSlab (extends FcBox)
  (method fc-area (self) (int* 10 (self fc-side))))
(def %fc-ls (fn (_ b k) (b fc-side (int+ (b fc-side) 1)) (list (b fc-side) (b fc-area) (b fc-scaled (int+ k 1)))))
(def %fc-ls-all (fn (_) (list (%fc-ls (FcBox new) 1) (%fc-ls (FcSlab new) 1))))
(def %fc-ls-before (%fc-ls-all))
(def %fc-e (compile-fn! (lit %fc-ls) %fc-ls))
(write (list (%fc-e state) (equal? %fc-ls-before (%fc-ls-all)) (%fc-ls-all)))
```
---
    ('compiled #t ((3 9 18) (3 30 60)))

### a send to a local that is a string or a class, and one that misses, answer as interpreted

```x
(def-class FcShelf ()
  (static (method fc-count (self l) (List length l)))
  (private (method fc-hidden (self) 1)))
(def %fc-lv (fn (_ v) (v fc-count (list 1 2 3))))
(def %fc-lp (fn (_ v) (v fc-hidden)))
(def %fc-lv-all
  (fn (_)
    (list (%fc-lv FcShelf)
          (guard (e (Err text e)) (%fc-lv "abc"))
          (guard (e (Err text e)) (%fc-lp (FcShelf new))))))
(def %fc-lv-before (%fc-lv-all))
(def %fc-states (list ((compile-fn! (lit %fc-lv) %fc-lv) state) ((compile-fn! (lit %fc-lp) %fc-lp) state)))
(write (list %fc-states (equal? %fc-lv-before (%fc-lv-all)) (first (%fc-lv-all))))
```
---
    (('compiled 'compiled) #t 3)


### a call of a local whose first operand is a bound name is decided by what the local holds

```x
(import x/type/gen)
(def-class FcTray ()
  (first 4)
  (fc-depth 6))
(def %fc-le (fn (_ g) (g first)))
(def %fc-ll (fn (_ g fc-depth) (g fc-depth)))
(def %fc-le-all
  (fn (_)
    (list (%fc-le (Gen range 5 9)) (%fc-le (FcTray new)) (eq? (%fc-le (fn (_ x) x)) first)
          (%fc-le (fn (_ f) (f (list 7 8))))
          (%fc-ll (FcTray new) 0) (%fc-ll (fn (_ x) (int+ x 1)) 0) (%fc-ll first (list 9))
          (guard (e (Err text e)) (%fc-le "abc")))))
(def %fc-le-before (%fc-le-all))
(def %fc-e1 (compile-fn! (lit %fc-le) %fc-le))
(def %fc-e2 (compile-fn! (lit %fc-ll) %fc-ll))
(write (list (list (%fc-e1 state) (%fc-e2 state)) (equal? %fc-le-before (%fc-le-all)) (%fc-le-all)))
```
---
    (('compiled 'compiled) #t (5 4 #t 7 6 1 9 "object: no such method first"))


### a call whose head is a form is a call of the form's value

```x
(def-class FcRack ()
  (fc-slots 3)
  (first 8)
  (method fc-adder (self k) (fn (_ n) (int+ n k)))
  (method fc-me (self) self))
(def %fc-ch (fn (_ fs x) ((first fs) x)))
(def %fc-cr (fn (_ fs x) (int+ 1 ((first fs) x))))
(def %fc-cm (fn (_ r x) ((r fc-adder 10) x)))
(def %fc-cs (fn (_ r) (list ((r fc-me) fc-slots) ((r fc-me) first) ((first (list r)) fc-slots))))
(def %fc-ct (fn (_ p) ((first p))))
(def %fc-ch-all
  (fn (_)
    (def r (FcRack new))
    (list (%fc-ch (list (fn (_ y) (int+ y 1))) 2) (%fc-ch (list first) (list 5 6))
          (%fc-cr (list (fn (_ y) (int* y 2))) 4) (%fc-cm r 5) (%fc-cs r)
          (%fc-ct (list (fn (_) 9)))
          (guard (e (Err text e)) (%fc-cs "abc")))))
(def %fc-ch-before (%fc-ch-all))
(def %fc-states
  (List map (fn (_ f) ((compile-fn! (lit f) f) state)) (list %fc-ch %fc-cr %fc-cm %fc-cs %fc-ct)))
(write (list %fc-states (equal? %fc-ch-before (%fc-ch-all)) (%fc-ch-all)))
```
---
    (('compiled 'compiled 'compiled 'compiled 'compiled) #t (3 5 9 15 (3 8 3) 9 "object: no such method fc-me"))


### a send whose selector is a let local sends the name the function wrote

```x
(def-class FcPeg ()
  (side 3)
  (first 4)
  (static (fc-n 6) (method fc-twice (self k) (int* 2 k))))
(def %fc-pl (fn (_ g) (let ((side 0)) (g side))))
(def %fc-pf (fn (_ g) (let ((first 1)) (list (g first) first))))
(def %fc-pc (fn (_ gs) (let ((side 2)) ((first gs) side))))
(def %fc-ps (fn (_ k) (let ((fc-twice 9) (fc-n 5)) (list (FcPeg fc-twice k) (FcPeg fc-n) fc-twice fc-n))))
(def %fc-pv (fn (_ f) (let ((side 7)) (f side))))
(def %fc-p-all
  (fn (_)
    (def p (FcPeg new))
    (list (%fc-pl p) (%fc-pf p) (%fc-pc (list p)) (%fc-pc (list (fn (_ x) (int+ x 1))))
          (%fc-ps 4) (%fc-pv (fn (_ x) x)) (%fc-pv first-of-pair))))
(def first-of-pair (fn (_ x) (int* x 10)))
(def %fc-p-before (%fc-p-all))
(def %fc-states
  (List map (fn (_ f) ((compile-fn! (lit f) f) state)) (list %fc-pl %fc-pf %fc-pc %fc-ps %fc-pv)))
(write (list %fc-states (equal? %fc-p-before (%fc-p-all)) (%fc-p-all)))
```
---
    (('compiled 'compiled 'compiled 'compiled 'compiled) #t (3 (4 1) 3 3 (8 6 9 5) 7 70))

### a new of a named class builds the instance as new does

```x
(def %fc-nlog (list ()))
(def %fc-note (fn (_ x) (%set-first! %fc-nlog (pair x (first %fc-nlog))) x))
(def-class FcCrate ()
  fc-w
  (fc-h 2)
  (fc-tags (list (lit fresh)))
  (method %init (self) (self fc-tags (pair (lit made) (self fc-tags))))
  (method fc-all (self) (list (self fc-w) (self fc-h) (self fc-tags))))
(def-class FcBin (extends FcCrate) fc-d)
(def %fc-nk (fn (_ a b) ((new FcCrate fc-h (%fc-note b) fc-w (%fc-note a)) fc-all)))
(def %fc-np (fn (_ a) ((new FcCrate a) fc-all)))
(def %fc-nb (fn (_ a d) ((new FcBin a 5 fc-d d) fc-all)))
(def %fc-nd (fn (_ fc-w) ((new FcCrate fc-w) fc-all)))
(def %fc-nn (fn (_) ((new FcCrate) fc-all)))
(def %fc-nq (fn (_ x) ((new FcCrate (fc-w . x)) fc-all)))
(def %fc-nl (fn (_ x) (let ((fc-w x) (fc-h (int+ x 1))) ((new FcCrate fc-w fc-w fc-h fc-h) fc-all))))
(def %fc-n-all
  (fn (_)
    (%set-first! %fc-nlog ())
    (def r (list (%fc-nk 1 9) (%fc-np 3) (%fc-nb 4 6) (%fc-nd 7) (%fc-nn) (%fc-nq 8) (%fc-nl 3)))
    (list r (first %fc-nlog))))
(def %fc-n-before (%fc-n-all))
(def %fc-states
  (List map (fn (_ f) ((compile-fn! (lit f) f) state)) (list %fc-nk %fc-np %fc-nb %fc-nd %fc-nn %fc-nq %fc-nl)))
(write (list %fc-states (equal? %fc-n-before (%fc-n-all)) (%fc-n-all)))
```
---
    (('compiled 'compiled 'compiled 'compiled 'compiled 'compiled 'compiled) #t (((1 9 ('made 'fresh)) (3 2 ('made 'fresh)) (4 5 ('made 'fresh)) (7 2 ('made 'fresh)) (() 2 ('made 'fresh)) (8 2 ('made 'fresh)) (3 4 ('made 'fresh))) (9 1)))

### a new the rewrite cannot split is refused, and raises as before

```x
(def-class FcLid () fc-r)
(def %fc-nu (fn (_ x) (new FcLid fc-r x fc-q x)))
(def %fc-nm (fn (_ x) (new FcLid x x)))
(def %fc-nc (fn (_ c x) (new c fc-r x)))
(write (List map (fn (_ f) ((compile-fn! (lit f) f) state)) (list %fc-nu %fc-nm %fc-nc)))
(write (list (guard (e (Err text e)) (%fc-nu 1)) (guard (e (Err text e)) (%fc-nm 1))))
```
---
    ('failed 'failed 'failed)("new: fc-q is not a field of FcLid" "new: too many positional values for FcLid")

### a guard runs its body and its handler as the interpreter does

```x
(def %fc-gcheck (fn (_ l y) (if (null? l) (error "empty") (pair y l))))
(def %fc-gd
  (fn (_ x l)
    (def k (int+ x 1))
    (let ((y (int* k 2)))
      (list (guard (_ (list (lit caught) y)) (%fc-gcheck l y))
            (if (guard (_ #f) (%fc-gcheck l y)) (int+ k y) k)))))
(def %fc-gd-before (list (%fc-gd 1 ()) (%fc-gd 1 (lit (a)))))
(def %fc-e (compile-fn! (lit %fc-gd) %fc-gd))
(write (list (%fc-e state) (equal? %fc-gd-before (list (%fc-gd 1 ()) (%fc-gd 1 (lit (a)))))
             (%fc-gd 1 ()) (%fc-gd 1 (lit (a)))))
```
---
    ('compiled #t (('caught 4) 2) ((4 'a) 6))

## free names are read when the code runs

### a global set! after the compile is seen

```x
(def %fc-k 5)
(def %fc-add-k (fn (_ n) (int+ n %fc-k)))
(compile-fn! (lit %fc-add-k) %fc-add-k)
(def %fc-a (%fc-add-k 1))
(set! %fc-k 100)
(write (list %fc-a (%fc-add-k 1)))
```
---
    (6 101)

### set! of a free name writes its binding

```x
(def %fc-count 0)
(def %fc-bump! (fn (_ n) (set! %fc-count (int+ %fc-count n))))
(compile-fn! (lit %fc-bump!) %fc-bump!)
(%fc-bump! 3)
(%fc-bump! 4)
(write %fc-count)
```
---
    7

### a callee rebound after the compile is the one called

```x
(def %fc-inner (fn (_ x) (int+ x 1)))
(def %fc-outer (fn (_ x) (int* 2 (%fc-inner x))))
(compile-fn! (lit %fc-outer) %fc-outer)
(def %fc-o1 (%fc-outer 5))
(set! %fc-inner (fn (_ x) (int+ x 10)))
(write (list %fc-o1 (%fc-outer 5)))
```
---
    (12 30)

## applied, a compiled function takes values

A call hands a function expressions and an apply hands it values.  The
engine's apply routine, in the base's slot, is stood in for by one that
tells a compiled function which it is being given.

### apply, map and a call each give the arguments once

```x
(def %fc-ap (fn (_ o k) (list k o)))
(def %fc-ap-via (fn (_ o) (%fc-ap o 1)))
(compile-fn! (lit %fc-ap) %fc-ap)
(compile-fn! (lit %fc-ap-via) %fc-ap-via)
(write (list (apply %fc-ap (list (lit (a b)) (lit zebra)))
             (apply %fc-ap (lit q) (list (lit (c))))
             (List map %fc-ap (list (lit a) (lit (b))) (list (lit c) (lit d)))
             (%fc-ap (lit (d e)) (+ 1 2))
             (apply %fc-ap-via (list (lit (g))))))
```
---
    (('zebra ('a 'b)) (('c) 'q) (('c 'a) ('d ('b))) (3 ('d 'e)) (1 ('g)))

### a type's write handler is handed the value being written

The printer applies a write handler from C.  A list handed over is the
value, not a form to call.

```x
(import x/core/doors type-push-write)
(def %fc-wh-type ((prim-ref (lit type) (lit by-atom)) ((prim-ref (lit type) (lit of)) (list 1))))
(def %fc-wh-seen (list ()))
(def %fc-wh (fn (_ o) (%set-first! %fc-wh-seen (pair o (first %fc-wh-seen))) ()))
(def %fc-wh-e (compile-fn! (lit %fc-wh) %fc-wh))
(type-push-write %fc-wh-type %fc-wh)
(def %fc-wh-out (io-write-to-str (lit (quux zebra))))
((prim-ref (lit type) (lit pop-write)) %fc-wh-type)
(write (list (%fc-wh-e state) %fc-wh-out (first %fc-wh-seen)))
```
---
    ('compiled "" (('quux 'zebra)))

### an entry compiled again answers as before, called or applied

An entry is switched to interpreted before a state image is written and
compiled again after one is loaded.  The second compile pours what the first
kept.

```x
(def %fc-again (fn (_ a b) (list b a)))
(def %fc-again-e (compile-fn! (lit %fc-again) %fc-again))
(%fc-again-e interpret!)
(def %fc-again-mid (list (%fc-again-e state) (%fc-again 1 2)))
(%fc-again-e compile!)
(write (list %fc-again-mid (%fc-again-e state) (%fc-again 1 2) (apply %fc-again (list (lit x) (lit (y))))))
```
---
    (('interpreted (2 1)) 'compiled (2 1) (('y) 'x))

### after a load an entry is armed, and compiles at its first call

A state image load arms an entry of compile-fn! instead of compiling it:
the entry is pending, and its first call compiles it and answers as the
compiled version does.  A call by its own name inside it finds it compiled.

```x
(def %fc-arm (fn (_ n acc) (if (int< n 1) acc (%fc-arm (int- n 1) (int+ acc n)))))
(def %fc-arm-e (compile-fn! (lit %fc-arm) %fc-arm))
(%fc-arm-e interpret!)
(def %fc-armed (%fc-arm-e arm!))
(def %fc-mid (list %fc-armed (%fc-arm-e state) (Fn label %fc-arm)))
(def %fc-first (%fc-arm 100 0))
(write (list %fc-mid %fc-first (%fc-arm-e state) (Fn label %fc-arm) (%fc-arm 1000 0)))
```
---
    (('pending 'pending 'fn) 5050 'compiled 'prim 500500)

### the first compile after a load, made while another is under way

After a load the first compile puts the apply routine in the slot, and
compiling that routine runs library code, which can make an armed entry's
first call: a second arming inside the first.  The slot is armed once, with
the engine's routine kept behind it, so a primitive and a compiled function
are applied as before.

```x
(def %fc-re-m (module x/tool/fn-compile))
(def %fc-re-go (fn (self l acc) (if (null? l) acc (self (rest l) (pair (first l) acc)))))
(def %fc-re-e (compile-fn! (lit %fc-re-go) %fc-re-go))
(def %fc-re-real (eval (lit asm-compile-cached) %fc-re-m))
(def %fc-re-arm (eval (lit %fc-arm-apply!) %fc-re-m))
(def %fc-re-depth 0)
(def %fc-re-nested
  (fn (_ . a)
    (set! %fc-re-depth (+ %fc-re-depth 1))
    (if (= %fc-re-depth 1) (%fc-re-arm) ())
    (apply %fc-re-real a)))
((eval (lit %fc-disarm-apply!) %fc-re-m))
(eval (list (lit set!) (lit asm-compile-cached) (list (lit lit) %fc-re-nested)) %fc-re-m)
(%fc-re-arm)
(eval (list (lit set!) (lit asm-compile-cached) (list (lit lit) %fc-re-real)) %fc-re-m)
(write (list %fc-re-depth (apply pair (list 1 2)) (apply %fc-re-go (list (list 4 5) ()))))
```
---
    (2 (1 . 2) (5 4))

### a primitive and a closure are applied as before

```x
(write (list (apply first (list (lit (x y)))) (apply (fn (_ a) a) (list (lit (z)))) (apply + 1 (list 2 3))))
```
---
    ('x ('z) 6)

## an fvar's name says how its value is come by

The values a compiled function reads from outside itself are this
process's: a binding cell, the list a call site fills, a method.  Each
fvar's name says what it is, so the values are found again from the
closure and the names, with no rewrite.

### the names, and the values read back from them

```x
(def %fc-nm-m (module x/tool/fn-compile))
(def %fc-nm-g (fn (_ a b) (list a b)))
(def %fc-nm (fn (_ x) (if (symbol? x) (pair x "s") (%fc-nm-g x (lit tag)))))
(def %fc-nm-made ((eval (lit %fc-rewrite) %fc-nm-m) %fc-nm))
(def %fc-nm-names (List map first (rest %fc-nm-made)))
(def %fc-nm-vals ((eval (lit %fc-fvar-values) %fc-nm-m) %fc-nm %fc-nm-names))
(def %fc-nm-same
  (fn (self a b)
    (match ((null? a) (null? b))
           ((if (obj-same? (first a) (first b)) #t (equal? (first a) (first b))) (self (rest a) (rest b)))
           (#t #f))))
(write (list (List reverse %fc-nm-names) (%fc-nm-same %fc-nm-vals (List map rest (rest %fc-nm-made)))))
```
---
    (('%self '%y:symbol? '%x:pair '%t:2:1 '%l:0 '%c:%fc-nm-g '%t:2:2 '%q:tag) #t)

### the integer type name a generic operator asks for is read back

```x
(def %fc-nm-add (fn (_ a b) (+ a b)))
(def %fc-nm-add-made ((eval (lit %fc-rewrite) %fc-nm-m) %fc-nm-add))
(def %fc-nm-add-names (List map first (rest %fc-nm-add-made)))
(write (list (List any? (fn (_ n) (eq? n (lit %y:integer?))) %fc-nm-add-names)
             (%fc-nm-same ((eval (lit %fc-fvar-values) %fc-nm-m) %fc-nm-add %fc-nm-add-names)
                          (List map rest (rest %fc-nm-add-made)))))
```
---
    (#t #t)

### a guard's closures have no name that says them

The two closures a guard is outlined into are made by the rewrite, so a
function with a guard has an fvar no name finds again.

```x
(def %fc-nm-gd (fn (_ x) (guard (e 0) (first x))))
(def %fc-nm-gd-made ((eval (lit %fc-rewrite) %fc-nm-m) %fc-nm-gd))
(write ((eval (lit %fc-fvar-values) %fc-nm-m) %fc-nm-gd (List map first (rest %fc-nm-gd-made))))
```
---
    #f

## the frame across a collect

### a collect inside a callee keeps every object the frame holds

```x
(def %fc-churn (fn (_ x) (Heap collect) (List range 0 200) x))
(def %fc-keep
  (fn (_ a)
    (def p (pair a a))
    (def q (pair (%fc-churn p) p))
    (pair (%fc-churn q) p)))
(compile-fn! (lit %fc-keep) %fc-keep)
(write (%fc-keep (list 1 2)))
```
---
    ((((1 2) 1 2) (1 2) 1 2) (1 2) 1 2)

## a rest parameter

`(fn (self a . more) ...)` binds `more` to the list of every argument after
`a`'s.  Called, the arguments are expressions and each is evaluated once,
by the engine's own eval-list; applied, they are values and the list is
theirs.

### called, each argument is evaluated once

```x
(def %fc-rest (fn (_ a . more) (pair a more)))
(def %fc-rest-e (compile-fn! (lit %fc-rest) %fc-rest))
(def %fc-rest-n (list 0))
(def %fc-rest-tick (fn (_) (%set-first! %fc-rest-n (int+ (first %fc-rest-n) 1)) (first %fc-rest-n)))
(write (list (%fc-rest-e state) (%fc-rest 1 2 3) (%fc-rest 1) (%fc-rest (lit (a b)) (%fc-rest-tick) (lit z) (%fc-rest-tick))
             (first %fc-rest-n)))
```
---
    ('compiled (1 2 3) (1) (('a 'b) 1 'z 2) 2)

### applied, the values are taken as they are

```x
(write (list (apply %fc-rest (list 1 (lit (x y)) (lit z))) (apply %fc-rest (list (lit q)))
             (List map %fc-rest (list 1 2) (list (lit (a)) (lit b)))))
```
---
    ((1 ('x 'y) 'z) ('q) ((1 ('a)) (2 'b)))

### every argument in the rest parameter, and none

```x
(def %fc-all (fn (_ . all) all))
(compile-fn! (lit %fc-all) %fc-all)
(write (list (%fc-all) (%fc-all 1 (lit two) (lit (3))) (apply %fc-all (list (lit (a)) (lit b)))))
```
---
    (() (1 'two (3)) (('a) 'b))

### a self-call passes as many arguments as it likes, and the list survives a collect

```x
(def %fc-sum (fn (self acc . xs) (if (null? xs) acc (apply self (pair (int+ acc (first xs)) (rest xs))))))
(compile-fn! (lit %fc-sum) %fc-sum)
(def %fc-keep-rest (fn (_ a . more) (Heap collect) (List range 0 200) (pair a more)))
(compile-fn! (lit %fc-keep-rest) %fc-keep-rest)
(write (list (%fc-sum 0 1 2 3 4 5) (apply %fc-sum 0 (List range 1 101)) (%fc-keep-rest (list 1 2) (list 3) (lit z))))
```
---
    (15 5050 ((1 2) (3) 'z))

## a fn literal

### a literal that reads no local is one closure, compiled in turn

```x
(def %fc-outlined-count
  (fn (_ ) (%length (List filter (fn (_ en) (eq? (en name) (lit %fc-fn))) (Compiled all)))))
(def %fc-before (%fc-outlined-count))
(def %fc-inc-all (fn (_ l) (List map (fn (_ x) (int+ x 1)) l)))
(def %fc-e (compile-fn! (lit %fc-inc-all) %fc-inc-all))
(write (list (%fc-e state) (int- (%fc-outlined-count) %fc-before) (%fc-inc-all (list 1 2))))
```
---
    ('compiled 1 (2 3))

### a literal is handed the parameters and let locals it reads

```x
(def %fc-add-all (fn (_ l k) (List map (fn (_ x) (int+ x k)) l)))
(def %fc-add-ten (fn (_ l) (let ((k 10)) (List map (fn (_ x) (int+ x k)) l))))
(write (list ((compile-fn! (lit %fc-add-all) %fc-add-all) state)
             ((compile-fn! (lit %fc-add-ten) %fc-add-ten) state)
             (%fc-add-all (list 1 2) 5) (%fc-add-ten (list 1 2))))
```
---
    ('compiled 'compiled (6 7) (11 12))

### a closure over locals runs its body compiled, its self-calls the body's own

```x
(def %fc-outlined-count
  (fn (_ ) (%length (List filter (fn (_ en) (eq? (en name) (lit %fc-fn))) (Compiled all)))))
(def %fc-before (%fc-outlined-count))
(def %fc-leaves
  (fn (_ t k)
    (def walk (fn (self e) (if (pair? e) (int+ (self (first e)) (self (rest e))) (if (null? e) 0 k))))
    (walk t)))
(def %fc-steps (fn (_ k) (def f (fn (self n acc) (if (int< n 1) acc (self (int- n 1) (int+ acc k))))) (f 100000 0)))
(def %fc-itself (fn (_ k) (def f (fn (self n) (if (int< n 1) self (int+ k n)))) (list (eq? (f 0) f) (f 2))))
(def %fc-more (fn (_ k) (def f (fn (_ a . more) (list k a more))) (list (f 1) (f 1 2 3))))
(write (List map (fn (_ f) ((compile-fn! (lit f) f) state)) (list %fc-leaves %fc-steps %fc-itself %fc-more)))
(write (list (int- (%fc-outlined-count) %fc-before)
             (%fc-leaves (list 1 (list 2 3)) 7) (%fc-steps 2) (%fc-itself 4) (%fc-more 9)))
```
---
    ('compiled 'compiled 'compiled 'compiled)(4 21 200000 (#t 6) ((9 1 ()) (9 1 (2 3))))

### a loop written in place compiles, its self-call a jump

```x
(def %fc-sum-to (fn (_ n) ((fn (self i acc) (if (int< i 1) acc (self (int- i 1) (int+ acc i)))) n 0)))
(def %fc-times (fn (_ n k) ((fn (self i acc) (if (int< i 1) acc (self (int- i 1) (int+ acc k)))) n 0)))
(write (list ((compile-fn! (lit %fc-sum-to) %fc-sum-to) state)
             ((compile-fn! (lit %fc-times) %fc-times) state)
             (%fc-sum-to 10000) (%fc-times 1000 3)))
```
---
    ('compiled 'compiled 50005000 3000)

### loops and literals nest, and an inner self is its own

```x
(def %fc-total
  (fn (_ rows)
    ((fn (self rs acc)
       (if (null? rs) acc
         (self (rest rs) ((fn (self l a) (if (null? l) a (self (rest l) (int+ a (first l))))) (first rs) acc))))
     rows 0)))
(def %fc-doubled (fn (_ ls) (List map (fn (_ l) (List map (fn (_ x) (int* x 2)) l)) ls)))
(write (list ((compile-fn! (lit %fc-total) %fc-total) state)
             ((compile-fn! (lit %fc-doubled) %fc-doubled) state)
             (%fc-total (list (list 1 2) (list 3) ())) (%fc-doubled (list (list 1) (list 2 3)))))
```
---
    ('compiled 'compiled 6 ((2) (4 6)))

### the names a literal binds itself are its own, not the function's

```x
(def %fc-own-names
  (fn (_ l)
    (def a (fn (_ x) (def s (int+ x 1)) s))
    (def b (fn (_ x) (let ((s (int* x 2))) (int+ s (a x)))))
    (List map b l)))
(def %fc-shadow (fn (_ k l) (List map (fn (_ x) (list k ((fn (_ k) (int* k 10)) x))) l)))
(def %fc-late-own (fn (_ l) (def g (fn (_ x) (let ((k (int+ x 1))) k))) (def k 0) (List map g l)))
(write (List map (fn (_ f) ((compile-fn! (lit f) f) state)) (list %fc-own-names %fc-shadow %fc-late-own)))
(write (list (%fc-own-names (list 1 2)) (%fc-shadow 5 (list 1 2)) (%fc-late-own (list 1 2))))
```
---
    ('compiled 'compiled 'compiled)((4 7) ((5 10) (5 20)) (2 3))

### eval with an environment, %base and bytes->str are called with values

The form and the environment are operands: each is evaluated once, in order,
and the form's value then in that environment, so a symbol or a call it
answers is not evaluated in the function.

```x
(import x/core/doors obj-same?)
(def %fc-ev-x 7)
(def %fc-ev (fn (_ form e) (eval form e)))
(def %fc-ev-deep (fn (self n e) (if (int< n 1) (eval (list (lit list) n (lit %fc-ev-x)) e) (pair n (self (int- n 1) e)))))
(def %fc-ev-order (fn (_ log) (eval (do (log 1) (lit %fc-ev-x)) (do (log 2) (Env root)))))
(def %fc-bs (fn (_ ) (%base)))
(def %fc-by (fn (_ b) (bytes->str (list b (int+ b 1)))))
(def %fc-seen (pair () ()))
(def %fc-log (fn (_ n) (%set-first! %fc-seen (pair n (first %fc-seen)))))
(write (List map (fn (_ f) ((compile-fn! (lit f) f) state)) (list %fc-ev %fc-ev-deep %fc-ev-order %fc-bs %fc-by)))
(write (list (%fc-ev (lit (int+ %fc-ev-x 1)) (Env root)) (%fc-ev (lit (lit a)) (Env root))
             (%fc-ev-deep 2 (Env root)) (%fc-ev-order %fc-log) (first %fc-seen)
             (obj-same? (%fc-bs) (%base)) (%fc-by 65)))
```
---
    ('compiled 'compiled 'compiled 'compiled 'compiled)(8 'a (2 1 0 7) 7 (2 1) #t "AB")

### a lexer whose read handlers are made by compiled methods reads as before

A read handler runs in the tokenizer's own base and makes its token in the
base that made the lexer, through (%base).  The first lexer is made before the
compile, the second after it, and the third while the reader and the closures
outlined from it wait for their first call, as they do after a state image is
loaded: the reader is called here and compiles, and the handler, called from
the tokenizer's base, runs interpreted and waits on.

```x
(import x/reader/lexer)
(import x/tool/compiled Compiled)
(def %fc-lexer
  (fn (_)
    (Lexer make (list (Lexer skip " ") (Lexer run (lit word) (list (pair 97 122)) (list (pair 97 122)))))))
(def %fc-lex-old (%fc-lexer))
(def %fc-lex-before (%fc-lex-old read-str "ab cd"))
(def %fc-lex-same (fn (_ l) (equal? %fc-lex-before (l read-str "ab cd"))))
(def %fc-reader (method-of Lexer (lit %reader)))
(def %fc-reader-e (compile-fn! (lit %reader) %fc-reader))
(def %fc-lex-new (%fc-lexer))
(def %fc-lex-after
  (list (%fc-reader-e state) (Fn label %fc-reader) (%fc-lex-same %fc-lex-old) (%fc-lex-same %fc-lex-new)))
; the entries made since, newest first, end at the reader's own
((fn (self l)
   ((first l) arm!)
   (if (obj-same? (first l) %fc-reader-e) () (self (rest l))))
 (Compiled all))
(def %fc-lex-armed (%fc-lexer))
(write (list %fc-lex-before %fc-lex-after
             (%fc-lex-same %fc-lex-armed) (%fc-lex-same %fc-lex-armed)
             (%fc-reader-e state) ((first (Compiled all)) state)))
```
---
    ((('word "ab") ('word "cd")) ('compiled 'prim #t #t) #t #t 'compiled 'pending)

### a loop that hands itself on is a closure

```x
(def %fc-rev
  (fn (_ l) ((fn (self l acc) (if (null? l) acc (apply self (list (rest l) (pair (first l) acc))))) l ())))
(write (list ((compile-fn! (lit %fc-rev) %fc-rev) state) (%fc-rev (list 1 2 3))))
```
---
    ('compiled (3 2 1))

### a literal that sets a local, or reads one written after it, is refused

```x
(def %fc-count-up (fn (_ l) (def n 0) (List map (fn (_ x) (set! n (int+ n 1))) l) n))
(def %fc-late-set (fn (_ k) (def g (fn (_ ) k)) (set! k 5) (g)))
(def %fc-late-def (fn (_ ) (def g (fn (_ ) (h))) (def h (fn (_ ) 1)) (g)))
(write (List map (fn (_ f) (def e (compile-fn! (lit f) f)) (list (e state) (Fn label f)))
         (list %fc-count-up %fc-late-set %fc-late-def)))
(write (list (%fc-count-up (list 1 2 3)) (%fc-late-set 1) (%fc-late-def)))
```
---
    (('failed 'fn) ('failed 'fn) ('failed 'fn))(3 5 1)

## refusals

### a body the rewrite cannot carry stays interpreted, with the reason

```x
(def %fc-evals (fn (_ x) (eval x)))
(def %fc-e (compile-fn! (lit %fc-evals) %fc-evals))
(write (list (%fc-e state) (Fn label %fc-evals) (%fc-evals 2)
             (not (null? (Str index-of "an eval without an environment" (%fc-e reason))))))
```
---
    ('failed 'fn 2 #t)

### a free name unbound when the closure is compiled is refused

```x
(def %fc-later (fn (_ x) (%fc-not-yet x)))
(write ((compile-fn! (lit %fc-later) %fc-later) state))
```
---
    'failed

### a head the ISA labels spine is refused

```x
(def %fc-evals (fn (_ x) (eval x)))
(def %fc-e (compile-fn! (lit %fc-evals) %fc-evals))
(write (list (%fc-e state) (%fc-evals (lit (int+ 4 1)))))
```
---
    ('failed 5)

### a guard that sets a local of the function is refused

```x
(def %fc-gset (fn (_ x) (guard (_ 0) (set! x 5)) x))
(def %fc-e (compile-fn! (lit %fc-gset) %fc-gset))
(write (list (%fc-e state) (%fc-gset 1)))
```
---
    ('failed 5)

### a named let is compiled as the fn literal it stands for

```x
(def %fc-nlet
  (fn (_ n k)
    (let loop ((i n) (acc 0)) (if (int= i 0) acc (loop (int- i 1) (int+ acc (int+ i k)))))))
(def %fc-nlet-before (%fc-nlet 1000 1))
(def %fc-e (compile-fn! (lit %fc-nlet) %fc-nlet))
(write (list (%fc-e state) (equal? %fc-nlet-before (%fc-nlet 1000 1)) (%fc-nlet 4 0)))
```
---
    ('compiled #t 10)

### a named let loop allocates what a self-call loop does

```x
(def %fc-nl (fn (_ n) (let loop ((i n) (acc 0)) (if (int< i 1) acc (loop (int- i 1) (int+ acc i))))))
(def %fc-sl (fn (self n acc) (if (int< n 1) acc (self (int- n 1) (int+ acc n)))))
(compile-fn! (lit %fc-nl) %fc-nl)
(compile-fn! (lit %fc-sl) %fc-sl)
(def %fc-c0 (Heap count))
(def %fc-nl-n (%fc-nl 1000))
(def %fc-c1 (Heap count))
(def %fc-sl-n (%fc-sl 1000 0))
(def %fc-c2 (Heap count))
(write (list %fc-nl-n %fc-sl-n (int< (- (- %fc-c1 %fc-c0) (- %fc-c2 %fc-c1)) 100)))
```
---
    (500500 500500 #t)

### a named let whose name is a value, or not at the head, answers as interpreted

```x
(def %fc-nlv (fn (_ n) (let loop ((i n)) (if (int= i 0) (List length (list loop)) (loop (int- i 1))))))
(def %fc-nlm (fn (_ l) (let walk ((l l) (acc ())) (if (null? l) acc (walk (rest l) (pair (int+ (first l) 1) acc))))))
(write (List map (fn (_ f) ((compile-fn! (lit f) f) state)) (list %fc-nlv %fc-nlm)))
(write (list (%fc-nlv 3) (%fc-nlm (list 1 2 3))))
```
---
    ('compiled 'compiled)(1 (4 3 2))

### a named let that sets a local of the function is refused

```x
(def %fc-nls (fn (_ n) (def total 0) (let loop ((i n)) (unless (int= i 0) (set! total (int+ total i)) (loop (int- i 1)))) total))
(def %fc-e (compile-fn! (lit %fc-nls) %fc-nls))
(write (list (%fc-e state) (%fc-nls 4)))
```
---
    ('failed 10)

### a value that is not a closure raises and keeps what it holds

```x
(def %fc-table (list 1 2 3))
(write (list (guard (e (Err label e)) (compile-fn! (lit %fc-table) %fc-table)) %fc-table))
```
---
    ('type (1 2 3))

## tail calls

A call in tail position of a closure other than F is a tail call, as it is
interpreted: F leaves the filled call for whoever called it to make, the
evaluator or an apply, so a chain of them runs in constant stack.

### a tail call of another compiled closure is a tail call

```x
(def %fc-ping (fn (_ n acc) (if (int= n 0) acc (%fc-pong (int- n 1) (int+ acc 1)))))
(def %fc-pong (fn (_ n acc) (if (int= n 0) acc (%fc-ping (int- n 1) (int+ acc 2)))))
(def %fc-e1 (compile-fn! (lit %fc-ping) %fc-ping))
(def %fc-e2 (compile-fn! (lit %fc-pong) %fc-pong))
(write (list (%fc-e1 state) (%fc-e2 state) (%fc-ping 1000000 0)))
```
---
    ('compiled 'compiled 1500000)

### the field of a call's value read in tail position is read from the value

A call whose operands make calls is held as a `do` that ends with the
call.  `first` in tail position reads the field of that call's value, so
the call is no tail call.

```x
(def %fc-two (fn (_ a b) (list (Str8 append a b))))
(def %fc-g (fn (_ x) (Str8 append "g" x)))
(def %fc-h (fn (_ x) (Str8 append "h" x)))
(def %fc-field (fn (_ lv) (first (%fc-two (%fc-g (first lv)) (%fc-h (first (rest lv)))))))
(def %fc-e (compile-fn! (lit %fc-field) %fc-field))
(write (list (%fc-e state) (%fc-field (list "a" "b"))))
```
---
    ('compiled "gahb")

### a let inside a closure made inside a let keeps the outer let's name

The closure is outlined with the outer let's renamed local as a
parameter, and compiled after; its own let is renamed then, and the name
it is given is not that parameter's.

```x
(def %fc-nest
  (fn (_ l)
    (let ((s (first l)))
      (def go (fn (_ pos) (let ((st pos)) (list s st))))
      (go 0))))
(def %fc-e (compile-fn! (lit %fc-nest) %fc-nest))
(write (list (%fc-e state) (%fc-nest (list "ab"))))
```
---
    ('compiled ("ab" 0))

### an apply of a compiled closure makes the tail call it leaves

```x
(write (list (apply %fc-ping (list 1000000 0)) (List map (fn (_ n) (%fc-pong n 0)) (list 0 1 2 3))))
```
---
    (1500000 (0 2 3 5))

### a tail call inside a guard is made inside it

```x
(def %fc-raiser (fn (_ x) (if (int= x 0) (error "zero") x)))
(def %fc-guarded (fn (_ x) (guard (e (lit caught)) (%fc-raiser x))))
(def %fc-e (compile-fn! (lit %fc-guarded) %fc-guarded))
(write (list (%fc-e state) (%fc-guarded 0) (%fc-guarded 4)))
```
---
    ('compiled 'caught 4)

### a tail call of an interpreted closure, and back

```x
(def %fc-even? (fn (_ n) (if (int= n 0) #t (%fc-odd? (int- n 1)))))
(def %fc-odd? (fn (_ n) (if (int= n 0) #f (%fc-even? (int- n 1)))))
(def %fc-e (compile-fn! (lit %fc-even?) %fc-even?))
(write (list (%fc-e state) (%fc-even? 1000001) (%fc-odd? 1000001)))
```
---
    ('compiled #f #t)

### a call not in tail position answers its value to the code after it

```x
(def %fc-inc (fn (_ n) (int+ n 1)))
(def %fc-twice (fn (_ n) (int+ (%fc-inc n) (%fc-inc n))))
(def %fc-e (compile-fn! (lit %fc-twice) %fc-twice))
(write (list (%fc-e state) (%fc-twice 4)))
```
---
    ('compiled 10)

## a module's own closures

### compile-module! compiles the closures a module defines, not those it imports

fcm/two imports one-sum from fcm/one and defines two-f; only two-f is its own.

```x
(import x/tool/fn-compile compile-module! compile-root!)
(import-path! "tests/x/fixtures/fncompile")
(import fcm/two two-f)
(def %fc-ms (compile-module! (lit fcm/two)))
(write (list (List map (fn (_ e) (e name)) %fc-ms) (List map (fn (_ e) (e state)) %fc-ms)
             (two-f 3) (Fn label two-f) (Fn label (eval (lit one-sum) (Module env (lit fcm/one))))))
```
---
    (('two-f) ('compiled) 20 'prim 'fn)

### compile-root! compiles every loaded module under a root, each closure once

Under the fixture root, fcm/one's two closures are left; a number is no
closure, and two-f, compiled already, is not compiled again.  The root's
hot closures are compiled too: str=?, %rev-onto, %fold-go and %tab-find!.

```x
(def %fc-rs (compile-root! "tests/x/fixtures/fncompile"))
(write (list (List sort (fn (_ a b) (Str8 <? (symbol->str a) (symbol->str b)))
               (List map (fn (_ e) (e name)) %fc-rs))
             (List map (fn (_ e) (e state)) %fc-rs)
             (two-f 3) (compile-root! "tests/x/fixtures/fncompile")))
```
---
    (('%fold-go '%rev-onto '%sq '%tab-find! 'one-sum 'str=?) ('compiled 'compiled 'compiled 'compiled 'compiled 'compiled) 20 ())

### compile-root! compiles a loaded module that says image-compiled, under any root

fcmk/lib is under another root, and its top level says
`(def image-compiled #t)`.

```x
(import-path! "tests/x/fixtures/fncompile-marked")
(import fcmk/lib lib-inc)
(def %fc-rk (compile-root! "tests/x/fixtures/fncompile"))
(write (list (List map (fn (_ e) (e name)) %fc-rk) (List map (fn (_ e) (e state)) %fc-rk)
             (lib-inc 4) (Fn label lib-inc)))
```
---
    (('lib-inc) ('compiled) 5 'prim)

### x/tui/screen says image-compiled, every closure of it compiles, and a frame renders as it did

A screen's render runs a call a cell, so an image built with
`(image compiled)` carries it compiled: no closure of it may be refused.

```x
(import x/tui/screen)
(def %fc-frame
  (fn (_ text)
    (def s (Screen make 3 12))
    (Screen render s)
    (Screen put s 0 0 text 0) (Screen put s 1 2 "link" 4) (Screen put s 2 0 "é 漢 x" 1)
    (Screen fill s 1 8 3 16)
    (Screen render s)))
(def %fc-before (list (%fc-frame "alpha") (%fc-frame "bravo")))
(def %fc-sc (compile-module! (lit x/tui/screen)))
(write (list (eval (lit image-compiled) (Module env (lit x/tui/screen)))
             (List filter (fn (_ e) (not (eq? (e state) (lit compiled)))) %fc-sc)
             (Fn label (eval (lit %sc-emit) (Module env (lit x/tui/screen))))
             (equal? %fc-before (list (%fc-frame "alpha") (%fc-frame "bravo")))))
```
---
    (#t () 'prim #t)

### x/tui/page says image-compiled, every closure of it compiles, and a page lays out as it did

Laying a page out runs a call a word, so an image built with
`(image compiled)` carries it compiled: no closure of it may be refused.
The pages here wrap a paragraph with a link, break a word wider than the
page, set a table, and expand tabs.

```x
(import x/tui/page)
(def %fc-pages
  (fn (_)
    (def lines (fn (_ p) (List map (fn (_ i) (Page line-text p i)) (List range 0 (Page count p)))))
    (list (lines (Page markdown (list (list (lit paragraph) (list "one two " (list (lit link) "x.md" () (list "three four")) " five six seven 中文 eight"))
                                      (list (lit paragraph) (list "abcdefghijklmnopqrstuvwxyz"))
                                      (list (lit table) #t (list () ()) (list (list (list "a") (list "b")) (list (list "one two three") (list "c")))))
                                12))
          (Page links (Page markdown (list (list (lit paragraph) (list "see " (list (lit link) "x.md" () (list "this one")) "."))) 8))
          (lines (Page text "a\tb\n\t中\tc\nplain" 10)))))
(def %fc-pg-before (%fc-pages))
(def %fc-pg (compile-module! (lit x/tui/page)))
(write (list (eval (lit image-compiled) (Module env (lit x/tui/page)))
             (List filter (fn (_ e) (not (eq? (e state) (lit compiled)))) %fc-pg)
             (Fn label (eval (lit %pg-wrap) (Module env (lit x/tui/page))))
             (equal? %fc-pg-before (%fc-pages))
             (List ref 2 %fc-pg-before)))
```
---
    (#t () 'prim #t ("a   b" "    中   c" "plain"))

### a module loaded by include, or not loaded, has no closures of its own

```x
(write (list (compile-module! (lit x/no/such)) (compile-module! (lit x/boot/module))))
```
---
    (() ())

## a state image

A call site's template holds the values of its call until the call returns,
and past that when the call is a tail call or raises out of its callee.  A
value there can be a Ptr to a string's bytes, which no image can name, so
every template is emptied before a state image is written.

### an image of compiled closures that passed Ptrs through their calls writes

The library (tests/x/fixtures/fncompile/image.x) compiles closures whose
calls return, tail-call and raise with a Ptr as an argument, and str=?, and
runs each.  The writer runs in a child, and the child prints its answer as one line.

```x
(do
  (import x/sys/posix)
  (def %fci-child (Sys fork))
  (when (= %fci-child 0)
    (Sys exec "/bin/sh"
      (list "-c"
        (Str append
          "d=$(mktemp -d) && sh tools/dev/image-build.sh"
          " tests/x/fixtures/fncompile/image.x $d/out > /dev/null 2>&1;"
          " l=$d/out/image.x.log; echo $(grep '^((' $l) $(grep -o 'unnameable: [0-9]*' $l)"
          " $(test -s $d/out/image.x.ximg && echo written); rm -rf \"$d\""))))
  (Sys wait %fci-child)
  ())
```
---
    (('compiled 'compiled 'compiled 'compiled 'compiled) 1 2 'caught #t #t) unnameable: 0 written

### the root's hot closures compile as an image loads, and a loaded image runs with them

compile-root! compiles str=?, %rev-onto, %fold-go and the class table's
lookup %tab-find!, which the boot files define in the root.  The compiler
calls them itself, so after a load they compile as the image loads; a
loaded image makes an instance of a class the library made, sends to it,
and uses each of them.

```x
(do
  (import x/sys/posix)
  (def %fch-child (Sys fork))
  (when (= %fch-child 0)
    (Sys exec "/bin/sh"
      (list "-c"
        (Str append
          "d=$(mktemp -d) && sh tools/dev/image-build.sh"
          " tests/x/fixtures/fncompile/root-hot.x $d/out > /dev/null 2>&1;"
          " { printf '(def %%IMG-PATH \"%s\")\\n' $d/out/root-hot.x.ximg; cat tools/dev/image-read.x;"
          " echo '(def o (new FchK x 5)) (write (list (List map (fn (_ e) (list (e name) (e state))) %fch-entries) (o pub) (o a4) (o pub) (str=? \"ab\" \"ab\") (str=? \"ab\" \"a\") (List reverse (list 1 2 3)) (List fold + 0 (list 1 2 3)) (Fn label str=?) (Fn label %tab-find!)))'; }"
          " | sh x.sh -q -l img 2>&1 | tail -1; rm -rf \"$d\""))))
  (Sys wait %fch-child)
  ())
```
---
    ((('%tab-find! 'compiled) ('%fold-go 'compiled) ('%rev-onto 'compiled) ('str=? 'compiled)) ('hid . 5) 4 ('hid . 5) #t #f (3 2 1) 6 'prim 'prim)


## called from another base

### a tail call the function makes, inside another call and alone, and an apply of it to a list, answer as they do here, in a fresh base and in a bounded one

```x
(import x/tool/fn-compile compile-fn!)
(import x/type/bounded-base)
(def %fc-same (fn (_ v) v))
(def %fc-tail (fn (_ v) (%fc-same v)))
(def %fc-e (compile-fn! (lit %fc-tail) %fc-tail))
(def %fc-words
  (fn (_ b)
    (b bind (lit alone) %fc-tail)
    (b bind (lit inside) (fn (_) (list (%fc-tail (list 7)))))
    (b bind (lit applied) (fn (_) (apply %fc-tail (list (lit (+ 1 2))))))
    (list (b eval (lit (alone 5))) (b eval (lit (inside))) (b eval (lit (applied))))))
(write (list (%fc-e state) (%fc-words (Base make)) (%fc-words (BoundedBase make)) (list (%fc-tail (list 7)))))
```
---
    ('compiled (5 ((7)) ('+ 1 2)) (5 ((7)) ('+ 1 2)) ((7)))
