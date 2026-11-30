; wav.x -- Wav: WAV files (RIFF WAVE, integer and floating-point PCM) read
; and written in pure x-lang.
;
; A WAV file is a RIFF file: "RIFF", its size, "WAVE", then chunks, each
; a four-byte id, a 32-bit little-endian size and that many bytes, padded
; to an even length.  The "fmt " chunk names the format: 1 is integer PCM,
; 3 IEEE floating point, 0xFFFE the extensible form, whose sub-format's
; first two bytes name it again; then the channels, the frames a second,
; and the bits a sample.  The "data" chunk holds the frames, each a sample
; for every channel in turn, little-endian: integers 8 bits unsigned or
; 16, 24 or 32 bits signed, floating point 32 or 64 bits, full scale
; -1 to 1.  A sampler's "smpl" chunk names the MIDI note the sound is at
; and its loops, each with an inclusive last frame.
;
; Out comes the sound as one channel of signed 16-bit little-endian
; samples, the form x/audio/mixer plays: each frame the mean of its
; channels, rounded down; an integer sample its top 16 bits, a
; floating-point one times 32768, held to -32768 to 32767, a NaN 0.  Any
; other format raises a label 'value naming what was wrong, as does a file
; that is not WAV or ends early.
;
; Written, a sound in that form becomes a file of one channel, its samples
; as they are or, as floating point, singles; its loop and root note go in
; a smpl chunk.
(module x/codec/wav)

(import x/tool/compiled)
(import x/tool/word-form word-form-pure)

(import x/core/doors char->int int& int* int+ int- int->ptr int/ int< int<< int= int>> mem-copy ptr->int ptr-ref ptr-set! str->ptr str-byte-len str-byte-ref str-make)

(def %fail (fn (_ what) (Err raise (lit value) (Str8 append "Wav: " what) ())))

(def %u8 (fn (_ p i) (int& (ptr-ref p i 1) 255)))
(def %u16 (fn (_ p i) (int+ (%u8 p i) (int<< (%u8 p (int+ i 1)) 8))))
(def %u32 (fn (_ p i) (int+ (%u16 p i) (int<< (%u16 p (int+ i 2)) 16))))

(def %at (fn (_ p off) (int->ptr (int+ (ptr->int p) off))))

(def %span
  (fn (_ s span)
    (match
      ((null? span) (list 0 (str-byte-len s)))
      ((null? (rest span)) (list (first span) (int- (str-byte-len s) (first span))))
      (#t (list (first span) (first (rest span)))))))

; The four bytes at I spell ID.
(def %id?
  (fn (_ p i id)
    ((fn (self k)
       (match ((int= k 4) #t)
              ((int= (%u8 p (int+ i k)) (char->int (str-byte-ref id k))) (self (int+ k 1)))
              (#t #f)))
     0)))

; The chunks of the file at P, LEN bytes: ((AT OFFSET SIZE) ...), AT where
; its id is, OFFSET where its bytes start.
(def %chunks
  (fn (_ p len)
    (unless (if (int< 11 len) (if (%id? p 0 "RIFF") (%id? p 8 "WAVE") #f) #f)
      (%fail "not a WAV file: no RIFF WAVE header"))
    ((fn (self i acc)
       (if (int< len (int+ i 8))
         acc
         ((fn (_ size)
            (when (int< len (int+ (int+ i 8) size)) (%fail "the file ends early"))
            (self (int+ (int+ i 8) (int+ size (int& size 1)))
                  (pair (list i (int+ i 8) size) acc)))
          (%u32 p (int+ i 4)))))
     12 ())))

; The first chunk of CHUNKS, of the file at P, whose id is ID.
(def %chunk
  (fn (_ p chunks id)
    (List find (fn (_ c) (%id? p (first c) id)) (List reverse chunks))))

; The format of the file at P, LEN bytes: (RATE CHANNELS BITS FRAMES DATA
; FLOAT?), DATA the offset of its frames, FLOAT? whether they are floating
; point.
(def %format
  (fn (_ p len)
    (def chunks (%chunks p len))
    (def fmt (%chunk p chunks "fmt "))
    (def data (%chunk p chunks "data"))
    (when (null? fmt) (%fail "no fmt chunk"))
    (when (null? data) (%fail "no data chunk"))
    (def f (List ref 1 fmt))
    (when (int< (List ref 2 fmt) 16) (%fail "a fmt chunk shorter than 16 bytes"))
    (def tag (%u16 p f))
    (def kind (if (int= tag 65534)
                (if (int< (List ref 2 fmt) 26) (%fail "an extensible fmt chunk with no sub-format") (%u16 p (int+ f 24)))
                tag))
    (unless (if (int= kind 1) #t (int= kind 3)) (%fail "a format that is not PCM"))
    (def channels (%u16 p (int+ f 2)))
    (def rate (%u32 p (int+ f 4)))
    (def bits (%u16 p (int+ f 14)))
    (when (int= channels 0) (%fail "no channels"))
    (if (int= kind 3)
      (unless (if (int= bits 32) #t (int= bits 64))
        (%fail "floating-point bits a sample other than 32 or 64"))
      (unless (match ((int= bits 8) #t) ((int= bits 16) #t) ((int= bits 24) #t) ((int= bits 32) #t) (#t #f))
        (%fail "bits a sample other than 8, 16, 24 or 32")))
    (list rate channels bits (int/ (List ref 2 data) (int* channels (int>> bits 3))) (List ref 1 data) (int= kind 3))))

; --- Floating-point frames, as a kernel ------------------------------------
;
; Frames F to N written to byte address O as one channel of signed 16-bit
; little-endian samples, read from byte address P at byte AT: each frame CH
; samples of W bytes, 4 a single, 8 a double.  C counts the frame's steps:
; below CH it adds a sample to ACC (the first is ACC), at CH ACC becomes the
; mean times 32768, at CH + 1 that rounded down and held to -32768 to 32767,
; a NaN 0, and at CH + 2 it is written.  Made on the first floating-point
; file, so reading integer PCM loads no float stubs.
(def %float-form
  (lit (fn (self o p f n c ch w acc at)
    (if (< f n)
      (match
        ((< c ch)
          (self o p f n (+ c 1) ch w
                (if (= c 0)
                  (if (= w 4) (f32-ref (+ p at) 0) (f-ref (+ p at) 0))
                  (f+ acc (if (= w 4) (f32-ref (+ p at) 0) (f-ref (+ p at) 0))))
                (+ at w)))
        ((= c ch)
          (self o p f n (+ c 1) ch w (f* acc (f/ (i->f 32768) (i->f ch))) at))
        ((= c (+ ch 1))
          (self o p f n (+ c 1) ch w
                (match
                  ((f= acc acc)
                    (match
                      ((f< acc (i->f (- 0 32768))) (- 0 32768))
                      ((f< (i->f 32767) acc) 32767)
                      ((f< acc (i->f (f->i acc))) (- (f->i acc) 1))
                      (#t (f->i acc))))
                  (#t 0))
                at))
        (#t
          (do (%mem-byte-set-at! o (+ f f) acc)
              (%mem-byte-set-at! o (+ (+ f f) 1) (>> acc 8))
              (self o p (+ f 1) n 0 ch w acc at))))
      0))))

(def %float-pure ())
(def %k-float ())

; Bytes from SEED for the float trial: singles (W 4) or doubles (W 8) of
; either sign, 1/8 to 2 for singles and 1/32768 to 2 for doubles, so some
; frames are held at full scale.
(def %float-trial-bytes
  (fn (_ w seed)
    (def src (str-make 256))
    ((fn (self i x)
       (when (int< i 256)
         (do (ptr-set! (str->ptr src) i
                       (if (int= (int& i (int- w 1)) (int- w 1))
                         (int+ (int& (int>> x 7) 128) (if (int= w 4) (int+ 62 (int& (int>> x 9) 1)) 63))
                         (int& (int>> x 7) 255))
                       1)
             (self (int+ i 1) (int& (int+ (int* x 1103515245) seed) 2147483647)))))
     0 seed)
    src))

; The float kernel K on trial bytes, CH channels of W bytes: the frames it
; writes, as a list of their bytes' values.
(def %float-trial
  (fn (_ k ch w seed)
    (def src (%float-trial-bytes w seed))
    (def out (str-make 160))
    (k (%addr out) (%addr src) 0 (int/ 256 (int* ch w)) 0 ch w 0 0)
    ((fn (self i acc) (if (int< i (int* 2 (int/ 256 (int* ch w)))) (self (int+ i 1) (pair (int& (ptr-ref (str->ptr out) i 1) 255) acc)) acc)) 0 ())))

(def %float-agrees?
  (fn (_ engine)
    (List all? (fn (_ t) (equal? (%float-trial %float-pure (first t) (List ref 1 t) 12345) (%float-trial (first engine) (first t) (List ref 1 t) 12345)))
               (list (list 1 4) (list 2 4) (list 3 4) (list 1 8) (list 2 8)))))

(def %float-entry ())

; The float kernel: pure on the first floating-point file, compiled the
; first time a long one is read, where the toolchain has a backend and it
; agrees.
(def %float-ready!
  (fn (_ frames)
    (when (null? %float-pure)
      (set! %float-pure (word-form-pure %float-form))
      (set! %k-float %float-pure))
    (when (int< 4095 frames)
      (guard (_ ())
        (when (null? %float-entry)
          (set! %float-entry
            (Compiled make-on-demand (lit wav-float) (list %float-pure)
              (fn (_)
                (import x/tool/word-form-jit)
                ((prim-ref (lit word-form) (lit jit-make)) (list %float-form) %float-agrees?))
              (fn (_ ks) (set! %k-float (first ks))))))
        ((fn (_ entry) (when (eq? (entry state) (lit interpreted)) (entry compile!))) %float-entry)))))

; --- The frames, as a kernel ----------------------------------------------
;
; Frames F to N written to byte address O as one channel of signed 16-bit
; little-endian samples, read from byte address P at byte AT: each frame
; CH samples of W bytes, their top 16 bits from byte TOP of each, or, EIGHT
; 1, 8 bits unsigned raised to 16; their sum ACC, from channel C, times
; RECIP 65536ths, 65536 over CH, is the frame.  The loop is an integer form
; (x/tool/word-form), run pure, or compiled once it agrees.
(def %mono-form
  (lit (fn (self o p f n c ch w top eight acc at recip)
    (if (< f n)
      (if (< c ch)
        (self o p f n (+ c 1) ch w top eight
              (+ acc (if (= eight 1)
                       (<< (- (%mem-byte-ref-at p at) 128) 8)
                       (- (+ (%mem-byte-ref-at p (+ at top)) (<< (%mem-byte-ref-at p (+ (+ at top) 1)) 8))
                          (<< (& (%mem-byte-ref-at p (+ (+ at top) 1)) 128) 9))))
              (+ at w) recip)
        (do (%mem-byte-set-at! o (+ f f) (*>> acc recip 16))
            (%mem-byte-set-at! o (+ (+ f f) 1) (>> (*>> acc recip 16) 8))
            (self o p (+ f 1) n 0 ch w top eight 0 at recip)))
      0))))

(def %pure (word-form-pure %mono-form))
(def %k-mono %pure)

(def %addr (fn (_ s) (ptr->int (str->ptr s))))

; The kernel K run on bytes made from SEED, CH channels of W bytes: the
; frames it writes, as a string of their bytes' values.
(def %trial
  (fn (_ k ch w seed)
    (def src (str-make 256))
    ((fn (self i x) (when (int< i 256) (do (ptr-set! (str->ptr src) i (int& (int>> x 7) 255) 1) (self (int+ i 1) (int& (int+ (int* x 1103515245) seed) 2147483647)))))
     0 seed)
    (def out (str-make 64))
    (k (%addr out) (%addr src) 0 16 0 ch w (if (int= w 1) 0 (int- w 2)) (if (int= w 1) 1 0) 0 0 (int/ 65536 ch))
    ((fn (self i acc) (if (int< i 32) (self (int+ i 1) (pair (int& (ptr-ref (str->ptr out) i 1) 255) acc)) acc)) 0 ())))

; The compiled kernel, in ENGINE, writes what the pure one writes.
(def %agrees?
  (fn (_ engine)
    (List all? (fn (_ t) (equal? (%trial %pure (first t) (List ref 1 t) 12345) (%trial (first engine) (first t) (List ref 1 t) 12345)))
               (list (list 2 1) (list 1 2) (list 3 3) (list 2 4)))))

(def %entry ())

; The compiled kernel, built and adopted the first time a long sound is
; read, where the toolchain has a backend and it agrees.
(def %jit-try!
  (fn (_)
    (when (null? %entry)
      (set! %entry
        (Compiled make-on-demand (lit wav) (list %pure)
          (fn (_)
            (import x/tool/word-form-jit)
            ((prim-ref (lit word-form) (lit jit-make)) (list %mono-form) %agrees?))
          (fn (_ ks) (set! %k-mono (first ks))))))
    ((fn (_ entry) (when (eq? (entry state) (lit interpreted)) (entry compile!))) %entry)))

; The sound at P, FRAMES frames of CHANNELS samples of BITS from offset AT,
; floating point when FLOAT?, as one channel of signed 16-bit samples.
(def %mono
  (fn (_ p at frames channels bits float?)
    (def width (int>> bits 3))
    (def out (str-make (int+ (int* frames 2) 1)))
    (if float?
      (do (%float-ready! frames)
          (%k-float (%addr out) (int+ (ptr->int p) at) 0 frames 0 channels width 0 0))
      (do (when (int< 4095 frames) (guard (_ ()) (%jit-try!)))
          (%k-mono (%addr out) (ptr->int p) 0 frames 0 channels width (if (int= bits 8) 0 (int- width 2)) (if (int= bits 8) 1 0)
                   0 at (int/ 65536 channels))))
    out))

; The loop and root of the smpl chunk among CHUNKS of the file at P, within
; FRAMES: ((START END) ROOT), END past the loop's last frame, each nil when
; the file names none.
(def %sampler
  (fn (_ p chunks frames)
    (def c (%chunk p chunks "smpl"))
    (if (if (null? c) #t (int< (List ref 2 c) 36))
      (list () ())
      ((fn (_ s)
         (list (if (if (int< 0 (%u32 p (int+ s 28))) (not (int< (List ref 2 c) 60)) #f)
                 ((fn (_ start end)
                    (if (if (int< start end) (not (int< frames end)) #f) (list start end) ()))
                  (%u32 p (int+ s 44)) (int+ (%u32 p (int+ s 48)) 1))
                 ())
               ((fn (_ note) (if (int< note 128) note ())) (%u32 p (int+ s 12)))))
       (List ref 1 c)))))

; --- Writing ---------------------------------------------------------------
;
; A file is written as the reader reads one: "RIFF", the size of what
; follows, "WAVE", then a fmt chunk, for floating point a fact chunk
; holding the frames, the data chunk, and a smpl chunk when the sound has a
; loop or a root note.  A floating-point fmt chunk has 18 bytes, its last
; two a zero extension size, as WAVEFORMATEX asks of a format other than
; integer PCM.

; N as W bytes, little-endian, at byte AT of P.
(def %put!
  (fn (_ p at n w)
    ((fn (self i v) (when (int< i w) (do (ptr-set! p (int+ at i) (int& v 255) 1) (self (int+ i 1) (int>> v 8)))))
     0 n)))

; The four bytes of ID at byte AT of P.
(def %put-id!
  (fn (_ p at id)
    ((fn (self k) (when (int< k 4) (do (ptr-set! p (int+ at k) (char->int (str-byte-ref id k)) 1) (self (int+ k 1)))))
     0)))

; Frames F to N of one channel of signed 16-bit little-endian samples at
; byte address P, written to byte address O as singles, each sample over
; 32768: exact, so reading the file back gives the samples written.
(def %encode-form
  (lit (fn (self o p f n)
    (if (< f n)
      (do (f32-set! o f (f/ (i->f (- (+ (%mem-byte-ref-at p (+ f f)) (<< (%mem-byte-ref-at p (+ (+ f f) 1)) 8))
                                     (<< (& (%mem-byte-ref-at p (+ (+ f f) 1)) 128) 9)))
                            (i->f 32768)))
          (self o p (+ f 1) n))
      0))))

(def %encode-pure ())
(def %k-encode ())

; The encode kernel K on 32 frames of bytes from SEED: the singles it
; writes, as a list of their bytes' values.
(def %encode-trial
  (fn (_ k seed)
    (def src (str-make 64))
    ((fn (self i x) (when (int< i 64) (do (ptr-set! (str->ptr src) i (int& (int>> x 7) 255) 1) (self (int+ i 1) (int& (int+ (int* x 1103515245) seed) 2147483647)))))
     0 seed)
    (def out (str-make 128))
    (k (%addr out) (%addr src) 0 32)
    ((fn (self i acc) (if (int< i 128) (self (int+ i 1) (pair (int& (ptr-ref (str->ptr out) i 1) 255) acc)) acc)) 0 ())))

(def %encode-agrees?
  (fn (_ engine)
    (List all? (fn (_ seed) (equal? (%encode-trial %encode-pure seed) (%encode-trial (first engine) seed)))
               (list 12345 54321))))

(def %encode-entry ())

; The encode kernel: pure on the first floating-point file written,
; compiled the first time a long one is, where the toolchain has a backend
; and it agrees.
(def %encode-ready!
  (fn (_ frames)
    (when (null? %encode-pure)
      (set! %encode-pure (word-form-pure %encode-form))
      (set! %k-encode %encode-pure))
    (when (int< 4095 frames)
      (guard (_ ())
        (when (null? %encode-entry)
          (set! %encode-entry
            (Compiled make-on-demand (lit wav-encode) (list %encode-pure)
              (fn (_)
                (import x/tool/word-form-jit)
                ((prim-ref (lit word-form) (lit jit-make)) (list %encode-form) %encode-agrees?))
              (fn (_ ks) (set! %k-encode (first ks))))))
        ((fn (_ entry) (when (eq? (entry state) (lit interpreted)) (entry compile!))) %encode-entry)))))

; The smpl chunk at byte AT of P, for a sound at RATE: the root note, 60
; (C4) when ROOT is nil, as the chunk has no way to name none; and LOOP,
; when there is one, as its one forward loop, the last frame inclusive.
(def %put-smpl!
  (fn (_ p at rate loop root)
    (%put-id! p at "smpl")
    (%put! p (int+ at 4) (if (null? loop) 36 60) 4)
    ((fn (self i) (when (int< i 9) (do (%put! p (int+ at (int+ 8 (int* i 4))) 0 4) (self (int+ i 1))))) 0)
    (%put! p (int+ at 16) (int/ 1000000000 rate) 4)
    (%put! p (int+ at 20) (if (null? root) 60 root) 4)
    (unless (null? loop)
      (%put! p (int+ at 36) 1 4)
      ((fn (self i) (when (int< i 6) (do (%put! p (int+ at (int+ 44 (int* i 4))) 0 4) (self (int+ i 1))))) 0)
      (%put! p (int+ at 52) (first loop) 4)
      (%put! p (int+ at 56) (int- (first (rest loop)) 1) 4))))

; The file for FRAMES frames at RATE of the 16-bit PCM in buffer PCM, with
; LOOP and ROOT, its samples singles when FLOAT?: (BUF 0 LEN).
(def %encode
  (fn (_ rate frames pcm loop root float?)
    (def width (if float? 4 2))
    (def fmt (if float? 18 16))
    (def data (int+ (int+ 20 fmt) (if float? 12 0)))
    (def size (int* frames width))
    (def smpl (if (if (null? loop) (null? root) #f) 0 (if (null? loop) 44 68)))
    (def len (int+ (int+ data 8) (int+ size smpl)))
    (def buf (str-make (int+ len 1)))
    (def p (str->ptr buf))
    (%put-id! p 0 "RIFF")
    (%put! p 4 (int- len 8) 4)
    (%put-id! p 8 "WAVE")
    (%put-id! p 12 "fmt ")
    (%put! p 16 fmt 4)
    (%put! p 20 (if float? 3 1) 2)
    (%put! p 22 1 2)
    (%put! p 24 rate 4)
    (%put! p 28 (int* rate width) 4)
    (%put! p 32 width 2)
    (%put! p 34 (int* width 8) 2)
    (when float?
      (%put! p 36 0 2)
      (%put-id! p 38 "fact")
      (%put! p 42 4 4)
      (%put! p 46 frames 4))
    (%put-id! p data "data")
    (%put! p (int+ data 4) size 4)
    (if float?
      (do (%encode-ready! frames)
          (%k-encode (int+ (ptr->int p) (int+ data 8)) (%addr pcm) 0 frames))
      (when (int< 0 size) (mem-copy (%at p (int+ data 8)) (str->ptr pcm) size)))
    (unless (int= smpl 0) (%put-smpl! p (int+ (int+ data 8) size) rate loop root))
    (list buf 0 len)))

(def-class Wav ()
  (doc "WAV files read and written in pure x-lang: integer PCM at 8, 16, 24 or 32 bits or floating point at 32 or 64, any channels, and a sampler's loop and root note, read as one channel of signed 16-bit samples for x/audio/mixer; that form written back as 16-bit or 32-bit floating-point samples."
    (example "(do (import x/codec/bytes) (def r (Bytes of-hex \"524946462800000057415645666d74201000000001000100401f0000803e0000020010006461746104000000ff7f0080\")) (Wav format (first r) 0 (List ref 2 r)))" "(8000 1 16 2)")
    (see decode))
  (static
    (method format (self (param s STRING "Bytes holding a WAV file")
                         . (param span INTEGER "START, then LENGTH: which bytes of s; default all of s"))
      (doc "The file's frames a second, channels, bits a sample and frames, from its fmt and data chunks, without reading the frames. Give LENGTH for a file held in a buffer: s's own length is measured to its first NUL, and a WAV file has many. Raises a label 'value when the bytes are not a WAV file of integer or floating-point PCM. Floating-point BITS are 32 or 64."
        (returns LIST "(RATE CHANNELS BITS FRAMES)")
        (example "(do (import x/codec/bytes) (def r (Bytes of-hex \"524946462800000057415645666d74201000000001000100401f0000803e0000020010006461746104000000ff7f0080\")) (Wav format (first r) 0 (List ref 2 r)))" "(8000 1 16 2)"))
      (def sp (%span s span))
      (def p (%at (str->ptr s) (first sp)))
      (def f (%format p (first (rest sp))))
      (list (List ref 0 f) (List ref 1 f) (List ref 2 f) (List ref 3 f)))
    (method decode (self (param s STRING "Bytes holding a WAV file")
                         . (param span INTEGER "START, then LENGTH, as for format"))
      (doc "The sound as one channel: each frame the mean of its channels, rounded down, an integer sample its top 16 bits, a floating-point one times 32768 held to -32768 to 32767 (a NaN 0), signed, little-endian, the form (Mixer sample!) and (Mixer cycle!) take. With it, a sampler chunk's first loop, END past its last frame, and the MIDI note the sound is at (60 is C4), each nil when the file has none. Raises a label 'value naming what is wrong with a file that is not WAV, ends early, or holds samples of another format."
        (returns LIST "(RATE FRAMES PCM LOOP ROOT): PCM a buffer of FRAMES x 2 bytes; LOOP (START END) or nil; ROOT a MIDI note or nil")
        (example "(do (import x/codec/bytes) (def r (Bytes of-hex \"524946462800000057415645666d74201000000001000100401f0000803e0000020010006461746104000000ff7f0080\")) (def d (Wav decode (first r) 0 (List ref 2 r))) (list (first d) (List ref 1 d) (Bytes hex (list (List ref 2 d) 0 4))))" "(8000 2 \"ff7f0080\")"))
      (def sp (%span s span))
      (def p (%at (str->ptr s) (first sp)))
      (def len (first (rest sp)))
      (def f (%format p len))
      (def frames (List ref 3 f))
      (def smpl (%sampler p (%chunks p len) frames))
      (list (first f) frames (%mono p (List ref 4 f) frames (List ref 1 f) (List ref 2 f) (List ref 5 f)) (first smpl) (List ref 1 smpl)))
    (method encode (self (param rate INTEGER "Frames a second")
                         (param frames INTEGER "How many frames")
                         (param pcm STRING "A buffer of FRAMES x 2 bytes: one channel of signed 16-bit little-endian samples")
                         (param loop LIST "(START END), END past the loop's last frame, or nil")
                         (param root ANY "The MIDI note the sound is at, 0 to 127, or nil")
                         . (param opts SYMBOL "float: write 32-bit floating-point samples; default 16-bit integer PCM"))
      (doc "A WAV file holding the sound decode answers: one channel, 16-bit integer PCM, or with float 32-bit floating point, each sample over 32768. A loop or root note goes in a sampler chunk, the root 60 when only a loop is given. Decoding the file answers the same rate, frames, samples, loop and root. Raises a label 'value for a rate below 1, a loop outside the frames, a root outside 0 to 127, or an option other than float."
        (returns LIST "The file's bytes, a region (BUF 0 LEN)")
        (example "(do (import x/codec/bytes) (Bytes hex (Wav encode 8000 2 (first (Bytes of-hex \"ff7f0080\")) () ())))" "\"524946462800000057415645666d74201000000001000100401f0000803e0000020010006461746104000000ff7f0080\""))
      (when (int< rate 1) (%fail "a rate below 1"))
      (when (int< frames 0) (%fail "frames below 0"))
      (unless (null? loop)
        (unless (if (int< -1 (first loop)) (if (int< (first loop) (first (rest loop))) (not (int< frames (first (rest loop)))) #f) #f)
          (%fail "a loop outside the frames")))
      (unless (null? root)
        (unless (if (int< -1 root) (int< root 128) #f) (%fail "a root note outside 0 to 127")))
      (def float? (match ((null? opts) #f) ((eq? (first opts) (lit float)) #t) (#t (%fail "an option other than float"))))
      (%encode rate frames pcm loop root float?))))

(doc (provide x/codec/wav Wav)
  (example "(do (import x/codec/bytes) (let ((r (Bytes of-hex \"524946462800000057415645666d74201000000001000100401f0000803e0000020010006461746104000000ff7f0080\"))) (Wav format (first r) 0 (List ref 2 r))))" "(8000 1 16 2)")
  "WAV files read and written in pure x-lang: (Wav decode s) answers the sound as one channel of signed 16-bit samples, with a sampler's loop and root note, (Wav format s) its rate, channels, bits and frames, and (Wav encode) writes a sound in that form as a file.")
