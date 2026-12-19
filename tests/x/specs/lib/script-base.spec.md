# @no-seam-collect
<!-- A script base is a child base; core/sandbox.spec.md says why a file
     that makes one runs without seam collects. -->
# ScriptBase: a base for code that is not trusted
# @weight 2

(ScriptBase make) answers a fresh base whose every word has been written
over: a word a script gets checks what it is given, and every other word
of the base raises.

## what a script gets

### a form evaluates; the helpers the cases below use

`%sbs-said` answers what each form of a list raises or answers, and
`%sbs-all?` whether every form of a list raises one message.

```x
(do (import x/type/script-base)
  (def %sbs (ScriptBase make))
  (def %sbs-said (fn (_ forms) (List map (fn (_ f) (guard (e e) (%sbs eval f))) forms)))
  (def %sbs-all? (fn (self said forms) (match ((null? forms) #t) ((str=? said (guard (e e) (%sbs eval (first forms)))) (self said (rest forms))) (#t #f))))
  (%sbs eval (lit (+ 1 2))))
```
---
    3

### integers: more than two fold from the left, one alone is itself, or its negative under -

```x
(%sbs-said (lit ((+ 1 2 3) (+ 5) (- 5) (- 10 1 2) (* 2 3 4) (/ 7 2) (/ 100 5 2) (% 7 3) (& 12 10) (| 12 10) (^ 12 10) (~ 5) (<< 1 4) (>> 256 4))))
```
---
    (6 5 -5 7 24 3 10 1 8 14 6 -6 16 16)

### dividing by -1 is taken by hand

```x
(%sbs-said (lit ((/ 5 -1) (/ -5 -1) (% 7 -1))))
```
---
    (-5 5 0)

### < orders two integers; = answers for any two values

```x
(%sbs-said (lit ((< 1 2) (< 2 1) (= 3 3) (= 3 4) (= (lit a) (lit a)) (= 1 (lit a)) (eq? (lit a) (lit b)))))
```
---
    (#t #f #t #f #t #f #f)

### pairs, bytes and names

```x
(%sbs-said (lit ((first (pair 1 2)) (rest (pair 1 2)) (first (lit (9 8))) (bytes->str (pair 104 (pair 105 ()))) (bytes->str ()) (symbol->str (lit abc)))))
```
---
    (1 2 9 "hi" "" "abc")

### a function recurses, takes the rest of its arguments, and is applied

```x
(%sbs-said (lit (((fn (s n) (match ((= n 0) 1) (#t (* n (s (- n 1)))))) 5)
                 ((fn (s . r) r) 1 2 3)
                 (apply (fn (s a b) (+ a b)) (pair 1 (pair 2 ())))
                 (apply first (pair (pair 1 2) ())))))
```
---
    (120 (1 2 3) 3 1)

### a script's guard catches a word's refusal and its own error

```x
(%sbs-said (lit ((guard (e e) (first 5)) (guard (e (+ e 1)) (error 41)))))
```
---
    ("first: takes a pair" 42)

### a definition lasts from one form to the next

```x
(do (%sbs eval (lit (def twice (fn (_ n) (* 2 n)))))
    (%sbs eval (lit (twice 21))))
```
---
    42

### eval takes one form

```x
(%sbs-said (lit ((eval (lit (+ 1 2))) (eval (pair (lit first) (pair (lit (lit (9 8))) ()))))))
```
---
    (3 9)

## what a word refuses

Each raises a string a script's guard catches, and the caller's.

### first and rest take a pair

```x
(list (%sbs-all? "first: takes a pair" (lit ((first ()) (first 5) (first "s") (first (lit a)) (first (fn (s) s)) (first first) (first) (first (pair 1 2) 3))))
      (%sbs-all? "rest: takes a pair" (lit ((rest ()) (rest 5) (rest "s") (rest (fn (s) s)) (rest first)))))
```
---
    (#t #t)

### pair, eq? and same? take two values

```x
(list (%sbs-all? "pair: takes two values" (lit ((pair) (pair 1) (pair 1 2 3))))
      (%sbs-all? "eq?: takes two values" (lit ((eq?) (eq? 1))))
      (%sbs-all? "same?: takes two values" (lit ((same? 1)))))
```
---
    (#t #t #t)

### the integer words take integers

```x
(list (%sbs-all? "+: takes integers" (lit ((+) (+ 1 "a") (+ 1 ()) (+ (lit a) 1) (+ 1 (fn (s) s)) (+ 1 2 "a"))))
      (%sbs-all? "-: takes integers" (lit ((- "a"))))
      (%sbs-all? "*: takes integers" (lit ((* () ()))))
      (%sbs-all? "&: takes integers" (lit ((& 1 ()))))
      (%sbs-all? "~: takes an integer" (lit ((~) (~ "a") (~ 1 2)))))
```
---
    (#t #t #t #t #t)

### / and % refuse a zero, written or worked out, and one integer alone

```x
(list (%sbs-all? "/: takes integers, and no zero to divide by" (lit ((/ 1 0) (/ 1 (- 5 5)) (/ 100 5 0) (/ "a" 1) (/ 5) (/))))
      (%sbs-all? "%: takes integers, and no zero to divide by" (lit ((% 1 0) (% 1 (- 5 5)) (% 5) (%)))))
```
---
    (#t #t)

### a shift takes a count from 0 to one under the bits of a word

```x
(list (%sbs-all? "<<: takes an integer and a count of bits within a word"
        (list (lit (<< 1 -1)) (lit (<< 1 100000)) (lit (<< 1 "a")) (lit (<< 1)) (list (lit <<) 1 (* 8 %word-size))))
      (%sbs-all? ">>: takes an integer and a count of bits within a word" (list (lit (>> 1 "a")) (list (lit >>) 1 (* 8 %word-size))))
      (%sbs eval (list (lit >>) 1 (- (* 8 %word-size) 1))))
```
---
    (#t #t 0)

### < takes two integers; = takes two values

```x
(list (%sbs-all? "<: takes two integers" (lit ((< 1 "a") (< () ()) (< 1) (< 1 2 3))))
      (%sbs-all? "=: takes two values" (lit ((=) (= 1) (= 1 2 3)))))
```
---
    (#t #t)

### apply takes a callable and a list that ends

```x
(%sbs-all? "apply: takes a callable and a list" (lit ((apply) (apply 5 (lit (1))) (apply first 5) (apply first (lit (1 . 2))))))
```
---
    #t

### bytes->str takes a list of bytes; symbol->str a symbol

```x
(list (%sbs-all? "bytes->str: takes a list of bytes" (lit ((bytes->str 5) (bytes->str "s") (bytes->str (lit (a))) (bytes->str (lit (1 . 2))) (bytes->str (lit (-1))) (bytes->str (lit (256))))))
      (%sbs-all? "symbol->str: takes a symbol" (lit ((symbol->str 5) (symbol->str ()) (symbol->str "s")))))
```
---
    (#t #t)

### error takes one value

```x
(list (%sbs-all? "error: takes one value" (lit ((error) (error 1 2))))
      (%sbs-said (lit ((error 5) (error "x")))))
```
---
    (#t (5 "x"))

### def and set! take a name and a value

```x
(list (%sbs-all? "def: takes a name and a value" (lit ((def) (def x) (def 5 1) (def "a" 1) (def x 1 2) (def x 1 . 5))))
      (%sbs-all? "set!: takes a name and a value" (lit ((set!) (set! 5 1)))))
```
---
    (#t #t)

### fn takes a list of names, then forms

```x
(%sbs-all? "fn: takes a list of names, then forms" (lit ((fn) (fn 5) (fn . 5) ((fn 5 6) 1) (fn (s . 5) 1) (fn (s 5) 1) (fn "s" 1) (fn (s) . 5))))
```
---
    #t

### match takes clauses of two; guard a name, a handler and a form; %seq forms; lit and eval one form

```x
(list (%sbs-all? "match: takes clauses, each a test and a form" (lit ((match 5) (match (5)) (match (#t)) (match (#t . 5)) (match (#t 1 2)) (match ((= 1 1) 2) . 5))))
      (%sbs-all? "guard: takes (NAME HANDLER) and a form" (lit ((guard) (guard 5) (guard (e) 1) (guard 5 (error "x")) (guard (e e)) (guard (e e . 5) 1))))
      (%sbs-all? "%seq: takes forms" (lit ((%seq 1 . 2))))
      (%sbs-all? "lit: takes one form" (lit ((lit) (lit a b) (lit . 5) (lit a . 5))))
      (%sbs-all? "eval: takes one form" (lit ((eval) (eval (lit x) 5) (eval 5 6)))))
```
---
    (#t #t #t #t #t)

## what a script does not get

### the base, operatives, continuations and a second argument to eval

```x
(%sbs-said (lit ((%base) (first (first (%base))) (op (a) e a) (wrap 5) (unwrap first) (atomic 5) (call/cc (fn (s k) (k 1))) (%cc-invoke 5) (eval! 5) (tail-eval 5) (eval (lit (%base))))))
```
---
    ("%base: not a script's word" "%base: not a script's word" "op: not a script's word" "wrap: not a script's word" "unwrap: not a script's word" "atomic: not a script's word" "call/cc: not a script's word" "%cc-invoke: not a script's word" "eval!: not a script's word" "tail-eval: not a script's word" "%base: not a script's word")

### every word of a fresh base that is not a script's is refused by its name

The names are read from a fresh base's own environment, so a word a later
engine adds is counted here.  The answer is the names that were not
refused.

```x
(do (import x/type/base)
  (def %sbs-gets (lit ("#t" "#f" "pair" "first" "rest" "eq?" "same?" "+" "-" "*" "/" "%" "&" "|" "^" "~" "<<" ">>" "<" "=" "apply" "bytes->str" "symbol->str" "error" "lit" "def" "set!" "fn" "match" "guard" "%seq" "eval")))
  (def %sbs-in? (fn (self s l) (match ((null? l) #f) ((str=? s (first l)) #t) (#t (self s (rest l))))))
  (def %sbs-names
    (fn (self env acc)
      (match ((null? env) acc)
             ((match ((null? (first env)) #f) (#t (symbol? (first env)))) (pair (first env) acc))
             (#t (self (rest env) (self (first env) acc))))))
  (def %sbs-kept
    (fn (self names acc)
      (match ((null? names) acc)
             ((%sbs-in? (symbol->str (first names)) %sbs-gets) (self (rest names) acc))
             ((str=? (guard (e e) (%sbs eval (list (first names)))) (Str8 append (symbol->str (first names)) ": not a script's word")) (self (rest names) acc))
             (#t (self (rest names) (pair (symbol->str (first names)) acc))))))
  (def %sbs-all-names (%sbs-names ((Base make) cell (lit env)) ()))
  (list (%sbs-kept %sbs-all-names ()) (< (List length %sbs-gets) (List length %sbs-all-names))))
```
---
    (() #t)

## steps

### a function a script made counts one step a call

```x
(do (%sbs eval (lit (def down (fn (s n) (match ((= n 0) 0) (#t (s (- n 1))))))))
    (%sbs steps! 10)
    (list (%sbs eval (lit (down 3))) (%sbs steps)))
```
---
    (0 6)

### past its steps a call raises, to the script's guard and then to the caller's

```x
(do (%sbs steps! 100)
    (list (guard (e e) (%sbs eval (lit ((fn (again) (again))))))
          (%sbs steps)
          (do (%sbs steps! 50) (guard (e e) (%sbs eval (lit ((fn (again) (guard (e (again)) (again))))))))
          (guard (e e) (%sbs eval (lit (down 1))))
          (%sbs eval (lit (+ 1 2)))))
```
---
    ("script: out of steps" 0 "script: out of steps" "script: out of steps" 3)

### nil lifts the limit

```x
(do (%sbs steps! ())
    (list (%sbs eval (lit (down 1000))) (%sbs steps)))
```
---
    (0 ())

## the caller's words

### a value and a function bound in are a script's to use

```x
(do (%sbs bind (lit limit) 10)
    (%sbs bind (lit shout) (fn (_ v) (* v 2)))
    (%sbs eval (lit (shout (+ limit 11)))))
```
---
    42

### the words and what was bound outlast the caller's collects

```x
(do (import x/sys/gc)
    (Heap collect) (Heap collect)
    (list (%sbs eval (lit (shout (+ limit 11)))) (%sbs eval (lit (down 3))) (guard (e e) (%sbs eval (lit (first 5))))))
```
---
    (42 0 "first: takes a pair")

## apart from the caller and from each other

### a script's definition is not the caller's, and the caller's names are not a script's

```x
(do (%sbs eval (lit (def sbs-inner 5)))
    (list (guard (e (lit unbound)) sbs-inner)
          (guard (e (lit unbound)) (%sbs eval (lit List)))))
```
---
    ('unbound 'unbound)

### a script that writes over a word of its own base harms that base alone

```x
(do (def %sbs2 (ScriptBase make))
    (%sbs2 eval (lit (set! first 5)))
    (list (%sbs2 eval (lit first)) (%sbs eval (lit (first (pair 1 2)))) ((ScriptBase make) eval (lit (first (pair 1 2))))))
```
---
    (5 1 1)
