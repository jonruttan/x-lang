; codec/pdf-write.x -- PdfWrite: a document as a PDF file.
;
; (PdfWrite bytes BLOCKS) answers the bytes of a PDF that sets a document
; tree (x/codec/document) on US Letter pages: headings in bold at six sizes,
; paragraphs broken at spaces to the page's width and set ragged right,
; code in Courier, list items indented, quotes indented with a grey bar
; down their side, a rule for a thematic break, a table as a ruled grid,
; and a new page when one is full.
;
; The fonts are five of the standard fourteen, which a reader of PDF has
; and a file need not carry: Helvetica, its bold, its oblique and its bold
; oblique for text, emphasis and strong emphasis, and Courier for code.
; Their widths are Adobe's, from the fonts' metric files, here as tables a
; line is measured against; each font's dictionary carries the same widths.
;
; Text is written in WinAnsiEncoding, so a character outside it -- outside
; Latin-1 and the quotes, dashes and few letters Windows adds -- is written
; as a question mark inside a /Span sequence whose /ActualText is the
; character, so the text is kept though the page does not show it.  The
; title, and the text the file's dictionaries
; hold -- a picture's /Alt, a link's title, a code block's info string --
; are text strings, UTF-16 when past ASCII, so they keep any character.
; A link is its text with an annotation over it that
; goes where the link goes, one rectangle a line, its title the
; annotation's /Contents.  A code block's lines are each a marked-content
; sequence /Code whose properties hold its info string as /Info, when it
; has one; PDF names no key for a program's language, so the key is this
; writer's, and a reader that does not know it shows the lines as they
; are.  An image is a picture
; when the writer is given its file's bytes and they are a JPEG, PNG or
; GIF it sets, with its alternative text as the picture's /Alt, its
; destination and title as /Src and /Title, keys of this writer's; else it
; is that text.  A paragraph of one picture has lines of its own; a
; picture among text, in a heading or a cell, is set on the line, its
; bottom on the baseline, made smaller when it is taller than the text's
; size.  A form's field is a form field of the file's (ISO 32000-1, 12.7),
; a widget on its line that the viewer draws.  Raw HTML paints nothing: it is
; held where it stands, in a marked-content sequence whose /Html (a
; block's) or /HtmlInline (an inline's) is its text.  Lengths
; are integers in thousandths of a point: a width in the tables times a
; size is one.
;
; The file is plain but for its pictures: its content streams are not
; compressed, and the only bytes past ASCII are text's and pictures'.  Not
; yet here: other page sizes and fonts, and justified text.

(module x/codec/pdf-write)
(import x/type/class)
(import x/core/list)
(import x/type/vector)
(import x/codec/pdf-glyphs pdf-encoding)
(import x/codec/bytes)

(import x/core/doors int% int& int* int+ int- int->ptr int/ int< int<< int= int| obj-make obj-ref obj-set! ptr->int ptr-ref ptr-set! str->ptr str-byte-len str-byte-sub str-make type-of)

; --- the page ---------------------------------------------------------------
(def %pw-width 612000)
(def %pw-height 792000)
(def %pw-margin 72000)
(def %pw-body 11)
; A heading's size by its level.
(def %pw-sizes (list 20 16 14 12 11 11))
; How far a quote or a list item is set in.
(def %pw-indent 18000)
; How far right of a quote's edge its bar stands.
(def %pw-bar 5000)

; --- widths -----------------------------------------------------------------
; The widths of the codes 32 to 255 of WinAnsiEncoding, in thousandths of
; the size, 0 for a code the encoding leaves out.  The oblique faces have
; their upright's widths; every glyph of Courier is 600.
(def %pw-regular
  (Vector from-list (list
        278 278 355 556 556 889 667 191 333 333 389 584 278 333 278 278 556 556 556 556 556 556 556 556 556 556 278
        278 584 584 584 556 1015 667 667 722 722 667 611 778 722 278 500 667 556 833 722 778 667 778 722 667 611 722
        667 944 667 667 611 278 278 278 469 556 333 556 556 500 556 556 278 556 556 222 222 500 222 833 556 556 556
        556 333 500 278 556 500 722 500 500 500 334 260 334 584 0 556 0 222 556 333 1000 556 556 333 1000 667 333
        1000 0 611 0 0 222 222 333 333 350 556 1000 333 1000 500 333 944 0 500 667 278 333 556 556 556 556 260 556
        333 737 370 556 584 333 737 333 400 584 333 333 333 556 537 278 333 333 365 556 834 834 834 611 667 667 667
        667 667 667 1000 722 667 667 667 667 278 278 278 278 722 722 778 778 778 778 778 584 778 722 722 722 722 667
        667 611 556 556 556 556 556 556 889 500 556 556 556 556 278 278 278 278 556 556 556 556 556 556 556 584 611
        556 556 556 556 500 556 500)))
(def %pw-bold
  (Vector from-list (list
        278 333 474 556 556 889 722 238 333 333 389 584 278 333 278 278 556 556 556 556 556 556 556 556 556 556 333
        333 584 584 584 611 975 722 722 722 722 667 611 778 722 278 556 722 611 833 722 778 667 778 722 667 611 722
        667 944 667 667 611 333 278 333 584 556 333 556 611 556 611 556 333 611 611 278 278 556 278 889 611 611 611
        611 389 556 333 611 556 778 556 556 500 389 280 389 584 0 556 0 278 556 500 1000 556 556 333 1000 667 333
        1000 0 611 0 0 278 278 500 500 350 556 1000 333 1000 556 333 944 0 500 667 278 333 556 556 556 556 280 556
        333 737 370 556 584 333 737 333 400 584 333 333 333 611 556 278 333 333 365 556 834 834 834 611 722 722 722
        722 722 722 1000 722 667 667 667 667 278 278 278 278 722 722 778 778 778 778 778 584 778 722 722 722 722 667
        667 611 556 556 556 556 556 556 889 556 556 556 556 556 278 278 278 278 611 611 611 611 611 611 611 584 611
        611 611 611 611 556 611 556)))
; A font is its number: 0 Helvetica, 1 bold, 2 oblique, 3 bold oblique, 4
; Courier.  So a style's bold is 1 and its italic 2, and code is 4.
(def %pw-fonts
  (list (list "Helvetica" "32/FontBBox[-166 -225 1000 931]/ItalicAngle 0/Ascent 718/Descent -207/CapHeight 718/StemV 88")
        (list "Helvetica-Bold" "32/FontBBox[-170 -228 1003 962]/ItalicAngle 0/Ascent 718/Descent -207/CapHeight 718/StemV 140")
        (list "Helvetica-Oblique" "96/FontBBox[-170 -225 1116 931]/ItalicAngle -12/Ascent 718/Descent -207/CapHeight 718/StemV 88")
        (list "Helvetica-BoldOblique" "96/FontBBox[-174 -228 1114 962]/ItalicAngle -12/Ascent 718/Descent -207/CapHeight 718/StemV 140")
        (list "Courier" "33/FontBBox[-23 -250 715 805]/ItalicAngle 0/Ascent 629/Descent -157/CapHeight 562/StemV 51")))
; The width of CODE in FONT, in thousandths of the size; a negative one is
; shown as a question mark.
(def %pw-wide
  (fn (self font code)
    (match ((int= font 4) 600)
           ((int< code 0) (self font 63))
           ((int< code 32) 0)
           ((int< 255 code) 0)
           ((int= (int& font 1) 1) (obj-ref %pw-bold (int+ (int- code 32) 1)))
           (#t (obj-ref %pw-regular (int+ (int- code 32) 1))))))

; --- text -------------------------------------------------------------------
(def %pw-u8 (fn (_ p i) (int& (ptr-ref p i 1) 255)))
; The WinAnsi code of a code point, or for one it lacks the code point
; made negative: a question mark is shown for it, with the character as the
; /ActualText.
(def %pw-code
  (fn (_ cp)
    (match ((int< cp 32) 32)
           ((int< cp 127) cp)
           ((int< cp 160) (int- 0 cp))
           ((int< cp 256) cp)
           (#t ((fn (self c) (match ((int< 159 c) (int- 0 cp)) ((eq? (pdf-encoding "WinAnsiEncoding" c) cp) c) (#t (self (int+ c 1))))) 128)))))
; The code point of the UTF-8 at I of P, before N: (CODE-POINT . NEXT).  A
; byte that starts no character is itself.
(def %pw-cp
  (fn (_ p i n)
    (def b (%pw-u8 p i))
    (def more (fn (_ k) (match ((int< (int+ i k) n) (int& (%pw-u8 p (int+ i k)) 63)) (#t 0))))
    (match ((int< b 192) (pair b (int+ i 1)))
           ((int< b 224) (pair (int| (int<< (int& b 31) 6) (more 1)) (int+ i 2)))
           ((int< b 240) (pair (int| (int| (int<< (int& b 15) 12) (int<< (more 1) 6)) (more 2)) (int+ i 3)))
           (#t (pair (int| (int| (int| (int<< (int& b 7) 18) (int<< (more 1) 12)) (int<< (more 2) 6)) (more 3)) (int+ i 4))))))
; A string of the codes in the list CS, as a PDF literal string's inside:
; a parenthesis or a reverse solidus after a reverse solidus.
(def %pw-literal
  (fn (_ cs)
    (def s (str-make (int+ (int* 2 (List length cs)) 1)))
    (def p (str->ptr s))
    ((fn (self l i)
       (match ((null? l) (ptr-set! p i 0 1))
              ((match ((int= (first l) 40) #t) ((int= (first l) 41) #t) ((int= (first l) 92) #t) (#t #f))
                (do (ptr-set! p i 92 1) (ptr-set! p (int+ i 1) (first l) 1) (self (rest l) (int+ i 2))))
              (#t (do (ptr-set! p i (first l) 1) (self (rest l) (int+ i 1))))))
     cs 0)
    s))
; A length in thousandths as a PDF number: 72000 is 72, 5400 is 5.4.
(def %pw-number
  (fn (_ m)
    (def a (match ((int< m 0) (int- 0 m)) (#t m)))
    (def whole (Str8 str (int/ a 1000)))
    (def frac (int% a 1000))
    (Str8 append
      (match ((int< m 0) "-") (#t ""))
      whole
      (match ((int= frac 0) "")
             ((int= (int% frac 100) 0) (Str8 append "." (Str8 str (int/ frac 100))))
             ((int= (int% frac 10) 0) (Str8 append "." (match ((int< frac 100) "0") (#t "")) (Str8 str (int/ frac 10))))
             (#t (Str8 append "." (match ((int< frac 10) "00") ((int< frac 100) "0") (#t "")) (Str8 str frac)))))))

; --- chunks -----------------------------------------------------------------
; Inlines become chunks, the runs of text between spaces: a chunk is a list
; of pieces, each (FONT CODES WIDTH LINK), its codes most recent first, its
; width in thousandths of the size, and the link it is in, the (link DEST
; TITLE INLINES) itself, or nil.  A picture is a piece (-1 () WIDTH LINK
; ENTRY IMAGE W H) of the state S's, set at SIZE: W by H in thousandths of
; a point, no taller than SIZE.  With S nil an image is its alternative
; text.  Raw HTML is a piece (-2 () 0 LINK TEXT), as wide as nothing, and
; a form's field a piece (-3 () WIDTH LINK FIELD).  A line may end after
; any chunk; the symbol break among the chunks ends one.
(def %pw-chunks
  (fn (_ inlines base s size)
    (def codes ())
    (def wide 0)
    (def font 0)
    (def link ())
    (def pieces ())
    (def chunks ())
    (def end-piece!
      (fn (_)
        (unless (null? codes)
          (set! pieces (pair (list font codes wide link) pieces))
          (set! codes ())
          (set! wide 0))))
    (def end-chunk!
      (fn (_)
        (end-piece!)
        (unless (null? pieces)
          (set! chunks (pair (List reverse pieces) chunks))
          (set! pieces ()))))
    (def text!
      (fn (_ t f)
        (unless (int= f font) (end-piece!) (set! font f))
        (def p (str->ptr t))
        (def n (str-byte-len t))
        ((fn (self i)
           (when (int< i n)
             ((fn (_ at)
                (match ((match ((int= (first at) 32) #t) ((int= (first at) 10) #t) ((int= (first at) 9) #t) (#t #f)) (end-chunk!))
                       (#t ((fn (_ c) (set! codes (pair c codes)) (set! wide (int+ wide (%pw-wide f c)))) (%pw-code (first at)))))
                (self (rest at)))
              (%pw-cp p i n))))
         0)))
    (def walk (fn (_ l style)
       (unless (null? l)
         ((fn (_ x)
            (match
              ((str? x) (text! x style))
              ((eq? (first x) (lit emph)) (walk (first (rest x)) (match ((int= style 4) 4) (#t (int| style 2)))))
              ((eq? (first x) (lit strong)) (walk (first (rest x)) (match ((int= style 4) 4) (#t (int| style 1)))))
              ((eq? (first x) (lit code)) (text! (first (rest x)) 4))
              ((eq? (first x) (lit styled)) (walk (first (rest (rest x))) style))
              ((eq? (first x) (lit softbreak)) (end-chunk!))
              ((eq? (first x) (lit hardbreak)) (do (end-chunk!) (set! chunks (pair (lit break) chunks))))
              ((eq? (first x) (lit link))
                (do (end-piece!) (set! link x)
                    (walk (List ref 3 x) style)
                    (end-piece!) (set! link ())))
              ((List includes? (first x) (list (lit image) (lit html-inline) (lit field)))
                ((fn (_ p) (match ((null? p) (walk (List ref 3 x) style)) (#t (do (end-piece!) (set! pieces (pair p pieces))))))
                 (%pw-placed-piece s x link size)))
              (#t ())))
          (first l))
         (walk (rest l) style))))
    (walk inlines base)
    (end-chunk!)
    (List reverse chunks)))
; The operators SHOWN that set a line of a code block whose info string
; is INFO: inside a /Code sequence that carries it, when it is not empty.
(def %pw-coded
  (fn (_ info shown)
    (match ((match ((str? info) (not (str=? info ""))) (#t #f)) (Str8 append "/Code<</Info" (%pw-text-string info) ">>BDC " shown "EMC\n"))
           (#t shown))))
; A line of code as one chunk of one Courier piece, its spaces kept.
(def %pw-verbatim
  (fn (_ line)
    (def p (str->ptr line))
    (def n (str-byte-len line))
    ((fn (self i codes)
       (match ((int< i n) ((fn (_ at) (self (rest at) (pair (%pw-code (first at)) codes))) (%pw-cp p i n)))
              ((null? codes) ())
              (#t (list (list (list 4 codes (int* 600 (List length codes)) ()))))))
     0 ())))
; LENGTH times NUM over DEN, to a hundredth of a point, so a product stays
; inside a 32-bit word.
(def %pw-side (fn (_ length num den) (int* (int/ (int* (int/ length 10) num) den) 10)))
; The piece of the IMAGE in LINK on a line of text at SIZE when it is a
; picture in the state S, else nil: a CSS pixel a pixel, made smaller to
; SIZE's height when it is taller.
(def %pw-picture-piece
  (fn (_ s image link size)
    ((fn (_ entry)
       (match ((null? entry) ())
              (#t ((fn (_ across down)
                     ((fn (_ wh) (list -1 () (int/ (first wh) size) link entry image (first wh) (rest wh)))
                      (match ((int< (int* size 1000) (int* down %pw-px)) (pair (%pw-side (int* size 1000) across down) (int* size 1000)))
                             (#t (pair (int* across %pw-px) (int* down %pw-px))))))
                   (List ref 1 entry) (List ref 2 entry)))))
     (%pw-entry s image))))
; The piece the inline X, an image or raw HTML, is placed by in LINK on a
; line of text at SIZE in the state S: raw HTML's, a picture's, or nil
; for an image that is no picture.
(def %pw-placed-piece
  (fn (_ s x link size)
    (match ((eq? (first x) (lit html-inline)) (list -2 () 0 link (List ref 1 x)))
           ((eq? (first x) (lit field)) (list -3 () (%pw-field-wide x) link x))
           (#t (%pw-picture-piece s x link size)))))
; The width of TEXT in Helvetica, in thousandths of the size.
(def %pw-text-wide
  (fn (_ text)
    (def p (str->ptr text))
    (def n (str-byte-len text))
    ((fn (self i w) (match ((int< i n) ((fn (_ at) (self (rest at) (int+ w (%pw-wide 0 (%pw-code (first at)))))) (%pw-cp p i n))) (#t w)))
     0 0)))
; The width of the FIELD's box in thousandths of the size: a check box or
; a radio button one square, a hidden field none, a button its label's, a
; select its widest option's, any other as wide as its value or 20 digits
; (HTML's default size and cols), each but the square and the hidden with
; half the size beside its text.
(def %pw-field-wide
  (fn (_ field)
    (def type (List ref 1 field))
    (def value (match ((str? (List ref 3 field)) (List ref 3 field)) (#t "")))
    (match ((List includes? type (list (lit checkbox) (lit radio))) 1000)
           ((eq? type (lit hidden)) 0)
           ((List includes? type (list (lit submit) (lit button))) (int+ 500 (%pw-text-wide value)))
           ((eq? type (lit select)) (int+ 500 (List fold (fn (_ m o) (%pw-max m (%pw-text-wide (rest o)))) 0 (List ref 5 field))))
           (#t (int+ 500 (%pw-max (%pw-text-wide value) (int* 20 (%pw-wide 0 48))))))))
(def %pw-chunk-width(fn (_ chunk) (List fold (fn (_ w piece) (int+ w (List ref 2 piece))) 0 chunk)))
; The space after CHUNK: its last piece's font's, so a styled word's space
; is the plain text's when plain text follows the word in its chunk, and
; the plain text's after a picture.
(def %pw-space (fn (_ chunk) (%pw-wide (%pw-max 0 (first (List last chunk))) 32)))
; CHUNKS as lines no wider than ROOM, in thousandths of the size: each a
; list of chunks.  A chunk wider than the room has a line to itself.
(def %pw-lines
  (fn (_ chunks room)
    ((fn (self l line used acc)
       (def close (fn (_) (match ((null? line) acc) (#t (pair (List reverse line) acc)))))
       (match
         ((null? l) (List reverse (close)))
         ((eq? (first l) (lit break)) (self (rest l) () 0 (pair (List reverse line) acc)))
         (#t ((fn (_ w)
                (match ((null? line) (self (rest l) (list (first l)) w acc))
                       ((int< room (int+ (int+ used (%pw-space (first line))) w)) (self (rest l) (list (first l)) w (close)))
                       (#t (self (rest l) (pair (first l) line) (int+ (int+ used (%pw-space (first line))) w) acc))))
              (%pw-chunk-width (first l))))))
     chunks () 0 ())))

; --- pages ------------------------------------------------------------------
; The state a document is set in: a vector of where the next line's top is,
; the page being set as content strings most recent first, the pages
; done, each (CONTENT ANNOTATIONS PICTURES WIDGETS), the page being set's
; link annotations and its fields' widgets, each (widget . DICT), most
; recent first, the bars of the quotes open, each
; (X . TOP), the innermost first, the image files given, each (DEST .
; FILE), the pictures made from them, each (DEST . ENTRY) most recent
; first, and the numbers of the pictures the page being set shows.
(def %pw-vector (type-of (Vector make 0 ())))
(def %pw-state
  (fn (_ files)
    (def s (obj-make %pw-vector 9))
    (obj-set! s 0 3)
    (obj-set! s 1 (int- %pw-height %pw-margin))
    (obj-set! s 2 ())
    (obj-set! s 3 ())
    (obj-set! s 4 ())
    (obj-set! s 5 ())
    (obj-set! s 6 files)
    (obj-set! s 7 ())
    (obj-set! s 8 ())
    s))
(def %pw-y (fn (_ s) (obj-ref s 1)))
(def %pw-put! (fn (_ s text) (obj-set! s 2 (pair text (obj-ref s 2)))))
; A quote's bar at X from TOP down to the cursor, in grey.
(def %pw-bar!
  (fn (_ s x top)
    (when (int< (%pw-y s) top)
      (%pw-put! s (Str8 append "0.6 G " (%pw-rule "2" x top x (%pw-y s)) "0 G\n")))))
; The page done, each open quote's bar drawn down to where it ends, and
; a new one begun, the bars going on from its top.
(def %pw-page!
  (fn (_ s)
    (List for-each (fn (_ bar) (%pw-bar! s (first bar) (rest bar))) (obj-ref s 5))
    (def widget? (fn (_ a) (pair? a)))
    (obj-set! s 3 (pair (list (%str-concat (List reverse (obj-ref s 2)))
                              (%str-concat (List reverse (List filter (fn (_ a) (not (widget? a))) (obj-ref s 4))))
                              (List reverse (obj-ref s 8))
                              (List reverse (List map rest (List filter widget? (obj-ref s 4)))))
                        (obj-ref s 3)))
    (obj-set! s 4 ())
    (obj-set! s 8 ())
    (obj-set! s 2 ())
    (obj-set! s 1 (int- %pw-height %pw-margin))
    (obj-set! s 5 (List map (fn (_ bar) (pair (first bar) (%pw-y s))) (obj-ref s 5)))))
; Make room for HIGH below the cursor, on a new page when this one has none.
(def %pw-need! (fn (_ s high) (when (int< (int- (%pw-y s) high) %pw-margin) (%pw-page! s))))
; Move the cursor down HIGH; no further than the page's top when it is there.
(def %pw-down!
  (fn (_ s high)
    (unless (int= (%pw-y s) (int- %pw-height %pw-margin)) (obj-set! s 1 (int- (%pw-y s) high)))))
; The link the space between the chunks A and B is in: theirs when A ends
; and B begins in one link, else none.
(def %pw-between
  (fn (_ a b)
    ((fn (_ x y) (match ((same? x y) x) (#t ()))) (List ref 3 (List last a)) (List ref 3 (first b)))))
; The bytes of S as a literal string's inside.
(def %pw-bytes
  (fn (_ s)
    (def p (str->ptr s))
    (def n (str-byte-len s))
    (%pw-literal ((fn (self i acc) (match ((int< i n) (self (int+ i 1) (pair (%pw-u8 p i) acc))) (#t (List reverse acc)))) 0 ()))))
; A link annotation over the baseline Y from X1 to X2 at SIZE, for LINK, a
; (link DEST TITLE INLINES): to DEST, its TITLE the /Contents when it has
; one, the text an annotation is described by (ISO 32000-1, Table 164).
(def %pw-annotation
  (fn (_ x1 x2 y size link)
    (def title (List ref 2 link))
    (Str8 append "<</Type/Annot/Subtype/Link/Rect[" (%pw-number x1) " " (%pw-number (int- y (int* size 200))) " "
                 (%pw-number x2) " " (%pw-number (int+ y (int* size 800))) "]/Border[0 0 0]"
                 (match ((match ((str? title) (not (str=? title ""))) (#t #f)) (Str8 append "/Contents" (%pw-text-string title))) (#t ""))
                 "/A<</S/URI/URI(" (%pw-bytes (List ref 1 link)) ")>>>>")))
; The annotations of a line's chunks set from X on the baseline Y at SIZE:
; one for each run of pieces in one link, the space between two chunks of
; the link inside it.
(def %pw-annotations
  (fn (_ chunks x y size)
    ; The line's pieces in order, each space between chunks a piece too.
    (def pieces
      ((fn (self l prev acc)
         (match ((null? l) (List reverse acc))
                (#t (self (rest l) (first l)
                          (List append (List reverse (first l))
                                       (match ((null? prev) acc)
                                              (#t (pair (list 0 () (%pw-space prev) (%pw-between prev (first l))) acc))))))))
       chunks () ()))
    ; A field's widget, (widget . DICT), onto ACC.
    (def widget
      (fn (_ piece at acc)
        (match ((int= (first piece) -3) (pair (pair (lit widget) (%pw-widget (List ref 4 piece) at (int+ at (int* (List ref 2 piece) size)) y size)) acc))
               (#t acc))))
    ((fn (self l at link from acc)
       (def close (fn (_ to) (match ((null? link) acc) (#t (pair (%pw-annotation from to y size link) acc)))))
       (match ((null? l) (List reverse (close at)))
              (#t ((fn (_ piece next)
                     (match ((same? (List ref 3 piece) link) (self (rest l) next link from (widget piece at acc)))
                            (#t (self (rest l) next (List ref 3 piece) at (widget piece at (close at))))))
                   (first l) (int+ at (int* (List ref 2 (first l)) size))))))
     pieces x () x ())))
; Field types by name, and the names of a form's methods and encodings.
(def %pw-field-names
  (list (pair (lit text) "text") (pair (lit search) "search") (pair (lit password) "password") (pair (lit email) "email")
        (pair (lit url) "url") (pair (lit number) "number") (pair (lit hidden) "hidden") (pair (lit file) "file")
        (pair (lit textarea) "textarea") (pair (lit checkbox) "checkbox") (pair (lit radio) "radio") (pair (lit select) "select")
        (pair (lit submit) "submit") (pair (lit button) "button")
        (pair (lit get) "get") (pair (lit post) "post") (pair (lit multipart) "multipart") (pair (lit urlencoded) "urlencoded")))
(def %pw-field-name
  (fn (_ sym) ((fn (_ hit) (match ((null? hit) "text") (#t (rest hit)))) (List find (fn (_ e) (eq? (first e) sym)) %pw-field-names))))
; The widget annotation of the field FIELD, (field TYPE NAME VALUE ON
; OPTIONS FORM), over the baseline Y from X1 to X2 at SIZE, a form field
; of its own (ISO 32000-1, 12.7): a check box or radio button a button
; field whose /Opt is its value and whose state is /Yes when it is on, a
; submit or other button a push button whose caption is its value, a
; select a combo box of its options, any other a text field whose value
; is /V, a password's, a textarea's and a file's flagged so; a hidden
; field hidden.  /XType, its type, and /XForm, its form (INDEX ACTION
; METHOD ENCODING), are keys of this writer's; a submit button submits to
; the form's action.  The viewer draws the field (/NeedAppearances).
(def %pw-widget
  (fn (_ field x1 x2 y size)
    (def type (List ref 1 field))
    (def value (match ((str? (List ref 3 field)) (List ref 3 field)) (#t "")))
    (def form (List ref 6 field))
    (def ts (fn (_ key t) (match ((str? t) (Str8 append "/" key (%pw-text-string t))) (#t ""))))
    (def state (match ((List ref 4 field) "/Yes") (#t "/Off")))
    (Str8 append
      "<</Type/Annot/Subtype/Widget/Rect[" (%pw-number x1) " " (%pw-number (int- y (int* size 200))) " "
      (%pw-number x2) " " (%pw-number (int+ y (int* size 800))) "]/F " (match ((eq? type (lit hidden)) "2") (#t "4"))
      (ts "T" (List ref 2 field)) "/XType/" (%pw-field-name type)
      (match ((List includes? type (list (lit checkbox) (lit radio)))
               (Str8 append "/FT/Btn/V" state "/AS" state "/Opt[" (%pw-text-string value) "]"
                            (match ((eq? type (lit radio)) "/Ff 49152") (#t ""))))
             ((List includes? type (list (lit submit) (lit button)))
               (Str8 append "/FT/Btn/Ff 65536/MK<</CA" (%pw-text-string value) ">>"
                            (match ((match ((eq? type (lit submit)) (not (null? form))) (#t #f))
                                     (Str8 append "/A<</S/SubmitForm/F" (%pw-text-string (List ref 1 form))
                                                  "/Flags " (match ((eq? (List ref 2 form) (lit get)) "12") (#t "4")) ">>"))
                                   (#t ""))))
             ((eq? type (lit select)) (Str8 append "/FT/Ch/Ff 131072" (ts "V" value)))
             (#t (Str8 append "/FT/Tx" (ts "V" value)
                              (match ((eq? type (lit password)) "/Ff 8192") ((eq? type (lit textarea)) "/Ff 4096") ((eq? type (lit file)) "/Ff 1048576") (#t "")))))
      (match ((null? (List ref 5 field)) "")
             (#t (Str8 append (match ((eq? type (lit select)) "/Opt[") (#t "/XOpt[")) (%str-concat (List map (fn (_ o) (Str8 append "[" (%pw-text-string (first o)) (%pw-text-string (rest o)) "]")) (List ref 5 field))) "]")))
      (match ((null? form) "")
             (#t (Str8 append "/XForm[" (Str8 str (first form)) " " (%pw-text-string (List ref 1 form)) " /" (%pw-field-name (List ref 2 form)) " /" (%pw-field-name (List ref 3 form)) "]")))
      "/DA(/F0 " (Str8 str size) " Tf 0 g)>>")))
; The operators that show CODES, a list of %pw-code's: each run of
; characters WinAnsi lacks as question marks inside a /Span sequence whose
; /ActualText is the characters (ISO 32000-1, 14.9.4).
(def %pw-strings
  (fn (self codes)
    (def lacks? (fn (_ c) (int< c 0)))
    (def lack (List take-while lacks? codes))
    (def has (List take-while (fn (_ c) (not (lacks? c))) codes))
    (match ((null? codes) "")
           ((null? lack) (Str8 append " (" (%pw-literal has) ") Tj" (self (List drop (List length has) codes))))
           (#t (Str8 append " /Span<</ActualText<FEFF" (%str-concat (List map (fn (_ c) (%pw-utf16 (int- 0 c))) lack)) ">>>BDC ("
                            (%pw-literal (List map (fn (_ _) 63) lack)) ") Tj EMC"
                            (self (List drop (List length lack) codes)))))))
; The operators that show a line's chunks from X on the baseline Y at
; SIZE: a font named when it changes, a space between chunks, and each
; picture between text objects, its bottom on the baseline.
(def %pw-show
  (fn (_ chunks x y size)
    (def out ())
    (def open? #f)
    (def at x)
    (def font -1)
    (def codes ())
    (def flush!
      (fn (_)
        (unless (null? codes)
          (set! out (pair (%pw-strings (List reverse codes)) out))
          (set! codes ()))))
    (def link ())
    ; A string ends where the font or the link changes, so a link's text is
    ; a string of its own and a reader can tell it from the text beside it.
    (def piece!
      (fn (_ f cs to wide)
        (unless open?
          (set! out (pair (Str8 append "BT " (%pw-number at) " " (%pw-number y) " Td") out))
          (set! open? #t))
        (unless (same? to link)
          (flush!)
          (set! link to))
        (unless (int= f font)
          (flush!)
          (set! font f)
          (set! out (pair (Str8 append " /F" (Str8 str f) " " (Str8 str size) " Tf") out)))
        (set! codes (List append cs codes))
        (set! at (int+ at (int* wide size)))))
    (def picture!
      (fn (_ p)
        (flush!)
        (when open? (set! out (pair " ET\n" out)) (set! open? #f))
        (set! font -1)
        (match ((int= (first p) -2) (set! out (pair (%pw-raw "HtmlInline" (List ref 4 p) at y) out)))
               ((int= (first p) -3) (set! at (int+ at (int* (List ref 2 p) size))))
               (#t (do (set! out (pair (%pw-span (List ref 4 p) (List ref 5 p) at y (List ref 6 p) (List ref 7 p)) out))
                       (set! at (int+ at (List ref 6 p))))))))
    ((fn (self l prev)
       (unless (null? l)
         (unless (null? prev)
           ((fn (_ f) (piece! f (list 32) (%pw-between prev (first l)) (%pw-wide f 32))) (%pw-max 0 font)))
         (List for-each
           (fn (_ piece) (match ((int< (first piece) 0) (picture! piece)) (#t (piece! (first piece) (List ref 1 piece) (List ref 3 piece) (List ref 2 piece)))))
           (first l))
         (self (rest l) (first l))))
     chunks ())
    (flush!)
    (when open? (set! out (pair " ET\n" out)))
    (%str-concat (List reverse out))))
; The numbers of the pictures LINE, a list of chunks, shows.
(def %pw-line-pictures
  (fn (_ line)
    (List map (fn (_ p) (first (List ref 4 p)))
      (List filter (fn (_ p) (int= (first p) -1)) (List flat-map (fn (_ c) c) line)))))
; Note the pictures LINE shows on the page being set.
(def %pw-shown!
  (fn (_ s line)
    (List for-each (fn (_ n) (unless (List includes? n (obj-ref s 8)) (obj-set! s 8 (pair n (obj-ref s 8))))) (%pw-line-pictures line))))
; Set CHUNKS as lines from the left edge X at SIZE, LEADING apart.
(def %pw-set!
  (fn (_ s chunks x size leading)
    (List for-each
      (fn (_ line)
        (%pw-need! s leading)
        (unless (null? line)
          (%pw-shown! s line)
          (%pw-put! s (%pw-show line x (int- (%pw-y s) (int* size 1000)) size))
          (obj-set! s 4 (List append (List reverse (%pw-annotations line x (int- (%pw-y s) (int* size 1000)) size)) (obj-ref s 4))))
        (obj-set! s 1 (int- (%pw-y s) leading)))
      (%pw-lines chunks (int/ (int- (int- %pw-width %pw-margin) x) size)))))
; The lines of TEXT, each cut to WIDE characters a piece.
(def %pw-code-lines
  (fn (_ text wide)
    (List flat-map
      (fn (_ line)
        (def p (str->ptr line))
        (def n (str-byte-len line))
        ; The byte K characters past the byte I, or the end.
        (def past (fn (self i k) (match ((int< i n) (match ((int= k 0) i) (#t (self (rest (%pw-cp p i n)) (int- k 1))))) (#t n))))
        ((fn (self i acc)
           ((fn (_ to)
              (match ((int< to n) (self to (pair (Str8 sub i (int- to i) line) acc)))
                     (#t (List reverse (pair (Str8 sub i (int- n i) line) acc)))))
            (past i wide)))
         0 ()))
      ((fn (_ ls) (match ((null? ls) ()) ((str=? (List last ls) "") (List init ls)) (#t ls))) (Str8 split "\n" text)))))
; --- tables -----------------------------------------------------------------
; A cell's text is set PAD in from its column's edges and VPAD below and
; above its row's rules, its lines LEADING apart.
(def %pw-pad 4000)
(def %pw-vpad 3000)
(def %pw-leading 13000)
(def %pw-max (fn (_ a b) (match ((int< a b) b) (#t a))))
; The Nth of L, or nil past its end.
(def %pw-nth (fn (self n l) (match ((null? l) ()) ((int= n 0) (first l)) (#t (self (int- n 1) (rest l))))))
; How wide LINE, a list of chunks, is, in thousandths of the size.
(def %pw-line-width
  (fn (_ line)
    ((fn (self l prev w)
       (match ((null? l) w)
              (#t (self (rest l) (first l)
                        (int+ w (int+ (%pw-chunk-width (first l)) (match ((null? prev) 0) (#t (%pw-space prev)))))))))
     line () 0)))
; How wide CHUNKS are set on lines broken only where they break.
(def %pw-natural
  (fn (_ chunks)
    (List fold (fn (_ m line) (%pw-max m (%pw-line-width line))) 0 (%pw-lines chunks 1000000000))))
; The columns' widths from their natural widths NATS within ROOM: each its
; natural width when all fit, else a column narrower than an even share
; keeps its own and the rest share what is left evenly.
(def %pw-columns
  (fn (_ nats room)
    (def total (List fold (fn (_ t w) (int+ t w)) 0 nats))
    (match
      ((int< total (int+ room 1)) nats)
      (#t ((fn (self kept)
             (def left (List fold (fn (_ t w) (int+ t w)) 0 (List map (fn (_ k) (match ((first k) (rest k)) (#t 0))) kept)))
             (def unset (List length (List filter (fn (_ k) (not (first k))) kept)))
             (def share (%pw-max 20000 (int/ (int- room left) (%pw-max unset 1))))
             (def next (List map (fn (_ k) (pair (match ((first k) #t) ((int< share (rest k)) #f) (#t #t)) (rest k))) kept))
             (match ((int= (List length (List filter (fn (_ k) (first k)) next)) (List length (List filter (fn (_ k) (first k)) kept)))
                      (List map (fn (_ k) (match ((first k) (rest k)) (#t share))) kept))
                    (#t (self next))))
           (List map (fn (_ w) (pair #f w)) nats))))))
; A rule LINE points wide from (X1, Y1) to (X2, Y2).
(def %pw-rule
  (fn (_ line x1 y1 x2 y2)
    (Str8 append line " w " (%pw-number x1) " " (%pw-number y1) " m " (%pw-number x2) " " (%pw-number y2) " l S\n")))
; Set the lines LS of a cell from AT, its column ROOM wide and aligned as
; ALIGN says, the first line's baseline at BASE.
(def %pw-cell!
  (fn (self s ls at room align base)
    (unless (null? ls)
      ((fn (_ x)
         (%pw-shown! s (first ls))
         (%pw-put! s (%pw-show (first ls) x base %pw-body))
         (obj-set! s 4 (List append (List reverse (%pw-annotations (first ls) x base %pw-body)) (obj-ref s 4))))
       (int+ at ((fn (_ wide)
                   (match ((eq? align (lit right)) (%pw-max 0 (int- room wide)))
                          ((eq? align (lit center)) (%pw-max 0 (int/ (int- room wide) 2)))
                          (#t 0)))
                 (int* %pw-body (%pw-line-width (first ls))))))
      (self s (rest ls) at room align (int- base %pw-leading)))))
; Set a table's row of cells, each its chunks, in columns WIDTHS wide from
; the left EDGES, each column aligned as ALIGNS says; HEAD? for a header
; row, which has a heavier rule under it.
(def %pw-row!
  (fn (_ s cells widths edges aligns head?)
    (def cols (List length widths))
    (def lines (List map (fn (_ i) (%pw-lines (%pw-nth i cells) (int/ (List ref i widths) %pw-body))) (List range 0 cols)))
    (def n (%pw-max 1 (List fold (fn (_ m ls) (%pw-max m (List length ls))) 0 lines)))
    (def high (int+ (int* 2 %pw-vpad) (int+ (int* %pw-body 1000) (int* (int- n 1) %pw-leading))))
    (%pw-need! s high)
    (def top (%pw-y s))
    (def bottom (int- top high))
    (def left (first edges))
    (def right (List last edges))
    (List for-each
      (fn (_ i)
        (%pw-cell! s (List ref i lines) (int+ (List ref i edges) %pw-pad) (List ref i widths) (%pw-nth i aligns)
                   (int- (int- top %pw-vpad) (int* %pw-body 800))))
      (List range 0 cols))
    (%pw-put! s (Str8 append (%pw-rule "0.5" left top right top)
                             (%pw-rule (match (head? "1.5") (#t "0.5")) left bottom right bottom)
                             (%str-concat (List map (fn (_ e) (%pw-rule "0.5" e top e bottom)) edges))))
    (obj-set! s 1 bottom)))
; Set the table B from the left edge X: its columns as wide as their
; widest cells, or sharing the page's width when they would pass it, a
; cell's text broken to its column and aligned as the column is, a header
; row bold with a heavier rule under it, every cell ruled round.  A row
; that does not fit on the page begins the next.
(def %pw-table!
  (fn (_ s b x)
    (def size %pw-body)
    (def head? (List ref 1 b))
    (def aligns (List ref 2 b))
    (def rows
      ((fn (self l k)
         (match ((null? l) ())
                (#t (pair (List map (fn (_ c) (%pw-chunks c (match ((match (head? (int= k 0)) (#t #f)) 1) (#t 0)) s size)) (first l))
                          (self (rest l) (int+ k 1))))))
       (List ref 3 b) 0))
    (def cols (List fold (fn (_ m row) (%pw-max m (List length row))) 0 rows))
    (def widths
      (%pw-columns
        (List map (fn (_ i) (List fold (fn (_ m row) (%pw-max m (int* size (%pw-natural (%pw-nth i row))))) 0 rows))
                  (List range 0 cols))
        (int- (int- (int- %pw-width %pw-margin) x) (int* cols (int* 2 %pw-pad)))))
    ; The columns' left edges, then the table's right edge.
    (def edges
      ((fn (self ws at) (match ((null? ws) (list at)) (#t (pair at (self (rest ws) (int+ at (int+ (first ws) (int* 2 %pw-pad))))))))
       widths x))
    ((fn (self l k)
       (unless (null? l)
         (%pw-row! s (first l) widths edges aligns (match (head? (int= k 0)) (#t #f)))
         (self (rest l) (int+ k 1))))
     rows 0)))

; --- pictures ---------------------------------------------------------------
; An image is a picture when the writer was given its file's bytes: a JPEG
; as its bytes are, which DCTDecode reads; a PNG's compressed rows as they
; are when FlateDecode with the PNG predictors reads them so; any other
; PNG, and a GIF, decoded, their colours compressed and their alphas a soft
; mask of their own.  A picture is (W H STREAMS), each stream (DICTIONARY
; REGION), the first the image and the second, when there is one, its
; mask.  A pixel is a CSS pixel, 1/96 inch (CSS Values and Units 4,
; section 6.2), 750 thousandths of a point.
(def %pw-px 750)
(def %pw-step (fn (_ p k) (int->ptr (int+ (ptr->int p) k))))
; Whether the region R begins with the bytes BS.
(def %pw-led?
  (fn (_ r bs)
    (match ((int< (List ref 2 r) (List length bs)) #f)
           (#t ((fn (self i l) (match ((null? l) #t) ((int= (Bytes ref r i) (first l)) (self (int+ i 1) (rest l))) (#t #f))) 0 bs)))))
; An image XObject's dictionary, but for its length.
(def %pw-image
  (fn (_ w h space bits more)
    (Str8 append "/Type/XObject/Subtype/Image/Width " (Str8 str w) "/Height " (Str8 str h)
                 "/ColorSpace" space "/BitsPerComponent " (Str8 str bits) more)))
; A JPEG as its bytes: a Huffman-coded frame, baseline, extended or
; progressive, of 8-bit samples, grey or colour.  Any other is nil.
(def %pw-jpeg
  (fn (_ r)
    (import x/codec/jpeg)
    (def fr (Jpeg frame (first r) (List ref 1 r) (List ref 2 r)))
    (def n (List ref 2 fr))
    (match ((not (List includes? (List ref 4 fr) (list 192 193 194))) ())
           ((not (int= (List ref 3 fr) 8)) ())
           ((not (List includes? n (list 1 3))) ())
           (#t (list (first fr) (List ref 1 fr)
                     (list (list (%pw-image (first fr) (List ref 1 fr) (match ((int= n 1) "/DeviceGray") (#t "/DeviceRGB")) 8 "/Filter/DCTDecode")
                                 r)))))))
; Decoded pixels, (W H RGBA): their colours, and their alphas when any is
; not opaque, each compressed.
(def %pw-pixels
  (fn (_ d)
    (import x/codec/deflate)
    (def w (first d))
    (def h (List ref 1 d))
    (def n (int* w h))
    (def rgb (str-make (int* 3 n)))
    (def alpha (str-make n))
    (def opaque?
      ((fn (self i p q a all?)
         (match ((int< i n)
                  (do (ptr-set! q 0 (ptr-ref p 0 1) 1)
                      (ptr-set! q 1 (ptr-ref p 1 1) 1)
                      (ptr-set! q 2 (ptr-ref p 2 1) 1)
                      (ptr-set! a 0 (ptr-ref p 3 1) 1)
                      (self (int+ i 1) (%pw-step p 4) (%pw-step q 3) (%pw-step a 1) (match (all? (int= (%pw-u8 p 3) 255)) (#t #f)))))
                (#t all?)))
       0 (str->ptr (List ref 2 d)) (str->ptr rgb) (str->ptr alpha) #t))
    (def zipped (fn (_ s len) ((fn (_ z) (list (first z) 0 (first (rest z)))) (Deflate zlib s 0 len))))
    (list w h
          (pair (list (%pw-image w h "/DeviceRGB" 8 "/Filter/FlateDecode") (zipped rgb (int* 3 n)))
                (match (opaque? ()) (#t (list (list (%pw-image w h "/DeviceGray" 8 "/Filter/FlateDecode") (zipped alpha n)))))))))
; A PNG's compressed rows as they are: not interlaced, grey or colour of 8
; bits a sample or fewer, or a palette, with no alpha and no tRNS.  Any
; other PNG is decoded.
(def %pw-png
  (fn (_ r)
    (import x/codec/png)
    (def parts (Png parts (first r) (List ref 1 r) (List ref 2 r)))
    (def hd (first parts))
    (def w (first hd))
    (def depth (List ref 2 hd))
    (def ct (List ref 3 hd))
    (def plte (List ref 1 parts))
    (def entries (int/ (match ((null? plte) 0) (#t (List ref 2 plte))) 3))
    (match ((match ((int= (List ref 4 hd) 1) #t) ((not (null? (List ref 2 parts))) #t) ((int< 8 depth) #t) (#t (List includes? ct (list 4 6))))
             (%pw-pixels (Png decode (first r) (List ref 1 r) (List ref 2 r))))
           (#t (list w (List ref 1 hd)
                     (list (list (%pw-image w (List ref 1 hd)
                                   (match ((int= ct 0) "/DeviceGray") ((int= ct 2) "/DeviceRGB")
                                          (#t (Str8 append "[/Indexed/DeviceRGB " (Str8 str (int- entries 1)) "<" (Bytes hex (Bytes sub plte 0 (int* 3 entries))) ">]")))
                                   depth
                                   (Str8 append "/Filter/FlateDecode/DecodeParms<</Predictor 15/Colors " (match ((int= ct 2) "3") (#t "1"))
                                                "/BitsPerComponent " (Str8 str depth) "/Columns " (Str8 str w) ">>"))
                                 (List ref 3 parts))))))))
(def %pw-gif
  (fn (_ r)
    (import x/codec/gif)
    (%pw-pixels (Gif decode (first r) (List ref 1 r) (List ref 2 r)))))
; The picture of an image file's bytes R, or nil when they are no image
; this sets or a malformed one.
(def %pw-picture
  (fn (_ r)
    (guard (e (match ((eq? (Err label e) (lit value)) ()) (#t (error e))))
      (match ((%pw-led? r (list 255 216)) (%pw-jpeg r))
             ((%pw-led? r (list 137 80 78 71 13 10 26 10)) (%pw-png r))
             ((%pw-led? r (list 71 73 70 56)) (%pw-gif r))
             (#t ())))))
; The picture the inline X stands for, as (NUMBER W H STREAMS), or nil:
; one when X is an image whose destination's file was given and is a
; picture, in the state S, and none when S is nil.  A destination's
; picture is made once, numbered from 1 in the order made.
(def %pw-entry
  (fn (_ s x)
    (match ((null? s) ())
           ((str? x) ())
           ((not (eq? (first x) (lit image))) ())
           ((null? (obj-ref s 6)) ())
           (#t ((fn (_ dest)
                  ((fn (_ made)
                     (match ((null? made)
                              ((fn (_ pic)
                                 (def entry (match ((null? pic) ()) (#t (pair (int+ 1 (List length (List filter (fn (_ e) (not (null? (rest e)))) (obj-ref s 7)))) pic))))
                                 (obj-set! s 7 (pair (pair dest entry) (obj-ref s 7)))
                                 entry)
                               ((fn (_ file) (match ((null? file) ()) (#t (%pw-picture (rest file)))))
                                (List find (fn (_ e) (equal? (first e) dest)) (obj-ref s 6)))))
                            (#t (rest made))))
                   (List find (fn (_ e) (equal? (first e) dest)) (obj-ref s 7))))
                (List ref 1 x))))))
; The text of INLINES, their styles left out.
(def %pw-plain
  (fn (self inlines)
    (%str-concat
      (List map
        (fn (_ x)
          (match ((str? x) x)
                 ((List includes? (first x) (list (lit emph) (lit strong))) (self (List ref 1 x)))
                 ((eq? (first x) (lit code)) (List ref 1 x))
                 ((eq? (first x) (lit styled)) (self (List ref 2 x)))
                 ((List includes? (first x) (list (lit link) (lit image))) (self (List ref 3 x)))
                 ((List includes? (first x) (list (lit softbreak) (lit hardbreak))) " ")
                 (#t "")))
        inlines))))
; The operators that paint the picture ENTRY W by H with its lower left
; at (X, Y): a marked-content sequence whose /Alt is the IMAGE's
; alternative text, /Src its destination and /Title its title, each when
; it has one.
(def %pw-span
  (fn (_ entry image x y w h)
    (def text (fn (_ key value) (match ((match ((null? value) #t) (#t (str=? value ""))) "") (#t (Str8 append "/" key (%pw-text-string value))))))
    (Str8 append "/Span<</Alt" (%pw-text-string (%pw-plain (List ref 3 image)))
                 (text "Src" (List ref 1 image)) (text "Title" (List ref 2 image)) ">>BDC q " (%pw-number w) " 0 0 " (%pw-number h) " "
                 (%pw-number x) " " (%pw-number y) " cm /Im" (Str8 str (first entry)) " Do Q EMC\n")))
; The operators that hold the raw HTML TEXT at (X, Y), painting nothing: a
; marked-content sequence with TEXT at KEY, Html for a block's and
; HtmlInline for an inline's, keys of this writer's.
(def %pw-raw
  (fn (_ key text x y)
    (Str8 append "q 1 0 0 1 " (%pw-number x) " " (%pw-number y) " cm /Html<</" key (%pw-text-string text) ">>BDC EMC Q\n")))
; Set the picture ENTRY, the IMAGE, from the left edge X, a CSS pixel a
; pixel, made smaller to fit the width right of X and a page's height, on
; the next page when this one has no room.
(def %pw-picture!
  (fn (_ s entry image x)
    (def room (int- (int- %pw-width %pw-margin) x))
    (def tall (int- %pw-height (int* 2 %pw-margin)))
    (def across (List ref 1 entry))
    (def down (List ref 2 entry))
    (def w1 (match ((int< room (int* across %pw-px)) room) (#t (int* across %pw-px))))
    (def h1 (match ((int< room (int* across %pw-px)) (%pw-side room down across)) (#t (int* down %pw-px))))
    (def w (match ((int< tall h1) (%pw-side tall across down)) (#t w1)))
    (def h (match ((int< tall h1) tall) (#t h1)))
    (%pw-need! s h)
    (%pw-put! s (%pw-span entry image x (int- (%pw-y s) h) w h))
    (unless (List includes? (first entry) (obj-ref s 8)) (obj-set! s 8 (pair (first entry) (obj-ref s 8))))
    (obj-set! s 1 (int- (%pw-y s) h))))
; Set a paragraph's INLINES from the left edge X: as a picture with lines
; of its own when they are one image that is a picture, the spaces and
; line ends beside it aside, else as lines, a picture among them on its
; line.
(def %pw-paragraph!
  (fn (_ s inlines x)
    (def shown
      (List filter
        (fn (_ i) (match ((str? i) (not (str=? (Str8 trim i) ""))) (#t (not (List includes? (first i) (list (lit softbreak) (lit hardbreak)))))))
        inlines))
    (def entry (match ((int= (List length shown) 1) (%pw-entry s (first shown))) (#t ())))
    (match ((null? entry) (%pw-set! s (%pw-chunks inlines 0 s %pw-body) x %pw-body 14000))
           (#t (%pw-picture! s entry (first shown) x)))))

; Set BLOCKS from the left edge X.  TIGHT? leaves less after a paragraph.
(def %pw-blocks!
  (fn (blocks! s blocks x tight?)
    (List for-each
      (fn (_ b)
        ((fn (_ kind)
           (match
             ((eq? kind (lit paragraph))
               (do (%pw-paragraph! s (List ref 1 b) x)
                   (%pw-down! s (match (tight? 2000) (#t 7000)))))
             ((eq? kind (lit heading))
               ((fn (_ size)
                  (%pw-down! s (int* size 500))
                  (%pw-need! s (int* size 3000))
                  (%pw-set! s (%pw-chunks (List ref 2 b) 1 s size) x size (int* size 1250))
                  (%pw-down! s (int* size 300)))
                (List ref (int- (List ref 1 b) 1) %pw-sizes)))
             ((eq? kind (lit code-block))
               (do (List for-each
                     (fn (_ line)
                       (%pw-need! s 11000)
                       (unless (str=? line "") (%pw-put! s (%pw-coded (List ref 1 b) (%pw-show (%pw-verbatim line) x (int- (%pw-y s) 9000) 9))))
                       (obj-set! s 1 (int- (%pw-y s) 11000)))
                     (%pw-code-lines (List ref 2 b) (int/ (int- (int- %pw-width %pw-margin) x) 5400)))
                   (%pw-down! s 7000)))
             ((eq? kind (lit block-quote))
               (do (obj-set! s 5 (pair (pair (int+ x %pw-bar) (%pw-y s)) (obj-ref s 5)))
                   (blocks! s (List ref 1 b) (int+ x %pw-indent) tight?)
                   (%pw-bar! s (first (first (obj-ref s 5))) (rest (first (obj-ref s 5))))
                   (obj-set! s 5 (rest (obj-ref s 5)))))
             ((eq? kind (lit table)) (do (%pw-table! s b x) (%pw-down! s 9000)))
             ((eq? kind (lit list))
               (do ((fn (self items n)
                      (unless (null? items)
                        (%pw-need! s 14000)
                        (%pw-put! s (%pw-show (%pw-chunks (list (match ((List ref 1 b) (Str8 append (Str8 str n) ".")) (#t "\xe2\x80\xa2"))) 0 () %pw-body)
                                              x (int- (%pw-y s) (int* %pw-body 1000)) %pw-body))
                        (blocks! s (first items) (int+ x %pw-indent) (List ref 3 b))
                        (self (rest items) (int+ n 1))))
                    (List ref 4 b) (match ((null? (List ref 2 b)) 1) (#t (List ref 2 b))))
                   (when (List ref 3 b) (%pw-down! s 5000))))
             ((eq? kind (lit thematic-break))
               (do (%pw-need! s 14000)
                   (%pw-put! s (Str8 append "0.5 w " (%pw-number x) " " (%pw-number (int- (%pw-y s) 7000)) " m "
                                            (%pw-number (int- %pw-width %pw-margin)) " " (%pw-number (int- (%pw-y s) 7000)) " l S\n"))
                   (obj-set! s 1 (int- (%pw-y s) 14000))
                   (%pw-down! s 7000)))
             ((eq? kind (lit html-block))
               (do (%pw-need! s 7000)
                   (%pw-put! s (%pw-raw "Html" (List ref 1 b) x (%pw-y s)))
                   (%pw-down! s 7000)))
             (#t ())))
         (first b)))
      blocks)))

; --- the file ---------------------------------------------------------------
; A font's widths from 32 to 255 as an array's inside.
(def %pw-widths
  (fn (_ font)
    (Str8 join " " (List map (fn (_ c) (Str8 str (%pw-wide font c))) (List range 32 256)))))
; TEXT as a text string (ISO 32000-1, 7.9.2.2): a literal string when it
; is all ASCII, else its UTF-16BE led by the byte order mark, in hex.  The
; codes of text past ASCII are PDFDocEncoding's, not WinAnsi's, and UTF-16
; holds every character.
(def %pw-text-string
  (fn (_ text)
    (def p (str->ptr text))
    (def n (str-byte-len text))
    (def cps ((fn (self i acc) (match ((int< i n) ((fn (_ at) (self (rest at) (pair (first at) acc))) (%pw-cp p i n))) (#t (List reverse acc)))) 0 ()))
    (match ((List all? (fn (_ c) (int< c 128)) cps) (Str8 append "(" (%pw-literal cps) ")"))
           (#t (Str8 append "<FEFF" (%str-concat (List map %pw-utf16 cps)) ">")))))
; The code point C as UTF-16BE in hex: one unit, or past U+FFFF a pair of
; surrogates.
(def %pw-utf16
  (fn (_ c)
    (def hex4 (fn (_ v) (%str-concat (List map (fn (_ d) (str-byte-sub "0123456789ABCDEF" (int% (int/ v d) 16) 1)) (list 4096 256 16 1)))))
    (match ((int< c 65536) (hex4 c))
           (#t ((fn (_ v) (Str8 append (hex4 (int+ 55296 (int/ v 1024))) (hex4 (int+ 56320 (int% v 1024))))) (int- c 65536))))))
; A stream's body, (HEAD REGION TAIL): its dictionary DICT with the length
; of the bytes R, then R.
(def %pw-stream
  (fn (_ dict r)
    (list (Str8 append "<<" dict "/Length " (Str8 str (List ref 2 r)) ">>\nstream\n") r "\nendstream")))
; The bodies of PAGES, each (CONTENT ANNOTATIONS PICTURES WIDGETS): a page, the
; object 14 + 2K for the page K from 0, and its content after it.  A page's
; resources name the pictures it shows, NUMBERS each picture's object, and
; its annotations its fields' widgets, WS each page's widgets' objects.
(def %pw-page-bodies
  (fn (_ pages numbers ws)
    (def xobjects
      (fn (_ shown)
        (match ((null? shown) "")
               (#t (Str8 append "/XObject<<"
                                (%str-concat (List map (fn (_ i) (Str8 append "/Im" (Str8 str i) " " (Str8 str (List ref (int- i 1) numbers)) " 0 R")) shown))
                                ">>")))))
    ((fn (self l k ws)
       (match ((null? l) ())
              (#t (pair (Str8 append "<</Type/Page/Parent 2 0 R/MediaBox[0 0 612 792]"
                                     ((fn (_ annots) (match ((str=? annots "") "") (#t (Str8 append "/Annots[" annots "]"))))
                                      (Str8 append (List ref 1 (first l))
                                                   (%str-concat (List map (fn (_ n) (Str8 append " " (Str8 str n) " 0 R")) (first ws)))))
                                     "/Contents " (Str8 str (int+ 15 (int* 2 k)))
                                     " 0 R/Resources<</Font<</F0 3 0 R/F1 5 0 R/F2 7 0 R/F3 9 0 R/F4 11 0 R>>"
                                     (xobjects (List ref 2 (first l)))
                                     ">>>>")
                        (pair (Str8 append "<</Length " (Str8 str (Str8 length (first (first l)))) ">>\nstream\n" (first (first l)) "endstream")
                              (self (rest l) (int+ k 1) (rest ws)))))))
     pages 0 ws)))
; The bodies of PICTURES, NUMBERS each one's first object: its image, and
; its mask, the object after it, when it has one.
(def %pw-picture-bodies
  (fn (_ pictures numbers)
    ((fn (self ps ns)
       (match ((null? ps) ())
              (#t ((fn (_ streams)
                     (List append
                       (pair (%pw-stream (match ((null? (rest streams)) (first (first streams)))
                                               (#t (Str8 append (first (first streams)) "/SMask " (Str8 str (int+ (first ns) 1)) " 0 R")))
                                        (List ref 1 (first streams)))
                             (List map (fn (_ m) (%pw-stream (first m) (List ref 1 m))) (rest streams)))
                       (self (rest ps) (rest ns))))
                   (List ref 2 (first ps))))))
     pictures numbers)))
; Each of PAGES' widgets' objects, numbered from N in order.
(def %pw-widget-numbers
  (fn (self pages n)
    (match ((null? pages) ())
           (#t ((fn (_ k) (pair (List map (fn (_ i) (int+ n i)) (List range 0 k)) (self (rest pages) (int+ n k))))
                (List length (List ref 3 (first pages))))))))
; The catalogue, its /AcroForm naming the widgets' objects NUMBERS when
; there are any, the viewer to draw their fields in Helvetica.
(def %pw-catalogue
  (fn (_ numbers)
    (match ((null? numbers) "<</Type/Catalog/Pages 2 0 R>>")
           (#t (Str8 append "<</Type/Catalog/Pages 2 0 R/AcroForm<</Fields["
                            (Str8 join " " (List map (fn (_ n) (Str8 append (Str8 str n) " 0 R")) numbers))
                            "]/NeedAppearances true/DA(/F0 11 Tf 0 g)/DR<</Font<</F0 3 0 R>>>>>>>>")))))
; The file of PAGES, each (CONTENT ANNOTATIONS PICTURES WIDGETS), in order, with
; TITLE or nil and PICTURES, each (W H STREAMS), in the order numbered.
(def %pw-file
  (fn (_ pages title pictures)
    (def count (List length pages))
    ; The objects, numbered from 1: the catalogue, the page tree, five fonts
    ; and their descriptors, the information, a page and its content for
    ; each page, then each picture's streams, its mask after it, then each
    ; field's widget.  A body is its text, or a stream's (HEAD REGION TAIL).
    (def numbers
      ((fn (self l n) (match ((null? l) ()) (#t (pair n (self (rest l) (int+ n (List length (List ref 2 (first l)))))))))
       pictures (int+ 14 (int* 2 count))))
    (def widgets (List flat-map (fn (_ p) (List ref 3 p)) pages))
    (def ws (%pw-widget-numbers pages (List fold (fn (_ n p) (int+ n (List length (List ref 2 p)))) (int+ 14 (int* 2 count)) pictures)))
    (def bodies
      (List append
        (list (%pw-catalogue (List flat-map (fn (_ l) l) ws))
              (Str8 append "<</Type/Pages/Count " (Str8 str count) "/Kids["
                           (Str8 join " " (List map (fn (_ k) (Str8 append (Str8 str (int+ 14 (int* 2 k))) " 0 R")) (List range 0 count)))
                           "]>>"))
        (List flat-map
          (fn (_ f)
            ((fn (_ font)
               (list (Str8 append "<</Type/Font/Subtype/Type1/BaseFont/" (first font) "/Encoding/WinAnsiEncoding/FirstChar 32/LastChar 255/Widths["
                                  (%pw-widths f) "]/FontDescriptor " (Str8 str (int+ 4 (int* 2 f))) " 0 R>>")
                     (Str8 append "<</Type/FontDescriptor/FontName/" (first font) "/Flags " (List ref 1 font) ">>")))
             (List ref f %pw-fonts)))
          (List range 0 5))
        (list (match ((null? title) "<<>>") (#t (Str8 append "<</Title" (%pw-text-string title) ">>"))))
        (%pw-page-bodies pages numbers ws)
        (%pw-picture-bodies pictures numbers)
        widgets))
    (def w (Bytes writer))
    (Bytes put w "%PDF-1.4\n")
    ; Each object where it starts in the file, in order.
    (def starts
      ((fn (self l k acc)
         (match ((null? l) (List reverse acc))
                (#t ((fn (_ at)
                       (Bytes put w (Str8 append (Str8 str k) " 0 obj\n"))
                       (match ((str? (first l)) (Bytes put w (first l)))
                              (#t (List for-each (fn (_ part) (Bytes put w part)) (first l))))
                       (Bytes put w "\nendobj\n")
                       (self (rest l) (int+ k 1) (pair at acc)))
                     (Bytes size w)))))
       bodies 1 ()))
    (def xref (Bytes size w))
    (def objects (int+ 1 (List length starts)))
    (Bytes put w (Str8 append "xref\n0 " (Str8 str objects) "\n0000000000 65535 f \n"))
    (List for-each (fn (_ at) (Bytes put w (Str8 append (Str8 pad-left 10 #\0 (Str8 str at)) " 00000 n \n"))) starts)
    (Bytes put w (Str8 append "trailer\n<</Size " (Str8 str objects) "/Root 1 0 R/Info 13 0 R>>\nstartxref\n" (Str8 str xref) "\n%%EOF\n"))
    (Bytes written w)))

(def-class PdfWrite ()
  (doc "A document as a PDF file: (PdfWrite bytes blocks) sets the document tree (x/codec/document) on US Letter pages in Helvetica and Courier, standard fonts a file need not carry, and answers the file's bytes."
    (example "(List ref 2 (PdfWrite bytes ()))" "6738")
    (see bytes))
  (static
    (method bytes (self (param blocks LIST "A document's blocks")
                        . (param more ANY "Optionally the document's title for the file's /Info, or nil; then the image files, each (DEST . FILE): the bytes of the file an image's destination DEST names, a region (BUF START LEN)"))
      (doc "The bytes of a PDF that sets the blocks: headings bold at a size for each level, paragraphs broken at spaces and set ragged right, emph oblique and strong bold, code and code blocks in Courier, list items indented, quotes indented with a grey bar down their side, a rule for a thematic break, a table as a grid of ruled cells (columns as wide as their widest cell or sharing the page, a cell aligned as its column, a header row bold), a new page when one is full. Text is WinAnsiEncoding, a character outside it shown as a question mark whose /ActualText is the character. A link is its text under a link annotation that goes to its destination, its title the /Contents. A code block with an info string has each line in a /Code marked-content sequence holding it as /Info. An image whose file is given and is a JPEG, PNG or GIF is a picture, a CSS pixel a pixel: on lines of its own when it is a paragraph alone, made smaller to fit the width and a page, else on its line, its bottom on the baseline, made smaller to the text's size; its alternative text its /Alt, its destination its /Src and its title its /Title; any other image is its alternative text. A form's field is a form field on its line, drawn by the viewer: a check box or radio button a button field, a submit or other button a push button (a submit button submitting to its form's action), a select a combo box, any other a text field, its type and form kept in /XType and /XForm. Raw HTML paints nothing and is held where it stands, its text the /Html (a block's) or /HtmlInline (an inline's) of a marked-content sequence."
        (returns LIST "(BUF START LENGTH): the file")
        (example "(do (import x/codec/pdf-text) (def r (PdfWrite bytes (list (list 'heading 1 (list \"Hi\")) (list 'paragraph (list \"a \" (list 'strong (list \"b\")) \" c\"))) \"T\")) (list (PdfText title (first r) (List ref 2 r)) (PdfText parse (first r) (List ref 2 r))))" "(\"T\" (('heading 1 (\"Hi\")) ('paragraph (\"a \" ('strong (\"b\")) \" c\"))))"))
      (def s (%pw-state (match ((null? more) ()) ((null? (rest more)) ()) (#t (first (rest more))))))
      (%pw-blocks! s blocks %pw-margin #f)
      (%pw-page! s)
      (%pw-file (List reverse (obj-ref s 3))
                (match ((null? more) ()) (#t (first more)))
                (List reverse (List map (fn (_ made) (List drop 1 (rest made))) (List filter (fn (_ made) (not (null? (rest made)))) (obj-ref s 7))))))))

(doc (provide x/codec/pdf-write PdfWrite)
  (example "(do (import x/codec/pdf) (def r (PdfWrite bytes (list (list 'paragraph (list \"one\"))))) (List length (Pdf pages (Pdf open (first r) (List ref 2 r)))))" "1")
  (note "With no pictures the file is text but for the bytes of characters past ASCII, and holds no NUL, so its buffer is also a string. A picture's bytes may hold NULs: read the file by its length.")
  (see PdfText)
  "A document tree written as a PDF file in the standard fonts, homed on the PdfWrite class.")
