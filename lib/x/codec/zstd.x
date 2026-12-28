; zstd.x -- Zstd: Zstandard frames (RFC 8878) decoded in pure x-lang.
;
; Parquet pages that DuckDB writes with COMPRESSION zstd, and much else,
; are Zstandard frames.  A frame is a magic number, a header -- the window,
; a dictionary id, the content size, whether a checksum follows -- then
; blocks, each raw, one byte repeated, or compressed, and last an optional
; checksum: the low 32 bits of the content's XXH64.  A compressed block is
; a literals section and a sequences section.  The literals are raw, one
; byte repeated, or Huffman-coded in one stream or four; a Huffman block
; describes its tree, or reuses the one before it.  Each sequence copies
; some literals, then a match: so many bytes from an offset back, or from
; one of the last three offsets used.  The codes for a sequence's three
; numbers are FSE-coded, from a predefined table, a table of one code, a
; table the block describes, or the table the block before used.  The FSE
; and Huffman streams are read backwards, from an end mark in their last
; byte; the descriptions of the tables are read forwards.  A skippable
; frame is passed over, and frames may follow one another.
;
; Input is a byte region, a start and a length; output is a (str make)
; region, grown as the frames need, as Snappy's and Inflate's are.  A
; malformed frame raises a label 'value naming what was wrong.  A frame
; that needs a dictionary is refused by name: this decoder takes none.
(module x/codec/zstd)

(import x/type/vector)
(import x/sys/gc)

(import x/core/doors int& int* int+ int- int/ int->ptr int< int<< int= int>> int^ int| mem-copy mem-set obj-ref obj-set! ptr->int ptr-ref ptr-set! str->ptr str-byte-len str-make)

; The comparisons and bit operations go through the int doors, as
; Snappy's and Inflate's do.  There is no int > or >=: a > b is written
; (int< b a).

; A decode's state, in the slots of one vector (slot k holds field k): the
; input's address, its length and how much of it is read; the output
; region, its address, its room and how much of it is written; where the
; frame's content starts in the output and the largest block it allows;
; the three repeat offsets; the literals of the block, their address,
; count and how many are used, and the region Huffman literals are decoded
; into; the Huffman table, its symbols and lengths a region each, and its
; longest code, 0 for none; the three FSE tables the last block used,
; each a region and its accuracy; the backward bitstream, its address,
; length and the bits still unread; the three FSE states; a region for a
; Huffman tree's weights; the loops' turns since the last collection;
; the three predefined FSE tables, each made the first time a block of
; this decode uses it.
(def %IN 1)
(def %INLEN 2)
(def %INCNT 3)
(def %OUT 4)
(def %OUTP 5)
(def %OUTCAP 6)
(def %OUTCNT 7)
(def %FSTART 8)
(def %BLKMAX 9)
(def %REP1 10)
(def %REP2 11)
(def %REP3 12)
(def %LITP 13)
(def %LITN 14)
(def %LITI 15)
(def %LITBUF 16)
(def %HSYM 17)
(def %HNB 18)
(def %HBITS 19)
(def %LLT 20)
(def %LLA 21)
(def %OFT 22)
(def %OFA 23)
(def %MLT 24)
(def %MLA 25)
(def %BSP 26)
(def %BSLEN 27)
(def %BITS 28)
(def %SLL 29)
(def %SOF 30)
(def %SML 31)
(def %WTS 32)
(def %TURNS 33)
(def %LLP 34)
(def %OFP 35)
(def %MLP 36)
(def %SLOTS 36)

; A block never holds more than 128K, whatever the window.
(def %BLOCK-MAX 131072)

; A Huffman code is at most 11 bits.
(def %HUF-MAX 11)

; An offset code past 30 would need an offset past 2^31, which a 4-byte
; word cannot hold.
(def %OFC-MAX 30)

; The output's room before its first frame says how much it holds.
(def %START-ROOM 4096)

(def %fail (fn (_ what) (Err raise (lit value) (Str8 append "Zstd: " what) ())))

(def %at (fn (_ p off) (int->ptr (int+ (ptr->int p) off))))

; Collection is the caller's to place, as Snappy's is: each loop counts its
; turns in a slot of the state and collects every %COLLECT-EVERY of them.
; The regions read and written through raw addresses are held by the
; state, so a collection leaves them where they are.
(def %COLLECT-EVERY 4096)

(def %turn!
  (fn (_ s)
    (def k (int+ (obj-ref s %TURNS) 1))
    (if (int< k %COLLECT-EVERY)
      (obj-set! s %TURNS k)
      (do (obj-set! s %TURNS 0) (Heap collect)))))

; The position of x's highest set bit; 0 for 0 and 1.
(def %hibit (fn (self x) (if (int< x 2) 0 (int+ 1 (self (int>> x 1))))))

; --- input -------------------------------------------------------------

(def %need
  (fn (_ s n)
    (if (int< (int- (obj-ref s %INLEN) (obj-ref s %INCNT)) n)
      (%fail "the input ends inside a frame")
      ())))

(def %byte
  (fn (_ s)
    (def i (obj-ref s %INCNT))
    (if (int= i (obj-ref s %INLEN)) (%fail "the input ends inside a frame") ())
    (obj-set! s %INCNT (int+ i 1))
    (int& (ptr-ref (obj-ref s %IN) i 1) 255)))

; The next byte of a block that ends at `end`.
(def %byte-in
  (fn (_ s end)
    (if (int< (obj-ref s %INCNT) end) () (%fail "a block's sections run past its end"))
    (%byte s)))

; An n-byte little-endian number from the input, byte k of it next.
(def %le
  (fn (self s k n acc)
    (if (int= k n) acc
      (self s (int+ k 1) n (int| acc (int<< (%byte s) (int<< k 3)))))))

(def %u16
  (fn (_ p i)
    (int| (int& (ptr-ref p i 1) 255) (int<< (int& (ptr-ref p (int+ i 1) 1) 255) 8))))

; --- output ------------------------------------------------------------

; Room for n more bytes: the region is made again, twice the size or as
; big as needed, and what is written copied across.
(def %room!
  (fn (_ s n)
    (def need (int+ (obj-ref s %OUTCNT) n))
    (def cap (obj-ref s %OUTCAP))
    (if (int< cap need)
      (do (def twice (int<< cap 1))
          (def ncap (if (int< need twice) twice need))
          (def out (str-make ncap))
          (mem-copy (str->ptr out) (obj-ref s %OUTP) (obj-ref s %OUTCNT))
          (obj-set! s %OUT out)
          (obj-set! s %OUTP (str->ptr out))
          (obj-set! s %OUTCAP ncap))
      ())))

; len bytes at `at` copied from off back.  Where the two overlap, the
; bytes copied repeat with period off, so each copy takes what the last
; wrote and the period doubles.
(def %copy-run!
  (fn (self p at off len)
    (if (int< off len)
      (do (mem-copy (%at p at) (%at p (int- at off)) off)
          (self p (int+ at off) (int<< off 1) (int- len off)))
      (mem-copy (%at p at) (%at p (int- at off)) len))))

; --- bits --------------------------------------------------------------

; n bits, n at most 16, from bit lo of the len bytes at p, least
; significant first; bytes past the end read as 0.
(def %get
  (fn (_ p len lo n)
    (def i (int>> lo 3))
    (def b0 (if (int< i len) (int& (ptr-ref p i 1) 255) 0))
    (def b1 (if (int< (int+ i 1) len) (int& (ptr-ref p (int+ i 1) 1) 255) 0))
    (def b2 (if (int< (int+ i 2) len) (int& (ptr-ref p (int+ i 2) 1) 255) 0))
    (int& (int>> (int| b0 (int| (int<< b1 8) (int<< b2 16))) (int& lo 7))
          (int- (int<< 1 n) 1))))

; A backward bitstream, the bytes from `from` to `to` of the input: it is
; read from its end, past the zeros and the 1 that mark it in its last
; byte.  %BITS counts the bits still unread; it goes below 0 when a read
; runs past the start, whose missing bits read as 0.
(def %bits-init!
  (fn (_ s from to)
    (if (int< from to) () (%fail "an empty bitstream"))
    (def p (%at (obj-ref s %IN) from))
    (def len (int- to from))
    (def last (int& (ptr-ref p (int- len 1) 1) 255))
    (if (int= last 0) (%fail "a bitstream with no end mark") ())
    (obj-set! s %BSP p)
    (obj-set! s %BSLEN len)
    (obj-set! s %BITS (int+ (int<< (int- len 1) 3) (%hibit last)))))

; The next n bits, n at most 16, without reading them.
(def %peek
  (fn (_ s n)
    (def b (obj-ref s %BITS))
    (def lo (int- b n))
    (if (int< lo 0)
      (if (int< 0 b) (int<< (%get (obj-ref s %BSP) (obj-ref s %BSLEN) 0 b) (int- n b)) 0)
      (%get (obj-ref s %BSP) (obj-ref s %BSLEN) lo n))))

; The next n bits, read; past 16 in two reads, the high bits first.
(def %read
  (fn (self s n)
    (if (int= n 0) 0
      (if (int< 16 n)
        (do (def hi (self s (int- n 16)))
            (int| (int<< hi 16) (self s 16)))
        (do (def v (%peek s n))
            (obj-set! s %BITS (int- (obj-ref s %BITS) n))
            v)))))

; --- FSE tables --------------------------------------------------------
;
; A table of 2^al cells, 4 bytes each: the code, the bits the next state
; reads, and the state's baseline, 2 bytes.

(def %fse-sym (fn (_ tp st) (int& (ptr-ref tp (int<< st 2) 1) 255)))

; The state after st: its baseline plus the bits it reads.
(def %fse-next
  (fn (_ tp st s)
    (def c (int<< st 2))
    (int+ (int& (ptr-ref tp (int+ c 2) 2) 65535) (%read s (int& (ptr-ref tp (int+ c 1) 1) 255)))))

; The codes counted -1, "less than one", take one cell each from the top.
(def %fse-lows
  (fn (self tp counts next sym nsym high)
    (if (int< sym nsym)
      (do (def c (obj-ref counts (int+ sym 1)))
          (if (int= c -1)
            (do (ptr-set! tp (int<< high 2) sym 1)
                (obj-set! next (int+ sym 1) 1)
                (self tp counts next (int+ sym 1) nsym (int- high 1)))
            (do (obj-set! next (int+ sym 1) c)
                (self tp counts next (int+ sym 1) nsym high))))
      high)))

(def %fse-skip
  (fn (self pos step mask high)
    (if (int< high pos) (self (int& (int+ pos step) mask) step mask high) pos)))

(def %fse-place
  (fn (self tp sym k pos step mask high)
    (if (int< 0 k)
      (do (ptr-set! tp (int<< pos 2) sym 1)
          (self tp sym (int- k 1) (%fse-skip (int& (int+ pos step) mask) step mask high) step mask high))
      pos)))

; The others spread through the rest, a step apart.
(def %fse-spread
  (fn (self tp counts sym nsym pos step mask high)
    (if (int< sym nsym)
      (do (def c (obj-ref counts (int+ sym 1)))
          (self tp counts (int+ sym 1) nsym
                (if (int< 0 c) (%fse-place tp sym c pos step mask high) pos)
                step mask high))
      pos)))

; Each cell's next-state bits and baseline, from the count of its code's
; cells seen so far.
(def %fse-cells
  (fn (self tp next u size al)
    (if (int< u size)
      (do (def sym (int& (ptr-ref tp (int<< u 2) 1) 255))
          (def ns (obj-ref next (int+ sym 1)))
          (obj-set! next (int+ sym 1) (int+ ns 1))
          (def nb (int- al (%hibit ns)))
          (ptr-set! tp (int+ (int<< u 2) 1) nb 1)
          (ptr-set! tp (int+ (int<< u 2) 2) (int- (int<< ns nb) size) 2)
          (self tp next (int+ u 1) size al))
      ())))

; The table for nsym counts, counts slot k+1 holding code k's.
(def %fse-build
  (fn (_ counts nsym al)
    (def size (int<< 1 al))
    (def t (str-make (int<< size 2)))
    (def tp (str->ptr t))
    (def next (Vector make nsym 0))
    (def high (%fse-lows tp counts next 0 nsym (int- size 1)))
    (def end (%fse-spread tp counts 0 nsym 0 (int+ (int+ (int>> size 1) (int>> size 3)) 3) (int- size 1) high))
    (if (int= end 0) () (%fail "an FSE table whose codes do not spread across it"))
    (%fse-cells tp next 0 size al)
    t))

; A table description, read forwards: the accuracy, then each code's
; count in as few bits as what is left allows, a zero count followed by
; 2-bit runs of further zeros.  The reader's state, in a vector: the
; bytes' address and length, the bit position, the counts and how many.
(def %FP 1)
(def %FLEN 2)
(def %FPOS 3)
(def %FCOUNTS 4)
(def %FNSYM 5)

(def %zeros
  (fn (self f sym)
    (def pos (obj-ref f %FPOS))
    (def r (%get (obj-ref f %FP) (obj-ref f %FLEN) pos 2))
    (obj-set! f %FPOS (int+ pos 2))
    (if (int= r 3) (self f (int+ sym 3)) (int+ sym r))))

(def %nc-wide
  (fn (_ v threshold max)
    (def w (int& v (int- (int<< threshold 1) 1)))
    (if (int< w threshold) w (int- w max))))

(def %ncount
  (fn (_ f sym rem threshold nbits maxsym)
    (if (if (int< 1 rem) (if (int< maxsym sym) #f #t) #f)
      (do (def pos (obj-ref f %FPOS))
          (def v (%get (obj-ref f %FP) (obj-ref f %FLEN) pos nbits))
          (def max (int- (int- (int<< threshold 1) 1) rem))
          (def low (int& v (int- threshold 1)))
          (def small (int< low max))
          (def count (int- (if small low (%nc-wide v threshold max)) 1))
          (obj-set! f %FPOS (int+ pos (if small (int- nbits 1) nbits)))
          (obj-set! (obj-ref f %FCOUNTS) (int+ sym 1) count)
          (def left (int- rem (if (int< count 0) 1 count)))
          (if (int< left 1) (%fail "an FSE table whose counts overrun it") ())
          (%ncount-go f (if (int= count 0) (%zeros f (int+ sym 1)) (int+ sym 1)) left threshold nbits maxsym))
      (do (obj-set! f %FNSYM sym) rem))))

(def %ncount-go
  (fn (self f sym rem threshold nbits maxsym)
    (if (int< rem threshold)
      (self f sym rem (int>> threshold 1) (int- nbits 1) maxsym)
      (%ncount f sym rem threshold nbits maxsym))))

; The description from `from`, at most to `to`: (TABLE AL USED).
(def %fse-read
  (fn (_ s from to maxal maxsym)
    (if (int< from to) () (%fail "an FSE table description past the end of its section"))
    (def f (Vector make 5 0))
    (obj-set! f %FP (%at (obj-ref s %IN) from))
    (obj-set! f %FLEN (int- to from))
    (def al (int+ (%get (obj-ref f %FP) (obj-ref f %FLEN) 0 4) 5))
    (if (int< maxal al) (%fail "an FSE table finer than its codes allow") ())
    (obj-set! f %FPOS 4)
    (def counts (Vector make 256 0))
    (obj-set! f %FCOUNTS counts)
    (def size (int<< 1 al))
    (def rem (%ncount f 0 (int+ size 1) size (int+ al 1) maxsym))
    (if (int= rem 1) () (%fail "an FSE table whose counts do not fill it"))
    (def pos (obj-ref f %FPOS))
    (if (int< (int<< (int- to from) 3) pos) (%fail "an FSE table description past the end of its section") ())
    (list (%fse-build counts (obj-ref f %FNSYM) al) al (int>> (int+ pos 7) 3))))

; The predefined tables (RFC 8878 3.1.1.3.2.2), each its counts and its
; accuracy.  The table itself is built in the decode that needs it, not
; here: a table is a region with zero bytes in it, and a state image
; carries a STRING's bytes only to the first zero byte, so a table built
; at load would come back from an image cut short.
(def %predefined
  (fn (_ pre)
    (def counts (first pre))
    (%fse-build (Vector from-list counts) (List length counts) (first (rest pre)))))

(def %ll-pre (list (lit (4 3 2 2 2 2 2 2 2 2 2 2 2 1 1 1 2 2 2 2 2 2 2 2 2 3 2 1 1 1 1 1 -1 -1 -1 -1)) 6))
(def %ml-pre (list (lit (1 4 3 2 2 2 2 2 2 1 1 1 1 1 1 1 1 1 1 1 1 1 1 1 1 1 1 1 1 1 1 1 1 1 1 1 1 1 1 1 1 1 1 1 1 1 -1 -1 -1 -1 -1 -1 -1)) 6))
(def %of-pre (list (lit (1 1 1 1 1 1 2 2 2 1 1 1 1 1 1 1 1 1 1 1 1 1 1 1 -1 -1 -1 -1 -1)) 5))

; Each literal-length and match-length code's baseline and extra bits.
(def %ll-base (Vector from-list (lit (0 1 2 3 4 5 6 7 8 9 10 11 12 13 14 15 16 18 20 22 24 28 32 40 48 64 128 256 512 1024 2048 4096 8192 16384 32768 65536))))
(def %ll-bits (Vector from-list (lit (0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 1 1 1 1 2 2 3 3 4 6 7 8 9 10 11 12 13 14 15 16))))
(def %ml-base (Vector from-list (lit (3 4 5 6 7 8 9 10 11 12 13 14 15 16 17 18 19 20 21 22 23 24 25 26 27 28 29 30 31 32 33 34 35 37 39 41 43 47 51 59 67 83 99 131 259 515 1027 2051 4099 8195 16387 32771 65539))))
(def %ml-bits (Vector from-list (lit (0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 1 1 1 1 2 2 3 3 4 4 5 7 8 9 10 11 12 13 14 15 16))))

; --- literals ----------------------------------------------------------

; A region of n bytes kept in a slot, made the first time it is asked for.
(def %scratch
  (fn (_ s slot n)
    (if (null? (obj-ref s slot)) (obj-set! s slot (str-make n)) ())
    (str->ptr (obj-ref s slot))))

(def %lit-plain!
  (fn (_ s end b0 type sf)
    (def n (if (int= (int& sf 1) 0) (int>> b0 3)
             (if (int= sf 1)
               (int| (int>> b0 4) (int<< (%byte-in s end) 4))
               (do (def b1 (%byte-in s end))
                   (int| (int>> b0 4) (int| (int<< b1 4) (int<< (%byte-in s end) 12)))))))
    (if (int< %BLOCK-MAX n) (%fail "literals of more than 128K") ())
    (if (int= type 0)
      (do (def i (obj-ref s %INCNT))
          (if (int< end (int+ i n)) (%fail "a block's sections run past its end") ())
          (obj-set! s %LITP (%at (obj-ref s %IN) i))
          (obj-set! s %INCNT (int+ i n)))
      (do (def buf (%scratch s %LITBUF %BLOCK-MAX))
          (mem-set buf (%byte-in s end) n)
          (obj-set! s %LITP buf)))
    (obj-set! s %LITN n)
    (obj-set! s %LITI 0)))

; The weights, 4 bits each, the first in a byte's high half.
(def %wdirect
  (fn (self p i w k n)
    (if (int< k n)
      (do (def b (int& (ptr-ref p (int+ i (int>> k 1)) 1) 255))
          (ptr-set! w k (if (int= (int& k 1) 0) (int>> b 4) (int& b 15)) 1)
          (self p i w (int+ k 1) n))
      n)))

; FSE-coded weights: two states take turns, and when a state's update
; runs past the start of the stream the other state's code is the last.
(def %wfse
  (fn (self tp w k s1 s2 s)
    (if (int< 253 k) (%fail "a Huffman tree of more than 255 weights") ())
    (ptr-set! w k (%fse-sym tp s1) 1)
    (def n1 (%fse-next tp s1 s))
    (if (int< (obj-ref s %BITS) 0)
      (do (ptr-set! w (int+ k 1) (%fse-sym tp s2) 1) (int+ k 2))
      (self tp w (int+ k 1) s2 n1 s))))

; Symbol k's code fills 2^(w-1) cells from its weight's next free one.
(def %huf-fill
  (fn (self w k nsym starts symp nbp mb)
    (if (int< k nsym)
      (do (def wt (int& (ptr-ref w k 1) 255))
          (if (int< 0 wt)
            (do (def at (obj-ref starts wt))
                (def len (int<< 1 (int- wt 1)))
                (mem-set (%at symp at) k len)
                (mem-set (%at nbp at) (int- (int+ mb 1) wt) len)
                (obj-set! starts wt (int+ at len)))
            ())
          (self w (int+ k 1) nsym starts symp nbp mb))
      ())))

(def %wsum
  (fn (self w k n counts acc)
    (if (int< k n)
      (do (def wt (int& (ptr-ref w k 1) 255))
          (if (int< %HUF-MAX wt) (%fail "a Huffman weight past 11") ())
          (if (int< 0 wt) (obj-set! counts wt (int+ (obj-ref counts wt) 1)) ())
          (self w (int+ k 1) n counts (if (int< 0 wt) (int+ acc (int<< 1 (int- wt 1))) acc)))
      acc)))

; The cells of each weight start where the lower weights' end: weight 1,
; the longest codes, first.
(def %huf-starts
  (fn (self counts wt at)
    (if (int< %HUF-MAX wt) ()
      (do (def c (obj-ref counts wt))
          (obj-set! counts wt at)
          (self counts (int+ wt 1) (int+ at (int* c (int<< 1 (int- wt 1)))))))))

; The table from n weights: the last symbol's weight is what completes the
; sum to a power of two, and each code is longest-code bits peeked.
(def %huf-build!
  (fn (_ s w n)
    (def counts (Vector make (int+ %HUF-MAX 1) 0))
    (def total (%wsum w 0 n counts 0))
    (if (int= total 0) (%fail "a Huffman tree with no weights") ())
    (def mb (int+ (%hibit total) 1))
    (if (int< %HUF-MAX mb) (%fail "a Huffman code longer than 11 bits") ())
    (def left (int- (int<< 1 mb) total))
    (if (int= (int& left (int- left 1)) 0) () (%fail "a Huffman tree its weights do not complete"))
    (def lastw (int+ (%hibit left) 1))
    (ptr-set! w n lastw 1)
    (obj-set! counts lastw (int+ (obj-ref counts lastw) 1))
    (%huf-starts counts 1 0)
    (%huf-fill w 0 (int+ n 1) counts
               (%scratch s %HSYM (int<< 1 %HUF-MAX)) (%scratch s %HNB (int<< 1 %HUF-MAX)) mb)
    (obj-set! s %HBITS mb)))

(def %huf-tree!
  (fn (_ s cend)
    (if (int< (obj-ref s %INCNT) cend) () (%fail "a Huffman tree description past the end of its literals"))
    (def hb (%byte s))
    (def w (%scratch s %WTS 256))
    (def i (obj-ref s %INCNT))
    (if (int< hb 128)
      (do (def wend (int+ i hb))
          (if (int< cend wend) (%fail "a Huffman tree description past the end of its literals") ())
          (def d (%fse-read s i wend 6 %HUF-MAX))
          (%bits-init! s (int+ i (first (rest (rest d)))) wend)
          (def tp (str->ptr (first d)))
          (def al (first (rest d)))
          (def s1 (%read s al))
          (def s2 (%read s al))
          (def n (%wfse tp w 0 s1 s2 s))
          (obj-set! s %INCNT wend)
          (%huf-build! s w n))
      (do (def n (int- hb 127))
          (def wend (int+ i (int>> (int+ n 1) 1)))
          (if (int< cend wend) (%fail "a Huffman tree description past the end of its literals") ())
          (%wdirect (obj-ref s %IN) i w 0 n)
          (obj-set! s %INCNT wend)
          (%huf-build! s w n)))))

; n literals from one stream, into dst from k: each code is found by
; peeking the longest code's bits.
(def %huf-syms!
  (fn (self s dst k n symp nbp mb)
    (if (int< k n)
      (do (def v (%peek s mb))
          (ptr-set! dst k (ptr-ref symp v 1) 1)
          (obj-set! s %BITS (int- (obj-ref s %BITS) (int& (ptr-ref nbp v 1) 255)))
          (%turn! s)
          (self s dst (int+ k 1) n symp nbp mb))
      ())))

(def %huf-stream!
  (fn (_ s buf at n from to)
    (%bits-init! s from to)
    (%huf-syms! s (%at buf at) 0 n (str->ptr (obj-ref s %HSYM)) (str->ptr (obj-ref s %HNB)) (obj-ref s %HBITS))
    (if (int= (obj-ref s %BITS) 0) () (%fail "a Huffman stream not read to its end"))))

; Four streams: a jump table of the first three's sizes, each of the
; first three a quarter of the literals rounded up, the last the rest.
(def %huf-four!
  (fn (_ s buf regen cend)
    (def i (obj-ref s %INCNT))
    (if (int< cend (int+ i 6)) (%fail "a jump table past the end of its literals") ())
    (def in (obj-ref s %IN))
    (def a (int+ i 6))
    (def b (int+ a (%u16 in i)))
    (def c (int+ b (%u16 in (int+ i 2))))
    (def d (int+ c (%u16 in (int+ i 4))))
    (if (int< cend d) (%fail "Huffman streams past the end of their literals") ())
    (def q (int>> (int+ regen 3) 2))
    (def r (int- regen (int* q 3)))
    (if (int< r 0) (%fail "four Huffman streams for fewer than four literals") ())
    (%huf-stream! s buf 0 q a b)
    (%huf-stream! s buf q q b c)
    (%huf-stream! s buf (int<< q 1) q c d)
    (%huf-stream! s buf (int* q 3) r d cend)))

(def %lit-huffman!
  (fn (_ s end b0 type sf)
    (def b1 (%byte-in s end))
    (def b2 (%byte-in s end))
    (def hi (int>> b0 4))
    (def regen
      (if (int< sf 2) (int| hi (int<< (int& b1 63) 4))
        (if (int= sf 2) (int| hi (int| (int<< b1 4) (int<< (int& b2 3) 12)))
          (int| hi (int| (int<< b1 4) (int<< (int& b2 63) 12))))))
    (def comp
      (if (int< sf 2) (int| (int>> b1 6) (int<< b2 2))
        (if (int= sf 2) (int| (int>> b2 2) (int<< (%byte-in s end) 6))
          (do (def b3 (%byte-in s end))
              (int| (int>> b2 6) (int| (int<< b3 2) (int<< (%byte-in s end) 10)))))))
    (if (int< %BLOCK-MAX regen) (%fail "literals of more than 128K") ())
    (def cend (int+ (obj-ref s %INCNT) comp))
    (if (int< end cend) (%fail "a block's sections run past its end") ())
    (if (int= type 2)
      (%huf-tree! s cend)
      (if (int= (obj-ref s %HBITS) 0) (%fail "treeless literals with no Huffman table before them") ()))
    (def buf (%scratch s %LITBUF %BLOCK-MAX))
    (if (int= sf 0)
      (%huf-stream! s buf 0 regen (obj-ref s %INCNT) cend)
      (%huf-four! s buf regen cend))
    (obj-set! s %INCNT cend)
    (obj-set! s %LITP buf)
    (obj-set! s %LITN regen)
    (obj-set! s %LITI 0)))

(def %literals!
  (fn (_ s end)
    (def b0 (%byte-in s end))
    (def type (int& b0 3))
    (def sf (int& (int>> b0 2) 3))
    (if (int< type 2) (%lit-plain! s end b0 type sf) (%lit-huffman! s end b0 type sf))))

; --- sequences ---------------------------------------------------------

; The table a code takes: mode 0 the predefined, built into pslot the
; first time, 1 one code repeated, 2 a table described here, 3 the one the
; block before used.
(def %table!
  (fn (_ s end mode tslot aslot maxal maxsym pslot pre)
    (if (int= mode 0)
      (do (if (null? (obj-ref s pslot)) (obj-set! s pslot (%predefined pre)) ())
          (obj-set! s tslot (obj-ref s pslot))
          (obj-set! s aslot (first (rest pre))))
      (if (int= mode 1)
        (do (def b (%byte-in s end))
            (if (int< maxsym b) (%fail "a sequence code past the last there is") ())
            (def t (str-make 4))
            (def tp (str->ptr t))
            (ptr-set! tp 0 b 1)
            (ptr-set! tp 1 0 1)
            (ptr-set! tp 2 0 2)
            (obj-set! s tslot t)
            (obj-set! s aslot 0))
        (if (int= mode 2)
          (do (def d (%fse-read s (obj-ref s %INCNT) end maxal maxsym))
              (obj-set! s tslot (first d))
              (obj-set! s aslot (first (rest d)))
              (obj-set! s %INCNT (int+ (obj-ref s %INCNT) (first (rest (rest d))))))
          (if (null? (obj-ref s tslot)) (%fail "a repeated sequence table with none before it") ()))))))

; The offset an offset value names, the repeat offsets updated: past 3 a
; new offset; 1-3 a repeat offset, shifted by one when the literal length
; is 0, the last of those the first repeat offset less one.
(def %offset!
  (fn (_ s ofv ll)
    (if (int< 3 ofv)
      (do (def off (int- ofv 3))
          (obj-set! s %REP3 (obj-ref s %REP2))
          (obj-set! s %REP2 (obj-ref s %REP1))
          (obj-set! s %REP1 off)
          off)
      (do (def idx (if (int= ll 0) ofv (int- ofv 1)))
          (if (int= idx 0) (obj-ref s %REP1)
            (if (int= idx 1)
              (do (def r (obj-ref s %REP2))
                  (obj-set! s %REP2 (obj-ref s %REP1))
                  (obj-set! s %REP1 r)
                  r)
              (do (def r (if (int= idx 2) (obj-ref s %REP3) (int- (obj-ref s %REP1) 1)))
                  (if (int= r 0) (%fail "a repeat offset of 0") ())
                  (obj-set! s %REP3 (obj-ref s %REP2))
                  (obj-set! s %REP2 (obj-ref s %REP1))
                  (obj-set! s %REP1 r)
                  r)))))))

; ll literals, then ml bytes from off back.
(def %exec!
  (fn (_ s ll ml off)
    (def li (obj-ref s %LITI))
    (if (int< (obj-ref s %LITN) (int+ li ll)) (%fail "a sequence takes more literals than its block has") ())
    (%room! s (int+ ll ml))
    (def p (obj-ref s %OUTP))
    (def cnt (obj-ref s %OUTCNT))
    (mem-copy (%at p cnt) (%at (obj-ref s %LITP) li) ll)
    (obj-set! s %LITI (int+ li ll))
    (def at (int+ cnt ll))
    (if (int< (int- at (obj-ref s %FSTART)) off) (%fail "a match offset before the start of the frame") ())
    (%copy-run! p at off ml)
    (obj-set! s %OUTCNT (int+ at ml))))

; The literals no sequence took.
(def %flush-literals!
  (fn (_ s)
    (def li (obj-ref s %LITI))
    (def n (int- (obj-ref s %LITN) li))
    (%room! s n)
    (mem-copy (%at (obj-ref s %OUTP) (obj-ref s %OUTCNT)) (%at (obj-ref s %LITP) li) n)
    (obj-set! s %OUTCNT (int+ (obj-ref s %OUTCNT) n))))

; Sequence k of nseq: the three codes from the states, the offset's extra
; bits read first, then the match length's, then the literal length's;
; then, but for the last, the states move on, literal length first.
(def %seqs!
  (fn (self s k nseq llp ofp mlp)
    (if (int< k nseq)
      (do (def ofc (%fse-sym ofp (obj-ref s %SOF)))
          (def llc (%fse-sym llp (obj-ref s %SLL)))
          (def mlc (%fse-sym mlp (obj-ref s %SML)))
          (if (int< %OFC-MAX ofc) (%fail "an offset code past 30") ())
          (def ofv (int+ (int<< 1 ofc) (%read s ofc)))
          (def ml (int+ (obj-ref %ml-base (int+ mlc 1)) (%read s (obj-ref %ml-bits (int+ mlc 1)))))
          (def ll (int+ (obj-ref %ll-base (int+ llc 1)) (%read s (obj-ref %ll-bits (int+ llc 1)))))
          (if (int< (int+ k 1) nseq)
            (do (obj-set! s %SLL (%fse-next llp (obj-ref s %SLL) s))
                (obj-set! s %SML (%fse-next mlp (obj-ref s %SML) s))
                (obj-set! s %SOF (%fse-next ofp (obj-ref s %SOF) s)))
            ())
          (%exec! s ll ml (%offset! s ofv ll))
          (%turn! s)
          (self s (int+ k 1) nseq llp ofp mlp))
      ())))

(def %sequences!
  (fn (_ s end)
    (def b0 (%byte-in s end))
    (def nseq
      (if (int< b0 128) b0
        (if (int< b0 255) (int+ (int<< (int- b0 128) 8) (%byte-in s end))
          (do (def b1 (%byte-in s end))
              (int+ (int+ b1 (int<< (%byte-in s end) 8)) 32512)))))
    (if (int= nseq 0)
      (if (int= (obj-ref s %INCNT) end) () (%fail "a block with bytes after its sequences"))
      (do (def modes (%byte-in s end))
          (if (int= (int& modes 3) 0) () (%fail "a sequences header with its reserved bits set"))
          (%table! s end (int>> modes 6) %LLT %LLA 9 35 %LLP %ll-pre)
          (%table! s end (int& (int>> modes 4) 3) %OFT %OFA 8 31 %OFP %of-pre)
          (%table! s end (int& (int>> modes 2) 3) %MLT %MLA 9 52 %MLP %ml-pre)
          (%bits-init! s (obj-ref s %INCNT) end)
          (obj-set! s %SLL (%read s (obj-ref s %LLA)))
          (obj-set! s %SOF (%read s (obj-ref s %OFA)))
          (obj-set! s %SML (%read s (obj-ref s %MLA)))
          (%seqs! s 0 nseq (str->ptr (obj-ref s %LLT)) (str->ptr (obj-ref s %OFT)) (str->ptr (obj-ref s %MLT)))
          (if (int= (obj-ref s %BITS) 0) () (%fail "a sequence bitstream not read to its end"))))
    (%flush-literals! s)))

; --- blocks ------------------------------------------------------------

(def %compressed-block!
  (fn (_ s size)
    (%need s size)
    (def end (int+ (obj-ref s %INCNT) size))
    (def from (obj-ref s %OUTCNT))
    (%literals! s end)
    (%sequences! s end)
    (if (int< (obj-ref s %BLKMAX) (int- (obj-ref s %OUTCNT) from)) (%fail "a block's content larger than its frame allows") ())
    (obj-set! s %INCNT end)))

(def %blocks!
  (fn (self s)
    (%need s 3)
    (def h0 (%byte s))
    (def h1 (%byte s))
    (def h2 (%byte s))
    (def type (int& (int>> h0 1) 3))
    (def size (int| (int>> h0 3) (int| (int<< h1 5) (int<< h2 13))))
    (if (int< (obj-ref s %BLKMAX) size) (%fail "a block larger than its frame allows") ())
    (if (int= type 0)
      (do (%need s size)
          (%room! s size)
          (mem-copy (%at (obj-ref s %OUTP) (obj-ref s %OUTCNT)) (%at (obj-ref s %IN) (obj-ref s %INCNT)) size)
          (obj-set! s %INCNT (int+ (obj-ref s %INCNT) size))
          (obj-set! s %OUTCNT (int+ (obj-ref s %OUTCNT) size)))
      (if (int= type 1)
        (do (def b (%byte s))
            (%room! s size)
            (mem-set (%at (obj-ref s %OUTP) (obj-ref s %OUTCNT)) b size)
            (obj-set! s %OUTCNT (int+ (obj-ref s %OUTCNT) size)))
        (if (int= type 2)
          (%compressed-block! s size)
          (%fail "a block of the reserved type"))))
    (%turn! s)
    (if (int= (int& h0 1) 0) (self s) ())))

; --- XXH64 -------------------------------------------------------------
;
; The content checksum is the low 32 bits of the content's XXH64, seed 0.
; Its arithmetic is 64-bit, modulo 2^64, which no word of either width
; holds unsigned, so each 64-bit value is four 16-bit limbs, the least
; significant first, in a register of a vector: register r is slots
; 4r+1 to 4r+4.  A product takes the multiplier a byte at a time, so no
; partial product passes 2^26, inside a 4-byte word.

(def %XV1 0)
(def %XV2 1)
(def %XV3 2)
(def %XV4 3)
(def %XH 4)
(def %XK 5)
(def %XP1 6)
(def %XP2 7)
(def %XP3 8)
(def %XP4 9)
(def %XP5 10)
(def %XT 11)
(def %XREGS 12)

(def %xget (fn (_ x r k) (obj-ref x (int+ (int<< r 2) (int+ k 1)))))

(def %xld!
  (fn (_ x r l0 l1 l2 l3)
    (def b (int<< r 2))
    (obj-set! x (int+ b 1) l0)
    (obj-set! x (int+ b 2) l1)
    (obj-set! x (int+ b 3) l2)
    (obj-set! x (int+ b 4) l3)))

(def %xcopy!
  (fn (_ x d a)
    (%xld! x d (%xget x a 0) (%xget x a 1) (%xget x a 2) (%xget x a 3))))

(def %xadd!
  (fn (_ x d a b)
    (def s0 (int+ (%xget x a 0) (%xget x b 0)))
    (def s1 (int+ (int+ (%xget x a 1) (%xget x b 1)) (int>> s0 16)))
    (def s2 (int+ (int+ (%xget x a 2) (%xget x b 2)) (int>> s1 16)))
    (def s3 (int+ (int+ (%xget x a 3) (%xget x b 3)) (int>> s2 16)))
    (%xld! x d (int& s0 65535) (int& s1 65535) (int& s2 65535) (int& s3 65535))))

(def %xxor!
  (fn (_ x d a b)
    (%xld! x d (int^ (%xget x a 0) (%xget x b 0)) (int^ (%xget x a 1) (%xget x b 1))
               (int^ (%xget x a 2) (%xget x b 2)) (int^ (%xget x a 3) (%xget x b 3)))))

; a times b, modulo 2^64: a's limbs against b's bytes, summed by byte
; position, then the carries.
(def %xmul!
  (fn (_ x d a b)
    (def a0 (%xget x a 0))
    (def a1 (%xget x a 1))
    (def a2 (%xget x a 2))
    (def a3 (%xget x a 3))
    (def l0 (%xget x b 0))
    (def l1 (%xget x b 1))
    (def l2 (%xget x b 2))
    (def l3 (%xget x b 3))
    (def b0 (int& l0 255))
    (def b1 (int>> l0 8))
    (def b2 (int& l1 255))
    (def b3 (int>> l1 8))
    (def b4 (int& l2 255))
    (def b5 (int>> l2 8))
    (def b6 (int& l3 255))
    (def b7 (int>> l3 8))
    (def t0 (int* a0 b0))
    (def t1 (int+ (int>> t0 8) (int* a0 b1)))
    (def t2 (int+ (int>> t1 8) (int+ (int* a0 b2) (int* a1 b0))))
    (def t3 (int+ (int>> t2 8) (int+ (int* a0 b3) (int* a1 b1))))
    (def t4 (int+ (int>> t3 8) (int+ (int* a0 b4) (int+ (int* a1 b2) (int* a2 b0)))))
    (def t5 (int+ (int>> t4 8) (int+ (int* a0 b5) (int+ (int* a1 b3) (int* a2 b1)))))
    (def t6 (int+ (int>> t5 8) (int+ (int+ (int* a0 b6) (int* a1 b4)) (int+ (int* a2 b2) (int* a3 b0)))))
    (def t7 (int+ (int>> t6 8) (int+ (int+ (int* a0 b7) (int* a1 b5)) (int+ (int* a2 b3) (int* a3 b1)))))
    (%xld! x d
      (int| (int& t0 255) (int<< (int& t1 255) 8))
      (int| (int& t2 255) (int<< (int& t3 255) 8))
      (int| (int& t4 255) (int<< (int& t5 255) 8))
      (int| (int& t6 255) (int<< (int& t7 255) 8)))))

(def %xlimb (fn (_ x a i) (%xget x a (int& i 3))))

; a rotated left n bits.
(def %xrotl!
  (fn (_ x d a n)
    (def q (int>> n 4))
    (def r (int& n 15))
    (def u (int- 16 r))
    (def r0 (int& (int| (int<< (%xlimb x a (int- 0 q)) r) (int>> (%xlimb x a (int- -1 q)) u)) 65535))
    (def r1 (int& (int| (int<< (%xlimb x a (int- 1 q)) r) (int>> (%xlimb x a (int- 0 q)) u)) 65535))
    (def r2 (int& (int| (int<< (%xlimb x a (int- 2 q)) r) (int>> (%xlimb x a (int- 1 q)) u)) 65535))
    (def r3 (int& (int| (int<< (%xlimb x a (int- 3 q)) r) (int>> (%xlimb x a (int- 2 q)) u)) 65535))
    (%xld! x d r0 r1 r2 r3)))

(def %xhigh (fn (_ x a i) (if (int< 3 i) 0 (%xget x a i))))

; a shifted right n bits.
(def %xshr!
  (fn (_ x d a n)
    (def q (int>> n 4))
    (def r (int& n 15))
    (def u (int- 16 r))
    (def r0 (int& (int| (int>> (%xhigh x a q) r) (int<< (%xhigh x a (int+ q 1)) u)) 65535))
    (def r1 (int& (int| (int>> (%xhigh x a (int+ q 1)) r) (int<< (%xhigh x a (int+ q 2)) u)) 65535))
    (def r2 (int& (int| (int>> (%xhigh x a (int+ q 2)) r) (int<< (%xhigh x a (int+ q 3)) u)) 65535))
    (def r3 (int& (int| (int>> (%xhigh x a (int+ q 3)) r) (int<< (%xhigh x a (int+ q 4)) u)) 65535))
    (%xld! x d r0 r1 r2 r3)))

; The 8 bytes at p+i into register r.
(def %xlane!
  (fn (_ x r p i)
    (%xld! x r (%u16 p i) (%u16 p (int+ i 2)) (%u16 p (int+ i 4)) (%u16 p (int+ i 6)))))

; acc = rotl(acc + lane * P2, 31) * P1
(def %xround!
  (fn (_ x acc lane)
    (%xmul! x %XT lane %XP2)
    (%xadd! x acc acc %XT)
    (%xrotl! x acc acc 31)
    (%xmul! x acc acc %XP1)))

; h = (h ^ round(0, v)) * P1 + P4
(def %xmerge!
  (fn (_ x v)
    (%xld! x %XK 0 0 0 0)
    (%xround! x %XK v)
    (%xxor! x %XH %XH %XK)
    (%xmul! x %XH %XH %XP1)
    (%xadd! x %XH %XH %XP4)))

(def %xstripes
  (fn (self x s p i n)
    (if (int< n (int+ i 32)) i
      (do (%xlane! x %XK p i)
          (%xround! x %XV1 %XK)
          (%xlane! x %XK p (int+ i 8))
          (%xround! x %XV2 %XK)
          (%xlane! x %XK p (int+ i 16))
          (%xround! x %XV3 %XK)
          (%xlane! x %XK p (int+ i 24))
          (%xround! x %XV4 %XK)
          (%turn! s)
          (self x s p (int+ i 32) n)))))

(def %xtail8
  (fn (self x p i n)
    (if (int< n (int+ i 8)) i
      (do (def lane (int+ %XREGS 0))
          (%xlane! x lane p i)
          (%xld! x %XK 0 0 0 0)
          (%xround! x %XK lane)
          (%xxor! x %XH %XH %XK)
          (%xrotl! x %XH %XH 27)
          (%xmul! x %XH %XH %XP1)
          (%xadd! x %XH %XH %XP4)
          (self x p (int+ i 8) n)))))

(def %xtail1
  (fn (self x p i n)
    (if (int< i n)
      (do (%xld! x %XK (int& (ptr-ref p i 1) 255) 0 0 0)
          (%xmul! x %XK %XK %XP5)
          (%xxor! x %XH %XH %XK)
          (%xrotl! x %XH %XH 11)
          (%xmul! x %XH %XH %XP1)
          (self x p (int+ i 1) n))
      ())))

; XXH64 of the n bytes at p, seed 0: a register vector, the hash in %XH.
(def %xxh64
  (fn (_ s p n)
    (def x (Vector make (int<< (int+ %XREGS 1) 2) 0))
    (%xld! x %XP1 51847 34283 31153 40503)
    (%xld! x %XP2 60239 10196 44605 49842)
    (%xld! x %XP3 31225 40503 26545 5718)
    (%xld! x %XP4 44643 49842 51831 34283)
    (%xld! x %XP5 26565 5718 60207 10196)
    (def i
      (if (int< n 32)
        (do (%xcopy! x %XH %XP5) 0)
        (do (%xadd! x %XV1 %XP1 %XP2)
            (%xcopy! x %XV2 %XP2)
            (%xld! x %XV3 0 0 0 0)
            (%xld! x %XV4 13689 31252 34382 25032)
            (def at (%xstripes x s p 0 n))
            (%xrotl! x %XH %XV1 1)
            (%xrotl! x %XK %XV2 7)
            (%xadd! x %XH %XH %XK)
            (%xrotl! x %XK %XV3 12)
            (%xadd! x %XH %XH %XK)
            (%xrotl! x %XK %XV4 18)
            (%xadd! x %XH %XH %XK)
            (%xmerge! x %XV1)
            (%xmerge! x %XV2)
            (%xmerge! x %XV3)
            (%xmerge! x %XV4)
            at)))
    (%xld! x %XK (int& n 65535) (int& (int>> n 16) 65535) 0 0)
    (%xadd! x %XH %XH %XK)
    (def j (%xtail8 x p i n))
    (def k
      (if (int< n (int+ j 4)) j
        (do (%xld! x %XK (%u16 p j) (%u16 p (int+ j 2)) 0 0)
            (%xmul! x %XK %XK %XP1)
            (%xxor! x %XH %XH %XK)
            (%xrotl! x %XH %XH 23)
            (%xmul! x %XH %XH %XP2)
            (%xadd! x %XH %XH %XP3)
            (int+ j 4))))
    (%xtail1 x p k n)
    (%xshr! x %XK %XH 33)
    (%xxor! x %XH %XH %XK)
    (%xmul! x %XH %XH %XP2)
    (%xshr! x %XK %XH 29)
    (%xxor! x %XH %XH %XK)
    (%xmul! x %XH %XH %XP3)
    (%xshr! x %XK %XH 32)
    (%xxor! x %XH %XH %XK)
    x))

(def %checksum!
  (fn (_ s from n)
    (%need s 4)
    (def c0 (%byte s))
    (def c1 (%byte s))
    (def c2 (%byte s))
    (def c3 (%byte s))
    (def x (%xxh64 s (%at (obj-ref s %OUTP) from) n))
    (if (if (int= (%xget x %XH 0) (int| c0 (int<< c1 8))) (int= (%xget x %XH 1) (int| c2 (int<< c3 8))) #f)
      ()
      (%fail "the frame's content checksum does not match"))))

; --- frames ------------------------------------------------------------

; The largest block a window allows: the window itself under 128K.  The
; exponent is the window's log less 10; past 2^31 is refused.
(def %window
  (fn (_ b)
    (def e (int>> b 3))
    (if (int< 21 e) (%fail "a window of more than 2GB") ())
    (if (int< 6 e) %BLOCK-MAX
      (do (def base (int<< 1 (int+ e 10)))
          (int+ base (int* (int>> base 3) (int& b 7)))))))

; The declared content size, -1 when there is none; refused from 2GB up,
; which a 4-byte word reads as negative, or when the frame's remaining bytes could not make that much,
; each block of at least 3 bytes making at most 128K.
(def %content-size
  (fn (_ s flag single)
    (def v
      (if (int= flag 0) (if (int= single 0) -1 (%le s 0 1 0))
        (if (int= flag 1) (int+ (%le s 0 2 0) 256)
          (do (def lo (%le s 0 4 0))
              (def hi (if (int= flag 2) 0 (%le s 0 4 0)))
              (if (if (int= hi 0) (if (int< lo 0) #f #t) #f) lo -2)))))
    (if (int< v -1) (%fail "a content size too large to decode") ())
    (if (int< 0 v)
      (if (int< (int+ (int/ (int- (obj-ref s %INLEN) (obj-ref s %INCNT)) 3) 1) (int>> v 17))
        (%fail "a content size larger than the frame's blocks can hold")
        ())
      ())
    v))

(def %frame!
  (fn (_ s)
    (def fhd (%byte s))
    (if (int= (int& fhd 8) 0) () (%fail "a frame header with its reserved bit set"))
    (def single (int& fhd 32))
    (def blkmax (if (int= single 0) (%window (%byte s)) %BLOCK-MAX))
    (def didf (int& fhd 3))
    (def did (%le s 0 (if (int= didf 3) 4 didf) 0))
    (if (int= did 0) () (%fail "a frame that needs a dictionary, which this decoder does not take"))
    (def fcs (%content-size s (int>> fhd 6) single))
    (if (int< fcs 0) () (%room! s fcs))
    (def from (obj-ref s %OUTCNT))
    (obj-set! s %FSTART from)
    (obj-set! s %BLKMAX blkmax)
    (obj-set! s %REP1 1)
    (obj-set! s %REP2 4)
    (obj-set! s %REP3 8)
    (obj-set! s %HBITS 0)
    (obj-set! s %LLT ())
    (obj-set! s %OFT ())
    (obj-set! s %MLT ())
    (%blocks! s)
    (def n (int- (obj-ref s %OUTCNT) from))
    (if (if (int< fcs 0) #f (if (int= n fcs) #f #t)) (%fail "a frame's content is not the size its header declares") ())
    (if (int= (int& fhd 4) 0) () (%checksum! s from n))))

; A skippable frame: its 4-byte size, then that many bytes passed over.
(def %skip!
  (fn (_ s)
    (def n (%le s 0 4 0))
    (if (if (int< n 0) #t (int< (int- (obj-ref s %INLEN) (obj-ref s %INCNT)) n))
      (%fail "the input ends inside a skippable frame")
      ())
    (obj-set! s %INCNT (int+ (obj-ref s %INCNT) n))))

; Frames to the end of the input, each a Zstandard or a skippable one.
(def %frames!
  (fn (self s)
    (%need s 4)
    (def b0 (%byte s))
    (def b1 (%byte s))
    (def b2 (%byte s))
    (def b3 (%byte s))
    (if (if (int= b0 40) (if (int= b1 181) (if (int= b2 47) (int= b3 253) #f) #f) #f)
      (%frame! s)
      (if (if (int= (int& b0 240) 80) (if (int= b1 42) (if (int= b2 77) (int= b3 24) #f) #f) #f)
        (%skip! s)
        (%fail "not a Zstandard frame: its magic number is wrong")))
    (if (int< (obj-ref s %INCNT) (obj-ref s %INLEN)) (self s) ())))

(def %decode
  (fn (_ in start inlen)
    (def s (Vector make %SLOTS 0))
    (obj-set! s %IN (%at (str->ptr in) start))
    (obj-set! s %INLEN inlen)
    (def out (str-make %START-ROOM))
    (obj-set! s %OUT out)
    (obj-set! s %OUTP (str->ptr out))
    (obj-set! s %OUTCAP %START-ROOM)
    (obj-set! s %LITBUF ())
    (obj-set! s %HSYM ())
    (obj-set! s %HNB ())
    (obj-set! s %WTS ())
    (obj-set! s %LLP ())
    (obj-set! s %OFP ())
    (obj-set! s %MLP ())
    (%frames! s)
    (list (obj-ref s %OUT) (obj-ref s %OUTCNT) (obj-ref s %INCNT))))

; START and LENGTH from an optional span, defaulting to the whole string.
(def %span
  (fn (_ s span)
    (match
      ((null? span) (list 0 (str-byte-len s)))
      ((null? (rest span)) (list (first span) (int- (str-byte-len s) (first span))))
      (#t (list (first span) (first (rest span)))))))

(def-class Zstd ()
  (doc "Zstandard decompression in pure x-lang (RFC 8878): frames as the zstd tool, DuckDB and Parquet write them, one after another, skippable frames passed over. decode answers (OUT N USED), as Snappy decode does: OUT a byte region holding N bytes, USED how many input bytes the frames took."
    (example "(let ((d (Zstd decode \"\\x28\\xb5\\x2f\\xfd\\x20\\x05\\x29\\x00\\x00hello\" 0 14))) (Str8 sub 0 (first (rest d)) (first d)))" "\"hello\""))
  (static
    (method decode (self (param s STRING "Bytes holding Zstandard frames")
                         . (param span INTEGER "START, then LENGTH: where the frames start in s and how many bytes of s they are; default all of s"))
      (doc "Decompress Zstandard frames to the end of the span: raw, one-byte and compressed blocks; raw, one-byte and Huffman literals; predefined, one-code, described and repeated sequence tables. A frame's content size and content checksum are checked when it has them. Raises a label 'value naming what is wrong with a malformed frame, and with one that needs a dictionary, which this decoder does not take. Give LENGTH for binary input: s's own length is measured to its first NUL."
        (returns LIST "(OUT N USED): the output region, its byte count, and the input bytes the frames used")
        (example "(let ((d (Zstd decode \"\\x28\\xb5\\x2f\\xfd\\x20\\x64\\x45\\x00\\x00\\x10\\x61\\x61\\x01\\x00\\x3f\\x01\\x2c\" 0 17))) (list (first (rest d)) (first (rest (rest d))) (Str8 sub 95 5 (first d))))" "(100 17 \"aaaaa\")"))
      (def sp (%span s span))
      (%decode s (first sp) (first (rest sp))))))

(doc (provide x/codec/zstd Zstd)
  (example "(first (rest (Zstd decode \"\\x28\\xb5\\x2f\\xfd\\x20\\x05\\x29\\x00\\x00hello\" 0 14)))" "5")
  "Zstandard decompression (RFC 8878) in pure x-lang: (Zstd decode s) answers (OUT N USED).")
