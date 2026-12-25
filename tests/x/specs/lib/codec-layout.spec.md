# Layout: a document laid out on any surface
# @weight 1

(Layout make) lays a document out in a surface's own units.  The surface
these cases measure with is made up, so every place can be worked out by
hand: running text is font 0, 10 units a byte, in a line 20 high with its
baseline 15 down; bold is font 1, 12 a byte, the same line; code is font 2,
8 a byte, 18 high and 14 down; a heading is font 3, 20 a byte, 40 high and
30 down.  The picture p.png is 300 by 100, and no other has a size.

## lines and runs

### a paragraph's words and the space between them, each a run at its place

```x
(do (import x/codec/layout) (import x/codec/markdown) (import x/tui/style)
  (def lsf (Layout surface (fn (_ s l m) (if m 2 (if (> l 0) 3 (if (Style has? s 'bold) 1 0)))) (fn (_ t f) (* (List ref f '(10 12 8 20)) (Str8 length t))) () (fn (_ f) (List ref f '(20 20 18 40))) (fn (_ f) (List ref f '(15 15 14 30))) (fn (_ d) (if (str=? d "p.png") (pair 300 100) ())) ()))
  (Layout lines-in (Layout make (Markdown parse "ab cd") 100 lsf) 0 20))
```
---
    ((0 0 20 15 ((0 20 "ab" 0 0 ()) (20 10 " " 0 0 ()) (30 20 "cd" 0 0 ()))))

### a word that does not fit after what is on the line starts the next

```x
(do (import x/codec/layout) (import x/codec/markdown) (import x/tui/style)
  (def lsf (Layout surface (fn (_ s l m) (if m 2 (if (> l 0) 3 (if (Style has? s 'bold) 1 0)))) (fn (_ t f) (* (List ref f '(10 12 8 20)) (Str8 length t))) () (fn (_ f) (List ref f '(20 20 18 40))) (fn (_ f) (List ref f '(15 15 14 30))) (fn (_ d) (if (str=? d "p.png") (pair 300 100) ())) ()))
  (def l (Layout make (Markdown parse "ab cd ef") 50 lsf))
  (list (Layout height l) (Layout lines-in l 20 20)))
```
---
    (40 ((20 0 20 15 ((0 20 "ef" 0 0 ())))))

### a word wider than the layout is broken where it runs out, found with the surface's width when it gives no fit

```x
(do (import x/codec/layout) (import x/codec/markdown) (import x/tui/style)
  (def lsf (Layout surface (fn (_ s l m) (if m 2 (if (> l 0) 3 (if (Style has? s 'bold) 1 0)))) (fn (_ t f) (* (List ref f '(10 12 8 20)) (Str8 length t))) () (fn (_ f) (List ref f '(20 20 18 40))) (fn (_ f) (List ref f '(15 15 14 30))) (fn (_ d) (if (str=? d "p.png") (pair 300 100) ())) ()))
  (Layout lines-in (Layout make (Markdown parse "abcdefgh") 30 lsf) 0 60))
```
---
    ((0 0 20 15 ((0 30 "abc" 0 0 ()))) (20 0 20 15 ((0 30 "def" 0 0 ()))) (40 0 20 15 ((0 20 "gh" 0 0 ()))))

### each run in the font its style asks for; the line as high as its highest font

```x
(do (import x/codec/layout) (import x/codec/markdown) (import x/tui/style)
  (def lsf (Layout surface (fn (_ s l m) (if m 2 (if (> l 0) 3 (if (Style has? s 'bold) 1 0)))) (fn (_ t f) (* (List ref f '(10 12 8 20)) (Str8 length t))) () (fn (_ f) (List ref f '(20 20 18 40))) (fn (_ f) (List ref f '(15 15 14 30))) (fn (_ d) (if (str=? d "p.png") (pair 300 100) ())) ()))
  (Layout lines-in (Layout make (Markdown parse "a **b** `c`") 100 lsf) 0 20))
```
---
    ((0 0 20 15 ((0 10 "a" 0 0 ()) (10 10 " " 0 0 ()) (20 12 "b" 1 1 ()) (32 10 " " 0 0 ()) (42 8 "c" 2 1792 ()))))

### a heading in its level's font, bold with no heading style given; a line of running text between two blocks

```x
(do (import x/codec/layout) (import x/codec/markdown) (import x/tui/style)
  (def lsf (Layout surface (fn (_ s l m) (if m 2 (if (> l 0) 3 (if (Style has? s 'bold) 1 0)))) (fn (_ t f) (* (List ref f '(10 12 8 20)) (Str8 length t))) () (fn (_ f) (List ref f '(20 20 18 40))) (fn (_ f) (List ref f '(15 15 14 30))) (fn (_ d) (if (str=? d "p.png") (pair 300 100) ())) ()))
  (def l (Layout make (Markdown parse "# Hi\n\nyo") 100 lsf))
  (list (Layout height l) (Layout lines-in l 0 80)))
```
---
    (80 ((0 0 40 30 ((0 40 "Hi" 3 1 ()))) (60 0 20 15 ((0 20 "yo" 0 0 ())))))

### the lines in a part of the layout: one any of which is in it

```x
(do (import x/codec/layout) (import x/codec/markdown) (import x/tui/style)
  (def lsf (Layout surface (fn (_ s l m) (if m 2 (if (> l 0) 3 (if (Style has? s 'bold) 1 0)))) (fn (_ t f) (* (List ref f '(10 12 8 20)) (Str8 length t))) () (fn (_ f) (List ref f '(20 20 18 40))) (fn (_ f) (List ref f '(15 15 14 30))) (fn (_ d) (if (str=? d "p.png") (pair 300 100) ())) ()))
  (def l (Layout make (Markdown parse "# Hi\n\nyo") 100 lsf))
  (list (List length (Layout lines-in l 39 1)) (List length (Layout lines-in l 40 20)) (List length (Layout lines-in l 50 20))))
```
---
    (1 0 1)

### code kept a line a line in code's font, a tab to the next stop of four

```x
(do (import x/codec/layout) (import x/codec/markdown) (import x/tui/style)
  (def lsf (Layout surface (fn (_ s l m) (if m 2 (if (> l 0) 3 (if (Style has? s 'bold) 1 0)))) (fn (_ t f) (* (List ref f '(10 12 8 20)) (Str8 length t))) () (fn (_ f) (List ref f '(20 20 18 40))) (fn (_ f) (List ref f '(15 15 14 30))) (fn (_ d) (if (str=? d "p.png") (pair 300 100) ())) ()))
  (Layout lines-in (Layout make (Markdown parse "```\n\tx\ny\n```") 100 lsf) 0 36))
```
---
    ((0 0 18 14 ((0 40 "    x" 2 1792 ()))) (18 0 18 14 ((0 8 "y" 2 1792 ()))))

## lists, quotes and tables

### an item after its marker, the marker a line of its own beside the item's first

```x
(do (import x/codec/layout) (import x/codec/markdown) (import x/tui/style)
  (def lsf (Layout surface (fn (_ s l m) (if m 2 (if (> l 0) 3 (if (Style has? s 'bold) 1 0)))) (fn (_ t f) (* (List ref f '(10 12 8 20)) (Str8 length t))) () (fn (_ f) (List ref f '(20 20 18 40))) (fn (_ f) (List ref f '(15 15 14 30))) (fn (_ d) (if (str=? d "p.png") (pair 300 100) ())) ()))
  (def l (Layout make (Markdown parse "1. x\n2. y") 100 lsf))
  (list (Layout height l) (Layout lines-in l 0 40)))
```
---
    (40 ((0 0 20 15 ((0 30 "1. " 0 0 ()))) (0 30 20 15 ((0 10 "x" 0 0 ()))) (20 0 20 15 ((0 30 "2. " 0 0 ()))) (20 30 20 15 ((0 10 "y" 0 0 ())))))

### a marker's line takes the height and baseline of the item's first line

```x
(do (import x/codec/layout) (import x/tui/style)
  (def lsf (Layout surface (fn (_ s l m) (if m 2 (if (> l 0) 3 (if (Style has? s 'bold) 1 0)))) (fn (_ t f) (* (List ref f '(10 12 8 20)) (Str8 length t))) () (fn (_ f) (List ref f '(20 20 18 40))) (fn (_ f) (List ref f '(15 15 14 30))) (fn (_ d) (if (str=? d "p.png") (pair 300 100) ())) ()))
  (def l (Layout make (list (list 'list #t 1 #t (list (list (list 'heading 1 (list "H")))))) 100 lsf))
  (List map (fn (_ line) (list (List ref 2 line) (List ref 3 line))) (Layout lines-in l 0 40)))
```
---
    ((40 30) (40 30))

### a loose list leaves a line between its items

```x
(do (import x/codec/layout) (import x/codec/markdown) (import x/tui/style)
  (def lsf (Layout surface (fn (_ s l m) (if m 2 (if (> l 0) 3 (if (Style has? s 'bold) 1 0)))) (fn (_ t f) (* (List ref f '(10 12 8 20)) (Str8 length t))) () (fn (_ f) (List ref f '(20 20 18 40))) (fn (_ f) (List ref f '(15 15 14 30))) (fn (_ d) (if (str=? d "p.png") (pair 300 100) ())) ()))
  (Layout height (Layout make (Markdown parse "1. x\n\n2. y") 100 lsf)))
```
---
    60

### a block quote two of the running text's 0 in, a rule down its left as high as it is

```x
(do (import x/codec/layout) (import x/codec/markdown) (import x/tui/style)
  (def lsf (Layout surface (fn (_ s l m) (if m 2 (if (> l 0) 3 (if (Style has? s 'bold) 1 0)))) (fn (_ t f) (* (List ref f '(10 12 8 20)) (Str8 length t))) () (fn (_ f) (List ref f '(20 20 18 40))) (fn (_ f) (List ref f '(15 15 14 30))) (fn (_ d) (if (str=? d "p.png") (pair 300 100) ())) ()))
  (def l (Layout make (Markdown parse "> q\n>\n> r") 100 lsf))
  (list (Layout rules l) (List map (fn (_ line) (list (first line) (List ref 1 line))) (Layout lines-in l 0 60))))
```
---
    ((('v 0 0 10 60)) ((0 20) (40 20)))

### a table: columns as wide as their widest cells, three 0s apart, a rule between them and one under the header

```x
(do (import x/codec/layout) (import x/codec/markdown) (import x/tui/style)
  (def lsf (Layout surface (fn (_ s l m) (if m 2 (if (> l 0) 3 (if (Style has? s 'bold) 1 0)))) (fn (_ t f) (* (List ref f '(10 12 8 20)) (Str8 length t))) () (fn (_ f) (List ref f '(20 20 18 40))) (fn (_ f) (List ref f '(15 15 14 30))) (fn (_ d) (if (str=? d "p.png") (pair 300 100) ())) ()))
  (def l (Layout make (Markdown parse "|a|bb|\n|-|-|\n|c|d|") 200 lsf))
  (list (Layout height l) (Layout rules l) (Layout lines-in l 0 60)))
```
---
    (60 (('h 0 20 66 20) ('v 22 0 10 60)) ((0 0 20 15 ((0 12 "a" 1 1 ()))) (0 42 20 15 ((0 24 "bb" 1 1 ()))) (40 0 20 15 ((0 10 "c" 0 0 ()))) (40 42 20 15 ((0 10 "d" 0 0 ())))))

### a cell set to the right or the middle of its column

```x
(do (import x/codec/layout) (import x/codec/markdown) (import x/tui/style)
  (def lsf (Layout surface (fn (_ s l m) (if m 2 (if (> l 0) 3 (if (Style has? s 'bold) 1 0)))) (fn (_ t f) (* (List ref f '(10 12 8 20)) (Str8 length t))) () (fn (_ f) (List ref f '(20 20 18 40))) (fn (_ f) (List ref f '(15 15 14 30))) (fn (_ d) (if (str=? d "p.png") (pair 300 100) ())) ()))
  (def l (Layout make (Markdown parse "|aaaa|bbbb|\n|-:|:-:|\n|c|d|") 200 lsf))
  (List map (fn (_ line) (List ref 1 line)) (Layout lines-in l 40 20)))
```
---
    (38 97)

### a thematic break is a rule across the layout, a line high

```x
(do (import x/codec/layout) (import x/codec/markdown) (import x/tui/style)
  (def lsf (Layout surface (fn (_ s l m) (if m 2 (if (> l 0) 3 (if (Style has? s 'bold) 1 0)))) (fn (_ t f) (* (List ref f '(10 12 8 20)) (Str8 length t))) () (fn (_ f) (List ref f '(20 20 18 40))) (fn (_ f) (List ref f '(15 15 14 30))) (fn (_ d) (if (str=? d "p.png") (pair 300 100) ())) ()))
  (def l (Layout make (Markdown parse "a\n\n---\n\nb") 100 lsf))
  (list (Layout height l) (Layout rules l)))
```
---
    (100 (('h 0 40 100 20)))

## links and pictures

### a link's boxes, and the link at a place

```x
(do (import x/codec/layout) (import x/codec/markdown) (import x/tui/style)
  (def lsf (Layout surface (fn (_ s l m) (if m 2 (if (> l 0) 3 (if (Style has? s 'bold) 1 0)))) (fn (_ t f) (* (List ref f '(10 12 8 20)) (Str8 length t))) () (fn (_ f) (List ref f '(20 20 18 40))) (fn (_ f) (List ref f '(15 15 14 30))) (fn (_ d) (if (str=? d "p.png") (pair 300 100) ())) ()))
  (def l (Layout make (Markdown parse "see [x y](/u) now") 60 lsf))
  (list (Layout links l) (Layout link-at l 45 10) (Layout link-at l 5 30) (null? (Layout link-at l 55 10))))
```
---
    ((("/u" () ((40 0 10 20) (0 20 10 20)))) 0 0 #t)

### a picture with a size stands on the baseline, held to the layout's width

```x
(do (import x/codec/layout) (import x/codec/markdown) (import x/tui/style)
  (def lsf (Layout surface (fn (_ s l m) (if m 2 (if (> l 0) 3 (if (Style has? s 'bold) 1 0)))) (fn (_ t f) (* (List ref f '(10 12 8 20)) (Str8 length t))) () (fn (_ f) (List ref f '(20 20 18 40))) (fn (_ f) (List ref f '(15 15 14 30))) (fn (_ d) (if (str=? d "p.png") (pair 300 100) ())) ()))
  (def l (Layout make (Markdown parse "![alt](p.png)") 200 lsf))
  (list (Layout lines-in l 0 66) (Layout links l)))
```
---
    (((0 0 66 66 ((0 200 ('image "p.png" "alt" 200 66) 0 3336 0)))) (("p.png" () ((0 0 200 66)))))

### a picture with none is its alternative text in brackets, linked

```x
(do (import x/codec/layout) (import x/codec/markdown) (import x/tui/style)
  (def lsf (Layout surface (fn (_ s l m) (if m 2 (if (> l 0) 3 (if (Style has? s 'bold) 1 0)))) (fn (_ t f) (* (List ref f '(10 12 8 20)) (Str8 length t))) () (fn (_ f) (List ref f '(20 20 18 40))) (fn (_ f) (List ref f '(15 15 14 30))) (fn (_ d) (if (str=? d "p.png") (pair 300 100) ())) ()))
  (Layout lines-in (Layout make (Markdown parse "![alt](q.png)") 200 lsf) 0 20))
```
---
    ((0 0 20 15 ((0 50 "[alt]" 0 3336 0))))

### a type=button is its text in brackets, one bold piece numbered as a link is

```x
(do (import x/codec/layout) (import x/codec/html) (import x/tui/style)
  (def lsf (Layout surface (fn (_ s l m) (if m 2 (if (> l 0) 3 (if (Style has? s 'bold) 1 0)))) (fn (_ t f) (* (List ref f '(10 12 8 20)) (Str8 length t))) () (fn (_ f) (List ref f '(20 20 18 40))) (fn (_ f) (List ref f '(15 15 14 30))) (fn (_ d) (if (str=? d "p.png") (pair 300 100) ())) ()))
  (def l (Layout make (Html parse "<button type=button value=1>Go</button>") 200 lsf))
  (list (List map (fn (_ r) (List ref 2 r)) (List ref 4 (first (Layout lines-in l 0 20)))) (List map (fn (_ k) (List ref 2 k)) (Layout links l))))
```
---
    (("[Go]") (((0 0 48 20))))
