# Cells: a layout on a terminal's screen
# @weight 1

(Cells surface) is the surface a terminal lays a document out on, and
(Cells draw) puts a layout (x/codec/layout) on a screen.

## drawing

### a block quote's rule a │ a row, its text two cells in

```x
(do (import x/codec/layout) (import x/codec/markdown) (import x/tui/cells) (import x/tui/screen)
  (def s (Screen make 3 8))
  (Cells draw (Layout make (Markdown parse "> a\n>\n> b") 8 (Cells surface)) s 0 3 0 ())
  (list (Screen row-text s 0) (Screen row-text s 1) (Screen row-text s 2)))
```
---
    ("│ a     " "│       " "│ b     ")

### a table's rules: │ between columns, ─ under the header, ┼ where they cross

```x
(do (import x/codec/layout) (import x/codec/markdown) (import x/tui/cells) (import x/tui/screen)
  (def s (Screen make 3 12))
  (Cells draw (Layout make (Markdown parse "|ab|c|\n|-|-:|\n|d|efg|") 12 (Cells surface)) s 0 3 0 ())
  (list (Screen row-text s 0) (Screen row-text s 1) (Screen row-text s 2)))
```
---
    ("ab │   c    " "───┼────    " "d  │ efg    ")

### the part from a line down, on rows of the screen's own; rows past the end blank

```x
(do (import x/codec/layout) (import x/codec/markdown) (import x/tui/cells) (import x/tui/screen)
  (def s (Screen make 4 4))
  (Screen put s 0 0 "zzzz" 0)
  (Screen put s 3 0 "zzzz" 0)
  (Cells draw (Layout make (Markdown parse "a\n\nb\n\nc") 4 (Cells surface)) s 1 3 2 ())
  (list (Screen row-text s 0) (Screen row-text s 1) (Screen row-text s 2) (Screen row-text s 3)))
```
---
    ("zzzz" "b   " "    " "c   ")

### the selected link reversed

```x
(do (import x/codec/layout) (import x/codec/markdown) (import x/tui/cells) (import x/tui/screen) (import x/tui/style)
  (def s (Screen make 1 9))
  (def l (Layout make (Markdown parse "[a](/1) [b](/2)") 9 (Cells surface)))
  (Cells draw l s 0 1 0 1)
  (list (Style has? (Screen style-at s 0 0) 'reverse) (Style has? (Screen style-at s 0 2) 'reverse)))
```
---
    (#f #t)

## beside x/tui/page

### a document's rows are the lines (Page markdown) makes of it, blanks at a row's end aside

The rows that differ, of a document with every kind of block in it:

```x
(do (import x/codec/layout) (import x/codec/markdown) (import x/tui/cells) (import x/tui/screen) (import x/tui/page)
  (def blocks (Markdown parse "# Title here\n\nA paragraph with *emph*, **strong**, `code` and a [link](/u) that is long enough to wrap around the page width more than once, surely.\n\n## Second\n\n- one\n- two with more words than fit on a single line of the page\n  - nested item\n  - another\n\n1. first\n2. second\n\n> quoted text that also wraps around the page when it is long enough\n>\n> second para\n\n```\ncode line one\n\tindented\n```\n\n---\n\n| Name | Value | Notes |\n|:--|--:|:-:|\n| a | 1 | short |\n| bb | 22 | a much longer cell that has to wrap in its column |\n\nLoose list:\n\n- alpha\n\n- beta\n\nA_very_long_word_without_any_spaces_that_must_be_broken_because_it_is_wider_than_the_page end.\n"))
  (def p (Page markdown blocks 40))
  (def l (Layout make blocks 40 (Cells surface)))
  (def s (Screen make (Layout height l) 40))
  (Cells draw l s 0 (Layout height l) 0 ())
  (def trim (fn (self t) (if (and (> (Str8 length t) 0) (str=? (Str8 sub (- (Str8 length t) 1) 1 t) " ")) (self (Str8 sub 0 (- (Str8 length t) 1) t)) t)))
  (list (Page count p) (Layout height l)
        (List filter (fn (_ i) (not (str=? (trim (Page line-text p i)) (trim (Screen row-text s i))))) (List range 0 (Page count p)))))
```
---
    (43 43 ())
