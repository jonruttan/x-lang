# Lzo JIT engine

# @weight 15

The compiled block compressor behind `(Lzo jit!)`.  It is adopted only after
writing, for the codec's check inputs, the blocks the pure-x loop writes;
these cases re-prove agreement through the class, and read a file the
engine wrote back with `Unlzo`.  The file builds a compiled engine, which
is its weight.  `%lj-fill` puts bytes into a region: 0 a repeat of three
bytes, 1 varied text with repeats at many distances, 2 bytes from a
generator that hardly repeat, 200 in each 1000 of them copied from 3000
back.

## the engine builds and is adopted

### jit! reports the engine active, and is idempotent

```x
(do (import x/codec/lzo)
  (display (list (Lzo jit!) (Lzo jit!) ((Compiled named (lit lzo)) state))))
```
---
    (#t #t compiled)

## what the engine writes

### the same blocks as the pure-x loop, for each kind of input, at -3 and at -1

The blocks are under the codec's bar, so the pure-x loop writes them until
the engine is asked for; then they are written again through it.

```x
(do (import x/codec/lzo) (import x/core/doors int% int& int* int+ int- int/ int< int= mem-cmp ptr-ref ptr-set! str->ptr str-make)
  (def %lj-fill (fn (_ which n)
    (def r (str-make n))
    (def p (str->ptr r))
    ((fn (self i s) (if (int< i n)
       (do (ptr-set! p i
             (match ((int= which 0) (int+ 97 (int% i 3)))
                    ((int= which 1) (int+ 97 (int% (int+ (int* i i) (int/ i 7)) 23)))
                    ((if (int< 2999 i) (int< (int% i 1000) 200) #f) (int& (ptr-ref p (int- i 3000) 1) 255))
                    (#t (int& s 255))) 1)
           (self (int+ i 1) (int% (int+ (int* s 75) 74) 65537)))
       ())) 0 1)
    r))
  (def %lj-inputs (list (pair (%lj-fill 0 600) 600) (pair (%lj-fill 1 5000) 5000) (pair (%lj-fill 2 12000) 12000)))
  (def %lj-write (fn (_ level) (List map (fn (_ c) (Lzo block (first c) 0 (rest c) level)) %lj-inputs)))
  (def %lj-pure (list (%lj-write 3) (%lj-write 1)))
  (Lzo jit!)
  (def %lj-jit (list (%lj-write 3) (%lj-write 1)))
  (def %lj-same? (fn (_ a b) (if (int= (first (rest a)) (first (rest b)))
    (int= 0 (mem-cmp (str->ptr (first a)) (str->ptr (first b)) (first (rest a)))) #f)))
  (write (List map (fn (_ k) (List map (fn (_ i) (%lj-same? (List ref i (List ref k %lj-pure)) (List ref i (List ref k %lj-jit)))) (list 0 1 2))) (list 0 1))))
```
---
    ((#t #t #t) (#t #t #t))

### 40000 bytes in a file, read back by Unlzo

Past the codec's bar, so the engine is the writer without asking.

```x
(do (import x/codec/lzo) (import x/codec/unlzo) (import x/core/doors int% int& int* int+ int- int/ int< int= mem-cmp ptr-ref ptr-set! str->ptr str-make)
  (def %lj-fill (fn (_ which n)
    (def r (str-make n))
    (def p (str->ptr r))
    ((fn (self i s) (if (int< i n)
       (do (ptr-set! p i
             (match ((int= which 0) (int+ 97 (int% i 3)))
                    ((int= which 1) (int+ 97 (int% (int+ (int* i i) (int/ i 7)) 23)))
                    ((if (int< 2999 i) (int< (int% i 1000) 200) #f) (int& (ptr-ref p (int- i 3000) 1) 255))
                    (#t (int& s 255))) 1)
           (self (int+ i 1) (int% (int+ (int* s 75) 74) 65537)))
       ())) 0 1)
    r))
  (def %lj-in (%lj-fill 2 40000))
  (def %lj-z (Lzo compress %lj-in 3 0 40000))
  (def %lj-back (Unlzo decode (first %lj-z) 0 (first (rest %lj-z))))
  (display (list ((Compiled named (lit lzo)) state) (int< (first (rest %lj-z)) 40000) (first (rest %lj-back))
    (int= 0 (mem-cmp (str->ptr %lj-in) (str->ptr (first %lj-back)) 40000)))))
```
---
    (compiled #t 40000 #t)
