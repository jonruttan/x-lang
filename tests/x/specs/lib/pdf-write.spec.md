# PdfWrite: a document as a PDF file
# @weight 2

(PdfWrite bytes) sets a document tree on pages and answers a PDF file.  The
cases read the file back with x/codec/pdf and x/codec/pdf-text: its
objects, where its runs are placed, and the document its text spells.

## the file

### a header, one page for an empty document, five fonts with their widths, the title

```x
(do (import x/codec/pdf-write) (import x/codec/pdf)
  (def %pws-open (fn (_ r) (Pdf open (first r) (List ref 2 r))))
  (def %pws-f (%pws-open (PdfWrite bytes () "A (title) – é")))
  (def %pws-fonts (Pdf lookup %pws-f (Pdf lookup %pws-f (first (Pdf pages %pws-f)) "Resources") "Font"))
  (list (Pdf version %pws-f) (List length (Pdf pages %pws-f))
        (List map (fn (_ k) (first (rest (Pdf lookup %pws-f (Pdf lookup %pws-f %pws-fonts k) "BaseFont")))) (list "F0" "F1" "F2" "F3" "F4"))
        (List take 4 (rest (Pdf lookup %pws-f (Pdf lookup %pws-f %pws-fonts "F1") "Widths")))
        (List ref 2 (Pdf lookup %pws-f (Pdf lookup %pws-f (Pdf trailer %pws-f) "Info") "Title"))))
```
---
    ("1.4" 1 ("Helvetica" "Helvetica-Bold" "Helvetica-Oblique" "Helvetica-BoldOblique" "Courier") (278 333 474 556) 28)

### a page's content: a line a text object, a font named when it changes, a space in the font before it

```x
(do (import x/codec/pdf-write) (import x/codec/pdf)
  (def %pws-content
    (fn (_ blocks)
      ((fn (_ f) ((fn (_ r) (Str8 sub 0 (List ref 2 r) (first r))) (Pdf data f (Pdf lookup f (first (Pdf pages f)) "Contents"))))
       (%pws-open (PdfWrite bytes blocks)))))
  (%pws-content (list (list (lit heading) 2 (list "Head"))
                      (list (lit paragraph) (list "a (b) " (list (lit strong) (list "c")) " d\\e " (list (lit emph) (list "f")) (list (lit code) "g"))))))
```
---
    "BT 72 704 Td /F1 16 Tf (Head) Tj ET\nBT 72 684.2 Td /F0 11 Tf (a \\(b\\) ) Tj /F1 11 Tf (c ) Tj /F0 11 Tf (d\\\\e ) Tj /F2 11 Tf (f) Tj /F4 11 Tf (g) Tj ET\n"

## setting

### a paragraph breaks at spaces to the page's width; a quote and a list item are set in, a marker before the item; a rule

```x
(do (import x/codec/pdf-write) (import x/codec/pdf) (import x/codec/pdf-text)
  (def %pws-runs (fn (_ blocks) ((fn (_ f) (PdfText runs f (first (Pdf pages f)))) (%pws-open (PdfWrite bytes blocks)))))
  (def %pws-long "word word word word word word word word word word word word word word word word word word word word word word word")
  (list (List map (fn (_ r) (list (first r) (List ref 1 r) (List ref 3 r)))
          (%pws-runs (list (list (lit paragraph) (list %pws-long))
                           (list (lit block-quote) (list (list (lit paragraph) (list "quoted"))))
                           (list (lit list) #t 3 #t (list (list (list (lit paragraph) (list "item")))))
                           (list (lit list) #f () #f (list (list (list (lit paragraph) (list "loose"))))))))
        (%pws-content (list (list (lit thematic-break))))))
```
---
    (((72000 709000 454157) (72000 695000 158312) (90000 674000 33638) (72000 653000 9174) (90000 653000 20779) (72000 632000 3850) (90000 632000 26290)) "0.5 w 72 713 m 540 713 l S\n")

### a quote has a grey bar down its side from its top to below its last block, and a quote inside it a bar of its own

```x
(do (import x/codec/pdf-write) (import x/codec/pdf)
  (%pws-content (list (list (lit block-quote) (list (list (lit paragraph) (list "q")) (list (lit block-quote) (list (list (lit paragraph) (list "r")))))))))
```
---
    "BT 90 709 Td /F0 11 Tf (q) Tj ET\nBT 108 688 Td /F0 11 Tf (r) Tj ET\n0.6 G 2 w 95 699 m 95 678 l S\n0 G\n0.6 G 2 w 77 720 m 77 678 l S\n0 G\n"

### a hard break ends a line; a code block keeps its lines, in Courier, a long one cut; a heading's size is its level's

```x
(do (import x/codec/pdf-write) (import x/codec/pdf) (import x/codec/pdf-text)
  (List map (fn (_ r) (list (first r) (List ref 1 r) (List ref 2 r) (List ref 4 r) (List ref 5 r)))
    (%pws-runs (list (list (lit heading) 1 (list "One"))
                     (list (lit heading) 3 (list "Three"))
                     (list (lit paragraph) (list "a" (list (lit hardbreak)) "b" (list (lit softbreak)) "c"))
                     (list (lit code-block) "" "x = 1\n  y\n")))))
```
---
    ((72000 700000 20000 "One" 1) (72000 668000 14000 "Three" 1) (72000 649300 11000 "a" 0) (72000 635300 11000 "b c" 0) (72000 616300 9000 "x = 1" 4) (72000 605300 9000 "  y" 4))

### a page that is full is followed by another

```x
(do (import x/codec/pdf-write) (import x/codec/pdf) (import x/codec/pdf-text)
  (def %pws-many (%pws-open (PdfWrite bytes (List map (fn (_ n) (list (lit paragraph) (list (Str8 str n)))) (List range 0 70)))))
  (list (List length (Pdf pages %pws-many))
        (List map (fn (_ p) ((fn (_ rs) (list (List length rs) (List ref 4 (first rs)) (List ref 1 (first rs)) (List ref 1 (List last rs)))) (PdfText runs %pws-many p)))
                  (Pdf pages %pws-many))))
```
---
    (3 ((31 "0" 709000 79000) (31 "31" 709000 79000) (8 "62" 709000 562000)))

## tables

### a table is a grid: columns as wide as their widest cell, a cell aligned as its column, a header row bold with a heavier rule under it

```x
(do (import x/codec/pdf-write) (import x/codec/pdf) (import x/codec/pdf-text)
  (def %pws-table (list (lit table) #t (list () (lit right)) (list (list (list "A") (list "Right")) (list (list "x") (list "10")) (list (list "yy") (list "5")))))
  (list (List map (fn (_ r) (list (first r) (List ref 1 r) (List ref 4 r) (List ref 5 r))) (%pws-runs (list %pws-table)))
        (List take 3 (Str8 split "\n" (%pws-content (list %pws-table))))))
```
---
    (((76000 708200 "A" 1) (95000 708200 "Right" 1) (76000 691200 "x" 0) (110873 691200 "10" 0) (76000 674200 "yy" 0) (116989 674200 "5" 0)) ("BT 76 708.2 Td /F1 11 Tf (A) Tj ET" "BT 95 708.2 Td /F1 11 Tf (Right) Tj ET" "0.5 w 72 720 m 127.105 720 l S"))

### a table too wide for the page shares its width, a long cell broken to its column; a row that does not fit begins the next page

```x
(do (import x/codec/pdf-write) (import x/codec/pdf) (import x/codec/pdf-text)
  (def %pws-cell (Str8 join " " (List map (fn (_ n) "words") (List range 0 30))))
  (def %pws-wide (%pws-runs (list (list (lit table) #f () (list (list (list "n") (list %pws-cell) (list %pws-cell)))))))
  (def %pws-tall (%pws-open (PdfWrite bytes (list (list (lit table) #f () (List map (fn (_ n) (list (list (Str8 str n)))) (List range 0 50)))))))
  (list (List length %pws-wide)
        (List fold (fn (_ m r) (match ((int< m (int+ (first r) (List ref 3 r))) (int+ (first r) (List ref 3 r))) (#t m))) 0 %pws-wide)
        (List map (fn (_ p) ((fn (_ rs) (list (List length rs) (List ref 4 (first rs)))) (PdfText runs %pws-tall p))) (Pdf pages %pws-tall))))
```
---
    (11 508370 ((38 "0") (12 "38")))

## pictures

### a JPEG is carried as its bytes, read by DCTDecode, a CSS pixel a pixel, its alternative text the /Alt of the marked content it is in and its destination the /Src

```x
(do (import x/codec/pdf-write) (import x/codec/pdf) (import x/codec/bytes)
  (def %pws-jpeg (Bytes of-hex "ffd8ffe000104a46494600010100000100010000ffdb004300100b0c0e0c0a100e0d0e1211101318281a181616183123251d283a333d3c3933383740485c4e404457453738506d51575f626768673e4d71797064785c656763ffc0000b080008000801011100ffc40014000100000000000000000000000000000005ffc40014100100000000000000000000000000000000ffda0008010100003f003dffd9"))
  (def %pws-cat (list (lit paragraph) (list (list (lit image) "a.jpg" () (list "a " (list (lit emph) (list "cat")))))))
  (def %pws-jr (PdfWrite bytes (list %pws-cat) () (list (pair "a.jpg" %pws-jpeg))))
  (def %pws-jf (%pws-open %pws-jr))
  (def %pws-xobject (fn (_ f page name) (Pdf lookup f (Pdf lookup f (Pdf lookup f page "Resources") "XObject") name)))
  (def %pws-page-text (fn (_ f page) ((fn (_ r) (Str8 sub 0 (List ref 2 r) (first r))) (Pdf data f (Pdf lookup f page "Contents")))))
  (def %pws-im (%pws-xobject %pws-jf (first (Pdf pages %pws-jf)) "Im1"))
  (list (%pws-page-text %pws-jf (first (Pdf pages %pws-jf)))
        (List map (fn (_ k) (Pdf lookup %pws-jf %pws-im k)) (list "Width" "Height" "BitsPerComponent"))
        (List map (fn (_ k) (List ref 1 (Pdf lookup %pws-jf %pws-im k))) (list "ColorSpace" "Filter"))
        (Bytes same? (list (first %pws-jr) (List ref 2 %pws-im) (List ref 3 %pws-im)) %pws-jpeg)))
```
---
    ("/Span<</Alt(a cat)/Src(a.jpg)>>BDC q 6 0 0 6 72 714 cm /Im1 Do Q EMC\n" (8 8 8) ("DeviceGray" "DCTDecode") #t)

### a PNG's compressed rows are carried as they are, read by FlateDecode with the PNG predictors; a palette is an indexed colour space

```x
(do (import x/codec/pdf-write) (import x/codec/pdf) (import x/codec/bytes)
  (def %pws-rgb (Bytes of-hex "89504e470d0a1a0a0000000d49484452000000020000000108020000007b40e8dd0000000f4944415408d763f8cfc0c0f09f010007ff01ff09a29f170000000049454e44ae426082"))
  (def %pws-palette (Bytes of-hex "89504e470d0a1a0a0000000d494844520000000d000000070803000000e4ae372800000060504c5445aa2f30a5212ba23075b9344ed6284cd100397e004c80005e7f0060ae1967992982ad0781980a739c1f8fd5185b2500994c00905306cb6304b07800906c38be5100b29500a6840dc26a01de5107ec0000aa1b00d02c00eb2e00d52900aa0d01fb884cde71000000504944415408d72dc5db1640201405c09d0a25ba09a9a3ffff4b2ce66500b08e433029a414e88751e9c9e8991bb5c03ae7438cf3ea4332b0d68614b6fdc8de279ca5125db966aa85d05a6dd45ecff8feddf3a506f8abf2f2390000000049454e44ae426082"))
  (def %pws-pf (%pws-open (PdfWrite bytes (list (list (lit paragraph) (list (list (lit image) "rgb.png" () (list "rgb"))))
                                                (list (lit paragraph) (list (list (lit image) "pal.png" () (list "palette")))))
                                          () (list (pair "rgb.png" %pws-rgb) (pair "pal.png" %pws-palette)))))
  (def %pws-p1 (first (Pdf pages %pws-pf)))
  (def %pws-a (%pws-xobject %pws-pf %pws-p1 "Im1"))
  (def %pws-b (%pws-xobject %pws-pf %pws-p1 "Im2"))
  (def %pws-colours (fn (_ im) (Pdf lookup %pws-pf (Pdf lookup %pws-pf im "DecodeParms") "Colors")))
  (list (List take 1 (Str8 split "\n" (%pws-page-text %pws-pf %pws-p1)))
        (list (List ref 1 (Pdf lookup %pws-pf %pws-a "ColorSpace")) (Pdf lookup %pws-pf %pws-a "Width") (Pdf lookup %pws-pf %pws-a "Height")
              (%pws-colours %pws-a) (Bytes hex (Pdf data %pws-pf %pws-a)))
        ((fn (_ cs) (list (List ref 1 (List ref 1 cs)) (List ref 1 (List ref 2 cs)) (List ref 3 cs)))
         (Pdf lookup %pws-pf %pws-b "ColorSpace"))
        (list (Pdf lookup %pws-pf %pws-b "Width") (Pdf lookup %pws-pf %pws-b "Height") (%pws-colours %pws-b) (Bytes length (Pdf data %pws-pf %pws-b)))))
```
---
    (("/Span<</Alt(rgb)/Src(rgb.png)>>BDC q 1.5 0 0 0.75 72 719.25 cm /Im1 Do Q EMC") ("DeviceRGB" 2 1 3 "ff000000ff00") ("Indexed" "DeviceRGB" 31) (13 7 1 91))

### a PNG with alpha, and a GIF, are decoded: their colours compressed, and their alphas a soft mask when any is not opaque

```x
(do (import x/codec/pdf-write) (import x/codec/pdf) (import x/codec/bytes) (import x/codec/png) (import x/codec/gif)
  (def %pws-rgba (Bytes of-hex "89504e470d0a1a0a0000000d494844520000000d000000070806000000d370c71a0000000774494d4507ea0b04161e03d65a85a5000001244944415418d305c13f6f12710000d077e7712052a92d3f9a62631c2c3521c63f7191c4513f817e4a2727e3eca4b1894e9a8aa6d504ca49c5d2f62a39e07c2f7afd60d7481a6efc4ddaf3f5e721ac7d0e7fcacbd03b09ed9fd94108278dd0ec34436578dace5d09f56e2324fb9ff6c4368cc4ee77a606795fe728f26173a5b2fd48d2499dad3e3accba5a9b4bddd354f2ca0bbb8e2cddf27d7847556624b318ce34f2bafdbb3dc32f7de1eaa5f178ee99b792c2c257b745ce3d319269f967a5af69badcb17abfa3525e33ad1ecbc5de782a19b8eea6ae9ae09d0b6b0a05167a466735692b524c0ecde61b2e1cdbb627697b69861ace23eae5c0818766d689e7f24955e49ed458e6b1856fe22956986e519685a5542af74be17759059398a12d0bfcb0eb3fd5a2722e706ba0cc0000000049454e44ae426082"))
  (def %pws-gif (Bytes of-hex "4749463839610d000700f20000000000ff00000202fd5252adffffcfccec2600000000000021f90401000000002c000000000d00070000031d18aad00e65b1e76410185799356ddd401405619a643188686976829300003b"))
  (def %pws-df (%pws-open (PdfWrite bytes (list (list (lit paragraph) (list (list (lit image) "a.png" () (list "rgba")) (list (lit image) "b.gif" () (list "gif")))))
                                          () (list (pair "a.png" %pws-rgba) (pair "b.gif" %pws-gif)))))
  ; The decoder's own pixels, split: (RGB ALPHA).
  (def %pws-split
    (fn (_ d)
      ((fn (_ px n)
         (list (Bytes of-list (List flat-map (fn (_ i) (List map (fn (_ k) (Bytes ref px (+ (* 4 i) k))) (list 0 1 2))) (List range 0 n)))
               (Bytes of-list (List map (fn (_ i) (Bytes ref px (+ (* 4 i) 3))) (List range 0 n)))))
       (list (List ref 2 d) 0 (* 4 (* (first d) (List ref 1 d)))) (* (first d) (List ref 1 d)))))
  (def %pws-held
    (fn (_ im d)
      ((fn (_ parts mask)
         (list (Pdf lookup %pws-df im "Width") (Pdf lookup %pws-df im "Height")
               (Bytes same? (Pdf data %pws-df im) (first parts))
               (match ((null? mask) (List all? (fn (_ i) (= (Bytes ref (List ref 1 parts) i) 255)) (List range 0 (Bytes length (List ref 1 parts)))))
                      (#t (Bytes same? (Pdf data %pws-df mask) (List ref 1 parts))))
               (not (null? mask))))
       (%pws-split d) (Pdf lookup %pws-df im "SMask"))))
  (def %pws-d1 (first (Pdf pages %pws-df)))
  (list (List take 4 (%pws-held (%pws-xobject %pws-df %pws-d1 "Im1") (Png decode (first %pws-rgba) 0 (List ref 2 %pws-rgba))))
        (%pws-held (%pws-xobject %pws-df %pws-d1 "Im2") (Gif decode (first %pws-gif) 0 (List ref 2 %pws-gif)))))
```
---
    ((13 7 #t #t) (13 7 #t #t #t))

### an image is its alternative text when its file is not given, is no image set here, or is malformed

```x
(do (import x/codec/pdf-write) (import x/codec/pdf) (import x/codec/pdf-text) (import x/codec/bytes)
  (def %pws-cmyk (Bytes of-hex "ffd8ffc0001408000800080401110002110003110004110000ffd9"))
  (def %pws-crc (Bytes of-hex "89504e470d0a1a0a0000000d494844520000000d000000070100000000fb0bfab70000000b4944415409d76360c0020000150001321d39600000000049454e44ae426082"))
  (def %pws-img (fn (_ dest alt) (list (lit image) dest () (list alt))))
  (def %pws-kr (PdfWrite bytes (list (list (lit paragraph) (list (%pws-img "none" "one") " " (%pws-img "t.txt" "two") " " (%pws-img "c.jpg" "three") " " (%pws-img "b.png" "four"))))
                       () (list (pair "t.txt" (Bytes of "not an image")) (pair "c.jpg" %pws-cmyk) (pair "b.png" %pws-crc))))
  (list (PdfText parse (first %pws-kr) (List ref 2 %pws-kr))
        ((fn (_ f) (Pdf lookup f (Pdf lookup f (first (Pdf pages f)) "Resources") "XObject")) (%pws-open %pws-kr))))
```
---
    ((('paragraph ("one two three four"))) ())

### a picture is made smaller to fit the width and a page's height, on a new page when this one has no room; a file shown twice is one picture

```x
(do (import x/codec/pdf-write) (import x/codec/pdf) (import x/codec/bytes)
  (def %pws-wide (Bytes of-hex "ffd8ffc0001108000a03e803011100021100031100ffd9"))
  (def %pws-tall (Bytes of-hex "ffd8ffc000110807d0000a03011100021100031100ffd9"))
  (def %pws-sf (%pws-open (PdfWrite bytes (list (list (lit paragraph) (list (list (lit image) "w" () (list "wide"))))
                                                (list (lit paragraph) (list (list (lit image) "t" () (list "tall"))))
                                                (list (lit paragraph) (list (list (lit image) "w" () (list "again")))))
                                          () (list (pair "w" %pws-wide) (pair "t" %pws-tall)))))
  (list (List map (fn (_ p) (%pws-page-text %pws-sf p)) (Pdf pages %pws-sf))
        (List map (fn (_ p) (List map (fn (_ name) ((fn (_ im) (match ((null? im) ()) (#t (Pdf lookup %pws-sf im "Width")))) (%pws-xobject %pws-sf p name)))
                                      (list "Im1" "Im2")))
                  (Pdf pages %pws-sf))
        (Pdf lookup %pws-sf (Pdf trailer %pws-sf) "Size")))
```
---
    (("/Span<</Alt(wide)/Src(w)>>BDC q 468 0 0 4.68 72 715.32 cm /Im1 Do Q EMC\n" "/Span<</Alt(tall)/Src(t)>>BDC q 3.24 0 0 648 72 72 cm /Im2 Do Q EMC\n" "/Span<</Alt(again)/Src(w)>>BDC q 468 0 0 4.68 72 715.32 cm /Im1 Do Q EMC\n") ((1000 ()) (() 10) (1000 ())) 22)

### a picture among text is set on its line between text objects, its bottom on the baseline, made smaller to the text's size when taller

```x
(do (import x/codec/pdf-write) (import x/codec/pdf) (import x/codec/bytes)
  (def %pws-tall (Bytes of-hex "ffd8ffc000110807d0000a03011100021100031100ffd9"))
  (def %pws-lf (%pws-open (PdfWrite bytes (list (list (lit paragraph) (list "go " (list (lit image) "t" () (list "tall")) " here")))
                                          () (list (pair "t" %pws-tall)))))
  (list (%pws-page-text %pws-lf (first (Pdf pages %pws-lf)))
        (Pdf lookup %pws-lf (%pws-xobject %pws-lf (first (Pdf pages %pws-lf)) "Im1") "Width")))
```
---
    ("BT 72 709 Td /F0 11 Tf (go ) Tj ET\n/Span<</Alt(tall)/Src(t)>>BDC q 0.05 0 0 11 87.29 709 cm /Im1 Do Q EMC\nBT 87.34 709 Td /F0 11 Tf ( here) Tj ET\n" 10)

### a form's field is a form field of the file: the catalogue's /AcroForm names each widget, a text field's /V its value, a box's state /Yes when it is on

```x
(do (import x/codec/pdf-write) (import x/codec/pdf)
  (def %pwf-r (PdfWrite bytes (list (list (lit paragraph) (list "Name " (list (lit field) (lit text) "q" "hi" #f () ()) " " (list (lit field) (lit checkbox) "ok" "on" #t () ()))))))
  (def %pwf-f (Pdf open (first %pwf-r) (List ref 2 %pwf-r)))
  (def %pwf-fields (List map (fn (_ x) (Pdf resolve %pwf-f x)) (rest (Pdf lookup %pwf-f (Pdf lookup %pwf-f (Pdf lookup %pwf-f (Pdf trailer %pwf-f) "Root") "AcroForm") "Fields"))))
  (List map (fn (_ w) (List map (fn (_ k) (Pdf lookup %pwf-f w k)) (list "Subtype" "FT" "T" "V" "XType"))) %pwf-fields))
```
---
    ((('name "Widget") ('name "Tx") ('string "q" 1) ('string "hi" 2) ('name "text")) (('name "Widget") ('name "Btn") ('string "ok" 2) ('name "Yes") ('name "checkbox")))

## characters

### WinAnsi's characters are their bytes, a character outside it a question mark whose /ActualText it is; a link is read back, an image is its alternative text, raw HTML where it stood

```x
(do (import x/codec/pdf-write) (import x/codec/pdf-text)
  (def %pws-back (fn (_ blocks) ((fn (_ r) (PdfText parse (first r) (List ref 2 r))) (PdfWrite bytes blocks))))
  (%pws-back (list (list (lit paragraph) (list "café “q” – € • 日本 " (list (lit link) "/u" () (list "link")) " " (list (lit image) "/i" () (list "alt")) (list (lit html-inline) "<b>") "."))
                   (list (lit html-block) "<div>x</div>"))))
```
---
    (('paragraph ("café “q” – € • 日本 " ('link "/u" () ("link")) " alt" ('html-inline "<b>") ".")) ('html-block "<div>x</div>"))

### text outside WinAnsi is kept in every kind of block, past U+FFFF, across spaces, in a link, and in a code line cut by characters

```x
(do (import x/codec/pdf-write) (import x/codec/pdf-text)
  (def %pwa-blocks
    (list (list (lit heading) 1 (list "Ελλάδα 1"))
          (list (lit paragraph) (list "a日b 日本 語 é " (list (lit strong) (list "жир")) " 🙂 " (list (lit link) "/u" () (list "см. тут")) "."))
          (list (lit code-block) "x" "λ = 1\n  日本\n")
          (list (lit table) #t (list () ()) (list (list (list "Имя") (list "B")) (list (list "α β") (list "2"))))))
  (def %pwa-r (PdfWrite bytes %pwa-blocks))
  (def %pwa-long (PdfWrite bytes (list (list (lit code-block) "" "日日日日日日日日日日日日日日日日日日日日日日日日日日日日日日日日日日日日日日日日\n"))))
  (list (PdfText parse (first %pwa-r) (List ref 2 %pwa-r))
        (PdfText parse (first %pwa-long) (List ref 2 %pwa-long))))
```
---
    ((('heading 1 ("Ελλάδα 1")) ('paragraph ("a日b 日本 語 é " ('strong ("жир")) " 🙂 " ('link "/u" () ("см. тут")) ".")) ('code-block "x" "λ = 1\n  日本\n") ('table #t (() ()) ((("Имя") ("B")) (("α β") ("2"))))) (('code-block "" "日日日日日日日日日日日日日日日日日日日日日日日日日日日日日日日日日日日日日日日日\n")))

## read back

### Markdown written and read: headings by level, a paragraph's styles, and the tree is sound

```x
(do (import x/codec/pdf-write) (import x/codec/pdf-text) (import x/codec/markdown) (import x/codec/document)
  (def %pws-md (%pws-back (Markdown parse "# Title\n\nA paragraph with *emphasis*, **strong** text and `code`.\n\n## Section\n\nSecond paragraph.\n")))
  (list %pws-md (Document check %pws-md)))
```
---
    ((('heading 1 ("Title")) ('paragraph ("A paragraph with " ('emph ("emphasis")) ", " ('strong ("strong")) " text and " ('code "code") ".")) ('heading 2 ("Section")) ('paragraph ("Second paragraph."))) ())
