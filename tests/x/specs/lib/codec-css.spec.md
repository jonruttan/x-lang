# Css: style sheets, selectors, the cascade and a page laid out with its styles
# @weight 1

x/codec/css-syntax reads CSS's tokens, rules and declarations;
x/codec/css-select reads selectors and matches them against x/codec/dom's
elements; x/codec/css works out every element's style and lays a page out
with it.

## tokens and rules

### a rule's tokens, a hash and a delimiter among them

```x
(do (import x/codec/css-syntax css-tokens css-rules css-declarations)
  (List map first (css-tokens "a.b > #c:hover{color:RED!important}")))
```
---
    ('ident 'delim 'ident 'ws 'delim 'ws 'hash 'colon 'ident 'lbrace 'ident 'colon 'ident 'delim 'ident 'rbrace)

### a comment is left out, a string's escapes read

```x
(do (import x/codec/css-syntax css-tokens css-rules css-declarations)
  (List map (fn (_ t) (List ref 3 t)) (List filter (fn (_ t) (eq? (first t) 'string)) (css-tokens "/* c */ a{content:'q\\'z' \"\\41 b\"}"))))
```
---
    ("q'z" "Ab")

### declarations: a name lowered but for a custom property's, !important read

```x
(do (import x/codec/css-syntax css-tokens css-rules css-declarations)
  (List map (fn (_ d) (list (first d) (List ref 1 d)))
            (css-declarations (List ref 2 (first (css-rules (css-tokens "p { Color: red !important; --X: 1 }")))))))
```
---
    (("color" #t) ("--X" #f))

### an at-rule with a block and one without

```x
(do (import x/codec/css-syntax css-tokens css-rules css-declarations)
  (List map (fn (_ r) (list (first r) (List ref 1 r) (null? (List ref 3 r))))
            (List filter (fn (_ r) (eq? (first r) 'at)) (css-rules (css-tokens "@import 'a.css'; @media print { p {} }")))))
```
---
    (('at "import" #t) ('at "media" #f))

## selectors

### specificity: ids, then classes, attributes and pseudo-classes, then names

```x
(do (import x/codec/css-syntax css-tokens css-rules css-declarations) (import x/codec/css-select css-selectors css-match?)
  (List map first (css-selectors (css-tokens "#a .b > p:first-child, a[href^=http]:hover, *"))))
```
---
    ((1 2 1) (0 2 1) (0 0 0))

### a pseudo-class not read makes the whole list invalid

```x
(do (import x/codec/css-syntax css-tokens css-rules css-declarations) (import x/codec/css-select css-selectors css-match?)
  (list (null? (css-selectors (css-tokens "p, a:frob"))) (null? (css-selectors (css-tokens "p, a:hover")))))
```
---
    (#t #f)

### combinators, attribute forms and :nth-child

```x
(do (import x/codec/html) (import x/codec/css-syntax css-tokens css-rules css-declarations) (import x/codec/css-select css-selectors css-match?)
  (def t (Html tree "<div id=d><p class='x y'>1</p><p lang=en-GB>2</p><span>3</span><p>4</p></div>"))
  (def hits (fn (_ sel) (List map (fn (_ n) (Dom text n))
                          (List filter (fn (_ n) (css-match? (rest (first (css-selectors (css-tokens sel)))) n))
                                (List filter (fn (_ n) (eq? (Dom kind n) 'element)) (Dom children (first (Dom children t))))))))
  (list (hits "#d > .y") (hits "[lang|=en]") (hits "p + span") (hits "p ~ p") (hits "p:nth-child(2n+1)") (hits "p:not(.x)") (hits ":last-of-type")))
```
---
    (("1") ("2") ("3") ("2" "4") ("1") ("2" "4") ("3" "4"))

## the cascade

### !important over a style attribute, a style attribute over an id

```x
(do (import x/codec/html) (import x/codec/css)
  (def t (Html tree "<p id=a class=b style='color: blue; font-style: italic'>x</p>"))
  (Css style! t (list (Css parse ".b { color: red !important } #a { font-style: normal }")))
  (def p (first (Dom children t)))
  (list (Css value "color" p) (Css value "font-style" p)))
```
---
    ((255 0 0 255) "italic")

### specificity over order, order between equals

```x
(do (import x/codec/html) (import x/codec/css)
  (def t (Html tree "<p class=b>x</p>"))
  (Css style! t (list (Css parse "p.b { color: red } p { color: blue } .b { font-weight: 300 } .b { font-weight: 600 }")))
  (def p (first (Dom children t)))
  (list (Css value "color" p) (Css value "font-weight" p)))
```
---
    ((255 0 0 255) 600)

### inherited and not inherited; inherit, initial and a value not taken

```x
(do (import x/codec/html) (import x/codec/css)
  (def t (Html tree "<div><p>x</p></div>"))
  (Css style! t (list (Css parse "div { color: green; background-color: #ccc; font-weight: bold } p { background-color: inherit; font-weight: initial; color: 12px }")))
  (def p (first (Dom by-tag "p" t)))
  (list (Css value "color" p) (Css value "background-color" p) (Css value "font-weight" p)))
```
---
    ((0 128 0 255) (204 204 204 255) 400)

### the browser's sheet: display, bolder, a heading's weight

```x
(do (import x/codec/html) (import x/codec/css)
  (def t (Html tree "<head><title>T</title></head><h2>a <b>b</b></h2><span>c</span>"))
  (Css style! t ())
  (list (Css value "display" (first (Dom by-tag "title" t))) (Css value "display" (first (Dom by-tag "h2" t)))
        (Css value "font-weight" (first (Dom by-tag "b" t))) (Css value "display" (first (Dom by-tag "span" t)))))
```
---
    ("none" "block" 900 "inline")

### @media for a screen kept, for print and with a feature not

```x
(do (import x/codec/css Css)
  (List length (rest (Css parse "@media screen { a {} } @media print { b {} } @media (min-width: 40em) { c {} } @media not print { d {} } @layer x { e {} } @supports (x: y) { f {} }"))))
```
---
    3

### shorthands set their longhands

```x
(do (import x/codec/html) (import x/codec/css)
  (def t (Html tree "<p>x</p>"))
  (Css style! t (list (Css parse "p { background: url(a.png) rgb(0 0 255) no-repeat; font: italic bold 12px serif; text-decoration: underline red }")))
  (def p (first (Dom children t)))
  (list (Css value "background-color" p) (Css value "font-style" p) (Css value "font-weight" p) (Css value "text-decoration-line" p)))
```
---
    ((0 0 255 255) "italic" 700 ("underline"))

## custom properties

### var() from an ancestor, its fallback, and a cycle

```x
(do (import x/codec/html) (import x/codec/css)
  (def t (Html tree "<div><p>x</p></div>"))
  (Css style! t (list (Css parse "div { --c: red; --a: var(--b); --b: var(--a) } p { color: var(--c); background-color: var(--none, yellow); --d: var(--a, 1) }")))
  (def p (first (Dom by-tag "p" t)))
  (list (Css value "color" p) (Css value "background-color" p) (Css value "--c" p) (Css value "--a" p) (Css value "--d" p)))
```
---
    ((255 0 0 255) (255 255 0 255) "red" () "1")

### a property not computed here keeps its value as written

```x
(do (import x/codec/html) (import x/codec/css)
  (def t (Html tree "<p>x</p>"))
  (Css style! t (list (Css parse "p { margin: 1em  auto }")))
  (Css value "margin" (first (Dom children t))))
```
---
    "1em  auto"

## colours

### names, hex, rgb() and hsl()

```x
(do (import x/codec/css Css)
  (List map (fn (_ s) (Css colour s)) (list "Teal" "transparent" "#abc" "#11223380" "rgba(10, 20, 30, 0.5)" "hsl(0 100% 50%)" "bogus")))
```
---
    ((0 128 128 255) (0 0 0 0) (170 187 204 255) (17 34 51 128) (10 20 30 128) (255 0 0 255) ())

### the nearest terminal colour, the cube or the greys

```x
(do (import x/codec/css css-terminal-colour)
  (List map css-terminal-colour (list (list 255 0 0 255) (list 255 255 255 255) (list 128 128 128 255) (list 0 95 135 255))))
```
---
    (196 231 244 24)

## a page laid out with its styles

### display none and visibility hidden leave an element out; colour wraps its inlines

```x
(do (import x/codec/css Css)
  (rest (Css page "<style>.n { display: none } .h { visibility: hidden } em { color: red }</style><p>a <span class=n>b</span><span class=h>c</span><em>d</em></p><div class=n><p>gone</p></div>" ())))
```
---
    (('paragraph ("a " ('styled 50436 (('emph ("d")))))))

### the page's own colours are the terminal's

```x
(do (import x/codec/css Css)
  (rest (Css page "<style>body { color: #333; background: white } b { color: #333 }</style><body><p>a <b>b</b></p></body>" ())))
```
---
    (('paragraph ("a " ('strong ("b")))))

### a linked sheet is fetched, one for print is not

```x
(do (import x/codec/css Css)
  (rest (Css page "<link rel=stylesheet href=a.css><link rel=stylesheet href=p.css media=print><p class=u>x</p>"
                  (fn (_ h) (match ((str=? h "a.css") ".u { text-decoration: underline }") (#t ".u { color: red }"))))))
```
---
    (('paragraph (('styled 8 ("x")))))

### (Html parse) is unchanged by a page's sheets

```x
(do (import x/codec/html)
  (Html parse "<style>.n { display: none }</style><p>a <span class=n>b</span></p>"))
```
---
    (('paragraph ("a b")))

## a tree changed after the parse

### the tree is styled again as it stands: a class added hides, a class taken away shows

```x
(do (import x/codec/css Css) (import x/codec/html)
  (def t (Html tree "<style>.n { display: none }</style><p>a <span id=s>b</span> <span id=h class=n>c</span></p>"))
  (def before (Css blocks t ()))
  (Dom attr! "class" "n" (Dom by-id "s" t))
  (Dom attr! "class" () (Dom by-id "h" t))
  (list before (Css blocks t ())))
```
---
    ((('paragraph ("a b"))) (('paragraph ("a c"))))

### a linked sheet is read through FETCH, as (Css page) reads it

```x
(do (import x/codec/css Css) (import x/codec/html)
  (def t (Html tree "<link rel=stylesheet href=a.css><p class=u>x</p>"))
  (Css blocks t (fn (_ h) ".u { text-decoration: underline }")))
```
---
    (('paragraph (('styled 8 ("x")))))
