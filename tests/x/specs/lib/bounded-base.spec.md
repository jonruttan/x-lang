# @no-seam-collect
# @requires native/jit
<!-- A bounded base is a child base; core/sandbox.spec.md says why a file
     that makes one runs without seam collects. -->
# BoundedBase: a base for code that is not trusted
# @weight 2

(BoundedBase make) answers a fresh base whose every word has been written
over: a word a script gets checks what it is given, and every other word
of the base raises.

## what a script gets

### a form evaluates; the helpers the cases below use

`%bbs-said` answers what each form of a list raises or answers, and
`%bbs-all?` whether every form of a list raises one message.

```x
(do (import x/type/bounded-base)
  (def %bbs (BoundedBase make))
  (def %bbs-said (fn (_ forms) (List map (fn (_ f) (guard (e e) (%bbs eval f))) forms)))
  (def %bbs-all? (fn (self said forms) (match ((null? forms) #t) ((str=? said (guard (e e) (%bbs eval (first forms)))) (self said (rest forms))) (#t #f))))
  (%bbs eval (lit (+ 1 2))))
```
---
    3

### integers: more than two fold from the left, one alone is itself, or its negative under -

```x
(%bbs-said (lit ((+ 1 2 3) (+ 5) (- 5) (- 10 1 2) (* 2 3 4) (/ 7 2) (/ 100 5 2) (% 7 3) (& 12 10) (| 12 10) (^ 12 10) (~ 5) (<< 1 4) (>> 256 4))))
```
---
    (6 5 -5 7 24 3 10 1 8 14 6 -6 16 16)

### dividing by -1 is taken by hand

```x
(%bbs-said (lit ((/ 5 -1) (/ -5 -1) (% 7 -1))))
```
---
    (-5 5 0)

### < orders two integers; = answers for any two values

```x
(%bbs-said (lit ((< 1 2) (< 2 1) (= 3 3) (= 3 4) (= (lit a) (lit a)) (= 1 (lit a)) (eq? (lit a) (lit b)))))
```
---
    (#t #f #t #f #t #f #f)

### pairs, bytes and names

```x
(%bbs-said (lit ((first (pair 1 2)) (rest (pair 1 2)) (first (lit (9 8))) (bytes->str (pair 104 (pair 105 ()))) (bytes->str ()) (symbol->str (lit abc)))))
```
---
    (1 2 9 "hi" "" "abc")

### a function recurses, takes the rest of its arguments, and is applied

```x
(%bbs-said (lit (((fn (s n) (match ((= n 0) 1) (#t (* n (s (- n 1)))))) 5)
                 ((fn (s . r) r) 1 2 3)
                 (apply (fn (s a b) (+ a b)) (pair 1 (pair 2 ())))
                 (apply first (pair (pair 1 2) ())))))
```
---
    (120 (1 2 3) 3 1)

### a script's guard catches a word's refusal and its own error

```x
(%bbs-said (lit ((guard (e e) (first 5)) (guard (e (+ e 1)) (error 41)))))
```
---
    ("first: takes a pair" 42)

### a definition lasts from one form to the next

```x
(do (%bbs eval (lit (def twice (fn (_ n) (* 2 n)))))
    (%bbs eval (lit (twice 21))))
```
---
    42

### eval takes one form

```x
(%bbs-said (lit ((eval (lit (+ 1 2))) (eval (pair (lit first) (pair (lit (lit (9 8))) ()))))))
```
---
    (3 9)

## what a word refuses

Each raises a string a script's guard catches, and the caller's.

### first and rest take a pair

```x
(list (%bbs-all? "first: takes a pair" (lit ((first ()) (first 5) (first "s") (first (lit a)) (first (fn (s) s)) (first first) (first) (first (pair 1 2) 3))))
      (%bbs-all? "rest: takes a pair" (lit ((rest ()) (rest 5) (rest "s") (rest (fn (s) s)) (rest first)))))
```
---
    (#t #t)

### pair, eq? and same? take two values

```x
(list (%bbs-all? "pair: takes two values" (lit ((pair) (pair 1) (pair 1 2 3))))
      (%bbs-all? "eq?: takes two values" (lit ((eq?) (eq? 1))))
      (%bbs-all? "same?: takes two values" (lit ((same? 1)))))
```
---
    (#t #t #t)

### the integer words take integers

```x
(list (%bbs-all? "+: takes integers" (lit ((+) (+ 1 "a") (+ 1 ()) (+ (lit a) 1) (+ 1 (fn (s) s)) (+ 1 2 "a"))))
      (%bbs-all? "-: takes integers" (lit ((- "a"))))
      (%bbs-all? "*: takes integers" (lit ((* () ()))))
      (%bbs-all? "&: takes integers" (lit ((& 1 ()))))
      (%bbs-all? "~: takes an integer" (lit ((~) (~ "a") (~ 1 2)))))
```
---
    (#t #t #t #t #t)

### / and % refuse a zero, written or worked out, and one integer alone

```x
(list (%bbs-all? "/: takes integers, and no zero to divide by" (lit ((/ 1 0) (/ 1 (- 5 5)) (/ 100 5 0) (/ "a" 1) (/ 5) (/))))
      (%bbs-all? "%: takes integers, and no zero to divide by" (lit ((% 1 0) (% 1 (- 5 5)) (% 5) (%)))))
```
---
    (#t #t)

### a shift takes a count from 0 to one under the bits of a word

```x
(list (%bbs-all? "<<: takes an integer and a count of bits within a word"
        (list (lit (<< 1 -1)) (lit (<< 1 100000)) (lit (<< 1 "a")) (lit (<< 1)) (list (lit <<) 1 (* 8 %word-size))))
      (%bbs-all? ">>: takes an integer and a count of bits within a word" (list (lit (>> 1 "a")) (list (lit >>) 1 (* 8 %word-size))))
      (%bbs eval (list (lit >>) 1 (- (* 8 %word-size) 1))))
```
---
    (#t #t 0)

### < takes two integers; = takes two values

```x
(list (%bbs-all? "<: takes two integers" (lit ((< 1 "a") (< () ()) (< 1) (< 1 2 3))))
      (%bbs-all? "=: takes two values" (lit ((=) (= 1) (= 1 2 3)))))
```
---
    (#t #t)

### apply takes a callable and a list that ends

```x
(%bbs-all? "apply: takes a callable and a list" (lit ((apply) (apply 5 (lit (1))) (apply first 5) (apply first (lit (1 . 2))))))
```
---
    #t

### bytes->str takes a list of bytes; symbol->str a symbol

```x
(list (%bbs-all? "bytes->str: takes a list of bytes" (lit ((bytes->str 5) (bytes->str "s") (bytes->str (lit (a))) (bytes->str (lit (1 . 2))) (bytes->str (lit (-1))) (bytes->str (lit (256))))))
      (%bbs-all? "symbol->str: takes a symbol" (lit ((symbol->str 5) (symbol->str ()) (symbol->str "s")))))
```
---
    (#t #t)

### error takes one value

```x
(list (%bbs-all? "error: takes one value" (lit ((error) (error 1 2))))
      (%bbs-said (lit ((error 5) (error "x")))))
```
---
    (#t (5 "x"))

### def and set! take a name and a value

```x
(list (%bbs-all? "def: takes a name and a value" (lit ((def) (def x) (def 5 1) (def "a" 1) (def x 1 2) (def x 1 . 5))))
      (%bbs-all? "set!: takes a name and a value" (lit ((set!) (set! 5 1)))))
```
---
    (#t #t)

### fn takes a list of names, then forms

```x
(%bbs-all? "fn: takes a list of names, then forms" (lit ((fn) (fn 5) (fn . 5) ((fn 5 6) 1) (fn (s . 5) 1) (fn (s 5) 1) (fn "s" 1) (fn (s) . 5))))
```
---
    #t

### match takes clauses of two; guard a name, a handler and a form; %seq forms; lit and eval one form

```x
(list (%bbs-all? "match: takes clauses, each a test and a form" (lit ((match 5) (match (5)) (match (#t)) (match (#t . 5)) (match (#t 1 2)) (match ((= 1 1) 2) . 5))))
      (%bbs-all? "guard: takes (NAME HANDLER) and a form" (lit ((guard) (guard 5) (guard (e) 1) (guard 5 (error "x")) (guard (e e)) (guard (e e . 5) 1))))
      (%bbs-all? "%seq: takes forms" (lit ((%seq 1 . 2))))
      (%bbs-all? "lit: takes one form" (lit ((lit) (lit a b) (lit . 5) (lit a . 5))))
      (%bbs-all? "eval: takes one form" (lit ((eval) (eval (lit x) 5) (eval 5 6)))))
```
---
    (#t #t #t #t #t)

## what a script does not get

### the base, operatives, continuations and a second argument to eval

```x
(%bbs-said (lit ((%base) (first (first (%base))) (op (a) e a) (wrap 5) (unwrap first) (atomic 5) (call/cc (fn (s k) (k 1))) (%cc-invoke 5) (eval! 5) (tail-eval 5) (eval (lit (%base))))))
```
---
    ("%base: not a bounded base's word" "%base: not a bounded base's word" "op: not a bounded base's word" "wrap: not a bounded base's word" "unwrap: not a bounded base's word" "atomic: not a bounded base's word" "call/cc: not a bounded base's word" "%cc-invoke: not a bounded base's word" "eval!: not a bounded base's word" "tail-eval: not a bounded base's word" "%base: not a bounded base's word")

### every word of a fresh base that is not a script's is refused by its name

The names are read from a fresh base's own environment, so a word a later
engine adds is counted here.  The answer is the names that were not
refused.

```x
(do (import x/type/base)
  (def %bbs-gets (lit ("#t" "#f" "pair" "first" "rest" "eq?" "same?" "+" "-" "*" "/" "%" "&" "|" "^" "~" "<<" ">>" "<" "=" "apply" "bytes->str" "symbol->str" "error" "lit" "def" "set!" "fn" "match" "guard" "%seq" "eval")))
  (def %bbs-in? (fn (self s l) (match ((null? l) #f) ((str=? s (first l)) #t) (#t (self s (rest l))))))
  (def %bbs-names
    (fn (self env acc)
      (match ((null? env) acc)
             ((match ((null? (first env)) #f) (#t (symbol? (first env)))) (pair (first env) acc))
             (#t (self (rest env) (self (first env) acc))))))
  (def %bbs-kept
    (fn (self names acc)
      (match ((null? names) acc)
             ((%bbs-in? (symbol->str (first names)) %bbs-gets) (self (rest names) acc))
             ((str=? (guard (e e) (%bbs eval (list (first names)))) (Str8 append (symbol->str (first names)) ": not a bounded base's word")) (self (rest names) acc))
             (#t (self (rest names) (pair (symbol->str (first names)) acc))))))
  (def %bbs-all-names (%bbs-names ((Base make) cell (lit env)) ()))
  (list (%bbs-kept %bbs-all-names ()) (< (List length %bbs-gets) (List length %bbs-all-names))))
```
---
    (() #t)

## steps

### a function a script made counts one step a call

```x
(do (%bbs eval (lit (def down (fn (s n) (match ((= n 0) 0) (#t (s (- n 1))))))))
    (%bbs steps! 10)
    (list (%bbs eval (lit (down 3))) (%bbs steps)))
```
---
    (0 6)

### past its steps a call raises, to the script's guard and then to the caller's

```x
(do (%bbs steps! 100)
    (list (guard (e e) (%bbs eval (lit ((fn (again) (again))))))
          (%bbs steps)
          (do (%bbs steps! 50) (guard (e e) (%bbs eval (lit ((fn (again) (guard (e (again)) (again))))))))
          (guard (e e) (%bbs eval (lit (down 1))))
          (%bbs eval (lit (+ 1 2)))))
```
---
    ("bounded base: out of steps" 0 "bounded base: out of steps" "bounded base: out of steps" 3)

### nil lifts the limit

```x
(do (%bbs steps! ())
    (list (%bbs eval (lit (down 1000))) (%bbs steps)))
```
---
    (0 ())

## the caller's words

### a value and a function bound in are a script's to use

```x
(do (%bbs bind (lit limit) 10)
    (%bbs bind (lit shout) (fn (_ v) (* v 2)))
    (%bbs eval (lit (shout (+ limit 11)))))
```
---
    42

### the words and what was bound outlast the caller's collects

```x
(do (import x/sys/gc)
    (Heap collect) (Heap collect)
    (list (%bbs eval (lit (shout (+ limit 11)))) (%bbs eval (lit (down 3))) (guard (e e) (%bbs eval (lit (first 5))))))
```
---
    (42 0 "first: takes a pair")

## calling a value

Every value can be called, and the call runs a method of its class, or
the engine's own handler for its type.  In a bounded base only a function
can be called.

### a value a script writes, makes or is given raises when called

```x
(do (%bbs bind (lit word) "abc")
    (%bbs-all? "bounded base: only a function can be called"
      (lit (("abc" length) ("abc" 0) (5) ((pair 1 2) 0) ((symbol->str (lit a)) 100000000) (word (lit length))))))
```
---
    #t

### a script's guard catches it

```x
(%bbs eval (lit (guard (e e) ("abc" length))))
```
---
    "bounded base: only a function can be called"

### a function a script hands a word of the caller's is still the script's

```x
(do (%bbs bind (lit with-zz) (fn (_ f) (f "zz")))
    (%bbs-said (lit ((with-zz (fn (_ s) s)) (with-zz (fn (_ s) (s (lit length))))))))
```
---
    ("zz" "bounded base: only a function can be called")

### a word of the caller's calls methods, and makes values of the caller's types

```x
(do (%bbs bind (lit bang) (fn (_ s) (Str8 append s "!")))
    (%bbs bind (lit zeros) (fn (_ n) (Vector make n 0)))
    (%bbs-said (lit ((bang "ab") (zeros 2)))))
```
---
    ("ab!" #(0 0))

## apart from the caller and from each other

### a script's definition is not the caller's, and the caller's names are not a script's

```x
(do (%bbs eval (lit (def bbs-inner 5)))
    (list (guard (e (lit unbound)) bbs-inner)
          (guard (e (lit unbound)) (%bbs eval (lit List)))))
```
---
    ('unbound 'unbound)

### a script that writes over a word of its own base harms that base alone

```x
(do (def %bbs2 (BoundedBase make))
    (%bbs2 eval (lit (set! first 5)))
    (list (%bbs2 eval (lit first)) (%bbs eval (lit (first (pair 1 2)))) ((BoundedBase make) eval (lit (first (pair 1 2))))))
```
---
    (5 1 1)
