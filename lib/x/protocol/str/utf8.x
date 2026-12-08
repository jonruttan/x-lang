; str/utf8.x -- StrUtf8: the UTF-8 code-point string class

(module x/protocol/str/utf8)
(import x/protocol/str/str8)
; Fetch the string prims from the catalogue (ns `str` is de-registered, R5).
(import x/core/doors char->int int->char str-byte-len str-byte-sub type-of)

(import x/codec/utf8 utf8-decode utf8-encode utf8-width utf8-seq-len utf8-cp-at)
; Fetch the char/int casts from the catalogue (ns `char`/`int` utility members de-registered, R5).
; The fast index check: an INT passes without a call; (Convert to-int) is
; the slow path.
(def %u8-int-type (type-of 0))
; The code-point counter the boot printer uses (x/type/str-utf8), which
; x/tool/obj-compiled compiles in place.
(def %u8-cp-len (prim-ref (lit str) (lit cp-len)))
(def %u8->int
  (fn (_ n what)
    (if (if (null? n) #f (eq? (type-of n) %u8-int-type)) n (Convert to-int n what))))


; StrUtf8 reinterprets the SAME bytes as Str8, but one whole UTF-8 sequence per
; element, yielding the decoded code point as a CHARACTER. It inherits the full
; string suite from Str8 (append, join, includes?, split, trim, =?, <?, ...) --
; written once through self primitives -- and overrides ONLY the primitives that
; change with the encoding:
;   length      : code-point count (a byte walk), not Str8's O(1) byte length
;   ref         : decode to the i-th CODE POINT (O(n) walk)
;   sub         : substring of `len` CODE POINTS from code-point offset `start`
;   step        : consume one UTF-8 sequence per element
;   char->bytes : encode a code point to its 1-4 UTF-8 bytes (inverse of step)
; All byte access goes through the inherited Str8 byte primitives + the shared
; codec (x/codec/utf8); ref/sub are O(n) (inherent to variable-width random
; access -- prefer ->list / cursor traversal to visit every element).

; Byte offset of code-point index k: advance k whole sequences from byte `from`.
; Clamps at the byte length instead of decoding past the end (utf8-decode is
; an unchecked read) -- callers detect out-of-range by landing at the length.
(def %u8-byte-offset
  (fn (self s k from)
    (if (= k 0) from
      (if (< from (str-byte-len s))
        (self s (- k 1) (rest (utf8-decode s from)))
        from))))

(def-class StrUtf8 (extends Str8)
  (static
    (method length (self (param v STRING "String to measure"))
      (doc "Number of UTF-8 CODE POINTS in v (not bytes): one step a code point over v's bytes, compiled where the engine has a JIT, allocating nothing a step."
        (returns INTEGER "Code-point count of v")
        (example "(StrUtf8 length \"$¢€\")" "3"))
      (Str8 %check v "Str8: not a string")
      (%u8-cp-len v))

    (method ref (self (param i INTEGER "Code-point position (0-based; negative counts from the end)") (param v STRING "String to index"))
      (doc "The i-th CODE POINT of v as a CHARACTER, found by an O(n) UTF-8 walk; negative i counts from the end. Errors when i is nil or out of range."
        (returns CHARACTER "Code point at position i")
        (example "(StrUtf8 ref 1 \"$¢€\")" "#\\¢"))
      ; The walker clamps at the byte length, so landing there means i is past
      ; the last code point -- error instead of decoding past the end. The nil
      ; guard makes a piped index-search miss fail loudly; only the negative
      ; case pays the code-point count walk.
      (def j (%u8->int i "Str ref: index not convertible to INT"))
      (if (< j 0)
        (let ((k (+ j (self count v))))
          (if (< k 0) (Err raise (lit index) "Str ref: index out of range" ()) (self ref k v)))
        (let ((b (%u8-byte-offset v j 0)))
          (if (< b (str-byte-len v))
            (int->char (first (utf8-decode v b)))
            (Err raise (lit index) "Str ref: index out of range" ())))))

    (method sub (self (param start INTEGER "Start code-point offset (0-based)") (param len INTEGER "Number of code points") (param v STRING "Source string"))
      (doc "Substring of len CODE POINTS starting at code-point offset start (O(n) walk)."
        (returns STRING "The len-code-point slice of v from start")
        (example "(StrUtf8 sub 1 1 \"$¢€\")" "\"¢\""))
      (def st2 (%u8->int start "Str sub: start not convertible to INT"))
      (def len2 (%u8->int len "Str sub: length not convertible to INT"))
      ; StrUtf8 overrides sub, so Str8's guard does not cover this path
      ; (%u8-byte-offset walks the raw bytes just the same). See #51.
      (Str8 %check v "Str sub: not a string")
      (def b0 (%u8-byte-offset v st2 0))
      (def b1 (%u8-byte-offset v len2 b0))
      (str-byte-sub v b0 (- b1 b0)))

    (method step (self (param cur INTEGER "Current byte offset of the cursor") (param v STRING "String being traversed"))
      (doc "Cursor step: decode one UTF-8 sequence at byte offset cur, yielding (CODE-POINT . next-byte-offset)."
        (returns PAIR "Pair of the decoded code point (CHARACTER) and the next byte offset")
        (example "(StrUtf8 step 1 \"$¢\")" "(#\\¢ . 3)"))
      (let ((d (utf8-decode v cur)))
        (pair (int->char (first d)) (rest d))))

    ; encode: a code point -> its UTF-8 bytes (inverse of step)
    ; --- search translations (#332): the byte doors inherited from
    ; Str8 find BYTE offsets; these walkers convert to/from code-point
    ; indices in one O(offset) pass, replacing the old inherited
    ; searches that re-ran O(n) code-point length/sub per position.
    (method %byte->cp (self bpos s)
      (let go ((b 0) (i 0))
        (if (>= b bpos) i
          (go (+ b (self width s b)) (+ i 1)))))
    (method %cp->byte (self k s)
      (def n (str-byte-len s))
      (let go ((i 0) (b 0))
        (if (>= i k) b
          (if (>= b n) b
            (go (+ i 1) (+ b (self width s b)))))))
    (method match-at? (self sub pos s)
      (self %match-bytes-at? sub (self %cp->byte pos s) s))
    (method index-of (self sub s)
      (let ((b (self %find-bytes sub 0 s)))
        (if (null? b) () (self %byte->cp b s))))
    (method last-index-of (self sub s)
      (let ((b (self %rfind-bytes sub s)))
        (if (null? b) () (self %byte->cp b s))))

    (method char->bytes (self (param el CHARACTER "Code point to encode"))
      (doc "Encode one CODE POINT to its 1-4 UTF-8 bytes (inverse of step)."
        (returns LIST "List of the UTF-8 byte values (integers) for el")
        (example "(StrUtf8 char->bytes (Char from-int 162))" "(194 162)"))
      (utf8-encode (char->int el)))

    ; --- The byte <-> code-point codec (x/codec/utf8 surfaces here) ---
    (method seq-len (self (param b INTEGER "Lead byte value (0-255)"))
      (doc "Number of bytes in the UTF-8 sequence introduced by lead byte b."
        (returns INTEGER "Sequence length 1-4")
        (example "(StrUtf8 seq-len 194)" "2"))
      (utf8-seq-len b))
    (method decode (self (param s STRING "Byte string") (param i INTEGER "Byte index of a sequence start"))
      (doc "Decode the UTF-8 sequence at byte index i."
        (returns PAIR "(code-point . next-byte-index)")
        (example "(StrUtf8 decode \"$¢\" 1)" "(162 . 3)"))
      (utf8-decode s i))
    (method encode (self (param cp INTEGER "Code point to encode"))
      (doc "Encode a code point as a list of its 1-4 UTF-8 byte values. Out-of-range emits U+FFFD."
        (returns LIST "UTF-8 byte values (integers)")
        (example "(StrUtf8 encode 162)" "(194 162)"))
      (utf8-encode cp))
    (method width (self (param s STRING "Byte string") (param i INTEGER "Byte index of a sequence start"))
      (doc "Byte width of the UTF-8 sequence at byte index i. Allocation-free."
        (returns INTEGER "Sequence length 1-4")
        (example "(StrUtf8 width \"$¢\" 1)" "2"))
      (utf8-width s i))
    (method cp-at (self (param s STRING "Byte string") (param i INTEGER "Byte index of a sequence start"))
      (doc "Code point at byte index i. Allocation-free (no pair, no closure)."
        (returns INTEGER "Decoded code point")
        (example "(StrUtf8 cp-at \"$¢\" 1)" "162"))
      (utf8-cp-at s i))))

; Str = the AMBIENT string protocol. The default is UTF-8 (code points): the
; bare string call (s i), the str-* API, and str->list all work in code points
; out of the box. Str8 and StrUtf8 always name their fixed protocols; rebind
; Str (e.g. (def Str Str8)) to change the active protocol for the whole str-*
; library at once.
(def Str StrUtf8)

; Value dispatch over the existing code-point call handler: ("hi" index 0) and
; ("hi" upcase) dispatch to Str methods; ("hi" 0) still does code-point access.
(bind-call-over! (Type of "x") Str)

(doc (provide x/protocol/str/utf8 StrUtf8 Str)
  (note "The UTF-8 code-point view (a Str8 subclass). Str is the blessed ambient alias -- it names the ACTIVE protocol (rebindable); Str8 and StrUtf8 are the canonical fixed names (A11: the Utf8 alias was retired). (help StrUtf8) lists every method.")
  (example "(list (Str8 length \"é\") (StrUtf8 length \"é\"))" "(2 1)")
  "StrUtf8: the UTF-8 code-point string protocol, overriding Str8's element access for code points.")
