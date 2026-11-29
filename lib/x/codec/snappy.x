; snappy.x -- Snappy: decompression of the raw Snappy block format in pure x-lang.
;
; Parquet pages, and much else written by DuckDB, Arrow and their kin, are
; Snappy-compressed by default.  A block is a varint, the length of what it
; decompresses to, then elements to the end of the input: a literal, bytes
; copied from the input, or a copy of bytes already written, an offset back
; and a length.  The tag byte's low two bits say which: 00 a literal, whose
; length less one is in the tag's upper six bits, or in the 1-4 bytes that
; follow when those read 60-63; 01 a copy of 4-11 bytes with an 11-bit
; offset, three bits of it in the tag and a byte after; 10 and 11 copies of
; 1-64 bytes with a 2-byte and a 4-byte offset.  Every number is little-
; endian.  A copy may overlap what it writes, and then repeats it.
;
; Input is a byte region, a start and a length, so a NUL is a byte like any
; other; output is a (str make) region of the declared length, as Inflate's
; is.  A malformed block raises a label 'value naming what was wrong.
(module x/codec/snappy)

(import x/type/vector)

(import x/core/doors int& int+ int- int->ptr int< int<< int= int>> int| mem-copy obj-ref obj-set! ptr->int ptr-ref ptr-set! str->ptr str-byte-len str-make)

; The comparisons and bit operations go through the int doors, as
; Inflate's do: the generic ones dispatch through the tower.  There is no
; int > or >=: a > b is written (int< b a).

; A block's state, in the slots of one vector (slot k holds field k): the
; input's address, its length and how much of it is read; the output
; region, its address, the declared length and how much of it is written.
(def %IN 1)
(def %INLEN 2)
(def %INCNT 3)
(def %OUT 4)
(def %OUTP 5)
(def %OUTLEN 6)
(def %OUTCNT 7)

(def %fail (fn (_ what) (Err raise (lit value) (Str8 append "Snappy: " what) ())))

(def %at (fn (_ p off) (int->ptr (int+ (ptr->int p) off))))

; The paths below run once an element or a byte, so they are written in
; primitives alone, as Inflate's are: def in a body, if, do and self-calls
; of top-level functions.

; The next input byte.
(def %byte
  (fn (_ s)
    (def i (obj-ref s %INCNT))
    (if (int= i (obj-ref s %INLEN)) (%fail "the input ends inside an element") ())
    (obj-set! s %INCNT (int+ i 1))
    (int& (ptr-ref (obj-ref s %IN) i 1) 255)))

; The declared length: seven bits a byte, least significant first, the
; high bit set on every byte but the last.  Five bytes hold 32 bits.
(def %varint
  (fn (self s shift acc)
    (if (int< 28 shift) (%fail "a declared length of more than five bytes") ())
    (def i (obj-ref s %INCNT))
    (if (int= i (obj-ref s %INLEN)) (%fail "the input ends inside the declared length") ())
    (obj-set! s %INCNT (int+ i 1))
    (def b (int& (ptr-ref (obj-ref s %IN) i 1) 255))
    (def v (int| acc (int<< (int& b 127) shift)))
    (if (int= (int& b 128) 0) v (self s (int+ shift 7) v))))

; An n-byte little-endian number from the input, byte k of it next.
(def %le
  (fn (self s k n acc)
    (if (int= k n) acc
      (self s (int+ k 1) n (int| acc (int<< (%byte s) (int<< k 3)))))))

; Room for len more bytes inside the declared length.
(def %room
  (fn (_ s len)
    (if (int< (obj-ref s %OUTLEN) (int+ (obj-ref s %OUTCNT) len))
      (%fail "the output runs past the declared length")
      ())))

; len bytes copied from the input.
(def %literal!
  (fn (_ s len)
    (%room s len)
    (def i (obj-ref s %INCNT))
    (if (int< (obj-ref s %INLEN) (int+ i len)) (%fail "the input ends inside a literal") ())
    (def cnt (obj-ref s %OUTCNT))
    (mem-copy (%at (obj-ref s %OUTP) cnt) (%at (obj-ref s %IN) i) len)
    (obj-set! s %INCNT (int+ i len))
    (obj-set! s %OUTCNT (int+ cnt len))))

; Copy len bytes from off back, a byte at a time: the two may overlap,
; and a run repeats what it has just written.
(def %copy-bytes!
  (fn (self p at off k len)
    (if (int< k len)
      (do (ptr-set! p (int+ at k) (int& (ptr-ref p (int- (int+ at k) off) 1) 255) 1)
          (self p at off (int+ k 1) len))
      ())))

; len bytes copied from off bytes back in the output.
(def %copy!
  (fn (_ s off len)
    (if (int= off 0) (%fail "a copy offset of 0") ())
    (def cnt (obj-ref s %OUTCNT))
    (if (int< cnt off) (%fail "a copy offset before the start of the output") ())
    (%room s len)
    (def p (obj-ref s %OUTP))
    (if (int< off len)
      (%copy-bytes! p cnt off 0 len)
      (mem-copy (%at p cnt) (%at p (int- cnt off)) len))
    (obj-set! s %OUTCNT (int+ cnt len))))

; The elements, one a tag, to the end of the input.
(def %elements
  (fn (self s)
    (if (int= (obj-ref s %INCNT) (obj-ref s %INLEN)) ()
      (do (def tag (%byte s))
          (def kind (int& tag 3))
          (def hi (int>> tag 2))
          (if (int= kind 0)
            (%literal! s (int+ (if (int< hi 60) hi (%le s 0 (int- hi 59) 0)) 1))
            (if (int= kind 1)
              (%copy! s (int| (int<< (int>> tag 5) 8) (%byte s)) (int+ (int& hi 7) 4))
              (%copy! s (%le s 0 (if (int= kind 2) 2 4) 0) (int+ hi 1))))
          (self s)))))

; The whole of a block from byte `start` of in: (OUT N USED).  No element
; writes more than 64 bytes for every 3 it reads, so a declared length past
; 22 bytes for each byte left after the varint is refused before its region
; is made.
(def %raw
  (fn (_ in start inlen)
    (def s (Vector make 7 0))
    (obj-set! s %IN (%at (str->ptr in) start))
    (obj-set! s %INLEN inlen)
    (def n (%varint s 0 0))
    (def left (int- inlen (obj-ref s %INCNT)))
    (if (int< (int+ (int<< left 4) (int+ (int<< left 2) (int<< left 1))) n)
      (%fail "the output is shorter than the declared length")
      ())
    (def out (str-make (if (int< 0 n) n 1)))
    (obj-set! s %OUT out)
    (obj-set! s %OUTP (str->ptr out))
    (obj-set! s %OUTLEN n)
    (%elements s)
    (if (int< (obj-ref s %OUTCNT) n) (%fail "the output is shorter than the declared length") ())
    (list out n (obj-ref s %INCNT))))

; START and LENGTH from an optional span, defaulting to the whole string.
(def %span
  (fn (_ s span)
    (match
      ((null? span) (list 0 (str-byte-len s)))
      ((null? (rest span)) (list (first span) (int- (str-byte-len s) (first span))))
      (#t (list (first span) (first (rest span)))))))

(def-class Snappy ()
  (doc "Snappy decompression in pure x-lang: the raw block format, a declared length then literals and back-references, as Parquet, DuckDB and Arrow write it. raw answers (OUT N USED), as Inflate raw does: OUT a byte region holding the N bytes decompressed, USED how many input bytes the block took."
    (example "(let ((d (Snappy raw \"\\x05\\x10hello\"))) (Str8 sub 0 (first (rest d)) (first d)))" "\"hello\""))
  (static
    (method raw (self (param s STRING "Bytes holding a raw Snappy block")
                      . (param span INTEGER "START, then LENGTH: where the block starts in s and how many bytes of s it is; default all of s"))
      (doc "Decompress a raw Snappy block: a varint length, then elements to the end of the span. Raises a label 'value naming what is wrong with a malformed one: a copy offset of 0 or before the start, output longer or shorter than the declared length, the input ending inside an element. Give LENGTH for binary input: s's own length is measured to its first NUL."
        (returns LIST "(OUT N USED): the output region, its byte count, and the input bytes the block used")
        (example "(let ((d (Snappy raw \"\\x0a\\x00a\\x15\\x01\" 0 5))) (list (Str8 sub 0 (first (rest d)) (first d)) (first (rest (rest d)))))" "(\"aaaaaaaaaa\" 5)"))
      (def sp (%span s span))
      (%raw s (first sp) (first (rest sp))))))

(doc (provide x/codec/snappy Snappy)
  (example "(first (rest (Snappy raw \"\\x05\\x10hello\")))" "5")
  "Snappy decompression (the raw block format) in pure x-lang: (Snappy raw s) answers (OUT N USED).")
