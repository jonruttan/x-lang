# Lzo: .lzo compression
# @weight 15

The compressor is checked against busybox 1.36.1's lzop, run in alpine
3.20 on the same bytes: a file of ours is right when it is the file busybox
wrote.  Short ones are carried here in hex; for the long ones each case
answers its output's size and CRC32, as busybox's gives them (gzip's
trailer).  The long inputs are made here, and were written to files for
busybox the same way: `%lz-rep` repeats a text, and `%lz-noise` is the
ZX81's generator, x*75+74 mod 65537, its low byte, with runs of 97 copied
from 3000 and from 20000 bytes back between runs of its own when mixed.
`%lz-of` compresses at a level, with block checksums or without, and with
the compressed blocks' checksums or without: `-3`, `-1`, `-3 -C`, `-1 -F`.
The long cases are past the codec's bar, so where the host has a compiled
engine it writes them, and the file builds one, which is its weight.

## short files

### nothing, at -1: the header and the zero that ends it

```x
(do (import x/codec/lzo) (import x/codec/bytes)
  (def %lz-r (Lzo compress "" 1))
  (Bytes hex (list (first %lz-r) 0 (first (rest %lz-r)))))
```
---
    "894c5a4f000d0a1a0a10102030094002010300000100000000000000000000000000105f00c100000000"

### five bytes stored, at -3, and at -1 with -C

A block that does not shrink is stored, and carries no checksum of
compressed data.

```x
(do (import x/codec/lzo) (import x/codec/bytes)
  (def %lz-hex (fn (_ r) (Bytes hex (list (first r) 0 (first (rest r))))))
  (list (%lz-hex (Lzo compress "hello" 3))
        (%lz-hex (Lzo feed (Lzo stream 1 #t #t) "hello" 0 5 #t))))
```
---
    ("894c5a4f000d0a1a0a10102030094001050300000100000000000000000000000000109400c40000000500000005062c021568656c6c6f00000000" "894c5a4f000d0a1a0a10102030094002010300000300000000000000000000000000107b00c30000000500000005062c021568656c6c6f00000000")

### a run of seven literals and a match of 23 three bytes back

```x
(do (import x/codec/lzo) (import x/codec/bytes)
  (def %lz-hex (fn (_ r) (Bytes hex (list (first r) 0 (first (rest r))))))
  (def %lz-s "abcabcabcabcabcabcabcabcabcabc")
  (list (%lz-hex (Lzo compress %lz-s 3)) (%lz-hex (Lzo block %lz-s 0 30 3))))
```
---
    ("894c5a4f000d0a1a0a10102030094001050300000100000000000000000000000000109400c40000001e0000000eb20c0b7d046162636162636135080011000000000000" "0461626361626361350800110000")

### a stream fed a piece at a time writes what one call writes

```x
(do (import x/codec/lzo) (import x/codec/bytes)
  (def %lz-z (Lzo stream 3))
  (def %lz-a (Lzo feed %lz-z "abcabcabcabcabc" 0 15 #f))
  (def %lz-b (Lzo feed %lz-z "abcabcabcabcabc" 0 15 #t))
  (Bytes hex (Bytes join (list (first %lz-a) 0 (first (rest %lz-a))) (list (first %lz-b) 0 (first (rest %lz-b))))))
```
---
    "894c5a4f000d0a1a0a10102030094001050300000100000000000000000000000000109400c40000001e0000000eb20c0b7d046162636162636135080011000000000000"

### levels past 6 are LZO1X-999, which busybox's build leaves out

```x
(do (import x/codec/lzo)
  (list (guard (e (list (e msg) (rest (Assoc entry (lit lzo) (e data))))) (Lzo stream 7))
        (guard (e (rest (Assoc entry (lit lzo) (e data)))) (Lzo compress "x" 0))))
```
---
    (("Lzo: the level is not 1 to 6" 'level) 'level)

## long files

### text in two blocks: matches running most of a block

```x
(do (import x/codec/lzo) (import x/codec/bytes) (import x/codec/crc32) (import x/core/doors int% int& int* int+ int- int/ int< int= ptr-ref ptr-set! str->ptr)
  (def %lz-sum (fn (_ r) (list (first (rest r)) (Crc32 of (first r) 0 (first (rest r))))))
  (def %lz-of (fn (_ in level checks cchecks) (%lz-sum (Lzo feed (Lzo stream level checks cchecks) (first in) (first (rest in)) (Bytes length in) #t))))
  (def %lz-rep (fn (_ s k) (let ((w (Bytes writer))) (do ((fn (self j) (if (< j k) (do (Bytes put w s) (self (+ j 1))) ())) 0) (Bytes written w)))))
  (def %lz-noise (fn (_ n mix) (let ((o (first (Bytes zeros n)))) (let ((p (str->ptr o))) (do
    ((fn (self i x) (if (int< i n) (let ((x2 (int% (int+ (int* x 75) 74) 65537)) (k (int% (int/ i 97) 3)))
       (do (if (int= (int& i 4095) 4095) (Heap collect) ())
           (ptr-set! p i
             (match ((if mix (if (int= k 0) (int< 2999 i) #f) #f) (int& (ptr-ref p (int- i 3000) 1) 255))
                    ((if mix (if (int= k 1) (int< 19999 i) #f) #f) (int& (ptr-ref p (int- i 20000) 1) 255))
                    (#t (int& x2 255))) 1)
           (self (int+ i 1) x2))) ())) 0 1)
    (list o 0 n))))))
  (def %lz-t (%lz-rep "a line of text, and it repeats\n" 10000))
  (list (%lz-of %lz-t 3 #t #f) (%lz-of %lz-t 1 #t #f) (%lz-of %lz-t 3 #t #t) (%lz-of %lz-t 1 #f #f)))
```
---
    ((1368 2473072075) (1368 2257268404) (1376 448809729) (1360 1228005623))

### one block exactly, and one byte past it

The dictionary a block leaves is the next block's: the byte past is a
block of its own, its literal found against it.

```x
(do (import x/codec/lzo) (import x/codec/bytes) (import x/codec/crc32) (import x/core/doors int% int& int* int+ int- int/ int< int= ptr-ref ptr-set! str->ptr)
  (def %lz-sum (fn (_ r) (list (first (rest r)) (Crc32 of (first r) 0 (first (rest r))))))
  (def %lz-of (fn (_ in level checks cchecks) (%lz-sum (Lzo feed (Lzo stream level checks cchecks) (first in) (first (rest in)) (Bytes length in) #t))))
  (def %lz-rep (fn (_ s k) (let ((w (Bytes writer))) (do ((fn (self j) (if (< j k) (do (Bytes put w s) (self (+ j 1))) ())) 0) (Bytes written w)))))
  (def %lz-noise (fn (_ n mix) (let ((o (first (Bytes zeros n)))) (let ((p (str->ptr o))) (do
    ((fn (self i x) (if (int< i n) (let ((x2 (int% (int+ (int* x 75) 74) 65537)) (k (int% (int/ i 97) 3)))
       (do (if (int= (int& i 4095) 4095) (Heap collect) ())
           (ptr-set! p i
             (match ((if mix (if (int= k 0) (int< 2999 i) #f) #f) (int& (ptr-ref p (int- i 3000) 1) 255))
                    ((if mix (if (int= k 1) (int< 19999 i) #f) #f) (int& (ptr-ref p (int- i 20000) 1) 255))
                    (#t (int& x2 255))) 1)
           (self (int+ i 1) x2))) ())) 0 1)
    (list o 0 n))))))
  (def %lz-t (%lz-rep "a line of text, and it repeats\n" 10000))
  (def %lz-a (Bytes sub %lz-t 0 262144))
  (def %lz-b (Bytes sub %lz-t 0 262145))
  (list (%lz-of %lz-a 3 #t #f) (%lz-of %lz-a 1 #f #f) (%lz-of %lz-b 3 #t #f) (%lz-of %lz-b 1 #f #f)))
```
---
    ((1125 1016655815) (1121 2962939379) (1138 4019881149) (1130 3086256205))

### bytes that do not compress: stored, with and without checksums

```x
(do (import x/codec/lzo) (import x/codec/bytes) (import x/codec/crc32) (import x/core/doors int% int& int* int+ int- int/ int< int= ptr-ref ptr-set! str->ptr)
  (def %lz-sum (fn (_ r) (list (first (rest r)) (Crc32 of (first r) 0 (first (rest r))))))
  (def %lz-of (fn (_ in level checks cchecks) (%lz-sum (Lzo feed (Lzo stream level checks cchecks) (first in) (first (rest in)) (Bytes length in) #t))))
  (def %lz-rep (fn (_ s k) (let ((w (Bytes writer))) (do ((fn (self j) (if (< j k) (do (Bytes put w s) (self (+ j 1))) ())) 0) (Bytes written w)))))
  (def %lz-noise (fn (_ n mix) (let ((o (first (Bytes zeros n)))) (let ((p (str->ptr o))) (do
    ((fn (self i x) (if (int< i n) (let ((x2 (int% (int+ (int* x 75) 74) 65537)) (k (int% (int/ i 97) 3)))
       (do (if (int= (int& i 4095) 4095) (Heap collect) ())
           (ptr-set! p i
             (match ((if mix (if (int= k 0) (int< 2999 i) #f) #f) (int& (ptr-ref p (int- i 3000) 1) 255))
                    ((if mix (if (int= k 1) (int< 19999 i) #f) #f) (int& (ptr-ref p (int- i 20000) 1) 255))
                    (#t (int& x2 255))) 1)
           (self (int+ i 1) x2))) ())) 0 1)
    (list o 0 n))))))
  (def %lz-n (%lz-noise 100000 #f))
  (list (%lz-of %lz-n 3 #t #f) (%lz-of %lz-n 1 #f #f)))
```
---
    ((100054 3766522298) (100050 4037101610))

### matches 3000 and 20000 back, where -1's larger dictionary finds more

```x
(do (import x/codec/lzo) (import x/codec/bytes) (import x/codec/crc32) (import x/core/doors int% int& int* int+ int- int/ int< int= ptr-ref ptr-set! str->ptr)
  (def %lz-sum (fn (_ r) (list (first (rest r)) (Crc32 of (first r) 0 (first (rest r))))))
  (def %lz-of (fn (_ in level checks cchecks) (%lz-sum (Lzo feed (Lzo stream level checks cchecks) (first in) (first (rest in)) (Bytes length in) #t))))
  (def %lz-rep (fn (_ s k) (let ((w (Bytes writer))) (do ((fn (self j) (if (< j k) (do (Bytes put w s) (self (+ j 1))) ())) 0) (Bytes written w)))))
  (def %lz-noise (fn (_ n mix) (let ((o (first (Bytes zeros n)))) (let ((p (str->ptr o))) (do
    ((fn (self i x) (if (int< i n) (let ((x2 (int% (int+ (int* x 75) 74) 65537)) (k (int% (int/ i 97) 3)))
       (do (if (int= (int& i 4095) 4095) (Heap collect) ())
           (ptr-set! p i
             (match ((if mix (if (int= k 0) (int< 2999 i) #f) #f) (int& (ptr-ref p (int- i 3000) 1) 255))
                    ((if mix (if (int= k 1) (int< 19999 i) #f) #f) (int& (ptr-ref p (int- i 20000) 1) 255))
                    (#t (int& x2 255))) 1)
           (self (int+ i 1) x2))) ())) 0 1)
    (list o 0 n))))))
  (def %lz-m (%lz-noise 120000 #t))
  (list (%lz-of %lz-m 3 #t #f) (%lz-of %lz-m 1 #t #f) (%lz-of %lz-m 3 #t #t) (%lz-of %lz-m 1 #f #f)))
```
---
    ((48022 3443296876) (47179 972932988) (48026 3574719373) (47175 1541395221))

### fed 3000 bytes a piece, the same file

```x
(do (import x/codec/lzo) (import x/codec/bytes) (import x/codec/crc32) (import x/core/doors int% int& int* int+ int- int/ int< int= ptr-ref ptr-set! str->ptr)
  (def %lz-sum (fn (_ r) (list (first (rest r)) (Crc32 of (first r) 0 (first (rest r))))))
  (def %lz-of (fn (_ in level checks cchecks) (%lz-sum (Lzo feed (Lzo stream level checks cchecks) (first in) (first (rest in)) (Bytes length in) #t))))
  (def %lz-rep (fn (_ s k) (let ((w (Bytes writer))) (do ((fn (self j) (if (< j k) (do (Bytes put w s) (self (+ j 1))) ())) 0) (Bytes written w)))))
  (def %lz-noise (fn (_ n mix) (let ((o (first (Bytes zeros n)))) (let ((p (str->ptr o))) (do
    ((fn (self i x) (if (int< i n) (let ((x2 (int% (int+ (int* x 75) 74) 65537)) (k (int% (int/ i 97) 3)))
       (do (if (int= (int& i 4095) 4095) (Heap collect) ())
           (ptr-set! p i
             (match ((if mix (if (int= k 0) (int< 2999 i) #f) #f) (int& (ptr-ref p (int- i 3000) 1) 255))
                    ((if mix (if (int= k 1) (int< 19999 i) #f) #f) (int& (ptr-ref p (int- i 20000) 1) 255))
                    (#t (int& x2 255))) 1)
           (self (int+ i 1) x2))) ())) 0 1)
    (list o 0 n))))))
  (def %lz-m (%lz-noise 120000 #t))
  (def %lz-z (Lzo stream 1))
  (def %lz-go (fn (self at size crc) (let ((k (if (< (- 120000 at) 3000) (- 120000 at) 3000)))
    (let ((r (Lzo feed %lz-z (first %lz-m) at k (= (+ at k) 120000))))
      (let ((size2 (+ size (first (rest r)))) (crc2 (Crc32 update crc (first r) 0 (first (rest r)))))
        (if (= (+ at k) 120000) (list size2 crc2) (self (+ at k) size2 crc2)))))))
  (%lz-go 0 0 0))
```
---
    (47179 972932988)

## Unlzo reads it back

### the text at -3 and the mixed bytes at -1 decode to what went in

```x
(do (import x/codec/lzo) (import x/codec/bytes) (import x/codec/crc32) (import x/core/doors int% int& int* int+ int- int/ int< int= ptr-ref ptr-set! str->ptr)
  (def %lz-sum (fn (_ r) (list (first (rest r)) (Crc32 of (first r) 0 (first (rest r))))))
  (def %lz-of (fn (_ in level checks cchecks) (%lz-sum (Lzo feed (Lzo stream level checks cchecks) (first in) (first (rest in)) (Bytes length in) #t))))
  (def %lz-rep (fn (_ s k) (let ((w (Bytes writer))) (do ((fn (self j) (if (< j k) (do (Bytes put w s) (self (+ j 1))) ())) 0) (Bytes written w)))))
  (def %lz-noise (fn (_ n mix) (let ((o (first (Bytes zeros n)))) (let ((p (str->ptr o))) (do
    ((fn (self i x) (if (int< i n) (let ((x2 (int% (int+ (int* x 75) 74) 65537)) (k (int% (int/ i 97) 3)))
       (do (if (int= (int& i 4095) 4095) (Heap collect) ())
           (ptr-set! p i
             (match ((if mix (if (int= k 0) (int< 2999 i) #f) #f) (int& (ptr-ref p (int- i 3000) 1) 255))
                    ((if mix (if (int= k 1) (int< 19999 i) #f) #f) (int& (ptr-ref p (int- i 20000) 1) 255))
                    (#t (int& x2 255))) 1)
           (self (int+ i 1) x2))) ())) 0 1)
    (list o 0 n))))))
  (import x/codec/unlzo)
  (def %lz-back (fn (_ in level) (let ((r (Lzo compress (first in) level 0 (Bytes length in))))
    (let ((d (Unlzo decode (first r) 0 (first (rest r))))) (%lz-sum d)))))
  (list (%lz-back (%lz-rep "a line of text, and it repeats\n" 10000) 3) (%lz-back (%lz-noise 120000 #t) 1)))
```
---
    ((310000 1229164722) (120000 3625701032))
