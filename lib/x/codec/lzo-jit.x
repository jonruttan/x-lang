; lzo-jit.x -- the compiled block compressor behind (Lzo jit!).
;
; Loaded lazily by x/codec/lzo, as x/codec/deflate-jit is by Deflate: this
; module pulls the JIT toolchain, and the codec must stay loadable and
; correct on a host with no JIT.  The pure-x loop in lzo.x is the reference
; and the fallback; this engine replaces it -- a block's matches found and
; its opcodes written -- and is adopted only after the blocks it writes for
; the codec's check inputs are byte for byte the reference's.  The last
; literals, the end marker and the file around the blocks stay in x.
;
; It is one compiled loop over the block: every loop in it is a self-call
; in tail position, which the compiler makes a jump.  PH says where the
; loop is:
;
;   6  at position IP: hash, the slot's candidate, a literal or a match
;   0  after a match: the end of the block, or 6
;   1  a match found at IP: the opcode of the literals before it
;   5  a length's bytes past its opcode: T left, then NEXT
;   2  the literals copied, K the next to copy
;   3  the match extended, K bytes agreed
;   4  the match's opcode
;   8  its distance
;
; Its scratch (words): the input's address and length, the output's
; address, the dictionary's (words holding a position plus one, 0 for
; none), the dictionary's mask, where matching stops, where the literals
; not yet written start, then the slot, the candidate, a count, the
; distance, the position after the match, and where a length's bytes go on
; to.  Answers the bytes written; the literals' start is read from II.
(module x/codec/lzo-jit)

(import x/tool/compile compile-asm)

(import x/core/doors ptr->int ptr-ref-word ptr-set-word! str->ptr str-make)

(def %IN 0) (def %N 1) (def %OUT 2) (def %DICT 3) (def %MASK 4) (def %IPEND 5)
(def %II 6) (def %D 7) (def %MP 8) (def %T 9) (def %OFF 10) (def %E 11)
(def %NEXT 12) (def %WORDS 16)

; --- expression builders (generation time) ---
(def %M (fn (_ k) (list '%mem-ref 'a k)))
(def %S (fn (_ k v) (list '%mem-set! 'a k v)))
(def %B (fn (_ at) (list '%mem-byte-ref-at (%M %IN) at)))
(def %O (fn (_ at) (list '%mem-byte-ref-at (%M %OUT) at)))
(def %O! (fn (_ at v) (list '%mem-byte-set-at! (%M %OUT) at (list '& v 255))))
(def %go (fn (_ ph ip op k) (list 'self 'a ph ip op k)))

; D_INDEX1 of the four bytes at ip, and D_INDEX2 of a slot.
(def %lj-index1
  ((fn (_ x) (list '& (list '>> (list '+ (list '<< x 5) x) 5) (%M %MASK)))
   (list '^ (list '<< (list '^ (list '<< (list '^ (list '<< (%B '(+ ip 3)) 6) (%B '(+ ip 2))) 5)
                                (%B '(+ ip 1)))
                    5)
         (%B 'ip))))

(def %lj-index2
  (list '^ (list '& (%M %D) (list '& (%M %MASK) 2047))
           (list '| (list '+ (list '>> (%M %MASK) 1) 1) 31)))

; The slot's candidate: its position, -1 for none.
(def %lj-probe (%S %MP (list '- (list '%mem-ref-at (%M %DICT) (%M %D)) 1)))

; A candidate before ip and at most 48KB back, and one worth trying:
; within 2KB, or its fourth byte agrees.
(def %lj-near?
  (list 'if (list '>= (%M %MP) 0)
    (list 'if (list '< (%M %MP) 'ip) (list '< (list '- 'ip (%M %MP)) 49152) 0)
    0))

(def %lj-try?
  (list 'or (list '<= (list '- 'ip (%M %MP)) 2048)
            (list '= (%B (list '+ (%M %MP) 3)) (%B '(+ ip 3)))))

(def %lj-enter (list '%mem-set-at! (%M %DICT) (%M %D) '(+ ip 1)))

(def %lj-literal
  (list 'do
    %lj-enter
    (list 'if (list '>= '(+ ip 1) (%M %IPEND)) 'op (%go 6 '(+ ip 1) 'op 0))))

(def %lj-three?
  (list 'if (list '= (%B (%M %MP)) (%B 'ip))
    (list 'if (list '= (%B (list '+ (%M %MP) 1)) (%B '(+ ip 1)))
      (list '= (%B (list '+ (%M %MP) 2)) (%B '(+ ip 2)))
      0)
    0))

(def %lj-match (list 'if %lj-three? (list 'do %lj-enter (%go 1 'ip 'op 0)) %lj-literal))

(def %lj-find
  (list 'do
    (%S %D %lj-index1)
    %lj-probe
    (list 'if %lj-near?
      (list 'if %lj-try? %lj-match
        (list 'do
          (%S %D %lj-index2)
          %lj-probe
          (list 'if (list 'if %lj-near? %lj-try? 0) %lj-match %lj-literal)))
      %lj-literal)))

; The literals before the match: up to three go in the opcode before
; them, up to 18 in one of their own, more as a zero and a length.
(def %lj-run
  (list 'do
    (%S %T (list '- 'ip (%M %II)))
    (list 'if (list '= (%M %T) 0) (%go 3 'ip 'op 3)
      (list 'if (list '<= (%M %T) 3)
        (list 'do (%O! '(- op 2) (list '| (%O '(- op 2)) (%M %T))) (%go 2 'ip 'op (%M %II)))
        (list 'if (list '<= (%M %T) 18)
          (list 'do (%O! 'op (list '- (%M %T) 3)) (%go 2 'ip '(+ op 1) (%M %II)))
          (list 'do
            (%O! 'op 0)
            (%S %T (list '- (%M %T) 18))
            (%S %NEXT 2)
            (%go 5 'ip '(+ op 1) 0)))))))

(def %lj-length
  (list 'if (list '> (%M %T) 255)
    (list 'do (%O! 'op 0) (%S %T (list '- (%M %T) 255)) (%go 5 'ip '(+ op 1) 0))
    (list 'do (%O! 'op (%M %T)) (%go (%M %NEXT) 'ip '(+ op 1) (%M %II)))))

(def %lj-copy
  (list 'if '(< k ip)
    (list 'do (%O! 'op (%B 'k)) (%go 2 'ip '(+ op 1) '(+ k 1)))
    (%go 3 'ip 'op 3)))

; Six more bytes are compared whatever follows, then as far as the block
; goes.
(def %lj-extend
  (list 'if (list 'if (list 'or '(< k 9) (list '< '(+ ip k) (%M %N)))
              (list '= (%B (list '+ (%M %MP) 'k)) (%B '(+ ip k)))
              0)
    (%go 3 'ip 'op '(+ k 1))
    (%go 4 'ip 'op 'k)))

; The match's opcode: k bytes OFF back.  Up to 8 bytes and 2KB back is the
; short form, whole in two bytes; else up to 16KB back from 32 and past it
; from 16, the length in the opcode or after it.
(def %lj-long
  (fn (_ marker most)
    (list 'if (list '<= 'k most)
      (list 'do (%O! 'op (list '| marker '(- k 2))) (%go 8 'ip '(+ op 1) 0))
      (list 'do
        (%O! 'op marker)
        (%S %T (list '- 'k most))
        (%S %NEXT 8)
        (%go 5 'ip '(+ op 1) 0)))))

(def %lj-code
  (list 'do
    (%S %OFF (list '- 'ip (%M %MP)))
    (%S %E '(+ ip k))
    (list 'if (list 'if '(<= k 8) (list '<= (%M %OFF) 2048) 0)
      (list 'do
        (%S %OFF (list '- (%M %OFF) 1))
        (%O! 'op (list '| '(<< (- k 1) 5) (list '<< (list '& (%M %OFF) 7) 2)))
        (%O! '(+ op 1) (list '>> (%M %OFF) 3))
        (%S %II (%M %E))
        (%go 0 (%M %E) '(+ op 2) 0))
      (list 'if (list '<= (%M %OFF) 16384)
        (list 'do (%S %OFF (list '- (%M %OFF) 1)) (%lj-long 32 33))
        (list 'do
          (%S %OFF (list '- (%M %OFF) 16384))
          (%S %D (list '| 16 (list '>> (list '& (%M %OFF) 16384) 11)))
          (%lj-long (%M %D) 9))))))

(def %lj-distance
  (list 'do
    (%O! 'op (list '<< (list '& (%M %OFF) 63) 2))
    (%O! '(+ op 1) (list '>> (%M %OFF) 6))
    (%S %II (%M %E))
    (%go 0 (%M %E) '(+ op 2) 0)))

(def %lj-expr
  (list 'fn '(self a ph ip op k)
    (list 'if '(= ph 6) %lj-find
    (list 'if '(= ph 3) %lj-extend
    (list 'if '(= ph 2) %lj-copy
    (list 'if '(= ph 0) (list 'if (list '>= 'ip (%M %IPEND)) 'op (%go 6 'ip 'op 0))
    (list 'if '(= ph 1) %lj-run
    (list 'if '(= ph 4) %lj-code
    (list 'if '(= ph 5) %lj-length
      %lj-distance)))))))))

; --- build: compile, wire a driver, and PROVE it against the reference ---
;
; check: (fn (_ steps) -> #t) -- whether a steps function writes what the
;        reference writes on the check inputs.
;
; Answers a drop-in for lzo.x's %lzo-steps-x, (fn (_ i n o d mask)) with i,
; o and d addresses, answering (OP . II).  Or raises: on a host with no
; assembler backend, a toolchain error, or any disagreement.  The caller
; guards; a raise means "stay pure-x".
(def lzo-jit-make
  (fn (_ check)
    (def %loop (compile-asm %lj-expr))
    (def %buf (str-make (* %WORDS %word-size)))
    (def %ptr (str->ptr %buf))
    (def %addr (ptr->int %ptr))
    (def %poke (fn (_ i v) (ptr-set-word! %ptr (* i %word-size) v)))
    (def %steps
      (fn (_ i n o d mask)
        (%poke %IN (ptr->int i))
        (%poke %N n)
        (%poke %OUT (ptr->int o))
        (%poke %DICT (ptr->int d))
        (%poke %MASK mask)
        (%poke %IPEND (- n 13))
        (%poke %II 0)
        (def op (%loop %addr 6 4 0 0))
        (pair op (ptr-ref-word %ptr (* %II %word-size)))))
    (if (check %steps) ()
      (Err raise (lit state) "lzo-jit: engine disagrees with the pure-x compressor" ()))
    %steps))

; The codec reaches the maker through the catalogue: it loads this module
; inside the function that builds the engine, where an import is one the
; linter cannot see.
(prim-reg! (lit lzo) (lit jit-make) lzo-jit-make)

(doc (provide x/codec/lzo-jit lzo-jit-make)
  (example "(do (import x/codec/lzo-jit) (procedure? (prim-ref (lit lzo) (lit jit-make))))" "#t")
  "The compiled block compressor behind Lzo (JIT, ARM64, x86-64 and 32-bit ARM backends); built and adopted only after writing what the pure-x compressor writes.")
