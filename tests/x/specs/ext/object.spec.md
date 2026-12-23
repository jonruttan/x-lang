# Object System
# @weight 1

Message-passing objects: `(obj selector args...)`. The selector is a literal
member name (no quote needed) -- a method wins, otherwise it is a field that
`(obj f)` reads and `(obj f v)` writes. `new` takes literal field names.

## def-class / new

### a method reads fields via (self x)

```x
(do
  (def-class Point () x y
    (method dist (self) (+ (self x) (self y))))
  (def p (new Point x 3 y 4))
  (p dist))
```
---
    7

### a field reads via dispatch, defaulting to nil

```x
(do
  (def-class Box () v)
  (null? ((new Box) v)))
```
---
    #t

### getter then setter

```x
(do
  (def-class P () x)
  (def p (new P x 5))
  (p x 10)
  (p x))
```
---
    10

## field mutation

### a method mutates state with (self f v)

```x
(do
  (def-class Counter () n
    (method bump (self) (self n (+ (self n) 1)))
    (method val (self) (self n)))
  (def c (new Counter n 0))
  (c bump)
  (c bump)
  (c bump)
  (c val))
```
---
    3

## method overrides field

### a method shadows a field; a method can still reach the raw value

```x
(do
  (def-class Secret () code
    (method code (self) 'hidden)            ; public getter hides the field
    (method raw (self) (field 'code)))      ; method-internal raw access
  (def s (new Secret code 42))
  (list (s code) (s raw)))
```
---
    ('hidden 42)

### raw field access is not available from outside the object

```x
(do
  (def-class P () x)
  (def p (new P x 5))
  (guard (e 'blocked) (%field p 'x)))
```
---
    'blocked

## inheritance

### a subclass inherits a parent method

```x
(do
  (def-class A () (method greet (self) 42))
  (def-class B (extends A))
  ((new B) greet))
```
---
    42

### an override can call super

```x
(do
  (def-class A () v
    (method total (self) (self v)))
  (def-class B (extends A) w
    (method total (self) (+ (super self total) (self w))))
  ((new B v 10 w 5) total))
```
---
    15

## introspection

### object? and instance-of? walk the inheritance chain

```x
(do
  (def-class A ())
  (def-class B (extends A))
  (list (object? (new A)) (instance-of? (new B) A) (instance-of? (new A) B)))
```
---
    (#t #t #f)

### class-name returns the class symbol

```x
(do
  (def-class Widget ())
  (class-name (new Widget)))
```
---
    'Widget

### class-parent returns the extended class, nil at the root

```x
(do
  (def-class A ())
  (def-class B (extends A))
  (list (same? (class-parent B) A) (null? (class-parent A))))
```
---
    (#t #t)

### class-fields and class-static-fields list a class's own names

```x
(do
  (def-class A ()
    (static (limit 10) (method make (self) (new A)))
    (size 1)
    (method grow (self) (field 'size)))
  (def-class B (extends A) (static (floor 0)) (depth 2))
  (list (class-fields A) (class-static-fields A)
        (class-fields B) (class-static-fields B)))
```
---
    (('size) ('limit) ('depth) ('floor))

## write handler

### instances print as #<Class field=value ...>

```x
(do
  (def-class Point () x y)
  (write (new Point x 1 y 2)))
```
---
    #<Point x=1 y=2>

## classes are values too

### static methods and a static field

```x
(do
  (def-class Math ()
    (static (base 10)
      (method square (self n) (* n n))
      (method scaled (self n) (* n (self base)))))
  (list (Math square 5) (Math scaled 3) (Math base)))
```
---
    (25 30 10)

### a static field is mutable

```x
(do
  (def-class Counter ()
    (static (n 0) (method bump (self) (self n (+ (self n) 1)))))
  (Counter bump)
  (Counter bump)
  (Counter n))
```
---
    2

### (Class new ...) instantiates, like the global new

```x
(do
  (def-class P () x (method g (self) (self x)))
  ((P new x 7) g))
```
---
    7

### static methods are inherited

```x
(do
  (def-class Base () (static (method greet (self) 'hi)))
  (def-class Sub (extends Base))
  (Sub greet))
```
---
    'hi

### class? distinguishes classes from instances; classes print as #<class N>

```x
(do
  (def-class Widget ())
  (list (class? Widget) (class? (new Widget)) (class-name Widget)))
```
---
    (#t #f 'Widget)

## errors

### an unknown member on an instance is an error

```x
(do
  (def-class P () x)
  (guard (e 'no-member) ((new P x 1) bogus)))
```
---
    'no-member

### an unknown static member on a class is an error

```x
(do
  (def-class C () (static (n 1)))
  (guard (e 'no-static) (C bogus)))
```
---
    'no-static

### a near-miss selector suggests what was meant

```x
(do
  (def-class C () (static (method map (self) 1)))
  (guard (e e) (C mp)))
```
---
    "C: no such static member mp -- did you mean map?"

### a half-typed selector suggests its completion

```x
(do
  (def-class C () (static (method split (self) 1)))
  (guard (e e) (C spl)))
```
---
    "C: no such static member spl -- did you mean split?"

### a selector near nothing gets no suggestion

```x
(do
  (def-class C () (static (method map (self) 1)))
  (guard (e e) (C zzzqqq)))
```
---
    "C: no such static member zzzqqq"

### a private selector is never suggested

```x
(do
  (def-class C () (static (private (method map (self) 1))))
  (guard (e e) (C mp)))
```
---
    "C: no such static member mp"

### a send with no selector at all is an error, not a crash

A stray pair of parens used to take the process down: dispatch binds the
selector from the caller's form, so `(p)` binds nil, and rendering nil with
`symbol->str` -- unchecked C, typed SYMBOL -- dereferenced it.

```x
(do
  (def-class C () v)
  (guard (e e) ((new C v 1))))
```
---
    "C: call with no selector -- name a field or method"

### the class side answers the same way

```x
(do
  (def-class C () (static (method m (self) 1)))
  (guard (e e) (C)))
```
---
    "C: call with no selector -- name a field or method"

### an explicit nil selector is the same mistake

```x
(do
  (def-class C () v)
  (guard (e e) ((new C v 1) ())))
```
---
    "C: call with no selector -- name a field or method"

### a non-symbol selector reports what was asked for

```x
(do
  (def-class C () v)
  (guard (e e) ((new C v 1) 5)))
```
---
    "C: no such member 5"

### a non-symbol selector on the class side

```x
(do
  (def-class C () (static (method m (self) 1)))
  (guard (e e) (C 5)))
```
---
    "C: no such static member 5"

### %missing still receives a selector that is not a symbol

```x
(do
  (def-class C () (static (method %missing (self sel args) (list 'missed sel))))
  (C 5))
```
---
    ('missed 5)

### super with no parent method is an error

```x
(do
  (def-class A () (method m (self) (super self nope)))
  (guard (e 'no-super) ((new A) m)))
```
---
    'no-super

## edge cases

### a quoted selector is unwrapped: (obj 'name) equals (obj name)

```x
(do
  (def-class P () x)
  (def p (new P x 9))
  (list (p x) (p 'x)))
```
---
    (9 9)

### instances have independent field state

```x
(do
  (def-class P () x)
  (def a (new P x 1))
  (def b (new P x 2))
  (a x 100)
  (list (a x) (b x)))
```
---
    (100 2)

### a method calls another method via self

```x
(do
  (def-class P () x
    (method double (self) (* 2 (self get)))
    (method get (self) (self x)))
  ((new P x 5) double))
```
---
    10

### method-internal (set-field! 'f v) writes the field raw

```x
(do
  (def-class P () x
    (method reset (self) (set-field! 'x 0) self)
    (method get (self) (field 'x)))
  (def p (new P x 99))
  (p reset)
  (p get))
```
---
    0

### field and set-field! named only inside a nested form still bind

```x
(do
  (def-class P () a b
    (method pick (self k) ((fn (_ j) (field j)) k))
    (method bump (self) (when #t (set-field! 'a (+ (field 'a) 1))) self))
  (def p (new P a 1 b 2))
  (p bump)
  (list (p pick 'a) (p pick 'b)))
```
---
    (2 2)

### a method's own def of field shadows the raw accessor

```x
(do
  (def-class P () a
    (method own (self) (def field (fn (_ n) (list 'mine n))) (field 3))
    (method raw (self) (field 'a)))
  (def p (new P a 7))
  (list (p own) (p raw)))
```
---
    (('mine 3) 7)

## the dispatch table under an interrupt

A lookup that finds a member deep in the class's dispatch table moves it to
the front, in place, with several writes. ctrl-c raises STOP at the next
evaluation step, which can fall between two of them, and the table is never
rebuilt. Here `%set-first!` and `%set-rest!` are wrapped to raise the flag
after the Nth write, for each N across the first two moves, and every member
is then asked for. The wrapping is done in a forked child, so that nothing
it rebinds outlives it; the child exits with the first N that lost a member,
or 0.

### a STOP between the writes of a move loses no member

```x
(def-class TabMove ()
  (static
    (method a (self) 1) (method b (self) 2) (method c (self) 3)
    (method d (self) 4) (method e (self) 5)))
(TabMove a)
(def %tabmove-set-first! %set-first!)
(def %tabmove-set-rest! %set-rest!)
(def %tabmove-left (list 0))
(def %tabmove-count
  (fn (_)
    (unless (= (first %tabmove-left) 0)
      (do (%tabmove-set-first! %tabmove-left (- (first %tabmove-left) 1))
          (when (= (first %tabmove-left) 0) (%set-cell-int! %sigint-flag 1))))))
(def %tabmove-intact?
  (fn (_ n)
    (guard (_ ())
      (do (%tabmove-set-first! %tabmove-left n)
          (TabMove a) (TabMove b) (TabMove c) (TabMove d) (TabMove e)
          (TabMove a) (TabMove b) (TabMove c) (TabMove d) (TabMove e)))
    (%tabmove-set-first! %tabmove-left 0)
    (%set-cell-int! %sigint-flag 0)
    (guard (_ #f)
      (do (TabMove a) (TabMove b) (TabMove c) (TabMove d) (TabMove e) #t))))
(def %tabmove-first-loss
  (fn (loop n)
    (match
      ((> n 8) 0)
      ((%tabmove-intact? n) (loop (+ n 1)))
      (#t n))))
(begin
  (def %tabmove-pid (Sys fork))
  (when (= %tabmove-pid 0)
    (def %set-first! (fn (_ p v) (%tabmove-set-first! p v) (%tabmove-count) p))
    (def %set-rest! (fn (_ p v) (%tabmove-set-rest! p v) (%tabmove-count) p))
    (Sys exit (%tabmove-first-loss 1)))
  (Sys wait %tabmove-pid))
```
---
    0

## deeper inheritance

### method lookup and instance-of? span a three-level chain

```x
(do
  (def-class A () (method who (self) 'a))
  (def-class B (extends A))
  (def-class C (extends B))
  (def c (new C))
  (list (c who) (instance-of? c A)))
```
---
    ('a #t)

## classes as namespaces

### class-of returns the callable class; statics work through it

```x
(do
  (def-class K () (static (tag 'kk)))
  ((class-of (new K)) tag))
```
---
    'kk

### static fields hold strings and symbols

```x
(do
  (def-class App () (static (name "x-lang") (label 'lang)))
  (list (App name) (App label)))
```
---
    ("x-lang" 'lang)

## field defaults and descriptions

### an instance field's value defaults to its declaration

```x
(do
  (def-class C () (n 5))
  ((new C) n))
```
---
    5

### new overrides a field's default

```x
(do
  (def-class C () (n 5))
  ((new C n 9) n))
```
---
    9

### a field description does not affect its value

```x
(do
  (def-class C () (n 5 "the running count"))
  (def-class K () (static (LIMIT 100 "max before reset")))
  (list ((new C) n) (K LIMIT)))
```
---
    (5 100)

### a field default is evaluated per construction, not at class definition

```x
(do
  (def calls (pair 0 ()))
  (def-class C () (stamp (do (%set-first! calls (+ (first calls) 1)) (first calls))))
  (def a (new C))
  (def b (new C))
  (list (a stamp) (b stamp) (first calls)))
```
---
    (1 2 2)

### an inherited default is also per construction

```x
(do
  (def calls (pair 0 ()))
  (def-class P () (stamp (do (%set-first! calls (+ (first calls) 1)) (first calls))))
  (def-class C (extends P))
  (list ((new C) stamp) ((new C) stamp)))
```
---
    (1 2)

### a supplied init suppresses the default's evaluation

```x
(do
  (def calls (pair 0 ()))
  (def-class C () (stamp (do (%set-first! calls (+ (first calls) 1)) 'evaluated)))
  (def a (new C stamp 'supplied))
  (list (a stamp) (first calls)))
```
---
    ('supplied 0)

### a constructing default is fresh per instance, never aliased (same?, not eq?: pairs)

```x
(do
  (def-class C () (items (list 1 2)))
  (def a (new C))
  (def b (new C))
  (%set-first! (a items) 9)
  (list (a items) (b items) (same? (a items) (b items))))
```
---
    ((9 2) (1 2) #f)

### a quoted default is the one shared literal (quote = one object; use (list ...) for fresh)

```x
(do
  (def-class C () (items '(1 2)))
  (same? ((new C) items) ((new C) items)))
```
---
    #t

### a static field default still evaluates once (class-wide state)

```x
(do
  (def-class K () (static (box (list 0))))
  (eq? (K box) (K box)))
```
---
    #t

## construction stores

### the dotted-alist form fills fields like the plist form

```x
(do
  (def-class P2 () x y)
  (def p (new P2 (x . 1) (y . 2)))
  (list (p x) (p y)))
```
---
    (1 2)

### a store key that names no field is an error naming both

```x
(do
  (def-class P3 () x)
  (guard (e e) (new-from P3 '(q 1))))
```
---
    "new: q is not a field of P3"

### a plist key with no value is an error

```x
(do
  (def-class P4 () x)
  (guard (e e) (new-from P4 '(x))))
```
---
    "new: init key without a value (use bare field names)"

### a store that is not a list is an error

```x
(do
  (def-class P5 () x)
  (guard (e e) (new-from P5 5)))
```
---
    "new: init store must be an alist or plist"

### constructing a three-field instance costs fewer than 2,000 objects

Every construction checks its store's keys, fills each field and looks
for an %init hook; none of it builds a derived form per field.  Ten
constructions, the loop around an empty thunk subtracted.

```x
(do
  (import x/sys/gc)
  (def-class Three () a b c)
  (def %cost
    (fn (_ f)
      (f)
      (def c0 (Heap count))
      ((fn (loop i) (if (= i 0) () (do (f) (loop (- i 1))))) 10)
      (- (Heap count) c0)))
  (def %over (- (%cost (fn (_) (new Three a 1 b 2 c 3))) (%cost (fn (_) ()))))
  (list ((new Three a 1 b 2 c 3) b) (< %over (* 2000 10))))
```
---
    (2 #t)

### constructing costs the same however many methods the class has

A class with no %init hook is known to have none once its tables are
built, so a construction does not walk its methods looking for one.  Ten
constructions of a class with one field and no methods, against ten of a
class with one field and twelve methods.

```x
(do
  (import x/sys/gc)
  (def-class Bare () a)
  (def-class Busy () a
    (method m1 (self) 1) (method m2 (self) 2) (method m3 (self) 3) (method m4 (self) 4)
    (method m5 (self) 5) (method m6 (self) 6) (method m7 (self) 7) (method m8 (self) 8)
    (method m9 (self) 9) (method m10 (self) 10) (method m11 (self) 11) (method m12 (self) 12))
  (def %cost
    (fn (_ f)
      (f)
      (def c0 (Heap count))
      ((fn (loop i) (if (= i 0) () (do (f) (loop (- i 1))))) 10)
      (- (Heap count) c0)))
  (list ((new-from Busy (list 'a 7)) m12)
        (= (%cost (fn (_) (new-from Bare (list 'a 7)))) (%cost (fn (_) (new-from Busy (list 'a 7)))))))
```
---
    (12 #t)

## super correctness

### super from an inherited method resolves to the defining class's parent

```x
(do
  (def-class A () (method m (self) 1))
  (def-class B (extends A) (method m (self) (+ 10 (super self m))))
  (def-class C (extends B))
  ((new C) m))
```
---
    11

### super outside an instance method is an error

```x
(do
  (def-class C () (static (method s (self) (super self x))))
  (guard (e 'bad-super) (C s)))
```
---
    'bad-super

## validation and guards

### the removed (fields ...) wrapper is a helpful error

```x
(guard (e 'bad-form) (def-class P () (fields x)))
```
---
    'bad-form

### class-of requires an instance, not a class

```x
(do
  (def-class C ())
  (guard (e 'not-inst) (class-of C)))
```
---
    'not-inst

## method-ref (method as a value)

### a static method becomes a callable usable with map

```x
(do
  (def-class M () (static (method dbl (self n) (* n 2))))
  (List map (method-ref M dbl) (list 1 2 3)))
```
---
    (2 4 6)

### method-ref forwards multiple args

```x
(do
  (def-class M () (static (method add3 (self a b c) (+ a b c))))
  ((method-ref M add3) 10 20 30))
```
---
    60

### method-ref works on an instance method

```x
(do
  (def-class P () x (method get (self) (self x)))
  ((method-ref (new P x 7) get)))
```
---
    7

### a bare zero-arg static call still runs (not turned into a value)

```x
(do
  (def-class K () (static (n 0) (method bump (self) (self n (+ (self n) 1)))))
  (K bump)
  (K bump)
  (K n))
```
---
    2

## new-from -- construct from a data store

`new-from` is the applicative counterpart to the `new` operative: its store is
evaluated (it is a `fn` arg) and the values are used as-is, never re-evaluated.
It accepts an alist `((k . v) ...)` or a flat plist `(k v ...)`.

### new-from reads a quoted plist

```x
(do
  (def-class Point () x y)
  (def p (new-from Point '(x 3 y 4)))
  (list (p x) (p y)))
```
---
    (3 4)

### new-from reads a quoted alist

```x
(do
  (def-class Point () x y)
  (def p (new-from Point '((x . 3) (y . 4))))
  (list (p x) (p y)))
```
---
    (3 4)

### new-from uses values as-is (no re-evaluation)

```x
(do
  (def-class Box () v)
  ((new-from Box (list 'v (list 1 2 3))) v))
```
---
    (1 2 3)

### new-from falls back to declared defaults for absent keys

```x
(do
  (def-class Point () (x 0) (y 0))
  ((new-from Point '(x 7)) y))
```
---
    0

### new also accepts a dotted-alist inline form

```x
(do
  (def-class Point () x y)
  ((new Point (x . 3) (y . 4)) x))
```
---
    3

### quoting new's field names errors cleanly (use bare names)

```x
(do
  (def-class Point () x y)
  (guard (e 'caught) (new Point 'x 1 'y 2)))
```
---
    'caught

### a malformed new-from store errors cleanly (caught, not a crash)

```x
(do
  (def-class Point () x y)
  (guard (e 'caught) (new-from Point 'notalist)))
```
---
    'caught

## positional construction

A `new` call may open with a positional prefix: values fill fields in
constructor order (root ancestor's fields first, then each subclass's own)
until the first bare declared-field name starts the keyword tail.

### positional values fill fields in declaration order

```x
(do
  (def-class P () x y)
  (def i (new P 1 2))
  (list (i x) (i y)))
```
---
    (1 2)

### unfilled fields keep their defaults

```x
(do
  (def-class P () x (y 7))
  (def i (new P 1))
  (list (i x) (i y)))
```
---
    (1 7)

### a subclass's positional order is parent-first

```x
(do
  (def-class P () x y)
  (def-class C (extends P) z)
  (def i (new C 1 2 3))
  (list (i x) (i y) (i z)))
```
---
    (1 2 3)

### an overridden field keeps its ancestor's slot

```x
(do
  (def-class P () x (y 0))
  (def-class C (extends P) (y 5) z)
  (def i (new C 1 2 3))
  (list (i x) (i y) (i z)))
```
---
    (1 2 3)

### a positional prefix takes a keyword tail

```x
(do
  (def-class P () x y z)
  (def i (new P 1 z 9))
  (list (i x) (i y) (i z)))
```
---
    (1 () 9)

### class dispatch takes positional args too

```x
(do
  (def-class P () x y)
  (list ((P new 1 2) x) ((P new 1 2) y)))
```
---
    (1 2)

### too many positional values error loudly

```x
(do
  (def-class P () x)
  (guard (e 'too-many) (new P 1 2)))
```
---
    'too-many

## def-class body validation

A field name declared twice in ONE class body errors at def-class time
-- the common case is a bare declaration beside its (doc NAME ...)
form, which ALSO declares.  The duplicate was silent poison: positional
construction filled the doubled slot twice and a LATER field stayed
nil (found via (Type wrap ...): `raw` stayed nil and a downstream
(first nil) segfaulted).  Subclass overrides are unaffected -- the
check never walks the chain (see "an overridden field keeps its
ancestor's slot" above).  The parent slot is validated the same way:
the documented forms are () and (extends Class); a bare (Parent) list
used to reach (first ()) through the UNCHECKED C first and segfault at
class-def time.

### a bare declaration beside its doc form is refused

```x
(guard (e 'dup)
  (do (def-class DUPM () a (doc a "again")) 'no-error))
```
---
    'dup

### a doc-form field is declared once and fills positionally

```x
(do
  (def-class DOCM () a (doc b "declared by its doc form"))
  (def i (new DOCM 1 2))
  (list (i a) (i b)))
```
---
    (1 2)

### duplicate static fields are refused

```x
(guard (e 'dup)
  (do (def-class DUPS () (static (m 1 "d") (m 2 "d"))) 'no-error))
```
---
    'dup

### a bare parent list (no extends) is refused, not a crash

```x
(guard (e 'refused)
  (do (def-class ORPHAN (Missing) x) 'no-error))
```
---
    'refused

### (extends) with no class is refused

```x
(guard (e 'refused)
  (do (def-class ORPHAN2 (extends) x) 'no-error))
```
---
    'refused

### the keyword forms are unchanged

```x
(do
  (def-class P () x y)
  (list ((new P x 5) x) ((new P (x . 6)) x)))
```
---
    (5 6)

## the %init hook

A `(method %init (self) ...)` runs after every construction, once the fields
are built -- the initialize slot for logic beyond plain field values.

### %init runs after the fields are built

```x
(do
  (def-class P () x (y 0)
    (method %init (self) (self y (* 2 (self x)))))
  (def i (new P 5))
  (list (i x) (i y)))
```
---
    (5 10)

### a child's %init wins; (super self %init) chains

```x
(do
  (def-class A () log
    (method %init (self) (self log (pair 'a (self log)))))
  (def-class B (extends A)
    (method %init (self) (super self %init) (self log (pair 'b (self log)))))
  ((new B) log))
```
---
    ('b 'a)

### new-from fires %init too

```x
(do
  (def-class P () x
    (method %init (self) (self x 42)))
  ((new-from P ()) x))
```
---
    42

### a trailing bare field name is a positional value

```x
(do
  (def-class D () root cells)
  (def root 'the-root)
  ((new D root) root))
```
---
    'the-root

## the de-dispatch door: %class-method-of

`%class-method-of` resolves a method once so hot loops can call it directly
(#332). A stored method is a plain fn closure and is APPLICATIVE at direct
call: arguments evaluate exactly once. Wrapping the handle in `(wrap ...)`
would add a second evaluation pass -- this spec pins single evaluation, so a
symbol-valued argument arrives as the symbol, never re-resolved to its
binding.

### a stored method called directly evaluates args once

```x
(do
  (def-class P ()
    (static
      (method m (self a) a)))
  (def marker 99)
  (def f (%class-method-of P (lit m)))
  (f P (lit marker)))
```
---
    'marker

## in-place field writes

A field write mutates its entry in place: no allocation on the
update path, and field order stays construction order instead of the written
key jumping to the head. The statics box and `set-field!` share the
mechanism. An in-flight iteration over the field alist therefore sees a
live view, not a snapshot.

### write-then-read round-trips, repeatedly

```x
(do
  (def-class P () x y)
  (def i (new P x 1 y 2))
  (i x 10)
  (i x 11)
  (i y (i x))
  (list (i x) (i y)))
```
---
    (11 11)

### field order stays construction order after writes

```x
(do
  (def-class P () a b c)
  (def i (new P a 1 b 2 c 3))
  (i c 30)
  (i a 10)
  (%assoc-keys (%obj-fields i)))
```
---
    ('a 'b 'c)

### static writes update in place; the write returns the value

```x
(do
  (def-class C ()
    (static (count 0)))
  (C count 1)
  (list (C count 2) (C count)))
```
---
    (2 2)

## flat-table dispatch

Dispatch resolves selectors in a flat, chain-merged per-class table built
lazily and cached on the class (most-derived wins; a method beats a
same-named field). Method calls are re-driven through tail-eval -- no
per-arg eval closure, no apply save/restore.

### override precedence holds through three levels

```x
(do
  (def-class A () (method who (self) 'a) (method only-a (self) 'oa))
  (def-class B (extends A) (method who (self) 'b))
  (def-class C (extends B))
  (def c (new C))
  (list (c who) (c only-a)))
```
---
    ('b 'oa)

### method self-recursion iterates

Depth is deliberately tiny: the engine pins trampoline garbage across
deep TCO loops (~1GB per ~10k levels -- the applicative-stress lane's
documented behaviour), and this file rides the PARALLEL spec fleet: a
deep-recursion case here co-resides with the ~1.5GB JIT specs and OOMed
the 7GB CI runner. This is a recursion-works canary only; deep-loop
stress belongs in specs/applicative/, serial by design.

```x
(do
  (def-class R ()
    (method down (self n) (if (= n 0) 'done (self down (- n 1)))))
  ((new R) down 200))
```
---
    'done

### a miss names the class and the selector

```x
(do
  (def-class Empty ())
  (guard (e e) ((new Empty) nope)))
```
---
    "Empty: no such member nope"

### a static miss names the class and the selector

```x
(do
  (def-class Lone ())
  (guard (e e) (Lone nope)))
```
---
    "Lone: no such static member nope"

### method-of resolves a static to a directly callable closure

```x
(do
  (def-class M () (static (method twice (self n) (* 2 n))))
  ((method-of M 'twice) M 21))
```
---
    42

### method-of sees a subclass override

```x
(do
  (def-class A () (static (method tag (self) 'a)))
  (def-class B (extends A) (static (method tag (self) 'b)))
  ((method-of B 'tag) B))
```
---
    'b

### two selectors sent in turn settle at the front of the table

A hit deeper than second place moves to the head and the entry it
displaces moves second, so two statics of one class sent in turn walk no
further than the top two once each has been found.  Thirty statics, the
pair from the middle, ten rounds of the pair, the loop around an empty
thunk subtracted: under 3,000 objects a round.

```x
(do
  (import x/sys/gc)
  (def-class Wide ()
    (static
      (method s00 (self) 0) (method s01 (self) 1) (method s02 (self) 2) (method s03 (self) 3)
      (method s04 (self) 4) (method s05 (self) 5) (method s06 (self) 6) (method s07 (self) 7)
      (method s08 (self) 8) (method s09 (self) 9) (method s10 (self) 10) (method s11 (self) 11)
      (method s12 (self) 12) (method s13 (self) 13) (method s14 (self) 14) (method s15 (self) 15)
      (method s16 (self) 16) (method s17 (self) 17) (method s18 (self) 18) (method s19 (self) 19)
      (method s20 (self) 20) (method s21 (self) 21) (method s22 (self) 22) (method s23 (self) 23)
      (method s24 (self) 24) (method s25 (self) 25) (method s26 (self) 26) (method s27 (self) 27)
      (method s28 (self) 28) (method s29 (self) 29)))
  (def %cost
    (fn (_ f)
      (f)
      (def c0 (Heap count))
      ((fn (loop i) (if (= i 0) () (do (f) (loop (- i 1))))) 10)
      (- (Heap count) c0)))
  (def %over (- (%cost (fn (_) (Wide s14) (Wide s15))) (%cost (fn (_) ()))))
  (list (Wide s14) (Wide s15) (< %over (* 3000 10))))
```
---
    (14 15 #t)

### an ad-hoc set-field! key stays reachable through dispatch

```x
(do
  (def-class P () x
    (method poke (self) (set-field! 'extra 7)))
  (def p (new P x 1))
  (p poke)
  (p extra))
```
---
    7

## static fields inherit

Static fields now resolve up the chain, matching what (help)
has always displayed. Reads reach the nearest ancestor's value; a write
through a subclass SHADOWS into the subclass's own box -- the parent's
value is never mutated through a child (a deliberate parent write is
spelled `(Parent name v)`).

### a subclass reads an inherited static field

```x
(do
  (def-class A () (static (limit 10)))
  (def-class B (extends A))
  (B limit))
```
---
    10

### a write through the subclass shadows; the parent is unmutated

```x
(do
  (def-class A () (static (limit 10)))
  (def-class B (extends A))
  (B limit 99)
  (list (B limit) (A limit)))
```
---
    (99 10)

### a parent write is visible through an unshadowed child

```x
(do
  (def-class A () (static (limit 10)))
  (def-class B (extends A))
  (A limit 11)
  (B limit))
```
---
    11

### a mid-chain shadow is seen by an already-dispatched grandchild

```x
(do
  (def-class A () (static (limit 10)))
  (def-class B (extends A))
  (def-class C (extends B))
  (C limit)                       ; builds C's table: owner = A
  (B limit 50)                    ; B shadows; tables invalidate
  (C limit))
```
---
    50

## open classes: def-method! and def-static!

Classes accept new methods after definition: `(C def-method! sel fn)` adds
an instance method, `(C def-static! sel fn)` a static. Both are built-in
class selectors (shadowable by a same-named static method, like `new`);
sel and fn are ordinary evaluated arguments, so selectors can be computed.
The fn is stored as-is -- it receives (self . args) and uses `(self f)`
member access, with no super/field injection. The cold alist mutates
(help sees the addition immediately) and every hot table clears.

### add a static, then call it -- selector computed

```x
(do
  (def-class T ())
  (T def-static! (lit hi) (fn (_ self n) (+ n 1)))
  (T hi 41))
```
---
    42

### add an instance method reaching fields

```x
(do
  (def-class P () x)
  (P def-method! (lit double) (fn (_ self) (* 2 (self x))))
  ((new P x 21) double))
```
---
    42

### a parent gaining a method invalidates an already-dispatched child

```x
(do
  (def-class A ())
  (def-class B (extends A))
  (def b (new B))
  (guard (e 'pre) (b late))
  (A def-method! (lit late) (fn (_ self) 'from-a))
  (b late))
```
---
    'from-a

### the newest addition wins over an earlier one

```x
(do
  (def-class P ())
  (P def-method! (lit m) (fn (_ self) 'first))
  (P def-method! (lit m) (fn (_ self) 'second))
  ((new P) m))
```
---
    'second

### a shadowed row is not a second method name

The addition prepends, leaving the row it shadows behind it. Introspection
reports the selector once -- the row a dispatch reaches.

```x
(do
  (def-class P ())
  (P def-method! (lit m) (fn (_ self) 'first))
  (P def-method! (lit m) (fn (_ self) 'second))
  (P def-static! (lit s) (fn (_ self) 'one))
  (P def-static! (lit s) (fn (_ self) 'two))
  (list (class-methods P) (class-static-methods P)))
```
---
    (('m) ('s))

## the %missing hook

`(method %missing (self sel args) ...)` fires on a total dispatch miss --
instance and static sides, inherited through the chain like any method.
`sel` is the missed selector, `args` the evaluated argument list. Without
a hook, the miss stays the named error.

### a static %missing catches unknown commands

```x
(do
  (def-class Logo ()
    (static
      (method %missing (self sel args)
        (%str-append "I don't know how to " (symbol->str sel)))))
  (Logo spiral 3))
```
---
    "I don't know how to spiral"

### an instance %missing is inherited and sees the args

```x
(do
  (def-class M ()
    (method %missing (self sel args) (list 'missed sel args)))
  (def-class M2 (extends M))
  ((new M2) whoosh 1 2))
```
---
    ('missed 'whoosh (1 2))

### without a hook the miss stays a named error

```x
(do
  (def-class Bare ())
  (guard (e e) ((new Bare) nope)))
```
---
    "Bare: no such member nope"

## privacy: (private ...) and (protected ...) declaration blocks

Fields and methods declared inside a `(private ...)` or `(protected ...)`
block (body top level, or inside `(static ...)`) are enforced at the
dispatch door. `private` = callable/readable only from methods of the
defining class; `protected` = from methods anywhere on its chain. The
caller's identity is the lexical `%this-class` every method body binds --
top-level code has none, so it is always "outside". Enforcement is
per-class opt-in: undeclared members stay public, `%`-prefix stays a
naming convention, and introspection/(help) still lists everything.

### a private field: own methods reach it, outside is blocked

```x
(do
  (def-class Acct ()
    (private balance)
    (method deposit (self n) (self balance (+ (self balance) n)) self)
    (method value (self) (self balance))
    (method %init (self) (self balance 0)))
  (def a (new Acct))
  (a deposit 10)
  (list (a value) (guard (e 'blocked) (a balance))))
```
---
    (10 'blocked)

### the violation names class, selector, and definer

```x
(do
  (def-class Vault ()
    (private (method %open (self) 'in)))
  (guard (e e) ((new Vault) %open)))
```
---
    "Vault: %open is private to Vault"

### protected: reachable from a subclass method, blocked outside

```x
(do
  (def-class P ()
    (protected (method helper (self) 'from-p)))
  (def-class C (extends P)
    (method use (self) (self helper)))
  (list ((new C) use) (guard (e 'blocked) ((new P) helper))))
```
---
    ('from-p 'blocked)

### private is same-class only: a subclass method is outside

```x
(do
  (def-class P ()
    (private (method %own (self) 'p-only)))
  (def-class C (extends P)
    (method try (self) (self %own)))
  (guard (e 'blocked) ((new C) try)))
```
---
    'blocked

### static-side blocks guard static fields

```x
(do
  (def-class S ()
    (static
      (private (secret 42))
      (method open (self) (S secret))))
  (list (S open) (guard (e 'blocked) (S secret))))
```
---
    (42 'blocked)

### field/set-field! raw access is untouched by privacy

```x
(do
  (def-class B ()
    (private x)
    (method poke (self) (set-field! 'x 7) (field 'x)))
  ((new B) poke))
```
---
    7

### introspection still lists private fields (reflection is the escape)

```x
(do
  (def-class H () (private hidden) shown)
  (class-fields H))
```
---
    ('hidden 'shown)

### a private %init still fires on construction

```x
(do
  (def-class Q () v
    (private (method %init (self) (self v 9))))
  ((new Q) v))
```
---
    9

### a marked field beside a public method of its name is refused

The method takes the name's one dispatch entry, so the field's mark would
land on the method.

```x
(guard (e e)
  (def-class Cell ()
    (protected row)
    (method row (self) (field 'row))))
```
---
    "Cell: row is declared protected as a field and public as a method -- the method takes the field's door, so give both one mark"

### the refusal names a method's own mark too

```x
(guard (e e)
  (def-class Cell ()
    (protected row)
    (private (method row (self) (field 'row)))))
```
---
    "Cell: row is declared protected as a field and private as a method -- the method takes the field's door, so give both one mark"

### the static side is checked on its own

```x
(guard (e e)
  (def-class S ()
    (static
      (private k)
      (method k (self) 1))))
```
---
    "S: k is declared private as a field and public as a method -- the method takes the field's door, so give both one mark"

### a field and its method under one mark are accepted

```x
(do
  (def-class Cell ()
    (protected row
      (method row (self) (field 'row)))
    (method at (self) (self row)))
  (def c (new Cell row 3))
  (list (c at) (guard (e 'blocked) (c row))))
```
---
    (3 'blocked)

### an unmarked field read through a same-named method stays public

```x
(do
  (def-class Cell ()
    row
    (method row (self) (field 'row)))
  ((new Cell row 3) row))
```
---
    3

## what a send costs

Dispatch binds with `def` in its own activation, never `let`: a `let`
builds and enters a closure on every evaluation.  A method body is led by
defs binding `%this-class` (and, on an instance method, `field` and
`set-field!`), not wrapped in a `let`; the static send's walk names its
selector, table and entry with defs.

### an empty method answers nil, and the class binding stays inside it

```x
(do
  (def-class E () (method nothing (self)) (static (method none (self))))
  (list ((new E) nothing) (E none) %this-class))
```
---
    (() () ())

### a static send and a method body cost a few objects

A static send costs fewer than 150 objects over calling its resolved
handle, and a trivial method body, called through the handle, fewer than
60 over a plain closure.

```x
(do
  (def %cost
    (fn (_ f)
      (f)
      (def c0 (Heap count))
      ((fn (loop i) (if (eq? i 0) () (do (f) (loop (- i 1))))) 100)
      (- (Heap count) c0)))
  (def-class Cheap () (static (method one (self x) x)))
  (def %h (%class-method-of Cheap (lit one)))
  (def %plain (fn (_ s x) x))
  (def %by-handle (%cost (fn (_) (%h Cheap 1))))
  (list (< (- (%cost (fn (_) (Cheap one 1))) %by-handle) (* 150 100))
        (< (- %by-handle (%cost (fn (_) (%plain Cheap 1)))) (* 60 100))
        (Cheap one 7)))
```
---
    (#t #t 7)

### a static field read costs the same wherever the field stands

A static field's table entry holds its value cell, so reading the fortieth
of forty fields walks no list a read: once each is at the front of the
table, it costs what reading the first does, to within a table step.  A
write reaches the same cell.

```x
(do
  (def %wide-cost
    (fn (_ f)
      (f) (f)
      (def c0 (Heap count))
      ((fn (loop i) (if (eq? i 0) () (do (f) (loop (- i 1))))) 100)
      (- (Heap count) c0)))
  (def-class Wide ()
    (static (s01 1) (s02 2) (s03 3) (s04 4) (s05 5) (s06 6) (s07 7) (s08 8) (s09 9) (s10 10)
            (s11 11) (s12 12) (s13 13) (s14 14) (s15 15) (s16 16) (s17 17) (s18 18) (s19 19) (s20 20)
            (s21 21) (s22 22) (s23 23) (s24 24) (s25 25) (s26 26) (s27 27) (s28 28) (s29 29) (s30 30)
            (s31 31) (s32 32) (s33 33) (s34 34) (s35 35) (s36 36) (s37 37) (s38 38) (s39 39) (s40 40)))
  (def %wide-first (%wide-cost (fn (_) (Wide s01))))
  (def %wide-last (%wide-cost (fn (_) (Wide s40))))
  (Wide s40 41)
  (list (< (- %wide-last %wide-first) (* 50 100)) (< (- %wide-first %wide-last) (* 50 100)) (Wide s40) (Wide s01)))
```
---
    (#t #t 41 1)

## instance fields live in slots

An instance holds its declared fields' values in numbered slots, in
constructor order: the root ancestor's fields first, then each subclass's
additions.  A method's `(field 'name)` and `(set-field! 'name v)` with a
declared name written out are the slot read and write themselves.  An
accessor used any other way finds the slot by name at run time.

### a method's access reads and writes the field

```x
(do
  (def-class P () a b
    (method swap! (self)
      (def held (field 'a))
      (set-field! 'a (field 'b))
      (set-field! 'b held)
      self))
  (def p ((new P a 1 b 2) swap!))
  (list (p a) (p b)))
```
---
    (2 1)

### a write answers the value it stored

```x
(do
  (def-class P () a
    (method put (self v) (set-field! 'a v)))
  (def p (new P a 1))
  (list (p put 5) (p a 6) (p a)))
```
---
    (5 6 6)

### a parent's method finds its fields in a subclass

The subclass adds a field and overrides a default; the parent's fields keep
their slots.

```x
(do
  (def-class A () (x 1) (y 2)
    (method xy (self) (list (field 'x) (field 'y))))
  (def-class B (extends A) (z 3) (y 20)
    (method zy (self) (list (field 'z) (field 'y))))
  (def b (new B x 10))
  (list (b xy) (b zy) ((new A) xy)))
```
---
    ((10 20) (3 20) (1 2))

### an accessor passed as a value or given a computed name

```x
(do
  (def-class P () a b
    (method by (self n) (field n))
    (method both (self) (%map1 field (list (lit a) (lit b))))
    (method put (self n v) (set-field! n v)))
  (def p (new P a 1 b 2))
  (p put (lit b) 9)
  (list (p by (lit a)) (p both) (p b)))
```
---
    (1 (1 9) 9)

### a method's own field is its own

```x
(do
  (def-class P () a
    (method own (self)
      (def field (fn (_ q) (list q (lit mine))))
      (field 'a)))
  ((new P a 1) own))
```
---
    ('a 'mine)

### a loop inside a method that calls itself self

```x
(do
  (def-class P () (n 3)
    (method sum (self)
      ((fn (self i acc) (if (eq? i 0) acc (self (- i 1) (+ acc (field 'n))))) 2 0)))
  ((new P) sum))
```
---
    6

### an undeclared key lives on the one instance

```x
(do
  (def-class P () a
    (method add (self) (set-field! 'extra 7))
    (method get (self) (field 'extra)))
  (def p (new P a 1))
  (def q (new P a 2))
  (p add)
  (list (p extra) (p get) (p extra 8) (p get)
        (%assoc-keys (%obj-fields p)) (%assoc-keys (%obj-fields q))))
```
---
    (7 7 8 8 ('extra 'a) ('a))

### a field read costs the same wherever the field stands

Reading the fortieth of forty fields walks no list: it costs what reading
the first does, to within a table step.  A write reaches the same slot.

```x
(do
  (def %slot-cost
    (fn (_ f)
      (f) (f)
      (def c0 (Heap count))
      ((fn (loop i) (if (eq? i 0) () (do (f) (loop (- i 1))))) 100)
      (- (Heap count) c0)))
  (def-class Broad ()
    f01 f02 f03 f04 f05 f06 f07 f08 f09 f10 f11 f12 f13 f14 f15 f16 f17 f18 f19 f20
    f21 f22 f23 f24 f25 f26 f27 f28 f29 f30 f31 f32 f33 f34 f35 f36 f37 f38 f39 f40
    (method head (self) (field 'f01))
    (method tail (self) (field 'f40))
    (method tail! (self v) (set-field! 'f40 v)))
  (def w (new Broad f01 1 f40 40))
  (def %head (%slot-cost (fn (_) (w head))))
  (def %tail (%slot-cost (fn (_) (w tail))))
  (w tail! 41)
  (list (< (- %tail %head) (* 50 100)) (< (- %head %tail) (* 50 100)) (w tail) (w head)))
```
---
    (#t #t 41 1)
