; asm.x -- Data-driven assembler: JIT machine code generation
(import x/core/list)
; The buffers, the relocation records and the relocator, the facts about the
; function produced last, and the slots the compiler fills: what a function's
; bytes need once they exist.  The byte cache loads that file alone; this one,
; the operands, the emitters and the backend's opcode table, comes with the
; compiler.
(import x/tool/asm-code)

; Fetch the string prims from the catalogue (ns `str` is de-registered, R5).
(import x/core/doors int+ int- int* int< int= int& int| int<< int>> obj-ref obj-set! ptr-set! str->sym str-append type-of)

(import x/type/str)

; --- Operand constructors ---
(def reg   (fn (_ n)        (list 'reg n)))
(def imm   (fn (_ v)        (list 'imm v)))
; A mem base may be a raw register NUMBER or a (reg n) OPERAND -- the
; alias form carries each backend's register mapping (x8 is r10 on
; x86-64), which retires the (mem x0 off)-vs-(mem 0 off) trap:
; both spellings now mean the same thing.
(def mem   (fn (_ base off) (list 'mem (if (pair? base) (first (rest base)) base) off)))
(def label (fn (_ name)     (list 'label name)))

; The emit path below works on the integer doors.  The generic + - * and the
; bit operators check their operands' types on every call, and + - * test for
; overflow as well once the numeric tower has loaded; every operand here is a
; position in a buffer, a field of an opcode descriptor this assembler wrote,
; or an operand's value.  The doors do not look at what they are handed, so
; an operand's value is tested once where it enters: a machine integer goes
; on as it is, and anything else goes through the generic &, which answers a
; character's code and refuses the rest.

(def %op-type  (fn (_ op) (first op)))
(def %op-value (fn (_ op) (first (rest op))))

; Operand signature: (reg _) -> r, (imm _) -> i, (mem _ _) -> m, (label _) -> l
(def %op-sig
  (fn (_ op)
    (def t (first op))
    (match
      ((eq? t 'reg) "r")
      ((eq? t 'imm) "i")
      ((eq? t 'mem) "m")
      (#t "l"))))

; This file's emit path is the assembler's inner loop: every instruction
; of every compiled function goes through it, and a GENERATED body runs
; to thousands of instructions.  Class-dispatched helpers cost roughly
; 200us a call here against 11-26us for the identical work on raw prims
; -- (Assoc entry) measured at 226us against a hand-rolled walk over the
; same list at 26us, so ~90% of it is dispatch, not lookup.  Hence the
; raw walk below.  Same lesson as the digest's Vector access (#123): in
; a hot pure-x loop the scaffolding is the cost, not the work.
(def %asm-assq
  (fn (self k xs)
    (if (null? xs) ()
      (if (eq? (first (first xs)) k) (first xs) (self k (rest xs))))))

; A small integer key for the operand combination: base-5 digits, seeded at 1
; so leading operands stay significant.
(def %op-code
  (fn (_ op)
    (def t (first op))
    (match
      ((eq? t 'reg) 1)
      ((eq? t 'imm) 2)
      ((eq? t 'mem) 3)
      (#t 4))))
(def %args-key
  (fn (self args acc)
    (if (null? args) acc
      (self (rest args) (int+ (int* acc 5) (%op-code (first args)))))))

; Signature symbols are built ONCE per distinct operand combination.  The old
; path appended a fresh string per operand and interned the result on
; EVERY emit; the whole instruction set uses a handful of combinations, so the
; second and later emits of each combination now cost a walk over that handful.
(def %sig-cache ())
(def %asm-sig-intern
  (fn (_ k args)
    (def sym (str->sym
      (%fold (fn (_ acc op) (str-append acc (%op-sig op))) "" args)))
    (set! %sig-cache (pair (pair k sym) %sig-cache))
    sym))
(def %args-sig
  (fn (_ args)
    (def k (%args-key args 1))
    (def hit (%asm-assq k %sig-cache))
    (if (null? hit) (%asm-sig-intern k args) (rest hit))))

; --- Buffer byte emitters ---
(def %emit-u8!
  (fn (_ asm byte)
    (def pos (obj-ref asm 1))
    ; The buffer is ONE mmap'd region and nothing checked it: emitting
    ; past the capacity wrote into whatever followed the mapping and
    ; died with a segfault somewhere unrelated.  A function that
    ; outgrows its buffer has to say so instead.
    (if (int< pos (obj-ref asm 2)) ()
      (Err raise 'state "asm: code buffer full (raise the asm-new capacity)" ()))
    (ptr-set! (obj-ref asm 0) pos (& byte 255) 1)
    (obj-set! asm 1 (int+ pos 1))))

; A whole instruction at a time.  Going through %emit-u8! four times
; re-read the position, the capacity and the buffer pointer, and wrote
; the position back, for EVERY byte -- twenty prim calls to store four.
; The bookkeeping is done once here and the four stores share it, which
; is the bulk of what an emit costs once the encoder stops dispatching.
;
; The bound is checked ONCE, against the last byte of the word, so a
; word that would straddle the end still raises before anything is
; written -- a stricter guarantee than the per-byte check it replaces,
; which could write a partial instruction and then raise.
(def %emit-u32-le!
  (fn (_ asm given)
    (def val (if (eq? (type-of given) (type-of 0)) given (& given -1)))
    (def pos (obj-ref asm 1))
    (if (int< (int+ pos 3) (obj-ref asm 2)) ()
      (Err raise 'state "asm: code buffer full (raise the asm-new capacity)" ()))
    (def buf (obj-ref asm 0))
    (ptr-set! buf pos                 (int& val 255) 1)
    (ptr-set! buf (int+ pos 1) (int& (int>> val 8) 255) 1)
    (ptr-set! buf (int+ pos 2) (int& (int>> val 16) 255) 1)
    (ptr-set! buf (int+ pos 3) (int& (int>> val 24) 255) 1)
    (obj-set! asm 1 (int+ pos 4))))

; A LIST of bytes in one call: single capacity check against the last
; byte, one position update.  The x86-64 backend's variable-length
; instructions emit through this -- per-BYTE %emit-u8! calls cost an
; interpreted call each (the #196 lesson: the scaffolding is the cost),
; and a 7-byte instruction was paying seven of them plus seven capacity
; checks and position writes.
(def %emit-bytes!
  (fn (_ asm bytes)
    (def n ((fn (self k xs) (if (null? xs) k (self (int+ k 1) (rest xs)))) 0 bytes))
    (def pos (obj-ref asm 1))
    (if (int< (int+ pos (int- n 1)) (obj-ref asm 2)) ()
      (Err raise 'state "asm: code buffer full (raise the asm-new capacity)" ()))
    (def buf (obj-ref asm 0))
    ((fn (self p xs)
       (if (null? xs) ()
         (do (def b (first xs))
             (ptr-set! buf p (int& (if (eq? (type-of b) (type-of 0)) b (& b -1)) 255) 1)
             (self (int+ p 1) (rest xs))))) pos bytes)
    (obj-set! asm 1 (int+ pos n))))

(def %emit-u64-le!
  (fn (_ asm val)
    (%emit-u32-le! asm (& val 0xFFFFFFFF))
    (%emit-u32-le! asm (>> val 32))))


(def asm-emit!
  (fn (_ asm mnemonic . args)
    (def arch (obj-ref asm 5))
    (if (null? arch) (Err raise 'state "asm: no assembler backend for this platform" ()))
    (def entry (%asm-assq mnemonic (first arch)))
    (if (null? entry) (Err raise 'value (Str append "asm: unknown mnemonic: " (symbol->str mnemonic)) ()))
    ; Match operand signature
    (def sig (if (null? args) '|| (%args-sig args)))
    (def variant (%asm-assq sig (rest entry)))
    (if (null? variant)
      (Err raise 'value (Str append "asm: no variant " (symbol->str sig) " for " (symbol->str mnemonic)) ()))
    ; arch is (table encoder); the encoder is its second element.
    ((first (rest arch)) asm (rest variant) args)))

; Calling an assembler emits through it (see %asm-emit in asm-code.x).
(set! %asm-emit asm-emit!)

(def asm-label!
  (fn (_ asm name)
    (obj-set! asm 3 (pair (pair name (obj-ref asm 1)) (obj-ref asm 3)))))

(def asm-patch!
  (fn (_ asm width type label-name)
    (def offset (obj-ref asm 1))
    (obj-set! asm 4
      (pair (list offset width type label-name) (obj-ref asm 4)))))

(def asm-pos
  (fn (_ asm) (obj-ref asm 1)))

; the labels placed so far, (NAME . POSITION), newest first
(def asm-labels
  (fn (_ asm) (obj-ref asm 3)))

; The patch at OFFSET in the code at BUF-PTR -- WIDTH and TYPE as
; asm-patch! took them -- resolved to TARGET, an offset in the same code,
; as the backend encodes it: what asm-finalize! does for a label, for a
; linker that places the code beside other code.  The buffer must still
; be writable.
(def asm-patch-at!
  (fn (_ buf-ptr offset width type target)
    ((List ref 2 %arch) buf-ptr offset width type target)))

; The patches that name a label the assembler has not placed, taken out of
; it, oldest first: what a linker resolves, once the code is a section
; beside others.  Each is (OFFSET WIDTH TYPE LABEL), as asm-patch! wrote
; it; what stays is what asm-finalize! then resolves.  TYPES, when given,
; names patch types taken whether their label is placed or not: a
; page-relative address (arm64-adrp, arm64-lo12) is right only where the
; buffer's page is the code's, which a linker that puts the code at an
; offset in a file cannot promise, so it resolves those itself.
(def asm-unresolved!
  (fn (_ asm . more)
    (def types (if (null? more) () (first more)))
    (def find (asm-label-finder (obj-ref asm 3)))
    (def typed?
      (fn (self t ts) (if (null? ts) #f (if (eq? t (first ts)) #t (self t (rest ts))))))
    (def go
      (fn (self ps kept taken)
        (if (null? ps) (do (obj-set! asm 4 kept) taken)
          (if (if (typed? (first (rest (rest (first ps)))) types) #t
                (null? (find (first (rest (rest (rest (first ps))))))))
            (self (rest ps) kept (pair (first ps) taken))
            (self (rest ps) (pair (first ps) kept) taken)))))
    (go (obj-ref asm 4) () ())))


; --- Load architecture ---
; import, not a path literal: resolves through the import roots so the
; backend loads in an installed tree too.  A platform with no backend loads
; none: %arch stays empty and asm-emit! refuses, which is how the probes
; ahead of every compile learn that the lane is closed there.
(match
  (%asm-arm64? (import x/tool/asm/arm64))
  (arch-x86-64? (import x/tool/asm/x86_64))
  (arch-arm? (import x/tool/asm/arm32))
  (#t ()))

; asm-emit! finds a mnemonic by walking the table from its front, once for
; every instruction, so the ones compiled code is mostly made of go first:
; the entries NAMES lists, in that order, then the rest as the backend wrote
; them.  A name the backend has no entry for is passed over.
(if (null? %arch) ()
  (%set-first! %arch
    ((fn (_ table names)
       (def in?
         (fn (self k ks) (if (null? ks) #f (if (eq? k (first ks)) #t (self k (rest ks))))))
       (def others
         (fn (self es)
           (if (null? es) ()
             (if (in? (first (first es)) names) (self (rest es))
               (pair (first es) (self (rest es)))))))
       ((fn (self ns)
          (if (null? ns) (others table)
            ((fn (_ e tail) (if (null? e) tail (pair e tail)))
             (%asm-assq (first ns) table) (self (rest ns)))))
        names))
     (first %arch)
     '(mov ldr add lslv mul str blr asrv sub b cmp and))))

(doc (def asm-backend? (fn (_) (not (null? %arch))))
  (returns BOOL "Whether this platform has an assembler backend")
  (sample "(asm-backend?)" "#t on arm64, x86-64 and 32-bit arm")
  "Whether the assembler can emit for this machine: what a module that emits code at load asks before it does, since asm-emit! refuses where there is no backend.")

(doc (provide x/asm
  asm-emit! asm-label! asm-patch! asm-pos asm-labels asm-unresolved! asm-patch-at!
  asm-backend?
  reg imm mem label)
  (example "(boolean? (asm-backend?))" "#t")
  "Data-driven assembler with JIT execution via mmap; the buffers it emits into are x/tool/asm-code's.")
