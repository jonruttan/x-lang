# Fixed: fixed-point arithmetic on plain integers
# @weight 1

A fixed-point value is an integer holding a number times 2^k. Operands and
answers are 32-bit signed; products and quotients are exact through 64 bits
on any word. The sweeps pin one answer for an 8-byte word and a 4-byte one.

## products

### a product is shifted down by the fraction bits

```x
(import x/num/fixed fixed*)
(write (list (fixed* 98304 163840 16) (fixed* 1073741824 1073741824 30) (fixed* 2147483647 65536 16) (fixed* 7 9 0)))
```
---
    (245760 1073741824 2147483647 63)

### a negative product rounds down

```x
(import x/num/fixed fixed*)
(write (list (fixed* -98304 163840 16) (fixed* -1 1 16) (fixed* -3 1 1) (fixed* -2147483647 2 1) (fixed* -65536 65536 32) (fixed* 0 -5 8)))
```
---
    (-245760 -1 -2 -2147483647 -1 0)

### a sweep of products

```x
(import x/num/fixed fixed*)
(import x/core/doors int& int* int+ int- int= int>>)
(def %fx-next (fn (_ x) (int& (int+ (int* x 1103515245) 12345) 2147483647)))
(def %fx-sweep*
  (fn (self i x acc)
    (if (int= i 0) acc
      (self (int- i 1) (%fx-next (%fx-next x))
            (int& (int+ (int* acc 31)
                        (fixed* (int- (%fx-next x) 1073741824)
                                (int- (int>> (%fx-next (%fx-next x)) 16) 16384) 16))
                  1073741823)))))
(write (%fx-sweep* 2000 1 0))
```
---
    287266345

## quotients

### a quotient gains the fraction bits

```x
(import x/num/fixed fixed/)
(write (list (fixed/ 98304 163840 16) (fixed/ -98304 163840 16) (fixed/ 98304 -163840 16) (fixed/ 440000 44100000 32) (fixed/ 7 2 0) (fixed/ 1 3 31)))
```
---
    (39321 -39321 -39321 42852281 3 715827882)

### a sweep of quotients

```x
(import x/num/fixed fixed/)
(import x/core/doors int& int* int+ int- int= int>>)
(def %fx-next (fn (_ x) (int& (int+ (int* x 1103515245) 12345) 2147483647)))
(def %fx-sweep/
  (fn (self i x acc)
    (if (int= i 0) acc
      (self (int- i 1) (%fx-next (%fx-next x))
            (int& (int+ (int* acc 31)
                        (fixed/ (int- (int>> (%fx-next x) 16) 16384)
                                (int+ (int>> (%fx-next (%fx-next x)) 16) 1) 16))
                  1073741823)))))
(write (%fx-sweep/ 500 1 0))
```
---
    1013654612

## scaling by a ratio

### a value times a ratio

```x
(import x/num/fixed fixed*/)
(write (list (fixed*/ 1000000 44100 1000) (fixed*/ 2000000000 3 4) (fixed*/ -2000000000 3 4) (fixed*/ 2000000000 -3 -4) (fixed*/ 7 7 7)))
```
---
    (44100000 1500000000 -1500000000 1500000000 7)

### a sweep of ratios

```x
(import x/num/fixed fixed*/)
(import x/core/doors int& int* int+ int- int= int>>)
(def %fx-next (fn (_ x) (int& (int+ (int* x 1103515245) 12345) 2147483647)))
(def %fx-sweep*/
  (fn (self i x acc)
    (if (int= i 0) acc
      (self (int- i 1) (%fx-next (%fx-next (%fx-next x)))
            (int& (int+ (int* acc 31)
                        (fixed*/ (int- (%fx-next x) 1073741824)
                                 (int- (int>> (%fx-next (%fx-next x)) 16) 16384)
                                 (int+ (int>> (%fx-next (%fx-next (%fx-next x))) 17) 16384)))
                  1073741823)))))
(write (%fx-sweep*/ 500 1 0))
```
---
    636614643

## values

### a ratio rounds to the nearest

```x
(import x/num/fixed fixed-ratio)
(write (list (fixed-ratio 3 4 16) (fixed-ratio 1 10 16) (fixed-ratio -1 3 16) (fixed-ratio 1 3 32) (fixed-ratio 5 2 0) (fixed-ratio -5 2 0)))
```
---
    (49152 6554 -21845 1431655765 3 -3)

### whole numbers in and out

```x
(import x/num/fixed fixed fixed-floor fixed-round fixed-clamp)
(write (list (fixed 3 16) (fixed-floor 98304 16) (fixed-floor -98304 16) (fixed-round 98304 16) (fixed-round 98303 16) (fixed-round 5 0) (fixed-clamp 40000 -32768 32767) (fixed-clamp -40000 -32768 32767) (fixed-clamp 5 -32768 32767)))
```
---
    (196608 1 -2 2 1 5 32767 -32768 5)

## roots

### a root is the largest whose square is not past the value

```x
(import x/num/fixed fixed-sqrt)
(write (list (fixed-sqrt 0 16) (fixed-sqrt 65536 16) (fixed-sqrt 131072 16) (fixed-sqrt 9 0) (fixed-sqrt 10 0) (fixed-sqrt 1 32) (fixed-sqrt 2147483647 30)))
```
---
    (0 65536 92681 3 3 65536 1518500249)

### a root past 31 bits stops at the top, and a negative has none

```x
(import x/num/fixed fixed-sqrt)
(write (list (fixed-sqrt 2147483647 32) (guard (e 'raised) (fixed-sqrt -1 16))))
```
---
    (2147483647 'raised)

### a sweep of roots, each held to its definition, and the same on either word

The definition is checked in plain integers, which hold v * 2^k and r^2
only on an 8-byte word; on a 4-byte word the sum of the roots, the same
there as here, holds them to the 8-byte answers.

```x
(import x/num/fixed fixed-sqrt)
(import x/core/doors int& int* int+ int- int< int<< int=)
(def %fx-next (fn (_ x) (int& (int+ (int* x 1103515245) 12345) 2147483647)))
(def %fx-sweep-sqrt
  (fn (self i x bad acc)
    (if (int= i 0) (list bad acc)
      ((fn (_ v k)
         ((fn (_ r)
            (def n (int<< v k))
            (self (int- i 1) (%fx-next x)
                  (if (if (int< n (int* r r)) #t (if (int< r 2147483647) (not (int< n (int* (int+ r 1) (int+ r 1)))) #f)) (int+ bad 1) bad)
                  (int& (int+ (int* acc 31) r) 1073741823)))
          (fixed-sqrt v k)))
       (%fx-next x) (int& (%fx-next (%fx-next x)) 31)))))
((fn (_ got) (write (list (if (int< 4 %word-size) (first got) 0) (List ref 1 got)))) (%fx-sweep-sqrt 500 1 0 0))
```
---
    (0 5962144)

## angles

### the angle of a point, in radians at the bits asked for

```x
(import x/num/fixed fixed-atan2)
(write (list (fixed-atan2 0 1 16) (fixed-atan2 1 1 16) (fixed-atan2 1 0 16) (fixed-atan2 1 -1 16) (fixed-atan2 0 -1 16)
             (fixed-atan2 -1 -1 16) (fixed-atan2 -1 0 16) (fixed-atan2 -1 1 16) (fixed-atan2 0 0 16)))
```
---
    (0 51472 102944 154416 205887 -154416 -102944 -51472 0)

### the scale of the point does not matter, and the bits run to 29

```x
(import x/num/fixed fixed-atan2)
(write (list (fixed-atan2 3 4 29) (fixed-atan2 3000 4000 29) (fixed-atan2 1610612736 2147483647 29) (fixed-atan2 1 2 0)
             (guard (e 'raised) (fixed-atan2 1 1 30))))
```
---
    (345477027 345477027 345477027 0 'raised)

### a sweep of angles

```x
(import x/num/fixed fixed-atan2)
(import x/core/doors int& int* int+ int- int=)
(def %fx-next (fn (_ x) (int& (int+ (int* x 1103515245) 12345) 2147483647)))
(def %fx-sweep-atan2
  (fn (self i x acc)
    (if (int= i 0) acc
      (self (int- i 1) (%fx-next (%fx-next x))
            (int& (int+ (int* acc 31)
                        (fixed-atan2 (int- (%fx-next x) 1073741824) (int- (%fx-next (%fx-next x)) 1073741824) 16))
                  1073741823)))))
(write (%fx-sweep-atan2 500 7 0))
```
---
    710413531

## the library alone

### importing the library leaves the reader as it was

```x
(import x/num/fixed fixed*)
(write (Tok read-str (%base) "7q16 "))
```
---
    (7 'q16)

## the literal

Once `x/num/fixed/literal` is loaded the reader takes `DIGITS[.DIGITS]qK`: the
decimal number times 2^K, as an integer. The cases read their text through
the reader's string door, so each one reads after the import has run.

### a literal reads as the scaled integer

```x
(import x/num/fixed/literal)
(write (Tok read-str (%base) "0.75q16 1q16 3.14159q16 10.5q4 0q4 0.25q32 +1.5q1 "))
```
---
    (49152 65536 205887 168 0 1073741824 3)

### a literal rounds to the nearest, a half away from zero

```x
(import x/num/fixed/literal)
(write (Tok read-str (%base) "0.1q8 -0.1q8 0.5q0 -0.5q0 0.4q0 -0.4q0 0.3333333333333333333333q16 "))
```
---
    (26 -26 1 -1 0 0 21845)

### a negative literal, and the 32-bit bounds

```x
(import x/num/fixed/literal)
(write (Tok read-str (%base) "-0.75q16 32767.9999q16 -32768q16 2147483647q0 -2147483648q0 -0.5q32 "))
```
---
    (-49152 2147483641 -2147483648 2147483647 -2147483648 -2147483648)

### a literal past 32 bits is an error where it is read

```x
(import x/num/fixed/literal)
(def %fx-refused
  (fn (_ text) (guard (e #t) (do (Tok read-str (%base) text) #f))))
(write (list (%fx-refused "32768q16 ") (%fx-refused "0.5q32 ") (%fx-refused "2147483648q0 ")
             (%fx-refused "-32768.5q16 ") (%fx-refused "99999999999q0 ") (%fx-refused "1q33 ")))
```
---
    (#t #t #t #t #t #t)

### what is not a literal reads as it did

```x
(import x/num/fixed/literal)
(write (list (Tok read-str (%base) "12 q16 (- 5 3) 7q ") (- 5 3)))
```
---
    ((12 'q16 ('- 5 3) 7 'q) 2)

### a literal in source is the integer

```x
(import x/num/fixed fixed*)
(write (list 0.75q16 (fixed* 0.75q16 0.5q16 16) (eq? 0.75q16 49152)))
```
---
    (49152 24576 #t)
