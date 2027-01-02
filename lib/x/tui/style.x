; tui/style.x -- a terminal cell's style as one integer, and its SGR.
;
; A style is an integer: the attributes in bits 0-5 (bold 1, dim 2, italic
; 4, underline 8, reverse 16, strike 32), the foreground colour plus one in
; bits 8-16 and the background's in bits 17-25, 0 for the terminal's own.
; A colour is 0-255: 0-7 the ANSI colours, 8-15 their bright forms, the
; rest the 256-colour cube and greys.  0 is the plain style.

(module x/tui/style)
(import x/type/class)

(import x/core/doors int& int* int+ int- int/ int< int<< int>> int|)
(def %st-cvt (prim-ref (lit convert) (lit to)))
(def %st-string (Type named STRING))
(def %st-num (fn (_ n) (%st-cvt n %st-string 10)))

(def %st-attrs
  (list (pair (lit bold) 1) (pair (lit dim) 2) (pair (lit italic) 4)
        (pair (lit underline) 8) (pair (lit reverse) 16) (pair (lit strike) 32)))
; The SGR parameter of each attribute bit, in bit order.
(def %st-codes (list "1" "2" "3" "4" "7" "9"))
(def %st-bit
  (fn (self name l)
    (match ((eq? l ()) (Err raise (lit value) "Style: no such attribute" name))
           ((eq? (first (first l)) name) (rest (first l)))
           (#t (self name (rest l))))))
(def %st-colour
  (fn (_ c)
    (match ((eq? c ()) 0)
           ((match ((int< c 0) #t) ((int< 255 c) #t) (#t #f))
             (Err raise (lit value) "Style: a colour is 0 to 255" c))
           (#t (int+ c 1)))))
; The 6x6x6 cube's levels are 0, 95, 135, 175, 215 and 255: the nearest
; level's index to a value, and an index's level.
(def %st-level (fn (_ v) (match ((int< v 48) 0) ((int< v 115) 1) (#t (int/ (int- v 35) 40)))))
(def %st-level-value (fn (_ i) (match ((= i 0) 0) (#t (int+ 55 (int* 40 i))))))
(def %st-square (fn (_ x) (int* x x)))
(def %st-distance
  (fn (_ r g b r2 g2 b2)
    (int+ (%st-square (int- r r2)) (int+ (%st-square (int- g g2)) (%st-square (int- b b2))))))
; The nearest of colours 16-255, the cube and the 24 greys from 8 by tens, to
; C, a list starting RED GREEN BLUE, each 0-255.  0-15 are left out, a
; terminal setting those as it likes.  A plain function: a picture asks it
; once a pixel.
(def style-nearest
  (fn (_ c)
    (def r (first c)) (def g (first (rest c))) (def b (first (rest (rest c))))
    (def ri (%st-level r)) (def gi (%st-level g)) (def bi (%st-level b))
    (def mean (int/ (int+ r (int+ g b)) 3))
    (def step (match ((int< mean 8) 0) ((int< 238 mean) 23) (#t (int/ (int- mean 3) 10))))
    (def grey (int+ 8 (int* 10 step)))
    (match ((int< (%st-distance r g b grey grey grey)
                  (%st-distance r g b (%st-level-value ri) (%st-level-value gi) (%st-level-value bi)))
             (int+ 232 step))
           (#t (int+ 16 (int+ (int* 36 ri) (int+ (int* 6 gi) bi)))))))
; The SGR parameters for colour field F (colour plus one, 0 for none): BASE
; for 0-7, BRIGHT for 8-15, EXTENDED;5;N past them.
(def %st-colour-codes
  (fn (_ f base bright extended out)
    (match ((= f 0) out)
           ((int< f 9) (pair (%st-num (int+ base (int+ f -1))) out))
           ((int< f 17) (pair (%st-num (int+ bright (int+ f -9))) out))
           (#t (pair (%str-concat (list extended ";5;" (%st-num (int+ f -1)))) out)))))
(def %st-attr-codes
  (fn (self bits codes out)
    (match ((eq? codes ()) out)
           ((= (int& bits 1) 1) (self (int>> bits 1) (rest codes) (pair (first codes) out)))
           (#t (self (int>> bits 1) (rest codes) out)))))
; Each parameter after a ;, then the m.
(def %st-join
  (fn (self ps)
    (match ((eq? ps ()) (list "m")) (#t (pair ";" (pair (first ps) (self (rest ps))))))))
; The SGR sequence that sets S from the plain style.
(def style-sgr
  (fn (_ s)
    (def ps (%reverse
              (%st-colour-codes (int& (int>> s 17) 511) 40 100 "48"
                (%st-colour-codes (int& (int>> s 8) 511) 30 90 "38"
                  (%st-attr-codes (int& s 63) %st-codes ())))))
    (%str-concat (pair "\x1b[0" (%st-join ps)))))

(def-class Style ()
  (doc "Terminal styles as integers: attributes and colours packed in one word, and the SGR escape that sets one."
    (example "(Style sgr (Style make '(bold underline) 4 ()))" "\"\\x1b[0;1;4;34m\"")
    (see make) (see sgr))
  (static
    (method make (self (param attrs LIST "Attribute names: bold, dim, italic, underline, reverse, strike")
                       (param fg ANY "Foreground colour 0-255, or nil for the terminal's")
                       (param bg ANY "Background colour 0-255, or nil for the terminal's"))
      (doc "A style with ATTRS set and the colours FG and BG."
        (returns INTEGER "The style")
        (example "(Style make '(italic) () ())" "4")
        (example "(Style make () 1 ())" "512"))
      (int| (int| (%fold (fn (_ acc a) (int| acc (%st-bit a %st-attrs))) 0 attrs)
                      (int<< (%st-colour fg) 8))
              (int<< (%st-colour bg) 17)))
    (method with (self (param style INTEGER "A style") (param attrs LIST "Attribute names to add"))
      (doc "STYLE with ATTRS set as well."
        (returns INTEGER "The style")
        (example "(Style with (Style make '(bold) () ()) '(reverse))" "17"))
      (int| style (self make attrs () ())))
    (method has? (self (param style INTEGER "A style") (param attr SYMBOL "An attribute name"))
      (doc "Whether STYLE has the attribute ATTR."
        (returns BOOL "#t or #f")
        (example "(Style has? 9 'underline)" "#t"))
      (not (= (int& style (%st-bit attr %st-attrs)) 0)))
    (method fg (self (param style INTEGER "A style"))
      (doc "STYLE's foreground colour, or nil for the terminal's."
        (returns ANY "0-255 or nil")
        (example "(Style fg (Style make () 12 ()))" "12"))
      ((fn (_ f) (match ((= f 0) ()) (#t (- f 1)))) (int& (int>> style 8) 511)))
    (method bg (self (param style INTEGER "A style"))
      (doc "STYLE's background colour, or nil for the terminal's."
        (returns ANY "0-255 or nil")
        (example "(Style bg (Style make () () 200))" "200"))
      ((fn (_ f) (match ((= f 0) ()) (#t (- f 1)))) (int& (int>> style 17) 511)))
    (method nearest (self (param colour LIST "RED, GREEN and BLUE, each 0-255"))
      (doc "The colour 16-255 nearest an exact one, for a terminal of 256 colours. 0-15 are never answered: each terminal sets those as it likes."
        (returns INTEGER "16-255")
        (example "(Style nearest (list 255 0 0))" "196")
        (example "(Style nearest (list 128 128 128))" "244"))
      (style-nearest colour))
    (method sgr (self (param style INTEGER "A style"))
      (doc "The escape sequence that sets STYLE: it resets first, so it does not depend on the style before it."
        (returns STRING "ESC [ 0 ; ... m")
        (example "(Style sgr 0)" "\"\\x1b[0m\"")
        (example "(Style sgr (Style make '(dim) 9 200))" "\"\\x1b[0;2;91;48;5;200m\""))
      (style-sgr style))))

(provide x/tui/style Style style-sgr style-nearest)
