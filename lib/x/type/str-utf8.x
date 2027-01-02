; str-utf8.x -- The low-level UTF-8 code-point layer for the STRING type.
;
; Loaded early in boot (right after the UTF-8 codec, before the object system),
; this owns the two pieces of code-point string handling that need only the
; codec -- not the protocol classes -- and that boot code depends on:
;
;   1. list->str / str->list : the code-point list <-> UTF-8 string transforms.
;      Used by char-io, number->str and sys/convert before any class exists.
;   2. The bare (s i) call handler: makes (s), (s i) and (s a n) index the
;      STRING in CODE POINTS, by pushing a handler onto the STRING call slot.
;
; The NAMED byte API stays SEPARATE and byte-level: str-ref / str-length /
; substring are bound (in boot) to the str-byte-* C primitives, which read raw
; bytes directly and ignore this handler. So readers/tokenizers/loaders that
; need bytes use those (or the Str8 class) and never touch the ambient (s i).
;
; The high-level string library -- the Str8 / StrUtf8 protocol classes and the
; Str entry point -- lives in x/type/str, loaded later once objects exist.
;
; No UTF-8 in C: C packs/loads bytes; this x-lang layer owns the byte<->code-
; point transform, via the shared codec (x/codec/utf8).
(module x/type/str-utf8)

(import x/type/char)
; Fetch the string prims from the catalogue (ns `str` is de-registered, R5).
(import x/core/doors char->int int& int+ int->char int->ptr int< ptr->int ptr-ref str->ptr str-byte-len str-byte-sub type-by-atom type-of type-push-call)
; Fetch the type prims from the catalogue (ns `type` is de-registered, R5).

; Fetch the char/int casts from the catalogue (ns `char`/`int` utility members de-registered, R5).


; Fetch the type-system helpers from the catalogue (registered by sys/type.x).

(import x/core/list)
(import x/codec/utf8 utf8-decode utf8-encode utf8-width utf8-cp-at)

; --- list <-> string (code-point) transforms -------------------------------

; list->str: list of code-point CHARACTERs -> UTF-8 string. The C primitive of
; this name is the dumb byte-packer (bytes->str, one low byte per char); this
; redefines it to be code-point aware -- each char is UTF-8 encoded via the
; shared codec, then byte-packed. Exact inverse of str->list, so
; (list->str (str->list s)) round-trips any UTF-8 string.
(def %list->str
  (fn (_ chars)
    ; Reverse-prepend each code point's bytes, reverse once (#333): the
    ; per-char %append was O(n^2) pairs -- this is the registered
    ; STRING <- list converter, so every list->string conversion paid it.
    (do
      (def %rev-onto (fn (self l acc)
        (match ((null? l) acc) (#t (self (rest l) (pair (first l) acc))))))
      (bytes->str
        (%map int->char
          (%reverse
            (%fold (fn (_ acc ch) (%rev-onto (utf8-encode (char->int ch)) acc))
                  () chars)))))))

; str->list: UTF-8 string -> list of code-point CHARACTERs, one per code
; point.  Inverse of list->str.
(def %str->list
  (fn (_ s)
    (def len (%str-length s))
    (let go ((i 0) (acc ()))
      (if (>= i len)
        (%reverse acc)
        (let ((d (utf8-decode s i)))
          (go (rest d) (pair (int->char (first d)) acc)))))))

; --- bare (s i) -> code-point call handler ---------------------------------
;
; ALLOCATION DISCIPLINE: the bare call may run inside tokenizer callbacks, where
; heap allocation can trip GC mid-parse. The code-point walk uses ONLY the
; no-alloc codec accessors (utf8-width / utf8-cp-at) -- never utf8-decode (which
; conses a pair) -- and plain integer recursion, so it allocates no more than
; the one result object the byte path already made.

(def %str-type (type-by-atom (type-of "x")))

; Byte offset of code-point index k: advance k whole sequences from byte `from`.
; Clamps at byte length `len` instead of walking past the end (utf8-width is
; an unchecked read) -- callers detect out-of-range by landing at `len`. The
; length rides as a param so the walk stays alloc-free (str-byte-len is a prim
; call that makes an int per call).
(def %cp-byte-offset
  (fn (self s len k from)
    (if (= k 0) from
      (if (< from len)
        (self s len (- k 1) (+ from (utf8-width s from)))
        from))))

(def %cp-count
  (fn (self s len i n)
    (if (>= i len) n
      (self s len (+ i (utf8-width s i)) (+ n 1)))))

; The code-point count of the n bytes at address a, from byte i with c
; counted so far: one step a code point, as %cp-count takes them, over the
; bytes' address rather than the string, so that x/tool/obj-compiled can
; compile it in place as an integer function (its arguments and answer all
; integers).  Compiled, a step is a byte load and a jump and allocates
; nothing; this interpreted version is what runs before then, on an engine
; with no JIT, and while a state image is written.  A sequence's width is
; read off its lead byte, as utf8-seq-len reads it.
(def %cp-count-at
  (fn (self a n i c)
    (if (int< i n)
      (self a n
        (int+ i ((fn (_ b) (if (int< b 192) 1 (if (int< b 224) 2 (if (int< b 240) 3 4))))
                 (int& (ptr-ref (int->ptr a) i 1) 255)))
        (int+ c 1))
      c)))

; i-th code point. Negative i counts from the end (matches the old byte path:
; the C call added the length to a negative index). Only the negative case pays
; for the extra code-point count walk. Out of range (either side) errors --
; utf8-cp-at is an unchecked read, so this is the x-lang guard. INT-ONLY by
; design (the N5 coercion exception): this handler can run under reader
; constraints, where conversion dispatch is illegal -- the protocol classes
; (Str8/StrUtf8 ref) are the coercing doors.
(def %cp-ref
  (fn (_ s i)
    (def len (str-byte-len s))
    (def k (if (null? i) -1 (if (< i 0) (+ i (%cp-count s len 0 0)) i)))
    (def b (if (< k 0) len (%cp-byte-offset s len k 0)))
    (if (< b len)
      (int->char (utf8-cp-at s b))
      (Err raise (lit index) "str: index out of range" ()))))

; Clamped like StrUtf8 sub: offsets past the end yield the empty/short slice.
; A negative count must short-circuit -- the offset walk only stops on k = 0,
; so a negative k would otherwise clamp at the end and take the whole tail.
(def %cp-substring
  (fn (_ s start len)
    (def blen (str-byte-len s))
    (def b0 (%cp-byte-offset s blen start 0))
    (def b1 (if (< len 0) b0 (%cp-byte-offset s blen len b0)))
    (str-byte-sub s b0 (- b1 b0))))

; --- push the code-point call handler over the byte default ---
; (fn (_ s . vals)): s is the string, vals the (already-evaluated) index args.
; Publish the code-point counter so the boot printer and StrUtf8 length can
; find it.  write-fits?
; decides every line break in the formatter and needs code points, not bytes,
; but printer.x loads long before this file and cannot name %cp-count; the
; catalogue is the seam it resolves through (it falls back to bytes when this
; entry is absent).
(prim-reg! (lit str) (lit cp-len) (fn (_ s) (%cp-count-at (ptr->int (str->ptr s)) (str-byte-len s) 0 0)))
; The counter itself, for x/tool/obj-compiled to compile in place.
(prim-reg! (lit str) (lit cp-count-at) %cp-count-at)

; The two list conversions, published the same way for the files that need
; them: char-io, convert and iter.  This file loads before the object system,
; so there is no class to carry them, and a caller fetches each once, at load.
(prim-reg! (lit str) (lit from-list) %list->str)
(prim-reg! (lit str) (lit ->list) %str->list)

; The string's value-call indexes: (s i) is the code point at i, (s a b) the
; substring between them.  A call with NO index is therefore an index call that
; named nothing, and it raises -- the same answer (v) gives on a vector, and
; the same mistake (obj) makes on the object side.
;
; It used to answer the string's code-point LENGTH, which made a bare (s) a
; second, unrelated operation wearing the indexing syntax: (x-version) looked
; like an accessor and silently returned 6.  #69 already ruled the other half
; of this -- a form whose head is NOT callable was never a call, so (1) and
; (#\a) reproduce themselves as data -- and a callable head is exactly the case
; that has to name what to do.  (Str length s) is the length door, and it says
; so; (Str8 length s) is the byte count.
(type-push-call %str-type
  (fn (_ s . vals)
    (if (null? vals)
      (error "string: call with no index -- (Str length s) is the length")
      (if (null? (rest vals))
        (%cp-ref s (first vals))
        (%cp-substring s (first vals) (first (rest vals)))))))

(doc (provide x/type/str-utf8)
  (note "Low-level layer, loaded before the object system. The high-level
         string API is the Str8 / StrUtf8 classes and the Str entry point in
         x/type/str.")
  (note "The `%-private` byte API (`%str-length`, `%str-ref`, `%substring`)
         stays byte-level; only the bare `(s i)` call is code-point aware.")
  (example "(\"héllo\" 1)" "#\\é")
  "The low-level UTF-8 code-point layer for the STRING type: the list<->str
   transforms and the bare `(s i)` code-point indexing handler.")
