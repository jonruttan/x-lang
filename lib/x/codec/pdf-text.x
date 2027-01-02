; codec/pdf-text.x -- PdfText: a PDF's text as a document.
;
; A PDF page does not hold paragraphs: its content stream places runs of
; glyphs, each a string of codes in a font, at a point.  (PdfText parse)
; answers the document tree (x/codec/document) those runs spell, in three
; steps:
;
;   runs     the content stream's text operators are followed -- the text
;            and graphics matrices, the font and its size, the spacing
;            parameters -- and each string shown becomes a run (X Y SIZE
;            WIDTH TEXT STYLE): where it starts on the page, its font size
;            there, how far it runs, its codes as UTF-8, and its font's
;            style: 1 bold, 2 italic, 4 fixed-width, added together.
;   lines    runs in the order shown that share a baseline are a line, a
;            space put where the gap between two is wider than a kern.
;   blocks   lines are a paragraph until the next starts a new one: it is
;            set lower than the leading, in another size, indented, or its
;            first word would have fitted on the line before.  In a
;            document that sets its paragraphs apart, two lines of the
;            body more than 1.6 sizes apart somewhere, that last is a
;            hard break in the paragraph instead.  A line set larger than
;            the body's size is a heading, the largest size level 1.  A
;            word hyphenated at a line's end is joined.
;            A paragraph that leads with a marker -- a bullet, or a
;            hyphen or a number where a marker began the block -- is
;            an item, and the items side by side are a list.  Lines all
;            in a fixed-width font are code, each indented by where it
;            starts, and code a whole number of its lines below other
;            code goes on from it, a blank line for each line between.
;   nesting  blocks are nested by where they start: the blocks right of
;            an item's marker are the item's, a list inside it among
;            them, and the blocks beside a quote's bar are the quote's.
;
; Rules are read too: a path's level and plumb lines, stroked or filled
; thin, are a page's rules.  Rules across and down that meet are a
; table's grid, the runs in each of its cells that cell's text, a first
; row all bold its header, and a column whose cells are set flush right or
; centred aligned so.  A table a page breaks is read as one.  A rule two
; inches long or more that is in no grid and under no text is a thematic
; break.  A plumb rule in no grid is a quote's bar, the text right of it
; and between its ends quoted; a quote a page breaks, its bar on each page
; in one place, is read as one.
;
; A link annotation that goes to a URI makes the runs its rectangle is
; over a (link DEST TITLE INLINES), TITLE its /Contents or nil: a run is
; the link's when its middle is inside, so a run that is part link and
; part not is all one or the other.  Rectangles side by side that go to
; one place are one link.
;
; Code's info string is the /Info of the marked content its lines are
; shown in (a key of PdfWrite's), and "" without one; lines with
; different info strings are not one block.
;
; An image XObject painted is a picture: (image SRC TITLE ALT), ALT the
; /Alt of the marked content it is painted in, SRC its /Src or "" and
; TITLE its /Title or nil (keys of PdfWrite's); a file without them holds
; the picture and not where it came from.  A picture whose bottom is on a
; line's baseline, beside its text, is in that line, where it stands among
; the line's runs; any other is a paragraph of one, set among the lines by
; its top.  Raw HTML PdfWrite held, the /Html or /HtmlInline of marked
; content that paints nothing, is an html-block or an html-inline where it
; stands, as a picture is, and so is a form field's widget: (field TYPE NAME
; VALUE ON OPTIONS FORM), from its standard keys and PdfWrite's /XType,
; /XOpt and /XForm.
;
; A code is a character through the font's /ToUnicode map; with none, a
; simple font's /Encoding and its /Differences, or the encoding an embedded
; Type 1 font program declares; text in marked content with an /ActualText
; is that text.  Lengths are integers in thousandths of a
; point, multiplied in halves so a product stays inside a 32-bit word.
;
; Not yet here: a composite font with no /ToUnicode, vertical writing, a
; rotated page, text set out of reading order or in columns the producer
; interleaved, a table with no rules, a cell that spans columns, a quote
; set in with no bar (it is read as paragraphs), code a page breaks (it
; is read as two), a link that goes to a place
; in the file and not to a URI, and inline images' bytes, which are
; passed over as they lex.

(module x/codec/pdf-text)
(import x/type/class)
(import x/core/list)
(import x/type/vector)
(import x/codec/pdf)
(import x/codec/bytes)
(import x/codec/utf8 utf8-encode)
(import x/codec/pdf-glyphs pdf-glyph pdf-encoding)

(import x/core/doors char->int heap-collect int% int& int* int+ int- int/ int< int<< int= int| obj-make obj-ref obj-set! ptr-ref ptr-set! str->ptr str-byte-len str-byte-ref str-byte-sub str-make type-of)

; --- small things -----------------------------------------------------------
(def %pt-vector (type-of (Vector make 0 ())))
(def %pt-node
  (fn (_ n)
    (def v (obj-make %pt-vector (int+ n 1)))
    (obj-set! v 0 n)
    ((fn (go k) (match ((int< 0 k) (do (obj-set! v k ()) (go (int+ k -1)))) (#t ()))) n)
    v))
(def %pt-get (fn (_ v k) (obj-ref v (int+ k 1))))
(def %pt-put! (fn (_ v k x) (obj-set! v (int+ k 1) x)))
(def %pt-size (fn (_ v) (obj-ref v 0)))
(def %pt-u8 (fn (_ p i) (int& (ptr-ref p i 1) 255)))
(def %pt-abs (fn (_ x) (match ((int< x 0) (int- 0 x)) (#t x))))
(def %pt-max (fn (_ a b) (match ((int< a b) b) (#t a))))
(def %pt-tagged? (fn (_ x tag) (match ((pair? x) (eq? (first x) tag)) (#t #f))))
(def %pt-op? (fn (_ x name) (match ((%pt-tagged? x (lit op)) (str=? (first (rest x)) name)) (#t #f))))
(def %pt-name (fn (_ x) (match ((%pt-tagged? x (lit name)) (first (rest x))) (#t ""))))
(def %pt-items (fn (_ x) (match ((%pt-tagged? x (lit array)) (rest x)) (#t ()))))
(def %pt-nth (fn (self l k) (match ((null? l) ()) ((int= k 0) (first l)) (#t (self (rest l) (int- k 1))))))
(def %pt-int (fn (_ x default) (match ((number? x) x) (#t default))))

; A string of the bytes in the list BS.
(def %pt-string
  (fn (_ bs)
    (def n (List length bs))
    (def s (str-make (int+ n 1)))
    (def p (str->ptr s))
    ((fn (self l i) (match ((null? l) (ptr-set! p i 0 1)) (#t (do (ptr-set! p i (first l) 1) (self (rest l) (int+ i 1)))))) bs 0)
    s))
; The character of a code point as UTF-8; a Latin ligature as its letters.
(def %pt-char
  (fn (_ cp)
    (match ((int= cp 64256) "ff") ((int= cp 64257) "fi") ((int= cp 64258) "fl") ((int= cp 64259) "ffi")
           ((int= cp 64260) "ffl") ((int= cp 160) " ") ((int= cp 173) "-")
           (#t (%pt-string (utf8-encode cp))))))

; --- thousandths ------------------------------------------------------------
; A times B, both thousandths, in thousandths: four partial products, none
; wider than the answer.
(def %pt-mul
  (fn (_ a b)
    (def x (%pt-abs a))
    (def y (%pt-abs b))
    (def xh (int/ x 1000))
    (def xl (int% x 1000))
    (def yh (int/ y 1000))
    (def yl (int% y 1000))
    (def v (int+ (int+ (int* (int* xh yh) 1000) (int* xh yl)) (int+ (int* xl yh) (int/ (int* xl yl) 1000))))
    (match ((int< a 0) (match ((int< b 0) v) (#t (int- 0 v)))) ((int< b 0) (int- 0 v)) (#t v))))
; A number object in thousandths: an integer, or (real TEXT) read to three
; places.  Anything else is 0.
(def %pt-milli
  (fn (_ x)
    (match
      ((number? x) (int* x 1000))
      ((%pt-tagged? x (lit real))
        ((fn (_ t)
           (def n (str-byte-len t))
           (def at (fn (_ i) (char->int (str-byte-ref t i))))
           (def neg (match ((int= n 0) #f) (#t (int= (at 0) 45))))
           (def v
             ((fn (self i whole frac places point?)
                (match ((int= i n) (int+ (int* whole 1000) (match ((int= places 0) 0) ((int= places 1) (int* frac 100)) ((int= places 2) (int* frac 10)) (#t frac))))
                       ((int= (at i) 46) (self (int+ i 1) whole frac places #t))
                       ((match ((int< (at i) 48) #t) ((int< 57 (at i)) #t) (#t #f)) (self (int+ i 1) whole frac places point?))
                       (point? (match ((int< places 3) (self (int+ i 1) whole (int+ (int* frac 10) (int- (at i) 48)) (int+ places 1) #t))
                                      (#t (self (int+ i 1) whole frac places #t))))
                       (#t (self (int+ i 1) (int+ (int* whole 10) (int- (at i) 48)) frac places #f))))
              0 0 0 0 #f))
           (match (neg (int- 0 v)) (#t v)))
         (first (rest x))))
      (#t 0))))
; Matrices are (A B C D E F) in thousandths; M then N.
(def %pt-identity (list 1000 0 0 1000 0 0))
(def %pt-concat
  (fn (_ m n)
    ((fn (_ a b c d e f a2 b2 c2 d2 e2 f2)
       (list (int+ (%pt-mul a a2) (%pt-mul b c2)) (int+ (%pt-mul a b2) (%pt-mul b d2))
             (int+ (%pt-mul c a2) (%pt-mul d c2)) (int+ (%pt-mul c b2) (%pt-mul d d2))
             (int+ (int+ (%pt-mul e a2) (%pt-mul f c2)) e2) (int+ (int+ (%pt-mul e b2) (%pt-mul f d2)) f2)))
     (%pt-nth m 0) (%pt-nth m 1) (%pt-nth m 2) (%pt-nth m 3) (%pt-nth m 4) (%pt-nth m 5)
     (%pt-nth n 0) (%pt-nth n 1) (%pt-nth n 2) (%pt-nth n 3) (%pt-nth n 4) (%pt-nth n 5))))
; The matrix six number objects spell, most recent first as an operand
; stack holds them.
(def %pt-matrix
  (fn (_ args)
    (match ((int< (List length args) 6) %pt-identity)
           (#t (List reverse (List map %pt-milli (List take 6 args)))))))

; --- fonts ------------------------------------------------------------------
; A font read is (WIDE? MAP WIDTHS DEFAULT STYLE): whether a code is two
; bytes; a vector from a code to its text, nil for none; a vector from a
; code to its width in thousandths of the font's size, nil for the default.
(def %pt-big (fn (_ p i n) ((fn (self k v) (match ((int< k n) (self (int+ k 1) (int| (int<< v 8) (%pt-u8 p (int+ i k))))) (#t v))) 0 0)))
; The code a string object's bytes spell, most significant first.
(def %pt-code (fn (_ s) (%pt-big (str->ptr (first (rest s))) 0 (first (rest (rest s))))))
; A string object's bytes as UTF-16, most significant byte first, in UTF-8:
; (TEXT . LAST), LAST the last code unit.
(def %pt-utf16
  (fn (_ s add)
    (def p (str->ptr (first (rest s))))
    (def n (first (rest (rest s))))
    ((fn (self i acc)
       (match ((int< (int+ i 1) n)
                ((fn (_ u last?)
                   (match ((match ((int< u 55296) #f) ((int< u 56320) (int< (int+ i 3) n)) (#t #f))
                            ((fn (_ lo)
                               (self (int+ i 4)
                                     (pair (%pt-char (int+ (int+ 65536 (int<< (int- u 55296) 10)) (int+ (int- lo 56320) (match ((int< (int+ i 5) n) 0) (#t add)))))
                                           acc)))
                             (%pt-big p (int+ i 2) 2)))
                          (#t (self (int+ i 2) (pair (%pt-char (int+ u (match (last? add) (#t 0)))) acc)))))
                 (%pt-big p i 2) (match ((int< (int+ i 3) n) #f) (#t #t))))
              (#t (%str-concat (List reverse acc)))))
     0 ())))
; The entries of a /ToUnicode map: ((CODE . TEXT) ...), and whether its
; codes are two bytes.  VALUES is the map's stream as objects.
(def %pt-cmap
  (fn (_ values)
    (def wide #f)
    (def out ())
    (def string? (fn (_ x) (%pt-tagged? x (lit string))))
    ((fn (self l mode)
       (match
         ((null? l) ())
         ((%pt-op? (first l) "begincodespacerange")
           (do (when (match ((null? (rest l)) #f) (#t (string? (first (rest l)))))
                 (set! wide (int< 1 (first (rest (rest (first (rest l))))))))
               (self (rest l) ())))
         ((%pt-op? (first l) "beginbfchar") (self (rest l) (lit char)))
         ((%pt-op? (first l) "beginbfrange") (self (rest l) (lit range)))
         ((%pt-tagged? (first l) (lit op)) (self (rest l) ()))
         ((match ((eq? mode (lit char)) (match ((null? (rest l)) #f) ((string? (first l)) (string? (first (rest l)))) (#t #f))) (#t #f))
           (do (set! out (pair (pair (%pt-code (first l)) (%pt-utf16 (first (rest l)) 0)) out))
               (self (rest (rest l)) mode)))
         ((match ((eq? mode (lit range)) (match ((null? (rest l)) #f) ((null? (rest (rest l))) #f) (#t (string? (first l))))) (#t #f))
           ((fn (_ lo hi dst)
              (match
                ((string? dst)
                  ((fn (each c)
                     (when (match ((int< hi c) #f) ((int< (int+ lo 65535) c) #f) (#t #t))
                       (set! out (pair (pair c (%pt-utf16 dst (int- c lo))) out))
                       (each (int+ c 1))))
                   lo))
                (#t ((fn (each c ds)
                       (unless (null? ds)
                         (when (string? (first ds)) (set! out (pair (pair c (%pt-utf16 (first ds) 0)) out)))
                         (each (int+ c 1) (rest ds))))
                     lo (%pt-items dst))))
              (self (rest (rest (rest l))) mode))
            (%pt-code (first l)) (%pt-code (first (rest l))) (first (rest (rest l)))))
         (#t (self (rest l) mode))))
     values ())
    (pair out wide)))
; A vector from each key of the pairs ES to its value.
(def %pt-table
  (fn (_ es)
    (def most ((fn (self l m) (match ((null? l) m) (#t (self (rest l) (%pt-max m (first (first l))))))) es 0))
    (def v (%pt-node (int+ (match ((int< 65535 most) 65535) (#t most)) 1)))
    ((fn (self l)
       (unless (null? l)
         (when (match ((int< (first (first l)) 0) #f) (#t (int< (first (first l)) (%pt-size v))))
           (%pt-put! v (first (first l)) (rest (first l))))
         (self (rest l))))
     es)
    v))
; The codes an embedded Type 1 font program names, ((CODE . NAME) ...): its
; clear text's dup CODE /NAME put.
(def %pt-builtin
  (fn (_ f font)
    (def file (Pdf lookup f (Pdf lookup f font "FontDescriptor") "FontFile"))
    (match
      ((%pt-tagged? file (lit stream))
        ((fn (_ r)
           (def clear
             ((fn (_ said at)
                (match ((match ((int< 0 said) (int< said (List ref 2 r))) (#t #f)) said)
                       ((null? at) (List ref 2 r))
                       (#t at)))
              (%pt-int (Pdf lookup f file "Length1") 0) (Bytes find r "eexec")))
           ((fn (self l acc)
              (match ((null? l) acc)
                     ((match ((%pt-op? (first l) "dup")
                               (match ((null? (rest l)) #f) ((null? (rest (rest l))) #f)
                                      ((number? (first (rest l))) (%pt-tagged? (first (rest (rest l))) (lit name)))
                                      (#t #f)))
                             (#t #f))
                       (self (rest (rest (rest l))) (pair (pair (first (rest l)) (first (rest (first (rest (rest l)))))) acc)))
                     (#t (self (rest l) acc))))
            (guard (e ()) (Pdf read (first r) 0 clear)) ()))
         (guard (e (list "" 0 0)) (Pdf data f file))))
      (#t ()))))
; A simple font's map from its /Encoding: a named encoding, changed by
; /Differences; with no /Encoding the names its font program gives.
(def %pt-simple-map
  (fn (_ f font)
    (def enc (Pdf lookup f font "Encoding"))
    (def base
      ((fn (_ named)
         (match ((str=? named "") (match ((str=? (%pt-name (Pdf lookup f font "Subtype")) "TrueType") "WinAnsiEncoding") (#t "StandardEncoding")))
                (#t named)))
       (match ((%pt-tagged? enc (lit name)) (%pt-name enc))
              (#t (%pt-name (Pdf lookup f enc "BaseEncoding"))))))
    (def v (%pt-node 256))
    ((fn (self c)
       (when (int< c 256)
         ((fn (_ cp) (unless (null? cp) (%pt-put! v c (%pt-char cp)))) (pdf-encoding base c))
         (self (int+ c 1))))
     0)
    (def name! (fn (_ c name) (when (match ((int< c 0) #f) (#t (int< c 256))) ((fn (_ cp) (unless (null? cp) (%pt-put! v c (%pt-char cp)))) (pdf-glyph name)))))
    (when (null? enc) (List for-each (fn (_ e) (name! (first e) (rest e))) (%pt-builtin f font)))
    ((fn (self l c)
       (unless (null? l)
         (match ((number? (first l)) (self (rest l) (first l)))
                (#t (do (name! c (%pt-name (first l))) (self (rest l) (int+ c 1)))))))
     (%pt-items (Pdf lookup f enc "Differences")) 0)
    v))
; A composite font's widths: /W's CODE [W...] and FIRST LAST W.
(def %pt-wide-widths
  (fn (_ f w)
    (def out ())
    ((fn (self l)
       (match ((null? l) ())
              ((null? (rest l)) ())
              (#t ((fn (_ c second)
                     (match ((%pt-tagged? second (lit array))
                              (do ((fn (each ws k) (unless (null? ws) (set! out (pair (pair k (int/ (%pt-milli (first ws)) 1000)) out)) (each (rest ws) (int+ k 1))))
                                   (rest second) c)
                                  (self (rest (rest l)))))
                            ((null? (rest (rest l))) ())
                            (#t (do ((fn (each k) (when (match ((int< second k) #f) ((int< (int+ c 65535) k) #f) (#t #t))
                                                    (set! out (pair (pair k (int/ (%pt-milli (first (rest (rest l)))) 1000)) out)) (each (int+ k 1))))
                                     c)
                                    (self (rest (rest (rest l))))))))
                   (%pt-int (first l) 0) (Pdf resolve f (first (rest l)))))))
     (%pt-items w))
    (%pt-table out)))
; A font's style from its name: 1 bold, 2 italic, 4 fixed-width, added.
(def %pt-style
  (fn (_ name)
    (def has? (fn (_ part) (not (null? (Str8 index-of part name)))))
    (int+ (match ((has? "Bold") 1) ((has? "bold") 1) ((has? "CMBX") 1) ((has? "Black") 1) ((has? "Heavy") 1) (#t 0))
          (int+ (match ((has? "Italic") 2) ((has? "italic") 2) ((has? "Oblique") 2) ((has? "CMTI") 2) ((has? "CMSL") 2) (#t 0))
                (match ((has? "Courier") 4) ((has? "Mono") 4) ((has? "CMTT") 4) ((has? "Consolas") 4) ((has? "Menlo") 4) (#t 0))))))
(def %pt-font
  (fn (_ f font)
    (def wide? (str=? (%pt-name (Pdf lookup f font "Subtype")) "Type0"))
    (def to-unicode (Pdf lookup f font "ToUnicode"))
    (def cmap
      (match ((%pt-tagged? to-unicode (lit stream))
               (guard (e ()) ((fn (_ r) (%pt-cmap (Pdf read (first r) 0 (int+ (List ref 2 r) 1)))) (Pdf data f to-unicode))))
             (#t ())))
    (def base (%pt-name (Pdf lookup f font "BaseFont")))
    (match
      (wide?
        ((fn (_ sub)
           (list #t (match ((null? cmap) (%pt-node 1)) (#t (%pt-table (first cmap))))
                 (%pt-wide-widths f (Pdf lookup f sub "W"))
                 (%pt-int (Pdf lookup f sub "DW") 1000)
                 (%pt-style base)))
         (first (%pt-items (Pdf lookup f font "DescendantFonts")))))
      (#t
        (list (match ((null? cmap) #f) (#t (rest cmap)))
              (match ((null? cmap) (%pt-simple-map f font)) ((null? (first cmap)) (%pt-simple-map f font)) (#t (%pt-table (first cmap))))
              ((fn (_ from ws)
                 (%pt-table ((fn (self l k acc) (match ((null? l) acc) (#t (self (rest l) (int+ k 1) (pair (pair k (int/ (%pt-milli (Pdf resolve f (first l))) 1000)) acc))))) ws from ())))
               (%pt-int (Pdf lookup f font "FirstChar") 0) (%pt-items (Pdf lookup f font "Widths")))
              (%pt-int (Pdf lookup f (Pdf lookup f font "FontDescriptor") "MissingWidth")
                       (match ((null? (Str8 index-of "Courier" base)) 500) (#t 600)))
              (%pt-style base))))))

; --- runs -------------------------------------------------------------------
; The state a content stream is followed in.
(def %S-CTM 0)
(def %S-TM 1)
(def %S-TLM 2)
(def %S-FONT 3)
(def %S-SIZE 4)
(def %S-TC 5)
(def %S-TW 6)
(def %S-TH 7)
(def %S-TL 8)
(def %S-RISE 9)
(def %S-STACK 10)
(def %S-RUNS 11)
(def %S-FONTS 12)
; The path being built, its parts most recent first, each (seg X1 Y1 X2 Y2)
; or (rect X1 Y1 X2 Y2) on the page; the current point and the subpath's
; start, (X Y SX SY); and the rules painted, each (h Y X1 X2) or (v X Y1 Y2).
(def %S-PATH 13)
(def %S-POINT 14)
(def %S-RULES 15)
; The images painted and the raw HTML held, each (LEFT TOP RIGHT BOTTOM
; NODE), NODE the image, html-block or html-inline it is read as; the
; marked content open, each sequence's values of %pt-mark-keys, each nil
; when it has none, the innermost first; and the baselines of runs shown
; inside an /Info, each (Y . INFO); and the /ActualText open, (MARKS . TEXT),
; MARKS the marked content when it began and TEXT nil once it is shown.
(def %S-IMAGES 16)
(def %S-MARKS 17)
(def %S-INFOS 18)
(def %S-ACTUAL 19)
(def %pt-state
  (fn (_)
    (def s (%pt-node 20))
    (%pt-put! s %S-CTM %pt-identity)
    (%pt-put! s %S-TM %pt-identity)
    (%pt-put! s %S-TLM %pt-identity)
    (%pt-put! s %S-SIZE 0)
    (%pt-put! s %S-TC 0)
    (%pt-put! s %S-TW 0)
    (%pt-put! s %S-TH 1000)
    (%pt-put! s %S-TL 0)
    (%pt-put! s %S-RISE 0)
    s))
; Move the text matrix TX along its own x axis.
(def %pt-advance!
  (fn (_ s tx)
    ((fn (_ m)
       (%pt-put! s %S-TM
         (list (%pt-nth m 0) (%pt-nth m 1) (%pt-nth m 2) (%pt-nth m 3)
               (int+ (%pt-nth m 4) (%pt-mul tx (%pt-nth m 0))) (int+ (%pt-nth m 5) (%pt-mul tx (%pt-nth m 1))))))
     (%pt-get s %S-TM))))
; The /ActualText of the properties D, when they have one and no sequence
; open around it has: the text the sequence just begun is read as (ISO
; 32000-1, 14.9.4).  An empty one, or a soft hyphen alone -- a word broken
; at a line's end -- is left to the characters shown.
(def %pt-actual!
  (fn (_ f s d)
    ((fn (_ t)
       (when (match ((%pt-tagged? t (lit string)) (null? (%pt-get s %S-ACTUAL))) (#t #f))
         ((fn (_ text)
            (unless (match ((str=? text "") #t) (#t (str=? text "\xc2\xad")))
              (%pt-put! s %S-ACTUAL (pair (%pt-get s %S-MARKS) text))))
          (%pt-text t))))
     (Pdf lookup f d "ActualText"))))
; The innermost marked-content sequence ended, its /ActualText with it.
(def %pt-unmark!
  (fn (_ s)
    (def marks (%pt-get s %S-MARKS))
    (unless (null? marks)
      (def actual (%pt-get s %S-ACTUAL))
      (when (match ((null? actual) #f) (#t (same? (first actual) marks))) (%pt-put! s %S-ACTUAL ()))
      (%pt-put! s %S-MARKS (rest marks)))))
; The run of TEXT at X Y, SIZE high and WIDE across in FONT, onto the
; runs.  Inside an /ActualText the first run is that text, and those after
; it on its line only make it wider.
(def %pt-run-shown!
  (fn (_ s x y size wide text font)
    (def actual (%pt-get s %S-ACTUAL))
    (def runs (%pt-get s %S-RUNS))
    (match
      ((null? actual) (unless (str=? text "") (%pt-put! s %S-RUNS (pair (list x y size wide text font) runs))))
      ((not (null? (rest actual)))
        (do (%pt-put! s %S-RUNS (pair (list x y size wide (rest actual) font) runs))
            (%pt-put! s %S-ACTUAL (pair (first actual) ()))))
      ((match ((null? runs) #f) (#t (int= (%pt-nth (first runs) 1) y)))
        ((fn (_ r)
           (%pt-put! s %S-RUNS
             (pair (list (first r) y (%pt-nth r 2) (%pt-max (%pt-nth r 3) (int- (int+ x wide) (first r))) (%pt-nth r 4) (%pt-nth r 5)) (rest runs))))
         (first runs)))
      (#t ()))))
; Show a string object: one run of its codes' text, and the text matrix
; moved past them.
(def %pt-show!
  (fn (_ s str)
    (def font (%pt-get s %S-FONT))
    (unless (null? font)
      (def p (str->ptr (first (rest str))))
      (def n (first (rest (rest str))))
      (def step (match ((first font) 2) (#t 1)))
      (def chars (%pt-nth font 1))
      (def widths (%pt-nth font 2))
      (def size (%pt-get s %S-SIZE))
      (def got
        ((fn (self i texts adv)
           (match ((int< (int+ i (int- step 1)) n)
                    ((fn (_ c)
                       (self (int+ i step)
                             ((fn (_ t) (match ((null? t) texts) (#t (pair t texts))))
                              (match ((int< c (%pt-size chars)) (%pt-get chars c)) (#t ())))
                             (int+ adv
                                   (int+ (int+ (%pt-mul ((fn (_ w) (match ((null? w) (%pt-nth font 3)) (#t w)))
                                                         (match ((int< c (%pt-size widths)) (%pt-get widths c)) (#t ())))
                                                        size)
                                               (%pt-get s %S-TC))
                                         (match ((match ((int= c 32) (int= step 1)) (#t #f)) (%pt-get s %S-TW)) (#t 0))))))
                     (%pt-big p i step)))
                  (#t (pair (%str-concat (List reverse texts)) (%pt-mul adv (%pt-get s %S-TH))))))
         0 () 0))
      (def m (%pt-concat (%pt-get s %S-TM) (%pt-get s %S-CTM)))
      (def sx (%pt-max (%pt-abs (%pt-nth m 0)) (%pt-abs (%pt-nth m 1))))
      (def sy (%pt-max (%pt-abs (%pt-nth m 2)) (%pt-abs (%pt-nth m 3))))
      (def y (int+ (%pt-nth m 5) (%pt-mul (%pt-get s %S-RISE) (%pt-nth m 3))))
      (%pt-run-shown! s (int+ (%pt-nth m 4) (%pt-mul (%pt-get s %S-RISE) (%pt-nth m 2))) y (%pt-mul size sy) (%pt-mul (rest got) sx) (first got) (%pt-nth font 4))
      (unless (str=? (first got) "")
        ((fn (_ info) (unless (null? info) (%pt-put! s %S-INFOS (pair (pair y info) (%pt-get s %S-INFOS)))))
         (%pt-marked s 1)))
      (%pt-advance! s (rest got)))))
; Start the next line: the line matrix moved by TX TY, the text matrix it.
(def %pt-line!
  (fn (_ s tx ty)
    ((fn (_ m) (%pt-put! s %S-TLM m) (%pt-put! s %S-TM m))
     (%pt-concat (list 1000 0 0 1000 tx ty) (%pt-get s %S-TLM)))))
; The font NAME of the resources RES, read once a font object.
(def %pt-font-of
  (fn (_ f s res name)
    (def ref (Pdf lookup f (Pdf lookup f res "Font") name))
    ((fn (_ held)
       (match ((null? held)
                ((fn (_ font)
                   (when (%pt-tagged? ref (lit ref))
                     (%pt-put! s %S-FONTS (pair (pair (first (rest ref)) font) (%pt-get s %S-FONTS))))
                   font)
                 (guard (e ()) (%pt-font f ref))))
              (#t (rest held))))
     (match ((%pt-tagged? ref (lit ref)) (List find (fn (_ e) (int= (first e) (first (rest ref)))) (%pt-get s %S-FONTS)))
            (#t ())))))
; --- rules ------------------------------------------------------------------
; The point X Y of user space on the page, through the matrix M.
(def %pt-point
  (fn (_ m x y)
    (list (int+ (int+ (%pt-mul x (%pt-nth m 0)) (%pt-mul y (%pt-nth m 2))) (%pt-nth m 4))
          (int+ (int+ (%pt-mul x (%pt-nth m 1)) (%pt-mul y (%pt-nth m 3))) (%pt-nth m 5)))))
(def %pt-path-ops (list "m" "l" "re" "h" "c" "v" "y" "S" "s" "f" "F" "f*" "B" "B*" "b" "b*" "n"))
; The rule from (X1, Y1) to (X2, Y2) onto RULES: across when it is level,
; down when it is plumb, and nothing when it is neither or under a point
; long.
(def %pt-rule
  (fn (_ x1 y1 x2 y2 rules)
    (match ((match ((int< (%pt-abs (int- y1 y2)) 501) (int< 999 (%pt-abs (int- x1 x2)))) (#t #f))
             (pair (list (lit h) (int/ (int+ y1 y2) 2) (%pt-min x1 x2) (%pt-max x1 x2)) rules))
           ((match ((int< (%pt-abs (int- x1 x2)) 501) (int< 999 (%pt-abs (int- y1 y2)))) (#t #f))
             (pair (list (lit v) (int/ (int+ x1 x2) 2) (%pt-min y1 y2) (%pt-max y1 y2)) rules))
           (#t rules))))
; The rules a painted path's part leaves: a stroked segment its line; a
; rectangle filled or stroked no more than three points across, the line
; down its middle; a wider one stroked, its four sides; a wider one only
; filled, nothing.
(def %pt-part-rules
  (fn (_ part stroke? rules)
    (def x1 (%pt-nth part 1))
    (def y1 (%pt-nth part 2))
    (def x2 (%pt-nth part 3))
    (def y2 (%pt-nth part 4))
    (match
      ((eq? (first part) (lit seg)) (match (stroke? (%pt-rule x1 y1 x2 y2 rules)) (#t rules)))
      ((int< (%pt-abs (int- y1 y2)) 3001) (%pt-rule x1 (int/ (int+ y1 y2) 2) x2 (int/ (int+ y1 y2) 2) rules))
      ((int< (%pt-abs (int- x1 x2)) 3001) (%pt-rule (int/ (int+ x1 x2) 2) y1 (int/ (int+ x1 x2) 2) y2 rules))
      (stroke? (%pt-rule x1 y1 x2 y1 (%pt-rule x1 y2 x2 y2 (%pt-rule x1 y1 x1 y2 (%pt-rule x2 y1 x2 y2 rules)))))
      (#t rules))))
; Follow the path operator OP with its operands ARGS, most recent first.
(def %pt-path!
  (fn (_ ps op args)
    (def arg (fn (_ k) (%pt-milli (%pt-nth args k))))
    (def m (%pt-get ps %S-CTM))
    (def at (%pt-get ps %S-POINT))
    (def add! (fn (_ part) (%pt-put! ps %S-PATH (pair part (%pt-get ps %S-PATH)))))
    (def to!
      (fn (_ p)
        (unless (null? at) (add! (list (lit seg) (%pt-nth at 0) (%pt-nth at 1) (first p) (first (rest p)))))
        (%pt-put! ps %S-POINT (list (first p) (first (rest p)) (%pt-nth at 2) (%pt-nth at 3)))))
    (def close!
      (fn (_)
        (unless (null? at)
          (add! (list (lit seg) (%pt-nth at 0) (%pt-nth at 1) (%pt-nth at 2) (%pt-nth at 3)))
          (%pt-put! ps %S-POINT (list (%pt-nth at 2) (%pt-nth at 3) (%pt-nth at 2) (%pt-nth at 3))))))
    (def paint!
      (fn (_ stroke?)
        (def before (%pt-get ps %S-RULES))
        (%pt-put! ps %S-RULES (List fold (fn (_ rules part) (%pt-part-rules part stroke? rules)) before (%pt-get ps %S-PATH)))
        (%pt-put! ps %S-PATH ())
        (%pt-put! ps %S-POINT ())))
    (match
      ((str=? op "m") ((fn (_ p) (%pt-put! ps %S-POINT (list (first p) (first (rest p)) (first p) (first (rest p))))) (%pt-point m (arg 1) (arg 0))))
      ((str=? op "l") (to! (%pt-point m (arg 1) (arg 0))))
      ((str=? op "re")
        ((fn (_ a b)
           (add! (list (lit rect) (first a) (first (rest a)) (first b) (first (rest b))))
           (%pt-put! ps %S-POINT (list (first a) (first (rest a)) (first a) (first (rest a)))))
         (%pt-point m (arg 3) (arg 2)) (%pt-point m (int+ (arg 3) (arg 1)) (int+ (arg 2) (arg 0)))))
      ((str=? op "h") (close!))
      ((str=? op "c") (%pt-put! ps %S-POINT (match ((null? at) ()) (#t (List append (%pt-point m (arg 1) (arg 0)) (List drop 2 at))))))
      ((str=? op "v") (%pt-put! ps %S-POINT (match ((null? at) ()) (#t (List append (%pt-point m (arg 1) (arg 0)) (List drop 2 at))))))
      ((str=? op "y") (%pt-put! ps %S-POINT (match ((null? at) ()) (#t (List append (%pt-point m (arg 1) (arg 0)) (List drop 2 at))))))
      ((str=? op "s") (do (close!) (paint! #t)))
      ((str=? op "b") (do (close!) (paint! #t)))
      ((str=? op "b*") (do (close!) (paint! #t)))
      ((str=? op "S") (paint! #t))
      ((str=? op "B") (paint! #t))
      ((str=? op "B*") (paint! #t))
      ((str=? op "n") (do (%pt-put! ps %S-PATH ()) (%pt-put! ps %S-POINT ())))
      (#t (paint! #f)))))
; Follow the objects VALUES of a content stream with the resources RES,
; adding runs to the state S.  DEPTH bounds forms inside forms.
(def %pt-run!
  (fn (run f s res values depth)
    (def arg (fn (_ args k) (%pt-nth args k)))
    ; x collects only when asked: every 256 operators here.
    ((fn (self l args ops)
       (unless (null? l)
         ((fn (_ v)
            (match
              ((not (%pt-tagged? v (lit op))) (self (rest l) (pair v args) ops))
              (#t (do
                ((fn (_ op)
                   (match
                     ((str=? op "Tj") (when (%pt-tagged? (arg args 0) (lit string)) (%pt-show! s (arg args 0))))
                     ((str=? op "TJ")
                       (List for-each
                         (fn (_ x)
                           (match ((%pt-tagged? x (lit string)) (%pt-show! s x))
                                  (#t (%pt-advance! s (%pt-mul (int- 0 (%pt-mul (int/ (%pt-milli x) 1000) (%pt-get s %S-SIZE))) (%pt-get s %S-TH))))))
                         (%pt-items (arg args 0))))
                     ((str=? op "Td") (%pt-line! s (%pt-milli (arg args 1)) (%pt-milli (arg args 0))))
                     ((str=? op "TD") (do (%pt-put! s %S-TL (int- 0 (%pt-milli (arg args 0))))
                                          (%pt-line! s (%pt-milli (arg args 1)) (%pt-milli (arg args 0)))))
                     ((str=? op "T*") (%pt-line! s 0 (int- 0 (%pt-get s %S-TL))))
                     ((str=? op "'") (do (%pt-line! s 0 (int- 0 (%pt-get s %S-TL)))
                                         (when (%pt-tagged? (arg args 0) (lit string)) (%pt-show! s (arg args 0)))))
                     ((str=? op "\"") (do (%pt-put! s %S-TW (%pt-milli (arg args 2)))
                                          (%pt-put! s %S-TC (%pt-milli (arg args 1)))
                                          (%pt-line! s 0 (int- 0 (%pt-get s %S-TL)))
                                          (when (%pt-tagged? (arg args 0) (lit string)) (%pt-show! s (arg args 0)))))
                     ((str=? op "Tm") ((fn (_ m) (%pt-put! s %S-TLM m) (%pt-put! s %S-TM m)) (%pt-matrix args)))
                     ((str=? op "Tf") (do (%pt-put! s %S-FONT (%pt-font-of f s res (%pt-name (arg args 1))))
                                          (%pt-put! s %S-SIZE (%pt-milli (arg args 0)))))
                     ((str=? op "BT") (do (%pt-put! s %S-TM %pt-identity) (%pt-put! s %S-TLM %pt-identity)))
                     ((str=? op "Tc") (%pt-put! s %S-TC (%pt-milli (arg args 0))))
                     ((str=? op "Tw") (%pt-put! s %S-TW (%pt-milli (arg args 0))))
                     ((str=? op "Tz") (%pt-put! s %S-TH (int/ (%pt-milli (arg args 0)) 100)))
                     ((str=? op "TL") (%pt-put! s %S-TL (%pt-milli (arg args 0))))
                     ((str=? op "Ts") (%pt-put! s %S-RISE (%pt-milli (arg args 0))))
                     ((str=? op "cm") (%pt-put! s %S-CTM (%pt-concat (%pt-matrix args) (%pt-get s %S-CTM))))
                     ((List includes? op %pt-path-ops) (%pt-path! s op args))
                     ((str=? op "q")
                       (%pt-put! s %S-STACK
                         (pair (List map (fn (_ k) (%pt-get s k)) (list %S-CTM %S-FONT %S-SIZE %S-TC %S-TW %S-TH %S-TL %S-RISE))
                               (%pt-get s %S-STACK))))
                     ((str=? op "Q")
                       (unless (null? (%pt-get s %S-STACK))
                         ((fn (each ks vs) (unless (null? ks) (%pt-put! s (first ks) (first vs)) (each (rest ks) (rest vs))))
                          (list %S-CTM %S-FONT %S-SIZE %S-TC %S-TW %S-TH %S-TL %S-RISE) (first (%pt-get s %S-STACK)))
                         (%pt-put! s %S-STACK (rest (%pt-get s %S-STACK)))))
                     ((str=? op "BMC") (%pt-put! s %S-MARKS (pair (List map (fn (_ _) ()) %pt-mark-keys) (%pt-get s %S-MARKS))))
                     ((str=? op "BDC") (%pt-mark! f s res (arg args 0)))
                     ((str=? op "EMC") (%pt-unmark! s))
                     ((match ((str=? op "Do") (%pt-image? f (Pdf lookup f (Pdf lookup f res "XObject") (%pt-name (arg args 0))))) (#t #f))
                       (%pt-image! s))
                     ((str=? op "Do")
                       ((fn (_ form)
                          (when (match ((int< 0 depth) (match ((%pt-tagged? form (lit stream)) (str=? (%pt-name (Pdf lookup f form "Subtype")) "Form")) (#t #f))) (#t #f))
                            ((fn (_ ctm r)
                               (%pt-put! s %S-CTM (%pt-concat (%pt-matrix (List reverse (%pt-items (Pdf lookup f form "Matrix")))) ctm))
                               (run f s ((fn (_ own) (match ((null? own) res) (#t own))) (Pdf lookup f form "Resources"))
                                    (Pdf read (first r) 0 (int+ (List ref 2 r) 1)) (int- depth 1))
                               (%pt-put! s %S-CTM ctm))
                             (%pt-get s %S-CTM) (Pdf data f form))))
                        (Pdf lookup f (Pdf lookup f res "XObject") (%pt-name (arg args 0)))))
                     (#t ())))
                 (first (rest v)))
                (when (int= (int& ops 255) 255) (heap-collect))
                (self (rest l) () (int+ ops 1))))))
          (first l))))
     values () 0)))
; The text string at KEY in the dictionary D, its ends trimmed, or nil
; for none or an empty one.
(def %pt-entry-text
  (fn (_ f d key)
    ((fn (_ t)
       (match ((%pt-tagged? t (lit string)) ((fn (_ text) (match ((str=? text "") ()) (#t text))) (%pt-trim (%pt-text t))))
              (#t ())))
     (Pdf lookup f d key))))
; The keys a marked-content sequence's properties are read for: /Alt, a
; picture's alternative text; /Info, a code block's info string; /Src and
; /Title, a picture's destination and title.  /Info, /Src and /Title are
; PdfWrite's own, PDF naming none for them.
(def %pt-mark-keys (list "Alt" "Info" "Src" "Title"))
; A marked-content sequence begun with the properties PROPS, inline or a
; name in the resources RES's /Properties: its values of %pt-mark-keys
; kept while it is open.
(def %pt-mark!
  (fn (_ f s res props)
    ((fn (_ d)
       (%pt-put! s %S-MARKS (pair (List map (fn (_ k) (%pt-entry-text f d k)) %pt-mark-keys) (%pt-get s %S-MARKS)))
       (%pt-actual! f s d)
       (%pt-raw! f s d "Html" (lit html-block))
       (%pt-raw! f s d "HtmlInline" (lit html-inline)))
     (match ((%pt-tagged? props (lit name)) (Pdf lookup f (Pdf lookup f res "Properties") (%pt-name props)))
            (#t props)))))
; Raw HTML held at KEY in the properties D, Html for a block's and
; HtmlInline for an inline's (keys of PdfWrite's): a node of the kind
; KIND, as an image is, of no size at the CTM's origin, its text as it
; was.
(def %pt-raw!
  (fn (_ f s d key kind)
    ((fn (_ t)
       (when (%pt-tagged? t (lit string))
         ((fn (_ at)
            (%pt-put! s %S-IMAGES (pair (list (first at) (%pt-nth at 1) (first at) (%pt-nth at 1) (list kind (%pt-text t))) (%pt-get s %S-IMAGES))))
          (%pt-point (%pt-get s %S-CTM) 0 0))))
     (Pdf lookup f d key))))
; The innermost of the open marked content's values of the Nth of
; %pt-mark-keys, or nil.
(def %pt-marked
  (fn (_ s n)
    ((fn (self l)
       (match ((null? l) ())
              (#t ((fn (_ v) (match ((null? v) (self (rest l))) (#t v))) (%pt-nth (first l) n)))))
     (%pt-get s %S-MARKS))))
; Whether the XObject X is an image.
(def %pt-image?
  (fn (_ f x)
    (match ((%pt-tagged? x (lit stream)) (str=? (%pt-name (Pdf lookup f x "Subtype")) "Image")) (#t #f))))
; An image painted: the unit square through the CTM, with the innermost
; /Alt, /Src and /Title of the marked content it is in.
(def %pt-image!
  (fn (_ s)
    (def a (%pt-point (%pt-get s %S-CTM) 0 0))
    (def b (%pt-point (%pt-get s %S-CTM) 1000 1000))
    (%pt-put! s %S-IMAGES
      (pair (list (%pt-min (first a) (first b)) (%pt-max (%pt-nth a 1) (%pt-nth b 1))
                  (%pt-max (first a) (first b)) (%pt-min (%pt-nth a 1) (%pt-nth b 1))
                  (list (lit image) (match ((null? (%pt-marked s 2)) "") (#t (%pt-marked s 2))) (%pt-marked s 3)
                        (match ((null? (%pt-marked s 0)) ()) (#t (list (%pt-marked s 0))))))
            (%pt-get s %S-IMAGES)))))
; A page's runs, in the order shown.
(def %pt-runs (fn (_ f page) (List reverse (%pt-get (%pt-read f page) %S-RUNS))))

; --- pictures in a line -----------------------------------------------------
; A picture whose bottom is on a run's baseline, beside the run, is in that
; run's line: it is read as a run there, its text the object replacement
; character U+FFFC either side of its number among the document's pictures
; in lines, and the blocks read have each such text made the image.
(def %pt-object "\xef\xbf\xbc")
; Whether the run R is on the line whose baseline is Y at SIZE.
(def %pt-on? (fn (_ r y size) (int< (int* (%pt-abs (int- (%pt-nth r 1) y)) 100) (int* size 35))))
; The first of RUNS the picture IM, (LEFT TOP RIGHT BOTTOM NODE),
; is in the line of, or nil.
(def %pt-beside
  (fn (_ im runs)
    (List find
      (fn (_ r)
        (match ((not (%pt-on? r (%pt-nth im 3) (%pt-nth r 2))) #f)
               ((int< (int+ (int+ (first r) (%pt-nth r 3)) (int* 2 (%pt-nth r 2))) (first im)) #f)
               ((int< (int+ (%pt-nth im 2) (int* 2 (%pt-nth r 2))) (first r)) #f)
               (#t #t)))
      runs)))
; RUNS with the run P put in its line: before the first run there that
; starts right of it, else after the last run there.
(def %pt-put-in
  (fn (_ runs p)
    (def on? (fn (_ r) (%pt-on? r (%pt-nth p 1) (%pt-nth p 2))))
    ((fn (self l last? acc)
       (match ((null? l) (List reverse (pair p acc)))
              ((match ((on? (first l)) (not (int< (first (first l)) (first p)))) (#t #f)) (List append (List reverse (pair p acc)) l))
              ((match (last? (not (on? (first l)))) (#t #f)) (List append (List reverse (pair p acc)) l))
              (#t (self (rest l) (on? (first l)) (pair (first l) acc)))))
     runs #f ())))
; A page's RUNS and IMAGES, the pictures in lines numbered from BASE:
; (RUNS STANDING PICTURES), the runs with a run for each picture in a
; line, the pictures standing apart, and the images the pictures in lines
; are, in the order numbered.
(def %pt-lined
  (fn (_ runs images base)
    ((fn (self l runs standing pictures)
       (match ((null? l) (list runs (List reverse standing) (List reverse pictures)))
              (#t ((fn (_ im r)
                     (match ((null? r) (self (rest l) runs (pair im standing) pictures))
                            (#t (self (rest l)
                                      (%pt-put-in runs (list (first im) (%pt-nth r 1) (%pt-nth r 2) (int- (%pt-nth im 2) (first im))
                                                             (Str8 append %pt-object (Str8 str (int+ base (List length pictures))) %pt-object) 0))
                                      standing
                                      (pair (%pt-nth im 4) pictures)))))
                   (first l) (%pt-beside (first l) runs)))))
     (List reverse images) runs () ())))
; The number written in the bytes of T, below N, or nil.
(def %pt-numbered
  (fn (_ t n)
    (def len (str-byte-len t))
    ((fn (self i v)
       (match ((int< i len) ((fn (_ c) (match ((int< c 48) ()) ((int< 57 c) ()) (#t (self (int+ i 1) (int+ (int* v 10) (int- c 48)))))) (char->int (str-byte-ref t i))))
              ((int= len 0) ())
              ((int< v n) v)
              (#t ())))
     0 0)))
; The text T as inlines, each picture's text in it made the picture it
; numbers among PICTURES.
(def %pt-pictured-text
  (fn (self t pictures)
    (def n (str-byte-len t))
    (def a (Str8 index-of %pt-object t))
    (def after (fn (_ i) (str-byte-sub t i (int- n i))))
    (match ((null? a) (match ((int= n 0) ()) (#t (list t))))
           (#t ((fn (_ tail)
                  ((fn (_ b)
                     ((fn (_ k)
                        (match ((null? k) ((fn (_ more) (match ((match ((null? more) #f) (#t (str? (first more)))) (pair (Str8 append (str-byte-sub t 0 (int+ a 3)) (first more)) (rest more)))
                                                               (#t (pair (str-byte-sub t 0 (int+ a 3)) more))))
                                           (self tail pictures)))
                               (#t (List append (match ((int= a 0) ()) (#t (list (str-byte-sub t 0 a))))
                                                (pair (List ref k pictures) (self (str-byte-sub tail (int+ b 3) (int- (str-byte-len tail) (int+ b 3))) pictures))))))
                      (match ((null? b) ()) (#t (%pt-numbered (str-byte-sub tail 0 b) (List length pictures))))))
                   (Str8 index-of %pt-object tail)))
                (after (int+ a 3)))))))
; BLOCKS with each picture's text in their inlines made the picture it
; numbers among PICTURES.
(def %pt-pictured
  (fn (blocks! blocks pictures)
    (def inlines
      (fn (self l)
        (List flat-map
          (fn (_ x)
            (match ((str? x) (%pt-pictured-text x pictures))
                   ((%pt-tagged? x (lit link)) (list (list (lit link) (%pt-nth x 1) (%pt-nth x 2) (self (%pt-nth x 3)))))
                   ((match ((%pt-tagged? x (lit strong)) #t) (#t (%pt-tagged? x (lit emph)))) (list (list (first x) (self (%pt-nth x 1)))))
                   (#t (list x))))
          l)))
    (match
      ((null? pictures) blocks)
      (#t (List map
            (fn (_ b)
              (match ((eq? (first b) (lit paragraph)) (list (lit paragraph) (inlines (%pt-nth b 1))))
                     ((eq? (first b) (lit heading)) (list (lit heading) (%pt-nth b 1) (inlines (%pt-nth b 2))))
                     ((eq? (first b) (lit block-quote)) (list (lit block-quote) (blocks! (%pt-nth b 1) pictures)))
                     ((eq? (first b) (lit list))
                       (list (lit list) (%pt-nth b 1) (%pt-nth b 2) (%pt-nth b 3) (List map (fn (_ item) (blocks! item pictures)) (%pt-nth b 4))))
                     ((eq? (first b) (lit table))
                       (list (lit table) (%pt-nth b 1) (%pt-nth b 2) (List map (fn (_ row) (List map inlines row)) (%pt-nth b 3))))
                     (#t b)))
            blocks)))))
; A page followed: the state its content streams leave.
(def %pt-read
  (fn (_ f page)
    (def s (%pt-state))
    (def contents (Pdf lookup f page "Contents"))
    (def values
      (List flat-map
        (fn (_ c)
          ((fn (_ stream)
             (match ((%pt-tagged? stream (lit stream))
                      ((fn (_ r) (Pdf read (first r) 0 (int+ (List ref 2 r) 1))) (Pdf data f stream)))
                    (#t ())))
           (Pdf resolve f c)))
        (match ((%pt-tagged? contents (lit array)) (rest contents)) ((null? contents) ()) (#t (list contents)))))
    (%pt-run! f s (Pdf lookup f page "Resources") values 8)
    s))

; --- tables -----------------------------------------------------------------
; A table is a grid of rules: rules across and down that meet, two or more
; of each, the runs inside its cells.  A grid is (TOP BOTTOM ACROSS DOWN),
; ACROSS the heights its rules across are at, highest first, and DOWN where
; its rules down are, leftmost first.  Rules a point apart are one.
(def %pt-near? (fn (_ a b tolerance) (int< (%pt-abs (int- a b)) (int+ tolerance 1))))
; Whether the rule across H, (h Y LEFT RIGHT), and the rule down V,
; (v X BOTTOM TOP), meet.  The parts are read once each, straight off the
; lists: a page's grid asks this of every rule across with every rule down.
(def %pt-meet?
  (fn (_ h v)
    ((fn (_ y left right x bottom top)
       (match ((int< x (int- left 1500)) #f)
              ((int< (int+ right 1500) x) #f)
              ((int< y (int- bottom 1500)) #f)
              ((int< (int+ top 1500) y) #f)
              (#t #t)))
     (first (rest h)) (first (rest (rest h))) (first (rest (rest (rest h))))
     (first (rest v)) (first (rest (rest v))) (first (rest (rest (rest v)))))))
; VALUES sorted by BEFORE?, with those a point from the one
; before left out.
(def %pt-distinct
  (fn (_ values before?)
    ((fn (self l acc)
       (match ((null? l) (List reverse acc))
              ((match ((null? acc) #f) (#t (%pt-near? (first l) (first acc) 1000))) (self (rest l) acc))
              (#t (self (rest l) (pair (first l) acc)))))
     (List sort before? values) ())))
; The grids RULES make: each set of rules that meet one another, kept when
; it holds two rules across and two down.
(def %pt-grids
  (fn (_ rules)
    (def across (List filter (fn (_ r) (eq? (first r) (lit h))) rules))
    (def down (List filter (fn (_ r) (eq? (first r) (lit v))) rules))
    ; The set HS and VS grown by the rules of HL and VL that meet it, met
    ; through others too.  NEW-H and NEW-V are the rules the last step added:
    ; a rule still in HL or VL met none of the earlier ones, so only those are
    ; asked, and each pair of rules is asked once in each direction however
    ; many steps the set takes to close.
    (def grow
      (fn (self hs vs new-h new-v hl vl)
        ((fn (_ more-h more-v)
           (match ((match ((null? more-h) (null? more-v)) (#t #f)) (pair hs vs))
                  (#t (self (List append more-h hs) (List append more-v vs) more-h more-v
                            (List filter (fn (_ h) (not (List includes? h more-h))) hl)
                            (List filter (fn (_ v) (not (List includes? v more-v))) vl)))))
         (List filter (fn (_ h) (List any? (fn (_ v) (%pt-meet? h v)) new-v)) hl)
         (List filter (fn (_ v) (List any? (fn (_ h) (%pt-meet? h v)) new-h)) vl))))
    ((fn (self hl vl acc)
       (match
         ((null? hl) (List reverse acc))
         (#t ((fn (_ set)
                (self (List filter (fn (_ h) (not (List includes? h (first set)))) hl)
                      (List filter (fn (_ v) (not (List includes? v (rest set)))) vl)
                      ((fn (_ ys xs)
                         (match ((match ((int< 1 (List length ys)) (int< 1 (List length xs))) (#t #f))
                                  (pair (list (first ys) (List last ys) ys xs) acc))
                                (#t acc)))
                       (%pt-distinct (List map (fn (_ h) (%pt-nth h 1)) (first set)) (fn (_ a b) (int< b a)))
                       (%pt-distinct (List map (fn (_ v) (%pt-nth v 1)) (rest set)) (fn (_ a b) (int< a b))))))
              (grow (list (first hl)) () (list (first hl)) () (rest hl) vl)))))
     across down ())))
; Whether the run R is inside GRID: its middle across, its baseline down.
(def %pt-inside?
  (fn (_ grid r)
    ((fn (_ mx y)
       (match ((int< y (%pt-nth grid 1)) #f) ((int< (%pt-nth grid 0) y) #f)
              ((int< mx (first (%pt-nth grid 3))) #f) ((int< (List last (%pt-nth grid 3)) mx) #f)
              (#t #t)))
     (int+ (%pt-nth r 0) (int/ (%pt-nth r 3) 2)) (%pt-nth r 1))))
; Where among the bounds BOUNDS, in order, X falls: the place of the
; last bound it is past by BEFORE?, from 0.
(def %pt-slot
  (fn (_ x bounds past?)
    ((fn (self l k) (match ((null? (rest l)) (int- k 1)) ((past? x (first (rest l))) (self (rest l) (int+ k 1))) (#t k)))
     bounds 0)))
; The cells of GRID from RUNS: rows highest first, each its cells' runs
; leftmost first.
(def %pt-cells
  (fn (_ grid runs)
    (def ys (%pt-nth grid 2))
    (def xs (%pt-nth grid 3))
    (List map
      (fn (_ r)
        (List map
          (fn (_ c)
            (List filter
              (fn (_ run)
                (match ((int= r (%pt-slot (%pt-nth run 1) ys (fn (_ y b) (int< y b)))) (int= c (%pt-slot (int+ (%pt-nth run 0) (int/ (%pt-nth run 3) 2)) xs (fn (_ x b) (int< b x)))))
                       (#t #f)))
              runs))
          (List range 0 (int- (List length xs) 1))))
      (List range 0 (int- (List length ys) 1)))))
; How a column's cells sit in it, from each cell's first line and the
; column's edges LEFT and RIGHT: by which varies least from cell to cell
; -- the gap on the left, the gap on the right, or the difference of the
; two -- nil, right or center.  Nil too for cells set no one way, a point
; and a half off or more, or too few cells to tell; nil is flush left, as
; text is set.
(def %pt-align
  (fn (_ firsts left right)
    (def lgs (List map (fn (_ line) (int- (%pt-nth line 0) left)) firsts))
    (def rgs (List map (fn (_ line) (int- right (%pt-nth line 3))) firsts))
    (def spread (fn (_ xs) (int- (List fold %pt-max (first xs) xs) (List fold %pt-min (first xs) xs))))
    (def l (spread lgs))
    (def r (spread rgs))
    (def c (List fold (fn (_ m k) (%pt-max m (%pt-abs (int- (List ref k lgs) (List ref k rgs))))) 0 (List range 0 (List length lgs))))
    (match ((int< (List length firsts) 2) ())
           ((int< 1500 (%pt-min l (%pt-min r c))) ())
           ((match ((int< r l) #f) ((int< c l) #f) (#t #t)) ())
           ((int< c r) (lit center))
           (#t (lit right)))))
; The table the grid GRID makes of RUNS, as a block that waits for the
; links' destinations: (pt-table HEAD? ALIGNS ROWS), a row its cells'
; lines.  Rows and columns with nothing in them are left out; a first row
; all bold, of two or more, is the header, its bold taken off.
(def %pt-grid-table
  (fn (_ grid runs)
    (def all (%pt-cells grid runs))
    (def rows (List filter (fn (_ row) (List any? (fn (_ c) (not (null? c))) row)) all))
    (def used (List filter (fn (_ c) (List any? (fn (_ row) (not (null? (List ref c row)))) rows)) (List range 0 (List length (first all)))))
    (def kept (List map (fn (_ row) (List map (fn (_ c) (List ref c row)) used)) rows))
    (def bold? (fn (_ r) (match ((str=? (%pt-trim (%pt-nth r 4)) "") #t) (#t (int= (int& (%pt-nth r 5) 1) 1)))))
    (def head?
      (match ((int< (List length kept) 2) #f)
             (#t (List all? (fn (_ c) (List all? bold? c)) (first kept)))))
    (def plain (fn (_ r) (List append (List take 5 r) (list (int- (%pt-nth r 5) (int& (%pt-nth r 5) 1))))))
    (def lined
      ((fn (_ rs) (List map (fn (_ row) (List map (fn (_ c) (%pt-lines c)) row)) rs))
       (match (head? (pair (List map (fn (_ c) (List map plain c)) (first kept)) (rest kept))) (#t kept))))
    (def xs (%pt-nth grid 3))
    (list (lit pt-table) head?
          (List map
            (fn (_ c)
              (%pt-align (List flat-map (fn (_ row) ((fn (_ ls) (match ((null? ls) ()) (#t (list (first ls))))) (List ref c row)))
                                        lined)
                         (List ref c xs) (List ref (int+ c 1) xs)))
            (List range 0 (List length used)))
          lined)))
; A cell's lines as inlines, DESTS the links' destinations: its lines
; joined by spaces, as a cell is one line of a table.
(def %pt-cell
  (fn (_ lines dests)
    (match ((null? lines) ())
           (#t (%pt-unbroken (%pt-inlines (%pt-joined lines ()) dests))))))
; INLINES with each softbreak a space, inside links and styles too.
(def %pt-unbroken
  (fn (self inlines)
    (%pt-merged
      (List map
        (fn (_ x)
          (match ((str? x) x)
                 ((%pt-tagged? x (lit softbreak)) " ")
                 ((%pt-tagged? x (lit link)) (list (lit link) (%pt-nth x 1) (%pt-nth x 2) (self (%pt-nth x 3))))
                 ((%pt-tagged? x (lit strong)) (list (lit strong) (self (%pt-nth x 1))))
                 ((%pt-tagged? x (lit emph)) (list (lit emph) (self (%pt-nth x 1))))
                 (#t x)))
        inlines))))
; A line that stands for a block found apart from the text: (X Y 0 X
; pt-block BLOCK), Y its top.
(def %pt-block? (fn (_ line) (eq? (%pt-nth line 4) (lit pt-block))))
; Whether the rule across H is a thematic break: two inches long or more
; and not under a run, as an underline is.
(def %pt-break-rule?
  (fn (_ h runs)
    (match ((int< (int- (%pt-nth h 3) (%pt-nth h 2)) 144000) #f)
           (#t (not (List any? (fn (_ r) (match ((int< (%pt-nth r 1) (%pt-nth h 1)) #f)
                                                ((int< (int* (%pt-nth r 2) 4) (int* 10 (int- (%pt-nth r 1) (%pt-nth h 1)))) #f)
                                                ((int< (int+ (%pt-nth r 0) (%pt-nth r 3)) (%pt-nth h 2)) #f)
                                                ((int< (%pt-nth h 3) (%pt-nth r 0)) #f)
                                                (#t #t)))
                               runs))))))
; A page's IMAGES as lines that stand for them, (X KEY 0 RIGHT pt-block
; (pt-picture TOP BOTTOM NODE)): KEY a body line BODY below the top, where
; a line of text set at its top would have its baseline -- below a marker
; beside it, and as far below the text before it as a line of text is.
(def %pt-picture-lines
  (fn (_ images body)
    (List map (fn (_ im) (list (first im) (int- (%pt-nth im 1) body) 0 (%pt-nth im 2) (lit pt-block)
                               (list (lit pt-picture) (%pt-nth im 1) (%pt-nth im 3) (%pt-nth im 4))))
              images)))
; The /Info a text LINE was shown inside: that of a run in INFOS, each
; (Y . INFO), within a third of its size of its baseline; nil for none or
; a line that stands for a block.
(def %pt-info-of
  (fn (_ infos line)
    (match ((%pt-block? line) ())
           (#t ((fn (_ e) (match ((null? e) ()) (#t (rest e))))
                (List find (fn (_ e) (int< (int* 3 (%pt-abs (int- (first e) (%pt-nth line 1)))) (%pt-nth line 2))) infos))))))
; A line's top for the bars beside it: a picture's own, else its baseline.
(def %pt-line-top
  (fn (_ line)
    (match ((match ((%pt-block? line) (eq? (first (%pt-nth line 5)) (lit pt-picture))) (#t #f)) (%pt-nth (%pt-nth line 5) 1))
           (#t (%pt-nth line 1)))))
; A page's lines from the state PAGE it left, its runs RUNS: the runs a grid
; holds read as a table, each table, thematic break and picture a line that
; stands for it, set among the text's lines by its height; and each line
; given the places of the quote bars beside it, leftmost first.
(def %pt-page-lines
  (fn (_ page runs)
    (def rules (%pt-get page %S-RULES))
    (def grids (%pt-grids rules))
    (def gridded? (fn (_ h) (List any? (fn (_ g) (match ((int< (%pt-nth h 1) (int- (%pt-nth g 1) 1000)) #f) ((int< (int+ (%pt-nth g 0) 1000) (%pt-nth h 1)) #f) (#t #t))) grids)))
    (def text (%pt-lines (List filter (fn (_ r) (not (List any? (fn (_ g) (%pt-inside? g r)) grids))) runs)))
    (def blocks
      (List append
        (List map (fn (_ g) (list (first (%pt-nth g 3)) (%pt-nth g 0) 0 (List last (%pt-nth g 3)) (lit pt-block)
                                  (%pt-grid-table g (List filter (fn (_ r) (%pt-inside? g r)) runs))))
                  grids)
        (List map (fn (_ h) (list (%pt-nth h 2) (%pt-nth h 1) 0 (%pt-nth h 3) (lit pt-block) (list (lit thematic-break))))
                  (List filter (fn (_ h) (match ((eq? (first h) (lit h)) (match ((gridded? h) #f) (#t (%pt-break-rule? h runs)))) (#t #f)))
                               rules))
        (%pt-picture-lines (%pt-get page %S-IMAGES) (%pt-body text))))
    ; A plumb rule in no grid is a quote's bar, beside the lines right of it
    ; and between its ends.
    (def bars
      (List filter
        (fn (_ v)
          (match ((not (eq? (first v) (lit v))) #f)
                 (#t (not (List any? (fn (_ g) (match ((int< (%pt-nth v 3) (int- (%pt-nth g 1) 1000)) #f)
                                                      ((int< (int+ (%pt-nth g 0) 1000) (%pt-nth v 2)) #f)
                                                      ((int< (%pt-nth v 1) (int- (first (%pt-nth g 3)) 1000)) #f)
                                                      ((int< (int+ (List last (%pt-nth g 3)) 1000) (%pt-nth v 1)) #f)
                                                      (#t #t)))
                                   grids)))))
        rules))
    (def infos (%pt-get page %S-INFOS))
    (def barred
      (fn (_ line)
        (List append line
          (list (List sort int<
                  (List map (fn (_ v) (%pt-nth v 1))
                    (List filter (fn (_ v) (match ((not (int< (%pt-nth v 1) (%pt-nth line 0))) #f)
                                                  ((int< (%pt-line-top line) (%pt-nth v 2)) #f)
                                                  (#t (not (int< (%pt-nth v 3) (%pt-line-top line))))))
                                 bars)))
                (%pt-info-of infos line)))))
    ; Each standing line goes before the first text line below it.
    (List map barred
      (List fold
        (fn (_ lines b)
          ((fn (self l) (match ((null? l) (list b)) ((int< (%pt-nth (first l) 1) (%pt-nth b 1)) (pair b l)) (#t (pair (first l) (self (rest l))))))
           lines))
        text
        (List sort (fn (_ a b) (int< (%pt-nth b 1) (%pt-nth a 1))) blocks)))))

; --- lines ------------------------------------------------------------------
; A line is (X Y SIZE END PIECES SECOND): where it starts, its baseline,
; its largest font size, where its last run ends, its pieces in order, each
; (TEXT . STYLE), and where its second run starts, or nil with one run.
; A page's lines then have two more: the places of the quote bars beside
; each, and the /Info of the marked content it was shown in, or nil.
(def %pt-last-byte (fn (_ t) ((fn (_ n) (match ((int= n 0) 0) (#t (char->int (str-byte-ref t (int- n 1)))))) (str-byte-len t))))
(def %pt-first-byte (fn (_ t) (match ((int= (str-byte-len t) 0) 0) (#t (char->int (str-byte-ref t 0))))))
; How many spaces TEXT starts with, or ends with when END? is true.
(def %pt-spaces
  (fn (_ t end?)
    (def n (str-byte-len t))
    ((fn (self k)
       (match ((int< k n) (match ((int= (char->int (str-byte-ref t (match (end? (int- (int- n 1) k)) (#t k)))) 32) (self (int+ k 1))) (#t k)))
              (#t k)))
     0)))
; A finished line onto ACC: the spaces at its ends taken off its first and
; last pieces and off its extent, by its mean byte width.  A line of spaces
; alone is dropped.
(def %pt-closed
  (fn (_ x y size end pieces second acc)
    (def t (%str-concat (List map first pieces)))
    (def n (str-byte-len t))
    (def lead (%pt-spaces t #f))
    (def trail (%pt-spaces t #t))
    (match
      ((int= lead n) acc)
      (#t (pair
            (list (int+ x (int/ (int* (int- end x) lead) n)) y size (int- end (int/ (int* (int- end x) trail) n))
                  ((fn (self l first?)
                     (match ((null? l) ())
                            (#t ((fn (_ text)
                                   ((fn (_ a)
                                      ((fn (_ b) (pair (pair (str-byte-sub text a (int- b a)) (rest (first l))) (self (rest l) #f)))
                                       (match ((null? (rest l)) (%pt-max a (int- (str-byte-len text) (%pt-spaces text #t)))) (#t (str-byte-len text)))))
                                    (match (first? (%pt-spaces text #f)) (#t 0))))
                                 (first (first l))))))
                   pieces #t)
                  second)
            acc)))))
(def %pt-lines
  (fn (_ runs)
    ; LINE is (X Y SIZE END PIECES-REVERSED SECOND), or nil before the
    ; first run.
    (def close (fn (_ line acc) (match ((null? line) acc) (#t (%pt-closed (%pt-nth line 0) (%pt-nth line 1) (%pt-nth line 2) (%pt-nth line 3) (List reverse (%pt-nth line 4)) (%pt-nth line 5) acc)))))
    ((fn (self l line acc)
       (match
         ((null? l) (List reverse (close line acc)))
         (#t ((fn (_ x y size width text style)
                (match
                  ((match ((null? line) #f)
                          ((int< (int* (%pt-abs (int- y (%pt-nth line 1))) 100) (int* (%pt-max size (%pt-nth line 2)) 35))
                            (int< (int- (%pt-nth line 3) (int* 2 size)) x))
                          (#t #f))
                    ((fn (_ gap pieces)
                       (self (rest l)
                             (list (%pt-nth line 0) (%pt-nth line 1) (%pt-max size (%pt-nth line 2)) (%pt-max (%pt-nth line 3) (int+ x width))
                                   (pair (pair text style)
                                         (match ((match ((int< (int* size 15) (int* gap 100))
                                                          (match ((int= (%pt-last-byte (first (first pieces))) 32) #f) ((int= (%pt-first-byte text) 32) #f) (#t #t)))
                                                         (#t #f))
                                                  (pair (pair " " (rest (first pieces))) pieces))
                                                (#t pieces)))
                                   (match ((null? (%pt-nth line 5)) x) (#t (%pt-nth line 5))))
                             acc))
                     (int- x (%pt-nth line 3)) (%pt-nth line 4)))
                  (#t (self (rest l) (list x y size (int+ x width) (list (pair text style)) ()) (close line acc)))))
              (%pt-nth (first l) 0) (%pt-nth (first l) 1) (%pt-nth (first l) 2) (%pt-nth (first l) 3) (%pt-nth (first l) 4) (%pt-nth (first l) 5)))))
     runs () ())))
; A line's text, its pieces joined.
(def %pt-line-text (fn (_ line) (%str-concat (List map first (%pt-nth line 4)))))
; TEXT with no space at either end.
(def %pt-trim
  (fn (_ t)
    (def n (str-byte-len t))
    (def at (fn (_ i) (char->int (str-byte-ref t i))))
    (def a ((fn (self i) (match ((int< i n) (match ((int= (at i) 32) (self (int+ i 1))) (#t i))) (#t i))) 0))
    (def b ((fn (self j) (match ((int< a j) (match ((int= (at (int- j 1)) 32) (self (int- j 1))) (#t j))) (#t j))) n))
    (str-byte-sub t a (int- b a))))

; --- blocks -----------------------------------------------------------------
; The size most of the text is set in: each line's size, to the half point,
; weighed by its bytes.
(def %pt-body
  (fn (_ lines)
    (def counts
      (List fold
        (fn (_ acc line)
          ((fn (_ key n)
             ((fn (_ held) (match ((null? held) (pair (pair key n) acc)) (#t (do (%set-rest! held (int+ (rest held) n)) acc))))
              (List find (fn (_ e) (int= (first e) key)) acc)))
           (int/ (int+ (%pt-nth line 2) 250) 500) (str-byte-len (%pt-line-text line))))
        () lines))
    (int* 500 (first (List fold (fn (_ best e) (match ((int< (rest best) (rest e)) e) (#t best))) (pair 0 0) counts)))))
(def %pt-heading? (fn (_ line body) (int< (int* body 115) (int* (%pt-nth line 2) 100))))
(def %pt-lower? (fn (_ c) (match ((int< c 97) #f) ((int< 122 c) #f) (#t #t))))
(def %pt-letter? (fn (_ c) (match ((int< c 65) #f) ((int< c 91) #t) ((int< c 97) #f) ((int< c 123) #t) (#t (int< 127 c)))))
; The width the first word of LINE takes, by the line's mean byte width.
(def %pt-first-word
  (fn (_ line)
    (def t (%pt-trim (%pt-line-text line)))
    (def n (str-byte-len t))
    (def w ((fn (_ at) (match ((null? at) n) (#t at))) (Str8 index-of " " t)))
    (match ((int= n 0) 0) (#t (int/ (int* (int- (%pt-nth line 3) (%pt-nth line 0)) w) n)))))
; Whether every piece of LINE is set in a fixed-width font.
(def %pt-fixed? (fn (_ line) (List all? (fn (_ p) (int= (int& (rest p) 4) 4)) (%pt-nth line 4))))
; Whether LINE ends where the first word of NEXT would have fit after it,
; a third of its size for the space, short of RIGHT.
(def %pt-fits?
  (fn (_ line next right)
    (int< (int+ (int+ (%pt-nth line 3) (int/ (%pt-nth line 2) 3)) (%pt-first-word next)) right)))
; The right edge of LINES: the furthest a line that stands for no block ends.
(def %pt-right (fn (_ lines) (List fold (fn (_ m line) (match ((%pt-block? line) m) (#t (%pt-max m (%pt-nth line 3))))) 0 lines)))
; Whether the document sets its paragraphs apart: two lines of PAGES at
; the body's size BODY, neither fixed-width, one after the other more than
; the 1.6 sizes a block's gap is apart.
(def %pt-spaced?
  (fn (_ pages body)
    (def prose? (fn (_ line) (match ((%pt-block? line) #f) ((%pt-fixed? line) #f) (#t (int= (int* 500 (int/ (int+ (%pt-nth line 2) 250) 500)) body)))))
    (List any?
      (fn (_ lines)
        ((fn (self l)
           (match ((null? l) #f)
                  ((null? (rest l)) #f)
                  ((match ((prose? (first l)) (prose? (first (rest l)))) (#t #f))
                    (match ((int< (int* body 16) (int* (int- (%pt-nth (first l) 1) (%pt-nth (first (rest l)) 1)) 10)) #t)
                           (#t (self (rest l)))))
                  (#t (self (rest l)))))
         lines))
      pages)))
; Whether B starts a new block after A, the last of COUNT lines so far.
; RIGHT is the page's right edge, BODY the body's size.  A line that ends
; where B's first word would have fit ends a block unless SPACED?, the
; document setting its paragraphs apart; then it is a hard break.
(def %pt-break?
  (fn (_ a b count right body spaced?)
    (def size (%pt-nth a 2))
    (def dy (int- (%pt-nth a 1) (%pt-nth b 1)))
    (match
      ((not (eq? (%pt-heading? a body) (%pt-heading? b body))) #t)
      ((int< (int* size 10) (int* (%pt-abs (int- size (%pt-nth b 2))) 100)) #t)
      ((int< dy 1) #t)
      ((int< (int* size 16) (int* dy 10)) #t)
      ((not (equal? (%pt-nth a 6) (%pt-nth b 6))) #t)
      ((not (equal? (%pt-nth a 7) (%pt-nth b 7))) #t)
      ((%pt-heading? a body) #f)
      ; Code's lines go on however far each is indented or ends short.
      ((match ((%pt-fixed? a) (%pt-fixed? b)) (#t #f)) #f)
      ((match ((int< 1 count) (int< (int+ (%pt-nth a 0) (int/ size 2)) (%pt-nth b 0))) (#t #f)) #t)
      (spaced? #f)
      ((%pt-fits? a b right) #t)
      (#t #f))))
; --- list items --------------------------------------------------------------
; A line is a list item's first when its text leads with a marker and a
; space: a bullet, which no prose line begins with; a hyphen, an asterisk or
; a dash, which a wrapped line of prose may; or a number of three digits
; at most, then a period or a parenthesis.
(def %pt-bullets (list "\xe2\x80\xa2" "\xe2\x97\xa6" "\xe2\x96\xaa" "\xe2\x80\xa3" "\xc2\xb7" "\xe2\x88\x99" "\xe2\x97\x8f" "\xe2\x97\x8b" "\xe2\x96\xa0"))
(def %pt-dashes (list "-" "*" "\xe2\x80\x93" "\xe2\x80\x94"))
(def %pt-byte (fn (_ t i) (match ((int< i (str-byte-len t)) (char->int (str-byte-ref t i))) (#t 0))))
; Whether the byte of T at I ends a marker: a space, or T's end.
(def %pt-gap? (fn (_ t i) (match ((int= i (str-byte-len t)) #t) (#t (int= (%pt-byte t i) 32)))))
; How many bytes of T the one of MARKS it leads with takes, or nil.
(def %pt-led
  (fn (_ t marks)
    ((fn (_ m) (match ((null? m) ()) (#t (str-byte-len m))))
     (List find (fn (_ m) (match ((Str8 starts? m t) (%pt-gap? t (str-byte-len m))) (#t #f))) marks))))
(def %pt-digits
  (fn (self t i) (match ((int< (%pt-byte t i) 48) i) ((int< 57 (%pt-byte t i)) i) (#t (self t (int+ i 1))))))
(def %pt-number
  (fn (self t i end n) (match ((int= i end) n) (#t (self t (int+ i 1) end (int+ (int* n 10) (int- (%pt-byte t i) 48)))))))
; The marker TEXT leads with, or nil: (KIND NUMBER REST), KIND bullet, dash
; or number, NUMBER a numbered item's and else nil, REST the text after
; the marker and its spaces.
(def %pt-marker
  (fn (_ text)
    (def a (%pt-spaces text #f))
    (def t (str-byte-sub text a (int- (str-byte-len text) a)))
    (def after
      (fn (_ k)
        ((fn (_ r) ((fn (_ s) (str-byte-sub r s (int- (str-byte-len r) s))) (%pt-spaces r #f)))
         (str-byte-sub t k (int- (str-byte-len t) k)))))
    (def bullet (%pt-led t %pt-bullets))
    (def dash (%pt-led t %pt-dashes))
    (def d (%pt-digits t 0))
    (match ((not (null? bullet)) (list (lit bullet) () (after bullet)))
           ((not (null? dash)) (list (lit dash) () (after dash)))
           ((match ((int< 0 d)
                     (match ((int< d 4)
                              (match ((match ((int= (%pt-byte t d) 46) #t) (#t (int= (%pt-byte t d) 41))) (%pt-gap? t (int+ d 1)))
                                     (#t #f)))
                            (#t #f)))
                   (#t #f))
             (list (lit number) (%pt-number t 0 d 0) (after (int+ d 1))))
           (#t ()))))
; Whether LINE begins an item in a block that HEAD began: a bullet does
; in any block, a dash or a number only in one a marker began, where it
; is the list going on and not prose wrapped.
(def %pt-item-break?
  (fn (_ head line body)
    (match ((%pt-heading? line body) #f)
           (#t ((fn (_ m)
                  (match ((null? m) #f)
                         ((eq? (first m) (lit bullet)) #t)
                         (#t (not (null? (%pt-marker (%pt-line-text head)))))))
                (%pt-marker (%pt-line-text line)))))))
; INLINES as an item when they lead with a marker in plain text:
; (pt-item ORDERED? NUMBER INLINES EDGE), the marker taken off and EDGE
; where the item's own text starts, or nil.
(def %pt-item
  (fn (_ inlines group)
    ((fn (_ m)
       (match ((null? m) ())
              (#t (list (lit pt-item) (eq? (first m) (lit number)) (first (rest m))
                        (match ((str=? (first (rest (rest m))) "") (rest inlines))
                               (#t (pair (first (rest (rest m))) (rest inlines))))
                        (%pt-edge group)))))
     (match ((null? inlines) ()) ((str? (first inlines)) (%pt-marker (first inlines))) (#t ())))))
(def %pt-item? (fn (_ b) (eq? (first b) (lit pt-item))))
; Where the text of the item GROUP starts after its marker: where the run
; after the marker does when the marker is a run of its own, else where
; the second line starts, else past the marker and its spaces by the
; line's mean byte width.
(def %pt-edge
  (fn (_ group)
    (def line (first group))
    (def lead (%pt-marker (first (first (%pt-nth line 4)))))
    (def t (%pt-trim (%pt-line-text line)))
    (def m (%pt-marker t))
    (match
      ((match ((null? lead) #f) ((str=? (%pt-nth lead 2) "") (not (null? (%pt-nth line 5)))) (#t #f)) (%pt-nth line 5))
      ((not (null? (rest group))) (%pt-nth (first (rest group)) 0))
      ((null? m) (%pt-nth line 0))
      (#t (int+ (%pt-nth line 0)
                (int/ (int* (int- (%pt-nth line 3) (%pt-nth line 0)) (int- (str-byte-len t) (str-byte-len (%pt-nth m 2))))
                      (%pt-max 1 (str-byte-len t))))))))

; The lines of one page as groups, each the lines of a block in order.
; SPACED? whether the document sets its paragraphs apart.
(def %pt-groups
  (fn (_ lines body spaced?)
    (def right (%pt-right lines))
    ((fn (self l group count acc)
       (match
         ((null? l) (List reverse (match ((null? group) acc) (#t (pair (List reverse group) acc)))))
         ((%pt-block? (first l)) (self (rest l) () 0 (pair (list (first l)) (match ((null? group) acc) (#t (pair (List reverse group) acc))))))
         ((null? group) (self (rest l) (list (first l)) 1 acc))
         ((match ((%pt-item-break? (List last group) (first l) body) #t) (#t (%pt-break? (first group) (first l) count right body spaced?)))
           (self (rest l) (list (first l)) 1 (pair (List reverse group) acc)))
         (#t (self (rest l) (pair (first l) group) (int+ count 1) acc))))
     lines () 0 ())))
; A group's pieces in order, lines joined: a hyphen that ends a line before
; a small letter is dropped and the word joined; else a break marker, a
; piece whose text is nil, its style 1 when the line ends where the next
; line's first word would have fit short of RIGHT (a hard break), else 0.
; RIGHT nil marks none hard.
(def %pt-joined
  (fn (_ group right)
    ((fn (self l acc)
       (match
         ((null? l) (List reverse acc))
         (#t ((fn (_ pieces next)
                (match
                  ((null? next) (self (rest l) (List append (List reverse pieces) acc)))
                  (#t ((fn (_ last)
                         (def t (%pt-trim (first last)))
                         (def n (str-byte-len t))
                         (match
                           ((match ((int< 1 n)
                                     (match ((int= (%pt-last-byte t) 45)
                                              (match ((%pt-letter? (char->int (str-byte-ref t (int- n 2))))
                                                       (%pt-lower? (%pt-first-byte (%pt-trim (%pt-line-text next)))))
                                                     (#t #f)))
                                            (#t #f)))
                                   (#t #f))
                             (self (rest l) (pair (pair (str-byte-sub t 0 (int- n 1)) (rest last)) (List append (rest (List reverse pieces)) acc))))
                           (#t (self (rest l) (pair (pair () (match ((null? right) 0) ((%pt-fits? (first l) next right) 1) (#t 0)))
                                                    (List append (List reverse pieces) acc))))))
                       (first (List reverse pieces))))))
              (%pt-nth (first l) 4) (match ((null? (rest l)) ()) (#t (first (rest l))))))))
     group ())))
; Pieces as inlines: neighbours of one style joined, a bold piece strong, an
; italic one emph, a break marker a softbreak, or a hardbreak when its
; style is 1.
(def %pt-styled
  (fn (_ pieces)
    (def wrap
      (fn (_ text style)
        (match ((int< 3 style) (list (lit code) text))
               ((int= style 1) (list (lit strong) (list text)))
               ((int= style 2) (list (lit emph) (list text)))
               ((int= style 3) (list (lit strong) (list (list (lit emph) (list text)))))
               (#t text))))
    ((fn (self l text style acc)
       ; A styled piece's space at either end goes beside the node, not in it.
       (def flush
         (fn (_)
           (match ((null? text) acc)
                  ((str=? text "") acc)
                  ((int= style 0) (pair text acc))
                  (#t ((fn (_ inner)
                         (match ((str=? inner "") (pair text acc))
                                (#t ((fn (_ led)
                                       (match ((int= (%pt-last-byte text) 32) (pair " " (pair (wrap inner style) led)))
                                              (#t (pair (wrap inner style) led))))
                                     (match ((int= (%pt-first-byte text) 32) (pair " " acc)) (#t acc))))))
                       (%pt-trim text))))))
       (match
         ((null? l) (List reverse (flush)))
         ((null? (first (first l)))
           (self (rest l) () 0 (pair (list (match ((int= (rest (first l)) 1) (lit hardbreak)) (#t (lit softbreak)))) (flush))))
         ((null? text) (self (rest l) (first (first l)) (rest (first l)) acc))
         ((int= style (rest (first l))) (self (rest l) (%str-concat (list text (first (first l)))) style acc))
         (#t (self (rest l) (first (first l)) (rest (first l)) (flush)))))
     pieces () 0 ())))
; --- fields -----------------------------------------------------------------
; Field types by name, and the names of a form's methods and encodings.
(def %pt-field-names
  (list (pair "text" (lit text)) (pair "search" (lit search)) (pair "password" (lit password)) (pair "email" (lit email))
        (pair "url" (lit url)) (pair "number" (lit number)) (pair "hidden" (lit hidden)) (pair "file" (lit file))
        (pair "textarea" (lit textarea)) (pair "checkbox" (lit checkbox)) (pair "radio" (lit radio)) (pair "select" (lit select))
        (pair "submit" (lit submit)) (pair "button" (lit button))
        (pair "get" (lit get)) (pair "post" (lit post)) (pair "multipart" (lit multipart)) (pair "urlencoded" (lit urlencoded))))
(def %pt-field-sym
  (fn (_ name) ((fn (_ hit) (match ((null? hit) ()) (#t (rest hit)))) (List find (fn (_ e) (str=? (first e) name)) %pt-field-names))))
; The text of the string X as it is, or nil when X is no string.
(def %pt-string-text (fn (_ x) (match ((%pt-tagged? x (lit string)) (%pt-text x)) (#t ()))))
; The type of the widget W: its /XType (PdfWrite's), else what /FT, /Ff
; and /F say: a hidden field, a push button a button, a radio button, a
; check box, a combo box or list a select, a text field a password,
; textarea, file or text.
(def %pt-field-type
  (fn (_ f w)
    (def flags (%pt-int (Pdf lookup f w "Ff") 0))
    (def ft (%pt-name (Pdf lookup f w "FT")))
    (def bit? (fn (_ b) (not (int= (int& flags b) 0))))
    ((fn (_ own)
       (match ((not (null? own)) own)
              ((not (int= (int& (%pt-int (Pdf lookup f w "F") 0) 2) 0)) (lit hidden))
              ((str=? ft "Btn") (match ((bit? 65536) (lit button)) ((bit? 32768) (lit radio)) (#t (lit checkbox))))
              ((str=? ft "Ch") (lit select))
              ((bit? 8192) (lit password)) ((bit? 4096) (lit textarea)) ((bit? 1048576) (lit file))
              (#t (lit text))))
     (%pt-field-sym (%pt-name (Pdf lookup f w "XType"))))))
; The pairs (VALUE . LABEL) of the options array X, an option that is one
; string its own label.
(def %pt-options
  (fn (_ f x)
    (List map (fn (_ o) ((fn (_ parts) (match ((null? (rest parts)) (pair (first parts) (first parts))) (#t (pair (first parts) (%pt-nth parts 1)))))
                         (List map (fn (_ p) ((fn (_ t) (match ((null? t) "") (#t t))) (%pt-string-text (Pdf resolve f p))))
                                   (match ((%pt-tagged? o (lit array)) (%pt-items o)) (#t (list o))))))
              (List map (fn (_ o) (Pdf resolve f o)) (%pt-items (Pdf resolve f x))))))
; A page's form fields, each (LEFT TOP RIGHT BOTTOM NODE) as a picture is,
; NODE the (field TYPE NAME VALUE ON OPTIONS FORM) of a widget annotation
; with a field type: NAME its /T, VALUE a box's /Opt, a button's caption
; or else /V, ON whether a box's state is other than /Off, OPTIONS a
; select's /Opt or the /XOpt, and FORM the /XForm, (INDEX ACTION METHOD
; ENCODING), or nil.
(def %pt-widgets
  (fn (_ f page)
    (List flat-map
      (fn (_ w)
        (match
          ((not (match ((str=? (%pt-name (Pdf lookup f w "Subtype")) "Widget") (%pt-tagged? (Pdf lookup f w "FT") (lit name))) (#t #f))) ())
          (#t ((fn (_ type rect v form)
                 (def box? (List includes? type (list (lit checkbox) (lit radio))))
                 (list (list (%pt-min (%pt-nth rect 0) (%pt-nth rect 2)) (%pt-max (%pt-nth rect 1) (%pt-nth rect 3))
                             (%pt-max (%pt-nth rect 0) (%pt-nth rect 2)) (%pt-min (%pt-nth rect 1) (%pt-nth rect 3))
                             (list (lit field) type (%pt-entry-text f w "T")
                                   ((fn (_ t) (match ((null? t) "") (#t t)))
                                    (match (box? ((fn (_ opts) (match ((null? opts) ()) (#t (%pt-string-text (Pdf resolve f (first opts))))))
                                                  (%pt-items (Pdf lookup f w "Opt"))))
                                           ((List includes? type (list (lit submit) (lit button))) (%pt-string-text (Pdf lookup f (Pdf lookup f w "MK") "CA")))
                                           (#t (%pt-string-text v))))
                                   (match (box? (match ((%pt-tagged? v (lit name)) (not (str=? (%pt-name v) "Off"))) (#t #f))) (#t #f))
                                   (%pt-options f (Pdf lookup f w (match ((eq? type (lit select)) "Opt") (#t "XOpt"))))
                                   (match ((int= (List length form) 4)
                                            (list (first form) ((fn (_ t) (match ((null? t) "") (#t t))) (%pt-string-text (%pt-nth form 1)))
                                                  (%pt-field-sym (%pt-name (%pt-nth form 2))) (%pt-field-sym (%pt-name (%pt-nth form 3)))))
                                          (#t ()))))))
               (%pt-field-type f w) (List map (fn (_ n) (%pt-milli n)) (%pt-items (Pdf lookup f w "Rect")))
               (Pdf lookup f w "V") (List map (fn (_ x) (Pdf resolve f x)) (%pt-items (Pdf lookup f w "XForm")))))))
      (List filter (fn (_ w) (int= (List length (%pt-items (Pdf lookup f w "Rect"))) 4))
                   (List map (fn (_ a) (Pdf resolve f a)) (%pt-items (Pdf lookup f page "Annots")))))))
; --- links ------------------------------------------------------------------
; A page's link annotations that go to a URI, each (X1 Y1 X2 Y2 DEST
; TITLE) in thousandths of a point, the rectangle's corners in order, and
; TITLE the annotation's /Contents or nil.
(def %pt-annotations
  (fn (_ f page)
    (List flat-map
      (fn (_ a)
        ((fn (_ rect uri)
           (match ((match ((str=? (%pt-name (Pdf lookup f a "Subtype")) "Link")
                            (match ((int= (List length rect) 4) (%pt-tagged? uri (lit string))) (#t #f)))
                           (#t #f))
                    (list (list (%pt-min (%pt-nth rect 0) (%pt-nth rect 2)) (%pt-min (%pt-nth rect 1) (%pt-nth rect 3))
                                (%pt-max (%pt-nth rect 0) (%pt-nth rect 2)) (%pt-max (%pt-nth rect 1) (%pt-nth rect 3))
                                (str-byte-sub (first (rest uri)) 0 (first (rest (rest uri))))
                                (%pt-entry-text f a "Contents"))))
                  (#t ())))
         (List map (fn (_ n) (%pt-milli n)) (%pt-items (Pdf lookup f a "Rect")))
         (Pdf lookup f (Pdf lookup f a "A") "URI")))
      (List map (fn (_ a) (Pdf resolve f a)) (%pt-items (Pdf lookup f page "Annots"))))))
(def %pt-min (fn (_ a b) (match ((int< a b) a) (#t b))))
; The place among ANNOTATIONS, from 0, of the first whose rectangle holds
; the middle of the run from X on the baseline Y, WIDTH long at SIZE; nil
; for none.
(def %pt-over
  (fn (self annotations x y width size k)
    (match ((null? annotations) ())
           (#t ((fn (_ a mid)
                  (match ((match ((int< mid (%pt-nth a 0)) #f) ((int< (%pt-nth a 2) mid) #f)
                                 ((int< y (int- (%pt-nth a 1) (int/ size 2))) #f) ((int< (%pt-nth a 3) y) #f) (#t #t))
                           k)
                         (#t (self (rest annotations) x y width size (int+ k 1)))))
                (first annotations) (int+ x (int/ width 2)))))))
; The place of the first of the annotations side by side that go where
; the one at K goes: a link set over two lines is two rectangles and one
; link.
(def %pt-first-of
  (fn (self annotations k)
    (match ((int= k 0) 0)
           ((str=? (%pt-nth (%pt-nth annotations k) 4) (%pt-nth (%pt-nth annotations (int- k 1)) 4)) (self annotations (int- k 1)))
           (#t k))))
; RUNS with each run a link is over marked in its style: 8 times the
; link's number is added, the links numbered from BASE plus 1, so a
; style's low three bits stay the font's.
(def %pt-linked
  (fn (_ runs annotations base)
    (match ((null? annotations) runs)
           (#t (List map
                 (fn (_ r)
                   ((fn (_ k)
                      (match ((null? k) r)
                             (#t (list (%pt-nth r 0) (%pt-nth r 1) (%pt-nth r 2) (%pt-nth r 3) (%pt-nth r 4)
                                       (int+ (%pt-nth r 5) (int* 8 (int+ (int+ base (%pt-first-of annotations k)) 1)))))))
                    (%pt-over annotations (%pt-nth r 0) (%pt-nth r 1) (%pt-nth r 3) (%pt-nth r 2) 0)))
                 runs)))))
; PIECES with a break marker between two pieces of one link put in it, its
; style kept.
(def %pt-bridged
  (fn (self pieces before)
    (match ((null? pieces) ())
           ((match ((null? (first (first pieces))) (not (null? (rest pieces)))) (#t #f))
             ((fn (_ after)
                (pair (pair () (int+ (int% (rest (first pieces)) 8) (match ((int= before after) (int* 8 before)) (#t 0))))
                      (self (rest pieces) 0)))
              (int/ (rest (first (rest pieces))) 8)))
           (#t (pair (first pieces) (self (rest pieces) (int/ (rest (first pieces)) 8)))))))
; The pieces that lead L and are in the link numbered K, their styles the
; fonts' alone, and what follows: (PIECES . REST).
(def %pt-segment
  (fn (self l k acc)
    (match ((null? l) (pair (List reverse acc) ()))
           ((int= (int/ (rest (first l)) 8) k) (self (rest l) k (pair (pair (first (first l)) (int% (rest (first l)) 8)) acc)))
           (#t (pair (List reverse acc) l)))))
; INLINES as a link to TARGET, its (DEST . TITLE), a space at either end
; left outside it.
(def %pt-link
  (fn (_ target inlines)
    (def lead? (match ((str? (first inlines)) (int= (%pt-first-byte (first inlines)) 32)) (#t #f)))
    (def tail? (match ((str? (List last inlines)) (int= (%pt-last-byte (List last inlines)) 32)) (#t #f)))
    (def cut
      (fn (_ x front?)
        ((fn (_ n) (match (front? (str-byte-sub x n (int- (str-byte-len x) n))) (#t (str-byte-sub x 0 (int- (str-byte-len x) n)))))
         (%pt-spaces x (not front?)))))
    (def inner
      (List filter (fn (_ x) (match ((str? x) (not (str=? x ""))) (#t #t)))
        ((fn (_ led) (match (tail? (List append (List init led) (list (cut (List last led) #f)))) (#t led)))
         (match (lead? (pair (cut (first inlines) #t) (rest inlines))) (#t inlines)))))
    (match ((null? inner) inlines)
           (#t (List append (match (lead? (list " ")) (#t ()))
                            (list (list (lit link) (first target) (rest target) (%pt-merged inner)))
                            (match (tail? (list " ")) (#t ())))))))
; Pieces as inlines, the pieces a link is over inside a (link DEST TITLE
; INLINES): DESTS holds each link's (DEST . TITLE) in the order the links
; are numbered.
(def %pt-inlines
  (fn (_ pieces dests)
    ((fn (self l)
       (match ((null? l) ())
              (#t ((fn (_ k)
                     ((fn (_ cut)
                        ((fn (_ inlines)
                           (List append
                             (match ((int= k 0) inlines) ((null? inlines) ()) (#t (%pt-link (List ref (int- k 1) dests) inlines)))
                             (self (rest cut))))
                         (%pt-styled (first cut))))
                      (%pt-segment l k ())))
                   (int/ (rest (first l)) 8)))))
     (%pt-bridged pieces 0))))
; Inlines with strings side by side made one.
(def %pt-merged
  (fn (self l)
    (match ((null? l) ())
           ((null? (rest l)) l)
           ((match ((str? (first l)) (str? (first (rest l)))) (#t #f))
             (self (pair (%str-concat (list (first l) (first (rest l)))) (rest (rest l)))))
           (#t (pair (first l) (self (rest l)))))))
; The heading sizes of the lines, largest first.
(def %pt-heading-sizes
  (fn (_ lines body)
    (def sizes
      (List fold
        (fn (_ acc line)
          ((fn (_ key) (match ((%pt-heading? line body) (match ((List includes? key acc) acc) (#t (pair key acc)))) (#t acc)))
           (int/ (int+ (%pt-nth line 2) 250) 500)))
        () lines))
    ; An insertion sort, largest first: a document has a handful of sizes.
    (List fold
      (fn (_ sorted k)
        ((fn (self l) (match ((null? l) (list k)) ((int< (first l) k) (pair k l)) (#t (pair (first l) (self (rest l)))))) sorted))
      () sizes)))
; --- code -------------------------------------------------------------------
; TEXT K times over.
(def %pt-repeat (fn (self t k) (match ((int< k 1) "") (#t (%str-concat (list t (self t (int- k 1))))))))
; The baseline steps between the lines of GROUP, the smallest, or nil for
; one line.
(def %pt-step
  (fn (self group)
    (match ((null? (rest group)) ())
           (#t ((fn (_ dy more) (match ((null? more) dy) (#t (%pt-min dy more))))
                (int- (%pt-nth (first group) 1) (%pt-nth (first (rest group)) 1))
                (self (rest group)))))))
; The fixed-width LINES as a code block's text, STEP the baseline step of
; code: each line led by as many spaces as it starts right of the
; leftmost, by the mean width of the lines' bytes; ended by a newline;
; and followed by a blank line for each step past one to the next.
(def %pt-code-text
  (fn (_ lines step-of)
    (def step (step-of (%pt-nth (first lines) 2)))
    (def left (List fold (fn (_ m line) (%pt-min m (%pt-nth line 0))) (%pt-nth (first lines) 0) lines))
    (def span (List fold (fn (_ n line) (int+ n (int- (%pt-nth line 3) (%pt-nth line 0)))) 0 lines))
    (def bytes (List fold (fn (_ n line) (int+ n (str-byte-len (%pt-line-text line)))) 0 lines))
    (def width (%pt-max 1 (int/ span (%pt-max 1 bytes))))
    (def steps
      (fn (_ a b)
        (match ((null? step) 1)
               (#t (int/ (int+ (int* 2 (int- (%pt-nth a 1) (%pt-nth b 1))) step) (int* 2 step))))))
    ((fn (self l acc)
       (match ((null? l) (%str-concat (List reverse acc)))
              (#t (self (rest l)
                        (pair (%str-concat (list (%pt-repeat " " (int/ (int+ (int* 2 (int- (%pt-nth (first l) 0) left)) width) (int* 2 width)))
                                                 (%pt-line-text (first l))
                                                 (%pt-repeat "\n" (match ((null? (rest l)) 1) (#t (steps (first l) (first (rest l))))))))
                              acc)))))
     lines ())))

; --- nesting ----------------------------------------------------------------
; A block where it stands: (pt-at LEFT EDGE TOP BOTTOM SIZE BARS BLOCK),
; LEFT where its leftmost line starts, EDGE where an item's own text does
; (LEFT for any other block), TOP and BOTTOM its first and last baselines,
; SIZE its first line's, and BARS the places of the quote bars beside it,
; leftmost first.
(def %pt-at (fn (_ left edge top bottom size bars block) (list (lit pt-at) left edge top bottom size bars block)))
(def %pt-at-left (fn (_ e) (%pt-nth e 1)))
(def %pt-at-edge (fn (_ e) (%pt-nth e 2)))
(def %pt-at-top (fn (_ e) (%pt-nth e 3)))
(def %pt-at-bottom (fn (_ e) (%pt-nth e 4)))
(def %pt-at-size (fn (_ e) (%pt-nth e 5)))
(def %pt-at-bars (fn (_ e) (%pt-nth e 6)))
(def %pt-at-block (fn (_ e) (%pt-nth e 7)))
(def %pt-code-at? (fn (_ e) (eq? (first (%pt-at-block e)) (lit pt-code))))
; Whether entry B is a line's distance or less below entry A on its page.
(def %pt-follows?
  (fn (_ a b)
    ((fn (_ dy) (match ((int< dy 1) #f) (#t (not (int< (int* (%pt-at-size a) 16) (int* dy 10))))))
     (int- (%pt-at-bottom a) (%pt-at-top b)))))
; Whether the bars OUTER lead the bars INNER.
(def %pt-within?
  (fn (self outer inner)
    (match ((null? outer) #t)
           ((null? inner) #f)
           ((int= (first outer) (first inner)) (self (rest outer) (rest inner)))
           (#t #f))))
; The info string of the code entry E: the /Info its first line was shown
; in, or "".
(def %pt-code-info
  (fn (_ e) ((fn (_ info) (match ((null? info) "") (#t info))) (%pt-nth (first (%pt-nth (%pt-at-block e) 1)) 7))))
; ENTRIES with code that goes on from the code before it -- in its size,
; beside its bars, with its info string, a whole number of steps below,
; STEP-OF a size's step or nil -- made one
; with it: a blank line parts a block's lines as a block does, and steps
; tell them apart.
(def %pt-code-joined
  (fn (self l step-of)
    (def whole?
      (fn (_ a b)
        ((fn (_ gap step)
           (match ((null? step) #f)
                  (#t ((fn (_ k) (match ((int< k 1) #f) (#t (not (int< step (int* 10 (%pt-abs (int- gap (int* k step)))))))))
                       (int/ (int+ (int* 2 gap) step) (int* 2 step))))))
         (int- (%pt-at-bottom a) (%pt-at-top b)) (step-of (%pt-at-size a)))))
    (match
      ((null? l) ())
      ((null? (rest l)) l)
      ((match ((%pt-code-at? (first l))
                (match ((%pt-code-at? (first (rest l)))
                         (match ((not (int= (%pt-at-size (first l)) (%pt-at-size (first (rest l))))) #f)
                                ((not (equal? (%pt-at-bars (first l)) (%pt-at-bars (first (rest l))))) #f)
                                ((not (equal? (%pt-code-info (first l)) (%pt-code-info (first (rest l))))) #f)
                                (#t (whole? (first l) (first (rest l))))))
                       (#t #f)))
              (#t #f))
        ((fn (_ a b)
           ((fn (_ left)
              (self (pair (%pt-at left left (%pt-at-top a) (%pt-at-bottom b) (%pt-at-size a) (%pt-at-bars a)
                                  (list (lit pt-code) (List append (%pt-nth (%pt-at-block a) 1) (%pt-nth (%pt-at-block b) 1))))
                          (rest (rest l)))
                    step-of))
            (%pt-min (%pt-at-left a) (%pt-at-left b))))
         (first l) (first (rest l))))
      (#t (pair (first l) (self (rest l) step-of))))))
; The blocks of ENTRIES, a table a page broke made one.
(def %pt-unwrapped (fn (_ entries) (%pt-tables-joined (List map %pt-at-block entries))))
; The entry for BLOCK made of ENTRIES, where the first of them stands.
(def %pt-around
  (fn (_ entries block)
    (%pt-at (%pt-at-left (first entries)) (%pt-at-left (first entries)) (%pt-at-top (first entries))
            (%pt-at-bottom (List last entries)) (%pt-at-size (first entries)) (%pt-at-bars (first entries)) block)))
; Entries L inside the quotes BARS and under an edge EDGE, TOL the play in
; a left edge: a block at EDGE or right of it is one; a block beside a bar
; of its own, and after it the blocks beside that bar too, a quote; and an
; item, and after it the blocks right of its marker, a list.  Answers
; (BUILT . REST), BUILT the entries made, REST the entries from the first
; outside the quotes, left of EDGE, or beside a bar left of it.
(def %pt-nest
  (fn (self l edge tol bars)
    (def n (List length bars))
    (def opened (fn (_ e) (match ((int< n (List length (%pt-at-bars e))) (List ref n (%pt-at-bars e))) (#t ()))))
    (match
      ((null? l) (pair () ()))
      ((not (%pt-within? bars (%pt-at-bars (first l)))) (pair () l))
      ((int< (%pt-at-left (first l)) (int- edge tol)) (pair () l))
      ((match ((null? (opened (first l))) #f) (#t (int< (opened (first l)) (int- edge tol)))) (pair () l))
      (#t ((fn (_ made)
             ((fn (_ more) (pair (pair (first made) (first more)) (rest more)))
              (self (rest made) edge tol bars)))
           (match
             ((not (null? (opened (first l))))
               ((fn (_ inner) (pair (%pt-around (first inner) (list (lit block-quote) (%pt-unwrapped (first inner)))) (rest inner)))
                (%pt-nest l (opened (first l)) tol (List take (int+ n 1) (%pt-at-bars (first l))))))
             ((%pt-item? (%pt-at-block (first l))) (%pt-list l tol bars))
             (#t (pair (first l) (rest l)))))))))
; The items of L's kind at its first's left and inside the quotes BARS,
; each with the blocks right of its marker after it, as a list entry, and
; what follows them.
(def %pt-list
  (fn (_ l tol bars)
    (def head (first l))
    (def ordered? (%pt-nth (%pt-at-block head) 1))
    (def kin?
      (fn (_ e)
        (match ((not (%pt-item? (%pt-at-block e))) #f)
               ((not (eq? (%pt-nth (%pt-at-block e) 1) ordered?)) #f)
               ((not (equal? (%pt-at-bars e) bars)) #f)
               (#t (not (int< tol (%pt-abs (int- (%pt-at-left e) (%pt-at-left head)))))))))
    ; An item's blocks start right of its marker, past the play.
    (def inside (fn (_ e) (%pt-max (%pt-at-edge e) (int+ (int+ (%pt-at-left e) tol) 1))))
    ; ITEMS, each (ENTRY . BLOCK-ENTRIES), latest first.
    ((fn (self more items)
       (match
         ((match ((null? more) #f) (#t (kin? (first more))))
           ((fn (_ inner) (self (rest inner) (pair (pair (first more) (first inner)) items)))
            (%pt-nest (rest more) (inside (first more)) tol bars)))
         (#t ((fn (_ its)
                (def seq (List flat-map (fn (_ it) it) its))
                (pair (%pt-around seq
                        (list (lit list) ordered? (match (ordered? (%pt-nth (%pt-at-block head) 2)) (#t ())) (%pt-tight? seq)
                              (List map
                                (fn (_ it)
                                  ((fn (_ inlines)
                                     (List append (match ((null? inlines) ()) (#t (list (list (lit paragraph) inlines))))
                                                  (%pt-unwrapped (rest it))))
                                   (%pt-nth (%pt-at-block (first it)) 3)))
                                its)))
                      more))
              (List reverse items)))))
     l ())))
; Whether no paragraph in the entries SEQ of a list -- its items and their
; blocks, in order -- is followed by the next at more than a line's
; distance.  A gap after any other block is its producer's spacing and
; not the list's, and an item with no text of its own, its marker beside
; the block it begins with, has no paragraph.
(def %pt-tight?
  (fn (self seq)
    (match ((null? seq) #t)
           ((null? (rest seq)) #t)
           ((match ((match ((%pt-item? (%pt-at-block (first seq))) (not (null? (%pt-nth (%pt-at-block (first seq)) 3)))) (#t (eq? (first (%pt-at-block (first seq))) (lit paragraph))))
                     (not (%pt-follows? (first seq) (first (rest seq)))))
                   (#t #f))
             #f)
           (#t (self (rest seq))))))
; The blocks of ENTRIES nested under BASE, the leftmost line's start; an
; entry left of it, or beside a bar left of it, begins again from there.
(def %pt-tree
  (fn (self l base tol)
    (match ((null? l) ())
           (#t ((fn (_ built) (List append (List map %pt-at-block (first built)) (self (rest built) base tol)))
                (%pt-nest l (List fold %pt-min (%pt-min base (%pt-at-left (first l))) (%pt-at-bars (first l))) tol ()))))))

; The entry of a picture's standing LINE, (X KEY 0 RIGHT pt-block
; (pt-picture TOP BOTTOM NODE)): NODE when it is an html-block, else a
; paragraph of it, from where it stands to its bottom at the body's size
; BODY, so a picture in a list is followed as a paragraph is.
(def %pt-picture-at
  (fn (_ line body)
    (def b (%pt-nth line 5))
    (%pt-at (first line) (first line) (%pt-nth line 1) (%pt-nth b 2) body (%pt-nth line 6)
            (match ((%pt-tagged? (%pt-nth b 3) (lit html-block)) (%pt-nth b 3))
                   (#t (list (lit paragraph) (list (%pt-nth b 3))))))))
; The entries of the lines GROUP, BODY the body's size, LEVEL a heading
; line's level, CODE? whether a group is code, DESTS the destinations of
; links, RIGHT the right edge a paragraph's hard breaks are read against or
; nil: a table or a thematic break, a heading, code as its lines, an item,
; or a paragraph; none for a heading or a paragraph with no text.
(def %pt-entry
  (fn (_ group body level code? dests right)
    (def left (List fold (fn (_ m line) (%pt-min m (%pt-nth line 0))) (%pt-nth (first group) 0) group))
    (def at (fn (_ edge block) (list (%pt-at left edge (%pt-nth (first group) 1) (%pt-nth (List last group) 1) (%pt-nth (first group) 2) (%pt-nth (first group) 6) block))))
    (match
      ((match ((%pt-block? (first group)) (eq? (first (%pt-nth (first group) 5)) (lit pt-picture))) (#t #f))
        (list (%pt-picture-at (first group) body)))
      ((%pt-block? (first group))
        ((fn (_ b)
           (at left
               (match ((eq? (first b) (lit pt-table))
                        (list (lit table) (%pt-nth b 1) (%pt-nth b 2)
                              (List map (fn (_ row) (List map (fn (_ c) (%pt-cell c dests)) row)) (%pt-nth b 3))))
                      (#t b))))
         (%pt-nth (first group) 5)))
      ((%pt-heading? (first group) body)
        ((fn (_ text)
           (match ((str=? text "") ()) (#t (at left (list (lit heading) (level (first group)) (list text))))))
         (%pt-trim (Str8 join " " (List map (fn (_ line) (%pt-trim (%pt-line-text line))) group)))))
      ((code? group) (at left (list (lit pt-code) group)))
      (#t ((fn (_ inlines)
             (match ((null? inlines) ())
                    (#t ((fn (_ item) (match ((null? item) (at left (list (lit paragraph) inlines)))
                                             (#t (at (%pt-nth item 4) item))))
                         (%pt-item inlines group)))))
           (%pt-merged (%pt-inlines (%pt-joined group right) dests)))))))
; The blocks of the pages' lines, DESTS the destinations of the links the
; lines' pieces are numbered into.
(def %pt-blocks
  (fn (_ pages dests)
    (def all (List filter (fn (_ line) (not (%pt-block? line))) (List flat-map (fn (_ lines) lines) pages)))
    (def body (%pt-body all))
    (def sizes (%pt-heading-sizes all body))
    (def level
      (fn (_ line)
        ((fn (_ at) (match ((null? at) 6) ((int< 5 at) 6) (#t (int+ at 1))))
         (List index-of (int/ (int+ (%pt-nth line 2) 250) 500) sizes))))
    (def tol (int/ body 2))
    (def base (List fold (fn (_ m line) (%pt-min m (%pt-nth line 0))) (match ((null? all) 0) (#t (%pt-nth (first all) 0))) all))
    (def spaced? (%pt-spaced? pages body))
    ; Each page as (RIGHT . GROUPS), RIGHT nil unless SPACED?.
    (def paged (List map (fn (_ lines) (pair (match (spaced? (%pt-right lines)) (#t ())) (%pt-groups lines body spaced?))) pages))
    (def groups (List flat-map rest paged))
    (def code? (fn (_ group) (match ((%pt-block? (first group)) #f) (#t (List all? %pt-fixed? group)))))
    ; Code's step in each size it is set in, the smallest seen.
    (def steps
      (List fold (fn (_ acc group) ((fn (_ s) (match ((null? s) acc) (#t (pair (pair (%pt-nth (first group) 2) s) acc)))) (%pt-step group)))
                 () (List filter code? groups)))
    (def step-of
      (fn (_ size)
        (List fold (fn (_ m e) (match ((not (int= (first e) size)) m) ((null? m) (rest e)) (#t (%pt-min m (rest e))))) () steps)))
    (%pt-tables-joined
      (%pt-tree
        (List map
          (fn (_ e)
            (match ((%pt-code-at? e)
                     (%pt-at (%pt-at-left e) (%pt-at-edge e) (%pt-at-top e) (%pt-at-bottom e) (%pt-at-size e) (%pt-at-bars e)
                             (list (lit code-block) (%pt-code-info e) (%pt-code-text (%pt-nth (%pt-at-block e) 1) step-of))))
                   (#t e)))
          (%pt-code-joined
            (List flat-map (fn (_ p) (List flat-map (fn (_ group) (%pt-entry group body level code? dests (first p))) (rest p))) paged)
            step-of))
        base tol))))
; BLOCKS with a table that goes on from the one before it -- as many
; columns, no header of its own, nothing between -- made one with it: a
; table a page breaks is one table.
(def %pt-tables-joined
  (fn (self blocks)
    (match
      ((null? blocks) ())
      ((null? (rest blocks)) blocks)
      ((match ((eq? (first (first blocks)) (lit table))
                (match ((eq? (first (first (rest blocks))) (lit table))
                         (match ((%pt-nth (first (rest blocks)) 1) #f)
                                (#t (int= (List length (%pt-nth (first blocks) 2)) (List length (%pt-nth (first (rest blocks)) 2))))))
                       (#t #f)))
              (#t #f))
        ((fn (_ a b)
           (self (pair (list (lit table) (%pt-nth a 1)
                             (List map (fn (_ k) ((fn (_ x y) (match ((null? x) y) (#t x))) (List ref k (%pt-nth a 2)) (List ref k (%pt-nth b 2))))
                                       (List range 0 (List length (%pt-nth a 2))))
                             (List append (%pt-nth a 3) (%pt-nth b 3)))
                       (rest (rest blocks)))))
         (first blocks) (first (rest blocks))))
      (#t (pair (first blocks) (self (rest blocks)))))))

; A text string object in UTF-8: UTF-16 after a byte order mark, else a byte
; a character.
(def %pt-text
  (fn (_ s)
    (def p (str->ptr (first (rest s))))
    (def n (first (rest (rest s))))
    (match ((match ((int< 1 n) (match ((int= (%pt-u8 p 0) 254) (int= (%pt-u8 p 1) 255)) (#t #f))) (#t #f))
             ((fn (self i acc)
                (match ((int< (int+ i 1) n)
                         ((fn (_ u)
                            ; A high surrogate and the low one after it are one
                            ; character past U+FFFF.
                            ((fn (_ low)
                               (match ((null? low) (self (int+ i 2) (pair (%pt-char u) acc)))
                                      (#t (self (int+ i 4) (pair (%pt-char (int+ 65536 (int+ (int* (int- u 55296) 1024) (int- low 56320)))) acc)))))
                             (match ((match ((int< u 55296) #f) ((int< 56319 u) #f) ((int< (int+ i 3) n) #t) (#t #f))
                                      ((fn (_ v) (match ((match ((int< v 56320) #f) ((int< 57343 v) #f) (#t #t)) v) (#t ()))) (%pt-big p (int+ i 2) 2)))
                                    (#t ()))))
                          (%pt-big p i 2)))
                       (#t (%str-concat (List reverse acc)))))
              2 ()))
           (#t ((fn (self i acc)
                  (match ((int< i n) (self (int+ i 1) (pair (%pt-char (%pt-u8 p i)) acc)))
                         (#t (%str-concat (List reverse acc)))))
                0 ())))))

(def-class PdfText ()
  (doc "A PDF's text as a document: (PdfText parse bytes length) answers the blocks (x/codec/document) the pages' runs of glyphs spell, headings and paragraphs, lines joined again and bold and italic fonts kept as strong and emph. (PdfText runs) answers one page's runs as they are placed, and (PdfText title) the document's title."
    (sample "(PdfText parse bytes size)" "(('heading 1 (\"1 Hello\")) ('paragraph (\"A paragraph, \" ('softbreak) \"its lines joined.\")))")
    (see parse) (see runs) (see title))
  (static
    (method runs (self (param f OBJECT "An open file, from (Pdf open)")
                       (param page LIST "A page, from (Pdf pages)"))
      (doc "The runs a page's content stream shows, in the order shown, each (X Y SIZE WIDTH TEXT STYLE): where the run starts in thousandths of a point from the page's lower left, its font size there, how far it runs, its text, and its font's style: 1 bold, 2 italic, 4 fixed-width, added together."
        (returns LIST "((X Y SIZE WIDTH TEXT STYLE) ...)")
        (sample "(PdfText runs f (first (Pdf pages f)))" "((72000 720000 12000 27336 \"Hello\" 0))"))
      (%pt-runs f page))
    (method blocks (self (param f OBJECT "An open file, from (Pdf open)"))
      (doc "The file's text as blocks: each page's runs gathered into lines, the lines into headings, paragraphs, items and code, and those nested by where they start and the quote bars beside them. A paragraph ends with its page."
        (returns LIST "A document's blocks")
        (sample "(PdfText blocks (Pdf open bytes size))" "what (PdfText parse bytes size) answers"))
      ; Each page's lines, the destinations of the links met so far, and
      ; the pictures in lines: a link's number is its place among them,
      ; and a picture's, so each is one number in the whole file.
      ((fn (_ read) (%pt-pictured (%pt-blocks (List reverse (first read)) (%pt-nth read 1)) (%pt-nth read 2)))
       (List fold
         (fn (_ acc page)
           ((fn (_ annotations followed)
              ((fn (_ lined)
                 (%pt-put! followed %S-IMAGES (%pt-nth lined 1))
                 ((fn (_ lines)
                    (heap-collect)
                    (list (pair lines (first acc))
                          (List append (%pt-nth acc 1) (List map (fn (_ a) (pair (%pt-nth a 4) (%pt-nth a 5))) annotations))
                          (List append (%pt-nth acc 2) (%pt-nth lined 2))))
                  (%pt-page-lines followed (%pt-linked (first lined) annotations (List length (%pt-nth acc 1))))))
               (%pt-lined (List reverse (%pt-get followed %S-RUNS)) (List append (%pt-get followed %S-IMAGES) (%pt-widgets f page)) (List length (%pt-nth acc 2)))))
            (%pt-annotations f page) (%pt-read f page)))
         (list () () ())
         (Pdf pages f))))
    (method parse (self (param s STRING "Bytes holding a PDF file")
                        . (param length INTEGER "How many bytes; default s's length to its first NUL"))
      (doc "Read a PDF into blocks: (heading LEVEL INLINES) for a line set larger than the body's size, the largest level 1, (list ORDERED? START TIGHT? ITEMS) for paragraphs side by side that each lead with a bullet or a number, the marker taken off, and (paragraph INLINES) for the rest, a line end a (softbreak), or a (hardbreak) where the next line's first word would have fitted and the document sets its paragraphs apart, a bold run (strong INLINES), an italic one (emph INLINES), and the runs under a link annotation that goes to a URI (link DEST TITLE INLINES), TITLE its /Contents or nil. A grid of ruled cells is (table HEAD? ALIGNS ROWS), its first row the header when all bold, a column right or center when its cells are set so, and a lone rule two inches long a (thematic-break). Lines all in a fixed-width font are (code-block INFO TEXT), each line indented by where it starts, INFO the /Info of the marked content they are shown in or \"\". The blocks right of an item's marker are the item's, a list inside it among them, and the blocks beside a plumb rule are a (block-quote BLOCKS). An image painted is (image SRC TITLE ALT), ALT the /Alt of the marked content around it, SRC its /Src or \"\" and TITLE its /Title or nil: an inline where its bottom is on a line's baseline beside its text, else a paragraph of one. Raw HTML held in an /Html or /HtmlInline is an html-block or an html-inline where it stands, and a form field's widget a (field TYPE NAME VALUE ON OPTIONS FORM) there. Raises a label 'value for a file (Pdf open) refuses."
        (returns LIST "A document's blocks")
        (sample "(PdfText parse bytes size)" "(('heading 1 (\"1 Hello\")) ('paragraph (\"This is a small paragraph\" ('softbreak) \"of text.\")))"))
      (PdfText blocks (Pdf open s (match ((null? length) (str-byte-len s)) (#t (first length))))))
    (method title (self (param s STRING "Bytes holding a PDF file")
                        . (param length INTEGER "How many bytes; default s's length to its first NUL"))
      (doc "The document's title: the /Title of its /Info dictionary, or nil with none or an empty one."
        (returns ANY "The title, or nil")
        (sample "(PdfText title bytes size)" "\"Annual Report\""))
      ((fn (_ f)
         ((fn (_ t) (match ((%pt-tagged? t (lit string)) ((fn (_ text) (match ((str=? text "") ()) (#t text))) (%pt-trim (%pt-text t)))) (#t ())))
          (Pdf lookup f (Pdf lookup f (Pdf trailer f) "Info") "Title")))
       (Pdf open s (match ((null? length) (str-byte-len s)) (#t (first length))))))))

(doc (provide x/codec/pdf-text PdfText)
  (sample "(PdfText parse bytes size)" "a PDF file's headings and paragraphs")
  (note "The blocks are a reading of where glyphs were placed, not a record the file holds: a file whose text was set out of order, or in columns, reads as it was set.")
  (see Pdf)
  "A PDF's text as the document tree: runs of glyphs gathered into lines, and lines into headings and paragraphs, homed on the PdfText class.")
