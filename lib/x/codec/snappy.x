; snappy.x -- Snappy: the raw Snappy block format, encoded and decoded in pure x-lang.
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
; other; output is a (str make) region, as Inflate's and Deflate's are.  A
; malformed block raises a label 'value naming what was wrong.
(module x/codec/snappy)

(import x/type/vector)
(import x/codec/bytes)
(import x/sys/gc)

(import x/core/doors int& int* int+ int- int->ptr int/ int< int<< int= int>> int| mem-copy obj-ref obj-set! ptr->int ptr-ref ptr-set! str->ptr str-byte-len str-make)

; The comparisons and bit operations go through the int doors, as
; Inflate's do: the generic ones dispatch through the tower.  There is no
; int > or >=: a > b is written (int< b a).

; A block's state, in the slots of one vector (slot k holds field k): the
; input's address, its length and how much of it is read; the output
; region, its address, the declared length and how much of it is written;
; the loop's turns since the last collection.
(def %IN 1)
(def %INLEN 2)
(def %INCNT 3)
(def %OUT 4)
(def %OUTP 5)
(def %OUTLEN 6)
(def %OUTCNT 7)
(def %TURNS 8)

(def %fail (fn (_ what) (Err raise (lit value) (Str8 append "Snappy: " what) ())))

(def %at (fn (_ p off) (int->ptr (int+ (ptr->int p) off))))

; Collection is the caller's to place: the decoder and the encoder each
; count the turns of their loop in a slot of their state, and collect
; every %COLLECT-EVERY of them.  The regions they write through raw
; addresses are held by the frame that made them, so a collection leaves
; them where they are.  A turn leaves 120-170 objects, so a window of
; 4096 keeps what waits for collection under 700K.
(def %COLLECT-EVERY 4096)

(def %turn!
  (fn (_ s slot)
    (def k (int+ (obj-ref s slot) 1))
    (if (int< k %COLLECT-EVERY)
      (obj-set! s slot k)
      (do (obj-set! s slot 0) (Heap collect)))))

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
          (%turn! s %TURNS)
          (self s)))))

; The whole of a block from byte `start` of in: (OUT N USED).  No element
; writes more than 64 bytes for every 3 it reads, so a declared length past
; 22 bytes for each byte left after the varint is refused before its region
; is made.
(def %decode
  (fn (_ in start inlen)
    (def s (Vector make 8 0))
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

; --- Encoding ---
;
; The encoder is libsnappy's shape without its skipping ahead: the input in
; pieces of 64K, so every offset fits two bytes; a hash of the four bytes at
; each position, kept in a table of the last position seen with it; and a
; match where the four bytes at that position agree, extended as far as it
; goes.  The bytes before a match are a literal, the match a copy.  What it
; writes is a valid block, which any decoder reads the same; its bytes need
; not be libsnappy's.

; A block's state, in the slots of one vector: the input's address, the
; output's address and how much of it is written, the hash table's address
; and its mask; the loop's turns since the last collection.
(def %EIN 1)
(def %EOUTP 2)
(def %EOUTCNT 3)
(def %ETAB 4)
(def %EMASK 5)
(def %ETURNS 6)

; Each piece of the input is encoded on its own, so a copy reaches back at
; most this far and its offset fits the two-byte form.
(def %PIECE 65536)

; The hash table has 2^bits slots: 2^14 as libsnappy's, fewer for an input
; too short to fill them, from 2^8.
(def %MINBITS 8)
(def %MAXBITS 14)

; A copy of 4-11 bytes whose offset is under 2048 takes the 1-byte-offset
; form; anything else the 2-byte one, at most 64 bytes a copy.
(def %COPY1-LEN 12)
(def %COPY1-OFF 2048)
(def %COPY2-LEN 64)

(def %table-bits
  (fn (self bits n)
    (if (int= bits %MAXBITS) bits
      (if (int< n (int<< 1 bits)) bits (self (int+ bits 1) n)))))

(def %emit!
  (fn (_ e b)
    (def cnt (obj-ref e %EOUTCNT))
    (ptr-set! (obj-ref e %EOUTP) cnt b 1)
    (obj-set! e %EOUTCNT (int+ cnt 1))))

; v as k bytes, least significant first.
(def %emit-le!
  (fn (self e v k)
    (if (int= k 0) ()
      (do (%emit! e (int& v 255))
          (self e (int>> v 8) (int- k 1))))))

(def %emit-varint!
  (fn (self e v)
    (if (int< v 128) (%emit! e v)
      (do (%emit! e (int| (int& v 127) 128))
          (self e (int>> v 7))))))

; The len input bytes at `at`, as a literal: their length less one in the
; tag, or in the fewest bytes after it that hold it.
(def %emit-literal!
  (fn (_ e at len)
    (def m (int- len 1))
    (if (int< m 60) (%emit! e (int<< m 2))
      (if (int< m 256) (do (%emit! e (int<< 60 2)) (%emit-le! e m 1))
        (if (int< m 65536) (do (%emit! e (int<< 61 2)) (%emit-le! e m 2))
          (if (int< m 16777216) (do (%emit! e (int<< 62 2)) (%emit-le! e m 3))
            (do (%emit! e (int<< 63 2)) (%emit-le! e m 4))))))
    (def cnt (obj-ref e %EOUTCNT))
    (mem-copy (%at (obj-ref e %EOUTP) cnt) (%at (obj-ref e %EIN) at) len)
    (obj-set! e %EOUTCNT (int+ cnt len))))

(def %emit-copy1!
  (fn (_ e off len)
    (%emit! e (int| (int<< (int>> off 8) 5) (int| (int<< (int- len 4) 2) 1)))
    (%emit! e (int& off 255))))

(def %emit-copy2!
  (fn (_ e off len)
    (%emit! e (int| (int<< (int- len 1) 2) 2))
    (%emit-le! e off 2)))

; A copy of len bytes from off back, in pieces of at most 64.  A piece is
; never left under 4, so what remains can still take the 1-byte form: past
; 67 a piece of 64 goes, past 64 one of 60.
(def %emit-copy!
  (fn (self e off len)
    (if (int< (int+ %COPY2-LEN 3) len)
      (do (%emit-copy2! e off %COPY2-LEN) (self e off (int- len %COPY2-LEN)))
      (if (int< %COPY2-LEN len)
        (do (%emit-copy2! e off 60) (self e off (int- len 60)))
        (if (if (int< len %COPY1-LEN) (int< off %COPY1-OFF) #f)
          (%emit-copy1! e off len)
          (%emit-copy2! e off len))))))

; A hash of the four bytes at i, as Deflate's of three is.
(def %hash4
  (fn (_ p i mask)
    (int& (int+ (int* (int& (ptr-ref p i 1) 255) 35937)
                (int+ (int* (int& (ptr-ref p (int+ i 1) 1) 255) 1089)
                      (int+ (int* (int& (ptr-ref p (int+ i 2) 1) 255) 33)
                            (int& (ptr-ref p (int+ i 3) 1) 255))))
          mask)))

; How many bytes from a and b agree, from k up to limit.
(def %agree
  (fn (self p a b k limit)
    (if (int< k limit)
      (if (int= (int& (ptr-ref p (int+ a k) 1) 255) (int& (ptr-ref p (int+ b k) 1) 255))
        (self p a b (int+ k 1) limit)
        k)
      k)))

; The piece from ps to pe, position i next and the literal pending from
; lit: answers where the literal still pending starts.  A table slot holds
; a position plus one, so a zeroed slot reads as none, and a position
; before the piece is none too.
(def %scan!
  (fn (self e ps pe i lit)
    (if (int< pe (int+ i 4)) lit
      (do (%turn! e %ETURNS)
          (def p (obj-ref e %EIN))
          (def t (obj-ref e %ETAB))
          (def h (int<< (%hash4 p i (obj-ref e %EMASK)) 2))
          (def c (int- (ptr-ref t h 4) 1))
          (ptr-set! t h (int+ i 1) 4)
          (if (if (int< c ps) #f (int= (ptr-ref p c 4) (ptr-ref p i 4)))
            (do (if (int< lit i) (%emit-literal! e lit (int- i lit)) ())
                (def len (%agree p c i 4 (int- pe i)))
                (%emit-copy! e (int- i c) len)
                (self e ps pe (int+ i len) (int+ i len)))
            (self e ps pe (int+ i 1) lit))))))

(def %pieces!
  (fn (self e at n)
    (if (int< at n)
      (do (def pe (if (int< (int- n at) %PIECE) n (int+ at %PIECE)))
          (def lit (%scan! e at pe at at))
          (if (int< lit pe) (%emit-literal! e lit (int- pe lit)) ())
          (self e pe n))
      ())))

; n bytes from byte `start` of in, encoded: (OUT N).  No block is longer
; than 32 + n + n/6, libsnappy's bound, so the output is made once.
(def %encode
  (fn (_ in start n)
    (def e (Vector make 6 0))
    (obj-set! e %EIN (%at (str->ptr in) start))
    (def out (str-make (int+ 32 (int+ n (int/ n 6)))))
    (obj-set! e %EOUTP (str->ptr out))
    (def bits (%table-bits %MINBITS n))
    (def table (first (Bytes zeros (int<< (int<< 1 bits) 2))))
    (obj-set! e %ETAB (str->ptr table))
    (obj-set! e %EMASK (int- (int<< 1 bits) 1))
    (%emit-varint! e n)
    (%pieces! e 0 n)
    (list out (obj-ref e %EOUTCNT))))

; START and LENGTH from an optional span, defaulting to the whole string.
(def %span
  (fn (_ s span)
    (match
      ((null? span) (list 0 (str-byte-len s)))
      ((null? (rest span)) (list (first span) (int- (str-byte-len s) (first span))))
      (#t (list (first span) (first (rest span)))))))

(def-class Snappy ()
  (doc "Snappy compression in pure x-lang: the raw block format, a declared
        length then literals and back-references, as Parquet, DuckDB and
        Arrow write it.

        - `encode` answers `(OUT N)`, as Deflate raw does.
        - `decode` answers `(OUT N USED)`, as Inflate raw does.

        OUT is a byte region holding N bytes, and USED is how many input
        bytes the block took."
    (example "(let ((d (Snappy decode \"\\x05\\x10hello\"))) (Str8 sub 0 (first (rest d)) (first d)))" "\"hello\""))
  (static
    (method encode (self (param s STRING "The bytes to compress")
                         . (param span INTEGER "START, then LENGTH: where the bytes start in
                                                s and how many there are; default all of s"))
      (doc "Compress bytes as a raw Snappy block: a varint length, then
            literals and copies, the input taken in pieces of 64K.

            Any Snappy decoder reads the block back; its bytes need not be
            libsnappy's. Give LENGTH for binary input: s's own length is
            measured to its first NUL."
        (returns LIST "`(OUT N)`: the output region and its byte count")
        (example "(first (rest (Snappy encode \"aaaaaaaaaaaaaaaaaaaa\")))" "6"))
      (def sp (%span s span))
      (%encode s (first sp) (first (rest sp))))
    (method decode (self (param s STRING "Bytes holding a raw Snappy block")
                         . (param span INTEGER "START, then LENGTH: where the block starts in
                                                s and how many bytes of s it is; default all
                                                of s"))
      (doc "Decompress a raw Snappy block: a varint length, then elements to
            the end of the span.

            A malformed block raises a label `'value` naming what is wrong:

            - a copy offset of 0 or before the start,
            - output longer or shorter than the declared length,
            - the input ending inside an element.

            Give LENGTH for binary input: s's own length is measured to its
            first NUL."
        (returns LIST "`(OUT N USED)`: the output region, its byte count, and the
                       input bytes the block used")
        (example "(let ((d (Snappy decode \"\\x0a\\x00a\\x15\\x01\" 0 5))) (list (Str8 sub 0 (first (rest d)) (first d)) (first (rest (rest d)))))" "(\"aaaaaaaaaa\" 5)"))
      (def sp (%span s span))
      (%decode s (first sp) (first (rest sp))))))

(doc (provide x/codec/snappy Snappy)
  (example "(let ((c (Snappy encode \"hello, hello, hello\"))) (let ((d (Snappy decode (first c) 0 (first (rest c))))) (Str8 sub 0 (first (rest d)) (first d))))" "\"hello, hello, hello\"")
  "Snappy compression (the raw block format) in pure x-lang:
   `(Snappy encode s)` answers `(OUT N)`, `(Snappy decode s)` answers
   `(OUT N USED)`.")
