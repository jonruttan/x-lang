; tool/asm/x86_64.x -- x86-64 opcode table and encoder (a private component
; of the assembler: raw-included by tool/asm.x, not importable standalone
; -- it references (reg n) from asm.x)
;
; PARITY BACKEND.  asm-compile.x emits ONE vocabulary -- arm64 mnemonics,
; portable register names, its own three-arg call protocol -- and this
; backend lowers that vocabulary to x86-64 instead of asking the compiler
; to know two architectures.  Three seams absorb every ABI difference:
;
;   entry    the prologue ends by moving SysV's arg registers into the
;            portable model (x0 <- rdi; x1 is rsi already), so compiled
;            code sees the same machine state it sees on arm64;
;   calls    'blr marshals the portable arg registers into SysV's
;            (rdi/rsi/rdx <- x0/x1/x2) before CALL, and the return
;            lands in rax = x0 on both architectures;
;   3-adr    arm64's three-address ops lower to x86's two-address forms
;            (mov dst,src1 when they differ, then op dst,src2), and the
;            special-register constraints -- shift amounts in CL,
;            division through RAX/RDX -- are dodged by the register
;            mapping below or handled inside the lowering.

; Fetch the ptr prims from the catalogue (ns `ptr` is de-registered, R5).
(import x/core/doors int- int= int< int& int| int<< int>> ptr-set! type-of)

; The encoder works on the integer doors, as asm.x's emit path does.  The
; values a caller supplied are an operand's register number and a memory
; operand's base and displacement; %x86_64-dispatch tests them once on the
; way in, and the three functions that take an operand without going
; through it test their own.  An immediate goes to an emitter, which tests
; what it is handed.

; --- Register aliases (hardware encoding numbers) ---
(def rax (reg 0))  (def rcx (reg 1))  (def rdx (reg 2))  (def rbx (reg 3))
(def rsp (reg 4))  (def rbp (reg 5))  (def rsi (reg 6))  (def rdi (reg 7))
(def r8  (reg 8))  (def r9  (reg 9))  (def r10 (reg 10)) (def r11 (reg 11))
(def r12 (reg 12)) (def r13 (reg 13)) (def r14 (reg 14)) (def r15 (reg 15))

; --- The portable register model ---
; asm-compile.x speaks x0/x1/x2/x8/x19-x22/xzr; each lands on the x86
; register whose constraints fit its ROLE:
;   x0  -> rax   the value register; C return lands here on both arches
;   x1  -> rsi   binop right operand -- also SysV arg1, so the call
;                marshal's middle move is free; NOT rdx, which idiv
;                clobbers while x1 (the divisor) must survive sdiv
;   x2  -> rcx   scratch and shift amount -- x86 shifts only by CL, so
;                lslv/lsrv/asrv x0 x0 x2 needs no amount shuffle at all
;   x8  -> r10   call target (caller-saved, not an arg register)
;   x19 -> rbx   p_base   (callee-saved, prologue spills)
;   x20 -> r12   p_args   (callee-saved)
;   x21 -> r13   arg-list accumulator (callee-saved -- the #192 lesson)
;   x22 -> r14   reserved (callee-saved, spilled for parity)
;   x23 -> r15   callee-saved, and NOT kept by asm-prologue!: code that
;   x24 -> rbp   uses them saves and restores them itself.  rbp is the
;                prologue's frame pointer, which nothing reads back, so
;                x24 is free after the prologue too
;   xzr -> a PSEUDO register (99): x86 has no zero register, so the two
;          xzr idioms lower specially (sub d zr s -> neg; orn d zr s -> not)
(def x0  rax) (def x1  rsi) (def x2  rcx) (def x8  r10)
(def x19 rbx) (def x20 r12) (def x21 r13) (def x22 r14)
(def x23 r15) (def x24 rbp)
(def xzr (reg 99))
(def %x86-zr 99)
; d0-d7 are xmm0-xmm7 (the scalar double instructions below)
(def d0 (reg 0)) (def d1 (reg 1)) (def d2 (reg 2)) (def d3 (reg 3))
(def d4 (reg 4)) (def d5 (reg 5)) (def d6 (reg 6)) (def d7 (reg 7))

; Positional access on RAW prims -- same de-dispatch as the arm64
; encoder (#196): (List ref) costs ~226us a call against ~26us for the
; walk itself, and this encoder runs once per emitted instruction.
(def %x86-nth
  (fn (self n xs) (if (int= n 0) (first xs) (self (int- n 1) (rest xs)))))

; --- Helper: ModR/M byte ---
(def %modrm (fn (_ mod-val reg-val rm-val)
  (int| (int<< mod-val 6) (int| (int<< (int& reg-val 7) 3) (int& rm-val 7)))))

; --- Raw-byte helpers for the lowerings ---
; REX with W=1 and R/B computed from the operands -- the one thing the
; old table got wrong: its prefixes were STATIC per-descriptor, so any
; r8-r15 operand encoded as its low-3-bit shadow (r12 became rsp).
; op dst, src (reg-reg, REX.W <op> /r with reg=src, rm=dst -- the
; 0x01/0x09/0x21/0x29/0x31/0x89 store-form direction)
(def %x86-rex (fn (_ reg-val rm-val)
  (int| 72 (int| (if (int< 7 reg-val) 4 0) (if (int< 7 rm-val) 1 0)))))
(def %x86-rr!
  (fn (_ asm op src dst)
    (%emit-bytes! asm (list (%x86-rex src dst) op (%modrm 3 src dst)))))

; mov dst, src -- skipped entirely when they are the same register
(def %x86-mov!
  (fn (_ asm dst src)
    (unless (int= dst src) (%x86-rr! asm 137 src dst))))

; REX.W F7 /ext r/m64 -- the NEG/NOT/IDIV group
(def %x86-f7!
  (fn (_ asm ext rm)
    (%emit-bytes! asm (list (%x86-rex 0 rm) 247 (%modrm 3 ext rm)))))

; --- Three-address lowering ---
; arm64's op dst, src1, src2 on a two-address machine: land src1 in dst,
; then combine with src2.  The one arrangement this cannot express is
; dst==src2 with dst!=src1 (the mov clobbers src2 first); asm-compile
; never emits it, and the guard makes that a loud error instead of a
; silent miscompile if it ever does.
(def %x86-alu3!
  (fn (_ asm op dst src1 src2)
    (if (and (int= dst src2) (not (int= dst src1)))
      (Err raise 'value "x86_64: unsupported 3-address arrangement (dst==src2)" ()))
    (%x86-mov! asm dst src1)
    (%x86-rr! asm op src2 dst)))

; --- Encoder ---
; Descriptor: (prefixes opcode modrm-spec extras), or a bare SYMBOL
; naming a lowering (dispatched below), mirroring arm64's 'movz.
; prefixes: list of prefix bytes; REX-family bytes (0x40..0x4F) get
;   their R and B bits OR'd in from the actual operands, so r8-r15
;   encode correctly with the same descriptors.
; opcode: list of opcode bytes (or (opreg base-byte arg-idx))
; modrm-spec: () | (reg-arg rm-arg) | ((/ digit) rm-arg)
;   A bare number is an ARGUMENT INDEX whose register fills the reg
;   field; the Intel /digit opcode extension is spelled (/ n).
; extras: list of (label arg-idx) for immediates/displacements
;
; The mem path handles the two ModR/M escapes the compiled code can
; reach: a base whose low bits are 100 (rsp/r12) needs a SIB byte, and
; 101 (rbp/r13) has no disp-less form -- mod=00 there means RIP-relative
; -- so it takes the disp8=0 form instead.

(def %x86_64-encode
  (fn (_ asm descriptor args)
    (def prefixes  (%x86-nth 0 descriptor))
    (def opcode    (%x86-nth 1 descriptor))
    (def modrm-spec (%x86-nth 2 descriptor))
    (def extras    (%x86-nth 3 descriptor))

    ; Resolve the ModR/M operands FIRST: the REX bits depend on them.
    (def reg-src (if (null? modrm-spec) () (%x86-nth 0 modrm-spec)))
    (def reg-val
      (if (null? modrm-spec) 0
        (if (pair? reg-src)
          (%x86-nth 1 reg-src)                         ; (/ n) extension
          (%op-value (%x86-nth reg-src args)))))
    (def rm-arg (if (null? modrm-spec) () (%x86-nth (%x86-nth 1 modrm-spec) args)))
    (def rm-base (if (null? rm-arg) 0 (%op-value rm-arg)))
    (def opreg? (eq? (first opcode) 'opreg))
    (def opreg-val (if opreg? (%op-value (%x86-nth (%x86-nth 2 opcode) args)) 0))

    ; One byte LIST for prefixes + opcode + ModR/M (+SIB +disp8): a
    ; single %emit-bytes! instead of a per-byte interpreted call each --
    ; the difference between the x86 build fitting the standard
    ; allocation budget and blowing through it.  Each part is bound in
    ; this frame: a let would build a function for every instruction.

    ; prefixes, with dynamic R (modrm reg) and B (rm base / opreg)
    (def rex-bits
      (int| (if (int< 7 reg-val) 4 0)
            (if (if (int< 7 rm-base) #t (int< 7 opreg-val)) 1 0)))
    (def pfx
      ((fn (self xs)
         (if (null? xs) ()
           (do (def b (first xs))
               (pair (if (if (int< 63 b) (int< b 80) #f) (int| b rex-bits) b)
                     (self (rest xs)))))) prefixes))
    (def ops
      (if opreg?
        (list (int| (%x86-nth 1 opcode) (int& opreg-val 7)))
        opcode))
    (def tail
      (if (null? modrm-spec) ()
        (if (eq? (%op-type rm-arg) 'reg)
          (list (%modrm 3 reg-val rm-base))
          ; mem: [base+disp], with the SIB and RIP escapes handled
          (do (def disp (%x86-nth 2 rm-arg))
              (def low (int& rm-base 7))
              (def sib (if (int= low 4) (list (int| 32 low)) ()))
              (if (if (int= disp 0) (not (int= low 5)) #f)
                (pair (%modrm 0 reg-val rm-base) sib)
                (if (if (int< -129 disp) (int< disp 128) #f)
                  (%append (pair (%modrm 1 reg-val rm-base) sib)
                           (list (int& disp 255)))
                  (%append (pair (%modrm 2 reg-val rm-base) sib)
                           (list (int& disp 255)
                                 (int& (int>> disp 8) 255)
                                 (int& (int>> disp 16) 255)
                                 (int& (int>> disp 24) 255)))))))))
    (%emit-bytes! asm (%append pfx (%append ops tail)))

    ; Immediates / relocations
    (if (null? extras) ()
      (%for-each
        (fn (_ spec)
          (def label (%x86-nth 0 spec))
          (def idx  (%x86-nth 1 spec))
          (def val (%op-value (%x86-nth idx args)))
          (if (eq? label 'imm8)  (%emit-u8! asm (& val 255)))
          (if (eq? label 'imm32) (%emit-u32-le! asm val))
          (if (eq? label 'imm64) (%emit-u64-le! asm val))
          (if (eq? label 'rel32)
            (do (asm-patch! asm 4 'rel val)
                (%emit-u32-le! asm 0))))
        extras))))

; --- Lowerings (symbol-delegated from the table) ---

; alu3 lowering: (op dst src1 src2), src2 a register or an immediate.  The
; immediate form is REX.W 81 /n imm32, n being bits 5-3 of the register
; form's opcode (ADD 0x01 is /0, SUB 0x29 is /5); the mov cannot clobber
; an immediate, so every arrangement of it lowers.
(def %x86-lower-alu3
  (fn (_ asm op args)
    (def dst  (%op-value (%x86-nth 0 args)))
    (def src1 (%op-value (%x86-nth 1 args)))
    (def b    (%x86-nth 2 args))
    (def src2 (%op-value b))
    (match
      ((eq? (%op-type b) 'imm)
        (do (%x86-mov! asm dst src1)
            (%emit-bytes! asm (list (%x86-rex 0 dst) 129 (%modrm 3 (int>> op 3) dst)))
            (%emit-u32-le! asm src2)))
      ; the xzr idiom: sub d, zr, s = negate
      ((and (int= op 41) (int= src1 %x86-zr))
        (do (%x86-mov! asm dst src2)
            (%x86-f7! asm 3 dst)))               ; NEG
      (#t (%x86-alu3! asm op dst src1 src2)))))

; orn d, zr, s = bitwise NOT (the only orn arrangement the compiler emits)
(def %x86-lower-orn
  (fn (_ asm args)
    (def dst  (%op-value (%x86-nth 0 args)))
    (def src1 (%op-value (%x86-nth 1 args)))
    (def src2 (%op-value (%x86-nth 2 args)))
    (if (not (int= src1 %x86-zr))
      (Err raise 'value "x86_64: orn supported only as (orn d xzr s)" ()))
    (%x86-mov! asm dst src2)
    (%x86-f7! asm 2 dst)))                       ; NOT

; imul dst, src (0F AF /r -- reg field is the DESTINATION)
(def %x86-lower-mul
  (fn (_ asm args)
    (def dst  (%op-value (%x86-nth 0 args)))
    (def src1 (%op-value (%x86-nth 1 args)))
    (def src2 (%op-value (%x86-nth 2 args)))
    (if (and (int= dst src2) (not (int= dst src1)))
      (Err raise 'value "x86_64: unsupported 3-address arrangement (dst==src2)" ()))
    (%x86-mov! asm dst src1)
    (%emit-bytes! asm (list (%x86-rex dst src2) 15 175 (%modrm 3 dst src2)))))

; shifts: amount must be in CL.  x2 maps to rcx, so the only emitted
; arrangement (op x0 x0 x2) needs no amount move; any other amount register
; is moved in, with dst==rcx refused (the mov would clobber the amount).
(def %x86-lower-shift
  (fn (_ asm ext args)
    (def dst  (%op-value (%x86-nth 0 args)))
    (def src1 (%op-value (%x86-nth 1 args)))
    (def amt  (%op-value (%x86-nth 2 args)))
    (if (and (int= dst 1) (not (int= amt 1)))
      (Err raise 'value "x86_64: shift destination cannot be rcx" ()))
    (%x86-mov! asm 1 amt)                        ; rcx = amount
    (%x86-mov! asm dst src1)
    (%emit-bytes! asm (list (%x86-rex 0 dst) 211 (%modrm 3 ext dst))))) ; D3 /ext: by CL

; sdiv dst, src1, src2: CQO + IDIV.  src1 is always x0 (rax) as emitted;
; when the destination is elsewhere, rax is preserved around the divide
; -- the mod sequence reads x0 again after sdiv x2 x0 x1.  rdx is
; clobbered by design (nothing lives there; x1 is rsi for this reason).
(def %x86-lower-sdiv
  (fn (_ asm args)
    (def dst  (%op-value (%x86-nth 0 args)))
    (def src1 (%op-value (%x86-nth 1 args)))
    (def src2 (%op-value (%x86-nth 2 args)))
    (if (not (int= src1 0))
      (Err raise 'value "x86_64: sdiv supported only with src1 = x0" ()))
    (if (or (int= src2 0) (int= src2 2))
      (Err raise 'value "x86_64: sdiv divisor cannot be rax/rdx" ()))
    (if (int= dst 0)
      (do (%emit-bytes! asm (list 72 153))               ; CQO
          (%x86-f7! asm 7 src2))                         ; IDIV
      (do (%x86-mov! asm 11 0)                           ; r11 = rax
          (%emit-bytes! asm (list 72 153))               ; CQO
          (%x86-f7! asm 7 src2)
          (%x86-mov! asm dst 0)                          ; dst = quotient
          (%x86-mov! asm 0 11)))))                       ; rax restored

; msub d, a, b, c = c - a*b, with d==c (the only arrangement emitted); a is
; scratch afterwards, so the multiply lands in it.
(def %x86-lower-msub
  (fn (_ asm args)
    (def d (%op-value (%x86-nth 0 args)))
    (def a (%op-value (%x86-nth 1 args)))
    (def b (%op-value (%x86-nth 2 args)))
    (def c (%op-value (%x86-nth 3 args)))
    (if (not (int= d c))
      (Err raise 'value "x86_64: msub supported only as (msub d a b d)" ()))
    (%emit-bytes! asm (list (%x86-rex a b) 15 175 (%modrm 3 a b))) ; a = a*b
    (%x86-rr! asm 41 a d)))                      ; d = d - a

; cbz/cbnz: TEST reg,reg then Jcc rel32
(def %x86-lower-cb
  (fn (_ asm jcc args)
    (def r (%op-value (%x86-nth 0 args)))
    (%x86-rr! asm 133 r r)                       ; TEST r, r
    (%emit-u8! asm 15) (%emit-u8! asm jcc)
    (asm-patch! asm 4 'rel (%op-value (%x86-nth 1 args)))
    (%emit-u32-le! asm 0)))

; blr: marshal the portable arg registers into SysV and CALL.
; x1 is rsi (arg1 already); x0 -> rdi, x2 -> rdx.  The return arrives
; in rax = x0, which is the whole reason x0 maps there.
(def %x86-lower-blr
  (fn (_ asm args)
    (def tgt (%op-value (%x86-nth 0 args)))
    (%emit-bytes! asm
      (%append
        (list (%x86-rex 0 7) 137 (%modrm 3 0 7)  ; rdi = rax  (arg0)
              (%x86-rex 1 2) 137 (%modrm 3 1 2)) ; rdx = rcx  (arg2)
        (%append (if (int< 7 tgt) (list 65) ())     ; REX.B
                 (list 255 (%modrm 3 2 tgt)))))))  ; CALL r/m64 (/2)

; push/pop: 16 bytes at a time, matching arm64's pre/post-indexed pair
; slots -- SysV needs rsp % 16 == 0 at every CALL, and a compiled
; expression calls helpers at ARBITRARY push depth, so an 8-byte push
; would misalign every other call site.  [rsp] addressing needs the SIB
; escape (low bits 100).
(def %x86-lower-push
  (fn (_ asm args)
    (def given (%op-value (%x86-nth 0 args)))
    (def r (if (eq? (type-of given) (type-of 0)) given (& given -1)))
    (%emit-bytes! asm
      (list 72 131 236 16                                  ; sub rsp,16
            (%x86-rex r 0) 137 (%modrm 0 r 4) 36))))       ; mov [rsp], r
(def %x86-lower-pop
  (fn (_ asm args)
    (def given (%op-value (%x86-nth 0 args)))
    (def r (if (eq? (type-of given) (type-of 0)) given (& given -1)))
    (%emit-bytes! asm
      (list (%x86-rex r 0) 139 (%modrm 0 r 4) 36           ; mov r, [rsp]
            72 131 196 16))))                              ; add rsp,16

; --- Scalar double instructions (SSE2) ---
; The d registers are the xmm registers, one for one: SysV passes a
; double's arguments in xmm0-xmm7 and returns it in xmm0, as arm64 does in
; d0-d7.  The general operands are the portable x registers above.  Every
; form is prefix, optional REX, 0F, opcode, ModR/M; the REX is needed only
; for W (a 64-bit general operand) or an operand past 7.
;
; One lowering for all of them, (%x86-float asm KEY args), with its
; helpers bound inside it: the table names each form (sse KEY).
(def %x86-float
  (let ()
    (def arg (fn (_ args n) (%op-value (%x86-nth n args))))

    ; REX without W, or nothing when neither operand needs one.
    (def rex-opt
      (fn (_ reg-val rm-val)
        (if (if (int< 7 reg-val) #t (int< 7 rm-val))
          (list (int| 64 (int| (if (int< 7 reg-val) 4 0) (if (int< 7 rm-val) 1 0))))
          ())))

    ; PFX [REX] 0F OP /r, with reg and rm as given.  W? asks for REX.W.
    (def sse!
      (fn (_ asm pfx op w? reg-val rm-val)
        (%emit-bytes! asm
          (pair pfx
            (%append (if w? (list (%x86-rex reg-val rm-val)) (rex-opt reg-val rm-val))
                     (list 15 op (%modrm 3 reg-val rm-val)))))))

    ; SETcc into the low byte of R.  A REX is always emitted, so 4-7 name
    ; spl-dil and not ah-bh.
    (def setcc!
      (fn (_ asm cc r)
        (%emit-bytes! asm (list (int| 64 (if (int< 7 r) 1 0)) 15 cc (%modrm 3 0 r)))))

    ; MOVZX r64, r8 (REX.W 0F B6), widening the flag byte to 0 or 1.
    (def movzx8!
      (fn (_ asm r)
        (%emit-bytes! asm (list (%x86-rex r r) 15 182 (%modrm 3 r r)))))

    ; A single written by CVTSD2SS or CVTSI2SS leaves the destination's bits
    ; above it as they were, where arm64 clears them; PSLLQ then PSRLQ by 32
    ; (66 0F 73 /6 ib and /2 ib) clear bits 32-63 here.
    (def clear-high!
      (fn (_ asm d)
        (do (%emit-bytes! asm (%append (pair 102 (rex-opt 0 d)) (list 15 115 (%modrm 3 6 d) 32)))
            (%emit-bytes! asm (%append (pair 102 (rex-opt 0 d)) (list 15 115 (%modrm 3 2 d) 32))))))

    ; fadd/fsub/fmul/fdiv d, n, m: MOVAPD d, n when they differ, then the
    ; two-address F2 0F op.  The same dst==src2 refusal as the integer instructions.
    (def arith!
      (fn (_ asm op args)
        (def dst  (arg args 0))
        (def src1 (arg args 1))
        (def src2 (arg args 2))
        (if (and (int= dst src2) (not (int= dst src1)))
          (Err raise 'value "x86_64: unsupported 3-address arrangement (dst==src2)" ()))
        (unless (int= dst src1) (sse! asm 102 40 #f dst src1))     ; MOVAPD
        (sse! asm 242 op #f dst src2)))

    (fn (_ asm key args)
      (match
        ; fmov/d xmm, r64 (MOVQ 66 REX.W 0F 6E) and fmov/x r64, xmm (66 REX.W
        ; 0F 7E): both put the xmm register in the reg field.
        ((eq? key 'fmov/d) (sse! asm 102 110 #t (arg args 0) (arg args 1)))
        ((eq? key 'fmov/x) (sse! asm 102 126 #t (arg args 1) (arg args 0)))
        ((eq? key 'fadd) (arith! asm 88 args))                   ; ADDSD
        ((eq? key 'fsub) (arith! asm 92 args))                   ; SUBSD
        ((eq? key 'fmul) (arith! asm 89 args))                   ; MULSD
        ((eq? key 'fdiv) (arith! asm 94 args))                   ; DIVSD
        ; fsqrt xmm, xmm (SQRTSD F2 0F 51): one operand, so no MOVAPD.
        ((eq? key 'fsqrt) (sse! asm 242 81 #f (arg args 0) (arg args 1)))
        ; scvtf xmm, r64 (CVTSI2SD F2 REX.W 0F 2A); fcvtzs r64, xmm
        ; (CVTTSD2SI F2 REX.W 0F 2C), truncating as FCVTZS does.  Out of
        ; range, x86 answers 0x8000000000000000 where arm64 saturates.
        ((eq? key 'scvtf) (sse! asm 242 42 #t (arg args 0) (arg args 1)))
        ((eq? key 'fcvtzs) (sse! asm 242 44 #t (arg args 0) (arg args 1)))
        ; fcvt/d xmm, xmm (CVTSS2SD F3 0F 5A): the single in the low 32
        ; bits to a double.  fcvt/s xmm, xmm (CVTSD2SS F2 0F 5A) and
        ; scvtf/s xmm, r64 (CVTSI2SS F3 REX.W 0F 2A) write a single.
        ((eq? key 'fcvt/d) (sse! asm 243 90 #f (arg args 0) (arg args 1)))
        ((eq? key 'fcvt/s)
          (do (sse! asm 242 90 #f (arg args 0) (arg args 1))
              (clear-high! asm (arg args 0))))
        ((eq? key 'scvtf/s)
          (do (sse! asm 243 42 #t (arg args 0) (arg args 1))
              (clear-high! asm (arg args 0))))
        ; flt d, a, b: UCOMISD b, a sets CF and ZF from b against a, so SETA
        ; (CF=0 and ZF=0) is a < b.  An unordered compare sets both flags,
        ; so a NaN answers 0, as MI does on arm64.
        ((eq? key 'flt)
          (do (sse! asm 102 46 #f (arg args 2) (arg args 1))    ; UCOMISD
              (setcc! asm 151 (arg args 0))                      ; SETA
              (movzx8! asm (arg args 0))))
        ; feq d, a, b: equal is ZF=1 with PF=0; an unordered compare sets
        ; PF, so SETE alone would answer 1 for a NaN.  PF goes through r11,
        ; which is scratch here as it is for sdiv.
        ((eq? key 'feq)
          (let ((dst (arg args 0)))
            (if (int= dst 11)
              (Err raise 'value "x86_64: feq destination cannot be r11" ()))
            (sse! asm 102 46 #f (arg args 1) (arg args 2))      ; UCOMISD
            (setcc! asm 148 dst)                                 ; SETE
            (setcc! asm 155 11)                                  ; SETNP r11b
            (%emit-bytes! asm (list (int| 68 (if (int< 7 dst) 1 0)) 32 (%modrm 3 11 dst))) ; AND dst8, r11b
            (movzx8! asm dst)))
        (#t (Err raise 'value "x86_64: no such double form" key))))))

; --- Dispatch encoder: symbol descriptors name lowerings ---
(def %x86_64-dispatch
  ((fn (_ ints? ints)
     (fn (_ asm descriptor given)
       (def args (if (ints? given) given (ints given)))
       (match
         ; a table descriptor is a list, a lowering's name a symbol
         ((pair? descriptor)
           (if (eq? (first descriptor) 'sse)
             (%x86-float asm (first (rest descriptor)) args)
             (%x86_64-encode asm descriptor args)))
         ((eq? descriptor 'add3)  (%x86-lower-alu3 asm 1 args))
         ((eq? descriptor 'sub3)  (%x86-lower-alu3 asm 41 args))
         ((eq? descriptor 'and3)  (%x86-lower-alu3 asm 33 args))
         ((eq? descriptor 'orr3)  (%x86-lower-alu3 asm 9 args))
         ((eq? descriptor 'eor3)  (%x86-lower-alu3 asm 49 args))
         ((eq? descriptor 'orn3)  (%x86-lower-orn asm args))
         ((eq? descriptor 'mul3)  (%x86-lower-mul asm args))
         ((eq? descriptor 'lslv3) (%x86-lower-shift asm 4 args))
         ((eq? descriptor 'lsrv3) (%x86-lower-shift asm 5 args))
         ((eq? descriptor 'asrv3) (%x86-lower-shift asm 7 args))
         ((eq? descriptor 'sdiv3) (%x86-lower-sdiv asm args))
         ((eq? descriptor 'msub4) (%x86-lower-msub asm args))
         ((eq? descriptor 'cbz1)  (%x86-lower-cb asm 132 args))   ; JZ
         ((eq? descriptor 'cbnz1) (%x86-lower-cb asm 133 args))   ; JNZ
         ((eq? descriptor 'blr1)  (%x86-lower-blr asm args))
         ; adr: a label's address, LEA r64, [RIP + disp32] -- REX.W (and R
         ; for r8-r15), 8D, then ModR/M with mod 00 and rm 101 for RIP.  The
         ; displacement ends the instruction, which is where the rel32 patch
         ; measures from, as arm64's ADR measures from its own word.
         ((eq? descriptor 'adr1)
           (let ((r (%op-value (%x86-nth 0 args))))
             (%emit-bytes! asm (list (if (int< 7 r) 76 72) 141 (int| 5 (int<< (int& r 7) 3))))
             (asm-patch! asm 4 'rel (%op-value (%x86-nth 1 args)))
             (%emit-u32-le! asm 0)))
         ((eq? descriptor 'push1) (%x86-lower-push asm args))
         ((eq? descriptor 'pop1)  (%x86-lower-pop asm args))
         (#t (Err raise 'value "x86_64: no such lowering" descriptor)))))
   ; Whether every register number, base and displacement in ARGS is a
   ; machine integer, which is every call the compiler makes.
   (fn (self args)
     (if (null? args) #t
       (do (def a (first args))
           (def kind (first a))
           (if (if (eq? kind 'reg) (eq? (type-of (first (rest a))) (type-of 0))
                 (if (eq? kind 'mem)
                   (if (eq? (type-of (first (rest a))) (type-of 0))
                     (eq? (type-of (first (rest (rest a)))) (type-of 0))
                     #f)
                   #t))
             (self (rest args))
             #f))))
   ; ARGS with those values put through the generic &, which answers a
   ; character's code and refuses anything else.
   (fn (self args)
     (if (null? args) ()
       (do (def a (first args))
           (def kind (first a))
           (pair (if (eq? kind 'reg) (list 'reg (& (first (rest a)) -1))
                   (if (eq? kind 'mem)
                     (list 'mem (& (first (rest a)) -1) (& (first (rest (rest a))) -1))
                     a))
                 (self (rest args))))))))


; --- Opcode table ---
(def %x86_64-table
  (list
    ; RET
    (pair 'ret (list
      (pair '|| (list () (list 195) () ()))))   ; 0xC3

    ; NOP
    (pair 'nop (list
      (pair '|| (list () (list 144) () ()))))   ; 0x90

    ; MOV r64, r64  (REX.W 89 /r)
    (pair 'mov (list
      (pair 'rr (list
        (list 72)                ; REX.W (R/B filled dynamically)
        (list 137)               ; 0x89
        (list 1 0)               ; ModR/M: reg=arg1, rm=arg0
        ()))
      ; MOV r64, imm64 (REX.W B8+rd imm64)
      (pair 'ri (list
        (list 72)
        (list 'opreg 184 0)  ; 0xB8 + rd
        ()
        (list (list 'imm64 1))))))

    ; Three-address ALU ops: lowered (mov dst,src1; op dst,src2), src2
    ; a register (rrr) or an immediate (rri).  The two-operand rr and ri
    ; forms remain for hand-written x86 code (the asm.x86_64 specs speak
    ; native two-address style).
    (pair 'add (list
      (pair 'rrr 'add3)
      (pair 'rri 'add3)
      (pair 'rr (list
        (list 72)
        (list 1)                 ; 0x01 ADD r/m64, r64
        (list 1 0)
        ()))
      (pair 'ri (list
        (list 72)
        (list 129)               ; 0x81 /0 ADD r/m64, imm32 (two-operand)
        (list (list '/ 0) 0)
        (list (list 'imm32 1))))))
    (pair 'sub (list
      (pair 'rrr 'sub3)
      (pair 'rri 'sub3)
      (pair 'rr (list
        (list 72)
        (list 41)                ; 0x29 SUB r/m64, r64
        (list 1 0)
        ()))
      (pair 'ri (list
        (list 72)
        (list 129)               ; 0x81 /5 SUB r/m64, imm32 (two-operand)
        (list (list '/ 5) 0)
        (list (list 'imm32 1))))))
    (pair 'and (list (pair 'rrr 'and3)))
    (pair 'orr (list (pair 'rrr 'orr3)))
    (pair 'eor (list (pair 'rrr 'eor3)))
    (pair 'orn (list (pair 'rrr 'orn3)))
    (pair 'mul (list (pair 'rrr 'mul3)))
    (pair 'lslv (list (pair 'rrr 'lslv3)))
    (pair 'lsrv (list (pair 'rrr 'lsrv3)))
    (pair 'asrv (list (pair 'rrr 'asrv3)))
    (pair 'sdiv (list (pair 'rrr 'sdiv3)))
    (pair 'msub (list (pair 'rrrr 'msub4)))

    ; Loads/stores against (mem base disp), at every width.
    ; ldr/ldrb reg field = DESTINATION (8B / 0F B6 load direction);
    ; str/strb reg field = SOURCE (89 / 88 store direction).  ldrb is
    ; MOVZX -- zero-extension is the arm64 semantic the byte-width
    ; specs pin (0xFF reads 255, never -1).  The S forms are MOVSX and
    ; MOVSXD, sign-extending to all 64 bits.  The 32-bit forms drop REX.W
    ; (a plain REX still carries the R and B bits), and a 32-bit load
    ; clears the upper half as arm64's does; the 16-bit store is the 66
    ; operand-size prefix, which goes before the REX.
    (pair 'ldr (list
      (pair 'rm (list (list 72) (list 139) (list 0 1) ()))))       ; 8B /r
    (pair 'str (list
      (pair 'rm (list (list 72) (list 137) (list 0 1) ()))))       ; 89 /r
    (pair 'ldrb (list
      (pair 'rm (list (list 72) (list 15 182) (list 0 1) ()))))    ; 0F B6 /r
    (pair 'strb (list
      (pair 'rm (list (list 72) (list 136) (list 0 1) ()))))       ; 88 /r
    (pair 'ldrsb (list
      (pair 'rm (list (list 72) (list 15 190) (list 0 1) ()))))    ; 0F BE /r
    (pair 'ldrh (list
      (pair 'rm (list (list 72) (list 15 183) (list 0 1) ()))))    ; 0F B7 /r
    (pair 'ldrsh (list
      (pair 'rm (list (list 72) (list 15 191) (list 0 1) ()))))    ; 0F BF /r
    (pair 'strh (list
      (pair 'rm (list (list 102 64) (list 137) (list 0 1) ()))))   ; 66 89 /r
    (pair 'ldrw (list
      (pair 'rm (list (list 64) (list 139) (list 0 1) ()))))       ; 8B /r
    (pair 'ldrsw (list
      (pair 'rm (list (list 72) (list 99) (list 0 1) ()))))        ; 63 /r
    (pair 'strw (list
      (pair 'rm (list (list 64) (list 137) (list 0 1) ()))))       ; 89 /r

    ; CMP r64, r64 (REX.W 39 /r) -- flags from arg0 - arg1, matching
    ; arm64's operand order (cmp left right)
    (pair 'cmp (list
      (pair 'rr (list
        (list 72)
        (list 57)                ; 0x39
        (list 1 0)               ; reg=arg1, rm=arg0
        ()))
      (pair 'ri (list
        (list 72)
        (list 129)               ; 0x81
        (list (list '/ 7) 0) ; /7 = CMP
        (list (list 'imm32 1))))))

    ; JMP rel32
    (pair 'jmp (list
      (pair 'l (list () (list 233) ()           ; 0xE9
        (list (list 'rel32 0))))))

    ; B -- arm64's name for the unconditional branch; same encoding as JMP
    ; so branchy code keeps one mnemonic vocabulary across backends
    (pair 'b (list
      (pair 'l (list () (list 233) ()           ; 0xE9
        (list (list 'rel32 0))))))

    ; Conditional branches: Jcc rel32 (0F 8x). Named after arm64's B.cond
    ; so per-arch specs and generated code share mnemonics. Signed
    ; conditions (JL/JG), matching B.LT/B.GT.
    (pair 'b/eq (list
      (pair 'l (list () (list 15 132) ()        ; 0F 84 = JE
        (list (list 'rel32 0))))))
    (pair 'b/ne (list
      (pair 'l (list () (list 15 133) ()        ; 0F 85 = JNE
        (list (list 'rel32 0))))))
    (pair 'b/lt (list
      (pair 'l (list () (list 15 140) ()        ; 0F 8C = JL
        (list (list 'rel32 0))))))
    (pair 'b/ge (list
      (pair 'l (list () (list 15 141) ()        ; 0F 8D = JGE
        (list (list 'rel32 0))))))
    (pair 'b/gt (list
      (pair 'l (list () (list 15 143) ()        ; 0F 8F = JG
        (list (list 'rel32 0))))))
    (pair 'b/le (list
      (pair 'l (list () (list 15 142) ()        ; 0F 8E = JLE
        (list (list 'rel32 0))))))

    ; Zero-test branches, the indirect call, and a label's address, all
    ; lowered
    (pair 'cbz  (list (pair 'rl 'cbz1)))
    (pair 'cbnz (list (pair 'rl 'cbnz1)))
    (pair 'blr  (list (pair 'r 'blr1)))
    (pair 'adr  (list (pair 'rl 'adr1)))

    ; 16-byte stack push/pop (see the lowerings for the alignment story)
    (pair 'push (list (pair 'r 'push1)))
    (pair 'pop  (list (pair 'r 'pop1)))

    ; CALL rel32
    (pair 'call (list
      (pair 'l (list () (list 232) ()           ; 0xE8
        (list (list 'rel32 0))))))

    ; BL -- arm64's name for the call by label; same encoding as CALL, as
    ; B is JMP's, so code that calls into another object keeps the one
    ; vocabulary too
    (pair 'bl (list
      (pair 'l (list () (list 232) ()           ; 0xE8
        (list (list 'rel32 0))))))

    ; The scalar double instructions, all lowered by %x86-float
    (pair 'fmov/d (list (pair 'rr '(sse fmov/d))))
    (pair 'fmov/x (list (pair 'rr '(sse fmov/x))))
    (pair 'fadd   (list (pair 'rrr '(sse fadd))))
    (pair 'fsub   (list (pair 'rrr '(sse fsub))))
    (pair 'fmul   (list (pair 'rrr '(sse fmul))))
    (pair 'fdiv   (list (pair 'rrr '(sse fdiv))))
    (pair 'fsqrt  (list (pair 'rr '(sse fsqrt))))
    (pair 'scvtf  (list (pair 'rr '(sse scvtf))))
    (pair 'fcvtzs (list (pair 'rr '(sse fcvtzs))))
    (pair 'fcvt/d (list (pair 'rr '(sse fcvt/d))))
    (pair 'fcvt/s (list (pair 'rr '(sse fcvt/s))))
    (pair 'scvtf/s (list (pair 'rr '(sse scvtf/s))))
    (pair 'flt    (list (pair 'rrr '(sse flt))))
    (pair 'feq    (list (pair 'rrr '(sse feq))))
  ))

; asm-push!/asm-pop!: the function forms of the 'push/'pop lowerings --
; the compiler's hottest emission, one call instead of a dispatch walk.
(def asm-push! (fn (_ asm r) (%x86-lower-push asm (list r))))
(def asm-pop!  (fn (_ asm r) (%x86-lower-pop asm (list r))))

; --- Prologue/epilogue helpers ---
; Mirror arm64's asm-prologue!/asm-epilogue!: frame pointer plus four
; callee-saved registers (rbx r12 r13 r14 here, x19-x22 there). At entry
; rsp % 16 == 8 (the return address); five 8-byte pushes make it 0, and
; every push/pop mnemonic moves 16 bytes, so rsp % 16 == 0 holds at every
; CALL site (SysV requires it).
;
; The prologue's last move puts the machine in the PORTABLE entry state:
; x0 (rax) = arg0.  SysV delivers arg0 in rdi and arg1 in rsi -- and rsi
; IS x1, so only arg0 needs moving.  From here on, compiled code sees
; the same register model on both architectures.
(def asm-prologue!
  (fn (_ asm)
    (%emit-bytes! asm
      (list 85                ; push rbp
            72 137 229        ; mov rbp, rsp
            83                ; push rbx
            65 84             ; push r12
            65 85             ; push r13
            65 86             ; push r14
            72 137 248))))    ; mov rax, rdi

; The byte offset of a caller's Nth word argument (from 0) from rsp inside
; the prologue's frame: the first six travel in registers, the rest above
; the return address on entry, which the five pushes moved by 40.
(def asm-stack-arg
  (fn (_ n) (+ 48 (* 8 (- n 6)))))

; asm-frame-base!: x22 (r14) = sp, the base of the parameter slots a
; function pushes after its prologue.
(def asm-frame-base!
  (fn (_ asm)
    (%emit-bytes! asm (list 73 137 230))))  ; mov r14, rsp

(def asm-epilogue!
  (fn (_ asm)
    (%emit-bytes! asm
      (list 65 94             ; pop r14
            65 93             ; pop r13
            65 92             ; pop r12
            91                ; pop rbx
            93                ; pop rbp
            195))))           ; ret

; --- Load 64-bit immediate into register (REX.W B8+rd imm64) ---
; Counterpart of arm64's MOVZ+MOVK sequence; REX.B extends to r8-r15.
(def asm-load-imm64!
  (fn (_ asm rd-reg val)
    (def given (if (pair? rd-reg) (%op-value rd-reg) rd-reg))
    (def rd (if (eq? (type-of given) (type-of 0)) given (& given -1)))
    (%emit-bytes! asm (list (if (int< 7 rd) 73 72)       ; 0x48 REX.W / 0x49 REX.WB
                            (int| 184 (int& rd 7))))     ; 0xB8+rd
    (%emit-u64-le! asm val)))

; --- An address in reach of the whole executable ---
; LEA from RIP reaches two gigabytes either way, so adr is the whole of it
; here; arm64's needs ADRP and an ADD.
(def asm-adr-far!
  (fn (_ asm rd-reg lname)
    (asm-emit! asm 'adr (if (pair? rd-reg) rd-reg (reg rd-reg)) (label lname))))

; --- Patch resolver: x86_64 rel32 ---
; every value here is an INT, so the offset is worked out on the integer
; doors, bound once
(def %x86_64-patch
  ((fn (_ i+ i-)
     (fn (_ buf-ptr offset width ptype target)
       (ptr-set! buf-ptr offset (i- target (i+ offset width)) width)))
   (prim-ref 'int '+) (prim-ref 'int '-)))

; --- Export architecture ---
(set! %arch (list %x86_64-table %x86_64-dispatch %x86_64-patch %asm-reloc))
