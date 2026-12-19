# Dom: a page's element tree, as (Html tree) answers it
# @weight 1

(Html tree) answers the elements (Html parse) reads, before any block is
made of them, as x/codec/dom's nodes; (Dom) reads and searches them.

## the tree

### the head, a title, a script and a style are kept, a script's text as written; names lowered; white space alone left out of the outline

```x
(do (import x/codec/html) (import x/codec/dom)
  (Dom outline (Html tree "<!DOCTYPE html><HTML><Head><Title>T</title><script>if (a<b) x(\"&lt;\")</script><style>p{}</style></head><body>\n <P CLASS=x title='say \"hi\"'>one &amp; <b>two</b></p><!-- c -->\n</body></html>")))
```
---
    "html\n  head\n    title\n      \"T\"\n    script\n      \"if (a<b) x(\\\"&lt;\\\")\"\n    style\n      \"p{}\"\n  body\n    p class=\"x\" title=\"say \\\"hi\\\"\"\n      \"one & \"\n      b\n        \"two\"\n"

### elements closed by what follows them, as (Html parse) closes them

```x
(do (import x/codec/html) (import x/codec/dom)
  (Dom outline (Html tree "<p>a<ul><li>b<li>c</ul><table><tr><td>d<td>e</table>")))
```
---
    "p\n  \"a\"\nul\n  li\n    \"b\"\n  li\n    \"c\"\ntable\n  tr\n    td\n      \"d\"\n    td\n      \"e\"\n"

### (Html parse) still drops what the tree keeps

```x
(do (import x/codec/html)
  (Html parse "<head><title>T</title><script>s</script></head><style>p{}</style><p>a</p>"))
```
---
    (('paragraph ("a")))

## reading a node

### kind, name, attributes, children, parent and text

```x
(do (import x/codec/html) (import x/codec/dom)
  (def t (Html tree "<p id=a title='x &amp; y'>one <b>two</b> three</p>"))
  (def p (first (Dom children t)))
  (def b (first (Dom by-tag "b" t)))
  (list (Dom kind t) (Dom name t) (Dom kind p) (Dom name p) (Dom attrs p) (Dom attr "title" p) (Dom attr "class" p)
        (List map (fn (_ n) (Dom name n)) (Dom children p)) (Dom name (Dom parent b)) (Dom parent t)
        (Dom text p) (Dom kind (first (Dom children b))) (Dom name (first (Dom children b)))))
```
---
    ('document "#document" 'element "p" (("id" . "a") ("title" . "x & y")) "x & y" () ("#text" "b" "#text") "p" () "one two three" 'text "#text")

### walk visits a node before its children, in document order

```x
(do (import x/codec/html) (import x/codec/dom)
  (def names ())
  (Dom walk (fn (_ n) (set! names (pair (Dom name n) names))) (Html tree "<p>a<b>b</b></p><hr>"))
  (List reverse names))
```
---
    ("#document" "p" "#text" "b" "#text" "hr")

## searching

### by id the first in document order; by tag every one, names lowered; by class a word of the class attribute

```x
(do (import x/codec/html) (import x/codec/dom)
  (def t (Html tree "<div id=top><p class='x y'>a</p><p class=xy>b</p><p class=' y x '>c</p><p id=top>d</p></div>"))
  (def texts (fn (_ l) (List map (fn (_ n) (Dom text n)) l)))
  (list (texts (Dom by-class "x" t)) (texts (Dom by-class "xy" t)) (texts (Dom by-class "z" t))
        (Dom name (Dom by-id "top" t)) (Dom by-id "none" t)
        (texts (Dom by-tag "p" t)) (Dom by-tag "P" t)))
```
---
    (("a" "c") ("b") () "div" () ("a" "b" "c" "d") ())

## changing a tree

### text! gives a run of text its text, and any other node one run of text for its children, or none

```x
(do (import x/codec/html) (import x/codec/dom)
  (def t (Html tree "<p id=a>one <b>two</b></p><p id=b>x</p>"))
  (def a (Dom by-id "a" t))
  (def b (first (Dom by-tag "b" t)))
  (Dom text! "three" (first (Dom children a)))
  (def one (Dom outline t))
  (Dom text! "new" a)
  (list one (Dom outline t) (Dom parent b) (Dom text b) (Dom text! "" (Dom by-id "b" t)) (Dom children (Dom by-id "b" t))))
```
---
    ("p id=\"a\"\n  \"three\"\n  b\n    \"two\"\np id=\"b\"\n  \"x\"\n" "p id=\"a\"\n  \"new\"\np id=\"b\"\n  \"x\"\n" () "two" "" ())

### attr! sets an attribute where it stands or after the rest, and nil takes it away; only an element has any

```x
(do (import x/codec/html) (import x/codec/dom)
  (def t (Html tree "<p id=a class=x>hi</p>"))
  (def p (first (Dom children t)))
  (list (Dom attr! "id" "b" p) (Dom attr! "title" "t" p) (Dom attr! "class" () p) (Dom attrs p)
        (Dom attr! "id" "z" (first (Dom children p))) (Dom name (Dom by-id "b" t)) (Dom by-id "a" t) (Dom by-id "z" t)))
```
---
    ("b" "t" () (("id" . "b") ("title" . "t")) "z" "p" () ())

### append! adds a new node last, and moves one that had a parent

```x
(do (import x/codec/html) (import x/codec/dom)
  (def t (Html tree "<ul><li>a</ul><ol></ol>"))
  (def ul (first (Dom by-tag "ul" t)))
  (def ol (first (Dom by-tag "ol" t)))
  (def li (Dom element "li"))
  (Dom append! (Dom run "b") li)
  (Dom append! li ul)
  (def one (Dom outline t))
  (Dom append! (first (Dom children ul)) ol)
  (list one (Dom outline t) (Dom name (Dom parent li)) (Dom kind li) (Dom attrs li)))
```
---
    ("ul\n  li\n    \"a\"\n  li\n    \"b\"\nol\n" "ul\n  li\n    \"b\"\nol\n  li\n    \"a\"\n" "ul" 'element ())

### remove! takes a node from its parent with its own children; a node with no parent stays as it is

```x
(do (import x/codec/html) (import x/codec/dom)
  (def t (Html tree "<p>a<b>b<i>c</i></b>d</p>"))
  (def b (first (Dom by-tag "b" t)))
  (Dom remove! b)
  (list (Dom text t) (Dom parent b) (Dom text b) (same? (Dom remove! b) b) (same? (Dom remove! t) t)))
```
---
    ("ad" () "bc" #t #t)

### append! refuses a run of text to add to, the document as a child, and a node under itself

```x
(do (import x/codec/html) (import x/codec/dom)
  (def t (Html tree "<div><p>a</p></div>"))
  (def div (first (Dom by-tag "div" t)))
  (def p (first (Dom by-tag "p" t)))
  (list (guard (e (Err label e)) (Dom append! p (first (Dom children p))))
        (guard (e (Err label e)) (Dom append! t div))
        (guard (e (Err label e)) (Dom append! div p))
        (guard (e (Err label e)) (Dom append! p p))
        (Dom outline t)))
```
---
    ('value 'value 'value 'value "div\n  p\n    \"a\"\n")

### the styles are worked out again after a change

```x
(do (import x/codec/html) (import x/codec/dom) (import x/codec/css)
  (def t (Html tree "<p class=x>a</p>"))
  (def sheets (list (Css parse ".x { color: blue } .hot { color: red }")))
  (def p (first (Dom by-tag "p" t)))
  (Css style! t sheets)
  (def before (Css value "color" p))
  (Dom attr! "class" "hot" p)
  (Css style! t sheets)
  (list before (Css value "color" p)))
```
---
    ((0 0 255 255) (255 0 0 255))
