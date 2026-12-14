; lzo.x -- Lzo: .lzo compression.
;
; Writes the lzop format as busybox's lzop does (archival/lzop.c, and
; lzo1x_1_compress and lzo1x_1_15_compress of archival/libarchive/
; lzo1x_c.c, Markus Oberhumer's), byte for byte.  The file is lzop's
; magic, a header -- lzop's version, the version needed to read it, the
; method and level, flags, and a mode, times and name that are all zero --
; its Adler-32, then blocks of 256KB, the last shorter, each its sizes, its
; checksums and its data, and a zero size at the end.
;
; Level 1 is LZO1X-1(15), a dictionary of 32768 entries; 2 to 6 are
; LZO1X-1 with 16384, which busybox writes as level 5.  A block that does
; not shrink is stored as it is.  Each block carries the Adler-32 of its
; bytes unless the stream is made without checks, as lzop -F writes, and
; with block checks (lzop -C) a compressed block carries its data's too.
; busybox's levels 7 to 9, LZO1X-999, are a build option its own build
; leaves out, so they are not here.

(module x/codec/lzo)

(import x/type/vector)
(import x/type/list)
(import x/tool/compiled)
(import x/codec/bytes)
(import x/codec/inflate Inflate)
(import x/core/doors int% int& int* int+ int- int/ int< int<< int= int>> int| mem-cmp mem-copy obj-ref obj-set! ptr->int int->ptr ptr-ref ptr-ref-word ptr-set! ptr-set-word! str->ptr str-byte-len str-make type-of)

(def %xor (prim-ref (lit int) (lit ^)))
(def %int-type (type-of 0))

(def %at (fn (_ p off) (int->ptr (int+ (ptr->int p) off))))
(def %ib (fn (_ p i) (int& (ptr-ref p i 1) 255)))
(def %ob! (fn (_ p i v) (ptr-set! p i (int& v 255) 1)))

; --- the dictionary -------------------------------------------------------------
;
; A slot for each hash of four bytes, holding where they were last seen,
; one past it, 0 for never: a word a slot, as the compiled loop reads them.
; It lasts the whole stream, as busybox's lasts the file: a
; slot a block left points into the next block's bytes, which the match
; it offers is then checked against.

(def %dict-new (fn (_ bits) (first (Bytes zeros (int* (int<< 1 bits) %word-size)))))
(def %dref (fn (_ d i) (ptr-ref-word d (int* i %word-size))))
(def %dset! (fn (_ d i v) (ptr-set-word! d (int* i %word-size) v)))

; The hash of the four bytes at ip, D_INDEX1, and the second slot it
; tries, D_INDEX2.
(def %dindex1
  (fn (_ i ip mask)
    (def a (%xor (int<< (%ib i (int+ ip 3)) 6) (%ib i (int+ ip 2))))
    (def b (%xor (int<< a 5) (%ib i (int+ ip 1))))
    (def x (%xor (int<< b 5) (%ib i ip)))
    (int& (int>> (int+ (int<< x 5) x) 5) mask)))

(def %dindex2
  (fn (_ d mask) (%xor (int& d (int& mask 2047)) (int| (int+ (int>> mask 1) 1) 31))))

; --- LZO1X blocks ---------------------------------------------------------------
;
; The opcodes Unlzo reads: a run of literals, its length in the opcode
; before it when it is up to three, else in an opcode of its own; a match
; of 3 to 8 bytes up to 2KB back in two bytes; a longer one or one further,
; up to 16KB back from 32, up to 48KB from 16, its length in the opcode or
; after it as zeros and the byte that is not one, then its distance in two
; bytes.  The end is the opcode 17 and two zeros.

; A length past what the opcode holds: zeros for 255 each, then the rest.
(def %put-len!
  (fn (_ o op n)
    ((fn (self op n) (if (int< 255 n) (do (%ob! o op 0) (self (int+ op 1) (int- n 255))) (do (%ob! o op n) (int+ op 1))))
     op n)))

; The run of t literals from ii, after what op holds: answers op past it.
(def %put-run!
  (fn (_ o op i ii t)
    (def op2
      (match
        ((int< t 4) (do (%ob! o (int- op 2) (int| (%ib o (int- op 2)) t)) op))
        ((int< t 19) (do (%ob! o op (int- t 3)) (int+ op 1)))
        (#t (do (%ob! o op 0) (%put-len! o (int+ op 1) (int- t 18))))))
    (mem-copy (%at o op2) (%at i ii) t)
    (int+ op2 t)))

; A match's distance, its two bytes.
(def %put-off!
  (fn (_ o op off)
    (%ob! o op (int<< (int& off 63) 2))
    (%ob! o (int+ op 1) (int>> off 6))
    (int+ op 2)))

; A match of len bytes off back, from op: answers op past it.  Up to 8
; bytes and 2KB back is the short form.
(def %put-match!
  (fn (_ o op len off)
    (match
      ((if (int< len 9) (int< off 2049) #f)
        (do (def m (int- off 1))
            (%ob! o op (int| (int<< (int- len 1) 5) (int<< (int& m 7) 2)))
            (%ob! o (int+ op 1) (int>> m 3))
            (int+ op 2)))
      ((int< off 16385)
        (do (def m (int- off 1))
            (if (int< len 34)
              (do (%ob! o op (int| 32 (int- len 2))) (%put-off! o (int+ op 1) m))
              (do (%ob! o op 32) (%put-off! o (%put-len! o (int+ op 1) (int- len 33)) m)))))
      (#t
        (do (def m (int- off 16384))
            (def hi (int| 16 (int>> (int& m 16384) 11)))
            (if (int< len 10)
              (do (%ob! o op (int| hi (int- len 2))) (%put-off! o (int+ op 1) m))
              (do (%ob! o op hi) (%put-off! o (%put-len! o (int+ op 1) (int- len 9)) m))))))))

; Where the bytes from m and from ip stop agreeing, end at most.
(def %agree1
  (fn (_ i m ip end)
    ((fn (self m ip) (if (if (int< ip end) (int= (%ib i m) (%ib i ip)) #f) (self (int+ m 1) (int+ ip 1)) ip))
     m ip)))

; The same, 64 bytes a compare while they agree, then a byte at a time to
; where they part: a long match is most of what a repetitive block holds.
(def %agree
  (fn (_ i m ip end)
    ((fn (self m ip)
       (if (if (int< (int+ ip 63) end) (int= 0 (mem-cmp (%at i m) (%at i ip) 64)) #f)
         (self (int+ m 64) (int+ ip 64))
         (%agree1 i m ip end)))
     m ip)))

; A slot's position as a match for ip, or -1: before ip and at most 48KB
; back.  busybox's LZO_CHECK_MPOS_NON_DET as it comes out on any word
; width: a slot never set, or one at or past ip, offers nothing.
(def %cand
  (fn (_ d slot ip)
    (def v (%dref d slot))
    (if (int= v 0) -1
      (let ((m (int- v 1)))
        (if (if (int< m ip) (int< (int- ip m) 49152) #f) m -1)))))

; Worth trying: within 2KB, or its fourth byte agrees.
(def %try?
  (fn (_ i m ip) (if (int< (int- ip m) 2049) #t (int= (%ib i (int+ m 3)) (%ib i (int+ ip 3))))))

; do_compress: the block's matches and the runs between them, from ip 4 to
; ip-end.  Answers (OP . II): the output's length and where the literals
; still to write start.
(def %lzo-steps-x
  (fn (_ i n o d mask)
    (def ip-end (int- n 13))
    ((fn (self ip ii op c)
       ; every 4096 steps: bound what the steps between collects leave
       (if (int= (int& c 4095) 4095) (Heap collect) ())
       (def d1 (%dindex1 i ip mask))
       (def m1 (%cand d d1 ip))
       ; the slot to update and the match it offers, -1 for a literal
       (def sm
         (match
           ((int< m1 0) (pair d1 -1))
           ((%try? i m1 ip) (pair d1 m1))
           (#t (let ((d2 (%dindex2 d1 mask)))
                 (let ((m2 (%cand d d2 ip)))
                   (if (if (int< m2 0) #f (%try? i m2 ip)) (pair d2 m2) (pair d2 -1)))))))
       (def slot (first sm))
       (def m (rest sm))
       (%dset! d slot (int+ ip 1))
       (if (if (int< m 0) #t
             (not (if (int= (%ib i m) (%ib i ip))
                    (if (int= (%ib i (int+ m 1)) (%ib i (int+ ip 1))) (int= (%ib i (int+ m 2)) (%ib i (int+ ip 2))) #f)
                    #f)))
         (let ((ip2 (int+ ip 1))) (if (int< ip2 ip-end) (self ip2 ii op (int+ c 1)) (pair op ii)))
         (do (def op2 (if (int< ii ip) (%put-run! o op i ii (int- ip ii)) op))
             ; up to six more bytes one at a time, then as far as they go
             (def e (%agree i (int+ m 3) (int+ ip 3) (int+ ip 9)))
             (def ip2 (if (int< e (int+ ip 9)) e (%agree i (int+ m 9) (int+ ip 9) n)))
             (def op3 (%put-match! o op2 (int- ip2 ip) (int- ip m)))
             (if (int< ip2 ip-end) (self ip2 ip2 op3 (int+ c 1)) (pair op3 ip2)))))
     4 0 0 0)))

; One block: n bytes of s from start, compressed into o: answers the
; length.  o holds n + n/16 + 67 bytes, the most a block can grow to.
(def %block!
  (fn (_ s start n o d mask steps)
    (def i (%at (str->ptr s) start))
    (def r (if (int< n 14) (pair 0 0) (steps i n o d mask)))
    (def op (first r))
    (def t (int- n (rest r)))
    (def op2
      (match
        ((int< t 1) op)
        ((if (int= op 0) (int< t 239) #f)
          (do (%ob! o 0 (int+ 17 t)) (mem-copy (%at o 1) (%at i (rest r)) t) (int+ 1 t)))
        (#t (%put-run! o op i (rest r) t))))
    (%ob! o op2 17)
    (%ob! o (int+ op2 1) 0)
    (%ob! o (int+ op2 2) 0)
    (int+ op2 3)))

(def %room (fn (_ n) (int+ n (int+ (int>> n 4) 67))))

; --- The compiled engine (JIT), adopted only when it proves out -------------------
;
; x/codec/lzo-jit compiles %lzo-steps-x: a block's matches found and its
; opcodes written, one compiled loop.  As Deflate's engine is, it is an
; entry of Compiled's made on demand, built for a block of %jit-threshold
; bytes or more or on (Lzo jit!), and adopted only after the blocks it
; writes for the check inputs below are byte for byte this file's.

; The check inputs.  0: a repeat of three bytes, one match whose length
; takes bytes of its own.  1: varied text, short matches near and far.
; 2: bytes from a generator, literal runs of every opcode.  3: 200 such
; bytes three times with 3000 and 17000 zeros between, so the second copy
; is found 3200 back and the third 17200 back, past 16KB.
(def %check-input
  (fn (_ which n)
    (def r (first (Bytes zeros n)))
    (def p (str->ptr r))
    ((fn (self i s)
       (if (int< i n)
         (do (def s2 (int% (int+ (int* s 75) 74) 65537))
             (ptr-set! p i
               (match
                 ((int= which 0) (int+ 97 (int% i 3)))
                 ((int= which 1) (int+ 97 (int% (int+ (int* i i) (int/ i 7)) 23)))
                 ((int= which 2) (int& s2 255))
                 ((int< i 200) (int& s2 255))
                 ((if (int< 3199 i) (int< i 3400) #f) (%ib p (int- i 3200)))
                 ((int< 20399 i) (%ib p (int- i 20400)))
                 (#t 0))
               1)
             (self (int+ i 1) s2))
         ()))
     0 1)
    r))

; Does a steps function write the blocks %lzo-steps-x writes, on every
; check input, with each dictionary size?  The inputs go through one
; dictionary in turn, as a file's blocks do, and the dictionaries are
; compared too: what a block leaves in one steers the next.
(def %agrees?
  (fn (_ steps)
    (List all?
      (fn (_ bits)
        (def mask (int- (int<< 1 bits) 1))
        (def da (%dict-new bits))
        (def db (%dict-new bits))
        (List all?
          (fn (_ c)
            (def n (rest c))
            (def r (%check-input (first c) n))
            (def want (str-make (%room n)))
            (def got (str-make (%room n)))
            (def a (%block! r 0 n (str->ptr want) (str->ptr da) mask %lzo-steps-x))
            (def b (%block! r 0 n (str->ptr got) (str->ptr db) mask steps))
            (if (int= a b)
              (if (int= 0 (mem-cmp (str->ptr want) (str->ptr got) a))
                (int= 0 (mem-cmp (str->ptr da) (str->ptr db) (str-byte-len da)))
                #f)
              #f))
          (list (pair 0 30) (pair 0 1200) (pair 1 3000) (pair 2 600) (pair 3 20600))))
      (list 14 15))))

; THE BAR, measured 2026-12-14 on arm64: the pure-x loop takes 97ms for
; 4KB of bytes that do not match and 623ms for 16KB; the engine's build and
; its proof take 365ms once, and the engine 0.75ms for the same 16KB.  So
; by 16KB the build has repaid itself, and below the bar the pure-x loop
; serves.
(def %jit-threshold 16384)
(def %entry ())

(def %jit-try!
  (fn (_)
    (if (null? %entry)
      (set! %entry
        (Compiled make-on-demand (lit lzo) %lzo-steps-x
          (fn (_)
            (import x/codec/lzo-jit)
            ((prim-ref (lit lzo) (lit jit-make)) %agrees?))
          (fn (_ v) ())))
      ())
    ((fn (_ entry)
       (if (eq? (entry state) (lit interpreted)) (entry compile!) ())
       (eq? (entry state) (lit compiled)))
     %entry)))

; The steps function for a block of n bytes: the engine's when it is built,
; or when n is past the bar and a build succeeds; else this file's.
(def %steps-for
  (fn (_ n)
    (if (if (int< n %jit-threshold) #f
          ((fn (_ entry) (if (null? entry) #t (eq? (entry state) (lit interpreted)))) %entry))
      (%jit-try!)
      ())
    ((fn (_ entry)
       (if (if (null? entry) #f (eq? (entry state) (lit compiled)))
         (entry compiled)
         %lzo-steps-x))
     %entry)))

; --- the stream -----------------------------------------------------------------
;
; The block being filled and how much of it is; the dictionary and its
; mask; the method, the level, whether blocks carry checksums and whether
; compressed ones carry their data's; and whether the header is written.

(def %BLOCK 262144)
(def %BUF 1)
(def %FILL 2)
(def %DICT 3)
(def %MASK 4)
(def %METHOD 5)
(def %LEVEL 6)
(def %CHECKS 7)
(def %CCHECKS 8)
(def %HEAD 9)
(def %NSLOTS 9)

(def %fail
  (fn (_ what) (Err raise (lit value) (Str8 append "Lzo: " what) (list (pair (lit lzo) (lit level))))))

(def %stream-new
  (fn (_ level checks cchecks)
    (unless (if (eq? (type-of level) %int-type) (if (int< level 1) #f (int< level 7)) #f)
      (%fail "the level is not 1 to 6"))
    (def bits (if (int= level 1) 15 14))
    (def z (Vector make %NSLOTS 0))
    (obj-set! z %BUF (str-make %BLOCK))
    (obj-set! z %FILL 0)
    (obj-set! z %DICT (%dict-new bits))
    (obj-set! z %MASK (int- (int<< 1 bits) 1))
    (obj-set! z %METHOD (if (int= level 1) 2 1))
    (obj-set! z %LEVEL (if (int= level 1) 1 5))
    (obj-set! z %CHECKS checks)
    (obj-set! z %CCHECKS (if checks cchecks #f))
    (obj-set! z %HEAD #f)
    z))

; Adler-32 of n bytes, put as two halves: the high sum, then the low.
(def %put-adler!
  (fn (_ w s start n)
    (def r (Inflate adler32 s n start))
    (Bytes put-u16 w (int& (int>> r 16) 65535))
    (Bytes put-u16 w (int& r 65535))))

(def %magic (Bytes of-hex "894c5a4f000d0a1a0a"))

(def %put-header!
  (fn (_ z w)
    (def h (Bytes writer))
    (Bytes put-u16 h 4112)                ; lzop 1.010
    (Bytes put-u16 h 8240)                ; LZO 2.03
    (Bytes put-u16 h 2368)                ; 0x0940 to read it
    (Bytes put-u8 h (obj-ref z %METHOD))
    (Bytes put-u8 h (obj-ref z %LEVEL))
    (Bytes put-u16 h 768)                 ; Unix
    (Bytes put-u16 h (int| (if (obj-ref z %CHECKS) 1 0) (if (obj-ref z %CCHECKS) 2 0)))
    (Bytes put h (Bytes zeros 13))        ; mode, mtime, gmtdiff, no name
    (def hr (Bytes written h))
    (Bytes put w %magic)
    (Bytes put w hr)
    (%put-adler! w (first hr) 0 (Bytes size h))
    (obj-set! z %HEAD #t)))

; The block held, n bytes, written to w.
(def %put-block!
  (fn (_ z w n)
    (def b (obj-ref z %BUF))
    (def o (str-make (%room n)))
    (def k (%block! b 0 n (str->ptr o) (str->ptr (obj-ref z %DICT)) (obj-ref z %MASK) (%steps-for n)))
    (def packed (int< k n))
    (Bytes put-u32 w n)
    (Bytes put-u32 w (if packed k n))
    (if (obj-ref z %CHECKS) (%put-adler! w b 0 n) ())
    (if (if packed (obj-ref z %CCHECKS) #f) (%put-adler! w o 0 k) ())
    (if packed (Bytes put w (list o 0 k)) (Bytes put w (list b 0 n)))
    (obj-set! z %FILL 0)))

(def %feed
  (fn (_ z s start n final)
    (def w (Bytes writer))
    (unless (obj-ref z %HEAD) (%put-header! z w))
    (def b (str->ptr (obj-ref z %BUF)))
    ((fn (self at left)
       (if (int< 0 left)
         (do (def fill (obj-ref z %FILL))
             (def k (if (int< left (int- %BLOCK fill)) left (int- %BLOCK fill)))
             (mem-copy (%at b fill) (%at (str->ptr s) at) k)
             (obj-set! z %FILL (int+ fill k))
             (if (int= (int+ fill k) %BLOCK) (%put-block! z w %BLOCK) ())
             (self (int+ at k) (int- left k)))
         ()))
     start n)
    (if final
      (do (if (int< 0 (obj-ref z %FILL)) (%put-block! z w (obj-ref z %FILL)) ())
          (Bytes put-u32 w 0))
      ())
    (def r (Bytes written w))
    (list (first r) (Bytes length r))))

(def %span
  (fn (_ s span)
    (match
      ((null? span) (list 0 (str-byte-len s)))
      ((null? (rest span)) (list (first span) (int- (str-byte-len s) (first span))))
      (#t (list (first span) (first (rest span)))))))

(def-class Lzo ()
  (doc "lzop compression in pure x-lang, byte for byte as busybox's lzop writes it: LZO1X-1 and LZO1X-1(15) blocks with their Adler-32. (Lzo compress s level) answers (OUT N); a stream can also be written a piece at a time: stream, feed; (Lzo block s start n level) compresses one LZO1X block. Unlzo reads what it writes."
    (example "(first (rest (Lzo compress \"hello\" 3)))" "59"))
  (static
    (method compress (self (param s STRING "The bytes to compress")
                           (param level INTEGER "1 for LZO1X-1(15), 2 to 6 for LZO1X-1, as lzop -LEVEL")
                           . (param span INTEGER "START, then LENGTH: where the bytes start in s and how many; default all of s"))
      (doc "One lzop file, as busybox's lzop -LEVEL writes it: its header, its blocks with their Adler-32, the zero that ends it. Give LENGTH for binary input: s's own length is measured to its first NUL."
        (returns LIST "(OUT N): a region and how many of its bytes the file is")
        (example "(first (rest (Lzo compress \"\" 1)))" "42"))
      (def sp (%span s span))
      (%feed (%stream-new level #t #f) s (first sp) (first (rest sp)) #t))
    (method stream (self (param level INTEGER "1 for LZO1X-1(15), 2 to 6 for LZO1X-1")
                         . (param checks BOOL "CHECKS, then BLOCK-CHECKS: #f for no checksums, as lzop -F writes, default #t; #t for each compressed block's data's Adler-32 too, as lzop -C writes, default #f"))
      (doc "An lzop file written a piece at a time with (Lzo feed): what lzop wants of a file it must not read whole. The output is the bytes compress writes for the pieces joined."
        (returns VECTOR "The stream")
        (example "(let ((z (Lzo stream 3))) (first (rest (Lzo feed z \"hello\" 0 5 #t))))" "59"))
      (%stream-new level
                   (if (null? checks) #t (first checks))
                   (if (if (null? checks) #t (null? (rest checks))) #f (first (rest checks)))))
    (method feed (self (param z VECTOR "An (Lzo stream)")
                       (param s STRING "Bytes holding the next piece")
                       (param start INTEGER "Where the piece starts in s")
                       (param n INTEGER "How many bytes it is")
                       (param final BOOL "Is this the last piece? The last block and the zero that ends the file are then written"))
      (doc "Compress n more bytes into the stream. Answers the bytes the stream gained: the header with the first piece, a block each time 256KB are held, and with the last piece the rest."
        (returns LIST "(OUT N): a region and how many of its bytes the stream gained")
        (example "(let ((z (Lzo stream 3))) (Lzo feed z \"hel\" 0 3 #f) (first (rest (Lzo feed z \"lo\" 0 2 #t))))" "21"))
      (%feed z s start n final))
    (method jit! (self)
      (doc "Build and adopt the compiled block compressor (JIT; ARM64, x86-64 and 32-bit ARM backends) now, if it writes the check blocks exactly as the pure-x loop does. Idempotent. Answers #t when the engine is active, #f when unavailable -- the pure-x compressor carries on, with the same bytes."
        (returns BOOL "#t when the compiled engine is active")
        (sample "(Lzo jit!)" "#t once the compiled engine has proved itself on this host, #f where none can be built; the output is the same either way"))
      (%jit-try!))
    (method block (self (param s STRING "Bytes to compress")
                        (param start INTEGER "Where they start in s")
                        (param n INTEGER "How many bytes")
                        (param level INTEGER "1 for LZO1X-1(15), 2 to 6 for LZO1X-1"))
      (doc "One LZO1X block, as lzo1x_1_compress and lzo1x_1_15_compress write it with a fresh dictionary, its end marker last. (Unlzo block) reads it."
        (returns LIST "(OUT N): the output region and the block's length")
        (example "(do (import x/codec/bytes) (Bytes hex (let ((r (Lzo block \"abcd\" 0 4 3))) (list (first r) 0 (first (rest r))))))" "\"1561626364110000\""))
      (def z (%stream-new level #t #f))
      (def o (str-make (%room n)))
      (list o (%block! s start n (str->ptr o) (str->ptr (obj-ref z %DICT)) (obj-ref z %MASK) (%steps-for n))))))

(doc (provide x/codec/lzo Lzo)
  (example "(do (import x/codec/bytes) (Bytes hex (Bytes sub (let ((r (Lzo compress \"hello\" 3))) (list (first r) 0 (first (rest r)))) 0 9)))" "\"894c5a4f000d0a1a0a\"")
  "lzop compression, busybox's lzop: (Lzo compress s level) answers (OUT N); stream and feed write one a piece at a time, and block writes one LZO1X block. A block of 16KB or more goes through a compiled engine where the host has one (jit!), with the same bytes.")
