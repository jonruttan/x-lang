; tui/cells.x -- Cells: a layout (x/codec/layout) on a terminal's screen.
;
; (Cells surface) is the surface a terminal lays a document out on: a unit
; is a cell, a line is a row, text is as wide as x/tui/width counts it, and
; every font is the terminal's own.  A first heading is bold and
; underlined, the others bold, as x/tui/page sets them.
;
; (Cells draw) puts the part of a layout in view on a screen (x/tui/screen):
; a line's runs at their cells, a rule down as │ a row, a rule across as ─ a
; cell, and ┼ where one crosses the other, the rules dim.  Text past the
; screen's right edge is clipped.  A picture is not drawn: the surface
; answers no picture's size, so a layout made on it holds none.

(module x/tui/cells)
(import x/type/class)
(import x/codec/layout Layout layout-lines-in layout-rules)
(import x/tui/width text-width text-fit)
(import x/tui/style)
(import x/tui/screen Screen screen-put! screen-fill!)

(import x/core/doors int+ int- int< int= int|)

(def %ce-h1 (Style make (lit (bold underline)) () ()))
(def %ce-h2 (Style make (lit (bold)) () ()))
(def %ce-dim (Style make (lit (dim)) () ()))
(def %ce-reverse (Style make (lit (reverse)) () ()))
(def %ce-surface
  (Layout surface
    (fn (_ style level mono) 0)
    (fn (_ text font) (text-width text))
    (fn (_ text limit font) (text-fit text 0 limit))
    (fn (_ font) 1)
    (fn (_ font) 1)
    ()
    (fn (_ level) (match ((int= level 1) %ce-h1) (#t %ce-h2)))))

(def %ce-2nd (fn (_ l) (first (rest l))))
(def %ce-3rd (fn (_ l) (first (rest (rest l)))))
(def %ce-4th (fn (_ l) (first (rest (rest (rest l))))))
(def %ce-5th (fn (_ l) (first (rest (rest (rest (rest l)))))))
(def %ce-6th (fn (_ l) (first (rest (rest (rest (rest (rest l))))))))
(def %ce-each (fn (self f l) (match ((eq? l ()) ()) (#t (do (f (first l)) (self f (rest l)))))))
(def %ce-max (fn (_ a b) (match ((int< a b) b) (#t a))))
(def %ce-min (fn (_ a b) (match ((int< a b) a) (#t b))))
; Whether a rule across among RULES covers the cell at X and Y.
(def %ce-crossed?
  (fn (self rules x y)
    (match ((eq? rules ()) #f)
           (#t ((fn (_ r)
                  (match ((match ((eq? (first r) (lit h))
                                   (match ((int= (%ce-3rd r) y)
                                            (match ((int< x (%ce-2nd r)) #f) (#t (int< x (int+ (%ce-2nd r) (%ce-4th r))))))
                                          (#t #f)))
                                 (#t #f))
                           #t)
                         (#t (self (rest rules) x y))))
                (first rules))))))
(def %ce-draw
  (fn (_ layout screen row0 rows top selected)
    (def cols (Screen cols screen))
    (def rules (layout-rules layout))
    (def in? (fn (_ y) (match ((int< y top) #f) (#t (int< y (int+ top rows))))))
    ((fn (go r) (match ((int< r rows) (do (screen-fill! screen (int+ row0 r) 0 cols 0) (go (int+ r 1)))) (#t ()))) 0)
    (%ce-each
      (fn (_ line)
        (match ((in? (first line))
                 (%ce-each
                   (fn (_ run)
                     (match ((str? (%ce-3rd run))
                              (screen-put! screen (int+ row0 (int- (first line) top)) (int+ (%ce-2nd line) (first run)) (%ce-3rd run)
                                (match ((match ((eq? selected ()) #f) ((eq? (%ce-6th run) ()) #f) (#t (int= (%ce-6th run) selected)))
                                         (int| (%ce-5th run) %ce-reverse))
                                       (#t (%ce-5th run)))))
                            (#t ())))
                   (%ce-5th line)))
               (#t ())))
      (layout-lines-in layout top rows))
    ; Rules across first, so one down finds where it crosses them.
    (%ce-each
      (fn (_ r)
        (match ((match ((eq? (first r) (lit h)) (in? (%ce-3rd r))) (#t #f))
                 ((fn (go x)
                    (match ((int< x (int+ (%ce-2nd r) (%ce-4th r)))
                             (do (screen-put! screen (int+ row0 (int- (%ce-3rd r) top)) x "─" %ce-dim) (go (int+ x 1))))
                           (#t ())))
                  (%ce-2nd r)))
               (#t ())))
      rules)
    (%ce-each
      (fn (_ r)
        (match ((eq? (first r) (lit v))
                 ((fn (go y end)
                    (match ((int< y end)
                             (do (screen-put! screen (int+ row0 (int- y top)) (%ce-2nd r)
                                              (match ((%ce-crossed? rules (%ce-2nd r) y) "┼") (#t "│")) %ce-dim)
                                 (go (int+ y 1) end)))
                           (#t ())))
                  (%ce-max (%ce-3rd r) top) (%ce-min (int+ (%ce-3rd r) (%ce-5th r)) (int+ top rows))))
               (#t ())))
      rules)
    ()))

(def-class Cells ()
  (doc "A layout (x/codec/layout) on a terminal: the surface a document is laid out on for one, a unit a cell, and the layout drawn on a screen."
    (example "(do (import x/codec/layout) (import x/codec/markdown) (def s (Screen make 1 8)) (Cells draw (Layout make (Markdown parse \"> hi\") 8 (Cells surface)) s 0 1 0 ()) (Screen row-text s 0))" "\"│ hi    \"")
    (see surface) (see draw))
  (static
    (method surface (self)
      (doc "The terminal's surface: a cell a unit, a row a line, text as wide as x/tui/width counts it."
        (returns VECTOR "The surface")
        (example "(do (import x/codec/layout) (Layout width (Layout make () 9 (Cells surface))))" "9"))
      %ce-surface)
    (method draw (self (param layout VECTOR "A layout made on (Cells surface)") (param screen VECTOR "A screen (x/tui/screen)")
                       (param row INTEGER "The first row to draw on") (param rows INTEGER "Rows to draw")
                       (param top INTEGER "The layout's Y on the first row") (param selected ANY "The link shown selected, or nil"))
      (doc "Draw LAYOUT from TOP down on ROWS rows of SCREEN from ROW: its runs, its rules as box-drawing characters, link SELECTED reversed; rows past its end blank."
        (returns ANY "nil")
        (example "(do (import x/codec/layout) (import x/codec/markdown) (def s (Screen make 3 9)) (Cells draw (Layout make (Markdown parse \"|a|b|\\n|-|-|\\n|c|d|\") 9 (Cells surface)) s 0 3 0 ()) (list (Screen row-text s 0) (Screen row-text s 1) (Screen row-text s 2)))" "(\"a │ b    \" \"──┼──    \" \"c │ d    \")"))
      (%ce-draw layout screen row rows top selected))))

(provide x/tui/cells Cells)
