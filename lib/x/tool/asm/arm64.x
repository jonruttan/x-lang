; tool/asm/arm64.x -- ARM64 opcode table and fixed-width encoder (a private
; component of the assembler: raw-included by tool/asm.x, not importable
; standalone -- it references (reg n) from asm.x)

; --- Register aliases ---
; Fetch the ptr/ffi prims from the catalogue (ns `ptr`/`ffi` are de-registered, R5).
(import x/core/doors int+ int- int= int& int| int<< int>> ptr-ref ptr-set! type-of)

(def x0  (reg 0))  (def x1  (reg 1))  (def x2  (reg 2))  (def x3  (reg 3))
(def x4  (reg 4))  (def x5  (reg 5))  (def x6  (reg 6))  (def x7  (reg 7))
(def x8  (reg 8))  (def x9  (reg 9))  (def x10 (reg 10)) (def x11 (reg 11))
(def x12 (reg 12)) (def x13 (reg 13)) (def x14 (reg 14)) (def x15 (reg 15))
(def x16 (reg 16)) (def x17 (reg 17)) (def x18 (reg 18)) (def x19 (reg 19))
(def x20 (reg 20)) (def x21 (reg 21)) (def x22 (reg 22)) (def x23 (reg 23))
(def x24 (reg 24)) (def x25 (reg 25)) (def x26 (reg 26)) (def x27 (reg 27))
(def x28 (reg 28)) (def x29 (reg 29)) (def x30 (reg 30)) (def sp  (reg 31))
(def xzr (reg 31))
(def lr  (reg 30))

; The double registers.  An FP operand is a (reg n) like any other; the
; mnemonic says which bank its fields name.  d0-d7 carry a double's
; arguments and its return in the C convention.
(def d0 (reg 0)) (def d1 (reg 1)) (def d2 (reg 2)) (def d3 (reg 3))
(def d4 (reg 4)) (def d5 (reg 5)) (def d6 (reg 6)) (def d7 (reg 7))

; Positional access on RAW prims.  This encoder runs once per emitted
; instruction and reached for (List ref) six times per field, three or
; four fields deep -- roughly twenty class-dispatched calls to read a
; handful of small integers.  (List ref) measured at 226us against 26us
; for an identical hand-rolled walk, so ~90% of that was dispatch.  The
; descriptors are data with a fixed layout, which this file writes itself, so the
; bounds and coercion (List ref) provides buy nothing here; the field
; walk below destructures in ONE pass instead of re-walking per element.
(def %arm64-nth
  (fn (self n xs) (if (int= n 0) (first xs) (self (int- n 1) (rest xs)))))

; --- Encoder: build 32-bit instruction word from descriptor ---
; Descriptor: (base-opcode (arg-idx bit-pos bit-width shift) ...)
(def %arm64-encode
  (fn (_ asm descriptor args)
    (def word (first descriptor))
    (def fields (rest descriptor))
    ; One step a field, in the step's own frame: a let here builds a function
    ; for every field of every instruction.
    (def %enc
      (fn (self flds w)
        (if (null? flds) w
          (do
            (def f (first flds))
            (def r1 (rest f))
            (def r2 (rest r1))
            (def r3 (rest r2))
            (def r4 (rest r3))
            (def width (first r2))
            (def arg (%arm64-nth (first f) args))
            (def given
              (if (eq? (first arg) 'label)
                (do
                  (asm-patch! asm 4 (if (int= width 26) 'arm64-rel 'arm64-rel19) (first (rest arg)))
                  0)
                ; Field may have 5th element: sub-index into operand
                (if (null? r4) (first (rest arg))
                  (if (int= (first r4) 0) (first (rest arg))
                    (%arm64-nth (int+ (first r4) 1) arg)))))
            ; the one value here that the caller supplied: see asm.x's emit path
            (def val (if (eq? (type-of given) (type-of 0)) given (& given -1)))
            (self (rest flds)
              (int| w (int<< (int& (int>> val (first r3)) (int- (int<< 1 width) 1))
                             (first r1))))))))
    (%emit-u32-le! asm (%enc fields word))))

; --- MOVZ encoder: load 16-bit immediate into register ---
(def %arm64-encode-movz
  (fn (_ asm descriptor args)
    (def rd (%op-value (first args)))
    (def val (%op-value (first (rest args))))
    ; MOVZ X<d>, #<imm16> = 0xD2800000 | (imm16 << 5) | Rd
    (def word (int| 3531603968 (int| (int<< (& val 65535) 5) (& rd 31))))
    (%emit-u32-le! asm word)))

; --- Load 64-bit immediate into register (MOVZ + 3 MOVK) ---
; Used for loading function addresses and large constants
(def asm-load-imm64!
  (fn (_ asm rd-reg val)
    (def rd (& (if (pair? rd-reg) (%op-value rd-reg) rd-reg) 31))
    (def v (if (eq? (type-of val) (type-of 0)) val (& val -1)))
    ; MOVZ Xd, #bits[15:0]
    (%emit-u32-le! asm (int| 3531603968 (int| (int<< (int& v 65535) 5) rd)))
    ; MOVK Xd, #bits[31:16], LSL #16
    (%emit-u32-le! asm (int| 4070572032 (int| (int<< (int& (int>> v 16) 65535) 5) rd)))
    ; MOVK Xd, #bits[47:32], LSL #32
    (%emit-u32-le! asm (int| 4072669184 (int| (int<< (int& (int>> v 32) 65535) 5) rd)))
    ; MOVK Xd, #bits[63:48], LSL #48
    (%emit-u32-le! asm (int| 4074766336 (int| (int<< (int& (int>> v 48) 65535) 5) rd)))))

; --- Opcode table ---
; Constants verified with: python3 -c "print(hex(N))"
(def %arm64-table
  (list
    ; RET (return via x30)
    (pair 'ret (list
      (pair '|| (list 3596551104))))      ; 0xD65F03C0

    ; NOP
    (pair 'nop (list
      (pair '|| (list 3573751839))))      ; 0xD503201F

    ; MOV Xd, Xm (alias: ORR Xd, XZR, Xm)
    (pair 'mov (list
      (pair 'rr (list 2852127712         ; 0xAA0003E0
        (list 0 0 5 0)       ; Rd [4:0]
        (list 1 16 5 0)))    ; Rm [20:16]
      (pair 'ri 'movz)))             ; delegate to MOVZ encoder

    ; ADD Xd, Xn, Xm (shifted register, 64-bit)
    (pair 'add (list
      (pair 'rrr (list 2332033024        ; 0x8B000000
        (list 0 0 5 0)       ; Rd
        (list 1 5 5 0)       ; Rn
        (list 2 16 5 0)))    ; Rm
      (pair 'rri (list 2432696320        ; 0x91000000
        (list 0 0 5 0)       ; Rd
        (list 1 5 5 0)       ; Rn
        (list 2 10 12 0))))) ; imm12

    ; --- Bitwise / shift operators (64-bit, register forms only) ---
    ; Register forms keep the JIT's binop arrangement uniform: both operands
    ; land in registers, so shifts take their amount from a register
    ; (LSLV/LSRV) rather than the immediate UBFM aliases.  Encodings
    ; verified with: python3 -c "print(hex(N))"

    ; AND Xd, Xn, Xm (shifted register)
    (pair 'and (list
      (pair 'rrr (list 2315255808        ; 0x8A000000
        (list 0 0 5 0)       ; Rd
        (list 1 5 5 0)       ; Rn
        (list 2 16 5 0)))))  ; Rm

    ; ORR Xd, Xn, Xm (shifted register)
    (pair 'orr (list
      (pair 'rrr (list 2852126720        ; 0xAA000000
        (list 0 0 5 0)
        (list 1 5 5 0)
        (list 2 16 5 0)))))

    ; EOR Xd, Xn, Xm (shifted register)
    (pair 'eor (list
      (pair 'rrr (list 3388997632        ; 0xCA000000
        (list 0 0 5 0)
        (list 1 5 5 0)
        (list 2 16 5 0)))))

    ; ORN Xd, Xn, Xm -- bitwise NOT via (orn Xd, XZR, Xm)
    (pair 'orn (list
      (pair 'rrr (list 2854223872        ; 0xAA200000
        (list 0 0 5 0)
        (list 1 5 5 0)
        (list 2 16 5 0)))))

    ; LSLV Xd, Xn, Xm -- logical shift left, amount in Xm
    (pair 'lslv (list
      (pair 'rrr (list 2596282368        ; 0x9AC02000
        (list 0 0 5 0)
        (list 1 5 5 0)
        (list 2 16 5 0)))))

    ; LSRV Xd, Xn, Xm -- logical shift right, amount in Xm
    (pair 'lsrv (list
      (pair 'rrr (list 2596283392        ; 0x9AC02400
        (list 0 0 5 0)
        (list 1 5 5 0)
        (list 2 16 5 0)))))

    ; ASRV Xd, Xn, Xm -- arithmetic shift right, amount in Xm
    (pair 'asrv (list
      (pair 'rrr (list 2596284416        ; 0x9AC02800
        (list 0 0 5 0)
        (list 1 5 5 0)
        (list 2 16 5 0)))))

    ; SUB Xd, Xn, Xm
    (pair 'sub (list
      (pair 'rrr (list 3405774848        ; 0xCB000000
        (list 0 0 5 0)
        (list 1 5 5 0)
        (list 2 16 5 0)))
      (pair 'rri (list 3506438144        ; 0xD1000000
        (list 0 0 5 0)
        (list 1 5 5 0)
        (list 2 10 12 0)))))

    ; PUSH/POP: one register, 16 bytes of stack, the same constants the
    ; compiler used to emit raw (STR Xt,[sp,#-16]! / LDR Xt,[sp],#16)
    ; with the Rt field filled from the operand.
    (pair 'push (list
      (pair 'r (list 4162785248          ; 0xF81F0FE0
        (list 0 0 5 0)))))   ; Rt [4:0]
    (pair 'pop (list
      (pair 'r (list 4165011424          ; 0xF84107E0
        (list 0 0 5 0)))))   ; Rt [4:0]

    ; LDR Xt, [Xn, #imm12*8] (unsigned offset, 64-bit)
    ; mem operand: (mem base-reg offset) — sub=0 for base, sub=1 for offset
    (pair 'ldr (list
      (pair 'rm (list 4181721088         ; 0xF9400000
        (list 0 0 5 0)       ; Rt [4:0]
        (list 1 5 5 0)       ; Rn [9:5] from mem base (sub=0)
        (list 1 10 12 3 1))))) ; imm12 [21:10] from mem offset (sub=1), >>3

    ; STR Xt, [Xn, #imm12*8]
    (pair 'str (list
      (pair 'rm (list 4177526784         ; 0xF9000000
        (list 0 0 5 0)
        (list 1 5 5 0)
        (list 1 10 12 3 1)))))

    ; LDRB Wt, [Xn, #imm12] (unsigned offset, byte, zero-extends)
    ; Same field layout as ldr, but the offset is UNSCALED (shift 0):
    ; imm12 counts bytes, not words.
    (pair 'ldrb (list
      (pair 'rm (list 960495616          ; 0x39400000
        (list 0 0 5 0)       ; Rt [4:0]
        (list 1 5 5 0)       ; Rn [9:5] from mem base (sub=0)
        (list 1 10 12 0 1))))) ; imm12 [21:10] from mem offset (sub=1), unscaled

    ; STRB Wt, [Xn, #imm12] (stores the LOW byte of Wt)
    (pair 'strb (list
      (pair 'rm (list 956301312          ; 0x39000000
        (list 0 0 5 0)
        (list 1 5 5 0)
        (list 1 10 12 0 1)))))

    ; The narrower widths, in the same field layout.  The byte offset is
    ; scaled by the width, so it must be a multiple of it.  A load into a
    ; W register zero-extends; the S forms sign-extend to all 64 bits.
    ; `ldrw`/`strw` are LDR/STR of a W register: the operands here are X
    ; registers only, so the width is in the name, as it is for a byte.

    ; LDRSB Xt, [Xn, #imm12] (byte, sign-extends)
    (pair 'ldrsb (list
      (pair 'rm (list 964689920          ; 0x39800000
        (list 0 0 5 0)
        (list 1 5 5 0)
        (list 1 10 12 0 1)))))

    ; LDRH Wt, [Xn, #imm12*2] (halfword, zero-extends)
    (pair 'ldrh (list
      (pair 'rm (list 2034237440         ; 0x79400000
        (list 0 0 5 0)
        (list 1 5 5 0)
        (list 1 10 12 1 1)))))

    ; LDRSH Xt, [Xn, #imm12*2] (halfword, sign-extends)
    (pair 'ldrsh (list
      (pair 'rm (list 2038431744         ; 0x79800000
        (list 0 0 5 0)
        (list 1 5 5 0)
        (list 1 10 12 1 1)))))

    ; STRH Wt, [Xn, #imm12*2] (stores the low halfword of Wt)
    (pair 'strh (list
      (pair 'rm (list 2030043136         ; 0x79000000
        (list 0 0 5 0)
        (list 1 5 5 0)
        (list 1 10 12 1 1)))))

    ; LDR Wt, [Xn, #imm12*4] (word, zero-extends)
    (pair 'ldrw (list
      (pair 'rm (list 3107979264         ; 0xB9400000
        (list 0 0 5 0)
        (list 1 5 5 0)
        (list 1 10 12 2 1)))))

    ; LDRSW Xt, [Xn, #imm12*4] (word, sign-extends)
    (pair 'ldrsw (list
      (pair 'rm (list 3112173568         ; 0xB9800000
        (list 0 0 5 0)
        (list 1 5 5 0)
        (list 1 10 12 2 1)))))

    ; STR Wt, [Xn, #imm12*4] (stores the low word of Wt)
    (pair 'strw (list
      (pair 'rm (list 3103784960         ; 0xB9000000
        (list 0 0 5 0)
        (list 1 5 5 0)
        (list 1 10 12 2 1)))))

    ; B (unconditional branch, PC-relative)
    (pair 'b (list
      (pair 'l (list 335544320           ; 0x14000000
        (list 0 0 26 2)))))   ; imm26, offset>>2

    ; BL (branch with link)
    (pair 'bl (list
      (pair 'l (list 2483027968          ; 0x94000000
        (list 0 0 26 2)))))

    ; ADR Xd, label (the label's address, PC-relative, within a megabyte)
    (pair 'adr (list (pair 'rl 'adr)))

    ; ADRP Xd, label (the label's page, PC-relative, within four gigabytes)
    (pair 'adrp (list (pair 'rl 'adrp)))

    ; BR Xn (branch to register)
    (pair 'br (list
      (pair 'r (list 3592355840          ; 0xD61F0000
        (list 0 5 5 0)))))

    ; BLR Xn (branch with link to register)
    (pair 'blr (list
      (pair 'r (list 3594452992          ; 0xD63F0000
        (list 0 5 5 0)))))

    ; MUL Xd, Xn, Xm (alias: MADD Xd, Xn, Xm, XZR)
    ; Ra=XZR(31) hardcoded in base opcode [14:10] = 11111
    (pair 'mul (list
      (pair 'rrr (list 2600500224        ; 0x9B007C00 (Ra=XZR already set)
        (list 0 0 5 0)       ; Rd
        (list 1 5 5 0)       ; Rn
        (list 2 16 5 0)))))  ; Rm

    ; SDIV Xd, Xn, Xm (signed divide)
    (pair 'sdiv (list
      (pair 'rrr (list 2596277248        ; 0x9AC00C00
        (list 0 0 5 0)       ; Rd
        (list 1 5 5 0)       ; Rn
        (list 2 16 5 0)))))  ; Rm

    ; MSUB Xd, Xn, Xm, Xa (Xd = Xa - Xn*Xm) — for modulo
    (pair 'msub (list
      (pair 'rrrr (list 2600501248       ; 0x9B008000
        (list 0 0 5 0)       ; Rd
        (list 1 5 5 0)       ; Rn
        (list 2 16 5 0)      ; Rm
        (list 3 10 5 0)))))  ; Ra

    ; CBZ Xt, label (branch if zero, 64-bit)
    ; imm19 at [23:5], Rt at [4:0]
    (pair 'cbz (list
      (pair 'rl (list 3019898880         ; 0xB4000000
        (list 0 0 5 0)        ; Rt
        (list 1 5 19 2)))))   ; imm19, offset>>2

    ; CBNZ Xt, label (branch if not zero, 64-bit)
    (pair 'cbnz (list
      (pair 'rl (list 3036676096         ; 0xB5000000
        (list 0 0 5 0)
        (list 1 5 19 2)))))

    ; CMP Xn, Xm (alias: SUBS XZR, Xn, Xm)
    (pair 'cmp (list
      (pair 'rr (list 3942645791         ; 0xEB00001F (Rd=XZR)
        (list 0 5 5 0)        ; Rn (first arg = left)
        (list 1 16 5 0)))     ; Rm (second arg = right)
      ; Rd=XZR(31) is hardcoded in base: 0xEB00001F
      (pair 'ri (list 4043309087         ; 0xF100001F = SUBS XZR, Xn, #imm
        (list 0 5 5 0)        ; Rn
        (list 1 10 12 0)))))  ; imm12

    ; B.EQ, B.NE, B.LT, B.GE, B.GT, B.LE (conditional branches)
    ; B.cond: imm19 at [23:5], cond at [3:0]
    (pair 'b/eq (list
      (pair 'l (list 1409286144          ; 0x54000000 | cond=0
        (list 0 5 19 2)))))
    (pair 'b/ne (list
      (pair 'l (list 1409286145          ; 0x54000001
        (list 0 5 19 2)))))
    (pair 'b/lt (list
      (pair 'l (list 1409286155          ; 0x5400000B
        (list 0 5 19 2)))))
    (pair 'b/ge (list
      (pair 'l (list 1409286154          ; 0x5400000A
        (list 0 5 19 2)))))
    (pair 'b/gt (list
      (pair 'l (list 1409286156          ; 0x5400000C
        (list 0 5 19 2)))))
    (pair 'b/le (list
      (pair 'l (list 1409286157          ; 0x5400000D
        (list 0 5 19 2)))))

    ; --- Scalar double instructions ---
    ; The operands are (reg n) throughout; the mnemonic says which are
    ; d registers.  fmov/d and fmov/x move the 64 bits unchanged between
    ; the banks, which is how a double's bit pattern (an INT to x-lang)
    ; reaches the FP unit and comes back.  Encodings checked against
    ; clang's assembler.

    ; FMOV Dd, Xn (bits, general -> FP)
    (pair 'fmov/d (list
      (pair 'rr (list 2657550336         ; 0x9E670000
        (list 0 0 5 0)       ; Dd
        (list 1 5 5 0)))))   ; Xn

    ; FMOV Xd, Dn (bits, FP -> general)
    (pair 'fmov/x (list
      (pair 'rr (list 2657484800         ; 0x9E660000
        (list 0 0 5 0)       ; Xd
        (list 1 5 5 0)))))   ; Dn

    ; FADD/FSUB/FMUL/FDIV Dd, Dn, Dm
    (pair 'fadd (list
      (pair 'rrr (list 509618176         ; 0x1E602800
        (list 0 0 5 0)
        (list 1 5 5 0)
        (list 2 16 5 0)))))
    (pair 'fsub (list
      (pair 'rrr (list 509622272         ; 0x1E603800
        (list 0 0 5 0)
        (list 1 5 5 0)
        (list 2 16 5 0)))))
    (pair 'fmul (list
      (pair 'rrr (list 509609984         ; 0x1E600800
        (list 0 0 5 0)
        (list 1 5 5 0)
        (list 2 16 5 0)))))
    (pair 'fdiv (list
      (pair 'rrr (list 509614080         ; 0x1E601800
        (list 0 0 5 0)
        (list 1 5 5 0)
        (list 2 16 5 0)))))

    ; FSQRT Dd, Dn (square root, rounded once)
    (pair 'fsqrt (list
      (pair 'rr (list 509722624          ; 0x1E61C000
        (list 0 0 5 0)       ; Dd
        (list 1 5 5 0)))))   ; Dn

    ; SCVTF Dd, Xn (signed integer -> double)
    (pair 'scvtf (list
      (pair 'rr (list 2657222656         ; 0x9E620000
        (list 0 0 5 0)       ; Dd
        (list 1 5 5 0)))))   ; Xn

    ; FCVTZS Xd, Dn (double -> signed integer, toward zero)
    (pair 'fcvtzs (list
      (pair 'rr (list 2658664448         ; 0x9E780000
        (list 0 0 5 0)       ; Xd
        (list 1 5 5 0)))))   ; Dn

    ; A single (a C float) is the low 32 bits of a d register, the bits
    ; above it zero.  fcvt/d and fcvt/s convert between the two widths,
    ; each named for what it writes, as fmov/d and fmov/x are, and scvtf/s
    ; is scvtf writing a single.
    ; FCVT Dd, Sn (single -> double)
    (pair 'fcvt/d (list
      (pair 'rr (list 505593856          ; 0x1E22C000
        (list 0 0 5 0)       ; Dd
        (list 1 5 5 0)))))   ; Sn

    ; FCVT Sd, Dn (double -> single, rounded; the bits above it zero)
    (pair 'fcvt/s (list
      (pair 'rr (list 509755392          ; 0x1E624000
        (list 0 0 5 0)       ; Sd
        (list 1 5 5 0)))))   ; Dn

    ; SCVTF Sd, Xn (signed integer -> single, in one rounding; the bits
    ; above it zero)
    (pair 'scvtf/s (list
      (pair 'rr (list 2653028352         ; 0x9E220000
        (list 0 0 5 0)       ; Sd
        (list 1 5 5 0)))))   ; Xn

    ; flt/feq Xd, Dn, Dm: Xd = 1 when Dn < Dm (or Dn = Dm), else 0, and 0
    ; when either is NaN.  Two instructions, so a lowering: FCMP, then
    ; CSET on MI or EQ, the two conditions an unordered compare leaves
    ; false (LT would answer 1 for a NaN).
    (pair 'flt (list (pair 'rrr 'flt)))
    (pair 'feq (list (pair 'rrr 'feq)))
  ))

; --- Prologue/epilogue helpers ---
; These emit fixed instruction sequences for function call frames

; asm-push!/asm-pop!: one register to/from a 16-byte stack slot.  These
; are the compiled code's HOTTEST instructions (every binop brackets its
; left operand with a pair), so they emit their constant words directly
; -- the table's 'push/'pop entries stay for hand-written code, but the
; compiler's path costs one call, not a dispatch walk (the mnemonic
; route tripled a big build's allocation when it briefly carried these).
(def asm-push!
  (fn (_ asm r)
    (%emit-u32-le! asm (int| 4162785248 (& (first (rest r)) 31)))))  ; 0xF81F0FE0|Rt
(def asm-pop!
  (fn (_ asm r)
    (%emit-u32-le! asm (int| 4165011424 (& (first (rest r)) 31)))))  ; 0xF84107E0|Rt

; asm-prologue!: save x29 (fp) and x30 (lr), and x19-x22, set up frame.
; The portable model's x23 and x24 are callee-saved too, on every target,
; but the prologue does not keep them: code that uses them saves and
; restores them itself.
; STP x29, x30, [sp, #-16]! = 0xA9BF7BFD
; MOV x29, sp              = 0x910003FD
(def asm-prologue!
  (fn (_ asm)
    (%emit-u32-le! asm 2847898621)    ; stp x29, x30, [sp, #-16]!
    (%emit-u32-le! asm 2847888371)    ; stp x19, x20, [sp, #-16]!
    (%emit-u32-le! asm 2847890421)    ; stp x21, x22, [sp, #-16]!
    (%emit-u32-le! asm 2432697341)))  ; mov x29, sp

; The byte offset of a caller's Nth word argument (from 0) from sp inside
; the prologue's frame: the first eight travel in x0-x7, the rest at [sp]
; on entry, which the three stores moved by 48.
(def asm-stack-arg
  (fn (_ n) (+ 48 (* 8 (- n 8)))))

; asm-frame-base!: x22 = sp, the base of the parameter slots a function
; pushes after its prologue.  ADD x22, sp, #0 = 0x910003F6.
(def asm-frame-base!
  (fn (_ asm)
    (%emit-u32-le! asm 2432697334)))  ; add x22, sp, #0

; asm-epilogue!: restore callee-saved regs and return
(def asm-epilogue!
  (fn (_ asm)
    (%emit-u32-le! asm 2831244277)    ; ldp x21, x22, [sp], #16
    (%emit-u32-le! asm 2831242227)    ; ldp x19, x20, [sp], #16
    (%emit-u32-le! asm 2831252477)    ; ldp x29, x30, [sp], #16
    (%emit-u32-le! asm 3596551104)))  ; ret

; --- Dispatch encoder ---
; flt/feq are FCMP Dn, Dm then CSET Xd, and CSET Xd, cond is CSINC Xd, XZR,
; XZR with the condition inverted, so its word carries the inverse: PL (5)
; for MI, NE (1) for EQ.
(def %arm64-dispatch
  (fn (_ asm descriptor args)
    (match
      ((eq? descriptor 'movz) (%arm64-encode-movz asm () args))
      ; ADR Xd, label = 0x10000000 | immlo<<29 | immhi<<5 | Rd: the byte
      ; offset to the label in 21 bits, the low two at [30:29] and the high
      ; nineteen at [23:5], which the resolver fills in once the label is
      ; placed
      ((eq? descriptor 'adr)
        (do (asm-patch! asm 4 'arm64-adr (%op-value (first (rest args))))
            (%emit-u32-le! asm (| 268435456 (& (%op-value (first args)) 31)))))
      ; ADRP Xd, label = 0x90000000 | immlo<<29 | immhi<<5 | Rd: the
      ; label's page, as pages on from this instruction's, in the same 21
      ; bits; the resolver fills them in
      ((eq? descriptor 'adrp)
        (do (asm-patch! asm 4 'arm64-adrp (%op-value (first (rest args))))
            (%emit-u32-le! asm (| 2415919104 (& (%op-value (first args)) 31)))))
      ((or (eq? descriptor 'flt) (eq? descriptor 'feq))
        (let ((rd (%op-value (first args)))
              (rn (%op-value (first (rest args))))
              (rm (%op-value (first (rest (rest args)))))
              (inverse (if (eq? descriptor 'flt) 5 1)))
          (%emit-u32-le! asm (| 509616128 (| (<< rm 16) (<< rn 5))))      ; 0x1E602000 FCMP
          (%emit-u32-le! asm (| 2594113504 (| (<< inverse 12) rd)))))     ; 0x9A9F07E0 CSET
      (#t (%arm64-encode asm descriptor args)))))

; --- Patch resolver: ARM64 PC-relative branches and addresses ---
; For B/BL: imm26 = (target - offset) >> 2, OR'd into low 26 bits
; The branches are most of a program's patches, so their fields are put
; with the integer doors, bound once: every value here is an INT, a word or
; an offset.  67108863 is imm26's mask, (1 << 26) - 1, and -67108864 its
; complement; 524287 is imm19's, and -16777185 the complement of it << 5.
(def %arm64-patch
  ((fn (_ i- i& i| i<< i>>)
     (fn (_ buf-ptr offset width ptype target)
       (def word (ptr-ref buf-ptr offset 4))
       (def rel (i>> (i- target offset) 2))
       (match
         ; B/BL: imm26 at [25:0]
         ((eq? ptype 'arm64-rel)
           (ptr-set! buf-ptr offset (i| (i& word -67108864) (i& rel 67108863)) 4))
         ; CBZ/CBNZ/B.cond: imm19 at [23:5]
         ((eq? ptype 'arm64-rel19)
           (ptr-set! buf-ptr offset (i| (i& word -16777185) (i<< (i& rel 524287) 5)) 4))
         ; ADR: the byte offset, not the word offset, in 21 bits either way
         ((eq? ptype 'arm64-adr)
           (let ((bytes (- target offset)))
             (if (or (< bytes (- 0 1048576)) (>= bytes 1048576))
               (Err raise 'value "asm: adr to a label a megabyte or more away" ()))
             ; 0x9F00001F keeps the opcode bits and Rd
             (ptr-set! buf-ptr offset
               (| (& word 2667577375) (| (<< (& bytes 3) 29) (<< (& (>> bytes 2) 524287) 5))) 4)))
         ; ADRP and the ADD after it: the buffer is page-aligned, so an
         ; offset's page is its address's
         ((eq? ptype 'arm64-adrp)
           (asm-patch-adrp! buf-ptr offset (i- (i>> target 12) (i>> offset 12))))
         ((eq? ptype 'arm64-lo12)
           (asm-patch-lo12! buf-ptr offset target))
         ; Generic fallback
         (#t (ptr-set! buf-ptr offset (- target (+ offset width)) width)))))
   (prim-ref 'int '-) (prim-ref 'int '&) (prim-ref 'int '|) (prim-ref 'int '<<) (prim-ref 'int '>>)))

; --- An address in reach of the whole executable (ADRP + ADD) ---
; adr reaches a megabyte; a program linked from many parts is larger.
; ADRP Xd takes the label's page, ADD Xd, Xd, #lo12 the rest, four
; gigabytes either way.  A linker patches the pair where the code's page
; is not the buffer's: the two encoders below take the page count and the
; low twelve bits themselves, so it can.
(def asm-adr-far!
  (fn (_ asm rd-reg lname)
    (def rd (if (pair? rd-reg) (%op-value rd-reg) rd-reg))
    (asm-emit! asm 'adrp (reg rd) (label lname))
    (asm-patch! asm 4 'arm64-lo12 lname)
    ; ADD Xd, Xd, #0, the immediate patched in
    (%emit-u32-le! asm (| 2432696320 (| (<< rd 5) rd)))))

; the ADRP at OFFSET, its immediate set to PAGES, which may be below zero;
; 0x9F00001F keeps the opcode bits and Rd
(def asm-patch-adrp!
  ((fn (_ i& i| i<< i>>)
     (fn (_ buf-ptr offset pages)
       (ptr-set! buf-ptr offset
         (i| (i& (ptr-ref buf-ptr offset 4) 2667577375)
             (i| (i<< (i& pages 3) 29) (i<< (i& (i>> pages 2) 524287) 5)))
         4)))
   (prim-ref 'int '&) (prim-ref 'int '|) (prim-ref 'int '<<) (prim-ref 'int '>>)))

; the ADD at OFFSET, its immediate set to the low twelve bits of ADDRESS;
; 0xFFC003FF keeps the opcode bits, Rn and Rd
(def asm-patch-lo12!
  ((fn (_ i& i| i<<)
     (fn (_ buf-ptr offset address)
       (ptr-set! buf-ptr offset
         (i| (i& (ptr-ref buf-ptr offset 4) 4290774015) (i<< (i& address 4095) 10))
         4)))
   (prim-ref 'int '&) (prim-ref 'int '|) (prim-ref 'int '<<)))

; --- Export architecture: (table encoder patcher relocator) ---
; The relocator is asm-code.x's: a buffer poured from the byte cache needs it
; without this table.
(set! %arch (list %arm64-table %arm64-dispatch %arm64-patch %asm-reloc))
