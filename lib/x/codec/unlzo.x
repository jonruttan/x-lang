; unlzo.x -- Unlzo: .lzo decompression in pure x-lang.
;
; Reads the lzop format as busybox's lzop -d, lzopcat and unlzop do
; (archival/lzop.c, and lzo1x_decompress_safe of archival/libarchive/
; lzo1x_d.c, Markus Oberhumer's).  A file is nine bytes of magic, a header
; -- lzop's version, the version needed to read it, the method and level,
; flags, the file's mode and times, its name -- and the header's checksum,
; then blocks, each its sizes, its checksums and its data, and a zero size
; at the end.
;
; The header's checksum is Adler-32 unless its flags say CRC32.  A block
; holds up to 64MB; its data is LZO1X, or the bytes themselves when they
; did not compress.  The flags say which checksums a block carries: of the
; bytes it decodes to, and, for a compressed block, of its data.  Each is
; verified unless the stream is made without checks, as lzop -F reads.
;
; The header is checked as busybox checks it, and a header it refuses
; raises its number, busybox's "header_error N".  A stream fed a piece at a
; time decodes a block once all of it is held.
(module x/codec/unlzo)

(import x/type/vector)
(import x/codec/bytes)
(import x/codec/crc32)
(import x/codec/inflate Inflate)
(import x/core/doors int& int+ int- int< int<< int= int>> mem-copy obj-ref obj-set! ptr->int int->ptr ptr-ref str->ptr str-byte-len str-make)

(def %fail
  (fn (_ kind what)
    (Err raise (lit value) (Str8 append "Unlzo: " what) (list (pair (lit lzo) kind)))))

(def %at (fn (_ p off) (int->ptr (int+ (ptr->int p) off))))

; --- LZO1X blocks ---------------------------------------------------------------
;
; Literal runs and matches, each its own opcode byte.  An opcode under 16
; at the loop's head is a run of literals; after a run, an opcode under 16
; is a three-byte match 2KB back or more; after a match, its two low bits
; are a run of up to three literals to follow it.  From 16 an opcode is a
; match: from 64 of 3 to 8 bytes up to 2KB back, from 32 of any length up
; to 16KB back, from 16 of any length from 16KB to 48KB back, the one 16KB
; back being the end.  A length that does not fit the opcode is a zero
; there, then 255 for each zero byte after, then the byte that is not zero.
;
; The input is i, from 0 to end; the output o, from 0 to oend, the block's
; size.  Every read is held to the input, every write to the size, and every
; match to the output so far, as the safe decompressor holds them.

(def %lzo-bad (fn (_ what) (%fail (lit data) (Str8 append "an LZO block " what))))

(def %ib (fn (_ i p) (int& (ptr-ref i p 1) 255)))
(def %rd (fn (_ i p end) (if (int< p end) (%ib i p) (%lzo-bad "runs past its input"))))
(def %need-ip (fn (_ p end n) (if (int< (int- end p) n) (%lzo-bad "runs past its input") ())))
(def %need-op (fn (_ op oend n) (if (int< (int- oend op) n) (%lzo-bad "decodes past its size") ())))
(def %behind (fn (_ m op) (if (if (int< m 0) #t (not (int< m op))) (%lzo-bad "reaches back before its output") ())))

; A length's zero bytes, from p: (LENGTH . NEXT).
(def %lzo-ext
  (fn (_ i p end base)
    ((fn (self q t)
       (if (int< q end)
         (if (int= 0 (%ib i q)) (self (int+ q 1) (int+ t 255)) (pair (int+ t (int+ base (%ib i q))) (int+ q 1)))
         (%lzo-bad "runs past its input")))
     p 0)))

; n bytes from m of the output to op, where they may overlap: in pieces no
; longer than the distance, each of which repeats the one before.
(def %lzo-copy
  (fn (_ o op m n)
    ((fn (self at left)
       (if (int< 0 left)
         (do (def k (if (int< left (int- at m)) left (int- at m)))
             (mem-copy (%at o at) (%at o m) k)
             (self (int+ at k) (int- left k)))
         ()))
     op n)))

; A match of n bytes from m, then the literals its opcode adds.
(def %lzo-match!
  (fn (_ o op oend m n)
    (%behind m op)
    (%need-op op oend n)
    (%lzo-copy o op m n)))

; The decoder's states: 0 the loop's head, 1 after a literal run, 2 a match
; whose opcode is t, 3 after a match, 4 the t literals after one, 5 a
; literal run whose opcode is t.  Answers the bytes decoded at the end.
(def %lzo-steps
  (fn (self i end o oend st ip op t)
    (match
      ((int= st 0)
        (if (int< ip end)
          (do (def c (%ib i ip))
              (self i end o oend (if (int< c 16) 5 2) (int+ ip 1) op c))
          (%lzo-bad "has no end marker")))
      ((int= st 5)
        (do (def e (if (int= t 0) (%lzo-ext i ip end 15) (pair t ip)))
            (def n (int+ (first e) 3))
            (def p (rest e))
            (%need-op op oend n)
            (%need-ip p end (int+ n 1))
            (mem-copy (%at o op) (%at i p) n)
            (self i end o oend 1 (int+ p n) (int+ op n) 0)))
      ((int= st 1)
        (do (def c (%rd i ip end))
            (if (int< 15 c) (self i end o oend 2 (int+ ip 1) op c)
              (do (%lzo-match! o op oend (int- (int- (int- op 2049) (int>> c 2)) (int<< (%rd i (int+ ip 1) end) 2)) 3)
                  (self i end o oend 3 (int+ ip 2) (int+ op 3) 0)))))
      ((int= st 2)
        (match
          ((int< 63 t)
            (do (def n (int+ (int>> t 5) 1))
                (%lzo-match! o op oend (int- (int- (int- op 1) (int& (int>> t 2) 7)) (int<< (%rd i ip end) 3)) n)
                (self i end o oend 3 (int+ ip 1) (int+ op n) 0)))
          ((int< 31 t)
            (do (def e (if (int= (int& t 31) 0) (%lzo-ext i ip end 31) (pair (int& t 31) ip)))
                (def p (rest e))
                (def n (int+ (first e) 2))
                (%lzo-match! o op oend (int- (int- op 1) (int+ (int>> (%rd i p end) 2) (int<< (%rd i (int+ p 1) end) 6))) n)
                (self i end o oend 3 (int+ p 2) (int+ op n) 0)))
          ((int< 15 t)
            (do (def e (if (int= (int& t 7) 0) (%lzo-ext i ip end 7) (pair (int& t 7) ip)))
                (def p (rest e))
                (def m (int- (int- op (int<< (int& t 8) 11)) (int+ (int>> (%rd i p end) 2) (int<< (%rd i (int+ p 1) end) 6))))
                (if (int= m op)
                  (if (int= (int+ p 2) end) op (%lzo-bad "has bytes after its end marker"))
                  (do (def n (int+ (first e) 2))
                      (%lzo-match! o op oend (int- m 16384) n)
                      (self i end o oend 3 (int+ p 2) (int+ op n) 0)))))
          (#t
            (do (%lzo-match! o op oend (int- (int- (int- op 1) (int>> t 2)) (int<< (%rd i ip end) 2)) 2)
                (self i end o oend 3 (int+ ip 1) (int+ op 2) 0)))))
      ((int= st 3)
        (do (def k (int& (%ib i (int- ip 2)) 3))
            (self i end o oend (if (int= k 0) 0 4) ip op k)))
      (#t
        (do (%need-op op oend t)
            (%need-ip ip end (int+ t 1))
            (mem-copy (%at o op) (%at i ip) t)
            (def p (int+ ip t))
            (if (int< (int+ p 1) end)
              (self i end o oend 2 (int+ p 1) (int+ op t) (%ib i p))
              (%lzo-bad "has no end marker")))))))

; n bytes of s from start decoded to a region of size bytes: (OUT N).  An
; opening byte past 17 is a literal run of that less 17.
(def %lzo1x
  (fn (_ s start n size)
    (def o (str-make (if (int< size 1) 1 size)))
    (def i (%at (str->ptr s) start))
    (def op
      (match
        ((int< n 1) (%lzo-bad "has no end marker"))
        ((int< 17 (%ib i 0))
          (do (def t (int- (%ib i 0) 17))
              (if (int< t 4) (%lzo-steps i n (str->ptr o) size 4 1 0 t)
                (do (%need-op 0 size t)
                    (%need-ip 1 n (int+ t 1))
                    (mem-copy (str->ptr o) (%at i 1) t)
                    (%lzo-steps i n (str->ptr o) size 1 (int+ 1 t) t 0)))))
        (#t (%lzo-steps i n (str->ptr o) size 0 0 0 0))))
    (list o op)))

; --- checksums ---------------------------------------------------------------------

; Adler-32's two sums, (LOW . HIGH), each under 65521, whatever the word's
; width, and the number they make.
(def %adler-sums
  (fn (_ s n start)
    (def r (Inflate adler32 s n start))
    (pair (int& r 65535) (int& (int>> r 16) 65535))))

(def %adler-value (fn (_ a) (+ (* 65536 (rest a)) (first a))))

(def %adler-of (fn (_ s n start) (%adler-value (%adler-sums s n start))))

; The sums of a's bytes then b's, of which there are n: Adler-32 carried on
; across pieces, as zlib's adler32_combine joins them.
(def %adler-join
  (fn (_ a b n)
    (def r (% n 65521))
    (pair (% (+ (first a) (+ (first b) 65520)) 65521)
          (% (+ (% (* r (first a)) 65521) (+ (rest a) (+ (rest b) (- 65521 r)))) 65521))))

; --- the stream's state, in the slots of one vector ----------------------------------
;
; The input held, its capacity and count, and how much of it is read; where
; the stream is; the header's flags, their low 24 bits; the extra field's
; bytes still to read, and its two sums so far; whether checksums are
; verified; the output this call has decoded, as (OUT . N) pieces, latest
; first; and the extra field's 16 MB pieces still to read after those in
; %XLEFT, which keeps a length past the word in parts that fit it.
(def %IN 1)
(def %INCAP 2)
(def %INCNT 3)
(def %POS 4)
(def %PHASE 5)
(def %FLAGS 6)
(def %XLEFT 7)
(def %XADLER 8)
(def %XCRC 9)
(def %CHECKS 10)
(def %PIECES 11)
(def %XHI 12)
(def %NSLOTS 12)

(def %F-ADLER32-D 1)
(def %F-ADLER32-C 2)
(def %F-EXTRA 64)
(def %F-CRC32-D 256)
(def %F-CRC32-C 512)
(def %F-FILTER 2048)
(def %F-H-CRC32 4096)
(def %F-RESERVED 1032192)

(def %flag? (fn (_ z f) (not (int= 0 (int& (obj-ref z %FLAGS) f)))))

; --- the input held -------------------------------------------------------------

(def %have (fn (_ z) (int- (obj-ref z %INCNT) (obj-ref z %POS))))
(def %b (fn (_ z i) (int& (ptr-ref (str->ptr (obj-ref z %IN)) (int+ (obj-ref z %POS) i) 1) 255)))
(def %skip! (fn (_ z n) (obj-set! z %POS (int+ (obj-ref z %POS) n))))

; n bytes from i, most significant first, as the number they are.
(def %be
  (fn (_ z i n)
    ((fn (self k acc) (if (int< k n) (self (int+ k 1) (+ (* acc 256) (%b z (int+ i k)))) acc)) 0 0)))

; The header's sum of n bytes from i: CRC32 when its flags say so, else Adler-32.
(def %sum-of
  (fn (_ z i n)
    (if (%flag? z %F-H-CRC32)
      (Crc32 of (obj-ref z %IN) (int+ (obj-ref z %POS) i) n)
      (%adler-of (obj-ref z %IN) n (int+ (obj-ref z %POS) i)))))

; n bytes of buf from start held after those not yet read, which move to the
; front first.
(def %take-input!
  (fn (_ z buf start n)
    (def left (%have z))
    (def total (int+ left n))
    (def cap ((fn (self c) (if (int< c total) (self (* c 2)) c)) (obj-ref z %INCAP)))
    ; the bytes left go to a region of their own unless they are at its front
    ; already, so no copy reads where it writes
    (def r (if (if (int< (obj-ref z %INCAP) total) #t (if (int< 0 left) (int< 0 (obj-ref z %POS)) #f))
             (str-make cap) (obj-ref z %IN)))
    (if (int< 0 left) (mem-copy (str->ptr r) (%at (str->ptr (obj-ref z %IN)) (obj-ref z %POS)) left) ())
    (if (int< 0 n) (mem-copy (%at (str->ptr r) left) (%at (str->ptr buf) start) n) ())
    (obj-set! z %IN r)
    (obj-set! z %INCAP cap)
    (obj-set! z %INCNT total)
    (obj-set! z %POS 0)))

; This call's pieces as one region, (OUT N).
(def %joined
  (fn (_ z)
    (def ps (List reverse (obj-ref z %PIECES)))
    (obj-set! z %PIECES ())
    (match
      ((null? ps) (list (first (Bytes zeros 1)) 0))
      ((null? (rest ps)) (list (first (first ps)) (rest (first ps))))
      (#t (do (def total (List fold (fn (_ acc p) (int+ acc (rest p))) 0 ps))
              (def r (str-make total))
              (List fold (fn (_ at p) (do (mem-copy (%at (str->ptr r) at) (str->ptr (first p)) (rest p)) (int+ at (rest p)))) 0 ps)
              (list r total))))))

; --- the header ---------------------------------------------------------------------

(def %magic (list 137 76 90 79 0 13 10 26 10))

(def %magic?
  (fn (_ z)
    ((fn (self i l) (if (null? l) #t (if (int= (first l) (%b z i)) (self (int+ i 1) (rest l)) #f))) 0 %magic)))

(def %header-error
  (fn (_ code what)
    (Err raise (lit value) (Str8 append "Unlzo: " what) (list (pair (lit lzo) (lit header)) (pair (lit code) code)))))

; The fixed part, 25 bytes: lzop's version, the library's, the version
; needed, the method, the level, the flags, the mode, the time in two
; words, and the name's length.  Checked in busybox's order, each refusal
; its number.
(def %header!
  (fn (_ z)
    (def version (%be z 0 2))
    (def needed (%be z 4 2))
    (def method (%b z 6))
    (def level (if (int= 0 (%b z 7)) (match ((int= method 1) 3) ((int= method 2) 1) (#t 9)) (%b z 7)))
    (obj-set! z %FLAGS (%be z 9 3))
    (match
      ((int< version 2368) (%header-error 3 "the header's lzop version is before 0.94"))
      ((int< 4112 needed) (%header-error 16 "the header needs a later lzop to read it"))
      ((int< needed 2368) (%header-error 3 "the header needs an lzop before 0.94"))
      ((int= method 0) (%header-error 14 "the header names no method"))
      ((int< 3 method) (%header-error -1 "the header's method is not LZO1X"))
      ((int< 9 level) (%header-error 15 "the header's level is past 9"))
      ((%flag? z %F-FILTER) (%header-error 16 "the header asks for a filter"))
      ((%flag? z %F-RESERVED) (%header-error -13 "the header sets a reserved flag"))
      (#t (obj-set! z %PHASE (lit name))))))

; The name, then the header's sum over all of it.
(def %name!
  (fn (_ z)
    (def l (int+ 25 (%b z 24)))
    (if (= (%sum-of z 0 l) (%be z l 4)) ()
      (%header-error 2 "the header's checksum does not match"))
    (%skip! z (int+ l 4))
    (obj-set! z %PHASE (if (%flag? z %F-EXTRA) (lit extra-size) (lit block)))))

; The extra field: its size in four bytes, the bytes, then the sum of both,
; read a piece at a time.
(def %extra-size!
  (fn (_ z)
    (obj-set! z %XHI (%b z 0))
    (obj-set! z %XLEFT (%be z 1 3))
    (obj-set! z %XADLER (%adler-sums (obj-ref z %IN) 4 (obj-ref z %POS)))
    (obj-set! z %XCRC (Crc32 of (obj-ref z %IN) (obj-ref z %POS) 4))
    (%skip! z 4)
    (obj-set! z %PHASE (lit extra))))

(def %extra!
  (fn (_ z)
    (def n (if (< (obj-ref z %XLEFT) (%have z)) (obj-ref z %XLEFT) (%have z)))
    (obj-set! z %XADLER (%adler-join (obj-ref z %XADLER) (%adler-sums (obj-ref z %IN) n (obj-ref z %POS)) n))
    (obj-set! z %XCRC (Crc32 update (obj-ref z %XCRC) (obj-ref z %IN) (obj-ref z %POS) n))
    (obj-set! z %XLEFT (- (obj-ref z %XLEFT) n))
    (%skip! z n)
    (match
      ((not (= 0 (obj-ref z %XLEFT))) ())
      ((int= 0 (obj-ref z %XHI)) (obj-set! z %PHASE (lit extra-sum)))
      (#t (do (obj-set! z %XHI (int- (obj-ref z %XHI) 1)) (obj-set! z %XLEFT 16777216))))))

(def %extra-sum!
  (fn (_ z)
    (if (= (%be z 0 4) (if (%flag? z %F-H-CRC32) (obj-ref z %XCRC) (%adler-value (obj-ref z %XADLER)))) ()
      (%header-error 3 "the extra field's checksum does not match"))
    (%skip! z 4)
    (obj-set! z %PHASE (lit block))))

; --- blocks ---------------------------------------------------------------------------
;
; Its size decoded, four bytes, 0 for the end; the size of its data; the
; checksums of what it decodes to, Adler-32 then CRC32, as the flags say;
; for a block that is compressed, those of its data; then the data.

(def %checks-of
  (fn (_ z adler crc) (int+ (if (%flag? z adler) 1 0) (if (%flag? z crc) 1 0))))

; The sums at i, as the flags say, against the bytes n from start of s.
(def %verify!
  (fn (_ z i adler crc s start n)
    (def k (if (%flag? z adler)
             (if (= (%be z i 4) (%adler-of s n start)) (int+ i 4) (%fail (lit checksum) "a block's Adler-32 does not match"))
             i))
    (if (%flag? z crc)
      (if (= (%be z k 4) (Crc32 of s start n)) () (%fail (lit checksum) "a block's CRC32 does not match"))
      ())))

; A block's sizes are four bytes, whose number can be past a narrow word, so
; these read them a byte and three at a time.  The split marker is
; 0xffffffff; MAX_BLOCK_SIZE, 64 MiB, is 0x04000000: its top byte 4.
(def %split? (fn (_ z) (if (int= 255 (%b z 0)) (int= 16777215 (%be z 1 3)) #f)))

(def %past-max-block?
  (fn (_ z i)
    (def top (%b z i))
    (if (int< 4 top) #t (if (int= 4 top) (not (int= 0 (%be z (int+ i 1) 3))) #f))))

; One step at a block: #f while what it needs is not held.
(def %block!
  (fn (_ z final?)
    (def have (%have z))
    (def wait (fn (_ what) (if final? (%fail (lit short) what) #f)))
    (match
      ((int< have 4) (wait "the stream ends before a block's size"))
      ((= 0 (%be z 0 4)) (do (%skip! z 4) (obj-set! z %PHASE (lit done)) #t))
      ((%split? z) (%fail (lit split) "the stream is a split lzop file"))
      ((%past-max-block? z 0) (%fail (lit data) "a block is past 64MB"))
      ((int< have 8) (wait "the stream ends inside a block's sizes"))
      ((if (= 0 (%be z 4 4)) #t (if (%past-max-block? z 4) #t (< (%be z 0 4) (%be z 4 4))))
        (%fail (lit data) "a block's data is longer than what it decodes to"))
      (#t
        (do (def dst (%be z 0 4))
            (def src (%be z 4 4))
            (def packed (int< src dst))
            (def nd (%checks-of z %F-ADLER32-D %F-CRC32-D))
            (def nc (if packed (%checks-of z %F-ADLER32-C %F-CRC32-C) 0))
            (def at (int+ 8 (int<< (int+ nd nc) 2)))
            (if (int< have (int+ at src)) (wait "the stream ends inside a block")
              (do (def s (obj-ref z %IN))
                  (def start (int+ (obj-ref z %POS) at))
                  (if (if packed (obj-ref z %CHECKS) #f)
                    (%verify! z (int+ 8 (int<< nd 2)) %F-ADLER32-C %F-CRC32-C s start src)
                    ())
                  (def out (if packed (%lzo1x s start src dst)
                             (do (def r (str-make dst)) (mem-copy (str->ptr r) (%at (str->ptr s) start) dst) (list r dst))))
                  (if (int= dst (first (rest out))) ()
                    (%fail (lit data) "a block decodes to less than its size"))
                  (if (obj-ref z %CHECKS) (%verify! z 8 %F-ADLER32-D %F-CRC32-D (first out) 0 dst) ())
                  (obj-set! z %PIECES (pair (pair (first out) dst) (obj-ref z %PIECES)))
                  (%skip! z (int+ at src))
                  #t))))))))

; --- the stream ----------------------------------------------------------------------

; One step from the bytes held: #t when it read some, #f when it waits for
; more.  final? says no more will come.
(def %step!
  (fn (_ z final?)
    (def ph (obj-ref z %PHASE))
    (def have (%have z))
    (def wait (fn (_ what) (if final? (%fail (lit short) what) #f)))
    (match
      ((eq? ph (lit done)) #f)
      ((eq? ph (lit magic))
        (match
          ((int< have 9) (wait "the stream ends inside its magic"))
          ((%magic? z) (do (%skip! z 9) (obj-set! z %PHASE (lit header)) #t))
          (#t (%fail (lit format) "the input is not an lzop file"))))
      ((eq? ph (lit header))
        (if (int< have 25) (wait "the stream ends inside its header") (do (%header! z) #t)))
      ((eq? ph (lit name))
        (if (int< have (int+ 29 (%b z 24))) (wait "the stream ends inside its header") (do (%name! z) #t)))
      ((eq? ph (lit extra-size))
        (if (int< have 4) (wait "the stream ends inside the header's extra field") (do (%extra-size! z) #t)))
      ((eq? ph (lit extra))
        (if (int< have 1) (wait "the stream ends inside the header's extra field") (do (%extra! z) #t)))
      ((eq? ph (lit extra-sum))
        (if (int< have 4) (wait "the stream ends inside the header's extra field") (do (%extra-sum! z) #t)))
      (#t (%block! z final?)))))

(def %steps!
  (fn (self z final?) (if (%step! z final?) (self z final?) ())))

; Is e a malformed stream's raise?
(def %lzo-error?
  (fn (_ e)
    (and (eq? (Err label e) (lit value))
         (List any? (fn (_ p) (and (pair? p) (eq? (first p) (lit lzo)))) (e data)))))

; What the bytes held decode to, as (OUT N).  A stream gone bad is over, and
; its raise carries what this call decoded before the block that failed.
(def %run
  (fn (_ z final?)
    (guard (e (if (%lzo-error? e) (%gone-bad! z e) (error e)))
      (do (%steps! z final?)
          (if final?
            (if (eq? (obj-ref z %PHASE) (lit done)) () (%fail (lit short) "the stream ends early"))
            ())
          (%joined z)))))

(def %gone-bad!
  (fn (_ z e)
    (def out (%joined z))
    (obj-set! z %PHASE (lit done))
    (Err raise (lit value) (e msg) (List append (e data) (list (pair (lit out) out))))))

(def %stream-new
  (fn (_ checks)
    (def z (Vector make %NSLOTS 0))
    (obj-set! z %IN (str-make 4096))
    (obj-set! z %INCAP 4096)
    (obj-set! z %PHASE (lit magic))
    (obj-set! z %CHECKS checks)
    (obj-set! z %PIECES ())
    z))

(def %feed
  (fn (_ z buf start n)
    (if (eq? (obj-ref z %PHASE) (lit done))
      (do (%take-input! z buf start n) (list (first (Bytes zeros 1)) 0))
      (do (%take-input! z buf start n) (%run z #f)))))

(def %finish
  (fn (_ z)
    (if (eq? (obj-ref z %PHASE) (lit done)) (list (first (Bytes zeros 1)) 0) (%run z #t))))

; finish's raise again, its output after a, what feed decoded before it.
(def %raise-after
  (fn (_ z a e)
    (def o (rest (Assoc entry (lit out) (e data))))
    (obj-set! z %PIECES (list (pair (first o) (first (rest o))) (pair (first a) (first (rest a)))))
    (Err raise (lit value) (e msg)
      (List append (List filter (fn (_ p) (not (eq? (first p) (lit out)))) (e data)) (list (pair (lit out) (%joined z)))))))

(def %span
  (fn (_ s span)
    (match
      ((null? span) (list 0 (str-byte-len s)))
      ((null? (rest span)) (list (first span) (int- (str-byte-len s) (first span))))
      (#t (list (first span) (first (rest span)))))))

(def-class Unlzo ()
  (doc "lzop decompression in pure x-lang, the .lzo format busybox's lzop -d, lzopcat and unlzop read: LZO1X blocks, their Adler-32 and CRC32 checksums verified. (Unlzo decode s start n) answers (OUT N USED); a stream can also be fed a piece at a time: stream, feed, finish, done?, rest; (Unlzo block s start n size) decodes one LZO1X block. A malformed stream raises a label 'value whose data holds (lzo . KIND) -- 'short when the input ends inside it, 'format when it is not lzop's, 'header for a header refused, with (code . N), busybox's header_error number, 'split for a split file, 'checksum for a checksum that does not match, else 'data -- and (out OUT N), what that call decoded before the block that failed."
    (example "(do (import x/codec/bytes) (def z (Bytes of-hex \"894c5a4f000d0a1a0a104020a0094001050300000d000081a46b0b96b8000000000037d404590000000500000005056d0195616263640a00000000\")) (first (rest (Unlzo decode (first z) 0 (Bytes length z)))))" "5"))
  (static
    (method decode (self (param s STRING "Bytes holding an lzop file")
                         . (param span INTEGER "START, then LENGTH: where the file starts in s and how many bytes of s it may use; default all of s"))
      (doc "Decompress the lzop file in s, to the block that ends it; the bytes after are not read. Give LENGTH for binary input: s's own length is measured to its first NUL, and a header holds one."
        (returns LIST "(OUT N USED): the output region, its byte count, and the input bytes the file used")
        (example "(do (import x/codec/bytes) (def z (Bytes of-hex \"894c5a4f000d0a1a0a104020a0094001050300000d000081a46b0b96b8000000000037d4045900000000\")) (first (rest (Unlzo decode (first z) 0 (Bytes length z)))))" "0"))
      (def sp (%span s span))
      (def z (%stream-new #t))
      (def a (%feed z s (first sp) (first (rest sp))))
      (def b (guard (e (if (%lzo-error? e) (%raise-after z a e) (error e))) (%finish z)))
      (obj-set! z %PIECES (list (pair (first b) (first (rest b))) (pair (first a) (first (rest a)))))
      (def out (%joined z))
      (list (first out) (first (rest out)) (int- (first (rest sp)) (%have z))))
    (method stream (self . (param checks BOOL "#f to leave the checksums unverified, as lzop -F reads; default #t"))
      (doc "An lzop file to be fed a piece at a time with (Unlzo feed), what lzop wants of a file it must not read whole. A block is decoded once all of it is held, so between pieces the input held is under a block, 64MB at most."
        (returns VECTOR "The stream")
        (example "(let ((z (Unlzo stream))) (Unlzo done? z))" "#f"))
      (%stream-new (if (null? checks) #t (first checks))))
    (method feed (self (param z VECTOR "An (Unlzo stream)")
                       (param s STRING "Bytes holding the next piece")
                       (param start INTEGER "Where the piece starts in s")
                       (param n INTEGER "How many bytes it is"))
      (doc "Give the stream n more bytes. Answers what the blocks they complete decode to. Once the end is reached, more bytes are kept for (Unlzo rest) and answer none. A malformed stream raises a label 'value whose data holds (lzo . KIND) and (out OUT N), what this call decoded before the block that failed, and the stream is over."
        (returns LIST "(OUT N): a region and how many of its bytes came out")
        (example "(do (import x/codec/bytes) (def b (Bytes of-hex \"894c5a4f000d0a1a0a104020a0094001050300000d000081a46b0b96b8000000000037d404590000000500000005056d0195616263640a00000000\")) (def z (Unlzo stream)) (first (rest (Unlzo feed z (first b) 0 (Bytes length b)))))" "5"))
      (%feed z s start n))
    (method finish (self (param z VECTOR "An (Unlzo stream)"))
      (doc "The input has ended: a file cut short raises a label 'value whose data holds (lzo . short) and (out OUT N), what this call decoded before it ran out."
        (returns LIST "(OUT N), as feed answers")
        (example "(do (import x/codec/bytes) (def b (Bytes of-hex \"894c5a4f000d0a1a0a104020a0094001050300000d000081a46b0b96b8000000000037d404590000000500000005056d0195616263640a00000000\")) (def z (Unlzo stream)) (Unlzo feed z (first b) 0 (Bytes length b)) (first (rest (Unlzo finish z))))" "0"))
      (%finish z))
    (method done? (self (param z VECTOR "An (Unlzo stream)"))
      (doc "Has the end been reached: the block that ends the file, finish, or a raise?"
        (returns BOOL "#t once it has")
        (example "(do (import x/codec/bytes) (def b (Bytes of-hex \"894c5a4f000d0a1a0a104020a0094001050300000d000081a46b0b96b8000000000037d4045900000000\")) (def z (Unlzo stream)) (Unlzo feed z (first b) 0 (Bytes length b)) (Unlzo done? z))" "#t"))
      (eq? (obj-ref z %PHASE) (lit done)))
    (method rest (self (param z VECTOR "An (Unlzo stream)"))
      (doc "The input not used: once the stream is done, the bytes after the block that ends the file."
        (returns LIST "(BUF N): a region and how many bytes of it")
        (example "(do (import x/codec/bytes) (def b (Bytes of-hex \"894c5a4f000d0a1a0a104020a0094001050300000d000081a46b0b96b8000000000037d4045900000000414243\")) (def z (Unlzo stream)) (Unlzo feed z (first b) 0 (Bytes length b)) (first (rest (Unlzo rest z))))" "3"))
      (def n (%have z))
      (def r (str-make (if (int< n 1) 1 n)))
      (if (int< 0 n) (mem-copy (str->ptr r) (%at (str->ptr (obj-ref z %IN)) (obj-ref z %POS)) n) ())
      (list r n))
    (method block (self (param s STRING "Bytes holding an LZO1X block")
                        (param start INTEGER "Where it starts in s")
                        (param n INTEGER "How many bytes it is")
                        (param size INTEGER "How many bytes it decodes to at most"))
      (doc "Decode one LZO1X block, as lzo1x_decompress_safe does: every read held to the n bytes, every write to size, every match to the output so far, and the block ending with its end marker at its last byte. A block that does not raises a label 'value whose data holds (lzo . data)."
        (returns LIST "(OUT N): the output region and how many bytes the block decoded to")
        (example "(do (import x/codec/bytes) (def b (Bytes of-hex \"1561626364ec00110000\")) (first (rest (Unlzo block (first b) 0 (Bytes length b) 64))))" "12"))
      (%lzo1x s start n size))))

(doc (provide x/codec/unlzo Unlzo)
  (example "(do (import x/codec/bytes) (def z (Bytes of-hex \"894c5a4f000d0a1a0a104020a0094001050300000d000081a46b0b96b8000000000037d404590000000500000005056d0195616263640a00000000\")) (def r (Unlzo decode (first z) 0 (Bytes length z))) (Bytes hex (list (first r) 0 (first (rest r)))))" "\"616263640a\"")
  "lzop decompression in pure x-lang, the .lzo format: (Unlzo decode s start n) answers (OUT N USED); stream, feed, finish, done? and rest decode a piece at a time, and block decodes one LZO1X block.")
