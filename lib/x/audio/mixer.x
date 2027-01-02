; mixer.x -- Mixer: voices synthesised from wave tables, mixed to stereo
; signed 16-bit frames, block by block, for a stream to play.
;
; A voice is one oscillator: a wave table read at a pitch, shaped by an
; envelope of straight lines between points, through a one-pole low-pass
; and, when it has one, a resonant filter, and placed left or right.  A sound is a list of voices.  A mixer renders
; the voices playing a block at a time into a buffer of frames, with its
; effects over the mix (echoes, a reverb, a phaser, a chorus, a drive, a
; crush, a swept filter, a limiter, a convolution), and at each block's
; boundary and at any frame a source asks for, it hands the time to its
; sources (a
; tracker, a pulse) which start the voices due then.  A mixer's pitch and
; cut move every voice in it, and its effects can be named, changed and
; taken off while it plays.
;
; Everything is integers.  A phase is 32 bits of a cycle, a step the phase
; a frame; a level is 0 to 2^24; a gain or a pan weight is 0 to 256.
; Times in a voice's description are milliseconds, levels percent.
;
; The loops that touch every frame are twenty kernels, each written once
; below as an integer function over word addresses.  The pure-x version is
; that form through x/tool/word-form; x/tool/word-form-jit compiles the same
; forms, and the compiled ones are adopted only after they write what the
; pure ones write.  A mixer builds them when it is made: per-frame loops in
; pure x are too slow to keep a stream fed, so (Mixer jit!) answers whether
; a mixer can keep up.
(module x/audio/mixer)

(import x/tool/compiled)
(import x/tool/word-form word-form-pure)
(import x/core/doors int% int& int* int+ int- int/ int< int= int>> int<< obj-make obj-ref obj-set!
  ptr->int ptr-ref-word ptr-set-word! int->ptr str->ptr str-make str-byte-len str-byte-ref char->int mem-copy)
(import x/num/fixed fixed/ fixed*/)

(def %fail (fn (_ what) (Err raise (lit value) (Str8 append "Mixer: " what) ())))

; --- The kernels, as forms -------------------------------------------------
;
; (%mem-ref-at A I) is the word at A + I words; (%mem-set-at! A I V) stores
; V there and answers it.

; Frames I to N of mono buffer M: wave table TAB read at phase PH >> SH,
; PH stepping by ST and ST by DS, at level VOL stepping by DV, through the
; low-pass whose last output is Y and whose coefficient is K in 2^24ths
; (2^24 passes all), stepping by DK.  The wave is A/256 of the read at PH
; less G/256 of the read OFF 2^24ths of a cycle on, OFF stepping by DOFF
; (2^24ths keep a width's path inside a 32-bit word): A 256 and G
; 0 is the wave itself, both 128 its width.  Answers the phase after the
; last frame; the low-pass's last output is the last frame written.
(def %osc-form
  (lit (fn (self m i n tab sh ph st ds vol dv y k dk off doff a g)
    (if (< i n)
      (self m (+ i 1) n tab sh (& (+ ph st) 0xFFFFFFFF) (+ st ds) ds (+ vol dv) dv
            (%mem-set-at! m i (+ y (*>> (- (>> (* (>> (- (* (%mem-ref-at tab (& (>> ph sh) (- (<< 1 (- 32 sh)) 1))) a)
                                                          (* (%mem-ref-at tab (& (>> (& (+ ph (<< off 8)) 0xFFFFFFFF) sh) (- (<< 1 (- 32 sh)) 1))) g))
                                                       8)
                                                    (>> vol 8))
                                                 16)
                                              y)
                                           (>> k 8) 16)))
            (+ k dk) dk (+ off doff) doff a g)
      ph))))

; %osc-form with a modulator: a second phase MPH stepping by MST.  RING 1
; turns the wave over while the modulator is in the second half of its
; cycle; SYNC 1 starts the phase again each frame the modulator's wraps.
; A phase's top bit is read through >> and &, and a wrap seen as the new
; phase's top 31 bits under the old's, so a word of 32 bits, where a phase
; past 2^31 is negative, answers as a word of 64 does.
; Answers the phase after the last frame, the modulator's left at word 0
; of Q.
(def %mod-form
  (lit (fn (self m i n tab sh ph st ds vol dv y k dk off doff a g q mph mst ring sync)
    (if (< i n)
      (do (%mem-set-at! m i (* (- (* (%mem-ref-at tab (& (>> ph sh) (- (<< 1 (- 32 sh)) 1))) a)
                                  (* (%mem-ref-at tab (& (>> (& (+ ph (<< off 8)) 0xFFFFFFFF) sh) (- (<< 1 (- 32 sh)) 1))) g))
                               (- 1 (* 2 (* ring (& (>> mph 31) 1))))))
          (self m (+ i 1) n tab sh
                (* (& (+ ph st) 0xFFFFFFFF)
                   (if (< (& (>> (& (+ mph mst) 0xFFFFFFFF) 1) 0x7FFFFFFF) (& (>> mph 1) 0x7FFFFFFF)) (- 1 sync) 1))
                (+ st ds) ds (+ vol dv) dv
                (%mem-set-at! m i (+ y (*>> (- (>> (* (>> (%mem-ref-at m i) 8) (>> vol 8)) 16) y) (>> k 8) 16)))
                (+ k dk) dk (+ off doff) doff a g q (& (+ mph mst) 0xFFFFFFFF) mst ring sync))
      (do (%mem-set-at! q 0 mph) ph)))))

; Frames I to N of mono buffer M added into stereo buffer A, left and
; right weighted by GL and GR.
(def %mix-form
  (lit (fn (self m a i n gl gr)
    (if (< i n)
      (do (%mem-set-at! a (<< i 1) (+ (%mem-ref-at a (<< i 1)) (>> (* (%mem-ref-at m i) gl) 8)))
          (%mem-set-at! a (+ (<< i 1) 1) (+ (%mem-ref-at a (+ (<< i 1) 1)) (>> (* (%mem-ref-at m i) gr) 8)))
          (self m a (+ i 1) n gl gr))
      0))))

; Words I to N of stereo buffer X through the delay line R of LEN words
; (an even number, so each channel echoes itself), at P, added into Y: D
; is the word at P, LEN words ago.  Y gets D at WET; the line gets X plus
; the mean of D and the word after it in its channel at FB, a little
; duller each time round.  X and Y the same buffer is an echo over it;
; apart, a comb of a reverb.  Answers the place after the last word.
(def %echo-form
  (lit (fn (self x y r i n p len fb wet d)
    (if (< i n)
      (do (%mem-set-at! r p (+ (%mem-ref-at x i)
                               (>> (* (+ d (%mem-ref-at r (if (< (+ p 2) len) (+ p 2) (- (+ p 2) len)))) fb) 9)))
          (%mem-set-at! y i (+ (%mem-ref-at y i) (>> (* d wet) 8)))
          (self x y r (+ i 1) n (if (< (+ p 1) len) (+ p 1) 0) len fb wet
                (%mem-ref-at r (if (< (+ p 1) len) (+ p 1) 0))))
      p))))

; Words I to N of stereo buffer A through the all-pass of line R, LEN
; words, at P, at G (of 256): every frequency through at the same level,
; each at its own delay, so what passes is smeared, not coloured.  D is
; the word at P.  Answers the place after the last word.
(def %allpass-form
  (lit (fn (self a r i n p len g d)
    (if (< i n)
      (do (%mem-set-at! r p (+ (%mem-ref-at a i) (>> (* d g) 8)))
          (%mem-set-at! a i (- d (>> (* (%mem-ref-at r p) g) 8)))
          (self a r (+ i 1) n (if (< (+ p 1) len) (+ p 1) 0) len g
                (%mem-ref-at r (if (< (+ p 1) len) (+ p 1) 0))))
      p))))

; Words I to N of buffer W added into A at G, and W left zero.
(def %add-form
  (lit (fn (self w a i n g)
    (if (< i n)
      (do (%mem-set-at! a i (+ (%mem-ref-at a i) (>> (* (%mem-ref-at w i) g) 8)))
          (%mem-set-at! w i 0)
          (self w a (+ i 1) n g))
      0))))

; Words I to N of stereo buffer X through the line R, MASK + 1 words, a
; power of two, at P, read DL 65536ths of a frame back, DL stepping by DDL
; a word: the delay swept, read between the two frames it falls between.
; The line gets X plus what is read at FB, Y what is read at WET, both of
; 256 and either negative.  X and Y the same buffer is a phaser over it;
; apart, a voice of a chorus.  Answers the place after the last word.
(def %phase-form
  (lit (fn (self x a r i n p mask dl ddl fb wet)
    (if (< i n)
      (do (%mem-set-at! r p (+ (%mem-ref-at x i)
                               (>> (* (>> (+ (* (%mem-ref-at r (& (- p (<< (>> dl 16) 1)) mask)) (- 256 (& (>> dl 8) 255)))
                                             (* (%mem-ref-at r (& (- p (+ (<< (>> dl 16) 1) 2)) mask)) (& (>> dl 8) 255)))
                                          8)
                                      fb)
                                   8)))
          (%mem-set-at! a i (+ (%mem-ref-at a i)
                               (>> (* (>> (+ (* (%mem-ref-at r (& (- p (<< (>> dl 16) 1)) mask)) (- 256 (& (>> dl 8) 255)))
                                             (* (%mem-ref-at r (& (- p (+ (<< (>> dl 16) 1) 2)) mask)) (& (>> dl 8) 255)))
                                          8)
                                      wet)
                                   8)))
          (self x a r (+ i 1) n (& (+ p 1) mask) mask (+ dl ddl) ddl fb wet))
      p))))

; Words I to N of buffer A driven: each word, kept at H, taken GAIN of 256
; up and clipped to 16 bits, then through x - x^3 / 3 (x a whole 2^15),
; which leaves a quiet word as it was and rounds a loud one off at two
; thirds of full scale; A gets what that adds at WET of 256.
(def %drive-form
  (lit (fn (self a h i n g wet)
    (if (< i n)
      (do (%mem-set-at! h 0 (%mem-ref-at a i))
          (%mem-set-at! a i (>> (* (%mem-ref-at a i) g) 8))
          (%mem-set-at! a i (match ((< 32768 (%mem-ref-at a i)) 32768)
                                   ((< (%mem-ref-at a i) -32768) -32768)
                                   (#t (%mem-ref-at a i))))
          (%mem-set-at! a i (- (%mem-ref-at a i)
                               (>> (* (>> (* (>> (* (%mem-ref-at a i) (%mem-ref-at a i)) 15) (%mem-ref-at a i)) 15) 85) 8)))
          (%mem-set-at! a i (+ (%mem-ref-at h 0) (>> (* (- (%mem-ref-at a i) (%mem-ref-at h 0)) wet) 8)))
          (self a h (+ i 1) n g wet))
      0))))

; Frames I to N of stereo buffer A crushed: each word ANDed with MASK,
; which drops its low bits, and held at H, a frame of two words, taken
; again each time C, stepping by ST, passes 65536.  Answers C.
(def %crush-form
  (lit (fn (self a h i n c st mask)
    (if (< i n)
      (do (if (< (+ c st) 65536) 0
            (do (%mem-set-at! h 0 (& (%mem-ref-at a (<< i 1)) mask))
                (%mem-set-at! h 1 (& (%mem-ref-at a (+ (<< i 1) 1)) mask))))
          (%mem-set-at! a (<< i 1) (%mem-ref-at h 0))
          (%mem-set-at! a (+ (<< i 1) 1) (%mem-ref-at h 1))
          (self a h (+ i 1) n (if (< (+ c st) 65536) (+ c st) (- (+ c st) 65536)) st mask))
      c))))

; Frames I to N of stereo buffer A through a state-variable low-pass, its
; low and band outputs for left then right at H: F, the cutoff in 65536ths
; (2 pi times the cutoff over the rate), stepping by DF a frame, and Q of
; 256 the damping, 512 none, less sharper.  Answers 0.
(def %sweep-form
  (lit (fn (self a h i n f df q)
    (if (< i n)
      (do (%mem-set-at! h 0 (+ (%mem-ref-at h 0) (*>> f (%mem-ref-at h 1) 16)))
          (%mem-set-at! h 1 (+ (%mem-ref-at h 1)
                               (*>> f (- (- (%mem-ref-at a (<< i 1)) (%mem-ref-at h 0)) (>> (* q (%mem-ref-at h 1)) 8)) 16)))
          (%mem-set-at! a (<< i 1) (%mem-ref-at h 0))
          (%mem-set-at! h 2 (+ (%mem-ref-at h 2) (*>> f (%mem-ref-at h 3) 16)))
          (%mem-set-at! h 3 (+ (%mem-ref-at h 3)
                               (*>> f (- (- (%mem-ref-at a (+ (<< i 1) 1)) (%mem-ref-at h 2)) (>> (* q (%mem-ref-at h 3)) 8)) 16)))
          (%mem-set-at! a (+ (<< i 1) 1) (%mem-ref-at h 2))
          (self a h (+ i 1) n (+ f df) df q))
      0))))

; Frames I to N of mono buffer M through a state-variable filter, its low
; and band outputs at H, as %sweep-form's: F the cutoff in 65536ths
; stepping by DF, Q the damping.  Each frame is its low, band and high
; outputs at L, B and P of 256: a low-pass, a band-pass, a high-pass, or
; a mix of them (low and high a notch).  Answers 0.
(def %svf-form
  (lit (fn (self m h i n f df q l b p)
    (if (< i n)
      (do (%mem-set-at! h 0 (+ (%mem-ref-at h 0) (*>> f (%mem-ref-at h 1) 16)))
          (%mem-set-at! m i (- (- (%mem-ref-at m i) (%mem-ref-at h 0)) (>> (* q (%mem-ref-at h 1)) 8)))
          (%mem-set-at! h 1 (+ (%mem-ref-at h 1) (*>> f (%mem-ref-at m i) 16)))
          (%mem-set-at! m i (>> (+ (+ (* l (%mem-ref-at h 0)) (* b (%mem-ref-at h 1))) (* p (%mem-ref-at m i))) 8))
          (self m h (+ i 1) n (+ f df) df q l b p))
      0))))

; Frames I to N of stereo buffer A at gain G of 65536, held under CEIL: a
; frame either of whose words G would take past CEIL takes G down a 32nd
; and is tried again, and after each frame G climbs back toward 65536 by
; REL 65536ths of the way and one more.  Answers G.
(def %limit-form
  (lit (fn (self a i n g ceil rel)
    (if (< i n)
      (if (< ceil (*>> (match ((< (%mem-ref-at a (<< i 1)) 0) (- 0 (%mem-ref-at a (<< i 1))))
                              (#t (%mem-ref-at a (<< i 1))))
                       g 16))
        (self a i n (- g (+ (>> g 5) 1)) ceil rel)
        (if (< ceil (*>> (match ((< (%mem-ref-at a (+ (<< i 1) 1)) 0) (- 0 (%mem-ref-at a (+ (<< i 1) 1))))
                                (#t (%mem-ref-at a (+ (<< i 1) 1))))
                         g 16))
          (self a i n (- g (+ (>> g 5) 1)) ceil rel)
          (do (%mem-set-at! a (<< i 1) (*>> (%mem-ref-at a (<< i 1)) g 16))
              (%mem-set-at! a (+ (<< i 1) 1) (*>> (%mem-ref-at a (+ (<< i 1) 1)) g 16))
              (self a (+ i 1) n
                    (match ((< 65536 (+ (+ g (*>> (- 65536 g) rel 16)) 1)) 65536)
                           (#t (+ (+ g (*>> (- 65536 g) rel 16)) 1)))
                    ceil rel))))
      g))))

; Words I to N of buffer A at gain G, clipped to 16 bits, written to O as
; little-endian byte pairs; A is left zero for the next block.
(def %out-form
  (lit (fn (self a o i n g)
    (if (< i n)
      (do (%mem-set-at! a i (>> (* (%mem-ref-at a i) g) 8))
          (%mem-set-at! a i (match ((< 32767 (%mem-ref-at a i)) 32767)
                                   ((< (%mem-ref-at a i) -32768) -32768)
                                   (#t (%mem-ref-at a i))))
          (%mem-byte-set-at! o (<< i 1) (& (%mem-ref-at a i) 255))
          (%mem-byte-set-at! o (+ (<< i 1) 1) (& (>> (%mem-ref-at a i) 8) 255))
          (%mem-set-at! a i 0)
          (self a o (+ i 1) n g))
      0))))

; Words I to N of table T one cycle of a sine, by the rotation that turns
; (C S) by an angle whose E is 2 sin(angle / 2) in 2^30ths: S is the sine
; in 2^30ths, written in 2^15ths.
(def %sine-form
  (lit (fn (self t i n c s e)
    (if (< i n)
      (do (%mem-set-at! t i (>> s 15))
          (self t (+ i 1) n (- c (*>> s e 30)) (+ s (*>> (- c (*>> s e 30)) e 30)) e))
      0))))

; Words I to N of table T added harmonic H of the sine S, which is MASK +
; 1 words long, read PH words on, at A words of amplitude: S's word times
; A over 2^15, rounded to the nearest.
(def %harm-form
  (lit (fn (self t s i n h ph a mask)
    (if (< i n)
      (do (%mem-set-at! t i (+ (%mem-ref-at t i) (>> (+ (* (%mem-ref-at s (& (+ (* i h) ph) mask)) a) 16384) 15)))
          (self t s (+ i 1) n h ph a mask))
      0))))

; Words I to N of table T times G over 2^16, rounded to the nearest.
(def %gain-form
  (lit (fn (self t i n g)
    (if (< i n)
      (do (%mem-set-at! t i (>> (+ (* (%mem-ref-at t i) g) 32768) 16))
          (self t (+ i 1) n g))
      0))))

; Words I to N of table T noise from -32768 to 32767, drawn from the
; congruential sequence at X.  Answers the sequence's next.
(def %noise-form
  (lit (fn (self t i n x)
    (if (< i n)
      (do (%mem-set-at! t i (- (& (>> x 15) 65535) 32768))
          (self t (+ i 1) n (& (+ (* x 1103515245) 12345) 2147483647)))
      x))))

; Words I to N of table T a straight line: V in 2^12ths of a word,
; stepping by DV, each word V rounded to the nearest, halves away from 0,
; so a line and its negative are each other's negative word for word.
(def %line-form
  (lit (fn (self t i n v dv)
    (if (< i n)
      (do (%mem-set-at! t i (match ((< v 0) (- 0 (>> (+ (- 0 v) 2048) 12)))
                                   (#t (>> (+ v 2048) 12))))
          (self t (+ i 1) n (+ v dv) dv))
      0))))

; Frames I to N of mono buffer M: the sample TAB read at frame POS and
; FR 65536ths on, between that word and the next, POS and FR stepping by
; ST 65536ths a frame and ST by DS, at level VOL stepping by DV, through
; the low-pass of %osc-form (Y, K, DK).  Past frame END the read goes
; BACK frames back, a loop; or, BACK 0, stays at END, where TAB is 0.  A
; step past a whole loop goes to its start, so no read leaves the table.
; Answers the frame after the last; Q's word 0 is its fraction.
(def %smp-form
  (lit (fn (self m i n tab q pos fr st ds vol dv y k dk end back)
    (if (< i n)
      (self m (+ i 1) n tab q
            (match ((< (+ pos (>> (+ fr st) 16)) end) (+ pos (>> (+ fr st) 16)))
                   ((= back 0) end)
                   ((< (- (+ pos (>> (+ fr st) 16)) back) end) (- (+ pos (>> (+ fr st) 16)) back))
                   (#t (- end back)))
            (& (+ fr st) 65535) (+ st ds) ds (+ vol dv) dv
            (%mem-set-at! m i (+ y (*>> (- (>> (* (+ (%mem-ref-at tab pos)
                                                     (>> (* (- (%mem-ref-at tab (+ pos 1)) (%mem-ref-at tab pos)) (>> fr 1)) 15))
                                                  (>> vol 8))
                                               16)
                                            y)
                                         (>> k 8) 16)))
            (+ k dk) dk end back)
      (do (%mem-set-at! q 0 fr) pos)))))

; Words I to N of table T the signed 16-bit little-endian samples at byte
; address P.
(def %pcm-form
  (lit (fn (self t p i n)
    (if (< i n)
      (do (%mem-set-at! t i (- (+ (%mem-byte-ref-at p (+ i i)) (<< (%mem-byte-ref-at p (+ (+ i i) 1)) 8))
                               (<< (& (%mem-byte-ref-at p (+ (+ i i) 1)) 128) 9)))
          (self t p (+ i 1) n))
      0))))

(def %forms (list %osc-form %mix-form %echo-form %out-form %sine-form %harm-form %noise-form
                  %allpass-form %add-form %phase-form %drive-form %crush-form %sweep-form %limit-form
                  %line-form %gain-form %smp-form %pcm-form %svf-form %mod-form))

(def %pure (List map word-form-pure %forms))

; --- The kernels in use ----------------------------------------------------

(def %k-osc ())
(def %k-mix ())
(def %k-echo ())
(def %k-out ())
(def %k-sine ())
(def %k-harm ())
(def %k-noise ())
(def %k-allpass ())
(def %k-add ())
(def %k-phase ())
(def %k-drive ())
(def %k-crush ())
(def %k-sweep ())
(def %k-limit ())
(def %k-line ())
(def %k-gain ())
(def %k-smp ())
(def %k-pcm ())
(def %k-svf ())
(def %k-mod ())

(def %install!
  (fn (_ ks)
    (set! %k-osc (List ref 0 ks))
    (set! %k-mix (List ref 1 ks))
    (set! %k-echo (List ref 2 ks))
    (set! %k-out (List ref 3 ks))
    (set! %k-sine (List ref 4 ks))
    (set! %k-harm (List ref 5 ks))
    (set! %k-noise (List ref 6 ks))
    (set! %k-allpass (List ref 7 ks))
    (set! %k-add (List ref 8 ks))
    (set! %k-phase (List ref 9 ks))
    (set! %k-drive (List ref 10 ks))
    (set! %k-crush (List ref 11 ks))
    (set! %k-sweep (List ref 12 ks))
    (set! %k-limit (List ref 13 ks))
    (set! %k-line (List ref 14 ks))
    (set! %k-gain (List ref 15 ks))
    (set! %k-smp (List ref 16 ks))
    (set! %k-pcm (List ref 17 ks))
    (set! %k-svf (List ref 18 ks))
    (set! %k-mod (List ref 19 ks))))

(%install! %pure)

; --- Word buffers ----------------------------------------------------------

; N zero words; the region is kept by whoever keeps the address's owner.
(def %words
  (fn (_ n)
    (def r (str-make (int+ (int* n %word-size) 8)))
    (def p (str->ptr r))
    (ptr-set-word! p 0 0)
    ((fn (self k)
       (when (int< k (int* n %word-size))
         (do (mem-copy (int->ptr (int+ (ptr->int p) k)) p
                       (if (int< (int* 2 k) (int* n %word-size)) k (int- (int* n %word-size) k)))
             (self (int* 2 k)))))
     %word-size)
    r))

(def %addr (fn (_ r) (ptr->int (str->ptr r))))
(def %wref (fn (_ a i) (ptr-ref-word (int->ptr a) (int* i %word-size))))

; --- The compiled kernels, adopted only when they agree --------------------

(def %check-words
  (fn (_ n seed)
    (def r (%words n))
    (def a (%addr r))
    ((fn (self i x)
       (when (int< i n)
         (do (ptr-set-word! (int->ptr a) (int* i %word-size) (int- (int& (int>> x 9) 65535) 32768))
             (self (int+ i 1) (int& (int+ (int* x 1103515245) seed) 2147483647)))))
     0 seed)
    r))

(def %same?
  (fn (self a b i n)
    (match ((int< i n) (if (int= (%wref a i) (%wref b i)) (self a b (int+ i 1) n) #f))
           (#t #t))))

; Each kernel run pure and by the candidate on copies of the same two
; buffers, both copies compared word for word, and the answers compared.
(def %agrees?
  (fn (_ engine)
    (def runs
      (list (fn (_ k d e) (k d 3 40 e 26 4000000000 123456789 -1000 9000000 -700 55 7680000 -900 4000000 30000 128 128))
            (fn (_ k d e) (k e d 0 30 200 57))
            (fn (_ k d e) (k d d e 0 64 5 60 300 90 (%wref e 5)))
            (fn (_ k d e) (k d e 0 64 300))
            (fn (_ k d _) (k d 0 64 1073709056 0 102943708))
            (fn (_ k d e) (k d e 0 64 3 100 -9000 63))
            (fn (_ k d _) (k d 0 64 977))
            (fn (_ k d e) (k d e 0 64 7 30 179 (%wref e 7)))
            (fn (_ k d e) (k d e 0 64 200))
            (fn (_ k d e) (k d d e 0 64 5 63 197208 -300 -150 200))
            (fn (_ k d e) (k d e 0 64 700 200))
            (fn (_ k d e) (k d e 0 32 1000 20000 -256))
            (fn (_ k d e) (k d e 0 32 9000 37 300))
            (fn (_ k d _) (k d 0 32 65536 12000 300))
            (fn (_ k d _) (k d 3 60 -134213632 4473924))
            (fn (_ k d _) (k d 0 64 50000))
            (fn (_ k d e) (k d 3 40 e d 5 1234 150000 -50 9000000 -700 55 7680000 -900 50 30))
            (fn (_ k d e) (k d e 0 32))
            (fn (_ k d e) (k d e 0 64 9000 37 300 200 40 16))
            (fn (_ k d e) (k d 3 40 e 26 4000000000 123456789 -1000 9000000 -700 55 7680000 -900 4000000 30000 128 128 d 4000000000 300000000 1 1))))
    (List all?
      (fn (_ i)
        (def a (%check-words 64 5))
        (def b (%check-words 64 5))
        (def c (%check-words 64 11))
        (def d (%check-words 64 11))
        (def ra ((List ref i runs) (List ref i %pure) (%addr a) (%addr c)))
        (def rb ((List ref i runs) (List ref i engine) (%addr b) (%addr d)))
        (match ((not (= ra rb)) #f)
               ((not (%same? (%addr a) (%addr b) 0 64)) #f)
               (#t (%same? (%addr c) (%addr d) 0 64))))
      (list 0 1 2 3 4 5 6 7 8 9 10 11 12 13 14 15 16 17 18 19))))

(def %entry ())

(def %jit-try!
  (fn (_)
    (when (null? %entry)
      (set! %entry
        (Compiled make-on-demand (lit audio) %pure
          (fn (_)
            (import x/tool/word-form-jit)
            ((prim-ref (lit word-form) (lit jit-make)) %forms %agrees?))
          %install!)))
    ((fn (_ entry)
       (when (eq? (entry state) (lit interpreted)) (entry compile!))
       (eq? (entry state) (lit compiled)))
     %entry)))

; --- Wave tables -----------------------------------------------------------
;
; A wave is (REGION ADDRESS SHIFT HARMONIC COUNT OCTAVES): a table of
; 2^(32 - SHIFT) words, one cycle, each -32768 to 32767; HARMONIC, for a
; wave that is a sum of harmonics, (fn (_ H) (COS . SIN)), harmonic H's
; amplitudes in words, and nil for one that is not (noise, metal); COUNT
; the harmonics the table holds, 0 for a wave drawn with corners, whose
; harmonics never end; and OCTAVES a cell of the tables made for voices,
; ((K . WAVE) ...).  Tables are shared by every mixer.
;
; A sample is the same record, its SHIFT, HARMONIC and COUNT nil, nil and
; 0, and a seventh entry, (END BACK RATE ROOT FRAMES): the frame its reads
; end at, the frames a loop goes back (0 for none), its frames a second,
; the pitch it sounds at that rate in thousandths of a hertz, and all its
; frames, loop or not.  Its table
; is its frames, then two zero words.  A wave's seventh entry is nil.

(def %cycle-bits 11)
(def %cycle (int<< 1 %cycle-bits))
(def %noise-bits 15)
; 2 sin(pi / 2048) in 2^30ths: the rotation that closes in 2048 steps.
(def %cycle-turn 3294198)

(def %waves (pair () ()))

(def %wave-of (fn (_ r shift harmonic count) (list r (%addr r) shift harmonic count (pair () ()) ())))

(def %sine-wave
  (fn (_)
    (def r (%words %cycle))
    (%k-sine (%addr r) 0 %cycle 1073709056 0 %cycle-turn)
    (%wave-of r (int- 32 %cycle-bits) (fn (_ h) (if (int= h 1) (pair 0 32767) (pair 0 0))) 1)))

(def %noise-wave
  (fn (_)
    (def n (int<< 1 %noise-bits))
    (def r (%words n))
    (%k-noise (%addr r) 0 n 20261108)
    (%wave-of r (int- 32 %noise-bits) () 0)))

(def %abs (fn (_ n) (if (int< n 0) (int- 0 n) n)))

; A cycle of harmonics 1 to N of HARMONIC summed, from the sine's table:
; each a sine read at H times the pitch, its cosine a quarter cycle on.
(def %harmonics-table
  (fn (_ harmonic n)
    (def s (List ref 1 (%wave (lit sine))))
    (def r (%words %cycle))
    ((fn (self h)
       (unless (int< n h)
         ((fn (_ c)
            (unless (int= (first c) 0) (%k-harm (%addr r) s 0 %cycle h (int>> %cycle 2) (first c) (int- %cycle 1)))
            (unless (int= (rest c) 0) (%k-harm (%addr r) s 0 %cycle h 0 (rest c) (int- %cycle 1)))
            (self (int+ h 1)))
          (harmonic h))))
     1)
    r))

; Harmonics AMPS, the first the fundamental, summed into one cycle, scaled
; so the loudest the sum can be is the sine's.
(def %harmonic-wave
  (fn (_ amps)
    (def total (List fold (fn (_ acc a) (int+ acc (%abs a))) 0 amps))
    (when (int< total 1) (%fail "wave: the harmonics are all zero"))
    (def n (List length amps))
    (def harmonic (fn (_ h) (if (int< n h) (pair 0 0) (pair 0 (fixed*/ (List ref (int- h 1) amps) 32767 total)))))
    (%wave-of (%harmonics-table harmonic n) (int- 32 %cycle-bits) harmonic n)))

; The highest bit set in a step: K where the step is 2^K to 2^(K+1) - 1.
(def %top-bit (fn (self s) (if (int< s 2) 0 (int+ 1 (self (int>> s 1))))))

; The largest word of the cycle at A, either sign.
(def %peak
  (fn (_ a)
    ((fn (self i m) (if (int< i %cycle) (self (int+ i 1) ((fn (_ v) (if (int< m v) v m)) (%abs (%wref a i)))) m))
     0 0)))

; The table of wave W for a voice whose step reaches TOP: W's own when it
; is no sum of harmonics, or when every harmonic it holds is below half
; the frame rate at TOP; else W's harmonics below that, made once for the
; octave of steps TOP is in and kept, and turned down if their sum peaks
; past full scale.  A step from 2^K up reaches harmonic 2^(30 - K) at
; half the frame rate.
(def %table-for
  (fn (_ w top)
    (def harmonic (List ref 3 w))
    (def k (%top-bit top))
    (def n (if (int< 29 k) 1 (int<< 1 (int- 30 k))))
    (def count (List ref 4 w))
    (def cell (List ref 5 w))
    (match ((null? harmonic) w)
           ((not (int< n (int>> %cycle 1))) w)
           ((if (int< 0 count) (not (int< n count)) #f) w)
           (#t ((fn (_ hit)
                  (if (null? hit)
                    ((fn (_ r)
                       ((fn (_ p) (when (int< 32767 p) (%k-gain (%addr r) 0 %cycle (fixed*/ 32767 65536 p)))) (%peak (%addr r)))
                       ((fn (_ t) (do (%set-first! cell (pair (pair k t) (first cell))) t))
                        (%wave-of r (List ref 2 w) harmonic n)))
                     (%harmonics-table harmonic n))
                    (rest hit)))
                (Assoc entry k (first cell)))))))

; One cycle drawn as straight lines between POINTS, each (POSITION LEVEL):
; positions from 0, never falling, the last one the cycle's end; levels
; percent of full scale, -100 to 100.  Two points at one position are a
; jump, and so is the end's level back to the start's.
(def %shape-wave
  (fn (_ points)
    (def bad (fn (_ what) (%fail (Str8 append "wave: " what))))
    (def int2? (fn (_ p) (if (pair? p) (if (number? (first p)) (if (pair? (rest p)) (number? (first (rest p))) #f) #f) #f)))
    (unless (and (pair? points) (List all? int2? points))
      (bad "points are (POSITION LEVEL) pairs of integers"))
    (unless (int= (first (first points)) 0) (bad "the first point is at position 0"))
    (unless (List all? (fn (_ p) (not (or (int< (first (rest p)) -100) (int< 100 (first (rest p)))))) points)
      (bad "levels are -100 to 100"))
    (unless ((fn (self ps) (if (null? (rest ps)) #t (if (int< (first (first (rest ps))) (first (first ps))) #f (self (rest ps)))))
             points)
      (bad "positions never fall"))
    (def span (first (List last points)))
    (unless (int< 0 span) (bad "the last point's position is past 0"))
    (def r (%words %cycle))
    (def at (fn (_ p) (int/ (int* (first p) %cycle) span)))
    (def level (fn (_ p) (int<< (int/ (int* (first (rest p)) 32767) 100) 12)))
    ((fn (self ps)
       (unless (null? (rest ps))
         (do (def a (first ps))
             (def b (first (rest ps)))
             (unless (int= (at a) (at b))
               (%k-line (%addr r) (at a) (at b) (level a) (int/ (int- (level b) (level a)) (int- (at b) (at a)))))
             (self (rest ps)))))
     points)
    (%wave-of r (int- 32 %cycle-bits) (%shape-harmonic points span) 0)))

; The harmonics of the cycle POINTS draw, SPAN their last position: a
; line's harmonics come from its corners alone.  Where the level jumps by
; J at a word X of the cycle and its slope (percent a cycle) turns by D,
; harmonic H gains, with T = 2 pi H X / 2048 and w = 2 pi H,
;   cosine  -(J sin T / w + D cos T / w^2) * 2,
;   sine     (J cos T / w - D sin T / w^2) * 2,
; in percent; a word is 327.67 of them.  So in words, against the sine's
; table S (2^15 at its peak), the terms are J S / 314 H and D S / 1974 H^2.
(def %shape-harmonic
  (fn (_ points span)
    (def at (fn (_ p) (int/ (int* (first p) %cycle) span)))
    (def segs
      ((fn (self ps acc)
         (if (null? (rest ps)) acc
           (self (rest ps)
                 ((fn (_ a b)
                    (if (int< (at a) (at b))
                      (pair (list (at a) (first (rest a)) (first (rest b))
                                  (fixed*/ (int- (first (rest b)) (first (rest a))) %cycle (int- (at b) (at a))))
                            acc)
                      acc))
                  (first ps) (first (rest ps))))))
       points ()))
    ; Each corner (X J D), from each line and the one before it, round the cycle.
    (def corners
      ((fn (self ss prev acc)
         (if (null? ss) acc
           (self (rest ss) (first ss)
                 (pair (list (first (first ss)) (int- (List ref 1 (first ss)) (List ref 2 prev)) (int- (List ref 3 (first ss)) (List ref 3 prev)))
                       acc))))
       (List reverse segs) (first segs) ()))
    (def s (List ref 1 (%wave (lit sine))))
    (def mask (int- %cycle 1))
    (fn (_ h)
      (def sum (fn (_ f) (List fold (fn (_ acc c) (int+ acc (f c))) 0 corners)))
      (def sn (fn (_ x) (%wref s (int& (int* h x) mask))))
      (def cs (fn (_ x) (%wref s (int& (int+ (int* h x) (int>> %cycle 2)) mask))))
      (def j (fn (_ c f) (fixed*/ (List ref 1 c) (f (first c)) (int* 314 h))))
      (def d (fn (_ c f) (int/ (fixed*/ (List ref 2 c) (f (first c)) (int* 1974 h)) h)))
      (pair (int- 0 (int+ (sum (fn (_ c) (j c sn))) (sum (fn (_ c) (d c cs)))))
            (int- (sum (fn (_ c) (j c cs))) (sum (fn (_ c) (d c sn))))))))

; The shapes every song can name, as points.
(def %shapes
  (lit ((square (0 100) (1 100) (1 -100) (2 -100))
        (triangle (0 0) (1 100) (3 -100) (4 0))
        (saw (0 0) (1 100) (1 -100) (2 0))
        (inverse-saw (0 0) (1 -100) (1 100) (2 0)))))

(def %metal-bits 7)

; A short noise that repeats: the 127 steps of a 7-bit shift register,
; each full scale up or down, in a table of 128 words read at the note's
; pitch, so it rings like metal where noise hisses.
(def %metal-wave
  (fn (_)
    (def n (int<< 1 %metal-bits))
    (def r (%words n))
    ((fn (self i x)
       (when (int< i n)
         (do (ptr-set-word! (int->ptr (%addr r)) (int* i %word-size) (if (int= (int& x 1) 1) 32767 -32767))
             (self (int+ i 1) (int+ (int>> x 1) (int<< (int& (int+ x (int>> x 1)) 1) 6))))))
     0 1)
    (%wave-of r (int- 32 %metal-bits) () 0)))

; FRAMES words of the signed 16-bit little-endian samples in PCM, then
; TAIL zero words.
(def %pcm-words
  (fn (_ pcm frames tail)
    (when (int< 4095 frames) (%jit-try!))
    (def r (%words (int+ frames tail)))
    (%k-pcm (%addr r) (ptr->int (str->ptr pcm)) 0 frames)
    r))

(def %pcm-check
  (fn (_ what frames least)
    (unless (if (number? frames) (not (int< frames least)) #f)
      (%fail what))))

; The sample of FRAMES frames in PCM, RATE frames a second, sounding at
; pitch ROOT, LOOP () or (START END): the frames from START up to END
; repeat.  Its info is the frame it ends at, the loop's length (0 for
; none), RATE, ROOT in thousandths of a hertz and FRAMES.
(def %sample-wave
  (fn (_ pcm frames rate root loop)
    (def bad (fn (_ what) (%fail (Str8 append "sample: " what))))
    (%pcm-check "sample: a sound needs at least 1 frame" frames 1)
    (unless (if (number? rate) (int< 0 rate) #f) (bad "the rate is frames a second, past 0"))
    (def mhz (%pitch-mhz root))
    (unless (null? loop)
      (unless (if (number? (first loop)) (if (pair? (rest loop)) (number? (first (rest loop))) #f) #f)
        (bad "a loop is (START END), frames"))
      (unless (if (int< -1 (first loop)) (if (int< (first loop) (first (rest loop))) (not (int< frames (first (rest loop)))) #f) #f)
        (bad "a loop's start is before its end, both within the sound")))
    (def r (%pcm-words pcm frames 2))
    (list r (%addr r) () () 0 (pair () ())
          (if (null? loop)
            (list frames 0 rate mhz frames)
            (list (first (rest loop)) (int- (first (rest loop)) (first loop)) rate mhz frames)))))

; The step a frame, in 65536ths of a frame, for sample info SMP played at
; MHZ thousandths of a hertz, RATE frames a second.
(def %sample-step
  (fn (_ smp mhz rate)
    (fixed*/ (fixed*/ mhz (List ref 2 smp) (List ref 3 smp)) 65536 rate)))

; The harmonics of the cycle of FRAMES words at A, below half its length,
; as %table-for asks for them: the Fourier transform of the cycle at its
; own length, harmonic H 2 X[H] / FRAMES, its real part the cosine's
; amplitude and its imaginary part the sine's, negated.
(def %cycle-harmonic
  (fn (_ a frames)
    (import x/num/frequency)
    (import x/num/float float-of)
    (def re (Vector make frames (float-of 0)))
    (def im (Vector make frames (float-of 0)))
    ((fn (self i) (when (int< i frames) (do (%put! re i (float-of (%wref a i))) (self (int+ i 1))))) 0)
    ((Frequency plan frames) forward! re im)
    (def word (fn (_ x) (Float ->int (Float round (Float / (Float * 2 x) frames)))))
    (def n (int+ (int>> (int- frames 1) 1) 1))
    (def amps (Vector make n (pair 0 0)))
    ((fn (self h)
       (when (int< h n)
         (do (%put! amps h (pair (word (%get re h)) (int- 0 (word (%get im h))))) (self (int+ h 1)))))
     1)
    (fn (_ h) (if (int< h n) (%get amps h) (pair 0 0)))))

; One cycle of FRAMES frames in PCM, as a wave: drawn as a table of 2048
; words, read between its frames and its level about 0, or, longer than
; that, summed from its first 1023 harmonics; and played band-limited
; from its harmonics, each below half its length.
(def %cycle-wave
  (fn (_ pcm frames)
    (%pcm-check "cycle: a cycle needs at least 3 frames" frames 3)
    (def s (%pcm-words pcm frames 1))
    (def a (%addr s))
    (ptr-set-word! (int->ptr a) (int* frames %word-size) (%wref a 0))
    (def harmonic (%cycle-harmonic a frames))
    (def count (int>> (int- frames 1) 1))
    (def r
      (if (int< %cycle frames)
        (%harmonics-table harmonic (int- (int>> %cycle 1) 1))
        ((fn (_ t mean)
           ((fn (self i)
              (when (int< i %cycle)
                ((fn (_ x)
                   ((fn (_ j f)
                      (ptr-set-word! (int->ptr (%addr t)) (int* i %word-size)
                        (int- (int+ (%wref a j) (int/ (int* (int- (%wref a (int+ j 1)) (%wref a j)) f) %cycle)) mean))
                      (self (int+ i 1)))
                    (int>> x %cycle-bits) (int& x (int- %cycle 1))))
                 (int* i frames))))
            0)
           t)
         (%words %cycle)
         ((fn (self i acc) (if (int< i frames) (self (int+ i 1) (int+ acc (%wref a i))) (int/ acc frames))) 0 0))))
    (%wave-of r (int- 32 %cycle-bits) harmonic count)))

(def %wave
  (fn (_ name)
    (def hit (Assoc entry name (first %waves)))
    (def shape (Assoc entry name %shapes))
    (match
      ((not (null? hit)) (rest hit))
      ((not (null? shape)) (%wave-put! name (%shape-wave (rest shape))))
      ((eq? name (lit sine)) (%wave-put! name (%sine-wave)))
      ((eq? name (lit noise)) (%wave-put! name (%noise-wave)))
      ((eq? name (lit metal)) (%wave-put! name (%metal-wave)))
      ((eq? name (lit pulse)) (%wave-put! name (%wave (lit saw))))
      (#t (%fail (Str8 append "no wave named " (symbol->str name)))))))

(def %wave-put!
  (fn (_ name w)
    (%set-first! %waves (pair (pair name w) (first %waves)))
    w))

; --- Pitch -----------------------------------------------------------------

; The twelve notes of octave 4 in thousandths of a hertz, C first.
(def %octave4
  (list 261626 277183 293665 311127 329628 349228 369994 391995 415305 440000 466164 493883))

(def %letters (list (pair "C" 0) (pair "D" 2) (pair "E" 4) (pair "F" 5) (pair "G" 7) (pair "A" 9) (pair "B" 11)))

; Note NAME, such as "C4", "F#3" or "Bb2", as semitones above C0.
(def %note-semi
  (fn (_ name)
    (def n (str-byte-len name))
    (def letter (if (int< n 2) () (List find (fn (_ e) (str=? (first e) (Str8 sub 0 1 name))) %letters)))
    (when (null? letter) (%fail (Str8 append "not a note: " name)))
    (def accidental (Str8 sub 1 1 name))
    (def shift (match ((str=? accidental "#") 1) ((str=? accidental "b") -1) (#t 0)))
    (def at (if (int= shift 0) 1 2))
    (def octave (if (int= n (int+ at 1)) (int- (char->int (str-byte-ref name at)) 48) -1))
    (when (or (int< octave 0) (int< 9 octave)) (%fail (Str8 append "not a note: " name)))
    (int+ (int* octave 12) (int+ (rest letter) shift))))

; Note NAME as thousandths of a hertz.
(def %note-mhz
  (fn (_ name)
    (def s (%note-semi name))
    (def oct (if (int< s 0) -1 (int/ s 12)))
    (def f (List ref (int- s (int* oct 12)) %octave4))
    (if (int< oct 4) (int>> f (int- 4 oct)) (int<< f (int- oct 4)))))

; The step a frame for thousandths of a hertz MHZ at RATE frames a second.
(def %step (fn (_ mhz rate) (fixed/ mhz (int* rate 1000) 32)))

; A pitch as a voice gives it: a note's name, or (hz N).
(def %pitch-mhz
  (fn (_ p)
    (if (str? p) (%note-mhz p) (int* p 1000))))

; STEP moved CENTS cents, close enough for the few a chorus is detuned.
(def %detune (fn (_ step cents) (int+ step (fixed*/ step (int* cents 5778) 10000000))))

; STEP moved CENTS cents, any number of them: whole octaves by shifting,
; whole semitones by the octave's ratios, the rest by %detune.
(def %shift
  (fn (_ step cents)
    (def oct (if (int< cents 0) (int- 0 (int/ (int+ (int- 0 cents) 1199) 1200)) (int/ cents 1200)))
    (def rem (int- cents (int* oct 1200)))
    (def s (%detune (fixed*/ step (List ref (int/ rem 100) %octave4) (first %octave4))
                    (int- rem (int* 100 (int/ rem 100)))))
    (if (int< oct 0) (int>> s (int- 0 oct)) (int<< s oct))))

; --- Voices ----------------------------------------------------------------
;
; A voice is a vector record: its wave's table and shift, phase, step,
; step's step, level, low-pass output and coefficient (in 2^24ths), left
; and right weights, the frame it has reached (negative before it starts),
; its envelope's points still ahead, ((FRAME . LEVEL) ...), from its start,
; its wave, its low-pass coefficient before the mixer's cut (in 65536ths),
; its bend's points still ahead, ((FRAME . STEP) ...): the step it is at
; each point, in straight lines between, and held after the last; the
; coefficient's step a frame, its filter's points still ahead, ((FRAME .
; PCT) ...), the percent of its own cut at each, the same way; the mixer's
; cut it is played at, and the percent its filter last reached; its
; width's offset, the offset's step a frame, the width's points still
; ahead, ((FRAME . OFFSET) ...), the same way as its bend's, and the two
; reads' weights in 256ths; the highest step it reaches, which picks its
; table; and, reading a sample, its read's fraction of a frame in 65536ths.

(def %vector-type ((prim-ref (lit type) (lit of)) (Vector make 0 ())))
(def %rec (fn (_ n) ((fn (_ r) (do (obj-set! r 0 n) r)) (obj-make %vector-type (int+ n 1)))))
(def %get (fn (_ r k) (obj-ref r (int+ k 1))))
(def %put! (fn (_ r k x) (obj-set! r (int+ k 1) x)))

(def %v-tab 0) (def %v-sh 1) (def %v-ph 2) (def %v-st 3) (def %v-ds 4) (def %v-vol 5)
(def %v-y 6) (def %v-k 7) (def %v-gl 8) (def %v-gr 9) (def %v-t 10) (def %v-env 11) (def %v-wave 12)
(def %v-k0 13) (def %v-bend 14) (def %v-dk 15) (def %v-filter 16) (def %v-mcut 17) (def %v-kpct 18)
(def %v-off 19) (def %v-doff 20) (def %v-width 21) (def %v-a 22) (def %v-g 23) (def %v-top 24)
(def %v-fr 25) (def %v-fp 26) (def %v-f 27) (def %v-df 28) (def %v-q 29) (def %v-lp 30) (def %v-bp 31)
(def %v-hp 32) (def %v-h 33) (def %v-ha 34) (def %v-mph 35) (def %v-mst 36) (def %v-ring 37) (def %v-sync 38)
(def %v-qr 39) (def %v-qa 40)

; A resonant filter's cutoff at HZ, under a seventh of RATE, as 2 pi times
; the cutoff over the rate in 65536ths, under 60000 to keep it stable.
(def %svf-f (fn (_ hz rate) (%clamp 1 60000 (fixed*/ (%step (int* 1000 (%clamp 1 (int/ rate 7) hz)) rate) 6283 65536000))))

; A resonant filter's damping in 256ths at RES percent: 512 none, 26 the
; sharpest.
(def %res-q (fn (_ res) (int- 512 (int/ (int* 486 (%clamp 0 100 res)) 100))))

; A cycle's share PCT in 2^24ths: 167773 is 2^24 / 100, rounded up.
(def %cycle-share (fn (_ pct) (int* (%clamp 0 100 pct) 167773)))

; Low-pass coefficient K at CUT percent, never shut.
(def %cut-k (fn (_ k cut) ((fn (_ c) (if (int< c 1) 1 c)) (int/ (int* k cut) 100))))

; Voice V's coefficient in 2^24ths with its filter at PCT percent.
(def %k-at (fn (_ v pct) (int<< (%cut-k (%cut-k (%get v %v-k0) (%get v %v-mcut)) pct) 8)))

(def %prop
  (fn (_ spec key default)
    (def hit (List find (fn (_ f) (if (pair? f) (eq? (first f) key) #f)) spec))
    (if (null? hit) default (rest hit))))
(def %prop1 (fn (_ spec key default) ((fn (_ v) (if (null? v) default (first v))) (%prop spec key ()))))

(def %ms (fn (_ ms rate) (fixed*/ ms rate 1000)))
(def %level (fn (_ pct gain) (fixed*/ (int<< pct 24) gain 10000)))

; Voice V reading the table of its wave for the highest step it reaches:
; no harmonic of it at or past half the frame rate, so none folds back.
(def %retable!
  (fn (_ v)
    ((fn (_ t) (do (%put! v %v-tab (List ref 1 t)) (%put! v %v-sh (List ref 2 t))))
     (%table-for (%get v %v-wave) (%get v %v-top)))))

; Voice SPEC at RATE, starting AT frames after the block's start, at GAIN
; percent, moved CENTS cents and its low-pass at CUT percent, the mixer's
; own.  SPEC is a list of (KEY ...): (wave NAME), (env (MS PCT) ...), a
; pitch (note "C4") or (hz N), (slide PITCH), (bend (MS CENTS) ...), (cut
; PCT), (filter (MS PCT) ...), (pan -100..100), (gain PCT), (detune
; CENTS), (width (MS PCT) ...), (cutoff (MS HZ) ...), (res PCT), (pass
; MODE ...), (ring CENTS), (sync CENTS), (at MS).  A detune moves the
; pitch any number of cents, a whole octave exactly.  A bend is the pitch's path,
; CENTS from it at each MS, in straight lines between and a jump where two
; points share an MS; with one, the slide is not used.  A filter is the
; low-pass's path the same way, PCT of its cut at each MS, and its cut
; before the first.  A width is the wave less itself PCT of a cycle on,
; halved, its path the same way and its first point's before it: on the
; saw, a pulse high for PCT of the cycle.  A pulse is the saw at width 50
; unless it has a width of its own.  A cutoff is a resonant filter's path
; the same way, after the low-pass: RES its resonance, 0 to 100, and its
; MODEs which of low, band and high it lets through, low unless it names
; them.  A voice with no cutoff has no resonant filter.  A ring or a sync
; is a modulator CENTS from the pitch, moved by the detune and the
; mixer's pitch but not the bend: a ring turns the wave over while the
; modulator is in the second half of its cycle, a sync starts the wave's
; cycle again each time the modulator's ends, and with both, the sync's
; CENTS place it.  A sample (sample!) steps through its
; frames at the pitch's share of its root, has no width, and, played once,
; ends at its end, its level held at its first unless SPEC has an env.
(def %voice
  (fn (_ spec rate at gain cents master-cut)
    (def name (%prop1 spec (lit wave) (lit sine)))
    (def w (%wave name))
    (def smp (List ref 6 w))
    (def width (if (null? smp)
                 (List map (fn (_ p) (pair (%ms (first p) rate) (%cycle-share (first (rest p)))))
                           (%prop spec (lit width) (if (eq? name (lit pulse)) (lit ((0 50))) ())))
                 ()))
    (def g (int/ (int* gain (%prop1 spec (lit gain) 100)) 100))
    (def env (List map (fn (_ p) (pair (%ms (first p) rate) (%level (first (rest p)) g)))
                   (%prop spec (lit env)
                     (if (if (null? smp) #f (int= (List ref 1 smp) 0)) (lit ((0 100) (600000 100))) (lit ((0 100) (200 0)))))))
    (def step (fn (_ mhz) (if (null? smp) (%step mhz rate) (%sample-step smp mhz rate))))
    (def len (if (null? env) 0 (first (List ref -1 env))))
    (def pitch (%prop1 spec (lit note) ()))
    (def mhz (if (null? pitch) (int* 1000 (%prop1 spec (lit hz) 440)) (%note-mhz pitch)))
    (def moved (fn (_ s) (if (int= cents 0) s (%shift s cents))))
    (def detune (%prop1 spec (lit detune) 0))
    (def tuned (fn (_ s) (if (int= detune 0) s (%shift s detune))))
    (def base (tuned (step mhz)))
    (def st (moved base))
    (def slide (%prop1 spec (lit slide) ()))
    (def st1 (if (null? slide) st (moved (tuned (step (%pitch-mhz slide))))))
    (def bend (List map (fn (_ p) (pair (%ms (first p) rate) (moved (%shift base (first (rest p))))))
                        (%prop spec (lit bend) ())))
    (def cut (%prop1 spec (lit cut) 100))
    (def pan (%prop1 spec (lit pan) 0))
    (def cutoff (List map (fn (_ p) (pair (%ms (first p) rate) (%svf-f (first (rest p)) rate))) (%prop spec (lit cutoff) ())))
    (def pass (%prop spec (lit pass) (lit (low))))
    (def through (fn (_ mode) (if (List includes? mode pass) 256 0)))
    (def ring (%prop1 spec (lit ring) ()))
    (def sync (%prop1 spec (lit sync) ()))
    (def by (if (null? sync) ring sync))
    (def v (%rec 41))
    (%put! v %v-mph 0)
    (%put! v %v-mst (if (if (null? by) #t (not (null? smp))) 0 (moved (%shift base by))))
    (%put! v %v-ring (if (null? ring) 0 1))
    (%put! v %v-sync (if (null? sync) 0 1))
    ; The word a sample's kernel leaves its fraction in, or a modulated
    ; one its modulator's phase: the voice's own, made with it, as a
    ; region made at load comes back from a state image cut short and at
    ; another address.
    ((fn (_ r) (do (%put! v %v-qr r) (%put! v %v-qa (if (null? r) 0 (%addr r)))))
     (if (if (null? smp) (int= 0 (%get v %v-mst)) #f) () (%words 1)))
    (%put! v %v-fp cutoff)
    (%put! v %v-f (if (null? cutoff) 0 (rest (first cutoff))))
    (%put! v %v-df 0)
    (%put! v %v-q (%res-q (%prop1 spec (lit res) 0)))
    (%put! v %v-lp (through (lit low)))
    (%put! v %v-bp (through (lit band)))
    (%put! v %v-hp (through (lit high)))
    ((fn (_ h) (do (%put! v %v-h h) (%put! v %v-ha (if (null? h) 0 (%addr h)))))
     (if (null? cutoff) () (%words 2)))
    (%put! v %v-off (if (null? width) 0 (rest (first width))))
    (%put! v %v-doff 0)
    (%put! v %v-width width)
    (%put! v %v-a (if (null? width) 256 128))
    (%put! v %v-g (if (null? width) 0 128))
    (%put! v %v-wave w)
    (%put! v %v-top (List fold (fn (_ m p) (if (int< m (rest p)) (rest p) m)) (if (int< st st1) st1 st) bend))
    (%retable! v)
    (%put! v %v-ph 0)
    (%put! v %v-fr 0)
    (%put! v %v-st st)
    (%put! v %v-ds (if (if (null? bend) (int< 0 len) #f) (int/ (int- st1 st) len) 0))
    (%put! v %v-bend bend)
    (%put! v %v-vol 0)
    (%put! v %v-y 0)
    (%put! v %v-k0 (int/ (int* (if (int< 100 cut) 100 (if (int< cut 1) 1 cut)) 65536) 100))
    (%put! v %v-mcut master-cut)
    (%put! v %v-kpct 100)
    (%put! v %v-k (%k-at v 100))
    (%put! v %v-dk 0)
    (%put! v %v-filter (List map (fn (_ p) (pair (%ms (first p) rate) (%clamp 1 100 (first (rest p)))))
                                 (%prop spec (lit filter) ())))
    (%put! v %v-gl (int/ (int* (int- 100 pan) 256) 200))
    (%put! v %v-gr (int/ (int* (int+ 100 pan) 256) 200))
    (%put! v %v-t (int- 0 (int+ at (%ms (%prop1 spec (lit at) 0) rate))))
    (%put! v %v-env env)
    v))

; Voice V's point P reached on a path whose points ahead are at KP: the
; value at KX taken, and its step a frame at KD toward the next point, or
; held.  A bend's path is the step, a width's the offset.
(def %path-to!
  (fn (_ v kx kd kp p ahead)
    (%put! v kx (rest p))
    (%put! v kd (match ((null? ahead) 0)
                       ((int< (first p) (first (first ahead)))
                         (int/ (int- (rest (first ahead)) (rest p)) (int- (first (first ahead)) (first p))))
                       (#t 0)))
    (%put! v kp ahead)))

; Voice V's coefficient's step a frame from frame T, at K, toward its
; filter's next point, or 0 to hold.
(def %k-step
  (fn (_ v t k)
    (def ahead (%get v %v-filter))
    (if (if (null? ahead) #f (int< t (first (first ahead))))
      (int/ (int- (%k-at v (rest (first ahead))) k) (int- (first (first ahead)) t))
      0)))

; Voice V's filter point P reached: its coefficient taken, and the step
; toward the next point, or held.
(def %filter-to!
  (fn (_ v p ahead)
    (%put! v %v-kpct (rest p))
    (%put! v %v-k (%k-at v (rest p)))
    (%put! v %v-filter ahead)
    (%put! v %v-dk (%k-step v (first p) (%get v %v-k)))))

; Voice V rendered over frames A to B of the block into mono buffer M and
; added into stereo buffer S, in stretches that end at its envelope's, its
; bend's, its filter's and its width's points.  Answers #t while the voice
; has more to play: a sample played once has none past its end.
(def %voice-render!
  (fn (_ v m s a b)
    (def t (%get v %v-t))
    (match
      ((not (int< (int+ t (int- b a)) 1)) ; under way, or starting in this stretch
        ((fn (self from)
           (def env (%get v %v-env))
           (def bend (%get v %v-bend))
           (def filt (%get v %v-filter))
           (def width (%get v %v-width))
           (def fp (%get v %v-fp))
           (match
             ((null? env) #f)
             ((not (int< from b)) #t)
             ((if (null? bend) #f (not (int< (%get v %v-t) (first (first bend)))))
               (do (%path-to! v %v-st %v-ds %v-bend (first bend) (rest bend)) (self from)))
             ((if (null? filt) #f (not (int< (%get v %v-t) (first (first filt)))))
               (do (%filter-to! v (first filt) (rest filt)) (self from)))
             ((if (null? width) #f (not (int< (%get v %v-t) (first (first width)))))
               (do (%path-to! v %v-off %v-doff %v-width (first width) (rest width)) (self from)))
             ((if (null? fp) #f (not (int< (%get v %v-t) (first (first fp)))))
               (do (%path-to! v %v-f %v-df %v-fp (first fp) (rest fp)) (self from)))
             (#t
               (do (def tt (%get v %v-t))
                   (def point (first env))
                   (def left (int- (first point) tt))
                   (def sooner (fn (_ l pts) (if (null? pts) l ((fn (_ k) (if (int< k l) k l)) (int- (first (first pts)) tt)))))
                   (def until (sooner (sooner (sooner (sooner left bend) filt) width) fp))
                   (def to (if (int< (int+ from until) b) (int+ from until) b))
                   (def n (int- to from))
                   (def vol (%get v %v-vol))
                   (if (int< n 1)
                     (do (%put! v %v-vol (rest point)) (%put! v %v-env (rest env)) (self from))
                     (do (def dv (int/ (int- (rest point) vol) left))
                         (def smp (List ref 6 (%get v %v-wave)))
                         (%put! v %v-ph
                           (match
                             ((not (null? smp))
                               (%k-smp m from to (%get v %v-tab) (%get v %v-qa) (%get v %v-ph) (%get v %v-fr) (%get v %v-st)
                                       (%get v %v-ds) vol dv (%get v %v-y) (%get v %v-k) (%get v %v-dk)
                                       (first smp) (List ref 1 smp)))
                             ((int= 0 (%get v %v-mst))
                               (%k-osc m from to (%get v %v-tab) (%get v %v-sh) (%get v %v-ph) (%get v %v-st)
                                       (%get v %v-ds) vol dv (%get v %v-y) (%get v %v-k) (%get v %v-dk)
                                       (%get v %v-off) (%get v %v-doff) (%get v %v-a) (%get v %v-g)))
                             (#t
                               (%k-mod m from to (%get v %v-tab) (%get v %v-sh) (%get v %v-ph) (%get v %v-st)
                                       (%get v %v-ds) vol dv (%get v %v-y) (%get v %v-k) (%get v %v-dk)
                                       (%get v %v-off) (%get v %v-doff) (%get v %v-a) (%get v %v-g)
                                       (%get v %v-qa) (%get v %v-mph) (%get v %v-mst) (%get v %v-ring) (%get v %v-sync)))))
                         (unless (null? smp) (%put! v %v-fr (%wref (%get v %v-qa) 0)))
                         (unless (if (null? smp) (int= 0 (%get v %v-mst)) #t) (%put! v %v-mph (%wref (%get v %v-qa) 0)))
                         (%put! v %v-st (int+ (%get v %v-st) (int* n (%get v %v-ds))))
                         (%put! v %v-off (int+ (%get v %v-off) (int* n (%get v %v-doff))))
                         (%put! v %v-k (int+ (%get v %v-k) (int* n (%get v %v-dk))))
                         (%put! v %v-y (%wref m (int- to 1)))
                         (unless (null? (%get v %v-h))
                           (do (%k-svf m (%get v %v-ha) from to (%get v %v-f) (%get v %v-df) (%get v %v-q)
                                       (%get v %v-lp) (%get v %v-bp) (%get v %v-hp))
                               (%put! v %v-f (int+ (%get v %v-f) (int* n (%get v %v-df))))))
                         (%k-mix m s from to (%get v %v-gl) (%get v %v-gr))
                         (%put! v %v-t (int+ tt n))
                         (if (int= n left)
                           (do (%put! v %v-vol (rest point)) (%put! v %v-env (rest env)))
                           (%put! v %v-vol (int+ vol (int* n dv))))
                         ; a sample played once is over at its end
                         (when (if (null? smp) #f (if (int= (List ref 1 smp) 0) (not (int< (%get v %v-ph) (first smp))) #f))
                           (%put! v %v-env ()))
                         (self to)))))))
         (if (int< t 0) (do (%put! v %v-t 0) (int- a t)) a)))
      (#t (do (%put! v %v-t (int+ t (int- b a))) #t)))))

; --- Mixers ----------------------------------------------------------------
;
; A mixer is a vector record: rate, block frames, the stereo and mono word
; buffers and the frame bytes (regions and addresses), gain, the frame
; count rendered, the voices playing, the sources as ((NEXT . SOURCE) ...),
; the effects in the order they run, a stereo word buffer a reverb's
; combs sum into (region and address), and the pitch in cents and the cut
; in percent every voice is played at.

(def %m-rate 0) (def %m-block 1) (def %m-acc 2) (def %m-acc-a 3) (def %m-mono 4) (def %m-mono-a 5)
(def %m-out 6) (def %m-out-a 7) (def %m-gain 8) (def %m-clock 9) (def %m-voices 10) (def %m-sources 11)
(def %m-effects 12) (def %m-wet 13) (def %m-wet-a 14) (def %m-pitch 15) (def %m-cut 16)

(def %make
  (fn (_ rate block)
    (when (int< rate 1000) (%fail "make: RATE is 1000 frames a second or more"))
    (when (int< block 16) (%fail "make: BLOCK is 16 frames or more"))
    (%jit-try!)
    (def m (%rec 17))
    (def acc (%words (int* 2 block)))
    (def mono (%words block))
    (def wet (%words (int* 2 block)))
    (def out (str-make (int+ (int* 4 block) 8)))
    (%put! m %m-rate rate)
    (%put! m %m-block block)
    (%put! m %m-acc acc) (%put! m %m-acc-a (%addr acc))
    (%put! m %m-mono mono) (%put! m %m-mono-a (%addr mono))
    (%put! m %m-out out) (%put! m %m-out-a (%addr out))
    (%put! m %m-gain 256)
    (%put! m %m-clock 0)
    (%put! m %m-voices ())
    (%put! m %m-sources ())
    (%put! m %m-effects ())
    (%put! m %m-wet wet) (%put! m %m-wet-a (%addr wet))
    (%put! m %m-pitch 0)
    (%put! m %m-cut 100)
    m))

; Voices from the list SPECS started AT frames from now, at GAIN percent.
(def %play!
  (fn (_ m specs at gain)
    (def rate (%get m %m-rate))
    (def cents (%get m %m-pitch))
    (def cut (%get m %m-cut))
    (%put! m %m-voices
      (List fold (fn (_ acc s) (pair (%voice s rate at gain cents cut) acc)) (%get m %m-voices) specs))
    m))

; Every voice of M, playing and to come, moved to CENTS from its own pitch.
(def %pitch!
  (fn (_ m cents)
    (def by (int- cents (%get m %m-pitch)))
    (unless (int= by 0)
      (List for-each
        (fn (_ v)
          (%put! v %v-st (%shift (%get v %v-st) by))
          (%put! v %v-ds (%shift (%get v %v-ds) by))
          (%put! v %v-bend (List map (fn (_ p) (pair (first p) (%shift (rest p) by))) (%get v %v-bend)))
          (%put! v %v-top (%shift (%get v %v-top) by))
          (unless (int= 0 (%get v %v-mst)) (%put! v %v-mst (%shift (%get v %v-mst) by)))
          (%retable! v))
        (%get m %m-voices)))
    (%put! m %m-pitch cents)
    m))

; Every voice of M, playing and to come, its low-pass at PCT of its own.
(def %cut!
  (fn (_ m pct)
    (def cut (if (int< 100 pct) 100 (if (int< pct 1) 1 pct)))
    (List for-each
      (fn (_ v)
        (def old (%get v %v-mcut))
        (%put! v %v-mcut cut)
        (if (int= (%get v %v-dk) 0)
          (%put! v %v-k (%k-at v (%get v %v-kpct)))
          (do (%put! v %v-k (int/ (int* (%get v %v-k) cut) old))
              (%put! v %v-dk (%k-step v (%get v %v-t) (%get v %v-k))))))
      (%get m %m-voices))
    (%put! m %m-cut cut)
    m))

; --- Effects ---------------------------------------------------------------
;
; An effect is a record of its name (nil for one echo! added), the spec it
; was made from, and its stages, run in order over each block.  A stage is
; a record headed by its kind:
;
;   echo     line region, address, words, place; feedback, wet, and
;            whether it sums into the wet buffer (a reverb's comb) or
;            over the mix (an echo)
;   allpass  line region, address, words, place; gain, over the wet buffer
;   add      the wet buffer into the mix at a gain, the wet buffer cleared
;   phase    line region, address, words (a power of two), place; the
;            delay's least and its sweep in 65536ths of a frame, the sweep's
;            period in frames and the frame it has reached; feedback, wet,
;            and whether it sums into the wet buffer (a chorus's voice)
;            or over the mix (a phaser)
;   drive    a word of scratch; gain, wet
;   crush    a held frame of two words; the hold's count, its step, the
;            mask that keeps a word's high bits
;   sweep    the low-pass's four words of state; the lowest step, the
;            cents it sweeps up, the sweep's period in frames and the
;            frame it has reached; damping
;   limit    gain in 65536ths, ceiling, release
;   convolve the left channel's convolver, the right's (its twin), and
;            the gain the convolved block is added at
;
; Gains are of 256.

(def %e-name 0) (def %e-spec 1) (def %e-stages 2)
(def %s-kind 0) (def %s-line 1) (def %s-addr 2) (def %s-len 3) (def %s-place 4)

(def %pct256 (fn (_ pct) (int/ (int* pct 256) 100)))
(def %clamp (fn (_ lo hi n) (if (int< n lo) lo (if (int< hi n) hi n))))

; A stage of KIND with a line of LEN words and N fields after it.
(def %line-stage
  (fn (_ kind len n)
    (def s (%rec (int+ 5 n)))
    (def line (%words len))
    (%put! s %s-kind kind)
    (%put! s %s-line line) (%put! s %s-addr (%addr line)) (%put! s %s-len len) (%put! s %s-place 0)
    s))

; Fields 5 on: echo feedback wet into-wet?; allpass gain; phase least
; sweep period reached feedback wet.
(def %echo-stage
  (fn (_ frames fb wet into)
    (def s (%line-stage (lit echo) (int* 2 (if (int< frames 1) 1 frames)) 3))
    (%put! s 5 fb) (%put! s 6 wet) (%put! s 7 into)
    s))

(def %allpass-stage
  (fn (_ frames g)
    (def s (%line-stage (lit allpass) (int* 2 (if (int< frames 1) 1 frames)) 1))
    (%put! s 5 g)
    s))

(def %add-stage
  (fn (_ g)
    (def s (%rec 2))
    (%put! s %s-kind (lit add))
    (%put! s 1 g)
    s))

(def %pow2 (fn (self n k) (if (int< k n) (self n (int* k 2)) k)))

(def %phase-stage
  (fn (_ least most period fb wet into from)
    (def s (%line-stage (lit phase) (%pow2 (int* 2 (int+ (int>> most 16) 2)) 2) 7))
    (%put! s 5 least) (%put! s 6 (int- most least)) (%put! s 7 (if (int< period 2) 2 period))
    (%put! s 8 (int% from (%get s 7)))
    (%put! s 9 fb) (%put! s 10 wet) (%put! s 11 into)
    s))

(def %drive-stage
  (fn (_ g wet)
    (def s (%line-stage (lit drive) 1 2))
    (%put! s 5 g) (%put! s 6 wet)
    s))

(def %crush-stage
  (fn (_ st mask)
    (def s (%line-stage (lit crush) 2 3))
    (%put! s 5 65535) (%put! s 6 st) (%put! s 7 mask)
    s))

; The cents from step LO up to step HI, to the cent: the least C whose
; shift of LO reaches HI.
(def %span
  (fn (_ lo hi)
    ((fn (self a b)
       (if (int< (int+ a 1) b)
         ((fn (_ c) (if (int< (%shift lo c) hi) (self c b) (self a c))) (int/ (int+ a b) 2))
         b))
     -1 9600)))

(def %sweep-stage
  (fn (_ lo hi period q)
    (def s (%line-stage (lit sweep) 4 5))
    (%put! s 5 lo) (%put! s 6 (if (int< lo hi) (%span lo hi) 0)) (%put! s 7 (if (int< period 2) 2 period))
    (%put! s 8 0) (%put! s 9 q)
    s))

(def %limit-stage
  (fn (_ ceil rel)
    (def s (%rec 4))
    (%put! s %s-kind (lit limit))
    (%put! s 1 65536) (%put! s 2 ceil) (%put! s 3 rel)
    s))

; The sum of the squares of the N words at A, each -32768 to 32767, as
; (HIGH . LOW), the sum HIGH 2^28 + LOW: LOW carried at 2^28 stays under
; 2^31 with a square added, so a 4-byte word holds it.
(def %squares
  (fn (_ a n)
    ((fn (self i hi lo)
       (if (int< i n)
         ((fn (_ s) (self (int+ i 1) (int+ hi (int>> s 28)) (int& s 268435455)))
          (int+ lo (int* (%wref a i) (%wref a i))))
         (pair hi lo)))
     0 0 0)))

; A convolve stage: the first MS of the sample NAME as an impulse, both
; channels convolved with it a block of BLOCK frames at a time and added
; at WET percent of the impulse's energy, so a lone click of any level
; gives back the dry sound at WET.  The impulse is the sample's frames as
; they are, one a frame at any rate.  x/num/frequency is imported and its
; kernels compiled here, when the first is made, as make does the mixer's.
(def %convolve-stage
  (fn (_ name wet ms rate block)
    (import x/num/frequency)
    (import x/num/float float-of)
    (def bad (fn (_ what) (%fail (Str8 append "convolve: " what))))
    (def smp (List ref 6 (%wave name)))
    (when (null? smp) (bad "the wave is not a sample"))
    (unless (int= block (%pow2 block 1)) (bad "the mixer's block is not a power of two"))
    (def a (List ref 1 (%wave name)))
    (def frames (%clamp 1 (List ref 4 smp) (%ms ms rate)))
    (def sums (%squares a frames))
    (when (if (int= (first sums) 0) (int= (rest sums) 0) #f) (bad "the sample is silent"))
    (def energy (Float + (Float * (float-of (first sums)) (float-of (int<< 1 28))) (float-of (rest sums))))
    (Frequency jit!)
    (def c (Frequency convolver a frames block))
    (def s (%rec 4))
    (%put! s %s-kind (lit convolve))
    (%put! s 1 c) (%put! s 2 (c twin))
    (%put! s 3 (Float / (float-of (%clamp 0 100 wet)) (Float * (float-of 100) (Float sqrt energy))))
    s))

; The combs of a reverb in tenths of a millisecond at a size of 100, and
; its all-passes': lengths with no common factor, so their repeats never
; line up.
(def %combs (list 297 371 411 437))
(def %allpasses (list 50 17))

; The impulse a convolve takes when its spec gives no length.
(def %convolve-ms 2000)

; The stages for SPEC at RATE in blocks of BLOCK frames: (echo MS FB WET),
; (reverb SIZE DECAY WET), (phase LEAST-MS MOST-MS PERIOD-MS FB WET),
; (chorus VOICES MS DEPTH-MS PERIOD-MS WET), (drive GAIN WET), (crush BITS
; HZ), (sweep LOW-HZ HIGH-HZ PERIOD-MS RES), (limit CEILING RELEASE-MS) or
; (convolve WAVE WET [MS]).
(def %stages
  (fn (_ spec rate block)
    (def arg (fn (_ i) (List ref (int+ i 1) spec)))
    (def tenths (fn (_ t) (fixed*/ t rate 10000)))
    (def delay (fn (_ ms) (%clamp 65536 1073741824 (int* 65536 (%ms ms rate)))))
    (match
      ((eq? (first spec) (lit echo))
        (list (%echo-stage (%ms (arg 0) rate) (%pct256 (arg 1)) (%pct256 (arg 2)) #f)))
      ((eq? (first spec) (lit reverb))
        (List append
          (List map (fn (_ c) (%echo-stage (tenths (int/ (int* c (arg 0)) 100)) (%pct256 (%clamp 0 98 (arg 1))) 64 #t))
                    %combs)
          (List map (fn (_ a) (%allpass-stage (tenths a) 179)) %allpasses)
          (list (%add-stage (%pct256 (arg 2))))))
      ((eq? (first spec) (lit phase))
        ((fn (_ least)
           (list (%phase-stage least (%clamp least 1073741824 (int* 65536 (%ms (arg 1) rate))) (%ms (arg 2) rate)
                               (%pct256 (%clamp -95 95 (arg 3))) (%pct256 (%clamp -100 100 (arg 4))) #f 0)))
         (delay (arg 0))))
      ((eq? (first spec) (lit chorus))
        (do (def n (%clamp 1 4 (arg 0)))
            (def period (%ms (arg 3) rate))
            (List append
              ((fn (self k)
                 (if (int< k n)
                   (pair (%phase-stage (delay (int- (arg 1) (arg 2))) (delay (int+ (arg 1) (arg 2))) period
                                       0 (int/ 256 n) #t (int/ (int* period k) n))
                         (self (int+ k 1)))
                   ()))
               0)
              (list (%add-stage (%pct256 (%clamp 0 100 (arg 4))))))))
      ((eq? (first spec) (lit drive))
        (list (%drive-stage (%pct256 (%clamp 0 10000 (arg 0))) (%pct256 (%clamp 0 100 (arg 1))))))
      ((eq? (first spec) (lit crush))
        (list (%crush-stage (if (int< (arg 1) 1) 65536 (%clamp 1 65536 (fixed*/ 65536 (arg 1) rate)))
                            (int- 0 (int<< 1 (int- 16 (%clamp 1 16 (arg 0))))))))
      ((eq? (first spec) (lit sweep))
        (list (%sweep-stage (%step (int* 1000 (%clamp 1 (int/ rate 7) (arg 0))) rate)
                            (%step (int* 1000 (%clamp 1 (int/ rate 7) (arg 1))) rate)
                            (%ms (arg 2) rate) (%res-q (arg 3)))))
      ((eq? (first spec) (lit limit))
        (list (%limit-stage (int/ (int* 32767 (%clamp 1 100 (arg 0))) 100)
                            (int/ 65536 (%clamp 1 1073741824 (%ms (arg 1) rate))))))
      ((eq? (first spec) (lit convolve))
        (list (%convolve-stage (arg 0) (arg 1) (if (int< (List length spec) 4) %convolve-ms (arg 2)) rate block)))
      (#t (%fail (Str8 append "effect: no effect named " (symbol->str (first spec))))))))

; STAGES with each line the same length as OLD's at the same place taken
; over, with where it had reached: a change of feedback or gain keeps
; what is ringing.
(def %keep-lines
  (fn (self stages old)
    (unless (null? stages)
      (do (def s (first stages))
          (def o (if (null? old) () (first old)))
          (when (if (null? o) #f
                  (if (eq? (%get o %s-kind) (%get s %s-kind))
                    (if (List includes? (%get s %s-kind) (lit (add limit convolve))) #f (int= (%get o %s-len) (%get s %s-len)))
                    #f))
            (do (%put! s %s-line (%get o %s-line)) (%put! s %s-addr (%get o %s-addr)) (%put! s %s-place (%get o %s-place))
                (when (List includes? (%get s %s-kind) (lit (phase sweep))) (%put! s 8 (%get o 8)))))
          (self (rest stages) (if (null? old) () (rest old)))))))

(def %effect-make
  (fn (_ name spec stages)
    (def e (%rec 3))
    (%put! e %e-name name) (%put! e %e-spec spec) (%put! e %e-stages stages)
    e))

; The effect named NAME over M made from SPEC, in its place if it has one
; and else after the rest, or taken off for SPEC nil; left as it is when
; SPEC is the one it was made from.
(def %effect!
  (fn (_ m name spec)
    (def old (List find (fn (_ e) (same? (%get e %e-name) name)) (%get m %m-effects)))
    (match
      ((null? spec) (%put! m %m-effects (List filter (fn (_ e) (not (same? (%get e %e-name) name))) (%get m %m-effects))))
      ((null? old) (%put! m %m-effects (List append (%get m %m-effects)
                                         (list (%effect-make name spec (%stages spec (%get m %m-rate) (%get m %m-block)))))))
      ((equal? spec (%get old %e-spec)) ())
      (#t (do (def stages (%stages spec (%get m %m-rate) (%get m %m-block)))
              (when (eq? (first spec) (first (%get old %e-spec))) (%keep-lines stages (%get old %e-stages)))
              (%put! old %e-spec spec)
              (%put! old %e-stages stages))))
    m))

(def %echo!
  (fn (_ m ms fb wet)
    (def spec (list (lit echo) ms fb wet))
    (%put! m %m-effects (List append (%get m %m-effects) (list (%effect-make () spec (%stages spec (%get m %m-rate) (%get m %m-block))))))
    m))

; A phase stage's delay at frame T of its sweep, a triangle from its least
; up and back, in 65536ths of a frame.
(def %phase-dl
  (fn (_ s t)
    (def period (%get s 7))
    (def half (int/ period 2))
    (def u (int- t (int* period (int/ t period))))
    (int+ (%get s 5) (fixed*/ (%get s 6) (if (int< u half) u (int- period u)) half))))

; A sweep stage's cutoff at frame T of its sweep, a triangle from its
; lowest up and back by its cents, as 2 pi times the cutoff over the rate
; in 65536ths, under 60000 to keep the filter stable.
(def %sweep-f
  (fn (_ s t)
    (def period (%get s 7))
    (def half (%max1 (int/ period 2)))
    (def u (int% t period))
    (def step (%shift (%get s 5) (fixed*/ (%get s 6) (if (int< u half) u (int- period u)) half)))
    (%clamp 1 60000 (fixed*/ step 6283 65536000))))

(def %max1 (fn (_ n) (if (int< n 1) 1 n)))

; T moved on B frames round a stage's period.
(def %turn (fn (_ s t b) (int% (int+ t b) (%get s 7))))

; Stage S over words 0 to N of M's block of B frames.
(def %stage!
  (fn (_ m s n b)
    (def acc (%get m %m-acc-a))
    (def wet (%get m %m-wet-a))
    (def kind (%get s %s-kind))
    (def line (%get s %s-addr))
    (match
      ((eq? kind (lit echo))
        (%put! s %s-place (%k-echo acc (if (%get s 7) wet acc) line 0 n (%get s %s-place) (%get s %s-len)
                                   (%get s 5) (%get s 6) (%wref line (%get s %s-place)))))
      ((eq? kind (lit allpass))
        (%put! s %s-place (%k-allpass wet line 0 n (%get s %s-place) (%get s %s-len) (%get s 5)
                                      (%wref line (%get s %s-place)))))
      ((eq? kind (lit add)) (%k-add wet acc 0 n (%get s 1)))
      ((eq? kind (lit phase))
        (do (def t (%get s 8))
            (def dl (%phase-dl s t))
            (%put! s %s-place (%k-phase acc (if (%get s 11) wet acc) line 0 n (%get s %s-place) (int- (%get s %s-len) 1) dl
                                        (int/ (int- (%phase-dl s (int+ t b)) dl) n) (%get s 9) (%get s 10)))
            (%put! s 8 (%turn s t b))))
      ((eq? kind (lit drive)) (%k-drive acc line 0 n (%get s 5) (%get s 6)))
      ((eq? kind (lit crush)) (%put! s 5 (%k-crush acc line 0 b (%get s 5) (%get s 6) (%get s 7))))
      ((eq? kind (lit sweep))
        (do (def t (%get s 8))
            (def f (%sweep-f s t))
            (%k-sweep acc line 0 b f (int/ (int- (%sweep-f s (int+ t b)) f) b) (%get s 9))
            (%put! s 8 (%turn s t b))))
      ((eq? kind (lit convolve))
        (do ((%get s 1) convolve! acc 2 0 (%get s 3))
            ((%get s 2) convolve! acc 2 1 (%get s 3))))
      (#t (%put! s 1 (%k-limit acc 0 b (%get s 1) (%get s 2) (%get s 3)))))))

; Frames A to B of the block: every voice, then the voices that have ended
; dropped.
(def %stretch!
  (fn (_ m a b)
    (when (int< a b)
      (do (def mono (%get m %m-mono-a))
          (def acc (%get m %m-acc-a))
          (%put! m %m-voices (List filter (fn (_ v) (%voice-render! v mono acc a b)) (%get m %m-voices)))))))

; Sources due at frame NOW: each called, and its answer, the frame it is
; next due or nil for never, kept.
(def %due!
  (fn (_ m now)
    (%put! m %m-sources
      (List filter (fn (_ e) (not (null? (first e))))
        (List map (fn (_ e) (if (int< now (first e)) e (pair ((rest e) m now) (rest e))))
                  (%get m %m-sources))))))

(def %next-due
  (fn (_ m limit)
    (List fold (fn (_ acc e) (if (int< (first e) acc) (first e) acc)) limit (%get m %m-sources))))

; One block: the sources' due frames split it into stretches, the effects
; run over the whole of it, and it is written out at the gain.
(def %block!
  (fn (_ m)
    (def b (%get m %m-block))
    (def t0 (%get m %m-clock))
    (def end (int+ t0 b))
    ((fn (self now)
       (%due! m now)
       (def next (%next-due m end))
       (%stretch! m (int- now t0) (int- next t0))
       (when (int< next end) (self next)))
     t0)
    (List for-each
      (fn (_ e) (List for-each (fn (_ s) (%stage! m s (int* 2 b) b)) (%get e %e-stages)))
      (%get m %m-effects))
    (%k-out (%get m %m-acc-a) (%get m %m-out-a) 0 (int* 2 b) (%get m %m-gain))
    (%put! m %m-clock end)
    (%get m %m-out)))

; Sound SPECS rendered alone, from its first frame to its last voice's
; end, as frame bytes: (REGION . BYTES).
(def %render
  (fn (_ rate specs echoes)
    (def m (%make rate 1024))
    (List for-each (fn (_ e) (%echo! m (List ref 0 e) (List ref 1 e) (List ref 2 e))) echoes)
    (%play! m specs 0 100)
    (def tail (List fold (fn (_ acc e) (int+ acc (%ms (List ref 0 e) rate))) 0 echoes))
    (def frames
      (int+ tail (List fold (fn (_ acc v) (if (int< acc (int- (first (List ref -1 (%get v %v-env))) (%get v %v-t)))
                                            (int- (first (List ref -1 (%get v %v-env))) (%get v %v-t)) acc))
                         0 (List filter (fn (_ v) (not (null? (%get v %v-env)))) (%get m %m-voices)))))
    (def blocks (int/ (int+ frames 1023) 1024))
    (def bytes (int* blocks 4096))
    (def out (str-make (int+ bytes 8)))
    ((fn (self i)
       (when (int< i blocks)
         (do (mem-copy (int->ptr (int+ (%addr out) (int* i 4096))) (str->ptr (%block! m)) 4096)
             (self (int+ i 1)))))
     0)
    (pair out bytes)))

(def-class Mixer ()
  (doc "Voices synthesised from wave tables and mixed, a block at a time, to stereo signed 16-bit frames for an audio device, such as x-lib-window's (Sdl audio-put!): the sound engine's per-frame loops, compiled and checked against pure x, with the scheduling left to sources that start voices at the frames they choose."
    (example "(List ref 2 (Mixer wave (lit sine)))" "21")
    (see make) (see block!) (see voice) (see source!) (see effect!))
  (static
    (method make (self (param rate INTEGER "Frames a second, 1000 or more")
                       (param block INTEGER "Frames a block, 16 or more"))
      (doc "A mixer with no voices playing, at full gain. Builds the compiled loops the first time, as (Mixer jit!) does."
        (returns VECTOR "The mixer")
        (sample "(Mixer make 44100 512)" "a mixer"))
      (%make rate block))

    (method play! (self (param m VECTOR "A mixer")
                        (param specs LIST "Voices, each a list of (KEY ...): (wave NAME), (env (MS PCT) ...), (note \"C4\") or (hz N), (slide PITCH), (bend (MS CENTS) ...), (cut PCT), (filter (MS PCT) ...), (width (MS PCT) ...), (cutoff (MS HZ) ...), (res PCT), (pass MODE ...), (ring CENTS), (sync CENTS), (pan -100..100), (gain PCT), (detune CENTS), (at MS)")
                        (param at INTEGER "Frames after the start of the stretch being rendered, 0 at once")
                        (param gain INTEGER "Percent of each voice's own gain"))
      (doc "Start a sound: each voice plays its envelope from AT, its pitch sliding to its slide's over the envelope, or following its bend (CENTS from its pitch at each MS, straight between, a jump where two points share an MS), and ends at the envelope's last point. A width is the wave less itself PCT of a cycle on, halved, following its points the same way: a saw with a width is a pulse high for PCT of the cycle, and a width that moves is a pulse sweep. A cutoff is a resonant filter after the low-pass, its cutoff in hertz following its points the same way, RES 0 to 100 its resonance, and its pass the outputs let through: low, band, high, or any of them together (low and high a notch), low unless it names them. A ring or a sync is a modulator CENTS from the pitch, moved by the detune and the mixer's pitch but not the bend: a ring turns the wave over while the modulator is in the second half of its cycle (on a triangle, a ring modulator), and a sync starts the wave's cycle again each time the modulator's ends, so a bend under a sync sweeps its harmonics; with both, the sync's CENTS place it. A detune moves the pitch any number of cents, a whole octave exactly. A voice with no wave is a sine; with no envelope, a 200 ms fade; a pulse is the saw at width 50 unless it has its own width."
        (returns VECTOR "The mixer")
        (sample "(Mixer play! m (list (list (list (lit note) \"A4\") (list (lit env) (list 0 0) (list 5 80) (list 300 0)))) 0 100)" "m")
        (sample "(Mixer play! m (list (list (list (lit wave) (lit pulse)) (list (lit note) \"A3\") (list (lit width) (list 0 12) (list 400 50)) (list (lit env) (list 0 80) (list 400 0)))) 0 100)" "m"))
      (%play! m specs at gain))

    (method source! (self (param m VECTOR "A mixer")
                          (param f CALLABLE "(fn (_ m now)) starting what is due at frame NOW, answering the frame it is next due, or nil for never")
                          (param at INTEGER "The frame it is first due"))
      (doc "Add a source: at each frame it asks for, the block is split there and F is called before the frames from it are rendered, so a voice it plays with at 0 starts on that frame."
        (returns VECTOR "The mixer")
        (sample "(Mixer source! m (fn (_ m now) (+ now 22050)) 0)" "m"))
      (%put! m %m-sources (pair (pair at f) (%get m %m-sources)))
      m)

    (method echo! (self (param m VECTOR "A mixer")
                        (param ms INTEGER "The delay")
                        (param fb INTEGER "Percent fed back round the line")
                        (param wet INTEGER "Percent of the line added to the mix"))
      (doc "Add an echo over everything the mixer renders, after any effects added before it: the mix delayed by MS, each repeat duller than the last. It has no name, so it stays; effect! adds one that can be changed or taken off."
        (returns VECTOR "The mixer")
        (sample "(Mixer echo! m 370 45 30)" "m"))
      (%echo! m ms fb wet))

    (method effect! (self (param m VECTOR "A mixer")
                          (param name ANY "The effect's name: a symbol, or any object kept to name it, told apart by identity (same?)")
                          (param spec LIST "(echo MS FB WET), (reverb SIZE DECAY WET), (phase LEAST-MS MOST-MS PERIOD-MS FB WET), (chorus VOICES MS DEPTH-MS PERIOD-MS WET), (drive GAIN WET), (crush BITS HZ), (sweep LOW-HZ HIGH-HZ PERIOD-MS RES), (limit CEILING RELEASE-MS) or (convolve WAVE WET [MS]); nil to take it off"))
      (doc "Put an effect over everything the mixer renders, by name: a new name runs after the effects already there, a name already there is changed in its place, and nil takes it off. An echo is the mix delayed by MS, FB percent fed back and WET percent added, each repeat duller. A reverb is a room: four combs at SIZE percent of a middling room's lengths, DECAY percent fed back (up to 98), through two all-passes, WET percent added. A phase sweeps a short delay from LEAST-MS to MOST-MS and back every PERIOD-MS, FB percent fed back and WET percent added, each -95 to 95 and -100 to 100: a phaser at a millisecond or two, a flanger at more. A chorus is VOICES (1 to 4) copies of the mix, each delayed MS swept DEPTH-MS either way every PERIOD-MS, a share of the period apart, WET percent added. A drive takes the mix up GAIN percent and rounds it off, a quiet sound as it was and a loud one saturated, WET percent of the change kept. A crush keeps BITS of each sample's 16 and holds it HZ times a second, 0 for every frame. A sweep is a resonant low-pass swept from LOW-HZ up to HIGH-HZ and back every PERIOD-MS, RES 0 to 100 its resonance: an auto-wah. A limit holds the mix under CEILING percent of full scale, taking its gain down at once and back over RELEASE-MS. A convolve is the mix convolved with the first MS (default 2000) of the sample WAVE, made by sample!, as an impulse response: a recorded room, plate or spring, both channels through it, WET percent of the impulse's energy added, so a lone click gives back the dry sound at WET; the sample is read frame for frame whatever its rate, and the mixer's block must be a power of two. Changing a convolve remakes it, and what was ringing stops. A change that keeps an effect's kind and its lines' lengths keeps what is ringing in them. An effect put again as it is, as a tracker does at each song it takes, is left as it is; a convolve keeps the impulse it was made from, so a sample made again under its name is heard once the convolve is changed or taken off and put back."
        (returns VECTOR "The mixer")
        (sample "(Mixer effect! m (lit room) (list (lit reverb) 120 80 30))" "m"))
      (%effect! m name spec))

    (method effects (self (param m VECTOR "A mixer"))
      (doc "The effects over the mix, in the order they run: each its name, nil for an echo! one, and the spec it was made from."
        (returns LIST "((NAME . SPEC) ...)")
        (sample "(Mixer effects m)" "((room reverb 120 80 30))"))
      (List map (fn (_ e) (pair (%get e %e-name) (%get e %e-spec))) (%get m %m-effects)))

    (method pitch! (self (param m VECTOR "A mixer")
                         (param cents INTEGER "Cents from each voice's own pitch, below 0 flatter; 1200 an octave"))
      (doc "Move every voice, those playing and those to come, CENTS from its own pitch: a whole song played higher or lower."
        (returns VECTOR "The mixer")
        (sample "(Mixer pitch! m -300)" "m"))
      (%pitch! m cents))

    (method pitch (self (param m VECTOR "A mixer"))
      (doc "The cents every voice is moved from its own pitch."
        (returns INTEGER "Cents")
        (sample "(Mixer pitch m)" "0"))
      (%get m %m-pitch))

    (method cut! (self (param m VECTOR "A mixer")
                       (param pct INTEGER "1 to 100: percent of each voice's own low-pass, 100 as it is"))
      (doc "Close every voice's low-pass, those playing and those to come, to PCT percent of its own: the whole mix duller, as through a wall."
        (returns VECTOR "The mixer")
        (sample "(Mixer cut! m 30)" "m"))
      (%cut! m pct))

    (method cut (self (param m VECTOR "A mixer"))
      (doc "The percent of its own low-pass every voice is played through."
        (returns INTEGER "1 to 100")
        (sample "(Mixer cut m)" "100"))
      (%get m %m-cut))

    (method gain! (self (param m VECTOR "A mixer")
                        (param pct INTEGER "Percent of full scale, 0 for silence"))
      (doc "Set the gain the mix is written out at, after its effects."
        (returns VECTOR "The mixer")
        (sample "(Mixer gain! m 70)" "m"))
      (%put! m %m-gain (int/ (int* pct 256) 100))
      m)

    (method block! (self (param m VECTOR "A mixer"))
      (doc "Render the next block: its frames, the block's frame count times 4 bytes of a region the next block! writes again, left then right a frame, signed 16-bit little-endian."
        (returns STRING "The region; its first 4 x BLOCK bytes are the frames")
        (sample "(Sdl audio-put! s (Mixer block! m) 2048)" "2048"))
      (%block! m))

    (method clock (self (param m VECTOR "A mixer"))
      (doc "Frames rendered so far: the frame the next block starts at."
        (returns INTEGER "The frame")
        (sample "(Mixer clock m)" "0"))
      (%get m %m-clock))

    (method rate (self (param m VECTOR "A mixer"))
      (doc "The mixer's frames a second."
        (returns INTEGER "The rate")
        (sample "(Mixer rate m)" "44100"))
      (%get m %m-rate))

    (method playing (self (param m VECTOR "A mixer"))
      (doc "How many voices are playing or waiting to start."
        (returns INTEGER "The count")
        (sample "(Mixer playing m)" "0"))
      (List length (%get m %m-voices)))

    (method render (self (param rate INTEGER "Frames a second")
                         (param specs LIST "Voices, as play! takes them")
                         (param echoes LIST "Each (MS FB WET), as echo! takes them; () for none"))
      (doc "A sound rendered alone, from its start until its last voice and its echoes have died away, ready to queue whole on a stream: a sound effect made once and played many times."
        (returns PAIR "(REGION . BYTES): BYTES of stereo frames from the region's start")
        (sample "(Mixer render 44100 (list (list (list (lit hz) 220))) ())" "(region . 36864)"))
      (%render rate specs echoes))

    (method wave (self (param name SYMBOL "sine, square, triangle, saw, inverse-saw, pulse, noise, metal, or a name given to wave!, shape!, cycle! or sample!"))
      (doc "A wave table: one cycle of the wave, or for noise 32768 random words, read by a voice at its pitch. square is high for half the cycle; triangle rises and falls; saw rises and drops, inverse-saw falls and leaps; pulse is the saw's table, played at a width (see play!); metal is 127 steps of noise repeating, a ring at the note's pitch. This is the wave as drawn, every harmonic in it; a voice reads it with only the harmonics below half its frame rate at the highest pitch it reaches, from a table made for that octave the first time it is needed, so none folds back as a tone off the note's series (noise and metal are read as they are). A sample's table is its frames, then two zero words, and its SHIFT is nil: a voice reads it by frame. Raises a label 'value for a name with no wave."
        (returns LIST "(REGION ADDRESS SHIFT): a voice's phase shifted right by SHIFT is the word to read")
        (example "(List ref 2 (Mixer wave (lit noise)))" "17")
        (example "(List ref 2 (Mixer wave (lit square)))" "21")
        (example "(List ref 2 (Mixer wave (lit metal)))" "25"))
      ((fn (_ w) (list (List ref 0 w) (List ref 1 w) (List ref 2 w))) (%wave name)))

    (method shape! (self (param name SYMBOL "The wave's name")
                         (param points LIST "Each (POSITION LEVEL): positions from 0, never falling, the last the cycle's end, any scale; levels -100 to 100 percent of full scale"))
      (doc "Make a wave drawn as straight lines between POINTS, for voices to name: two points at one position are a jump, and the end jumps back to the start's level. ((0 100) (1 100) (1 -100) (2 -100)) is the square; ((0 0) (1 100) (3 -100) (4 0)) the triangle. Raises a label 'value for points out of order or range."
        (returns SYMBOL "NAME")
        (example "(Mixer shape! (lit stair) (list (list 0 100) (list 1 100) (list 1 0) (list 2 0) (list 2 -100) (list 3 -100)))" "'stair"))
      (%wave-put! name (%shape-wave points))
      name)

    (method sample! (self (param name SYMBOL "The sample's name")
                          (param pcm STRING "The sound: FRAMES signed 16-bit little-endian samples, one channel, as (Wav decode) answers it")
                          (param frames INTEGER "The frames in PCM, 1 or more")
                          (param rate INTEGER "PCM's frames a second")
                          (param root ANY "The pitch PCM sounds at RATE: a note's name, such as \"C4\", or hertz")
                          . (param loop INTEGER "START, then END: the frames from START up to END repeat; default none"))
      (doc "Make a sample, for voices to name as they name a wave: the recorded sound played at the voice's pitch, faster for a higher note than ROOT and slower for a lower one, read between its frames. Without a loop it plays once and the voice ends with it, its level held at the envelope's first unless the voice gives an envelope; with a loop it plays to END, then from START to END again until the envelope ends. A width is not used. It is played as it was recorded, not band-limited, so a note far above ROOT can fold its highest harmonics back. Raises a label 'value for a rate, root or loop out of range."
        (returns SYMBOL "NAME")
        (example "(do (import x/codec/bytes) (Mixer sample! (lit click) (first (Bytes of-hex \"ff7f00800000\")) 3 8000 \"C4\"))" "'click"))
      (%wave-put! name (%sample-wave pcm frames rate root (if (null? loop) () (list (first loop) (first (rest loop))))))
      name)

    (method cycle! (self (param name SYMBOL "The wave's name")
                         (param pcm STRING "One cycle of a wave: FRAMES signed 16-bit little-endian samples, one channel, as (Wav decode) answers it")
                         (param frames INTEGER "The frames in the cycle, 3 or more"))
      (doc "Make a wave of one recorded cycle, for voices to name: the cycle read at the voice's pitch, as the wave of shape! or wave! is, whatever its length. It is drawn as 2048 words, about 0, and played band-limited from its harmonics, which come from a Fourier transform of the cycle at its own length; it holds none past half its frames. Raises a label 'value for fewer than 3 frames."
        (returns SYMBOL "NAME")
        (example "(do (import x/codec/bytes) (Mixer cycle! (lit blip) (first (Bytes of-hex \"ff7f00800000\")) 3))" "'blip"))
      (%wave-put! name (%cycle-wave pcm frames))
      name)

    (method wave! (self (param name SYMBOL "The wave's name")
                        (param amps LIST "Each harmonic's amplitude, from the fundamental: integers, any scale, negative inverted"))
      (doc "Make a wave of harmonics, for voices to name: a sine at each multiple of the pitch, weighted by AMPS and scaled so the sum never passes the sine's peak. (1) is the sine; (4 0 1) a hollow organ; (6 3 2 1) a soft saw."
        (returns SYMBOL "NAME")
        (example "(Mixer wave! (lit hollow) (list 4 0 1))" "'hollow"))
      (%wave-put! name (%harmonic-wave amps))
      name)

    (method semitone (self (param name STRING "A note's name, such as \"A4\", \"F#2\" or \"Bb3\""))
      (doc "A note as semitones above C0: the difference of two is the interval between them. Raises a label 'value for a name that is no note."
        (returns INTEGER "Semitones")
        (example "(list (Mixer semitone \"C4\") (Mixer semitone \"A4\") (Mixer semitone \"Bb3\"))" "(48 57 46)"))
      (%note-semi name))

    (method step (self (param pitch ANY "A note's name, such as \"A4\" or \"F#2\", or hertz")
                       (param rate INTEGER "Frames a second"))
      (doc "The phase a frame a voice steps at for PITCH: 2^32 is a whole cycle."
        (returns INTEGER "The step")
        (example "(Mixer step \"A4\" 44100)" "42852281"))
      (%step (%pitch-mhz pitch) rate))

    (method jit! (self)
      (doc "Build and adopt the compiled loops (JIT; ARM64 and x86-64 backends) now, if they agree with the pure-x loops. Idempotent. Answers #t when they are in use: the pure-x loops make the same frames, but far too slowly to keep a stream playing."
        (returns BOOL "#t when the compiled loops are in use")
        (sample "(Mixer jit!)" "#t"))
      (%jit-try!))))

(doc (provide x/audio/mixer Mixer)
  "Sound synthesised and mixed in x: wave tables, voices with envelopes, pitch slides, low-pass and pan, effects over the mix (echoes, a reverb, a phaser, a chorus, a drive, a crush, a swept filter, a limiter, a convolution), a pitch and a cut moving every voice, and stereo signed 16-bit frames a block at a time for (Sdl audio-put!), the per-frame loops compiled and checked against pure x."
  (example "(List ref 2 (Mixer wave (lit sine)))" "21"))
