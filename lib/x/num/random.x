; random.x -- pseudo- and hardware random number generation.
; lint-known: Float Hex
; ((r float) late-binds the Float class, the str8.x precedent -- random
; takes no hard tower dependency; the method needs x/num/float loaded.)
;
; Two entropy backends behind one interface:
;
;   (Random sw)        a fast, NON-cryptographic xorshift PRNG, pure x-lang.
;   (Random sw seed)   the same, seeded -- deterministic and reproducible.
;   (Random hw)        the kernel CSPRNG, read from /dev/urandom through the
;                      filesystem (libc open/read via the Sys FFI layer, so it
;                      is portable across platforms and non-deterministic).
;
; Both backends expose the same 31-bit `(self %bits)` source, so every public
; method (int / range / choice / shuffle / ...) is written once on top of it.
;
; @copyright 2026 Jon Ruttan
; @license MIT No Attribution (MIT-0)

(module x/num/random)
(import x/sys/posix)            ; the Sys class: open-read / fd-read / close
(import x/type/list)            ; the List class: fold / ref / length
(import x/type/vector)          ; Vector from-list / ref / set! (Fisher-Yates)

(def %urandom-path "/dev/urandom")
(def %rand-mask 2147483647)     ; 2^31 - 1: keep every RESULT in [0, 2^31)
; The register's 32 bits and the seed are spelled in hex, the word's bits:
; on a 4-byte word they fill it, where a decimal past 2^31 does not fit.
(def %rand-mask32 0xFFFFFFFF)   ; the xorshift REGISTER stays 32-bit
(def %rand-default-seed 0x92D68CA2) ; 2463534242, a nonzero xorshift seed (Marsaglia)
; Cached int prim (#335): ambient % routes through the tower's op
; dispatch per draw; every operand here is int by construction.
; The xorshift's own operations are int prims for the same reason.
(import x/core/doors int% int& int^ int<< int>>)

; The two constants of (r float), floats: 2^22 and 2^53.  Made the first
; time a float is drawn and kept, since Float is late-bound and making a
; float from an integer costs more than the arithmetic it is for.
(def %rand-float-parts (pair () ()))

(def-class Random ()
  (doc "A source of random integers with a pluggable entropy backend."
    (note "Make one with `(Random sw)` / `(Random sw seed)` for the software
           PRNG, or `(Random hw)` for the kernel CSPRNG. The software stream is
           NOT cryptographically secure.")
    (example "(let ((r (Random sw 42))) (r int 6))" "0")
    (see sw) (see hw) (see int) (see shuffle))

  (label 'sw)         ; 'sw -> xorshift PRNG,  'hw -> /dev/urandom
  (state 0x92D68CA2)  ; xorshift register (sw only); must stay nonzero
  (fd ())             ; cached /dev/urandom fd (hw only); opened on first use

  (static
    (method sw (self . opt)
      (doc "A software xorshift PRNG. Deterministic; pass a seed for a
            reproducible stream."
        (param opt INTEGER "Optional (seed) -- a nonzero integer seed")
        (returns Random "A software RNG")
        (sample "(Random sw 42)" "a seeded, reproducible PRNG"))
      (let ((r (new-from self (list 'label 'sw))))
        (if (pair? opt) (r seed! (first opt)))
        r))

    (method hw (self)
      (doc "A hardware RNG reading the kernel CSPRNG from /dev/urandom."
        (returns Random "A hardware RNG")
        (sample "(Random hw)" "a /dev/urandom-backed source"))
      (new-from self (list 'label 'hw))))

  ; --- seeding (software only) --------------------------------------------
  (method seed! (self n)
    (doc "Reseed the software PRNG. A zero seed is replaced -- xorshift needs a
          nonzero state."
      (param n INTEGER "Seed value")
      (returns Random "self, for chaining")
      (example "(((Random sw 1) seed! 7) int 1000)" "583")
      (example "(= (((Random sw 1) seed! 7) int 1000) ((Random sw 7) int 1000))" "#t"))
    (set-field! 'state (if (= n 0) %rand-default-seed (& n %rand-mask32)))
    self)

  ; --- the entropy source -------------------------------------------------
  ; 31 random bits in [0, 2^31). Both backends yield the same range so every
  ; method below is backend-agnostic. Private (% prefix); dispatched per call.
  (method %bits (self)
    (if (eq? (field 'label) 'hw) (self %hw-bits) (self %sw-bits)))

  ; 32-bit xorshift (Marsaglia 13/17/5). The REGISTER keeps the full 32 bits
  ; (the triple's period/quality analysis assumes a 32-bit state -- the old
  ; 31-bit-masked register was an unanalyzed variant); only the RESULT is
  ; masked to 31 bits so every backend yields the same [0, 2^31) range.
  ; The right shift is masked to the 15 bits it keeps: >> is arithmetic,
  ; and on a 4-byte word a register with its top bit set reads negative.
  (method %sw-bits (self)
    (let ((s0 (field 'state)))
      (let ((s1 (int& (int^ s0 (int<< s0 13)) %rand-mask32)))
        (let ((s2 (int^ s1 (int& (int>> s1 17) 32767))))
          (let ((s3 (int& (int^ s2 (int<< s2 5)) %rand-mask32)))
            (set-field! 'state s3)
            (int& s3 %rand-mask))))))

  ; Four bytes from /dev/urandom packed big-endian, masked to 31 bits. The fd is
  ; opened once and cached on the instance (see %fd).
  (method %hw-bits (self)
    (& (List fold (fn (_ acc b) (+ (* acc 256) b)) 0 (Sys fd-read (self %fd) 4))
       %rand-mask))

  ; Lazily open and cache the /dev/urandom descriptor.
  (method %fd (self)
    (let ((fd (field 'fd)))
      (if (null? fd)
        (let ((opened (Sys open-read %urandom-path)))
          (set-field! 'fd opened)
          opened)
        fd)))

  ; --- public API ---------------------------------------------------------
  (method int (self n)
    (doc "A random integer in [0, n), uniform via rejection sampling."
      (param n INTEGER "Exclusive upper bound (must be > 0)")
      (returns INTEGER "A value in [0, n)")
      (example "((Random sw 1) int 6)" "3"))
    ; (% bits n) alone is BIASED whenever n does not divide 2^31 (low values
    ; come up once more often); redraw above the largest exact multiple of n.
    ; An n below 1 has nothing to draw, and 0 would reach int% as the
    ; divisor: x86 traps, and arm64 answers a limit of 0 that no draw is
    ; under, so the loop never ends.  An empty range, or a between with its
    ; bounds reversed, arrives here as one of these.  The last draw kept is
    ; 2^31 - 1 less 2^31 mod n, worked from 2^31 - 1 so it fits a 4-byte
    ; word, where 2^31 does not.
    (if (< n 1) (Err raise 'value "Random int: n must be > 0" n)
      (let ((top (- %rand-mask (int% (+ (int% %rand-mask n) 1) n))))
        (let go ((b (self %bits)))
          (if (<= b top) (int% b n) (go (self %bits)))))))

  (method range (self lo hi)
    (doc "A random integer in `[lo, hi)` -- exclusive upper bound; `between` is
          the inclusive twin. The name carries the bound contract."
      (param lo INTEGER "Inclusive lower bound")
      (param hi INTEGER "Exclusive upper bound")
      (returns INTEGER "A value in [lo, hi)")
      (example "((Random sw 42) range 10 20)" "12"))
    (+ lo (self int (- hi lo))))

  (method between (self lo hi)
    (doc "A random integer in `[lo, hi]` -- both ends inclusive; `range` is the
          exclusive twin. The name carries the bound contract."
      (param lo INTEGER "Inclusive lower bound")
      (param hi INTEGER "Inclusive upper bound")
      (returns INTEGER "A value in [lo, hi]")
      (example "((Random sw 42) between 1 6)" "1"))
    (+ lo (self int (+ 1 (- hi lo)))))

  (method bool (self)
    (doc "A random boolean (a fair coin)."
      (returns BOOL "#t or #f")
      (example "((Random sw 9) bool)" "#f"))
    (= 0 (self int 2)))

  (method bytes (self n)
    (doc "A list of n random byte values (0-255)."
      (param n INTEGER "How many bytes")
      (returns LIST "n byte values")
      (example "((Random sw 3) bytes 4)" "(73 71 3 99)"))
    (let go ((i n) (acc ()))
      (if (= i 0) acc (go (- i 1) (pair (self int 256) acc)))))

  (method choice (self lst)
    (doc "A uniformly random element of a non-empty list."
      (param lst LIST "A non-empty list")
      (returns ANY "A random element")
      (example "((Random sw 5) choice (list 'a 'b 'c))" "'a"))
    (List ref (self int (List length lst)) lst))

  (method float (self)
    (doc "A uniform float in `[0.0, 1.0)` with 53-bit resolution -- two 31-bit
          draws, hi supplying 31 bits and lo's top 22 joining them, over 2^53
          (#363).

          Late-bound like every cross-class call: needs x/num/float loaded."
      (returns FLOAT "A float in [0, 1)")
      (sample "((Random sw 1) float)" "0.000125900391254041"))
    ; (Float from), the VALUE door -- the first cut used from-int, which
    ; was the raw BITS door (renamed int->bits, #357): dividing coerced
    ; bit patterns clustered every draw near [0.98, 1) instead of uniform.
    ; The 53 bits are joined in the float, where they are exact on any
    ; word: a 4-byte word holds neither hi * 2^22 nor 2^53.
    (if (null? (first %rand-float-parts))
      (let ((k (Float from 4194304)))
        (%set-first! %rand-float-parts k)
        (%set-rest! %rand-float-parts (Float * (Float * (Float from 32768) (Float from 65536)) k)))
      ())
    (let ((hi (self %bits)) (lo (self %bits)))
      (Float / (Float + (Float * (Float from hi) (first %rand-float-parts)) (Float from (int>> lo 9)))
               (rest %rand-float-parts))))

  (method uuid (self)
    (doc "A random version-4 UUID string from this source -- 16 bytes with the
          version (byte 6) and IETF-variant (byte 8) bits set, rendered
          8-4-4-4-12 lowercase hex (#375).

          A seeded software source yields reproducible UUIDs (tests);
          `(Random hw)` yields real ones. Late-bound: needs x/codec/hex loaded."
      (returns STRING "\"xxxxxxxx-xxxx-4xxx-yxxx-xxxxxxxxxxxx\"")
      (sample "((Random hw) uuid)" "\"9f8b2c41-7d0a-4e3f-9b12-c04d55a1b7e2\""))
    (def fixed
      (let go ((l (self bytes 16)) (i 0) (acc ()))
        (match
          ((null? l) (%reverse acc))
          (#t (go (rest l) (+ i 1)
                  (pair (match
                          ((= i 6) (| 64 (& (first l) 15)))
                          ((= i 8) (| 128 (& (first l) 63)))
                          (#t (first l)))
                        acc))))))
    (def h (Hex encode-bytes fixed))
    ; (Str8 sub start LEN s) -- length, not end offset
    (Str8 append (Str8 sub 0 8 h) "-" (Str8 sub 8 4 h) "-"
                 (Str8 sub 12 4 h) "-" (Str8 sub 16 4 h) "-"
                 (Str8 sub 20 12 h)))

  (method sample (self k lst)
    (doc "k distinct elements of lst, uniformly, in random order -- a shuffled
          prefix (#363). Raises a label `'value` when k exceeds the population."
      (param k INTEGER "How many to draw")
      (param lst LIST "The population")
      (returns LIST "k distinct elements")
      (sample "((Random sw 5) sample 2 (list 1 2 3 4))" "(1 3)"))
    (when (> k (List length lst))
      (Err raise 'value "Random sample: k exceeds the population" k))
    (List take k (self shuffle lst)))

  (method shuffle (self lst)
    (doc "A new list holding the elements of lst in random order (Fisher-Yates)."
      (param lst LIST "A list")
      (returns LIST "A randomly ordered copy")
      (example "((Random sw 5) shuffle (list 1 2 3))" "(3 2 1)"))
    ; Fisher-Yates over a vector copy -- O(n), unblocked by (Vector set!)
    ; (the old selection shuffle was O(n^2) for want of exactly that).
    (def v (Vector from-list lst))
    (let go ((i (- (Vector length v) 1)))
      (if (< i 1) ()
        (let ((j (self int (+ i 1))))
          (let ((tmp (Vector ref i v)))
            (do (Vector set! i (Vector ref j v) v)
                (Vector set! j tmp v)
                (go (- i 1)))))))
    (Vector ->list v)))

(doc (provide x/num/random Random)
  (note "Two backends behind one interface: `(Random sw [seed])` software,
         `(Random hw)` kernel. The software stream is not cryptographically
         secure.")
  (example "(let ((r (Random sw 42))) (list (r int 6) (r int 6) (r int 6)))" "(0 2 3)")
  "Pseudo- and hardware random number generation.")
