; codec/layout.x -- Layout: a document laid out on any surface.
;
; (Layout make BLOCKS WIDTH SURFACE) lays out a document, as (Markdown
; parse) and (Html parse) answer one, WIDTH units wide.  What a unit is, is
; the surface's: a terminal's is a cell, a window's a pixel.  A surface is
; what the layout asks to measure with, (Layout surface) makes one of seven
; functions:
;
;   (font STYLE LEVEL MONO?)  the font text in STYLE (x/tui/style) is set
;                             in: LEVEL 0 for running text, 1 to 6 in a
;                             heading; MONO? for code.  Any value: the
;                             layout hands it back and keeps it in a run.
;   (width TEXT FONT)         TEXT's width in FONT
;   (fit TEXT LIMIT FONT)     the end of the bytes of TEXT, whole
;                             characters, no wider than LIMIT; nil has the
;                             layout find it with (width)
;   (height FONT)             a line of FONT's height
;   (ascent FONT)             from the top of that line to its baseline
;   (picture DESTINATION)     a picture's (WIDTH . HEIGHT), or nil for one
;                             set as its alternative text; nil for none
;   (heading LEVEL)           the style of a heading's text; nil for bold
;
; A layout is lines and rules.  A line is (Y X HEIGHT ASCENT RUNS): where
; its top left corner is, how high it is and where its baseline is below
; its top, and its runs in order.  A run is (X WIDTH TEXT FONT STYLE
; LINK): X from the line's own, TEXT a string, or (image DESTINATION ALT
; WIDTH HEIGHT) for a picture, which stands on the baseline; LINK the
; number of the link it belongs to, or nil.  Lines are in order of Y, and
; the cells of a table's row are lines of one Y.  A rule is (KIND X Y
; WIDTH HEIGHT), KIND h or v: the box a line is drawn along the middle
; of, across or down.  A block quote has a rule down its left, a table one
; between two columns and one under its header row, and a thematic break
; is one.
;
; Text is laid out as x/tui/page lays it out, which with a terminal's
; surface this agrees with a line for a line: paragraphs and headings
; wrapped at spaces, a word wider than the page broken where it runs out;
; code kept a line a line; list items after their markers; a table's
; columns as wide as their widest cells when they fit and sharing the
; width when they do not; the height of a line of running text between two
; blocks, none in a tight list.  Indents and the gaps of a table are
; counted in the width of a 0 in the running text's font.
;
; Links and form fields are numbered together from 0 in the order they
; appear, each kept as (DESTINATION TITLE BOXES): BOXES the (X Y WIDTH
; HEIGHT) places its runs take.
;
; A picture wider than the layout is made as wide, its height in
; proportion; one wider than the cell or item it is in is not.

(module x/codec/layout)
(import x/type/class)
(import x/type/vector)
(import x/codec/utf8 utf8-width)
(import x/tui/width text-width)
(import x/tui/style)
(import x/protocol/str/str8 str-find-byte)
(import x/sys/gc)
(import x/sys/posix sys-clock)

(import x/core/doors char->int int& int* int+ int- int/ int< int= int| obj-make obj-ref obj-set! str-byte-len str-byte-ref str-byte-sub)
(def %ly-cvt (prim-ref (lit convert) (lit to)))
(def %ly-string (Type named STRING))
(def %ly-num (fn (_ n) (%ly-cvt n %ly-string 10)))
(def %ly-vector ((prim-ref (lit type) (lit of)) (Vector make 0 ())))

(def %ly-emph (Style make (lit (italic)) () ()))
(def %ly-strong (Style make (lit (bold)) () ()))
(def %ly-code (Style make () 6 ()))
(def %ly-link (Style make (lit (underline)) 12 ()))
(def %ly-field (Style make (lit (bold)) 12 ()))
(def %ly-dim (Style make (lit (dim)) () ()))
(def %ly-attr-bits 63)

; A vector of N slots, each nil, read from 1.
(def %ly-make
  (fn (_ n)
    ((fn (_ v)
       (obj-set! v 0 n)
       ((fn (go k) (match ((int< n k) v) (#t (do (obj-set! v k ()) (go (int+ k 1)))))) 1))
     (obj-make %ly-vector (int+ n 1)))))
(def %ly-2nd (fn (_ l) (first (rest l))))
(def %ly-3rd (fn (_ l) (first (rest (rest l)))))
(def %ly-4th (fn (_ l) (first (rest (rest (rest l))))))
(def %ly-5th (fn (_ l) (first (rest (rest (rest (rest l)))))))
(def %ly-6th (fn (_ l) (first (rest (rest (rest (rest (rest l))))))))
(def %ly-nth (fn (self k l) (match ((int= k 0) (first l)) (#t (self (int+ k -1) (rest l))))))
(def %ly-onto (fn (self l acc) (match ((eq? l ()) acc) (#t (self (rest l) (pair (first l) acc))))))
(def %ly-rev (fn (_ l) (%ly-onto l ())))
(def %ly-map-onto (fn (self f l acc) (match ((eq? l ()) acc) (#t (self f (rest l) (pair (f (first l)) acc))))))
(def %ly-map (fn (_ f l) (%ly-rev (%ly-map-onto f l ()))))
(def %ly-len-from (fn (self l n) (match ((eq? l ()) n) (#t (self (rest l) (int+ n 1))))))
(def %ly-len (fn (_ l) (%ly-len-from l 0)))
(def %ly-max (fn (_ a b) (match ((int< a b) b) (#t a))))
(def %ly-repeat (fn (self s n) (match ((int< n 1) "") (#t (%str-concat (list s (self s (int+ n -1))))))))
; L as a vector, its elements from slot 1.
(def %ly-vec
  (fn (_ l)
    ((fn (_ v) ((fn (go l k) (match ((eq? l ()) v) (#t (do (obj-set! v k (first l)) (go (rest l) (int+ k 1)))))) l 1))
     (%ly-make (%ly-len l)))))

; No collect runs by itself (x/sys/gc).  As x/tui/page does, a layout
; collects when it has run twice as long as its last collect took.
(def %ly-since 0)
(def %ly-cost 0)
(def %ly-start! (fn (_) (set! %ly-since (sys-clock))))
(def %ly-tidy!
  (fn (_)
    ((fn (_ now)
       (match ((int< (int- now %ly-since) (int+ %ly-cost %ly-cost)) ())
              (#t (do (Heap collect)
                      (set! %ly-since (sys-clock))
                      (set! %ly-cost (int- %ly-since now))))))
     (sys-clock))))

; INNER's attributes added to OUTER's; INNER's colours where it has them.
(def %ly-merge
  (fn (_ outer inner)
    (def fg (fn (_ s) (int& s 130816)))
    (def bg (fn (_ s) (int& s 66977792)))
    (int| (int| (int& (int| outer inner) %ly-attr-bits)
                (match ((int= (fg inner) 0) (fg outer)) (#t (fg inner))))
          (match ((int= (bg inner) 0) (bg outer)) (#t (bg inner))))))

; --- the surface -----------------------------------------------------------
; A surface is a vector: 1 font, 2 width, 3 fit, 4 height, 5 ascent,
; 6 picture, 7 heading.
(def %ly-width (fn (_ sf text font) ((obj-ref sf 2) text font)))
; The end of the bytes of TEXT, whole characters, no wider than LIMIT in
; FONT, found a character at a time.
(def %ly-fit-by-width
  (fn (_ sf text limit font)
    (def n (str-byte-len text))
    ((fn (go e)
       (match ((int= e n) e)
              (#t ((fn (_ next)
                     (match ((int< limit (%ly-width sf (str-byte-sub text 0 next) font)) e) (#t (go next))))
                   (int+ e (utf8-width text e))))))
     0)))
(def %ly-fit
  (fn (_ sf text limit font)
    (match ((null? (obj-ref sf 3)) (%ly-fit-by-width sf text limit font))
           (#t ((obj-ref sf 3) text limit font)))))
(def %ly-picture (fn (_ sf dest) (match ((null? (obj-ref sf 6)) ()) (#t ((obj-ref sf 6) dest)))))
(def %ly-heading (fn (_ sf level) (match ((null? (obj-ref sf 7)) %ly-strong) (#t ((obj-ref sf 7) level)))))

; What a layout holds as it is made is a vector: 1 the surface, 2 the lines
; made, last first, 3 the rules, last first, 4 the links, a cell holding
; their (DESTINATION TITLE) entries, last first, and how many, 5 the
; running text's face, 6 the width of its 0, 7 the height of its line,
; 8 the highest line made, 9 the faces asked for, 10 the layout's width.
;
; A face is what the layout keeps of a font: (FONT ASCENT DESCENT SPACE),
; SPACE a space's width in it.  The surface is asked once for each style,
; level and kind of text met.
(def %ly-face-make
  (fn (_ sf style level mono)
    ((fn (_ font)
       ((fn (_ h a) (list font a (int- h a) (%ly-width sf " " font)))
        ((obj-ref sf 4) font) ((obj-ref sf 5) font)))
     ((obj-ref sf 1) style level mono))))
(def %ly-face
  (fn (_ st style level mono)
    ((fn (go l)
       (match
         ((eq? l ())
           ((fn (_ f) (obj-set! st 9 (pair (list style level mono f) (obj-ref st 9))) f)
            (%ly-face-make (obj-ref st 1) style level mono)))
         ((match ((int= (first (first l)) style)
                   (match ((int= (%ly-2nd (first l)) level) (eq? (%ly-3rd (first l)) mono)) (#t #f)))
                 (#t #f))
           (%ly-4th (first l)))
         (#t (go (rest l)))))
     (obj-ref st 9))))
(def %ly-font (fn (_ face) (first face)))
(def %ly-asc (fn (_ face) (%ly-2nd face)))
(def %ly-desc (fn (_ face) (%ly-3rd face)))
(def %ly-space-width (fn (_ face) (%ly-4th face)))

; --- inlines to pieces -----------------------------------------------------
; Inlines become pieces, (TEXT STYLE LINK FACE), and (lit br) for a hard
; break, onto OUT, last first.  A piece with a fifth part, a field's or a
; picture's, is never split; a picture's TEXT is its (image ...).
(def %ly-plain
  (fn (self inl)
    (%str-concat
      (%ly-map (fn (_ x)
                 (match ((str? x) x)
                        ((eq? (first x) (lit code)) (%ly-2nd x))
                        ((match ((eq? (first x) (lit link)) #t) ((eq? (first x) (lit image)) #t) (#t #f))
                          (self (%ly-4th x)))
                        ((match ((eq? (first x) (lit emph)) #t) ((eq? (first x) (lit strong)) #t) (#t #f))
                          (self (%ly-2nd x)))
                        ((eq? (first x) (lit styled)) (self (%ly-3rd x)))
                        ((match ((eq? (first x) (lit softbreak)) #t) ((eq? (first x) (lit hardbreak)) #t) (#t #f)) " ")
                        (#t "")))
               inl))))
(def %ly-file-link!
  (fn (_ links dest title)
    (%set-first! links (pair (list dest title) (first links)))
    (%set-rest! links (int+ (rest links) 1))
    (int+ (rest links) -1)))
; The field F as text, as x/tui/page draws one: nil for a hidden field.
(def %ly-field-width 20)
(def %ly-field-text
  (fn (_ f)
    (def type (%ly-2nd f))
    (def value (%ly-4th f))
    (def padded (fn (_ s) (%str-concat (list s (%ly-repeat "_" (int+ %ly-field-width (int- 0 (text-width s))))))))
    (def label
      (fn (go opts)
        (match ((eq? opts ()) value)
               ((str=? (first (first opts)) value) (rest (first opts)))
               (#t (go (rest opts))))))
    (match
      ((eq? type (lit hidden)) ())
      ((eq? type (lit checkbox)) (match ((%ly-5th f) "[X]") (#t "[ ]")))
      ((eq? type (lit radio)) (match ((%ly-5th f) "(*)") (#t "( )")))
      ((eq? type (lit select)) (%str-concat (list "[" (label (%ly-6th f)) "]")))
      ((eq? type (lit submit))
        ((fn (_ l) (%str-concat (list "[" (match ((str=? l "") "Submit") (#t l)) "]"))) (label (%ly-6th f))))
      ((eq? type (lit button)) (%str-concat (list "[" (label (%ly-6th f)) "]")))
      ((eq? type (lit password)) (padded (%ly-repeat "*" (text-width value))))
      (#t (padded (Str8 replace "\n" " " value))))))
; A picture SIZE, (WIDTH . HEIGHT), no wider than LIMIT, its height in
; proportion.
(def %ly-held
  (fn (_ size limit)
    (match ((int< limit (first size))
             (pair limit (%ly-max 1 (int/ (int* (rest size) limit) (first size)))))
           (#t size))))
(def %ly-image-piece
  (fn (_ st x style level link)
    (def alt (%ly-plain (%ly-4th x)))
    ((fn (_ size)
       (match
         ((null? size)
           (list (%str-concat (list "[" (match ((str=? alt "") "image") (#t alt)) "]"))
                 style link (%ly-face st style level #f)))
         (#t ((fn (_ held)
                (list (list (lit image) (%ly-2nd x) alt (first held) (rest held))
                      style link (%ly-face st style level #f) (lit whole)))
              (%ly-held size (obj-ref st 10))))))
     (%ly-picture (obj-ref st 1) (%ly-2nd x)))))
(def %ly-pieces
  (fn (self st inl style face link level out)
    (def under (fn (_ inner inl link out) (self st inl inner (%ly-face st inner level #f) link level out)))
    (match
      ((eq? inl ()) out)
      (#t ((fn (_ x)
             (self st (rest inl) style face link level
               (match
                 ((str? x) (pair (list x style link face) out))
                 (#t ((fn (_ t)
                        (match
                          ((eq? t (lit emph)) (under (%ly-merge style %ly-emph) (%ly-2nd x) link out))
                          ((eq? t (lit strong)) (under (%ly-merge style %ly-strong) (%ly-2nd x) link out))
                          ((eq? t (lit styled)) (under (%ly-merge style (%ly-2nd x)) (%ly-3rd x) link out))
                          ((eq? t (lit code))
                            ((fn (_ s) (pair (list (%ly-2nd x) s link (%ly-face st s level #t)) out))
                             (%ly-merge style %ly-code)))
                          ((eq? t (lit link))
                            (under (%ly-merge style %ly-link) (%ly-4th x)
                                   (%ly-file-link! (obj-ref st 4) (%ly-2nd x) (%ly-3rd x)) out))
                          ((eq? t (lit image))
                            ((fn (_ s)
                               (pair (%ly-image-piece st x s level (%ly-file-link! (obj-ref st 4) (%ly-2nd x) (%ly-3rd x)))
                                     out))
                             (%ly-merge style %ly-link)))
                          ((eq? t (lit softbreak)) (pair (list " " style link face) out))
                          ((eq? t (lit hardbreak)) (pair (lit br) out))
                          ((eq? t (lit field))
                            ((fn (_ shown)
                               (match ((eq? shown ()) out)
                                      (#t ((fn (_ s)
                                             (pair (list shown s (%ly-file-link! (obj-ref st 4) x ()) (%ly-face st s level #f) (lit whole))
                                                   out))
                                           (%ly-merge style %ly-field)))))
                             (%ly-field-text x)))
                          (#t out)))
                      (first x))))))
           (first inl))))))

; --- pieces to tokens ------------------------------------------------------
; Tokens: (w FRAGMENTS) a word, its pieces in order, each (TEXT STYLE LINK
; WIDTH FACE); (s STYLE LINK FACE) the space between two words; (lit br).
; OUT last first.
(def %ly-space
  (fn (_ style link face out)
    (match ((match ((eq? out ()) #t) ((eq? (first out) (lit br)) #f) (#t (eq? (first (first out)) (lit s)))) out)
           (#t (pair (list (lit s) style link face) out)))))
(def %ly-word (fn (_ frags out) (match ((eq? frags ()) out) (#t (pair (list (lit w) (%ly-rev frags)) out)))))
(def %ly-frag
  (fn (_ st text style link face)
    (list text style link
          (match ((str? text) (%ly-width (obj-ref st 1) text (%ly-font face))) (#t (%ly-4th text)))
          face)))
; Piece TEXT's bytes from I to N split at spaces: (FRAGS . OUT) after.
(def %ly-split
  (fn (self st text style link face i n frags out)
    (def at (str-find-byte text 32 i))
    (def e (match ((eq? at ()) n) (#t at)))
    (def word (match ((int= e i) frags)
                     (#t (pair (%ly-frag st (str-byte-sub text i (int- e i)) style link face) frags))))
    (match ((eq? at ()) (pair word out))
           (#t (self st text style link face (int+ at 1) n () (%ly-space style link face (%ly-word word out)))))))
(def %ly-tokens
  (fn (self st pieces frags out)
    (match
      ((eq? pieces ()) (%ly-rev (%ly-word frags out)))
      ((eq? (first pieces) (lit br)) (self st (rest pieces) () (pair (lit br) (%ly-word frags out))))
      ((eq? (rest (rest (rest (rest (first pieces))))) ())
        ((fn (_ p)
           ((fn (_ done) (self st (rest pieces) (first done) (rest done)))
            (%ly-split st (first p) (%ly-2nd p) (%ly-3rd p) (%ly-4th p) 0 (str-byte-len (first p)) frags out)))
         (first pieces)))
      (#t ((fn (_ p) (self st (rest pieces) (pair (%ly-frag st (first p) (%ly-2nd p) (%ly-3rd p) (%ly-4th p)) frags) out))
           (first pieces))))))

; --- tokens to lines -------------------------------------------------------
(def %ly-frags-width
  (fn (self frags) (match ((eq? frags ()) 0) (#t (int+ (%ly-4th (first frags)) (self (rest frags)))))))
; Tokens laid out WIDTH wide: lines, in order, each (HEIGHT ASCENT RUNS
; WIDTH), its runs' X from 0.  What the wrap holds as it goes is a vector:
; 1 the lines made, last first, 2 the runs of the line being made, last
; first, 3 how wide it is so far, 4 the space owed before the next word, or
; nil, 5 the width, 6 the surface, 7 and 8 the line's ascent and descent so
; far, 9 the face a line with no run takes its height from.
(def %lw-finish!
  (fn (_ ws)
    ((fn (_ a d)
       (obj-set! ws 1 (pair (list (int+ a d) a (%ly-rev (obj-ref ws 2)) (obj-ref ws 3)) (obj-ref ws 1))))
     (match ((eq? (obj-ref ws 2) ()) (%ly-asc (obj-ref ws 9))) (#t (obj-ref ws 7)))
     (match ((eq? (obj-ref ws 2) ()) (%ly-desc (obj-ref ws 9))) (#t (obj-ref ws 8))))
    (obj-set! ws 2 ()) (obj-set! ws 3 0) (obj-set! ws 4 ()) (obj-set! ws 7 0) (obj-set! ws 8 0)))
(def %lw-run!
  (fn (_ ws text style link w face)
    (obj-set! ws 2 (pair (list (obj-ref ws 3) w text (%ly-font face) style link) (obj-ref ws 2)))
    (obj-set! ws 3 (int+ (obj-ref ws 3) w))
    (match ((str? text)
             (do (obj-set! ws 7 (%ly-max (obj-ref ws 7) (%ly-asc face)))
                 (obj-set! ws 8 (%ly-max (obj-ref ws 8) (%ly-desc face)))))
           (#t (obj-set! ws 7 (%ly-max (obj-ref ws 7) (%ly-5th text)))))))
; A fragment wider than what is left of the line, broken where it runs
; out; one never split is put as it is.
(def %lw-broken!
  (fn (self ws f)
    (def s (first f))
    (def face (%ly-5th f))
    (def w-of (fn (_ t) (%ly-width (obj-ref ws 6) t (%ly-font face))))
    (match
      ((not (str? s)) (%lw-run! ws s (%ly-2nd f) (%ly-3rd f) (%ly-4th f) face))
      (#t
        ((fn (_ e)
           (match
             ((int= e (str-byte-len s)) (%lw-run! ws s (%ly-2nd f) (%ly-3rd f) (w-of s) face))
             ((match ((int= e 0) (int= (obj-ref ws 3) 0)) (#t #f))
               ((fn (_ c)
                  (%lw-run! ws (str-byte-sub s 0 c) (%ly-2nd f) (%ly-3rd f) (w-of (str-byte-sub s 0 c)) face)
                  (%lw-finish! ws)
                  (self ws (list (str-byte-sub s c (int- (str-byte-len s) c)) (%ly-2nd f) (%ly-3rd f) 0 face)))
                (utf8-width s 0)))
             (#t (do (match ((int< 0 e) (%lw-run! ws (str-byte-sub s 0 e) (%ly-2nd f) (%ly-3rd f) (w-of (str-byte-sub s 0 e)) face))
                            (#t ()))
                     (%lw-finish! ws)
                     (self ws (list (str-byte-sub s e (int- (str-byte-len s) e)) (%ly-2nd f) (%ly-3rd f) 0 face))))))
         (%ly-fit (obj-ref ws 6) s (int- (obj-ref ws 5) (obj-ref ws 3)) (%ly-font face)))))))
(def %lw-broken-each!
  (fn (self ws frags) (match ((eq? frags ()) ()) (#t (do (%lw-broken! ws (first frags)) (self ws (rest frags)))))))
(def %lw-run-each!
  (fn (self ws frags)
    (match ((eq? frags ()) ())
           (#t (do ((fn (_ f) (%lw-run! ws (first f) (%ly-2nd f) (%ly-3rd f) (%ly-4th f) (%ly-5th f))) (first frags))
                   (self ws (rest frags)))))))
; A word's fragments, W wide in all, put on the line, or on the next when
; they do not fit after what is there.
(def %lw-word!
  (fn (_ ws frags w)
    (def gap (obj-ref ws 4))
    (def gap-width (match ((eq? gap ()) 0) (#t (%ly-space-width (%ly-4th gap)))))
    (match ((match ((int< 0 (obj-ref ws 3)) (int< (obj-ref ws 5) (int+ (obj-ref ws 3) (int+ gap-width w)))) (#t #f))
             (%lw-finish! ws))
           (#t ()))
    (match ((match ((eq? gap ()) #f) (#t (int< 0 (obj-ref ws 3))))
             (%lw-run! ws " " (%ly-2nd gap) (%ly-3rd gap) gap-width (%ly-4th gap)))
           (#t ()))
    (obj-set! ws 4 ())
    (match ((int< (obj-ref ws 5) (int+ (obj-ref ws 3) w)) (%lw-broken-each! ws frags))
           (#t (%lw-run-each! ws frags)))))
(def %lw-tokens!
  (fn (self ws ts)
    (match
      ((eq? ts ()) ())
      (#t (do (match ((eq? (first ts) (lit br)) (%lw-finish! ws))
                     ((eq? (first (first ts)) (lit s)) (match ((int< 0 (obj-ref ws 3)) (obj-set! ws 4 (first ts))) (#t ())))
                     (#t (%lw-word! ws (%ly-2nd (first ts)) (%ly-frags-width (%ly-2nd (first ts))))))
              (self ws (rest ts)))))))
(def %ly-wrap
  (fn (_ st tokens width face)
    (def ws (%ly-make 9))
    (obj-set! ws 3 0) (obj-set! ws 5 width) (obj-set! ws 6 (obj-ref st 1))
    (obj-set! ws 7 0) (obj-set! ws 8 0) (obj-set! ws 9 face)
    (%lw-tokens! ws tokens)
    (match ((match ((eq? (obj-ref ws 2) ()) (eq? (obj-ref ws 1) ())) (#t #f)) ()) (#t (%lw-finish! ws)))
    (%ly-rev (obj-ref ws 1))))
; INL's tokens in STYLE at heading LEVEL, and the face they start in.
(def %ly-inline-tokens
  (fn (_ st inl style level)
    ((fn (_ face) (%ly-tokens st (%ly-rev (%ly-pieces st inl style face () level ())) () ()))
     (%ly-face st style level #f))))

; --- placing ---------------------------------------------------------------
(def %ly-line! (fn (_ st line) (obj-set! st 2 (pair line (obj-ref st 2))) (obj-set! st 8 (%ly-max (obj-ref st 8) (%ly-3rd line)))))
(def %ly-rule! (fn (_ st kind x y w h) (obj-set! st 3 (pair (list kind x y w h) (obj-ref st 3)))))
; Wrapped LINES put at X from Y down: the Y after the last.
(def %ly-place!
  (fn (self st lines x y)
    (match ((eq? lines ()) y)
           (#t (do (%ly-line! st (list y x (first (first lines)) (%ly-2nd (first lines)) (%ly-3rd (first lines))))
                   (self st (rest lines) x (int+ y (first (first lines)))))))))
(def %ly-body (fn (_ st) (obj-ref st 5)))
(def %ly-en (fn (_ st) (obj-ref st 6)))
(def %ly-line-height (fn (_ st) (obj-ref st 7)))

; --- text lines ------------------------------------------------------------
; TEXT's lines, tabs to the next stop of four characters, the last end
; adding none.
(def %ly-col-after
  (fn (_ s i n)
    ((fn (_ b) (match ((int= (int& b 192) 128) n) (#t (int+ n 1)))) (char->int (str-byte-ref s i)))))
(def %ly-cols
  (fn (self s i e n) (match ((int= i e) n) (#t (self s (int+ i 1) e (%ly-col-after s i n))))))
(def %ly-expand
  (fn (self s i col out)
    ((fn (_ at)
       (match ((eq? at ()) (%str-concat (%ly-rev (pair (str-byte-sub s i (int- (str-byte-len s) i)) out))))
              (#t ((fn (_ c)
                     (self s (int+ at 1) (int+ c (int- 4 (int& c 3)))
                           (pair (%ly-repeat " " (int- 4 (int& c 3))) (pair (str-byte-sub s i (int- at i)) out))))
                   (%ly-cols s i at col)))))
     (str-find-byte s 9 i))))
(def %ly-text-line
  (fn (_ l) (match ((eq? (str-find-byte l 9 0) ()) l) (#t (%ly-expand l 0 0 ())))))
(def %ly-text-lines
  (fn (_ text)
    ((fn (go i out)
       ((fn (_ at)
          (match ((eq? at ())
                   (%ly-rev (match ((int= i (str-byte-len text)) out)
                                   (#t (pair (%ly-text-line (str-byte-sub text i (int- (str-byte-len text) i))) out)))))
                 (#t (go (int+ at 1) (pair (%ly-text-line (str-byte-sub text i (int- at i))) out)))))
        (str-find-byte text 10 i)))
     0 ())))
; TEXT's lines put at X from Y down, each one run in STYLE and code's
; font, not wrapped: the Y after the last.
(def %ly-kept!
  (fn (_ st text style x y)
    (def face (%ly-face st style 0 #t))
    (def h (int+ (%ly-asc face) (%ly-desc face)))
    ((fn (go ls y)
       (match ((eq? ls ()) y)
              (#t (do (%ly-tidy!)
                      (%ly-line! st (list y x h (%ly-asc face)
                                          (list (list 0 (%ly-width (obj-ref st 1) (first ls) (%ly-font face)) (first ls) (%ly-font face) style ()))))
                      (go (rest ls) (int+ y h))))))
     (%ly-text-lines text) y)))

; --- tables ----------------------------------------------------------------
; The widest line TOKENS make laid out with no limit.
(def %ly-natural
  (fn (_ st tokens face)
    ((fn (go ls w) (match ((eq? ls ()) w) (#t (go (rest ls) (%ly-max w (%ly-4th (first ls)))))))
     (%ly-wrap st tokens 1000000000 face) 0)))
; COLS, ((K . NATURAL) ...), given widths that fill AVAIL: a column no wider
; than an even share keeps its natural width, and the rest share what is
; left, the first of them a unit more where it does not divide.  OUT
; ((K . WIDTH) ...).
(def %ly-share
  (fn (self cols avail out)
    (match
      ((eq? cols ()) out)
      (#t ((fn (_ share)
             ((fn (_ small)
                (match
                  ((eq? small ())
                    ((fn (go cs extra out)
                       (match ((eq? cs ()) out)
                              (#t (go (rest cs) (int+ extra -1)
                                      (pair (pair (first (first cs)) (match ((int< 0 extra) (int+ share 1)) (#t share))) out)))))
                     cols (int+ avail (int- 0 (int* share (%ly-len cols)))) out))
                  (#t (self ((fn (go cs) (match ((eq? cs ()) ()) ((int< share (rest (first cs))) (pair (first cs) (go (rest cs)))) (#t (go (rest cs)))))
                             cols)
                            (int+ avail (int- 0 ((fn (go cs) (match ((eq? cs ()) 0) (#t (int+ (rest (first cs)) (go (rest cs)))))) small)))
                            (%ly-onto small out)))))
              ((fn (go cs) (match ((eq? cs ()) ()) ((int< share (rest (first cs))) (go (rest cs))) (#t (pair (first cs) (go (rest cs))))))
               cols)))
           (%ly-max 1 (int/ avail (%ly-len cols))))))))
(def %ly-assq (fn (self k l) (match ((eq? l ()) ()) ((int= k (first (first l))) (first l)) (#t (self k (rest l))))))
; A table put at X from Y down, WIDTH wide at most: the Y after it.  Its
; columns are three of the running text's 0 apart, a rule down the middle
; of each gap and one across under a header row.
(def %ly-table!
  (fn (_ st b x width y)
    (def header (%ly-2nd b))
    (def en (%ly-en st))
    (def ncols ((fn (go rs n) (match ((eq? rs ()) n) (#t (go (rest rs) (%ly-max n (%ly-len (first rs)))))))
                (%ly-4th b) (%ly-len (%ly-3rd b))))
    (def padded (fn (self l n) (match ((int< n 1) ()) ((eq? l ()) (pair () (self l (int+ n -1)))) (#t (pair (first l) (self (rest l) (int+ n -1)))))))
    (def aligns (padded (%ly-3rd b) ncols))
    (def head-face (%ly-face st %ly-strong 0 #f))
    ; Each cell's tokens, the links filed in reading order.
    (def rows
      ((fn (go rs head acc)
         (match ((eq? rs ()) (%ly-rev acc))
                (#t (go (rest rs) #f
                        (pair (%ly-map (fn (_ c) (%ly-inline-tokens st c (match (head %ly-strong) (#t 0)) 0))
                                       (padded (first rs) ncols))
                              acc)))))
       (%ly-4th b) header ()))
    (def naturals
      ((fn (go k)
         (match ((int= k ncols) ())
                (#t (pair ((fn (walk rs head w)
                             (match ((eq? rs ()) w)
                                    (#t (walk (rest rs) #f
                                              (%ly-max w (%ly-natural st (%ly-nth k (first rs)) (match (head head-face) (#t (%ly-body st)))))))))
                           rows header 1)
                          (go (int+ k 1))))))
       0))
    (def avail (int+ width (int- 0 (int* (int* 3 en) (int+ ncols -1)))))
    (def total ((fn (go l) (match ((eq? l ()) 0) (#t (int+ (first l) (go (rest l)))))) naturals))
    (def span (fn (_ ws) (int+ ((fn (go l) (match ((eq? l ()) 0) (#t (int+ (first l) (go (rest l)))))) ws) (int* (int* 3 en) (int+ ncols -1)))))
    (def widths
      (match ((int< avail total)
               ((fn (_ given) ((fn (go k) (match ((int= k ncols) ()) (#t (pair (rest (%ly-assq k given)) (go (int+ k 1)))))) 0))
                (%ly-share ((fn (go l k) (match ((eq? l ()) ()) (#t (pair (pair k (first l)) (go (rest l) (int+ k 1)))))) naturals 0)
                           avail ())))
             (#t naturals)))
    ; A row's cells put from Y down: the Y after it.  Line I of each cell
    ; is as high as the highest of them.
    (def row!
      (fn (_ cells head y)
        (def face (match (head head-face) (#t (%ly-body st))))
        (def cell-lines ((fn (go cs ws) (match ((eq? cs ()) ()) (#t (pair (%ly-wrap st (first cs) (first ws) face) (go (rest cs) (rest ws))))))
                         cells widths))
        (def height (%ly-max 1 ((fn (go l n) (match ((eq? l ()) n) (#t (go (rest l) (%ly-max n (%ly-len (first l))))))) cell-lines 0)))
        ((fn (go i ls y)
           (match
             ((int= i height) y)
             (#t ((fn (_ h a)
                    ((fn (put ls ws as cx)
                       (match ((eq? ls ()) ())
                              (#t (do (match ((eq? (first ls) ()) ())
                                             (#t ((fn (_ line gap)
                                                    (%ly-line! st (list y
                                                                        (int+ cx (match ((eq? (first as) (lit right)) gap)
                                                                                        ((eq? (first as) (lit center)) (int/ gap 2))
                                                                                        (#t 0)))
                                                                        h a (%ly-3rd line))))
                                                  (first (first ls)) (int- (first ws) (%ly-4th (first (first ls)))))))
                                      (put (rest ls) (rest ws) (rest as) (int+ cx (int+ (first ws) (int* 3 en))))))))
                     ls widths aligns x)
                    (go (int+ i 1) (%ly-map (fn (_ l) (match ((eq? l ()) ()) (#t (rest l)))) ls) (int+ y h)))
                  ((fn (walk ls h) (match ((eq? ls ()) (match ((int= h 0) (%ly-line-height st)) (#t h)))
                                          ((eq? (first ls) ()) (walk (rest ls) h))
                                          (#t (walk (rest ls) (%ly-max h (first (first (first ls))))))))
                   ls 0)
                  ((fn (walk ls a) (match ((eq? ls ()) (match ((int= a 0) (%ly-asc (%ly-body st))) (#t a)))
                                          ((eq? (first ls) ()) (walk (rest ls) a))
                                          (#t (walk (rest ls) (%ly-max a (%ly-2nd (first (first ls))))))))
                   ls 0)))))
         0 cell-lines y)))
    (def end
      ((fn (go rs head y)
         (match ((eq? rs ()) y)
                (#t ((fn (_ y)
                       (%ly-tidy!)
                       (match (head (do (%ly-rule! st (lit h) x y (span widths) (%ly-line-height st))
                                        (go (rest rs) #f (int+ y (%ly-line-height st)))))
                              (#t (go (rest rs) #f y))))
                     (row! (first rs) head y)))))
       rows header y))
    ; The rules between columns, each as high as the table.
    ((fn (go ws cx)
       (match ((eq? ws ()) ())
              ((eq? (rest ws) ()) ())
              (#t (do (%ly-rule! st (lit v) (int+ cx (int+ (first ws) en)) y en (int- end y))
                      (go (rest ws) (int+ cx (int+ (first ws) (int* 3 en))))))))
     widths x)
    end))

; --- blocks ----------------------------------------------------------------
(def %ly-bullets (list "•" "◦"))
; The line among those made since BEFORE whose top is Y: the first made.
(def %ly-line-at
  (fn (_ st before y)
    ((fn (go l found)
       (match ((eq? l before) found)
              ((int= (first (first l)) y) (go (rest l) (first l)))
              (#t (go (rest l) found))))
     (obj-ref st 2) ())))
; Item ITEM of the list B, its K-th, put at X from Y down: the Y after it.
; The marker's line is made first, to keep the lines in order, and given
; the height and baseline of the item's first line once that is made.
(def %ly-item!
  (fn (_ st b item k x width y depth)
    (def body (%ly-body st))
    (def marker (match ((%ly-2nd b) (%str-concat (list (%ly-num (int+ (%ly-3rd b) k)) ". ")))
                       (#t (%str-concat (list (%ly-nth (int& depth 1) %ly-bullets) " ")))))
    (def mw (%ly-width (obj-ref st 1) marker (%ly-font body)))
    (def line (list y x (%ly-line-height st) (%ly-asc body) (list (list 0 mw marker (%ly-font body) 0 ()))))
    (%ly-line! st line)
    (def mark (obj-ref st 2))
    (def end (%ly-blocks! st item (int+ x mw) (int- width mw) y (int+ depth 1) (%ly-4th b)))
    ((fn (_ top)
       (match ((null? top) ())
              (#t (do (%set-first! (rest (rest line)) (%ly-3rd top))
                      (%set-first! (rest (rest (rest line))) (%ly-4th top))))))
     (%ly-line-at st mark y))
    (match ((int= end y) (int+ y (%ly-line-height st))) (#t end))))
; Block B put at X from Y down, WIDTH wide: the Y after it.
(def %ly-block!
  (fn (self st b x width y depth)
    (def t (first b))
    (def inline!
      (fn (_ inl style level)
        (%ly-place! st (%ly-wrap st (%ly-inline-tokens st inl style level) width (%ly-face st style level #f)) x y)))
    (match
      ((eq? t (lit paragraph)) (inline! (%ly-2nd b) 0 0))
      ((eq? t (lit heading)) (inline! (%ly-3rd b) (%ly-heading (obj-ref st 1) (%ly-2nd b)) (%ly-2nd b)))
      ((eq? t (lit code-block)) (%ly-kept! st (%ly-3rd b) %ly-code x y))
      ((eq? t (lit html-block)) (%ly-kept! st (%ly-2nd b) %ly-dim x y))
      ((eq? t (lit thematic-break))
        (do (%ly-rule! st (lit h) x y width (%ly-line-height st))
            (int+ y (%ly-line-height st))))
      ((eq? t (lit table)) (%ly-table! st b x width y))
      ((eq? t (lit block-quote))
        ((fn (_ end)
           ((fn (_ end) (%ly-rule! st (lit v) x y (%ly-en st) (int- end y)) end)
            (match ((int= end y) (int+ y (%ly-line-height st))) (#t end))))
         (%ly-blocks! st (%ly-2nd b) (int+ x (int* 2 (%ly-en st))) (int- width (int* 2 (%ly-en st))) y depth #f)))
      ((eq? t (lit list))
        ((fn (go items k y)
           (match
             ((eq? items ()) y)
             (#t (go (rest items) (int+ k 1)
                     (%ly-item! st b (first items) k x width
                                (match ((match ((int= k 0) #t) (#t (%ly-4th b))) y) (#t (int+ y (%ly-line-height st))))
                                depth)))))
         (%ly-5th b) 0 y))
      (#t y))))
; BLOCKS put at X from Y down: the Y after the last.  The height of a line
; of running text is left between two blocks unless TIGHT.
(def %ly-blocks!
  (fn (self st blocks x width y depth tight)
    ((fn (go bs k y)
       (match ((eq? bs ()) y)
              (#t (do (%ly-tidy!)
                      (go (rest bs) (int+ k 1)
                          (%ly-block! st (first bs) x width
                                      (match ((match ((int= k 0) #t) (#t tight)) y) (#t (int+ y (%ly-line-height st))))
                                      depth))))))
     blocks 0 y)))

; --- layouts ---------------------------------------------------------------
; A layout is a vector: 1 its lines, a vector, 2 its rules, 3 its links, a
; vector, 4 its width, 5 its height, 6 the height of its highest line.
;
; The boxes of each link, found from the lines: a run after another of its
; link on one line widens that one's box.
(def %ly-boxes
  (fn (_ lines n)
    (def boxes (%ly-make n))
    ((fn (go i)
       (match
         ((int< (obj-ref lines 0) i) ())
         (#t ((fn (_ line)
                ((fn (walk runs)
                   (match ((eq? runs ()) ())
                          (#t (do ((fn (_ r)
                                     (match ((eq? (%ly-6th r) ()) ())
                                            (#t ((fn (_ k bx cur)
                                                   (obj-set! boxes k
                                                     (match ((match ((eq? cur ()) #f)
                                                                    ((int= (%ly-2nd (first cur)) (first line))
                                                                      (int= (int+ (first (first cur)) (%ly-3rd (first cur))) bx))
                                                                    (#t #f))
                                                              (pair (list (first (first cur)) (first line) (int+ (%ly-3rd (first cur)) (%ly-2nd r)) (%ly-3rd line))
                                                                    (rest cur)))
                                                            (#t (pair (list bx (first line) (%ly-2nd r) (%ly-3rd line)) cur)))))
                                                 (int+ (%ly-6th r) 1) (int+ (%ly-2nd line) (first r)) (obj-ref boxes (int+ (%ly-6th r) 1))))))
                                   (first runs))
                                  (walk (rest runs))))))
                 (%ly-5th line))
                (go (int+ i 1)))
              (obj-ref lines i)))))
     1)
    boxes))
(def %ly-layout
  (fn (_ blocks width sf)
    (def st (%ly-make 10))
    (obj-set! st 1 sf) (obj-set! st 4 (pair () 0)) (obj-set! st 8 0) (obj-set! st 10 width)
    (obj-set! st 5 (%ly-face st 0 0 #f))
    (obj-set! st 6 (%ly-width sf "0" (%ly-font (%ly-body st))))
    (obj-set! st 7 (int+ (%ly-asc (%ly-body st)) (%ly-desc (%ly-body st))))
    (%ly-start!)
    (def height (%ly-blocks! st blocks 0 width 0 0 #f))
    (def lines (%ly-vec (%ly-rev (obj-ref st 2))))
    (def boxes (%ly-boxes lines (rest (obj-ref st 4))))
    (def links
      ((fn (go ls k out)
         (match ((eq? ls ()) (%ly-vec (%ly-rev out)))
                (#t (go (rest ls) (int+ k 1)
                        (pair (list (first (first ls)) (%ly-2nd (first ls)) (%ly-rev (obj-ref boxes k))) out)))))
       (%ly-rev (first (obj-ref st 4))) 1 ()))
    ((fn (_ l)
       (obj-set! l 1 lines) (obj-set! l 2 (%ly-rev (obj-ref st 3))) (obj-set! l 3 links)
       (obj-set! l 4 width) (obj-set! l 5 height) (obj-set! l 6 (obj-ref st 8))
       l)
     (%ly-make 6))))
; The first line of LINES, from 1, whose top is at Y or below; one past the
; last with none.
(def %ly-first-at
  (fn (_ lines y)
    ((fn (go lo hi)
       (match ((int< lo hi)
                ((fn (_ mid) (match ((int< (first (obj-ref lines mid)) y) (go (int+ mid 1) hi)) (#t (go lo mid))))
                 (int/ (int+ lo hi) 2)))
              (#t lo)))
     1 (int+ (obj-ref lines 0) 1))))
; The lines any part of which is from Y to H below it, in order.
(def layout-lines-in
  (fn (_ l y h)
    (def lines (obj-ref l 1))
    (def n (obj-ref lines 0))
    ((fn (go i out)
       (match ((int< n i) (%ly-rev out))
              (#t ((fn (_ line)
                     (match ((int< (first line) (int+ y h))
                              (go (int+ i 1) (match ((int< y (int+ (first line) (%ly-3rd line))) (pair line out)) (#t out))))
                            (#t (%ly-rev out))))
                   (obj-ref lines i)))))
     (%ly-first-at lines (int- y (obj-ref l 6))) ())))
(def layout-rules (fn (_ l) (obj-ref l 2)))
(def layout-height (fn (_ l) (obj-ref l 5)))
(def layout-width (fn (_ l) (obj-ref l 4)))
; Link K, (DESTINATION TITLE BOXES), or nil past the last; how many.
(def layout-link
  (fn (_ l k) (match ((int< k 0) ()) ((int< k (obj-ref (obj-ref l 3) 0)) (obj-ref (obj-ref l 3) (int+ k 1))) (#t ()))))
(def layout-link-count (fn (_ l) (obj-ref (obj-ref l 3) 0)))
; The link with a box X and Y are in, or nil.
(def %ly-link-at
  (fn (_ l x y)
    (def in?
      (fn (self boxes)
        (match ((eq? boxes ()) #f)
               (#t ((fn (_ b)
                      (match ((match ((int< x (first b)) #f) ((int< y (%ly-2nd b)) #f)
                                     ((int< x (int+ (first b) (%ly-3rd b))) (int< y (int+ (%ly-2nd b) (%ly-4th b))))
                                     (#t #f))
                               #t)
                             (#t (self (rest boxes)))))
                    (first boxes))))))
    ((fn (go k)
       (match ((int= k (layout-link-count l)) ())
              ((in? (%ly-3rd (layout-link l k))) k)
              (#t (go (int+ k 1)))))
     0)))

(def-class Layout ()
  (doc "A document laid out on any surface: lines of runs, each with its place and size in the surface's units, the rules drawn beside and between them, and its links and form fields with the boxes they take.  A surface is what the layout measures with: a terminal's unit is a cell (x/tui/cells), a window's a pixel."
    (example "(do (import x/codec/markdown) (import x/tui/cells) (Layout height (Layout make (Markdown parse \"# Hi\\n\\nthere\") 20 (Cells surface))))" "3")
    (see make) (see surface) (see lines-in))
  (static
    (method surface (self (param font ANY "(font STYLE LEVEL MONO?) -> a font, any value: STYLE a style (x/tui/style), LEVEL 0 or a heading's 1 to 6, MONO? for code")
                          (param width ANY "(width TEXT FONT) -> TEXT's width")
                          (param fit ANY "(fit TEXT LIMIT FONT) -> the end of the bytes of TEXT no wider than LIMIT; nil to have it found with WIDTH")
                          (param height ANY "(height FONT) -> a line's height")
                          (param ascent ANY "(ascent FONT) -> from a line's top to its baseline")
                          (param picture ANY "(picture DESTINATION) -> a picture's (WIDTH . HEIGHT), or nil; nil for no pictures")
                          (param heading ANY "(heading LEVEL) -> a heading's style; nil for bold"))
      (doc "A surface: the functions a layout measures with.  A unit is whatever WIDTH and HEIGHT count in."
        (returns VECTOR "The surface")
        (example "(Layout height (Layout make (list (list 'paragraph (list \"a b\"))) 100 (Layout surface (fn (_ s l m) 0) (fn (_ t f) (* 10 (Str8 length t))) () (fn (_ f) 16) (fn (_ f) 12) () ())))" "16"))
      ((fn (_ v)
         (obj-set! v 1 font) (obj-set! v 2 width) (obj-set! v 3 fit) (obj-set! v 4 height)
         (obj-set! v 5 ascent) (obj-set! v 6 picture) (obj-set! v 7 heading)
         v)
       (%ly-make 7)))
    (method make (self (param blocks LIST "Blocks, as (Markdown parse) answers them")
                       (param width INTEGER "The width, in the surface's units")
                       (param surface VECTOR "A surface"))
      (doc "Lay BLOCKS out WIDTH wide on SURFACE: paragraphs and headings wrapped at spaces, code kept a line a line, list items after their markers, a block quote beside a rule, a table's columns between rules, the height of a line of running text between two blocks (none in a tight list)."
        (returns VECTOR "The layout")
        (example "(do (import x/codec/markdown) (import x/tui/cells) (Layout lines-in (Layout make (Markdown parse \"a *b*\") 20 (Cells surface)) 0 1))" "((0 0 1 1 ((0 1 \"a\" 0 0 ()) (1 1 \" \" 0 0 ()) (2 1 \"b\" 0 4 ()))))"))
      (%ly-layout blocks width surface))
    (method width (self (param layout VECTOR "A layout"))
      (doc "The width LAYOUT was laid out to." (returns INTEGER "Units")
        (example "(do (import x/tui/cells) (Layout width (Layout make () 9 (Cells surface))))" "9"))
      (layout-width layout))
    (method height (self (param layout VECTOR "A layout"))
      (doc "LAYOUT's height: the bottom of its last block." (returns INTEGER "Units")
        (example "(do (import x/codec/markdown) (import x/tui/cells) (Layout height (Layout make (Markdown parse \"a\\n\\n- b\\n- c\") 20 (Cells surface))))" "4"))
      (layout-height layout))
    (method lines-in (self (param layout VECTOR "A layout") (param y INTEGER "The top of the part asked for")
                           (param height INTEGER "Its height"))
      (doc "The lines any part of which is in the HEIGHT units from Y down, in order: (Y X HEIGHT ASCENT RUNS) each, a run (X WIDTH TEXT FONT STYLE LINK), its X from the line's."
        (returns LIST "Lines")
        (example "(do (import x/codec/markdown) (import x/tui/cells) (List length (Layout lines-in (Layout make (Markdown parse \"a\\n\\nb\\n\\nc\") 20 (Cells surface)) 1 2)))" "1"))
      (layout-lines-in layout y height))
    (method rules (self (param layout VECTOR "A layout"))
      (doc "LAYOUT's rules: (KIND X Y WIDTH HEIGHT) each, KIND h for a line drawn across the middle of the box and v for one down it."
        (returns LIST "Rules")
        (example "(do (import x/codec/markdown) (import x/tui/cells) (Layout rules (Layout make (Markdown parse \"> a\") 20 (Cells surface))))" "(('v 0 0 1 1))"))
      (layout-rules layout))
    (method links (self (param layout VECTOR "A layout"))
      (doc "LAYOUT's links and form fields in order: (DESTINATION TITLE BOXES) each, a field's DESTINATION its (field ...) inline and its TITLE nil, BOXES the (X Y WIDTH HEIGHT) places its runs take."
        (returns LIST "Links and fields")
        (example "(do (import x/codec/markdown) (import x/tui/cells) (Layout links (Layout make (Markdown parse \"see [x](/u)\") 20 (Cells surface))))" "((\"/u\" () ((4 0 1 1))))"))
      ((fn (go k out) (match ((int< k 0) out) (#t (go (int+ k -1) (pair (layout-link layout k) out)))))
       (int+ (layout-link-count layout) -1) ()))
    (method link-at (self (param layout VECTOR "A layout") (param x INTEGER "Units from the left")
                          (param y INTEGER "Units from the top"))
      (doc "The number of the link or field with a box X and Y are in, or nil."
        (returns ANY "The link's number, or nil")
        (example "(do (import x/codec/markdown) (import x/tui/cells) (Layout link-at (Layout make (Markdown parse \"see [x](/u)\") 20 (Cells surface)) 4 0))" "0"))
      (%ly-link-at layout x y))))

(provide x/codec/layout Layout layout-lines-in layout-rules layout-height layout-width layout-link layout-link-count)
