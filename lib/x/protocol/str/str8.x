; str/str8.x -- Str8: the 8-bit (byte) string class + the full string suite
; lint-known: Float
; (the numeric tower loads after this file; float-path methods reach
;  Float lazily at call time)
(module x/protocol/str/str8)

(import x/protocol/seq)
; Fetch the string prims from the catalogue (ns `str` is de-registered, R5).
(import x/core/doors char->int int+ int- int->ptr int< io-display-to-str mem-cmp mem-copy ptr->int ptr-set! str->ptr str-make str->sym str-append str-byte-len str-byte-ref str-byte-sub type-of type? int& int>> int->char)
; Fetch the char/int casts from the catalogue (ns `char`/`int` utility members de-registered, R5).
; The raw C arithmetic and comparison, fetched from the catalogue: the bare
; + - < dispatch through the tower, and the byte loops below want the
; primitives.  The pointer and memory prims are for the search loops.
; display-to-str renders any value the way display would -- used by (Str8 str ...)
; to coerce non-string arguments (and the target string interpolation expands to).

; %str-build: the foundational string builder -- byte-level append of each
; argument's display rendering (encoding-transparent: concatenating valid
; UTF-8 fragments yields valid UTF-8). Swept %-private from the bare `str`
; global in #108 (e322895); its public face is the (Str8 str ...) class
; method below, which #"..." interpolation also delegates to.
; One rendering pass, ONE concatenation (#333): the old fold re-copied
; the whole accumulator per argument -- O(n^2) in the rendered length,
; paid by every #"..." interpolation.
(def %str-build
  (fn (_ . args)
    (%str-concat (%map io-display-to-str args))))



; Str8 treats a STRING as its raw bytes (8-bit chars, 0-255), with no encoding
; protocol. It provides the whole string suite as static methods:
; (Str8 append a b), (Str8 ref i s), (Str8 length s), (Str8 upcase s), ...
;
; Three string PROTOCOLS:
;   Str8     -- always 8-bit bytes (this class)
;   StrUtf8  -- always UTF-8 code points (subclass; overrides the primitives)
;   Str      -- the AMBIENT protocol (currently = Str8); see provide below
;
; The suite is written ONCE here, expressed entirely through SELF primitives:
;   (self length s)        -- element count
;   (self ref i s)       -- i-th element (CHARACTER)
;   (self sub start len s)  -- substring of `len` elements from `start`
;   (self =? a b) (self ->list s) (self ->str l)
; so a subclass that overrides only those gets the whole suite in its own
; protocol. Str8's primitives bottom out in the str-byte-* C primitives, which
; are ALWAYS byte-level and IGNORE any handler pushed on the ambient string
; call -- so Str8 is allocation-light and safe to use inside readers/tokenizers
; that must not touch the ambient (s i).

; N5 (implicit conversion): index/count seats coerce to INT once at entry;
; an already-INT arg costs one type-handle eq?, anything else converts, and
; only an unconvertible value errors (list.x's %list->int is the pattern).
(def %str8-int-type (type-of 0))
(def %str8-cvt (prim-ref (lit convert) (lit to)))

; Receiver guard for the byte ops. %str-byte-len/-ref/-sub read the string's
; bytes unchecked, so a non-string receiver makes the length compare ITSELF a
; read of arbitrary memory -- the type check has to come first for the bounds
; guard to mean anything.
;
; Placement is deliberate: this sits on the COLD seats (length, sub, slice,
; index, join) and on `start`, which runs once per traversal and so covers
; every walker above it (->list, iter, upcase, downcase, reverse). `ref`,
; `done?` and `step` stay unguarded on purpose -- they run per ELEMENT inside
; the suite's loops, and they keep the same documented-unchecked status as
; first/rest. See #51.
(def %str8-str-type (type-of ""))
; Both guards branch with match on the (type ?) door, which answers #f for
; nil: they run on every length, sub, ref and append, where each if is ten
; objects and each null? a fn call.
(def %str8-check (fn (_ v what)
  (match
    ((type? v %str8-str-type) v)
    (#t (Err raise (lit type) what ())))))
; append's walks.  Under five pieces %str-concat appends pairwise anyway,
; so the short walk does that directly with no length pass; five and up
; check first and take %str-concat's spans.
(def %str8-append-walk (fn (self acc vs what)
  (match
    ((eq? vs ()) acc)
    (#t (self (str-append acc (%str8-check (first vs) what)) (rest vs) what)))))
(def %str8-check-all (fn (self vs what)
  (match
    ((eq? vs ()) ())
    ((type? (first vs) %str8-str-type) (self (rest vs) what))
    (#t (Err raise (lit type) what ())))))
(def %str8->int (fn (_ n what)
  (match
    ((type? n %str8-int-type) n)
    (#t (let ((k (%str8-cvt n %str8-int-type)))
          (match ((type? k %str8-int-type) k) (#t (error what))))))))

; Per-element C arithmetic (#332): the catalogue carries int < and = but
; NO >= or > (a prim-ref miss is a SILENT nil, and a nil head returns
; the form itself -- truthy -- so the first draft's done? was instantly
; "true"; the whole suite went quietly wrong).  >= and > are spelled
; via < below: (>= a b) = (if (< a b) #f #t), (> a b) = (< b a).
; +/-/< and the mem/ptr doors reuse boot's cached set (#333).

; Trimming walks bytes on the doors: whitespace is ASCII -- space, tab,
; newline, CR, FF, as Char whitespace? has it -- and each byte of the
; string is one element, so no send per byte is needed.
; Linear byte search from a byte offset: first-byte skip, block-compare
; confirm.  Answers the BYTE index or nil.  Sound for StrUtf8 inputs too: a
; valid UTF-8 needle can never match starting mid-sequence, so a byte hit is
; always a code-point-aligned hit.  A module function, so this file's own
; searches (split, index-of, includes?) make no send for it; the class's
; %find-bytes, which StrUtf8 sends, is this.
(def %str8-find-bytes
  (fn (_ sub from s)
    (def m (str-byte-len sub))
    (def n (str-byte-len s))
    (match
      ((eq? m 0) (match ((int< n from) ()) (#t from)))
      (#t (do
        (def c0 (char->int (str-byte-ref sub 0)))
        (def last (int- n m))
        (def subp (str->ptr sub))
        (def sbase (ptr->int (str->ptr s)))
        (def go
          (fn (go i)
            (match
              ((int< last i) ())
              (#t ((fn (_ k)
                     (match
                       ((eq? k ()) ())
                       ((int< last k) ())
                       ((eq? 0 (mem-cmp (int->ptr (int+ sbase k)) subp m)) k)
                       (#t (go (int+ k 1)))))
                   (str-find-byte s c0 i))))))
        (go from))))))

; Where byte C (1 to 255) is first in S at or after byte FROM, or nil:
; the C library's strchr, one call where a walk would make a call a byte.
; FROM is within S or at its end.  strchr stops where str-byte-len does,
; at the first NUL, so the answer is the walk's.
(def %str8-strchr (prim-ref (lit ptr) (lit strchr)))
(def str-find-byte
  (fn (_ s c from)
    ((fn (_ base)
       ((fn (_ hit) (match ((eq? hit ()) ()) (#t (int- (ptr->int hit) base))))
        (%str8-strchr (int->ptr (int+ base from)) c)))
     (ptr->int (str->ptr s)))))

(def %str8-space?
  (fn (_ s i)
    (def b (char->int (str-byte-ref s i)))
    (if (eq? b 32) #t (if (eq? b 9) #t (if (eq? b 10) #t (if (eq? b 13) #t (eq? b 12)))))))

; The first non-whitespace byte at or after i, or n.
(def %str8-ink-from
  (fn (self s i n)
    (if (eq? i n) n
      (if (%str8-space? s i) (self s (int+ i 1) n) i))))

; One past the last non-whitespace byte before end, or lo.
(def %str8-ink-to
  (fn (self s end lo)
    (if (eq? end lo) lo
      (if (%str8-space? s (int- end 1)) (self s (int- end 1) lo) end))))

; upcase and downcase: one byte walk over a byte copy of s.  Only a byte
; in lo..hi is rewritten, by d; every other byte, UTF-8 included, stays
; as the copy has it.  The ->list/->str walk this replaces made a pair,
; a character and a Char dispatch per byte.
(def %str8-recase
  (fn (_ s lo hi d)
    (def n (str-byte-len s))
    (match
      ((eq? n 0) "")
      (#t (do
            (def out (str-make n))
            (def p (str->ptr out))
            (mem-copy p (str->ptr s) n)
            ((fn (self i)
               (match
                 ((eq? i n) out)
                 (#t (do
                       (def c (char->int (str-byte-ref s i)))
                       (match
                         ((int< c lo) ())
                         ((int< hi c) ())
                         (#t (ptr-set! p i (int+ c d) 1)))
                       (self (int+ i 1))))))
             0))))))
(def %str8-lower-a (char->int #\a))
(def %str8-lower-z (char->int #\z))
(def %str8-upper-a (char->int #\A))
(def %str8-upper-z (char->int #\Z))
(def %str8-case-gap (int- %str8-lower-a %str8-upper-a))

(def-class Str8 (extends Seq)
  (static
    ; The string check, for StrUtf8's own paths: v, or a type error naming
    ; the seat.  Homed on the class rather than read from this file's
    ; privates, as (Iter %check) is.
    (method %check (self v what) (%str8-check v what))
    ; --- primitives (8-bit byte view; handler-immune via str-byte-*) ---
    (method length (self (param v STRING "String to measure"))
      (doc "Number of bytes in v (the 8-bit element count)."
        (returns INTEGER "Byte length of v")
        (example "(Str8 length \"abc\")" "3"))
      (%str8-check v "Str8 length: not a string")
      (str-byte-len v))
    (method ref    (self (param i INTEGER "Byte position (0-based; negative counts from the end)") (param v STRING "String to index"))
      (doc "The i-th byte of v as a CHARACTER (code 0-255); negative i counts from the end. Errors when i is nil or out of range."
        (returns CHARACTER "Byte at position i")
        (example "(Str8 ref 0 \"abc\")" "#\\a"))
      ; str-byte-ref reads s[i] unchecked (heap over-read past the string), so
      ; the byte-length compare here is the x-lang guard. The entry coercion
      ; makes a piped index-search miss (nil, unconvertible) fail loudly; only
      ; the negative case pays the second byte-len fetch.
      ; j is an INT past the coercion, so the int doors stand in for the
      ; tower's < and +.
      (def j (%str8->int i "Str8 ref: index not convertible to INT"))
      (match
        ((int< j 0)
          (match
            ((int< (int+ j (str-byte-len v)) 0) (Err raise (lit index) "Str8 ref: index out of range" ()))
            (#t (str-byte-ref v (int+ j (str-byte-len v))))))
        ((int< j (str-byte-len v)) (str-byte-ref v j))
        (#t (Err raise (lit index) "Str8 ref: index out of range" ()))))
    (method sub    (self (param st INTEGER "Start byte offset (0-based)") (param len INTEGER "Number of bytes") (param v STRING "Source string"))
      (doc "Substring of len bytes starting at byte offset st; st and len clamp to v's bounds (like StrUtf8 sub)."
        (returns STRING "The len-byte slice of v from st")
        (example "(Str8 sub 1 3 \"hello\")" "\"ell\""))
      ; str-byte-sub reads unchecked (heap over-read past the string), so the
      ; clamping here is the x-lang guard, mirroring StrUtf8 sub's clamp.
      (def st2 (%str8->int st "Str8 sub: start not convertible to INT"))
      (def len2 (%str8->int len "Str8 sub: length not convertible to INT"))
      (%str8-check v "Str8 sub: not a string")
      (def n (str-byte-len v))
      (def s0 (match ((int< st2 0) 0) ((int< st2 n) st2) (#t n)))
      (str-byte-sub v s0
        (match ((int< len2 0) 0) ((int< len2 (int- n s0)) len2) (#t (int- n s0)))))
    (method slice  (self (param st INTEGER "Start offset (0-based, inclusive)") (param end INTEGER "End offset (exclusive)") (param v STRING "Source string"))
      (doc "Substring [st, end) -- the slice convention (start/end-exclusive), delegating to sub (start/length). Dispatches through (self sub), so StrUtf8 slices code points."
        (returns STRING "The [st, end) slice of v")
        (example "(Str8 slice 1 4 \"hello\")" "\"ell\""))
      (self sub st (- end st) v))
    (method index  (self (param i INTEGER "Byte position (0-based)") (param v STRING "String to index"))
      (doc "Alias for ref (the adjudicated element-access name): the i-th byte of v as a CHARACTER."
        (returns CHARACTER "Byte at position i")
        (example "(Str8 index 0 \"abc\")" "#\\a"))
      (self ref i v))  ; alias: index = ref

    ; cursor primitives (drive Seq's ->list/for-each/fold/count).
    ; The cursor is a BYTE offset for every subclass, so done? bounds against the
    ; raw byte length -- NOT (self length), which a code-point subclass overrides
    ; via count -> done?, an infinite recursion. start/done? are inherited
    ; unchanged by StrUtf8; only step advances differently.
    ; The one guard on the cursor protocol: `start` runs once per traversal,
    ; so it covers every walker above it (->list, iter, upcase, downcase,
    ; reverse) for the cost of a single type compare -- while done?/step,
    ; which run per element, stay raw.
    (method start (self v)     (do (%str8-check v "Str8: not a string") 0))
    (method done? (self cur v) (if (int< cur (str-byte-len v)) #f #t))
    ; Raw byte read (#332): the cursor protocol structurally bounds cur
    ; (start type-checks, done? gates every step), the same trust model
    ; as unchecked first/rest -- ref's per-call coercion and double
    ; bounds check cost more than the read itself, per element.
    (method step  (self cur v) (pair (str-byte-ref v cur) (int+ cur 1)))

    ; encode: one byte element is its own low byte. Makes
    ; (Str8 ->str (Str8 ->list s)) an identity on the byte view.
    (method char->bytes (self el) (list (int& (char->int el) 255)))

    ; --- equality (byte equality; correct code-point equality for UTF-8 too) ---
    (method =? (self (param a STRING "First string") (param b STRING "Second string"))
      (doc "True if a and b have equal length and equal bytes."
        (returns BOOL "#t when a and b are byte-equal")
        (example "(Str8 =? \"ab\" \"ab\")" "#t"))
      ; Byte equality IS the contract, and boot str=? is already the
      ; one-block-compare door (#332); the interpreted per-byte loop
      ; paid ~10 evals per byte.  Type checks stay loud.
      (do (%str8-check a "Str8 =?: not a string")
          (%str8-check b "Str8 =?: not a string")
          (str=? a b)))

    ; does sub occur in s at element position pos?  For Str8 an element
    ; position IS a byte position; StrUtf8 overrides with a code-point
    ; translation onto the same byte door (#332).
    (method match-at? (self sub pos s)
      (self %match-bytes-at? sub pos s))
    ; The byte door: bounds, then ONE block compare -- no substring
    ; allocation per probe.  Raw ptrs derive and land in the same
    ; expression; collection is explicit-only (the str=? grounds).
    (method %match-bytes-at? (self sub bpos s)
      (def m (str-byte-len sub))
      (if (int< bpos 0) #f
        (if (int< (str-byte-len s) (int+ bpos m)) #f
          (eq? 0 (mem-cmp (int->ptr (int+ (ptr->int (str->ptr s)) bpos))
                           (str->ptr sub) m)))))
    ; The byte search; see %str8-find-bytes.
    (method %find-bytes (self sub from s)
      (%str8-find-bytes sub from s))
    ; Backward twin of %find-bytes.
    (method %rfind-bytes (self sub s)
      (def m (str-byte-len sub))
      (def n (str-byte-len s))
      (if (eq? m 0) n
        (do
          (def c0 (char->int (str-byte-ref sub 0)))
          (def subp (str->ptr sub))
          (def sbase (ptr->int (str->ptr s)))
          (let go ((i (int- n m)))
            (match
              ((int< i 0) ())
              ((eq? (char->int (str-byte-ref s i)) c0)
                (match
                  ((eq? 0 (mem-cmp (int->ptr (int+ sbase i)) subp m)) i)
                  (#t (go (int- i 1)))))
              (#t (go (int- i 1))))))))

    ; --- construction ---
    (method append (self . (param args STRING "Strings to concatenate"))
      (doc "Concatenate all argument strings, left to right. Errors on a non-string argument; use (Str8 str ...) to render non-strings."
        (returns STRING "The arguments joined end to end")
        (example "(Str8 append \"ab\" \"cd\" \"ef\")" "\"abcdef\""))
      ; Same hazard join guards, and the same remedy: str-append is a raw byte
      ; concat, so a non-string ARGUMENT makes it read arbitrary memory -- nil
      ; segfaulted here (#159) while every sibling seat already raised. The
      ; per-argument check is noise next to the allocation each step pays.
      ; Checks per argument as ever; the concatenation is one pass
      ; (#333), not an accumulator re-copy per argument.
      ; Up to four strings, the common calls, append directly with no piece
      ; list or length pass; one string still answers a fresh copy.  Five
      ; and up check in a tail walk, not a %map copy.  The four-piece test
      ; asks for three first: rest of nil is unchecked.
      (match
        ((eq? args ()) "")
        ((eq? (rest args) ())
          (str-append "" (%str8-check (first args) "Str8 append: not a string")))
        ((eq? (rest (rest args)) ())
          (str-append (%str8-check (first args) "Str8 append: not a string")
                      (%str8-check (first (rest args)) "Str8 append: not a string")))
        ((match
           ((eq? (rest (rest (rest args))) ()) #t)
           (#t (eq? (rest (rest (rest (rest args)))) ())))
          (%str8-append-walk (%str8-check (first args) "Str8 append: not a string")
                             (rest args) "Str8 append: not a string"))
        (#t (do (%str8-check-all args "Str8 append: not a string")
                (%str-concat args)))))
    (method str (self . (param args ANY "Values to render and concatenate"))
      (doc "Concatenate values into one string, coercing each via display (so non-strings render too). The target of #\"...{expr}...\" interpolation."
        (returns STRING "The rendered values joined end to end")
        (example "(Str8 str \"x=\" 5 \"!\")" "\"x=5!\""))
      (apply %str-build args))                     ; delegate to the %-private builder
    (method iter (self (param s STRING "String to iterate"))
      (doc "An iterator over the string's characters." (returns ITER "Character iterator")
        (example "(Iter ->list (Str8 iter \"abc\"))" "(#\\a #\\b #\\c)"))
      (Iter new s))
    (method make   (self (param k INTEGER "Number of elements") . (param rest CHARACTER "Fill character (default space)"))
      (doc "A string of k copies of the fill character (space if omitted)."
        (returns STRING "k-element string of the fill character")
        (example "(Str8 make 3 (\" \" 0))" "\"   \""))
      (def ch (match ((eq? rest ()) #\space) (#t (first rest))))
      ; Encode the fill character ONCE, then delegate to repeat's binary
      ; doubling.  The old representation encoded a k-element char list through
      ; ->str, whose %map recursion is non-tail -- one C eval frame per
      ; element, so (Str8 make 16384 c) overflowed the C stack outright
      ; (segfault; found via x-awk's stdin slurp).  The same crash repeats
      ; here, already fixed once (#333); same cure.
      ; One character goes char->bytes -> bytes->str directly, as ->str
      ; does per element, without its fold and two reversals.  The send
      ; keeps the subclass's encoding: UTF-8 under StrUtf8.
      (def unit (bytes->str (%map int->char (self char->bytes ch))))
      ; A fill that encodes to NUL is a request the string model cannot
      ; hold: strings are C strings, so the result would BE "" -- and the
      ; old list-encode path silently allocated an n-byte buffer behind
      ; that "", which x-awk's read wrapper leaned on as an allocation
      ; door until the kernel wrote n bytes into repeat's 1-byte ""
      ; (the 2026-09-01 stdin heap corruption).  Raise and teach: the
      ; raw buffer door is the str make prim (make-str), space-filled.
      (if (eq? (str-byte-len unit) 0)
        (Err raise (lit value)
          "Str8 make: fill encodes to NUL; for a raw read buffer use the str make prim (make-str)" ())
        (self repeat k unit)))

    ; --- predicates ---
    (method empty? (self (param s STRING "String to test"))
      (doc "True if s has no elements."
        (returns BOOL "#t when s is the empty string")
        (example "(Str8 empty? \"\")" "#t"))
      ; Zero bytes is zero elements in every protocol, so the byte length
      ; answers for StrUtf8 too, with no send.
      (eq? (str-byte-len (%str8-check s "Str8 empty?: not a string")) 0))

    ; --- ordering (element order; byte order == code-point order for UTF-8) ---
    (method <? (self (param a STRING "First string") (param b STRING "Second string"))
      (doc "True if a sorts before b in element (byte) order."
        (returns BOOL "#t when a is lexicographically less than b")
        (example "(Str8 <? \"abc\" \"abd\")" "#t"))
      ; One block compare of the common prefix, then a length tiebreak
      ; (#332): byte order equals code-point order for UTF-8 (the note
      ; above), and the old loop paid two dispatches per element.
      (do (%str8-check a "Str8 <?: not a string")
          (%str8-check b "Str8 <?: not a string")
          (def la (str-byte-len a))
          (def lb (str-byte-len b))
          (def n (if (int< lb la) lb la))
          (def c (mem-cmp (str->ptr a) (str->ptr b) n))
          (if (eq? c 0) (int< la lb) (eq? c -1))))
    (method >?  (self (param a STRING "First string") (param b STRING "Second string"))
      (doc "True if a sorts after b in element (byte) order."
        (returns BOOL "#t when a is lexicographically greater than b")
        (example "(Str8 >? \"b\" \"a\")" "#t"))
      (self <? b a))
    (method <=? (self (param a STRING "First string") (param b STRING "Second string"))
      (doc "True if a sorts before or equal to b in element (byte) order."
        (returns BOOL "#t when a is lexicographically <= b")
        (example "(Str8 <=? \"ab\" \"ab\")" "#t"))
      (not (self >? a b)))
    (method >=? (self (param a STRING "First string") (param b STRING "Second string"))
      (doc "True if a sorts after or equal to b in element (byte) order."
        (returns BOOL "#t when a is lexicographically >= b")
        (example "(Str8 >=? \"ab\" \"ab\")" "#t"))
      (not (self <? a b)))

    ; --- case-insensitive comparison ---
    (method ci=?  (self (param a STRING "First string") (param b STRING "Second string"))
      (doc "Case-insensitive equality: compares a and b after downcasing."
        (returns BOOL "#t when a and b are equal ignoring ASCII case")
        (example "(Str8 ci=? \"ABC\" \"abc\")" "#t"))
      (self =?  (self downcase a) (self downcase b)))
    (method ci<?  (self (param a STRING "First string") (param b STRING "Second string"))
      (doc "Case-insensitive less-than: compares a and b after downcasing."
        (returns BOOL "#t when a sorts before b ignoring ASCII case")
        (example "(Str8 ci<? \"ABC\" \"abd\")" "#t"))
      (self <?  (self downcase a) (self downcase b)))
    (method ci>?  (self (param a STRING "First string") (param b STRING "Second string"))
      (doc "Case-insensitive greater-than: compares a and b after downcasing."
        (returns BOOL "#t when a sorts after b ignoring ASCII case")
        (example "(Str8 ci>? \"ABD\" \"abc\")" "#t"))
      (self >?  (self downcase a) (self downcase b)))
    (method ci<=? (self (param a STRING "First string") (param b STRING "Second string"))
      (doc "Case-insensitive less-than-or-equal: compares a and b after downcasing."
        (returns BOOL "#t when a sorts before or equal to b ignoring ASCII case")
        (example "(Str8 ci<=? \"ABC\" \"abc\")" "#t"))
      (self <=? (self downcase a) (self downcase b)))
    (method ci>=? (self (param a STRING "First string") (param b STRING "Second string"))
      (doc "Case-insensitive greater-than-or-equal: compares a and b after downcasing."
        (returns BOOL "#t when a sorts after or equal to b ignoring ASCII case")
        (example "(Str8 ci>=? \"ABC\" \"abc\")" "#t"))
      (self >=? (self downcase a) (self downcase b)))

    ; --- joining / repeating ---
    (method join (self (param sep STRING "Separator inserted between elements") (param lst LIST "List of strings to join"))
      (doc "Join the strings in lst, placing sep between consecutive elements."
        (returns STRING "Elements of lst concatenated with sep between them")
        (example "(Str8 join \",\" (list \"a\" \"b\" \"c\"))" "\"a,b,c\""))
      ; str-append is a raw byte concat, so a non-string ELEMENT is the hazard
      ; here rather than a non-string receiver -- (Str8 join ", " (list 1 2 3))
      ; is an everyday call. The per-element check is noise next to the two
      ; allocations each step already pays. Use (Str8 str ...) to render
      ; non-strings; join deliberately does not coerce.
      (%str8-check sep "Str8 join: separator not a string")
      (match
        ((eq? lst ()) "")
        ((eq? (rest lst) ()) (%str8-check (first lst) "Str8 join: element not a string"))
        ; With no separator the list is the piece list: checked where it
        ; stands and concatenated, with no interleaving or reversal.
        ((eq? (str-byte-len sep) 0)
          (do (%str8-check-all lst "Str8 join: element not a string")
              (%str-concat lst)))
        ; Interleave into a piece list, concatenate ONCE (#333): joining
        ; n pieces of average length L was O(n^2 L) bytes copied.  One
        ; walk builds the pieces backwards and %rev-onto turns them round.
        (#t (%str-concat
              ((fn (self xs acc)
                 (match
                   ((eq? xs ()) (%rev-onto acc ()))
                   ((type? (first xs) %str8-str-type) (self (rest xs) (pair (first xs) (pair sep acc))))
                   (#t (Err raise (lit type) "Str8 join: element not a string" ()))))
               (rest lst)
               (list (%str8-check (first lst) "Str8 join: element not a string")))))))
    (method repeat (self (param n INTEGER "Number of copies") (param s STRING "String to repeat"))
      (doc "Concatenate n copies of s (empty string when n <= 0)."
        (returns STRING "s repeated n times")
        (example "(Str8 repeat 3 \"ab\")" "\"ababab\""))
      (def k (%str8->int n "Str8 repeat: count not convertible to INT"))
      ; Binary doubling (#333): ~2*log2(n) C appends instead of n.  The
      ; old representation was O(n^2) bytes AND non-tail -- (Str8 repeat 10000
      ; "a") overflowed the C stack outright (segfault, noted on the
      ; issue); a flat n-piece concat fixed the crash but paid
      ; interpreter overhead per piece (measured ~40us/piece), where
      ; doubling pays it per BIT of n.
      ; k is an INT past the coercion, and j only shifts right from it, so
      ; the int doors stand in for the tower's four operators per bit.
      (def go (fn (self j base acc)
        (match
          ((int< 0 j)
            (self (int>> j 1)
                  (str-append base base)
                  (match ((eq? 1 (int& j 1)) (str-append acc base)) (#t acc))))
          (#t acc))))
      (match ((int< 0 k) (go k (%str8-check s "Str8 repeat: not a string") "")) (#t "")))

    ; --- padding (to n ELEMENTS: bytes for Str8, code points for Str --
    ; NOT display columns; wcwidth-style column tables are a known gap) ---
    (method pad-left (self (param n INTEGER "Target element count") (param ch CHARACTER "Padding character") (param s STRING "String to pad"))
      (doc "Left-pad s with ch until it is at least n ELEMENTS long (bytes for Str8, code points for Str) -- element count, not display columns."
        (returns STRING "s padded on the left to n elements (unchanged if already >= n)")
        (example "(Str8 pad-left 5 #\\0 \"42\")" "\"00042\""))
      (def k (%str8->int n "Str8 pad-left: count not convertible to INT"))
      (def len (self length s))
      (match ((int< len k) (str-append (self make (int- k len) ch) s)) (#t s)))

    (method pad-right (self (param n INTEGER "Target element count") (param ch CHARACTER "Padding character") (param s STRING "String to pad"))
      (doc "Right-pad s with ch until it is at least n ELEMENTS long (bytes for Str8, code points for Str) -- pad-left's missing twin."
        (returns STRING "s padded on the right to n elements (unchanged if already >= n)")
        (example "(Str8 pad-right 5 #\\0 \"42\")" "\"42000\""))
      (def k (%str8->int n "Str8 pad-right: count not convertible to INT"))
      (def len (self length s))
      (match ((int< len k) (str-append s (self make (int- k len) ch))) (#t s)))

    ; --- searching ---
    (method includes? (self (param sub STRING "Substring to search for") (param s STRING "String to search in"))
      (doc "True if sub occurs anywhere within s (empty sub always matches)."
        (returns BOOL "#t when s contains sub")
        (example "(Str8 includes? \"ll\" \"hello\")" "#t"))
      ; Boolean of the linear byte scan (#332); byte-sound for StrUtf8
      ; (see %find-bytes).  The old walk allocated a substring and ran
      ; an interpreted compare per position.
      (do (%str8-check sub "Str8 includes?: not a string")
          (%str8-check s "Str8 includes?: not a string")
          (not (null? (%str8-find-bytes sub 0 s)))))
    (method index-of (self (param sub STRING "Substring to search for") (param s STRING "String to search in"))
      (doc "The element position of sub's first occurrence in s, or nil on a miss (absence is nil, like every other index-search miss). An empty sub matches at 0."
        (returns ANY "Position, or nil")
        (example "(Str8 index-of \"ll\" \"hello\")" "2")
        (example "(null? (Str8 index-of \"zz\" \"hello\"))" "#t"))
      ; The linear byte scan directly: Str8 element positions ARE byte
      ; positions.  StrUtf8 overrides to translate the byte hit to a
      ; code-point index (#332).
      (do (%str8-check sub "Str8 index-of: not a string")
          (%str8-check s "Str8 index-of: not a string")
          (%str8-find-bytes sub 0 s)))
    (method last-index-of (self (param sub STRING "Substring to search for") (param s STRING "String to search in"))
      (doc "The element position of sub's LAST occurrence in s, or nil on a miss. An empty sub matches at the end."
        (returns ANY "Position, or nil")
        (example "(Str8 last-index-of \"l\" \"hello\")" "3")
        (example "(null? (Str8 last-index-of \"zz\" \"hello\"))" "#t"))
      (do (%str8-check sub "Str8 last-index-of: not a string")
          (%str8-check s "Str8 last-index-of: not a string")
          (self %rfind-bytes sub s)))
    (method replace (self (param old STRING "Literal substring to replace (not a regex)")
                          (param replacement STRING "Replacement")
                          (param s STRING "String to rewrite"))
      (doc "Replace every occurrence of old with new (literal, non-overlapping, left to right). Regex replacement lives on the Regex class; an empty old raises a label 'value (it would never advance)."
        (returns STRING "s with every old replaced by new")
        (example "(Str8 replace \"l\" \"L\" \"hello\")" "\"heLLo\"")
        (example "(Str8 replace \"aa\" \"b\" \"aaaa\")" "\"bb\"")
        (example "(Str8 replace \"zz\" \"b\" \"hello\")" "\"hello\""))
      (when (= (self length old) 0)
        (Err raise (lit value) "Str replace: empty search string" ()))
      (def old-len (self length old))
      ; Segments prepend into a piece list, ONE concat at the end
      ; (#333): the old accumulator re-copied all prior output per
      ; match.  s-len is hoisted (it was recomputed twice per match);
      ; the per-match tail substring the search still allocates is
      ; #332's search-cost territory, not this issue's.
      (def s-len (self length s))
      (def go (fn (loop from acc)
        (let ((i (self index-of old (self sub from (- s-len from) s))))
          (if (null? i)
            (%str-concat (%reverse (pair (self sub from (- s-len from) s) acc)))
            (loop (+ from (+ i old-len))
                  (pair replacement (pair (self sub from i s) acc)))))))
      (go 0 ()))
    (method format (self (param spec STRING "Template: literal text with {} slots; {{ and }} escape braces")
                         . (param args ANY "One value per {} slot"))
      (doc "Render args into a template (#25). A slot is {} or {:FLAGS} with FLAGS = [<|>][WIDTH][.PRECISION]: < left-aligns (default), > right-aligns, WIDTH pads with spaces to at least WIDTH ELEMENTS (bytes for Str8, code points for Str), .P renders a number with exactly P decimals (floats round; ints gain .000...). Slot/argument counts must match (label 'value otherwise). Strings render raw; other values render display-style."
        (returns STRING "The rendered string")
        (example "(Str8 format \"{} + {} = {}\" 1 2 3)" "\"1 + 2 = 3\"")
        (example "(Str8 format \"[{:>6}]\" \"ok\")" "\"[    ok]\"")
        (example "(Str8 format \"[{:<6}]\" \"ok\")" "\"[ok    ]\"")
        (example "(Str8 format \"{:.2}\" 7)" "\"7.00\"")
        (example "(Str8 format \"{{}} is a slot\")" "\"{} is a slot\""))
      (def spec-len (str-byte-len spec))
      (def %b (fn (_ i) (char->int (str-byte-ref spec i))))
      ; parse {:FLAGS} between k and close (exclusive): (align width prec)
      (def %flags (fn (_ k close)
        (def align (match
          ((>= k close) 60)
          ((= (%b k) 62) 62)                          ; >
          ((= (%b k) 60) 60)                          ; <
          (#t 60)))
        (def k2 (if (if (< k close) (or (= (%b k) 60) (= (%b k) 62)) #f) (+ k 1) k))
        (def %digits (fn (loop i acc)
          (if (if (< i close) (if (>= (%b i) 48) (<= (%b i) 57) #f) #f)
            (loop (+ i 1) (+ (* acc 10) (- (%b i) 48)))
            (pair i acc))))
        (def w (%digits k2 0))
        (def prec
          (if (if (< (first w) close) (= (%b (first w)) 46) #f)   ; .
            (rest (%digits (+ (first w) 1) 0))
            ()))
        (list align (rest w) prec)))
      ; render one value under (align width prec)
      (def %slot (fn (_ v align width prec)
        (def base
          (match
            ((null? prec) (if (str? v) v (io-display-to-str v)))
            ((eq? (type-of v) %str8-int-type)
              (if (= prec 0) (%number->str v)
                (str-append (%number->str v)
                  (str-append "." (Str8 repeat prec "0")))))
            (#t
              ; float path: the value existing means the tower is loaded
              (do
                (def scale (let go ((p prec) (acc 1)) (if (= p 0) acc (go (- p 1) (* acc 10)))))
                (def r (Float / (Float round (Float * v (Float from scale)))
                                (Float from scale)))
                (def rs (io-display-to-str r))
                (if (= prec 0) (self sub 0 (self index-of "." rs) rs)
                  (let ((dot (self index-of "." rs)))
                    (self pad-right (+ (+ dot 1) prec) #\0 rs)))))))
        (if (< (self length base) width)
          (if (= align 62)
            (self pad-left width #\space base)
            (self pad-right width #\space base))
          base)))
      (def %fmt-go (fn (loop i as acc)
        (match
          ((>= i spec-len)
            (do (unless (null? as)
                  (Err raise (lit value) "Str format: fewer {} slots than arguments" ()))
                acc))
          ((= (%b i) 123)                              ; {
            (match
              ((if (< (+ i 1) spec-len) (= (%b (+ i 1)) 123) #f)  ; {{
                (loop (+ i 2) as (str-append acc "{")))
              (#t
                (let ((close (let go ((j (+ i 1)))
                               (match
                                 ((>= j spec-len) (Err raise (lit value) "Str format: unmatched { in template" ()))
                                 ((= (%b j) 125) j)
                                 (#t (go (+ j 1)))))))
                  (do
                    (when (null? as)
                      (Err raise (lit value) "Str format: more {} slots than arguments" ()))
                    (def %fmt-spec
                      (if (if (> close (+ i 1)) (= (%b (+ i 1)) 58) #f)  ; :
                        (%flags (+ i 2) close)
                        (list 60 0 ())))
                    (loop (+ close 1) (rest as)
                          (str-append acc
                            (%slot (first as) (first %fmt-spec) (first (rest %fmt-spec)) (first (rest (rest %fmt-spec)))))))))))
          ((= (%b i) 125)                              ; }
            (if (if (< (+ i 1) spec-len) (= (%b (+ i 1)) 125) #f)
              (loop (+ i 2) as (str-append acc "}"))
              (Err raise (lit value) "Str format: unmatched } in template" ())))
          (#t
            ; copy a literal run in one slice (up to the next brace)
            (let ((end (let go ((j i))
                         (match
                           ((>= j spec-len) j)
                           ((= (%b j) 123) j)
                           ((= (%b j) 125) j)
                           (#t (go (+ j 1)))))))
              (loop end as (str-append acc (str-byte-sub spec i (- end i)))))))))
      (%fmt-go 0 args ""))

    (method starts? (self (param pfx STRING "Prefix to test for") (param s STRING "String to check"))
      (doc "True if s begins with the prefix pfx."
        (returns BOOL "#t when s starts with pfx")
        (example "(Str8 starts? \"he\" \"hello\")" "#t"))
      (self %match-bytes-at? pfx 0 s))
    (method ends?   (self (param sfx STRING "Suffix to test for") (param s STRING "String to check"))
      (doc "True if s ends with the suffix sfx."
        (returns BOOL "#t when s ends with sfx")
        (example "(Str8 ends? \"lo\" \"hello\")" "#t"))
      ; Byte lengths deliberately (#332): a byte-suffix match IS an
      ; element-suffix match for valid UTF-8, so StrUtf8 inherits this
      ; without paying its O(n) code-point length twice.
      (def s-len (str-byte-len s))
      (def sfx-len (str-byte-len sfx))
      (if (int< s-len sfx-len) #f
        (self %match-bytes-at? sfx (int- s-len sfx-len) s)))

    ; --- transformation ---
    (method reverse  (self (param s STRING "String to reverse"))
      (doc "Reverse the elements of s."
        (returns STRING "s with its elements in reverse order")
        (example "(Str8 reverse \"abc\")" "\"cba\""))
      (self ->str (%reverse (self ->list s))))
    (method ->sym (self (param s STRING "String to intern"))
      (doc "Convert a string to an interned symbol with the same name."
        (returns SYMBOL "The interned symbol")
        (example "(Str8 ->sym \"hello\")" "'hello"))
      (str->sym s))
    (method upcase (self (param s STRING "String to convert"))
      (doc "Uppercase the ASCII letters of s; other characters pass through."
        (returns STRING "s with a-z mapped to A-Z")
        (example "(Str8 upcase \"café\")" "\"CAFé\""))
      (%str8-check s "Str8: not a string")
      (%str8-recase s %str8-lower-a %str8-lower-z (int- 0 %str8-case-gap)))
    (method downcase (self (param s STRING "String to convert"))
      (doc "Lowercase the ASCII letters of s; other characters pass through."
        (returns STRING "s with A-Z mapped to a-z")
        (example "(Str8 downcase \"ABC\")" "\"abc\""))
      (%str8-check s "Str8: not a string")
      (%str8-recase s %str8-upper-a %str8-upper-z %str8-case-gap))

    ; --- trimming (whitespace is ASCII; element scanning is correct) ---
    (method trim-left (self (param s STRING "String to trim"))
      (doc "Remove leading whitespace from s."
        (returns STRING "s with leading whitespace removed")
        (example "(Str8 trim-left \"  hi\")" "\"hi\""))
      (def n (self length s))
      (def lo (%str8-ink-from s 0 n))
      (str-byte-sub s lo (int- n lo)))
    (method trim-right (self (param s STRING "String to trim"))
      (doc "Remove trailing whitespace from s."
        (returns STRING "s with trailing whitespace removed")
        (example "(Str8 trim-right \"hi  \")" "\"hi\""))
      (def n (self length s))
      (str-byte-sub s 0 (%str8-ink-to s n 0)))
    (method trim (self (param s STRING "String to trim"))
      (doc "Remove both leading and trailing whitespace from s."
        (returns STRING "s with surrounding whitespace removed")
        (example "(Str8 trim \"  hi  \")" "\"hi\""))
      (def n (self length s))
      (def lo (%str8-ink-from s 0 n))
      (str-byte-sub s lo (int- (%str8-ink-to s n lo) lo)))

    ; --- splitting (empty sep -> per element; else element search) ---
    (method wrap (self (param width INTEGER "Column limit, in bytes")
                       (param s STRING "Text to wrap"))
      (doc "Greedy word-wrap: split s on whitespace (spaces, tabs, newlines all break words) and pack words into lines at most width bytes long. A word longer than width stands alone on its own over-length line -- words are never broken (#375). Returns no empty lines; all-whitespace input gives ()."
        (returns LIST "Lines, in order")
        (example "(Str8 wrap 10 \"the quick brown fox\")" "(\"the quick\" \"brown fox\")"))
      (def words
        (List reject (fn (_ w) (str=? w ""))
          (Str8 split " "
            (Str8 replace "\t" " " (Str8 replace "\n" " " (Str8 replace "\r" " " s))))))
      (let go ((ws words) (line "") (llen 0) (acc ()))
        (match
          ((null? ws) (if (= llen 0) (%reverse acc) (%reverse (pair line acc))))
          (#t
            (let ((w (first ws)))
              (let ((wlen (Str8 length w)))
                (match
                  ((= llen 0) (go (rest ws) w wlen acc))
                  ((<= (+ llen (+ 1 wlen)) width)
                    (go (rest ws) (Str8 append line " " w) (+ llen (+ 1 wlen)) acc))
                  (#t (go (rest ws) w wlen (pair line acc)))))))))) 

    (method fill (self (param width INTEGER "Column limit, in bytes")
                       (param s STRING "Text to wrap"))
      (doc "wrap, joined back with newlines: one string, lines at most width bytes (over-length single words excepted)."
        (returns STRING "The wrapped text")
        (example "(Str8 fill 10 \"the quick brown fox\")" "\"the quick\\nbrown fox\""))
      (def lines (Str8 wrap width s))
      (if (null? lines) ""
        (List fold (fn (_ acc l) (Str8 append acc "\n" l)) (first lines) (rest lines))))

    (method split (self (param sep STRING "Separator to split on") (param s STRING "String to split"))
      (doc "Split s into a list of pieces around each occurrence of sep (empty sep splits into single elements)."
        (returns LIST "List of substrings of s between separators")
        (example "(Str8 split \",\" \"a,b,c\")" "(\"a\" \"b\" \"c\")"))
      ; Byte scan + byte slices (#332): every cut lands on a match of
      ; sep, which for valid UTF-8 is code-point aligned, so StrUtf8
      ; inherits this byte implementation soundly.  The old walk paid a
      ; substring allocation and an interpreted compare per position.
      ; The empty-sep arm stays fully dispatched: per ELEMENT is the
      ; contract (code points under StrUtf8).
      (def sep-len (str-byte-len sep))
      (def s-len (str-byte-len s))
      (match
        ((eq? sep-len 0)
          (%map (fn (_ c) (self ->str (list c))) (self ->list s)))
        (#t (do
          (def go
            (fn (go start acc)
              (def hit (%str8-find-bytes sep start s))
              (match
                ((eq? hit ())
                  (%rev-onto (pair (str-byte-sub s start (int- s-len start)) acc) ()))
                (#t (go (int+ hit sep-len)
                        (pair (str-byte-sub s start (int- hit start)) acc))))))
          (go 0 ())))))))

(doc (provide x/protocol/str/str8 Str8 str-find-byte)
  (note "The 8-bit byte view. Use (Str8 length s), (Str8 upcase s), etc.; (help Str8) lists every method, (help Str8 method) shows one.")
  (example "(Str8 upcase \"abc\")" "\"ABC\"")
  "The 8-bit byte string protocol (a Seq subclass) with the full string method suite.")
