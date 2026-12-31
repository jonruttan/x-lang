; codec/css.x -- Css: style sheets read, and each element's style worked
; out from them, as CSS cascades, inherits and computes it.
;
; (Css parse TEXT) reads a style sheet: its style rules, each its
; selectors (x/codec/css-select) and declarations (x/codec/css-syntax).
; An @media rule's rules are kept when its query asks for all or screen by
; type alone, or for not print and the like; a query that asks for any
; feature, min-width among them, is not kept, a terminal's column having no
; size in CSS pixels.  An @layer block's rules are kept as if unlayered.
; @import is not followed, and every other at-rule is dropped, as a rule
; whose selectors are not read here is.
;
; (Css style! TREE SHEETS) works out the style of every element of TREE,
; an (Html tree), from the browser's own sheet, the SHEETS in order and
; each element's style attribute, and keeps it with the element.  The
; cascade is CSS's: the browser's normal declarations, the page's normal,
; the page's !important, the browser's !important; within those a style
; attribute, then specificity, then the later declaration wins.  These
; properties are computed, inherited where CSS inherits them:
;
;   display, visibility, color, background-color, font-weight, font-style,
;   text-decoration-line, white-space, text-transform
;
; with the shorthands background, font and text-decoration setting the ones
; among them they set.  Custom properties, --NAME, are inherited and
; substituted where var() names them.  inherit, initial, unset and revert
; are read as CSS reads them, revert as unset.  Any other property keeps
; its winning value as written.
;
; The browser's own sheet is the HTML Living Standard's, section 15
; (Rendering), for the properties computed here.
;
; (Css page TEXT FETCH) is a page laid out with its styles: its tree,
; styled, and its blocks (x/codec/document), an element not displayed or
; not visible left out, and text whose colours, weight, style or decoration
; differ from the page's own in a (styled STYLE INLINES), STYLE a terminal
; cell's (x/tui/style).  FETCH answers a linked sheet's text, or nil.

(module x/codec/css)
(import x/type/class)
(import x/type/vector)
(import x/codec/css-syntax css-tokens css-rules css-declarations css-trim css-text)
(import x/codec/css-select css-selectors css-match?)
(import x/codec/dom Dom dom-kind dom-name dom-kids dom-parent dom-attr dom-style dom-style!)
(import x/core/doors char->int heap-collect int& int* int+ int- int/ int% int< int= int| obj-make obj-ref obj-set! str-byte-len str-byte-ref str-byte-sub)

(def %cz-rev (fn (self l acc) (match ((eq? l ()) acc) (#t (self (rest l) (pair (first l) acc))))))
(def %cz-nth (fn (self k l) (match ((int= k 0) (first l)) (#t (self (int+ k -1) (rest l))))))
(def %cz-map (fn (self f l) (match ((eq? l ()) ()) (#t (pair (f (first l)) (self f (rest l)))))))
(def %cz-each (fn (self f l) (match ((eq? l ()) ()) (#t (do (f (first l)) (self f (rest l)))))))
(def %cz-onto (fn (self l acc) (match ((eq? l ()) acc) (#t (self (rest l) (pair (first l) acc))))))
(def %cz-member? (fn (self s l) (match ((eq? l ()) #f) ((str=? s (first l)) #t) (#t (self s (rest l))))))
(def %cz-assoc (fn (self k al) (match ((eq? al ()) ()) ((str=? k (first (first al))) (first al)) (#t (self k (rest al))))))
(def %cz-kind (fn (_ t) (first t)))
(def %cz-data (fn (_ t) (%cz-nth 3 t)))
(def %cz-lower
  (fn (_ s)
    (bytes->str ((fn (go i out)
                   (match ((int= i (str-byte-len s)) (%cz-rev out ()))
                          (#t ((fn (_ c) (go (int+ i 1) (pair (match ((int< c 65) c) ((int< 90 c) c) (#t (int+ c 32))) out)))
                               (char->int (str-byte-ref s i))))))
                 0 ()))))
(def %cz-no-ws (fn (self l) (match ((eq? l ()) ()) ((eq? (%cz-kind (first l)) (lit ws)) (self (rest l))) (#t (pair (first l) (self (rest l)))))))
; The one identifier L holds, lowered, or nil.
(def %cz-ident1
  (fn (_ l)
    ((fn (_ m) (match ((match ((eq? m ()) #f) ((eq? (rest m) ()) (eq? (%cz-kind (first m)) (lit ident))) (#t #f)) (%cz-lower (%cz-data (first m))))
                      (#t ())))
     (%cz-no-ws l))))

; --- numbers ---------------------------------------------------------------
; A number as written, in thousandths, rounded toward zero.  Its size is
; held under a million: a thousandth of a word of 32 bits, the narrowest the
; engine runs on, is a little over two million.
(def %cz-limit 1000000)
(def %cz-milli
  (fn (_ s)
    (def n (str-byte-len s))
    (def at (fn (_ i) (match ((int< i n) (char->int (str-byte-ref s i))) (#t -1))))
    (def digit? (fn (_ c) (match ((int< c 48) #f) ((int< 57 c) #f) (#t #t))))
    (def sign (match ((int= (at 0) 45) -1) (#t 1)))
    (def i0 (match ((match ((int= (at 0) 45) #t) ((int= (at 0) 43) #t) (#t #f)) 1) (#t 0)))
    (def clamp (fn (_ v) (match ((int< (int* %cz-limit 1000) v) (int* %cz-limit 1000)) (#t v))))
    ((fn (whole i v)
       (match ((digit? (at i)) (whole (int+ i 1) (match ((int< v %cz-limit) (int+ (int* v 10) (int- (at i) 48))) (#t v))))
              (#t ((fn (frac k v scale)
                     (match ((match ((digit? (at k)) (int< 0 scale)) (#t #f))
                              (frac (int+ k 1) (int+ v (int* scale (int- (at k) 48))) (int/ scale 10)))
                            ((digit? (at k)) (frac (int+ k 1) v 0))
                            ((match ((int= (at k) 101) #t) ((int= (at k) 69) #t) (#t #f))
                              ((fn (_ e)
                                 (def es (match ((int= (at e) 45) -1) (#t 1)))
                                 (def e0 (match ((match ((int= (at e) 45) #t) ((int= (at e) 43) #t) (#t #f)) (int+ e 1)) (#t e)))
                                 (def ex ((fn (go j x) (match ((digit? (at j)) (go (int+ j 1) (match ((int< x 100) (int+ (int* x 10) (int- (at j) 48))) (#t x)))) (#t x))) e0 0))
                                 (int* sign ((fn (go x k) (match ((int= k 0) x) ((int< 0 es) (go (clamp (int* x 10)) (int- k 1))) (#t (go (int/ x 10) (int- k 1))))) v ex)))
                               (int+ k 1)))
                            (#t (int* sign (clamp v)))))
                   (match ((int= (at i) 46) (int+ i 1)) (#t i)) (int* v 1000) 100))))
     i0 0)))
; A thousandths value V as 0-255, from one of 0 to TOP thousandths.
(def %cz-byte
  (fn (_ v top)
    ((fn (_ b) (match ((int< b 0) 0) ((int< 255 b) 255) (#t b)))
     (int/ (int+ (int* v 255) (int/ top 2)) top))))

; --- colours ---------------------------------------------------------------
; The named colours, CSS Color Level 4, section 6.1, with their sRGB.
(def %cz-named-text
  "aliceblue f0f8ff antiquewhite faebd7 aqua 00ffff aquamarine 7fffd4 azure f0ffff beige f5f5dc bisque ffe4c4 black 000000 blanchedalmond ffebcd blue 0000ff blueviolet 8a2be2 brown a52a2a burlywood deb887 cadetblue 5f9ea0 chartreuse 7fff00 chocolate d2691e coral ff7f50 cornflowerblue 6495ed cornsilk fff8dc crimson dc143c cyan 00ffff darkblue 00008b darkcyan 008b8b darkgoldenrod b8860b darkgray a9a9a9 darkgreen 006400 darkgrey a9a9a9 darkkhaki bdb76b darkmagenta 8b008b darkolivegreen 556b2f darkorange ff8c00 darkorchid 9932cc darkred 8b0000 darksalmon e9967a darkseagreen 8fbc8f darkslateblue 483d8b darkslategray 2f4f4f darkslategrey 2f4f4f darkturquoise 00ced1 darkviolet 9400d3 deeppink ff1493 deepskyblue 00bfff dimgray 696969 dimgrey 696969 dodgerblue 1e90ff firebrick b22222 floralwhite fffaf0 forestgreen 228b22 fuchsia ff00ff gainsboro dcdcdc ghostwhite f8f8ff gold ffd700 goldenrod daa520 gray 808080 green 008000 greenyellow adff2f grey 808080 honeydew f0fff0 hotpink ff69b4 indianred cd5c5c indigo 4b0082 ivory fffff0 khaki f0e68c lavender e6e6fa lavenderblush fff0f5 lawngreen 7cfc00 lemonchiffon fffacd lightblue add8e6 lightcoral f08080 lightcyan e0ffff lightgoldenrodyellow fafad2 lightgray d3d3d3 lightgreen 90ee90 lightgrey d3d3d3 lightpink ffb6c1 lightsalmon ffa07a lightseagreen 20b2aa lightskyblue 87cefa lightslategray 778899 lightslategrey 778899 lightsteelblue b0c4de lightyellow ffffe0 lime 00ff00 limegreen 32cd32 linen faf0e6 magenta ff00ff maroon 800000 mediumaquamarine 66cdaa mediumblue 0000cd mediumorchid ba55d3 mediumpurple 9370db mediumseagreen 3cb371 mediumslateblue 7b68ee mediumspringgreen 00fa9a mediumturquoise 48d1cc mediumvioletred c71585 midnightblue 191970 mintcream f5fffa mistyrose ffe4e1 moccasin ffe4b5 navajowhite ffdead navy 000080 oldlace fdf5e6 olive 808000 olivedrab 6b8e23 orange ffa500 orangered ff4500 orchid da70d6 palegoldenrod eee8aa palegreen 98fb98 paleturquoise afeeee palevioletred db7093 papayawhip ffefd5 peachpuff ffdab9 peru cd853f pink ffc0cb plum dda0dd powderblue b0e0e6 purple 800080 rebeccapurple 663399 red ff0000 rosybrown bc8f8f royalblue 4169e1 saddlebrown 8b4513 salmon fa8072 sandybrown f4a460 seagreen 2e8b57 seashell fff5ee sienna a0522d silver c0c0c0 skyblue 87ceeb slateblue 6a5acd slategray 708090 slategrey 708090 snow fffafa springgreen 00ff7f steelblue 4682b4 tan d2b48c teal 008080 thistle d8bfd8 tomato ff6347 turquoise 40e0d0 violet ee82ee wheat f5deb3 white ffffff whitesmoke f5f5f5 yellow ffff00 yellowgreen 9acd32")
(def %cz-hex
  (fn (_ c)
    (match ((match ((int< c 48) #f) ((int< 57 c) #f) (#t #t)) (int- c 48))
           ((match ((int< c 97) #f) ((int< 102 c) #f) (#t #t)) (int- c 87))
           ((match ((int< c 65) #f) ((int< 70 c) #f) (#t #t)) (int- c 55))
           (#t -1))))
; #RGB, #RGBA, #RRGGBB or #RRGGBBAA as (R G B A), or nil.
(def %cz-hash-colour
  (fn (_ s)
    (def n (str-byte-len s))
    (def h (fn (_ i) (%cz-hex (char->int (str-byte-ref s i)))))
    (def ok ((fn (go i) (match ((int= i n) #t) ((int< (h i) 0) #f) (#t (go (int+ i 1))))) 0))
    (match ((not ok) ())
           ((int= n 3) (list (int* 17 (h 0)) (int* 17 (h 1)) (int* 17 (h 2)) 255))
           ((int= n 4) (list (int* 17 (h 0)) (int* 17 (h 1)) (int* 17 (h 2)) (int* 17 (h 3))))
           ((int= n 6) (list (int+ (int* 16 (h 0)) (h 1)) (int+ (int* 16 (h 2)) (h 3)) (int+ (int* 16 (h 4)) (h 5)) 255))
           ((int= n 8) (list (int+ (int* 16 (h 0)) (h 1)) (int+ (int* 16 (h 2)) (h 3)) (int+ (int* 16 (h 4)) (h 5)) (int+ (int* 16 (h 6)) (h 7))))
           (#t ()))))
(def %cz-named ())
(def %cz-named-colour
  (fn (_ name)
    (when (null? %cz-named)
      (set! %cz-named ((fn (go l out) (match ((eq? l ()) out) (#t (go (rest (rest l)) (pair (pair (first l) (%cz-hash-colour (first (rest l)))) out)))))
                       (Str8 split " " %cz-named-text) ())))
    ((fn (_ e) (match ((null? e) ()) (#t (rest e)))) (%cz-assoc name %cz-named))))
; A function's arguments: its numbers, percentages, dimensions and
; identifiers, commas, slashes and white space left out.
(def %cz-args (fn (_ l) ((fn (self l) (match ((eq? l ()) ()) ((match ((eq? (%cz-kind (first l)) (lit number)) #t) ((eq? (%cz-kind (first l)) (lit percentage)) #t) ((eq? (%cz-kind (first l)) (lit dimension)) #t) ((eq? (%cz-kind (first l)) (lit ident)) #t) (#t #f)) (pair (first l) (self (rest l)))) (#t (self (rest l))))) l)))
; An rgb() component: a number 0-255 or a percentage; nil for neither.
(def %cz-channel
  (fn (_ t)
    (match ((eq? (%cz-kind t) (lit number)) (%cz-byte (%cz-milli (%cz-data t)) 255000))
           ((eq? (%cz-kind t) (lit percentage)) (%cz-byte (%cz-milli (%cz-data t)) 100000))
           ((match ((eq? (%cz-kind t) (lit ident)) (str=? (%cz-lower (%cz-data t)) "none")) (#t #f)) 0)
           (#t ()))))
(def %cz-alpha
  (fn (_ t)
    (match ((eq? (%cz-kind t) (lit number)) (%cz-byte (%cz-milli (%cz-data t)) 1000))
           ((eq? (%cz-kind t) (lit percentage)) (%cz-byte (%cz-milli (%cz-data t)) 100000))
           ((match ((eq? (%cz-kind t) (lit ident)) (str=? (%cz-lower (%cz-data t)) "none")) (#t #f)) 0)
           (#t ()))))
; A hue in thousandths of a degree, 0 to 360000: a number of degrees, or
; deg, grad, rad or turn.  A radian is 57.2958 degrees, 180 over pi.
(def %cz-hue
  (fn (_ t)
    (def v (%cz-milli (%cz-data t)))
    (def deg
      (match ((eq? (%cz-kind t) (lit number)) v)
             ((eq? (%cz-kind t) (lit dimension))
               ((fn (_ u) (match ((str=? u "deg") v) ((str=? u "grad") (int/ (int* v 9) 10)) ((str=? u "turn") (int* v 360))
                                 ((str=? u "rad") (int/ (int* v 572958) 10000)) (#t ())))
                (%cz-lower (%cz-nth 4 t))))
             (#t ())))
    (match ((null? deg) ()) (#t (int% (int+ (int% deg 360000) 360000) 360000)))))
; HSL in thousandths (H of a degree, S and L of one) as (R G B), the
; conversion CSS Color Level 4 gives in its section 7.1.
(def %cz-hsl
  (fn (_ h s l)
    (def a (int/ (int* s (match ((int< l (int- 1000 l)) l) (#t (int- 1000 l)))) 1000))
    (def f (fn (_ n)
      (def k (int% (int+ (int* n 1000) (int/ h 30)) 12000))
      (def m (match ((int< (int- k 3000) (int- 9000 k)) (int- k 3000)) (#t (int- 9000 k))))
      (def t (match ((int< 1000 m) 1000) ((int< m -1000) -1000) (#t m)))
      (%cz-byte (int- l (int/ (int* a t) 1000)) 1000)))
    (list (f 0) (f 8) (f 4))))
; A colour's tokens as (R G B A), currentcolor as the symbol currentcolor,
; or nil when they are not one.
(def css-colour
  (fn (_ l0)
    (def l (%cz-no-ws l0))
    (match
      ((match ((eq? l ()) #t) ((eq? (rest l) ()) #f) (#t (not (eq? (%cz-kind (first l)) (lit function))))) ())
      ((eq? (%cz-kind (first l)) (lit hash)) (match ((eq? (rest l) ()) (%cz-hash-colour (%cz-data (first l)))) (#t ())))
      ((eq? (%cz-kind (first l)) (lit ident))
        ((fn (_ name) (match ((str=? name "transparent") (list 0 0 0 0)) ((str=? name "currentcolor") (lit currentcolor)) (#t (%cz-named-colour name))))
         (%cz-lower (%cz-data (first l)))))
      ((eq? (%cz-kind (first l)) (lit function))
        ((fn (_ name args)
           (match
             ((match ((str=? name "rgb") #t) ((str=? name "rgba") #t) (#t #f))
               (match ((match ((int< (%cz-len args) 3) #t) ((int< 4 (%cz-len args)) #t) (#t #f)) ())
                      (#t ((fn (_ r g b a) (match ((null? r) ()) ((null? g) ()) ((null? b) ()) ((null? a) ()) (#t (list r g b a))))
                           (%cz-channel (first args)) (%cz-channel (%cz-nth 1 args)) (%cz-channel (%cz-nth 2 args))
                           (match ((int= (%cz-len args) 4) (%cz-alpha (%cz-nth 3 args))) (#t 255))))))
             ((match ((str=? name "hsl") #t) ((str=? name "hsla") #t) (#t #f))
               (match ((match ((int< (%cz-len args) 3) #t) ((int< 4 (%cz-len args)) #t) (#t #f)) ())
                      (#t ((fn (_ h s v a)
                             (match ((null? h) ()) ((null? s) ()) ((null? v) ()) ((null? a) ())
                                    (#t ((fn (_ rgb) (list (first rgb) (%cz-nth 1 rgb) (%cz-nth 2 rgb) a)) (%cz-hsl h s v)))))
                           (%cz-hue (first args))
                           (%cz-fraction (%cz-nth 1 args)) (%cz-fraction (%cz-nth 2 args))
                           (match ((int= (%cz-len args) 4) (%cz-alpha (%cz-nth 3 args))) (#t 255))))))
             (#t ())))
         (%cz-lower (%cz-data (first l)))
         (%cz-args (rest l))))
      (#t ()))))
(def %cz-len (fn (self l) (match ((eq? l ()) 0) (#t (int+ 1 (self (rest l)))))))
; A percentage, or a number of hundredths, as thousandths of one, held to 0-1000.
(def %cz-fraction
  (fn (_ t)
    (match ((match ((eq? (%cz-kind t) (lit percentage)) #t) ((eq? (%cz-kind t) (lit number)) #t) (#t #f))
             ((fn (_ v) (match ((int< v 0) 0) ((int< 1000 v) 1000) (#t v))) (int/ (%cz-milli (%cz-data t)) 100)))
           (#t ()))))

; --- properties ------------------------------------------------------------
; Each property computed here: its name, whether it is inherited, its
; initial value.
(def %cz-props
  (list (list "display" #f "inline") (list "visibility" #t "visible") (list "color" #t (list 0 0 0 255))
        (list "background-color" #f (list 0 0 0 0)) (list "font-weight" #t 400) (list "font-style" #t "normal")
        (list "text-decoration-line" #f ()) (list "white-space" #t "normal") (list "text-transform" #t "none")))
(def %cz-shorthands
  (list (list "background" "background-color") (list "font" "font-weight" "font-style") (list "text-decoration" "text-decoration-line")))
(def %cz-keywords (list "inherit" "initial" "unset" "revert" "revert-layer"))
(def %cz-of-set
  (fn (_ set) (fn (_ l) ((fn (_ w) (match ((null? w) ()) ((%cz-member? w set) w) (#t ()))) (%cz-ident1 l)))))
; Font weight: a number 1-1000, normal, bold, or bolder or lighter against
; the parent's, as CSS Fonts Level 4's table in section 2.2 gives them.
(def %cz-weight
  (fn (_ l up)
    ((fn (_ m)
       (match
         ((match ((eq? m ()) #t) (#t (not (eq? (rest m) ())))) ())
         ((eq? (%cz-kind (first m)) (lit number))
           ((fn (_ v) (match ((int< v 1000) ()) ((int< 1000000 v) ()) (#t (int/ v 1000)))) (%cz-milli (%cz-data (first m)))))
         ((eq? (%cz-kind (first m)) (lit ident))
           ((fn (_ w)
              (match ((str=? w "normal") 400) ((str=? w "bold") 700)
                     ((str=? w "bolder") ((fn (_ parent) (match ((int< parent 350) 400) ((int< parent 550) 700) ((int< parent 900) 900) (#t parent))) (up)))
                     ((str=? w "lighter") ((fn (_ parent) (match ((int< parent 100) parent) ((int< parent 550) 100) ((int< parent 750) 400) (#t 700))) (up)))
                     (#t ())))
            (%cz-lower (%cz-data (first m)))))
         (#t ())))
     (%cz-no-ws l))))
(def %cz-decoration-words (list "underline" "overline" "line-through" "blink"))
(def %cz-decoration
  (fn (_ l whole?)
    ((fn (go m out)
       (match ((eq? m ()) (%cz-rev out ()))
              ((eq? (%cz-kind (first m)) (lit ident))
                ((fn (_ w)
                   (match ((str=? w "none") (go (rest m) out))
                          ((%cz-member? w %cz-decoration-words) (go (rest m) (pair w out)))
                          (whole? (go (rest m) out))
                          (#t (lit invalid))))
                 (%cz-lower (%cz-data (first m)))))
              (whole? (go (rest m) out))
              (#t (lit invalid))))
     (%cz-no-ws l) ())))
; The value of longhand NAME from the tokens L, given through the shorthand
; SHORT or nil, against the parent's computed PARENT-OF: the value, or the
; symbol invalid.
(def %cz-value
  (fn (_ name short l parent-of)
    (def or-invalid (fn (_ v) (match ((null? v) (lit invalid)) (#t v))))
    (match
      ((str=? name "display")
        ((fn (_ m) (match ((match ((eq? m ()) #t) (#t (not (%cz-all-idents? m)))) (lit invalid))
                          (#t (Str8 join " " (%cz-map (fn (_ t) (%cz-lower (%cz-data t))) m)))))
         (%cz-no-ws l)))
      ((str=? name "visibility") (or-invalid ((%cz-of-set (list "visible" "hidden" "collapse")) l)))
      ((str=? name "color")
        ((fn (_ c) (match ((eq? c (lit currentcolor)) (parent-of "color")) (#t (or-invalid c)))) (css-colour l)))
      ((str=? name "background-color")
        (match ((null? short) ((fn (_ c) (match ((eq? c (lit currentcolor)) (parent-of "color")) (#t (or-invalid c)))) (css-colour l)))
               (#t ((fn (go m) (match ((eq? m ()) (list 0 0 0 0))
                                      (#t ((fn (_ c) (match ((null? c) (go (rest m))) ((eq? c (lit currentcolor)) (parent-of "color")) (#t c)))
                                           (css-colour (first m))))))
                    (%cz-colour-parts l)))))
      ((str=? name "font-weight")
        (match ((null? short) (or-invalid (%cz-weight l (fn (_) (parent-of "font-weight")))))
               (#t (%cz-font-weight l (fn (_) (parent-of "font-weight"))))))
      ((str=? name "font-style")
        (match ((null? short) ((fn (_ m) (match ((match ((eq? m ()) #f) (#t (eq? (%cz-kind (first m)) (lit ident))))
                                                  ((fn (_ w) (match ((%cz-member? w (list "normal" "italic" "oblique")) w) (#t (lit invalid)))) (%cz-lower (%cz-data (first m)))))
                                                 (#t (lit invalid))))
                               (%cz-no-ws l)))
               (#t ((fn (go m) (match ((eq? m ()) "normal")
                                      ((match ((eq? (%cz-kind (first m)) (lit ident)) (%cz-member? (%cz-lower (%cz-data (first m))) (list "italic" "oblique"))) (#t #f))
                                        (%cz-lower (%cz-data (first m))))
                                      (#t (go (rest m)))))
                    (%cz-no-ws l)))))
      ((str=? name "text-decoration-line") (%cz-decoration l (not (null? short))))
      ((str=? name "white-space") (or-invalid ((%cz-of-set (list "normal" "pre" "nowrap" "pre-wrap" "pre-line" "break-spaces")) l)))
      ((str=? name "text-transform") (or-invalid ((%cz-of-set (list "none" "uppercase" "lowercase" "capitalize" "full-width" "full-size-kana")) l)))
      (#t (lit invalid)))))
(def %cz-all-idents? (fn (self l) (match ((eq? l ()) #t) ((eq? (%cz-kind (first l)) (lit ident)) (self (rest l))) (#t #f))))
; The parts of a shorthand's value that may be a colour, each its tokens: a
; function's together, any other token alone.
(def %cz-colour-parts
  (fn (_ l)
    ((fn (go l out)
       (match ((eq? l ()) (%cz-rev out ()))
              ((eq? (%cz-kind (first l)) (lit ws)) (go (rest l) out))
              ((eq? (%cz-kind (first l)) (lit function))
                ((fn (_ r) (go (rest r) (pair (first r) out))) (%cz-call l)))
              (#t (go (rest l) (pair (list (first l)) out)))))
     l ())))
; A function token and what is in it to its ), from L: (TOKENS . REST).
(def %cz-call
  (fn (_ l)
    ((fn (go m depth acc)
       (match ((eq? m ()) (pair (%cz-rev acc ()) ()))
              ((match ((eq? (%cz-kind (first m)) (lit function)) #t) ((eq? (%cz-kind (first m)) (lit lparen)) #t) ((eq? (%cz-kind (first m)) (lit lbracket)) #t) ((eq? (%cz-kind (first m)) (lit lbrace)) #t) (#t #f))
                (go (rest m) (int+ depth 1) (pair (first m) acc)))
              ((match ((eq? (%cz-kind (first m)) (lit rparen)) #t) ((eq? (%cz-kind (first m)) (lit rbracket)) #t) ((eq? (%cz-kind (first m)) (lit rbrace)) #t) (#t #f))
                (match ((int= depth 1) (pair (%cz-rev (pair (first m) acc) ()) (rest m))) (#t (go (rest m) (int- depth 1) (pair (first m) acc)))))
              (#t (go (rest m) depth (pair (first m) acc)))))
     l 0 ())))
; A font shorthand's weight: bold, bolder, lighter or a number of hundreds
; before its size, else normal.
(def %cz-font-weight
  (fn (_ l up)
    ((fn (go m)
       (match ((eq? m ()) 400)
              ((match ((eq? (%cz-kind (first m)) (lit dimension)) #t) ((eq? (%cz-kind (first m)) (lit percentage)) #t) (#t #f)) 400)
              ((eq? (%cz-kind (first m)) (lit ident))
                ((fn (_ v) (match ((null? v) (go (rest m))) (#t v))) (%cz-weight (list (first m)) up)))
              ((eq? (%cz-kind (first m)) (lit number))
                ((fn (_ v) (match ((match ((int= (int% v 100000) 0) (match ((int< v 100000) #f) ((int< 900000 v) #f) (#t #t))) (#t #f)) (int/ v 1000)) (#t (go (rest m)))))
                 (%cz-milli (%cz-data (first m)))))
              (#t (go (rest m)))))
     (%cz-no-ws l))))
(def %cz-prop (fn (_ name) (%cz-assoc name %cz-props)))
(def %cz-nprops (%cz-len %cz-props))
; Where the property NAME is in %cz-props, from 0, or -1 for one not
; computed here.
(def %cz-prop-index
  (fn (_ name) ((fn (go l k) (match ((eq? l ()) -1) ((str=? name (first (first l))) k) (#t (go (rest l) (int+ k 1))))) %cz-props 0)))
; A vector of N slots, each nil.
(def %cz-vector-type ((prim-ref (lit type) (lit of)) (Vector make 0 ())))
(def %cz-vec
  (fn (_ n) ((fn (_ v) (obj-set! v 0 n) ((fn (go k) (match ((int< n k) v) (#t (do (obj-set! v k ()) (go (int+ k 1)))))) 1)) (obj-make %cz-vector-type (int+ n 1)))))
; A longhand is a vector: 1 its property's name, 2 whether it is
; important, 3 the shorthand it was set through or nil, 4 its tokens, 5 its
; value's text, 6 its value as %cz-ready reads it, 7 where its property is
; in %cz-props, or -1.
(def %cz-lh
  (fn (_ name imp short toks text ready)
    ((fn (_ v) (obj-set! v 1 name) (obj-set! v 2 imp) (obj-set! v 3 short) (obj-set! v 4 toks) (obj-set! v 5 text) (obj-set! v 6 ready)
               (obj-set! v 7 (%cz-prop-index name)) v)
     (%cz-vec 7))))
(def %cz-lh-name (fn (_ lh) (obj-ref lh 1)))
(def %cz-lh-imp (fn (_ lh) (obj-ref lh 2)))
(def %cz-lh-short (fn (_ lh) (obj-ref lh 3)))
(def %cz-lh-toks (fn (_ lh) (obj-ref lh 4)))
(def %cz-lh-text (fn (_ lh) (obj-ref lh 5)))
(def %cz-lh-ready (fn (_ lh) (obj-ref lh 6)))
(def %cz-lh-index (fn (_ lh) (obj-ref lh 7)))
; Whether L holds a var().
(def %cz-var?
  (fn (self l)
    (match ((eq? l ()) #f)
           ((match ((eq? (%cz-kind (first l)) (lit function)) (str=? (%cz-lower (%cz-data (first l))) "var")) (#t #f)) #t)
           (#t (self (rest l))))))
; The value of longhand LONG, through SHORT or nil, from TOKS when it is the
; same at every element: the symbol deferred when it is not, a var() in it,
; a keyword, or a value worked out from the parent's, as bolder is.
(def %cz-ready
  (fn (_ long short toks keyword?)
    (match
      ((match (keyword? #t) (#t (%cz-var? toks))) (lit deferred))
      (#t ((fn (_ asked)
             ((fn (_ v) (match ((first asked) (lit deferred)) (#t v)))
              (%cz-value long short toks (fn (_ p) (%set-first! asked #t) (%cz-nth 2 (%cz-prop p))))))
           (pair #f ()))))))
; A declaration (NAME IMPORTANT? TOKENS) read from S as the longhands it
; sets, each a longhand as %cz-lh makes it; nil when its value is not one
; a computed property takes.  Any other property is kept as it is, with no
; shorthand and no value.
(def %cz-longhands
  (fn (_ s d)
    (def name (first d))
    (def imp (%cz-nth 1 d))
    (def toks (%cz-nth 2 d))
    (def text (css-text s toks))
    (def keyword? (match ((null? (%cz-ident1 toks)) #f) (#t (%cz-member? (%cz-ident1 toks) %cz-keywords))))
    (def ok? (fn (_ long short)
      (match (keyword? #t) ((%cz-var? toks) #t)
             (#t (not (eq? (%cz-value long short toks (fn (_ p) (%cz-nth 2 (%cz-prop p)))) (lit invalid)))))))
    ((fn (_ sh)
       (match
         ((not (null? sh))
           (match ((ok? (first (rest sh)) name)
                    (%cz-map (fn (_ long) (%cz-lh long imp name toks text (%cz-ready long name toks keyword?))) (rest sh)))
                  (#t ())))
         ((not (null? (%cz-prop name)))
           (match ((ok? name ()) (list (%cz-lh name imp () toks text (%cz-ready name () toks keyword?)))) (#t ())))
         (#t (list (%cz-lh name imp () toks text ())))))
     (%cz-assoc name %cz-shorthands))))

; --- sheets ----------------------------------------------------------------
; Whether a media query list, as tokens, holds on a terminal's screen.
(def %cz-media?
  (fn (_ toks)
    (def queries ((fn (go l cur out)
                    (match ((eq? l ()) (%cz-rev (pair (%cz-rev cur ()) out) ()))
                           ((eq? (%cz-kind (first l)) (lit comma)) (go (rest l) () (pair (%cz-rev cur ()) out)))
                           (#t (go (rest l) (pair (first l) cur) out))))
                  toks () ()))
    (def holds? (fn (_ q)
      (def m (%cz-no-ws q))
      (def words (%cz-map (fn (_ t) (match ((eq? (%cz-kind t) (lit ident)) (%cz-lower (%cz-data t))) (#t ()))) m))
      (match ((eq? m ()) #t)
             ((not (%cz-all-idents? m)) #f)
             ((eq? (rest words) ()) (%cz-member? (first words) (list "all" "screen")))
             ((match ((str=? (first words) "only") (eq? (rest (rest words)) ())) (#t #f)) (%cz-member? (%cz-nth 1 words) (list "all" "screen")))
             ((match ((str=? (first words) "not") (eq? (rest (rest words)) ())) (#t #f)) (not (%cz-member? (%cz-nth 1 words) (list "all" "screen"))))
             (#t #f))))
    (match ((eq? (css-trim toks) ()) #t)
           (#t ((fn (self l) (match ((eq? l ()) #f) ((holds? (first l)) #t) (#t (self (rest l))))) queries)))))
; The style rules of the raw rules RULES of S, onto OUT (last first): each
; (SELECTORS LONGHANDS).
(def %cz-rules-onto
  (fn (self s rules out)
    (match
      ((eq? rules ()) out)
      (#t (self s (rest rules)
            ((fn (_ r)
               (match
                 ((eq? (first r) (lit qualified))
                   ((fn (_ sels)
                      ((fn (_ kept)
                         (match ((eq? kept ()) out)
                                (#t (pair (list kept ((fn (go ds acc) (match ((eq? ds ()) (%cz-rev acc ())) (#t (go (rest ds) (%cz-onto (%cz-longhands s (first ds)) acc)))))
                                                      (css-declarations (%cz-nth 2 r)) ()))
                                          out))))
                       ((fn (keep l) (match ((eq? l ()) ()) ((eq? (first l) (lit skip)) (keep (rest l))) (#t (pair (first l) (keep (rest l)))))) sels)))
                    (css-selectors (%cz-nth 1 r))))
                 ((match ((str=? (%cz-nth 1 r) "media") (not (null? (%cz-nth 3 r)))) (#t #f))
                   (match ((%cz-media? (%cz-nth 2 r)) (self s (css-rules (%cz-nth 3 r)) out)) (#t out)))
                 ((match ((str=? (%cz-nth 1 r) "layer") (not (null? (%cz-nth 3 r)))) (#t #f))
                   (self s (css-rules (%cz-nth 3 r)) out))
                 (#t out)))
             (first rules)))))))
(def %cz-parse (fn (_ s) (pair (lit sheet) (%cz-rev (%cz-rules-onto s (css-rules (css-tokens s)) ()) ()))))
; The browser's own sheet: the HTML Living Standard's section 15, for the
; properties computed here, but for a link's colours: a terminal draws a
; link in its own way, a page's sheet colouring it over that.
(def %cz-ua-text
  "[hidden], area, base, basefont, datalist, head, link, meta, noembed, noframes, param, rp, script, style, template, title { display: none; }
html, address, blockquote, body, center, dialog, div, figure, figcaption, footer, form, header, hr, legend, listing, main, p, plaintext, pre, search, xmp, details, summary, dir, dd, dl, dt, menu, ol, ul, article, aside, h1, h2, h3, h4, h5, h6, hgroup, nav, section, fieldset, optgroup { display: block; }
li { display: list-item; }
table { display: table; } caption { display: table-caption; } colgroup { display: table-column-group; } col { display: table-column; }
thead { display: table-header-group; } tbody { display: table-row-group; } tfoot { display: table-footer-group; }
tr { display: table-row; } td, th { display: table-cell; }
ruby { display: ruby; } rt { display: ruby-text; }
b, strong { font-weight: bolder; } th, h1, h2, h3, h4, h5, h6, dt { font-weight: bold; }
address, cite, dfn, em, i, var { font-style: italic; }
u, ins { text-decoration: underline; } s, strike, del { text-decoration: line-through; }
mark { background-color: yellow; color: black; }
listing, plaintext, pre, xmp { white-space: pre; } textarea { white-space: pre-wrap; } nobr { white-space: nowrap; }
table { text-indent: initial; }")
(def %cz-ua ())
(def %cz-ua-sheet (fn (_) (when (null? %cz-ua) (set! %cz-ua (%cz-parse %cz-ua-text))) %cz-ua))

; --- the cascade -----------------------------------------------------------
; Rules filed by the rightmost compound of each selector: its id, else its
; first class, else its element name, else among those that may match any
; element.  A table of 256 buckets, each an alist from a key to its entries,
; each as %cz-entry makes it, its LEVEL0 0 for the browser's sheet and 1
; for the page's.
(def %cz-buckets 256)
(def %cz-hash
  (fn (_ s)
    ((fn (_ n) (match ((int= n 0) 0)
                      (#t (int& (int+ (int* n 31) (int+ (int* 7 (char->int (str-byte-ref s 0))) (int* 3 (char->int (str-byte-ref s (int- n 1)))))) 255))))
     (str-byte-len s))))
(def %cz-table (fn (_) ((fn (_ v) ((fn (go k) (match ((int< %cz-buckets k) v) (#t (do (obj-set! v k ()) (go (int+ k 1)))))) 1) v) (obj-make ((prim-ref (lit type) (lit of)) (Vector make 0 ())) (int+ %cz-buckets 1)))))
(def %cz-table-init! (fn (_ v) (obj-set! v 0 %cz-buckets) v))
(def %cz-get (fn (_ v key) ((fn (_ e) (match ((null? e) ()) (#t (rest e)))) (%cz-assoc key (obj-ref v (int+ 1 (%cz-hash key)))))))
(def %cz-add!
  (fn (_ v key x)
    (def b (int+ 1 (%cz-hash key)))
    ((fn (_ e) (match ((null? e) (obj-set! v b (pair (pair key (list x)) (obj-ref v b)))) (#t (%set-rest! e (pair x (rest e))))))
     (%cz-assoc key (obj-ref v b)))))
; A compound's keys: its element name but *, each id after a #, each class
; after a dot.
(def %cz-compound-keys
  (fn (_ c)
    (%cz-onto (match ((null? (first c)) ()) ((str=? (first c) "*") ()) (#t (list (first c))))
      (%cz-onto (%cz-map (fn (_ i) (%str-concat (list "#" i))) (%cz-nth 1 c))
                (%cz-map (fn (_ k) (%str-concat (list "." k))) (%cz-nth 2 c))))))
; The keys a complex selector's match asks of the elements above the one
; it is matched at: those of each compound the rightmost reaches through
; child and descendant combinators alone.  An element above which one of
; them is not is not matched, and its match is not tried: the filter
; browsers keep for the same walk.
(def %cz-needs
  (fn (_ cx)
    ((fn (go l comb out)
       (match ((eq? l ()) out)
              ((match ((eq? comb (lit child)) #f) ((eq? comb (lit descendant)) #f) (#t #t)) out)
              (#t (go (rest l) (first (first l)) (%cz-onto (%cz-compound-keys (rest (first l))) out)))))
     (rest cx) (first (first cx)) ())))
; The elements above the one being styled, as counts of their keys: a
; table as the index's, each bucket an alist from a key to its count.
(def %cz-bump!
  (fn (_ v key d)
    (def b (int+ 1 (%cz-hash key)))
    ((fn (_ e) (match ((null? e) (obj-set! v b (pair (pair key d) (obj-ref v b)))) (#t (%set-rest! e (int+ (rest e) d)))))
     (%cz-assoc key (obj-ref v b)))))
(def %cz-above?
  (fn (self v keys)
    (match ((eq? keys ()) #t)
           (#t ((fn (_ e) (match ((null? e) #f) ((int< 0 (rest e)) (self v (rest keys))) (#t #f)))
                (%cz-assoc (first keys) (obj-ref v (int+ 1 (%cz-hash (first keys))))))))))
; An element's keys: its name, its id after a #, each class after a dot.
(def %cz-keys-of
  (fn (_ nd)
    (pair (dom-name nd)
          (%cz-onto (match ((null? (dom-attr "id" nd)) ()) (#t (list (%str-concat (list "#" (dom-attr "id" nd))))))
                    (match ((null? (dom-attr "class" nd)) ())
                           (#t (%cz-map (fn (_ k) (%str-concat (list "." k))) (%cz-words (dom-attr "class" nd)))))))))
; An index entry is a vector: 1 LEVEL0, 2 the rule's place in the sheets,
; 3 the selector's specificity, 4 the complex selector, 5 the rule's
; longhands, 6 the keys %cz-needs reads from the selector.
(def %cz-entry
  (fn (_ level0 seq spec complex longhands needs)
    ((fn (_ v) (obj-set! v 1 level0) (obj-set! v 2 seq) (obj-set! v 3 spec) (obj-set! v 4 complex) (obj-set! v 5 longhands) (obj-set! v 6 needs) v)
     (%cz-vec 6))))
; The index of SHEETS, the browser's first: (IDS CLASSES TAGS ANY), each
; entry as %cz-entry makes it.
(def %cz-index
  (fn (_ sheets)
    (def ids (%cz-table-init! (%cz-table))) (def classes (%cz-table-init! (%cz-table))) (def tags (%cz-table-init! (%cz-table)))
    (def any ())
    (def seq 0)
    (%cz-each
      (fn (_ sh)
        (%cz-each
          (fn (_ rule)
            (set! seq (int+ seq 1))
            (%cz-each
              (fn (_ sel)
                (def c (rest (first (rest sel))))
                (def e (%cz-entry (first sh) seq (first sel) (rest sel) (%cz-nth 1 rule) (%cz-needs (rest sel))))
                (match ((not (eq? (%cz-nth 1 c) ())) (%cz-add! ids (first (%cz-nth 1 c)) e))
                       ((not (eq? (%cz-nth 2 c) ())) (%cz-add! classes (first (%cz-nth 2 c)) e))
                       ((match ((null? (first c)) #f) (#t (not (str=? (first c) "*")))) (%cz-add! tags (first c) e))
                       (#t (set! any (pair e any)))))
              (first rule)))
          (rest sh)))
      sheets)
    (list ids classes tags any)))
; The words of a class attribute, parted by white space, each once.
(def %cz-white? (fn (_ c) (match ((int= c 32) #t) ((int= c 10) #t) ((int= c 9) #t) ((int= c 13) #t) ((int= c 12) #t) (#t #f))))
(def %cz-words
  (fn (_ s)
    (def n (str-byte-len s))
    ((fn (go i start out)
       (def word (fn (_) (match ((int= start i) out)
                                (#t ((fn (_ w) (match ((%cz-member? w out) out) (#t (pair w out)))) (str-byte-sub s start (int- i start)))))))
       (match ((int= i n) (word))
              ((%cz-white? (char->int (str-byte-ref s i))) (go (int+ i 1) (int+ i 1) (word)))
              (#t (go (int+ i 1) start out))))
     0 0 ())))
; Whether NAME is a custom property's, --NAME.
(def %cz-custom?
  (fn (_ name)
    (match ((int< (str-byte-len name) 2) #f)
           ((int= (char->int (str-byte-ref name 0)) 45) (int= (char->int (str-byte-ref name 1)) 45))
           (#t #f))))
; The entries of INDEX that may match the element ND.
(def %cz-candidates
  (fn (_ index nd)
    (def id (dom-attr "id" nd))
    (def cls (dom-attr "class" nd))
    (%cz-onto (match ((null? id) ()) (#t (%cz-get (first index) id)))
      ((fn (go ws acc) (match ((eq? ws ()) acc) (#t (go (rest ws) (%cz-onto (%cz-get (%cz-nth 1 index) (first ws)) acc)))))
       (match ((null? cls) ()) (#t (%cz-words cls)))
       (%cz-onto (%cz-get (%cz-nth 2 index) (dom-name nd)) (%cz-nth 3 index))))))
(def %cz-greater-spec?
  (fn (self x y)
    (match ((eq? x ()) #f) ((int< (first y) (first x)) #t) ((int< (first x) (first y)) #f) (#t (self (rest x) (rest y))))))
; Whether the key X (LEVEL INLINE? SPEC SEQ) is at or above Y's.
(def %cz-wins?
  (fn (_ x y)
    (match ((int< (first y) (first x)) #t) ((int< (first x) (first y)) #f)
           ((match ((%cz-nth 1 x) (not (%cz-nth 1 y))) (#t #f)) #t) ((match ((%cz-nth 1 y) (not (%cz-nth 1 x))) (#t #f)) #f)
           ((%cz-greater-spec? (%cz-nth 2 x) (%cz-nth 2 y)) #t) ((%cz-greater-spec? (%cz-nth 2 y) (%cz-nth 2 x)) #f)
           (#t (not (int< (%cz-nth 3 x) (%cz-nth 3 y)))))))
; LEVEL0 0 or 1 and a declaration's importance as a cascade level: the
; browser's normal 0, the page's normal 1, the page's important 2, the
; browser's important 3.
(def %cz-level (fn (_ level0 imp) (match ((int= level0 0) (match (imp 3) (#t 0))) (#t (match (imp 2) (#t 1))))))
; The winning longhand of each property at ND, each (NAME KEY LONGHAND):
; (COMPUTED . OTHERS), COMPUTED a vector of those of the properties of
; %cz-props in its order, nil for one no rule sets, OTHERS an alist of the
; rest.
(def %cz-cascade
  (fn (_ index above nd)
    (def wonv (%cz-vec %cz-nprops))
    (def won ())
    (def offer! (fn (_ key lh)
      (match
        ((int< (%cz-lh-index lh) 0)
          ((fn (_ e) (match ((null? e) (set! won (pair (list (%cz-lh-name lh) key lh) won)))
                            ((%cz-wins? key (%cz-nth 1 e)) (%set-rest! e (list key lh)))
                            (#t ())))
           (%cz-assoc (%cz-lh-name lh) won)))
        (#t ((fn (_ k e) (match ((null? e) (obj-set! wonv k (list (%cz-lh-name lh) key lh)))
                                ((%cz-wins? key (%cz-nth 1 e)) (obj-set! wonv k (list (%cz-lh-name lh) key lh)))
                                (#t ())))
             (int+ 1 (%cz-lh-index lh)) (obj-ref wonv (int+ 1 (%cz-lh-index lh))))))))
    (%cz-each
      (fn (_ e)
        (match ((match ((%cz-above? above (obj-ref e 6)) (css-match? (obj-ref e 4) nd)) (#t #f))
                 (%cz-each (fn (_ lh) (offer! (list (%cz-level (obj-ref e 1) (%cz-lh-imp lh)) #f (obj-ref e 3) (obj-ref e 2)) lh)) (obj-ref e 5)))
               (#t ())))
      (%cz-candidates index nd))
    ((fn (_ st)
       (match ((null? st) ())
              (#t (%cz-each (fn (_ lh) (offer! (list (%cz-level 1 (%cz-lh-imp lh)) #t (list 0 0 0) 0) lh))
                            ((fn (go ds acc) (match ((eq? ds ()) (%cz-rev acc ())) (#t (go (rest ds) (%cz-onto (%cz-longhands st (first ds)) acc)))))
                             (css-declarations (css-tokens st)) ())))))
     (dom-attr "style" nd))
    (pair wonv won)))

; --- computing -------------------------------------------------------------
; A style is a vector: 1 the computed properties, a vector of their values
; in the order of %cz-props; 2 the custom properties, an alist from a name
; to its tokens,
; the parent's after the element's own; 3 every other property's winning
; value as written, an alist; 4 the decorations drawn on the element's
; text, its own and its ancestors'; 5 the background drawn behind it, its
; own or the nearest ancestor's that is not transparent.
(def %cz-make-style
  (fn (_ computed custom others decor bg)
    ((fn (_ v) (obj-set! v 0 5) (obj-set! v 1 computed) (obj-set! v 2 custom) (obj-set! v 3 others) (obj-set! v 4 decor) (obj-set! v 5 bg) v)
     (obj-make ((prim-ref (lit type) (lit of)) (Vector make 0 ())) 6))))
(def %cz-initial
  (fn (_)
    ((fn (_ v) ((fn (go l k) (match ((eq? l ()) ()) (#t (do (obj-set! v k (%cz-nth 2 (first l))) (go (rest l) (int+ k 1)))))) %cz-props 1)
               (%cz-make-style v () () () (list 0 0 0 0)))
     (%cz-vec %cz-nprops))))
; The computed value of the property NAME in the style ST.
(def %cz-computed-of (fn (_ st name) (obj-ref (obj-ref st 1) (int+ 1 (%cz-prop-index name)))))
; L with each var() replaced by the custom property it names, from LOOK, or
; its fallback: the tokens, or the symbol invalid.
(def %cz-substitute
  (fn (self l look)
    (match
      ((eq? l ()) ())
      ((match ((eq? (%cz-kind (first l)) (lit function)) (str=? (%cz-lower (%cz-data (first l))) "var")) (#t #f))
        ((fn (_ r)
           (def inner (css-trim ((fn (drop m) (match ((eq? (rest m) ()) ()) (#t (pair (first m) (drop (rest m)))))) (rest (first r)))))
           (def name (match ((match ((eq? inner ()) #f) (#t (eq? (%cz-kind (first inner)) (lit ident)))) (%cz-data (first inner))) (#t ())))
           (def fallback ((fn (go m) (match ((eq? m ()) (lit none)) ((eq? (%cz-kind (first m)) (lit comma)) (css-trim (rest m))) (#t (go (rest m))))) (match ((eq? inner ()) ()) (#t (rest inner)))))
           ((fn (_ got)
              (match ((eq? got (lit invalid)) (lit invalid))
                     (#t ((fn (_ tail) (match ((eq? tail (lit invalid)) (lit invalid)) (#t (%cz-onto (%cz-rev got ()) tail))))
                          (self (rest r) look)))))
            (match ((null? name) (lit invalid))
                   (#t ((fn (_ v) (match ((not (eq? v (lit invalid))) v)
                                         ((eq? fallback (lit none)) (lit invalid))
                                         (#t (self fallback look))))
                        (look name))))))
         (%cz-call l)))
      (#t ((fn (_ tail) (match ((eq? tail (lit invalid)) (lit invalid)) (#t (pair (first l) tail)))) (self (rest l) look))))))
; ND's style from the winners WON and its parent's style PS.
(def %cz-compute
  (fn (_ won ps)
    (def pc (obj-ref ps 1))
    (def wonv (first won))
    (def own-custom ((fn (go l out) (match ((eq? l ()) out)
                                           ((%cz-custom? (first (first l)))
                                             (go (rest l) (pair (pair (first (first l)) (%cz-lh-toks (%cz-nth 2 (first l)))) out)))
                                           (#t (go (rest l) out))))
                     (rest won) ()))
    ; A custom property's tokens, its var()s substituted: the element's own,
    ; else the parent's; invalid for one not set or in a cycle.
    (def resolved ())
    (def look (fn (self name seen)
      (match ((%cz-member? name seen) (lit invalid))
             (#t ((fn (_ done)
                    (match ((not (null? done)) (rest done))
                           (#t ((fn (_ own)
                                  (match ((null? own) ((fn (_ p) (match ((null? p) (lit invalid)) (#t (rest p)))) (%cz-assoc name (obj-ref ps 2))))
                                         (#t ((fn (_ v) (set! resolved (pair (pair name v) resolved)) v)
                                              (%cz-substitute (rest own) (fn (_ n) (self n (pair name seen))))))))
                                (%cz-assoc name own-custom)))))
                  (%cz-assoc name resolved))))))
    (def custom (%cz-onto (%cz-map (fn (_ c) (pair (first c) (look (first c) ()))) own-custom) (obj-ref ps 2)))
    (def custom-look (fn (_ n) ((fn (_ e) (match ((null? e) (lit invalid)) (#t (rest e)))) (%cz-assoc n custom))))
    (def computed (%cz-vec %cz-nprops))
    (def parent-of (fn (_ p) (obj-ref pc (int+ 1 (%cz-prop-index p)))))
    (def own-of (fn (_ p) ((fn (_ v) (match ((null? v) (parent-of p)) (#t v))) (obj-ref computed (int+ 1 (%cz-prop-index p))))))
    ((fn (go l k) (match ((eq? l ()) ()) (#t (do ((fn (_ prop)
        (def name (first prop))
        (def inherit (fn (_) (obj-ref pc k)))
        (def initial (fn (_) (%cz-nth 2 prop)))
        (def default (fn (_) (match ((%cz-nth 1 prop) (inherit)) (#t (initial)))))
        (obj-set! computed k
                  ((fn (_ w)
                     (match
                       ((null? w) (default))
                       (#t ((fn (_ lh)
                             (match
                              ((not (eq? (%cz-lh-ready lh) (lit deferred)))
                                (match ((eq? (%cz-lh-ready lh) (lit invalid)) (default)) (#t (%cz-lh-ready lh))))
                              (#t
                              ((fn (_ toks)
                                 (match
                                   ((eq? toks (lit invalid)) (default))
                                   (#t ((fn (_ kw)
                                          (match ((null? kw) ((fn (_ v) (match ((eq? v (lit invalid)) (default)) (#t v)))
                                                              (%cz-value name (%cz-lh-short lh) toks (fn (_ p) (match ((str=? p "color") (match ((str=? name "color") (parent-of p)) (#t (own-of p)))) (#t (parent-of p)))))))
                                                 ((str=? kw "inherit") (inherit))
                                                 ((str=? kw "initial") (initial))
                                                 ((%cz-member? kw %cz-keywords) (default))
                                                 (#t ((fn (_ v) (match ((eq? v (lit invalid)) (default)) (#t v)))
                                                      (%cz-value name (%cz-lh-short lh) toks (fn (_ p) (match ((str=? p "color") (match ((str=? name "color") (parent-of p)) (#t (own-of p)))) (#t (parent-of p)))))))))
                                        (%cz-ident1 toks)))))
                               (match ((%cz-var? (%cz-lh-toks lh)) (%cz-substitute (%cz-lh-toks lh) custom-look)) (#t (%cz-lh-toks lh)))))))
                            (%cz-nth 2 w)))))
                   (obj-ref wonv k))))
       (first l)) (go (rest l) (int+ k 1))))))
     %cz-props 1)
    (def others ((fn (go l out) (match ((eq? l ()) out)
                                       ((%cz-custom? (first (first l))) (go (rest l) out))
                                       (#t (go (rest l) (pair (pair (first (first l)) (%cz-lh-text (%cz-nth 2 (first l)))) out)))))
                 (rest won) ()))
    (def own (fn (_ p) (obj-ref computed (int+ 1 (%cz-prop-index p)))))
    (%cz-make-style computed custom others
                    ((fn (go l out) (match ((eq? l ()) out) ((%cz-member? (first l) out) (go (rest l) out)) (#t (go (rest l) (pair (first l) out)))))
                     (own "text-decoration-line") (obj-ref ps 4))
                    ((fn (_ bg) (match ((int= (%cz-nth 3 bg) 0) (obj-ref ps 5)) (#t bg))) (own "background-color")))))
; Every element of TREE styled from SHEETS, the browser's first.
(def %cz-style-tree!
  (fn (_ tree sheets)
    (def index (%cz-index sheets))
    (def above (%cz-table-init! (%cz-table)))
    (def count 0)
    ((fn (self nd ps)
       (match ((eq? (dom-kind nd) (lit element))
                ((fn (_ st)
                   (dom-style! nd st)
                   (set! count (int+ count 1))
                   (match ((int= (int& count 1023) 0) (heap-collect)) (#t ()))
                   ((fn (_ keys)
                      (%cz-each (fn (_ k) (%cz-bump! above k 1)) keys)
                      (%cz-each (fn (_ k) (self k st)) (dom-kids nd))
                      (%cz-each (fn (_ k) (%cz-bump! above k -1)) keys))
                    (%cz-keys-of nd)))
                 (%cz-compute (%cz-cascade index above nd) ps)))
              ((eq? (dom-kind nd) (lit document)) (%cz-each (fn (_ k) (self k ps)) (dom-kids nd)))
              (#t ())))
     tree (%cz-initial))
    tree))
(def %cz-sheets-of
  (fn (_ sheets) (pair (pair 0 (rest (%cz-ua-sheet))) (%cz-map (fn (_ sh) (pair 1 (rest sh))) sheets))))

; --- the page's sheets -----------------------------------------------------
(def %cz-media-attr? (fn (_ nd) ((fn (_ m) (match ((null? m) #t) (#t (%cz-media? (css-tokens m))))) (dom-attr "media" nd))))
(def %cz-rel-words (fn (_ nd) ((fn (_ r) (match ((null? r) ()) (#t (%cz-map %cz-lower (%cz-words r))))) (dom-attr "rel" nd))))
(def %cz-page-sheets
  (fn (_ tree fetch)
    (def out ())
    (Dom walk
      (fn (_ nd)
        (match
          ((not (eq? (dom-kind nd) (lit element))) ())
          ((match ((str=? (dom-name nd) "style") (%cz-media-attr? nd)) (#t #f)) (set! out (pair (%cz-parse (Dom text nd)) out)))
          ((match ((str=? (dom-name nd) "link") (match ((%cz-member? "stylesheet" (%cz-rel-words nd)) (not (%cz-member? "alternate" (%cz-rel-words nd)))) (#t #f))) (#t #f))
            (match ((null? fetch) ()) ((null? (dom-attr "href" nd)) ()) ((not (%cz-media-attr? nd)) ())
                   (#t ((fn (_ t) (match ((null? t) ()) (#t (set! out (pair (%cz-parse t) out))))) (fetch (dom-attr "href" nd))))))
          (#t ())))
      tree)
    (%cz-rev out ())))

; --- the terminal ----------------------------------------------------------
; An sRGB colour as the nearest of the xterm 256 colours 16-255: the
; 6x6x6 cube, whose levels are 0, 95, 135, 175, 215 and 255, and the 24
; greys from 8 by tens, as xterm's 256colres.pl makes them.  0-15 are left
; out, a terminal setting their colours as it likes.
(def %cz-level6 (fn (_ v) (match ((int< v 48) 0) ((int< v 115) 1) (#t (int/ (int- v 35) 40)))))
(def %cz-level-value (fn (_ i) (match ((int= i 0) 0) (#t (int+ 55 (int* 40 i))))))
(def %cz-sq (fn (_ x) (int* x x)))
(def %cz-dist (fn (_ r g b r2 g2 b2) (int+ (%cz-sq (int- r r2)) (int+ (%cz-sq (int- g g2)) (%cz-sq (int- b b2))))))
(def css-terminal-colour
  (fn (_ c)
    (def r (first c)) (def g (%cz-nth 1 c)) (def b (%cz-nth 2 c))
    (def ri (%cz-level6 r)) (def gi (%cz-level6 g)) (def bi (%cz-level6 b))
    (def cube (int+ 16 (int+ (int* 36 ri) (int+ (int* 6 gi) bi))))
    (def cd (%cz-dist r g b (%cz-level-value ri) (%cz-level-value gi) (%cz-level-value bi)))
    (def avg (int/ (int+ r (int+ g b)) 3))
    (def gi2 (match ((int< avg 8) 0) ((int< 238 avg) 23) (#t (int/ (int- avg 3) 10))))
    (def gv (int+ 8 (int* 10 gi2)))
    (match ((int< (%cz-dist r g b gv gv gv) cd) (int+ 232 gi2)) (#t cube))))
(def %cz-same-colour? (fn (_ a b) (match ((int= (first a) (first b)) (match ((int= (%cz-nth 1 a) (%cz-nth 1 b)) (int= (%cz-nth 2 a) (%cz-nth 2 b))) (#t #f))) (#t #f))))
; ND's style as a terminal cell's, against the page's text colour FG and
; background BG: a colour the page's own is the terminal's own.
(def %cz-cell
  (fn (_ st fg bg)
    (def get (fn (_ p) (%cz-computed-of st p)))
    (def decor (obj-ref st 4))
    (def attrs (%cz-onto (match ((int< (get "font-weight") 600) ()) (#t (list (lit bold))))
                 (%cz-onto (match ((%cz-member? (get "font-style") (list "italic" "oblique")) (list (lit italic))) (#t ()))
                   (%cz-onto (match ((%cz-member? "underline" decor) (list (lit underline))) (#t ()))
                     (match ((%cz-member? "line-through" decor) (list (lit strike))) (#t ()))))))
    (def c (get "color"))
    (def b (obj-ref st 5))
    (Style make attrs
           (match ((int= (%cz-nth 3 c) 0) ()) ((%cz-same-colour? c fg) ()) (#t (css-terminal-colour c)))
           (match ((int= (%cz-nth 3 b) 0) ()) ((%cz-same-colour? b bg) ()) (#t (css-terminal-colour b))))))
(def %cz-hidden?
  (fn (_ st) ((fn (_ get) (match ((str=? (get "display") "none") #t) (#t (not (str=? (get "visibility") "visible")))))
              (fn (_ p) (%cz-computed-of st p)))))
; The page's own text colour and background: the body's, else the html
; element's.
(def %cz-base
  (fn (_ tree)
    (def body (first ((fn (_ l) (match ((eq? l ()) (list ())) (#t l))) (Dom by-tag "body" tree))))
    (def html (first ((fn (_ l) (match ((eq? l ()) (list ())) (#t l))) (Dom by-tag "html" tree))))
    (def st (match ((null? body) (match ((null? html) ()) (#t (dom-style html)))) (#t (dom-style body))))
    (match ((null? st) (pair (list 0 0 0 255) (list 0 0 0 0)))
           (#t (pair (%cz-computed-of st "color") (obj-ref st 5))))))

(def-class Css ()
  (doc "CSS: `(Css parse text)` reads a style sheet; `(Css style! tree sheets)`
        works out every element's style; `(Css computed node)` and
        `(Css value name node)` read one; `(Css page text fetch)` lays a page
        out with its styles."
    (example "(do (import x/codec/html) (def t (Html tree \"<p class=x>a</p>\")) (Css style! t (list (Css parse \".x { color: red }\"))) (Css value \"color\" (first (Dom children t))))" "(255 0 0 255)")
    (see parse) (see style!) (see page))
  (static
    (method parse (self (param text STRING "A style sheet"))
      (doc "Read a style sheet: its style rules, an `@media` rule's for a screen,
            an `@layer` block's, in order.

            A rule whose selectors are not all read here is dropped, as is a
            declaration of a property computed here whose value is not one it
            takes."
        (returns LIST "The sheet")
        (example "(List length (rest (Css parse \"p { color: red } @media print { p { color: blue } } @media screen { a { color: green } }\")))" "2"))
      (%cz-parse text))
    (method colour (self (param text STRING "A CSS colour"))
      (doc "A colour as `(R G B A)`, each 0-255: a name, `transparent`, `#hex`,
            `rgb()` or `rgba()`, `hsl()` or `hsla()`; nil for anything else."
        (returns ANY "`(R G B A)`, or nil")
        (example "(list (Css colour \"rebeccapurple\") (Css colour \"#f008\") (Css colour \"rgb(255 0 0 / 50%)\") (Css colour \"hsl(120deg 100% 25%)\"))" "((102 51 153 255) (255 0 0 136) (255 0 0 128) (0 128 0 255))"))
      ((fn (_ c) (match ((eq? c (lit currentcolor)) ()) (#t c))) (css-colour (css-tokens text))))
    (method media? (self (param text STRING "A media query list"))
      (doc "Whether a media query list holds on a terminal's screen: a type of
            `all` or `screen`, or `not` of another, asked for with no feature."
        (returns BOOL "Whether it holds")
        (example "(list (Css media? \"screen\") (Css media? \"print\") (Css media? \"not print\") (Css media? \"screen and (min-width: 40em)\"))" "(#t #f #t #f)"))
      (%cz-media? (css-tokens text)))
    (method sheets (self (param tree ANY "An `(Html tree)`")
                         (param fetch ANY "`(fetch href)` -> a linked sheet's text, or
                                           nil; nil to follow no link"))
      (doc "A page's own sheets in the order they are in it: each `<style>`
            element's text, and each sheet a `<link rel=stylesheet>` names that
            FETCH answers, a `media` attribute that does not hold on a screen
            leaving one out, as does an `alternate` rel."
        (returns LIST "The sheets")
        (example "(do (import x/codec/html) (List length (Css sheets (Html tree \"<style>p{}</style><style media=print>a{}</style><link rel=stylesheet href=s.css>\") (fn (_ h) \"b{}\"))))" "2"))
      (%cz-page-sheets tree fetch))
    (method style! (self (param tree ANY "An `(Html tree)`")
                         (param sheets LIST "Sheets, as `(Css parse)` reads them, in order"))
      (doc "Work out the style of every element of TREE, from the browser's own
            sheet, SHEETS and each element's `style` attribute, and keep it with
            the element.  Answers TREE."
        (returns ANY "TREE")
        (example "(do (import x/codec/html) (def t (Html tree \"<div style='color: blue'><b>x</b></div>\")) (Css style! t ()) (Css computed (first (Dom by-tag \"b\" t))))" "((\"display\" . \"inline\") (\"visibility\" . \"visible\") (\"color\" 0 0 255 255) (\"background-color\" 0 0 0 0) (\"font-weight\" . 700) (\"font-style\" . \"normal\") (\"text-decoration-line\") (\"white-space\" . \"normal\") (\"text-transform\" . \"none\"))"))
      (%cz-style-tree! tree (%cz-sheets-of sheets)))
    (method computed (self (param node ANY "An element styled by (Css style!)"))
      (doc "An element's computed properties: `display`, `visibility`, `color`,
            `background-color`, `font-weight`, `font-style`,
            `text-decoration-line`, `white-space` and `text-transform`, each
            `(NAME . VALUE)`; a colour `(R G B A)`, a weight a number,
            decorations a list.  nil for a node not styled."
        (returns LIST "The properties")
        (example "(do (import x/codec/html) (def t (Html tree \"<h1>x</h1>\")) (Css style! t ()) (rest (List ref 4 (Css computed (first (Dom by-tag \"h1\" t))))))" "700"))
      ((fn (_ st) (match ((null? st) ()) (#t (%cz-map (fn (_ p) (pair (first p) (%cz-computed-of st (first p)))) %cz-props)))) (dom-style node)))
    (method value (self (param name STRING "A property name")
                        (param node ANY "An element styled by `(Css style!)`"))
      (doc "An element's value of the property NAME: computed for a property
            computed here, a custom property's tokens' text as written, its
            `var()`s substituted, and any other property's winning value as
            written; nil for one not set."
        (returns ANY "The value, or nil")
        (example "(do (import x/codec/html) (def t (Html tree \"<p>x</p>\")) (Css style! t (list (Css parse \":root { --gap: 2em } p { margin: var(--gap) 0 }\"))) (list (Css value \"margin\" (first (Dom by-tag \"p\" t))) (Css value \"--gap\" (first (Dom by-tag \"p\" t)))))" "(\"var(--gap) 0\" \"2em\")"))
      ((fn (_ st)
         (match ((null? st) ())
                ((not (null? (%cz-prop name))) (%cz-computed-of st name))
                ((%cz-custom? name)
                  ((fn (_ e) (match ((null? e) ()) ((eq? (rest e) (lit invalid)) ()) (#t (%cz-spell (rest e))))) (%cz-assoc name (obj-ref st 2))))
                (#t ((fn (_ e) (match ((null? e) ()) (#t (rest e)))) (%cz-assoc name (obj-ref st 3))))))
       (dom-style node)))
    (method page (self (param text STRING "HTML text")
                       (param fetch ANY "`(fetch href)` -> a linked sheet's text, or nil;
                                         nil to follow no link"))
      (doc "A page laid out with its styles: `(TREE . BLOCKS)`, TREE its
            `(Html tree)` styled and BLOCKS what `(Html parse)` answers, but that
            an element whose `display` is `none` or that is not visible is left
            out, and inlines whose colour, background, weight, style or decoration
            differ from the page's own are in a `(styled STYLE INLINES)`, STYLE a
            terminal cell's (`x/tui/style`).

            The page's own colours, the body's, are the terminal's."
        (returns PAIR "`(TREE . BLOCKS)`")
        (example "(rest (Css page \"<style>.n { display: none } em { color: red }</style><p>a <span class=n>b</span><em>c</em></p>\" ()))" "(('paragraph (\"a \" ('styled 50436 (('emph (\"c\")))))))"))
      (import x/codec/html html-styled)
      (html-styled text (fn (_ tree) (%cz-page-style tree fetch))))
    (method blocks (self (param tree ANY "An `(Html tree)`")
                         (param fetch ANY "`(fetch href)` -> a linked sheet's text, or
                                           nil; nil to follow no link"))
      (doc "A tree's blocks laid out with its styles, as `(Css page)` answers them
            for a page: TREE styled again from its own `<style>` elements and the
            sheets it links, as it stands.

            A tree changed after the parse, as a page's script changes it, is
            drawn this way."
        (returns LIST "The blocks")
        (example "(do (import x/codec/html) (def t (Html tree \"<style>.n { display: none }</style><p>a <span id=s>b</span></p>\")) (Dom attr! \"class\" \"n\" (Dom by-id \"s\" t)) (Css blocks t ()))" "(('paragraph (\"a\")))"))
      (import x/codec/html html-styled-tree)
      (html-styled-tree tree (fn (_ tr) (%cz-page-style tr fetch))))))
; TREE styled from its page's sheets, FETCH reading those it links, and
; the function from an element to its terminal style that (Css page)
; draws it in.
(def %cz-page-style
  (fn (_ tree fetch)
    (import x/tui/style)
    (%cz-style-tree! tree (%cz-sheets-of (%cz-page-sheets tree fetch)))
    ((fn (_ base)
       (fn (_ nd)
         ((fn (_ st) (match ((null? st) 0) ((%cz-hidden? st) (lit hidden)) (#t (%cz-cell st (first base) (rest base)))))
          (dom-style nd))))
     (%cz-base tree))))
; Tokens spelt back as text, white space as one space.
(def %cz-spell
  (fn (_ l)
    (%str-concat
      (%cz-map (fn (_ t)
                 (match ((eq? (%cz-kind t) (lit ws)) " ")
                        ((eq? (%cz-kind t) (lit dimension)) (%str-concat (list (%cz-data t) (%cz-nth 4 t))))
                        ((eq? (%cz-kind t) (lit percentage)) (%str-concat (list (%cz-data t) "%")))
                        ((eq? (%cz-kind t) (lit function)) (%str-concat (list (%cz-data t) "(")))
                        ((eq? (%cz-kind t) (lit at)) (%str-concat (list "@" (%cz-data t))))
                        ((eq? (%cz-kind t) (lit hash)) (%str-concat (list "#" (%cz-data t))))
                        ((eq? (%cz-kind t) (lit string)) (%str-concat (list "\"" (%cz-data t) "\"")))
                        ((eq? (%cz-kind t) (lit url)) (%str-concat (list "url(" (%cz-data t) ")")))
                        ((eq? (%cz-kind t) (lit colon)) ":") ((eq? (%cz-kind t) (lit semicolon)) ";") ((eq? (%cz-kind t) (lit comma)) ",")
                        ((eq? (%cz-kind t) (lit lparen)) "(") ((eq? (%cz-kind t) (lit rparen)) ")")
                        ((eq? (%cz-kind t) (lit lbracket)) "[") ((eq? (%cz-kind t) (lit rbracket)) "]")
                        ((eq? (%cz-kind t) (lit lbrace)) "{") ((eq? (%cz-kind t) (lit rbrace)) "}")
                        ((eq? (%cz-kind t) (lit cdo)) "<!--") ((eq? (%cz-kind t) (lit cdc)) "-->")
                        ((null? (rest (rest (rest t)))) "")
                        (#t (%cz-data t))))
               l))))

(doc (provide x/codec/css Css css-colour css-terminal-colour)
  (example "(Css colour \"teal\")" "(0 128 128 255)")
  "Css: style sheets read, every element's style worked out, and a page laid
   out with its styles; `css-colour` reads a colour's tokens,
   `css-terminal-colour` gives an sRGB colour's nearest terminal colour.")
