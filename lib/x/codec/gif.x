; gif.x -- Gif: GIF images (GIF87a, GIF89a) decoded to RGBA, and written
; from colour indexes, in pure x-lang.
;
; A GIF is a header, the logical screen (its width, height and an optional
; global colour table), then blocks: extensions led by 0x21, images led by
; 0x2C, and the trailer 0x3B.  An image is a rectangle of the screen with
; an optional colour table of its own and its pixels as colour indexes,
; LZW-compressed and carried in sub-blocks of up to 255 bytes.  A graphic
; control extension before an image names one index of it transparent.
;
; Out comes the first image as the screen shows it, RGBA at 8 bits a
; sample: its indexes looked up in its colour table (the local one, else
; the global one), placed at its offset, interlaced rows put back in
; order.  The screen outside the image, and a transparent index, are
; alpha 0, as a browser shows them: the background colour index is not
; drawn.  An animation's later frames are passed over.  A malformed image
; raises a label 'value naming what was wrong.
;
; In go colour indexes and colour tables, and a file is written a piece
; at a time: the header, with the screen, a global table and a loop
; count; a frame, a rectangle of indexes with its place, its delay, a
; table of its own and a transparent index; and the trailer.  Each frame
; is left on the screen for the next, so an animation's frame holds only
; what changed.  Nothing here chooses colours: the caller's indexes are
; the picture.
(module x/codec/gif)

(import x/codec/bytes)
(import x/sys/gc)
(import x/tool/compiled)
(import x/tool/word-form word-form-pure)
(import x/core/doors int& int* int+ int- int->ptr int/ int< int<< int= int>> int| obj-same? ptr->int ptr-ref ptr-set! str->ptr str-byte-len str-make)

(def %fail (fn (_ what) (Err raise (lit value) (Str8 append "Gif: " what) ())))

(def %at (fn (_ p off) (int->ptr (int+ (ptr->int p) off))))
(def %u8 (fn (_ p i) (int& (ptr-ref p i 1) 255)))
(def %u16 (fn (_ p i) (int| (%u8 p i) (int<< (%u8 p (int+ i 1)) 8))))
; Table entries are 16 bits, kept in the machine's order.
(def %ref16 (fn (_ t i) (int& (ptr-ref t (int<< i 1) 2) 65535)))
(def %set16! (fn (_ t i v) (ptr-set! t (int<< i 1) v 2)))


(def %span
  (fn (_ s span)
    (match
      ((null? span) (list 0 (str-byte-len s)))
      ((null? (rest span)) (list (first span) (int- (str-byte-len s) (first span))))
      (#t (list (first span) (first (rest span)))))))

; N more bytes at I, before END, or the file is short.
(def %need (fn (_ i n end) (when (int< end (int+ i n)) (%fail "the file ends early"))))

(def %signed?
  (fn (_ p len)
    (match ((int< len 13) #f)
           ((not (int= (%u8 p 0) 71)) #f)
           ((not (int= (%u8 p 1) 73)) #f)
           ((not (int= (%u8 p 2) 70)) #f)
           ((not (int= (%u8 p 3) 56)) #f)
           ((not (match ((int= (%u8 p 4) 55) #t) ((int= (%u8 p 4) 57) #t) (#t #f))) #f)
           (#t (int= (%u8 p 5) 97)))))

; --- Blocks ---------------------------------------------------------------

; The offset after the sub-blocks starting at I: each a length byte and
; that many bytes, ended by a length of 0.
(def %skip
  (fn (self p i end)
    (%need i 1 end)
    ((fn (_ n) (if (int= n 0) (int+ i 1) (do (%need (int+ i 1) n end) (self p (int+ i (int+ n 1)) end))))
     (%u8 p i))))

; The sub-blocks starting at I joined into one buffer: (BUF LENGTH).
(def %gather
  (fn (_ p i end)
    (def total
      ((fn (self i acc)
         ((fn (_ n) (if (int= n 0) acc (self (int+ i (int+ n 1)) (int+ acc n)))) (%u8 p i)))
       i 0))
    (def buf (first (Bytes zeros (int+ total 3))))
    (def b (str->ptr buf))
    ((fn (self i o)
       ((fn (_ n)
          (unless (int= n 0)
            (do ((fn (copy k) (when (int< k n) (do (ptr-set! b (int+ o k) (%u8 p (int+ (int+ i 1) k)) 1) (copy (int+ k 1))))) 0)
                (self (int+ i (int+ n 1)) (int+ o n)))))
        (%u8 p i)))
     i 0)
    (list buf total)))

; --- LZW ------------------------------------------------------------------

; The code of WIDTH bits at bit POS of B, LSB first, bytes past the data 0.
(def %code
  (fn (_ b pos width)
    (def i (int>> pos 3))
    (int& (int>> (int| (%u8 b i) (int| (int<< (%u8 b (int+ i 1)) 8) (int<< (%u8 b (int+ i 2)) 16))) (int& pos 7))
          (int- (int<< 1 width) 1))))

; The data's codes decoded into the indexes O, N of them, the code size
; starting at MIN + 1 bits.  A short stream leaves the rest index 0.
(def %lzw
  (fn (_ b bits min o n)
    (def clear (int<< 1 min))
    (def eoi (int+ clear 1))
    (def prefix (str->ptr (str-make 8192)))
    (def suffix (str->ptr (str-make 4096)))
    (def head (str->ptr (str-make 4096)))
    (def stack (str->ptr (str-make 4097)))
    ((fn (init k) (when (int< k clear) (do (ptr-set! suffix k k 1) (ptr-set! head k k 1) (init (int+ k 1))))) 0)
    ; The string of code C written at OP, as much of it as fits: answers
    ; the offset after it.
    (def emit
      (fn (_ c op)
        (def depth
          ((fn (self c d)
             (if (int< c clear) (do (ptr-set! stack d c 1) (int+ d 1))
               (do (ptr-set! stack d (%u8 suffix c) 1) (self (%ref16 prefix c) (int+ d 1)))))
           c 0))
        ((fn (self d op)
           (if (int= d 0) op
             (do (when (int< op n) (ptr-set! o op (%u8 stack (int- d 1)) 1))
                 (self (int- d 1) (int+ op 1)))))
         depth op)))
    ((fn (self pos width next old op)
       (when (match ((int< op n) (int< (int+ pos width) (int+ bits 1))) (#t #f))
         ((fn (_ c)
            (match
              ((int= c clear) (self (int+ pos width) (int+ min 1) (int+ clear 2) -1 op))
              ((int= c eoi) ())
              ((int< old 0)
                (do (unless (int< c clear) (%fail "the image data starts with a code it has not defined"))
                    (self (int+ pos width) width next c (emit c op))))
              ((int< next c) (%fail "the image data holds a code it has not defined"))
              (#t (do
                (def k (%u8 head (if (int= c next) old c)))
                (when (int< next 4096)
                  (do (%set16! prefix next old)
                      (ptr-set! suffix next k 1)
                      (ptr-set! head next (%u8 head old) 1)))
                (def next2 (if (int< next 4096) (int+ next 1) next))
                (def width2 (match ((int< width 12) (if (int= next2 (int<< 1 width)) (int+ width 1) width)) (#t width)))
                (self (int+ pos width) width2 next2 c (emit c op))))))
          (%code b pos width))))
     0 (int+ min 1) (int+ clear 2) -1 0)))

; --- Pixels ---------------------------------------------------------------

; The row of the image that its J-th row of data is, H rows, interlaced or
; not: interlaced data is rows 0, 8, 16 ..., then 4, 12 ..., 2, 6 ..., 1, 3 ...
(def %row
  (fn (_ j h interlaced)
    (if (not interlaced) j
      (do
        (def c0 (int>> (int+ h 7) 3))
        (def c1 (int>> (int+ h 3) 3))
        (def c2 (int>> (int+ h 1) 2))
        (match ((int< j c0) (int<< j 3))
               ((int< j (int+ c0 c1)) (int+ 4 (int<< (int- j c0) 3)))
               ((int< j (int+ (int+ c0 c1) c2)) (int+ 2 (int<< (int- j (int+ c0 c1)) 2)))
               (#t (int+ 1 (int<< (int- j (int+ (int+ c0 c1) c2)) 1))))))))

; The indexes IX of an image FW x FH at LEFT, TOP drawn into OUT, the
; screen W x H, through the colour table at PAL of COUNT entries; the
; index TRANS, and any past the table, left as they are.
(def %draw
  (fn (_ ix fw fh left top interlaced out w h pal count trans)
    (def put!
      (fn (_ v d)
        (do (ptr-set! out d (%u8 pal (int* v 3)) 1)
            (ptr-set! out (int+ d 1) (%u8 pal (int+ (int* v 3) 1)) 1)
            (ptr-set! out (int+ d 2) (%u8 pal (int+ (int* v 3) 2)) 1)
            (ptr-set! out (int+ d 3) 255 1))))
    ((fn (rows j)
       (when (int< j fh)
         (do
           ((fn (_ y)
              (when (int< y h)
                ((fn (cols x)
                   (when (int< x fw)
                     (do
                       ((fn (_ X v)
                          (when (match ((int< X w) (match ((int< v count) (not (int= v trans))) (#t #f))) (#t #f))
                            (put! v (int<< (int+ (int* y w) X) 2))))
                        (int+ left x) (%u8 ix (int+ (int* j fw) x)))
                       (cols (int+ x 1)))))
                 0)))
            (int+ top (%row j fh interlaced)))
           (rows (int+ j 1)))))
     0)))

; The colour table a packed byte P names at I: (OFFSET COUNT), or nil.
(def %table (fn (_ p i) (if (int= (int& p 128) 0) () (list i (int<< 1 (int+ (int& p 7) 1))))))

(def %decode
  (fn (_ s start len)
    (def p (%at (str->ptr s) start))
    (unless (%signed? p len) (%fail "not a GIF: the signature does not match"))
    (def w (%u16 p 6))
    (def h (%u16 p 8))
    (def global (%table (%u8 p 10) 13))
    (def after (if (null? global) 13 (int+ 13 (int* 3 (List ref 1 global)))))
    (%need after 0 len)
    (def out (first (Bytes zeros (int* (int* w h) 4))))
    ((fn (self i trans)
       (%need i 1 len)
       ((fn (_ kind)
          (match
            ((int= kind 33)
              (do (%need i 2 len)
                  (if (match ((int= (%u8 p (int+ i 1)) 249) (do (%need i 7 len) (int< 3 (%u8 p (int+ i 2))))) (#t #f))
                    (self (%skip p (int+ i 2) len)
                          (if (int= (int& (%u8 p (int+ i 3)) 1) 0) -1 (%u8 p (int+ i 6))))
                    (self (%skip p (int+ i 2) len) trans))))
            ((int= kind 44)
              (do
                (%need i 11 len)
                (def left (%u16 p (int+ i 1)))
                (def top (%u16 p (int+ i 3)))
                (def fw (%u16 p (int+ i 5)))
                (def fh (%u16 p (int+ i 7)))
                (def packed (%u8 p (int+ i 9)))
                (def local (%table packed (int+ i 10)))
                (def at (if (null? local) (int+ i 10) (int+ (int+ i 10) (int* 3 (List ref 1 local)))))
                (%need at 2 len)
                (def table (if (null? local) global local))
                (when (null? table) (%fail "an image with no colour table"))
                (def min (%u8 p at))
                (when (match ((int< min 2) #t) ((int< 8 min) #t) (#t #f)) (%fail "an LZW code size outside 2 to 8"))
                (%skip p (int+ at 1) len)
                (def data (%gather p (int+ at 1) len))
                (def ix (str->ptr (first (Bytes zeros (int+ (int* fw fh) 1)))))
                (%lzw (str->ptr (first data)) (int<< (List ref 1 data) 3) min ix (int* fw fh))
                (%draw ix fw fh left top (not (int= (int& packed 64) 0)) (str->ptr out) w h
                       (%at p (first table)) (List ref 1 table) trans)))
            ((int= kind 59) (%fail "no image before the trailer"))
            (#t (%fail "a block that is neither an extension nor an image"))))
        (%u8 p i)))
     after -1)
    (list w h out)))

; --- Writing --------------------------------------------------------------

(def %put16! (fn (_ w n) (Bytes put-u8 w (int& n 255)) (Bytes put-u8 w (int& (int>> n 8) 255))))

; V when it is a whole number from LOW to HIGH, else the failure WHAT.
(def %within
  (fn (_ v low high what)
    (if (match ((not (Num int? v)) #f) ((int< v low) #f) (#t (not (int< high v)))) v (%fail what))))

; How many bits number COUNT things: 1 for 2 of them, 8 for 256.
(def %depth (fn (_ count) ((fn (self d) (if (int< (int<< 1 d) count) (self (int+ d 1)) d)) 1)))

; TABLE, a list of (R G B), written as 2^DEPTH colours: its own, then
; black.
(def %put-table!
  (fn (_ w table depth)
    (def n (int* 3 (int<< 1 depth)))
    (def buf (first (Bytes zeros n)))
    (def p (str->ptr buf))
    (List fold
      (fn (_ i c)
        (ptr-set! p i (int& (first c) 255) 1)
        (ptr-set! p (int+ i 1) (int& (List ref 1 c) 255) 1)
        (ptr-set! p (int+ i 2) (int& (List ref 2 c) 255) 1)
        (int+ i 3))
      0 table)
    (Bytes put w (list buf 0 n))))

; TABLE's depth, or the failure when it is not 1 to 256 colours.
(def %table-depth
  (fn (_ table)
    (def count (List length table))
    (when (match ((int< count 1) #t) (#t (int< 256 count))) (%fail "a colour table of 1 to 256 colours"))
    (%depth count)))

; --- The loops over an image's indexes, as kernels -------------------------
;
; Each is one integer form (x/tool/word-form), run pure, or compiled
; once it agrees: compiled, a turn of it makes no object.
;
; The first is the largest of the indexes at address IX from I to N, or
; M when that is larger.
(def %largest-form
  (lit (fn (self ix i n m)
    (if (= i n) m
      (self ix (+ i 1) n (if (< m (%mem-byte-ref-at ix i)) (%mem-byte-ref-at ix i) m))))))

(def %largest-pure (word-form-pure %largest-form))
(def %k-largest %largest-pure)

; The second packs them.
; The strings seen are kept in a table of 8192 places found by hashing, a
; string its code before with its last index after: KEYS holds that pair
; plus one, 0 for an empty place, VALS its code, each a table of machine
; words.
;
; Addresses: S the state, five words; IX the indexes; OUT the packed
; bytes, zero where nothing is written yet; KP and VP the two tables.
; The indexes from I to STOP are read, at least one.  PREFIX is the code
; of the string so far, POS the bit the next code goes at, WIDTH its
; bits, NEXT the code the next string takes, and H the place being
; looked at: the caller gives the first, (PREFIX + 32 K) mod 8192 for
; the index K at I.  It answers 0 at STOP, and 1 after an index that
; found every code used: the clear code is written, and the caller
; empties KEYS.  Either way I, PREFIX, POS, WIDTH and NEXT are left in S.

(def %K (lit (%mem-byte-ref-at ix i)))
(def %KEY (list (lit +) (list (lit +) (lit (<< prefix 8)) %K) 1))

; CODE put at bit POS, low bit first.  The byte POS is in holds only
; bits below it, and CODE shifted there has none, so their sum is both;
; the two bytes after are written as they are.
(def %emit
  (fn (_ code pos)
    (def at (list (lit >>) pos 3))
    (def v (list (lit <<) code (list (lit &) pos 7)))
    (list (lit do)
      (list (lit %mem-byte-set-at!) (lit out) at (list (lit +) (list (lit %mem-byte-ref-at) (lit out) at) v))
      (list (lit %mem-byte-set-at!) (lit out) (list (lit +) at 1) (list (lit >>) v 8))
      (list (lit %mem-byte-set-at!) (lit out) (list (lit +) at 2) (list (lit >>) v 16)))))

(def %save
  (fn (_ i prefix pos width next)
    (list (lit do)
      (list (lit %mem-set-at!) (lit s) 0 i) (list (lit %mem-set-at!) (lit s) 1 prefix)
      (list (lit %mem-set-at!) (lit s) 2 pos) (list (lit %mem-set-at!) (lit s) 3 width)
      (list (lit %mem-set-at!) (lit s) 4 next))))

(def %again
  (fn (_ i prefix pos width next h)
    (list (lit self) (lit s) (lit ix) (lit out) (lit kp) (lit vp) (lit stop) (lit min) i prefix pos width next h)))

; The index after I, with the string so far PREFIX: the state left at
; STOP, else the loop again at that index's first place.
(def %onward
  (fn (_ prefix pos width next)
    (list (lit if) (lit (= (+ i 1) stop))
      (list (lit do) (%save (lit (+ i 1)) prefix pos width next) 0)
      (%again (lit (+ i 1)) prefix pos width next
        (list (lit &) (list (lit +) prefix (lit (<< (%mem-byte-ref-at ix (+ i 1)) 5))) 8191)))))

(def %pack-form
  (list (lit fn) (lit (self s ix out kp vp stop min i prefix pos width next h))
    (list (lit if) (list (lit =) (lit (%mem-ref-at kp h)) %KEY)
      (%onward (lit (%mem-ref-at vp h)) (lit pos) (lit width) (lit next))
      (list (lit if) (lit (= (%mem-ref-at kp h) 0))
        (list (lit if) (lit (< next 4096))
          (list (lit do)
            (list (lit %mem-set-at!) (lit kp) (lit h) %KEY)
            (lit (%mem-set-at! vp h next))
            (%emit (lit prefix) (lit pos))
            (%onward %K (lit (+ pos width)) (lit (if (= next (<< 1 width)) (+ width 1) width)) (lit (+ next 1))))
          (list (lit do)
            (%emit (lit prefix) (lit pos))
            (%emit (lit (<< 1 min)) (lit (+ pos width)))
            (%save (lit (+ i 1)) %K (lit (+ (+ pos width) width)) (lit (+ min 1)) (lit (+ (<< 1 min) 2)))
            1))
        (%again (lit i) (lit prefix) (lit pos) (lit width) (lit next) (lit (& (+ h 1) 8191)))))))

(def %pack-pure (word-form-pure %pack-form))
(def %k-pack %pack-pure)

; How many indexes one call of a kernel reads, at most.
(def %PACK-STEP 4096)

; A pure kernel makes objects each turn: a collect, when PURE? and the
; indexes read, from FROM to TO, passed a multiple of the step.
(def %tidy
  (fn (_ pure? from to)
    (when (if pure? (int< (int/ from %PACK-STEP) (int/ to %PACK-STEP)) #f) (Heap collect))))

; The largest of the N indexes at IX, by KERNEL.
(def %largest-by
  (fn (_ kernel ix n)
    ((fn (self i m)
       (if (int= i n) m
         ((fn (_ stop)
            ((fn (_ m) (%tidy (obj-same? kernel %largest-pure) i stop) (self stop m))
             (kernel (ptr->int ix) i stop m)))
          ((fn (_ stop) (if (int< n stop) n stop)) (int+ i %PACK-STEP)))))
     0 0)))

(def %word (fn (_ p k) (ptr-ref p (int* k %word-size) %word-size)))
(def %places (fn (_) (first (Bytes zeros (int* 8192 %word-size)))))

; The N indexes at IX as LZW codes by KERNEL, the first of MIN + 1 bits,
; packed LSB first: (BUF BYTES).  When the 4096 codes are used a clear
; code starts them again.  The caller holds IX's buffer.
(def %pack-by
  (fn (_ kernel ix n min)
    (def clear (int<< 1 min))
    (def out (first (Bytes zeros (int+ (int* n 2) 16))))
    (def o (str->ptr out))
    (def vals (%places))
    (def state (first (Bytes zeros (int* 8 %word-size))))
    ; The code C of WIDTH bits put at bit POS: the bit after it.
    (def put!
      (fn (_ c pos width)
        (def i (int>> pos 3))
        (def v (int<< c (int& pos 7)))
        (ptr-set! o i (int| (%u8 o i) (int& v 255)) 1)
        (ptr-set! o (int+ i 1) (int& (int>> v 8) 255) 1)
        (ptr-set! o (int+ i 2) (int& (int>> v 16) 255) 1)
        (int+ pos width)))
    (def bits
      ((fn (self i prefix pos width next keys)
         (if (int= i n)
           ; The last string, then the end code, at the width a decoder
           ; has come to once it has read that string.
           ((fn (_ pos)
              (put! (int+ clear 1) pos
                (if (match ((int= next (int<< 1 width)) (int< width 12)) (#t #f)) (int+ width 1) width)))
            (put! prefix pos width))
           (do
             (def full
               (kernel (ptr->int (str->ptr state)) (ptr->int ix) (ptr->int o) (ptr->int (str->ptr keys))
                 (ptr->int (str->ptr vals)) ((fn (_ stop) (if (int< n stop) n stop)) (int+ i %PACK-STEP)) min
                 i prefix pos width next (int& (int+ prefix (int<< (%u8 ix i) 5)) 8191)))
             (def s (str->ptr state))
             (%tidy (obj-same? kernel %pack-pure) i (%word s 0))
             (self (%word s 0) (%word s 1) (%word s 2) (%word s 3) (%word s 4)
                   (if (int= full 1) (%places) keys)))))
       1 (%u8 ix 0) (put! clear 0 (int+ min 1)) (int+ min 1) (int+ clear 2) (%places)))
    (list out (int>> (int+ bits 7) 3))))

; The check's indexes, 6144: 5632 of noise among 256 colours, which use
; every code and clear, then a run of one.
(def %trial-indexes
  (fn (_)
    (def ix (first (Bytes zeros 6144)))
    ((fn (self i x)
       (when (int< i 5632)
         (do (ptr-set! (str->ptr ix) i (int& x 255) 1)
             (self (int+ i 1) (int- (int+ (int* x 75) 74) (int* 65537 (int/ (int+ (int* x 75) 74) 65537)))))))
     0 1)
    ix))

; The compiled kernels, in ENGINE, answer what the pure ones answer: the
; packed bytes of the check's indexes, and the largest of all of them
; and of their first seven.
(def %agrees?
  (fn (_ engine)
    (def ix (%trial-indexes))
    (def packed
      (fn (_ kernel)
        ((fn (_ p) (list (first p) 0 (List ref 1 p))) (%pack-by kernel (str->ptr ix) 6144 8))))
    (def largest (fn (_ kernel n) (%largest-by kernel (str->ptr ix) n)))
    (match
      ((not (Bytes same? (packed %pack-pure) (packed (first engine)))) #f)
      ((not (int= (largest %largest-pure 6144) (largest (List ref 1 engine) 6144))) #f)
      (#t (int= (largest %largest-pure 7) (largest (List ref 1 engine) 7))))))

(def %entry ())

; The compiled kernels, built and adopted the first time a large image
; is written, where the toolchain has a backend and they agree.
(def %jit-try!
  (fn (_)
    (when (null? %entry)
      (set! %entry
        (Compiled make-on-demand (lit gif) (list %pack-pure %largest-pure)
          (fn (_)
            (import x/tool/word-form-jit)
            ((prim-ref (lit word-form) (lit jit-make)) (list %pack-form %largest-form) %agrees?))
          (fn (_ ks) (set! %k-pack (first ks)) (set! %k-largest (List ref 1 ks))))))
    ((fn (_ entry) (when (eq? (entry state) (lit interpreted)) (entry compile!))) %entry)))

; The indexes written before compiled kernels are tried for.  A try,
; the build and the check, was measured at 0.6 s on an Apple M-series
; host, which is what the pure kernels take to write some 20,000 indexes
; of noise there.
(def %jit-threshold 20000)
(def %written (pair 0 ()))

; The kernels for an image of N indexes: compiled ones are tried for
; once the images written have that many indexes between them.
(def %ready!
  (fn (_ n)
    (when (null? %entry) (%set-first! %written (int+ (first %written) n)))
    (unless (int< (first %written) %jit-threshold) (guard (_ ()) (%jit-try!)))))

(def %largest (fn (_ ix n) (%largest-by %k-largest ix n)))
(def %pack (fn (_ ix n min) (%pack-by %k-pack ix n min)))

; The header: the signature, the screen W x H, TABLE as the global
; colour table when it is not nil, and the loop count when LOOPS is not
; nil.
(def %header
  (fn (_ w h table loops)
    (def out (Bytes writer))
    (def depth (if (null? table) 0 (%table-depth table)))
    (Bytes put out "GIF89a")
    (%put16! out (%within w 1 65535 "a width of 1 to 65535"))
    (%put16! out (%within h 1 65535 "a height of 1 to 65535"))
    (Bytes put-u8 out (if (null? table) 112 (int| 240 (int- depth 1))))
    (Bytes put-u8 out 0)
    (Bytes put-u8 out 0)
    (unless (null? table) (%put-table! out table depth))
    (unless (null? loops)
      (do (Bytes put-u8 out 33) (Bytes put-u8 out 255) (Bytes put-u8 out 11)
          (Bytes put out "NETSCAPE2.0")
          (Bytes put-u8 out 3) (Bytes put-u8 out 1)
          (%put16! out (%within loops 0 65535 "a loop count of 0 to 65535"))
          (Bytes put-u8 out 0)))
    (Bytes written out)))

; One image: its graphic control extension, its descriptor, TABLE as
; its own colour table when it is not nil, and its W x H indexes, the
; region IX, as LZW data in sub-blocks.
(def %frame
  (fn (_ ix w h left top delay table trans)
    (%within w 1 65535 "a width of 1 to 65535")
    (%within h 1 65535 "a height of 1 to 65535")
    (def n (int* w h))
    (when (int< (List ref 2 ix) n) (%fail "fewer indexes than the image has pixels"))
    (def p (%at (str->ptr (first ix)) (List ref 1 ix)))
    (def depth (if (null? table) 0 (%table-depth table)))
    (def out (Bytes writer))
    (Bytes put-u8 out 33) (Bytes put-u8 out 249) (Bytes put-u8 out 4)
    (Bytes put-u8 out (if (null? trans) 4 5))
    (%put16! out (%within delay 0 65535 "a delay of 0 to 65535"))
    (Bytes put-u8 out (if (null? trans) 0 (%within trans 0 255 "a transparent index of 0 to 255")))
    (Bytes put-u8 out 0)
    (Bytes put-u8 out 44)
    (%put16! out (%within left 0 65535 "a left edge of 0 to 65535"))
    (%put16! out (%within top 0 65535 "a top edge of 0 to 65535"))
    (%put16! out w)
    (%put16! out h)
    (Bytes put-u8 out (if (null? table) 0 (int| 128 (int- depth 1))))
    (unless (null? table) (%put-table! out table depth))
    (%ready! n)
    (def min ((fn (_ d) (if (int< d 2) 2 d)) (%depth (int+ (%largest p n) 1))))
    (def data (%pack p n min))
    (Bytes put-u8 out min)
    ((fn (self at)
       (when (int< at (List ref 1 data))
         ((fn (_ len)
            (Bytes put-u8 out len)
            (Bytes put out (list (first data) at len))
            (self (int+ at len)))
          ((fn (_ left) (if (int< 255 left) 255 left)) (int- (List ref 1 data) at)))))
     0)
    (Bytes put-u8 out 0)
    (Bytes written out)))

(def-class Gif ()
  (doc "GIF images in pure x-lang. Decoded to RGBA: the first image of the file, global and local colour tables, transparency, interlacing. Written from colour indexes: a still image, or an animation a frame at a time."
    (example "(do (import x/codec/bytes) (def r (Bytes of-hex \"47494638396102000100f00100000000ffffff21f90400000000002c0000000002000100000202440a003b\")) (Gif size (first r) 0 (List ref 2 r)))" "(2 1)")
    (see decode))
  (static
    (method size (self (param s STRING "Bytes holding a GIF")
                       . (param span INTEGER "START, then LENGTH: which bytes of s; default all of s"))
      (doc "The logical screen's width and height, from the header, without decoding. Give LENGTH for a GIF held in a buffer: s's own length is measured to its first NUL. Raises a label 'value when the bytes are not a GIF."
        (returns LIST "(WIDTH HEIGHT)")
        (example "(do (import x/codec/bytes) (def r (Bytes of-hex \"47494638396102000100f00100000000ffffff21f90400000000002c0000000002000100000202440a003b\")) (Gif size (first r) 0 (List ref 2 r)))" "(2 1)"))
      (def sp (%span s span))
      (def p (%at (str->ptr s) (first sp)))
      (unless (%signed? p (first (rest sp))) (%fail "not a GIF: the signature does not match"))
      (list (%u16 p 6) (%u16 p 8)))
    (method decode (self (param s STRING "Bytes holding a GIF")
                         . (param span INTEGER "START, then LENGTH, as for size"))
      (doc "Decode the first image to RGBA at 8 bits a sample, the size of the logical screen: the image's indexes looked up in its colour table and placed at its offset, interlaced rows put in order. The screen outside the image and a transparent index are alpha 0; later frames are passed over. Raises a label 'value naming what is wrong with a malformed image."
        (returns LIST "(WIDTH HEIGHT RGBA): RGBA a buffer of WIDTH x HEIGHT x 4 bytes, rows top to bottom")
        (example "(do (import x/codec/bytes) (def r (Bytes of-hex \"47494638396102000100f00100000000ffffff21f90400000000002c0000000002000100000202440a003b\")) (def d (Gif decode (first r) 0 (List ref 2 r))) (Bytes hex (list (List ref 2 d) 0 8)))" "\"000000ffffffffff\""))
      (def sp (%span s span))
      (%decode s (first sp) (first (rest sp))))
    (method header (self (param width INTEGER "The screen's width, 1 to 65535")
                         (param height INTEGER "The screen's height, 1 to 65535")
                         (param table LIST "The global colour table, 1 to 256 colours each (R G B), or nil for none")
                         (param loops INTEGER|NIL "How many times an animation repeats, 0 for ever, or nil for no loop block"))
      (doc "The bytes a GIF starts with: the GIF89a signature, the logical screen, the global colour table filled with black to a power of two, and the loop block players read when LOOPS is not nil. Frames from (Gif frame) follow it and (Gif trailer) ends the file, so a long animation is written a piece at a time. Raises a label 'value when a number is out of range."
        (returns LIST "A region (BUF 0 LEN)")
        (example "(do (import x/codec/bytes) (Bytes hex (Gif header 2 1 (list (list 0 0 0) (list 255 255 255)) ())))" "\"47494638396102000100f00000000000ffffff\"")
        (see frame trailer encode))
      (%header width height table loops))
    (method frame (self (param indexes LIST "A region (BUF START LEN) of WIDTH x HEIGHT colour indexes, rows top to bottom")
                        (param width INTEGER "The image's width")
                        (param height INTEGER "The image's height")
                        (param left INTEGER "Its left edge on the screen")
                        (param top INTEGER "Its top edge on the screen")
                        (param delay INTEGER "Hundredths of a second it is shown before the next")
                        (param table LIST "Its own colour table, as for header, or nil for the global one")
                        (param transparent INTEGER|NIL "The index that leaves the screen as it was, or nil"))
      (doc "The bytes of one image: a graphic control extension, the image descriptor, its own colour table when TABLE is not nil, and its indexes LZW-compressed in sub-blocks. The image is left on the screen for the next to draw over, so a frame of an animation need hold only the rectangle that changed. The LZW code size is the least that holds the largest index, and at least 2. Raises a label 'value when a number is out of range or the indexes are too few."
        (returns LIST "A region (BUF 0 LEN)")
        (example "(do (import x/codec/bytes) (Bytes hex (Gif frame (Bytes of-list (list 0 1)) 2 1 0 0 0 () ())))" "\"21f90404000000002c0000000002000100000202440a00\"")
        (see header trailer))
      (%frame indexes width height left top delay table transparent))
    (method trailer (self)
      (doc "The byte a GIF ends with."
        (returns LIST "A region (BUF 0 1)")
        (example "(do (import x/codec/bytes) (Bytes hex (Gif trailer)))" "\"3b\""))
      (Bytes of-list (list 59)))
    (method encode (self (param width INTEGER "The image's width")
                         (param height INTEGER "The image's height")
                         (param table LIST "The colour table, 1 to 256 colours each (R G B)")
                         (param indexes LIST "A region (BUF START LEN) of WIDTH x HEIGHT colour indexes, rows top to bottom"))
      (doc "A still image as a whole GIF: a header with TABLE as the global colour table, one frame the size of the screen, and the trailer."
        (returns LIST "A region (BUF 0 LEN)")
        (example "(do (import x/codec/bytes) (def g (Gif encode 2 1 (list (list 0 0 0) (list 255 255 255)) (Bytes of-list (list 0 1)))) (Bytes hex (list (List ref 2 (Gif decode (first g) 0 (List ref 2 g))) 0 8)))" "\"000000ffffffffff\"")
        (see header frame trailer decode))
      (Bytes join (%header width height table ())
                  (%frame indexes width height 0 0 0 () ())
                  (Bytes of-list (list 59))))))

(doc (provide x/codec/gif Gif)
  (example "(do (import x/codec/bytes) (let ((r (Bytes of-hex \"47494638396102000100f00100000000ffffff21f90400000000002c0000000002000100000202440a003b\"))) (Gif size (first r) 0 (List ref 2 r))))" "(2 1)")
  "GIF images in pure x-lang: (Gif decode s) answers the first image as (WIDTH HEIGHT RGBA), (Gif size s) the size alone; (Gif encode w h table indexes) writes a still image, and (Gif header), (Gif frame) and (Gif trailer) an animation a piece at a time.")
