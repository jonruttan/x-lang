; string.x -- Boot string operations (bootstrap)
;
; Basic string functions needed by the module system.
; Uses match instead of if (if not yet available).

; Fetch the string prims from the catalogue (ns `str` is de-registered, R5).
(def %str-append (prim-ref (lit str) (lit append)))
(def %str-byte-len (prim-ref (lit str) (lit byte-len)))
(def %str-byte-ref (prim-ref (lit str) (lit byte-ref)))
(def %str-byte-sub (prim-ref (lit str) (lit byte-sub)))
; Fetch the char/int casts from the catalogue (ns `char`/`int` utility members de-registered, R5).
(def %char->integer (prim-ref (lit char) (lit ->int)))


(def not (fn (_ x) (match (x #f) (#t #t))))
(def list (fn (_ . args) args))

; str-ref / str-length / substring are the BYTE accessors (current "raw"
; protocol). They bind to the str-byte-* C primitives, NOT the ambient (s i)
; call -- so they stay byte-level even when a code-point handler is pushed on
; the string call, and every caller built on them (str=?, str->number, readers)
; stays byte-safe automatically. Use the bare (s i) call for the ambient
; protocol, or the Str8 / StrUtf8 classes for an explicit one.
(def %str-ref %str-byte-ref)
(def %str-length %str-byte-len)
(def %substring (fn (_ s start end) (%str-byte-sub s start (- end start))))

; display/write live in boot/printer.x (loaded just before this file); the
; old variadic-display shim over the C prim is gone with the C printers.
; newline resolves `display` at call time, so it may live here unchanged.
(def newline (fn (_ ) (display "\n")))

; str=?: string equality by BYTES -- one (mem cmp) block-compare after the
; length check (was an interpreted per-byte loop, ~10 evals/byte on every
; string compare in the system).  Byte equality is the same answer as
; code-point equality, and staying byte keeps it immune to any pushed
; string-call handler.  GC-safe: the raw ptrs live only inside the one
; expression, and collection is explicit-only.
(def %mem-cmp  (prim-ref (lit mem) (lit cmp)))
(def %str->ptr (prim-ref (lit str) (lit ->ptr)))
(def str=?
  (fn (_ a b)
    (match
      ((= (%str-byte-len a) (%str-byte-len b))
        (eq? 0 (%mem-cmp (%str->ptr a) (%str->ptr b) (%str-byte-len a))))
      (#t #f))))

; %str-concat: join a LIST of strings (#333).  Every multi-piece builder
; in the library (join, interpolation, the codec emitters, replace)
; funnels here.  The arms are below.  The block arm is GC-safe on the
; str=? grounds: collection is explicit-only, `out` stays a live binding
; for the whole walk, and each raw ptr is derived and consumed with no
; collect possible in between.
(def %int->ptr (prim-ref (lit int) (lit ->ptr)))
; C arithmetic, fetched once: this runs per PIECE, and the ambient
; ops are the tower dispatchers by the time any caller runs (~92
; objects per op vs ~5 raw -- the %n2s lesson, re-learned by benchmark:
; the block path lost to the fold it replaces until these landed).
(def %sc-int+ (prim-ref (lit int) (lit +)))
(def %sc-int< (prim-ref (lit int) (lit <)))
(def %ptr->int (prim-ref (lit ptr) (lit ->int)))
(def %mem-copy (prim-ref (lit mem) (lit copy)))
(def %str-make (prim-ref (lit str) (lit make)))
; HYBRID, measured and derived (2026-08-19, 2026-11-06).  The block arm
; costs ~15us of prim overhead a piece and copies total bytes once; it
; serves any output of 256 KB or more, where a fold's copying loses to
; that overhead whatever the piece count.
;
; Below that the fold wins on constants, but a fold over the whole list
; copies total*n/2 bytes, and every copy is garbage until the next
; (Heap collect): x-cc joining an object file's ~200K tokens (~150 KB)
; reached a 9 GB footprint.  So the fold runs in SPANS: it appends into
; an accumulator until that holds S bytes, then starts a new one, and
; the spans are appended back to front at the end.  The n/S spans copy
; n*S/2 bytes building and total^2/(2S) joining, least at S =
; total/sqrt(n), which leaves total*sqrt(n) bytes copied.  SPAN finds S
; as the first power of two with S*S*n >= total*total.  For n <= 4,
; n/2 <= sqrt(n) and spans save nothing, so the plain fold runs.
; Measured (peak footprint of the whole spec process):
;   2000 pieces, 8 KB, 200 joins: 10.1 ms a join, 2.3-2.5 GB  ->  9.3-10.2 ms, 1.0-1.2 GB
;   200K pieces, 150 KB:          killed at 3.1 GB            ->  1.2-2.3 s, 1.65-1.8 GB
;                                 (building the pieces alone peaks at 1.05 GB)
;   4 pieces, 8 bytes:            20.2-21.4 us                ->  22.0-24.4 us (the piece count)
; Every arm produces identical bytes; the choice only trades constants.
;
; Every piece is type-checked in the length walk, which visits each one
; before any raw read: %str-byte-len and %str-append take a string on
; trust, so a non-string piece read arbitrary memory and (%str-concat
; (list "a" 5)) killed the engine.  One (type ?) prim call a piece, nil
; included (the prim answers #f for nil).  The prims and the helpers are
; bound once, in the closure around the fn rather than as globals,
; because the file's %-budget (tools/contract/percent-globals.x) is
; full.  Err resolves at call time, as in core/list.x.  Every helper is
; a tail loop: the span list and the block walk run to any length.
(def %str-concat
  ((fn (_ str? str-type int* int/)
     (def fold
       (fn (self ps acc)
         (match
           ((null? ps) acc)
           (#t (self (rest ps) (%str-append acc (first ps)))))))
     (def unspan
       (fn (self done acc)
         (match
           ((null? done) acc)
           (#t (self (rest done) (%str-append (first done) acc))))))
     (def spans
       (fn (self ps s acc done)
         (match
           ((null? ps) (unspan done acc))
           ((%sc-int< (%str-byte-len acc) s)
             (self (rest ps) s (%str-append acc (first ps)) done))
           (#t (self (rest ps) s (first ps) (pair acc done))))))
     ; S*S*n against total*total, as products where an 8-byte word holds
     ; them.  A 4-byte word's wrap past total = 46340 made the test hold
     ; for ever, S doubling to 0; there it is n < a*a for a = total/S,
     ; asked as n/a < a, which cannot overflow and stops within a power of
     ; two of the same S.
     (def span
       (fn (self s n t)
         (match
           ((if (eq? %word-size 8)
              (%sc-int< (int* (int* s s) n) (int* t t))
              ((fn (_ a) (if (%sc-int< 0 a) (%sc-int< (int/ n a) a) #f)) (int/ t s)))
             (self (%sc-int+ s s) n t))
           (#t s))))
     (def block
       (fn (_ ps total)
         (do
           (def out (%str-make total))
           (def base (%ptr->int (%str->ptr out)))
           ((fn (self ps off)
              (match
                ((null? ps) out)
                (#t (do
                      (def len (%str-byte-len (first ps)))
                      (%mem-copy (%int->ptr (%sc-int+ base off)) (%str->ptr (first ps)) len)
                      (self (rest ps) (%sc-int+ off len))))))
            ps 0))))
     (fn (_ pieces)
       ((fn (self ps n total)
          (match
            ((null? ps)
              (match
                ((%sc-int< 262143 total) (block pieces total))
                ((%sc-int< n 5) (fold pieces ""))
                (#t (spans (rest pieces) (span 1 n total) (first pieces) ()))))
            ((str? (first ps) str-type)
              (self (rest ps) (%sc-int+ n 1) (%sc-int+ total (%str-byte-len (first ps)))))
            (#t (Err raise (lit type) "%str-concat: not a string" ()))))
        pieces 0 0)))
   (prim-ref (lit type) (lit ?))
   ((prim-ref (lit type) (lit of)) "")
   (prim-ref (lit int) (lit *))
   (prim-ref (lit int) (lit /))))

; --- the scope ---
; The rest of the file is one form, evaluated in an environment of its own:
; a child of the root, made with pair, which the engine keeps as a tree as
; it does the root's.  A def here binds in that environment, so the digit
; helpers below are reachable from each other and from nothing else.
; %number->str and %str->number are bound in the root at the end.
(eval (lit (do

; number->str: (number->str n [radix]) -> string
(def %n2s/ /)
(def %n2s% %)
; Digits accumulate in the NEGATIVE domain: negating a positive n is always
; safe, while (- 0 n) on the most-negative fixnum wraps back to itself (the
; old positive-domain recursion never terminated on it).  C division
; truncates toward zero, so for n <= 0 the remainder is 0..-(radix-1) and
; negating THAT is safe.  Digits prepend least-significant-first into one
; byte list, packed with a single bytes->str -- not list->str: digits are
; ASCII BYTES, and the utf8-aware list->str (x/type/str-utf8) shadows the
; byte-packer post-boot -- this must stay the raw pack either way.
; C subtraction, fetched once: the digit loop runs per digit of every
; number the printer renders, and the tower's arithmetic wrappers cost
; ~92 objects per op vs ~5 for the raw instruction.  eq? (value-word
; compare) replaces = for the zero test -- same answer on ints, C-cheap.
(def %n2s-int- (prim-ref (lit int) (lit -)))
; The digit table, hoisted: re-binding it per call was pure preamble.
(def %n2s-digits "0123456789abcdefghijklmnopqrstuvwxyz")
(def %n2s-loop
  (fn (self n radix acc)
    (do
      (def %n2s-q (%n2s/ n radix))
      (def %n2s-acc (pair (%str-byte-ref %n2s-digits (%n2s-int- 0 (%n2s% n radix))) acc))
      (match
        ((eq? %n2s-q 0) %n2s-acc)
        (#t (self %n2s-q radix %n2s-acc))))))
(def %n2s
  (fn (_ n radix)
    (match
      ((< n 0) (%str-append "-" (bytes->str (%n2s-loop n radix ()))))
      (#t (bytes->str (%n2s-loop (%n2s-int- 0 n) radix ()))))))
; Fixed-arity front for the printer's unary base-10 calls (the common
; case): skips the variadic rest-spine heap copy and the radix match.
(def %number->str
  (fn (_ n . rest)
    (match
      ((eq? rest ()) (%n2s n 10))
      (#t (%n2s n (first rest))))))

; str->number: (str->number str [radix]) -> integer or ()
; str->number parses an ASCII numeric string; all indexing is byte-level
; (str-byte-*) since digits/signs are single bytes.
;
; A 0x/0X prefix selects hex, matching the reader's literal (0xff -> 255;
; #76 ruled). Only when NO explicit radix was passed: an explicit radix
; means the caller controls interpretation -- (str->number %t 16) in the
; JSON \u parser stays byte-exact, and a prefix under an explicit radix
; would be ambiguous ("0x" as digits-of-16 is a miss, and stays one).
; The sign parses first, so "-0xff" -> -255 like a negated reader literal.
;
; A short run of decimal digits and nothing else, with no radix passed, is
; the usual text -- a count, a descriptor, a field of a record -- and is read
; in one walk on the integer doors.  The run is as long as the word cannot
; wrap: two digits a byte, less one, which is fifteen on an 8-byte word and
; seven on a 4-byte one.  Any other text is read by READ, the parser below,
; which builds its digit reader and walks the tower.  The doors and the walk
; are bound once, here, rather than as names of the file.
(def %str->number
  ((fn (_ read int+ int* int< zero nine short)
     (def walk
       (fn (self s i len acc)
         (match
           ((eq? i len) acc)
           ((eq? i short) (read s () int+ int*))
           ((int< (%str-byte-ref s i) zero) (read s () int+ int*))
           ((int< nine (%str-byte-ref s i)) (read s () int+ int*))
           (#t (self s (int+ i 1) len
                     (int+ (int* acc 10) (%n2s-int- (%str-byte-ref s i) zero)))))))
     (fn (_ s . rest)
       (match
         ((not (eq? rest ())) (read s rest int+ int*))
         ((eq? (%str-byte-len s) 0) ())
         (#t (walk s 0 (%str-byte-len s) 0)))))
   ; The two integer doors come along for the hex path, which fills the word
   ; bit by bit and must wrap as the machine does, whatever + and * are bound
   ; to by the time it runs (the tower's generics promote instead).
   (fn (_ s rest int+ int*)
    (def radix (match ((eq? rest ()) 10) (#t (first rest))))
    (def len (%str-byte-len s))
    (match
      ((= len 0) ())
      (#t
        (let ((%0 (%char->integer #\0)))
          (def %digit
            (fn (_ ch)
              (def c (%char->integer ch))
              (match
                ((match ((not (< c %0)) (not (< (+ %0 9) c))) (#t #f))
                  (- c %0))
                ((match ((not (< c (%char->integer #\a)))
                         (not (< (+ (%char->integer #\a) 25) c))) (#t #f))
                  (+ 10 (- c (%char->integer #\a))))
                ((match ((not (< c (%char->integer #\A)))
                         (not (< (+ (%char->integer #\A) 25) c))) (#t #f))
                  (+ 10 (- c (%char->integer #\A))))
                (#t ()))))
          (def c0 (%char->integer (%str-byte-ref s 0)))
          (def neg (= c0 (%char->integer #\-)))
          (def start
            (match
              (neg 1)
              ((= c0 (%char->integer #\+)) 1)
              (#t 0)))
          (match
            ((= start len) ())
            (#t
              ; hex? needs a digit after the prefix, so "0x" alone falls
              ; through to the decimal path and misses there ('x' is not a
              ; decimal digit) -- () either way, no special case.
              (let ((hex?
                      (match
                        ((not (eq? rest ())) #f)
                        ((not (< (+ start 2) len)) #f)
                        ((not (= (%char->integer (%str-byte-ref s start)) %0)) #f)
                        (#t
                          (let ((c1 (%char->integer (%str-byte-ref s (+ start 1)))))
                            (match
                              ((= c1 (%char->integer #\x)) #t)
                              ((= c1 (%char->integer #\X)) #t)
                              (#t #f)))))))
                (let ((pradix (match (hex? 16) (#t radix)))
                      (pstart (match (hex? (+ start 2)) (#t start))))
                  ; Digits accumulate in the NEGATIVE domain, like %n2s above
                  ; and for the same reason: |INT_MIN| does not fit positive,
                  ; so "-9223372036854775808" must build as its own sign.
                  ; Each step VERIFIES the multiply by undoing it -- on a wrap
                  ; the round-trip fails and the parse RAISES (#52 ruled:
                  ; "12345678901234567890" silently became a negative number,
                  ; which is how JSON corrupted 64-bit IDs). The verify uses
                  ; only non-wrapping ops: acc2+d steps toward zero, and the
                  ; division is exact when no wrap occurred.
                  (let ((%parse
                          (fn (self i acc)
                            (match
                              ((= i len) acc)
                              (#t
                                (let ((d (%digit (%str-byte-ref s i))))
                                  (match
                                    ((eq? d ()) ())
                                    ((< d pradix)
                                      (let ((acc2 (- (* acc pradix) d)))
                                        (match
                                          ((not (eq? (/ (+ acc2 d) pradix) acc))
                                            (error "str->number: integer overflow"))
                                          (#t (self (+ i 1) acc2)))))
                                    (#t ()))))))))
                    ; HEX READS THE WORD'S BITS.  A hex digit string is a bit
                    ; pattern, as 0xFFFFFFFF is in C: the digits fill the word
                    ; from the low end and the top bit is the sign, so "ffffffff"
                    ; is -1 on a 32-bit word and 4294967295 on a 64-bit one.
                    ; What overflows is a pattern WIDER than the word -- more
                    ; significant digits than the word has nibbles -- and that
                    ; raises, so a 64-bit constant still cannot slip into a
                    ; 32-bit word as something else.  Decimal stays a number,
                    ; verified digit by digit as below.
                    (let ((%bits
                            (fn (self i acc n)
                              (match
                                ((= i len) acc)
                                (#t
                                  (let ((d (%digit (%str-byte-ref s i))))
                                    (match
                                      ((eq? d ()) ())
                                      ((< d 16)
                                        (let ((n2 (match ((match ((= n 0) (= d 0)) (#t #f)) 0)
                                                         (#t (+ n 1)))))
                                          (match
                                            ((< (* 2 %word-size) n2)
                                              (error "str->number: hex wider than the word"))
                                            (#t (self (+ i 1) (int+ (int* acc 16) d) n2)))))
                                      (#t ()))))))))
                      (match
                        ((= pradix 16)
                          (let ((v (%bits pstart 0 0)))
                            (match
                              ((eq? v ()) ())
                              (neg (- 0 v))
                              (#t v))))
                        (#t
                          (let ((result (%parse pstart 0)))
                            (match
                              ((eq? result ()) ())
                              (neg result)
                              (#t
                                ; The positive reading of |INT_MIN| overflows even
                                ; though the negative accumulation held it.
                                (let ((posv (- 0 result)))
                                  (match
                                    ((< posv 0) (error "str->number: integer overflow"))
                                    (#t posv))))))))))))))))))
   (prim-ref (lit int) (lit +)) (prim-ref (lit int) (lit *)) (prim-ref (lit int) (lit <))
   (%char->integer #\0) (%char->integer #\9)
   (%data-int+ (%data-int* 2 %word-size) -1)))

; --- the names bound in the root ---
(%root-def! (lit %number->str) %number->str)
(%root-def! (lit %str->number) %str->number)
()))
  (pair () ((op () e e))))
