# PdfText: a PDF's text as a document
# @weight 2

(PdfText runs) answers the runs a page's content stream shows, (PdfText
parse) the headings and paragraphs they spell.  The files are built by the
cases; a font with no /Widths gives every glyph half its size, so a run's
extent can be counted.

## runs

### a run a string: where it starts, its size, its extent, its text; TJ's numbers move the next run; a matrix scales

```x
(do (import x/codec/pdf) (import x/codec/pdf-text)
  (def %pts-pad (fn (_ n) (Str8 pad-left 10 #\0 (Str8 str n))))
  (def %pts-file
    (fn (_ bodies extra)
      ((fn (self l n text rows)
         (match ((null? l)
                  (Str8 append text "xref\n0 " (Str8 str n) "\n0000000000 65535 f \n" rows
                               "trailer\n<</Size " (Str8 str n) " " extra ">>\nstartxref\n"
                               (Str8 str (Str8 length text)) "\n%%EOF\n"))
                (#t (self (rest l) (+ n 1)
                          (Str8 append text (Str8 str n) " 0 obj\n" (first l) "\nendobj\n")
                          (Str8 append rows (%pts-pad (Str8 length text)) " 00000 n \n")))))
       bodies 1 "%PDF-1.4\n" "")))
  (def %pts-stream (fn (_ entries data) (Str8 append "<<" entries "/Length " (Str8 str (Str8 length data)) ">>\nstream\n" data "\nendstream")))
  ; A one-page file: CONTENT its page's content, FONTS the font dictionary's entries, MORE objects from 5 on.
  (def %pts-page
    (fn (_ content fonts more)
      (%pts-file
        (List append
          (list "<</Type/Catalog/Pages 2 0 R>>"
                "<</Type/Pages/Kids[3 0 R]/Count 1>>"
                (Str8 append "<</Type/Page/Parent 2 0 R/MediaBox[0 0 612 792]/Contents 4 0 R/Resources<</Font<<" fonts ">>>>>>")
                (%pts-stream "" content))
          more)
        "/Root 1 0 R/Info<</Title(A  title )>>")))
  (def %pts-plain "/F1<</Type/Font/Subtype/Type1/BaseFont/Helvetica/Encoding/WinAnsiEncoding>>/F2<</Type/Font/Subtype/Type1/BaseFont/Helvetica-Bold/Encoding/WinAnsiEncoding>>")
  (def %pts-runs (fn (_ text) ((fn (_ f) (PdfText runs f (first (Pdf pages f)))) (Pdf open text (Str8 length text)))))
  (%pts-runs (%pts-page "BT /F1 10 Tf 72 700 Td (Hello) Tj [(ab) -500 (c)] TJ 0 -12 Td (x) Tj ET q 2 0 0 2 10 20 cm BT /F2 6 Tf 1 0 0 1 5 5 Tm (yz) Tj ET Q" %pts-plain ())))
```
---
    ((72000 700000 10000 25000 "Hello" 0) (97000 700000 10000 10000 "ab" 0) (112000 700000 10000 5000 "c" 0) (72000 688000 10000 5000 "x" 0) (20000 30000 12000 12000 "yz" 1))

### the spacing parameters: character and word spacing, horizontal scaling, rise; ' and " start a line

```x
(do (import x/codec/pdf) (import x/codec/pdf-text)
  (%pts-runs (%pts-page "BT /F1 10 Tf 12 TL 100 500 Td 1 Tc (ab) Tj (c) Tj 0 Tc 2 Tw (a b) Tj (c) Tj 0 Tw 50 Tz (ab) Tj (c) Tj 100 Tz 3 Ts (r) Tj 0 Ts (n) ' 1 2 (m) \" T* (z) Tj ET" %pts-plain ())))
```
---
    ((100000 500000 10000 12000 "ab" 0) (112000 500000 10000 6000 "c" 0) (118000 500000 10000 17000 "a b" 0) (135000 500000 10000 5000 "c" 0) (140000 500000 10000 5000 "ab" 0) (145000 500000 10000 2500 "c" 0) (147500 503000 10000 5000 "r" 0) (100000 488000 10000 5000 "n" 0) (100000 476000 10000 7000 "m" 0) (100000 464000 10000 7000 "z" 0))

### text in marked content with an /ActualText is that text, one run as wide as what it replaces, the outermost of several; an empty one or a soft hyphen leaves the characters shown

```x
(do (import x/codec/pdf) (import x/codec/pdf-text)
  (%pts-runs (%pts-page "BT /F1 10 Tf 72 700 Td /Span<</ActualText(fish)>>BDC [(ab) -500 (c)] TJ EMC (d) Tj /Span<</ActualText<FEFF00AD>>>BDC (-) Tj EMC /Span<</ActualText()>>BDC (e) Tj EMC /Span<</ActualText(X)>>BDC /Span<</ActualText(Y)>>BDC (f) Tj EMC (g) Tj EMC (h) Tj ET" %pts-plain ())))
```
---
    ((72000 700000 10000 20000 "fish" 0) (92000 700000 10000 5000 "d" 0) (97000 700000 10000 5000 "-" 0) (102000 700000 10000 5000 "e" 0) (107000 700000 10000 10000 "X" 0) (117000 700000 10000 5000 "h" 0))

## characters

### /Differences names glyphs; a WinAnsi byte past ASCII; a ligature is its letters

```x
(do (import x/codec/pdf) (import x/codec/pdf-text)
  (List map (fn (_ r) (List ref 4 r))
    (%pts-runs (%pts-page "BT /F1 10 Tf 72 700 Td (a\\001\\002\\003b \\226 \\351) Tj ET"
                          "/F1<</Type/Font/Subtype/Type1/BaseFont/Times-Roman/Encoding<</BaseEncoding/WinAnsiEncoding/Differences[1/fi/eacute 3/Euro]>>>>" ()))))
```
---
    ("afié€b – é")

### a /ToUnicode map: bfchar, a bfrange from a start and from an array, two-byte codes, UTF-16 with a surrogate pair

```x
(do (import x/codec/pdf) (import x/codec/pdf-text)
  (List map (fn (_ r) (List ref 4 r))
    (%pts-runs
      (%pts-page "BT /F1 10 Tf 72 700 Td <000100020003000400050006> Tj <0007> Tj ET"
                 "/F1<</Type/Font/Subtype/Type0/BaseFont/Any/Encoding/Identity-H/DescendantFonts[<</Type/Font/Subtype/CIDFontType2/DW 600>>]/ToUnicode 5 0 R>>"
                 (list (%pts-stream "" "1 begincodespacerange <0000> <FFFF> endcodespacerange\n2 beginbfchar <0001> <0048> <0002> <00E9> endbfchar\n2 beginbfrange <0003> <0004> <0061> <0005> <0006> [<0058> <00660069>] endbfrange\n1 beginbfchar <0007> <D83DDE00> endbfchar"))))))
```
---
    ("HéabXfi" "😀")

## blocks

### a larger line is a heading; lines at the leading are one paragraph, a hyphenated word joined; a wider gap starts the next; a bold font is strong

```x
(do (import x/codec/pdf) (import x/codec/pdf-text)
  (def %pts-doc
    (%pts-page "BT /F1 20 Tf 72 700 Td (Title) Tj ET BT /F1 10 Tf 72 670 Td (First line of the para-) Tj 0 -12 Td (graph goes on here and) Tj 0 -12 Td [(ends) -500 (now.)] TJ 0 -30 Td (A ) Tj /F2 10 Tf (bold) Tj /F1 10 Tf ( word.) Tj ET"
               %pts-plain ()))
  (PdfText parse %pts-doc (Str8 length %pts-doc)))
```
---
    (('heading 1 ("Title")) ('paragraph ("First line of the paragraph goes on here and" ('softbreak) "ends now.")) ('paragraph ("A " ('strong ("bold")) " word.")))

### a line whose first word would have fitted on the one before starts a paragraph; so does an indented line after two; two heading sizes are two levels

```x
(do (import x/codec/pdf) (import x/codec/pdf-text)
  (def %pts-two
    (%pts-page "BT /F1 24 Tf 72 740 Td (Big) Tj /F1 16 Tf 0 -30 Td (Small) Tj /F1 10 Tf 0 -30 Td (A full line of text that reaches the edge) Tj 0 -12 Td (short.) Tj 0 -12 Td (Next paragraph, also reaching the margin.) Tj 0 -12 Td (It continues to the right hand margin too) Tj 20 -12 Td (Indented start of a third, long line) Tj ET"
               %pts-plain ()))
  (PdfText parse %pts-two (Str8 length %pts-two)))
```
---
    (('heading 1 ("Big")) ('heading 2 ("Small")) ('paragraph ("A full line of text that reaches the edge" ('softbreak) "short.")) ('paragraph ("Next paragraph, also reaching the margin." ('softbreak) "It continues to the right hand margin too")) ('paragraph ("Indented start of a third, long line")))

### where paragraphs are set apart, a line whose next line's first word would have fitted ends with a hard break

```x
(do (import x/codec/pdf) (import x/codec/pdf-text)
  (def %pth-doc
    (%pts-page "BT /F1 10 Tf 72 700 Td (A full line of text that reaches the edge) Tj 0 -12 Td (short.) Tj 0 -12 Td (After a hard break, a line to the margin) Tj 0 -30 Td (A second paragraph.) Tj ET"
               %pts-plain ()))
  (PdfText parse %pth-doc (Str8 length %pth-doc)))
```
---
    (('paragraph ("A full line of text that reaches the edge" ('softbreak) "short." ('hardbreak) "After a hard break, a line to the margin")) ('paragraph ("A second paragraph.")))

### a hard break written is read back: in a paragraph, inside a link, in a list item

```x
(do (import x/codec/pdf-write) (import x/codec/pdf-text)
  (def %pth-blocks
    (list (list (lit paragraph) (list "One line," (list (lit hardbreak)) "the next."))
          (list (lit paragraph) (list "A " (list (lit link) "https://x.test/" () (list "link" (list (lit hardbreak)) "over a break")) " ends."))
          (list (lit list) #f () #t (list (list (list (lit paragraph) (list "an item," (list (lit hardbreak)) "its second line")))
                                         (list (list (lit paragraph) (list "the next item")))))))
  ((fn (_ r) ((fn (_ got) (match ((equal? got %pth-blocks) #t) (#t got))) (PdfText parse (first r) (List ref 2 r))))
   (PdfWrite bytes %pth-blocks)))
```
---
    #t

## lists

### items led by a bullet or by numbers are a list: the marker taken off, the first number kept, tight when a line apart

```x
(do (import x/codec/pdf-write) (import x/codec/pdf-text)
  (def %ptl-back (fn (_ blocks) ((fn (_ r) (PdfText parse (first r) (List ref 2 r))) (PdfWrite bytes blocks))))
  (def %ptl-item (fn (_ . inlines) (list (list (lit paragraph) inlines))))
  (def %ptl-doc
    (list (list (lit paragraph) (list "Before."))
          (list (lit list) #f () #t (list (%ptl-item "one") (%ptl-item "two " (list (lit strong) (list "bold")))))
          (list (lit list) #t 3 #t (list (%ptl-item "three") (%ptl-item "four")))
          (list (lit list) #f () #f (list (%ptl-item "loose") (%ptl-item "apart")))
          (list (lit paragraph) (list "After."))))
  (list (equal? (%ptl-back %ptl-doc) %ptl-doc) (%ptl-back %ptl-doc)))
```
---
    (#t (('paragraph ("Before.")) ('list #f () #t ((('paragraph ("one"))) (('paragraph ("two " ('strong ("bold"))))))) ('list #t 3 #t ((('paragraph ("three"))) (('paragraph ("four"))))) ('list #f () #f ((('paragraph ("loose"))) (('paragraph ("apart"))))) ('paragraph ("After."))))

### an item of several lines is one item, and a list of them stays apart item by item

```x
(do (import x/codec/pdf-write) (import x/codec/pdf-text)
  (def %ptl-long "word word word word word word word word word word word word word word word word word word word word word word word word")
  (List map
    (fn (_ b) (match ((eq? (first b) (lit list)) (list (List ref 1 b) (List ref 2 b) (List ref 3 b) (List length (List ref 4 b)))) (#t (first b))))
    (%ptl-back (list (list (lit list) #f () #t (list (%ptl-item %ptl-long) (%ptl-item %ptl-long) (%ptl-item "short")))
                     (list (lit list) #t 1 #t (list (%ptl-item %ptl-long) (%ptl-item %ptl-long)))))))
```
---
    ((#f () #t 3) (#t 1 #t 2))

### prose is not a list: a hyphen or a number that a wrapped line begins with, a year, a decimal, a marker with no space, a numbered heading

```x
(do (import x/codec/pdf-write) (import x/codec/pdf-text)
  (List map first
    (%ptl-back (list (list (lit paragraph) (list "word word word word word word word word word word word word word word word word word word word word wor - and on it goes, then 12. more words follow here"))
                     (list (lit paragraph) (list "1999. A year begins this."))
                     (list (lit paragraph) (list "1.5 times as many."))
                     (list (lit paragraph) (list "-dashed and *starred."))
                     (list (lit heading) 2 (list "1. Introduction"))
                     (list (lit paragraph) (list "- one hyphen item"))))))
```
---
    ('paragraph 'paragraph 'paragraph 'paragraph 'heading 'list)

### a list inside an item is read inside it: the item's blocks are the ones right of its marker

```x
(do (import x/codec/pdf-write) (import x/codec/pdf-text)
  (%ptl-back (list (list (lit list) #f () #t
                     (list (list (list (lit paragraph) (list "outer")) (list (lit list) #f () #t (list (%ptl-item "inner"))))
                           (%ptl-item "next"))))))
```
---
    (('list #f () #t ((('paragraph ("outer")) ('list #f () #t ((('paragraph ("inner")))))) (('paragraph ("next"))))))

## quotes, code and nesting

### written and read back: a list in an item, a quote beside its bar, code with its indents and blank lines, and each inside the others

```x
(do (import x/codec/pdf-write) (import x/codec/pdf-text)
  (def %ptq-back (fn (_ blocks) ((fn (_ r) (PdfText parse (first r) (List ref 2 r))) (PdfWrite bytes blocks))))
  (def %ptq-p (fn (_ t) (list (lit paragraph) (list t))))
  (def %ptq-docs
    (list
      (list (%ptq-p "Before.")
            (list (lit list) #f () #t (list (list (%ptq-p "one")) (list (%ptq-p "two") (list (lit list) #f () #t (list (list (%ptq-p "nested"))))) (list (%ptq-p "three"))))
            (list (lit block-quote) (list (%ptq-p "A quote right after a list.") (%ptq-p "Its second paragraph.")))
            (list (lit code-block) "" "(def f\n  (fn (_ x)\n    x))\n\n(f 1)\n")
            (%ptq-p "After."))
      (list (list (lit list) #f () #f (list (list (%ptq-p "item") (list (lit block-quote) (list (%ptq-p "quoted in an item")))) (list (%ptq-p "next")))))
      (list (list (lit block-quote) (list (%ptq-p "a list in a quote:") (list (lit list) #t 1 #t (list (list (%ptq-p "first")) (list (%ptq-p "second")))))))
      (list (list (lit block-quote) (list (list (lit list) #f () #t (list (list (%ptq-p "a quote that is a list")))))))
      (list (list (lit block-quote) (list (%ptq-p "outer") (list (lit block-quote) (list (%ptq-p "inner"))) (%ptq-p "outer again"))))
      (list (list (lit block-quote) (list (list (lit code-block) "" "x = 1\n") (list (lit thematic-break)))))
      (list (list (lit list) #f () #f (list (list (%ptq-p "code:") (list (lit code-block) "" "a\n  b\n")) (list (%ptq-p "after")))))
      (list (list (lit block-quote) (list (list (lit table) #t (list () ()) (list (list (list "h") (list "k")) (list (list "1") (list "2")))))))
      (list (list (lit list) #f () #f (list (list (%ptq-p "loose")) (list (%ptq-p "with") (list (lit list) #f () #t (list (list (%ptq-p "tight one")) (list (%ptq-p "tight two")))))))
            (%ptq-p "Done."))))
  (List map (fn (_ d) ((fn (_ got) (match ((equal? got d) #t) (#t got))) (%ptq-back d))) %ptq-docs))
```
---
    (#t #t #t #t #t #t #t #t #t)

### a quote a page breaks is one quote

```x
(do (import x/codec/pdf-write) (import x/codec/pdf-text)
  (def %ptq-long (list (list (lit block-quote) (List map (fn (_ k) (list (lit paragraph) (list (Str8 append "Paragraph " (Str8 str k) ".")))) (List range 0 40)))))
  ((fn (_ got) (list (equal? got %ptq-long) (List length got) (List length (List ref 1 (first got))))) (%ptq-back %ptq-long)))
```
---
    (#t 1 40)

### code is lines all in a fixed-width font, each indented by where it starts and a blank line for each line's step it lies apart; text beside a plumb rule is a quote

```x
(do (import x/codec/pdf) (import x/codec/pdf-text)
  (def %ptq-fonts "/F1<</Type/Font/Subtype/Type1/BaseFont/Helvetica/Encoding/WinAnsiEncoding>>/F3<</Type/Font/Subtype/Type1/BaseFont/Courier/Encoding/WinAnsiEncoding>>")
  (def %ptq-code (%pts-page "BT /F3 10 Tf 72 700 Td (a) Tj 12 -12 Td (b) Tj -12 -24 Td (c) Tj ET" %ptq-fonts ()))
  (def %ptq-bar (%pts-page "1 w 74 720 m 74 680 l S BT /F1 10 Tf 90 700 Td (quoted) Tj ET BT /F1 10 Tf 72 650 Td (plain) Tj ET" %ptq-fonts ()))
  (list (PdfText parse %ptq-code (Str8 length %ptq-code)) (PdfText parse %ptq-bar (Str8 length %ptq-bar))))
```
---
    ((('code-block "" "a\n  b\n\nc\n")) (('block-quote (('paragraph ("quoted")))) ('paragraph ("plain"))))

### a code block's info string is the /Info of the /Code marked content its lines are in, written and read back; lines of two info strings are two blocks

```x
(do (import x/codec/pdf-write) (import x/codec/pdf-text)
  (def %pti-doc
    (list (list (lit paragraph) (list "Code in a language, a blank line inside it:"))
          (list (lit code-block) "x" "(def x 1)\n(def y 2)\n\n(x)\n")
          (list (lit paragraph) (list "Code in none:"))
          (list (lit code-block) "" "plain\n")
          (list (lit paragraph) (list "Code in a quote:"))
          (list (lit block-quote) (list (list (lit code-block) "sh {.cmd}" "echo hi\n")))
          (list (lit paragraph) (list "Done."))))
  (def %pti-page
    (%pts-page "/Code<</Info(a)>>BDC BT /F3 10 Tf 72 700 Td (x) Tj ET EMC /Code<</Info(a)>>BDC BT /F3 10 Tf 72 688 Td (y) Tj ET EMC /Code<</Info(b)>>BDC BT /F3 10 Tf 72 676 Td (z) Tj ET EMC BT /F3 10 Tf 72 664 Td (w) Tj ET"
               "/F3<</Type/Font/Subtype/Type1/BaseFont/Courier/Encoding/WinAnsiEncoding>>" ()))
  (list ((fn (_ got) (match ((equal? got %pti-doc) #t) (#t got))) (%ptq-back %pti-doc))
        (PdfText parse %pti-page (Str8 length %pti-page))))
```
---
    (#t (('code-block "a" "x\ny\n") ('code-block "b" "z\n") ('code-block "" "w\n")))

## links

### a link written is read back: its destination, its text, the styles in it, the spaces beside it outside

```x
(do (import x/codec/pdf-write) (import x/codec/pdf-text)
  (def %ptk-back (fn (_ blocks) ((fn (_ r) (PdfText parse (first r) (List ref 2 r))) (PdfWrite bytes blocks))))
  (def %ptk-doc
    (list (list (lit paragraph)
            (list "See " (list (lit link) "https://example.com/a?b=1" () (list "the site")) " and "
                  (list (lit link) "/u (v)\\w" () (list "a " (list (lit strong) (list "bold")) " one")) "."))
          (list (lit paragraph) (list (list (lit link) "one" () (list "first")) " " (list (lit link) "two" () (list "second"))))
          (list (lit list) #f () #t (list (list (list (lit paragraph) (list "item " (list (lit link) "three" () (list "third")))))))))
  (list (equal? (%ptk-back %ptk-doc) %ptk-doc) (%ptk-back %ptk-doc)))
```
---
    (#t (('paragraph ("See " ('link "https://example.com/a?b=1" () ("the site")) " and " ('link "/u (v)\\w" () ("a " ('strong ("bold")) " one")) ".")) ('paragraph (('link "one" () ("first")) " " ('link "two" () ("second")))) ('list #f () #t ((('paragraph ("item " ('link "three" () ("third")))))))))

### a link over a line's end is one link; the links of a second page are their own

```x
(do (import x/codec/pdf-write) (import x/codec/pdf-text)
  (def %ptk-words "word word word word word word word word word word word word word word word word word")
  (def %ptk-para (fn (_ dest) (list (lit paragraph) (list "Then " (list (lit link) dest () (list %ptk-words " " %ptk-words)) " end."))))
  (def %ptk-links
    (fn (self inlines)
      (List flat-map
        (fn (_ x) (match ((str? x) ()) ((eq? (first x) (lit link)) (list (list (List ref 1 x) (List length (List ref 3 x))))) (#t ())))
        inlines)))
  (List map (fn (_ b) (%ptk-links (List ref 1 b)))
    (%ptk-back (List append (list (%ptk-para "first"))
                            (List map (fn (_ k) (list (lit paragraph) (list "filler"))) (List range 0 40))
                            (list (%ptk-para "second"))))))
```
---
    ((("first" 5)) () () () () () () () () () () () () () () () () () () () () () () () () () () () () () () () () () () () () () () () () (("second" 5)))

### a link's title is its annotation's /Contents and is read back, over a line's end too; a link with no title has no /Contents

```x
(do (import x/codec/pdf-write) (import x/codec/pdf-text) (import x/codec/pdf)
  (def %ptt-words "word word word word word word word word word word word word word word word word word")
  (def %ptt-doc
    (list (list (lit paragraph) (list "A " (list (lit link) "https://x.test/" "The site" (list "titled")) " and " (list (lit link) "/u" () (list "plain")) "."))
          (list (lit paragraph) (list "Then " (list (lit link) "/long" "Caf\xc3\xa9 \xe2\x80\x93 long" (list %ptt-words " " %ptt-words)) " end."))))
  (def %ptt-r (PdfWrite bytes %ptt-doc))
  (def %ptt-f (Pdf open (first %ptt-r) (List ref 2 %ptt-r)))
  (def %ptt-links
    (fn (_ blocks)
      (List flat-map (fn (_ b) (List map (fn (_ x) (list (List ref 1 x) (List ref 2 x))) (List filter (fn (_ x) (match ((str? x) #f) (#t (eq? (first x) (lit link))))) (List ref 1 b))))
                     blocks)))
  (list (%ptt-links (PdfText parse (first %ptt-r) (List ref 2 %ptt-r)))
        (List map (fn (_ a) ((fn (_ c) (match ((null? c) ()) (#t (Str8 sub 0 (List ref 2 c) (List ref 1 c))))) (Pdf lookup %ptt-f a "Contents")))
                  (List take 2 (rest (Pdf lookup %ptt-f (first (Pdf pages %ptt-f)) "Annots"))))))
```
---
    ((("https://x.test/" "The site") ("/u" ()) ("/long" "Café – long")) ("The site" ()))

### the file: a page's /Annots, each a Link with its rectangle over the text and its URI; a page with no link has none

```x
(do (import x/codec/pdf-write) (import x/codec/pdf)
  (def %ptk-open (fn (_ r) (Pdf open (first r) (List ref 2 r))))
  (def %ptk-f (%ptk-open (PdfWrite bytes (list (list (lit paragraph) (list "A " (list (lit link) "https://x.test/" () (list "link")) " here."))))))
  (def %ptk-a (first (rest (Pdf lookup %ptk-f (first (Pdf pages %ptk-f)) "Annots"))))
  (list (List length (rest (Pdf lookup %ptk-f (first (Pdf pages %ptk-f)) "Annots")))
        (Pdf lookup %ptk-f %ptk-a "Subtype") (Pdf lookup %ptk-f %ptk-a "Rect")
        ((fn (_ u) (Str8 sub 0 (List ref 2 u) (List ref 1 u))) (Pdf lookup %ptk-f (Pdf lookup %ptk-f %ptk-a "A") "URI"))
        (null? (Pdf lookup (%ptk-open (PdfWrite bytes (list (list (lit paragraph) (list "none"))))) (first (Pdf pages (%ptk-open (PdfWrite bytes (list (list (lit paragraph) (list "none"))))))) "Annots"))))
```
---
    (1 ('name "Link") ('array ('real "82.395") ('real "706.8") ('real "98.895") ('real "717.8")) "https://x.test/" #t)

## tables

### a table written is read back: its header, its columns' alignment, a cell's styles, a long cell's lines and a link in it; a thematic break

```x
(do (import x/codec/pdf-write) (import x/codec/pdf-text)
  (def %ptt-back (fn (_ blocks) ((fn (_ r) (PdfText parse (first r) (List ref 2 r))) (PdfWrite bytes blocks))))
  (def %ptt-long (list "A cell long enough to be broken over the lines of its column, " (list (lit link) "https://example.com/" () (list "a link in it")) " and more words after the link to end it."))
  (def %ptt-doc
    (list (list (lit paragraph) (list "Before."))
          (list (lit table) #t (list () (lit center) (lit right))
                (list (list (list "Left") (list "Centre") (list "Right"))
                      (list (list "a") (list "b") (list "c"))
                      (list (list (list (lit emph) (list "d"))) (list (list (lit code) "e")) (list "10"))
                      (list %ptt-long (list "f") (list "200"))))
          (list (lit thematic-break))
          (list (lit paragraph) (list "After."))))
  (list (equal? (%ptt-back %ptt-doc) %ptt-doc) (%ptt-back %ptt-doc)))
```
---
    (#t (('paragraph ("Before.")) ('table #t (() 'center 'right) ((("Left") ("Centre") ("Right")) (("a") ("b") ("c")) ((('emph ("d"))) (('code "e")) ("10")) (("A cell long enough to be broken over the lines of its column, " ('link "https://example.com/" () ("a link in it")) " and more words after the link to end it.") ("f") ("200")))) ('thematic-break) ('paragraph ("After."))))

### a column's alignment from cells of near one width: centred cells half a point apart, numbers of one width set right under a wider header

```x
(do (import x/codec/pdf-write) (import x/codec/pdf-text)
  (def %ptt-close
    (list (list (lit table) #t (list () (lit center) (lit right))
                (list (list (list "Name") (list "Centre") (list "Total"))
                      (list (list "a") (list "b") (list "10"))
                      (list (list "c") (list (list (lit code) "e")) (list "20"))))))
  (equal? (%ptt-back %ptt-close) %ptt-close))
```
---
    #t

### a table a page breaks is one table

```x
(do (import x/codec/pdf-write) (import x/codec/pdf-text) (import x/codec/document)
  (def %ptt-tall (list (list (lit table) #t (list ()) (pair (list (list "n")) (List map (fn (_ k) (list (list (Str8 str k)))) (List range 0 49))))))
  ((fn (_ back) (list (equal? back %ptt-tall) (List length (List ref 3 (first back))) (Document check back))) (%ptt-back %ptt-tall)))
```
---
    (#t 50 ())

### a grid of filled rules is a table, a first row not bold no header; a rule under text is not a break, a rule alone is

```x
(do (import x/codec/pdf-text)
  (def %ptt-grid
    (%pts-page (Str8 append "100 600 200 0.5 re 100 620 200 0.5 re 100 640 200 0.5 re f 100 600 0.5 40.5 re 200 600 0.5 40.5 re 300 600 0.5 40.5 re f "
                            "BT /F1 10 Tf 105 625 Td (a) Tj 100 0 Td (b) Tj -100 -20 Td (c) Tj 100 0 Td (d) Tj ET "
                            "BT /F1 10 Tf 72 500 Td (under) Tj ET 0.5 w 72 498 m 300 498 l S 72 400 m 400 400 l S")
               %pts-plain ()))
  (PdfText parse %ptt-grid (Str8 length %ptt-grid)))
```
---
    (('table #f (() ()) ((("a") ("b")) (("c") ("d")))) ('paragraph ("under")) ('thematic-break))

## pictures

### a picture written is read back as an image of its /Alt and its destination: in a paragraph, an item of a tight list, a quote

```x
(do (import x/codec/pdf-write) (import x/codec/pdf-text) (import x/codec/bytes)
  (def %ptp-jpeg (Bytes of-hex "ffd8ffe000104a46494600010100000100010000ffdb004300100b0c0e0c0a100e0d0e1211101318281a181616183123251d283a333d3c3933383740485c4e404457453738506d51575f626768673e4d71797064785c656763ffc0000b080008000801011100ffc40014000100000000000000000000000000000005ffc40014100100000000000000000000000000000000ffda0008010100003f003dffd9"))
  (def %ptp-p (fn (_ t) (list (lit paragraph) (list t))))
  (def %ptp-img (fn (_ alt) (list (lit paragraph) (list (list (lit image) "a.jpg" () alt)))))
  (def %ptp-r (PdfWrite bytes (list (%ptp-p "before") (%ptp-img (list "a " (list (lit emph) (list "cat")))) (%ptp-p "after")
                                    (list (lit list) #f () #t (list (list (%ptp-p "one")) (list (%ptp-img (list "pic"))) (list (%ptp-p "three"))))
                                    (list (lit block-quote) (list (%ptp-img (list "quoted")))))
                              () (list (pair "a.jpg" %ptp-jpeg))))
  (PdfText parse (first %ptp-r) (List ref 2 %ptp-r)))
```
---
    (('paragraph ("before")) ('paragraph (('image "a.jpg" () ("a cat")))) ('paragraph ("after")) ('list #f () #t ((('paragraph ("one"))) (('paragraph (('image "a.jpg" () ("pic"))))) (('paragraph ("three"))))) ('block-quote (('paragraph (('image "a.jpg" () ("quoted")))))))

### a picture's title written is read back as its /Title, any character in it kept

```x
(do (import x/codec/pdf-write) (import x/codec/pdf-text) (import x/codec/bytes)
  (def %ptq-jpeg (Bytes of-hex "ffd8ffe000104a46494600010100000100010000ffdb004300100b0c0e0c0a100e0d0e1211101318281a181616183123251d283a333d3c3933383740485c4e404457453738506d51575f626768673e4d71797064785c656763ffc0000b080008000801011100ffc40014000100000000000000000000000000000005ffc40014100100000000000000000000000000000000ffda0008010100003f003dffd9"))
  (def %ptq-r (PdfWrite bytes (list (list (lit paragraph) (list (list (lit image) "pictures/owl.jpg" "An owl (Strix) — at night" (list "owl"))))
                                    (list (lit paragraph) (list (list (lit image) "b.jpg" "plain" (list "bee")))))
                              () (list (pair "pictures/owl.jpg" %ptq-jpeg) (pair "b.jpg" %ptq-jpeg))))
  (PdfText parse (first %ptq-r) (List ref 2 %ptq-r)))
```
---
    (('paragraph (('image "pictures/owl.jpg" "An owl (Strix) — at night" ("owl")))) ('paragraph (('image "b.jpg" "plain" ("bee")))))

### a picture among text is read back in its line: in a sentence, inside a link, in a heading and in a table's cell

```x
(do (import x/codec/pdf-write) (import x/codec/pdf-text) (import x/codec/bytes)
  (def %pti-jpeg (Bytes of-hex "ffd8ffe000104a46494600010100000100010000ffdb004300100b0c0e0c0a100e0d0e1211101318281a181616183123251d283a333d3c3933383740485c4e404457453738506d51575f626768673e4d71797064785c656763ffc0000b080008000801011100ffc40014000100000000000000000000000000000005ffc40014100100000000000000000000000000000000ffda0008010100003f003dffd9"))
  (def %pti-img (fn (_ alt) (list (lit image) "k.jpg" () (list alt))))
  (def %pti-r (PdfWrite bytes (list (list (lit paragraph) (list "Press " (%pti-img "key") " to go on."))
                                    (list (lit paragraph) (list "A " (list (lit link) "/u" () (list "linked " (%pti-img "icon"))) " here."))
                                    (list (lit heading) 1 (list "Keys " (%pti-img "k")))
                                    (list (lit table) #f (list () ()) (list (list (list "a " (%pti-img "cell")) (list "b")) (list (list "c") (list "d")))))
                              () (list (pair "k.jpg" %pti-jpeg))))
  (PdfText parse (first %pti-r) (List ref 2 %pti-r)))
```
---
    (('paragraph ("Press " ('image "k.jpg" () ("key")) " to go on.")) ('paragraph ("A " ('link "/u" () ("linked " ('image "k.jpg" () ("icon")))) " here.")) ('heading 1 ("Keys " ('image "k.jpg" () ("k")))) ('table #f (() ()) ((("a " ('image "k.jpg" () ("cell"))) ("b")) (("c") ("d")))))

### raw HTML is read back where it stood, its text as it was: a block, inlines among text and in a link, an inline alone

```x
(do (import x/codec/pdf-write) (import x/codec/pdf-text)
  (def %pth-r (PdfWrite bytes (list (list (lit paragraph) (list "before"))
                                    (list (lit html-block) "<div class=\"a (b)\">\n  x \\ y\n</div>")
                                    (list (lit paragraph) (list "a " (list (lit html-inline) "<b>") "bold" (list (lit html-inline) "</b>") " and "
                                                                (list (lit link) "/u" () (list "go" (list (lit html-inline) "<br>")))))
                                    (list (lit paragraph) (list (list (lit html-inline) "<span>é</span>")))
                                    (list (lit paragraph) (list "after")))))
  (PdfText parse (first %pth-r) (List ref 2 %pth-r)))
```
---
    (('paragraph ("before")) ('html-block "<div class=\"a (b)\">\n  x \\ y\n</div>") ('paragraph ("a " ('html-inline "<b>") "bold" ('html-inline "</b>") " and " ('link "/u" () ("go" ('html-inline "<br>"))))) ('paragraph (('html-inline "<span>é</span>"))) ('paragraph ("after")))

### a form's fields are read back as fields where they stood: each type, its name, value, state, options and form

```x
(do (import x/codec/pdf-write) (import x/codec/pdf-text)
  (def %ptf-form (list 0 "/s" (lit get) (lit urlencoded)))
  (def %ptf-r (PdfWrite bytes (list (list (lit paragraph) (list "Name: " (list (lit field) (lit text) "q" "" #f () %ptf-form) " " (list (lit field) (lit submit) () "Go" #f () %ptf-form)))
                                    (list (lit paragraph) (list (list (lit field) (lit checkbox) "agree" "yes" #t () %ptf-form) " I agree " (list (lit field) (lit radio) "c" "red" #f () ())))
                                    (list (lit paragraph) (list "Pick " (list (lit field) (lit select) "s" "b" #f (list (pair "a" "Apple") (pair "b" "Banana")) (list 1 "/p" (lit post) (lit multipart)))
                                                                " " (list (lit field) (lit hidden) "h" "x1" #f () ()) (list (lit field) (lit password) "pw" "" #f () ())))
                                    (list (lit paragraph) (list (list (lit field) (lit textarea) "t" "line one\nline (two)" #f () ())))
                                    (list (lit paragraph) (list (list (lit field) (lit button) () "v" #f (list (pair "v" "Press me")) ()))))))
  (PdfText parse (first %ptf-r) (List ref 2 %ptf-r)))
```
---
    (('paragraph ("Name: " ('field 'text "q" "" #f () (0 "/s" 'get 'urlencoded)) " " ('field 'submit () "Go" #f () (0 "/s" 'get 'urlencoded)))) ('paragraph (('field 'checkbox "agree" "yes" #t () (0 "/s" 'get 'urlencoded)) " I agree " ('field 'radio "c" "red" #f () ()))) ('paragraph ("Pick " ('field 'select "s" "b" #f (("a" . "Apple") ("b" . "Banana")) (1 "/p" 'post 'multipart)) " " ('field 'hidden "h" "x1" #f () ()) ('field 'password "pw" "" #f () ()))) ('paragraph (('field 'textarea "t" "line one\nline (two)" #f () ()))) ('paragraph (('field 'button () "v" #f (("v" . "Press me")) ()))))

### an image XObject painted is a picture where it stands, with the /Alt of the marked content around it, inline or named in /Properties

```x
(do (import x/codec/pdf-text)
  (def %ptp-page
    (%pts-page (Str8 append "BT /F1 10 Tf 72 700 Td (above) Tj ET q 100 0 0 50 72 620 cm /Im1 Do Q "
                            "/Span/P1 BDC q 20 0 0 20 72 560 cm /Im1 Do Q EMC BT /F1 10 Tf 72 500 Td (below) Tj ET")
               (Str8 append %pts-plain ">>/XObject<</Im1 5 0 R>>/Properties<</P1<</Alt(named)>>")
               (list (%pts-stream "/Type/XObject/Subtype/Image/Width 1/Height 1/ColorSpace/DeviceGray/BitsPerComponent 8" "x"))))
  (PdfText parse %ptp-page (Str8 length %ptp-page)))
```
---
    (('paragraph ("above")) ('paragraph (('image "" () ()))) ('paragraph (('image "" () ("named")))) ('paragraph ("below")))

## title

### the /Info dictionary's /Title, trimmed

```x
(do (import x/codec/pdf-text)
  (PdfText title %pts-doc (Str8 length %pts-doc)))
```
---
    "A  title"

### a title written past ASCII is UTF-16 and is read back, a character WinAnsi lacks too

```x
(do (import x/codec/pdf-write) (import x/codec/pdf-text)
  (def %pti-titles (list "A (title)" "Caf\xc3\xa9 \xe2\x80\x93 \xe2\x80\x9cq\xe2\x80\x9d \xe2\x82\xac" "\xce\xb1\xce\xb2 \xf0\x9f\xa6\x89"))
  (List map (fn (_ t) ((fn (_ r) (str=? (PdfText title (first r) (List ref 2 r)) t)) (PdfWrite bytes () t))) %pti-titles))
```
---
    (#t #t #t)

## the tree

### what parse answers is a sound document

```x
(do (import x/codec/pdf-text) (import x/codec/document)
  (list (Document check (PdfText parse %pts-doc (Str8 length %pts-doc)))
        (Document check (PdfText parse %pts-two (Str8 length %pts-two)))))
```
---
    (() ())
