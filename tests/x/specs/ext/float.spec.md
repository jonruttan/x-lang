# @lib ../tests/x/lib/float.x
# @weight 4

## the payload is the double's bits, in as many words as the machine needs

An INTEGER where the word holds all 64 bits; a VECTOR of two words, the low
word first, on a 4-byte word.  1.5 is 0x3FF8000000000000: a high word of
1073217536 and a low word of 0.

### one word or two, by %word-size

```x
(do
  (def p (first 1.5))
  (if (= %word-size 8)
    (= p 4609434218613702656)
    (and (Vector vector? p) (= (Vector ref 0 p) 0) (= (Vector ref 1 p) 1073217536))))
```
---
    #t

### the words of a result read back the same way

```x
(do
  (def p (first (Float + 1.0 0.5)))
  (if (= %word-size 8)
    (= p 4609434218613702656)
    (and (= (Vector ref 0 p) 0) (= (Vector ref 1 p) 1073217536))))
```
---
    #t

## float literals

### parses simple float

```x
3.14
```
---
    3.14

### parses integer-like float

```x
1.0
```
---
    1.0

### parses negative float

```x
-7.5
```
---
    -7.5

### parses small float

```x
0.5
```
---
    0.5

### parses large float

```x
12345.6789
```
---
    12345.6789

### parses an exponent after the fraction

```x
(list 2.5e3 1.5E2 -3.969683028665376e+01 7.0e-3 1.0e0)
```
---
    (2500.0 150.0 -39.6968302866538 0.007 1.0)

### an exponent reaches far past the digits a float prints

```x
(list (< 0.0 1.0e-300) (< 1.0e-300 1.0e-299) (< 1.0e300 1.0e301))
```
---
    (#t #t #t)

### float? true for float

```x
(Float float? 3.14)
```
---
    #t

### float? false for integer

```x
(Float float? 42)
```
---
    #f

### float? false for string

```x
(Float float? "3.14")
```
---
    #f

## type convert handler

### convert int to float

```x
(Convert to 42 (Float type))
```
---
    42.0

### convert result is float

```x
(Float float? (Convert to 42 (Float type)))
```
---
    #t

### convert float to float is identity

```x
(def x 3.14) (eq? (Convert to x (Float type)) x)
```
---
    #t

### convert string to float

```x
(Float float? (Convert to "3.14" (Float type)))
```
---
    #t

### convert nil returns nil

```x
(null? (Convert to () (Float type)))
```
---
    #t

### convert negative int

```x
(Convert to -5 (Float type))
```
---
    -5.0

### convert zero

```x
(Convert to 0 (Float type))
```
---
    0.0

## float conversions

### from converts int

```x
(Float from 5)
```
---
    5.0

### from converts a whole number of either sign, zero, and one past a machine word

A machine integer is made a float without the catalogue's search; a
Bigint still goes by the catalogue.

```x
(import x/num/bigint)
(list (Float from -7) (Float from 0) (Float * (Float from 3) 0.5)
      (Float from (* 1000000000000 1000000000000)))
```
---
    (-7.0 0.0 1.5 1.0e+24)

### from converts a string the reader reads as one number

```x
(list (Float from "2.5") (Float from "-3.969683028665376e+01") (Float from "3") (Float from " 0.5 "))
```
---
    (2.5 -39.6968302866538 3.0 0.5)

### from rounds an integer string of any size

```x
(list (Float from "123456789012345678") (Float from "12345678901234567890123"))
```
---
    (1.23456789012346e+17 1.23456789012346e+22)

### from result is float

```x
(Float float? (Float from 5))
```
---
    #t

### from float identity

```x
(def x 3.14) (eq? (Float from x) x)
```
---
    #t

### ->int truncates

```x
(Float ->int 3.14)
```
---
    3

### ->int rounds toward zero

```x
(Float ->int 9.99)
```
---
    9

### str->float and back

```x
(Float bits->str (Float str->bits "2.718"))
```
---
    "2.718"

### int->float and back

```x
(Float bits->int (Float int->bits 42))
```
---
    42

## float arithmetic (Float + f- f* f/)

### f+ addition

```x
(Float + 1.5 2.5)
```
---
    4.0

### f- subtraction

```x
(Float - 10.0 3.5)
```
---
    6.5

### f* multiplication

```x
(Float * 3.0 4.0)
```
---
    12.0

### f/ division

```x
(Float / 10.0 4.0)
```
---
    2.5

### f/ non-integer result

```x
(Float / 1.0 3.0)
```
---
    0.333333333333333

## generic arithmetic with floats

### + two floats

```x
(+ 1.5 2.5)
```
---
    4.0

### + int and float

```x
(+ 1 2.5)
```
---
    3.5

### + float and int

```x
(+ 2.5 1)
```
---
    3.5

### + three with float

```x
(+ 1 2 3.0)
```
---
    6.0

### - two floats

```x
(- 10.0 3.5)
```
---
    6.5

### - negate float

```x
(- 3.14)
```
---
    -3.14

### * two floats

```x
(* 3.0 4.0)
```
---
    12.0

### * int and float

```x
(* 2 3.5)
```
---
    7.0

### / two floats

```x
(/ 10.0 4.0)
```
---
    2.5

### / int and float

```x
(/ 7 2.0)
```
---
    3.5

### + integers unchanged

```x
(+ 1 2 3)
```
---
    6

### * integers unchanged

```x
(* 2 3 4)
```
---
    24

## % with floats (fmod)

### % smaller by larger is the dividend

```x
(% 1.2 1.4)
```
---
    1.2

### % larger by smaller

```x
(% 1.4 1.2)
```
---
    0.2

### % float by float

```x
(% 7.5 2.0)
```
---
    1.5

### % truncates toward zero (C semantics)

```x
(% -7.5 2.0)
```
---
    -1.5

### % float by int promotes

```x
(% 5.5 2)
```
---
    1.5

### % integers unchanged

```x
(% 7 3)
```
---
    1

## float comparisons

### f< true

```x
(Float < 1.5 2.5)
```
---
    #t

### f< false

```x
(Float < 2.5 1.5)
```
---
    #f

### f= true

```x
(Float = 1.0 1.0)
```
---
    #t

### f= false

```x
(Float = 1.0 2.0)
```
---
    #f

## generic comparisons with floats

### < with floats

```x
(< 1.5 2.5)
```
---
    #t

### > with floats

```x
(> 3.0 2.0)
```
---
    #t

### = with floats

```x
(= 1.0 1.0)
```
---
    #t

### <= with floats

```x
(<= 2.0 2.0)
```
---
    #t

### >= with floats

```x
(>= 3.0 2.0)
```
---
    #t

### < int and float

```x
(< 1 2.5)
```
---
    #t

### > float and int

```x
(> 3.5 2)
```
---
    #t

### = int and float

```x
(= 2 2.0)
```
---
    #t

### < integers still work

```x
(< 1 2)
```
---
    #t

### = integers still work

```x
(= 5 5)
```
---
    #t

## math functions

### fsin of 0

```x
(Float sin (Float from 0))
```
---
    0.0

### fcos of 0

```x
(Float cos (Float from 0))
```
---
    1.0

### fsqrt of 4

```x
(Float sqrt 4.0)
```
---
    2.0

### fsqrt of 2

```x
(Float sqrt 2.0)
```
---
    1.4142135623731

### fabs positive

```x
(Float abs 3.14)
```
---
    3.14

### fabs negative

```x
(Float abs (- 3.14))
```
---
    3.14

### ffloor

```x
(Float floor 3.7)
```
---
    3.0

### fceil

```x
(Float ceil 3.2)
```
---
    4.0

### fround

```x
(Float round 3.5)
```
---
    4.0

### fexp of 0

```x
(Float exp (Float from 0))
```
---
    1.0

### flog of 1

```x
(Float log 1.0)
```
---
    0.0

### fpow 2^10

```x
(Float pow 2.0 10.0)
```
---
    1024.0

## float constants

### pi is approximately 3.14159

```x
(> (Float pi) 3.14)
```
---
    #t

### pi is approximately 3.14159 upper

```x
(< (Float pi) 3.15)
```
---
    #t

### e is approximately 2.71828

```x
(> (Float e) 2.71)
```
---
    #t

### e is approximately 2.71828 upper

```x
(< (Float e) 2.72)
```
---
    #t

## float predicates

### number? true for integer

```x
(number? 42)
```
---
    #t

### number? true for float

```x
(number? 3.14)
```
---
    #t

### number? false for string

```x
(number? "hello")
```
---
    #f

### integer? true for int

```x
(Float integer? 42)
```
---
    #t

### integer? false for float

```x
(Float integer? 3.14)
```
---
    #f

### float? true for float

```x
(Float float? 3.14)
```
---
    #t

### float? false for int

```x
(Float float? 42)
```
---
    #f

### inexact? true for float

```x
(Float inexact? 3.14)
```
---
    #t

### inexact? false for int

```x
(Float inexact? 42)
```
---
    #f

## float in data structures

### float in list

```x
(list 1.5 2.5 3.5)
```
---
    (1.5 2.5 3.5)

### float in pair

```x
(pair 1.5 2.5)
```
---
    (1.5 . 2.5)

### float in variable

```x
(def x 3.14) x
```
---
    3.14

### map with floats

```x
(List map (fn (_ x) (* x 2.0)) (list 1.0 2.0 3.0))
```
---
    (2.0 4.0 6.0)

### filter with floats

```x
(List filter (fn (_ x) (> x 2.0)) (list 1.0 2.5 3.0 0.5))
```
---
    (2.5 3.0)

### fold with floats

```x
(List fold + 0.0 (list 1.0 2.0 3.0))
```
---
    6.0

### float in vector

```x
(Vector of 1.5 2.5 3.5)
```
---
    #(1.5 2.5 3.5)

## float edge cases

### very small float

```x
(> 0.001 (Float from 0))
```
---
    #t

### negative float

```x
(- 3.14)
```
---
    -3.14

### float zero

```x
(Float = 0.0 (Float from 0))
```
---
    #t

### mixed arithmetic chain

```x
(+ (* 2.0 3.0) (/ 10.0 5.0))
```
---
    8.0


## N5: count/index seats coerce through the tower

### a float count truncates via the registered converter

```x
(list (List take 2.75 (list 1 2 3 4)) (List ref 1.25 (list 10 20 30)))
```
---
    ((1 2) 20)

## floats keep their point (#45 R4)

### an int-valued float prints as a float

```x
(list 1.0 (Float / 4.0 2.0))
```
---
    (1.0 2.0)

## unconvertible operands raise, not crash the engine

A conversion-catalogue miss used to return silent nil, which reached the
unchecked `(first)`/FFI seats and segfaulted the engine. The door in
float.x raises instead; the Convert dispatcher's silent-nil miss policy
is unchanged.

### from on a list raises type, not silent nil

```x
(Float from (list 1))
```
---
    Error: type: Float from: not convertible to FLOAT

### from on a string that is not one number raises type

The string is read as source is: one form, and that a number.

```x
(List map (fn (_ s) (guard (e (Err label e)) (Float from s)))
  (list "abc" "2.5x" "" "2.5 3" "\"2.5\"" "(2.5)" "2.5e" "2.5e+" "1e3"))
```
---
    ('type 'type 'type 'type 'type 'type 'type 'type 'type)

### from on a symbol raises type

```x
(guard (e (Err label e)) (Float from 'x))
```
---
    'type

### a mixed op with an unconvertible operand raises type, not a crash

```x
(Float + 1.0 (list 1))
```
---
    Error: type: Float: operand not convertible to FLOAT

### ->int on a non-number raises type

```x
(Float ->int (list 1))
```
---
    Error: type: Float ->int: not a float

### ->int int passthrough keeps exact identity

```x
(Float ->int 5)
```
---
    5

### the Convert-level miss stays silent nil (policy unchanged)

```x
(null? (Convert to (list 1) (Float type)))
```
---
    #t

## the math tail (#363)

### log2, log10, hypot

```x
(list (Float log2 8.0) (Float log10 1000.0) (Float hypot 3.0 4.0))
```
---
    (3.0 3.0 5.0)

### the constants: pi, e, tau; tau is 2*pi

```x
(list (Float pi) (Float e) (Float = (Float tau) (Float * 2.0 (Float pi))))
```
---
    (3.14159265358979 2.71828182845905 #t)

### nan? is #t only for a NaN float

```x
(list (Float nan? (/ 0.0 0.0)) (Float nan? (/ 1.0 0.0))
      (Float nan? 1.5) (Float nan? 42))
```
---
    (#t #f #f #f)

### inf? sees both signs, not NaN, not finite

```x
(list (Float inf? (/ 1.0 0.0)) (Float inf? (/ -1.0 0.0))
      (Float inf? (/ 0.0 0.0)) (Float inf? 1.5))
```
---
    (#t #t #f #f)

### finite? is total: ints and finite floats in, specials and non-numbers out

```x
(list (Float finite? 42) (Float finite? 1.5)
      (Float finite? (/ 1.0 0.0)) (Float finite? (/ 0.0 0.0))
      (Float finite? "x"))
```
---
    (#t #t #f #f #f)

## the libm door

### a selective import binds a libm function the float file does not

```x
((fn (_)
   (import x/num/float libm-fn)
   (def spec-erf (libm-fn (lit spec-erf) "d->d" "erf"))
   (def spec-copysign (libm-fn (lit spec-copysign) "dd->d" "copysign"))
   (list (spec-erf 0.0) (spec-copysign 2.0 -1.0))))
```
---
    (0.0 -2.0)

### "ii->d" calls a function of two integers or pointers answering a double: strtod, its end pointer written

```x
((fn (_)
   (import x/num/float libm-fn)
   (def spec-strtod (libm-fn (lit spec-strtod) "ii->d" "strtod"))
   (def spec-end ((prim-ref (lit ptr) (lit alloc)) 8))
   (def spec-bits (spec-strtod "2.5e3xyz" spec-end))
   (list (= spec-bits (first 2500.0))
         ((prim-ref (lit ptr) (lit ref))
           (Ptr from-int ((prim-ref (lit ptr) (lit ref-word)) spec-end 0)) 0 1))))
```
---
    (#t 120)

### "di->d" and "dp->d" call a function of a double and an integer or pointer: ldexp, and frexp with its exponent written

```x
((fn (_)
   (import x/num/float libm-fn)
   (def spec-ldexp (libm-fn (lit spec-ldexp) "di->d" "ldexp"))
   (def spec-frexp (libm-fn (lit spec-frexp) "dp->d" "frexp"))
   (def spec-exp ((prim-ref (lit ptr) (lit alloc)) 8))
   (list (= (spec-ldexp (first 0.625) 2) (first 2.5))
         (= (spec-ldexp (first 3.0) -1) (first 1.5))
         (= (spec-frexp (first 2.5) spec-exp) (first 0.625))
         ((prim-ref (lit ptr) (lit ref)) spec-exp 0 4))))
```
---
    (#t #t #t 2)

### with no name, a stub by its label: 0.1 to a single and back, and 16777217 to one

A double's bit pattern is the word's (an INTEGER on an 8-byte word, two
words on a 4-byte one), so the doubles are spelled through `str->bits`; a
single's thirty-two bits are an INTEGER on either.  0.1 as a single is
0x3DCCCCCD, which widens to 0.100000001490116119384765625 exactly.

```x
((fn (_)
   (import x/num/float libm-fn)
   (def spec-d->f (libm-fn (lit spec-d->f) "d->f" ()))
   (def spec-f->d (libm-fn (lit spec-f->d) "f->d" ()))
   (def spec-i->f (libm-fn (lit spec-i->f) "i->f" ()))
   (list (spec-d->f (Float str->bits "0.1"))
         (equal? (spec-f->d 1036831949) (Float str->bits "0.100000001490116119384765625"))
         (spec-i->f 16777217))))
```
---
    (1036831949 #t 1266679808)

## printing

The printer is x (lib/x/num/float.x): exact digits from bigint, rounded to
15 significant digits ties to even, laid out as C's `%.15g`, with `.0`
kept on an integral value and before an exponent without a point, so it
reads back as a float.

### fifteen significant digits, rounded

```x
(list (Float from "0.30000000000000004") (/ 1.0 3.0) (Float from "123456789012345678"))
```
---
    (0.3 0.333333333333333 1.23456789012346e+17)

### the exponent form below 1e-4 and from 1e15

```x
(list (Float from "1.0e-5") (Float from "0.0001") (Float from "1.0e15") (Float from "1.0e14"))
```
---
    (1.0e-05 0.0001 1.0e+15 100000000000000.0)

### the extremes: largest finite, smallest subnormal, a big exponent

```x
(list (Float from "1.7976931348623157e308") (Float from "5.0e-324") (Float from "1.0e100"))
```
---
    (1.79769313486232e+308 4.94065645841247e-324 1.0e+100)

### signed zero, the infinities, NaN

```x
(list (- 0.0 0.0) (* -1.0 0.0) (/ 1.0 0.0) (/ -1.0 0.0) (/ 0.0 0.0))
```
---
    (0.0 -0.0 inf -inf nan)

### a printed float reads back as the same float

```x
(let ((x (/ 2.0 7.0)))
  (list x (Float from (Str8 str x))))
```
---
    (0.285714285714286 0.285714285714286)

## comparisons with NaN

### NaN is neither less than, equal to, nor greater than anything

```x
(let ((n (/ 0.0 0.0)))
  (list (< n 1.0) (< 1.0 n) (= n n) (> n 1.0)))
```
---
    (#f #f #f #f)

## a libm closure held by a scoped module

The harness imports `scoped/held` (tests/x/fixtures/libm), which binds erf
through `libm-fn` under a private name of its own module. From a state image
the row's cell was emptied by the writer and refilled by the recache hook;
the module's name was left alone both times, since float's module cannot
reach it.

### the held closure answers after the boot

```x
(do (import scoped/held held-erf)
    (list (> (held-erf 1.0) 0.84) (< (held-erf 1.0) 0.85) (= (held-erf 0.0) 0.0)))
```
---
    (#t #t #t)

## a state image after a float read from text

The first conversion from text makes the text base and its handler lists,
which hold the tower's compiled entry tests.  The image writer switches each
compiled entry's binding to its interpreted twin, but a list made before that
still holds the native one, which no image can name; the transient thunk
drops the lists with the base, and the next conversion makes both again.

### an image of xenon that read a float at load writes

The library (tests/x/fixtures/floatimg/image.x) loads xenon and reads a float
from text.  The writer runs in a child, and the child prints its answer as one line.

```x
(do
  (import x/sys/posix)
  (def %fli-child (Sys fork))
  (when (= %fli-child 0)
    (Sys exec "/bin/sh"
      (list "-c"
        (Str append
          "d=$(mktemp -d) && sh tools/dev/image-build.sh"
          " tests/x/fixtures/floatimg/image.x $d/out > /dev/null 2>&1;"
          " l=$d/out/image.x.log; echo $(grep '^12' $l) $(grep -o 'unnameable: [0-9]*' $l)"
          " $(test -s $d/out/image.x.ximg && echo written); rm -rf \"$d\""))))
  (Sys wait %fli-child)
  ())
```
---
    12.375 unnameable: 0 written
