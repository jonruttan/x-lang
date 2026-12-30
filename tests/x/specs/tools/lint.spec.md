# @lib ../tests/x/lib/lint.x
# @weight 2

## lint: AST walking

### detects undefined symbol reference

```x
(do
  (def %result (lint-forms (list (list '+ 'x 1)) () ()))
  (def %undef (lint-undefined (first %result) (first (rest %result))))
  (display (lint-has? "x" %undef)))
```
---
    #t

### defined symbol is not flagged undefined

```x
(do
  (def %forms (list (list 'def 'x 1) 'x))
  (def %result (lint-forms %forms () ()))
  (def %undef (lint-undefined (first %result) (first (rest %result))))
  (display (null? %undef)))
```
---
    #t

### detects unused definition

```x
(do
  (def %forms (list (list 'def 'x 1)))
  (def %result (lint-forms %forms () ()))
  (def %unused (lint-unused (first %result) (first (rest %result)) ()))
  (display (lint-has? "x" %unused)))
```
---
    #t

### %-prefixed names are not flagged unused

```x
(do
  (def %forms (list (list 'def '%internal 1)))
  (def %result (lint-forms %forms () ()))
  (def %unused (lint-unused (first %result) (first (rest %result)) ()))
  (display (null? %unused)))
```
---
    #t

## lint: first/rest argument check

### flags first applied to a quoted non-list

```x
(do
  (def %r (lint-forms (list (list 'first (list 'lit 'sym))) () ()))
  (display (null? (lint-first-rest %r))))
```
---
    #f

### does not flag first applied to a variable

```x
(do
  (def %r (lint-forms (list (list 'first 'xs)) () ()))
  (display (null? (lint-first-rest %r))))
```
---
    #t

### does not flag rest applied to a quoted list

```x
(do
  (def %r (lint-forms (list (list 'rest (list 'lit (list 1 2)))) () ()))
  (display (null? (lint-first-rest %r))))
```
---
    #t

## lint: tail-position def leak check

### flags a def inside a tail-position do

```x
(do
  (def %f (list 'fn (list '_ 'x)
            (list 'do (list 'def 'y 1) 'x)))
  (def %r (lint-forms (list %f) () ()))
  (display (lint-has? "y" (lint-leaks %r))))
```
---
    #t

### does not flag a non-tail def (it binds locally)

```x
(do
  (def %f (list 'fn (list '_ 'x)
            (list 'def 'y 1) 'x))
  (def %r (lint-forms (list %f) () ()))
  (display (null? (lint-leaks %r))))
```
---
    #t

### flags a def inside a tail if-branch

```x
(do
  (def %f (list 'fn (list '_ 'x)
            (list 'if 'c
              (list 'do (list 'def 'z 1) 2) 3)))
  (def %r (lint-forms (list %f) () ()))
  (display (lint-has? "z" (lint-leaks %r))))
```
---
    #t

## lint: pedantic checks (arity / non-callable / duplicate def)

### flags a call with the wrong number of arguments

```x
(do
  (def %fs (list
    (list 'def 'f (list 'fn (list '_ 'x 'y) 'x))
    (list 'f 1)))
  (def %r (lint-forms %fs () ()))
  (display (lint-has? "f" (lint-warnings-of "arity" %r))))
```
---
    #t

### does not flag a correct-arity call

```x
(do
  (def %fs (list
    (list 'def 'f (list 'fn (list '_ 'x) 'x))
    (list 'f 1)))
  (def %r (lint-forms %fs () ()))
  (display (null? (lint-warnings-of "arity" %r))))
```
---
    #t

### flags calling a non-callable '... head

```x
(do
  (def %r (lint-forms (list (list (list 'lit 'g) 1)) () ()))
  (display (null? (lint-warnings-of "call-nonfn" %r))))
```
---
    #f

### flags a duplicate top-level def

```x
(do
  (def %r (lint-forms (list (list 'def 'a 1) (list 'def 'a 2)) () ()))
  (display (lint-has? "a" (lint-warnings-of "dup-def" %r))))
```
---
    #t

## lint: pedantic checks (lexical shadow / malformed)

### flags a lexical shadow (inner binding hides an outer local)

```x
(do
  (def %r (lint-forms (list '(def f (fn (_ x) (fn (_ x) x)))) () ()))
  (display (lint-has? "x" (lint-warnings-of "shadow" %r))))
```
---
    #t

### flags a let-binding that shadows a param

```x
(do
  (def %r (lint-forms (list '(def f (fn (_ x) (let ((x 1)) x)))) () ()))
  (display (lint-has? "x" (lint-warnings-of "shadow" %r))))
```
---
    #t

### does not flag shadowing a global (de-noised)

```x
(do
  (def %r (lint-forms (list '(def f (fn (_ list) list))) () ()))
  (display (null? (lint-warnings-of "shadow" %r))))
```
---
    #t

### does not flag the rebind idiom (init mentions the shadowed name)

```x
(do
  (def %r (lint-forms (list '(def f (fn (_ lst) (let ((lst (rest lst))) lst)))) () ()))
  (display (null? (lint-warnings-of "shadow" %r))))
```
---
    #t

### does not flag self/_ shadows (conventional self slots)

```x
(do
  (def %r (lint-forms (list '(def f (fn (self x) (fn (self y) (self y))))) () ()))
  (display (null? (lint-warnings-of "shadow" %r))))
```
---
    #t

### flags a malformed if (missing branches)

```x
(do
  (def %r (lint-forms (list (list 'if 'c)) () ()))
  (display (null? (lint-warnings-of "malformed" %r))))
```
---
    #f

### does not flag a well-formed if

```x
(do
  (def %r (lint-forms (list (list 'if 'c 1 2)) () ()))
  (display (null? (lint-warnings-of "malformed" %r))))
```
---
    #t

## lint: a local named after a construct

### a parameter named op that is called is a call, not the op construct

```x
(do
  (def %forms (list (lit (def f (fn (_ op v) (op v))))))
  (def %result (lint-forms %forms () ()))
  (def %undef (lint-undefined (first %result) (first (rest %result))))
  (display (if (null? %undef) (null? (lint-warnings-of "malformed" %result)) #f)))
```
---
    #t

### a let variable named first that is called is a call

```x
(do
  (def %forms (list (lit (def g (fn (_ v) (let ((first (fn (_ x) x))) (first v)))))))
  (def %result (lint-forms %forms () ()))
  (def %undef (lint-undefined (first %result) (first (rest %result))))
  (display (null? %undef)))
```
---
    #t

## lint: pedantic checks (match clause body)

A match clause evaluates ONE body expression; anything after it is dead code
and the miss is silent (#163). Every hit wants a do-wrap, so there is no
allowlist. The warning name is the clause test's head symbol (atom tests
render whole; the writer is hijacked by the walk for lists and symbols).

### flags a match clause with more than one body expression

```x
(do
  (def %r (lint-forms (list (list 'match (list #t 1 2))) () ()))
  (display (lint-has? "#t" (lint-warnings-of "match-multi" %r))))
```
---
    #t

### the warning names a compound test by its head

```x
(do
  (def %r (lint-forms (list (list 'match (list (list 'null? 'v) 1 2))) () ()))
  (display (lint-has? "null?" (lint-warnings-of "match-multi" %r))))
```
---
    #t

### a do-wrapped clause body is clean

```x
(do
  (def %r (lint-forms (list (list 'match (list #t (list 'do 1 2)))) () ()))
  (display (null? (lint-warnings-of "match-multi" %r))))
```
---
    #t

### a single-expression clause body is clean

```x
(do
  (def %r (lint-forms (list (list 'match (list #t 1))) () ()))
  (display (null? (lint-warnings-of "match-multi" %r))))
```
---
    #t

## lint: value-call dispatch (the app surface)

A value call routes (Subject selector args...) through class-call-handler:
the selector is a message name, not a variable reference. Without this the
apps -- class-call-heavy by style -- read every method spelling as
"Undefined". Subjects are recognised by resolving to a non-callable value;
locals and unbound heads keep plain call analysis.

### a selector after a non-callable subject is not a use

```x
(do
  (def %zsubject (pair 1 2))
  (def %r (lint-forms (list '(def f (fn (_ s) (%zsubject frobnicate s)))) () ()))
  (display (not (lint-has? "frobnicate" (first (rest %r))))))
```
---
    #t

### an operative static's argument is not a use

`(Type named STRING)` names a type; `named` is an operative static, so its
argument is a message, not a reference (the class says whether the selector
names an operative, through class-static-ref).

```x
(do
  (def %r (lint-forms (list '(def f (fn (_ s) (Type named STRING)))) () ()))
  (display (not (lint-has? "STRING" (first (rest %r))))))
```
---
    #t

### a procedure static's argument is still a use

```x
(do
  (def %r (lint-forms (list '(def f (fn (_ s) (Type name FROBNICATE)))) () ()))
  (display (lint-has? "FROBNICATE" (first (rest %r)))))
```
---
    #t

### an argument after a callable head is still a use

```x
(do
  (def %zfn (fn (_ a b) a))
  (def %r (lint-forms (list '(def g (fn (_ s) (%zfn frobwiggle s)))) () ()))
  (display (lint-has? "frobwiggle" (first (rest %r)))))
```
---
    #t

### method-ref's selector is not a use

```x
(do
  (def %r (lint-forms (list '(def h (fn (_ l) (method-ref %zsubject frobnicate)))) () ()))
  (display (not (lint-has? "frobnicate" (first (rest %r))))))
```
---
    #t

### a nil env-param op lints (the slot is legal; it once crashed the walk)

```x
(do
  (def %r (lint-forms (list '(def z (op () () (z)))) () ()))
  (display (null? (lint-undefined (first %r) (first (rest %r))))))
```
---
    #t

### the embedder contract name is known unbound-by-design

```x
(do
  (def %r (lint-forms (list '(def q (fn (_) (guard (_ "x") %install-root)))) () ()))
  (display (null? (lint-undefined (first %r) (first (rest %r))))))
```
---
    #t

## lint: false-positive regressions (found by hardening)

### does not flag a 0-arg fn (empty params) called with no args

```x
(do
  (def %fs (list
    (list 'def 'f (list 'fn () 1))
    (list 'f)))
  (def %r (lint-forms %fs () ()))
  (display (null? (lint-warnings-of "arity" %r))))
```
---
    #t

### does not flag a data list with a literal head (operative argument)

```x
(do
  (def %r (lint-forms (list (list 'foo (list "0" 0))) () ()))
  (display (null? (lint-warnings-of "call-nonfn" %r))))
```
---
    #t

## lint: unused locals (params / let-bindings)

### flags a trailing unused parameter

```x
(do
  (def %r (lint-forms (list '(def f (fn (_ x y) x))) () ()))
  (display (lint-has? "y" (lint-warnings-of "unused" %r))))
```
---
    #t

### does not flag a positional (non-trailing) unused parameter

```x
(do
  (def %r (lint-forms (list '(def f (fn (_ x y) y))) () ()))
  (display (null? (lint-warnings-of "unused" %r))))
```
---
    #t

### does not flag an unused rest parameter

```x
(do
  (def %r (lint-forms (list '(def f (fn (_ x . more) x))) () ()))
  (display (null? (lint-warnings-of "unused" %r))))
```
---
    #t

### does not flag _ (the ignore slot)

```x
(do
  (def %r (lint-forms (list '(def f (fn (_ x) x))) () ()))
  (display (null? (lint-warnings-of "unused" %r))))
```
---
    #t

### flags an unused let-binding

```x
(do
  (def %r (lint-forms (list '(let ((b 1) (c 2)) b)) () ()))
  (display (lint-has? "c" (lint-warnings-of "unused" %r))))
```
---
    #t

### does not flag a used let-binding

```x
(do
  (def %r (lint-forms (list '(let ((b 1) (c 2)) (foo b c))) () ()))
  (display (null? (lint-warnings-of "unused" %r))))
```
---
    #t

## lint: guard error var

### flags an unused guard error var

```x
(do
  (def %r (lint-forms (list '(guard (e 1) (foo))) () ()))
  (display (lint-has? "e" (lint-warnings-of "unused" %r))))
```
---
    #t

### does not flag an error var used in a later handler form

```x
(do
  (def %r (lint-forms (list '(guard (e (bar) (baz e)) (foo))) () ()))
  (display (null? (lint-warnings-of "unused" %r))))
```
---
    #t

## lint: uses the walk once missed

### a local read only inside a callback to a block selector is used

```x
(do
  (def %r (lint-forms (list '(def f (fn (_ xs) (def runs (list 1)) (List all? (fn (_ i) (List ref i runs)) xs)))) () ()))
  (display (null? (lint-warnings-of "unused" %r))))
```
---
    #t

### an unused local beside a block selector's callback is still flagged

```x
(do
  (def %r (lint-forms (list '(def f (fn (_ xs) (def dead 1) (List all? (fn (_ i) i) xs)))) () ()))
  (display (lint-warnings-of "unused" %r)))
```
---
    (dead)

### a match clause's body symbol is a use

```x
(do
  (def %r (lint-forms (list '(def f (fn (_ c) (def cube (+ c 1)) (match ((< c 0) 0) (#t cube))))) () ()))
  (display (null? (lint-warnings-of "unused" %r))))
```
---
    #t

### an unused local beside a match clause is still flagged

```x
(do
  (def %r (lint-forms (list '(def f (fn (_ c) (def dead 1) (match ((< c 0) 0) (#t c))))) () ()))
  (display (lint-warnings-of "unused" %r)))
```
---
    (dead)

### a name a module provides is used

```x
(do
  (def %r (lint-forms (list '(def-class Foo ()) '(def bar 1) '(provide m/foo Foo (global bar))) () ()))
  (display (lint-unused (first %r) (first (rest %r)) ())))
```
---
    ()

### a provide's module path is not a reference

```x
(do
  (def %r (lint-forms (list '(def bar 1) '(provide m/foo bar)) () ()))
  (display (lint-undefined (first %r) (first (rest %r)))))
```
---
    ()

### a definition the module does not provide is still unused

```x
(do
  (def %r (lint-forms (list '(def-class Foo ()) '(def baz 1) '(provide m/foo Foo)) () ()))
  (display (lint-unused (first %r) (first (rest %r)) ())))
```
---
    (baz)

### a fn's self slot named for the def it is bound to is no shadow

```x
(do
  (def %r (lint-forms (list '(def f (fn (_ n) (def go (fn (go i) (if (< i n) (go (+ i 1)) i))) (go 0)))) () ()))
  (display (null? (lint-warnings-of "shadow" %r))))
```
---
    #t

### a self slot hiding a different local is still a shadow

```x
(do
  (def %r (lint-forms (list '(def f (fn (_ go) (def g (fn (go i) i)) (g (go 0))))) () ()))
  (display (lint-warnings-of "shadow" %r)))
```
---
    (go)

### a parameter named like a sibling method is no shadow

```x
(do
  (def %r (lint-forms (list '(def-class Tabs () (method window (self k) k) (method add (self window) (window 0)))) () ()))
  (display (null? (lint-warnings-of "shadow" %r))))
```
---
    #t

### a loop helper's parameter its call fills with the outer name is no shadow

```x
(do
  (def %r (lint-forms (list '(def unfold (fn (_ pred g seed) (def go (fn (self seed acc) (if (pred seed) acc (self (g seed) (pair seed acc))))) (go seed ())))) () ()))
  (display (null? (lint-warnings-of "shadow" %r))))
```
---
    #t

### every call of the helper must pass the outer name

```x
(do
  (def %r (lint-forms (list '(def f (fn (_ which dirs) (def scan (fn (self which form dirs) (foo which form dirs))) (scan which 1 dirs) (scan 2 1 dirs)))) () ()))
  (display (lint-warnings-of "shadow" %r)))
```
---
    (which)

### a fn applied where it stands carries its call's names

```x
(do
  (def %r (lint-forms (list '(def f (fn (_ i n) ((fn (self i) (if (< i n) (self (+ i 1)) i)) i)))) () ()))
  (display (null? (lint-warnings-of "shadow" %r))))
```
---
    #t

### a parameter filled from another position still shadows

```x
(do
  (def %r (lint-forms (list '(def f (fn (_ i n) ((fn (self i k) (if (< k n) (self (+ i 1) (+ k 1)) i)) 0 i)))) () ()))
  (display (lint-warnings-of "shadow" %r)))
```
---
    (i)

### a helper fed something else still shadows

```x
(do
  (def %r (lint-forms (list '(def f (fn (_ seed) (def go (fn (self seed) seed)) (go (+ seed 1))))) () ()))
  (display (lint-warnings-of "shadow" %r)))
```
---
    (seed)

## lint: display-chain warning (#291)

### adjacent output calls in a sequence warn (advisory)

```x
(do
  (def %r (lint-forms (list '(def f (fn (_ x) (do (display "a") (display x) ())))) () ()))
  (display (lint-has? "display" (lint-warnings-of "display-chain" %r))))
```
---
    #t

### a lone display does not warn

```x
(do
  (def %r (lint-forms (list '(def g (fn (_ x) (do (display x) ())))) () ()))
  (display (null? (lint-warnings-of "display-chain" %r))))
```
---
    #t

## lint: multi-way ladder warning (docs/code-quality.md 1.1 / 1.2)

### a nested if chain on one variable warns, named NAME/ARMS

```x
(do
  (def %r (lint-forms (list '(def f (fn (_ c)
             (if (= c 40) 1 (if (= c 41) 2 (if (= c 42) 3 (if (= c 43) 4 0))))))) () ()))
  (display (lint-has? "f/4" (lint-warnings-of "ladder" %r))))
```
---
    #t

### a two-way if is not a ladder

```x
(do
  (def %r (lint-forms (list '(def g (fn (_ c) (if (= c 40) 1 0)))) () ()))
  (display (null? (lint-warnings-of "ladder" %r))))
```
---
    #t

### alternating variables are still a chain

Four ifs nested through their else branches are four arms of one decision
however the tests are spelled. This used to be exempt as a "decision
tree"; the exemption hid most of the chains in the corpus, because a
chain long enough to be worth reporting rarely tests one variable all
the way down.

```x
(do
  (def %r (lint-forms (list '(def h (fn (_ a b)
             (if (= a 1) 1 (if (= b 2) 2 (if (= a 3) 3 (if (= b 4) 4 0))))))) () ()))
  (display (lint-has? "h/4" (lint-warnings-of "ladder" %r))))
```
---
    #t

### a chain of string compares is a dispatch, and the subject-last spelling is recognised

A chain that compares one string against one name after another selects a
function by name.  That is a dispatch, and the advice is a class with the
names as its static methods (docs/code-quality.md 1.2), so the warning is
`dispatch`, at any size.

```x
(do
  (def %r (lint-forms (list '(def k (fn (_ n)
             (if (Str8 =? n "a") 1 (if (Str8 =? n "b") 2
             (if (Str8 =? n "c") 3 (if (Str8 =? n "d") 4 0))))))) () ()))
  (display (lint-has? "k/4" (lint-warnings-of "dispatch" %r))))
```
---
    #t

### a one-operand comparison does not crash the walk

`(first ())` is undefined (docs/spec.md) and segfaults, so every step down a
form goes through %ladder-at.  A malformed `(= c)` in an if test reaches the
operand accessors directly: with the unguarded `(first (rest (rest test)))`
this case segfaults the engine, so it is the regression that pins the fix.

```x
(do
  (def %r (lint-forms (list '(def q (fn (_ c) (if (= c) 1 0)))) () ()))
  (display (null? (lint-warnings-of "ladder" %r))))
```
---
    #t

### quoted data is not walked for ladders

Quoted data is not code, so a ladder cannot live there; the rest of the
linter skips `lit` too.

```x
(do
  (def %r (lint-forms (list '(def q (list 'def 'fn 'if))) () ()))
  (display (null? (lint-warnings-of "ladder" %r))))
```
---
    #t

### an inlined `or` over the same variable does not end the chain

`(if T1 #t T2)` on one variable still selects one arm of the same dispatch,
so the run continues through it.  Five arms, the middle one compound.

```x
(do
  (def %r (lint-forms (list '(def m (fn (_ n)
             (if (= n 1) 1
             (if (if (= n 2) #t (= n 3)) 2
             (if (= n 4) 3 (if (= n 5) 4 0))))))) () ()))
  (display (lint-has? "m/4" (lint-warnings-of "ladder" %r))))
```
---
    #t

### a compound over two different variables does not end the chain

It ends the KEYED chain, which is what decides whether the advice is a
class -- a dispatch needs every arm to be a name. The chain itself is still
three ifs deep.

```x
(do
  (def %r (lint-forms (list '(def p (fn (_ a b)
             (if (= a 1) 1
             (if (if (= a 2) #t (= b 3)) 2
             (if (= a 4) 3 0)))))) () ()))
  (display (lint-has? "p/3" (lint-warnings-of "ladder" %r))))
```
---
    #t

### a set! body is scanned, like a def body

`(set! NAME (fn ...))` is the second half of a self-referential
definition, and the numeric tower's analyser states are all written that
way -- a forward `(def NAME ())` so the body can name itself, then the
body.  A chain there is the same chain.

```x
(do
  (def %r (lint-forms (list '(set! q (fn (_ c)
             (if (= c 40) 1 (if (= c 41) 2 (if (= c 42) 3 (if (= c 43) 4 0))))))) () ()))
  (display (lint-has? "q/4" (lint-warnings-of "ladder" %r))))
```
---
    #t

### the forward declaration and its set! report once, under the set! name

```x
(do
  (def %r (lint-forms (list '(def r ())
                            '(set! r (fn (_ c)
                               (if (= c 40) 1 (if (= c 41) 2 (if (= c 42) 3 0)))))) () ()))
  (write (lint-warnings-of "ladder" %r)))
```
---
    ("r/3")

### a set! of a plain value is not a definition body

```x
(do
  (def %r (lint-forms (list '(set! s 42)) () ()))
  (display (null? (lint-warnings-of "ladder" %r))))
```
---
    #t

## lint: inlined or and and (docs/code-quality.md 3.1)

`(if A #t B)` is `(or A B)` spelled out and `(if A B #f)` is `(and A B)`.
Outside a definition marked hot each is a finding, reported once a
definition as NAME/COUNT.  `tools/dev/lint.sh` writes a `; lint: hot` mark
as the form `(%lint-hot)`, or `(%lint-hot-file)` for one in a file's header
comment, and that is how the cases below write one.

### an inlined or warns, named NAME/COUNT

```x
(do
  (def %r (lint-forms (list '(def f (fn (_ a b) (if a #t b)))) () ()))
  (write (lint-warnings-of "inlined" %r)))
```
---
    ("f/1")

### an inlined and warns

```x
(do
  (def %r (lint-forms (list '(def f (fn (_ a b) (if a b #f)))) () ()))
  (write (lint-warnings-of "inlined" %r)))
```
---
    ("f/1")

### every inlined form in a definition is counted

```x
(do
  (def %r (lint-forms (list '(def f (fn (_ a b c) (if (if a #t b) (if b c #f) c)))) () ()))
  (write (lint-warnings-of "inlined" %r)))
```
---
    ("f/2")

### a plain if is not a finding

An `if` with two operands, one whose else is nil, and `(if A #t #f)`, which
is neither operative, are left alone.

```x
(do
  (def %r (lint-forms (list '(def f (fn (_ a b) (list (if a b) (if a b ()) (if a #t) (if a #t #f) (if a 1 2))))) () ()))
  (display (null? (lint-warnings-of "inlined" %r))))
```
---
    #t

### quoted data is not counted

```x
(do
  (def %r (lint-forms (list '(def f (fn (_) (lit (if a #t b))))) () ()))
  (display (null? (lint-warnings-of "inlined" %r))))
```
---
    #t

### a definition inside another is counted on its own

```x
(do
  (def %r (lint-forms (list '(def f (fn (_ a b)
             (def g (fn (_ c d) (if c d #f)))
             (g a (if a #t b))))) () ()))
  (def %w (lint-warnings-of "inlined" %r))
  (write (list (lint-has? "f/1" %w) (lint-has? "g/1" %w))))
```
---
    (#t #t)

### a hot mark exempts the definition after it

The definition after the marked one is still reported.

```x
(do
  (def %r (lint-forms (list '(%lint-hot) '(def f (fn (_ a b) (if a #t b)))
                            '(def g (fn (_ a b) (if a #t b)))) () ()))
  (write (lint-warnings-of "inlined" %r)))
```
---
    ("g/1")

### a hot mark reaches a documented definition and the definitions inside it

```x
(do
  (def %r (lint-forms (list '(%lint-hot)
             '(doc (def f (fn (_ a b) (def g (fn (_ c d) (if c d #f))) (g a (if a #t b)))) "F."))
             () ()))
  (display (null? (lint-warnings-of "inlined" %r))))
```
---
    #t

### a mark inside a class or a record is taken out before the walk

A mark above a method is written inside the class's body, or inside a static
clause.  Taken out, it is no clause, and its name is no use.

```x
(do
  (def %r (lint-forms (list '(def-class Lh ()
             (%lint-hot)
             (method m (self a b) a)
             (static (%lint-hot) (method s (self a b) b)))
           '(def-record Lr x (%lint-hot) (method m (self a) a))) () ()))
  (display (lint-has? "%lint-hot" (first (rest %r)))))
```
---
    #f

### a mark in the header exempts the file

```x
(do
  (def %r (lint-forms (list '(%lint-hot-file) '(def f (fn (_ a b) (if a #t b)))
                            '(def g (fn (_ a b) (if a b #f)))) () ()))
  (display (null? (lint-warnings-of "inlined" %r))))
```
---
    #t

### a mark does not carry into the next file

Each call of `lint-forms` starts with nothing marked.

```x
(do
  (lint-forms (list '(%lint-hot-file) '(def f (fn (_ a b) (if a #t b)))) () ())
  (def %r (lint-forms (list '(def f (fn (_ a b) (if a #t b)))) () ()))
  (write (lint-warnings-of "inlined" %r)))
```
---
    ("f/1")

### a mark is no definition, use or warning of its own

```x
(do
  (def %r (lint-forms (list '(%lint-hot) '(def f (fn (_ a) a))) () ()))
  (write (list (first %r) (lint-undefined (first %r) (first (rest %r))) (lint-warnings %r))))
```
---
    (("f") () ())

## lint: depth warning, depth x size (docs/code-quality.md 1.3)

Neither number is a finding alone: long-and-flat is a data table, and
deep-and-small is a tight recursive walker.  The pair is the defect.  The
forms below are built rather than written out, since the threshold is 500
nodes.

### deep and large is flagged

```x
(do
  (def build (fn (self n acc)
    (if (= n 0) acc (self (- n 1) (list 'if (list '= 'c n) 1 acc)))))
  (def %r (lint-forms
            (list (list 'def 'big (list 'fn (list '_ 'c) (build 120 0)))) () ()))
  (display (not (null? (lint-warnings-of "depth" %r)))))
```
---
    #t

### deep but small is not flagged

```x
(do
  (def build (fn (self n acc)
    (if (= n 0) acc (self (- n 1) (list 'if (list '= 'c n) 1 acc)))))
  (def %r (lint-forms
            (list (list 'def 'tight (list 'fn (list '_ 'c) (build 14 0)))) () ()))
  (display (null? (lint-warnings-of "depth" %r))))
```
---
    #t

### large but flat is not flagged

A data table: hundreds of nodes, nesting of two.

```x
(do
  (def wide (fn (self n acc) (if (= n 0) acc (self (- n 1) (pair n acc)))))
  (def %r (lint-forms
            (list (list 'def 'table (pair 'list (wide 400 ())))) () ()))
  (display (null? (lint-warnings-of "depth" %r))))
```
---
    #t

### quoted data is not counted as size

```x
(do
  (def wide (fn (self n acc) (if (= n 0) acc (self (- n 1) (pair n acc)))))
  (def build (fn (self n acc)
    (if (= n 0) acc (self (- n 1) (list 'if (list '= 'c n) 1 acc)))))
  (def %r (lint-forms
            (list (list 'def 'q (list 'fn (list '_ 'c)
                    (list 'lit (wide 900 ()))
                    (build 14 0)))) () ()))
  (display (null? (lint-warnings-of "depth" %r))))
```
---
    #t

## lint: a block send at the value binds its names

The value form -- `(v map (x) ...)`, `((List of 1 2) map (i x) ...)` --
reaches the same wrapped method as `(List map (x) ... xs)` through the
value's call slot, so the linter binds the block's names at any head. It
stays keyed by the selector table: an unwrapped selector at the value is
still an ordinary send, and its arguments lint as calls.

### a local subject's block names are bound

```x
(do
  (def %result (lint-forms (list '(def f (fn (_ v) (v map (x) (* x 2))))) () ()))
  (def %undef (lint-undefined (first %result) (first (rest %result))))
  (display (null? %undef)))
```
---
    #t

### a computed subject's block names are bound, the index included

```x
(do
  (def %result (lint-forms (list '(def h (fn (_) ((List of 1 2) map (i x) (* i x))))) () ()))
  (def %undef (lint-undefined (first %result) (first (rest %result))))
  (display (null? %undef)))
```
---
    #t

### an unwrapped selector at the value still lints its arguments as calls

```x
(do
  (def %result (lint-forms (list '(def f (fn (_ v) (v frob (x) (* x 2))))) () ()))
  (def %undef (lint-undefined (first %result) (first (rest %result))))
  (display (lint-has? "x" %undef)))
```
---
    #t

### a symbol list whose every name already resolves is an expression, not a block

```x
(do
  (def %r (lint-forms (list '(def pad (fn (_ mk k len ch) (mk make (- k len) ch)))) () ()))
  (def %undef (lint-undefined (first %r) (first (rest %r))))
  (display (list (null? (lint-warnings-of "shadow" %r)) (null? %undef))))
```
---
    (#t #t)

## lint: a scoped module's private names resolve as subjects

A file headed `(module NAME)` is evaluated in NAME's environment, where its
private names bind. The walk resolves the file's heads there, so a send on
a module-private value is read as a send and its selector is not a
reference. The module is loaded ahead of the walk, as the lint driver's
preload loads it; the fixture is `tests/x/fixtures/modscope/scoped/alpha.x`,
whose private `%state` holds a number.

### a selector sent to a module-private value is not a use

```x
(do
  (import-path! "tests/x/fixtures/modscope")
  (import scoped/alpha)
  (def %r (lint-forms (list '(module scoped/alpha) '(def f (fn (_ s) (%state read-str s)))) () ()))
  (display (not (lint-has? "read-str" (first (rest %r))))))
```
---
    #t

### without the header the same send is a call, and the module does not linger

```x
(do
  (import-path! "tests/x/fixtures/modscope")
  (import scoped/alpha)
  (lint-forms (list '(module scoped/alpha)) () ())
  (def %r (lint-forms (list '(def f (fn (_ s) (%state read-str s)))) () ()))
  (display (lint-has? "read-str" (first (rest %r)))))
```
---
    #t

### a header naming a module that is not loaded resolves heads in the root

```x
(do
  (def %r (lint-forms (list '(module scoped/nowhere) '(def f (fn (_ s) (%state read-str s)))) () ()))
  (display (lint-has? "read-str" (first (rest %r)))))
```
---
    #t

## lint: a wide decimal literal given to a bit operation

A decimal integer literal that does not fit a 4-byte word reads there as a
Bigint once x/num/bigint is loaded, and the bit operators and the integer
doors take a word. A hex literal reads the word's bits on either word. The
walk sees read forms, where both spellings are one value, so the driver arms
the reader for the files it lints and such a token arrives as the marker
`(lit (%wide-decimal "TOKEN"))`. The finding is named by the token.

### flags a wide decimal given to an integer door

```x
(do
  (def %r (lint-forms (list (list 'int& 'x (list 'lit (list '%wide-decimal "4294967295")))) () ()))
  (display (lint-has? "4294967295" (lint-warnings-of "wide-decimal" %r))))
```
---
    #t

### flags a wide decimal given to a bit operator

```x
(do
  (def %r (lint-forms (list (list '>> (list 'lit (list '%wide-decimal "2147483648")) 'n)) () ()))
  (display (lint-has? "2147483648" (lint-warnings-of "wide-decimal" %r))))
```
---
    #t

### a wide decimal bound by a def is not flagged

A def does not say whether its value is a bit pattern or a number, and a
number such as an epoch offset is right in decimal.

```x
(do
  (def %r (lint-forms (list (list 'def 'bias (list 'lit (list '%wide-decimal "2208988800")))) () ()))
  (display (null? (lint-warnings-of "wide-decimal" %r))))
```
---
    #t

### a wide decimal given to arithmetic is not flagged

```x
(do
  (def %r (lint-forms (list (list '+ 'x (list 'lit (list '%wide-decimal "4294967296")))) () ()))
  (display (null? (lint-warnings-of "wide-decimal" %r))))
```
---
    #t

### the marker adds no use of its own

```x
(do
  (def %r (lint-forms (list (list 'def 'mask (list 'lit (list '%wide-decimal "4294967295")))) () ()))
  (display (lint-has? "%wide-decimal" (first (rest %r)))))
```
---
    #f

### an armed read marks a decimal past the word and leaves hex alone

```x
(do
  (Lint %lint-arm-source!)
  (def %forms (Tok read-str (%base) "(& a 4294967295) (& b 0xFF)"))
  (Lint %lint-disarm-source!)
  (write %forms))
```
---
    (('& 'a ('lit ('%wide-decimal "4294967295"))) ('& 'b 255))

### an armed read marks by value, at the word's two ends

```x
(do
  (Lint %lint-arm-source!)
  (def %forms (Tok read-str (%base) "(2147483647 2147483648 -2147483648 -2147483649)"))
  (Lint %lint-disarm-source!)
  (write %forms))
```
---
    ((2147483647 ('lit ('%wide-decimal "2147483648")) -2147483648 ('lit ('%wide-decimal "-2147483649"))))

### a read after disarming reads an integer, not the marker

What the integer is depends on the word, so the case asks only its kind.

```x
(do
  (Lint %lint-arm-source!)
  (Lint %lint-disarm-source!)
  (def %form (first (Tok read-str (%base) "(& a 4294967295)")))
  (display (pair? (first (rest (rest %form))))))
```
---
    #f

### an armed read's forms carry the finding through lint-forms

```x
(do
  (Lint %lint-arm-source!)
  (def %forms (Tok read-str (%base) "(def m 4294967295) (def n 0xFFFFFFFF) (int& x 2147483648) (list 4294967295)"))
  (Lint %lint-disarm-source!)
  (write (lint-warnings-of "wide-decimal" (lint-forms %forms () ()))))
```
---
    ("2147483648")

## lint: literal arguments against annotations

### flags a literal that does not satisfy the parameter's annotation

```x
(display (lint-warnings-of "annotation" (lint-forms '((str=? 7 "a")) () ())))
```
---
    (str=?/a)

### does not flag a literal that satisfies it

```x
(display (null? (lint-warnings-of "annotation" (lint-forms '((str=? "b" "a")) () ()))))
```
---
    #t

### does not judge an argument that is not a literal

```x
(display (null? (lint-warnings-of "annotation" (lint-forms '((def f (fn (_ x) (str=? x (first x))))) () ()))))
```
---
    #t

### does not flag a character where the annotation is NUMBER

```x
(display (null? (lint-warnings-of "annotation" (lint-forms '((<= 1 #\9)) () ()))))
```
---
    #t

### flags nil where the annotation does not admit it

```x
(display (lint-warnings-of "annotation" (lint-forms '((str=? "a" ())) () ())))
```
---
    (str=?/b)

### judges a quoted value and a boolean

```x
(display (lint-warnings-of "annotation" (lint-forms '((str=? 'a #t)) () ())))
```
---
    (str=?/b str=?/a)

### judges a class's static method, named Class/method/parameter

```x
(display (lint-warnings-of "annotation" (lint-forms '((Str8 split 7 "a,b")) () ())))
```
---
    (Str8/split/sep)

### finds a parameter's annotation by name, past one that has none

```x
(do
  (doc (def lint-spec-annot (fn (_ (param n INTEGER "A count") x . (param more STRING "Words")) n))
    "A function with an unannotated parameter and a rest parameter.")
  (display (lint-warnings-of "annotation"
    (lint-forms '((lint-spec-annot 1 'anything "a" "b") (lint-spec-annot "1" 2 "a")) () ()))))
```
---
    (lint-spec-annot/n)

### judges each argument a rest parameter collects

```x
(display (lint-warnings-of "annotation" (lint-forms '((lint-spec-annot 1 2 "a" 7 "b" 'c)) () ())))
```
---
    (lint-spec-annot/more lint-spec-annot/more)

### does not judge a call of a local that hides the name

```x
(display (null? (lint-warnings-of "annotation" (lint-forms '((def g (fn (_ str=?) (str=? 7 7)))) () ()))))
```
---
    #t
