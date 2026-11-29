; uncompress.x -- Uncompress: .Z decompression in pure x-lang.
;
; Reads what compress(1) writes, as busybox's uncompress does
; (archival/libarchive/decompress_uncompress.c, after compress42.c).  A
; stream is the magic 1f 9d, one byte holding the most bits a code may have
; (its low five bits) and block mode (0x80), and then the codes, LSB first.
;
; Codes start 9 bits wide.  Each code but the first names a string the table
; holds, and adds one entry: the string before it with this one's first
; byte after.  When the next entry would not fit the width, the width grows
; by a bit; in block mode code 256 empties the table and the width goes back
; to 9.  Either way the codes of the old width are read in groups of eight,
; so the bits to the end of the group are passed over.  A code may be the
; entry about to be made, whose string is the one before with its own first
; byte after.  The stream has no end of its own: it ends where the input
; does, and bits too few for a code are passed over.
;
; As busybox does, a CLEAR leaves the previous code where it was, so the
; first entry after it is entry 256, and the old entries stay until they are
; made again; a string whose chain of entries does not end in 131071 steps
; is corrupt.
(module x/codec/uncompress)

(import x/type/vector)

; There is no int > or >= door: a > b is (int< b a).
(import x/core/doors int% int& int* int+ int- int/ int< int<< int= int>> int| mem-copy mem-set obj-ref obj-set! ptr-ref ptr-set! str->ptr str-make)

(def %MAGIC0 31)
(def %MAGIC1 157)
(def %BIT-MASK 31)
(def %BLOCK-MODE 128)
(def %MAX-BITS 16)
(def %CLEAR 256)
(def %FIRST 257)
(def %INIT-BITS 9)
; The entries a table can hold, and the deepest a string's chain may go:
; busybox's stack is the top of a region twice the table's size.
(def %ENTRIES (int<< 1 %MAX-BITS))
(def %DEPTH (int- (int<< 1 (int+ %MAX-BITS 1)) 1))

; --- the decoder's state, in the slots of one vector ------------------------
;
; How many header bytes are read; the most bits a code may have, block
; mode, and the most entries; the width, the last entry the width holds,
; and its mask; the next entry, the previous code (-1 before the first) and
; the first byte of the previous string; the bits held and how many; the
; bits still to pass over; the codes read at this width, eight to a group;
; the table's prefixes and suffixes and the string's stack; the output, its
; size and count; and whether the stream is over.
(def %HEAD 1)
(def %MAXBITS 2)
(def %BLOCK 3)
(def %MAXMAX 4)
(def %NBITS 5)
(def %MAXCODE 6)
(def %MASK 7)
(def %FREE 8)
(def %OLD 9)
(def %FIN 10)
(def %ACC 11)
(def %ACCN 12)
(def %SKIP 13)
(def %RUN 14)
(def %PREFIX 15)
(def %SUFFIX 16)
(def %STACK 17)
(def %OUT 18)
(def %OUTCAP 19)
(def %OUTCNT 20)
(def %DONE 21)
(def %NSLOTS 21)

(def %fail
  (fn (_ kind what)
    (Err raise (lit value) (Str8 append "Uncompress: " what) (list (pair (lit compress) kind)))))

; --- memory -----------------------------------------------------------------

(def %zeros
  (fn (_ n)
    (def r (str-make n))
    (mem-set (str->ptr r) 0 n)
    r))

(def %bref (fn (_ r i) (int& (ptr-ref (str->ptr r) i 1) 255)))
(def %bset! (fn (_ r i v) (ptr-set! (str->ptr r) i v 1)))
(def %pref (fn (_ r i) (int& (ptr-ref (str->ptr r) (int<< i 1) 2) 65535)))
(def %pset! (fn (_ r i v) (ptr-set! (str->ptr r) (int<< i 1) v 2)))

; --- the stream -------------------------------------------------------------

(def %stream-new
  (fn (_)
    (def z (Vector make %NSLOTS 0))
    (obj-set! z %OLD -1)
    (obj-set! z %PREFIX (%zeros (int<< %ENTRIES 1)))
    (def suffix (%zeros %ENTRIES))
    ((fn (self i) (when (int< i 256) (do (%bset! suffix i i) (self (int+ i 1))))) 0)
    (obj-set! z %SUFFIX suffix)
    (obj-set! z %STACK (str-make (int+ %DEPTH 1)))
    (obj-set! z %OUTCAP 256)
    (obj-set! z %OUT (str-make 256))
    (obj-set! z %DONE #f)
    z))

; The width set to n bits, and the last entry it holds.
(def %width!
  (fn (_ z n)
    (obj-set! z %NBITS n)
    (obj-set! z %MAXCODE (if (int= n (obj-ref z %MAXBITS)) (obj-ref z %MAXMAX) (int- (int<< 1 n) 1)))
    (obj-set! z %MASK (int- (int<< 1 n) 1))))

; The header's third byte: the most bits, block mode, and the first width.
(def %flags!
  (fn (_ z b)
    (def bits (int& b %BIT-MASK))
    (when (int< %MAX-BITS bits)
      (%fail (lit bits) (Str8 append "compressed with " (bytes->str (list (int+ 48 (int/ bits 10)) (int+ 48 (int% bits 10)))) " bits, can only handle 16 bits")))
    (obj-set! z %MAXBITS bits)
    (obj-set! z %BLOCK (int= (int& b %BLOCK-MODE) %BLOCK-MODE))
    (obj-set! z %MAXMAX (int<< 1 bits))
    (obj-set! z %FREE (if (obj-ref z %BLOCK) %FIRST 256))
    (obj-set! z %MAXCODE (int- (int<< 1 %INIT-BITS) 1))
    (obj-set! z %NBITS %INIT-BITS)
    (obj-set! z %MASK (int- (int<< 1 %INIT-BITS) 1))))

; The rest of the group of eight codes at the width there is now, passed over.
(def %to-group-end!
  (fn (_ z)
    (def left (int& (int- 8 (int& (obj-ref z %RUN) 7)) 7))
    (obj-set! z %SKIP (int+ (obj-ref z %SKIP) (int* left (obj-ref z %NBITS))))
    (obj-set! z %RUN 0)))

; Room in the output for n more bytes.
(def %room!
  (fn (_ z n)
    (def need (int+ (obj-ref z %OUTCNT) n))
    (when (int< (obj-ref z %OUTCAP) need)
      (do (def cap ((fn (self c) (if (int< c need) (self (int<< c 1)) c)) (int<< (obj-ref z %OUTCAP) 1)))
          (def r (str-make cap))
          (if (int< 0 (obj-ref z %OUTCNT)) (mem-copy (str->ptr r) (str->ptr (obj-ref z %OUT)) (obj-ref z %OUTCNT)) ())
          (obj-set! z %OUT r)
          (obj-set! z %OUTCAP cap)))))

(def %put!
  (fn (_ z b)
    (%room! z 1)
    (%bset! (obj-ref z %OUT) (obj-ref z %OUTCNT) b)
    (obj-set! z %OUTCNT (int+ (obj-ref z %OUTCNT) 1))))

; The string of code c onto the stack from depth d, its first byte last:
; answers the depth after it.
(def %chain!
  (fn (_ z c d)
    (def prefix (obj-ref z %PREFIX))
    (def suffix (obj-ref z %SUFFIX))
    (def stack (obj-ref z %STACK))
    ((fn (self c d)
       (if (int< c 256)
         (do (obj-set! z %FIN c) (%bset! stack d c) (int+ d 1))
         (do (unless (int< d %DEPTH) (%fail (lit loop) "a string whose entries do not end"))
             (%bset! stack d (%bref suffix c))
             (self (%pref prefix c) (int+ d 1)))))
     c d)))

; The stack's d bytes onto the output, the last pushed first.
(def %unstack!
  (fn (_ z d)
    (%room! z d)
    (def stack (obj-ref z %STACK))
    (def out (obj-ref z %OUT))
    ((fn (self i op)
       (when (int< 0 i)
         (do (%bset! out op (%bref stack (int- i 1))) (self (int- i 1) (int+ op 1)))))
     d (obj-ref z %OUTCNT))
    (obj-set! z %OUTCNT (int+ (obj-ref z %OUTCNT) d))))

; One code read.
(def %code!
  (fn (_ z code)
    (def free (obj-ref z %FREE))
    (def old (obj-ref z %OLD))
    (match
      ((int< old 0)
        (do (unless (int< code 256) (%fail (lit first) "the first code is not a byte"))
            (obj-set! z %OLD code)
            (obj-set! z %FIN code)
            (%put! z code)))
      ((if (int= code %CLEAR) (obj-ref z %BLOCK) #f)
        (do (obj-set! z %FREE (int- %FIRST 1))
            (%to-group-end! z)
            (%width! z %INIT-BITS)))
      (#t
        (do (def d
              (if (int< code free) (%chain! z code 0)
                (do (when (int< free code) (%fail (lit undefined) "a code past the next entry"))
                    (%bset! (obj-ref z %STACK) 0 (obj-ref z %FIN))
                    (%chain! z old 1))))
            (%unstack! z d)
            (when (int< free (obj-ref z %MAXMAX))
              (do (%pset! (obj-ref z %PREFIX) free old)
                  (%bset! (obj-ref z %SUFFIX) free (obj-ref z %FIN))
                  (obj-set! z %FREE (int+ free 1))))
            (obj-set! z %OLD code))))))

; The bits held read as codes: passed over first where a group is ending,
; and the width grown before a code the next entry would not fit.
(def %codes!
  (fn (self z)
    (def skip (obj-ref z %SKIP))
    (def accn (obj-ref z %ACCN))
    (match
      ((int< 0 skip)
        (when (int< 0 accn)
          (do (def k (if (int< skip accn) skip accn))
              (obj-set! z %ACC (int>> (obj-ref z %ACC) k))
              (obj-set! z %ACCN (int- accn k))
              (obj-set! z %SKIP (int- skip k))
              (self z))))
      ((int< accn (obj-ref z %NBITS)) ())
      ((int< (obj-ref z %MAXCODE) (obj-ref z %FREE))
        (do (%to-group-end! z)
            (%width! z (int+ (obj-ref z %NBITS) 1))
            (self z)))
      (#t
        (do (def n (obj-ref z %NBITS))
            (def code (int& (obj-ref z %ACC) (obj-ref z %MASK)))
            (obj-set! z %ACC (int>> (obj-ref z %ACC) n))
            (obj-set! z %ACCN (int- accn n))
            (obj-set! z %RUN (int+ (obj-ref z %RUN) 1))
            (%code! z code)
            (self z))))))

; One byte of the input.
(def %byte!
  (fn (_ z b)
    (def head (obj-ref z %HEAD))
    (match
      ((int= head 0)
        (do (unless (int= b %MAGIC0) (%fail (lit magic) "invalid magic")) (obj-set! z %HEAD 1)))
      ((int= head 1)
        (do (unless (int= b %MAGIC1) (%fail (lit magic) "invalid magic")) (obj-set! z %HEAD 2)))
      ((int= head 2) (do (%flags! z b) (obj-set! z %HEAD 3)))
      (#t
        (do (obj-set! z %ACC (int| (obj-ref z %ACC) (int<< b (obj-ref z %ACCN))))
            (obj-set! z %ACCN (int+ (obj-ref z %ACCN) 8))
            (%codes! z))))))

(def %empty (str-make 1))

; Is e a malformed stream's raise, one whose data holds (compress . KIND)?
(def %compress-error?
  (fn (_ e)
    (and (eq? (Err label e) (lit value))
         (List any? (fn (_ p) (and (pair? p) (eq? (first p) (lit compress)))) (e data)))))

; What the output holds, answered, and a fresh output for the next call.
(def %taken!
  (fn (_ z)
    (def r (list (obj-ref z %OUT) (obj-ref z %OUTCNT)))
    (obj-set! z %OUT (str-make (obj-ref z %OUTCAP)))
    (obj-set! z %OUTCNT 0)
    r))

; A stream gone bad is over, and its raise carries what the call decoded
; before the code that failed.
(def %gone-bad!
  (fn (_ z e)
    (def out (%taken! z))
    (obj-set! z %DONE #t)
    (Err raise (lit value) (e msg) (List append (e data) (list (pair (lit out) out))))))

(def %stream-feed
  (fn (_ z buf start n)
    (if (obj-ref z %DONE) (list %empty 0)
      (guard (e (if (%compress-error? e) (%gone-bad! z e) (error e)))
        (do (def p (str->ptr buf))
            ((fn (self i)
               (when (int< i (int+ start n))
                 (do (%byte! z (int& (ptr-ref p i 1) 255)) (self (int+ i 1)))))
             start)
            (%taken! z))))))

; The input has ended: a header cut short is the error busybox reports for
; it, and the bits held that are too few for a code are passed over.
(def %stream-finish
  (fn (_ z)
    (if (obj-ref z %DONE) (list %empty 0)
      (guard (e (if (%compress-error? e) (%gone-bad! z e) (error e)))
        (do (match
              ((int< (obj-ref z %HEAD) 2) (%fail (lit magic) "invalid magic"))
              ((int< (obj-ref z %HEAD) 3) (%fail (lit short) "short read"))
              (#t ()))
            (obj-set! z %DONE #t)
            (%taken! z))))))

(def-class Uncompress ()
  (doc "compress(1)'s .Z decompression in pure x-lang, as busybox's uncompress reads it. (Uncompress decode s start n) answers (OUT N) for one whole stream; a stream can also be fed a piece at a time: stream, feed, finish, done?. A malformed stream raises a label 'value whose data holds (compress . KIND): 'magic for input that does not start 1f 9d, 'short for one that ends before the byte after them, 'bits for more than 16 bits a code, 'first for a first code that is not a byte, 'undefined for a code past the next entry, and 'loop for a string whose entries do not end; a fed stream's raise holds (out OUT N) as well, what that call decoded before the code that failed."
    (example "(do (import x/codec/bytes) (def z (Bytes of-hex \"1f9d9068cab061f34601\")) (first (rest (Uncompress decode (first z) 0 (Bytes length z)))))" "6"))
  (static
    (method decode (self (param s STRING "Bytes holding a .Z stream")
                         (param start INTEGER "Where the stream starts in s")
                         (param n INTEGER "How many bytes of s it is"))
      (doc "Decompress one .Z stream, the whole of the n bytes: the magic, the flags byte, then the codes."
        (returns LIST "(OUT N): the output region and its byte count")
        (example "(do (import x/codec/bytes) (def z (Bytes of-hex \"1f9d906fdc945140e7ce1b8268e4941908\")) (first (rest (Uncompress decode (first z) 0 (Bytes length z)))))" "14"))
      (def z (%stream-new))
      (def r (%stream-feed z s start n))
      (%stream-finish z)
      r)
    (method stream (self)
      (doc "A .Z stream to be fed a piece at a time with (Uncompress feed), what uncompress wants of a file it must not read whole. Fewer than a code's bits are held between pieces."
        (returns VECTOR "The stream")
        (example "(let ((z (Uncompress stream))) (Uncompress done? z))" "#f"))
      (%stream-new))
    (method feed (self (param z VECTOR "An (Uncompress stream)")
                       (param s STRING "Bytes holding the next piece")
                       (param start INTEGER "Where the piece starts in s")
                       (param n INTEGER "How many bytes it is"))
      (doc "Give the stream n more bytes. Answers what the codes they complete decode to. A malformed stream raises a label 'value whose data holds (compress . KIND) and (out OUT N), what this call decoded before the code that failed, and the stream is over."
        (returns LIST "(OUT N): a region and how many of its bytes came out")
        (example "(do (import x/codec/bytes) (def b (Bytes of-hex \"1f9d9068cab061f34601\")) (def z (Uncompress stream)) (first (rest (Uncompress feed z (first b) 0 (Bytes length b)))))" "6"))
      (%stream-feed z s start n))
    (method finish (self (param z VECTOR "An (Uncompress stream)"))
      (doc "The input has ended. A stream cut short inside its header raises as feed does; otherwise the bits held that are too few for a code are passed over, as busybox passes over them, and the stream is done."
        (returns LIST "(OUT N), as feed answers")
        (example "(do (import x/codec/bytes) (def b (Bytes of-hex \"1f9d\")) (def z (Uncompress stream)) (Uncompress feed z (first b) 0 (Bytes length b)) (guard (e (rest (first (e data)))) (Uncompress finish z)))" "'short"))
      (%stream-finish z))
    (method done? (self (param z VECTOR "An (Uncompress stream)"))
      (doc "Is the stream over: finished, or gone bad?"
        (returns BOOL "#t once it is")
        (example "(do (import x/codec/bytes) (def b (Bytes of-hex \"1f9d9068cab061f34601\")) (def z (Uncompress stream)) (Uncompress feed z (first b) 0 (Bytes length b)) (Uncompress finish z) (Uncompress done? z))" "#t"))
      (obj-ref z %DONE))))

(doc (provide x/codec/uncompress Uncompress)
  (example "(do (import x/codec/bytes) (def z (Bytes of-hex \"1f9d9068cab061f34601\")) (first (rest (Uncompress decode (first z) 0 (Bytes length z)))))" "6")
  "compress(1)'s .Z decompression in pure x-lang, as busybox's uncompress reads it: (Uncompress decode s start n) answers (OUT N); stream, feed, finish and done? decode a piece at a time.")
